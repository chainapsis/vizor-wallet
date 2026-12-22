part of 'mobile_ironwood_migration_flow_screen.dart';

class _MobileMigrationStatusScaffold extends ConsumerWidget {
  const _MobileMigrationStatusScaffold({
    required this.data,
    required this.child,
    this.showAccountNav = true,
    this.contentPadding = const EdgeInsets.fromLTRB(
      kMobilePageMargin,
      44,
      kMobilePageMargin,
      AppSpacing.md,
    ),
    super.key,
  });

  final IronwoodMigrationFlowData data;
  final Widget child;
  final bool showAccountNav;
  final EdgeInsets contentPadding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final sync = (ref.watch(syncProvider).value ?? SyncState()).scopedToAccount(
      ref.watch(accountProvider).value?.activeAccountUuid,
    );
    return Scaffold(
      backgroundColor: colors.background.window,
      body: SafeArea(
        child: Column(
          children: [
            if (showAccountNav) ...[
              Consumer(
                builder: (context, ref, _) {
                  final status = SyncStatusLabel.from(
                    context.l10n,
                    sync,
                    displayWholePercentage: ref.watch(
                      syncDisplayWholePercentageProvider,
                    ),
                    networkPrivacy: ref.watch(networkPrivacyProvider),
                    shortCatchUp: ref.watch(syncShortCatchUpProvider),
                  );
                  final syncColors = MobileSyncStatus.colorsFor(
                    context,
                    status.kind,
                  );
                  return MobileTopNav.account(
                    accountName: data.accountName,
                    syncLabel: status.label,
                    syncSemanticsLabel: status.semanticsLabel,
                    syncLabelColor: syncColors.label,
                    syncIndicatorColor: syncColors.indicator,
                    avatar: AppProfilePicture(
                      profilePictureId: data.profilePictureId,
                      size: AppProfilePictureSize.navLarge,
                    ),
                  );
                },
              ),
            ],
            Expanded(
              child: Padding(padding: contentPadding, child: child),
            ),
          ],
        ),
      ),
    );
  }
}

class _MobileStatusCard extends StatelessWidget {
  const _MobileStatusCard({required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.background.ground,
          borderRadius: BorderRadius.circular(AppRadii.large),
          boxShadow: mobileSurfaceShadows(colors),
        ),
        child: Padding(
          padding:
              padding ??
              const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.md,
              ),
          child: child,
        ),
      ),
    );
  }
}
