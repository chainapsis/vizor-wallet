import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_deposit_broadcast_result.dart';
import 'package:zcash_wallet/src/features/swap/models/swap_models.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_activity_store.dart';
import 'package:zcash_wallet/src/features/swap/providers/swap_composer_preferences_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppSecureStore secureStore;
  late SwapActivityStore activityStore;
  late SwapComposerPreferencesStore preferencesStore;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    secureStore = AppSecureStore.instance;
    await secureStore.deleteAll();
    activityStore = AppSecureStoreSwapActivityStore(secureStore);
    preferencesStore = AppSecureStoreSwapComposerPreferencesStore(secureStore);
  });

  tearDown(() async {
    await secureStore.deleteAll();
  });

  test('round-trips the swap activity fields needed for recovery', () async {
    final intent = SwapIntent(
      id: 't1deposit',
      pair: 'ZEC -> USDC',
      sellAmount: '1.5000 ZEC',
      sellAmountBaseUnits: BigInt.from(150000000),
      receiveEstimate: '105.25 USDC',
      provider: 'NEAR Intents',
      status: SwapIntentStatus.processing,
      nextAction: 'Swap is processing',
      direction: SwapDirection.zecToExternal,
      externalAsset: SwapAsset.usdc,
      depositAddress: 't1deposit',
      depositMemo: 'memo-7',
      depositTxHash: 'zec-txid',
      providerQuoteId: 'quote-1',
      swapFeeText: 'Included in shown rate',
      totalFeesText: '0.01005 ZEC',
      realisedSlippageText: '0.0525 USDC (0.05%)',
      slippageToleranceText: '0.015 ZEC (1.0%)',
      minimumReceiveText: '104.1975 USDC',
      providerStatusRaw: 'PROCESSING',
      nearIntentHash: 'intent-hash-1',
      originChainTxHash: 'origin-chain-tx-1',
      destinationChainTxHash: 'destination-chain-tx-1',
      providerRefundInfo: const SwapProviderRefundInfo(
        minimumDepositText: '1.485 ZEC',
        refundFeeText: '0.0001 ZEC',
        recordedRefundFeeText: '0.0001 ZEC',
        depositedAmountText: '1.5 ZEC',
        refundedAmountText: '0.01 ZEC',
        refundReason: 'UNUSED_INPUT',
      ),
      fiatValueBasis: SwapFiatValueBasis(
        sellUsdUnitPrice: 70.1666666667,
        receiveUsdUnitPrice: 1,
        capturedAt: DateTime.utc(2026, 5, 7, 10),
      ),
      lastStatusCheckedAt: DateTime.utc(2026, 5, 7, 10, 30),
      statusError: const SwapLiteralMessage('temporary status refresh failure'),
      oneClickRecipient: '0xrecipient',
      oneClickRefundTo: 'u1refund',
      userExternalContactId: 'contact-second',
      depositDeadline: DateTime.utc(2026, 5, 7, 12),
      accountUuid: 'account-1',
      payMode: true,
      privateAddress: true,
      swapRefundIndex: BigInt.zero,
      walletReleased: true,
      confidential: true,
      broadcastStatus: SwapDepositBroadcastStatus.broadcastedStorageFailed,
    );

    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [SwapIntentRecord.fromIntent(intent)],
    );

    final restored = await activityStore.loadRecords(accountUuid: 'account-1');

    expect(restored, hasLength(1));
    expect(restored.single.id, 't1deposit');
    expect(restored.single.accountUuid, 'account-1');
    expect(restored.single.direction, SwapDirection.zecToExternal);
    expect(restored.single.externalAsset, SwapAsset.usdc);
    expect(restored.single.pairText, 'ZEC -> USDC');
    expect(restored.single.sellAmountText, '1.5000 ZEC');
    expect(restored.single.sellAmountBaseUnits, BigInt.from(150000000));
    expect(restored.single.receiveEstimateText, '105.25 USDC');
    expect(restored.single.depositAddress, 't1deposit');
    expect(restored.single.depositMemo, 'memo-7');
    expect(restored.single.depositTxHash, 'zec-txid');
    expect(restored.single.providerQuoteId, 'quote-1');
    expect(restored.single.swapFeeText, 'Included in shown rate');
    expect(restored.single.totalFeesText, '0.01005 ZEC');
    expect(restored.single.realisedSlippageText, '0.0525 USDC (0.05%)');
    expect(restored.single.slippageToleranceText, '0.015 ZEC (1.0%)');
    expect(restored.single.minimumReceiveText, '104.1975 USDC');
    expect(restored.single.providerStatusRaw, 'PROCESSING');
    expect(restored.single.nearIntentHash, 'intent-hash-1');
    expect(restored.single.originChainTxHash, 'origin-chain-tx-1');
    expect(restored.single.destinationChainTxHash, 'destination-chain-tx-1');
    expect(restored.single.providerRefundInfo?.minimumDepositText, '1.485 ZEC');
    expect(restored.single.providerRefundInfo?.refundFeeText, '0.0001 ZEC');
    expect(
      restored.single.providerRefundInfo?.recordedRefundFeeText,
      '0.0001 ZEC',
    );
    expect(restored.single.providerRefundInfo?.depositedAmountText, '1.5 ZEC');
    expect(restored.single.providerRefundInfo?.refundedAmountText, '0.01 ZEC');
    expect(restored.single.providerRefundInfo?.refundReason, 'UNUSED_INPUT');
    expect(restored.single.fiatValueBasis?.sellUsdUnitPrice, 70.1666666667);
    expect(restored.single.fiatValueBasis?.receiveUsdUnitPrice, 1);
    expect(
      restored.single.fiatValueBasis?.capturedAt,
      DateTime.utc(2026, 5, 7, 10),
    );
    expect(
      restored.single.lastStatusCheckedAt,
      DateTime.utc(2026, 5, 7, 10, 30),
    );
    expect(
      restored.single.statusError,
      const SwapLiteralMessage('temporary status refresh failure'),
    );
    expect(restored.single.oneClickRecipient, '0xrecipient');
    expect(restored.single.oneClickRefundTo, 'u1refund');
    expect(restored.single.userExternalContactId, 'contact-second');
    expect(restored.single.depositDeadline, DateTime.utc(2026, 5, 7, 12));
    expect(restored.single.payMode, isTrue);
    expect(restored.single.privateAddress, isTrue);
    expect(restored.single.swapRefundIndex, BigInt.zero);
    expect(restored.single.walletReleased, isTrue);
    expect(restored.single.confidential, isTrue);
    expect(restored.single.status, SwapIntentStatus.processing);
    expect(
      restored.single.broadcastStatus,
      SwapDepositBroadcastStatus.broadcastedStorageFailed,
    );
  });

  test('broadcastStatus survives save and load round-trip', () async {
    final intentWithStatus =
        _minimalIntent(id: 'swap-bcast', accountUuid: 'account-1').copyWith(
          depositTxHash: 'bcast-txid',
          broadcastStatus: SwapDepositBroadcastStatus.broadcastedStorageFailed,
        );

    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [SwapIntentRecord.fromIntent(intentWithStatus)],
    );

    final restored = await activityStore.loadRecords(accountUuid: 'account-1');
    expect(restored, hasLength(1));
    expect(
      restored.single.broadcastStatus,
      SwapDepositBroadcastStatus.broadcastedStorageFailed,
    );

    // A record without broadcastStatus (old records) restores as null.
    final intentNoStatus = _minimalIntent(
      id: 'swap-no-bcast',
      accountUuid: 'account-1',
    );
    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [SwapIntentRecord.fromIntent(intentNoStatus)],
    );
    final restoredNoStatus = await activityStore.loadRecords(
      accountUuid: 'account-1',
    );
    expect(restoredNoStatus.single.broadcastStatus, isNull);
  });

  test('depositClaimedAt survives save and load round-trip', () async {
    final claimedAt = DateTime.utc(2026, 5, 29, 14, 30);
    final intent = _minimalIntent(
      id: 'swap-claimed',
      accountUuid: 'account-1',
    ).copyWith(depositClaimedAt: claimedAt);

    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [SwapIntentRecord.fromIntent(intent)],
    );

    final restored = await activityStore.loadRecords(accountUuid: 'account-1');
    expect(restored, hasLength(1));
    expect(restored.single.depositClaimedAt, claimedAt);

    // A record without depositClaimedAt (backward compatibility) restores as null.
    final withoutClaim = _minimalIntent(
      id: 'swap-no-claim',
      accountUuid: 'account-1',
    );
    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [SwapIntentRecord.fromIntent(withoutClaim)],
    );
    final restoredNoClaim = await activityStore.loadRecords(
      accountUuid: 'account-1',
    );
    expect(restoredNoClaim.single.depositClaimedAt, isNull);
  });

  test('provider hash lists keep unrecorded apart from empty', () async {
    final base = _minimalIntent(id: 'swap-hashes', accountUuid: 'account-1');
    final recorded = SwapIntentRecord.fromIntent(base).copyWith(
      id: 'recorded',
      originChainTxHashes: const ['deposit'],
      destinationChainTxHashes: const ['0xdelivery', 'refund'],
      providerSwapType: 'EXACT_OUTPUT',
    );
    final empty = SwapIntentRecord.fromIntent(base).copyWith(
      id: 'empty',
      originChainTxHashes: const [],
      destinationChainTxHashes: const [],
    );
    final unrecorded = SwapIntentRecord.fromIntent(
      base,
    ).copyWith(id: 'unrecorded');

    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [recorded, empty, unrecorded],
    );
    final restored = {
      for (final record in await activityStore.loadRecords(
        accountUuid: 'account-1',
      ))
        record.id: record,
    };

    expect(restored['recorded']!.originChainTxHashes, ['deposit']);
    expect(restored['recorded']!.destinationChainTxHashes, [
      '0xdelivery',
      'refund',
    ]);
    expect(restored['recorded']!.providerSwapType, 'EXACT_OUTPUT');
    expect(restored['empty']!.destinationChainTxHashes, isEmpty);
    expect(restored['unrecorded']!.originChainTxHashes, isNull);
    expect(restored['unrecorded']!.destinationChainTxHashes, isNull);
    expect(restored['unrecorded']!.providerSwapType, isNull);
  });

  test('keeps persisted swap activity scoped to its account', () async {
    final accountOneIntent = _minimalIntent(
      id: 'swap-account-1',
      accountUuid: 'account-1',
    );
    final accountTwoIntent = _minimalIntent(
      id: 'swap-account-2',
      accountUuid: 'account-2',
    );

    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [SwapIntentRecord.fromIntent(accountOneIntent)],
    );
    await activityStore.saveRecords(
      accountUuid: 'account-2',
      records: [SwapIntentRecord.fromIntent(accountTwoIntent)],
    );

    final accountOne = await activityStore.loadRecords(
      accountUuid: 'account-1',
    );
    final accountTwo = await activityStore.loadRecords(
      accountUuid: 'account-2',
    );

    expect(accountOne.single.id, 'swap-account-1');
    expect(accountOne.single.accountUuid, 'account-1');
    expect(accountTwo.single.id, 'swap-account-2');
    expect(accountTwo.single.accountUuid, 'account-2');
  });

  test('deletes persisted swap activity for one account', () async {
    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [
        SwapIntentRecord.fromIntent(
          _minimalIntent(id: 'swap-account-1', accountUuid: 'account-1'),
        ),
      ],
    );
    await activityStore.saveRecords(
      accountUuid: 'account-2',
      records: [
        SwapIntentRecord.fromIntent(
          _minimalIntent(id: 'swap-account-2', accountUuid: 'account-2'),
        ),
      ],
    );

    await activityStore.deleteForAccount(accountUuid: 'account-1');

    expect(await activityStore.loadRecords(accountUuid: 'account-1'), isEmpty);
    final accountTwo = await activityStore.loadRecords(
      accountUuid: 'account-2',
    );
    expect(accountTwo.single.id, 'swap-account-2');
  });

  test('persists swap activity in account-scoped secure storage', () async {
    final intent = _minimalIntent(
      id: 'swap-raw-record',
      accountUuid: 'account-1',
    );

    await activityStore.saveRecords(
      accountUuid: 'account-1',
      records: [SwapIntentRecord.fromIntent(intent)],
    );

    final raw = await secureStore.readString(
      swapActivityStorageKeyForTest('account-1'),
    );
    final decoded = jsonDecode(raw!) as Map<String, dynamic>;
    final records = decoded['records'] as List<dynamic>;

    expect(decoded['version'], 1);
    expect(records, hasLength(1));
    expect(records.single, containsPair('id', 'swap-raw-record'));
    expect(
      records.single,
      containsPair('providerQuoteId', 'quote-swap-raw-record'),
    );
    expect(raw, isNot(contains('"title"')));
    expect(raw, isNot(contains('"steps"')));
    expect(raw, isNot(contains('"receipt"')));
  });

  test('loads raw-list swap activity records', () async {
    await secureStore.writeString(
      swapActivityStorageKeyForTest('account-1'),
      jsonEncode([
        {
          'id': 'legacy-swap',
          'provider': 'NEAR Intents',
          'pair': 'ZEC -> USDC',
          'sellAmount': '1.0000 ZEC',
          'receiveEstimate': '100.00 USDC',
          'status': 'processing',
          'nextAction': 'Processing',
          'direction': 'zecToExternal',
          'depositAddress': 'legacy-swap',
          'providerQuoteId': 'quote-legacy-swap',
          'accountUuid': 'stale-account-value',
        },
      ]),
    );

    final restored = await activityStore.loadRecords(accountUuid: 'account-1');

    expect(restored, hasLength(1));
    expect(restored.single.id, 'legacy-swap');
    expect(restored.single.providerLabel, 'NEAR Intents');
    expect(restored.single.accountUuid, 'account-1');
    expect(restored.single.direction, SwapDirection.zecToExternal);
    expect(restored.single.payMode, isFalse);
    expect(restored.single.privateAddress, isFalse);
    expect(restored.single.walletReleased, isFalse);
    expect(restored.single.confidential, isFalse);
    expect(restored.single.userExternalContactId, isNull);
    expect(
      await secureStore.readString(swapActivityStorageKeyForTest('account-1')),
      isNotNull,
    );
  });

  test('skips malformed swap activity records during restore', () async {
    await secureStore.writeString(
      swapActivityStorageKeyForTest('account-1'),
      jsonEncode({
        'version': 1,
        'records': [
          {},
          {
            'id': 'valid-swap',
            'provider': 'NEAR Intents',
            'pair': 'ZEC -> USDC',
            'sellAmount': '1.0000 ZEC',
            'receiveEstimate': '100.00 USDC',
            'status': 'processing',
            'nextAction': 'Processing',
            'direction': 'zecToExternal',
            'depositAddress': 'valid-swap',
          },
        ],
      }),
    );

    final restored = await activityStore.loadRecords(accountUuid: 'account-1');

    expect(restored, hasLength(1));
    expect(restored.single.id, 'valid-swap');
    expect(restored.single.sellAmountText, '1.0000 ZEC');
    expect(restored.single.accountUuid, 'account-1');
  });

  test('round-trips only the last attempted swap pair', () async {
    const preferences = SwapComposerPreferences(
      direction: SwapDirection.externalToZec,
      externalAsset: SwapAsset.near,
    );

    await preferencesStore.savePreferences(
      accountUuid: 'account-1',
      preferences: preferences,
    );

    final restored = await preferencesStore.loadPreferences(
      accountUuid: 'account-1',
    );

    expect(restored, isNotNull);
    expect(restored!.direction, SwapDirection.externalToZec);
    expect(restored.externalAsset, SwapAsset.near);
    final persisted =
        jsonDecode(
              (await secureStore.readString(
                'zcash_swap_composer_preferences_v1:account-1',
              ))!,
            )
            as Map<String, dynamic>;
    expect(persisted, isNot(contains('slippageBps')));
  });

  test('ignores a slippage value from legacy composer preferences', () async {
    await secureStore.writeString(
      'zcash_swap_composer_preferences_v1:account-1',
      jsonEncode({
        'direction': SwapDirection.externalToZec.name,
        'externalAsset': SwapAsset.near.toPersistedJson(),
        'slippageBps': 50,
      }),
    );

    final restored = await preferencesStore.loadPreferences(
      accountUuid: 'account-1',
    );

    expect(restored, isNotNull);
    expect(restored!.direction, SwapDirection.externalToZec);
    expect(restored.externalAsset, SwapAsset.near);
  });

  test(
    'round-trips a live token-list asset as the last attempted pair',
    () async {
      final asset = SwapAsset.live(
        assetId: 'nep141:base-usdc.example',
        symbol: 'USDC',
        blockchain: 'base',
        decimals: 6,
      );
      final preferences = SwapComposerPreferences(
        direction: SwapDirection.zecToExternal,
        externalAsset: asset,
      );

      await preferencesStore.savePreferences(
        accountUuid: 'account-1',
        preferences: preferences,
      );

      final restored = await preferencesStore.loadPreferences(
        accountUuid: 'account-1',
      );

      expect(restored, isNotNull);
      expect(restored!.direction, SwapDirection.zecToExternal);
      expect(restored.externalAsset, asset);
      expect(restored.externalAsset.assetId, 'nep141:base-usdc.example');
      expect(restored.externalAsset.chainTicker, 'base');
    },
  );

  test(
    'keeps persisted swap composer preferences scoped to their account',
    () async {
      const accountOnePreferences = SwapComposerPreferences(
        direction: SwapDirection.externalToZec,
        externalAsset: SwapAsset.near,
      );
      const accountTwoPreferences = SwapComposerPreferences(
        direction: SwapDirection.zecToExternal,
        externalAsset: SwapAsset.usdc,
      );

      await preferencesStore.savePreferences(
        accountUuid: 'account-1',
        preferences: accountOnePreferences,
      );
      await preferencesStore.savePreferences(
        accountUuid: 'account-2',
        preferences: accountTwoPreferences,
      );

      final accountOne = await preferencesStore.loadPreferences(
        accountUuid: 'account-1',
      );
      final accountTwo = await preferencesStore.loadPreferences(
        accountUuid: 'account-2',
      );

      expect(accountOne!.direction, SwapDirection.externalToZec);
      expect(accountOne.externalAsset, SwapAsset.near);
      expect(accountTwo!.direction, SwapDirection.zecToExternal);
      expect(accountTwo.externalAsset, SwapAsset.usdc);
    },
  );
}

SwapIntent _minimalIntent({required String id, required String accountUuid}) {
  return SwapIntent(
    id: id,
    pair: 'ZEC -> USDC',
    sellAmount: '1.0000 ZEC',
    receiveEstimate: '100.00 USDC',
    provider: 'NEAR Intents',
    status: SwapIntentStatus.processing,
    nextAction: 'Processing',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: id,
    providerQuoteId: 'quote-$id',
    accountUuid: accountUuid,
  );
}
