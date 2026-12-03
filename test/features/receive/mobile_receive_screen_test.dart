@Tags(['mobile'])
library;

import 'package:zcash_wallet/src/core/sharing/nearby_sharing_content.dart';

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/mobile/mobile_top_nav.dart';
import 'package:zcash_wallet/src/core/profile_pictures.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/mobile_memo_sheet.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_request_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/services/request_qr_export.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/receive/widgets/request/request_qr_surface.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import '../../support/test_l10n.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../fixtures/orchard_receive_address.dart';
import 'receive_qr_bitmap_cases.dart';

const _shielded = 'u1tvg2412a23kshieldedaddressk64123hhq6d';
const _transparent = 't1aWwWwqk3jYGkZc7nLGuTvuM8hDywMZCo';
const _freshTransparent = 't1freshWwqk3jYGkZc7nLGuTvuM8hDywMZCo';

const _accountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Account Name',
      order: 0,
      profilePictureId: kDefaultProfilePictureId,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: _shielded,
);

class _SwitchableAccounts extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => _accountState;
  void selectSecond() => state = const AsyncData(
    AccountState(
      accounts: [AccountInfo(uuid: 'account-2', name: 'Second', order: 1)],
      activeAccountUuid: 'account-2',
      activeAddress: 'u1secondaccountaddress',
    ),
  );
}

const _keystoneAccountState = AccountState(
  accounts: [
    AccountInfo(
      uuid: 'account-1',
      name: 'Keystone Vault',
      order: 0,
      isHardware: true,
      hardwareSignerKind: HardwareSignerKind.keystone,
    ),
  ],
  activeAccountUuid: 'account-1',
  activeAddress: _shielded,
);

AppBootstrapState _bootstrap(AccountState accountState) => AppBootstrapState(
  initialLocation: '/receive',
  initialAccountState: accountState,
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.dark,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

class _FakeReceiveAddressService implements ReceiveAddressService {
  var renewals = 0;
  Completer<String>? pendingRenewal;
  var transparentLoads = 0;
  var transparentAddress = _transparent;

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async => currentShieldedAddress ?? _shielded;

  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async {
    transparentLoads++;
    return transparentAddress;
  }

  @override
  Future<String> renewShieldedAddress({required String accountUuid}) async {
    renewals++;
    return pendingRenewal == null
        ? orchardReceiveAddress
        : await pendingRenewal!.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The QR placeholder spinner animates indefinitely, so pumpAndSettle
/// would time out; settle with bounded pumps instead.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _pumpReceive(
  WidgetTester tester,
  _FakeReceiveAddressService service, {
  List<Override> extraOverrides = const [],
  AccountState accountState = _accountState,
}) async {
  // The test-only Ahem font renders every glyph as a full-width square,
  // so the longest share label needs ~520px here; real fonts fit a
  // 393pt phone comfortably.
  tester.view.physicalSize = const Size(520, 932);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _app(service, extraOverrides: extraOverrides, accountState: accountState),
  );
  await _settle(tester);
}

Widget _app(
  _FakeReceiveAddressService service, {
  List<Override> extraOverrides = const [],
  AccountState accountState = _accountState,
}) {
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(_bootstrap(accountState)),
      syncProvider.overrideWith(() => FakeSyncNotifier(SyncState())),
      receiveAddressServiceProvider.overrideWithValue(service),
      ...extraOverrides,
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, child) => AppTheme(data: AppThemeData.dark, child: child!),
      routerConfig: GoRouter(
        initialLocation: '/receive',
        routes: [
          GoRoute(
            path: '/receive',
            builder: (_, _) => const MobileReceiveScreen(),
          ),
          GoRoute(
            path: kReceiveRequestPath,
            builder: (_, state) =>
                MobileReceiveRequestScreen.fromRouteExtra(state.extra),
          ),
        ],
      ),
    ),
  );
}

/// A price the test can move after the request was created.
class _PriceNotifier extends Notifier<double?> {
  @override
  double? build() => 70;

  void set(double? value) => state = value;
}

final _priceProvider = NotifierProvider<_PriceNotifier, double?>(
  _PriceNotifier.new,
);

void main() {
  registerReceiveQrBitmapTests();
  testWidgets('shows the shielded pool by default with share and copy', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    expect(find.text('Receive ZEC'), findsOneWidget);
    expect(find.text('Account Name'), findsOneWidget);
    expect(find.text('Request ZEC'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy shielded address'), findsOneWidget);
    // Compact address line: leading 13 chars visible.
    expect(
      find.textContaining(_shielded.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(tester.getSize(find.byType(MobileTopNav)), const Size(520, 74));
    final shieldedTab = tester.widget<Text>(find.text('Shielded'));
    expect(shieldedTab.style?.fontSize, 16);
    expect(shieldedTab.style?.height, 17 / 16);
    expect(shieldedTab.style?.fontWeight, FontWeight.w500);
    expect(
      tester.getSize(find.byKey(const ValueKey('receive_address_type_tabs'))),
      const Size(320, 44),
    );
    expect(
      tester.getSize(
        find.descendant(
          of: find.byKey(const ValueKey('mobile_receive_qr_shielded')),
          matching: find.byType(ReceiveQrSurface),
        ),
      ),
      const Size(260, 276),
    );
    expect(tester.getSize(find.byType(ReceiveRenewButton)), const Size(48, 48));
    // Copy and request each span the QR card's width; share is in the nav.
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_receive_copy'))),
      const Size(260, 50),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_receive_share'))),
      const Size(44, 44),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('mobile_receive_request'))),
      const Size(260, 50),
    );
    final helpIcon = tester.widget<AppIcon>(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_receive_address_summary')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is AppIcon &&
              widget.name == AppIcons.help &&
              widget.semanticLabel == 'About this address type',
        ),
      ),
    );
    expect(helpIcon.color, AppThemeData.dark.colors.icon.muted);
  });

  testWidgets('the address hands over with the cards, never doubled', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    final line = find.byType(ReceiveAddressLine);
    double opacity() => tester
        .widget<Opacity>(
          find.ancestor(of: line, matching: find.byType(Opacity)).first,
        )
        .opacity;
    Finder lineFor(String pool) =>
        find.byKey(ValueKey('mobile_receive_address_line_$pool'));

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    // Early in the switch the shielded address is fading out with the cards.
    await tester.pump(const Duration(milliseconds: 33));
    expect(line, findsOneWidget);
    expect(lineFor('shielded'), findsOneWidget);
    expect(opacity(), inExclusiveRange(0, 0.5));
    // Then the transparent address fades in as the cards settle.
    await tester.pump(const Duration(milliseconds: 33));
    expect(line, findsOneWidget);
    expect(lineFor('transparent'), findsOneWidget);
    expect(opacity(), inExclusiveRange(0.2, 0.9));

    await _settle(tester);
    expect(line, findsOneWidget);
    expect(lineFor('transparent'), findsOneWidget);
    expect(opacity(), 1);
  });

  testWidgets('switching to transparent swaps labels and address', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.text('Transparent'));
    await _settle(tester);

    expect(find.text('Request ZEC'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);
    expect(
      find.textContaining(_transparent.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ReceiveAddressLine>(
            find.byKey(
              const ValueKey('mobile_receive_address_line_transparent'),
            ),
          )
          .scaleToFit,
      isTrue,
    );
    final shareIcon = tester.widget<AppIcon>(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.share,
      ),
    );
    // The nav's share icon matches the back chevron opposite it.
    expect(shareIcon.size, 24);
    final copyIcon = tester.widget<AppIcon>(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.copy,
      ),
    );
    expect(copyIcon.size, 20);
    for (final label in ['Copy address', 'Request ZEC']) {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(label), matching: find.byType(RichText)),
      );
      expect(paragraph.text.style?.fontSize, AppTypography.labelLarge.fontSize);
    }
  });

  testWidgets('slides the codes apart and out past the content edge', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    expect(
      tester.widget<PageView>(find.byType(PageView)).clipBehavior,
      Clip.none,
    );
    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    Rect card(String pool) => tester.getRect(
      find.descendant(
        of: find.byKey(
          ValueKey('mobile_receive_qr_$pool'),
          skipOffstage: false,
        ),
        matching: find.byType(ReceiveQrSurface, skipOffstage: false),
      ),
    );
    final shielded = card('shielded');
    final transparent = card('transparent');
    expect(shielded.right, lessThan(transparent.left));
    expect(transparent.left - shielded.right, greaterThan(AppSpacing.md));

    await _settle(tester);
    expect(card('transparent').center.dx, moreOrLessEquals(260, epsilon: 1));
  });

  testWidgets('updates hidden transparent address after sync completes', (
    tester,
  ) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    expect(
      find.textContaining(_shielded.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(service.transparentLoads, 1);

    service.transparentAddress = _freshTransparent;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        lastSyncCompletedAt: DateTime.utc(2026, 6, 24, 12),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentLoads, 2);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);

    expect(
      find.textContaining(
        _freshTransparent.substring(0, 13),
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);
  });

  testWidgets('updates hidden transparent address after sync fails', (
    tester,
  ) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    expect(
      find.textContaining(_shielded.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(service.transparentLoads, 1);

    service.transparentAddress = _freshTransparent;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        lastSyncFailedAt: DateTime.utc(2026, 6, 24, 12),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentLoads, 2);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);

    expect(
      find.textContaining(
        _freshTransparent.substring(0, 13),
        findRichText: true,
      ),
      findsOneWidget,
    );
  });

  testWidgets('updates hidden transparent address after sync stops', (
    tester,
  ) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    expect(
      find.textContaining(_shielded.substring(0, 13), findRichText: true),
      findsOneWidget,
    );
    expect(service.transparentLoads, 1);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MobileReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        isSyncing: true,
      ),
    );
    await tester.pump();

    service.transparentAddress = _freshTransparent;
    syncNotifier.emit(
      SyncState(
        accountUuid: _accountState.activeAccountUuid,
        hasAccountScopedData: true,
        isSyncing: false,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentLoads, 2);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);

    expect(
      find.textContaining(
        _freshTransparent.substring(0, 13),
        findRichText: true,
      ),
      findsOneWidget,
    );
  });

  testWidgets('swipes between shielded and transparent receive codes', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.drag(
      find.byKey(const ValueKey('mobile_receive_qr_pager')),
      const Offset(-320, 0),
    );
    await _settle(tester);

    expect(find.text('Request ZEC'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);

    await tester.drag(
      find.byKey(const ValueKey('mobile_receive_qr_pager')),
      const Offset(320, 0),
    );
    await _settle(tester);

    expect(find.text('Request ZEC'), findsOneWidget);
    expect(find.bySemanticsLabel('Copy shielded address'), findsOneWidget);
  });

  testWidgets('the pool chip follows the pager mid-swipe', (tester) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    final chip = find.byKey(
      const ValueKey('receive_address_type_tabs_indicator'),
    );
    final start = tester.getRect(chip).left;
    // Labels are recoloured by the chip's position rather than per tab.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('receive_address_type_tabs')),
        matching: find.byType(ShaderMask),
      ),
      findsOneWidget,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('mobile_receive_qr_pager'))),
    );
    await gesture.moveBy(const Offset(-40, 0));
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    final midway = tester.getRect(chip).left;

    await gesture.moveBy(const Offset(-200, 0));
    await gesture.up();
    await _settle(tester);
    final end = tester.getRect(chip).left;

    expect(midway, greaterThan(start + 1));
    expect(midway, lessThan(end - 1));
    expect(find.bySemanticsLabel('Copy transparent address'), findsOneWidget);
  });

  testWidgets('draws a scan-first QR for Keystone accounts', (tester) async {
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      accountState: _keystoneAccountState,
    );

    expect(
      tester
          .widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface))
          .scanOptimized,
      isTrue,
    );
  });

  testWidgets('keeps the dot QR for software accounts', (tester) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    expect(
      tester
          .widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface))
          .scanOptimized,
      isFalse,
    );
  });

  testWidgets(
    'late renewal cannot replace the newly selected account address',
    (tester) async {
      final service = _FakeReceiveAddressService()
        ..pendingRenewal = Completer<String>();
      await tester.pumpWidget(
        _app(
          service,
          extraOverrides: [
            accountProvider.overrideWith(_SwitchableAccounts.new),
          ],
        ),
      );
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Generate new shielded address'));
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MobileReceiveScreen)),
      );
      (container.read(accountProvider.notifier) as _SwitchableAccounts)
          .selectSecond();
      await _settle(tester);
      service.pendingRenewal!.complete(orchardReceiveAddress);
      await _settle(tester);
      expect(
        tester.widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface)).address,
        'u1secondaccountaddress',
      );
    },
  );

  testWidgets('Request navigation carries the address owner across mounting', (
    tester,
  ) async {
    final snapshot = const ReceiveRequestSnapshot(
      address: _shielded,
      accountUuid: 'original-account',
      network: 'test',
    );
    final screen = MobileReceiveRequestScreen.fromRouteExtra(snapshot);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appBootstrapProvider.overrideWithValue(_bootstrap(_accountState)),
          syncProvider.overrideWith(() => FakeSyncNotifier(SyncState())),
          zecLiveUsdUnitPriceProvider.overrideWithValue(70),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          home: AppTheme(data: AppThemeData.dark, child: screen),
        ),
      ),
    );
    await _settle(tester);
    final offered = tester.widget<NearbySharingContent>(
      find.byType(NearbySharingContent),
    );
    expect(offered.accountUuid, 'original-account');
    expect(offered.network, 'test');
  });

  testWidgets('renew requests a fresh shielded address', (tester) async {
    final service = _FakeReceiveAddressService();
    await _pumpReceive(tester, service);

    await tester.tap(find.bySemanticsLabel('Generate new shielded address'));
    await _settle(tester);

    expect(service.renewals, 1);
    expect(
      find.textContaining('u1ddnjsdcpm36', findRichText: true),
      findsOneWidget,
    );
    expect(
      tester.widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface)).address,
      orchardReceiveAddress,
    );
  });

  testWidgets('copy puts the selected address on the clipboard', (
    tester,
  ) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.bySemanticsLabel('Copy shielded address'));
    await _settle(tester);

    expect(copied, [_shielded]);
    expect(find.text('Address copied'), findsOneWidget);
  });

  testWidgets('the help icon opens the explainer for the selected pool', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_receive_address_summary')),
        matching: find.bySemanticsLabel('About this address type'),
      ),
    );
    await _settle(tester);
    expect(find.text('Shielded address'), findsOneWidget);
    expect(find.text('Strong privacy by default.'), findsOneWidget);
    // The mobile explainer adapts the renew bullet to touch.
    expect(
      find.textContaining('tap the renew button', findRichText: true),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('receive_address_info_close')));
    await _settle(tester);
    expect(find.text('Strong privacy by default.'), findsNothing);

    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('mobile_receive_address_summary')),
        matching: find.bySemanticsLabel('About this address type'),
      ),
    );
    await _settle(tester);
    expect(find.text('Transparent address'), findsOneWidget);
    expect(find.text('Publicly visible'), findsOneWidget);
    expect(
      find.textContaining('publicly visible on-chain', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'next transparent address will automatically change',
        findRichText: true,
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Vizor will guide you to shield the balance',
        findRichText: true,
      ),
      findsOneWidget,
    );
    // The explainer uses the filled shield, as does the shielded pool tab.
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.shieldKeyhole,
      ),
      findsAtLeastNWidgets(1),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is AppIcon && widget.name == AppIcons.renew,
      ),
      findsAtLeastNWidgets(1),
    );
  });

  testWidgets('share hands the address to the platform share sheet', (
    tester,
  ) async {
    // share_plus rides a method channel; capture the invocation instead
    // of opening a real share sheet.
    final shareCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/share'),
      (call) async {
        shareCalls.add(call);
        return 'dev.fluttercommunity.plus/share/success';
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/share'),
        null,
      ),
    );

    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.bySemanticsLabel('Generate new shielded address'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_receive_share')));
    await _settle(tester);

    expect(find.text('Not available yet'), findsNothing);
    expect(shareCalls, hasLength(1));
    expect(
      (shareCalls.single.arguments as Map<Object?, Object?>)['text'],
      orchardReceiveAddress,
    );
  });

  testWidgets(
    'copy and a secondary request span the column under a nav share',
    (tester) async {
      await _pumpReceive(tester, _FakeReceiveAddressService());

      final share = find.byKey(const ValueKey('mobile_receive_share'));
      final request = find.byKey(const ValueKey('mobile_receive_request'));
      final copy = find.byKey(const ValueKey('mobile_receive_copy'));

      expect(request, findsOneWidget);
      expect(find.text('Request ZEC'), findsOneWidget);
      expect(find.bySemanticsLabel('Request ZEC'), findsOneWidget);
      expect(tester.getSize(copy), const Size(260, 50));
      expect(tester.getSize(request), const Size(260, 50));
      final requestButton = tester.widget<AppButton>(request);
      expect(requestButton.variant, AppButtonVariant.secondary);
      expect(requestButton.leading, isNull);
      // Share sits in the top nav's trailing slot, above the title's baseline
      // and right of the column.
      expect(find.bySemanticsLabel('Share shielded address'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(MobileTopNav), matching: share),
        findsOneWidget,
      );
      expect(tester.getSize(share), const Size(44, 44));
      expect(
        tester.getTopRight(share).dy,
        lessThan(tester.getTopLeft(copy).dy),
      );
      // Request sits 12px below copy on the same left and right edges.
      expect(
        tester.getTopLeft(request).dy - tester.getBottomLeft(copy).dy,
        moreOrLessEquals(AppSpacing.s, epsilon: 0.1),
      );
      expect(tester.getTopLeft(request).dx, tester.getTopLeft(copy).dx);
      expect(tester.getTopRight(request).dx, tester.getTopRight(copy).dx);
    },
  );

  testWidgets('the text-only request can be opened with a keyboard', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());
    Focus.of(tester.element(find.text('Request ZEC'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(find.byKey(const ValueKey('request_amount_input')), findsOneWidget);
  });

  testWidgets('composes a request and shares it with its QR image', (
    tester,
  ) async {
    final shares = <({int pngBytes, String fileName})>[];
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [
        zecLiveUsdUnitPriceProvider.overrideWithValue(70),
        requestShareHandlerProvider.overrideWithValue(({
          required png,
          required fileName,
        }) async {
          shares.add((pngBytes: png.length, fileName: fileName));
        }),
      ],
    );

    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);

    expect(find.byKey(const ValueKey('request_amount_input')), findsOneWidget);
    // Shielded requests offer the message step; transparent ones do not.
    expect(find.byKey(const ValueKey('request_message_row')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      ',5',
    );
    await _settle(tester);

    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('request_amount_conversion_text')),
          )
          .data,
      r'$ 35.00',
    );

    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    final uri = 'zcash:$_shielded?amount=0.5';
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      uri,
    );

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('request_share_button')));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
    });
    await tester.pump();

    expect(shares, hasLength(1));
    expect(shares.single.fileName, kRequestQrShareFileName);
    expect(shares.single.pngBytes, greaterThan(0));
  });

  testWidgets('system Back on the request result returns to compose', (
    tester,
  ) async {
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [zecLiveUsdUnitPriceProvider.overrideWithValue(70)],
    );
    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    expect(find.byType(RequestQrSurface), findsOneWidget);

    // The platform Back edits the request like the chevron; it must not pop
    // the whole sheet and lose the typed amount.
    await tester.binding.handlePopRoute();
    await _settle(tester);

    expect(find.byType(RequestQrSurface), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('request_amount_input')))
          .controller
          ?.text,
      '0.5',
    );
  });

  testWidgets('the request message is added and cleared in the message sheet', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);

    // The line under the card opens Send's message sheet with the request's
    // own copy: anyone given the link can read the message.
    await tester.tap(find.byKey(const ValueKey('request_message_row')));
    await _settle(tester);
    final sheet = find.byType(MobileMemoSheet);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(of: sheet, matching: find.text('Add a message')),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.text('Anyone you send the link to can read this'),
      ),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('mobile_send_memo_editable')),
      'Table 4',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
    await _settle(tester);
    expect(sheet, findsNothing);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('request_message_preview')))
          .data,
      'Table 4',
    );

    // Reopened on the saved message, the sheet offers to clear it.
    await tester.tap(find.byKey(const ValueKey('request_message_row')));
    await _settle(tester);
    final clear = find.byKey(const ValueKey('mobile_send_memo_clear'));
    expect(
      find.descendant(of: clear, matching: find.text('Clear')),
      findsOneWidget,
    );
    await tester.tap(clear);
    await _settle(tester);
    expect(find.byKey(const ValueKey('request_message_preview')), findsNothing);

    // And the message is gone from the request, not just from the line.
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5',
    );
  });

  testWidgets('a message character a memo cannot carry leaves the field too', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);

    await tester.tap(find.byKey(const ValueKey('request_message_row')));
    await _settle(tester);
    // U+202E cannot travel in a ZIP-321 memo, so the sheet drops it as it is
    // typed. The field has to say so: a link that differs from what is on
    // screen is a silent, unrecoverable edit.
    final field = find.byKey(const ValueKey('mobile_send_memo_editable'));
    await tester.enterText(field, 'Table\u202E 4');
    await _settle(tester);

    expect(tester.widget<TextField>(field).controller!.text, 'Table 4');
    expect(find.text('7/512'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mobile_send_memo_save')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5&memo=VGFibGUgNA',
    );
  });

  testWidgets('copies the request link from the result step', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(
            (call.arguments as Map<Object?, Object?>)['text']! as String,
          );
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.25',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await _settle(tester);

    expect(copied, ['zcash:$_shielded?amount=0.25']);
    expect(find.text('Request link copied'), findsOneWidget);
  });

  testWidgets('a failing share offers the link instead', (tester) async {
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [
        requestShareHandlerProvider.overrideWithValue(({
          required png,
          required fileName,
        }) async {
          throw StateError('no share sheet');
        }),
      ],
    );

    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('request_share_button')));
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
    });
    await tester.pump();

    final toast = tester.widget<AppToast>(find.byType(AppToast));
    expect(
      toast.message,
      "Couldn't share this request. Copy the link instead.",
    );
    expect(toast.tone, AppToastTone.destructive);
    expect(toast.iconName, AppIcons.cancel);
  });

  testWidgets('a failing copy offers the share sheet instead', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          throw PlatformException(code: 'clipboard_unavailable');
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '0.5',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await _settle(tester);

    final toast = tester.widget<AppToast>(find.byType(AppToast));
    expect(
      toast.message,
      "Couldn't copy the request link. Try sharing it instead.",
    );
    expect(toast.tone, AppToastTone.destructive);
    expect(toast.iconName, AppIcons.cancel);
    expect(find.text(testL10n.receiveRequestLinkCopied), findsNothing);
  });

  testWidgets('a USD request keeps the ZEC it was created with when the price '
      'moves', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add(
            (call.arguments as Map<Object?, Object?>)['text']! as String,
          );
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pumpReceive(
      tester,
      _FakeReceiveAddressService(),
      extraOverrides: [
        zecLiveUsdUnitPriceProvider.overrideWith(
          (ref) => ref.watch(_priceProvider),
        ),
      ],
    );

    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_amount_mode_toggle')));
    await _settle(tester);
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '35',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    // $35 at $70/ZEC.
    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5',
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('request_copy_link_button'))),
    );
    container.read(_priceProvider.notifier).set(35);
    await _settle(tester);

    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_shielded?amount=0.5',
    );
    // Copy hands out the same snapshot the QR shows.
    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await _settle(tester);
    expect(copied, ['zcash:$_shielded?amount=0.5']);
  });

  testWidgets('requests a transparent address without a message step', (
    tester,
  ) async {
    await _pumpReceive(tester, _FakeReceiveAddressService());

    await tester.tap(find.text('Transparent'));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('mobile_receive_request')));
    await _settle(tester);

    expect(find.byKey(const ValueKey('request_amount_input')), findsOneWidget);
    expect(find.byKey(const ValueKey('request_message_row')), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('request_amount_input')),
      '1',
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('request_create_button')));
    await _settle(tester);

    expect(
      tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data,
      'zcash:$_transparent?amount=1',
    );
  });
}
