// Exercises the real startup/readiness providers and routed HTTP client.
// Native adapters, the policy cache and the Tor transport are controlled test
// doubles. Direct HTTP attempts fail and are counted. No live network is used.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zcash_wallet/src/core/network/network_http_client.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';
import 'package:zcash_wallet/src/providers/swap_storefront_allowlist_provider.dart';
import 'package:zcash_wallet/src/services/swap_storefront_allowlist.dart';

NetworkHttpResponse policy(String body) => NetworkHttpResponse(
  statusCode: 200,
  bodyBytes: Uint8List.fromList(utf8.encode(body)),
);
NetworkHttpResponse countries() => policy('{"allowedStorefronts":["CAN"]}');

Future<void> flush() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'real startup provider waits for Tor; cached policy stays visible; HTTP uses only Tor',
    () async {
      final app = await _Probe.boot(cached: {'USA'}, responses: [countries()]);
      await flush();
      expect(
        app.container.read(networkPrivacyProvider).status,
        NetworkPrivacyConnectionStatus.connecting,
      );
      expect(app.value, {'USA'});
      expect(app.bridge.urls, isEmpty);
      expect(app.direct.opens, 0);
      app.runtime.finish(NetworkPrivacyConnectionStatus.connected);
      await flush();
      expect(app.value, {'CAN'});
      expect(app.cache.data, {'CAN'});
      expect(app.bridge.urls.single.toString(), kSwapStorefrontAllowlistUrl);
      expect(app.bridge.limits, [16 * 1024]);
      expect(app.direct.opens, 0);
    },
  );

  for (final cached in <Set<String>?>[
    null,
    {'USA'},
  ]) {
    test(
      'Tor bootstrap failure preserves ${cached == null ? 'deny-all' : 'cache'}; actual retry triggers the deferred fetch',
      () async {
        final app = await _Probe.boot(cached: cached, responses: [countries()]);
        await flush();
        app.runtime.finish(NetworkPrivacyConnectionStatus.failed);
        await flush();
        expect(
          app.container.read(networkPrivacyProvider).status,
          NetworkPrivacyConnectionStatus.failed,
        );
        expect(app.value, cached ?? <String>{});
        expect(app.bridge.urls, isEmpty);
        expect(app.direct.opens, 0);
        await app.container.read(networkPrivacyProvider.notifier).retry();
        await flush();
        expect(
          app.container.read(networkPrivacyProvider).status,
          NetworkPrivacyConnectionStatus.connected,
        );
        expect(app.value, {'CAN'});
        expect(app.bridge.urls, hasLength(1));
        expect(app.direct.opens, 0);
      },
    );
  }

  test(
    'Tor completes before the cache read; cache cannot strand or overwrite the fetch',
    () async {
      final read = Completer<Set<String>?>();
      final app = await _Probe.boot(responses: [countries()], read: read);
      app.runtime.finish(NetworkPrivacyConnectionStatus.connected);
      await flush();
      expect(app.bridge.urls, isEmpty);
      read.complete({'USA'});
      await flush();
      expect(app.value, {'CAN'});
      expect(app.bridge.urls, hasLength(1));
      expect(app.direct.opens, 0);
    },
  );

  test(
    'Tor is ready before allowlist providers are created; startup fetch is not lost',
    () async {
      final app = await _Probe.boot(
        responses: [countries()],
        readyBeforeProviders: true,
      );
      await flush();
      expect(
        app.container.read(networkPrivacyProvider).status,
        NetworkPrivacyConnectionStatus.connected,
      );
      expect(app.value, {'CAN'});
      expect(app.bridge.urls, hasLength(1));
      expect(app.direct.opens, 0);
    },
  );

  test(
    'Tor HTTP timeout retries through Tor and can refresh the cache',
    () async {
      final app = await _Probe.boot(
        cached: {'USA'},
        responses: [TimeoutException('exit circuit timeout'), countries()],
      );
      app.runtime.finish(NetworkPrivacyConnectionStatus.connected);
      await flush();
      expect(app.bridge.urls, hasLength(2));
      expect(app.bridge.timeouts, everyElement(isNotNull));
      expect(app.value, {'CAN'});
      expect(app.direct.opens, 0);
    },
  );

  for (final cached in <Set<String>?>[
    null,
    {'USA'},
  ]) {
    test(
      'both Tor attempts fail: retains ${cached == null ? 'deny-all' : 'cache'} without direct fallback',
      () async {
        final app = await _Probe.boot(
          cached: cached,
          responses: [
            TimeoutException('first exit'),
            TimeoutException('second exit'),
          ],
        );
        app.runtime.finish(NetworkPrivacyConnectionStatus.connected);
        await flush();
        expect(app.bridge.urls, hasLength(2));
        expect(app.value, cached ?? <String>{});
        expect(app.cache.writes, 0);
        expect(app.direct.opens, 0);
      },
    );
  }

  test('Tor socket failure does not fall back or erase the cache', () async {
    final app = await _Probe.boot(
      cached: {'USA'},
      responses: [const SocketException('Tor could not open a stream')],
    );
    app.runtime.finish(NetworkPrivacyConnectionStatus.connected);
    await flush();
    expect(app.bridge.urls, hasLength(1));
    expect(app.value, {'USA'});
    expect(app.cache.writes, 0);
    expect(app.direct.opens, 0);
  });

  test('invalid JSON received over Tor is not persisted', () async {
    final app = await _Probe.boot(
      cached: {'USA'},
      responses: [policy('{"allowedStorefronts":true}')],
    );
    app.runtime.finish(NetworkPrivacyConnectionStatus.connected);
    await flush();
    expect(app.value, {'USA'});
    expect(app.cache.writes, 0);
    expect(app.direct.opens, 0);
  });
}

class _Probe {
  _Probe(
    this.runtime,
    this.cache,
    this.bridge,
    this.direct,
    this.source,
    this.container,
  );
  final _Runtime runtime;
  final _Cache cache;
  final _Bridge bridge;
  final _NoDirect direct;
  final HttpSwapStorefrontAllowlistSource source;
  final ProviderContainer container;
  Set<String> get value => container.read(swapStorefrontAllowlistProvider);

  static Future<_Probe> boot({
    Set<String>? cached,
    required List<Object> responses,
    Completer<Set<String>?>? read,
    bool readyBeforeProviders = false,
  }) async {
    final runtime = _Runtime();
    final store = _EnabledStore();
    final native = _NativeUpdates();
    final gate = _DirectGate();
    await initializeNetworkPrivacyRuntime(
      store: store,
      runtime: runtime,
      nativeUpdates: native,
      directRequests: gate,
    );
    if (readyBeforeProviders) {
      runtime.finish(NetworkPrivacyConnectionStatus.connected);
      await flush();
    }
    final direct = _NoDirect();
    final bridge = _Bridge(responses);
    final client = NetworkHttpClient(
      directClient: direct,
      torDesired: runtime.isTorEnabled,
      torBootstrapping: () => !runtime.ready,
      torBridge: bridge,
    );
    final source = HttpSwapStorefrontAllowlistSource(client: client);
    final cache = _Cache(cached, read);
    final container = ProviderContainer(
      overrides: [
        networkPrivacyPreferenceStoreProvider.overrideWithValue(store),
        networkPrivacyRuntimeProvider.overrideWithValue(runtime),
        networkPrivacyNativeUpdateCoordinatorProvider.overrideWithValue(native),
        networkPrivacyDirectRequestGateProvider.overrideWithValue(gate),
        networkPrivacyTransportRestartProvider.overrideWithValue(
          (update) => update(),
        ),
        swapStorefrontAllowlistSourceProvider.overrideWithValue(source),
        swapStorefrontAllowlistCacheProvider.overrideWithValue(cache),
      ],
    );
    container.listen(swapStorefrontAllowlistProvider, (_, _) {});
    addTearDown(() async {
      container.dispose();
      source.close();
      runtime.finish(NetworkPrivacyConnectionStatus.failed);
      if (read != null && !read.isCompleted) read.complete(null);
      await flush();
      disposeTorDormancyLifecycle();
    });
    return _Probe(runtime, cache, bridge, direct, source, container);
  }
}

class _Runtime implements NetworkPrivacyRuntime {
  bool enabled = false;
  bool ready = false;
  int calls = 0;
  final bootstrap = Completer<NetworkPrivacyConnectionStatus>();
  void finish(NetworkPrivacyConnectionStatus status) {
    if (bootstrap.isCompleted) return;
    ready = status == NetworkPrivacyConnectionStatus.connected;
    bootstrap.complete(status);
  }

  @override
  void beginEnable() {
    enabled = true;
    ready = false;
  }

  @override
  void failEnable() {
    ready = false;
  }

  @override
  bool isTorEnabled() => enabled;
  @override
  Future<void> quiesceDirectRequests() async {}
  @override
  Future<NetworkPrivacyConnectionStatus> configure({
    required bool enabled,
  }) async {
    this.enabled = enabled;
    if (!enabled) return NetworkPrivacyConnectionStatus.off;
    if (calls++ == 0) return bootstrap.future;
    ready = true;
    return NetworkPrivacyConnectionStatus.connected;
  }
}

class _EnabledStore implements NetworkPrivacyPreferenceStore {
  @override
  Future<bool> readTorEnabled() async => true;
  @override
  Future<void> writeTorEnabled(bool enabled) async {}
}

class _NativeUpdates implements NetworkPrivacyNativeUpdateCoordinator {
  @override
  Future<void> prepareForTorDisable() async {}
  @override
  Future<void> setTorEnabled(bool enabled) async {}
  @override
  Future<void> pauseForFailClosedStartup() async {}
  @override
  Future<void> resumeTorUpdates() async {}
}

class _DirectGate implements NetworkPrivacyDirectRequestGate {
  @override
  void allow() {}
  @override
  Future<void> quiesce() async {}
}

class _Cache implements SwapStorefrontAllowlistCache {
  _Cache(this.data, this.pending);
  Set<String>? data;
  final Completer<Set<String>?>? pending;
  int writes = 0;
  @override
  Future<Set<String>?> read() async =>
      pending == null ? data : await pending!.future;
  @override
  Future<void> write(Set<String> countries) async {
    data = countries;
    writes++;
  }
}

class _NoDirect implements HttpClient {
  int opens = 0;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    opens++;
    throw StateError('A Tor-only request attempted direct HTTP');
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Bridge implements TorHttpBridge {
  _Bridge(this.responses);
  final List<Object> responses;
  final urls = <Uri>[];
  final limits = <int?>[];
  final timeouts = <Duration?>[];
  @override
  Future<NetworkHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration? timeout,
    Future<void>? cancelSignal,
    int? maxBodyBytes,
  }) async {
    urls.add(uri);
    limits.add(maxBodyBytes);
    timeouts.add(timeout);
    final next = responses.removeAt(0);
    if (next is NetworkHttpResponse) return next;
    throw next;
  }

  @override
  Future<NetworkHttpResponse> post(
    Uri uri, {
    required Map<String, String> headers,
    required List<int> bodyBytes,
    required Duration? timeout,
    Future<void>? cancelSignal,
    int? maxBodyBytes,
  }) async => throw StateError('Unexpected POST');
  @override
  Future<NetworkHttpResponse> download(
    Uri uri, {
    required Map<String, String> headers,
    required String destinationPath,
  }) async => throw StateError('Unexpected download');
}
