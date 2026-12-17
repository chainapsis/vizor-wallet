part of 'screen.dart';

class _Progress extends StatelessWidget {
  const _Progress(this.screen);
  final Nu9Screen screen;

  @override
  Widget build(BuildContext context) {
    final stage = screen.stage;
    final d = screen.data;
    final l = context.l10n;
    if (stage == Stage.lookingUp || stage == Stage.verified) {
      final verified = stage == Stage.verified;
      return SendReviewContentColumn(
        title: l.homeSend,
        titleStyle: AppTypography.headlineLarge,
        children: [
          ReviewWrapCard(
            mainAxisSize: MainAxisSize.min,
            children: [
              ReviewListRow(
                label: l.commonTo,
                value: _addressPreview(d['recipient'] as String),
              ),
              if (verified)
                const SizedBox(height: AppSpacing.md, child: _Verified())
              else
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const _Spinner(),
                    const SizedBox(width: AppSpacing.s),
                    _Hint(context.demo(DemoLabel.lookingUp)),
                  ],
                ),
            ],
          ),
          // Keep the address still while its verification status changes.
          if (verified)
            _Action(screen, l.sendPaymentRequestReviewPayment)
          else
            const SizedBox(height: AppButtonSizing.largeHeight),
        ],
      );
    }
    if (stage == Stage.wipe || stage == Stage.offline || stage == Stage.burst) {
      return SendReviewContentColumn(
        title: context.demo(DemoLabel.welcome),
        titleStyle: AppTypography.headlineLarge,
        children: [
          const _Symbol(AppIcons.importWallet),
          _Hint(context.demo(DemoLabel.importHint)),
          AppButton(
            key: stage == Stage.burst ? screen.actionKey : null,
            expand: true,
            onPressed: stage == Stage.burst ? screen.onNext : null,
            child: Text(context.demo(DemoLabel.restoreAction)),
          ),
        ],
      );
    }
    if (stage == Stage.restoring || stage == Stage.sweep) {
      final restoring = stage == Stage.restoring;
      return SendReviewContentColumn(
        title: restoring
            ? context.demo(DemoLabel.restoring)
            : l.activityGiftStatusRedeeming,
        titleStyle: AppTypography.headlineLarge,
        children: [
          const Center(child: _Spinner()),
          if (restoring) _Hint(context.demo(DemoLabel.checking)),
        ],
      );
    }

    final confirmations = d['confirmations'] as int?;
    final listed = d['selfCheck'] == 1;
    return SendReviewContentColumn(
      title: context.demo(DemoLabel.registering),
      titleStyle: AppTypography.headlineLarge,
      children: [
        ReviewWrapCard(
          mainAxisSize: MainAxisSize.min,
          children: [
            _Milestone(context.demo(DemoLabel.accepted), complete: true),
            _Milestone(
              context.demo(DemoLabel.registrationSent),
              complete: confirmations != null,
            ),
            _Milestone(
              context.demo(DemoLabel.listed),
              complete: listed,
              waiting: confirmations == null,
            ),
            if (confirmations != null) ...[
              const ReviewWrapDivider(),
              _Milestone(
                l.migrationPreparationConfirmations('$confirmations', '10'),
                complete: false,
                waiting: !listed,
              ),
            ],
          ],
        ),
        _Hint(context.demo(DemoLabel.keepUsing)),
      ],
    );
  }
}

class _Milestone extends StatelessWidget {
  const _Milestone(this.label, {required this.complete, this.waiting = false});
  final String label;
  final bool complete;
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        if (complete)
          AppIcon(AppIcons.checkCircle, size: 20, color: c.text.positiveStrong)
        else if (waiting)
          Container(
            height: 20,
            width: 20,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: c.border.regular),
            ),
          )
        else
          const _Spinner(),
        const SizedBox(width: AppSpacing.s),
        Expanded(
          child: Text(
            label,
            style: AppTypography.bodyLarge.copyWith(
              color: complete ? c.text.accent : c.text.primary,
            ),
          ),
        ),
      ],
    );
  }
}
