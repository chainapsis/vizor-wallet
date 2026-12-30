import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/network/network_http_client.dart';
import 'package:zcash_wallet/src/core/theme/app_theme.dart';
import 'package:zcash_wallet/src/features/updates/release_notes.dart';
import 'package:zcash_wallet/src/features/updates/release_notes_dialog.dart';
import 'package:zcash_wallet/src/providers/network_privacy_provider.dart';

import '../../support/app_test_fonts.dart';

const _document = '''# Vizor Wallet v1.2.3

A summary with **strong
emphasis**.

## Migration

- Read [the announcement](https://example.invalid).
- ![picture](https://example.invalid/image.png)No remote images.
''';

void main() {
  setUpAll(loadAppTestFonts);

  test('accepts the checked-in desktop changelogs and keeps every section', () {
    final files = Directory('release_notes').listSync().whereType<File>().where(
      (f) => f.uri.pathSegments.last.startsWith('v') && f.path.endsWith('.md'),
    );
    expect(files, isNotEmpty);
    for (final file in files) {
      final name = file.uri.pathSegments.last;
      final version = name.substring(1, name.length - 3);
      final source = file.readAsStringSync();
      final notes = ReleaseNotes.parse(version, source);
      expect(notes, isNotNull, reason: name);
      final texts = notes!.blocks.map((n) => n.textContent);
      for (final line
          in const LineSplitter()
              .convert(source)
              .where((l) => l.startsWith('## '))) {
        expect(texts, contains(line.substring(3)), reason: name);
      }
    }
  });

  test('rejects mismatched versions, missing content and non-notes', () {
    for (final value in [
      '',
      '# Vizor Wallet v1.2.3',
      '# Vizor Wallet v1.2.3\n\n---',
      '# Vizor Wallet v1.2.3\n\n![picture](https://example.invalid/image.png)',
      '<html>not found</html>',
      _document.replaceFirst('1.2.3', '1.2.4'),
      _document * 400,
    ]) {
      expect(ReleaseNotes.parse('1.2.3', value), isNull);
    }
  });

  test(
    'no requests for invalid versions or while the route is unavailable',
    () async {
      final bridge = _NotesBridge();
      final privacy = _Privacy();
      final container = _container(privacy, bridge);
      addTearDown(container.dispose);
      for (final version in [
        '',
        '1.2.3-rc.0',
        '1.2.3-internal.0',
        '../main',
        '1.2.3/extra',
      ]) {
        expect(
          container.read(releaseNotesProvider(version)).isLoading,
          isFalse,
        );
        expect(
          await container.read(releaseNotesProvider(version).future),
          isNull,
        );
      }
      final provider = releaseNotesProvider('1.2.3');
      container.listen(provider, (_, _) {});
      expect(container.read(provider).isLoading, isFalse);
      expect(await container.read(provider.future), isNull);
      expect(bridge.requests, isEmpty);
      privacy.connect();
      expect(container.read(provider).isLoading, isTrue);
      final result = await container.read(provider.future);
      expect(result?.version, '1.2.3');
      expect(bridge.requests.map((u) => u.toString()), [
        'https://raw.githubusercontent.com/chainapsis/vizor-wallet/refs/tags/release/v1.2.3/release_notes/v1.2.3.md',
      ]);
      expect(bridge.limit, 16 * 1024);
      expect(bridge.timeout, isNotNull);
      expect(await container.read(provider.future), same(result));
      expect(bridge.requests, hasLength(1));
    },
  );

  test(
    'cancels an in-flight request when the route becomes unavailable',
    () async {
      final bridge = _NotesBridge()..waitForCancellation = true;
      final privacy = _Privacy();
      final container = _container(privacy, bridge);
      addTearDown(container.dispose);
      container.read(networkPrivacyProvider);
      privacy.connect();
      final provider = releaseNotesProvider('1.2.3');
      container.listen(provider, (_, _) {});
      await container.pump();
      expect(bridge.requests, hasLength(1));
      expect(bridge.cancelled, isFalse);
      privacy.reconnect();
      await container.pump();
      expect(bridge.cancelled, isTrue);
      expect(await container.read(provider.future), isNull);
    },
  );

  test(
    'HTTP failures, redirects, bad UTF-8 and offline requests omit the notes',
    () async {
      for (final status in [404, 500, 302, 200, null]) {
        final bridge = _NotesBridge(status: status, invalidUtf8: status == 200);
        final privacy = _Privacy();
        final container = _container(privacy, bridge);
        addTearDown(container.dispose);
        container.read(networkPrivacyProvider);
        privacy.connect();
        expect(
          await container.read(releaseNotesProvider('1.2.3').future),
          isNull,
        );
        expect(bridge.requests, hasLength(1));
      }
    },
  );

  testWidgets(
    'renders styled text with soft wraps and no live Markdown resources',
    (tester) async {
      await _pump(tester, _document);
      expect(find.text('Vizor v1.2.3'), findsOneWidget);
      expect(find.text('Migration', findRichText: true), findsOneWidget);
      final summary = tester.widget<Text>(
        find.byWidgetPredicate(
          (w) =>
              w is Text &&
              w.textSpan?.toPlainText() == 'A summary with strong emphasis.',
        ),
      );
      final emphasis = (summary.textSpan! as TextSpan).children!.singleWhere(
        (child) => child.toPlainText() == 'strong emphasis',
      );
      expect(emphasis.style?.fontWeight, FontWeight.w600);
      expect(
        find.text('Read the announcement.', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('example.invalid', findRichText: true),
        findsNothing,
      );
      final icon = tester.widget<Image>(find.byType(Image));
      expect(
        icon.image,
        const AssetImage('assets/illustrations/desktop/vizor_app_icon.webp'),
      );
      expect(
        tester.getSize(find.byType(SingleChildScrollView)).height,
        lessThan(370),
      );
    },
  );

  testWidgets(
    'long notes shrink with the window and keep both controls visible',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(1280, 840));
      await _pump(
        tester,
        '# Vizor Wallet v1.2.3\n\n${'- More information\n' * 35}- End',
      );
      final content = find
          .descendant(of: find.byType(Dialog), matching: find.byType(Column))
          .first;
      expect(tester.getSize(content), const Size(640, 680));
      await tester.binding.setSurfaceSize(const Size(640, 480));
      await tester.pumpAndSettle();
      expect(tester.getSize(content).width, lessThan(640));
      expect(tester.getSize(content).height, lessThan(480));
      final header = find.text('Vizor v1.2.3');
      final close = find.text('Close');
      expect(close.hitTestable(), findsOneWidget);
      final before = (tester.getCenter(header), tester.getCenter(close));
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(0, -1800),
      );
      await tester.pumpAndSettle();
      expect((tester.getCenter(header), tester.getCenter(close)), before);
      expect(
        find.text('End', findRichText: true).hitTestable(),
        findsOneWidget,
      );
    },
  );
}

Future<void> _pump(WidgetTester tester, String source) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      builder: (_, child) => AppTheme(data: AppThemeData.light, child: child!),
      home: ReleaseNotesDialog(notes: ReleaseNotes.parse('1.2.3', source)!),
    ),
  );
  await tester.pumpAndSettle();
}

ProviderContainer _container(_Privacy privacy, _NotesBridge bridge) =>
    ProviderContainer(
      overrides: [
        networkPrivacyProvider.overrideWith(() => privacy),
        releaseNotesClientProvider.overrideWithValue(
          () => NetworkHttpClient(
            torDesired: () => true,
            torBootstrapping: () => false,
            torBridge: bridge,
          ),
        ),
      ],
    );

class _Privacy extends NetworkPrivacyNotifier {
  @override
  NetworkPrivacyState build() => const NetworkPrivacyState(
    torEnabled: true,
    status: NetworkPrivacyConnectionStatus.connecting,
  );
  void reconnect() => state = build();
  void connect() => state = const NetworkPrivacyState(
    torEnabled: true,
    status: NetworkPrivacyConnectionStatus.connected,
  );
}

class _NotesBridge extends Fake implements TorHttpBridge {
  _NotesBridge({this.status = 200, this.invalidUtf8 = false});
  final int? status;
  final bool invalidUtf8;
  final requests = <Uri>[];
  bool waitForCancellation = false;
  bool cancelled = false;
  int? limit;
  Duration? timeout;
  @override
  Future<NetworkHttpResponse> get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration? timeout,
    Future<void>? cancelSignal,
    int? maxBodyBytes,
  }) async {
    requests.add(uri);
    limit = maxBodyBytes;
    this.timeout = timeout;
    if (waitForCancellation && cancelSignal != null) {
      await cancelSignal;
      cancelled = true;
    }
    if (status == null) throw const SocketException('offline');
    return NetworkHttpResponse(
      statusCode: status!,
      bodyBytes: invalidUtf8
          ? Uint8List.fromList([255])
          : utf8.encode(_document),
      headers: const {
        'location': ['https://example.invalid/redirect'],
      },
    );
  }
}
