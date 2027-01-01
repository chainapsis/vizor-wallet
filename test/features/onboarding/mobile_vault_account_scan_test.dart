@Tags(['mobile'])
library;

import 'dart:typed_data';
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/mobile_address_scan_card.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/mobile_address_scan_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/rust/api/vault.dart' as native;
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_scan_camera.dart';
import '../../support/vault_onboarding_test_support.dart';
import '../../support/vault_test_async.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import '../../support/vault_ui_capture.dart';

import 'vault_account_scan_screen_test.dart' show registerAccountRescanTests;

void main() {
  registerAccountRescanTests();
  setUpAll(loadFigmaCompareFonts);
  for (final locale in [const Locale('ko'), const Locale('zh')]) {
    testWidgets(
      'duplicate account action remains reachable at 200% in $locale',
      (tester) async {
        final l10n = lookupAppLocalizations(locale);
        final api = ScanApi()..response = Completer();
        final h = await mount(
          tester,
          locale: locale,
          size: const Size(320, 568),
          textScale: 2,
          api: api,
          existingAccountLookup: (_) async => const native.VaultAccountMatch(
            accountUuid: 'matched',
            hardwareSignerKind: 'keystone',
          ),
        );
        h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
        api.response!.complete(complete(quantumSafeKeys: 1));
        h.cameras.first.stopped.complete(true);
        await settle(tester);
        expect(
          find.text(l10n.vaultExistingHardwareAccount('Keystone')),
          findsOneWidget,
        );
        final open = find.text(l10n.vaultOpenAccount);
        await tester.ensureVisible(open);
        await settle(tester);
        await tester.tap(open);
        await settle(tester);
        expect(find.text('Home route'), findsOneWidget);
      },
    );
  }

  for (final viewport in [
    (size: const Size(375, 812), scale: 1.0),
    (size: const Size(411, 914), scale: 1.0),
    (size: const Size(320, 568), scale: 2.0),
  ]) {
    testWidgets(
      'Vault caption clears the QR guide at ${viewport.size} scale=${viewport.scale}',
      (tester) async {
        final camera = Camera()..initialization.complete();
        await mount(
          tester,
          camera: camera,
          size: viewport.size,
          textScale: viewport.scale,
          theme: AppThemeData.dark,
          themedScaffold: true,
        );
        final guide = tester.getRect(find.byType(MobileScanViewfinderCorners));
        final card = tester.getRect(find.byType(MobileAddressScanCardContent));
        void checkCaption(String label) {
          final caption = tester.getRect(find.text(label));
          expect(
            caption.top,
            greaterThanOrEqualTo(guide.bottom + AppSpacing.sm),
          );
          expect(caption.bottom, lessThan(card.bottom));
        }

        checkCaption('Scan the Vizor Vault account QR');
        camera.stream.add(Uint8List.fromList([8, 1, 16, 1]));
        await settle(tester);
        checkCaption('Scanning... 50%');
        await saveVaultUiCapture(
          tester,
          find.byKey(const ValueKey('vault_scan_capture')),
          'scan-mobile-${viewport.size.width.toInt()}-progress',
        );
      },
    );
    for (final dark in [false, true]) {
      for (final denied in [false, true]) {
        testWidgets(
          'account scanner stays reachable ${viewport.size} scale=${viewport.scale} dark=$dark denied=$denied',
          (tester) async {
            final camera = Camera();
            if (denied) {
              camera.running = false;
              camera.failure = VaultCameraFailure.permissionDenied;
              camera.release();
            } else {
              camera.initialization.complete();
            }
            await mount(
              tester,
              camera: camera,
              size: viewport.size,
              textScale: viewport.scale,
              theme: dark ? AppThemeData.dark : AppThemeData.light,
              themedScaffold: true,
            );
            expect(
              find.bySemanticsLabel('Close scanner').hitTestable(),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            await saveVaultUiCapture(
              tester,
              find.byKey(const ValueKey('vault_scan_capture')),
              'scan-mobile-${viewport.size.width.toInt()}-${dark ? 'dark' : 'light'}-${viewport.scale}x-${denied ? 'denied' : 'waiting'}',
            );
          },
        );
      }
    }
  }

  testWidgets(
    'future account QR asks for an update without creating an account',
    (tester) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(tester, api: api, size: const Size(393, 852));
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(
        const native.VaultAccountScanResult(
          status: 'update_required',
          uniqueParts: 0,
          sourceParts: 0,
        ),
      );
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text('Update Vizor to read this QR.'), findsOneWidget);
      expect(h.confirmation, isNull);
      expect(
        find.bySemanticsLabel('Close scanner').hitTestable(),
        findsOneWidget,
      );
    },
  );

  for (final denied in [false, true]) {
    testWidgets(
      'camera error keeps the pinned close and retires before Back: denied=$denied',
      (tester) async {
        final camera = Camera()
          ..running = false
          ..failure = denied
              ? VaultCameraFailure.permissionDenied
              : VaultCameraFailure.unavailable;
        camera.release();
        final h = await mount(
          tester,
          camera: camera,
          pushScan: true,
          size: const Size(393, 852),
        );
        expect(
          find.bySemanticsLabel('Close scanner').hitTestable(),
          findsOneWidget,
        );
        await tester.tap(find.byType(MobileScanCloseButton));
        await settle(tester);
        await tester.pumpAndSettle();
        expect(find.text('Hardware wallets route'), findsOneWidget);
        expect(camera.retireCalls, 1);
        expect(h.api.opened, isEmpty);
      },
    );
  }
  testWidgets(
    'account confirmation covers a stopped scan and Back opens fresh owners',
    (tester) async {
      final api = ScanApi()..response = Completer();
      final h = await mount(tester, api: api, size: const Size(390, 844));
      h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
      api.response!.complete(complete());
      await settle(tester);
      expect(h.confirmation, isNull);
      h.cameras.first.stopped.complete(true);
      await settle(tester);
      expect(find.text('Account route'), findsOneWidget);
      expect(h.confirmation!.draft.canonicalBytes, [1, 2, 3]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(h.cameras, hasLength(1));
      expect(api.opened, ['test']);
      h.router.pop();
      await settle(tester);
      expect(h.cameras, hasLength(2));
      expect(api.opened, ['test', 'test']);
      expect(find.text('Scan the Vizor Vault account QR'), findsOneWidget);
    },
  );

  testWidgets('pop waits for the exact restore parse before restarting', (
    tester,
  ) async {
    final gate = Completer<String?>();
    final api = ScanApi()..response = Completer();
    final h = await mount(tester, api: api, restoreGate: gate);
    h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
    api.response!.complete(complete());
    h.cameras.first.stopped.complete(true);
    await settle(tester);
    expect(find.text('Account route'), findsOneWidget);
    h.router.pop();
    await settle(tester);
    expect(h.cameras, hasLength(1));
    expect(api.opened, ['test']);
    gate.complete(null);
    await settle(tester);
    expect(h.cameras, hasLength(2));
    expect(api.opened, ['test', 'test']);
  });

  testWidgets('system pop without restore parsing opens a fresh scan', (
    tester,
  ) async {
    final api = ScanApi()..response = Completer();
    final h = await mount(tester, api: api);
    h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
    api.response!.complete(complete());
    h.cameras.first.stopped.complete(true);
    await settle(tester);
    expect(find.text('Account route'), findsOneWidget);
    expect(await drive(tester, h.router.routerDelegate.popRoute()), isTrue);
    await settle(tester);
    expect(h.cameras, hasLength(2));
    expect(api.opened, ['test', 'test']);
    expect(find.text('Scan the Vizor Vault account QR'), findsOneWidget);
  });

  for (final stopped in [true, false]) {
    testWidgets('repeated system Back waits for camera ACK: stopped=$stopped', (
      tester,
    ) async {
      final h = await mount(tester, pushScan: true);
      expect(await drive(tester, h.router.routerDelegate.popRoute()), isTrue);
      await settle(tester);
      for (var attempt = 0; attempt < 2; attempt++) {
        expect(await drive(tester, h.router.routerDelegate.popRoute()), isTrue);
        await settle(tester);
        expect(find.text('Hardware wallets route'), findsNothing);
      }
      h.cameras.first.stopped.complete(stopped);
      await settle(tester);
      expect(h.api.closed, ['owner-1']);
      if (stopped) {
        expect(find.text('Hardware wallets route'), findsOneWidget);
      } else {
        expect(find.text('Hardware wallets route'), findsNothing);
        expect(
          find.text('Camera cleanup failed. Close and reopen Vizor.'),
          findsOneWidget,
        );
        // Dropping the camera field cannot lose its failed retirement receipt.
        expect(await drive(tester, h.router.routerDelegate.popRoute()), isTrue);
        await settle(tester);
        expect(find.text('Hardware wallets route'), findsNothing);
        expect(h.cameras, hasLength(1));
      }
    });
  }

  testWidgets('a newer route during the allowed Back frame wins', (
    tester,
  ) async {
    final h = await mount(tester, pushScan: true);
    expect(await drive(tester, h.router.routerDelegate.popRoute()), isTrue);
    await settle(tester);
    h.cameras.first.stopped.complete(true);
    // Finish asynchronous retirement without rendering the permitted pop yet.
    for (var turn = 0; turn < 10; turn++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    unawaited(h.router.push('/elsewhere'));
    await settle(tester);
    expect(find.text('Other route'), findsOneWidget);
    expect(h.router.canPop(), isTrue);
  });

  for (final immediate in [true, false]) {
    testWidgets(
      'pop then outgoing navigation never reuses a retired camera receipt: immediate=$immediate',
      (tester) async {
        final api = ScanApi()..response = Completer();
        final h = await mount(tester, api: api, size: const Size(390, 844));
        h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
        api.response!.complete(complete());
        h.cameras.first.stopped.complete(true);
        await settle(tester);
        expect(find.text('Account route'), findsOneWidget);
        h.router.pop();
        if (!immediate) {
          await settle(tester);
          expect(h.cameras, hasLength(2));
        }
        h.router.go('/elsewhere');
        await settle(tester);
        if (immediate) {
          expect(h.cameras, hasLength(1));
        } else {
          expect(find.text('Other route'), findsNothing);
          expect(api.closed, ['owner-2']);
          h.cameras[1].stopped.complete(true);
          await settle(tester);
        }
        expect(find.text('Other route'), findsOneWidget);
      },
    );
  }
  for (final light in [false, true]) {
    testWidgets(
      'mobile scan error stays reachable at 320px and 200 percent text: light=$light',
      (tester) async {
        final camera = Camera()..running = false;
        camera.release();
        final semantics = tester.ensureSemantics();
        await mount(
          tester,
          camera: camera,
          size: const Size(320, 568),
          textScale: 2,
          theme: light ? AppThemeData.light : AppThemeData.dark,
        );
        expect(find.text('Camera unavailable'), findsOneWidget);
        await tester.ensureVisible(find.text('Try again'));
        await settle(tester);
        expect(find.bySemanticsLabel('Try again'), findsOneWidget);
        expect(tester.takeException(), isNull);
        semantics.dispose();
        await capture(
          tester,
          'vault-scan-mobile-error-${light ? 'light' : 'dark'}',
        );
      },
    );
  }
  testWidgets('mobile scan uses the Keystone scan step chrome', (tester) async {
    await mount(tester, size: const Size(393, 852));
    expect(find.text('Scan QR Code'), findsOneWidget);
    expect(find.text('Prepare your Vizor Vault'), findsOneWidget);
    expect(find.text('Scan the Vizor Vault account QR'), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
    // The vault camera has no torch control, so the glyph stays hidden.
    expect(find.bySemanticsLabel('Toggle flashlight'), findsNothing);
    expect(find.textContaining('Connect wallet'), findsNothing);
    expect(find.textContaining('viewing access'), findsNothing);
  });

  testWidgets('mobile scan reports progress from the decoded parts', (
    tester,
  ) async {
    final h = await mount(tester, size: const Size(393, 852));
    h.cameras.first.stream.add(Uint8List.fromList([8, 1, 16, 1]));
    await tester.pump();
    await tester.pump();
    await capture(tester, 'reduced-motion');
    // The fixture disables animations. No frame time has elapsed.
    expect(find.text('Scanning... 50%'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(MobileAddressScanCardContent),
        matching: find.byType(TweenAnimationBuilder<double>),
      ),
      findsNothing,
    );
    await settle(tester);
    expect(find.text('Scanning... 50%'), findsOneWidget);
    expect(find.text('Scan the Vizor Vault account QR'), findsNothing);
  });

  testWidgets('mobile Try again restarts the vault camera owner', (
    tester,
  ) async {
    final camera = Camera()..running = false;
    camera.release();
    final h = await mount(tester, camera: camera, size: const Size(393, 852));
    expect(find.byKey(const ValueKey('vault_scan_error_card')), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-camera')), findsNothing);
    expect(h.api.opened, isEmpty);
    await tester.tap(find.text('Try again'));
    await settle(tester);
    expect(h.cameras, hasLength(2));
    expect(h.api.opened, ['test']);
    expect(find.text('Scan the Vizor Vault account QR'), findsOneWidget);
  });

  testWidgets('mobile scan failures keep the camera closed until retry', (
    tester,
  ) async {
    final api = ScanApi()..openFails = true;
    final h = await mount(tester, api: api, size: const Size(393, 852));
    h.cameras.first.stopped.complete(true);
    await settle(tester);
    expect(find.byKey(const ValueKey('vault_scan_error_card')), findsOneWidget);
    expect(
      find.text('Could not start the scanner. Try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('private native diagnostics'), findsNothing);
    expect(find.byKey(const ValueKey('fake-camera')), findsNothing);
    api.openFails = false;
    await tester.tap(find.byKey(const ValueKey('vault_scan_retry')));
    await settle(tester);
    expect(h.cameras, hasLength(2));
    expect(find.text('Scan the Vizor Vault account QR'), findsOneWidget);
  });

  testWidgets('mobile waiting scan uses the actual token/font layout', (
    tester,
  ) async {
    await mount(tester, size: const Size(390, 844));
    expect(find.text('Scan the Vizor Vault account QR'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await capture(tester, 'vault-scan-mobile-waiting');
  });
}

Future<void> capture(WidgetTester tester, String name) async {
  final directory = Platform.environment['VIZOR_VAULT_CAPTURE_DIR'];
  if (directory == null) return;
  final target = find.byKey(const ValueKey('vault_scan_capture'));
  final boundary = tester.renderObject<RenderRepaintBoundary>(target);
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(directory).create(recursive: true);
      await File(
        '$directory/$name.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
