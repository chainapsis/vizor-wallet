import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Store only the local deadline, without exposing wallet identifiers or
/// balances in the platform preference keys.
class Nu9PreparationDismissal {
  Nu9PreparationDismissal(
    this.network,
    String accountUuid, {
    DateTime Function() now = DateTime.now,
  }) : _now = now,
       _key = '$_prefix${sha256.convert(utf8.encode('$network:$accountUuid'))}';

  static const _prefix = 'vizor_nu9_preparation_dismissed_v1_';
  final String network;
  final String _key;

  final DateTime Function() _now;
  static const _delay = Duration(days: 3);

  Future<Duration> remaining() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.get(_key);
    // Older builds kept a permanent flag with no timestamp.
    if (saved == true) {
      await dismiss();
      return _delay;
    }
    if (saved is! int) return Duration.zero;
    final millis = saved - _now().millisecondsSinceEpoch;
    return Duration(milliseconds: millis.clamp(0, _delay.inMilliseconds));
  }

  Future<bool> isDismissed() async => await remaining() > Duration.zero;

  Future<bool> dismiss() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.setInt(_key, _now().add(_delay).millisecondsSinceEpoch);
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
