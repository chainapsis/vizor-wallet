part of '../ironwood_migration_flow_screen.dart';

/// Where the funds are and where they go.
class PoolMigrationIntroScreen extends ConsumerWidget {
  const PoolMigrationIntroScreen({required this.crossing, super.key});

  final PoolCrossing crossing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = context.colors;
    final plan = ref.watch(poolMigrationOfferProvider(crossing))?.plan;
    final amount = plan == null
        ? ''
        : poolMigrationAmountText(ref, plan.inputZatoshi);
    final text = crossing.introduction(
      l10n,
      amount,
      vault: watchEndsInVault(ref, crossing),
    );
    return _IronwoodMigrationFrame(
      toolbar: AppPaneToolbar(
        leading: AppBackLink(
          label: l10n.navHome,
          onTap: () => context.go('/home'),
        ),
      ),
      disableSidebarActions: false,
      child: SizedBox(
        width: 420,
        height: 656,
        child: plan == null
            ? Center(
                child: Text(
                  l10n.poolMigrationNothing(crossing.from(l10n)),
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.primary,
                  ),
                ),
              )
            : Stack(
                children: [
                  Positioned(
                    left: 0,
                    top: 26,
                    width: 420,
                    child: PoolMigrationScene(
                      crossing: crossing,
                      amount: amount,
                      aspectRatio: 2.1,
                    ),
                  ),
                  Positioned(
                    left: 34,
                    top: 332,
                    width: 352,
                    child: Column(
                      children: [
                        Text(
                          text.title,
                          textAlign: TextAlign.center,
                          style: AppTypography.headlineLarge.copyWith(
                            color: colors.text.accent,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          text.tagline,
                          textAlign: TextAlign.center,
                          style: AppTypography.bodyMediumStrong.copyWith(
                            color: colors.text.accent,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          text.body,
                          textAlign: TextAlign.center,
                          style: AppTypography.bodyMedium.copyWith(
                            color: colors.text.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Positioned(
                    left: 95,
                    top: 596,
                    width: 230,
                    child: AppButton(
                      key: const ValueKey('pool_migration_continue'),
                      onPressed: () => context.go(crossing.reviewRoute),
                      height: 44,
                      minWidth: 230,
                      expand: true,
                      constrainContent: true,
                      trailing: const AppIcon(
                        AppIcons.chevronForward,
                        size: 20,
                      ),
                      child: Text(l10n.onboardingNext),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// What the move costs and gives away, and the move itself.
class PoolMigrationReviewScreen extends ConsumerStatefulWidget {
  const PoolMigrationReviewScreen({
    required this.crossing,
    this.broadcast = broadcastPoolMigration,
    super.key,
  });

  final PoolCrossing crossing;
  final PoolMigrationBroadcast broadcast;

  @override
  ConsumerState<PoolMigrationReviewScreen> createState() =>
      _PoolMigrationReviewScreenState();
}

class _PoolMigrationReviewScreenState
    extends ConsumerState<PoolMigrationReviewScreen>
    with PoolMigrationRun {
  Completer<bool>? _paramsPrompt;

  @override
  PoolCrossing get crossing => widget.crossing;

  @override
  PoolMigrationBroadcast get broadcast => widget.broadcast;

  @override
  Future<bool> confirmSaplingParamsDownload() {
    if (!mounted) return Future.value(false);
    final prompt = Completer<bool>();
    setState(() => _paramsPrompt = prompt);
    return prompt.future;
  }

  void _answerParamsPrompt(bool download) {
    final prompt = _paramsPrompt;
    setState(() => _paramsPrompt = null);
    prompt?.complete(download);
  }

  @override
  void runEnded() {
    if (phase == PoolMigrationPhase.sent) context.go('/home');
  }

  @override
  void dispose() {
    _paramsPrompt?.complete(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final review = watchReview(l10n);
    void leave() => context.go(stuck ? '/home' : crossing.introRoute);
    return _IronwoodMigrationFrame(
      toolbar: AppPaneToolbar(
        leading: AppBackLink(
          label: stuck ? l10n.navHome : l10n.migrationBackAbout,
          onTap: leave,
        ),
      ),
      disableSidebarActions: false,
      overlay: _paramsPrompt == null
          ? null
          : Positioned.fill(
              child: SaplingParamsPrompt(
                onDownload: () => _answerParamsPrompt(true),
                onCancel: () => _answerParamsPrompt(false),
              ),
            ),
      child: _ImmediateReviewLayout(
        amount: review.amount,
        fee: review.fee,
        completion: review.completion,
        tradeoff: review.tradeoff,
        message: review.message,
        backLabel: stuck ? null : l10n.commonBack,
        onBack: moving ? null : leave,
        confirmKey: const ValueKey('pool_migration_confirm'),
        confirmLabel: switch (review.action) {
          PoolMigrationAction.wait => l10n.commonCalculatingEllipsis,
          PoolMigrationAction.reload => l10n.migrationImmediateRetryCalculation,
          PoolMigrationAction.move =>
            moving
                ? '${l10n.migrationImmediateAuthorising}${review.step}'
                : l10n.migrationReviewStart,
          PoolMigrationAction.leave => l10n.commonReturnHome,
        },
        warns: false,
        busy: moving,
        onConfirm: review.onAction,
      ),
    );
  }
}
