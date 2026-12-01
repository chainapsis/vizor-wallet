@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/home/widgets/mobile/shield/mobile_shield_scene.dart';
import 'package:zcash_wallet/src/features/home/widgets/mobile/shield/keystone_shield_morph.dart';

import '../../support/app_test_fonts.dart';
import '../../support/keystone_qr_capture.dart';
import '../../support/voting_display_profiles.dart';
import '../../support/voting_qr_frames.dart';

void main() {
  setUpAll(loadAppTestFonts);
  for (final profile in mobileVotingProfiles) {
    testWidgets('settled shield QR decodes on ${profile.name}', (tester) async {
      await profile.apply(tester);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) => AppTheme(
            data: AppThemeData.dark,
            child: RepaintBoundary(key: boundary, child: child!),
          ),
          home: MobileShieldScene(
            phase: MobileShieldPhase.hardware,
            amount: '14.12',
            title: 'Approve with Keystone',
            footer: const SizedBox(height: 100),
            keystoneFocus: KeystoneShieldFocus(
              stage: KeystoneShieldFocusStage.qr,
              urParts: votingQrFrames,
              scannerBuilder: (_, _) => const SizedBox.shrink(),
            ),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pump(const Duration(seconds: 2));
      final qr = find.byKey(const ValueKey('mobile_shield_keystone_qr'));
      final morph = tester.widget<KeystoneShieldAnchor>(qr).morph;
      expect(morph.qrReady, isTrue);
      final frames = [
        for (var i = 0; i < votingQrFrames.length; i++)
          votingQrFrames[(morph.qrIndex + i) % votingQrFrames.length],
      ];
      await checkKeystoneQrFrames(
        tester,
        boundary,
        profile.ratio,
        qr: qr,
        frames: frames,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
