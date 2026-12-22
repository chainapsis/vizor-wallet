import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/flutter_test_fast.dart';

/// Existing test files that call `setSurfaceSize(...)` without resetting via
/// `setSurfaceSize(null)`. Ratcheted so new tests must always register
/// `addTearDown(() => tester.binding.setSurfaceSize(null))` and stay eligible
/// for shard bundling.
const _legacySurfaceSizeLeakAllowlist = <String>{
  'test/features/onboarding/mobile_customise_account_screen_test.dart',
  'test/features/payment_links/payment_links_ledger_capture_desktop_test.dart',
  'test/widgetbook/mobile_gift_onboarding_walkthrough_test.dart',
};

FastTestOptions _options({
  String lane = 'desktop',
  bool excludeFigmaCapture = false,
}) {
  return FastTestOptions(
    lane: lane,
    shards: 12,
    concurrency: 10,
    excludeFigmaCapture: excludeFigmaCapture,
    noPub: true,
    dryRun: true,
    keepBundles: false,
    paths: const [],
    extraFlutterArgs: const [],
  );
}

void main() {
  group('matchesFastTestLane', () {
    FastTestFile fileWithTags(Set<String> tags) => FastTestFile(
      relPath: 'test/sample_test.dart',
      tags: tags,
      bytes: 100,
      estimatedTests: 1,
      loadsRealFonts: false,
      mocksSharedPreferences: false,
      leaksSurfaceSize: false,
      mustIsolate: false,
      heavyStandalone: false,
      isLoopGenerated: false,
    );

    test('desktop lane includes untagged tests and skips mobile/figma/tor', () {
      final opts = _options(lane: 'desktop');
      expect(matchesFastTestLane(fileWithTags(const {}), opts), isTrue);
      expect(matchesFastTestLane(fileWithTags({'mobile'}), opts), isFalse);
      expect(
        matchesFastTestLane(fileWithTags({'figma-capture'}), opts),
        isFalse,
      );
      expect(matchesFastTestLane(fileWithTags({'live-tor'}), opts), isFalse);
    });

    test('mobile lane includes mobile + figma-capture by default', () {
      final opts = _options(lane: 'mobile');
      expect(matchesFastTestLane(fileWithTags(const {}), opts), isFalse);
      expect(matchesFastTestLane(fileWithTags({'mobile'}), opts), isTrue);
      expect(
        matchesFastTestLane(fileWithTags({'mobile', 'figma-capture'}), opts),
        isTrue,
      );
      expect(
        matchesFastTestLane(fileWithTags({'mobile', 'live-tor'}), opts),
        isFalse,
      );
    });

    test('mobile lane opt-in excludes figma-capture when requested', () {
      final opts = _options(lane: 'mobile', excludeFigmaCapture: true);
      expect(matchesFastTestLane(fileWithTags({'mobile'}), opts), isTrue);
      expect(
        matchesFastTestLane(fileWithTags({'mobile', 'figma-capture'}), opts),
        isFalse,
      );
    });
  });

  group('FastTestFileScanner', () {
    test('propagates transitive isolation and pool flags across helpers', () {
      final files = <String, String>{
        'test/support/rust_helper.dart':
            'void setup() { RustLib.initMock(api: null); }',
        'test/support/font_prefs_helper.dart': '''
import 'package:shared_preferences/shared_preferences.dart';
void prepare() {
  loadAppFonts();
  SharedPreferences.setMockInitialValues({});
}
''',
        'test/features/uses_rust_test.dart': '''
import '../support/rust_helper.dart';
void main() { test('a', () { setup(); }); }
''',
        'test/features/uses_fonts_prefs_test.dart': '''
import '../support/font_prefs_helper.dart';
void main() { testWidgets('b', (t) async { prepare(); }); }
''',
        'test/features/leaks_surface_test.dart': '''
void main() {
  testWidgets('c', (t) async {
    await t.binding.setSurfaceSize(const Size(393, 852));
  });
}
''',
        'test/features/resets_surface_test.dart': '''
void main() {
  testWidgets('d', (t) async {
    await t.binding.setSurfaceSize(const Size(393, 852));
    addTearDown(() => t.binding.setSurfaceSize(null));
  });
}
''',
        'test/features/lifecycle_test.dart': '''
void main() {
  testWidgets('e', (t) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  });
}
''',
        'test/figma_compare/mobile_sweep_test.dart': '''
@Tags(['mobile'])
void main() {
  final list = figmaCompareScenarios.where((s) => true);
  for (final s in list) {
    testWidgets(s.id, (t) async {});
  }
}
''',
      };

      final scanner = FastTestFileScanner(readFile: (p) => files[p] ?? '');

      final rustTest = scanner.inspectTestPath(
        'test/features/uses_rust_test.dart',
      );
      expect(rustTest.mustIsolate, isTrue);

      final fontPrefs = scanner.inspectTestPath(
        'test/features/uses_fonts_prefs_test.dart',
      );
      expect(fontPrefs.mustIsolate, isFalse);
      expect(fontPrefs.loadsRealFonts, isTrue);
      expect(fontPrefs.mocksSharedPreferences, isTrue);

      final leaksSurface = scanner.inspectTestPath(
        'test/features/leaks_surface_test.dart',
      );
      expect(leaksSurface.mustIsolate, isTrue);

      final resetsSurface = scanner.inspectTestPath(
        'test/features/resets_surface_test.dart',
      );
      expect(resetsSurface.mustIsolate, isFalse);

      final lifecycle = scanner.inspectTestPath(
        'test/features/lifecycle_test.dart',
      );
      expect(lifecycle.mustIsolate, isTrue);

      final figmaSweep = scanner.inspectTestPath(
        'test/figma_compare/mobile_sweep_test.dart',
      );
      expect(figmaSweep.tags, contains('mobile'));
      expect(figmaSweep.isLoopGenerated, isTrue);
      expect(figmaSweep.heavyStandalone, isTrue);
    });

    test('ignores @Tags mentions inside test body string literals', () {
      final scanner = FastTestFileScanner(
        readFile: (_) => '''
import 'package:flutter_test/flutter_test.dart';
void main() {
  test('mentions mobile tag in fixture string', () {
    const fixture = "@Tags(['mobile'])";
    expect(fixture, isNotEmpty);
  });
}
''',
      );

      final inspected = scanner.inspectTestPath('test/tool/sample_test.dart');
      expect(inspected.tags, isEmpty);
    });

    test('treats capture loops and heavy helper wrappers as heavy', () {
      final scanner = FastTestFileScanner(
        readFile: (path) => switch (path) {
          'test/figma_compare/loop_capture_mobile_test.dart' =>
            '''
@Tags(['mobile', 'figma-capture'])
void main() {
  for (final shot in ['a', 'b']) {
    runFigmaCompareCaptureTest(shot);
  }
}
''',
          'test/features/payment_links/helper_wrapper_mobile_test.dart' =>
            '''
@Tags(['mobile'])
void main() => registerGiftCardAmountCurrencyChecks(mobile: true);
''',
          _ => '',
        },
      );

      final capture = scanner.inspectTestPath(
        'test/figma_compare/loop_capture_mobile_test.dart',
      );
      expect(capture.isLoopGenerated, isTrue);
      expect(capture.heavyStandalone, isTrue);

      final helper = scanner.inspectTestPath(
        'test/features/payment_links/helper_wrapper_mobile_test.dart',
      );
      expect(helper.heavyStandalone, isTrue);
    });
  });

  group('allocatePoolShards', () {
    test('splits heavy pools evenly without exceeding file counts', () {
      final counts = allocatePoolShards([
        (weight: 3582, fileCount: 359),
        (weight: 182, fileCount: 9),
        (weight: 638, fileCount: 51),
      ], 12);

      expect(counts, [9, 1, 2]);
    });

    test('caps pool shards at pool fileCount', () {
      final counts = allocatePoolShards([
        (weight: 1000, fileCount: 1),
        (weight: 200, fileCount: 10),
      ], 6);

      expect(counts, [1, 5]);
    });
  });

  group('renderShardSource', () {
    final sample = FastTestFile(
      relPath: 'test/core/sample_test.dart',
      tags: const {'mobile'},
      bytes: 100,
      estimatedTests: 2,
      loadsRealFonts: false,
      mocksSharedPreferences: false,
      leaksSurfaceSize: false,
      mustIsolate: false,
      heavyStandalone: false,
      isLoopGenerated: false,
    );

    test('omits SharedPreferences when resetSharedPreferences is false', () {
      final src = renderShardSource(
        [sample],
        'desktop',
        resetSharedPreferences: false,
      );
      expect(src, isNot(contains('shared_preferences')));
      expect(src, isNot(contains("@Tags(['mobile'])")));
      expect(src, contains('clearAllTestValues()'));
      expect(src, contains('view.reset()'));
      expect(src, isNot(contains('setSurfaceSize')));
    });

    test('includes mobile tag and SharedPreferences reset when enabled', () {
      final src = renderShardSource(
        [sample],
        'mobile',
        resetSharedPreferences: true,
      );
      expect(src, contains("@Tags(['mobile'])"));
      expect(src, contains('shared_preferences/shared_preferences.dart'));
      expect(src, contains('SharedPreferences.setMockInitialValues'));
      expect(src, contains("}, tags: <String>['mobile']);"));
    });

    test('preserves each bundled file tags on its enclosing group', () {
      final desktopTagged = FastTestFile(
        relPath: 'test/core/widgets/app_pane_modal_focus_test.dart',
        tags: const {'desktop'},
        bytes: 100,
        estimatedTests: 2,
        loadsRealFonts: false,
        mocksSharedPreferences: false,
        leaksSurfaceSize: false,
        mustIsolate: false,
        heavyStandalone: false,
        isLoopGenerated: false,
      );
      final untagged = FastTestFile(
        relPath: 'test/core/untagged_test.dart',
        tags: const {},
        bytes: 100,
        estimatedTests: 1,
        loadsRealFonts: false,
        mocksSharedPreferences: false,
        leaksSurfaceSize: false,
        mustIsolate: false,
        heavyStandalone: false,
        isLoopGenerated: false,
      );

      final src = renderShardSource(
        [desktopTagged, untagged],
        'desktop',
        resetSharedPreferences: false,
      );
      expect(
        src,
        contains(
          "import 'package:test_api/scaffolding.dart' as test_scaffolding;",
        ),
      );
      expect(
        src,
        contains(
          "test_scaffolding.group('test/core/widgets/app_pane_modal_focus_test.dart', () {",
        ),
      );
      expect(src, contains("}, tags: <String>['desktop']);"));
      expect(src, contains("  group('test/core/untagged_test.dart', () {"));
      expect(src, contains('    t1.main();\n  });'));
    });
  });

  group('repository fast-runner gates', () {
    test('runner integrity: explicit isolation list and file discovery', () {
      for (final relPath in explicitIsolatedTestFiles) {
        expect(
          File(relPath).existsSync(),
          isTrue,
          reason:
              'Remove stale path "$relPath" from explicitIsolatedTestFiles '
              'in tool/flutter_test_fast.dart.',
        );
      }

      final scanner = FastTestFileScanner();
      final files = discoverFastTestFiles(const [
        'test',
      ]).map(scanner.inspectTestFile).toList();
      final relPaths = [for (final f in files) f.relPath];
      expect(
        relPaths.toSet().length,
        relPaths.length,
        reason: 'discoverFastTestFiles must not return duplicate paths.',
      );

      final desktopOpts = _options(lane: 'desktop');
      final mobileOpts = _options(lane: 'mobile');
      for (final f in files) {
        final inDesktop = matchesFastTestLane(f, desktopOpts);
        final inMobile = matchesFastTestLane(f, mobileOpts);
        expect(
          inDesktop && inMobile,
          isFalse,
          reason:
              '${f.relPath} matched both desktop and mobile lanes simultaneously.',
        );
      }
    });

    test('bundling coverage stays above regression floor in both lanes', () {
      final scanner = FastTestFileScanner();
      final all = discoverFastTestFiles(const [
        'test',
      ]).map(scanner.inspectTestFile).toList();

      double bundleRatio(String lane) {
        final opts = _options(lane: lane);
        final matched = [
          for (final f in all)
            if (matchesFastTestLane(f, opts)) f,
        ];
        final bundleable = matched
            .where((f) => !f.mustIsolate && !f.heavyStandalone)
            .length;
        return bundleable / matched.length;
      }

      // Guards against accidentally pulling isolate-breaking dependencies
      // (e.g. RustLib.init / AppSecureStore) into shared test helpers.
      expect(
        bundleRatio('desktop'),
        greaterThanOrEqualTo(0.65),
        reason:
            'Desktop shardable ratio dropped below 65%. Check whether a shared '
            'test helper started importing RustLib.init, AppSecureStore, or '
            'handleAppLifecycleStateChanged.',
      );
      expect(
        bundleRatio('mobile'),
        greaterThanOrEqualTo(0.50),
        reason:
            'Mobile shardable ratio dropped below 50%. Check whether a shared '
            'test helper started importing RustLib.init, AppSecureStore, or '
            'handleAppLifecycleStateChanged.',
      );
    });

    test('setSurfaceSize callers reset with setSurfaceSize(null) ratchet', () {
      final scanner = FastTestFileScanner();
      final leaking = <String>{
        for (final file in discoverFastTestFiles(const ['test']))
          if (scanner.inspectTestFile(file).leaksSurfaceSize)
            scanner.inspectTestFile(file).relPath,
      };

      final unexpected = leaking.difference(_legacySurfaceSizeLeakAllowlist);
      expect(
        unexpected,
        isEmpty,
        reason:
            'New test files calling setSurfaceSize(...) must register '
            'addTearDown(() => tester.binding.setSurfaceSize(null)) so they '
            'stay shard-safe: $unexpected',
      );

      final staleAllowlist = _legacySurfaceSizeLeakAllowlist.difference(
        leaking,
      );
      expect(
        staleAllowlist,
        isEmpty,
        reason:
            'Remove fixed or deleted files from _legacySurfaceSizeLeakAllowlist: '
            '$staleAllowlist',
      );
    });
  });
}
