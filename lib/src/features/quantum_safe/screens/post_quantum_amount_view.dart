import 'package:flutter/material.dart'
    show TextField, InputDecoration, TextInputType, showDialog;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/network_config.dart';
import '../../../core/formatting/address_display.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/content_overlay_inset.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/address_line_text.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/comma_to_dot_input_formatter.dart';
import '../../../core/widgets/decimal_amount_input_formatter.dart';
import '../../../core/widgets/mobile/mobile_amount_card.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../pay/models/pay_amount_input.dart';
import 'post_quantum_move_page.dart';
import 'quantum_vault_screens.dart'
    show QuantumVaultSource, QuantumVaultStatusLine;

const _mobile = kAppFormFactor == AppFormFactor.mobile;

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
    this.destinationBalance = '',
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
      destinationAddress,
      destinationBalance;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final VoidCallback? onChooseSource, onMax, onContinue;
  final String? status;
  final bool busy;
  @override
  Widget build(BuildContext context) {
    final c = context.colors, l = context.l10n;
    final label = AppTypography.labelLarge.copyWith(
      color: c.text.accent,
      fontWeight: FontWeight.w500,
    );
    final secondary = label.copyWith(color: c.text.secondary);
    final from = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(l.sendFundingSource, style: secondary)),
            if (onChooseSource != null) ...[
              const SizedBox(width: AppSpacing.xxs),
              AppIcon(AppIcons.expand, size: 16, color: c.icon.regular),
            ],
          ],
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(sourceLabel, style: label),
      ],
    );
    final header = _PoolLine(
      icon: sourceIcon,
      onTap: onChooseSource,
      details: from,
      trailing: AppTappable(
        onTap: onMax,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
          child: _mobile
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(l.sendMaxButton, style: secondary),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(availableText, style: label),
                  ],
                )
              : Text(l.swapComposerMaxAmount(availableText), style: label),
        ),
      ),
    );
    final conversion = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(AppIcons.doubleArrowVertical, size: 20, color: c.icon.muted),
        const SizedBox(width: AppSpacing.xxs),
        Flexible(
          child: Text(fiatText.isEmpty ? '—' : fiatText, style: secondary),
        ),
      ],
    );
    final amount = _MoveAmountInput(
      controller: controller,
      focusNode: focusNode,
    );
    return PostQuantumMovePage(
      title: title,
      step: onChooseSource == null ? null : 0,
      onContinue: onContinue,
      children: [
        if (status != null) ...[
          QuantumVaultStatusLine(text: status!, busy: busy),
          const SizedBox(height: AppSpacing.sm),
        ],
        if (_mobile)
          MobileAmountCard(
            header: header,
            amount: amount,
            conversion: conversion,
            minimumHeight: 244,
            radius: AppRadii.xLarge,
            shadows: appSurfaceShadow(c),
          )
        else
          Container(
            padding: const EdgeInsets.symmetric(
              vertical: AppSpacing.md,
              horizontal: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              color: c.background.ground,
              borderRadius: BorderRadius.circular(AppRadii.xLarge),
              boxShadow: appSurfaceShadow(c),
            ),
            child: Column(
              children: [
                header,
                const SizedBox(height: AppSpacing.sm),
                ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 160),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(
                          minHeight: AppSpacing.xl,
                        ),
                        child: Center(child: amount),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      conversion,
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: AppSpacing.sm),
        Container(
          decoration: BoxDecoration(
            color: c.background.ground,
            borderRadius: BorderRadius.circular(AppRadii.large),
            boxShadow: appSurfaceShadow(c),
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: _mobile ? AppSpacing.sm : AppSpacing.s,
          ),
          child: _PoolLine(
            icon: destinationIcon,
            details: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.postQuantumToPool(destinationLabel), style: label),
                if (destinationAddress.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xxs),
                  AddressLineText(
                    AddressLine(
                      address: truncatedLongAddress(destinationAddress),
                      shortAddress: truncatedAddress(destinationAddress),
                    ),
                    style: secondary,
                  ),
                ],
              ],
            ),
            trailing: Text(destinationBalance, style: label),
          ),
        ),
      ],
    );
  }
}

class _PoolLine extends StatelessWidget {
  const _PoolLine({
    required this.icon,
    required this.details,
    required this.trailing,
    this.onTap,
  });
  final String icon;
  final Widget details, trailing;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final leading = Row(
      children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: context.colors.background.neutralSubtleOpacity,
          ),
          child: AppIcon(icon, size: 20, color: context.colors.icon.accent),
        ),
        const SizedBox(width: AppSpacing.s),
        Expanded(child: details),
      ],
    );
    final content = onTap == null
        ? leading
        : AppTappable(onTap: onTap, child: leading);
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 300 ||
            MediaQuery.textScalerOf(context).scale(16) > 18) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              content,
              const SizedBox(height: AppSpacing.xs),
              trailing,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: content),
            const SizedBox(width: AppSpacing.xs),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .45),
              child: trailing,
            ),
          ],
        );
      },
    );
  }
}

/// Leave a gap before the native trailing caret, without adding characters
/// to the editable value, clipboard or selection. Keep IME composition intact.
class VaultAmountController extends TextEditingController {
  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (text.isEmpty ||
        !selection.isCollapsed ||
        selection.extentOffset != text.length ||
        (withComposing && !value.composing.isCollapsed)) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    return TextSpan(
      style: style,
      children: [
        TextSpan(text: text.substring(0, text.length - 1)),
        TextSpan(
          text: text.substring(text.length - 1),
          style: const TextStyle(letterSpacing: AppSpacing.xs),
        ),
      ],
    );
  }
}

class _MoveAmountInput extends StatelessWidget {
  const _MoveAmountInput({required this.controller, this.focusNode});
  final TextEditingController controller;
  final FocusNode? focusNode;
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = AppTypography.displayLarge.copyWith(
      color: c.text.accent,
      fontSize: _mobile ? 36 : null,
      height: _mobile ? 48 / 36 : null,
    );
    final unitStyle = AppTypography.headlineLarge.copyWith(
      color: c.text.accent.withValues(alpha: .5),
      fontSize: _mobile ? 30 : null,
      height: _mobile ? 32 / 30 : null,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final tickerWidth = payAmountInputWidth(
          context: context,
          text: kZcashDefaultCurrencyTicker,
          style: unitStyle,
          minWidth: 0,
          maxWidth: box.maxWidth,
          additionalWidth: 0,
        );
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final desired = payAmountInputWidth(
              context: context,
              text: controller.text,
              style: style,
              maxWidth: box.maxWidth,
              minWidth: 0,
              additionalWidth: AppSpacing.xs + 3,
            );
            final room = box.maxWidth - tickerWidth - AppSpacing.xs;
            final stack =
                room < 56 ||
                (MediaQuery.textScalerOf(context).scale(16) > 16 &&
                    desired > room);
            return Flex(
              direction: stack ? Axis.vertical : Axis.horizontal,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: stack ? desired : desired.clamp(0, room).toDouble(),
                  child: TextField(
                    controller: controller,
                    focusNode: focusNode,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: const [
                      CommaToDotInputFormatter(),
                      DecimalAmountInputFormatter(maxFractionDigits: 8),
                    ],
                    textAlign: TextAlign.start,
                    style: style,
                    cursorColor: c.text.accent,
                    cursorHeight: MediaQuery.textScalerOf(context).scale(48),
                    cursorWidth: 3,
                    cursorRadius: const Radius.circular(AppRadii.full),
                    decoration: InputDecoration.collapsed(
                      hintText: '0',
                      hintStyle: style.copyWith(color: c.text.muted),
                    ),
                  ),
                ),
                SizedBox(
                  width: stack ? 0 : AppSpacing.xs,
                  height: stack ? AppSpacing.xxs : 0,
                ),
                Padding(
                  padding: EdgeInsets.only(
                    top: stack
                        ? 0
                        : _mobile
                        ? 0
                        : 14,
                  ),
                  child: Text(kZcashDefaultCurrencyTicker, style: unitStyle),
                ),
              ],
            );
          },
        );
      },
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
  final picker = _SourcePicker(
    selected: selected,
    shielded: shielded,
    transparent: transparent,
    entire: entire,
  );
  if (_mobile) {
    return showAppMobileSheet<QuantumVaultSource>(
      context: context,
      builder: (_) => picker,
    );
  }
  // The desktop dialog uses the root navigator, outside nested account scopes.
  final container = ProviderScope.containerOf(context, listen: false);
  return showDialog<QuantumVaultSource>(
    context: context,
    barrierColor: context.colors.background.neutralScrim,
    builder: (_) => Padding(
      padding: contentOverlayInsets.value,
      child: Center(
        child: SingleChildScrollView(
          child: AppModalCard(
            child: UncontrolledProviderScope(
              container: container,
              child: picker,
            ),
          ),
        ),
      ),
    ),
  );
}

class _SourcePicker extends ConsumerStatefulWidget {
  const _SourcePicker({
    required this.selected,
    required this.shielded,
    required this.transparent,
    required this.entire,
  });
  final QuantumVaultSource selected;
  final String shielded, transparent, entire;
  @override
  ConsumerState<_SourcePicker> createState() => _PickerState();
}

class _PickerState extends ConsumerState<_SourcePicker> {
  late QuantumVaultSource _value = widget.selected;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    void cancel() => Navigator.of(context).pop();
    final confirm = _value == QuantumVaultSource.entireBalance
        ? null
        : () => Navigator.of(context).pop(_value);
    // A mobile flip can hide holdings while this modal is already open.
    final hidden = ref.watch(privacyModeProvider);
    String balance(String value) =>
        hidden ? '${fixedPrivacyMask()} $kZcashDefaultCurrencyTicker' : value;
    final options = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.xs,
      children: [
        for (final source in QuantumVaultSource.values)
          MobileRadioCard(
            compact: !_mobile,
            title: switch (source) {
              QuantumVaultSource.shielded =>
                '${l.poolShielded}: ${balance(widget.shielded)}',
              QuantumVaultSource.transparent =>
                '${l.poolTransparent}: ${balance(widget.transparent)}',
              QuantumVaultSource.entireBalance =>
                '${l.postQuantumEntireBalance}: ${balance(widget.entire)}',
            },
            iconName: switch (source) {
              QuantumVaultSource.shielded => AppIcons.shieldKeyhole,
              QuantumVaultSource.transparent => AppIcons.transparentBalance,
              QuantumVaultSource.entireBalance => AppIcons.wallet,
            },
            enabled: source != QuantumVaultSource.entireBalance,
            selected: _value == source,
            onTap: source == QuantumVaultSource.entireBalance
                ? null
                : () => setState(() => _value = source),
          ),
      ],
    );
    if (_mobile) {
      return MobileModalScaffold(
        title: l.postQuantumDepositFrom,
        showClose: false,
        onClose: cancel,
        bodyGap: AppSpacing.md,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            options,
            const SizedBox(height: AppSpacing.md),
            AppButton(
              expand: true,
              onPressed: confirm,
              child: Text(l.postQuantumConfirm),
            ),
            const SizedBox(height: AppSpacing.s),
            AppButton(
              expand: true,
              variant: AppButtonVariant.ghost,
              onPressed: cancel,
              child: Text(l.commonCancel),
            ),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: AppSpacing.base,
      children: [
        Text(
          l.postQuantumDepositFrom,
          style: AppTypography.labelLarge.copyWith(
            color: context.colors.text.accent,
          ),
        ),
        options,
        AppModalActions(
          onCancel: cancel,
          actionLabel: l.postQuantumConfirm,
          onAction: confirm,
        ),
      ],
    );
  }
}
