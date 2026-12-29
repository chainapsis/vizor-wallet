import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Camera startup and torch support can change independently of the QR flow.
class ScannerTorch extends StatelessWidget {
  const ScannerTorch({required this.state, required this.child, super.key});

  final ValueListenable<MobileScannerState>? state;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final source = state;
    // Standalone previews supply an action without a native camera.
    if (source == null) return child;
    return ValueListenableBuilder<MobileScannerState>(
      valueListenable: source,
      child: child,
      builder: (_, camera, control) => Visibility(
        visible:
            camera.isRunning && camera.torchState != TorchState.unavailable,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: control!,
      ),
    );
  }
}
