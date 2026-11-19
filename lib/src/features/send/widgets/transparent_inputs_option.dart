import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../core/feedback/app_haptics.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';

/// Only mounted for a validated ordinary P2PKH recipient. Native TEX keeps its UI.
class TransparentInputsOption extends StatefulWidget {
  const TransparentInputsOption({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  State<TransparentInputsOption> createState() =>
      _TransparentInputsOptionState();
}

class _TransparentInputsOptionState extends State<TransparentInputsOption> {
  static const _shortcuts = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  };
  static const _markSize = 20.0;
  static const _markRadius = AppRadii.xSmall / 2;
  static const _focusGap = AppSpacing.xxs / 2;

  bool _focused = false;
  bool _showFocus = false;

  void _activate() {
    final onChanged = widget.onChanged;
    if (onChanged == null) return;
    unawaited(AppHaptics.selection());
    onChanged(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onChanged != null;
    final labelStyle = AppTypography.bodyMediumStrong;
    final descriptionStyle = kAppFormFactor == AppFormFactor.mobile
        ? AppTypography.bodyMedium
        : AppTypography.bodySmall;
    final description = widget.value
        ? context.l10n.sendTransparentInputsExplanation
        : context.l10n.sendTransparentInputsHint;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(labelStyle.fontSize!) *
        labelStyle.height!;
    final leadingHeight = math.max(AppIconSize.large, lineHeight);

    return Semantics(
      key: const ValueKey('send_transparent_inputs_checkbox'),
      container: true,
      excludeSemantics: true,
      checked: widget.value,
      enabled: enabled,
      focusable: enabled,
      focused: enabled && _focused,
      label: context.l10n.sendTransparentInputsRequired,
      hint: description,
      onTap: enabled ? _activate : null,
      child: FocusableActionDetector(
        enabled: enabled,
        includeFocusSemantics: false,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onFocusChange: (value) => setState(() => _focused = value),
        onShowFocusHighlight: (value) => setState(() => _showFocus = value),
        shortcuts: _shortcuts,
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<Intent>(onInvoke: (_) => _activate()),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? _activate : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: kAppFormFactor == AppFormFactor.mobile
                  ? AppSpacing.lg
                  : AppSpacing.md,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: AppIconSize.large,
                    height: leadingHeight,
                    child: Center(
                      child: Container(
                        key: const ValueKey('send_transparent_inputs_focus'),
                        padding: const EdgeInsets.all(_focusGap),
                        foregroundDecoration: _showFocus && enabled
                            ? BoxDecoration(
                                border: Border.all(color: colors.border.strong),
                                borderRadius: BorderRadius.circular(
                                  _markRadius + _focusGap,
                                ),
                              )
                            : null,
                        child: Container(
                          key: const ValueKey('send_transparent_inputs_mark'),
                          width: _markSize,
                          height: _markSize,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: widget.value
                                ? colors.background.inverse
                                : null,
                            border: Border.all(
                              color: widget.value
                                  ? colors.border.strong
                                  : colors.icon.muted,
                              width: 1.5,
                            ),
                            borderRadius: BorderRadius.circular(_markRadius),
                          ),
                          child: widget.value
                              ? AppIcon(
                                  AppIcons.check,
                                  size: 12,
                                  color: colors.icon.inverse,
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        top: (leadingHeight - lineHeight) / 2,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.l10n.sendTransparentInputsRequired,
                            style: labelStyle.copyWith(
                              color: colors.text.primary,
                            ),
                          ),
                          SizedBox(
                            height: widget.value
                                ? AppSpacing.xs
                                : AppSpacing.xxs,
                          ),
                          Text(
                            description,
                            key: widget.value
                                ? const ValueKey(
                                    'send_transparent_inputs_explanation',
                                  )
                                : null,
                            style: descriptionStyle.copyWith(
                              color: colors.text.secondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
