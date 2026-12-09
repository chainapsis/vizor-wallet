import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/app_theme.dart';

class AppPaneModalOverlay extends StatefulWidget {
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
  State<AppPaneModalOverlay> createState() => _AppPaneModalOverlayState();
}

class _AppPaneModalOverlayState extends State<AppPaneModalOverlay> {
  final _focusScope = FocusScopeNode(
    debugLabel: 'Pane modal',
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );
  bool _needsInitialFocus = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (!_needsInitialFocus || route?.isCurrent == false) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_needsInitialFocus ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      // A scope's autofocus can be ignored when the page already has focus.
      // Request it explicitly, preserving any child that has autofocused.
      _focusScope.requestFocus();
      _needsInitialFocus = false;
    });
  }

  @override
  void dispose() {
    _focusScope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Positioned.fill(
      child: PopScope<void>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) widget.onDismiss();
        },
        child: FocusScope(
          node: _focusScope,
          onKeyEvent: (_, event) {
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              if (event is KeyDownEvent) widget.onDismiss();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: _ModalClip(
            borderRadius: widget.borderRadius,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.barrierDismissible ? widget.onDismiss : null,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.scrimColor ?? colors.background.neutralScrim,
                ),
                child: Align(
                  alignment: widget.alignment,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    child: widget.child,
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
