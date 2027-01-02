import '../widgets/home_balance_breakdown.dart';
import '../widgets/home_pool_action_label.dart';
import '../widgets/home_card_inset.dart';
import '../widgets/home_nu8_background.dart';
import '../../../providers/post_quantum_activation_provider.dart';
import '../widgets/home_keystone_address_setup.dart';
import '../../migration/models/pool_crossing.dart';
import '../../migration/widgets/pool_migration_home_cta.dart';
import '../widgets/post_quantum_home.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
// ignore_for_file: unused_element, unused_field

import '../../../core/l10n/l10n.dart';
import '../providers/home_activity_state.dart';
import '../providers/home_initialization_provider.dart';
import '../widgets/home_activity_skeleton.dart';
import '../../activity/widgets/deferred_gift_card_recovery.dart';
import '../../activity/widgets/private_check_notice.dart';
import '../../activity/transaction_completeness.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart'
    show CircularProgressIndicator, Colors, Tooltip;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../app_bootstrap.dart';
import '../../../core/config/network_config.dart';
import '../../../core/config/swap_feature_config.dart';
import '../../../core/formatting/sync_status_label.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_desktop_backdrop_shell.dart';
import '../../../core/layout/app_layout.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/enhance_pir_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_display_progress_provider.dart';
import '../../../providers/network_privacy_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../providers/wallet_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../activity/activity_feed_sections.dart';
import '../../activity/gift_card_activity_index.dart';
import '../../activity/activity_eta_provider.dart';
import '../../activity/consolidation_activity.dart';
import '../../activity/activity_row_mapper.dart';
import '../../activity/models/activity_row_data.dart';
import '../../activity/widgets/hybrid_activity_tag.dart';
import '../../activity/screens/activity_transaction_status_screen.dart';
import '../../activity/swap_activity_row_items_provider.dart';
import '../../activity/swap_activity_row_mapper.dart';
import '../../migration/providers/ironwood_migration_announcement_provider.dart';
import '../../swap/models/swap_activity_navigation.dart';
import '../../swap/models/swap_fiat_value_formatting.dart';
import '../../swap/providers/swap_activity_tracker.dart';
import '../../swap/providers/swap_payout_discovery_provider.dart';
import '../widgets/desktop_home_setup_carousel.dart';
import '../widgets/nu9_preparation_card.dart';
import '../../swap/providers/swap_state_provider.dart';
import '../services/home_displayed_balance.dart';
import '../services/transparent_balance_display.dart';
import '../services/transparent_shielding_service.dart';
import '../widgets/keystone_shield_signing_overlay.dart';
import '../widgets/ledger_shield_signing_overlay.dart';
import '../../activity/private_details_marked_provider.dart';

const _shieldErrorTooltipIconSize = 14.0;
const _shieldErrorTooltipGap = AppSpacing.xxs;
const _ironwoodMigrationIllustrationAsset =
    'assets/illustrations/desktop/ironwood_migration_illustration.webp';
const _ironwoodMigrationCtaBackgroundColor = Color(0xFF1B1F1F);
const _ironwoodMigrationCtaBorderColor = Color(0x12FFFFFF);
const _homeDesktopActivationShortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
};

final homeMigrationCtaPulseMotionEnabledProvider = Provider<bool>((_) => true);

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _isShieldingBalance = false;
  HardwareSignerKind? _shieldHardwareSignerKind;
  String? _shieldBalanceError;
  String? _shieldBalanceErrorDetail;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(appLayoutProvider.notifier).setMode(AppLayoutMode.large);
    });
  }

  String _formatZec(BigInt zatoshi) {
    return ZecAmount.fromZatoshi(zatoshi).compactBalance.amountText;
  }

  String? _formatFiatBalance(
    BigInt zatoshi, {
    required double? zecUsdUnitPrice,
    required bool privacyModeEnabled,
  }) {
    if (zatoshi <= BigInt.zero ||
        zecUsdUnitPrice == null ||
        !zecUsdUnitPrice.isFinite ||
        zecUsdUnitPrice <= 0) {
      return null;
    }
    if (privacyModeEnabled) return fixedPrivacyMask();

    final zec = zatoshi.toDouble() / zatoshiPerZec.toDouble();
    if (!zec.isFinite || zec <= 0) return null;
    return swapFormatCompactFiatValue(zec * zecUsdUnitPrice);
  }

  void _dismissShieldBalanceError() {
    setState(() {
      _shieldBalanceError = null;
      _shieldBalanceErrorDetail = null;
    });
  }

  Future<void> _shieldTransparentBalance() async {
    if (_isShieldingBalance) return;

    late final String accountUuid;
    try {
      accountUuid = activeShieldingAccountUuid(ref);
    } catch (_) {
      setState(() {
        _shieldBalanceError = context.l10n.commonNoActiveAccountSentence;
      });
      return;
    }

    final refusal = ref.read(
      signerRefusalProvider((
        accountUuid,
        SignerCapability.transparentShielding,
      )),
    );
    if (refusal != null) {
      showAppToast(context, refusal.text(context.l10n));
      return;
    }

    final accountNotifier = ref.read(accountProvider.notifier);
    final vault =
        accountNotifier.hardwareSignerKindForAccount(accountUuid) ==
        HardwareSignerKind.vault;
    if (!vault && accountNotifier.isHardwareAccount(accountUuid)) {
      setState(() {
        _shieldHardwareSignerKind = accountNotifier
            .hardwareSignerKindForAccount(accountUuid);
        _shieldBalanceError = null;
        _shieldBalanceErrorDetail = null;
      });
      return;
    }

    setState(() {
      _isShieldingBalance = true;
      _shieldBalanceError = null;
      _shieldBalanceErrorDetail = null;
    });

    try {
      if (vault) {
        final notice = await shieldTransparentVaultBalance(ref, accountUuid);
        if (mounted && notice != null) {
          setState(() => _shieldBalanceError = notice);
        }
        return;
      }
      final result = await shieldTransparentSoftwareBalance(
        ref: ref,
        accountUuid: accountUuid,
        logContext: 'HomeScreen',
      );
      if (!mounted) return;
      final broadcastStatusMessage = shieldBalanceBroadcastStatusMessage(
        context.l10n,
        result,
      );
      if (broadcastStatusMessage != null) {
        setState(() {
          _shieldBalanceError = broadcastStatusMessage;
          _shieldBalanceErrorDetail = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _shieldBalanceError = friendlyShieldBalanceError(context.l10n, e);
        _shieldBalanceErrorDetail = shieldBalanceErrorDetails(e);
      });
    } finally {
      if (mounted) {
        setState(() {
          _isShieldingBalance = false;
        });
      }
    }
  }

  void _closeHardwareShieldSigning() {
    setState(() {
      _shieldHardwareSignerKind = null;
    });
  }

  Future<void> _openIronwoodMigrationFromHomeCta(
    IronwoodHomeMigrationCtaState cta,
  ) async {
    final target = _ironwoodMigrationTargetForCta(cta);
    if (target == null) return;

    try {
      context.go(target);
    } catch (e) {
      log('HomeScreen: migration route is not available yet: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final walletAsync = ref.watch(walletProvider);
    final bootstrap = ref.watch(appBootstrapProvider);
    final syncAsync = ref.watch(syncProvider);
    final activeAccountUuid = ref.watch(
      accountProvider.select((value) => value.value?.activeAccountUuid),
    );
    final syncState = syncAsync.value;
    final sync = (syncState ?? SyncState()).scopedToAccount(activeAccountUuid);
    final hasActivitySyncData = sync.hasRecentTransactionsData;
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final ironwoodHomeMigrationCta = ref.watch(
      ironwoodHomeMigrationPresentationProvider,
    );
    final isMigrationRequired =
        ironwoodHomeMigrationCta.mode == IronwoodHomeMigrationCtaMode.start;
    final balancePresentation = ref.watch(
      ironwoodHomeBalancePresentationProvider,
    );
    final showsIronwoodOnlyBalance =
        balancePresentation == IronwoodHomeBalancePresentationMode.ironwoodOnly;
    // Shared with the sidebar, which shows this same number.
    final displayedShieldedBalance = homeDisplayedBalance(
      sync,
      ironwoodOnly: showsIronwoodOnlyBalance,
    );
    final migratingBalance = sync.displayOrchardHoldingsBalance;
    final waitingForMigrationConfirmation =
        migratingBalance == BigInt.zero &&
        isIronwoodMigrationWaitingForConfirmation(
          ironwoodHomeMigrationCta.status,
        );
    final zecUsdUnitPrice = ref.watch(zecHomeUsdUnitPriceProvider);
    final shieldedFiatBalanceText = _formatFiatBalance(
      displayedShieldedBalance,
      zecUsdUnitPrice: zecUsdUnitPrice,
      privacyModeEnabled: privacyModeEnabled,
    );
    final priceChange24hPct = ref.watch(zecPriceChange24hPctProvider);
    final transparentBalance = TransparentBalanceDisplay.of(sync);
    // A kept Vault shield can lock every UTXO a new shield would plan.
    final keptVaultShield = ref.watch(
      vaultShieldRetryProvider.select(
        (accounts) => accounts.contains(activeAccountUuid),
      ),
    );
    final canShieldTransparentBalance =
        (sync.canShieldTransparentBalance || keptVaultShield) &&
        !isMigrationRequired;
    final isImportingForBackground = ref
        .watch(homeInitializationPresentationProvider)
        .showImporting;
    final isDark = context.appTheme == AppThemeData.dark;
    final backgroundAsset = isImportingForBackground
        ? 'assets/illustrations/home_importing_background.webp'
        : 'assets/illustrations/desktop/' // l10n-ignore: asset path
              'home_default_background_${isDark ? 'dark' : 'light'}.webp';
    return AppDesktopBackdropShell(
      background:
          !isImportingForBackground && ref.watch(postQuantumActiveProvider)
          ? const HomeNu8Background()
          : _HomeFullPageBackground(assetName: backgroundAsset),
      sidebar: const AppMainSidebar(),
      pane: Stack(
        fit: StackFit.expand,
        children: [
          SizedBox.expand(
            child: walletAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(
                child: Text(
                  context.l10n.homeLoadFailed('$err'),
                  style: AppTypography.bodyMedium.copyWith(
                    color: context.colors.text.warning,
                  ),
                ),
              ),
              data: (_) => _HomePane(
                sync: sync,
                hasActivitySyncData: hasActivitySyncData,
                passwordRotationRecoveryFailed:
                    bootstrap.passwordRotationRecoveryFailed,
                privacyModeEnabled: privacyModeEnabled,
                showsIronwoodOnlyBalance: showsIronwoodOnlyBalance,
                shieldedBalanceText: _formatZec(displayedShieldedBalance),
                shieldedFiatBalanceText: shieldedFiatBalanceText,
                priceChange24hPct: priceChange24hPct,
                migratingBalanceText: formatZecAmount(migratingBalance),
                waitingForMigrationConfirmation:
                    waitingForMigrationConfirmation,
                transparentBalanceText: transparentBalance.textWithTicker(
                  context.l10n,
                  _formatZec,
                ),
                transparentBalanceHint: transparentBalance.hint(context.l10n),
                hasTransparentBalance: transparentBalance.visible,
                swapWarning: sync.swapRecoveryFailed,
                canShieldBalance: canShieldTransparentBalance,
                isShieldingBalance: _isShieldingBalance,
                shieldBalanceError: _shieldBalanceError,
                shieldBalanceErrorDetail: _shieldBalanceErrorDetail,
                onTogglePrivacyMode: () =>
                    ref.read(privacyModeProvider.notifier).toggle(),
                onShieldBalancePressed: isMigrationRequired
                    ? () {}
                    : () => unawaited(_shieldTransparentBalance()),
                onDismissShieldBalanceError: _dismissShieldBalanceError,
                onRetrySync: () => ref.read(syncProvider.notifier).startSync(),
                ironwoodMigrationCta: ironwoodHomeMigrationCta,
                onIronwoodMigrationCta: () => unawaited(
                  _openIronwoodMigrationFromHomeCta(ironwoodHomeMigrationCta),
                ),
              ),
            ),
          ),
          if (_shieldHardwareSignerKind == HardwareSignerKind.keystone)
            KeystoneShieldSigningOverlay(
              onCancel: _closeHardwareShieldSigning,
              onComplete: _closeHardwareShieldSigning,
            ),
          if (_shieldHardwareSignerKind == HardwareSignerKind.ledger)
            LedgerShieldSigningOverlay(
              onCancel: _closeHardwareShieldSigning,
              onComplete: _closeHardwareShieldSigning,
            ),
        ],
      ),
    );
  }
}

String? _ironwoodMigrationTargetForCta(IronwoodHomeMigrationCtaState cta) {
  return switch (cta.mode) {
    IronwoodHomeMigrationCtaMode.start => '/migration/prepare',
    IronwoodHomeMigrationCtaMode.resume ||
    IronwoodHomeMigrationCtaMode.stopped => '/migration/private/status',
    IronwoodHomeMigrationCtaMode.hidden => null,
  };
}

class _HomePane extends ConsumerStatefulWidget {
  const _HomePane({
    required this.sync,
    required this.hasActivitySyncData,
    required this.passwordRotationRecoveryFailed,
    required this.privacyModeEnabled,
    required this.showsIronwoodOnlyBalance,
    required this.shieldedBalanceText,
    required this.shieldedFiatBalanceText,
    required this.priceChange24hPct,
    required this.migratingBalanceText,
    required this.waitingForMigrationConfirmation,
    required this.transparentBalanceText,
    this.transparentBalanceHint,
    required this.hasTransparentBalance,
    required this.swapWarning,
    required this.canShieldBalance,
    required this.isShieldingBalance,
    required this.shieldBalanceError,
    required this.shieldBalanceErrorDetail,
    required this.onTogglePrivacyMode,
    required this.onShieldBalancePressed,
    required this.onDismissShieldBalanceError,
    required this.onRetrySync,
    required this.ironwoodMigrationCta,
    required this.onIronwoodMigrationCta,
  });

  final SyncState sync;
  final bool hasActivitySyncData;
  final bool passwordRotationRecoveryFailed;
  final bool privacyModeEnabled;
  final bool showsIronwoodOnlyBalance;
  final String shieldedBalanceText;
  final String? shieldedFiatBalanceText;
  final double? priceChange24hPct;
  final String migratingBalanceText;
  final bool waitingForMigrationConfirmation;
  final String transparentBalanceText;

  /// Why private transparent recovery stopped, shown on the transparent row.
  final String? transparentBalanceHint;
  final bool hasTransparentBalance;
  final bool swapWarning;
  final bool canShieldBalance;
  final bool isShieldingBalance;
  final String? shieldBalanceError;
  final String? shieldBalanceErrorDetail;
  final VoidCallback onTogglePrivacyMode;
  final VoidCallback onShieldBalancePressed;
  final VoidCallback onDismissShieldBalanceError;
  final VoidCallback onRetrySync;
  final IronwoodHomeMigrationCtaState ironwoodMigrationCta;
  final VoidCallback onIronwoodMigrationCta;

  @override
  ConsumerState<_HomePane> createState() => _HomePaneState();
}

class _HomePaneState extends ConsumerState<_HomePane> {
  static const _recentActivityLimit = 5;

  Timer? _swapActivityRefreshTimer;
  String? _swapActivityRefreshAccountUuid;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncSwapActivityStatusRefresh();
    });
  }

  @override
  void dispose() {
    _swapActivityRefreshTimer?.cancel();
    super.dispose();
  }

  void _syncSwapActivityStatusRefresh() {
    if (!ref.read(swapFeatureEnabledProvider)) {
      _swapActivityRefreshTimer?.cancel();
      _swapActivityRefreshAccountUuid = null;
      return;
    }
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == _swapActivityRefreshAccountUuid &&
        _swapActivityRefreshTimer?.isActive == true) {
      return;
    }
    _swapActivityRefreshTimer?.cancel();
    _swapActivityRefreshAccountUuid = accountUuid;
    if (accountUuid == null || accountUuid.trim().isEmpty) return;

    unawaited(_refreshSwapActivityStatus(accountUuid));
    _swapActivityRefreshTimer = Timer.periodic(
      swapActivityStatusRefreshInterval,
      (_) => unawaited(_refreshSwapActivityStatus(accountUuid)),
    );
  }

  Future<void> _refreshSwapActivityStatus(
    String accountUuid, {
    bool force = false,
  }) {
    return ref
        .read(swapActivityStatusRefresherProvider)
        .refreshOpenActivities(accountUuid: accountUuid, force: force);
  }

  Future<void> _openPay() async {
    final accountUuid = ref
        .read(accountProvider)
        .value
        ?.activeAccountUuid
        ?.trim();
    if (accountUuid == null || accountUuid.isEmpty) return;

    final router = GoRouter.of(context);
    final swapNotifier = ref.read(swapStateProvider.notifier);
    final selectedAssetFuture = swapNotifier.resolvePaySelectedAssetForEntry(
      accountUuid: accountUuid,
    );
    final selectedAsset = await selectedAssetFuture;
    if (!mounted ||
        selectedAsset == null ||
        router.routerDelegate.currentConfiguration.uri.path != '/home') {
      return;
    }
    final prepared = swapNotifier.preparePayFromShieldedZec(
      preferredAsset: selectedAsset,
      expectedAccountUuid: accountUuid,
    );
    if (!prepared) return;
    router.push(
      '/pay',
      extra: const PayComposerNavigationArgs(preservePreparedComposer: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<AccountState>>(accountProvider, (previous, next) {
      if (previous?.value?.activeAccountUuid != next.value?.activeAccountUuid) {
        _syncSwapActivityStatusRefresh();
      }
    });

    final notice = _noticeData();
    final shownActivity = _recentActivity(context);
    final rows = [for (final entry in shownActivity) entry.row()];
    // Home's rows never label incomplete details, so only the notice shows.
    // It speaks only for the rows Home shows.
    final privateCheck = widget.hasActivitySyncData
        ? privateCheckNotice(
            [for (final entry in shownActivity) ?entry.transaction],
            privateQueriesEnabled: ref.watch(enhancePirProvider),
            stop: widget.sync.transparentStop,
            rowsLabelled: false,
          )
        : null;
    final accountState = ref.watch(accountProvider).value;
    final activeAccountUuid = accountState?.activeAccountUuid;
    String? activeAccountName;
    if (activeAccountUuid != null) {
      for (final account in accountState?.accounts ?? const <AccountInfo>[]) {
        if (account.uuid == activeAccountUuid) {
          activeAccountName = account.name;
          break;
        }
      }
    }
    final initialPresentation = ref.watch(
      homeInitializationPresentationProvider,
    );
    final isImporting = initialPresentation.showImporting;
    final hasBalance =
        homeDisplayedBalance(
              widget.sync,
              ironwoodOnly: widget.showsIronwoodOnlyBalance,
            ) >
            BigInt.zero ||
        (!widget.showsIronwoodOnlyBalance &&
            widget.sync.displayTotalBalance > BigInt.zero) ||
        PoolCrossing.holdsFunds(widget.sync);
    final hasVaultBalance =
        (homeQuantumSafeTotal(ref) ?? BigInt.zero) > BigInt.zero;
    final sendFromVault = homeSendsFromVault(ref, widget.sync);
    final swapFeatureEnabled = ref.watch(swapFeatureEnabledProvider);
    final migrationInProgress =
        widget.ironwoodMigrationCta.mode == IronwoodHomeMigrationCtaMode.resume;
    final payAvailable =
        swapFeatureEnabled &&
        (!migrationInProgress || widget.sync.ironwoodBalance > BigInt.zero);
    final animateMigrationCta = ref.watch(
      homeMigrationCtaPulseMotionEnabledProvider,
    );

    final activityState =
        initialPresentation.activityUnavailable && rows.isEmpty
        ? HomeActivityState.unavailable
        : homeActivityState(
            accountUuid: activeAccountUuid,
            sync: widget.sync,
            hasRows: rows.isNotEmpty,
            localSources: [
              if (activeAccountUuid != null) ...[
                ref.watch(giftCardActivityIndexProvider(activeAccountUuid)),
                if (swapFeatureEnabled)
                  ref.watch(swapActivityRowItemsProvider(activeAccountUuid)),
              ],
            ],
          );

    final poolMigrationCtas = watchPoolMigrationHomeCtas(ref, context.l10n);
    final content = _HomeDesktopPane(
      preparationCard:
          !isImporting &&
              !widget.ironwoodMigrationCta.visible &&
              !poolMigrationCtas.any((cta) => cta.blocksNu9Preparation)
          ? watchNu9PreparationCard(context, ref)
          : null,
      hasSetupReminders: ref.watch(showDesktopHomeSetupCarouselProvider),
      isImporting: isImporting,
      importingAccountName: activeAccountName,
      hasBalance: hasBalance,
      hasVaultBalance: hasVaultBalance,
      balanceIsAvailable: widget.sync.hasDisplayBalance,
      showsIronwoodOnlyBalance: widget.showsIronwoodOnlyBalance,
      shieldedBalanceText: widget.shieldedBalanceText,
      shieldedFiatBalanceText: widget.shieldedFiatBalanceText,
      priceChange24hPct: widget.priceChange24hPct,
      migratingBalanceText: widget.migratingBalanceText,
      waitingForMigrationConfirmation: widget.waitingForMigrationConfirmation,
      transparentBalanceText: widget.transparentBalanceText,
      transparentBalanceHint: widget.transparentBalanceHint,
      hasTransparentBalance: widget.hasTransparentBalance,
      swapWarning: widget.swapWarning,
      canShieldBalance: widget.canShieldBalance,
      isShieldingBalance: widget.isShieldingBalance,
      privacyModeEnabled: widget.privacyModeEnabled,
      activityRows: rows,
      privateCheckNotice: privateCheck,
      isActivityLoading: activityState == HomeActivityState.loading,
      isActivityUnavailable: activityState == HomeActivityState.unavailable,
      notice: notice,
      onTogglePrivacyMode: widget.onTogglePrivacyMode,
      onShieldBalancePressed: widget.onShieldBalancePressed,
      onSend: () => context.push(
        '/send',
        extra: sendFromVault ? vaultSendPrefill(context) : null,
      ),
      onReceive: () => context.push('/receive'),
      onPay: payAvailable ? _openPay : null,
      onActivity: () => context.push('/activity'),
      ironwoodMigrationCta: widget.ironwoodMigrationCta,
      poolMigrationCtas: poolMigrationCtas,
      animateMigrationCta: animateMigrationCta,
      onIronwoodMigrationCta: widget.onIronwoodMigrationCta,
    );
    return DeferredGiftCardRecovery(
      accountUuid: activeAccountUuid,
      ready:
          activityState == HomeActivityState.rows ||
          activityState == HomeActivityState.empty,
      child: content,
    );
  }

  _HomeNoticeData? _noticeData() {
    if (widget.passwordRotationRecoveryFailed) {
      return _HomeNoticeData(
        iconName: AppIcons.warning,
        message: context.l10n.homePasswordChangeUnverified,
        actionLabel: context.l10n.navSettings,
        onTap: () => context.push('/settings'),
      );
    }
    if (widget.shieldBalanceError != null) {
      return _HomeNoticeData(
        iconName: AppIcons.warning,
        message: widget.shieldBalanceError!,
        detailMessage: widget.shieldBalanceErrorDetail,
        actionLabel: context.l10n.homeDismiss,
        onTap: widget.onDismissShieldBalanceError,
      );
    }
    final syncFailure = widget.sync.failure;
    if (syncFailure != null) {
      return _HomeNoticeData(
        iconName: AppIcons.warning,
        message: syncFailure.userMessage(context.l10n),
        actionLabel: syncFailure.actionLabel(context.l10n),
        onTap: syncFailure.showSettingsAction
            ? () => context.push(syncFailure.settingsRoute!)
            : syncFailure.retriesTorRoute &&
                  ref.watch(networkPrivacyProvider).torRouteRetained
            // A sync restart against a failed Tor route fails again at once,
            // so retry the bootstrap instead; once Tor is off, or being
            // turned off, the failure is stale and a sync restart is right.
            ? () => unawaited(ref.read(networkPrivacyProvider.notifier).retry())
            : widget.onRetrySync,
      );
    }
    return null;
  }

  /// The newest entries, which Home shows, before their rows are built.
  List<_HomeActivityEntry> _recentActivity(BuildContext context) {
    final accountUuid = ref.watch(accountProvider).value?.activeAccountUuid;
    final giftCardActivityIndex = accountUuid == null
        ? GiftCardActivityIndex.empty
        : ref.watch(giftCardActivityIndexProvider(accountUuid)).value ??
              GiftCardActivityIndex.empty;
    final swapFeatureEnabled = ref.watch(swapFeatureEnabledProvider);
    final swapItems = accountUuid == null || !swapFeatureEnabled
        ? const <SwapActivityRowItem>[]
        : ref.watch(swapActivityRowItemsProvider(accountUuid)).value ??
              const <SwapActivityRowItem>[];
    // Suppress standalone tx rows that a swap row already represents, with
    // the same matching the Activity screen uses. Home's compact rows render
    // no children, so only the suppression set is consumed here.
    final absorption = !widget.hasActivitySyncData
        ? SwapActivityLegAbsorption.empty
        : matchSwapActivityLegAbsorption(
            swapItems: swapItems,
            transactions: widget.sync.recentTransactions,
          );
    final entries = <_HomeActivityEntry>[
      for (final tx in giftCardActivityIndex.withPendingClaims(
        widget.hasActivitySyncData ? widget.sync.recentTransactions : const [],
      ))
        if (!absorption.absorbs(tx))
          _homeTransactionActivityEntry(
            context,
            tx,
            giftCardActivityIndex.metadataFor(
              tx,
              transactions: widget.hasActivitySyncData
                  ? widget.sync.recentTransactions
                  : const [],
            ),
          ),
      for (final item in swapItems)
        _HomeActivityEntry(
          timestamp: item.activityTimestamp,
          row: () => buildSwapActivityRow(
            context: context,
            item: item,
            privacyModeEnabled: widget.privacyModeEnabled,
            onTap: () => _openSwapStatus(item.intentId),
            findingPayout: watchSwapFindingPayout(
              ref,
              accountUuid: accountUuid,
              awaitingTxids: item.payoutAwaitingDiscovery,
            ),
          ),
        ),
    ]..sort(_compareHomeActivityEntries);
    return entries.take(_recentActivityLimit).toList(growable: false);
  }

  _HomeActivityEntry _homeTransactionActivityEntry(
    BuildContext context,
    rust_sync.TransactionInfo transaction,
    GiftCardActivityMetadata? giftCard,
  ) {
    return _HomeActivityEntry(
      transaction: transaction,
      timestamp:
          giftCard?.activityTimestamp ??
          transactionActivityTimestamp(transaction),
      row: () => buildTransactionActivityRow(
        consolidation: ConsolidationActivity.watch(ref, transaction),
        homeStyle: true,
        context: context,
        transaction: transaction,
        privateQueriesEnabled: ref.watch(privateDetailsMarkedProvider),
        showPendingEstimate: !ref
            .watch(activityEtaExcludedTxidsProvider)
            .contains(activityTxidKey(transaction.txidHex)),
        pendingEta: activityEtaFor(
          transaction: transaction,
          labels: ref.watch(activityEtaLabelsProvider),
          giftCard: giftCard,
        ),
        pendingFallbackLabel: ref
            .watch(activityPendingFallbackLabelProvider)
            .text(context.l10n),
        giftCardKind: giftCard?.kind,
        giftCardAmountZatoshi: giftCard?.amountZatoshi,
        giftCardBatchCount: giftCard?.batchCount,
        giftCardClaimInFlight: giftCard?.isClaimInFlight ?? false,
        giftCardStableId: giftCard?.stableId,
        giftCardActivityTimestamp: giftCard?.activityTimestamp,
        giftCardDisplayPool: giftCard?.displayPool,
        privacyModeEnabled: widget.privacyModeEnabled,
        onTap: () => _openTransactionStatus(transaction, giftCard: giftCard),
      ),
    );
  }

  void _openTransactionStatus(
    rust_sync.TransactionInfo transaction, {
    GiftCardActivityMetadata? giftCard,
  }) {
    _pushTransactionStatus(transaction, giftCard: giftCard);
  }

  void _openSwapStatus(String intentId) {
    context.push(
      swapActivityDetailUri(
        intentId: intentId,
        returnTarget: SwapActivityReturnTarget.home,
      ).toString(),
    );
  }

  void _pushTransactionStatus(
    rust_sync.TransactionInfo transaction, {
    GiftCardActivityMetadata? giftCard,
  }) {
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;
    context.push(
      Uri(
        path: '/activity/tx/${transaction.txidHex}',
        queryParameters: {'kind': transaction.txKind},
      ).toString(),
      extra: ActivityTransactionStatusArgs(
        txidHex: transaction.txidHex,
        txKind: transaction.txKind,
        initialTransaction: transaction,
        sourceAccountUuid: accountUuid,
        giftCard: giftCard,
      ),
    );
  }
}

class _HomeActivityEntry {
  const _HomeActivityEntry({
    required this.timestamp,
    required this.row,
    this.transaction,
  });

  final DateTime? timestamp;

  /// The transaction a row shows, if it shows one.
  final rust_sync.TransactionInfo? transaction;

  /// Builds the row, which Home does only for the entries it shows, so a swap
  /// it doesn't show starts no payout check.
  final ActivityRowData Function() row;
}

class _HomeFullPageBackground extends StatelessWidget {
  const _HomeFullPageBackground({required this.assetName});

  final String assetName;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      assetName,
      key: const ValueKey('home_full_page_background'),
      fit: BoxFit.cover,
      alignment: Alignment.topCenter,
    );
  }
}

int _compareHomeActivityEntries(_HomeActivityEntry a, _HomeActivityEntry b) {
  final aTime = a.timestamp;
  final bTime = b.timestamp;
  if (aTime == null && bTime == null) return 0;
  if (aTime == null) return 1;
  if (bTime == null) return -1;
  return bTime.compareTo(aTime);
}

/// Offers [hint] as [child]'s tooltip, when there is one.
Widget _withHint(String? hint, Widget child) => hint == null
    ? child
    : AppTooltip(
        key: const ValueKey('home_transparent_balance_hint'),
        message: hint,
        child: child,
      );

class _HomeTransparentBalanceStrip extends StatelessWidget {
  const _HomeTransparentBalanceStrip({
    required this.balanceText,
    this.balanceHint,
    required this.canShieldBalance,
    required this.showShieldBalanceAction,
    required this.isShieldingBalance,
    required this.privacyModeEnabled,
    required this.shieldBalanceContentColor,
    required this.shieldBalanceHovered,
    required this.onShieldBalancePressed,
    required this.onShieldBalanceHoverChanged,
    super.key,
  });

  final String balanceText;

  /// Why private recovery stopped, offered as the balance text's tooltip.
  final String? balanceHint;
  final bool canShieldBalance;
  final bool showShieldBalanceAction;
  final bool isShieldingBalance;
  final bool privacyModeEnabled;
  final Color shieldBalanceContentColor;
  final bool shieldBalanceHovered;
  final VoidCallback onShieldBalancePressed;
  final ValueChanged<bool> onShieldBalanceHoverChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final displayedBalance = hideAmountIfPrivacyMode(
      balanceText,
      privacyModeEnabled: privacyModeEnabled,
    );
    final canHoverShieldBalance = canShieldBalance && !isShieldingBalance;

    // Figma "Home Shield Balance" (4731:64262/64704): a 46px tray exposed on
    // the card's ground shelf — 16/8 padding, muted primary text on the left,
    // space-between to the shield action.
    return SizedBox(
      height: 52,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.xs,
        ),
        child: Row(
          children: [
            Expanded(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(
                    balanceHint == null
                        ? AppIcons.transparentBalance
                        : AppIcons.warning,
                    size: 20,
                    color: balanceHint == null
                        ? colors.text.primary
                        : colors.text.warning,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: _withHint(
                      balanceHint,
                      Text(
                        context.l10n.homeTransparentBalance(displayedBalance),
                        key: const ValueKey('home_transparent_balance_text'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelLarge.copyWith(
                          color: colors.text.primary,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (showShieldBalanceAction) ...[
              MouseRegion(
                cursor: canHoverShieldBalance
                    ? SystemMouseCursors.click
                    : SystemMouseCursors.basic,
                onEnter: canHoverShieldBalance
                    ? (_) => onShieldBalanceHoverChanged(true)
                    : null,
                onExit: canHoverShieldBalance
                    ? (_) => onShieldBalanceHoverChanged(false)
                    : null,
                child: _HomeShieldBalanceButton(
                  enabled: canShieldBalance,
                  isLoading: isShieldingBalance,
                  contentColor: shieldBalanceContentColor,
                  hovered: shieldBalanceHovered,
                  onPressed: onShieldBalancePressed,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HomeShieldBalanceButton extends StatelessWidget {
  const _HomeShieldBalanceButton({
    required this.enabled,
    required this.isLoading,
    required this.contentColor,
    required this.hovered,
    required this.onPressed,
  });

  final bool enabled;
  final bool isLoading;
  final Color contentColor;
  final bool hovered;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isInteractive = enabled && !isLoading;

    return Semantics(
      key: const ValueKey('home_shield_balance_button'),
      button: true,
      enabled: isInteractive,
      child: MouseRegion(
        cursor: isInteractive
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: isInteractive ? onPressed : null,
          child: DecoratedBox(
            decoration: BoxDecoration(
              // Standard ghost-button hover fill; the design draws no hover
              // state for the tray action.
              color: hovered && isInteractive
                  ? colors.button.ghost.bgHover
                  : const Color(0x00000000),
              borderRadius: BorderRadius.circular(AppRadii.full),
            ),
            child: HomePoolActionLabel(
              label: isLoading
                  ? context.l10n.commonShielding
                  : context.l10n.homeShield,
              color: contentColor,
              isLoading: isLoading,
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeNoticeData {
  const _HomeNoticeData({
    required this.iconName,
    required this.message,
    this.detailMessage,
    required this.actionLabel,
    required this.onTap,
  });

  final String iconName;
  final String message;
  final String? detailMessage;
  final String actionLabel;
  final VoidCallback onTap;
}

class _HomeNoticeCard extends StatelessWidget {
  const _HomeNoticeCard({required this.data});

  final _HomeNoticeData data;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.appTheme == AppThemeData.dark;
    final detailMessage = data.detailMessage;
    return Container(
      key: const ValueKey('home_notice_card'),
      padding: const EdgeInsets.all(AppSpacing.xs),
      decoration: BoxDecoration(
        color: colors.background.base,
        borderRadius: BorderRadius.circular(AppRadii.xSmall),
      ),
      child: Row(
        children: [
          AppIcon(data.iconName, size: 16, color: colors.icon.warning),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    data.message,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.accent,
                    ),
                  ),
                ),
                if (detailMessage != null) ...[
                  const SizedBox(width: AppSpacing.xxs),
                  Tooltip(
                    message: detailMessage,
                    waitDuration: const Duration(milliseconds: 350),
                    showDuration: const Duration(seconds: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s,
                      vertical: AppSpacing.xs,
                    ),
                    margin: EdgeInsets.zero,
                    preferBelow: false,
                    positionDelegate: _positionShieldErrorTooltip,
                    decoration: BoxDecoration(
                      color: isDark
                          ? colors.surface.tooltip
                          : colors.background.inverse,
                      borderRadius: BorderRadius.circular(AppRadii.xSmall),
                      border: isDark
                          ? Border.all(color: colors.border.regular)
                          : null,
                    ),
                    textStyle: AppTypography.bodySmall.copyWith(
                      color: isDark ? colors.text.accent : colors.text.inverse,
                      letterSpacing: 0,
                    ),
                    child: AppIcon(
                      AppIcons.help,
                      size: _shieldErrorTooltipIconSize,
                      color: colors.text.accent,
                    ),
                  ),
                ],
              ],
            ),
          ),
          AppButton(
            onPressed: data.onTap,
            variant: AppButtonVariant.ghost,
            size: AppButtonSize.small,
            trailing: const AppIcon(AppIcons.chevronForward),
            child: Text(data.actionLabel),
          ),
        ],
      ),
    );
  }
}

Offset _positionShieldErrorTooltip(TooltipPositionContext context) {
  const edgeMargin = AppSpacing.md;
  final targetTop = context.target.dy - (context.targetSize.height / 2);
  final y = (targetTop - _shieldErrorTooltipGap - context.tooltipSize.height)
      .clamp(
        edgeMargin,
        context.overlaySize.height - context.tooltipSize.height - edgeMargin,
      )
      .toDouble();

  final flexibleSpace = context.overlaySize.width - context.tooltipSize.width;
  final x = flexibleSpace <= edgeMargin * 2
      ? flexibleSpace / 2
      : (context.target.dx - (context.tooltipSize.width / 2))
            .clamp(edgeMargin, flexibleSpace - edgeMargin)
            .toDouble();

  return Offset(x, y);
}

class _HomeDesktopPane extends StatelessWidget {
  const _HomeDesktopPane({
    required this.isImporting,
    required this.hasSetupReminders,
    required this.preparationCard,
    required this.importingAccountName,
    required this.hasBalance,
    this.hasVaultBalance = false,
    this.balanceIsAvailable = true,
    required this.showsIronwoodOnlyBalance,
    required this.shieldedBalanceText,
    required this.shieldedFiatBalanceText,
    required this.priceChange24hPct,
    required this.migratingBalanceText,
    required this.waitingForMigrationConfirmation,
    required this.transparentBalanceText,
    this.transparentBalanceHint,
    required this.hasTransparentBalance,
    required this.swapWarning,
    required this.canShieldBalance,
    required this.isShieldingBalance,
    required this.privacyModeEnabled,
    required this.activityRows,
    this.privateCheckNotice,
    required this.isActivityLoading,
    this.isActivityUnavailable = false,
    required this.notice,
    required this.onTogglePrivacyMode,
    required this.onShieldBalancePressed,
    required this.onSend,
    required this.onReceive,
    required this.onPay,
    required this.onActivity,
    required this.ironwoodMigrationCta,
    required this.poolMigrationCtas,
    required this.animateMigrationCta,
    required this.onIronwoodMigrationCta,
  });

  final bool isImporting;
  final bool hasSetupReminders;
  final Widget? preparationCard;
  final String? importingAccountName;
  final bool hasBalance;

  /// The active account holds vault funds. The headline stays Shielded, but
  /// such a wallet isn't empty, so it gets Send and Receive.
  final bool hasVaultBalance;
  final bool balanceIsAvailable;
  final bool showsIronwoodOnlyBalance;
  final String shieldedBalanceText;
  final String? shieldedFiatBalanceText;
  final double? priceChange24hPct;
  final String migratingBalanceText;
  final bool waitingForMigrationConfirmation;
  final String transparentBalanceText;

  /// Why private transparent recovery stopped, shown on the transparent row.
  final String? transparentBalanceHint;
  final bool hasTransparentBalance;
  final bool swapWarning;
  final bool canShieldBalance;
  final bool isShieldingBalance;
  final bool privacyModeEnabled;
  final List<ActivityRowData> activityRows;
  final PrivateCheckNoticeState? privateCheckNotice;
  final bool isActivityLoading;
  final bool isActivityUnavailable;
  final _HomeNoticeData? notice;
  final VoidCallback onTogglePrivacyMode;
  final VoidCallback onShieldBalancePressed;
  final VoidCallback onSend;
  final VoidCallback onReceive;
  final VoidCallback? onPay;
  final VoidCallback onActivity;
  final IronwoodHomeMigrationCtaState ironwoodMigrationCta;
  final List<PoolMigrationHomeCta> poolMigrationCtas;
  final bool animateMigrationCta;
  final VoidCallback onIronwoodMigrationCta;

  static const _referencePaneHeight = 704.0;
  static const _referenceTop = 48.0;

  double _contentTop(double paneHeight) {
    return math
        .max(0, _referenceTop + ((paneHeight - _referencePaneHeight) / 2))
        .toDouble();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentTop = _contentTop(constraints.maxHeight);
        final hasMigrationHomeState =
            ironwoodMigrationCta.mode != IronwoodHomeMigrationCtaMode.hidden ||
            poolMigrationCtas.isNotEmpty;
        if (!isImporting) {
          return AppPaneScrollbar(
            builder: (context, controller) => CustomScrollView(
              key: const ValueKey('home_desktop_scroll_view'),
              controller: controller,
              clipBehavior: Clip.none,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.only(top: contentTop),
                  sliver: _HomeDesktopCenteredSliver(
                    contentKey: const ValueKey('home_desktop_content'),
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.s,
                      AppSpacing.sm,
                      AppSpacing.s,
                      0,
                    ),
                    child: Column(
                      children: [
                        _HomeDesktopBalanceCard(
                          hasBalance: hasBalance,
                          hasVaultBalance: hasVaultBalance,
                          balanceIsAvailable: balanceIsAvailable,
                          showsIronwoodOnlyBalance: showsIronwoodOnlyBalance,
                          shieldedBalanceText: shieldedBalanceText,
                          shieldedFiatBalanceText: shieldedFiatBalanceText,
                          priceChange24hPct: priceChange24hPct,
                          migratingBalanceText: migratingBalanceText,
                          waitingForMigrationConfirmation:
                              waitingForMigrationConfirmation,
                          transparentBalanceText: transparentBalanceText,
                          transparentBalanceHint: transparentBalanceHint,
                          hasTransparentBalance: hasTransparentBalance,
                          swapWarning: swapWarning,
                          canShieldBalance: canShieldBalance,
                          isShieldingBalance: isShieldingBalance,
                          privacyModeEnabled: privacyModeEnabled,
                          onTogglePrivacyMode: onTogglePrivacyMode,
                          onShieldBalancePressed: onShieldBalancePressed,
                          onSend: onSend,
                          onReceive: onReceive,
                          onPay: onPay,
                          ironwoodMigrationCta: ironwoodMigrationCta,
                          holdsPoolFunds: poolMigrationCtas.isNotEmpty,
                          animateMigrationCta: animateMigrationCta,
                          onIronwoodMigrationCta: onIronwoodMigrationCta,
                        ),
                        // Outside the card: its balance leaves them out.
                        for (final cta in poolMigrationCtas) ...[
                          const SizedBox(height: AppSpacing.s),
                          // Dark in both themes, like the card.
                          AppTheme(
                            data: AppThemeData.dark,
                            child: _HomeDesktopMigrationCtaButton(
                              targetKey: cta.key,
                              label: cta.label,
                              stopped: cta.warns,
                              background: cta.background,
                              animateIndicator: animateMigrationCta,
                              onTap: cta.onTap(context, context.go),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (notice != null) ...[
                  const SliverToBoxAdapter(
                    child: SizedBox(height: AppSpacing.xs),
                  ),
                  _HomeDesktopCenteredSliver(
                    child: _HomeNoticeCard(data: notice!),
                  ),
                ],
                if (hasSetupReminders || preparationCard != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: AppSpacing.xs),
                      child: Center(
                        child: DesktopHomeSetupCarousel(
                          preparationCard: preparationCard,
                        ),
                      ),
                    ),
                  ),
                SliverPadding(
                  padding: EdgeInsets.only(
                    top: hasMigrationHomeState
                        ? AppSpacing.sm
                        : hasTransparentBalance
                        ? AppSpacing.s
                        : AppSpacing.md,
                  ),
                  sliver: activityRows.isEmpty && !isActivityLoading
                      ? _HomeDesktopEmptyActivitySliver(
                          isUnavailable: isActivityUnavailable,
                        )
                      : _HomeDesktopCenteredSliver(
                          padding: const EdgeInsets.fromLTRB(
                            AppSpacing.s,
                            0,
                            AppSpacing.s,
                            AppSpacing.sm,
                          ),
                          child: _HomeDesktopActivityCard(
                            rows: activityRows,
                            privateCheckNotice: privateCheckNotice,
                            isLoading: isActivityLoading,
                            onSeeAll: onActivity,
                          ),
                        ),
                ),
              ],
            ),
          );
        }

        return AppPaneScrollbar(
          builder: (context, controller) => SingleChildScrollView(
            controller: controller,
            padding: EdgeInsets.only(top: contentTop),
            child: Column(
              children: [
                SizedBox(
                  key: const ValueKey('home_desktop_content'),
                  width: 420,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      AppSpacing.s,
                      AppSpacing.sm,
                      AppSpacing.s,
                      hasSetupReminders ? 0 : AppSpacing.sm,
                    ),
                    child: Consumer(
                      builder: (context, ref, _) => _HomeImportingContent(
                        progress: ref.watch(syncDisplayPercentageProvider),
                        accountName: importingAccountName,
                        findingFunds: ref
                            .watch(homeInitializationPresentationProvider)
                            .findingFunds,
                        height: hasSetupReminders ? 520 : 624,
                      ),
                    ),
                  ),
                ),
                const DesktopHomeSetupCarousel(),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _HomeDesktopCenteredSliver extends StatelessWidget {
  const _HomeDesktopCenteredSliver({
    required this.child,
    this.contentKey,
    this.padding = const EdgeInsets.symmetric(horizontal: AppSpacing.s),
  });

  final Widget child;
  final Key? contentKey;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return SliverToBoxAdapter(
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          key: contentKey,
          width: 420,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

class _HomeImportingContent extends StatelessWidget {
  const _HomeImportingContent({
    required this.progress,
    this.accountName,
    this.findingFunds = false,
    this.height = 624,
  });

  final double progress;
  final String? accountName;
  final bool findingFunds;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final pct = (progress.clamp(0.0, 0.99) * 100).round();
    final normalizedAccountName = accountName?.trim();
    final detailText =
        !findingFunds &&
            normalizedAccountName != null &&
            normalizedAccountName.isNotEmpty
        ? context.l10n.homeImportingDetailNamed(normalizedAccountName)
        : context.l10n.homeImportingDetail;
    return SizedBox(
      width: 396,
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 28,
            top: 105,
            width: 340,
            height: 414,
            child: Stack(
              children: [
                // The number's slot. Under a larger text scale the number
                // scales down to fit it rather than clip.
                Positioned(
                  key: const ValueKey('home_desktop_importing_progress_slot'),
                  left: 0,
                  top: 0,
                  width: 340,
                  height: 48,
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '$pct%',
                        maxLines: 1,
                        softWrap: false,
                        style: withTabularFigures(
                          AppTypography.displayMedium,
                        ).copyWith(color: colors.text.accent),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 47,
                  top: 60,
                  width: 246,
                  height: 60,
                  child: Text(
                    findingFunds
                        ? context.l10n.homeFindingFundsTitle
                        : context.l10n.homeImportingTitle,
                    textAlign: TextAlign.center,
                    style: AppTypography.headlineMedium.copyWith(
                      color: colors.text.accent,
                    ),
                  ),
                ),
                Positioned(
                  left: 40,
                  top: 136,
                  width: 260,
                  height: 44,
                  child: Text(
                    detailText,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: AppTypography.bodyMediumStrong.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                ),
                Positioned(
                  left: 47,
                  top: 222,
                  width: 246,
                  height: 192,
                  child: Image.asset(
                    'assets/illustrations/home_rest_character.webp',
                    fit: BoxFit.contain,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeDesktopBalanceCard extends StatefulWidget {
  const _HomeDesktopBalanceCard({
    required this.hasBalance,
    this.hasVaultBalance = false,
    this.balanceIsAvailable = true,
    required this.showsIronwoodOnlyBalance,
    required this.shieldedBalanceText,
    required this.shieldedFiatBalanceText,
    required this.priceChange24hPct,
    required this.migratingBalanceText,
    required this.waitingForMigrationConfirmation,
    required this.transparentBalanceText,
    this.transparentBalanceHint,
    required this.hasTransparentBalance,
    required this.swapWarning,
    required this.canShieldBalance,
    required this.isShieldingBalance,
    required this.privacyModeEnabled,
    required this.onTogglePrivacyMode,
    required this.onShieldBalancePressed,
    required this.onSend,
    required this.onReceive,
    required this.onPay,
    required this.ironwoodMigrationCta,
    required this.holdsPoolFunds,
    required this.animateMigrationCta,
    required this.onIronwoodMigrationCta,
  });

  final bool hasBalance;

  /// The active account holds vault funds. The headline stays Shielded, but
  /// such a wallet isn't empty, so it gets Send and Receive.
  final bool hasVaultBalance;
  final bool balanceIsAvailable;
  final bool showsIronwoodOnlyBalance;
  final String shieldedBalanceText;
  final String? shieldedFiatBalanceText;
  final double? priceChange24hPct;
  final String migratingBalanceText;
  final bool waitingForMigrationConfirmation;
  final String transparentBalanceText;

  /// Why private transparent recovery stopped, shown on the transparent row.
  final String? transparentBalanceHint;
  final bool hasTransparentBalance;
  final bool swapWarning;
  final bool canShieldBalance;
  final bool isShieldingBalance;
  final bool privacyModeEnabled;
  final VoidCallback onTogglePrivacyMode;
  final VoidCallback onShieldBalancePressed;
  final VoidCallback onSend;
  final VoidCallback onReceive;
  final VoidCallback? onPay;
  final IronwoodHomeMigrationCtaState ironwoodMigrationCta;

  /// Whether a banner under the card holds funds its balance leaves out.
  final bool holdsPoolFunds;
  final bool animateMigrationCta;
  final VoidCallback onIronwoodMigrationCta;

  @override
  State<_HomeDesktopBalanceCard> createState() =>
      _HomeDesktopBalanceCardState();
}

class _HomeDesktopBalanceCardState extends State<_HomeDesktopBalanceCard> {
  bool _isShieldBalanceHovered = false;

  void _handleShieldBalanceHoverChanged(bool hovered) {
    if (_isShieldBalanceHovered == hovered) return;
    setState(() {
      _isShieldBalanceHovered = hovered;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final visibleBalance = hideIfPrivacyMode(
      widget.shieldedBalanceText,
      privacyModeEnabled: widget.privacyModeEnabled,
    );
    final isShieldBalanceHoverActive =
        widget.canShieldBalance &&
        !widget.isShieldingBalance &&
        _isShieldBalanceHovered;
    final migrationRequired =
        widget.ironwoodMigrationCta.mode == IronwoodHomeMigrationCtaMode.start;
    final migrationInProgress =
        widget.ironwoodMigrationCta.mode == IronwoodHomeMigrationCtaMode.resume;
    final migrationStopped =
        widget.ironwoodMigrationCta.mode ==
        IronwoodHomeMigrationCtaMode.stopped;
    // The tray sits on the card's ground shelf (Figma 4731:64262/64704), so
    // the action rests on the accent text token. The design draws no hover
    // state; hover uses the standard ghost-button fill instead of inventing
    // a color (the old gold chevron borrowed a background utility token).
    final shieldBalanceContentColor = migrationRequired
        ? colors.text.disabled
        : widget.isShieldingBalance || widget.canShieldBalance
        ? colors.text.accent
        : colors.text.secondary.withValues(alpha: 0.64);
    final roundedPriceChangePct = widget.priceChange24hPct == null
        ? null
        : roundZecPriceChange24hPct(widget.priceChange24hPct!);
    // Color follows the rounded (displayed) value so a -0.004% never shows
    // as a red "0.00%". Null hides the badge entirely.
    final priceChangeColor = roundedPriceChangePct == null
        ? null
        : roundedPriceChangePct > 0
        ? colors.text.homeCardPositive
        : roundedPriceChangePct < 0
        ? colors.text.homeCardNegative
        : colors.text.homeCard;
    final cardRadius = BorderRadius.circular(AppRadii.large);
    final showIronwoodMigrationState =
        migrationRequired || migrationInProgress || migrationStopped;
    final balanceContentColor = migrationRequired
        ? colors.text.disabled
        : colors.text.homeCard;
    final balanceTitle = migrationRequired
        ? context.l10n.homeMigrationRequiredTitle
        : context.l10n.poolShielded;

    final actionScale = math.max(
      1.0,
      MediaQuery.textScalerOf(context).scale(13) / 13,
    );
    final migratingAmount = hideAmountIfPrivacyMode(
      '${widget.migratingBalanceText} ZEC', // l10n-ignore: amount format
      privacyModeEnabled: widget.privacyModeEnabled,
    );
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showIronwoodMigrationState) ...[
          Row(
            children: [
              Expanded(
                child: _HomeDesktopActionButton(
                  key: const ValueKey('home_desktop_send_button'),
                  icon: AppIcons.plane,
                  label: context.l10n.homeSend,
                  onTap: widget.onSend,
                  primary: true,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: _HomeDesktopActionButton(
                  key: const ValueKey('home_desktop_receive_button'),
                  icon: AppIcons.arrowDownCircle,
                  label: context.l10n.homeReceive,
                  onTap: widget.onReceive,
                  primary: false,
                ),
              ),
              if (widget.onPay != null) ...[
                const SizedBox(width: AppSpacing.xs),
                SizedBox(
                  width: 60,
                  child: _HomeDesktopActionButton(
                    key: const ValueKey('home_desktop_pay_button'),
                    icon: AppIcons.paid,
                    label: context.l10n.navPay,
                    compact: true,
                    onTap: widget.onPay!,
                    primary: false,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.s),
          _HomeDesktopMigrationCtaButton(
            label: migrationRequired
                ? widget.holdsPoolFunds
                      ? context.l10n.poolMigrationBannerTitle(
                          migratingAmount,
                          'Orchard', // l10n-ignore: product name
                        )
                      : context.l10n.commonMigrateToIronwood
                : migrationStopped
                ? context.l10n.commonMigrationStoppedByNetworkUpgrade
                : widget.waitingForMigrationConfirmation
                ? context.l10n.commonWaitingForConfirmation
                : context.l10n.homeMigrationStillMigrating(migratingAmount),
            stopped: migrationStopped,
            animateIndicator: widget.animateMigrationCta,
            onTap: widget.onIronwoodMigrationCta,
          ),
        ] else if (widget.balanceIsAvailable &&
            !widget.hasBalance &&
            !widget.hasVaultBalance &&
            !widget.holdsPoolFunds) ...[
          _HomeDesktopActionButton(
            key: const ValueKey('home_desktop_receive_first_button'),
            icon: AppIcons.arrowDownCircle,
            label: context.l10n.homeReceiveFirstZec,
            onTap: widget.onReceive,
            primary: true,
            expanded: true,
          ),
          const HomeKeystoneAddressSetup(height: 38),
        ] else
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              SizedBox(
                width: 90 * actionScale,
                child: _HomeDesktopActionButton(
                  key: const ValueKey('home_desktop_send_button'),
                  icon: AppIcons.plane,
                  label: context.l10n.homeSend,
                  onTap: widget.onSend,
                  primary: true,
                ),
              ),
              SizedBox(
                width: 100 * actionScale,
                child: _HomeDesktopActionButton(
                  key: const ValueKey('home_desktop_receive_button'),
                  icon: AppIcons.arrowDownCircle,
                  label: context.l10n.homeReceive,
                  onTap: widget.onReceive,
                  primary: false,
                ),
              ),
              if (widget.onPay != null) ...[
                SizedBox(
                  width: 90 * actionScale,
                  child: _HomeDesktopActionButton(
                    key: const ValueKey('home_desktop_pay_button'),
                    icon: AppIcons.paid,
                    label: context.l10n.navPay,
                    compact: false,
                    onTap: widget.onPay!,
                    primary: false,
                  ),
                ),
              ],
            ],
          ),
      ],
    );

    return SizedBox(
      width: 396,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: cardRadius,
              boxShadow: appSurfaceShadow(colors),
            ),
            child: ClipRRect(
              borderRadius: cardRadius,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  // Figma: the outer card is a ground shelf; only the balance
                  // block itself carries the dark homeCard fill, leaving the
                  // shield tray exposed on the bright surface.
                  color: colors.background.ground,
                  borderRadius: cardRadius,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CustomPaint(
                      foregroundPainter: const HomeCardInset(24),
                      child: Container(
                        width: 396,
                        constraints: const BoxConstraints(minHeight: 200),
                        decoration: BoxDecoration(
                          color: context.appTheme == AppThemeData.dark
                              ? colors.surface.card
                              : colors.background.homeCard,
                          borderRadius: cardRadius,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpacing.sm),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                key: migrationRequired
                                    ? const ValueKey(
                                        'home_desktop_ironwood_migration_required_pill',
                                      )
                                    : null,
                                children: [
                                  AppIcon(
                                    migrationRequired
                                        ? AppIcons.lock
                                        : AppIcons.shieldKeyhole,
                                    key: const ValueKey(
                                      'home_desktop_shielded_balance_icon',
                                    ),
                                    size: 20,
                                    color: colors.text.homeCard,
                                  ),
                                  const SizedBox(width: AppSpacing.xs),
                                  Text(
                                    balanceTitle,
                                    style: AppTypography.labelLarge.copyWith(
                                      color: colors.text.homeCard,
                                      fontWeight: FontWeight.w400,
                                    ),
                                  ),
                                  const Spacer(),
                                  _HomeDesktopPrivacyButton(
                                    privacyModeEnabled:
                                        widget.privacyModeEnabled,
                                    onTap: widget.onTogglePrivacyMode,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 32),
                              if (widget.hasBalance &&
                                  widget.shieldedFiatBalanceText != null)
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        widget.shieldedFiatBalanceText!,
                                        key: const ValueKey(
                                          'home_desktop_balance_fiat_text',
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        // Label M per Figma (Home Card / Balance
                                        // Performance): Geist Regular 14/16.
                                        style: AppTypography.labelLarge
                                            .copyWith(
                                              color: colors.text.homeCard
                                                  .withValues(alpha: 0.8),
                                              fontWeight: FontWeight.w400,
                                            ),
                                      ),
                                    ),
                                    // Figma separates the change run with a 4px
                                    // gap plus a leading space character (~8px
                                    // effective at 14px Geist).
                                    if (priceChangeColor != null) ...[
                                      const SizedBox(width: AppSpacing.xs),
                                      Text(
                                        formatZecPriceChange24hPct(
                                          widget.priceChange24hPct!,
                                        ),
                                        key: const ValueKey(
                                          'home_desktop_balance_price_change_text',
                                        ),
                                        style: AppTypography.labelLarge
                                            .copyWith(
                                              color: priceChangeColor,
                                              fontWeight: FontWeight.w400,
                                            ),
                                      ),
                                    ],
                                  ],
                                )
                              else
                                // Reserve a scaled line even when pricing is unavailable.
                                const Text('', style: AppTypography.labelLarge),
                              const SizedBox(height: AppSpacing.xs),
                              SizedBox(
                                width: double.infinity,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Row(
                                    // Figma's 32px amount and 28px ticker share
                                    // one baseline; scale long balances down.
                                    crossAxisAlignment:
                                        CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      Text(
                                        !widget.balanceIsAvailable
                                            ? '—'
                                            : widget.hasBalance
                                            ? visibleBalance
                                            : hideIfPrivacyMode(
                                                '0',
                                                privacyModeEnabled:
                                                    widget.privacyModeEnabled,
                                              ),
                                        key: const ValueKey(
                                          'home_desktop_balance_amount_text',
                                        ),
                                        style: AppTypography.headlineLarge
                                            .copyWith(
                                              color: balanceContentColor,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                      const SizedBox(width: AppSpacing.xs),
                                      Text(
                                        kZcashDefaultCurrencyTicker,
                                        key: const ValueKey(
                                          'home_desktop_balance_currency_text',
                                        ),
                                        style: AppTypography.headlineMedium
                                            .copyWith(
                                              color: balanceContentColor,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (widget.swapWarning)
                                Text(
                                  context.l10n.syncSwapWarning,
                                  style: AppTypography.bodySmall.copyWith(
                                    color: colors.text.homeCard,
                                  ),
                                ),
                              const SizedBox(height: 16),
                              AppTheme(data: AppThemeData.dark, child: actions),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const PostQuantumHomeRow(),
                    if (widget.hasTransparentBalance)
                      const PostQuantumHomeDivider(),
                    if (widget.hasTransparentBalance)
                      _HomeTransparentBalanceStrip(
                        key: const ValueKey(
                          'home_desktop_transparent_balance_strip',
                        ),
                        balanceText: widget.transparentBalanceText,
                        balanceHint: widget.transparentBalanceHint,
                        canShieldBalance: widget.canShieldBalance,
                        showShieldBalanceAction:
                            migrationRequired ||
                            widget.canShieldBalance ||
                            widget.isShieldingBalance,
                        isShieldingBalance: widget.isShieldingBalance,
                        privacyModeEnabled: widget.privacyModeEnabled,
                        shieldBalanceContentColor: shieldBalanceContentColor,
                        shieldBalanceHovered: isShieldBalanceHoverActive,
                        onShieldBalancePressed: widget.onShieldBalancePressed,
                        onShieldBalanceHoverChanged:
                            _handleShieldBalanceHoverChanged,
                      ),
                  ],
                ),
              ),
            ),
          ),
          const PostQuantumHomeBanner(),
        ],
      ),
    );
  }
}

class _HomeMigrationPulseIndicator extends StatefulWidget {
  const _HomeMigrationPulseIndicator({
    required this.animate,
    required this.accentColor,
  });

  final bool animate;
  final Color accentColor;

  @override
  State<_HomeMigrationPulseIndicator> createState() =>
      _HomeMigrationPulseIndicatorState();
}

class _HomeMigrationPulseIndicatorState
    extends State<_HomeMigrationPulseIndicator>
    with SingleTickerProviderStateMixin {
  static const _dotSize = 8.0;
  static const _period = Duration(milliseconds: 1600);

  AnimationController? _controller;

  AnimationController get _activeController {
    return _controller ??= AnimationController(vsync: this, duration: _period);
  }

  bool get _shouldAnimate {
    if (!widget.animate) return false;
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) return false;
    return TickerMode.valuesOf(context).enabled;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _HomeMigrationPulseIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animate != widget.animate ||
        oldWidget.accentColor != widget.accentColor) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    if (_shouldAnimate) {
      final controller = _activeController;
      if (!controller.isAnimating) {
        controller.repeat();
      }
      return;
    }

    final controller = _controller;
    if (controller != null) {
      controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final animation = _controller ?? const AlwaysStoppedAnimation<double>(0.0);
    return SizedBox.square(
      dimension: _dotSize,
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, _) {
          final t = animation.value;
          final pulse = Curves.easeOutCubic.transform(t);
          final glow = (math.sin((t * math.pi * 2) - (math.pi / 2)) + 1) / 2;
          final haloScale = 1.15 + (pulse * 1.35);
          final haloOpacity = widget.animate
              ? (0.34 * (1 - pulse)).clamp(0.0, 0.34).toDouble()
              : 0.30;
          final dotScale = widget.animate ? 0.94 + (glow * 0.14) : 1.0;
          final dotShadowAlpha = widget.animate ? 0.26 + (glow * 0.22) : 0.45;

          return Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              Transform.scale(
                scale: haloScale,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.accentColor.withValues(alpha: haloOpacity),
                    shape: BoxShape.circle,
                  ),
                  child: const SizedBox.square(dimension: _dotSize),
                ),
              ),
              Transform.scale(
                scale: dotScale,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.accentColor,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: widget.accentColor.withValues(
                          alpha: dotShadowAlpha,
                        ),
                        blurRadius: 6 + (glow * 3),
                        spreadRadius: 1 + (glow * 1.5),
                      ),
                    ],
                  ),
                  child: const SizedBox.square(dimension: _dotSize),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _HomeDesktopMigrationCtaButton extends StatelessWidget {
  const _HomeDesktopMigrationCtaButton({
    this.targetKey = const ValueKey(
      'home_desktop_ironwood_migration_cta_button',
    ),
    required this.label,
    this.stopped = false,
    this.background,
    required this.animateIndicator,
    required this.onTap,
  });

  final Key targetKey;
  final String label;

  /// Something keeps the funds from moving, so the card asks for attention.
  final bool stopped;

  /// The picture behind the label; Ironwood's tree when null.
  final Widget? background;
  final bool animateIndicator;

  /// Null when there is nothing to open.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return _HomeDesktopInteractiveTarget(
      semanticsLabel: label,
      onTap: onTap,
      builder: (hovered, focused, _) => SizedBox(
        key: targetKey,
        width: double.infinity,
        height: 52,
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              decoration: BoxDecoration(
                color: _ironwoodMigrationCtaBackgroundColor,
                borderRadius: BorderRadius.circular(AppRadii.medium),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadii.medium),
                border: Border.all(
                  color: _ironwoodMigrationCtaBorderColor,
                  strokeAlign: BorderSide.strokeAlignInside,
                  width: 1.5,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Like the mobile banner, attention states drop the art.
                  if (!stopped)
                    ShaderMask(
                      blendMode: BlendMode.dstIn,
                      shaderCallback: (bounds) => LinearGradient(
                        colors: [
                          Colors.white.withValues(alpha: 0.05),
                          Colors.white.withValues(alpha: 0.55),
                        ],
                      ).createShader(bounds),
                      child: Opacity(
                        opacity: hovered ? 0.82 : 1,
                        child:
                            background ??
                            Image.asset(
                              _ironwoodMigrationIllustrationAsset,
                              key: const ValueKey(
                                'home_desktop_ironwood_migration_background',
                              ),
                              fit: BoxFit.cover,
                            ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: AppSpacing.s,
                    ),
                    child: Row(
                      children: [
                        if (stopped)
                          AppIcon(
                            AppIcons.warning,
                            key: const ValueKey(
                              'home_desktop_ironwood_migration_stopped_icon',
                            ),
                            size: 20,
                            color: colors.icon.warning,
                          )
                        else
                          _HomeMigrationPulseIndicator(
                            animate: animateIndicator,
                            accentColor: colors.text.positiveStrong,
                          ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.labelLarge.copyWith(
                              color: colors.text.homeCard,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (onTap != null)
                          AppIcon(
                            AppIcons.chevronForward,
                            size: 20,
                            color: colors.text.homeCard,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (focused)
              Positioned(
                left: -2,
                top: -2,
                right: -2,
                bottom: -2,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadii.medium + 2),
                      border: Border.all(
                        color: colors.state.focusRing,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HomeDesktopActionButton extends StatelessWidget {
  const _HomeDesktopActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    required this.primary,
    this.expanded = false,
    this.compact = false,
  });

  final String icon;
  final String label;
  final VoidCallback? onTap;
  final bool primary;
  final bool expanded;

  /// Icon-only pill (the pay entry); [label] still feeds semantics.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = onTap != null;

    Widget buildButton(bool hovered, bool focused, bool pressed) {
      // The actions inherit the dark theme on both card surfaces. A translucent
      // fill keeps the secondary pills distinct even on the lighter card.
      final Color bg;
      if (!enabled) {
        bg = colors.button.disabled.bg;
      } else if (primary) {
        bg = hovered ? colors.button.primary.bgHover : colors.button.primary.bg;
      } else {
        final opacity = pressed ? 0.16 : (hovered ? 0.12 : 0.08);
        bg = colors.text.homeCard.withValues(alpha: opacity);
      }
      final focusRingColor = primary
          ? hovered
                ? colors.button.primary.bgHover
                : colors.button.primary.bg
          : colors.state.focusRing;
      final fg = !enabled
          ? colors.button.disabled.label
          : primary
          ? hovered
                ? colors.button.primary.labelHover
                : colors.button.primary.label
          : colors.button.secondary.label;

      return SizedBox(
        height: 38,
        width: expanded ? double.infinity : null,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              height: 38,
              width: expanded ? double.infinity : null,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: bg,
                shape: const StadiumBorder(),
              ),
              child: compact
                  ? AppIcon(icon, size: 20, color: fg)
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIcon(icon, size: 16, color: fg),
                        const SizedBox(width: AppSpacing.xxs),
                        Text(
                          label,
                          style: AppTypography.labelMedium.copyWith(
                            color: fg,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
            ),
            if (enabled && focused)
              Positioned(
                left: -2,
                top: -2,
                right: -2,
                bottom: -2,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      shape: StadiumBorder(
                        side: BorderSide(color: focusRingColor, width: 2),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    if (!enabled) {
      return Semantics(
        button: true,
        enabled: false,
        label: label,
        child: buildButton(false, false, false),
      );
    }

    return _HomeDesktopInteractiveTarget(
      semanticsLabel: label,
      onTap: onTap!,
      builder: buildButton,
    );
  }
}

class _HomeDesktopPrivacyButton extends StatelessWidget {
  const _HomeDesktopPrivacyButton({
    required this.privacyModeEnabled,
    required this.onTap,
  });

  final bool privacyModeEnabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return _HomeDesktopInteractiveTarget(
      semanticsLabel: privacyModeEnabled
          ? context.l10n.sidebarShowBalance
          : context.l10n.sidebarHideBalance,
      onTap: onTap,
      builder: (hovered, focused, _) {
        return SizedBox(
          key: const ValueKey('home_desktop_privacy_button'),
          width: 32,
          height: 32,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: const Color(
                    0xFFFFFFFF,
                  ).withValues(alpha: hovered ? 0.10 : 0.05),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: AppIcon(
                    privacyModeEnabled ? AppIcons.eyeClosed : AppIcons.eye,
                    size: 16,
                    color: colors.text.homeCard,
                  ),
                ),
              ),
              if (focused)
                Positioned(
                  left: -2,
                  top: -2,
                  right: -2,
                  bottom: -2,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: CircleBorder(
                          side: BorderSide(
                            color: colors.state.focusRing,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _HomeDesktopInteractiveTarget extends StatefulWidget {
  const _HomeDesktopInteractiveTarget({
    required this.onTap,
    required this.builder,
    this.semanticsLabel,
  });

  /// Null leaves only the look.
  final VoidCallback? onTap;
  final String? semanticsLabel;
  final Widget Function(bool hovered, bool focused, bool pressed) builder;

  @override
  State<_HomeDesktopInteractiveTarget> createState() =>
      _HomeDesktopInteractiveTargetState();
}

class _HomeDesktopInteractiveTargetState
    extends State<_HomeDesktopInteractiveTarget> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  void _setHovered(bool value) {
    if (_hovered != value) setState(() => _hovered = value);
  }

  void _setFocused(bool value) {
    if (_focused != value) setState(() => _focused = value);
  }

  void _activate() {
    _setHovered(false);
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onTap == null) return widget.builder(false, false, false);
    return Semantics(
      button: true,
      label: widget.semanticsLabel,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: _setFocused,
          shortcuts: _homeDesktopActivationShortcuts,
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<Intent>(
              onInvoke: (_) {
                _activate();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => _setPressed(true),
            onTapUp: (_) => _setPressed(false),
            onTapCancel: () => _setPressed(false),
            onTap: _activate,
            child: widget.builder(_hovered, _focused, _pressed),
          ),
        ),
      ),
    );
  }
}

class _HomeDesktopEmptyActivitySliver extends StatelessWidget {
  const _HomeDesktopEmptyActivitySliver({this.isUnavailable = false});

  final bool isUnavailable;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final remainingHeight =
            constraints.viewportMainAxisExtent -
            constraints.precedingScrollExtent;
        final height = math.max(160.0, remainingHeight - AppSpacing.sm);

        return SliverToBoxAdapter(
          child: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 420,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.s,
                  0,
                  AppSpacing.s,
                  AppSpacing.sm,
                ),
                child: SizedBox(
                  key: const ValueKey('home_desktop_empty_activity'),
                  height: height,
                  child: _HomeDesktopEmptyActivity(
                    isUnavailable: isUnavailable,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _HomeDesktopEmptyActivity extends StatelessWidget {
  const _HomeDesktopEmptyActivity({this.isUnavailable = false});

  final bool isUnavailable;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (isUnavailable || constraints.maxHeight < 160) {
          return Center(
            child: Text(
              isUnavailable
                  ? context.l10n.homeActivityUnavailable
                  : context.l10n.homeActivityEmpty,
              textAlign: TextAlign.center,
              style: AppTypography.headlineSmall.copyWith(
                color: colors.text.accent,
              ),
            ),
          );
        }
        final compact = constraints.maxHeight < 300;
        final verticalOffset = compact ? 0.0 : 32.0;
        final availableIllustrationHeight =
            constraints.maxHeight - (compact ? 116.0 : 92.0);
        final illustrationHeight = math
            .min(
              192.0,
              math.max(compact ? 64.0 : 96.0, availableIllustrationHeight),
            )
            .toDouble();
        final illustrationWidth = illustrationHeight * (246 / 192);

        return Center(
          child: Transform.translate(
            offset: Offset(0, verticalOffset),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  context.l10n.homeActivityEmpty,
                  style: AppTypography.headlineSmall.copyWith(
                    color: colors.text.accent,
                  ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                SizedBox(
                  width: 188,
                  child: Text(
                    context.l10n.homeActivityEmptyHint,
                    textAlign: TextAlign.center,
                    style: AppTypography.bodyMedium.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Image.asset(
                  'assets/illustrations/home_rest_character.webp',
                  width: illustrationWidth,
                  height: illustrationHeight,
                  fit: BoxFit.contain,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _HomeDesktopActivityCard extends StatelessWidget {
  const _HomeDesktopActivityCard({
    required this.rows,
    required this.onSeeAll,
    this.privateCheckNotice,
    this.isLoading = false,
  });

  final PrivateCheckNoticeState? privateCheckNotice;
  final bool isLoading;
  final List<ActivityRowData> rows;
  final VoidCallback onSeeAll;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: const ValueKey('home_desktop_activity_card'),
      width: 396,
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _HomeDesktopActivityHeader(
            onSeeAll: onSeeAll,
            titleStyle: AppTypography.labelLarge.copyWith(
              color: colors.text.accent,
              fontWeight: FontWeight.w400,
            ),
            seeAllStyle: AppTypography.labelLarge.copyWith(
              color: colors.button.ghost.label,
            ),
          ),
          // Mounted with the rows, so it never slides in on load.
          if (!isLoading)
            PrivateCheckNoticeSlot(
              notice: privateCheckNotice,
              padding: const EdgeInsets.only(top: AppSpacing.xs),
            ),
          const SizedBox(height: AppSpacing.sm),
          Semantics(
            label: isLoading ? context.l10n.commonLoadingActivity : null,
            child: Column(
              children: [
                for (
                  var index = 0;
                  index < (isLoading ? homeActivitySkeletonCount : rows.length);
                  index++
                ) ...[
                  if (index > 0) const SizedBox(height: AppSpacing.s),
                  if (isLoading)
                    HomeActivitySkeletonRow(
                      key: ValueKey('home_desktop_activity_skeleton_$index'),
                    )
                  else
                    _HomeDesktopActivityRow(index: index, row: rows[index]),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeDesktopActivityHeader extends StatelessWidget {
  const _HomeDesktopActivityHeader({
    required this.onSeeAll,
    required this.titleStyle,
    required this.seeAllStyle,
  });

  final VoidCallback onSeeAll;
  final TextStyle titleStyle;
  final TextStyle seeAllStyle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        Text(context.l10n.homeRecentActivity, style: titleStyle),
        const Spacer(),
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSeeAll,
            child: Semantics(
              key: const ValueKey('home_desktop_activity_see_all_button'),
              button: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 24),
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.xxs),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xxs,
                        ),
                        child: Text(
                          context.l10n.homeSeeAll,
                          style: seeAllStyle,
                        ),
                      ),
                      AppIcon(
                        AppIcons.chevronForward,
                        size: 16,
                        color: colors.button.ghost.label,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HomeDesktopActivityRow extends StatefulWidget {
  const _HomeDesktopActivityRow({required this.index, required this.row});

  final int index;
  final ActivityRowData row;

  @override
  State<_HomeDesktopActivityRow> createState() =>
      _HomeDesktopActivityRowState();
}

class _HomeDesktopActivityRowState extends State<_HomeDesktopActivityRow> {
  bool _hovered = false;
  bool _focused = false;

  bool get _isInteractive => widget.row.onTap != null;

  void _setHovered(bool value) {
    if (_hovered != value) setState(() => _hovered = value);
  }

  void _setFocused(bool value) {
    if (_focused != value) setState(() => _focused = value);
  }

  void _activate() {
    _setHovered(false);
    widget.row.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final content = _HomeDesktopActivityRowContent(
      key: ValueKey('home_desktop_activity_row_${widget.index}'),
      row: widget.row,
      hovered: _hovered,
      focused: _focused,
    );

    if (!_isInteractive) return content;
    return Semantics(
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: FocusableActionDetector(
          mouseCursor: SystemMouseCursors.click,
          onShowFocusHighlight: _setFocused,
          shortcuts: _homeDesktopActivationShortcuts,
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<Intent>(
              onInvoke: (_) {
                _activate();
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _activate,
            child: content,
          ),
        ),
      ),
    );
  }
}

class _HomeDesktopActivityRowContent extends StatelessWidget {
  const _HomeDesktopActivityRowContent({
    super.key,
    required this.row,
    required this.hovered,
    required this.focused,
  });

  final ActivityRowData row;
  final bool hovered;
  final bool focused;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final amountColor = row.amountColor ?? colors.text.primary;
    final showFocus = focused || row.selected;
    return SizedBox(
      height: 44,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
            decoration: BoxDecoration(
              color:
                  row.backgroundColor ??
                  (hovered ? colors.state.hoverOpacity : Colors.transparent),
              borderRadius: BorderRadius.circular(AppRadii.small),
            ),
            child: Row(
              children: [
                _HomeDesktopActivityGlyph(row: row),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.labelLarge.copyWith(
                          color: colors.text.accent,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Row(
                        children: [
                          if (row.subtitleIconName != null) ...[
                            AppIcon(
                              row.subtitleIconName!,
                              semanticLabel: row.subtitleIconSemanticLabel,
                              size: 16,
                              color:
                                  row.subtitleIconName ==
                                          AppIcons.shieldKeyhole ||
                                      row.subtitleIconName ==
                                          AppIcons.postQuantum ||
                                      row.subtitleIconName == AppIcons.incognito
                                  ? colors.icon.brandCrimson
                                  : colors.icon.muted,
                            ),
                            const SizedBox(width: AppSpacing.xxs),
                          ],
                          Flexible(
                            child: Text(
                              row.subtitle ?? row.statusText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.labelLarge.copyWith(
                                color: colors.text.secondary,
                                fontWeight: FontWeight.w400,
                              ),
                            ),
                          ),
                          if (row.hybridEncryption)
                            Flexible(
                              flex: 2,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: HybridActivityTag(
                                  discoveredByPir: row.discoveredByPir,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                // Content Line separates its left and right blocks by 10px.
                const SizedBox(width: 10),
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      row.amountText,
                      style: AppTypography.labelLarge.copyWith(
                        color: amountColor,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      row.timestampText,
                      style: AppTypography.labelSmall.copyWith(
                        color: colors.text.muted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (showFocus)
            Positioned(
              left: -1,
              top: -1,
              right: -1,
              bottom: -1,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: colors.state.focusRing, width: 2),
                    borderRadius: BorderRadius.circular(AppRadii.small + 1),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _HomeDesktopActivityGlyph extends StatelessWidget {
  const _HomeDesktopActivityGlyph({required this.row});

  final ActivityRowData row;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final progress = row.leadingProgressValue;
    if (progress != null) {
      return SizedBox(
        width: 32,
        height: 32,
        child: OverflowBox(
          maxWidth: 37,
          maxHeight: 37,
          child: SizedBox(
            width: 37,
            height: 37,
            child: CustomPaint(
              painter: _HomeDesktopProgressRingPainter(
                progress: progress,
                trackColor: const Color(0xFFD4D4D4),
                progressColor: const Color(0xFFC2546A),
                innerFillColor: const Color(0x339A9A9A),
              ),
              child: Center(
                child: AppIcon(
                  row.leadingIconName,
                  size: 16,
                  color: colors.icon.regular,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: colors.background.neutralSubtleOpacity,
        shape: BoxShape.circle,
      ),
      child: Center(
        child: AppIcon(
          row.leadingIconName,
          size: 16,
          color: colors.icon.regular,
          animated: row.statusIconName == AppIcons.loader,
        ),
      ),
    );
  }
}

class _HomeDesktopProgressRingPainter extends CustomPainter {
  const _HomeDesktopProgressRingPainter({
    required this.progress,
    required this.trackColor,
    required this.progressColor,
    required this.innerFillColor,
  });

  final double progress;
  final Color trackColor;
  final Color progressColor;
  final Color innerFillColor;

  @override
  void paint(Canvas canvas, Size size) {
    const segmentCount = 4;
    const segmentGapAngle = 0.32;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.shortestSide / 2) - 1.5;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    final progressPaint = Paint()
      ..color = progressColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    final segmentStep = math.pi * 2 / segmentCount;
    final segmentSweep = segmentStep - segmentGapAngle;
    final firstStartAngle = -math.pi + (segmentGapAngle / 2);
    final filledSegments = progress <= 0
        ? 0
        : math.max(1, math.min(segmentCount, (progress * segmentCount).ceil()));

    for (var index = 0; index < segmentCount; index++) {
      canvas.drawArc(
        rect,
        firstStartAngle + (segmentStep * index),
        segmentSweep,
        false,
        trackPaint,
      );
    }
    for (var index = 0; index < filledSegments; index++) {
      canvas.drawArc(
        rect,
        firstStartAngle + (segmentStep * index),
        segmentSweep,
        false,
        progressPaint,
      );
    }
    canvas.drawCircle(center, radius - 4, Paint()..color = innerFillColor);
  }

  @override
  bool shouldRepaint(covariant _HomeDesktopProgressRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.progressColor != progressColor ||
        oldDelegate.innerFillColor != innerFillColor;
  }
}
