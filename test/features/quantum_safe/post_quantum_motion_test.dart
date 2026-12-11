import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/post_quantum_vault_background.dart';
import 'package:zcash_wallet/src/features/quantum_safe/screens/vault_orb_presets.dart';

void main() {
  Future<void> loadShader(WidgetTester tester) async {
    await tester.runAsync(PostQuantumVaultBackground.loadProgram);
    await tester.pump();
  }

  test('shader adapter fills every declared uniform', () {
    final source = File('shaders/vault_orb.frag').readAsStringSync();
    final declarations = RegExp(
      r'^uniform\s+(float|vec2|vec3|vec4)\s+\w+;',
      multiLine: true,
    );
    const lengths = {'float': 1, 'vec2': 2, 'vec3': 3, 'vec4': 4};
    final count = declarations
        .allMatches(source)
        .fold<int>(0, (n, m) => n + lengths[m[1]]!);
    expect(count, 84);
    expect(declarations.allMatches(source).length, lessThanOrEqualTo(31));
    expect(orbStyleDark.staticUniforms().length + 3 + 3, count);
    expect(orbStyleLight.staticUniforms().length + 3 + 3, count);
  });
  test('resize preserves defaults and is continuous across square', () {
    double scale(double w, double h) =>
        VaultOrbGeometry.forSize(Size(w, h)).scale;
    expect(scale(1080, 720), 1);
    expect(scale(393, 852), 1.75);
    expect((scale(500, 501) - scale(501, 500)).abs(), lessThan(.001));
    expect(scale(500, 625), closeTo(1.375, .001));
  });
  test('temporary slow raster work reduces cadence and then recovers', () {
    final cadence = VaultOrbCadence();
    for (var i = 0; i < 60; i++) {
      cadence.record(const Duration(milliseconds: 30));
    }
    expect(cadence.halfRate, isTrue);
    for (var i = 0; i < 180; i++) {
      cadence.record(const Duration(milliseconds: 8));
    }
    expect(cadence.halfRate, isFalse);
    expect(VaultOrbCadence().halfRate, isFalse);
  });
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
      await loadShader(tester);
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
    await loadShader(tester);
    await tester.pump();
    final first = await pixels(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(await pixels(tester), equals(first));
    expect(tester.binding.transientCallbackCount, 0);
  });
  testWidgets('background and covered route preserve phase on resume', (
    tester,
  ) async {
    await tester.pumpWidget(scene());
    await loadShader(tester);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    final stopped = await pixels(tester);
    await tester.pump(const Duration(seconds: 20));
    expect(await pixels(tester), equals(stopped));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(await pixels(tester), equals(stopped));
    await tester.pump(const Duration(seconds: 1));
    expect(await pixels(tester), isNot(equals(stopped)));
    await tester.pumpWidget(scene(ticking: false));
    await tester.pump();
    final covered = await pixels(tester);
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpWidget(scene());
    await tester.pump();
    expect(await pixels(tester), equals(covered));
    await tester.pumpWidget(const SizedBox());
  });
}
