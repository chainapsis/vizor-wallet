import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app_bootstrap.dart';
import '../storage/app_secure_store.dart';

enum NearbyTransferState { connecting, received, sent, failed }

class NearbyTransferEvent {
  const NearbyTransferEvent(
    this.token,
    this.state, {
    this.uri,
    this.transferId,
  });
  final String token;
  final NearbyTransferState state;
  final String? uri;
  final String? transferId;
}

/// SharePlay establishes consent; payment terms travel on a separate local
/// connection. The offer token rejects callbacks from a revoked route/account.
class NearbySharingNative {
  NearbySharingNative() {
    channel.setMethodCallHandler((call) async {
      if (call.method != 'onTransfer' || call.arguments is! Map) return;
      final args = call.arguments as Map;
      final token = args['token'];
      final state = NearbyTransferState.values.asNameMap()[args['state']];
      if (token is! String || state == null) return;
      final uri = args['uri'];
      final transferId = args['transferId'];
      if (state == NearbyTransferState.received &&
          (transferId is! String ||
              transferId.isEmpty ||
              transferId.length > 64 ||
              uri is! String ||
              !uri.startsWith('zcash:') ||
              uri.length <= 6 ||
              utf8.encode(uri).length > 16 * 1024)) {
        return;
      }
      _events.add(
        NearbyTransferEvent(
          token,
          state,
          uri: uri is String ? uri : null,
          transferId: transferId is String ? transferId : null,
        ),
      );
    });
  }

  static const channel = MethodChannel('com.zcash.wallet/nearby_sharing');
  final _events = StreamController<NearbyTransferEvent>.broadcast(sync: true);
  Stream<NearbyTransferEvent> get events => _events.stream;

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

  /// A null URI with a token advertises receiving; a null token revokes it.
  Future<void> setOffer(String? uri, String title, {String? token}) async {
    final revision = ++_revision;
    try {
      await channel.invokeMethod<void>('setOffer', {
        'uri': uri,
        'title': title,
        'token': token,
      });
    } on MissingPluginException {
      // Other runners and widget tests do not install this channel.
    } on PlatformException {
      if (revision != _revision) return;
      try {
        await channel.invokeMethod<void>('setOffer', {'token': null});
      } catch (_) {}
    }
  }

  void dispose() {
    channel.setMethodCallHandler(null);
    unawaited(_events.close());
  }
}

final nearbySharingNativeProvider = Provider((ref) {
  final native = NearbySharingNative();
  ref.onDispose(native.dispose);
  return native;
});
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
  NearbySharingPublisher(this.native) {
    _subscription = native.events.listen((event) {
      if (_owner == null ||
          event.token != _token ||
          !(_canReceive?.call() ?? true)) {
        return;
      }
      if (event.state == NearbyTransferState.received) {
        if (event.transferId == null ||
            _receivedTransfers.length >= 32 ||
            !_receivedTransfers.add(event.transferId!)) {
          return;
        }
      }
      _events.add(event);
    });
  }
  final NearbySharingNative native;
  late final StreamSubscription<NearbyTransferEvent> _subscription;
  final _events = StreamController<NearbyTransferEvent>.broadcast(sync: true);
  Stream<NearbyTransferEvent> get events => _events.stream;
  Object? _owner;
  String? _uri;
  String? _title;
  String? _token;
  int _generation = 0;
  final _receivedTransfers = <String>{};
  bool Function()? _canReceive;

  void publish(
    Object owner,
    String? uri,
    String title, {
    bool Function()? canReceive,
  }) {
    if (identical(_owner, owner) && _uri == uri && _title == title) return;
    _owner = owner;
    _uri = uri;
    _title = title;
    _receivedTransfers.clear();
    _canReceive = canReceive;
    _token = '${++_generation}';
    unawaited(native.setOffer(uri, title, token: _token));
  }

  void release(Object owner) {
    if (!identical(owner, _owner)) return;
    _owner = null;
    _uri = null;
    _title = null;
    _token = null;
    _canReceive = null;
    _receivedTransfers.clear();
    unawaited(native.setOffer(null, ''));
  }

  void dispose() {
    if (_owner != null) release(_owner!);
    unawaited(_subscription.cancel());
    unawaited(_events.close());
  }
}

final nearbySharingPublisherProvider = Provider((ref) {
  final publisher = NearbySharingPublisher(
    ref.watch(nearbySharingNativeProvider),
  );
  ref.onDispose(publisher.dispose);
  return publisher;
});
