import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:zcash_wallet/nu9_regtest.dart' show RegtestPrivacy;
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/privacy/privacy_mask.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/theme/app_theme_host.dart';
import 'package:zcash_wallet/src/core/theme/legacy_material_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_profile_picture.dart';
import 'package:zcash_wallet/src/features/keystone/services/keystone_qr_config.dart';
import 'package:zcash_wallet/src/features/keystone/services/keystone_qr_encoder.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_signing_qr.dart';
import 'package:zcash_wallet/src/features/nu9/copy.dart';
import 'package:zcash_wallet/src/features/nu9/flow.dart';
import 'package:zcash_wallet/src/features/nu9/screen.dart';
import 'package:zcash_wallet/src/features/nu9/wallet.dart';
import 'package:zcash_wallet/src/providers/privacy_mode_provider.dart';

import '../../support/app_test_fonts.dart';

// Layout inputs only. The recorder always starts an isolated live network.
final _short = base64Url
    .encode(List.generate(79, (i) => i))
    .replaceAll('=', '');
final _full = 'zcash:uregtest1${'a' * 84}?req-pqek=${'b' * 1579}';
final _hash = 'abcdef01' * 8;
final _parts = [
  for (var i = 1; i <= 13; i++) 'UR:BYTES/$i-13/${'ABCD' * 74}AA',
];
final _catalog = DemoCopy.parse(
  File('lib/src/features/nu9/copy.json').readAsStringSync(),
);
const _primary = ValueKey('test.action');
const _copy = ValueKey('test.copy');
const _wallet = ValueKey('nu9.wallet');

Evidence _example(Stage stage) => {
  'tip': 3714,
  'height': 3712,
  'txid': _hash,
  'digest': _hash,
  'uri': _full,
  'frames': _parts,
  'short': _short,
  'recipient': _short,
  'pasted': stage == Stage.paste ? _full : _short,
  'count': 10,
  if (stage != Stage.sponsor) 'confirmations': stage == Stage.batch ? 2 : 3,
  'amount': stage == Stage.receivedMixed ? 100000 : 150000,
  'balance': stage == Stage.retry ? 260000 : 0,
  'pending': 180000,
  'change': 43210000,
  'fee': 18000,
  'outputs': 3,
  'card': 500000,
  'logical': 18,
  'marginal': 1000,
  'pq': 100000,
  'legacy': 50000,
  'selfCheck': stage == Stage.available ? 1 : 0,
  'notes': 11,
  'discoveryRequests': 2,
  'registryRequests': 1,
  'registry': 503,
  'discovery': 503,
  'history': [
    for (final height in [300, 301, 302])
      {'height': height, 'txid': _hash, 'amount': 50000, 'value': 50000},
  ],
};

Widget _app(
  Scenario scenario,
  Stage stage, {
  String language = 'en',
  VoidCallback? register,
  VoidCallback? copied,
  Evidence? snapshot,
  bool confirmed = false,
  Future<ShareResult> Function(ShareParams)? share,
}) => ProviderScope(
  overrides: [privacyModeProvider.overrideWith(RegtestPrivacy.new)],
  child: DemoCopy(
    catalog: _catalog,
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
        data: snapshot ?? _example(stage),
        onNext: () {},
        actionKey: _primary,
        copyKey: _copy,
        onRegister: register ?? () {},
        onCopied: copied ?? () {},
        share: share ?? (_) async => ShareResult.unavailable,
        copyGift: () async {},
        copied: confirmed,
        busy: false,
      ),
    ),
  ),
);

Future<void> _desktop(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.binding.setSurfaceSize(const Size(1620, 1080));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

String _visible(WidgetTester tester) => tester
    .widgetList<RichText>(
      find.descendant(of: find.byKey(_wallet), matching: find.byType(RichText)),
    )
    .map((w) => w.text.toPlainText())
    .join('\n');

final _plumbing = RegExp(
  r'/(relay|registry|discovery)|\b(HTTP|503|ZKR1|rank_index|kem_root|KeyDigest|'
  r'DigestMismatch|validate_freshness|req-pqek|P8|PIR|PKI|ML-KEM|Pallas|ChaCha|'
  r'MAC|ECDH|PoW|BIP-39|ZIP 3\d\d|Variant|Ziggura|zat(oshis?)?|counters?|tags?|'
  r'spans?|rows?|overflow|logical actions?|bearer|swept|publishers?|maps?|nodes?|'
  r'channels?|post-quantum|legacy|rejected|Test network|Step \d|bytes?)\b|\d+\s*(B|KiB)\b',
  caseSensitive: false,
);

void main() {
  setUpAll(loadAppTestFonts);

  test('the default wallet has no access to the regtest driver', () {
    expect(checkRegtest, throwsStateError);
  });

  test('the demo catalog stays out of shipping translations', () {
    expect(_catalog.keys.toSet(), DemoLabel.values.toSet());
    for (final entry in _catalog.values) {
      expect(entry.keys.toSet(), {'en', 'ko', 'zh'});
      for (final text in entry.values) {
        expect(text, isNotEmpty);
      }
    }
    for (final file in Directory(
      'lib/l10n',
    ).listSync(recursive: true).where((f) => f.path.endsWith('.arb'))) {
      final keys = (jsonDecode(File(file.path).readAsStringSync()) as Map).keys;
      expect(
        keys.where((key) => RegExp('^@?nu9').hasMatch(key as String)),
        isEmpty,
      );
    }
  });

  test(
    'case IDs and public QR payloads match the presentation and paste order',
    () {
      expect(Scenario.values.map((c) => c.id), List.generate(10, (i) => i + 1));
      expect(Scenario.values.expand((c) => c.steps).length, 54);
      expect(Scenario.gift.steps.skipWhile((s) => s != Stage.claimed), [
        Stage.claimed,
        Stage.batch,
        Stage.unlock,
      ]);
      for (final stage in Stage.values) {
        final payload = paymentPayload(stage, _example(stage));
        switch (stage) {
          case Stage.paste || Stage.request:
            expect(payload, utf8.encode(_full));
          case Stage.lookup || Stage.short || Stage.unlock:
            expect(payload, utf8.encode(_short));
          default:
            expect(payload, isNull, reason: stage.name);
        }
      }
      for (final text in [
        'AAAA',
        '$_short==',
        '${_short.substring(0, 105)}h',
      ]) {
        expect(
          () => paymentPayload(Stage.short, {'short': text}),
          throwsFormatException,
        );
      }
    },
  );

  for (final language in ['en', 'ko', 'zh']) {
    testWidgets('all wallet screens and their actions render in $language', (
      tester,
    ) async {
      await _desktop(tester);
      for (final scenario in Scenario.values) {
        for (final stage in scenario.steps) {
          final where = '${scenario.id} / ${stage.name}';
          await tester.pumpWidget(_app(scenario, stage, language: language));
          await tester.pump(const Duration(milliseconds: 220));
          expect(tester.takeException(), isNull, reason: where);
          final chip = find.byKey(const ValueKey('nu9.account'));
          final avatar = tester.widget<AppProfilePicture>(
            find.descendant(of: chip, matching: find.byType(AppProfilePicture)),
          );
          final owner = scenario.owner(stage);
          expect(avatar.profilePictureId, owner.avatar);
          expect(
            find.descendant(
              of: chip,
              matching: find.text(
                _catalog[DemoLabel.values.byName(owner.labelKey)]![language]!,
              ),
            ),
            findsOneWidget,
          );
          final presenter = find.byKey(const ValueKey('nu9.presenter'));
          expect(
            tester.getBottomLeft(presenter).dy,
            lessThanOrEqualTo(tester.getTopLeft(find.byKey(_wallet)).dy),
          );
          expect(
            find.byKey(_primary).hitTestable(),
            stage.automatic ? findsNothing : findsOneWidget,
            reason: where,
          );
          expect(
            find.byKey(_copy).hitTestable(),
            stage.hasCopy ? findsOneWidget : findsNothing,
            reason: where,
          );
          expect(
            find.descendant(of: presenter, matching: find.byKey(_primary)),
            stage.presenterAction ? findsOneWidget : findsNothing,
          );
          if (language != 'en') continue;
          final visible = _visible(tester);
          expect(visible, isNot(matches(_plumbing)), reason: where);
          expect(visible, isNot(contains('Block height')));
          expect(visible, isNot(contains('Key fingerprint')));
          if (stage.isQr) {
            expect(
              visible,
              isNot(
                matches(RegExp(r'Balance|\d+ TAZ|Save QR|Technical details')),
              ),
            );
            expect(
              visible,
              contains(stage == Stage.request ? 'Share request' : 'Share'),
            );
          }
          if (stage.notice) {
            expect(
              find.byWidgetPredicate(
                (w) => w is AppIcon && w.name == AppIcons.shieldKeyhole,
              ),
              findsOneWidget,
            );
            expect(
              visible,
              matches(
                RegExp(r"(Nothing was sent\.|Your balance is unchanged\.)\n"),
              ),
            );
          }
        }
      }
    });
  }
  testWidgets(
    'one Keystone clock drives normal and enlarged request at integer pitch',
    (tester) async {
      await _desktop(tester);
      var registering = false;
      await tester.pumpWidget(
        _app(Scenario.full, Stage.request, register: () => registering = true),
      );
      expect(keystoneQrFrameInterval, const Duration(milliseconds: 200));
      expect(keystoneQrFragmentLength, 140);
      expect(find.byType(KeystoneSigningQr), findsOneWidget);
      final normal = tester.widget<KeystonePcztQrStage>(
        find.byKey(const ValueKey('keystone_qr_normal')),
      );
      expect(normal.wholePixelModules, isTrue);
      final clock = normal.playback!;
      final initial = clock.value;
      await tester.pump(const Duration(milliseconds: 199));
      expect(clock.value, initial);
      await tester.pump(const Duration(milliseconds: 1));
      expect(clock.value, (initial + 1) % _parts.length);
      await tester.tap(find.text('Enlarge QR'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final focus = tester.widget<KeystonePcztQrStage>(
        find.byKey(const ValueKey('keystone_qr_focus')),
      );
      expect(focus.playback, same(clock));
      expect(focus.wholePixelModules, isTrue);
      for (final frame in normal.urParts) {
        final count = encodeKeystoneQrImage(frame).moduleCount;
        expect((count - 17) ~/ 4, 11);
        for (final (qr, minimum) in [(normal, 360), (focus, 432)]) {
          final pitch = qr.size / (count + 8);
          expect(pitch, pitch.floorToDouble());
          expect(pitch, greaterThanOrEqualTo(5));
          expect(count * pitch, greaterThanOrEqualTo(minimum));
        }
      }
      await tester.tap(find.byKey(const ValueKey('keystone_qr_close_focus')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Get a short address'));
      expect(registering, isTrue);
    },
  );

  testWidgets('a short code and both wallets show the same address preview', (
    tester,
  ) async {
    await _desktop(tester);
    final preview =
        '${_short.substring(0, 10)} ... '
        '${_short.substring(_short.length - 16)}';
    for (final stage in [
      Stage.short,
      Stage.lookingUp,
      Stage.verified,
      Stage.lookup,
      Stage.pay,
    ]) {
      await tester.pumpWidget(_app(Scenario.contact, stage));
      expect(find.text(preview), findsOneWidget);
    }
  });

  testWidgets('the address stays in place during the private lookup', (
    tester,
  ) async {
    await _desktop(tester);
    await tester.pumpWidget(_app(Scenario.contact, Stage.lookingUp));
    final before = tester.getCenter(find.text('To'));
    expect(find.text('Looking up address privately…'), findsOneWidget);
    await tester.pumpWidget(_app(Scenario.contact, Stage.verified));
    expect(find.text('Address verified'), findsOneWidget);
    expect(tester.getCenter(find.text('To')), before);
  });

  testWidgets(
    'copy confirmation keeps the same Keystone playback and symbol cache',
    (tester) async {
      await _desktop(tester);
      final data = _example(Stage.request);
      Widget app(bool confirmed) => _app(
        Scenario.full,
        Stage.request,
        snapshot: data,
        confirmed: confirmed,
      );
      KeystonePcztQrStage code() => tester.widget<KeystonePcztQrStage>(
        find.byKey(const ValueKey('keystone_qr_normal')),
      );
      await tester.pumpWidget(app(false));
      final original = code();
      await tester.pump(keystoneQrFrameInterval);
      final index = original.playback!.value;
      await tester.pumpWidget(app(true));
      expect(code().urParts, same(original.urParts));
      expect(code().playback, same(original.playback));
      await tester.pump(keystoneQrFrameInterval);
      expect(code().playback!.value, index + 1);
    },
  );

  testWidgets(
    'copy and share transfer the exact public text and confirm the action',
    (tester) async {
      await _desktop(tester);
      final messenger = tester.binding.defaultBinaryMessenger;
      String? clipboard;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      for (final (flow, stage, text) in [
        (Scenario.full, Stage.request, _full),
        (Scenario.relay, Stage.unlock, _short),
        (Scenario.contact, Stage.short, _short),
        (Scenario.diversified, Stage.unlock, _short),
        (Scenario.gift, Stage.unlock, _short),
      ]) {
        String? shared;
        var copied = false;
        await tester.pumpWidget(
          _app(
            flow,
            stage,
            copied: () => copied = true,
            share: (params) async {
              shared = params.text;
              return ShareResult.unavailable;
            },
          ),
        );
        final request = stage == Stage.request;
        if (!request) {
          expect(find.byType(KeystoneSigningQr), findsNothing);
          expect(
            tester
                .widget<KeystonePcztQrStage>(find.byType(KeystonePcztQrStage))
                .urParts,
            [_short],
          );
        }
        await tester.tap(
          find.text(request ? 'Copy request link' : 'Copy address'),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(clipboard, text);
        expect(copied, isTrue);
        expect(
          find.text(request ? 'Request link copied' : 'Address copied'),
          findsOneWidget,
        );
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text(request ? 'Share request' : 'Share'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(shared, text);
        expect(find.text('Ready to share'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 300));
      }
    },
  );

  testWidgets('the empty device has its own avatar until the account returns', (
    tester,
  ) async {
    await _desktop(tester);
    Future<String> avatar(Scenario flow, Stage stage) async {
      await tester.pumpWidget(_app(flow, stage));
      final picture = find.descendant(
        of: find.byKey(const ValueKey('nu9.account')),
        matching: find.byType(AppProfilePicture),
      );
      return tester.widget<AppProfilePicture>(picture).profilePictureId;
    }

    final gift = await avatar(Scenario.gift, Stage.unlock);
    final saved = await avatar(Scenario.restore, Stage.backup);
    expect(gift, isNot(kDefaultProfilePictureId));
    expect(saved, isNot(kDefaultProfilePictureId));
    for (final stage in [
      Stage.wipe,
      Stage.offline,
      Stage.burst,
      Stage.restoring,
    ]) {
      expect(await avatar(Scenario.restore, stage), kDefaultProfilePictureId);
      expect(find.text('New wallet'), findsOneWidget);
    }
    expect(await avatar(Scenario.restore, Stage.restore), saved);
    expect(await avatar(Scenario.restore, Stage.history), saved);
  });

  testWidgets(
    'the welcome view retains no deleted account or shifting action',
    (tester) async {
      await _desktop(tester);
      Offset? original;
      for (final stage in [Stage.wipe, Stage.offline, Stage.burst]) {
        await tester.pumpWidget(_app(Scenario.restore, stage));
        expect(find.text('Morgan'), findsNothing);
        expect(find.text('New wallet'), findsOneWidget);
        final restore = find.text('Restore wallet');
        original ??= tester.getCenter(restore);
        expect(tester.getCenter(restore), original);
      }
      await tester.pumpWidget(_app(Scenario.restore, Stage.restore));
      expect(find.text('Morgan'), findsOneWidget);
    },
  );

  testWidgets('the key check labels the expected fingerprint and folds back', (
    tester,
  ) async {
    await _desktop(tester);
    await tester.pumpWidget(_app(Scenario.checks, Stage.wrongKey));
    final toggle = find.text('Technical details');
    final collapse = find.byWidgetPredicate(
      (w) => w is AppIcon && w.name == AppIcons.collapsed,
    );
    expect(collapse, findsNothing);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(collapse, findsOneWidget);
    expect(find.text('Expected key fingerprint'), findsOneWidget);
    expect(find.text('Key fingerprint'), findsNothing);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(collapse, findsNothing);
    expect(find.text('Expected key fingerprint'), findsNothing);
  });

  testWidgets('receipt details are opt-in and reset before another screen', (
    tester,
  ) async {
    await _desktop(tester);
    await tester.pumpWidget(_app(Scenario.full, Stage.pay));
    expect(find.text('Transaction ID'), findsNothing);
    await tester.tap(find.text('Technical details'));
    await tester.pump();
    expect(find.text('Transaction ID'), findsOneWidget);
    expect(find.text('3,712'), findsOneWidget);
    expect(find.text('Key fingerprint'), findsOneWidget);
    expect(find.text('Private address lookups'), findsOneWidget);
    await tester.pumpWidget(_app(Scenario.full, Stage.incoming));
    expect(find.text('Transaction ID'), findsNothing);
    expect(find.text('Technical details'), findsOneWidget);
  });

  testWidgets(
    'the complete disclosure scrolls into view below a long activity list',
    (tester) async {
      await _desktop(tester);
      await tester.pumpWidget(_app(Scenario.recurring, Stage.third));
      final toggle = find.text('Technical details');
      final original = tester.getCenter(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        find.text('Private payment searches').hitTestable(),
        findsOneWidget,
      );
      expect(toggle.hitTestable(), findsOneWidget);
      expect(find.text('Done').hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('nu9.account')).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getCenter(toggle), original);
      expect(find.text('Private payment searches'), findsNothing);
    },
  );

  testWidgets(
    'payment details keep the inclusion height when the chain advances',
    (tester) async {
      await _desktop(tester);
      for (final (scenario, stage) in [
        (Scenario.reorg, Stage.retry),
        (Scenario.checks, Stage.badHint),
      ]) {
        await tester.pumpWidget(_app(scenario, stage));
        await tester.tap(find.text('Technical details'));
        await tester.pump();
        expect(find.text('Transaction ID'), findsOneWidget);
        expect(find.text('3,712'), findsOneWidget);
        expect(find.text('3,714'), findsNothing);
        await tester.pumpWidget(
          _app(scenario, stage, snapshot: _example(stage)..remove('height')),
        );
        expect(find.text('Transaction ID'), findsOneWidget);
        expect(find.text('Block height'), findsNothing);
        expect(find.text('3,714'), findsNothing);
      }
    },
  );

  testWidgets(
    'payments wait for review and recurring sends get separate receipts',
    (tester) async {
      await _desktop(tester);
      for (final flow in Scenario.values) {
        for (final (i, stage) in flow.steps.indexed) {
          final review = switch (stage) {
            Stage.pay => flow == Scenario.full ? Stage.paste : Stage.lookup,
            Stage.first => Stage.channel,
            Stage.second => Stage.secondReview,
            Stage.third => Stage.thirdReview,
            Stage.register => Stage.registerReview,
            Stage.payFresh => Stage.lookup,
            Stage.gift => Stage.giftDraft,
            Stage.sweep => Stage.open,
            Stage.sendMixed => Stage.quote,
            _ => null,
          };
          if (review == null) continue;
          expect(flow.steps[i - 1], review);
          await tester.pumpWidget(_app(flow, review));
          final label = switch (stage) {
            Stage.gift => 'Create gift card',
            Stage.register => 'Register address',
            Stage.sweep => 'Redeem gift card',
            _ => 'Send',
          };
          expect(
            find.descendant(
              of: find.byKey(_primary),
              matching: find.text(label),
            ),
            findsOneWidget,
          );
          expect(find.text('Technical details'), findsNothing);
        }
      }
    },
  );

  test(
    'an inconsistent or indivisible fee is never attributed to recipients',
    () {
      final quote = _example(Stage.quote);
      expect(mixedFeePerOutput(quote), 6000);
      for (final edit in [
        {'fee': 17999},
        {'outputs': 2},
        {'marginal': 2000},
        {'logical': 17, 'fee': 17000},
        {'logical': 0, 'fee': 0},
      ]) {
        expect(() => mixedFeePerOutput({...quote, ...edit}), throwsStateError);
      }
    },
  );

  testWidgets(
    'fee arithmetic is opt-in. The other payment and fee stay on the sender side',
    (tester) async {
      await _desktop(tester);
      await tester.pumpWidget(_app(Scenario.mixed, Stage.quote));
      for (final label in [
        'Ironwood address',
        'Older address',
        '0.001 TAZ',
        '0.0005 TAZ',
        '0.00018 TAZ',
        '0.00168 TAZ',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('Fee breakdown'), findsNothing);
      await tester.tap(find.text('0.00018 TAZ'));
      await tester.pump();
      expect(find.text('Fee breakdown'), findsOneWidget);
      expect(find.text('0.00006 TAZ'), findsNWidgets(3));
      expect(find.text('Recipient 1'), findsNWidgets(2));
      expect(find.text('Recipient 2'), findsNWidgets(2));
      expect(find.text('Shielded change'), findsOneWidget);
      expect(find.text('0.00018 TAZ'), findsOneWidget);
      expect(find.text('0.00168 TAZ'), findsOneWidget);
      await tester.pumpWidget(_app(Scenario.mixed, Stage.receivedMixed));
      expect(_visible(tester), contains('+0.001 TAZ'));
      expect(
        _visible(tester),
        isNot(
          matches(
            RegExp(
              '0[.]0005|fee|0[.]00018|0[.]4321|recipient|Technical details',
            ),
          ),
        ),
      );
    },
  );

  testWidgets(
    'reconnect keeps pending funds out of the balance and retries automatically',
    (tester) async {
      await _desktop(tester);
      for (final stage in Scenario.reorg.steps) {
        await tester.pumpWidget(_app(Scenario.reorg, stage));
        expect(find.text('Retry'), findsNothing);
        final hero = tester.widget<Text>(
          find.byKey(const ValueKey('nu9.amount')),
        );
        expect(
          hero.textSpan!.toPlainText(),
          stage == Stage.retry ? '0.0026 TAZ' : '0 TAZ',
        );
        if (stage == Stage.separate || stage == Stage.rejoin) {
          expect(find.text('Pending'), findsOneWidget);
          expect(find.text('0.0018 TAZ'), findsOneWidget);
        }
      }
    },
  );

  testWidgets(
    'privacy masks historical amounts, fees and pending values, including semantics',
    (tester) async {
      await _desktop(tester);
      final privacy = find.byKey(const ValueKey('nu9.privacy'));
      await tester.pumpWidget(_app(Scenario.mixed, Stage.sendMixed));
      expect(_visible(tester), contains('0.00018 TAZ'));
      await tester.tap(privacy);
      await tester.pump();
      for (final (flow, stage) in [
        (Scenario.mixed, Stage.sendMixed),
        (Scenario.mixed, Stage.receivedMixed),
        (Scenario.gift, Stage.claimed),
        (Scenario.reorg, Stage.retry),
        (Scenario.reorg, Stage.rejoin),
        (Scenario.recurring, Stage.synced),
      ]) {
        await tester.pumpWidget(_app(flow, stage));
        final amount = RegExp(r'\d+[.]\d+ TAZ');
        expect(_visible(tester), contains('${fixedPrivacyMask()} TAZ'));
        expect(_visible(tester), isNot(matches(amount)));
        expect(find.bySemanticsLabel(amount), findsNothing);
      }
      await tester.tap(privacy);
      await tester.pump();
      expect(_visible(tester), contains('+0.0005 TAZ'));
    },
  );
}
