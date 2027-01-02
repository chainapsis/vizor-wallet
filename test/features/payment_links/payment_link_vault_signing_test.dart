import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/payment_links/models/vizor_payment_link.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_batch_limits.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_hardware_signing_service.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_recovery_store.dart';
import 'package:zcash_wallet/src/features/payment_links/services/payment_link_service.dart';
import 'package:zcash_wallet/src/features/payment_links/widgets/payment_link_vault_signing_overlay.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

import '../../fakes/fake_gift_link_rust_api.dart';
import '../../fakes/fake_sync_notifier.dart';
import '../../support/ledger_gift_card_support.dart' show LedgerGiftStorage;
import '../../support/test_l10n.dart';
import '../../support/wallet_path_read_blocker.dart';

void main() {
  test('Vault groups reach the largest group', () {
    // Rust signs the largest group through Vault from either pool
    // (`the_largest_vault_gift_card_group_fits_four_change_outputs_from_either_pool`).
    expect(
      paymentLinkBatchMaxCount(HardwareSignerKind.vault, newKeys: false),
      kPaymentLinkBatchMaxCount,
    );
    expect(
      paymentLinkBatchMaxCount(HardwareSignerKind.unavailable, newKeys: false),
      0,
    );
  });

  test('Vault group refusals have their own copy', () {
    for (final (code, text) in [
      (
        rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultSapling,
        testL10n.paymentLinkBatchRejectedVaultSapling,
      ),
      (
        rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultTooLarge,
        testL10n.paymentLinkBatchRejectedVaultTooLarge,
      ),
    ]) {
      final rejected = PaymentLinkBatchRejected.from(
        rust_sync.ApiWalletError(code: code, message: 'rust'),
      );
      expect(rejected?.text(testL10n), text);
    }
  });

  group('Rust Vault funding', () {
    final api = _FundingApi();
    late _Route route;
    late _Storage storage;
    late PaymentLinkRecoveryStore store;
    late PaymentLinkVaultFundingService service;
    late PaymentLinkHardwarePcztDraft draft;
    late _FundingPayment payment;
    late ProviderContainer container;

    setUpAll(() => RustLib.initMock(api: api));
    tearDownAll(RustLib.dispose);
    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = Directory.systemTemp.createTempSync('vault_funding_');
      addTearDown(() => root.deleteSync(recursive: true));
      WalletPathReadBlocker().complete(root.path);
      route = _Route();
      storage = _Storage();
      store = PaymentLinkRecoveryStore(storage);
      payment = _FundingPayment();
      api.payment = payment;
      api.prepares = 0;
      container = ProviderContainer(
        overrides: [
          rpcEndpointFailoverProvider.overrideWith(() => route),
          paymentLinkRecoveryStoreProvider.overrideWithValue(store),
          paymentLinkServiceProvider.overrideWithValue(_Links()),
          syncProvider.overrideWith(FakeSyncNotifier.new),
        ],
      );
      addTearDown(container.dispose);
      await container.read(syncProvider.future);
      service = container.read(paymentLinkVaultFundingServiceProvider);
      expect(service, isA<RustPaymentLinkHardwareSigningService>());
      draft = _draft(null);
      await store.saveDraft(
        link: draft.link,
        sourceAccountUuid: draft.sourceAccountUuid!,
        claimFeeReserveZatoshi: BigInt.from(10000),
      );
    });

    late WidgetRef page;
    void fundingTest(String name, Future<void> Function() run) {
      testWidgets(name, (tester) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (_, ref, _) {
                page = ref;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        await tester.runAsync(run);
      });
    }

    Future<VaultPayment> open() =>
        service.vaultOpener(draft)(VaultRequestQrProfile.mobile, page);

    fundingTest(
      'Automatic resolves before preparation and the saved txid precedes signing',
      () async {
        final gate = storage.writeGate = Completer<void>();
        var returned = false;
        final opening = open().whenComplete(() => returned = true);
        await storage.writing.future;
        await Future<void>.delayed(Duration.zero);
        expect(returned, isFalse);
        gate.complete();
        expect(await opening, same(payment));
        final saved = (await store.load()).single;
        expect(saved.fundingTxids, 'vault-txid');
        expect(saved.preparedExpiryHeight, 3456789);
        expect(payment.cancels, 0);
      },
    );

    fundingTest(
      'a network change during selection stops before native preparation',
      () async {
        route.selected = defaultRpcEndpointConfig('test');
        await expectLater(open(), throwsStateError);
        expect(api.prepares, 0);
        expect((await store.load()).single.fundingTxids, isNull);
      },
    );

    for (final failure in ['preparedTransactions', 'markPrepared']) {
      fundingTest('cancels the native payment when $failure fails', () async {
        payment.failRead = failure == 'preparedTransactions';
        storage.failWrites = failure == 'markPrepared';
        await expectLater(open(), throwsStateError);
        expect(payment.cancels, 1);
        expect((await store.load()).single.fundingTxids, isNull);
      });
    }

    fundingTest(
      'broadcast writes the submission marker before sending and settles the draft',
      () async {
        final signed = await open();
        final surfaces = container.read(
          paymentLinkFundingSurfaceRegistryProvider,
        );
        surfaces.open(_link.address);
        final result = await service.broadcastVaultPayment(
          draft: draft,
          payment: signed,
          spendParamsPath: 'spend',
          outputParamsPath: 'output',
          onSubmissionStarted: () async {
            final record = (await store.load()).single;
            expect(record.submittedAtHeight, isNotNull);
            expect(record.fundingTxids, 'vault-txid');
            payment.started = true;
          },
        );
        expect(payment.broadcasts, 1);
        expect(result.txids, 'vault-txid');
        expect(result.status, 'broadcasted');
        expect(result.fundingMetadataSaved, isTrue);
        expect(
          (await store.load()).single.state,
          PaymentLinkRecoveryState.funded,
        );
        expect(surfaces.isOpen(_link.address), isFalse);
      },
    );

    fundingTest('a failed submission marker blocks broadcast', () async {
      final signed = await open();
      storage.failWrites = true;
      await expectLater(
        service.broadcastVaultPayment(
          draft: draft,
          payment: signed,
          onSubmissionStarted: () => fail('submission was not persisted'),
        ),
        throwsStateError,
      );
      expect(payment.broadcasts, 0);
    });
  });

  for (final group in [false, true]) {
    final kind = group ? 'group' : 'card';
    testWidgets(
      'Vault $kind overlay forwards the signed payment for broadcast',
      (tester) async {
        final service = _FakeVaultFundingService();
        VizorPaymentLink? funded;
        await _pump(
          tester,
          service: service,
          batch: group ? _batch : null,
          signer: _signing,
          onFundingBroadcast: (link, _) async => funded = link,
        );

        expect(service.calls, [
          group ? 'createBatch' : 'create',
          'open',
          'submissionStarted',
          'broadcast',
        ]);
        expect(funded, _link);
        expect(service.discarded, isEmpty);
      },
    );
  }

  testWidgets('leaving the Vault round releases the card and returns to '
      'review', (tester) async {
    final service = _FakeVaultFundingService();
    var cancelled = 0;
    await _pump(
      tester,
      service: service,
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async =>
              null,
      onCancel: () => cancelled++,
    );

    expect(service.calls, ['create', 'discard']);
    expect(cancelled, 1);
  });

  testWidgets('a group Vault cannot sign returns before any draft', (
    tester,
  ) async {
    final service = _FakeVaultFundingService(
      refusal: const PaymentLinkBatchRejected(
        rust_sync.ApiWalletErrorCode.paymentLinkBatchVaultTooLarge,
        'too large',
      ),
    );
    Object? refused;
    await _pump(
      tester,
      service: service,
      batch: _batch,
      signer: _signing,
      onBatchRefused: (refusal) => refused = refusal,
    );

    expect(refused, isA<PaymentLinkBatchRejected>());
    expect(service.calls, ['createBatch']);
  });

  // A group's size is refused with its code before any draft (above). A
  // request that then fails to open is left like any other failed round, not
  // read from Rust's wording.
  testWidgets('a Vault request that fails to open is cancelled, not refused '
      'as too large', (tester) async {
    final service = _FakeVaultFundingService(
      openError: 'vault_request_too_large',
    );
    Object? refused;
    var cancelled = 0;
    await _pump(
      tester,
      service: service,
      batch: _batch,
      signer:
          (ref, {required accountUuid, required open, valid, guidance}) async {
            // The signing page shows the failure; leaving it returns null.
            await expectLater(
              open(VaultRequestQrProfile.desktop, ref),
              throwsA('vault_request_too_large'),
            );
            return null;
          },
      onCancel: () => cancelled++,
      onBatchRefused: (refusal) => refused = refusal,
    );

    expect(service.calls, ['createBatch', 'open', 'discard']);
    expect(refused, isNull);
    expect(cancelled, 1);
  });

  testWidgets('a broadcast that fails before submission releases the card', (
    tester,
  ) async {
    final service = _FakeVaultFundingService(failBeforeSubmission: true);
    await _pump(tester, service: service, signer: _signing);

    expect(service.calls, ['create', 'open', 'broadcast', 'discard']);
    expect(find.text(testL10n.paymentLinkBackToGiftCard), findsOneWidget);
  });
}

Future<VaultPayment?> _signing(
  WidgetRef ref, {
  required String accountUuid,
  required VaultPaymentOpener open,
  bool Function()? valid,
  String? guidance,
}) {
  expect(accountUuid, 'vault-account');
  return open(VaultRequestQrProfile.desktop, ref);
}

Future<void> _pump(
  WidgetTester tester, {
  required _FakeVaultFundingService service,
  required VaultSigner signer,
  PaymentLinkBatchDraft? batch,
  FutureOr<void> Function()? onCancel,
  FutureOr<void> Function(Object refusal)? onBatchRefused,
  Future<void> Function(VizorPaymentLink, PaymentLinkHardwareFundingResult)?
  onFundingBroadcast,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        paymentLinkVaultFundingServiceProvider.overrideWithValue(service),
        vaultSignerProvider.overrideWithValue(signer),
        syncProvider.overrideWith(FakeSyncNotifier.new),
      ],
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
        home: Scaffold(
          body: PaymentLinkVaultSigningOverlay(
            amountZatoshi: _link.amountZatoshi,
            sourceAccountUuid: 'vault-account',
            batch: batch,
            onCancel: onCancel ?? () {},
            onBatchRefused: onBatchRefused,
            onFundingBroadcast: onFundingBroadcast ?? (_, _) async {},
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

final _link = VizorPaymentLink(
  network: 'main',
  address: 'u1paymentlinkaddress',
  amountZatoshi: BigInt.from(10000000),
  mnemonic: giftTestMnemonic24,
  birthdayHeight: 3000000,
  label: 'Payment link',
  createdAt: DateTime.utc(2026, 12, 17),
);

final _batch = PaymentLinkBatchDraft(
  id: 'vault-batch',
  links: [_link, _link],
  quote: PaymentLinkBatchQuote(
    sourceAccountUuid: 'vault-account',
    count: 2,
    recipientAmountZatoshi: _link.amountZatoshi,
    fundingFeeZatoshi: BigInt.from(15000),
  ),
);

PaymentLinkHardwarePcztDraft _draft(PaymentLinkBatchDraft? batch) =>
    PaymentLinkHardwarePcztDraft(
      link: _link,
      batch: batch,
      sourceAccountUuid: 'vault-account',
      pcztBytes: const [],
      needsSaplingParams: false,
      feeZatoshi: BigInt.from(10000),
      proposalId: BigInt.one,
      sendFlowId: 'vault-flow',
    );

class _Links extends Fake implements PaymentLinkService {
  @override
  void observeActivityBroadcast({
    required String accountUuid,
    required String txids,
  }) {
    expect((accountUuid, txids), ('vault-account', 'vault-txid'));
  }
}

class _Storage extends LedgerGiftStorage {
  final writing = Completer<void>();
  @override
  Future<void> write(String value, {void Function()? validateBeforeWrite}) {
    if (writeGate != null && !writing.isCompleted) writing.complete();
    return super.write(value, validateBeforeWrite: validateBeforeWrite);
  }
}

const _ready = RpcEndpointConfig(
  networkName: 'main',
  lightwalletdUrl: 'https://resolved.example:443',
);

class _Route extends RpcEndpointFailoverNotifier {
  RpcEndpointConfig selected = _ready;
  @override
  RpcEndpointFailoverState build() {
    final automatic = defaultRpcEndpointConfig('main');
    return RpcEndpointFailoverState(
      primary: automatic,
      current: automatic,
      fallbackCandidates: const [],
    );
  }

  @override
  Future<RpcEndpointConfig> ensureReady() async => selected;
}

class _FundingApi extends FakeGiftLinkRustApi {
  late VaultPayment payment;
  int prepares = 0;
  @override
  Future<VaultPayment> crateApiVaultSendPrepareVaultPayment({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required String accountUuid,
    required BigInt proposalId,
    required String sendFlowId,
    required VaultRequestQrProfile qrProfile,
    String? depositIntentId,
  }) async {
    prepares++;
    expect(lightwalletdUrl, _ready.normalizedLightwalletdUrl);
    expect((network, accountUuid), ('main', 'vault-account'));
    expect((proposalId, sendFlowId), (BigInt.one, 'vault-flow'));
    expect(qrProfile, VaultRequestQrProfile.mobile);
    return payment;
  }
}

class _FundingPayment extends Fake implements VaultPayment {
  bool failRead = false;
  bool started = false;
  int cancels = 0;
  int broadcasts = 0;
  @override
  Future<void> cancel() async {
    cancels++;
  }

  @override
  Future<List<VaultPreparedTransaction>> preparedTransactions() async {
    if (failRead) throw StateError('read failed');
    return const [
      VaultPreparedTransaction(txid: 'vault-txid', expiryHeight: 3456789),
    ];
  }

  @override
  Future<rust_sync.StoreAndBroadcastPcztsResult> broadcast({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    broadcasts++;
    expect(started, isTrue);
    expect(lightwalletdUrl, _ready.normalizedLightwalletdUrl);
    expect((spendParamsPath, outputParamsPath), ('spend', 'output'));
    return const rust_sync.StoreAndBroadcastPcztsResult(
      txids: 'vault-txid',
      status: 'broadcasted',
      broadcastedCount: 1,
      totalCount: 1,
      notices: [],
    );
  }
}

class _FakeVaultPayment implements VaultPayment {
  @override
  Future<void> cancel() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVaultFundingService implements PaymentLinkVaultFundingService {
  _FakeVaultFundingService({
    this.refusal,
    this.openError,
    this.failBeforeSubmission = false,
  });

  final Object? refusal;
  final Object? openError;
  final bool failBeforeSubmission;
  final calls = <String>[];
  final discarded = <PaymentLinkHardwarePcztDraft>[];
  final signed = _FakeVaultPayment();

  @override
  Future<PaymentLinkHardwarePcztDraft> createVaultFundingDraft({
    required BigInt amountZatoshi,
    required String sourceAccountUuid,
    PaymentLinkPresentation? presentation,
    PaymentLinkFundingQuote? expectedQuote,
  }) async {
    calls.add('create');
    if (refusal case final refusal?) throw refusal;
    return _draft(null);
  }

  @override
  Future<PaymentLinkHardwarePcztDraft> createVaultBatchFundingDraft(
    PaymentLinkBatchDraft batch,
  ) async {
    calls.add('createBatch');
    if (refusal case final refusal?) throw refusal;
    return _draft(batch);
  }

  @override
  VaultPaymentOpener vaultOpener(PaymentLinkHardwarePcztDraft draft) =>
      (_, _) async {
        calls.add('open');
        if (openError case final error?) throw error;
        return signed;
      };

  @override
  Future<void> discardPcztDraft({
    required PaymentLinkHardwarePcztDraft draft,
  }) async {
    calls.add('discard');
    discarded.add(draft);
  }

  @override
  Future<PaymentLinkHardwareFundingResult> broadcastVaultPayment({
    required PaymentLinkHardwarePcztDraft draft,
    required VaultPayment payment,
    String? spendParamsPath,
    String? outputParamsPath,
    FutureOr<void> Function()? onSubmissionStarted,
  }) async {
    expect(payment, same(signed));
    if (failBeforeSubmission) {
      calls.add('broadcast');
      throw StateError('endpoint unavailable');
    }
    calls.add('submissionStarted');
    await onSubmissionStarted?.call();
    calls.add('broadcast');
    return const PaymentLinkHardwareFundingResult(
      txids: 'vault-txid',
      status: 'broadcasted',
      fundingMetadataSaved: true,
    );
  }
}
