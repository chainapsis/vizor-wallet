import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// The app shows these files unclipped, so each has to be round by itself. A
/// square logo needs its corners made transparent before it is added.
void main() {
  testWidgets('swap logos are round images with transparent corners', (
    tester,
  ) async {
    final files = [
      for (final kind in ['tokens', 'chains'])
        ...Directory('assets/swap/$kind').listSync().whereType<File>(),
    ];
    expect(files, isNotEmpty);
    await tester.runAsync(() async {
      for (final file in files) {
        final codec = await ui.instantiateImageCodec(file.readAsBytesSync());
        final image = (await codec.getNextFrame()).image;
        final size = image.width;
        expect(image.height, size, reason: file.path);
        final pixels = (await image.toByteData())!;
        final center = size / 2;
        var outside = 0;
        for (var y = 0; y < size; y++) {
          for (var x = 0; x < size; x++) {
            final dx = x + 0.5 - center;
            final dy = y + 0.5 - center;
            // A pixel this far out does not touch the circle.
            if (math.sqrt(dx * dx + dy * dy) <= center + 0.8) continue;
            if (pixels.getUint8((y * size + x) * 4 + 3) != 0) outside++;
          }
        }
        expect(outside, 0, reason: '${file.path} has art outside its circle');
        image.dispose();
        codec.dispose();
      }
    });
  });
}
