import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/storage/png_save_location.dart';

final paymentLinkQrImageSaverProvider = Provider.autoDispose
    .family<PaymentLinkQrImageSaver, AppLocalizations>(
      (_, l10n) => FileSelectorPaymentLinkQrImageSaver(l10n),
    );

abstract interface class PaymentLinkQrImageSaver {
  /// Opens a native save dialog and writes [pngBytes] to the chosen path.
  ///
  /// Returns `false` when the dialog is dismissed without choosing a path.
  Future<bool> savePng(Uint8List pngBytes);
}

class FileSelectorPaymentLinkQrImageSaver implements PaymentLinkQrImageSaver {
  const FileSelectorPaymentLinkQrImageSaver(this.l10n);

  final AppLocalizations l10n;

  static const _suggestedName = 'vizor-gift-card.png';

  @override
  Future<bool> savePng(Uint8List pngBytes) async {
    final path = await pickPngSaveLocation(l10n, suggestedName: _suggestedName);
    if (path == null) return false;

    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(pngBytes, flush: true);
    return true;
  }
}
