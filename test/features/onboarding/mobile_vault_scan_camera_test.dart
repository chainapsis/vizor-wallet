@Tags(['mobile'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'vault_scan_camera_test.dart' as camera;

void main() => camera.runVaultScanCameraTests(desktopCases: false);
