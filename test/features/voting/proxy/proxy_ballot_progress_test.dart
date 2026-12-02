import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import '../../../support/test_l10n.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_presentation.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_status_screen.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/features/voting/voting_routes.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_job_provider.dart';

import '../round_plan_test_utils.dart';
import 'support/mock_proxy_delegation.dart';
import 'support/proxy_test_harness.dart';
import 'support/proxy_values.dart';

const _key = VotingSessionKey(
  roundId: kProxyTestRoundId,
  accountUuid: kProxyTestAccount,
);

/// Delegations to Alice and Dana, each at [stage].
ApiProxyAllocation _progress(
  ProxyDelegationStage stage, {
  bool refusedByChain = false,
}) => proxyProgress(
  delegations: [
    for (final (index, handle) in const [(1, 'alice_votes'), (4, 'dana')])
      proxyView(
        delegateIndex: index,
        handle: handle,
        ballots: BigInt.from(100),
        stage: stage,
        ballot: proxyBallot(DelegateBallotKind.noBallotYet),
      ),
  ],
  refusedByChain: refusedByChain,
);

/// [proxyBallotProgress] of [delegation].
ProxyBallotProgress _rows(
  ApiProxyAllocation delegation, {
  bool castsVotes = false,
  int? ballotStep,
  bool ballotComplete = false,
  bool jobComplete = false,
}) => proxyBallotProgress(
  delegation: delegation,
  castsVotes: castsVotes,
  ballotStep: ballotStep,
  ballotComplete: ballotComplete,
  jobComplete: jobComplete,
);

/// Each row as `done`, `active` or `todo`, in order.
List<String> _marks(ProxyBallotProgress rows) => [
  for (var i = 0; i < rows.steps.length; i++)
    i < rows.current
        ? 'done'
        : i == rows.current && rows.running
        ? 'active'
        : 'todo',
];

/// The step rows on screen, as `label: mark`.
List<String> _shownRows(WidgetTester tester) => [
  for (final row in tester.widgetList<VotingStepRow>(
    find.byType(VotingStepRow),
  ))
    '${row.label}: ${row.complete
        ? 'done'
        : row.active
        ? 'active'
        : 'todo'}',
];

void main() {
  group('the rows of a ballot that carries a delegation', () {
    test('a delegation alone runs proving, delegating and finalizing, with '
        'no casting row', () {
      expect(_rows(_progress(ProxyDelegationStage.preparing)).steps, const [
        ProxyBallotStep.proving,
        ProxyBallotStep.delegating,
        ProxyBallotStep.finalizing,
      ]);
      expect(_marks(_rows(_progress(ProxyDelegationStage.preparing))), [
        'active',
        'todo',
        'todo',
      ]);
      expect(_marks(_rows(_progress(ProxyDelegationStage.submitting))), [
        'done',
        'active',
        'todo',
      ]);
      // Finalizing runs until the immediate share's reveal is confirmed.
      expect(_marks(_rows(_progress(ProxyDelegationStage.included))), [
        'done',
        'done',
        'active',
      ]);
      expect(_marks(_rows(_progress(ProxyDelegationStage.handedOff))), [
        'done',
        'done',
        'done',
      ]);
    });

    test('with the wallet\'s own answers the delegation goes first, then '
        'the casts, then finalizing', () {
      List<String> at(
        ProxyDelegationStage stage, {
        required int ballotStep,
        bool ballotComplete = false,
        bool jobComplete = false,
      }) => _marks(
        _rows(
          _progress(stage),
          castsVotes: true,
          ballotStep: ballotStep,
          ballotComplete: ballotComplete,
          jobComplete: jobComplete,
        ),
      );

      expect(
        _rows(
          _progress(ProxyDelegationStage.preparing),
          castsVotes: true,
          ballotStep: 0,
        ).steps,
        ProxyBallotStep.values,
      );
      expect(at(ProxyDelegationStage.preparing, ballotStep: 0), [
        'active',
        'todo',
        'todo',
        'todo',
      ]);
      expect(at(ProxyDelegationStage.submitting, ballotStep: 0), [
        'done',
        'active',
        'todo',
        'todo',
      ]);
      expect(at(ProxyDelegationStage.included, ballotStep: 1), [
        'done',
        'done',
        'active',
        'todo',
      ]);
      expect(
        at(ProxyDelegationStage.handedOff, ballotStep: 2, ballotComplete: true),
        ['done', 'done', 'done', 'active'],
      );
      expect(
        at(
          ProxyDelegationStage.handedOff,
          ballotStep: 2,
          ballotComplete: true,
          jobComplete: true,
        ),
        ['done', 'done', 'done', 'done'],
      );
    });

    test('a refusal holds the delegating row without moving it', () {
      final rows = _rows(
        _progress(ProxyDelegationStage.submitting, refusedByChain: true),
      );
      expect(rows.outcome, ProxyAllocationOutcome.refused);
      expect(_marks(rows), ['done', 'todo', 'todo']);
    });
  });

  group('the vote status rows', () {
    /// Pumps [content] in the app theme.
    Future<void> pump(WidgetTester tester, Widget content) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: Scaffold(body: content),
        ),
      );
    }

    testWidgets('casts that fail after the delegation landed retry like '
        'votes, with the delegation done', (tester) async {
      var retried = false;
      await pump(
        tester,
        VotingStatusContent(
          phase: VotingSessionPhase.error,
          errorMessage: 'Casting failed.',
          onRetry: () => retried = true,
          delegation: _rows(
            _progress(ProxyDelegationStage.handedOff),
            castsVotes: true,
            ballotStep: 1,
          ),
        ),
      );
      expect(_shownRows(tester), [
        'Proving voting authority: done',
        'Delegating to @alice_votes and @dana: done',
        'Casting votes and submitting shares: todo',
        'Finalizing submission: todo',
      ]);
      expect(find.text('Casting failed.'), findsOne);
      await tester.tap(find.text('Retry'));
      expect(retried, isTrue);
    });
  });

  group('the vote status screen with a committed delegation', () {
    /// How many times the delegator client was built.
    var clientBuilds = 0;

    /// Pumps the status screen for a [job] carrying [scenario]'s committed
    /// delegation, in a round created with proxy delegation unless
    /// [proxyRound] is false, where neither client may be built. The
    /// session's plan has an allocation when the round offers delegation
    /// and [scenario] has one.
    /// Only [_key]'s repository may be read. With [platformScreen], a
    /// stand-in phone progress screen prints what it is handed, the row
    /// under way marked "(under way)"; without it the screen draws
    /// desktop's step list.
    Future<ProviderContainer> pumpStatus(
      WidgetTester tester, {
      required ProxyMockScenario scenario,
      VotingSubmissionJobState? job,
      bool proxyRound = true,
      bool platformScreen = true,
    }) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      clientBuilds = 0;
      final container = ProviderContainer(
        overrides: [
          proxyClockProvider.overrideWithValue(() => kProxyTestNow),
          proxyDelegatorClientProvider.overrideWith((ref, key) {
            clientBuilds++;
            expect(proxyRound, isTrue, reason: 'a direct round reads no proxy');
            expect(key, _key, reason: 'only the shown account is read');
            return MockProxyDelegation(scenario);
          }),
          proxyRegistryClientProvider.overrideWith((_) {
            expect(proxyRound, isTrue, reason: 'a direct round reads no proxy');
            return MockProxyDelegation(scenario);
          }),
          if (job != null) ...[
            votingSubmissionJobsProvider.overrideWith(
              RecordingSubmissionJobs.new,
            ),
            votingSubmissionJobProvider(
              _key,
            ).overrideWith(() => FixedSubmissionJob(_key, job)),
          ],
          votingSubmissionJobSessionProvider(_key).overrideWithValue(
            AsyncValue.data(
              proxyTestSession(scenario, proxyRound: proxyRound).copyWith(
                roundPlan: apiRoundPlan(
                  roundId: kProxyTestRoundId,
                  pendingRecovery: false,
                  nextSteps: const [],
                  openProposals: Uint32List(0),
                  allDecided: true,
                  hasProxyAllocation: proxyRound && scenario.status != null,
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        initialLocation: votingStatusRoute(
          kProxyTestRoundId,
          accountUuid: kProxyTestAccount,
        ),
        routes: [
          GoRoute(
            path: '/voting/poll/:roundId/status',
            builder: (_, state) => Scaffold(
              body: VotingStatusView(
                roundId: state.pathParameters['roundId']!,
                accountUuid: state.uri.queryParameters['account'],
                submissionProgressBuilder: platformScreen
                    ? (_, presentation) => Column(
                        children: [
                          const Text('platform progress'),
                          if (presentation.warning case final warning?)
                            Text(warning),
                          for (final (i, row)
                              in (presentation.rows ?? const <String>[])
                                  .indexed)
                            Text(
                              i == presentation.activeRow
                                  ? '$row (under way)'
                                  : row,
                            ),
                        ],
                      )
                    : null,
              ),
            ),
          ),
          GoRoute(
            path: '/voting/poll/:roundId',
            builder: (_, _) => const Text('round'),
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
      await settleProxy(tester);
      return container;
    }

    /// A scenario with a committed delegation to Alice and Dana.
    ProxyMockScenario committed() {
      final scenario = proxyTestScenario();
      scenario.status = proxyStatus(scenario, [
        'alice_votes',
        'dana_research',
      ], stage: ProxyDelegationStage.submitting);
      return scenario;
    }

    testWidgets('hands the platform progress screen the delegation\'s rows', (
      tester,
    ) async {
      await pumpStatus(
        tester,
        scenario: committed(),
        job: const VotingSubmissionJobState(
          key: _key,
          status: VotingSubmissionJobStatus.running,
        ),
      );
      expect(find.text('platform progress'), findsOne);
      expect(
        tester
            .widgetList<Text>(find.byType(Text))
            .skip(1)
            .map((text) => text.data),
        [
          'Proving voting authority',
          'Delegating to @alice_votes and @dana_research (under way)',
          'Casting votes and submitting shares',
          'Finalizing submission',
        ],
      );
    });

    testWidgets('a refused delegation warns on the platform screen that it '
        'keeps trying', (tester) async {
      final scenario = committed();
      scenario.status = proxyProgress(
        delegations: scenario.status!.delegations,
        refusedByChain: true,
      );
      await pumpStatus(
        tester,
        scenario: scenario,
        job: const VotingSubmissionJobState(
          key: _key,
          status: VotingSubmissionJobStatus.running,
        ),
      );
      expect(find.text(testL10n.proxyRefused), findsOne);
      expect(
        find.text('Delegating to @alice_votes and @dana_research (under way)'),
        findsOne,
      );
    });

    testWidgets('a refused delegation shows one notice that it keeps '
        'trying', (tester) async {
      final scenario = committed();
      scenario.status = proxyProgress(
        delegations: scenario.status!.delegations,
        refusedByChain: true,
      );
      await pumpStatus(
        tester,
        platformScreen: false,
        scenario: scenario,
        job: const VotingSubmissionJobState(
          key: _key,
          status: VotingSubmissionJobStatus.running,
        ),
      );
      expect(find.byKey(const ValueKey('proxy_progress_refused')), findsOne);
      expect(find.text(testL10n.proxyRefused), findsOne);
      expect(
        find.text('Delegating to @alice_votes and @dana_research'),
        findsOne,
      );
    });

    testWidgets('a direct ballot in a round with delegation reads nothing '
        'of delegation', (tester) async {
      await pumpStatus(
        tester,
        scenario: proxyTestScenario(),
        job: const VotingSubmissionJobState(
          key: _key,
          status: VotingSubmissionJobStatus.running,
        ),
      );
      expect(find.text('platform progress'), findsOne);
      expect(find.textContaining('Delegating to'), findsNothing);
      expect(clientBuilds, 0);
    });

    testWidgets('in a round without delegation the rows are the vote\'s '
        'own and nothing of delegation is read', (tester) async {
      await pumpStatus(
        tester,
        scenario: committed(),
        proxyRound: false,
        job: const VotingSubmissionJobState(
          key: _key,
          status: VotingSubmissionJobStatus.running,
        ),
      );
      expect(find.text('platform progress'), findsOne);
      expect(find.textContaining('Delegating to'), findsNothing);
    });
  });
}
