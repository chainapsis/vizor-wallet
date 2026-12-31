import 'package:zcash_wallet/src/features/receive/widgets/post_quantum_receive_content.dart';
import 'package:zcash_wallet/src/providers/post_quantum_activation_provider.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/core/layout/app_desktop_shell.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/app_toast.dart';
import 'package:zcash_wallet/src/features/receive/screens/receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/services/request_qr_export.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/features/receive/widgets/request/request_qr_surface.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/quantum_safe_discovery_provider.dart';
import 'package:zcash_wallet/src/providers/receive_address_provider.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/providers/zec_price_change_provider.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../support/app_test_fonts.dart';
import '../../support/test_l10n.dart';
import '../../fakes/fake_sync_notifier.dart';
import '../../fixtures/orchard_receive_address.dart';
import 'hardware_receive_cases.dart';
import 'receive_qr_bitmap_cases.dart';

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
  registerHardwareReceiveTests((tester, ledger, address) async {
    await tester.binding.setSurfaceSize(const Size(1120, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _receiveHarness(
        bootstrap: ledger ? _ledgerBootstrap : _hardwareBootstrap,
        extraOverrides: [
          postQuantumActiveProvider.overrideWithValue(true),
          quantumSafeReceiveAvailableProvider.overrideWithValue(true),
          address,
        ],
      ),
    );
  });

  testWidgets(
    'pool mouse clicks switch addresses without leaving a focus ring',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_receiveHarness());
      await tester.pump();
      await tester.pump();
      for (final type in [
        ReceiveAddressType.transparent,
        ReceiveAddressType.shielded,
      ]) {
        final tab = find.byKey(
          ValueKey('receive_address_type_tab_${type.name}'),
        );
        await tester.tap(tab, kind: PointerDeviceKind.mouse);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          tester.widget<ReceiveTabs>(find.byType(ReceiveTabs)).selectedType,
          type,
        );
        final focus = Focus.of(
          tester.element(
            find.descendant(of: tab, matching: find.byType(MouseRegion)).first,
          ),
        );
        expect(focus.hasFocus, isFalse);
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.descendant(
                  of: tab,
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity,
          0,
        );
      }
    },
  );

  testWidgets('shows shielded renew button for software accounts', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    expect(_findRenewShieldedAddressButton(), findsOneWidget);
    final backLabelFinder = find.descendant(
      of: find.byKey(const ValueKey('receive_pane_back_button')),
      matching: find.text('Home'),
    );
    final backLabelStyle = tester.widget<Text>(backLabelFinder).style;
    expect(backLabelStyle?.fontSize, 14);
    expect(backLabelStyle?.height, 16 / 14);
    expect(backLabelStyle?.color, AppThemeData.light.colors.button.ghost.label);
    final paneTopLeft = tester.getTopLeft(find.byType(AppDesktopPane));
    expect(
      tester.getTopLeft(backLabelFinder).dx,
      moreOrLessEquals(
        paneTopLeft.dx + AppSpacing.sm + 16 + AppSpacing.xxs,
        epsilon: 0.1,
      ),
    );
    expect(
      tester
          .getSize(find.byKey(const ValueKey('receive_copy_address_button')))
          .height,
      36,
    );
    expect(
      tester.getSize(_findRenewShieldedAddressButton()),
      const Size(48, 48),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('receive_copy_address_button')),
        matching: find.byType(AppIcon),
      ),
      findsOneWidget,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('receive_address_type_tabs'))),
      const Size(244, 38),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('receive_address_type_tab_shielded')),
      ),
      const Size(122, 38),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('receive_address_type_tab_transparent')),
      ),
      const Size(122, 38),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('receive_address_type_tabs_indicator')),
      ),
      const Size(118, 34),
    );
    final shieldedTabLabel = tester.widget<Text>(find.text('Shielded'));
    expect(shieldedTabLabel.style?.fontFamily, 'Geist');
    expect(shieldedTabLabel.style?.fontWeight, FontWeight.w500);
    expect(shieldedTabLabel.style?.fontSize, 14);
    expect(shieldedTabLabel.style?.height, 16 / 14);
    expect(shieldedTabLabel.style?.letterSpacing, -0.06);
  });

  testWidgets('compacts receive addresses without shielded edge color', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    final shieldedRichText = tester.widget<RichText>(
      _findAddressRichText('u1testshielde ... 00000000000'),
    );
    final shieldedSpan = shieldedRichText.text as TextSpan;
    expect(
      find.ancestor(
        of: _findAddressRichText('u1testshielde ... 00000000000'),
        matching: find.byType(FittedBox),
      ),
      findsOneWidget,
    );
    expect(shieldedSpan.style?.fontFamily, 'Geist');
    expect(shieldedSpan.style?.fontWeight, FontWeight.w600);
    expect(shieldedSpan.style?.fontSize, AppTypography.bodyLarge.fontSize);
    expect(shieldedSpan.style?.height, AppTypography.bodyLarge.height);
    expect(
      shieldedSpan.style?.letterSpacing,
      AppTypography.bodyLarge.letterSpacing,
    );
    expect('...'.allMatches(shieldedSpan.toPlainText()).length, 1);
    expect(shieldedSpan.children, hasLength(1));
    expect((shieldedSpan.children!.single as TextSpan).style?.color, isNull);

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();

    expect(
      _findAddressRichText('t1testtranspa ... 11111111111'),
      findsOneWidget,
    );
  });

  testWidgets(
    'fits the subordinate Post-quantum selector on the Transparent tab',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });
      await tester.pumpWidget(
        _receiveHarness(
          extraOverrides: [postQuantumActiveProvider.overrideWithValue(true)],
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Transparent'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.byKey(const ValueKey('receive_transparent_kind_quantum_safe')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final (label, bootstrap) in [
    ('software', null),
    ('Keystone', _hardwareBootstrap),
    ('Ledger', _ledgerBootstrap),
  ]) {
    testWidgets(
      'a private query server that is only slow is not called failed ($label)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1512, 982));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _receiveHarness(
            bootstrap: bootstrap,
            extraOverrides: [
              postQuantumActiveProvider.overrideWithValue(true),
              quantumSafeReceiveAvailableProvider.overrideWithValue(true),
              bonsaiReceiveAddressProvider.overrideWith2(
                (uuid) => _PrivateServerFailed(
                  uuid,
                  'private post-quantum discovery is still catching up',
                ),
              ),
            ],
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Transparent'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.text(testL10n.receivePostQuantumServerSlowBody),
          findsOneWidget,
        );
        expect(
          find.text(testL10n.receivePostQuantumServerFailedBody),
          findsNothing,
        );
        for (final action in ['retry', 'change']) {
          expect(
            find.byKey(ValueKey('receive_private_server_$action')),
            findsOneWidget,
          );
        }
      },
    );
  }
  for (final (label, bootstrap) in [
    ('software', null),
    ('Keystone', _hardwareBootstrap),
    ('Ledger', _ledgerBootstrap),
  ]) {
    testWidgets(
      'a failed private query server offers a retry and other servers ($label)',
      (tester) async {
        await loadAppTestFonts();
        await tester.binding.setSurfaceSize(const Size(1512, 982));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _receiveHarness(
            bootstrap: bootstrap,
            extraOverrides: [
              postQuantumActiveProvider.overrideWithValue(true),
              quantumSafeReceiveAvailableProvider.overrideWithValue(true),
              bonsaiReceiveAddressProvider.overrideWith2(
                _PrivateServerFailed.new,
              ),
            ],
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Transparent'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.text(testL10n.receivePostQuantumServerFailedTitle),
          findsOneWidget,
        );
        expect(find.text(testL10n.receiveAddressLoadFailed), findsNothing);
        expect(find.text(testL10n.commonShowDetails), findsNothing);
        final notifier =
            ProviderScope.containerOf(
                  tester.element(find.byType(PostQuantumReceiveContent)),
                ).read(bonsaiReceiveAddressProvider('account-1').notifier)
                as _PrivateServerFailed;
        await tester.tap(
          find.byKey(const ValueKey('receive_private_server_retry')),
        );
        await tester.pump();
        expect(notifier.retries, 1);
        await tester.tap(
          find.byKey(const ValueKey('receive_private_server_change')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.byKey(const ValueKey('wallet_pir_server_popup')),
          findsOneWidget,
        );
        // The new server is asked as soon as the list closes.
        Navigator.of(
          tester.element(find.byKey(const ValueKey('wallet_pir_server_popup'))),
        ).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(notifier.retries, 2);
      },
    );
  }

  for (final (platform, failure, guidance) in [
    (
      TargetPlatform.macOS,
      const LedgerBonsaiUpdateRequired(),
      testL10n.ledgerBonsaiUpdateRequired,
    ),
    (
      TargetPlatform.macOS,
      'ledger_status_6d00: Unsupported instruction',
      testL10n.ledgerBonsaiUpdateRequired,
    ),
    (
      TargetPlatform.macOS,
      'ledger_transport: No Ledger device found.',
      testL10n.ledgerErrorConnectAndUnlock(
        testL10n.ledgerOpenAppOnLedger('Zcash'),
      ),
    ),
    (
      TargetPlatform.linux,
      'ledger_linux_usb_access: Open Ledger HID device: Permission denied',
      testL10n.ledgerUsbPermissionLinux,
    ),
    (
      TargetPlatform.macOS,
      'ledger_status_6985: Approval declined',
      testL10n.ledgerMobileRequestRejected,
    ),
  ]) {
    testWidgets('Ledger Receive retries preparation after $failure', (
      tester,
    ) async {
      await loadAppTestFonts();
      await tester.binding.setSurfaceSize(const Size(1120, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      late _LedgerReceiveService service;
      await tester.pumpWidget(
        _receiveHarness(
          bootstrap: _ledgerBootstrap,
          receiveAddressService: (ref) =>
              service = _LedgerReceiveService(ref, failure),
          extraOverrides: [
            postQuantumActiveProvider.overrideWithValue(true),
            quantumSafeReceiveAvailableProvider.overrideWithValue(true),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Transparent'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      void expectPromptSurface(String message) {
        expect(find.text(message), findsOneWidget);
        final body = tester.widget<Container>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('receive_hardware_placeholder')),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(
          (body.decoration as BoxDecoration).color,
          AppThemeData.light.colors.background.ground,
        );
      }

      expectPromptSurface(testL10n.receivePrepareLedgerBody);
      expect(service.requests, 0);
      final action = find.byKey(
        const ValueKey('receive_prepare_ledger_address'),
      );
      await tester.tap(action);
      await tester.pump();
      expectPromptSurface(testL10n.receivePrepareLedgerBody);
      final busy = tester.widget<AppButton>(action);
      expect(busy.onPressed, isNull);
      expect((busy.leading as AppIcon).name, AppIcons.loader);
      service.approval.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text(guidance), findsOneWidget);
      expectPromptSurface(guidance);
      expect(find.text(testL10n.receiveHardwareErrorTitle), findsOneWidget);
      if (failure == 'ledger_status_6985: Approval declined') {
        await tester.tap(
          find.byKey(const ValueKey('untranslated_details_button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('0x6985'), findsOneWidget);
        expect(find.text(failure.toString()), findsNothing);
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey('untranslated_details_text')),
          ),
        ).pop();
        await tester.pumpAndSettle();
      }
      expect(service.requests, 1);
      await tester.tap(
        find.byKey(const ValueKey('receive_quantum_safe_ledger_retry')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(service.requests, 2);
      expect(
        find.byKey(const ValueKey('receive_copy_address_button')),
        findsOneWidget,
      );
      expect(find.text(guidance), findsNothing);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('Ledger missing its key offers only the Ledger action', (
    tester,
  ) async {
    await loadAppTestFonts();
    await tester.binding.setSurfaceSize(const Size(1120, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _receiveHarness(
        bootstrap: _ledgerBootstrap,
        extraOverrides: [
          postQuantumActiveProvider.overrideWithValue(true),
          quantumSafeReceiveAvailableProvider.overrideWithValue(true),
          bonsaiReceiveAddressProvider.overrideWith2(_MissingLedgerKey.new),
        ],
      ),
    );
    await tester.pump();
    final copy = find.byKey(const ValueKey('receive_copy_address_button'));

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(testL10n.receivePrepareLedgerBody), findsOneWidget);
    final prepare = find.byKey(
      const ValueKey('receive_prepare_ledger_address'),
    );
    expect(tester.getSize(prepare).height, 36);
    expect(tester.getSize(prepare).width, inInclusiveRange(140, 172));
    expect(tester.widget<AppButton>(prepare).leading, isNull);
    expect(
      find.byWidgetPredicate(
        (w) => w is AppIcon && w.name == AppIcons.ledger && w.size == 52,
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('receive_options')), findsNothing);
    expect(find.text(testL10n.keystoneBonsaiAddressBody), findsNothing);
    expect(
      find
          .byKey(const ValueKey('receive_prepare_ledger_address'))
          .hitTestable(),
      findsOneWidget,
    );
    expect(copy, findsNothing);
  });

  for (final (name, bootstrap) in [
    ('software', null),
    ('Ledger', _ledgerBootstrap),
    ('Keystone', _hardwareBootstrap),
  ]) {
    for (final quantumSafe in [false, true]) {
      testWidgets('Copy hugs its label for $name, quantumSafe=$quantumSafe', (
        tester,
      ) async {
        await loadAppTestFonts();
        await tester.binding.setSurfaceSize(const Size(1080, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          _receiveHarness(
            bootstrap: bootstrap,
            extraOverrides: [
              postQuantumActiveProvider.overrideWithValue(quantumSafe),
              quantumSafeReceiveAvailableProvider.overrideWithValue(
                quantumSafe,
              ),
            ],
          ),
        );
        await tester.pump();
        // The border animates in as the loaded address enables the button.
        await tester.pump(const Duration(milliseconds: 200));

        final copy = find.byKey(const ValueKey('receive_copy_address_button'));
        final icon = tester.getRect(
          find.descendant(of: copy, matching: find.byType(AppIcon)),
        );
        final label = tester.getRect(
          find.descendant(
            of: copy,
            matching: find.text(testL10n.commonCopyAddress),
          ),
        );
        final pill = tester.getRect(copy);
        // Figma: 12px side padding, a 16px icon and 4px around the label. The
        // button also lays out its 1.5px border.
        const side = AppSpacing.s + 1.5;
        expect(pill.height, 36);
        expect(icon.width, 16);
        expect(icon.left - pill.left, moreOrLessEquals(side, epsilon: 0.1));
        expect(
          label.left - icon.right,
          moreOrLessEquals(AppSpacing.xxs, epsilon: 0.1),
        );
        expect(
          pill.right - label.right,
          moreOrLessEquals(side + AppSpacing.xxs, epsilon: 0.1),
        );
      });
    }
  }

  testWidgets('Keystone centers Share and Copy alike across address tabs', (
    tester,
  ) async {
    await loadAppTestFonts();
    await tester.binding.setSurfaceSize(const Size(1120, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _receiveHarness(
        bootstrap: _hardwareBootstrap,
        extraOverrides: [
          postQuantumActiveProvider.overrideWithValue(true),
          quantumSafeReceiveAvailableProvider.overrideWithValue(true),
          bonsaiReceiveAddressProvider.overrideWith2(_MissingKeystoneKeys.new),
        ],
      ),
    );
    await tester.pump();
    // The border animates in as the loaded address enables the button.
    await tester.pump(const Duration(milliseconds: 200));
    final copy = find.byKey(const ValueKey('receive_copy_address_button'));
    final bounds = tester.getRect(copy);
    expect(
      tester.getRect(
        find
            .descendant(of: copy, matching: find.byType(AnimatedContainer))
            .first,
      ),
      bounds,
    );
    final copyLabelWidth = tester
        .getSize(find.text(testL10n.commonCopyAddress))
        .width;
    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final label = find.text(testL10n.keystoneBonsaiShare);
    final button = find.ancestor(of: label, matching: find.byType(AppButton));
    expect(label.hitTestable(), findsOneWidget);

    // Both hug their labels at the same center, with the same metrics.
    expect(tester.getSize(button).height, 36);
    expect(tester.getSize(button).width, greaterThan(bounds.width));
    expect(
      tester.getSize(button).width - tester.getSize(label).width,
      moreOrLessEquals(bounds.width - copyLabelWidth, epsilon: 0.2),
    );
    expect(
      tester.getCenter(button),
      offsetMoreOrLessEquals(bounds.center, epsilon: 0.1),
    );
    expect(
      find.byKey(const ValueKey('receive_key_help')).hitTestable(),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('receive_options')), findsNothing);
    expect(copy, findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('receive_transparent_kind_legacy')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(copy), bounds);
    expect(find.byKey(const ValueKey('receive_options')), findsOneWidget);
    expect(label, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refreshes transparent receive address even when cached', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    late _FakeReceiveAddressService service;
    await tester.pumpWidget(
      _receiveHarness(
        receiveAddressService: (ref) {
          service = _FakeReceiveAddressService(ref);
          return service;
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentReceiveLoads, 1);

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump();

    expect(service.transparentReceiveLoads, 2);
  });

  testWidgets('keeps transparent copy enabled while cached address refreshes', (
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
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    late _DelayedTransparentReceiveAddressService service;
    await tester.pumpWidget(
      _receiveHarness(
        receiveAddressService: (ref) {
          service = _DelayedTransparentReceiveAddressService(ref);
          return service;
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    final copy = find.byKey(const ValueKey('receive_copy_address_button'));
    final button = find.descendant(of: copy, matching: find.byType(AppButton));
    final originalState = tester.state(button);
    await tester.tap(find.text('Transparent'));
    await tester.pump();

    expect(service.transparentReceiveLoads, 1);
    expect(tester.state(button), same(originalState));
    await tester.tap(copy);
    await tester.pump();
    expect(copied.last, _transparentAddress);
    expect(
      tester
          .widget<ReceiveCopyAddressButton>(
            find.byKey(const ValueKey('receive_copy_address_button')),
          )
          .enabled,
      isTrue,
    );

    service.completeTransparentRefresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.state(button), same(originalState));
    await tester.tap(copy);
    await tester.pump();
    expect(copied.last, _freshTransparentAddress);

    expect(
      tester
          .widget<ReceiveCopyAddressButton>(
            find.byKey(const ValueKey('receive_copy_address_button')),
          )
          .enabled,
      isTrue,
    );
  });

  testWidgets(
    'uncached transparent copy stays disabled until prefetch completes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      late _UncachedDelayedTransparentReceiveAddressService service;
      await tester.pumpWidget(
        _receiveHarness(
          receiveAddressService: (ref) {
            service = _UncachedDelayedTransparentReceiveAddressService(ref);
            return service;
          },
        ),
      );
      await tester.pump();
      expect(service.transparentReceiveLoads, 1);
      await tester.tap(find.text('Transparent'));
      await tester.pump();
      final copy = find.byKey(const ValueKey('receive_copy_address_button'));
      expect(tester.widget<ReceiveCopyAddressButton>(copy).enabled, isFalse);
      service.completeTransparentRefresh();
      await tester.pump();
      expect(tester.widget<ReceiveCopyAddressButton>(copy).enabled, isTrue);
      expect(
        tester
            .widget<ReceiveAddressLine>(find.byType(ReceiveAddressLine))
            .address,
        _freshTransparentAddress,
      );
      expect(service.transparentReceiveLoads, 1);
    },
  );

  testWidgets('silently updates transparent address after sync completes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    late _FakeReceiveAddressService service;
    await tester.pumpWidget(
      _receiveHarness(
        receiveAddressService: (ref) {
          service = _FakeReceiveAddressService(ref);
          return service;
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      _findAddressRichText('t1testtranspa ... 11111111111'),
      findsOneWidget,
    );
    expect(service.transparentReceiveLoads, 2);

    service.transparentReceiveAddress = _freshTransparentAddress;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      _syncedStateFor(
        _bootstrap.initialAccountState,
      ).copyWith(lastSyncCompletedAt: DateTime.utc(2026, 6, 24, 12)),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentReceiveLoads, 3);
    expect(
      _findAddressRichText('t1freshtransp ... 22222222222'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<ReceiveCopyAddressButton>(
            find.byKey(const ValueKey('receive_copy_address_button')),
          )
          .enabled,
      isTrue,
    );
  });

  testWidgets('silently updates transparent address after sync fails', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    late _FakeReceiveAddressService service;
    await tester.pumpWidget(
      _receiveHarness(
        receiveAddressService: (ref) {
          service = _FakeReceiveAddressService(ref);
          return service;
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      _findAddressRichText('t1testtranspa ... 11111111111'),
      findsOneWidget,
    );
    expect(service.transparentReceiveLoads, 2);

    service.transparentReceiveAddress = _freshTransparentAddress;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReceiveScreen)),
      listen: false,
    );
    final syncNotifier =
        container.read(syncProvider.notifier) as FakeSyncNotifier;
    syncNotifier.emit(
      _syncedStateFor(
        _bootstrap.initialAccountState,
      ).copyWith(lastSyncFailedAt: DateTime.utc(2026, 6, 24, 12)),
    );
    await tester.pump();
    await tester.pump();

    expect(service.transparentReceiveLoads, 3);
    expect(
      _findAddressRichText('t1freshtransp ... 22222222222'),
      findsOneWidget,
    );
  });

  testWidgets(
    'silently updates transparent address after sync stops without result',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      late _FakeReceiveAddressService service;
      await tester.pumpWidget(
        _receiveHarness(
          receiveAddressService: (ref) {
            service = _FakeReceiveAddressService(ref);
            return service;
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      await tester.tap(find.text('Transparent'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(
        _findAddressRichText('t1testtranspa ... 11111111111'),
        findsOneWidget,
      );
      expect(service.transparentReceiveLoads, 2);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ReceiveScreen)),
        listen: false,
      );
      final syncNotifier =
          container.read(syncProvider.notifier) as FakeSyncNotifier;
      syncNotifier.emit(
        _syncedStateFor(
          _bootstrap.initialAccountState,
        ).copyWith(isSyncing: true),
      );
      await tester.pump();

      service.transparentReceiveAddress = _freshTransparentAddress;
      syncNotifier.emit(
        _syncedStateFor(
          _bootstrap.initialAccountState,
        ).copyWith(isSyncing: false),
      );
      await tester.pump();
      await tester.pump();

      expect(service.transparentReceiveLoads, 3);
      expect(
        _findAddressRichText('t1freshtransp ... 22222222222'),
        findsOneWidget,
      );
    },
  );

  testWidgets('uses dark receive color for renew icon and address text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness(themeData: AppThemeData.dark));
    await tester.pump();
    await tester.pump();

    final renewIcon = tester.widget<AppIcon>(_findAppIcon(AppIcons.renew));
    expect(renewIcon.color, AppThemeData.dark.colors.text.homeCard);

    final shieldedRichText = tester.widget<RichText>(
      _findAddressRichText('u1testshielde ... 00000000000'),
    );
    final shieldedSpan = shieldedRichText.text as TextSpan;
    expect(shieldedSpan.style?.color, AppThemeData.dark.colors.text.accent);
    expect(shieldedSpan.children, hasLength(1));
    expect((shieldedSpan.children!.single as TextSpan).style?.color, isNull);
  });

  testWidgets('shows shielded renew button for hardware accounts', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness(bootstrap: _hardwareBootstrap));
    await tester.pump();
    await tester.pump();

    expect(_findRenewShieldedAddressButton(), findsOneWidget);
  });

  testWidgets('draws a scan-first QR for Keystone accounts in any theme', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _receiveHarness(
        bootstrap: _hardwareBootstrap,
        themeData: AppThemeData.dark,
      ),
    );
    await tester.pump();
    await tester.pump();

    final surface = find.byType(ReceiveQrSurface);
    expect(tester.widget<ReceiveQrSurface>(surface).scanOptimized, isTrue);
    expect(tester.widget<ReceiveQrSurface>(surface).showFrame, isFalse);
    final cardFinder = find.byKey(const ValueKey('receive_plain_qr_card'));
    final card = tester.widget<DecoratedBox>(cardFinder);
    expect(
      (card.decoration as BoxDecoration).color,
      AppThemeData.dark.colors.surface.qrCode,
    );
    final cardRect = tester.getRect(cardFinder);
    final qrRect = tester.getRect(surface);
    expect(qrRect.left - cardRect.left, 16);
    expect(cardRect.right - qrRect.right, 16);
    expect(qrRect.top - cardRect.top, 24);
    expect(cardRect.bottom - qrRect.bottom, greaterThanOrEqualTo(24));
  });

  for (final (label, bootstrap) in [
    ('software', _bootstrap),
    ('Ledger', _ledgerBootstrap),
  ]) {
    testWidgets('keeps the dot QR for $label accounts', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
      });

      await tester.pumpWidget(_receiveHarness(bootstrap: bootstrap));
      await tester.pump();
      await tester.pump();

      expect(
        tester
            .widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface))
            .scanOptimized,
        isFalse,
      );
    });
  }

  testWidgets('renews shielded address for hardware accounts', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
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

    late _RecordingReceiveAddressService service;
    await tester.pumpWidget(
      _receiveHarness(
        bootstrap: _hardwareBootstrap,
        receiveAddressService: (ref) {
          service = _RecordingReceiveAddressService(ref);
          return service;
        },
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(_findRenewShieldedAddressButton());
    await tester.pump();

    expect(service.renewedAccountUuid, 'account-1');
    expect(
      tester.widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface)).address,
      orchardReceiveAddress,
    );
    await tester.tap(find.byKey(const ValueKey('receive_copy_address_button')));
    await tester.pump();
    expect(copied, [orchardReceiveAddress]);
  });

  testWidgets('uses Keystone shielded help copy for hardware accounts', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness(bootstrap: _hardwareBootstrap));
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_about_button')));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Shielded address'), findsOneWidget);
    expect(
      find.text(
        'A new Zcash shielded address is generated only when you click the renew button.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('fixed shielded address'), findsNothing);
    expect(
      tester.getSize(find.byKey(const ValueKey('receive_shielded_info_modal'))),
      const Size(312, 382),
    );
  });

  testWidgets('slides the QR within the content column with the pool chip', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    final pagerFinder = find.byKey(const ValueKey('receive_qr_pager'));
    final pager = tester.getRect(pagerFinder);
    final tabs = find.byKey(const ValueKey('receive_address_type_tabs'));
    expect(pager.width, 396);
    expect(
      pager.center.dx,
      moreOrLessEquals(tester.getCenter(tabs).dx, epsilon: 1),
    );
    // Its edges feather rather than cut a sliding card.
    expect(
      find.ancestor(of: pagerFinder, matching: find.byType(ShaderMask)),
      findsOneWidget,
    );
    final chip = find.byKey(
      const ValueKey('receive_address_type_tabs_indicator'),
    );
    final chipStart = tester.getRect(chip).left;

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    // Halfway through the 420ms slide.
    await tester.pump(const Duration(milliseconds: 210));

    Rect card(String pool) => tester.getRect(
      find.descendant(
        of: find.byKey(ValueKey('receive_qr_$pool'), skipOffstage: false),
        matching: find.byType(ReceiveQrSurface, skipOffstage: false),
      ),
    );
    expect(card('transparent').left - card('shielded').right, greaterThan(24));
    final chipMidway = tester.getRect(chip).left;

    await tester.pump(const Duration(milliseconds: 210));
    expect(chipMidway, greaterThan(chipStart + 1));
    expect(chipMidway, lessThan(tester.getRect(chip).left - 1));
    expect(
      card('transparent').center.dx,
      moreOrLessEquals(tester.getCenter(tabs).dx, epsilon: 1),
    );
  });

  testWidgets('a swipe loads an uncached transparent address before it shows', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    late _UncachedDelayedTransparentReceiveAddressService service;
    await tester.pumpWidget(
      _receiveHarness(
        receiveAddressService: (ref) {
          service = _UncachedDelayedTransparentReceiveAddressService(ref);
          return service;
        },
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(service.transparentReceiveLoads, 1);

    // Short of the halfway point, so the page change has not fired yet.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('receive_qr_pager'))),
    );
    await gesture.moveBy(const Offset(-40, 0));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();

    expect(service.transparentReceiveLoads, 1);
    final transparentCard = find.byKey(
      const ValueKey('receive_qr_transparent'),
      skipOffstage: false,
    );
    expect(
      find.descendant(
        of: transparentCard,
        matching: find.byType(CircularProgressIndicator, skipOffstage: false),
      ),
      findsOneWidget,
    );
    expect(find.textContaining("couldn't load your address"), findsNothing);

    await gesture.moveBy(const Offset(-400, 0));
    await gesture.up();
    service.completeTransparentRefresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(service.transparentReceiveLoads, 1);
  });

  testWidgets('explains transparent address rotation and shielding', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    // Let the shielded card, and its renew icon, slide out first.
    await tester.pump(const Duration(milliseconds: 420));
    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_about_button')));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Transparent address'), findsOneWidget);
    expect(
      find.textContaining('next transparent address will automatically change'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Vizor will guide you to shield the balance'),
      findsOneWidget,
    );
    expect(_findAppIcon(AppIcons.renew), findsOneWidget);
    expect(
      tester.getSize(
        find.byKey(const ValueKey('receive_transparent_info_modal')),
      ),
      const Size(312, 516),
    );
  });

  testWidgets('receive info modal does not block sidebar navigation', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_about_button')));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Shielded address'), findsOneWidget);

    await tester.tap(
      find.ancestor(
        of: find.text('Activity'),
        matching: find.byType(AppSidebarItem),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('activity route'), findsOneWidget);
  });

  testWidgets('switching accounts closes a request drafted for the previous '
      'one', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    final bootstrap = _twoAccountBootstrap;
    await tester.pumpWidget(
      _receiveHarness(
        bootstrap: bootstrap,
        extraOverrides: [
          accountProvider.overrideWith(
            () => _FakeAccountNotifier(bootstrap.initialAccountState, {
              'account-1': _accountOneAddress,
              'account-2': _accountTwoAddress,
            }),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('receive_request_modal')), findsOneWidget);

    // The modal covers only the trailing pane; the sidebar's account
    // selector is still reachable behind it.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReceiveScreen)),
      listen: false,
    );
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('receive_request_modal')),
      findsNothing,
      reason:
          'a request drafted for account 1 must not be handed out under '
          'account 2',
    );
  });

  testWidgets('ignores stale shielded load failure after account switch', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    late _RacyReceiveAddressService service;
    final bootstrap = _twoAccountBootstrap;
    await tester.pumpWidget(
      _receiveRaceHarness(
        bootstrap: bootstrap,
        receiveAddressService: (ref) {
          service = _RacyReceiveAddressService(ref);
          return service;
        },
        accountNotifier: () => _FakeAccountNotifier(
          bootstrap.initialAccountState,
          {'account-1': _accountOneAddress, 'account-2': null},
        ),
      ),
    );
    await tester.pump();

    expect(service.hasPending('account-1'), isTrue);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReceiveScreen)),
      listen: false,
    );
    await container.read(accountProvider.notifier).switchAccount('account-2');
    await tester.pump();

    expect(service.hasPending('account-2'), isTrue);

    service.fail('account-1', StateError('old account load failed'));
    await tester.pump();

    expect(_findAddressRichText('u1accountone'), findsNothing);
    expect(find.textContaining('old account load failed'), findsNothing);

    service.complete('account-2', _accountTwoAddress);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(_findAddressRichText('u1accounttwo'), findsOneWidget);
  });

  testWidgets(
    'options is disabled until an address is ready and errors keep details',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1512, 982));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _receiveHarness(
          receiveAddressService: _FailingReceiveAddressService.new,
        ),
      );
      expect(
        tester
            .widget<AppButton>(find.byKey(const ValueKey('receive_options')))
            .onPressed,
        isNull,
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text(testL10n.receiveShieldedAddressLoadFailed),
        findsOneWidget,
      );
      expect(find.text(testL10n.commonShowDetails), findsOneWidget);
      expect(
        tester
            .widget<ReceiveCopyAddressButton>(
              find.byKey(const ValueKey('receive_copy_address_button')),
            )
            .enabled,
        isTrue,
      );
    },
  );

  testWidgets('keeps the error details reachable with larger text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1080, 720));
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(() async {
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      await tester.binding.setSurfaceSize(null);
    });

    // The sidebar's account header overflows at this text size, a separate
    // problem; this test checks only the receive pane.
    final onError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.toString().contains('app_main_sidebar.dart')) return;
      onError?.call(details);
    };
    try {
      await tester.pumpWidget(
        _receiveHarness(
          receiveAddressService: _FailingReceiveAddressService.new,
        ),
      );
      await tester.pump();
      await tester.pump();

      // The error sits in flow, so the pane scrolls far enough to reach it.
      final details = find.text(testL10n.commonShowDetails);
      await tester.drag(find.byType(Scrollable).last, const Offset(0, -2000));
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.getRect(details).bottom, lessThanOrEqualTo(720));
    } finally {
      FlutterError.onError = onError;
    }
  });

  for (final pool in ['Shielded', 'Transparent']) {
    testWidgets(
      'shares the selected $pool address, except on Linux',
      (tester) async {
        const channel = MethodChannel('dev.fluttercommunity.plus/share');
        final messenger = tester.binding.defaultBinaryMessenger;
        final shared = <Map<Object?, Object?>>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          shared.add(call.arguments as Map<Object?, Object?>);
          return '';
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.binding.setSurfaceSize(const Size(1512, 982));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(_receiveHarness());
        await tester.pump();
        await tester.pump();
        if (pool == 'Transparent') {
          await tester.tap(find.text('Transparent'));
          await tester.pumpAndSettle();
        }
        final options = tester.getRect(
          find.byKey(const ValueKey('receive_options')),
        );
        await _openRequestMenu(tester);
        expect(find.text('About $pool address'), findsOneWidget);
        final share = find.text('Share $pool address');
        if (defaultTargetPlatform == TargetPlatform.linux) {
          expect(share, findsNothing);
          return;
        }
        await tester.tap(share);
        await tester.pumpAndSettle();

        expect(shared, hasLength(1));
        expect(
          shared.single['text'],
          pool == 'Shielded' ? _shieldedAddress : _transparentAddress,
        );
        // The system menu opens beside the options button.
        expect(
          shared.single['originX'],
          moreOrLessEquals(options.left, epsilon: 0.1),
        );
        expect(
          shared.single['originY'],
          moreOrLessEquals(options.top, epsilon: 0.1),
        );
        expect(find.text('About $pool address'), findsNothing);
      },
      variant: const TargetPlatformVariant(<TargetPlatform>{
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      }),
    );

    testWidgets('$pool options menu fits its labels clear of the trigger', (
      tester,
    ) async {
      await loadAppTestFonts();
      await tester.binding.setSurfaceSize(const Size(1080, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_receiveHarness());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text(pool));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await _openRequestMenu(tester);

      final item = find.byKey(const ValueKey('receive_about_button'));
      final label = tester.renderObject<RenderParagraph>(
        find.descendant(of: item, matching: find.byType(RichText)).last,
      );
      expect(label.didExceedMaxLines, isFalse);
      // The longest label ends at the item's own 8px padding.
      expect(
        tester.getSize(item).width,
        moreOrLessEquals(
          label.getMaxIntrinsicWidth(double.infinity) +
              AppIconSize.medium +
              AppSpacing.xs * 3,
          epsilon: 1,
        ),
      );
      // The short window flips the menu above the button.
      final trigger = tester.getRect(
        find.byKey(const ValueKey('receive_options')),
      );
      expect(
        trigger.top - tester.getRect(item).bottom,
        // 8px gap plus the menu's own 16px bottom padding.
        moreOrLessEquals(AppSpacing.xs + AppSpacing.sm, epsilon: 1),
      );
    });
  }

  testWidgets('About follows the Shielded tab when Post-quantum is available', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _receiveHarness(
        extraOverrides: [
          postQuantumActiveProvider.overrideWithValue(true),
          quantumSafeReceiveAvailableProvider.overrideWithValue(true),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    // The hidden Post-quantum card keeps loading, so nothing here can settle.
    await tester.tap(find.byKey(const ValueKey('receive_options')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(testL10n.receiveAboutPostQuantumVault), findsNothing);
    await tester.tap(find.text('About Shielded address'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const ValueKey('receive_shielded_info_modal')),
      findsOneWidget,
    );
  });

  testWidgets('opens the request modal on the selected pool address', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();

    expect(find.byKey(const ValueKey('receive_request_modal')), findsOneWidget);
    expect(find.byKey(const ValueKey('request_modal_title')), findsOneWidget);
    // Step one composes the request, so there is no QR on it yet.
    expect(find.byType(RequestQrSurface), findsNothing);
    expect(_button(tester, 'request_next_button').onPressed, isNull);
    // Shielded requests can carry a message.
    expect(
      find.byKey(const ValueKey('request_add_message_card')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('request_modal_close')));
    await tester.pump();
    expect(find.byKey(const ValueKey('receive_request_modal')), findsNothing);

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('request_amount_field')),
      '0.5',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('request_next_button')));
    await tester.pump();

    expect(_requestQrData(tester), startsWith('zcash:$_transparentAddress'));
    expect(
      find.byKey(const ValueKey('request_add_message_card')),
      findsNothing,
    );
  });

  testWidgets('closing the request message collapses it and drops the text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_field')),
      '0.5',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('request_add_message_card')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('request_message_field')),
      'Table 4',
    );
    await tester.pump();

    // The control is labelled "Close message", so it has to close it.
    final close = find.bySemanticsLabel('Close message');
    expect(close, findsOneWidget);
    await tester.tap(close);
    await tester.pump();

    expect(find.byKey(const ValueKey('request_message_field')), findsNothing);
    expect(
      find.byKey(const ValueKey('request_add_message_card')),
      findsOneWidget,
    );

    // And the message is gone from the request, not just from the editor.
    await tester.tap(find.byKey(const ValueKey('request_next_button')));
    await tester.pump();
    expect(_requestQrData(tester), 'zcash:$_shieldedAddress?amount=0.5');
  });

  testWidgets('a message character a memo cannot carry leaves the field too', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(_receiveHarness());
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_field')),
      '0.5',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('request_add_message_card')));
    await tester.pump();
    // U+202E cannot travel in a ZIP-321 memo, so the draft drops it. The
    // field has to say so: a link that differs from what is on screen is a
    // silent, unrecoverable edit.
    await tester.enterText(
      find.byKey(const ValueKey('request_message_field')),
      'Table\u202E 4',
    );
    await tester.pump();

    expect(_requestMessageFieldText(tester), 'Table 4');
    expect(_text(tester, 'request_message_counter'), '7/512');

    await tester.tap(find.byKey(const ValueKey('request_next_button')));
    await tester.pump();
    expect(
      _requestQrData(tester),
      'zcash:$_shieldedAddress?amount=0.5&memo=VGFibGUgNA',
    );
  });

  testWidgets('the request steps carry the composed amount both ways', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

    await tester.pumpWidget(
      _receiveHarness(
        extraOverrides: [zecLiveUsdUnitPriceProvider.overrideWithValue(70)],
      ),
    );
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_field')),
      '0.5',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('request_next_button')));
    await tester.pump();

    expect(_requestQrData(tester), 'zcash:$_shieldedAddress?amount=0.5');
    expect(find.text('0.5 ZEC'), findsOneWidget);
    expect(find.byKey(const ValueKey('request_amount_field')), findsNothing);

    // Back returns to the form with the amount still in it.
    await tester.tap(find.byKey(const ValueKey('request_modal_back')));
    await tester.pump();

    expect(find.byType(RequestQrSurface), findsNothing);
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('request_amount_conversion_text')),
          )
          .data,
      r'$ 35.00',
    );
    expect(_button(tester, 'request_next_button').onPressed, isNotNull);
  });

  testWidgets('a USD request keeps the ZEC it was created with when the price '
      'moves', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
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

    await tester.pumpWidget(
      _receiveHarness(
        extraOverrides: [
          zecLiveUsdUnitPriceProvider.overrideWith(
            (ref) => ref.watch(_priceProvider),
          ),
        ],
      ),
    );
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('request_amount_mode_toggle')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('request_amount_field')),
      '35',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('request_next_button')));
    await tester.pump();

    // $35 at $70/ZEC.
    expect(_requestQrData(tester), 'zcash:$_shieldedAddress?amount=0.5');
    expect(find.text('0.5 ZEC'), findsOneWidget);

    // The market moves while the QR is on screen: the artefact the user
    // confirmed must not change under them.
    final container = ProviderScope.containerOf(
      tester.element(find.byKey(const ValueKey('receive_request_modal'))),
    );
    container.read(_priceProvider.notifier).set(35);
    await tester.pump();
    await tester.pump();

    expect(_requestQrData(tester), 'zcash:$_shieldedAddress?amount=0.5');
    expect(find.text('0.5 ZEC'), findsOneWidget);
    // Copy hands out the same snapshot the QR shows.
    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await tester.pump();
    expect(copied, ['zcash:$_shieldedAddress?amount=0.5']);

    // Back on the form the draft is live again, and the next Next takes a
    // fresh snapshot at the new price.
    await tester.tap(find.byKey(const ValueKey('request_modal_back')));
    await tester.pump();
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('request_amount_conversion_text')),
          )
          .data,
      '1 ZEC',
    );
    await tester.tap(find.byKey(const ValueKey('request_next_button')));
    await tester.pump();
    expect(_requestQrData(tester), 'zcash:$_shieldedAddress?amount=1');
  });

  testWidgets('turns a typed amount into a live request link and copies it', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1512, 982));
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });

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

    await tester.pumpWidget(
      _receiveHarness(
        extraOverrides: [zecLiveUsdUnitPriceProvider.overrideWithValue(70)],
      ),
    );
    await tester.pump();
    await tester.pump();

    await _openRequestMenu(tester);
    await tester.tap(find.byKey(const ValueKey('receive_request_button')));
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('request_amount_field')),
      ',5',
    );
    await tester.pump();

    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey('request_amount_conversion_text')),
          )
          .data,
      r'$ 35.00',
    );

    await tester.tap(find.byKey(const ValueKey('request_next_button')));
    await tester.pump();

    expect(_requestQrData(tester), 'zcash:$_shieldedAddress?amount=0.5');

    await tester.tap(find.byKey(const ValueKey('request_copy_link_button')));
    await tester.pump();
    await tester.pump();

    expect(copied, ['zcash:$_shieldedAddress?amount=0.5']);
    expect(find.text('Request link copied'), findsOneWidget);
  });

  testWidgets('writes the request QR where the save dialog pointed it', (
    tester,
  ) async {
    // Synchronous file APIs throughout: a real async I/O future created
    // inside the test zone never completes outside runAsync.
    final directory = Directory.systemTemp.createTempSync('vizor-request');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    final target =
        '${directory.path}${Platform.pathSeparator}picked-request.png';
    final suggested = <String>[];

    await _saveRequestQr(
      tester,
      picker: ({required String suggestedName}) async {
        suggested.add(suggestedName);
        return target;
      },
    );

    expect(suggested, ['vizor-request-0.5.png']);
    final saved = File(target);
    expect(saved.existsSync(), isTrue);
    expect(saved.readAsBytesSync().take(4), [
      0x89,
      0x50,
      0x4E,
      0x47,
    ], reason: 'the saved file is a PNG');
    expect(
      find.textContaining('QR image saved to ${_folderName(directory.path)}'),
      findsOneWidget,
    );
  });

  testWidgets('says nothing when the save dialog is cancelled', (tester) async {
    final directory = Directory.systemTemp.createTempSync('vizor-request');
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });

    await _saveRequestQr(
      tester,
      picker: ({required String suggestedName}) async => null,
    );

    expect(directory.listSync(), isEmpty);
    expect(find.textContaining('QR image saved to'), findsNothing);
    expect(find.textContaining("We couldn't save the QR image"), findsNothing);
  });

  testWidgets('reports a failing save dialog without the raw exception', (
    tester,
  ) async {
    await _saveRequestQr(
      tester,
      picker: ({required String suggestedName}) async =>
          throw StateError('no panel'),
    );

    final toast = tester.widget<AppToast>(find.byType(AppToast));
    expect(
      toast.message,
      "We couldn't save the QR image. Try another folder, or copy the request "
      'link instead.',
    );
    // The diagnostic belongs in the log, not on a two-line toast.
    expect(toast.message, isNot(contains('no panel')));
    expect(toast.message, isNot(contains('StateError')));
    // A failure must not arrive under the success check.
    expect(toast.tone, AppToastTone.destructive);
    expect(toast.iconName, AppIcons.cancel);
    expect(find.textContaining('QR image saved to'), findsNothing);
  });

  // Initialize the Rust mock only for these final tests.
  registerPrivateReceiveKeyTests((tester, sync, overrides) async {
    await tester.binding.setSurfaceSize(const Size(1120, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _receiveHarness(
        bootstrap: _hardwareBootstrap,
        sync: sync,
        extraOverrides: [
          postQuantumActiveProvider.overrideWithValue(true),
          ...overrides,
        ],
      ),
    );
  });
}

/// Drives the request modal to its result step and taps "Save QR image" with
/// [picker] standing in for the platform save dialog.
Future<void> _saveRequestQr(
  WidgetTester tester, {
  required RequestQrSaveLocationPicker picker,
}) async {
  await tester.binding.setSurfaceSize(const Size(1512, 982));
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
  });

  await tester.pumpWidget(
    _receiveHarness(
      extraOverrides: [
        zecLiveUsdUnitPriceProvider.overrideWithValue(70),
        requestQrSaveLocationPickerProvider.overrideWith((_, _) => picker),
      ],
    ),
  );
  await tester.pump();
  await tester.pump();

  await _openRequestMenu(tester);
  await tester.tap(find.byKey(const ValueKey('receive_request_button')));
  await tester.pump();
  await tester.enterText(
    find.byKey(const ValueKey('request_amount_field')),
    '0.5',
  );
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('request_next_button')));
  await tester.pump();

  await tester.runAsync(() async {
    await tester.tap(find.byKey(const ValueKey('request_save_qr_button')));
    await tester.pump();
    // Encoding and the save hand-off use real async work. Wait for the button
    // to finish instead of assuming a loaded machine completes it in 200 ms.
    final button = find.descendant(
      of: find.byKey(const ValueKey('request_save_qr_button')),
      matching: find.byType(AppButton),
    );
    final elapsed = Stopwatch()..start();
    while (tester.widget<AppButton>(button).onPressed == null &&
        elapsed.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
    expect(tester.widget<AppButton>(button).onPressed, isNotNull);
  });
  await tester.pump();
}

String _requestQrData(WidgetTester tester) {
  return tester.widget<RequestQrSurface>(find.byType(RequestQrSurface)).data;
}

String _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data!;

/// What the message editor actually holds, not what the draft was given.
String _requestMessageFieldText(WidgetTester tester) {
  return tester
      .widget<EditableText>(
        find.descendant(
          of: find.byKey(const ValueKey('request_message_field')),
          matching: find.byType(EditableText),
        ),
      )
      .controller
      .text;
}

AppButton _button(WidgetTester tester, String key) =>
    tester.widget<AppButton>(find.byKey(ValueKey(key)));

String _folderName(String path) =>
    path.split(Platform.pathSeparator).where((s) => s.isNotEmpty).last;

Finder _findAddressRichText(String fragment) {
  return find.byWidgetPredicate(
    (widget) =>
        widget is RichText && widget.text.toPlainText().contains(fragment),
  );
}

Finder _findAppIcon(String iconName) {
  return find.byWidgetPredicate(
    (widget) => widget is AppIcon && widget.name == iconName,
  );
}

Finder _findRenewShieldedAddressButton() {
  return find.byKey(const ValueKey('receive_renew_shielded_address_button'));
}

Widget _receiveHarness({
  AppBootstrapState? bootstrap,
  FakeSyncNotifier? sync,
  ReceiveAddressService Function(Ref ref)? receiveAddressService,
  AppThemeData themeData = AppThemeData.light,
  List<Override> extraOverrides = const [],
}) {
  final effectiveBootstrap = bootstrap ?? _bootstrap;
  final router = GoRouter(
    initialLocation: '/receive',
    routes: [
      GoRoute(path: '/receive', builder: (_, _) => const ReceiveScreen()),
      GoRoute(
        path: '/activity',
        builder: (_, _) => const Text('activity route'),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, _) => const Text('settings route'),
      ),
    ],
  );

  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(effectiveBootstrap),
      syncProvider.overrideWith(
        () =>
            sync ??
            FakeSyncNotifier(
              _syncedStateFor(effectiveBootstrap.initialAccountState),
            ),
      ),
      receiveAddressServiceProvider.overrideWith(
        receiveAddressService ?? _FakeReceiveAddressService.new,
      ),
      ...extraOverrides,
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: themeData, child: child!),
    ),
  );
}

SyncState _syncedStateFor(AccountState accountState) {
  return SyncState(
    accountUuid: accountState.activeAccountUuid,
    hasAccountScopedData: true,
    percentage: 1,
  );
}

Widget _receiveRaceHarness({
  required AppBootstrapState bootstrap,
  required ReceiveAddressService Function(Ref ref) receiveAddressService,
  required AccountNotifier Function() accountNotifier,
}) {
  final router = GoRouter(
    initialLocation: '/receive',
    routes: [
      GoRoute(path: '/receive', builder: (_, _) => const ReceiveScreen()),
      GoRoute(path: '/send', builder: (_, _) => const Text('send route')),
    ],
  );

  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(bootstrap),
      syncProvider.overrideWith(FakeSyncNotifier.new),
      receiveAddressServiceProvider.overrideWith(receiveAddressService),
      accountProvider.overrideWith(accountNotifier),
    ],
    child: MaterialApp.router(
      localizationsDelegates: appLocalizationsDelegates,
      routerConfig: router,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
    ),
  );
}

final _bootstrap = AppBootstrapState(
  initialLocation: '/receive',
  initialAccountState: const AccountState(
    accounts: [AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0)],
    activeAccountUuid: 'account-1',
    activeAddress: _shieldedAddress,
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _twoAccountBootstrap = AppBootstrapState(
  initialLocation: '/receive',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(uuid: 'account-1', name: 'Account 1', order: 0),
      AccountInfo(uuid: 'account-2', name: 'Account 2', order: 1),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: _accountOneAddress,
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _hardwareBootstrap = AppBootstrapState(
  initialLocation: '/receive',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Keystone Vault',
        order: 0,
        isHardware: true,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: _shieldedAddress,
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

final _ledgerBootstrap = AppBootstrapState(
  initialLocation: '/receive',
  initialAccountState: const AccountState(
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Ledger Vault',
        order: 0,
        isHardware: true,
        hardwareSignerKind: HardwareSignerKind.ledger,
      ),
    ],
    activeAccountUuid: 'account-1',
    activeAddress: _shieldedAddress,
  ),
  initialSyncSnapshot: AppSyncSnapshot.empty,
  network: 'main',
  rpcEndpointConfig: defaultRpcEndpointConfig('main'),
  themeMode: ThemeMode.system,
  privacyModeEnabled: false,
  isPasswordConfigured: true,
  isUnlocked: true,
  passwordRotationRecoveryFailed: false,
);

const _shieldedAddress =
    'u1testshieldedaddress000000000000000000000000000000000000000000000000000';
const _renewedShieldedAddress = orchardReceiveAddress;
const _transparentAddress =
    't1testtransparentaddress111111111111111111111111111111111111';
const _freshTransparentAddress =
    't1freshtransparentaddress222222222222222222222222222222222222';
const _accountOneAddress = 'u1accountone-stale';
const _accountTwoAddress = 'u1accounttwo-current';

class _PrivateServerFailed extends BonsaiReceiveAddressNotifier {
  _PrivateServerFailed(
    super.accountUuid, [
    this.error = 'private post-quantum discovery failed: incompatible server',
  ]);
  final String error;
  var retries = 0;

  @override
  AsyncValue<String> build() => AsyncError(error, StackTrace.current);

  @override
  Future<void> retryAddress() async => retries++;
}

class _MissingLedgerKey extends BonsaiReceiveAddressNotifier {
  _MissingLedgerKey(super.accountUuid);

  @override
  AsyncValue<String> build() => AsyncError(
    const HardwareAddressPreparationRequired(),
    StackTrace.current,
  );
}

class _MissingKeystoneKeys extends BonsaiReceiveAddressNotifier {
  _MissingKeystoneKeys(super.accountUuid);

  @override
  AsyncValue<String> build() =>
      AsyncError(const KeystoneBonsaiKeysNeeded(), StackTrace.current);
}

class _FakeReceiveAddressService extends ReceiveAddressService {
  _FakeReceiveAddressService(super.ref);

  int transparentReceiveLoads = 0;
  String transparentReceiveAddress = _transparentAddress;

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async {
    return currentShieldedAddress ?? _shieldedAddress;
  }

  @override
  String? getCachedTransparentAddress(String accountUuid) {
    return _transparentAddress;
  }

  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async {
    transparentReceiveLoads++;
    return transparentReceiveAddress;
  }

  @override
  Future<String> renewShieldedAddress({required String accountUuid}) async {
    return _shieldedAddress;
  }
}

class _LedgerReceiveService extends _FakeReceiveAddressService {
  _LedgerReceiveService(super.ref, this.failure);
  final Object failure;
  final approval = Completer<void>();
  int requests = 0;

  @override
  Future<String?> readCachedBonsaiReceiveAddress(String accountUuid) async =>
      null;

  @override
  Future<String> prepareBonsaiReceiveAddress(
    String accountUuid, {
    HardwareKeyPolicy policy = HardwareKeyPolicy.storedOnly,
  }) async {
    expect(policy, HardwareKeyPolicy.userInitiated);
    if (++requests == 1) {
      await approval.future;
      throw failure;
    }
    return _transparentAddress;
  }
}

class _FailingReceiveAddressService extends _FakeReceiveAddressService {
  _FailingReceiveAddressService(super.ref);

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) async {
    throw StateError('shielded address is unavailable');
  }
}

class _RecordingReceiveAddressService extends _FakeReceiveAddressService {
  _RecordingReceiveAddressService(super.ref);

  String? renewedAccountUuid;

  @override
  Future<String> renewShieldedAddress({required String accountUuid}) async {
    renewedAccountUuid = accountUuid;
    return _renewedShieldedAddress;
  }
}

class _DelayedTransparentReceiveAddressService
    extends _FakeReceiveAddressService {
  _DelayedTransparentReceiveAddressService(super.ref);

  final _transparentRefresh = Completer<String>();

  @override
  Future<String> loadTransparentReceiveAddress({required String accountUuid}) {
    transparentReceiveLoads++;
    return _transparentRefresh.future;
  }

  void completeTransparentRefresh() {
    _transparentRefresh.complete(_freshTransparentAddress);
  }
}

class _UncachedDelayedTransparentReceiveAddressService
    extends _DelayedTransparentReceiveAddressService {
  _UncachedDelayedTransparentReceiveAddressService(super.ref);

  @override
  String? getCachedTransparentAddress(String accountUuid) => null;
}

class _RacyReceiveAddressService extends ReceiveAddressService {
  _RacyReceiveAddressService(super.ref);

  final _pending = <String, Completer<String>>{};

  bool hasPending(String accountUuid) => _pending.containsKey(accountUuid);

  void complete(String accountUuid, String address) {
    _pending.remove(accountUuid)?.complete(address);
  }

  void fail(String accountUuid, Object error) {
    _pending.remove(accountUuid)?.completeError(error);
  }

  @override
  Future<String> loadShieldedAddress({
    required String accountUuid,
    String? currentShieldedAddress,
  }) {
    return _pending.putIfAbsent(accountUuid, Completer<String>.new).future;
  }

  @override
  String? getCachedTransparentAddress(String accountUuid) => null;

  @override
  Future<String> loadTransparentReceiveAddress({
    required String accountUuid,
  }) async {
    return 't1transparent-$accountUuid';
  }

  @override
  Future<String> renewShieldedAddress({required String accountUuid}) {
    return loadShieldedAddress(accountUuid: accountUuid);
  }
}

class _FakeAccountNotifier extends AccountNotifier {
  _FakeAccountNotifier(this.initialState, this.addresses);

  final AccountState initialState;
  final Map<String, String?> addresses;

  @override
  FutureOr<AccountState> build() => initialState;

  @override
  Future<void> switchAccount(String uuid) async {
    final prev = state.value ?? initialState;
    state = AsyncData(
      AccountState(
        accounts: prev.accounts,
        activeAccountUuid: uuid,
        activeAddress: addresses[uuid],
      ),
    );
  }
}

Future<void> _openRequestMenu(WidgetTester tester) async {
  if (find.byKey(const ValueKey('receive_request_button')).evaluate().isEmpty) {
    await tester.tap(find.byKey(const ValueKey('receive_options')));
    await tester.pumpAndSettle();
  }
}
