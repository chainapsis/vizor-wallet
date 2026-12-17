import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../rust/api/ledger.dart' show LedgerBonsaiPaymentStep;
import '../ledger_bonsai.dart';
import '../services/ledger_signing_progress.dart';
import 'ledger_signing_modal.dart';

/// The native payment stays on the same device procedure through signing.
/// Only the broadcasting event switches to submission.
class LedgerBonsaiSigningModal extends StatelessWidget {
  const LedgerBonsaiSigningModal({
    required this.accountUuid,
    required this.progress,
    this.onCancel,
    super.key,
  });
  final String accountUuid;
  final LedgerBonsaiPaymentProgress? progress;
  final VoidCallback? onCancel;
  @override
  Widget build(BuildContext context) {
    final payment = progress;
    return LedgerSigningModal(
      accountUuid: accountUuid,
      activeTransport: payment?.transport,
      phase: switch (payment?.step) {
        LedgerBonsaiPaymentStep.awaitingApproval =>
          LedgerSigningModalPhase.awaitingDevice,
        LedgerBonsaiPaymentStep.signing => LedgerSigningModalPhase.finishing,
        LedgerBonsaiPaymentStep.broadcasting =>
          LedgerSigningModalPhase.broadcasting,
        _ => LedgerSigningModalPhase.preparing,
      },
      signingStage: payment?.step == LedgerBonsaiPaymentStep.awaitingApproval
          ? LedgerSigningStage.reviewing
          : null,
      preparingMessage: payment?.isSyncing == true
          ? context.l10n.syncCatchingUp
          : null,
      signingProgress: payment != null && payment.isSigning
          ? LedgerBonsaiProgressPanel(progress: payment)
          : null,
      failure: null,
      onCancel: onCancel,
      onFailureAction: null,
    );
  }
}

class LedgerBonsaiProgressPanel extends StatefulWidget {
  const LedgerBonsaiProgressPanel({required this.progress, super.key});

  final LedgerBonsaiPaymentProgress progress;

  @override
  State<LedgerBonsaiProgressPanel> createState() =>
      _LedgerBonsaiProgressPanelState();
}

class _LedgerBonsaiProgressPanelState extends State<LedgerBonsaiProgressPanel> {
  // Counts the time left down between the Ledger's steps.
  late final Timer _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (widget.progress.isSigning) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final progress = widget.progress;
    final now = DateTime.now();
    final seconds = (progress.timeLeft(now).inMilliseconds / 1000).ceil();
    final colors = context.colors;
    final l10n = context.l10n;
    final fraction = progress.signedFraction(now).clamp(0.0, 0.98);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: AppSpacing.s),
        Text(
          l10n.sendStatusLedgerSigningDetail,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.full),
          child: SizedBox(
            height: 4,
            child: ColoredBox(
              color: colors.border.regular,
              child: Align(
                alignment: Alignment.centerLeft,
                child: TweenAnimationBuilder<double>(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(seconds: 1),
                  tween: Tween(end: fraction),
                  builder: (context, value, child) => FractionallySizedBox(
                    widthFactor: value,
                    heightFactor: 1,
                    child: child,
                  ),
                  child: ColoredBox(color: colors.text.accent),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Text(
          seconds < 10
              ? l10n.sendStatusLedgerAlmostDone
              : l10n.sendStatusLedgerTimeLeft('$seconds'),
          style: AppTypography.bodySmall.copyWith(
            color: colors.text.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
