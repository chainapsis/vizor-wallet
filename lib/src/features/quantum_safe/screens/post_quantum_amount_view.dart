import 'dart:math' as math;

import 'package:flutter/material.dart'
    show TextField, InputDecoration, TextInputType;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/network_config.dart';
import '../../../core/formatting/address_display.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/address_line_text.dart';
import '../../../core/widgets/amount_price_loading_bar.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_loading_icon.dart';
import '../../../core/widgets/app_modal_card.dart';
import '../../../core/widgets/app_tappable.dart';
import '../../../core/widgets/comma_to_dot_input_formatter.dart';
import '../../../core/widgets/decimal_amount_input_formatter.dart';
import '../../../core/widgets/mobile/mobile_amount_card.dart';
import '../../../core/widgets/mobile/mobile_radio_card.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../pay/models/pay_amount_input.dart';
import '../../send/widgets/spendable_wait_breakdown.dart';
import 'post_quantum_move_page.dart';
import 'quantum_vault_screens.dart' show QuantumVaultSource;

const _mobile = kAppFormFactor == AppFormFactor.mobile;

/// `blocked`: only a setting change clears it, so Continue stays off.
enum VaultNoticeKind { invalid, retry, blocked, syncing, checking, capped }

/// One centred line in the amount card's notice slot: an icon, the message,
/// and an optional action on the same line. Copy is kept to one line at the
/// mobile width; larger text wraps and grows the slot.
class VaultAmountNotice extends StatelessWidget {
  const VaultAmountNotice(
    this.message, {
    this.kind = VaultNoticeKind.invalid,
    this.action,
    this.onAction,
    super.key,
  });
  final String message;
  final VaultNoticeKind kind;
  final String? action;
  final VoidCallback? onAction;

  static const _iconSize = _mobile ? 18.0 : 16.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = kind == VaultNoticeKind.invalid
        ? c.text.destructive
        : c.text.secondary;
    final style = AppTypography.bodyMedium.copyWith(color: color);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        switch (kind) {
          VaultNoticeKind.syncing || VaultNoticeKind.checking => AppLoadingIcon(
            size: _iconSize,
            color: c.icon.muted,
          ),
          _ => AppIcon(AppIcons.warningCircle, size: _iconSize, color: color),
        },
        const SizedBox(width: AppSpacing.xs),
        Flexible(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: message),
                if (action != null) ...[
                  const TextSpan(text: ' '),
                  WidgetSpan(
                    alignment: PlaceholderAlignment.baseline,
                    baseline: TextBaseline.alphabetic,
                    child: AppTappable(
                      onTap: onAction,
                      child: Text(
                        action!,
                        style: style.copyWith(
                          fontWeight: FontWeight.w600,
                          color: c.text.accent,
                          decoration: TextDecoration.underline,
                          decorationColor: c.text.accent,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            textAlign: TextAlign.center,
            style: style,
          ),
        ),
      ],
    );
  }
}

/// Holds one notice line in the amount card under the unit switch, empty or
/// not, so a notice coming and going never moves the cards below.
class _NoticeSlot extends StatelessWidget {
  const _NoticeSlot({required this.notice});
  final VaultAmountNotice? notice;

  @override
  Widget build(BuildContext context) {
    final style = AppTypography.bodyMedium;
    final line = MediaQuery.textScalerOf(
      context,
    ).scale(style.fontSize! * style.height!);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: line),
      child: Center(child: notice ?? const SizedBox.shrink()),
    );
  }
}

class PostQuantumAmountView extends StatelessWidget {
  const PostQuantumAmountView({
    required this.title,
    required this.sourceLabel,
    required this.sourceIcon,
    required this.controller,
    required this.fiatText,
    this.priceLoading = false,
    required this.availableText,
    required this.destinationLabel,
    required this.destinationIcon,
    this.destinationAddress = '',
    this.destinationBalance = '',
    this.focusNode,
    this.onChooseSource,
    this.onMax,
    this.onContinue,
    this.wait,
    this.waitLabel,
    this.notice,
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
  final bool priceLoading;
  final VoidCallback? onChooseSource, onMax, onContinue;
  final FundingWait? wait;
  final String? waitLabel;
  final VaultAmountNotice? notice;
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
    final maxButton = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(l.postQuantumAvailable, style: secondary),
              const SizedBox(height: 4),
              Text(availableText, textAlign: TextAlign.end, style: label),
            ],
          ),
        ),
        const SizedBox(width: 8),
        AppTappable(
          onTap: onMax,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: c.text.accent.withValues(alpha: .07),
                borderRadius: BorderRadius.circular(30),
              ),
              child: Text(
                l.sendMaxButton,
                style: AppTypography.labelMedium.copyWith(color: c.text.accent),
              ),
            ),
          ),
        ),
      ],
    );
    final header = _PoolLine(
      icon: sourceIcon,
      onTap: onChooseSource,
      details: from,
      trailing: _mobile ? maxButton : wait?.beside(maxButton) ?? maxButton,
    );
    final conversion = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppIcon(AppIcons.doubleArrowVertical, size: 20, color: c.icon.muted),
        const SizedBox(width: AppSpacing.xxs),
        if (_mobile && priceLoading && fiatText.isEmpty) ...[
          Text(r'$', style: secondary),
          const SizedBox(width: AppSpacing.xxs),
          const AmountPriceLoadingBar(animated: true),
        ] else
          Flexible(
            child: Text(fiatText.isEmpty ? '—' : fiatText, style: secondary),
          ),
      ],
    );
    final amount = _MoveAmountInput(
      controller: controller,
      focusNode: focusNode,
      invalid: notice?.kind == VaultNoticeKind.invalid,
    );
    return PostQuantumMovePage(
      title: title,
      step: onChooseSource == null ? null : 0,
      actionLabel: waitLabel,
      onContinue: waitLabel == null ? onContinue : null,
      children: [
        if (_mobile)
          MobileAmountCard(
            header: wait?.beside(header) ?? header,
            amount: amount,
            conversion: conversion,
            footer: _NoticeSlot(notice: notice),
            // Figma's card with the keyboard down; the notice slot uses the
            // room that card adds over the 244 keyboard-up card.
            minimumHeight: 264,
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
                      // Inside the 160 above, so the card keeps its height.
                      const SizedBox(height: AppSpacing.s),
                      _NoticeSlot(notice: notice),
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

class _MoveAmountInput extends StatelessWidget {
  const _MoveAmountInput({
    required this.controller,
    required this.invalid,
    this.focusNode,
  });
  final bool invalid;

  final TextEditingController controller;
  final FocusNode? focusNode;
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    const cursorWidth = _mobile ? 3.0 : 2.0;
    final style = AppTypography.displayLarge.copyWith(
      color: invalid ? c.text.destructive : c.text.accent,
    );
    final hintStyle = style.copyWith(color: c.text.muted);
    // A centered RenderEditable reserves the caret and its 1px gap and
    // includes trailing letter spacing. The centered hint does neither.
    final hintEnd = cursorWidth + 1 - (style.letterSpacing ?? 0);
    final unitStyle = _mobile
        ? style.copyWith(
            color: c.text.accent.withValues(alpha: .5),
            fontSize: 38,
            height: 40 / 38,
          )
        : AppTypography.displaySmall.copyWith(color: c.text.muted);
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
        // Match Pay's field width and unit spacing on each form factor.
        final room =
            box.maxWidth -
            math.max(_mobile ? 108.0 : 120.0, tickerWidth + AppSpacing.xs);
        final maxWidth = math.min(box.maxWidth, _mobile ? 220.0 : 190.0);
        const minWidth = _mobile ? 56.0 : 30.0;
        return ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final desired = payAmountInputWidth(
              context: context,
              text: controller.text,
              style: style,
              maxWidth: maxWidth,
              minWidth: math.min(minWidth, maxWidth),
              additionalWidth: _mobile ? AppSpacing.sm : 3,
            );
            final stack =
                room < minWidth ||
                (MediaQuery.textScalerOf(context).scale(16) > 16 &&
                    desired > room);
            final baseline = !_mobile && !stack;
            return Flex(
              direction: stack ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: baseline
                  ? CrossAxisAlignment.baseline
                  : CrossAxisAlignment.center,
              textBaseline: baseline ? TextBaseline.alphabetic : null,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: stack ? desired : math.min(desired, room),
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
                    textAlign: _mobile ? TextAlign.center : TextAlign.start,
                    style: style,
                    cursorColor: c.text.accent,
                    cursorWidth: cursorWidth,
                    cursorRadius: _mobile
                        ? const Radius.circular(AppRadii.full)
                        : null,
                    decoration: InputDecoration.collapsed(
                      hintText: _mobile ? null : '0',
                      hintStyle: hintStyle,
                      hint: _mobile
                          ? Padding(
                              padding: EdgeInsetsDirectional.only(end: hintEnd),
                              child: Text(
                                '0',
                                textAlign: TextAlign.center,
                                style: hintStyle,
                              ),
                            )
                          : null,
                    ),
                  ),
                ),
                SizedBox(
                  width: stack ? 0 : AppSpacing.xs,
                  height: stack ? AppSpacing.xxs : 0,
                ),
                Text(
                  kZcashDefaultCurrencyTicker,
                  style: unitStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            );
          },
        );
      },
    );
  }
}

typedef WatchDepositBalances =
    ({String shielded, String transparent}) Function(WidgetRef ref);

Future<QuantumVaultSource?> choosePostQuantumSource(
  BuildContext context, {
  required QuantumVaultSource selected,
  required WatchDepositBalances watchBalances,
}) {
  final picker = _SourcePicker(
    selected: selected,
    watchBalances: watchBalances,
  );
  if (_mobile) {
    return showAppMobileSheet<QuantumVaultSource>(
      context: context,
      builder: (_) => picker,
    );
  }
  // The desktop dialog uses the root navigator, outside nested account scopes.
  final container = ProviderScope.containerOf(context, listen: false);
  return showPostQuantumMoveDialog<QuantumVaultSource>(
    context: context,
    builder: (_) => AppModalCard(
      child: UncontrolledProviderScope(container: container, child: picker),
    ),
  );
}

class _SourcePicker extends ConsumerStatefulWidget {
  const _SourcePicker({required this.selected, required this.watchBalances});
  final QuantumVaultSource selected;
  final WatchDepositBalances watchBalances;
  @override
  ConsumerState<_SourcePicker> createState() => _PickerState();
}

class _PickerState extends ConsumerState<_SourcePicker> {
  late QuantumVaultSource _value = widget.selected;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    void cancel() => Navigator.of(context).pop();
    void confirm() => Navigator.of(context).pop(_value);
    // A mobile flip can hide holdings while this modal is already open.
    final hidden = ref.watch(privacyModeProvider);
    final balances = widget.watchBalances(ref);
    String balance(String value) =>
        '${hidden ? fixedPrivacyMask() : value} $kZcashDefaultCurrencyTicker';
    final options = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.xs,
      children: [
        for (final source in QuantumVaultSource.values)
          MobileRadioCard(
            compact: !_mobile,
            title: switch (source) {
              QuantumVaultSource.shielded =>
                '${l.poolShielded}: ${balance(balances.shielded)}',
              QuantumVaultSource.transparent =>
                '${l.poolTransparent}: ${balance(balances.transparent)}',
            },
            iconName: switch (source) {
              QuantumVaultSource.shielded => AppIcons.shieldKeyhole,
              QuantumVaultSource.transparent => AppIcons.transparentBalance,
            },
            selected: _value == source,
            onTap: () => setState(() => _value = source),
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
