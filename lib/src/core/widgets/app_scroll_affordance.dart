import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class AppScrollAffordance extends StatefulWidget {
  const AppScrollAffordance({
    super.key,
    this.controller,
    this.fade = true,
    required this.builder,
  });

  final ScrollController? controller;
  final bool fade;
  final Widget Function(ScrollController) builder;

  @override
  State<AppScrollAffordance> createState() => _AppScrollAffordanceState();
}

class _AppScrollAffordanceState extends State<AppScrollAffordance> {
  final _ownedController = ScrollController();
  final _viewportKey = GlobalKey();
  bool _showFade = false;
  bool _updateQueued = false;

  ScrollController get _controller => widget.controller ?? _ownedController;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_scheduleUpdate);
    FocusManager.instance.addListener(_scheduleUpdate);
    _scheduleUpdate();
  }

  @override
  void didUpdateWidget(covariant AppScrollAffordance oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.controller ?? _ownedController;
    if (!identical(previous, _controller)) {
      previous.removeListener(_scheduleUpdate);
      _controller.addListener(_scheduleUpdate);
    }
    _scheduleUpdate();
  }

  @override
  void dispose() {
    _controller.removeListener(_scheduleUpdate);
    FocusManager.instance.removeListener(_scheduleUpdate);
    _ownedController.dispose();
    super.dispose();
  }

  void _scheduleUpdate() {
    if (_updateQueued) return;
    _updateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateQueued = false;
      if (!mounted) return;
      final visible =
          widget.fade &&
          _controller.positions.length == 1 &&
          _controller.position.maxScrollExtent > 2 &&
          _controller.position.extentAfter > 2 &&
          !_obscuresFocus();
      if (visible != _showFade) setState(() => _showFade = visible);
    });
  }

  bool _obscuresFocus() {
    final viewportContext = _viewportKey.currentContext;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (viewportContext == null || focusContext == null) return false;
    var inside = identical(viewportContext, focusContext);
    focusContext.visitAncestorElements((ancestor) {
      if (identical(ancestor, viewportContext)) inside = true;
      return !inside;
    });
    if (!inside) return false;
    final viewport = viewportContext.findRenderObject();
    final focused = focusContext.findRenderObject();
    if (viewport is! RenderBox ||
        focused is! RenderBox ||
        !viewport.hasSize ||
        !focused.hasSize) {
      return false;
    }
    final bottom = viewport.localToGlobal(Offset(0, viewport.size.height)).dy;
    final focusTop = focused.localToGlobal(Offset.zero).dy;
    final focusBottom = focused
        .localToGlobal(Offset(0, focused.size.height))
        .dy;
    return focusTop < bottom && focusBottom > bottom - 32;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _scheduleUpdate();
          return false;
        },
        child: Stack(
          key: _viewportKey,
          fit: StackFit.expand,
          children: [
            Scrollbar(
              controller: _controller,
              thumbVisibility: widget.fade ? null : true,
              thickness: 2,
              radius: const Radius.circular(2),
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(scrollbars: false),
                child: widget.builder(_controller),
              ),
            ),
            if (_showFade)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: 32,
                child: IgnorePointer(
                  child: DecoratedBox(
                    key: const ValueKey('scroll-bottom-fade'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          context.colors.background.window.withValues(alpha: 0),
                          context.colors.background.window,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
}
