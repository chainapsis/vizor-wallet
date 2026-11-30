import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/mobile/mobile_list_row.dart';
import '../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../core/widgets/review_wrap_card.dart';
import '../models/swap_activity_status_mapper.dart';
import '../models/swap_models.dart';

/// The unused ZEC of a completed swap or payment, under its record's details.
/// It appears once the wallet holds the refund: at once when the record opens
/// with it, eased in when it arrives while the record is open.
class SwapUnusedZecSlot extends StatefulWidget {
  const SwapUnusedZecSlot({
    required this.unusedZec,
    required this.onOpenReceipt,
    super.key,
  });

  final SwapUnusedZecPresentation? unusedZec;

  /// Opens the receipt of the wallet transaction that returned the ZEC.
  final ValueChanged<String> onOpenReceipt;

  /// The app's entrance timing (see `PrivateCheckNoticeSlot`).
  static const enterDuration = Duration(milliseconds: 240);
  static const enterCurve = Cubic(0.23, 1, 0.32, 1);

  @override
  State<SwapUnusedZecSlot> createState() => _SwapUnusedZecSlotState();
}

class _SwapUnusedZecSlotState extends State<SwapUnusedZecSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: SwapUnusedZecSlot.enterDuration,
    value: widget.unusedZec == null ? 0 : 1,
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _enter,
    curve: SwapUnusedZecSlot.enterCurve,
  );

  @override
  void didUpdateWidget(covariant SwapUnusedZecSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.unusedZec == null) {
      _enter.value = 0;
    } else if (oldWidget.unusedZec == null) {
      _enter.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _enter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final unusedZec = widget.unusedZec;
    if (unusedZec == null) return const SizedBox.shrink();
    Widget content = Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: SwapUnusedZecCard(
        amountText: unusedZec.amountText,
        onPressed: () => widget.onOpenReceipt(unusedZec.walletTxidHex),
      ),
    );
    content = FadeTransition(opacity: _curve, child: content);
    // Under Reduce Motion the card only fades in.
    if (MediaQuery.disableAnimationsOf(context)) return content;
    return SizeTransition(
      sizeFactor: _curve,
      alignment: Alignment.topCenter,
      child: content,
    );
  }
}

/// One line, "Unused ZEC" and its amount, that opens the receipt.
class SwapUnusedZecCard extends StatelessWidget {
  const SwapUnusedZecCard({
    required this.amountText,
    required this.onPressed,
    super.key,
  });

  final String amountText;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.swapActivityUnusedAsset(SwapAsset.zec.symbol);
    return AppTappable(
      key: const ValueKey('swap_unused_zec_card'),
      onTap: onPressed,
      semanticsLabel: '$label, $amountText',
      // The label above already reads the row.
      child: ExcludeSemantics(child: _card(context, label)),
    );
  }

  Widget _card(BuildContext context, String label) {
    final colors = context.colors;
    final labelStyle = AppTypography.bodyMedium.copyWith(
      fontWeight: FontWeight.w500,
    );
    return kAppFormFactor == AppFormFactor.mobile
        ? MobileSurfaceCard(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: MobileListRow(
              label: label,
              textStyle: labelStyle,
              value: amountText,
              valueColor: colors.text.accent,
              showChevron: true,
            ),
          )
        : ReviewWrapCard(
            mainAxisSize: MainAxisSize.min,
            padding: kReviewWrapCardPadding.copyWith(
              top: AppSpacing.sm,
              bottom: AppSpacing.sm,
            ),
            children: [
              Row(
                children: [
                  Text(
                    label,
                    style: labelStyle.copyWith(color: colors.text.accent),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      amountText,
                      textAlign: TextAlign.right,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium.copyWith(
                        color: colors.text.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  AppIcon(
                    AppIcons.chevronForward,
                    size: AppIconSize.medium,
                    color: colors.icon.muted,
                  ),
                ],
              ),
            ],
          );
  }
}
