import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Store only the dismissal bit, without exposing wallet identifiers or
/// balances in the platform preference keys.
class Nu9PreparationDismissal {
  Nu9PreparationDismissal(this.network, String accountUuid)
    : _key = '$_prefix${sha256.convert(utf8.encode('$network:$accountUuid'))}';

  static const _prefix = 'vizor_nu9_preparation_dismissed_v1_';
  final String network;
  final String _key;

  Future<bool> isDismissed() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? false;

  Future<void> dismiss() async {
    await (await SharedPreferences.getInstance()).setBool(_key, true);
  }

  Future<void> clear() async {
    await (await SharedPreferences.getInstance()).remove(_key);
  }

  static Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where((key) => key.startsWith(_prefix))) {
      await prefs.remove(key);
    }
  }
}
