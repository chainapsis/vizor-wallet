import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;

import '../l10n/l10n.dart';
import '../layout/app_form_factor.dart';
import '../theme/app_theme.dart';

class MobileExitBackGuard {
  MobileExitBackGuard({TargetPlatform? platform, DateTime Function()? now})
    : _platform = platform,
      _now = now ?? DateTime.now;

  static const confirmationWindow = Duration(seconds: 2);

  final TargetPlatform? _platform;
  final DateTime Function() _now;

  DateTime? _lastBackAt;
  String? _lastLocation;
  Timer? _resetTimer;

  bool get enabled =>
      kAppFormFactor == AppFormFactor.mobile &&
      (_platform ?? defaultTargetPlatform) == TargetPlatform.android;

  bool requestExit(
    BuildContext context, {
    required String location,
    OverlayState? overlay,
  }) {
    if (!enabled) return true;

    final now = _now();
    final previousBackAt = _lastBackAt;
    final confirmed =
        _lastLocation == location &&
        previousBackAt != null &&
        now.difference(previousBackAt) <= confirmationWindow;

    if (confirmed) {
      reset();
      _MobileExitBackHintOverlay.dismiss();
      return true;
    }

    _lastBackAt = now;
    _lastLocation = location;
    _scheduleReset();
    _MobileExitBackHintOverlay.show(context, overlay: overlay);
    return false;
  }

  void reset() {
    _resetTimer?.cancel();
    _resetTimer = null;
    _lastBackAt = null;
    _lastLocation = null;
  }

  void _scheduleReset() {
    _resetTimer?.cancel();
    _resetTimer = Timer(confirmationWindow, () {
      _resetTimer = null;
      _lastBackAt = null;
      _lastLocation = null;
    });
  }

  static void dismissVisibleHint() {
    _MobileExitBackHintOverlay.dismiss();
  }
}

class MobileExitBackDispatcher extends RootBackButtonDispatcher {
  MobileExitBackDispatcher({
    required MobileExitBackGuard exitBackGuard,
    required GlobalKey<NavigatorState> navigatorKey,
    required bool Function() canPop,
    required String Function() currentLocation,
    bool Function()? handleBackAboveRouter,
  }) : _exitBackGuard = exitBackGuard,
       _navigatorKey = navigatorKey,
       _canPop = canPop,
       _currentLocation = currentLocation,
       _handleBackAboveRouter = handleBackAboveRouter {
    if (_exitBackGuard.enabled) {
      _lifecycleListener = AppLifecycleListener(
        onInactive: _clearExitBackGuard,
        onHide: _clearExitBackGuard,
        onPause: _clearExitBackGuard,
        onShow: _clearExitBackGuard,
        onResume: _clearExitBackGuard,
      );
    }
  }

  final MobileExitBackGuard _exitBackGuard;
  final GlobalKey<NavigatorState> _navigatorKey;
  final bool Function() _canPop;
  final String Function() _currentLocation;

  /// Modal layers mounted *above* the `Router`, given the back press first.
  ///
  /// A `PopScope` only works below a `ModalRoute`, so anything hosted from
  /// `MaterialApp.router`'s `builder` — the payment-request card — is
  /// invisible to the route layer and would otherwise let a back press
  /// navigate, or exit the app, underneath itself. Returns true when the
  /// layer consumed the press.
  final bool Function()? _handleBackAboveRouter;

  AppLifecycleListener? _lifecycleListener;

  bool handleNavigationNotification(NavigationNotification notification) {
    if (!_exitBackGuard.enabled) {
      unawaited(
        SystemNavigator.setFrameworkHandlesBack(notification.canHandlePop),
      );
      return true;
    }

    unawaited(SystemNavigator.setFrameworkHandlesBack(true));
    return true;
  }

  @override
  Future<bool> invokeCallback(Future<bool> defaultValue) async {
    // Above-router modals answer first, on every platform this dispatcher
    // runs on: they are drawn over the whole route stack, so a press that
    // reached anything underneath them would act on a screen the user cannot
    // even see.
    if (_handleBackAboveRouter?.call() ?? false) {
      _clearExitBackGuard();
      return true;
    }
    if (!_exitBackGuard.enabled) {
      return super.invokeCallback(defaultValue);
    }

    // Some flows are flat, top-level routes that replace each other with `go`,
    // so their screens routinely sit on a stack that cannot pop. Offering the
    // route layer the back press first is what lets their `PopScope` handlers
    // run at all; without it a mid-flow back press skips straight to the exit
    // hint and a second press quits the app. The list is pinned on purpose:
    // every other screen keeps the existing "root back means exit" behaviour,
    // which has not been audited for `PopScope` dependencies.
    if (_canPop() || _routeLayerHandlesRootBack(_currentLocation())) {
      final handledByRoute = await super.invokeCallback(
        Future<bool>.value(false),
      );
      if (handledByRoute) {
        _clearExitBackGuard();
        return true;
      }
    }

    final context = _navigatorKey.currentContext;
    final overlay = _navigatorKey.currentState?.overlay;
    if (context == null || overlay == null) return false;
    if (!context.mounted) return false;

    if (_exitBackGuard.requestExit(
      context,
      location: _currentLocation(),
      overlay: overlay,
    )) {
      unawaited(SystemNavigator.pop());
    }
    return true;
  }

  /// Flows whose screens own the root back press through their own
  /// `PopScope`.
  ///
  /// `/migration` replaces its steps with `go`. `/send` is normally pushed
  /// from home (so `_canPop()` already covers it), but a `zcash:` payment URI
  /// opens it with `go` as well, which makes `/send` the entire stack: the
  /// send screen's `PopScope` is then the only thing that can send the press
  /// to its own step fallback instead of exiting the app. `/receive` is
  /// likewise opened with `go` after Quantum-Safe pairing, where its
  /// `PopScope` falls back to `/home`. `/payment-links`
  /// is opened with `go` by an incoming Card link too, so it gets the same.
  /// Create credentials and the phrase restored by Back also replace their
  /// route stack; their scopes must handle navigation and block Back during
  /// durable account setup.
  /// Restored swap receipts can also be the only route; their scope returns
  /// to the explicit origin rather than offering to exit from a detail page.
  static const _rootBackFlowPrefixes = [
    '/migration',
    '/send',
    '/receive',
    '/payment-links',
    '/gift',
    '/onboarding/secret-passphrase',
    '/onboarding/set-passcode',
    '/add-account',
    '/activity/swap',
  ];

  static bool _routeLayerHandlesRootBack(String location) {
    final path = Uri.tryParse(location)?.path ?? location;
    return _rootBackFlowPrefixes.any(
      (prefix) => path == prefix || path.startsWith('$prefix/'),
    );
  }

  void dispose() {
    _lifecycleListener?.dispose();
    _clearExitBackGuard();
  }

  void _clearExitBackGuard() {
    _exitBackGuard.reset();
    MobileExitBackGuard.dismissVisibleHint();
  }
}

class _MobileExitBackHintOverlay {
  static OverlayEntry? _entry;
  static Timer? _timer;

  static void show(BuildContext context, {OverlayState? overlay}) {
    final targetOverlay =
        overlay ?? Overlay.maybeOf(context, rootOverlay: true);
    if (targetOverlay == null) return;

    final themeElement = context
        .getElementForInheritedWidgetOfExactType<AppTheme>();
    final theme =
        (themeElement?.widget as AppTheme?)?.data ??
        (MediaQuery.platformBrightnessOf(context) == Brightness.dark
            ? AppThemeData.dark
            : AppThemeData.light);

    final message = context.l10n.appExitBackHint;

    dismiss();

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => AppTheme(
        data: theme,
        child: _MobileExitBackHint(message: message),
      ),
    );
    _entry = entry;
    targetOverlay.insert(entry);
    _timer = Timer(MobileExitBackGuard.confirmationWindow, dismiss);
  }

  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    final entry = _entry;
    _entry = null;
    if (entry?.mounted ?? false) {
      entry?.remove();
    }
  }
}

class _MobileExitBackHint extends StatelessWidget {
  const _MobileExitBackHint({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bottomInset = math.max(
      MediaQuery.viewInsetsOf(context).bottom,
      MediaQuery.viewPaddingOf(context).bottom,
    );

    return Positioned.fill(
      child: IgnorePointer(
        child: SafeArea(
          minimum: EdgeInsets.fromLTRB(
            AppSpacing.sm,
            AppSpacing.sm,
            AppSpacing.sm,
            bottomInset + AppSpacing.sm,
          ),
          child: Align(
            alignment: const Alignment(0, 0.35),
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0, end: 1),
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              builder: (context, value, child) => Opacity(
                opacity: value,
                child: Transform.translate(
                  offset: Offset(0, (1 - value) * AppSpacing.xs),
                  child: child,
                ),
              ),
              child: DecoratedBox(
                key: const ValueKey('mobile_exit_back_hint_surface'),
                decoration: BoxDecoration(
                  color: colors.background.inverse,
                  borderRadius: BorderRadius.circular(AppRadii.small),
                  boxShadow: [
                    BoxShadow(
                      color: colors.shadows.regular,
                      offset: const Offset(0, 8),
                      blurRadius: 24,
                    ),
                  ],
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.s,
                  ),
                  child: Text(
                    message,
                    key: const ValueKey('mobile_exit_back_hint_text'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.inverse,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
