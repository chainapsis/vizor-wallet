import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show AsyncData;
import 'package:zcash_wallet/src/services/wallet_pir/wallet_pir_latency.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/core/theme/app_typography.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/settings/screens/wallet_pir_endpoint_screen.dart';
import 'package:zcash_wallet/src/features/settings/widgets/wallet_pir_server_settings.dart';
import 'package:zcash_wallet/src/providers/wallet_pir_server_provider.dart';
import 'package:zcash_wallet/widgetbook/pir_endpoint_preview.dart';

import '../../support/test_l10n.dart';

final pirEndpointRoute = GoRoute(
  path: WalletPirEndpointScreen.path,
  builder: (_, _) => const WalletPirEndpointScreen(),
);

const _b = 'https://pir.juniper.example';

class _Servers extends PreviewPirServers {
  int probes = 0;
  bool failAfterSave = false;

  @override
  Future<void> selectServer(String baseUrl) async {
    await super.selectServer(baseUrl);
    if (failAfterSave) throw StateError('Installation failed');
  }

  void rejectJuniper() {
    final current = state.requireValue;
    state = AsyncData(
      current.copyWith(
        activeBaseUrl: current.activeBaseUrl,
        samples: {
          ...current.samples,
          _b: const WalletPirPingSample.incompatible(),
        },
      ),
    );
  }

  String? get saved {
    final current = state.requireValue;
    if (current.automatic) return null;
    if (current.customServer != null) {
      return 'custom:${current.customServer!.baseUrl}';
    }
    return current.selectedBaseUrl;
  }
}

/// A network with one fixed server and no signed list.
class _FixedServer extends _Servers {
  @override
  Future<WalletPirServerState> build() async =>
      const WalletPirServerState(source: null, activeBaseUrl: _b);
}

void runPirEndpointTests(Widget Function(List<Override>) app) {
  const mobile = kAppFormFactor == AppFormFactor.mobile;
  final row = find.byKey(const ValueKey('settings_pir_endpoint_row'));
  final update = find.byKey(const ValueKey('wallet_pir_server_update'));

  void expectFooter(WidgetTester tester, Finder button) {
    expect(tester.widget<AppButton>(button).expand, mobile);
    if (mobile) {
      final page = tester.getRect(find.byType(WalletPirEndpointScreen));
      final bounds = tester.getRect(button);
      expect(bounds.left, page.left + kMobilePageMargin);
      expect(bounds.right, page.right - kMobilePageMargin);
    }
  }

  Future<void> open(WidgetTester tester) async {
    await Scrollable.ensureVisible(tester.element(row), alignment: 0.58);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(WalletPirEndpointScreen), findsOneWidget);
  }

  Future<void> start(
    WidgetTester tester,
    _Servers servers, {
    bool enabled = true,
    bool swap = false,
    Future<bool> Function(Uri)? launch,
  }) async {
    await tester.binding.setSurfaceSize(
      mobile ? const Size(390, 844) : const Size(1080, 720),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      app([
        if (launch != null)
          walletPirConfigRepositoryLauncherProvider.overrideWithValue(launch),
        ...servers.overrides(
          enabled: enabled,
          swap: swap,
          onProbe: () => servers.probes++,
        ),
      ]),
    );
    await tester.pumpAndSettle();
    if (mobile) await tester.scrollUntilVisible(row, 300);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('wallet_pir_server_settings_button')),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.text('Automatic')),
      findsOneWidget,
    );
    await open(tester);
  }

  testWidgets('A fixed PIR server shows as current', (tester) async {
    await tester.binding.setSurfaceSize(
      mobile ? const Size(390, 844) : const Size(1080, 720),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(app([..._FixedServer().overrides(enabled: true)]));
    await tester.pumpAndSettle();
    if (mobile) await tester.scrollUntilVisible(row, 300);
    await open(tester);
    expect(find.text('Current: $_b'), findsOneWidget);
  });

  testWidgets('Public Testnet PIR endpoint saves and removes a custom URL', (
    tester,
  ) async {
    final servers = _Servers();
    await tester.binding.setSurfaceSize(
      mobile ? const Size(390, 844) : const Size(1080, 720),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      app([
        ...servers.overrides(enabled: false, onProbe: () => servers.probes++),
        walletPirCustomOnlyProvider.overrideWithValue(true),
      ]),
    );
    await tester.pumpAndSettle();
    if (mobile) await tester.scrollUntilVisible(row, 300);
    await open(tester);
    expect(find.text('Juniper'), findsNothing);
    final input = find.byType(EditableText);
    await tester.enterText(input, 'https://test.example/pir');
    await tester.pumpAndSettle();
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(servers.saved, 'custom:https://test.example/pir');
    await open(tester);
    await tester.enterText(input, '');
    await tester.pumpAndSettle();
    await tester.tap(update);
    await tester.pumpAndSettle();
    expect(servers.saved, isNull);
    expect(servers.probes, 0);
  });

  testWidgets(
    'PIR endpoint keeps GitHub behind the operator menu and preserves the draft',
    (tester) async {
      final servers = _Servers();
      final opened = <Uri>[];
      await start(
        tester,
        servers,
        launch: (uri) async {
          opened.add(uri);
          return opened.length > 1;
        },
      );
      final toggle = find.byKey(const ValueKey('wallet_pir_operators'));
      final link = find.byKey(const ValueKey('wallet_pir_share_server'));
      expect(find.text(testL10n.settingsPirShareServer), findsNothing);
      expect(link, findsNothing);
      expect(
        tester.getTopLeft(toggle).dy,
        greaterThan(tester.getBottomLeft(find.text('Lakeview')).dy),
      );
      await tester.tap(find.text('Juniper'));
      await tester.pumpAndSettle();
      expectFooter(tester, update);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      expect(find.text(testL10n.settingsPirSuggestServer), findsOneWidget);
      expect(find.text(testL10n.settingsPirOpenOnGithub), findsOneWidget);
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(opened, [walletPirConfigRepositoryUri]);
      final heading = tester.widget<Text>(
        find.text(testL10n.settingsPirOperators),
      );
      expect(
        heading.style?.fontSize,
        (mobile ? AppTypography.labelLarge : AppTypography.labelMedium)
            .fontSize,
      );
      for (final label in [
        testL10n.settingsPirOpenOnGithub,
        testL10n.settingsPirConfigOpenFailed,
      ]) {
        expect(
          tester.widget<Text>(find.text(label)).style?.fontSize,
          (mobile ? AppTypography.bodyMedium : AppTypography.bodySmall)
              .fontSize,
        );
      }
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(opened, [
        walletPirConfigRepositoryUri,
        walletPirConfigRepositoryUri,
      ]);
      expect(find.text(testL10n.settingsPirConfigOpenFailed), findsNothing);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(link, findsNothing);
      expect(servers.saved, isNull);
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(servers.saved, _b);
      await open(tester);
      expect(link, findsNothing);
      await tester.tap(find.text('Custom endpoint'));
      await tester.pumpAndSettle();
      expect(toggle, findsNothing);
    },
  );

  testWidgets(
    'PIR endpoint permits retry when installation failed after saving',
    (tester) async {
      final servers = _Servers()..failAfterSave = true;
      await start(tester, servers);
      await tester.tap(find.text('Juniper'));
      await tester.pumpAndSettle();
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(servers.saved, _b);
      expect(find.textContaining("Couldn't change server"), findsOneWidget);
      servers.failAfterSave = false;
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
    },
  );

  testWidgets('PIR endpoint discards a draft after a live protocol rejection', (
    tester,
  ) async {
    final servers = _Servers();
    await start(tester, servers);
    await tester.tap(find.text('Juniper'));
    await tester.pumpAndSettle();
    expect(update, findsOneWidget);
    servers.rejectJuniper();
    await tester.pumpAndSettle();
    expect(update, findsNothing);
    expect(find.textContaining('Incompatible version'), findsNWidgets(2));
    expect(servers.saved, isNull);
  });

  testWidgets(
    'PIR endpoint stages compatible choices, applies and returns to Settings',
    (tester) async {
      final servers = _Servers();
      await start(tester, servers);
      expect(find.textContaining('Incompatible version'), findsOneWidget);
      await tester.tap(find.text('Lakeview'));
      await tester.pumpAndSettle();
      expect(update, findsNothing);
      await tester.tap(find.text('Juniper'));
      await tester.pumpAndSettle();
      expect(servers.saved, isNull);
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(servers.saved, _b);
      expect(
        find.descendant(of: row, matching: find.text('Juniper')),
        findsOneWidget,
      );
      await open(tester);
      await tester.tap(find.text('Automatic'));
      await tester.pumpAndSettle();
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(servers.saved, isNull);
      expect(
        find.descendant(of: row, matching: find.text('Automatic')),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'PIR endpoint validates custom URLs and preserves Custom for a listed URL',
    (tester) async {
      final servers = _Servers();
      await start(tester, servers, enabled: false, swap: true);
      await tester.tap(find.text('Custom endpoint'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), 'http://example.com');
      await tester.pumpAndSettle();
      expect(find.textContaining('Enter an HTTPS'), findsOneWidget);
      expect(update, findsNothing);
      final editor = tester.state<EditableTextState>(find.byType(EditableText));
      await tester.enterText(find.byType(EditableText), _b);
      await tester.pumpAndSettle();
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editor),
      );
      expect(editor.widget.focusNode.hasFocus, isTrue);
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(servers.saved, 'custom:$_b');
      expect(
        find.descendant(of: row, matching: find.text('Custom server')),
        findsOneWidget,
      );
      await open(tester);
      expect(find.text(_b), findsOneWidget);
      expect(update, findsNothing);
    },
  );
  testWidgets(
    'Ironwood can use a chosen endpoint with private queries and swaps off',
    (tester) async {
      final servers = _Servers();
      await start(tester, servers, enabled: false);
      expect(find.text('Juniper'), findsOneWidget);
      await tester.tap(find.text('Juniper'));
      await tester.pumpAndSettle();
      expectFooter(tester, update);
      await tester.tap(update);
      await tester.pumpAndSettle();
      expect(servers.saved, _b);
    },
  );
}
