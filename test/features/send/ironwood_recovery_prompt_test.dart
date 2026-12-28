import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/send/widgets/ironwood_recovery_prompt.dart';

import '../../support/test_l10n.dart';

void main() {
  testWidgets('only explicit consent permits public queries for one spend', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(375, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      AppTheme(
        data: AppThemeData.dark,
        child: const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: Scaffold(body: SizedBox.shrink()),
        ),
      ),
    );
    final owner = tester.element(find.byType(Scaffold));
    for (final action in [
      testL10n.commonCancel,
      testL10n.keySwitchPublicRecoveryConfirm,
      null,
    ]) {
      bool? approved;
      final result = confirmPublicIronwoodRecovery(
        owner,
      ).then((value) => approved = value);
      await tester.pumpAndSettle();
      expect(find.text(testL10n.keySwitchPublicRecoveryTitle), findsOneWidget);
      expect(find.text(testL10n.keySwitchPublicRecoveryBody), findsOneWidget);
      expect(approved, isNull);
      if (action == null) {
        await tester.pump(const Duration(minutes: 2));
      } else {
        await tester.tap(find.text(action));
      }
      await tester.pumpAndSettle();
      expect(await result, action == testL10n.keySwitchPublicRecoveryConfirm);
      expect(find.byType(Dialog), findsNothing);
    }
  });
}
