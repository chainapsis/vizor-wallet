import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/nu9_regtest.dart' show RegtestPrivacy;
import 'package:zcash_wallet/src/core/config/network_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/core/theme/legacy_material_theme.dart';
import 'package:zcash_wallet/src/features/nu9/flow.dart';
import 'package:zcash_wallet/src/features/nu9/screen.dart';
import 'package:zcash_wallet/src/features/nu9/wallet.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';

import '../../support/app_test_fonts.dart';

// Layout-only inputs. The recording runner has no fixture or replay mode.
final _short = base64Url
    .encode(List.generate(79, (i) => i))
    .replaceAll('=', '');
final _full = 'zcash:uregtest1${'a' * 84}?req-pqek=${'b' * 1579}';
final _hash = 'abcdef01' * 8;

Evidence _example(Stage stage) => {
  'tip': 3714,
  'height': 3712,
  'txid': _hash,
  'hash': _hash,
  'digest': _hash,
  'address': 'uregtest1${'c' * 84}',
  'uri': _full,
  'short': _short,
  'pasted': stage == Stage.paste ? _full : _short,
  'keyBytes': 1184,
  'registered': 0,
  'rank': 1,
  'confirmations': 10,
  'keys': 2,
  'amount': 150000,
  'balance': 87654321,
  'pending': 450000,
  'change': 43210000,
  'fee': 18000,
  'bits': 20,
  'bytes': 1120,
  'logical': 18,
  'outputs': 3,
  'extra': 15,
  'marginal': 1000,
  'pq': 100000,
  'legacy': 50000,
  'index': 1,
  'depth': 2,
  'selfCheck': 1,
  'queries': 1,
  'registryHttp': 0,
  'tag': 'f' * 32,
  'original': _hash,
  'padding': 1,
  'counter': 2,
  'overflowEntries': 3,
  'rowEntries': 7,
  'spans': 2,
  'boundary': 3712,
  'notes': 11,
  'expectedNotes': 11,
  'transactions': 2,
  'discoveryRequests': 2,
  'registryRequests': 1,
  'overflowRequests': 1,
  'fork': 333,
  'orphan': _hash,
  'registry': 503,
  'discovery': 503,
  'history': [
    for (final height in [300, 301, 302]) {'height': height, 'txid': _hash},
  ],
};

Widget _app(Scenario scenario, Stage stage, {String language = 'en'}) {
  return ProviderScope(
    overrides: [privacyModeProvider.overrideWith(RegtestPrivacy.new)],
    child: MaterialApp(
      locale: Locale(language),
      supportedLocales: appSupportedLocales(),
      localizationsDelegates: appLocalizationsDelegates,
      theme: buildLegacyDarkTheme(),
      builder: (_, child) => AppThemeHost(
        themeMode: ThemeMode.dark,
        child: LocaleTypography(child: child!),
      ),
      home: Nu9Screen(
        scenario: scenario,
        step: scenario.steps.indexOf(stage),
        data: _example(stage),
        onNext: () {},
        busy: false,
      ),
    ),
  );
}

void main() {
  setUpAll(loadAppTestFonts);

  test('the default wallet has no access to the regtest driver', () {
    expect(checkRegtest, throwsStateError);
  });

  test('only public payment addresses become QR or clipboard bytes', () {
    expect(Scenario.values.map((c) => c.id).toSet(), {
      for (var i = 1; i <= 10; i++) i,
    });
    for (final stage in Stage.values) {
      final result = paymentPayload(stage, _example(stage));
      switch (stage) {
        case Stage.paste || Stage.request:
          expect(result, utf8.encode(_full));
        case Stage.lookup || Stage.short || Stage.unlock:
          expect(result, List.generate(79, (i) => i));
        default:
          expect(result, isNull, reason: stage.name);
      }
    }
    expect(
      () => paymentPayload(Stage.short, {'short': 'AAAA'}),
      throwsFormatException,
    );
  });

  for (final language in ['en', 'ko', 'zh']) {
    testWidgets('all desktop regtest steps render in $language', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1620, 1080));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final scenario in Scenario.values) {
        for (final stage in scenario.steps) {
          await tester.pumpWidget(_app(scenario, stage, language: language));
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '${scenario.id} / ${stage.name}',
          );
          expect(
            find.byKey(const ValueKey('nu9-next')).hitTestable(),
            findsOneWidget,
          );
        }
      }
    });
  }

  testWidgets(
    'mask holdings and historical fees immediately without leaking through semantics',
    (tester) async {
      final ticker = kZcashDefaultCurrencyTicker;
      final mask = fixedPrivacyMask();
      final privacy = find.byKey(const ValueKey('nu9-privacy'));
      await tester.pumpWidget(_app(Scenario.mixed, Stage.receivedMixed));
      await tester.pumpAndSettle();
      expect(find.text('0.87654321 $ticker'), findsOneWidget);
      expect(find.text('0.0005 $ticker'), findsOneWidget);
      expect(find.text('18000 zat'), findsOneWidget);
      await tester.tap(privacy);
      await tester.pump();
      expect(find.text('$mask $ticker'), findsNWidgets(2));
      expect(find.text('$mask zat'), findsOneWidget);
      final privateValues = RegExp('87654321|18000|0[.]0005');
      expect(find.textContaining(privateValues), findsNothing);
      expect(find.bySemanticsLabel(privateValues), findsNothing);
      await tester.pumpWidget(_app(Scenario.mixed, Stage.sendMixed));
      await tester.pumpAndSettle();
      expect(find.text('0.0015 $ticker'), findsOneWidget);
      expect(find.text('18000 zat'), findsOneWidget);
      expect(find.text('$mask $ticker'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('0[.]4321')), findsNothing);
      await tester.tap(privacy);
      await tester.pumpAndSettle();
      expect(find.text('0.4321 $ticker'), findsOneWidget);
    },
  );
}
