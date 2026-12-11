import 'package:flutter/material.dart'
    show TextField, InputDecoration, TextInputType, showDialog;
import 'package:flutter/widgets.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/formatting/address_display.dart';
import '../../../core/config/network_config.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../core/widgets/app_tappable.dart';
import 'quantum_vault_screens.dart'
    show QuantumVaultSource, QuantumVaultPage, QuantumVaultStatusLine;

class PostQuantumAmountView extends StatelessWidget {
  const PostQuantumAmountView({
    required this.title,
    required this.sourceLabel,
    required this.sourceIcon,
    required this.controller,
    required this.fiatText,
    required this.availableText,
    required this.destinationLabel,
    required this.destinationIcon,
    this.destinationAddress = '',
    this.focusNode,
    this.onChooseSource,
    this.onMax,
    this.onContinue,
    this.status,
    this.busy = false,
    super.key,
  });
  final String title,
      sourceLabel,
      sourceIcon,
      fiatText,
      availableText,
      destinationLabel,
      destinationIcon,
      destinationAddress;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final VoidCallback? onChooseSource, onMax, onContinue;
  final String? status;
  final bool busy;
  @override
  Widget build(BuildContext context) {
    final c = context.colors, l = context.l10n;
    return QuantumVaultPage(
      title: title,
      step: 0,
      footer: Center(
        child: AppButton(
          minWidth: 196,
          onPressed: onContinue,
          child: Text(l.commonContinue),
        ),
      ),
      children: [
        if (status != null) ...[
          QuantumVaultStatusLine(text: status!, busy: busy),
          const SizedBox(height: 16),
        ],
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.appTheme == AppThemeData.dark
                ? c.surface.card
                : c.background.ground,
            borderRadius: BorderRadius.circular(32),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: c.background.overlay,
                    ),
                    child: AppIcon(sourceIcon, size: 20, color: c.icon.regular),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppTappable(
                      onTap: onChooseSource,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                l.quantumVaultMoveFrom,
                                style: AppTypography.bodyMedium.copyWith(
                                  color: c.text.secondary,
                                ),
                              ),
                              if (onChooseSource != null)
                                const AppIcon(
                                  AppIcons.doubleArrowVertical,
                                  size: 16,
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            sourceLabel,
                            style: AppTypography.labelMedium.copyWith(
                              color: c.text.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      AppTappable(
                        onTap: onMax,
                        child: Text(
                          l.sendMaxButton,
                          style: AppTypography.bodyMedium.copyWith(
                            color: c.text.secondary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        availableText,
                        style: AppTypography.labelMedium.copyWith(
                          color: c.text.accent,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 40),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Flexible(
                    child: IntrinsicWidth(
                      child: TextField(
                        controller: controller,
                        focusNode: focusNode,
                        textAlign: TextAlign.end,
                        style: AppTypography.displayLarge.copyWith(
                          color: c.text.accent,
                        ),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: InputDecoration.collapsed(
                          hintText: '0',
                          hintStyle: AppTypography.displayLarge.copyWith(
                            color: c.text.muted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    kZcashDefaultCurrencyTicker,
                    style: AppTypography.headlineLarge.copyWith(
                      color: c.text.secondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppIcon(
                    AppIcons.doubleArrowVertical,
                    size: 16,
                    color: c.icon.regular,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    fiatText,
                    style: AppTypography.bodyMedium.copyWith(
                      color: c.text.secondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 32),
            ],
          ),
        ),
        if (kAppFormFactor != AppFormFactor.mobile) ...[
          const SizedBox(height: 24),
          const Center(child: AppIcon(AppIcons.arrowDownward)),
          const SizedBox(height: 24),
        ] else
          const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.appTheme == AppThemeData.dark
                ? c.surface.card
                : c.background.ground,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.background.overlay,
                ),
                child: AppIcon(
                  destinationIcon,
                  size: 20,
                  color: c.icon.regular,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${l.commonTo} $destinationLabel',
                      style: AppTypography.labelMedium.copyWith(
                        color: c.text.accent,
                      ),
                    ),
                    if (destinationAddress.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        truncatedLongAddress(destinationAddress),
                        style: AppTypography.bodySmall.copyWith(
                          color: c.text.secondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

Future<QuantumVaultSource?> choosePostQuantumSource(
  BuildContext context, {
  required QuantumVaultSource selected,
  required String shielded,
  required String transparent,
  required String entire,
}) {
  Widget builder(BuildContext modalContext) => _SourcePicker(
    selected: selected,
    shielded: shielded,
    transparent: transparent,
    entire: entire,
  );
  if (kAppFormFactor == AppFormFactor.mobile) {
    return showAppMobileSheet<QuantumVaultSource>(
      context: context,
      builder: builder,
    );
  }
  return showDialog<QuantumVaultSource>(
    context: context,
    builder: (c) => Center(child: AppModalCard(child: builder(c))),
  );
}

class _SourcePicker extends StatefulWidget {
  const _SourcePicker({
    required this.selected,
    required this.shielded,
    required this.transparent,
    required this.entire,
  });
  final QuantumVaultSource selected;
  final String shielded, transparent, entire;
  @override
  State<_SourcePicker> createState() => _PickerState();
}

class _PickerState extends State<_SourcePicker> {
  late QuantumVaultSource _value = widget.selected;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l.postQuantumDepositFrom,
          style: AppTypography.headlineSmall.copyWith(
            color: context.colors.text.accent,
          ),
        ),
        const SizedBox(height: 16),
        for (final source in QuantumVaultSource.values)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: MobileRadioCard(
              title: switch (source) {
                QuantumVaultSource.shielded =>
                  '${l.poolShielded}: ${widget.shielded}',
                QuantumVaultSource.transparent =>
                  '${l.poolTransparent}: ${widget.transparent}',
                QuantumVaultSource.entireBalance =>
                  '${l.postQuantumEntireBalance}: ${widget.entire}',
              },
              enabled: source != QuantumVaultSource.entireBalance,
              selected: _value == source,
              onTap: source == QuantumVaultSource.entireBalance
                  ? null
                  : () => setState(() => _value = source),
            ),
          ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: AppButton(
                variant: AppButtonVariant.secondary,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l.commonCancel),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: AppButton(
                onPressed: _value == QuantumVaultSource.entireBalance
                    ? null
                    : () => Navigator.of(context).pop(_value),
                child: Text(l.postQuantumConfirm),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
