import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Check the inherited, rendered style, including nested action labels.
void expectVaultDialogText(WidgetTester tester, Finder dialog) {
  final labels = find.descendant(of: dialog, matching: find.byType(RichText));
  expect(labels, findsWidgets);
  for (final label in tester.widgetList<RichText>(labels)) {
    expect(
      label.text.style?.decoration?.contains(TextDecoration.underline) ?? false,
      isFalse,
      reason: label.text.toPlainText(),
    );
  }
}
