import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_background.dart';

void main() {
  Future<List<int>> pixels(WidgetTester tester) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('frame')),
    );
    return (await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List();
    }))!;
  }

  Widget scene({bool reduced = false, bool ticking = true}) => MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: TickerMode(
      enabled: ticking,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 500,
            height: 500,
            child: RepaintBoundary(
              key: const ValueKey('frame'),
              child: const PostQuantumVaultBackground(dark: true),
            ),
          ),
        ),
      ),
    ),
  );
  testWidgets(
    'rim animates independently and stops when its route is covered',
    (tester) async {
      await tester.pumpWidget(scene());
      await tester.pump();
      final first = await pixels(tester);
      await tester.pump(const Duration(seconds: 3));
      final moving = await pixels(tester);
      expect(moving, isNot(equals(first)));
      await tester.pumpWidget(scene(ticking: false));
      await tester.pump();
      final stopped = await pixels(tester);
      await tester.pump(const Duration(seconds: 3));
      expect(await pixels(tester), equals(stopped));
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('reduced motion has no animation clock', (tester) async {
    await tester.pumpWidget(scene(reduced: true));
    await tester.pump();
    final first = await pixels(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(await pixels(tester), equals(first));
    expect(tester.binding.transientCallbackCount, 0);
  });
}
