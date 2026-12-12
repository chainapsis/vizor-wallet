import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/liquid_metal.dart';
import '../../../core/widgets/svg_shape_image.dart';
import '../../../rust/api/ledger.dart' as rust_ledger;
import '../../keystone/widgets/keystone_transaction_progress_panel.dart';
import '../ledger_bonsai.dart';

/// The send status panel of a Quantum-Safe payment a Ledger signs: the review
/// prompt, then the estimated signing time left, then the broadcast.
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
    if (progress.step == rust_ledger.LedgerBonsaiPaymentStep.broadcasting) {
      return const KeystoneTransactionProgressPanel();
    }
    final colors = context.colors;
    final textStyle = AppTypography.bodyMediumStrong.copyWith(
      color: colors.text.inverse,
    );
    return KeystoneTransactionProgressPanel(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        child: progress.isSigning
            ? _signing(context, progress)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(
                    AppIcons.ledger,
                    size: 32,
                    color: colors.icon.inverse,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    progress.isSyncing
                        ? context.l10n.syncCatchingUp
                        : context.l10n.sendStatusLedgerReviewAndHold,
                    textAlign: TextAlign.center,
                    style: textStyle,
                  ),
                ],
              ),
      ),
    );
  }

  Widget _signing(BuildContext context, LedgerBonsaiPaymentProgress progress) {
    final colors = context.colors;
    final now = DateTime.now();
    final seconds = (progress.timeLeft(now).inMilliseconds / 1000).ceil();
    final muted = colors.text.inverse.withValues(alpha: 0.7);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final l10n = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: SizedBox.square(
            dimension: 56,
            child: LiquidMetal(
              image: const SvgShapeImage(
                'assets/icons/${AppIcons.shieldKeyhole}.svg',
              ),
              colorBack: const Color(0x00000000),
              softness: 1,
              scale: 1,
              speed: reduceMotion ? 0 : 1,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Text(
          l10n.sendStatusLedgerSigning,
          style: AppTypography.bodyLarge.copyWith(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: colors.text.inverse,
          ),
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          l10n.sendStatusLedgerSigningDetail,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: muted,
            fontWeight: FontWeight.w400,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          height: 4,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: colors.text.inverse.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          alignment: Alignment.centerLeft,
          child: TweenAnimationBuilder<double>(
            duration: reduceMotion ? Duration.zero : const Duration(seconds: 1),
            tween: Tween(end: progress.signedFraction(now).clamp(0.0, 0.98)),
            builder: (context, fraction, child) => FractionallySizedBox(
              widthFactor: fraction,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(color: colors.text.inverse),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Text(
          seconds < 10
              ? l10n.sendStatusLedgerAlmostDone
              : l10n.sendStatusLedgerTimeLeft('$seconds'),
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(color: colors.text.inverse),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          l10n.sendStatusLedgerKeepConnected,
          textAlign: TextAlign.center,
          style: AppTypography.bodySmall.copyWith(color: muted),
        ),
      ],
    );
  }
}
