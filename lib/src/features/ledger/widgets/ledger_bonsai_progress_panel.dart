import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../rust/api/ledger.dart' as rust_ledger;
import '../../keystone/widgets/keystone_transaction_progress_panel.dart';
import '../ledger_bonsai.dart';

/// The send status panel of a Quantum-Safe payment a Ledger signs: the review
/// prompt, then the coin being signed with the time left, then the broadcast.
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
            ? _signing(context, progress, textStyle)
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
                    context.l10n.sendStatusLedgerReviewAndHold,
                    textAlign: TextAlign.center,
                    style: textStyle,
                  ),
                ],
              ),
      ),
    );
  }

  Widget _signing(
    BuildContext context,
    LedgerBonsaiPaymentProgress progress,
    TextStyle textStyle,
  ) {
    final colors = context.colors;
    final now = DateTime.now();
    final seconds = (progress.timeLeft(now).inMilliseconds / 1000).ceil();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          context.l10n.sendStatusLedgerSigningCoin(
            '${progress.coin}',
            '${progress.coins}',
          ),
          textAlign: TextAlign.center,
          style: textStyle,
        ),
        const SizedBox(height: AppSpacing.sm),
        Container(
          height: 4,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: colors.text.inverse.withValues(alpha: 0.2),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: progress.signedFraction(now),
            heightFactor: 1,
            child: DecoratedBox(
              decoration: BoxDecoration(color: colors.text.inverse),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.s),
        Text(
          // A coin that runs over its estimate says 1 s, not 0 s.
          context.l10n.sendStatusLedgerTimeLeft('${seconds < 1 ? 1 : seconds}'),
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.inverse.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }
}
