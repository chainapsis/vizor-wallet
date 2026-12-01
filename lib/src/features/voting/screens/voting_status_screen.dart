import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../ledger/widgets/mobile/mobile_ledger_sheet_content.dart';
import '../../../providers/account_provider.dart';
import '../../ledger/services/ledger_device_selection.dart';
import '../../ledger/widgets/ledger_access_recovery_modal.dart';
import 'dart:async';
import 'dart:math' as math;
import '../../../core/navigation/mobile_sidebar_exit.dart';

import '../../ledger/services/ledger_signing_progress.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_shape.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/untranslated_details.dart';
import '../../../providers/voting/voting_submission_job_provider.dart';
import '../../../providers/voting/voting_state.dart';
import '../../keystone/widgets/keystone_pczt_qr_stage.dart';
import '../../keystone/services/keystone_qr_sizing.dart';
import '../../keystone/widgets/keystone_scan_help_overlay.dart';
import '../../ledger/services/ledger_app_readiness_service.dart';
import '../../ledger/services/ledger_failure_guidance.dart';
import '../voting_error_messages.dart';
import '../voting_flow_models.dart';
import '../voting_formatters.dart';
import '../voting_message.dart';
import '../voting_progress_presentation.dart';
import '../voting_resume_plan.dart';
import '../../../core/config/proxy_delegation_feature_config.dart';
import '../proxy/proxy_delegation_models.dart';
import '../proxy/proxy_delegation_presentation.dart';
import '../proxy/proxy_delegation_providers.dart';
import '../proxy/widgets/proxy_delegate_widgets.dart';
import '../voting_routes.dart';
import '../widgets/voting_pane_scroll_area.dart';

// The step enum moved next to the projections the ratchet compares it against.
// It and its labels are re-exported so the platform progress screens keep
// importing them from the screen that hands them the presentation.
export '../voting_progress_presentation.dart'
    show VotingSubmissionProgressStep, votingSubmissionProgressStepLabel;

part 'desktop_keystone_voting_signing.dart';

typedef VotingStatusContentWrapper =
    Widget Function(BuildContext context, Widget content);
typedef VotingSubmissionProgressBuilder =
    Widget Function(
      BuildContext context,
      VotingSubmissionProgressPresentation presentation,
    );
typedef VotingKeystoneStatusBuilder =
    Widget Function(
      BuildContext context,
      VotingKeystoneStatusPresentation presentation,
    );

class VotingSubmissionProgressPresentation {
  const VotingSubmissionProgressPresentation({
    required this.activeStep,
    this.activeStepProgress,
    this.activeStepDetail,
    this.warning,
    this.rows,
    this.activeRow,
  });

  final VotingSubmissionProgressStep activeStep;
  final double? activeStepProgress;
  final String? activeStepDetail;

  /// The step labels of a ballot carrying a delegation, which replace the
  /// vote's three; null for a vote of its own.
  final List<String>? rows;

  /// The row under way in [rows].
  final int? activeRow;

  /// Something the round cannot recover from that is still not a failure of
  /// the submission — today, a delegation the SDK ended while other bundles
  /// carry on. Platform builders must surface it; the round finishes either
  /// way, so this is the only place the user hears about it.
  final String? warning;
}

VotingSubmissionProgressStep votingSubmissionProgressStepFor({
  required VotingSessionPhase phase,
  required bool voteStepComplete,
  required bool submissionJobComplete,
  required bool submissionJobInFlight,
}) {
  if (submissionJobInFlight && voteStepComplete && !submissionJobComplete) {
    return VotingSubmissionProgressStep.finalizing;
  }
  return switch (phase) {
    VotingSessionPhase.delegated ||
    VotingSessionPhase.readyToVote ||
    VotingSessionPhase.syncingVoteTree ||
    VotingSessionPhase.castingVotes ||
    VotingSessionPhase.submittingShares ||
    VotingSessionPhase.done => VotingSubmissionProgressStep.castingVotes,
    _ => VotingSubmissionProgressStep.provingAuthority,
  };
}

class VotingKeystoneStatusPresentation {
  const VotingKeystoneStatusPresentation({
    required this.bundleIndex,
    required this.urParts,
    required this.batchMemos,
    required this.batchMessageCount,
    required this.batchTotalCount,
    required this.onSigned,
    this.scanError,
    this.canSkipRemainingBundles = false,
    this.onSkipRemainingBundles,
  });

  final int bundleIndex;
  final List<String> urParts;
  final List<VotingKeystoneBatchMemo> batchMemos;
  final int batchMessageCount;
  final int batchTotalCount;
  final String? scanError;
  final bool canSkipRemainingBundles;
  final Future<void> Function(List<int> responseCbor) onSigned;
  final VoidCallback? onSkipRemainingBundles;
}

class VotingStatusScreen extends StatelessWidget {
  const VotingStatusScreen({
    super.key,
    required this.roundId,
    this.accountUuid,
  });

  final String roundId;
  final String? accountUuid;

  @override
  Widget build(BuildContext context) {
    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: VotingStatusView(roundId: roundId, accountUuid: accountUuid),
      ),
    );
  }
}

class VotingStatusView extends ConsumerStatefulWidget {
  const VotingStatusView({
    super.key,
    required this.roundId,
    this.accountUuid,
    this.requireCurrentRouteForConfirmation = false,
    this.contentHorizontalPadding = 0,
    this.contentWrapper,
    this.submissionProgressBuilder,
    this.keystoneStatusBuilder,
    this.ledgerStatusBuilder,
  });

  final String roundId;
  final String? accountUuid;
  final bool requireCurrentRouteForConfirmation;
  final double contentHorizontalPadding;
  final VotingStatusContentWrapper? contentWrapper;
  final VotingSubmissionProgressBuilder? submissionProgressBuilder;
  final VotingKeystoneStatusBuilder? keystoneStatusBuilder;
  final Widget Function(
    BuildContext,
    VotingSubmissionProgressPresentation,
    LedgerVotingSigningPanel,
  )?
  ledgerStatusBuilder;

  @override
  ConsumerState<VotingStatusView> createState() => _VotingStatusViewState();
}

class _VotingStatusViewState extends ConsumerState<VotingStatusView> {
  bool _keystoneScanInFlight = false;
  bool _startScheduled = false;
  int _startGeneration = 0;
  VotingSessionKey? _jobKey;
  VotingSessionKey? _confirmationNavigationScheduledFor;

  /// High-water mark for this round's submission progress.
  ///
  /// This view builds the desktop step list and, through
  /// [VotingStatusView.submissionProgressBuilder], the mobile one, so holding
  /// the ratchet here covers both form factors with one instance.
  final VotingProgressRatchet _progressRatchet = VotingProgressRatchet();

  /// The terminal-delegation notice from the last frame that had one to read.
  ///
  /// Held for the same reason as the ratchet: the session provider refreshes
  /// through its loading state, and a warning that blinks out and back is the
  /// flicker this screen exists to avoid.
  VotingMessage? _heldTerminalNotice;

  /// The last frame drawn with a delegation's rows, repeated while the
  /// session reloads so the rows do not blink out.
  Widget? _heldDelegationContent;

  /// The platform screen's last view of a delegation's rows, held for the
  /// same reason as [_heldDelegationContent].
  VotingSubmissionProgressPresentation? _heldDelegationPresentation;

  @override
  void initState() {
    super.initState();
    _scheduleStart();
  }

  /// The rows of a submission whose ballot carries the round's committed
  /// delegation [allocation]; null without one.
  ProxyBallotProgress? _delegationProgress({
    required ApiProxyAllocation? allocation,
    required VotingSubmissionJobState? job,
    required VotingSubmissionProgressStep ballotStep,
    required bool ballotComplete,
  }) {
    if (allocation == null || allocation.delegations.isEmpty) return null;
    final castsVotes = allocation.keptBallots > BigInt.zero;
    return proxyBallotProgress(
      delegation: allocation,
      castsVotes: castsVotes,
      ballotStep: castsVotes
          ? switch (ballotStep) {
              VotingSubmissionProgressStep.provingAuthority => 0,
              VotingSubmissionProgressStep.castingVotes => 1,
              VotingSubmissionProgressStep.finalizing => 2,
            }
          : null,
      ballotComplete: castsVotes && ballotComplete,
      jobComplete: job?.status == VotingSubmissionJobStatus.complete,
    );
  }

  /// The notice under [delegation]'s rows while the chain refuses its batch
  /// or after it was not counted; null otherwise.
  Widget? _delegationNotice(ProxyBallotProgress delegation) {
    return switch (delegation.outcome) {
      ProxyAllocationOutcome.refused => ProxyNotice(
        key: const ValueKey('proxy_progress_refused'),
        message: context.l10n.proxyRefused,
        tone: ProxyNoticeTone.warning,
      ),
      ProxyAllocationOutcome.notCounted => ProxyNotice(
        key: const ValueKey('proxy_progress_not_counted'),
        message: context.l10n.proxyNotCounted,
        tone: ProxyNoticeTone.error,
      ),
      _ => null,
    };
  }

  @override
  void didUpdateWidget(covariant VotingStatusView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.roundId == widget.roundId &&
        oldWidget.accountUuid == widget.accountUuid) {
      return;
    }
    _startScheduled = false;
    _progressRatchet.reset();
    _heldTerminalNotice = null;
    _heldDelegationContent = null;
    _heldDelegationPresentation = null;
    _jobKey = widget.accountUuid == null
        ? null
        : VotingSessionKey(
            roundId: widget.roundId,
            accountUuid: widget.accountUuid!,
          );
    _confirmationNavigationScheduledFor = null;
    _scheduleStart();
  }

  void _scheduleStart() {
    if (_startScheduled) return;
    _startScheduled = true;
    final generation = ++_startGeneration;
    final roundId = widget.roundId;
    final accountUuid = widget.accountUuid;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrentStart(generation, roundId, accountUuid)) return;
      unawaited(
        ref
            .read(votingSubmissionJobsProvider.notifier)
            .start(roundId, accountUuid: accountUuid)
            .then((key) {
              if (!_isCurrentStart(generation, roundId, accountUuid) ||
                  key == null ||
                  !_isCurrentRouteKey(key)) {
                return;
              }
              setState(() {
                _jobKey = key;
              });
            }),
      );
    });
  }

  bool _isCurrentStart(int generation, String roundId, String? accountUuid) {
    return mounted &&
        generation == _startGeneration &&
        widget.roundId == roundId &&
        widget.accountUuid == accountUuid;
  }

  bool _isCurrentRouteKey(VotingSessionKey key) {
    if (!mounted || key.roundId != widget.roundId) return false;
    final accountUuid = widget.accountUuid;
    return accountUuid == null || key.accountUuid == accountUuid;
  }

  VotingSessionKey? _selectedJobKey() {
    return _jobKey ??
        (widget.accountUuid == null
            ? null
            : VotingSessionKey(
                roundId: widget.roundId,
                accountUuid: widget.accountUuid!,
              ));
  }

  Future<void> _scanKeystoneSignature() async {
    if (_keystoneScanInFlight) return;
    final key = _selectedJobKey();
    if (key == null) return;
    _keystoneScanInFlight = true;
    try {
      final responseCbor = await context.push<List<int>>(
        '/voting/keystone/scan',
      );
      if (!mounted || _selectedJobKey() != key) return;
      if (responseCbor == null || responseCbor.isEmpty) return;
      await ref
          .read(votingSubmissionJobsProvider.notifier)
          .handleKeystoneBatchSignResponse(key, responseCbor);
    } finally {
      _keystoneScanInFlight = false;
    }
  }

  Future<void> _handleInlineKeystoneSignature(List<int> responseCbor) async {
    final key = _selectedJobKey();
    if (key == null || responseCbor.isEmpty) return;
    await ref
        .read(votingSubmissionJobsProvider.notifier)
        .handleKeystoneBatchSignResponse(key, responseCbor);
    if (!mounted || _selectedJobKey() != key) return;
    final session = ref.read(votingSubmissionJobSessionProvider(key)).value;
    final scanError = session?.keystoneScanError;
    if (scanError != null) throw VotingMessageException(scanError);
  }

  Future<void> _skipRemainingKeystoneBundles() async {
    final key = _selectedJobKey();
    if (key == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return const _SkipSignedBundlesDialog();
      },
    );
    if (!mounted || _selectedJobKey() != key) return;
    if (confirmed != true) return;
    await ref
        .read(votingSubmissionJobsProvider.notifier)
        .skipRemainingKeystoneBundles(key);
  }

  /// The platform progress screens' view of one ratcheted frame.
  ///
  /// Only the active step has a ring and a line of its own, and each step
  /// reads the projection it owns.
  ///
  /// With a [delegation], the rows are its rows, and only its proving and
  /// casting rows carry the vote's ring and line, as on desktop.
  VotingSubmissionProgressPresentation _submissionPresentation(
    VotingProgressView progress, {
    VotingMessage? warning,
    ProxyBallotProgress? delegation,
  }) {
    final row = delegation?.steps.elementAtOrNull(delegation.current);
    final ownsActiveRow =
        delegation == null ||
        switch (row) {
          ProxyBallotStep.proving =>
            progress.step == VotingSubmissionProgressStep.provingAuthority,
          ProxyBallotStep.casting =>
            progress.step == VotingSubmissionProgressStep.castingVotes,
          _ => false,
        };
    // Null until the delegation step has bundles to count.
    final authority = progress.authorityOrNull;
    return VotingSubmissionProgressPresentation(
      activeStep: progress.step,
      activeStepProgress: !ownsActiveRow
          ? null
          : switch (progress.step) {
              VotingSubmissionProgressStep.provingAuthority =>
                authority?.fraction,
              VotingSubmissionProgressStep.castingVotes =>
                progress.ballot.fraction,
              VotingSubmissionProgressStep.finalizing => null,
            },
      activeStepDetail: !ownsActiveRow
          ? null
          : switch (progress.step) {
              VotingSubmissionProgressStep.provingAuthority =>
                authority?.detail(context.l10n),
              VotingSubmissionProgressStep.castingVotes =>
                progress.ballot.detail(context.l10n),
              VotingSubmissionProgressStep.finalizing => null,
            },
      warning:
          switch (delegation?.outcome) {
            ProxyAllocationOutcome.refused => context.l10n.proxyRefused,
            ProxyAllocationOutcome.notCounted => context.l10n.proxyNotCounted,
            _ => null,
          } ??
          warning?.text(context.l10n),
      rows: delegation == null
          ? null
          : [
              for (final step in delegation.steps)
                proxyBallotStepLabel(context.l10n, step, delegation.names),
            ],
      activeRow: delegation?.current,
    );
  }

  Future<void> _cancelLedgerSigning() async {
    final key = _selectedJobKey();
    if (key == null) return;
    await ref
        .read(votingSubmissionJobsProvider.notifier)
        .cancelLedgerSigning(key);
  }

  bool _hasCompletedSubmission(VotingSessionState? session) {
    if (session == null) return false;
    return hasCompletedVoteForDisplay(session.roundPlan);
  }

  /// Whether this run's own counters say the ballot is finished.
  ///
  /// The ring is only consulted when the run has published no counts at all.
  /// A full ring beside a zero total is a value left behind by a previous run,
  /// not a finished ballot, and reading it as one flipped the step list
  /// between casting and finalizing.
  bool _hasCompletedCurrentSubmissionProgress(VotingSessionState session) {
    final total = session.voteSubmissionTotalCount;
    if (total > 0) return session.voteSubmissionCompletedCount >= total;
    if (session.voteProgress.isNotEmpty) return false;
    return (session.voteSubmissionProgress ?? 0) >= 1;
  }

  String _messageFromError(Object error) {
    return friendlyVotingErrorMessage(context.l10n, error);
  }

  @override
  Widget build(BuildContext context) {
    final selectedKey = _selectedJobKey();
    if (selectedKey != null) {
      ref.listen<VotingSubmissionJobState>(
        votingSubmissionJobProvider(selectedKey),
        (previous, next) {
          if (!mounted ||
              previous?.status == VotingSubmissionJobStatus.complete ||
              next.status != VotingSubmissionJobStatus.complete) {
            return;
          }
          _scheduleConfirmationNavigation(selectedKey);
        },
      );
    }
    final startError = ref.watch(
      votingSubmissionJobsProvider.select(
        (state) => state.startErrorForRound(widget.roundId),
      ),
    );
    final job = selectedKey == null
        ? null
        : ref.watch(votingSubmissionJobProvider(selectedKey));
    final session = selectedKey == null
        ? const AsyncValue<VotingSessionState>.loading()
        : ref.watch(votingSubmissionJobSessionProvider(selectedKey));
    // The shown account's committed delegation, which this ballot carries:
    // the job's latest read, or the round's status before the job read one.
    // The status stays watched, so the job's refreshes reach it. Null with
    // the dormant flag off, so the rows stay the vote's own.
    final status =
        selectedKey != null && ref.watch(proxyDelegationFeatureEnabledProvider)
        ? ref.watch(proxyAllocationStatusProvider(selectedKey))
        : null;
    final allocation = status == null
        ? null
        : job?.proxyProgress ?? status.value;
    if (selectedKey != null &&
        job?.status == VotingSubmissionJobStatus.complete) {
      _scheduleConfirmationNavigation(selectedKey);
    }
    var usesPlatformScreen = false;
    final content = session.when(
      skipLoadingOnRefresh: false,
      loading: () {
        if (startError != null) {
          return VotingStatusContent(
            phase: VotingSessionPhase.error,
            horizontalPadding: widget.contentHorizontalPadding,
            errorMessage: startError.text(context.l10n),
            errorDetails: votingMessageDetails(startError),
            onRetry: _retry,
          );
        }
        if (job?.status == VotingSubmissionJobStatus.error &&
            job?.key?.roundId == widget.roundId) {
          return VotingStatusContent(
            phase: VotingSessionPhase.error,
            horizontalPadding: widget.contentHorizontalPadding,
            errorMessage: job?.errorMessage?.text(context.l10n),
            errorDetails: votingMessageDetails(job?.errorMessage),
            onRetry: _jobRetry(job),
            onClear: _clearError,
          );
        }
        final progressBuilder = widget.submissionProgressBuilder;
        final heldPresentation = _heldDelegationPresentation;
        if (allocation != null &&
            progressBuilder != null &&
            heldPresentation != null) {
          usesPlatformScreen = true;
          return progressBuilder(context, heldPresentation);
        }
        if (allocation != null && _heldDelegationContent != null) {
          return _heldDelegationContent!;
        }
        if (progressBuilder != null && allocation == null) {
          usesPlatformScreen = true;
          // The session provider refreshes without skipping its loading state,
          // so this frame happens mid-submission with nothing new to show.
          // Repeating the mark keeps the step list still; only a submission
          // that has not started yet has no mark to repeat.
          final held = _progressRatchet.held;
          return progressBuilder(
            context,
            held == null
                ? const VotingSubmissionProgressPresentation(
                    activeStep: VotingSubmissionProgressStep.provingAuthority,
                  )
                : _submissionPresentation(held, warning: _heldTerminalNotice),
          );
        }
        return const VotingPaneLoading();
      },
      error: (error, _) => VotingStatusContent(
        phase: VotingSessionPhase.error,
        horizontalPadding: widget.contentHorizontalPadding,
        errorMessage:
            job?.errorMessage?.text(context.l10n) ?? _messageFromError(error),
        errorDetails: job?.errorMessage != null
            ? votingMessageDetails(job?.errorMessage)
            : friendlyVotingErrorDetails(error),
        onRetry: _jobRetry(job),
        onClear: job?.status == VotingSubmissionJobStatus.error
            ? _clearError
            : null,
      ),
      data: (state) {
        final localError = job?.errorMessage?.text(context.l10n);
        final submissionJobComplete =
            job?.status == VotingSubmissionJobStatus.complete;
        final submissionJobInFlight = job?.isInFlight ?? false;
        final sessionCompleted = _hasCompletedSubmission(state);
        final completedSubmission =
            submissionJobComplete ||
            (!submissionJobInFlight && sessionCompleted) ||
            (submissionJobInFlight &&
                sessionCompleted &&
                _hasCompletedCurrentSubmissionProgress(state));
        final phase = job?.status != VotingSubmissionJobStatus.error
            ? _displayPhase(
                state.phase,
                completedSubmission: completedSubmission,
              )
            : VotingSessionPhase.error;
        final keystoneBuilder = widget.keystoneStatusBuilder;
        final bundleIndex = state.keystoneSigningRequest?.bundleIndex;
        final urParts = job?.keystoneUrParts ?? const <String>[];
        if (keystoneBuilder != null &&
            state.isHardwareAccount &&
            phase == VotingSessionPhase.keystoneSigning &&
            bundleIndex != null &&
            urParts.isNotEmpty &&
            job?.keystoneQrError == null) {
          usesPlatformScreen = true;
          return keystoneBuilder(
            context,
            VotingKeystoneStatusPresentation(
              bundleIndex: bundleIndex,
              urParts: urParts,
              batchMemos: job?.keystoneBatchMemos ?? const [],
              batchMessageCount: job?.keystoneBatchMessageCount ?? 0,
              batchTotalCount: job?.keystoneBatchTotalCount ?? 0,
              scanError: state.keystoneScanError?.text(context.l10n),
              canSkipRemainingBundles: state.canSkipRemainingKeystoneBundles,
              onSigned: _handleInlineKeystoneSignature,
              onSkipRemainingBundles: _skipRemainingKeystoneBundles,
            ),
          );
        }
        final reportedBallot = votingBallotProgress(
          state,
          completedSubmission: completedSubmission,
        );
        final progress = _progressRatchet.advance(
          step: votingSubmissionProgressStepFor(
            phase: phase,
            voteStepComplete:
                completedSubmission ||
                reportedBallot.stage == VotingBallotStage.complete,
            submissionJobComplete: submissionJobComplete,
            submissionJobInFlight: submissionJobInFlight,
          ),
          authority: votingAuthorityProgress(state),
          ballot: reportedBallot,
        );
        _heldTerminalNotice = state.terminalDelegationNotice;
        final ballot = progress.ballot;
        final voteSubmissionProgress = ballot.fraction;
        final voteStepComplete = completedSubmission || progress.ballotComplete;
        // The delegation row owns the ring only until the step list moves on.
        // Gating on the ratcheted step rather than on `phase == delegating`
        // keeps the proof reported while an unrelated writer — a wallet-sync
        // pause, a plan refresh — briefly names some other phase.
        final authority =
            progress.step == VotingSubmissionProgressStep.provingAuthority
            ? progress.authorityOrNull
            : null;
        final delegationProgress = authority?.fraction;
        final delegationDetail = authority?.detail(context.l10n);
        final delegation = _delegationProgress(
          allocation: allocation,
          job: job,
          ballotStep: progress.step,
          ballotComplete: voteStepComplete,
        );
        final ledgerBuilder = widget.ledgerStatusBuilder;
        if (ledgerBuilder != null &&
            state.isLedgerAccount &&
            submissionJobInFlight &&
            phase == VotingSessionPhase.ledgerSigning &&
            job?.ledgerBundleIndex != null) {
          usesPlatformScreen = true;
          return ledgerBuilder(
            context,
            _submissionPresentation(
              progress,
              warning: state.terminalDelegationNotice,
              delegation: delegation,
            ),
            LedgerVotingSigningPanel(
              accountUuid: job!.key?.accountUuid,
              displayMemo: job.ledgerDisplayMemo ?? '',
              requestRebuilt: job.ledgerRequestRebuilt,
              bundleIndex: job.ledgerBundleIndex!,
              bundleCount: job.ledgerBundleCount,
              onCancel: _cancelLedgerSigning,
            ),
          );
        }
        final progressBuilder = widget.submissionProgressBuilder;
        if (progressBuilder != null &&
            phase != VotingSessionPhase.error &&
            phase != VotingSessionPhase.keystoneSigning &&
            phase != VotingSessionPhase.ledgerSigning &&
            !(job?.softwareAccountRequired ?? false)) {
          usesPlatformScreen = true;
          final presentation = _submissionPresentation(
            progress,
            warning: state.terminalDelegationNotice,
            delegation: delegation,
          );
          if (delegation != null) _heldDelegationPresentation = presentation;
          return progressBuilder(context, presentation);
        }
        final statusContent = VotingStatusContent(
          phase: _phaseForStep(phase, progress.step),
          horizontalPadding: widget.contentHorizontalPadding,
          voteSubmissionDetail:
              ballot.detail(context.l10n) ??
              (ballot.stage == VotingBallotStage.complete
                  ? null
                  : _shareSubmissionDetail(state)),
          voteSubmissionProgress: voteSubmissionProgress,
          voteStepComplete: voteStepComplete,
          delegationProgress: delegationProgress,
          delegationDetail: delegationDetail,
          completedSubmission: completedSubmission,
          submissionJobComplete: submissionJobComplete,
          submissionJobInFlight: submissionJobInFlight,
          softwareAccountRequired: job?.softwareAccountRequired ?? false,
          isHardwareAccount: state.isHardwareAccount,
          isLedgerAccount: state.isLedgerAccount,
          keystoneSigningBundleIndex: state.keystoneSigningRequest?.bundleIndex,
          canSkipRemainingKeystoneBundles:
              state.canSkipRemainingKeystoneBundles,
          keystoneUrParts: job?.keystoneUrParts ?? const [],
          keystoneBatchMemos: job?.keystoneBatchMemos ?? const [],
          keystoneBatchMessageCount: job?.keystoneBatchMessageCount ?? 0,
          keystoneBatchTotalCount: job?.keystoneBatchTotalCount ?? 0,
          keystoneQrError: job?.keystoneQrError,
          keystoneScanError: state.keystoneScanError?.text(context.l10n),
          ledgerAccountUuid: job?.key?.accountUuid,
          ledgerDisplayMemo: job?.ledgerDisplayMemo,
          ledgerRequestRebuilt: job?.ledgerRequestRebuilt ?? false,
          ledgerSigningBundleIndex: job?.ledgerBundleIndex,
          ledgerSigningBundleCount: job?.ledgerBundleCount ?? 0,
          walletScannedHeight: state.walletScannedHeight,
          walletSnapshotHeight: state.walletSnapshotHeight,
          walletChainTipHeight: state.walletChainTipHeight,
          errorMessage: _sessionErrorMessage(state, localError),
          errorDetails: localError != null
              ? votingMessageDetails(job?.errorMessage)
              : votingMessageDetails(state.error?.message),
          terminalDelegationNotice: state.terminalDelegationNotice?.text(
            context.l10n,
          ),
          onRetry: _jobRetry(job),
          onClear: job?.status == VotingSubmissionJobStatus.error
              ? _clearError
              : null,
          onScanKeystone: _scanKeystoneSignature,
          onSkipKeystoneBundles: _skipRemainingKeystoneBundles,
          onCancelLedger: _cancelLedgerSigning,
          delegation: delegation,
          delegationNotice: delegation == null
              ? null
              : _delegationNotice(delegation),
        );
        if (delegation != null) _heldDelegationContent = statusContent;
        return statusContent;
      },
    );
    final result = usesPlatformScreen
        ? content
        : widget.contentWrapper?.call(context, content) ?? content;
    if (!widget.requireCurrentRouteForConfirmation) return result;
    return MobileSidebarExitScope(
      canNavigate: startError != null || (job != null && !job.isInFlight),
      canSwitchAccount: job != null && !job.isInFlight,
      child: result,
    );
  }

  VotingSessionPhase _displayPhase(
    VotingSessionPhase phase, {
    required bool completedSubmission,
  }) {
    if (phase == VotingSessionPhase.done && !completedSubmission) {
      return VotingSessionPhase.idle;
    }
    return phase;
  }

  /// The phase the step rows should read, once the ratchet knows the round is
  /// at the ballot.
  ///
  /// The desktop rows derive `active` and `complete` from the phase directly.
  /// Several writers report a pre-vote phase while a vote is in flight — a
  /// wallet-sync pause is the one the session genuinely needs to keep, since
  /// its control flow turns on it — so the rows read a phase that cannot fall
  /// behind the step the ratchet has reached. Terminal and interactive phases
  /// still get through: an error has to be shown, and Keystone signing drives
  /// the QR panel.
  VotingSessionPhase _phaseForStep(
    VotingSessionPhase phase,
    VotingSubmissionProgressStep step,
  ) {
    if (step != VotingSubmissionProgressStep.castingVotes) return phase;
    return switch (phase) {
      VotingSessionPhase.syncingVoteTree ||
      VotingSessionPhase.castingVotes ||
      VotingSessionPhase.submittingShares ||
      VotingSessionPhase.keystoneSigning ||
      VotingSessionPhase.ledgerSigning ||
      VotingSessionPhase.done ||
      VotingSessionPhase.error => phase,
      _ => VotingSessionPhase.castingVotes,
    };
  }

  String? _sessionErrorMessage(VotingSessionState state, String? localError) {
    if (localError != null) return localError;
    return _statusErrorMessage(state, fallbackForErrorPhase: false);
  }

  String? _statusErrorMessage(
    VotingSessionState state, {
    bool fallbackForErrorPhase = true,
  }) {
    final error = state.error;
    if (error != null) {
      return normalizedVotingMessage(error.message).text(context.l10n);
    }
    final round = state.round;
    if (round != null && state.pirDiagnostics.isNotEmpty) {
      return pirSnapshotMismatchMessage(
        context.l10n,
        expectedSnapshotHeight: round.snapshotHeight,
        diagnostics: state.pirDiagnostics,
      );
    }
    if (!fallbackForErrorPhase || state.phase != VotingSessionPhase.error) {
      return null;
    }
    return context.l10n.votingStatusGenericError;
  }

  String? _shareSubmissionDetail(VotingSessionState state) {
    final key = state.currentVoteKey;
    if (key != null) {
      final message = state.voteProgress[key]?.message;
      if (message != null && message.isNotEmpty) return message;
    }
    // The chain outcome carries the transaction hash to show while shares go
    // out; earlier phases have nothing to say.
    final messages = state.voteProgress.values
        .where(
          (progress) =>
              (progress.phase == VotingProgressPhase.submitted ||
                  progress.phase == VotingProgressPhase.confirmed) &&
              progress.message != null &&
              progress.message!.isNotEmpty,
        )
        .map((progress) => progress.message!)
        .toList(growable: false);
    return messages.isEmpty ? null : messages.last;
  }

  VoidCallback? _jobRetry(VotingSubmissionJobState? job) {
    // Resending a request the Ledger refused would fail the same way forever.
    return (job?.retryable ?? true) ? _retry : null;
  }

  void _retry() {
    // A retry starts the submission over, so the high-water mark from the
    // attempt that failed must not hold the new one forward.
    _progressRatchet.reset();
    _heldTerminalNotice = null;
    _heldDelegationContent = null;
    _heldDelegationPresentation = null;
    final key = _selectedJobKey();
    if (key == null) {
      _startScheduled = false;
      _scheduleStart();
      return;
    }
    unawaited(ref.read(votingSubmissionJobsProvider.notifier).retry(key));
  }

  void _clearError() {
    _progressRatchet.reset();
    _heldTerminalNotice = null;
    _heldDelegationContent = null;
    _heldDelegationPresentation = null;
    final key = _selectedJobKey();
    if (key != null) {
      ref.read(votingSubmissionJobsProvider.notifier).dismiss(key);
    }
    context.go('/voting');
  }

  void _scheduleConfirmationNavigation(VotingSessionKey key) {
    if (!_canNavigateToConfirmation(key)) return;
    if (_confirmationNavigationScheduledFor == key) return;
    _confirmationNavigationScheduledFor = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_canNavigateToConfirmation(key)) return;
      if (_selectedJobKey() != key) {
        if (_confirmationNavigationScheduledFor == key) {
          _confirmationNavigationScheduledFor = null;
        }
        return;
      }
      _navigateToConfirmation(key);
    });
  }

  void _navigateToConfirmation(VotingSessionKey key) {
    if (!mounted ||
        _selectedJobKey() != key ||
        !_canNavigateToConfirmation(key)) {
      return;
    }
    final route = votingSubmissionConfirmedRoute(
      key.roundId,
      accountUuid: key.accountUuid,
    );
    if (widget.requireCurrentRouteForConfirmation) {
      context.pushReplacement(route);
    } else {
      context.go(route);
    }
  }

  bool _canNavigateToConfirmation(VotingSessionKey key) {
    return !widget.requireCurrentRouteForConfirmation ||
        _isCurrentStatusRoute(key);
  }

  bool _isCurrentStatusRoute(VotingSessionKey key) {
    if (!mounted) return false;
    return ModalRoute.of(context)?.isCurrent ?? false;
  }
}

class _SkipSignedBundlesDialog extends StatelessWidget {
  const _SkipSignedBundlesDialog();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      shape: appModalShape(BorderRadius.circular(AppRadii.medium)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 20,
                    color: colors.text.warning,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      context.l10n.votingSignedOnlyTitle,
                      style: AppTypography.bodyMediumStrong.copyWith(
                        color: colors.text.accent,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                context.l10n.votingSignedOnlyBody,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.secondary,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                context.l10n.votingSignedOnlyWarning,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.warning,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  AppButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    variant: AppButtonVariant.secondary,
                    child: Text(context.l10n.votingKeepSigning),
                  ),
                  AppButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    variant: AppButtonVariant.primary,
                    child: Text(context.l10n.votingSkipBundles),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class VotingStatusContent extends StatelessWidget {
  const VotingStatusContent({
    required this.phase,
    this.horizontalPadding = 0,
    this.voteSubmissionDetail,
    this.voteSubmissionProgress,
    this.voteStepComplete,
    this.delegationProgress,
    this.delegationDetail,
    this.completedSubmission = false,
    this.submissionJobComplete = false,
    this.submissionJobInFlight = false,
    this.softwareAccountRequired = false,
    this.isHardwareAccount = false,
    this.isLedgerAccount = false,
    this.keystoneSigningBundleIndex,
    this.canSkipRemainingKeystoneBundles = false,
    this.keystoneUrParts = const [],
    this.keystoneBatchMemos = const [],
    this.keystoneBatchMessageCount = 0,
    this.keystoneBatchTotalCount = 0,
    this.keystoneQrError,
    this.keystoneScanError,
    this.ledgerAccountUuid,
    this.ledgerDisplayMemo,
    this.ledgerRequestRebuilt = false,
    this.ledgerSigningBundleIndex,
    this.ledgerSigningBundleCount = 0,
    this.walletScannedHeight,
    this.walletSnapshotHeight,
    this.walletChainTipHeight,
    this.errorMessage,
    this.errorDetails,
    this.terminalDelegationNotice,
    this.onRetry,
    this.onClear,
    this.onScanKeystone,
    this.onSkipKeystoneBundles,
    this.onCancelLedger,
    this.delegation,
    this.delegationNotice,
    super.key,
  });

  final VotingSessionPhase phase;
  final double horizontalPadding;
  final String? voteSubmissionDetail;
  final double? voteSubmissionProgress;

  /// Whether the ballot row is finished, as the caller's ratchet reports it.
  ///
  /// Null on the loading and error paths, which have no ratchet to read; the
  /// ring is the only signal there.
  final bool? voteStepComplete;

  final double? delegationProgress;
  final String? delegationDetail;
  final bool completedSubmission;
  final bool submissionJobComplete;
  final bool submissionJobInFlight;
  final bool softwareAccountRequired;
  final bool isHardwareAccount;
  final bool isLedgerAccount;
  final int? keystoneSigningBundleIndex;
  final bool canSkipRemainingKeystoneBundles;
  final List<String> keystoneUrParts;
  final List<VotingKeystoneBatchMemo> keystoneBatchMemos;
  final int keystoneBatchMessageCount;
  final int keystoneBatchTotalCount;
  final String? keystoneQrError;
  final String? keystoneScanError;
  final String? ledgerAccountUuid;
  final String? ledgerDisplayMemo;
  final bool ledgerRequestRebuilt;
  final int? ledgerSigningBundleIndex;
  final int ledgerSigningBundleCount;
  final int? walletScannedHeight;
  final int? walletSnapshotHeight;
  final int? walletChainTipHeight;
  final String? errorMessage;

  /// Untranslated text behind [errorMessage], behind a "Show details" button.
  final String? errorDetails;

  /// A delegation the SDK ended, shown alongside whatever the round is still
  /// doing. Not an error: the remaining bundles still delegate and vote.
  final String? terminalDelegationNotice;

  final VoidCallback? onRetry;
  final VoidCallback? onClear;
  final VoidCallback? onScanKeystone;
  final VoidCallback? onSkipKeystoneBundles;
  final VoidCallback? onCancelLedger;

  /// The rows of a submission whose ballot carries a proxy delegation, in
  /// place of the vote's own; null without one.
  final ProxyBallotProgress? delegation;

  /// The notice under a delegation's rows while the chain refuses its batch
  /// or once it was not counted.
  final Widget? delegationNotice;

  @override
  Widget build(BuildContext context) {
    if (softwareAccountRequired) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
        child: const _SoftwareAccountRequiredContent(),
      );
    }
    if (kAppFormFactor == AppFormFactor.desktop &&
        isHardwareAccount &&
        !isLedgerAccount &&
        phase == VotingSessionPhase.keystoneSigning &&
        keystoneSigningBundleIndex != null) {
      return ExternalActionGuardHold(
        child: _DesktopKeystoneVotingSigning(
          bundleIndex: keystoneSigningBundleIndex!,
          urParts: keystoneUrParts,
          batchMemos: keystoneBatchMemos,
          batchMessageCount: keystoneBatchMessageCount,
          batchTotalCount: keystoneBatchTotalCount,
          qrError: keystoneQrError,
          scanError: keystoneScanError,
          terminalNotice: terminalDelegationNotice,
          canSkipRemainingBundles: canSkipRemainingKeystoneBundles,
          onScan: onScanKeystone,
          onSkipRemainingBundles: onSkipKeystoneBundles,
        ),
      );
    }
    final terminalNotice = terminalDelegationNotice;
    final voteStepComplete =
        completedSubmission ||
        (this.voteStepComplete ?? (voteSubmissionProgress ?? 0) >= 1);
    final finalizingSubmission =
        submissionJobInFlight &&
        voteStepComplete &&
        !submissionJobComplete &&
        phase != VotingSessionPhase.error;
    final awaitingLedgerApproval =
        isLedgerAccount && phase == VotingSessionPhase.ledgerSigning;

    return LayoutBuilder(
      builder: (context, constraints) {
        final minHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : 0.0;
        return VotingPaneCenteredScrollView(
          maxWidth: 560,
          minHeight: minHeight,
          padding: EdgeInsets.symmetric(
            horizontal: horizontalPadding,
            vertical: AppSpacing.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                awaitingLedgerApproval
                    ? context.l10n.votingStatusTitleLedger
                    : delegation != null &&
                          !delegation!.steps.contains(ProxyBallotStep.casting)
                    ? context.l10n.proxyProgressTitle
                    : context.l10n.votingStatusTitleSubmitting,
                textAlign: TextAlign.center,
                style: AppTypography.displaySmall.copyWith(
                  color: context.colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                awaitingLedgerApproval
                    ? context.l10n.votingStatusBodyLedger
                    : context.l10n.votingStatusBodyKeepOpen,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: context.colors.text.secondary,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              if (phase == VotingSessionPhase.waitingForWalletSync) ...[
                _WalletSyncProgressText(
                  scannedHeight: walletScannedHeight,
                  snapshotHeight: walletSnapshotHeight,
                  chainTipHeight: walletChainTipHeight,
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              if (isHardwareAccount &&
                  phase == VotingSessionPhase.keystoneSigning &&
                  keystoneSigningBundleIndex != null) ...[
                // Only the signing panel is a live QR the device is reading.
                // The hold sits above it rather than on the status screen, so
                // a request still lands while the vote is merely submitting.
                ExternalActionGuardHold(
                  child: _KeystoneSigningPanel(
                    bundleIndex: keystoneSigningBundleIndex!,
                    urParts: keystoneUrParts,
                    batchMemos: keystoneBatchMemos,
                    batchMessageCount: keystoneBatchMessageCount,
                    batchTotalCount: keystoneBatchTotalCount,
                    qrError: keystoneQrError,
                    scanError: keystoneScanError,
                    canSkipRemainingBundles: canSkipRemainingKeystoneBundles,
                    onScan: onScanKeystone,
                    onSkipRemainingBundles: onSkipKeystoneBundles,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              if (isLedgerAccount &&
                  submissionJobInFlight &&
                  phase == VotingSessionPhase.ledgerSigning &&
                  ledgerSigningBundleIndex != null) ...[
                ExternalActionGuardHold(
                  child: LedgerVotingSigningPanel(
                    accountUuid: ledgerAccountUuid,
                    displayMemo: ledgerDisplayMemo ?? '',
                    requestRebuilt: ledgerRequestRebuilt,
                    bundleIndex: ledgerSigningBundleIndex!,
                    bundleCount: ledgerSigningBundleCount,
                    onCancel: onCancelLedger,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              if (isHardwareAccount)
                VotingStepRow(
                  label: isLedgerAccount
                      ? context.l10n.votingStepSigningLedger
                      : context.l10n.votingStepSigningKeystone,
                  active:
                      phase ==
                      (isLedgerAccount
                          ? VotingSessionPhase.ledgerSigning
                          : VotingSessionPhase.keystoneSigning),
                  complete: _after(
                    isLedgerAccount
                        ? VotingSessionPhase.ledgerSigning
                        : VotingSessionPhase.keystoneSigning,
                  ),
                ),
              if (delegation case final delegation?)
                ..._delegationRows(context, delegation)
              else ...[
                VotingStepRow(
                  label: context.l10n.votingStepProving,
                  active: phase == VotingSessionPhase.delegating,
                  complete: _after(VotingSessionPhase.delegating),
                  detail: delegationDetail,
                  progressValue: delegationProgress,
                ),
                VotingStepRow(
                  label: context.l10n.votingStepCasting,
                  active:
                      !voteStepComplete &&
                      (phase == VotingSessionPhase.syncingVoteTree ||
                          phase == VotingSessionPhase.castingVotes ||
                          phase == VotingSessionPhase.submittingShares),
                  complete: voteStepComplete,
                  detail: voteStepComplete ? null : voteSubmissionDetail,
                  progressValue: voteStepComplete
                      ? null
                      : voteSubmissionProgress,
                ),
                VotingStepRow(
                  label: context.l10n.votingStepFinalizing,
                  active: finalizingSubmission,
                  complete: submissionJobComplete,
                ),
              ],
              if (delegationNotice case final notice?) ...[
                const SizedBox(height: AppSpacing.sm),
                notice,
              ],
              if (terminalNotice != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  key: const ValueKey('voting_status_terminal_delegation'),
                  terminalNotice,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.colors.text.destructive,
                  ),
                ),
              ],
              if (phase == VotingSessionPhase.error) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  errorMessage ?? context.l10n.votingStatusFailed,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.colors.text.destructive,
                  ),
                ),
                ...untranslatedDetailsButton(errorDetails),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    if (onClear != null)
                      AppButton(
                        key: const ValueKey(
                          'voting_status_clear_submission_error',
                        ),
                        onPressed: onClear,
                        variant: AppButtonVariant.secondary,
                        child: Text(context.l10n.commonClear),
                      ),
                    if (onRetry != null)
                      AppButton(
                        onPressed: onRetry,
                        variant: AppButtonVariant.primary,
                        child: Text(context.l10n.commonRetry),
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  bool _after(VotingSessionPhase target) {
    return phase.index > target.index && phase != VotingSessionPhase.error;
  }

  /// [delegation]'s rows, after any signing row. The proving row carries
  /// the proof's ring and the casting row the ballot's, as the vote's own
  /// rows do.
  List<Widget> _delegationRows(
    BuildContext context,
    ProxyBallotProgress delegation,
  ) {
    final moving = delegation.running && phase != VotingSessionPhase.error;
    return [
      for (final (i, step) in delegation.steps.indexed)
        VotingStepRow(
          key: ValueKey('voting_delegation_step_${step.name}'),
          label: proxyBallotStepLabel(context.l10n, step, delegation.names),
          active: moving && i == delegation.current,
          complete: i < delegation.current,
          detail: moving && i == delegation.current
              ? switch (step) {
                  ProxyBallotStep.proving => delegationDetail,
                  ProxyBallotStep.casting => voteSubmissionDetail,
                  _ => null,
                }
              : null,
          progressValue: moving && i == delegation.current
              ? switch (step) {
                  ProxyBallotStep.proving => delegationProgress,
                  ProxyBallotStep.casting => voteSubmissionProgress,
                  _ => null,
                }
              : null,
        ),
    ];
  }
}

class _WalletSyncProgressText extends StatelessWidget {
  const _WalletSyncProgressText({
    required this.scannedHeight,
    required this.snapshotHeight,
    required this.chainTipHeight,
  });

  final int? scannedHeight;
  final int? snapshotHeight;
  final int? chainTipHeight;

  @override
  Widget build(BuildContext context) {
    final scanned = scannedHeight;
    final snapshot = snapshotHeight;
    final chainTip = chainTipHeight;
    final rawRemaining = scanned == null || snapshot == null
        ? null
        : snapshot - scanned;
    final remaining = rawRemaining == null
        ? null
        : rawRemaining > 0
        ? rawRemaining
        : 0;
    final detail = [
      if (scanned != null) context.l10n.votingSyncSynced(scanned),
      if (snapshot != null) context.l10n.votingSnapshotBlock('$snapshot'),
      if (chainTip != null) context.l10n.votingSyncChainTip(chainTip),
    ].join(' / ');
    final colors = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.background.neutralSubtleOpacity,
        border: Border.all(color: colors.border.subtle),
        borderRadius: BorderRadius.circular(AppRadii.medium),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          children: [
            Text(
              context.l10n.commonWaitingForWalletSync,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMediumStrong.copyWith(
                color: colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              context.l10n.votingSyncWaitingBody,
              textAlign: TextAlign.center,
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (detail.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xxs),
              Text(
                detail,
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ],
            if (remaining != null && remaining > 0) ...[
              const SizedBox(height: AppSpacing.xxs),
              Text(
                context.l10n.votingSyncBlocksRemaining(remaining),
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class LedgerVotingSigningPanel extends ConsumerWidget {
  const LedgerVotingSigningPanel({
    this.accountUuid,
    required this.displayMemo,
    this.requestRebuilt = false,
    required this.bundleIndex,
    required this.bundleCount,
    required this.onCancel,
    super.key,
  });

  final String? accountUuid;
  final String displayMemo;
  final bool requestRebuilt;
  final int bundleIndex;
  final int bundleCount;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ExternalActionGuardHold(child: _buildContent(context, ref));

  Widget _buildContent(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final safeBundleCount = bundleCount > 0 ? bundleCount : bundleIndex + 1;
    final selection = ref.watch(ledgerDeviceSelectionProvider);
    if (selection != null && selection.accountUuid == accountUuid) {
      final account = ref
          .watch(accountProvider)
          .value
          ?.accounts
          .where((a) => a.uuid == accountUuid)
          .firstOrNull;
      if (account != null) {
        return LedgerAccessRecoveryModal(
          key: ObjectKey(selection),
          account: account,
          selectionRequest: selection,
          onRetry: null,
          onClose: onCancel,
        );
      }
    }
    final readiness = ref.watch(ledgerAppReadinessStateProvider);
    final failed = readiness.phase == LedgerAppReadinessPhase.failed;
    final progress = ref.watch(ledgerSigningProgressProvider);
    final stage =
        (progress?.accountUuid == accountUuid ? progress?.stage : null) ??
        LedgerSigningStage.preparing;
    final (statusLabel, statusMessage) = switch (readiness.phase) {
      LedgerAppReadinessPhase.checkingDevice
          when stage == LedgerSigningStage.preparing =>
        (
          context.l10n.commonCheckingYourLedger,
          context.l10n.commonVizorIsCheckingWhetherTheZcash,
        ),
      LedgerAppReadinessPhase.confirmOpening
          when stage == LedgerSigningStage.preparing =>
        (
          context.l10n.commonConfirmOpeningZcash,
          context.l10n.votingLedgerConfirmOpenBody,
        ),
      LedgerAppReadinessPhase.failed => (
        context.l10n.commonLedgerNeedsAttention,
        switch (readiness.error) {
              final error? => ledgerFailureGuidance(
                context.l10n,
                error,
                requestKind: LedgerRequestKind.voting,
              )?.message,
              null => null,
            } ??
            context.l10n.votingLedgerReconnect,
      ),
      _ => (
        switch (stage) {
          LedgerSigningStage.preparing => context.l10n.votingLedgerPreparing,
          LedgerSigningStage.finishing => context.l10n.votingLedgerFinishing,
          _ => stage.title(context.l10n),
        },
        stage == LedgerSigningStage.preparing
            ? context.l10n.votingLedgerPleaseWait
            : stage.message(context.l10n),
      ),
    };
    if (kAppFormFactor == AppFormFactor.mobile) {
      return MobileLedgerSheetContent(
        title: statusLabel,
        onClose: onCancel,
        children: [
          MobileLedgerMessage(statusMessage),
          const SizedBox(height: AppSpacing.sm),
          Text(
            context.l10n.votingBundleOf(bundleIndex + 1, safeBundleCount),
            key: const ValueKey('ledger_voting_bundle_progress'),
            style: AppTypography.bodySmall,
          ),
          const SizedBox(height: AppSpacing.sm),
          MobileLedgerMessage(context.l10n.votingLedgerApprovalNotice),
          if (requestRebuilt) Text(context.l10n.votingLedgerRequestRebuilt),
          if (displayMemo.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            SelectableText(
              displayMemo,
              key: const ValueKey('ledger_voting_display_memo'),
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.accent,
              ),
            ),
          ],
          if (!failed)
            MobileLedgerStatus(
              stage.status(context.l10n),
              active:
                  stage != LedgerSigningStage.reviewing &&
                  readiness.phase != LedgerAppReadinessPhase.confirmOpening,
            ),
        ],
      );
    }
    return DecoratedBox(
      key: const ValueKey('ledger_voting_signing_panel'),
      decoration: BoxDecoration(
        border: Border.all(color: colors.border.subtle),
        borderRadius: BorderRadius.circular(AppRadii.medium),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          children: [
            AppIcon(
              AppIcons.ledger,
              size: 40,
              color: colors.icon.regular,
              semanticLabel: 'Ledger', // l10n-ignore: product name
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.l10n.votingLedgerPanelTitle,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMediumStrong.copyWith(
                color: colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.xxs),
            Text(
              context.l10n.votingBundleOf(bundleIndex + 1, safeBundleCount),
              key: const ValueKey('ledger_voting_bundle_progress'),
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.secondary,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.l10n.votingLedgerApprovalNotice,
              textAlign: TextAlign.center,
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (requestRebuilt) Text(context.l10n.votingLedgerRequestRebuilt),
            if (displayMemo.trim().isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              SizedBox(
                width: double.infinity,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.surface.input.primary,
                    border: Border.all(color: colors.border.subtle),
                    borderRadius: BorderRadius.circular(AppRadii.small),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xs),
                    child: SelectableText(
                      displayMemo,
                      key: const ValueKey('ledger_voting_display_memo'),
                      style: AppTypography.bodySmall.copyWith(
                        color: colors.text.accent,
                      ),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            Container(
              key: const ValueKey('ledger_voting_waiting_status'),
              width: double.infinity,
              padding: const EdgeInsets.all(AppSpacing.xs),
              decoration: BoxDecoration(
                color: colors.background.neutralSubtleOpacity,
                borderRadius: BorderRadius.circular(AppRadii.small),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: Center(
                      child: AppIcon(
                        failed ? AppIcons.warningCircle : AppIcons.loader,
                        size: failed ? 20 : 18,
                        color: failed
                            ? colors.icon.destructive
                            : colors.icon.regular,
                        animated: !failed,
                        semanticLabel: statusLabel,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          statusLabel,
                          style: AppTypography.bodyMediumStrong.copyWith(
                            color: failed
                                ? colors.text.destructive
                                : colors.text.accent,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          statusMessage,
                          style: AppTypography.bodySmall.copyWith(
                            color: failed
                                ? colors.text.destructive
                                : colors.text.secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            AppButton(
              key: const ValueKey('ledger_voting_cancel'),
              onPressed: onCancel,
              variant: AppButtonVariant.secondary,
              child: Text(context.l10n.commonCancel),
            ),
          ],
        ),
      ),
    );
  }
}

class _KeystoneSigningPanel extends StatefulWidget {
  const _KeystoneSigningPanel({
    required this.bundleIndex,
    required this.urParts,
    required this.batchMemos,
    required this.batchMessageCount,
    required this.batchTotalCount,
    this.qrError,
    this.scanError,
    this.canSkipRemainingBundles = false,
    this.onScan,
    this.onSkipRemainingBundles,
  });

  final int bundleIndex;
  final List<String> urParts;
  final List<VotingKeystoneBatchMemo> batchMemos;
  final int batchMessageCount;
  final int batchTotalCount;
  final String? qrError;
  final String? scanError;
  final bool canSkipRemainingBundles;
  final VoidCallback? onScan;
  final VoidCallback? onSkipRemainingBundles;

  @override
  State<_KeystoneSigningPanel> createState() => _KeystoneSigningPanelState();
}

class _KeystoneSigningPanelState extends State<_KeystoneSigningPanel> {
  static const _transitionCueDuration = Duration(milliseconds: 1300);

  bool _showTransitionCue = false;
  int _memoIndex = 0;
  int _cueGeneration = 0;
  Timer? _cueTimer;

  @override
  void didUpdateWidget(covariant _KeystoneSigningPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bundleIndex != widget.bundleIndex) {
      _memoIndex = 0;
      _triggerTransitionCue();
    }
  }

  void _triggerTransitionCue() {
    _cueTimer?.cancel();
    setState(() {
      _showTransitionCue = true;
    });

    final generation = ++_cueGeneration;
    _cueTimer = Timer(_transitionCueDuration, () {
      if (!mounted || generation != _cueGeneration) return;
      setState(() {
        _showTransitionCue = false;
      });
    });
  }

  @override
  void dispose() {
    _cueTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final urParts = widget.urParts;
    final batchMemos = [
      for (final memo in widget.batchMemos)
        if (memo.displayMemo.trim().isNotEmpty) memo,
    ];
    final qrError = widget.qrError;
    final scanError = widget.scanError;
    final canSkipRemainingBundles = widget.canSkipRemainingBundles;
    final onSkipRemainingBundles = widget.onSkipRemainingBundles;
    final onScan = widget.onScan;
    final memoIndex = _memoIndex < batchMemos.length ? _memoIndex : 0;
    final selectedMemo = batchMemos.isEmpty ? null : batchMemos[memoIndex];
    final qrPhase = qrError != null
        ? KeystonePcztQrStagePhase.failed
        : urParts.isEmpty
        ? KeystonePcztQrStagePhase.preparing
        : KeystonePcztQrStagePhase.ready;
    final batchMessageCount = widget.batchMessageCount;
    final signingLabel = context.l10n.votingKeystoneSignLabel(
      batchMessageCount < 0 ? 0 : batchMessageCount,
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: colors.border.subtle),
        borderRadius: BorderRadius.circular(AppRadii.medium),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Column(
          children: [
            Row(
              children: [
                const SizedBox(width: 64),
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                      vertical: AppSpacing.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: _showTransitionCue
                          ? colors.background.neutralSubtleOpacity
                          : null,
                      borderRadius: BorderRadius.circular(AppRadii.small),
                    ),
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 300),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) {
                        final slide = Tween<Offset>(
                          begin: const Offset(0, 0.12),
                          end: Offset.zero,
                        ).animate(animation);
                        return FadeTransition(
                          opacity: animation,
                          child: SlideTransition(position: slide, child: child),
                        );
                      },
                      child: Column(
                        key: ValueKey<String>(
                          'batch-${widget.bundleIndex}-$batchMessageCount',
                        ),
                        children: [
                          Text(
                            signingLabel,
                            textAlign: TextAlign.center,
                            style: AppTypography.bodyMediumStrong.copyWith(
                              color: colors.text.accent,
                            ),
                          ),
                          if (batchMessageCount > 0) ...[
                            const SizedBox(height: AppSpacing.xxs),
                            Text(
                              widget.batchTotalCount > batchMessageCount
                                  ? context.l10n.votingKeystoneQrPartial(
                                      batchMessageCount,
                                      widget.batchTotalCount,
                                    )
                                  : context.l10n.votingKeystoneOneApproval,
                              textAlign: TextAlign.center,
                              style: AppTypography.bodySmall.copyWith(
                                color: colors.text.secondary,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 64,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: canSkipRemainingBundles
                        ? AppButton(
                            onPressed: onSkipRemainingBundles,
                            variant: AppButtonVariant.primary,
                            size: AppButtonSize.small,
                            child: Text(context.l10n.votingSkip),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.l10n.votingKeystoneScanInstruction,
              textAlign: TextAlign.center,
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (_showTransitionCue) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                context.l10n.votingKeystoneNextBatch,
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.accent,
                ),
              ),
            ],
            if (selectedMemo != null) ...[
              const SizedBox(height: AppSpacing.sm),
              _KeystoneSigningMemo(
                key: ValueKey<int>(selectedMemo.bundleIndex),
                label: context.l10n.votingKeystoneMemoLabel(
                  selectedMemo.bundleIndex + 1,
                  selectedMemo.bundleCount,
                ),
                displayMemo: selectedMemo.displayMemo,
                showNavigation: batchMemos.length > 1,
                onPrevious: memoIndex > 0
                    ? () => setState(() {
                        _memoIndex = memoIndex - 1;
                      })
                    : null,
                onNext: memoIndex + 1 < batchMemos.length
                    ? () => setState(() {
                        _memoIndex = memoIndex + 1;
                      })
                    : null,
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            KeystoneScanHelpOverlay(
              visible:
                  qrPhase == KeystonePcztQrStagePhase.ready &&
                  urParts.isNotEmpty,
              child: KeystonePcztQrStage(
                phase: qrPhase,
                urParts: urParts,
                error: qrError,
              ),
            ),
            if (scanError != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                scanError,
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.destructive,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            AppButton(
              onPressed: urParts.isEmpty ? null : onScan,
              variant: AppButtonVariant.primary,
              minWidth: 220,
              child: Text(context.l10n.votingKeystoneScanSignature),
            ),
          ],
        ),
      ),
    );
  }
}

class _KeystoneSigningMemo extends StatelessWidget {
  const _KeystoneSigningMemo({
    required this.label,
    required this.displayMemo,
    required this.showNavigation,
    required this.onPrevious,
    required this.onNext,
    super.key,
  });

  final String label;
  final String displayMemo;
  final bool showNavigation;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface.input.primary,
          border: Border.all(color: colors.border.subtle),
          borderRadius: BorderRadius.circular(AppRadii.small),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: AppTypography.labelSmall.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ),
                  if (showNavigation) ...[
                    _KeystoneMemoNavigationButton(
                      key: const ValueKey('keystone_memo_previous'),
                      tooltip: context.l10n.votingKeystonePreviousMemo,
                      iconName: AppIcons.chevronBackward,
                      onPressed: onPrevious,
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    _KeystoneMemoNavigationButton(
                      key: const ValueKey('keystone_memo_next'),
                      tooltip: context.l10n.votingKeystoneNextMemo,
                      iconName: AppIcons.chevronForward,
                      onPressed: onNext,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.xxs),
              SelectableText(
                displayMemo,
                textAlign: TextAlign.left,
                maxLines: null,
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.accent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KeystoneMemoNavigationButton extends StatelessWidget {
  const _KeystoneMemoNavigationButton({
    required this.tooltip,
    required this.iconName,
    required this.onPressed,
    super.key,
  });

  final String tooltip;
  final String iconName;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      iconSize: 16,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 28),
      color: colors.button.ghost.label,
      disabledColor: colors.icon.disabled,
      icon: AppIcon(iconName, size: 16),
    );
  }
}

class _SoftwareAccountRequiredContent extends StatelessWidget {
  const _SoftwareAccountRequiredContent();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.l10n.votingSoftwareRequiredTitle,
              textAlign: TextAlign.center,
              style: AppTypography.displaySmall.copyWith(
                color: context.colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              context.l10n.votingSoftwareRequiredBody,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: context.colors.text.secondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One step of a submission's progress list, for the vote's own steps and
/// a delegation's.
class VotingStepRow extends StatelessWidget {
  const VotingStepRow({
    super.key,
    required this.label,
    this.active = false,
    this.complete = false,
    this.detail,
    this.progressValue,
  });

  final String label;
  final bool active;
  final bool complete;
  final String? detail;
  final double? progressValue;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final progress = progressValue?.clamp(0.0, 1.0).toDouble();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            height: 24,
            child: active
                ? _ProgressBubble(progress: progress)
                : Icon(
                    complete
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 20,
                    color: complete
                        ? colors.text.success
                        : colors.text.secondary,
                  ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: AppTypography.bodyMedium.copyWith(
                    color: active || complete
                        ? colors.text.accent
                        : colors.text.secondary,
                  ),
                ),
                if (detail != null && detail!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  // The line changes several times over a submission, and each
                  // change is a change of subject rather than a number moving,
                  // so it fades rather than swapping in place.
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    switchInCurve: Curves.easeOutCubic,
                    switchOutCurve: Curves.easeOutCubic,
                    child: Text(
                      detail!,
                      key: ValueKey<String>(detail!),
                      style: AppTypography.bodySmall.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressBubble extends StatelessWidget {
  const _ProgressBubble({required this.progress});

  final double? progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final value = progress;
    final backgroundColor = colors.text.secondary.withValues(alpha: 0.35);
    const size = 20.0;
    if (value == null) {
      return Center(
        child: SizedBox.square(
          dimension: size,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            backgroundColor: backgroundColor,
          ),
        ),
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: value),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (context, animatedValue, child) {
        return Center(
          child: SizedBox.square(
            dimension: size,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: animatedValue,
              backgroundColor: backgroundColor,
            ),
          ),
        );
      },
    );
  }
}
