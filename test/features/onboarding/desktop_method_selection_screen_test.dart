import 'dart:ui' show SemanticsAction, Size;

import 'package:flutter/material.dart' show MaterialApp, ThemeMode;
import 'package:flutter/widgets.dart'
    show RepaintBoundary, Text, ValueKey, Widget;
import '../../support/vault_ui_capture.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/onboarding/import/desktop_hardware_selection_screen.dart';
import 'package:zcash_wallet/src/features/onboarding/import/desktop_import_method_selection_screen.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final screen in [
    (
      location: '/import/method',
      labels: {
        'desktop_import_secret_passphrase_card':
            'Import secret passphrase\nVizor or any other Zcash wallet',
        'desktop_import_vault_card':
            'Connect Vizor Vault\nKeys stay on another phone.',
        'desktop_import_hardware_card':
            'Connect hardware wallet\nLedger or Keystone wallet',
      },
    ),
    (
      location: '/import/hardware',
      labels: {
        'desktop_hardware_keystone_card':
            'Connect Keystone\nImport from Keystone wallet',
        'desktop_hardware_ledger_card':
            'Connect Ledger\nImport from Ledger wallet',
      },
    ),
  ]) {
    testWidgets('${screen.location} announces each card label once', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
      final semantics = tester.ensureSemantics();
      try {
        await _setDesktopViewport(tester);
        await tester.pumpWidget(
          _harness(
            initialLocation: screen.location,
            capability: const LedgerCapability.supported(),
          ),
        );
        await tester.pumpAndSettle();
        for (final card in screen.labels.entries) {
          final node = tester.getSemantics(find.byKey(ValueKey(card.key)));
          final data = node.getSemanticsData();
          expect(data.label, card.value);
          expect(node.flagsCollection.isButton, isTrue);
          expect(data.hasAction(SemanticsAction.tap), isTrue);
        }
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('Vault import picker layout', (tester) async {
    SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
    await loadFigmaCompareFonts();
    await _setDesktopViewport(tester);
    const boundary = ValueKey('desktop-picker');
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: _harness(
          initialLocation: '/import/method',
          capability: const LedgerCapability.supported(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Import secret passphrase'), findsOneWidget);
    await saveVaultUiCapture(tester, find.byKey(boundary), 'desktop-picker');
    await tester.tap(
      find.byKey(const ValueKey('desktop_import_hardware_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connect Keystone'), findsOneWidget);
    await saveVaultUiCapture(tester, find.byKey(boundary), 'desktop-hardware');
  });

  testWidgets('desktop import picker renders supported methods', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        initialLocation: '/import/method',
        capability: const LedgerCapability.supported(),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('desktop_import_vault_card')),
      findsNothing,
    );
    expect(find.text('Import Account\nto Vizor'), findsOneWidget);
    expect(find.text('Select the method you want.'), findsOneWidget);
    expect(find.text('Import secret passphrase'), findsOneWidget);
    expect(find.text('Vizor or any other Zcash wallet'), findsOneWidget);
    expect(find.text('Connect hardware wallet'), findsOneWidget);
    expect(find.text('Ledger or Keystone wallet'), findsOneWidget);
    expect(find.text('Link Vizor Desktop'), findsNothing);
    expect(find.text('Cancel'), findsOneWidget);

    final background = find.byKey(
      const ValueKey('desktop_method_selection_background'),
    );
    expect(tester.getTopLeft(background), const Offset(-264, 0));
    expect(tester.getSize(background), const Size(1344, 520));

    expect(
      tester.getSize(
        find.byKey(const ValueKey('desktop_import_secret_passphrase_card')),
      ),
      const Size(396, 80),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('desktop_import_hardware_card')),
      ),
      const Size(396, 80),
    );
  });

  testWidgets('desktop import picker routes each supported action', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        initialLocation: '/import/method',
        capability: const LedgerCapability.supported(),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('desktop_import_secret_passphrase_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('secret phrase destination'), findsOneWidget);

    final router = GoRouter.of(
      tester.element(find.text('secret phrase destination')),
    );
    router.go('/import/method');
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('desktop_import_hardware_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connect\nHardware Wallet'), findsOneWidget);
  });

  testWidgets('desktop import picker honors its cancel destination', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        initialLocation: '/import/method?from=add-account',
        capability: const LedgerCapability.supported(),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('desktop_import_hardware_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connect\nHardware Wallet'), findsOneWidget);

    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Import Account\nto Vizor'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('add account destination'), findsOneWidget);
  });

  testWidgets('regtest import skips Vault and keeps hardware', (tester) async {
    SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        initialLocation: '/import/method',
        capability: const LedgerCapability.supported(),
        network: 'regtest',
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desktop_import_vault_card')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('desktop_import_hardware_card')),
      findsOneWidget,
    );
  });

  testWidgets(
    'desktop import picker exposes Vizor Vault on both public networks and '
    'preserves its import-method return entry',
    (tester) async {
      SharedPreferences.setMockInitialValues({'vizor_vault_beta': true});
      await _setDesktopViewport(tester);
      await tester.pumpWidget(
        _harness(
          initialLocation: '/import/method?from=add-account',
          capability: const LedgerCapability.supported(),
          network: 'test',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Connect Vizor Vault'), findsOneWidget);
      expect(find.text('Keys stay on another phone.'), findsOneWidget);
      final passphrase = find.byKey(
        const ValueKey('desktop_import_secret_passphrase_card'),
      );
      final vault = find.byKey(const ValueKey('desktop_import_vault_card'));
      final hardware = find.byKey(
        const ValueKey('desktop_import_hardware_card'),
      );
      expect(
        tester.getBottomLeft(passphrase).dy,
        lessThan(tester.getTopLeft(vault).dy),
      );
      expect(
        tester.getBottomLeft(vault).dy,
        lessThan(tester.getTopLeft(hardware).dy),
      );
      await tester.tap(vault);
      await tester.pumpAndSettle();
      final destination = GoRouterState.of(
        tester.element(find.text('vault destination')),
      ).uri;
      expect(destination.path, '/onboarding/vault/intro');
      expect(destination.queryParameters['entry'], 'import-method');
      expect(destination.queryParameters['from'], 'add-account');

      await tester.pumpWidget(
        _harness(
          initialLocation: '/import/method',
          capability: const LedgerCapability.supported(),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('desktop_import_vault_card')),
        findsOneWidget,
      );
    },
  );

  testWidgets('desktop hardware picker routes supported devices', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        initialLocation: '/import/hardware',
        capability: const LedgerCapability.supported(),
      ),
    );

    expect(find.text('Connect\nHardware Wallet'), findsOneWidget);
    expect(find.text('Select your hardware wallet.'), findsOneWidget);
    expect(find.text('Connect Keystone'), findsOneWidget);
    expect(find.text('Import from Keystone wallet'), findsOneWidget);
    expect(find.text('Connect Ledger'), findsOneWidget);
    expect(find.text('Import from Ledger wallet'), findsOneWidget);
    expect(find.text('Back'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('desktop_hardware_keystone_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('keystone destination'), findsOneWidget);

    final router = GoRouter.of(
      tester.element(find.text('keystone destination')),
    );
    router.go('/import/hardware');
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('desktop_hardware_ledger_card')),
    );
    await tester.pumpAndSettle();
    expect(find.text('ledger destination'), findsOneWidget);
  });

  testWidgets('desktop hardware picker hides unsupported Ledger', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        initialLocation: '/import/hardware',
        capability: const LedgerCapability.unsupported('test'),
      ),
    );

    expect(find.text('Connect Keystone'), findsOneWidget);
    expect(find.text('Connect Ledger'), findsNothing);

    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Import Account\nto Vizor'), findsOneWidget);
  });

  testWidgets('desktop hardware picker keeps only device entries', (
    tester,
  ) async {
    await _setDesktopViewport(tester);
    await tester.pumpWidget(
      _harness(
        initialLocation: '/import/hardware?from=gift',
        capability: const LedgerCapability.supported(),
        network: 'test',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connect Vizor Vault'), findsNothing);
    expect(find.text('Connect Keystone'), findsOneWidget);
    expect(find.text('Connect Ledger'), findsOneWidget);
  });
}

Future<void> _setDesktopViewport(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1080, 720));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

Widget _harness({
  required String initialLocation,
  required LedgerCapability capability,
  String network = 'main',
}) {
  final router = GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(path: '/welcome', builder: (_, _) => const Text('welcome')),
      GoRoute(
        path: '/add-account',
        builder: (_, _) => const Text('add account destination'),
      ),
      GoRoute(
        path: '/import/method',
        builder: (_, state) {
          final fromAddAccount =
              state.uri.queryParameters['from'] == 'add-account';
          return DesktopImportMethodSelectionScreen(
            cancelRoute: fromAddAccount ? '/add-account' : '/welcome',
            hardwareRoute: fromAddAccount
                ? '/import/hardware?from=add-account'
                : '/import/hardware',
          );
        },
      ),
      GoRoute(
        path: '/import',
        builder: (_, _) => const Text('secret phrase destination'),
      ),
      GoRoute(
        path: '/import/hardware',
        builder: (_, state) {
          final from = state.uri.queryParameters['from'];
          return DesktopHardwareSelectionScreen(
            deviceBackRoute: state.uri.toString(),
            backRoute: from == null
                ? '/import/method'
                : '/import/method?from=$from',
          );
        },
      ),
      GoRoute(
        path: '/onboarding/keystone',
        builder: (_, _) => const Text('keystone destination'),
      ),
      GoRoute(
        path: '/onboarding/ledger',
        builder: (_, _) => const Text('ledger destination'),
      ),
      GoRoute(
        path: '/onboarding/vault/intro',
        builder: (_, _) => const Text('vault destination'),
      ),
    ],
  );
  addTearDown(router.dispose);

  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrap(network)),
      ledgerStaticCapabilityProvider.overrideWithValue(capability),
    ],
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    ),
  );
}

AppBootstrapState _bootstrap(String network) => AppBootstrapState(
  initialLocation: '/welcome',
  initialAccountState: AccountState(),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: network,
  rpcEndpointConfig: defaultRpcEndpointConfig(network),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: false,
  isUnlocked: false,
  passwordRotationRecoveryFailed: false,
);
