@Tags(['mobile'])
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:zcash_wallet/src/services/native_modal_corners.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:zcash_wallet/src/core/layout/mobile/app_mobile_sheet.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/address_qr_scan_modal.dart'
    show AddressQrCameraStatus;
import 'package:zcash_wallet/src/features/address_scan/widgets/mobile_address_scan_card.dart';
import 'package:zcash_wallet/src/features/address_scan/widgets/mobile_address_scan_view.dart'
    show MobileScanOutcome;
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import '../../support/localized_test_scope.dart';
import '../../support/test_l10n.dart';

const _cameraKey = ValueKey('mobile_address_scan_card_camera');

void _mockCameraAuthorization(String status) {
  const channel = MethodChannel('com.zcash.wallet/camera_permission');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    channel,
    (call) async => call.method == 'authorizationStatus' ? status : null,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

Widget _host(Widget child) {
  return AppTheme(
    data: AppThemeData.dark,
    child: MediaQuery(
      data: const MediaQueryData(size: Size(393, 852)),
      child: LocalizedTestScope(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(width: 361, child: child),
        ),
      ),
    ),
  );
}

/// Reproduces the swap dialog geometry — a bottom-anchored [MobileModalCard]
/// in a stretch Column[Spacer, card]. The MediaQuery comes from the test view
/// (set to 393×852 by [_useSwapViewport]) so the camera-card height clamp is
/// measured against the same surface it's laid out in — an overflow would throw.
Widget _swapHost(Widget child) {
  return AppTheme(
    data: AppThemeData.dark,
    child: LocalizedTestScope(
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Spacer(),
            MobileModalCard(child: child),
          ],
        ),
      ),
    ),
  );
}

/// Sizes the render surface (and thus MediaQuery) to a phone so the camera
/// card's MediaQuery-derived height matches the laid-out height.
void _useSwapViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

MobileAddressScanCard _card(
  MobileScannerController controller, {
  String? caption,
  String? permissionTitle,
  VoidCallback? onClose,
  ValueChanged<String>? onScanned,
}) {
  return MobileAddressScanCard(
    controller: controller,
    caption: caption ?? 'Scan a Zcash QR code to continue',
    permissionTitle: permissionTitle ?? 'Scan the address QR code',
    resolve: (raw) async => MobileScanOutcome.accepted(raw),
    onScanned: onScanned ?? (_) {},
    onClose: onClose ?? () {},
  );
}

bool _hasRoundedCameraClip(WidgetTester tester) {
  final cameraClips = tester.widgetList<ClipRRect>(
    find.ancestor(of: find.byKey(_cameraKey), matching: find.byType(ClipRRect)),
  );
  return cameraClips.any(
    (clip) =>
        clip.borderRadius == BorderRadius.circular(AppRadii.xLarge) &&
        clip.clipBehavior == Clip.antiAliasWithSaveLayer,
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeModalCorners.channel,
      (_) async => null,
    );
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      NativeModalCorners.channel,
      null,
    );
  });
  testWidgets('progress resumes at the visible value and resets for a new QR', (
    tester,
  ) async {
    Future<void> show(int parts, int percent, {bool reduced = false}) =>
        tester.pumpWidget(
          _host(
            MediaQuery(
              data: MediaQueryData(
                size: const Size(393, 852),
                disableAnimations: reduced,
              ),
              child: MobileAddressScanCardContent(
                status: AddressQrCameraStatus.active,
                onTorch: null,
                onClose: () {},
                onRetry: () {},
                progressKey: ValueKey(parts),
                progressPercent: percent,
              ),
            ),
          ),
        );

    await show(4, 50, reduced: true);
    expect(find.text('Scanning... 50%'), findsOneWidget);
    await show(4, 50);
    expect(find.text('Scanning... 50%'), findsOneWidget);
    await show(4, 75);
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Scanning... 75%'), findsOneWidget);
    await show(5, 20);
    expect(find.text('Scanning... 0%'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('Scanning... 20%'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final (bottomInset, keyboardInset) in [
      (34.0, 0.0),
      (48.0, 0.0),
      (34.0, 200.0),
    ]) {
      testWidgets(
        'scanner keeps its top aligned on $platform with bottom inset '
        '$bottomInset and keyboard $keyboardInset',
        (tester) async {
          _useSwapViewport(tester);
          tester.view.viewPadding = FakeViewPadding(bottom: bottomInset);
          tester.view.padding = FakeViewPadding(
            bottom: keyboardInset > 0 ? 0 : bottomInset,
          );
          tester.view.viewInsets = FakeViewPadding(bottom: keyboardInset);
          addTearDown(tester.view.resetViewPadding);
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewInsets);
          final controller = MobileScannerController(autoStart: false);
          addTearDown(controller.dispose);
          controller.value = controller.value.copyWith(
            isInitialized: true,
            isRunning: true,
          );

          await tester.pumpWidget(_swapHost(_card(controller)));
          await tester.pump();

          final camera = tester.getRect(find.byKey(_cameraKey));
          final systemClearance = keyboardInset > 0
              ? keyboardInset
              : platform == TargetPlatform.iOS
              ? 0.0
              : bottomInset;
          // With no status-bar inset, the top nav ends at y=72; the
          // scanner keeps its one-pixel overlap while bottom insets vary.
          expect(camera.topLeft, const Offset(16, 71));
          expect(393 - camera.right, 16);
          expect(852 - camera.bottom - systemClearance, 16);
          expect(tester.takeException(), isNull);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }
  }

  testWidgets('requesting access shows the permission card and Cancel', (
    tester,
  ) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);
    var closed = 0;

    await tester.pumpWidget(_host(_card(controller, onClose: () => closed++)));
    await tester.pump();

    // The permission card (not the camera chrome) is shown while access is
    // still being requested.
    expect(find.text('Scan the address QR code'), findsOneWidget);
    expect(find.text('Grant access to your camera'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_address_scan_cancel_button')),
      findsOneWidget,
    );
    // No retry button until access is actually denied.
    expect(
      find.byKey(const ValueKey('mobile_address_scan_retry_button')),
      findsNothing,
    );

    await tester.tap(
      find.byKey(const ValueKey('mobile_address_scan_cancel_button')),
    );
    expect(closed, 1);
  });

  testWidgets('a result that arrives after Close is dropped', (tester) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);
    final validation = Completer<MobileScanOutcome>();
    final scanned = <String>[];
    var closed = 0;

    await tester.pumpWidget(
      _host(
        MobileAddressScanCard(
          controller: controller,
          resolve: (_) => validation.future,
          onScanned: scanned.add,
          onClose: () => closed++,
        ),
      ),
    );
    await tester.pump();
    tester
        .widget<PlainQrScannerView>(find.byKey(_cameraKey, skipOffstage: false))
        .onComplete('0xabc');
    await tester.pump();
    await tester.tap(find.text('Cancel'));
    expect(closed, 1);

    validation.complete(const MobileScanOutcome.accepted('0xabc'));
    await tester.pump();
    expect(scanned, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a code read while covered lets the camera scan again', (
    tester,
  ) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);
    final navigator = GlobalKey<NavigatorState>();
    final scanned = <String>[];
    await tester.pumpWidget(
      _host(
        Navigator(
          key: navigator,
          onGenerateRoute: (_) => PageRouteBuilder<void>(
            pageBuilder: (_, _, _) => _card(controller, onScanned: scanned.add),
          ),
        ),
      ),
    );
    await tester.pump();
    PlainQrScannerView camera() => tester.widget<PlainQrScannerView>(
      find.byKey(_cameraKey, skipOffstage: false),
    );

    unawaited(
      navigator.currentState!.push(
        PageRouteBuilder<void>(
          opaque: false,
          pageBuilder: (_, _, _) => const SizedBox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // The camera latches on the code it reports; the covered scanner drops it.
    final latched = camera().scanSessionResetToken;
    camera().onComplete('0xabc');
    await tester.pump();
    expect(scanned, isEmpty);
    expect(camera().scanSessionResetToken, latched);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(camera().scanSessionResetToken, isNot(latched));
    camera().onComplete('0xdef');
    await tester.pump();
    expect(scanned, ['0xdef']);
  });

  testWidgets('custom copy replaces the default Zcash scan copy', (
    tester,
  ) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _host(
        _card(
          controller,
          caption: 'Scan Ethereum QR code',
          permissionTitle: 'Scan Ethereum QR code',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Scan Ethereum QR code'), findsOneWidget);
    expect(find.text('Scan a Zcash QR code to continue'), findsNothing);
    expect(find.text('Scan the address QR code'), findsNothing);

    controller.value = controller.value.copyWith(
      isInitialized: true,
      isRunning: true,
    );
    await tester.pump();

    expect(find.text('Scan Ethereum QR code'), findsOneWidget);
    expect(find.text('Scan a Zcash QR code to continue'), findsNothing);
  });

  testWidgets('denied access swaps in the retry copy and action', (
    tester,
  ) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_host(_card(controller)));
    await tester.pump();

    controller.value = controller.value.copyWith(
      isInitialized: true,
      error: const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      ),
    );
    await tester.pump();

    expect(find.text("You've denied camera access"), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile_address_scan_retry_button')),
      findsOneWidget,
    );
    expect(find.text('Request again'), findsOneWidget);
  });

  testWidgets('unavailable camera keeps a Try again recovery action', (
    tester,
  ) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_host(_card(controller)));
    await tester.pump();

    controller.value = controller.value.copyWith(
      error: const MobileScannerException(
        errorCode: MobileScannerErrorCode.controllerUninitialized,
      ),
    );
    await tester.pump();

    expect(find.text('Camera unavailable'), findsOneWidget);
    // A recoverable open failure must stay actionable in-card.
    expect(
      find.byKey(const ValueKey('mobile_address_scan_retry_button')),
      findsOneWidget,
    );
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('a plugin error message stays off the card', (tester) async {
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_host(_card(controller)));
    await tester.pump();

    controller.value = controller.value.copyWith(
      error: const MobileScannerException(
        errorCode: MobileScannerErrorCode.genericError,
        errorDetails: MobileScannerErrorDetails(message: 'AVFoundation -11814'),
      ),
    );
    await tester.pump();

    // A camera that failed to open is not a missing camera. The plugin's
    // text is only logged.
    expect(find.text(testL10n.addressScanCameraOpenFailed), findsOneWidget);
    expect(
      find.text('Address QR scanning needs a camera on this device.'),
      findsNothing,
    );
    expect(find.textContaining('AVFoundation -11814'), findsNothing);
  });

  testWidgets('restricted access explains the block instead of asking again', (
    tester,
  ) async {
    _mockCameraAuthorization('restricted');
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_host(_card(controller)));
    await tester.pump();

    controller.value = controller.value.copyWith(
      isInitialized: true,
      error: const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      ),
    );
    await tester.pump();

    expect(find.text('Camera access is restricted'), findsOneWidget);
    expect(find.text('Screen Time or device management'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Request again'), findsNothing);
    expect(find.text("You've denied camera access"), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS denial that is not restricted keeps the denied copy', (
    tester,
  ) async {
    _mockCameraAuthorization('denied');
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(_host(_card(controller)));
    await tester.pump();

    controller.value = controller.value.copyWith(
      isInitialized: true,
      error: const MobileScannerException(
        errorCode: MobileScannerErrorCode.permissionDenied,
      ),
    );
    await tester.pump();

    expect(find.text("You've denied camera access"), findsOneWidget);
    expect(find.text('Request again'), findsOneWidget);
    expect(find.text('Camera access is restricted'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('camera-state morph preserves the single camera element', (
    tester,
  ) async {
    _useSwapViewport(tester);
    final controller = MobileScannerController(autoStart: false);
    addTearDown(controller.dispose);

    // Real swap geometry so the camera-card height clamp is exercised under the
    // Column[Spacer, MobileModalCard] flex layout; an overflow would throw.
    await tester.pumpWidget(_swapHost(_card(controller)));
    await tester.pump();

    // Permission card first; the camera preview is already mounted behind it.
    expect(find.text('Scan the address QR code'), findsOneWidget);
    expect(find.byKey(_cameraKey), findsNothing);
    final cameraElement = tester.element(
      find.byKey(_cameraKey, skipOffstage: false),
    );

    // Granted-but-spinning-up → the camera card takes over (loading veil).
    controller.value = controller.value.copyWith(isInitialized: true);
    await tester.pump();
    expect(find.text('Loading...'), findsOneWidget);
    expect(find.text('Scan the address QR code'), findsNothing);
    // The single controller's preview element survives the morph (same Element
    // at the same keyed position), so the camera never restarts.
    expect(
      identical(tester.element(find.byKey(_cameraKey)), cameraElement),
      isTrue,
    );
    expect(_hasRoundedCameraClip(tester), isTrue);

    // Running camera preview keeps the same rounded surface.
    controller.value = controller.value.copyWith(isRunning: true);
    await tester.pump();
    expect(find.text('Scan a Zcash QR code to continue'), findsOneWidget);
    expect(
      identical(tester.element(find.byKey(_cameraKey)), cameraElement),
      isTrue,
    );
    expect(_hasRoundedCameraClip(tester), isTrue);

    // Morph back; the permission card returns over the still-mounted camera.
    controller.value = controller.value.copyWith(isInitialized: false);
    await tester.pump();
    expect(find.text('Scan the address QR code'), findsOneWidget);
    expect(find.byKey(_cameraKey), findsNothing);
    expect(
      identical(
        tester.element(find.byKey(_cameraKey, skipOffstage: false)),
        cameraElement,
      ),
      isTrue,
    );
  });
}
