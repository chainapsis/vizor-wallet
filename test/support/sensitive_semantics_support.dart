import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/privacy/sensitive_semantics.dart';

/// Whether any node of the current semantics tree carries [text] in its
/// label, value or hint: what an Android accessibility service could read.
bool semanticsExposes(String text) {
  var found = false;
  bool visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.label.contains(text) ||
        data.value.contains(text) ||
        data.hint.contains(text)) {
      found = true;
    }
    node.visitChildren(visit);
    return !found;
  }

  for (final view in RendererBinding.instance.renderViews) {
    final root = view.owner?.semanticsOwner?.rootSemanticsNode;
    if (root != null) visit(root);
  }
  return found;
}

/// Answers the native data-sensitive request with [reply] and leaves the
/// privacy shield's other calls unanswered. Resets the bridge around the
/// test.
void mockAccessibilityDataSensitive(
  WidgetTester tester,
  Future<Object?> Function() reply,
) {
  const channel = MethodChannel('com.zcash.wallet/privacy_shield');
  AccessibilityDataSensitiveBridge.resetForTesting();
  addTearDown(AccessibilityDataSensitiveBridge.resetForTesting);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    channel,
    (call) async =>
        call.method == 'setAccessibilityDataSensitive' ? reply() : null,
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
}
