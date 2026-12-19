import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/privacy/sensitive_semantics.dart';

/// The longest optional BIP39 passphrase the import flows accept.
const kBip39PassphraseMaxCharacters = 100;

/// Whether [value] can be saved as the optional BIP39 passphrase. An empty
/// value is allowed only when editing, where it removes the saved one.
bool isValidBip39Passphrase(String value, {bool allowEmpty = false}) {
  final length = value.characters.length;
  return (allowEmpty || length > 0) && length <= kBip39PassphraseMaxCharacters;
}

/// The band under the secret passphrase card that adds or edits the optional
/// BIP39 passphrase, shared by the desktop and mobile import screens.
///
/// It is drawn as a taller box tucked behind the card, so only its bottom
/// [visibleHeight] shows. With no passphrase it is a dashed "Add BIP39
/// passphrase (optional)" outline; once one is saved it shows the passphrase
/// and an Edit label.
class Bip39PassphraseFooter extends StatelessWidget {
  const Bip39PassphraseFooter({
    required this.passphrase,
    required this.visibleHeight,
    required this.onPressed,
    super.key,
  });

  final String passphrase;
  final double visibleHeight;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (passphrase.isNotEmpty) {
      return _SavedBip39PassphraseFooter(
        passphrase: passphrase,
        onPressed: onPressed,
      );
    }
    final colors = context.colors;
    return CustomPaint(
      painter: DashedPassphraseFooterPainter(
        color: colors.border.subtle,
        radius: AppRadii.large,
      ),
      child: Semantics(
        button: true,
        label: context.l10n.onboardingAddBip39PassphraseSemantics,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: const ValueKey('bip39_passphrase_action'),
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                height: visibleHeight,
                child: Center(
                  child: Text(
                    context.l10n.onboardingAddBip39PassphraseOptional,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.muted,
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

class _SavedBip39PassphraseFooter extends StatelessWidget {
  const _SavedBip39PassphraseFooter({
    required this.passphrase,
    required this.onPressed,
  });

  final String passphrase;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      label: context.l10n.onboardingEditBip39Passphrase,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: const ValueKey('bip39_passphrase_action'),
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.background.ground,
              borderRadius: const BorderRadius.only(
                bottomLeft: Radius.circular(AppRadii.large),
                bottomRight: Radius.circular(AppRadii.large),
              ),
              boxShadow: appSurfaceShadow(colors),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Row(
                  children: [
                    Expanded(
                      child: SensitiveSemantics(
                        child: Text(
                          context.l10n.bip39PassphraseValue(passphrase),
                          key: const ValueKey('bip39_passphrase_preview'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.labelLarge.copyWith(
                            color: colors.text.accent,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      context.l10n.commonEdit,
                      style: AppTypography.labelLarge.copyWith(
                        color: colors.text.accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Draws the dashed outline of the empty passphrase band: a 2px stroke in
/// 5px dashes and 5px gaps around a rounded rectangle.
class DashedPassphraseFooterPainter extends CustomPainter {
  const DashedPassphraseFooterPainter({
    required this.color,
    required this.radius,
  });

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
      );
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + 5, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance = end + 5;
      }
    }
  }

  @override
  bool shouldRepaint(covariant DashedPassphraseFooterPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.radius != radius;
  }
}
