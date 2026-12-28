import '../../support/test_l10n.dart';
import '../../figma_compare/figma_compare_font_loader.dart';
import 'package:zcash_wallet/src/features/send/widgets/vault_desktop_signing.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/onboarding/vault/vault_scan_camera.dart';
import '../../support/vault_test_async.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/keystone_qr_scanner_card.dart'
    show QrScanOverlay, QrCameraPickerModal;

const _channel = MethodChannel('dev.steenbakker.mobile_scanner/scanner/method');
const _camera = {
  'id': 'public-camera-fixture',
  'name': 'Fixture camera',
  'facing': 2,
  'isDefault': true,
};
const _started = {
  'textureId': 1,
  'camera': _camera,
  'cameraDirection': 2,
  'numberOfCameras': 1,
  'size': {'width': 640.0, 'height': 480.0},
  'handlesCropAndRotation': true,
  'naturalDeviceOrientation': 'PORTRAIT_UP',
  'sensorOrientation': 0,
};
const _builtIn = {
  'id': 'built-in-camera',
  'name': 'Mac camera',
  'facing': 0,
  'isDefault': false,
  'isExternal': false,
};

void main() => runVaultScanCameraTests();

void runVaultScanCameraTests({bool desktopCases = true}) {
  final selector = find.byKey(const ValueKey('vault_scan_camera_picker'));
  test('unavailable camera copy fits the form factor', () {
    expect(
      VaultCameraFailure.unavailable.message(testL10n),
      kAppFormFactor == AppFormFactor.mobile
          ? 'Close other apps using the camera, then try again.'
          : 'Check that a camera is connected and not in use, then try again.',
    );
  });

  late List<MethodCall> calls;
  Completer<void>? initialStop;
  Completer<Map<String, Object>>? start;
  var stopFails = false;
  var startFails = false;
  var permissionGranted = true;
  late List<Map<String, Object>> cameras;
  Completer<void>? switchingStop;

  setUp(() {
    calls = [];
    initialStop = null;
    start = null;
    stopFails = false;
    startFails = false;
    permissionGranted = true;
    cameras = [_camera];
    switchingStop = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'state':
          return permissionGranted ? 1 : 0;
        case 'request':
          return permissionGranted;
        case 'getAvailableCameras':
          return cameras;
        case 'start':
          if (startFails) throw PlatformException(code: 'private-start-detail');
          final id = (call.arguments as Map?)?['cameraId'];
          return await start?.future ??
              {
                ..._started,
                'numberOfCameras': cameras.length,
                'camera': cameras.firstWhere(
                  (c) => c['id'] == id,
                  orElse: () => cameras.first,
                ),
              };
        case 'stop':
          final force = (call.arguments as Map?)?['force'] == true;
          if (force) await initialStop?.future;
          if (!force) await switchingStop?.future;
          if (!force && stopFails) {
            throw PlatformException(code: 'public-stop-failure');
          }
          return null;
        default:
          return null;
      }
    });
    for (final suffix in ['event', 'deviceOrientation']) {
      messenger.setMockMethodCallHandler(
        MethodChannel('dev.steenbakker.mobile_scanner/scanner/$suffix'),
        (_) async => null,
      );
    }
  });
  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, null);
    for (final suffix in ['event', 'deviceOrientation']) {
      messenger.setMockMethodCallHandler(
        MethodChannel('dev.steenbakker.mobile_scanner/scanner/$suffix'),
        null,
      );
    }
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    cameraTestWidgets(
      '$platform uses rear camera without picker for account and response',
      (tester) async {
        cameras = [_camera, _builtIn];
        for (final response in [false, true]) {
          final camera = response
              ? NativeVaultScanCamera.signingResponse()
              : NativeVaultScanCamera();
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: appSupportedLocales(),

              home: AppTheme(data: AppThemeData.light, child: camera.view),
            ),
          );
          await drive(tester, camera.initialized);
          await flush(tester);
          expect(selector, findsNothing);
          expect(find.byType(QrCameraPickerModal), findsNothing);
          final args =
              calls.lastWhere((call) => call.method == 'start').arguments
                  as Map;
          expect(args['facing'], 1); // CameraFacing.back
          expect(args['cameraId'], isNull);
          expect(await drive(tester, camera.retire()), isTrue);
          await tester.pumpWidget(const SizedBox.shrink());
          await flush(tester);
        }
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }

  for (final restricted in [false, true]) {
    cameraTestWidgets(
      'native permission denial is classified without platform diagnostics: restricted=$restricted',
      (tester) async {
        permissionGranted = false;
        const settings = MethodChannel('com.zcash.wallet/camera_permission');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          settings,
          (call) async => restricted ? 'restricted' : 'denied',
        );
        addTearDown(() => messenger.setMockMethodCallHandler(settings, null));
        final camera = NativeVaultScanCamera();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: appSupportedLocales(),

            home: AppTheme(data: AppThemeData.light, child: camera.view),
          ),
        );
        await drive(tester, camera.initialized);
        expect(camera.isRunning, isFalse);
        expect(
          camera.failure,
          restricted
              ? VaultCameraFailure.restricted
              : VaultCameraFailure.permissionDenied,
        );
        expect(await drive(tester, camera.retire()), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await flush(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final response in [false, true]) {
    cameraTestWidgets(
      'camera preserves ${response ? 'response cadence' : 'pairing defaults'} and retirement',
      (tester) async {
        final camera = response
            ? NativeVaultScanCamera.signingResponse()
            : NativeVaultScanCamera();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: appSupportedLocales(),

            home: AppTheme(data: AppThemeData.light, child: camera.view),
          ),
        );
        await drive(tester, camera.initialized);
        await flush(tester);
        final args =
            calls.singleWhere((call) => call.method == 'start').arguments
                as Map;
        expect(args['timeout'], response ? 50 : 250);
        expect(args['binary'], isTrue);
        expect(args['speed'], 1);
        expect(await drive(tester, camera.retire()), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await flush(tester);
      },
    );
  }

  for (final response in [false, true]) {
    cameraTestWidgets(
      'camera reads only binary ${response ? 'response' : 'account'} codes',
      (tester) async {
        final camera = response
            ? NativeVaultScanCamera.signingResponse()
            : NativeVaultScanCamera();
        final frames = <Uint8List>[];
        camera.frames.listen(frames.add);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: appSupportedLocales(),
            home: AppTheme(data: AppThemeData.light, child: camera.view),
          ),
        );
        await drive(tester, camera.initialized);
        for (final value in [
          {'rawValue': 'text-only barcode'},
          {
            'rawValue': 'same',
            'rawBytes': Uint8List.fromList([8, 1, 16, 1, 0, 255]),
          },
          {
            'rawValue': 'same',
            'rawBytes': Uint8List.fromList([8, 1, 16, 5, 128, 192]),
          },
          {
            'rawBytes': Uint8List.fromList([0, 1, 2]),
            'rawPayloadData': Uint8List.fromList([200]),
          },
          {'rawBytes': Uint8List(1569)},
        ]) {
          await tester.runAsync(() async {
            await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
              'dev.steenbakker.mobile_scanner/scanner/event',
              const StandardMethodCodec().encodeSuccessEnvelope({
                'name': 'barcode',
                'data': [
                  {'format': 256, ...value},
                ],
              }),
              (_) {},
            );
          });
          await flush(tester);
        }
        expect(frames, [
          [8, 1, 16, 1, 0, 255],
          [8, 1, 16, 5, 128, 192],
        ]);
        expect(await drive(tester, camera.retire()), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await flush(tester);
      },
    );
  }

  cameraTestWidgets('response cadence removes only consecutive duplicates', (
    tester,
  ) async {
    final camera = NativeVaultScanCamera.signingResponse();
    final frames = <Uint8List>[];
    camera.frames.listen(frames.add);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),

        home: AppTheme(data: AppThemeData.light, child: camera.view),
      ),
    );
    await drive(tester, camera.initialized);
    for (final value in [0, 0, 255, 0]) {
      await tester.runAsync(() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'dev.steenbakker.mobile_scanner/scanner/event',
          const StandardMethodCodec().encodeSuccessEnvelope({
            'name': 'barcode',
            'data': [
              {
                'format': 256,
                'rawBytes': Uint8List.fromList([8, 1, 16, 5, value]),
              },
            ],
          }),
          (_) {},
        );
      });
      await flush(tester);
    }
    expect(frames, [
      [8, 1, 16, 5, 0],
      [8, 1, 16, 5, 255],
      [8, 1, 16, 5, 0],
    ]);
    expect(await drive(tester, camera.retire()), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await flush(tester);
    expect(frames, [
      [8, 1, 16, 5, 0],
      [8, 1, 16, 5, 255],
      [8, 1, 16, 5, 0],
    ]);
  });

  cameraTestWidgets(
    'unmounted camera retires without waiting for an initialization that cannot run',
    (tester) async {
      final camera = NativeVaultScanCamera();
      final retired = await drive(tester, camera.retire());
      expect(retired, isTrue);
      expect(calls.where((call) => call.method == 'start'), isEmpty);
    },
  );

  cameraTestWidgets(
    'retirement during widget force-stop prevents its late automatic start',
    (tester) async {
      initialStop = Completer<void>();
      final camera = NativeVaultScanCamera();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: AppTheme(data: AppThemeData.light, child: camera.view),
        ),
      );
      await flush(tester);
      expect(calls.where((call) => call.method == 'stop'), hasLength(1));
      final retirement = camera.retire();
      await tester.pumpWidget(const SizedBox.shrink());
      initialStop!.complete();
      await flush(tester);
      expect(await drive(tester, retirement), isTrue);
      expect(calls.where((call) => call.method == 'start'), isEmpty);
    },
  );

  cameraTestWidgets(
    'pending platform start settles before actual stop and disposal ACK',
    (tester) async {
      start = Completer<Map<String, Object>>();
      final camera = NativeVaultScanCamera();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: AppTheme(data: AppThemeData.light, child: camera.view),
        ),
      );
      await flush(tester);
      expect(calls.where((call) => call.method == 'start'), hasLength(1));
      var retired = false;
      final retirement = camera.retire().then((value) {
        retired = value;
        return value;
      });
      await flush(tester);
      expect(retired, isFalse);
      expect(calls.where((call) => call.method == 'stop'), hasLength(1));
      start!.complete(_started);
      await flush(tester);
      expect(await drive(tester, retirement), isTrue);
      expect(calls.where((call) => call.method == 'stop'), hasLength(2));
      expect(camera.isRunning, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await flush(tester);
    },
  );

  cameraTestWidgets(
    'platform stop failure stays sticky after all cleanup attempts',
    (tester) async {
      final camera = NativeVaultScanCamera();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: AppTheme(data: AppThemeData.light, child: camera.view),
        ),
      );
      await flush(tester);
      stopFails = true;
      expect(await drive(tester, camera.retire()), isFalse);
      stopFails = false;
      expect(await drive(tester, camera.retire()), isFalse);
      expect(camera.isRunning, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await flush(tester);
    },
  );

  cameraTestWidgets(
    'SDK barcode failure reaches caller without platform diagnostics',
    (tester) async {
      final camera = NativeVaultScanCamera();
      final errors = <Object>[];
      camera.frames.listen((_) {}, onError: errors.add);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: AppTheme(data: AppThemeData.light, child: camera.view),
        ),
      );
      await flush(tester);
      await tester.runAsync(() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'dev.steenbakker.mobile_scanner/scanner/event',
          const StandardMethodCodec().encodeSuccessEnvelope({
            'name': 'barcode',
            'data': ['private-platform-diagnostics'],
          }),
          (_) {},
        );
      });
      await flush(tester);
      expect(errors, hasLength(1));
      expect(errors.single, isA<VaultCameraException>());
      expect(
        (errors.single as VaultCameraException).failure,
        VaultCameraFailure.unavailable,
      );
      expect(await drive(tester, camera.retire()), isTrue);
    },
  );

  if (!desktopCases) return;

  cameraTestWidgets('short signing modal keeps the camera selector in view', (
    tester,
  ) async {
    await tester.runAsync(loadFigmaCompareFonts);
    cameras = [
      _camera,
      _builtIn,
      {..._camera, 'id': 'phone', 'name': 'Phone camera', 'isDefault': false},
    ];
    final camera = NativeVaultScanCamera();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),
        home: AppTheme(
          data: AppThemeData.light,
          child: VaultDesktopSigningModal(
            onCancel: () {},
            scanning: true,
            description: testL10n.vaultDesktopResponseHint,
            stage: VaultDesktopScanner(
              camera: camera,
              percent: 50,
              signing: true,
            ),
          ),
        ),
      ),
    );
    await drive(tester, camera.initialized);
    await flush(tester);
    expect(selector.hitTestable(), findsOneWidget);
    expect(
      tester.getBottomRight(selector).dy,
      lessThanOrEqualTo(
        tester.getBottomRight(find.byType(SingleChildScrollView)).dy,
      ),
    );
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(find.text('Mac camera').hitTestable(), findsOneWidget);
    expect(find.text('Phone camera').hitTestable(), findsOneWidget);
    expect(
      tester.getBottomRight(find.text('Phone camera')).dy,
      lessThan(tester.getBottomRight(find.byType(ListView)).dy),
    );
    expect(await drive(tester, camera.retire()), isTrue);
  });

  Widget desktopView(NativeVaultScanCamera camera) => Center(
    child: SizedBox(
      width: 334,
      child: VaultDesktopScanner(camera: camera, percent: 50),
    ),
  );

  cameraTestWidgets(
    'desktop switch-start failure reaches the owner as a safe cause',
    (tester) async {
      cameras = [_camera, _builtIn];
      final camera = NativeVaultScanCamera();
      final errors = <Object>[];
      camera.frames.listen((_) {}, onError: errors.add);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: AppTheme(data: AppThemeData.light, child: desktopView(camera)),
        ),
      );
      await drive(tester, camera.initialized);
      await flush(tester);
      await tester.tap(selector);
      await tester.pumpAndSettle();
      startFails = true;
      await tester.tap(find.text('Mac camera').last);
      await flush(tester);
      expect(camera.isRunning, isFalse);
      expect(errors, hasLength(1));
      expect(
        (errors.single as VaultCameraException).failure,
        VaultCameraFailure.unavailable,
      );
      expect(find.byType(QrCameraPickerModal), findsNothing);
      expect(await drive(tester, camera.retire()), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      await flush(tester);
    },
  );

  cameraTestWidgets(
    'Mac starts with built-in camera and allows exact device selection',
    (tester) async {
      cameras = [_camera, _builtIn];
      final camera = NativeVaultScanCamera();
      bool? routeCurrent;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: Builder(
            builder: (context) {
              routeCurrent = ModalRoute.isCurrentOf(context);
              return AppTheme(
                data: AppThemeData.light,
                child: desktopView(camera),
              );
            },
          ),
        ),
      );
      expect(routeCurrent, isTrue);
      await drive(tester, camera.initialized);
      await flush(tester);
      expect(
        (calls.firstWhere((c) => c.method == 'start').arguments
            as Map)['cameraId'],
        _builtIn['id'],
      );
      expect(selector.hitTestable(), findsOneWidget);
      expect(find.text('Mac camera'), findsOneWidget);
      expect(
        tester.getTopLeft(selector).dy,
        greaterThan(tester.getBottomLeft(find.byType(QrScanOverlay)).dy),
      );
      await tester.tap(selector);
      await tester.pumpAndSettle();
      expect(selector, findsOneWidget);
      expect(find.byType(QrCameraPickerModal), findsOneWidget);
      expect(
        routeCurrent,
        isTrue,
        reason: 'The camera menu must not cover the signing route.',
      );
      await tester.tap(find.text('Fixture camera').last);
      await tester.pump(const Duration(milliseconds: 400));
      await flush(tester);
      expect(camera.isRunning, isTrue);
      expect(
        (calls.lastWhere((c) => c.method == 'start').arguments
            as Map)['cameraId'],
        _camera['id'],
      );
      expect(find.text('Fixture camera'), findsOneWidget);
      // A switch replaces the platform event stream; hot-plug must still work.
      await tester.runAsync(() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'dev.steenbakker.mobile_scanner/scanner/event',
          const StandardMethodCodec().encodeSuccessEnvelope({
            'name': 'cameras',
            'data': [_builtIn],
          }),
          (_) {},
        );
      });
      await flush(tester);
      expect(selector, findsNothing);
      final retirement = camera.retire();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(await drive(tester, retirement), isTrue);
      await flush(tester);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  cameraTestWidgets(
    'retirement drains camera switch stop and prevents late restart',
    (tester) async {
      cameras = [_camera, _builtIn];
      final camera = NativeVaultScanCamera();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: AppTheme(data: AppThemeData.light, child: desktopView(camera)),
        ),
      );
      await drive(tester, camera.initialized);
      await flush(tester);
      expect(camera.isRunning, isTrue, reason: calls.toString());
      switchingStop = Completer<void>();
      expect(selector, findsOneWidget, reason: calls.toString());
      await tester.tap(selector);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mac camera').last);
      await tester.pump(const Duration(milliseconds: 400));
      await flush(tester);
      var done = false;
      final retirement = camera.retire().then((result) {
        done = true;
        return result;
      });
      await tester.pumpWidget(const SizedBox.shrink());
      await flush(tester);
      expect(done, isFalse);
      switchingStop!.complete();
      expect(await drive(tester, retirement), isTrue);
      expect(calls.where((c) => c.method == 'start'), hasLength(1));
      await flush(tester);
    },
  );

  cameraTestWidgets('one camera hides picker', (tester) async {
    final camera = NativeVaultScanCamera();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),

        home: AppTheme(data: AppThemeData.light, child: desktopView(camera)),
      ),
    );
    await drive(tester, camera.initialized);
    await flush(tester);
    expect(selector, findsNothing);
    expect(await drive(tester, camera.retire()), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await flush(tester);
  });

  cameraTestWidgets(
    'camera hot-plug updates the picker and removed selection',
    (tester) async {
      final camera = NativeVaultScanCamera();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: appSupportedLocales(),

          home: AppTheme(data: AppThemeData.light, child: desktopView(camera)),
        ),
      );
      await drive(tester, camera.initialized);
      await flush(tester);
      Future<void> devices(List<Map<String, Object>> cameras) async {
        await tester.runAsync(() async {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'dev.steenbakker.mobile_scanner/scanner/event',
            const StandardMethodCodec().encodeSuccessEnvelope({
              'name': 'cameras',
              'data': cameras,
            }),
            (_) {},
          );
        });
        await flush(tester);
      }

      await devices([_camera, _builtIn]);
      expect(selector, findsOneWidget);
      // The active device can disappear while two other cameras remain.
      await devices([
        _builtIn,
        {..._builtIn, 'id': 'second-built-in'},
      ]);
      expect(find.text('Select camera'), findsOneWidget);
      await devices([_builtIn]);
      expect(selector, findsNothing);
      final retirement = camera.retire();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(await drive(tester, retirement), isTrue);
      await flush(tester);
    },
  );

  cameraTestWidgets('retirement waits for a pending replacement camera start', (
    tester,
  ) async {
    cameras = [_camera, _builtIn];
    final camera = NativeVaultScanCamera();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),

        home: AppTheme(data: AppThemeData.light, child: desktopView(camera)),
      ),
    );
    await drive(tester, camera.initialized);
    await flush(tester);
    start = Completer<Map<String, Object>>();
    await tester.tap(selector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mac camera').last);
    await tester.pump(const Duration(milliseconds: 400));
    await flush(tester);
    expect(calls.where((c) => c.method == 'start'), hasLength(2));
    var done = false;
    final retirement = camera.retire().then((result) {
      done = true;
      return result;
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await flush(tester);
    expect(done, isFalse);
    start!.complete({..._started, 'camera': _builtIn});
    expect(await drive(tester, retirement), isTrue);
    expect(camera.isRunning, isFalse);
    await flush(tester);
  });

  cameraTestWidgets('failed camera switch stop keeps cleanup failure sticky', (
    tester,
  ) async {
    cameras = [_camera, _builtIn];
    final camera = NativeVaultScanCamera();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),

        home: AppTheme(data: AppThemeData.light, child: desktopView(camera)),
      ),
    );
    await drive(tester, camera.initialized);
    await flush(tester);
    stopFails = true;
    await tester.tap(selector);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mac camera').last);
    await tester.pump(const Duration(milliseconds: 400));
    await flush(tester);
    stopFails = false;
    final retirement = camera.retire();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(await drive(tester, retirement), isFalse);
    expect(await drive(tester, camera.retire()), isFalse);
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
    await flush(tester);
  });

  cameraTestWidgets('replacement scan owner receives its own camera list', (
    tester,
  ) async {
    final first = NativeVaultScanCamera();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),

        home: AppTheme(data: AppThemeData.light, child: desktopView(first)),
      ),
    );
    await drive(tester, first.initialized);
    expect(await drive(tester, first.retire()), isTrue);
    cameras = [_camera, _builtIn];
    final second = NativeVaultScanCamera();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: appSupportedLocales(),

        home: AppTheme(data: AppThemeData.light, child: desktopView(second)),
      ),
    );
    await drive(tester, second.initialized);
    await flush(tester);
    expect(second.isRunning, isTrue);
    expect(selector, findsOneWidget);
    final retirement = second.retire();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(await drive(tester, retirement), isTrue);
    await flush(tester);
  });
}

void cameraTestWidgets(
  String description,
  Future<void> Function(WidgetTester) body, {
  TestVariant<Object?>? variant,
}) {
  testWidgets(
    description,
    body,
    variant: variant ?? TargetPlatformVariant.only(TargetPlatform.windows),
  );
}
