import '../../widgets/home_pool_action_label.dart';
import 'dart:math' as math;
import '../../widgets/home_nu8_background.dart';
import '../../../../providers/post_quantum_activation_provider.dart';
import '../../widgets/post_quantum_home.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/l10n/locale_typography.dart';
import '../../providers/home_activity_state.dart';
import '../../providers/home_initialization_provider.dart';
import '../../widgets/home_activity_skeleton.dart';
import '../../../activity/widgets/deferred_gift_card_recovery.dart';
import 'dart:async';

import '../../../../providers/app_security_provider.dart';
import '../../../../providers/voting/voting_participation_provider.dart';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/config/swap_feature_config.dart';
import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/feedback/app_review.dart';
import '../../../../core/formatting/sync_status_label.dart';
import '../../../../core/config/network_config.dart';
import '../../../../core/formatting/zec_amount.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/layout/mobile/app_mobile_tab_bar.dart';
import '../../../../core/layout/mobile/mobile_top_nav_account.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/layout/mobile/mobile_navigation_scope.dart';
import '../../../../core/layout/mobile/mobile_tab_root_scroll_fades.dart';
import '../../../../core/navigation/mobile_sidebar_route_observer.dart';
import '../../../../core/navigation/route_stack.dart';
import '../../../../core/privacy/privacy_mask.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/block_spacing_provider.dart';
import '../../../../providers/enhance_pir_provider.dart';
import '../../../activity/transaction_completeness.dart';
import '../../../activity/widgets/private_check_notice.dart';
import '../../../../providers/voting/voting_home_entry_provider.dart';
import '../../../../providers/voting/voting_home_cache_provider.dart';
import '../../../../providers/voting/voting_config_source_provider.dart';
import '../../../../providers/migration_send_gate_provider.dart';
import '../../../../providers/privacy_mode_provider.dart';
import '../../../../providers/rpc_endpoint_provider.dart';
import '../../../../providers/sync_failure.dart';
import '../../../../providers/sync_keep_awake_provider.dart';
import '../../../../providers/sync_display_progress_provider.dart';
import '../../../../providers/sync_provider.dart';
import '../../../../providers/pending_activity_evidence_provider.dart';
import '../../../../providers/zec_price_change_provider.dart';
import '../../../../rust/api/sync.dart' as rust_sync;
import '../../../accounts/widgets/mobile/mobile_accounts_sheet.dart';
import '../../../activity/activity_feed_sections.dart';
import '../../../activity/gift_card_activity_index.dart';
import '../../../activity/models/activity_row_data.dart';
import '../../../activity/activity_eta_provider.dart';
import '../../../activity/activity_row_mapper.dart';
import '../../../activity/screens/mobile/mobile_transaction_status_screen.dart';
import '../../../activity/swap_activity_row_items_provider.dart';
import '../../../activity/swap_activity_row_mapper.dart';
import '../../../activity/widgets/activity_feed.dart';
import '../../../migration/models/mobile_ironwood_migration_status_entry.dart';
import '../../../migration/models/mobile_ironwood_migration_attention_state.dart';
import '../../../migration/providers/ironwood_migration_announcement_provider.dart';
import '../../../migration/widgets/mobile/mobile_ironwood_migration_attention.dart';
import '../../../migration/providers/ironwood_migration_coordinator_provider.dart';
import '../../../migration/widgets/mobile/mobile_ironwood_migration_announcement_sheet.dart';
import '../../../receive/widgets/mobile/receive_options_sheet.dart';
import '../../../swap/models/swap_activity_navigation.dart';
import '../../../swap/providers/swap_payout_discovery_provider.dart';
import '../../../swap/providers/swap_state_provider.dart';
import '../../../swap/widgets/swap_activity_status_auto_refresh.dart';
import '../../services/home_displayed_balance.dart';
import '../../services/transparent_balance_display.dart';
import '../../widgets/mobile/shield/mobile_shield_backdrop.dart';
import '../../providers/backup_reminder_provider.dart';
import '../../providers/nu7_announcement_provider.dart';
import '../../widgets/nu7_announcement.dart';
import '../../widgets/mobile_home_carousel.dart';
import '../../../activity/private_details_marked_provider.dart';

/// Mobile home tab: shielded balance card, send/receive actions, and
/// up to ten recent activity rows — Figma `HOME` section frames
/// `Home Default` (4394:88353), `Home NO Activity NO Balance`
/// (4394:90024), and `Importing` (4394:88886).
class MobileHomeScreen extends ConsumerWidget {
  const MobileHomeScreen({super.key});

  static const _recentActivityLimit = 10;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountState = ref.watch(accountProvider).value;
    final activeAccountUuid = accountState?.activeAccountUuid;
    final sync = (ref.watch(syncProvider).value ?? SyncState()).scopedToAccount(
      activeAccountUuid,
    );
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final ironwoodMigrationCta = ref.watch(
      ironwoodHomeMigrationPresentationProvider,
    );
    final isCurrentHomeRoute = GoRouterState.of(context).uri.path == '/home';

    final isImporting = ref
        .watch(homeInitializationPresentationProvider)
        .showImporting;

    return SwapActivityStatusAutoRefresh(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (isImporting)
            const _ImportingBackground()
          else if (ref.watch(postQuantumActiveProvider))
            const Positioned.fill(child: HomeNu8Background()),
          SafeArea(
            bottom: false,
            child: Column(
              children: [
                Builder(
                  builder: (context) =>
                      MobileNavigationScope.isSidebarOf(context)
                      ? MobileTopNav.back(
                          title: context.l10n.navHome,
                          // Tab roots keep the large serif title.
                          titleStyle: AppTypography.headlineLarge,
                        )
                      : MobileTopNavAccount(
                          showSyncStatus: !isImporting,
                          onAccountTap: () => showMobileAccountsSheet(context),
                        ),
                ),
                Expanded(
                  // VZR-74: dissolve scrolled content under the top nav
                  // with a soft eased fade instead of a hard clip line, and
                  // let rows fade out as they pass under the tab bar.
                  child: MobileTabRootScrollFades(
                    child: isImporting
                        ? const _MobileHomeImportingProgress()
                        : _HomeContent(
                            sync: sync,
                            activeAccountUuid: activeAccountUuid,
                            privacyModeEnabled: privacyModeEnabled,
                            ironwoodMigrationCta: ironwoodMigrationCta,
                            onTogglePrivacyMode: () =>
                                ref.read(privacyModeProvider.notifier).toggle(),
                          ),
                  ),
                ),
              ],
            ),
          ),
          const _SyncKeepAwakePromptHost(),
          const _IronwoodMigrationAnnouncementHost(),
          const _Nu7AnnouncementHost(),
          // TODO(backup-reminder): mount the backup reminder here. Tony Yoon
          // is building the version that asks a new user to back up their
          // secret passphrase; integrate it beside the NU7 announcement, which
          // already waits for Home to be the visible route.
          _IronwoodMigrationAttentionMountGate(
            isHomeCurrent: isCurrentHomeRoute,
          ),
        ],
      ),
    );
  }
}

enum _IronwoodAttentionAction { openMigration, later }

class _IronwoodMigrationAttentionMountGate extends StatefulWidget {
  const _IronwoodMigrationAttentionMountGate({required this.isHomeCurrent});

  final bool isHomeCurrent;

  @override
  State<_IronwoodMigrationAttentionMountGate> createState() =>
      _IronwoodMigrationAttentionMountGateState();
}

class _IronwoodMigrationAttentionMountGateState
    extends State<_IronwoodMigrationAttentionMountGate> {
  bool _hasMountedHost = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.isHomeCurrent) return const SizedBox.shrink();
    final evaluateInitialEntry = !_hasMountedHost;
    _hasMountedHost = true;
    return Stack(
      children: [
        _IronwoodMigrationAttentionHost(
          key: const ValueKey('mobile_home_migration_attention_host'),
          evaluateInitialEntry: evaluateInitialEntry,
        ),
        const _IronwoodMigrationCompletionHost(
          key: ValueKey('mobile_home_migration_completion_host'),
        ),
      ],
    );
  }
}

/// Opens the migration completion screen once for a run that finished while
/// the user was elsewhere.
///
/// A migration normally completes in the background, and the home CTA hides
/// itself once the run is complete, so without this the result screen is only
/// reachable by standing on the status screen at the moment the phase flips.
/// The status screen records the run as seen when it renders, so this navigates
/// at most once per completed run.
class _IronwoodMigrationCompletionHost extends ConsumerStatefulWidget {
  const _IronwoodMigrationCompletionHost({super.key});

  @override
  ConsumerState<_IronwoodMigrationCompletionHost> createState() =>
      _IronwoodMigrationCompletionHostState();
}

/// Completions this session already routed to.
///
/// The host is unmounted whenever home is not the current route, so a
/// widget-local guard forgets the moment the user returns from the completion
/// screen. Keeping it in the provider scope bounds the routing to once per run
/// per session even if recording the run as seen fails.
final _ironwoodMigrationRoutedCompletionsProvider = Provider<Set<String>>(
  (_) => <String>{},
);

class _IronwoodMigrationCompletionHostState
    extends ConsumerState<_IronwoodMigrationCompletionHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _evaluate(ref.read(ironwoodMigrationCompletionProvider));
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(ironwoodMigrationCompletionProvider, (_, next) {
      _evaluate(next);
    });
    return const SizedBox.shrink();
  }

  void _evaluate(AsyncValue<IronwoodMigrationCompletionState> completionAsync) {
    if (!mounted) return;
    // A refresh keeps serving the previous value, and recording the run as seen
    // triggers exactly such a refresh. Acting on that stale value would route
    // back to a completion the user has already been shown.
    if (completionAsync.isLoading || completionAsync.hasError) return;
    final completion = completionAsync.value;
    if (completion == null || !completion.visible) return;
    final network = completion.network;
    final accountUuid = completion.accountUuid;
    final completionId = completion.completionId;
    if (network == null || accountUuid == null || completionId == null) return;
    // Only present the account the user is actually on. Switching accounts must
    // not drag them into another account's result screen.
    if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
      return;
    }
    if (!_isForeground) return;
    final key = '$network:$accountUuid:$completionId';
    final routed = ref.read(_ironwoodMigrationRoutedCompletionsProvider);
    if (routed.contains(key)) return;
    if (!_isOnHome()) return;
    // A tap that is already opening another screen has not committed its route
    // when this fires, which is how the completion screen ended up layered over
    // whatever the user had just asked for. Re-check everything on the next
    // frame and yield to that navigation if it happened.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || routed.contains(key) || !_isForeground) return;
      if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        return;
      }
      if (!_isOnHome()) return;
      routed.add(key);
      context.go('/migration/complete');
    });
  }

  /// Whether home is the screen the user is actually looking at.
  ///
  /// `GoRouterState.of` resolves the nearest enclosing page, and this host
  /// lives inside a `StatefulShellRoute.indexedStack` branch that stays mounted
  /// behind other tabs and under pushed routes. It therefore keeps reporting
  /// `/home` no matter where the user navigated, which made the guard vacuous.
  /// The router's current configuration is the actual location.
  bool _isOnHome() {
    return GoRouter.of(context).routerDelegate.currentConfiguration.uri.path ==
        '/home';
  }

  /// Routing is a foreground courtesy. A wake in the background must not move
  /// the user's place in the app.
  bool get _isForeground {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }
}

class _IronwoodMigrationAttentionHost extends ConsumerStatefulWidget {
  const _IronwoodMigrationAttentionHost({
    required this.evaluateInitialEntry,
    super.key,
  });

  final bool evaluateInitialEntry;

  @override
  ConsumerState<_IronwoodMigrationAttentionHost> createState() =>
      _IronwoodMigrationAttentionHostState();
}

class _IronwoodMigrationAttentionHostState
    extends ConsumerState<_IronwoodMigrationAttentionHost> {
  AppLifecycleListener? _lifecycleListener;
  bool _showing = false;
  bool _wasBackgrounded = false;
  bool _resumeRefreshInProgress = false;
  late bool _initialEvaluationPending;

  @override
  void initState() {
    super.initState();
    _initialEvaluationPending = widget.evaluateInitialEntry;
    _lifecycleListener = AppLifecycleListener(
      onHide: _markBackgrounded,
      onPause: _markBackgrounded,
      onResume: _resumeIfNeeded,
    );
    if (_initialEvaluationPending) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _evaluateInitialEntry(),
      );
    }
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(syncProvider, (_, _) => _evaluateInitialEntry());
    ref.listen(
      ironwoodHomeMigrationPresentationProvider,
      (_, _) => _evaluateInitialEntry(),
    );
    return const SizedBox.shrink();
  }

  void _evaluateInitialEntry() {
    if (!mounted || !_initialEvaluationPending) return;
    if (ref.read(syncProvider).value == null) return;
    final cta = ref.read(ironwoodHomeMigrationPresentationProvider);
    if (!cta.visible &&
        ref.read(ironwoodPostMigrationStateProvider).isLoading) {
      return;
    }
    _initialEvaluationPending = false;
    _evaluate();
  }

  void _evaluate() {
    if (!mounted || _showing || _resumeRefreshInProgress) return;
    if (GoRouterState.of(context).uri.path != '/home') return;
    final cta = ref.read(ironwoodHomeMigrationPresentationProvider);
    final stopped = cta.mode == IronwoodHomeMigrationCtaMode.stopped;
    if (cta.mode != IronwoodHomeMigrationCtaMode.resume && !stopped) return;
    final accountUuid = cta.accountUuid;
    final runId = mobileIronwoodMigrationAttentionRunId(cta.status);
    final sync = ref.read(syncProvider).value;
    if (accountUuid == null || runId == null) return;
    final attention = mobileIronwoodMigrationAttention(
      cta.status,
      currentHeight: _mobileIronwoodSafelyObservedHeight(sync),
      broadcastHeight: _mobileIronwoodObservedBroadcastHeight(sync),
      isKeystone: ref
          .read(accountProvider.notifier)
          .isKeystoneAccount(accountUuid),
      blockSpacing: ref.read(blockSpacingProvider),
    );
    if (attention == null) return;
    final fingerprint = mobileIronwoodMigrationAttentionFingerprint(
      accountUuid: accountUuid,
      runId: runId,
      status: cta.status!,
      attention: attention,
    );
    if (ref
        .read(mobileIronwoodMigrationAttentionSessionProvider)
        .contains(fingerprint)) {
      return;
    }
    ref
        .read(mobileIronwoodMigrationAttentionSessionProvider.notifier)
        .markSeen(fingerprint);
    unawaited(_show(attention));
  }

  void _markBackgrounded() {
    _wasBackgrounded = true;
  }

  void _resumeIfNeeded() {
    if (!_wasBackgrounded) return;
    _wasBackgrounded = false;
    unawaited(_refreshAfterResume());
  }

  Future<void> _refreshAfterResume() async {
    if (_resumeRefreshInProgress) return;
    _resumeRefreshInProgress = true;
    var refreshed = false;
    try {
      await ref
          .read(ironwoodMigrationCoordinatorProvider.notifier)
          .synchronizeAndReconcileAfterReentry();
      refreshed = true;
    } catch (_) {
      // Fail closed: do not re-present an attention modal from the status
      // snapshot that existed before the app was backgrounded.
    } finally {
      _resumeRefreshInProgress = false;
    }
    if (!mounted || !refreshed) return;
    _evaluate();
  }

  Future<void> _show(MobileIronwoodMigrationAttention attention) async {
    _showing = true;
    try {
      final action = await showAppMobileSheet<_IronwoodAttentionAction>(
        context: context,
        builder: (sheetContext) {
          return MobileIronwoodMigrationAttentionSheetBody(
            kind: attention.kind,
            count: attention.count,
            onOpenMigration: () => Navigator.of(
              sheetContext,
            ).pop(_IronwoodAttentionAction.openMigration),
            onLater: () =>
                Navigator.of(sheetContext).pop(_IronwoodAttentionAction.later),
          );
        },
      );
      if (!mounted) return;
      if (action == _IronwoodAttentionAction.openMigration) {
        // The stopped sheet's button says "Move remaining balance".
        if (attention.kind ==
            MobileIronwoodMigrationAttentionKind.upgradeStopped) {
          context.push('/migration/options');
        } else {
          context.push(
            '/migration/private/status',
            extra: const MobileIronwoodMigrationStatusEntry(),
          );
        }
      }
    } finally {
      _showing = false;
    }
  }
}

enum _IronwoodAnnouncementAction { startMigration }

class _IronwoodMigrationAnnouncementHost extends ConsumerStatefulWidget {
  const _IronwoodMigrationAnnouncementHost();

  @override
  ConsumerState<_IronwoodMigrationAnnouncementHost> createState() =>
      _IronwoodMigrationAnnouncementHostState();
}

class _IronwoodMigrationAnnouncementHostState
    extends ConsumerState<_IronwoodMigrationAnnouncementHost> {
  bool _showing = false;
  String? _shownFor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _evaluate(ref.read(ironwoodMigrationAnnouncementProvider).value);
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(ironwoodMigrationAnnouncementProvider, (_, next) {
      _evaluate(next.value);
    });
    return const SizedBox.shrink();
  }

  void _evaluate(IronwoodMigrationAnnouncementState? announcement) {
    if (announcement == null || !announcement.visible || _showing) return;
    final network = announcement.network;
    final accountUuid = announcement.accountUuid;
    if (network == null || accountUuid == null) return;
    final key = '$network:$accountUuid';
    if (_shownFor == key) return;
    _shownFor = key;
    unawaited(_show(announcement));
  }

  Future<void> _show(IronwoodMigrationAnnouncementState announcement) async {
    _showing = true;
    try {
      final action = await showAppMobileSheet<_IronwoodAnnouncementAction>(
        context: context,
        builder: (sheetContext) => MobileIronwoodMigrationAnnouncementSheet(
          onStartMigration: () => Navigator.of(
            sheetContext,
          ).pop(_IronwoodAnnouncementAction.startMigration),
          onOpenReleaseNotes: () => unawaited(_openReleaseNotes()),
        ),
      );
      if (!mounted) return;
      if (action == _IronwoodAnnouncementAction.startMigration) {
        context.push('/migration/intro');
      }
      await _markSeen(announcement);
    } finally {
      _showing = false;
    }
  }

  Future<void> _markSeen(
    IronwoodMigrationAnnouncementState announcement,
  ) async {
    final network = announcement.network;
    final accountUuid = announcement.accountUuid;
    if (network == null || accountUuid == null) return;
    try {
      await ref
          .read(ironwoodMigrationAnnouncementStoreProvider)
          .markSeen(network: network, accountUuid: accountUuid);
    } catch (_) {
      return;
    }
    if (mounted) ref.invalidate(ironwoodMigrationAnnouncementProvider);
  }

  Future<void> _openReleaseNotes() async {
    final uri = Uri.parse(kIronwoodMigrationReleaseNotesUrl);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // The announcement remains open so the user can retry.
    }
  }
}

/// Shows the NU7 announcement once per network while home is visible and
/// uncovered.
class _Nu7AnnouncementHost extends ConsumerStatefulWidget {
  const _Nu7AnnouncementHost();

  @override
  ConsumerState<_Nu7AnnouncementHost> createState() =>
      _Nu7AnnouncementHostState();
}

class _Nu7AnnouncementHostState extends ConsumerState<_Nu7AnnouncementHost> {
  bool _showing = false;
  String? _shownFor;
  GoRouter? _router;
  late final MobileSidebarRouteObserver _popups;

  @override
  void initState() {
    super.initState();
    // Root sheets and dialogs do not change the router's location.
    _popups = ref.read(mobileSidebarRouteObserverProvider)
      ..addListener(_scheduleEvaluate);
    _scheduleEvaluate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.of(context);
    if (identical(_router, router)) return;
    _router?.routerDelegate.removeListener(_scheduleEvaluate);
    _router = router;
    router.routerDelegate.addListener(_scheduleEvaluate);
  }

  @override
  void dispose() {
    _router?.routerDelegate.removeListener(_scheduleEvaluate);
    _popups.removeListener(_scheduleEvaluate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(nu7AnnouncementProvider, (_, _) => _evaluate());
    return const SizedBox.shrink();
  }

  void _scheduleEvaluate() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) _evaluate();
      })
      ..ensureVisualUpdate();
  }

  void _evaluate() {
    final network = ref.read(nu7AnnouncementProvider).value?.network;
    if (network == null || _showing || _shownFor == network) return;
    // This branch stays mounted behind other tabs, pushed routes and sheets.
    if (_router?.routerDelegate.currentConfiguration.uri.path != '/home' ||
        !isRouteTopmost(context)) {
      return;
    }
    _shownFor = network;
    unawaited(_show(network));
  }

  Future<void> _show(String network) async {
    _showing = true;
    try {
      await showAppMobileSheet<void>(
        context: context,
        builder: (sheetContext) => SingleChildScrollView(
          child: Nu7AnnouncementContent(
            onClose: () => Navigator.of(sheetContext).pop(),
          ),
        ),
      );
      if (!mounted) return;
      try {
        await ref.read(nu7AnnouncementStoreProvider).markSeen(network);
      } catch (_) {
        return;
      }
      if (mounted) ref.invalidate(nu7AnnouncementProvider);
    } finally {
      _showing = false;
    }
  }
}

// The balance card's labels: the 16 / 17 mobile label metrics at regular
// weight. Tabular figures keep the live fiat value and 24h change from
// shifting width as their digits update.
const _mobileHomeCardLabelStyle = TextStyle(
  fontFamily: 'Geist',
  fontWeight: FontWeight.w400,
  fontSize: 16,
  height: 17 / 16,
  letterSpacing: -0.04,
  fontFeatures: [FontFeature.tabularFigures()],
);

// The balance at 40 / 44 and its ticker at 28 / 31 (were 45 / 48 and
// 32 / 33): a calmer hero that leaves the card more air. Shared with the
// Request ZEC QR step.
const _mobileHomeBalanceAmountStyle = TextStyle(
  fontFamily: 'Young Serif',
  fontWeight: FontWeight.w500,
  fontSize: 36,
  height: 1,
  fontFeatures: [FontFeature.enable('case')],
);
const _mobileHomeBalanceTickerStyle = TextStyle(
  fontFamily: 'Young Serif',
  fontWeight: FontWeight.w500,
  fontSize: 28,
  height: 30 / 28,
  letterSpacing: -0.28,
  fontFeatures: [FontFeature.enable('case')],
);

double _mobileHomeActionButtonHeight(BuildContext context) =>
    math.max(36, MediaQuery.textScalerOf(context).scale(17) + 16);

class _SyncKeepAwakePromptHost extends ConsumerStatefulWidget {
  const _SyncKeepAwakePromptHost();

  @override
  ConsumerState<_SyncKeepAwakePromptHost> createState() =>
      _SyncKeepAwakePromptHostState();
}

class _SyncKeepAwakePromptHostState
    extends ConsumerState<_SyncKeepAwakePromptHost> {
  SyncKeepAwakeEtaSample? _etaSample;
  DateTime? _promptRequestedForRun;
  var _showingPrompt = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _evaluateCurrentSync();
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(syncProvider, (_, next) {
      final sync = next.asData?.value;
      if (sync != null) _evaluateSync(sync);
    });
    ref.listen(syncKeepAwakeProvider, (previous, next) {
      _evaluateCurrentSync();
    });

    return const SizedBox.shrink();
  }

  void _evaluateCurrentSync() {
    final sync = ref.read(syncProvider).value;
    if (sync != null) _evaluateSync(sync);
  }

  void _evaluateSync(SyncState sync) {
    if (!sync.isSyncing ||
        sync.lastSyncStartedAt != _etaSample?.syncStartedAt) {
      _etaSample = null;
    }

    final estimate = estimateSyncKeepAwakeEta(
      sync,
      now: DateTime.now(),
      previousSample: _etaSample,
    );
    if (estimate.sample != null) {
      _etaSample = estimate.sample;
    }

    final startedAt = sync.lastSyncStartedAt;
    if (_showingPrompt ||
        startedAt == null ||
        _promptRequestedForRun == startedAt) {
      return;
    }
    final settings = ref.read(syncKeepAwakeProvider);
    if (settings.enabled ||
        settings.promptSeen ||
        estimate.remaining == null ||
        estimate.remaining! < kSyncKeepAwakePromptEtaThreshold) {
      return;
    }

    _promptRequestedForRun = startedAt;
    unawaited(_showPrompt());
  }

  Future<void> _showPrompt() async {
    _showingPrompt = true;
    try {
      await ref.read(syncKeepAwakeProvider.notifier).markPromptSeen();
      if (!mounted) return;
      final enableKeepAwake = await showAppMobileSheet<bool>(
        context: context,
        builder: (sheetContext) => _SyncKeepAwakePromptSheet(
          onKeepAwake: () => Navigator.of(sheetContext).pop(true),
          onMaybeLater: () => Navigator.of(sheetContext).pop(false),
        ),
      );
      if (!mounted || enableKeepAwake != true) return;
      await ref
          .read(syncKeepAwakeProvider.notifier)
          .setEnabled(true, markPromptSeen: false);
    } finally {
      if (mounted) {
        setState(() => _showingPrompt = false);
      } else {
        _showingPrompt = false;
      }
    }
  }
}

class _SyncKeepAwakePromptSheet extends StatelessWidget {
  const _SyncKeepAwakePromptSheet({
    required this.onKeepAwake,
    required this.onMaybeLater,
  });

  final VoidCallback onKeepAwake;
  final VoidCallback onMaybeLater;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bodyStyle = AppTypography.bodyMedium.copyWith(
      color: colors.text.accent,
    );

    return MobileModalScaffold(
      key: const ValueKey('mobile_sync_keep_awake_prompt_sheet'),
      title: context.l10n.homeKeepAwakeTitle,
      onClose: onMaybeLater,
      bodyGap: AppSpacing.xxs,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.l10n.homeKeepAwakeBody,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SyncKeepAwakePromptBullet(
                iconName: AppIcons.lock,
                text: context.l10n.homeKeepAwakeLockNote,
                textStyle: bodyStyle,
              ),
              const SizedBox(height: AppSpacing.xs),
              _SyncKeepAwakePromptBullet(
                iconName: AppIcons.cog,
                text: context.l10n.homeKeepAwakeSettingsNote,
                textStyle: bodyStyle.copyWith(fontWeight: FontWeight.w500),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            key: const ValueKey('mobile_sync_keep_awake_prompt_enable'),
            expand: true,
            constrainContent: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
            ),
            leading: const AppIcon(AppIcons.day),
            onPressed: onKeepAwake,
            child: Text(
              context.l10n.commonKeepScreenAwake,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('mobile_sync_keep_awake_prompt_later'),
            variant: AppButtonVariant.ghost,
            expand: true,
            constrainContent: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
            ),
            onPressed: onMaybeLater,
            child: Text(
              context.l10n.homeKeepAwakeLater,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncKeepAwakePromptBullet extends StatelessWidget {
  const _SyncKeepAwakePromptBullet({
    required this.iconName,
    required this.text,
    required this.textStyle,
  });

  final String iconName;
  final String text;
  final TextStyle textStyle;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 32,
          child: Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xxs),
            child: Center(
              child: AppIcon(
                iconName,
                size: 20,
                color: context.colors.icon.accent,
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.xxs),
        Expanded(child: Text(text, style: textStyle)),
      ],
    );
  }
}

class _ImportingBackground extends StatelessWidget {
  const _ImportingBackground();

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Image.asset(
        'assets/illustrations/home_importing_background.webp',
        key: const ValueKey('mobile_home_importing_background'),
        fit: BoxFit.cover,
        alignment: Alignment.topCenter,
      ),
    );
  }
}

class _MobileHomeImportingProgress extends ConsumerWidget {
  const _MobileHomeImportingProgress();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return _ImportingView(progress: ref.watch(syncDisplayPercentageProvider));
  }
}

class _HomeContent extends ConsumerStatefulWidget {
  const _HomeContent({
    required this.sync,
    required this.activeAccountUuid,
    required this.privacyModeEnabled,
    required this.ironwoodMigrationCta,
    required this.onTogglePrivacyMode,
  });

  final SyncState sync;
  final String? activeAccountUuid;
  final bool privacyModeEnabled;
  final IronwoodHomeMigrationCtaState ironwoodMigrationCta;
  final VoidCallback onTogglePrivacyMode;

  @override
  ConsumerState<_HomeContent> createState() => _HomeContentState();
}

class _HomeContentState extends ConsumerState<_HomeContent> {
  void _expectReviewVisit(String path) {
    expectAppReviewVisit(ref, path);
  }

  Future<T?> _pushUsedScreen<T>(String path, {Object? extra}) {
    _expectReviewVisit(path);
    return context.push<T>(path, extra: extra);
  }

  bool _isShieldingBalance = false;

  void _openTransactionStatus(
    BuildContext context,
    WidgetRef ref,
    rust_sync.TransactionInfo transaction, {
    GiftCardActivityMetadata? giftCard,
  }) {
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;

    _pushUsedScreen(
      Uri(
        path: '/activity/tx/${transaction.txidHex}',
        queryParameters: {'kind': transaction.txKind},
      ).toString(),
      extra: MobileTransactionStatusArgs(
        txidHex: transaction.txidHex,
        txKind: transaction.txKind,
        initialTransaction: transaction,
        sourceAccountUuid: accountUuid,
        giftCard: giftCard,
      ),
    );
  }

  ActivityEntry _transactionEntry(
    BuildContext context,
    WidgetRef ref,
    rust_sync.TransactionInfo transaction,
    GiftCardActivityMetadata? giftCard, {
    required bool privacyModeEnabled,
    required bool privateCheckNoticeShown,
  }) {
    return ActivityEntry(
      timestamp:
          giftCard?.activityTimestamp ??
          transactionActivityTimestamp(transaction),
      row: buildTransactionActivityRow(
        homeStyle: true,
        context: context,
        transaction: transaction,
        privateQueriesEnabled: ref.watch(privateDetailsMarkedProvider),
        privateCheckNoticeShown: privateCheckNoticeShown,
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
        giftCardClaimInFlight: giftCard?.isClaimInFlight ?? false,
        giftCardStableId: giftCard?.stableId,
        giftCardActivityTimestamp: giftCard?.activityTimestamp,
        giftCardDisplayPool: giftCard?.displayPool,
        privacyModeEnabled: privacyModeEnabled,
        dateOnlyTimestamp: true,
        onTap: () => unawaited(
          duringAppReviewBusy(ref, () async {
            _openTransactionStatus(
              context,
              ref,
              transaction,
              giftCard: giftCard,
            );
          }),
        ),
      ),
    );
  }

  void _openLoadedTransactionStatus(rust_sync.TransactionInfo transaction) {
    _pushUsedScreen(
      Uri(
        path: '/activity/tx/${transaction.txidHex}',
        queryParameters: {'kind': transaction.txKind},
      ).toString(),
      extra: MobileTransactionStatusArgs(
        txidHex: transaction.txidHex,
        txKind: transaction.txKind,
        initialTransaction: transaction,
        sourceAccountUuid: ref.read(accountProvider).value?.activeAccountUuid,
      ),
    );
  }

  Future<void> _openReceiveOptions() async {
    unawaited(AppHaptics.action());
    final option = await showReceiveOptionsSheet(context);
    if (!mounted || option == null) return;
    switch (option) {
      case ReceiveOption.receive:
        _pushUsedScreen('/receive');
      case ReceiveOption.redeemGiftCard:
        _pushUsedScreen('/payment-links?redeem=1');
    }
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
    _expectReviewVisit('/pay');
    unawaited(AppHaptics.action());
    router.push(
      '/pay',
      extra: const PayComposerNavigationArgs(preservePreparedComposer: true),
    );
  }

  Future<void> _shieldTransparentBalance() async {
    if (_isShieldingBalance) return;
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;
    final kind = ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(accountUuid);
    final route = switch (kind) {
      HardwareSignerKind.ledger => '/home/ledger-shield',
      HardwareSignerKind.keystone => '/home/keystone-shield',
      _ => '/home/shield',
    };
    final backdrop = MobileShieldBackdropHost.capture(context);
    setState(() => _isShieldingBalance = true);
    try {
      await context.push<void>(route, extra: backdrop);
    } finally {
      backdrop?.dispose();
      if (mounted) {
        setState(() => _isShieldingBalance = false);
      }
    }
  }

  String? _absorbedReceiveAmountText(rust_sync.TransactionInfo? transaction) {
    if (transaction == null) return null;
    final amount = transaction.displayAmount;
    if (amount == BigInt.zero) return null;
    return ZecAmount.fromZatoshi(amount).signedActivity.toString();
  }

  @override
  Widget build(BuildContext context) {
    final sync = widget.sync;
    final activeAccountUuid = widget.activeAccountUuid;
    final privacyModeEnabled = widget.privacyModeEnabled;
    final migrationRequired =
        widget.ironwoodMigrationCta.mode == IronwoodHomeMigrationCtaMode.start;
    final migrationInProgress =
        widget.ironwoodMigrationCta.mode == IronwoodHomeMigrationCtaMode.resume;
    // Same predicate as before, now owned by `migrationSendGateProvider` so
    // the payment-URI drain in `app.dart` cannot drift away from what this
    // button does.
    final sendDisabled = ref.watch(migrationSendGateProvider);
    final shieldedBalance = migrationRequired
        ? sync.displayOrchardBalance + sync.displayOrchardPendingBalance
        : homeDisplayedBalance(sync, ironwoodOnly: false);
    final transparentBalance = TransparentBalanceDisplay.of(sync);
    final hasBalance =
        shieldedBalance > BigInt.zero ||
        (transparentBalance.amount ?? BigInt.zero) > BigInt.zero;
    final zecUsdUnitPrice = ref.watch(zecHomeUsdUnitPriceProvider);
    final fiatBalanceText = _mobileHomeFiatTextForZatoshi(
      shieldedBalance,
      zecUsdUnitPrice: zecUsdUnitPrice,
    );
    final shieldedFiatBalanceText =
        privacyModeEnabled && fiatBalanceText != null
        ? fixedPrivacyMask()
        : fiatBalanceText;
    final priceChange24hPct = ref.watch(zecPriceChange24hPctProvider);
    final payEnabled = ref.watch(swapFeatureEnabledProvider);
    final showPayEntry =
        payEnabled &&
        (!migrationInProgress || sync.ironwoodBalance > BigInt.zero);
    final migrationAttention = mobileIronwoodMigrationAttention(
      widget.ironwoodMigrationCta.status,
      currentHeight: _mobileIronwoodSafelyObservedHeight(sync),
      broadcastHeight: _mobileIronwoodObservedBroadcastHeight(sync),
      isKeystone:
          activeAccountUuid != null &&
          ref
              .read(accountProvider.notifier)
              .isKeystoneAccount(activeAccountUuid),
      blockSpacing: ref.watch(blockSpacingProvider),
    );

    final uuid = activeAccountUuid;
    final giftCardSource = uuid == null
        ? null
        : ref.watch(giftCardActivityIndexProvider(uuid));
    // Like Activity, Home leaves swaps out while the feature is off.
    final swapSource = uuid == null || !payEnabled
        ? null
        : ref.watch(swapActivityRowItemsProvider(uuid));
    final giftCardActivityIndex =
        giftCardSource?.value ?? GiftCardActivityIndex.empty;
    final swapItems = swapSource?.value ?? const <SwapActivityRowItem>[];
    final absorption = sync.recentTransactions.isEmpty
        ? SwapActivityLegAbsorption.empty
        : matchSwapActivityLegAbsorption(
            swapItems: swapItems,
            transactions: sync.recentTransactions,
          );
    final swapReceiveTxByIntent = absorption.receiveTxByIntent;
    // Home checks the payout only of a swap it shows, so it builds that row
    // again with the check once sorting shows which rows those are.
    ActivityRowData swapRow(SwapActivityRowItem item, {bool shown = false}) =>
        buildSwapActivityRow(
          context: context,
          item: item,
          privacyModeEnabled: privacyModeEnabled,
          dateOnlyTimestamp: true,
          onTap: () => _pushUsedScreen(
            swapActivityDetailUri(
              intentId: item.intentId,
              returnTarget: SwapActivityReturnTarget.home,
            ).toString(),
          ),
          receivedAmountText: _absorbedReceiveAmountText(
            swapReceiveTxByIntent[item.intentId],
          ),
          onReceivedLegTap: switch (swapReceiveTxByIntent[item.intentId]) {
            null => null,
            final tx => () => _openLoadedTransactionStatus(tx),
          },
          findingPayout:
              shown &&
              swapReceiveTxByIntent[item.intentId] == null &&
              watchSwapFindingPayout(
                ref,
                accountUuid: uuid,
                awaitingTxids: item.payoutAwaitingDiscovery,
              ),
        );
    ActivityEntry transactionEntry(
      ({rust_sync.TransactionInfo tx, GiftCardActivityMetadata? giftCard})
      listed, {
      bool privateCheckNoticeShown = false,
    }) => _transactionEntry(
      context,
      ref,
      listed.tx,
      listed.giftCard,
      privacyModeEnabled: privacyModeEnabled,
      privateCheckNoticeShown: privateCheckNoticeShown,
    );
    final listedTransactions = [
      for (final tx in giftCardActivityIndex.withPendingClaims(
        sync.recentTransactions,
      ))
        if (!absorption.absorbs(tx))
          (
            tx: tx,
            giftCard: giftCardActivityIndex.metadataFor(
              tx,
              transactions: sync.recentTransactions,
            ),
          ),
    ];
    final transactionEntries = {
      for (final item in listedTransactions) transactionEntry(item): item,
    };
    final entries = <ActivityEntry>[
      ...transactionEntries.keys,
      for (final item in swapItems)
        ActivityEntry(timestamp: item.activityTimestamp, row: swapRow(item)),
    ]..sort(compareActivityEntries);
    final shownEntries = entries
        .take(MobileHomeScreen._recentActivityLimit)
        .toList();
    // The notice speaks only for the rows Home shows.
    final notice = privateCheckNotice(
      [for (final entry in shownEntries) ?transactionEntries[entry]?.tx],
      privateQueriesEnabled: ref.watch(enhancePirProvider),
      stop: sync.transparentStop,
    );
    final swapItemsByRowId = {
      for (final item in swapItems) item.stableId: item,
    };
    final recentRows = [
      for (final entry in shownEntries)
        switch ((
          swapItemsByRowId[entry.row.stableId],
          transactionEntries[entry],
        )) {
          (final item?, _) => swapRow(item, shown: true),
          // A row the notice covers drops its own label.
          (_, final listed?) when notice != null => transactionEntry(
            listed,
            privateCheckNoticeShown: true,
          ).row,
          _ => entry.row,
        },
    ];

    final initialPresentation = ref.watch(
      homeInitializationPresentationProvider,
    );
    final activityState =
        initialPresentation.activityUnavailable && recentRows.isEmpty
        ? HomeActivityState.unavailable
        : homeActivityState(
            accountUuid: activeAccountUuid,
            sync: sync,
            hasRows: recentRows.isNotEmpty,
            localSources: [?giftCardSource, ?swapSource],
          );
    final activityLoading = activityState == HomeActivityState.loading;

    // The actions inherit the dark theme on both cards. Its secondary fill
    // blends into the light theme's card, so use the desktop tint there.
    final secondaryTint = context.appTheme == AppThemeData.light
        ? AppThemeData.dark.colors.text.homeCard
        : null;

    final content = ListView(
      // Same insets as the other tab roots: 12px under the top nav, so the
      // header and the first card hold still when switching tabs.
      padding: EdgeInsets.fromLTRB(
        16,
        AppSpacing.s,
        16,
        MobileNavigationScope.bottomClearanceOf(
          context,
          kMobileTabBarHeight + AppSpacing.lg,
        ),
      ),
      children: [
        if (sync.failure?.kind == SyncFailureKind.privateStatusCoverage) ...[
          _PrivateStatusCoverageNotice(
            message: sync.failure!.userMessage(context.l10n),
            onSettings: () {
              _expectReviewVisit('/settings');
              context.go('/settings');
            },
          ),
          const SizedBox(height: AppSpacing.s),
        ],
        Column(
          children: [
            _BalanceCard(
              actions: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: AppSpacing.sm),
                  if (hasBalance || !sync.hasDisplayBalance)
                    _BalanceActions(
                      secondaryTint: secondaryTint,
                      onSend: sendDisabled
                          ? null
                          : () {
                              unawaited(AppHaptics.action());
                              _pushUsedScreen('/send');
                            },
                      onReceive: () => unawaited(_openReceiveOptions()),
                      // Pay remains available when iOS hides Swap navigation.
                      onPay: showPayEntry
                          ? () => duringAppReviewBusy(ref, _openPay)
                          : null,
                    )
                  else
                    AppButton(
                      // Same key as the funded-state Receive button — only one
                      // of the two renders at a time.
                      key: const ValueKey('mobile_home_receive'),
                      expand: true,
                      constrainContent: true,
                      onPressed: () => unawaited(_openReceiveOptions()),
                      leading: const _ButtonIcon(AppIcons.addNew),
                      height: _mobileHomeActionButtonHeight(context),
                      child: Text(
                        context.l10n.homeReceiveFirstZec,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
              balanceText: !sync.hasDisplayBalance
                  ? '—'
                  : privacyModeEnabled
                  ? fixedPrivacyMask()
                  : ZecAmount.fromZatoshi(
                      shieldedBalance,
                    ).compactBalance.amountText,
              fiatBalanceText: shieldedFiatBalanceText,
              priceChange24hPct: priceChange24hPct,
              transparentBalanceText: transparentBalance.text(
                context.l10n,
                (amount) =>
                    ZecAmount.fromZatoshi(amount).compactBalance.amountText,
              ),
              transparentBalanceHint: transparentBalance.hint(context.l10n),
              hasTransparentBalance: transparentBalance.visible,
              canShieldBalance: sync.canShieldTransparentBalance,
              isShieldingBalance: _isShieldingBalance,
              privacyModeEnabled: privacyModeEnabled,
              ironwoodMigrationCta: widget.ironwoodMigrationCta,
              balanceDisabled: migrationRequired,
              onTogglePrivacyMode: widget.onTogglePrivacyMode,
              onIronwoodMigrationTap: () {
                final target = switch (widget.ironwoodMigrationCta.mode) {
                  IronwoodHomeMigrationCtaMode.start => '/migration/intro',
                  IronwoodHomeMigrationCtaMode.resume ||
                  IronwoodHomeMigrationCtaMode.stopped =>
                    '/migration/private/status',
                  IronwoodHomeMigrationCtaMode.hidden => null,
                };
                if (target != null) context.push(target);
              },
              onShieldBalancePressed: () => unawaited(
                duringAppReviewBusy(ref, _shieldTransparentBalance),
              ),
            ),
            const PostQuantumHomeBanner(),
            const _MobileSetupCarousel(),
            const _MobileVotingEntry(),
            if (widget.ironwoodMigrationCta.visible) ...[
              const SizedBox(height: AppSpacing.s),
              MobileIronwoodMigrationBanner(
                inProgress: migrationInProgress,
                preparing: isIronwoodMigrationPreparingPhase(
                  widget.ironwoodMigrationCta.status?.phase,
                ),
                waitingForConfirmation:
                    sync.displayOrchardHoldingsBalance == BigInt.zero &&
                    isIronwoodMigrationWaitingForConfirmation(
                      widget.ironwoodMigrationCta.status,
                    ),
                attentionKind: migrationAttention?.kind,
                actionNeededCount: migrationAttention?.count ?? 0,
                remainingText: _mobileIronwoodRemainingAmountText(
                  sync,
                  privacyModeEnabled: privacyModeEnabled,
                ),
                onTap: () {
                  final target = migrationRequired
                      ? '/migration/intro'
                      : '/migration/private/status';
                  context.push(target);
                },
              ),
            ],
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        if (recentRows.isEmpty && !activityLoading)
          _EmptyActivity(
            isUnavailable: activityState == HomeActivityState.unavailable,
          )
        else
          Padding(
            key: const ValueKey('mobile_home_activity_list'),
            // Rows and their header share the page margin with the
            // balance card and the action buttons above.
            padding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: AppSpacing.s,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _RecentActivityHeader(
                  onSeeAll: () {
                    _expectReviewVisit('/activity');
                    context.go('/activity');
                  },
                ),
                // Mounted with the rows, so it never slides in on load.
                if (!activityLoading)
                  PrivateCheckNoticeSlot(
                    notice: notice,
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                  ),
                const SizedBox(height: AppSpacing.md),
                Semantics(
                  label: activityLoading
                      ? context.l10n.commonLoadingActivity
                      : null,
                  child: Column(
                    children: [
                      for (
                        var i = 0;
                        i <
                            (activityLoading
                                ? homeActivitySkeletonCount
                                : recentRows.length);
                        i++
                      ) ...[
                        if (i > 0) const SizedBox(height: AppSpacing.sm),
                        if (activityLoading)
                          HomeActivitySkeletonRow(
                            homeStyle: true,
                            key: ValueKey('mobile_home_activity_skeleton_$i'),
                          )
                        else
                          KeyedSubtree(
                            key: ValueKey('mobile_home_activity_row_$i'),
                            child: ActivityFeedRowGroup(
                              row: recentRows[i],
                              homeStyle: true,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    return DeferredGiftCardRecovery(
      accountUuid: activeAccountUuid,
      ready:
          activityState == HomeActivityState.rows ||
          activityState == HomeActivityState.empty,
      child: content,
    );
  }
}

class _PrivateStatusCoverageNotice extends StatelessWidget {
  const _PrivateStatusCoverageNotice({
    required this.message,
    required this.onSettings,
  });

  final String message;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: const ValueKey('mobile_private_status_coverage_notice'),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        boxShadow: mobileSurfaceShadows(colors),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppIcon(AppIcons.warning, size: 20, color: colors.text.warning),
              const SizedBox(width: AppSpacing.s),
              Expanded(
                child: Text(
                  message,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.warning,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            key: const ValueKey('mobile_private_status_coverage_settings'),
            variant: AppButtonVariant.secondary,
            onPressed: onSettings,
            child: Text(context.l10n.navSettings),
          ),
        ],
      ),
    );
  }
}

/// Route/lifecycle triggers check for voting changes; the minute timer only
/// reevaluates cached deadlines. Participation retries require an event such
/// as Home reentry, foregrounding, or sync completion.
class _MobileVotingEntry extends ConsumerStatefulWidget {
  const _MobileVotingEntry();

  @override
  ConsumerState<_MobileVotingEntry> createState() => _MobileVotingEntryState();
}

class _MobileVotingEntryState extends ConsumerState<_MobileVotingEntry> {
  late final AppLifecycleListener _lifecycle;
  Timer? _timer;
  bool _foreground = true;
  bool _homeCurrent = false;
  int _participationEpoch = 0;
  GoRouter? _router;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        if (!_foreground) _participationEpoch++;
        if (_foreground) _refresh();
      },
    );
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted && _foreground && _homeCurrent) {
        ref.invalidate(votingHomeEntryVisibleProvider);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final router = GoRouter.of(context);
    if (!identical(_router, router)) {
      _router?.routerDelegate.removeListener(_routeChanged);
      _router = router;
      router.routerDelegate.addListener(_routeChanged);
    }
    _routeChanged();
  }

  void _routeChanged() {
    final current =
        _router?.routerDelegate.currentConfiguration.uri.path == '/home';
    if (current && !_homeCurrent) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    }
    if (!current && _homeCurrent) _participationEpoch++;
    _homeCurrent = current;
  }

  void _refresh() {
    if (!mounted || !_foreground || !_homeCurrent) return;
    ref.invalidate(votingHomeEntryVisibleProvider);
    unawaited(
      ref
          .read(votingHomeRefreshActionProvider)()
          .then((_) => _checkParticipation()),
    );
  }

  Future<void> _checkParticipation() async {
    if (!mounted || !_foreground || !_homeCurrent) return;
    final epoch = _participationEpoch;
    await ref
        .read(votingParticipationProvider)
        .checkHomeCandidates(
          isHomeCurrent: () =>
              mounted &&
              _foreground &&
              _homeCurrent &&
              epoch == _participationEpoch,
        );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _router?.routerDelegate.removeListener(_routeChanged);
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(votingConfigSourceProvider.select((s) => s.value?.sourceUrl), (
      _,
      _,
    ) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    });
    ref.listen(rpcEndpointProvider.select((s) => s.networkName), (_, _) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    });
    void schedule() => WidgetsBinding.instance.addPostFrameCallback(
      (_) => _checkParticipation(),
    );
    ref.listen(votingHomeCacheProvider, (_, _) => schedule());
    ref.listen(
      accountProvider.select((s) => s.value?.activeAccountUuid),
      (_, _) => schedule(),
    );
    ref.listen(
      appSecurityProvider.select((s) => s.requiresUnlock),
      (_, _) => schedule(),
    );
    ref.listen(
      syncProvider.select(
        (s) => (s.value?.isSyncing, s.value?.lastSyncCompletedAt),
      ),
      (_, _) => schedule(),
    );
    if (!ref.watch(votingHomeEntryVisibleProvider)) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: _MobileHomeEntryCard(
        key: const ValueKey('mobile_home_coinholder_voting'),
        icon: AppIcons.vote,
        title: context.l10n.commonCoinholderVoting,
        subtitle: context.l10n.homeVotingSubtitle,
        semanticsLabel: context.l10n.homeVotingSemantics,
        onTap: () => context.push('/voting'),
      ),
    );
  }
}

class _MobileSetupCarousel extends ConsumerWidget {
  const _MobileSetupCarousel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = <MobileHomeCarouselItem>[];
    final activeAccountUuid = ref.watch(
      accountProvider.select((state) => state.value?.activeAccountUuid),
    );
    if (ref.watch(showBackupReminderProvider)) {
      items.add(
        MobileHomeCarouselItem(
          id: 'wallet-setup',
          child: _MobileHomeEntryCard(
            key: const ValueKey('mobile_home_backup'),
            icon: AppIcons.shieldKeyhole,
            title: context.l10n.homeBackupTitle,
            subtitle: context.l10n.homeBackupSubtitle,
            emphasized: true,
            showChevron: false,
            onTap: () => context.push(
              '/setup/backup',
              extra: ref.read(accountProvider).value?.activeAccountUuid,
            ),
          ),
        ),
      );
    }
    final educationPending = ref.watch(
      accountProvider.select(
        (state) => state.value?.activeAccount?.giftEducationPending ?? false,
      ),
    );
    if (educationPending) {
      items.add(
        MobileHomeCarouselItem(
          id: 'zcash-education',
          child: _MobileHomeEntryCard(
            key: const ValueKey('mobile_home_zcash_education'),
            icon: AppIcons.book,
            title: context.l10n.homeEducationTitle,
            subtitle: context.l10n.homeEducationSubtitle,
            emphasized: true,
            showChevron: false,
            onTap: () => context.push(
              '/setup/education/intro',
              extra: ref.read(accountProvider).value?.activeAccountUuid,
            ),
          ),
        ),
      );
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s),
      child: MobileHomeCarousel(
        key: ValueKey('mobile_home_setup_carousel_$activeAccountUuid'),
        items: items,
      ),
    );
  }
}

class _MobileHomeEntryCard extends StatelessWidget {
  const _MobileHomeEntryCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.emphasized = false,
    this.showChevron = true,
    this.semanticsLabel,
    super.key,
  });

  final String icon;
  final String title;
  final String subtitle;
  final bool emphasized;
  final bool showChevron;

  /// Replaces [title] as the spoken name; the subtitle is always read after.
  final String? semanticsLabel;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      // One item for screen readers whether or not it is tappable.
      container: true,
      button: true,
      label: '${semanticsLabel ?? title}\n$subtitle',
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: BoxConstraints(minHeight: emphasized ? 88 : 77),
          padding: EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: emphasized ? AppSpacing.sm : AppSpacing.s,
          ),
          decoration: BoxDecoration(
            color: emphasized ? colors.surface.card : colors.background.ground,
            borderRadius: BorderRadius.circular(AppRadii.large),
            boxShadow: emphasized
                ? appSurfaceShadow(colors)
                : mobileSurfaceShadows(colors),
          ),
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.large),
            border: emphasized
                ? Border.all(color: colors.border.regular)
                : Border.all(color: const Color(0x12FFFFFF), width: 1.5),
          ),
          child: Padding(
            padding: emphasized
                ? EdgeInsets.zero
                : const EdgeInsets.all(AppSpacing.xxs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (emphasized)
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: colors.background.brandCrimsonSubtle,
                      borderRadius: BorderRadius.circular(AppRadii.xSmall),
                    ),
                    alignment: Alignment.center,
                    child: AppIcon(
                      icon,
                      size: 20,
                      color: colors.icon.brandCrimson,
                    ),
                  )
                else
                  AppIcon(icon, size: 20, color: colors.icon.accent),
                const SizedBox(width: AppSpacing.s),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              maxLines: emphasized ? null : 1,
                              overflow: emphasized
                                  ? null
                                  : TextOverflow.ellipsis,
                              style: AppTypography.labelLarge.copyWith(
                                color: colors.text.accent,
                              ),
                            ),
                          ),
                          if (showChevron)
                            AppIcon(
                              AppIcons.chevronForward,
                              size: AppIconSize.medium,
                              color: colors.icon.accent,
                            ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        subtitle,
                        maxLines: emphasized ? null : 1,
                        overflow: emphasized ? null : TextOverflow.ellipsis,
                        // A one-line subtitle keeps the Figma 17px line; a
                        // wrapping one (the emphasized card) keeps the token's
                        // reading leading so its lines don't crowd.
                        style: AppTypography.bodyMedium.copyWith(
                          color: colors.text.secondary,
                          height: emphasized ? null : 17 / 16,
                          letterSpacing: emphasized ? null : -0.04,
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

String? _mobileHomeFiatTextForZatoshi(
  BigInt zatoshi, {
  required double? zecUsdUnitPrice,
}) {
  final compactText = fiatTextForZatoshi(
    zatoshi,
    zecUsdUnitPrice: zecUsdUnitPrice,
  );
  if (compactText == null || zecUsdUnitPrice == null) return compactText;

  final zec = zatoshi.toDouble() / zatoshiPerZec.toDouble();
  final value = zec * zecUsdUnitPrice;
  if (!value.isFinite || value >= 1000000) return compactText;

  final parts = value.toStringAsFixed(2).split('.');
  final whole = parts.first;
  final grouped = StringBuffer();
  for (var index = 0; index < whole.length; index++) {
    if (index > 0 && (whole.length - index) % 3 == 0) grouped.write(',');
    grouped.write(whole[index]);
  }
  return '\$$grouped.${parts.last}';
}

class _BalanceActions extends StatelessWidget {
  const _BalanceActions({
    required this.secondaryTint,
    required this.onSend,
    required this.onReceive,
    required this.onPay,
  });

  final Color? secondaryTint;
  final VoidCallback? onSend;
  final VoidCallback onReceive;
  final VoidCallback? onPay;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final height = _mobileHomeActionButtonHeight(context);
    final style = withLocaleFontFallback(context, AppTypography.labelLarge);
    final labelStyle = MediaQuery.boldTextOf(context)
        ? style.copyWith(fontWeight: FontWeight.bold)
        : style;

    // The large AppButton adds padding on both sides of its label.
    double contentWidth(String label) {
      final textWidth = TextPainter.computeWidth(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.localeOf(context),
      );
      return textWidth + _ButtonIcon.size + 2 * AppSpacing.xxs;
    }

    // Reserve the primary button's 1.5px border even while Send is disabled.
    final sendWidth = contentWidth(l10n.homeSend) + 3;
    final receiveWidth = contentWidth(l10n.homeReceive);
    final payWidth = onPay == null ? 0.0 : contentWidth(l10n.navPay);
    final longerWidth = math.max(sendWidth, receiveWidth);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Pay gives up padding before Send and Receive on narrow screens.
        final available =
            constraints.maxWidth - AppSpacing.xs * (onPay == null ? 1 : 2);
        final spare = available - sendWidth - receiveWidth - payWidth;
        final payInset = spare < 6 * AppSpacing.xs
            ? AppSpacing.xxs
            : AppSpacing.xs;
        // Once both actions have an extra 4dp per side, let Pay grow
        // until all three share the row equally.
        final preferredWidth =
            longerWidth + 2 * (AppSpacing.xs + AppSpacing.xxs);
        final paySlot = onPay == null
            ? 0.0
            : math.max(
                payWidth + 2 * payInset,
                math.min(available / 3, available - 2 * preferredWidth),
              );
        final pairWidth = available - paySlot;
        final padding = (pairWidth - sendWidth - receiveWidth) / 4;
        final stack = padding < AppSpacing.xxs;
        final inset = padding < AppSpacing.xs ? AppSpacing.xxs : AppSpacing.xs;

        // Split the remaining width evenly unless the longer label needs
        // more than half. In that case the shorter action hugs its content.
        final equal = longerWidth + 2 * inset <= pairWidth / 2;
        Widget action(
          String id,
          String label,
          String icon,
          VoidCallback? onPressed, {
          required bool fill,
          required double horizontalPadding,
          double? minWidth,
          bool primary = false,
        }) {
          final tint = primary ? null : secondaryTint;
          final button = AppButton(
            key: ValueKey('mobile_home_$id'),
            variant: primary
                ? AppButtonVariant.primary
                : AppButtonVariant.secondary,
            enabledBackgroundColor: tint?.withValues(alpha: 0.08),
            hoverBackgroundColor: tint?.withValues(alpha: 0.12),
            pressedBackgroundColor: tint?.withValues(alpha: 0.16),
            // AppButton animates padding too. Apply tighter insets on the
            // first frame of a resize so the labels never wrap mid-transition.
            stateTransitionDuration: !stack && horizontalPadding < AppSpacing.xs
                ? Duration.zero
                : null,
            contentPadding: EdgeInsets.symmetric(
              horizontal: stack ? AppSpacing.xs : horizontalPadding,
            ),
            iconGap: 0,
            expand: stack || fill,
            constrainContent: stack || fill,
            growWithContent: stack,
            minWidth: minWidth,
            height: height,
            onPressed: onPressed,
            leading: _ButtonIcon(icon),
            child: Text(label),
          );
          return !stack && fill ? Expanded(child: button) : button;
        }

        final buttons = [
          action(
            'send',
            l10n.homeSend,
            AppIcons.plane,
            onSend,
            primary: true,
            fill: equal || sendWidth > receiveWidth,
            horizontalPadding: inset,
          ),
          action(
            'receive',
            l10n.homeReceive,
            AppIcons.arrowDownCircle,
            onReceive,
            fill: equal || receiveWidth >= sendWidth,
            horizontalPadding: inset,
          ),
          if (onPay != null)
            action(
              'pay',
              l10n.navPay,
              AppIcons.paid,
              onPay,
              fill: false,
              minWidth: paySlot,
              horizontalPadding: payInset,
            ),
        ];
        return stack
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: AppSpacing.s,
                children: buttons,
              )
            : Row(spacing: AppSpacing.xs, children: buttons);
      },
    );
  }
}

/// The dark shielded-balance card — Figma `Full Width Card`
/// (9720:246079): 238px tall, home-card surface, chip + privacy eye on
/// top, fiat line and serif ZEC balance at the bottom.
class _BalanceCard extends StatelessWidget {
  const _BalanceCard({
    required this.balanceText,
    required this.fiatBalanceText,
    required this.priceChange24hPct,
    required this.transparentBalanceText,
    this.transparentBalanceHint,
    required this.hasTransparentBalance,
    required this.canShieldBalance,
    required this.isShieldingBalance,
    required this.privacyModeEnabled,
    required this.ironwoodMigrationCta,
    required this.balanceDisabled,
    required this.onTogglePrivacyMode,
    required this.onIronwoodMigrationTap,
    required this.onShieldBalancePressed,
    this.actions,
  });

  final Widget? actions;
  final String balanceText;
  final String? fiatBalanceText;
  final double? priceChange24hPct;
  final String transparentBalanceText;

  /// Why private transparent recovery stopped, shown on the transparent row.
  final String? transparentBalanceHint;
  final bool hasTransparentBalance;
  final bool canShieldBalance;
  final bool isShieldingBalance;
  final bool privacyModeEnabled;
  final IronwoodHomeMigrationCtaState ironwoodMigrationCta;
  final bool balanceDisabled;
  final VoidCallback onTogglePrivacyMode;
  final VoidCallback onIronwoodMigrationTap;
  final VoidCallback onShieldBalancePressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final cardText = colors.text.homeCard;
    final cardRadius = BorderRadius.circular(32);
    final roundedPriceChangePct = priceChange24hPct == null
        ? null
        : roundZecPriceChange24hPct(priceChange24hPct!);
    final priceChangeColor = roundedPriceChangePct == null
        ? null
        : roundedPriceChangePct > 0
        ? colors.text.homeCardPositive
        : roundedPriceChangePct < 0
        ? colors.text.homeCardNegative
        : cardText;
    return Container(
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: cardRadius,
        boxShadow: appSurfaceShadow(colors),
      ),
      child: ClipRRect(
        borderRadius: cardRadius,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              // Let stacked actions grow beyond the design's minimum height.
              constraints: BoxConstraints(
                minHeight:
                    _mobileHomeBalanceCardHeight +
                    MediaQuery.textScalerOf(
                      context,
                    ).scale(_mobileHomeBalanceCardTextHeight) -
                    _mobileHomeBalanceCardTextHeight,
              ),
              // No outline: the card's own fill separates it in both themes.
              decoration: BoxDecoration(
                color: context.appTheme == AppThemeData.dark
                    ? colors.surface.card
                    : colors.background.homeCard,
                borderRadius: cardRadius,
              ),
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (ironwoodMigrationCta.mode ==
                          IronwoodHomeMigrationCtaMode.start)
                        Expanded(
                          child: _MobileIronwoodMigrationPill(
                            onTap: onIronwoodMigrationTap,
                          ),
                        )
                      else ...[
                        AppIcon(
                          AppIcons.shieldKeyhole,
                          size: 20,
                          color: cardText,
                        ),
                        const SizedBox(width: AppSpacing.s),
                        Expanded(
                          child: Text(
                            context.l10n.poolShielded,
                            style: _mobileHomeCardLabelStyle.copyWith(
                              color: cardText,
                            ),
                          ),
                        ),
                      ],
                      _PrivacyEyeButton(
                        enabled: privacyModeEnabled,
                        onTap: onTogglePrivacyMode,
                      ),
                    ],
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (fiatBalanceText != null) ...[
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                fiatBalanceText!,
                                key: const ValueKey(
                                  'mobile_home_balance_fiat_text',
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: _mobileHomeCardLabelStyle.copyWith(
                                  color: cardText.withValues(
                                    alpha: balanceDisabled ? 0.4 : 0.8,
                                  ),
                                ),
                              ),
                            ),
                            if (priceChangeColor != null) ...[
                              const SizedBox(width: AppSpacing.xs),
                              Text(
                                formatZecPriceChange24hPct(priceChange24hPct!),
                                key: const ValueKey(
                                  'mobile_home_balance_price_change_text',
                                ),
                                style: _mobileHomeCardLabelStyle.copyWith(
                                  color: priceChangeColor,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                      ],
                      Text.rich(
                        key: const ValueKey('mobile_home_shielded_balance'),
                        TextSpan(
                          children: [
                            serifPrivacyMaskSpan(
                              '$balanceText ',
                              _mobileHomeBalanceAmountStyle.copyWith(
                                color: cardText.withValues(
                                  alpha: balanceDisabled ? 0.4 : 1,
                                ),
                              ),
                            ),
                            TextSpan(
                              text: kZcashDefaultCurrencyTicker,
                              style: _mobileHomeBalanceTickerStyle.copyWith(
                                color: cardText.withValues(
                                  alpha: balanceDisabled ? 0.4 : 1,
                                ),
                              ),
                            ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (actions != null)
                        AppTheme(data: AppThemeData.dark, child: actions!),
                    ],
                  ),
                ],
              ),
            ),
            const PostQuantumHomeRow(),
            if (hasTransparentBalance) const PostQuantumHomeDivider(),
            _AnimatedMobileTransparentBalanceStrip(
              visible: hasTransparentBalance,
              balanceText: transparentBalanceText,
              balanceHint: transparentBalanceHint,
              canShieldBalance: canShieldBalance,
              isShieldingBalance: isShieldingBalance,
              privacyModeEnabled: privacyModeEnabled,
              onShieldBalancePressed: onShieldBalancePressed,
            ),
          ],
        ),
      ),
    );
  }
}

// Bare amount: the banner appends its own ` ZEC`.
String? _mobileIronwoodRemainingAmountText(
  SyncState sync, {
  required bool privacyModeEnabled,
}) {
  final remaining = sync.displayOrchardHoldingsBalance;
  if (remaining == BigInt.zero) return null;
  return hideIfPrivacyMode(
    ZecAmount.fromZatoshi(remaining).compactBalance.amountText,
    privacyModeEnabled: privacyModeEnabled,
  );
}

int _mobileIronwoodSafelyObservedHeight(SyncState? sync) {
  if (sync == null) return 0;
  return mobileIronwoodSafelyObservedHeight(
    scannedHeight: sync.scannedHeight,
    chainTipHeight: sync.chainTipHeight,
  );
}

int _mobileIronwoodObservedBroadcastHeight(SyncState? sync) {
  if (sync == null) return 0;
  return mobileIronwoodObservedBroadcastHeight(
    scannedHeight: sync.scannedHeight,
    chainTipHeight: sync.chainTipHeight,
  );
}

class _MobileIronwoodMigrationPill extends StatelessWidget {
  const _MobileIronwoodMigrationPill({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final contentColor = context.colors.text.homeCard;
    return Semantics(
      button: true,
      label: context.l10n.homeMigrationRequired,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          key: const ValueKey('mobile_home_ironwood_migration_required_pill'),
          height: 40,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(AppIcons.lock, size: 20, color: contentColor),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  context.l10n.homeMigrationRequired,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _mobileHomeCardLabelStyle.copyWith(
                    color: contentColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _mobileTransparentBalanceStripHeight = 57.0;

/// The updated Home balance area, including its actions (Figma 9720:246079).
const _mobileHomeBalanceCardHeight = 238.0;

/// Line heights of the card's text at 1x: the label row (17), the fiat line
/// (17) and the balance (44).
const _mobileHomeBalanceCardTextHeight = 78.0;
const _mobileTransparentBalanceMotionDuration = Duration(milliseconds: 280);
const _mobileTransparentBalanceMotionReverseDuration = Duration(
  milliseconds: 240,
);

class _AnimatedMobileTransparentBalanceStrip extends StatefulWidget {
  const _AnimatedMobileTransparentBalanceStrip({
    required this.visible,
    required this.balanceText,
    this.balanceHint,
    required this.canShieldBalance,
    required this.isShieldingBalance,
    required this.privacyModeEnabled,
    required this.onShieldBalancePressed,
  });

  final bool visible;
  final String balanceText;
  final String? balanceHint;
  final bool canShieldBalance;
  final bool isShieldingBalance;
  final bool privacyModeEnabled;
  final VoidCallback onShieldBalancePressed;

  @override
  State<_AnimatedMobileTransparentBalanceStrip> createState() =>
      _AnimatedMobileTransparentBalanceStripState();
}

class _AnimatedMobileTransparentBalanceStripState
    extends State<_AnimatedMobileTransparentBalanceStrip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _sizeFactor;
  late final Animation<double> _opacity;
  late final Animation<Offset> _offset;

  late String _balanceText;
  String? _balanceHint;
  late bool _canShieldBalance;
  late bool _isShieldingBalance;
  late bool _privacyModeEnabled;
  late VoidCallback _onShieldBalancePressed;
  var _hasCachedStrip = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: _mobileTransparentBalanceMotionDuration,
      reverseDuration: _mobileTransparentBalanceMotionReverseDuration,
      value: widget.visible ? 1.0 : 0.0,
    )..addStatusListener(_handleAnimationStatus);
    final curve = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _sizeFactor = curve;
    _opacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.2, 1.0, curve: Curves.easeOut),
      reverseCurve: Curves.easeIn,
    );
    _offset = Tween<Offset>(
      begin: const Offset(0, -0.14),
      end: Offset.zero,
    ).animate(curve);
    if (widget.visible) {
      _cacheVisibleStrip();
      _hasCachedStrip = true;
    }
  }

  @override
  void didUpdateWidget(
    covariant _AnimatedMobileTransparentBalanceStrip oldWidget,
  ) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible) {
      setState(() {
        _cacheVisibleStrip();
        _hasCachedStrip = true;
      });
      unawaited(_controller.forward());
      return;
    }

    if (oldWidget.visible && !widget.visible) {
      unawaited(_controller.reverse());
    }
  }

  @override
  void dispose() {
    _controller
      ..removeStatusListener(_handleAnimationStatus)
      ..dispose();
    super.dispose();
  }

  void _cacheVisibleStrip() {
    _balanceText = widget.balanceText;
    _balanceHint = widget.balanceHint;
    _canShieldBalance = widget.canShieldBalance;
    _isShieldingBalance = widget.isShieldingBalance;
    _privacyModeEnabled = widget.privacyModeEnabled;
    _onShieldBalancePressed = widget.onShieldBalancePressed;
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status != AnimationStatus.dismissed ||
        widget.visible ||
        !_hasCachedStrip) {
      return;
    }
    setState(() => _hasCachedStrip = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasCachedStrip && !widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }

    return ClipRect(
      key: const ValueKey('mobile_home_transparent_balance_strip'),
      child: SizeTransition(
        sizeFactor: _sizeFactor,
        alignment: AlignmentDirectional.topStart,
        child: FadeTransition(
          opacity: _opacity,
          child: SlideTransition(
            position: _offset,
            child: IgnorePointer(
              ignoring: !widget.visible,
              child: _MobileTransparentBalanceStrip(
                balanceText: _balanceText,
                balanceHint: _balanceHint,
                canShieldBalance: _canShieldBalance,
                isShieldingBalance: _isShieldingBalance,
                privacyModeEnabled: _privacyModeEnabled,
                onShieldBalancePressed: _onShieldBalancePressed,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileTransparentBalanceStrip extends StatelessWidget {
  const _MobileTransparentBalanceStrip({
    required this.balanceText,
    this.balanceHint,
    required this.canShieldBalance,
    required this.isShieldingBalance,
    required this.privacyModeEnabled,
    required this.onShieldBalancePressed,
  });

  final String balanceText;

  /// Why private recovery stopped, shown when the balance text is tapped.
  final String? balanceHint;
  final bool canShieldBalance;
  final bool isShieldingBalance;
  final bool privacyModeEnabled;
  final VoidCallback onShieldBalancePressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hint = balanceHint;
    final displayedBalance = hideAmountIfPrivacyMode(
      '$balanceText $kZcashDefaultCurrencyTicker',
      privacyModeEnabled: privacyModeEnabled,
    );
    final balanceLabel = Text(
      context.l10n.homeTransparentBalance(displayedBalance),
      key: const ValueKey('mobile_home_transparent_balance_text'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _mobileHomeCardLabelStyle.copyWith(
        color: colors.text.primary,
        fontWeight: FontWeight.w400,
      ),
    );

    return SizedBox(
      // Grows with its text line under a larger text size.
      height:
          _mobileTransparentBalanceStripHeight +
          MediaQuery.textScalerOf(context).scale(17) -
          17,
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
                    AppIcons.transparentBalance,
                    size: 20,
                    color: colors.text.primary,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: hint == null
                        ? balanceLabel
                        : AppTooltip(
                            key: const ValueKey(
                              'mobile_home_transparent_balance_hint',
                            ),
                            message: hint,
                            tapToShow: true,
                            child: balanceLabel,
                          ),
                  ),
                ],
              ),
            ),
            if (canShieldBalance || isShieldingBalance)
              _MobileShieldBalanceButton(
                enabled: canShieldBalance,
                isLoading: isShieldingBalance,
                onPressed: onShieldBalancePressed,
              ),
          ],
        ),
      ),
    );
  }
}

class _MobileShieldBalanceButton extends StatelessWidget {
  const _MobileShieldBalanceButton({
    required this.enabled,
    required this.isLoading,
    required this.onPressed,
  });

  final bool enabled;
  final bool isLoading;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isInteractive = enabled && !isLoading;
    final contentColor = isLoading || enabled
        ? colors.text.accent
        : colors.text.secondary.withValues(alpha: 0.64);

    return Semantics(
      key: const ValueKey('mobile_home_shield_balance_button'),
      button: true,
      enabled: isInteractive,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: isInteractive ? onPressed : null,
        child: HomePoolActionLabel(
          label: isLoading
              ? context.l10n.commonShielding
              : context.l10n.homeShield,
          color: contentColor,
          isLoading: isLoading,
        ),
      ),
    );
  }
}

class _PrivacyEyeButton extends StatelessWidget {
  const _PrivacyEyeButton({required this.enabled, required this.onTap});

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: enabled
          ? context.l10n.sidebarShowBalance
          : context.l10n.sidebarHideBalance,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          unawaited(AppHaptics.privacyToggle());
          onTap();
        },
        child: Container(
          key: const ValueKey('mobile_home_privacy_button'),
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: const Color(0xFFFFFFFF).withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          child: Center(
            child: AppIcon(
              enabled ? AppIcons.eyeClosed : AppIcons.eye,
              size: 16,
              color: context.colors.text.homeCard,
            ),
          ),
        ),
      ),
    );
  }
}

class _ButtonIcon extends StatelessWidget {
  const _ButtonIcon(this.iconName);

  static const size = 20.0;

  final String iconName;

  @override
  Widget build(BuildContext context) {
    return AppIcon(iconName, size: size);
  }
}

class _RecentActivityHeader extends StatelessWidget {
  const _RecentActivityHeader({required this.onSeeAll});

  final VoidCallback onSeeAll;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        Expanded(
          child: Text(
            context.l10n.homeRecentActivity,
            // The rows' 16px line, as See all beside it.
            style: AppTypography.labelLarge.copyWith(
              color: colors.text.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Semantics(
          button: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onSeeAll,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 24),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xxs),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.l10n.homeSeeAll,
                      style: AppTypography.labelLarge.copyWith(
                        color: colors.button.ghost.label,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    AppIcon(
                      AppIcons.chevronForward,
                      size: AppIconSize.medium,
                      color: colors.button.ghost.label,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _EmptyActivity extends StatelessWidget {
  const _EmptyActivity({this.isUnavailable = false});

  final bool isUnavailable;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.s,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(
          width: _MobileRestImage.canvasWidth,
          child: Column(
            children: [
              Text(
                isUnavailable
                    ? context.l10n.homeActivityUnavailable
                    : context.l10n.homeActivityEmpty,
                style: AppTypography.headlineSmall.copyWith(
                  color: colors.text.accent,
                ),
              ),
              if (!isUnavailable) ...[
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  context.l10n.homeActivityEmptyHintMobile,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                const _MobileRestImage(),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MobileRestImage extends StatelessWidget {
  const _MobileRestImage();

  static const canvasWidth = 340.0;
  static const _canvasHeight = 220.0;
  static const _imageLeft = 47.0;
  static const _imageTop = 28.0;
  static const _imageWidth = 246.0;
  static const _imageHeight = 192.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale =
            constraints.hasBoundedWidth && constraints.maxWidth < canvasWidth
            ? constraints.maxWidth / canvasWidth
            : 1.0;
        return SizedBox(
          key: const ValueKey('mobile_home_rest_canvas'),
          width: canvasWidth * scale,
          height: _canvasHeight * scale,
          child: Stack(
            children: [
              Positioned(
                left: _imageLeft * scale,
                top: _imageTop * scale,
                child: Image.asset(
                  'assets/illustrations/home_rest_character.webp',
                  key: const ValueKey('mobile_home_rest_image'),
                  width: _imageWidth * scale,
                  height: _imageHeight * scale,
                  fit: BoxFit.contain,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Full-tab importing state — Figma `Importing` (4394:88886).
class _ImportingView extends StatelessWidget {
  const _ImportingView({required this.progress});

  static const _horizontalPadding = kMobilePageMargin;
  static const _topGap = AppSpacing.sm;
  static const _contentToRestGap = AppSpacing.lg;

  // AppMobileShell floats the 64px nav over the body with a 16px bottom gap.
  // Figma then leaves 16px between content and nav plus 12px inside the
  // importing panel, so the Rest illustration clears the nav instead of
  // sitting underneath it.
  static const _bottomClearance =
      kMobileTabBarHeight + AppSpacing.sm + AppSpacing.sm + AppSpacing.s;

  static const _titleStyle = TextStyle(
    fontFamily: 'Young Serif',
    fontWeight: FontWeight.w400,
    fontSize: 24,
    height: 28 / 24,
    letterSpacing: -0.4,
    fontFeatures: [FontFeature.liningFigures()],
  );

  final double progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${formatSyncStatusPercentage(progress)}%',
          style: withTabularFigures(
            AppTypography.displayLarge,
          ).copyWith(color: colors.text.accent),
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          width: 246,
          child: Text(
            context.l10n.homeImportingTitleMobile,
            textAlign: TextAlign.center,
            style: _titleStyle.copyWith(color: colors.text.accent),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        SizedBox(
          width: 247,
          child: Text(
            context.l10n.homeImportingBodyMobile,
            textAlign: TextAlign.center,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
        ),
        const SizedBox(height: _contentToRestGap),
        const _MobileRestImage(),
      ],
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        _horizontalPadding,
        _topGap,
        _horizontalPadding,
        MobileNavigationScope.bottomClearanceOf(context, _bottomClearance),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Align(alignment: Alignment.bottomCenter, child: content),
            ),
          );
        },
      ),
    );
  }
}
