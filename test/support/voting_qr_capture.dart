import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'keystone_qr_capture.dart';

Future<void> checkVotingQrFrames(
  WidgetTester tester,
  GlobalKey boundaryKey,
  double ratio, {
  required Finder qr,
  double minimumPatternSize = 0,
}) => checkKeystoneQrFrames(
  tester,
  boundaryKey,
  ratio,
  qr: qr,
  minimumPatternSize: minimumPatternSize,
);
