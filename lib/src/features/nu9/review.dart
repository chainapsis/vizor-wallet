part of 'screen.dart';

class _Review extends StatelessWidget {
  const _Review(this.screen);
  final Nu9Screen screen;

  @override
  Widget build(BuildContext context) {
    final stage = screen.stage;
    final d = screen.data;
    final l = context.l10n;
    final fee = d['fee'] as int;
    final feeRow = ReviewListRow(label: l.commonNetworkFee, value: _draft(fee));
    if (stage == Stage.registerReview) {
      return SendReviewContentColumn(
        title: context.demo(DemoLabel.registerThis),
        titleStyle: AppTypography.headlineLarge,
        children: [
          const _Symbol(AppIcons.qr),
          ReviewWrapCard(mainAxisSize: MainAxisSize.min, children: [feeRow]),
          _Hint(context.demo(DemoLabel.shielded)),
          _Action(screen, context.demo(DemoLabel.registerAddress)),
        ],
      );
    }
    final create = stage == Stage.giftDraft;
    final redeem = stage == Stage.open;
    final mixed = stage == Stage.quote;
    final amount = mixed
        ? (d['pq'] as int) + (d['legacy'] as int)
        : d['amount'] as int;
    final total = redeem ? amount - fee : amount + fee;
    final title = create
        ? context.demo(DemoLabel.giftCreate)
        : redeem
        ? context.demo(DemoLabel.giftReceived)
        : l.sendPaymentRequestReviewPayment;
    return SendReviewContentColumn(
      title: title,
      titleStyle: AppTypography.headlineLarge,
      children: [
        if (create || redeem) const _Symbol(AppIcons.giftCardOutline),
        if (!mixed) _Amount(_draft(amount)),
        ReviewWrapCard(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (mixed)
              _Recipients(d, hidden: false)
            else if (!create && !redeem) ...[
              ReviewListRow(
                label: l.commonTo,
                value: stage.isRecurringReview
                    ? context.demo(DemoLabel.bob)
                    : _addressPreview(d['recipient'] as String),
              ),
              if (!stage.isRecurringReview) const _Verified(),
            ],
            if (mixed)
              _FeeBreakdown(screen)
            else if (create)
              ReviewListRow(label: l.activityReceiptCardFee, value: _draft(fee))
            else
              feeRow,
            const ReviewWrapDivider(),
            ReviewListRow(
              label: redeem ? context.demo(DemoLabel.giftNet) : l.commonTotal,
              labelColor: context.colors.text.accent,
              value: _draft(total),
            ),
          ],
        ),
        if (stage.isRecurringReview) _Hint(context.demo(DemoLabel.paidBefore)),
        if (stage == Stage.lookup) _Hint(context.demo(DemoLabel.privateLookup)),
        if (mixed) _Hint(context.demo(DemoLabel.feeHint)),
        _Action(
          screen,
          create
              ? title
              : redeem
              ? l.homeReceiveRedeemGiftCard
              : l.homeSend,
        ),
      ],
    );
  }
}

class _Verified extends StatelessWidget {
  const _Verified();
  @override
  Widget build(BuildContext context) {
    final tone = context.colors.text.positiveStrong;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AppIcon(AppIcons.checkCircle, size: 18, color: tone),
        const SizedBox(width: AppSpacing.xs),
        Text(
          context.demo(DemoLabel.verified),
          style: AppTypography.bodyMediumStrong.copyWith(color: tone),
        ),
      ],
    );
  }
}

class _Recipients extends StatelessWidget {
  const _Recipients(this.data, {required this.hidden});
  final Evidence data;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    Widget recipient(int index, String addressType, int amount) => Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.demo(DemoLabel.recipient, index),
                style: AppTypography.bodyLarge.copyWith(
                  color: colors.text.accent,
                ),
              ),
              Text(
                addressType,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.primary,
                ),
              ),
            ],
          ),
        ),
        Text(
          _amount(amount, hidden),
          style: AppTypography.bodyLarge.copyWith(color: colors.text.accent),
        ),
      ],
    );
    return Column(
      children: [
        recipient(1, context.demo(DemoLabel.ironwood), data['pq'] as int),
        const SizedBox(height: AppSpacing.md),
        recipient(2, context.demo(DemoLabel.older), data['legacy'] as int),
      ],
    );
  }
}

class _FeeBreakdown extends StatefulWidget {
  const _FeeBreakdown(this.screen);
  final Nu9Screen screen;

  @override
  State<_FeeBreakdown> createState() => _FeeBreakdownState();
}

class _FeeBreakdownState extends State<_FeeBreakdown> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final quote = widget.screen.data;
    final label = context.demo(DemoLabel.breakdown);
    final feePerOutput = _draft(mixedFeePerOutput(quote));
    return Column(
      children: [
        ReviewListRow(
          key: widget.screen.feeKey,
          label: context.l10n.commonNetworkFee,
          value: _draft(quote['fee'] as int),
          trailingIconName: AppIcons.help,
          trailingIconTooltip: label,
          onPressed: () {
            setState(() => _open = !_open);
            if (_open) widget.screen.onFeeOpened?.call();
          },
        ),
        if (_open) ...[
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: ReviewWrapDivider(),
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              label,
              style: AppTypography.bodyMediumStrong.copyWith(
                color: context.colors.text.accent,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          for (final item in [
            context.demo(DemoLabel.recipient, 1),
            context.demo(DemoLabel.recipient, 2),
            context.demo(DemoLabel.shieldedChange),
          ])
            ReviewListRow(label: item, value: feePerOutput),
        ],
      ],
    );
  }
}
