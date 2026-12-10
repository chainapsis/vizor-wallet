import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/providers/swap_storefront_allowlist_provider.dart';
import 'package:zcash_wallet/src/services/swap_storefront_allowlist.dart';

final _readyProvider = NotifierProvider<_Ready, bool>(_Ready.new);

class _Ready extends Notifier<bool> {
  @override
  bool build() => false;
  void set(bool value) => state = value;
}

void main() {
  test(
    'uses a saved list immediately while a startup refresh is pending',
    () async {
      final app = _App(cache: _Cache({'USA'}));
      await _flush();
      expect(app.countries, {'USA'});
      expect(app.source.calls, 1);
      app.source.reply.complete({'CAN'});
      await _flush();
      expect(app.countries, {'CAN'});
      expect(app.cache.saved, [
        {'CAN'},
      ]);
    },
  );

  test('a failed launch refresh retains the last saved policy', () async {
    final cache = _Cache({'USA'});
    final app = _App(cache: cache);
    await _flush();
    app.source.reply.completeError(TimeoutException('offline'));
    await _flush();
    expect(app.countries, {'USA'});
    expect(cache.saved, isEmpty);
  });

  test('no saved policy plus a failed refresh allows no countries', () async {
    final app = _App();
    expect(app.countries, isEmpty);
    await _flush();
    app.source.reply.completeError(const FormatException('invalid JSON'));
    await _flush();
    expect(app.countries, isEmpty);
    expect(app.cache.saved, isEmpty);
  });

  test(
    'a valid empty response replaces and persists the previous policy',
    () async {
      final cache = _Cache({'USA'});
      final first = _App(cache: cache);
      await _flush();
      first.source.reply.complete({});
      await _flush();
      expect(first.countries, isEmpty);
      expect(cache.cached, isEmpty);
      first.container.dispose();
      final nextLaunch = _App(cache: cache);
      await _flush();
      nextLaunch.source.reply.completeError(StateError('offline'));
      await _flush();
      expect(nextLaunch.countries, isEmpty);
    },
  );

  test('each launch rechecks even a previously allowed country list', () async {
    final cache = _Cache({'USA'});
    final first = _App(cache: cache);
    await _flush();
    first.source.reply.complete({'CAN'});
    await _flush();
    first.container.dispose();
    final second = _App(cache: cache);
    await _flush();
    expect(second.countries, {'CAN'});
    expect(second.source.calls, 1);
    second.source.reply.complete({'NZL'});
    await _flush();
    expect(second.countries, {'NZL'});
  });

  test(
    'restores the cache while Tor starts, then requests once ready',
    () async {
      final app = _App(cache: _Cache({'USA'}), ready: false);
      await _flush();
      expect(app.countries, {'USA'});
      expect(app.source.calls, 0);
      app.container.read(_readyProvider.notifier).set(true);
      await _flush();
      expect(app.source.calls, 1);
      app.container.read(_readyProvider.notifier).set(false);
      app.container.read(_readyProvider.notifier).set(true);
      await _flush();
      expect(app.source.calls, 1);
      app.source.reply.complete({'NZL'});
      await _flush();
      expect(app.countries, {'NZL'});
    },
  );

  test('a slow cache read cannot overwrite a fresh server response', () async {
    final cache = _Cache(null)..pendingRead = Completer<Set<String>?>();
    final app = _App(cache: cache);
    await _flush();
    expect(app.source.calls, 0);
    app.source.reply.complete({'CAN'});
    cache.pendingRead!.complete({'USA'});
    await _flush();
    expect(app.countries, {'CAN'});
  });

  test('an unreadable cache still permits a fresh lookup', () async {
    final app = _App(cache: _Cache(null)..failRead = true);
    await _flush();
    expect(app.source.calls, 1);
    app.source.reply.complete({'USA'});
    await _flush();
    expect(app.countries, {'USA'});
  });

  test(
    'a cache write failure does not discard the new in-memory policy',
    () async {
      final app = _App(cache: _Cache({'USA'})..failWrite = true);
      await _flush();
      app.source.reply.complete({'CAN'});
      await _flush();
      expect(app.countries, {'CAN'});
    },
  );

  test(
    'disposing before the cache finishes does not start a request',
    () async {
      final cache = _Cache(null)..pendingRead = Completer<Set<String>?>();
      final app = _App(cache: cache);
      await _flush();
      app.container.dispose();
      cache.pendingRead!.complete({'USA'});
      await _flush();
      expect(app.source.calls, 0);
    },
  );

  test('late responses after disposal do not persist a policy', () async {
    final app = _App(cache: _Cache({'USA'}));
    await _flush();
    app.container.dispose();
    app.source.reply.complete({'CAN'});
    await _flush();
    expect(app.cache.saved, isEmpty);
  });
}

class _App {
  _App({_Cache? cache, bool ready = true}) : cache = cache ?? _Cache(null) {
    container = ProviderContainer(
      overrides: [
        swapStorefrontAllowlistCacheProvider.overrideWithValue(this.cache),
        swapStorefrontAllowlistSourceProvider.overrideWithValue(source),
        swapAllowlistNetworkReadyProvider.overrideWith(
          (ref) => ref.watch(_readyProvider),
        ),
      ],
    );
    container.read(_readyProvider.notifier).set(ready);
    container.listen(swapStorefrontAllowlistProvider, (_, _) {});
    addTearDown(container.dispose);
  }
  final _Cache cache;
  final source = _Source();
  late final ProviderContainer container;
  Set<String> get countries => container.read(swapStorefrontAllowlistProvider);
}

class _Source implements SwapStorefrontAllowlistSource {
  final reply = Completer<Set<String>>();
  int calls = 0;
  @override
  Future<Set<String>> fetch() {
    calls++;
    return reply.future;
  }
}

class _Cache implements SwapStorefrontAllowlistCache {
  _Cache(this.cached);
  Set<String>? cached;
  Completer<Set<String>?>? pendingRead;
  bool failRead = false;
  bool failWrite = false;
  final saved = <Set<String>>[];
  @override
  Future<Set<String>?> read() async {
    if (failRead) throw StateError('read failed');
    return pendingRead == null ? cached : await pendingRead!.future;
  }

  @override
  Future<void> write(Set<String> countries) async {
    if (failWrite) throw StateError('write failed');
    cached = Set.of(countries);
    saved.add(Set.of(countries));
  }
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}
