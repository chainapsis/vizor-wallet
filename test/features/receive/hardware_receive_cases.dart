import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show CircularProgressIndicator;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_modal_card.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_device_selection.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';

import '../../support/app_test_fonts.dart';
import '../../support/test_l10n.dart';

class _HardwareAddress extends BonsaiReceiveAddressNotifier {
  _HardwareAddress(super.accountUuid, this.ledger);
  final bool ledger;

  @override
  AsyncValue<String> build() => AsyncError(
    ledger
        ? const HardwareAddressPreparationRequired()
        : const KeystoneBonsaiKeysNeeded(),
    StackTrace.current,
  );

  @override
  Object? get preparationPrompt => const HardwareAddressPreparationRequired();

  void loading() => state = const AsyncLoading();
  void syncing() => state = AsyncError(
    const HardwareAddressSyncPending(),
    StackTrace.current,
  );
}

void registerHardwareReceiveTests(
  Future<void> Function(WidgetTester tester, bool ledger, Override address)
  pumpReceive,
) {
  const mobile = kAppFormFactor == AppFormFactor.mobile;
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets(
    'Ledger keeps progress in the button before, during and after selection',
    (tester) async {
      await loadAppTestFonts();
      late _HardwareAddress address;
      await pumpReceive(
        tester,
        true,
        bonsaiReceiveAddressProvider.overrideWith2(
          (id) => address = _HardwareAddress(id, true),
        ),
      );
      await settle(tester);
      await tester.tap(find.text('Transparent'));
      await settle(tester);
      final card = find.byKey(const ValueKey('receive_hardware_placeholder'));
      final position = tester.getRect(card);
      final container = ProviderScope.containerOf(
        tester.element(card),
        listen: false,
      );
      final request = LedgerDeviceSelectionRequest(
        accountUuid: address.accountUuid,
        useBonsaiPicker: true,
        check: () {},
        prepareDiscovery: () async {},
        verify: (_, _, _) async => true,
      );
      final action = find.byKey(
        const ValueKey('receive_prepare_ledger_address'),
      );
      final buttonRect = tester.getRect(action);
      void expectBusyButton() {
        expect(tester.getRect(card), position);
        expect(tester.getRect(action), buttonRect);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.widget<AppButton>(action).onPressed, isNull);
        final loader = find.byWidgetPredicate(
          (w) => w is AppIcon && w.name == AppIcons.loader,
        );
        expect(find.descendant(of: action, matching: loader), findsOneWidget);
        expect(find.descendant(of: card, matching: loader), findsNothing);
      }

      address.loading();
      await settle(tester);
      expectBusyButton();
      final cancelled = expectLater(
        container.read(ledgerDeviceSelectionProvider.notifier).request(request),
        throwsA(isA<LedgerMobileException>()),
      );
      await settle(tester);
      expectBusyButton();
      expect(find.text(testL10n.receivePrepareLedgerBody), findsOneWidget);
      request.cancel();
      await cancelled;
      await settle(tester);
      expectBusyButton();
      address.syncing();
      await settle(tester);
      expect(find.text(testL10n.receiveSyncingAddress), findsOneWidget);
      expectBusyButton();
    },
  );

  for (final ledger in [false, true]) {
    final device = ledger ? 'Ledger' : 'Keystone';
    testWidgets(
      '$device keeps setup visible through both page transitions',
      (tester) async {
        await loadAppTestFonts();
        await pumpReceive(
          tester,
          ledger,
          bonsaiReceiveAddressProvider.overrideWith2(
            (id) => _HardwareAddress(id, ledger),
          ),
        );
        await settle(tester);
        final pager = find.byKey(
          const ValueKey(
            mobile ? 'mobile_receive_qr_pager' : 'receive_qr_pager',
          ),
        );
        final card = find.byKey(const ValueKey('receive_hardware_placeholder'));
        final copy = find.byKey(
          const ValueKey(
            mobile ? 'mobile_receive_copy' : 'receive_copy_address_button',
          ),
        );
        final help = find.byKey(const ValueKey('receive_key_help'));
        void expectPartialPage() {
          expect(tester.getRect(pager).overlaps(tester.getRect(card)), isTrue);
          expect(
            find.text(testL10n.receiveAddressLoadFailed, skipOffstage: false),
            findsNothing,
          );
          expect(find.text(testL10n.receiveHardwareErrorTitle), findsNothing);
          expect(copy, findsOneWidget);
          expect(help, findsNothing);
        }

        final width = tester.getSize(pager).width;
        final gesture = await tester.startGesture(tester.getCenter(pager));
        await gesture.moveBy(const Offset(-30, 0));
        await tester.pump();
        await gesture.moveBy(Offset(-width * .39 + 30, 0));
        await tester.pump();
        await tester.pump();
        expectPartialPage();
        await gesture.moveBy(Offset(-width * .35, 0));
        await gesture.up();
        await settle(tester);
        expect(copy, findsNothing);
        await tester.tap(help);
        await settle(tester);
        expect(
          find.text(testL10n.receiveHardwareHelpTitle(device)),
          findsOneWidget,
        );
        final steps = ledger
            ? [
                mobile
                    ? testL10n.receiveHardwareBluetooth
                    : defaultTargetPlatform == TargetPlatform.macOS
                    ? testL10n.receiveHardwareConnect
                    : testL10n.receiveHardwareUsb,
                testL10n.receiveHardwarePrepare,
                testL10n.receiveHardwareApprove,
              ]
            : [
                testL10n.receiveHardwareStart,
                testL10n.receiveHardwareScanRequest,
                testL10n.receiveHardwareScanReply,
              ];
        for (final step in steps) {
          expect(find.text(step), findsOneWidget);
        }
        final done = find.byKey(const ValueKey('receive_key_help_done'));
        if (mobile) {
          expect(tester.getSize(done).height, 48);
        } else {
          final modal = tester.getRect(
            find.ancestor(of: done, matching: find.byType(AppModalCard)),
          );
          final button = tester.getRect(done);
          expect(button.size, const Size(360, 36));
          expect(button.left - modal.left, 24);
          expect(modal.bottom - button.bottom, 24);
        }
        await tester.tap(done);
        await settle(tester);
        expect(done, findsNothing);
        expect(help.hitTestable(), findsOneWidget);
        await tester.tap(find.text('Shielded'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expectPartialPage();
        await settle(tester);
        expect(tester.takeException(), isNull);
      },
      variant: ledger && !mobile
          ? const TargetPlatformVariant(<TargetPlatform>{
              TargetPlatform.macOS,
              TargetPlatform.windows,
              TargetPlatform.linux,
            })
          : const DefaultTestVariant(),
    );
  }
}
