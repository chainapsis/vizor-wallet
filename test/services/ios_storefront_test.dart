import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/services/ios_storefront.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channelName = 'com.zcash.wallet/storefront';
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test(
    'forwards country changes and clears unknown, invalid and error events',
    () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(const MethodChannel(channelName), (
        call,
      ) async {
        calls.add(call.method);
        return null;
      });
      final values = <String?>[];
      final subscription = IosStorefront.changes.listen(values.add);
      await Future<void>.delayed(Duration.zero);
      for (final value in <Object?>[
        'USA',
        'KOR',
        null,
        {'country': 'USA'},
      ]) {
        await messenger.handlePlatformMessage(
          channelName,
          codec.encodeSuccessEnvelope(value),
          (_) {},
        );
      }
      await messenger.handlePlatformMessage(
        channelName,
        codec.encodeErrorEnvelope(code: 'unavailable'),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        channelName,
        codec.encodeSuccessEnvelope('NZL'),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(values, ['USA', 'KOR', null, null, null, 'NZL']);
      await subscription.cancel();
      expect(calls, ['listen', 'cancel']);
      messenger.setMockMethodCallHandler(
        const MethodChannel(channelName),
        null,
      );
    },
  );
}
