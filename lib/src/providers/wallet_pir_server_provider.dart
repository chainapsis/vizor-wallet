import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/network_config.dart';
import '../core/storage/app_secure_store.dart';
import '../rust/api/pir_config.dart' as rust;
import '../services/wallet_pir/wallet_pir_config.dart';
import '../core/lifecycle/app_shutdown_signal.dart';
import '../services/wallet_pir/wallet_pir_latency.dart';
import '../services/wallet_pir/wallet_pir_selection.dart';
import '../services/wallet_pir/wallet_pir_storage.dart';
import 'wallet_pir_latency_provider.dart';
import 'network_privacy_provider.dart';
import 'enhance_pir_provider.dart';
import 'app_security_provider.dart';
import 'account_provider.dart';
import 'sync_provider.dart';

export '../services/wallet_pir/wallet_pir_storage.dart';

const kWalletPirConfigRefreshInterval = Duration(minutes: 5);

/// Makes `baseUrl` (or no server) the one the private products use.
typedef WalletPirServerApplier =
    Future<void> Function(
      String? baseUrl, {
      bool Function()? cancelled,
      Future<void> Function()? commitCustom,
      bool? allowFallback,
    });

/// Where the settings screen stands. Labels are display text; the base URL is
/// the identity.
@immutable
class WalletPirServerState {
  const WalletPirServerState({
    required this.source,
    this.config,
    this.preference = const WalletPirPreference.automatic(),
    this.activeBaseUrl,
    this.checked = false,
    this.samples = const {},
    this.refreshing = false,
    this.refreshError,
  });

  /// The app's fixed pinned source, or `null` on unsupported networks.
  final String? source;

  /// The last good config for [source]; kept when a refresh fails.
  final WalletPirConfigView? config;
  final WalletPirPreference preference;
  WalletPirCustomServer? get customServer => preference.custom;
  bool get automatic => preference.automatic;
  final String? activeBaseUrl;
  final bool checked;
  final Map<String, WalletPirPingSample> samples;
  String? get primary =>
      customServer != null ? selectedBaseUrl : preference.preset;
  bool get usingFallback =>
      !automatic &&
      customServer == null &&
      activeBaseUrl != null &&
      activeBaseUrl != primary;
  List<String> get offered => servers.map((s) => s.baseUrl).toList();
  final bool refreshing;

  /// Why the latest refresh failed, if it did.
  final String? refreshError;

  List<WalletPirServerOption> get servers => config?.servers ?? const [];
  String? get selectedBaseUrl => automatic
      ? activeBaseUrl
      : customServer == null
      ? (offered.contains(preference.preset) ? preference.preset : null)
      : customServer!.isValid
      ? customServer!.baseUrl
      : null;
  bool get needsSelection =>
      !automatic &&
      !usingFallback &&
      (customServer == null
          ? config != null &&
                preference.preset != null &&
                selectedBaseUrl == null
          : !customServer!.isValid);
  bool get hasNoServers =>
      customServer == null &&
      config?.selectionState == WalletPirSelectionState.noServers;

  WalletPirServerOption? get selectedServer {
    final base = selectedBaseUrl;
    if (base == null) return null;
    if (customServer != null) {
      return WalletPirServerOption(
        label:
            'Custom server', // l10n-ignore: not displayed; the custom row uses settingsPirCustomServer
        baseUrl: base,
      ); // l10n-ignore: not displayed; the custom row uses settingsPirCustomServer
    }
    for (final server in servers) {
      if (server.baseUrl == base) return server;
    }
    return null;
  }

  WalletPirServerState copyWith({
    WalletPirPreference? preference,
    String? activeBaseUrl,
    Map<String, WalletPirPingSample>? samples,
    WalletPirConfigView? config,
    bool? refreshing,
    String? refreshError,
    bool clearRefreshError = false,
  }) => WalletPirServerState(
    source: source,
    preference: preference ?? this.preference,
    activeBaseUrl: samples == null ? this.activeBaseUrl : activeBaseUrl,
    checked: checked || samples != null,
    samples: samples ?? this.samples,
    config: config ?? this.config,
    refreshing: refreshing ?? this.refreshing,
    refreshError: clearRefreshError ? null : refreshError ?? this.refreshError,
  );
}

final walletPirConfigStoreProvider = Provider<WalletPirConfigStore>(
  (ref) => WalletPirConfigStore(
    read: AppSecureStore.instance.readPlain,
    write: AppSecureStore.instance.writePlain,
  ),
);

final walletPirConfigResolverProvider = Provider<WalletPirConfigResolver>(
  (ref) => const RustWalletPirConfigResolver(),
);

final walletPirConfigFetcherProvider = Provider<WalletPirConfigFetcher>(
  (ref) => RoutedWalletPirConfigFetcher(),
);

final walletPirConfigSourceProvider = Provider<String?>(
  (ref) => defaultWalletPirConfigSource(),
);

final walletPirNetworkProvider = Provider<String>(
  (ref) => walletPirConfigNetworkName(),
);

/// Public Testnet has no signed list or Mainnet metadata to probe. Only
/// Ironwood recovery uses its custom server, verified at spend time.
final walletPirCustomOnlyProvider = Provider<bool>(
  (ref) =>
      !kZcashNu9Devnet &&
      ref.watch(walletPirNetworkProvider) == 'testnet' &&
      ref.watch(walletPirConfigSourceProvider) == null,
);

/// Null while the route is changing or the wallet is locked.
final walletPirRouteProvider = Provider<bool?>((ref) {
  if (ref.watch(appSecurityProvider.select((s) => s.requiresUnlock))) {
    return null;
  }
  // Ironwood recovery needs the selected Mainnet server even when private
  // history lookups and swap recovery are both off.
  if (ref.watch(walletPirConfigSourceProvider) == null &&
      !ref.watch(privateQueriesControlEnabledProvider) &&
      ref.watch(swapRecoveryUsesServerProvider).value != true) {
    return null;
  }
  return switch (ref.watch(networkPrivacyProvider).status) {
    NetworkPrivacyConnectionStatus.off => false,
    NetworkPrivacyConnectionStatus.connected => true,
    _ => null,
  };
});

final walletPirClockProvider = Provider<DateTime Function()>(
  (_) => DateTime.now,
);
final walletPirIdleProvider = Provider<bool Function()>(
  (ref) =>
      () =>
          (ref.read(accountProvider).value?.accounts.isEmpty ?? true) ||
          ref.read(syncProvider.notifier).canSwitchWalletPirServer,
);
typedef WalletPirHealthReader = ({
  PirHealth? Function(String) peek,
  void Function(String, int) acknowledge,
});

final walletPirHealthProvider = Provider<WalletPirHealthReader>(
  (_) => (
    peek: (url) {
      final h = rust.peekWalletPirHealth(baseUrl: url);
      return h.receipt == 0
          ? null
          : PirHealth(
              receipt: h.receipt,
              outage: h.outage,
              incompatible: h.incompatible,
              refused: h.refused,
              succeeded: h.succeeded,
              behind: h.behind,
            );
    },
    acknowledge: (url, receipt) =>
        rust.acknowledgeWalletPirHealth(baseUrl: url, receipt: receipt),
  ),
);

class WalletPirPreflightException implements Exception {
  const WalletPirPreflightException(this.status);
  final WalletPirPingStatus status;
}

/// Pauses sync, applies the server in Rust (which forgets caches tied
/// to the old server), then resumes sync so every
/// product session is rebuilt against the new base.
///
/// A failed Rust apply leaves no server selected with its cleanup still owed,
/// so the next call goes to Rust even for the base Rust now reports.
final walletPirServerApplierProvider = Provider<WalletPirServerApplier>((ref) {
  var cleanupOwed = false;
  String? fallbackBase;
  return (baseUrl, {cancelled, commitCustom, allowFallback}) async {
    final old = rust.selectedWalletPirServer();
    void policy() {
      if (baseUrl != null && allowFallback != null) {
        rust.allowWalletPirFallback(baseUrl: baseUrl, allowed: allowFallback);
        fallbackBase = allowFallback ? baseUrl : null;
      }
    }

    if (!cleanupOwed && old == baseUrl && commitCustom == null) {
      policy();
      return;
    }
    final hasWallet =
        (ref.read(accountProvider).value?.accounts ?? const []).isNotEmpty;
    final sync = hasWallet ? ref.read(syncProvider.notifier) : null;
    final pause = await sync?.pauseForWalletMutation();
    void check() {
      if ((cancelled?.call() ?? false) ||
          (pause != null && !sync!.isCurrentWalletPause(pause))) {
        throw const WalletPirPreflightException(
          WalletPirPingStatus.unavailable,
        );
      }
    }

    Future<void> install(String? url) async {
      if (await rust.applyWalletPirServer(baseUrl: url)) {
        sync?.onWalletPirServerChanged();
      }
      if (rust.selectedWalletPirServer() != url) {
        throw StateError('PIR selection changed during apply');
      }
    }

    try {
      check();
      if (commitCustom != null) {
        // No origin is usable during the durable write. This also covers a
        // route change or process interruption immediately after the write.
        await install(null);
        await rust.drainWalletPirRequests();
        check();
        try {
          await commitCustom();
        } catch (_) {
          check();
          await install(old);
          if (old != null) {
            rust.allowWalletPirFallback(
              baseUrl: old,
              allowed: old == fallbackBase,
            );
          }
          rethrow;
        }
        check();
      }
      await install(baseUrl);
      policy();
      cleanupOwed = false;
    } catch (_) {
      cleanupOwed = true;
      rethrow;
    } finally {
      if (pause != null) {
        sync!.resumeAfterWalletMutation(pause, forceRestart: true);
      }
    }
    if (baseUrl == null ||
        sync == null ||
        ref.read(walletPirCustomOnlyProvider)) {
      return;
    }
    ref.read(swapRecoveryNeedsServerProvider.notifier).set(false);
    sync.requestSwapRecovery();
  };
});

class WalletPirServerNotifier extends AsyncNotifier<WalletPirServerState> {
  /// A commit from a disposed or rebuilt provider does nothing.
  int _lifecycleGeneration = 0;

  /// Bumped by every refresh and rebuild, so only the latest refresh
  /// commits what it fetched.
  int _refreshGeneration = 0;

  /// The tail of the commit queue. Every durable write and every server
  /// apply runs inside [_commit], one at a time in call order, and checks
  /// that its intent is still current when it starts. The last commit to run
  /// is therefore the newest, and its server is the one Rust ends up using,
  /// however long an earlier apply or write took.
  Future<void> _commits = Future.value();
  AppLifecycleListener? _lifecycle;
  Timer? _refreshTimer;
  Timer? _healthTimer;
  WalletPirSelection? _selection;
  DateTime? _installed;
  WalletPirCachedConfig _cached = const WalletPirCachedConfig();
  final _evidence = WalletPirEvidence();
  // Native cleanup can revoke the old base even on failure. Keep the
  // unprocessed decision independently of the displayed active URL.
  ({String base, PirHealth event})? _retry;
  bool _polling = false;
  bool _checkingAutomatically = false;
  bool _paused = false;

  void _cancelSelection() {
    _selection?.cancel();
    _selection = null;
  }

  void _stop() {
    _paused = true;
    _refreshTimer?.cancel();
    _healthTimer?.cancel();
    _refreshTimer = null;
    _healthTimer = null;
    _cancelSelection();
  }

  WalletPirConfigStore get _store => ref.read(walletPirConfigStoreProvider);
  WalletPirConfigResolver get _resolver =>
      ref.read(walletPirConfigResolverProvider);
  String get _network => ref.read(walletPirNetworkProvider);
  WalletPirServerApplier get _applier =>
      ref.read(walletPirServerApplierProvider);

  @override
  Future<WalletPirServerState> build() async {
    _lifecycle?.dispose();
    _stop();
    final shutdown = ref.read(appShutdownSignalProvider);
    shutdown.addListener(_stop);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _paused =
        shutdown.isShuttingDown ||
        lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.hidden;
    ref.listen(walletPirRouteProvider, (_, next) {
      _retry = null;
      _evidence.resetRequests();
      _cancelSelection();
      if (next != null) _resume();
    });
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          if (!shutdown.isShuttingDown) {
            _paused = false;
            _resume();
          }
        } else {
          _stop();
        }
      },
    );
    ref.onDispose(() {
      _lifecycleGeneration++;
      _refreshGeneration++;
      shutdown.removeListener(_stop);
      _lifecycle?.dispose();
      _lifecycle = null;
      _stop();
    });
    final generation = ++_lifecycleGeneration;
    _refreshGeneration++;
    final source = ref.read(walletPirConfigSourceProvider);
    var initial = WalletPirServerState(source: source);
    await _commit(() async {
      if (generation != _lifecycleGeneration) return;
      final network = _network;
      final store = _store;
      if (source != null || ref.read(walletPirCustomOnlyProvider)) {
        final preference = await store.loadPreference(network, _resolver);
        if (generation != _lifecycleGeneration) return;
        initial = initial.copyWith(preference: preference);
      }
      if (source != null) {
        _cached = const WalletPirCachedConfig();
        try {
          _cached = await store.readCached(network, source);
        } catch (_) {
          // A missing cache does not change a known preference.
        }
        if (generation != _lifecycleGeneration) return;
        final snapshot = _cached.snapshotJson;
        if (snapshot != null) {
          try {
            initial = initial.copyWith(
              config: _resolver.revalidate(
                source: source,
                network: network,
                snapshotJson: snapshot,
              ),
            );
          } on WalletPirConfigException {
            _cached = const WalletPirCachedConfig();
          }
        }
      }
      initial = await _resolve(initial, _cached, startup: true);
    });
    if (generation == _lifecycleGeneration && initial.source != null) {
      scheduleMicrotask(() {
        if (generation == _lifecycleGeneration) _resume();
      });
    }
    return initial;
  }

  void _resume() {
    if (_paused ||
        ref.read(walletPirConfigSourceProvider) == null ||
        ref.read(walletPirRouteProvider) == null) {
      return;
    }
    _refreshTimer ??= Timer.periodic(
      kWalletPirConfigRefreshInterval,
      (_) => unawaited(refreshAutomatically()),
    );
    _healthTimer ??= Timer.periodic(
      const Duration(seconds: 10),
      (_) => unawaited(refreshHealth()),
    );
    unawaited(refreshHealth());
    unawaited(refreshAutomatically());
  }

  /// Poll only local, generation-scoped failure counters between preflights.
  Future<void> refreshHealth() async {
    if (_polling ||
        _paused ||
        state.value == null ||
        ref.read(walletPirRouteProvider) == null) {
      return;
    }
    _polling = true;
    final generation = _lifecycleGeneration;
    try {
      await _commit(() async {
        if (generation != _lifecycleGeneration ||
            _paused ||
            ref.read(walletPirRouteProvider) == null) {
          return;
        }
        final current = state.value;
        final source = current?.source;
        if (current == null || source == null) return;
        final active = current.activeBaseUrl;
        final health = ref.read(walletPirHealthProvider);
        final event = active == null ? null : health.peek(active);
        // Health checks use the last committed snapshot. A transient storage
        // read failure cannot prevent or consume a live incompatibility.
        if (event != null && active != null) {
          _evidence.record(active, event, ref.read(walletPirClockProvider)());
          if (event.successOnly) health.acknowledge(active, event.receipt);
        }
        final actionable = event == null || event.successOnly ? null : event;
        if (_selection?.due(ref.read(walletPirIdleProvider)) == false &&
            actionable == null) {
          return;
        }
        final result = await _resolve(current, _cached, event: actionable);
        if (generation == _lifecycleGeneration) {
          state = AsyncData(
            result.copyWith(refreshing: state.value?.refreshing),
          );
        }
      });
    } catch (_) {
      _cancelSelection(); // Retry cleanup on the next tick.
    } finally {
      _polling = false;
    }
  }

  Future<WalletPirServerState> _resolve(
    WalletPirServerState next,
    WalletPirCachedConfig cached, {
    bool save = false,
    bool explicit = false,
    bool startup = false,
    PirHealth? event,
  }) async {
    final source = next.source;
    final before = state.value;
    if (source == null) {
      if (!ref.read(walletPirCustomOnlyProvider)) {
        const base = kZcashNu9Devnet ? kZcashNu9DevnetPirServer : null;
        await _applier(base);
        return next.copyWith(activeBaseUrl: base, samples: const {});
      }
      final active = next.customServer?.isValid == true
          ? next.customServer!.baseUrl
          : null;
      final generation = _lifecycleGeneration;
      await _applier(
        active,
        cancelled: () => generation != _lifecycleGeneration,
        commitCustom: explicit
            ? () => _store.writePreference(_network, next.preference)
            : null,
        allowFallback: false,
      );
      return next.copyWith(activeBaseUrl: active, samples: const {});
    }
    final route = ref.read(walletPirRouteProvider);
    if (_paused || route == null) {
      if (explicit) {
        throw const WalletPirPreflightException(
          WalletPirPingStatus.unavailable,
        );
      }
      return before ?? next;
    }
    final changed =
        explicit ||
        startup ||
        !listEquals(before?.offered, next.offered) ||
        before?.primary != next.primary ||
        before?.automatic != next.automatic;
    if (changed) _cancelSelection();
    final clock = ref.read(walletPirClockProvider);
    final comparison = next.automatic && !explicit
        ? cached.recentComparison(clock(), route)
        : null;
    final selector = _selection ??= WalletPirSelection(
      evidence: _evidence,
      compared: comparison,
      probe: ref.read(walletPirServerProbeProvider),
      clock: clock,
      tor: route,
      installed: _installed,
    );
    final retry = explicit || startup ? null : _retry;
    final previous = next.activeBaseUrl ?? retry?.base;
    event ??= retry?.event;
    var active = previous;
    final idle = ref.read(walletPirIdleProvider);
    if (selector.due(idle) || event != null) {
      _checkingAutomatically = !explicit && !startup;
      try {
        active = await selector.choose(
          offered: next.offered,
          active: explicit ? null : previous,
          primary: next.primary,
          automatic: next.automatic,
          custom: next.customServer != null,
          hint:
              comparison != null &&
                  clock().difference(comparison) <
                      WalletPirSelection.residence &&
                  !next.checked
              ? cached.lastGoodBaseUrl
              : null,
          idle: idle,
          event: event,
        );
      } finally {
        _checkingAutomatically = false;
      }
      if (selector.cancelled) {
        if (explicit) {
          throw const WalletPirPreflightException(
            WalletPirPingStatus.unavailable,
          );
        }
        return before ?? next;
      }
      if (explicit && next.customServer != null && active == null) {
        final status = selector.samples[next.primary]?.status;
        _cancelSelection();
        throw WalletPirPreflightException(
          status ?? WalletPirPingStatus.unavailable,
        );
      }
    }
    final generation = _lifecycleGeneration;
    final customCommit = explicit && next.customServer != null;
    bool stored = false;
    Future<void> persist() async {
      if (explicit) {
        await _store.writePreference(_network, next.preference);
      } else {
        await _store.writeCached(_network, source, cached);
        _cached = cached;
      }
      stored = true;
    }

    // Persist settings and the list before using them. A timing hint is
    // optional and is only published after native installation succeeds.
    if (!customCommit && (explicit || save)) {
      try {
        await persist();
      } catch (_) {
        _cancelSelection();
        rethrow;
      }
    }
    final samples = Map<String, WalletPirPingSample>.unmodifiable(
      selector.samples,
    );
    try {
      if (selector.cancelled) {
        throw const WalletPirPreflightException(
          WalletPirPingStatus.unavailable,
        );
      }
      if (!explicit &&
          active != previous &&
          selector.deferIfBusy(active, idle)) {
        active = previous;
      }
      await _applier(
        active,
        cancelled: () => selector.cancelled,
        commitCustom: customCommit ? persist : null,
        allowFallback:
            next.customServer == null &&
            next.offered.any((url) => url != active),
      );
      if (event != null &&
          previous != null &&
          !selector.cancelled &&
          generation == _lifecycleGeneration) {
        ref.read(walletPirHealthProvider).acknowledge(previous, event.receipt);
      }
      _retry = null;
    } catch (_) {
      if (event != null &&
          previous != null &&
          !selector.cancelled &&
          generation == _lifecycleGeneration) {
        _retry = (base: previous, event: event);
      } else if (explicit && stored) {
        _retry = null;
      }
      // The preference is already durable. Rust may have cleared the old base
      // before cleanup failed. Retry from the committed preference, especially
      // when it is Custom, even if the next list fetch fails.
      _cancelSelection();
      final pending = (customCommit && !stored ? before ?? next : next)
          .copyWith(samples: samples);
      if (startup) return pending;
      if (generation == _lifecycleGeneration) {
        state = AsyncData(
          pending.copyWith(refreshing: state.value?.refreshing),
        );
      }
      rethrow;
    }
    if (previous != active) {
      _installed = active == null ? null : selector.clock();
      _evidence.resetRequests();
      selector.applied(active);
    }
    final benchmark = selector.compared?.millisecondsSinceEpoch;
    if (next.automatic &&
        active != null &&
        benchmark != null &&
        !selector.cancelled &&
        generation == _lifecycleGeneration &&
        (cached.lastGoodBaseUrl != active ||
            cached.comparedAtMs != benchmark ||
            cached.comparedOnTor != route)) {
      final hint = cached.copyWith(
        lastGoodBaseUrl: active,
        comparedAtMs: benchmark,
        comparedOnTor: route,
      );
      try {
        await _store.writeCached(_network, source, hint);
        _cached = hint;
      } catch (_) {
        // A storage outage must not undo or delay a working replacement.
      }
    }
    return next.copyWith(activeBaseUrl: active, samples: samples);
  }

  /// Automatic triggers keep the active fetch running instead of repeatedly
  /// superseding it while a slow mirror is still responding.
  Future<void> refreshAutomatically() async {
    if (_paused ||
        (state.value?.refreshing ?? true) ||
        ref.read(walletPirRouteProvider) == null) {
      return;
    }
    await refresh();
  }

  /// Fetches the source's documents again. A failure keeps the last good
  /// config and shows why.
  Future<void> refresh() async {
    final current = state.value;
    final source = current?.source;
    if (current == null || source == null) return;
    final lifecycleGeneration = _lifecycleGeneration;
    final refreshGeneration = ++_refreshGeneration;
    bool live() =>
        lifecycleGeneration == _lifecycleGeneration &&
        refreshGeneration == _refreshGeneration;
    state = AsyncData(current.copyWith(refreshing: true));
    try {
      final view = await fetchWalletPirConfig(
        fetcher: ref.read(walletPirConfigFetcherProvider),
        resolver: _resolver,
        source: source,
        network: _network,
      );
      await _commit(() async {
        if (!live()) return;
        // A refresh never writes a preference. Use the choice current at
        // commit time, even if it changed while a mirror was responding.
        final updated = _cached.copyWith(snapshotJson: view.snapshotJson);
        final next = (state.value ?? current).copyWith(config: view);
        final applied = await _resolve(next, updated, save: true);
        if (lifecycleGeneration == _lifecycleGeneration) {
          state = AsyncData(
            applied.copyWith(refreshing: !live(), clearRefreshError: true),
          );
        }
      });
    } catch (error) {
      if (!live()) return;
      state = AsyncData(
        (state.value ?? current).copyWith(
          refreshing: false,
          refreshError: '$error',
        ),
      );
    }
  }

  Future<void> selectServer(String baseUrl) => _select(preset: baseUrl);
  Future<void> selectAutomatic() => _select();
  Future<void> selectCustomServer(String input) => _select(custom: input);

  /// Serialize explicit choices with refreshes. Only a user action changes
  /// the mode. Temporary replacements never rewrite the saved preference.
  Future<void> _select({String? preset, String? custom}) {
    if (_checkingAutomatically) _cancelSelection();
    final generation = _lifecycleGeneration;
    return _commit(() async {
      if (generation != _lifecycleGeneration) return;
      final current = state.value;
      final source = current?.source;
      if (current == null ||
          (source == null &&
              (!ref.read(walletPirCustomOnlyProvider) || preset != null))) {
        throw const WalletPirConfigException(
          'Private queries are unavailable on this network.',
        );
      }
      var preference = const WalletPirPreference.automatic();
      if (custom != null) {
        preference = WalletPirPreference.custom(
          WalletPirCustomServer(_resolver.normalizeCustomServer(custom)),
        );
      } else if (preset != null) {
        final view = current.config;
        if (view == null || source == null) {
          throw const WalletPirConfigException('Missing server list.');
        }
        // Use the same canonical base for Rust's membership check and the
        // selector's exact comparison, including on this first application.
        final base = _resolver.normalizeCustomServer(preset);
        _resolver.select(
          source: source,
          network: _network,
          snapshotJson: view.snapshotJson,
          baseUrl: base,
        );
        preference = WalletPirPreference.preset(base);
      }
      final next = current.copyWith(preference: preference);
      final applied = await _resolve(next, _cached, explicit: true);
      if (generation == _lifecycleGeneration) {
        state = AsyncData(
          applied.copyWith(refreshing: state.value?.refreshing),
        );
      }
    });
  }

  /// Runs `body` after every earlier commit has finished, whether or not it
  /// succeeded.
  Future<void> _commit(Future<void> Function() body) {
    final run = _commits.then((_) => body());
    _commits = run.catchError((Object _) {});
    return run;
  }
}

final walletPirServerProvider =
    AsyncNotifierProvider<WalletPirServerNotifier, WalletPirServerState>(
      WalletPirServerNotifier.new,
    );

/// Keeps [walletPirServerProvider] alive from app start, so the saved server
/// is applied and refreshed without the app root rebuilding on its changes.
final walletPirServerActivatorProvider = Provider<void>((ref) {
  ref.listen(walletPirServerProvider, (_, _) {});
});
