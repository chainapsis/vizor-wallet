import 'package:build_tool/src/build_pod.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  test('keeps Pod stamp names short for deeply nested Xcode outputs', () {
    final output = path.joinAll([
      ...List.filled(16, 'long-checkout-name'),
      'Debug-iphonesimulator',
      'libwallet.a',
    ]);
    expect(BuildPod.stampFileName(output),
        matches(RegExp(r'^pod_stamp_[0-9a-f]{64}$')));
  });

  test('distinguishes outputs that flatten to the same filename', () {
    final nested = path.join('build', 'a', 'b', 'libwallet.a');
    final flat = path.join('build', 'a_b', 'libwallet.a');
    expect(BuildPod.stampFileName(nested), isNot(BuildPod.stampFileName(flat)));
  });

  test('reuses a stamp for equivalent relative and absolute paths', () {
    final output = path.join('build', 'libwallet.a');
    final absolute = path.absolute('build', 'tmp', '..', 'libwallet.a');
    expect(BuildPod.stampFileName(output), BuildPod.stampFileName(absolute));
  });
}
