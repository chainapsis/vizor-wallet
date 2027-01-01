import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../theme/app_theme.dart';
import 'mobile_navigation_scope.dart';
import 'mobile_scroll_edge_fades.dart';
import 'mobile_window_layout.dart';

/// Keeps the page background and its margins inside the route transition,
/// while foreground content retains the mobile pane's geometry and metrics.
class MobilePageViewport extends StatelessWidget {
  const MobilePageViewport({
    required this.child,
    this.constrainContent = true,
    this.maxContentWidth,
    super.key,
  });

  final Widget child;

  /// Tab shells retain a wide branch Navigator; their leaf pages constrain
  /// content individually so branch transitions also include the margins.
  final bool constrainContent;

  /// Opt into a wider safe pane on this route only. Null retains the shell's
  /// ordinary width; portrait and non-sidebar windows keep their geometry.
  final double? maxContentWidth;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final full = Offset.zero & media.size;
    final navigation = MobileNavigationScope.maybeOf(context);
    // Pages above a root sheet sit outside the wallet Navigator. Keep the
    // same width cap and avoid hinges without reserving room for a sidebar.
    final root = navigation == null
        ? MobileWindowLayout.resolve(media: media, wallet: false)
        : null;
    final available = navigation?.availableContentRect ?? root?.body;
    final ordinaryContent = navigation?.contentRect ?? root?.body ?? full;
    final limit =
        maxContentWidth ??
        (root?.windowPolicy.usesWideLayout == true
            ? MobileWindowLayout.defaultPageWidth
            : null);
    final expandedWidth = math.min(
      limit ?? ordinaryContent.width,
      available?.width ?? ordinaryContent.width,
    );
    final content = !constrainContent
        ? full
        : limit != null && available != null
        ? Rect.fromLTWH(
            available.center.dx - expandedWidth / 2,
            available.top,
            expandedWidth,
            available.height,
          )
        : ordinaryContent;
    // Keep this tree stable across window modes to preserve screen state.
    return LayoutBuilder(
      builder: (context, constraints) => ColoredBox(
        color: context.colors.background.window,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fromRect(
              // The tab shell may already have resized its branch Navigator
              // for the keyboard. Respect those constraints while keeping the
              // original pane metrics, as a normal Scaffold body would.
              rect: Rect.fromLTRB(
                content.left.clamp(0, constraints.maxWidth),
                content.top.clamp(0, constraints.maxHeight),
                content.right.clamp(0, constraints.maxWidth),
                content.bottom.clamp(0, constraints.maxHeight),
              ),
              child: MediaQuery(
                data: mobilePaneMedia(media, content),
                // Every page's scroll areas dissolve into the window at the
                // edges where they cut content.
                child: MobileScrollEdgeFades(
                  color: context.colors.background.window,
                  bottomHeight: AppSpacing.xl,
                  child: child,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
