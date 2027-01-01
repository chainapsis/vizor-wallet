import '../../../core/l10n/l10n.dart';
import 'package:flutter/material.dart' show InputDecoration, TextField;
import 'package:flutter/widgets.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/comma_to_dot_input_formatter.dart';
import '../../../core/widgets/decimal_amount_input_formatter.dart';
import '../../address_book/widgets/contact_name_inline.dart';
import '../../../core/formatting/address_display.dart';
import '../models/swap_fiat_amount.dart';
import '../models/swap_models.dart';
import '../models/swap_token_amount_formatting.dart';
import 'one_time_address_label.dart';
import 'swap_asset_icon.dart';
import 'swap_quote_error_text.dart';
import 'swap_skeleton_bar.dart';
import 'swap_confidential_ui.dart';

class SwapComposerPanel extends StatefulWidget {
  const SwapComposerPanel({
    required this.state,
    this.width = 396,
    required this.onAmountChanged,
    required this.onAmountFiatChanged,
    required this.onReceiveAmountChanged,
    required this.onReceiveAmountFiatChanged,
    required this.onToggleFiatInputMode,
    required this.onToggleDirection,
    required this.onOpenExternalAssetPicker,
    required this.onOpenDestinationAddress,
    required this.onOpenSlippageSettings,
    required this.onUseMaxZecAmount,
    required this.assetSelectorOpen,
    required this.slippageSettingsOpen,
    this.rateText,
    this.confidentialReveal = 0,
    this.receiveAmountPlaceholder,
    this.receiveAmountMetaText,
    this.amountFocusNode,
    this.settingsControl,
    required this.zecAvailableText,
    required this.zecAvailableZatoshi,
    this.destinationContactName,
    this.oneTimeZecAddress = false,
    this.preparingOneTimeAddress = false,
    this.balanceMessage,
    this.waitDetails,
    this.waitingForFunds = false,
    this.onViewSwaps,
    super.key,
  });

  final SwapState state;

  /// Whether the swap's ZEC side uses a one-time address, shown in the empty
  /// address slot of the ZEC card: the payout when receiving ZEC, the refund
  /// when sending it.
  final bool oneTimeZecAddress;

  /// Whether the one-time payout address is still being checked, shown in
  /// the same slot while receiving ZEC.
  final bool preparingOneTimeAddress;

  /// Why the ZEC amount can't be funded, shown where quote errors go.
  final String? balanceMessage;
  final Widget? waitDetails;
  final bool waitingForFunds;

  /// Opens Activity from a quote error about swaps holding every address.
  final VoidCallback? onViewSwaps;

  /// Address-book label for the current destination address, shown in the
  /// address chip instead of the truncated address when set.
  final String? destinationContactName;

  /// Panel width — 396 on the desktop pane; mobile callers can pass their
  /// content width.
  final double width;
  final ValueChanged<String> onAmountChanged;
  final ValueChanged<String> onAmountFiatChanged;
  final ValueChanged<String> onReceiveAmountChanged;
  final ValueChanged<String> onReceiveAmountFiatChanged;
  final ValueChanged<SwapAmountInputSide> onToggleFiatInputMode;
  final VoidCallback onToggleDirection;
  final VoidCallback onOpenExternalAssetPicker;
  final VoidCallback onOpenDestinationAddress;
  final VoidCallback onOpenSlippageSettings;
  final VoidCallback onUseMaxZecAmount;
  final bool assetSelectorOpen;
  final bool slippageSettingsOpen;

  /// Optional presentation slots used by the confidential-swap prototype.
  /// [rateText] replaces the rate estimate while no quote exists.
  final String? rateText;

  /// From the screen's [SwapConfidentialRevealCounter]: each rise plays the
  /// seam flip and lands the mark once.
  final int confidentialReveal;
  final String? receiveAmountPlaceholder;
  final String? receiveAmountMetaText;
  final FocusNode? amountFocusNode;
  final Widget? settingsControl;
  final String zecAvailableText;
  final BigInt zecAvailableZatoshi;

  @override
  State<SwapComposerPanel> createState() => _SwapComposerPanelState();
}

class _SwapComposerPanelState extends State<SwapComposerPanel> {
  late final TextEditingController _amountController;
  late final TextEditingController _receiveAmountController;
  late final FocusNode _amountFocusNode;
  late final FocusNode _receiveAmountFocusNode;

  @override
  void initState() {
    super.initState();
    _amountController = TextEditingController(
      text: _payInputText(widget.state),
    );
    _receiveAmountController = TextEditingController(
      text: _receiveInputText(widget.state),
    );
    _amountFocusNode =
        widget.amountFocusNode ?? FocusNode(debugLabel: 'SwapPayAmount');
    _receiveAmountFocusNode = FocusNode(debugLabel: 'SwapReceiveAmount');
    _amountFocusNode.addListener(_handleAmountFocusChanged);
    _receiveAmountFocusNode.addListener(_handleAmountFocusChanged);
  }

  @override
  void didUpdateWidget(covariant SwapComposerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncController(_amountController, _payInputText(widget.state));
    _syncController(_receiveAmountController, _receiveInputText(widget.state));
  }

  @override
  void dispose() {
    _amountController.dispose();
    _receiveAmountController.dispose();
    _amountFocusNode.removeListener(_handleAmountFocusChanged);
    _receiveAmountFocusNode.removeListener(_handleAmountFocusChanged);
    if (widget.amountFocusNode == null) _amountFocusNode.dispose();
    _receiveAmountFocusNode.dispose();
    super.dispose();
  }

  void _handleAmountFocusChanged() => setState(() {});

  void _syncController(TextEditingController controller, String value) {
    if (controller.text == value) return;
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  String _payInputText(SwapState state) {
    return state.amountInputMode == SwapAmountInputMode.fiat
        ? state.amountFiatText
        : state.amountText;
  }

  String _receiveInputText(SwapState state) {
    return state.receiveAmountInputMode == SwapAmountInputMode.fiat
        ? state.receiveFiatText
        : state.receiveAmountText;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final sendsZec = state.direction.sendsZec;
    final payInputIsFiat = state.amountInputMode == SwapAmountInputMode.fiat;
    final receiveInputIsFiat =
        state.receiveAmountInputMode == SwapAmountInputMode.fiat;
    final targetDirection = state.direction.toggled;
    final rateText = groupSwapRateText(
      widget.rateText ?? _rateTextForState(context.l10n, state),
    );
    final quoteError =
        state.quoteAmountPrecisionError(context.l10n) ??
        state.externalAssetSupportError(context.l10n) ??
        widget.balanceMessage ??
        state.quoteError?.text(context.l10n);
    final zecAmountOverAvailable = _zecAmountOverAvailable(
      state,
      widget.zecAvailableZatoshi,
    );

    final payActive =
        _amountFocusNode.hasFocus ||
        (!_receiveAmountFocusNode.hasFocus && state.quoteMode.usesInputAmount);
    final receiveActive =
        _receiveAmountFocusNode.hasFocus ||
        (!_amountFocusNode.hasFocus &&
            state.quoteMode == SwapQuoteMode.exactOutput);
    final ticket = _SwapTicketShell(
      key: const ValueKey('swap_compact_ticket'),
      confidentialReveal: widget.confidentialReveal,
      confidential: widget.state.confidential,
      payCard: _SwapAmountCard(
        label: context.l10n.commonYouPay,
        active: payActive,
        amount: _SwapAmountInput(
          key: const ValueKey('swap_amount_field'),
          loading:
              state.priceLoading &&
              swapAmountEstimateMissing(state, SwapAmountInputSide.pay),
          controller: _amountController,
          focusNode: _amountFocusNode,
          onChanged: payInputIsFiat
              ? widget.onAmountFiatChanged
              : widget.onAmountChanged,
          hintText: swapAmountEstimateMissing(state, SwapAmountInputSide.pay)
              ? '--' // l10n-ignore: placeholder glyph
              : payInputIsFiat
              ? '0.00'
              : '0',
          prefixText: payInputIsFiat ? r'$' : null,
          maxFractionDigits: payInputIsFiat
              ? 2
              : state.direction.fromAsset(state.externalAsset).decimals,
        ),
        asset: sendsZec
            ? const _TokenPill(
                asset: SwapAsset.zec,
                label: 'Zcash', // l10n-ignore: product name
              )
            : _ExternalAssetButton(
                selected: state.externalAsset,
                open: widget.assetSelectorOpen,
                onTap: widget.onOpenExternalAssetPicker,
              ),
        titleTrailing: sendsZec
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: _MaxAmountTrigger(
                      availableText: widget.zecAvailableText,
                      loading: state.maxAmountLoading,
                      errorText: state.maxAmountError?.text(context.l10n),
                      balanceExceeded:
                          zecAmountOverAvailable && !widget.waitingForFunds,
                      onTap: widget.onUseMaxZecAmount,
                    ),
                  ),
                  if (widget.waitDetails != null) widget.waitDetails!,
                ],
              )
            : null,
        footer: sendsZec
            ? _SwapCardFooter(
                leading: _SwapFiatValueText(
                  loading: state.priceLoading,
                  text: swapAmountMetaText(state, SwapAmountInputSide.pay),
                  showModeIcon: payActive,
                  active: payInputIsFiat,
                  emphasized: true,
                  onTap: () =>
                      widget.onToggleFiatInputMode(SwapAmountInputSide.pay),
                ),
                trailing: widget.oneTimeZecAddress
                    ? const OneTimeAddressSlot(
                        role: OneTimeAddressRole.refund,
                        height: 32,
                        fontWeight: FontWeight.w600,
                      )
                    : null,
              )
            : _SwapCardFooter(
                leading: _SwapFiatValueText(
                  loading: state.priceLoading,
                  text: swapAmountMetaText(state, SwapAmountInputSide.pay),
                  showModeIcon: payActive,
                  active: payInputIsFiat,
                  emphasized: true,
                  onTap: () =>
                      widget.onToggleFiatInputMode(SwapAmountInputSide.pay),
                ),
                trailing: _AddressTrigger(
                  value: state.destinationText,
                  contactName: widget.destinationContactName,
                  emptyText: context.l10n.swapComposerAddRefundAddressEllipsis,
                  onTap: widget.onOpenDestinationAddress,
                ),
              ),
      ),
      receiveCard: _SwapAmountCard(
        label: context.l10n.swapComposerYouReceive,
        active: receiveActive,
        amount: _SwapAmountInput(
          key: const ValueKey('swap_receive_amount_field'),
          loading:
              state.priceLoading &&
              swapAmountEstimateMissing(state, SwapAmountInputSide.receive),
          controller: _receiveAmountController,
          focusNode: _receiveAmountFocusNode,
          onChanged: receiveInputIsFiat
              ? widget.onReceiveAmountFiatChanged
              : widget.onReceiveAmountChanged,
          hintText:
              widget.receiveAmountPlaceholder ??
              (swapAmountEstimateMissing(state, SwapAmountInputSide.receive)
                  ? '--' // l10n-ignore: placeholder glyph
                  : receiveInputIsFiat
                  ? '0.00'
                  : '0'),
          prefixText: receiveInputIsFiat ? r'$' : null,
          maxFractionDigits: receiveInputIsFiat
              ? 2
              : state.direction.toAsset(state.externalAsset).decimals,
        ),
        asset: sendsZec
            ? _ExternalAssetButton(
                selected: state.externalAsset,
                open: widget.assetSelectorOpen,
                onTap: widget.onOpenExternalAssetPicker,
              )
            : const _TokenPill(
                asset: SwapAsset.zec,
                label: 'Zcash', // l10n-ignore: product name
              ),
        footer: sendsZec
            ? _SwapCardFooter(
                leading: _SwapFiatValueText(
                  loading: state.priceLoading,
                  text:
                      widget.receiveAmountMetaText ??
                      swapAmountMetaText(state, SwapAmountInputSide.receive),
                  showModeIcon: receiveActive,
                  active: receiveInputIsFiat,
                  onTap: () =>
                      widget.onToggleFiatInputMode(SwapAmountInputSide.receive),
                ),
                trailing: _AddressTrigger(
                  value: state.destinationText,
                  contactName: widget.destinationContactName,
                  emptyText:
                      context.l10n.swapComposerAddRecipientAddressEllipsis,
                  onTap: widget.onOpenDestinationAddress,
                ),
              )
            : _SwapCardFooter(
                leading: _SwapFiatValueText(
                  loading: state.priceLoading,
                  text:
                      widget.receiveAmountMetaText ??
                      swapAmountMetaText(state, SwapAmountInputSide.receive),
                  showModeIcon: receiveActive,
                  active: receiveInputIsFiat,
                  onTap: () =>
                      widget.onToggleFiatInputMode(SwapAmountInputSide.receive),
                ),
                trailing: widget.oneTimeZecAddress
                    ? OneTimeAddressSlot(
                        role: OneTimeAddressRole.payout,
                        height: 32,
                        preparing: widget.preparingOneTimeAddress,
                        fontWeight: FontWeight.w600,
                      )
                    : null,
              ),
      ),
      targetDirection: targetDirection,
      onToggleDirection: widget.onToggleDirection,
    );

    return Center(
      child: SizedBox(
        width: widget.width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ticket,
            const SizedBox(height: AppSpacing.sm),
            _SwapTicketFooter(
              rateText: rateText,
              rateLoading: state.priceLoading && widget.rateText == null,
              slippageBps: state.slippageBps,
              confidential: state.confidential,
              confidentialReveal: widget.confidentialReveal,
              settingsOpen: widget.slippageSettingsOpen,
              settingsEnabled: !state.quoteLoading,
              onSettingsTap: widget.onOpenSlippageSettings,
              settingsControl: widget.settingsControl,
            ),
            if (quoteError != null) ...[
              const SizedBox(height: AppSpacing.xs),
              SwapQuoteErrorText(
                message: quoteError,
                textKey: const ValueKey('swap_quote_error_message'),
                maxLines: quoteError == widget.balanceMessage ? null : 2,
                action: switch (widget.onViewSwaps) {
                  final onViewSwaps? => swapQuoteErrorAction(
                    context.l10n,
                    state.quoteError,
                    shown: quoteError,
                    onViewSwaps: onViewSwaps,
                  ),
                  null => null,
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SwapTicketFooter extends StatelessWidget {
  const _SwapTicketFooter({
    required this.rateText,
    required this.rateLoading,
    required this.slippageBps,
    required this.confidential,
    required this.confidentialReveal,
    required this.settingsOpen,
    required this.settingsEnabled,
    required this.onSettingsTap,
    this.settingsControl,
  });

  final String rateText;
  final bool rateLoading;
  final int slippageBps;
  final bool confidential;
  final int confidentialReveal;
  final bool settingsOpen;
  final bool settingsEnabled;
  final VoidCallback onSettingsTap;
  final Widget? settingsControl;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('swap_settings_row'),
      height: 32,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: _SwapRateInline(rateText: rateText, loading: rateLoading),
          ),
          const SizedBox(width: 8),
          settingsControl ??
              _SlippageControl(
                label: formatSwapSlippage(slippageBps),
                confidential: confidential,
                confidentialReveal: confidentialReveal,
                selected: settingsOpen,
                enabled: settingsEnabled,
                onTap: onSettingsTap,
              ),
        ],
      ),
    );
  }
}

class _SwapRateInline extends StatelessWidget {
  const _SwapRateInline({required this.rateText, required this.loading});

  final String rateText;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      key: const ValueKey('swap_rate_line'),
      children: [
        AppIcon(
          AppIcons.swapArrows,
          size: 20,
          color: colors.icon.muted.withValues(alpha: 0.45),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: loading
              ? const Align(
                  alignment: Alignment.centerLeft,
                  child: SwapSkeletonBar(
                    key: ValueKey('swap_rate_skeleton'),
                    width: 120,
                  ),
                )
              : Text(
                  rateText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.w400,
                    color: colors.text.secondary,
                  ),
                ),
        ),
      ],
    );
  }
}

class _SwapTicketShell extends StatelessWidget {
  const _SwapTicketShell({
    required this.payCard,
    required this.receiveCard,
    required this.targetDirection,
    required this.onToggleDirection,
    required this.confidentialReveal,
    required this.confidential,
    super.key,
  });

  final int confidentialReveal;
  final bool confidential;
  final Widget payCard;
  final Widget receiveCard;
  final SwapDirection targetDirection;
  final VoidCallback onToggleDirection;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      height: 336,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(28),
        boxShadow: appSurfaceShadow(colors),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Column(children: [payCard, const SizedBox(height: 16), receiveCard]),
          Positioned(
            top: 147,
            left: 0,
            right: 0,
            child: Center(
              child: SwapConfidentialSeamReveal(
                reveal: confidentialReveal,
                on: confidential,
                size: 40,
                radius: 12,
                child: _SwapDirectionButton(
                  key: ValueKey('swap_direction_${targetDirection.name}'),
                  onTap: onToggleDirection,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SwapAmountCard extends StatelessWidget {
  const _SwapAmountCard({
    required this.label,
    required this.active,
    required this.amount,
    required this.asset,
    required this.footer,
    this.titleTrailing,
  });

  final String label;
  final bool active;
  final Widget amount;
  final Widget asset;
  final Widget footer;
  final Widget? titleTrailing;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AnimatedContainer(
      height: 156,
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 16),
      decoration: BoxDecoration(
        color: active ? colors.background.base : null,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 32,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.muted,
                    ),
                  ),
                ),
                if (titleTrailing != null) ...[
                  const SizedBox(width: 8),
                  titleTrailing!,
                ],
              ],
            ),
          ),
          SizedBox(
            height: 60,
            child: Row(
              children: [
                Expanded(child: amount),
                const SizedBox(width: 8),
                asset,
              ],
            ),
          ),
          footer,
        ],
      ),
    );
  }
}

class _SwapAmountInput extends StatelessWidget {
  const _SwapAmountInput({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    required this.hintText,
    required this.maxFractionDigits,
    this.prefixText,
    this.loading = false,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final String hintText;
  final String? prefixText;
  final int maxFractionDigits;

  /// Shows a skeleton over the empty field; typing in it still works.
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final valueStyle = appSerifDisplayStyle(color: colors.text.accent);
    return Row(
      children: [
        if (prefixText != null) ...[
          // The fiat '$' prefix renders one step larger than the 32px amount
          // (YoungSerif-Regular 36/44, letter-spacing -0.72) in the secondary
          // text color, while the digits stay accent.
          Text(
            prefixText!,
            style: valueStyle.copyWith(
              fontSize: 36,
              height: 44 / 36,
              letterSpacing: -0.72,
              color: colors.text.secondary,
            ),
          ),
          const SizedBox(width: 4),
        ],
        Expanded(
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              TextField(
                controller: controller,
                focusNode: focusNode,
                onChanged: onChanged,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  // The decimal-pad key follows the device locale, so map a
                  // comma to the period the validator below expects.
                  const CommaToDotInputFormatter(),
                  DecimalAmountInputFormatter(
                    maxFractionDigits: maxFractionDigits,
                  ),
                ],
                style: valueStyle,
                cursorColor: colors.text.accent,
                decoration: InputDecoration.collapsed(
                  hintText: loading ? '' : hintText,
                  hintStyle: valueStyle.copyWith(color: colors.text.disabled),
                ),
              ),
              if (loading)
                const IgnorePointer(
                  child: SwapSkeletonBar(width: 96, height: 20),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SwapCardFooter extends StatelessWidget {
  const _SwapCardFooter({required this.leading, this.trailing});

  final Widget leading;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 32,
      child: Row(
        children: [
          Expanded(child: leading),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}

class _SwapFiatValueText extends StatelessWidget {
  const _SwapFiatValueText({
    required this.text,
    this.loading = false,
    this.showModeIcon = false,
    this.active = false,
    this.emphasized = false,
    this.onTap,
  });

  final String text;

  /// Shows a skeleton where [text] has `--`.
  final bool loading;
  final bool showModeIcon;
  final bool active;
  final bool emphasized;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final unknown = loading && text.endsWith('--');
    final content = Align(
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showModeIcon) ...[
            AppIcon(
              AppIcons.doubleArrowVertical,
              key: const ValueKey('swap_fiat_value_mode_icon'),
              size: 16,
              color: active ? colors.icon.brandCrimson : colors.icon.muted,
            ),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              unknown ? text.replaceFirst('--', '') : text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.labelLarge.copyWith(
                fontWeight: emphasized ? FontWeight.w600 : FontWeight.w400,
                color: colors.text.secondary,
              ),
            ),
          ),
          if (unknown) ...[
            const SizedBox(width: AppSpacing.xxs),
            const SwapSkeletonBar(width: 48),
          ],
        ],
      ),
    );
    if (onTap == null || !showModeIcon) return content;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: content,
      ),
    );
  }
}

class _AddressTrigger extends StatelessWidget {
  const _AddressTrigger({
    required this.value,
    required this.emptyText,
    required this.onTap,
    this.contactName,
  });

  final String value;
  final String emptyText;
  final VoidCallback onTap;

  /// Saved-contact label for [value]; when set, the chip shows the name
  /// (with the matched-contact user icon) instead of the truncated address.
  final String? contactName;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final trimmed = value.trim();
    final hasValue = trimmed.isNotEmpty;
    final name = contactName?.trim();
    final hasContact = hasValue && name != null && name.isNotEmpty;
    final textStyle = AppTypography.labelLarge.copyWith(
      fontWeight: FontWeight.w600,
      color: colors.text.accent,
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: const ValueKey('swap_address_summary'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          // Wide enough for the full 'Add recipient address...' empty label;
          // the footer's Expanded leading absorbs the difference.
          constraints: const BoxConstraints(maxWidth: 240),
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: hasContact
              ? ContactNameInline(
                  name: name,
                  textStyle: textStyle,
                  key: const ValueKey('swap_destination_value'),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(
                      AppIcons.wallet,
                      size: 20,
                      color: colors.icon.regular,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        hasValue ? truncatedAddress(trimmed) : emptyText,
                        key: const ValueKey('swap_destination_value'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textStyle,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _MaxAmountTrigger extends StatelessWidget {
  const _MaxAmountTrigger({
    required this.availableText,
    required this.loading,
    required this.errorText,
    required this.balanceExceeded,
    required this.onTap,
  });

  final String availableText;
  final bool loading;
  final String? errorText;
  final bool balanceExceeded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hasError = errorText != null || balanceExceeded;
    final label =
        errorText ?? context.l10n.swapComposerMaxAmount(availableText);
    return MouseRegion(
      cursor: loading ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: GestureDetector(
        key: const ValueKey('swap_max_amount_button'),
        behavior: HitTestBehavior.opaque,
        onTap: loading ? null : onTap,
        child: Container(
          key: const ValueKey('swap_available_balance'),
          constraints: const BoxConstraints(maxWidth: 160),
          height: 32,
          alignment: Alignment.centerRight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.w400,
                    color: hasError
                        ? colors.text.destructive
                        : colors.text.accent,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _rateTextForState(AppLocalizations l10n, SwapState state) {
  final quote = state.quote;
  if (quote != null) return swapDetailValueText(l10n, quote.rateText);

  final externalPerZec = state.indicativeRate;
  if (externalPerZec == null) return '--'; // l10n-ignore: placeholder glyph
  return swapZecRateText(state.externalAsset, externalPerZec);
}

bool _zecAmountOverAvailable(SwapState state, BigInt availableZatoshi) {
  if (!state.direction.sendsZec) return false;
  final amount = parseZecAmount(state.amountText);
  if (amount == null || amount <= BigInt.zero) return false;
  return amount >= availableZatoshi;
}

class _SwapDirectionButton extends StatelessWidget {
  const _SwapDirectionButton({required this.onTap, super.key});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: colors.background.inverse,
            borderRadius: BorderRadius.circular(12),
          ),
          child: AppIcon(
            AppIcons.swapArrows,
            size: 20,
            color: colors.icon.inverse,
          ),
        ),
      ),
    );
  }
}

class _ExternalAssetButton extends StatelessWidget {
  const _ExternalAssetButton({
    required this.selected,
    required this.open,
    required this.onTap,
  });

  final SwapAsset selected;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: const ValueKey('swap_external_asset_selector'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: _TokenPill(
          asset: selected,
          label: selected.chainLabel,
          open: open,
          showChainBadge: true,
          showChevron: true,
        ),
      ),
    );
  }
}

class _TokenPill extends StatelessWidget {
  const _TokenPill({
    required this.asset,
    this.label,
    this.open = false,
    this.showChainBadge = false,
    this.showChevron = false,
  });

  final SwapAsset asset;
  final String? label;
  final bool open;
  final bool showChainBadge;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      constraints: BoxConstraints(maxWidth: showChevron ? 140 : 116),
      height: 32,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwapAssetIcon(
            asset: asset,
            selected: true,
            size: 32,
            showChainBadge: showChainBadge,
          ),
          const SizedBox(width: 12),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 72),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  asset.symbol,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.text.accent,
                  ),
                ),
                if (label != null)
                  Text(
                    label!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.labelLarge.copyWith(
                      fontWeight: FontWeight.w400,
                      color: colors.text.secondary,
                    ),
                  ),
              ],
            ),
          ),
          if (showChevron) ...[
            const SizedBox(width: 8),
            AppIcon(
              open ? AppIcons.arrowUpward : AppIcons.expand,
              size: 16,
              color: colors.icon.regular,
            ),
          ],
        ],
      ),
    );
  }
}

class _SlippageControl extends StatelessWidget {
  const _SlippageControl({
    required this.label,
    required this.confidential,
    required this.confidentialReveal,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;

  /// Marks the button while the confidential route is set inside it.
  final bool confidential;
  final int confidentialReveal;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        key: const ValueKey('swap_settings_button'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: Container(
          height: 24,
          alignment: Alignment.center,
          padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
          decoration: BoxDecoration(
            color: selected
                ? colors.state.selectedOpacity
                : colors.background.ground.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwapConfidentialIcon(
                on: confidential,
                alpha: enabled ? 1 : 0.45,
                reveal: confidentialReveal,
                labeled: confidential,
              ),
              const SizedBox(width: AppSpacing.xxs),
              Text(
                label,
                style: AppTypography.labelLarge.copyWith(
                  fontWeight: FontWeight.w400,
                  color: colors.text.secondary.withValues(
                    alpha: enabled ? 1 : 0.45,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              AppIcon(
                AppIcons.cog,
                size: 16,
                color: colors.icon.muted.withValues(alpha: enabled ? 1 : 0.45),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
