@Tags(['mobile'])
library;

import 'package:zcash_wallet/src/features/ledger/widgets/ledger_procedure.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/core/zcash/spendable_wait.dart';
import 'package:zcash_wallet/src/features/send/screens/mobile/mobile_send_status_screen.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart'
    show TransactionFeeState, TransactionInfo;
import 'package:zcash_wallet/src/rust/api/vault_send.dart';
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_bonsai.dart';
import 'package:zcash_wallet/src/rust/api/ledger.dart'
    show LedgerBonsaiPaymentEvent, LedgerBonsaiPaymentStep;
import 'package:zcash_wallet/src/providers/pending_activity_evidence_provider.dart';
import 'package:zcash_wallet/src/providers/spendable_wait_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/test_l10n.dart';

const _address =
    'u1l8xunezsvhq8fgzfl7404m450nwnd76zshe7f5dxv5z3w4gthawuwukdn5aalh6g'
    '5wfshmrjmd5gh';

final _args = SendReviewArgs(
  proposalId: BigInt.from(1),
  sendFlowId: 'flow-1',
  proposalAccountUuid: 'account-1',
  address: _address,
  addressType: 'unified',
  amountZatoshi: BigInt.from(12312000000),
  feeZatoshi: BigInt.from(15000),
  needsSaplingParams: false,
  memo: 'thanks!',
);

MobileSendBroadcastRunner _runner(Future<SendBroadcastOutcome> outcome) {
  return ({
    required ref,
    required l10n,
    required args,
    keystone,
    ledger,
    required confirmSaplingParamsDownload,
    shouldAbort,
  }) => outcome;
}

Widget _app({
  required MobileSendBroadcastRunner broadcastRunner,
  SendReviewArgs? args,
  double textScale = 1,
  bool ledgerReview = false,
  KeystoneBroadcastArgs? keystone,
  LedgerBroadcastArgs? ledger,
  SpendableWait? spendableWait,
}) {
  return ProviderScope(
    overrides: [
      syncProvider.overrideWith(FakeSyncNotifier.new),
      if (spendableWait != null)
        // Only the paying account has the wait, whichever account is active.
        spendableWaitProvider.overrideWith(
          (ref, accountUuid) =>
              accountUuid == (args ?? _args).proposalAccountUuid
              ? spendableWait
              : null,
        ),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: AppTheme(
        data: AppThemeData.light,
        child: MobileSendStatusScreen(
          args: args ?? _args,
          ledgerReview: ledgerReview,
          keystone: keystone,
          ledger: ledger,
          broadcastRunner: broadcastRunner,
        ),
      ),
    ),
  );
}

const _queuedTxid =
    'd6e03b5276de779d532791a82a28da7fb6b60524bf5996f4d7629cd794682c01';
const _otherTxid =
    '1c826497dc926d4f6f99bf42506b6f7bda82a282a89127539d77ed6725b30e6d';

/// Sync state whose history holds the queued payment at [height]; 0 is unmined.
SyncState _syncWithPayment(BigInt height, {String txid = _queuedTxid}) =>
    SyncState(
      accountUuid: 'account-1',
      recentTransactions: [
        TransactionInfo(
          txidHex: txid,
          minedHeight: height,
          expiredUnmined: false,
          accountBalanceDelta: 0,
          fee: BigInt.zero,
          feeState: TransactionFeeState.known,
          blockTime: BigInt.zero,
          isTransparent: true,
          txKind: 'sent',
          displayAmount: BigInt.one,
          displayPool: 'transparent',
          createdTime: BigInt.zero,
          detailsComplete: true,
          provisional: false,
          amountIncludesFee: false,
        ),
      ],
    );

/// The "safe to leave this receipt" flag the payment-URI drain reads.
bool _sendStatusTerminal(WidgetTester tester) {
  return ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp)),
    listen: false,
  ).read(sendStatusTerminalProvider);
}

Widget _ledgerApp({required MobileSendBroadcastRunner broadcastRunner}) {
  return ProviderScope(
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.light,
        child: MobileSendStatusScreen(
          args: _args,
          ledger: LedgerBroadcastArgs(
            reviewArgs: _args,
            operationId: 'send:account-1:flow-1',
          ),
          broadcastRunner: broadcastRunner,
        ),
      ),
    ),
  );
}

bool _statusRouteCanPop(WidgetTester tester) {
  final popScope = tester.widget<PopScope<void>>(find.byType(PopScope<void>));
  return popScope.canPop;
}

/// Rust stand-in for the one call the receipt makes on its own: releasing a
/// proposal the broadcast did not consume.
class _RustApiFake implements RustLibApi {
  final discardCalls = <(BigInt, String)>[];

  /// Holds `discardProposal` open so a test can read the terminal flag while
  /// the release is still in flight.
  Completer<void>? discardGate;

  /// How many more `discardProposal` calls fail before one succeeds.
  int discardFailuresRemaining = 0;

  @override
  Future<void> crateApiSyncDiscardProposal({
    required BigInt proposalId,
    required String sendFlowId,
  }) async {
    discardCalls.add((proposalId, sendFlowId));
    final gate = discardGate;
    if (gate != null) await gate.future;
    if (discardFailuresRemaining > 0) {
      discardFailuresRemaining--;
      throw Exception('transient wallet DB unlock failure');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _RustApiFake rustApi;

  setUpAll(() {
    rustApi = _RustApiFake();
    RustLib.initMock(api: rustApi);
  });
  tearDownAll(RustLib.dispose);

  setUp(() {
    rustApi.discardCalls.clear();
    rustApi.discardGate = null;
    rustApi.discardFailuresRemaining = 0;
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(520, 1100)
      ..devicePixelRatio = 1.0;
  });

  for (final phase in [
    SendBroadcastPhase.succeeded,
    SendBroadcastPhase.pendingBroadcast,
    SendBroadcastPhase.failed,
  ]) {
    testWidgets(
      'donation receipt presents $phase without replaying the review',
      (tester) async {
        final args = SendReviewArgs(
          proposalId: _args.proposalId,
          sendFlowId: _args.sendFlowId,
          proposalAccountUuid: _args.proposalAccountUuid,
          address: _args.address,
          addressType: _args.addressType,
          amountZatoshi: _args.amountZatoshi,
          feeZatoshi: _args.feeZatoshi,
          needsSaplingParams: false,
          flowKind: SendFlowKind.donation,
        );
        await tester.pumpWidget(
          _app(
            args: args,
            broadcastRunner: _runner(
              Future.value(
                SendBroadcastOutcome(phase: phase, proposalConsumed: true),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        expect(
          find.text(switch (phase) {
            SendBroadcastPhase.succeeded => 'Thank you for\nsupporting Vizor',
            SendBroadcastPhase.pendingBroadcast => 'Donation queued',
            _ => 'Donation failed',
          }),
          findsOneWidget,
        );
        expect(_statusRouteCanPop(tester), isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'donation thank you remains accessible with large text on a short phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      final args = SendReviewArgs(
        proposalId: _args.proposalId,
        sendFlowId: _args.sendFlowId,
        proposalAccountUuid: _args.proposalAccountUuid,
        address: _args.address,
        addressType: _args.addressType,
        amountZatoshi: _args.amountZatoshi,
        feeZatoshi: _args.feeZatoshi,
        needsSaplingParams: false,
        flowKind: SendFlowKind.donation,
      );
      await tester.pumpWidget(
        _app(
          args: args,
          textScale: 2,
          broadcastRunner: _runner(
            Future.value(
              const SendBroadcastOutcome(
                phase: SendBroadcastPhase.succeeded,
                proposalConsumed: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Done'));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Done')).bottom, lessThanOrEqualTo(640));
    },
  );

  testWidgets('Vault retry reuses the payment without a Keystone payload', (
    tester,
  ) async {
    final payment = _Payment();
    var calls = 0;
    await tester.pumpWidget(
      _app(
        args: VaultSignedReview(_args, 'main', payment: payment),
        broadcastRunner:
            ({
              required ref,
              required l10n,
              required args,
              keystone,
              ledger,
              required confirmSaplingParamsDownload,
              shouldAbort,
            }) async {
              expect(keystone, isNull);
              final review = args as VaultSignedReview;
              expect(review.payment, same(payment));
              expect(review.isRecoveryRetry, calls > 0);
              calls++;
              return SendBroadcastOutcome(
                phase: calls == 1
                    ? SendBroadcastPhase.failed
                    : SendBroadcastPhase.succeeded,
                proposalConsumed: calls > 1,
                canRetryBroadcast: calls == 1,
              );
            },
      ),
    );
    await tester.pump();
    expect(_sendStatusTerminal(tester), isFalse);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(calls, 2);
    expect(find.text('Sent!'), findsOneWidget);
  });

  testWidgets(
    'Keystone recovery keeps a retry action and reuses the signed payload',
    (tester) async {
      final payload = KeystoneBroadcastArgs(
        reviewArgs: _args,
        pcztWithProofs: const [
          [3, 3, 3],
        ],
        pcztWithSignatures: const [
          [9, 9],
        ],
      );
      final gate = Completer<SendBroadcastOutcome>();
      var calls = 0;
      await tester.pumpWidget(
        _app(
          keystone: payload,
          broadcastRunner:
              ({
                required ref,
                required l10n,
                required args,
                keystone,
                ledger,
                required confirmSaplingParamsDownload,
                shouldAbort,
              }) async {
                expect(keystone!.pcztWithProofs, same(payload.pcztWithProofs));
                expect(
                  keystone.pcztWithSignatures,
                  same(payload.pcztWithSignatures),
                );
                expect(keystone.isRecoveryRetry, calls > 0);
                calls++;
                if (calls == 1) {
                  return const SendBroadcastOutcome(
                    phase: SendBroadcastPhase.failed,
                    proposalConsumed: false,
                    canRetryBroadcast: true,
                    error:
                        'Wait for wallet sync, then retry this signed transaction.',
                  );
                }
                return gate.future;
              },
        ),
      );
      await tester.pump();
      expect(find.text('Retry'), findsOneWidget);
      expect(
        find.text("Nothing was sent, your funds haven't moved. Try again."),
        findsNothing,
      );
      expect(_sendStatusTerminal(tester), isFalse);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(calls, 2);
      expect(find.text('Sending...'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(_sendStatusTerminal(tester), isFalse);
      gate.complete(
        const SendBroadcastOutcome(
          phase: SendBroadcastPhase.succeeded,
          proposalConsumed: true,
        ),
      );
      await tester.pump();
      expect(find.text('Sent!'), findsOneWidget);
      expect(_sendStatusTerminal(tester), isTrue);
      expect(rustApi.discardCalls, isEmpty);
    },
  );

  testWidgets('leaving a Keystone retry releases the retained signed batch '
      'once', (tester) async {
    await tester.pumpWidget(
      _app(
        keystone: KeystoneBroadcastArgs(
          reviewArgs: _args,
          pcztWithProofs: const [
            [3, 3, 3],
          ],
          pcztWithSignatures: const [
            [9, 9],
          ],
        ),
        broadcastRunner: _runner(
          Future.value(
            const SendBroadcastOutcome(
              phase: SendBroadcastPhase.failed,
              proposalConsumed: false,
              canRetryBroadcast: true,
              error:
                  'Wait for wallet sync, then retry this signed transaction.',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // Kept for a retry while the receipt stays open.
    expect(find.text('Retry'), findsOneWidget);
    expect(rustApi.discardCalls, isEmpty);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(rustApi.discardCalls, [(BigInt.one, 'flow-1')]);
  });

  testWidgets('a payment that used the whole balance says when the account '
      'can send again', (tester) async {
    final changeWaiting = SpendableWait(
      availableNow: BigInt.zero,
      changeWaiting: BigInt.from(120000000),
      receivedWaiting: BigInt.zero,
      changeWait: const AvailableIn.minutes(1, 2),
    );
    await tester.pumpWidget(
      _app(
        spendableWait: changeWaiting,
        broadcastRunner: _runner(
          Future.value(
            const SendBroadcastOutcome(
              phase: SendBroadcastPhase.succeeded,
              proposalConsumed: true,
              txid: 'txid-1',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Sent!'), findsOneWidget);
    expect(
      find.text(
        'It will confirm on-chain shortly. You can send again in 1–2 min.',
      ),
      findsOneWidget,
    );
  });

  // Change arriving in two parts: [firstValue] in 1–2 min, the rest later.
  Future<void> pumpSentWithStaggeredChange(
    WidgetTester tester,
    BigInt firstValue,
  ) async {
    final rest = BigInt.from(120000000);
    await tester.pumpWidget(
      _app(
        spendableWait: SpendableWait(
          availableNow: BigInt.zero,
          changeWaiting: firstValue + rest,
          receivedWaiting: BigInt.zero,
          changeWait: const AvailableIn.minutes(2, 4),
          arrivals: [
            (wait: const AvailableIn.minutes(2, 4), value: rest),
            (wait: const AvailableIn.minutes(1, 2), value: firstValue),
          ],
        ),
        broadcastRunner: _runner(
          Future.value(
            const SendBroadcastOutcome(
              phase: SendBroadcastPhase.succeeded,
              proposalConsumed: true,
              txid: 'txid-1',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('send-again timing is the first waiting funds to arrive', (
    tester,
  ) async {
    await pumpSentWithStaggeredChange(tester, BigInt.from(50000000));
    expect(find.textContaining('send again in 1–2 min'), findsOneWidget);
  });

  testWidgets('earlier funds too small to pay a fee do not count', (
    tester,
  ) async {
    await pumpSentWithStaggeredChange(tester, BigInt.from(8000));
    expect(find.textContaining('send again in 2–4 min'), findsOneWidget);
  });

  testWidgets('sending phase shows the spinner state with no exit button', (
    tester,
  ) async {
    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    expect(find.byKey(const ValueKey('mobile_send_status_sending')), findsOne);
    expect(_sendStatusTerminal(tester), isFalse);
    expect(find.text('Sending...'), findsOneWidget);
    expect(
      find.text('Submitting your transaction to the network...'),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_send_status_icon_loader')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_send_status_button')),
      findsNothing,
    );
    expect(_statusRouteCanPop(tester), isFalse);
  });

  testWidgets('Ledger vault stays in the signing sheet until broadcast', (
    tester,
  ) async {
    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(
      _app(ledgerReview: true, broadcastRunner: _runner(broadcast.future)),
    );
    await tester.pump();
    final progress = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    ).read(ledgerBonsaiPaymentProgressProvider.notifier);
    LedgerProcedure procedure() =>
        tester.widget<LedgerProcedure>(find.byType(LedgerProcedure));
    expect(procedure().currentStep, 0);
    expect(procedure().steps.map((step) => step.label), [
      testL10n.ledgerSigningStepPrepare,
      testL10n.ledgerSigningStepReview,
      testL10n.ledgerSigningStepFinish,
    ]);
    final surface = tester.state(find.byType(LedgerProcedure));
    for (final step in [
      LedgerBonsaiPaymentStep.awaitingApproval,
      LedgerBonsaiPaymentStep.signing,
      LedgerBonsaiPaymentStep.broadcasting,
    ]) {
      progress.report(
        _args.sendFlowId,
        LedgerBonsaiPaymentEvent(step: step, coin: 1, coins: 6),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final sending = step == LedgerBonsaiPaymentStep.broadcasting;
      expect(
        find.text(testL10n.sendStatusMobileSubmitting),
        sending ? findsOneWidget : findsNothing,
      );
      final signing = step == LedgerBonsaiPaymentStep.signing;
      expect(
        find.text(testL10n.sendStatusLedgerSigningDetail),
        signing ? findsOneWidget : findsNothing,
      );
      expect(
        find.text('About 66 seconds left'),
        signing ? findsOneWidget : findsNothing,
      );
      if (sending) {
        expect(find.byType(LedgerProcedure), findsNothing);
      } else {
        expect(tester.state(find.byType(LedgerProcedure)), same(surface));
        expect(
          procedure().currentStep,
          step == LedgerBonsaiPaymentStep.signing ? 2 : 1,
        );
      }
    }
  });

  testWidgets(
    'Ledger PQ status follows only the active payment on a small phone',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.resetPhysicalSize);
      final broadcast = Completer<SendBroadcastOutcome>();
      await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
      await tester.pump();
      final progress = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
        listen: false,
      ).read(ledgerBonsaiPaymentProgressProvider.notifier);
      const approval = LedgerBonsaiPaymentEvent(
        step: LedgerBonsaiPaymentStep.awaitingApproval,
        coin: 0,
        coins: 0,
      );
      progress.report('other', approval);
      await tester.pump();
      expect(find.text(testL10n.sendStatusLedgerReviewAndHold), findsNothing);
      progress.preparing(_args.sendFlowId);
      await tester.pump();
      expect(find.text(testL10n.ledgerSigningTitlePreparing), findsOneWidget);
      expect(
        find.text('Submitting your transaction to the network...'),
        findsNothing,
      );
      progress.report(_args.sendFlowId, approval);
      await tester.pump();
      expect(find.text(testL10n.sendStatusLedgerReviewAndHold), findsOneWidget);
      progress.report(
        _args.sendFlowId,
        const LedgerBonsaiPaymentEvent(
          step: LedgerBonsaiPaymentStep.signing,
          coin: 1,
          coins: 2,
        ),
      );
      await tester.pump();
      expect(find.text(testL10n.sendStatusLedgerKeepConnected), findsOneWidget);
      expect(find.text(testL10n.sendStatusLedgerReviewAndHold), findsNothing);
      expect(_sendStatusTerminal(tester), isFalse);
      expect(_statusRouteCanPop(tester), isFalse);
    },
  );

  testWidgets('passes the durable Ledger operation to broadcast', (
    tester,
  ) async {
    LedgerBroadcastArgs? capturedLedger;
    await tester.pumpWidget(
      _ledgerApp(
        broadcastRunner:
            ({
              required ref,
              required l10n,
              required args,
              keystone,
              ledger,
              required confirmSaplingParamsDownload,
              shouldAbort,
            }) async {
              capturedLedger = ledger;
              return const SendBroadcastOutcome(
                phase: SendBroadcastPhase.succeeded,
                proposalConsumed: true,
              );
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(capturedLedger?.operationId, 'send:account-1:flow-1');
    expect(find.text('Sent!'), findsOneWidget);
  });

  for (final moveIn in [true, false]) {
    final vaultArgs = SendReviewArgs(
      proposalId: BigInt.one,
      sendFlowId: 'vault-flow',
      proposalAccountUuid: 'account-1',
      address: _address,
      addressType: moveIn ? 'quantum_safe' : 'unified',
      amountZatoshi: BigInt.one,
      feeZatoshi: BigInt.one,
      needsSaplingParams: false,
      flowKind: moveIn
          ? SendFlowKind.quantumSafeMoveIn
          : SendFlowKind.quantumSafeMoveOut,
    );
    final signed = KeystoneBroadcastArgs(
      reviewArgs: vaultArgs,
      quantumSafe: true,
      pcztWithProofs: const [],
      pcztWithSignatures: const [
        [1],
      ],
    );
    testWidgets('Keystone vault failure (deposit=$moveIn)', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      final failure = Completer<SendBroadcastOutcome>();
      await tester.pumpWidget(
        _app(
          args: vaultArgs,
          keystone: signed,
          broadcastRunner: _runner(failure.future),
        ),
      );
      await tester.pump();
      final loadingCenter = tester.getCenter(
        find.byKey(const ValueKey('mobile_send_status_icon_loader')),
      );
      failure.complete(
        const SendBroadcastOutcome(
          phase: SendBroadcastPhase.failed,
          proposalConsumed: true,
          error: 'Broadcast failed',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(moveIn ? 'Deposit failed' : 'Withdrawal failed'),
        findsOneWidget,
      );
      expect(
        tester.getCenter(
          find.byKey(const ValueKey('mobile_send_status_icon_failed')),
        ),
        loadingCenter,
      );
      expect(find.text('Back'), findsOneWidget);
      expect(_statusRouteCanPop(tester), isFalse);
      expect(find.text('Go to activity'), findsNothing);
    });
    testWidgets('vault success presents its own receipt (deposit=$moveIn)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      final outcome = Completer<SendBroadcastOutcome>();
      await tester.pumpWidget(
        _app(
          args: vaultArgs,
          keystone: signed,
          broadcastRunner: _runner(outcome.future),
        ),
      );
      await tester.pump();
      expect(find.text('Go to activity'), findsNothing);
      final loadingCenter = tester.getCenter(
        find.byKey(const ValueKey('mobile_send_status_icon_loader')),
      );
      outcome.complete(
        const SendBroadcastOutcome(
          phase: SendBroadcastPhase.succeeded,
          proposalConsumed: true,
          txid: 'txid-1',
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          moveIn
              ? 'Deposited to\npost-quantum vault'
              : 'Withdrawn from\npost-quantum vault',
        ),
        findsOneWidget,
      );
      expect(
        tester.getCenter(
          find.byKey(const ValueKey('mobile_send_status_icon_success')),
        ),
        loadingCenter,
      );
      expect(find.text('Go to activity'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(_statusRouteCanPop(tester), isFalse);
    });
  }

  testWidgets('broadcast success shows the complete state with custom haptic', (
    tester,
  ) async {
    final platformHaptics = <Object?>[];
    final nativeHaptics = <String>[];
    const hapticsChannel = MethodChannel('com.zcash.wallet/haptics');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      hapticsChannel,
      (call) async {
        nativeHaptics.add(call.method);
        return true;
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          platformHaptics.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        hapticsChannel,
        null,
      );
    });

    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.succeeded,
        proposalConsumed: true,
        txid: 'txid-1',
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_send_status_succeeded')),
      findsOne,
    );
    expect(find.text('Sent!'), findsOneWidget);
    expect(
      find.text('It will confirm on-chain shortly. Track it in Activity.'),
      findsOneWidget,
    );
    expect(find.text('Done'), findsOneWidget);
    expect(_statusRouteCanPop(tester), isTrue);
    expect(_sendStatusTerminal(tester), isTrue);
    expect(nativeHaptics, ['sendSuccess']);
    expect(platformHaptics, isEmpty);

    // Ripple + icon crossfade are finite; the succeeded state settles.
    await tester.pumpAndSettle();
    expect(platformHaptics, isEmpty);
    expect(
      find.byKey(const ValueKey('mobile_send_status_icon_success')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mobile_send_status_success_ripple')),
      findsNothing,
    );
  });

  testWidgets('pending broadcast keeps the spinner and shows the retry copy', (
    tester,
  ) async {
    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.pendingBroadcast,
        proposalConsumed: true,
        txid: 'txid-1',
        statusMessage: 'It will retry automatically.',
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('mobile_send_status_pendingBroadcast')),
      findsOne,
    );
    expect(find.text('Queued to send'), findsOneWidget);
    expect(find.text('It will retry automatically.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_send_status_icon_loader')),
      findsOneWidget,
    );
    expect(find.text('Done'), findsOneWidget);
    expect(_statusRouteCanPop(tester), isTrue);
    // A pending broadcast still renders as in progress, so it is not terminal.
    expect(_sendStatusTerminal(tester), isFalse);
  });

  for (final (signer, mined) in [
    for (final signer in ['Ledger', 'Keystone'])
      for (final mined in [false, true]) (signer, mined),
  ]) {
    testWidgets(
      'a queued $signer payment recovers on ${mined ? "mining" : "mempool observation"}',
      (tester) async {
        await tester.pumpWidget(
          _app(
            broadcastRunner: _runner(
              Future.value(
                const SendBroadcastOutcome(
                  phase: SendBroadcastPhase.pendingBroadcast,
                  proposalConsumed: true,
                  txid: _queuedTxid,
                  paymentTxid: _queuedTxid,
                  activityTxid: _queuedTxid,
                ),
              ),
            ),
            ledger: signer == 'Ledger'
                ? LedgerBroadcastArgs(
                    reviewArgs: _args,
                    operationId: 'send:account-1:flow-1',
                  )
                : null,
            keystone: signer == 'Keystone'
                ? KeystoneBroadcastArgs(
                    reviewArgs: _args,
                    pcztWithProofs: const [
                      [3, 3, 3],
                    ],
                    pcztWithSignatures: const [
                      [9, 9],
                    ],
                    quantumSafe: true,
                  )
                : null,
          ),
        );
        await tester.pump();
        await tester.pump();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(MaterialApp)),
          listen: false,
        );
        final sync = container.read(syncProvider.notifier) as FakeSyncNotifier;
        final evidence = container.read(
          pendingActivityEvidenceProvider.notifier,
        );
        evidence.observe(accountUuid: 'another-account', txids: [_queuedTxid]);
        evidence.observe(accountUuid: 'account-1', txids: [_otherTxid]);
        sync.setSyncState(_syncWithPayment(BigInt.zero));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('mobile_send_status_pendingBroadcast')),
          findsOne,
        );
        expect(_sendStatusTerminal(tester), isFalse);
        if (mined) {
          sync.setSyncState(_syncWithPayment(BigInt.from(42)));
        } else {
          final reversed = [
            for (var i = 62; i >= 0; i -= 2) _queuedTxid.substring(i, i + 2),
          ].join();
          evidence.observe(accountUuid: 'account-1', txids: [reversed]);
        }
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('mobile_send_status_succeeded')),
          findsOne,
        );
        expect(_sendStatusTerminal(tester), isTrue);
      },
    );
  }

  for (final (vault, optIn, known, mined) in [
    for (final optIn in [false, true]) ...[
      (true, optIn, true, false),
      (true, optIn, true, true),
      (true, optIn, false, true),
      (false, optIn, true, false),
      (false, optIn, true, true),
    ],
  ]) {
    final target = !optIn
        ? 'TEX'
        : vault
        ? 'Withdraw and send'
        : 'Unshield and send';
    testWidgets('a queued $target payment waits for its second transaction '
        '(vault=$vault, known=$known, mined=$mined)', (tester) async {
      const texAddress = 'tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte';
      final args = SendReviewArgs(
        proposalId: _args.proposalId,
        sendFlowId: _args.sendFlowId,
        proposalAccountUuid: _args.proposalAccountUuid,
        address: optIn ? 't1VmmGiyjVNeCjxDZzg7vZmd99WyzVby9yC' : texAddress,
        addressType: optIn ? 'transparent' : 'tex',
        requiresTransparentInputs: optIn,
        texAddress: optIn ? texAddress : null,
        fundingPool: vault ? 'quantum_safe_only' : 'shielded_only',
        amountZatoshi: _args.amountZatoshi,
        feeZatoshi: _args.feeZatoshi,
        needsSaplingParams: false,
      );
      expect(args.vaultTex, vault);
      expect(args.usesTexFlow, !vault);
      await tester.pumpWidget(
        _app(
          args: args,
          broadcastRunner: _runner(
            Future.value(
              SendBroadcastOutcome(
                phase: SendBroadcastPhase.pendingBroadcast,
                proposalConsumed: true,
                txid: _queuedTxid,
                paymentTxid: known ? _otherTxid : null,
                activityTxid: vault ? _queuedTxid : _otherTxid,
                statusMessage: 'Some transactions were broadcast.',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
        listen: false,
      );
      final sync = container.read(syncProvider.notifier) as FakeSyncNotifier;
      final evidence = container.read(pendingActivityEvidenceProvider.notifier);

      evidence.observe(accountUuid: 'account-1', txids: [_queuedTxid]);
      if (!vault) {
        // Its mined first transaction pays only the wallet's own address.
        sync.setSyncState(_syncWithPayment(BigInt.from(41)));
      }
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('mobile_send_status_pendingBroadcast')),
        findsOne,
      );
      expect(find.text('Some transactions were broadcast.'), findsOneWidget);
      expect(_sendStatusTerminal(tester), isFalse);

      // Activity lists a Vault payment under its first transaction, with the
      // mined height of the second.
      if (mined) {
        sync.setSyncState(
          _syncWithPayment(
            BigInt.from(42),
            txid: vault ? _queuedTxid : _otherTxid,
          ),
        );
      } else {
        evidence.observe(accountUuid: 'account-1', txids: [_otherTxid]);
      }
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey('mobile_send_status_succeeded')),
        findsOne,
      );
      expect(_sendStatusTerminal(tester), isTrue);
    });
  }

  testWidgets('pending broadcast falls back to the generic retry copy', (
    tester,
  ) async {
    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.pendingBroadcast,
        proposalConsumed: true,
        txid: 'txid-1',
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Queued to send'), findsOneWidget);
    final subtitleFinder = find.textContaining(
      'will be submitted automatically',
    );
    expect(subtitleFinder, findsOneWidget);
    expect(tester.getSize(subtitleFinder).width, greaterThan(300));
  });

  testWidgets('a failure from the upgrade hold shows the hold copy', (
    tester,
  ) async {
    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    broadcast.complete(
      SendBroadcastOutcome(
        phase: SendBroadcastPhase.failed,
        proposalConsumed: true,
        error: networkUpgradeHoldText(testL10n),
        errorHold: NetworkUpgradeHold.hold,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Send failed'), findsOneWidget);
    expect(find.text(networkUpgradeHoldText(testL10n)), findsOneWidget);
    expect(find.text('Return home'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('broadcast failure shows the failed state with custom haptic', (
    tester,
  ) async {
    final platformHaptics = <Object?>[];
    final nativeHaptics = <String>[];
    const hapticsChannel = MethodChannel('com.zcash.wallet/haptics');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      hapticsChannel,
      (call) async {
        nativeHaptics.add(call.method);
        return true;
      },
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          platformHaptics.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        hapticsChannel,
        null,
      );
    });

    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    expect(_statusRouteCanPop(tester), isFalse);

    broadcast.complete(
      SendBroadcastOutcome(
        phase: SendBroadcastPhase.failed,
        proposalConsumed: true,
        error: 'failed',
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('mobile_send_status_failed')), findsOne);
    expect(find.text('Send failed'), findsOneWidget);
    expect(
      find.text("Nothing was sent, your funds haven't moved. Try again."),
      findsOneWidget,
    );
    expect(find.text('Return home'), findsOneWidget);
    expect(_statusRouteCanPop(tester), isTrue);
    expect(_sendStatusTerminal(tester), isTrue);
    expect(nativeHaptics, ['sendFailure']);
    expect(platformHaptics, isEmpty);

    // Shake + icon crossfade are finite; the failed state settles.
    await tester.pumpAndSettle();
    expect(platformHaptics, isEmpty);
    expect(
      find.byKey(const ValueKey('mobile_send_status_icon_failed')),
      findsOneWidget,
    );
  });

  testWidgets(
    'failed outcome releases an unconsumed proposal before going terminal',
    (tester) async {
      // The software send's missing-mnemonic branch: the broadcast fails and
      // Rust still owns the proposal. It is `!Platform.isMacOS`-only in
      // `runSendBroadcast`, so the outcome is injected rather than provoked.
      final discardGate = Completer<void>();
      rustApi.discardGate = discardGate;

      final broadcast = Completer<SendBroadcastOutcome>();
      await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
      await tester.pump();

      broadcast.complete(
        const SendBroadcastOutcome(
          phase: SendBroadcastPhase.failed,
          proposalConsumed: false,
          error: 'Mnemonic not found for the proposal account.',
        ),
      );
      await tester.pump();
      await tester.pump();

      // The receipt already reads as failed, but the proposal — and with it
      // the input lock a parked `zcash:` request would propose against — is
      // still held, so the drain must not be told the send is safe to leave.
      expect(find.text('Send failed'), findsOneWidget);
      expect(rustApi.discardCalls, [(BigInt.one, 'flow-1')]);
      expect(_sendStatusTerminal(tester), isFalse);

      discardGate.complete();
      await tester.pump();
      await tester.pump();

      expect(_sendStatusTerminal(tester), isTrue);

      // Leaving the receipt must not release the proposal a second time.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(rustApi.discardCalls, hasLength(1));
    },
  );

  testWidgets('leaving a failed receipt mid-release delays the drain until the '
      'proposal is free', (tester) async {
    final discardGate = Completer<void>();
    rustApi.discardGate = discardGate;

    // The test owns the container so the flag outlives the receipt; a
    // `ProviderScope` widget would dispose it together with the screen.
    final container = ProviderContainer(
      overrides: [syncProvider.overrideWith(FakeSyncNotifier.new)],
    );
    addTearDown(container.dispose);
    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: MobileSendStatusScreen(
              args: _args,
              broadcastRunner: _runner(broadcast.future),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.failed,
        proposalConsumed: false,
        error: 'Mnemonic not found for the proposal account.',
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Send failed'), findsOneWidget);
    expect(container.read(sendStatusTerminalProvider), isFalse);

    final published = <bool>[];
    container.listen<bool>(
      sendStatusTerminalProvider,
      (_, next) => published.add(next),
    );

    // Back is allowed on a failed receipt; the user leaves while Rust is
    // still releasing the proposal.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: SizedBox.shrink(),
        ),
      ),
    );
    await tester.pump();
    expect(
      published,
      isEmpty,
      reason:
          'publishing terminal here would drain a parked request against '
          'inputs the dead send still locks',
    );

    discardGate.complete();
    await tester.pump();
    await tester.pump();

    expect(published, [true, false]);
    expect(rustApi.discardCalls, hasLength(1));
  });

  testWidgets('a release Rust never confirms keeps the failed receipt '
      'non-terminal', (tester) async {
    rustApi.discardFailuresRemaining = 3;

    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();
    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.failed,
        proposalConsumed: false,
        error: 'Mnemonic not found for the proposal account.',
      ),
    );
    await tester.pump();
    // The retries back off 100 ms, then 200 ms.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.text('Send failed'), findsOneWidget);
    expect(rustApi.discardCalls, hasLength(3));
    expect(_sendStatusTerminal(tester), isFalse);

    // Leaving arms the grace retry; let it fire so no timer outlives the tree.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
  });

  testWidgets('leaving mid-broadcast keeps terminal closed until the runner '
      'finishes', (tester) async {
    final container = ProviderContainer(
      overrides: [syncProvider.overrideWith(FakeSyncNotifier.new)],
    );
    addTearDown(container.dispose);
    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.light,
            child: MobileSendStatusScreen(
              args: _args,
              broadcastRunner: _runner(broadcast.future),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final published = <bool>[];
    container.listen<bool>(
      sendStatusTerminalProvider,
      (_, next) => published.add(next),
    );

    // A sidebar or deep-link `go` can unmount the receipt while `sending`.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: SizedBox.shrink(),
        ),
      ),
    );
    await tester.pump();
    expect(published, isEmpty);

    // The runner aborts at its next checkpoint and releases the proposal.
    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.aborted,
        proposalConsumed: true,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(published, [true, false]);
  });

  testWidgets('send success falls back to Flutter haptics on Android', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });
    final platformHaptics = <Object?>[];
    const hapticsChannel = MethodChannel('com.zcash.wallet/haptics');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      hapticsChannel,
      (_) async => false,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          platformHaptics.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        hapticsChannel,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.succeeded,
        proposalConsumed: true,
        txid: 'txid-1',
      ),
    );
    await tester.pumpAndSettle();

    expect(
      platformHaptics,
      containsAllInOrder([
        'HapticFeedbackType.mediumImpact',
        'HapticFeedbackType.lightImpact',
        'HapticFeedbackType.selectionClick',
      ]),
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('send failure falls back to Flutter haptics on Android', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });
    final platformHaptics = <Object?>[];
    const hapticsChannel = MethodChannel('com.zcash.wallet/haptics');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      hapticsChannel,
      (_) async => false,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          platformHaptics.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        hapticsChannel,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    final broadcast = Completer<SendBroadcastOutcome>();
    await tester.pumpWidget(_app(broadcastRunner: _runner(broadcast.future)));
    await tester.pump();

    broadcast.complete(
      SendBroadcastOutcome(
        phase: SendBroadcastPhase.failed,
        proposalConsumed: true,
        error: 'failed',
      ),
    );
    await tester.pumpAndSettle();

    expect(platformHaptics, contains('HapticFeedbackType.lightImpact'));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Done pops the status route back to home', (tester) async {
    final broadcast = Completer<SendBroadcastOutcome>();
    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(
          path: '/home',
          builder: (context, state) => const Text('home-screen'),
        ),
        GoRoute(
          path: '/send/status',
          builder: (context, state) => MobileSendStatusScreen(
            args: _args,
            broadcastRunner: _runner(broadcast.future),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [syncProvider.overrideWith(FakeSyncNotifier.new)],
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (context, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Mirror production: `/send/status` is pushed on top of `/home`.
    unawaited(router.push<void>('/send/status'));
    await tester.pump();
    await tester.pump();

    broadcast.complete(
      const SendBroadcastOutcome(
        phase: SendBroadcastPhase.succeeded,
        proposalConsumed: true,
        txid: 'txid-1',
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.text('home-screen'), findsOneWidget);
  });
}

class _Payment implements VaultPayment {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
