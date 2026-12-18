import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/privacy/sensitive_privacy_overlay.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_text_field.dart';
import '../shared/bip39_passphrase_footer.dart';
import '../../../core/privacy/sensitive_semantics.dart';

/// Height of the sheet's Cancel and Add/Save buttons. The desktop modal uses
/// 36px; on a phone they are taller to make an easier touch target.
const _kSheetButtonHeight = 44.0;

/// Opens [MobileBip39PassphraseSheet] and returns the passphrase it pops:
/// null when it was cancelled or dismissed, an empty string when a saved
/// passphrase was removed.
Future<String?> showMobileBip39PassphraseSheet(
  BuildContext context, {
  required String initial,
}) {
  return showAppMobileSheet<String>(
    context: context,
    builder: (_) => MobileBip39PassphraseSheet(initial: initial),
  );
}

/// Mobile counterpart of the desktop import screen's BIP39 passphrase modal.
///
/// It keeps the modal's content (title, explanation while adding, a
/// plaintext field with the "1–100 characters" hint and a clear button, then
/// Cancel and Add/Save side by side) and differs only where a phone needs it:
/// it is a sheet that rides above the keyboard, the field shows three lines
/// instead of six, and the buttons are 44px tall.
class MobileBip39PassphraseSheet extends StatefulWidget {
  const MobileBip39PassphraseSheet({
    required this.initial,
    this.privacyOverlayController,
    super.key,
  });

  /// The saved passphrase, or an empty string when none has been added.
  final String initial;

  /// Drives the sheet's privacy shield; tests pass one to fake the app
  /// losing foreground interaction. Defaults to the app lifecycle.
  final SensitivePrivacyOverlayController? privacyOverlayController;

  @override
  State<MobileBip39PassphraseSheet> createState() =>
      _MobileBip39PassphraseSheetState();
}

class _MobileBip39PassphraseSheetState
    extends State<MobileBip39PassphraseSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  final FocusNode _focusNode = FocusNode();

  bool get _isEditing => widget.initial.isNotEmpty;

  @override
  void initState() {
    super.initState();
    // Raise the keyboard after the sheet has opened, not during its entrance.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) focusWhenMobileSheetOpens(context, _focusNode);
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final passphrase = _controller.text;
    if (!isValidBip39Passphrase(passphrase, allowEmpty: _isEditing)) return;
    Navigator.of(context).pop(passphrase);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final canSave = isValidBip39Passphrase(
      _controller.text,
      allowEmpty: _isEditing,
    );
    // The sheet sits on the root navigator, above the review screen's own
    // overlay, so it needs its own to cover the passphrase being typed when
    // the app loses foreground interaction.
    return SensitivePrivacyOverlay(
      sensitiveContentVisible: _controller.text.isNotEmpty,
      controller: widget.privacyOverlayController,
      child: MobileModalScaffold(
        key: const ValueKey('mobile_bip39_passphrase_sheet'),
        title: _isEditing
            ? context.l10n.bip39PassphraseTitle
            : context.l10n.onboardingBip39PassphraseTitleOptional,
        titleMaxLines: 2,
        showClose: false,
        onClose: null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_isEditing) ...[
              Text(
                context.l10n.onboardingBip39PassphraseExplanation,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.primary,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            KeyedSubtree(
              key: const ValueKey('bip39_passphrase_field'),
              child: SensitiveSemantics(
                child: AppTextField(
                  label: context.l10n.onboardingBip39PassphraseFieldLabel,
                  showLabel: false,
                  controller: _controller,
                  focusNode: _focusNode,
                  hintText: context.l10n.onboardingBip39PassphraseHint,
                  multilineVisibleLines: 3,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  showClearButton: true,
                  clearButtonSemanticLabel:
                      context.l10n.onboardingBip39PassphraseClear,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(
                      kBip39PassphraseMaxCharacters,
                    ),
                  ],
                  onChanged: (_) => setState(() {}),
                  onClear: () => setState(() {}),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    key: const ValueKey('bip39_passphrase_cancel_button'),
                    variant: AppButtonVariant.secondary,
                    height: _kSheetButtonHeight,
                    expand: true,
                    constrainContent: true,
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      context.l10n.commonCancel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: AppButton(
                    key: const ValueKey('bip39_passphrase_save_button'),
                    height: _kSheetButtonHeight,
                    expand: true,
                    constrainContent: true,
                    onPressed: canSave ? _save : null,
                    child: Text(
                      _isEditing
                          ? context.l10n.commonSave
                          : context.l10n.onboardingAdd,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
