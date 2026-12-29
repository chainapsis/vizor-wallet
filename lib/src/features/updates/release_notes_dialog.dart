import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown/markdown.dart' as md;

import '../../core/l10n/l10n.dart';
import '../../core/navigation/external_action_guard_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_icon.dart';
import '../../core/widgets/app_modal_shape.dart';
import 'release_notes.dart';

class ReleaseNotesButton extends ConsumerWidget {
  const ReleaseNotesButton._({
    required this.notes,
    required this.inSnackBar,
    this.navigatorContext,
  });

  /// Omit the button and its layout space when the request yielded no notes.
  static ReleaseNotesButton? watch(
    WidgetRef ref,
    String version, {
    bool inSnackBar = false,
    BuildContext? Function()? navigatorContext,
  }) {
    final result = ref.watch(releaseNotesProvider(version));
    final notes = result.isLoading ? null : result.asData?.value;
    if (!result.isLoading && notes == null) return null;
    return ReleaseNotesButton._(
      notes: notes,
      inSnackBar: inSnackBar,
      navigatorContext: navigatorContext,
    );
  }

  final ReleaseNotes? notes;
  final bool inSnackBar;
  // The global update card lives above the Navigator.
  final BuildContext? Function()? navigatorContext;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> open(ReleaseNotes document) async {
      final target = navigatorContext == null ? context : navigatorContext!();
      if (target == null || !target.mounted) return;
      final lease = ref
          .read(externalActionGuardProvider.notifier)
          .acquire(blocks: const {ExternalAction.updatePrompt});
      try {
        await showDialog<void>(
          context: target,
          builder: (_) => ReleaseNotesDialog(notes: document),
        );
      } finally {
        lease.release();
      }
    }

    final document = notes;
    final onPressed = document == null ? null : () => open(document);
    final loader = document == null
        ? AppIcon(AppIcons.loader, semanticLabel: context.l10n.commonLoading)
        : null;
    final label = Text(context.l10n.appUpdateNotes);
    if (inSnackBar) {
      final foreground = DefaultTextStyle.of(context).style.color;
      return TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: foreground,
          disabledForegroundColor: foreground?.withValues(alpha: 0.65),
        ),
        onPressed: onPressed,
        icon: loader,
        label: label,
      );
    }
    return AppButton(
      variant: AppButtonVariant.ghost,
      size: AppButtonSize.small,
      onPressed: onPressed,
      leading: loader,
      child: label,
    );
  }
}

class ReleaseNotesDialog extends StatelessWidget {
  const ReleaseNotesDialog({required this.notes, super.key});

  final ReleaseNotes notes;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    void close() => Navigator.of(context).pop();
    return Dialog(
      backgroundColor: colors.background.ground,
      shape: appModalShape(BorderRadius.circular(AppRadii.large)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.base,
                vertical: AppSpacing.sm,
              ),
              child: Row(
                children: [
                  Image.asset(
                    'assets/illustrations/desktop/vizor_app_icon.webp',
                    excludeFromSemantics: true,
                    width: 44,
                    height: 44,
                  ),
                  const SizedBox(width: AppSpacing.s),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.appUpdateNotesTitle,
                          style: AppTypography.bodyLarge.copyWith(
                            fontSize: 20,
                            height: 28 / 20,
                            fontWeight: FontWeight.w600,
                            color: colors.text.accent,
                          ),
                        ),
                        Text(
                          l10n.appUpdateNotesVersion(notes.version),
                          style: AppTypography.bodyMedium.copyWith(
                            color: colors.text.secondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.commonClose,
                    onPressed: close,
                    style: IconButton.styleFrom(
                      backgroundColor: colors.background.neutralSubtleOpacity,
                      minimumSize: const Size.square(32),
                    ),
                    icon: AppIcon(AppIcons.cross, color: colors.icon.regular),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.border.subtle),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.base,
                  AppSpacing.sm,
                  AppSpacing.base,
                  AppSpacing.md,
                ),
                child: SelectionArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _blocks(context),
                  ),
                ),
              ),
            ),
            Divider(height: 1, color: colors.border.subtle),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.base,
                vertical: AppSpacing.sm,
              ),
              child: Align(
                alignment: Alignment.centerRight,
                child: AppButton(
                  onPressed: close,
                  minWidth: 100,
                  size: AppButtonSize.mediumLarge,
                  child: Text(l10n.commonClose),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _blocks(BuildContext context) {
    final colors = context.colors;
    final body = AppTypography.bodyLarge.copyWith(
      fontWeight: FontWeight.w400,
      height: 26 / 16,
      color: colors.text.primary,
    );
    final heading = AppTypography.bodyLarge.copyWith(
      fontSize: 18,
      height: 26 / 18,
      fontWeight: FontWeight.w600,
      color: colors.text.accent,
    );
    final children = <Widget>[];
    for (final node in notes.blocks) {
      final tag = node is md.Element ? node.tag : '';
      final isHeading = const {
        'h1',
        'h2',
        'h3',
        'h4',
        'h5',
        'h6',
      }.contains(tag);
      if (children.isNotEmpty) {
        children.add(
          SizedBox(height: isHeading ? AppSpacing.base : AppSpacing.xs),
        );
      }
      if (node is md.Element && (tag == 'ul' || tag == 'ol')) {
        for (final (i, item) in (node.children ?? const <md.Node>[]).indexed) {
          if (i > 0) children.add(const SizedBox(height: AppSpacing.s));
          children.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: AppSpacing.xs),
                  child: Text(
                    tag == 'ol' ? '${i + 1}.' : '•',
                    style: body.copyWith(color: colors.text.brandCrimson),
                  ),
                ),
                Expanded(child: Text.rich(_inline(item), style: body)),
              ],
            ),
          );
        }
      } else {
        children.add(
          Text.rich(_inline(node), style: isHeading ? heading : body),
        );
      }
    }
    return children;
  }

  // Never interpret HTML, fetch images or attach gesture handlers to links.
  // Only text and explicitly supported inline styling reach Flutter.
  TextSpan _inline(md.Node node) {
    if (node is! md.Element) {
      return TextSpan(text: node.textContent.replaceAll('\n', ' '));
    }
    if (node.tag == 'br') return const TextSpan(text: '\n');
    if (node.tag == 'img') return const TextSpan();
    return TextSpan(
      style: switch (node.tag) {
        'strong' => const TextStyle(fontWeight: FontWeight.w600),
        'em' => const TextStyle(fontStyle: FontStyle.italic),
        'code' => AppTypography.codeMedium,
        _ => null,
      },
      children: node.children?.map(_inline).toList(),
    );
  }
}
