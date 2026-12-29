// ignore_for_file: depend_on_referenced_packages
import 'dart:typed_data';

import 'package:zcash_wallet/src/providers/voting/voting_participation_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../src/core/l10n/app_language.dart';

import '../src/core/layout/app_desktop_shell.dart';
import '../src/core/layout/app_form_factor.dart';
import '../src/core/layout/mobile/app_mobile_sheet.dart';
import '../src/core/profile_pictures.dart';
import '../src/core/theme/app_theme.dart';
import '../src/core/widgets/app_back_link.dart';
import '../src/core/widgets/app_icon.dart';
import '../src/features/voting/screens/mobile/mobile_keystone_voting_signing_screen.dart';
import '../src/features/voting/screens/mobile/mobile_voting_submitted_screen.dart';
import '../src/features/voting/screens/mobile/mobile_voting_submission_progress_screen.dart';
import '../src/features/voting/screens/mobile/mobile_voting_screens.dart';
import '../src/features/voting/screens/voting_proposal_detail_screen.dart';
import '../src/features/voting/voting_response_status.dart';
import '../src/features/voting/screens/voting_results_screen.dart';
import '../src/features/voting/screens/voting_status_screen.dart';
import '../src/features/voting/screens/voting_review_screen.dart';
import '../src/features/voting/screens/voting_request_modal.dart';
import '../src/features/voting/voting_request_flow.dart';
import '../src/providers/account_models.dart';
import '../src/features/voting/screens/keystone_voting_scan_screen.dart';
import '../src/providers/voting/voting_service_providers.dart';
import '../src/providers/voting/voting_pir_warmup_provider.dart';
import '../src/providers/voting/voting_tree_sync_provider.dart';
import '../src/providers/voting/voting_session_provider.dart';
import '../src/providers/voting/voting_snapshot_warmup_provider.dart';
import '../src/features/voting/voting_flow_models.dart';
import '../src/features/voting/voting_message.dart';
import '../src/features/voting/widgets/voting_metadata_widgets.dart';
import '../src/features/voting/widgets/mobile/mobile_voting_config_settings_sheet.dart';
import '../src/providers/voting/voting_config_provider.dart';
import '../src/providers/voting/voting_config_source_provider.dart';
import '../src/providers/voting/voting_poll_eligibility_provider.dart';
import '../src/providers/voting/voting_round_visibility_provider.dart';
import '../src/providers/voting/voting_rounds_provider.dart';
import '../src/providers/voting/voting_state.dart';
import '../src/providers/voting/voting_submission_job_provider.dart';
import '../src/rust/third_party/zcash_voting/config.dart';
import '../src/services/qr_scanner.dart';
import '../src/services/voting/voting_config_loader.dart';
import 'fixtures/retroactive_q3_2026.dart';
import 'voting_navigation_preview.dart';
import 'voting_unavailable_preview.dart';

Widget buildVotingUnavailableUseCase(BuildContext context) {
  const preview = VotingUnavailablePreview();
  if (kAppFormFactor == AppFormFactor.mobile) return preview;
  return AppDesktopShell(
    sidebar: const _VotingPreviewSidebar(),
    pane: const AppDesktopPane(padding: EdgeInsets.zero, child: preview),
  );
}

Widget buildRetroactiveVotingUseCase(BuildContext context) =>
    _buildRetroactiveVoting(context, const {});

Widget buildRetroactiveVotingPartialUseCase(BuildContext context) =>
    _buildRetroactiveVoting(context, {
      for (var i = 0; i < retroactiveQ3Proposals.length; i++)
        if (i != 0 && i != 18 && i != 36) i: i % 4,
    });

Widget buildRetroactiveVotingCompleteUseCase(BuildContext context) =>
    _buildRetroactiveVoting(context, {
      for (var i = 0; i < retroactiveQ3Proposals.length; i++) i: i % 4,
    });

Widget _buildRetroactiveVoting(BuildContext context, Map<int, int> choices) {
  final preview = VotingNavigationPreview(
    key: ValueKey('retroactive-q3-${choices.length}'),
    initialChoices: choices,
    proposals: retroactiveQ3Proposals,
    title: retroactiveQ3Title,
    introduction: retroactiveQ3Intro,
  );
  if (kAppFormFactor == AppFormFactor.mobile) {
    return MobileVotingScaffold(
      title: 'Coinholder voting',
      showHeader: false,
      onBack: _previewNoop,
      child: preview,
    );
  }
  return AppDesktopShell(
    sidebar: const _VotingPreviewSidebar(),
    pane: AppDesktopPane(padding: EdgeInsets.zero, child: preview),
  );
}

Widget buildDesktopVotingVotedUseCase(BuildContext context) {
  return AppDesktopShell(
    sidebar: const _VotingPreviewSidebar(),
    pane: AppDesktopPane(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          const AppPaneToolbar(
            leading: AppBackLink(
              label: 'Vote',
              minWidth: 60,
              onTap: _previewNoop,
            ),
          ),
          Expanded(
            child: VotingVotedPollContent(
              showDesktopToolbar: false,
              roundTitle: '[TEST] Very Serious Snack Governance 3',
              snapshotHeight: 3543600,
              description:
                  'A silly sample round for testing the shielded vote builder '
                  'without using real governance content.',
              forumUri: null,
              votingPowerZatoshi: BigInt.from(37500000),
              votingPowerPreparing: false,
              votedAt: DateTime(2026, 8, 24),
              proposals: const [_previewSnackProposal],
              choicesByProposalId: const {1: 1},
              responseStatus: VotingResponseStatus.delivering,
            ),
          ),
        ],
      ),
    ),
  );
}

Widget buildMobileVotingPollsUseCase(BuildContext context) =>
    buildVotingPollsPreviewScope(child: const MobileVotingPollsScreen());

Widget buildVotingPollsPreviewScope({required Widget child}) {
  return ProviderScope(
    overrides: [
      // Bind both services to this scope so they skip wallet work even
      // when the surrounding desktop preview has an active account.
      votingPirWarmupProvider.overrideWith(VotingPirWarmupCoordinator.new),
      votingTreePreSyncProvider.overrideWith(VotingTreePreSyncService.new),
      votingActiveAccountUuidProvider.overrideWithValue(() async => null),
      votingParticipationUnavailableProvider.overrideWith(
        (ref, roundId) => false,
      ),
      votingPollEligibilityProvider.overrideWith(
        (ref, roundId) async => VotingPollEligibility.eligible,
      ),
      votingConfigProvider.overrideWith(_PreviewVotingConfigNotifier.new),
      votingRoundsProvider.overrideWith(_PreviewVotingRoundsNotifier.new),
      votingConfigSourceProvider.overrideWith(
        _PreviewVotingConfigSourceNotifier.new,
      ),
      showTestVotingRoundsProvider.overrideWith(
        _PreviewShowTestVotingRoundsNotifier.new,
      ),
    ],
    child: child,
  );
}

/// Matches the four list states in Figma 8045:24064 without wallet I/O.
Widget buildMobileVotingPollsEligibilityUseCase(
  BuildContext context, {
  Future<VotingPollEligibility> Function(String)? loadEligibility,
  bool previouslyUsed = false,
}) {
  return _mobileVotingFullPagePreview(
    context,
    ProviderScope(
      overrides: [
        votingConfigProvider.overrideWith(_PreviewVotingConfigNotifier.new),
        votingRoundsProvider.overrideWith(
          _EligibilityPreviewRoundsNotifier.new,
        ),
        votingConfigSourceProvider.overrideWith(
          _PreviewVotingConfigSourceNotifier.new,
        ),
        showTestVotingRoundsProvider.overrideWith(
          _PreviewShowTestVotingRoundsNotifier.new,
        ),
        votingParticipationUnavailableProvider.overrideWith(
          (ref, roundId) => previouslyUsed && roundId == 'nu7-ineligible',
        ),
        votingPollEligibilityProvider.overrideWith(
          (ref, roundId) async => loadEligibility != null
              ? loadEligibility(roundId)
              : roundId == 'nu7-ineligible'
              ? VotingPollEligibility.ineligible
              : VotingPollEligibility.eligible,
        ),
      ],
      child: const MobileVotingPollsScreen(),
    ),
    size: MediaQuery.sizeOf(context),
  );
}

Widget buildMobileVotingConfigUseCase(BuildContext context) =>
    _buildMobileVotingConfigPreview(context);

Widget buildMobileVotingConfigDefaultUseCase(BuildContext context) =>
    _buildMobileVotingConfigPreview(context, defaultOnly: true);

/// The Source sheet, one level under Vote config.
Widget buildMobileVotingSourceUseCase(BuildContext context) =>
    _buildMobileVotingConfigPreview(
      context,
      sheet: const MobileVotingSourceSheet(),
    );

/// The custom source sheet, editing a saved source.
Widget buildMobileVotingCustomSourceUseCase(BuildContext context) =>
    _buildMobileVotingConfigPreview(
      context,
      sheet: MobileVotingCustomSourceSheet(
        source: _previewSourceState.savedSources.first,
      ),
    );

Widget _buildMobileVotingConfigPreview(
  BuildContext context, {
  bool defaultOnly = false,
  Widget sheet = const MobileVotingConfigSettingsSheet(),
}) {
  return ProviderScope(
    overrides: [
      votingParticipationUnavailableProvider.overrideWith(
        (ref, roundId) => false,
      ),
      votingPollEligibilityProvider.overrideWith(
        (ref, roundId) async => VotingPollEligibility.eligible,
      ),
      votingConfigProvider.overrideWith(_PreviewVotingConfigNotifier.new),
      votingRoundsProvider.overrideWith(_PreviewVotingRoundsNotifier.new),
      votingConfigSourceProvider.overrideWith(
        () => _PreviewVotingConfigSourceNotifier(
          initialState: defaultOnly
              ? const VotingConfigSourceState(
                  sourceUrl: kDefaultStaticVotingConfigSource,
                  isDefault: true,
                )
              : _previewSourceState,
        ),
      ),
      showTestVotingRoundsProvider.overrideWith(
        () => _PreviewShowTestVotingRoundsNotifier(initialValue: defaultOnly),
      ),
    ],
    child: MobileModalOverlay(
      background: const MobileVotingPollsScreen(),
      child: sheet,
    ),
  );
}

Widget buildMobileVotingVotedUseCase(BuildContext context) {
  return _buildMobileVotingVotedUseCase(VotingResponseStatus.delivering);
}

Widget buildMobileVotingVotedCompleteUseCase(BuildContext context) {
  return _buildMobileVotingVotedUseCase(VotingResponseStatus.confirmed);
}

Widget _buildMobileVotingVotedUseCase(VotingResponseStatus responseStatus) {
  return MobileVotingScaffold(
    title: 'Voted',
    child: VotingVotedPollContent(
      showDesktopToolbar: false,
      roundTitle: '[TEST] Very Serious Snack Governance 3',
      snapshotHeight: 3543600,
      description:
          'A silly sample round for testing the shielded vote builder without '
          'using real governance content.',
      forumUri: null,
      votingPowerZatoshi: BigInt.from(37500000),
      votingPowerPreparing: false,
      votedAt: DateTime(2026, 8, 24),
      proposals: const [_previewSnackProposal],
      choicesByProposalId: const {1: 1},
      responseStatus: responseStatus,
    ),
  );
}

Widget buildMobileVotingProposalDefaultUseCase(BuildContext context) {
  return const MobileVotingScaffold(
    title: 'Coinholder voting',
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: VotingProposalCard(proposal: _previewSnackProposal),
    ),
  );
}

Widget buildMobileVotingEligibleUseCase(BuildContext context) =>
    _buildMobileVotingActiveUseCase(context, eligible: true);

Widget buildMobileVotingIneligibleUseCase(BuildContext context) =>
    _buildMobileVotingActiveUseCase(context, eligible: false);

Widget buildMobileVotingPrivacyTrimUseCase(BuildContext context) =>
    _buildMobileVotingActiveUseCase(
      context,
      eligible: true,
      votingEligibilityMessage: VotingPrivacyTrimNotice(
        BigInt.from(12500000),
        privacyModeEnabled: false,
      ),
    );

Widget buildMobileVotingEligibilityErrorUseCase(BuildContext context) =>
    _buildMobileVotingActiveUseCase(
      context,
      eligible: false,
      eligibilityUnknown: true,
      votingEligibilityMessage: const VotingLiteralMessage(
        'Unable to check voting eligibility.',
      ),
    );

Widget _buildMobileVotingActiveUseCase(
  BuildContext context, {
  required bool eligible,
  bool eligibilityUnknown = false,
  bool previouslyUsed = false,
  VotingMessage? votingEligibilityMessage,
}) {
  return _mobileVotingFullPagePreview(
    context,
    MobileVotingScaffold(
      title: 'Coinholder voting',
      child: VotingActivePollContent(
        showDesktopToolbar: false,
        participationUnavailable: previouslyUsed,
        onParticipationRetry: _previewNoop,
        roundId: 'preview-nsm',
        title: '[TEST] Very Serious Snack Governance 3',
        snapshotHeight: 3543600,
        description:
            'A silly sample round for testing the shielded vote builder '
            'without using real governance content.',
        forumUri: Uri.parse('https://forum.zcashcommunity.com/t/nsm'),
        endDate: DateTime(2026, 8, 24),
        votingPowerZatoshi: eligibilityUnknown
            ? null
            : eligible
            ? BigInt.from(37500000)
            : BigInt.zero,
        votingPowerPreparing: false,
        votingEligibilityConfirmed: eligible,
        answersEditable: eligible,
        votingEligibilityMessage: votingEligibilityMessage,
        votingEligibilityErrorMessage:
            eligible || eligibilityUnknown || previouslyUsed
            ? null
            : const VotingEligibilityFailure(
                VotingEligibilityFailureKind.minimumWeight,
                snapshotHeight: 3543600,
              ),
        onVotingEligibilityRetry: _previewNoop,
        proposals: const [_previewNsmProposal],
        draft: const VotingDraftState(),
        onChoice: (_, _) {},
      ),
    ),
    size: MediaQuery.sizeOf(context),
  );
}

Widget buildMobileVotingIneligibleModalUseCase(BuildContext context) {
  return Stack(
    fit: StackFit.expand,
    children: [
      buildMobileVotingIneligibleUseCase(context),
      ColoredBox(color: context.colors.background.neutralScrim),
      const VotingIneligibleDialog(
        message: VotingEligibilityFailure(
          VotingEligibilityFailureKind.minimumWeight,
          snapshotHeight: 3459350,
        ),
      ),
    ],
  );
}

const _previewNsmProposal = VotingProposalView(
  id: 1,
  title: 'NSM Issuance Smoothing',
  zipNumber: 'ZIP-233 ZIP-234',
  description:
      'The component of the Network Sustainability Mechanism that removes '
      'ZEC from circulation is already approved. How that ZEC is recycled into '
      'future block rewards remains unresolved. In no case will the total supply '
      'of ZEC be affected.\n\nWhich approach do you support?',
  options: [
    VotingOptionView(
      index: 1,
      label:
          'Ship NU7 as soon as possible, removing any feature that is not implemented by the September',
    ),
    VotingOptionView(
      index: 2,
      label:
          'Delay NU7 until every applicable feature approved in this poll is deemed',
    ),
    VotingOptionView(index: 3, label: 'I do not support this NU7 plan.'),
    VotingOptionView(index: 4, label: 'Abstain'),
  ],
);

Widget buildMobileVotingProposalSelectedUseCase(BuildContext context) {
  return const MobileVotingScaffold(
    title: 'Coinholder voting',
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: VotingProposalCard(
        proposal: _previewSnackProposal,
        selectedChoice: 1,
      ),
    ),
  );
}

Widget buildMobileVotingResultsUseCase(BuildContext context) {
  return const MobileVotingScaffold(
    title: 'Voting results',
    child: SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: VotingResultCard(
        proposal: _previewSnackResultProposal,
        tally: {1: 2640.96, 2: 1040.96, 3: 240.96},
        selectedChoice: 2,
        profilePictureId: kDefaultProfilePictureId,
      ),
    ),
  );
}

Widget buildMobileVotingResultsFullUseCase(BuildContext context) =>
    _buildMobileVotingResultsPreview(context, selectedChoice: 2);

Widget buildMobileVotingResultsWinnerUseCase(BuildContext context) =>
    _buildMobileVotingResultsPreview(context, selectedChoice: 1);

Widget _buildMobileVotingResultsPreview(
  BuildContext context, {
  required int selectedChoice,
}) {
  return _mobileVotingFullPagePreview(
    context,
    MobileVotingScaffold(
      title: 'Voting results',
      child: VotingResultsContent(
        title: '[TEST] Very Serious Snack Governance 3',
        snapshotHeight: 3543600,
        description:
            'A silly sample round for testing the shielded vote builder without using real governance content.',
        forumUri: Uri.parse(
          'https://forum.zcashcommunity.com/t/snack-governance',
        ),
        proposals: const [_previewResultsDesignProposal],
        // Consistent real tally units: 985 + 10 + 5 = 1,000 ZEC.
        tallies: const {
          1: {1: 7880, 2: 80, 3: 40, 4: 0},
        },
        selectedChoices: {1: selectedChoice},
        profilePictureId: kDefaultProfilePictureId,
      ),
    ),
    size: MediaQuery.sizeOf(context),
  );
}

const _previewResultsDesignProposal = VotingProposalView(
  id: 1,
  title: 'Official Snack of the Next Team Sync',
  description:
      'NU7 will be consistent with the results of this poll, assuming each applicable feature is implemented by September 30th.\n\nHow should features that are not ready by the deadline be handled?',
  zipNumber: 'ZIP-2033 ZIP-2033',
  options: [
    VotingOptionView(
      index: 4,
      label:
          'Delay NU7 until every applicable feature approved in this poll is deemed complete.',
    ),
    VotingOptionView(index: 2, label: 'Abstain'),
    VotingOptionView(
      index: 1,
      label:
          'Ship NU7 as soon as possible, removing any feature that is not implemented by the September',
    ),
    VotingOptionView(index: 3, label: 'I do not support this NU7 plan.'),
  ],
);

Widget buildMobileVotingSubmissionDelegatingUseCase(BuildContext context) {
  return _mobileVotingFullPagePreview(
    context,
    const MobileVotingSubmissionProgressScreen(
      activeStep: VotingSubmissionProgressStep.provingAuthority,
      activeStepProgress: 0.25,
      // The delegation proof carries no count until a bundle finishes, so the
      // row is a label and a ring. This previews that state.
    ),
  );
}

Widget buildMobileVotingSubmissionCastingUseCase(BuildContext context) {
  return _mobileVotingFullPagePreview(
    context,
    const MobileVotingSubmissionProgressScreen(
      activeStep: VotingSubmissionProgressStep.castingVotes,
      activeStepProgress: 0.6,
      activeStepDetail: 'Casting votes',
    ),
  );
}

Widget buildMobileVotingSubmissionCastingCompactUseCase(BuildContext context) {
  return _mobileVotingFullPagePreview(
    context,
    const MobileVotingSubmissionProgressScreen(
      activeStep: VotingSubmissionProgressStep.castingVotes,
      activeStepProgress: 0.6,
      activeStepDetail: 'Casting votes',
    ),
    size: const Size(375, 667),
    safeArea: const EdgeInsets.only(top: 47, bottom: 34),
  );
}

Widget buildMobileVotingSubmissionFinalizingUseCase(BuildContext context) {
  return _mobileVotingFullPagePreview(
    context,
    const MobileVotingSubmissionProgressScreen(
      activeStep: VotingSubmissionProgressStep.finalizing,
    ),
  );
}

Widget buildMobileVotingSubmittedUseCase(BuildContext context) {
  return _mobileVotingFullPagePreview(
    context,
    MobileVotingSubmittedScreen(onDone: _previewNoop),
  );
}

Widget _mobileVotingFullPagePreview(
  BuildContext context,
  Widget child, {
  Size size = const Size(393, 852),
  EdgeInsets safeArea = const EdgeInsets.only(top: 55),
}) {
  final mediaQuery = MediaQuery.of(context);
  return SizedBox(
    width: size.width,
    height: size.height,
    child: MediaQuery(
      data: mediaQuery.copyWith(
        size: size,
        padding: safeArea,
        viewPadding: safeArea,
      ),
      child: child,
    ),
  );
}

/// The production desktop signing panel, isolated from wallet and Rust state.
Widget buildDesktopVotingKeystoneRequestUseCase(BuildContext context) {
  final presentation = _previewKeystonePresentation;
  return ProviderScope(
    child: AppDesktopShell(
      sidebar: const _VotingPreviewSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: VotingStatusContent(
          phase: VotingSessionPhase.keystoneSigning,
          submissionJobInFlight: true,
          isHardwareAccount: true,
          keystoneSigningBundleIndex: presentation.bundleIndex,
          keystoneUrParts: presentation.urParts,
          keystoneBatchMemos: presentation.batchMemos,
          keystoneBatchMessageCount: presentation.batchMessageCount,
          keystoneBatchTotalCount: presentation.batchTotalCount,
          canSkipRemainingKeystoneBundles: presentation.canSkipRemainingBundles,
          onScanKeystone: _previewNoop,
          onSkipKeystoneBundles: _previewNoop,
        ),
      ),
    ),
  );
}

Widget buildDesktopVotingKeystoneProgressUseCase(BuildContext context) =>
    AppDesktopShell(
      sidebar: const _VotingPreviewSidebar(),
      pane: const AppDesktopPane(
        padding: EdgeInsets.zero,
        child: VotingStatusContent(
          phase: VotingSessionPhase.delegating,
          isHardwareAccount: true,
          submissionJobInFlight: true,
          delegationProgress: 0.4,
        ),
      ),
    );

Widget buildDesktopVotingKeystoneScanUseCase(BuildContext context) =>
    AppDesktopShell(
      sidebar: const _VotingPreviewSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: KeystoneVotingScanContent(
          onBack: _previewNoop,
          scanner: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.medium),
            child: const SizedBox(
              width: 300,
              height: 300,
              child: ColoredBox(color: Color(0xFF111515)),
            ),
          ),
        ),
      ),
    );

Widget buildDesktopVotingReviewUseCase(BuildContext context) =>
    const AppDesktopShell(
      sidebar: _VotingPreviewSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: _DesktopVotingReviewPreview(),
      ),
    );

Widget buildDesktopVotingBallotUseCase(BuildContext context) => AppDesktopShell(
  sidebar: const _VotingPreviewSidebar(),
  pane: AppDesktopPane(
    padding: EdgeInsets.zero,
    child: VotingNavigationPreview(
      title: 'Community priorities',
      votingPowerZatoshi: 375000000,
      initialChoices: const {0: 0, 1: 0},
      proposals: const [
        VotingProposalView(
          id: 1,
          title: 'Community grants',
          description: 'Should community grants receive support?',
          options: [
            VotingOptionView(index: 0, label: 'Support'),
            VotingOptionView(index: 1, label: 'Oppose'),
            VotingOptionView(index: 2, label: 'Abstain'),
          ],
        ),
        VotingProposalView(
          id: 2,
          title: 'Network priorities',
          description: 'Should network research receive support?',
          options: [
            VotingOptionView(index: 0, label: 'Support'),
            VotingOptionView(index: 1, label: 'Oppose'),
            VotingOptionView(index: 2, label: 'Abstain'),
          ],
        ),
      ],
    ),
  ),
);

class _DesktopVotingReviewPreview extends StatefulWidget {
  const _DesktopVotingReviewPreview();
  @override
  State<_DesktopVotingReviewPreview> createState() =>
      _DesktopVotingReviewPreviewState();
}

class _DesktopVotingReviewPreviewState
    extends State<_DesktopVotingReviewPreview> {
  late final _router = GoRouter(
    initialLocation: '/voting/poll/preview-voting',
    routes: [
      GoRoute(path: '/voting', builder: (_, _) => const SizedBox.shrink()),
      GoRoute(
        path: '/voting/poll/:roundId',
        builder: (_, _) => const SizedBox.shrink(),
      ),
      GoRoute(
        path: '/voting/poll/:roundId/review',
        builder: (_, _) => const Material(
          type: MaterialType.transparency,
          child: VotingReviewView(
            roundId: 'preview-voting',
            showDesktopToolbar: true,
          ),
        ),
      ),
    ],
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _router.push('/voting/poll/preview-voting/review');
    });
  }

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      votingSessionProvider(
        'preview-voting',
      ).overrideWith(_PreviewReviewSession.new),
      votingDraftProvider(
        const VotingSessionKey(
          roundId: 'preview-voting',
          accountUuid: 'preview-account',
        ),
      ).overrideWith(_PreviewReviewDraft.new),
    ],
    child: MaterialApp.router(
      routerConfig: _router,
      debugShowCheckedModeBanner: false,
      locale: Localizations.localeOf(context),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: appSupportedLocales(preview: true),
    ),
  );
}

class _PreviewReviewSession extends VotingSessionNotifier {
  _PreviewReviewSession() : super('preview-voting');
  @override
  Future<VotingSessionState> build() async => VotingSessionState(
    roundId: 'preview-voting',
    accountUuid: 'preview-account',
    eligibleWeightZatoshi: BigInt.from(375000000),
    isHardwareAccount: true,
    round: VotingRoundDetails(
      roundId: 'preview-voting',
      title: 'Community priorities',
      status: 'active',
      snapshotHeight: 3543600,
      eaPk: Uint8List(32),
      ncRoot: Uint8List(32),
      nullifierImtRoot: Uint8List(32),
      rawJson: const {
        'proposals': [
          {
            'id': 1,
            'title': 'Community grants',
            'description': 'Should community grants receive support?',
            'options': [
              {'index': 0, 'label': 'Support'},
              {'index': 1, 'label': 'Oppose'},
              {'index': 2, 'label': 'Abstain'},
            ],
          },
          {
            'id': 2,
            'title': 'Network priorities',
            'description': 'Should network research receive support?',
            'options': [
              {'index': 0, 'label': 'Support'},
              {'index': 1, 'label': 'Oppose'},
              {'index': 2, 'label': 'Abstain'},
            ],
          },
        ],
      },
    ),
  );
  @override
  Future<VotingSnapshotWarmupResult> precomputeSnapshotBundles({
    required String accountUuid,
  }) async => const VotingSnapshotWarmupResult.ready(bundleCount: 3);
}

class _PreviewReviewDraft extends VotingDraftNotifier {
  _PreviewReviewDraft()
    : super(
        const VotingSessionKey(
          roundId: 'preview-voting',
          accountUuid: 'preview-account',
        ),
      );
  @override
  VotingDraftState build() => const VotingDraftState(choices: {1: 0, 2: 0});
}

// Synthetic 10-KiB payload encoded with the pinned UR library at the shared
// 140-byte fragment limit. These frames reproduce display density;
// they are not requests that a device should sign.
const _previewVotingKeystoneUrParts = [
  'UR:ZCASH-SIGN-BATCH/1-74/LPADCSGECFDEAECYJKREWTTTHDLUAEADAOAXAAAHAMATAYASBKBDBNBTBABSBEBYBGBWBBBZCMCHCSCFCYCWCECACKCTCXCLCPCNDKDADSDIDEDTDRDNDWDPDMDLDYEHEYEOEEECENEMETESFTFRFNFSFMFHFZFPFWFXFYFEFGFLFDGAGEGRGSGTGLGWGDGYGMGUGHGOHFHGHDHKHTHPHHHLHYHEHNHSIDIAIEIHIYIOISINIMJEJZJNJTJLJOJSJPJKJYKPKOKTKSKKKNKGKEKIKBLBLALYLFLSLRLPLNLTLOLDLEEYENFWEN',
  'UR:ZCASH-SIGN-BATCH/2-74/LPAOCSGECFDEAECYJKREWTTTHDLULULKLGMNMYMHMEMOMUMWMDMTMSMKNLNYNDNSNTNNNENBOYOEOTOXONOLOSPDPTPKPYPSPMPLPEPFPAPRQDQZRERPRLRORHRDRKRFRYRNRSRTSESASRSSSKSWSTSPSOSGSBSFSNTOTKTITTTDTETYTLTBTSTPTATNUYUOUTUEURVTVYVOVLVEVWVAVDVSWLWDWMWPWEWYWSWTWNWZWFWKYKYNYLYAYTZSAEADAOAXAAAHAMATAYASBKBDBNBTBABSBEBYBGBWBBBZCMCHCSCFCYGUCMKTWZ',
];

Widget buildMobileVotingKeystoneRequestUseCase(BuildContext context) {
  return ProviderScope(
    child: MobileKeystoneVotingSigningScreen(
      presentation: _previewKeystonePresentation,
      scannerBuilder: _previewVotingScanner,
      forceScannerActiveForTesting: true,
    ),
  );
}

Widget buildMobileVotingKeystoneScannerUseCase(BuildContext context) {
  return ProviderScope(
    child: MobileKeystoneVotingSigningScreen(
      presentation: _previewKeystonePresentation,
      scannerBuilder: _previewVotingScanner,
      forceScannerActiveForTesting: true,
      startInScannerForTesting: true,
    ),
  );
}

Widget _previewVotingScanner(
  BuildContext context,
  ValueChanged<ScanResult> onComplete,
  ValueChanged<int> onProgress,
  Object? resetToken,
) {
  return const ColoredBox(color: Color(0xFF111515));
}

final _previewKeystonePresentation = VotingKeystoneStatusPresentation(
  bundleIndex: 1,
  urParts: _previewVotingKeystoneUrParts,
  batchMemos: const [
    VotingKeystoneBatchMemo(
      bundleIndex: 1,
      bundleCount: 3,
      displayMemo: 'Proposal: Community grants\nAmount: 1.25 ZEC',
    ),
    VotingKeystoneBatchMemo(
      bundleIndex: 2,
      bundleCount: 3,
      displayMemo: 'Proposal: Network priorities\nAmount: 0.75 ZEC',
    ),
  ],
  batchMessageCount: 2,
  batchTotalCount: 3,
  canSkipRemainingBundles: true,
  onSigned: _previewSignedVotingResponse,
  onSkipRemainingBundles: _previewNoop,
);

Future<void> _previewSignedVotingResponse(List<int> _) async {}
void _previewNoop() {}

class _VotingPreviewSidebar extends StatelessWidget {
  const _VotingPreviewSidebar();

  @override
  Widget build(BuildContext context) {
    return AppDesktopSidebarSurface(
      glass: true,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 40),
            const AppSidebarItem(
              label: 'Demo wallet',
              iconName: AppIcons.user,
              leadingGap: AppSpacing.xs,
            ),
            const SizedBox(height: AppSpacing.md),
            AppSidebarItem(
              label: 'Home',
              iconName: AppIcons.home,
              onTap: _previewNoop,
            ),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Swap',
              iconName: AppIcons.swapArrows,
              onTap: _previewNoop,
            ),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Pay',
              iconName: AppIcons.paid,
              onTap: _previewNoop,
            ),
            const SizedBox(height: AppSpacing.xs),
            const AppSidebarItem(
              label: 'Vote',
              iconName: AppIcons.vote,
              active: true,
            ),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Activity',
              iconName: AppIcons.history,
              onTap: _previewNoop,
            ),
            const Spacer(),
            AppSidebarItem(
              label: 'Settings',
              iconName: AppIcons.cog,
              onTap: _previewNoop,
            ),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Sign out',
              iconName: AppIcons.logOut,
              onTap: _previewNoop,
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewVotingConfigNotifier extends VotingConfigNotifier {
  @override
  Future<ResolvedVotingConfig> build() async => _previewVotingConfig;

  @override
  Future<void> refresh() async {}
}

class _PreviewVotingRoundsNotifier extends VotingRoundsNotifier {
  @override
  Future<List<VotingRoundView>> build() async => _previewVotingRounds;

  @override
  Future<void> reload() async {
    state = const AsyncData(_previewVotingRounds);
  }
}

class _EligibilityPreviewRoundsNotifier extends VotingRoundsNotifier {
  @override
  Future<List<VotingRoundView>> build() async => _eligibilityPreviewRounds;

  @override
  Future<void> reload() async {
    state = AsyncData(_eligibilityPreviewRounds);
  }
}

final _eligibilityPreviewRounds = [
  for (final id in ['nu7-ineligible', 'nu7-active'])
    VotingRoundView(
      roundId: id,
      title: 'NU7 Scope',
      status: 'active',
      rawJson: {
        'description':
            'This vote concerns the scope of NU7. It is one component of '
            "governance, but it represents the coinholders' view about NSM, supply...",
        'vote_end_time': '2026-08-24T12:00:00Z',
        if (id == 'nu7-ineligible')
          'forum_url': 'https://forum.zcashcommunity.com/t/nu7-scope',
      },
    ),
  for (final round in _previewVotingRounds.skip(1))
    VotingRoundView(
      roundId: round.roundId,
      title: round.title,
      status: round.status,
      voted: round.voted,
      rawJson: {...round.rawJson}..remove('forum_url'),
    ),
];

class _PreviewVotingConfigSourceNotifier extends VotingConfigSourceNotifier {
  _PreviewVotingConfigSourceNotifier({this.initialState = _previewSourceState});
  final VotingConfigSourceState initialState;

  @override
  Future<VotingConfigSourceState> build() async => initialState;

  @override
  Future<void> resetDefault() async {
    state = const AsyncData(_previewSourceState);
  }

  @override
  Future<void> setCustom(String sourceUrl) async {}

  @override
  Future<void> saveSource({
    String? id,
    required String name,
    required String sourceUrl,
  }) async {}

  @override
  Future<void> deleteSavedSource(String id) async {}
}

class _PreviewShowTestVotingRoundsNotifier
    extends ShowTestVotingRoundsNotifier {
  _PreviewShowTestVotingRoundsNotifier({this.initialValue = false});
  final bool initialValue;

  @override
  Future<bool> build() async => initialValue;

  @override
  Future<void> setShowTestRounds(bool show) async {
    state = AsyncData(show);
  }
}

const _previewVotingConfig = ResolvedVotingConfig(
  sourceFingerprint: 'preview-source',
  trustedKeyFingerprint: 'preview-key',
  dynamicConfigFingerprint: 'preview-config',
  voteServers: [],
  pirEndpoints: [],
  pirLayout: PirLayout(
    pirDepth: 19,
    tier0Layers: 12,
    tier1Layers: 7,
    polyLen: 4096,
  ),
  supportedVersions: SupportedVersions(
    pir: [],
    voteProtocol: 'preview',
    tally: 'preview',
    voteServer: 'preview',
  ),
  authenticatedRounds: [],
  skippedRoundIds: [],
  conditions: [],
);

const _previewSourceState = VotingConfigSourceState(
  sourceUrl: kDefaultStaticVotingConfigSource,
  isDefault: true,
  savedSources: [
    SavedVotingConfigSource(
      id: 'community',
      name: 'Community',
      sourceUrl:
          'https://vote.example.org/static.json?checksum=sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    ),
  ],
);

const _previewVotingRounds = [
  VotingRoundView(
    roundId: 'snack-governance-active',
    title: '[TEST] Very Serious Snack Governance 3',
    status: 'active',
    rawJson: {
      'description':
          'Welcome\n\nThis poll resolves outstanding NU7 scope questions '
          'following the early-2026 sentiment polling. Already in NU7, '
          'established by prior consensus.',
      'vote_end_time': '2026-08-24T12:00:00Z',
      'forum_url': 'https://forum.zcashcommunity.com/t/snack-governance',
    },
  ),
  VotingRoundView(
    roundId: 'snack-governance-voted',
    title: '[TEST] Very Serious Snack Governance 3',
    status: 'active',
    voted: true,
    rawJson: {
      'description':
          'A silly sample round for testing the shielded vote builder without '
          'using real governance content.',
      'vote_end_time': '2026-08-24T12:00:00Z',
      'forum_url': 'https://forum.zcashcommunity.com/t/snack-governance',
    },
  ),
  VotingRoundView(
    roundId: 'snack-governance-closed',
    title: '[TEST] Very Serious Snack Governance 3',
    status: 'closed',
    rawJson: {
      'description':
          'A silly sample round for testing the shielded vote builder without '
          'using real governance content.',
      'vote_end_time': '2026-08-24T12:00:00Z',
      'forum_url': 'https://forum.zcashcommunity.com/t/snack-governance',
    },
  ),
];

const _previewSnackProposal = VotingProposalView(
  id: 1,
  title: 'Official Snack of the Next Team Sync',
  description:
      'Which snack should be recognized as the official snack of the next '
      'team sync?',
  zipNumber: 'ZIP-2033 ZIP-2033',
  options: [
    VotingOptionView(
      index: 1,
      label: 'Option 1',
      description:
          'Which snack should be recognized as the official snack of the next '
          'team sync...',
    ),
    VotingOptionView(
      index: 2,
      label: 'Option 2',
      description:
          'Which snack should be recognized as the official snack of the next '
          'team sync...',
    ),
    VotingOptionView(
      index: 3,
      label: 'Option 3',
      description:
          'Which snack should be recognized as the official snack of the next '
          'team sync...',
    ),
  ],
);

const _previewSnackResultProposal = VotingProposalView(
  id: 1,
  title: 'Official Snack of the Next Team Sync',
  description:
      'Which snack should be recognized as the official snack of the next '
      'team sync?',
  zipNumber: 'ZIP-2033 ZIP-2033',
  forumUrl: 'https://forum.zcashcommunity.com/t/snack-governance',
  options: [
    VotingOptionView(
      index: 1,
      label: 'Option 1',
      description:
          'Which snack should be recognized as the official snack of the next '
          'team sync...',
    ),
    VotingOptionView(
      index: 2,
      label: 'Option 2',
      description:
          'Which snack should be recognized as the official snack of the next '
          'team sync...',
    ),
    VotingOptionView(
      index: 3,
      label: 'Option 3',
      description:
          'Which snack should be recognized as the official snack of the next '
          'team sync...',
    ),
  ],
);

Widget buildMobileVotingPreviouslyUsedListUseCase(BuildContext context) =>
    buildMobileVotingPollsEligibilityUseCase(context, previouslyUsed: true);
Widget buildMobileVotingPreviouslyUsedDetailUseCase(BuildContext context) =>
    _buildMobileVotingActiveUseCase(
      context,
      eligible: false,
      previouslyUsed: true,
    );

Widget buildVotingRequestPicker(BuildContext context) =>
    _requestPreview(context, RequestStep.choose);

Widget buildVotingRequestProgress(BuildContext context) =>
    _requestPreview(context, RequestStep.sync);

Widget _requestPreview(BuildContext context, RequestStep step) {
  const accounts = AccountState(
    activeAccountUuid: 'main',
    accounts: [
      AccountInfo(uuid: 'main', name: 'Personal', order: 0),
      AccountInfo(
        uuid: 'cold',
        name: 'Savings',
        order: 1,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.keystone,
      ),
    ],
  );
  var selected = accounts.activeAccount!;
  return ColoredBox(
    color: context.colors.background.ground,
    child: Stack(
      children: [
        const ModalBarrier(color: Colors.black38, dismissible: false),
        StatefulBuilder(
          builder: (context, setState) {
            final panel = VotingRequestPanel(
              step: step,
              accounts: accounts,
              selected: selected,
              roundTitle: 'Community grants · Q3 2026',
              onSelect: (a) => setState(() => selected = a),
              onCancel: () {},
              onContinue: () {},
              onChooseAgain: null,
              onOpenPoll: () {},
            );
            if (kAppFormFactor == AppFormFactor.desktop) return panel;
            return Align(
              alignment: Alignment.bottomCenter,
              child: Material(
                color: context.colors.background.ground,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(AppRadii.large),
                ),
                child: panel,
              ),
            );
          },
        ),
      ],
    ),
  );
}
