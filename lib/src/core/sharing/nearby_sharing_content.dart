import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../providers/account_provider.dart';
import '../../providers/app_security_provider.dart';
import '../../providers/payment_request_flow_provider.dart';
import '../../providers/rpc_endpoint_provider.dart';
import '../../providers/sync_keep_awake_provider.dart';
import '../l10n/l10n.dart';
import '../navigation/external_action_guard_provider.dart';
import '../navigation/route_owned_redirect.dart';
import 'nearby_sharing.dart';

/// Exposes only the visible, settled route's immutable sharing snapshot.
/// [uri] is explicit on Receive/Request; home tabs use the active shielded UA.
class NearbySharingContent extends ConsumerStatefulWidget {
  const NearbySharingContent({
    required this.path,
    required this.child,
    this.uri,
    this.accountUuid,
    this.network,
    this.useActiveAddress = false,
    this.receiveOnly = false,
    this.enabled = true,
    this.canReceive,
    super.key,
  });
  final String path;
  final Widget child;
  final String? uri;
  final String? accountUuid;
  final String? network;
  final bool useActiveAddress;
  final bool receiveOnly;
  final bool enabled;
  final bool Function()? canReceive;

  @override
  ConsumerState<NearbySharingContent> createState() =>
      _NearbySharingContentState();
}

class _NearbySharingContentState extends ConsumerState<NearbySharingContent> {
  final _owner = Object();
  late NearbySharingPublisher _publisher;
  GoRouter? _router;
  List<ModalRoute<dynamic>> _routes = [];
  final _observers = <RouteOwnedNavigationObserver>{};
  final _animations = <Animation<double>>{};
  AppLifecycleListener? _lifecycle;
  bool _visible = true;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    _publisher = ref.read(nearbySharingPublisherProvider);
    _visible = !{
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.detached,
    }.contains(WidgetsBinding.instance.lifecycleState);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final visible = !{
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        }.contains(state);
        // System sharing can make the scene temporarily inactive. Revoking
        // on that transition would invalidate the provider iOS is loading.
        if (visible != _visible) {
          _visible = visible;
          _invalidate();
        }
      },
    );
    ref.listenManual(nearbySharingSupportedProvider, (_, _) => _invalidate());
    ref.listenManual(nearbySharingEnabledProvider, (_, _) => _invalidate());
    ref.listenManual(accountProvider, (_, _) => _invalidate());
    ref.listenManual(appSecurityProvider, (_, _) => _invalidate());
    ref.listenManual(rpcEndpointProvider, (_, _) => _invalidate());
    ref.listenManual(paymentRequestFlowProvider, (_, _) => _invalidate());
    ref.listenManual(externalActionGuardProvider, (_, _) => _invalidate());
    ref.listenManual(
      syncKeepAwakePrivacyLockVisibleProvider,
      (_, _) => _invalidate(),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.maybeOf(context);
    if (!identical(router, _router)) {
      _router?.routerDelegate.removeListener(_invalidate);
      _router = router;
      _router?.routerDelegate.addListener(_invalidate);
    }
    final routes = <ModalRoute<dynamic>>[];
    var route = ModalRoute.of(context);
    while (route != null) {
      routes.add(route);
      final parent = route.navigator?.context;
      route = parent == null ? null : ModalRoute.of(parent);
    }
    _routes = routes;
    final observers = {
      for (final route in routes)
        ...?route.navigator?.widget.observers
            .whereType<RouteOwnedNavigationObserver>(),
    };
    for (final observer in _observers.difference(observers)) {
      observer.removeListener(_invalidate);
    }
    for (final observer in observers.difference(_observers)) {
      observer.addListener(_invalidate);
    }
    _observers
      ..clear()
      ..addAll(observers);
    final animations = {
      for (final route in routes) ...[
        ?route.animation,
        ?route.secondaryAnimation,
      ],
    };
    for (final animation in _animations.difference(animations)) {
      animation.removeStatusListener(_animationChanged);
    }
    for (final animation in animations.difference(_animations)) {
      animation.addStatusListener(_animationChanged);
    }
    _animations
      ..clear()
      ..addAll(animations);
    _invalidate();
  }

  @override
  void didUpdateWidget(NearbySharingContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri ||
        oldWidget.accountUuid != widget.accountUuid ||
        oldWidget.network != widget.network ||
        oldWidget.path != widget.path ||
        oldWidget.useActiveAddress != widget.useActiveAddress ||
        oldWidget.receiveOnly != widget.receiveOnly ||
        oldWidget.enabled != widget.enabled) {
      _invalidate();
    }
  }

  void _animationChanged(AnimationStatus _) => _invalidate();

  void _invalidate() {
    _publisher.release(_owner);
    if (!mounted || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _publish();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool get _eligible =>
      mounted &&
      !(!widget.enabled ||
          !_visible ||
          _router == null ||
          _router!.routerDelegate.currentConfiguration.uri.path !=
              widget.path ||
          _routes.isEmpty ||
          !_routes.every((r) => r.isActive && r.isCurrent) ||
          _observers.any(
            (o) => o.hasDepartingRoutes || o.nativeGestureInProgress,
          ) ||
          _routes.any(
            (r) =>
                r.animation?.status != AnimationStatus.completed ||
                (r.secondaryAnimation?.value ?? 0) != 0,
          ) ||
          ref.read(nearbySharingSupportedProvider).asData?.value != true ||
          !ref.read(nearbySharingEnabledProvider) ||
          !ref.read(appSecurityProvider).isUnlocked ||
          ref.read(syncKeepAwakePrivacyLockVisibleProvider) ||
          ref.read(paymentRequestFlowProvider) != null ||
          ref.read(externalActionGuardProvider).activeHoldCount != 0 ||
          ref.read(externalActionGuardProvider).pendingNavigationCount != 0);

  bool _canReceive() => _eligible && (widget.canReceive?.call() ?? true);

  void _publish() {
    if (!_canReceive()) return;
    final account = ref.read(accountProvider).asData?.value;
    final id = account?.activeAccountUuid;
    if (id == null) return;
    final network = ref.read(rpcEndpointProvider).networkName;
    final String? uri;
    if (widget.receiveOnly) {
      _publisher.publish(
        _owner,
        null,
        context.l10n.nearbySharingRequestTitle,
        canReceive: _canReceive,
      );
      return;
    }
    if (widget.useActiveAddress) {
      final address = account?.activeAddress;
      uri = address == null || address.isEmpty ? null : 'zcash:$address';
    } else {
      if (widget.accountUuid != id || widget.network != network) return;
      uri = widget.uri;
    }
    if (uri == null || !uri.startsWith('zcash:') || uri.length <= 6) return;
    _publisher.publish(
      _owner,
      uri,
      context.l10n.nearbySharingRequestTitle,
      canReceive: _canReceive,
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;

  @override
  void dispose() {
    _publisher.release(_owner);
    _lifecycle?.dispose();
    _router?.routerDelegate.removeListener(_invalidate);
    for (final observer in _observers) {
      observer.removeListener(_invalidate);
    }
    for (final animation in _animations) {
      animation.removeStatusListener(_animationChanged);
    }
    super.dispose();
  }
}
