import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/l10n/app_language.dart';
import 'package:zcash_wallet/src/core/privacy/sensitive_semantics.dart';

const _channel = MethodChannel('com.zcash.wallet/privacy_shield');
const _secret = 'abandon ability able';
const _hidden = 'Sensitive content hidden';

Widget _scope(Widget child) => MaterialApp(
  localizationsDelegates: appLocalizationsDelegates,
  home: Scaffold(body: child),
);

/// Records data-sensitive requests and answers them with [reply].
List<bool> _mockNative(
  WidgetTester tester,
  FutureOr<Object?> Function(bool sensitive) reply,
) {
  final requests = <bool>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
    call,
  ) async {
    if (call.method != 'setAccessibilityDataSensitive') return null;
    final sensitive = (call.arguments as Map)['sensitive'] as bool;
    requests.add(sensitive);
    return reply(sensitive);
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _channel,
      null,
    ),
  );
  return requests;
}

bool _semanticsTreeHas(String label) {
  var found = false;
  bool visit(SemanticsNode node) {
    if (node.label.contains(label)) found = true;
    node.visitChildren(visit);
    return !found;
  }

  for (final view in RendererBinding.instance.renderViews) {
    final root = view.owner?.semanticsOwner?.rootSemanticsNode;
    if (root != null) visit(root);
  }
  return found;
}

void main() {
  setUp(AccessibilityDataSensitiveBridge.resetForTesting);
  tearDown(AccessibilityDataSensitiveBridge.resetForTesting);

  testWidgets('Android hides the secret until the window is confirmed '
      'sensitive', (tester) async {
    final semantics = tester.ensureSemantics();
    final reply = Completer<Object?>();
    final requests = _mockNative(tester, (_) => reply.future);

    await tester.pumpWidget(
      _scope(const SensitiveSemantics(child: Text(_secret))),
    );

    expect(requests, [true]);
    expect(find.bySemanticsLabel(_secret), findsNothing);
    expect(find.bySemanticsLabel(_hidden), findsOneWidget);

    reply.complete({'applied': true});
    await tester.pump();

    expect(find.bySemanticsLabel(_secret), findsOneWidget);
    expect(find.bySemanticsLabel(_hidden), findsNothing);
    semantics.dispose();
  });

  testWidgets('Android 13 and earlier keep the secret hidden', (tester) async {
    final semantics = tester.ensureSemantics();
    _mockNative(tester, (_) => {'applied': false});

    await tester.pumpWidget(
      _scope(const SensitiveSemantics(child: Text(_secret))),
    );
    await tester.pump();

    expect(find.bySemanticsLabel(_secret), findsNothing);
    expect(find.bySemanticsLabel(_hidden), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a failed request keeps the secret hidden and is retried', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    var fail = true;
    final requests = _mockNative(tester, (sensitive) {
      if (fail) throw PlatformException(code: 'boom');
      return {'applied': sensitive};
    });

    await tester.pumpWidget(
      _scope(const SensitiveSemantics(child: Text(_secret))),
    );
    await tester.pump();
    expect(find.bySemanticsLabel(_secret), findsNothing);

    fail = false;
    await tester.pumpWidget(
      _scope(
        const Column(
          children: [
            SensitiveSemantics(child: Text(_secret)),
            SensitiveSemantics(child: Text('second')),
          ],
        ),
      ),
    );
    await tester.pump();

    expect(requests, [true, true]);
    expect(find.bySemanticsLabel(_secret), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('the window stays sensitive until the platform has the '
      'semantics without the secret', (tester) async {
    final semantics = tester.ensureSemantics();
    SchedulerPhase? releasePhase;
    final requests = _mockNative(tester, (sensitive) {
      if (!sensitive) releasePhase = SchedulerBinding.instance.schedulerPhase;
      return {'applied': sensitive};
    });

    await tester.pumpWidget(
      _scope(const SensitiveSemantics(child: Text(_secret))),
    );
    await tester.pump();
    expect(_semanticsTreeHas(_secret), isTrue);

    await tester.pumpWidget(_scope(const SizedBox()));

    expect(requests, [true, false]);
    // Semantics go to the platform while the frame's persistent callbacks
    // run; the release must come after them.
    expect(releasePhase, SchedulerPhase.postFrameCallbacks);
    semantics.dispose();
  });

  testWidgets('another mounted secret keeps the window sensitive', (
    tester,
  ) async {
    final requests = _mockNative(tester, (s) => {'applied': s});

    await tester.pumpWidget(
      _scope(
        const Column(
          children: [
            SensitiveSemantics(child: Text('first')),
            SensitiveSemantics(child: Text('second')),
          ],
        ),
      ),
    );
    await tester.pumpWidget(
      _scope(const SensitiveSemantics(child: Text('second'))),
    );
    await tester.pump();

    expect(requests, [true]);
    expect(AccessibilityDataSensitiveBridge.applied.value, isTrue);
  });

  testWidgets('a text field keeps focus when the confirmation arrives', (
    tester,
  ) async {
    final reply = Completer<Object?>();
    _mockNative(tester, (_) => reply.future);
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      _scope(SensitiveSemantics(child: TextField(focusNode: focusNode))),
    );
    focusNode.requestFocus();
    await tester.pump();
    final state = tester.state(find.byType(EditableText));

    reply.complete({'applied': true});
    await tester.pump();

    expect(focusNode.hasFocus, isTrue);
    expect(tester.state(find.byType(EditableText)), same(state));
  });

  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  ]) {
    testWidgets('${platform.name} always hides the secret, screen readers '
        'included', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final semantics = tester.ensureSemantics();
      final requests = _mockNative(tester, (s) => {'applied': s});

      await tester.pumpWidget(
        _scope(const SensitiveSemantics(child: Text(_secret))),
      );
      await tester.pump();

      expect(requests, isEmpty);
      expect(find.bySemanticsLabel(_secret), findsNothing);
      expect(find.bySemanticsLabel(_hidden), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
      semantics.dispose();
    });
  }

  testWidgets('iOS leaves the secret readable', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final semantics = tester.ensureSemantics();
    final requests = _mockNative(tester, (s) => {'applied': s});

    await tester.pumpWidget(
      _scope(const SensitiveSemantics(child: Text(_secret))),
    );

    expect(requests, isEmpty);
    expect(find.bySemanticsLabel(_secret), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
    semantics.dispose();
  });
}
