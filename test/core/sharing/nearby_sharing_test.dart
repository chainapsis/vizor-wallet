import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/sharing/nearby_sharing.dart';
import 'package:zcash_wallet/src/core/storage/app_secure_store.dart';
import '../../fakes/controlled_privacy_store.dart';

class _Native extends NearbySharingNative {
  final calls = <String?>[];
  @override
  Future<void> setContent(String? uri, String title) async => calls.add(uri);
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
