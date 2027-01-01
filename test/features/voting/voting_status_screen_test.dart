import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_progress.dart';
import 'dart:async';
import 'package:zcash_wallet/src/services/voting/voting_participation_client.dart';
import 'package:zcash_wallet/src/services/voting/voting_file_cache.dart';
import 'package:zcash_wallet/src/core/navigation/vizor_deep_link.dart';
import 'package:zcash_wallet/src/features/voting/voting_request_flow.dart';
import 'package:zcash_wallet/src/features/voting/voting_request_link.dart';
import 'dart:convert';
import 'dart:typed_data';

import 'package:zcash_wallet/src/providers/voting/voting_participation_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_home_cache_provider.dart';
import '../../fakes/fake_voting_participation_client.dart';
import '../../fakes/memory_voting_home_cache_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    as frb;
import 'package:zcash_wallet/src/services/voting/voting_rust_exception.dart';
import 'package:zcash_wallet/src/core/security/software_wallet_secret.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/navigation/external_action_guard_provider.dart';
import 'package:zcash_wallet/src/core/navigation/route_owned_redirect.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/voting/voting_message.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_proposal_detail_screen.dart';
import 'package:zcash_wallet/src/features/voting/voting_response_status.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_signing_service.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_polls_screen.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_review_screen.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_request_modal.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_results_screen.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_status_screen.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_submission_confirmation_screen.dart';
import 'package:zcash_wallet/src/features/voting/screens/mobile/mobile_voting_screens.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/features/voting/voting_recovery_api.dart';
import 'package:zcash_wallet/src/features/voting/voting_recovery_service.dart';
import 'package:zcash_wallet/src/features/voting/voting_routes.dart';
import 'package:zcash_wallet/src/features/voting/widgets/voting_metadata_widgets.dart';
import 'package:zcash_wallet/src/features/voting/widgets/voting_pane_scroll_area.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_config_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_config_source_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_rounds_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_session_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_service_providers.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_guard_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_job_provider.dart';
import 'package:zcash_wallet/src/features/voting/voting_resume_plan.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/providers/voting/voting_share_tracking_registry_provider.dart';
import 'package:zcash_wallet/src/rust/api/keystone.dart' as rust_keystone;
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import 'fake_rust_api_shapes.dart' as rust_api;
import 'package:zcash_wallet/src/rust/api/voting_session.dart' as rust_session;
import 'package:zcash_wallet/src/rust/frb_generated.dart';
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/config.dart'
    as rust_config;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/delegate.dart'
    as rust_delegate;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/share_policy.dart'
    as rust_share_policy;
import 'package:zcash_wallet/src/rust/third_party/zcash_voting/wire.dart'
    as rust_frb_types;
import 'fake_rust_wire_shapes.dart' as rust_wire;
import 'package:zcash_wallet/src/rust/wallet/keystone.dart'
    as rust_keystone_wallet;
import 'package:zcash_wallet/src/services/voting/voting_config_loader.dart';
import 'package:zcash_wallet/src/services/voting/voting_http.dart';
import 'package:zcash_wallet/src/services/voting/pir_snapshot_resolver.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';

import 'fake_voting_round_session.dart';
import 'round_plan_test_utils.dart';
import 'voting_retry_recovery_test_utils.dart';
import '../../support/test_l10n.dart';
import '../../services/voting/fake_voting_http.dart';
import 'fake_round_recovery_state.dart';

void main() {
  for (final review in [false, true]) {
    for (final error in [false, true]) {
      for (final interruptAccount in [false, true]) {
        testWidgets(
          'retained async data cannot validate redirect (review=$review, error=$error, account=$interruptAccount)',
          (tester) async {
            final snapshot = VotingSessionState(
              roundId: _roundId,
              accountUuid: 'account-1',
              round: VotingRoundDetails(
                roundId: _roundId,
                title: 'Closed round',
                status: 'pending',
                snapshotHeight: 0,
                eaPk: Uint8List(32),
                ncRoot: Uint8List(32),
                nullifierImtRoot: Uint8List(32),
                rawJson: _roundStatusJson(),
              ),
            );
            final notifier = _RetainedRedirectSessionNotifier(snapshot);
            final account = _RetainedRedirectAccountNotifier();
            final container = _statusContainer(
              http: FakeVotingHttpClient(responses: _votingHttpResponses()),
              accountOverride: () => account,
              overrides: [
                votingSessionProvider(_roundId).overrideWith(() => notifier),
              ],
            );
            addTearDown(container.dispose);
            var interrupted = false;
            final app = _proposalHarness(
              initialLocation: review ? '/voting/poll/$_roundId/review' : null,
            );
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: Consumer(
                  builder: (_, ref, _) {
                    final value = ref.watch(votingSessionProvider(_roundId));
                    if (value.hasValue && !value.isLoading && !interrupted) {
                      interrupted = true;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (interruptAccount) {
                          account.interrupt(error: error);
                        } else {
                          notifier.interrupt(error: error);
                        }
                      });
                    }
                    return app;
                  },
                ),
              ),
            );
            for (var i = 0; i < 5; i++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
            expect(
              container.read(votingSessionProvider(_roundId)).value,
              same(snapshot),
            );
            expect(find.text('results route'), findsNothing);
            if (interruptAccount) {
              account.resume();
            } else {
              notifier.resume();
            }
            await tester.pumpAndSettle();
            expect(find.text('results route'), findsOneWidget);
          },
        );
      }
    }
  }

  for (final review in [false, true]) {
    testWidgets(
      'result redirect resumes after a covering dialog (review=$review)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1152, 768);
        addTearDown(tester.view.reset);
        final reply = Completer<VotingHttpResponse>();
        final http = FakeVotingHttpClient(
          responses: _votingHttpResponses()
            ..['/shielded-vote/v1/round/$_roundId'] = reply.future,
        );
        final container = _statusContainer(
          http: http,
          accountOverride: _MnemonicAccountNotifier.new,
          recoveryApi: _MutableVotingRecoveryApi(),
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _proposalHarness(
              initialLocation: review ? '/voting/poll/$_roundId/review' : null,
            ),
          ),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final view = review
            ? find.byType(VotingReviewView)
            : find.byType(VotingProposalDetailView);
        final context = tester.element(view);
        final router = GoRouter.of(context);
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(content: Text('Covering dialog')),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final round = _roundStatusJson()..['status'] = 'pending';
        reply.complete(jsonResponse({'round': round}));
        for (var i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(
          container.read(votingSessionProvider(_roundId)).value!.round!.status,
          'pending',
        );
        expect(find.text('Covering dialog'), findsOneWidget);
        expect(find.text('results route'), findsNothing);
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.text('results route'),
          findsNothing,
          reason: 'The outgoing dialog barrier must finish before navigation',
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('results route'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'Ledger voting stages ignore another account and defer approval guidance',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(ledgerSigningProgressProvider.notifier)
          .begin('another-account')('reviewing');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: AppTheme(
              data: AppThemeData.light,
              child: const Scaffold(
                body: LedgerVotingSigningPanel(
                  accountUuid: 'voting-account',
                  displayMemo: 'Delegation memo',
                  bundleIndex: 0,
                  bundleCount: 1,
                  onCancel: null,
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Preparing voting delegation'), findsOneWidget);
      expect(find.text('Check your Ledger'), findsNothing);
      expect(find.text('Approve voting delegation'), findsNothing);
      final progress = container
          .read(ledgerSigningProgressProvider.notifier)
          .begin('voting-account');
      progress('sending');
      await tester.pump();
      expect(find.text('Processing with Ledger'), findsOneWidget);
      progress('reviewing');
      await tester.pump();
      expect(find.text('Check your Ledger'), findsOneWidget);
      progress('finishing');
      await tester.pump();
      expect(find.text('Finishing voting delegation'), findsOneWidget);
    },
  );

  setUpAll(() {
    RustLib.initMock(api: _RustApiFake());
  });

  tearDownAll(RustLib.dispose);

  test(
    'voting request switches only on Continue and preserves a conflicting draft until approval',
    () async {
      final accounts = _RequestAccounts();
      final persistence = _MemoryVotingDraftPersistence();
      const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-2');
      await persistence.save(key, const VotingDraftState(choices: {1: 1}));
      final recovery = _MutableVotingRecoveryApi();
      final container = _statusContainer(
        accountOverride: () => accounts,
        activeAccountUuid: () async => accounts.active,
        rust: _VotingStatusRustApi(recovery),
        recoveryApi: recovery,
        draftPersistence: persistence,
        overrides: [
          votingParticipationSourceSupportedProvider.overrideWithValue(
            (_, _) => false,
          ),
        ],
      );
      addTearDown(container.dispose);
      final link = _requestLink();
      final flow = VotingRequestFlow(container, link);
      addTearDown(flow.dispose);
      await flow.run();
      expect(flow.step, RequestStep.choose);
      expect(flow.selected?.uuid, 'account-1');
      flow.select(flow.accounts.accounts.last);
      expect(accounts.active, 'account-1');
      await flow.run(choose: false);
      expect(accounts.active, 'account-2');
      expect(flow.step, RequestStep.conflict);
      flow.acceptConflict();
      expect(flow.step, RequestStep.ready);
      expect(flow.ballot?.key, key);
      expect(flow.ballot?.draft.choices, {1: 0});
      expect((await persistence.load(key)).choices, {1: 1});
      expect(
        container.read(votingSubmissionJobProvider(key)).hasVisibleJob,
        isFalse,
      );
      final verify = VotingRequestFlow(container, link, reviewed: flow.ballot);
      addTearDown(verify.dispose);
      await verify.run();
      expect(verify.step, RequestStep.ready);
      verify.cancel();
      expect(accounts.active, 'account-2');
      expect((await persistence.load(key)).choices, {1: 1});
    },
  );

  test(
    'voting request rejects a changed roster before switching accounts',
    () async {
      final accounts = _RequestAccounts();
      final http = FakeVotingHttpClient(responses: _votingHttpResponses());
      final container = _statusContainer(
        accountOverride: () => accounts,
        http: http,
      );
      addTearDown(container.dispose);
      final flow = VotingRequestFlow(container, _requestLink());
      addTearDown(flow.dispose);
      await flow.run();
      expect(flow.step, RequestStep.choose);
      flow.select(flow.accounts.accounts.last);
      http.responses['/shielded-vote/v1/round/$_roundId'] = {
        'round': {
          ..._roundStatusJson(),
          'proposals': [
            _proposalJson(1, 'First proposal', ['No', 'Yes']),
          ],
        },
      };
      await flow.run(choose: false);
      expect(flow.step, RequestStep.changed);
      expect(accounts.active, 'account-1');
      expect(flow.ballot, isNull);
    },
  );

  test(
    'voting request cannot reuse a cached participation success after RPC failure',
    () async {
      final recovery = _MutableVotingRecoveryApi();
      final client = FakeVotingParticipationClient()
        ..result = const VotingParticipationResult(
          fingerprint: 'one',
          usedCount: 0,
          noteCount: 1,
          remainingEligible: true,
          localState: false,
        );
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        rust: _VotingStatusRustApi(recovery),
        recoveryApi: recovery,
        participationClient: client,
        overrides: [
          votingFileCacheProvider.overrideWithValue(_RequestCache()),
          votingParticipationSourceSupportedProvider.overrideWithValue(
            (_, _) => true,
          ),
        ],
      );
      addTearDown(container.dispose);
      final flow = VotingRequestFlow(container, _requestLink());
      addTearDown(flow.dispose);
      await flow.run();
      expect(client.calls, 1);
      expect(flow.step, RequestStep.ready);
      client.result = null;
      final verify = VotingRequestFlow(
        container,
        _requestLink(),
        reviewed: flow.ballot,
      );
      addTearDown(verify.dispose);
      await verify.run();
      expect(client.calls, 2);
      expect(verify.step, RequestStep.failed);
      expect(verify.ballot, isNull);
    },
  );

  test('cancelling a voting request releases the wallet sync wait', () async {
    final recovery = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      rust: _VotingStatusRustApi(recovery),
      recoveryApi: recovery,
      syncChecker: _BehindWallet(),
    );
    addTearDown(container.dispose);
    final flow = VotingRequestFlow(container, _requestLink());
    addTearDown(flow.dispose);
    flow.addListener(() {
      if (flow.step == RequestStep.sync) flow.cancel();
    });
    await flow.run();
    expect(flow.step, RequestStep.cancelled);
    expect(flow.ballot, isNull);
    expect(
      container.read(votingSessionProvider(_roundId)).requireValue.phase,
      isNot(VotingSessionPhase.waitingForWalletSync),
    );
    expect(
      container.read(votingSubmissionJobProvider(_draftKey)).hasVisibleJob,
      isFalse,
    );
  });

  testWidgets(
    'voting request Review identifies the poll and only submits the confirmed selection',
    (tester) async {
      final recovery = _MutableVotingRecoveryApi();
      final rust = _VotingStatusRustApi(recovery);
      final container = _statusContainer(
        participationClient: FakeVotingParticipationClient()
          ..result = const VotingParticipationResult(
            fingerprint: 'one',
            usedCount: 0,
            noteCount: 1,
            remainingEligible: true,
            localState: false,
          ),
        overrides: [votingFileCacheProvider.overrideWithValue(_RequestCache())],
        accountOverride: _MnemonicAccountNotifier.new,
        recoveryApi: recovery,
        rust: rust,
        hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        initialLocation: '/voting',
        routes: [
          GoRoute(
            path: '/voting',
            builder: (_, _) => const Scaffold(body: Text('Vote')),
          ),
          GoRoute(
            path: '/voting/poll/:roundId/review',
            builder: (_, state) => Scaffold(
              body: VotingReviewView(
                roundId: _roundId,
                showDesktopToolbar: true,
                request: state.extra! as VerifiedVotingRequest,
              ),
            ),
          ),
          GoRoute(
            path: '/voting/poll/:roundId/status',
            builder: (_, _) => const Scaffold(body: Text('Submitting')),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _mobileProposalApp(router),
        ),
      );
      await tester.pumpAndSettle();
      final pending = openVotingRequest(
        tester.element(find.text('Vote')),
        _requestLink().encode(),
      );
      await _pumpUntilFound(tester, find.byType(VotingProposalCard));
      await pending;
      await tester.pumpAndSettle();
      expect(find.text('Poll'), findsOneWidget);
      expect(find.text('Account 1'), findsOneWidget);
      expect(
        tester
            .widget<VotingProposalCard>(find.byType(VotingProposalCard))
            .selectedChoice,
        0,
      );
      expect(rust.sessionBallotIntents, isEmpty);
      expect(
        container.read(votingSubmissionJobProvider(_draftKey)).hasVisibleJob,
        isFalse,
      );
      expect(container.read(votingDraftProvider(_draftKey)).isEmpty, isTrue);
      await tester.tap(
        find.byKey(const ValueKey('voting_confirm_submit_button')),
      );
      await _pumpUntilCondition(
        tester,
        () => rust.sessionBallotIntents.isNotEmpty,
      );
      expect(rust.sessionBallotIntents.toSet(), {'1:false:0'});
      await _pumpUntilFound(tester, find.text('Submitting'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    },
  );

  testWidgets('authority ring follows the delegation proof, then the chain', (
    tester,
  ) async {
    const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
    final updates = StreamController<VotingSessionState>();
    addTearDown(updates.close);
    final sessionProvider = StreamProvider((ref) => updates.stream);
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSubmissionJobsProvider.overrideWith(
          () => _StaticVotingSubmissionJobsNotifier(
            const VotingSubmissionJobsState(jobKeys: [key]),
          ),
        ),
        votingSubmissionJobProvider(key).overrideWith(
          () => _StaticVotingSubmissionJobNotifier(
            key,
            const VotingSubmissionJobState(
              key: key,
              status: VotingSubmissionJobStatus.running,
              generation: 1,
            ),
          ),
        ),
        votingSubmissionJobSessionProvider(
          key,
        ).overrideWith((ref) => ref.watch(sessionProvider)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(
          initialLocation: votingStatusRoute(
            _roundId,
            accountUuid: 'account-1',
          ),
        ),
      ),
    );
    final plan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: true,
      nextSteps: [
        for (var index = 0; index < 3; index++)
          rust_wire.NextStepView(
            // Bundle 2 already has a submission. It must be counted before
            // its first progress event, even though it needs no signature.
            kind: index == 2
                ? rust_frb_types.NextStepKind.advanceDelegation
                : rust_frb_types.NextStepKind.delegate,
            bundleIndex: index,
            proposalId: 0,
            choice: 0,
            shareIndex: 0,
          ),
      ],
      openProposals: Uint32List.fromList([1]),
      allDecided: false,
    );
    final progress = <int, VotingSessionProgress>{};
    Future<void> check(String? detail, double? value) async {
      updates.add(
        VotingSessionState(
          roundId: _roundId,
          accountUuid: 'account-1',
          phase: VotingSessionPhase.delegating,
          roundPlan: plan,
          delegationProgress: progress,
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      if (detail == null) {
        expect(find.textContaining('bundles proved'), findsNothing);
      } else {
        expect(find.text(detail), findsOneWidget);
      }
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .value,
        value == null ? isNull : closeTo(value, 0.0001),
      );
      expect(find.text('submission confirmed route'), findsNothing);
    }

    // Nothing is proved yet, so there is no count worth showing: `0 of 3`
    // would sit there for the whole first proof and read as a stalled wallet.
    // The ring is what moves during it.
    await check(null, 0);
    // The proof is nearly all of this step's wall clock, so the ring has to
    // move with it. Under the combined envelope the step ends at
    // `proofComplete` and never confirms, so a confirmation-only ring would
    // sit at zero for the whole delegation and then jump.
    progress[0] = const VotingSessionProgress(
      phase: VotingProgressPhase.proofProgress,
      proofProgress: 1,
    );
    progress[1] = const VotingSessionProgress(
      phase: VotingProgressPhase.proofProgress,
      proofProgress: 0.7,
    );
    await check('1 of 3 bundles proved', (0.9 + 0.63) / 3);
    progress[1] = const VotingSessionProgress(
      phase: VotingProgressPhase.waitingForExistingProof,
      proofProgress: 0.7,
    );
    await check(
      'Reusing an in-progress proof — 1 of 3 bundles proved',
      (0.9 + 0.63) / 3,
    );
    for (var index = 0; index < 3; index++) {
      progress[index] = const VotingSessionProgress(
        phase: VotingProgressPhase.payloadReady,
        proofProgress: 1,
      );
    }
    await check(
      'Waiting for submission and confirmation — 3 of 3 bundles proved',
      0.95,
    );
    progress[2] = const VotingSessionProgress(
      phase: VotingProgressPhase.submitted,
    );
    await check(
      'Waiting for submission and confirmation — 3 of 3 bundles proved',
      0.95,
    );
    // A confirmation still outranks a proof: only it fills a bundle's share of
    // the ring.
    progress[2] = const VotingSessionProgress(
      phase: VotingProgressPhase.confirmed,
    );
    await check(
      'Waiting for submission and confirmation — 3 of 3 bundles proved',
      (0.95 + 0.95 + 1) / 3,
    );
    progress[0] = const VotingSessionProgress(
      phase: VotingProgressPhase.confirmed,
    );
    await check(
      'Waiting for submission and confirmation — 3 of 3 bundles proved',
      (0.95 + 1 + 1) / 3,
    );
    progress[1] = const VotingSessionProgress(
      phase: VotingProgressPhase.confirmed,
    );
    await check('Finalizing delegation — 3 of 3 bundles proved', null);
    updates.add(
      VotingSessionState(
        roundId: _roundId,
        accountUuid: 'account-1',
        phase: VotingSessionPhase.castingVotes,
        roundPlan: plan,
        delegationProgress: progress,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('bundles proved'), findsNothing);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
  });

  testWidgets('the ballot row holds its ground when the session falls back', (
    tester,
  ) async {
    // The session legitimately reports a pre-vote phase and a collapsed tally
    // while a vote is in flight: the run-scoped tally has no baseline yet, a
    // sibling bundle still owes a signature, a plan refresh names `delegate`.
    // On testnet that alternated the active step and ran "N of M" up and
    // down. The screen shows the high-water mark instead.
    const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
    final updates = StreamController<VotingSessionState>();
    addTearDown(updates.close);
    final sessionProvider = StreamProvider((ref) => updates.stream);
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSubmissionJobsProvider.overrideWith(
          () => _StaticVotingSubmissionJobsNotifier(
            const VotingSubmissionJobsState(jobKeys: [key]),
          ),
        ),
        votingSubmissionJobProvider(key).overrideWith(
          () => _StaticVotingSubmissionJobNotifier(
            key,
            const VotingSubmissionJobState(
              key: key,
              status: VotingSubmissionJobStatus.running,
              generation: 1,
            ),
          ),
        ),
        votingSubmissionJobSessionProvider(
          key,
        ).overrideWith((ref) => ref.watch(sessionProvider)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(
          initialLocation: votingStatusRoute(
            _roundId,
            accountUuid: 'account-1',
          ),
        ),
      ),
    );

    final plan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: true,
      nextSteps: const [],
      openProposals: Uint32List.fromList([1]),
      allDecided: true,
    );
    // Confirmed on the chain, so shares are going out and the delivered line is
    // the row's copy. A vote merely dispatched is still waiting for its block,
    // and that stage shows no count.
    final voteProgress = <VotingVoteKey, VotingSessionProgress>{
      for (var proposalId = 1; proposalId <= 5; proposalId++)
        VotingVoteKey(
          bundleIndex: 0,
          proposalId: proposalId,
        ): VotingSessionProgress(
          phase: VotingProgressPhase.confirmed,
          bundleIndex: 0,
          proposalId: proposalId,
          proofProgress: 1,
        ),
    };

    Future<void> push(VotingSessionState state) async {
      updates.add(state);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    await push(
      VotingSessionState(
        roundId: _roundId,
        accountUuid: 'account-1',
        phase: VotingSessionPhase.castingVotes,
        roundPlan: plan,
        voteProgress: voteProgress,
        voteSubmissionCompletedCount: 2,
        voteSubmissionTotalCount: 5,
        voteSubmissionProgress: 0.6,
      ),
    );
    expect(find.text('Delivering your responses'), findsOneWidget);

    // The fallback: no phase at the ballot, no tally, no per-vote events.
    await push(
      VotingSessionState(
        roundId: _roundId,
        accountUuid: 'account-1',
        phase: VotingSessionPhase.readyToDelegate,
        roundPlan: plan,
      ),
    );
    // The line is the stage in words, so a stage that fell back to proving or
    // to the chain wait would say so here.
    expect(find.text('Delivering your responses'), findsOneWidget);
    expect(find.text('Casting votes'), findsNothing);
    expect(find.text('Waiting for chain confirmation'), findsNothing);
    expect(find.textContaining('bundles proved'), findsNothing);

    // And it still moves forward from there.
    await push(
      VotingSessionState(
        roundId: _roundId,
        accountUuid: 'account-1',
        phase: VotingSessionPhase.submittingShares,
        roundPlan: plan,
        voteProgress: voteProgress,
        voteSubmissionCompletedCount: 4,
        voteSubmissionTotalCount: 5,
        voteSubmissionProgress: 0.9,
      ),
    );
    expect(find.text('Delivering your responses'), findsOneWidget);
  });

  testWidgets(
    'cancelling Ledger approval drains an in-flight signature write',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final recovery = _MutableVotingRecoveryApi()..state = _recoveryState();
      final storeGate = Completer<void>();
      var storeStarted = false;
      final rust = _VotingStatusRustApi(recovery)
        ..beforeStoreKeystoneSignatures = () async {
          storeStarted = true;
          await storeGate.future;
        };
      final container = _statusContainer(
        accountOverride: _LedgerAccountNotifier.new,
        activeAccountUuid: () async => 'ledger-1',
        accountIsHardware: true,
        hardwareAccountUuids: const {'ledger-1'},
        recoveryApi: recovery,
        rust: rust,
        hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
        overrides: [
          ledgerVotingPcztSignerProvider.overrideWithValue(
            (_, _) async => [
              LedgerVotingSignature(
                pool: 1,
                actionIndex: 0,
                signature: List.filled(64, 1),
              ),
            ],
          ),
          ledgerOperationCancellerProvider.overrideWithValue(() async {}),
        ],
      );
      addTearDown(container.dispose);
      const key = VotingSessionKey(roundId: _roundId, accountUuid: 'ledger-1');
      container.read(votingDraftProvider(key).notifier).setChoice(1, 0);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _statusHarness(),
        ),
      );
      await _pumpUntilCondition(tester, () => storeStarted, attempts: 100);
      final retained = rust.openedSessions.where((s) => s.databaseRetains > 0);
      expect(retained, hasLength(1));
      expect(retained.single.databaseReleases, 0);
      await container
          .read(votingSubmissionJobsProvider.notifier)
          .cancelLedgerSigning(key);
      expect(retained.single.databaseReleases, 1);
      final registry = container.read(votingShareTrackingRegistryProvider);
      var drained = false;
      final draining = registry.quiesceAndDrain(accountUuid: 'ledger-1').then((
        _,
      ) {
        drained = true;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(
        drained,
        isFalse,
        reason: 'Account deletion must wait for the pending Rust write',
      );
      storeGate.complete();
      await _pumpUntilCondition(tester, () => drained, attempts: 100);
      await draining;
      registry.resume(accountUuid: 'ledger-1');
      expect(
        container.read(votingSubmissionJobProvider(key)).status,
        VotingSubmissionJobStatus.error,
      );
    },
  );

  testWidgets('Ledger approval stays visible after partial ballot progress', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const key = VotingSessionKey(roundId: _roundId, accountUuid: 'ledger-1');
    final updates = StreamController<VotingSessionState>();
    addTearDown(updates.close);
    final sessionProvider = StreamProvider((ref) => updates.stream);
    final container = _statusContainer(
      accountOverride: _LedgerAccountNotifier.new,
      activeAccountUuid: () async => 'ledger-1',
      accountIsHardware: true,
      hardwareAccountUuids: const {'ledger-1'},
      overrides: [
        votingSubmissionJobsProvider.overrideWith(
          () => _StaticVotingSubmissionJobsNotifier(
            const VotingSubmissionJobsState(jobKeys: [key]),
          ),
        ),
        votingSubmissionJobProvider(key).overrideWith(
          () => _StaticVotingSubmissionJobNotifier(
            key,
            const VotingSubmissionJobState(
              key: key,
              status: VotingSubmissionJobStatus.waitingForLedger,
              generation: 1,
              ledgerBundleIndex: 1,
              ledgerBundleCount: 2,
              ledgerDisplayMemo: 'Voting bundle',
            ),
          ),
        ),
        votingSubmissionJobSessionProvider(
          key,
        ).overrideWith((ref) => ref.watch(sessionProvider)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(
          initialLocation: votingStatusRoute(_roundId, accountUuid: 'ledger-1'),
        ),
      ),
    );
    final plan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: true,
      nextSteps: const [],
      openProposals: Uint32List.fromList([1]),
      allDecided: true,
    );
    for (final phase in [
      VotingSessionPhase.castingVotes,
      VotingSessionPhase.ledgerSigning,
    ]) {
      updates.add(
        VotingSessionState(
          roundId: _roundId,
          accountUuid: 'ledger-1',
          isHardwareAccount: true,
          hardwareSignerKind: HardwareSignerKind.ledger,
          phase: phase,
          roundPlan: plan,
          voteSubmissionCompletedCount: 1,
          voteSubmissionTotalCount: 2,
          voteSubmissionProgress: 0.5,
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Voting with Ledger'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('ledger_voting_signing_panel')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('ledger_voting_cancel')), findsOneWidget);
    expect(find.text('Signing with Keystone'), findsNothing);
    expect(
      container.read(externalActionGuardProvider).activeHoldCount,
      greaterThan(0),
    );
  });

  testWidgets('status screen requires software account without mnemonic', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi();
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..addAll({
          '/shielded-vote/v1/cast-vote': {
            'tx_hash': 'vote-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/vote-tx': {
            'height': 11,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'cast_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '1,2'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/shares': {'status': 'queued'},
        }),
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('Software account required'));

    expect(find.text('Software account required'), findsOneWidget);
    expect(find.text('submission confirmed route'), findsNothing);
  });

  testWidgets('status screen reports empty draft as retryable error', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(
      tester,
      find.text('Choose at least one vote before submitting.'),
    );

    expect(find.text('Choose at least one vote before submitting.'), findsOne);
    expect(find.text('Retry'), findsOne);
  });

  testWidgets('status screen clears failed submission progress', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(
      tester,
      find.text('Choose at least one vote before submitting.'),
    );

    expect(find.text('Choose at least one vote before submitting.'), findsOne);
    expect(
      find.byKey(const ValueKey('voting_status_clear_submission_error')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('voting_status_clear_submission_error')),
    );
    await tester.pumpAndSettle();

    expect(find.text('voting route'), findsOneWidget);
    expect(
      find.text('Choose at least one vote before submitting.'),
      findsNothing,
    );
  });

  testWidgets('status screen explains ineligible account voting failure', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      rust: _IneligibleVotingRustApi(),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();

    const message =
        'This account is not eligible for this voting round. It had no eligible '
        'shielded funds at snapshot block 3,359,740. Switch to an eligible '
        'account to vote.';
    await _pumpUntilFound(tester, find.text(message));

    expect(find.text(message), findsOneWidget);
    expect(find.text('Voting failed.'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('status screen explains minimum voting eligibility failure', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      rust: _MinimumVotingEligibilityRustApi(),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();

    const message =
        'Voting requires at least one eligible shielded note bundle with '
        '0.125 ZEC '
        'at snapshot block 123. Switch to an eligible account to vote.';
    await _pumpUntilFound(tester, find.text(message));

    expect(find.text(message), findsOneWidget);
    expect(find.text('Voting failed.'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('status screen revalidates eligibility before cast recovery', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..state = _recoveryState(
        delegationWorkflows: [
          FakeDelegationRecovery(
            bundleIndex: 0,
            phase: rust_wire.WorkflowPhaseView.confirmed,
            txHash: 'delegation-0',
            vanLeafPosition: BigInt.zero,
          ),
        ],
      )
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: true,
        nextSteps: const [
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.castVote,
            bundleIndex: 0,
            proposalId: 1,
            choice: 0,
            shareIndex: 0,
          ),
        ],
        openProposals: Uint32List.fromList([1]),
        allDecided: false,
      );
    final rust = _MinimumVotingEligibilityRustApi(recoveryApi);
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: rust,
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();

    const message =
        'Voting requires at least one eligible shielded note bundle with '
        '0.125 ZEC '
        'at snapshot block 123. Switch to an eligible account to vote.';
    await _pumpUntilFound(tester, find.text(message));

    expect(find.text(message), findsOneWidget);
    expect(rust.eligibilityCheckCalls, 1);
    expect(rust.voteCommitmentCalls, 0);
  });

  testWidgets('status screen revalidates eligibility before completion', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: false,
        nextSteps: const [],
        openProposals: Uint32List(0),
        allDecided: true,
        completedVoteArtifact: true,
        completedForDisplay: true,
      );
    final rust = _MinimumVotingEligibilityRustApi(recoveryApi);
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: rust,
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();

    const message =
        'Voting requires at least one eligible shielded note bundle with '
        '0.125 ZEC '
        'at snapshot block 123. Switch to an eligible account to vote.';
    await _pumpUntilFound(tester, find.text(message));

    expect(find.text(message), findsOneWidget);
    expect(find.text('submission confirmed route'), findsNothing);
    expect(rust.eligibilityCheckCalls, 1);
  });

  testWidgets('retry leaves the error screen before asynchronous recovery', (
    tester,
  ) async {
    await expectVotingRetryClearsError(
      tester,
      screenBuilder: (roundId) => VotingStatusView(roundId: roundId),
      surfaceSize: const Size(1512, 982),
    );
  });

  testWidgets('status screen retry keeps setup errors specific', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      rust: _IneligibleVotingRustApi(),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();

    const message =
        'This account is not eligible for this voting round. It had no eligible '
        'shielded funds at snapshot block 3,359,740. Switch to an eligible '
        'account to vote.';
    await _pumpUntilFound(tester, find.text(message));
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text(message));

    expect(find.text(message), findsOneWidget);
    expect(find.textContaining('Voting could not continue'), findsNothing);
  });

  testWidgets('submitted route does not confirm incomplete current account', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _submissionHarness(),
      ),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('Submission not complete'));

    expect(find.text('Submission confirmed!'), findsNothing);
    expect(
      find.text(
        'This account has not completed submission for this voting round.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('submitted route waits for the designated immediate share', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
    final completedRoundPlan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: true,
      blockingRecovery: false,
      nextSteps: const [
        rust_wire.NextStepView(
          kind: rust_frb_types.NextStepKind.confirmShare,
          bundleIndex: 0,
          proposalId: 1,
          choice: 0,
          shareIndex: 0,
        ),
      ],
      openProposals: Uint32List(0),
      immediateShareKey: const rust_share_policy.ImmediateShareKey(
        bundleIndex: 0,
        proposalId: 1,
        shareIndex: 0,
      ),
      allDecided: true,
      completedVoteArtifact: true,
      completedForDisplay: true,
    );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSessionProvider(_roundId).overrideWith(
          () => _StaticVotingSessionNotifier(
            VotingSessionState(
              roundId: _roundId,
              accountUuid: 'account-1',
              phase: VotingSessionPhase.done,
              roundPlan: completedRoundPlan,
              eligibleWeightZatoshi: BigInt.from(100),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _submissionHarness(),
      ),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('Submission not complete'));

    expect(find.text('Submission confirmed!'), findsNothing);
    expect(
      find.text(
        'This account has not completed submission for this voting round.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('submitted route does not confirm without eligibility', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final completedRoundPlan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: false,
      nextSteps: const [],
      openProposals: Uint32List(0),
      allDecided: true,
      completedVoteArtifact: true,
      completedForDisplay: true,
    );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSessionProvider(_roundId).overrideWith(
          () => _FailingEligibilityVotingSessionNotifier(
            VotingSessionState(
              roundId: _roundId,
              accountUuid: 'account-1',
              phase: VotingSessionPhase.done,
              roundPlan: completedRoundPlan,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _submissionHarness(),
      ),
    );
    await tester.pumpAndSettle();

    const message =
        'Voting requires at least one eligible shielded note bundle with '
        '0.125 ZEC '
        'at snapshot block 3,359,740. Switch to an eligible account to vote.';
    await _pumpUntilFound(tester, find.text(message));

    expect(find.text(message), findsOneWidget);
    expect(find.text('Submission confirmed!'), findsNothing);
  });

  testWidgets(
    'submission receipt updates at the deadline without a session event',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final now = DateTime.utc(2026);
      final started = tester.binding.clock.now();
      final end = now.add(const Duration(minutes: 1));
      final snapshot = VotingSessionState(
        roundId: _roundId,
        accountUuid: 'account-1',
        phase: VotingSessionPhase.done,
        eligibleWeightZatoshi: BigInt.from(100),
        round: VotingRoundDetails(
          roundId: _roundId,
          title: 'Voted round',
          status: 'active',
          snapshotHeight: 123,
          eaPk: Uint8List(32),
          ncRoot: Uint8List(32),
          nullifierImtRoot: Uint8List(32),
          rawJson: _roundStatusJson()
            ..['vote_end_time'] = end.millisecondsSinceEpoch ~/ 1000,
        ),
        roundPlan: apiRoundPlan(
          roundId: _roundId,
          pendingRecovery: true,
          hasUnconfirmedShares: true,
          deliveryStatus: rust_wire.ShareDeliveryStatus.partiallyReplicated,
          nextSteps: const [],
          openProposals: Uint32List(0),
          allDecided: true,
          completedVoteArtifact: true,
        ),
      );
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        overrides: [
          votingHomeClockProvider.overrideWithValue(
            () => now.add(tester.binding.clock.now().difference(started)),
          ),
          votingSessionProvider(
            _roundId,
          ).overrideWith(() => _StaticVotingSessionNotifier(snapshot)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _submissionHarness(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(testL10n.votingBallotReplicating), findsOneWidget);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text(testL10n.votingBallotEndedUnconfirmed), findsOneWidget);
      expect(find.text(testL10n.votingBallotReplicating), findsNothing);
    },
  );

  testWidgets('submitted route can retry eligibility refresh', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final completedRoundPlan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: false,
      nextSteps: const [],
      openProposals: Uint32List(0),
      allDecided: true,
      completedVoteArtifact: true,
      completedForDisplay: true,
    );
    late _RetryableEligibilityVotingSessionNotifier notifier;
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSessionProvider(_roundId).overrideWith(() {
          notifier = _RetryableEligibilityVotingSessionNotifier(
            VotingSessionState(
              roundId: _roundId,
              accountUuid: 'account-1',
              phase: VotingSessionPhase.done,
              roundPlan: completedRoundPlan,
            ),
          );
          return notifier;
        }),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _submissionHarness(),
      ),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('Retry'));

    expect(find.text('Submission not complete'), findsOneWidget);
    // The setup error is only logged; the screen shows the session summary.
    expect(
      find.textContaining(testL10n.votingErrorSessionFailed),
      findsOneWidget,
    );
    expect(notifier.refreshCalls, 1);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('Submission confirmed!'));

    expect(find.text('Submission confirmed!'), findsOneWidget);
    expect(find.text('Voting power'), findsOneWidget);
    expect(find.text('0.000001 ZEC'), findsOneWidget);
    expect(notifier.refreshCalls, 2);
  });

  testWidgets(
    'submitted route refreshes poll rows before returning to vote menu',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      late _CountingVotingConfigNotifier configNotifier;
      late _BlockingVotingRoundsNotifier roundsNotifier;
      final reloadGate = Completer<void>();
      final completedRoundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: false,
        nextSteps: const [],
        openProposals: Uint32List(0),
        allDecided: true,
        completedVoteArtifact: true,
        completedForDisplay: true,
      );
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        overrides: [
          votingConfigProvider.overrideWith(() {
            configNotifier = _CountingVotingConfigNotifier();
            return configNotifier;
          }),
          votingSessionProvider(_roundId).overrideWith(
            () => _StaticVotingSessionNotifier(
              VotingSessionState(
                roundId: _roundId,
                accountUuid: 'account-1',
                phase: VotingSessionPhase.done,
                roundPlan: completedRoundPlan,
                eligibleWeightZatoshi: BigInt.from(100),
              ),
            ),
          ),
          votingRoundsProvider.overrideWith(() {
            roundsNotifier = _BlockingVotingRoundsNotifier(
              reloadGate.future,
              initialRows: const [
                VotingRoundView(
                  roundId: _roundId,
                  title: 'Stale poll',
                  status: 'active',
                ),
              ],
              refreshedRows: const [
                VotingRoundView(
                  roundId: _roundId,
                  title: 'Refreshed poll',
                  status: 'closed',
                ),
              ],
            );
            return roundsNotifier;
          }),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _submissionHarness(votingRoute: const VotingPollsScreen()),
        ),
      );
      await _pumpUntilFound(tester, find.text('Submission confirmed!'));

      await tester.tap(find.text('Done'));
      await tester.pump();

      expect(configNotifier.refreshCount, 1);
      expect(roundsNotifier.reloadCount, 1);
      expect(find.text('Updating voting rounds...'), findsOneWidget);
      expect(find.text('Updating...'), findsOneWidget);
      expect(find.text('Refreshed poll'), findsNothing);

      await tester.tap(find.text('Updating...'), warnIfMissed: false);
      await tester.pump();

      expect(configNotifier.refreshCount, 1);
      expect(roundsNotifier.reloadCount, 1);

      reloadGate.complete();
      await tester.pumpAndSettle();

      expect(find.text('Refreshed poll'), findsOneWidget);
      expect(find.text('View results'), findsOneWidget);
      expect(find.text('Stale poll'), findsNothing);
    },
  );

  testWidgets('status screen does not complete all-decided empty account', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..state = _recoveryState(bundleCount: 0)
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: false,
        nextSteps: const [],
        openProposals: Uint32List(0),
        allDecided: true,
      );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(
      tester,
      find.text('Choose at least one vote before submitting.'),
    );

    expect(find.text('submission confirmed route'), findsNothing);
    expect(find.byIcon(Icons.check_circle), findsNothing);
    expect(find.text('Choose at least one vote before submitting.'), findsOne);
  });

  testWidgets(
    'status screen polls delegation-only recovery before draft error',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final http = FakeVotingHttpClient(
        responses: _votingHttpResponses()
          ..['/shielded-vote/v1/tx/delegation-tx'] = {
            'height': 10,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'delegate_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '0'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
      );
      final recoveryApi = _MutableVotingRecoveryApi()
        ..state = _recoveryState(
          bundleCount: 1,
          delegationWorkflows: [
            FakeDelegationRecovery(
              bundleIndex: 0,
              phase: rust_frb_types.WorkflowPhaseView.submittedDelegation,
              txHash: 'delegation-tx',
              vanLeafPosition: null,
            ),
          ],
        )
        ..roundPlan = apiRoundPlan(
          roundId: _roundId,
          pendingRecovery: true,
          nextSteps: const [
            rust_wire.NextStepView(
              kind: rust_frb_types.NextStepKind.advanceDelegation,
              bundleIndex: 0,
              proposalId: 0,
              choice: 0,
              shareIndex: 0,
            ),
          ],
          openProposals: Uint32List.fromList(const [1]),
          allDecided: false,
        );
      final rust = _VotingStatusRustApi(recoveryApi);
      final container = _statusContainer(
        http: http,
        accountOverride: _MnemonicAccountNotifier.new,
        recoveryApi: recoveryApi,
        rust: rust,
        hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _statusHarness(),
        ),
      );
      await tester.pumpAndSettle();
      await _pumpUntilFound(
        tester,
        find.text('Choose at least one vote before submitting.'),
      );

      expect(
        find.text('Choose at least one vote before submitting.'),
        findsOne,
      );
      expect(find.text('submission confirmed route'), findsNothing);
      expect(rust.chainDelegationAdvanceCalls, 1);
      expect(rust.sessionBallotIntents, isEmpty);
    },
  );

  testWidgets('status screen blocks mixed delegation recovery without draft', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/tx/delegation-tx'] = {
          'height': 10,
          'code': 0,
          'log': '',
          'events': [
            {
              'type': 'delegate_vote',
              'attributes': [
                {'key': 'leaf_index', 'value': '0'},
                {'key': 'vote_round_id', 'value': _roundId},
              ],
            },
          ],
        },
    );
    final recoveryApi = _MutableVotingRecoveryApi()
      ..state = _recoveryState(
        bundleCount: 2,
        delegationWorkflows: const [
          FakeDelegationRecovery(
            bundleIndex: 0,
            phase: rust_frb_types.WorkflowPhaseView.submittedDelegation,
            txHash: 'delegation-tx',
            vanLeafPosition: null,
          ),
        ],
      )
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: true,
        nextSteps: const [
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.advanceDelegation,
            bundleIndex: 0,
            proposalId: 0,
            choice: 0,
            shareIndex: 0,
          ),
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.delegate,
            bundleIndex: 1,
            proposalId: 0,
            choice: 0,
            shareIndex: 0,
          ),
        ],
        openProposals: Uint32List.fromList(const [1]),
        allDecided: false,
      );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(
      tester,
      find.text('Choose at least one vote before submitting.'),
    );

    expect(find.text('Choose at least one vote before submitting.'), findsOne);
    expect(find.text('submission confirmed route'), findsNothing);
    expect(
      http.requests.any(
        (request) =>
            request.method == 'GET' &&
            request.uri.path == '/shielded-vote/v1/tx/delegation-tx',
      ),
      isFalse,
    );
  });

  testWidgets('status screen requires closed ballot for no-draft recovery', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: true,
        nextSteps: const [
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.confirmShare,
            bundleIndex: 0,
            proposalId: 1,
            choice: 0,
            shareIndex: 0,
          ),
        ],
        openProposals: Uint32List.fromList(const [2]),
        allDecided: false,
      );
    final rust = _VotingStatusRustApi(recoveryApi);
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: rust,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(
      tester,
      find.text('Choose at least one vote before submitting.'),
    );

    expect(find.text('Choose at least one vote before submitting.'), findsOne);
    expect(find.text('submission confirmed route'), findsNothing);
    expect(rust.sessionBallotIntents, isEmpty);
  });

  testWidgets(
    'status screen resumes immediate-share confirmation without draft choices',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final shareNullifier = Uint8List.fromList(List.filled(32, 1));
      final shareId = List.filled(32, '01').join();
      final share = FakeShareDelegationRecord(
        roundId: _roundId,
        bundleIndex: 0,
        proposalId: 1,
        shareIndex: 0,
        sentToUrls: const ['https://voting.example'],
        ambiguousUrls: const [],
        targetCount: 1,
        nullifier: shareNullifier,
        phase: rust_frb_types.WorkflowPhaseView.submittedShare,
        confirmed: false,
        submitAt: BigInt.zero,
        createdAt: BigInt.zero,
      );
      final recoveryApi = _MutableVotingRecoveryApi()
        ..state = _recoveryState(
          delegationWorkflows: [
            FakeDelegationRecovery(
              bundleIndex: 0,
              phase: rust_wire.WorkflowPhaseView.confirmed,
              txHash: 'delegation-0',
              vanLeafPosition: BigInt.zero,
            ),
          ],
          shareDelegations: [share],
          unconfirmedShareDelegations: [share],
        )
        ..roundPlan = apiRoundPlan(
          roundId: _roundId,
          pendingRecovery: true,
          nextSteps: const [
            rust_wire.NextStepView(
              kind: rust_frb_types.NextStepKind.confirmShare,
              bundleIndex: 0,
              proposalId: 1,
              choice: 0,
              shareIndex: 0,
            ),
          ],
          openProposals: Uint32List(0),
          immediateShareKey: const rust_share_policy.ImmediateShareKey(
            bundleIndex: 0,
            proposalId: 1,
            shareIndex: 0,
          ),
          completedForDisplay: true,
          allDecided: true,
        );
      final http = FakeVotingHttpClient(
        responses: _votingHttpResponses()
          ..['https://voting.example/dynamic-voting-config.json'] =
              _dynamicConfigJson()
          ..['vote_servers'] = const [
            {'url': 'https://voting.example', 'label': 'primary'},
            {'url': 'https://voting-b.example', 'label': 'secondary'},
          ]
          ..['https://voting.example/shielded-vote/v1/share-status/$_roundId/$shareId'] =
              {'status': 'confirmed'}
          ..['https://voting-b.example/shielded-vote/v1/share-status/$_roundId/$shareId'] =
              {'status': 'confirmed'},
      );
      final rust = _VotingStatusRustApi(recoveryApi);
      final container = _statusContainer(
        http: http,
        accountOverride: _MnemonicAccountNotifier.new,
        recoveryApi: recoveryApi,
        rust: rust,
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _statusHarness(),
        ),
      );
      await tester.pumpAndSettle();
      await _pumpUntilFound(tester, find.text('submission confirmed route'));

      expect(find.text('submission confirmed route'), findsOne);
      expect(
        find.text('Choose at least one vote before submitting.'),
        findsNothing,
      );
      expect(rust.sessionBallotIntents, isEmpty);
    },
  );

  testWidgets(
    'hardware status screen resumes immediate-share confirmation without Keystone',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final shareNullifier = Uint8List.fromList(List.filled(32, 1));
      final shareId = List.filled(32, '01').join();
      final share = FakeShareDelegationRecord(
        roundId: _roundId,
        bundleIndex: 0,
        proposalId: 1,
        shareIndex: 0,
        sentToUrls: const ['https://voting.example'],
        ambiguousUrls: const [],
        targetCount: 1,
        nullifier: shareNullifier,
        phase: rust_frb_types.WorkflowPhaseView.submittedShare,
        confirmed: false,
        submitAt: BigInt.zero,
        createdAt: BigInt.zero,
      );
      final recoveryApi = _MutableVotingRecoveryApi()
        ..state = _recoveryState(
          delegationWorkflows: [
            FakeDelegationRecovery(
              bundleIndex: 0,
              phase: rust_wire.WorkflowPhaseView.confirmed,
              txHash: 'delegation-0',
              vanLeafPosition: BigInt.zero,
            ),
          ],
          shareDelegations: [share],
          unconfirmedShareDelegations: [share],
        )
        ..roundPlan = apiRoundPlan(
          roundId: _roundId,
          pendingRecovery: true,
          nextSteps: const [
            rust_wire.NextStepView(
              kind: rust_frb_types.NextStepKind.confirmShare,
              bundleIndex: 0,
              proposalId: 1,
              choice: 0,
              shareIndex: 0,
            ),
          ],
          openProposals: Uint32List(0),
          immediateShareKey: const rust_share_policy.ImmediateShareKey(
            bundleIndex: 0,
            proposalId: 1,
            shareIndex: 0,
          ),
          completedForDisplay: true,
          allDecided: true,
        );
      final http = FakeVotingHttpClient(
        responses: _votingHttpResponses()
          ..['https://voting.example/dynamic-voting-config.json'] =
              _dynamicConfigJson()
          ..['vote_servers'] = const [
            {'url': 'https://voting.example', 'label': 'primary'},
            {'url': 'https://voting-b.example', 'label': 'secondary'},
          ]
          ..['https://voting.example/shielded-vote/v1/share-status/$_roundId/$shareId'] =
              {'status': 'confirmed'}
          ..['https://voting-b.example/shielded-vote/v1/share-status/$_roundId/$shareId'] =
              {'status': 'confirmed'},
      );
      final rust = _VotingStatusRustApi(recoveryApi);
      final container = _statusContainer(
        http: http,
        accountOverride: _HardwareAccountNotifier.new,
        activeAccountUuid: () async => 'hardware-1',
        accountIsHardware: true,
        hardwareAccountUuids: const {'hardware-1'},
        recoveryApi: recoveryApi,
        rust: rust,
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _statusHarness(),
        ),
      );
      await tester.pumpAndSettle();
      await _pumpUntilFound(tester, find.text('submission confirmed route'));

      expect(find.text('submission confirmed route'), findsOne);
      expect(find.text('Sign bundle 1 of 1'), findsNothing);
      expect(find.text('Scan signature'), findsNothing);
      expect(rust.eligibilityCheckCalls, 1);
      expect(rust.setupDelegationBundleCalls, 0);
      expect(rust.keystoneDelegationRequestCalls, 0);
      expect(rust.sessionBallotIntents, isEmpty);
    },
  );

  testWidgets('hardware status screen casts after delegated without Keystone', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No']),
        _proposalJson(2, 'Second proposal', ['Aye', 'Nay', 'Abstain']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..addAll({
          '/shielded-vote/v1/cast-vote': {
            'tx_hash': 'vote-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/vote-tx': {
            'height': 11,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'cast_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '1,2'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/shares': {'status': 'queued'},
        }),
    );
    final recoveryApi = _MutableVotingRecoveryApi()
      ..state = _recoveryState(
        delegationWorkflows: [
          FakeDelegationRecovery(
            bundleIndex: 0,
            phase: rust_wire.WorkflowPhaseView.confirmed,
            txHash: 'delegation-0',
            vanLeafPosition: BigInt.zero,
          ),
        ],
      )
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: true,
        nextSteps: const [
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.castVote,
            bundleIndex: 0,
            proposalId: 1,
            choice: 0,
            shareIndex: 0,
          ),
        ],
        openProposals: Uint32List(0),
        allDecided: false,
      );
    final rust = _VotingStatusRustApi(recoveryApi);
    final container = _statusContainer(
      http: http,
      accountOverride: _HardwareAccountNotifier.new,
      activeAccountUuid: () async => 'hardware-1',
      accountIsHardware: true,
      hardwareAccountUuids: const {'hardware-1'},
      recoveryApi: recoveryApi,
      rust: rust,
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container
        .read(
          votingDraftProvider(
            const VotingSessionKey(
              roundId: _roundId,
              accountUuid: 'hardware-1',
            ),
          ).notifier,
        )
        .setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('submission confirmed route'));

    final retained = rust.openedSessions.where((s) => s.databaseRetains > 0);
    expect(retained, hasLength(1));
    expect(retained.single.databaseRetains, 1);
    expect(retained.single.databaseReleases, 1);
    expect(find.text('submission confirmed route'), findsOne);
    expect(find.text('Sign bundle 1 of 1'), findsNothing);
    expect(find.text('Scan signature'), findsNothing);
    expect(rust.eligibilityCheckCalls, 1);
    expect(rust.setupDelegationBundleCalls, 0);
    expect(rust.keystoneDelegationRequestCalls, 0);
    expect(
      http.requests.any(
        (request) =>
            request.method == 'POST' &&
            request.uri.path == '/shielded-vote/v1/delegate-vote',
      ),
      isFalse,
    );
  });

  testWidgets('status screen keeps async session errors specific', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      activeAccountUuid: () => throw StateError('active account lookup failed'),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();

    // The specific error stays behind "Show details" under the summary.
    expect(find.text(testL10n.votingErrorSessionFailed), findsOne);
    expect(find.textContaining('active account lookup failed'), findsNothing);
    await tester.tap(find.text(testL10n.commonShowDetails));
    await tester.pumpAndSettle();
    expect(find.text('active account lookup failed'), findsOne);
    expect(find.text('Retry'), findsOne);
  });

  testWidgets(
    'status screen opens already completed job on confirmation route',
    (tester) async {
      const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        overrides: [
          votingSubmissionJobsProvider.overrideWith(
            () => _StaticVotingSubmissionJobsNotifier(
              const VotingSubmissionJobsState(jobKeys: [key]),
            ),
          ),
          votingSubmissionJobProvider(key).overrideWith(
            () => _StaticVotingSubmissionJobNotifier(
              key,
              const VotingSubmissionJobState(
                key: key,
                status: VotingSubmissionJobStatus.complete,
                generation: 1,
              ),
            ),
          ),
          votingSubmissionJobSessionProvider(key).overrideWithValue(
            AsyncValue.data(
              VotingSessionState(
                roundId: _roundId,
                accountUuid: 'account-1',
                phase: VotingSessionPhase.done,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _statusHarness(
            initialLocation: votingStatusRoute(
              _roundId,
              accountUuid: 'account-1',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('submission confirmed route'), findsOneWidget);
    },
  );

  testWidgets(
    'completed mobile status navigates before voting power refresh finishes',
    (tester) async {
      const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
      final refreshGate = Completer<BigInt?>();
      addTearDown(() {
        if (!refreshGate.isCompleted) refreshGate.complete(null);
      });
      final jobNotifier = _CompletableVotingSubmissionJobNotifier(
        key,
        const VotingSubmissionJobState(
          key: key,
          status: VotingSubmissionJobStatus.running,
          generation: 1,
        ),
      );
      final completedState = VotingSessionState(
        roundId: _roundId,
        accountUuid: key.accountUuid,
        phase: VotingSessionPhase.done,
      );
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        overrides: [
          votingSubmissionJobsProvider.overrideWith(
            () => _StaticVotingSubmissionJobsNotifier(
              const VotingSubmissionJobsState(jobKeys: [key]),
            ),
          ),
          votingSubmissionJobProvider(key).overrideWith(() => jobNotifier),
          votingSubmissionJobSessionProvider(
            key,
          ).overrideWithValue(AsyncValue.data(completedState)),
          votingSubmissionSessionProvider(key).overrideWith(
            () => _BlockedRefreshVotingSubmissionSessionNotifier(
              key,
              completedState,
              refreshGate,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
          GoRoute(
            path: '/voting',
            builder: (_, _) => const Text('voting route'),
          ),
          GoRoute(
            path: '/voting/poll/:roundId',
            builder: (_, _) => const Text('poll route'),
          ),
          GoRoute(
            path: '/voting/poll/:roundId/review',
            builder: (_, _) => const Text('review route'),
          ),
          GoRoute(
            path: '/voting/poll/:roundId/status',
            builder: (_, state) => VotingStatusView(
              roundId: state.pathParameters['roundId']!,
              accountUuid: state.uri.queryParameters['account'],
              requireCurrentRouteForConfirmation: true,
            ),
          ),
          GoRoute(
            path: '/voting/poll/:roundId/submitted',
            builder: (_, _) => const Text('submission confirmed route'),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
          ),
        ),
      );

      unawaited(router.push('/voting'));
      await _pumpUntilFound(tester, find.text('voting route'));
      unawaited(router.push(votingPollRoute(_roundId)));
      await _pumpUntilFound(tester, find.text('poll route'));
      unawaited(router.push(votingReviewRoute(_roundId)));
      await _pumpUntilFound(tester, find.text('review route'));
      unawaited(
        router.pushReplacement(
          votingStatusRoute(_roundId, accountUuid: key.accountUuid),
        ),
      );
      await _pumpUntilFound(tester, find.text('Finalizing submission'));

      jobNotifier.complete();
      await _pumpUntilFound(tester, find.text('submission confirmed route'));

      expect(find.text('submission confirmed route'), findsOneWidget);
      expect(router.canPop(), isTrue);
      router.pop();
      await _pumpUntilFound(tester, find.text('poll route'));
      expect(refreshGate.isCompleted, isFalse);
    },
  );

  testWidgets(
    'completed mobile status does not replace a route pushed above it',
    (tester) async {
      const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
      final jobNotifier = _CompletableVotingSubmissionJobNotifier(
        key,
        const VotingSubmissionJobState(
          key: key,
          status: VotingSubmissionJobStatus.running,
          generation: 1,
        ),
      );
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        overrides: [
          votingSubmissionJobsProvider.overrideWith(
            () => _StaticVotingSubmissionJobsNotifier(
              const VotingSubmissionJobsState(jobKeys: [key]),
            ),
          ),
          votingSubmissionJobProvider(key).overrideWith(() => jobNotifier),
          votingSubmissionJobSessionProvider(key).overrideWithValue(
            AsyncValue.data(
              VotingSessionState(
                roundId: _roundId,
                accountUuid: key.accountUuid,
                phase: VotingSessionPhase.submittingShares,
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        initialLocation: votingStatusRoute(
          _roundId,
          accountUuid: key.accountUuid,
        ),
        routes: [
          GoRoute(
            path: '/voting/poll/:roundId/status',
            builder: (_, state) => VotingStatusView(
              roundId: state.pathParameters['roundId']!,
              accountUuid: state.uri.queryParameters['account'],
              requireCurrentRouteForConfirmation: true,
            ),
          ),
          GoRoute(
            path: '/voting/poll/:roundId/submitted',
            builder: (_, _) => const Text('submission confirmed route'),
          ),
          GoRoute(
            path: '/pushed-route',
            builder: (_, _) => const Text('pushed route'),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
          ),
        ),
      );
      await tester.pump();

      unawaited(router.push('/pushed-route'));
      await _pumpUntilFound(tester, find.text('pushed route'));
      expect(find.text('pushed route'), findsOneWidget);

      jobNotifier.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('pushed route'), findsOneWidget);
      expect(find.text('submission confirmed route'), findsNothing);
    },
  );

  Future<void> pumpRunningSubmission(
    WidgetTester tester, {
    required rust_wire.ShareDeliveryStatus deliveryStatus,
  }) async {
    const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
    final completedRoundPlan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: false,
      nextSteps: const [],
      openProposals: Uint32List(0),
      allDecided: true,
      completedVoteArtifact: true,
      deliveryStatus: deliveryStatus,
    );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSubmissionJobsProvider.overrideWith(
          () => _StaticVotingSubmissionJobsNotifier(
            const VotingSubmissionJobsState(jobKeys: [key]),
          ),
        ),
        votingSubmissionJobProvider(key).overrideWith(
          () => _StaticVotingSubmissionJobNotifier(
            key,
            const VotingSubmissionJobState(
              key: key,
              status: VotingSubmissionJobStatus.running,
              generation: 1,
            ),
          ),
        ),
        votingSubmissionJobSessionProvider(key).overrideWithValue(
          AsyncValue.data(
            VotingSessionState(
              roundId: _roundId,
              accountUuid: 'account-1',
              phase: VotingSessionPhase.done,
              roundPlan: completedRoundPlan,
              voteSubmissionCompletedCount: 3,
              voteSubmissionTotalCount: 3,
              voteSubmissionProgress: 1,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(
          initialLocation: votingStatusRoute(
            _roundId,
            accountUuid: 'account-1',
          ),
        ),
      ),
    );
    await _pumpUntilFound(tester, find.text('Finalizing submission'));
  }

  testWidgets(
    'resuming a fully cast ballot keeps pending delivery on the second ring',
    (tester) async {
      await pumpRunningSubmission(
        tester,
        deliveryStatus: rust_wire.ShareDeliveryStatus.partiallyReplicated,
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Delivering your responses'), findsOneWidget);
      final ring = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(ring.value, 0.5);
      expect(find.text('submission confirmed route'), findsNothing);
    },
  );

  testWidgets('status screen shows finalizing step before job completion', (
    tester,
  ) async {
    await pumpRunningSubmission(
      tester,
      deliveryStatus: rust_wire.ShareDeliveryStatus.delivered,
    );
    expect(find.text('Casting votes and submitting shares'), findsOneWidget);
    expect(find.text('Finalizing submission'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('submission confirmed route'), findsNothing);
  });

  testWidgets('status screen ignores stale completed plan for running draft', (
    tester,
  ) async {
    const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
    final completedRoundPlan = apiRoundPlan(
      roundId: _roundId,
      pendingRecovery: false,
      nextSteps: const [],
      openProposals: Uint32List.fromList(const [1]),
      allDecided: false,
      completedVoteArtifact: true,
      completedForDisplay: true,
    );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSubmissionJobsProvider.overrideWith(
          () => _StaticVotingSubmissionJobsNotifier(
            const VotingSubmissionJobsState(jobKeys: [key]),
          ),
        ),
        votingSubmissionJobProvider(key).overrideWith(
          () => _StaticVotingSubmissionJobNotifier(
            key,
            const VotingSubmissionJobState(
              key: key,
              status: VotingSubmissionJobStatus.running,
              generation: 1,
            ),
          ),
        ),
        votingSubmissionJobSessionProvider(key).overrideWithValue(
          AsyncValue.data(
            VotingSessionState(
              roundId: _roundId,
              accountUuid: 'account-1',
              phase: VotingSessionPhase.done,
              roundPlan: completedRoundPlan,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(
          initialLocation: votingStatusRoute(
            _roundId,
            accountUuid: 'account-1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Casting votes and submitting shares'), findsOneWidget);
    expect(find.text('Finalizing submission'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('submission confirmed route'), findsNothing);
  });

  testWidgets('proposal detail hides View more when description fits', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final proposal = _proposalJson(1, 'First proposal', ['Yes', 'No'])
      ..['zip_number'] = 'ZIP 233'
      ..['forum_url'] = 'https://forum.zcashcommunity.com/t/zip-233';
    final round = _roundStatusJson()
      ..['summary'] = '[TEST] Max Proposals'
      ..['proposals'] = [proposal];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('[TEST] Max Proposals'), findsOneWidget);
    expect(find.text('Voting power 0.000001 ZEC'), findsOneWidget);
    expect(find.text('ZIP-233'), findsOneWidget);
    expect(find.text('Forum discussion'), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget);
    expect(find.text('Review answers'), findsOneWidget);
    expect(find.text('Start Voting'), findsNothing);
    expect(find.text('View more'), findsNothing);

    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();

    expect(container.read(votingDraftProvider(_draftKey)).choices, {1: 0});

    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();

    expect(container.read(votingDraftProvider(_draftKey)).isEmpty, true);
  });

  testWidgets('proposal detail collapses long poll descriptions', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final longDescription = List.filled(
      8,
      'This poll description should overflow the collapsed row.',
    ).join(' ');
    final round = _roundStatusJson()..['summary'] = longDescription;
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(longDescription), findsOneWidget);
    expect(find.text('View more'), findsOneWidget);

    await tester.tap(find.text('View more'));
    await tester.pumpAndSettle();

    expect(find.text('View less'), findsOneWidget);
  });

  testWidgets(
    'mobile poll exit clears its draft before the same poll is reopened',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final persistence = _MemoryVotingDraftPersistence();
      const otherDraftKey = VotingSessionKey(
        roundId: 'another-round',
        accountUuid: 'account-1',
      );
      await persistence.save(
        otherDraftKey,
        const VotingDraftState(choices: {9: 1}),
      );
      final recoveryApi = _MutableVotingRecoveryApi();
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        recoveryApi: recoveryApi,
        rust: _VotingStatusRustApi(recoveryApi),
        draftPersistence: persistence,
      );
      addTearDown(container.dispose);
      final router = _mobileProposalRouter();
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _mobileProposalApp(router),
        ),
      );
      unawaited(router.push(votingPollRoute(_roundId)));
      await _pumpUntilFound(tester, find.text('Yes'));

      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      expect(container.read(votingDraftProvider(_draftKey)).choices, {1: 0});

      router.pop();
      await _pumpUntilFound(tester, find.text('voting route'));
      expect(container.read(votingDraftProvider(_draftKey)).isEmpty, isTrue);
      expect((await persistence.load(_draftKey)).isEmpty, isTrue);
      expect((await persistence.load(otherDraftKey)).choices, {9: 1});

      unawaited(router.push(votingPollRoute(_roundId)));
      await _pumpUntilFound(tester, find.text('Yes'));
      expect(
        find.byKey(const ValueKey('voting_selected_choice_indicator')),
        findsNothing,
      );
    },
    tags: ['mobile'],
  );

  testWidgets(
    'mobile poll exit clears its persisted draft while the session loads',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final persistence = _MemoryVotingDraftPersistence();
      await persistence.save(
        _draftKey,
        const VotingDraftState(choices: {1: 0}),
      );
      final sessionGate = Completer<VotingSessionState>();
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        draftPersistence: persistence,
        overrides: [
          votingSessionProvider(_roundId).overrideWith(
            () => _BlockingVotingSessionNotifier(sessionGate.future),
          ),
        ],
      );
      addTearDown(container.dispose);
      final router = _mobileProposalRouter();
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _mobileProposalApp(router),
        ),
      );
      unawaited(router.push(votingPollRoute(_roundId)));
      await _pumpUntilFound(
        tester,
        find.byType(MobileVotingProposalDetailScreen),
      );

      await tester.tap(find.bySemanticsLabel('Back'));
      await _pumpUntilFound(tester, find.text('voting route'));

      expect((await persistence.load(_draftKey)).isEmpty, isTrue);
    },
    tags: ['mobile'],
  );

  testWidgets(
    'mobile review back preserves choices until the poll itself is exited',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final persistence = _MemoryVotingDraftPersistence();
      final recoveryApi = _MutableVotingRecoveryApi();
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        recoveryApi: recoveryApi,
        rust: _VotingStatusRustApi(recoveryApi),
        draftPersistence: persistence,
      );
      addTearDown(container.dispose);
      final router = _mobileProposalRouter();
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _mobileProposalApp(router),
        ),
      );
      unawaited(router.push(votingPollRoute(_roundId)));
      await _pumpUntilFound(tester, find.text('Yes'));
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Review answers').hitTestable());
      await _pumpUntilFound(tester, find.text('Review your answers'));

      router.pop();
      await _pumpUntilFound(tester, find.text('Review answers'));
      await tester.pumpAndSettle();
      expect(container.read(votingDraftProvider(_draftKey)).choices, {1: 0});
      expect(
        find.byKey(const ValueKey('voting_selected_choice_indicator')),
        findsOneWidget,
      );

      await tester.tap(find.bySemanticsLabel('Back'));
      await _pumpUntilFound(tester, find.text('voting route'));
      expect(container.read(votingDraftProvider(_draftKey)).isEmpty, isTrue);
      expect((await persistence.load(_draftKey)).isEmpty, isTrue);
    },
    tags: ['mobile'],
  );

  testWidgets(
    'mobile review fills the viewport and clears its pinned submit action',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final round = _roundStatusJson()
        ..['proposals'] = [
          for (var i = 1; i <= 6; i++)
            _proposalJson(i, 'Review proposal $i', ['Yes', 'No']),
        ];
      final http = FakeVotingHttpClient(
        responses: _votingHttpResponses()
          ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
      );
      final recoveryApi = _MutableVotingRecoveryApi();
      final container = _statusContainer(
        http: http,
        accountOverride: _MnemonicAccountNotifier.new,
        recoveryApi: recoveryApi,
        rust: _VotingStatusRustApi(recoveryApi),
      );
      addTearDown(container.dispose);
      final draftNotifier = container.read(
        votingDraftProvider(_draftKey).notifier,
      );
      for (var i = 1; i <= 6; i++) {
        draftNotifier.setChoice(i, 0);
      }
      final router = _mobileProposalRouter();
      addTearDown(router.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _mobileProposalApp(router),
        ),
      );
      unawaited(router.push(votingReviewRoute(_roundId)));
      await _pumpUntilFound(tester, find.text('Review your answers'));
      await tester.pumpAndSettle();

      expect(find.text('Review your answers'), findsOneWidget);
      expect(find.text('Review vote'), findsNothing);
      final reviewScroll = find.byKey(
        const ValueKey('mobile_voting_review_scroll'),
      );
      final submitButton = find.byKey(
        const ValueKey('voting_confirm_submit_button'),
      );
      final scrollable = find.descendant(
        of: reviewScroll,
        matching: find.byType(Scrollable),
      );
      expect(reviewScroll, findsOneWidget);
      expect(submitButton, findsOneWidget);
      expect(scrollable, findsOneWidget);
      final submitButtonWidget = tester.widget<AppButton>(submitButton);
      expect(submitButtonWidget.expand, isTrue);
      expect(submitButtonWidget.minWidth, isNull);
      expect(tester.getTopLeft(submitButton).dx, kMobilePageMargin);
      expect(tester.getTopRight(submitButton).dx, 393 - kMobilePageMargin);
      expect(
        tester.getBottomLeft(reviewScroll).dy,
        greaterThan(tester.getBottomLeft(submitButton).dy),
      );
      final initialButtonRect = tester.getRect(submitButton);
      final scrollableState = tester.state<ScrollableState>(scrollable);

      await tester.dragFrom(
        Offset(AppSpacing.xs, tester.getCenter(submitButton).dy),
        const Offset(0, -100),
      );
      await tester.pumpAndSettle();

      expect(scrollableState.position.pixels, greaterThan(0));
      expect(tester.getRect(submitButton), initialButtonRect);

      scrollableState.position.jumpTo(scrollableState.position.maxScrollExtent);
      await tester.pumpAndSettle();

      expect(tester.getRect(submitButton), initialButtonRect);
      expect(
        tester.getBottomLeft(find.byType(VotingProposalCard).last).dy,
        lessThanOrEqualTo(tester.getTopLeft(submitButton).dy - AppSpacing.md),
      );
      expect(tester.takeException(), isNull);
    },
    tags: ['mobile'],
  );

  VotingSessionState lockedVoteSnapshot({
    String? accountUuid,
    required bool pending,
    rust_wire.ShareDeliveryStatus? deliveryStatus,
    bool immediateConfirmed = true,
    String status = 'active',
    int end = 4102444800,
  }) {
    return VotingSessionState(
      roundId: _roundId,
      accountUuid: accountUuid,
      eligibleWeightZatoshi: BigInt.from(37500000),
      round: VotingRoundDetails(
        roundId: _roundId,
        title: 'Voted round',
        status: status,
        snapshotHeight: 123,
        eaPk: Uint8List(32),
        ncRoot: Uint8List(32),
        nullifierImtRoot: Uint8List(32),
        rawJson: _roundStatusJson()..['vote_end_time'] = end,
      ),
      roundPlan: apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: pending,
        blockingRecovery: false,
        hasUnconfirmedShares: pending,
        deliveryStatus: deliveryStatus,
        immediateShareKey: const rust_share_policy.ImmediateShareKey(
          bundleIndex: 0,
          proposalId: 1,
          shareIndex: 0,
        ),
        immediateShareConfirmed: immediateConfirmed,
        nextSteps: const [],
        openProposals: Uint32List(0),
        allDecided: true,
        completedVoteArtifact: true,
        completedForDisplay: true,
        completedVoteDisplay: rust_wire.CompletedVoteDisplayView(
          choices: const [
            rust_wire.CompletedVoteChoiceView(proposalId: 1, choice: 0),
          ],
          votedAt: BigInt.from(1717260000),
        ),
      ),
    );
  }

  testWidgets('locked vote updates as responses are confirmed or voting ends', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final notifier = _RetainedRedirectSessionNotifier(
      lockedVoteSnapshot(pending: true),
    );
    final container = _statusContainer(
      http: FakeVotingHttpClient(responses: _votingHttpResponses()),
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [votingSessionProvider(_roundId).overrideWith(() => notifier)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Vote locked'), findsOneWidget);
    expect(find.text('Delivering your responses'), findsOneWidget);
    expect(find.text('Continue voting'), findsNothing);
    notifier.publish(
      lockedVoteSnapshot(
        pending: true,
        deliveryStatus: rust_wire.ShareDeliveryStatus.partiallyReplicated,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(testL10n.votingBallotReplicating), findsOneWidget);
    for (final immediateConfirmed in [false, true]) {
      notifier.publish(
        lockedVoteSnapshot(
          pending: true,
          deliveryStatus: rust_wire.ShareDeliveryStatus.delivered,
          immediateConfirmed: immediateConfirmed,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(testL10n.votingBallotDelivered),
        immediateConfirmed ? findsOneWidget : findsNothing,
      );
      expect(find.text('Your votes have been confirmed'), findsNothing);
    }
    for (final ended in [
      lockedVoteSnapshot(pending: true, status: 'tallying'),
      lockedVoteSnapshot(pending: true, end: 1717260001),
    ]) {
      notifier.publish(ended);
      await tester.pumpAndSettle();
      expect(
        find.text('Voting ended with some responses still unconfirmed'),
        findsOneWidget,
      );
      expect(find.text('Your votes have been confirmed'), findsNothing);
    }
    notifier.publish(lockedVoteSnapshot(pending: false, status: 'closed'));
    await tester.pumpAndSettle();
    expect(find.text('Your votes have been confirmed'), findsOneWidget);
    expect(find.text('Vote locked'), findsOneWidget);
  });

  testWidgets(
    'locked ballot follows retries and confirmations from the tracker alone',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1152, 768));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const key = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
      final ballot = lockedVoteSnapshot(
        accountUuid: key.accountUuid,
        pending: true,
        deliveryStatus: rust_wire.ShareDeliveryStatus.partiallyReplicated,
      );
      // Auto-dispose can recreate the provider before the screen subscribes.
      late _LiveShareTracker tracker;
      final container = _statusContainer(
        http: FakeVotingHttpClient(responses: _votingHttpResponses()),
        accountOverride: _MnemonicAccountNotifier.new,
        overrides: [
          votingSessionProvider(
            _roundId,
          ).overrideWith(() => _StaticVotingSessionNotifier(ballot)),
          votingSubmissionSessionProvider(
            key,
          ).overrideWith(() => tracker = _LiveShareTracker(key, ballot)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _proposalHarness(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(testL10n.votingBallotReplicating), findsOneWidget);

      tracker.publish(
        lockedVoteSnapshot(
          accountUuid: key.accountUuid,
          pending: true,
          deliveryStatus: rust_wire.ShareDeliveryStatus.delivered,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(testL10n.votingBallotDelivered), findsOneWidget);
      expect(find.text(testL10n.votingBallotConfirmed), findsNothing);

      tracker.publish(
        lockedVoteSnapshot(accountUuid: key.accountUuid, pending: false),
      );
      await tester.pumpAndSettle();
      expect(find.text(testL10n.votingBallotConfirmed), findsOneWidget);
      expect(find.text('Vote locked'), findsOneWidget);
      expect(find.text('Continue voting'), findsNothing);
    },
  );

  testWidgets('proposal detail shows completed vote with stale local draft', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const proposalDescription =
        'The fee-burning component of the Network Sustainability Mechanism is '
        'already approved. The issuance smoothing component is unresolved and '
        'needs enough text to overflow the completed vote card.';
    final longRoundDescription = List.filled(
      8,
      'Completed poll description that should collapse behind the view more control.',
    ).join(' ');
    final round = _roundStatusJson()
      ..['summary'] = longRoundDescription
      ..['forum_link'] = 'https://forum.zcashcommunity.com/t/zip-233'
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No'])
          ..['zip_number'] = 'ZIP 233'
          ..['description'] = proposalDescription,
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi()
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: false,
        nextSteps: const [],
        openProposals: Uint32List.fromList(const [1]),
        allDecided: true,
        completedVoteArtifact: true,
        completedForDisplay: true,
        completedVoteDisplay: rust_wire.CompletedVoteDisplayView(
          choices: const [
            rust_wire.CompletedVoteChoiceView(proposalId: 1, choice: 0),
          ],
          votedAt: BigInt.from(1717260000),
        ),
      );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Voted'), findsOneWidget);
    expect(find.text('Proposal 1'), findsNothing);
    expect(find.text('ZIP-233'), findsOneWidget);
    expect(find.text('Forum discussion'), findsNWidgets(2));
    expect(find.text(longRoundDescription), findsOneWidget);
    expect(find.text('View more'), findsOneWidget);
    final headerSnapshotRight = tester.getTopRight(find.text('#123')).dx;
    final cardRight = tester
        .getTopRight(find.byType(VotingProposalCard).first)
        .dx;
    expect(headerSnapshotRight, lessThanOrEqualTo(cardRight));
    final completedTitle = tester.widget<Text>(find.text('Poll'));
    expect(completedTitle.style?.fontFamily, 'Geist');
    expect(completedTitle.style?.fontSize, 20);
    expect(completedTitle.style?.fontWeight, FontWeight.w600);
    final completedSnapshot = tester.widget<Text>(find.text('#123'));
    expect(completedSnapshot.style?.fontFamily, 'Geist');
    expect(completedSnapshot.style?.fontSize, 20);
    await tester.tap(find.text('View more'));
    await tester.pumpAndSettle();
    expect(find.text('View less'), findsOneWidget);
    expect(find.text(proposalDescription), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget);
    expect(find.text('No'), findsOneWidget);
    expect(find.text('Selected'), findsOneWidget);
    expect(find.text('Choose'), findsNothing);
    expect(find.text('Review answers'), findsNothing);
  });

  testWidgets('proposal detail shows long question descriptions in full', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const proposalDescription =
        'The fee-burning component of the Network Sustainability Mechanism is '
        'already approved. The issuance smoothing component is unresolved. '
        'This longer description should be expandable on the vote card.';
    final round = _roundStatusJson()
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No'])
          ..['description'] = proposalDescription,
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(proposalDescription), findsOneWidget);
    expect(find.text('View more'), findsNothing);
  });

  testWidgets('proposal detail routes non-active rounds to results', (
    tester,
  ) async {
    final round = _roundStatusJson()..['status'] = 'pending';
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: _MutableVotingRecoveryApi(),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('results route'), findsOneWidget);
    expect(find.text('Review answers'), findsNothing);
  });

  testWidgets('review routes non-active rounds to results', (tester) async {
    final round = _roundStatusJson()..['status'] = 'pending';
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: _MutableVotingRecoveryApi(),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(
          initialLocation: '/voting/poll/$_roundId/review',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('results route'), findsOneWidget);
    expect(find.text('Confirm & submit'), findsNothing);
  });

  testWidgets('proposal detail shows recovery before non-active redirect', (
    tester,
  ) async {
    final round = _roundStatusJson()..['status'] = 'pending';
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi()
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: true,
        nextSteps: const [
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.castVote,
            bundleIndex: 0,
            proposalId: 1,
            choice: 0,
            shareIndex: 0,
          ),
        ],
        openProposals: Uint32List(0),
        allDecided: false,
      );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    final sessionState = container.read(votingSessionProvider(_roundId)).value!;
    expect(sessionState.roundPlan?.blockingRecovery, isTrue);
    expect(find.text('Vote in progress'), findsOneWidget);
    expect(find.text('Continue voting'), findsOneWidget);
    expect(find.text('results route'), findsNothing);
  });

  testWidgets('poll stops preparing voting power when setup fails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _FailingVotingPowerRustApi(),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Voting power unavailable'), findsOneWidget);
    expect(find.text('Retry eligibility'), findsOneWidget);
    expect(find.text('Preparing voting power'), findsNothing);
  });

  /// Pumps the proposal detail screen with a fixed privacy-trim result.
  Future<void> pumpPollWithPrivacyTrim(
    WidgetTester tester,
    BigInt droppedZatoshi, {
    bool privacyModeEnabled = false,
    BigInt? eligibleWeight,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi();
    final rust = _VotingStatusRustApi(recoveryApi, eligibilityWeightZatoshi: eligibleWeight)
      ..privacyTrimDroppedValueZatoshi = droppedZatoshi;
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: rust,
      overrides: [
        privacyModeProvider.overrideWith(
          () => _TestPrivacyModeNotifier(privacyModeEnabled),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('poll displays the rounded receiver weight without a notice', (
    tester,
  ) async {
    await pumpPollWithPrivacyTrim(
      tester,
      BigInt.zero,
      eligibleWeight: BigInt.from(112_500_000),
    );

    expect(find.text('Voting power 1.125 ZEC'), findsOneWidget);
    expect(find.textContaining('is left out of this vote'), findsNothing);
    expect(find.text('Retry eligibility'), findsNothing);
  });

  const privacyTrimNotice =
      '0.19 ZEC is left out of this vote to keep your submission less '
      'identifiable.';

  testWidgets('poll shows no privacy trim notice when nothing was withheld', (
    tester,
  ) async {
    // The ordinary voter loses nothing, so the meta row must look unchanged.
    await pumpPollWithPrivacyTrim(tester, BigInt.zero);

    expect(find.textContaining('is left out of this vote'), findsNothing);
  });

  testWidgets('poll warns when the privacy trim withheld voting power', (
    tester,
  ) async {
    await pumpPollWithPrivacyTrim(tester, BigInt.from(19000000));

    expect(find.text(privacyTrimNotice), findsOneWidget);
    // The notice shares its slot with the eligibility failure message, so it
    // must not drag the failure affordances in with it.
    expect(find.text('Retry eligibility'), findsNothing);
    expect(find.text('Voting power unavailable'), findsNothing);
  });

  testWidgets('privacy mode masks voting power and the withheld amount', (
    tester,
  ) async {
    await pumpPollWithPrivacyTrim(tester, BigInt.zero);
    expect(find.text('Voting power 0.000001 ZEC'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpPollWithPrivacyTrim(
      tester,
      BigInt.from(19000000),
      privacyModeEnabled: true,
    );

    expect(
      find.text(
        '•••••• ZEC is left out of this vote to keep your submission less '
        'identifiable.',
      ),
      findsOneWidget,
    );
    expect(find.text('Voting power •••••• ZEC'), findsOneWidget);
    expect(find.textContaining('0.19'), findsNothing);
    expect(find.textContaining('0.000001'), findsNothing);
    _expectNoDoubledDenomination();
  });

  testWidgets('desktop voted header masks voting power in privacy mode', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
    Widget voted({required bool privacyModeEnabled}) => MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      home: AppTheme(
        data: AppThemeData.light,
        child: Scaffold(
          body: VotingVotedPollContent(
            responseStatus: VotingResponseStatus.confirmed,
            showDesktopToolbar: false,
            roundTitle: 'Private round',
            snapshotHeight: 1,
            description: '',
            forumUri: null,
            votingPowerZatoshi: BigInt.from(37_500_000),
            votingPowerPreparing: false,
            privacyModeEnabled: privacyModeEnabled,
            votedAt: null,
            proposals: const [],
            choicesByProposalId: const {},
          ),
        ),
      ),
    );

    await tester.pumpWidget(voted(privacyModeEnabled: false));
    expect(find.text('Voting power 0.375 ZEC'), findsOneWidget);

    await tester.pumpWidget(voted(privacyModeEnabled: true));
    expect(find.text('Voting power •••••• ZEC'), findsOneWidget);
    expect(find.textContaining('0.375'), findsNothing);
    _expectNoDoubledDenomination();
  });

  testWidgets('submission receipt masks voting power in privacy mode', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        privacyModeProvider.overrideWith(() => _TestPrivacyModeNotifier(true)),
        votingSessionProvider(_roundId).overrideWith(
          () => _StaticVotingSessionNotifier(
            VotingSessionState(
              roundId: _roundId,
              accountUuid: 'account-1',
              phase: VotingSessionPhase.done,
              roundPlan: apiRoundPlan(
                roundId: _roundId,
                pendingRecovery: false,
                nextSteps: const [],
                openProposals: Uint32List(0),
                allDecided: true,
                completedVoteArtifact: true,
                completedForDisplay: true,
              ),
              eligibleWeightZatoshi: BigInt.from(100),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _submissionHarness(),
      ),
    );
    await _pumpUntilFound(tester, find.text('Submission confirmed!'));

    expect(find.text('Voting power'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(VotingSubmissionConfirmationView),
        matching: find.text('•••••• ZEC'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('0.000001'), findsNothing);
    _expectNoDoubledDenomination();
  });

  testWidgets('poll retries voting power from error state', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi();
    final rust = _RetryableVotingPowerRustApi(recoveryApi);
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: rust,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('Retry eligibility'));

    expect(rust.eligibilityCheckCalls, 1);

    await tester.tap(find.text('Retry eligibility'));
    await _pumpUntilCondition(tester, () => rust.eligibilityCheckCalls == 2);
    await tester.pumpAndSettle();

    expect(rust.eligibilityCheckCalls, 2);
    expect(find.text('Retry eligibility'), findsNothing);
    expect(find.text('Review answers'), findsOneWidget);
  });

  testWidgets('proposal detail accepts answers while voting power loads', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi();
    final rust = _PendingVotingEligibilityRustApi(recoveryApi);
    addTearDown(rust.completeEligible);
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: rust,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await _pumpUntilFound(tester, find.text('Preparing voting power'));

    await tester.tap(find.text('Yes'));
    await tester.pump();

    // The choice is local state, so it must land while the eligibility check
    // is still outstanding.
    expect(container.read(votingDraftProvider(_draftKey)).choices, {1: 0});
    expect(find.text('Preparing voting power'), findsOneWidget);
    expect(_reviewAnswersButton(tester).onPressed, isNull);

    rust.completeEligible();
    await tester.pumpAndSettle();

    expect(find.text('Preparing voting power'), findsNothing);
    expect(container.read(votingDraftProvider(_draftKey)).choices, {1: 0});
    expect(_reviewAnswersButton(tester).onPressed, isNotNull);
  });

  testWidgets(
    'proposal detail shows read-only options when eligibility fails',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1152, 768));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final recoveryApi = _MutableVotingRecoveryApi();
      final container = _statusContainer(
        accountOverride: _MnemonicAccountNotifier.new,
        recoveryApi: recoveryApi,
        rust: _MinimumVotingEligibilityRustApi(recoveryApi),
        hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _proposalHarness(),
        ),
      );
      await tester.pumpAndSettle();

      const message =
          'Voting requires at least one eligible shielded note bundle with '
          '0.125 ZEC '
          'at snapshot block 123. Switch to an eligible account to vote.';
      await _pumpUntilFound(tester, find.text('Not eligible'));

      expect(find.text(message), findsNothing);
      expect(find.text('First proposal'), findsOneWidget);
      expect(find.text('Voting power 0 ZEC'), findsOneWidget);
      expect(find.text('Yes'), findsOneWidget);
      expect(find.text('No'), findsOneWidget);
      expect(find.text('Review answers'), findsNothing);
      expect(find.text('Not eligible'), findsOneWidget);

      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();

      expect(container.read(votingDraftProvider(_draftKey)).isEmpty, true);
      expect(find.text('Not eligible for this voting round'), findsOneWidget);
      expect(find.text(message), findsOneWidget);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Not eligible'));
      await tester.pumpAndSettle();

      expect(find.text('Not eligible for this voting round'), findsOneWidget);
      expect(find.text(message), findsOneWidget);
    },
  );

  testWidgets('proposal detail hides completed vote when eligibility fails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: false,
        nextSteps: const [],
        openProposals: Uint32List.fromList(const [1]),
        allDecided: true,
        completedVoteArtifact: true,
        completedForDisplay: true,
        completedVoteDisplay: rust_wire.CompletedVoteDisplayView(
          choices: const [
            rust_wire.CompletedVoteChoiceView(proposalId: 1, choice: 0),
          ],
          votedAt: BigInt.from(1717260000),
        ),
      );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _MinimumVotingEligibilityRustApi(recoveryApi),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    const message =
        'Voting requires at least one eligible shielded note bundle with '
        '0.125 ZEC '
        'at snapshot block 123. Switch to an eligible account to vote.';
    await _pumpUntilFound(tester, find.text('Not eligible'));

    expect(find.text(message), findsNothing);
    expect(find.textContaining('Voted'), findsNothing);
    expect(find.text('Voting power 0 ZEC'), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget);
    expect(find.text('No'), findsOneWidget);
    expect(find.text('Review answers'), findsNothing);
  });

  testWidgets('proposal detail hides pending recovery when eligibility fails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: true,
        nextSteps: const [
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.castVote,
            bundleIndex: 0,
            proposalId: 1,
            choice: 0,
            shareIndex: 0,
          ),
        ],
        openProposals: Uint32List.fromList([1]),
        allDecided: false,
        completedVoteArtifact: true,
      );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _MinimumVotingEligibilityRustApi(recoveryApi),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    const message =
        'Voting requires at least one eligible shielded note bundle with '
        '0.125 ZEC '
        'at snapshot block 123. Switch to an eligible account to vote.';
    await _pumpUntilFound(tester, find.text('Not eligible'));

    expect(find.text(message), findsNothing);
    expect(find.text('Vote in progress'), findsNothing);
    expect(find.text('Continue voting'), findsNothing);
    expect(find.text('Yes'), findsOneWidget);
    expect(find.text('No'), findsOneWidget);
    expect(find.text('Not eligible'), findsOneWidget);
  });

  testWidgets('review hides stale choices when eligibility fails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _MinimumVotingEligibilityRustApi(recoveryApi),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(
          initialLocation: '/voting/poll/$_roundId/review',
        ),
      ),
    );
    await tester.pumpAndSettle();

    const message =
        'Voting requires at least one eligible shielded note bundle with '
        '0.125 ZEC '
        'at snapshot block 123. Switch to an eligible account to vote.';
    await _pumpUntilFound(tester, find.text(message));

    expect(find.text(message), findsOneWidget);
    expect(find.text('Yes'), findsNothing);
    final submitButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Confirm & submit'),
    );
    expect(submitButton.onPressed, isNull);
  });

  testWidgets('review disables submit until eligibility is confirmed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _FailingVotingPowerRustApi(),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(
          initialLocation: '/voting/poll/$_roundId/review',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _pumpUntilFound(tester, find.text('Review your answers'));

    final submitButton = tester.widget<AppButton>(
      find.widgetWithText(AppButton, 'Confirm & submit'),
    );
    expect(submitButton.onPressed, isNull);

    await tester.tap(find.text('Confirm & submit'));
    await tester.pumpAndSettle();

    expect(find.text('Review your answers'), findsOneWidget);
    expect(find.textContaining('status account:'), findsNothing);
  });

  testWidgets('results screen keeps empty tallies visible as zero rows', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()..['status'] = 'closed';
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..['/shielded-vote/v1/tally-results/$_roundId'] = {
          'vote_round_id': _roundId,
          'results': const [],
        },
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _resultsHarness()),
    );
    await tester.pumpAndSettle();

    expect(find.text('First proposal'), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget);
    expect(find.text('No'), findsOneWidget);
    // Scope tally-row assertions to the results pane: the redesigned
    // AppMainSidebar embedded by the screen now renders the active account
    // balance, which is also "0.00 ZEC" for this zero-balance fixture.
    expect(
      find.descendant(
        of: find.byType(VotingPaneScrollView),
        matching: find.text('0.00 ZEC'),
      ),
      findsNWidgets(2),
    );
    expect(find.text('Results pending...'), findsNothing);
    expect(find.textContaining("Couldn't load results"), findsNothing);
  });

  testWidgets('results screen refreshes pending tally responses', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()..['status'] = 'tallying';
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..['/shielded-vote/v1/tally-results/$_roundId'] =
            SequentialVotingHttpResponses([
              {'vote_round_id': _roundId, 'status': 'pending'},
              {
                'vote_round_id': _roundId,
                'results': [
                  {'proposal_id': 1, 'vote_decision': 0, 'total_value': 8},
                ],
              },
            ]),
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _resultsHarness()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Results pending...'), findsOneWidget);
    expect(_tallyRequestCount(http), 1);

    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    expect(find.text('Results pending...'), findsNothing);
    expect(find.text('First proposal'), findsOneWidget);
    expect(find.text('1.00 ZEC'), findsOneWidget);
    expect(_tallyRequestCount(http), greaterThanOrEqualTo(2));
  });

  testWidgets('results screen treats not-ready tally errors as pending', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()..['status'] = '2';
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..['/shielded-vote/v1/tally-results/$_roundId'] = jsonResponse({
          'error': 'tally not ready',
        }, statusCode: 404),
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _resultsHarness()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Results pending...'), findsOneWidget);
    expect(find.textContaining("Couldn't load results"), findsNothing);
  });

  testWidgets('results screen surfaces non-pending tally errors', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()..['status'] = 'tallying';
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..['/shielded-vote/v1/tally-results/$_roundId'] = jsonResponse({
          'error': 'server unavailable',
        }, statusCode: 500),
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _resultsHarness()),
    );
    await tester.pumpAndSettle();

    expect(find.text('Results pending...'), findsNothing);
    expect(find.textContaining("Couldn't load results"), findsOneWidget);
  });

  testWidgets('results screen rejects unauthenticated round ids', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final http = FakeVotingHttpClient(responses: _votingHttpResponses());
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _resultsHarness(
          initialLocation: '/voting/poll/$_unauthenticatedRoundId/results',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The SDK's reason is behind "Show details"; the copy says what to do.
    expect(
      find.text(
        testL10n.votingResultsLoadFailed(testL10n.votingLoadFailedRetry),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text(testL10n.commonShowDetails));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('not authenticated by voting config'),
      findsOneWidget,
    );
    expect(_tallyRequestCount(http, _unauthenticatedRoundId), 0);
  });

  testWidgets('reviewing partial votes warns and marks skipped rows', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final firstProposal = _proposalJson(1, 'First proposal', ['Yes', 'No'])
      ..['zip_number'] = 'ZIP 233'
      ..['forum_url'] = 'https://forum.zcashcommunity.com/t/zip-233';
    final round = _roundStatusJson()
      ..['forum_link'] = 'https://forum.zcashcommunity.com/t/zip-233'
      ..['proposals'] = [
        firstProposal,
        _proposalJson(2, 'Second proposal', ['Aye', 'Nay']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Review answers').hitTestable());
    await tester.pumpAndSettle();

    expect(find.text('Skip unanswered questions?'), findsOneWidget);
    expect(
      find.textContaining('You have not answered 1 of 2 questions.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Continue to review'));
    await tester.pumpAndSettle();

    expect(find.text('Review your answers'), findsOneWidget);
    expect(find.text('Confirm & submit'), findsOneWidget);
    expect(find.text('ZIP-233'), findsOneWidget);
    expect(find.text('Forum discussion'), findsNWidgets(2));
    expect(find.text('First proposal'), findsOneWidget);
    expect(find.text('Yes'), findsOneWidget);
    expect(find.text('No'), findsOneWidget);
    expect(find.text('Second proposal'), findsOneWidget);
    expect(find.text('Aye'), findsOneWidget);
    expect(find.text('Nay'), findsOneWidget);
    expect(find.text('Skipped'), findsOneWidget);
    expect(find.text('Selected'), findsOneWidget);
    expect(find.text('Choose'), findsNothing);

    await tester.tap(find.text('Confirm & submit'));
    await tester.pumpAndSettle();

    expect(find.text('status account: account-1'), findsOneWidget);
  });

  testWidgets('live review return preserves ballot scroll and answers', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final round = _roundStatusJson()
      ..['proposals'] = [
        for (var id = 1; id <= 37; id++)
          _proposalJson(id, 'Proposal $id', ['Accept', 'Reject']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);
    for (var id = 1; id <= 37; id++) {
      container.read(votingDraftProvider(_draftKey).notifier).setChoice(id, 0);
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();
    final scroll = tester
        .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
        .controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final offset = scroll.offset;
    await tester.tap(
      find.byKey(const ValueKey('voting_review_answers_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Review your answers'), findsOneWidget);
    GoRouter.of(tester.element(find.byType(VotingReviewView))).pop();
    await tester.pumpAndSettle();
    expect(scroll.offset, offset);
    expect(container.read(votingDraftProvider(_draftKey)).choices.length, 37);
    expect(find.byKey(const ValueKey('completion-check')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('review shows full proposal card with selected choice', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final longOptionDescription =
        'Keep the existing halving schedule for new ZEC. Only fees and '
        'donated funds are smoothed and reissued.';
    final longQuestionDescription =
        'Question about the NSM issuance smoothing policy. The proposal '
        'description should remain visible on the review screen and be '
        'expandable when it does not fit in the compact row.';
    final round = _roundStatusJson()
      ..['proposals'] = [
        {
          'id': 1,
          'title': 'NSM issuance smoothing',
          'description': longQuestionDescription,
          'options': [
            {
              'index': 0,
              'label': 'Preserve halvings',
              'description': longOptionDescription,
            },
            {
              'index': 1,
              'label': 'Smooth issuance curve',
              'description': 'Replace halvings with a gradual issuance curve.',
            },
          ],
        },
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preserve halvings'), findsOneWidget);
    expect(find.text(longOptionDescription), findsOneWidget);

    await tester.tap(find.text('Preserve halvings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review answers').hitTestable());
    await tester.pumpAndSettle();

    expect(find.text('Review your answers'), findsOneWidget);
    expect(find.text('Preserve halvings'), findsOneWidget);
    expect(find.text(longQuestionDescription), findsOneWidget);
    expect(find.text('View more'), findsNothing);
    expect(find.text(longOptionDescription), findsOneWidget);
    expect(find.text('Selected'), findsOneWidget);
    expect(find.text('Choose'), findsNothing);
  });

  testWidgets('review hides the poll description', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final longRoundDescription = List.filled(
      8,
      'Poll description that should not render on review.',
    ).join(' ');
    final round = _roundStatusJson()
      ..['summary'] = longRoundDescription
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('voting_review_answers_button')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review answers').hitTestable());
    await tester.pumpAndSettle();

    expect(find.text('Review your answers'), findsOneWidget);
    final reviewTitle = tester.widget<Text>(find.text('Review your answers'));
    expect(reviewTitle.textAlign, TextAlign.center);
    expect(reviewTitle.style?.fontFamily, 'Young Serif');
    expect(reviewTitle.style?.fontSize, 32);
    expect(reviewTitle.style?.letterSpacing, 0);
    expect(find.text(longRoundDescription), findsNothing);
    expect(find.text('View more'), findsNothing);
  });

  testWidgets('review expands long proposal titles', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final longProposalTitle = [
      'Welcome',
      'to the full Network Sustainability Mechanism proposal title',
      'that needs more than one line on the review screen',
    ].join(' ');
    final round = _roundStatusJson()
      ..['proposals'] = [
        _proposalJson(1, longProposalTitle, ['Yes', 'No']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Yes'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review answers').hitTestable());
    await tester.pumpAndSettle();

    expect(find.text('Review your answers'), findsOneWidget);
    expect(find.text(longProposalTitle), findsOneWidget);
    expect(find.text('View more'), findsOneWidget);

    await tester.tap(find.text('View more'));
    await tester.pumpAndSettle();

    expect(find.text('View less'), findsOneWidget);
  });

  testWidgets('review screen scrolls long ballots without overflowing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 520));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()
      ..['proposals'] = [
        for (var i = 1; i <= 15; i++)
          _proposalJson(i, 'Long proposal title number $i', [
            'A very long answer label that must not overflow the review row $i',
            'No',
          ]),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _NoMnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);
    final draftNotifier = container.read(
      votingDraftProvider(_draftKey).notifier,
    );
    for (var i = 1; i <= 15; i++) {
      draftNotifier.setChoice(i, 0);
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(
          initialLocation: '/voting/poll/$_roundId/review',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(SingleChildScrollView), findsWidgets);

    final submitButtonLabel = find.text('Confirm & submit');
    final submitButton = find.ancestor(
      of: submitButtonLabel,
      matching: find.byType(AppButton),
    );
    final reviewScrollView = find
        .descendant(
          of: find.byType(VotingReviewScreen),
          matching: find.byType(SingleChildScrollView),
        )
        .first;
    expect(submitButtonLabel, findsOneWidget);
    expect(submitButton, findsOneWidget);
    expect(tester.getBottomLeft(submitButton).dy, lessThanOrEqualTo(520));
    expect(
      tester.getBottomLeft(reviewScrollView).dy,
      lessThanOrEqualTo(tester.getTopLeft(submitButton).dy),
    );

    await tester.drag(reviewScrollView, const Offset(0, -400));
    await tester.pumpAndSettle();

    expect(submitButtonLabel, findsOneWidget);
    expect(submitButton, findsOneWidget);
    expect(tester.getBottomLeft(submitButton).dy, lessThanOrEqualTo(520));
    expect(
      tester.getBottomLeft(reviewScrollView).dy,
      lessThanOrEqualTo(tester.getTopLeft(submitButton).dy),
    );
  });

  testWidgets('pending vote continue keeps the session account', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..roundPlan = apiRoundPlan(
        roundId: _roundId,
        pendingRecovery: true,
        nextSteps: const [
          rust_wire.NextStepView(
            kind: rust_frb_types.NextStepKind.castVote,
            bundleIndex: 0,
            proposalId: 1,
            choice: 0,
            shareIndex: 0,
          ),
        ],
        openProposals: Uint32List(0),
        allDecided: false,
      );
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _proposalHarness(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Continue voting'));
    await tester.pumpAndSettle();

    expect(find.text('status account: account-1'), findsOneWidget);
  });

  testWidgets('status screen ignores stale start results after route change', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    const staleKey = VotingSessionKey(
      roundId: 'round-a',
      accountUuid: 'account-a',
    );
    const currentKey = VotingSessionKey(
      roundId: 'round-b',
      accountUuid: 'account-b',
    );
    final firstStart = Completer<VotingSessionKey?>();
    final secondStart = Completer<VotingSessionKey?>();
    final starts = <VotingSessionKey>[];
    late final GoRouter router;
    final container = _statusContainer(
      accountOverride: _MnemonicAccountNotifier.new,
      overrides: [
        votingSubmissionJobsProvider.overrideWith(
          () => _ControlledVotingSubmissionJobsNotifier(
            starts: starts,
            completions: [firstStart, secondStart],
          ),
        ),
        votingSubmissionJobProvider(staleKey).overrideWith(
          () => _StaticVotingSubmissionJobNotifier(
            staleKey,
            const VotingSubmissionJobState(
              key: staleKey,
              status: VotingSubmissionJobStatus.error,
              generation: 1,
              errorMessage: VotingLiteralMessage('stale key selected'),
            ),
          ),
        ),
        votingSubmissionJobProvider(currentKey).overrideWith(
          () => _StaticVotingSubmissionJobNotifier(
            currentKey,
            const VotingSubmissionJobState(
              key: currentKey,
              status: VotingSubmissionJobStatus.running,
              generation: 1,
            ),
          ),
        ),
        votingSubmissionJobSessionProvider(staleKey).overrideWithValue(
          AsyncValue.data(
            VotingSessionState(
              roundId: 'round-a',
              accountUuid: 'account-a',
              phase: VotingSessionPhase.error,
            ),
          ),
        ),
        votingSubmissionJobSessionProvider(currentKey).overrideWithValue(
          AsyncValue.data(
            VotingSessionState(
              roundId: 'round-b',
              accountUuid: 'account-b',
              phase: VotingSessionPhase.submittingShares,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    router = GoRouter(
      initialLocation: '/voting/poll/round-a/status?account=account-a',
      routes: [
        GoRoute(
          path: '/voting/poll/:roundId/status',
          builder: (_, state) => VotingStatusScreen(
            roundId: state.pathParameters['roundId']!,
            accountUuid: state.uri.queryParameters['account'],
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );
    await tester.pump();

    router.go('/voting/poll/round-b/status?account=account-b');
    await tester.pump();
    firstStart.complete(staleKey);
    secondStart.complete(currentKey);
    await tester.pump();

    expect(starts, [staleKey, currentKey]);
    expect(find.text('stale key selected'), findsNothing);
    expect(find.text('Submitting votes'), findsOneWidget);
  });

  testWidgets('status screen navigates after successful submission', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No']),
        _proposalJson(2, 'Second proposal', ['Aye', 'Nay', 'Abstain']),
      ];
    final shareId = List.filled(32, '01').join();
    final http = _GatedShareVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..addAll({
          '/shielded-vote/v1/delegate-vote': {
            'tx_hash': 'delegation-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/delegation-tx': {
            'height': 10,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'delegate_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '0'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/cast-vote': {
            'tx_hash': 'vote-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/vote-tx': {
            'height': 11,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'cast_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '1,2'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/shares': {'status': 'queued'},
          '/shielded-vote/v1/share-status/$_roundId/$shareId': {
            'status': 'confirmed',
          },
        }),
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final rust = _VotingStatusRustApi(
      recoveryApi,
      shareTrackingDelaySeconds: BigInt.one,
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _MnemonicAccountNotifier.new,
      recoveryApi: recoveryApi,
      rust: rust,
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container.read(votingDraftProvider(_draftKey).notifier).setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Confirmed by helper'), findsNothing);
    await _pumpUntilCondition(
      tester,
      () => http.shareRequestStarted.isCompleted,
    );
    expect(http.shareRequestStarted.isCompleted, isTrue);

    expect(find.text('submission confirmed route'), findsNothing);
    expect(
      http.requests.any(
        (request) =>
            request.method == 'POST' &&
            request.uri.path == '/shielded-vote/v1/shares',
      ),
      isTrue,
    );
    expect(
      http.requests.any(
        (request) => request.uri.path.contains('/share-status/'),
      ),
      isFalse,
    );

    http.allowShareResponse.complete();
    await _pumpUntilFound(tester, find.text('submission confirmed route'));

    expect(find.text('submission confirmed route'), findsOne);
    expect(
      find.text('Choose at least one vote before submitting.'),
      findsNothing,
    );
    expect(rust.sessionBallotIntents.toSet(), {'1:false:0', '2:true:null'});
    expect(
      http.requests.any(
        (request) => request.uri.path.contains('/share-status/'),
      ),
      isTrue,
    );

    await tester.pump(const Duration(seconds: 1));
    for (var i = 0; i < 20; i++) {
      if (http.requests.any(
        (request) => request.uri.path.contains('/share-status/'),
      )) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('submission confirmed route'), findsOne);
    expect(
      http.requests.any(
        (request) => request.uri.path.contains('/share-status/'),
      ),
      isTrue,
    );
  });

  testWidgets('the desktop voting signing panel holds the payment-URI busy '
      'latch', (tester) async {
    // The bundle QR in the panel is the one a Keystone camera is reading. The
    // status screen around it takes no hold, so a payment request still lands
    // while the vote is merely submitting.
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round},
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      http: http,
      accountOverride: _HardwareAccountNotifier.new,
      activeAccountUuid: () async => 'hardware-1',
      accountIsHardware: true,
      hardwareAccountUuids: const {'hardware-1'},
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container
        .read(
          votingDraftProvider(
            const VotingSessionKey(
              roundId: _roundId,
              accountUuid: 'hardware-1',
            ),
          ).notifier,
        )
        .setChoice(1, 0);

    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(keystoneScanResult: const [3]),
      ),
    );
    await _pumpUntilFound(tester, find.text('Sign 1 voting bundle'));
    await tester.pump();

    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

    // The scan screen is pushed over the status screen, so the panel is still
    // mounted and the session is still live: the hold stays.
    await tester.tap(find.text('Scan signature'));
    await tester.pumpAndSettle();

    expect(find.text('keystone scan route'), findsOneWidget);
    expect(container.read(externalActionGuardProvider).activeHoldCount, 1);

    // Signing done: the panel goes away and the hold comes back with it.
    await tester.tap(find.text('Return Signature'));
    await _pumpUntilFound(tester, find.text('submission confirmed route'));
    await tester.pump();

    expect(container.read(externalActionGuardProvider).activeHoldCount, 0);
  });

  for (final duringWrite in [false, true]) {
    testWidgets(
      'leaving Keystone signing cancels the wait (saving: $duringWrite)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1512, 982));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final recovery = _MutableVotingRecoveryApi()..state = _recoveryState();
        final gate = Completer<void>();
        var saving = false;
        final rust = _VotingStatusRustApi(recovery)
          ..beforeStoreKeystoneSignatures = () async {
            saving = true;
            await gate.future;
          };
        final container = _statusContainer(
          accountOverride: _HardwareAccountNotifier.new,
          activeAccountUuid: () async => 'hardware-1',
          accountIsHardware: true,
          hardwareAccountUuids: const {'hardware-1'},
          recoveryApi: recovery,
          rust: rust,
          hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
        );
        addTearDown(container.dispose);
        const key = VotingSessionKey(
          roundId: _roundId,
          accountUuid: 'hardware-1',
        );
        container.read(votingDraftProvider(key).notifier).setChoice(1, 0);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _statusHarness(),
          ),
        );
        await _pumpUntilFound(tester, find.text('Sign 1 voting bundle'));
        expect(container.read(votingSubmissionGuardProvider), hasLength(1));
        final retained = rust.openedSessions.where(
          (s) => s.databaseRetains > 0,
        );
        expect(retained, hasLength(1));
        expect(retained.single.databaseReleases, 0);
        final jobs = container.read(votingSubmissionJobsProvider.notifier);
        if (duringWrite) {
          unawaited(jobs.handleKeystoneBatchSignResponse(key, const [3]));
          await _pumpUntilCondition(tester, () => saving);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        if (duringWrite) {
          expect(container.read(votingSubmissionGuardProvider), hasLength(1));
          expect(retained.single.databaseReleases, 0);
          gate.complete();
        }
        await _pumpUntilCondition(
          tester,
          () => container.read(votingSubmissionGuardProvider).isEmpty,
        );
        expect(
          container.read(votingSubmissionJobProvider(key)).status,
          VotingSubmissionJobStatus.idle,
        );
        expect(retained.single.databaseReleases, 1);
        expect(container.read(votingSubmissionJobsProvider).jobKeys, isEmpty);
        await jobs.handleKeystoneBatchSignResponse(key, const [3]);
        expect(rust.storedKeystoneSignatures.length, duringWrite ? 1 : 0);
        expect(rust.chainDelegationAdvanceCalls, 0);
      },
    );
  }

  testWidgets('hardware status screen scans Keystone signature and submits', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No']),
        _proposalJson(2, 'Second proposal', ['Aye', 'Nay', 'Abstain']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..addAll({
          '/shielded-vote/v1/delegate-vote': {
            'tx_hash': 'delegation-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/delegation-tx': {
            'height': 10,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'delegate_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '0'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/cast-vote': {
            'tx_hash': 'vote-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/vote-tx': {
            'height': 11,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'cast_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '1,2'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/shares': {'status': 'queued'},
        }),
    );
    final recoveryApi = _MutableVotingRecoveryApi();
    final rust = _VotingStatusRustApi(recoveryApi);
    final container = _statusContainer(
      http: http,
      accountOverride: _HardwareAccountNotifier.new,
      activeAccountUuid: () async => 'hardware-1',
      accountIsHardware: true,
      hardwareAccountUuids: const {'hardware-1'},
      recoveryApi: recoveryApi,
      rust: rust,
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container
        .read(
          votingDraftProvider(
            const VotingSessionKey(
              roundId: _roundId,
              accountUuid: 'hardware-1',
            ),
          ).notifier,
        )
        .setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(keystoneScanResult: const [3]),
      ),
    );
    await _pumpUntilFound(tester, find.text('Sign 1 voting bundle'));

    expect(find.text('Sign 1 voting bundle'), findsOneWidget);
    expect(find.text('One Keystone approval'), findsOneWidget);
    expect(_RustApiFake.lastEncodedBatchMessageCount, 1);
    expect(_RustApiFake.lastMaxFragmentLength, BigInt.from(140));
    expect(find.text('Bundle 1 of 1 memo'), findsOneWidget);
    expect(find.textContaining('Amount: 0.00000100 ZEC'), findsOneWidget);
    expect(find.text('Scan signature'), findsOneWidget);
    await tester.pump();
    expect(find.text('Scanning issues?'), findsOneWidget);
    expect(find.text('Software account required'), findsNothing);
    final router = GoRouter.of(tester.element(find.byType(VotingStatusView)));
    final routesBefore =
        router.routerDelegate.currentConfiguration.matches.length;
    final scan = tester
        .widget<AppButton>(find.byKey(const ValueKey('voting_scan_signature')))
        .onPressed!;
    scan();
    scan();
    await tester.pumpAndSettle();

    expect(find.text('keystone scan route'), findsOneWidget);
    expect(
      router.routerDelegate.currentConfiguration.matches.length,
      routesBefore + 1,
    );
    await tester.tap(find.text('Return Signature'));
    await _pumpUntilFound(tester, find.text('submission confirmed route'));

    expect(find.text('submission confirmed route'), findsOneWidget);
    expect(rust.chainDelegationAdvanceCalls, 1);
    expect(rust.sessionBallotIntents.toSet(), {'1:false:0', '2:true:null'});
  });

  testWidgets(
    'Ledger rebuilds the rejected bundle and surfaces a second device refusal',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final recovery = _MutableVotingRecoveryApi()
        ..state = _recoveryState(bundleCount: 1);
      final rust = _VotingStatusRustApi(recovery);
      final second = Completer<List<LedgerVotingSignature>>();
      final sent = <List<int>>[];
      var repairs = 0;
      final container = _statusContainer(
        accountOverride: _LedgerAccountNotifier.new,
        activeAccountUuid: () async => 'ledger-1',
        accountIsHardware: true,
        hardwareAccountUuids: const {'ledger-1'},
        recoveryApi: recovery,
        rust: rust,
        hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
        overrides: [
          ledgerVotingPcztSignerProvider.overrideWithValue((
            account,
            pczt,
          ) async {
            expect(account, 'ledger-1');
            sent.add(List.of(pczt));
            if (sent.length == 1) {
              throw const LedgerIronwoodDataRejected(
                'ledger_status_6a80: rejected',
              );
            }
            return second.future;
          }),
          recoverRejectedLedgerDelegationProvider.overrideWithValue(({
            required ctx,
            required storedHotkeySecret,
            required bundleIndex,
            required rejectedSighash,
          }) async {
            repairs++;
            expect(bundleIndex, 0);
            expect(rejectedSighash, [3]);
            final original = await rust._buildKeystoneDelegationRequest(
              ctx: ctx,
              storedHotkeySecret: storedHotkeySecret,
              bundleIndex: bundleIndex,
            );
            return rust_delegate.KeystoneSigningRequest(
              pcztBytes: Uint8List.fromList([4]),
              redactedPcztBytes: Uint8List.fromList([7]),
              pcztSighash: Uint8List.fromList([8]),
              rk: original.rk,
              actionIndex: original.actionIndex,
              displayMemo: original.displayMemo,
              eligibleWeightZatoshi: original.eligibleWeightZatoshi,
              delegatedWeightZatoshi: original.delegatedWeightZatoshi,
              bundleCount: original.bundleCount,
              bundleIndex: original.bundleIndex,
            );
          }),
        ],
      );
      addTearDown(container.dispose);
      const key = VotingSessionKey(roundId: _roundId, accountUuid: 'ledger-1');
      container.read(votingDraftProvider(key).notifier).setChoice(1, 0);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _statusHarness(withPlatformProgressBuilder: true),
        ),
      );
      await _pumpUntilFound(
        tester,
        find.text(
          'Your vote request was rebuilt for compatibility with the live vote. Review it again on your Ledger.',
        ),
        attempts: 100,
      );
      expect(sent, [
        [2, 0],
        [7],
      ]);
      second.completeError(
        const LedgerIronwoodDataRejected('ledger_status_6a80: rejected'),
      );
      await tester.pumpAndSettle();
      expect(repairs, 1);
      expect(sent, hasLength(2));
      expect(rust.storedKeystoneSignatures, isEmpty);
    },
  );

  for (final (repairError, retryable) in [
    (TimeoutException('Snapshot request timed out'), true),
    (
      const rust_wire.VotingErrorView(
        kind: rust_wire.VotingErrorKindView.internal,
        retryable: true,
        message: 'Snapshot request timed out',
      ),
      true,
    ),
    (
      const rust_wire.VotingErrorView(
        kind: rust_wire.VotingErrorKindView.invalidInput,
        retryable: false,
        message: 'Request already repaired',
      ),
      false,
    ),
  ]) {
    testWidgets(
      'Ledger repair error ${repairError.runtimeType} offers Retry: $retryable',
      (tester) async {
        final recovery = _MutableVotingRecoveryApi()
          ..state = _recoveryState(bundleCount: 1);
        final rust = _VotingStatusRustApi(recovery);
        var repairs = 0;
        final container = _statusContainer(
          accountOverride: _LedgerAccountNotifier.new,
          activeAccountUuid: () async => 'ledger-1',
          accountIsHardware: true,
          hardwareAccountUuids: const {'ledger-1'},
          recoveryApi: recovery,
          rust: rust,
          hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
          overrides: [
            ledgerVotingPcztSignerProvider.overrideWithValue(
              (_, _) async => throw const LedgerIronwoodDataRejected(
                'ledger_status_6a80: rejected',
              ),
            ),
            recoverRejectedLedgerDelegationProvider.overrideWithValue(({
              required ctx,
              required storedHotkeySecret,
              required bundleIndex,
              required rejectedSighash,
            }) async {
              expect(bundleIndex, 0);
              expect(rejectedSighash, [3]);
              repairs++;
              throw repairError;
            }),
          ],
        );
        addTearDown(container.dispose);
        const key = VotingSessionKey(
          roundId: _roundId,
          accountUuid: 'ledger-1',
        );
        container.read(votingDraftProvider(key).notifier).setChoice(1, 0);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _statusHarness(withPlatformProgressBuilder: true),
          ),
        );
        final message = find.textContaining(
          retryable ? 'Snapshot request timed out' : 'Request already repaired',
        );
        final details = find.text(testL10n.commonShowDetails);
        await _pumpUntilFound(tester, details, attempts: 100);
        expect(repairs, 1);
        expect(find.text('Retry'), retryable ? findsOneWidget : findsNothing);
        if (retryable) {
          await tester.tap(find.text('Retry'));
          await _pumpUntilCondition(tester, () => repairs == 2, attempts: 100);
          await tester.pumpAndSettle();
          expect(find.text('Retry'), findsOneWidget);
        }
        // On mobile the details open in a sheet that covers the Retry button.
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(message, findsOneWidget);
        expect(rust.storedKeystoneSignatures, isEmpty);
      },
    );
  }

  testWidgets(
    'Ledger voting persists sequential bundles and ignores a late cancelled result',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      final recoveryApi = _MutableVotingRecoveryApi()
        ..state = _recoveryState(bundleCount: 2);
      final rust = _VotingStatusRustApi(
        recoveryApi,
        bundleCount: 2,
        eligibilityWeightZatoshi: BigInt.from(200),
        setupWeightPerBundle: BigInt.from(100),
      );
      final lateSecondSignature = Completer<List<LedgerVotingSignature>>();
      final signedPczts = <List<int>>[];
      var cancelCalls = 0;
      final container = _statusContainer(
        accountOverride: _LedgerAccountNotifier.new,
        activeAccountUuid: () async => 'ledger-1',
        accountIsHardware: true,
        hardwareAccountUuids: const {'ledger-1'},
        recoveryApi: recoveryApi,
        rust: rust,
        hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
        overrides: [
          ledgerVotingPcztSignerProvider.overrideWithValue((
            _,
            pcztBytes,
          ) async {
            signedPczts.add(List<int>.from(pcztBytes));
            if (signedPczts.length == 2) {
              return lateSecondSignature.future;
            }
            return [
              LedgerVotingSignature(
                pool: 1,
                actionIndex: 0,
                signature: List<int>.filled(64, signedPczts.length),
              ),
            ];
          }),
          ledgerOperationCancellerProvider.overrideWithValue(() async {
            cancelCalls++;
          }),
        ],
      );
      addTearDown(container.dispose);
      const ledgerKey = VotingSessionKey(
        roundId: _roundId,
        accountUuid: 'ledger-1',
      );
      container.read(votingDraftProvider(ledgerKey).notifier).setChoice(1, 0);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: _statusHarness(withPlatformProgressBuilder: true),
        ),
      );
      await _pumpUntilFound(tester, find.text('Bundle 2 of 2'), attempts: 100);

      expect(
        find.byKey(const ValueKey('ledger_voting_signing_panel')),
        findsOneWidget,
      );
      expect(find.text('Voting with Ledger'), findsOneWidget);
      expect(
        container.read(externalActionGuardProvider).activeHoldCount,
        greaterThan(0),
      );
      expect(find.text('Preparing voting delegation'), findsOneWidget);
      expect(find.text('Signing with Keystone'), findsNothing);
      expect(find.text('Signing with Ledger'), findsOneWidget);
      expect(find.text('platform submission progress'), findsNothing);
      expect(find.textContaining('Amount: 0.00000100 ZEC'), findsOneWidget);
      expect(find.textContaining('may not display'), findsOneWidget);
      expect(find.text('Scan signature'), findsNothing);
      expect(rust.storedKeystoneSignatures.keys, {0});
      expect(signedPczts, [
        [2, 0],
        [2, 1],
      ]);

      await tester.tap(find.byKey(const ValueKey('ledger_voting_cancel')));
      await tester.pump();
      expect(cancelCalls, 1);
      expect(
        find.text('Ledger voting approval was cancelled.'),
        findsOneWidget,
      );

      lateSecondSignature.complete([
        LedgerVotingSignature(
          pool: 1,
          actionIndex: 0,
          signature: List<int>.filled(64, 2),
        ),
      ]);
      await tester.pump();
      expect(rust.storedKeystoneSignatures.keys, {0});

      await tester.tap(find.text('Retry'));
      await _pumpUntilCondition(
        tester,
        () => rust.storedKeystoneSignatures.length == 2,
        attempts: 100,
      );
      expect(rust.storedKeystoneSignatures.keys, {0, 1});
      expect(signedPczts, [
        [2, 0],
        [2, 1],
        [2, 1],
      ]);
    },
  );

  for (final (error, message, retryable) in const [
    (
      'ledger_status_6985: Ledger request was rejected or the PCZT was not finalized',
      'The vote signature was rejected on your Ledger. Retry to sign again.',
      true,
    ),
    (
      'ledger_status_6a80: Ledger rejected the PCZT data or key path',
      'Your Ledger couldn’t accept this vote request. Your vote was not signed.',
      false,
    ),
    (
      'ledger_capacity: voting PCZT exceeds the Ledger action limit',
      'This vote is too large for your Ledger to sign.',
      false,
    ),
  ]) {
    testWidgets(
      'Ledger voting failure ${error.split(':').first} hides its code',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1512, 982));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final recovery = _MutableVotingRecoveryApi()..state = _recoveryState();
        final container = _statusContainer(
          accountOverride: _LedgerAccountNotifier.new,
          activeAccountUuid: () async => 'ledger-1',
          accountIsHardware: true,
          hardwareAccountUuids: const {'ledger-1'},
          recoveryApi: recovery,
          rust: _VotingStatusRustApi(recovery),
          hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
          overrides: [
            ledgerVotingPcztSignerProvider.overrideWithValue(
              (_, _) async => throw StateError(error),
            ),
            ledgerOperationCancellerProvider.overrideWithValue(() async {}),
          ],
        );
        addTearDown(container.dispose);
        const key = VotingSessionKey(
          roundId: _roundId,
          accountUuid: 'ledger-1',
        );
        container.read(votingDraftProvider(key).notifier).setChoice(1, 0);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: _statusHarness(),
          ),
        );
        await _pumpUntilFound(tester, find.text(message), attempts: 100);

        expect(find.text(message), findsOneWidget);
        expect(find.textContaining('ledger_'), findsNothing);
        final job = container.read(votingSubmissionJobProvider(key));
        expect(job.status, VotingSubmissionJobStatus.error);
        expect(job.retryable, retryable);
        expect(find.text('Retry'), retryable ? findsOneWidget : findsNothing);
        expect(
          find.byKey(const ValueKey('voting_status_clear_submission_error')),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets('hardware status screen can skip unsigned Keystone bundles', (
    tester,
  ) async {
    _RustApiFake.maxBatchMessages = 1;
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      _RustApiFake.maxBatchMessages = 40;
      await tester.binding.setSurfaceSize(null);
    });

    final round = _roundStatusJson()
      ..['proposals'] = [
        _proposalJson(1, 'First proposal', ['Yes', 'No']),
        _proposalJson(2, 'Second proposal', ['Aye', 'Nay', 'Abstain']),
      ];
    final http = FakeVotingHttpClient(
      responses: _votingHttpResponses()
        ..['/shielded-vote/v1/round/$_roundId'] = {'round': round}
        ..addAll({
          '/shielded-vote/v1/delegate-vote': {
            'tx_hash': 'delegation-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/delegation-tx': {
            'height': 10,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'delegate_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '0'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/cast-vote': {
            'tx_hash': 'vote-tx',
            'code': 0,
            'log': '',
          },
          '/shielded-vote/v1/tx/vote-tx': {
            'height': 11,
            'code': 0,
            'log': '',
            'events': [
              {
                'type': 'cast_vote',
                'attributes': [
                  {'key': 'leaf_index', 'value': '1,2'},
                  {'key': 'vote_round_id', 'value': _roundId},
                ],
              },
            ],
          },
          '/shielded-vote/v1/shares': {'status': 'queued'},
        }),
    );
    final recoveryApi = _MutableVotingRecoveryApi()
      ..state = _recoveryState(bundleCount: 2);
    final rust = _VotingStatusRustApi(
      recoveryApi,
      bundleCount: 2,
      eligibilityWeightZatoshi: BigInt.from(200),
      setupWeightPerBundle: BigInt.from(100),
    );
    final container = _statusContainer(
      http: http,
      accountOverride: _HardwareAccountNotifier.new,
      activeAccountUuid: () async => 'hardware-1',
      accountIsHardware: true,
      hardwareAccountUuids: const {'hardware-1'},
      recoveryApi: recoveryApi,
      rust: rust,
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container
        .read(
          votingDraftProvider(
            const VotingSessionKey(
              roundId: _roundId,
              accountUuid: 'hardware-1',
            ),
          ).notifier,
        )
        .setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: _statusHarness(keystoneScanResult: const [3]),
      ),
    );
    await _pumpUntilFound(tester, find.text('Sign 1 voting bundle'));
    expect(find.text('This QR signs 1 of 2 remaining bundles'), findsOneWidget);
    expect(find.text('Bundle 1 of 2 memo'), findsOneWidget);
    expect(find.text('Bundle 2 of 2 memo'), findsNothing);
    expect(find.text('1 / 2'), findsNothing);

    await tester.tap(find.text('Scan signature'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Return Signature'));
    await _pumpUntilFound(
      tester,
      find.text('Skip and use signed bundles only'),
    );

    expect(find.text('Sign 1 voting bundle'), findsWidgets);
    expect(find.text('One Keystone approval'), findsOneWidget);
    expect(find.text('Bundle 1 of 2 memo'), findsNothing);
    expect(find.text('Bundle 2 of 2 memo'), findsOneWidget);
    expect(find.text('2 / 2'), findsNothing);
    expect(find.text('Skip and use signed bundles only'), findsOneWidget);

    await tester.tap(find.text('Skip and use signed bundles only'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Use signed bundles only?'), findsOneWidget);

    await tester.tap(find.text('Skip bundles'));
    await _pumpUntilFound(tester, find.text('submission confirmed route'));

    expect(find.text('submission confirmed route'), findsOneWidget);
    const key = VotingSessionKey(roundId: _roundId, accountUuid: 'hardware-1');
    final submissionState = container
        .read(votingSubmissionSessionProvider(key))
        .value;
    expect(submissionState?.eligibleWeightZatoshi, BigInt.from(100));
    expect(rust.chainDelegationAdvanceCalls, 1);
    expect(rust.sessionBallotIntents.toSet(), {'1:false:0', '2:true:null'});
  });

  testWidgets('hardware status screen pages one memo for a large batch', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1152, 768));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final recoveryApi = _MutableVotingRecoveryApi()
      ..state = _recoveryState(bundleCount: 50);
    final container = _statusContainer(
      accountOverride: _HardwareAccountNotifier.new,
      activeAccountUuid: () async => 'hardware-1',
      accountIsHardware: true,
      hardwareAccountUuids: const {'hardware-1'},
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(
        recoveryApi,
        bundleCount: 50,
        keystoneMemoZecByBundle: const {
          0: '0.00000100',
          1: '0.00000200',
          39: '0.00004000',
        },
      ),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container
        .read(
          votingDraftProvider(
            const VotingSessionKey(
              roundId: _roundId,
              accountUuid: 'hardware-1',
            ),
          ).notifier,
        )
        .setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await _pumpUntilFound(tester, find.text('Sign 40 voting bundles'));

    expect(tester.takeException(), isNull);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.text('Sign 40 voting bundles'), findsOneWidget);
    expect(
      find.text('This QR signs 40 of 50 remaining bundles'),
      findsOneWidget,
    );
    expect(find.text('One Keystone approval'), findsNothing);
    expect(_RustApiFake.lastEncodedBatchMessageCount, 40);
    expect(_RustApiFake.lastMaxFragmentLength, BigInt.from(140));
    expect(find.text('Bundle 1 of 50 memo'), findsOneWidget);
    expect(find.text('Bundle 2 of 50 memo'), findsNothing);
    expect(find.textContaining('Amount: 0.00000100 ZEC'), findsOneWidget);
    expect(find.textContaining('Amount: 0.00000200 ZEC'), findsNothing);
    expect(
      find.byKey(const ValueKey('keystone_memo_previous')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('keystone_memo_next')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('keystone_memo_previous')));
    await tester.pump();
    expect(find.text('Bundle 1 of 50 memo'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('keystone_memo_next')));
    await tester.pump();
    expect(find.text('Bundle 1 of 50 memo'), findsNothing);
    expect(find.text('Bundle 2 of 50 memo'), findsOneWidget);
    expect(find.textContaining('Amount: 0.00000100 ZEC'), findsNothing);
    expect(find.textContaining('Amount: 0.00000200 ZEC'), findsOneWidget);

    for (var index = 2; index < 40; index++) {
      await tester.tap(find.byKey(const ValueKey('keystone_memo_next')));
      await tester.pump();
    }
    expect(find.text('Bundle 40 of 50 memo'), findsOneWidget);
    expect(find.textContaining('Amount: 0.00004000 ZEC'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('keystone_memo_next')));
    await tester.pump();
    expect(find.text('Bundle 40 of 50 memo'), findsOneWidget);
  });

  testWidgets('hardware status screen shows retry when Keystone QR fails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      _RustApiFake.failBatchEncoding = false;
      await tester.binding.setSurfaceSize(null);
    });
    _RustApiFake.failBatchEncoding = true;

    final recoveryApi = _MutableVotingRecoveryApi();
    final container = _statusContainer(
      accountOverride: _HardwareAccountNotifier.new,
      activeAccountUuid: () async => 'hardware-1',
      accountIsHardware: true,
      hardwareAccountUuids: const {'hardware-1'},
      recoveryApi: recoveryApi,
      rust: _VotingStatusRustApi(recoveryApi),
      hotkeyStore: const _FakeVotingHotkeyStore([9, 9, 9]),
    );
    addTearDown(container.dispose);
    container
        .read(
          votingDraftProvider(
            const VotingSessionKey(
              roundId: _roundId,
              accountUuid: 'hardware-1',
            ),
          ).notifier,
        )
        .setChoice(1, 0);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: _statusHarness()),
    );
    await _pumpUntilFound(
      tester,
      find.textContaining('Failed to prepare Keystone voting QR'),
    );

    expect(
      find.textContaining('Failed to prepare Keystone voting QR'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Scan signature'), findsNothing);
  });
}

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int attempts = 50,
}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
  expect(finder, findsWidgets, reason: 'Timed out waiting for $finder.');
}

Future<void> _pumpUntilCondition(
  WidgetTester tester,
  bool Function() condition, {
  int attempts = 50,
}) async {
  for (var i = 0; i < attempts; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) return;
  }
}

AppButton _reviewAnswersButton(WidgetTester tester) {
  return tester.widget<AppButton>(
    find.descendant(
      of: find.byKey(const ValueKey('voting_review_answers_button')),
      matching: find.byType(AppButton),
    ),
  );
}

ProviderContainer _statusContainer({
  FakeVotingParticipationClient? participationClient,
  VotingWalletSyncReadinessChecker? syncChecker,
  FakeVotingHttpClient? http,
  AccountNotifier Function()? accountOverride,
  Future<String?> Function()? activeAccountUuid,
  bool accountIsHardware = false,
  Set<String>? hardwareAccountUuids,
  VotingRecoveryApi? recoveryApi,
  VotingRustApi? rust,
  VotingHotkeyStore? hotkeyStore,
  VotingDraftPersistence? draftPersistence,
  List<Override> overrides = const [],
}) {
  final effectiveHttp =
      http ?? FakeVotingHttpClient(responses: _votingHttpResponses());
  // Helper requests are made by the crate in production; point the fake at the
  // test transport so these tests can still observe them.
  if (rust is _VotingStatusRustApi) rust.helperTransport = effectiveHttp;
  final effectiveHardwareAccountUuids =
      hardwareAccountUuids ??
      (accountIsHardware ? {'account-1', 'hardware-1'} : <String>{});
  return ProviderContainer(
    overrides: [
      // Keep the endpoint polling timer out of these offline voting fixtures.
      postQuantumRuntimeActiveProvider.overrideWith((_) async => false),
      votingHomeCacheStoreProvider.overrideWithValue(
        MemoryVotingHomeCacheStore(),
      ),
      votingParticipationClientProvider.overrideWithValue(
        participationClient ?? FakeVotingParticipationClient(),
      ),
      appBootstrapProvider.overrideWithValue(_bootstrap),
      syncProvider.overrideWith(_NoopSyncNotifier.new),
      if (accountOverride != null)
        accountProvider.overrideWith(accountOverride),
      votingConfigSourceStoreProvider.overrideWithValue(
        _FakeVotingConfigSourceStore(),
      ),
      votingHttpClientProvider.overrideWithValue(effectiveHttp),
      votingConfigLoaderProvider.overrideWithValue(
        VotingConfigLoader(
          httpClient: effectiveHttp,
          sourceUrl: 'https://voting.example/static-voting-config.json',
          resolveStaticVotingConfig:
              ({required String source, required List<int> staticBytes}) async {
                return const [
                  'https://voting.example/dynamic-voting-config.json',
                ];
              },
          resolveVotingConfigFromAttempts:
              ({
                required String source,
                required List<int> staticBytes,
                required List<rust_api.ApiDynamicConfigAttempt> attempts,
                rust_config.ResolvedVotingConfig? previous,
              }) async {
                return rust_api.VotingConfigResolution(
                  config: rust_config.ResolvedVotingConfig(
                    sourceFingerprint: 'test-source-fingerprint',
                    trustedKeyFingerprint: 'test-trusted-key-fingerprint',
                    dynamicConfigFingerprint: 'test-dynamic-config-fingerprint',
                    voteServers: [
                      rust_config.ServiceEndpoint(
                        url: 'https://voting.example',
                        label: 'vote-primary',
                      ),
                      rust_config.ServiceEndpoint(
                        url: 'https://voting-b.example',
                        label: 'vote-secondary',
                      ),
                    ],
                    pirEndpoints: [
                      rust_config.ServiceEndpoint(
                        url: 'https://pir.example',
                        label: 'pir-primary',
                      ),
                    ],
                    pirLayout: const rust_config.PirLayout(
                      pirDepth: 19,
                      tier0Layers: 12,
                      tier1Layers: 7,
                      polyLen: 4096,
                    ),
                    supportedVersions: rust_config.SupportedVersions(
                      pir: ['2.0'],
                      voteProtocol: '2.0',
                      tally: '2.0',
                      voteServer: '2.0',
                    ),
                    authenticatedRounds: [
                      rust_config.AuthenticatedRound(
                        roundId: _roundId,
                        eaPk: base64Decode(_bytes1x32Base64),
                      ),
                    ],
                    skippedRoundIds: [],
                    conditions: [],
                  ),
                  switchKind: rust_config.ConfigSwitchKind.initialLoad,
                  skippedMirrors: const [],
                );
              },
        ),
      ),
      votingWalletDbPathProvider.overrideWithValue(() async => 'wallet.db'),
      votingActiveAccountUuidProvider.overrideWithValue(
        activeAccountUuid ?? () async => 'account-1',
      ),
      votingAccountIsHardwareProvider.overrideWithValue(
        (uuid) async => effectiveHardwareAccountUuids.contains(uuid),
      ),
      votingReadyRpcEndpointProvider.overrideWith(
        (ref) =>
            () async => ref.read(votingRpcEndpointConfigProvider),
      ),
      votingRpcEndpointConfigProvider.overrideWithValue(
        const RpcEndpointConfig(
          networkName: 'main',
          lightwalletdUrl: 'https://lightwalletd.example:443',
        ),
      ),
      votingRecoveryServiceProvider.overrideWithValue(
        VotingRecoveryService(api: recoveryApi ?? _FakeVotingRecoveryApi()),
      ),
      votingDraftPersistenceProvider.overrideWithValue(
        draftPersistence ?? _MemoryVotingDraftPersistence(),
      ),
      votingPirResolverProvider.overrideWithValue(
        const _MatchedPirSnapshotResolver(),
      ),
      votingRustApiProvider.overrideWithValue(rust ?? _NoopVotingRustApi()),
      votingWalletSyncReadinessCheckerProvider.overrideWithValue(
        syncChecker ?? _FakeVotingWalletSyncReadinessChecker(),
      ),
      votingWalletSyncStarterProvider.overrideWithValue(() {}),
      votingWalletSyncPollIntervalProvider.overrideWithValue(Duration.zero),
      if (hotkeyStore != null)
        votingHotkeyStoreProvider.overrideWithValue(hotkeyStore),
      ...overrides,
    ],
  );
}

GoRouter _mobileProposalRouter() {
  return GoRouter(
    initialLocation: '/voting',
    routes: [
      GoRoute(path: '/voting', builder: (_, _) => const Text('voting route')),
      GoRoute(
        path: '/voting/poll/:roundId',
        builder: (_, state) => MobileVotingProposalDetailScreen(
          roundId: state.pathParameters['roundId']!,
        ),
      ),
      GoRoute(
        path: '/voting/poll/:roundId/review',
        builder: (_, state) =>
            MobileVotingReviewScreen(roundId: state.pathParameters['roundId']!),
      ),
    ],
  );
}

Widget _mobileProposalApp(GoRouter router) {
  return MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    routerConfig: router,
    builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  );
}

Widget _statusHarness({
  List<int>? keystoneScanResult,
  String? initialLocation,
  bool withPlatformProgressBuilder = false,
}) {
  final router = GoRouter(
    initialLocation: initialLocation ?? '/voting/poll/$_roundId/status',
    routes: [
      GoRoute(
        path: '/voting/poll/:roundId/status',
        builder: (_, state) {
          final roundId = state.pathParameters['roundId']!;
          final accountUuid = state.uri.queryParameters['account'];
          if (withPlatformProgressBuilder) {
            return VotingStatusView(
              roundId: roundId,
              accountUuid: accountUuid,
              submissionProgressBuilder: (_, _) =>
                  const Text('platform submission progress'),
            );
          }
          return VotingStatusScreen(roundId: roundId, accountUuid: accountUuid);
        },
      ),
      GoRoute(
        path: '/voting/poll/:roundId/submitted',
        builder: (_, _) => const Text('submission confirmed route'),
      ),
      GoRoute(
        path: '/voting/keystone/scan',
        builder: (_, _) =>
            _ScanReturnScreen(result: keystoneScanResult ?? const [3]),
      ),
      GoRoute(path: '/voting', builder: (_, _) => const Text('voting route')),
      GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      GoRoute(path: '/send', builder: (_, _) => const Text('send route')),
      GoRoute(path: '/receive', builder: (_, _) => const Text('receive route')),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const Text('activity route'),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Text('settings route'),
      ),
    ],
  );

  return MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    routerConfig: router,
    builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  );
}

Widget _proposalHarness({String? initialLocation}) {
  final router = GoRouter(
    observers: [RouteOwnedNavigationObserver()],
    initialLocation: initialLocation ?? '/voting/poll/$_roundId',
    routes: [
      GoRoute(
        path: '/voting/poll/:roundId',
        builder: (_, state) => kAppFormFactor == AppFormFactor.mobile
            ? MobileVotingProposalDetailScreen(
                roundId: state.pathParameters['roundId']!,
              )
            : VotingProposalDetailScreen(
                roundId: state.pathParameters['roundId']!,
              ),
      ),
      GoRoute(
        path: '/voting/poll/:roundId/review',
        builder: (_, state) => kAppFormFactor == AppFormFactor.mobile
            ? MobileVotingReviewScreen(
                roundId: state.pathParameters['roundId']!,
              )
            : VotingReviewScreen(roundId: state.pathParameters['roundId']!),
      ),
      GoRoute(
        path: '/voting/poll/:roundId/status',
        builder: (_, state) => Text(
          'status account: ${state.uri.queryParameters['account'] ?? ''}',
        ),
      ),
      GoRoute(
        path: '/voting/poll/:roundId/results',
        builder: (_, _) => const Text('results route'),
      ),
      GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      GoRoute(path: '/send', builder: (_, _) => const Text('send route')),
      GoRoute(path: '/receive', builder: (_, _) => const Text('receive route')),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const Text('activity route'),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Text('settings route'),
      ),
    ],
  );

  return MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    routerConfig: router,
    builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  );
}

Widget _submissionHarness({Widget votingRoute = const Text('voting route')}) {
  final router = GoRouter(
    initialLocation: '/voting/poll/$_roundId/submitted',
    routes: [
      GoRoute(
        path: '/voting/poll/:roundId/submitted',
        builder: (_, state) => VotingSubmissionConfirmationScreen(
          roundId: state.pathParameters['roundId']!,
        ),
      ),
      GoRoute(path: '/voting', builder: (_, _) => votingRoute),
      GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      GoRoute(path: '/send', builder: (_, _) => const Text('send route')),
      GoRoute(path: '/receive', builder: (_, _) => const Text('receive route')),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const Text('activity route'),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Text('settings route'),
      ),
    ],
  );

  return MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    routerConfig: router,
    builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  );
}

Widget _resultsHarness({String? initialLocation}) {
  final router = GoRouter(
    initialLocation: initialLocation ?? '/voting/poll/$_roundId/results',
    routes: [
      GoRoute(
        path: '/voting/poll/:roundId/results',
        builder: (_, state) =>
            VotingResultsScreen(roundId: state.pathParameters['roundId']!),
      ),
      GoRoute(path: '/home', builder: (_, _) => const Text('home route')),
      GoRoute(path: '/send', builder: (_, _) => const Text('send route')),
      GoRoute(path: '/receive', builder: (_, _) => const Text('receive route')),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const Text('activity route'),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Text('settings route'),
      ),
    ],
  );

  return MaterialApp.router(
    localizationsDelegates: appLocalizationsDelegates,
    routerConfig: router,
    builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
  );
}

class _ScanReturnScreen extends StatelessWidget {
  const _ScanReturnScreen({required this.result});

  final List<int> result;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('keystone scan route'),
          TextButton(
            onPressed: () => context.pop<List<int>>(result),
            child: const Text('Return Signature'),
          ),
        ],
      ),
    );
  }
}

final _bootstrap = AppBootstrapState(
  initialLocation: '/voting/poll/$_roundId/status',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Account 1',
        order: 0,
        isSeedAnchor: true,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: 'u1votingstatusaddress',
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

Map<String, Object> _votingHttpResponses() => {
  'https://voting.example/static-voting-config.json': _staticConfigJson(),
  'https://voting.example/dynamic-voting-config.json': _dynamicConfigJson(),
  '/shielded-vote/v1/round/$_roundId': {'round': _roundStatusJson()},
  '/shielded-vote/v1/delegate-vote': {
    'tx_hash': 'delegation-tx',
    'code': 0,
    'log': '',
  },
  '/shielded-vote/v1/tx/delegation-tx': {
    'height': 11,
    'code': 0,
    'log': '',
    'events': [
      {
        'type': 'delegate_vote',
        'attributes': [
          {'key': 'leaf_index', 'value': '1'},
          {'key': 'vote_round_id', 'value': _roundId},
        ],
      },
    ],
  },
  '/shielded-vote/v1/cast-vote': {'tx_hash': 'vote-tx', 'code': 0, 'log': ''},
  '/shielded-vote/v1/tx/vote-tx': {
    'height': 11,
    'code': 0,
    'log': '',
    'events': [
      {
        'type': 'cast_vote',
        'attributes': [
          {'key': 'leaf_index', 'value': '1,2'},
          {'key': 'vote_round_id', 'value': _roundId},
        ],
      },
    ],
  },
  '/shielded-vote/v1/shares': {'status': 'queued'},
  'https://voting.example/shielded-vote/v1/share-status/$_roundId/$_shareIdOne':
      {'status': 'confirmed'},
  'https://voting-b.example/shielded-vote/v1/share-status/$_roundId/$_shareIdOne':
      {'status': 'confirmed'},
};

int _tallyRequestCount(FakeVotingHttpClient http, [String? roundId]) {
  final targetRoundId = roundId ?? _roundId;
  return http.requests
      .where(
        (request) => request.uri.path.endsWith('/tally-results/$targetRoundId'),
      )
      .length;
}

const _roundId =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _unauthenticatedRoundId =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _draftKey = VotingSessionKey(roundId: _roundId, accountUuid: 'account-1');
const _bytes1x32Base64 = 'AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=';
const _bytes2x32Base64 = 'AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=';
const _bytes3x32Base64 = 'AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM=';
const _shareIdOne =
    '0101010101010101010101010101010101010101010101010101010101010101';
const _bytes12x64Base64 =
    'DAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDA==';

Map<String, dynamic> _staticConfigJson() => {
  'static_config_version': 1,
  'dynamic_config_url': 'https://voting.example/dynamic-voting-config.json',
  'trusted_keys': [
    {'key_id': 'demo', 'alg': 'ed25519', 'pubkey': _bytes1x32Base64},
  ],
};

Map<String, dynamic> _dynamicConfigJson() => {
  'config_version': 1,
  'vote_servers': [
    {'url': 'https://voting.example', 'label': 'primary'},
  ],
  'pir_endpoints': [
    {'url': 'https://pir.example', 'label': 'pir'},
  ],
  'supported_versions': {
    'pir': ['v0'],
    'vote_protocol': 'v0',
    'tally': 'v0',
    'vote_server': 'v1',
  },
  'rounds': {
    _roundId: {
      'auth_version': 1,
      'ea_pk': _bytes1x32Base64,
      'signatures': [
        {'key_id': 'demo', 'alg': 'ed25519', 'sig': _bytes12x64Base64},
      ],
    },
  },
};

Map<String, dynamic> _roundStatusJson() => {
  'vote_round_id': _roundId,
  'round_id': _roundId,
  'title': 'Poll',
  'status': 'active',
  'vote_end_time': 4102444800,
  'snapshot_height': 123,
  'ea_pk': _bytes1x32Base64,
  'nc_root': _bytes2x32Base64,
  'nullifier_imt_root': _bytes3x32Base64,
  'proposals': [
    _proposalJson(1, 'First proposal', ['Yes', 'No']),
  ],
};

Map<String, dynamic> _proposalJson(
  int id,
  String title,
  List<String> options,
) => {
  'id': id,
  'title': title,
  'options': [
    for (var index = 0; index < options.length; index++)
      {'index': index, 'label': options[index]},
  ],
};

FakeRoundRecoveryState _recoveryState({
  int bundleCount = 1,
  List<FakeDelegationRecovery> delegationWorkflows = const [],
  List<FakeDelegationRecovery> delegationTxHashes = const [],
  List<FakeVoteRecovery> votes = const [],
  List<FakeVoteRecovery> voteWorkflows = const [],
  List<FakeVoteRecovery> voteTxHashes = const [],
  List<FakeCommitmentBundle> commitmentBundles = const [],
  List<FakeShareWorkflowRecovery> shareWorkflows = const [],
  List<FakeShareDelegationRecord> shareDelegations = const [],
  List<FakeShareDelegationRecord> unconfirmedShareDelegations = const [],
}) {
  final delegationByBundle = <int, FakeDelegationRecovery>{
    for (final record in delegationWorkflows)
      record.bundleIndex: FakeDelegationRecovery(
        bundleIndex: record.bundleIndex,
        phase: record.phase,
        txHash: record.txHash,
        vanLeafPosition: record.vanLeafPosition,
      ),
  };
  for (final record in delegationTxHashes) {
    delegationByBundle[record.bundleIndex] = FakeDelegationRecovery(
      bundleIndex: record.bundleIndex,
      phase: rust_wire.WorkflowPhaseView.submittedDelegation,
      txHash: record.txHash,
      vanLeafPosition: null,
    );
  }

  final votesByKey = <String, FakeVoteRecovery>{
    for (final record in votes)
      '${record.bundleIndex}:${record.proposalId}': record,
    for (final record in voteWorkflows)
      '${record.bundleIndex}:${record.proposalId}': FakeVoteRecovery(
        bundleIndex: record.bundleIndex,
        proposalId: record.proposalId,
        choice: 0,
        phase: record.phase,
        txHash: record.txHash,
        vcTreePosition: record.vcTreePosition,
        hasCommitmentBundle: record.hasCommitmentBundle,
      ),
  };
  for (final record in voteTxHashes) {
    final key = '${record.bundleIndex}:${record.proposalId}';
    final current = votesByKey[key];
    votesByKey[key] = FakeVoteRecovery(
      bundleIndex: record.bundleIndex,
      proposalId: record.proposalId,
      choice: current?.choice ?? 0,
      phase: current?.phase ?? rust_wire.WorkflowPhaseView.submittedVote,
      txHash: record.txHash,
      vcTreePosition: current?.vcTreePosition,
      hasCommitmentBundle: current?.hasCommitmentBundle ?? false,
    );
  }

  return FakeRoundRecoveryState(
    roundId: _roundId,
    bundleCount: bundleCount,
    delegation: delegationByBundle.values.toList(),
    votes: votesByKey.values.toList(),
    commitmentBundles: commitmentBundles,
    shares: shareWorkflows,
    shareDelegations: shareDelegations,
    unconfirmedShareDelegations: unconfirmedShareDelegations,
  );
}

class _NoMnemonicAccountNotifier extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => _bootstrap.initialAccountState;

  @override
  Future<String?> getActiveMnemonic() async => null;

  @override
  Future<String?> getMnemonicForAccount(String uuid) async => null;

  @override
  Future<SoftwareWalletSecret?> getSoftwareWalletSecretForAccount(
    String uuid,
  ) async => null;
}

VotingRequestLink _requestLink() {
  final data = base64Url
      .encode(
        utf8.encode(
          '{"network":"main","roundId":"$_roundId","choices":[[1,0]]}',
        ),
      )
      .replaceAll('=', '');
  final link = VotingRequestLink.parse(
    '${VizorDeepLink.baseUrl}/voting/open#v1=$data',
  )!;
  return link;
}

class _RequestCache extends VotingFileCache {
  @override
  Future<String> snapshotRevision(int snapshot) async => '0';
}

class _RequestAccounts extends _MnemonicAccountNotifier {
  String active = 'account-1';
  @override
  AccountState build() => AccountState(
    accounts: const [
      AccountInfo(uuid: 'account-1', name: 'Personal', order: 0),
      AccountInfo(uuid: 'account-2', name: 'Savings', order: 1),
    ],
    activeAccountUuid: active,
  );

  @override
  Future<void> switchAccount(String uuid) async {
    active = uuid;
    state = AsyncData(build());
  }
}

class _MnemonicAccountNotifier extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => _bootstrap.initialAccountState;

  @override
  Future<String?> getActiveMnemonic() async => 'abandon abandon abandon';

  @override
  Future<String?> getMnemonicForAccount(String uuid) async {
    return uuid == 'account-1' ? 'abandon abandon abandon' : null;
  }

  @override
  Future<SoftwareWalletSecret?> getSoftwareWalletSecretForAccount(
    String uuid,
  ) async {
    return uuid == 'account-1'
        ? const SoftwareWalletSecret(mnemonic: 'abandon abandon abandon')
        : null;
  }
}

class _HardwareAccountNotifier extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'hardware-1',
        name: 'Keystone',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.keystone,
      ),
    ],
    activeAccountUuid: 'hardware-1',
    activeAddress: 'u1hardwarevotingaddress',
  );
}

class _LedgerAccountNotifier extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'ledger-1',
        name: 'Ledger',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
    ],
    activeAccountUuid: 'ledger-1',
    activeAddress: 'u1ledgervotingaddress',
  );
}

class _StaticVotingSubmissionJobNotifier extends VotingSubmissionJobNotifier {
  _StaticVotingSubmissionJobNotifier(super.key, this._initial);

  final VotingSubmissionJobState _initial;

  @override
  VotingSubmissionJobState build() => _initial;
}

class _CompletableVotingSubmissionJobNotifier
    extends VotingSubmissionJobNotifier {
  _CompletableVotingSubmissionJobNotifier(super.key, this._initial);

  final VotingSubmissionJobState _initial;

  @override
  VotingSubmissionJobState build() => _initial;

  void complete() {
    state = state.copyWith(status: VotingSubmissionJobStatus.complete);
  }
}

class _StaticVotingSubmissionJobsNotifier extends VotingSubmissionJobsNotifier {
  _StaticVotingSubmissionJobsNotifier(this._initial);

  final VotingSubmissionJobsState _initial;

  @override
  VotingSubmissionJobsState build() => _initial;

  @override
  Future<VotingSessionKey?> start(String roundId, {String? accountUuid}) async {
    if (_initial.jobKeys.isEmpty) return null;
    return _initial.jobKeys.first;
  }
}

class _ControlledVotingSubmissionJobsNotifier
    extends VotingSubmissionJobsNotifier {
  _ControlledVotingSubmissionJobsNotifier({
    required this.starts,
    required this.completions,
  });

  final List<VotingSessionKey> starts;
  final List<Completer<VotingSessionKey?>> completions;

  @override
  VotingSubmissionJobsState build() => const VotingSubmissionJobsState();

  @override
  Future<VotingSessionKey?> start(String roundId, {String? accountUuid}) {
    final key = VotingSessionKey(
      roundId: roundId,
      accountUuid: accountUuid ?? 'resolved-account',
    );
    starts.add(key);
    return completions[starts.length - 1].future;
  }
}

class _FakeVotingRecoveryApi implements VotingRecoveryApi {
  Future<FakeRoundRecoveryState> getRoundRecoveryState({
    required String dbPath,
    required String accountUuid,
    required String roundId,
  }) async {
    return _recoveryState();
  }

  @override
  Future<rust_wire.RoundPlanView> getRoundPlan({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required List<int> proposalIds,
  }) async {
    return apiRoundPlanFromRecoveryState(
      state: await getRoundRecoveryState(
        dbPath: dbPath,
        accountUuid: accountUuid,
        roundId: roundId,
      ),
      roundId: roundId,
      proposalIds: proposalIds,
    );
  }
}

class _MutableVotingRecoveryApi extends _FakeVotingRecoveryApi {
  FakeRoundRecoveryState state = _recoveryState();
  rust_wire.RoundPlanView? roundPlan;

  @override
  Future<FakeRoundRecoveryState> getRoundRecoveryState({
    required String dbPath,
    required String accountUuid,
    required String roundId,
  }) async {
    return state;
  }

  @override
  Future<rust_wire.RoundPlanView> getRoundPlan({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required List<int> proposalIds,
  }) async {
    final explicit = roundPlan;
    if (explicit != null) return withDelegationStatusesFrom(explicit, state);
    return super.getRoundPlan(
      dbPath: dbPath,
      accountUuid: accountUuid,
      roundId: roundId,
      proposalIds: proposalIds,
    );
  }
}

class _StaticVotingSessionNotifier extends VotingSessionNotifier {
  _StaticVotingSessionNotifier(this._state) : super(_state.roundId);

  final VotingSessionState _state;

  @override
  Future<VotingSessionState> build() async => _state;

  @override
  Future<BigInt?> refreshEligibleWeight() async => _state.eligibleWeightZatoshi;
}

class _BlockingVotingSessionNotifier extends VotingSessionNotifier {
  _BlockingVotingSessionNotifier(this._future) : super(_roundId);

  final Future<VotingSessionState> _future;

  @override
  Future<VotingSessionState> build() => _future;
}

class _LiveShareTracker extends VotingSubmissionSessionNotifier {
  _LiveShareTracker(super.key, this.initial);

  final VotingSessionState initial;

  @override
  Future<VotingSessionState> build() async => initial;

  @override
  Future<void> startShareTracking() async {}

  void publish(VotingSessionState snapshot) => state = AsyncData(snapshot);
}

class _BlockedRefreshVotingSubmissionSessionNotifier
    extends VotingSubmissionSessionNotifier {
  _BlockedRefreshVotingSubmissionSessionNotifier(
    super.key,
    this._state,
    this._refreshGate,
  );

  final VotingSessionState _state;
  final Completer<BigInt?> _refreshGate;

  @override
  Future<VotingSessionState> build() async => _state;

  @override
  Future<BigInt?> refreshEligibleWeight() => _refreshGate.future;
}

class _FailingEligibilityVotingSessionNotifier
    extends _StaticVotingSessionNotifier {
  _FailingEligibilityVotingSessionNotifier(super.state);

  @override
  Future<BigInt?> refreshEligibleWeight() async {
    throw votingRustError(
      rust_wire.VotingErrorKindView.insufficientEligibility,
      message:
          'minimum voting eligibility requires at least one eligible voting '
          'bundle with 12500000 zatoshi voting weight',
      snapshotHeight: BigInt.from(3359740),
      requiredWeightZatoshi: BigInt.from(12500000),
      selectedWeightZatoshi: BigInt.zero,
    );
  }
}

class _RetryableEligibilityVotingSessionNotifier
    extends _StaticVotingSessionNotifier {
  _RetryableEligibilityVotingSessionNotifier(super.state);

  int refreshCalls = 0;

  @override
  Future<BigInt?> refreshEligibleWeight() async {
    refreshCalls++;
    if (refreshCalls == 1) {
      throw StateError('temporary setup unavailable');
    }
    final refreshed = _state.copyWith(eligibleWeightZatoshi: BigInt.from(100));
    state = AsyncData(refreshed);
    return refreshed.eligibleWeightZatoshi;
  }
}

class _CountingVotingConfigNotifier extends VotingConfigNotifier {
  int refreshCount = 0;

  @override
  Future<rust_config.ResolvedVotingConfig> build() async {
    return const rust_config.ResolvedVotingConfig(
      sourceFingerprint: 'source-fingerprint',
      trustedKeyFingerprint: 'trusted-key-fingerprint',
      dynamicConfigFingerprint: 'dynamic-config-fingerprint',
      voteServers: [],
      pirEndpoints: [],
      pirLayout: rust_config.PirLayout(
        pirDepth: 19,
        tier0Layers: 12,
        tier1Layers: 7,
        polyLen: 4096,
      ),
      supportedVersions: rust_config.SupportedVersions(
        pir: [],
        voteProtocol: 'vote-protocol',
        tally: 'tally',
        voteServer: 'vote-server',
      ),
      authenticatedRounds: [],
      skippedRoundIds: [],
      conditions: [],
    );
  }

  @override
  Future<void> refresh() async {
    refreshCount++;
  }
}

class _BlockingVotingRoundsNotifier extends VotingRoundsNotifier {
  _BlockingVotingRoundsNotifier(
    this.reloadGate, {
    this.initialRows = const [],
    this.refreshedRows = const [],
  });

  final Future<void> reloadGate;
  final List<VotingRoundView> initialRows;
  final List<VotingRoundView> refreshedRows;
  int reloadCount = 0;

  @override
  Future<List<VotingRoundView>> build() async => initialRows;

  @override
  Future<void> reload() async {
    reloadCount++;
    state = const AsyncLoading<List<VotingRoundView>>();
    await reloadGate;
    state = AsyncData(refreshedRows);
  }
}

class _NoopVotingRustApi implements VotingRustApi {
  @override
  Future<rust_wire.VotingRoundParams> trustedVotingRoundParamsFromConfig({
    required rust_config.ResolvedVotingConfig config,
    required String roundId,
    required BigInt snapshotHeight,
    required List<int> ncRoot,
    required List<int> nullifierImtRoot,
  }) async {
    rust_config.AuthenticatedRound? matchedRound;
    for (final round in config.authenticatedRounds) {
      if (round.roundId == roundId) {
        matchedRound = round;
        break;
      }
    }
    return rust_wire.VotingRoundParams(
      voteRoundId: roundId,
      snapshotHeight: snapshotHeight,
      eaPk: matchedRound?.eaPk ?? Uint8List.fromList(const [1, 2, 3]),
      ncRoot: Uint8List.fromList(ncRoot),
      nullifierImtRoot: Uint8List.fromList(nullifierImtRoot),
    );
  }

  @override
  Future<void> resetVotingSessionState({
    required String dbPath,
    required String accountUuid,
    String? roundId,
  }) async {}

  @override
  Future<void> resetVoteTree({
    required String dbPath,
    required String accountUuid,
    String? roundId,
  }) async {}

  @override
  Future<List<int>> generateVotingHotkey({required String network}) async {
    return [9, 9, 9];
  }

  @override
  void warmVotingProvingCaches() {}

  @override
  Future<bool> precomputeDelegationProof({
    required rust_api.ApiVotingRoundContext ctx,
    required List<String> pirServerUrls,
    required List<int> storedHotkeySecret,
    required int bundleIndex,
  }) async {
    return true;
  }

  @override
  Future<rust_api.ApiPirCacheWarmupResult> warmPirProofCache({
    required String dbPath,
    required String accountUuid,
    required String network,
    required String lightwalletdUrl,
    required BigInt snapshotHeight,
    required String pirServerUrl,
    required rust_config.PirLayout pirLayout,
    required List<Uint8List> keepRoots,
  }) async {
    return rust_api.ApiPirCacheWarmupResult(
      noteCount: 0,
      cachedCount: 0,
      fetchedCount: 0,
      servedRoot: Uint8List(32),
      prunedCount: 0,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingVotingPowerRustApi extends _NoopVotingRustApi {
  @override
  Future<rust_api.ApiVotingEligibility> checkVotingEligibility({
    required rust_api.ApiVotingRoundContext ctx,
  }) async {
    throw StateError('snapshot setup unavailable');
  }
}

class _PendingVotingEligibilityRustApi extends _VotingStatusRustApi {
  _PendingVotingEligibilityRustApi(super.recoveryApi);

  final _eligibility = Completer<rust_api.ApiVotingEligibility>();

  void completeEligible() {
    if (_eligibility.isCompleted) return;
    _eligibility.complete(
      rust_api.ApiVotingEligibility(
        isEligible: true,
        distinctNoteCount: 5,
        eligibleWeightZatoshi: BigInt.from(100),
        privacyTrimDroppedValueZatoshi: privacyTrimDroppedValueZatoshi,
      ),
    );
  }

  @override
  Future<rust_api.ApiVotingEligibility> checkVotingEligibility({
    required rust_api.ApiVotingRoundContext ctx,
  }) {
    eligibilityCheckCalls++;
    return _eligibility.future;
  }
}

class _RetryableVotingPowerRustApi extends _VotingStatusRustApi {
  _RetryableVotingPowerRustApi(super.recoveryApi);

  @override
  Future<rust_api.ApiVotingEligibility> checkVotingEligibility({
    required rust_api.ApiVotingRoundContext ctx,
  }) async {
    eligibilityCheckCalls++;
    if (eligibilityCheckCalls == 1) {
      throw StateError('temporary setup unavailable');
    }
    return rust_api.ApiVotingEligibility(
      isEligible: true,
      distinctNoteCount: 5,
      eligibleWeightZatoshi: BigInt.from(100),
      privacyTrimDroppedValueZatoshi: privacyTrimDroppedValueZatoshi,
    );
  }
}

class _MinimumVotingEligibilityRustApi extends _VotingStatusRustApi {
  _MinimumVotingEligibilityRustApi([_MutableVotingRecoveryApi? recoveryApi])
    : super(recoveryApi ?? _MutableVotingRecoveryApi());

  @override
  Future<rust_api.ApiVotingEligibility> checkVotingEligibility({
    required rust_api.ApiVotingRoundContext ctx,
  }) async {
    eligibilityCheckCalls++;
    return rust_api.ApiVotingEligibility(
      isEligible: false,
      distinctNoteCount: 2,
      eligibleWeightZatoshi: BigInt.from(100),
      privacyTrimDroppedValueZatoshi: privacyTrimDroppedValueZatoshi,
    );
  }
}

class _IneligibleVotingRustApi extends _VotingStatusRustApi {
  _IneligibleVotingRustApi() : super(_MutableVotingRecoveryApi());

  @override
  Stream<rust_api.ApiVoteCommitEvent> buildVoteCommitmentsWithProgress({
    required String dbPath,
    required String accountUuid,
    required String network,
    required String roundId,
    required int bundleIndex,
    required List<int> storedHotkeySecret,
    required rust_api.VanWitness vanWitness,
    required List<VotingDraftVote> draftVotes,
    required bool singleShare,
    required int maxProofConcurrency,
  }) async* {
    throw votingRustError(
      rust_wire.VotingErrorKindView.noSpendableNotes,
      message: 'no spendable voting notes at snapshot height 3359740',
      snapshotHeight: BigInt.from(3359740),
    );
  }
}

class _NoopSyncNotifier extends SyncNotifier {
  @override
  Future<void> refreshAfterAccountSwitch() async {}

  @override
  Future<SyncState> build() async {
    return SyncState();
  }
}

class _MatchedPirSnapshotResolver implements PirSnapshotResolver {
  const _MatchedPirSnapshotResolver();

  @override
  Future<PirSnapshotResolution> resolve({
    required List<Uri> endpoints,
    required int expectedSnapshotHeight,
  }) async {
    return PirSnapshotResolution(
      endpoint: Uri.parse('https://pir.example'),
      diagnostics: [
        PirSnapshotEndpointDiagnostic(
          endpoint: Uri.parse('https://pir.example'),
          status: PirSnapshotEndpointStatus.matched,
          reportedHeight: expectedSnapshotHeight,
        ),
      ],
    );
  }
}

class _FakeVotingConfigSourceStore implements VotingConfigSourceStore {
  String? sourceUrl;
  String? savedSourcesJson;

  @override
  Future<String?> readSourceUrl() async => sourceUrl;

  @override
  Future<void> writeSourceUrl(String sourceUrl) async {
    this.sourceUrl = sourceUrl;
  }

  @override
  Future<void> resetSourceUrl() async {
    sourceUrl = null;
  }

  @override
  Future<String?> readSavedSourcesJson() async => savedSourcesJson;

  @override
  Future<void> writeSavedSourcesJson(String savedSourcesJson) async {
    this.savedSourcesJson = savedSourcesJson;
  }
}

class _MemoryVotingDraftPersistence implements VotingDraftPersistence {
  final _drafts = <VotingSessionKey, VotingDraftState>{};
  final _deletedAccountUuids = <String>{};

  @override
  Future<VotingDraftState> load(VotingSessionKey key) async {
    return _drafts[key] ?? const VotingDraftState();
  }

  @override
  Future<void> save(VotingSessionKey key, VotingDraftState draft) async {
    if (_deletedAccountUuids.contains(key.accountUuid)) return;
    _drafts[key] = draft;
  }

  @override
  Future<void> deleteForAccount(String accountUuid) async {
    _deletedAccountUuids.add(accountUuid);
    _drafts.removeWhere((key, _) => key.accountUuid == accountUuid);
  }
}

class _BehindWallet implements VotingWalletSyncReadinessChecker {
  @override
  Future<VotingWalletSyncReadiness> check({
    required String dbPath,
    required String network,
    required int snapshotHeight,
  }) async => VotingWalletSyncReadiness(
    scannedHeight: snapshotHeight - 1,
    snapshotHeight: snapshotHeight,
    chainTipHeight: snapshotHeight,
  );
}

class _FakeVotingWalletSyncReadinessChecker
    implements VotingWalletSyncReadinessChecker {
  @override
  Future<VotingWalletSyncReadiness> check({
    required String dbPath,
    required String network,
    required int snapshotHeight,
  }) async {
    return VotingWalletSyncReadiness(
      scannedHeight: snapshotHeight,
      snapshotHeight: snapshotHeight,
      chainTipHeight: snapshotHeight,
    );
  }
}

class _FakeVotingHotkeyStore implements VotingHotkeyStore {
  const _FakeVotingHotkeyStore(this.hotkey);

  final List<int> hotkey;

  @override
  Future<List<int>?> readHotkey({
    required String accountUuid,
    required String roundId,
  }) async {
    return hotkey;
  }

  @override
  Future<List<int>> getOrCreate({
    required String accountUuid,
    required String roundId,
    required Future<List<int>> Function() generate,
    required bool allowCreation,
  }) async => hotkey;

  @override
  Future<void> deleteHotkey({
    required String accountUuid,
    required String roundId,
  }) async {}
}

int _fakeShareTargetCount(int serverCount) => (serverCount + 1) ~/ 2;

rust_api.ApiChainSubmissionCallResult _statusConfirmedChainSubmission({
  required String txHash,
  required int vanPosition,
  List<int> votePositions = const [],
}) {
  return rust_api.ApiChainSubmissionCallResult(
    outcome: rust_api.ApiChainSubmissionOutcome(
      kind: rust_api.ApiChainSubmissionOutcomeKind.confirmed,
      confirmationSource: rust_api.ApiChainConfirmationSource.hash,
      transactionHash: txHash,
      candidateTransactionHash: null,
      finalVanPosition: BigInt.from(vanPosition),
      voteCommitmentPositions: frb.Uint64List.fromList(votePositions),
      diagnostic: null,
    ),
    failure: null,
  );
}

class _VotingStatusChainPassHandle implements FakeChainSubmissionPassHandle {
  _VotingStatusChainPassHandle({
    required this.accountUuid,
    required this.roundId,
  });

  @override
  final String accountUuid;
  @override
  final String roundId;
  @override
  bool isCancelled = false;
  @override
  bool isDisposed = false;

  @override
  void cancel() => isCancelled = true;
  @override
  void dispose() => isDisposed = true;
  @override
  void setOperationEpoch(BigInt operationEpoch) {}
}

class _VotingStatusRustApi extends _NoopVotingRustApi
    implements FakeRoundSessionDriver, FakeRoundStepApi {
  @override
  final Map<String, VotingRustException> roundStepBridgeErrors = {};

  _VotingStatusRustApi(
    this.recoveryApi, {
    this.bundleCount = 1,
    this.eligibilityWeightZatoshi,
    this.setupWeightPerBundle,
    this.shareTrackingDelaySeconds,
    this.keystoneMemoZecByBundle = const {},
  }) : _persistedBundleCount = bundleCount;

  final _MutableVotingRecoveryApi recoveryApi;
  final openedSessions = <FakeVotingRoundSession>[];
  final int bundleCount;
  final BigInt? eligibilityWeightZatoshi;
  final BigInt? setupWeightPerBundle;
  final BigInt? shareTrackingDelaySeconds;
  final Map<int, String> keystoneMemoZecByBundle;
  Future<void> Function()? beforeStoreKeystoneSignatures;
  @override
  final storedKeystoneSignatures = <int, rust_wire.KeystoneSignatureRecord>{};
  int _persistedBundleCount;
  int setupDelegationBundleCalls = 0;
  int eligibilityCheckCalls = 0;
  int shareTrackingPassCalls = 0;

  /// Raw note value the privacy trim withholds. Zero for every fixture that
  /// does not exercise the trim notice.
  BigInt privacyTrimDroppedValueZatoshi = BigInt.zero;
  int keystoneDelegationRequestCalls = 0;
  int voteCommitmentCalls = 0;
  int chainDelegationAdvanceCalls = 0;
  int chainVoteAdvanceCalls = 0;
  final Map<int, List<int>> _batchProposalIdsByBundle = {};
  final _preparedHelperUrls = <String, List<String>>{};
  @override
  final roundSessionSteps = <String>[];

  @override
  final scriptedRoundRuns = <List<rust_session.ApiRoundRunEvent>>[];

  @override
  final scriptedShareTrackingRuns =
      <List<rust_session.ApiShareTrackingRunEvent>>[];

  @override
  final shareTrackingSessions = <FakeVotingRoundSession>[];

  @override
  final shareTrackingPolicies = <rust_session.ApiShareTrackingDrivePolicy?>[];

  @override
  final focusedConfirmationSessions = <FakeVotingRoundSession>[];
  @override
  final sessionBallotIntents = <String>[];

  @override
  Object? get sessionBallotIntentsError => null;

  @override
  final sessionClearedBallotIntents = <int>[];
  @override
  final provenVoteKeys = <String>{};
  @override
  final handledVoteKeys = <String>{};

  @override
  VotingRustApi get api => this;

  @override
  FakeRoundStepApi get stepApi => this;

  @override
  Map<int, List<int>> get batchProposalIdsByBundle => _batchProposalIdsByBundle;

  @override
  int get planBundleCount => _persistedBundleCount;

  @override
  Future<rust_wire.RoundPlanView?> peekRoundPlan({
    required String roundId,
    required List<int> proposalIds,
  }) {
    return recoveryApi.getRoundPlan(
      dbPath: '',
      accountUuid: '',
      roundId: roundId,
      proposalIds: proposalIds,
    );
  }

  @override
  Future<rust_wire.RoundPlanView?> loadRoundPlan({
    required String roundId,
    required List<int> proposalIds,
  }) => peekRoundPlan(roundId: roundId, proposalIds: proposalIds);

  @override
  Set<String> get recordedVoteKeys => {
    for (final vote in recoveryApi.state.votes)
      if (vote.phase != rust_wire.WorkflowPhaseView.prepared ||
          vote.txHash != null)
        '${vote.bundleIndex}:${vote.proposalId}',
  };

  @override
  VotingRoundSession openRoundSession({
    required rust_api.ApiVotingRoundContext ctx,
    required rust_session.ApiRoundSessionBinding binding,
    List<int>? storedHotkeySecret,
    required BigInt operationEpoch,
  }) {
    final session = FakeVotingRoundSession(
      driver: this,
      ctx: ctx,
      binding: binding,
      storedHotkeySecret: storedHotkeySecret,
      operationEpoch: operationEpoch,
    );
    openedSessions.add(session);
    return session;
  }

  @override
  FakeChainSubmissionPassHandle beginChainSubmissionPass({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required String network,
    required List<String> endpoints,
    required BigInt operationEpoch,
  }) {
    return _VotingStatusChainPassHandle(
      accountUuid: accountUuid,
      roundId: roundId,
    );
  }

  @override
  Future<rust_api.ApiChainSubmissionCallResult> advanceChainDelegation({
    required FakeChainSubmissionPassHandle passHandle,
    required int bundleIndex,
    required rust_wire.SignedDelegationPayloadView submission,
    required rust_api.ApiChainRecoveryMode recoveryMode,
  }) async {
    chainDelegationAdvanceCalls++;
    const txHash = 'delegation-tx';
    _recordDelegationConfirmed(
      bundleIndex: bundleIndex,
      txHash: txHash,
      vanLeafPosition: 0,
    );
    return _statusConfirmedChainSubmission(txHash: txHash, vanPosition: 0);
  }

  @override
  Future<rust_api.ApiChainSubmissionCallResult> advanceChainVote({
    required FakeChainSubmissionPassHandle passHandle,
    required int bundleIndex,
    required int proposalId,
    required rust_api.ApiChainRecoveryMode recoveryMode,
  }) async {
    chainVoteAdvanceCalls++;
    final txHash = 'vote-tx-$bundleIndex-$proposalId';
    final vcTreePosition = BigInt.from(11);
    _recordVoteConfirmed(
      bundleIndex: bundleIndex,
      proposalId: proposalId,
      txHash: txHash,
      vanPosition: 0,
      vcTreePosition: vcTreePosition,
    );
    return _statusConfirmedChainSubmission(
      txHash: txHash,
      vanPosition: 0,
      votePositions: [vcTreePosition.toInt()],
    );
  }

  @override
  Future<rust_api.ApiChainSubmissionCallResult> advanceChainVoteBatch({
    required FakeChainSubmissionPassHandle passHandle,
    required int bundleIndex,
    required int proposalId,
    required rust_api.ApiChainRecoveryMode recoveryMode,
  }) async {
    chainVoteAdvanceCalls++;
    final proposalIds = _batchProposalIdsByBundle[bundleIndex] ?? [proposalId];
    final positions = [
      for (var index = 0; index < proposalIds.length; index++) 11 + index,
    ];
    for (var index = 0; index < proposalIds.length; index++) {
      _recordVoteConfirmed(
        bundleIndex: bundleIndex,
        proposalId: proposalIds[index],
        txHash: 'vote-batch-$bundleIndex',
        vanPosition: 0,
        vcTreePosition: BigInt.from(positions[index]),
      );
    }
    return _statusConfirmedChainSubmission(
      txHash: 'vote-batch-$bundleIndex',
      vanPosition: 0,
      votePositions: positions,
    );
  }

  @override
  Future<rust_api.ApiBundleLayout> setupDelegationBundles({
    required rust_api.ApiVotingRoundContext ctx,
  }) async {
    setupDelegationBundleCalls++;
    final eligibleWeight = setupWeightPerBundle == null
        ? BigInt.from(100)
        : setupWeightPerBundle! * BigInt.from(_persistedBundleCount);
    return rust_api.ApiBundleLayout(
      bundleCount: _persistedBundleCount,
      eligibleWeight: eligibleWeight,
      droppedCount: 0,
      privacyTrimDroppedBundles: 0,
      privacyTrimDroppedNotes: 0,
      privacyTrimDroppedValueZatoshi: privacyTrimDroppedValueZatoshi,
    );
  }

  @override
  Future<rust_api.ApiVotingEligibility> checkVotingEligibility({
    required rust_api.ApiVotingRoundContext ctx,
  }) async {
    eligibilityCheckCalls++;
    final eligibleWeight = eligibilityWeightZatoshi ?? BigInt.from(100);
    return rust_api.ApiVotingEligibility(
      isEligible: eligibleWeight > BigInt.zero,
      distinctNoteCount: 5,
      eligibleWeightZatoshi: eligibleWeight,
      privacyTrimDroppedValueZatoshi: privacyTrimDroppedValueZatoshi,
    );
  }

  @override
  Future<rust_api.ApiSnapshotBundlePrecomputeResult> precomputeSnapshotBundles({
    required rust_api.ApiVotingRoundContext ctx,
    required String pirServerUrl,
  }) async {
    return rust_api.ApiSnapshotBundlePrecomputeResult(
      bundleCount: bundleCount,
      eligibleWeight: eligibilityWeightZatoshi ?? BigInt.from(100),
      droppedCount: 0,
      privacyTrimDroppedBundles: 0,
      privacyTrimDroppedNotes: 0,
      privacyTrimDroppedValueZatoshi: privacyTrimDroppedValueZatoshi,
      bundles: List.generate(
        bundleCount,
        (_) => const rust_api.ApiSnapshotBundlePirResult(
          cachedCount: 0,
          fetchedCount: 1,
        ),
      ),
    );
  }

  @override
  Stream<rust_api.ApiDelegationProofEvent>
  buildProveAndSignDelegationPayloadWithProgress({
    required rust_api.ApiVotingRoundContext ctx,
    required List<String> pirServerUrls,
    required String mnemonic,
    required List<int> storedHotkeySecret,
    required int bundleIndex,
  }) async* {
    yield rust_api.ApiDelegationProofEvent(
      phase: 'result',
      proofProgress: null,
      signedDelegationPayload: rust_wire.SignedDelegationPayloadView(
        pcztBytes: Uint8List.fromList(const []),
        status: 'ready_for_submission',
        message: null,
        submission: rust_wire.DelegationSubmissionWire(
          rk: base64Encode(const [2]),
          spendAuthSig: base64Encode(const [3]),
          tx1Effects: base64Encode(const [4]),
          nfSigned: base64Encode(const [5]),
          cmxNew: base64Encode(const [6]),
          govComm: base64Encode(const [7]),
          govNullifiers: [
            base64Encode(const [8]),
          ],
          proof: base64Encode(const [1]),
          voteRoundId: base64Encode(_bytesFromHex(ctx.roundParams.voteRoundId)),
        ),
        eligibleWeightZatoshi: BigInt.from(100),
        delegatedWeightZatoshi: BigInt.from(100),
        bundleCount: 1,
        bundleIndex: bundleIndex,
      ),
    );
  }

  @override
  Future<List<int>> generateVotingHotkey({required String network}) async {
    return [42, 43, 44];
  }

  @override
  Future<List<rust_wire.KeystoneSignatureRecord>> getKeystoneSignatures({
    required String dbPath,
    required String accountUuid,
    required String roundId,
  }) async {
    final records = storedKeystoneSignatures.values.toList()
      ..sort((a, b) => a.bundleIndex.compareTo(b.bundleIndex));
    return records;
  }

  @override
  Future<int> deleteSkippedBundles({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required int keepCount,
  }) async {
    final removed = storedKeystoneSignatures.keys
        .where((bundleIndex) => bundleIndex >= keepCount)
        .toList();
    for (final bundleIndex in removed) {
      storedKeystoneSignatures.remove(bundleIndex);
    }
    _persistedBundleCount = keepCount;
    recoveryApi.state = _recoveryState(bundleCount: keepCount);
    return bundleCount - keepCount;
  }

  Future<rust_delegate.KeystoneSigningRequest> _buildKeystoneDelegationRequest({
    required rust_api.ApiVotingRoundContext ctx,
    required List<int> storedHotkeySecret,
    required int bundleIndex,
  }) async {
    keystoneDelegationRequestCalls++;
    final displayAmount = keystoneMemoZecByBundle[bundleIndex] ?? '0.00000100';
    return rust_delegate.KeystoneSigningRequest(
      pcztBytes: Uint8List.fromList(const [1]),
      redactedPcztBytes: Uint8List.fromList([2, bundleIndex]),
      pcztSighash: Uint8List.fromList(const [3]),
      rk: Uint8List.fromList(const [4]),
      actionIndex: 0,
      displayMemo:
          'I am authorizing this hotkey managed by my wallet to vote on ${ctx.roundName}.\nAmount: $displayAmount ZEC.',
      eligibleWeightZatoshi: BigInt.from(100),
      delegatedWeightZatoshi: BigInt.from(100),
      bundleCount: bundleCount,
      bundleIndex: bundleIndex,
    );
  }

  @override
  Future<List<rust_delegate.KeystoneSigningRequest>>
  buildKeystoneDelegationRequests({
    required rust_api.ApiVotingRoundContext ctx,
    required List<int> storedHotkeySecret,
    required List<int> bundleIndices,
  }) async {
    return Future.wait([
      for (final bundleIndex in bundleIndices)
        _buildKeystoneDelegationRequest(
          ctx: ctx,
          storedHotkeySecret: storedHotkeySecret,
          bundleIndex: bundleIndex,
        ),
    ]);
  }

  @override
  Future<rust_api.ApiKeystoneSignatureBatchResult>
  storeKeystoneSignaturesBatch({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required List<rust_api.ApiKeystoneSignatureInput> signatures,
  }) async {
    await beforeStoreKeystoneSignatures?.call();
    var inserted = 0;
    var alreadyPresent = 0;
    for (final signature in signatures) {
      if (storedKeystoneSignatures.containsKey(signature.bundleIndex)) {
        alreadyPresent++;
        continue;
      }
      storedKeystoneSignatures[signature.bundleIndex] =
          rust_wire.KeystoneSignatureRecord(
            bundleIndex: signature.bundleIndex,
            sig: Uint8List.fromList(signature.sig),
            sighash: Uint8List.fromList(signature.sighash),
            rk: Uint8List.fromList(signature.rk),
          );
      inserted++;
    }
    return rust_api.ApiKeystoneSignatureBatchResult(
      inserted: inserted,
      alreadyPresent: alreadyPresent,
    );
  }

  @override
  Stream<rust_api.ApiDelegationProofEvent>
  buildProveDelegationPayloadWithKeystoneSignatureWithProgress({
    required rust_api.ApiVotingRoundContext ctx,
    required List<String> pirServerUrls,
    required List<int> storedHotkeySecret,
    required int bundleIndex,
    required List<int> keystoneSig,
    required List<int> keystoneSighash,
  }) async* {
    final signature = storedKeystoneSignatures[bundleIndex];
    yield rust_api.ApiDelegationProofEvent(
      phase: 'result',
      proofProgress: null,
      signedDelegationPayload: rust_wire.SignedDelegationPayloadView(
        pcztBytes: Uint8List.fromList(const []),
        status: 'ready_for_submission',
        message: null,
        submission: rust_wire.DelegationSubmissionWire(
          rk: base64Encode(signature?.rk ?? const [4]),
          spendAuthSig: base64Encode(keystoneSig),
          tx1Effects: base64Encode(keystoneSighash),
          nfSigned: base64Encode(const [5]),
          cmxNew: base64Encode(const [6]),
          govComm: base64Encode(const [7]),
          govNullifiers: [
            base64Encode(const [8]),
          ],
          proof: base64Encode(const [1]),
          voteRoundId: base64Encode(_bytesFromHex(ctx.roundParams.voteRoundId)),
        ),
        eligibleWeightZatoshi: BigInt.from(100),
        delegatedWeightZatoshi: BigInt.from(100),
        bundleCount: 1,
        bundleIndex: bundleIndex,
      ),
    );
  }

  Future<String> delegationSubmissionWireJson({
    required rust_wire.SignedDelegationPayloadView submission,
  }) async {
    final wire = submission.submission;
    return jsonEncode({
      'rk': wire.rk,
      'spend_auth_sig': wire.spendAuthSig,
      'tx1_effects': wire.tx1Effects,
      'signed_note_nullifier': wire.nfSigned,
      'cmx_new': wire.cmxNew,
      'van_cmx': wire.govComm,
      'gov_nullifiers': wire.govNullifiers,
      'proof': wire.proof,
      'vote_round_id': wire.voteRoundId,
    });
  }

  Future<void> markDelegationSubmitted({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required int bundleIndex,
    required String txHash,
  }) async {}

  void _recordDelegationConfirmed({
    required int bundleIndex,
    required String txHash,
    required int vanLeafPosition,
  }) {
    final previousPlan = recoveryApi.roundPlan;
    recoveryApi.state = _recoveryState(
      delegationWorkflows: [
        FakeDelegationRecovery(
          bundleIndex: bundleIndex,
          phase: rust_wire.WorkflowPhaseView.confirmed,
          txHash: txHash,
          vanLeafPosition: BigInt.from(vanLeafPosition),
        ),
      ],
    );
    if (previousPlan == null) {
      recoveryApi.roundPlan = null;
      return;
    }
    final remainingSteps = previousPlan.nextSteps
        .where(
          (step) =>
              step.bundleIndex != bundleIndex ||
              (step.kind != rust_frb_types.NextStepKind.delegate &&
                  step.kind != rust_frb_types.NextStepKind.advanceDelegation),
        )
        .toList(growable: false);
    recoveryApi.roundPlan = apiRoundPlan(
      roundId: previousPlan.roundId,
      pendingRecovery: remainingSteps.isNotEmpty,
      nextSteps: remainingSteps,
      openProposals: previousPlan.openProposals,
      allDecided: previousPlan.allDecided,
    );
  }

  @override
  Future<int> syncVoteTree({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required String nodeUrl,
  }) async {
    return 10;
  }

  @override
  Future<rust_api.VanWitness> generateVanWitness({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required int bundleIndex,
    required int anchorHeight,
  }) async {
    return rust_api.VanWitness(
      authPath: const [],
      position: bundleIndex,
      anchorHeight: anchorHeight,
    );
  }

  @override
  Stream<rust_api.ApiVoteCommitEvent> buildVoteCommitmentsWithProgress({
    required String dbPath,
    required String accountUuid,
    required String network,
    required String roundId,
    required int bundleIndex,
    required List<int> storedHotkeySecret,
    required rust_api.VanWitness vanWitness,
    required List<VotingDraftVote> draftVotes,
    required bool singleShare,
    required int maxProofConcurrency,
  }) async* {
    voteCommitmentCalls++;
    _batchProposalIdsByBundle[bundleIndex] = [
      for (final draft in draftVotes) draft.proposalId,
    ];
    provenVoteKeys.addAll([
      for (final draft in draftVotes) '$bundleIndex:${draft.proposalId}',
    ]);
    for (final draft in draftVotes) {
      yield rust_api.ApiVoteCommitEvent(
        phase: 'proving',
        proposalId: draft.proposalId,
        bundleIndex: bundleIndex,
        proofProgress: 0.5,
        commitments: null,
      );
    }
    yield rust_api.ApiVoteCommitEvent(
      phase: 'result',
      proposalId: null,
      bundleIndex: bundleIndex,
      proofProgress: null,
      commitments: rust_api.ApiSignedVoteCommitments(
        bundleIndex: bundleIndex,
        commitments: [
          for (final draft in draftVotes)
            ..._commitments(
              roundId: roundId,
              bundleIndex: bundleIndex,
              proposalId: draft.proposalId,
              choice: draft.choice,
            ).commitments,
        ],
        batchDigest: draftVotes.length > 1 ? Uint8List(32) : null,
      ),
    );
  }

  Future<String> voteCommitmentWireJson({
    required rust_wire.VoteCommitmentWire commitment,
  }) async {
    return jsonEncode({
      'van_nullifier': commitment.vanNullifier,
      'vote_authority_note_new': commitment.voteAuthorityNoteNew,
      'vote_commitment': commitment.voteCommitment,
      'proposal_id': commitment.proposalId,
      'proof': commitment.proof,
      'vote_round_id': commitment.voteRoundId,
      'vote_comm_tree_anchor_height': commitment.anchorHeight,
      'r_vpk': commitment.rVpk,
      'vote_auth_sig': commitment.voteAuthSig,
    });
  }

  @override
  BigInt? lastMomentBufferSeconds({
    required BigInt ceremonyStartSeconds,
    required BigInt voteEndTimeSeconds,
  }) {
    final duration = voteEndTimeSeconds - ceremonyStartSeconds;
    if (duration <= BigInt.zero) return null;
    final buffer =
        ((duration * BigInt.from(2)) + BigInt.from(4)) ~/ BigInt.from(5);
    final max = BigInt.from(6 * 60 * 60);
    return buffer < max ? buffer : max;
  }

  @override
  bool isLastMoment({
    required BigInt nowSeconds,
    required BigInt ceremonyStartSeconds,
    required BigInt voteEndTimeSeconds,
  }) {
    final buffer = lastMomentBufferSeconds(
      ceremonyStartSeconds: ceremonyStartSeconds,
      voteEndTimeSeconds: voteEndTimeSeconds,
    );
    final deadline = buffer == null ? null : voteEndTimeSeconds - buffer;
    return deadline != null &&
        nowSeconds >= deadline &&
        nowSeconds < voteEndTimeSeconds;
  }

  /// Transport used so helper requests stay observable from widget tests.
  ///
  /// Production helper traffic is made by the crate over its own transport.
  FakeVotingHttpClient? helperTransport;

  /// Mirrors the crate's tracking pass over this fake's share rows.
  ///
  /// Helper protocol behavior lives in `zcash_voting` and is tested there;
  /// these widget tests only need a pass that confirms ready shares so the
  /// screen can advance.
  @override
  Future<bool> confirmOneShareWithHelpers({
    required FakeHelperDeliveryScope scope,
    required List<String> configuredHelperUrls,
    required int bundleIndex,
    required int proposalId,
    required int shareIndex,
    required BigInt nowSeconds,
    required bool Function() isCancelled,
  }) async {
    final share = recoveryApi.state.shareDelegations
        .where(
          (candidate) =>
              candidate.bundleIndex == bundleIndex &&
              candidate.proposalId == proposalId &&
              candidate.shareIndex == shareIndex,
        )
        .firstOrNull;
    final transport = helperTransport;
    if (share == null || transport == null) return false;
    final shareId = share.nullifier
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    var confirmations = 0;
    for (final helperUrl in configuredHelperUrls) {
      try {
        final response = await transport.get(
          Uri.parse(
            '$helperUrl/shielded-vote/v1/share-status/'
            '${share.roundId}/$shareId',
          ),
        );
        final status = (jsonDecode(response.bodyText) as Map)['status'];
        if (status == 'confirmed') confirmations++;
      } catch (_) {
        // A failed helper check does not fail focused reconciliation.
      }
    }
    final quorum = configuredHelperUrls.length == 1 ? 1 : 2;
    if (confirmations < quorum) return false;
    await _markShareConfirmed(
      dbPath: '',
      accountUuid: scope.accountUuid,
      roundId: share.roundId,
      bundleIndex: bundleIndex,
      proposalId: proposalId,
      shareIndex: shareIndex,
    );
    return true;
  }

  @override
  Future<rust_wire.ShareTrackingPassReportView> trackPendingSharesPass({
    required FakeHelperDeliveryScope scope,
    required List<String> configuredHelperUrls,
    required BigInt nowSeconds,
    BigInt? voteEndTimeSeconds,
    required bool Function() isCancelled,
  }) async {
    shareTrackingPassCalls++;
    final accountUuid = scope.accountUuid;
    final confirmed = <rust_wire.ShareKeyView>[];
    final pending = List.of(recoveryApi.state.unconfirmedShareDelegations);
    for (final share in pending) {
      final flags = await _trackingFlags(
        share: share,
        nowSeconds: nowSeconds,
        voteEndTimeSeconds: voteEndTimeSeconds,
      );
      if ((flags & 1) == 0) continue;

      final transport = helperTransport;
      if (transport == null) continue;
      final shareId = share.nullifier
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      String? confirmingServerUrl;
      for (final helperUrl in configuredHelperUrls) {
        try {
          final response = await transport.get(
            Uri.parse(
              '$helperUrl/shielded-vote/v1/share-status/'
              '${share.roundId}/$shareId',
            ),
          );
          final status =
              (jsonDecode(response.bodyText) as Map)['status'] as String?;
          if (status == 'confirmed') {
            confirmingServerUrl = helperUrl;
            break;
          }
        } catch (_) {
          // Helper scoring belongs to the crate; skip and try the next.
        }
      }
      if (confirmingServerUrl == null) continue;

      final key = rust_wire.ShareKeyView(
        bundleIndex: share.bundleIndex,
        proposalId: share.proposalId,
        shareIndex: share.shareIndex,
      );
      var corroborated = configuredHelperUrls.length == 1;
      for (final helperUrl in configuredHelperUrls) {
        if (helperUrl == confirmingServerUrl) continue;
        try {
          final response = await transport.get(
            Uri.parse(
              '$helperUrl/shielded-vote/v1/share-status/'
              '${share.roundId}/$shareId',
            ),
          );
          final status =
              (jsonDecode(response.bodyText) as Map)['status'] as String?;
          if (status == 'confirmed') {
            corroborated = true;
            break;
          }
        } catch (_) {
          // A failed helper check does not fail the tracking pass.
        }
      }
      if (!corroborated) continue;

      await _markShareConfirmed(
        dbPath: '',
        accountUuid: accountUuid,
        roundId: share.roundId,
        bundleIndex: share.bundleIndex,
        proposalId: share.proposalId,
        shareIndex: share.shareIndex,
      );
      confirmed.add(key);
    }
    return rust_wire.ShareTrackingPassReportView(
      confirmed: confirmed,
      resubmitted: const [],
      ambiguous: const [],
      unrecoverable: const [],
      cancelled: false,
      nextDelaySeconds: null,
      unconfirmedAtEntry: 0,
    );
  }

  @override
  void onShareTrackingCancelled() {}

  @override
  Future<rust_api.ApiVotingHelperPreflight> preflightVotingHelpers({
    required FakeHelperDeliveryScope scope,
    required List<String> configuredHelperUrls,
  }) async => rust_api.ApiVotingHelperPreflight(
    configuredHelperUrls: configuredHelperUrls,
    readyHelperUrls: configuredHelperUrls,
  );

  @override
  Future<void> prepareCommittedShareDelivery({
    required FakeHelperDeliveryScope scope,
    required int bundleIndex,
    required int proposalId,
    required rust_api.ApiVotingHelperPreflight preflight,
    required BigInt nowSeconds,
    required BigInt voteEndTimeSeconds,
    required List<int> proposalIds,
    BigInt? lastMomentBufferSeconds,
  }) async {
    _preparedHelperUrls['$bundleIndex:$proposalId'] = List<String>.of(
      preflight.readyHelperUrls,
    );
  }

  @override
  Future<rust_api.ApiShareBatchDeliveryReport> submitPreparedSharesToHelpers({
    required FakeHelperDeliveryScope scope,
    required int bundleIndex,
    required int proposalId,
    required List<String> configuredHelperUrls,
    required BigInt nowSeconds,
  }) async {
    final candidateServers = _preparedHelperUrls['$bundleIndex:$proposalId'];
    if (candidateServers == null) {
      throw StateError('helper delivery was not prepared');
    }
    final targetCount = _fakeShareTargetCount(candidateServers.length);
    final transport = helperTransport;
    final accepted = <String>[];
    for (final serverUrl in candidateServers) {
      if (accepted.length >= targetCount) break;
      try {
        if (transport != null) {
          await transport
              .postJson(Uri.parse('$serverUrl/shielded-vote/v1/shares'), {
                'proposal_id': proposalId,
                'share_index': 0,
                'submit_at': nowSeconds.toInt(),
              });
        }
        accepted.add(serverUrl);
      } catch (_) {
        // The crate moves on to the next helper.
      }
    }
    final submission = rust_api.ApiShareSubmissionReport(
      acceptedUrls: accepted,
      ambiguousUrls: const [],
      targetCount: targetCount,
    );
    _persistShareDelivery(
      roundId: scope.roundId,
      bundleIndex: bundleIndex,
      proposalId: proposalId,
      shareIndex: 0,
      acceptedUrls: submission.acceptedUrls,
      ambiguousUrls: submission.ambiguousUrls,
      targetCount: submission.targetCount,
      // Keep this widget fake immediately eligible for the subsequent tracking
      // pass; delivery timing is covered in the SDK helper-delivery tests.
      submitAt: BigInt.zero,
    );
    return rust_api.ApiShareBatchDeliveryReport(
      deliveries: [
        rust_api.ApiShareDeliveryOutcome(shareIndex: 0, submission: submission),
      ],
      pendingShareIndices: Uint32List(0),
      cancelled: false,
      legacyBestEffort: false,
    );
  }

  Future<int> _trackingFlags({
    required FakeShareDelegationRecord share,
    required BigInt nowSeconds,
    BigInt? voteEndTimeSeconds,
  }) async {
    final now = nowSeconds.toInt();
    final base = share.submitAt > BigInt.zero
        ? share.submitAt.toInt()
        : share.createdAt.toInt();
    var flags = 0;
    if (!share.confirmed && now >= base + 10) {
      flags |= 1;
    }
    final voteEnd = voteEndTimeSeconds?.toInt();
    if (!share.confirmed && voteEnd != null) {
      final remaining = (voteEnd - base).clamp(0, 1 << 31).toInt();
      final threshold = (remaining ~/ 4).clamp(30, 3600).toInt();
      if (now >= base + threshold && voteEnd > now + 10) {
        flags |= 2;
      }
    }
    return flags;
  }

  Future<void> markVoteSubmitted({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required int bundleIndex,
    required int proposalId,
    required String txHash,
  }) async {}

  void _recordVoteConfirmed({
    required int bundleIndex,
    required int proposalId,
    required String txHash,
    required int vanPosition,
    required BigInt vcTreePosition,
  }) {
    recoveryApi.state = _recoveryState(
      delegationWorkflows: [
        FakeDelegationRecovery(
          bundleIndex: bundleIndex,
          phase: rust_wire.WorkflowPhaseView.confirmed,
          txHash: 'delegation-tx',
          vanLeafPosition: BigInt.from(vanPosition),
        ),
      ],
      votes: [
        FakeVoteRecovery(
          bundleIndex: bundleIndex,
          proposalId: proposalId,
          choice: 0,
          phase: rust_wire.WorkflowPhaseView.confirmed,
          txHash: txHash,
          vcTreePosition: vcTreePosition,
          hasCommitmentBundle: true,
        ),
      ],
    );
    recoveryApi.roundPlan = null;
  }

  void _persistShareDelivery({
    required String roundId,
    required int bundleIndex,
    required int proposalId,
    required int shareIndex,
    required List<String> acceptedUrls,
    required List<String> ambiguousUrls,
    required int targetCount,
    required BigInt submitAt,
  }) {
    final current = recoveryApi.state;
    bool matches(FakeShareDelegationRecord share) {
      return share.roundId == roundId &&
          share.bundleIndex == bundleIndex &&
          share.proposalId == proposalId &&
          share.shareIndex == shareIndex;
    }

    final recorded = FakeShareDelegationRecord(
      roundId: roundId,
      bundleIndex: bundleIndex,
      proposalId: proposalId,
      shareIndex: shareIndex,
      sentToUrls: acceptedUrls,
      ambiguousUrls: ambiguousUrls,
      targetCount: targetCount,
      nullifier: Uint8List.fromList(List.filled(32, shareIndex + 1)),
      phase: rust_wire.WorkflowPhaseView.submittedShare,
      confirmed: false,
      submitAt: submitAt,
      createdAt: BigInt.zero,
    );
    final nextShares = [
      for (final share in current.shareDelegations)
        if (!matches(share)) share,
      recorded,
    ];
    final nextUnconfirmed = [
      for (final share in current.unconfirmedShareDelegations)
        if (!matches(share)) share,
      recorded,
    ];
    recoveryApi.state = _recoveryState(
      bundleCount: current.bundleCount,
      delegationWorkflows: current.delegation,
      votes: current.votes,
      commitmentBundles: current.commitmentBundles,
      shareWorkflows: current.shares,
      shareDelegations: nextShares,
      unconfirmedShareDelegations: nextUnconfirmed,
    );
    recoveryApi.roundPlan = null;
  }

  Future<void> _markShareConfirmed({
    required String dbPath,
    required String accountUuid,
    required String roundId,
    required int bundleIndex,
    required int proposalId,
    required int shareIndex,
  }) async {
    final current = recoveryApi.state;
    bool matches(FakeShareDelegationRecord share) {
      return share.roundId == roundId &&
          share.bundleIndex == bundleIndex &&
          share.proposalId == proposalId &&
          share.shareIndex == shareIndex;
    }

    FakeShareDelegationRecord confirmed(FakeShareDelegationRecord share) {
      return FakeShareDelegationRecord(
        roundId: share.roundId,
        bundleIndex: share.bundleIndex,
        proposalId: share.proposalId,
        shareIndex: share.shareIndex,
        sentToUrls: share.sentToUrls,
        ambiguousUrls: share.ambiguousUrls,
        targetCount: share.targetCount,
        nullifier: share.nullifier,
        phase: rust_frb_types.WorkflowPhaseView.confirmed,
        confirmed: true,
        submitAt: share.submitAt,
        createdAt: share.createdAt,
      );
    }

    final nextUnconfirmed = [
      for (final share in current.unconfirmedShareDelegations)
        if (!matches(share)) share,
    ];
    recoveryApi.state = FakeRoundRecoveryState(
      roundId: current.roundId,
      bundleCount: current.bundleCount,
      delegation: current.delegation,
      votes: current.votes,
      commitmentBundles: current.commitmentBundles,
      shares: current.shares,
      shareDelegations: [
        for (final share in current.shareDelegations)
          if (matches(share)) confirmed(share) else share,
      ],
      unconfirmedShareDelegations: nextUnconfirmed,
    );
    recoveryApi.roundPlan = null;
  }
}

class _GatedShareVotingHttpClient extends FakeVotingHttpClient {
  _GatedShareVotingHttpClient({required super.responses});

  final shareRequestStarted = Completer<void>();
  final allowShareResponse = Completer<void>();

  @override
  Future<VotingHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Duration? timeout,
  }) async {
    if (uri.path != '/shielded-vote/v1/shares') {
      return super.postJson(uri, body, timeout: timeout);
    }
    requests.add(
      FakeVotingHttpRequest('POST', uri, body: body, timeout: timeout),
    );
    if (!shareRequestStarted.isCompleted) {
      shareRequestStarted.complete();
    }
    await allowShareResponse.future;
    return jsonResponse({'status': 'queued', 'share_id': '0102'});
  }
}

class _RustApiFake implements RustLibApi {
  static bool failBatchEncoding = false;
  static int maxBatchMessages = 40;
  static int lastEncodedBatchMessageCount = 0;
  static BigInt? lastMaxFragmentLength;

  @override
  Future<List<String>> crateApiKeystoneEncodePcztUrParts({
    required List<int> pcztBytes,
    required BigInt maxFragmentLen,
  }) async {
    if (failBatchEncoding) {
      throw StateError('forced PCZT encoding failure');
    }
    return const ['ur:zcash-pczt/test'];
  }

  @override
  Future<Uint32List> crateApiKeystoneZcashSignBatchRoundMessageCounts({
    required String requestId,
    required List<rust_keystone_wallet.ZcashBatchMessageInput> messages,
    required int maxMessages,
  }) async {
    final roundLimit = maxMessages < maxBatchMessages
        ? maxMessages
        : maxBatchMessages;
    final counts = <int>[];
    for (var offset = 0; offset < messages.length; offset += roundLimit) {
      final remaining = messages.length - offset;
      counts.add(remaining < roundLimit ? remaining : roundLimit);
    }
    return Uint32List.fromList(counts);
  }

  @override
  Future<List<String>> crateApiKeystoneEncodeZcashSignBatchUrParts({
    required String requestId,
    required List<rust_keystone_wallet.ZcashBatchMessageInput> messages,
    required BigInt maxFragmentLen,
  }) async {
    if (failBatchEncoding) {
      throw StateError('forced batch encoding failure');
    }
    lastEncodedBatchMessageCount = messages.length;
    lastMaxFragmentLength = maxFragmentLen;
    return const ['ur:zcash-sign-batch/test'];
  }

  @override
  Future<rust_keystone.KeystoneSigResult>
  crateApiKeystoneDecodeZcashBatchSignResponse({
    required List<int> cbor,
    required String expectedRequestId,
    required List<String> messageIds,
  }) async {
    return rust_keystone.KeystoneSigResult(
      firmwareVersion: Uint8List.fromList(const [1, 0, 0]),
      requestId: Uint8List.fromList(utf8.encode(expectedRequestId)),
      results: [
        for (final messageId in messageIds)
          rust_keystone.KeystoneMsgSig(
            messageId: Uint8List.fromList(utf8.encode(messageId)),
            sigs: [
              rust_keystone.KeystoneActionSig(
                pool: 1,
                actionIndex: 0,
                sig: Uint8List.fromList(List.filled(64, 5)),
              ),
            ],
          ),
      ],
    );
  }

  @override
  bool crateApiSyncIsSyncRunning() => false;

  @override
  void crateApiSyncCancelFullSync() {}

  @override
  bool crateApiSyncIsMempoolObserverRunning() => false;

  @override
  void crateApiSyncStopMempoolObserver() {}

  @override
  Stream<rust_sync.ApiMempoolTxEvent> crateApiSyncStartMempoolObserver({
    required String dbPath,
    required String network,
    required String lightwalletdUrl,
  }) {
    return const Stream.empty();
  }

  @override
  Stream<rust_sync.ApiSyncProgressEvent> crateApiSyncStartFullSync({
    required String dbPath,
    required String lightwalletdUrl,
    required String network,
    required int mode,
    String? activeAccountUuid,
  }) {
    return const Stream.empty();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<int> _bytesFromHex(String hex) {
  return [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
}

rust_api.ApiSignedVoteCommitments _commitments({
  required String roundId,
  required int bundleIndex,
  required int proposalId,
  required int choice,
}) {
  return rust_api.ApiSignedVoteCommitments(
    bundleIndex: bundleIndex,
    commitments: [
      rust_wire.SignedVoteCommitmentView(
        proposalId: proposalId,
        wire: rust_wire.VoteCommitmentWire(
          vanNullifier: base64Encode(Uint8List.fromList(List.filled(32, 1))),
          voteAuthorityNoteNew: base64Encode(
            Uint8List.fromList(List.filled(32, 2)),
          ),
          voteCommitment: base64Encode(Uint8List.fromList(List.filled(32, 3))),
          proposalId: proposalId,
          proof: base64Encode(Uint8List.fromList(const [4])),
          voteRoundId: base64Encode(_bytesFromHex(roundId)),
          anchorHeight: 10,
          rVpk: base64Encode(Uint8List.fromList(List.filled(32, 13))),
          voteAuthSig: base64Encode(Uint8List.fromList(List.filled(64, 12))),
        ),
      ),
    ],
    batchDigest: null,
  );
}

// Riverpod exposes retained refresh/error values through provider updates.
// Construct that exact metadata here to exercise the post-frame race.
AsyncValue<T> _retainPrevious<T>(AsyncValue<T> next, AsyncValue<T> previous) {
  // ignore: invalid_use_of_internal_member
  return next.copyWithPrevious(previous);
}

class _RetainedRedirectSessionNotifier extends VotingSessionNotifier {
  void publish(VotingSessionState value) => state = AsyncData(value);

  _RetainedRedirectSessionNotifier(this.snapshot) : super(snapshot.roundId);
  final VotingSessionState snapshot;
  @override
  Future<VotingSessionState> build() async => snapshot;
  @override
  Future<BigInt?> refreshEligibleWeight() async => null;
  void interrupt({required bool error}) {
    state = _retainPrevious(
      error
          ? AsyncError<VotingSessionState>(
              StateError('Refresh failed'),
              StackTrace.current,
            )
          : const AsyncLoading<VotingSessionState>(),
      state,
    );
  }

  void resume() => state = AsyncData(snapshot);
}

class _RetainedRedirectAccountNotifier extends _MnemonicAccountNotifier {
  void interrupt({required bool error}) {
    state = _retainPrevious(
      error
          ? AsyncError<AccountState>(
              StateError('Account refresh failed'),
              StackTrace.current,
            )
          : const AsyncLoading<AccountState>(),
      state,
    );
  }

  void resume() => state = AsyncData(_bootstrap.initialAccountState);
}

class _TestPrivacyModeNotifier extends PrivacyModeNotifier {
  _TestPrivacyModeNotifier(this.initial);

  final bool initial;

  @override
  bool build() => initial;

  @override
  Future<void> set(bool enabled) async => state = enabled;
}

/// Masking a bare amount with a denominated helper doubles the unit.
void _expectNoDoubledDenomination() {
  expect(find.textContaining('ZEC ZEC', findRichText: true), findsNothing);
  expect(find.bySemanticsLabel(RegExp('ZEC ZEC')), findsNothing);
}
