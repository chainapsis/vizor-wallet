import 'dart:typed_data';

import 'package:pretty_qr_code/pretty_qr_code.dart';

// vault-protocol bounds each frame at 1536 data bytes + 32 header bytes.
const maxVaultFrameBytes = 1536 + 32;

/// Accept only the signing-request family emitted by the native transport.
/// The scanner and the renderer use one QR Byte segment without transcoding.
QrImage encodeVaultRequest(Uint8List frame) {
  if (frame.length < 4 ||
      frame.length > maxVaultFrameBytes ||
      frame[0] != 8 ||
      frame[1] != 1 ||
      frame[2] != 16 ||
      frame[3] != 4) {
    throw const FormatException('Invalid Vault request frame');
  }
  return QrImage(
    QrCode.fromUint8List(data: frame, errorCorrectLevel: QrErrorCorrectLevel.M),
  );
}
