import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_qr_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/receive/widgets/transparent_receive_selector.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_account_scan_screen.dart'
    show kVaultQuantumSafeScanLocation;
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import '../../fakes/fake_sync_notifier.dart';
import '../../support/app_test_fonts.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import '../../support/vault_ui_capture.dart';

const mobile = kAppFormFactor == AppFormFactor.mobile;
const _pq = 'turegtest1qx8f9d2k7m2pq4vz6wl0n3h5s8t2c7r9y4e6u1a3j5g7b9d2k7m2xa0';
const _longName =
    'Synthetic Vault account with a very long name for narrow screens';
const _legacy = 'tmExampleLegacyReceiver000000000000';

AccountState _accounts(
  String id,
  HardwareSignerKind? signer, {
  bool large = false,
}) => AccountState(
  accounts: [
    for (final key in ['a', 'b'])
      AccountInfo(
        uuid: key,
        name: large ? _longName : 'Account $key',
        order: key == 'a' ? 0 : 1,
        isHardware: signer != null,
        hardwareSignerKind: signer,
        zip32AccountIndex: signer == HardwareSignerKind.vault ? 0 : null,
      ),
  ],
  activeAccountUuid: id,
  activeAddress: 'uregtest1shielded$id',
);

class _Accounts extends AccountNotifier {
  _Accounts(this.signer, this.large);
  final bool large;
  final HardwareSignerKind? signer;
  @override
  AccountState build() => _accounts('a', signer, large: large);
  void activate(String id) => state = AsyncData(_accounts(id, signer));
}

class _ReceiveService implements ReceiveAddressService {
  Completer<String>? renewal;
  @override
  Future<String> renewShieldedAddress({required String accountUuid}) async =>
      renewal?.future ?? 'uregtest1renewed$accountUuid';
  @override
  String? getCachedTransparentAddress(String accountUuid) =>
      '$_legacy$accountUuid';
  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async => 'uregtest1shielded$accountUuid';
  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async => '$_legacy$accountUuid';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Address extends BonsaiReceiveAddressNotifier {
  _Address(super.accountUuid, this.initial);
  final AsyncValue<String> initial;

  @override
  AsyncValue<String> build() => initial;
  void ready() => state = const AsyncData(_pq);
}

Future<GlobalKey> _pumpReceive(
  WidgetTester tester, {
  String network = 'main',
  String language = 'en',
  bool large = false,
  bool light = false,
  bool hasKeys = false,
  bool compact = false,
}) async {
  const signer = HardwareSignerKind.vault;
  final boundary = GlobalKey();
  await loadAppTestFonts();
  tester.view.physicalSize = mobile
      ? large || compact
            ? const Size(320, 568)
            : const Size(393, 852)
      : large || compact
      ? const Size(800, 600)
      : const Size(1120, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    initialLocation: '/receive',
    routes: [
      GoRoute(path: '/home', builder: (_, _) => const SizedBox()),
      GoRoute(
        path: '/receive',
        builder: (_, _) => mobile
            ? MobileReceiveScreen(initialType: ReceiveAddressType.transparent)
            : ReceiveScreen(initialType: ReceiveAddressType.transparent),
      ),
      // Stands in for the Vault account scan.
      GoRoute(
        path: Uri.parse(kVaultQuantumSafeScanLocation).path,
        builder: (_, state) =>
            Text('account scan from ${state.uri.queryParameters['entry']}'),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appBootstrapProvider.overrideWithValue(
          AppBootstrapState(
            initialLocation: '/receive',
            initialAccountState: _accounts('a', signer, large: large),
            initialSyncSnapshot: AppSyncSnapshot.empty,
            network: network,
            rpcEndpointConfig: defaultRpcEndpointConfig(network),
            themeMode: light ? ThemeMode.light : ThemeMode.dark,
            privacyModeEnabled: false,
            isPasswordConfigured: true,
            isUnlocked: true,
            passwordRotationRecoveryFailed: false,
          ),
        ),
        accountProvider.overrideWith(() => _Accounts(signer, large)),
        syncProvider.overrideWith(
          () => FakeSyncNotifier(SyncState(accountUuid: 'a')),
        ),

        postQuantumActiveProvider.overrideWithValue(true),
        bonsaiReceiveAddressProvider.overrideWith2(
          (id) => _Address(
            id,
            hasKeys
                ? const AsyncData(_pq)
                : const AsyncError(
                    VaultQuantumSafeKeyRequired(),
                    StackTrace.empty,
                  ),
          ),
        ),
        receiveAddressServiceProvider.overrideWithValue(_ReceiveService()),
        zecLiveUsdUnitPriceProvider.overrideWithValue(70),
      ],
      child: RepaintBoundary(
        key: boundary,
        child: MaterialApp.router(
          routerConfig: router,
          debugShowCheckedModeBanner: false,
          locale: Locale(language),
          supportedLocales: appSupportedLocales(),
          localizationsDelegates: appLocalizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
            child: AppTheme(
              data: light ? AppThemeData.light : AppThemeData.dark,
              child: LocaleTypography(child: child!),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));

  return boundary;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  const layout = mobile ? 'mobile' : 'desktop';
  final copy = mobile
      ? find.byKey(const ValueKey('mobile_receive_copy'))
      : find.descendant(
          of: find.byKey(const ValueKey('receive_copy_address_button')),
          matching: find.byType(AppButton),
        );
  final options = find.byKey(const ValueKey('receive_options'));
  Finder accountLabel(String name) => find.descendant(
    of: find.byKey(const ValueKey('receive_details_slot')),
    matching: find.text(name),
  );
  final open = find.byKey(const ValueKey('vault_open_camera'));
  void expectMissing(WidgetTester tester) {
    expect(copy, findsNothing);
    expect(tester.widget<AppButton>(options).onPressed, isNull);
    expect(find.byType(ReceiveAddressLine), findsNothing);
  }

  // Desktop actions hug their labels at one center; mobile fills the slot.
  void expectCopyInSlot(WidgetTester tester, Rect slot) {
    final rect = tester.getRect(copy);
    if (mobile) {
      expect(rect, slot);
      return;
    }
    expect(rect.center, offsetMoreOrLessEquals(slot.center, epsilon: 0.1));
    expect(rect.height, slot.height);
    expect(rect.width, lessThan(slot.width));
  }

  Future<void> openCamera(WidgetTester tester) async {
    await tester.ensureVisible(open);
    await _settle(tester);
    await tester.tap(open);
    await _settle(tester);
  }

  for (final compact in [false, true]) {
    testWidgets('Share becomes Copy in the same place, compact=$compact', (
      tester,
    ) async {
      final boundary = await _pumpReceive(tester, compact: compact);
      final scan = find.byKey(
        const ValueKey('receive_quantum_safe_vault_key_scan'),
      );
      final slot = tester.getRect(scan);
      expect(scan.hitTestable(), findsOneWidget);
      expectMissing(tester);
      if (compact) {
        await saveVaultUiCapture(
          tester,
          find.byKey(boundary),
          '$layout-compact',
          pixelRatio: 1.5,
          settle: false,
        );
        final top = tester
            .getTopLeft(find.byType(TransparentReceiveSelector))
            .dy;
        await tester.ensureVisible(accountLabel('Account a'));
        await _settle(tester);
        expect(
          tester.getTopLeft(find.byType(TransparentReceiveSelector)).dy,
          lessThan(top),
        );
        expect(tester.getRect(scan), slot);
      }
      final container = ProviderScope.containerOf(
        tester.element(scan),
        listen: false,
      );
      (container.read(bonsaiReceiveAddressProvider('a').notifier) as _Address)
          .ready();
      await _settle(tester);
      expect(scan, findsNothing);
      expect(copy.hitTestable(), findsOneWidget);
      expectCopyInSlot(tester, slot);
      expect(tester.widget<AppButton>(options).onPressed, isNotNull);
      expect(
        tester
            .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
            .address,
        _pq,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  if (!mobile) {
    testWidgets('changing accounts invalidates the open Vault instructions', (
      tester,
    ) async {
      await _pumpReceive(tester);
      final scan = find.byKey(
        const ValueKey('receive_quantum_safe_vault_key_scan'),
      );
      final container = ProviderScope.containerOf(
        tester.element(scan),
        listen: false,
      );
      await tester.tap(scan);
      await _settle(tester);
      (container.read(accountProvider.notifier) as _Accounts).activate('b');
      await _settle(tester);
      await openCamera(tester);
      expect(find.text('account scan from receive'), findsNothing);
      expect(accountLabel('Account b'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  if (!mobile) {
    for (final language in ['ko', 'zh']) {
      testWidgets('$language Share and Copy share the minimum width', (
        tester,
      ) async {
        await _pumpReceive(tester, language: language);
        final scan = find.byKey(
          const ValueKey('receive_quantum_safe_vault_key_scan'),
        );
        final share = tester.getRect(scan);
        expect(share.size, const Size(140, 36));
        final container = ProviderScope.containerOf(
          tester.element(scan),
          listen: false,
        );
        (container.read(bonsaiReceiveAddressProvider('a').notifier) as _Address)
            .ready();
        await _settle(tester);
        expect(tester.getRect(copy), share);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  for (final language in ['en', 'ko', 'zh']) {
    testWidgets('large $language ready address keeps Copy reachable', (
      tester,
    ) async {
      await _pumpReceive(
        tester,
        language: language,
        large: true,
        hasKeys: true,
      );
      expect(copy.hitTestable(), findsOneWidget);
      final slot = tester.getRect(copy);
      await tester.ensureVisible(find.byType(ReceiveAddressLine));
      await _settle(tester);
      expect(tester.getRect(copy), slot);
      expect(options.hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final light in [false, true]) {
      testWidgets(
        'Vault scan remains reachable at 200% in $language light=$light',
        (tester) async {
          final boundary = await _pumpReceive(
            tester,
            language: language,
            large: true,
            light: light,
          );
          final scan = find.byKey(
            const ValueKey('receive_quantum_safe_vault_key_scan'),
          );
          expect(
            Localizations.localeOf(tester.element(scan)),
            Locale(language),
          );
          expect(scan.hitTestable(), findsOneWidget);
          final label = find.text(
            tester.element(scan).l10n.receiveVaultShareKeys,
          );
          expect(
            tester.getRect(scan).contains(tester.getCenter(label)),
            isTrue,
          );
          expect(
            tester.getSize(label).height,
            lessThanOrEqualTo(tester.getSize(scan).height),
          );
          expect(
            tester.widget<Text>(accountLabel(_longName)).overflow,
            TextOverflow.ellipsis,
          );
          final theme = light ? 'light' : 'dark';
          await saveVaultUiCapture(
            tester,
            find.byKey(boundary),
            '$layout-$language-$theme-scan',
            pixelRatio: 1.5,
            settle: false,
          );
          expectMissing(tester);
          final slot = tester.getRect(scan);
          await tester.ensureVisible(accountLabel(_longName));
          await _settle(tester);
          expect(tester.getRect(scan), slot);
          await tester.tap(scan);
          await _settle(tester);
          await openCamera(tester);
          expect(find.text('account scan from receive'), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
  testWidgets('Vault QR, copy and share use the selected receiver', (
    tester,
  ) async {
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger = tester.binding.defaultBinaryMessenger;
    final shared = <String>[], copied = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      shared.add(call.arguments['text'] as String);
      return 'shared';
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add(call.arguments['text'] as String);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final boundary = await _pumpReceive(tester, hasKeys: true);
    for (final address in [_pq, '${_legacy}a']) {
      final pq = address == _pq;
      if (!pq) await tester.tap(find.text('Legacy'));
      await _settle(tester);
      expect(
        find.byKey(const ValueKey('receive_quantum_safe_vault_key_scan')),
        findsNothing,
      );
      expect(
        tester
            .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
            .address,
        address,
      );
      final surface = find.byWidgetPredicate(
        (w) =>
            w is ReceiveQrSurface &&
            w.address == address &&
            w.quantumSafe == pq,
      );
      expect(surface, findsOneWidget);
      expect(tester.widget<ReceiveQrSurface>(surface).scanOptimized, isTrue);
      final bitmap = find.descendant(
        of: surface,
        matching: find.byType(RawImage),
      );
      // Badge decoding and QR rasterization run outside the fake test clock.
      for (var i = 0; i < 100 && bitmap.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(bitmap, findsOneWidget);
      await saveVaultUiCapture(
        tester,
        find.byKey(boundary),
        pq ? '$layout-pq' : '$layout-legacy',
        pixelRatio: 1.5,
        settle: false,
      );
      await tester.tap(copy);
      await _settle(tester);
      expect(copied.last, address);
      await tester.tap(options);
      await _settle(tester);
      if (mobile) {
        await tester.tap(find.byKey(const ValueKey('receive_share_button')));
        await _settle(tester);
        await _settle(tester);
        expect(shared.last, address);
      } else {
        expect(
          find.text(
            pq ? 'About post-quantum vault' : 'About Transparent address',
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey('receive_share_address_button')),
        );
        await _settle(tester);
        expect(shared.last, address);
        await tester.tap(options);
        await _settle(tester);
        await tester.tap(find.byKey(const ValueKey('receive_request_button')));
        await _settle(tester);
        expect(
          find.byKey(const ValueKey('receive_request_modal')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('request_modal_close')));
        await _settle(tester);
      }
    }
    await tester.tap(
      find.byKey(const ValueKey('receive_address_type_tab_shielded')),
    );
    await _settle(tester);
    final shielded = tester
        .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
        .address;
    expect(shielded, 'uregtest1shieldeda');
    await saveVaultUiCapture(
      tester,
      find.byKey(boundary),
      '$layout-shielded',
      pixelRatio: 1.5,
      settle: false,
    );
    await tester.tap(copy);
    await _settle(tester);
    expect(copied.last, shielded);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final network in ['test', 'main']) {
    testWidgets('Vault opens account QR scan from Receive on $network', (
      tester,
    ) async {
      final boundary = await _pumpReceive(tester, network: network);
      final scan = find.byKey(
        const ValueKey('receive_quantum_safe_vault_key_scan'),
      );
      if (network == 'main') {
        await saveVaultUiCapture(
          tester,
          find.byKey(boundary),
          pixelRatio: 1.5,
          settle: false,
          mobile ? 'mobile' : 'desktop',
        );
      }
      expect(find.byType(TransparentReceiveSelector), findsOneWidget);
      expect(find.text('Set up your address'), findsOneWidget);
      final placeholder = find.byKey(
        const ValueKey('receive_hardware_placeholder'),
      );
      expect(
        find.ancestor(of: placeholder, matching: find.byType(ReceiveQrCard)),
        findsOneWidget,
      );
      expect(find.byType(ReceiveAddressLine), findsNothing);
      expectMissing(tester);
      final tabs = find.byType(TransparentReceiveSelector);
      final frame = tester.getRect(tabs);
      final tabRow = tester.getRect(
        find.byKey(const ValueKey('receive_transparent_kind_tabs')),
      );
      final label = find.text('Share public key');
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      expect(
        paragraph
            .getBoxesForSelection(
              TextSelection(
                baseOffset: 0,
                extentOffset: paragraph.text.toPlainText().length,
              ),
            )
            .map((box) => box.top)
            .toSet()
            .length,
        1,
      );
      expect(tester.getSemantics(scan).hint, 'Scan account QR');
      final surface = find.ancestor(
        of: placeholder,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Container &&
              widget.decoration ==
                  BoxDecoration(
                    color: tester.element(scan).colors.surface.card,
                    borderRadius: BorderRadius.circular(32),
                  ),
        ),
      );
      expect(
        tester.getRect(surface),
        Rect.fromLTRB(frame.left, tabRow.bottom, frame.right, frame.bottom),
      );
      final slot = tester.getRect(scan);
      expect(slot.top, greaterThan(frame.bottom));
      expect(
        tester.getTopLeft(accountLabel('Account a')).dy,
        greaterThan(frame.bottom),
      );
      await tester.tap(find.text('Legacy'));
      await _settle(tester);
      expect(scan, findsNothing);
      expectCopyInSlot(tester, slot);
      expect(
        tester
            .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
            .address,
        '${_legacy}a',
      );
      await tester.tap(
        find.byKey(const ValueKey('receive_transparent_kind_quantum_safe')),
      );
      await _settle(tester);
      expect(scan.hitTestable(), findsOneWidget);
      await tester.tap(scan);
      await _settle(tester);
      if (!mobile) {
        expect(find.text('Share a public key'), findsOneWidget);
        expect(find.text('account scan from receive'), findsNothing);
        if (network == 'main') {
          await saveVaultUiCapture(
            tester,
            find.byKey(boundary),
            'desktop-request',
            pixelRatio: 1.5,
            settle: false,
          );
        }
        await tester.tap(find.text('Cancel'));
        await _settle(tester);
        expect(scan.hitTestable(), findsOneWidget);
        await tester.tap(scan);
        await _settle(tester);
      }
      await openCamera(tester);
      expect(find.text('account scan from receive'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
