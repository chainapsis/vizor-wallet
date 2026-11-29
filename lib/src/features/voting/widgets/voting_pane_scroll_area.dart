import 'package:flutter/material.dart';

import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/theme/app_theme.dart';

const _mobileVotingScrollbarEdgeGap = 2.0;

class VotingPaneScrollbar extends StatelessWidget {
  const VotingPaneScrollbar({
    required this.builder,
    this.controller,
    this.scrollbarKey,
    super.key,
  });

  final Widget Function(BuildContext context, ScrollController controller)
  builder;
  final ScrollController? controller;
  final Key? scrollbarKey;

  @override
  Widget build(BuildContext context) {
    return AppPaneScrollbar(
      controller: controller,
      scrollbarKey: scrollbarKey,
      crossAxisMargin: kAppFormFactor == AppFormFactor.mobile
          ? _mobileVotingScrollbarEdgeGap
          : 6,
      scrollbarOrientation: ScrollbarOrientation.right,
      builder: builder,
    );
  }
}

class VotingPaneListView extends StatefulWidget {
  const VotingPaneListView.separated({
    required this.maxWidth,
    required this.itemCount,
    required this.itemBuilder,
    required this.separatorBuilder,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final double maxWidth;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final IndexedWidgetBuilder separatorBuilder;
  final EdgeInsets padding;

  @override
  State<VotingPaneListView> createState() => _VotingPaneListViewState();
}

class _VotingPaneListViewState extends State<VotingPaneListView> {
  @override
  Widget build(BuildContext context) {
    final padding = widget.padding;
    final horizontalPadding = EdgeInsets.only(
      left: padding.left,
      right: padding.right,
    );
    // Shared pane overlay scrollbar (6px capsule, surface.scrollbarThumb).
    return VotingPaneScrollbar(
      builder: (context, controller) => ListView.separated(
        controller: controller,
        primary: false,
        padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
        itemCount: widget.itemCount,
        separatorBuilder: (context, index) => _centeredTrack(
          maxWidth: widget.maxWidth,
          padding: horizontalPadding,
          child: widget.separatorBuilder(context, index),
        ),
        itemBuilder: (context, index) => _centeredTrack(
          maxWidth: widget.maxWidth,
          padding: horizontalPadding,
          child: widget.itemBuilder(context, index),
        ),
      ),
    );
  }
}

class VotingPaneScrollView extends StatefulWidget {
  const VotingPaneScrollView({
    required this.maxWidth,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.scrollPadding = EdgeInsets.zero,
    super.key,
  });

  final double maxWidth;
  final Widget child;
  final EdgeInsets padding;
  final EdgeInsets scrollPadding;

  @override
  State<VotingPaneScrollView> createState() => _VotingPaneScrollViewState();
}

class _VotingPaneScrollViewState extends State<VotingPaneScrollView> {
  @override
  Widget build(BuildContext context) {
    return VotingPaneScrollbar(
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        primary: false,
        padding: widget.scrollPadding,
        child: _centeredTrack(
          maxWidth: widget.maxWidth,
          padding: widget.padding,
          child: widget.child,
        ),
      ),
    );
  }
}

class VotingPaneCenteredScrollView extends StatefulWidget {
  const VotingPaneCenteredScrollView({
    required this.maxWidth,
    required this.child,
    this.minHeight = 0,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final double maxWidth;
  final double minHeight;
  final Widget child;
  final EdgeInsets padding;

  @override
  State<VotingPaneCenteredScrollView> createState() =>
      _VotingPaneCenteredScrollViewState();
}

class _VotingPaneCenteredScrollViewState
    extends State<VotingPaneCenteredScrollView> {
  @override
  Widget build(BuildContext context) {
    return VotingPaneScrollbar(
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        primary: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: widget.minHeight),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: widget.maxWidth),
              child: Padding(padding: widget.padding, child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}

/// The largest share of a [VotingPaneLayout]'s height its pinned action
/// may take, so the body keeps some room. An action that can outgrow it
/// scrolls a part of itself, as the review's finality footer does.
const kVotingPinnedActionMaxShare = 0.8;

/// Frame for a voting pane with a pinned action, such as the vote review
/// and the delegator panes: the desktop toolbar and title, a scrolling body
/// capped at 560 px, and an optional pinned action of at most
/// [kVotingPinnedActionMaxShare] of the pane's height.
class VotingPaneLayout extends StatelessWidget {
  /// Creates the frame.
  const VotingPaneLayout({
    required this.showDesktopToolbar,
    required this.title,
    required this.child,
    this.action,
    this.toolbarLeading,
    super.key,
  });

  /// Desktop shows the toolbar and title; mobile gets both from its nav bar.
  final bool showDesktopToolbar;

  /// Pane title, shown on desktop only; null when [child] has its own.
  final String? title;

  /// Scrolling body.
  final Widget child;

  /// Pinned action below the body.
  final Widget? action;

  /// Replaces the toolbar's route-derived back link on desktop.
  final Widget? toolbarLeading;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final action = this.action;
        return _layout(
          context,
          action == null
              ? null
              : ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight.isFinite
                        ? constraints.maxHeight * kVotingPinnedActionMaxShare
                        : double.infinity,
                  ),
                  child: action,
                ),
        );
      },
    );
  }

  /// The frame around [action], already capped in height.
  Widget _layout(BuildContext context, Widget? action) {
    if (!showDesktopToolbar) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: VotingPaneScrollView(
              maxWidth: 560,
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.s,
                AppSpacing.sm,
                0,
              ),
              scrollPadding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: child,
            ),
          ),
          if (action != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.xs,
                AppSpacing.sm,
                AppSpacing.md,
              ),
              child: action,
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPaneToolbar(leading: toolbarLeading, backLinkMinWidth: 60),
        Expanded(
          child: VotingPaneScrollView(
            maxWidth: 560,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            scrollPadding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title case final title?) ...[
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: AppTypography.displaySmall.copyWith(
                      color: context.colors.text.accent,
                      letterSpacing: 0,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ],
                child,
              ],
            ),
          ),
        ),
        if (action != null)
          Padding(
            padding: const EdgeInsets.only(
              top: AppSpacing.xs,
              bottom: AppSpacing.md,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                  ),
                  child: action,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Standard full-pane voting loading indicator: a centered
/// [CircularProgressIndicator] filling the content area. Use this for every
/// full-pane async-loading branch in the voting feature so the spinner
/// treatment (and any future skeleton/token the redesign specifies) lives in
/// one place. The toolbar band, where a screen keeps one present during
/// loading, is rendered by the calling screen — this widget is just the
/// content-area spinner. Intentionally not used for the inline indicators
/// (voting-power meta, step-row progress bubble), whose size/stroke differ.
class VotingPaneLoading extends StatelessWidget {
  const VotingPaneLoading({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(child: CircularProgressIndicator());
  }
}

/// Renders a non-data pane state ([child] — a loading spinner, error, or
/// empty message) below the standard 48px [AppPaneToolbar] band, so every
/// voting pane screen keeps a back affordance and anchors its loading/error
/// content to the same region the data state occupies. The data branches keep
/// rendering their own toolbar; use this only for the toolbar-less states.
class VotingPaneStateView extends StatelessWidget {
  const VotingPaneStateView({
    required this.child,
    this.backLinkMinWidth = 0,
    super.key,
  });

  final Widget child;
  final double backLinkMinWidth;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPaneToolbar(backLinkMinWidth: backLinkMinWidth),
        Expanded(child: child),
      ],
    );
  }
}

Widget _centeredTrack({
  required double maxWidth,
  required EdgeInsets padding,
  required Widget child,
}) {
  return Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Padding(padding: padding, child: child),
    ),
  );
}
