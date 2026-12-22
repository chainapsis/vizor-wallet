import '../../features/home/providers/home_initialization_provider.dart';
import '../../features/home/services/home_displayed_balance.dart';
import '../../features/home/widgets/home_balance_breakdown.dart';
import '../../features/quantum_safe/quantum_safe_move_in.dart'
    show kQuantumSafeStorageRoute;
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart' show Colors;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../main.dart' show log;
import '../../providers/account_provider.dart';
import '../../providers/app_security_provider.dart';
import '../../providers/network_privacy_provider.dart';
import '../../providers/privacy_mode_provider.dart';
import '../../providers/receive_address_provider.dart';
import '../../providers/sync_display_progress_provider.dart';
import '../../providers/sync_provider.dart';
import '../../providers/sync_short_catch_up_provider.dart';
import '../../providers/voting/voting_rounds_provider.dart';
import '../../providers/voting/voting_submission_guard_provider.dart';
import '../../rust/api/sync.dart' as rust_sync;
import '../../features/migration/providers/ironwood_migration_announcement_provider.dart';
import '../../features/migration/providers/ironwood_migration_coordinator_provider.dart';
import '../../features/swap/models/swap_activity_navigation.dart';
import '../../features/swap/providers/swap_state_provider.dart';
import '../navigation/external_action_guard_provider.dart';
import '../navigation/external_action_guard_hold.dart';
import '../config/network_config.dart';
import '../config/swap_feature_config.dart';
import '../formatting/number_format.dart';
import '../formatting/zec_amount.dart';
import '../l10n/l10n.dart';
import '../privacy/privacy_mask.dart';
import '../profile_pictures.dart';
import '../storage/linux_keyring_coordinator.dart';
import '../formatting/sync_status_label.dart';
import '../theme/app_theme.dart';
import '../widgets/app_copy_feedback.dart';
import '../widgets/app_icon.dart';
import '../widgets/app_profile_picture.dart';
import '../widgets/app_tappable.dart';
import '../widgets/app_tooltip.dart';
import '../widgets/app_toast.dart';
import 'app_desktop_shell.dart';
import 'desktop_sidebar_spacing.dart';
import '../l10n/locale_typography.dart';

final _sidebarThousandZatoshi = zatoshiPerZec * BigInt.from(1000);
final _sidebarMillionZatoshi = zatoshiPerZec * BigInt.from(1000000);

String _formatSidebarBalance(BigInt zatoshi) {
  final absolute = zatoshi.abs();
  if (absolute >= _sidebarMillionZatoshi) {
    return _formatSidebarCompactBalance(
      zatoshi,
      unitZatoshi: _sidebarMillionZatoshi,
      suffix: 'M',
    );
  }
  if (absolute >= _sidebarThousandZatoshi) {
    return _formatSidebarCompactBalance(
      zatoshi,
      unitZatoshi: _sidebarThousandZatoshi,
      suffix: 'K',
    );
  }

  final minimumVisibleZatoshi = BigInt.from(10000);
  if (absolute > BigInt.zero && absolute < minimumVisibleZatoshi) {
    return '${zatoshi.isNegative ? '-' : ''}<0.0001';
  }
  return ZecAmount.fromZatoshi(
    zatoshi,
  ).pretty(maxFractionDigits: 4, hideZeroFraction: true).amountText;
}

String _formatSidebarCompactBalance(
  BigInt zatoshi, {
  required BigInt unitZatoshi,
  required String suffix,
}) {
  final scaledThousandths = (zatoshi.abs() * BigInt.from(1000)) ~/ unitZatoshi;
  final whole = scaledThousandths ~/ BigInt.from(1000);
  var fraction = (scaledThousandths % BigInt.from(1000))
      .toString()
      .padLeft(3, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  if (fraction.isNotEmpty) fraction = '.$fraction';
  return '${zatoshi.isNegative ? '-' : ''}$whole$fraction$suffix';
}

class AppMainSidebar extends ConsumerStatefulWidget {
  const AppMainSidebar({
    this.disabledRoutePaths = const {},
    this.suppressActiveSelection = false,
    super.key,
  });

  final Set<String> disabledRoutePaths;

  /// Keeps navigation interactive while rendering every section inactive.
  final bool suppressActiveSelection;

  @override
  ConsumerState<AppMainSidebar> createState() => _AppMainSidebarState();
}

class _AppMainSidebarState extends ConsumerState<AppMainSidebar> {
  final LayerLink _accountMenuLink = LayerLink();

  bool _isSigningOut = false;
  bool _isCopyingAddress = false;
  OverlayEntry? _accountMenuEntry;

  String get _matchedLocation => GoRouterState.of(context).matchedLocation;

  bool _matches(String routePath) =>
      _matchedLocation == routePath ||
      _matchedLocation.startsWith('$routePath/');

  bool get _isHomeRoute => _matches('/home');

  bool _routeShouldBeActive(String routePath) =>
      !widget.suppressActiveSelection && _matches(routePath);

  bool get _homeShouldBeActive =>
      !widget.suppressActiveSelection &&
      (_isHomeRoute ||
          _matches('/send') ||
          _matches('/receive') ||
          _matches('/migration'));

  bool get _quantumSafeStorageShouldBeActive =>
      _routeShouldBeActive(kQuantumSafeStorageRoute);

  bool get _settingsShouldBeActive =>
      !widget.suppressActiveSelection &&
      ((_matches('/settings') && !_matches(kQuantumSafeStorageRoute)) ||
          _matches('/payment-links'));

  bool get _isAccountMenuOpen => _accountMenuEntry != null;

  @override
  void dispose() {
    _closeAccountMenu(rebuild: false);
    super.dispose();
  }

  bool _blockIfVotingSubmissionInProgress() {
    final guards = ref.read(votingSubmissionGuardProvider);
    if (guards.isEmpty) return false;
    showAppToast(context, guards.first.message.text(context.l10n));
    return true;
  }

  void _navigateTo(String routePath) {
    if (ref
        .read(externalActionGuardProvider)
        .blocks(ExternalAction.navigation)) {
      return;
    }
    if (widget.disabledRoutePaths.contains(routePath)) return;
    if (_matches(routePath)) {
      if (routePath == '/voting') {
        ref.read(votingPollListRefreshRequestProvider.notifier).request();
      }
      return;
    }
    context.go(routePath);
  }

  void _openAccounts() {
    _closeAccountMenu();
    _navigateTo('/accounts');
  }

  void _openAddAccount() {
    if (ref
        .read(externalActionGuardProvider)
        .blocks(ExternalAction.navigation)) {
      return;
    }
    _closeAccountMenu();
    context.go('/add-account');
  }

  void _openActivity() {
    if (ref
        .read(externalActionGuardProvider)
        .blocks(ExternalAction.navigation)) {
      return;
    }
    if (_matchedLocation == '/activity') return;
    context.go('/activity');
  }

  void _openSettings() {
    if (ref
        .read(externalActionGuardProvider)
        .blocks(ExternalAction.navigation)) {
      return;
    }
    if (_matchedLocation == '/settings') return;
    context.go('/settings');
  }

  Future<void> _openPay() async {
    if (_matches('/pay')) return;

    final accountUuid = ref
        .read(accountProvider)
        .value
        ?.activeAccountUuid
        ?.trim();
    if (accountUuid == null || accountUuid.isEmpty) return;

    final router = GoRouter.of(context);
    final entryPath = router.routerDelegate.currentConfiguration.uri.path;
    final swapNotifier = ref.read(swapStateProvider.notifier);
    await _trackPendingNavigation(() async {
      final selectedAsset = await swapNotifier.resolvePaySelectedAssetForEntry(
        accountUuid: accountUuid,
      );
      if (!mounted ||
          selectedAsset == null ||
          router.routerDelegate.currentConfiguration.uri.path != entryPath) {
        return;
      }
      final prepared = swapNotifier.preparePayFromShieldedZec(
        preferredAsset: selectedAsset,
        expectedAccountUuid: accountUuid,
      );
      if (!prepared) return;
      router.go(
        '/pay',
        extra: const PayComposerNavigationArgs(preservePreparedComposer: true),
      );
    });
  }

  Future<void> _trackPendingNavigation(Future<void> Function() action) =>
      ref.read(externalActionGuardProvider.notifier).runNavigation(action);

  void _toggleAccountMenu({
    required List<AccountInfo> accounts,
    required String? activeAccountUuid,
  }) {
    if (_isAccountMenuOpen) {
      _closeAccountMenu();
    } else {
      _openAccountMenu(
        accounts: accounts,
        activeAccountUuid: activeAccountUuid,
      );
    }
  }

  void _openAccountMenu({
    required List<AccountInfo> accounts,
    required String? activeAccountUuid,
  }) {
    final overlay = Overlay.of(context);
    final appTheme = AppTheme.of(context);
    _accountMenuEntry = OverlayEntry(
      builder: (_) => AppTheme(
        data: appTheme,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                key: const ValueKey('sidebar_accounts_popover_backdrop'),
                behavior: HitTestBehavior.translucent,
                onTap: _closeAccountMenu,
              ),
            ),
            CompositedTransformFollower(
              link: _accountMenuLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.bottomLeft,
              followerAnchor: Alignment.topLeft,
              offset: const Offset(0, AppSpacing.xxs),
              child: _SidebarAccountsPopover(
                accounts: accounts,
                activeAccountUuid: activeAccountUuid,
                onSelectAccount: (uuid) => unawaited(_switchAccount(uuid)),
                onCopyAccountAddress: (account) =>
                    unawaited(_copyShieldedAddressForAccount(account)),
                onManageAccounts: _openAccounts,
                onAddAccount: _openAddAccount,
              ),
            ),
          ],
        ),
      ),
    );
    overlay.insert(_accountMenuEntry!);
    setState(() {});
  }

  void _closeAccountMenu({bool rebuild = true}) {
    final entry = _accountMenuEntry;
    if (entry == null) return;
    _accountMenuEntry = null;
    entry.remove();
    if (rebuild && mounted) setState(() {});
  }

  Future<void> _switchAccount(String uuid) async {
    final activeAccountUuid = ref
        .read(accountProvider)
        .value
        ?.activeAccountUuid;
    _closeAccountMenu();
    if (uuid == activeAccountUuid) return;

    final accountNotifier = ref.read(accountProvider.notifier);
    final syncNotifier = ref.read(syncProvider.notifier);
    await _trackPendingNavigation(() async {
      try {
        await accountNotifier.switchAccount(uuid);
      } on WalletMutationBusyException {
        // Another wallet mutation, such as the private queries toggle, holds
        // the wallet: stay on this screen and say why nothing happened.
        if (mounted) showAppToast(context, context.l10n.walletMutationBusy);
        return;
      }
      if (mounted) {
        context.go('/home');
      }
      unawaited(_refreshAfterAccountSwitch(syncNotifier));
    });
  }

  Future<void> _refreshAfterAccountSwitch(SyncNotifier syncNotifier) async {
    try {
      await syncNotifier.refreshAfterAccountSwitch();
    } catch (e) {
      log('AppMainSidebar: refresh after account switch failed: $e');
    }
  }

  Future<void> _copyShieldedAddress() async {
    if (_isCopyingAddress) return;

    final accountState = ref.read(accountProvider).value;
    final accountUuid = accountState?.activeAccountUuid;
    if (accountUuid == null) {
      showAppToast(context, context.l10n.sidebarAddressCopyFailed);
      return;
    }

    setState(() {
      _isCopyingAddress = true;
    });

    try {
      final address = await ref
          .read(receiveAddressServiceProvider)
          .loadShieldedAddress(
            accountUuid: accountUuid,
            currentShieldedAddress: accountState?.activeAddress,
          );
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        return;
      }
      if (address.trim().isEmpty) {
        showAppToast(context, context.l10n.sidebarAddressCopyFailed);
        return;
      }

      if (!mounted) return;
      copyTextWithToast(
        context,
        text: address,
        toastMessage: context.l10n.commonAddressCopied,
      );
    } catch (e) {
      log('AppMainSidebar: ERROR copying shielded address: $e');
      if (!mounted) return;
      showAppToast(context, context.l10n.sidebarAddressCopyFailed);
    } finally {
      if (mounted) {
        setState(() {
          _isCopyingAddress = false;
        });
      }
    }
  }

  Future<void> _copyShieldedAddressForAccount(AccountInfo account) async {
    if (_isCopyingAddress) return;
    setState(() => _isCopyingAddress = true);

    try {
      final accountState = ref.read(accountProvider).value;
      final currentShieldedAddress =
          accountState?.activeAccountUuid == account.uuid
          ? accountState?.activeAddress
          : null;
      final address = await ref
          .read(receiveAddressServiceProvider)
          .loadShieldedAddress(
            accountUuid: account.uuid,
            currentShieldedAddress: currentShieldedAddress,
          );
      if (!mounted) return;
      if (address.trim().isEmpty) {
        showAppToast(context, context.l10n.sidebarAddressCopyFailed);
        return;
      }

      if (!mounted) return;
      copyTextWithToast(
        context,
        text: address,
        toastMessage: context.l10n.sidebarShieldedAddressCopied,
      );
    } catch (e) {
      log('AppMainSidebar: ERROR copying account shielded address: $e');
      if (!mounted) return;
      showAppToast(context, context.l10n.sidebarAddressCopyFailed);
    } finally {
      if (mounted) {
        setState(() => _isCopyingAddress = false);
      }
    }
  }

  Future<void> _handleSignOut() async {
    if (_isSigningOut) return;
    if (_blockIfVotingSubmissionInProgress()) return;
    final syncNotifier = ref.read(syncProvider.notifier);
    final accountNotifier = ref.read(accountProvider.notifier);
    final securityNotifier = ref.read(appSecurityProvider.notifier);

    setState(() {
      _isSigningOut = true;
    });

    try {
      securityNotifier.lock();
      accountNotifier.clearSensitiveStateForLock();
      if (mounted) {
        context.go('/unlock');
      }
      await syncNotifier.clearSensitiveStateForLock();
    } finally {
      if (mounted) {
        setState(() {
          _isSigningOut = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final accountAsync = ref.watch(accountProvider);
    final accounts = [
      ...(accountAsync.value?.accounts ?? const <AccountInfo>[]),
    ];
    accounts.sort((a, b) => a.order.compareTo(b.order));
    final activeAccountUuid = accountAsync.value?.activeAccountUuid;
    AccountInfo? activeAccount;
    if (activeAccountUuid != null) {
      for (final account in accounts) {
        if (account.uuid == activeAccountUuid) {
          activeAccount = account;
          break;
        }
      }
    }
    final accountName =
        activeAccount?.name ?? context.l10n.sidebarAccountNameFallback;
    final sync = ref.watch(syncProvider).value ?? SyncState();
    final networkPrivacy = ref.watch(networkPrivacyProvider);
    final accountSync = sync.scopedToAccount(activeAccountUuid);
    final showImporting = ref
        .watch(homeInitializationPresentationProvider)
        .showImporting;
    final isImporting =
        showImporting ||
        (activeAccountUuid != null && accountSync.isImportingAccount);
    // Home's total, so the two cannot disagree.
    final displayedBalance = homeDisplayedTotalBalance(
      accountSync,
      ironwoodOnly:
          ref.watch(ironwoodHomeBalancePresentationProvider) ==
          IronwoodHomeBalancePresentationMode.ironwoodOnly,
      quantumSafeTotal: homeQuantumSafeTotal(ref),
    );
    final balanceText =
        '${accountSync.hasDisplayBalance ? _formatSidebarBalance(displayedBalance) : '—'} ' // l10n-ignore: amount format
        '$kZcashDefaultCurrencyTicker';
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final balanceLabel = hideAmountIfPrivacyMode(
      balanceText,
      privacyModeEnabled: privacyModeEnabled,
    );
    final swapFeatureEnabled = ref.watch(swapFeatureEnabledProvider);
    final ironwoodHomeMigrationPresentation = ref.watch(
      ironwoodHomeMigrationPresentationProvider,
    );
    final payNavigationLocked =
        ironwoodHomeMigrationPresentation.mode ==
            IronwoodHomeMigrationCtaMode.resume &&
        accountSync.ironwoodBalance <= BigInt.zero;
    final migrationCoordinator = ref.watch(
      ironwoodMigrationCoordinatorProvider,
    );
    // A run the upgrade stopped has no active run id, so the coordinator
    // status alone would drop the section; the home CTA still carries it.
    final migrationStatus =
        ironwoodHomeMigrationPresentation.mode ==
            IronwoodHomeMigrationCtaMode.stopped
        ? ironwoodHomeMigrationPresentation.status
        : activeAccountUuid == null
        ? null
        : migrationCoordinator.statuses[activeAccountUuid];

    final sidebar = AppDesktopSidebarSurface(
      glass: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxHeight < 640;
          final topPadding = mainSidebarTopPadding(compact: compact);
          final headerNavGap = compact ? AppSpacing.xs : AppSpacing.md;
          final bottomPadding = compact ? AppSpacing.xs : AppSpacing.md;
          final bottomSyncGap = compact ? AppSpacing.xs : AppSpacing.md;

          return Stack(
            clipBehavior: Clip.none,
            children: [
              Padding(
                padding: EdgeInsets.only(
                  top: topPadding,
                  left: AppSpacing.sm,
                  right: AppSpacing.sm,
                  bottom: bottomPadding,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CompositedTransformTarget(
                      link: _accountMenuLink,
                      child: _SidebarAccountHeader(
                        key: const ValueKey('sidebar_accounts_button'),
                        accountName: accountName,
                        profilePictureId:
                            activeAccount?.profilePictureId ??
                            kDefaultProfilePictureId,
                        balanceLabel: balanceLabel,
                        swapWarning: accountSync.swapRecoveryFailed,
                        hardwareSignerKind: activeAccount?.hardwareSignerKind,
                        privacyModeEnabled: privacyModeEnabled,
                        onTogglePrivacyMode: () =>
                            ref.read(privacyModeProvider.notifier).toggle(),
                        onCopyAddress:
                            activeAccountUuid == null || _isCopyingAddress
                            ? null
                            : () => unawaited(_copyShieldedAddress()),
                        onTap: accounts.isEmpty
                            ? null
                            : () => _toggleAccountMenu(
                                accounts: accounts,
                                activeAccountUuid: activeAccountUuid,
                              ),
                      ),
                    ),
                    SizedBox(height: headerNavGap),
                    if ((migrationStatus?.activeRunId != null ||
                            migrationStatus?.phase ==
                                kIronwoodMigrationStoppedByUpgradePhase) &&
                        migrationStatus?.phase !=
                            kIronwoodMigrationWaitingDenomConfirmationsPhase)
                      _SidebarMigrationHomeSection(
                        status: migrationStatus!,
                        isKeystone: activeAccount?.isKeystone ?? false,
                        balanceIsAvailable: accountSync.hasDisplayBalance,
                        orchardBalance:
                            accountSync.displayOrchardHoldingsBalance,
                        ironwoodBalance:
                            accountSync.displayIronwoodBalance +
                            accountSync.displayIronwoodPendingBalance,
                        privacyModeEnabled: privacyModeEnabled,
                        active: _homeShouldBeActive,
                        onHome: () => _navigateTo('/home'),
                        onMigration: () =>
                            _navigateTo('/migration/private/status'),
                      )
                    else
                      AppSidebarItem(
                        key: const ValueKey('sidebar_home_button'),
                        label: showImporting
                            ? context.l10n.commonImporting
                            : context.l10n.navHome,
                        iconName: showImporting
                            ? AppIcons.loader
                            : AppIcons.home,
                        iconAnimated: !showImporting,
                        active: _homeShouldBeActive,
                        onTap: () => _navigateTo('/home'),
                      ),
                    if (swapFeatureEnabled) ...[
                      const SizedBox(height: AppSpacing.xs),
                      AppSidebarItem(
                        key: const ValueKey('sidebar_swap_button'),
                        label: context.l10n.navSwap,
                        iconName: AppIcons.swapArrows,
                        active: _routeShouldBeActive('/swap'),
                        onTap:
                            isImporting ||
                                widget.disabledRoutePaths.contains('/swap')
                            ? null
                            : () => _navigateTo('/swap'),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      AppSidebarItem(
                        key: const ValueKey('sidebar_pay_button'),
                        label: context.l10n.navPay,
                        iconName: AppIcons.paid,
                        active: _routeShouldBeActive('/pay'),
                        onTap:
                            isImporting ||
                                widget.disabledRoutePaths.contains('/pay') ||
                                payNavigationLocked
                            ? null
                            : () => unawaited(_openPay()),
                      ),
                    ],
                    const SizedBox(height: AppSpacing.xs),
                    AppSidebarItem(
                      key: const ValueKey('sidebar_voting_button'),
                      label: context.l10n.navVote,
                      iconName: AppIcons.vote,
                      active: _routeShouldBeActive('/voting'),
                      // Stays tappable while active: _navigateTo requests a
                      // poll-list refresh when re-tapped on /voting.
                      // The round's snapshot notes determine eligibility;
                      // remaining Orchard funds do not block voting entry.
                      onTap:
                          isImporting ||
                              widget.disabledRoutePaths.contains('/voting')
                          ? null
                          : () => _navigateTo('/voting'),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    AppSidebarItem(
                      key: const ValueKey('sidebar_activity_button'),
                      label: context.l10n.navActivity,
                      iconName: AppIcons.history,
                      active: _routeShouldBeActive('/activity'),
                      // Stays tappable on detail subroutes (tx/swap status)
                      // as a way back to the main activity feed.
                      onTap: isImporting ? null : _openActivity,
                    ),
                    if (homeShowsQuantumSafe(ref)) ...[
                      const SizedBox(height: AppSpacing.xs),
                      AppSidebarItem(
                        key: const ValueKey('sidebar_quantum_safe_button'),
                        label: context.l10n.postQuantumNav,
                        iconName: AppIcons.postQuantum,
                        active: _quantumSafeStorageShouldBeActive,
                        onTap: isImporting
                            ? null
                            : () => _navigateTo(kQuantumSafeStorageRoute),
                      ),
                    ],
                    const Spacer(),
                    AppSidebarItem(
                      key: const ValueKey('sidebar_settings_button'),
                      label: context.l10n.navSettings,
                      iconName: AppIcons.cog,
                      active: _settingsShouldBeActive,
                      onTap: _openSettings,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    AppSidebarItem(
                      key: const ValueKey('sidebar_sign_out_button'),
                      label: context.l10n.navSignOut,
                      iconName: AppIcons.logOut,
                      onTap: _isSigningOut ? null : _handleSignOut,
                    ),
                    SizedBox(height: bottomSyncGap),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: _SidebarSyncStatus(
                        sync: accountSync,
                        networkPrivacy: networkPrivacy,
                        shortCatchUp: ref.watch(syncShortCatchUpProvider),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
    return ExternalActionNavigationGuard(child: sidebar);
  }
}

class _SidebarMigrationHomeSection extends StatelessWidget {
  const _SidebarMigrationHomeSection({
    required this.status,
    required this.isKeystone,
    required this.balanceIsAvailable,
    required this.orchardBalance,
    required this.ironwoodBalance,
    required this.privacyModeEnabled,
    required this.active,
    required this.onHome,
    required this.onMigration,
  });

  final rust_sync.MigrationStatus status;
  final bool isKeystone;
  final bool balanceIsAvailable;
  final BigInt orchardBalance;
  final BigInt ironwoodBalance;
  final bool privacyModeEnabled;
  final bool active;
  final VoidCallback onHome;
  final VoidCallback onMigration;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final signingPartIndices = status.currentSigningPartIndices;
    final needsInput =
        isKeystone &&
        status.phase == kIronwoodMigrationReadyToMigratePhase &&
        (signingPartIndices == null || signingPartIndices.isNotEmpty);
    final stopped = status.phase == kIronwoodMigrationStoppedByUpgradePhase;
    final attention = needsInput || stopped;
    final orchardLabel = hideAmountIfPrivacyMode(
      '${balanceIsAvailable ? _formatSidebarBalance(orchardBalance) : '—'} ZEC', // l10n-ignore: amount format
      privacyModeEnabled: privacyModeEnabled,
    );
    final ironwoodLabel = hideAmountIfPrivacyMode(
      '${balanceIsAvailable ? _formatSidebarBalance(ironwoodBalance) : '—'} ZEC', // l10n-ignore: amount format
      privacyModeEnabled: privacyModeEnabled,
    );

    return SizedBox(
      height: 120,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: AppSidebarItem(
              key: ValueKey('sidebar_orchard_home_row'),
              label: context.l10n.navHome,
              iconName: AppIcons.home,
              onTap: onHome,
              // A stopped run released its notes, so Orchard is no longer held.
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    orchardLabel,
                    key: ValueKey('sidebar_orchard_balance'),
                    style: AppTypography.labelLarge.copyWith(
                      color: stopped
                          ? colors.text.secondary
                          : colors.text.secondary.withValues(alpha: 0.5),
                    ),
                  ),
                  if (!stopped) ...[
                    SizedBox(width: AppSpacing.xxs),
                    AppIcon(
                      AppIcons.lock,
                      size: 16,
                      color: colors.icon.regular.withValues(alpha: 0.5),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (!stopped)
            Positioned(
              left: _SidebarMigrationGlow.left,
              top: _SidebarMigrationGlow.top,
              child: _SidebarMigrationGlow(),
            ),
          Positioned(
            left: 0,
            right: 0,
            top: 40,
            child: AppSidebarItem(
              key: ValueKey('sidebar_migration_progress_button'),
              label: stopped
                  ? context.l10n.commonMigrationStopped
                  : needsInput
                  ? context.l10n.sidebarMigrationNeedsInput
                  : context.l10n.commonMigrating,
              leading: SizedBox(
                width: _SidebarMigrationGlow.visualWidth,
                height: _SidebarMigrationGlow.visualHeight,
              ),
              leadingGap: AppSpacing.sm,
              inactiveOpacity: 0.64,
              onTap: onMigration,
              trailing: AppIcon(
                attention ? AppIcons.warning : AppIcons.loader,
                size: 20,
                color: attention ? colors.icon.warning : colors.icon.regular,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 80,
            child: AppSidebarItem(
              key: ValueKey('sidebar_home_button'),
              label: 'Ironwood', // l10n-ignore: pool name
              iconName: AppIcons.home,
              active: active,
              onTap: onHome,
              trailing: Text(
                ironwoodLabel,
                key: ValueKey('sidebar_ironwood_balance'),
                style: AppTypography.labelLarge.copyWith(
                  color: active
                      ? colors.navPanel.activeLabel.withValues(alpha: 0.8)
                      : colors.text.secondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarMigrationGlow extends StatefulWidget {
  const _SidebarMigrationGlow();

  static const visualWidth = 20.0;
  static const visualHeight = 32.0;
  static const left = 14.0;
  static const top = 6.0;
  static const _outerWidth = 24.0;
  static const _outerHeight = 108.0;
  static const _innerWidth = 14.0;
  static const _innerHeight = 92.0;
  static const _radius = 13.0;
  static const _midAlpha = 0.15;
  static const _glowColor = Color(0xFF00A460);
  static const _flowBandHeight = 34.0;
  static const _flowPeriod = Duration(milliseconds: 1800);

  @override
  State<_SidebarMigrationGlow> createState() => _SidebarMigrationGlowState();
}

class _SidebarMigrationGlowState extends State<_SidebarMigrationGlow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _SidebarMigrationGlow._flowPeriod,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animate = !(MediaQuery.maybeOf(context)?.disableAnimations ?? false);
    if (animate && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!animate && _controller.isAnimating) {
      _controller.stop();
    }

    return SizedBox(
      width: _SidebarMigrationGlow._outerWidth,
      height: _SidebarMigrationGlow._outerHeight,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          const _SidebarMigrationGlowPill(
            width: _SidebarMigrationGlow._outerWidth,
            height: _SidebarMigrationGlow._outerHeight,
          ),
          const _SidebarMigrationGlowPill(
            width: _SidebarMigrationGlow._innerWidth,
            height: _SidebarMigrationGlow._innerHeight,
          ),
          if (animate)
            AnimatedBuilder(
              animation: _controller,
              builder: (context, _) {
                return _SidebarMigrationFlowHighlight(t: _controller.value);
              },
            ),
        ],
      ),
    );
  }
}

class _SidebarMigrationFlowHighlight extends StatelessWidget {
  const _SidebarMigrationFlowHighlight({required this.t});

  final double t;

  @override
  Widget build(BuildContext context) {
    final bandHeight = _SidebarMigrationGlow._flowBandHeight;
    final travel = _SidebarMigrationGlow._outerHeight + (bandHeight * 2);
    final y = -bandHeight + (travel * t);

    return ClipRRect(
      borderRadius: BorderRadius.circular(_SidebarMigrationGlow._radius),
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0x00FFFFFF),
            Color(0xFFFFFFFF),
            Color(0xFFFFFFFF),
            Color(0x00FFFFFF),
          ],
          stops: [0, 0.22, 0.78, 1],
        ).createShader(bounds),
        child: SizedBox(
          width: _SidebarMigrationGlow._outerWidth,
          height: _SidebarMigrationGlow._outerHeight,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: [
              Positioned(
                top: y,
                child: const _SidebarMigrationFlowBand(
                  width: _SidebarMigrationGlow._outerWidth,
                  height: _SidebarMigrationGlow._flowBandHeight,
                  alpha: 0.13,
                ),
              ),
              Positioned(
                top: y + 5,
                child: const _SidebarMigrationFlowBand(
                  width: _SidebarMigrationGlow._innerWidth,
                  height: _SidebarMigrationGlow._flowBandHeight,
                  alpha: 0.26,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarMigrationFlowBand extends StatelessWidget {
  const _SidebarMigrationFlowBand({
    required this.width,
    required this.height,
    required this.alpha,
  });

  final double width;
  final double height;
  final double alpha;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(_SidebarMigrationGlow._radius),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              _SidebarMigrationGlow._glowColor.withValues(alpha: 0),
              _SidebarMigrationGlow._glowColor.withValues(alpha: alpha),
              _SidebarMigrationGlow._glowColor.withValues(alpha: alpha * 0.72),
              _SidebarMigrationGlow._glowColor.withValues(alpha: 0),
            ],
            stops: const [0, 0.42, 0.62, 1],
          ),
        ),
      ),
    );
  }
}

class _SidebarMigrationGlowPill extends StatelessWidget {
  const _SidebarMigrationGlowPill({required this.width, required this.height});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(_SidebarMigrationGlow._radius),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              _SidebarMigrationGlow._glowColor.withValues(alpha: 0),
              _SidebarMigrationGlow._glowColor.withValues(
                alpha: _SidebarMigrationGlow._midAlpha,
              ),
              _SidebarMigrationGlow._glowColor.withValues(alpha: 0),
            ],
            stops: const [0, 0.5, 1],
          ),
        ),
      ),
    );
  }
}

class _SidebarAccountHeader extends StatelessWidget {
  const _SidebarAccountHeader({
    required this.accountName,
    required this.profilePictureId,
    required this.balanceLabel,
    required this.swapWarning,
    required this.hardwareSignerKind,
    required this.privacyModeEnabled,
    required this.onTogglePrivacyMode,
    this.onCopyAddress,
    this.onTap,
    super.key,
  });

  final String accountName;
  final String profilePictureId;
  final String balanceLabel;
  final bool swapWarning;
  final HardwareSignerKind? hardwareSignerKind;
  final bool privacyModeEnabled;
  final VoidCallback onTogglePrivacyMode;
  final VoidCallback? onCopyAddress;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxs),
        child: Row(
          children: [
            _SidebarAccountAvatar(
              profilePictureId: profilePictureId,
              hardwareSignerKind: hardwareSignerKind,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          accountName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.labelLarge.copyWith(
                            color: colors.text.accent,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      _SidebarCopyAddressButton(onTap: onCopyAddress),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  Row(
                    children: [
                      Flexible(
                        fit: FlexFit.loose,
                        child: Text(
                          balanceLabel,
                          key: const ValueKey('sidebar_account_balance'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.labelLarge.copyWith(
                            color: colors.text.secondary,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      if (swapWarning)
                        AppTooltip(
                          message: context.l10n.syncSwapWarning,
                          child: AppIcon(
                            AppIcons.warning,
                            size: 16,
                            color: colors.text.warning,
                          ),
                        ),
                      _SidebarHideBalanceButton(
                        enabled: true,
                        privacyModeEnabled: privacyModeEnabled,
                        onTap: onTogglePrivacyMode,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return onTap == null
        ? row
        : MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: row,
            ),
          );
  }
}

class _SidebarAccountAvatar extends StatelessWidget {
  const _SidebarAccountAvatar({
    required this.profilePictureId,
    required this.hardwareSignerKind,
  });

  final String profilePictureId;
  final HardwareSignerKind? hardwareSignerKind;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      width: 32,
      height: 32,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AppProfilePicture(
            profilePictureId: profilePictureId,
            size: AppProfilePictureSize.large,
          ),
          if (hardwareSignerKind case final signerKind?)
            Positioned(
              right: -5,
              bottom: 0,
              child: Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color: colors.background.inverse,
                  borderRadius: BorderRadius.circular(4),
                  // The ring sits OUTSIDE the 16px badge like the Figma
                  // stroke, leaving the full box to the 14px logo.
                  border: Border.all(
                    color: colors.background.ground,
                    width: 2,
                    strokeAlign: BorderSide.strokeAlignOutside,
                  ),
                ),
                child: Center(
                  child: AppIcon(
                    signerKind == HardwareSignerKind.keystone
                        ? AppIcons.keystone
                        : AppIcons.ledger,
                    key: ValueKey('hardware_signer_badge_${signerKind.name}'),
                    size: signerKind == HardwareSignerKind.ledger ? 16 : 14,
                    color: colors.text.inverse,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SidebarHideBalanceButton extends StatelessWidget {
  const _SidebarHideBalanceButton({
    required this.enabled,
    required this.privacyModeEnabled,
    required this.onTap,
  });

  final bool enabled;
  final bool privacyModeEnabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      enabled: enabled,
      label: privacyModeEnabled
          ? context.l10n.sidebarShowBalance
          : context.l10n.sidebarHideBalance,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: SizedBox(
            width: 16,
            height: 16,
            child: Center(
              child: AppIcon(
                privacyModeEnabled ? AppIcons.eyeClosed : AppIcons.eye,
                size: 16,
                color: colors.icon.regular.withValues(
                  alpha: enabled ? 0.72 : 0.38,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarCopyAddressButton extends StatelessWidget {
  const _SidebarCopyAddressButton({this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = onTap != null;
    final iconColor = colors.icon.regular.withValues(
      alpha: enabled ? 0.72 : 0.38,
    );

    return Semantics(
      button: true,
      enabled: enabled,
      label: context.l10n.commonCopyShieldedAddress,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 16,
            height: 16,
            child: Center(
              child: AppIcon(AppIcons.copy, size: 16, color: iconColor),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarAccountsPopover extends StatefulWidget {
  const _SidebarAccountsPopover({
    required this.accounts,
    required this.activeAccountUuid,
    required this.onSelectAccount,
    required this.onCopyAccountAddress,
    required this.onManageAccounts,
    required this.onAddAccount,
  });

  final List<AccountInfo> accounts;
  final String? activeAccountUuid;
  final ValueChanged<String> onSelectAccount;
  final ValueChanged<AccountInfo> onCopyAccountAddress;
  final VoidCallback onManageAccounts;
  final VoidCallback onAddAccount;

  @override
  State<_SidebarAccountsPopover> createState() =>
      _SidebarAccountsPopoverState();
}

class _SidebarAccountsPopoverState extends State<_SidebarAccountsPopover> {
  late final ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final showScrollbar = widget.accounts.length > 3;
    return DefaultTextStyle.merge(
      style: const TextStyle(decoration: TextDecoration.none),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 17.5, sigmaY: 17.5),
          child: Container(
            key: const ValueKey('sidebar_accounts_popover'),
            width: 221,
            height: 254,
            padding: const EdgeInsets.all(AppSpacing.xs),
            decoration: BoxDecoration(
              color: colors.surface.nav,
              borderRadius: BorderRadius.circular(20),
              // Figma's dropdown shadow stack (no stroke): 0/14/28 @ 8%,
              // 0/-6/12 @ 3%, 0/2/8 @ 6%.
              boxShadow: const [
                BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 28,
                  offset: Offset(0, 14),
                ),
                BoxShadow(
                  color: Color(0x08000000),
                  blurRadius: 12,
                  offset: Offset(0, -6),
                ),
                BoxShadow(
                  color: Color(0x0F000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.xxs),
                  child: Text(
                    context.l10n.sidebarMyAccounts,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.muted,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                SizedBox(
                  key: const ValueKey('sidebar_accounts_list'),
                  height: 153,
                  child: RawScrollbar(
                    key: const ValueKey('sidebar_accounts_scrollbar'),
                    controller: _scrollController,
                    thumbVisibility: showScrollbar,
                    radius: const Radius.circular(AppRadii.full),
                    thickness: 6,
                    mainAxisMargin: 6,
                    crossAxisMargin: 6,
                    thumbColor: colors.surface.scrollbarThumb,
                    child: Padding(
                      key: const ValueKey('sidebar_accounts_list_gutter'),
                      padding: const EdgeInsets.only(right: 18),
                      child: ScrollConfiguration(
                        behavior: ScrollConfiguration.of(
                          context,
                        ).copyWith(scrollbars: false),
                        child: ListView.separated(
                          controller: _scrollController,
                          physics: const ClampingScrollPhysics(),
                          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                          itemCount: widget.accounts.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: AppSpacing.xxs),
                          itemBuilder: (context, index) {
                            final account = widget.accounts[index];
                            return _SidebarAccountPopoverRow(
                              key: ValueKey(
                                'sidebar_account_popover_row_${account.uuid}',
                              ),
                              account: account,
                              selected:
                                  account.uuid == widget.activeAccountUuid,
                              onTap: () => widget.onSelectAccount(account.uuid),
                              onCopyAddress:
                                  account.uuid == widget.activeAccountUuid
                                  ? null
                                  : () => widget.onCopyAccountAddress(account),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                const _SidebarAccountsActionsDivider(),
                const SizedBox(height: AppSpacing.xs),
                SizedBox(
                  height: 36,
                  child: Row(
                    children: [
                      _SidebarPopoverHoverTarget(
                        onTap: widget.onManageAccounts,
                        builder: (context, hovered) => Container(
                          key: const ValueKey('sidebar_accounts_manage'),
                          width: 153,
                          height: 36,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: hovered
                                ? colors.button.secondary.bgHover
                                : colors.button.secondary.bg,
                            borderRadius: BorderRadius.circular(AppRadii.full),
                          ),
                          child: Text(
                            context.l10n.commonManage,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.button.secondary.label,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xxs),
                      _SidebarPopoverHoverTarget(
                        onTap: widget.onAddAccount,
                        builder: (context, hovered) => Container(
                          key: const ValueKey('sidebar_accounts_add'),
                          width: 48,
                          height: 32,
                          decoration: BoxDecoration(
                            color: hovered
                                ? colors.button.primary.bgHover
                                : colors.button.primary.bg,
                            borderRadius: BorderRadius.circular(AppRadii.full),
                            border: Border.all(
                              color: colors.border.subtleOpacity,
                              strokeAlign: BorderSide.strokeAlignInside,
                            ),
                          ),
                          child: Center(
                            child: AppIcon(
                              AppIcons.addNew,
                              size: 16,
                              color: colors.button.primary.label,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarAccountsActionsDivider extends StatelessWidget {
  const _SidebarAccountsActionsDivider();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('sidebar_accounts_actions_divider'),
      height: 1,
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(color: context.colors.border.subtle),
      ),
    );
  }
}

class _SidebarAccountPopoverRow extends StatelessWidget {
  const _SidebarAccountPopoverRow({
    super.key,
    required this.account,
    required this.selected,
    required this.onTap,
    this.onCopyAddress,
  });

  final AccountInfo account;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onCopyAddress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppTappable(
      onTap: onTap,
      child: Container(
        height: 40,
        decoration: BoxDecoration(
          color: selected ? colors.state.hover : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadii.small),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xxs),
          child: Row(
            children: [
              _SidebarAccountAvatar(
                profilePictureId: account.profilePictureId,
                hardwareSignerKind: account.hardwareSignerKind,
              ),
              const SizedBox(width: AppSpacing.s),
              Expanded(
                child: Text(
                  account.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.accent,
                  ),
                ),
              ),
              if (onCopyAddress != null)
                _SidebarCopyAddressButton(onTap: onCopyAddress)
              else if (selected)
                AppIcon(AppIcons.check, size: 16, color: colors.icon.regular),
            ],
          ),
        ),
      ),
    );
  }
}

/// Click target that also tracks hover, for the popover's pill buttons.
class _SidebarPopoverHoverTarget extends StatefulWidget {
  const _SidebarPopoverHoverTarget({
    required this.onTap,
    required this.builder,
  });

  final VoidCallback onTap;
  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<_SidebarPopoverHoverTarget> createState() =>
      _SidebarPopoverHoverTargetState();
}

class _SidebarPopoverHoverTargetState
    extends State<_SidebarPopoverHoverTarget> {
  bool _hovered = false;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: widget.builder(context, _hovered),
        ),
      ),
    );
  }
}

/// Sidebar sync status row. While syncing (and reduced-motion is off) a slow
/// shimmer band sweeps the muted-green label up to the full synced green and a
/// breathing glow pulses the indicator bar, so the row reads as "actively
/// working". Synced / failed / reduced-motion render static.
///
/// The desktop color policy is preserved: the indicator stays the sync-success
/// green while syncing (only failed differs); only the motion + glow are
/// added. (The mobile top-nav has the same effect with its own colors; the
/// small shimmer/motion helpers are intentionally duplicated rather than
/// shared so the two surfaces ship as independent changes.)
class _SidebarSyncStatus extends ConsumerStatefulWidget {
  const _SidebarSyncStatus({
    required this.sync,
    required this.networkPrivacy,
    this.shortCatchUp = false,
  });

  final SyncState sync;
  final NetworkPrivacyState networkPrivacy;
  final bool shortCatchUp;

  @override
  ConsumerState<_SidebarSyncStatus> createState() => _SidebarSyncStatusState();
}

class _SidebarSyncStatusState extends ConsumerState<_SidebarSyncStatus>
    with SingleTickerProviderStateMixin {
  static const _height = 32.0;
  static const _indicatorWidth = 5.0;
  static const _indicatorHeight = 32.0;
  static const _indicatorLeft = -AppSpacing.sm;
  static const _textLeft = AppSpacing.xs;

  AnimationController? _controller;

  AnimationController get _activeController {
    return _controller ??= AnimationController(
      vsync: this,
      duration: _SidebarSyncMotion.period,
    );
  }

  bool get _isSyncing =>
      SyncStatusLabel.from(
        context.l10n,
        widget.sync,
        networkPrivacy: widget.networkPrivacy,
        shortCatchUp: widget.shortCatchUp,
      ).kind ==
      SyncStatusKind.syncing;

  bool get _shouldAnimate {
    if (!_isSyncing) {
      return false;
    }
    return !(MediaQuery.maybeOf(context)?.disableAnimations ?? false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _SidebarSyncStatus oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation();
  }

  void _syncAnimation() {
    if (_shouldAnimate) {
      if (!_activeController.isAnimating) {
        _activeController.repeat();
      }
    } else {
      final controller = _controller;
      if (controller != null) {
        controller
          ..stop()
          ..value = 0;
      }
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final status = SyncStatusLabel.from(
      context.l10n,
      widget.sync,
      displayWholePercentage: ref.watch(syncDisplayWholePercentageProvider),
      networkPrivacy: widget.networkPrivacy,
      shortCatchUp: widget.shortCatchUp,
    );
    // A short catch-up keeps the synced look, block height included; the
    // height follows the scan.
    final showsHeight = switch (status.kind) {
      SyncStatusKind.synced => widget.sync.isSyncComplete,
      SyncStatusKind.catchingUp => true,
      SyncStatusKind.syncing ||
      SyncStatusKind.checkingBalance ||
      SyncStatusKind.partial ||
      SyncStatusKind.failed => false,
    };
    final syncedHeight = showsHeight && widget.sync.scannedHeight > 0
        ? widget.sync.scannedHeight
        : null;
    final label = status.kind == SyncStatusKind.synced
        ? context.l10n.syncSynced
        : status.label;
    final String semanticsLabel;
    if (syncedHeight == null) {
      semanticsLabel = status.kind == SyncStatusKind.synced
          ? context.l10n.syncSynced
          : status.semanticsLabel;
    } else {
      final height = formatGroupedInteger(syncedHeight);
      semanticsLabel = status.kind == SyncStatusKind.catchingUp
          ? context.l10n.syncCatchingUpAtBlock(height)
          : context.l10n.syncSyncedAtBlock(height);
    }
    final textColor = switch (status.kind) {
      SyncStatusKind.syncing ||
      SyncStatusKind.checkingBalance => colors.sync.textSyncing,
      SyncStatusKind.partial => colors.text.warning,
      SyncStatusKind.failed => colors.sync.textError,
      SyncStatusKind.synced || SyncStatusKind.catchingUp => colors.sync.text,
    };
    final indicatorColor = switch (status.kind) {
      SyncStatusKind.syncing ||
      SyncStatusKind.checkingBalance => colors.text.muted,
      SyncStatusKind.partial => colors.text.warning,
      SyncStatusKind.failed => colors.sync.lightError,
      SyncStatusKind.synced ||
      SyncStatusKind.catchingUp => colors.sync.lightSuccess,
    };

    final Widget body = _shouldAnimate
        ? AnimatedBuilder(
            animation: _activeController,
            builder: (context, _) {
              final t = _activeController.value;
              return _row(
                indicatorColor: indicatorColor,
                glow: _SidebarSyncMotion.glowFor(t),
                syncedHeight: syncedHeight,
                text: _SidebarSyncShimmerLabel(
                  key: const ValueKey('sidebar_sync_text'),
                  label: label,
                  baseColor: textColor,
                  highlightColor: colors.sync.lightSuccess,
                  progress: t,
                ),
              );
            },
          )
        : _row(
            indicatorColor: indicatorColor,
            glow: _SidebarSyncMotion.staticGlow,
            syncedHeight: syncedHeight,
            text: _SidebarSyncStaticLabel(
              label: label,
              tooltipMessage: status.semanticsLabel,
              showTooltipOnOverflow:
                  status.kind == SyncStatusKind.failed ||
                  status.kind == SyncStatusKind.partial,
              style: withTabularFigures(
                AppTypography.labelLarge,
              ).copyWith(color: textColor),
            ),
          );

    return SizedBox(
      width: double.infinity,
      height: _height,
      // The label stands in for the row's text (the visible label and the
      // block height) so it is announced once.
      child: Semantics(
        label: semanticsLabel,
        excludeSemantics: true,
        child: body,
      ),
    );
  }

  Widget _row({
    required Color indicatorColor,
    required ({double blur, double alpha})? glow,
    required int? syncedHeight,
    required Widget text,
  }) {
    final colors = context.colors;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: _indicatorLeft,
          top: (_height - _indicatorHeight) / 2,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: indicatorColor,
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(AppRadii.full),
              ),
              boxShadow: glow == null
                  ? null
                  : [
                      BoxShadow(
                        color: indicatorColor.withValues(alpha: glow.alpha),
                        blurRadius: glow.blur,
                      ),
                    ],
            ),
            child: const SizedBox(
              key: ValueKey('sidebar_sync_indicator'),
              width: _indicatorWidth,
              height: _indicatorHeight,
            ),
          ),
        ),
        Positioned(
          left: _textLeft,
          right: AppSpacing.xs,
          top: 0,
          bottom: 0,
          child: Row(
            children: [
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: text),
              ),
              if (syncedHeight != null) ...[
                const SizedBox(width: AppSpacing.s),
                Text(
                  formatGroupedInteger(syncedHeight),
                  key: const ValueKey('sidebar_sync_height'),
                  maxLines: 1,
                  style: AppTypography.labelSmall.copyWith(
                    color: colors.text.accent,
                  ),
                ),
                const SizedBox(width: AppSpacing.xxs),
                AppIcon(
                  AppIcons.block,
                  key: const ValueKey('sidebar_sync_block_icon'),
                  size: AppIconSize.medium,
                  color: colors.text.accent,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SidebarSyncStaticLabel extends StatelessWidget {
  const _SidebarSyncStaticLabel({
    required this.label,
    required this.tooltipMessage,
    required this.showTooltipOnOverflow,
    required this.style,
  });

  final String label;
  final String tooltipMessage;
  final bool showTooltipOnOverflow;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    Widget labelText() => Text(
      label,
      key: const ValueKey('sidebar_sync_text'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
    );

    if (!showTooltipOnOverflow) return labelText();

    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.maxWidth.isFinite) return labelText();

        final painter = TextPainter(
          text: TextSpan(
            text: label,
            style: withLocaleFontFallback(context, style),
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          ellipsis: '...',
          maxLines: 1,
        )..layout(maxWidth: constraints.maxWidth);

        final text = labelText();
        if (!painter.didExceedMaxLines) return text;

        return AppTooltip(
          message: tooltipMessage,
          excludeFromSemantics: true,
          child: text,
        );
      },
    );
  }
}

/// Subtle/slow motion constants for the sidebar syncing affordance. One full
/// glow breath and one shimmer sweep per [period]. (Mirrors the mobile
/// top-nav values; duplicated to keep the two surfaces independent.)
abstract final class _SidebarSyncMotion {
  static const period = Duration(milliseconds: 1400);

  /// Half-width of the shimmer highlight band as a gradient-stop fraction.
  static const _bandHalf = 0.18;

  /// Indicator glow breathing range (shadow blur radius + alpha). Kept gentle
  /// so the syncing glow stays calm rather than vibrant.
  static const _minGlowBlur = 8.0;
  static const _maxGlowBlur = 13.0;
  static const _minGlowAlpha = 0.2;
  static const _maxGlowAlpha = 0.45;

  /// Static indicator glow used for synced, failed, and reduced-motion states.
  static const staticGlow = (blur: 12.0, alpha: 0.6);

  /// 0 to 1 to 0 once per [period].
  static double _breath(double t) => (1 - math.cos(2 * math.pi * t)) / 2;

  static ({double blur, double alpha}) glowFor(double t) {
    final e = _breath(t);
    return (
      blur: _lerp(_minGlowBlur, _maxGlowBlur, e),
      alpha: _lerp(_minGlowAlpha, _maxGlowAlpha, e),
    );
  }

  static double _lerp(double a, double b, double t) => a + (b - a) * t;
}

/// The sidebar sync label with a highlight band sweeping across it. A
/// [ShaderMask] (`srcIn`) replaces the glyph pixels with a horizontal
/// `base / highlight / base` gradient; sliding the gradient's mapping rect by
/// [progress] travels the band left to right. The band fully exits both edges
/// (pure [baseColor]) at the loop ends, so the repeat is seamless.
class _SidebarSyncShimmerLabel extends StatelessWidget {
  const _SidebarSyncShimmerLabel({
    required this.label,
    required this.baseColor,
    required this.highlightColor,
    required this.progress,
    super.key,
  });

  final String label;
  final Color baseColor;
  final Color highlightColor;
  final double progress;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) {
        final shift = (progress * 2 - 1) * bounds.width;
        final rect = Rect.fromLTWH(
          bounds.left + shift,
          bounds.top,
          bounds.width,
          bounds.height,
        );
        return LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [baseColor, highlightColor, baseColor],
          stops: const [
            0.5 - _SidebarSyncMotion._bandHalf,
            0.5,
            0.5 + _SidebarSyncMotion._bandHalf,
          ],
          tileMode: TileMode.clamp,
        ).createShader(rect);
      },
      // Solid color so `srcIn` keeps the gradient over the full glyph.
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: withTabularFigures(
          AppTypography.labelLarge,
        ).copyWith(color: const Color(0xFFFFFFFF)),
      ),
    );
  }
}
