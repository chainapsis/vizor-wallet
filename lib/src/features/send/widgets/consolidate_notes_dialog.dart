import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart'
    show
        CircularProgressIndicator,
        LinearProgressIndicator,
        Material,
        MaterialType,
        showDialog;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../core/formatting/sync_status_label.dart'
    show withTabularFigures;
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/navigation/external_action_guard_hold.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../providers/account_models.dart';
import '../../../providers/sync_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../airgapped_signing/widgets/airgapped_signing_modal.dart';
import '../../keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import 'nu9_note_chart.dart';
import '../screens/keystone_send_scan_screen.dart';
import '../services/note_consolidation_service.dart';
import '../services/send_flow.dart' show newSendFlowId;

/// Result returned when the Consolidate notes modal closes.
enum ConsolidateNotesModalOutcome {
  cancelled,
  requote,
  pendingBroadcast,
  storageFailed,
  partialStorageFailed,
  completed,
  handedOffToHardware;

  // These outcomes must clear the old quote and prevent an immediate re-quote.
  String? blockingNotice(AppLocalizations l10n) => switch (this) {
    pendingBroadcast => l10n.sendConsolidatePendingGuidance,
    storageFailed => l10n.sendConsolidateDoneStorageFailed,
    partialStorageFailed => l10n.sendConsolidateDoneStorageUncertain,
    _ => null,
  };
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
    this.proposalConsumed = false,
    this.needsMoreBatches = false,
    this.needsMoreAfterConfirmation = false,
    this.hasPendingBroadcast = false,
    this.statusMessage,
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
  final bool proposalConsumed;
  final bool needsMoreBatches;
  final bool needsMoreAfterConfirmation;
  final bool hasPendingBroadcast;
  final String? statusMessage;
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

typedef ConsolidateNotesKeystoneBatchScanner = Future<List<int>?> Function();

/// Presents the reusable Consolidate notes modal using the compiled form
/// factor's modal presentation (centered [AppModalCard] on desktop, floating
/// [showAppMobileSheet] on mobile).
Future<ConsolidateNotesModalOutcome> showConsolidateNotesModal({
  required BuildContext context,
  required String accountUuid,
  required TxLimitExceededInfo? limitInfo,
  Future<bool> Function()? nu9Window,
  void Function(int sent, int total)? onNu9Submitted,
  HardwareSignerKind? hardwareSignerKind,
  HardwareConsolidationProgress? progress,
  NoteConsolidationService? service,
  ConsolidateNotesHardwareBatchHandler? onStartHardwareBatch,
  ConsolidateNotesKeystoneBatchScanner? onScanKeystoneBatchResponse,
  MobileKeystonePcztScannerBuilder? keystoneMobileScannerBuilder,
}) async {
  if (kAppFormFactor == AppFormFactor.mobile) {
    final result = await showAppMobileSheet<ConsolidateNotesModalOutcome>(
      context: context,
      isDismissible: false,
      enableDrag: false,
      builder: (sheetContext) => ConsolidateNotesDialog(
        accountUuid: accountUuid,
        limitInfo: limitInfo,
        nu9Window: nu9Window,
        onNu9Submitted: onNu9Submitted,
        hardwareSignerKind: hardwareSignerKind,
        progress: progress,
        service: service,
        onStartHardwareBatch: onStartHardwareBatch,
        onScanKeystoneBatchResponse: onScanKeystoneBatchResponse,
        keystoneMobileScannerBuilder: keystoneMobileScannerBuilder,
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
            nu9Window: nu9Window,
            onNu9Submitted: onNu9Submitted,
            hardwareSignerKind: hardwareSignerKind,
            progress: progress,
            service: service,
            onStartHardwareBatch: onStartHardwareBatch,
            onScanKeystoneBatchResponse: onScanKeystoneBatchResponse,
            keystoneMobileScannerBuilder: keystoneMobileScannerBuilder,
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
  deviceReview,
  inProgress,
  keystoneSigning,
  done,
  error,
}

enum _KeystoneDesktopPhase { preparing, ready, broadcasting, failed }

/// Reusable modal/sheet body for guiding a user through note consolidation
/// when a send exceeds transaction limits.
class ConsolidateNotesDialog extends ConsumerStatefulWidget {
  const ConsolidateNotesDialog({
    required this.accountUuid,
    required this.limitInfo,
    this.nu9Window,
    this.onNu9Submitted,
    required this.onClose,
    this.hardwareSignerKind,
    this.progress,
    this.service,
    this.onStartHardwareBatch,
    this.onScanKeystoneBatchResponse,
    this.keystoneMobileScannerBuilder,
    this.presentation,
    super.key,
  });

  final String accountUuid;

  /// A null limit opens the optional NU9 review, with a distinct planner
  /// and no payment to resume. Send always supplies the original limit.
  final TxLimitExceededInfo? limitInfo;
  final Future<bool> Function()? nu9Window;
  final void Function(int sent, int total)? onNu9Submitted;
  final HardwareSignerKind? hardwareSignerKind;
  final HardwareConsolidationProgress? progress;
  final NoteConsolidationService? service;
  final ConsolidateNotesHardwareBatchHandler? onStartHardwareBatch;
  final ConsolidateNotesKeystoneBatchScanner? onScanKeystoneBatchResponse;
  final MobileKeystonePcztScannerBuilder? keystoneMobileScannerBuilder;
  final ValueChanged<ConsolidateNotesModalOutcome> onClose;
  final ConsolidateNotesPresentation? presentation;

  @override
  ConsumerState<ConsolidateNotesDialog> createState() =>
      _ConsolidateNotesDialogState();
}

// Keep the owner and service that prepared the round through late cleanup,
// even if the account changes or the dialog is disposed.
class _KeystoneReservation {
  _KeystoneReservation(this.service, this.accountUuid, this.requestId);

  final NoteConsolidationService service;
  final String accountUuid;
  final String requestId;
  Future<bool>? _discard;

  Future<bool> discard() => _discard ??= service
      .discardKeystoneRound(accountUuid: accountUuid, requestId: requestId)
      .then((released) {
        if (!released) _discard = null;
        return released;
      });
}

class _ConsolidateNotesDialogState
    extends ConsumerState<ConsolidateNotesDialog> {
  static const _desktopModalWidth = 380.0;

  late _DialogStage _stage;
  rust_sync.NoteConsolidationStatus? _status;
  List<String>? _approvals;
  bool get _isNu9 => widget.limitInfo == null;
  bool get _canPlan => widget.limitInfo?.consolidatable ?? true;
  List<String>? get _remainingApprovals =>
      _isNu9 ? _approvals!.sublist(_completedBatches) : null;

  int? _initialTargetNotesMax;
  String? _statusLoadError;
  NoteConsolidationCancelToken? _cancelToken;
  var _stopRequested = false;

  int _completedBatches = 0;
  int _totalBatches = 0;
  int _inputsConsolidated = 0;
  int _priorPendingOutputsCount = 0;
  HardwareConsolidationProgress? _keystoneProgress;
  int? _reservedRemainingSpendable;
  bool _closing = false;
  bool _stoppedEarly = false;
  bool _capReached = false;
  bool _needsMoreAfterConfirmation = false;
  bool _hasPendingBroadcast = false;
  String? _hardwareNotice;
  ConsolidateNotesModalOutcome? _storageFailure;
  String? _errorMessage;

  _KeystoneDesktopPhase _keystoneDesktopPhase = _KeystoneDesktopPhase.preparing;
  rust_sync.KeystoneConsolidationRoundResult? _keystoneRound;
  _KeystoneReservation? _keystoneReservation;
  Future<void>? _keystoneProveFuture;
  Future<void>? _preparingKeystoneRound;
  String? _keystoneError;
  bool _keystoneCancelling = false;
  bool _requoteAfterCleanup = false;
  int _keystoneSessionGen = 0;

  bool get _isKeystone =>
      widget.hardwareSignerKind == HardwareSignerKind.keystone;
  bool get _isLedger => widget.hardwareSignerKind == HardwareSignerKind.ledger;
  bool get _isHardware => widget.hardwareSignerKind != null;

  NoteConsolidationService get _service =>
      widget.service ?? ref.read(noteConsolidationServiceProvider);

  ConsolidateNotesPresentation get _effectivePresentation =>
      widget.presentation ??
      (kAppFormFactor == AppFormFactor.mobile
          ? ConsolidateNotesPresentation.mobileSheet
          : ConsolidateNotesPresentation.desktopDialog);

  int? get _remainingRequiredActionReduction {
    final progress = widget.progress ?? _keystoneProgress;
    if (progress != null) return progress.remainingReduction;
    final limit = widget.limitInfo;
    if (limit == null || !limit.exceedsActionLimit) return null;
    final initialReduction = limit.actionsRequired - limit.actionsMax;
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
    if (!_canPlan) {
      _stage = _DialogStage.intro;
    } else {
      _stage = _DialogStage.loadingStatus;
      unawaited(_loadStatus());
    }
  }

  @override
  void dispose() {
    _deviceDecision?.complete(false);
    _cancelToken?.cancel();
    _keystoneSessionGen++;
    final reservation = _keystoneReservation;
    _keystoneReservation = null;
    if (reservation != null) unawaited(reservation.discard());
    super.dispose();
  }

  Future<rust_sync.KeystoneConsolidationRoundResult?> _reserveKeystoneRound(
    NoteConsolidationService service,
    int priorPendingOutputsCount,
    int targetNotesMax,
  ) async {
    final accountUuid = widget.accountUuid;
    final preparation = Completer<void>();
    _preparingKeystoneRound = preparation.future;
    try {
      final round = await service.prepareKeystoneRound(
        accountUuid: accountUuid,
        priorPendingOutputsCount: priorPendingOutputsCount,
        targetNotesMax: targetNotesMax,
        nu9Approval: _remainingApprovals,
      );
      final reservation = _KeystoneReservation(
        service,
        accountUuid,
        round.requestId,
      );
      if (mounted) {
        _keystoneReservation = reservation;
        if (round.totalInputsCount + round.remainingSpendableNoteCount !=
            _status!.spendableNoteCount - (_isNu9 ? _inputsConsolidated : 0)) {
          return null;
        }
        _reservedRemainingSpendable = round.remainingSpendableNoteCount;
      } else {
        await reservation.discard();
      }
      return round;
    } catch (error) {
      if (_isNu9 && nu9PreparationChanged(error)) return null;
      rethrow;
    } finally {
      preparation.complete();
      _preparingKeystoneRound = null;
    }
  }

  Future<bool> _discardActiveKeystoneRound({bool requote = false}) async {
    if (!mounted || _keystoneCancelling) return false;
    setState(() => _keystoneCancelling = true);
    final preparation = _preparingKeystoneRound;
    if (preparation != null) await preparation;
    if (!mounted) return false;
    final reservation = _keystoneReservation;
    _keystoneProveFuture = null;
    final released = reservation == null || await reservation.discard();
    if (!mounted) return false;
    setState(() {
      _keystoneCancelling = false;
      _requoteAfterCleanup = !released && requote;
      if (released) {
        _keystoneReservation = null;
      } else {
        _stage = _DialogStage.error;
        _errorMessage = context.l10n.commonCancellationFailed;
      }
    });
    return released;
  }

  Future<void> _finishKeystoneCancellation({bool requote = false}) async {
    if (!await _discardActiveKeystoneRound(requote: requote) || !mounted) {
      return;
    }
    if (requote) {
      _closeStaleQuote();
      return;
    }
    setState(() {
      _keystoneRound = null;
      _keystoneError = null;
      _stage = _DialogStage.intro;
    });
  }

  bool _planUpdated = false;

  // A replacement must always return to review. Once a transaction was
  // submitted, an unrelated fresh plan cannot continue its approved suffix.
  void _closeStaleQuote() {
    if (_isNu9) {
      if (_completedBatches > 0) {
        setState(() {
          _stage = _DialogStage.error;
          _errorMessage = context.l10n.sendConsolidateNu9Changed;
        });
        return;
      }
      setState(() {
        _planUpdated = true;
        _stage = _DialogStage.loadingStatus;
        _status = null;
        _approvals = null;
      });
      unawaited(_loadStatus());
      return;
    }
    widget.onClose(
      _completedBatches > 0
          ? ConsolidateNotesModalOutcome.completed
          : ConsolidateNotesModalOutcome.requote,
    );
  }

  Future<void> _loadStatus() async {
    try {
      if (_isNu9) {
        final window = widget.nu9Window;
        // Riverpod refreshes must run after the modal has finished building.
        if (window != null && !await Future.microtask(window)) {
          throw StateError('NU9 preparation plan changed');
        }
        if (!mounted || _closing) return;
        final quote = await _service.loadNu9Preparation(
          accountUuid: widget.accountUuid,
        );
        if (!mounted || _closing) return;
        if (quote == null ||
            !quote.status.canConsolidate ||
            quote.approvals.isEmpty ||
            quote.approvals.length > kNoteConsolidationMaxBatchesCap ||
            quote.approvals.length != quote.status.batchesNeededCount) {
          throw StateError('NU9 preparation plan changed');
        }
        setState(() {
          _approvals = List.unmodifiable(quote.approvals);
          _status = quote.status;
          _initialTargetNotesMax = quote.status.targetNotesMax;
          _stage = _DialogStage.intro;
        });
        return;
      }
      final status = await _service.loadStatus(
        accountUuid: widget.accountUuid,
        requiredActionReduction: _remainingRequiredActionReduction,
      );
      if (!mounted) return;
      final progress = widget.progress ?? _keystoneProgress;
      if (progress != null &&
          progress.pendingFor(status.spendableNoteCount) == null) {
        // The spendable set changed outside the active series. Give the
        // composer a chance to re-quote instead of signing a stale batch.
        _closeStaleQuote();
        return;
      }
      setState(() {
        _priorPendingOutputsCount =
            progress?.pendingFor(status.spendableNoteCount) ?? 0;
        _status = status;
        _initialTargetNotesMax ??=
            progress?.targetNotesMax ?? status.targetNotesMax;
        _statusLoadError = null;
        if (_completedBatches > 0 &&
            (!status.canConsolidate || status.batchesNeededCount <= 0)) {
          _stage = _DialogStage.done;
        } else {
          _stage = _DialogStage.intro;
        }
      });
    } catch (error) {
      if (!mounted || _closing) return;
      setState(() {
        _status = null;
        _statusLoadError = friendlyConsolidationError(context.l10n, error);
        _stage = _DialogStage.error;
        _errorMessage = _statusLoadError;
      });
    }
  }

  Future<void> _startConsolidation() async {
    if (_closing || _stage != _DialogStage.intro) return;
    final status = _status;
    if (status == null ||
        !status.canConsolidate ||
        status.batchesNeededCount <= 0) {
      return;
    }

    if (_isKeystone) {
      if (_keystoneReservation != null) {
        setState(() {
          _stage = _DialogStage.error;
          _errorMessage = context.l10n.sendConsolidateErrorGeneric;
        });
        return;
      }
      if (_effectivePresentation == ConsolidateNotesPresentation.mobileSheet) {
        await _startMobileKeystoneRound(status);
      } else {
        await _startDesktopKeystoneRound(status);
      }
      return;
    }

    if (_isHardware) {
      await _startHardwareBatch(status);
      return;
    }

    final l10n = context.l10n;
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
      _needsMoreAfterConfirmation = false;
      _hasPendingBroadcast = false;
      _errorMessage = null;
    });

    final result = await _service.runSoftwareConsolidation(
      l10n: l10n,
      accountUuid: widget.accountUuid,
      initialStatus: status,
      nu9Approval: _remainingApprovals,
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

  // Keep the reservation owned by _startHardwareBatch until the user
  // authorizes this proposal or the normal cancellation path releases it.
  Completer<bool>? _deviceDecision;
  rust_sync.ConsolidationBatchProposalResult? _deviceProposal;
  Future<bool> _reviewDeviceProposal(
    rust_sync.ConsolidationBatchProposalResult proposal,
  ) {
    final decision = Completer<bool>();
    setState(() {
      _deviceProposal = proposal;
      _deviceDecision = decision;
      _stage = _DialogStage.deviceReview;
    });
    return decision.future;
  }

  void _decide(bool approved) {
    final decision = _deviceDecision;
    if (decision == null) return;
    setState(() {
      _deviceDecision = null;
      _deviceProposal = null;
      _stage = _DialogStage.inProgress;
    });
    decision.complete(approved);
  }

  String _planAction(AppLocalizations l10n) {
    if (_completedBatches > 0) {
      return _isKeystone
          ? l10n.sendConsolidateSignNextBatch
          : l10n.sendConsolidateNu9Next;
    }
    if (_isKeystone) return l10n.sendConsolidateNu9Keystone;
    if (_isLedger) {
      return _approvals!.length == 1
          ? l10n.sendConsolidateNu9LedgerReview
          : l10n.sendConsolidateNu9LedgerIndex(1, _approvals!.length);
    }
    if (widget.hardwareSignerKind == HardwareSignerKind.vault) {
      return l10n.sendConsolidateNu9VaultReview;
    }
    return l10n.sendConsolidateAction;
  }

  Widget _deviceReview(BuildContext context, bool isMobile) {
    final l10n = context.l10n;
    final proposal = _deviceProposal!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: SvgPicture.asset(
            'assets/icons/consolidation-banner.svg',
            width: 72,
            excludeFromSemantics: true,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (_completedBatches > 0)
          Text(
            l10n.sendConsolidateNu9Progress(
              _completedBatches,
              _approvals!.length,
            ),
            textAlign: TextAlign.center,
            style: AppTypography.labelLarge.copyWith(
              color: context.colors.text.primary,
            ),
          ),
        Text(
          _isLedger
              ? l10n.sendConsolidateNu9LedgerHelp
              : l10n.sendConsolidateNu9VaultHelp,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: context.colors.text.secondary,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        _SummaryRow(
          isMobile: isMobile,
          label: l10n.sendConsolidateNu9Notes,
          value: '${proposal.inputsCount}',
        ),
        const SizedBox(height: AppSpacing.xs),
        _SummaryRow(
          isMobile: isMobile,
          label: l10n.sendConsolidateNu9TransactionFee,
          value: ZecAmount.fromZatoshi(proposal.feeZatoshi).fee.toString(),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          key: const ValueKey('nu9_approve_transaction'),
          onPressed: () => _decide(true),
          expand: true,
          constrainContent: true,
          growWithContent: true,
          child: Text(
            _isLedger
                ? l10n.sendConsolidateNu9SignSend
                : l10n.sendConsolidateNu9VaultRequest,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        AppButton(
          key: const ValueKey('nu9_back_to_review'),
          onPressed: () => _decide(false),
          expand: true,
          constrainContent: true,
          growWithContent: true,
          variant: AppButtonVariant.ghost,
          child: Text(
            _completedBatches > 0
                ? l10n.sendConsolidateNu9Stop
                : l10n.vaultBackToReview,
          ),
        ),
      ],
    );
  }

  Future<void> _startHardwareBatch(
    rust_sync.NoteConsolidationStatus status,
  ) async {
    final l10n = context.l10n;
    final handler = widget.onStartHardwareBatch;
    if (handler == null) {
      setState(() {
        _stage = _DialogStage.error;
        _errorMessage = l10n.sendConsolidateErrorHardwareUnavailable;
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
    final priorPendingOutputsCount =
        widget.progress?.pendingFor(status.spendableNoteCount) ??
        _priorPendingOutputsCount;

    setState(() {
      _stage = _DialogStage.inProgress;
      _totalBatches = status.batchesNeededCount.clamp(
        1,
        kNoteConsolidationMaxBatchesCap,
      );
      _needsMoreAfterConfirmation = false;
      _errorMessage = null;
      _stopRequested = false;
    });

    final sendFlowId = newSendFlowId();
    rust_sync.ConsolidationBatchProposalResult? proposal;
    var cancelled = false;
    var handedOff = false;
    var requote = false;

    try {
      proposal = await service.proposeBatch(
        accountUuid: accountUuid,
        sendFlowId: sendFlowId,
        priorPendingOutputsCount: priorPendingOutputsCount,
        targetNotesMax: targetNotesMax,
        nu9Approval: _remainingApprovals,
      );
      if (!mounted) return;
      if (widget.progress != null &&
          proposal.remainingSpendableNoteCount + proposal.inputsCount !=
              status.spendableNoteCount) {
        // The wallet changed between quote and reservation. Release first.
        requote = true;
        return;
      }
      final ownAddress = await service.loadOwnUnifiedAddress(
        accountUuid: accountUuid,
      );
      if (!mounted) return;

      if (_isNu9 && !await _reviewDeviceProposal(proposal)) {
        cancelled = true;
        return;
      }
      if (!mounted) return;
      final outcome = await handler(
        proposal: proposal,
        sendFlowId: sendFlowId,
        ownUnifiedAddress: ownAddress,
        targetNotesMax: targetNotesMax,
        priorPendingOutputsCount: priorPendingOutputsCount,
      );
      if (outcome.proposalConsumed ||
          outcome.status == ConsolidateNotesHardwareBatchStatus.handedOff ||
          outcome.status == ConsolidateNotesHardwareBatchStatus.broadcasted) {
        handedOff = true;
      }
      if (!mounted) return;

      switch (outcome.status) {
        case ConsolidateNotesHardwareBatchStatus.handedOff:
          widget.onClose(ConsolidateNotesModalOutcome.handedOffToHardware);
          return;
        case ConsolidateNotesHardwareBatchStatus.cancelled:
          // Retrying before discard completes would race the input locks.
          cancelled = true;
          return;
        case ConsolidateNotesHardwareBatchStatus.broadcasted:
          if (_isNu9 && outcome.hasPendingBroadcast) {
            // A checkpoint or an uncertain receipt does not confirm a batch.
            // Keep Send's guidance, including tracking failures and refusals.
            setState(() {
              final notice = outcome.statusMessage?.trim();
              _hardwareNotice = notice == null || notice.isEmpty
                  ? l10n.sendConsolidateNu9Uncertain
                  : notice;
              _hasPendingBroadcast = true;
              _stage = _DialogStage.done;
            });
            return;
          }
          setState(() {
            _completedBatches += 1;
            _priorPendingOutputsCount += 1;
            _inputsConsolidated += outcome.inputsConsolidated;
            _needsMoreAfterConfirmation = outcome.needsMoreAfterConfirmation;
            _hasPendingBroadcast =
                _hasPendingBroadcast || outcome.hasPendingBroadcast;
          });
          if (_isNu9) {
            if (_remainingApprovals!.isEmpty) {
              _finishSubmitted();
            } else {
              setState(() => _stage = _DialogStage.intro);
            }
          } else if (outcome.needsMoreBatches && !outcome.hasPendingBroadcast) {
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
                outcome.errorMessage ?? l10n.sendConsolidateErrorGeneric;
          });
          return;
      }
    } catch (error) {
      if (!mounted) return;
      if (_isNu9 && proposal == null && nu9PreparationChanged(error)) {
        _closeStaleQuote();
        return;
      }
      setState(() {
        _stage = _DialogStage.error;
        _errorMessage = friendlyConsolidationError(context.l10n, error);
      });
    } finally {
      if (!handedOff && proposal != null) {
        final released = await service.discardProposal(
          proposalId: proposal.proposalId,
          sendFlowId: sendFlowId,
          accountUuid: accountUuid,
          syncNotifier: syncNotifier,
          logContext: 'ConsolidateNotesDialog(hardware-cleanup)',
        );
        if (mounted && cancelled) {
          if (_isNu9 && released && _completedBatches > 0) {
            _finishSubmitted();
          } else {
            setState(() {
              if (!released) {
                _errorMessage = l10n.commonCancellationFailed;
                _stage = _DialogStage.error;
              } else {
                _stoppedEarly = _completedBatches > 0;
                _stage = _stoppedEarly ? _DialogStage.done : _DialogStage.intro;
              }
            });
          }
        }
        if (mounted && requote) {
          if (released) {
            widget.onClose(ConsolidateNotesModalOutcome.requote);
          } else {
            setState(() {
              _stage = _DialogStage.error;
              _errorMessage = l10n.commonCancellationFailed;
            });
          }
        }
      }
    }
  }

  Future<void> _startDesktopKeystoneRound(
    rust_sync.NoteConsolidationStatus status,
  ) async {
    final service = _service;
    final gen = ++_keystoneSessionGen;
    final targetNotesMax = _initialTargetNotesMax ?? status.targetNotesMax;
    final priorPendingOutputsCount = _priorPendingOutputsCount;

    setState(() {
      _stage = _DialogStage.keystoneSigning;
      _keystoneDesktopPhase = _KeystoneDesktopPhase.preparing;
      _keystoneRound = null;
      _keystoneProveFuture = null;
      _keystoneError = null;
      _keystoneCancelling = false;
      _errorMessage = null;
    });

    try {
      final round = await _reserveKeystoneRound(
        service,
        priorPendingOutputsCount,
        targetNotesMax,
      );
      if (!mounted || gen != _keystoneSessionGen) return;
      if (round == null) {
        await _finishKeystoneCancellation(requote: true);
        return;
      }
      final proveFuture = service.proveKeystoneRound(
        requestId: round.requestId,
      );
      unawaited(proveFuture.catchError((Object _) {}));
      _keystoneProveFuture = proveFuture;

      setState(() {
        _keystoneRound = round;
        _keystoneDesktopPhase = _KeystoneDesktopPhase.ready;
        _keystoneError = null;
      });
    } catch (error) {
      if (!mounted || gen != _keystoneSessionGen) return;
      if (!await _discardActiveKeystoneRound()) return;
      if (!mounted || gen != _keystoneSessionGen) return;
      setState(() {
        _keystoneDesktopPhase = _KeystoneDesktopPhase.failed;
        _keystoneError = friendlyConsolidationError(context.l10n, error);
      });
    }
  }

  // Only a failure before the first dispatch can be retried. Keep both the
  // signed bytes and the Rust reservation until the user makes a decision.
  Future<rust_sync.KeystoneConsolidationCompleteResult?> _submitKeystoneRound(
    BuildContext signingContext,
    NoteConsolidationService service,
    String requestId,
    List<int> responseCbor,
  ) async {
    while (mounted &&
        signingContext.mounted &&
        _keystoneReservation?.requestId == requestId) {
      final result = await service.completeKeystoneRound(
        accountUuid: widget.accountUuid,
        requestId: requestId,
        responseCbor: responseCbor,
      );
      if (result.status != 'retryable') {
        if (_keystoneReservation?.requestId == requestId) {
          _keystoneReservation = null;
        }
        return result;
      }
      if (!mounted || !signingContext.mounted) return null;
      final l10n = signingContext.l10n;
      final theme = signingContext.appTheme;
      Widget actions(BuildContext ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.sendErrorNetwork,
            style: AppTypography.bodyMedium.copyWith(
              color: theme.colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            key: const ValueKey('consolidation_retry'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.commonRetry),
          ),
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            key: const ValueKey('consolidation_abandon'),
            variant: AppButtonVariant.ghost,
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.commonCancel),
          ),
        ],
      );
      final retry =
          _effectivePresentation == ConsolidateNotesPresentation.mobileSheet
          ? await showAppMobileSheet<bool>(
              context: signingContext,
              builder: (ctx) => MobileModalScaffold(
                title: l10n.sendConsolidateStatusFailed,
                onClose: () => Navigator.of(ctx).pop(false),
                child: actions(ctx),
              ),
            )
          : await showDialog<bool>(
              context: signingContext,
              builder: (ctx) => AppTheme(
                data: theme,
                child: Center(
                  child: Material(
                    type: MaterialType.transparency,
                    child: AppModalCard(child: actions(ctx)),
                  ),
                ),
              ),
            );
      if (retry != true) return null;
    }
    return null;
  }

  Future<void> _scanAndCompleteDesktopKeystoneRound() async {
    if (_keystoneDesktopPhase != _KeystoneDesktopPhase.ready ||
        _keystoneCancelling) {
      return;
    }
    final round = _keystoneRound;
    final service = _keystoneReservation?.service;
    if (round == null || service == null) return;
    final gen = _keystoneSessionGen;

    final List<int>? responseCbor;
    final customScanner = widget.onScanKeystoneBatchResponse;
    if (customScanner != null) {
      responseCbor = await customScanner();
    } else {
      responseCbor = await context.push<List<int>>(
        '/send/keystone/scan',
        extra: const KeystoneSendScanArgs.batch(),
      );
    }
    if (responseCbor == null || !mounted || gen != _keystoneSessionGen) {
      return;
    }

    setState(() {
      _keystoneDesktopPhase = _KeystoneDesktopPhase.broadcasting;
      _keystoneError = null;
    });

    try {
      final proveFuture = _keystoneProveFuture;
      if (proveFuture != null) {
        await proveFuture;
      }
      if (!mounted || gen != _keystoneSessionGen) return;
      final result = await _submitKeystoneRound(
        context,
        service,
        round.requestId,
        responseCbor,
      );
      if (result == null) {
        await _finishKeystoneCancellation();
        return;
      }
      _keystoneProveFuture = null;
      if (!mounted || gen != _keystoneSessionGen) return;
      await _handleKeystoneRoundCompleted(result);
    } catch (error) {
      if (!await _discardActiveKeystoneRound()) return;
      if (!mounted || gen != _keystoneSessionGen) return;
      setState(() {
        _keystoneDesktopPhase = _KeystoneDesktopPhase.failed;
        _keystoneError = friendlyConsolidationError(context.l10n, error);
      });
    }
  }

  Future<void> _cancelDesktopKeystoneRound() async {
    if (_keystoneCancelling ||
        _keystoneDesktopPhase == _KeystoneDesktopPhase.broadcasting) {
      return;
    }
    _keystoneSessionGen++;
    await _finishKeystoneCancellation();
  }

  Future<void> _startMobileKeystoneRound(
    rust_sync.NoteConsolidationStatus status,
  ) async {
    final service = _service;
    final gen = ++_keystoneSessionGen;
    final targetNotesMax = _initialTargetNotesMax ?? status.targetNotesMax;
    final priorPendingOutputsCount = _priorPendingOutputsCount;
    final l10n = context.l10n;
    setState(() => _stage = _DialogStage.keystoneSigning);
    var flowCancelled = false;
    var staleQuote = false;
    Future<void>? proveFuture;
    String? roundRequestId;

    final result = await context
        .push<rust_sync.KeystoneConsolidationCompleteResult>(
          '/send/consolidation/keystone-sign',
          extra: MobileKeystonePcztSigningFlow(
            title: l10n.sendConsolidateAction,
            description: l10n.sendConsolidateKeystoneMobileDescription,
            keyPrefix: 'consolidate_keystone_sign',
            logTag: 'ConsolidateNotesKeystoneMobile',
            expectedSignedUrType: 'zcash-batch-sig-result',
            scannerBuilder: widget.keystoneMobileScannerBuilder,
            signedPcztDecoder: (cbor) async => Uint8List.fromList(cbor),
            preparePczt: (_, _) async {
              final round = await _reserveKeystoneRound(
                service,
                priorPendingOutputsCount,
                targetNotesMax,
              );
              if (flowCancelled || !mounted || gen != _keystoneSessionGen) {
                throw const MobileKeystonePcztSigningAborted();
              }
              if (round == null) {
                staleQuote = true;
                throw const MobileKeystonePcztSigningAborted();
              }
              roundRequestId = round.requestId;
              final proving = service.proveKeystoneRound(
                requestId: round.requestId,
              );
              unawaited(proving.catchError((Object _) {}));
              proveFuture = proving;
              return MobileKeystonePcztSigningPayload(
                requestSummary: _isNu9
                    ? '${l10n.sendConsolidateKeystoneSignTitle(round.batchCount)}\n${l10n.sendConsolidateKeystoneSignSubtitle(round.totalInputsCount, ZecAmount.fromZatoshi(round.totalFeeZatoshi).fee.toString())}'
                    : null,
                nextLabel: _isNu9
                    ? l10n.sendConsolidateKeystoneScanSignature
                    : null,
                urParts: round.urParts,
                pcztWithProofs: proving.then((_) => const <int>[]),
              );
            },
            onSigned: (signedContext, _, _, signedCbor) async {
              final reqId = roundRequestId;
              if (reqId == null) {
                throw StateError('Keystone consolidation round not found.');
              }
              final proving = proveFuture;
              if (proving != null) {
                await proving;
              }
              if (!signedContext.mounted || flowCancelled) return;
              final completeResult = await _submitKeystoneRound(
                signedContext,
                service,
                reqId,
                signedCbor,
              );
              if (signedContext.mounted) {
                signedContext.pop(completeResult);
              }
            },
            // A late preparation can abort while the page is sliding out.
            // Never let its dismissal pop the sheet underneath.
            onCancel: () {
              if (flowCancelled || !mounted || gen != _keystoneSessionGen) {
                return;
              }
              flowCancelled = true;
              context.pop();
            },
            friendlyError: (error) => friendlyConsolidationError(l10n, error),
          ),
        );

    if (result == null) {
      flowCancelled = true;
      await _finishKeystoneCancellation(requote: staleQuote);
      return;
    }
    if (!mounted || gen != _keystoneSessionGen) return;
    await _handleKeystoneRoundCompleted(result);
  }

  Future<void> _handleKeystoneRoundCompleted(
    rust_sync.KeystoneConsolidationCompleteResult result,
  ) async {
    final l10n = context.l10n;
    _completedBatches += result.broadcastedCount;
    _inputsConsolidated += result.inputsConsolidatedCount;
    _priorPendingOutputsCount += result.broadcastedCount;

    if (result.status == 'broadcasted_storage_failed' ||
        result.status == 'partial_storage_failed') {
      setState(() {
        _keystoneRound = null;
        _storageFailure = result.status == 'broadcasted_storage_failed'
            ? ConsolidateNotesModalOutcome.storageFailed
            : ConsolidateNotesModalOutcome.partialStorageFailed;
        _stage = _DialogStage.done;
      });
      return;
    }

    if (result.status == 'partial_broadcast') {
      setState(() {
        _keystoneRound = null;
        _stoppedEarly = true;
        _stage = _DialogStage.done;
      });
      return;
    }

    if (result.broadcastFailureKind == 'rejected') {
      final rawMessage = result.message ?? '';
      final txLimit = parseTxLimitExceededError(rawMessage);
      final errorMessage = txLimit != null
          ? friendlyTxLimitExceededMessage(l10n, txLimit)
          : l10n.sendConsolidateErrorGeneric;
      setState(() {
        _keystoneRound = null;
        _keystoneError = null;
        _stage = _DialogStage.error;
        _errorMessage = errorMessage;
      });
      return;
    }

    if (result.status != 'broadcasted') {
      if (result.status == 'pending_broadcast' &&
          result.broadcastedCount == 0) {
        setState(() {
          _keystoneRound = null;
          _keystoneError = null;
          _stage = _DialogStage.error;
          _errorMessage = result.message == null
              ? l10n.sendConsolidateErrorGeneric
              : friendlyConsolidationError(l10n, result.message!);
        });
        return;
      }
      setState(() {
        _keystoneRound = null;
        _keystoneError = null;
        if (_isNu9) {
          _hardwareNotice = l10n.sendConsolidateNu9Uncertain;
        }
        _hasPendingBroadcast = true;
        _stoppedEarly = true;
        _stage = _DialogStage.done;
      });
      return;
    }

    if (_isNu9 && result.broadcastedCount > 0) {
      // Reuse only the remaining approved batches. A fresh Home quote
      // deliberately excludes accounts with pending change.
      setState(() {
        _keystoneRound = null;
        _keystoneError = null;
        _stage = _remainingApprovals!.isEmpty
            ? _DialogStage.done
            : _DialogStage.intro;
      });
      if (_remainingApprovals!.isEmpty) _finishSubmitted();
      return;
    }
    if (result.needsMoreRounds && result.broadcastedCount > 0) {
      // The reservation and pending count refer to the same snapshot. Stop
      // here if the target was met, even if the continuation flag is stale.
      final progress = HardwareConsolidationProgress(
        targetNotesMax: _initialTargetNotesMax!,
        remainingSpendable: _reservedRemainingSpendable!,
        pendingOutputs: _priorPendingOutputsCount,
      );
      if (progress.remainingReduction > 0) {
        _keystoneProgress = progress;
        setState(() {
          _keystoneRound = null;
          _keystoneError = null;
          _needsMoreAfterConfirmation = false;
          _stage = _DialogStage.loadingStatus;
        });
        await _loadStatus();
        return;
      }
    }

    setState(() {
      _keystoneRound = null;
      _keystoneError = null;
      _needsMoreAfterConfirmation = result.needsMoreAfterConfirmation;
      _stage = _DialogStage.done;
    });
  }

  void _requestStop() {
    if (_stopRequested) return;
    _cancelToken?.cancel();
    setState(() => _stopRequested = true);
  }

  String _title(AppLocalizations l10n) {
    if (_isNu9 &&
        (_stage == _DialogStage.intro ||
            _stage == _DialogStage.loadingStatus)) {
      return l10n.sendConsolidateAction;
    }
    return switch (_stage) {
      _DialogStage.loadingStatus => l10n.sendConsolidateCtaFirst,
      _DialogStage.intro =>
        _canPlan
            ? l10n.sendConsolidateCtaFirst
            : l10n.sendConsolidateTitleTooLarge,
      _DialogStage.deviceReview =>
        _approvals!.length == 1
            ? l10n.ledgerSigningTitleSign
            : l10n.sendConsolidateNu9SignIndex(
                _completedBatches + 1,
                _approvals!.length,
              ),
      _DialogStage.inProgress => l10n.sendConsolidateTitleInProgress,
      _DialogStage.keystoneSigning => l10n.sendConsolidateAction,
      _DialogStage.done
          when _storageFailure == ConsolidateNotesModalOutcome.storageFailed =>
        l10n.sendConsolidateStatusSent,
      _DialogStage.done when _storageFailure != null =>
        l10n.sendConsolidateTitlePaused,
      _DialogStage.done when _isNu9 && _hasPendingBroadcast =>
        l10n.sendConsolidateTitlePaused,
      _DialogStage.done when _isNu9 && _stoppedEarly =>
        l10n.sendConsolidateTitleStopped,
      _DialogStage.done =>
        _capReached || _needsMoreAfterConfirmation
            ? l10n.sendConsolidateTitleMoreNeeded
            : _hasPendingBroadcast
            ? l10n.sendConsolidateTitlePaused
            : l10n.sendConsolidateTitleWaitingConfirmation,
      _DialogStage.error =>
        _completedBatches > 0
            ? l10n.sendConsolidateTitleStopped
            : l10n.sendConsolidateStatusFailed,
    };
  }

  bool get _canDismiss =>
      _stage != _DialogStage.inProgress &&
      _stage != _DialogStage.keystoneSigning;

  void _finishSubmitted() {
    if (_closing) return;
    _closing = true;
    widget.onNu9Submitted?.call(_completedBatches, _approvals!.length);
    widget.onClose(ConsolidateNotesModalOutcome.completed);
  }

  void _handleClose() {
    if (_closing || !_canDismiss || _keystoneCancelling) return;
    if (_isNu9 && _stage == _DialogStage.intro && _completedBatches > 0) {
      _finishSubmitted();
      return;
    }
    if (_stage == _DialogStage.deviceReview) {
      _decide(false);
      return;
    }
    if (_keystoneReservation != null) {
      unawaited(_finishKeystoneCancellation(requote: _requoteAfterCleanup));
      return;
    }
    _closing = true;
    final outcome = _hasPendingBroadcast
        ? ConsolidateNotesModalOutcome.pendingBroadcast
        : _completedBatches > 0
        ? ConsolidateNotesModalOutcome.completed
        : ConsolidateNotesModalOutcome.cancelled;
    widget.onClose(_storageFailure ?? outcome);
  }

  String _introBodyText(AppLocalizations l10n) {
    final info = widget.limitInfo;
    if (info == null) return l10n.sendConsolidateNu9Intro;
    if (!info.consolidatable) {
      return l10n.sendConsolidateIntroTooLargeBody;
    }
    return l10n.sendConsolidateIntroBody;
  }

  Widget _buildHeaderIcon(BuildContext context) {
    final colors = context.colors;
    final (String icon, Color iconColor) = switch (_stage) {
      _DialogStage.done
          when _storageFailure != null ||
              (_isNu9 && _stoppedEarly) ||
              _capReached ||
              _needsMoreAfterConfirmation ||
              _hasPendingBroadcast =>
        (AppIcons.warning, colors.icon.regular),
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
        child: AppIcon(icon, size: AppIconSize.medium, color: iconColor),
      ),
    );
  }

  Widget _nu9Review(
    BuildContext context,
    rust_sync.NoteConsolidationStatus status,
    bool isMobile,
    String feeText,
  ) {
    final l10n = context.l10n;
    final colors = context.colors;
    final guidance = AppTypography.bodyMedium.copyWith(
      color: colors.text.secondary,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_planUpdated && _completedBatches == 0) ...[
          Text(
            l10n.sendConsolidateNu9Updated,
            style: AppTypography.labelLarge.copyWith(
              color: colors.text.brandCrimson,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
        if (_completedBatches > 0)
          Text(
            l10n.sendConsolidateNu9Progress(
              _completedBatches,
              status.batchesNeededCount,
            ),
            style: AppTypography.labelLarge.copyWith(
              color: colors.text.brandCrimson,
            ),
          ),
        Text(
          l10n.sendConsolidateNu9Combine(
            status.notesToConsolidateCount,
            status.batchesNeededCount,
          ),
          style: guidance,
        ),
        const SizedBox(height: AppSpacing.sm),
        Nu9NoteChart(
          before: status.spendableNoteCount,
          after: status.targetNotesMax,
        ),
        const SizedBox(height: AppSpacing.sm),
        _SummaryRow(
          isMobile: isMobile,
          label: l10n.sendConsolidateTransactionsLabel,
          value: '${status.batchesNeededCount}',
        ),
        const SizedBox(height: AppSpacing.xs),
        _SummaryRow(
          isMobile: isMobile,
          label: l10n.sendConsolidateNu9Fee,
          value: feeText,
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(l10n.sendConsolidateNu9Intro, style: guidance),
        const SizedBox(height: AppSpacing.xs),
        Container(
          decoration: BoxDecoration(
            border: BorderDirectional(
              start: BorderSide(color: colors.text.brandCrimson, width: 2),
            ),
          ),
          padding: const EdgeInsetsDirectional.only(start: AppSpacing.s),
          child: Text(
            l10n.sendConsolidateNu9Wait(kNoteConsolidationConfirmations),
            style: guidance,
          ),
        ),
        if (_isHardware && _approvals!.length > 1) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            _isLedger
                ? l10n.sendConsolidateNu9Ledger(_remainingApprovals!.length)
                : _isKeystone
                ? l10n.sendConsolidateKeystoneGuidance
                : l10n.sendConsolidateNu9Vault(_remainingApprovals!.length),
            style: guidance,
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  Widget _scrollBody(BuildContext context) {
    final body = _buildBody(context);
    if (!_isNu9 || _stage != _DialogStage.intro) {
      return SingleChildScrollView(child: body);
    }
    final l10n = context.l10n;
    final isMobile =
        _effectivePresentation == ConsolidateNotesPresentation.mobileSheet;
    final actions = _buildConfirmActions(
      isMobile: isMobile,
      primaryLabel: _planAction(l10n),
      secondaryLabel: _completedBatches > 0
          ? l10n.sendConsolidateNu9Stop
          : l10n.commonCancel,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep both actions reachable even in short windows or at large text scales.
        if (constraints.maxHeight < 360 ||
            MediaQuery.textScalerOf(context).scale(16) > 22) {
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [body, actions],
            ),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(child: SingleChildScrollView(child: body)),
            actions,
          ],
        );
      },
    );
  }

  Widget _buildBody(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isMobile =
        _effectivePresentation == ConsolidateNotesPresentation.mobileSheet;
    final guidanceStyle =
        (isMobile ? AppTypography.bodyMedium : AppTypography.bodySmall)
            .copyWith(color: colors.text.secondary);

    switch (_stage) {
      case _DialogStage.loadingStatus:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _introBodyText(l10n),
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
              child: Text(l10n.commonCancel),
            ),
          ],
        );

      case _DialogStage.intro:
        final status = _status;
        final canConsolidateNow =
            _canPlan &&
            status != null &&
            status.canConsolidate &&
            status.batchesNeededCount > 0;
        final feeText = status == null
            ? ''
            : ZecAmount.fromZatoshi(
                status.estimatedTotalFeeZatoshi,
              ).fee.toString();

        if (_isNu9 && canConsolidateNow) {
          return _nu9Review(context, status, isMobile, feeText);
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _introBodyText(l10n),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (_canPlan && status != null) ...[
              const SizedBox(height: AppSpacing.sm),
              if (canConsolidateNow) ...[
                if (_completedBatches > 0 && _isHardware) ...[
                  Text(
                    l10n.sendConsolidateRoundProgressSummary(
                      _inputsConsolidated,
                      _completedBatches,
                    ),
                    key: const ValueKey('consolidate_round_progress_summary'),
                    style:
                        (isMobile
                                ? AppTypography.bodyMedium
                                : AppTypography.bodySmall)
                            .copyWith(color: colors.text.accent),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                ],
                _ConsolidationSummaryCard(
                  isMobile: isMobile,
                  transactionsText: '${status.batchesNeededCount}',
                  networkFeeText: feeText,
                  destinationText: l10n.sendConsolidateYourOwnWallet,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  l10n.sendConsolidateConfirmGuidance(
                    kNoteConsolidationConfirmations,
                  ),
                  style: guidanceStyle,
                ),
                if (_isLedger) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    l10n.sendConsolidateLedgerGuidance,
                    style: guidanceStyle,
                  ),
                ] else if (widget.hardwareSignerKind ==
                    HardwareSignerKind.vault) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(l10n.sendConsolidateVaultGuidance, style: guidanceStyle),
                ] else if (_isKeystone) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  Text(
                    l10n.sendConsolidateKeystoneGuidance,
                    style: guidanceStyle,
                  ),
                ],
              ] else ...[
                Text(
                  l10n.sendConsolidateNoEligibleGuidance,
                  style: guidanceStyle,
                ),
              ],
            ],
            const SizedBox(height: AppSpacing.md),
            if (canConsolidateNow)
              _buildConfirmActions(
                isMobile: isMobile,
                primaryLabel:
                    _isHardware &&
                        (_completedBatches > 0 || widget.progress != null)
                    ? l10n.sendConsolidateSignNextBatch
                    : l10n.sendConsolidateAction,
                secondaryLabel: _completedBatches > 0
                    ? l10n.sendConsolidateDoneForNow
                    : l10n.commonCancel,
              )
            else
              AppButton(
                key: const ValueKey('consolidate_close_button'),
                onPressed: _handleClose,
                variant: AppButtonVariant.primary,
                expand: true,
                child: Text(l10n.sendConsolidateGotIt),
              ),
          ],
        );

      case _DialogStage.deviceReview:
        return _deviceReview(context, isMobile);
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
              l10n.sendConsolidateProgressBatch(current, total),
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
                  ? l10n.sendConsolidateStoppingGuidance
                  : l10n.sendConsolidateDoNotClose,
              style: guidanceStyle,
            ),
            if (!_isHardware) ...[
              const SizedBox(height: AppSpacing.md),
              AppButton(
                key: const ValueKey('consolidate_stop_button'),
                onPressed: _stopRequested ? null : _requestStop,
                variant: AppButtonVariant.ghost,
                expand: true,
                child: Text(
                  _stopRequested
                      ? l10n.sendConsolidateStopping
                      : l10n.sendConsolidateStop,
                ),
              ),
            ],
          ],
        );

      case _DialogStage.keystoneSigning:
        return const Center(child: CircularProgressIndicator());

      case _DialogStage.done:
        final summaryText =
            _hardwareNotice ??
            _storageFailure?.blockingNotice(l10n) ??
            (_hasPendingBroadcast
                ? _completedBatches > 0
                      ? l10n.sendConsolidateDonePendingBroadcast(
                          _inputsConsolidated,
                          _completedBatches,
                        )
                      : l10n.sendConsolidateDonePendingBroadcastUnknown
                : _isNu9
                ? _completedBatches == 0
                      ? l10n.sendConsolidateNu9Changed
                      : l10n.sendConsolidateConfirmGuidance(
                          kNoteConsolidationConfirmations,
                        )
                : _completedBatches == 0
                ? l10n.sendConsolidateDoneNoneNeeded
                : _capReached
                ? l10n.sendConsolidateDoneCapReached(
                    _inputsConsolidated,
                    _completedBatches,
                    kNoteConsolidationConfirmations,
                  )
                : _stoppedEarly
                ? l10n.sendConsolidateDoneStoppedEarly(
                    _inputsConsolidated,
                    _completedBatches,
                    kNoteConsolidationConfirmations,
                  )
                : _needsMoreAfterConfirmation
                ? l10n.sendConsolidateDoneMoreAfterConfirmation(
                    _inputsConsolidated,
                    _completedBatches,
                    kNoteConsolidationConfirmations,
                  )
                : l10n.sendConsolidateDoneSuccess(
                    _inputsConsolidated,
                    _completedBatches,
                    kNoteConsolidationConfirmations,
                  ));
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isNu9 &&
                _completedBatches > 0 &&
                (!_hasPendingBroadcast || _isHardware)) ...[
              Text(
                l10n.sendConsolidateNu9Progress(
                  _completedBatches,
                  _approvals!.length,
                ),
                style: guidanceStyle,
              ),
              const SizedBox(height: AppSpacing.xs),
            ],
            Text(
              summaryText,
              key: const ValueKey('consolidate_done_summary'),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
            if (_hasPendingBroadcast && _hardwareNotice == null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(l10n.sendConsolidatePendingGuidance, style: guidanceStyle),
            ],
            const SizedBox(height: AppSpacing.md),
            AppButton(
              key: const ValueKey('consolidate_back_to_send_button'),
              onPressed: _handleClose,
              variant: AppButtonVariant.primary,
              expand: true,
              child: Text(
                _isNu9 ? l10n.commonDone : l10n.sendConsolidateBackToSend,
              ),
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
                _isNu9
                    ? l10n.sendConsolidateNu9Progress(
                        _completedBatches,
                        _approvals!.length,
                      )
                    : l10n.sendConsolidatePartialErrorSummary(
                        _inputsConsolidated,
                        _completedBatches,
                      ),
                key: const ValueKey('consolidate_partial_summary'),
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.accent,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
            ],
            Text(
              _errorMessage ?? l10n.sendConsolidateErrorGeneric,
              key: const ValueKey('consolidate_error_message'),
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.destructive,
              ),
            ),
            if (_completedBatches > 0) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                l10n.sendConsolidatePartialErrorGuidance(
                  kNoteConsolidationConfirmations,
                ),
                style: guidanceStyle,
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            AppButton(
              key: const ValueKey('consolidate_done_button'),
              onPressed: _keystoneCancelling ? null : _handleClose,
              variant: AppButtonVariant.primary,
              expand: true,
              child: Text(
                _keystoneReservation != null
                    ? l10n.commonRetry
                    : l10n.commonDone,
              ),
            ),
          ],
        );
    }
  }

  Widget _buildConfirmActions({
    required bool isMobile,
    required String primaryLabel,
    required String secondaryLabel,
  }) {
    if (isMobile || _isNu9) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppButton(
            key: const ValueKey('consolidate_confirm_button'),
            onPressed: () => unawaited(_startConsolidation()),
            variant: AppButtonVariant.primary,
            expand: true,
            constrainContent: true,
            growWithContent: true,
            child: Text(primaryLabel, textAlign: TextAlign.center),
          ),
          const SizedBox(height: AppSpacing.xs),
          AppButton(
            key: const ValueKey('consolidate_cancel_button'),
            onPressed: _handleClose,
            variant: AppButtonVariant.ghost,
            expand: true,
            constrainContent: true,
            growWithContent: true,
            child: Text(secondaryLabel),
          ),
        ],
      );
    }

    return AppModalActions(
      cancelKey: const ValueKey('consolidate_cancel_button'),
      actionKey: const ValueKey('consolidate_confirm_button'),
      cancelLabel: secondaryLabel,
      actionLabel: primaryLabel,
      onCancel: _handleClose,
      onAction: () => unawaited(_startConsolidation()),
    );
  }

  Widget _buildDesktopKeystoneModal(BuildContext context) {
    final l10n = context.l10n;
    final round = _keystoneRound;
    final isBroadcasting =
        _keystoneDesktopPhase == _KeystoneDesktopPhase.broadcasting;
    final isReady = _keystoneDesktopPhase == _KeystoneDesktopPhase.ready;
    final isFailed = _keystoneDesktopPhase == _KeystoneDesktopPhase.failed;
    final modalPhase = switch (_keystoneDesktopPhase) {
      _KeystoneDesktopPhase.preparing || _KeystoneDesktopPhase.broadcasting =>
        AirgappedSigningModalPhase.preparing,
      _KeystoneDesktopPhase.ready => AirgappedSigningModalPhase.ready,
      _KeystoneDesktopPhase.failed => AirgappedSigningModalPhase.failed,
    };

    final String title;
    final String subtitle;
    final String? instruction;
    if (isBroadcasting) {
      title = l10n.sendConsolidateAction;
      subtitle = l10n.sendConsolidateKeystoneSubmittingSubtitle;
      instruction = l10n.sendConsolidateKeystoneSubmittingInstruction;
    } else if (isReady && round != null) {
      final feeText = ZecAmount.fromZatoshi(
        round.totalFeeZatoshi,
      ).fee.toString();
      title = l10n.sendConsolidateKeystoneSignTitle(round.batchCount);
      subtitle = l10n.sendConsolidateKeystoneSignSubtitle(
        round.totalInputsCount,
        feeText,
      );
      instruction = l10n.sendConsolidateKeystoneSignInstruction(
        round.batchCount,
      );
    } else if (isFailed) {
      title = l10n.sendConsolidateAction;
      subtitle = l10n.sendConsolidateKeystoneFailedSubtitle;
      instruction = null;
    } else {
      title = l10n.sendConsolidateAction;
      subtitle = l10n.sendConsolidateKeystonePreparingSubtitle;
      instruction = l10n.sendConsolidateKeystonePreparingInstruction;
    }

    return ExternalActionGuardHold(
      child: PopScope<ConsolidateNotesModalOutcome>(
        canPop: false,
        child: AirgappedSigningModal(
          phase: modalPhase,
          urParts: round?.urParts ?? const <String>[],
          error: _keystoneError,
          title: title,
          subtitle: subtitle,
          instruction: instruction,
          primaryLabel: isReady
              ? l10n.sendConsolidateKeystoneScanSignature
              : null,
          onPrimary: isReady && !_keystoneCancelling
              ? () => unawaited(_scanAndCompleteDesktopKeystoneRound())
              : null,
          secondaryLabel: isBroadcasting
              ? null
              : _keystoneCancelling
              ? l10n.commonCancelling
              : l10n.commonCancel,
          onSecondary: isBroadcasting || _keystoneCancelling
              ? null
              : () => unawaited(_cancelDesktopKeystoneRound()),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final title = _title(context.l10n);

    if (_effectivePresentation == ConsolidateNotesPresentation.mobileSheet) {
      return PopScope<ConsolidateNotesModalOutcome>(
        // A direct system pop returns null, which the composer treats as
        // cancellation even after a batch was submitted.
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleClose();
        },
        child: MobileModalScaffold(
          title: title,
          titleMaxLines: _isNu9 ? 2 : 1,
          constrainBody: _isNu9 && _stage == _DialogStage.intro,
          leading:
              _isNu9 &&
                  (_stage == _DialogStage.intro ||
                      _stage == _DialogStage.deviceReview)
              ? null
              : _buildHeaderIcon(context),
          showClose: _canDismiss,
          onClose: _handleClose,
          child: _scrollBody(context),
        ),
      );
    }

    if (_stage == _DialogStage.keystoneSigning) {
      return _buildDesktopKeystoneModal(context);
    }

    return PopScope<ConsolidateNotesModalOutcome>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleClose();
      },
      child: AppModalCard(
        width: _isNu9 ? 416 : _desktopModalWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (!_isNu9 ||
                    (_stage != _DialogStage.intro &&
                        _stage != _DialogStage.deviceReview)) ...[
                  _buildHeaderIcon(context),
                  const SizedBox(width: AppSpacing.xs),
                ],
                Expanded(
                  child: Text(
                    title,
                    style: AppTypography.bodyLarge.copyWith(
                      color: colors.text.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            if (_isNu9)
              Flexible(child: _scrollBody(context))
            else
              _buildBody(context),
          ],
        ),
      ),
    );
  }
}

class _ConsolidationSummaryCard extends StatelessWidget {
  const _ConsolidationSummaryCard({
    required this.isMobile,
    required this.transactionsText,
    required this.networkFeeText,
    required this.destinationText,
  });

  final bool isMobile;
  final String transactionsText;
  final String networkFeeText;
  final String destinationText;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final rows = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _SummaryRow(
          isMobile: isMobile,
          label: l10n.sendConsolidateTransactionsLabel,
          value: transactionsText,
        ),
        const SizedBox(height: AppSpacing.xs),
        _SummaryRow(
          isMobile: isMobile,
          label: l10n.commonNetworkFee,
          value: networkFeeText,
        ),
        const SizedBox(height: AppSpacing.xs),
        _SummaryRow(
          isMobile: isMobile,
          label: l10n.sendConsolidateDestinationLabel,
          value: destinationText,
        ),
      ],
    );
    if (isMobile) return MobileSurfaceCard(child: rows);

    return Container(
      padding: const EdgeInsets.all(AppSpacing.s),
      decoration: BoxDecoration(
        color: colors.background.raised,
        borderRadius: BorderRadius.circular(AppRadii.medium),
        border: Border.all(color: colors.border.subtle),
      ),
      child: rows,
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.isMobile,
    required this.label,
    required this.value,
  });

  final bool isMobile;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = isMobile
        ? AppTypography.labelLarge
        : AppTypography.labelMedium;
    final labelText = Text(
      label,
      style: style.copyWith(color: colors.text.secondary),
    );
    final valueStyle = style.copyWith(
      color: colors.text.accent,
      fontWeight: FontWeight.w600,
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        if (isMobile) Flexible(child: labelText) else labelText,
        const SizedBox(width: AppSpacing.xs),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: isMobile ? withTabularFigures(valueStyle) : valueStyle,
          ),
        ),
      ],
    );
  }
}
