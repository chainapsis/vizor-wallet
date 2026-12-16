import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import '../../core/navigation/mobile_destinations.dart';
import '../send/models/send_prefill_args.dart';
import '../send/services/send_flow.dart';

const kQuantumSafeStorageRoute = '/settings/quantum-safe-storage';
const kQuantumSafeHowItWorksRoute = '$kQuantumSafeStorageRoute/how-it-works';
const kQuantumSafeMoveInRoute = '$kQuantumSafeStorageRoute/move-in';
const kQuantumSafeBeforeMoveRoute = '$kQuantumSafeMoveInRoute/before';

/// The `/send` extra that opens Send on the vault's funds.
SendPrefillArgs vaultSendPrefill() => SendPrefillArgs(
  id: newSendFlowId(),
  source: kPostQuantumVaultPrefillSource,
  address: '',
);

bool _containsVault(List<RouteMatchBase> matches) => matches.any((match) {
  if (match is ImperativeRouteMatch) {
    return _containsVault(match.matches.matches);
  }
  if (match is ShellRouteMatch) {
    return _containsVault(match.matches);
  }
  return match is RouteMatch &&
      match.matchedLocation == kQuantumSafeStorageRoute;
});

/// Ends only the Vault flow. Keep the mounted Vault and its Home/Settings
/// origin underneath it, including the originating tab's state.
void returnToQuantumSafeStorage(BuildContext context) {
  final router = GoRouter.of(context);
  if (_containsVault(router.routerDelegate.currentConfiguration.matches)) {
    while (router.canPop() &&
        mobileVisiblePath(router) != kQuantumSafeStorageRoute) {
      router.pop();
    }
    return;
  }
  // A restored/rootless flow has no origin to reveal. Give its Vault a
  // settings page underneath it so Back remains meaningful.
  router.go('/settings');
  unawaited(router.push<void>(kQuantumSafeStorageRoute));
}
