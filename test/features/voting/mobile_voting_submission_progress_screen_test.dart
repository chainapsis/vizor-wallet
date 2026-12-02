@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/voting/screens/mobile/mobile_voting_submitted_screen.dart';
import 'package:zcash_wallet/src/features/voting/screens/mobile/mobile_voting_submission_progress_screen.dart';
import 'package:zcash_wallet/src/features/voting/screens/voting_status_screen.dart';
import 'package:zcash_wallet/src/providers/voting/voting_state.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../figma_compare/figma_compare_font_loader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFigmaCompareFonts);

  test('maps submission phases to the simplified three-step presentation', () {
    expect(
      votingSubmissionProgressStepFor(
        phase: VotingSessionPhase.resolvingPir,
        voteStepComplete: false,
        submissionJobComplete: false,
        submissionJobInFlight: true,
      ),
      VotingSubmissionProgressStep.provingAuthority,
    );
    expect(
      votingSubmissionProgressStepFor(
        phase: VotingSessionPhase.submittingShares,
        voteStepComplete: false,
        submissionJobComplete: false,
        submissionJobInFlight: true,
      ),
      VotingSubmissionProgressStep.castingVotes,
    );
    expect(
      votingSubmissionProgressStepFor(
        phase: VotingSessionPhase.done,
        voteStepComplete: true,
        submissionJobComplete: false,
        submissionJobInFlight: true,
      ),
      VotingSubmissionProgressStep.finalizing,
    );
  });

  testWidgets('renders the simplified three-step casting state', (
    tester,
  ) async {
    await _setMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        const MobileVotingSubmissionProgressScreen(
          activeStep: VotingSubmissionProgressStep.castingVotes,
          activeStepProgress: 0.25,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Don’t leave this window.'), findsOneWidget);
    expect(find.text('Submitting votes...'), findsOneWidget);
    expect(find.text('Proving voting authority'), findsOneWidget);
    expect(find.text('Casting votes and submitting shares'), findsOneWidget);
    expect(find.text('Finalizing submission'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final progressSemantics = tester.getSemantics(
      find.bySemanticsLabel('Active voting submission step progress'),
    );
    expect(progressSemantics.value, '25%');
    final progressTransition = tester.widget<TweenAnimationBuilder<double>>(
      find.ancestor(
        of: find.byKey(const ValueKey('mobile_voting_submission_active_step')),
        matching: find.byType(TweenAnimationBuilder<double>),
      ),
    );
    expect(progressTransition.duration, const Duration(milliseconds: 220));
    expect(progressTransition.curve, Curves.easeOutCubic);
    expect(
      find.byKey(
        const ValueKey(
          'mobile_voting_submission_step_provingAuthority_complete',
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_voting_submission_step_castingVotes_active'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(
        const ValueKey('mobile_voting_submission_step_finalizing_pending'),
      ),
      findsOneWidget,
    );

    final delegatingRow = find.byKey(
      const ValueKey('mobile_voting_submission_step_provingAuthority_complete'),
    );
    final connector = find.byKey(
      const ValueKey(
        'mobile_voting_submission_connector_after_provingAuthority',
      ),
    );
    expect(
      tester.getCenter(connector).dx,
      tester.getTopLeft(delegatingRow).dx + 12,
    );
  });

  testWidgets('draws a delegation\'s rows, wrapping a long one', (
    tester,
  ) async {
    await _setMobileViewport(tester);
    const delegating =
        'Delegating to @alice_votes, @bjorn_dev, @chidi_node, '
        '@dana_research and @emeka';
    await tester.pumpWidget(
      _app(
        const MobileVotingSubmissionProgressScreen(
          activeStep: VotingSubmissionProgressStep.provingAuthority,
          rows: [
            'Proving voting authority',
            delegating,
            'Casting votes and submitting shares',
            'Finalizing submission',
          ],
          activeRow: 1,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    for (final (i, state) in [
      'complete',
      'active',
      'pending',
      'pending',
    ].indexed) {
      expect(
        find.byKey(ValueKey('mobile_voting_submission_step_row${i}_$state')),
        findsOneWidget,
      );
    }
    expect(
      tester.getSize(find.text(delegating)).height,
      greaterThan(tester.getSize(find.text('Finalizing submission')).height),
    );
    expect(
      tester
          .getBottomLeft(
            find.byKey(const ValueKey('mobile_voting_submission_steps')),
          )
          .dy,
      lessThanOrEqualTo(
        tester
            .getTopLeft(
              find.byKey(
                const ValueKey('mobile_voting_submission_proof_notice'),
              ),
            )
            .dy,
      ),
    );
  });

  testWidgets('keeps the active progress ring at a stable size', (
    tester,
  ) async {
    await _setMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        const MobileVotingSubmissionProgressScreen(
          activeStep: VotingSubmissionProgressStep.provingAuthority,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      find.byKey(const ValueKey('mobile_voting_submission_active_step_pulse')),
      findsNothing,
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('mobile_voting_submission_active_step')),
      ),
      const Size.square(20),
    );
  });

  testWidgets('shows detail for a coordinated in-progress proof', (
    tester,
  ) async {
    await _setMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        const MobileVotingSubmissionProgressScreen(
          activeStep: VotingSubmissionProgressStep.provingAuthority,
          activeStepDetail:
              'Reusing an in-progress proof — 1 of 3 bundles proved',
        ),
      ),
    );

    expect(
      find.text('Reusing an in-progress proof — 1 of 3 bundles proved'),
      findsOneWidget,
    );
    expect(find.text('Don’t leave this window.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps the proof notice visible on a compact mobile height', (
    tester,
  ) async {
    await _setMobileViewport(
      tester,
      size: const Size(375, 667),
      viewPadding: const FakeViewPadding(top: 47, bottom: 34),
    );
    await tester.pumpWidget(
      _app(
        const MediaQuery(
          data: MediaQueryData(
            size: Size(375, 667),
            padding: EdgeInsets.only(top: 47, bottom: 34),
            viewPadding: EdgeInsets.only(top: 47, bottom: 34),
          ),
          child: MobileVotingSubmissionProgressScreen(
            activeStep: VotingSubmissionProgressStep.finalizing,
          ),
        ),
      ),
    );

    final notice = find.textContaining('Generating zero-knowledge proofs');
    expect(notice, findsOneWidget);
    expect(tester.getSize(find.byType(Scaffold)), const Size(375, 667));
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.byType(RawScrollbar), findsNothing);
    expect(
      tester
          .getSize(
            find.byKey(
              const ValueKey('mobile_voting_submission_progress_content'),
            ),
          )
          .height,
      490,
    );
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, 0);

    final contentRect = tester.getRect(
      find.byKey(const ValueKey('mobile_voting_submission_progress_content')),
    );
    final proofNoticeRect = tester.getRect(
      find.byKey(const ValueKey('mobile_voting_submission_proof_notice')),
    );
    expect(proofNoticeRect.size, const Size(269, 75));
    expect(proofNoticeRect.bottom, lessThanOrEqualTo(contentRect.bottom));
    final topGap =
        tester
            .getTopLeft(
              find.byKey(const ValueKey('mobile_voting_submission_notice')),
            )
            .dy -
        contentRect.top;
    final bottomGap = contentRect.bottom - proofNoticeRect.bottom;
    expect(topGap, closeTo(bottomGap, 0.01));
    expect(topGap, lessThan(AppSpacing.sm));
    expect(topGap, greaterThanOrEqualTo(AppSpacing.xxs));
    expect(tester.takeException(), isNull);
  });

  testWidgets('matches the Figma anchors at the reference mobile size', (
    tester,
  ) async {
    await _setMobileViewport(tester);
    await tester.pumpWidget(
      _app(
        const MediaQuery(
          data: MediaQueryData(
            size: Size(393, 852),
            padding: EdgeInsets.only(top: 55),
            viewPadding: EdgeInsets.only(top: 55),
          ),
          child: MobileVotingSubmissionProgressScreen(
            activeStep: VotingSubmissionProgressStep.castingVotes,
          ),
        ),
      ),
    );

    final content = find.byKey(
      const ValueKey('mobile_voting_submission_progress_content'),
    );
    final contentRect = tester.getRect(content);
    expect(contentRect.size, const Size(353, 701));
    expect(find.byType(RawScrollbar), findsNothing);
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, 0);

    void expectTop(String key, double expected) {
      final top = tester.getTopLeft(find.byKey(ValueKey(key))).dy;
      expect(top - contentRect.top, closeTo(expected, 0.01));
    }

    expectTop('mobile_voting_submission_notice', 30);
    expectTop('mobile_voting_submission_badge', 163);
    expectTop('mobile_voting_submission_title', 291);
    expectTop('mobile_voting_submission_steps', 380);
    expectTop('mobile_voting_submission_proof_notice', 552);
  });

  testWidgets('adapts continuously just below the Figma reference height', (
    tester,
  ) async {
    await _setMobileViewport(
      tester,
      size: const Size(393, 851),
      viewPadding: const FakeViewPadding(top: 55),
    );
    await tester.pumpWidget(
      _app(
        const MediaQuery(
          data: MediaQueryData(
            size: Size(393, 851),
            padding: EdgeInsets.only(top: 55),
            viewPadding: EdgeInsets.only(top: 55),
          ),
          child: MobileVotingSubmissionProgressScreen(
            activeStep: VotingSubmissionProgressStep.castingVotes,
          ),
        ),
      ),
    );

    final contentRect = tester.getRect(
      find.byKey(const ValueKey('mobile_voting_submission_progress_content')),
    );
    final noticeTop = tester
        .getTopLeft(
          find.byKey(const ValueKey('mobile_voting_submission_notice')),
        )
        .dy;
    expect(contentRect.height, 700);
    expect(noticeTop - contentRect.top, closeTo(30, 0.5));
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, 0);
  });

  testWidgets('renders the shared voted success presentation', (tester) async {
    await _setMobileViewport(tester);
    var doneCount = 0;
    await tester.pumpWidget(
      _app(MobileVotingSubmittedScreen(onDone: () => doneCount++)),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Voted'), findsOneWidget);
    expect(
      find.text('Your vote has been submitted and can’t be changed.'),
      findsOneWidget,
    );
    expect(find.text('Go home'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('mobile_voting_submitted_home_button')),
    );
    await tester.tap(
      find.byKey(const ValueKey('mobile_voting_submitted_home_button')),
    );
    expect(doneCount, 1);
  });

  testWidgets('starts the Voted pulse and haptic after route transition', (
    tester,
  ) async {
    await _setMobileViewport(tester);
    const hapticsChannel = MethodChannel('com.zcash.wallet/haptics');
    final haptics = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, (call) async {
          haptics.add(call.method);
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(hapticsChannel, null),
    );
    final navigatorKey = GlobalKey<NavigatorState>();

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        navigatorKey: navigatorKey,
        home: AppTheme(
          data: AppThemeData.light,
          child: const SizedBox.expand(),
        ),
      ),
    );
    navigatorKey.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 300),
        pageBuilder: (context, animation, secondaryAnimation) => AppTheme(
          data: AppThemeData.light,
          child: MobileVotingSubmittedScreen(onDone: () {}),
        ),
        transitionsBuilder: (context, animation, secondaryAnimation, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(
      find.byKey(const ValueKey('mobile_voting_submitted_success_ripple')),
      findsNothing,
    );
    expect(haptics, isEmpty);

    await tester.pump(const Duration(milliseconds: 200));
    expect(
      ModalRoute.of(
        tester.element(find.byType(MobileVotingSubmittedScreen)),
      )?.animation?.status,
      AnimationStatus.completed,
    );
    expect(haptics, ['sendSuccess']);

    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.byKey(const ValueKey('mobile_voting_submitted_success_ripple')),
      findsOneWidget,
    );

    await tester.pump(const Duration(milliseconds: 700));
    expect(haptics, ['sendSuccess']);
  });

  testWidgets('does not celebrate when Voted is removed during transition', (
    tester,
  ) async {
    await _setMobileViewport(tester);
    const hapticsChannel = MethodChannel('com.zcash.wallet/haptics');
    final haptics = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(hapticsChannel, (call) async {
          haptics.add(call.method);
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(hapticsChannel, null),
    );
    final navigatorKey = GlobalKey<NavigatorState>();

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        navigatorKey: navigatorKey,
        home: AppTheme(
          data: AppThemeData.light,
          child: const SizedBox.expand(),
        ),
      ),
    );
    final route = PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 300),
      pageBuilder: (context, animation, secondaryAnimation) => AppTheme(
        data: AppThemeData.light,
        child: MobileVotingSubmittedScreen(onDone: () {}),
      ),
      transitionsBuilder: (context, animation, secondaryAnimation, child) =>
          FadeTransition(opacity: animation, child: child),
    );
    navigatorKey.currentState!.push(route);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    navigatorKey.currentState!.removeRoute(route);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(MobileVotingSubmittedScreen), findsNothing);
    expect(haptics, isEmpty);
  });

  testWidgets('keeps the Voted action reachable above compact safe areas', (
    tester,
  ) async {
    await _setMobileViewport(tester, size: const Size(375, 667));
    var done = false;
    await tester.pumpWidget(
      _app(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(375, 667),
            padding: EdgeInsets.only(top: 47, bottom: 34),
            viewPadding: EdgeInsets.only(top: 47, bottom: 34),
          ),
          child: MobileVotingSubmittedScreen(onDone: () => done = true),
        ),
      ),
    );

    final button = find.byKey(
      const ValueKey('mobile_voting_submitted_home_button'),
    );
    expect(button, findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -80));
    await tester.pump();
    expect(tester.getBottomRight(button).dy, lessThanOrEqualTo(633));
    await tester.tap(button);
    expect(done, isTrue);
  });
}

Widget _app(Widget child) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    home: AppTheme(data: AppThemeData.light, child: child),
  );
}

Future<void> _setMobileViewport(
  WidgetTester tester, {
  Size size = const Size(393, 852),
  FakeViewPadding viewPadding = const FakeViewPadding(top: 55),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.viewPadding = viewPadding;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewPadding);
}
