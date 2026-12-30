@Tags(['mobile'])
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_icon.dart';
import 'package:zcash_wallet/src/features/keystone/widgets/mobile_keystone_pczt_signing_flow.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart'
    show ApiWalletError, ApiWalletErrorCode;
import 'package:zcash_wallet/src/services/qr_scanner.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

void main() {
  Future<void> pumpPastScanCompleteHold(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  testWidgets('shows an animated QR skeleton while preparing PCZT', (
    tester,
  ) async {
    final prepareCompleter = Completer<MobileKeystonePcztSigningPayload>();
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) => prepareCompleter.future,
            onSigned: (_, _, _, _) async {},
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    final placeholder = find.byKey(
      const ValueKey('test_keystone_sign_qr_placeholder'),
    );
    expect(placeholder, findsOneWidget);
    expect(
      find.descendant(of: placeholder, matching: find.byType(AnimatedBuilder)),
      findsOneWidget,
    );
    expect(find.text('Loading QR code ...'), findsOneWidget);

    prepareCompleter.complete(
      MobileKeystonePcztSigningPayload(
        urParts: const ['ur:zcash-pczt/test'],
        pcztWithProofs: Future.value(const [1, 2, 3]),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('test_keystone_sign_qr_stage')),
      findsOneWidget,
    );
  });

  testWidgets(
    'preserves the mobile QR pattern when reserving whole pixel modules',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Center(
              child: TextButton(
                key: const ValueKey('open_signing'),
                onPressed: () => context.push('/sign'),
                child: const Text('Open signing'),
              ),
            ),
          ),
          GoRoute(
            path: '/sign',
            builder: (_, _) => MobileKeystonePcztSigningFlow(
              title: 'Confirm transaction',
              description: 'Scan with Keystone.',
              keyPrefix: 'test_keystone_sign',
              preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
                urParts: const ['ur:zcash-pczt/test'],
                pcztWithProofs: Future.value(const [1, 2, 3]),
              ),
              onSigned: (_, _, _, _) async {},
              friendlyError: (_) => 'Keystone signing failed.',
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open_signing')));
      await tester.pumpAndSettle();

      expect(
        tester.getSize(find.byKey(const ValueKey('test_keystone_sign_screen'))),
        const Size(393, 852),
      );
      expect(
        tester.getSize(
          find.byKey(const ValueKey('test_keystone_sign_qr_frame')),
        ),
        const Size(330, 330),
      );
      expect(
        tester.getSize(
          find.byKey(const ValueKey('test_keystone_sign_qr_stage')),
        ),
        const Size(330, 330),
      );
      expect(
        tester.getSize(
          find.byKey(const ValueKey('test_keystone_sign_progress_track')),
        ),
        const Size(196, 6),
      );
      expect(
        tester
            .getSize(
              find.byKey(const ValueKey('test_keystone_sign_progress_fill')),
            )
            .width,
        closeTo(98, 0.01),
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is AppIcon &&
              widget.name == AppIcons.keystoneScan &&
              widget.size == 18.3335,
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is AppIcon &&
              widget.name == AppIcons.chevronForward &&
              widget.size == 20,
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('does not clip the scan-optimized QR surface', (tester) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            onSigned: (_, _, _, _) async {},
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();

    final qrStage = find.byKey(const ValueKey('test_keystone_sign_qr_stage'));
    expect(qrStage, findsOneWidget);
    expect(
      find.ancestor(of: qrStage, matching: find.byType(ClipRRect)),
      findsNothing,
    );
  });

  testWidgets('clears fallback text decorations on full-screen routes', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => DefaultTextStyle(
            style: const TextStyle(decoration: TextDecoration.underline),
            child: MobileKeystonePcztSigningFlow(
              title: 'Confirm transaction',
              description: 'Scan with Keystone.',
              keyPrefix: 'test_keystone_sign',
              preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
                urParts: const ['ur:zcash-pczt/test'],
                pcztWithProofs: Future.value(const [1, 2, 3]),
              ),
              scannerBuilder: (_, _, _, _) =>
                  const SizedBox(key: ValueKey('fake_keystone_scanner')),
              forceScannerActiveForTesting: true,
              onSigned: (_, _, _, _) async {},
              friendlyError: (_) => 'Keystone signing failed.',
            ),
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();

    expect(
      DefaultTextStyle.of(
        tester.element(find.text('Step 1/2')),
      ).style.decoration,
      TextDecoration.none,
    );
    expect(
      DefaultTextStyle.of(
        tester.element(find.text('Scan with Keystone')),
      ).style.decoration,
      TextDecoration.none,
    );

    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();

    expect(
      DefaultTextStyle.of(
        tester.element(find.text('Step 2/2')),
      ).style.decoration,
      TextDecoration.none,
    );
    expect(
      DefaultTextStyle.of(
        tester.element(find.text('Confirm with Keystone')),
      ).style.decoration,
      TextDecoration.none,
    );
  });

  testWidgets('uses concise failed subtitle instead of the signing description', (
    tester,
  ) async {
    const longDescription =
        'Use your Keystone wallet to scan this transaction QR code. '
        'Follow the steps on your device.';
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            failedTitle: 'Keystone signing failed',
            description: longDescription,
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => throw StateError('prepare failed'),
            onSigned: (_, _, _, _) async {},
            friendlyError: (_) =>
                'Keystone signing could not be prepared. Go back and try again.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pump();
    await tester.pump();

    expect(find.text('Keystone signing failed'), findsOneWidget);
    expect(find.text('Try again with Keystone'), findsOneWidget);
    expect(find.text(longDescription), findsNothing);
  });

  testWidgets(
    'retry prepares the same Keystone request after a temporary failure',
    (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            home: AppTheme(
              data: AppThemeData.light,
              child: MobileKeystonePcztSigningFlow(
                title: 'Confirm transaction',
                description: 'Scan with Keystone.',
                keyPrefix: 'retry_keystone',
                preparePczt: (_, _) async {
                  if (++attempts == 1) {
                    throw const ApiWalletError(
                      code: ApiWalletErrorCode.retryAfterRecovery,
                      message: 'offline',
                    );
                  }
                  return MobileKeystonePcztSigningPayload(
                    urParts: const ['ur:zcash-pczt/test'],
                    pcztWithProofs: Future.value(const [1, 2, 3]),
                  );
                },
                onSigned: (_, _, _, _) async {},
                friendlyError: (_) => 'Offline',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(attempts, 2);
      expect(find.text('Retry'), findsNothing);
      expect(
        find.byKey(const ValueKey('retry_keystone_qr_stage')),
        findsOneWidget,
      );
    },
  );

  testWidgets('positions scanner controls to the Figma Step 2 frame', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            scannerBuilder: (_, _, _, _) =>
                const SizedBox(key: ValueKey('fake_keystone_scanner')),
            forceScannerActiveForTesting: true,
            onSigned: (_, _, _, _) async {},
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();

    final viewfinder = find.byKey(
      const ValueKey('test_keystone_sign_scan_viewfinder'),
    );
    final caption = find.byKey(
      const ValueKey('test_keystone_sign_scan_caption'),
    );
    final flashlight = find.byKey(
      const ValueKey('test_keystone_sign_flashlight_action'),
    );
    final scrimHole = find.byKey(
      const ValueKey('test_keystone_sign_scan_scrim_hole'),
    );
    final qrAction = find.byKey(const ValueKey('test_keystone_sign_qr_action'));

    expect(tester.getTopLeft(viewfinder), const Offset(55, 293));
    expect(tester.getSize(viewfinder), const Size(285, 285));
    expect(tester.getTopLeft(scrimHole), const Offset(55, 293));
    expect(tester.getSize(scrimHole), const Size(285, 285));
    expect(tester.getTopLeft(caption), const Offset(65, 628));
    expect(tester.getSize(caption).width, 263);
    expect(tester.getTopLeft(flashlight), const Offset(32, 762));
    expect(tester.getSize(flashlight), const Size(40, 40));
    final flashlightTapTarget = find.ancestor(
      of: flashlight,
      matching: find.byType(GestureDetector),
    );
    expect(
      tester.widget<GestureDetector>(flashlightTapTarget.first).onTap,
      isNotNull,
    );
    expect(tester.getTopLeft(qrAction), const Offset(321, 762));
    expect(tester.getSize(qrAction), const Size(40, 40));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Icon &&
            widget.icon == Icons.flashlight_on_outlined &&
            widget.size == 30,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is AppIcon &&
            widget.name == AppIcons.qr &&
            widget.size == 26,
      ),
      findsOneWidget,
    );
  });

  testWidgets('scanner progress follows Reduce Motion changes during a scan', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final reduced = ValueNotifier(false);
    addTearDown(reduced.dispose);
    ValueChanged<int>? reportProgress;

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            scannerBuilder: (_, _, onProgress, _) {
              reportProgress = onProgress;
              return const SizedBox(key: ValueKey('fake_keystone_scanner'));
            },
            forceScannerActiveForTesting: true,
            onSigned: (_, _, _, _) async {},
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (context, child) => ValueListenableBuilder<bool>(
            valueListenable: reduced,
            child: AppTheme(data: AppThemeData.light, child: child!),
            builder: (context, disable, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: disable),
              child: child!,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();

    final progressBar = find.byKey(
      const ValueKey('test_keystone_sign_scan_progress_bar'),
    );
    expect(progressBar, findsNothing);
    expect(
      find.text('Scan the QR code on your Keystone to confirm'),
      findsOneWidget,
    );

    const half = Duration(milliseconds: 110);
    void expectPercent(int value) =>
        expect(find.text('Scanning... $value%'), findsOneWidget);
    void expectBetween(int low, int high) {
      final text = tester.widget<Text>(find.textContaining('Scanning... '));
      final percent = int.parse(
        RegExp(r'([0-9]+)%').firstMatch(text.data!)![1]!,
      );
      expect(percent, greaterThan(low));
      expect(percent, lessThan(high));
    }

    reportProgress!(40);
    await tester.pump();
    expectPercent(0);
    await tester.pump(half);
    expectBetween(0, 40);
    await tester.pump(half);
    expectPercent(40);

    reportProgress!(60);
    await tester.pump();
    await tester.pump(half);
    expectBetween(40, 60);
    reduced.value = true;
    await tester.pump();
    expectPercent(60);

    reportProgress!(80);
    await tester.pump();
    expectPercent(80);
    await tester.pump(half);
    expectPercent(80);
    await tester.pump(half);
    expectPercent(80);

    reduced.value = false;
    await tester.pump();
    expectPercent(80);
    reportProgress!(100);
    await tester.pump();
    expectPercent(80);
    await tester.pump(half);
    expectBetween(80, 100);
    await tester.pump(half);
    expectPercent(100);
    expect(progressBar, findsNothing);
  });

  testWidgets('scan progress replaces stale scanner hints', (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    ValueChanged<ScanResult>? completeScan;
    ValueChanged<int>? reportProgress;

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            scannerBuilder: (_, onComplete, onProgress, _) {
              completeScan = onComplete;
              reportProgress = onProgress;
              return const SizedBox(key: ValueKey('fake_keystone_scanner'));
            },
            forceScannerActiveForTesting: true,
            signedPcztDecoder: (_) async => throw StateError('invalid pczt'),
            onSigned: (_, _, _, _) async {},
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();

    completeScan!(const ScanResult(urType: 'zcash-pczt', data: [1, 2, 3]));
    await pumpPastScanCompleteHold(tester);

    expect(
      find.text('This QR code could not be decoded as a Keystone signature.'),
      findsOneWidget,
    );

    reportProgress!(50);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      find.text('This QR code could not be decoded as a Keystone signature.'),
      findsNothing,
    );
    expect(find.text('Scanning... 50%'), findsOneWidget);
  });

  testWidgets('shows complete scan progress before reading the signature', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    ValueChanged<ScanResult>? completeScan;

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            scannerBuilder: (_, onComplete, _, _) {
              completeScan = onComplete;
              return const SizedBox(key: ValueKey('fake_keystone_scanner'));
            },
            forceScannerActiveForTesting: true,
            signedPcztDecoder: (_) async => Uint8List.fromList(const [9]),
            onSigned: (_, _, _, _) async {},
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();

    completeScan!(const ScanResult(urType: 'zcash-pczt', data: [1, 2, 3]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Scanning... 100%'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Scanning... 100%'), findsNothing);
    expect(find.text('Reading signature...'), findsOneWidget);
  });

  testWidgets(
    'keeps scanner caption clear of the viewfinder on short screens',
    (tester) async {
      const screenSize = Size(320, 568);
      tester.view.physicalSize = screenSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      Rect? scanWindow;

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, _) => Center(
              child: TextButton(
                key: const ValueKey('open_signing'),
                onPressed: () => context.push('/sign'),
                child: const Text('Open signing'),
              ),
            ),
          ),
          GoRoute(
            path: '/sign',
            builder: (_, _) => MobileKeystonePcztSigningFlow(
              title: 'Confirm transaction',
              description: 'Scan with Keystone.',
              keyPrefix: 'test_keystone_sign',
              preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
                urParts: const ['ur:zcash-pczt/test'],
                pcztWithProofs: Future.value(const [1, 2, 3]),
              ),
              scannerBuilder: (_, _, _, _) =>
                  const SizedBox(key: ValueKey('fake_keystone_scanner')),
              forceScannerActiveForTesting: true,
              startInScannerForTesting: true,
              onScanWindowForTesting: (value) => scanWindow = value,
              onSigned: (_, _, _, _) async {},
              friendlyError: (_) => 'Keystone signing failed.',
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(
            localizationsDelegates: appLocalizationsDelegates,
            routerConfig: router,
            builder: (_, child) =>
                AppTheme(data: AppThemeData.light, child: child!),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('open_signing')));
      await tester.pumpAndSettle();

      final viewfinder = find.byKey(
        const ValueKey('test_keystone_sign_scan_viewfinder'),
      );
      final caption = find.byKey(
        const ValueKey('test_keystone_sign_scan_caption'),
      );
      final flashlight = find.byKey(
        const ValueKey('test_keystone_sign_flashlight_action'),
      );
      final scrimHole = find.byKey(
        const ValueKey('test_keystone_sign_scan_scrim_hole'),
      );

      final viewfinderTopLeft = tester.getTopLeft(viewfinder);
      final viewfinderSize = tester.getSize(viewfinder);
      final viewfinderBottom = tester.getBottomLeft(viewfinder).dy;
      final captionTop = tester.getTopLeft(caption).dy;
      final captionBottom = tester.getBottomLeft(caption).dy;
      final actionTop = tester.getTopLeft(flashlight).dy;

      expect(captionTop, greaterThanOrEqualTo(viewfinderBottom + 12));
      expect(actionTop, greaterThanOrEqualTo(captionBottom + 16));
      expect(
        tester.getBottomLeft(flashlight).dy,
        lessThanOrEqualTo(screenSize.height),
      );
      expect(scanWindow, isNotNull);
      final actualScanWindow = scanWindow!;
      expect(actualScanWindow.left, closeTo(viewfinderTopLeft.dx, 0.01));
      expect(actualScanWindow.top, closeTo(viewfinderTopLeft.dy, 0.01));
      expect(actualScanWindow.width, closeTo(viewfinderSize.width, 0.01));
      expect(actualScanWindow.height, closeTo(viewfinderSize.height, 0.01));
      expect(tester.getTopLeft(scrimHole), viewfinderTopLeft);
      final scrimHoleSize = tester.getSize(scrimHole);
      expect(scrimHoleSize.width, closeTo(viewfinderSize.width, 0.01));
      expect(scrimHoleSize.height, closeTo(viewfinderSize.height, 0.01));
    },
  );

  testWidgets('ignores repeated scan completions after signing failure', (
    tester,
  ) async {
    ValueChanged<ScanResult>? completeScan;
    var signedCalls = 0;

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            signedPcztDecoder: (_) async => Uint8List.fromList(const [9]),
            scannerBuilder: (_, onComplete, _, _) {
              completeScan = onComplete;
              return const SizedBox(key: ValueKey('fake_keystone_scanner'));
            },
            forceScannerActiveForTesting: true,
            onSigned: (_, _, _, _) async {
              signedCalls++;
              throw StateError('broadcast rejected');
            },
            friendlyError: (_) => 'Transaction could not be broadcast.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();

    completeScan!(const ScanResult(urType: 'zcash-pczt', data: [1]));
    await pumpPastScanCompleteHold(tester);

    expect(signedCalls, 1);
    expect(find.text('Transaction could not be broadcast.'), findsOneWidget);

    completeScan!(const ScanResult(urType: 'zcash-pczt', data: [1]));
    await pumpPastScanCompleteHold(tester);

    expect(signedCalls, 1);
    expect(find.text('Transaction could not be broadcast.'), findsOneWidget);
  });

  testWidgets('resets scanner session after signed PCZT decode failure', (
    tester,
  ) async {
    ValueChanged<ScanResult>? completeScan;
    Object? initialResetToken;
    Object? retryResetToken;
    var decodeCalls = 0;
    var signedCalls = 0;

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            signedPcztDecoder: (_) async {
              decodeCalls++;
              if (decodeCalls == 1) {
                throw StateError('invalid signed pczt');
              }
              return Uint8List.fromList(const [9]);
            },
            scannerBuilder: (_, onComplete, _, resetToken) {
              completeScan = onComplete;
              initialResetToken ??= resetToken;
              retryResetToken = resetToken;
              return const SizedBox(key: ValueKey('fake_keystone_scanner'));
            },
            forceScannerActiveForTesting: true,
            onSigned: (_, _, _, _) async {
              signedCalls++;
            },
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();

    completeScan!(const ScanResult(urType: 'zcash-pczt', data: [1]));
    await pumpPastScanCompleteHold(tester);

    expect(decodeCalls, 1);
    expect(signedCalls, 0);
    expect(
      find.text('This QR code could not be decoded as a Keystone signature.'),
      findsOneWidget,
    );
    expect(retryResetToken, isNot(equals(initialResetToken)));

    completeScan!(const ScanResult(urType: 'zcash-pczt', data: [1]));
    await pumpPastScanCompleteHold(tester);

    expect(decodeCalls, 2);
    expect(signedCalls, 1);
  });

  testWidgets('cancel controls stay disabled while finalizing signed PCZT', (
    tester,
  ) async {
    final signingCompleter = Completer<void>();
    ValueChanged<ScanResult>? completeScan;

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Center(
            child: TextButton(
              key: const ValueKey('open_signing'),
              onPressed: () => context.push('/sign'),
              child: const Text('Open signing'),
            ),
          ),
        ),
        GoRoute(
          path: '/sign',
          builder: (_, _) => MobileKeystonePcztSigningFlow(
            title: 'Confirm transaction',
            description: 'Scan with Keystone.',
            keyPrefix: 'test_keystone_sign',
            finalizingSignatureLabel: 'Broadcasting ZEC deposit...',
            scanCaption:
                'Scan the QR code on your Keystone to finish the ZEC deposit',
            preparePczt: (_, _) async => MobileKeystonePcztSigningPayload(
              urParts: const ['ur:zcash-pczt/test'],
              pcztWithProofs: Future.value(const [1, 2, 3]),
            ),
            signedPcztDecoder: (_) async => Uint8List.fromList(const [9]),
            scannerBuilder: (_, onComplete, _, _) {
              completeScan = onComplete;
              return const SizedBox(key: ValueKey('fake_keystone_scanner'));
            },
            forceScannerActiveForTesting: true,
            onSigned: (_, _, _, _) => signingCompleter.future,
            friendlyError: (_) => 'Keystone signing failed.',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: appLocalizationsDelegates,
          routerConfig: router,
          builder: (_, child) =>
              AppTheme(data: AppThemeData.light, child: child!),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('open_signing')));
    await tester.pumpAndSettle();

    expect(find.text('Step 1/2'), findsOneWidget);
    expect(find.text('Scan with Keystone'), findsOneWidget);
    expect(find.text('Next step'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('test_keystone_sign_get_signature')),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('fake_keystone_scanner')), findsOneWidget);
    expect(find.text('Step 2/2'), findsOneWidget);
    expect(find.text('Confirm with Keystone'), findsOneWidget);
    expect(
      find.text('Scan the QR code on your Keystone to finish the ZEC deposit'),
      findsOneWidget,
    );
    expect(
      tester
          .getSize(
            find.byKey(const ValueKey('test_keystone_sign_progress_fill')),
          )
          .width,
      closeTo(196, 0.01),
    );

    completeScan!(const ScanResult(urType: 'zcash-pczt', data: [1]));
    await pumpPastScanCompleteHold(tester);

    expect(find.text('Broadcasting ZEC deposit...'), findsOneWidget);

    await tester.tap(
      find.bySemanticsLabel('Show transaction QR'),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('fake_keystone_scanner')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byKey(const ValueKey('fake_keystone_scanner')), findsOneWidget);

    signingCompleter.complete();
    await tester.pump();
  });
}
