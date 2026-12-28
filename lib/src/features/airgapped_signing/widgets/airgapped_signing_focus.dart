import 'package:flutter/widgets.dart';

/// Keeps pointer interactions from reactivating a previously focused signing
/// action, without changing the pointer-focus policy of shared app buttons.
class AirgappedSigningFocus extends StatelessWidget {
  const AirgappedSigningFocus({
    required this.child,
    this.focusNode,
    this.autofocus = false,
    super.key,
  });

  final Widget child;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: focusNode,
    autofocus: autofocus,
    skipTraversal: true,
    child: Builder(
      builder: (context) => Listener(
        behavior: HitTestBehavior.translucent,
        // Unlike an onTap handler, this also runs when a child button wins the
        // gesture. Escape can still bubble to the enclosing modal's handler.
        onPointerDown: (_) => Focus.of(context).requestFocus(),
        child: child,
      ),
    ),
  );
}
