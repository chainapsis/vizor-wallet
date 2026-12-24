part of 'mobile_ironwood_migration_flow_screen.dart';

/// Where the funds are and where they go.
class MobilePoolMigrationIntroScreen extends ConsumerWidget {
  const MobilePoolMigrationIntroScreen({required this.crossing, super.key});

  final PoolCrossing crossing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = context.colors;
    final plan = ref.watch(poolMigrationOfferProvider(crossing))?.plan;
    void leave() => context.canPop() ? context.pop() : context.go('/home');
    return _MobileIronwoodMigrationBackScope(
      onFallback: leave,
      child: Scaffold(
        backgroundColor: colors.background.window,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Transform.translate(
                offset: const Offset(0, 20),
                child: MobileTopNav.back(
                  title: l10n.migrationMobileIntroTitle,
                  onBack: leave,
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(
                    kMobilePageMargin,
                    30,
                    kMobilePageMargin,
                    AppSpacing.md,
                  ),
                  child: plan == null
                      ? Text(
                          l10n.poolMigrationNothing(crossing.from),
                          textAlign: TextAlign.center,
                          style: AppTypography.bodyMedium.copyWith(
                            color: colors.text.primary,
                          ),
                        )
                      : _introduction(context, ref, plan),
                ),
              ),
              if (plan != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    kMobilePageMargin,
                    AppSpacing.xs,
                    kMobilePageMargin,
                    AppSpacing.s,
                  ),
                  child: AppButton(
                    key: const ValueKey('pool_migration_continue'),
                    expand: true,
                    height: 50,
                    onPressed: () {
                      unawaited(AppHaptics.action());
                      // Replaced, not covered: Back from a finished move
                      // must not find this page again.
                      context.go(crossing.reviewRoute);
                    },
                    child: Text(l10n.onboardingNext),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _introduction(
    BuildContext context,
    WidgetRef ref,
    PoolMigrationPlan plan,
  ) {
    final colors = context.colors;
    final amount = poolMigrationAmountText(ref, plan.inputZatoshi);
    final text = crossing.introduction(context.l10n, amount);
    return Column(
      children: [
        PoolMigrationScene(crossing: crossing, amount: amount),
        const SizedBox(height: 28),
        Text(
          text.title,
          textAlign: TextAlign.center,
          style: AppTypography.headlineLarge.copyWith(
            color: colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          text.tagline,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMediumStrong.copyWith(
            color: colors.text.accent,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          text.body,
          textAlign: TextAlign.center,
          style: AppTypography.bodyMedium.copyWith(
            color: colors.text.secondary,
            height: 24 / 16,
          ),
        ),
      ],
    );
  }
}

/// What the move costs and gives away, and the move itself.
class MobilePoolMigrationReviewScreen extends ConsumerStatefulWidget {
  const MobilePoolMigrationReviewScreen({
    required this.crossing,
    this.broadcast = runSendBroadcast,
    super.key,
  });

  final PoolCrossing crossing;
  final PoolMigrationBroadcast broadcast;

  @override
  ConsumerState<MobilePoolMigrationReviewScreen> createState() =>
      _MobilePoolMigrationReviewScreenState();
}

class _MobilePoolMigrationReviewScreenState
    extends ConsumerState<MobilePoolMigrationReviewScreen>
    with PoolMigrationRun {
  @override
  PoolCrossing get crossing => widget.crossing;

  @override
  PoolMigrationBroadcast get broadcast => widget.broadcast;

  @override
  Future<bool> confirmSaplingParamsDownload() async {
    if (!mounted) return false;
    final confirmed = await showAppMobileSheet<bool>(
      context: context,
      isDismissible: false,
      builder: (_) => const MobileSaplingParamsSheet(),
    );
    return confirmed ?? false;
  }

  @override
  Future<Object?> signOnDevice(
    HardwareSignerKind signer,
    SendReviewArgs args,
  ) => context.push<Object?>(switch (signer) {
    HardwareSignerKind.keystone => '/send/keystone-sign',
    HardwareSignerKind.ledger => '/send/ledger-sign',
  }, extra: args);

  @override
  void runEnded() => unawaited(
    phase == PoolMigrationPhase.sent
        ? AppHaptics.sendSuccess()
        : AppHaptics.sendFailure(),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final review = watchReview(l10n);
    void goHome() => context.go('/home');
    if (phase == PoolMigrationPhase.sent) {
      return _MobileIronwoodMigrationBackScope(
        onFallback: goHome,
        child: crossing.scene == null
            ? _MobileImmediateSubmittedPage(
                amount: review.amount,
                onDone: goHome,
              )
            : _MobilePoolMigrationArrivalPage(
                crossing: crossing,
                amount: review.amount,
                onDone: goHome,
              ),
      );
    }
    final leave = moving
        ? null
        : stuck
        ? goHome
        : () => context.go(
            crossing.hasPrivateWay
                ? crossing.optionsRoute
                : crossing.introRoute,
          );
    final privateWay = review.privateWay;
    return _MobileIronwoodMigrationBackScope(
      onFallback: leave,
      child: _MobileImmediateReviewLayout(
        amount: review.amount,
        fee: review.fee,
        completion: review.completion,
        tradeoffTitle: review.tradeoffTitle,
        tradeoff: review.tradeoff,
        tradeoffNote: switch (privateWay) {
          PoolMigrationPrivateWay.none => null,
          PoolMigrationPrivateWay.offered =>
            l10n.migrationMobileFastPrivacyConsiderPrivate,
          PoolMigrationPrivateWay.unsupported =>
            l10n.migrationMobileFastPrivacyLedger,
        },
        message: review.message,
        backLabel: stuck
            ? null
            : privateWay == PoolMigrationPrivateWay.offered
            ? l10n.migrationImmediateConsiderOther
            : l10n.commonBack,
        onBack: leave,
        confirmKey: const ValueKey('pool_migration_confirm'),
        confirmLabel: switch (review.action) {
          PoolMigrationAction.wait => l10n.commonCalculatingEllipsis,
          PoolMigrationAction.reload => l10n.migrationImmediateRetryCalculation,
          PoolMigrationAction.move =>
            moving
                ? '${l10n.commonSending}${review.step}'
                : crossing.hasPrivateWay
                ? l10n.commonContinueAnyway
                : l10n.migrationReviewStart,
          PoolMigrationAction.leave => l10n.commonReturnHome,
        },
        warns:
            crossing.hasPrivateWay && review.action == PoolMigrationAction.move,
        busy: moving,
        onConfirm: review.onAction,
      ),
    );
  }
}

/// The move is out.
class _MobilePoolMigrationArrivalPage extends StatelessWidget {
  const _MobilePoolMigrationArrivalPage({
    required this.crossing,
    required this.amount,
    required this.onDone,
  });

  final PoolCrossing crossing;
  final String amount;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    return Scaffold(
      backgroundColor: colors.background.window,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: PoolMigrationArrival(scene: crossing.scene!)),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                kMobilePageMargin,
                AppSpacing.md,
                kMobilePageMargin,
                kMobileFooterGap,
              ),
              child: Column(
                key: const ValueKey('pool_migration_submitted'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: AppIcon(
                      AppIcons.checkCircle,
                      size: 40,
                      color: colors.icon.success,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.s),
                  Text(
                    l10n.migrationMobileFastSubmittedTitle,
                    textAlign: TextAlign.center,
                    style: AppTypography.headlineLarge.copyWith(
                      color: colors.text.accent,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.s),
                  Text(
                    l10n.migrationMobileFastSubmittedBody(amount),
                    textAlign: TextAlign.center,
                    style: AppTypography.bodyMedium.copyWith(
                      color: colors.text.primary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xl),
                  AppButton(
                    key: const ValueKey('pool_migration_done'),
                    expand: true,
                    constrainContent: true,
                    height: 50,
                    onPressed: onDone,
                    child: Text(l10n.commonDone),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
