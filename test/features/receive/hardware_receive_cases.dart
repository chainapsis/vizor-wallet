import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/widgets/app_modal_card.dart';

import '../../support/app_test_fonts.dart';
import '../../support/test_l10n.dart';

void registerHardwareReceiveTests(
  Future<void> Function(WidgetTester tester, bool ledger) pumpReceive,
) {
  const mobile = kAppFormFactor == AppFormFactor.mobile;
  for (final ledger in [false, true]) {
    final device = ledger ? 'Ledger' : 'Keystone';
    testWidgets(
      '$device keeps setup visible through both page transitions',
      (tester) async {
        await loadAppTestFonts();
        await pumpReceive(tester, ledger);
        Future<void> settle() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(milliseconds: 300));
        }

        await settle();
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
        await settle();
        expect(copy, findsNothing);
        await tester.tap(help);
        await settle();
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
        await settle();
        expect(done, findsNothing);
        expect(help.hitTestable(), findsOneWidget);
        await tester.tap(find.text('Shielded'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expectPartialPage();
        await settle();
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
