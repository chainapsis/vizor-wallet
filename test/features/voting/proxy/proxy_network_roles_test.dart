import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('proxy delegation opens no socket or HTTP client of its own', () {
    // Every proxy host is a row of rust/src/wallet/voting/README.md's route
    // table: the feature reads through the voting clients, which ride the
    // route-aware NetworkHttpClient.
    final raw = RegExp(
      r"import 'dart:io'|\bHttpClient\(|NetworkHttpClient\(|Socket\.|"
      r'DartIoVotingHttpClient\(',
    );
    final files = Directory('lib/src/features/voting/proxy')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'));
    for (final file in files) {
      expect(raw.hasMatch(file.readAsStringSync()), isFalse, reason: file.path);
    }
  });
}
