import 'dart:io';

import 'package:build_tool/src/artifacts_provider.dart';
import 'package:build_tool/src/build_gradle.dart';
import 'package:build_tool/src/target.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  final arm = Target.forFlutterName('android-arm64')!;
  final x64 = Target.forFlutterName('android-x64')!;
  const library = 'libwallet.so';
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('cargokit-jni-');
    addTearDown(() => root.deleteSync(recursive: true));
  });

  File output(String abi, {String name = library, String mode = 'debug'}) =>
      File(path.join(root.path, 'jniLibs', mode, abi, name));

  File source(Target target) =>
      File(path.join(root.path, 'cargo', target.rust, library));

  void seed(File file, String content) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  void sync(List<Target> targets, {String mode = 'debug'}) {
    BuildGradle.syncJniLibs(
      artifacts: {
        for (final target in targets)
          target: [Artifact(path: source(target).path, finalFileName: library)],
      },
      jniLibsDir: path.join(root.path, 'jniLibs', mode),
      targetTempDir: path.join(root.path, 'cargo'),
    );
  }

  for (final (first, second) in [
    ('release', 'profile'),
    ('profile', 'release'),
  ]) {
    test('refreshes a same-size library in $second after rebuilding $first',
        () {
      final src = source(arm);
      final firstCopy = output('arm64-v8a', mode: first);
      final secondCopy = output('arm64-v8a', mode: second);
      seed(src, 'old');
      src.setLastModifiedSync(DateTime.utc(2024));
      sync([arm], mode: first);
      sync([arm], mode: second);

      seed(src, 'new');
      src.setLastModifiedSync(DateTime.utc(2025));
      sync([arm], mode: first);
      expect(firstCopy.readAsStringSync(), 'new');
      expect(secondCopy.readAsStringSync(), 'old');

      firstCopy.setLastModifiedSync(DateTime.utc(2020));
      final before = firstCopy.lastModifiedSync();
      sync([arm], mode: second);
      expect(secondCopy.readAsStringSync(), 'new');
      sync([arm], mode: first);
      expect(firstCopy.lastModifiedSync(), before);
    });
  }

  test('switching ABIs removes only this library from the current variant', () {
    seed(source(x64), 'old x64');
    seed(source(arm), 'arm64');
    sync([x64]);
    seed(output('x86'), 'old unstamped build');
    seed(output('x86_64', name: 'libother.so'), 'other library');
    seed(output('x86_64', mode: 'release'), 'release');

    sync([arm]);
    expect(output('arm64-v8a').readAsStringSync(), 'arm64');
    expect(output('x86_64').existsSync(), isFalse);
    expect(output('x86').existsSync(), isFalse);
    expect(output('x86_64', name: 'libother.so').readAsStringSync(),
        'other library');
    expect(output('x86_64', mode: 'release').readAsStringSync(), 'release');
    expect(source(x64).readAsStringSync(), 'old x64');

    seed(source(x64), 'new x64');
    sync([x64]);
    expect(output('x86_64').readAsStringSync(), 'new x64');
    expect(output('arm64-v8a').existsSync(), isFalse);
  });

  test('multi-ABI builds restore missing outputs and keep unchanged ones', () {
    seed(source(x64), 'x64');
    seed(source(arm), 'arm64');
    sync([arm, x64]);
    final retained = output('arm64-v8a');
    retained.setLastModifiedSync(DateTime.utc(2020));
    final before = retained.lastModifiedSync();

    sync([arm]);
    expect(output('x86_64').existsSync(), isFalse);
    sync([arm, x64]);
    expect(output('x86_64').readAsStringSync(), 'x64');
    expect(retained.lastModifiedSync(), before);
  });
}
