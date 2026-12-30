part of 'mobile_ironwood_migration_flow_screen.dart';

/// States Widgetbook can show without notification permissions, native
/// background work, wallet sync, or Rust migration state.
enum MobileIronwoodMigrationPreviewSurface {
  notificationsPrompt,
  notificationsConfirmation,
  migrationStartLoading,
  migrationStartKeystoneReady,
  preparationActive,
  preparationPaused,
  preparationPausedKeystone,
  preparationSyncing,
  syncing,
  preparationCompleteModal,
  migrationWaitingNotificationsOn,
  migrationWaitingNotificationsOff,
  migrationNeedsInput,
  migrationKeystoneSignAll,
  migrationBroadcasting,
  migrationComplete,
  homeAttention,
  homeAttentionModal,
  keystoneScanHelp,
  migrationUpgradeStopped,
  homeAttentionUpgradeStopped,
  homeAttentionUpgradeStoppedModal,
}

class MobileIronwoodMigrationPreview extends StatelessWidget {
  const MobileIronwoodMigrationPreview({required this.surface, super.key});

  final MobileIronwoodMigrationPreviewSurface surface;

  @override
  Widget build(BuildContext context) {
    return switch (surface) {
      MobileIronwoodMigrationPreviewSurface.notificationsPrompt =>
        const _MigrationNotificationPrompt(),
      MobileIronwoodMigrationPreviewSurface.notificationsConfirmation =>
        const _MigrationNotificationPrompt(showConfirmation: true),
      MobileIronwoodMigrationPreviewSurface.migrationStartLoading =>
        const _MobileMigrationStartPreview(),
      MobileIronwoodMigrationPreviewSurface.migrationStartKeystoneReady =>
        const _MobileMigrationStartPreview(ready: true),
      MobileIronwoodMigrationPreviewSurface.preparationActive =>
        const _MigrationPreparationView(
          state: _MigrationPreparationState.active,
        ),
      MobileIronwoodMigrationPreviewSurface.preparationPaused =>
        _MigrationPreparationView(
          state: _MigrationPreparationState.paused,
          onContinue: _noopMigrationAction,
        ),
      MobileIronwoodMigrationPreviewSurface.preparationPausedKeystone =>
        _MigrationPreparationView(
          state: _MigrationPreparationState.paused,
          isKeystone: true,
          pausedMessage: context.l10n.migrationMobilePrepKeystoneSignature,
          onContinue: _noopMigrationAction,
        ),
      MobileIronwoodMigrationPreviewSurface.preparationSyncing =>
        const _MigrationPreparationView(
          state: _MigrationPreparationState.syncing,
        ),
      MobileIronwoodMigrationPreviewSurface.syncing =>
        const _MigrationProgressView(state: _MigrationProgressState.syncing),
      MobileIronwoodMigrationPreviewSurface.preparationCompleteModal =>
        const _MigrationProgressView(
          state: _MigrationProgressState.waitingNotificationsOn,
          showPreparationCompleteModal: true,
        ),
      MobileIronwoodMigrationPreviewSurface.migrationWaitingNotificationsOn =>
        const _MigrationProgressView(
          state: _MigrationProgressState.waitingNotificationsOn,
        ),
      MobileIronwoodMigrationPreviewSurface.migrationWaitingNotificationsOff =>
        const _MigrationProgressView(
          state: _MigrationProgressState.waitingNotificationsOff,
        ),
      MobileIronwoodMigrationPreviewSurface.migrationNeedsInput =>
        _MigrationProgressView(
          state: _MigrationProgressState.needsInput,
          currentSigningPartIndices: {
            for (var index = 0; index < _migrationPartsPerBatch; index++) index,
          },
          migratedAmountText: '777.888 ZEC', // l10n-ignore: preview fixture
          totalAmountText: '999.999 ZEC', // l10n-ignore: preview fixture
        ),
      MobileIronwoodMigrationPreviewSurface.migrationKeystoneSignAll =>
        _MigrationProgressView(
          state: _MigrationProgressState.needsInput,
          totalParts: 50,
          currentSigningPartIndices: {
            for (var index = 0; index < 50; index++) index,
          },
          migratedAmountText: '0 ZEC', // l10n-ignore: preview fixture
          totalAmountText: '50 ZEC', // l10n-ignore: preview fixture
          actionLabel: context.l10n.migrationMobileActionSign,
          actionBatchLabel: context.l10n.migrationMobileActionAllTransactions,
          actionBatchValue: '50 ZEC (100%)', // l10n-ignore: preview fixture
        ),
      MobileIronwoodMigrationPreviewSurface.migrationBroadcasting =>
        _MigrationProgressView(
          state: _MigrationProgressState.broadcasting,
          totalParts: 8,
          segmentValuesZatoshi: [
            for (final value in const [1, 3, 2, 5, 1, 4, 2, 6])
              BigInt.from(value),
          ],
        ),
      MobileIronwoodMigrationPreviewSurface.migrationComplete =>
        const _MigrationCompleteView(
          amountText: '142.992 ZEC', // l10n-ignore: amount format
        ), // l10n-ignore: preview fixture
      MobileIronwoodMigrationPreviewSurface.homeAttention =>
        const _MigrationHomeAttentionPreview(),
      MobileIronwoodMigrationPreviewSurface.homeAttentionModal =>
        const _MigrationHomeAttentionPreview(showModal: true),
      MobileIronwoodMigrationPreviewSurface.keystoneScanHelp =>
        const _MigrationKeystoneHelpPreview(),
      MobileIronwoodMigrationPreviewSurface.migrationUpgradeStopped =>
        const _MigrationUpgradeStoppedView(
          stop: _previewUpgradeStop,
          onMoveRemaining: _noopMigrationAction,
          onBack: _noopMigrationAction,
        ),
      MobileIronwoodMigrationPreviewSurface.homeAttentionUpgradeStopped =>
        const _MigrationHomeAttentionPreview(
          kind: MobileIronwoodMigrationAttentionKind.upgradeStopped,
          count: 1,
        ),
      MobileIronwoodMigrationPreviewSurface.homeAttentionUpgradeStoppedModal =>
        const _MigrationHomeAttentionPreview(
          kind: MobileIronwoodMigrationAttentionKind.upgradeStopped,
          count: 1,
          showModal: true,
        ),
    };
  }
}

class _MobileMigrationStartPreview extends StatelessWidget {
  const _MobileMigrationStartPreview({this.ready = false});

  final bool ready;

  @override
  Widget build(BuildContext context) {
    return _MigrationPage(
      navTitle: context.l10n.migrationMobilePreparingTitle,
      showBackButton: false,
      bottom: ready
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppButton(
                  expand: true,
                  constrainContent: true,
                  height: 50,
                  onPressed: _noopMigrationAction,
                  leading: const AppIcon(AppIcons.qr, size: 20),
                  child: Text(context.l10n.commonContinue),
                ),
                const SizedBox(height: AppSpacing.s),
                AppButton(
                  variant: AppButtonVariant.ghost,
                  expand: true,
                  constrainContent: true,
                  height: 50,
                  onPressed: _noopMigrationAction,
                  child: Text(context.l10n.commonCancel),
                ),
              ],
            )
          : null,
      child: Center(
        child: SizedBox(
          width: 320,
          child: ready
              ? const _MobileMigrationStartReadyContent()
              : _MobileMigrationStartLoadingContent(
                  message: context.l10n.migrationMobileStartMessagePreparing,
                ),
        ),
      ),
    );
  }
}

class _MigrationHomeAttentionPreview extends StatelessWidget {
  const _MigrationHomeAttentionPreview({
    this.showModal = false,
    this.kind = MobileIronwoodMigrationAttentionKind.signature,
    this.count = 2,
  });

  final bool showModal;
  final MobileIronwoodMigrationAttentionKind kind;
  final int count;

  @override
  Widget build(BuildContext context) {
    final background = _MigrationPage(
      navTitle: 'Wallet 1', // l10n-ignore: preview fixture
      contentGap: AppSpacing.md,
      child: Column(
        children: [
          _MigrationCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.activityBalanceIronwood,
                  style: AppTypography.labelLarge.copyWith(
                    color: context.colors.text.secondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  r'$1,200.12', // l10n-ignore: preview fixture
                  style: AppTypography.displayLarge.copyWith(
                    color: context.colors.text.accent,
                  ),
                ),
                Text(
                  '40.01 ZEC', // l10n-ignore: preview fixture
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          MobileIronwoodMigrationBanner(
            inProgress: false,
            attentionKind: kind,
            actionNeededCount: count,
            remainingText: null,
            onTap: () {},
          ),
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.l10n.homeRecentActivity,
              style: AppTypography.bodyLarge.copyWith(
                color: context.colors.text.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          _MigrationValueRow(
            icon: AppIcons.history,
            label: context.l10n.commonReceived,
            value: '+31.10 ZEC', // l10n-ignore: preview fixture
          ),
        ],
      ),
    );
    if (!showModal) return background;
    return _MigrationModal(
      background: background,
      child: MobileIronwoodMigrationAttentionSheetBody(
        kind: kind,
        count: count,
        onOpenMigration: () {},
        onLater: () {},
      ),
    );
  }
}

class _MigrationKeystoneHelpPreview extends StatelessWidget {
  const _MigrationKeystoneHelpPreview();

  @override
  Widget build(BuildContext context) {
    final background = _MigrationPage(
      navTitle: context.l10n.commonStepOneOfTwo,
      bottom: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppButton(
            expand: true,
            height: 50,
            onPressed: () {},
            child: Text(context.l10n.commonNextStep),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            expand: true,
            height: 50,
            variant: AppButtonVariant.ghost,
            onPressed: () {},
            child: Text(context.l10n.commonCancel),
          ),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            context.l10n.commonScanWithKeystone,
            style: appSerifDisplayStyle(color: context.colors.text.accent),
          ),
          const SizedBox(height: AppSpacing.base),
          DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFFFFFFFF),
              borderRadius: BorderRadius.circular(AppRadii.medium),
            ),
            child: const SizedBox.square(
              dimension: 236,
              child: Center(
                child: AppIcon(
                  AppIcons.qr,
                  size: 184,
                  color: Color(0xFF000000),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.base),
          Text(
            context.l10n.migrationMobileKeystoneHelpPrompt,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: context.colors.text.primary,
            ),
          ),
        ],
      ),
    );
    return _MigrationModal(
      background: background,
      child: MobileIronwoodKeystoneScanHelpBody(onConfirm: () {}),
    );
  }
}

const _previewUpgradeStop = IronwoodMigrationUpgradeStop(
  migratedAmountText: '2.10 ZEC', // l10n-ignore: preview fixture
  remainingAmountText: '3.40 ZEC', // l10n-ignore: preview fixture
  completedParts: 7,
  totalParts: 20,
);
