import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/account_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/chain_upgrade_provider.dart';
import '../../../providers/network_upgrade_window_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../send/services/note_consolidation_service.dart';
import '../services/nu9_preparation_dismissal.dart';

final nu8PreparationWindowCheckProvider = Provider(
  (_) => rust_sync.isNu8PreparationWindow,
);

/// Never infer NU8 from Ironwood activation or a cached post-quantum flag:
/// those remain true on NU9. Fail closed if the server and wallet disagree.
final nu9PreparationWindowProvider = FutureProvider.autoDispose<bool>((
  ref,
) async {
  final endpoint = ref.watch(
    rpcEndpointFailoverProvider.select(
      (s) => s.automaticReady && !s.automaticProvisional ? s.current : null,
    ),
  );
  final tip = ref.watch(
    syncProvider.select((s) => s.asData?.value.chainTipHeight),
  );
  if (endpoint == null ||
      tip == null ||
      tip <= 0 ||
      ref.watch(networkUpgradeWindowProvider).holdsTransactions) {
    return false;
  }

  final timer = Timer(const Duration(minutes: 1), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  final check = ref.watch(nu8PreparationWindowCheckProvider);
  // A tap may refresh the public observation as the card disappears.
  final keepAlive = ref.keepAlive();
  try {
    final status = await ref.watch(chainUpgradeStatusGetterProvider)(
      lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
      network: endpoint.networkName,
    );
    return ref.mounted &&
        status.endpointMatchesNetwork &&
        status.network == endpoint.networkName &&
        status.tipHeight == BigInt.from(tip) &&
        status.lightwalletdReportedHeight == status.tipHeight &&
        // Servers may advertise the *next* upgrade, or no name on cold boot.
        (status.lightwalletdUpgradeHeight > status.tipHeight ||
            status.lightwalletdUpgradeName.isEmpty ||
            status.lightwalletdUpgradeName.toUpperCase() == 'NU8') &&
        check(
          network: status.network,
          tipHeight: status.tipHeight,
          consensusBranchId: status.lightwalletdConsensusBranchId,
          upgradeHeight: status.lightwalletdUpgradeHeight,
        );
  } catch (_) {
    return false;
  } finally {
    keepAlive.close();
  }
});

/// Cheap guards shared by Home and the explicit review action. The planner
/// independently checks pool eligibility, pending transactions and note count.
final nu9PreparationAccountProvider = Provider.autoDispose<String?>((ref) {
  if (!ref.watch(appSecurityProvider.select((s) => s.isUnlocked))) return null;
  final account = ref.watch(accountProvider);
  final active = account.asData?.value.activeAccount;
  if (account.isLoading || active == null) return null;
  final network = ref.watch(
    rpcEndpointFailoverProvider.select((s) => s.current.networkName),
  );
  if (!SignerCapabilities.of(
    active,
    network: network,
  ).allows(SignerCapability.ordinarySend)) {
    return null;
  }
  final uuid = active.uuid;
  final eligible = ref.watch(
    syncProvider.select((value) {
      final sync = value.asData?.value;
      return !value.isLoading &&
          sync != null &&
          sync.accountUuid == uuid &&
          sync.hasSettledSpendableBalance &&
          (sync.ironwoodBalance > BigInt.zero ||
              sync.orchardBalance > BigInt.zero) &&
          !sync.recentTransactions.any(
            (tx) =>
                tx.txKind == 'consolidation' &&
                !tx.expiredUnmined &&
                tx.minedHeight == BigInt.zero,
          );
    }),
  );
  return eligible ? uuid : null;
});

typedef Nu9PreparationReminder = ({
  String accountUuid,
  bool hardware,
  Nu9PreparationDismissal dismissal,
});

/// Only the account and dismissal handle reach the card, never the quote.
final nu9PreparationReminderProvider =
    FutureProvider.autoDispose<Nu9PreparationReminder?>((ref) async {
      final uuid = ref.watch(nu9PreparationAccountProvider);
      if (uuid == null) return null;
      final network = ref.watch(
        rpcEndpointFailoverProvider.select((s) => s.current.networkName),
      );
      final hardware = ref.watch(
        accountProvider.select(
          (s) => s.asData?.value.activeAccount?.isHardware,
        ),
      );
      if (hardware == null) return null;
      final dismissal = Nu9PreparationDismissal(network, uuid);
      try {
        if (await dismissal.isDismissed() || !ref.mounted) return null;
        // The same public tip request runs regardless of how many notes there are.
        final inWindow = await ref.watch(nu9PreparationWindowProvider.future);
        if (!ref.mounted || !inWindow) return null;
        final quote = await ref
            .watch(noteConsolidationServiceProvider)
            .loadNu9Preparation(accountUuid: uuid);
        if (!ref.mounted || quote == null) return null;
        return (accountUuid: uuid, hardware: hardware, dismissal: dismissal);
      } catch (_) {
        // Optional advice must never interrupt Home or trigger error retries.
        return null;
      }
    });
