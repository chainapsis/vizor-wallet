import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Check the resolved cursor at the hit target, including nested mouse regions.
Future<void> expectHoverCursor(
  WidgetTester tester,
  Finder target, {
  MouseCursor expected = SystemMouseCursors.click,
}) async {
  const device = 42;
  final mouse = TestGesture(
    dispatcher: tester.sendEventToBinding,
    device: device,
    kind: PointerDeviceKind.mouse,
  );
  await mouse.addPointer(location: Offset.zero);
  try {
    await mouse.moveTo(tester.getCenter(target.hitTestable()));
    await tester.pump();
    expect(
      tester.binding.mouseTracker.debugDeviceActiveCursor(device),
      expected,
      reason: 'Hovering over $target',
    );
  } finally {
    await mouse.removePointer();
    await tester.pump();
  }
}
