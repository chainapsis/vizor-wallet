import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Optional widget-rendered evidence; this is not native/device acceptance.
Future<void> saveVaultUiCapture(
  WidgetTester tester,
  Finder boundaryFinder,
  String name, {
  double pixelRatio = 1,
  bool settle = true,
}) async {
  const directory = String.fromEnvironment('VAULT_UI_CAPTURE_DIR');
  if (directory.isEmpty) return;
  // Match the existing Figma capture harness: settle real asset codecs before
  // recording pixels, rather than accepting an empty image placeholder.
  final images = [
    for (final element
        in find
            .descendant(of: boundaryFinder, matching: find.byType(Image))
            .evaluate())
      (provider: (element.widget as Image).image, context: element),
  ];
  await tester.runAsync(() async {
    for (final image in images) {
      await precacheImage(image.provider, image.context);
    }
  });
  // Receive keeps an animated indicator alive on an adjacent page.
  if (settle) await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 350));
  final boundary = tester.renderObject<RenderRepaintBoundary>(boundaryFinder);
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$directory/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}
