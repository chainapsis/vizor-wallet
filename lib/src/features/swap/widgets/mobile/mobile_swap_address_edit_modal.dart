import '../../../../core/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';

import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/mobile_text_field.dart';
import '../../../address_book/models/address_book_contact.dart';
import '../../../address_book/models/address_book_label_lookup.dart';
import '../../../address_book/models/address_format_validator.dart';
import '../../../address_book/widgets/contact_name_inline.dart';
import '../../models/swap_models.dart';
import '../swap_modal_controls.dart';

/// Mobile address editor — built on [MobileModalScaffold] (the shared
/// `_Modal Type` chrome: title top-left, pinned close top-right, outer
/// pt32/pb24/px16 padding). The body is the input box (with the
/// contacts-then-QR inline icons), a minimum-height feedback row, the
/// description, the remember toggle, and a separate Buttons Stack (full-width
/// `Update` + `Cancel`).
///
/// On mobile, "Remember this address" saves hands-free: the screen auto-names
/// the saved contact with a persona label and assigns a random avatar, so there
/// is deliberately no nickname/avatar form here — the toggle is the whole
/// remember UI.
class MobileSwapAddressEditModal extends StatefulWidget {
  const MobileSwapAddressEditModal({
    required this.state,
    required this.onSubmitted,
    required this.onScan,
    required this.onOpenContacts,
    required this.onCancel,
    this.contacts = const <AddressBookContact>[],
    this.initialAddress,
    this.initialRememberAddress = false,
    super.key,
  });

  final SwapState state;
  final void Function(String value, bool remember) onSubmitted;
  final void Function(String value, bool remember) onScan;
  final void Function(String value, bool remember) onOpenContacts;
  final VoidCallback onCancel;
  final String? initialAddress;
  final bool initialRememberAddress;

  /// Saved contacts; when the entered address matches one, its name is shown
  /// under the field so the user knows the address is correct.
  final Iterable<AddressBookContact> contacts;

  @override
  State<MobileSwapAddressEditModal> createState() =>
      _MobileSwapAddressEditModalState();
}

class _MobileSwapAddressEditModalState
    extends State<MobileSwapAddressEditModal> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  var _rememberAddress = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: _initialAddressText);
    _rememberAddress = widget.initialRememberAddress;
    _focusNode = FocusNode(debugLabel: 'SwapAddressModalField');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant MobileSwapAddressEditModal oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldAddressText =
        oldWidget.initialAddress ?? oldWidget.state.destinationText;
    final nextAddressText = _initialAddressText;
    if (oldAddressText != nextAddressText) {
      _controller.value = TextEditingValue(
        text: nextAddressText,
        selection: TextSelection.collapsed(offset: nextAddressText.length),
      );
    }
    if (oldWidget.initialRememberAddress != widget.initialRememberAddress) {
      _rememberAddress = widget.initialRememberAddress;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _submit() {
    // Guard the keyboard "done"/enter path the same way the primary button is
    // gated, so a malformed address cannot be committed by pressing enter.
    if (!_canSubmit) return;
    widget.onSubmitted(_controller.text.trim(), _rememberAddress);
  }

  String get _initialAddressText =>
      widget.initialAddress ?? widget.state.destinationText;

  void _toggleRemember() {
    setState(() => _rememberAddress = !_rememberAddress);
    unawaited(AppHaptics.selection());
  }

  bool get _canSubmit => _formatError == null;

  String? get _formatError {
    if (_controller.text.trim().isEmpty) return null;
    final (address, chainTicker) = swapAddressToCheck(
      _controller.text,
      fieldChainTicker: widget.state.externalAsset.chainTicker,
    );
    final network = AddressBookNetwork.tryFromChainTicker(chainTicker);
    if (network == null) return null;
    return addressFormatIssue(network, address)?.localizedMessage(context.l10n);
  }

  /// Saved contact matching the entered address on the destination chain.
  AddressBookContact? get _matchedContact {
    if (_controller.text.trim().isEmpty) return null;
    final (address, chainTicker) = swapAddressToCheck(
      _controller.text,
      fieldChainTicker: widget.state.externalAsset.chainTicker,
    );
    final network = AddressBookNetwork.tryFromChainTicker(chainTicker);
    if (network == null) return null;
    return addressBookContactFor(
      contacts: widget.contacts,
      network: network,
      address: address,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final sendsZec = widget.state.direction.sendsZec;
    final asset = widget.state.externalAsset;
    final title = sendsZec
        ? context.l10n.swapAddressRecipientTitle(asset.symbol)
        : context.l10n.commonSymbolRefundAddress(asset.symbol);
    final hint = widget.state.destinationFieldHint(context.l10n);
    final description = sendsZec
        ? context.l10n.swapAddressRecipientDescription(asset.symbol)
        : context.l10n.swapAddressRefundDescription(
            asset.symbol,
            asset.chainLabel,
          );
    final rememberLabel = sendsZec
        ? context.l10n.swapAddressRememberRecipient
        : context.l10n.swapAddressRememberRefund;
    final formatError = _formatError;
    final matchedContact = _matchedContact;

    // MobileModalScaffold supplies the title, the pinned close button and the
    // outer pt32/pb24/px16 padding, so this body owns only its vertical
    // rhythm. _Modal Type body spec: an 8px top inset, the field, 12, a
    // minimum-height feedback row, 12, the description, 16, the remember
    // toggle; then the Buttons Stack 24 below (the field+description+remember
    // group has an 8px bottom inset, then a 16px gap to the buttons), so the
    // only gap beneath Cancel is the scaffold's pb24.
    return MobileModalScaffold(
      key: const ValueKey('swap_address_modal'),
      title: title,
      onClose: widget.onCancel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: AppSpacing.xs),
          MobileTextField(
            fieldKey: const ValueKey('swap_destination_field'),
            controller: _controller,
            focusNode: _focusNode,
            hintText: hint,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            onChanged: (_) => setState(() {}),
            trailing: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwapInlineIconButton(
                    key: const ValueKey('swap_address_contacts_button'),
                    iconName: AppIcons.users,
                    onTap: () => widget.onOpenContacts(
                      _controller.text.trim(),
                      _rememberAddress,
                    ),
                    semanticsLabel: context.l10n.sendOpenContacts,
                    size: AppInputSizing.iconSize,
                  ),
                  const SizedBox(width: 8),
                  SwapInlineIconButton(
                    key: const ValueKey('swap_address_scan_button'),
                    iconName: AppIcons.qr,
                    onTap: () => widget.onScan(
                      _controller.text.trim(),
                      _rememberAddress,
                    ),
                    semanticsLabel: context.l10n.commonScanQrCodeSentenceCase,
                    size: AppInputSizing.iconSize,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Preserve the empty feedback gap; populated feedback grows with
          // its text instead of clipping at larger accessibility sizes.
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: AppSpacing.sm),
            child: formatError != null
                ? Align(
                    alignment: Alignment.centerLeft,
                    heightFactor: 1,
                    child: Text(
                      formatError,
                      key: const ValueKey('swap_destination_format_error'),
                      style: AppTypography.labelLarge.copyWith(
                        color: colors.text.destructive,
                      ),
                    ),
                  )
                : matchedContact == null
                ? null
                : Align(
                    alignment: Alignment.centerLeft,
                    heightFactor: 1,
                    child: ContactNameInline(
                      key: const ValueKey('swap_destination_contact_match'),
                      name: matchedContact.label,
                    ),
                  ),
          ),
          const SizedBox(height: 12),
          Text(
            description,
            style: AppTypography.bodyMedium.copyWith(color: colors.text.accent),
          ),
          const SizedBox(height: 16),
          _AddressRememberToggle(
            selected: _rememberAddress,
            label: rememberLabel,
            onTap: _toggleRemember,
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            key: const ValueKey('swap_address_update_button'),
            expand: true,
            onPressed: _canSubmit ? _submit : null,
            child: Text(context.l10n.commonUpdate),
          ),
          const SizedBox(height: 12),
          AppButton(
            key: const ValueKey('swap_address_cancel_button'),
            variant: AppButtonVariant.ghost,
            expand: true,
            onPressed: widget.onCancel,
            child: Text(context.l10n.commonCancel),
          ),
        ],
      ),
    );
  }
}

class _AddressRememberToggle extends StatelessWidget {
  const _AddressRememberToggle({
    required this.selected,
    required this.label,
    required this.onTap,
  });

  final bool selected;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: const ValueKey('swap_address_remember_toggle'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Row(
          children: [
            Container(
              key: const ValueKey('swap_address_remember_checkbox'),
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? colors.background.inverse : null,
                border: Border.all(
                  color: selected
                      ? colors.border.strong
                      : colors.border.regular,
                  width: 1.5,
                ),
                borderRadius: BorderRadius.circular(AppRadii.xSmall),
              ),
              child: selected
                  ? AppIcon(
                      AppIcons.check,
                      size: 12,
                      color: colors.icon.inverse,
                    )
                  : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodyMedium.copyWith(
                  color: colors.text.secondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
