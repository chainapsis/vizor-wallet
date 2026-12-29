import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_state_provider.dart';

/// Saved swaps in memory, whose writes a test can fail.
class HardwareDepositActivityStore implements SwapActivityStore {
  var records = <SwapIntentRecord>[];
  var failSaves = false;

  /// The deposit hash saved for [intentId], or null when it is not saved.
  String? savedTxid(String intentId) => [
    for (final record in records)
      if (record.id == intentId) record.depositTxHash,
  ].firstOrNull;

  @override
  Future<List<SwapIntentRecord>> loadRecords({
    required String accountUuid,
  }) async => records;

  @override
  Future<void> saveRecords({
    required String accountUuid,
    required List<SwapIntentRecord> records,
  }) async {
    if (failSaves) throw StateError('Secure storage is unavailable.');
    this.records = records;
  }

  @override
  Future<void> deleteForAccount({required String accountUuid}) async =>
      records = [];
}

/// The real swap notifier over a fixed first state: it loads, polls and
/// prices nothing, but saves, drops and locks orders as the app does.
class HardwareDepositSwapNotifier extends SwapNotifier {
  HardwareDepositSwapNotifier({this.order});

  /// The order whose deposit is not signed yet.
  final SwapIntent? order;

  @override
  SwapState build() => const SwapState(
    direction: SwapDirection.zecToExternal,
    amountText: '',
    receiveAmountText: '',
    destinationText: '',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: [],
  ).copyWith(pendingHardwareSigningIntent: order);
}

List<Override> hardwareDepositOrderOverrides(
  HardwareDepositActivityStore store, {
  SwapIntent? order,
}) => [
  swapActivityStoreProvider.overrideWithValue(store),
  swapStateProvider.overrideWith(
    () => HardwareDepositSwapNotifier(order: order),
  ),
];
