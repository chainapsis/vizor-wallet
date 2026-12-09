import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

import 'security_diagnostics_report.dart';

/// Reads installer and signing facts from Android. Other platforms have no
/// equivalent and report null.
class InstallIntegrityClient {
  const InstallIntegrityClient();

  static const channel = MethodChannel('com.zcash.wallet/install_integrity');

  Future<InstallIntegrity?> read() async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final value = await channel.invokeMethod<Object?>('read');
      if (value is! Map) return null;
      return InstallIntegrity.fromChannel(value);
    } on PlatformException catch (e) {
      return InstallIntegrity(error: e.code);
    } on MissingPluginException {
      return null;
    }
  }
}
