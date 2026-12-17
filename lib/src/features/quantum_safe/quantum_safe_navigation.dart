import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/navigation/mobile_destinations.dart';
import '../send/models/send_prefill_args.dart';
import '../send/services/send_flow.dart';

const kQuantumSafeStorageRoute = '/settings/quantum-safe-storage';
const kQuantumSafeHowItWorksRoute = '$kQuantumSafeStorageRoute/how-it-works';
const kQuantumSafeMoveInRoute = '$kQuantumSafeStorageRoute/move-in';
const kQuantumSafeBeforeMoveRoute = '$kQuantumSafeMoveInRoute/before';

/// The `/send` extra that opens Send on the vault's funds. Call it as that
/// Send opens from [context]: it notes where the Send starts in
/// [vaultFlowOriginProvider].
SendPrefillArgs vaultSendPrefill(BuildContext context) {
  ProviderScope.containerOf(
    context,
    listen: false,
  ).read(vaultFlowOriginProvider.notifier).note(GoRouter.of(context));
  return SendPrefillArgs(
    id: newSendFlowId(),
    source: kPostQuantumVaultPrefillSource,
    address: '',
  );
}

bool _contains(List<RouteMatchBase> matches, String location) =>
    matches.any((match) {
      if (match is ImperativeRouteMatch) {
        return _contains(match.matches.matches, location);
      }
      if (match is ShellRouteMatch) {
        return _contains(match.matches, location);
      }
      return match is RouteMatch && match.matchedLocation == location;
    });

/// The Vault or Home, whichever the routes on [router] show a vault flow
/// started from.
String? _vaultFlowOrigin(GoRouter router) {
  final matches = router.routerDelegate.currentConfiguration.matches;
  return _contains(matches, kQuantumSafeStorageRoute)
      ? kQuantumSafeStorageRoute
      : _contains(matches, '/home')
      ? '/home'
      : null;
}

/// Where a vault Send started, noted when it opens, for exits whose routes no
/// longer show it. A payment-request card's Review or Edit and a desktop
/// Keystone payment's status page replace every route.
final vaultFlowOriginProvider =
    NotifierProvider<VaultFlowOriginNotifier, String?>(
      VaultFlowOriginNotifier.new,
    );

class VaultFlowOriginNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Notes where the flow on [router] started, when its routes still show it.
  void note(GoRouter router) {
    final origin = _vaultFlowOrigin(router);
    if (origin != null) state = origin;
  }

  /// Returns the noted origin and forgets it.
  String? take() {
    final origin = state;
    state = null;
    return origin;
  }
}

/// Ends only the Vault flow. Keep the mounted Vault and its Home/Settings
/// origin underneath it, including the originating tab's state. A vault Send
/// that Home opened has no Vault underneath, so it returns to Home. When the
/// routes under the flow are gone, [vaultFlowOriginProvider] says where it
/// started.
void returnToQuantumSafeStorage(BuildContext context) {
  final router = GoRouter.of(context);
  final noted = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(vaultFlowOriginProvider.notifier).take();
  final origin = _vaultFlowOrigin(router);
  if (origin != null) {
    while (router.canPop() && mobileVisiblePath(router) != origin) {
      router.pop();
    }
    return;
  }
  if (noted == '/home') {
    router.go('/home');
    return;
  }
  // A restored/rootless flow has no origin to reveal. Give its Vault a
  // settings page underneath it so Back remains meaningful.
  router.go('/settings');
  unawaited(router.push<void>(kQuantumSafeStorageRoute));
}
