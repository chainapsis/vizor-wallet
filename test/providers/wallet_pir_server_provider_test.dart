import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/settings/widgets/enhance_pir_privacy_control.dart';
import 'package:zcash_wallet/src/features/settings/widgets/mobile/mobile_private_queries_control.dart';
import 'package:zcash_wallet/src/features/settings/widgets/wallet_pir_server_popup.dart';
import 'package:zcash_wallet/src/features/settings/widgets/wallet_pir_server_settings.dart';
import 'package:zcash_wallet/src/providers/wallet_pir_server_provider.dart';
import 'package:zcash_wallet/src/providers/app_security_provider.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/wallet_pir_latency_provider.dart';
import 'package:zcash_wallet/src/providers/enhance_pir_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/services/wallet_pir/wallet_pir_config.dart';
import 'package:zcash_wallet/src/services/wallet_pir/wallet_pir_latency.dart';
import 'package:zcash_wallet/src/services/wallet_pir/wallet_pir_selection.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/l10n/app_localizations.dart';

final _en = lookupAppLocalizations(const Locale('en'));

const _sourceA = 'https://config.example/a/static.json?checksum=sha256:aaaa';
const _sourceB = 'https://config.example/b/static.json?checksum=sha256:bbbb';
const _mirror = 'https://config.example/dynamic.json';

const _preferenceKey = 'zcash_wallet_pir_preference_v1_mainnet';
const _legacyKey = 'zcash_wallet_pir_config_v1_mainnet';
const _cacheKey = 'zcash_wallet_pir_config_v2_mainnet';
const _legacyPin =
    'f0b0d989892cbccc72c17e7de7530f754d5e0b0292f682109a1f3d88025a77f9';
const _legacySource =
    'https://valargroup.github.io/wallet-pir-config/pins/prod/'
    '$_legacyPin/static-wallet-pir-config.json?checksum=sha256:$_legacyPin';

// Serialized by the Zakura libraries locked in release/v0.0.72 and v0.0.73.
const _legacyScope =
    '404fe26609635196529219bd4354f65b09793ef577a18e1883aa0b838295cf9a';

class _MemoryStore {
  final data = <String, String>{};
  final writeGates = <String, Completer<void>>{};
  String? failRead;
  String? failWrite;
  final reads = <String>[];

  late final storage = WalletPirConfigStore(
    read: (key) async {
      reads.add(key);
      if (key == failRead) throw Exception('storage unavailable');
      return data[key];
    },
    write: (key, value) async {
      if (key == failWrite) throw Exception('storage unavailable');
      for (final base in [...writeGates.keys]) {
        if (value.contains(base)) await writeGates.remove(base)!.future;
      }
      data[key] = value;
    },
  );

  WalletPirPreference? get preference => data[_preferenceKey] == null
      ? null
      : WalletPirPreference.decode(
          jsonDecode(data[_preferenceKey]!),
          _Resolver(),
        );

  WalletPirCachedConfig get cached =>
      WalletPirCachedConfig.fromJson(jsonDecode(data[_cacheKey]!)[_sourceA]);

  void legacy({String? custom, String? preset, bool? automatic}) {
    data[_legacyKey] = jsonEncode({
      _legacySource: {
        'customBaseUrl': custom,
        'selection': preset == null
            ? null
            : jsonEncode({'scope': _legacyScope, 'base': preset}),
        'snapshot': null,
        'automatic': ?automatic,
      },
    });
  }
}

/// Serves the static document (whose body names its source) and a dynamic
/// document per source. A gate holds a source's fetch open for race tests.
class _Fetcher implements WalletPirConfigFetcher {
  int requests = 0;
  final servers = <String, List<List<String>>>{};
  final failing = <String>{};
  final gates = <String, Completer<void>>{};
  String _lastStatic = '';

  @override
  Future<Uint8List> fetch(Uri uri) async {
    requests++;
    final url = uri.toString();
    if (url != _mirror) {
      final source = [
        _sourceA,
        _sourceB,
      ].firstWhere((s) => walletPirConfigTransportUri(s).toString() == url);
      await gates[source]?.future;
      if (failing.contains(source)) throw Exception('offline');
      _lastStatic = source;
      return Uint8List.fromList(utf8.encode(source));
    }
    return Uint8List.fromList(
      utf8.encode(jsonEncode(servers[_lastStatic] ?? const [])),
    );
  }
}

/// Stands in for the Rust profile with its selection rules: keep an
/// advertised choice, require a new one when it is removed, default to the
/// first server only without an earlier choice in the scope.
class _Resolver implements WalletPirConfigResolver {
  @override
  String normalizeCustomServer(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null ||
        uri.scheme.toLowerCase() != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const WalletPirConfigException('invalid custom server');
    }
    return uri
        .replace(scheme: 'https', host: uri.host.toLowerCase())
        .toString()
        .replaceFirst(RegExp(r'/+$'), '');
  }

  @override
  List<String> resolveStatic({
    required String source,
    required String network,
    required Uint8List staticBytes,
  }) {
    if (utf8.decode(staticBytes) != source) {
      throw const WalletPirConfigException('hash-pin mismatch');
    }
    return const [_mirror];
  }

  @override
  WalletPirConfigView resolve({
    required String source,
    required String network,
    required Uint8List staticBytes,
    required List<WalletPirMirrorAttempt> attempts,
    String? savedSelectionJson,
  }) {
    final bytes = attempts.last.bytes;
    if (bytes == null) throw WalletPirConfigException(attempts.last.error!);
    final snapshot = jsonEncode({
      'source': source,
      'servers': jsonDecode(utf8.decode(bytes)),
    });
    return revalidate(
      source: source,
      network: network,
      snapshotJson: snapshot,
      savedSelectionJson: savedSelectionJson,
    );
  }

  @override
  WalletPirConfigView revalidate({
    required String source,
    required String network,
    required String snapshotJson,
    String? savedSelectionJson,
  }) {
    final snapshot = jsonDecode(snapshotJson) as Map<String, dynamic>;
    if (snapshot['source'] != source) {
      throw const WalletPirConfigException('snapshot from another source');
    }
    final servers = [
      for (final s in snapshot['servers'] as List)
        WalletPirServerOption(label: s[0] as String, baseUrl: s[1] as String),
    ];
    final saved = savedSelectionJson == null
        ? null
        : jsonDecode(savedSelectionJson) as Map<String, dynamic>;
    final inScope = saved != null && saved['scope'] == source ? saved : null;
    String selection(String base) =>
        jsonEncode({'scope': source, 'base': base});
    final base = inScope?['base'] as String?;
    if (base != null) {
      final kept = servers.any((s) => s.baseUrl == base);
      return WalletPirConfigView(
        scope: source,
        snapshotJson: snapshotJson,
        servers: servers,
        selectionState: kept
            ? WalletPirSelectionState.kept
            : WalletPirSelectionState.selectionRequired,
        selectedBaseUrl: kept ? base : null,
        selectionJson: kept ? selection(base) : null,
        removedBaseUrl: kept ? null : base,
      );
    }
    if (servers.isEmpty) {
      return WalletPirConfigView(
        scope: source,
        snapshotJson: snapshotJson,
        servers: servers,
        selectionState: WalletPirSelectionState.noServers,
      );
    }
    return WalletPirConfigView(
      scope: source,
      snapshotJson: snapshotJson,
      servers: servers,
      selectionState: WalletPirSelectionState.defaulted,
      selectedBaseUrl: servers.first.baseUrl,
      selectionJson: selection(servers.first.baseUrl),
    );
  }

  @override
  String select({
    required String source,
    required String network,
    required String snapshotJson,
    required String baseUrl,
  }) {
    final view = revalidate(
      source: source,
      network: network,
      snapshotJson: snapshotJson,
    );
    if (!view.servers.any((s) => s.baseUrl == baseUrl)) {
      throw const WalletPirConfigException('not advertised');
    }
    return jsonEncode({'scope': source, 'base': baseUrl});
  }
}

class _BundledResolver extends _Resolver {
  late List<String> mirrors;

  @override
  List<String> resolveStatic({
    required String source,
    required String network,
    required Uint8List staticBytes,
  }) {
    final hash = sha256.convert(staticBytes);
    expect(
      source,
      'https://valargroup.github.io/wallet-pir-config/pins/prod/'
      '$hash/static-wallet-pir-config.json?checksum=sha256:$hash',
    );
    final document = jsonDecode(utf8.decode(staticBytes)) as Map;
    expect(document['network'], network);
    return mirrors = List<String>.from(document['dynamic_config_urls'] as List);
  }
}

class _LastMirrorOnly implements WalletPirConfigFetcher {
  _LastMirrorOnly(this.resolver);
  final _BundledResolver resolver;
  final requests = <String>[];

  @override
  Future<Uint8List> fetch(Uri uri) async {
    requests.add(uri.toString());
    if (requests.last != resolver.mirrors.last) {
      throw const WalletPirConfigException('offline');
    }
    return utf8.encode(jsonEncode([_a]));
  }
}

/// NEAR swap privacy fixed at `on`.
class _NearSwapPrivacy extends NearSwapPrivacyNotifier {
  _NearSwapPrivacy(this.on);
  final bool on;

  @override
  bool build() => on;
}

class _Harness {
  _Harness({
    String? source = _sourceA,
    String network = 'mainnet',
    bool privateQueriesOn = true,
    bool nearSwapPrivacy = false,
  }) {
    container = ProviderContainer(
      overrides: [
        walletPirConfigStoreProvider.overrideWithValue(store.storage),
        walletPirConfigResolverProvider.overrideWithValue(_Resolver()),
        walletPirConfigFetcherProvider.overrideWithValue(fetcher),
        walletPirConfigSourceProvider.overrideWithValue(source),
        walletPirNetworkProvider.overrideWithValue(network),
        walletPirRouteProvider.overrideWith((_) => route),
        walletPirClockProvider.overrideWithValue(() => now),
        walletPirIdleProvider.overrideWithValue(() => idle),
        walletPirHealthProvider.overrideWithValue((
          peek: (url) => failures[url],
          acknowledge: (url, id) {
            if (failures[url]?.receipt == id) failures.remove(url);
          },
        )),
        walletPirServerProbeProvider.overrideWithValue((url, cancel) async {
          probes.add(url);
          await probeGates.remove(url)?.future;
          return replies[url] ??
              const WalletPirPingSample.available(Duration(milliseconds: 42));
        }),
        walletPirConfigRepositoryLauncherProvider.overrideWithValue((
          uri,
        ) async {
          openedRepositories.add(uri);
          return true;
        }),
        enhancePirAvailableProvider.overrideWithValue(true),
        privateQueriesControlEnabledProvider.overrideWithValue(
          privateQueriesOn,
        ),
        nearSwapPrivacyProvider.overrideWith(
          () => _NearSwapPrivacy(nearSwapPrivacy),
        ),
        // Without a wallet, nothing is watched.
        swapRecoveryStatusReaderProvider.overrideWithValue(() async => null),
        walletPirServerApplierProvider.overrideWithValue((
          base, {
          cancelled,
          commitCustom,
          allowFallback,
        }) async {
          applying++;
          if (applying > maxApplying) maxApplying = applying;
          try {
            if (commitCustom != null) {
              final old = applied.lastOrNull;
              applied.add(null);
              try {
                await commitCustom();
              } catch (_) {
                applied.add(old);
                rethrow;
              }
              if (cancelled?.call() ?? false) {
                throw const WalletPirPreflightException(
                  WalletPirPingStatus.unavailable,
                );
              }
            }
            await applyGates.remove(base)?.future;
            applied.add(base);
          } finally {
            applying--;
          }
        }),
      ],
    );
    addTearDown(dispose);
  }

  var now = DateTime.utc(2026);
  var idle = true;
  bool? route = false;
  final probes = <String>[];
  final probeGates = <String, Completer<void>>{};
  final replies = <String, WalletPirPingSample>{};
  final failures = <String, PirHealth>{};
  final store = _MemoryStore();
  final fetcher = _Fetcher();

  /// Servers in the order their apply finished.
  final applied = <String?>[];
  final openedRepositories = <Uri>[];
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    container.dispose();
  }

  /// Holds open the next apply of a base.
  final applyGates = <String?, Completer<void>>{};
  var applying = 0;
  var maxApplying = 0;
  late ProviderContainer container;

  WalletPirServerNotifier get notifier =>
      container.read(walletPirServerProvider.notifier);

  WalletPirServerState get state =>
      container.read(walletPirServerProvider).requireValue;

  Future<void> start() async {
    await container.read(walletPirServerProvider.future);
    await pumpEventQueue();
  }

  /// A fresh app start over the same storage.
  _Harness restart({String source = _sourceA}) {
    final next = _Harness(source: source);
    next.store.data.addAll(store.data);
    next.fetcher.servers.addAll(fetcher.servers);
    next.fetcher.failing.addAll(fetcher.failing);
    dispose();
    return next;
  }
}

const _a = ['Server A', 'https://a.example'];
const _b = ['Server B', 'https://b.example'];
const _c = ['Server C', 'https://c.example'];

String? _savedBase(_Harness h) => h.store.preference?.preset;

class _Security extends AppSecurityNotifier {
  @override
  AppSecurityState build() =>
      const AppSecurityState(isPasswordConfigured: true, isUnlocked: true);
  @override
  void lock() => state = state.copyWith(isUnlocked: false);
}

class _Direct extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState.off();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Mainnet keeps a PIR route while private queries are off but respects locking',
    () {
      final container = ProviderContainer(
        overrides: [
          walletPirConfigSourceProvider.overrideWithValue(_sourceA),
          privateQueriesControlEnabledProvider.overrideWithValue(false),
          swapRecoveryUsesServerProvider.overrideWith((_) async => false),
          appSecurityProvider.overrideWith(_Security.new),
          networkPrivacyProvider.overrideWith(_Direct.new),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(walletPirRouteProvider), isFalse);
      container.read(appSecurityProvider.notifier).lock();
      expect(container.read(walletPirRouteProvider), isNull);
    },
  );

  group('PIR preference migration', () {
    test(
      'a canonical preset is used immediately and after a pin change',
      () async {
        var h = _Harness();
        h.fetcher.servers[_sourceA] = [_a, _b];
        await h.start();
        await h.notifier.selectServer('https://b.example/');
        expect(h.state.activeBaseUrl, _b[1]);
        expect(_savedBase(h), _b[1]);
        expect(h.state.usingFallback, isFalse);
        h = h.restart(source: _sourceB);
        h.fetcher.servers[_sourceB] = [_c, _b];
        await h.start();
        expect(h.applied.last, _b[1]);
        expect(h.probes, [_b[1]]);
      },
    );

    test(
      'skipped release imports only the v1 choice, not the old list or timing',
      () async {
        final h = _Harness(source: _sourceB);
        h.store.legacy(preset: _b[1]);
        final original = h.store.data[_legacyKey];
        h.fetcher.failing.add(_sourceB);
        await h.start();
        expect(h.state.automatic, isFalse);
        expect(h.state.primary, _b[1]);
        expect(h.state.config, isNull);
        expect(h.state.activeBaseUrl, isNull);
        expect(h.probes, isEmpty);
        h.fetcher.failing.clear();
        h.fetcher.servers[_sourceB] = [_a, _c];
        await h.notifier.refresh();
        expect(h.state.usingFallback, isTrue);
        expect(h.state.activeBaseUrl, _a[1]);
        expect(h.probes, isNot(contains(_b[1])));
        expect(_savedBase(h), _b[1]);
        expect(h.store.data[_legacyKey], original);
        final next = h.restart();
        next.fetcher.servers[_sourceA] = [_c, _b];
        await next.start();
        expect(next.probes, [_b[1]]);
        expect(next.state.activeBaseUrl, _b[1]);
        expect(next.state.usingFallback, isFalse);
      },
    );

    test(
      'an older default is a preset, explicit Automatic wins on restart',
      () async {
        var h = _Harness();
        h.store.legacy(preset: _a[1]);
        h.fetcher.servers[_sourceA] = [_b, _a];
        await h.start();
        expect(h.probes, [_a[1]]);
        await h.notifier.selectAutomatic();
        h = h.restart(source: _sourceB);
        h.fetcher.servers[_sourceB] = [_c, _b];
        await h.start();
        expect(h.state.automatic, isTrue);
        expect(h.state.activeBaseUrl, _c[1]);
        expect(h.store.reads, isNot(contains(_legacyKey)));
      },
    );

    test(
      'explicit v1 Automatic ignores the serialized default and old hints',
      () async {
        var h = _Harness();
        h.store.legacy(automatic: true, preset: _b[1]);
        h.fetcher.servers[_sourceA] = [_a, _b];
        await h.start();
        expect(h.state.automatic, isTrue);
        expect(h.store.cached.lastGoodBaseUrl, _a[1]);
        h = h.restart(source: _sourceB);
        h.fetcher.servers[_sourceB] = [_a, _b];
        h.replies[_b[1]] = const WalletPirPingSample.available(
          Duration(milliseconds: 8),
        );
        await h.start();
        expect(h.probes, containsAll([_a[1], _b[1]]));
        expect(h.state.activeBaseUrl, _b[1]);
      },
    );

    test(
      'Custom beats stale selection, survives write failure, offline restart and pin changes',
      () async {
        var h = _Harness();
        h.store.legacy(custom: _b[1], preset: _a[1]);
        final original = h.store.data[_legacyKey];
        h.store.failWrite = _preferenceKey;
        h.fetcher.servers[_sourceA] = [_a, _b];
        await h.start();
        expect(h.store.preference, isNull);
        expect(h.state.customServer?.baseUrl, _b[1]);
        expect(h.probes, everyElement(_b[1]));
        expect(h.applied.last, _b[1]);
        expect(h.store.data[_legacyKey], original);
        h = h.restart(source: _sourceB);
        h.fetcher.failing.add(_sourceB);
        await h.start();
        expect(h.state.config, isNull);
        expect(h.applied.last, _b[1]);
        expect(h.store.preference?.custom?.baseUrl, _b[1]);
        h = h.restart();
        h.replies[_b[1]] = const WalletPirPingSample.incompatible();
        await h.start();
        expect(h.probes, isNotEmpty);
        expect(h.probes, everyElement(_b[1]));
        expect(h.state.activeBaseUrl, isNull);
        expect(h.applied.whereType<String>(), isEmpty);
        expect(h.store.data[_legacyKey], original);
      },
    );

    test(
      'a new custom choice wins over v1 after a pin change and a corrupt cache',
      () async {
        var h = _Harness();
        h.store.legacy(custom: _a[1]);
        h.fetcher.servers[_sourceA] = [_a];
        await h.start();
        await h.notifier.selectCustomServer(_b[1]);
        h = h.restart(source: _sourceB);
        h.store.data[_cacheKey] = 'not-json';
        h.fetcher.servers[_sourceB] = [_a, _c];
        await h.start();
        expect(h.state.customServer?.baseUrl, _b[1]);
        expect(h.probes, everyElement(_b[1]));
        expect(h.applied.last, _b[1]);
        expect(h.store.reads, isNot(contains(_legacyKey)));
      },
    );

    test(
      'a failed explicit write does not replace a migrated Custom choice',
      () async {
        final h = _Harness();
        h.store.legacy(custom: _c[1]);
        h.fetcher.servers[_sourceA] = [_a];
        await h.start();
        h.store.failWrite = _preferenceKey;
        await expectLater(h.notifier.selectAutomatic(), throwsException);
        expect(h.state.customServer?.baseUrl, _c[1]);
        expect(h.applied.last, _c[1]);
        expect(h.store.preference?.custom?.baseUrl, _c[1]);
      },
    );

    for (final key in [_preferenceKey, _legacyKey]) {
      testWidgets('a failed read of $key retries before any public probe', (
        tester,
      ) async {
        final h = _Harness();
        h.store.legacy(custom: _c[1]);
        h.store.failRead = key;
        h.fetcher.servers[_sourceA] = [_a];
        h.container.listen(walletPirServerProvider, (_, _) {});
        await tester.pump();
        expect(h.store.reads, contains(key));
        expect(h.probes, isEmpty);
        expect(h.applied, isEmpty);
        expect(h.store.preference, isNull);
        h.store.failRead = null;
        await tester.pump(const Duration(seconds: 1));
        expect(h.applied.last, _c[1]);
        expect(h.probes, everyElement(_c[1]));
        h.dispose();
      });
    }

    test(
      'a corrupt preference never falls through to a stale preset',
      () async {
        final store = _MemoryStore();
        store.legacy(preset: _a[1]);
        store.data[_preferenceKey] = '{"mode":"custom"}';
        await expectLater(
          store.storage.loadPreference('mainnet', _Resolver()),
          throwsFormatException,
        );
        expect(store.reads, [_preferenceKey]);
        expect(store.data[_preferenceKey], '{"mode":"custom"}');
      },
    );

    test(
      'only the released network and source can supply v1 settings',
      () async {
        final store = _MemoryStore();
        store.legacy(custom: _c[1]);
        store.data['zcash_wallet_pir_config_v1_testnet'] =
            store.data[_legacyKey]!;
        final other = await store.storage.loadPreference(
          'testnet',
          _Resolver(),
        );
        expect(other.automatic, isTrue);
        expect(store.preference, isNull);
        store.data[_legacyKey] = jsonEncode({
          _sourceB: {'customBaseUrl': _b[1]},
        });
        final main = await store.storage.loadPreference('mainnet', _Resolver());
        expect(main.automatic, isTrue);
      },
    );
  });

  test(
    'mainnet verifies bundled bytes and only requests dynamic mirrors',
    () async {
      final resolver = _BundledResolver();
      final fetcher = _LastMirrorOnly(resolver);
      final view = await fetchWalletPirConfig(
        fetcher: fetcher,
        resolver: resolver,
        source: kProductionWalletPirConfigSource,
        network: 'mainnet',
      );
      expect(fetcher.requests, resolver.mirrors);
      expect(view.selectedBaseUrl, _a.last);
    },
  );

  testWidgets(
    'the list refreshes every five minutes and pauses in the background',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a];
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: Consumer(
            builder: (_, ref, _) {
              ref.watch(walletPirServerProvider);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(h.fetcher.requests, 2);
      await tester.pump(kWalletPirConfigRefreshInterval);
      await tester.pumpAndSettle();
      expect(h.fetcher.requests, 4);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 10));
      expect(h.fetcher.requests, 4);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(h.fetcher.requests, 6);
      await tester.pump(kWalletPirConfigRefreshInterval);
      await tester.pumpAndSettle();
      expect(h.fetcher.requests, 8);
      h.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 5));
      expect(h.fetcher.requests, 8);
    },
  );

  test(
    'a pending check cannot install a result after a route change',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      h.now = h.now.add(const Duration(minutes: 15));
      h.replies[_a[1]] = const WalletPirPingSample.unavailable();
      final gate = h.probeGates[_b[1]] = Completer<void>();
      final round = h.notifier.refreshHealth();
      await pumpEventQueue();
      expect(h.probeGates, isEmpty);
      h.route = null;
      h.container.invalidate(walletPirRouteProvider);
      expect(h.container.read(walletPirRouteProvider), h.route);
      await round;
      gate.complete();
      await pumpEventQueue();
      expect(h.applied, isNot(contains(_b[1])));
      h.route = true;
      h.container.invalidate(walletPirRouteProvider);
      expect(h.container.read(walletPirRouteProvider), h.route);
      await pumpEventQueue();
      expect(h.applied.last, _b[1]);
    },
  );

  test('automatic triggers do not replace an in-flight config fetch', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a];
    await h.start();
    final gate = h.fetcher.gates[_sourceA] = Completer<void>();
    final first = h.notifier.refreshAutomatically();
    await pumpEventQueue();
    final inFlightRequests = h.fetcher.requests;
    await h.notifier.refreshAutomatically();
    expect(h.fetcher.requests, inFlightRequests);
    gate.complete();
    await first;
  });

  testWidgets('the settings popup offers both servers and saves the choice', (
    tester,
  ) async {
    const primary = 'https://wallet-pir.valargroup.dev';
    const secondary = 'https://wallet-pir-secondary.valargroup.dev';
    final h = _Harness();
    var toggles = 0;
    h.fetcher.servers[_sourceA] = [
      ['Valargroup Wallet PIR', primary],
      ['Valargroup Wallet PIR Secondary', secondary],
    ];
    await tester.runAsync(h.start);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.dark,
            child: Scaffold(
              body: kAppFormFactor == AppFormFactor.mobile
                  ? MobilePrivateQueriesControl(
                      onRequest: () async => toggles++,
                    )
                  : EnhancePirPrivacyControl(
                      enabled: true,
                      onToggle: () => toggles++,
                      transition: null,
                    ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(WalletPirServerSettingsButton), findsOneWidget);
    expect(find.text('Valargroup Wallet PIR'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('wallet_pir_server_settings_button')),
    );
    await tester.pumpAndSettle();
    expect(
      toggles,
      0,
      reason: 'opening settings does not toggle private queries',
    );
    expect(find.text('Valargroup Wallet PIR'), findsOneWidget);
    expect(find.text('Valargroup Wallet PIR Secondary'), findsOneWidget);
    expect(find.text('Check for updates'), findsNothing);
    expect(find.text('42ms'), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('wallet_pir_share_server')));
    await tester.pumpAndSettle();
    expect(h.openedRepositories, [
      Uri.parse('https://github.com/valargroup/wallet-pir-config'),
    ]);
    expect(h.state.selectedBaseUrl, primary);
    expect(find.text('Change server list'), findsNothing);
    expect(find.byType(EditableText), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('wallet_pir_server_option_$secondary')),
    );
    await tester.runAsync(() => pumpEventQueue());
    await tester.pumpAndSettle();
    expect(h.applied.last, secondary);
    expect(h.state.selectedBaseUrl, secondary);
    expect(_savedBase(h), secondary);
    expect(
      find.text('Choose a server'),
      findsNothing,
      reason: 'selection closes the popup',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    final restarted = h.restart();
    await tester.runAsync(restarted.start);
    expect(restarted.state.selectedBaseUrl, secondary);
    expect(restarted.applied.last, secondary);
    restarted.dispose();
  });

  testWidgets('the settings icon is disabled when private queries are off', (
    tester,
  ) async {
    final h = _Harness(privateQueriesOn: false);
    var toggles = 0;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.dark,
            child: Scaffold(
              body: kAppFormFactor == AppFormFactor.mobile
                  ? MobilePrivateQueriesControl(
                      onRequest: () async => toggles++,
                    )
                  : EnhancePirPrivacyControl(
                      enabled: false,
                      onToggle: () => toggles++,
                      transition: null,
                    ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final button = find.byKey(
      const ValueKey('wallet_pir_server_settings_button'),
    );
    expect(tester.widget<AppButton>(button).onPressed, isNull);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Choose a server'), findsNothing);
    expect(
      toggles,
      0,
      reason: 'the disabled icon does not turn private queries on',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    h.dispose();
  });

  testWidgets(
    'with private queries off, swap recovery can replace a removed server',
    (tester) async {
      final h = _Harness(privateQueriesOn: false, nearSwapPrivacy: true);
      h.fetcher.servers[_sourceA] = [_a, _b];
      await tester.runAsync(h.start);
      h.fetcher.servers[_sourceA] = [_b];
      await tester.runAsync(h.notifier.refresh);
      expect(h.state.activeBaseUrl, _b[1]);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: AppTheme(
              data: AppThemeData.dark,
              child: Scaffold(
                body: kAppFormFactor == AppFormFactor.mobile
                    ? MobilePrivateQueriesControl(onRequest: () async {})
                    : EnhancePirPrivacyControl(
                        enabled: false,
                        onToggle: () {},
                        transition: null,
                      ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('wallet_pir_server_settings_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('wallet_pir_server_option_${_b[1]}')),
      );
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpAndSettle();
      // Applying a server owes swap recovery a round.
      expect(h.applied.last, _b[1]);
      expect(h.state.needsSelection, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      h.dispose();
    },
  );

  testWidgets('a failed server change stays open and can be retried', (
    tester,
  ) async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    // Keep the provider and failing future in the widget test's error zone.
    final started = h.container.read(walletPirServerProvider.future);
    await tester.pump();
    await started;
    await tester.pump();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(
            data: AppThemeData.dark,
            child: const Scaffold(
              body: WalletPirServerSettingsButton(enabled: true),
            ),
          ),
        ),
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('wallet_pir_server_settings_button')),
    );
    await tester.pumpAndSettle();
    final failing = h.applyGates[_b[1]] = Completer<void>();
    final second = find.byKey(ValueKey('wallet_pir_server_option_${_b[1]}'));
    await tester.tap(second);
    await tester.pump();
    failing.completeError(StateError('db busy'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text("Couldn't change server. Try again."), findsOneWidget);
    expect(find.text('Choose a server'), findsOneWidget);
    expect(h.state.selectedBaseUrl, _b[1]);
    expect(h.state.activeBaseUrl, isNull);

    await tester.tap(second);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(h.state.selectedBaseUrl, _b[1]);
    expect(find.text('Choose a server'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    h.dispose();
  });

  testWidgets(
    'the custom editor validates, cancels and saves without changing the source',
    (tester) async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await tester.runAsync(h.start);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: AppTheme(
              data: AppThemeData.dark,
              child: const Scaffold(
                body: WalletPirServerSettingsButton(enabled: true),
              ),
            ),
          ),
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('wallet_pir_server_settings_button')),
      );
      await tester.pumpAndSettle();
      final customOption = find.byKey(
        const ValueKey('wallet_pir_custom_server_option'),
      );
      await tester.tap(customOption);
      await tester.pumpAndSettle();
      final save = find.byKey(const ValueKey('wallet_pir_custom_server_save'));
      await tester.enterText(
        find.byType(EditableText),
        'http://custom.example',
      );
      await tester.pumpAndSettle();
      expect(tester.widget<AppButton>(save).onPressed, isNull);
      expect(find.textContaining('Enter an HTTPS base URL'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.state.selectedBaseUrl, _a[1]);

      await tester.tap(customOption);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(EditableText),
        'https://custom.example/pir/',
      );
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.runAsync(() => pumpEventQueue());
      await tester.pumpAndSettle();
      expect(h.state.source, _sourceA);
      expect(h.state.selectedBaseUrl, 'https://custom.example/pir');
      expect(h.store.preference?.custom?.baseUrl, 'https://custom.example/pir');
      expect(find.byType(EditableText), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('wallet_pir_server_settings_button')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Custom server'), findsOneWidget);
      expect(find.text('custom.example/pir'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      h.dispose();
    },
  );

  test(
    'Automatic ranks compatible servers and rechecks the saved hint after restart',
    () async {
      var h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b, _c];
      h.replies[_a[1]] = const WalletPirPingSample.incompatible();
      h.replies[_c[1]] = const WalletPirPingSample.available(
        Duration(milliseconds: 12),
      );
      await h.start();
      expect(h.state.automatic, isTrue);
      expect(h.state.activeBaseUrl, _c[1]);
      final cached = h.store.cached;
      expect(cached.lastGoodBaseUrl, _c[1]);
      expect(h.store.preference!.automatic, isTrue);
      h = h.restart();
      h.replies[_c[1]] = const WalletPirPingSample.incompatible();
      await h.start();
      expect(h.probes.first, _c[1]);
      expect(h.applied, isNot(contains(_c[1])));
      expect(h.state.activeBaseUrl, _a[1]);
    },
  );

  test(
    'a legacy selection stays manual and fails back after two healthy checks',
    () async {
      var h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b, _c];
      await h.start();
      await h.notifier.selectServer(_b[1]);
      h.store.data.remove(_preferenceKey);
      h.store.legacy(preset: _b[1]);
      h = h.restart();
      await h.start();
      expect(h.state.automatic, isFalse);
      h.failures[_b[1]] = const PirHealth(receipt: 1, refused: 1);
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, _b[1]);
      h.failures[_b[1]] = const PirHealth(receipt: 2, refused: 1);
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, _a[1]);
      expect(h.state.usingFallback, isTrue);
      expect(_savedBase(h), _b[1]);
      expect(walletPirServerStatusText(_en, h.state)!.text, contains(_a[1]));
      for (final expected in [_a[1], _b[1]]) {
        h.now = h.now.add(const Duration(minutes: 1));
        await h.notifier.refreshHealth();
        expect(h.state.activeBaseUrl, expected);
      }
      expect(h.state.usingFallback, isFalse);
      await h.notifier.selectAutomatic();
      expect(h.state.automatic, isTrue);
      expect(h.state.activeBaseUrl, _a[1]);
    },
  );

  test('a listed URL entered as custom never escapes to the list', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    h.replies[_b[1]] = const WalletPirPingSample.incompatible();
    await expectLater(
      h.notifier.selectCustomServer(_b[1]),
      throwsA(isA<WalletPirPreflightException>()),
    );
    expect(h.state.automatic, isTrue);
    expect(h.store.preference?.custom?.baseUrl, isNull);
    h.replies.clear();
    await h.notifier.selectCustomServer(_b[1]);
    h.probes.clear();
    h.failures[_b[1]] = const PirHealth(receipt: 1, incompatible: true);
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, isNull);
    expect(h.state.customServer!.baseUrl, _b[1]);
    expect(h.applied.last, isNull);
    h.now = h.now.add(const Duration(minutes: 5));
    await h.notifier.refreshHealth();
    expect(h.probes, isEmpty);
    expect(h.state.activeBaseUrl, isNull);
    h.now = h.now.add(const Duration(minutes: 25));
    await h.notifier.refreshHealth();
    expect(h.probes, [_b[1]]);
    expect(h.state.activeBaseUrl, _b[1]);
  });

  test(
    'no usable server fails closed and retries without waiting for a config change',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      h.replies[_a[1]] = const WalletPirPingSample.stale();
      h.replies[_b[1]] = const WalletPirPingSample.incompatible();
      await h.start();
      expect(h.state.activeBaseUrl, isNull);
      expect(
        walletPirServerStatusText(_en, h.state)!.text,
        _en.settingsPirNoCompatible,
      );
      h.replies.clear();
      h.probes.clear();
      h.now = h.now.add(const Duration(minutes: 1));
      await h.notifier.refreshHealth();
      expect(h.probes, [_a[1]]);
      expect(h.state.activeBaseUrl, _a[1]);
    },
  );

  test(
    'automatic speed switches wait for both a material gain and an idle wallet',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      h.replies[_a[1]] = const WalletPirPingSample.available(
        Duration(milliseconds: 125),
      );
      for (final delay in [5, 10, 15, 15]) {
        h.now = h.now.add(Duration(minutes: delay));
        await h.notifier.refreshHealth();
        if (h.now.minute == 15) {
          h.replies[_a[1]] = const WalletPirPingSample.available(
            Duration(milliseconds: 555),
          );
          h.idle = false;
        } else if (h.now.minute == 30) {
          h.idle = true;
        }
        expect(h.state.activeBaseUrl, h.now.minute == 45 ? _b[1] : _a[1]);
      }
    },
  );

  test('listed primary lagging despite successful probes', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    await h.notifier.selectServer(_a[1]);
    h.probes.clear();
    for (var i = 0; i < 6; i++) {
      h.now = h.now.add(const Duration(minutes: 5));
      h.replies[_a[1]] = WalletPirPingSample.available(
        const Duration(milliseconds: 200),
        heights: [100, 100 + i * 10, 100],
      );
      h.replies[_b[1]] = WalletPirPingSample.available(
        const Duration(milliseconds: 50),
        heights: [200 + i * 10, 200 + i * 10, 200 + i * 10],
      );
      await h.notifier.refreshHealth();
      await h.notifier.refresh();
    }
    expect(h.state.activeBaseUrl, _b[1]);
    expect(h.probes, contains(_b[1]));
    h.replies[_a[1]] = h.replies[_b[1]]!;
    for (var i = 0; i < 2; i++) {
      h.now = h.now.add(const Duration(minutes: 1));
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, i == 0 ? _b[1] : _a[1]);
    }
  });

  test(
    'runtime incompatibility report survives if storage read fails',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      h.failures[_a[1]] = const PirHealth(receipt: 1, incompatible: true);
      h.store.failRead = _preferenceKey;
      h.store.reads.clear();
      await h.notifier.refreshHealth();
      expect(h.failures, isEmpty);
      await h.notifier.refresh();
      expect(h.state.refreshError, isNull);
      expect(h.store.reads, isEmpty);
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, _b[1]);
    },
  );

  test('faster candidate found when busy, check again after idle', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    h.idle = false;
    h.replies[_a[1]] = const WalletPirPingSample.available(
      Duration(milliseconds: 1300),
    );
    h.now = h.now.add(const Duration(minutes: 15));
    await h.notifier.refreshHealth();
    h.idle = true;
    h.probes.clear();
    {
      h.now = h.now.add(const Duration(seconds: 10));
      await h.notifier.refreshHealth();
    }
    expect(h.state.activeBaseUrl, _b[1]);
    expect(h.probes, contains(_b[1]));
  });
  test(
    'route change during custom write, old installation until preflight completes',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      final hold = h.store.writeGates[_b[1]] = Completer<void>();
      final choice = expectLater(
        h.notifier.selectCustomServer(_b[1]),
        throwsA(isA<WalletPirPreflightException>()),
      );
      await pumpEventQueue();
      expect(h.store.writeGates, isEmpty);
      h.route = null;
      h.container.invalidate(walletPirRouteProvider);
      expect(h.container.read(walletPirRouteProvider), isNull);
      hold.complete();
      await choice;
      expect(h.store.preference?.custom?.baseUrl, _b[1]);
      final wait = h.probeGates[_b[1]] = Completer<void>();
      h.route = true;
      h.container.invalidate(walletPirRouteProvider);
      expect(h.container.read(walletPirRouteProvider), true);
      await pumpEventQueue();
      expect(h.probeGates, isEmpty);
      expect(h.applied.last, isNull);
      expect(h.state.activeBaseUrl, isNull);
      wait.complete();
      await pumpEventQueue();
      expect(h.applied.last, _b[1]);
    },
  );
  test('short launches do not restart the comparison interval', () async {
    var h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    for (final minute in [6, 12, 16]) {
      h = h.restart();
      h.now = DateTime.utc(2026, 1, 1, 0, minute);
      h.replies[_a[1]] = const WalletPirPingSample.available(
        Duration(milliseconds: 1800),
      );
      await h.start();
      expect(h.probes, minute < 15 ? [_a[1]] : [_a[1], _b[1]]);
      expect(h.state.activeBaseUrl, minute < 15 ? _a[1] : _b[1]);
    }
  });
  test('a very slow warm start triggers early comparison', () async {
    var h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    h = h.restart();
    h.now = DateTime.utc(2026, 1, 1, 0, 1);
    h.replies[_a[1]] = const WalletPirPingSample.available(
      Duration(seconds: 3),
    );
    await h.start();
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, _b[1]);
  });
  test('a twelve hour old comparison is discarded', () async {
    var h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    h = h.restart();
    h.now = DateTime.utc(2026, 1, 1, 12);
    await h.start();
    expect(h.probes, [_a[1], _b[1]]);
  });
  test('outage skips a healthy metadata result immediately', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    await h.notifier.selectServer(_a[1]);
    h.idle = false;
    h.failures[_a[1]] = const PirHealth(receipt: 1, outage: true);
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, _b[1]);
  });
  test('only matching real query success clears spaced failures', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    await h.notifier.selectServer(_a[1]);
    for (final event in [
      const PirHealth(receipt: 1, refused: 1),
      const PirHealth(receipt: 2, succeeded: 1),
      const PirHealth(receipt: 3, refused: 1),
      const PirHealth(receipt: 4, refused: 2),
      const PirHealth(receipt: 5, succeeded: 2),
      const PirHealth(receipt: 6, refused: 1),
    ]) {
      h.now = h.now.add(const Duration(seconds: 70));
      h.failures[_a[1]] = event;
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, event.receipt == 6 ? _b[1] : _a[1]);
    }
  });
  test('repeated coverage misses compare even a moving service', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    await h.notifier.selectServer(_a[1]);
    for (var i = 1; i <= 3; i++) {
      h.replies[_a[1]] = WalletPirPingSample.available(
        const Duration(milliseconds: 20),
        heights: [100 + i],
      );
      h.replies[_b[1]] = WalletPirPingSample.available(
        const Duration(milliseconds: 50),
        heights: [200 + i],
      );
      h.now = h.now.add(const Duration(seconds: 65));
      h.failures[_a[1]] = PirHealth(receipt: i, behind: 1);
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, i == 3 ? _b[1] : _a[1]);
    }
  });
  test('late receipt is kept while processing the first one', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    final hold = h.probeGates[_a[1]] = Completer<void>();
    h.failures[_a[1]] = const PirHealth(receipt: 1, refused: 1);
    final check = h.notifier.refreshHealth();
    await pumpEventQueue();
    expect(h.failures[_a[1]]?.receipt, 1);
    h.failures[_a[1]] = const PirHealth(receipt: 2, incompatible: true);
    hold.complete();
    await check;
    expect(h.failures[_a[1]]?.receipt, 2);
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, _b[1]);
  });

  test(
    'success then refusal in one poll starts a new failure series',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      for (var i = 1; i <= 3; i++) {
        h.failures[_a[1]] = PirHealth(
          receipt: i,
          refused: 1,
          succeeded: i == 2 ? 1 : 0,
        );
        await h.notifier.refreshHealth();
        expect(h.state.activeBaseUrl, i == 3 ? _b[1] : _a[1]);
      }
    },
  );

  test('a refusal on Direct does not count on Tor', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    h.failures[_a[1]] = const PirHealth(receipt: 1, refused: 1);
    await h.notifier.refreshHealth();
    h.route = true;
    h.container.invalidate(walletPirRouteProvider);
    expect(h.container.read(walletPirRouteProvider), true);
    await pumpEventQueue();
    h.failures[_a[1]] = const PirHealth(receipt: 2, refused: 1);
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, _a[1]);
  });

  test('an apply failure retries the same unacknowledged outage', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    final hold = h.applyGates[_b[1]] = Completer<void>();
    h.failures[_a[1]] = const PirHealth(receipt: 1, outage: true);
    final check = h.notifier.refreshHealth();
    await pumpEventQueue();
    hold.completeError(StateError('cleanup failed'));
    await check;
    expect(h.failures, isNotEmpty);
    expect(h.store.cached.lastGoodBaseUrl, _a[1]);
    expect(h.state.activeBaseUrl, isNull);
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, _b[1]);
    expect(h.failures, isEmpty);
  });

  test(
    'a sync starting during list persistence postpones the speed switch',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      h.replies[_a[1]] = const WalletPirPingSample.available(
        Duration(milliseconds: 900),
      );
      final hold = h.store.writeGates[_a[1]] = Completer<void>();
      h.now = h.now.add(const Duration(minutes: 15));
      final check = h.notifier.refresh();
      await pumpEventQueue();
      expect(h.store.writeGates, isEmpty);
      h.idle = false;
      hold.complete();
      await check;
      expect(h.state.activeBaseUrl, _a[1]);
      expect(h.store.cached.lastGoodBaseUrl, _a[1]);
      h.idle = true;
      h.now = h.now.add(const Duration(seconds: 10));
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, _b[1]);
    },
  );

  test('replacement of a warm hint starts a fresh residence period', () async {
    var h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    h = h.restart();
    await h.start();
    h.failures[_a[1]] = const PirHealth(receipt: 1, outage: true);
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, _b[1]);
    h.replies[_b[1]] = const WalletPirPingSample.available(
      Duration(seconds: 3),
    );
    for (final minute in [5, 15]) {
      h.now = DateTime.utc(2026, 1, 1, 0, minute);
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, minute == 5 ? _b[1] : _a[1]);
    }
  });

  test('Automatic breaks ties in published order', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();

    expect(h.state.selectedBaseUrl, 'https://a.example');
    expect(h.applied.last, 'https://a.example');
    expect(h.store.preference!.automatic, isTrue);
  });

  test(
    'a custom choice survives refresh and restart until a listed server is chosen',
    () async {
      var h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      await h.notifier.selectCustomServer('https://custom.example/pir/');
      expect(h.state.selectedBaseUrl, 'https://custom.example/pir');
      expect(h.state.customServer?.isValid, isTrue);
      expect(
        h.state.servers.map((server) => server.baseUrl),
        isNot(contains('https://custom.example/pir')),
      );

      h.fetcher.servers[_sourceA] = [_b];
      await h.notifier.refresh();
      expect(h.state.selectedBaseUrl, 'https://custom.example/pir');
      expect(h.state.needsSelection, isFalse);
      h = h.restart();
      await h.start();
      expect(h.applied.last, 'https://custom.example/pir');
      expect(h.state.selectedServer?.label, 'Custom server');

      await h.notifier.selectServer(_b[1]);
      expect(h.state.customServer, isNull);
      expect(h.store.preference?.custom?.baseUrl, isNull);
      h = h.restart();
      await h.start();
      expect(h.applied.last, _b[1]);
      expect(h.state.customServer, isNull);
      h.dispose();
    },
  );

  test(
    'invalid custom input changes neither the server nor saved preference',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a];
      await h.start();
      await expectLater(
        h.notifier.selectCustomServer('http://custom.example'),
        throwsA(isA<WalletPirConfigException>()),
      );
      expect(h.applied.last, _a[1]);
      expect(h.state.customServer, isNull);
      expect(h.store.preference?.custom?.baseUrl, isNull);
      h.dispose();
    },
  );

  test(
    'an invalid saved custom server never falls back to a listed server',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a];
      h.store.legacy(custom: 'http://custom.example');
      await h.start();
      expect(h.state.selectedBaseUrl, isNull);
      expect(h.state.needsSelection, isTrue);
      expect(h.applied.whereType<String>(), isEmpty);
      await h.notifier.selectServer(_a[1]);
      expect(h.state.customServer, isNull);
      expect(h.applied.last, _a[1]);
      h.dispose();
    },
  );

  test(
    'a custom server can be used while the published list is unavailable',
    () async {
      var h = _Harness();
      h.fetcher.failing.add(_sourceA);
      await h.start();
      await h.notifier.selectCustomServer('https://custom.example');
      h = h.restart();
      await h.start();
      expect(h.state.config, isNull);
      expect(h.applied.last, 'https://custom.example');
      expect(
        walletPirServerStatusText(_en, h.state)?.text,
        contains('custom server is still selected'),
      );
      h.dispose();
    },
  );

  test(
    'a custom choice made during a refresh survives its completion',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      final gate = h.fetcher.gates[_sourceA] = Completer<void>();
      final refresh = h.notifier.refresh();
      await pumpEventQueue();
      await h.notifier.selectCustomServer('https://custom.example');
      gate.complete();
      await refresh;
      expect(h.applied.last, 'https://custom.example');
      expect(h.state.selectedBaseUrl, 'https://custom.example');
      h.dispose();
    },
  );

  test('an empty list selects nothing and sends no traffic', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [];
    await h.start();

    expect(h.state.hasNoServers, isTrue);
    expect(h.applied.whereType<String>(), isEmpty);
    expect(
      walletPirServerStatusText(_en, h.state)!.text,
      contains('No servers are offered'),
    );
  });

  test('reorder and relabel keep the explicit choice', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    await h.notifier.selectServer('https://b.example');
    expect(h.applied.last, 'https://b.example');

    h.fetcher.servers[_sourceA] = [
      ['Renamed B', 'https://b.example'],
      _a,
    ];
    await h.notifier.refresh();
    expect(h.state.selectedBaseUrl, 'https://b.example');
    expect(h.state.selectedServer!.label, 'Renamed B');
  });

  test(
    'a removed primary stays saved while a backup serves across restarts',
    () async {
      var h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      await h.notifier.selectServer('https://b.example');

      h.fetcher.servers[_sourceA] = [_a];
      await h.notifier.refresh();
      expect(h.state.usingFallback, isTrue);
      expect(h.applied.last, _a[1]);
      expect(_savedBase(h), _b[1]);

      h = h.restart();
      await h.start();
      expect(h.state.usingFallback, isTrue);
      expect(h.applied.last, _a[1]);
      expect(_savedBase(h), _b[1]);

      await h.notifier.selectServer('https://a.example');
      expect(h.state.needsSelection, isFalse);
      expect(h.applied.last, 'https://a.example');
    },
  );

  test('an outage keeps the last good list and says so', () async {
    var h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();

    h = h.restart();
    h.fetcher.failing.add(_sourceA);
    await h.start();
    expect(h.state.selectedBaseUrl, 'https://a.example');
    expect(h.state.refreshError, isNotNull);
    expect(h.applied, isNot(contains(null)));
    expect(
      walletPirServerStatusText(_en, h.state)!.text,
      contains('Using the last list loaded'),
    );
  });

  test('an older refresh cannot replace a newer server list', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a];
    await h.start();

    final gate = h.fetcher.gates[_sourceA] = Completer<void>();
    final older = h.notifier.refresh();
    await pumpEventQueue();
    h.fetcher.gates.remove(_sourceA);
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.notifier.refresh();
    await h.notifier.selectServer('https://b.example');
    gate.complete();
    await older;

    expect(h.state.servers, hasLength(2));
    expect(h.state.selectedBaseUrl, 'https://b.example');
    expect(h.applied.last, 'https://b.example');
  });

  test('a delayed older apply cannot outlast a newer choice', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b, _c];
    await h.start();
    expect(h.applied.last, 'https://a.example');

    final slow = h.applyGates['https://b.example'] = Completer<void>();
    final older = h.notifier.selectServer('https://b.example');
    await pumpEventQueue();
    final newer = h.notifier.selectServer('https://c.example');
    await pumpEventQueue();
    slow.complete();
    await Future.wait([older, newer]);

    expect(h.applied.last, 'https://c.example');
    expect(h.state.selectedBaseUrl, 'https://c.example');
    expect(_savedBase(h), 'https://c.example');
    expect(h.maxApplying, 1, reason: 'applies never overlap');
  });

  test('a delayed older write cannot outlast a newer choice', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b, _c];
    await h.start();

    final slow = h.store.writeGates['https://b.example'] = Completer<void>();
    final older = h.notifier.selectServer('https://b.example');
    await pumpEventQueue();
    final newer = h.notifier.selectServer('https://c.example');
    await pumpEventQueue();
    slow.complete();
    await Future.wait([older, newer]);

    expect(_savedBase(h), 'https://c.example');
    expect(h.applied.last, 'https://c.example');
    expect(h.state.selectedBaseUrl, 'https://c.example');
  });

  test('a choice made during a refresh survives the refresh', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();

    final gate = h.fetcher.gates[_sourceA] = Completer<void>();
    final refreshing = h.notifier.refresh();
    await pumpEventQueue();
    await h.notifier.selectServer('https://b.example');
    gate.complete();
    await refreshing;

    expect(h.state.selectedBaseUrl, 'https://b.example');
    expect(h.applied.last, 'https://b.example');
    expect(_savedBase(h), 'https://b.example');
  });

  test('a relisted primary returns after its second healthy check', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b, _c];
    await h.start();
    await h.notifier.selectServer(_b[1]);
    h.fetcher.servers[_sourceA] = [_a, _c];
    await h.notifier.refresh();
    expect(h.state.activeBaseUrl, _a[1]);
    h.fetcher.servers[_sourceA] = [_a, _b, _c];
    h.probes.clear();
    await h.notifier.refresh();
    expect(h.state.activeBaseUrl, _a[1]);
    h.now = h.now.add(const Duration(minutes: 1));
    await h.notifier.refreshHealth();
    expect(h.state.activeBaseUrl, _b[1]);
    expect(h.probes, isNot(contains(_c[1])));
  });

  test(
    'a route change preserves minimum residence and checks the active server',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      h.probes.clear();
      h.replies[_a[1]] = const WalletPirPingSample.available(
        Duration(milliseconds: 800),
      );
      h.route = true;
      h.container.invalidate(walletPirRouteProvider);
      expect(h.container.read(walletPirRouteProvider), isTrue);
      await pumpEventQueue();
      expect(h.state.activeBaseUrl, _a[1]);
      expect(h.probes, [_a[1], _b[1]]);
      h.now = h.now.add(const Duration(minutes: 15));
      await h.notifier.refreshHealth();
      expect(h.state.activeBaseUrl, _b[1]);
    },
  );

  test(
    'an optional hint write cannot prevent immediate incompatible failover',
    () async {
      final h = _Harness();
      h.fetcher.servers[_sourceA] = [_a, _b];
      await h.start();
      final blocked = h.store.writeGates[_a[1]] = Completer<void>();
      h.failures[_a[1]] = const PirHealth(receipt: 1, incompatible: true);
      final result = h.notifier.refreshHealth();
      await pumpEventQueue();
      expect(h.store.writeGates, isEmpty);
      expect(
        h.applied.last,
        _b[1],
        reason: 'the native switch precedes optional persistence',
      );
      blocked.completeError(StateError('storage unavailable'));
      await result;
      expect(h.applied.last, _b[1]);
      expect(h.state.activeBaseUrl, _b[1]);
      expect(h.state.samples[_a[1]]?.status, WalletPirPingStatus.incompatible);
    },
  );

  test('cleanup failure retries only the saved custom base', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();
    final blocked = h.applyGates[_b[1]] = Completer<void>();
    final result = expectLater(
      h.notifier.selectCustomServer(_b[1]),
      throwsStateError,
    );
    await pumpEventQueue();
    blocked.completeError(StateError('cleanup failed'));
    await result;
    expect(h.state.activeBaseUrl, isNull);
    expect(h.state.customServer?.baseUrl, _b[1]);
    h.probes.clear();
    await h.notifier.refreshHealth();
    expect(h.probes, [_b[1]]);
    expect(h.applied.last, _b[1]);
  });

  test('commits keep running after a failed apply', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    await h.start();

    final failing = h.applyGates['https://b.example'] = Completer<void>();
    final failed = expectLater(
      h.notifier.selectServer('https://b.example'),
      throwsStateError,
    );
    await pumpEventQueue();
    failing.completeError(StateError('db busy'));
    await failed;
    // The queue keeps going after a failure.
    await h.notifier.selectServer('https://b.example');
    expect(h.applied.last, 'https://b.example');
    expect(h.state.selectedBaseUrl, 'https://b.example');
  });

  test('another source cache cannot replace the fixed source', () async {
    final h = _Harness();
    h.fetcher.servers[_sourceA] = [_a, _b];
    h.store.data[_cacheKey] = jsonEncode({
      _sourceB: {
        'snapshot': jsonEncode({
          'source': _sourceB,
          'servers': [_c],
        }),
      },
    });
    h.store.data[_legacyKey] = jsonEncode({
      _sourceB: {'customBaseUrl': _c[1]},
    });
    await h.start();
    await h.notifier.selectServer('https://b.example');

    final restarted = h.restart();
    await restarted.start();
    expect(restarted.state.source, _sourceA);
    expect(restarted.state.selectedBaseUrl, 'https://b.example');
    expect(restarted.applied, isNot(contains('https://c.example')));
  });

  if (kZcashNu9Devnet) {
    test('The NU9 fork ignores a public Testnet PIR preference', () async {
      final h = _Harness(source: null, network: 'testnet');
      h.store.data['zcash_wallet_pir_preference_v1_testnet'] = jsonEncode({
        'mode': 'custom',
        'baseUrl': 'https://test.example',
      });
      await h.start();
      expect(h.applied, [kZcashNu9DevnetPirServer]);
      expect(h.state.activeBaseUrl, kZcashNu9DevnetPirServer);
      expect(h.store.reads, isEmpty);
    });
  } else {
    test('with no source there is no server', () async {
      final h = _Harness(source: null);
      await h.start();
      expect(h.state.source, isNull);
      expect(h.applied, [null]);
      expect(walletPirServerStatusText(_en, h.state)!.warning, isTrue);
    });

    test(
      'Testnet restores only its custom endpoint without probing Mainnet',
      () async {
        _Harness testnet() =>
            _Harness(source: null, network: 'testnet', privateQueriesOn: false);
        final h = testnet();
        h.store.data['zcash_wallet_pir_preference_v1_mainnet'] = jsonEncode({
          'mode': 'custom',
          'baseUrl': 'https://main.example',
        });
        await h.start();
        expect(h.applied, [null]);
        await expectLater(
          h.notifier.selectCustomServer('http://test.example'),
          throwsA(isA<WalletPirConfigException>()),
        );
        await h.notifier.selectCustomServer('https://TEST.example/pir/');
        expect(h.applied.last, 'https://test.example/pir');
        expect(h.probes, isEmpty);
        final fresh = testnet();
        fresh.store.data.addAll(h.store.data);
        await fresh.start();
        expect(fresh.applied, ['https://test.example/pir']);
        expect(fresh.state.activeBaseUrl, 'https://test.example/pir');
        await fresh.notifier.selectAutomatic();
        expect(fresh.applied.last, isNull);
        expect(fresh.probes, isEmpty);
        expect(
          fresh.store.data['zcash_wallet_pir_preference_v1_mainnet'],
          contains('main.example'),
        );
      },
    );
  }

  test('the transport URL drops only the pin', () {
    expect(
      walletPirConfigTransportUri(
        'https://h.example/s.json?v=1&checksum=sha256:ab',
      ).toString(),
      'https://h.example/s.json?v=1',
    );
    expect(
      walletPirConfigTransportUri(_sourceA).toString(),
      'https://config.example/a/static.json',
    );
  });
}
