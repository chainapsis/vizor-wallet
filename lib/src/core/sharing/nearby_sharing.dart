import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app_bootstrap.dart';
import '../storage/app_secure_store.dart';

/// System sharing exports content; proximity does not authenticate its owner.
class NearbySharingNative {
  static const channel = MethodChannel('com.zcash.wallet/nearby_sharing');

  Future<bool> isSupported() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return false;
    try {
      return await channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  int _revision = 0;

  Future<void> setContent(String? uri, String title) async {
    final revision = ++_revision;
    try {
      await channel.invokeMethod<void>('setContent', {
        'uri': uri,
        'title': title,
      });
    } on MissingPluginException {
      // Other runners and widget tests do not install this channel.
    } on PlatformException {
      // A failed export must never fall back to a previous address.
      if (revision != _revision) return;
      try {
        await channel.invokeMethod<void>('setContent', {'uri': null});
      } catch (_) {}
    }
  }
}

final nearbySharingNativeProvider = Provider((_) => NearbySharingNative());
final nearbySharingSupportedProvider = FutureProvider<bool>(
  (ref) => ref.watch(nearbySharingNativeProvider).isSupported(),
);

/// Off by default. Disable immediately; enable only after a successful save.
class NearbySharingEnabledNotifier extends Notifier<bool> {
  NearbySharingEnabledNotifier() : store = AppSecureStore.instance;
  NearbySharingEnabledNotifier.testing(this.store);
  final AppSecureStore store;
  Future<void> _writes = Future.value();
  bool _resetting = false;
  int _revision = 0;

  @override
  bool build() => ref.watch(appBootstrapProvider).nearbySharingEnabled;

  Future<void> set(bool enabled) {
    if (_resetting) return Future.error(StateError('Wallet reset in progress'));
    final revision = ++_revision;
    if (!enabled) state = false;
    final write = _writes.then((_) async {
      await store.writePlain(
        kNearbySharingEnabledKey,
        enabled ? 'true' : 'false',
      );
      if (ref.mounted && !_resetting && revision == _revision) state = enabled;
    });
    _writes = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }

  Future<void> clearForWalletReset(Future<void> Function() clear) async {
    _resetting = true;
    ++_revision;
    state = false;
    try {
      await _writes;
      await clear();
    } finally {
      _resetting = false;
    }
  }
}

final nearbySharingEnabledProvider =
    NotifierProvider<NearbySharingEnabledNotifier, bool>(
      NearbySharingEnabledNotifier.new,
    );

/// One owner across cached tab pages. A departing page cannot clear a new one.
class NearbySharingPublisher {
  NearbySharingPublisher(this.native);
  final NearbySharingNative native;
  Object? _owner;
  String? _uri;
  String? _title;

  void publish(Object owner, String uri, String title) {
    if (identical(_owner, owner) && _uri == uri && _title == title) return;
    _owner = owner;
    _uri = uri;
    _title = title;
    native.setContent(uri, title);
  }

  void release(Object owner) {
    if (!identical(owner, _owner)) return;
    _owner = null;
    _uri = null;
    _title = null;
    native.setContent(null, '');
  }
}

final nearbySharingPublisherProvider = Provider((ref) {
  final publisher = NearbySharingPublisher(
    ref.watch(nearbySharingNativeProvider),
  );
  return publisher;
});
