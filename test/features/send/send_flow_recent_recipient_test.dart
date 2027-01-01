// path_provider / plugin platform fakes back the broadcast flow's wallet DB
// path resolution.
// ignore_for_file: depend_on_referenced_packages
@Tags(['mobile'])
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_bonsai_ble.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/send/services/recent_send_recipients.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart'
    show LedgerBonsaiPaymentEvent, LedgerBonsaiPaymentStep;
import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../support/test_l10n.dart';

const _account = 'test-account';
const _recipient = 'u1recipient000000000000000000000000000000';
final _fundingTxid = 'aa' * 32;
final _paymentTxid = 'bb' * 32;

void main() {
  final rustApi = _ProposalRustApi();
  SendBroadcastOutcome? lastOutcome;
  setUpAll(() => RustLib.initMock(api: rustApi));
  tearDownAll(RustLib.dispose);

  setUp(() async {
    _syncSteps.clear();
    rustApi.finished.clear();
    rustApi.attemptUrls.clear();
    rustApi.ledgerStarted = false;
    rustApi.tipRaces = 0;
    rustApi.pqHistoryBehind = false;
    rustApi.finishFailure = null;
    rustApi.discards = 0;
    rustApi.txids = 'aa' * 32;
    rustApi.totalCount = 1;
    rustApi.message = null;
    rustApi.frozenPool = null;
    _catchUpFailure = null;
    FlutterSecureStorage.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('send_recents_test');
    addTearDown(() => root.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProviderPlatform(root.path);
  });

  Future<_MemoryRecentStore> broadcast(
    WidgetTester tester, {
    String status = 'broadcasted',
    bool keystone = false,
    bool quantumSafe = false,
    bool recoveryRetry = false,
    bool software = false,
    bool fromVault = false,
    VaultPayment? vaultPayment,
    SendFlowKind flowKind = SendFlowKind.send,
    bool isPaymentRequest = false,
    Future<void> Function(Ref)? onCatchUp,
    _TestEndpoint? endpoint,
    void Function(WidgetRef)? onRef,
  }) async {
    rustApi.status = status;
    final nativeLedger =
        quantumSafe && !software && !keystone && vaultPayment == null;
    final store = _MemoryRecentStore();
    late WidgetRef widgetRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(
            _bootstrap(
              isHardware: !software,
              signer: vaultPayment != null
                  ? HardwareSignerKind.vault
                  : nativeLedger
                  ? HardwareSignerKind.ledger
                  : null,
            ),
          ),
          if (nativeLedger)
            ledgerBonsaiTransportProvider.overrideWithValue(
              _FakeLedgerTransport(),
            ),
          accountProvider.overrideWith(_FakeAccountNotifier.new),
          appSecurityProvider.overrideWith(_FakeAppSecurityNotifier.new),
          quantumSafeDiscoveryProvider.overrideWith(
            (ref) => _FakeDiscovery(ref, rustApi),
          ),
          syncProvider.overrideWith(() => _FakeSyncNotifier(onCatchUp)),
          if (endpoint != null) ...[
            rpcEndpointProvider.overrideWith(() => endpoint),
            rpcEndpointFailoverChainNameGetterProvider.overrideWithValue(
              (_) async => 'test',
            ),
            rpcEndpointFailoverLatestBlockHeightGetterProvider
                .overrideWithValue((_, _) async => BigInt.from(100)),
          ],
          ledgerSignedOperationServiceProvider.overrideWithValue(
            _FakeLedgerSignedOperationService(status),
          ),
          sendRecentRecipientStoreProvider.overrideWithValue(store),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: Consumer(
            builder: (_, ref, _) {
              widgetRef = ref;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    onRef?.call(widgetRef);
    final isDeposit = flowKind == SendFlowKind.quantumSafeMoveIn;
    final args = SendReviewArgs(
      proposalId: BigInt.one,
      sendFlowId: 'test-send-flow',
      proposalAccountUuid: _account,
      address: _recipient,
      addressType: isDeposit ? 'quantum_safe' : 'unified',
      fundingPool: isDeposit
          ? 'ironwood'
          : fromVault
          ? 'quantum_safe_only'
          : null,
      amountZatoshi: BigInt.from(100000),
      feeZatoshi: BigInt.from(10000),
      needsSaplingParams: false,
      flowKind: flowKind,
      isPaymentRequest: isPaymentRequest,
    );
    lastOutcome = await tester.runAsync(
      () => runSendBroadcast(
        ref: widgetRef,
        l10n: testL10n,
        args: vaultPayment == null
            ? args
            : VaultSignedReview(
                args,
                widgetRef.read(rpcEndpointProvider).networkName,
                payment: vaultPayment,
              ),
        keystone: keystone
            ? KeystoneBroadcastArgs(
                reviewArgs: args,
                pcztWithProofs: const [
                  [3, 3, 3],
                ],
                pcztWithSignatures: const [
                  [9, 9],
                ],
                quantumSafe: quantumSafe,
                isRecoveryRetry: recoveryRetry,
              )
            : null,
        ledger: keystone || software || nativeLedger || vaultPayment != null
            ? null
            : LedgerBroadcastArgs(
                reviewArgs: args,
                operationId: 'send:$_account:test-send-flow',
              ),
        confirmSaplingParamsDownload: () async => false,
      ),
    );
    return store;
  }

  for (final keystone in [false, true]) {
    final wallet = keystone ? 'Keystone' : 'Ledger';

    testWidgets('a completed $wallet send records its recipient', (
      tester,
    ) async {
      final store = await broadcast(tester, keystone: keystone);

      expect(store.records, [(_account, _recipient, true)]);
    });

    testWidgets('a $wallet send that is still queued records nothing', (
      tester,
    ) async {
      final status = keystone ? 'partial_broadcast' : 'pending';
      final store = await broadcast(tester, keystone: keystone, status: status);

      expect(store.records, isEmpty);
    });
  }

  testWidgets(
    'a Quantum-Safe Keystone send that a block interrupts catches up and '
    'submits the same signature again',
    (tester) async {
      rustApi.tipRaces = 1;
      final store = await broadcast(tester, keystone: true, quantumSafe: true);

      expect(_syncSteps, [('wallet', _account), ('pq', _account)]);
      expect(rustApi.finished, [
        [9, 9],
        [9, 9],
      ]);
      expect(store.records, [(_account, _recipient, true)]);
    },
  );

  testWidgets(
    'a Keystone deposit retries the same signature after PQ history catches up',
    (tester) async {
      rustApi.pqHistoryBehind = true;
      await broadcast(
        tester,
        keystone: true,
        quantumSafe: true,
        flowKind: SendFlowKind.quantumSafeMoveIn,
      );

      expect(lastOutcome?.phase, SendBroadcastPhase.succeeded);
      expect(lastOutcome?.txid, 'aa' * 32);
      expect(_syncSteps, [('wallet', _account), ('pq', _account)]);
      expect(rustApi.finished, [
        [9, 9],
        [9, 9],
      ]);
    },
  );

  testWidgets(
    'a Quantum-Safe Keystone send that Rust keeps open offers the same '
    'signature again',
    (tester) async {
      rustApi.finishFailure = const ApiWalletError(
        code: ApiWalletErrorCode.retryAfterRecovery,
        message: 'transport error',
      );
      await broadcast(tester, keystone: true, quantumSafe: true);

      expect(lastOutcome?.phase, SendBroadcastPhase.failed);
      expect(lastOutcome?.canRetryBroadcast, isTrue);
      expect(lastOutcome?.proposalConsumed, isFalse);
      expect(rustApi.discards, 0);
    },
  );

  testWidgets(
    'a failed catch-up keeps the Keystone signature Rust still holds',
    (tester) async {
      rustApi.finishFailure = const ApiWalletError(
        code: ApiWalletErrorCode.retryAfterRecovery,
        message: 'Sync Quantum-Safe funds before sending',
      );
      _catchUpFailure = StateError('sync timed out');
      await broadcast(tester, keystone: true, quantumSafe: true);

      expect(lastOutcome?.canRetryBroadcast, isTrue);
      expect(rustApi.discards, 0);
    },
  );

  testWidgets(
    'a retried Quantum-Safe Keystone payment releases a request Rust closed',
    (tester) async {
      rustApi.finishFailure = Exception('Invalid Keystone reply');
      await broadcast(
        tester,
        keystone: true,
        quantumSafe: true,
        recoveryRetry: true,
      );

      expect(lastOutcome?.canRetryBroadcast, isFalse);
      expect(rustApi.discards, 1);
    },
  );

  testWidgets('a frozen pool is reported and does not switch servers', (
    tester,
  ) async {
    rustApi.frozenPool = 'sapling';
    // Read as a server fault, this text would start a failover.
    rustApi.message =
        'SendTransaction gRPC failed: status: Unavailable, message: "the '
        'sapling pool is frozen from height 60"';
    late WidgetRef ref;
    final store = await broadcast(
      tester,
      software: true,
      status: 'pending_broadcast',
      flowKind: SendFlowKind.poolMigration,
      onRef: (value) => ref = value,
    );

    expect(lastOutcome?.phase, SendBroadcastPhase.pendingBroadcast);
    expect(lastOutcome?.frozenPool, 'sapling');
    final servers = ref.read(rpcEndpointFailoverProvider);
    expect(servers.current, servers.primary);
    expect(store.records, isEmpty);
  });

  for (final (refusal, pool) in [
    ('the Sapling pool is frozen from height 60', 'sapling'),
    ('this node\'s mempool refuses sapling transactions', null),
  ]) {
    testWidgets('a Vault move reports a frozen pool ($pool): $refusal', (
      tester,
    ) async {
      late WidgetRef ref;
      final payment = _RefusedVaultPayment(
        'Transaction 1 of 1 has an unknown broadcast result: '
        'SendTransaction gRPC failed: status: Unavailable, message: "$refusal"',
      );
      await broadcast(
        tester,
        vaultPayment: payment,
        flowKind: SendFlowKind.poolMigration,
        onRef: (value) => ref = value,
      );

      expect(lastOutcome?.phase, SendBroadcastPhase.pendingBroadcast);
      expect(lastOutcome?.frozenPool, pool);
      // Rust keeps the stored transaction's notes until it expires.
      expect(lastOutcome?.proposalConsumed, isTrue);
      expect((payment.broadcasts, payment.cancels), (1, 0));
      if (pool != null) {
        final servers = ref.read(rpcEndpointFailoverProvider);
        expect(servers.current, servers.primary);
      }
    });
  }

  testWidgets('a queued Quantum-Safe Keystone payment follows sync', (
    tester,
  ) async {
    await broadcast(
      tester,
      keystone: true,
      quantumSafe: true,
      status: 'pending_broadcast',
    );

    expect(lastOutcome?.phase, SendBroadcastPhase.pendingBroadcast);
    expect(lastOutcome?.paymentTxid, _fundingTxid);
    expect(lastOutcome?.activityTxid, _fundingTxid);
  });

  for (final wallet in ['Keystone', 'software', 'Ledger', 'Vault']) {
    final software = wallet == 'software';
    final keystone = wallet == 'Keystone';
    testWidgets('a $wallet deposit retries on the fallback server', (
      tester,
    ) async {
      final endpoint = _TestEndpoint();
      rustApi.tipRaces = 1;
      await broadcast(
        tester,
        keystone: keystone,
        software: software,
        quantumSafe: true,
        flowKind: SendFlowKind.quantumSafeMoveIn,
        endpoint: endpoint,
        vaultPayment: wallet == 'Vault' ? _TipRacePayment(rustApi) : null,
        onCatchUp: (ref) async {
          final switched = await ref
              .read(rpcEndpointFailoverProvider.notifier)
              .switchToFallbackFor(
                Exception('gRPC connect failed: connection refused'),
                operation: 'foreground sync',
              );
          expect(switched, isTrue);
        },
      );

      expect(lastOutcome?.phase, SendBroadcastPhase.succeeded);
      expect(_syncSteps, [
        ('wallet', _account),
        if (!software) ('pq', _account),
      ]);
      expect(rustApi.attemptUrls, [
        endpoint.initial.normalizedLightwalletdUrl,
        fallbackRpcEndpointConfigFor(
          endpoint.initial,
        )!.normalizedLightwalletdUrl,
      ]);
      if (keystone) {
        expect(rustApi.finished, [
          [9, 9],
          [9, 9],
        ]);
      }
    });

    testWidgets(
      'a $wallet retry stops when the user changes server settings during sync',
      (tester) async {
        final endpoint = _TestEndpoint();
        rustApi.tipRaces = 1;
        await broadcast(
          tester,
          keystone: keystone,
          software: software,
          quantumSafe: true,
          endpoint: endpoint,
          fromVault: wallet == 'Vault',
          vaultPayment: wallet == 'Vault' ? _TipRacePayment(rustApi) : null,
          onCatchUp: (_) async => endpoint.selectCustomServer(),
        );

        expect(lastOutcome?.phase, SendBroadcastPhase.failed);
        expect(lastOutcome?.txid, isNull);
        expect(_syncSteps, [('wallet', _account)]);
        expect(rustApi.attemptUrls, [
          endpoint.initial.normalizedLightwalletdUrl,
        ]);
      },
    );
  }

  testWidgets('Vault never replays a tip error without a retained payment', (
    tester,
  ) async {
    final payment = _TipRacePayment(rustApi, code: ApiWalletErrorCode.other);
    rustApi.tipRaces = 1;
    await broadcast(tester, vaultPayment: payment, fromVault: true);
    expect(lastOutcome?.phase, SendBroadcastPhase.failed);
    expect(lastOutcome?.canRetryBroadcast, isFalse);
    expect(_syncSteps, isEmpty);
    expect(rustApi.attemptUrls, hasLength(1));
    expect(payment.cancels, 1);
  });

  testWidgets('Vault keeps a non-tip retry code for manual recovery only', (
    tester,
  ) async {
    final payment = _TipRacePayment(rustApi, message: 'transport error');
    rustApi.tipRaces = 1;
    await broadcast(tester, vaultPayment: payment, fromVault: true);
    expect(lastOutcome?.phase, SendBroadcastPhase.failed);
    expect(lastOutcome?.canRetryBroadcast, isTrue);
    expect(_syncSteps, isEmpty);
    expect(rustApi.attemptUrls, hasLength(1));
    expect(payment.cancels, 0);
  });

  for (final failedCatchUp in [true, false]) {
    testWidgets(
      'Vault retains the signed payment when retry fails (catch-up=$failedCatchUp)',
      (tester) async {
        final payment = _TipRacePayment(rustApi);
        rustApi.tipRaces = 3;
        if (failedCatchUp) _catchUpFailure = StateError('sync timed out');
        await broadcast(tester, vaultPayment: payment, fromVault: true);
        expect(lastOutcome?.phase, SendBroadcastPhase.failed);
        expect(lastOutcome?.canRetryBroadcast, isTrue);
        expect(lastOutcome?.proposalConsumed, isFalse);
        expect(rustApi.attemptUrls, hasLength(failedCatchUp ? 1 : 3));
        expect(payment.cancels, 0);
      },
    );
  }

  testWidgets(
    'a tip error after Ledger signing starts never replays the payment',
    (tester) async {
      final endpoint = _TestEndpoint();
      rustApi.ledgerStarted = true;
      rustApi.tipRaces = 1;
      await broadcast(tester, quantumSafe: true, endpoint: endpoint);

      expect(lastOutcome?.phase, SendBroadcastPhase.failed);
      expect(_syncSteps, isEmpty);
      expect(rustApi.attemptUrls, [endpoint.initial.normalizedLightwalletdUrl]);
    },
  );

  for (final (wallet, vault) in [
    ('software', true),
    ('software', false),
    ('Keystone', true),
    ('Ledger', true),
  ]) {
    for (final (status, txids, receipt, payment) in [
      ('broadcasted', [_fundingTxid, _paymentTxid], _paymentTxid, _paymentTxid),
      (
        'partial_broadcast',
        [_fundingTxid, _paymentTxid],
        _fundingTxid,
        _paymentTxid,
      ),
      (
        'pending_broadcast',
        [_fundingTxid, _paymentTxid],
        _fundingTxid,
        _paymentTxid,
      ),
      // An incomplete result must never identify the funding leg as payment.
      ('partial_broadcast', [_fundingTxid], _fundingTxid, null),
      ('pending_broadcast', [_fundingTxid], _fundingTxid, null),
    ]) {
      testWidgets(
        'a $wallet TEX payment (vault=$vault) follows the transaction that pays the '
        'recipient ($status, ${txids.length} reported)',
        (tester) async {
          rustApi.txids = txids.join(',');
          rustApi.totalCount = 2;
          await broadcast(
            tester,
            keystone: wallet == 'Keystone',
            software: wallet == 'software',
            quantumSafe: true,
            fromVault: vault,
            status: status,
          );

          expect(
            lastOutcome?.phase,
            status == 'broadcasted'
                ? SendBroadcastPhase.succeeded
                : SendBroadcastPhase.pendingBroadcast,
          );
          expect(lastOutcome?.txid, receipt);
          expect(lastOutcome?.paymentTxid, payment);
          // Only Vault payments are listed under their first transaction.
          expect(lastOutcome?.activityTxid, vault ? _fundingTxid : payment);
        },
      );
    }
  }

  testWidgets('a completed software send records its recipient', (
    tester,
  ) async {
    final store = await broadcast(tester, software: true);

    expect(store.records, [(_account, _recipient, true)]);
  });

  testWidgets('an expired send records nothing', (tester) async {
    final store = await broadcast(tester, status: 'expired');

    expect(store.records, isEmpty);
  });

  testWidgets('a donation records nothing', (tester) async {
    final store = await broadcast(tester, flowKind: SendFlowKind.donation);

    expect(store.records, isEmpty);
  });

  testWidgets('a payment request records nothing', (tester) async {
    final store = await broadcast(tester, isPaymentRequest: true);

    expect(store.records, isEmpty);
  });
}

class _MemoryRecentStore implements SendRecentRecipientStore {
  final records = <(String, String, bool)>[];

  @override
  Future<List<SendRecentRecipient>> load({required String accountUuid}) async =>
      const [];

  @override
  Future<void> record({
    required String accountUuid,
    required SendRecentRecipient recipient,
  }) async {
    records.add((accountUuid, recipient.address, recipient.isShielded));
  }

  @override
  Future<void> deleteForAccount({required String accountUuid}) async {}
}

AppBootstrapState _bootstrap({
  required bool isHardware,
  required HardwareSignerKind? signer,
}) {
  return AppBootstrapState(
    initialLocation: '/send/status',
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: _account,
          name: 'Account 1',
          order: 0,
          isHardware: isHardware,
          hardwareSignerKind: signer,
          zip32AccountIndex: signer == HardwareSignerKind.vault ? 0 : null,
        ),
      ],
      activeAccountUuid: _account,
      activeAddress: 'u1activeaddress',
    ),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: kZcashDefaultNetworkName,
    rpcEndpointConfig: _fixedRpcEndpoint(),
    themeMode: ThemeMode.system,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
}

class _FakeAccountNotifier extends AccountNotifier {
  // The send path zeroizes the buffer, so each request gets a fresh one.
  @override
  Future<Uint8List?> getMnemonicBytesForAccount(String uuid) async =>
      Uint8List.fromList(const [1, 2, 3]);
}

class _FakeAppSecurityNotifier extends AppSecurityNotifier {
  @override
  String requireSessionPasswordForNativeSecretUse() => 'test-password';
}

final _syncSteps = <(String, String)>[];
Object? _catchUpFailure;

class _FakeDiscovery extends QuantumSafeDiscovery {
  _FakeDiscovery(super.ref, this.rustApi);

  final _ProposalRustApi rustApi;

  @override
  Future<void> refresh(
    String accountUuid, {
    HardwareKeyPolicy policy = HardwareKeyPolicy.storedOnly,
  }) async {
    _syncSteps.add(('pq', accountUuid));
    rustApi.pqHistoryBehind = false;
  }
}

class _TestEndpoint extends RpcEndpointNotifier {
  final initial = defaultRpcEndpointConfig('test');

  @override
  RpcEndpointConfig build() => initial;

  void selectCustomServer() {
    state = initial.copyWith(
      lightwalletdUrl: 'https://custom.example:443',
      presetId: kCustomRpcEndpointPresetId,
    );
  }
}

class _FakeSyncNotifier extends SyncNotifier {
  _FakeSyncNotifier(this.onCatchUp);

  final Future<void> Function(Ref)? onCatchUp;

  @override
  Future<SyncState> build() async =>
      SyncState(accountUuid: _account, hasAccountScopedData: true);

  @override
  Future<void> refreshAfterSend() async {}

  @override
  Future<void> refreshAfterProposalRelease(String accountUuid) async {}

  @override
  Future<void> restartSync() async {}

  @override
  Future<void> catchUpToTip({required String accountUuid}) async {
    _syncSteps.add(('wallet', accountUuid));
    await onCatchUp?.call(ref);
    if (_catchUpFailure case final failure?) throw failure;
  }
}

class _FakeLedgerSignedOperationService
    implements LedgerSignedOperationService {
  _FakeLedgerSignedOperationService(this.status);

  final String status;

  @override
  Future<String?> checkpoint({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? externalRef,
  }) async => null;

  @override
  Future<List<LedgerSignedOperationMetadata>> list() async => const [];

  @override
  Future<LedgerSignedOperationBroadcastResult> broadcast({
    required String operationId,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async => LedgerSignedOperationBroadcastResult(
    operationId: operationId,
    txid: 'aa' * 32,
    status: status,
    requiresAck: false,
  );

  @override
  Future<void> acknowledge(String operationId) async {}
}

class _TipRacePayment extends Fake implements VaultPayment {
  _TipRacePayment(
    this.api, {
    this.code = ApiWalletErrorCode.retryAfterRecovery,
    this.message = 'Sync Quantum-Safe funds before sending',
  });

  final _ProposalRustApi api;
  final ApiWalletErrorCode code;
  final String message;
  int cancels = 0;

  @override
  Future<StoreAndBroadcastPcztsResult> broadcast({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    api.attemptUrls.add(lightwalletdUrl);
    if (api.tipRaces > 0) {
      api.tipRaces--;
      throw ApiWalletError(code: code, message: message);
    }
    return StoreAndBroadcastPcztsResult(
      notices: const [],
      txids: _fundingTxid,
      status: 'broadcasted',
      broadcastedCount: 1,
      totalCount: 1,
    );
  }

  @override
  Future<void> cancel() async => cancels++;
}

class _RefusedVaultPayment extends Fake implements VaultPayment {
  _RefusedVaultPayment(this.message);

  final String message;
  int broadcasts = 0;
  int cancels = 0;

  @override
  Future<StoreAndBroadcastPcztsResult> broadcast({
    required String lightwalletdUrl,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async {
    broadcasts++;
    return StoreAndBroadcastPcztsResult(
      notices: const [],
      txids: 'aa' * 32,
      status: 'broadcast_unknown',
      broadcastedCount: 0,
      totalCount: 1,
      message: message,
    );
  }

  @override
  Future<void> cancel() async => cancels++;
}

class _FakeLedgerTransport extends Fake implements LedgerBonsaiTransport {
  @override
  Future<T> run<T>(
    String account,
    LedgerBonsaiAction<T> action, {
    bool discovery = false,
    bool inlinePicker = false,
    void Function()? checkCancelled,
  }) => action('3.12.0', null);
}

class _ProposalRustApi extends Fake implements RustLibApi {
  @override
  Future<void> crateApiPoolMigrationSetIronwoodRecoveryPrompt({
    required BigInt proposalId,
    required String sendFlowId,
    required FutureOr<bool> Function() confirmPublic,
  }) async {}

  String status = 'broadcasted';

  String txids = 'aa' * 32;
  int totalCount = 1;
  String? message;
  String? frozenPool;

  ExecuteProposalResult get _executed => ExecuteProposalResult(
    notices: const [],
    message: message,
    frozenPool: frozenPool,
    txids: txids,
    status: status,
    broadcastedCount: switch (status) {
      'broadcasted' => totalCount,
      'partial_broadcast' => 1,
      _ => 0,
    },
    totalCount: totalCount,
  );

  @override
  Future<ExecuteProposalResult> crateApiSyncExecuteProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> mnemonicBytes,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async => _attempt(lightwalletdUrl);

  @override
  Future<ExecuteProposalResult>
  crateApiSyncExecuteProposalWithMacosStoredMnemonic({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required String password,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async => _attempt(lightwalletdUrl);

  @override
  bool crateApiSyncBonsaiHardwareEnabled() => true;

  @override
  bool crateApiLedgerLedgerBonsaiOwnsProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) => true;

  @override
  Stream<LedgerBonsaiPaymentEvent> crateApiLedgerLedgerBonsaiExecuteProposal({
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required String appVersion,
  }) async* {
    if (ledgerStarted) {
      yield const LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.signing,
        coin: 1,
        coins: 1,
      );
    }
    yield LedgerBonsaiPaymentEvent(
      step: LedgerBonsaiPaymentStep.done,
      coin: 0,
      coins: 0,
      result: _attempt(lightwalletdUrl),
    );
  }

  @override
  Future<StoreAndBroadcastPcztsResult>
  crateApiSyncStoreAndBroadcastPcztsWithKeystoneSignaturesForProposal({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required BigInt proposalId,
    required String sendFlowId,
    required List<Uint8List> pcztWithProofs,
    required List<Uint8List> signatureBlobs,
    String? spendParamsPath,
    String? outputParamsPath,
  }) async => StoreAndBroadcastPcztsResult(
    notices: const [],
    txids: 'aa' * 32,
    status: status,
    broadcastedCount: status == 'broadcasted' ? 1 : 0,
    totalCount: 1,
  );

  bool ledgerStarted = false;
  int tipRaces = 0;
  bool pqHistoryBehind = false;
  Object? finishFailure;
  int discards = 0;
  final finished = <List<int>>[];
  final attemptUrls = <String>[];

  @override
  Future<ExecuteProposalResult> crateApiSyncBonsaiKeystoneFinish({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> signedPczt,
    Uint8List? paymentPczt,
  }) async {
    finished.add(signedPczt);
    if (finishFailure case final failure?) throw failure;
    return _attempt(lightwalletdUrl);
  }

  ExecuteProposalResult _attempt(String lightwalletdUrl) {
    attemptUrls.add(lightwalletdUrl);
    if (pqHistoryBehind) {
      throw Exception('Sync Quantum-Safe funds before sending');
    }
    if (tipRaces > 0) {
      tipRaces--;
      throw Exception('Sync Quantum-Safe funds before sending');
    }
    return _executed;
  }

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async => discards++;

  @override
  Future<void> crateApiSyncRetainProposalLockUntilExpiry({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {}
}

class _FakePathProviderPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePathProviderPlatform(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

// Recipient-history tests use a fixed broadcast transport, independently of
// automatic endpoint discovery.
RpcEndpointConfig _fixedRpcEndpoint() {
  final endpoint = defaultRpcEndpointConfig(kZcashDefaultNetworkName);
  return endpoint.network == ZcashNetwork.mainnet
      ? endpoint.copyWith(presetId: kManualUsRpcEndpointPresetId)
      : endpoint;
}
