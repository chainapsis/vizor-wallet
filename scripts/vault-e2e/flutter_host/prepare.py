"""Build a test-only library from the pinned Vault checkout's QR painter.

Usage: prepare.py <vault-peer-checkout>
"""
import sys
from shutil import copyfile
from pathlib import Path

root = Path(__file__).resolve().parent
qr = Path(sys.argv[1]) / "app/lib/core/qr"
# A part of the frame player; its library imports are supplied below.
painter = (qr / "widgets/qr_matrix_painter.dart").read_text()
painter = painter[painter.index("class QrMatrixPainter extends"):]
frame = (qr / "qr_frame.dart").read_text()
limits = (qr / "response_limits.dart").read_text()
assert "static const maximumSide = 117;" in limits
out = """import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';

// Only used when rejecting malformed frame input.
class NativeFailure implements Exception {
  const NativeFailure(this.code);
  final String code;
}
"""
(root / "test/vault_painter.dart").write_text(out + limits + "\n" + frame[frame.index("class QrFrame {"):] + "\n" + painter)

# Copy the production encoder, grid and painter unchanged. The host package
# intentionally has no dependency on the app's native plugins.

wallet = root.parents[2] / "lib/src"
for file in (
    "features/keystone/widgets/keystone_qr_painter.dart",
    "features/keystone/services/keystone_qr_grid.dart",
    "features/keystone/services/keystone_qr_sizing.dart",
    "features/airgapped_signing/services/airgapped_qr_encoder.dart",
    "core/formatting/vault_qr_frame.dart",
):
    dest = root / "test/wallet" / file
    dest.parent.mkdir(exist_ok=True, parents=True)
    copyfile(wallet / file, dest)
