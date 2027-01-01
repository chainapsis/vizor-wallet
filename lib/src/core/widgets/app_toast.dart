import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart'
    show TextButton, IconButton, ButtonStyle, MaterialTapTargetSize;

import 'package:flutter_riverpod/flutter_riverpod.dart' show Consumer;

import '../../providers/privacy_mode_provider.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'app_icon.dart';
import '../l10n/locale_typography.dart';

enum AppToastTone { neutral, destructive }

class AppToastAction {
  const AppToastAction({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;
}

const _kToastIconSize = 20.0;
const _kDestructiveToastForeground = Color(0xFFFFFFFF);

/// Strong ease-out: the toast is moving the moment it appears, then settles.
const _kToastCurve = Cubic(0.23, 1, 0.32, 1);

class AppToast extends StatelessWidget {
  const AppToast({
    required this.message,
    this.hiddenMessage,
    this.iconName = AppIcons.checkCircle,
    this.tone = AppToastTone.neutral,
    this.action,
    this.onDismiss,
    super.key,
  });

  static const defaultDuration = Duration(seconds: 2);

  /// The toast drops in from just above its resting place and leaves the
  /// same way, a little faster than it came.
  static const enterDuration = Duration(milliseconds: 350);
  static const exitDuration = Duration(milliseconds: 200);

  final String message;
  final String? hiddenMessage;
  final String iconName;
  final AppToastTone tone;
  final AppToastAction? action;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final hidden = hiddenMessage;
    if (hidden == null) return _buildToast(context, message);
    // The host and the overlay retain this widget through the exit animation.
    return Consumer(
      builder: (context, ref, _) => _buildToast(
        context,
        ref.watch(privacyModeProvider) ? hidden : message,
      ),
    );
  }

  Widget _buildToast(BuildContext context, String message) {
    final colors = context.colors;
    final backgroundColor = switch (tone) {
      AppToastTone.neutral => colors.background.inverse,
      AppToastTone.destructive => colors.background.utilityDestructiveStrong,
    };
    final textColor = switch (tone) {
      AppToastTone.neutral => colors.text.inverse,
      AppToastTone.destructive => _kDestructiveToastForeground,
    };
    final iconColor = switch (tone) {
      AppToastTone.neutral => colors.icon.inverse,
      AppToastTone.destructive => _kDestructiveToastForeground,
    };
    final textStyle = switch (tone) {
      AppToastTone.neutral => AppTypography.labelLarge,
      AppToastTone.destructive => AppTypography.labelLarge.copyWith(
        fontWeight: FontWeight.w400,
      ),
    };
    final dismissButton = onDismiss == null
        ? null
        : IconButton(
            onPressed: onDismiss,
            constraints: const BoxConstraints.tightFor(width: 44, height: 44),
            style: const ButtonStyle(
              mouseCursor: WidgetStateMouseCursor.clickable,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: Semantics(
              label: context.l10n.commonDismissNotification,
              excludeSemantics: true,
              child: AppIcon(
                AppIcons.cross,
                size: _kToastIconSize,
                color: iconColor,
              ),
            ),
          );
    final action = this.action;
    return Semantics(
      container: true,
      liveRegion: true,
      child: DefaultTextStyle.merge(
        style: const TextStyle(decoration: TextDecoration.none),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(AppRadii.small),
          ),
          child: Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              AppSpacing.s,
              AppSpacing.xs,
              action != null && dismissButton != null ? 0 : AppSpacing.s,
              AppSpacing.xs,
            ),
            child: action != null
                ? _actionContent(
                    context,
                    message: message,
                    action: action,
                    dismissButton: dismissButton,
                    textColor: textColor,
                    iconColor: iconColor,
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ExcludeSemantics(
                        child: AppIcon(
                          iconName,
                          size: _kToastIconSize,
                          color: iconColor,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      // Flexible so long messages wrap inside the pill instead of
                      // overflowing the row off-screen.
                      Flexible(
                        child: Text(
                          message,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: textStyle.copyWith(color: textColor),
                        ),
                      ),
                      ?dismissButton,
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _actionContent(
    BuildContext context, {
    required String message,
    required AppToastAction action,
    required Widget? dismissButton,
    required Color textColor,
    required Color iconColor,
  }) {
    final messageStyle = AppTypography.bodySmall.copyWith(color: textColor);
    final actionStyle = AppTypography.labelMedium.copyWith(
      color: textColor,
      decoration: TextDecoration.underline,
      decorationColor: textColor,
    );
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    double textWidth(String value, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: withLocaleFontFallback(context, style),
        ),
        textDirection: direction,
        textScaler: textScaler,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final actionWidth = math.max(44, textWidth(action.label, actionStyle));
    // Keep the compact row while the message can occupy roughly two lines.
    // Large text or longer labels get an action below the same leading edge.
    final minimumMessageWidth = textWidth(message, messageStyle) / 2;
    final icon = ExcludeSemantics(
      child: AppIcon(iconName, size: _kToastIconSize, color: iconColor),
    );
    final messageText = Text(message, style: messageStyle);
    final actionButton = TextButton(
      onPressed: action.onPressed,
      style: ButtonStyle(
        mouseCursor: WidgetStateMouseCursor.clickable,
        foregroundColor: WidgetStatePropertyAll(textColor),
        textStyle: WidgetStatePropertyAll(actionStyle),
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        alignment: AlignmentDirectional.centerStart,
      ),
      child: Text(action.label),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final controlsWidth =
            _kToastIconSize +
            AppSpacing.xs * 2 +
            actionWidth +
            (dismissButton == null ? 0 : 44);
        if (constraints.maxWidth - controlsWidth >= minimumMessageWidth) {
          return Row(
            children: [
              icon,
              const SizedBox(width: AppSpacing.xs),
              Expanded(child: messageText),
              const SizedBox(width: AppSpacing.xs),
              actionButton,
              ?dismissButton,
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                icon,
                const SizedBox(width: AppSpacing.xs),
                Expanded(child: messageText),
                ?dismissButton,
              ],
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start: _kToastIconSize + AppSpacing.xs,
              ),
              child: actionButton,
            ),
          ],
        );
      },
    );
  }
}

class AppToastHost extends StatefulWidget {
  const AppToastHost({required this.child, this.overlayBounds, super.key});

  final Widget child;

  /// Optional foreground pane in host coordinates; the child can stay wider.
  final Rect? overlayBounds;

  @override
  State<AppToastHost> createState() => _AppToastHostState();
}

class _ToastNotification {
  const _ToastNotification({
    required this.message,
    required this.hiddenMessage,
    required this.duration,
    required this.iconName,
    required this.tone,
    this.action,
    this.onDismiss,
  });

  final String message;
  final String? hiddenMessage;
  final Duration? duration;
  final String iconName;
  final AppToastTone tone;
  final AppToastAction? action;
  final VoidCallback? onDismiss;
}

class _AppToastHostState extends State<AppToastHost> {
  static final List<_AppToastHostState> _activeStates = [];
  static OverlayEntry? _fallbackOverlayEntry;
  static GlobalKey<_OverlayAppToastState>? _fallbackOverlayToastKey;

  static _AppToastHostState? get _lastActiveState {
    for (final state in _activeStates.reversed) {
      if (state.mounted) return state;
    }
    return null;
  }

  _ToastNotification? _notification;
  // One persistent notice survives temporary copy/confirmation feedback.
  // This is deliberately bounded; newer persistent notices replace older ones.
  _ToastNotification? _pendingPersistent;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _activeStates.add(this);
  }

  VoidCallback show(
    String message, {
    required String? hiddenMessage,
    Duration? duration = AppToast.defaultDuration,
    String iconName = AppIcons.checkCircle,
    AppToastTone tone = AppToastTone.neutral,
    AppToastAction? action,
    VoidCallback? onDismiss,
  }) {
    final notification = _ToastNotification(
      message: message,
      hiddenMessage: hiddenMessage,
      duration: duration,
      iconName: iconName,
      tone: tone,
      action: action,
      onDismiss: onDismiss,
    );
    if (duration == null) {
      _pendingPersistent = null;
    } else if (_notification case final current?
        when current.duration == null) {
      _pendingPersistent = current;
    }
    _display(notification);
    return () => _dismiss(notification);
  }

  void _display(_ToastNotification? notification) {
    _timer?.cancel();
    if (!mounted) return;
    setState(() => _notification = notification);
    final duration = notification?.duration;
    _timer = duration == null
        ? null
        : Timer(duration, () => _dismiss(notification!));
  }

  void _dismiss(_ToastNotification notification, {bool acknowledge = false}) {
    if (identical(_notification, notification)) {
      final pending = _pendingPersistent;
      _pendingPersistent = null;
      _display(pending);
    } else if (identical(_pendingPersistent, notification)) {
      _pendingPersistent = null;
    } else {
      return;
    }
    // Route/lock-driven hiding must preserve the caller's recovery notice.
    if (acknowledge) notification.onDismiss?.call();
  }

  @override
  void dispose() {
    _activeStates.remove(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final notification = _notification;
    final media = MediaQuery.of(context);
    final bounds = widget.overlayBounds ?? (Offset.zero & media.size);
    // Hosts mounted outside a SafeArea (the mobile screens) must keep
    // the toast clear of the status bar / notch; inside a SafeArea the
    // ambient padding is already consumed and this resolves to the
    // original 32px offset, so desktop is unchanged.
    final topInset =
        bounds.top +
        math.max(
          AppSpacing.base,
          math.max(0.0, media.padding.top - bounds.top) + AppSpacing.xs,
        );
    return _AppToastScope(
      state: this,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          Positioned(
            top: topInset,
            left: bounds.left,
            right: media.size.width - bounds.right,
            child: _AppToastMotion(
              child: notification == null
                  ? null
                  : IgnorePointer(
                      ignoring:
                          notification.action == null &&
                          notification.duration != null,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                          child: AppToast(
                            message: notification.message,
                            hiddenMessage: notification.hiddenMessage,
                            iconName: notification.iconName,
                            tone: notification.tone,
                            onDismiss: notification.duration == null
                                ? () =>
                                      _dismiss(notification, acknowledge: true)
                                : null,
                            action: notification.action == null
                                ? null
                                : AppToastAction(
                                    label: notification.action!.label,
                                    onPressed: () {
                                      _dismiss(notification);
                                      notification.action!.onPressed();
                                    },
                                  ),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Returns a dismissal callback scoped to this notification. Callers that keep
/// an actionable toast visible can dismiss it when its screen becomes hidden.
/// [onDismiss] runs only when the user closes the notice.
VoidCallback? showAppToast(
  BuildContext context,
  String message, {
  String? hiddenMessage,
  Duration? duration = AppToast.defaultDuration,
  String iconName = AppIcons.checkCircle,
  AppToastTone tone = AppToastTone.neutral,
  AppToastAction? action,
  VoidCallback? onDismiss,
}) {
  // 1. A direct host scope (the toast renders inside the nearest
  //    AppToastHost, which is under the app's AppTheme).
  final element = context
      .getElementForInheritedWidgetOfExactType<_AppToastScope>();
  final scope = element?.widget as _AppToastScope?;
  if (scope != null) {
    return scope.state.show(
      message,
      hiddenMessage: hiddenMessage,
      duration: duration,
      iconName: iconName,
      tone: tone,
      action: action,
      onDismiss: onDismiss,
    );
  }

  // 2. No direct host scope. If the most-recently-active host lives on the
  //    SAME route as the caller, it is not covered by a modal — render there
  //    (it sits under the app's AppTheme).
  final fallbackState = _AppToastHostState._lastActiveState;
  if (fallbackState != null &&
      _canUseToastHostForContext(context, fallbackState.context)) {
    return fallbackState.show(
      message,
      hiddenMessage: hiddenMessage,
      duration: duration,
      iconName: iconName,
      tone: tone,
      action: action,
      onDismiss: onDismiss,
    );
  }

  // 3. The host is covered by a modal route / bottom sheet (or there is no
  //    host): render in the root overlay so the toast floats ABOVE the modal
  //    — e.g. copying an address from the accounts sheet on mobile home. The
  //    root overlay is mounted above the app's AppTheme, so capture the
  //    ambient theme here and re-provide it around the overlay toast;
  //    otherwise AppToast.build cannot resolve tokens and throws.
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay != null) {
    final themeElement = context
        .getElementForInheritedWidgetOfExactType<AppTheme>();
    final theme = (themeElement?.widget as AppTheme?)?.data;
    return _showOverlayToast(
      overlay,
      message,
      hiddenMessage: hiddenMessage,
      duration: duration,
      iconName: iconName,
      tone: tone,
      theme: theme,
      action: action,
      onDismiss: onDismiss,
    );
  }

  // 4. Last resort for overlay-less subtrees: the most recently active host,
  //    even if it is covered.
  if (fallbackState != null) {
    return fallbackState.show(
      message,
      hiddenMessage: hiddenMessage,
      duration: duration,
      iconName: iconName,
      tone: tone,
      action: action,
      onDismiss: onDismiss,
    );
  }
  assert(
    fallbackState != null,
    'showAppToast called without an AppToastHost ancestor.',
  );
  return null;
}

bool _canUseToastHostForContext(
  BuildContext toastContext,
  BuildContext hostContext,
) {
  final toastRoute = ModalRoute.of(toastContext);
  final hostRoute = ModalRoute.of(hostContext);
  if (toastRoute == null || hostRoute == null) return true;
  return identical(toastRoute, hostRoute);
}

VoidCallback _showOverlayToast(
  OverlayState overlay,
  String message, {
  required String? hiddenMessage,
  required Duration? duration,
  required String iconName,
  required AppToastTone tone,
  required AppThemeData? theme,
  AppToastAction? action,
  VoidCallback? onDismiss,
}) {
  final previousEntry = _AppToastHostState._fallbackOverlayEntry;
  // Replacing a toast still on screen swaps it in place, as the host does;
  // one that is already leaving gives way to a fresh entrance.
  final replacesVisibleToast =
      (previousEntry?.mounted ?? false) &&
      (_AppToastHostState._fallbackOverlayToastKey?.currentState?.isShowing ??
          false);
  if (previousEntry?.mounted ?? false) {
    previousEntry?.remove();
  }
  _AppToastHostState._fallbackOverlayEntry = null;

  final toastKey = GlobalKey<_OverlayAppToastState>();
  late final OverlayEntry entry;
  void remove() {
    if (_AppToastHostState._fallbackOverlayEntry == entry) {
      _AppToastHostState._fallbackOverlayEntry = null;
    }
    if (entry.mounted) entry.remove();
  }

  // The toast animates out and removes its entry once it has left. Before
  // its first build there is nothing to animate, so it goes at once.
  void dismiss() {
    final toast = toastKey.currentState;
    if (toast == null) {
      remove();
    } else {
      toast.hide();
    }
  }

  entry = OverlayEntry(
    builder: (_) => _OverlayAppToast(
      key: toastKey,
      message: message,
      hiddenMessage: hiddenMessage,
      iconName: iconName,
      tone: tone,
      duration: duration,
      theme: theme,
      action: action,
      animateIn: !replacesVisibleToast,
      onDismiss: dismiss,
      onHidden: remove,
      onUserDismiss: () {
        dismiss();
        onDismiss?.call();
      },
      onDisposed: () {
        if (_AppToastHostState._fallbackOverlayEntry == entry) {
          _AppToastHostState._fallbackOverlayEntry = null;
        }
      },
    ),
  );

  _AppToastHostState._fallbackOverlayEntry = entry;
  _AppToastHostState._fallbackOverlayToastKey = toastKey;
  overlay.insert(entry);
  return dismiss;
}

class _OverlayAppToast extends StatefulWidget {
  const _OverlayAppToast({
    required this.message,
    required this.hiddenMessage,
    required this.iconName,
    required this.tone,
    required this.duration,
    required this.theme,
    required this.onDismiss,
    required this.onDisposed,
    required this.onUserDismiss,
    required this.onHidden,
    this.action,
    this.animateIn = true,
    super.key,
  });

  final String message;
  final String? hiddenMessage;
  final String iconName;
  final AppToastTone tone;
  final Duration? duration;
  final AppThemeData? theme;
  final AppToastAction? action;
  final VoidCallback onDismiss;
  final VoidCallback onDisposed;
  final VoidCallback onUserDismiss;

  /// Runs once the toast has animated out.
  final VoidCallback onHidden;
  final bool animateIn;

  @override
  State<_OverlayAppToast> createState() => _OverlayAppToastState();
}

class _OverlayAppToastState extends State<_OverlayAppToast> {
  Timer? _timer;
  bool _showing = true;

  bool get isShowing => _showing;

  void hide() {
    if (!_showing) return;
    _timer?.cancel();
    setState(() => _showing = false);
  }

  @override
  void initState() {
    super.initState();
    final duration = widget.duration;
    if (duration != null) _timer = Timer(duration, widget.onDismiss);
  }

  @override
  void didUpdateWidget(_OverlayAppToast oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration ||
        oldWidget.onDismiss != widget.onDismiss) {
      _timer?.cancel();
      final duration = widget.duration;
      _timer = duration == null ? null : Timer(duration, widget.onDismiss);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.onDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topInset = math.max(
      AppSpacing.base,
      MediaQuery.paddingOf(context).top + AppSpacing.xs,
    );
    final theme = widget.theme;
    Widget toast = AppToast(
      message: widget.message,
      hiddenMessage: widget.hiddenMessage,
      iconName: widget.iconName,
      tone: widget.tone,
      onDismiss: widget.duration == null ? widget.onUserDismiss : null,
      action: widget.action == null
          ? null
          : AppToastAction(
              label: widget.action!.label,
              onPressed: () {
                widget.onDismiss();
                widget.action!.onPressed();
              },
            ),
    );
    // The root overlay sits above the app's AppTheme, so re-provide the
    // ambient theme captured at call time; otherwise AppToast cannot resolve
    // tokens here.
    if (theme != null) {
      toast = AppTheme(data: theme, child: toast);
    }
    return Positioned(
      top: topInset,
      left: 0,
      right: 0,
      child: _AppToastMotion(
        animateIn: widget.animateIn,
        onHidden: widget.onHidden,
        child: _showing
            ? IgnorePointer(
                ignoring: widget.action == null && widget.duration != null,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    child: toast,
                  ),
                ),
              )
            : null,
      ),
    );
  }
}

/// Drops the toast in from just above its resting place while fading it in,
/// and sends it back out the same way. A toast replacing one on screen swaps
/// in place; one shown while the last is still leaving turns it around from
/// where it is instead of restarting.
class _AppToastMotion extends StatefulWidget {
  const _AppToastMotion({
    required this.child,
    this.animateIn = true,
    this.onHidden,
  });

  /// The toast to show; null sends the last one out.
  final Widget? child;

  /// False starts [child] at rest, for a toast replacing a visible one.
  final bool animateIn;

  /// Runs once the toast has fully left.
  final VoidCallback? onHidden;

  @override
  State<_AppToastMotion> createState() => _AppToastMotionState();
}

class _AppToastMotionState extends State<_AppToastMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _animation;
  late final Animation<Offset> _offset;
  Widget? _child;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: AppToast.enterDuration,
      reverseDuration: AppToast.exitDuration,
      value: widget.child != null && !widget.animateIn ? 1 : 0,
    )..addStatusListener(_handleStatusChanged);
    // Flipped on the way out, so the exit eases out in time as well.
    _animation = CurvedAnimation(
      parent: _controller,
      curve: _kToastCurve,
      reverseCurve: _kToastCurve.flipped,
    );
    _offset = _animation.drive(
      Tween(begin: const Offset(0, -1), end: Offset.zero),
    );
    _child = widget.child;
    if (_child != null) _controller.forward();
  }

  @override
  void didUpdateWidget(_AppToastMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    final child = widget.child;
    if (child != null) {
      _child = child;
      _controller.forward();
    } else if (oldWidget.child != null) {
      _controller.reverse();
    }
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (status != AnimationStatus.dismissed || widget.child != null) return;
    setState(() => _child = null);
    final onHidden = widget.onHidden;
    if (onHidden != null) {
      // A toast hidden before its first frame settles during a build, and
      // the owner may remove an overlay entry; do that after the frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => onHidden());
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = _child;
    if (child == null) return const SizedBox.shrink();
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    return IgnorePointer(
      ignoring: widget.child == null,
      child: FadeTransition(
        opacity: _animation,
        // Screen readers get the live region from the first frame, as before.
        alwaysIncludeSemantics: true,
        // Reduced motion keeps the fade and drops the travel.
        child: reduceMotion
            ? child
            : SlideTransition(position: _offset, child: child),
      ),
    );
  }
}

class _AppToastScope extends InheritedWidget {
  const _AppToastScope({required this.state, required super.child});

  final _AppToastHostState state;

  @override
  bool updateShouldNotify(_AppToastScope oldWidget) => state != oldWidget.state;
}
