import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';

enum _SecretGuard {
  /// Secrets keep their ordinary semantics.
  none,

  /// Hidden until the native side confirms only assistive tools can read the
  /// window (Android).
  untilProtected,

  /// Always hidden: the platform cannot tell assistive tools from other apps.
  /// On macOS any app with the Accessibility permission can switch on and
  /// read the app's accessibility tree; on Windows any UI Automation or MSAA
  /// query switches it on, and Linux exposes it to AT-SPI from launch, with
  /// no permission needed on either.
  always,
}

_SecretGuard get _guard {
  if (kIsWeb) return _SecretGuard.none;
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => _SecretGuard.untilProtected,
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => _SecretGuard.always,
    _ => _SecretGuard.none,
  };
}

/// Marks the app window accessibility-data-sensitive on Android while any
/// secret is mounted.
///
/// On Android 14+ the OS then gives the window's content and events only to
/// services that declare `isAccessibilityTool` (TalkBack and other assistive
/// tools). [applied] turns true only once the native side confirms that, so
/// a secret's semantics never reach a window without it. Older Android has
/// no such flag and never confirms.
abstract final class AccessibilityDataSensitiveBridge {
  static const _channel = MethodChannel('com.zcash.wallet/privacy_shield');

  static final Set<int> _holds = <int>{};
  static int _nextToken = 0;
  static bool? _requested = false;
  static int _generation = 0;
  static final ValueNotifier<bool> _applied = ValueNotifier<bool>(false);

  /// Whether the window is confirmed sensitive for the current holds.
  static ValueListenable<bool> get applied => _applied;

  static int hold() {
    final token = _nextToken++;
    _holds.add(token);
    _sync();
    return token;
  }

  static void release(int token) {
    if (!_holds.remove(token)) return;
    _sync();
  }

  @visibleForTesting
  static void resetForTesting() {
    _holds.clear();
    _nextToken = 0;
    _requested = false;
    _generation++;
    _applied.value = false;
  }

  static void _sync() {
    if (_guard != _SecretGuard.untilProtected) return;
    final sensitive = _holds.isNotEmpty;
    if (!sensitive) _applied.value = false;
    if (_requested == sensitive) return;
    _requested = sensitive;
    unawaited(_send(sensitive, ++_generation));
  }

  static Future<void> _send(bool sensitive, int generation) async {
    try {
      final reply = await _channel.invokeMethod<Object?>(
        'setAccessibilityDataSensitive',
        {'sensitive': sensitive},
      );
      if (generation != _generation) return;
      _applied.value = sensitive && reply is Map && reply['applied'] == true;
    } catch (error) {
      if (generation != _generation) return;
      // Retry on the next hold or release; secrets stay hidden meanwhile.
      _requested = null;
      _applied.value = false;
      debugPrint(
        'Accessibility data-sensitive request failed: ${error.runtimeType}',
      );
    }
  }
}

/// Keeps a secret (seed words, a passphrase, a viewing key) away from apps
/// that read the screen through accessibility APIs.
///
/// On Android it holds the window sensitive through
/// [AccessibilityDataSensitiveBridge] while mounted. Until the OS confirms
/// that, which never happens before Android 14, the child's semantics are
/// replaced by a "hidden" label, so screen readers there cannot read the
/// secret either. On macOS, Windows and Linux the label always replaces
/// them, screen readers included. On iOS the child is unchanged.
class SensitiveSemantics extends StatefulWidget {
  const SensitiveSemantics({required this.child, super.key});

  final Widget child;

  @override
  State<SensitiveSemantics> createState() => _SensitiveSemanticsState();
}

class _SensitiveSemanticsState extends State<SensitiveSemantics> {
  late final int _token;

  @override
  void initState() {
    super.initState();
    _token = AccessibilityDataSensitiveBridge.hold();
  }

  @override
  void dispose() {
    // Release after this frame has sent the semantics without the secret,
    // so the window is never unflagged while the platform still holds it.
    final token = _token;
    SchedulerBinding.instance
      ..addPostFrameCallback(
        (_) => AccessibilityDataSensitiveBridge.release(token),
      )
      ..ensureVisualUpdate();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return switch (_guard) {
      _SecretGuard.none => widget.child,
      _SecretGuard.always => _hidden(context, widget.child, applied: false),
      _SecretGuard.untilProtected => ValueListenableBuilder<bool>(
        valueListenable: AccessibilityDataSensitiveBridge.applied,
        child: widget.child,
        builder: (context, applied, child) =>
            _hidden(context, child!, applied: applied),
      ),
    };
  }

  // One widget shape for both states, so a text field inside keeps its state
  // and focus when the confirmation arrives.
  static Widget _hidden(
    BuildContext context,
    Widget child, {
    required bool applied,
  }) => Semantics(
    label: applied ? null : context.l10n.commonSensitiveContentHidden,
    excludeSemantics: !applied,
    child: child,
  );
}
