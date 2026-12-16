@Tags(['desktop'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_public_key_request.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';

import '../../support/app_test_fonts.dart';
import '../../support/keystone_qr_fixtures.dart';
import '../../support/test_l10n.dart';

void main() {
  setUpAll(loadAppTestFonts);
  for (final size in [const Size(1080, 720), const Size(440, 570)]) {
    testWidgets('Keystone key request shows both scan steps at $size', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var scans = 0;
      var cancels = 0;
      Future<void> show({bool busy = false}) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: AppTheme(
              data: AppThemeData.dark,
              child: KeystonePublicKeyRequest(
                account: const AccountInfo(
                  uuid: 'a',
                  name: 'Keystone Vault',
                  order: 0,
                  isHardware: true,
                ),
                urParts: [keystoneQrDensityFixtures.first.part],
                working: busy,
                error: null,
                onCancel: () => cancels++,
                onScan: () => scans++,
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await show();
      final help = find.byKey(const ValueKey('keystone_scan_help_toggle'));
      expect(help, findsOneWidget);
      final qr = find.byType(KeystonePcztQrStage);
      final scan = find.byKey(const ValueKey('keystone_bonsai_keys_scan'));
      final step = find.text(testL10n.commonScanWithKeystone);
      expect(find.text(testL10n.keystoneBonsaiScanWithVizor), findsOneWidget);
      expect(find.text('Keystone Vault'), findsOneWidget);
      expect(tester.widget<KeystonePcztQrStage>(qr).wholePixelModules, isTrue);
      if (size.width > 650) {
        expect(tester.getRect(qr).right, lessThan(tester.getRect(step).left));
        expect(
          tester.getCenter(scan).dy,
          tester.getCenter(find.text(testL10n.commonCancel)).dy,
        );
      } else {
        expect(tester.getRect(qr).bottom, lessThan(tester.getRect(step).top));
      }
      await tester.ensureVisible(scan);
      await tester.pump();
      await tester.tap(scan);
      expect(scans, 1);
      await show(busy: true);
      expect(help, findsNothing);
      await tester.tap(scan);
      expect(scans, 1);
      await tester.tap(find.text(testL10n.commonCancel));
      expect(cancels, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
