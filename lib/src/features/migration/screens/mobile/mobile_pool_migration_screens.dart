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
                          l10n.poolMigrationNothing(
                            watchPoolCrossingFunds(ref, crossing).from(l10n),
                          ),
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
                      unawaited(context.push(crossing.reviewRoute));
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
    final text = watchPoolCrossingIntroduction(
      ref,
      context.l10n,
      crossing,
      amount,
    );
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
    HardwareSignerKind.vault || HardwareSignerKind.unavailable =>
      throw StateError('No signing page for this account'),
  }, extra: args);

  @override
  void runEnded() {
    // The sent page plays its own, with its effect.
    if (phase != PoolMigrationPhase.sent) unawaited(AppHaptics.sendFailure());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final review = watchReview(l10n);
    void close() => closePoolMigration(context);
    final sent = phase == PoolMigrationPhase.sent;
    final leave = moving
        ? null
        : sent
        ? close
        : stuck
        ? () => context.go('/home')
        : review.immediateOnly
        ? () => OrchardSettingsEntry.back(context)
        : () => _backToStep(
            context,
            crossing.hasPrivateWay
                ? crossing.optionsRoute
                : crossing.introRoute,
          );
    return _MobileIronwoodMigrationBackScope(
      onFallback: leave,
      pops: !sent && !stuck,
      child: MobilePageSwitcher(
        child: sent
            ? _MobilePoolMigrationSentPage(
                key: const ValueKey('pool_migration_submitted'),
                crossing: crossing,
                amount: review.amount,
                onDone: close,
              )
            : _reviewPage(l10n, review, leave),
      ),
    );
  }

  Widget _reviewPage(
    AppLocalizations l10n,
    PoolMigrationReview review,
    VoidCallback? leave,
  ) {
    final privateWay = review.privateWay;
    return _MobileImmediateReviewLayout(
      amount: review.amount,
      fee: review.fee,
      completion: review.completion,
      signingTime: review.signingTime,
      tradeoffTitle: review.tradeoffTitle,
      tradeoff: review.tradeoff,
      tradeoffNote: switch (privateWay) {
        PoolMigrationPrivateWay.none =>
          review.immediateOnly ? l10n.migrationImmediateOptional : null,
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
    );
  }
}

/// The spinner of the review's button, turning into Send's success effect once
/// the page has arrived.
class _MigrationSentBadge extends StatefulWidget {
  const _MigrationSentBadge();

  @override
  State<_MigrationSentBadge> createState() => _MigrationSentBadgeState();
}

class _MigrationSentBadgeState extends State<_MigrationSentBadge> {
  Timer? _arrival;
  var _arrived = false;

  @override
  void initState() {
    super.initState();
    _arrival = Timer(MobilePageSwitcher.duration, () {
      unawaited(AppHaptics.sendSuccess());
      setState(() => _arrived = true);
    });
  }

  @override
  void dispose() {
    _arrival?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MobileTransactionProgressBadge(
    phase: _arrived || MediaQuery.disableAnimationsOf(context)
        ? MobileTransactionProgressPhase.succeeded
        : MobileTransactionProgressPhase.inProgress,
  );
}

/// The move is out. A crossing with a scene ends in its picture, another on
/// the page a payment ends on.
class _MobilePoolMigrationSentPage extends ConsumerWidget {
  const _MobilePoolMigrationSentPage({
    required this.crossing,
    required this.amount,
    required this.onDone,
    super.key,
  });

  final PoolCrossing crossing;
  final String amount;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final colors = context.colors;
    final scene = crossing.scene;
    if (scene == null) {
      return MobileTransactionProgressScreen(
        phase: MobileTransactionProgressPhase.succeeded,
        successBadge: const _MigrationSentBadge(),
        title: l10n.migrationMobileFastSubmittedTitle,
        body: l10n.migrationMobileFastSubmittedBody(amount),
        // The page's back scope decides.
        canPop: true,
        primaryActionKey: const ValueKey('pool_migration_done'),
        primaryActionLabel: l10n.commonDone,
        onPrimaryAction: onDone,
      );
    }
    return Scaffold(
      backgroundColor: colors.background.window,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: PoolMigrationArrival(scene: scene)),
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
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: _MigrationSentBadge()),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    l10n.migrationMobileFastSubmittedTitle,
                    textAlign: TextAlign.center,
                    style: AppTypography.headlineLarge.copyWith(
                      color: colors.text.accent,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.s),
                  Text(
                    watchPoolCrossingFunds(
                      ref,
                      crossing,
                    ).submitted(l10n, amount),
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
