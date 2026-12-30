import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_operation_lifecycle.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signed_operation_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/ledger/widgets/ledger_signing_modal.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_ledger_send_sign_screen.dart';
import 'package:zcash_wallet/src/features/send/services/note_consolidation_service.dart';
import 'package:zcash_wallet/src/features/send/services/nu9_hardware_signing.dart';
import 'package:zcash_wallet/src/features/send/services/sapling_params.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/features/send/widgets/consolidate_notes_dialog.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';

void main() {
  final api = _LockApi();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(api.retained.clear);

  testWidgets('Ledger checkpoints the reviewed batch once before broadcast', (
    tester,
  ) async {
    final flow = await _start(tester, HardwareSignerKind.ledger);
    expect(flow.events, ['create', 'sign', 'checkpoint', 'broadcast']);
    expect(flow.ledger?.operationId, 'send:account:flow');
    expect(flow.ledger?.reviewArgs, same(flow.review));
    expect(
      flow.result?.status,
      ConsolidateNotesHardwareBatchStatus.broadcasted,
    );
    expect(flow.result?.inputsConsolidated, 12);
    expect(flow.result?.hasPendingBroadcast, isFalse);
  });

  testWidgets(
    'lock during approval cancels Ledger and ignores a late response',
    (tester) async {
      final gate = Completer<List<int>>();
      final flow = await _start(
        tester,
        HardwareSignerKind.ledger,
        approval: gate,
      );
      expect(find.byType(LedgerSigningModal), findsOneWidget);
      flow.ref.read(appSecurityProvider.notifier).lock();
      await tester.pump();
      gate.complete([2]);
      await tester.pumpAndSettle();
      expect(flow.events, ['create', 'sign', 'cancel']);
      expect(
        flow.result?.status,
        ConsolidateNotesHardwareBatchStatus.cancelled,
      );
    },
  );

  testWidgets('expired approval returns to consolidation instead of Send', (
    tester,
  ) async {
    final flow = await _start(tester, HardwareSignerKind.ledger, expired: true);
    final modal = tester.widget<LedgerSigningModal>(
      find.byType(LedgerSigningModal),
    );
    modal.onFailureAction!();
    await tester.pumpAndSettle();
    expect(flow.events, ['create', 'cancel']);
    expect(flow.result?.status, ConsolidateNotesHardwareBatchStatus.cancelled);
    expect(find.byType(LedgerSigningModal), findsNothing);
  });

  testWidgets('terminal checkpoint errors do not promise an automatic retry', (
    tester,
  ) async {
    final gate = Completer<void>();
    final flow = await _start(
      tester,
      HardwareSignerKind.ledger,
      checkpoint: gate,
    );
    gate.completeError(
      const rust_sync.ApiWalletError(
        code: rust_sync.ApiWalletErrorCode.ledgerOperationTerminal,
        message: 'Checkpoint mismatch',
      ),
    );
    await tester.pumpAndSettle();
    tester
        .widget<LedgerSigningModal>(find.byType(LedgerSigningModal))
        .onCancel!();
    await tester.pumpAndSettle();
    expect(flow.result?.status, ConsolidateNotesHardwareBatchStatus.failed);
    expect(flow.result?.proposalConsumed, isTrue);
    expect(
      flow.result?.errorMessage,
      flow.ref.context.l10n.sendLedgerCouldNotVerifySaved,
    );
    expect(api.retained, [(BigInt.one, 'flow')]);
    expect(flow.events, isNot(contains('broadcast')));
  });

  testWidgets('lock during checkpoint leaves the outbox in charge', (
    tester,
  ) async {
    final checkpoint = Completer<void>();
    final flow = await _start(
      tester,
      HardwareSignerKind.ledger,
      checkpoint: checkpoint,
    );
    expect(flow.events, ['create', 'sign', 'checkpoint']);
    flow.ref.read(appSecurityProvider.notifier).lock();
    checkpoint.complete();
    await tester.pumpAndSettle();
    expect(flow.events, ['create', 'sign', 'checkpoint']);
    expect(api.retained, [(BigInt.one, 'flow')]);
    expect(
      flow.result?.status,
      ConsolidateNotesHardwareBatchStatus.broadcasted,
    );
    expect(flow.result?.hasPendingBroadcast, isTrue);
  });

  testWidgets('a consumed failure does not hand cleanup back to the parent', (
    tester,
  ) async {
    final flow = await _start(
      tester,
      HardwareSignerKind.ledger,
      phase: SendBroadcastPhase.failed,
    );
    expect(flow.result?.status, ConsolidateNotesHardwareBatchStatus.failed);
    expect(flow.result?.proposalConsumed, isTrue);
  });

  testWidgets('wallet mutation before outbox dispatch preserves the lock', (
    tester,
  ) async {
    final flow = await _start(tester, HardwareSignerKind.ledger);
    final lifecycle = flow.ref.read(ledgerOperationLifecycleProvider);
    await lifecycle.quiesceAndDrain();
    addTearDown(lifecycle.resume);
    final result = await runSendBroadcast(
      ref: flow.ref,
      l10n: flow.ref.context.l10n,
      args: flow.review!,
      ledger: flow.ledger,
      confirmSaplingParamsDownload: () async => false,
    );
    expect(result.phase, SendBroadcastPhase.pendingBroadcast);
    expect(api.retained, [(BigInt.one, 'flow')]);
  });

  testWidgets(
    'Vault owner is handed off once and an uncertain broadcast stops the batch',
    (tester) async {
      final flow = await _start(
        tester,
        HardwareSignerKind.vault,
        phase: SendBroadcastPhase.pendingBroadcast,
      );
      final review = flow.review! as VaultSignedReview;
      expect(review.payment, same(flow.payment));
      expect(review.consolidationTargetNotesMax, 10);
      expect(review.consolidationPriorPendingOutputsCount, 1);
      expect(flow.events, ['vault', 'broadcast']);
      expect(flow.result?.hasPendingBroadcast, isTrue);
      expect(flow.result?.statusMessage, contains('local tracking failed'));
      expect(flow.result?.inputsConsolidated, 0);
      expect(flow.payment.cancelled, isFalse);
      expect(
        () => requireSendSigner(
          account: flow.ref.read(accountProvider).value!.activeAccount,
          accountUuid: review.proposalAccountUuid,
          network: review.network,
          flowKind: review.flowKind,
          fundingPool: review.fundingPool,
          addressType: review.addressType,
          requiresTransparentInputs: false,
        ),
        returnsNormally,
      );
      expect(
        sendCapability(
          flowKind: review.flowKind,
          fundingPool: 'shielded_only',
          addressType: 'unified',
          requiresTransparentInputs: false,
        ),
        isNull,
      );
    },
  );

  testWidgets('a retained Vault approval is closed without reproposing', (
    tester,
  ) async {
    final flow = await _start(
      tester,
      HardwareSignerKind.vault,
      phase: SendBroadcastPhase.failed,
    );
    expect(flow.events, ['vault', 'broadcast']);
    expect(flow.payment.cancelled, isTrue);
    expect(flow.result?.status, ConsolidateNotesHardwareBatchStatus.failed);
  });

  testWidgets(
    'a stale Vault response is released before the parent gets control',
    (tester) async {
      final flow = await _start(
        tester,
        HardwareSignerKind.vault,
        lockBeforeReply: true,
      );
      expect(flow.events, ['vault']);
      expect(flow.payment.cancelled, isTrue);
      expect(
        flow.result?.status,
        ConsolidateNotesHardwareBatchStatus.cancelled,
      );
    },
  );
}

class _LockApi extends Fake implements RustLibApi {
  final retained = <(BigInt, String)>[];

  @override
  Future<void> crateApiSyncRetainProposalLockUntilExpiry({
    required BigInt proposalId,
    required String sendFlowId,
  }) async => retained.add((proposalId, sendFlowId));
}

class _Payment extends Fake implements VaultPayment {
  bool cancelled = false;
  @override
  Future<void> cancel() async => cancelled = true;
}

class _Flow extends Fake implements LedgerSignedOperationService {
  _Flow(this.checkpointGate);
  final Completer<void>? checkpointGate;
  final events = <String>[];
  final payment = _Payment();
  late WidgetRef ref;
  SendReviewArgs? review;
  LedgerBroadcastArgs? ledger;
  ConsolidateNotesHardwareBatchResult? result;

  @override
  Future<String?> checkpoint({
    required String operationId,
    required String accountUuid,
    required LedgerSignedOperationKind kind,
    required List<int> pcztWithProofsBytes,
    required List<int> pcztWithSignaturesBytes,
    String? externalRef,
  }) async {
    expectSync(pcztWithProofsBytes, [3]);
    expectSync(pcztWithSignaturesBytes, [2]);
    events.add('checkpoint');
    await checkpointGate?.future;
    return 'txid';
  }
}

Future<_Flow> _start(
  WidgetTester tester,
  HardwareSignerKind signer, {
  SendBroadcastPhase phase = SendBroadcastPhase.succeeded,
  Completer<List<int>>? approval,
  Completer<void>? checkpoint,
  bool lockBeforeReply = false,
  bool expired = false,
}) async {
  final flow = _Flow(checkpoint);
  final bootstrap = AppBootstrapState(
    initialLocation: '/',
    initialAccountState: AccountState(
      accounts: [
        AccountInfo(
          uuid: 'account',
          name: 'hardware',
          order: 0,
          isHardware: true,
          hardwareSignerKind: signer,
          zip32AccountIndex: 0,
        ),
      ],
      activeAccountUuid: 'account',
      activeAddress: 'u1own',
    ),
    initialSyncSnapshot: AppSyncSnapshot.empty,
    network: 'main',
    rpcEndpointConfig: defaultRpcEndpointConfig(
      'main',
    ).copyWith(presetId: kManualUsRpcEndpointPresetId),
    themeMode: ThemeMode.light,
    privacyModeEnabled: false,
    isPasswordConfigured: true,
    isUnlocked: true,
    passwordRotationRecoveryFailed: false,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(bootstrap),
        ledgerPcztSignerProvider.overrideWithValue((uuid, pczt) async {
          expectSync(uuid, 'account');
          expectSync(pczt, [1]);
          flow.events.add('sign');
          return approval == null ? [2] : await approval.future;
        }),
        ledgerOperationCancellerProvider.overrideWithValue(
          () async => flow.events.add('cancel'),
        ),
        ledgerSignedOperationServiceProvider.overrideWithValue(flow),
        nu9LedgerSigningSurfaceProvider.overrideWithValue(
          (review, session) => MobileLedgerSendSignScreen(
            args: review,
            consolidation: session,
            loadWalletDbPath: () async => 'wallet.db',
            loadSaplingParams: () async => const SaplingParamsStatus(
              spendPath: '',
              outputPath: '',
              spendExists: false,
              outputExists: false,
            ),
            createPczt:
                ({
                  required dbPath,
                  required lightwalletdUrl,
                  required network,
                  required proposalId,
                  required sendFlowId,
                }) async {
                  flow.events.add('create');
                  expectSync(proposalId, BigInt.one);
                  expectSync(sendFlowId, 'flow');
                  if (expired) throw StateError('Proposal not found');
                  return [0];
                },
            redactPczt: ({required pcztBytes}) async => [1],
            addProofs:
                ({
                  required pcztBytes,
                  spendParamsPath,
                  outputParamsPath,
                }) async => [3],
          ),
        ),
        vaultSignerProvider.overrideWithValue((
          ref, {
          required accountUuid,
          required open,
          valid,
          guidance,
        }) async {
          flow.events.add('vault');
          if (lockBeforeReply) ref.read(appSecurityProvider.notifier).lock();
          return flow.payment;
        }),
        consolidationBroadcastProvider.overrideWithValue(({
          required ref,
          required l10n,
          required args,
          keystone,
          ledger,
          required confirmSaplingParamsDownload,
          shouldAbort,
        }) async {
          flow.events.add('broadcast');
          flow.ledger = ledger;
          flow.review = args;
          expectSync(args.flowKind, SendFlowKind.consolidation);
          expectSync(args.proposalId, BigInt.one);
          expectSync(args.sendFlowId, 'flow');
          expectSync(args.address, 'u1own');
          expectSync(await shouldAbort!(), isFalse);
          return SendBroadcastOutcome(
            phase: phase,
            statusMessage: phase == SendBroadcastPhase.pendingBroadcast
                ? l10n.sendBroadcastTrackingFailed
                : null,
            proposalConsumed:
                ledger != null || phase != SendBroadcastPhase.failed,
            canRetryBroadcast:
                ledger == null && phase == SendBroadcastPhase.failed,
          );
        }),
      ],
      child: MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
        home: Consumer(
          builder: (_, ref, _) {
            flow.ref = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  unawaited(
    signNu9HardwareBatch(
      context: flow.ref.context,
      ref: flow.ref,
      accountUuid: 'account',
      signer: signer,
      proposal: rust_sync.ConsolidationBatchProposalResult(
        proposalId: BigInt.one,
        poolName: 'ironwood',
        inputsCount: 12,
        outputZatoshi: BigInt.from(11988000),
        feeZatoshi: BigInt.from(12000),
        remainingSpendableNoteCount: 9,
        needsMoreBatches: false,
        needsMoreAfterConfirmation: false,
      ),
      sendFlowId: 'flow',
      ownUnifiedAddress: 'u1own',
      targetNotesMax: 10,
      priorPendingOutputsCount: 1,
    ).then((result) => flow.result = result),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
  return flow;
}
