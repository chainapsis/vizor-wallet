/// This is copied from Cargokit (which is the official way to use it currently)
/// Details: https://fzyzcjy.github.io/flutter_rust_bridge/manual/integrate/builtin

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;

import 'artifacts_provider.dart';
import 'builder.dart';
import 'environment.dart';
import 'options.dart';
import 'target.dart';

final log = Logger('build_gradle');

class BuildGradle {
  BuildGradle({required this.userOptions});

  final CargokitUserOptions userOptions;

  Future<void> build() async {
    final targets = Environment.targetPlatforms.map((arch) {
      final target = Target.forFlutterName(arch);
      if (target == null) {
        throw Exception(
            "Unknown darwin target or platform: $arch, ${Environment.darwinPlatformName}");
      }
      return target;
    }).toList();

    final environment = BuildEnvironment.fromEnvironment(isAndroid: true);
    final provider =
        ArtifactProvider(environment: environment, userOptions: userOptions);
    final artifacts = await provider.getArtifacts(targets);

    syncJniLibs(
      artifacts: artifacts,
      jniLibsDir: Environment.outputDir,
      targetTempDir: environment.targetTempDir,
    );
  }

  static void syncJniLibs({
    required Map<Target, List<Artifact>> artifacts,
    required String jniLibsDir,
    required String targetTempDir,
  }) {
    final activeAbis = <String>{};
    final libraryNames = <String>{};
    for (final entry in artifacts.entries) {
      final abi = entry.key.android!;
      activeAbis.add(abi);
      final outputDir = path.join(jniLibsDir, abi);
      Directory(outputDir).createSync(recursive: true);

      for (final lib in entry.value) {
        if (lib.type == AritifactType.dylib) {
          libraryNames.add(lib.finalFileName);
          final srcFile = File(lib.path);
          final dstPath = path.join(outputDir, lib.finalFileName);
          final dstFile = File(dstPath);
          // Profile and release share Cargo's output but have separate JNI copies.
          final destination = path.normalize(dstFile.absolute.path);
          final stampKey = sha256.convert(utf8.encode(destination));
          final stampFile =
              File(path.join(targetTempDir, 'gradle_stamp_$stampKey'));
          final srcStat = srcFile.statSync();
          final expectedStamp =
              '${lib.path}|${srcStat.size}|${srcStat.modified.microsecondsSinceEpoch}';
          if (dstFile.existsSync() &&
              stampFile.existsSync() &&
              dstFile.statSync().size == srcStat.size &&
              stampFile.readAsStringSync() == expectedStamp) {
            continue;
          }
          srcFile.copySync(dstPath);
          stampFile.parent.createSync(recursive: true);
          stampFile.writeAsStringSync(expectedStamp);
        }
      }
    }

    // Gradle packages every ABI in this variant's jniLibs, including files
    // from earlier builds. Keep other libraries and Cargo's compiled outputs.
    for (final target in Target.androidTargets()) {
      final abi = target.android!;
      if (activeAbis.contains(abi)) continue;
      final dir = path.join(jniLibsDir, abi);
      if (FileSystemEntity.isLinkSync(dir)) continue;
      for (final name in libraryNames) {
        final stale = File(path.join(dir, name));
        if (stale.existsSync()) stale.deleteSync();
      }
    }
  }
}
