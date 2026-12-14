@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_app.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_scenarios.dart';
import 'package:zcash_wallet/src/features/home/screens/mobile/mobile_home_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_views.dart';

void main() {
  for (final (id, type) in [
    ('pq-vault', PostQuantumVaultView),
    ('mobile-home-quantum-safe', MobileHomeScreen),
  ]) {
    testWidgets('$id preserves the capture viewport and native safe insets', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1290, 2796);
      tester.view.padding = const FakeViewPadding(top: 177, bottom: 102);
      tester.view.viewPadding = const FakeViewPadding(top: 177, bottom: 102);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await tester.pumpWidget(
        FigmaCompareApp(
          scenario: findFigmaCompareScenario(id)!,
          themeMode: ThemeMode.light,
          captureBoundaryKey: GlobalKey(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final media = MediaQuery.of(tester.element(find.byType(type)));
      expect(media.size, const Size(430, 932));
      // Home's Scaffold correctly consumes its bottom inset for the tab bar.
      // Check the preview boundary before that production consumption occurs.
      final previewMedia = MediaQuery.of(
        tester.element(find.byType(MobileOnboardingProgressScope)),
      );
      expect(previewMedia.size, const Size(430, 932));
      expect(
        previewMedia.viewPadding,
        const EdgeInsets.only(top: 59, bottom: 34),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
