import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import '../../../providers/quantum_safe_discovery_provider.dart';
import '../../quantum_safe/quantum_safe_hardware.dart';
import '../../../providers/post_quantum_activation_provider.dart';
import '../models/send_funding.dart';
import '../models/payment_request_check_issue.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
import '../../../../main.dart' show log;
import '../../../core/config/network_config.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_layout.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/amount_price_loading_bar.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/app_profile_picture.dart';
import '../../../core/widgets/comma_to_dot_input_formatter.dart';
import '../../../core/widgets/decimal_amount_input_formatter.dart';
import '../../../core/widgets/app_text_field.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/zcash/spendable_wait.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/payment_request_flow_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/spendable_wait_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/wallet_provider.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../quantum_safe/post_quantum_native.dart' as rust_sync;
import '../../address_book/models/address_book_contact.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../address_book/widgets/address_book_contact_picker_modal.dart';
import '../../migration/models/pool_crossing.dart';
import '../../migration/providers/ironwood_migration_announcement_provider.dart';
import '../../migration/providers/pool_migration_provider.dart';
import '../models/send_prefill_args.dart';
import '../models/send_scan_result.dart';
import '../services/note_consolidation_service.dart';
import '../services/send_amount_conversion.dart';
import '../services/send_flow.dart';
import '../services/send_proving_key_warmup.dart';
import '../services/sendable_now.dart';
import '../widgets/consolidate_notes_dialog.dart';
import '../widgets/send_recipient_input_formatter.dart';
import '../widgets/send_recipient_resolver.dart';
import '../widgets/transparent_inputs_option.dart';
import '../models/send_recipient_target.dart';
import '../widgets/send_review_layout.dart' show SendReviewContactRecipient;
import '../widgets/spendable_wait_breakdown.dart';

final sendWalletDbPathProvider = Provider<Future<String> Function()>((ref) {
  return getWalletDbPath;
});

class SendScreen extends ConsumerStatefulWidget {
  const SendScreen({super.key, this.prefill});

  final SendPrefillArgs? prefill;

  @override
  ConsumerState<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends ConsumerState<SendScreen> {
  SendPrefillArgs? _retainedPrefill;

  @override
  void initState() {
    super.initState();
    _retainedPrefill = widget.prefill;
    try {
      ref.read(sendProvingKeyWarmupProvider).call();
    } catch (error) {
      log('Send: Orchard proving-key warmup failed to start: $error');
    }
  }

  @override
  void didUpdateWidget(covariant SendScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final prefill = widget.prefill;
    if (prefill != null) {
      _retainedPrefill = prefill;
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefill = widget.prefill ?? _retainedPrefill;
    final walletAsync = ref.watch(walletProvider);
    final accountState = ref.watch(accountProvider).value;
    final activeAccountUuid = accountState?.activeAccountUuid;
    final sync = ref.watch(
      syncProvider.select(
        (value) =>
            (value.value ?? SyncState()).scopedToAccount(activeAccountUuid),
      ),
    );
    final migrationCta = ref.watch(ironwoodHomeMigrationCtaProvider).value;
    final migrationInProgress =
        migrationCta?.mode == IronwoodHomeMigrationCtaMode.resume;
    final spendableBalance = migrationInProgress
        ? sync.ironwoodBalance
        : sync.spendableBalance;
    final displaySpendableBalance = migrationInProgress
        ? sync.displayIronwoodBalance
        : sync.displaySpendableBalance;
    final isUsingCompletedSpendableSnapshot =
        sync.isUsingCompletedSpendableSnapshot;

    return _SendComposeBody(
      key: ValueKey('$activeAccountUuid:${prefill?.fingerprint ?? ''}'),
      walletAsync: walletAsync,
      activeAccountUuid: activeAccountUuid,
      spendableBalance: spendableBalance,
      displaySpendableBalance: displaySpendableBalance,
      poolBalances: ref.watch(postQuantumActiveProvider)
          ? (sync.displayIronwoodBalance, sync.displayQuantumSafeBalance)
          : null,
      hasDisplayBalance: sync.hasDisplayBalance,
      spendableAfterKeySwitch: PoolCrossing.spendableAfterKeySwitch(sync),
      isUsingCompletedSpendableSnapshot: isUsingCompletedSpendableSnapshot,
      prefill: prefill,
    );
  }
}

class _SendComposeBody extends ConsumerStatefulWidget {
  const _SendComposeBody({
    super.key,
    required this.walletAsync,
    required this.activeAccountUuid,
    required this.spendableBalance,
    required this.displaySpendableBalance,
    required this.poolBalances,
    required this.hasDisplayBalance,
    required this.spendableAfterKeySwitch,
    required this.isUsingCompletedSpendableSnapshot,
    this.prefill,
  });

  final AsyncValue<WalletState> walletAsync;
  final String? activeAccountUuid;
  final BigInt spendableBalance;
  final BigInt displaySpendableBalance;
  final (BigInt, BigInt?)? poolBalances;

  /// Whether a balance has been read; an unread one is not shown as zero.
  final bool hasDisplayBalance;

  /// See [PoolCrossing.spendableAfterKeySwitch].
  final BigInt spendableAfterKeySwitch;
  final bool isUsingCompletedSpendableSnapshot;
  final SendPrefillArgs? prefill;

  @override
  ConsumerState<_SendComposeBody> createState() => _SendComposeBodyState();
}

class _MaxQuote {
  const _MaxQuote({
    required this.accountUuid,
    required this.address,
    required this.memo,
    required this.fundingPool,
    required this.amountZatoshi,
  });

  final String accountUuid;
  final String address;
  final String memo;
  final String? fundingPool;
  final BigInt amountZatoshi;
}

enum _DesktopSendAmountInputMode { zec, usd }

class _AddressTextEditingController extends TextEditingController {
  // Emphasize the visible address edges while keeping the middle neutral.
  static const _highlightPrefixLength = 6;
  static const _highlightSuffixLength = 5;

  // Updated by the parent build before the TextField paints.
  Color? edgeHighlightColor;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final highlightColor = edgeHighlightColor;
    if (highlightColor == null) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final text = value.text;
    final baseStyle = style ?? const TextStyle();
    final highlightStyle = baseStyle.copyWith(color: highlightColor);

    if (text.length <= _highlightPrefixLength + _highlightSuffixLength) {
      return TextSpan(text: text, style: highlightStyle);
    }

    final suffixStart = text.length - _highlightSuffixLength;
    return TextSpan(
      style: baseStyle,
      children: [
        TextSpan(
          text: text.substring(0, _highlightPrefixLength),
          style: highlightStyle,
        ),
        TextSpan(text: text.substring(_highlightPrefixLength, suffixStart)),
        TextSpan(text: text.substring(suffixStart), style: highlightStyle),
      ],
    );
  }
}

class _SendComposeBodyState extends ConsumerState<_SendComposeBody> {
  static const _singleLineFieldOverlayReserve = 20.0;
  static const _singleLineFieldGap = AppSpacing.s;
  static const _multilineFieldOverlayReserve = 24.0;
  static const _maxDebounceDuration = Duration(milliseconds: 300);
  final _addressController = _AddressTextEditingController();
  final _amountController = TextEditingController();
  final _memoController = TextEditingController();
  final _addressFocusNode = FocusNode();
  final _amountFocusNode = FocusNode();
  final _memoFocusNode = FocusNode();
  final _memoScrollController = ScrollController();
  late final String _sendFlowId = newSendFlowId();
  bool _isSending = false;
  bool _messageExpanded = false;
  bool _contactPickerOpen = false;
  SendErrorMessage? _globalError;
  set _error(String? value) =>
      _globalError = value == null ? null : SendErrorMessage(value);

  TxLimitExceededInfo? _blockedPayment;
  HardwareConsolidationProgress? _hardwareProgress;

  TxLimitExceededInfo? get _txLimitExceeded => _blockedPayment;
  set _txLimitExceeded(TxLimitExceededInfo? value) {
    _blockedPayment = value;
    _hardwareProgress = null;
  }

  bool _isConsolidationModalOpen = false;
  String _addressType = '';
  String? _texAddress;
  bool _requiresTransparentInputs = false;
  bool _vaultUnsupported = false;

  /// True when the last validation refused the address only because it belongs
  /// to another Zcash network. `_addressType` stays `'invalid'` in that case so
  /// every gate that already refuses bad addresses keeps refusing this one;
  /// this flag changes nothing but the sentence under the field.
  bool _addressWrongNetwork = false;
  String? _amountErrorValue;

  /// The hardware wallet limit the amount error reports, if any. Its message
  /// offers an amount from the balance, so the field builds it as it draws,
  /// to follow privacy mode.
  rust_sync.ApiSignerLimit? _amountSignerLimit;

  /// The amount error: null for none, empty for a silent invalid amount (an
  /// empty field or a lone dot).
  String? get _amountError => _amountErrorValue;

  /// Replaces the amount error, dropping any hardware wallet limit behind the
  /// old one.
  set _amountError(String? value) {
    _amountErrorValue = value;
    _amountSignerLimit = null;
  }

  // Canonical wallet amount used for validation and Rust calls. The controller
  // is only the visible text for the currently selected amount input mode.
  String _amountText = '';
  String _fiatAmountText = '';
  _DesktopSendAmountInputMode _amountInputMode =
      _DesktopSendAmountInputMode.zec;
  bool _isMaxMode = false;
  bool _isResolvingMax = false;
  (String, String)? _missingKeys;

  bool get _needsKeys =>
      _funding != SendFunding.shielded &&
      _missingKeys != null &&
      _missingKeys == (widget.activeAccountUuid, _transactionAddress);

  void _keysShared() {
    if (!mounted || !_needsKeys) return;
    setState(() => _missingKeys = null);
    unawaited(_isMaxMode ? _resolveMaxEstimate(++_maxSeq) : _validateAmount());
  }

  bool _programmaticAmountEdit = false;
  bool _programmaticMemoEdit = false;
  bool _preserveMemoWhitespace = false;
  // Last memo text this widget observed. TextEditingController notifies on
  // selection-only changes too (focusing the field, moving the caret), which
  // must not count as the user editing the memo.
  String _lastMemoText = '';
  _MaxQuote? _maxQuote;
  Timer? _maxDebounceTimer;
  int _addressSeq = 0;
  int _maxSeq = 0;
  int _validateSeq = 0;
  String? _appliedPrefillFingerprint;

  @override
  void initState() {
    super.initState();
    _applyPrefill(widget.prefill);
    // _applyPrefill may have seeded the memo before the listener existed.
    _lastMemoText = _memoController.text;
    _memoController.addListener(_handleMemoChanged);
    _addressFocusNode.addListener(_handleFieldVisualStateChanged);
    _amountFocusNode.addListener(_handleFieldVisualStateChanged);
    _memoFocusNode.addListener(_handleFieldVisualStateChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(appLayoutProvider.notifier).setMode(AppLayoutMode.large);
    });
  }

  @override
  void dispose() {
    _maxDebounceTimer?.cancel();
    _memoController.removeListener(_handleMemoChanged);
    _addressFocusNode.removeListener(_handleFieldVisualStateChanged);
    _amountFocusNode.removeListener(_handleFieldVisualStateChanged);
    _memoFocusNode.removeListener(_handleFieldVisualStateChanged);
    _addressController.dispose();
    _amountController.dispose();
    _memoController.dispose();
    _addressFocusNode.dispose();
    _amountFocusNode.dispose();
    _memoFocusNode.dispose();
    _memoScrollController.dispose();
    super.dispose();
  }

  void _handleMemoChanged() {
    final text = _memoController.text;
    // Selection-only notification: tapping into the memo field must not drop
    // the ZIP-321 whitespace the link asked us to preserve.
    if (text == _lastMemoText) return;
    _lastMemoText = text;
    if (!_programmaticMemoEdit) {
      _preserveMemoWhitespace = false;
    }
    if (text.isNotEmpty && !_messageExpanded) {
      _messageExpanded = true;
    }
    if (_isMaxMode) {
      _scheduleMaxEstimate();
    } else {
      _validateAmount();
    }
    if (mounted) setState(() {});
  }

  void _handleFieldVisualStateChanged() {
    if (mounted) setState(() {});
  }

  void _refreshAddressAutocompleteOptions() {
    final value = _addressController.value;
    final text = value.text;
    if (text.trim().isEmpty) return;

    // RawAutocomplete only recomputes options when the text value changes.
    // Preserve the user's selection and composing range while refreshing the
    // options after the asynchronously loaded contact list changes.
    _addressController.value = value.copyWith(
      text: '$text ',
      selection: TextSelection.collapsed(offset: text.length + 1),
      composing: TextRange.empty,
    );
    _addressController.value = value;
  }

  void _openContactPicker() {
    setState(() => _contactPickerOpen = true);
  }

  void _closeContactPicker() {
    setState(() => _contactPickerOpen = false);
  }

  void _selectContact(AddressBookContact contact) {
    final address = contact.address.trim();
    _addressController.value = TextEditingValue(
      text: address,
      selection: TextSelection.collapsed(offset: address.length),
    );
    setState(() => _contactPickerOpen = false);
    _handleAddressChanged();
  }

  void _applyPrefill(SendPrefillArgs? prefill) {
    if (prefill == null || _appliedPrefillFingerprint == prefill.fingerprint) {
      return;
    }
    _appliedPrefillFingerprint = prefill.fingerprint;
    _addressSeq++;
    _texAddress = null;
    _requiresTransparentInputs = false;
    _maxDebounceTimer?.cancel();
    _addressController.text = prefill.address;
    if (prefill.amountText != null) {
      _amountText = prefill.amountText!.trim();
      _amountController.text = _amountText;
      _amountError = null;
    }
    final memoText = prefill.memoText;
    if (memoText != null && memoText.isNotEmpty) {
      _preserveMemoWhitespace = prefill.preserveMemoText;
      _programmaticMemoEdit = true;
      _memoController.text = memoText;
      _programmaticMemoEdit = false;
      _messageExpanded = true;
    } else {
      _preserveMemoWhitespace = false;
    }
    _isMaxMode = false;
    _isResolvingMax = false;
    _maxQuote = null;
    _error = null;
    _txLimitExceeded = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_validateAddress());
    });
  }

  @override
  void didUpdateWidget(covariant _SendComposeBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    _applyPrefill(widget.prefill);
    // Revalidating bumps `_validateSeq`, which makes an in-flight
    // `_openReview` discard its proposal. A balance update while Review is
    // being prepared is not an edit, and the proposal already checked the
    // balance, so leave it alone, as the mobile screen does.
    if (!_isSending &&
        !_isConsolidationModalOpen &&
        _hardwareProgress == null &&
        (oldWidget.poolBalances != widget.poolBalances ||
            oldWidget.spendableBalance != widget.spendableBalance ||
            oldWidget.displaySpendableBalance !=
                widget.displaySpendableBalance ||
            oldWidget.isUsingCompletedSpendableSnapshot !=
                widget.isUsingCompletedSpendableSnapshot)) {
      if (_isMaxMode) {
        _scheduleMaxEstimate(immediate: true);
      } else if (_amountText.trim().isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _isSending) return;
          _validateAmount();
        });
      }
    }
  }

  Future<void> _validateAddress() async {
    final seq = ++_addressSeq;
    final addr = _addressController.text.trim();
    if (addr.isEmpty) {
      if (!mounted || seq != _addressSeq) return;
      setState(() {
        _addressType = '';
        _texAddress = null;
        _requiresTransparentInputs = false;
        _addressWrongNetwork = false;
      });
      _handleAddressValidationSettled();
      return;
    }
    try {
      final result = await rust_sync.validateAddress(
        address: addr,
        network: ref.read(rpcEndpointProvider).networkName,
      );
      if (!mounted || seq != _addressSeq) return;
      final nextAddressType = result.isValid ? result.addressType : 'invalid';
      setState(() {
        _addressType = nextAddressType;
        _texAddress = result.isValid ? result.texAddress : null;
        _vaultUnsupported = result.vaultUnsupported;
        _addressWrongNetwork = result.wrongNetwork;
        if (_isTransparentLikeType(nextAddressType)) {
          _messageExpanded = false;
          _preserveMemoWhitespace = false;
        }
      });
      if (_isTransparentLikeType(nextAddressType) &&
          _memoController.text.isNotEmpty) {
        _memoController.clear();
      }
      _handleAddressValidationSettled();
    } catch (e) {
      log('Send: address validation error: $e');
      if (!mounted || seq != _addressSeq) return;
      setState(() {
        _addressType = 'error';
        _texAddress = null;
        _requiresTransparentInputs = false;
        _addressWrongNetwork = false;
      });
      _handleAddressValidationSettled();
    }
  }

  void _handleAddressValidationSettled() {
    if (_isMaxMode) {
      _scheduleMaxEstimate();
    } else {
      _validateAmount();
    }
  }

  /// A `zcash:` link in the field opens at once, however it got there:
  /// nobody types one by hand, so it arrived by paste.
  void _handleAddressEdited(String text) {
    _vaultUnsupported = false;
    if (_takePaymentLink(text)) return;
    _handleAddressChanged();
  }

  void _handleAddressChanged() {
    _addressSeq++;
    _maxDebounceTimer?.cancel();
    setState(() {
      _addressType = '';
      _texAddress = null;
      _requiresTransparentInputs = false;
      _addressWrongNetwork = false;
      _error = null;
      _txLimitExceeded = null;
      if (_isMaxMode) {
        _validateSeq++;
        _maxSeq++;
        _maxQuote = null;
        _isResolvingMax = false;
        _amountError = '';
      }
    });
    unawaited(_validateAddress());
    if (!_isMaxMode) {
      _validateAmount();
    }
  }

  /// Answers a pasted `zcash:` link the way the in-app scanner answers a QR:
  /// a request with terms opens the payment request card, and a link that
  /// names only an address leaves that address in the field. Returns false
  /// when [raw] is not a link this can answer, so the field keeps it.
  bool _takePaymentLink(String raw) {
    switch (resolvePastedPaymentLink(raw)) {
      case SendScanMultipleRecipients():
        showMultipleRecipientsUnsupported(context);
      case SendScanPaymentRequest(:final prefill):
        _openPaymentRequest(prefill);
      case SendScanAddress(:final address, :final downgrade):
        final recipient = address.trim();
        if (recipient.isEmpty) return false;
        _addressController.value = TextEditingValue(
          text: recipient,
          selection: TextSelection.collapsed(offset: recipient.length),
        );
        _handleAddressChanged();
        final message = sendScanDowngradeMessage(
          context.l10n,
          downgrade,
          pasted: true,
        );
        if (message != null) {
          showAppToast(
            context,
            message,
            iconName: AppIcons.warning,
            tone: AppToastTone.destructive,
          );
        }
      case null:
        return false;
    }
    return true;
  }

  /// Hands a pasted link's request to the payment request card, which treats
  /// it as untrusted like any link — the clipboard is another app's word for
  /// it — but without an original QR at hand to scan.
  void _openPaymentRequest(SendPrefillArgs prefill) {
    _addressController.clear();
    _handleAddressChanged();
    _addressFocusNode.unfocus();
    ref
        .read(paymentRequestFlowProvider.notifier)
        .present(
          prefill,
          fromVault: _fromVault,
          source: PaymentRequestSource.pastedLink,
        );
  }

  void _handleAmountChanged() {
    if (_programmaticAmountEdit) return;
    if (_amountInputIsUsd) {
      _handleFiatAmountChanged(_amountController.text);
      return;
    }
    if (_isMaxMode) {
      _maxDebounceTimer?.cancel();
      _maxSeq++;
      setState(() {
        _isMaxMode = false;
        _isResolvingMax = false;
        _maxQuote = null;
        _error = null;
        _txLimitExceeded = null;
      });
    } else if (_txLimitExceeded != null) {
      setState(() {
        _error = null;
        _txLimitExceeded = null;
      });
    }
    setState(() => _amountText = _amountController.text.trim());
    _validateAmount();
  }

  void _handleFiatAmountChanged(String value) {
    final zecUsdUnitPrice = ref.read(zecLiveUsdUnitPriceProvider);
    final zatoshi = sendZatoshiFromUsdText(value, zecUsdUnitPrice);
    if (_isMaxMode) {
      _maxDebounceTimer?.cancel();
      _maxSeq++;
      setState(() {
        _isMaxMode = false;
        _isResolvingMax = false;
        _maxQuote = null;
        _error = null;
        _txLimitExceeded = null;
      });
    } else if (_txLimitExceeded != null) {
      setState(() {
        _error = null;
        _txLimitExceeded = null;
      });
    }
    setState(() {
      _fiatAmountText = value.trim();
      _amountText = zatoshi == null
          ? ''
          : ZecAmount.fromZatoshi(zatoshi).pretty().amountText;
    });
    _validateAmount();
  }

  void _handleZecUsdPriceChanged(double? zecUsdUnitPrice) {
    if (!_amountInputIsUsd || _programmaticAmountEdit) return;

    if (_isMaxMode) {
      _refreshMaxFiatAmountText(zecUsdUnitPrice);
      return;
    }

    final fiatText = _fiatAmountText.trim();
    if (fiatText.isEmpty) return;

    final zatoshi = sendZatoshiFromUsdText(fiatText, zecUsdUnitPrice);
    final nextAmountText = zatoshi == null
        ? ''
        : ZecAmount.fromZatoshi(zatoshi).pretty().amountText;
    if (nextAmountText == _amountText) return;

    setState(() {
      _amountText = nextAmountText;
      if (nextAmountText.isEmpty) {
        _amountError = '';
      }
    });
    _validateAmount();
  }

  void _refreshMaxFiatAmountText(double? zecUsdUnitPrice) {
    final zatoshi = parseZecAmount(_amountText.trim());
    if (zatoshi == null ||
        zatoshi <= BigInt.zero ||
        zecUsdUnitPrice == null ||
        !zecUsdUnitPrice.isFinite ||
        zecUsdUnitPrice <= 0) {
      return;
    }

    final fiatText = sendSendableUsdInputTextForZatoshi(
      zatoshi,
      zecUsdUnitPrice,
    );
    if (fiatText.isEmpty || fiatText == _fiatAmountText) return;

    setState(() => _fiatAmountText = fiatText);
    _setAmountControllerText(fiatText);
  }

  bool get _amountInputIsUsd =>
      _amountInputMode == _DesktopSendAmountInputMode.usd;

  void _setAmountControllerText(String text) {
    _programmaticAmountEdit = true;
    _amountController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _programmaticAmountEdit = false;
  }

  void _toggleAmountInputMode() {
    final nextMode = _amountInputIsUsd
        ? _DesktopSendAmountInputMode.zec
        : _DesktopSendAmountInputMode.usd;
    final zecUsdUnitPrice = ref.read(zecLiveUsdUnitPriceProvider);
    if (nextMode == _DesktopSendAmountInputMode.usd &&
        zecUsdUnitPrice == null) {
      return;
    }

    var nextVisibleText = _amountText;
    setState(() {
      _amountInputMode = nextMode;
      if (nextMode == _DesktopSendAmountInputMode.usd) {
        final zatoshi = parseZecAmount(_amountText.trim());
        _fiatAmountText = zatoshi == null || zatoshi <= BigInt.zero
            ? ''
            : sendSendableUsdInputTextForZatoshi(zatoshi, zecUsdUnitPrice!);
        if (_fiatAmountText.isEmpty && _amountText.trim().isNotEmpty) {
          _amountText = '';
          _amountError = '';
          _isMaxMode = false;
          _isResolvingMax = false;
          _maxQuote = null;
          _maxSeq++;
          _validateSeq++;
        }
        nextVisibleText = _fiatAmountText;
      } else {
        nextVisibleText = _amountText;
      }
    });
    _setAmountControllerText(nextVisibleText);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _amountFocusNode.requestFocus();
    });
  }

  bool get _hasValidAddress =>
      _addressController.text.trim().isNotEmpty &&
      _addressType.isNotEmpty &&
      _addressType != 'invalid' &&
      _addressType != 'error' &&
      _recipientIssue == null;

  bool get _isShieldedAddress =>
      _addressType == 'unified' || _addressType == 'sapling';

  SendRecipientTarget get _recipientTarget => SendRecipientTarget(
    address: _addressController.text.trim(),
    addressType: _addressType,
    texAddress: _texAddress,
    requiresTransparentInputs: _requiresTransparentInputs,
  );

  String get _transactionAddress => _recipientTarget.transactionAddress;
  bool get _isTexAddress => _recipientTarget.usesTexFlow;

  void _setRequiresTransparentInputs(bool value) {
    setState(() {
      _requiresTransparentInputs = value;
      _validateSeq++;
      _maxSeq++;
      _maxQuote = null;
      _amountError = null;
    });
    _handleAddressValidationSettled();
  }

  bool get _isTransparentLikeAddress => _isTransparentLikeType(_addressType);

  bool _isTransparentLikeType(String addressType) =>
      addressType == 'transparent' ||
      addressType == 'tex' ||
      addressType == 'quantum_safe';

  String get _effectiveMemo {
    if (_isTransparentLikeAddress) return '';
    final memo = _memoController.text;
    return _preserveMemoWhitespace ? memo : memo.trim();
  }

  bool get _fromVault => widget.prefill?.fromVault == true;
  SendFunding get _funding =>
      SendFunding.resolve(fromVault: _fromVault, addressType: _addressType);
  String get _fundingPool => _funding.pool;

  PaymentRequestCheckIssue? get _recipientIssue {
    if (_addressType.isEmpty ||
        _addressType == 'invalid' ||
        _addressType == 'error') {
      return null;
    }
    // Edit must not turn a blocked ZIP-321 request into a memo-less payment.
    if (_addressType == 'quantum_safe' &&
        _activePaymentRequest(
              _addressController.text.trim(),
            )?.outgoingMemoText !=
            null) {
      return PaymentRequestCheckIssue.unsupportedMemo;
    }
    return _funding.recipientIssue(
      addressType: _addressType,
      vaultUnsupported: _vaultUnsupported,
      available:
          _funding == SendFunding.shielded ||
          (ref.read(postQuantumActiveProvider) &&
              quantumSafeAccountSupported(
                ref.read(accountProvider).value?.activeAccount,
                ref.read(bonsaiHardwareEnabledProvider),
                networkName: ref.read(rpcEndpointProvider).networkName,
              )),
      saplingClosed: ref.read(postQuantumActiveProvider),
    );
  }

  BigInt get _availableBalanceForCurrentAddress => switch (_funding) {
    SendFunding.shielded => widget.displaySpendableBalance,
    SendFunding.ironwood => widget.poolBalances?.$1 ?? BigInt.zero,
    SendFunding.vault => widget.poolBalances?.$2 ?? BigInt.zero,
  };

  /// Whether a payment that is too large now fits after a key switch.
  bool get _needsKeySwitch =>
      _needsKeySwitchAfterWait ||
      _funding != SendFunding.vault &&
          (parseZecAmount(_amountText.trim()) ?? BigInt.zero) <
              widget.spendableAfterKeySwitch;

  /// See [PoolCrossing.needsKeySwitchAfterWait].
  bool get _needsKeySwitchAfterWait =>
      _funding != SendFunding.vault &&
      PoolCrossing.needsKeySwitchAfterWait(
        parseZecAmount(_amountText.trim()) ?? BigInt.zero,
        (ref.read(syncProvider).value ?? SyncState()).scopedToAccount(
          widget.activeAccountUuid,
        ),
      );

  /// See [PoolCrossing.tooManyOldNotes].
  bool get _tooManyOldNotes =>
      _funding != SendFunding.vault &&
      PoolCrossing.tooManyOldNotes(
        parseZecAmount(_amountText.trim()) ?? BigInt.zero,
        (ref.read(syncProvider).value ?? SyncState()).scopedToAccount(
          widget.activeAccountUuid,
        ),
      );

  /// The move that the amount error asks for, or null when it asks for none.
  /// Call from build.
  ({PoolCrossing? move, bool confirming})? _watchUpgradeFirst() =>
      _amountError == context.l10n.sendMigrateOldKeysFirst
      ? ref.watch(
          keySwitchBeforePaymentProvider(
            parseZecAmount(_amountText.trim()) ?? BigInt.zero,
          ),
        )
      : null;

  String get _insufficientBalanceText =>
      _fromVault && widget.poolBalances?.$2 == null
      ? context.l10n.sendFinishingSync
      : _fromVault
      ? context.l10n.sendQuantumSafeInsufficient
      : _needsKeySwitch
      ? context.l10n.sendMigrateOldKeysFirst
      : _isTexAddress
      ? context.l10n.sendInsufficientBalanceTex
      : context.l10n.sendInsufficientBalanceShielded;
  String get _insufficientBalanceToCoverFeeText => _fromVault
      ? context.l10n.sendQuantumSafeInsufficient
      : _needsKeySwitch
      ? context.l10n.sendMigrateOldKeysFirst
      : _isTexAddress
      ? context.l10n.sendInsufficientBalanceToCoverFeeTex
      : context.l10n.sendInsufficientBalanceToCoverFeeShielded;
  String get _insufficientBalanceIncludingFeeText => _fromVault
      ? context.l10n.sendQuantumSafeInsufficient
      : _needsKeySwitch
      ? context.l10n.sendMigrateOldKeysFirst
      : _isTexAddress
      ? context.l10n.sendInsufficientBalanceIncludingFeeTex
      : context.l10n.sendInsufficientBalanceIncludingFeeShielded;
  String _insufficientBalanceWithFeeText(String feeText) => _fromVault
      ? context.l10n.sendQuantumSafeInsufficient
      : _needsKeySwitch
      ? context.l10n.sendMigrateOldKeysFirst
      : _isTexAddress
      ? context.l10n.sendInsufficientBalanceWithFeeTex(feeText)
      : context.l10n.sendInsufficientBalanceWithFeeShielded(feeText);
  String get _insufficientBalanceSentenceText => _fromVault
      ? context.l10n.sendQuantumSafeInsufficient
      : _needsKeySwitch
      ? context.l10n.sendMigrateOldKeysFirst
      : _isTexAddress
      ? context.l10n.sendInsufficientBalanceSentenceTex
      : context.l10n.sendInsufficientBalanceSentenceShielded;

  /// The amount error that asks for an upgrade, with what the account can send
  /// without one, or that the last upgrade is confirming. Null for any other
  /// error, and while the amount isn't known. Call from build.
  String? get _upgradeOrLessText {
    final account = widget.activeAccountUuid;
    if (_amountError != context.l10n.sendMigrateOldKeysFirst ||
        account == null ||
        !_hasValidAddress) {
      return null;
    }
    if (_watchUpgradeFirst()!.confirming) {
      return context.l10n.keySwitchConfirming;
    }
    final amount = watchSendableNowText(ref, (
      account: account,
      address: _transactionAddress,
      fundingPool: _fundingPool,
      memo: _effectiveMemo,
    ));
    return amount == null
        ? null
        : context.l10n.sendMigrateOldKeysFirstOrLess(amount);
  }

  /// The amount error as the field shows it. A hardware wallet limit's message
  /// is built here, so the amount it offers follows privacy mode.
  String? _amountErrorText(bool privacyModeEnabled) {
    final limit = _amountSignerLimit;
    if (limit == null) return _upgradeOrLessText ?? _amountError;
    return quantumSafeSignerLimitMessage(
      context.l10n,
      limit,
      privacyModeEnabled: privacyModeEnabled,
    );
  }

  bool get _showAmountError =>
      _amountError != null && _amountError!.trim().isNotEmpty;
  String? get _ctaWarningText => null;

  bool get _hasCurrentMaxQuote {
    final quote = _maxQuote;
    if (quote == null) return false;
    return quote.accountUuid == widget.activeAccountUuid &&
        quote.address == _transactionAddress &&
        quote.memo == _effectiveMemo &&
        quote.fundingPool == _fundingPool &&
        parseZecAmount(_amountText.trim()) == quote.amountZatoshi;
  }

  int get _memoLength => utf8.encode(_memoController.text).length;

  String? get _memoError {
    final memo = _effectiveMemo;
    if (_funding != SendFunding.shielded && memo.isNotEmpty) {
      return context.l10n.sendQuantumSafeMemoUnsupported;
    }
    if (utf8.encode(memo).length > 512) {
      return context.l10n.commonMessageIsTooLong;
    }
    if (memo.isNotEmpty && !_isShieldedAddress) {
      return context.l10n.sendMemoShieldedOnly;
    }
    return null;
  }

  bool get _canConsolidateCurrentLimit =>
      !_isSending && (_txLimitExceeded?.consolidatable ?? false);

  bool get _canReview =>
      !_isSending &&
      !_isResolvingMax &&
      _hasValidAddress &&
      _isAmountValid &&
      (!_isMaxMode || _hasCurrentMaxQuote) &&
      _memoError == null &&
      (_isShieldedAddress || _effectiveMemo.isEmpty) &&
      _txLimitExceeded == null;

  /// The total the last validation found above the spendable balance but
  /// within reach of funds still confirming; null when it fit or cannot.
  BigInt? _amountWaitTarget;

  SpendableWait? get _spendableWait =>
      ref.read(waitForFunding(widget.activeAccountUuid, _funding));

  /// Marks [needed] as more than the account can spend: a silent wait when
  /// funds still confirming will cover it on their own, otherwise [error].
  void _setAmountShortfall(
    BigInt needed,
    String error, {
    bool includesFee = true,
  }) {
    final target = includesFee ? needed : needed + kSpendableWaitFeeReserve;
    final waits =
        !_needsKeySwitchAfterWait && _spendableWait?.waitFor(target) != null;
    _amountWaitTarget = waits ? target : null;
    _amountError = waits ? '' : error;
  }

  /// When the entered amount becomes sendable, while it waits on funds. The
  /// target outlives a cleared field or a switch to Max, so it counts only
  /// for an entered amount the last validation left silently invalid.
  AvailableIn? get _amountWait {
    final target = _amountWaitTarget;
    if (target == null ||
        _isMaxMode ||
        _isResolvingMax ||
        _amountError != '' ||
        _amountText.trim().isEmpty) {
      return null;
    }
    return _spendableWait?.waitFor(target);
  }

  String get _reviewButtonLabel {
    final wait = _amountWait;
    return wait == null
        ? context.l10n.sendReviewAction
        : availableInLabel(context.l10n, wait);
  }

  String? _amountConversionText({
    required BigInt? amountZatoshi,
    required double? zecUsdUnitPrice,
  }) {
    if (_amountInputIsUsd) {
      final zecText = amountZatoshi == null || amountZatoshi <= BigInt.zero
          ? '0'
          : ZecAmount.fromZatoshi(amountZatoshi).pretty().amountText;
      return '$zecText $kZcashDefaultCurrencyTicker';
    }

    if (amountZatoshi == null || amountZatoshi <= BigInt.zero) {
      return r'$ 0';
    }
    if (zecUsdUnitPrice == null) return null;
    return r'$ ' + sendUsdDisplayTextForZatoshi(amountZatoshi, zecUsdUnitPrice);
  }

  void _activateMaxMode() {
    if (_isResolvingMax) return;
    setState(() {
      _isMaxMode = true;
      _maxQuote = null;
      _error = null;
      _txLimitExceeded = null;
    });
    _scheduleMaxEstimate(immediate: true, userInitiated: true);
  }

  String? _maxEstimatePreconditionError() {
    if (widget.activeAccountUuid == null) {
      return context.l10n.commonNoActiveAccount;
    }
    if (!_hasValidAddress) return context.l10n.sendMaxNeedsAddress;
    return _memoError;
  }

  void _scheduleMaxEstimate({
    bool immediate = false,
    bool userInitiated = false,
  }) {
    _maxDebounceTimer?.cancel();
    _validateSeq++;
    final seq = ++_maxSeq;
    if (!_isMaxMode) return;

    final preconditionError = _maxEstimatePreconditionError();
    setState(() {
      _maxQuote = null;
      _isResolvingMax = preconditionError == null;
      _amountError = preconditionError ?? '';
      _error = null;
      _txLimitExceeded = null;
    });

    if (preconditionError != null) return;

    if (immediate) {
      unawaited(_resolveMaxEstimate(seq, userInitiated: userInitiated));
    } else {
      _maxDebounceTimer = Timer(
        _maxDebounceDuration,
        () => unawaited(_resolveMaxEstimate(seq, userInitiated: userInitiated)),
      );
    }
  }

  Future<void> _resolveMaxEstimate(
    int seq, {
    bool userInitiated = false,
  }) async {
    final accountUuid = widget.activeAccountUuid;
    final address = _transactionAddress;
    final memo = _effectiveMemo;
    if (accountUuid == null || !_isMaxMode || seq != _maxSeq) return;

    try {
      final estimate = await ref
          .read(syncProvider.notifier)
          .runWithAuthoritativeSpendable<rust_sync.SendMaxEstimateResult?>(
            accountUuid: accountUuid,
            quantumSafe: ref
                .read(syncProvider.notifier)
                .requiresQuantumSafeReadiness(
                  quoteOnly: true,
                  accountUuid: accountUuid,
                  addressType: _addressType,
                  fundingPool: _fundingPool,
                ),
            operation: () async {
              if (!mounted || !_isMaxMode || seq != _maxSeq) return null;
              final dbPath = await ref.read(sendWalletDbPathProvider).call();
              final endpoint = ref.read(rpcEndpointProvider);
              if (!mounted || !_isMaxMode || seq != _maxSeq) return null;
              return rust_sync.estimateSendMax(
                dbPath: dbPath,
                network: endpoint.networkName,
                accountUuid: accountUuid,
                fundingPool: _fundingPool,
                toAddress: address,
                memo: memo.isNotEmpty ? memo : null,
              );
            },
          );
      if (estimate == null) return;

      if (!mounted || !_isMaxMode || seq != _maxSeq) return;

      if (estimate.amountZatoshi <= BigInt.zero) {
        setState(() {
          _isResolvingMax = false;
          _maxQuote = null;
          _amountError = _insufficientBalanceToCoverFeeText;
        });
        return;
      }

      final amountText = ZecAmount.fromZatoshi(
        estimate.amountZatoshi,
      ).pretty().amountText;
      final zecUsdUnitPrice = ref.read(zecLiveUsdUnitPriceProvider);
      final fiatText = zecUsdUnitPrice == null
          ? ''
          : sendSendableUsdInputTextForZatoshi(
              estimate.amountZatoshi,
              zecUsdUnitPrice,
            );
      if (_amountInputIsUsd && fiatText.isEmpty) {
        _setAmountControllerText('');
        setState(() {
          _amountText = '';
          _fiatAmountText = '';
          _isResolvingMax = false;
          _isMaxMode = false;
          _maxQuote = null;
          _amountError = '';
        });
        return;
      }
      _setAmountControllerText(_amountInputIsUsd ? fiatText : amountText);

      setState(() {
        _amountText = amountText;
        _fiatAmountText = fiatText;
        _isResolvingMax = false;
        _amountError = null;
        _maxQuote = _MaxQuote(
          accountUuid: accountUuid,
          fundingPool: _fundingPool,
          address: address,
          memo: memo,
          amountZatoshi: estimate.amountZatoshi,
        );
      });
    } catch (e) {
      if (!mounted || !_isMaxMode || seq != _maxSeq) return;
      if (e is KeystoneBonsaiKeysNeeded) {
        setState(() {
          _missingKeys = (accountUuid, address);
          _isResolvingMax = false;
          _amountError = '';
        });
        return;
      }
      final txLimit = parseTxLimitExceededError(e);
      if (txLimit != null) {
        setState(() {
          _isResolvingMax = false;
          _maxQuote = null;
          _amountError = null;
          _txLimitExceeded = txLimit;
          _error = friendlyTxLimitExceededMessage(context.l10n, txLimit);
        });
        if (userInitiated && txLimit.consolidatable) {
          unawaited(_openConsolidateNotesModal(txLimit));
        }
        return;
      }
      final msg = e.toString().toLowerCase();
      setState(() {
        _isResolvingMax = false;
        _maxQuote = null;
        if (isSendShortfall(msg)) {
          _amountError = _insufficientBalanceToCoverFeeText;
        } else {
          _amountError = context.l10n.sendMaxUnavailable;
        }
      });
    } finally {
      _programmaticAmountEdit = false;
    }
  }

  Future<void> _validateAmount() async {
    final seq = ++_validateSeq;
    final text = _amountText.trim();
    _amountWaitTarget = null;

    // Empty, incomplete, or zero amounts are silently invalid: no error text,
    // just keep Review disabled.
    if (text.isEmpty || text == '.' || text == '0.') {
      setState(() => _amountError = '');
      return;
    }

    final zatoshi = parseZecAmount(text);
    if (zatoshi == null) {
      setState(() => _amountError = context.l10n.sendInvalidAmount);
      return;
    }
    if (zatoshi <= BigInt.zero) {
      setState(() => _amountError = '');
      return;
    }

    final available = _availableBalanceForCurrentAddress;
    if (zatoshi > available && !_hasValidAddress) {
      setState(
        () => _setAmountShortfall(
          zatoshi,
          _insufficientBalanceText,
          includesFee: false,
        ),
      );
      return;
    }

    final address = _transactionAddress;
    if (!_hasValidAddress) {
      setState(() => _amountError = null);
      return;
    }

    if (zatoshi > available) {
      setState(
        () => _setAmountShortfall(
          zatoshi,
          _insufficientBalanceText,
          includesFee: false,
        ),
      );
      return;
    }
    if (widget.isUsingCompletedSpendableSnapshot) {
      // Keep the amount editable while the last completed balance is shown.
      // The proposal path waits for the authoritative post-sync balance.
      setState(() => _amountError = null);
      return;
    }
    setState(() => _amountError = null);
    final accountUuid = widget.activeAccountUuid;
    try {
      final memo = _effectiveMemo;
      if (accountUuid == null) {
        setState(() => _amountError = null);
        return;
      }
      final fee = await ref
          .read(syncProvider.notifier)
          .runWithAuthoritativeSpendable<BigInt?>(
            accountUuid: accountUuid,
            quantumSafe: ref
                .read(syncProvider.notifier)
                .requiresQuantumSafeReadiness(
                  quoteOnly: true,
                  accountUuid: accountUuid,
                  addressType: _addressType,
                  fundingPool: _fundingPool,
                ),
            operation: () async {
              if (!mounted || seq != _validateSeq) return null;
              final dbPath = await ref.read(sendWalletDbPathProvider).call();
              final endpoint = ref.read(rpcEndpointProvider);
              if (!mounted || seq != _validateSeq) return null;
              return rust_sync.estimateFee(
                dbPath: dbPath,
                network: endpoint.networkName,
                accountUuid: accountUuid,
                fundingPool: _fundingPool,
                toAddress: address,
                amountZatoshi: zatoshi,
                memo: memo.isNotEmpty ? memo : null,
              );
            },
          );
      if (fee == null) return;

      // Stale check — new input arrived while awaiting
      if (!mounted || seq != _validateSeq) return;

      final totalNeeded = zatoshi + fee;
      if (totalNeeded > _availableBalanceForCurrentAddress) {
        final feeText = ZecAmount.fromZatoshi(fee).fee.toString();
        setState(() {
          _setAmountShortfall(
            totalNeeded,
            _insufficientBalanceWithFeeText(feeText),
          );
          _txLimitExceeded = null;
        });
      } else {
        setState(() {
          _amountError = null;
          if (_txLimitExceeded != null) {
            _txLimitExceeded = null;
            _error = null;
          }
        });
      }
    } catch (e) {
      if (!mounted || seq != _validateSeq) return;
      if (e is KeystoneBonsaiKeysNeeded && accountUuid != null) {
        setState(() {
          _missingKeys = (accountUuid, _transactionAddress);
          _amountError = '';
        });
        return;
      }
      final signerLimit = quantumSafeSignerLimit(e);
      if (signerLimit != null) {
        setState(() {
          _amountError = quantumSafeSignerLimitMessage(
            context.l10n,
            signerLimit,
            privacyModeEnabled: ref.read(privacyModeProvider),
          );
          _amountSignerLimit = signerLimit;
          _txLimitExceeded = null;
        });
        return;
      }
      final txLimit = parseTxLimitExceededError(e);
      if (txLimit != null && !_tooManyOldNotes) {
        setState(() {
          _amountError = null;
          _txLimitExceeded = txLimit;
          _error = friendlyTxLimitExceededMessage(context.l10n, txLimit);
        });
        return;
      }
      // Lowercase first, like the max estimate above: what Rust actually
      // sends up is "Propose failed: Insufficient balance (have …, need …
      // including fee)", so a case-sensitive match on either literal never
      // fired and this warning could not reach the composer at all.
      final msg = e.toString().toLowerCase();
      if (msg.contains('too large for one vizor vault request')) {
        setState(() => _amountError = context.l10n.vaultPaymentRequestTooLarge);
      } else if (txLimit != null || isSendShortfall(msg)) {
        // The amount fits but its fee does not, or it takes too many old
        // notes. How much more it needs is unknown, so no wait is promised for
        // it.
        setState(() => _amountError = _insufficientBalanceIncludingFeeText);
      } else {
        log('Send: fee estimation failed (non-blocking): $e');
        setState(() => _amountError = null);
      }
    }
  }

  bool get _isAmountValid => _amountError == null;

  /// The prefill this compose form was opened from, when it came from a
  /// payment request and still points at the same recipient.
  SendPrefillArgs? _activePaymentRequest(String address) {
    final prefill = widget.prefill;
    if (prefill == null) return null;
    if (prefill.source != kPaymentUriPrefillSource) return null;
    if (prefill.address.trim() != address) return null;
    return prefill;
  }

  Future<void> _openConsolidateNotesModal(TxLimitExceededInfo limitInfo) async {
    if (_isConsolidationModalOpen) return;
    final accountUuid = widget.activeAccountUuid;
    if (accountUuid == null || !mounted) return;
    _isConsolidationModalOpen = true;
    final lease = ref.read(externalActionGuardProvider.notifier).acquire();
    try {
      await _runConsolidation(limitInfo, accountUuid);
    } finally {
      _isConsolidationModalOpen = false;
      lease.release();
    }
  }

  Future<void> _runConsolidation(
    TxLimitExceededInfo limitInfo,
    String accountUuid,
  ) async {
    final syncNotifier = ref.read(syncProvider.notifier);
    final hardwareSignerKind = ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(accountUuid);
    final isLedger = hardwareSignerKind == HardwareSignerKind.ledger;
    SendReviewArgs? hardwareReviewArgs;

    var outcome = await showConsolidateNotesModal(
      context: context,
      accountUuid: accountUuid,
      limitInfo: limitInfo,
      progress: _hardwareProgress,
      hardwareSignerKind: hardwareSignerKind,
      onStartHardwareBatch: isLedger
          ? ({
              required proposal,
              required sendFlowId,
              required ownUnifiedAddress,
              required targetNotesMax,
              required priorPendingOutputsCount,
            }) async {
              hardwareReviewArgs = SendReviewArgs(
                proposalId: proposal.proposalId,
                sendFlowId: sendFlowId,
                proposalAccountUuid: accountUuid,
                address: ownUnifiedAddress,
                addressType: 'unified',
                amountZatoshi: proposal.outputZatoshi,
                feeZatoshi: proposal.feeZatoshi,
                needsSaplingParams: false,
                flowKind: SendFlowKind.consolidation,
                consolidationTargetNotesMax: targetNotesMax,
                consolidationRemainingSpendable:
                    proposal.remainingSpendableNoteCount,
                consolidationPriorPendingOutputsCount: priorPendingOutputsCount,
                consolidationNeedsMoreBatches: proposal.needsMoreBatches,
                consolidationNeedsMoreAfterConfirmation:
                    proposal.needsMoreAfterConfirmation,
              );
              return const ConsolidateNotesHardwareBatchResult.handedOff();
            }
          : null,
    );

    if (outcome == ConsolidateNotesModalOutcome.handedOffToHardware &&
        hardwareReviewArgs != null) {
      final reviewArgs = hardwareReviewArgs!;
      if (!mounted) {
        await discardSendProposal(
          proposalId: reviewArgs.proposalId,
          sendFlowId: reviewArgs.sendFlowId,
          logContext: 'Send(consolidation-hardware-unmounted)',
          syncNotifier: syncNotifier,
          accountUuid: accountUuid,
        );
        return;
      }
      ref.read(sendStatusRoutePayloadProvider.notifier).retain(reviewArgs);
      final result = await context.push<ConsolidationReviewResult>(
        sendReviewRouteLocation(reviewArgs.sendFlowId),
        extra: reviewArgs,
      );
      if (!mounted || result == null) return;
      final signed = result.args;
      if (result.phase == SendBroadcastPhase.pendingBroadcast) {
        outcome = ConsolidateNotesModalOutcome.pendingBroadcast;
      } else if (result.phase == SendBroadcastPhase.succeeded) {
        if (signed.consolidationNeedsMoreBatches) {
          setState(() {
            _hardwareProgress = HardwareConsolidationProgress(
              targetNotesMax: signed.consolidationTargetNotesMax!,
              remainingSpendable: signed.consolidationRemainingSpendable!,
              pendingOutputs: signed.consolidationPriorPendingOutputsCount + 1,
            );
            _error = context.l10n.sendConsolidateStatusMoreBatchesNotice;
          });
          return;
        }
        outcome = ConsolidateNotesModalOutcome.completed;
      } else {
        return;
      }
    }

    if (!mounted) return;
    if (outcome == ConsolidateNotesModalOutcome.requote) {
      setState(() {
        _txLimitExceeded = null;
        _error = null;
      });
      if (_isMaxMode) {
        _scheduleMaxEstimate(immediate: true);
      } else {
        unawaited(_validateAmount());
      }
      return;
    }
    final blockingNotice = outcome.blockingNotice(context.l10n);
    if (blockingNotice != null) {
      setState(() {
        _txLimitExceeded = null;
        _isMaxMode = false;
        _maxQuote = null;
        _isResolvingMax = false;
        _amountError = null;
        _error = blockingNotice;
      });
      return;
    }
    if (outcome == ConsolidateNotesModalOutcome.completed) {
      if (_isMaxMode) {
        // Do not immediately recompute Send Max against the temporarily
        // reduced unconfirmed balance after broadcasting consolidation batches.
        setState(() {
          _txLimitExceeded = null;
          _isMaxMode = false;
          _maxQuote = null;
          _isResolvingMax = false;
          _error = context.l10n.sendConsolidateSentWaitMaxNotice(
            kNoteConsolidationConfirmations,
          );
        });
      } else {
        setState(() {
          _error = null;
          _txLimitExceeded = null;
        });
        if (_amountText.trim().isNotEmpty) {
          unawaited(_validateAmount());
        }
      }
    }
  }

  Future<void> _openReview() async {
    final existingLimit = _txLimitExceeded;
    if (existingLimit != null && existingLimit.consolidatable) {
      await _openConsolidateNotesModal(existingLimit);
      return;
    }
    final syncNotifier = ref.read(syncProvider.notifier);
    final proposalAccountUuid = widget.activeAccountUuid;
    final recipientRevision = _addressSeq;
    final amountRevision = _validateSeq;
    final proposalNetwork = ref.read(rpcEndpointProvider).networkName;
    setState(() {
      _isSending = true;
      _error = null;
      _txLimitExceeded = null;
    });

    BigInt? activeProposalId;
    var pushedReview = false;

    try {
      final address = _addressController.text.trim();
      final amountZatoshi = parseZecAmount(_amountText.trim());

      if (_isResolvingMax) {
        setState(() {
          _error = context.l10n.sendCalculatingMax;
          _isSending = false;
        });
        return;
      }

      if (!_hasValidAddress) {
        setState(() {
          _error = context.l10n.sendEnterValidAddress;
          _isSending = false;
        });
        return;
      }

      if (amountZatoshi == null || amountZatoshi <= BigInt.zero) {
        setState(() {
          _error = context.l10n.sendInvalidAmount;
          _isSending = false;
        });
        return;
      }

      if (_memoError != null) {
        setState(() {
          _error = _memoError;
          _isSending = false;
        });
        return;
      }

      // A current native Max quote can exceed the carried display balance.
      // Proposal creation still checks that its inputs remain spendable.
      final available = _availableBalanceForCurrentAddress;
      if (amountZatoshi > available && !_hasCurrentMaxQuote) {
        setState(() {
          _error = _insufficientBalanceSentenceText;
          _isSending = false;
        });
        return;
      }

      final memo = _effectiveMemo;

      // Step 1: Propose transfer
      log('Send: proposing transfer');
      final accountUuid = widget.activeAccountUuid;
      if (accountUuid == null) {
        setState(() {
          _error = context.l10n.commonNoActiveAccount;
          _isSending = false;
        });
        return;
      }
      // A payment request that was edited rather than accepted as-is keeps
      // its framing — but only while the recipient is still the one the
      // request named. Retype the address and this is an ordinary send again.
      final request = _activePaymentRequest(address);
      final reviewArgs = await proposeSendTransfer(
        prepareHardwareKeys: true,
        ref: ref,
        loadDbPath: ref.read(sendWalletDbPathProvider),
        accountUuid: accountUuid,
        fundingPool: _fundingPool,
        sendFlowId: _sendFlowId,
        address: address,
        addressType: _addressType,
        requiresTransparentInputs: _requiresTransparentInputs,
        texAddress: _texAddress,
        amountZatoshi: amountZatoshi,
        memo: memo.isNotEmpty ? memo : null,
        isPaymentRequest: request != null,
        requestedBy: request?.label,
        requestedAmountZatoshi: parseZecAmount(request?.amountText ?? ''),
      );
      activeProposalId = reviewArgs.proposalId;

      if (!mounted ||
          recipientRevision != _addressSeq ||
          amountRevision != _validateSeq ||
          proposalAccountUuid != widget.activeAccountUuid ||
          proposalNetwork != ref.read(rpcEndpointProvider).networkName) {
        return;
      }
      setState(() => _isSending = false);
      ref.read(sendStatusRoutePayloadProvider.notifier).retain(reviewArgs);
      pushedReview = true;
      await context.push(
        sendReviewRouteLocation(reviewArgs.sendFlowId),
        extra: reviewArgs,
      );
    } catch (e) {
      log('Send: review preparation error: $e');
      if (!mounted ||
          recipientRevision != _addressSeq ||
          amountRevision != _validateSeq) {
        return;
      }
      final txLimit = parseTxLimitExceededError(e);
      if (txLimit != null && _tooManyOldNotes) {
        setState(() {
          _amountError = _insufficientBalanceIncludingFeeText;
          _isSending = false;
        });
        return;
      }
      if (txLimit != null) {
        setState(() {
          _txLimitExceeded = txLimit;
          _error = friendlyTxLimitExceededMessage(context.l10n, txLimit);
          _isSending = false;
        });
        if (txLimit.consolidatable) {
          unawaited(_openConsolidateNotesModal(txLimit));
        }
        return;
      }
      setState(() {
        _globalError = SendErrorMessage.proposal(
          context.l10n,
          e,
          fromVault: _fromVault,
        );
        _isSending = false;
      });
    } finally {
      if (activeProposalId != null && !pushedReview) {
        await discardSendProposal(
          proposalId: activeProposalId,
          sendFlowId: _sendFlowId,
          logContext: 'Send(review not opened)',
          syncNotifier: syncNotifier,
          accountUuid: proposalAccountUuid!,
        );
      }
      if (mounted && !pushedReview) setState(() => _isSending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(rpcEndpointProvider.select((v) => v.networkName), (
      previous,
      next,
    ) {
      if (previous == next) return;
      _handleAddressChanged();
    });

    ref.listen<double?>(zecLiveUsdUnitPriceProvider, (previous, next) {
      if (previous == next || !mounted) return;
      _handleZecUsdPriceChanged(next);
    });
    ref.listen<List<AddressBookContact>?>(
      addressBookProvider.select((value) => value.value?.contacts),
      (previous, next) {
        if (identical(previous, next)) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _refreshAddressAutocompleteOptions();
        });
      },
    );
    // Funds that start or stop confirming change what an amount above the
    // spendable balance means, without changing that balance.
    ref.listen(waitForFunding(widget.activeAccountUuid, _funding), (
      previous,
      next,
    ) {
      if (previous == next || _isMaxMode) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // An amount that already fits is unaffected, and is not re-quoted.
        if (!mounted ||
            _isMaxMode ||
            _amountError == null ||
            _amountText.trim().isEmpty) {
          return;
        }
        _validateAmount();
      });
    });

    final available = _availableBalanceForCurrentAddress;
    final visibleSpendableText = ZecAmount.fromZatoshi(
      available,
    ).pretty(denomStyle: ZecDenomStyle.upper).toString();
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final spendableText = hideAmountIfPrivacyMode(
      visibleSpendableText,
      privacyModeEnabled: privacyModeEnabled,
    );
    final colors = context.colors;
    final addressBookContacts =
        ref.watch(addressBookProvider).value?.contacts ??
        const <AddressBookContact>[];
    final sendFieldLabelStyle = AppTypography.labelLarge.copyWith(
      color: colors.text.secondary,
    );
    final zecUsdUnitPrice = ref.watch(zecLiveUsdUnitPriceProvider);
    final amountZatoshi = parseZecAmount(_amountText.trim());
    final amountConversionText = _amountConversionText(
      amountZatoshi: amountZatoshi,
      zecUsdUnitPrice: zecUsdUnitPrice,
    );
    final amountConversionLoading =
        amountConversionText == null &&
        !_amountInputIsUsd &&
        amountZatoshi != null &&
        amountZatoshi > BigInt.zero;
    final amountHasVisibleText = _amountController.text.trim().isNotEmpty;
    final amountValueColor = _showAmountError
        ? colors.text.destructive
        : amountHasVisibleText
        ? colors.text.accent
        : colors.text.muted;
    final amountValueStyle = AppTypography.labelLarge.copyWith(
      color: _showAmountError ? colors.text.destructive : colors.text.accent,
    );
    final amountAffixStyle = AppTypography.labelLarge.copyWith(
      color: amountValueColor,
    );
    final amountIconColor = _showAmountError
        ? colors.icon.destructive
        : amountHasVisibleText
        ? colors.icon.accent
        : colors.icon.regular;
    final amountIconName = _amountInputIsUsd
        ? AppIcons.moneyBag
        : AppIcons.zcash;

    _addressController.edgeHighlightColor = null;

    final addressTone = switch (_addressType) {
      _ when _recipientIssue != null => AppTextFieldTone.destructive,
      'invalid' || 'error' => AppTextFieldTone.destructive,
      _ => AppTextFieldTone.neutral,
    };
    // Live contact-match feedback: when the entered address is valid and
    // matches a saved contact (or one of the user's own accounts — the same
    // resolution the review screen shows), surface the name under the field
    // so the user knows the pasted/typed address is the intended one.
    // Validation messages keep priority over the match line.
    String? matchedRecipientName;
    if (_hasValidAddress) {
      final recipient = sendReviewRecipientFor(
        contacts: addressBookContacts,
        address: _addressController.text.trim(),
        ownAccounts: ref.watch(ownAccountAddressesProvider).value ?? const {},
      );
      if (recipient is SendReviewContactRecipient) {
        matchedRecipientName = recipient.name;
      }
    }
    final addressMessage =
        _recipientIssue?.text(context.l10n) ??
        switch (_addressType) {
          // A wrong-network address is well-formed, so "Invalid address" would
          // send the user hunting for a typo that is not there.
          'invalid' =>
            _addressWrongNetwork
                ? context.l10n.sendRecipientWrongNetwork
                : isZcashPaymentLink(_addressController.text)
                ? context.l10n.sendRecipientUnreadableRequestLink
                : context.l10n.sendInvalidAddress,
          'error' => context.l10n.sendAddressValidationFailed,
          _ =>
            matchedRecipientName ??
                (_addressType == 'quantum_safe'
                    ? context.l10n.poolQuantumSafe
                    : null),
        };
    final hasAddressMessage = addressMessage?.trim().isNotEmpty ?? false;
    final addressMessageIcon = switch (_addressType) {
      _
          when _recipientIssue != null ||
              _addressType == 'invalid' ||
              _addressType == 'error' =>
        AppIcon(AppIcons.warning, size: 16, color: colors.text.destructive),
      _ =>
        matchedRecipientName == null
            ? null
            : AppIcon(AppIcons.user, size: 16, color: colors.icon.brandCrimson),
    };
    final addressHasText = _addressController.text.trim().isNotEmpty;
    final addressLeadingIcon = switch (_addressType) {
      'unified' || 'sapling' => AppIcons.shieldKeyhole,
      'quantum_safe' => AppIcons.postQuantum,
      'transparent' || 'tex' => AppIcons.transparentBalance,
      _ => AppIcons.plane,
    };
    final addressLeadingColor = switch (_addressType) {
      'unified' || 'sapling' => colors.icon.brandCrimson,
      'transparent' || 'tex' || 'quantum_safe' => colors.icon.muted,
      _ => addressHasText ? colors.icon.accent : colors.icon.regular,
    };
    final hideMemoControls =
        _isTransparentLikeAddress ||
        (_funding != SendFunding.shielded && _memoController.text.isEmpty);
    final upgradeFirst = _watchUpgradeFirst()?.move;
    final showMemoPrompt =
        !hideMemoControls && !_messageExpanded && _memoController.text.isEmpty;
    final VoidCallback? memoPromptOnTap = _isShieldedAddress
        ? () {
            setState(() {
              _messageExpanded = true;
            });
            _memoFocusNode.requestFocus();
          }
        : null;

    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppPaneToolbar(
                  leading: _fromVault
                      ? AppBackLink(
                          label: context.l10n.commonBack,
                          onTap: () => returnToQuantumSafeStorage(context),
                        )
                      : const AppRouteBackLink(
                          key: ValueKey('send_pane_back_button'),
                          minWidth: 60,
                        ),
                ),
                Expanded(
                  child: widget.walletAsync.when(
                    loading: () =>
                        const Center(child: CircularProgressIndicator()),
                    error: (err, _) => Center(
                      child: Text(
                        context.l10n.sendLoadError('$err'),
                        style: AppTypography.bodyMedium.copyWith(
                          color: context.colors.text.destructive,
                        ),
                      ),
                    ),
                    data: (_) => _SendComposeLayout(
                      reviewButton: _needsKeys
                          ? KeystoneKeyRequestButton(
                              accountUuid: widget.activeAccountUuid!,
                              onShared: _keysShared,
                            )
                          : AppButton(
                              key: const ValueKey('send_review_button'),
                              onPressed: _canConsolidateCurrentLimit
                                  ? () => unawaited(
                                      _openConsolidateNotesModal(
                                        _txLimitExceeded!,
                                      ),
                                    )
                                  : _canReview
                                  ? _openReview
                                  // The payment waits below and is still
                                  // filled in when the move is out.
                                  : upgradeFirst != null
                                  ? () => unawaited(
                                      context.push(upgradeFirst.introRoute),
                                    )
                                  : null,
                              variant: AppButtonVariant.primary,
                              minWidth: _SendComposeLayout.reviewButtonWidth,
                              constrainContent: true,
                              trailing:
                                  _isSending || _canConsolidateCurrentLimit
                                  ? null
                                  : const AppIcon(AppIcons.chevronForward),
                              child: _isSending
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(
                                      _canConsolidateCurrentLimit
                                          ? context.l10n.sendConsolidateAction
                                          : upgradeFirst != null
                                          ? context.l10n.sendUpgradeOldFunds
                                          : _reviewButtonLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                            ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          RawAutocomplete<AddressBookContact>(
                            textEditingController: _addressController,
                            focusNode: _addressFocusNode,
                            displayStringForOption: (contact) => contact.label,
                            optionsViewOpenDirection:
                                OptionsViewOpenDirection.down,
                            optionsBuilder: (value) {
                              if (value.text.trim().isEmpty) {
                                return const <AddressBookContact>[];
                              }
                              return filterAddressBookContacts(
                                addressBookContacts,
                                query: value.text,
                                networks: const {AddressBookNetwork.zcash},
                              );
                            },
                            onSelected: _selectContact,
                            optionsViewBuilder:
                                (context, onSelected, options) => Padding(
                                  padding: const EdgeInsets.only(
                                    top: AppSpacing.xs,
                                  ),
                                  child: _SendContactAutocompleteOptions(
                                    contacts: options.toList(growable: false),
                                    highlightedIndex:
                                        AutocompleteHighlightedOption.of(
                                          context,
                                        ),
                                    onSelected: onSelected,
                                  ),
                                ),
                            fieldViewBuilder:
                                (
                                  context,
                                  controller,
                                  focusNode,
                                  onFieldSubmitted,
                                ) => Focus(
                                  canRequestFocus: false,
                                  skipTraversal: true,
                                  onKeyEvent: (node, event) {
                                    if (event is KeyDownEvent &&
                                        (event.logicalKey ==
                                                LogicalKeyboardKey.enter ||
                                            event.logicalKey ==
                                                LogicalKeyboardKey
                                                    .numpadEnter)) {
                                      onFieldSubmitted();
                                      return KeyEventResult.handled;
                                    }
                                    return KeyEventResult.ignored;
                                  },
                                  child: AppTextField(
                                    key: const ValueKey('send_address_field'),
                                    label: context.l10n.sendRecipientLabel,
                                    labelStyle: sendFieldLabelStyle,
                                    rightSlot: _SendContactsLabelButton(
                                      label: context.l10n.commonContacts,
                                      onTap: _openContactPicker,
                                    ),
                                    tone: addressTone,
                                    borderColor:
                                        addressTone ==
                                            AppTextFieldTone.destructive
                                        ? colors.border.utilityDestructive
                                        : null,
                                    focusNode: focusNode,
                                    controller: controller,
                                    hintText: context.l10n.sendRecipientHint,
                                    leading: AppIcon(
                                      addressLeadingIcon,
                                      size: 20,
                                      color: addressLeadingColor,
                                    ),
                                    messageText: addressMessage,
                                    messageIcon: addressMessageIcon,
                                    inputFormatters: [
                                      sendRecipientInputFormatter(context),
                                    ],
                                    onChanged: _handleAddressEdited,
                                    onSubmitted: (_) => onFieldSubmitted(),
                                    keyboardType: TextInputType.text,
                                    showClearButton: true,
                                    onClear: () {
                                      _addressSeq++;
                                      _maxDebounceTimer?.cancel();
                                      setState(() {
                                        _addressType = '';
                                        _texAddress = null;
                                        _requiresTransparentInputs = false;
                                        _addressWrongNetwork = false;
                                        _error = null;
                                        _txLimitExceeded = null;
                                        if (_isMaxMode) {
                                          _validateSeq++;
                                          _maxSeq++;
                                          _maxQuote = null;
                                          _isResolvingMax = false;
                                          _amountError = '';
                                        }
                                      });
                                      if (!_isMaxMode) {
                                        _validateAmount();
                                      }
                                    },
                                  ),
                                ),
                          ),
                          SizedBox(
                            height: _recipientTarget.canRequireTransparentInputs
                                ? AppSpacing.xs +
                                      (hasAddressMessage
                                          ? _singleLineFieldOverlayReserve
                                          : 0)
                                : _singleLineFieldOverlayReserve,
                          ),
                          if (_recipientTarget.canRequireTransparentInputs)
                            Padding(
                              padding: const EdgeInsets.only(
                                bottom: AppSpacing.s,
                              ),
                              child: TransparentInputsOption(
                                fromVault: _fromVault,
                                value: _requiresTransparentInputs,
                                onChanged: _isSending
                                    ? null
                                    : _setRequiresTransparentInputs,
                              ),
                            ),
                          const SizedBox(height: _singleLineFieldGap),
                          AppTextField(
                            key: const ValueKey('send_amount_field'),
                            label: context.l10n.commonAmount,
                            labelStyle: sendFieldLabelStyle,
                            tone: _showAmountError
                                ? AppTextFieldTone.destructive
                                : AppTextFieldTone.neutral,
                            borderColor: _showAmountError
                                ? colors.border.utilityDestructive
                                : null,
                            focusNode: _amountFocusNode,
                            controller: _amountController,
                            hintText: '0',
                            textStyle: amountValueStyle,
                            hintStyle: AppTypography.labelLarge.copyWith(
                              color: _showAmountError
                                  ? colors.text.destructive
                                  : colors.text.muted,
                            ),
                            leading: AppIcon(
                              amountIconName,
                              size: 20,
                              color: amountIconColor,
                            ),
                            inlinePrefixText: _amountInputIsUsd ? r'$' : null,
                            inlinePrefixStyle: amountAffixStyle,
                            inlineSuffixText: _amountInputIsUsd
                                ? null
                                : kZcashDefaultCurrencyTicker,
                            inlineSuffixStyle: amountAffixStyle,
                            rightSlot: _SendMaxBalanceControl(
                              spendableText: spendableText,
                              showSpendable: _fromVault
                                  ? widget.poolBalances?.$2 != null
                                  : widget.hasDisplayBalance,
                              funding: _funding,
                              spendableWaitAccountUuid:
                                  ref
                                          .watch(
                                            waitForFunding(
                                              widget.activeAccountUuid,
                                              _funding,
                                            ),
                                          )
                                          ?.hasWait ==
                                      true
                                  ? widget.activeAccountUuid
                                  : null,
                              onMaxPressed: _isResolvingMax
                                  ? null
                                  : _activateMaxMode,
                            ),
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            inputFormatters: [
                              const CommaToDotInputFormatter(),
                              DecimalAmountInputFormatter(
                                maxFractionDigits: _amountInputIsUsd ? 2 : 8,
                                maxLength: _amountInputIsUsd ? 12 : 17,
                              ),
                            ],
                            onChanged: (_) => _handleAmountChanged(),
                            showClearButton: true,
                            onClear: () {
                              _maxDebounceTimer?.cancel();
                              _validateSeq++;
                              _maxSeq++;
                              setState(() {
                                _amountText = '';
                                _fiatAmountText = '';
                                _isMaxMode = false;
                                _isResolvingMax = false;
                                _maxQuote = null;
                                _amountError = '';
                                _error = null;
                                _txLimitExceeded = null;
                              });
                            },
                          ),
                          _SendAmountSubRows(
                            errorText: _showAmountError
                                ? _amountErrorText(privacyModeEnabled)
                                : null,
                            conversionText: amountConversionText,
                            conversionLoading: amountConversionLoading,
                            onConversionTap: _toggleAmountInputMode,
                            conversionEnabled:
                                _amountInputIsUsd || zecUsdUnitPrice != null,
                            enterUsdMode: !_amountInputIsUsd,
                          ),
                          const SizedBox(height: _singleLineFieldGap),
                          if (!hideMemoControls) ...[
                            if (showMemoPrompt) ...[
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: AppSpacing.xs,
                                ),
                                child: _SendAddMessageCard(
                                  onTap: memoPromptOnTap,
                                ),
                              ),
                            ] else ...[
                              AppTextField(
                                key: const ValueKey('send_memo_field'),
                                label: context.l10n.commonMessage,
                                labelStyle: sendFieldLabelStyle,
                                tone: _memoError != null
                                    ? AppTextFieldTone.destructive
                                    : AppTextFieldTone.neutral,
                                borderColor: _memoError != null
                                    ? colors.border.utilityDestructive
                                    : null,
                                focusNode: _memoFocusNode,
                                controller: _memoController,
                                hintText: context.l10n.commonAddAMessage,
                                leading: AppIcon(
                                  AppIcons.scroll,
                                  size: 20,
                                  color: colors.icon.regular,
                                ),
                                rightSlot: Text(
                                  '$_memoLength/512',
                                  style: AppTypography.labelMedium.copyWith(
                                    color: _memoError != null
                                        ? colors.text.destructive
                                        : colors.text.secondary,
                                  ),
                                ),
                                messageText: _memoError,
                                messageIcon: _memoError != null
                                    ? AppIcon(
                                        AppIcons.warning,
                                        size: 16,
                                        color: colors.text.destructive,
                                      )
                                    : null,
                                minLines: 6,
                                maxLines: 6,
                                scrollController: _memoScrollController,
                                textStyle: AppTypography.bodyMedium.copyWith(
                                  color: colors.text.accent,
                                ),
                                onChanged: (_) => setState(() {
                                  _error = null;
                                  _txLimitExceeded = null;
                                }),
                                showClearButton: true,
                                clearButtonRequiresText: false,
                                clearButtonSemanticLabel:
                                    context.l10n.commonCloseMessage,
                                onClear: () {
                                  setState(() {
                                    _messageExpanded = false;
                                    _error = null;
                                    _txLimitExceeded = null;
                                  });
                                  if (_isMaxMode) {
                                    _scheduleMaxEstimate();
                                  } else {
                                    _validateAmount();
                                  }
                                },
                              ),
                              const SizedBox(
                                height: _multilineFieldOverlayReserve,
                              ),
                            ],
                          ],
                          if (_globalError case final error?) ...[
                            const SizedBox(height: AppSpacing.xs),
                            _SendGlobalError(
                              message: error.text(
                                privacyModeEnabled: privacyModeEnabled,
                              ),
                            ),
                          ],
                          if (_globalError == null &&
                              _ctaWarningText != null) ...[
                            const SizedBox(height: AppSpacing.xs),
                            _SendGlobalError(
                              key: const ValueKey('send_cta_warning'),
                              message: _ctaWarningText!,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (_contactPickerOpen)
              AppPaneModalOverlay(
                onDismiss: _closeContactPicker,
                child: Material(
                  type: MaterialType.transparency,
                  child: AddressBookContactPickerModal(
                    title: context.l10n.sendContactPickerTitle,
                    networks: const [AddressBookNetwork.zcash],
                    emptyTitle: context.l10n.sendContactPickerEmpty,
                    onSelected: _selectContact,
                    onCancel: _closeContactPicker,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SendComposeLayout extends StatelessWidget {
  const _SendComposeLayout({required this.child, required this.reviewButton});

  static const contentWidth = 420.0;
  static const fieldsWidth = 396.0;
  static const reviewButtonWidth = 196.0;
  static const _containerHorizontalPadding = AppSpacing.s;
  static const _containerVerticalPadding = AppSpacing.sm;
  static const _sectionGap = 32.0;
  static const _fieldsVerticalPadding = AppSpacing.xs;

  final Widget child;
  final Widget reviewButton;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : null;
        final minHeight = height == null
            ? 0.0
            : height < (_containerVerticalPadding * 2)
            ? 0.0
            : height - (_containerVerticalPadding * 2);

        return Center(
          child: SizedBox(
            width: contentWidth,
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _containerHorizontalPadding,
                vertical: _containerVerticalPadding,
              ),
              child: SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: minHeight),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const _SendTitle(),
                      const SizedBox(height: _sectionGap),
                      SizedBox(
                        width: fieldsWidth,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: _fieldsVerticalPadding,
                          ),
                          child: child,
                        ),
                      ),
                      const SizedBox(height: _sectionGap),
                      SizedBox(width: reviewButtonWidth, child: reviewButton),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SendTitle extends StatelessWidget {
  const _SendTitle();

  @override
  Widget build(BuildContext context) {
    return Text(
      context.l10n.sendTitle(kZcashDefaultCurrencyTicker),
      style: AppTypography.headlineLarge.copyWith(
        color: context.colors.text.accent,
      ),
      textAlign: TextAlign.center,
    );
  }
}

class _SendContactAutocompleteOptions extends StatefulWidget {
  const _SendContactAutocompleteOptions({
    required this.contacts,
    required this.highlightedIndex,
    required this.onSelected,
  });

  final List<AddressBookContact> contacts;
  final int highlightedIndex;
  final ValueChanged<AddressBookContact> onSelected;

  @override
  State<_SendContactAutocompleteOptions> createState() =>
      _SendContactAutocompleteOptionsState();
}

class _SendContactAutocompleteOptionsState
    extends State<_SendContactAutocompleteOptions> {
  static const _rowHeight = 44.0;
  static const _rowGap = AppSpacing.xxs;
  static const _visibleRows = 4;
  static const _listPadding = AppSpacing.xxs;
  static const _scrollbarTrackWidth = 12.0;
  static const _outerVerticalPadding = AppSpacing.xs;

  final ScrollController _scrollController = ScrollController();
  bool _canScroll = false;

  @override
  void initState() {
    super.initState();
    _scheduleCanScrollUpdate();
  }

  @override
  void didUpdateWidget(covariant _SendContactAutocompleteOptions oldWidget) {
    super.didUpdateWidget(oldWidget);
    final contactsChanged = !_sameContactSequence(
      oldWidget.contacts,
      widget.contacts,
    );
    if (oldWidget.highlightedIndex != widget.highlightedIndex ||
        contactsChanged) {
      _scheduleCanScrollUpdate();
      _scheduleHighlightedOptionScroll();
    }
  }

  bool _sameContactSequence(
    List<AddressBookContact> previous,
    List<AddressBookContact> next,
  ) {
    if (previous.length != next.length) return false;
    for (var index = 0; index < previous.length; index++) {
      if (previous[index].id != next[index].id) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleCanScrollUpdate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final nextCanScroll = _scrollController.position.maxScrollExtent > 0;
      if (_canScroll == nextCanScroll) return;
      setState(() => _canScroll = nextCanScroll);
    });
  }

  void _scheduleHighlightedOptionScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_scrollController.hasClients ||
          widget.contacts.isEmpty) {
        return;
      }
      final index = widget.highlightedIndex
          .clamp(0, widget.contacts.length - 1)
          .toInt();
      final rowTop = _listPadding + index * (_rowHeight + _rowGap);
      final rowBottom = rowTop + _rowHeight;
      final viewportTop = _scrollController.offset;
      final viewportBottom =
          viewportTop + _scrollController.position.viewportDimension;

      double? nextOffset;
      if (rowTop < viewportTop) {
        nextOffset = rowTop;
      } else if (rowBottom > viewportBottom) {
        nextOffset = rowBottom - _scrollController.position.viewportDimension;
      }
      if (nextOffset == null) return;
      _scrollController.jumpTo(
        nextOffset.clamp(0.0, _scrollController.position.maxScrollExtent),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final optionCount = widget.contacts.length;
    if (optionCount == 0) return const SizedBox.shrink();
    final visibleCount = optionCount < _visibleRows
        ? optionCount
        : _visibleRows;
    final gapCount = visibleCount - 1;
    final listHeight =
        _listPadding * 2 + visibleCount * _rowHeight + gapCount * _rowGap;
    final popoverHeight = listHeight + _outerVerticalPadding * 2;

    return SizedBox(
      key: const ValueKey('send_contact_autocomplete_options'),
      width: _SendComposeLayout.fieldsWidth,
      height: popoverHeight,
      child: DecoratedBox(
        key: const ValueKey('send_contact_autocomplete_surface'),
        decoration: BoxDecoration(
          color: colors.background.ground,
          borderRadius: BorderRadius.circular(AppRadii.medium),
          border: Border.all(
            color: colors.border.subtle,
            strokeAlign: BorderSide.strokeAlignInside,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0F000000),
              blurRadius: 8,
              offset: Offset(0, 2),
            ),
            BoxShadow(
              color: Color(0x08000000),
              blurRadius: 12,
              offset: Offset(0, -6),
            ),
            BoxShadow(
              color: Color(0x14000000),
              blurRadius: 28,
              offset: Offset(0, 14),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xxs,
            vertical: _outerVerticalPadding,
          ),
          child: ScrollbarTheme(
            data: ScrollbarThemeData(
              thumbColor: WidgetStatePropertyAll(
                colors.text.muted.withValues(alpha: 0.55),
              ),
              radius: const Radius.circular(AppRadii.full),
              thickness: const WidgetStatePropertyAll(6),
              mainAxisMargin: 3,
              crossAxisMargin: 3,
            ),
            child: Scrollbar(
              key: const ValueKey('send_contact_autocomplete_scrollbar'),
              controller: _scrollController,
              thumbVisibility: _canScroll,
              child: Row(
                children: [
                  Expanded(
                    child: ScrollConfiguration(
                      behavior: ScrollConfiguration.of(
                        context,
                      ).copyWith(scrollbars: false),
                      child: ListView.builder(
                        key: const ValueKey('send_contact_autocomplete_list'),
                        controller: _scrollController,
                        padding: const EdgeInsets.all(_listPadding),
                        itemCount: optionCount,
                        itemBuilder: (context, index) {
                          final contact = widget.contacts[index];
                          return Padding(
                            padding: EdgeInsets.only(
                              bottom: index == optionCount - 1 ? 0 : _rowGap,
                            ),
                            child: _SendContactAutocompleteRow(
                              key: ValueKey(
                                'send_contact_autocomplete_${contact.id}',
                              ),
                              contact: contact,
                              highlighted: index == widget.highlightedIndex,
                              onTap: () => widget.onSelected(contact),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  if (_canScroll) const SizedBox(width: _scrollbarTrackWidth),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SendContactAutocompleteRow extends StatefulWidget {
  const _SendContactAutocompleteRow({
    required this.contact,
    required this.highlighted,
    required this.onTap,
    super.key,
  });

  final AddressBookContact contact;
  final bool highlighted;
  final VoidCallback onTap;

  @override
  State<_SendContactAutocompleteRow> createState() =>
      _SendContactAutocompleteRowState();
}

class _SendContactAutocompleteRowState
    extends State<_SendContactAutocompleteRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final selected = widget.highlighted || _hovered;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: _SendContactAutocompleteOptionsState._rowHeight,
          decoration: BoxDecoration(
            color: selected ? colors.background.base : null,
            borderRadius: BorderRadius.circular(AppRadii.xSmall),
          ),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
          child: Row(
            children: [
              AppProfilePicture(
                profilePictureId: widget.contact.profilePictureId,
                size: AppProfilePictureSize.large,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.contact.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.labelMedium.copyWith(
                        color: colors.text.accent,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      _sendContactAddressPreview(widget.contact.address),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.labelMedium.copyWith(
                        color: colors.text.secondary,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _sendContactAddressPreview(String address) {
  const leadingLength = 13;
  const trailingLength = 11;
  const separator = ' ... ';
  final trimmed = address.trim();
  if (trimmed.length <= leadingLength + trailingLength + separator.length) {
    return trimmed;
  }
  return '${trimmed.substring(0, leadingLength)}$separator' // l10n-ignore: address truncation format
      '${trimmed.substring(trimmed.length - trailingLength)}';
}

class _SendContactsLabelButton extends StatefulWidget {
  const _SendContactsLabelButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  State<_SendContactsLabelButton> createState() =>
      _SendContactsLabelButtonState();
}

class _SendContactsLabelButtonState extends State<_SendContactsLabelButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final color = _hovered ? colors.text.accent : colors.text.secondary;
    return Semantics(
      button: true,
      label: context.l10n.sendOpenContacts,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: GestureDetector(
          key: const ValueKey('send_contacts_button'),
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.only(left: AppSpacing.xs),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.label,
                  style: AppTypography.labelLarge.copyWith(color: color),
                ),
                const SizedBox(width: AppSpacing.xxs),
                AppIcon(AppIcons.chevronForward, size: 16, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }
}

/// "Use Max" with the balance it fills, and a help icon whose tooltip
/// explains why that balance can be below the total. While funds are
/// confirming, a clock takes the icon's place and opens their breakdown.
class _SendMaxBalanceControl extends StatelessWidget {
  const _SendMaxBalanceControl({
    required this.spendableText,
    required this.onMaxPressed,
    this.showSpendable = true,
    this.spendableWaitAccountUuid,
    required this.funding,
  });

  /// The spendable balance, already masked in privacy mode.
  final String spendableText;
  final VoidCallback? onMaxPressed;
  final bool showSpendable;

  /// The account whose funds are still confirming, or null when none are.
  final String? spendableWaitAccountUuid;
  final SendFunding funding;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final waitAccountUuid = spendableWaitAccountUuid;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          label: l10n.sendUseMaxSemantics(spendableText),
          child: MouseRegion(
            cursor: onMaxPressed == null
                ? SystemMouseCursors.basic
                : SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onMaxPressed,
              child: ExcludeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.sendUseMax,
                      style: AppTypography.labelLarge.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                    if (showSpendable) ...[
                      const SizedBox(width: AppSpacing.xxs),
                      Text(
                        spendableText,
                        key: const ValueKey('send_max_spendable'),
                        style: AppTypography.labelLarge.copyWith(
                          color: colors.text.accent,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.xxs),
        if (waitAccountUuid != null)
          SendSpendableWaitButton(
            accountUuid: waitAccountUuid,
            funding: funding,
          )
        else
          AppTooltip(
            key: const ValueKey('send_spendable_tooltip'),
            richMessage: TextSpan(
              children: [
                TextSpan(
                  text: l10n.sendSpendableTooltipTitle,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text:
                      '\n\n${funding == SendFunding.vault ? l10n.sendSpendableVaultTooltipBody : l10n.sendSpendableTooltipBody}',
                ),
              ],
            ),
            child: SizedBox(
              width: 16,
              height: 16,
              child: Center(
                child: AppIcon(
                  AppIcons.help,
                  size: 16,
                  color: colors.icon.muted,
                  semanticLabel: l10n.sendSpendableInfoLabel,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _SendAmountSubRows extends StatelessWidget {
  const _SendAmountSubRows({
    required this.errorText,
    required this.conversionText,
    required this.conversionLoading,
    required this.onConversionTap,
    required this.conversionEnabled,
    required this.enterUsdMode,
  });

  static const _topGap = AppSpacing.xxs;
  static const _rowHeight = 24.0;

  final String? errorText;
  final String? conversionText;
  final bool conversionLoading;
  final VoidCallback onConversionTap;
  final bool conversionEnabled;
  final bool enterUsdMode;

  @override
  Widget build(BuildContext context) {
    final hasError = errorText != null && errorText!.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: _topGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A long error, such as a hardware wallet's coin limit, wraps.
          if (hasError)
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: _rowHeight),
              child: _SendAmountErrorRow(text: errorText!),
            ),
          SizedBox(
            height: _rowHeight,
            child: _SendAmountConversionRow(
              text: conversionText,
              loading: conversionLoading,
              onTap: onConversionTap,
              enabled: conversionEnabled,
              enterUsdMode: enterUsdMode,
            ),
          ),
        ],
      ),
    );
  }
}

class _SendAmountErrorRow extends StatelessWidget {
  const _SendAmountErrorRow({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xxs),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppIcon(AppIcons.warning, size: 16, color: colors.text.destructive),
            const SizedBox(width: AppSpacing.xxs),
            Flexible(
              child: Text(
                text,
                key: const ValueKey('send_amount_error_text'),
                style: AppTypography.labelMedium.copyWith(
                  color: colors.text.destructive,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SendAmountConversionRow extends StatelessWidget {
  const _SendAmountConversionRow({
    required this.text,
    required this.loading,
    required this.onTap,
    required this.enabled,
    required this.enterUsdMode,
  });

  final String? text;
  final bool loading;
  final VoidCallback onTap;
  final bool enabled;
  final bool enterUsdMode;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final content = Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xxs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(
            AppIcons.doubleArrowVertical,
            size: 16,
            color: enabled ? colors.icon.muted : colors.icon.disabled,
          ),
          const SizedBox(width: AppSpacing.xxs),
          if (loading) ...[
            Text(
              r'$',
              style: AppTypography.labelLarge.copyWith(
                color: colors.text.muted,
                fontWeight: FontWeight.w400,
              ),
            ),
            const SizedBox(width: AppSpacing.xxs),
            const AmountPriceLoadingBar(
              key: ValueKey('send_amount_price_loading'),
            ),
          ] else
            Text(
              text ?? r'$ 0',
              key: const ValueKey('send_amount_conversion_text'),
              style: AppTypography.labelLarge.copyWith(
                color: enabled ? colors.text.muted : colors.text.disabled,
                fontWeight: FontWeight.w400,
              ),
            ),
        ],
      ),
    );

    return Align(
      alignment: AlignmentDirectional.topStart,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: context.l10n.commonEnterAmountIn(
          enterUsdMode
              ? 'USD' // l10n-ignore: currency code
              : kZcashDefaultCurrencyTicker,
        ),
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          child: GestureDetector(
            key: const ValueKey('send_amount_mode_toggle'),
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? onTap : null,
            child: content,
          ),
        ),
      ),
    );
  }
}

class _SendAddMessageCard extends StatelessWidget {
  const _SendAddMessageCard({this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final card = Container(
      key: const ValueKey('send_add_memo_card'),
      width: double.infinity,
      height: 128,
      decoration: BoxDecoration(
        color: colors.surface.input.primary,
        borderRadius: BorderRadius.circular(AppRadii.medium),
        boxShadow: _sendInputSurfaceShadow(colors),
      ),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(AppIcons.scroll, size: 16, color: colors.icon.accent),
              const SizedBox(width: AppSpacing.xxs),
              Text(
                context.l10n.sendAddMemo,
                style: AppTypography.labelLarge.copyWith(
                  fontWeight: FontWeight.w400,
                  color: colors.text.accent,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.l10n.sendMemoEncryptedHint,
            style: AppTypography.labelLarge.copyWith(
              fontWeight: FontWeight.w400,
              color: colors.text.muted,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );

    if (onTap == null) return card;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: card,
      ),
    );
  }
}

List<BoxShadow> _sendInputSurfaceShadow(AppColors colors) {
  return [
    BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
    BoxShadow(
      color: colors.shadows.subtle,
      offset: const Offset(0, 2),
      blurRadius: 4,
    ),
    BoxShadow(
      color: colors.shadows.subtle,
      offset: const Offset(0, 1),
      blurRadius: 2,
    ),
    BoxShadow(color: colors.shadows.subtle, blurRadius: 1),
  ];
}

class _SendGlobalError extends StatelessWidget {
  const _SendGlobalError({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        AppIcon(
          AppIcons.warning,
          size: 16,
          color: context.colors.text.destructive,
        ),
        const SizedBox(width: AppSpacing.xxs),
        Expanded(
          child: Text(
            message,
            style: AppTypography.labelMedium.copyWith(
              color: context.colors.text.destructive,
            ),
          ),
        ),
      ],
    );
  }
}
