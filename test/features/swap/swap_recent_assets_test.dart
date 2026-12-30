import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/swap/domain/swap_asset.dart';
import 'package:zcash_wallet/src/features/swap/domain/swap_intent_status.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_intent.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_recent_assets.dart';

SwapAsset _asset(String id, String symbol, String chain) =>
    SwapAsset.live(assetId: id, symbol: symbol, blockchain: chain, decimals: 6);

final _baseUsdc = _asset('base-usdc', 'USDC', 'base');
final _tronUsdt = _asset('tron-usdt', 'USDT', 'tron');
final _hyperA = _asset('hyper-a', 'USDC', 'hypercore');
final _hyperB = _asset('hyper-b', 'USDC', 'hypercore');
final _listed = [_baseUsdc, _tronUsdt, _hyperA, _hyperB];

SwapIntent _intent(
  SwapAsset asset, {
  int day = 1,
  SwapIntentStatus status = SwapIntentStatus.complete,
  String? broadcast,
}) => SwapIntent(
  id: '${asset.identityKey}-$day',
  pair: '',
  sellAmount: '',
  receiveEstimate: '',
  provider: '',
  status: status,
  nextAction: '',
  externalAsset: asset,
  broadcastStatus: broadcast,
  depositTxHash: broadcast == null ? null : 'hash',
  createdAt: DateTime(2026, 12, day),
);

/// What a record saved without the provider's asset id reads back as.
SwapAsset _withoutId(SwapAsset asset) => SwapAsset.fromPersistedJson({
  ...asset.toPersistedJson(),
  'name': 'saved-${asset.name}',
  'assetId': null,
})!;

void main() {
  test('lists each asset once, by its latest swap', () {
    expect(
      recentSwapAssets(
        intents: [
          _intent(_baseUsdc, day: 1),
          _intent(_tronUsdt, day: 2),
          _intent(_baseUsdc, day: 3),
        ],
        assets: _listed,
      ),
      [_baseUsdc, _tronUsdt],
    );
  });

  test('counts only swaps that moved funds', () {
    for (final status in SwapIntentStatus.values) {
      final counted =
          status == SwapIntentStatus.complete ||
          status == SwapIntentStatus.depositObserved ||
          status == SwapIntentStatus.processing;
      expect(
        recentSwapAssets(
          intents: [_intent(_baseUsdc, status: status)],
          assets: _listed,
        ),
        counted ? [_baseUsdc] : isEmpty,
        reason: status.name,
      );
    }
    expect(
      recentSwapAssets(
        intents: [
          _intent(
            _baseUsdc,
            status: SwapIntentStatus.awaitingDeposit,
            broadcast: SwapDepositBroadcastStatus.broadcasted,
          ),
        ],
        assets: _listed,
      ),
      [_baseUsdc],
    );
  });

  test('leaves out an asset that is no longer offered', () {
    expect(
      recentSwapAssets(
        intents: [_intent(_asset('gone', 'USDT', 'tron'))],
        assets: _listed,
      ),
      isEmpty,
    );
  });

  test('a record without an asset id never guesses between two contracts', () {
    final found = recentSwapAssets(
      intents: [
        _intent(_withoutId(_baseUsdc)),
        _intent(_withoutId(_hyperA), day: 2),
      ],
      assets: _listed,
    );
    expect(found, [_baseUsdc]);
    // The listed entry itself, which quotes need for its asset id.
    expect(identical(found.single, _baseUsdc), isTrue);
  });
}
