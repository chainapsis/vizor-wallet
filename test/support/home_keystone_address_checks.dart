import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_bonsai_keys_dialog.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';

import 'test_l10n.dart';

class _Address extends BonsaiReceiveAddressNotifier {
  _Address(super.accountUuid);

  @override
  AsyncValue<String> build() => const AsyncLoading();

  void publish(AsyncValue<String> next) => state = next;
}

void registerHomeKeystoneAddressChecks(
  Widget Function(
    HardwareSignerKind? signer,
    bool active,
    bool funded,
    List<Override> overrides,
  )
  home,
) {
  const missing = AsyncError<String>(
    KeystoneBonsaiKeysNeeded(),
    StackTrace.empty,
  );
  final setup = find.byKey(const ValueKey('home_keystone_address_setup'));

  for (final (signer, active, funded) in [
    (null, true, false),
    (HardwareSignerKind.ledger, true, false),
    (HardwareSignerKind.keystone, false, false),
    (HardwareSignerKind.keystone, true, true),
  ]) {
    testWidgets(
      'Keystone setup skips address lookup for $signer, active=$active, funded=$funded',
      (tester) async {
        var loads = 0;
        await tester.pumpWidget(
          home(signer, active, funded, [
            bonsaiHardwareEnabledProvider.overrideWithValue(true),
            bonsaiReceiveAddressProvider.overrideWith2((uuid) {
              loads++;
              return _Address(uuid);
            }),
          ]),
        );
        await tester.pumpAndSettle();
        expect(loads, 0);
        expect(setup, findsNothing);
      },
    );
  }

  testWidgets('Keystone setup opens the QR from Home and can be cancelled', (
    tester,
  ) async {
    const mobile = kAppFormFactor == AppFormFactor.mobile;
    await tester.binding.setSurfaceSize(
      mobile ? const Size(393, 852) : const Size(1080, 720),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    late _Address address;
    await tester.pumpWidget(
      home(HardwareSignerKind.keystone, true, false, [
        bonsaiHardwareEnabledProvider.overrideWithValue(true),
        bonsaiReceiveAddressProvider.overrideWith2(
          (uuid) => address = _Address(uuid),
        ),
        keystoneBonsaiKeyRequestProvider.overrideWithValue(
          (_, _) async => ['ur:zcash-pczt/test'],
        ),
      ]),
    );
    await tester.pumpAndSettle();
    address.publish(missing);
    await tester.pumpAndSettle();
    await tester.tap(setup);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final request = tester
        .widget<KeystoneBonsaiKeysDialog>(find.byType(KeystoneBonsaiKeysDialog))
        .args;
    expect(request.accountUuid, 'account-1');
    expect(request.first, ['ur:zcash-pczt/test']);
    await tester.tap(
      mobile
          ? find.byKey(const ValueKey('keystone_bonsai_keys_cancel'))
          : find.text(testL10n.commonCancel),
    );
    await tester.pumpAndSettle();
    expect(find.byType(KeystoneBonsaiKeysDialog), findsNothing);
    expect(tester.widget<AppButton>(setup).onPressed, isNotNull);
    expect(find.text(testL10n.homeKeystoneAddressReady), findsNothing);
  });

  testWidgets(
    'Keystone setup only for missing keys, retries and verifies the address on Home',
    (tester) async {
      late _Address address;
      var request = Completer<List<String>?>();
      final requests = <String>[];
      await tester.pumpWidget(
        home(HardwareSignerKind.keystone, true, false, [
          bonsaiHardwareEnabledProvider.overrideWithValue(true),
          bonsaiReceiveAddressProvider.overrideWith2(
            (uuid) => address = _Address(uuid),
          ),
          keystoneBonsaiKeyRequestProvider.overrideWithValue((container, uuid) {
            requests.add(uuid);
            return request.future;
          }),
        ]),
      );
      await tester.pumpAndSettle();
      final first = find.text(testL10n.homeReceiveFirstZec);
      expect(first, findsOneWidget);
      expect(setup, findsNothing);
      address.publish(AsyncError(StateError('offline'), StackTrace.empty));
      await tester.pump();
      expect(setup, findsNothing);
      address.publish(missing);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(setup).dy,
        greaterThan(tester.getBottomLeft(first).dy),
      );
      await tester.tap(setup);
      await tester.tap(setup);
      await tester.pump();
      expect(requests, ['account-1']);
      expect(tester.widget<AppButton>(setup).onPressed, isNull);
      // Home stays mounted while another route covers the request.
      final context = tester.element(setup);
      final navigator = Navigator.of(context);
      final dialog = showDialog<void>(
        context: context,
        useRootNavigator: false,
        builder: (_) => const Dialog(child: Text('Other route')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      request.complete(['request']);
      await tester.pumpAndSettle();
      expect(find.byType(KeystoneBonsaiKeysDialog), findsNothing);
      expect(find.text('Other route').hitTestable(), findsOneWidget);
      navigator.pop();
      await dialog;
      await tester.pumpAndSettle();
      expect(tester.widget<AppButton>(setup).onPressed, isNotNull);

      request = Completer<List<String>?>();
      await tester.tap(setup);
      request.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.text(testL10n.keystoneBonsaiKeysFailed), findsOneWidget);
      expect(tester.widget<AppButton>(setup).onPressed, isNotNull);

      request = Completer<List<String>?>();
      await tester.tap(setup);
      request.complete(null);
      await tester.pump();
      expect(tester.widget<AppButton>(setup).onPressed, isNull);
      expect(find.text(testL10n.homeKeystoneAddressReady), findsNothing);
      address.publish(const AsyncData('ready'));
      await tester.pumpAndSettle();
      expect(find.text(testL10n.homeKeystoneAddressReady), findsOneWidget);
      expect(first, findsOneWidget);
      expect(setup, findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    },
  );
}
