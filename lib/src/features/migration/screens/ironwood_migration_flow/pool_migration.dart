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
    final funds = watchPoolCrossingFunds(ref, crossing);
    final text = plan == null
        ? null
        : watchPoolCrossingIntroduction(ref, l10n, plan);
    return _IronwoodMigrationFrame(
      toolbar: const AppPaneToolbar(leading: AppRouteBackLink()),
      disableSidebarActions: false,
      child: SizedBox(
        width: 420,
        height: 656,
        child: text == null
            ? Center(
                child: Text(
                  l10n.poolMigrationNothing(funds.from(l10n)),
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
                      onPressed: () => context.push(crossing.reviewRoute),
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
    this.broadcast = runSendBroadcast,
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
  ({SendReviewArgs args, Completer<Object?> signed})? _signing;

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
  Future<Object?> signOnDevice(HardwareSignerKind signer, SendReviewArgs args) {
    final signed = Completer<Object?>();
    setState(() => _signing = (args: args, signed: signed));
    return signed.future;
  }

  void _endSigning(Object? payload) {
    final signed = _signing?.signed;
    setState(() => _signing = null);
    signed?.complete(payload);
  }

  @override
  void runEnded() {
    if (phase == PoolMigrationPhase.sent) closePoolMigration(context);
  }

  @override
  void dispose() {
    _signing?.signed.complete(null);
    _paramsPrompt?.complete(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final review = watchReview(l10n);
    final privateWay = review.privateWay;
    void leave() {
      if (review.immediateOnly && !stuck) {
        OrchardSettingsEntry.back(context);
        return;
      }
      if (!stuck && context.canPop()) {
        context.pop();
        return;
      }
      context.go(
        stuck
            ? '/home'
            : crossing.hasPrivateWay
            ? crossing.optionsRoute
            : crossing.introRoute,
      );
    }

    final page = _IronwoodMigrationFrame(
      toolbar: AppPaneToolbar(
        leading: AppBackLink(
          label: stuck
              ? l10n.navHome
              : review.immediateOnly
              ? l10n.navSettings
              : crossing.hasPrivateWay
              ? l10n.migrationBackOptions
              : l10n.migrationBackAbout,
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
        signingTime: review.signingTime,
        tradeoffTitle: review.tradeoffTitle,
        tradeoff: review.tradeoff,
        tradeoffNote: switch (privateWay) {
          PoolMigrationPrivateWay.none =>
            review.immediateOnly ? '\n${l10n.migrationImmediateOptional}' : '',
          PoolMigrationPrivateWay.offered =>
            l10n.migrationImmediateTradeoffPrivate,
          PoolMigrationPrivateWay.unsupported =>
            l10n.migrationImmediateTradeoffLedger,
        },
        message: review.message,
        backLabel: stuck
            ? null
            : privateWay == PoolMigrationPrivateWay.offered
            ? l10n.migrationImmediateConsiderOther
            : l10n.commonBack,
        onBack: moving ? null : leave,
        confirmKey: const ValueKey('pool_migration_confirm'),
        confirmLabel: switch (review.action) {
          PoolMigrationAction.wait => l10n.commonCalculatingEllipsis,
          PoolMigrationAction.reload => l10n.migrationImmediateRetryCalculation,
          PoolMigrationAction.move =>
            moving
                ? '${l10n.migrationImmediateAuthorising}${review.step}'
                : crossing.hasPrivateWay
                ? l10n.migrationImmediateAuthoriseAnyway
                : l10n.migrationReviewStart,
          PoolMigrationAction.leave => l10n.commonReturnHome,
        },
        warns:
            crossing.hasPrivateWay && review.action == PoolMigrationAction.move,
        busy: moving,
        onConfirm: review.onAction,
      ),
    );
    final signing = _signing;
    return signing == null
        ? page
        : SendReviewScreen.signer(
            // Another transaction is another request to the device.
            key: ValueKey(signing.args.sendFlowId),
            args: signing.args,
            hostReview: page,
            onCancelled: () => _endSigning(null),
            onSigned: _endSigning,
          );
  }
}
