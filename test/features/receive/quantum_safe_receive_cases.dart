import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/bonsai_regtest.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_segmented_control.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_request_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/receive/widgets/request/request_amount_card.dart';
import 'package:zcash_wallet/src/features/receive/widgets/transparent_receive_selector.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_selection_motion.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_hardware.dart';
import 'package:zcash_wallet/src/features/quantum_safe/quantum_safe_navigation.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/app_test_fonts.dart';

const _quantum = 'turegtest1qexamplequantumsafereceiver00000000000000000';
const _legacy = 'tmExampleLegacyReceiver000000000000';

AccountState _accounts(
  String id, {
  bool hardware = false,
  bool keystone = false,
}) => AccountState(
  accounts: [
    for (final key in ['a', 'b'])
      AccountInfo(
        uuid: key,
        name: 'Account $key',
        order: key == 'a' ? 0 : 1,
        isHardware: hardware || keystone,
        hardwareSignerKind: keystone
            ? HardwareSignerKind.keystone
            : hardware
            ? HardwareSignerKind.ledger
            : null,
      ),
  ],
  activeAccountUuid: id,
  activeAddress: 'uregtest1shielded$id',
);

class _Accounts extends AccountNotifier {
  _Accounts(this.hardware, {this.keystone = false});
  final bool hardware;
  final bool keystone;
  @override
  AccountState build() =>
      _accounts('a', hardware: hardware, keystone: keystone);
  void activate(String id) =>
      state = AsyncData(_accounts(id, hardware: hardware, keystone: keystone));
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
  int preparations = 0;
  @override
  Future<void> prepareAddress() async {
    preparations++;
  }

  @override
  AsyncValue<String> build() {
    return initial;
  }

  void publish(String address) => state = AsyncData(address);
}

void defineQuantumSafeReceiveTests({required bool mobile}) {
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<(ProviderContainer, GoRouter)> pump(
    WidgetTester tester, {
    bool hardware = false,
    bool keystoneKeysNeeded = false,
    Object? addressError,
    bool loading = false,
    bool reducedMotion = false,
    bool transparent = true,
    bool wide = false,
    _ReceiveService? service,
  }) async {
    await loadAppTestFonts();
    tester.view.physicalSize = mobile
        ? (wide ? const Size(852, 393) : const Size(393, 852))
        : const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/receive',
      routes: [
        GoRoute(path: '/home', builder: (_, _) => const SizedBox()),
        GoRoute(
          path: '/receive',
          builder: (_, _) => mobile
              ? MobileReceiveScreen(
                  initialType: transparent
                      ? ReceiveAddressType.transparent
                      : ReceiveAddressType.shielded,
                )
              : ReceiveScreen(
                  initialType: transparent
                      ? ReceiveAddressType.transparent
                      : ReceiveAddressType.shielded,
                ),
        ),
        GoRoute(
          path: kQuantumSafeStorageRoute,
          builder: (_, _) => const SizedBox(key: ValueKey('test_vault')),
        ),
        GoRoute(
          path: kReceiveRequestPath,
          builder: (_, state) =>
              MobileReceiveRequestScreen(address: state.extra! as String),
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
              initialAccountState: _accounts(
                'a',
                hardware: hardware,
                keystone: keystoneKeysNeeded,
              ),
              initialSyncSnapshot: AppSyncSnapshot.empty,
              network: 'regtest',
              rpcEndpointConfig: defaultRpcEndpointConfig('regtest'),
              themeMode: ThemeMode.dark,
              privacyModeEnabled: false,
              isPasswordConfigured: true,
              isUnlocked: true,
              passwordRotationRecoveryFailed: false,
            ),
          ),
          accountProvider.overrideWith(
            () => _Accounts(hardware, keystone: keystoneKeysNeeded),
          ),
          syncProvider.overrideWith(
            () => FakeSyncNotifier(SyncState(accountUuid: 'a')),
          ),
          bonsaiConfiguredProvider.overrideWithValue(true),
          bonsaiHardwareEnabledProvider.overrideWithValue(true),
          bonsaiReceiveAddressProvider.overrideWith2(
            (id) => _Address(
              id,
              keystoneKeysNeeded
                  ? const AsyncError(
                      KeystoneBonsaiKeysNeeded(),
                      StackTrace.empty,
                    )
                  : addressError != null
                  ? AsyncError(addressError, StackTrace.empty)
                  : loading
                  ? const AsyncLoading()
                  : AsyncData('$_quantum$id'),
            ),
          ),
          receiveAddressServiceProvider.overrideWithValue(
            service ?? _ReceiveService(),
          ),
          zecLiveUsdUnitPriceProvider.overrideWithValue(70),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),
          builder: (context, child) => AppTheme(
            data: AppThemeData.dark,
            child: MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(disableAnimations: reducedMotion),
              child: child!,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(mobile ? MobileReceiveScreen : ReceiveScreen)),
    );
    return (container, router);
  }

  Finder transparentCard() => find.byKey(
    ValueKey(
      mobile ? 'mobile_receive_qr_transparent' : 'receive_qr_transparent',
    ),
  );
  String address(WidgetTester tester) => tester
      .widget<ReceiveQrSurface>(
        find.descendant(
          of: transparentCard(),
          matching: find.byType(ReceiveQrSurface),
        ),
      )
      .address;
  AppSegmentedControl<TransparentReceiveKind> selector(WidgetTester tester) =>
      tester.widget(
        find.byKey(const ValueKey('receive_transparent_kind_tabs')),
      );

  testWidgets(
    'Transparent defaults to Quantum-Safe and preserves an explicit Legacy choice',
    (tester) async {
      await pump(tester, transparent: false);
      await tester.tap(
        find.byKey(const ValueKey('receive_address_type_tab_transparent')),
      );
      await settle(tester);
      expect(selector(tester).selected, TransparentReceiveKind.quantumSafe);
      expect(address(tester), '${_quantum}a');
      final qrPosition = tester.getTopLeft(transparentCard());
      await tester.tap(
        find.byKey(const ValueKey('receive_transparent_kind_legacy')),
      );
      await settle(tester);
      expect(address(tester), '${_legacy}a');
      expect(tester.getTopLeft(transparentCard()), qrPosition);
      await tester.tap(
        find.byKey(const ValueKey('receive_address_type_tab_shielded')),
      );
      await settle(tester);
      await tester.tap(
        find.byKey(const ValueKey('receive_address_type_tab_transparent')),
      );
      await settle(tester);
      expect(selector(tester).selected, TransparentReceiveKind.legacy);
      expect(address(tester), '${_legacy}a');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Quantum-Safe rotation updates QR, address text and copy together',
    (tester) async {
      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final (container, _) = await pump(tester);
      (container.read(bonsaiReceiveAddressProvider('a').notifier) as _Address)
          .publish('${_quantum}next');
      await settle(tester);
      expect(address(tester), '${_quantum}next');
      expect(
        tester
            .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine).last)
            .address,
        '${_quantum}next',
      );
      await tester.tap(
        find.byKey(
          ValueKey(
            mobile
                ? 'mobile_receive_copy'
                : 'receive_copy_transparent_address_button',
          ),
        ),
      );
      await tester.pump();
      expect(copied, '${_quantum}next');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Initial Quantum-Safe preparation cannot fall back to a legacy receiver',
    (tester) async {
      final (container, _) = await pump(tester, loading: true);
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      expect(
        find
            .byType(ReceiveQrSurface)
            .evaluate()
            .any(
              (e) => (e.widget as ReceiveQrSurface).address == '${_legacy}a',
            ),
        isFalse,
      );
      (container.read(bonsaiReceiveAddressProvider('a').notifier) as _Address)
          .publish('${_quantum}a');
      await settle(tester);
      expect(address(tester), '${_quantum}a');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Account changes reset the subtype to Quantum-Safe for the new account',
    (tester) async {
      final (container, _) = await pump(tester);
      await tester.tap(
        find.byKey(const ValueKey('receive_transparent_kind_legacy')),
      );
      await settle(tester);
      (container.read(accountProvider.notifier) as _Accounts).activate('b');
      await settle(tester);
      expect(selector(tester).selected, TransparentReceiveKind.quantumSafe);
      expect(address(tester), '${_quantum}b');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'A renewal from a previous account cannot overwrite the current receiver',
    (tester) async {
      final service = _ReceiveService()..renewal = Completer<String>();
      final (container, _) = await pump(
        tester,
        transparent: false,
        service: service,
      );
      await tester.tap(find.byType(ReceiveRenewButton).hitTestable());
      await tester.pump();
      (container.read(accountProvider.notifier) as _Accounts).activate('b');
      await settle(tester);
      service.renewal!.complete('uregtest1obsoleteAccountA');
      await settle(tester);
      final card = find.byKey(
        ValueKey(mobile ? 'mobile_receive_qr_shielded' : 'receive_qr_shielded'),
      );
      final qr = find.descendant(
        of: card,
        matching: find.byType(ReceiveQrSurface),
      );
      expect(tester.widget<ReceiveQrSurface>(qr).address, 'uregtest1shieldedb');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  if (mobile) {
    testWidgets(
      'Wide Quantum-Safe receive keeps the share accessibility label specific',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await pump(tester, wide: true);
          expect(
            find.byKey(const ValueKey('mobile_receive_split')),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Share Quantum-Safe address'),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  if (!mobile) {
    testWidgets(
      'A Keystone account without Quantum-Safe keys is sent to the vault',
      (tester) async {
        await pump(tester, keystoneKeysNeeded: true);
        expect(
          find.text('Set up your Quantum vault to get a Quantum-Safe address.'),
          findsOneWidget,
        );
        expect(
          find.text("We couldn't load your address. Try again in a moment."),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('receive_copy_transparent_address_button')),
          findsNothing,
        );
        expect(
          find.text("Address couldn't be loaded. Try again."),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const ValueKey('receive_set_up_quantum_vault')),
        );
        await settle(tester);
        expect(find.byKey(const ValueKey('test_vault')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('a stored key shows sync progress without an approval action', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        await pump(
          tester,
          hardware: true,
          addressError: const HardwareAddressSyncPending(),
        );
        expect(find.text('Syncing your address…'), findsOneWidget);
        expect(find.text('Prepare address'), findsNothing);
        expect(find.text('Try again'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a missing Ledger address offers explicit preparation', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final (container, _) = await pump(
          tester,
          hardware: true,
          addressError: const HardwareAddressPreparationRequired(),
        );
        final notifier =
            container.read(bonsaiReceiveAddressProvider('a').notifier)
                as _Address;
        expect(notifier.preparations, 0);
        await tester.tap(find.text('Prepare address'));
        await settle(tester);
        expect(notifier.preparations, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // Linux reports a missing Ledger under its USB access prefix.
    for (final (platform, error) in [
      (TargetPlatform.macOS, 'ledger_transport: No Ledger device found.'),
      (
        TargetPlatform.linux,
        'ledger_linux_usb_access: No Ledger device found. Connect and unlock '
            'your Ledger. Check the Ledger udev rules and reconnect the device.',
      ),
    ]) {
      testWidgets(
        'A Ledger that cannot be reached on ${platform.name} is asked to '
        'connect and try again',
        (tester) async {
          // Ledger Quantum-Safe needs USB, which only desktop platforms have.
          debugDefaultTargetPlatformOverride = platform;
          try {
            final (container, _) = await pump(
              tester,
              hardware: true,
              addressError: StateError(error),
            );
            expect(
              find.text(
                'Connect and unlock your Ledger. Open the Zcash app on your Ledger.',
              ),
              findsOneWidget,
            );
            expect(
              find.text(
                "We couldn't load your address. Try again in a moment.",
              ),
              findsNothing,
            );
            final notifier =
                container.read(bonsaiReceiveAddressProvider('a').notifier)
                    as _Address;
            expect(notifier.preparations, 0);
            await tester.tap(
              find.byKey(const ValueKey('receive_quantum_safe_ledger_retry')),
            );
            await settle(tester);
            container.read(bonsaiReceiveAddressProvider('a'));
            expect(notifier.preparations, 1);
            await tester.pumpWidget(const SizedBox.shrink());
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    }
  }

  if (!mobile) {
    testWidgets('The vault setup stays off the Shielded tab', (tester) async {
      await pump(tester, keystoneKeysNeeded: true, transparent: false);
      expect(
        find.byKey(const ValueKey('receive_copy_shielded_address_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('receive_set_up_quantum_vault')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'Ledger accounts retain legacy receive without a Quantum-Safe selector',
    (tester) async {
      await pump(tester, hardware: true);
      expect(find.byType(TransparentReceiveSelector), findsNothing);
      expect(address(tester), '${_legacy}a');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Subtype control reuses the shared indicator with reduced motion',
    (tester) async {
      await pump(tester, reducedMotion: true);
      final child = selector(tester);
      expect(child.height, mobile ? 40 : 32);
      expect(
        child.selectedBackground,
        AppThemeData.dark.colors.background.overlay,
      );
      expect(child.position, 1);
      await tester.tap(
        find.byKey(const ValueKey('receive_transparent_kind_legacy')),
      );
      await tester.pump();
      expect(selector(tester).selected, TransparentReceiveKind.legacy);
      expect(selector(tester).position, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final theme in [AppThemeData.dark, AppThemeData.light]) {
    for (final direction in TextDirection.values) {
      testWidgets(
        'Subtype mask follows the moving indicator (${theme == AppThemeData.dark ? "dark" : "light"}, $direction)',
        (tester) async {
          var kind = TransparentReceiveKind.quantumSafe;
          await loadAppTestFonts();
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: appSupportedLocales(),
              home: AppTheme(
                data: theme,
                child: Directionality(
                  textDirection: direction,
                  child: Center(
                    child: StatefulBuilder(
                      builder: (context, setState) =>
                          TransparentReceiveSelector(
                            selected: kind,
                            onChanged: (value) => setState(() => kind = value),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          );
          final control = find.byType(TransparentReceiveSelector);
          final indicator = find.byKey(
            const ValueKey('receive_transparent_kind_indicator'),
          );
          final start = tester.getRect(indicator).left;
          await tester.tap(
            find.byKey(const ValueKey('receive_transparent_kind_legacy')),
          );
          await tester.pump();
          // This is deliberately an in-flight frame, rather than an assertion
          // that the final selected value eventually changed.
          await tester.pump(Duration(milliseconds: mobile ? 45 : 210));
          var value = selector(tester);
          expect(value.position, greaterThan(0));
          expect(value.position, lessThan(1));
          expect(value.selectedForeground, isNot(value.unselectedForeground));
          final mask = tester.widget<ShaderMask>(
            find.descendant(of: control, matching: find.byType(ShaderMask)),
          );
          final bounds = tester.getRect(control);
          final chip = tester.getRect(indicator);
          final expectedLeft =
              bounds.left +
              2 +
              bounds.width /
                  2 *
                  (direction == TextDirection.ltr
                      ? value.position!
                      : 1 - value.position!);
          expect(chip.left, closeTo(expectedLeft, .01));
          expect((chip.left - start).abs(), greaterThan(1));
          // Sample the actual shader on both sides of the moving chip boundary.
          final sample = await tester.runAsync(() async {
            final recorder = ui.PictureRecorder();
            final rect = Rect.fromLTWH(0, 0, bounds.width, bounds.height);
            Canvas(
              recorder,
            ).drawRect(rect, Paint()..shader = mask.shaderCallback(rect));
            final picture = recorder.endRecording();
            final image = picture.toImageSync(
              bounds.width.round(),
              bounds.height.round(),
            );
            picture.dispose();
            try {
              final bytes = (await image.toByteData())!;
              int at(double x) {
                final offset = (bounds.width.round() * 10 + x.floor()) * 4;
                return Color.fromARGB(
                  bytes.getUint8(offset + 3),
                  bytes.getUint8(offset),
                  bytes.getUint8(offset + 1),
                  bytes.getUint8(offset + 2),
                ).toARGB32();
              }

              final inside = chip.center.dx - bounds.left;
              final outside = chip.center.dx < bounds.center.dx
                  ? bounds.width - 1
                  : 0.0;
              return (at(inside), at(outside));
            } finally {
              image.dispose();
            }
          });
          expect(sample!.$1, value.selectedForeground!.toARGB32());
          expect(sample.$2, value.unselectedForeground!.toARGB32());
          for (final button in tester.widgetList<AppButton>(
            find.descendant(of: control, matching: find.byType(AppButton)),
          )) {
            expect(button.pressedBackgroundColor, const Color(0x00000000));
          }
          // A reversal starts at the current visual position without jumping.
          final midway = value.position!;
          await tester.tap(
            find.byKey(const ValueKey('receive_transparent_kind_quantum_safe')),
          );
          await tester.pump();
          value = selector(tester);
          expect(value.position, closeTo(midway, .0001));
          await tester.pump(ReceiveSelectionMotion.duration);
          expect(selector(tester).position, 1);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets('Request snapshots the selected Quantum-Safe receiver', (
    tester,
  ) async {
    final (container, _) = await pump(tester);
    await tester.tap(
      find.byKey(
        ValueKey(mobile ? 'mobile_receive_request' : 'receive_request_button'),
      ),
    );
    await settle(tester);
    (container.read(bonsaiReceiveAddressProvider('a').notifier) as _Address)
        .publish('${_quantum}new');
    await settle(tester);
    if (mobile) {
      expect(
        tester
            .widget<MobileReceiveRequestScreen>(
              find.byType(MobileReceiveRequestScreen),
            )
            .address,
        '${_quantum}a',
      );
    } else {
      expect(
        tester
            .widget<RequestAmountSurface>(find.byType(RequestAmountSurface))
            .request
            .address,
        '${_quantum}a',
      );
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
