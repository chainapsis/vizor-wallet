import 'dart:ui';

import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/privacy/sensitive_semantics.dart';

/// Dark numbered mnemonic card — Figma `Seed Card` (instance
/// 4575:108110): 3-column word grid with two-digit gray indices, used
/// by the create-flow passphrase step.
class SeedCard extends StatelessWidget {
  const SeedCard({
    required this.words,
    this.obscured = false,
    this.onCopy,
    this.copied = false,
    this.rowGap = AppSpacing.s,
    super.key,
  });

  final List<String> words;

  /// Vertical gap between word rows. The create-flow passphrase frame
  /// spreads the grid to a 44 px pitch (19 + 25).
  final double rowGap;

  /// Blurs the words until the user explicitly reveals them.
  final bool obscured;

  /// Shows the Copy action in the card header when non-null.
  final VoidCallback? onCopy;
  final bool copied;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final grid = SensitiveSemantics(
      child: _WordGrid(words: words, rowGap: rowGap),
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.background.homeCard,
        borderRadius: BorderRadius.circular(AppRadii.xLarge),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.l10n.secretPassphraseTitle,
                  style: AppTypography.headlineSmall.copyWith(
                    color: colors.text.homeCard,
                  ),
                ),
              ),
              if (onCopy != null)
                Semantics(
                  button: true,
                  label: context.l10n.secretPassphraseCopy,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onCopy,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          copied
                              ? context.l10n.commonCopied
                              : context.l10n.commonCopy,
                          style: AppTypography.labelLarge.copyWith(
                            color: colors.text.homeCard,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xxs),
                        AppIcon(
                          AppIcons.copy,
                          size: AppIconSize.medium,
                          color: colors.text.homeCard,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (obscured)
            ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 6, sigmaY: 6),
              child: grid,
            )
          else
            grid,
        ],
      ),
    );
  }
}

class _WordGrid extends StatelessWidget {
  const _WordGrid({required this.words, required this.rowGap});

  final List<String> words;
  final double rowGap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final rows = (words.length / 3).ceil();
    return Column(
      children: [
        for (var row = 0; row < rows; row++) ...[
          if (row > 0) SizedBox(height: rowGap),
          Row(
            children: [
              for (var col = 0; col < 3; col++)
                Expanded(
                  child: row * 3 + col < words.length
                      ? Row(
                          children: [
                            Text(
                              (row * 3 + col + 1).toString().padLeft(2, '0'),
                              style: AppTypography.codeSmall.copyWith(
                                color: colors.text.homeCard.withValues(
                                  alpha: 0.45,
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.xxs),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    words[row * 3 + col],
                                    maxLines: 1,
                                    style: AppTypography.bodyMedium.copyWith(
                                      color: colors.text.homeCard,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
