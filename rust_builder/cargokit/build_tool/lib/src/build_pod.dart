/// This is copied from Cargokit (which is the official way to use it currently)
/// Details: https://fzyzcjy.github.io/flutter_rust_bridge/manual/integrate/builtin

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'artifacts_provider.dart';
import 'builder.dart';
import 'environment.dart';
import 'options.dart';
import 'target.dart';
import 'util.dart';

class BuildPod {
  BuildPod({required this.userOptions});

  final CargokitUserOptions userOptions;

  static String stampFileName(String targetFile) {
    // A valid nested Xcode output path can exceed a single filename's limit.
    final destination = path.normalize(File(targetFile).absolute.path);
    return 'pod_stamp_${sha256.convert(utf8.encode(destination))}';
  }

  Future<void> build() async {
    final targets = Environment.darwinArchs.map((arch) {
      final target = Target.forDarwin(
          platformName: Environment.darwinPlatformName, darwinAarch: arch);
      if (target == null) {
        throw Exception(
            "Unknown darwin target or platform: $arch, ${Environment.darwinPlatformName}");
      }
      return target;
    }).toList();

    final environment = BuildEnvironment.fromEnvironment(isAndroid: false);
    final provider =
        ArtifactProvider(environment: environment, userOptions: userOptions);
    final artifacts = await provider.getArtifacts(targets);

    String computeStamp(Iterable<String> sourceFiles) {
      final buf = StringBuffer();
      for (final src in sourceFiles) {
        final stat = File(src).statSync();
        buf.writeln('$src|${stat.size}|${stat.modified.microsecondsSinceEpoch}');
      }
      return buf.toString();
    }

    File stampFileFor(String targetFile) =>
        File(path.join(environment.targetTempDir, stampFileName(targetFile)));

    bool isUpToDate(String targetFile, String expectedStamp) {
      final target = File(targetFile);
      final stampFile = stampFileFor(targetFile);
      if (!target.existsSync() || !stampFile.existsSync()) {
        return false;
      }
      final saved = stampFile.readAsStringSync();
      final targetStat = target.statSync();
      final expectedFull = '$expectedStamp\nout|${targetStat.size}\n';
      return saved == expectedFull;
    }

    void writeStamp(String targetFile, String sourceStamp) {
      final targetStat = File(targetFile).statSync();
      final stampFile = stampFileFor(targetFile);
      stampFile.parent.createSync(recursive: true);
      stampFile.writeAsStringSync('$sourceStamp\nout|${targetStat.size}\n');
    }

    /// Returns true if [targetFile] was updated, false if already up to date.
    bool performLipo(String targetFile, List<String> sourceFiles) {
      final sourceStamp = computeStamp(sourceFiles);
      if (isUpToDate(targetFile, sourceStamp)) {
        return false;
      }
      if (sourceFiles.length == 1) {
        // Single-arch debug builds do not need lipo to rewrite hundreds of MiB;
        // try an APFS copy-on-write clone first, falling back to lipo.
        final target = File(targetFile);
        if (target.existsSync()) {
          target.deleteSync();
        }
        final cp = Process.runSync('cp', ['-c', sourceFiles.single, targetFile]);
        if (cp.exitCode == 0) {
          writeStamp(targetFile, sourceStamp);
          return true;
        }
      }
      runCommand("lipo", [
        '-create',
        ...sourceFiles,
        '-output',
        targetFile,
      ]);
      writeStamp(targetFile, sourceStamp);
      return true;
    }

    final outputDir = Environment.outputDir;

    Directory(outputDir).createSync(recursive: true);

    final staticLibs = artifacts.values
        .expand((element) => element)
        .where((element) => element.type == AritifactType.staticlib)
        .toList();
    final dynamicLibs = artifacts.values
        .expand((element) => element)
        .where((element) => element.type == AritifactType.dylib)
        .toList();

    final libName = environment.crateInfo.packageName;

    // If there is static lib, use it and link it with pod
    if (staticLibs.isNotEmpty) {
      final finalTargetFile = path.join(outputDir, "lib$libName.a");
      performLipo(finalTargetFile, staticLibs.map((e) => e.path).toList());
    } else {
      // Otherwise try to replace bundle dylib with our dylib
      final bundlePaths = [
        '$libName.framework/Versions/A/$libName',
        '$libName.framework/$libName',
      ];

      for (final bundlePath in bundlePaths) {
        final targetFile = path.join(outputDir, bundlePath);
        if (File(targetFile).existsSync()) {
          final updated = performLipo(
            targetFile,
            dynamicLibs.map((e) => e.path).toList(),
          );
          if (updated) {
            // Replace absolute id with @rpath one so that it works properly
            // when moved to Frameworks.
            runCommand("install_name_tool", [
              '-id',
              '@rpath/$bundlePath',
              targetFile,
            ]);
            // Update stamp after install_name_tool modifies targetFile size.
            writeStamp(
              targetFile,
              computeStamp(dynamicLibs.map((e) => e.path)),
            );
          }
          return;
        }
      }
      throw Exception('Unable to find bundle for dynamic library');
    }
  }
}
