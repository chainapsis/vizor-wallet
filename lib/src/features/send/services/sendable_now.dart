import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/quantum_safe_discovery_provider.dart'
    show quantumSafeWalletDbPathProvider;
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;

/// A payment without its amount, as Max takes it.
typedef SendableNowRequest = ({
  String account,
  String address,
  String fundingPool,
  String memo,
});

/// The amount that Max would fill in. It fails if the account can't send
/// anything now, and is read again when the balance changes.
final sendableNowProvider = FutureProvider.autoDispose
    .family<BigInt, SendableNowRequest>((ref, request) async {
      final network = ref.watch(
        rpcEndpointProvider.select((value) => value.networkName),
      );
      ref.watch(
        syncProvider.select((value) {
          final sync = (value.value ?? SyncState()).scopedToAccount(
            request.account,
          );
          return (
            sync.spendableBalance,
            sync.ironwoodBalance,
            sync.oldKeys,
            sync.displaySpendableFreshness,
          );
        }),
      );
      final loadPath = ref.watch(quantumSafeWalletDbPathProvider);
      final estimate = await ref
          .read(syncProvider.notifier)
          .runWithAuthoritativeSpendable(
            accountUuid: request.account,
            operation: () async => rust_sync.estimateSendMax(
              dbPath: await loadPath(),
              network: network,
              accountUuid: request.account,
              fundingPool: request.fundingPool,
              toAddress: request.address,
              memo: request.memo.isEmpty ? null : request.memo,
            ),
          );
      return estimate.amountZatoshi;
    }, retry: (_, _) => null);

/// The amount of [sendableNowProvider] as a message shows it, masked in
/// privacy mode. Null until it is known, and if nothing can be sent. Call from
/// build.
String? watchSendableNowText(WidgetRef ref, SendableNowRequest request) {
  final amount = ref.watch(sendableNowProvider(request)).unwrapPrevious().value;
  if (amount == null || amount <= BigInt.zero) return null;
  return hideAmountIfPrivacyMode(
    ZecAmount.fromZatoshi(
      amount,
    ).pretty(denomStyle: ZecDenomStyle.upper).toString(),
    privacyModeEnabled: ref.watch(privacyModeProvider),
  );
}
