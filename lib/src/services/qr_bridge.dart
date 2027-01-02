import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

const _dir = String.fromEnvironment('VIZOR_E2E_QR_BRIDGE_DIR');

/// Whether files stand in for the QR codes and the camera between this debug
/// build and the Keystone simulator.
const qrBridgeEnabled = kDebugMode && _dir != '';

/// Shows [frames] to the Keystone simulator.
void showOnQrBridge(List<String> frames) =>
    File('$_dir/vizor_out.txt').writeAsStringSync('${frames.join('\n')}\n');

/// Calls [onFrames] with what the Keystone simulator shows from now on, each
/// time that changes. Cancel the timer to stop.
Timer watchQrBridge(void Function(List<String> frames) onFrames) {
  final file = File('$_dir/sim_out.txt');
  final opened = DateTime.now();
  var last = '';
  return Timer.periodic(const Duration(seconds: 1), (_) {
    if (!file.existsSync() || !file.lastModifiedSync().isAfter(opened)) return;
    final shown = file.readAsStringSync().trim();
    if (shown.isEmpty || shown == last) return;
    last = shown;
    onFrames(shown.split('\n'));
  });
}
