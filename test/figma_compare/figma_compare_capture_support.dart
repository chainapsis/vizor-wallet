import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_app.dart';
import 'package:zcash_wallet/figma_compare/figma_compare_configuration.dart';
import 'package:zcash_wallet/src/core/layout/app_form_factor.dart';
import 'package:zcash_wallet/src/core/widgets/app_segmented_control.dart';
import 'package:zcash_wallet/src/features/receive/widgets/transparent_receive_selector.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';

import 'figma_compare_font_loader.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_background.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_amount_view.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/quantum_vault_screens.dart';

const _windowAppearanceChannel = MethodChannel(
  'com.zcash.wallet/window_appearance',
);
const _privacyExposureChannel = MethodChannel(
  'com.zcash.wallet/privacy_exposure',
);
const _privacyShieldChannel = MethodChannel('com.zcash.wallet/privacy_shield');

void runFigmaCompareCaptureTest({
  required AppFormFactor expectedFormFactor,
  required Size defaultLogicalSize,
  required double defaultPixelRatio,
  FigmaCompareConfiguration? overrideConfiguration,
  Future<void> Function(WidgetTester tester)? beforeCapture,
  TargetPlatform mobilePlatform = TargetPlatform.iOS,
  bool captureRootOverlay = false,
  EdgeInsets? logicalSafeInsets,
}) {
  final languageTag = overrideConfiguration?.language?.tag;
  final testName =
      'captures ${overrideConfiguration?.scenarioId ?? 'configured scenario'} ${overrideConfiguration?.themeMode.name ?? ''}'
      '${languageTag == null ? '' : ' $languageTag'}';
  testWidgets(testName, (tester) async {
    expect(
      kAppFormFactor,
      expectedFormFactor,
      reason:
          'The capture test was compiled with the wrong form factor. Use '
          'scripts/figma-compare.sh so the required define is always passed.',
    );

    final previousPlatform = debugDefaultTargetPlatformOverride;
    final previousShadows = debugDisableShadows;
    final previousCursor = EditableText.debugDeterministicCursor;
    try {
      debugDefaultTargetPlatformOverride =
          expectedFormFactor == AppFormFactor.mobile
          ? mobilePlatform
          : TargetPlatform.macOS;

      final configuration =
          overrideConfiguration ??
          FigmaCompareConfiguration.fromEnvironment(
            defaultLogicalSize: defaultLogicalSize,
            defaultPixelRatio: defaultPixelRatio,
            defaultScenarioId: expectedFormFactor == AppFormFactor.mobile
                ? 'mobile-home-default'
                : 'pay-recipient',
          );
      final scenario = configuration.resolveScenario(expectedFormFactor);
      if (scenario.platform != null) {
        debugDefaultTargetPlatformOverride = scenario.platform;
      }
      if (scenario.renderShadows) {
        debugDisableShadows = false;
      }
      if (scenario.allowFocus) {
        EditableText.debugDeterministicCursor = true;
      }
      final output = File(
        configuration.outputPath.isEmpty
            ? '${Directory.systemTemp.path}/vizor-figma-compare/'
                  '${scenario.id}/content.widget.png'
            : configuration.outputPath,
      ).absolute;
      output.parent.createSync(recursive: true);

      tester.view.devicePixelRatio = configuration.pixelRatio;
      tester.view.physicalSize = Size(
        configuration.logicalSize.width * configuration.pixelRatio,
        configuration.logicalSize.height * configuration.pixelRatio,
      );
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final safeInsets =
          logicalSafeInsets ??
          (expectedFormFactor == AppFormFactor.mobile
              ? const EdgeInsets.only(top: 59, bottom: 34)
              : EdgeInsets.zero);
      if (safeInsets != EdgeInsets.zero) {
        final insets = FakeViewPadding(
          top: safeInsets.top * configuration.pixelRatio,
          bottom: safeInsets.bottom * configuration.pixelRatio,
          left: safeInsets.left * configuration.pixelRatio,
          right: safeInsets.right * configuration.pixelRatio,
        );
        tester.view.padding = insets;
        tester.view.viewPadding = insets;
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
      }

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        _windowAppearanceChannel,
        (_) async => null,
      );
      addTearDown(
        () =>
            messenger.setMockMethodCallHandler(_windowAppearanceChannel, null),
      );
      // Widget captures render app content without the native privacy plugins.
      // Keep secret-screen previews in a deterministic, foreground-safe state.
      messenger.setMockMethodCallHandler(
        _privacyExposureChannel,
        (_) async => null,
      );
      messenger.setMockMethodCallHandler(_privacyShieldChannel, (call) async {
        final visible = (call.arguments as Map?)?['visible'] == true;
        return {'visible': visible, 'state': visible ? 'applied' : 'disabled'};
      });
      addTearDown(() async {
        // Cancel EventChannel subscriptions before removing their mocks.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        messenger.setMockMethodCallHandler(_privacyExposureChannel, null);
        messenger.setMockMethodCallHandler(_privacyShieldChannel, null);
      });

      await loadFigmaCompareFonts();
      final language = configuration.language;
      final captureBoundaryKey = GlobalKey();
      final app = FigmaCompareApp(
        scenario: scenario,
        themeMode: configuration.themeMode,
        captureBoundaryKey: captureRootOverlay
            ? GlobalKey()
            : captureBoundaryKey,
        locale: language?.locale,
      );
      // Pageless dialogs live in the root Navigator, outside the scenario body.
      await tester.pumpWidget(
        captureRootOverlay
            ? RepaintBoundary(key: captureBoundaryKey, child: app)
            : app,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await _precacheRenderedImages(tester);
      if (find.byType(PostQuantumVaultBackground).evaluate().isNotEmpty) {
        // Compare the actual Umbra shader, never its async loading fallback.
        await tester.runAsync(PostQuantumVaultBackground.loadProgram);
        await tester.pump();
      }
      // Capture the expanding success ripple as in the two vault frames.
      final vaultSuccess =
          scenario.id == 'pq-deposited' || scenario.id == 'pq-withdrawn';
      // Route- and provider-driven modal scenarios are presented after the
      // first frame. Advance the standard Material sheet transition to its
      // resting state without using pumpAndSettle, which would hang on the
      // intentionally looping home-screen illustration motion.
      await tester.pump(Duration(milliseconds: vaultSuccess ? 252 : 400));
      // Prepared iOS sheets first lay out offstage for native corners, then
      // start their entrance on a post-frame callback. Advance that entrance
      // too; a single pump may capture its first, almost invisible frame.
      if (!vaultSuccess) await tester.pump(const Duration(milliseconds: 400));

      if (scenario.id == 'mobile-home-receive-options-sheet') {
        await tester.tap(find.byKey(const ValueKey('mobile_home_receive')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byKey(const ValueKey('receive_options_redeem_gift_card')),
          findsOneWidget,
        );
      }

      if (scenario.id == 'desktop-voting-keystone-enlarged') {
        await tester.tap(find.byKey(const ValueKey('voting_enlarge_qr')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('voting_qr_overlay')), findsOneWidget);
      }

      if (scenario.id == 'activity-swap-failed-support' ||
          scenario.id == 'activity-pay-failed-support') {
        final prompt = find.byKey(const ValueKey('swap_support_prompt'));
        await tester.ensureVisible(prompt);
        await tester.tap(prompt);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
      }

      if (scenario.id == 'activity-swap-deposit-recovery-open') {
        final help = find.byKey(const ValueKey('swap_deposit_recovery_help'));
        await tester.ensureVisible(help);
        await tester.tap(help);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        expect(
          find.byKey(const ValueKey('swap_deposit_recovery_details')),
          findsOneWidget,
        );
      }

      for (final key in scenario.tapBeforeCaptureKeys) {
        final target = find.byKey(ValueKey(key));
        expect(target.hitTestable(), findsOneWidget);
        await tester.tap(target);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      if (scenario.id.startsWith('mobile-settings-secret-passphrase-reveal')) {
        // The passcode gate can itself scroll at large text sizes. Verify
        // the preview completed its mock biometric check before scrolling.
        expect(find.byKey(const ValueKey('mobile_seed_copy')), findsOneWidget);
      }

      if (scenario.scrollToEnd) {
        final scrollable = find.byType(Scrollable);
        expect(scrollable, findsOneWidget);
        final state = tester.state<ScrollableState>(scrollable);
        state.position.jumpTo(state.position.maxScrollExtent);
        await tester.pump();
      }

      if (scenario.id.startsWith('mobile-shield-')) {
        // Rasterized glyph targets are prepared by the real engine outside the
        // test clock. Use a fixed seed and fixed timestamps for motion captures.
        if (configuration.outputPath.isNotEmpty) {
          for (var i = 0; i < 30; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 17));
          }
          for (var i = 0; i < 180; i++) {
            await tester.pump(const Duration(milliseconds: 17));
          }
          if (scenario.id == 'mobile-shield-result' ||
              scenario.id == 'mobile-shield-reference-result') {
            for (var i = 0; i < 240; i++) {
              await tester.pump(const Duration(milliseconds: 17));
            }
          }
        } else {
          for (var i = 0; i < 2; i++) {
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump(const Duration(milliseconds: 17));
          }
          for (var i = 0; i < 60; i++) {
            await tester.pump(const Duration(milliseconds: 51));
          }
          if (scenario.id == 'mobile-shield-result' ||
              scenario.id == 'mobile-shield-reference-result') {
            for (var i = 0; i < 80; i++) {
              await tester.pump(const Duration(milliseconds: 51));
            }
          }
        }
      }
      if (const {
        'receive-desktop-quantum-safe',
        'receive-desktop-post-nu8-shielded',
        'mobile-receive-post-nu8-shielded',
        'receive-desktop-legacy',
        'receive-desktop-subtype-transition',
        'mobile-receive-quantum-safe',
        'mobile-receive-shielded',
        'receive-desktop-live-shielded',
        'mobile-receive-legacy',
        'mobile-receive-subtype-transition',
      }.contains(scenario.id)) {
        final pool = scenario.id.endsWith('shielded')
            ? 'shielded'
            : 'transparent';
        final card = find.byKey(
          ValueKey(
            expectedFormFactor == AppFormFactor.mobile
                ? 'mobile_receive_qr_$pool'
                : 'receive_qr_$pool',
          ),
        );
        final bitmap = find.descendant(
          of: find.descendant(
            of: card,
            matching: find.byType(ReceiveQrSurface),
          ),
          matching: find.byType(RawImage),
        );
        // Badge decoding/rasterization uses the real engine, while the live
        // Receive pager can keep scheduling frames after its QR is ready.
        for (var i = 0; i < 100 && bitmap.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(bitmap, findsOneWidget);
        if (scenario.id == 'receive-desktop-subtype-transition' ||
            scenario.id == 'mobile-receive-subtype-transition') {
          final legacy = find.byKey(
            const ValueKey('receive_transparent_kind_legacy'),
          );
          expect(legacy.hitTestable(), findsOneWidget);
          await tester.tap(legacy);
          await tester.pump();
          // Decode the replacement QR without advancing the transition clock.
          for (var i = 0; i < 100 && bitmap.evaluate().isEmpty; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
          }
          expect(bitmap, findsOneWidget);
          await tester.pump(
            Duration(
              milliseconds: expectedFormFactor == AppFormFactor.mobile
                  ? 45
                  : 210,
            ),
          );
          final selector = tester
              .widget<AppSegmentedControl<TransparentReceiveKind>>(
                find.byKey(const ValueKey('receive_transparent_kind_tabs')),
              );
          expect(selector.selected, TransparentReceiveKind.legacy);
          // Public receiver selection is immediate; only the details reflow.
          expect(
            selector.position,
            TransparentReceiveKind.legacy.index.toDouble(),
          );
        }
      }
      if (const {
        'pq-deposit',
        'pq-picker',
        'pq-withdraw',
      }.contains(scenario.id)) {
        await tester.enterText(find.byType(TextField), '12');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        // The valid input must drive the production route's enabled state.
        final view = tester.widget<PostQuantumAmountView>(
          find.byType(PostQuantumAmountView),
        );
        expect(view.onContinue, isNotNull);
        if (scenario.id == 'pq-deposit') {
          expect(view.destinationAddress, isNotEmpty);
        }
        if (scenario.id == 'pq-picker') {
          view.onChooseSource!();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 550));
          await tester.pump();
        }
      }
      if (scenario.id == 'pq-before-move') {
        tester
            .widget<QuantumVaultBeforeMoveView>(
              find.byType(QuantumVaultBeforeMoveView),
            )
            .onUnderstoodChanged!();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      if (beforeCapture != null) await beforeCapture(tester);
      expect(tester.takeException(), isNull);

      if (configuration.outputPath.isEmpty) {
        expect(find.byKey(captureBoundaryKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      } else {
        final renderObject = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(captureBoundaryKey),
        );
        // Finder golden capture defaults to pixelRatio 1, regardless of the
        // simulated view DPR. Export at the requested physical resolution.
        final image = (await tester.runAsync<ui.Image>(
          () => renderObject.toImage(pixelRatio: configuration.pixelRatio),
        ))!;
        try {
          expect(
            image.width,
            (renderObject.size.width * configuration.pixelRatio).ceil(),
          );
          expect(
            image.height,
            (renderObject.size.height * configuration.pixelRatio).ceil(),
          );
          await expectLater(image, matchesGoldenFile(output.uri));
        } finally {
          image.dispose();
        }
      }
      debugPrint(
        'Figma comparison widget: ${output.path} '
        '(${configuration.logicalSize.width.toInt()}x'
        '${configuration.logicalSize.height.toInt()} logical, exported at '
        'DPR ${configuration.pixelRatio})',
      );
    } finally {
      // Flutter checks debug-variable invariants before addTearDown callbacks.
      debugDefaultTargetPlatformOverride = previousPlatform;
      debugDisableShadows = previousShadows;
      EditableText.debugDeterministicCursor = previousCursor;
    }
  });
}

Future<void> _precacheRenderedImages(WidgetTester tester) async {
  final cachedProviders = <ImageProvider<Object>>{};
  final images = [
    for (final element in find.byType(Image).evaluate())
      (image: element.widget as Image, context: element),
  ];
  await tester.runAsync(() async {
    for (final entry in images) {
      if (!cachedProviders.add(entry.image.image)) continue;
      await precacheImage(entry.image.image, entry.context);
    }
  });
}
