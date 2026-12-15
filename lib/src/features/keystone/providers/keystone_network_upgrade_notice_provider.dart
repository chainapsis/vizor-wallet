import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/post_quantum_activation_provider.dart';
import '../../../providers/sync_provider.dart';

/// Whether a Keystone request now carries the NU8 branch. Firmware 4.0.2 and
/// older refuse it ("Invalid QR Code" or "invalid zcash data") and send nothing
/// back, so the signing screens explain that the firmware needs an update. A
/// new transaction targets the block after the wallet's tip.
final keystoneNetworkUpgradeNoticeProvider = Provider<bool>((ref) {
  final tip = ref.watch(
    syncProvider.select(
      (s) =>
          math.max(s.value?.chainTipHeight ?? 0, s.value?.scannedHeight ?? 0),
    ),
  );
  if (tip <= 0) return false;
  return ref.watch(postQuantumActiveAtHeightProvider)(tip + 1);
});
