@Tags(['mobile'])
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:zcash_wallet/figma_compare/mobile_receive_capture.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/core/widgets/app_button.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_request_screen.dart';
import 'package:zcash_wallet/src/features/receive/screens/mobile/mobile_receive_screen.dart';
import 'package:zcash_wallet/src/features/receive/widgets/receive_address_widgets.dart';
import 'package:zcash_wallet/src/services/native_mobile_navigation_geometry.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';

import '../../figma_compare/figma_compare_font_loader.dart';

const _duoNative = MobileNavigationGeometry(
  edge: MobileNavigationEdge.right,
  viewSize: Size(951, 669),
  safeRect: Rect.fromLTWH(0, 0, 867, 635),
  occlusions: [],
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Widget _app({
  MobileNavigationGeometry? native,
  bool keystone = false,
  String? hybridAddress,
  double textScale = 1,
  bool dark = false,
}) => MaterialApp.router(
  localizationsDelegates: appLocalizationsDelegates,
  builder: (context, child) => AppTheme(
    data: dark ? AppThemeData.dark : AppThemeData.light,
    child: MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
  ),
  routerConfig: GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => MobileReceiveCapture(
          native: native,
          keystone: keystone,
          hybridAddress: hybridAddress,
        ),
      ),
      GoRoute(
        path: '/receive/request',
        builder: (_, state) => Text(
          'request route ${(state.extra! as ReceiveRequestTarget).address}',
        ),
      ),
    ],
  ),
);

Future<void> _view(WidgetTester tester, Size size) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(loadFigmaCompareFonts);
  testWidgets('large copy label leaves space for the options button', (
    tester,
  ) async {
    await _view(tester, const Size(568, 320));
    await tester.pumpWidget(_app(textScale: 2));
    await _settle(tester);
    final copy = find.byKey(const ValueKey('mobile_receive_copy'));
    final options = find.byKey(const ValueKey('receive_options'));
    await tester.ensureVisible(copy);
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(copy).right, lessThan(tester.getRect(options).left));
    expect(copy.hitTestable(), findsOneWidget);
    expect(options.hitTestable(), findsOneWidget);
  });
  for (final pool in ['shielded', 'transparent']) {
    testWidgets(
      'Duo $pool actions fit one line and retain their accessible pool',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          await _view(tester, const Size(951, 669));
          await tester.pumpWidget(_app(native: _duoNative));
          await _settle(tester);
          if (pool == 'transparent') {
            await tester.tap(find.text('Transparent'));
            await _settle(tester);
          }
          for (final action in ['Copy']) {
            final label = find.text('$action address');
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: label, matching: find.byType(RichText)),
            );
            final boxes = paragraph.getBoxesForSelection(
              TextSelection(
                baseOffset: 0,
                extentOffset: '$action address'.length,
              ),
            );
            expect(boxes.map((box) => box.top).toSet(), hasLength(1));
            expect(
              find.bySemanticsLabel('$action $pool address'),
              findsOneWidget,
            );
            expect(
              tester
                  .getSize(
                    find.byKey(
                      ValueKey('mobile_receive_${action.toLowerCase()}'),
                    ),
                  )
                  .height,
              44,
            );
          }
          await tester.tap(find.byKey(const ValueKey('receive_options')));
          await _settle(tester);
          expect(find.bySemanticsLabel('Share $pool address'), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      },
    );
  }
  final cases =
      <String, ({Size size, MobileNavigationGeometry? native, bool split})>{
        'duo': (size: const Size(951, 669), native: _duoNative, split: true),
        'below-split-boundary': (
          size: const Size(863, 500),
          native: null,
          split: false,
        ),
        'at-split-boundary': (
          size: const Size(864, 500),
          native: null,
          split: true,
        ),
        'short-wide': (size: const Size(951, 320), native: null, split: true),
        'narrow-wide': (size: const Size(568, 320), native: null, split: false),
        'hinge': (
          size: const Size(900, 700),
          native: const MobileNavigationGeometry(
            edge: MobileNavigationEdge.none,
            viewSize: Size(900, 700),
            safeRect: Rect.fromLTWH(0, 0, 900, 700),
            occlusions: [],
            divisions: [Rect.fromLTWH(350, 0, 24, 700)],
          ),
          split: false,
        ),
        'horizontal-hinge': (
          size: const Size(951, 669),
          native: const MobileNavigationGeometry(
            edge: MobileNavigationEdge.none,
            viewSize: Size(951, 669),
            safeRect: Rect.fromLTWH(0, 0, 951, 669),
            occlusions: [],
            divisions: [Rect.fromLTWH(0, 320, 951, 20)],
          ),
          split: true,
        ),
      };
  for (final entry in cases.entries) {
    for (final scale in [1.0, 1.5, 2.0]) {
      for (final keystone in [false, true]) {
        testWidgets(
          '${entry.key} scale $scale keystone $keystone exposes every receive action',
          (tester) async {
            await _view(tester, entry.value.size);
            await tester.pumpWidget(
              _app(
                native: entry.value.native,
                textScale: scale,
                keystone: keystone,
              ),
            );
            await _settle(tester);
            expect(
              find.byKey(
                ValueKey(
                  entry.value.split
                      ? 'mobile_receive_split'
                      : 'mobile_receive_stacked',
                ),
              ),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            // A split pane clips its sliding cards; other layouts let them
            // leave at the screen edge.
            expect(
              tester.widget<PageView>(find.byType(PageView)).clipBehavior,
              entry.value.split ? Clip.hardEdge : Clip.none,
            );
            final surface = tester.widget<ReceiveQrSurface>(
              find.byType(ReceiveQrSurface),
            );
            // The joined card owns the quiet zone outside the QR surface.
            expect(surface.size, 248);
            expect(surface.scanOptimized, keystone);
            final card = tester.getRect(
              find.byKey(const ValueKey('receive_plain_qr_card')),
            );
            final qr = tester.getRect(find.byType(ReceiveQrSurface));
            expect(qr.left - card.left, 16);
            expect(qr.top - card.top, 24);
            final copy = find.byKey(const ValueKey('mobile_receive_copy'));
            final options = find.byKey(const ValueKey('receive_options'));
            if (entry.value.split) {
              expect(tester.getRect(copy).left, greaterThan(card.right));
            }
            for (final action in [copy, options]) {
              await tester.ensureVisible(action);
              await _settle(tester);
              final scroll = tester.getRect(
                find.byKey(const ValueKey('mobile_receive_wide_scroll')),
              );
              final bounds = tester.getRect(action);
              expect(bounds.top, greaterThanOrEqualTo(scroll.top - 1));
              expect(bounds.bottom, lessThanOrEqualTo(scroll.bottom + 1));
              expect(tester.widget<AppButton>(action).onPressed, isNotNull);
              expect(action.hitTestable(), findsOneWidget);
            }
            await tester.tap(options);
            await _settle(tester);
            for (final name in ['share', 'request', 'about']) {
              final action = find.byKey(ValueKey('receive_${name}_button'));
              await tester.ensureVisible(action);
              await _settle(tester);
              expect(action.hitTestable(), findsOneWidget);
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets(
    'resize preserves selected pool, renewed address and QR pager state',
    (tester) async {
      await _view(tester, const Size(951, 669));
      await tester.pumpWidget(_app());
      await _settle(tester);
      final screenState = tester.state(find.byType(MobileReceiveScreen));
      await tester.tap(find.bySemanticsLabel('Generate new shielded address'));
      await _settle(tester);
      final renewed = tester
          .widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface))
          .address;
      expect(renewed.endsWith('new'), isTrue);
      await tester.tap(find.text('Transparent'));
      await _settle(tester);
      final pagerState = tester.state(find.byType(PageView));
      for (final size in [
        const Size(568, 320),
        const Size(393, 852),
        const Size(951, 669),
      ]) {
        tester.view.physicalSize = size;
        await _settle(tester);
        expect(
          tester.state(find.byType(MobileReceiveScreen)),
          same(screenState),
        );
        expect(tester.state(find.byType(PageView)), same(pagerState));
        expect(
          find.bySemanticsLabel('Copy transparent address'),
          findsOneWidget,
        );
        expect(
          tester.widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface)).type,
          ReceiveAddressType.transparent,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Shielded'));
      await _settle(tester);
      expect(
        tester.widget<ReceiveQrSurface>(find.byType(ReceiveQrSurface)).address,
        renewed,
      );
    },
  );

  testWidgets('a split pane fades the outgoing code as it slides', (
    tester,
  ) async {
    await _view(tester, const Size(951, 669));
    await tester.pumpWidget(_app(native: _duoNative));
    await _settle(tester);

    await tester.tap(find.text('Transparent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 210));

    double opacity(String pool) => tester
        .widget<Opacity>(
          find
              .ancestor(
                of: find.byKey(
                  ValueKey('mobile_receive_qr_$pool'),
                  skipOffstage: false,
                ),
                matching: find.byType(Opacity, skipOffstage: false),
              )
              .first,
        )
        .opacity;
    expect(opacity('shielded'), inExclusiveRange(0, 1));
    expect(opacity('transparent'), inExclusiveRange(0, 1));

    await _settle(tester);
    expect(opacity('transparent'), 1);
  });

  testWidgets('narrow wide copy and request work after scrolling', (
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
    await _view(tester, const Size(568, 320));
    await tester.pumpWidget(_app(hybridAddress: 'hybrid-capture-receive'));
    await _settle(tester);
    final copy = find.byKey(const ValueKey('mobile_receive_copy'));
    await tester.ensureVisible(copy);
    await _settle(tester);
    await tester.tap(copy);
    await _settle(tester);
    expect(copied.single, startsWith('u1'));
    await tester.tap(find.byKey(const ValueKey('receive_options')));
    await _settle(tester);
    final pqCopy = find.byKey(const ValueKey('receive_copyPq_button'));
    await tester.ensureVisible(pqCopy);
    await _settle(tester);
    await tester.tap(pqCopy);
    await _settle(tester);
    await _settle(tester);
    expect(copied, [startsWith('u1'), 'hybrid-capture-receive']);
    await tester.tap(find.byKey(const ValueKey('receive_options')));
    await _settle(tester);
    final request = find.byKey(const ValueKey('receive_request_button'));
    await tester.ensureVisible(request);
    await _settle(tester);
    await tester.tap(request);
    await _settle(tester); // Dismiss the sheet before the push.
    await _settle(tester);
    expect(find.textContaining('request route u1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
