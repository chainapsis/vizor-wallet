import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/sharing/nearby_sharing.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import '../../fakes/controlled_privacy_store.dart';

class _Native extends NearbySharingNative {
  final calls = <String?>[];
  final tokens = <String?>[];
  @override
  Future<void> setOffer(String? uri, String title, {String? token}) async {
    calls.add(uri);
    tokens.add(token);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ControlledPrivacyStore store;
  late ProviderContainer container;
  setUp(() {
    store = ControlledPrivacyStore();
    container = ProviderContainer(
      overrides: [
        appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
        nearbySharingEnabledProvider.overrideWith(
          () => NearbySharingEnabledNotifier.testing(store),
        ),
      ],
    );
  });
  tearDown(() => container.dispose());

  Future<void> pushTransfer(
    String? token, {
    String? uri,
    String state = 'received',
    String transferId = 'transfer-1',
  }) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          NearbySharingNative.channel.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('onTransfer', {
              'token': token,
              'transferId': transferId,
              'state': state,
              'uri': uri,
            }),
          ),
          (_) {},
        );
  }

  test(
    'only the current offer receives one request; old, malformed and duplicate callbacks drop',
    () async {
      final native = _Native();
      final publisher = NearbySharingPublisher(native);
      addTearDown(native.dispose);
      addTearDown(publisher.dispose);
      final received = <NearbyTransferEvent>[];
      final subscription = publisher.events.listen(received.add);
      addTearDown(subscription.cancel);
      final owner = Object();
      publisher.publish(owner, 'zcash:u1old', 'Share');
      final oldToken = native.tokens.last;
      publisher.publish(owner, null, 'Receive');
      final token = native.tokens.last;
      expect(token, isNotNull);
      expect(token, isNot(oldToken));
      await pushTransfer(oldToken, uri: 'zcash:u1old');
      await pushTransfer(token, uri: 'https://link.vizor.cash/gift#secret');
      expect(received, isEmpty);
      await pushTransfer(
        token,
        uri: 'zcash:u1new?amount=0.00000001&memo=SGVsbG8',
      );
      await pushTransfer(token, uri: 'zcash:u1duplicate');
      expect(received.single.uri, 'zcash:u1new?amount=0.00000001&memo=SGVsbG8');
      await pushTransfer(token, uri: 'zcash:u1retry', transferId: 'transfer-2');
      expect(received.last.uri, 'zcash:u1retry');
      expect(received, hasLength(2));
      publisher.release(owner);
      expect(native.tokens.last, isNull);
      await pushTransfer(token, state: 'failed');
      expect(received, hasLength(2));
    },
  );

  test(
    'receipt rechecks eligibility before the next frame can revoke the offer',
    () async {
      final native = _Native();
      final publisher = NearbySharingPublisher(native);
      addTearDown(native.dispose);
      addTearDown(publisher.dispose);
      var eligible = true;
      final events = <NearbyTransferEvent>[];
      final subscription = publisher.events.listen(events.add);
      addTearDown(subscription.cancel);
      publisher.publish(Object(), null, 'Receive', canReceive: () => eligible);
      final token = native.tokens.last;
      eligible = false;
      await pushTransfer(token, uri: 'zcash:u1recipient');
      expect(events, isEmpty);
    },
  );

  test('starts disabled and enables only after a successful save', () async {
    final notifier = container.read(nearbySharingEnabledProvider.notifier);
    expect(container.read(nearbySharingEnabledProvider), isFalse);
    store.blocked = Completer<void>();
    final save = notifier.set(true);
    expect(container.read(nearbySharingEnabledProvider), isFalse);
    store.blocked!.complete();
    await save;
    expect(container.read(nearbySharingEnabledProvider), isTrue);
    expect(store.values[kNearbySharingEnabledKey], 'true');
  });

  test('failed disabling remains disabled for this session', () async {
    final notifier = container.read(nearbySharingEnabledProvider.notifier);
    await notifier.set(true);
    store.failWrites = true;
    await expectLater(notifier.set(false), throwsStateError);
    expect(container.read(nearbySharingEnabledProvider), isFalse);
  });

  test('queued enabling cannot undo a later disable', () async {
    final notifier = container.read(nearbySharingEnabledProvider.notifier);
    store.blocked = Completer<void>();
    final enable = notifier.set(true);
    final disable = notifier.set(false);
    store.blocked!.complete();
    await Future.wait([enable, disable]);
    expect(container.read(nearbySharingEnabledProvider), isFalse);
    expect(store.values[kNearbySharingEnabledKey], 'false');
  });

  test(
    'reset drains settings writes and cannot resurrect the deleted choice',
    () async {
      final notifier = container.read(nearbySharingEnabledProvider.notifier);
      store.blocked = Completer<void>();
      final save = notifier.set(true);
      var wiped = false;
      final reset = notifier.clearForWalletReset(() async {
        wiped = true;
        store.values.clear();
      });
      await expectLater(notifier.set(true), throwsStateError);
      await Future<void>.delayed(Duration.zero);
      expect(wiped, isFalse);
      store.blocked!.complete();
      await Future.wait([save, reset]);
      expect(wiped, isTrue);
      expect(store.values, isEmpty);
      expect(container.read(nearbySharingEnabledProvider), isFalse);
    },
  );

  test('a departing cached page cannot revoke a newer page', () {
    final native = _Native();
    final publisher = NearbySharingPublisher(native);
    addTearDown(native.dispose);
    addTearDown(publisher.dispose);
    final previous = Object();
    final current = Object();
    publisher.publish(previous, 'zcash:u1old', '');
    publisher.publish(current, 'zcash:u1current', '');
    publisher.release(previous);
    expect(native.calls, ['zcash:u1old', 'zcash:u1current']);
    publisher.release(current);
    expect(native.calls.last, isNull);
  });
}
