@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/voting/voting_message.dart';
import 'package:zcash_wallet/src/features/voting/screens/mobile/mobile_voting_screens.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_proposal_detail_screen.dart';
import 'package:zcash_wallet/src/features/voting/voting_response_status.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_results_screen.dart';
import 'package:zcash_wallet/src/features/voting/voting_flow_models.dart';
import 'package:zcash_wallet/src/features/voting/widgets/voting_metadata_widgets.dart';
import 'package:zcash_wallet/src/features/voting/widgets/voting_pane_scroll_area.dart';
import 'package:zcash_wallet/src/services/native_modal_corners.dart';
import 'package:zcash_wallet/widgetbook/voting_use_cases.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/test_l10n.dart';

// SDK text is only logged; the screen shows the session summary.
final _eligibilityErrorText = testL10n.votingErrorSessionFailed;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeModalCorners.channel,
      (_) async => null,
    );
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeModalCorners.channel,
      null,
    );
  });
  setUpAll(loadFigmaCompareFonts);

  testWidgets(
    'restored participation blocks review and offers an explicit retry',
    (tester) async {
      var retries = 0;
      await _pumpMobileFixture(
        tester,
        (_) => MobileVotingScaffold(
          title: 'Coinholder voting',
          child: VotingActivePollContent(
            showDesktopToolbar: false,
            roundId: 'used',
            title: 'Used round',
            snapshotHeight: 100,
            description: '',
            forumUri: null,
            endDate: null,
            votingPowerZatoshi: BigInt.zero,
            votingPowerPreparing: false,
            votingEligibilityConfirmed: false,
            answersEditable: false,
            votingEligibilityMessage: null,
            votingEligibilityErrorMessage: null,
            onVotingEligibilityRetry: () {},
            proposals: const [
              VotingProposalView(
                id: 1,
                title: 'Question',
                description: '',
                options: [VotingOptionView(index: 0, label: 'Yes')],
              ),
            ],
            draft: const VotingDraftState(),
            onChoice: (_, _) {},
            participationUnavailable: true,
            onParticipationRetry: () => retries++,
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('voting_participation_unavailable')),
        findsOneWidget,
      );
      await tester.tap(find.text('Check again'));
      expect(retries, 1);
      final action = tester.widget<AppButton>(
        find.widgetWithText(AppButton, 'Unavailable'),
      );
      expect(action.onPressed, isNull);
    },
  );

  testWidgets('poll list matches Figma eligibility and active card geometry', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingPollsEligibilityUseCase);
    final ineligible = find.byKey(
      const ValueKey('voting_poll_card_nu7-ineligible'),
    );
    final active = find.byKey(const ValueKey('voting_poll_card_nu7-active'));
    expect(tester.getTopLeft(ineligible), const Offset(20, 139));
    expect(tester.getSize(ineligible), const Size(353, 285.5));
    expect(tester.getTopLeft(active), const Offset(20, 448.5));
    expect(tester.getSize(active), const Size(353, 222.5));
    final label = tester.widget<Text>(find.text('Not eligible for this round'));
    expect(label.style?.color, AppThemeData.dark.colors.text.destructive);
    expect(label.style?.fontSize, 16);
    final action = find.byKey(
      const ValueKey('voting_poll_action_nu7-ineligible'),
    );
    expect(
      find.descendant(of: action, matching: find.text('View')),
      findsOneWidget,
    );
    expect(tester.widget<AppButton>(action).variant, AppButtonVariant.primary);
    expect(tester.widget<AppButton>(action).onPressed, isNotNull);
    final forum = find.byType(VotingForumLinkButton);
    expect(tester.getRect(forum).right, tester.getRect(ineligible).right - 16);
    expect(tester.getSize(forum).height, 24);
    expect(tester.widget<VotingForumLinkButton>(forum).mobilePollList, isTrue);
    expect(
      tester
          .widget<AppButton>(
            find.descendant(of: forum, matching: find.byType(AppButton)),
          )
          .contentPadding,
      const EdgeInsets.only(left: 8),
    );
    await tester.drag(find.byType(VotingPaneListView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('Voted'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);
    expect(find.text('Closed'), findsOneWidget);
    expect(find.text('View results'), findsOneWidget);
    final votedDate = find.descendant(
      of: find.byKey(const ValueKey('voting_poll_card_snack-governance-voted')),
      matching: find.text('Closes Aug 24'),
    );
    expect(votedDate, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(votedDate).didExceedMaxLines,
      isFalse,
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('voting_poll_card_snack-governance-voted')),
      ),
      const Size(353, 248.5),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('voting_poll_card_snack-governance-closed')),
      ),
      const Size(353, 248.5),
    );
    expect(tester.takeException(), isNull);
  });

  for (final (width, scale) in [
    (320.0, 1.0),
    (320.0, 1.3),
    (360.0, 1.0),
    (393.0, 1.0),
  ]) {
    testWidgets('poll dates remain visible at width $width and scale $scale', (
      tester,
    ) async {
      await _pumpMobileFixture(
        tester,
        buildMobileVotingPollsEligibilityUseCase,
        size: Size(width, 667),
        textScaler: TextScaler.linear(scale),
      );
      void expectFullDate(String roundId, String date) {
        final card = find.byKey(ValueKey('voting_poll_card_$roundId'));
        final label = find.descendant(of: card, matching: find.text(date));
        expect(label, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(label);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(
          tester.getRect(card).contains(tester.getRect(label).bottomRight),
          isTrue,
        );
      }

      expect(find.text('Not eligible for this round'), findsOneWidget);
      expect(find.text('View'), findsOneWidget);
      expectFullDate('nu7-ineligible', 'Closes Aug 24');
      await tester.drag(
        find.byType(VotingPaneListView),
        const Offset(0, -1200),
      );
      await tester.pumpAndSettle();
      expect(find.text('View results'), findsOneWidget);
      expectFullDate('snack-governance-voted', 'Closes Aug 24');
      expectFullDate('snack-governance-closed', 'Aug 24');
      expect(tester.takeException(), isNull);
    });
  }

  for (final eligible in [true, false]) {
    for (final brightness in Brightness.values) {
      for (final width in [320.0, 393.0]) {
        testWidgets(
          'round metadata precedes description: eligible=$eligible, $brightness, width=$width',
          (tester) async {
            await _pumpMobileFixture(
              tester,
              eligible
                  ? buildMobileVotingEligibleUseCase
                  : buildMobileVotingIneligibleUseCase,
              size: Size(width, 852),
              brightness: brightness,
            );
            final title = find.text('[TEST] Very Serious Snack Governance 3');
            final description = find.byType(VotingExpandableText).first;
            final date = find.text('Ends Aug 24, 2026');
            final remaining = find.textContaining(
              RegExp(r'^(Ends today|1 day left|\d+ days left)$'),
            );
            final power = find.text('Voting power 0.375 ZEC');
            expect(power, eligible ? findsOneWidget : findsNothing);
            expect(remaining, findsNothing);
            for (final label in [date, if (eligible) power]) {
              expect(label, findsOneWidget);
              expect(
                tester.getTopLeft(label).dy,
                greaterThan(tester.getBottomLeft(title).dy),
              );
              expect(
                tester.getBottomLeft(label).dy,
                lessThan(tester.getTopLeft(description).dy),
              );
              expect(
                tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
                isFalse,
              );
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final (builder, message, power) in [
    (
      buildMobileVotingPrivacyTrimUseCase,
      '0.125 ZEC is left out of this vote '
          'to keep your submission less identifiable.',
      'Voting power 0.375 ZEC',
    ),
    (
      buildMobileVotingEligibilityErrorUseCase,
      _eligibilityErrorText,
      'Voting power unavailable',
    ),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'notice stays below power and above description: $power, $brightness',
        (tester) async {
          await _pumpMobileFixture(
            tester,
            builder,
            size: const Size(320, 852),
            brightness: brightness,
          );
          final notice = find.text(message);
          final description = find.byType(VotingExpandableText).first;
          expect(notice, findsOneWidget);
          expect(
            tester.getTopLeft(notice).dy,
            greaterThan(tester.getBottomLeft(find.text(power)).dy),
          );
          expect(
            tester.getBottomLeft(notice).dy,
            lessThan(tester.getTopLeft(description).dy),
          );
          expect(
            tester.renderObject<RenderParagraph>(notice).didExceedMaxLines,
            isFalse,
          );
          final noticeRect = tester.getRect(notice);
          final collapsedDescriptionHeight = tester.getSize(description).height;
          await tester.tap(find.text('Show description'));
          await tester.pumpAndSettle();
          expect(
            tester.getSize(description).height,
            greaterThan(collapsedDescriptionHeight),
          );
          expect(tester.getRect(notice), noticeRect);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('ineligible detail keeps round timing but hides voting power', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingIneligibleUseCase);

    // An inner page: the small title, not the tab roots' serif.
    final header = tester.widget<Text>(find.text('Coinholder voting'));
    expect(header.style?.fontFamily, AppTypography.headlineSmall.fontFamily);
    expect(header.style?.fontSize, AppTypography.headlineSmall.fontSize);
    final badge = find.byKey(const ValueKey('voting_detail_ineligible_badge'));
    expect(badge, findsOneWidget);
    expect(tester.getTopLeft(badge).dy, 140.5);
    expect(
      tester.getTopLeft(find.byType(VotingProposalCard)),
      const Offset(20, 406),
    );
    expect(find.textContaining('Voting power'), findsNothing);
    expect(find.text('Ends Aug 24, 2026'), findsOneWidget);
    expect(
      find.textContaining(RegExp(r'^(Ends today|1 day left|\d+ days left)$')),
      findsNothing,
    );
    expect(find.text('·'), findsNothing);
    expect(tester.getTopLeft(find.text('Show description')).dx, 40);
    final option = find.byKey(const ValueKey('voting_proposal_1_option_1'));
    expect(tester.getTopLeft(option), const Offset(36, 713));
    expect(tester.getSize(option), const Size(321, 115));
    expect(
      tester
          .widget<Opacity>(
            find.descendant(of: option, matching: find.byType(Opacity)).first,
          )
          .opacity,
      1,
    );
    final label = find.descendant(of: option, matching: find.byType(Text));
    expect(tester.getSize(label).width, 297);
    expect(tester.widget<Text>(label).style?.fontWeight, FontWeight.w400);

    await tester.tap(find.text('Show description'));
    await tester.pumpAndSettle();
    expect(find.text('Hide description'), findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(VotingProposalCard)),
      const Offset(20, 406),
    );
    await tester.tap(find.text('Hide description'));
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(find.text('Not eligible for this voting round'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('voting_selected_choice_indicator')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('voting_ineligible_close')));
    await tester.pumpAndSettle();

    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -1000),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('voting_review_answers_button')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Not eligible for this voting round'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ineligible modal matches Figma geometry and styled live values', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingIneligibleModalUseCase);
    expect(
      tester.getRect(find.byType(MobileModalCard)),
      const Rect.fromLTWH(16, 238.5, 361, 375),
    );
    final switchButton = find.byKey(
      const ValueKey('voting_ineligible_switch_account'),
    );
    final closeButton = find.byKey(const ValueKey('voting_ineligible_close'));
    expect(tester.getSize(switchButton), const Size(329, 50));
    expect(tester.getTopLeft(switchButton).dy, 469.5);
    expect(
      tester.getTopLeft(closeButton).dy - tester.getBottomLeft(switchButton).dy,
      12,
    );
    final text = tester.widget<Text>(find.textContaining('Voting requires'));
    expect(text.style?.fontSize, 16);
    expect(text.style?.height, 25 / 16);
    final span = text.textSpan! as TextSpan;
    expect(
      span.toPlainText(),
      'Voting requires at least one eligible shielded note bundle '
      'with 0.125 ZEC at snapshot block 3,459,350\n\nSwitch to an eligible account to vote.',
    );
    final amount = span.children!.cast<TextSpan>().singleWhere(
      (s) => s.text == '0.125 ZEC',
    );
    expect(amount.style?.color, AppThemeData.dark.colors.text.destructive);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ineligible modal preserves the actual no-funds reason and block',
    (tester) async {
      await _pumpMobileFixture(
        tester,
        (_) => const VotingIneligibleDialog(
          message: VotingEligibilityFailure(
            VotingEligibilityFailureKind.noSpendableNotes,
            snapshotHeight: 123456,
          ),
        ),
      );
      final text = tester.widget<Text>(
        find.textContaining('It had no eligible'),
      );
      expect(
        text.textSpan!.toPlainText(),
        contains('snapshot block 123,456\n\nSwitch'),
      );
      expect(text.textSpan!.toPlainText(), isNot(contains('0.125')));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('short viewport and enlarged text keep modal actions reachable', (
    tester,
  ) async {
    await _pumpMobileFixture(
      tester,
      // Only the modal is under test; retain the existing background scale.
      (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
        child: Builder(builder: buildMobileVotingIneligibleUseCase),
      ),
      size: const Size(320, 480),
      textScaler: const TextScaler.linear(2),
    );
    final option = find.byKey(const ValueKey('voting_proposal_1_option_1'));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('voting_ineligible_switch_account')),
          )
          .height,
      100,
    );
    final close = find.byKey(const ValueKey('voting_ineligible_close'));
    await tester.ensureVisible(close);
    await tester.pumpAndSettle();
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(VotingIneligibleDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('top close and scrim dismiss without opening account selection', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingIneligibleUseCase);
    final option = find.byKey(const ValueKey('voting_proposal_1_option_1'));
    await tester.tap(option);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Close').first);
    await tester.pumpAndSettle();
    expect(find.byType(VotingIneligibleDialog), findsNothing);
    await tester.tap(option);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 200));
    await tester.pumpAndSettle();
    expect(find.byType(VotingIneligibleDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets(
      'compact ineligible detail expands safely at text scale $scale',
      (tester) async {
        await _pumpMobileFixture(
          tester,
          buildMobileVotingIneligibleUseCase,
          size: const Size(320, 667),
          textScaler: TextScaler.linear(scale),
        );
        final card = find.byType(VotingProposalCard);
        final collapsedTop = tester.getTopLeft(card).dy;
        await tester.tap(find.text('Show description'));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(card).dy, greaterThan(collapsedTop));
        expect(find.byType(VotingForumLinkButton), findsOneWidget);
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -1600),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('voting_review_answers_button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Not eligible for this voting round'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'unknown eligibility keeps retry context without an ineligible badge',
    (tester) async {
      var retries = 0;
      await _pumpMobileFixture(
        tester,
        (_) => MobileVotingScaffold(
          title: 'Coinholder voting',
          child: VotingActivePollContent(
            showDesktopToolbar: false,
            roundId: 'retry',
            title: 'Retry round',
            snapshotHeight: 100,
            description: '',
            forumUri: Uri.parse('https://forum.zcashcommunity.com'),
            endDate: DateTime(2026, 8, 24),
            votingPowerZatoshi: null,
            votingPowerPreparing: false,
            votingEligibilityConfirmed: false,
            answersEditable: false,
            votingEligibilityMessage: const VotingLiteralMessage(
              'Unable to check voting eligibility.',
            ),
            votingEligibilityErrorMessage: null,
            onVotingEligibilityRetry: () => retries++,
            proposals: const [
              VotingProposalView(
                id: 1,
                title: 'Question',
                description: '',
                options: [VotingOptionView(index: 1, label: 'Yes')],
              ),
            ],
            draft: const VotingDraftState(),
            onChoice: (_, _) =>
                fail('Unknown eligibility must not accept choices'),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('voting_detail_ineligible_badge')),
        findsNothing,
      );
      expect(find.text(_eligibilityErrorText), findsOneWidget);
      expect(find.text('Ends Aug 24, 2026'), findsOneWidget);
      expect(find.byType(VotingForumLinkButton), findsOneWidget);
      await tester.tap(find.text('Yes'));
      await tester.tap(find.text('Retry eligibility'));
      expect(retries, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unknown eligibility does not repeat the unavailable voting power label',
    (tester) async {
      var retries = 0;
      await _pumpMobileFixture(
        tester,
        (_) => MobileVotingScaffold(
          title: 'Coinholder voting',
          child: VotingActivePollContent(
            showDesktopToolbar: false,
            roundId: 'unavailable',
            title: 'Unavailable round',
            snapshotHeight: 100,
            description: 'Round description',
            forumUri: null,
            endDate: DateTime(2026, 8, 24),
            votingPowerZatoshi: null,
            votingPowerPreparing: false,
            votingEligibilityConfirmed: false,
            answersEditable: false,
            votingEligibilityMessage: const VotingNotice(
              VotingNoticeKind.votingPowerUnavailable,
            ),
            votingEligibilityErrorMessage: null,
            onVotingEligibilityRetry: () => retries++,
            proposals: const [
              VotingProposalView(
                id: 1,
                title: 'Question',
                description: '',
                options: [VotingOptionView(index: 1, label: 'Yes')],
              ),
            ],
            draft: const VotingDraftState(),
            onChoice: (_, _) => fail('Unavailable voting must stay read-only'),
          ),
        ),
      );

      expect(find.text('Voting power unavailable'), findsOneWidget);
      expect(find.text('Voting power unavailable.'), findsNothing);
      await tester.tap(find.text('Retry eligibility'));
      expect(retries, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('selected proposal matches the mobile card geometry', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingProposalSelectedUseCase);

    final card = find.byType(VotingProposalCard);
    expect(card, findsOneWidget);
    expect(tester.getSize(card), const Size(361, 562));
    expect(
      find.byKey(const ValueKey('voting_selected_choice_indicator')),
      findsOneWidget,
    );
  });

  testWidgets('voted state exposes the Figma review details', (tester) async {
    await _pumpMobileFixture(tester, buildMobileVotingVotedUseCase);

    expect(find.byType(VotingPaneScrollView), findsOneWidget);
    expect(find.byType(VotingPaneListView), findsNothing);
    expect(find.text('Voted'), findsWidgets);
    expect(find.text('Show description'), findsOneWidget);
    expect(find.text('Vote locked'), findsOneWidget);
    expect(find.text('Delivering your responses'), findsOneWidget);
    expect(find.text('0.375 ZEC'), findsOneWidget);
  });

  testWidgets('voted detail shows when all responses are confirmed', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingVotedCompleteUseCase);
    expect(find.text('Vote locked'), findsOneWidget);
    expect(find.text('Your votes have been confirmed'), findsOneWidget);
    expect(find.text('Delivering your responses'), findsNothing);
  });

  testWidgets('voted detail eagerly lays out its bounded proposal set', (
    tester,
  ) async {
    final proposals = List.generate(
      6,
      (index) => VotingProposalView(
        id: index,
        title: 'Proposal $index',
        description: 'Description for proposal $index',
        options: const [
          VotingOptionView(index: 0, label: 'Yes'),
          VotingOptionView(index: 1, label: 'No'),
        ],
      ),
    );
    await _pumpMobileFixture(
      tester,
      (_) => MobileVotingScaffold(
        title: 'Voted',
        child: VotingVotedPollContent(
          responseStatus: VotingResponseStatus.endedUnconfirmed,
          showDesktopToolbar: false,
          roundTitle: 'Bounded voting round',
          snapshotHeight: 1,
          description: 'Round description',
          forumUri: null,
          votingPowerZatoshi: BigInt.zero,
          votingPowerPreparing: false,
          votedAt: null,
          proposals: proposals,
          choicesByProposalId: const {},
        ),
      ),
    );

    final status = find.text(
      'Voting ended with some responses still unconfirmed',
    );
    final style = tester.widget<Text>(status).style!;
    expect(style.fontSize, AppTypography.bodyMedium.fontSize);
    final paragraph = tester.renderObject<RenderParagraph>(status);
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(paragraph.size.height, greaterThan(style.fontSize! * style.height!));
    expect(find.byType(VotingProposalCard), findsNWidgets(proposals.length));
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    final initialMaxExtent = scrollable.position.maxScrollExtent;
    scrollable.position.jumpTo(initialMaxExtent / 2);
    await tester.pump();

    expect(scrollable.position.maxScrollExtent, initialMaxExtent);
  });

  testWidgets(
    'vote config names its source in a Settings row with 16pt outer margins',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await _pumpMobileFixture(tester, buildMobileVotingConfigDefaultUseCase);
        final modal = find.byKey(const ValueKey('mobile_voting_config_sheet'));
        final sourceRow = find.byKey(
          const ValueKey('mobile_voting_config_source_row'),
        );
        final toggle = find.byKey(
          const ValueKey('mobile_voting_test_rounds_toggle'),
        );
        final close = find.byKey(const ValueKey('mobile_voting_config_close'));
        final modalRect = tester.getRect(modal);
        // The sheet template's 24pt bottom padding.
        expect(modalRect.size, const Size(361, 417));
        expect(modalRect.left, 16);
        expect(393 - modalRect.right, 16);
        expect(852 - modalRect.bottom, 16);
        // Content geometry is relative to the modal; outer clearance is tested
        // independently so a margin change cannot hide an internal layout shift.
        Rect relativeRect(Finder finder) =>
            tester.getRect(finder).shift(-modalRect.topLeft);
        // A 60pt Settings row inside its card's 16pt side padding.
        expect(relativeRect(sourceRow), const Rect.fromLTWH(32, 144, 297, 60));
        expect(relativeRect(toggle), const Rect.fromLTWH(281, 244, 64, 28));
        expect(relativeRect(close), const Rect.fromLTWH(16, 343, 329, 50));
        // Two columns: the label, then the active source before the chevron.
        expect(
          find.descendant(of: sourceRow, matching: find.text('Source')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sourceRow, matching: find.text('Default')),
          findsOneWidget,
        );
        expect(
          tester.getTopLeft(find.text('Default')).dx,
          greaterThan(tester.getTopRight(find.text('Source')).dx),
        );
        final title = tester.widget<Text>(find.text('Vote config'));
        expect(title.style?.fontSize, 18);
        expect(title.style?.fontWeight, FontWeight.w600);
        // The sources themselves live one sheet down.
        expect(
          find.byKey(const ValueKey('mobile_voting_source_default')),
          findsNothing,
        );
        expect(
          tester.widget<AppButton>(close).variant,
          AppButtonVariant.secondary,
        );
        final toggleSemantics = find.bySemanticsLabel('Show test rounds');
        expect(toggleSemantics, findsOneWidget);
        expect(
          tester.getSemantics(toggleSemantics),
          matchesSemantics(
            label: 'Show test rounds',
            hasEnabledState: true,
            isEnabled: true,
            hasToggledState: true,
            isToggled: true,
            hasTapAction: true,
          ),
        );
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(toggleSemantics),
          matchesSemantics(
            label: 'Show test rounds',
            hasEnabledState: true,
            isEnabled: true,
            hasToggledState: true,
            isToggled: false,
            hasTapAction: true,
          ),
        );
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
    variant: TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('the Source sheet marks a source and offers Update', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingSourceUseCase);
    final modal = find.byKey(const ValueKey('mobile_voting_source_sheet'));
    final defaultSource = find.byKey(
      const ValueKey('mobile_voting_source_default'),
    );
    final community = find.byKey(
      const ValueKey('mobile_voting_source_community'),
    );
    final update = find.byKey(const ValueKey('mobile_voting_source_update'));
    final add = find.byKey(const ValueKey('mobile_voting_add_source'));
    final modalRect = tester.getRect(modal);
    Rect relativeRect(Finder finder) =>
        tester.getRect(finder).shift(-modalRect.topLeft);
    expect(relativeRect(defaultSource).left, 16);
    expect(relativeRect(defaultSource).width, 329);
    // The selected source's check: a 14pt mark centred in the radio card's
    // 24pt circle.
    Finder checkIn(Finder card) => find.descendant(
      of: card,
      matching: find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.check,
      ),
    );
    expect(relativeRect(checkIn(defaultSource)).size, const Size(14, 14));
    expect(relativeRect(checkIn(defaultSource)).left, 314);
    expect(checkIn(community), findsNothing);
    // One primary action applies the choice; adding a source is secondary.
    expect(tester.widget<AppButton>(update).variant, AppButtonVariant.primary);
    expect(tester.widget<AppButton>(add).variant, AppButtonVariant.secondary);
    // A tap only marks the source; nothing is applied until Update.
    await tester.tap(community);
    await tester.pumpAndSettle();
    expect(checkIn(community), findsOneWidget);
    expect(checkIn(defaultSource), findsNothing);
    expect(find.bySemanticsLabel('Edit Community'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final inset in [34.0, 48.0]) {
      testWidgets(
        'vote config respects $platform bottom inset $inset and keyboard',
        (tester) async {
          tester.view.viewPadding = FakeViewPadding(bottom: inset);
          tester.view.padding = FakeViewPadding(bottom: inset);
          await _pumpMobileFixture(
            tester,
            buildMobileVotingConfigDefaultUseCase,
          );
          final modal = find.byKey(
            const ValueKey('mobile_voting_config_sheet'),
          );
          final clearance = platform == TargetPlatform.iOS ? 16.0 : inset + 16;
          expect(852 - tester.getRect(modal).bottom, clearance);
          tester.view.viewInsets = const FakeViewPadding(bottom: 280);
          tester.view.padding = const FakeViewPadding();
          await tester.pumpAndSettle();
          expect(852 - 280 - tester.getRect(modal).bottom, 16);
          expect(
            find
                .byKey(const ValueKey('mobile_voting_config_close'))
                .hitTestable(),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  testWidgets('config editor and validation remain reachable above keyboard', (
    tester,
  ) async {
    await _pumpMobileFixture(
      tester,
      buildMobileVotingSourceUseCase,
      size: const Size(320, 667),
      textScaler: TextScaler.linear(1.4),
    );
    final add = find.byKey(const ValueKey('mobile_voting_add_source'));
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    // A custom source opens in its own sheet over the Source sheet.
    expect(
      find.byKey(const ValueKey('mobile_voting_custom_source_sheet')),
      findsOneWidget,
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    final save = find.byKey(const ValueKey('mobile_voting_source_save'));
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    expect(save.hitTestable(), findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final error = find.byKey(const ValueKey('mobile_voting_config_error'));
    expect(find.text('Enter a title and source URL.'), findsOneWidget);
    expect(
      tester.getBottomLeft(error).dy,
      lessThan(tester.getTopLeft(save).dy),
    );
    await tester.ensureVisible(error);
    await tester.pumpAndSettle();
    expect(error.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(error).dy, lessThan(667 - 280));
    expect(tester.takeException(), isNull);
  });

  testWidgets('results card matches the mobile geometry and selected vote', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingResultsUseCase);

    final card = find.byType(VotingResultCard);
    expect(card, findsOneWidget);
    expect(tester.getSize(card), const Size(361, 547));
    expect(find.byType(VotingForumLinkButton), findsOneWidget);
    expect(find.text('Your vote'), findsOneWidget);
    expect(find.text('490.36 ZEC'), findsWidgets);
  });

  testWidgets('long mobile result labels remain fully visible', (tester) async {
    const optionLabel =
        'Ship NU7 as soon as possible, removing any feature that is not '
        'implemented by the September 30th deadline.';
    const displayedOptionLabel = optionLabel;
    await _pumpMobileFixture(
      tester,
      (_) => const MobileVotingScaffold(
        title: 'Voting results',
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: VotingResultCard(
            proposal: VotingProposalView(
              id: 98,
              title: 'NU7 Scope and Readiness',
              description:
                  'How should features that are not ready by the deadline be '
                  'handled?',
              options: [VotingOptionView(index: 1, label: optionLabel)],
            ),
            tally: {1: 2.75},
            selectedChoice: 1,
          ),
        ),
      ),
    );

    final option = tester.widget<Text>(find.text(displayedOptionLabel));
    final row = find.byKey(const ValueKey('voting-result-98-option-1'));
    expect(option.maxLines, isNull);
    expect(option.overflow, isNull);
    expect(row, findsOneWidget);
    expect(tester.getSize(row).height, greaterThan(48));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'result summary and option rows match Figma with accurate totals',
    (tester) async {
      await _pumpMobileFixture(tester, buildMobileVotingResultsFullUseCase);
      final card = find.byType(VotingResultCard);
      expect(tester.getTopLeft(card), const Offset(20, 371));
      expect(tester.getSize(card), const Size(353, 832));
      expect(find.text('Voted'), findsOneWidget);
      expect(find.text('Results'), findsNothing);
      expect(find.text('985 ZEC (98.5%)'), findsOneWidget);
      expect(find.text('10 ZEC (1%)'), findsOneWidget);
      expect(find.text('5 ZEC (0.5%)'), findsOneWidget);
      expect(find.text('0 ZEC (0%)'), findsOneWidget);
      expect(find.text('1,000 ZEC'), findsOneWidget);
      final winner = find.text('Winner');
      final yours = find.text('Your vote');
      expect(tester.getTopLeft(winner).dx, 80);
      expect(tester.getTopLeft(yours).dx, 80);
      expect(
        tester.getTopLeft(find.text('985 ZEC (98.5%)')).dy,
        tester.getTopLeft(winner).dy,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('voting-result-1-option-1'))),
        const Size(321, 151),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('voting-result-1-option-2'))),
        const Size(321, 101),
      );
      final nav = tester.widget<Text>(find.text('Voting results'));
      expect(nav.style?.fontFamily, AppTypography.headlineSmall.fontFamily);
      expect(nav.style?.fontSize, AppTypography.headlineSmall.fontSize);
      await tester.tap(find.text('Show description'));
      await tester.pumpAndSettle();
      expect(find.text('Hide description'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('winning personal vote has a separate lower marker row', (
    tester,
  ) async {
    await _pumpMobileFixture(tester, buildMobileVotingResultsWinnerUseCase);
    final option = find.byKey(const ValueKey('voting-result-1-option-1'));
    final winner = find.descendant(of: option, matching: find.text('Winner'));
    final yours = find.descendant(of: option, matching: find.text('Your vote'));
    expect(winner, findsOneWidget);
    expect(yours, findsOneWidget);
    expect(tester.getTopLeft(yours).dx, tester.getTopLeft(winner).dx);
    expect(tester.getTopLeft(yours).dy - tester.getTopLeft(winner).dy, 36);
    expect(tester.getSize(option), const Size(321, 187));
    expect(find.text('985 ZEC (98.5%)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'mobile result options sort by raw tally and preserve source order for ties',
    (tester) async {
      await _pumpMobileFixture(
        tester,
        (_) => const MobileVotingScaffold(
          title: 'Voting results',
          child: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: VotingResultCard(
              proposal: VotingProposalView(
                id: 99,
                title: 'Question',
                description: '',
                options: [
                  VotingOptionView(index: 1, label: 'Low'),
                  VotingOptionView(index: 3, label: 'Tied first'),
                  VotingOptionView(index: 2, label: 'High'),
                  VotingOptionView(index: 4, label: 'Tied second'),
                ],
              ),
              tally: {1: 1, 2: 10, 3: 5, 4: 5},
              selectedChoice: 1,
            ),
          ),
        ),
      );

      Offset topLeft(int optionIndex) => tester.getTopLeft(
        find.byKey(ValueKey('voting-result-99-option-$optionIndex')),
      );

      expect(topLeft(2).dy, lessThan(topLeft(3).dy));
      expect(topLeft(3).dy, lessThan(topLeft(4).dy));
      expect(topLeft(4).dy, lessThan(topLeft(1).dy));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('voting-result-99-option-2')),
          matching: find.text('Winner'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('voting-result-99-option-1')),
          matching: find.text('Your vote'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final amounts in [
    <int, num>{1: 0, 2: 0},
    <int, num>{1: 4, 2: 4},
  ]) {
    testWidgets('zero and tied results do not invent a winner: $amounts', (
      tester,
    ) async {
      await _pumpMobileFixture(
        tester,
        (_) => MobileVotingScaffold(
          title: 'Voting results',
          child: VotingResultsContent(
            title: 'Round',
            snapshotHeight: 42,
            description: '',
            forumUri: null,
            proposals: const [
              VotingProposalView(
                id: 1,
                title: 'Question',
                description: '',
                options: [
                  VotingOptionView(index: 1, label: 'A'),
                  VotingOptionView(index: 2, label: 'B'),
                ],
              ),
            ],
            tallies: {1: amounts},
          ),
        ),
      );
      expect(find.text('Winner'), findsNothing);
      expect(find.text('Your vote'), findsNothing);
      expect(find.text('Voted'), findsNothing);
      expect(
        find.text(amounts[1] == 0 ? '0 ZEC (0%)' : '0.5 ZEC (50%)'),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('large result amounts and scaled copy fit a narrow viewport', (
    tester,
  ) async {
    await _pumpMobileFixture(
      tester,
      (_) => const MobileVotingScaffold(
        title: 'Voting results',
        child: SingleChildScrollView(
          padding: EdgeInsets.all(16),
          child: VotingResultCard(
            proposal: VotingProposalView(
              id: 1,
              title: 'Question',
              description: '',
              options: [
                VotingOptionView(
                  index: 1,
                  label: 'A long option with a large result',
                ),
              ],
            ),
            tally: {1: 168000000},
            selectedChoice: 1,
          ),
        ),
      ),
      size: const Size(320, 667),
      textScaler: TextScaler.linear(1.5),
    );
    expect(find.text('21,000,000 ZEC (100%)'), findsOneWidget);
    expect(find.text('Winner'), findsOneWidget);
    expect(find.text('Your vote'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('long mobile question and option copy remains fully visible', (
    tester,
  ) async {
    const title =
        'A proposal title that wraps across multiple lines on a mobile screen';
    const proposalDescription =
        'A proposal description that must remain fully visible even when it '
        'takes several lines to explain the question to the voter.';
    const optionLabel =
        'Ship NU7 as soon as possible, removing any feature that is not '
        'implemented by the September 30th deadline.';
    const optionDescription =
        'This option description is intentionally long enough to exceed two '
        'lines so the complete explanation remains available before voting.';
    const optionKey = ValueKey('voting_proposal_99_option_1');
    await _pumpMobileFixture(
      tester,
      (_) => MobileVotingScaffold(
        title: 'Coinholder voting',
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: VotingProposalCard(
            proposal: const VotingProposalView(
              id: 99,
              title: title,
              description: proposalDescription,
              zipNumber:
                  'ZIP-1000 ZIP-2000 ZIP-3000 ZIP-4000 ZIP-5000 ZIP-6000',
              options: [
                VotingOptionView(
                  index: 1,
                  label: optionLabel,
                  description: optionDescription,
                ),
              ],
            ),
            fallbackForumUri: Uri.parse('https://example.com/proposal'),
          ),
        ),
      ),
    );

    final metadata = find.textContaining('ZIP-1000');
    final proposalTitle = tester.widget<Text>(find.text(title));
    final description = tester.widget<Text>(find.text(proposalDescription));
    final option = tester.widget<Text>(find.text(optionLabel));
    final optionDescriptionText = tester.widget<Text>(
      find.text(optionDescription),
    );
    expect(metadata, findsOneWidget);
    expect(
      tester.getBottomLeft(metadata).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text(title)).dy),
    );
    expect(proposalTitle.maxLines, isNull);
    expect(proposalTitle.overflow, isNull);
    expect(description.maxLines, isNull);
    expect(description.overflow, isNull);
    expect(option.maxLines, isNull);
    expect(option.overflow, isNull);
    expect(optionDescriptionText.maxLines, isNull);
    expect(optionDescriptionText.overflow, isNull);
    expect(tester.getSize(find.byKey(optionKey)).height, greaterThan(94));
    expect(tester.getSize(find.byType(VotingForumLinkButton)).height, 24);
    expect(tester.takeException(), isNull);
  });

  testWidgets('selecting a mobile option preserves option layout', (
    tester,
  ) async {
    const proposalId = 101;
    const firstOptionKey = ValueKey('voting_proposal_${proposalId}_option_0');
    const secondOptionKey = ValueKey('voting_proposal_${proposalId}_option_1');
    const longLabel =
        'A long voting option whose available width must remain stable';
    int? selectedChoice;

    await _pumpMobileFixture(
      tester,
      (_) => StatefulBuilder(
        builder: (context, setState) => MobileVotingScaffold(
          title: 'Coinholder voting',
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: VotingProposalCard(
              proposal: const VotingProposalView(
                id: proposalId,
                title: 'Stable option geometry',
                description: 'Selection must not move surrounding content.',
                options: [
                  VotingOptionView(index: 0, label: longLabel),
                  VotingOptionView(
                    index: 1,
                    label: 'Option with details',
                    description:
                        'This option verifies that a taller row also stays fixed.',
                  ),
                ],
              ),
              selectedChoice: selectedChoice,
              onChoice: (choice) => setState(() => selectedChoice = choice),
            ),
          ),
        ),
      ),
    );

    final card = find.byType(VotingProposalCard);
    final firstOption = find.byKey(firstOptionKey);
    final secondOption = find.byKey(secondOptionKey);
    final label = find.text(longLabel);
    final initialCardRect = tester.getRect(card);
    final initialFirstOptionRect = tester.getRect(firstOption);
    final initialSecondOptionRect = tester.getRect(secondOption);
    final initialLabelRect = tester.getRect(label);
    final firstOptionInkWell = tester.widget<InkWell>(
      find.descendant(of: firstOption, matching: find.byType(InkWell)),
    );
    expect(firstOptionInkWell.splashFactory, NoSplash.splashFactory);
    expect(
      firstOptionInkWell.overlayColor?.resolve({WidgetState.pressed}),
      Colors.transparent,
    );
    expect(
      firstOptionInkWell.overlayColor?.resolve({WidgetState.focused}),
      isNull,
    );
    expect(tester.widget<Text>(label).style?.fontWeight, FontWeight.w400);

    await tester.tap(firstOption);
    await tester.pumpAndSettle();

    expect(tester.getRect(card), initialCardRect);
    expect(tester.getRect(firstOption), initialFirstOptionRect);
    expect(tester.getRect(secondOption), initialSecondOptionRect);
    expect(tester.getRect(label), initialLabelRect);
    expect(tester.widget<Text>(label).style?.fontWeight, FontWeight.w400);
    expect(
      find.byKey(const ValueKey('voting_selected_choice_indicator')),
      findsOneWidget,
    );

    await tester.tap(secondOption);
    await tester.pumpAndSettle();

    expect(tester.getRect(card), initialCardRect);
    expect(tester.getRect(firstOption), initialFirstOptionRect);
    expect(tester.getRect(secondOption), initialSecondOptionRect);
    expect(tester.getRect(label), initialLabelRect);
    expect(
      find.byKey(const ValueKey('voting_selected_choice_indicator')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('voted mobile state retains the no-proposals explanation', (
    tester,
  ) async {
    await _pumpMobileFixture(
      tester,
      (_) => MobileVotingScaffold(
        title: 'Voted',
        child: VotingVotedPollContent(
          responseStatus: VotingResponseStatus.confirmed,
          showDesktopToolbar: false,
          roundTitle: 'Empty voting round',
          snapshotHeight: 1,
          description: '',
          forumUri: null,
          votingPowerZatoshi: BigInt.zero,
          votingPowerPreparing: false,
          votedAt: null,
          proposals: const [],
          choicesByProposalId: const {},
        ),
      ),
    );

    expect(find.textContaining('No proposals'), findsOneWidget);
    expect(
      find.textContaining('This voting round does not contain any proposals.'),
      findsOneWidget,
    );
  });

  testWidgets('privacy mode masks voting power on mobile poll surfaces', (
    tester,
  ) async {
    Widget active({required bool privacyModeEnabled}) => MobileVotingScaffold(
      title: 'Coinholder voting',
      child: VotingActivePollContent(
        showDesktopToolbar: false,
        roundId: 'private',
        title: 'Private round',
        snapshotHeight: 100,
        description: '',
        forumUri: null,
        endDate: null,
        votingPowerZatoshi: BigInt.from(37_500_000),
        votingPowerPreparing: false,
        privacyModeEnabled: privacyModeEnabled,
        votingEligibilityConfirmed: true,
        answersEditable: true,
        votingEligibilityMessage: null,
        votingEligibilityErrorMessage: null,
        onVotingEligibilityRetry: () {},
        proposals: const [
          VotingProposalView(
            id: 1,
            title: 'Question',
            description: '',
            options: [VotingOptionView(index: 0, label: 'Yes')],
          ),
        ],
        draft: const VotingDraftState(),
        onChoice: (_, _) {},
      ),
    );
    Widget voted({required bool privacyModeEnabled}) => MobileVotingScaffold(
      title: 'Voted',
      child: VotingVotedPollContent(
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
    );
    void expectNoDoubledDenomination() {
      expect(find.textContaining('ZEC ZEC', findRichText: true), findsNothing);
      expect(find.bySemanticsLabel(RegExp('ZEC ZEC')), findsNothing);
    }

    await _pumpMobileFixture(tester, (_) => active(privacyModeEnabled: false));
    expect(find.text('Voting power 0.375 ZEC'), findsOneWidget);
    await _pumpMobileFixture(tester, (_) => active(privacyModeEnabled: true));
    expect(find.text('Voting power •••••• ZEC'), findsOneWidget);
    expect(find.textContaining('0.375'), findsNothing);
    expectNoDoubledDenomination();

    await _pumpMobileFixture(tester, (_) => voted(privacyModeEnabled: false));
    expect(find.text('0.375 ZEC'), findsOneWidget);
    await _pumpMobileFixture(tester, (_) => voted(privacyModeEnabled: true));
    expect(find.text('Voting power'), findsOneWidget);
    expect(find.text('•••••• ZEC'), findsOneWidget);
    expect(find.textContaining('0.375'), findsNothing);
    expectNoDoubledDenomination();
  });
}

Future<void> _pumpMobileFixture(
  WidgetTester tester,
  WidgetBuilder builder, {
  Size size = const Size(393, 852),
  TextScaler textScaler = TextScaler.noScaling,
  Brightness brightness = Brightness.dark,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      theme: ThemeData(brightness: brightness),
      builder: (context, child) => AppTheme(
        data: brightness == Brightness.dark
            ? AppThemeData.dark
            : AppThemeData.light,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: child!,
        ),
      ),
      home: Builder(builder: builder),
    ),
  );
  await tester.pumpAndSettle();
}
