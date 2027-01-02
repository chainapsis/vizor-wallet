import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/mobile_keystone_pczt_signing_flow.dart'
    show KeystoneReplyMismatch;
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/frb_generated.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/ledger_gift_card_support.dart' show LedgerGiftStorage;

/// A Gift Card that a Keystone funds from the account's new keys.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _RustApi();
  late ProviderContainer container;
  late PaymentLinkHardwareSigningService service;
  late PaymentLinkRecoveryStore store;
  late _CardService cards;
  late _SyncNotifier sync;

  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp('vizor-card-');
    addTearDown(() => directory.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    api
      ..calls.clear()
      ..finishErrors.clear();
    store = PaymentLinkRecoveryStore(LedgerGiftStorage());
    cards = _CardService(store);
    sync = _SyncNotifier(SyncState(scannedHeight: 100, chainTipHeight: 100));
    container = ProviderContainer(
      overrides: [
        bonsaiHardwareEnabledProvider.overrideWithValue(true),
        syncProvider.overrideWith(() => sync),
        rpcEndpointProvider.overrideWith(_RpcNotifier.new),
        rpcEndpointFailoverChainNameGetterProvider.overrideWithValue(
          (_) async => 'main',
        ),
        rpcEndpointFailoverLatestBlockHeightGetterProvider.overrideWithValue(
          (_, _) async => BigInt.from(100),
        ),
        paymentLinkRecoveryStoreProvider.overrideWithValue(store),
        paymentLinkServiceProvider.overrideWithValue(cards),
      ],
    );
    addTearDown(container.dispose);
    await container.read(syncProvider.future);
    service = container.read(paymentLinkHardwareSigningServiceProvider);
  });

  Future<PaymentLinkHardwarePcztDraft> create() => service.createFundingPczt(
    amountZatoshi: _link.amountZatoshi,
    sourceAccountUuid: 'keystone-account',
  );

  Future<PaymentLinkHardwareFundingResult> send(
    PaymentLinkHardwarePcztDraft draft,
  ) => service.broadcastSignedPczt(
    draft: draft,
    pcztWithProofsBytes: const [],
    pcztWithSignaturesBytes: _RustApi.reply,
  );

  test('the approved funding is sent, after a sync if Rust asks', () async {
    api.finishErrors.add(rust_sync.ApiWalletErrorCode.retryAfterRecovery);

    final draft = await create();
    expect(await service.encodeSigningUrParts(draft: draft), ['ur:request']);
    expect(await service.addProofsForSigning(draft: draft), isEmpty);
    await expectLater(
      service.decodeSigningResponse(draft: draft, responseCbor: const [0]),
      throwsA(isA<KeystoneReplyMismatch>()),
    );
    final reply = await service.decodeSigningResponse(
      draft: draft,
      responseCbor: _RustApi.reply,
    );
    expect(reply, _RustApi.reply);
    final result = await send(draft);

    expect(result.status, 'broadcasted');
    expect(result.fundingMetadataSaved, isTrue);
    expect(sync.startSyncs, 1);
    expect(api.calls, ['propose', 'request', 'finish', 'finish']);
    final record = (await store.load()).single;
    expect(record.state, PaymentLinkRecoveryState.funded);
    expect(record.fundingTxids, 'funding-txid');
  });

  test('funding that could not be made frees the reserved notes', () async {
    api.finishErrors.add(rust_sync.ApiWalletErrorCode.other);

    await expectLater(
      send(await create()),
      throwsA(isA<rust_sync.ApiWalletError>()),
    );

    expect(api.calls, ['propose', 'request', 'finish', 'discard']);
  });

  test('a group is reviewed again if NU9 activates during the sync', () async {
    // The reserve is only wrong once the wallet has synced past the upgrade.
    cards.reserveChanged = () => sync.waited;
    final batch = PaymentLinkBatchDraft(
      id: 'group',
      quote: PaymentLinkBatchQuote(
        sourceAccountUuid: 'keystone-account',
        count: 1,
        recipientAmountZatoshi: _link.amountZatoshi,
        fundingFeeZatoshi: BigInt.from(80000),
        perCardClaimFeeReserveZatoshi: BigInt.from(2000),
      ),
      links: [_link],
    );

    await expectLater(
      service.createBatchFundingPczt(batch),
      throwsA(isA<PaymentLinkBatchQuoteChanged>()),
    );

    expect(api.calls, isEmpty);
  });
}

final _link = VizorPaymentLink(
  network: 'main',
  address: 'u1paymentlinkaddress',
  amountZatoshi: BigInt.from(10000000),
  mnemonic: List.filled(24, 'abandon').join(' '),
  birthdayHeight: 3000000,
  label: 'Payment link',
  createdAt: DateTime.utc(2026, 12, 30),
);

class _RpcNotifier extends RpcEndpointNotifier {
  @override
  RpcEndpointConfig build() => const RpcEndpointConfig(
    networkName: 'main',
    lightwalletdUrl: 'https://example.invalid:9067',
  );
}

class _SyncNotifier extends FakeSyncNotifier {
  _SyncNotifier(super.initialState);

  /// Whether funding has waited for the wallet to sync.
  bool waited = false;

  @override
  Future<void> waitForAuthoritativeSpendable({
    required String accountUuid,
    Duration timeout = const Duration(seconds: 30),
    bool requireScanComplete = false,
  }) async => waited = true;
}

class _CardService implements PaymentLinkService {
  _CardService(this.store);

  final PaymentLinkRecoveryStore store;

  /// Whether the reserve no longer covers the fee to redeem a card.
  bool Function() reserveChanged = () => false;

  @override
  Future<void> validateFundingReserve(
    BigInt reserve, {
    required BigInt fundingFeeZatoshi,
    String? network,
  }) async {
    if (reserveChanged()) throw const PaymentLinkBatchQuoteChanged();
  }

  @override
  Future<VizorPaymentLink> createFundingDraft({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    await store.saveDraft(
      link: _link,
      sourceAccountUuid: sourceAccountUuid,
      claimFeeReserveZatoshi: BigInt.from(64000),
    );
    return _link;
  }

  @override
  Future<BigInt> fundingAmountForDraft(VizorPaymentLink link) async =>
      link.amountZatoshi + BigInt.from(64000);

  @override
  void observeActivityBroadcast({
    required String accountUuid,
    required String txids,
  }) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Has no `createPcztFromProposal`, which can't build a payment from new keys.
class _RustApi implements RustLibApi {
  static final reply = Uint8List.fromList([4, 5, 6]);

  final calls = <String>[];

  /// Thrown by the next calls that finish the funding, one each.
  final finishErrors = <rust_sync.ApiWalletErrorCode>[];

  @override
  Future<rust_sync.ProposalResult> crateApiSyncProposeSend({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String sendFlowId,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
    String? fundingPool,
  }) async {
    calls.add('propose');
    return rust_sync.ProposalResult(
      proposalId: BigInt.one,
      needsSaplingParams: false,
      feeZatoshi: BigInt.from(64000),
    );
  }

  @override
  Future<Uint8List?> crateApiSyncBonsaiKeystoneSignRequest({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    Uint8List? signedPczt,
  }) async {
    calls.add('request');
    return Uint8List.fromList([1, 2, 3]);
  }

  @override
  Future<List<String>> crateApiKeystoneEncodePcztUrParts({
    required List<int> pcztBytes,
    required BigInt maxFragmentLen,
  }) async {
    expect(pcztBytes, [1, 2, 3]);
    return ['ur:request'];
  }

  @override
  Future<Uint8List> crateApiKeystoneDecodePcztFromCbor({
    required List<int> cbor,
  }) async => Uint8List.fromList(cbor);

  @override
  Future<void> crateApiSyncBonsaiKeystoneCheckReply({
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> reply,
  }) async {
    if (reply.length != _RustApi.reply.length) throw 'Another reply';
  }

  @override
  Future<rust_sync.ExecuteProposalResult> crateApiSyncBonsaiKeystoneFinish({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> signedPczt,
    Uint8List? paymentPczt,
  }) async {
    calls.add('finish');
    expect(signedPczt, reply);
    if (finishErrors.isNotEmpty) {
      throw rust_sync.ApiWalletError(
        code: finishErrors.removeAt(0),
        message: 'not made',
      );
    }
    return const rust_sync.ExecuteProposalResult(
      txids: 'funding-txid',
      status: 'broadcasted',
      broadcastedCount: 1,
      totalCount: 1,
      notices: [],
    );
  }

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async => calls.add('discard');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
