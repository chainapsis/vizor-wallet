import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/proxy_delegation_feature_config.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_presentation.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_providers.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_models.dart';
import 'package:zcash_wallet/src/features/voting/proxy/proxy_delegation_routes.dart';
import 'package:zcash_wallet/src/features/voting/proxy/screens/proxy_ballot_review.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/features/voting/voting_routes.dart';
import 'package:zcash_wallet/src/providers/voting/voting_session_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_guard_provider.dart';
import 'package:zcash_wallet/src/providers/voting/voting_submission_job_provider.dart';

import '../../../support/test_l10n.dart';
import 'support/mock_proxy_delegation.dart';
import 'support/proxy_test_harness.dart';

/// Opens the directory, chooses [shares] (handle to basis points, or null
/// for everything split evenly), then pushes the editor and, with [review],
/// the vote review with [answers].
Future<ProxyTestHarness> _pumpDraft(
  WidgetTester tester,
  Map<String, int?> shares, {
  ProxyMockScenario? scenario,
  bool review = false,
  VotingDraftState answers = const VotingDraftState(),
  MockProxyDelegation? backing,
}) async {
  final round = scenario ?? proxyTestScenario();
  final harness = await pumpProxyRoute(
    tester,
    proxyDelegateDirectoryRoute(kProxyTestRoundId),
    scenario: round,
    backing: backing,
    answers: answers,
  );
  final notifier = harness.container.read(
    proxyAllocationDraftProvider(kProxyTestKey).notifier,
  );
  for (final handle in shares.keys) {
    notifier.toggle(proxyEntry(round, handle));
  }
  if (shares.values.any((bps) => bps != null)) {
    notifier.setCustom(true);
    for (final (i, bps) in shares.values.indexed) {
      notifier.setPercent(i, bps);
    }
  }
  harness.router.push(proxyAllocationRoute(kProxyTestRoundId));
  await settleProxy(tester);
  if (review) {
    harness.router.go(votingReviewRoute(kProxyTestRoundId));
    await settleProxy(tester);
  }
  return harness;
}

/// The editable amount field of delegate [index].
Finder _amountField(int index) => find.descendant(
  of: find.byKey(ValueKey('proxy_allocation_amount_$index')),
  matching: find.byType(EditableText),
);

/// The text of the widget keyed [key].
String? _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data;

/// The mock repository, except that every commit is refused as [kind], as
/// zcash_voting refuses a bundle whose proxy batch could never be proved.
class _RefusingCommits extends MockProxyDelegation {
  _RefusingCommits(super.scenario, this.kind);

  /// The kind each commit is refused with.
  final ProxyDelegationErrorKind kind;

  @override
  Future<void> commit(
    ProxyAllocationRequest request, {
    required ProxyAllocationPreview confirmed,
    List<VotingDraftVote> answers = const [],
  }) async => throw ProxyDelegationError(kind: kind);
}

/// A backing whose planner gives the first delegate the leftover ballot,
/// as zcash_voting's does with a tied remainder.
class _RemainderToDelegate extends MockProxyDelegation {
  _RemainderToDelegate(super.scenario);

  @override
  Future<ProxyAllocationPreview> preview(
    ProxyAllocationRequest request,
  ) async {
    final floored = await super.preview(request);
    final first = floored.delegations.first;
    return ProxyAllocationPreview(
      delegations: [
        ProxyPreviewDelegation(
          delegateIndex: first.delegateIndex,
          ballots: first.ballots + BigInt.one,
        ),
        ...floored.delegations.skip(1),
      ],
      keptBallots: floored.keptBallots - BigInt.one,
      dcCount: floored.dcCount,
      bundleCount: floored.bundleCount,
      singleShare: floored.singleShare,
    );
  }
}

/// The [AppButton] keyed [key].
AppButton _button(WidgetTester tester, String key) =>
    tester.widget<AppButton>(find.byKey(ValueKey(key)));

void main() {
  group('PD-5 editor', () {
    testWidgets('the summary shows the planner\'s exact amounts, not the '
        'floored share', (tester) async {
      final scenario = proxyTestScenario(eligibleBallots: BigInt.from(101));
      await _pumpDraft(
        tester,
        const {'alice_votes': 5000},
        scenario: scenario,
        backing: _RemainderToDelegate(scenario),
      );
      expect(
        _text(tester, 'proxy_split_amount'),
        formatProxyBallotsNumber(BigInt.from(51)),
      );
      expect(
        _text(tester, 'proxy_split_rest'),
        testL10n.proxySplitRestForYou(formatProxyBallots(BigInt.from(50))),
      );
    });

    testWidgets('delegates half, previews the kept remainder and goes back '
        'to the questions', (tester) async {
      final scenario = proxyTestScenario();
      final alice = proxyEntry(scenario, 'alice_votes');
      final harness = await _pumpDraft(tester, {
        'alice_votes': null,
      }, scenario: scenario);
      expect(_text(tester, 'proxy_split_amount'), '50');
      expect(
        _text(tester, 'proxy_split_rest'),
        testL10n.proxySplitAllToDelegates,
      );

      await tester.tap(find.byKey(const ValueKey('proxy_split_half')));
      await settleProxy(tester);
      expect(_text(tester, 'proxy_split_amount'), '25');
      expect(
        _text(tester, 'proxy_split_rest'),
        'You answer the questions for the other 25 ZEC.',
      );
      expect(_text(tester, 'proxy_allocation_amount_${alice.index}'), '25 ZEC');
      expect(_button(tester, 'proxy_allocation_done').onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('proxy_allocation_done')));
      await settleProxy(tester);
      expect(
        harness.location,
        votingPollRoute(kProxyTestRoundId),
        reason: 'the split goes back to the round\'s questions',
      );
      final draft = harness.container.read(
        proxyAllocationDraftProvider(kProxyTestKey),
      );
      expect(draft.delegates.single.percentBps, 5000);
    });

    testWidgets('custom amounts start from the even split, set the total, '
        'and explain an amount past the voting power', (tester) async {
      final scenario = proxyTestScenario();
      final alice = proxyEntry(scenario, 'alice_votes');
      final dana = proxyEntry(scenario, 'dana_research');
      final harness = await _pumpDraft(tester, {
        'alice_votes': null,
        'dana_research': null,
      }, scenario: scenario);
      await tester.tap(find.byKey(const ValueKey('proxy_split_mode_custom')));
      await settleProxy(tester);
      expect(find.byKey(const ValueKey('proxy_split_half')), findsNothing);
      for (final entry in [alice, dana]) {
        expect(
          tester
              .widget<EditableText>(_amountField(entry.index))
              .controller
              .text,
          '25',
        );
      }

      await tester.enterText(_amountField(alice.index), '10');
      await settleProxy(tester);
      expect(_text(tester, 'proxy_split_amount'), '35');
      expect(
        _text(tester, 'proxy_split_rest'),
        'You answer the questions for the other 15 ZEC.',
      );

      await tester.enterText(_amountField(alice.index), '40');
      await settleProxy(tester);
      expect(find.text(testL10n.proxyAmountOver), findsOne);
      expect(_button(tester, 'proxy_allocation_done').onPressed, isNull);

      await tester.enterText(_amountField(alice.index), '10');
      await tester.tap(find.byKey(const ValueKey('proxy_split_mode_evenly')));
      await settleProxy(tester);
      final draft = harness.container.read(
        proxyAllocationDraftProvider(kProxyTestKey),
      );
      expect(draft.custom, isFalse);
      expect(draft.delegatedBps, 7000, reason: 'switching keeps the total');
    });

    testWidgets('a removed delegate leaves the rest, and Don\'t delegate drops '
        'the delegation', (tester) async {
      final scenario = proxyTestScenario();
      final alice = proxyEntry(scenario, 'alice_votes');
      final dana = proxyEntry(scenario, 'dana_research');
      final harness = await _pumpDraft(tester, {
        'alice_votes': null,
        'dana_research': null,
      }, scenario: scenario);
      await tester.tap(
        find.byKey(ValueKey('proxy_allocation_remove_${alice.index}')),
      );
      await settleProxy(tester);
      expect(
        find.byKey(ValueKey('proxy_allocation_row_${alice.index}')),
        findsNothing,
      );
      expect(_text(tester, 'proxy_allocation_amount_${dana.index}'), '50 ZEC');

      await tester.ensureVisible(
        find.byKey(const ValueKey('proxy_allocation_remove_delegation')),
      );
      await tester.tap(
        find.byKey(const ValueKey('proxy_allocation_remove_delegation')),
      );
      await settleProxy(tester);
      expect(harness.location, votingPollRoute(kProxyTestRoundId));
      expect(
        harness.container
            .read(proxyAllocationDraftProvider(kProxyTestKey))
            .delegates,
        isEmpty,
      );
    });

    testWidgets('reopening a custom split shows the amounts entered', (
      tester,
    ) async {
      final scenario = proxyTestScenario();
      final alice = proxyEntry(scenario, 'alice_votes');
      await _pumpDraft(tester, {'alice_votes': 2500}, scenario: scenario);
      expect(
        tester.widget<EditableText>(_amountField(alice.index)).controller.text,
        '12.5',
      );
    });

    testWidgets('explains a split the voting power cannot cover, and tries '
        'the preview again', (tester) async {
      final scenario = proxyTestScenario(eligibleBallots: BigInt.one);
      await _pumpDraft(tester, {
        'alice_votes': 5000,
        'bjorn_dev': 5000,
      }, scenario: scenario);
      expect(find.text(testL10n.proxyNotEnoughVotingPower), findsOne);
      expect(_button(tester, 'proxy_allocation_done').onPressed, isNull);

      scenario.round = ProxyRoundContext(
        voteEndTime: scenario.round.voteEndTime,
        eligibleBallots: BigInt.from(400),
      );
      final retry = find.text(testL10n.commonTryAgain);
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await settleProxy(tester);
      expect(find.text(testL10n.proxyNotEnoughVotingPower), findsNothing);
      expect(_button(tester, 'proxy_allocation_done').onPressed, isNotNull);
    });

    testWidgets('the editor says too late only once voting has ended', (
      tester,
    ) async {
      await _pumpDraft(tester, {
        'alice_votes': 5000,
      }, scenario: proxyTestScenario(voteEnd: kProxyTestNow));
      expect(find.byKey(const ValueKey('proxy_timing_too_late')), findsOne);
      expect(find.text(testL10n.proxyTooLate), findsOne);
      expect(_button(tester, 'proxy_allocation_done').onPressed, isNull);
    });
  });

  group('the vote review with a delegation', () {
    /// Opens the vote review for [shares] and [answers], by default an
    /// answer for the kept share.
    Future<ProxyTestHarness> pumpConfirm(
      WidgetTester tester, {
      ProxyMockScenario? scenario,
      Map<String, int?> shares = const {
        'alice_votes': 5000,
        'dana_research': 2500,
      },
      VotingDraftState answers = const VotingDraftState(choices: {1: 0}),
    }) => _pumpDraft(
      tester,
      shares,
      scenario: scenario,
      review: true,
      answers: answers,
    );

    testWidgets('a kept share without answers cannot be submitted', (
      tester,
    ) async {
      final harness = await pumpConfirm(
        tester,
        answers: const VotingDraftState(),
      );
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      expect(find.text(testL10n.proxyAnswerKeptShare), findsOne);
      expect(_button(tester, 'voting_confirm_submit_button').onPressed, isNull);
      expect(harness.mock.commits, isEmpty);
    });

    testWidgets('commits only after the finality checkbox, with the kept '
        'share\'s answers, then sends the delegation and the votes', (
      tester,
    ) async {
      final harness = await pumpConfirm(tester);
      expect(
        find.byKey(const ValueKey('voting_proposal_1_option_0')),
        findsOne,
      );
      expect(_button(tester, 'voting_confirm_submit_button').onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      await tester.tap(
        find.byKey(const ValueKey('voting_confirm_submit_button')),
      );
      await settleProxy(tester);
      expect(harness.mock.committedAnswers, [
        {1: 0},
      ]);
      expect(
        harness.mock.freshAvailability.last,
        isTrue,
        reason: 'the commit reads cached unspent notes again',
      );
      expect(harness.mock.commits.single.choices.map((c) => c.percentBps), [
        5000,
        2500,
      ]);
      expect(
        harness.location,
        votingStatusRoute(kProxyTestRoundId, accountUuid: kProxyTestAccount),
      );
      expect(harness.jobs.started, [
        kProxyTestRoundId,
      ], reason: 'the vote job sends the delegation first, then the casts');
      expect(
        harness.container
            .read(proxyAllocationDraftProvider(kProxyTestKey))
            .delegates,
        isEmpty,
      );
    });

    testWidgets('an unreviewed delegate shows its number and fingerprint '
        'inline, a reviewed one keeps them in the bubble', (tester) async {
      final scenario = proxyTestScenario();
      await pumpConfirm(
        tester,
        scenario: scenario,
        shares: const {'alice_votes': 5000, 'kofi_m': 2500},
      );
      for (final (handle, inline) in [
        ('alice_votes', false),
        ('kofi_m', true),
      ]) {
        final entry = proxyEntry(scenario, handle);
        Finder inRow(Finder matching) => find.descendant(
          of: find.byKey(ValueKey('proxy_review_row_${entry.index}')),
          matching: matching,
        );
        expect(
          inRow(
            find.text(formatProxyDelegateId(entry.index, entry.fingerprint)),
          ),
          inline ? findsOne : findsNothing,
          reason: handle,
        );
        expect(
          inRow(find.byKey(ValueKey('proxy_delegate_details_${entry.index}'))),
          inline ? findsNothing : findsOne,
          reason: handle,
        );
      }
    });

    testWidgets('everything delegated asks for no answers and drops any', (
      tester,
    ) async {
      final harness = await pumpConfirm(
        tester,
        shares: const {'alice_votes': 5000, 'dana_research': 5000},
        answers: const VotingDraftState(choices: {1: 0}),
      );
      expect(
        find.text('@alice_votes and @dana_research answer these for you'),
        findsOne,
      );
      expect(find.text(testL10n.proxyReviewAnswersTitle), findsNothing);
      expect(find.byKey(const ValueKey('proxy_review_kept')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      await tester.tap(
        find.byKey(const ValueKey('voting_confirm_submit_button')),
      );
      await settleProxy(tester);
      expect(harness.jobs.started, [kProxyTestRoundId]);
      final key = VotingSessionKey(
        roundId: kProxyTestRoundId,
        accountUuid: kProxyTestAccount,
      );
      expect(harness.container.read(votingDraftProvider(key)).isEmpty, isTrue);
    });

    testWidgets('a pause found right before commit records nothing', (
      tester,
    ) async {
      final scenario = proxyTestScenario();
      final harness = await pumpConfirm(tester, scenario: scenario);
      scenario.availability = const ProxyAvailability(
        kind: ProxyAvailabilityKind.paused,
        usedElsewhere: false,
      );
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      await tester.tap(
        find.byKey(const ValueKey('voting_confirm_submit_button')),
      );
      await settleProxy(tester);
      expect(find.byKey(const ValueKey('proxy_confirm_error')), findsOne);
      expect(find.text(testL10n.proxyPaused), findsOne);
      expect(harness.mock.commits, isEmpty);
      expect(harness.location, votingReviewRoute(kProxyTestRoundId));
      expect(harness.jobs.started, isEmpty);
    });

    testWidgets('a commit zcash_voting refuses says why and stays', (
      tester,
    ) async {
      final scenario = proxyTestScenario();
      final harness = await _pumpDraft(
        tester,
        const {'alice_votes': 5000, 'dana_research': 2500},
        scenario: scenario,
        review: true,
        answers: const VotingDraftState(choices: {1: 0}),
        backing: _RefusingCommits(
          scenario,
          ProxyDelegationErrorKind.alreadyVoted,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      await tester.tap(
        find.byKey(const ValueKey('voting_confirm_submit_button')),
      );
      await settleProxy(tester);
      expect(find.byKey(const ValueKey('proxy_confirm_error')), findsOne);
      expect(find.text(testL10n.proxyAlreadyStartedVoting), findsOne);
      expect(harness.location, votingReviewRoute(kProxyTestRoundId));
      expect(harness.jobs.started, isEmpty);
    });

    testWidgets('a delegate suspended after review sends the review back '
        'with the new check', (tester) async {
      final scenario = proxyTestScenario();
      final alice = proxyEntry(scenario, 'alice_votes');
      final harness = await _pumpDraft(
        tester,
        const {'alice_votes': 5000, 'dana_research': 2500},
        scenario: scenario,
        review: true,
        answers: const VotingDraftState(choices: {1: 0}),
      );
      expect(
        find.byKey(ValueKey('proxy_review_refused_${alice.index}')),
        findsNothing,
      );
      final checksBefore = harness.mock.checkCalls;
      scenario.checks[alice.index] = DelegateCheck.suspended;
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      await tester.tap(
        find.byKey(const ValueKey('voting_confirm_submit_button')),
      );
      await settleProxy(tester);

      expect(find.text(testL10n.proxyReviewChanged), findsOne);
      expect(
        harness.mock.checkCalls,
        checksBefore + 2,
        reason: "the commit's own check, then the review's again",
      );
      expect(harness.mock.commits, isEmpty);
      expect(
        find.byKey(ValueKey('proxy_review_refused_${alice.index}')),
        findsOne,
      );
      expect(_button(tester, 'voting_confirm_submit_button').onPressed, isNull);
      expect(harness.location, votingReviewRoute(kProxyTestRoundId));
      expect(harness.jobs.started, isEmpty);
    });

    testWidgets('a refused delegate blocks the commit', (tester) async {
      final scenario = proxyTestScenario();
      final alice = proxyEntry(scenario, 'alice_votes');
      scenario.checks[alice.index] = DelegateCheck.suspended;
      await pumpConfirm(tester, scenario: scenario);
      expect(
        find.byKey(ValueKey('proxy_review_refused_${alice.index}')),
        findsOne,
      );
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      expect(_button(tester, 'voting_confirm_submit_button').onPressed, isNull);
    });

    testWidgets('registry proofs no host verifies offer a retry', (
      tester,
    ) async {
      final scenario = proxyTestScenario()..checkCannotVerify = true;
      final harness = await pumpConfirm(tester, scenario: scenario);
      expect(
        find.byKey(const ValueKey('proxy_review_cannot_verify')),
        findsOne,
      );
      expect(find.text(testL10n.proxyCannotVerify), findsOne);
      await tester.tap(find.byKey(const ValueKey('proxy_finality_checkbox')));
      await settleProxy(tester);
      expect(_button(tester, 'voting_confirm_submit_button').onPressed, isNull);

      scenario.checkCannotVerify = false;
      await tester.ensureVisible(find.text(testL10n.commonTryAgain));
      await tester.tap(find.text(testL10n.commonTryAgain));
      await settleProxy(tester);
      expect(harness.mock.checkCalls, 2);
      expect(find.text(testL10n.proxyCannotVerify), findsNothing);
      expect(
        _button(tester, 'voting_confirm_submit_button').onPressed,
        isNotNull,
      );
    });
  });

  test('each account keeps its own delegation, and a submit stays with the '
      'account its review confirmed', () async {
    const other = VotingSessionKey(
      roundId: kProxyTestRoundId,
      accountUuid: 'account-2',
    );
    final scenario = proxyTestScenario();
    final repositories = <String, MockProxyDelegation>{};
    final container = ProviderContainer(
      overrides: [
        proxyDelegationFeatureEnabledProvider.overrideWithValue(true),
        proxyClockProvider.overrideWithValue(() => kProxyTestNow),
        proxyDelegatorClientProvider.overrideWith(
          (_, key) => repositories.putIfAbsent(
            key.accountUuid,
            () => MockProxyDelegation(scenario),
          ),
        ),
        proxyRegistryClientProvider.overrideWithValue(
          MockProxyDelegation(scenario),
        ),
        votingSubmissionSessionProvider(
          kProxyTestKey,
        ).overrideWith(() => ProxyTestSession(proxyTestSession(scenario))),
        votingSubmissionJobsProvider.overrideWith(RecordingSubmissionJobs.new),
      ],
    );
    addTearDown(container.dispose);
    container.listen(votingSubmissionSessionProvider(kProxyTestKey), (_, _) {});
    container.read(proxyAllocationDraftProvider(kProxyTestKey).notifier)
      ..toggle(proxyEntry(scenario, 'alice_votes'))
      ..setDelegated(5000);
    expect(container.read(proxyAllocationDraftProvider(other)).delegates, []);
    final preview = container.listen(
      proxyAllocationPreviewProvider(kProxyTestKey),
      (_, _) {},
    );
    addTearDown(preview.close);
    await container.read(proxyAllocationPreviewProvider(kProxyTestKey).future);
    final guards = <int>[];
    container.listen(
      votingSubmissionGuardProvider,
      (_, next) => guards.add(next.length),
    );

    expect(
      await submitProxyBallot(
        testL10n,
        container,
        key: kProxyTestKey,
        answers: const [
          VotingDraftVote(proposalId: 1, choice: 0, numOptions: 2),
        ],
      ),
      isNull,
    );
    expect(repositories[kProxyTestAccount]!.commits, hasLength(1));
    expect(repositories[other.accountUuid]?.commits ?? const [], isEmpty);
    expect(repositories[kProxyTestAccount]!.committedAnswers, [
      {1: 0},
    ]);
    expect(guards, [1, 0], reason: 'guarded from the start to the job');
    expect(
      (container.read(votingSubmissionJobsProvider.notifier)
              as RecordingSubmissionJobs)
          .accounts,
      [kProxyTestAccount],
    );
  });
}
