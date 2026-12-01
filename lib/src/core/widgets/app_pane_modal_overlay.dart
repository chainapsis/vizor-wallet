import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/app_theme.dart';

class AppPaneModalOverlay extends StatelessWidget {
  const AppPaneModalOverlay({
    required this.child,
    required this.onDismiss,
    this.borderRadius = defaultBorderRadius,
    this.alignment = Alignment.center,
    this.scrimColor,
    this.barrierDismissible = true,
    super.key,
  });

  static const defaultBorderRadius = BorderRadius.all(
    Radius.circular(AppWindowSizing.paneRadius),
  );

  final Widget child;
  final VoidCallback onDismiss;
  final BorderRadius? borderRadius;
  final Alignment alignment;
  final Color? scrimColor;
  final bool barrierDismissible;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Positioned.fill(
      child: PopScope<void>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) onDismiss();
        },
        child: Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.escape) {
              onDismiss();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Builder(
            builder: (modalContext) => _ModalClip(
              borderRadius: borderRadius,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: barrierDismissible ? onDismiss : null,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: scrimColor ?? colors.background.neutralScrim,
                  ),
                  child: Align(
                    alignment: alignment,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      // Clear a child's focus while keeping Escape and Tab in
                      // the modal's keyboard handler, rather than its route scope.
                      onTap: () => Focus.of(modalContext).requestFocus(),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ModalClip extends StatelessWidget {
  const _ModalClip({required this.child, this.borderRadius});

  final Widget child;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    final borderRadius = this.borderRadius;
    if (borderRadius == null) {
      return ClipRect(child: child);
    }
    return ClipRRect(borderRadius: borderRadius, child: child);
  }
}
