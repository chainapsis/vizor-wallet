import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final postQuantumIntroProvider = AsyncNotifierProvider<PostQuantumIntro, bool>(
  PostQuantumIntro.new,
);

class PostQuantumIntro extends AsyncNotifier<bool> {
  static const _key = 'zcash_post_quantum_intro_seen';
  @override
  Future<bool> build() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? false;
  Future<void> complete() async {
    await (await SharedPreferences.getInstance()).setBool(_key, true);
    if (ref.mounted) state = const AsyncData(true);
  }
}
