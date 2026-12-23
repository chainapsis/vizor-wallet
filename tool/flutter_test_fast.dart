import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

const _bundleDirPrefix = '.fast_bundles_';

/// Files that cannot safely share an isolate with other suites because they
/// mutate process-wide state without resetting it or rely on isolated startup.
/// Populated only when empirically verified.
const Set<String> explicitIsolatedTestFiles = <String>{
  // Leaves an unawaited `download()` async continuation firing after the test
  // ends; standalone exits immediately while a shared isolate observes the
  // post-disposal Ref error.
  'test/providers/windows_update_provider_test.dart',
};

class FastTestFile {
  FastTestFile({
    required this.relPath,
    required this.tags,
    required this.bytes,
    required this.estimatedTests,
    required this.loadsRealFonts,
    required this.mocksSharedPreferences,
    required this.leaksSurfaceSize,
    required this.mustIsolate,
    required this.heavyStandalone,
    required this.isLoopGenerated,
  });

  final String relPath;
  final Set<String> tags;
  final int bytes;
  final int estimatedTests;
  final bool loadsRealFonts;
  final bool mocksSharedPreferences;
  final bool leaksSurfaceSize;
  final bool mustIsolate;
  final bool heavyStandalone;
  final bool isLoopGenerated;

  int get weight =>
      (isLoopGenerated ? 500 : 0) +
      math.max<int>(1, estimatedTests) +
      (bytes ~/ 4096);
}

class FastTestOptions {
  FastTestOptions({
    required this.lane,
    required this.shards,
    required this.concurrency,
    required this.excludeFigmaCapture,
    required this.noPub,
    required this.dryRun,
    required this.keepBundles,
    required this.paths,
    required this.extraFlutterArgs,
  });

  final String lane;
  final int shards;
  final int concurrency;
  final bool excludeFigmaCapture;
  final bool noPub;
  final bool dryRun;
  final bool keepBundles;
  final List<String> paths;
  final List<String> extraFlutterArgs;
}

void _printUsage() {
  stdout.writeln('''
Fast sharded Flutter test runner.

Bundles small and medium `test/**/*_test.dart` files into N temporary shard
entrypoints under `test/.fast_bundles_<pid>/` so `frontend_server` compiles and
spawns ~N `flutter_tester` processes instead of hundreds, while preserving
`test/flutter_test_config.dart`, exact test parity, and per-file isolation for
golden/FRB/secure-store/heavy/metadata-annotated suites.

Usage:
  scripts/flutter-test-fast.sh [options] [test_paths...] [-- <flutter test args>]
  fvm dart run tool/flutter_test_fast.dart [options] [test_paths...] [-- <flutter test args>]

Options:
  --lane <desktop|mobile>   Test token lane (default: desktop)
  --shards <N>              Number of generated bundle shards (default: max(concurrency, 12))
  -j, --concurrency <N>     Concurrency passed to `flutter test` (default: 50% of CPU count, max 8)
  --exclude-figma-capture   In mobile lane, exclude @Tags(['figma-capture']) tests
  --pub / --no-pub          Control `flutter test --no-pub` (default: --no-pub when pub get already ran)
  --dry-run                 Print the shard plan without running tests
  --keep-bundles            Keep generated bundle directory after exit (debug only)
  -h, --help                Show this help
''');
}

FastTestOptions _parseArgs(List<String> args) {
  final cpus = math.max(1, Platform.numberOfProcessors);
  // On hybrid CPUs (e.g. Apple Silicon 6P+12E), running too many `flutter_tester`
  // processes oversubscribes P-cores, slows Skia software rasterization, and can
  // starve short real-time timers (~100ms). Cap default concurrency to 50% of
  // logical CPUs (min 2, max 8) unless overridden with `-j`.
  final defaultConcurrency = math.max(2, math.min(8, cpus ~/ 2));
  var lane = 'desktop';
  int? shards;
  var concurrency = defaultConcurrency;
  var excludeFigmaCapture = false;
  bool? noPub;
  var dryRun = false;
  var keepBundles = false;
  final paths = <String>[];
  final extraFlutterArgs = <String>[];

  var afterSeparator = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (afterSeparator) {
      extraFlutterArgs.add(arg);
      continue;
    }
    if (arg == '--') {
      afterSeparator = true;
      continue;
    }
    if (arg == '-h' || arg == '--help') {
      _printUsage();
      exit(0);
    }
    if (arg == '--lane' && i + 1 < args.length) {
      lane = args[++i];
      continue;
    }
    if (arg.startsWith('--lane=')) {
      lane = arg.substring('--lane='.length);
      continue;
    }
    if (arg == '--shards' && i + 1 < args.length) {
      shards = int.parse(args[++i]);
      continue;
    }
    if (arg.startsWith('--shards=')) {
      shards = int.parse(arg.substring('--shards='.length));
      continue;
    }
    if ((arg == '-j' || arg == '--concurrency') && i + 1 < args.length) {
      concurrency = int.parse(args[++i]);
      continue;
    }
    if (arg.startsWith('--concurrency=')) {
      concurrency = int.parse(arg.substring('--concurrency='.length));
      continue;
    }
    if (arg.startsWith('-j') && arg.length > 2) {
      concurrency = int.parse(arg.substring(2));
      continue;
    }
    if (arg == '--exclude-figma-capture') {
      excludeFigmaCapture = true;
      continue;
    }
    if (arg == '--no-pub') {
      noPub = true;
      continue;
    }
    if (arg == '--pub') {
      noPub = false;
      continue;
    }
    if (arg == '--dry-run') {
      dryRun = true;
      continue;
    }
    if (arg == '--keep-bundles') {
      keepBundles = true;
      continue;
    }
    if (arg.startsWith('-')) {
      extraFlutterArgs.add(arg);
      if ((arg == '--reporter' ||
              arg == '-r' ||
              arg == '--name' ||
              arg == '-n' ||
              arg == '--plain-name' ||
              arg == '-N' ||
              arg == '--tags' ||
              arg == '-t' ||
              arg == '--exclude-tags' ||
              arg == '-x' ||
              arg == '--dart-define' ||
              arg == '--file-reporter') &&
          i + 1 < args.length) {
        extraFlutterArgs.add(args[++i]);
      }
      continue;
    }
    paths.add(arg);
  }

  if (lane != 'desktop' && lane != 'mobile') {
    stderr.writeln('Invalid --lane "$lane". Expected "desktop" or "mobile".');
    exit(2);
  }
  final resolvedShards = math.max(
    1,
    shards ?? math.max(defaultConcurrency, 12),
  );
  final resolvedConcurrency = math.max(1, concurrency);
  final hasPackageConfig = File('.dart_tool/package_config.json').existsSync();

  return FastTestOptions(
    lane: lane,
    shards: resolvedShards,
    concurrency: resolvedConcurrency,
    excludeFigmaCapture: excludeFigmaCapture,
    noPub: noPub ?? hasPackageConfig,
    dryRun: dryRun,
    keepBundles: keepBundles,
    paths: paths,
    extraFlutterArgs: extraFlutterArgs,
  );
}

final _tagsAnnotationRe = RegExp(
  r'@Tags\s*\(\s*(?:const\s*)?\[([^\]]*)\]',
  multiLine: true,
);
final _stringLiteralRe = RegExp(r'''['"]([^'"]+)['"]''');
final _asyncMainRe = RegExp(r'\bmain\s*\([^)]*\)\s*async\b');
final _argsMainRe = RegExp(r'\bmain\s*\(\s*[^)\s]');
final _testCallRe = RegExp(r'\btest(?:Widgets)?\s*\(');
final _partOfRe = RegExp(r'^\s*part\s+of\b', multiLine: true);
final _localDirectiveRe = RegExp(
  r'''^\s*(?:import|export|part)\s+['"]([^'"]+\.dart)['"]''',
  multiLine: true,
);

class _TransitiveFlags {
  const _TransitiveFlags({
    required this.usesRustLibInit,
    required this.usesSecureStore,
    required this.loadsRealFonts,
    required this.mocksSharedPreferences,
    required this.mutatesLifecycle,
    required this.leaksSurfaceSize,
    required this.usesGolden,
  });

  final bool usesRustLibInit;
  final bool usesSecureStore;
  final bool loadsRealFonts;
  final bool mocksSharedPreferences;
  final bool mutatesLifecycle;
  final bool leaksSurfaceSize;
  final bool usesGolden;
}

class FastTestFileScanner {
  FastTestFileScanner({String Function(String relPath)? readFile})
    : _readFileOverride = readFile;

  final String Function(String relPath)? _readFileOverride;
  final Map<String, String> _contentCache = <String, String>{};
  final Map<String, _TransitiveFlags> _flagsCache =
      <String, _TransitiveFlags>{};

  String _read(String relPath) {
    return _contentCache.putIfAbsent(relPath, () {
      if (_readFileOverride != null) {
        return _readFileOverride(relPath);
      }
      final f = File(relPath);
      return f.existsSync() ? f.readAsStringSync() : '';
    });
  }

  _TransitiveFlags _scan(String relPath, [Set<String>? visiting]) {
    final cached = _flagsCache[relPath];
    if (cached != null) return cached;

    final stack = visiting ?? <String>{};
    if (!stack.add(relPath)) {
      return const _TransitiveFlags(
        usesRustLibInit: false,
        usesSecureStore: false,
        loadsRealFonts: false,
        mocksSharedPreferences: false,
        mutatesLifecycle: false,
        leaksSurfaceSize: false,
        usesGolden: false,
      );
    }

    final content = _read(relPath);
    var usesRustLibInit = content.contains('RustLib.init');
    var usesSecureStore = content.contains('AppSecureStore');
    var loadsRealFonts =
        content.contains('FontLoader') ||
        content.contains('loadFigmaCompareFonts') ||
        content.contains('loadAppFonts') ||
        content.contains('figma_compare_font_loader.dart');
    var mocksSharedPreferences = content.contains('setMockInitialValues');
    var mutatesLifecycle = content.contains('handleAppLifecycleStateChanged');
    var leaksSurfaceSize =
        content.contains('setSurfaceSize(') &&
        !content.contains('setSurfaceSize(null)');
    var usesGolden = content.contains('matchesGoldenFile');

    final parentDir = _dirname(relPath);
    for (final m in _localDirectiveRe.allMatches(content)) {
      final target = m.group(1)!;
      if (target.startsWith('dart:') || target.startsWith('package:')) {
        continue;
      }
      final resolved = _joinAndNormalize(parentDir, target);
      if (!resolved.startsWith('test/')) continue;
      final child = _scan(resolved, stack);
      usesRustLibInit = usesRustLibInit || child.usesRustLibInit;
      usesSecureStore = usesSecureStore || child.usesSecureStore;
      loadsRealFonts = loadsRealFonts || child.loadsRealFonts;
      mocksSharedPreferences =
          mocksSharedPreferences || child.mocksSharedPreferences;
      mutatesLifecycle = mutatesLifecycle || child.mutatesLifecycle;
      leaksSurfaceSize = leaksSurfaceSize || child.leaksSurfaceSize;
      usesGolden = usesGolden || child.usesGolden;
    }

    stack.remove(relPath);
    final result = _TransitiveFlags(
      usesRustLibInit: usesRustLibInit,
      usesSecureStore: usesSecureStore,
      loadsRealFonts: loadsRealFonts,
      mocksSharedPreferences: mocksSharedPreferences,
      mutatesLifecycle: mutatesLifecycle,
      leaksSurfaceSize: leaksSurfaceSize,
      usesGolden: usesGolden,
    );
    // Only cache top-level (non-cycle-truncated) results.
    if (stack.isEmpty) {
      _flagsCache[relPath] = result;
    }
    return result;
  }

  /// Extracts only the library-header prefix before the first top-level
  /// declaration or directive (import/export/part/library/class/void/final/const),
  /// so string literals or comments later in the file mentioning `@Tags(...)`
  /// cannot misclassify the test file's lane.
  String _extractLibraryHeader(String content) {
    final buf = StringBuffer();
    for (final line in content.split('\n')) {
      final trimmed = line.trimLeft();
      if (trimmed.startsWith('import ') ||
          trimmed.startsWith('export ') ||
          trimmed.startsWith('part ') ||
          trimmed.startsWith('void ') ||
          trimmed.startsWith('Future<') ||
          trimmed.startsWith('class ') ||
          trimmed.startsWith('enum ') ||
          trimmed.startsWith('typedef ') ||
          trimmed.startsWith('mixin ') ||
          trimmed.startsWith('extension ') ||
          trimmed.startsWith('final ') ||
          trimmed.startsWith('const ')) {
        break;
      }
      buf.writeln(line);
    }
    return buf.toString();
  }

  FastTestFile inspectTestPath(String relPath) {
    final normalized = _normalizeRelPath(relPath);
    final content = _read(normalized);
    final header = _extractLibraryHeader(content);
    final tags = <String>{};
    for (final match in _tagsAnnotationRe.allMatches(header)) {
      for (final s in _stringLiteralRe.allMatches(match.group(1)!)) {
        tags.add(s.group(1)!);
      }
    }
    final flags = _scan(normalized);
    final bytes = content.length;
    final estimatedTests = _testCallRe.allMatches(content).length;
    final isLoopGenerated =
        content.contains('for (final scenario in figmaCompareScenarios') ||
        (normalized.startsWith('test/figma_compare/') &&
            content.contains('for (') &&
            (content.contains('figmaCompareScenarios') ||
                content.contains('runFigmaCompareCaptureTest(')));
    final delegatesHeavyHelper =
        content.contains('registerGiftCard') ||
        content.contains('votingWalkthroughTests(');

    final mustIsolate =
        explicitIsolatedTestFiles.contains(normalized) ||
        flags.usesGolden ||
        // FRB 2.11.1 `dispose()` does not reset `__state`, so a second
        // `RustLib.init*` in the same isolate throws `StateError`.
        flags.usesRustLibInit ||
        // `AppSecureStore.instance` holds process-wide singleton/lock state.
        flags.usesSecureStore ||
        // `handleAppLifecycleStateChanged` mutates `SchedulerBinding.lifecycleState`
        // for the isolate and can invalidate later `AppLifecycleListener` transitions.
        flags.mutatesLifecycle ||
        // `TestWidgetsFlutterBinding.setSurfaceSize` requires `inTest` to clear
        // and persists across tests unless reset via `setSurfaceSize(null)`.
        flags.leaksSurfaceSize ||
        header.contains('@Timeout(') ||
        header.contains('@Skip(') ||
        header.contains('@TestOn(') ||
        _asyncMainRe.hasMatch(content) ||
        _argsMainRe.hasMatch(content) ||
        _partOfRe.hasMatch(content);

    // Only truly large suites (running ~20-85s on their own) should bypass
    // bundling so they start immediately at t=0 without inflating a shard.
    final heavyStandalone =
        isLoopGenerated ||
        delegatesHeavyHelper ||
        estimatedTests >= 80 ||
        bytes >= 85 * 1024;

    return FastTestFile(
      relPath: normalized,
      tags: tags,
      bytes: bytes,
      estimatedTests: estimatedTests,
      loadsRealFonts: flags.loadsRealFonts,
      mocksSharedPreferences: flags.mocksSharedPreferences,
      leaksSurfaceSize: flags.leaksSurfaceSize,
      mustIsolate: mustIsolate,
      heavyStandalone: heavyStandalone,
      isLoopGenerated: isLoopGenerated,
    );
  }

  FastTestFile inspectTestFile(File file) => inspectTestPath(file.path);
}

String _dirname(String relPath) {
  final idx = relPath.lastIndexOf('/');
  return idx < 0 ? '' : relPath.substring(0, idx);
}

String _joinAndNormalize(String dir, String relative) {
  final parts = <String>[
    if (dir.isNotEmpty) ...dir.split('/'),
    ...relative.replaceAll('\\', '/').split('/'),
  ];
  final out = <String>[];
  for (final part in parts) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (out.isNotEmpty) out.removeLast();
    } else {
      out.add(part);
    }
  }
  return out.join('/');
}

String _normalizeRelPath(String rawPath) {
  var p = rawPath.replaceAll('\\', '/');
  if (p.startsWith('./')) {
    p = p.substring(2);
  }
  final cwd = '${Directory.current.path.replaceAll('\\', '/')}/';
  if (p.startsWith(cwd)) {
    p = p.substring(cwd.length);
  }
  return p;
}

bool matchesFastTestLane(FastTestFile file, FastTestOptions opts) {
  if (file.tags.contains('live-tor')) return false;
  if (opts.lane == 'desktop') {
    return !file.tags.contains('mobile') &&
        !file.tags.contains('figma-capture');
  }
  // Mobile lane
  if (!file.tags.contains('mobile')) return false;
  if (opts.excludeFigmaCapture && file.tags.contains('figma-capture')) {
    return false;
  }
  return true;
}

List<File> discoverFastTestFiles(List<String> inputPaths) {
  final roots = inputPaths.isEmpty ? <String>['test'] : inputPaths;
  final found = <String, File>{};

  for (final root in roots) {
    final entityType = FileSystemEntity.typeSync(root);
    if (entityType == FileSystemEntityType.file) {
      if (root.endsWith('_test.dart')) {
        final f = File(root);
        found[_normalizeRelPath(f.path)] = f;
      }
      continue;
    }
    if (entityType == FileSystemEntityType.directory) {
      for (final entity in Directory(root).listSync(recursive: true)) {
        if (entity is! File) continue;
        final rel = _normalizeRelPath(entity.path);
        if (!rel.endsWith('_test.dart')) continue;
        if (rel.contains('/$_bundleDirPrefix') ||
            rel.startsWith('test/$_bundleDirPrefix')) {
          continue;
        }
        found[rel] = entity;
      }
      continue;
    }
    stderr.writeln('Warning: test path not found: $root');
  }

  final keys = found.keys.toList()..sort();
  return [for (final k in keys) found[k]!];
}

/// Allocates [shardBudget] shards across non-empty pools using a greedy
/// max-average-weight rule (starting each pool at 1 shard, never exceeding
/// its file count). Prevents a heavy pool from collapsing into a single giant
/// straggler shard due to rounding.
List<int> allocatePoolShards(
  List<({int weight, int fileCount})> pools,
  int shardBudget,
) {
  if (pools.isEmpty) return const [];
  final counts = List<int>.filled(pools.length, 1);
  final totalFiles = pools.fold<int>(0, (sum, p) => sum + p.fileCount);
  final targetTotal = math.min(math.max(shardBudget, pools.length), totalFiles);
  var allocated = pools.length;

  while (allocated < targetTotal) {
    var bestIdx = -1;
    var bestAvg = -1.0;
    for (var i = 0; i < pools.length; i++) {
      if (counts[i] >= pools[i].fileCount) continue;
      final avg = pools[i].weight / counts[i];
      if (avg > bestAvg) {
        bestAvg = avg;
        bestIdx = i;
      }
    }
    if (bestIdx < 0) break;
    counts[bestIdx]++;
    allocated++;
  }
  return counts;
}

List<List<FastTestFile>> partitionShards(
  List<FastTestFile> bundleable,
  int shardCount,
) {
  final count = math.min(shardCount, bundleable.length);
  if (count <= 0) return const [];
  final sorted = [...bundleable]..sort((a, b) => b.weight.compareTo(a.weight));
  final shards = List<List<FastTestFile>>.generate(
    count,
    (_) => <FastTestFile>[],
  );
  final weights = List<int>.filled(count, 0);

  for (final file in sorted) {
    var minIdx = 0;
    for (var i = 1; i < count; i++) {
      if (weights[i] < weights[minIdx]) {
        minIdx = i;
      }
    }
    shards[minIdx].add(file);
    weights[minIdx] += file.weight;
  }
  return shards;
}

String renderShardSource(
  List<FastTestFile> files,
  String lane, {
  required bool resetSharedPreferences,
}) {
  final hasTaggedFiles = files.any((f) => f.tags.isNotEmpty);
  final buf = StringBuffer();
  if (lane == 'mobile') {
    buf.writeln("@Tags(['mobile'])");
    buf.writeln('library;');
    buf.writeln();
  }
  buf.writeln('// Generated temporary test bundle — safe to delete.');
  if (hasTaggedFiles) {
    buf.writeln('// ignore_for_file: depend_on_referenced_packages');
  }
  buf.writeln("import 'dart:io' show HttpOverrides;");
  buf.writeln(
    "import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;",
  );
  buf.writeln("import 'package:flutter_test/flutter_test.dart';");
  if (hasTaggedFiles) {
    buf.writeln(
      "import 'package:test_api/scaffolding.dart' as test_scaffolding;",
    );
  }
  if (resetSharedPreferences) {
    buf.writeln("import 'package:shared_preferences/shared_preferences.dart';");
  }
  for (var i = 0; i < files.length; i++) {
    // Bundle files live under `test/.fast_bundles_<pid>/shard_XX_test.dart`,
    // so `../` resolves directly to `test/`.
    final underTest = files[i].relPath.startsWith('test/')
        ? files[i].relPath.substring('test/'.length)
        : files[i].relPath;
    buf.writeln("import '../$underTest' as t$i;");
  }
  buf.writeln();
  buf.writeln('void main() {');
  for (var i = 0; i < files.length; i++) {
    final label = files[i].relPath.replaceAll("'", r"\'");
    final sortedTags = files[i].tags.toList()..sort();
    final groupFn = sortedTags.isEmpty ? 'group' : 'test_scaffolding.group';
    final tagsArg = sortedTags.isEmpty
        ? ''
        : ", tags: <String>[${sortedTags.map((t) => "'${t.replaceAll("'", r"\'")}'").join(', ')}]";
    buf.writeln("  $groupFn('$label', () {");
    buf.writeln('    tearDownAll(() {');
    if (resetSharedPreferences) {
      buf.writeln(
        '      SharedPreferences.setMockInitialValues(const <String, Object>{});',
      );
    }
    buf.writeln('      HttpOverrides.global = null;');
    buf.writeln('      debugDefaultTargetPlatformOverride = null;');
    buf.writeln('      try {');
    buf.writeln('        final binding = TestWidgetsFlutterBinding.instance;');
    buf.writeln('        binding.platformDispatcher.clearAllTestValues();');
    buf.writeln(
      '        for (final view in binding.platformDispatcher.views) {',
    );
    buf.writeln('          view.reset();');
    buf.writeln('        }');
    buf.writeln('      } catch (_) {}');
    buf.writeln('    });');
    buf.writeln('    t$i.main();');
    buf.writeln('  }$tagsArg);');
  }
  buf.writeln('}');
  return buf.toString();
}

Future<void> main(List<String> args) async {
  final opts = _parseArgs(args);
  final scanner = FastTestFileScanner();

  final discovered = discoverFastTestFiles(opts.paths)
      .map(scanner.inspectTestFile)
      .where((f) => matchesFastTestLane(f, opts))
      .toList();

  if (discovered.isEmpty) {
    stderr.writeln('No matching test files found for lane "${opts.lane}".');
    exitCode = 1;
    return;
  }

  final baseFlutterArgs = <String>[
    'flutter',
    'test',
    if (opts.noPub) '--no-pub',
    '-j',
    '${opts.concurrency}',
    if (opts.lane == 'mobile') ...<String>[
      '--tags',
      'mobile',
      if (opts.excludeFigmaCapture) ...<String>[
        '--exclude-tags',
        'figma-capture',
      ],
      '--run-skipped',
      '--dart-define=VIZOR_FORM_FACTOR=mobile',
    ],
    ...opts.extraFlutterArgs,
  ];

  // For tiny targeted invocations, run directly without bundling overhead.
  if (discovered.length <= 4) {
    final targetPaths = [for (final f in discovered) f.relPath];
    if (opts.dryRun) {
      stdout.writeln(
        'Direct run (${targetPaths.length} files): fvm ${baseFlutterArgs.join(' ')} ${targetPaths.join(' ')}',
      );
      return;
    }
    final proc = await Process.start('fvm', [
      ...baseFlutterArgs,
      ...targetPaths,
    ], mode: ProcessStartMode.inheritStdio);
    exitCode = await proc.exitCode;
    return;
  }

  final standalone = <FastTestFile>[];
  // Partition bundleable files into up to 4 non-interfering isolate pools by
  // `(loadsRealFonts, mocksSharedPreferences)` so neither real fonts nor
  // `InMemorySharedPreferencesStore` leak into suites expecting a clean isolate.
  final pools = <(bool, bool), List<FastTestFile>>{};
  for (final f in discovered) {
    if (f.mustIsolate || f.heavyStandalone) {
      standalone.add(f);
    } else {
      final key = (f.loadsRealFonts, f.mocksSharedPreferences);
      (pools[key] ??= <FastTestFile>[]).add(f);
    }
  }

  final nonEmptyPools = pools.entries.toList()
    ..sort((a, b) => a.key.toString().compareTo(b.key.toString()));

  final shardSpecs =
      <
        ({String label, bool resetPrefs, int weight, List<FastTestFile> files})
      >[];
  if (nonEmptyPools.isNotEmpty) {
    final poolMetrics = [
      for (final entry in nonEmptyPools)
        (
          weight: entry.value.fold<int>(0, (s, f) => s + f.weight),
          fileCount: entry.value.length,
        ),
    ];
    final poolShardCounts = allocatePoolShards(poolMetrics, opts.shards);
    for (var idx = 0; idx < nonEmptyPools.length; idx++) {
      final entry = nonEmptyPools[idx];
      final (isFont, isPrefs) = entry.key;
      final label =
          '${isFont ? 'font' : 'ahem'}+${isPrefs ? 'prefs' : 'noprefs'}';
      for (final files in partitionShards(entry.value, poolShardCounts[idx])) {
        final shardWeight = files.fold<int>(0, (s, f) => s + f.weight);
        shardSpecs.add((
          label: label,
          resetPrefs: isPrefs,
          weight: shardWeight,
          files: files,
        ));
      }
    }
  }

  // Schedule heaviest targets FIRST (heavy standalone + shards merged by
  // descending weight, then small isolated files at the tail) so both slow
  // standalone suites and heavy shards start at t=0 while tiny isolated files
  // backfill idle cores at the end.
  final heavyFirst = <FastTestFile>[];
  final smallIsolated = <FastTestFile>[];
  for (final f in standalone) {
    if (f.heavyStandalone || f.weight >= 40) {
      heavyFirst.add(f);
    } else {
      smallIsolated.add(f);
    }
  }
  heavyFirst.sort((a, b) => b.weight.compareTo(a.weight));
  smallIsolated.sort((a, b) => b.weight.compareTo(a.weight));

  if (opts.dryRun) {
    stdout.writeln(
      'Lane: ${opts.lane} | total=${discovered.length} files | '
      'heavy=${heavyFirst.length} | shards=${shardSpecs.length} | '
      'isolated=${smallIsolated.length} | concurrency=${opts.concurrency}',
    );
    for (var i = 0; i < shardSpecs.length; i++) {
      final spec = shardSpecs[i];
      stdout.writeln(
        '  shard_${i.toString().padLeft(2, '0')} [${spec.label}]: ${spec.files.length} files (weight=${spec.weight})',
      );
    }
    return;
  }

  final bundleDir = Directory('test/$_bundleDirPrefix$pid');
  bundleDir.createSync(recursive: true);

  void cleanup() {
    if (!opts.keepBundles && bundleDir.existsSync()) {
      try {
        bundleDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  Process? child;
  StreamSubscription<ProcessSignal>? sigintSub;
  StreamSubscription<ProcessSignal>? sigtermSub;

  void onSignal(ProcessSignal signal) {
    child?.kill(signal);
    cleanup();
    exit(signal == ProcessSignal.sigint ? 130 : 143);
  }

  try {
    sigintSub = ProcessSignal.sigint.watch().listen(onSignal);
    if (!Platform.isWindows) {
      sigtermSub = ProcessSignal.sigterm.watch().listen(onSignal);
    }

    // Schedule heavy standalone files FIRST (fast single-file compiles that
    // immediately saturate worker cores while `frontend_server` compiles the
    // multi-file shards), then shards sorted by descending weight, then small
    // isolated files to backfill idle cores at the tail.
    shardSpecs.sort((a, b) => b.weight.compareTo(a.weight));
    final generatedPaths = <String>[];
    for (var i = 0; i < shardSpecs.length; i++) {
      final spec = shardSpecs[i];
      final shardPath =
          '${bundleDir.path}/shard_${i.toString().padLeft(2, '0')}_test.dart';
      File(shardPath).writeAsStringSync(
        renderShardSource(
          spec.files,
          opts.lane,
          resetSharedPreferences: spec.resetPrefs,
        ),
      );
      generatedPaths.add(shardPath);
    }

    final targetPaths = <String>[
      for (final f in heavyFirst) f.relPath,
      ...generatedPaths,
      for (final f in smallIsolated) f.relPath,
    ];

    stderr.writeln(
      '[flutter-test-fast] lane=${opts.lane} files=${discovered.length} '
      '-> ${targetPaths.length} entrypoints (${heavyFirst.length} heavy + ${shardSpecs.length} shards + ${smallIsolated.length} isolated), '
      '-j ${opts.concurrency}',
    );

    child = await Process.start('fvm', [
      ...baseFlutterArgs,
      ...targetPaths,
    ], mode: ProcessStartMode.inheritStdio);
    exitCode = await child.exitCode;
  } finally {
    await sigintSub?.cancel();
    await sigtermSub?.cancel();
    cleanup();
  }
}
