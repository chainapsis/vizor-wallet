import 'dart:async';

import 'package:flutter/services.dart';

/// Session-only StoreKit storefront snapshots, including changes and a fresh
/// read whenever iOS becomes active. Unknown or invalid values stay unknown.
abstract final class IosStorefront {
  static const _channel = EventChannel('com.zcash.wallet/storefront');

  static Stream<String?> get changes => _channel
      .receiveBroadcastStream()
      .map<String?>((value) => value is String ? value : null)
      .transform(
        StreamTransformer<String?, String?>.fromHandlers(
          handleError: (error, stack, sink) => sink.add(null),
        ),
      );
}
