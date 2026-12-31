import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_section.dart';
import 'package:zcash_wallet/src/core/widgets/pool_badge.dart';
import 'package:zcash_wallet/src/features/onboarding/mobile/mobile_onboarding_progress_scope.dart';
import 'package:zcash_wallet/src/features/onboarding/shared/onboarding_flow_args.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_confirmation_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_controller.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_onboarding_flow.dart';
import 'package:zcash_wallet/src/providers/rpc_endpoint_provider.dart';

import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/vault_onboarding_test_support.dart' as scan;
import '../../support/vault_ui_capture.dart';

const _mobile = kAppFormFactor == AppFormFactor.mobile;
const _continue = ValueKey('vault_account_confirmation_continue');
const _facts = [
  'Vizor can see',
  'Balance, activity and messages',
  'Only Vizor Vault can send',
  'You approve every payment there',
];

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  required VaultBirthdayArgs args,
  required ValueChanged<VaultBirthdayArgs> onContinue,
  Size? size,
  double textScale = 1,
  bool dark = false,
  Locale locale = const Locale('en'),
  bool quantumSafeAvailable = false,
  Future<String> Function(VaultAccountDraft, String)? addKeys,
  List<String>? opened,
}) async {
  tester.view.physicalSize = size ?? const Size(_mobile ? 375 : 1080, 812);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      rpcEndpointProvider.overrideWith(scan.Network.new),
      vaultQuantumSafeAvailableProvider.overrideWithValue(quantumSafeAvailable),
      vaultQuantumSafeKeysAddProvider.overrideWithValue(
        addKeys ?? (_, _) async => fail('Added keys outside add mode'),
      ),
      vaultExistingAccountOpenProvider.overrideWithValue(
        (uuid) async => opened?.add(uuid),
      ),
    ],
  );
  (container.read(rpcEndpointProvider.notifier) as scan.Network).change(
    args.draft.walletNetwork,
  );
  addTearDown(container.dispose);
  final router = GoRouter(
    initialLocation: '/onboarding/vault/account',
    routes: [
      GoRoute(
        path: '/onboarding/vault/account',
        builder: (_, _) =>
            guardVaultPairing(args, VaultAccountConfirmationScreen(args: args)),
      ),
      GoRoute(
        path: '/onboarding/vault/birthday',
        builder: (_, state) {
          onContinue(mobileOnboardingPayload(state.extra) as VaultBirthdayArgs);
          return guardVaultPairing(args, const Text('Birthday route'));
        },
      ),
      GoRoute(
        path: '/onboarding/vault/scan',
        builder: (_, _) => const Text('Scanner route'),
      ),
      GoRoute(
        path: '/receive',
        builder: (_, state) =>
            Text('Receive route ${state.uri.queryParameters['pool']}'),
      ),
      GoRoute(path: '/home', builder: (_, _) => const Text('Home route')),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),
        locale: locale,
        debugShowCheckedModeBanner: false,
        routerConfig: router,
        builder: (context, child) => AppTheme(
          data: dark ? AppThemeData.dark : AppThemeData.light,
          child: MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: RepaintBoundary(
              key: const ValueKey('account_confirmation_capture'),
              child: MobileOnboardingProgressFrame(
                child: Material(
                  color: (dark ? AppThemeData.dark : AppThemeData.light)
                      .colors
                      .background
                      .window,
                  child: LocaleTypography(child: child!),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

VaultBirthdayArgs _args(
  String network,
  String? name, {
  int keys = 0,
  String? addTo,
  bool shieldedOnly = false,
  bool fromHome = false,
}) {
  final account = scan
      .complete(
        displayName: name,
        quantumSafeKeys: keys,
        hasShieldedKeys: shieldedOnly || fromHome,
      )
      .account!;
  return VaultBirthdayArgs(
    draft: VaultAccountDraft.fromNative(
      walletNetwork: network,
      account: account,
    ),
    addQuantumSafeTo: addTo,
    shieldedOnly: shieldedOnly,
    fromHome: fromHome,
  );
}

const _connected = ValueKey('vault_account_confirmation_connected');
const _publicNote = 'Payments to Quantum-Safe addresses are public on chain.';
const _laterHint = 'You can add Quantum-Safe later from Receive.';

ScrollPosition _scroll(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('vault_account_confirmation_card')),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

Future<void> _capture(WidgetTester tester, String name) => saveVaultUiCapture(
  tester,
  find.byKey(const ValueKey('account_confirmation_capture')),
  'vault-found-${_mobile ? 'mobile' : 'desktop'}-$name',
  pixelRatio: 2,
);

// Korean ships with invisible joiners that keep words on one line.
Finder _shown(String text) => find.byWidgetPredicate(
  (widget) => widget is Text && widget.data?.replaceAll('\u200D', '') == text,
);

void main() {
  setUpAll(loadFigmaCompareFonts);
  for (final name in ['Amber Herald', '😀' * 16]) {
    testWidgets('synthetic account name survives confirmation: $name', (
      tester,
    ) async {
      final args = _args('main', name, keys: 2);
      expect(args.draft.displayName, name);
      expect(args.draft.suggestedAccountName, name);
      await _mount(
        tester,
        args: args,
        onContinue: (_) {},
        quantumSafeAvailable: true,
      );
      expect(find.text(name), findsOneWidget);
      expect(find.text('public-bridge-fixture'), findsNothing);
    });
  }
  for (final network in ['main', 'test']) {
    for (final name in [null, 'Public Vault account']) {
      testWidgets(
        'confirm $network / $name before birthday without importing',
        (tester) async {
          final args = _args(network, name);
          VaultBirthdayArgs? forwarded;
          await _mount(
            tester,
            args: args,
            onContinue: (value) => forwarded = value,
          );
          expect(find.text('Vault found'), findsOneWidget);
          // Without a name, the product takes the name's place and style.
          final product = find.descendant(
            of: find.byKey(const ValueKey('vault_account_confirmation_card')),
            matching: find.text('Vizor Vault'),
          );
          expect(product, findsOneWidget);
          if (name != null) expect(find.text(name), findsOneWidget);
          expect(
            tester.widget<Text>(name == null ? product : find.text(name)).style,
            AppTypography.headlineSmall.copyWith(
              color: AppThemeData.light.colors.text.homeCard,
            ),
          );
          expect(
            find.text('Zcash testnet'),
            network == 'test' ? findsOneWidget : findsNothing,
          );
          expect(find.text('Zcash mainnet'), findsNothing);
          for (final fact in _facts) {
            expect(find.text(fact), findsOneWidget);
          }
          expect(find.text('public-bridge-fixture'), findsNothing);
          expect(find.text('Birthday route'), findsNothing);
          expect(forwarded, isNull);
          await tester.tap(find.byKey(_continue));
          await tester.pumpAndSettle();
          expect(find.text('Birthday route'), findsOneWidget);
          expect(identical(forwarded, args), isTrue);
          expect(forwarded!.draft.canonicalBytes, [1, 2, 3]);
          expect(forwarded!.initialBirthdayHeight, isNull);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final dark in [false, true]) {
    for (final (label, name, network) in [
      ('no-name', null, 'main'),
      ('name', 'Main', 'main'),
      ('long-testnet', 'Extraordinarily Persistent Cartographer', 'test'),
    ]) {
      testWidgets('fits without scrolling: $label dark=$dark', (tester) async {
        await _mount(
          tester,
          args: _args(network, name),
          onContinue: (_) {},
          size: const Size(_mobile ? 375 : 1080, _mobile ? 812 : 720),
          dark: dark,
        );
        expect(tester.takeException(), isNull);
        expect(_scroll(tester).maxScrollExtent, 0);
        expect(find.byKey(_continue).hitTestable(), findsOneWidget);
        await _capture(tester, '$label-${dark ? 'dark' : 'light'}');
      });
    }

    testWidgets('large text reaches everything dark=$dark', (tester) async {
      await _mount(
        tester,
        args: _args('test', 'Extraordinarily Persistent Cartographer'),
        onContinue: (_) {},
        size: const Size(320, 568),
        textScale: 2,
        dark: dark,
      );
      expect(tester.takeException(), isNull);
      if (_mobile) {
        expect(
          tester.widget<Text>(find.text('Vault found')).style!.fontSize,
          AppTypography.headlineSmall.fontSize,
        );
        // The button stays in place below the scrolling cards.
        expect(find.byKey(_continue).hitTestable(), findsOneWidget);
      }
      await _capture(tester, 'large-top-${dark ? 'dark' : 'light'}');
      for (final text in ['Zcash testnet', ..._facts]) {
        await tester.ensureVisible(find.text(text));
        await tester.pumpAndSettle();
        expect(find.text(text).hitTestable(), findsOneWidget, reason: text);
      }
      await tester.ensureVisible(find.byKey(_continue));
      await tester.pumpAndSettle();
      expect(find.byKey(_continue).hitTestable(), findsOneWidget);
      _scroll(tester).jumpTo(_scroll(tester).maxScrollExtent);
      await tester.pumpAndSettle();
      await _capture(tester, 'large-end-${dark ? 'dark' : 'light'}');
    });
  }

  for (final (language, title, send) in [
    ('ko', 'Vault를 찾았어요', 'Vizor Vault에서만 보낼 수 있어요'),
    ('zh', '已找到 Vault', '仅 Vizor Vault 可以发送'),
  ]) {
    testWidgets('shows its copy in $language', (tester) async {
      await _mount(
        tester,
        args: _args('main', null),
        onContinue: (_) {},
        size: const Size(_mobile ? 375 : 1080, _mobile ? 812 : 720),
        locale: Locale(language),
      );
      expect(tester.takeException(), isNull);
      expect(_shown(title), findsOneWidget);
      expect(_shown(send), findsOneWidget);
      await _capture(tester, language);
    });
  }

  group('Quantum-Safe', () {
    testWidgets('builds without it show no Connected section', (tester) async {
      await _mount(
        tester,
        args: _args('test', null, keys: 2),
        onContinue: (_) {},
      );
      expect(find.byKey(_connected), findsNothing);
      expect(find.text(_publicNote), findsNothing);
    });

    for (final keys in [0, 2]) {
      testWidgets('Connected lists what the QR connects: $keys keys', (
        tester,
      ) async {
        VaultBirthdayArgs? forwarded;
        await _mount(
          tester,
          args: _args('test', null, keys: keys),
          onContinue: (value) => forwarded = value,
          quantumSafeAvailable: true,
        );
        expect(find.text('Connected'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(_connected),
            matching: find.byType(MobileSectionDivider),
          ),
          findsNothing,
        );
        final colors = tester.element(find.byKey(_connected)).colors;
        final icons = tester.widgetList<AppIcon>(
          find.descendant(
            of: find.byType(PoolBadge),
            matching: find.byType(AppIcon),
          ),
        );
        final factColor = tester
            .widget<Text>(find.text('Vizor can see'))
            .style!
            .color;
        expect(factColor, colors.text.accent);
        expect(icons.map((icon) => (icon.name, icon.color)), [
          (
            AppIcons.shieldKeyhole,
            _mobile ? colors.icon.brandCrimson : colors.text.brandCrimson,
          ),
          if (keys > 0)
            (
              AppIcons.postQuantum,
              _mobile ? colors.icon.muted : colors.text.secondary,
            ),
        ]);
        for (final label in ['Shielded', if (keys > 0) 'Quantum-Safe']) {
          expect(tester.widget<Text>(find.text(label)).style!.color, factColor);
        }
        expect(
          find.text('Quantum-Safe'),
          keys > 0 ? findsOneWidget : findsNothing,
        );
        expect(find.text('Post-quantum'), findsNothing);
        expect(find.text('Shielded'), findsOneWidget);
        expect(
          find.text(_publicNote),
          keys > 0 ? findsOneWidget : findsNothing,
        );
        expect(find.text(_laterHint), keys > 0 ? findsNothing : findsOneWidget);
        for (final fact in _facts) {
          expect(find.text(fact), findsOneWidget);
        }
        await tester.ensureVisible(find.byKey(_continue));
        await tester.tap(find.byKey(_continue));
        await tester.pumpAndSettle();
        expect(forwarded, isNotNull);
      });
    }

    testWidgets('Home rescan updates both sets of keys and returns home', (
      tester,
    ) async {
      final opened = <String>[];
      await _mount(
        tester,
        args: _args(
          'test',
          'Main Vault',
          keys: 1,
          addTo: 'existing',
          fromHome: true,
        ),
        onContinue: (_) => fail('An upgrade has no birthday'),
        addKeys: (_, uuid) async => uuid,
        opened: opened,
        quantumSafeAvailable: true,
      );
      expect(find.text('Update Vault keys'), findsOneWidget);
      expect(find.text('Post-quantum shielded keys'), findsOneWidget);
      expect(find.text('Quantum-Safe'), findsOneWidget);
      await _capture(tester, 'home-update');
      await tester.ensureVisible(find.byKey(_continue));
      await tester.tap(find.byKey(_continue));
      await tester.pumpAndSettle();
      expect(find.text('Home route'), findsOneWidget);
    });

    testWidgets(
      'a shielded upgrade opens Receive without promising a public address',
      (tester) async {
        final opened = <String>[];
        await _mount(
          tester,
          args: _args(
            'test',
            'Main Vault',
            addTo: 'existing',
            shieldedOnly: true,
          ),
          onContinue: (_) => fail('An upgrade has no birthday'),
          addKeys: (_, uuid) async => uuid,
          opened: opened,
        );
        expect(find.text('Update Vault keys'), findsOneWidget);
        expect(find.text('Updating'), findsOneWidget);
        expect(find.text('Post-quantum shielded keys'), findsOneWidget);
        expect(
          tester.widget<PoolBadge>(find.byType(PoolBadge)).isShielded,
          isTrue,
        );
        final check = find.descendant(
          of: find.byKey(_connected),
          matching: find.byWidgetPredicate(
            (widget) => widget is AppIcon && widget.name == AppIcons.check,
          ),
        );
        expect(
          tester.widget<AppIcon>(check).color,
          tester.element(find.byKey(_connected)).colors.icon.success,
        );
        final hint = find.text(
          'Updates this account in place so you can receive at your new address and upgrade old funds.',
        );
        expect(
          tester.getTopLeft(hint).dy,
          greaterThan(tester.getBottomLeft(find.byType(MobileSection)).dy),
        );
        expect(
          find.widgetWithText(AppButton, 'Update keys').hitTestable(),
          findsOneWidget,
        );
        expect(find.text('Vault found'), findsNothing);
        expect(find.text('Adding'), findsNothing);
        expect(find.text('Shielded'), findsNothing);
        expect(find.text('Quantum-Safe'), findsNothing);
        expect(find.text(_publicNote), findsNothing);
        expect(find.text(_laterHint), findsNothing);
        await _capture(tester, 'shielded-upgrade');
        await tester.tap(find.byKey(_continue));
        await tester.pumpAndSettle();
        expect(opened, ['existing']);
        expect(find.text('Receive route null'), findsOneWidget);
      },
    );

    for (final (language, title, section, row, hint, action) in [
      (
        'ko',
        'Vault 키 업데이트',
        '업데이트할 항목',
        'Post-quantum 비공개 주소 키',
        '기존 계정을 그대로 업데이트하면 새 주소로 자금을 받고 기존 자금을 업그레이드할 수 있어요.',
        '키 업데이트',
      ),
      (
        'zh',
        '更新 Vault 密钥',
        '将更新',
        'Post-quantum 隐私地址密钥',
        '更新当前账户后，你就可以用新地址收款并升级原有资金。',
        '更新密钥',
      ),
    ]) {
      testWidgets('a shielded upgrade with existing public keys in $language', (
        tester,
      ) async {
        await _mount(
          tester,
          args: _args(
            'test',
            'Main Vault',
            keys: 2,
            addTo: 'existing',
            shieldedOnly: true,
          ),
          onContinue: (_) => fail('An upgrade has no birthday'),
          locale: Locale(language),
          quantumSafeAvailable: true,
        );
        expect(tester.takeException(), isNull);
        for (final text in [title, section, row, hint, action]) {
          expect(_shown(text).hitTestable(), findsOneWidget, reason: text);
        }
        expect(find.byType(PoolBadge), findsOneWidget);
        expect(find.text('Quantum-Safe'), findsNothing);
        await _capture(tester, 'shielded-upgrade-$language');
      });
    }

    testWidgets('adds the keys to the account and lands on Receive', (
      tester,
    ) async {
      final added = <List<int>>[];
      late VaultAccountDraft submitted;
      final opened = <String>[];
      await _mount(
        tester,
        args: _args('test', 'Public Vault account', keys: 2, addTo: 'existing'),
        onContinue: (_) => fail('An account Vizor has needs no birthday'),
        addKeys: (draft, uuid) async {
          expect(uuid, "existing");
          submitted = draft;
          added.add(draft.canonicalBytes.toList());
          return 'existing';
        },
        opened: opened,
      );
      expect(find.text('Add Quantum-Safe'), findsNWidgets(2));
      expect(find.text('Quantum-Safe'), findsOneWidget);
      expect(find.text('Adding'), findsOneWidget);
      expect(find.text(_publicNote), findsOneWidget);
      // Only what is new; the account's shielded side is already in Vizor.
      expect(find.text('Shielded'), findsNothing);
      for (final fact in _facts) {
        expect(find.text(fact), findsNothing);
      }
      await tester.tap(find.byKey(_continue));
      await tester.pumpAndSettle();
      expect(added, [
        [1, 2, 3],
      ]);
      expect(submitted.canonicalBytes, [0, 0, 0]);
      expect(opened, ['existing']);
      expect(find.text('Receive route transparent'), findsOneWidget);
      final router = GoRouter.of(
        tester.element(find.text('Receive route transparent')),
      );
      expect(router.canPop(), isFalse);
    });

    testWidgets('refuses keys that differ and stays put', (tester) async {
      await _mount(
        tester,
        args: _args('test', null, keys: 2, addTo: 'existing'),
        onContinue: (_) {},
        addKeys: (_, _) async => throw 'vault_keys_differ',
      );
      await tester.tap(find.byKey(_continue));
      await tester.pumpAndSettle();
      expect(
        find.text(
          "This QR's Quantum-Safe keys don't match this account in Vizor.",
        ),
        findsOneWidget,
      );
      expect(find.text('Receive route transparent'), findsNothing);
    });

    testWidgets('unrelated errors keep the retry message', (tester) async {
      await _mount(
        tester,
        args: _args('test', null, keys: 2, addTo: 'existing'),
        onContinue: (_) {},
        addKeys: (_, _) async => throw Exception("Networks don't match"),
      );
      await tester.tap(find.byKey(_continue));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not connect this account. Try again.'),
        findsOneWidget,
      );
    });

    for (final dark in [false, true]) {
      for (final (label, keys, addTo) in [
        ('connected', 2, null),
        ('connected-shielded-only', 0, null),
        ('add', 2, 'existing'),
      ]) {
        testWidgets('captures $label dark=$dark', (tester) async {
          await _mount(
            tester,
            args: _args(
              'test',
              'Public Vault account',
              keys: keys,
              addTo: addTo,
            ),
            onContinue: (_) {},
            size: const Size(_mobile ? 375 : 1080, _mobile ? 812 : 720),
            dark: dark,
            quantumSafeAvailable: true,
            addKeys: (_, _) async => 'existing',
          );
          expect(tester.takeException(), isNull);
          await _capture(tester, 'qs-$label-${dark ? 'dark' : 'light'}');
        });
      }
      testWidgets('large text reaches Connected dark=$dark', (tester) async {
        await _mount(
          tester,
          args: _args(
            'test',
            'Extraordinarily Persistent Cartographer',
            keys: 2,
          ),
          onContinue: (_) {},
          size: const Size(320, 568),
          textScale: 2,
          dark: dark,
          quantumSafeAvailable: true,
        );
        expect(tester.takeException(), isNull);
        for (final text in [
          'Connected',
          'Quantum-Safe',
          _publicNote,
          ..._facts,
        ]) {
          await tester.ensureVisible(find.text(text));
          await tester.pumpAndSettle();
          expect(find.text(text).hitTestable(), findsOneWidget, reason: text);
        }
        await tester.ensureVisible(find.text(_publicNote));
        await tester.pumpAndSettle();
        await _capture(tester, 'qs-large-${dark ? 'dark' : 'light'}');
      });
    }
  });

  testWidgets('network change returns to scanning before confirmation', (
    tester,
  ) async {
    var continued = false;
    final container = await _mount(
      tester,
      args: _args('main', null),
      onContinue: (_) => continued = true,
    );
    (container.read(rpcEndpointProvider.notifier) as scan.Network).change(
      'test',
    );
    await tester.pumpAndSettle();
    expect(find.text('Scanner route'), findsOneWidget);
    expect(find.byKey(_continue), findsNothing);
    expect(continued, isFalse);
    expect(tester.takeException(), isNull);
  });
}
