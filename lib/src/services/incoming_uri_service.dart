import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'native_intake_service.dart';

const kIncomingUriChannelName = 'com.zcash.wallet/payment_uri';

final incomingUriServiceProvider = Provider<IncomingUriService>((ref) {
  final service = IncomingUriService();
  ref.onDispose(service.dispose);
  return service;
});

/// The one native-to-Dart intake for every link this app is opened by.
///
/// All five runners deliver ZIP-321 payments and Vizor voting URIs.
/// Android and iOS additionally deliver HTTPS links on the configured origin.
/// The shared classifier keeps each product in its own lane.
class IncomingUriService extends NativeIntakeService<String> {
  IncomingUriService({MethodChannel? channel})
    : super(
        channel ?? const MethodChannel(kIncomingUriChannelName),
        takePendingMethod: 'takePendingUris',
        pushMethod: 'onUris',
      );

  Stream<String> get uriStream => stream;

  @override
  bool get isSupportedPlatform {
    if (kIsWeb) return false;
    return switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
  }

  @override
  Iterable<String> parse(Object? arguments) => switch (arguments) {
    final String uri => [uri],
    final Iterable<Object?> items => items.whereType<String>(),
    _ => const [],
  };
}
