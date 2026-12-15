import 'dart:async';

import 'package:flutter/material.dart'
    show
        CircularProgressIndicator,
        LinearProgressIndicator,
        Material,
        MaterialType,
        showDialog;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../services/note_consolidation_service.dart';
import '../services/send_flow.dart' show newSendFlowId;

/// Result returned when the Consolidate notes modal closes.
enum ConsolidateNotesModalOutcome {
  cancelled,
  completed,
  handedOffToHardware,
}

/// Outcome of a single hardware-signed consolidation batch handoff.
enum ConsolidateNotesHardwareBatchStatus {
  handedOff,
  broadcasted,
  cancelled,
  failed,
}

class ConsolidateNotesHardwareBatchResult {
  const ConsolidateNotesHardwareBatchResult({
    required this.status,
    this.inputsConsolidated = 0,
    this.needsMoreBatches = false,
    this.hasPendingBroadcast = false,
    this.errorMessage,
  });

  const ConsolidateNotesHardwareBatchResult.handedOff()
    : this(status: ConsolidateNotesHardwareBatchStatus.handedOff);

  const ConsolidateNotesHardwareBatchResult.cancelled()
    : this(status: ConsolidateNotesHardwareBatchStatus.cancelled);

  const ConsolidateNotesHardwareBatchResult.failed(String message)
    : this(
        status: ConsolidateNotesHardwareBatchStatus.failed,
        errorMessage: message,
      );

  final ConsolidateNotesHardwareBatchStatus status;
  final int inputsConsolidated;
  final bool needsMoreBatches;
  final bool hasPendingBroadcast;
  final String? errorMessage;
}

typedef ConsolidateNotesHardwareBatchHandler =
    Future<ConsolidateNotesHardwareBatchResult> Function({
      required rust_sync.ConsolidationBatchProposalResult proposal,
      required String sendFlowId,
      required String ownUnifiedAddress,
      required int targetNotesMax,
      required int priorPendingOutputsCount,
    });

/// Presents the reusable Consolidate notes modal using the compiled form
/// factor's modal presentation (centered [AppModalCard] on desktop, floating
/// [showAppMobileSheet] on mobile).
Future<ConsolidateNotesModalOutcome> showConsolidateNotesModal({
  required BuildContext context,
  required String accountUuid,
  required TxLimitExceededInfo limitInfo,
  bool isHardware = false,
  NoteConsolidationService? service,
  ConsolidateNotesHardwareBatchHandler? onStartHardwareBatch,
}) async {
  if (kAppFormFactor == AppFormFactor.mobile) {
    final result = await showAppMobileSheet<ConsolidateNotesModalOutcome>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (sheetContext) => ConsolidateNotesDialog(
        accountUuid: accountUuid,
        limitInfo: limitInfo,
        isHardware: isHardware,
        service: service,
        onStartHardwareBatch: onStartHardwareBatch,
        presentation: ConsolidateNotesPresentation.mobileSheet,
        onClose: (outcome) => Navigator.of(sheetContext).pop(outcome),
      ),
    );
    return result ?? ConsolidateNotesModalOutcome.cancelled;
  }

  final colors = context.colors;
  final appTheme = context.appTheme;
  ProviderContainer? providerContainer;
  try {
    providerContainer = ProviderScope.containerOf(context, listen: false);
  } on StateError {
    providerContainer = null;
  }

  final result = await showDialog<ConsolidateNotesModalOutcome>(
    context: context,
    barrierDismissible: false,
    barrierColor: colors.background.neutralScrim,
    builder: (dialogContext) {
      Widget content = Center(
        child: Material(
          type: MaterialType.transparency,
          child: ConsolidateNotesDialog(
            accountUuid: accountUuid,
            limitInfo: limitInfo,
            isHardware: isHardware,
            service: service,
            onStartHardwareBatch: onStartHardwareBatch,
            presentation: ConsolidateNotesPresentation.desktopDialog,
            onClose: (outcome) => Navigator.of(dialogContext).pop(outcome),
          ),
        ),
      );
      content = AppTheme(data: appTheme, child: content);
      if (providerContainer != null) {
        content = UncontrolledProviderScope(
          container: providerContainer,
          child: content,
        );
      }
      return content;
    },
  );
  return result ?? ConsolidateNotesModalOutcome.cancelled;
}

enum ConsolidateNotesPresentation { desktopDialog, mobileSheet }

enum _DialogStage {
  loadingStatus,
  intro,
  inProgress,
  done,
  error,
}

/// Reusable modal/sheet body for guiding a user through one-batch-at-a-time
/// note consolidation when a send exceeds transaction limits.
class ConsolidateNotesDialog extends ConsumerStatefulWidget {
  const ConsolidateNotesDialog({
    required this.accountUuid,
    required this.limitInfo,
    required this.onClose,
    this.isHardware = false,
    this.service,
    this.onStartHardwareBatch,
    this.presentation,
    super.key,
  });

  final String accountUuid;
  final TxLimitExceededInfo limitInfo;
  final bool isHardware;
  final NoteConsolidationService? service;
  final ConsolidateNotesHardwareBatchHandler? onStartHardwareBatch;
  final ValueChanged<ConsolidateNotesModalOutcome> onClose;
  final ConsolidateNotesPresentation? presentation;

  @override
  ConsumerState<ConsolidateNotesDialog> createState() =>
      _ConsolidateNotesDialogState();
}

class _ConsolidateNotesDialogState
    extends ConsumerState<ConsolidateNotesDialog> {
  static const _desktopModalWidth = 380.0;

  late _DialogStage _stage;
  rust_sync.NoteConsolidationStatus? _status;
  int? _initialTargetNotesMax;
  String? _statusLoadError;
  NoteConsolidationCancelToken? _cancelToken;
  var _stopRequested = false;

  int _completedBatches = 0;
  int _totalBatches = 0;
  int _inputsConsolidated = 0;
  bool _stoppedEarly = false;
  bool _capReached = false;
  bool _hasPendingBroadcast = false;
  String? _errorMessage;

  NoteConsolidationService get _service =>
      widget.service ?? ref.read(noteConsolidationServiceProvider);

  ConsolidateNotesPresentation get _effectivePresentation =>
      widget.presentation ??
      (kAppFormFactor == AppFormFactor.mobile
          ? ConsolidateNotesPresentation.mobileSheet
          : ConsolidateNotesPresentation.desktopDialog);

  int? get _remainingRequiredActionReduction {
    if (!widget.limitInfo.exceedsActionLimit) return null;
    final initialReduction =
        widget.limitInfo.actionsRequired - widget.limitInfo.actionsMax;
    final netReducedSoFar = (_inputsConsolidated - _completedBatches).clamp(
      0,
      initialReduction,
    );
    final remaining = initialReduction - netReducedSoFar;
    return remaining > 0 ? remaining : null;
  }

  @override
  void initState() {
    super.initState();
    if (!widget.limitInfo.consolidatable) {
      _stage = _DialogStage.intro;
    } else {
      _stage = _DialogStage.loadingStatus;
      unawaited(_loadStatus());
    }
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    try {
      final status = await _service.loadStatus(
        accountUuid: widget.accountUuid,
        requiredActionReduction: _remainingRequiredActionReduction,
      );
      if (!mounted) return;
      setState(() {
        _status = status;
        _initialTargetNotesMax ??= status.targetNotesMax;
        _statusLoadError = null;
        _stage = _DialogStage.intro;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _status = null;
        _statusLoadError = friendlyConsolidationError(error);
        _stage = _DialogStage.error;
        _errorMessage = _statusLoadError;
      });
    }
  }

  Future<void> _startConsolidation() async {
    final status = _status;
    if (status == null || !status.canConsolidate || status.batchesNeededCount <= 0) {
      return;
    }

    if (widget.isHardware) {
      await _startHardwareBatch(status);
      return;
    }

    final cancelToken = NoteConsolidationCancelToken();
    setState(() {
      _cancelToken = cancelToken;
      _stopRequested = false;
      _stage = _DialogStage.inProgress;
      _completedBatches = 0;
      _totalBatches = status.batchesNeededCount.clamp(
        1,
        kNoteConsolidationMaxBatchesCap,
      );
      _inputsConsolidated = 0;
      _stoppedEarly = false;
      _capReached = false;
      _hasPendingBroadcast = false;
      _errorMessage = null;
    });

    final result = await _service.runSoftwareConsolidation(
      accountUuid: widget.accountUuid,
      initialStatus: status,
      cancelToken: cancelToken,
      onProgress: (progress) {
        if (!mounted) return;
        setState(() {
          _completedBatches = progress.completedBatches;
          _totalBatches = progress.totalBatches;
          _inputsConsolidated = progress.inputsConsolidated;
          _hasPendingBroadcast = progress.hasPendingBroadcast;
          _stoppedEarly = progress.stoppedEarly;
          _capReached = progress.capReached;
        });
      },
    );

    if (!mounted) return;
    setState(() {
      _cancelToken = null;
      _stopRequested = false;
      _completedBatches = result.completedBatches;
      _totalBatches = result.totalBatches;
      _inputsConsolidated = result.inputsConsolidated;
      _stoppedEarly = result.stoppedEarly;
      _capReached = result.capReached;
      _hasPendingBroadcast = result.hasPendingBroadcast;
      _errorMessage = result.errorMessage;
      if (result.errorMessage != null) {
        _stage = _DialogStage.error;
      } else {
        _stage = _DialogStage.done;
      }
    });
  }

  Future<void> _startHardwareBatch(
    rust_sync.NoteConsolidationStatus status,
  ) async {
    final handler = widget.onStartHardwareBatch;
    if (handler == null) {
      setState(() {
        _stage = _DialogStage.error;
        _errorMessage =
            'Hardware signing is unavailable here. Open Send to sign a consolidation batch.';
      });
      return;
    }

    // Capture service and SyncNotifier synchronously before any await so the
    // finally cleanup can always release proposal input locks without reading
    // `ref` after unmount.
    final service = _service;
    final accountUuid = widget.accountUuid;
    final syncNotifier = service.hasCustomProposalDiscarder
        ? null
        : ref.read(syncProvider.notifier);
    final targetNotesMax = _initialTargetNotesMax ?? status.targetNotesMax;
    final priorPendingOutputsCount = _completedBatches;

    setState(() {
      _stage = _DialogStage.inProgress;
      _totalBatches = status.batchesNeededCount.clamp(
        1,
        kNoteConsolidationMaxBatchesCap,
      );
      _errorMessage = null;
      _stopRequested = false;
    });

    final sendFlowId = newSendFlowId();
    rust_sync.ConsolidationBatchProposalResult? proposal;
    var handedOff = false;

    try {
      proposal = await service.proposeBatch(
        accountUuid: accountUuid,
        sendFlowId: sendFlowId,
        priorPendingOutputsCount: priorPendingOutputsCount,
        targetNotesMax: targetNotesMax,
      );
      final ownAddress = await service.loadOwnUnifiedAddress(
        accountUuid: accountUuid,
      );
      if (!mounted) return;

      final outcome = await handler(
        proposal: proposal,
        sendFlowId: sendFlowId,
        ownUnifiedAddress: ownAddress,
        targetNotesMax: targetNotesMax,
        priorPendingOutputsCount: priorPendingOutputsCount,
      );
      if (outcome.status == ConsolidateNotesHardwareBatchStatus.handedOff ||
          outcome.status == ConsolidateNotesHardwareBatchStatus.broadcasted) {
        handedOff = true;
      }
      if (!mounted) return;

      switch (outcome.status) {
        case ConsolidateNotesHardwareBatchStatus.handedOff:
          widget.onClose(ConsolidateNotesModalOutcome.handedOffToHardware);
          return;
        case ConsolidateNotesHardwareBatchStatus.cancelled:
          setState(() {
            _stage = _completedBatches > 0
                ? _DialogStage.done
                : _DialogStage.intro;
            _stoppedEarly = _completedBatches > 0;
          });
          return;
        case ConsolidateNotesHardwareBatchStatus.broadcasted:
          setState(() {
            _completedBatches += 1;
            _inputsConsolidated += outcome.inputsConsolidated;
            _hasPendingBroadcast =
                _hasPendingBroadcast || outcome.hasPendingBroadcast;
          });
          if (outcome.needsMoreBatches && !outcome.hasPendingBroadcast) {
            setState(() => _stage = _DialogStage.loadingStatus);
            await _loadStatus();
          } else {
            setState(() {
              _stoppedEarly = outcome.hasPendingBroadcast;
              _stage = _DialogStage.done;
            });
          }
          return;
        case ConsolidateNotesHardwareBatchStatus.failed:
          setState(() {
            _stage = _DialogStage.error;
            _errorMessage =
                outcome.errorMessage ?? 'Note consolidation failed. Try again.';
          });
          return;
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _DialogStage.error;
        _errorMessage = friendlyConsolidationError(error);
      });
    } finally {
      if (!handedOff && proposal != null) {
        await service.discardProposal(
          proposalId: proposal.proposalId,
          sendFlowId: sendFlowId,
          accountUuid: accountUuid,
          syncNotifier: syncNotifier,
          logContext: 'ConsolidateNotesDialog(hardware-cleanup)',
        );
      }
    }
  }

  void _requestStop() {
    if (_stopRequested) return;
    _cancelToken?.cancel();
    setState(() => _stopRequested = true);
  }

  String get _title {
    return switch (_stage) {
      _DialogStage.loadingStatus => 'Consolidate notes first',
      _DialogStage.intro =>
        widget.limitInfo.consolidatable
            ? 'Consolidate notes first'
            : 'Payment too large',
      _DialogStage.inProgress => 'Consolidating notes',
      _DialogStage.done =>
        _capReached
            ? 'More consolidation needed'
            : _hasPendingBroadcast
            ? 'Consolidation paused'
            : 'Waiting for confirmation',
      _DialogStage.error =>
        _completedBatches > 0
            ? 'Consolidation stopped'
            : 'Consolidation failed',
    };
  }

  bool get _canDismiss => _stage != _DialogStage.inProgress;

  void _handleClose() {
    if (!_canDismiss) return;
    final outcome = _completedBatches > 0
        ? ConsolidateNotesModalOutcome.completed
        : ConsolidateNotesModalOutcome.cancelled;
    widget.onClose(outcome);
  }

  String _pluralize(int count, String singular, String plural) =>
      count == 1 ? '$count $singular' : '$count $plural';

  String _introBodyText() {
    final info = widget.limitInfo;
    if (!info.consolidatable) {
      return 'This payment cannot fit in one transaction, and there are no '
          'notes that can be consolidated first. Send a smaller amount in '
          'separate payments instead.';
    }
    return 'Your balance is split across too many small notes to send this '
        'payment in one transaction. Consolidate your notes into fewer, larger '
        'ones first so it can go through.';
  }

  Widget _buildHeaderIcon(BuildContext context) {
    final colors = context.colors;
    final (String icon, Color iconColor) = switch (_stage) {
      _DialogStage.done when _capReached || _hasPendingBroadcast => (
        AppIcons.warning,
        colors.icon.regular,
      ),
      _DialogStage.done => (AppIcons.checkCircle, colors.icon.success),
      _DialogStage.error => (AppIcons.warning, colors.icon.destructive),
      _ => (AppIcons.warning, colors.icon.regular),
    };
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: colors.background.neutralSubtleOpacity,
        shape: BoxShape.circle,
      ),
      child: Center(
        child: AppIcon(
          icon,
          size: AppIconSize.medium,
          color: iconColor,
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final colors = context.colors;
    final isMobile =
        _effectivePresentation == ConsolidateNotesPresentation.mobileSheet;

    switch (_stage) {
      case _DialogStage.loadingStatus:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _introBodyText(),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colors.icon.brandCrimson,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              key: const ValueKey('consolidate_cancel_button'),
              onPressed: _handleClose,
              variant: AppButtonVariant.ghost,
              expand: true,
              child: const Text('Cancel'),
            ),
          ],
        );

      case _DialogStage.intro:
        final status = _status;
        final canConsolidateNow =
            widget.limitInfo.consolidatable &&
            status != null &&
            status.canConsolidate &&
            status.batchesNeededCount > 0;
        final feeText = status == null
            ? ''
            : ZecAmount.fromZatoshi(status.estimatedTotalFeeZatoshi).fee
                .toString();

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _introBodyText(),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (widget.limitInfo.consolidatable && status != null) ...[
              const SizedBox(height: AppSpacing.sm),
              if (canConsolidateNow) ...[
                _ConsolidationSummaryCard(
                  transactionsText: '${status.batchesNeededCount}',
                  networkFeeText: feeText,
                  destinationText: 'Your own wallet',
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Consolidated funds need $kNoteConsolidationConfirmations '
                  'confirmations (~4 minutes) before you can send this payment.',
                  style: AppTypography.bodySmall.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
                if (widget.isHardware) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    'Your hardware wallet signs one transaction at a time.',
                    style: AppTypography.bodySmall.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                ],
              ] else ...[
                Text(
                  'No notes are eligible to consolidate right now. Try a '
                  'smaller amount or wait for pending transactions to confirm.',
                  style: AppTypography.bodySmall.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ],
            const SizedBox(height: AppSpacing.md),
            if (canConsolidateNow)
              _buildConfirmActions(
                isMobile: isMobile,
                primaryLabel: _completedBatches > 0 && widget.isHardware
                    ? 'Sign next batch'
                    : 'Consolidate notes',
              )
            else
              AppButton(
                key: const ValueKey('consolidate_close_button'),
                onPressed: _handleClose,
                variant: AppButtonVariant.primary,
                expand: true,
                child: const Text('Got it'),
              ),
          ],
        );

      case _DialogStage.inProgress:
        final total = _totalBatches > 0 ? _totalBatches : 1;
        final current = (_completedBatches + 1).clamp(1, total);
        final progressValue = _totalBatches > 0
            ? (_completedBatches / _totalBatches).clamp(0.0, 1.0)
            : null;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Consolidating batch $current of $total...',
              key: const ValueKey('consolidate_progress_label'),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.accent,
              ),
            ),
            const SizedBox(height: AppSpacing.s),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.small),
              child: LinearProgressIndicator(
                value: progressValue == 0 ? null : progressValue,
                minHeight: 6,
                backgroundColor: colors.background.neutralSubtleOpacity,
                color: colors.background.brandCrimsonStrong,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              _stopRequested
                  ? 'Stopping after the current transaction finishes...'
                  : 'Do not close Vizor while consolidation is running.',
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (!widget.isHardware) ...[
              const SizedBox(height: AppSpacing.md),
              AppButton(
                key: const ValueKey('consolidate_stop_button'),
                onPressed: _stopRequested ? null : _requestStop,
                variant: AppButtonVariant.ghost,
                expand: true,
                child: Text(_stopRequested ? 'Stopping...' : 'Stop'),
              ),
            ],
          ],
        );

      case _DialogStage.done:
        final summaryText = _completedBatches == 0
            ? 'No notes needed consolidation. Review and send your payment.'
            : _capReached
            ? 'Consolidated '
                  '${_pluralize(_inputsConsolidated, 'note', 'notes')} in '
                  '${_pluralize(_completedBatches, 'transaction', 'transactions')}, '
                  'reaching the per-run limit. Wait for '
                  '$kNoteConsolidationConfirmations confirmations, then '
                  'consolidate the remaining notes.'
            : _hasPendingBroadcast
            ? 'Consolidated '
                  '${_pluralize(_inputsConsolidated, 'note', 'notes')} in '
                  '${_pluralize(_completedBatches, 'transaction', 'transactions')}, '
                  'but the latest broadcast could not be confirmed. '
                  'Consolidation paused so no further transactions are queued.'
            : _stoppedEarly
            ? 'Stopped after consolidating '
                  '${_pluralize(_inputsConsolidated, 'note', 'notes')} in '
                  '${_pluralize(_completedBatches, 'transaction', 'transactions')}. '
                  'Wait for $kNoteConsolidationConfirmations confirmations '
                  'before sending, or consolidate the remaining notes.'
            : 'Consolidated '
                  '${_pluralize(_inputsConsolidated, 'note', 'notes')} in '
                  '${_pluralize(_completedBatches, 'transaction', 'transactions')}. '
                  'Wait for $kNoteConsolidationConfirmations confirmations, '
                  'then review and send your payment.';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              summaryText,
              key: const ValueKey('consolidate_done_summary'),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (_hasPendingBroadcast) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Check your connection and wait for sync to confirm or retry '
                'the pending transaction.',
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            AppButton(
              key: const ValueKey('consolidate_back_to_send_button'),
              onPressed: _handleClose,
              variant: AppButtonVariant.primary,
              expand: true,
              child: const Text('Back to send'),
            ),
          ],
        );

      case _DialogStage.error:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_completedBatches > 0) ...[
              Text(
                'Consolidated '
                '${_pluralize(_inputsConsolidated, 'note', 'notes')} in '
                '${_pluralize(_completedBatches, 'transaction', 'transactions')} '
                'before an error occurred.',
                key: const ValueKey('consolidate_partial_summary'),
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
            ],
            Text(
              _errorMessage ?? 'Note consolidation failed. Try again.',
              key: const ValueKey('consolidate_error_message'),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
            ),
            if (_completedBatches > 0) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Completed transactions remain valid and need '
                '$kNoteConsolidationConfirmations confirmations before spending.',
                style: AppTypography.bodySmall.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            AppButton(
              key: const ValueKey('consolidate_done_button'),
              onPressed: _handleClose,
              variant: AppButtonVariant.primary,
              expand: true,
              child: const Text('Done'),
            ),
          ],
        );
    }
  }

  Widget _buildConfirmActions({
    required bool isMobile,
    required String primaryLabel,
  }) {
    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppButton(
            key: const ValueKey('consolidate_confirm_button'),
            onPressed: () => unawaited(_startConsolidation()),
            variant: AppButtonVariant.primary,
            expand: true,
            child: Text(primaryLabel),
          ),
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            key: const ValueKey('consolidate_cancel_button'),
            onPressed: _handleClose,
            variant: AppButtonVariant.ghost,
            expand: true,
            child: const Text('Cancel'),
          ),
        ],
      );
    }

    return AppModalActions(
      cancelKey: const ValueKey('consolidate_cancel_button'),
      actionKey: const ValueKey('consolidate_confirm_button'),
      cancelLabel: 'Cancel',
      actionLabel: primaryLabel,
      onCancel: _handleClose,
      onAction: () => unawaited(_startConsolidation()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    if (_effectivePresentation == ConsolidateNotesPresentation.mobileSheet) {
      return PopScope<ConsolidateNotesModalOutcome>(
        canPop: _canDismiss,
        child: MobileModalScaffold(
          title: _title,
          leading: _buildHeaderIcon(context),
          showClose: _canDismiss,
          onClose: _handleClose,
          child: _buildBody(context),
        ),
      );
    }

    return PopScope<ConsolidateNotesModalOutcome>(
      canPop: _canDismiss,
      child: AppModalCard(
        width: _desktopModalWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _buildHeaderIcon(context),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    _title,
                    style: AppTypography.bodyLarge.copyWith(
                      color: colors.text.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            _buildBody(context),
          ],
        ),
      ),
    );
  }
}

class _ConsolidationSummaryCard extends StatelessWidget {
  const _ConsolidationSummaryCard({
    required this.transactionsText,
    required this.networkFeeText,
    required this.destinationText,
  });

  final String transactionsText;
  final String networkFeeText;
  final String destinationText;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.s),
      decoration: BoxDecoration(
        color: colors.background.raised,
        borderRadius: BorderRadius.circular(AppRadii.medium),
        border: Border.all(color: colors.border.subtle),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SummaryRow(label: 'Transactions', value: transactionsText),
          const SizedBox(height: AppSpacing.xs),
          _SummaryRow(label: 'Network fee', value: networkFeeText),
          const SizedBox(height: AppSpacing.xs),
          _SummaryRow(label: 'Destination', value: destinationText),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: AppTypography.labelMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: AppTypography.labelMedium.copyWith(
              color: colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
