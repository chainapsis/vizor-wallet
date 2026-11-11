import 'package:flutter/material.dart' show Checkbox;
import 'package:flutter/widgets.dart';

import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';

/// Only mounted for a validated ordinary P2PKH recipient. Native TEX keeps its UI.
class TransparentInputsOption extends StatelessWidget {
  const TransparentInputsOption({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          checked: value,
          enabled: onChanged != null,
          label: context.l10n.sendTransparentInputsRequired,
          onTap: onChanged == null ? null : () => onChanged!(!value),
          child: ExcludeSemantics(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onChanged == null ? null : () => onChanged!(!value),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    key: const ValueKey('send_transparent_inputs_checkbox'),
                    value: value,
                    onChanged: onChanged == null ? null : (v) => onChanged!(v!),
                    activeColor: colors.background.inverse,
                    checkColor: colors.icon.inverse,
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.s,
                      ),
                      child: Text(
                        context.l10n.sendTransparentInputsRequired,
                        style: AppTypography.bodySmall.copyWith(
                          color: colors.text.accent,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Text(
          context.l10n.sendTransparentInputsHint,
          style: AppTypography.bodySmall.copyWith(color: colors.text.secondary),
        ),
        if (value) ...[
          const SizedBox(height: AppSpacing.s),
          Text(
            context.l10n.sendTransparentInputsExplanation,
            key: const ValueKey('send_transparent_inputs_explanation'),
            style: AppTypography.bodySmall.copyWith(
              color: colors.text.secondary,
            ),
          ),
        ],
      ],
    );
  }
}

/// Read-only summary for an opt-in t1 send, never added to native TEX flows.
class TransparentInputsSummary extends StatelessWidget {
  const TransparentInputsSummary({super.key});

  @override
  Widget build(BuildContext context) => Text(
    context.l10n.sendTransparentInputsSummary,
    key: const ValueKey('send_transparent_inputs_summary'),
    style: AppTypography.bodySmall.copyWith(
      color: context.colors.text.secondary,
    ),
  );
}
