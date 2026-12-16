// path_provider / plugin platform fakes back the broadcast flow's wallet DB
// path resolution.
// ignore_for_file: depend_on_referenced_packages
@Tags(['mobile'])
library;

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
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/send/services/recent_send_recipients.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_failover_provider.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../support/test_l10n.dart';

const _account = 'test-account';
const _recipient = 'u1recipient000000000000000000000000000000';

void main() {
  final rustApi = _ProposalRustApi();
  SendBroadcastOutcome? lastOutcome;
  late Future<void> Function() retry;
  setUpAll(() => RustLib.initMock(api: rustApi));
  tearDownAll(RustLib.dispose);

  setUp(() async {
    _syncSteps.clear();
    rustApi.finished.clear();
    rustApi.finishUrls.clear();
    rustApi.tipRaces = 0;
    rustApi.discarded.clear();
    rustApi.finishError = null;
    rustApi.pqHistoryBehind = false;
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
    bool software = false,
    SendFlowKind flowKind = SendFlowKind.send,
    bool isPaymentRequest = false,
    Future<void> Function(Ref)? onCatchUp,
    _TestEndpoint? endpoint,
  }) async {
    rustApi.status = status;
    final store = _MemoryRecentStore();
    late WidgetRef widgetRef;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(
            _bootstrap(isHardware: !software),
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
    final isDeposit = flowKind == SendFlowKind.quantumSafeMoveIn;
    final args = SendReviewArgs(
      proposalId: BigInt.one,
      sendFlowId: 'test-send-flow',
      proposalAccountUuid: _account,
      address: _recipient,
      addressType: isDeposit ? 'quantum_safe' : 'unified',
      fundingPool: isDeposit ? 'ironwood' : null,
      amountZatoshi: BigInt.from(100000),
      feeZatoshi: BigInt.from(10000),
      needsSaplingParams: false,
      flowKind: flowKind,
      isPaymentRequest: isPaymentRequest,
    );
    retry = () async {
      final payload = lastOutcome!.keystoneRetry!;
      lastOutcome = await tester.runAsync(
        () => runSendBroadcast(
          ref: widgetRef,
          l10n: testL10n,
          args: payload.reviewArgs,
          keystone: payload,
          confirmSaplingParamsDownload: () async => false,
        ),
      );
    };
    lastOutcome = await tester.runAsync(
      () => runSendBroadcast(
        ref: widgetRef,
        l10n: testL10n,
        args: args,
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
              )
            : null,
        ledger: keystone || software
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
    'a Keystone deposit retries the same signature on the fallback server',
    (tester) async {
      final endpoint = _TestEndpoint();
      rustApi.tipRaces = 1;
      await broadcast(
        tester,
        keystone: true,
        quantumSafe: true,
        flowKind: SendFlowKind.quantumSafeMoveIn,
        endpoint: endpoint,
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
      expect(_syncSteps, [('wallet', _account), ('pq', _account)]);
      expect(rustApi.finishUrls, [
        endpoint.initial.normalizedLightwalletdUrl,
        fallbackRpcEndpointConfigFor(
          endpoint.initial,
        )!.normalizedLightwalletdUrl,
      ]);
      expect(rustApi.finished, [
        [9, 9],
        [9, 9],
      ]);
    },
  );

  testWidgets(
    'a Keystone retry stops when the user changes server settings during sync',
    (tester) async {
      final endpoint = _TestEndpoint();
      rustApi.tipRaces = 1;
      await broadcast(
        tester,
        keystone: true,
        quantumSafe: true,
        endpoint: endpoint,
        onCatchUp: (_) async => endpoint.selectCustomServer(),
      );

      expect(lastOutcome?.phase, SendBroadcastPhase.failed);
      expect(lastOutcome?.txid, isNull);
      expect(_syncSteps, [('wallet', _account)]);
      expect(rustApi.finishUrls, [endpoint.initial.normalizedLightwalletdUrl]);
    },
  );

  testWidgets('cancelling the sync wait never submits the signed reply', (
    tester,
  ) async {
    rustApi.tipRaces = 1;
    await broadcast(
      tester,
      keystone: true,
      quantumSafe: true,
      onCatchUp: (ref) async {
        final cancel = ref.read(keystoneSyncWaitsProvider)['test-send-flow']!;
        cancel();
        cancel();
      },
    );
    expect(lastOutcome?.phase, SendBroadcastPhase.aborted);
    expect(lastOutcome?.canRetryBroadcast, isFalse);
    expect(rustApi.finished, hasLength(1));
    expect(rustApi.discarded, [(BigInt.one, 'test-send-flow')]);
    expect(_syncSteps, [('wallet', _account)]);
  });

  testWidgets(
    'a signed deposit survives repeated sync deadlines and retries once',
    (tester) async {
      rustApi.tipRaces = 1;
      var slow = true;
      await broadcast(
        tester,
        keystone: true,
        quantumSafe: true,
        flowKind: SendFlowKind.quantumSafeMoveIn,
        onCatchUp: (_) async {
          if (slow) throw WalletSyncTimeout();
        },
      );

      expect(lastOutcome?.phase, SendBroadcastPhase.failed);
      expect(lastOutcome?.error, testL10n.sendStatusRetryAfterSync);
      expect(lastOutcome?.proposalConsumed, isFalse);
      expect(lastOutcome?.txid, isNull);
      final payload = lastOutcome!.keystoneRetry!;
      expect(payload.isRecoveryRetry, isTrue);
      expect(payload.quantumSafe, isTrue);
      await retry();
      expect(
        lastOutcome?.keystoneRetry?.pcztWithSignatures,
        same(payload.pcztWithSignatures),
      );
      expect(rustApi.finished, [
        [9, 9],
      ]);
      expect(rustApi.discarded, isEmpty);

      slow = false;
      await retry();
      expect(_syncSteps, [
        ('wallet', _account),
        ('wait', _account),
        ('wait', _account),
        ('pq', _account),
      ]);
      expect(rustApi.finished, [
        [9, 9],
        [9, 9],
      ]);
      expect(lastOutcome?.phase, SendBroadcastPhase.succeeded);
      expect(lastOutcome?.txid, 'aa' * 32);
      expect(lastOutcome?.canRetryBroadcast, isFalse);
      expect(lastOutcome?.proposalConsumed, isTrue);
      expect(rustApi.discarded, isEmpty);
    },
  );

  testWidgets(
    'a terminal error after retry releases the proposal even if its text mentions sync',
    (tester) async {
      rustApi.tipRaces = 3;
      await broadcast(tester, keystone: true, quantumSafe: true);
      expect(lastOutcome?.canRetryBroadcast, isTrue);
      expect(rustApi.finished, hasLength(3));
      rustApi.finishError = const ApiWalletError(
        code: ApiWalletErrorCode.other,
        message: 'Sync Quantum-Safe funds before sending',
      );
      await retry();
      expect(lastOutcome?.canRetryBroadcast, isFalse);
      expect(lastOutcome?.phase, SendBroadcastPhase.failed);
      expect(rustApi.finished, hasLength(4));
      expect(rustApi.discarded, [(BigInt.one, 'test-send-flow')]);
    },
  );

  testWidgets('a manual server change while waiting cancels the signed retry', (
    tester,
  ) async {
    final endpoint = _TestEndpoint();
    rustApi.tipRaces = 1;
    await broadcast(
      tester,
      keystone: true,
      quantumSafe: true,
      endpoint: endpoint,
      onCatchUp: (_) async => throw WalletSyncTimeout(),
    );
    endpoint.selectCustomServer();
    await retry();
    expect(lastOutcome?.canRetryBroadcast, isFalse);
    expect(rustApi.finished, hasLength(1));
    expect(rustApi.discarded, [(BigInt.one, 'test-send-flow')]);
  });

  testWidgets(
    'a saved Keystone payment without a transaction ID stays pending',
    (tester) async {
      final store = await broadcast(
        tester,
        keystone: true,
        quantumSafe: true,
        status: 'pending_broadcast',
      );
      expect(lastOutcome?.phase, SendBroadcastPhase.pendingBroadcast);
      expect(lastOutcome?.statusMessage, testL10n.sendBroadcastLocalRetry);
      expect(lastOutcome?.txid, isNull);
      expect(lastOutcome?.canRetryBroadcast, isFalse);
      expect(lastOutcome?.proposalConsumed, isTrue);
      expect(rustApi.finished, hasLength(1));
      expect(rustApi.discarded, isEmpty);
      expect(store.records, isEmpty);
    },
  );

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

AppBootstrapState _bootstrap({required bool isHardware}) {
  return AppBootstrapState(
    initialLocation: '/send/status',
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: _account,
          name: 'Account 1',
          order: 0,
          isHardware: isHardware,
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
  Future<void> waitForKeystoneSync({
    required String accountUuid,
    required bool startScan,
    required void Function() checkWaiting,
    Duration stallTimeout = const Duration(seconds: 30),
  }) async {
    _syncSteps.add((startScan ? 'wallet' : 'wait', accountUuid));
    await onCatchUp?.call(ref);
    checkWaiting();
  }
}

class _FakeLedgerSignedOperationService
    implements LedgerSignedOperationService {
  _FakeLedgerSignedOperationService(this.status);

  final String status;

  @override
  Future<void> checkpoint({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? externalRef,
  }) async {}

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

// Ledger broadcasts through the signed-operation service; Keystone and
// software sends broadcast through Rust.
class _ProposalRustApi extends Fake implements RustLibApi {
  String status = 'broadcasted';

  ExecuteProposalResult get _executed => ExecuteProposalResult(
    notices: const [],
    txids: status == 'pending_broadcast' ? '' : 'aa' * 32,
    status: status,
    broadcastedCount: status == 'broadcasted' ? 1 : 0,
    totalCount: 1,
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
  }) async => _executed;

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
  }) async => _executed;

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

  /// Quantum-Safe Keystone finishes still to fail with the tip race.
  int tipRaces = 0;
  ApiWalletError? finishError;
  final discarded = <(BigInt, String)>[];
  bool pqHistoryBehind = false;
  final finished = <List<int>>[];
  final finishUrls = <String>[];

  @override
  Future<ExecuteProposalResult> crateApiSyncBonsaiKeystoneFinish({
    required String dbPath,
    required String lightwalletdUrl,
    required BigInt proposalId,
    required String sendFlowId,
    required List<int> signedPczt,
  }) async {
    finished.add(signedPczt);
    finishUrls.add(lightwalletdUrl);
    if (finishError != null) throw finishError!;
    if (pqHistoryBehind || tipRaces > 0) {
      if (tipRaces > 0) tipRaces--;
      throw const ApiWalletError(
        code: ApiWalletErrorCode.retryAfterRecovery,
        message: 'Waiting for the wallet to catch up',
      );
    }
    return _executed;
  }

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    discarded.add((proposalId, sendFlowId));
  }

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
