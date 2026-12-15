import 'package:go_router/go_router.dart';
import '../send/services/send_flow.dart';
import 'quantum_safe_navigation.dart';
import 'screens/quantum_safe_storage_screens.dart';
import 'screens/quantum_vault_flow.dart';

List<RouteBase> buildPostQuantumDesktopRoutes() => [
  GoRoute(
    path: kQuantumSafeStorageRoute,
    builder: (_, _) => const QuantumVaultStorageRoute(),
  ),
  GoRoute(
    path: kQuantumSafeHowItWorksRoute,
    builder: (_, _) => const QuantumSafeHowItWorksScreen(),
  ),
  GoRoute(
    path: kQuantumVaultAddressRoute,
    builder: (_, _) => const QuantumVaultAddressRoute(),
  ),
  GoRoute(
    path: kQuantumVaultMoveOutRoute,
    builder: (_, _) => const QuantumVaultMoveOutRoute(),
  ),
  GoRoute(
    path: kQuantumSafeMoveInRoute,
    builder: (_, _) => const QuantumVaultMoveInRoute(),
  ),
  GoRoute(
    path: kQuantumSafeBeforeMoveRoute,
    builder: (_, s) => switch (s.extra) {
      final QuantumVaultMoveDraft draft => QuantumVaultBeforeMoveRoute(
        draft: draft,
      ),
      _ => const QuantumVaultMoveInRoute(),
    },
  ),
  GoRoute(
    path: kQuantumVaultReviewRoute,
    builder: (_, s) => switch (s.extra) {
      final SendReviewArgs args => QuantumVaultReviewRoute(args: args),
      _ => const QuantumVaultMoveInRoute(),
    },
  ),
];
