import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:zcash_wallet/src/rust/frb_generated.dart' show RustLib;

import 'package:zcash_wallet/src/rust/wallet/vault/qr_transport.dart';

import '../../figma_compare/figma_compare_font_loader.dart';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart'
    show MobileScannerState, TorchState;
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:zcash_wallet/src/core/formatting/vault_qr_frame.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/core/widgets/scan_progress_caption.dart';
import 'package:zcash_wallet/src/core/widgets/mobile/sync_keep_awake_native_host.dart';
import 'package:zcash_wallet/src/app_bootstrap.dart';
import 'package:zcash_wallet/src/core/config/rpc_endpoint_config.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import 'package:zcash_wallet/src/services/native_screen_awake.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_pczt_qr_stage.dart';
import 'package:zcash_wallet/src/features/airgapped_signing/widgets/airgapped_signing_modal.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/l10n/l10n.dart';
import 'package:zcash_wallet/src/core/l10n/locale_typography.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/motion/platform_reduce_motion_scope.dart';
import 'package:zcash_wallet/src/core/navigation/mobile_page.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_scan_camera.dart';
import 'package:zcash_wallet/src/features/send/models/send_funding.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_sign_dialog.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_desktop_signing.dart';
import 'package:zcash_wallet/src/providers/account_provider.dart';
import 'package:zcash_wallet/src/providers/signer_capabilities.dart';
import 'package:zcash_wallet/src/rust/api/vault_batch.dart';
import 'package:zcash_wallet/src/rust/api/vault_send.dart';

import '../../fakes/fake_sync_notifier.dart';
import '../../support/hover_cursor.dart';
import '../../support/vault_ui_capture.dart';
import '../../support/test_l10n.dart';

class _Payment implements VaultPayment {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DenseTransport extends _Transport {
  _DenseTransport(this.bytes);
  final int bytes;
  @override
  Future<Uint8List> requestFrame({
    required int index,
    required bool lowDensity,
  }) async => Uint8List.fromList([8, 1, 16, 4, ...List.filled(bytes, 0xab)]);
}

class _Transport implements VaultRoundTransport {
  final reads = <(int, bool)>[];
  Completer<Uint8List>? pending;
  bool canReduce = false;
  @override
  Future<VaultRequestPlayback> requestPlayback() async {
    final count = canReduce ? (_mobile ? 4 : 2) : 1;
    return VaultRequestPlayback(
      frameCount: count,
      cycleLength: canReduce ? count * 2 : 1,
      lowDensityFrameCount: canReduce ? count * 2 : 0,
      lowDensityCycleLength: canReduce ? count * 4 : 0,
    );
  }

  final received = <int>[];
  bool closed = false;
  @override
  Future<Uint8List> requestFrame({
    required int index,
    required bool lowDensity,
  }) async {
    reads.add((index, lowDensity));
    if (pending case final wait?) return wait.future;
    final size = _mobile ? (lowDensity ? 210 : 394) : (lowDensity ? 394 : 764);
    return Uint8List.fromList([
      8,
      1,
      16,
      4,
      index,
      if (canReduce) ...List.generate(size - 5, (i) => (i * 61 + index) % 256),
    ]);
  }

  @override
  Future<void> cancel() async {
    closed = true;
  }

  @override
  Future<VaultRoundResponseProgress> receiveResponseFrame({
    required List<int> frame,
  }) async {
    received.add(frame.single);
    return VaultRoundResponseProgress(
      uniqueFragments: frame.single,
      expectedFragments: 2,
      nativeReceipt: false,
      response: frame.single == 2 ? Uint8List.fromList([42]) : null,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NativeReceiptTransport extends _Transport {
  @override
  Future<VaultRoundResponseProgress> receiveResponseFrame({
    required List<int> frame,
  }) async {
    received.add(frame.single);
    return const VaultRoundResponseProgress(
      uniqueFragments: 1,
      expectedFragments: 1,
      nativeReceipt: true,
      response: null,
    );
  }
}

class _NativeReceiptPayment extends _Payment {
  final transport = _NativeReceiptTransport();
  final approvals = <(VaultRoundTransport, Uint8List?)>[];

  @override
  Future<VaultRoundPlan> request() async => _plan(transport);

  @override
  Future<bool> accept({
    required VaultRoundTransport transport,
    Uint8List? response,
  }) async {
    approvals.add((transport, response));
    return true;
  }
}

class _ErrorResponseTransport extends _Transport {
  _ErrorResponseTransport(this.error);
  final Object error;

  @override
  Future<VaultRoundResponseProgress> receiveResponseFrame({
    required List<int> frame,
  }) async => Error.throwWithStackTrace(error, StackTrace.current);
}

class _RetryableResponseTransport extends _Transport {
  @override
  Future<VaultRoundResponseProgress> receiveResponseFrame({
    required List<int> frame,
  }) async {
    if (frame.single == 0xff) {
      throw VaultRoundTransportError.invalidResponse;
    }
    return super.receiveResponseFrame(frame: frame);
  }
}

class _Camera implements VaultSigningCamera {
  @override
  final ValueNotifier<MobileScannerState> scannerState = ValueNotifier(
    const MobileScannerState.uninitialized().copyWith(
      isRunning: true,
      torchState: TorchState.off,
    ),
  );
  int torchCalls = 0;
  @override
  Future<void> toggleTorch() async {
    torchCalls++;
  }

  final source = StreamController<Uint8List>.broadcast(sync: true);
  final startup = Completer<void>();
  @override
  Future<void> get initialized => startup.future;
  @override
  bool isRunning = false;
  @override
  VaultCameraFailure failure = VaultCameraFailure.unavailable;
  @override
  Stream<Uint8List> get frames => source.stream;
  @override
  Widget get view =>
      const ColoredBox(key: ValueKey('preview'), color: Color(0xff36404c));
  bool stopped = false;
  @override
  Future<bool> retire() async {
    stopped = true;
    // The real camera awaits controller retirement before closing the stream.
    await Future<void>.value();
    await source.close();
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

VaultRoundPlan _plan(
  VaultRoundTransport transport, {
  int number = 1,
  int count = 1,
}) => VaultRoundPlan(
  transport: transport,
  roundNumber: number,
  roundCount: count,
  originalCount: count,
);

const _mobile = kAppFormFactor == AppFormFactor.mobile;
String _next(AppLocalizations l) =>
    _mobile ? l.commonNextStep : l.vaultDesktopResponseAction;

void _expectHalf(WidgetTester tester) {
  if (_mobile) {
    expect(
      tester
          .widget<ScanProgressCaption>(find.byType(ScanProgressCaption))
          .percent,
      50,
    );
  } else {
    expect(find.text(testL10n.keystoneScanProgress(50)), findsNothing);
    expect(
      find.bySemanticsLabel(testL10n.keystoneScanProgress(50)),
      findsOneWidget,
    );
    expect(
      tester
          .widget<VaultDesktopScanner>(find.byType(VaultDesktopScanner))
          .percent,
      50,
    );
  }
}

void _cameraReturnTests() {
  const mobile = kAppFormFactor == AppFormFactor.mobile;
  const platform = mobile ? 'mobile' : 'desktop';
  for (final (language, large) in [
    ('en', false),
    if (!mobile) ('ko', false),
    if (!mobile) ('zh', false),
    ('en', true),
    ('ko', true),
    ('zh', true),
  ]) {
    testWidgets('camera return $platform $language large=$large', (
      tester,
    ) async {
      tester.view.physicalSize = mobile
          ? (large ? const Size(320, 568) : const Size(390, 844))
          : (large ? const Size(800, 600) : const Size(1080, 720));
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(loadFigmaCompareFonts);
      final locale = Locale(language);
      final l = lookupAppLocalizations(locale);
      const boundary = ValueKey('signing-page');
      final theme = large ? AppThemeData.dark : AppThemeData.light;
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: locale,
            supportedLocales: appSupportedLocales(),
            localizationsDelegates: appLocalizationsDelegates,
            builder: (context, child) => AppTheme(
              data: theme,
              child: MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
                child: LocaleTypography(child: child!),
              ),
            ),
            home: Scaffold(
              backgroundColor: theme.colors.background.window,
              body: const Center(child: Text('Review')),
            ),
          ),
        ),
      );
      Future<void> capture(String state) => saveVaultUiCapture(
        tester,
        find.byKey(boundary),
        '$platform-$language-${large ? "large" : "normal"}-$state',
        settle: false,
      );
      Future<void> press(String label) async {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pump();
        expect(target.hitTestable(), findsOneWidget);
        await tester.tap(target);
        await tester.pump();
      }

      if (!large) {
        final reference = showVaultSigningPage(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => ProviderScope(
            child: Scaffold(
              backgroundColor: mobile
                  ? theme.colors.background.window
                  : Colors.transparent,
              body: mobile
                  ? MobileKeystonePcztSigningFlow(
                      title: l.commonConfirmWithKeystone,
                      description: l.commonKeystoneScanTransaction,
                      preparePczt: (_, _) async =>
                          MobileKeystonePcztSigningPayload(
                            urParts: const ['UR:SYNTHETIC/1-10/ABCDEFGH'],
                            pcztWithProofs: Future.value(const [1]),
                          ),
                      onSigned: (_, _, _, _) async {},
                      friendlyError: (_) => 'Failed',
                      forceScannerActiveForTesting: true,
                      scannerBuilder: (_, _, _, _) =>
                          const ColoredBox(color: Color(0xff36404c)),
                    )
                  : Center(
                      child: AirgappedSigningModal(
                        phase: AirgappedSigningModalPhase.ready,
                        title: l.commonConfirmWithKeystone,
                        subtitle: l.commonScanWithYourKeystone,
                        instruction: l.commonKeystoneAfterScan,
                        primaryLabel: l.commonGetSignature,
                        onPrimary: () {},
                        secondaryLabel: l.commonCancel,
                        onSecondary: () {},
                        urParts: const ['UR:SYNTHETIC/1-10/ABCDEFGH'],
                        error: null,
                      ),
                    ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byType(mobile ? MobileSigningRequest : AirgappedSigningModal),
          findsOneWidget,
        );
        await capture('keystone');
        if (mobile) {
          await press(l.commonNextStep);
          expect(find.byType(MobileSigningScanner), findsOneWidget);
          await capture('keystone-scan');
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(await reference, isNull);
      }
      for (final failure in VaultCameraFailure.values) {
        final camera = _Camera()..failure = failure;
        final pending =
            !mobile && failure == VaultCameraFailure.permissionDenied
            ? Completer<VaultRoundPlan>()
            : null;
        final transport = _Transport()..canReduce = large;
        final result = showVaultSigningPage(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => VaultSigningPage(
            valid: () => true,
            camera: () => camera,
            prepare: (_) async => pending?.future ?? _plan(transport),
            accept: (_, _) => throw StateError('Cannot accept before startup'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        if (pending != null) {
          final stage = find.byType(KeystonePcztQrStage);
          final before = tester.getRect(stage);
          final tools = [
            find.descendant(
              of: find.byKey(const ValueKey('keystone_qr_enlarge')),
              matching: find.byType(AppIcon),
            ),
          ];
          for (final tool in tools) {
            expect(Visibility.of(tester.element(tool)), isFalse);
            expect(tool.hitTestable(), findsNothing);
            expect(Focus.of(tester.element(tool)).canRequestFocus, isFalse);
          }
          await capture('preparing');
          pending.complete(_plan(transport));
          await tester.pump();
          await tester.pump();
          expect(tester.getRect(stage), before);
          for (final tool in tools) {
            expect(tool.hitTestable(), findsOneWidget);
            expect(Focus.of(tester.element(tool)).canRequestFocus, isTrue);
          }
        }
        expect(find.byType(Dialog), findsNothing);
        expect(
          tester.getSize(find.byType(VaultSigningPage)),
          tester.view.physicalSize,
        );
        expect(find.byType(KeystonePcztQrStage), findsOneWidget);
        final request = tester.getRect(find.byType(KeystonePcztQrStage));
        final qr = request.size;
        expect(qr.width, closeTo(qr.height, 1e-6));
        expect(qr.width, greaterThan(0));
        expect(
          find.byType(mobile ? MobileSigningRequest : VaultDesktopSigningModal),
          findsOneWidget,
        );
        final modal = find.byKey(const ValueKey('vault_sign_modal'));
        final bounds = mobile ? null : tester.getRect(modal);
        if (!mobile) {
          expect(
            find.bySemanticsLabel(l.ledgerProcedureStep('1', '2')),
            findsOneWidget,
          );
          final viewport = tester.getRect(
            find.byKey(const ValueKey('vault_sign_scrollbar')),
          );
          expect(viewport.right, bounds!.right);
          expect(viewport.contains(request.topLeft), isTrue);
          expect(request.bottom, lessThanOrEqualTo(viewport.bottom));
          expect(find.text('Request QR'), findsNothing);
          expect(find.text(l.vaultDesktopRequestTitle), findsOneWidget);
          expect(find.byTooltip(l.commonCancel).hitTestable(), findsOneWidget);
          if (!large) {
            expect(
              tester.getSize(find.widgetWithText(AppButton, _next(l))).width,
              qr.width,
            );
          }
        }
        expect(find.textContaining('Keystone'), findsNothing);
        expect(
          find.text(
            mobile
                ? l.vaultVizorVaultWillShowTheSameTransaction
                : l.vaultDesktopRequestHint,
          ),
          findsOneWidget,
        );
        if (failure == VaultCameraFailure.permissionDenied) {
          if (!large) {
            expect(transport.reads, hasLength(1));
            expect(
              find.byKey(const ValueKey('vault_qr_playback')),
              findsNothing,
            );
            expect(
              find.byKey(const ValueKey('vault_qr_density')),
              findsNothing,
            );
          }
          await capture('request');
          final instruction = find.text(
            mobile
                ? l.vaultVizorVaultWillShowTheSameTransaction
                : l.vaultDesktopRequestHint,
          );
          await tester.ensureVisible(instruction);
          await tester.pump();
          expect(
            tester.getBottomRight(instruction).dy,
            lessThan(tester.getTopLeft(find.text(_next(l))).dy),
          );
          if (large) await capture('instructions');
        }
        await press(_next(l));
        if (!mobile) {
          expect(tester.getRect(modal), bounds);
          expect(
            find.bySemanticsLabel(l.ledgerProcedureStep('2', '2')),
            findsOneWidget,
          );
          expect(find.text('Signed QR'), findsNothing);
          expect(find.text(l.vaultDesktopResponseTitle), findsOneWidget);
          expect(
            tester.getRect(find.byKey(const ValueKey('preview'))),
            request,
          );
        }
        expect(find.byType(KeystonePcztQrStage), findsNothing);
        expect(find.text(l.vaultCameraPermissionHint), findsOneWidget);
        expect(
          find.byType(mobile ? MobileSigningScanner : VaultDesktopScanner),
          findsOneWidget,
        );
        if (failure == VaultCameraFailure.permissionDenied) {
          await capture('starting');
        }
        camera.isRunning = failure == VaultCameraFailure.unavailable;
        camera.startup.complete();
        if (camera.isRunning) {
          await tester.pump();
          expect(
            find.text(
              mobile
                  ? l.vaultScanTheQROnVizorVault
                  : l.vaultDesktopResponseHint,
            ),
            findsOneWidget,
          );
          if (mobile) {
            expect(
              tester.getSize(find.byKey(const ValueKey('preview'))),
              tester.view.physicalSize,
            );
          }
          if (!large) await capture('ready');
          camera.source.add(Uint8List.fromList([1]));
          await tester.pump();
          await tester.pumpAndSettle();
          if (!mobile) {
            expect(
              tester.getRect(find.byKey(const ValueKey('preview'))),
              request,
            );
          }
          await capture('scanning');
          camera.source.addError(VaultCameraException(failure));
        }
        await tester.pumpAndSettle();
        if (!mobile) expect(tester.getRect(modal), bounds);
        expect(find.text(failure.title(l)), findsOneWidget);
        expect(find.text(failure.message(l)), findsOneWidget);
        expect(camera.stopped, isTrue);
        final retry = find.widgetWithText(AppButton, l.commonTryAgain);
        expect(
          tester.widget<AppButton>(retry).variant,
          AppButtonVariant.secondary,
        );
        if (!large) expect(retry.hitTestable(), findsOneWidget);
        final back = find.text(l.vaultBackToReview);
        expect(back.hitTestable(), findsOneWidget);
        final position = tester.getRect(back);
        await tester.ensureVisible(find.text(failure.message(l)));
        await tester.pump();
        expect(tester.getRect(back), position);
        await capture(failure.name);
        expect(find.text(l.commonCancel), findsNothing);
        await press(l.vaultBackToReview);
        await tester.pumpAndSettle();
        expect(await result, isNull);
        expect(transport.closed, isTrue);
        expect(find.text('Review'), findsOneWidget);
      }
    });
  }
}

void main() {
  test(
    'Vault request QR carries one binary segment, including NUL and high bytes',
    () {
      final image = encodeVaultRequest(
        Uint8List.fromList([8, 1, 16, 4, 255, 0, 128]),
      );
      final expected = QrImage(
        QrCode.fromUint8List(
          data: Uint8List.fromList([8, 1, 16, 4, 255, 0, 128]),
          errorCorrectLevel: QrErrorCorrectLevel.M,
        ),
      );
      expect(image.moduleCount, expected.moduleCount);
      for (var y = 0; y < image.moduleCount; y++) {
        for (var x = 0; x < image.moduleCount; x++) {
          expect(image.isDark(y, x), expected.isDark(y, x));
        }
      }
      expect(
        () =>
            encodeVaultRequest(Uint8List.fromList([8, 1, 16, 5, 255, 0, 128])),
        throwsFormatException,
      );
    },
  );
  if (kAppFormFactor == AppFormFactor.mobile) {
    testWidgets(
      'mobile signing preserves the scanner on a cancelled edge swipe and releases on pop',
      (tester) async {
        final haptics = <Object?>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'HapticFeedback.vibrate') {
            haptics.add(call.arguments);
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: const Scaffold(body: Text('Review')),
          ),
        );
        final camera = _Camera()..isRunning = true;
        final transport = _Transport();
        final result = showVaultSigningPage(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => VaultSigningPage(
            valid: () => true,
            camera: () => camera,
            prepare: (_) async => _plan(transport),
            accept: (_, _) => throw StateError('Unexpected response'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final page = find.byType(VaultSigningPage);
        expect(
          ModalRoute.of(tester.element(page)),
          isA<MobilePageRoute<VaultPayment>>(),
        );
        expect(haptics, ['HapticFeedbackType.lightImpact']);
        await tester.tap(find.text(_next(testL10n)));
        camera.startup.complete();
        await tester.pump();
        camera.source.add(Uint8List.fromList([1]));
        await tester.pumpAndSettle();
        final screen = tester.getRect(page);
        Future<void> swipe(double fraction) async {
          final drag = await tester.startGesture(
            Offset(screen.left + 2, screen.center.dy),
          );
          await drag.moveBy(Offset(screen.width * fraction, 0));
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.getRect(page).left, greaterThan(screen.left));
          await drag.up();
          await tester.pumpAndSettle();
        }

        await swipe(.25);
        expect(tester.getRect(page), screen);
        expect(camera.stopped, isFalse);
        expect(transport.closed, isFalse);
        _expectHalf(tester);
        await swipe(.75);
        expect(find.text('Review').hitTestable(), findsOneWidget);
        expect(await result, isNull);
        expect(camera.stopped, isTrue);
        expect(transport.closed, isTrue);
      },
    );
  }
  testWidgets(
    'manual steps supersede an outstanding autoplay read and wipe its bytes',
    (tester) async {
      await tester.runAsync(loadFigmaCompareFonts);
      tester.view.physicalSize = _mobile
          ? const Size(390, 844)
          : const Size(1080, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final transport = _Transport()..canReduce = true;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: const Scaffold(),
        ),
      );
      final result = showVaultSigningPage(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => VaultSigningPage(
          valid: () => true,
          prepare: (_) async => _plan(transport),
          accept: (_, _) => throw StateError('Unexpected response'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      final pending = transport.pending = Completer<Uint8List>();
      await tester.pump(const Duration(milliseconds: 150));
      final reads = transport.reads.length;
      final current = (transport.reads.last.$1 - 1) % (_mobile ? 4 : 2);
      for (final name in ['playback', 'density', 'previous']) {
        await tester.tap(find.byKey(ValueKey('vault_qr_$name')));
        await tester.pump();
      }
      expect(transport.reads, hasLength(reads));
      expect(find.byTooltip(testL10n.vaultQrPause), findsOneWidget);
      final stale = Uint8List.fromList([8, 1, 16, 4, 12]);
      transport.pending = null;
      pending.complete(stale);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(stale, everyElement(0));
      expect(transport.reads, hasLength(reads + 1));
      expect(transport.reads.last, (
        (current * 2 - 1) % (_mobile ? 8 : 4),
        true,
      ));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(await result, isNull);
    },
  );
  if (!_mobile) {
    testWidgets(
      'desktop uses spare heading space before scrolling QR controls',
      (tester) async {
        await tester.runAsync(loadFigmaCompareFonts);
        await tester.binding.setSurfaceSize(const Size(1080, 720));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final transport = _Transport()..canReduce = true;
        final viewport = find.byKey(const ValueKey('vault_sign_scrollbar'));
        final playback = find.byKey(const ValueKey('vault_qr_playback'));
        final qr = find.byType(KeystonePcztQrStage);
        final action = find.text(_next(testL10n));
        Rect? initialQr;
        Rect? initialAction;
        for (final lines in [2, 3, 6]) {
          final guidance = List.filled(lines, 'Check the payment.').join('\n');
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              builder: (_, child) =>
                  AppTheme(data: AppThemeData.light, child: child!),
              home: Scaffold(
                body: VaultSigningPage(
                  valid: () => true,
                  guidance: guidance,
                  prepare: (_) async => _plan(transport),
                  accept: (_, _) => throw StateError('Unexpected response'),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(find.text(guidance), findsOneWidget);
          final scroll = Scrollable.of(tester.element(qr)).position;
          initialQr ??= tester.getRect(qr);
          initialAction ??= tester.getRect(action);
          expect(tester.getRect(action), initialAction);
          expect(tester.getSize(qr), const Size.square(325));
          if (lines <= 3) {
            expect(scroll.maxScrollExtent, 0);
            expect(tester.getRect(qr), initialQr);
          } else {
            expect(scroll.maxScrollExtent, greaterThan(0));
            await tester.ensureVisible(playback);
            await tester.pump();
            expect(tester.getRect(action), initialAction);
          }
          expect(
            tester.getRect(playback).bottom,
            lessThanOrEqualTo(tester.getRect(viewport).bottom),
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets('shared signing controls keep the original live transport', (
    tester,
  ) async {
    tester.view.physicalSize = _mobile
        ? const Size(390, 844)
        : const Size(1080, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final transport = _Transport()..canReduce = true;
    final camera = _Camera()..isRunning = true;
    const key = ValueKey('live-signing');
    await tester.runAsync(loadFigmaCompareFonts);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) => PlatformReduceMotionScope(
            child: AppTheme(data: AppThemeData.light, child: child!),
          ),
          home: const Scaffold(),
        ),
      ),
    );
    var prepares = 0;
    final result = showVaultSigningPage(
      context: tester.element(find.byType(Scaffold)),
      builder: (_) => VaultSigningPage(
        valid: () => true,
        camera: () => camera,
        prepare: (_) async {
          prepares++;
          return _plan(transport);
        },
        accept: (_, _) => throw StateError('Unexpected response'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    final next = find.text(_next(testL10n));
    final readyBounds = tester.getRect(next);
    final qr = find.byType(KeystonePcztQrStage);
    final initialQr = tester.getRect(qr);
    final playback = find.byKey(const ValueKey('vault_qr_playback'));
    final initialButton = tester.getRect(playback);
    final platform = _mobile ? 'mobile' : 'desktop';
    Future<void> capture(String name) => saveVaultUiCapture(
      tester,
      find.byKey(key),
      '$platform-$name',
      settle: false,
    );
    Future<void> press(String name) async {
      await tester.tap(find.byKey(ValueKey('vault_qr_$name')).hitTestable());
      await tester.pump();
      await tester.pump();
      await tester.pump();
    }

    final count = _mobile ? 4 : 2;
    await capture('playing');
    await press('playback');
    final paused = transport.reads.last.$1;
    expect(paused, lessThan(count));
    expect(find.text('${paused + 1}/$count'), findsOneWidget);
    final reads = transport.reads.length;
    await tester.pump(const Duration(seconds: 1));
    expect(transport.reads.length, reads);
    await capture('paused');
    final density = find.byKey(const ValueKey('vault_qr_density'));
    await expectHoverCursor(tester, density);
    final ink = tester.widget<InkWell>(
      find.descendant(of: density, matching: find.byType(InkWell)),
    );
    expect(ink.splashFactory, NoSplash.splashFactory);
    final overlay = ink.overlayColor!;
    expect(overlay.resolve({WidgetState.hovered}), Colors.transparent);
    expect(overlay.resolve({WidgetState.pressed}), Colors.transparent);
    expect(
      overlay.resolve({WidgetState.pressed, WidgetState.hovered}),
      Colors.transparent,
    );
    final focusColor = overlay.resolve({WidgetState.focused});
    expect(focusColor?.a, greaterThan(0));
    expect(
      overlay.resolve({WidgetState.focused, WidgetState.hovered}),
      focusColor,
    );
    await press('next');
    final stepped = (paused + 1) % count;
    expect(transport.reads.last, (stepped, false));
    final thumb = find.descendant(
      of: density,
      matching: find.byType(AnimatedAlign),
    );
    expect(
      tester.widget<AnimatedAlign>(thumb).duration,
      const Duration(milliseconds: 120),
    );
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    tester.binding.handleAccessibilityFeaturesChanged();
    await tester.pump();
    await press('density');
    expect(tester.widget<AnimatedAlign>(thumb).duration, Duration.zero);
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    tester.binding.handleAccessibilityFeaturesChanged();
    await tester.pump();
    expect(
      tester.widget<AnimatedAlign>(thumb).duration,
      const Duration(milliseconds: 120),
    );
    expect(transport.reads.last, (stepped * 2, true));
    await tester.pump(const Duration(milliseconds: 250));
    await capture('low');
    expect(tester.getRect(playback), initialButton);
    expect(tester.getRect(next), readyBounds);
    expect(tester.getRect(qr), initialQr);
    await press('density');
    expect(transport.reads.last, (stepped, false));
    await press('previous');
    expect(transport.reads.last, (paused, false));
    await press('playback');
    await tester.pump(const Duration(milliseconds: 150));
    expect(transport.reads.last, (paused + 1, false));
    await press('density');
    expect(transport.reads.last.$2, isTrue);
    await capture('low-playing');
    await press('density');
    expect(transport.reads.last.$2, isFalse);
    expect(tester.getRect(next), readyBounds);
    if (_mobile) {
      await press('previous');
      final frozen = transport.reads.last;
      await tester.tap(find.text(testL10n.commonNextStep));
      await tester.pump();
      final torch = find.byKey(const ValueKey('vault_sign_flashlight_action'));
      expect(torch.hitTestable(), findsNothing);
      camera.scannerState.value = camera.scannerState.value.copyWith(
        torchState: TorchState.unavailable,
      );
      camera.startup.complete();
      await tester.pumpAndSettle();
      expect(torch.hitTestable(), findsNothing);
      expect(
        find.byKey(const ValueKey('vault_sign_qr_action')).hitTestable(),
        findsOneWidget,
      );
      camera.scannerState.value = camera.scannerState.value.copyWith(
        torchState: TorchState.off,
      );
      await tester.pump();
      await tester.tap(torch);
      expect(camera.torchCalls, 1);
      await tester.tap(find.byKey(const ValueKey('vault_sign_qr_action')));
      await tester.pump();
      await tester.pump();
      expect(camera.stopped, isTrue);
      expect(find.byType(MobileSigningRequest), findsOneWidget);
      expect(transport.reads.last, frozen);
      expect(find.byTooltip(testL10n.vaultQrPlay), findsOneWidget);
    } else {
      await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      QrImage live() => tester
          .widget<KeystonePcztQrStage>(
            find.byKey(const ValueKey('keystone_qr_focus')),
          )
          .liveImage!;
      final first = live();
      await tester.pump(const Duration(milliseconds: 160));
      await tester.pump();
      expect(live(), isNot(first));
      expect(
        live(),
        tester
            .widget<KeystonePcztQrStage>(
              find.byKey(const ValueKey('keystone_qr_normal')),
            )
            .liveImage!,
      );
      await saveVaultUiCapture(
        tester,
        find.byKey(key),
        'desktop-focus',
        settle: false,
      );
      await press('next');
      await press('density');
      final manual = transport.reads.last;
      await tester.pump(const Duration(milliseconds: 250));
      await capture('focus-paused');
      expect(transport.reads.last, manual);
      await tester.tap(find.byKey(const ValueKey('keystone_qr_close_focus')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(transport.reads.last, manual);
      expect(find.byTooltip(testL10n.vaultQrPlay), findsOneWidget);
    }
    expect(prepares, 1);
    expect(transport.closed, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(transport.closed, isTrue);
  });
  if (!_mobile) {
    testWidgets(
      'account invalidation removes both the live QR and its focus route',
      (tester) async {
        final valid = ValueNotifier(true);
        addTearDown(valid.dispose);
        final transport = _Transport();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: const Scaffold(body: Text('Review')),
          ),
        );
        final result = showVaultSigningPage(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => ListenableBuilder(
            listenable: valid,
            builder: (_, _) => VaultSigningPage(
              valid: () => valid.value,
              prepare: (_) async => _plan(transport),
              accept: (_, _) => throw StateError('Unexpected response'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.byKey(const ValueKey('keystone_qr_enlarge')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byKey(const ValueKey('keystone_qr_focus')), findsOneWidget);
        valid.value = false;
        await tester.pumpAndSettle();
        expect(find.byType(KeystonePcztQrStage), findsNothing);
        expect(find.text('Review').hitTestable(), findsOneWidget);
        expect(await result, isNull);
        expect(transport.closed, isTrue);
      },
    );
  }
  _cameraReturnTests();
  for (final exit in ['back', 'escape', 'system']) {
    testWidgets('Vault signing releases on $exit', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: const Scaffold(body: Text('Review')),
        ),
      );
      final transport = _Transport();
      final camera = _Camera();
      final result = showVaultSigningPage(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => VaultSigningPage(
          valid: () => true,
          camera: () => camera,
          prepare: (_) async => _plan(transport),
          accept: (_, _) => throw StateError('Unexpected response'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.text('Review').hitTestable(), findsNothing);
      final close = find.byKey(const ValueKey('vault_sign_cancel'));
      if (!_mobile) await expectHoverCursor(tester, close);
      if (exit == 'back') {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        expect(
          tester
              .widget<KeystonePcztQrStage>(find.byType(KeystonePcztQrStage))
              .liveImage,
          isNull,
        );
        expect(transport.closed, isFalse);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(find.byType(KeystonePcztQrStage), findsOneWidget);
        await tester.pump();
        await tester.tap(
          _mobile
              ? find
                    .descendant(
                      of: find.bySemanticsLabel(testL10n.commonBack),
                      matching: find.byType(GestureDetector),
                    )
                    .first
              : find.byTooltip(testL10n.commonCancel),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(find.byType(VaultSigningPage), findsNothing);
      } else {
        await tester.tap(find.text(_next(testL10n)));
        await tester.pump();
        if (!_mobile) await expectHoverCursor(tester, close);
        if (exit == 'escape') {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
        expect(camera.stopped, isTrue);
        camera.startup.complete();
      }
      await tester.pumpAndSettle();
      expect(find.text('Review'), findsOneWidget);
      expect(await result, isNull);
      expect(transport.closed, isTrue);
    });
  }
  if (_mobile) {
    for (final inset in [15.0, 16.0]) {
      testWidgets('mobile stage with safe inset $inset at 3x', (tester) async {
        await tester.runAsync(loadFigmaCompareFonts);
        tester.view.physicalSize = const Size(1170, 2532);
        tester.view.devicePixelRatio = 3;
        tester.view.padding = FakeViewPadding(
          left: inset * 3,
          right: inset * 3,
          top: 141,
          bottom: 102,
        );
        addTearDown(tester.view.reset);
        const key = ValueKey('safe-stage');
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              localizationsDelegates: appLocalizationsDelegates,
              builder: (_, child) =>
                  AppTheme(data: AppThemeData.light, child: child!),
              home: const Scaffold(),
            ),
          ),
        );
        final profiles = <VaultRequestQrProfile>[];
        final result = showVaultSigningPage(
          context: tester.element(find.byType(Scaffold)),
          builder: (_) => VaultSigningPage(
            valid: () => true,
            prepare: (profile) async {
              profiles.add(profile);
              return _plan(_DenseTransport(300));
            },
            accept: (_, _) => throw StateError('unexpected'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump();
        final size = tester.getSize(find.byType(KeystonePcztQrStage));
        expect(size.width, 390 - 40 - 2 * inset);
        expect(profiles, [VaultRequestQrProfile.mobile]);
        await saveVaultUiCapture(
          tester,
          find.byKey(key),
          'safe-${size.width}-3x',
          settle: false,
        );
        tester.view.padding = FakeViewPadding(left: 30 * 3, right: 30 * 3);
        await tester.pump();
        expect(profiles, hasLength(1));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(await result, isNull);
      });
    }
  }
  for (final (width, height) in [
    (359.0, 844.0),
    (360.0, 844.0),
    (430.0, 568.0),
    (430.0, 844.0),
  ]) {
    testWidgets('measured stage $width x $height', (tester) async {
      await tester.runAsync(loadFigmaCompareFonts);
      await tester.binding.setSurfaceSize(Size(width, height));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final profiles = <VaultRequestQrProfile>[];
      const key = ValueKey('measure');
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: Scaffold(
              body: VaultSigningPage(
                valid: () => true,
                prepare: (profile) async {
                  profiles.add(profile);
                  return _plan(_Transport());
                },
                accept: (_, _) => throw StateError('unexpected'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final size = tester.getSize(find.byType(KeystonePcztQrStage));
      expect(size.width, size.height);
      expect(profiles, [
        _mobile ? VaultRequestQrProfile.mobile : VaultRequestQrProfile.desktop,
      ], reason: 'actual $size');
      await saveVaultUiCapture(
        tester,
        find.byKey(key),
        'measured-${_mobile ? "mobile" : "desktop"}-$width-$height-${size.width}',
        settle: false,
      );
      await tester.binding.setSurfaceSize(const Size(393, 852));
      await tester.pump();
      expect(profiles, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('capacity refusal offers smaller amount without camera', (
    tester,
  ) async {
    await tester.runAsync(loadFigmaCompareFonts);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const key = ValueKey('too-large');
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: Scaffold(
            body: VaultSigningPage(
              valid: () => true,
              prepare: (_) async => throw 'vault_request_too_large',
              camera: () => throw StateError('unexpected camera'),
              accept: (_, _) => throw StateError('unexpected'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('QR request too large'), findsOneWidget);
    expect(find.textContaining('try a smaller amount'), findsOneWidget);
    expect(find.byType(KeystonePcztQrStage), findsNothing);
    expect(find.text('Cancel'), findsOneWidget);
    await saveVaultUiCapture(
      tester,
      find.byKey(key),
      'capacity-${_mobile ? "mobile" : "desktop"}',
    );
  });
  testWidgets('expired Vault response warns before signing again', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(
      _mobile ? const Size(390, 844) : const Size(900, 720),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(loadFigmaCompareFonts);
    const key = ValueKey('expiry');
    final camera = _Camera();
    final transport = _Transport();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: Scaffold(
            body: VaultSigningPage(
              valid: () => true,
              camera: () => camera,
              prepare: (_) async => _plan(transport),
              accept: (_, _) async => throw 'vault_response_expired',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.text(
        _mobile
            ? testL10n.vaultVizorVaultWillShowTheSameTransaction
            : testL10n.vaultDesktopRequestHint,
      ),
      findsOneWidget,
    );
    await saveVaultUiCapture(
      tester,
      find.byKey(key),
      'payment-request',
      settle: false,
    );
    await tester.tap(find.text(_next(testL10n)));
    camera.isRunning = true;
    camera.startup.complete();
    await tester.pump();
    camera.source.add(Uint8List.fromList([2]));
    await tester.pumpAndSettle();
    expect(camera.stopped, isTrue);
    await saveVaultUiCapture(tester, find.byKey(key), 'response-expired');
    expect(find.text(testL10n.commonTransactionExpired), findsOneWidget);
    expect(find.text(testL10n.vaultResponseExpired), findsOneWidget);
    expect(find.text(testL10n.commonCancel), findsOneWidget);
    expect(
      find.text(testL10n.vaultCouldNotReadThisResponseTryAgain),
      findsNothing,
    );
  });
  for (final (error, message, retry) in [
    ('vault_request_network_unavailable', testL10n.sendErrorNetwork, true),
    ('vault_request_branch_changed', testL10n.sendLedgerExpiredMessage, false),
    ('vault_response_expired', testL10n.commonSigningExpired, false),
  ]) {
    testWidgets('Vault preflight handles $error before showing a QR', (
      tester,
    ) async {
      final transport = _Transport();
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: Scaffold(
            body: VaultSigningPage(
              valid: () => true,
              camera: _Camera.new,
              prepare: (_) async {
                if (++attempts == 1) throw error;
                return _plan(transport);
              },
              accept: (_, _) => throw StateError('Unexpected response'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(message), findsOneWidget);
      expect(transport.reads, isEmpty);
      final action = find.text(testL10n.commonTryAgain);
      expect(action, retry ? findsOneWidget : findsNothing);
      if (retry) {
        await tester.tap(action);
        await tester.pump();
        await tester.pump();
        expect(attempts, 2);
        expect(transport.reads, isNotEmpty);
        expect(find.text(message), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  }

  testWidgets('preparation failure keeps the ordinary cancel action', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        builder: (_, child) =>
            AppTheme(data: AppThemeData.light, child: child!),
        home: Scaffold(
          body: VaultSigningPage(
            valid: () => true,
            camera: _Camera.new,
            prepare: (_) async => throw StateError('Preparation failed'),
            accept: (_, _) => throw StateError('Unexpected response'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(testL10n.vaultCouldNotShowTheSigningRequestGo),
      findsOneWidget,
    );
    expect(find.text(testL10n.commonCancel), findsOneWidget);
    expect(find.text(testL10n.vaultBackToReview), findsNothing);
  });
  for (final requestError in <Object>[
    VaultRoundTransportError.unsupportedRequest,
    'Vault request unavailable: UnsupportedRequest',
  ]) {
    testWidgets(
      'unsupported Vault request ($requestError) instructs the user to update Vizor',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: Scaffold(
              body: VaultSigningPage(
                valid: () => true,
                camera: () => throw StateError('unexpected camera'),
                prepare: (_) async => throw requestError,
                accept: (_, _) => throw StateError('Unexpected response'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(testL10n.vaultScanWithVizorVault), findsOneWidget);
        expect(
          find.text(testL10n.vaultUpdateVizorToReadThisQR),
          findsOneWidget,
        );
        expect(
          find.text(testL10n.vaultCouldNotShowTheSigningRequestGo),
          findsNothing,
        );
        expect(find.text(testL10n.commonTryAgain), findsNothing);
        expect(find.text(testL10n.commonCancel), findsOneWidget);
      },
    );
  }
  testWidgets(
    'unsupported Vault response QR shows update-required without offering retry',
    (tester) async {
      final camera = _Camera()..isRunning = true;
      final transport = _ErrorResponseTransport(
        VaultRoundTransportError.unsupportedRequest,
      );
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: const Scaffold(body: Text('Review')),
        ),
      );
      final result = showVaultSigningPage(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => VaultSigningPage(
          valid: () => true,
          camera: () => camera,
          prepare: (_) async => _plan(transport),
          accept: (_, _) => throw StateError('Unexpected acceptance'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(_next(testL10n)));
      camera.startup.complete();
      await tester.pump();
      camera.source.add(Uint8List.fromList([8, 2, 16, 5]));
      await tester.pumpAndSettle();
      expect(camera.stopped, isTrue);
      expect(find.text(testL10n.vaultScanTheSignedResponse), findsOneWidget);
      expect(find.text(testL10n.vaultUpdateVizorToReadThisQR), findsOneWidget);
      expect(
        find.text(testL10n.vaultCouldNotReadThisResponseTryAgain),
        findsNothing,
      );
      expect(find.text(testL10n.commonTryAgain), findsNothing);
      await tester.tap(find.text(testL10n.commonCancel));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(transport.closed, isTrue);
    },
  );
  final input = Platform.environment['VIZOR_NU9_WIDGET_INPUT'];
  final library = Platform.environment['VIZOR_WALLET_FFI'];
  if (input != null && library != null) {
    testWidgets('NU9 native 65-frame Key Switch scan completes once', (
      tester,
    ) async {
      final data = jsonDecode(File(input).readAsStringSync()) as Map;
      final frames = data['frames'] as List;
      expect(frames, hasLength(65));
      final transport = (await tester.runAsync(() async {
        await RustLib.init(externalLibrary: ExternalLibrary.open(library));
        return vaultRoundTransport(
          request: Uint8List.fromList((data['request'] as List).cast<int>()),
          qrProfile: _mobile
              ? VaultRequestQrProfile.mobile
              : VaultRequestQrProfile.desktop,
        );
      }))!;
      addTearDown(RustLib.dispose);
      tester.view.physicalSize = _mobile
          ? const Size(390, 844)
          : const Size(1080, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: const Scaffold(),
        ),
      );
      final camera = _Camera()..isRunning = true;
      final payment = _Payment();
      var accepts = 0;
      final result = showVaultSigningPage(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => VaultSigningPage(
          valid: () => true,
          camera: () => camera,
          prepare: (_) async => _plan(transport),
          accept: (received, progress) async {
            expect(received, same(transport));
            expect(progress.response, hasLength(data['responseLength'] as int));
            accepts++;
            return payment;
          },
        ),
      );
      // Native port messages arrive outside the fake widget clock.
      Future<void> waitUntil(bool Function() ready) async {
        for (var i = 0; i < 200 && !ready(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final stage = find.byType(KeystonePcztQrStage);
      await waitUntil(
        () =>
            stage.evaluate().isNotEmpty &&
            tester.widget<KeystonePcztQrStage>(stage).liveImage != null,
      );
      await tester.tap(find.text(_next(testL10n)));
      camera.startup.complete();
      await tester.pump();
      int? percent() {
        if (_mobile) {
          final caption = find.byType(ScanProgressCaption);
          return caption.evaluate().isEmpty
              ? null
              : tester.widget<ScanProgressCaption>(caption).percent;
        }
        return tester
            .widget<VaultDesktopScanner>(find.byType(VaultDesktopScanner))
            .percent;
      }

      for (var index = 0; index < frames.length; index++) {
        expect(accepts, 0);
        camera.source.add(
          Uint8List.fromList((frames[index] as List).cast<int>()),
        );
        await tester.pump();
        if (index < 64) {
          await waitUntil(() => percent() == ((index + 1) / 65 * 100).floor());
        }
      }
      await waitUntil(() => accepts == 1);
      await tester.pumpAndSettle();
      expect(await result, same(payment));
      expect(camera.stopped, isTrue);
      expect(accepts, 1);
    });
  }

  for (final interruptedBy in ['background', 'camera failure']) {
    testWidgets('Vault keeps the round after $interruptedBy', (tester) async {
      final awake = <bool>[];
      const channel = MethodChannel(kNativeScreenAwakeChannelName);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        awake.add(call.arguments['enabled'] as bool);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
            syncProvider.overrideWith(FakeSyncNotifier.new),
          ],
          child: SyncKeepAwakeNativeHost(
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              builder: (_, child) =>
                  AppTheme(data: AppThemeData.light, child: child!),
              home: const Scaffold(),
            ),
          ),
        ),
      );
      final transport = _Transport();
      final cameras = [
        _Camera()..isRunning = true,
        _Camera()..isRunning = true,
      ];
      final accepted = Completer<VaultPayment>();
      var prepares = 0, starts = 0, accepts = 0;
      final result = showVaultSigningPage(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => VaultSigningPage(
          valid: () => true,
          camera: () => cameras[starts++],
          prepare: (_) async {
            prepares++;
            return _plan(transport);
          },
          accept: (_, _) {
            accepts++;
            return accepted.future;
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(awake, _mobile ? [true] : isEmpty);
      await tester.tap(find.text(_next(testL10n)));
      cameras.first.startup.complete();
      await tester.pump();
      cameras.first.source.add(Uint8List.fromList([1]));
      await tester.pumpAndSettle();
      _expectHalf(tester);
      final failed = interruptedBy == 'camera failure';
      if (failed) {
        cameras.first.source.addError(
          const VaultCameraException(VaultCameraFailure.unavailable),
        );
        await tester.pumpAndSettle();
      }
      final lifecycle = tester.binding.handleAppLifecycleStateChanged;
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      await tester.pump();
      expect(cameras.first.stopped, isTrue);
      expect(transport.closed, isFalse);
      expect(starts, 1);
      expect(awake, _mobile ? [true, false] : isEmpty);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      if (failed) {
        expect(starts, 1);
        await tester.tap(find.text(testL10n.commonTryAgain));
        await tester.pump();
      } else {
        _expectHalf(tester);
      }
      expect(starts, 2);
      if (_mobile) expect(awake, [true, false, true]);
      expect(find.byKey(const ValueKey('preview')), findsOneWidget);
      cameras.last.startup.complete();
      await tester.pump();
      cameras.last.source.add(Uint8List.fromList([2]));
      await tester.pump();
      expect(accepts, 1);
      expect(cameras.last.stopped, isTrue);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.hidden);
      final payment = _Payment();
      accepted.complete(payment);
      await tester.pump();
      expect(find.byType(VaultSigningPage), findsOneWidget);
      expect(transport.closed, isFalse);
      lifecycle(AppLifecycleState.inactive);
      lifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byType(VaultSigningPage), findsNothing);
      expect(await result, same(payment));
      expect(transport.received, [1, 2]);
      expect((prepares, starts, accepts), (1, 2, 1));
      expect(transport.closed, isTrue);
      if (_mobile) expect(awake.last, isFalse);
    });
  }
  testWidgets(
    'invalidResponse remains retryable on the same transport and completes on rescan',
    (tester) async {
      await tester.runAsync(loadFigmaCompareFonts);
      tester.view.physicalSize = _mobile
          ? const Size(390, 844)
          : const Size(1080, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const boundary = ValueKey('retry-signing');
      final cameras = [
        _Camera()..isRunning = true,
        _Camera()..isRunning = true,
      ];
      var cameraIndex = 0;
      final transport = _RetryableResponseTransport();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: const Scaffold(body: Center(child: Text('Review'))),
          ),
        ),
      );
      var prepares = 0;
      final result = showVaultSigningPage(
        context: tester.element(find.byType(Scaffold)),
        builder: (_) => VaultSigningPage(
          valid: () => true,
          camera: () => cameras[cameraIndex++],
          prepare: (_) async {
            prepares++;
            return _plan(transport);
          },
          accept: (acceptedTransport, progress) async {
            expect(acceptedTransport, same(transport));
            expect(progress.response, [42]);
            return _Payment();
          },
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(_next(testL10n)));
      cameras[0].startup.complete();
      await tester.pump();
      final preview = find.byKey(const ValueKey('preview'));
      final initial = _mobile ? null : tester.getRect(preview);
      cameras[0].source.add(Uint8List.fromList([0xff]));
      await tester.pumpAndSettle();
      expect(cameras[0].stopped, isTrue);
      expect(transport.closed, isFalse);
      expect(
        find.text(
          _mobile
              ? testL10n.vaultScanTheSignedResponse
              : testL10n.vaultDesktopResponseTitle,
        ),
        findsOneWidget,
      );
      expect(
        find.text(testL10n.vaultCouldNotReadThisResponseTryAgain),
        findsOneWidget,
      );
      expect(find.text(testL10n.vaultUpdateVizorToReadThisQR), findsNothing);
      expect(find.text(testL10n.commonTryAgain), findsOneWidget);
      expect(
        _mobile
            ? find.text(testL10n.commonCancel)
            : find.byTooltip(testL10n.commonCancel),
        findsOneWidget,
      );
      if (!_mobile) {
        expect(
          find.bySemanticsLabel(testL10n.ledgerProcedureStep('2', '2')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<AppButton>(
                find.widgetWithText(AppButton, testL10n.commonTryAgain),
              )
              .variant,
          AppButtonVariant.primary,
        );
      }

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await saveVaultUiCapture(
        tester,
        find.byKey(boundary),
        _mobile ? 'mobile-retry-prompt' : 'retry-prompt',
        settle: false,
      );
      await tester.tap(find.text(testL10n.commonTryAgain));
      cameras[1].startup.complete();
      await tester.pump();
      await tester.pump();
      expect(preview, findsOneWidget);
      if (!_mobile) expect(tester.getRect(preview), initial);
      await saveVaultUiCapture(
        tester,
        find.byKey(boundary),
        _mobile ? 'mobile-retry-camera' : 'retry-camera',
        settle: false,
      );
      expect(prepares, 1);
      cameras[1].source.add(Uint8List.fromList([2]));
      await tester.pumpAndSettle();
      expect(cameras[1].stopped, isTrue);
      expect(await result, isA<_Payment>());
      expect(transport.closed, isTrue);
    },
  );
  const account = AccountInfo(
    uuid: 'a',
    name: 'Synthetic',
    order: 0,
    isHardware: true,
    hardwareSignerKind: HardwareSignerKind.vault,
    zip32AccountIndex: 0,
  );
  testWidgets(
    'Sapling native receipt accepts the scanning transport without Dart response bytes',
    (tester) async {
      final camera = _Camera()..isRunning = true;
      final payment = _NativeReceiptPayment();
      late WidgetRef host;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appBootstrapProvider.overrideWithValue(
              AppBootstrapState(
                initialLocation: '/home',
                initialAccountState: const AccountState(
                  accounts: [account],
                  activeAccountUuid: 'a',
                ),
                initialSyncSnapshot: AppSyncSnapshot.empty,
                network: 'main',
                rpcEndpointConfig: defaultRpcEndpointConfig('main'),
                themeMode: ThemeMode.light,
                privacyModeEnabled: false,
                isPasswordConfigured: true,
                isUnlocked: true,
                passwordRotationRecoveryFailed: false,
              ),
            ),
            syncProvider.overrideWith(FakeSyncNotifier.new),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: Consumer(
              builder: (_, ref, _) {
                host = ref;
                ref.watch(accountProvider);
                return const Scaffold();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final result = signWithVault(
        host,
        accountUuid: account.uuid,
        open: (_, _) async => payment,
        camera: () => camera,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(_next(testL10n)));
      camera.startup.complete();
      await tester.pump();
      camera.source.add(Uint8List.fromList([1]));
      await tester.pumpAndSettle();
      expect(camera.stopped, isTrue);
      expect(payment.transport.received, [1]);
      expect(payment.approvals, [(payment.transport, null)]);
      expect(await result, same(payment));
    },
  );

  void check(
    SendFunding funding,
    String type, {
    String uuid = 'a',
    String network = 'main',
    bool transparent = false,
    SendFlowKind kind = SendFlowKind.send,
  }) => requireSendSigner(
    account: account,
    accountUuid: uuid,
    network: network,
    flowKind: kind,
    fundingPool: funding.pool,
    addressType: type,
    requiresTransparentInputs: transparent,
  );
  test(
    'Vault allows ordinary and PQ-funded legacy recipients but refuses unsupported proposals',
    () {
      check(SendFunding.shielded, 'unified');
      check(SendFunding.shielded, 'tex');
      check(SendFunding.shielded, 'transparent', transparent: true);
      check(SendFunding.vault, 'transparent');
      check(SendFunding.vault, 'tex');
      check(SendFunding.vault, 'transparent', transparent: true);
      check(SendFunding.vault, 'quantum_safe', network: 'test');
      check(SendFunding.shielded, 'unified', kind: SendFlowKind.donation);
      for (final invalid in [
        () => check(SendFunding.ironwood, 'transparent'),
        () => check(SendFunding.ironwood, 'quantum_safe', transparent: true),
        () => check(SendFunding.vault, 'sapling'),
        () => check(SendFunding.shielded, 'unified', uuid: 'other'),
        () => check(SendFunding.shielded, 'unified', network: 'regtest'),
        () => check(SendFunding.vault, 'unified', kind: SendFlowKind.donation),
      ]) {
        expect(invalid, throwsA(isA<SignerCapabilityException>()));
      }
    },
  );
  test('Vault supports v7 sends and moves across funding pools', () {
    for (final (kind, pool, type) in [
      (SendFlowKind.send, 'ironwood', 'quantum_safe'),
      (SendFlowKind.quantumSafeMoveIn, 'ironwood', 'quantum_safe'),
      (SendFlowKind.quantumSafeMoveIn, 'transparent', 'quantum_safe'),
      (SendFlowKind.quantumSafeMoveOut, 'quantum_safe_only', 'unified'),
      (SendFlowKind.send, 'transparent', 'quantum_safe'),
    ]) {
      requireSendSigner(
        account: account,
        accountUuid: 'a',
        network: 'test',
        flowKind: kind,
        fundingPool: pool,
        addressType: type,
        requiresTransparentInputs: false,
      );
    }
  });
  test('a Quantum-Safe payment to a transparent address needs both '
      'transparent capabilities Rust may pick', () {
    Set<SignerCapability>? needed(String type, {bool tex = false}) =>
        sendCapabilities(
          flowKind: SendFlowKind.send,
          fundingPool: SendFunding.vault.pool,
          addressType: type,
          requiresTransparentInputs: tex,
        );
    expect(needed('transparent'), {
      SignerCapability.quantumSafeSend,
      SignerCapability.quantumSafeToOwnTransparent,
    });
    expect(needed('quantum_safe'), {SignerCapability.quantumSafeSend});
    expect(needed('transparent', tex: true), {
      SignerCapability.quantumSafeToTex,
    });
  });
  test('a deposit from Shielded needs the Shielded capability', () {
    SignerCapability? capability(String pool) => sendCapability(
      flowKind: SendFlowKind.quantumSafeMoveIn,
      fundingPool: pool,
      addressType: 'quantum_safe',
      requiresTransparentInputs: false,
    );
    expect(
      capability(SendFunding.ironwood.pool),
      SignerCapability.shieldedToQuantumSafe,
    );
    expect(capability('transparent'), SignerCapability.quantumSafeDeposit);
  });
  for (final failure in VaultCameraFailure.values) {
    testWidgets('Vault scanner reports startup failure $failure', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(loadFigmaCompareFonts);
      final camera = _Camera()..failure = failure;
      const key = ValueKey('camera-startup');
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: Scaffold(
              body: VaultSigningPage(
                camera: () => camera,
                valid: () => true,
                prepare: (_) async => _plan(_Transport()),
                accept: (_, _) =>
                    throw StateError('Cannot accept before startup'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text(_next(testL10n)));
      await tester.pump();
      expect(camera.source.hasListener, isTrue);
      camera.source.add(Uint8List.fromList([2]));
      camera.startup.complete();
      await tester.pump();
      if (failure == VaultCameraFailure.permissionDenied) {
        await saveVaultUiCapture(
          tester,
          find.byKey(key),
          'permission-denied',
          settle: false,
        );
      }
      expect(find.text(failure.message(testL10n)), findsOneWidget);
      expect(camera.stopped, isTrue);
      expect(camera.source.hasListener, isFalse);
      expect(find.byType(ScanProgressCaption), findsNothing);
    });
  }
  testWidgets('next round retires the first scanner and resets progress', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.runAsync(loadFigmaCompareFonts);
    final cameras = [_Camera(), _Camera()];
    final transports = [_Transport(), _Transport()];
    var index = 0;
    const key = ValueKey('rounds');
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: appLocalizationsDelegates,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
          home: const Scaffold(),
        ),
      ),
    );
    final result = showVaultSigningPage(
      context: tester.element(find.byType(Scaffold)),
      builder: (_) => VaultSigningPage(
        camera: () => cameras[index],
        valid: () => true,
        prepare: (_) async =>
            _plan(transports[index], number: index + 1, count: 2),
        accept: (transport, progress) async {
          expect(transport, transports[index]);
          expect(progress.response, [42]);
          expect(cameras[index].stopped, isTrue);
          if (index == 0) {
            index++;
            return null;
          }
          return _Payment();
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Round 1 of 2'), findsOneWidget);
    await tester.tap(find.text(_next(testL10n)));
    cameras.first.isRunning = true;
    cameras.first.startup.complete();
    await tester.pump();
    cameras.first.source.add(Uint8List.fromList([2]));
    await tester.pump();
    await tester.pump();
    expect(transports.first.closed, isTrue);
    expect(find.text('Round 2 of 2'), findsOneWidget);
    expect(find.byType(KeystonePcztQrStage), findsOneWidget);
    expect(find.byType(ScanProgressCaption), findsNothing);
    await saveVaultUiCapture(tester, find.byKey(key), 'round-2', settle: false);
    await tester.tap(find.text(_next(testL10n)));
    cameras.last.isRunning = true;
    cameras.last.startup.complete();
    await tester.pump();
    cameras.last.source.add(Uint8List.fromList([2]));
    await tester.pumpAndSettle();
    expect(await result, isA<_Payment>());
    expect(transports.last.closed, isTrue);
  });
  for (final (stale, early) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    testWidgets('Vault scan stale=$stale early=$early', (tester) async {
      if (!stale) {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
      }
      await tester.runAsync(loadFigmaCompareFonts);
      final camera = _Camera();
      final transport = _Transport();
      var valid = true;
      VaultPayment? result;
      const key = ValueKey('surface');
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: appLocalizationsDelegates,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () async {
                      result = await showVaultSigningPage(
                        context: context,
                        builder: (_) => VaultSigningPage(
                          camera: () => camera,
                          valid: () => valid,
                          prepare: (_) async => _plan(transport),
                          accept: (_, progress) async {
                            expect(camera.stopped, isTrue);
                            return _Payment();
                          },
                        ),
                      );
                    },
                    child: const Text('Review'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Review'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(KeystonePcztQrStage), findsOneWidget);
      if (!stale) {
        await saveVaultUiCapture(
          tester,
          find.byKey(key),
          'request',
          settle: false,
        );
      }
      await tester.tap(find.text(_next(testL10n)));
      await tester.pump();
      expect(camera.source.hasListener, isTrue);
      final earlyResponse = Uint8List.fromList([2]);
      if (early) {
        // A static QR is emitted only once by the native camera.
        camera.source.add(earlyResponse);
        await tester.pump();
        expect(transport.received, isEmpty);
        expect(earlyResponse.single, 2);
        valid = !stale;
      }
      camera.isRunning = true;
      camera.startup.complete();
      await tester.pump();
      await tester.pump();
      if (early) {
        expect(transport.received, stale ? <int>[] : [2]);
      } else {
        expect(find.text(testL10n.vaultCameraPermissionHint), findsNothing);
        expect(
          find.text(
            _mobile
                ? testL10n.vaultScanTheQROnVizorVault
                : testL10n.vaultDesktopResponseHint,
          ),
          findsOneWidget,
        );
        camera.source.add(Uint8List.fromList([1]));
        await tester.pump();
        await tester.pump();
        _expectHalf(tester);
        camera.source.add(Uint8List.fromList([3]));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          _mobile
              ? find.textContaining('99%')
              : find.bySemanticsLabel(testL10n.keystoneScanProgress(99)),
          findsOneWidget,
        );
        if (!stale) {
          await saveVaultUiCapture(
            tester,
            find.byKey(key),
            'progress-${_mobile ? "mobile" : "desktop"}',
            settle: false,
          );
        }
        expect(result, isNull);
        valid = !stale;
        camera.source.add(Uint8List.fromList([2]));
        await tester.pump();
      }
      if (stale) await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(camera.stopped, isTrue);
      expect(transport.closed, isTrue);
      if (early) expect(earlyResponse.single, 0);
      expect(result, stale ? isNull : isA<_Payment>());
    });
  }
}
