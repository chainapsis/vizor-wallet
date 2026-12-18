import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_bip39_passphrase_sheet.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_import_review_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/seed_card.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/bip39_passphrase_footer.dart';
import 'package:zcash_wallet/src/features/settings/widgets/viewing_key_content.dart';
import 'package:zcash_wallet/src/providers/account_models.dart';
import 'package:zcash_wallet/src/rust/api/wallet.dart' show AccountViewingKeys;

import '../../support/sensitive_semantics_support.dart';

const _words = ['abandon', 'ability', 'able'];
const _passphrase = 'tilde passphrase';
final _ufvk = 'uview1${'q' * 120}previewonly';

/// Each widget that renders a secret keeps it from accessibility services
/// until the native side confirms the window is protected.
Future<void> _expectGuarded(
  WidgetTester tester,
  Widget secretWidget,
  String secret,
) async {
  final semantics = tester.ensureSemantics();
  final protection = Completer<Object?>();
  mockAccessibilityDataSensitive(tester, () => protection.future);

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
      home: Scaffold(body: SingleChildScrollView(child: secretWidget)),
    ),
  );
  await tester.pump();

  expect(find.textContaining(secret), findsWidgets);
  expect(semanticsExposes(secret), isFalse);

  protection.complete({'applied': true});
  await tester.pump();
  await tester.pump();

  expect(semanticsExposes(secret), isTrue);
  semantics.dispose();
}

void main() {
  testWidgets('create-flow seed card', (tester) async {
    await _expectGuarded(tester, const SeedCard(words: _words), 'ability');
  });

  testWidgets('import review seed card', (tester) async {
    await _expectGuarded(
      tester,
      const MobileImportReviewSeedCard(words: _words),
      'ability',
    );
  });

  testWidgets('saved BIP39 passphrase band', (tester) async {
    await _expectGuarded(
      tester,
      Bip39PassphraseFooter(
        passphrase: _passphrase,
        visibleHeight: 64,
        onPressed: () {},
      ),
      _passphrase,
    );
  });

  testWidgets('BIP39 passphrase entry sheet', (tester) async {
    await _expectGuarded(
      tester,
      const MobileBip39PassphraseSheet(initial: _passphrase),
      _passphrase,
    );
  });

  testWidgets('BIP39 passphrase entry keeps the keyboard from learning it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
        home: const Scaffold(
          body: MobileBip39PassphraseSheet(initial: _passphrase),
        ),
      ),
    );

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.enableIMEPersonalizedLearning, isFalse);
    expect(field.enableSuggestions, isFalse);
  });

  testWidgets('viewing key text', (tester) async {
    await _expectGuarded(
      tester,
      ViewingKeyContent(
        account: const AccountInfo(uuid: 'a', name: 'Savings', order: 0),
        viewingKeys: AccountViewingKeys(ufvk: _ufvk, uivk: 'uivk1q'),
        onCopy: (_) async {},
        onRetry: () {},
        copyButtonKey: const ValueKey('copy'),
        keyValueKey: const ValueKey('viewer'),
        type: ViewingKeyType.full,
        initialFormat: ViewingKeyFormat.text,
        onSelectType: (_) {},
      ),
      _ufvk,
    );
  });
}
