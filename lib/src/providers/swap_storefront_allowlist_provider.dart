import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../main.dart' show log;
import '../services/swap_storefront_allowlist.dart';
import 'network_privacy_provider.dart';

final swapStorefrontAllowlistSourceProvider =
    Provider<SwapStorefrontAllowlistSource>((ref) {
      final source = HttpSwapStorefrontAllowlistSource();
      ref.onDispose(source.close);
      return source;
    });

final swapStorefrontAllowlistCacheProvider =
    Provider<SwapStorefrontAllowlistCache>(
      (ref) => const PreferencesSwapStorefrontAllowlistCache(),
    );

final swapAllowlistNetworkReadyProvider = Provider<bool>((ref) {
  final status = ref.watch(
    networkPrivacyProvider.select((value) => value.status),
  );
  return status == NetworkPrivacyConnectionStatus.off ||
      status == NetworkPrivacyConnectionStatus.connected;
});

final swapStorefrontAllowlistProvider =
    NotifierProvider<SwapStorefrontAllowlistNotifier, Set<String>>(
      SwapStorefrontAllowlistNotifier.new,
    );

/// Loads the last valid policy before a launch-time refresh. A failed refresh
/// retains it without an expiry or an app-version-specific permanent override.
class SwapStorefrontAllowlistNotifier extends Notifier<Set<String>> {
  int _generation = 0;

  @override
  Set<String> build() {
    final generation = ++_generation;
    final cache = ref.watch(swapStorefrontAllowlistCacheProvider);
    final source = ref.watch(swapStorefrontAllowlistSourceProvider);
    var cacheLoaded = false;
    var fetchStarted = false;
    bool current() => ref.mounted && generation == _generation;
    ref.onDispose(() => _generation++);

    Future<void> refresh() async {
      try {
        final countries = await source.fetch();
        if (!current()) return;
        state = Set.unmodifiable(countries);
        try {
          await cache.write(countries);
        } catch (error) {
          log('swapStorefront: cache write failed: $error');
        }
      } catch (error) {
        // This includes HTTP, parsing and transport failures. Never erase the
        // saved policy or substitute a compiled country list on these paths.
        log(
          'swapStorefront: refresh failed; retaining previous policy: $error',
        );
      }
    }

    void fetchWhenReady() {
      if (!current() || !cacheLoaded || fetchStarted) return;
      final ready = ref.read(swapAllowlistNetworkReadyProvider);
      // Reading a dirty provider may synchronously notify the listener below,
      // which can claim the launch's fetch before this outer call resumes.
      if (!current() || fetchStarted || !ready) {
        return;
      }
      fetchStarted = true;
      unawaited(refresh());
    }

    ref.listen(swapAllowlistNetworkReadyProvider, (_, ready) {
      if (ready) fetchWhenReady();
    });
    Future<void> initialize() async {
      try {
        final cached = await cache.read();
        if (!current()) return;
        if (cached != null) state = Set.unmodifiable(cached);
      } catch (error) {
        log('swapStorefront: cache read failed: $error');
      }
      if (!current()) return;
      cacheLoaded = true;
      fetchWhenReady();
    }

    scheduleMicrotask(() {
      if (current()) unawaited(initialize());
    });
    return const {};
  }
}
