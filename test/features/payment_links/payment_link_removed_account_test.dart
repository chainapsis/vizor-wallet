import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import '../../fakes/fake_sync_notifier.dart';

/// Gift Card records outlive their account. The page offers a link only once
/// this read has an answer for it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _RowsApi();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);

  late PaymentLinkService service;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp('vizor-removed-');
    addTearDown(() => directory.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    final container = ProviderContainer(
      overrides: [
        rpcEndpointProvider.overrideWith(_RpcNotifier.new),
        syncProvider.overrideWith(
          () => FakeSyncNotifier(
            SyncState(scannedHeight: 200, chainTipHeight: 200),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(syncProvider.future);
    service = container.read(paymentLinkServiceProvider);
  });

  final cards = [
    _card('u1removed', 'removed', 'ab' * 32),
    _card('u1mined', 'present', _RowsApi.minedTxid),
  ];

  test('a card of a removed account does not block the other cards', () async {
    api.error = 'Activity account no longer exists';

    final progress = await service.inspectCreatedLinkFundings(cards);

    expect(progress['u1mined']!.isReady, isTrue);
    // Still in the answer: the page takes a missing card for an expired one.
    expect(progress['u1removed']!.isReady, isFalse);
  });

  test('another failed read keeps the last known progress', () async {
    api.error = 'database is locked';

    await expectLater(
      service.inspectCreatedLinkFundings(cards),
      throwsA(anything),
    );
  });
}

PaymentLinkRecoveryRecord _card(
  String address,
  String sourceAccountUuid,
  String fundingTxids,
) => PaymentLinkRecoveryRecord(
  link: VizorPaymentLink(
    network: 'main',
    address: address,
    amountZatoshi: BigInt.from(100000),
    mnemonic:
        'abandon abandon abandon abandon abandon abandon abandon abandon '
        'abandon abandon abandon about',
    birthdayHeight: 100,
    label: 'Payment link',
    createdAt: DateTime.utc(2026, 12, 1),
  ),
  sourceAccountUuid: sourceAccountUuid,
  state: PaymentLinkRecoveryState.funded,
  updatedAt: DateTime.utc(2026, 12, 1),
  fundingTxids: fundingTxids,
  claimFeeReserveZatoshi: BigInt.from(10000),
);

class _RpcNotifier extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => const RpcEndpointConfig(
    networkName: 'main',
    lightwalletdUrl: 'https://example.invalid:9067',
  );
}

class _RowsApi implements RustLibApi {
  static final minedTxid = 'cd' * 32;

  late String error;

  @override
  Future<List<rust_sync.TransactionInfo>>
  crateApiSyncGetTransactionRowsForTxids({
    required String dbPath,
    required String network,
    required String accountUuid,
    required List<String> txidHexes,
  }) async {
    if (accountUuid == 'removed') throw error;
    return [
      rust_sync.TransactionInfo(
        txidHex: minedTxid,
        minedHeight: BigInt.from(119),
        expiredUnmined: false,
        accountBalanceDelta: -110000,
        fee: BigInt.from(10000),
        feeState: rust_sync.TransactionFeeState.known,
        detailsComplete: true,
        provisional: false,
        amountIncludesFee: false,
        blockTime: BigInt.zero,
        isTransparent: false,
        txKind: 'sent',
        displayAmount: BigInt.from(110000),
        displayPool: 'shielded',
        createdTime: BigInt.zero,
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
