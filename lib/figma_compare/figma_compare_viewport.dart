import 'package:flutter/widgets.dart';

/// A capture owns the viewport and safe insets. Widgetbook phone frames must
/// not replace those metrics with their own design-size preview defaults.
class FigmaCompareViewport extends InheritedWidget {
  const FigmaCompareViewport({required super.child, super.key});

  static bool contains(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FigmaCompareViewport>() !=
      null;

  @override
  bool updateShouldNotify(FigmaCompareViewport oldWidget) => false;
}
