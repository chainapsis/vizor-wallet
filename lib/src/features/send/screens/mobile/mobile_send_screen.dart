import 'dart:async';
import '../../widgets/vault_sign_dialog.dart';
import 'dart:convert';

import 'package:flutter/material.dart'
    show InputDecoration, Scaffold, TextField, Theme;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import '../../../../providers/quantum_safe_discovery_provider.dart';
import '../../../quantum_safe/quantum_safe_hardware.dart';
import '../../../../providers/post_quantum_activation_provider.dart';
import '../../models/send_funding.dart';
import '../../../ledger/ledger_bonsai.dart';
import '../../models/payment_request_check_issue.dart';
import '../../../quantum_safe/quantum_safe_navigation.dart';
import '../../../../core/widgets/hybrid_encryption_indicator.dart';
import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/formatting/address_display.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import '../../../../../main.dart' show log;
import '../../../../core/formatting/zec_amount.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/layout/mobile/mobile_bottom_scroll_fade.dart';
import '../../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../../core/layout/mobile/mobile_top_scroll_fade.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/navigation/external_action_guard_provider.dart';
import '../../../../core/privacy/privacy_mask.dart';
import '../../../../core/storage/wallet_paths.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/amount_price_loading_bar.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/app_profile_picture.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../core/widgets/comma_to_dot_input_formatter.dart';
import '../../../../core/widgets/decimal_amount_input_formatter.dart';
import '../../../../core/widgets/mobile/mobile_address_verify_sheet.dart';
import '../../../../core/widgets/mobile/mobile_memo_sheet.dart';
import '../../../../core/widgets/mobile/mobile_review_row.dart';
import '../../../../core/widgets/mobile/mobile_surface_card.dart';
import '../../../../core/widgets/mobile/mobile_tx_fee_info_sheet.dart';
import '../../../../core/widgets/mobile_text_field.dart';
import '../../../../core/widgets/review_info_row.dart';
import '../../../../core/zcash/spendable_wait.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/privacy_mode_provider.dart';
import '../../../../providers/rpc_endpoint_provider.dart';
import '../../../../providers/spendable_wait_provider.dart';
import '../../../../providers/sync_provider.dart';
import '../../../../providers/zec_price_change_provider.dart';
import '../../../quantum_safe/post_quantum_native.dart' as rust_sync;
import '../../../address_book/models/address_book_contact.dart';
import '../../../address_book/models/recipient_suggestions.dart';
import '../../../address_book/providers/address_book_provider.dart';
import '../../../address_book/widgets/contact_name_inline.dart';
import '../../../address_book/widgets/mobile_recipient_list.dart';
import '../../../../providers/payment_request_flow_provider.dart';
import '../../../migration/models/pool_crossing.dart';
import '../../../migration/providers/ironwood_migration_announcement_provider.dart';
import '../../../migration/providers/pool_migration_provider.dart';
import '../../../migration/widgets/pool_migration_text.dart';
import '../../../donation/donation_config.dart';
import '../../../donation/widgets/donation_views.dart';
import '../../../donation/widgets/mobile/mobile_donation_views.dart';
import '../../models/send_prefill_args.dart';
import '../../models/send_recipient_target.dart';
import '../../widgets/transparent_inputs_option.dart';
import '../../models/send_scan_result.dart';
import '../../services/note_consolidation_service.dart';
import '../../services/send_flow.dart';
import '../../services/send_amount_conversion.dart';
import '../../services/recent_send_recipients.dart';
import '../../services/send_proving_key_warmup.dart';
import '../../services/sendable_now.dart';
import '../../widgets/consolidate_notes_dialog.dart';
import '../../widgets/send_recipient_input_formatter.dart';
import '../../widgets/send_recipient_resolver.dart';
import '../../widgets/send_review_layout.dart' show SendReviewContactRecipient;
import '../../widgets/spendable_wait_breakdown.dart';
import '../keystone_send_scan_screen.dart' show keystoneSigningTimeText;
import 'mobile_send_scan_screen.dart';

enum _SendStep { recipient, amount, review }

enum _SendPhase { compose, failed }

enum MobileSendAmountInputMode { zec, usd }

// Only Vault inputs need PQ signatures. Quoting never reserves coins or
// requests the Ledger. A missing estimate must not block an otherwise valid send.
final _ledgerReviewCoinsProvider = FutureProvider.autoDispose
    .family<int, ({String account, String address, BigInt amount})>((
      ref,
      request,
    ) async {
      final network = ref.watch(
        rpcEndpointProvider.select((value) => value.networkName),
      );
      final path = await ref.watch(quantumSafeWalletDbPathProvider)();
      if (!ref.mounted) return 0;
      return rust_sync.estimateLedgerPqCoins(
        dbPath: path,
        network: network,
        accountUuid: request.account,
        toAddress: request.address,
        amountZatoshi: request.amount,
      );
    }, retry: (_, _) => null);

/// The key switch that a payment from old keys makes along the way, or null for
/// any other payment.
final _paymentKeySwitchProvider = FutureProvider.autoDispose
    .family<
      rust_sync.ApiPaymentKeySwitch?,
      ({String account, String address, BigInt amount})
    >((ref, request) async {
      final network = ref.watch(
        rpcEndpointProvider.select((value) => value.networkName),
      );
      final path = await ref.watch(quantumSafeWalletDbPathProvider)();
      if (!ref.mounted) return null;
      return rust_sync.estimatePaymentKeySwitch(
        dbPath: path,
        network: network,
        accountUuid: request.account,
        toAddress: request.address,
        amountZatoshi: request.amount,
      );
    }, retry: (_, _) => null);

final _mobileSendSpendableStateProvider = Provider.autoDispose
    .family<
      ({
        BigInt balance,
        SpendableBalanceFreshness freshness,
        (BigInt, BigInt?)? pools,
        BigInt spendableAfterKeySwitch,
      }),
      String?
    >((ref, accountUuid) {
      final sync =
          ref.watch(syncProvider).value?.scopedToAccount(accountUuid) ??
          SyncState();
      final migration = ref.watch(ironwoodHomeMigrationPresentationProvider);
      final ironwoodOnly =
          migration.mode == IronwoodHomeMigrationCtaMode.resume &&
          migration.accountUuid == accountUuid;
      return (
        balance: ironwoodOnly
            ? sync.displayIronwoodBalance
            : sync.displaySpendableBalance,
        freshness: sync.displaySpendableFreshness,
        pools: ref.watch(postQuantumActiveProvider)
            ? (sync.displayIronwoodBalance, sync.displayQuantumSafeBalance)
            : null,
        spendableAfterKeySwitch: PoolCrossing.spendableAfterKeySwitch(sync),
      );
    });

class _ReviewRecipientPresentation {
  const _ReviewRecipientPresentation({
    required this.headline,
    required this.verifyTitle,
    this.profilePictureId,
    this.useZecIcon = false,
  });

  final String headline;
  final String verifyTitle;
  final String? profilePictureId;
  final bool useZecIcon;

  Widget buildReviewLeading() {
    return KeyedSubtree(
      key: const ValueKey('mobile_send_review_recipient_picture'),
      child: useZecIcon
          ? const _ReviewWalletIcon()
          : AppProfilePicture(
              profilePictureId: profilePictureId ?? '',
              size: AppProfilePictureSize.navLarge,
            ),
    );
  }

  Widget? buildVerifyLeading() {
    if (useZecIcon) return const _ReviewWalletIcon();
    return AppProfilePicture(
      profilePictureId: profilePictureId ?? '',
      size: AppProfilePictureSize.large,
    );
  }
}

typedef MobileSendAddressValidator =
    Future<rust_sync.AddressValidationResult> Function({
      required String address,
      required String network,
    });

typedef MobileSendFeeEstimator =
    Future<BigInt> Function({
      required String dbPath,
      required String network,
      required String accountUuid,
      required String toAddress,
      required BigInt amountZatoshi,
      String? memo,
    });

/// [networkName] is the network the wallet is actually on, not the build
/// default: the scanner refuses an address that does not belong to it.
typedef MobileSendScanner =
    Future<SendScanResult?> Function(
      BuildContext context, {
      required String networkName,
    });

class _MobileSendMaxQuote {
  const _MobileSendMaxQuote({
    required this.accountUuid,
    required this.address,
    required this.memo,
    required this.fundingPool,
    required this.amountZatoshi,
    required this.feeZatoshi,
  });

  final String accountUuid;
  final String address;
  final String memo;
  final String? fundingPool;
  final BigInt amountZatoshi;
  final BigInt feeZatoshi;
}

class _MobileSendFeeQuote {
  const _MobileSendFeeQuote({
    required this.accountUuid,
    required this.address,
    required this.memo,
    required this.fundingPool,
    required this.amountZatoshi,
    required this.feeZatoshi,
  });

  final String accountUuid;
  final String address;
  final String memo;
  final String? fundingPool;
  final BigInt amountZatoshi;
  final BigInt feeZatoshi;

  bool matches({
    required String? accountUuid,
    required String address,
    required String memo,
    required String? fundingPool,
    required BigInt? amountZatoshi,
    required BigInt? feeZatoshi,
  }) {
    return this.accountUuid == accountUuid &&
        this.address == address &&
        this.memo == memo &&
        this.fundingPool == fundingPool &&
        this.amountZatoshi == amountZatoshi &&
        this.feeZatoshi == feeZatoshi;
  }
}

/// Reports the amount the pushed amount page currently holds, every time it
/// changes, so the page that pushed it keeps the same amount whichever way the
/// pushed page is left.
typedef MobileSendAmountEditedCallback =
    void Function(MobileSendAmountResult result);

class MobileSendAmountArgs {
  const MobileSendAmountArgs({
    required this.sendFlowId,
    this.fundingPool,
    required this.recipient,
    required this.addressType,
    this.texAddress,
    this.requiresTransparentInputs = false,
    this.amountText,
    this.fiatAmountText,
    this.amountInputMode = MobileSendAmountInputMode.zec,
    this.memo,
    this.preserveMemoWhitespace = false,
    this.contactLabel,
    this.contactPictureId,
    this.isPaymentRequest = false,
    this.requestedBy,
    this.requestedAmountZatoshi,
    this.onAmountEdited,
    this.onMemoEdited,
  });

  /// Memo edits made further up the wizard, relayed to the page that pushed
  /// this one so nothing below re-pushes a stale memo.
  final MobileSendMemoEditedCallback? onMemoEdited;

  /// Set by the recipient step that pushes the amount page: the amount it
  /// hands over is a copy, and the Android system back and the iOS edge swipe
  /// pop through the framework without a result, so edits travel back through
  /// this callback rather than only through the toolbar Back's pop value.
  final MobileSendAmountEditedCallback? onAmountEdited;

  final String sendFlowId;
  final String? fundingPool;
  final String recipient;
  final String addressType;
  final String? texAddress;
  final bool requiresTransparentInputs;

  /// Any amount already composed on the recipient step — a ZIP-321 payment URI
  /// prefills one and can step back in place, so the pushed amount page has to
  /// carry it forward or the payee-requested amount is silently dropped.
  final String? amountText;
  final String? fiatAmountText;
  final MobileSendAmountInputMode amountInputMode;
  final String? memo;
  final bool preserveMemoWhitespace;
  final String? contactLabel;
  final String? contactPictureId;

  /// Payment-request framing carried from the recipient step, already gated
  /// on the recipient still being the one the request named (see
  /// `_isAnsweringPaymentRequest`); the amount and review pages cannot change
  /// the recipient, so passing it on is safe.
  final bool isPaymentRequest;
  final String? requestedBy;
  final BigInt? requestedAmountZatoshi;
}

/// What the pushed `/send/amount` page hands back when it pops.
///
/// The recipient page below it keeps its own copy of the amount so it can seed
/// the next push (a ZIP-321 link prefills one). That copy goes stale the moment
/// the pushed page is edited, so the pushed page returns the amount it actually
/// holds and the recipient page adopts it.
class MobileSendAmountResult {
  const MobileSendAmountResult({
    required this.amountText,
    required this.fiatAmountText,
    required this.amountInputMode,
  });

  /// Canonical ZEC text, whichever input mode composed it.
  final String amountText;
  final String fiatAmountText;
  final MobileSendAmountInputMode amountInputMode;
}

/// Reports a memo the pushed review page saved, so the page that pushed it
/// keeps the same memo and a second review does not restore the copy it was
/// handed before the edit.
typedef MobileSendMemoEditedCallback =
    void Function(String memo, bool preserveWhitespace);

class MobileSendReviewDraftArgs {
  const MobileSendReviewDraftArgs({
    required this.sendFlowId,
    this.fundingPool,
    required this.recipient,
    required this.addressType,
    this.texAddress,
    this.requiresTransparentInputs = false,
    required this.amountText,
    this.feeZatoshi,
    this.isMaxMode = false,
    this.memo,
    this.preserveMemoWhitespace = false,
    this.contactLabel,
    this.contactPictureId,
    this.isPaymentRequest = false,
    this.requestedBy,
    this.requestedAmountZatoshi,
    this.onMemoEdited,
    this.flowKind = SendFlowKind.send,
  });

  final SendFlowKind flowKind;

  /// Set by the amount step that pushes the review as a page: the memo it
  /// hands over is a copy, and Back pops through the framework without a
  /// result (system back, the iOS edge swipe), so edits travel back through
  /// this callback instead. Null when the review is the whole stack.
  final MobileSendMemoEditedCallback? onMemoEdited;

  /// Retitles the step "Review Payment".
  final bool isPaymentRequest;

  /// Sanitised requester label from the request, when it carried one.
  final String? requestedBy;

  /// The amount the request asked for; shown only when the reviewed amount
  /// differs from it.
  final BigInt? requestedAmountZatoshi;

  final String sendFlowId;
  final String? fundingPool;
  final String recipient;
  final String addressType;
  final String? texAddress;
  final bool requiresTransparentInputs;
  final String amountText;
  final BigInt? feeZatoshi;
  final bool isMaxMode;
  final String? memo;
  final bool preserveMemoWhitespace;
  final String? contactLabel;
  final String? contactPictureId;
}

class MobileSendAmountScreen extends StatelessWidget {
  const MobileSendAmountScreen({required this.args, super.key});

  final MobileSendAmountArgs args;

  @override
  Widget build(BuildContext context) {
    return MobileSendScreen(
      useRouteSteps: true,
      initialAmountStep: true,
      hasRecipientRouteBelow: true,
      initialSendFlowId: args.sendFlowId,
      initialFundingPool: args.fundingPool,
      initialRecipient: args.recipient,
      initialAddressType: args.addressType,
      initialTexAddress: args.texAddress,
      initialRequiresTransparentInputs: args.requiresTransparentInputs,
      initialAmount: args.amountText,
      initialFiatAmount: args.fiatAmountText,
      initialAmountInputMode: args.amountInputMode,
      initialMemo: args.memo,
      preserveInitialMemoWhitespace: args.preserveMemoWhitespace,
      initialContactLabel: args.contactLabel,
      initialContactPictureId: args.contactPictureId,
      isPaymentRequest: args.isPaymentRequest,
      paymentRequestLabel: args.requestedBy,
      requestedAmountZatoshi: args.requestedAmountZatoshi,
      onAmountEdited: args.onAmountEdited,
      onMemoEdited: args.onMemoEdited,
    );
  }
}

class MobileSendReviewScreen extends StatelessWidget {
  const MobileSendReviewScreen({required this.args, super.key});

  final MobileSendReviewDraftArgs args;

  @override
  Widget build(BuildContext context) {
    return MobileSendScreen(
      useRouteSteps: true,
      initialReview: true,
      initialAmountReady: true,
      initialSendFlowId: args.sendFlowId,
      initialFundingPool: args.fundingPool,
      initialRecipient: args.recipient,
      initialAddressType: args.addressType,
      initialTexAddress: args.texAddress,
      initialRequiresTransparentInputs: args.requiresTransparentInputs,
      initialAmount: args.amountText,
      initialFeeZatoshi: args.feeZatoshi,
      refreshReviewFeeOnInit: true,
      initialMaxMode: args.isMaxMode,
      initialMemo: args.memo,
      preserveInitialMemoWhitespace: args.preserveMemoWhitespace,
      initialContactLabel: args.contactLabel,
      initialContactPictureId: args.contactPictureId,
      isPaymentRequest: args.isPaymentRequest,
      paymentRequestLabel: args.requestedBy,
      requestedAmountZatoshi: args.requestedAmountZatoshi,
      onMemoEdited: args.onMemoEdited,
      flowKind: args.flowKind,
    );
  }
}

const _kMobileSendRecipientLineHeight = 17.0;

const _kMobileSendAddressActionHeight = 36.0;
const _kMobileSendAddressActionSlotWidth = 96.0;
const _kMobileSendAddressPasteWidth = 76.0;
const _kMobileSendAddressClearWidth = 73.0;
const _kMobileSendAddressErrorGap = AppSpacing.xxs;
const _kMobileSendAddressFieldGroupHeight =
    AppInputSizing.height +
    _kMobileSendAddressErrorGap +
    _kMobileSendRecipientLineHeight;
const _kMobileSendAmountFieldHeight = 164.0;
const _kMobileSendAmountBalanceRowHeight = 44.0;
const _kMobileSendAmountInputHeight = 64.0;
const _kMobileSendAmountMetaHeight = 20.0;
const _kMobileSendAmountZecHintEndInset = 3.7;
const _kMobileSendAmountInputMinWidth = 32.0;
const _kMobileSendAmountInputFallbackMaxWidth = 220.0;
const _kMobileSendAmountCursorBlinkHalfPeriod = Duration(milliseconds: 500);
const _kMobileSendAmountFontSize = 48.0;
const _kMobileSendAmountLineHeightPx = 40.0;
const _kMobileSendAmountUnitFontSize = 38.0;
const _kMobileSendAmountUsdPrefixFontSize = 40.0;
const _kMobileSendAmountUsdPrefixOpticalOffsetY = -2.0;
const _kMobileSendAmountTopContentHeight = 285.0;
// Most extra height the amount takes when the page has room for it.
const _kMobileSendAmountBreathingRoom = AppSpacing.lg;
const _kMobileSendAmountRecipientBlockHeight = 97.0;
const _kMobileSendAmountRecipientLabelHeight = 25.0;
const _kMobileSendAmountRecipientRowHeight = 68.0;
const _kMobileSendReviewInfoHeight = 268.0;
const _kMobileSendReviewWrapHeight = 161.0;
const _kMobileSendReviewRowHeight = 32.0;
const _kMobileSendReviewDividerHeight = 1.0;

/// The mobile send wizard — Figma `Send to` → `Enter Amount` →
/// `Review Send` (4423:119950, 4479:47503, 4481:51525) plus the memo
/// modal (4484:62917). This screen owns proposal creation and hands
/// the proposal to the mobile status route for broadcast.
class MobileSendScreen extends ConsumerStatefulWidget {
  const MobileSendScreen({
    this.loadWalletDbPath = getWalletDbPath,
    this.validateAddress,
    this.estimateFee,
    this.openScanner = showMobileSendScanSheet,
    this.useRouteSteps = false,
    this.initialSendFlowId,
    this.initialFundingPool,
    this.initialRecipient,
    this.initialAddressType,
    this.initialTexAddress,
    this.initialRequiresTransparentInputs = false,
    this.hasRecipientRouteBelow = false,
    this.initialAmount,
    this.initialFiatAmount,
    this.initialAmountInputMode = MobileSendAmountInputMode.zec,
    this.initialAmountError,
    this.initialAmountReady = false,
    this.initialAmountStep = false,
    this.initialReview = false,
    this.initialFeeZatoshi,
    this.initialMaxMode = false,
    this.refreshReviewFeeOnInit = false,
    this.initialMemo,
    this.preserveInitialMemoWhitespace = false,
    this.initialContactLabel,
    this.initialContactPictureId,
    this.initialRecipientFocused = false,
    this.isPaymentRequest = false,
    this.paymentRequestLabel,
    this.requestedAmountZatoshi,
    this.onMemoEdited,
    this.onAmountEdited,
    this.flowKind = SendFlowKind.send,
    super.key,
  });

  /// Test seam: widget tests cannot complete the real file IO behind
  /// [getWalletDbPath] inside the fake-async zone.
  final Future<String> Function() loadWalletDbPath;

  /// Pre-fills the recipient step (e.g. the accounts row menu's
  /// "Send ZEC" action passes that account's shielded address).
  final String? initialRecipient;
  final String? initialAddressType;
  final String? initialTexAddress;
  final bool initialRequiresTransparentInputs;
  final bool hasRecipientRouteBelow;

  /// Preview/test seam for opening the amount step with a preset value.
  final bool initialAmountStep;
  final String? initialAmount;
  final String? initialFiatAmount;
  final MobileSendAmountInputMode initialAmountInputMode;
  final String? initialAmountError;
  final bool initialAmountReady;
  final bool initialReview;
  final BigInt? initialFeeZatoshi;
  final bool initialMaxMode;
  final bool refreshReviewFeeOnInit;
  final String? initialMemo;
  final bool preserveInitialMemoWhitespace;
  final String? initialSendFlowId;
  final String? initialFundingPool;
  final bool useRouteSteps;
  final SendFlowKind flowKind;

  /// Preview/test seam for recipient summary states.
  final String? initialContactLabel;
  final String? initialContactPictureId;
  final bool initialRecipientFocused;

  /// This send answers a ZIP-321 payment request: the review step is retitled
  /// and its recipient row says who asked. Nothing about the proposal, the
  /// broadcast or the receipt changes.
  final bool isPaymentRequest;

  /// Sanitised `label=` from the request. Carried through to the proposal
  /// and the status receipt; the review UI never renders it.
  final String? paymentRequestLabel;

  /// The amount the request asked for. Rendered under the review info block
  /// only when the reviewed amount differs from it.
  final BigInt? requestedAmountZatoshi;

  /// Preview/test seam for the direct Rust validation call.
  final MobileSendAddressValidator? validateAddress;

  /// Preview/test seam for the direct Rust fee-estimation call.
  final MobileSendFeeEstimator? estimateFee;

  /// Preview/test seam for the mobile scanner sheet.
  final MobileSendScanner openScanner;

  /// Told about every memo this screen saves; see
  /// [MobileSendReviewDraftArgs.onMemoEdited].
  final MobileSendMemoEditedCallback? onMemoEdited;

  /// Told about every amount this screen composes on its amount step; see
  /// [MobileSendAmountArgs.onAmountEdited].
  final MobileSendAmountEditedCallback? onAmountEdited;

  @override
  ConsumerState<MobileSendScreen> createState() => _MobileSendScreenState();
}

class _MobileSendScreenState extends ConsumerState<MobileSendScreen> {
  bool get _isDonation => widget.flowKind == SendFlowKind.donation;
  final _addressController = TextEditingController();
  final _addressFocus = FocusNode();
  final _amountController = TextEditingController();
  final _amountFocus = FocusNode();
  late final String _sendFlowId = widget.initialSendFlowId ?? newSendFlowId();

  var _step = _SendStep.recipient;

  /// The last amount handed to [MobileSendScreen.onAmountEdited], so a rebuild
  /// that changed nothing about the amount reports nothing.
  MobileSendAmountResult? _lastReportedAmount;
  // True when a ZIP-321 prefill jumped straight to the amount step while the
  // address is still validating; lets us bounce back to the recipient step if
  // the prefilled address turns out invalid (see _maybeFallBackToRecipientStep).
  var _amountJumpPendingAddressCheck = false;
  var _paymentRequestDetached = false;
  var _phase = _SendPhase.compose;
  var _isConfirmingSend = false;
  SendReviewArgs? _pendingCancellation;
  late final SyncNotifier _syncNotifier;

  /// Captured in [initState] so the hold can be given back from [dispose]
  /// and from an async continuation that outlives the element.
  late final ExternalActionGuardNotifier _externalActionGuard;

  /// Whether this screen holds the `externalActionGuardProvider` hold it
  /// takes for the confirmation window — see [_confirmAndSend].
  ExternalActionLease? _confirmLease;

  // Recipient state.
  String _addressType = '';
  String? _texAddress;
  bool _requiresTransparentInputs = false;
  bool _vaultUnsupported = false;
  final _recipientFieldMeasureKey = GlobalKey();
  double _recipientFieldHeight = _kMobileSendAddressFieldGroupHeight;

  /// True when the last validation refused the address only because it belongs
  /// to another Zcash network. `_addressType` stays `'invalid'` so every gate
  /// that already refuses bad addresses keeps refusing this one; the flag only
  /// changes the sentence under the field.
  bool _addressWrongNetwork = false;
  String? _contactLabel;
  String? _contactPictureId;
  int _addressSeq = 0;

  // Amount state. `_amountText` stays canonical ZEC text for Rust/review.
  String _amountText = '';
  String _fiatAmountText = '';
  MobileSendAmountInputMode _amountInputMode = MobileSendAmountInputMode.zec;
  String? _amountErrorValue = ''; // null = valid, '' = silently incomplete
  rust_sync.ApiSignerLimit? _amountSignerLimit;

  String? get _amountError => _amountErrorValue;
  set _amountError(String? value) {
    _amountErrorValue = value;
    _amountSignerLimit = null;
  }

  // Keep the maximum numeric so flipping the phone masks it immediately.
  String? get _signerLimitNotice {
    final limit = _amountSignerLimit;
    if (limit == null) return null;
    return quantumSafeSignerLimitMessage(
      context.l10n,
      limit,
      privacyModeEnabled: ref.watch(privacyModeProvider),
    );
  }

  int _validateSeq = 0;
  bool _isMaxMode = false;
  bool _isResolvingMax = false;
  (String, String)? _missingKeys;

  bool get _needsKeys =>
      _funding != SendFunding.shielded &&
      _missingKeys != null &&
      _missingKeys == (_activeAccountUuid, _transactionAddress);

  void _keysShared() {
    if (!mounted || !_needsKeys) return;
    setState(() => _missingKeys = null);
    unawaited(
      _step == _SendStep.review
          ? _refreshReviewQuote()
          : _isMaxMode
          ? _resolveMaxEstimate()
          : _validateAmount(),
    );
  }

  /// The total the last validation found above the spendable balance but
  /// within reach of funds still confirming; null when it fit or cannot.
  BigInt? _amountWaitTarget;
  int _maxSeq = 0;
  _MobileSendMaxQuote? _maxQuote;

  // Review state.
  String _memo = '';
  bool _preserveMemoWhitespace = false;
  BigInt? _feeZatoshi;
  _MobileSendFeeQuote? _reviewFeeQuote;
  bool _isRefreshingReviewFee = false;
  bool _reviewFeeRetryAvailable = false;
  String? _reviewFeeNotice;
  int _feeSeq = 0;

  // Failure state.
  SendErrorMessage? _error;
  TxLimitExceededInfo? _blockedPayment;
  HardwareConsolidationProgress? _hardwareProgress;
  String? _blockedAccount;

  TxLimitExceededInfo? get _txLimitExceeded => _blockedPayment;
  set _txLimitExceeded(TxLimitExceededInfo? value) {
    // A fresh quote (including a new recipient, amount or Max selection)
    // supersedes the earlier batch plan.
    _blockedPayment = value;
    _blockedAccount = value == null ? null : _activeAccountUuid;
    _hardwareProgress = null;
  }

  bool _isConsolidationSheetOpen = false;
  SendReviewArgs? _unreleasedConsolidation;

  // Between signatures the spendable balance can exclude earlier batches'
  // unconfirmed outputs. Keep the plan until the user changes it or finishes.
  bool get _preserveConsolidationPlan =>
      _isConsolidationSheetOpen || _hardwareProgress != null;

  bool get _sendBusy =>
      _isConfirmingSend ||
      _isConsolidationSheetOpen ||
      _pendingCancellation != null;

  @override
  void initState() {
    super.initState();
    _syncNotifier = ref.read(syncProvider.notifier);
    _externalActionGuard = ref.read(externalActionGuardProvider.notifier);
    try {
      ref.read(sendProvingKeyWarmupProvider).call();
    } catch (error) {
      log('Send: Orchard proving-key warmup failed to start: $error');
    }
    _addressFocus.addListener(_handleAddressFocusChanged);
    _amountFocus.addListener(_handleAmountFocusChanged);
    final initial = _isDonation
        ? kVizorDonationAddress
        : widget.initialRecipient;
    var hasInitialAddressType = false;
    if (initial != null && initial.trim().isNotEmpty) {
      _addressController.text = initial.trim();
      final initialAddressType = widget.initialAddressType?.trim();
      if (initialAddressType != null && initialAddressType.isNotEmpty) {
        _addressType = initialAddressType;
        _texAddress = widget.initialTexAddress;
        _requiresTransparentInputs = widget.initialRequiresTransparentInputs;
        hasInitialAddressType = true;
      } else {
        unawaited(_validateAddress());
      }
    }
    final initialContactLabel = widget.initialContactLabel;
    if (initialContactLabel != null && initialContactLabel.trim().isNotEmpty) {
      _contactLabel = initialContactLabel.trim();
    }
    _contactPictureId = widget.initialContactPictureId;
    final initialMemo = widget.initialMemo;
    if (initialMemo != null) {
      final memo = initialMemo;
      if (memo.isNotEmpty) {
        _memo = memo;
        _preserveMemoWhitespace = widget.preserveInitialMemoWhitespace;
      }
    }
    if (widget.initialAmountStep || widget.initialAmount != null) {
      _step = widget.initialReview ? _SendStep.review : _SendStep.amount;
      // A ZIP-321 payment URI can prefill the amount and skip to the amount
      // step; if the prefilled address validates as invalid, bounce back to the
      // recipient step instead of letting the user continue past the error.
      _amountJumpPendingAddressCheck =
          !widget.initialReview &&
          widget.initialRecipient != null &&
          !hasInitialAddressType;
      _amountText = widget.initialAmount?.trim() ?? '';
      _amountInputMode = widget.initialAmountInputMode;
      _fiatAmountText = widget.initialFiatAmount?.trim() ?? '';
      _amountController.text = _amountInputMode == MobileSendAmountInputMode.usd
          ? _fiatAmountText
          : _amountText;
      _isMaxMode = widget.initialMaxMode;
      if (widget.initialAmountError != null) {
        _amountError = widget.initialAmountError;
      } else if (widget.initialAmountReady || widget.initialReview) {
        _amountError = null;
        _feeZatoshi = widget.initialFeeZatoshi;
        if (_feeZatoshi == null && !widget.refreshReviewFeeOnInit) {
          // Preview fallback only; real submissions use a Rust proposal quote.
          _feeZatoshi = BigInt.from(10000);
        }
        _seedInitialMaxQuote();
        _seedInitialReviewFeeQuote();
      } else if (_amountText.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_validateAmount());
        });
      }
    }
    if (widget.initialReview && widget.refreshReviewFeeOnInit) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refreshReviewQuote());
      });
    }
    if (widget.initialRecipientFocused) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addressFocus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _confirmLease?.releaseAfterNavigation();
    _confirmLease = null;
    _addressFocus.removeListener(_handleAddressFocusChanged);
    _amountFocus.removeListener(_handleAmountFocusChanged);
    _addressController.dispose();
    _addressFocus.dispose();
    _amountController.dispose();
    _amountFocus.dispose();
    super.dispose();
  }

  // ── Recipient step ─────────────────────────────────────────────────

  SendRecipientTarget get _recipientTarget => SendRecipientTarget(
    address: _addressController.text.trim(),
    addressType: _addressType,
    texAddress: _texAddress,
    requiresTransparentInputs: _requiresTransparentInputs,
  );

  String get _transactionAddress => _recipientTarget.transactionAddress;

  void _setRequiresTransparentInputs(bool value) {
    setState(() {
      _requiresTransparentInputs = value;
      _validateSeq++;
      _clearMaxMode();
      _invalidateReviewFeeQuote();
    });
  }

  void _editRecipient() {
    _amountFocus.unfocus();
    if (widget.hasRecipientRouteBelow && _canPopRoute) {
      context.pop(_amountStepResult);
    } else {
      setState(() => _step = _SendStep.recipient);
    }
  }

  bool get _hasValidAddress =>
      _addressController.text.trim().isNotEmpty &&
      _addressType.isNotEmpty &&
      _addressType != 'invalid' &&
      _addressType != 'error' &&
      _recipientIssue == null;

  String get _notEnoughZecText => _fromVault
      ? context.l10n.sendQuantumSafeInsufficient
      : _needsKeySwitch
      ? context.l10n.sendMigrateOldKeysFirst
      : context.l10n.commonNotEnoughZec;

  /// Whether a payment that is too large now fits after a key switch.
  bool get _needsKeySwitch =>
      _needsKeySwitchAfterWait ||
      !_transparentDeposit &&
          _funding != SendFunding.vault &&
          (parseZecAmount(_amountText.trim()) ?? BigInt.zero) <
              ref
                  .read(_mobileSendSpendableStateProvider(_activeAccountUuid))
                  .spendableAfterKeySwitch;

  /// See [PoolCrossing.needsKeySwitchAfterWait].
  bool get _needsKeySwitchAfterWait =>
      !_transparentDeposit &&
      _funding != SendFunding.vault &&
      PoolCrossing.needsKeySwitchAfterWait(
        parseZecAmount(_amountText.trim()) ?? BigInt.zero,
        (ref.read(syncProvider).value ?? SyncState()).scopedToAccount(
          _activeAccountUuid,
        ),
      );

  /// See [PoolCrossing.tooManyOldNotes].
  bool get _tooManyOldNotes =>
      !_transparentDeposit &&
      _funding != SendFunding.vault &&
      PoolCrossing.tooManyOldNotes(
        parseZecAmount(_amountText.trim()) ?? BigInt.zero,
        (ref.read(syncProvider).value ?? SyncState()).scopedToAccount(
          _activeAccountUuid,
        ),
      );

  /// What the account can send without the upgrade that the amount error asks
  /// for. Null for any other error, and while it isn't known. Call from build.
  String? _watchSendableWithoutUpgrade() {
    final account = _activeAccountUuid;
    if (_amountError != context.l10n.sendMigrateOldKeysFirst ||
        account == null ||
        !_hasValidAddress) {
      return null;
    }
    return watchSendableNowText(ref, (
      account: account,
      address: _transactionAddress,
      fundingPool: _fundingPool,
      memo: _effectiveMemo,
    ));
  }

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

  /// Opens [move]. The payment waits below and is still filled in when the move
  /// is out.
  void _openUpgrade(PoolCrossing move) {
    _amountFocus.unfocus();
    unawaited(AppHaptics.action());
    unawaited(context.push(move.introRoute));
  }

  HardwareSignerKind? get _activeHardwareSignerKind {
    final uuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (uuid == null) return null;
    return ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(uuid);
  }

  bool get _showRecipientContinue =>
      _addressController.text.trim().isNotEmpty || _addressFocus.hasFocus;

  bool get _showRecipientFocusOverlay =>
      _phase == _SendPhase.compose &&
      _step == _SendStep.recipient &&
      _addressFocus.hasFocus;

  // Whether this screen's own page has anything under it.
  //
  // Asks the route this screen sits in, not the navigator: `GoRouter.canPop()`
  // answers "is there more than one page on the stack", which a modal bottom
  // sheet pushed *above* a rootless /send (scanner, memo editor, fee info,
  // full-address sheet) flips to true — and, because that read happens at
  // build time, the true survives the sheet closing and sends the system back
  // out of the app again. `ModalRoute.isFirst` is a fact about this route's
  // position and no sheet can move it.
  //
  // Null means no enclosing route at all (bare widgetbook hosts): the two
  // callers keep their existing defaults for that case, which differ.
  ModalRoute<Object?>? get _enclosingRoute => ModalRoute.of(context);

  // Null (no route) keeps today's `?? false`: fall back to /home rather than
  // calling `context.pop()` where there may be nothing to pop.
  bool get _canPopRoute {
    final route = _enclosingRoute;
    return route != null && !route.isFirst;
  }

  // Drives `PopScope.canPop`, so it decides whether the Android system back /
  // gesture is handled by the framework or handed to [_handleBack]. It has to
  // agree with the toolbar arrow: a payment-URI deep link enters through `go`,
  // which makes `/send` the whole stack, and leaving `canPop` true there lets
  // the press bubble out of the app (backgrounding it) while the arrow lands
  // on /home. Reporting `false` when nothing can be popped routes the press
  // into `onPopInvokedWithResult` → [_handleBack] instead.
  bool get _routePopAllowed {
    if (_phase != _SendPhase.compose) return false;
    if (_sendBusy) return false;
    if (!widget.useRouteSteps && _step != _SendStep.recipient) return false;
    // Without an enclosing route (bare widgetbook renders) there is no way to
    // tell whether a pop would go anywhere, so keep the framework default.
    final route = _enclosingRoute;
    return route == null || !route.isFirst;
  }

  bool get _isShieldedAddress =>
      _addressType == 'unified' || _addressType == 'sapling';

  void _handleAddressFocusChanged() {
    if (mounted) setState(() {});
  }

  void _handleAmountFocusChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _validateAddress() async {
    final seq = ++_addressSeq;
    final address = _addressController.text.trim();
    if (address.isEmpty) {
      if (mounted && seq == _addressSeq) {
        setState(() {
          _addressType = '';
          _texAddress = null;
          _requiresTransparentInputs = false;
          _addressWrongNetwork = false;
        });
      }
      return;
    }
    try {
      final result =
          await (widget.validateAddress ?? rust_sync.validateAddress)(
            address: address,
            network: ref.read(rpcEndpointProvider).networkName,
          );
      if (!mounted || seq != _addressSeq) return;
      setState(() {
        _addressType = result.isValid ? result.addressType : 'invalid';
        _texAddress = result.isValid ? result.texAddress : null;
        if (_texAddress == null) _requiresTransparentInputs = false;
        _vaultUnsupported = result.vaultUnsupported;
        _addressWrongNetwork = result.wrongNetwork;
        _maybeFallBackToRecipientStep();
      });
    } catch (e) {
      log('MobileSend: address validation error: $e');
      if (!mounted || seq != _addressSeq) return;
      setState(() {
        _addressType = 'error';
        _texAddress = null;
        _requiresTransparentInputs = false;
        _addressWrongNetwork = false;
        _maybeFallBackToRecipientStep();
      });
    }
  }

  /// A ZIP-321 payment URI can jump straight to the amount step with the
  /// address + amount prefilled. If the prefilled address does not come back
  /// usable, fall back to the recipient step so the address error is shown
  /// instead of letting the user continue past it.
  ///
  /// Both outcomes bounce: `'invalid'` (validation ran and rejected the
  /// address, shown as "Invalid address") and `'error'` (validation itself
  /// failed, e.g. offline, shown as "Address validation failed"). The amount
  /// step gates its CTA on [_hasValidAddress], which excludes both, so leaving
  /// the user on the amount step after an `'error'` strands them behind a
  /// disabled "Enter amount to continue" button with no way to re-validate.
  /// The recipient step re-runs validation whenever the address changes.
  /// Runs once, for the initial prefill.
  void _maybeFallBackToRecipientStep() {
    if (!_amountJumpPendingAddressCheck) return;
    _amountJumpPendingAddressCheck = false;
    if (_step == _SendStep.amount && !_hasValidAddress) {
      _step = _SendStep.recipient;
    }
  }

  /// A `zcash:` link in the field is answered at once, however it got there:
  /// nobody types one by hand, so it arrived by paste.
  void _handleAddressEdited(String text) {
    _vaultUnsupported = false;
    if (_takePaymentLink(text)) return;
    _handleAddressChanged();
  }

  void _handleAddressChanged({bool clearContact = true}) {
    _validateSeq++;
    setState(() {
      if (widget.isPaymentRequest &&
          !_paymentRequestDetached &&
          _addressController.text.trim() != widget.initialRecipient?.trim()) {
        // Changing the payee abandons the request. Typing the old address again
        // must not resurrect its framing or the discarded payment fields.
        _paymentRequestDetached = true;
        _clearComposedPayment();
      }
      if (clearContact) {
        _contactLabel = null;
        _contactPictureId = null;
      }
      _addressType = '';
      _texAddress = null;
      _requiresTransparentInputs = false;
      _addressWrongNetwork = false;
      _invalidateReviewFeeQuote();
      _clearMaxMode();
    });
    unawaited(_validateAddress());
  }

  void _selectContact(AddressBookContact contact) {
    final address = contact.address.trim();
    _addressController.value = TextEditingValue(
      text: address,
      selection: TextSelection.collapsed(offset: address.length),
    );
    setState(() {
      _contactLabel = contact.label.trim().isEmpty
          ? null
          : contact.label.trim();
      _contactPictureId = contact.profilePictureId;
    });
    _handleAddressChanged(clearContact: false);
  }

  Future<void> _openScanner() async {
    final scanned = await widget.openScanner(
      context,
      networkName: ref.read(rpcEndpointProvider).networkName,
    );
    if (scanned == null || !mounted) return;
    switch (scanned) {
      case SendScanMultipleRecipients():
        showMultipleRecipientsUnsupported(context);
      case SendScanPaymentRequest(:final prefill):
        // A QR that already names an amount is the same object a `zcash:`
        // link is, so it gets the same answer: the card, over whatever is on
        // screen — not a half-filled composer.
        ref
            .read(paymentRequestFlowProvider.notifier)
            .present(
              prefill,
              fromVault: _fromVault,
              source: PaymentRequestSource.qrCode,
            );
      case SendScanAddress(:final address, :final downgrade):
        _takeLinkAddress(address, downgrade);
    }
  }

  /// Puts the address a scan or pasted link surrendered in the field.
  ///
  /// A request the wallet refused still surrendered its address, and the
  /// composer just took it. Say what was left behind — otherwise the payer
  /// answers a request they never saw the terms of.
  bool _takeLinkAddress(
    String address,
    SendScanDowngrade? downgrade, {
    bool pasted = false,
  }) {
    final recipient = address.trim();
    if (recipient.isEmpty) return false;
    _addressController.value = TextEditingValue(
      text: recipient,
      selection: TextSelection.collapsed(offset: recipient.length),
    );
    _handleAddressChanged();
    final downgradeMessage = sendScanDowngradeMessage(
      context.l10n,
      downgrade,
      pasted: pasted,
    );
    if (downgradeMessage != null) {
      showAppToast(
        context,
        downgradeMessage,
        iconName: AppIcons.warning,
        tone: AppToastTone.destructive,
      );
    }
    return true;
  }

  /// Answers a `zcash:` link pasted into the address field the way a scan is
  /// answered: a request with terms opens the payment request card, and a link
  /// that names only an address leaves that address in the field.
  ///
  /// Returns false when [raw] is not a link this can answer, so the field
  /// keeps it and says why.
  bool _takePaymentLink(String raw) {
    switch (resolvePastedPaymentLink(raw)) {
      case SendScanMultipleRecipients():
        showMultipleRecipientsUnsupported(context);
        return true;
      case SendScanPaymentRequest(:final prefill):
        return _openPaymentRequest(prefill);
      case SendScanAddress(:final address, :final downgrade):
        return _takeLinkAddress(address, downgrade, pasted: true);
      case null:
        return false;
    }
  }

  /// Hands a pasted link's request to the payment request card, which treats
  /// it as untrusted like any link — the clipboard is another app's word for
  /// it — but without an original QR at hand to scan.
  bool _openPaymentRequest(SendPrefillArgs prefill) {
    _addressController.clear();
    _handleAddressChanged();
    _addressFocus.unfocus();
    ref
        .read(paymentRequestFlowProvider.notifier)
        .present(
          prefill,
          fromVault: _fromVault,
          source: PaymentRequestSource.pastedLink,
        );
    return true;
  }

  Future<void> _pasteAddress() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final pasted = data?.text?.trim() ?? '';
    if (pasted.isEmpty || !mounted) return;
    if (_takePaymentLink(pasted)) return;
    _addressController.value = TextEditingValue(
      text: pasted,
      selection: TextSelection.collapsed(offset: pasted.length),
    );
    _handleAddressChanged();
  }

  void _clearAddress() {
    _addressController.clear();
    _handleAddressChanged();
  }

  Future<void> _showFullAddressSheet(
    String address,
    _ReviewRecipientPresentation recipient,
  ) {
    return showMobileAddressVerifySheet(
      context,
      title: recipient.verifyTitle,
      address: address,
      leading: recipient.buildVerifyLeading(),
    );
  }

  void _continueToAmount() {
    if (!_hasValidAddress) return;
    _addressFocus.unfocus();
    if (widget.useRouteSteps) {
      unawaited(_pushAmountStep());
      return;
    }
    setState(() => _step = _SendStep.amount);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _amountFocus.requestFocus();
    });
    unawaited(_validateAmount());
  }

  Future<void> _pushAmountStep() async {
    final amountText = _amountText.trim();
    final fiatAmountText = _fiatAmountText.trim();
    final result = await context.push<MobileSendAmountResult>(
      '/send/amount',
      extra: MobileSendAmountArgs(
        sendFlowId: _sendFlowId,
        fundingPool: _fundingPool,
        recipient: _addressController.text.trim(),
        addressType: _addressType,
        texAddress: _texAddress,
        requiresTransparentInputs: _requiresTransparentInputs,
        // A ZIP-321 deep link prefills the amount on this same screen and
        // can step back to the recipient in place (there is no amount page
        // to pop). Carrying the amount forward keeps the payee-requested
        // value instead of stranding it in the hidden root state.
        amountText: amountText.isEmpty ? null : amountText,
        fiatAmountText: fiatAmountText.isEmpty ? null : fiatAmountText,
        amountInputMode: _amountInputMode,
        memo: _memo,
        preserveMemoWhitespace: _preserveMemoWhitespace,
        contactLabel: _contactLabel,
        contactPictureId: _contactPictureId,
        isPaymentRequest: _isAnsweringPaymentRequest,
        requestedBy: _activePaymentRequestLabel,
        requestedAmountZatoshi: _isAnsweringPaymentRequest
            ? widget.requestedAmountZatoshi
            : null,
        // The amount above is a copy. Keep this page's in step with the
        // pushed page as it is edited, so a pop that carries no value
        // (system back, edge swipe) still leaves the edit here.
        onAmountEdited: _isAnsweringPaymentRequest
            ? (edited) {
                if (mounted && _isAnsweringPaymentRequest) {
                  _adoptAmountStepResult(edited);
                }
              }
            : null,
        onMemoEdited: _isAnsweringPaymentRequest
            ? (memo, preserveWhitespace) {
                if (!mounted || !_isAnsweringPaymentRequest) return;
                setState(() {
                  _memo = memo;
                  _preserveMemoWhitespace = preserveWhitespace;
                });
              }
            : null,
      ),
    );
    if (!mounted) return;
    if (_isAnsweringPaymentRequest) {
      _adoptAmountStepResult(result);
    } else {
      setState(_clearComposedPayment);
    }
  }

  // Called inside setState when the payer cancels the amount step or changes
  // a request's recipient. Invalidate pending quotes as well as visible input.
  void _clearComposedPayment() {
    _validateSeq++;
    _clearMaxMode();
    _invalidateReviewFeeQuote();
    _amountText = '';
    _fiatAmountText = '';
    _amountInputMode = MobileSendAmountInputMode.zec;
    _amountError = '';
    _memo = '';
    _preserveMemoWhitespace = false;
    _error = null;
    _setAmountControllerText('');
  }

  /// The amount this screen would hand back to the page below if it popped now.
  MobileSendAmountResult get _amountStepResult => MobileSendAmountResult(
    amountText: _amountText.trim(),
    fiatAmountText: _fiatAmountText.trim(),
    amountInputMode: _amountInputMode,
  );

  /// Hands the current amount to the page that pushed this one, once per
  /// change. Scheduled after the frame from `build`, because the receiver
  /// answers with its own `setState`.
  void _reportAmountEditedIfChanged() {
    final onAmountEdited = widget.onAmountEdited;
    if (onAmountEdited == null) return;
    final current = _amountStepResult;
    final last = _lastReportedAmount;
    if (last != null &&
        last.amountText == current.amountText &&
        last.fiatAmountText == current.fiatAmountText &&
        last.amountInputMode == current.amountInputMode) {
      return;
    }
    _lastReportedAmount = current;
    onAmountEdited(current);
  }

  /// Takes over whatever the pushed amount page composed.
  ///
  /// A null result means the page popped without one — the Android system back
  /// and the iOS edge swipe pop through the framework and cannot carry a
  /// value. Nothing is lost there: the pushed page reported every edit through
  /// `onAmountEdited` while it was up, so this page's copy is already current.
  void _adoptAmountStepResult(MobileSendAmountResult? result) {
    if (result == null) return;
    final amountText = result.amountText;
    final fiatAmountText = result.fiatAmountText;
    final amountInputMode = result.amountInputMode;
    if (amountText == _amountText &&
        fiatAmountText == _fiatAmountText &&
        amountInputMode == _amountInputMode) {
      return;
    }
    setState(() {
      _amountText = amountText;
      _fiatAmountText = fiatAmountText;
      _amountInputMode = amountInputMode;
    });
    _setAmountControllerText(
      amountInputMode == MobileSendAmountInputMode.usd
          ? fiatAmountText
          : amountText,
    );
  }

  // ── Amount step ────────────────────────────────────────────────────

  bool get _fromVault => widget.initialFundingPool == SendFunding.vault.pool;
  SendFunding get _funding =>
      SendFunding.resolve(fromVault: _fromVault, addressType: _addressType);
  // Only an explicit deposit review may use legacy transparent inputs.
  bool get _transparentDeposit =>
      widget.flowKind == SendFlowKind.quantumSafeMoveIn &&
      widget.initialFundingPool == 'transparent';
  String get _fundingPool =>
      _transparentDeposit ? 'transparent' : _funding.pool;

  PaymentRequestCheckIssue? get _recipientIssue {
    if (_addressType.isEmpty ||
        _addressType == 'invalid' ||
        _addressType == 'error') {
      return null;
    }
    if (_funding != SendFunding.shielded &&
        _isAnsweringPaymentRequest &&
        _memo.isNotEmpty) {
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

  Future<BigInt> _estimateFee({
    required String dbPath,
    required String network,
    required String accountUuid,
    required String toAddress,
    required BigInt amountZatoshi,
    String? memo,
  }) {
    final estimator = widget.estimateFee;
    if (estimator != null) {
      return estimator(
        dbPath: dbPath,
        network: network,
        accountUuid: accountUuid,
        toAddress: toAddress,
        amountZatoshi: amountZatoshi,
        memo: memo,
      );
    }
    // Both callers own one authoritative-readiness lease. Keeping this helper
    // native-only avoids starting catch-up underneath an outer sync deferral.
    return rust_sync.estimateFee(
      dbPath: dbPath,
      network: network,
      accountUuid: accountUuid,
      toAddress: toAddress,
      amountZatoshi: amountZatoshi,
      memo: memo,
      fundingPool: _fundingPool,
    );
  }

  BigInt get _spendable => _displaySpendable ?? BigInt.zero;

  BigInt? get _displaySpendable {
    final state = ref.read(
      _mobileSendSpendableStateProvider(_activeAccountUuid),
    );
    if (_transparentDeposit) {
      return ref
          .read(syncProvider)
          .value
          ?.scopedToAccount(_activeAccountUuid)
          .transparentBalance;
    }
    return switch (_funding) {
      SendFunding.shielded => state.balance,
      SendFunding.ironwood => state.pools?.$1 ?? BigInt.zero,
      SendFunding.vault => state.pools?.$2,
    };
  }

  bool get _isUsingCompletedSpendableSnapshot {
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    return ref.read(_mobileSendSpendableStateProvider(accountUuid)).freshness ==
        SpendableBalanceFreshness.lastCompletedSync;
  }

  String? get _activeAccountUuid =>
      ref.read(accountProvider).value?.activeAccountUuid;

  bool get _amountInputIsUsd =>
      _amountInputMode == MobileSendAmountInputMode.usd;

  void _setAmountControllerText(String text) {
    _amountController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _toggleAmountInputMode() {
    final nextMode = _amountInputIsUsd
        ? MobileSendAmountInputMode.zec
        : MobileSendAmountInputMode.usd;
    final zecUsdUnitPrice = ref.read(zecLiveUsdUnitPriceProvider);
    if (nextMode == MobileSendAmountInputMode.usd && zecUsdUnitPrice == null) {
      return;
    }

    setState(() {
      _amountInputMode = nextMode;
      if (_amountInputIsUsd) {
        final zatoshi = parseZecAmount(_amountText.trim());
        _fiatAmountText = zatoshi == null || zatoshi <= BigInt.zero
            ? ''
            : sendSendableUsdInputTextForZatoshi(zatoshi, zecUsdUnitPrice!);
        if (_fiatAmountText.isEmpty) {
          _amountText = '';
          _amountError = '';
          _invalidateReviewFeeQuote();
          _clearMaxMode();
        }
        _setAmountControllerText(_fiatAmountText);
      } else {
        _setAmountControllerText(_amountText);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _amountFocus.requestFocus();
    });
  }

  bool get _hasCurrentMaxQuote {
    final quote = _maxQuote;
    if (quote == null) return false;
    return quote.accountUuid == _activeAccountUuid &&
        quote.address == _transactionAddress &&
        quote.memo == _effectiveMemo &&
        quote.fundingPool == _fundingPool &&
        parseZecAmount(_amountText.trim()) == quote.amountZatoshi &&
        _feeZatoshi == quote.feeZatoshi;
  }

  void _seedInitialMaxQuote() {
    if (!_isMaxMode || _isUsingCompletedSpendableSnapshot) return;
    final accountUuid = _activeAccountUuid;
    final amountZatoshi = parseZecAmount(_amountText.trim());
    final feeZatoshi = _feeZatoshi;
    if (accountUuid == null || amountZatoshi == null || feeZatoshi == null) {
      return;
    }
    _maxQuote = _MobileSendMaxQuote(
      accountUuid: accountUuid,
      fundingPool: _fundingPool,
      address: _transactionAddress,
      memo: _effectiveMemo,
      amountZatoshi: amountZatoshi,
      feeZatoshi: feeZatoshi,
    );
  }

  void _seedInitialReviewFeeQuote() {
    if (_isMaxMode || _isUsingCompletedSpendableSnapshot) return;
    final accountUuid = _activeAccountUuid;
    final amountZatoshi = parseZecAmount(_amountText.trim());
    final feeZatoshi = _feeZatoshi;
    if (accountUuid == null || amountZatoshi == null || feeZatoshi == null) {
      return;
    }
    _reviewFeeQuote = _MobileSendFeeQuote(
      accountUuid: accountUuid,
      fundingPool: _fundingPool,
      address: _transactionAddress,
      memo: _effectiveMemo,
      amountZatoshi: amountZatoshi,
      feeZatoshi: feeZatoshi,
    );
  }

  void _invalidateReviewFeeQuote() {
    _feeSeq++;
    _reviewFeeQuote = null;
    _feeZatoshi = null;
    _isRefreshingReviewFee = false;
    _reviewFeeRetryAvailable = false;
    _reviewFeeNotice = null;
    _txLimitExceeded = null;
  }

  bool get _hasCurrentReviewFeeQuote {
    if (_isMaxMode) return _hasCurrentMaxQuote;
    final quote = _reviewFeeQuote;
    if (quote == null || _isRefreshingReviewFee) return false;
    return quote.matches(
      accountUuid: _activeAccountUuid,
      address: _transactionAddress,
      memo: _effectiveMemo,
      fundingPool: _fundingPool,
      amountZatoshi: parseZecAmount(_amountText.trim()),
      feeZatoshi: _feeZatoshi,
    );
  }

  void _clearMaxMode() {
    _maxSeq++;
    _isMaxMode = false;
    _isResolvingMax = false;
    _maxQuote = null;
  }

  void _handleAmountChanged(String value) {
    if (_amountInputIsUsd) {
      _handleFiatAmountChanged(value);
      return;
    }
    setState(() {
      _amountText = value.trim();
      _invalidateReviewFeeQuote();
      if (_isMaxMode) {
        _clearMaxMode();
      }
    });
    unawaited(_validateAmount());
  }

  void _handleFiatAmountChanged(String value) {
    final zecUsdUnitPrice = ref.read(zecLiveUsdUnitPriceProvider);
    final zatoshi = sendZatoshiFromUsdText(value, zecUsdUnitPrice);
    setState(() {
      _fiatAmountText = value.trim();
      _amountText = zatoshi == null
          ? ''
          : ZecAmount.fromZatoshi(zatoshi).pretty().amountText;
      _invalidateReviewFeeQuote();
      if (_isMaxMode) {
        _clearMaxMode();
      }
    });
    unawaited(_validateAmount());
  }

  void _handleZecUsdPriceChanged(double? zecUsdUnitPrice) {
    if (!_amountInputIsUsd) return;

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
      _invalidateReviewFeeQuote();
      if (nextAmountText.isEmpty) {
        _amountError = '';
      }
    });
    unawaited(_validateAmount());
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

  void _activateMaxMode() {
    if (_isResolvingMax) return;
    _amountFocus.unfocus();
    setState(() {
      _isMaxMode = true;
      _maxQuote = null;
      _amountError = '';
      _error = null;
    });
    unawaited(_resolveMaxEstimate(userInitiated: true));
  }

  String? _maxEstimatePreconditionError() {
    if (_activeAccountUuid == null) return context.l10n.sendMaxUnavailable;
    if (!_hasValidAddress) return context.l10n.sendMaxUnavailable;
    if (utf8.encode(_effectiveMemo).length > 512) {
      return context.l10n.commonMessageIsTooLong;
    }
    return null;
  }

  Future<void> _resolveMaxEstimate({bool userInitiated = false}) async {
    _validateSeq++;
    final seq = ++_maxSeq;
    final accountUuid = _activeAccountUuid;
    final address = _transactionAddress;
    final memo = _effectiveMemo;
    final preconditionError = _maxEstimatePreconditionError();
    setState(() {
      _isMaxMode = true;
      _isResolvingMax = preconditionError == null;
      _maxQuote = null;
      _reviewFeeQuote = null;
      _reviewFeeRetryAvailable = false;
      _reviewFeeNotice = null;
      _txLimitExceeded = null;
      _amountError = preconditionError ?? '';
      if (preconditionError != null) {
        _feeZatoshi = null;
      }
    });
    if (preconditionError != null || accountUuid == null) return;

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
              if (!_isCurrentMaxRequest(seq, accountUuid, address, memo)) {
                return null;
              }
              final dbPath = await widget.loadWalletDbPath();
              final endpoint = ref.read(rpcEndpointProvider);
              if (!_isCurrentMaxRequest(seq, accountUuid, address, memo)) {
                return null;
              }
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
      if (!_isCurrentMaxRequest(seq, accountUuid, address, memo)) return;

      if (estimate.amountZatoshi <= BigInt.zero) {
        _applyMaxEstimateError(_notEnoughZecText);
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
          _amountError = '';
          _feeZatoshi = null;
          _isResolvingMax = false;
          _isMaxMode = false;
          _maxQuote = null;
        });
        return;
      }
      _setAmountControllerText(_amountInputIsUsd ? fiatText : amountText);

      setState(() {
        _amountText = amountText;
        _fiatAmountText = fiatText;
        _amountError = null;
        _feeZatoshi = estimate.feeZatoshi;
        _reviewFeeNotice = null;
        _isResolvingMax = false;
        _maxQuote = _MobileSendMaxQuote(
          accountUuid: accountUuid,
          fundingPool: _fundingPool,
          address: address,
          memo: memo,
          amountZatoshi: estimate.amountZatoshi,
          feeZatoshi: estimate.feeZatoshi,
        );
      });
    } catch (e) {
      if (!_isCurrentMaxRequest(seq, accountUuid, address, memo)) return;
      if (!mounted) return;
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
          _feeZatoshi = null;
          _txLimitExceeded = txLimit;
          _amountError = txLimit.consolidatable
              ? context.l10n.sendConsolidateCtaFirst
              : context.l10n.sendTrySmallerAmount;
          _reviewFeeNotice = friendlyTxLimitExceededMessage(
            context.l10n,
            txLimit,
          );
        });
        if (userInitiated && txLimit.consolidatable) {
          unawaited(_openConsolidateNotesSheet(txLimit));
        }
        return;
      }
      final msg = e.toString().toLowerCase();
      _applyMaxEstimateError(
        isSendShortfall(msg)
            ? _notEnoughZecText
            : context.l10n.sendMaxUnavailable,
      );
    }
  }

  bool _isCurrentMaxRequest(
    int seq,
    String accountUuid,
    String address,
    String memo,
  ) {
    return mounted &&
        _isMaxMode &&
        seq == _maxSeq &&
        _activeAccountUuid == accountUuid &&
        _transactionAddress == address &&
        _effectiveMemo == memo;
  }

  void _applyMaxEstimateError(String message) {
    setState(() {
      _isResolvingMax = false;
      _maxQuote = null;
      _feeZatoshi = null;
      _amountError = message;
    });
    if (_step == _SendStep.review) {
      showAppToast(context, message, iconName: AppIcons.warning);
    }
  }

  /// Same shape as the desktop validator — quick spendable pre-check,
  /// then a seq-guarded fee estimate so the total is covered. The
  /// mobile copy is the design's "Not enough ZEC".
  Future<void> _validateAmount() async {
    if (_funding != SendFunding.shielded && _effectiveMemo.isNotEmpty) {
      setState(() {
        _amountError = context.l10n.sendQuantumSafeMemoUnsupported;
        _invalidateReviewFeeQuote();
      });
      return;
    }
    final seq = ++_validateSeq;
    _amountWaitTarget = null;
    final text = _amountText.trim();
    if (text.isEmpty || text == '.' || text == '0.') {
      setState(() => _amountError = '');
      return;
    }
    final zatoshi = parseZecAmount(text);
    if (zatoshi == null || zatoshi <= BigInt.zero) {
      setState(() => _amountError = '');
      return;
    }
    if (_displaySpendable == null) {
      setState(() => _amountError = '');
      return;
    }
    if (zatoshi > _spendable) {
      setState(() => _setAmountShortfall(zatoshi, includesFee: false));
      return;
    }
    if (_isUsingCompletedSpendableSnapshot) {
      setState(() {
        _amountError = null;
        _feeZatoshi = null;
        _reviewFeeQuote = null;
        _reviewFeeRetryAvailable = false;
        _reviewFeeNotice = null;
      });
      return;
    }
    // Block Continue until the fee estimate confirms the total fits —
    // otherwise a quick Continue tap right after typing rides on the
    // previous amount's validation result.
    setState(() => _amountError = '');

    final address = _transactionAddress;
    final memo = _effectiveMemo;
    final accountUuid = _activeAccountUuid;
    final network = ref.read(rpcEndpointProvider).networkName;
    bool isCurrent() =>
        mounted &&
        seq == _validateSeq &&
        accountUuid == _activeAccountUuid &&
        network == ref.read(rpcEndpointProvider).networkName &&
        address == _transactionAddress &&
        memo == _effectiveMemo;
    try {
      final dbPath = await widget.loadWalletDbPath();
      final endpoint = ref.read(rpcEndpointProvider);
      if (!isCurrent() || accountUuid == null) return;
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
            operation: () {
              if (!isCurrent()) return Future.value(null);
              return _estimateFee(
                dbPath: dbPath,
                network: endpoint.networkName,
                accountUuid: accountUuid,
                toAddress: address,
                amountZatoshi: zatoshi,
                memo: memo.isNotEmpty ? memo : null,
              );
            },
          );
      if (fee == null) return;
      if (!isCurrent()) return;
      if (zatoshi + fee > _spendable) {
        setState(() {
          _setAmountShortfall(zatoshi + fee);
          _txLimitExceeded = null;
        });
      } else {
        setState(() {
          _amountError = null;
          _txLimitExceeded = null;
          _feeZatoshi = fee;
          _reviewFeeQuote = _MobileSendFeeQuote(
            accountUuid: accountUuid,
            fundingPool: _fundingPool,
            address: address,
            memo: memo,
            amountZatoshi: zatoshi,
            feeZatoshi: fee,
          );
          _reviewFeeRetryAvailable = false;
          _reviewFeeNotice = null;
        });
      }
    } catch (e) {
      if (!isCurrent()) return;
      if (e is KeystoneBonsaiKeysNeeded && accountUuid != null) {
        setState(() {
          _missingKeys = (accountUuid, _transactionAddress);
          _amountError = '';
        });
        return;
      }
      final limit = quantumSafeSignerLimit(e);
      if (limit != null) {
        setState(() {
          _amountError = '';
          _amountSignerLimit = limit;
          _txLimitExceeded = null;
        });
        return;
      }
      final txLimit = parseTxLimitExceededError(e);
      if (txLimit != null && !_tooManyOldNotes) {
        setState(() {
          _txLimitExceeded = txLimit;
          _amountError = txLimit.consolidatable
              ? context.l10n.sendConsolidateCtaFirst
              : context.l10n.sendTrySmallerAmount;
          _reviewFeeNotice = friendlyTxLimitExceededMessage(
            context.l10n,
            txLimit,
          );
        });
        return;
      }
      // Lowercase first, like the max and review estimates in this file: what
      // Rust actually sends up is "Propose failed: Insufficient balance (have
      // …, need … including fee)", so a case-sensitive match on either literal
      // never fired and this warning could not reach the composer at all.
      final msg = e.toString().toLowerCase();
      if (msg.contains('too large for one vizor vault request')) {
        setState(() => _amountError = context.l10n.vaultPaymentRequestTooLarge);
      } else if (txLimit != null || isSendShortfall(msg)) {
        // The amount fits but its fee does not, or it takes too many old
        // notes. How much more it needs is unknown, so no wait is promised for
        // it.
        setState(() => _amountError = _notEnoughZecText);
      } else {
        log('MobileSend: fee estimation failed (non-blocking): $e');
        setState(() => _amountError = null);
      }
    }
  }

  SpendableWait? get _spendableWait => _transparentDeposit
      ? null
      : ref.read(waitForFunding(_activeAccountUuid, _funding));

  /// Marks [needed] as more than the account can spend: a wait when funds
  /// still confirming will cover it on their own, otherwise the shortfall
  /// error.
  void _setAmountShortfall(BigInt needed, {bool includesFee = true}) {
    final target = includesFee ? needed : needed + kSpendableWaitFeeReserve;
    final waits =
        !_needsKeySwitchAfterWait && _spendableWait?.waitFor(target) != null;
    _amountWaitTarget = waits ? target : null;
    _amountError = waits ? '' : _notEnoughZecText;
  }

  /// When the entered amount becomes sendable, while it waits on funds. The
  /// target outlives a cleared field or a switch to Max, so it counts only
  /// for an entered amount the last validation left silently invalid.
  AvailableIn? get _amountWait {
    final target = _amountWaitTarget;
    if (target == null ||
        _isMaxMode ||
        _amountError != '' ||
        _amountText.trim().isEmpty) {
      return null;
    }
    return _spendableWait?.waitFor(target);
  }

  bool get _amountReady =>
      !_isResolvingMax &&
      _hasValidAddress &&
      !_amountJumpPendingAddressCheck &&
      _amountError == null &&
      (!_amountInputIsUsd || ref.read(zecLiveUsdUnitPriceProvider) != null) &&
      (parseZecAmount(_amountText.trim()) ?? BigInt.zero) > BigInt.zero &&
      (!_isMaxMode || _hasCurrentMaxQuote);

  bool get _canConsolidateCurrentLimit =>
      _txLimitExceeded?.consolidatable ?? false;

  String get _amountCtaLabel {
    if (_isResolvingMax) return context.l10n.sendCalculatingMax;
    if (_canConsolidateCurrentLimit) return context.l10n.sendConsolidateAction;
    if (_amountReady) return context.l10n.commonReviewAndFinish;

    final wait = _amountWait;
    if (wait != null) return availableInLabel(context.l10n, wait);

    final error = _amountError;
    if (error != null && error.isNotEmpty) {
      return error;
    }
    return context.l10n.sendAmountCtaEnterAmount;
  }

  Future<bool> _releaseConsolidation(SendReviewArgs args) async {
    final released = await discardSendProposal(
      proposalId: args.proposalId,
      sendFlowId: args.sendFlowId,
      logContext: 'MobileSend(consolidation-hardware-cleanup)',
      syncNotifier: _syncNotifier,
      accountUuid: args.proposalAccountUuid,
    );
    _unreleasedConsolidation = released ? null : args;
    if (!released && mounted) {
      showAppToast(
        context,
        context.l10n.commonCancellationFailed,
        iconName: AppIcons.warning,
        tone: AppToastTone.destructive,
      );
    }
    return released;
  }

  Future<void> _openConsolidateNotesSheet(TxLimitExceededInfo limitInfo) async {
    if (!mounted || _isConsolidationSheetOpen) return;
    final accountUuid = _activeAccountUuid;
    if (accountUuid == null || accountUuid != _blockedAccount) {
      return;
    }
    final l10n = context.l10n;
    // Confirmation can launch this sheet without awaiting it. Own a distinct
    // hold through signing, broadcast and any asynchronous proposal cleanup.
    final hardwareSignerKind = _activeHardwareSignerKind;
    final isLedger = hardwareSignerKind == HardwareSignerKind.ledger;
    final lease = _externalActionGuard.acquire();
    setState(() => _isConsolidationSheetOpen = true);
    ({
      rust_sync.ConsolidationBatchProposalResult proposal,
      SendReviewArgs reviewArgs,
    })?
    hardwareHandoff;

    late final ConsolidateNotesModalOutcome outcome;
    try {
      final outstanding = _unreleasedConsolidation;
      if (outstanding != null && !await _releaseConsolidation(outstanding)) {
        return;
      }
      if (!mounted || _activeAccountUuid != accountUuid) return;
      outcome = await showConsolidateNotesModal(
        context: context,
        accountUuid: accountUuid,
        limitInfo: limitInfo,
        hardwareSignerKind: hardwareSignerKind,
        progress: _hardwareProgress,
        onStartHardwareBatch: isLedger
            ? ({
                required proposal,
                required sendFlowId,
                required ownUnifiedAddress,
                required targetNotesMax,
                required priorPendingOutputsCount,
              }) async {
                // Close the root-navigator sheet first so the inner-shell
                // `/send/ledger-sign` route renders
                // cleanly on top instead of behind the sheet.
                hardwareHandoff = (
                  proposal: proposal,
                  reviewArgs: SendReviewArgs(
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
                    consolidationPriorPendingOutputsCount:
                        priorPendingOutputsCount,
                    consolidationNeedsMoreBatches: proposal.needsMoreBatches,
                    consolidationNeedsMoreAfterConfirmation:
                        proposal.needsMoreAfterConfirmation,
                  ),
                );
                return const ConsolidateNotesHardwareBatchResult.handedOff();
              }
            : null,
      );

      if (outcome == ConsolidateNotesModalOutcome.handedOffToHardware &&
          hardwareHandoff != null) {
        final handoff = hardwareHandoff!;
        final reviewArgs = handoff.reviewArgs;
        final proposal = handoff.proposal;
        var proposalConsumed = false;
        try {
          if (!mounted || _activeAccountUuid != accountUuid) return;
          final ledgerArgs = await context.push<LedgerBroadcastArgs>(
            '/send/ledger-sign',
            extra: reviewArgs,
          );
          bool stale() => !mounted || _activeAccountUuid != accountUuid;
          if (ledgerArgs == null || stale()) return;
          final broadcast = await ref.read(consolidationBroadcastProvider)(
            ref: ref,
            l10n: l10n,
            args: reviewArgs,
            ledger: ledgerArgs,
            confirmSaplingParamsDownload: () async => false,
            shouldAbort: () async => stale(),
          );
          proposalConsumed = broadcast.proposalConsumed;
          if (!mounted || _activeAccountUuid != accountUuid) return;

          switch (broadcast.phase) {
            case SendBroadcastPhase.succeeded:
            case SendBroadcastPhase.pendingBroadcast:
              final isPending =
                  broadcast.phase == SendBroadcastPhase.pendingBroadcast;
              final postNotice = isPending
                  ? l10n.sendConsolidateHardwarePendingNotice
                  : proposal.needsMoreBatches
                  ? l10n.sendConsolidateStatusMoreBatchesNotice
                  : proposal.needsMoreAfterConfirmation
                  ? l10n.sendConsolidateStatusMoreAfterConfirmationNotice(
                      kNoteConsolidationConfirmations,
                    )
                  : _isMaxMode
                  ? l10n.sendConsolidateSentWaitMaxNotice(
                      kNoteConsolidationConfirmations,
                    )
                  : l10n.sendConsolidateSentWaitConfirmationsNotice(
                      kNoteConsolidationConfirmations,
                    );
              setState(() {
                if (proposal.needsMoreBatches && !isPending) {
                  _hardwareProgress = HardwareConsolidationProgress(
                    targetNotesMax: reviewArgs.consolidationTargetNotesMax!,
                    remainingSpendable: proposal.remainingSpendableNoteCount,
                    pendingOutputs:
                        reviewArgs.consolidationPriorPendingOutputsCount + 1,
                  );
                } else {
                  _txLimitExceeded = null;
                  if (_isMaxMode) {
                    _isMaxMode = false;
                    _maxQuote = null;
                    _isResolvingMax = false;
                    _amountError = null;
                  }
                }
                _reviewFeeNotice = postNotice;
                _error = null;
              });
              showAppToast(
                context,
                postNotice,
                iconName: isPending ? AppIcons.warning : AppIcons.checkCircle,
              );
              return;
            case SendBroadcastPhase.aborted:
              return;
            case SendBroadcastPhase.failed:
              final errMsg =
                  broadcast.error ?? l10n.sendConsolidateErrorGeneric;
              setState(() {
                _reviewFeeNotice = errMsg;
              });
              showAppToast(
                context,
                errMsg,
                iconName: AppIcons.warning,
                tone: AppToastTone.destructive,
              );
              return;
          }
        } finally {
          if (!proposalConsumed) await _releaseConsolidation(reviewArgs);
        }
      }

      if (!mounted || _activeAccountUuid != accountUuid) return;
      if (outcome == ConsolidateNotesModalOutcome.requote) {
        setState(_invalidateReviewFeeQuote);
        if (_isMaxMode || _step == _SendStep.review) {
          await _refreshReviewQuote();
        } else {
          await _validateAmount();
        }
        return;
      }
      final blockingNotice = outcome.blockingNotice(l10n);
      if (blockingNotice != null) {
        setState(() {
          _txLimitExceeded = null;
          _isMaxMode = false;
          _maxQuote = null;
          _isResolvingMax = false;
          _amountError = null;
          _reviewFeeQuote = null;
          _feeZatoshi = null;
          _reviewFeeNotice = blockingNotice;
          _error = null;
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
            _amountError = null;
            _reviewFeeNotice = l10n.sendConsolidateSentWaitMaxNotice(
              kNoteConsolidationConfirmations,
            );
            _error = null;
          });
        } else {
          setState(() {
            _txLimitExceeded = null;
            _reviewFeeNotice = null;
            _error = null;
          });
          if (_step == _SendStep.review) {
            unawaited(_refreshReviewQuote());
          } else if (_amountText.trim().isNotEmpty) {
            unawaited(_validateAmount());
          }
        }
      }
    } finally {
      if (mounted) setState(() => _isConsolidationSheetOpen = false);
      lease.release();
    }
  }

  void _continueToReview() {
    if (!_amountReady) return;
    _amountFocus.unfocus();
    if (widget.useRouteSteps) {
      unawaited(
        context.push<void>(
          '/send/review',
          extra: MobileSendReviewDraftArgs(
            sendFlowId: _sendFlowId,
            fundingPool: _fundingPool,
            recipient: _addressController.text.trim(),
            addressType: _addressType,
            texAddress: _texAddress,
            requiresTransparentInputs: _requiresTransparentInputs,
            amountText: _amountText,
            feeZatoshi: _feeZatoshi,
            isMaxMode: _isMaxMode && _hasCurrentMaxQuote,
            memo: _memo,
            preserveMemoWhitespace: _preserveMemoWhitespace,
            contactLabel: _contactLabel,
            contactPictureId: _contactPictureId,
            // The pushed review page decides the "Review Payment"
            // framing from these; without them it reads as an ordinary send.
            isPaymentRequest: _isAnsweringPaymentRequest,
            requestedBy: _activePaymentRequestLabel,
            requestedAmountZatoshi: _isAnsweringPaymentRequest
                ? widget.requestedAmountZatoshi
                : null,
            // The memo above is a copy. Keep this page's in step with edits
            // made on the review, or a second review after Back would send
            // the memo from before the edit.
            onMemoEdited: (memo, preserveWhitespace) {
              if (!mounted) return;
              setState(() {
                _memo = memo;
                _preserveMemoWhitespace = preserveWhitespace;
                // The memo changes the fee, so the quote this page holds is
                // stale; re-quote instead of dead-ending Continue.
                if (!_isMaxMode) _invalidateReviewFeeQuote();
              });
              widget.onMemoEdited?.call(memo, preserveWhitespace);
              if (_isMaxMode) {
                unawaited(_resolveMaxEstimate());
              } else {
                unawaited(_validateAmount());
              }
            },
          ),
        ),
      );
      return;
    }
    setState(() => _step = _SendStep.review);
    // Refresh the fee for the review card (the memo may change it).
    unawaited(_refreshReviewQuote());
  }

  // ── Review step ────────────────────────────────────────────────────

  String get _effectiveMemo {
    if (_isDonation) return '';
    if (!_isShieldedAddress) return '';
    return _preserveMemoWhitespace ? _memo : _memo.trim();
  }

  Future<void> _refreshReviewQuote() {
    if (_isMaxMode) return _resolveMaxEstimate();
    return _estimateReviewFee();
  }

  bool _isCurrentReviewFeeRequest({
    required int seq,
    required String accountUuid,
    required String address,
    required String memo,
    required BigInt amountZatoshi,
  }) {
    return mounted &&
        seq == _feeSeq &&
        accountUuid == _activeAccountUuid &&
        address == _transactionAddress &&
        memo == _effectiveMemo &&
        amountZatoshi == parseZecAmount(_amountText.trim());
  }

  Future<void> _estimateReviewFee() async {
    final seq = ++_feeSeq;
    final zatoshi = parseZecAmount(_amountText.trim());
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    final address = _transactionAddress;
    final memo = _effectiveMemo;
    if (zatoshi == null || accountUuid == null) {
      if (mounted) {
        setState(() {
          _feeZatoshi = null;
          _reviewFeeQuote = null;
          _isRefreshingReviewFee = false;
          _reviewFeeRetryAvailable = false;
        });
      }
      return;
    }
    setState(() {
      _feeZatoshi = null;
      _reviewFeeQuote = null;
      _isRefreshingReviewFee = true;
      _amountSignerLimit = null;
      _reviewFeeRetryAvailable = false;
      _reviewFeeNotice = _isUsingCompletedSpendableSnapshot
          ? context.l10n.sendFinishingSync
          : null;
    });
    try {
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
              if (!_isCurrentReviewFeeRequest(
                seq: seq,
                accountUuid: accountUuid,
                address: address,
                memo: memo,
                amountZatoshi: zatoshi,
              )) {
                return null;
              }
              final dbPath = await widget.loadWalletDbPath();
              final endpoint = ref.read(rpcEndpointProvider);
              if (!_isCurrentReviewFeeRequest(
                seq: seq,
                accountUuid: accountUuid,
                address: address,
                memo: memo,
                amountZatoshi: zatoshi,
              )) {
                return null;
              }
              return _estimateFee(
                dbPath: dbPath,
                network: endpoint.networkName,
                accountUuid: accountUuid,
                toAddress: address,
                amountZatoshi: zatoshi,
                memo: memo.isNotEmpty ? memo : null,
              );
            },
          );
      if (fee == null) return;
      if (!_isCurrentReviewFeeRequest(
        seq: seq,
        accountUuid: accountUuid,
        address: address,
        memo: memo,
        amountZatoshi: zatoshi,
      )) {
        return;
      }
      // The native estimate validates funding. A carried display balance can
      // still be lower while transaction history finishes loading.
      if (!_isUsingCompletedSpendableSnapshot && zatoshi + fee > _spendable) {
        setState(() {
          _amountError = _notEnoughZecText;
          _isRefreshingReviewFee = false;
          _reviewFeeRetryAvailable = false;
          _reviewFeeNotice = _notEnoughZecText;
        });
        return;
      }
      setState(() {
        _feeZatoshi = fee;
        _amountError = null;
        _txLimitExceeded = null;
        _reviewFeeQuote = _MobileSendFeeQuote(
          accountUuid: accountUuid,
          fundingPool: _fundingPool,
          address: address,
          memo: memo,
          amountZatoshi: zatoshi,
          feeZatoshi: fee,
        );
        _isRefreshingReviewFee = false;
        _reviewFeeRetryAvailable = false;
        _reviewFeeNotice = null;
      });
    } catch (e) {
      log('MobileSend: review fee estimate failed: $e');
      if (!_isCurrentReviewFeeRequest(
        seq: seq,
        accountUuid: accountUuid,
        address: address,
        memo: memo,
        amountZatoshi: zatoshi,
      )) {
        return;
      }
      if (e is KeystoneBonsaiKeysNeeded) {
        // Retrying cannot help until the device shares its keys.
        setState(() {
          _feeZatoshi = null;
          _reviewFeeQuote = null;
          _isRefreshingReviewFee = false;
          _reviewFeeRetryAvailable = false;
          _reviewFeeNotice = null;
          _missingKeys = (accountUuid, address);
        });
        return;
      }
      final txLimit = parseTxLimitExceededError(e);
      if (txLimit != null && !_tooManyOldNotes) {
        setState(() {
          _feeZatoshi = null;
          _reviewFeeQuote = null;
          _isRefreshingReviewFee = false;
          _reviewFeeRetryAvailable = false;
          _txLimitExceeded = txLimit;
          _reviewFeeNotice = friendlyTxLimitExceededMessage(
            context.l10n,
            txLimit,
          );
        });
        return;
      }
      final lower = e.toString().toLowerCase();
      final limit = quantumSafeSignerLimit(e);
      final insufficientFunds = txLimit != null || isSendShortfall(lower);
      final vaultTooLarge = lower.contains(
        'too large for one vizor vault request',
      );
      setState(() {
        final recipient = newKeysRecipientMessage(context.l10n, e);
        _feeZatoshi = null;
        _reviewFeeQuote = null;
        _isRefreshingReviewFee = false;
        _reviewFeeRetryAvailable =
            limit == null &&
            !insufficientFunds &&
            !vaultTooLarge &&
            recipient == null;
        if (limit != null) {
          _amountError = '';
          _amountSignerLimit = limit;
          _reviewFeeNotice = null;
        } else if (vaultTooLarge) {
          _amountError = '';
          _reviewFeeNotice = context.l10n.vaultPaymentRequestTooLarge;
        } else if (insufficientFunds) {
          _amountError = _notEnoughZecText;
          _reviewFeeNotice = _notEnoughZecText;
        } else {
          _reviewFeeNotice =
              recipient ??
              (lower.contains('sync')
                  ? context.l10n.sendErrorSyncFinishing
                  : context.l10n.sendFeeUnavailableTryAgain);
        }
      });
    }
  }

  Future<void> _editMemo() async {
    // A bottom sheet, not a top-pinned card: the modal rises from the
    // bottom and the sheet frame floats it 16px above the software
    // keyboard (Figma `Review Add Memo`, 4638:74505).
    final next = await showMobileMemoSheet(context, initial: _memo);
    if (next == null || !mounted) return;
    setState(() {
      _memo = next;
      _preserveMemoWhitespace = false;
    });
    widget.onMemoEdited?.call(_memo, _preserveMemoWhitespace);
    unawaited(_refreshReviewQuote());
  }

  Future<void> _showFeeInfo() => showMobileTxFeeInfoSheet(context);

  /// Whether this send is still answering the payment request it opened from.
  ///
  /// The request's framing is a claim about who the money is going to, so it
  /// only holds while the recipient is the one the request named. Retype the
  /// address and this is an ordinary send again — the same rule
  /// `_activePaymentRequest` applies on desktop, and the reason an
  /// attacker-supplied label can never be shown over an address the request
  /// did not ask for.
  bool get _isAnsweringPaymentRequest =>
      widget.isPaymentRequest &&
      !_paymentRequestDetached &&
      (widget.initialRecipient?.trim() ?? '') == _addressController.text.trim();

  /// The request's label, or null once the recipient no longer matches.
  String? get _activePaymentRequestLabel =>
      _isAnsweringPaymentRequest ? widget.paymentRequestLabel : null;

  /// The requested amount, but only while the reviewed amount is a different
  /// number. The info block above already states what is being sent; repeating
  /// the same figure as "Requested" would be noise.
  String? get _requestedAmountNotice {
    if (!_isAnsweringPaymentRequest) return null;
    final requested = widget.requestedAmountZatoshi;
    if (requested == null) return null;
    if (requested == parseZecAmount(_amountText.trim())) return null;
    return ZecAmount.fromZatoshi(requested).activityDetail.toString();
  }

  void _openStatusRoute(Object extra) {
    if (widget.useRouteSteps) {
      final router = GoRouter.of(context);
      _exitSend();
      unawaited(router.push<void>('/send/status', extra: extra));
      return;
    }
    context.pushReplacement('/send/status', extra: extra);
  }

  /// Confirm & send, under a `externalActionGuardProvider` hold.
  ///
  /// Between the tap on Confirm and the status route being on screen, a
  /// `zcash:` link would otherwise be delivered as a card over the review —
  /// the drain policy's "a broadcast is running on `/send/status`" row
  /// cannot see a send that has not reached that route yet. The card then
  /// outlives the route change (it is hosted above the router), and its
  /// Review or Edit would dispose the status screen mid-broadcast: the
  /// transaction is on the network with no receipt, or the proposal leaks
  /// if the broadcast had not started. The hold parks the link for the
  /// window; when it lifts, the app re-runs the drain against `/send/status`,
  /// which waits for the receipt.
  Future<void> _confirmAndSend() async {
    if (_phase != _SendPhase.compose ||
        _isConfirmingSend ||
        _pendingCancellation != null) {
      return;
    }
    _acquireConfirmBusySurface();
    try {
      await _confirmAndSendHeld();
    } finally {
      _releaseConfirmBusySurface();
    }
  }

  void _acquireConfirmBusySurface() {
    _confirmLease ??= _externalActionGuard.acquire();
  }

  /// Safe after the element is gone: the notifier is app-scoped, and this
  /// runs from an async continuation, never from `dispose` (which has its
  /// own release).
  void _releaseConfirmBusySurface() {
    _confirmLease?.release();
    _confirmLease = null;
  }

  Future<void> _confirmAndSendHeld() async {
    if (_isDonation &&
        !donationFeatureEnabledForNetwork(
          ref.read(rpcEndpointProvider).networkName,
        )) {
      context.go('/settings');
      return;
    }
    if (!_hasValidAddress ||
        _isResolvingMax ||
        (_isMaxMode && !_hasCurrentMaxQuote)) {
      return;
    }
    if (!_hasCurrentReviewFeeQuote) {
      unawaited(_refreshReviewQuote());
      return;
    }
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;
    final hardwareSignerKind = ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(accountUuid);
    final amountZatoshi = parseZecAmount(_amountText.trim());
    if (amountZatoshi == null || amountZatoshi <= BigInt.zero) return;
    final reviewedFeeZatoshi = _feeZatoshi!;
    final address = _addressController.text.trim();
    final memo = _effectiveMemo;
    final recipientRevision = _addressSeq;
    final transactionAddress = _transactionAddress;
    final proposalNetwork = ref.read(rpcEndpointProvider).networkName;

    setState(() {
      _isConfirmingSend = true;
      _error = null;
    });

    SendReviewArgs args;
    try {
      args = await proposeSendTransfer(
        prepareHardwareKeys: true,
        ref: ref,
        loadDbPath: widget.loadWalletDbPath,
        accountUuid: accountUuid,
        fundingPool: _fundingPool,
        sendFlowId: _sendFlowId,
        address: address,
        addressType: _addressType,
        texAddress: _texAddress,
        requiresTransparentInputs: _requiresTransparentInputs,
        amountZatoshi: amountZatoshi,
        memo: memo.isNotEmpty ? memo : null,
        isPaymentRequest: _isAnsweringPaymentRequest,
        flowKind: widget.flowKind,
      );
    } catch (e) {
      log('MobileSend: propose error: $e');
      if (!mounted) return;
      if (accountUuid != _activeAccountUuid ||
          recipientRevision != _addressSeq ||
          transactionAddress != _transactionAddress ||
          proposalNetwork != ref.read(rpcEndpointProvider).networkName) {
        setState(() => _isConfirmingSend = false);
        return;
      }
      final txLimit = parseTxLimitExceededError(e);
      if (txLimit != null) {
        if (txLimit.consolidatable) {
          setState(() {
            _isConfirmingSend = false;
            _txLimitExceeded = txLimit;
            _reviewFeeNotice = friendlyTxLimitExceededMessage(
              context.l10n,
              txLimit,
            );
          });
          unawaited(_openConsolidateNotesSheet(txLimit));
          return;
        }
        setState(() {
          _isConfirmingSend = false;
          _phase = _SendPhase.failed;
          _error = SendErrorMessage(
            friendlyTxLimitExceededMessage(context.l10n, txLimit),
          );
        });
        return;
      }
      setState(() {
        _isConfirmingSend = false;
        _phase = _SendPhase.failed;
        _error = SendErrorMessage.proposal(
          context.l10n,
          e,
          fromVault: _fromVault,
          flowKind: widget.flowKind,
        );
      });
      return;
    }
    if (!mounted ||
        accountUuid != _activeAccountUuid ||
        recipientRevision != _addressSeq ||
        transactionAddress != _transactionAddress ||
        proposalNetwork != ref.read(rpcEndpointProvider).networkName) {
      // Awaited: `_confirmAndSend`'s hold on the payment-URI latch lifts when
      // this returns, and a link parked behind it would otherwise be
      // pre-checked against inputs this proposal still holds.
      await discardSendProposal(
        syncNotifier: _syncNotifier,
        accountUuid: args.proposalAccountUuid,
        proposalId: args.proposalId,
        sendFlowId: _sendFlowId,
        logContext: 'MobileSend(stale proposal)',
      );
      if (mounted) setState(() => _isConfirmingSend = false);
      return;
    }
    if (args.feeZatoshi != reviewedFeeZatoshi) {
      await _recoverCancelledProposal(args);
      if (!mounted) return;
      // Recovery may have failed, switched accounts, or recomputed Max. Keep
      // that result instead of replacing it with the discarded proposal's fee.
      if (_pendingCancellation != null ||
          !_hasCurrentReviewFeeQuote ||
          _isMaxMode ||
          !_reviewFeeQuote!.matches(
            accountUuid: accountUuid,
            address: transactionAddress,
            memo: memo,
            fundingPool: _fundingPool,
            amountZatoshi: amountZatoshi,
            feeZatoshi: _feeZatoshi,
          )) {
        return;
      }
      setState(() {
        _reviewFeeNotice = context.l10n.sendFeeUpdatedAfterSync;
      });
      return;
    }
    setState(() {
      _feeZatoshi = args.feeZatoshi;
      _reviewFeeRetryAvailable = false;
      _reviewFeeNotice = null;
    });

    if (hardwareSignerKind == HardwareSignerKind.ledger &&
        isLedgerBonsaiProposal(ref, args)) {
      ref.read(ledgerBonsaiPaymentProgressProvider.notifier).clear();
      // Keep the draft beneath the signing sheet until the device accepts.
      final status = context.push<LedgerReviewReturn>(
        '/send/status',
        extra: args,
      );
      _releaseConfirmBusySurface();
      final result = await status;
      if (!mounted || result == null) return;
      _acquireConfirmBusySurface();
      if (result == LedgerReviewReturn.notAccepted) {
        showAppToast(context, context.l10n.ledgerFailureMsgRejectedNewRequest);
      }
      // The status route has already released the inputs and refreshed balances.
      await _recoverCancelledProposal(args, releasedByStatus: true);
      return;
    }
    if (hardwareSignerKind == HardwareSignerKind.ledger) {
      final ledger = await context.push<LedgerBroadcastArgs>(
        '/send/ledger-sign',
        extra: args,
      );
      if (ledger == null) {
        await _recoverCancelledProposal(args);
        return;
      }
      if (!mounted) return;
      _openStatusRoute(ledger);
      return;
    }

    KeystoneBroadcastArgs? keystone;
    if (hardwareSignerKind == HardwareSignerKind.keystone) {
      // Hand the PCZT to the device for the spend-auth signature; the
      // signing screen owns the QR display/scan round trip.
      keystone = await context.push<KeystoneBroadcastArgs>(
        '/send/keystone-sign',
        extra: args,
      );
      if (keystone == null) {
        await _recoverCancelledProposal(args);
        return;
      }
      if (!mounted) return;
      _openStatusRoute(keystone);
      return;
    }

    if (!mounted) return;
    final review = await prepareSendStatus(ref, args, hardwareSignerKind);
    if (review == null) {
      await _recoverCancelledProposal(args);
      return;
    }
    if (mounted) _openStatusRoute(review);
  }

  Future<void> _recoverCancelledProposal(
    SendReviewArgs args, {
    bool releasedByStatus = false,
  }) async {
    if (mounted) {
      setState(() {
        _pendingCancellation = args;
        _isConfirmingSend = true;
        _invalidateReviewFeeQuote();
        _validateSeq++;
        _maxSeq++;
        _maxQuote = null;
        _isResolvingMax = false;
      });
    }
    final released =
        releasedByStatus ||
        await discardSendProposal(
          syncNotifier: _syncNotifier,
          accountUuid: args.proposalAccountUuid,
          proposalId: args.proposalId,
          sendFlowId: args.sendFlowId,
          logContext: 'MobileSend(cancelled proposal)',
        );
    if (!mounted) return;
    if (!released) {
      setState(() {
        _isConfirmingSend = false;
        _reviewFeeNotice = context.l10n.commonCancellationFailed;
      });
      return;
    }
    setState(() {
      _pendingCancellation = null;
      _amountError = '';
      _phase = _SendPhase.compose;
    });
    // Re-read the current account and amount through the normal quote path.
    // Nothing may re-enable Confirm using the balance cached while inputs
    // were reserved, including a Max quote from the first signing attempt.
    await _refreshReviewQuote();
    if (mounted) setState(() => _isConfirmingSend = false);
  }

  Future<void> _retryCancelledProposal() async {
    final args = _pendingCancellation;
    if (args == null || _isConfirmingSend) return;
    _acquireConfirmBusySurface();
    try {
      await _recoverCancelledProposal(args);
    } finally {
      _releaseConfirmBusySurface();
    }
  }

  // ── Navigation ─────────────────────────────────────────────────────

  void _exitSend() {
    if (_fromVault) {
      returnToQuantumSafeStorage(context);
    } else {
      exitSendFlow(context, widget.flowKind);
    }
  }

  void _cancelSend() {
    if (_sendBusy) return;
    if (_isDonation) {
      context.go('/settings');
      return;
    }
    if (widget.useRouteSteps) {
      _exitSend();
      return;
    }
    context.pop();
  }

  void _handleBack() {
    if (_sendBusy) return;
    switch (_phase) {
      case _SendPhase.failed:
        setState(() => _phase = _SendPhase.compose);
        return;
      case _SendPhase.compose:
        break;
    }
    switch (_step) {
      case _SendStep.recipient:
        // First compose step: pop to wherever we came from, or fall back to
        // /home when there's nothing to pop. A payment-URI deep link can make
        // /send the navigation root, leaving the back button with nowhere to go.
        if (_canPopRoute) {
          context.pop();
        } else {
          _exitSend();
        }
      case _SendStep.amount:
        _amountFocus.unfocus();
        if (!_isAnsweringPaymentRequest) {
          setState(_clearComposedPayment);
        }
        if (widget.useRouteSteps) {
          if (_canPopRoute) {
            // Normal flow: amount is a pushed /send/amount page — pop it back
            // to the recipient page, handing up the amount composed here so
            // the page below does not re-push its stale copy.
            context.pop(_amountStepResult);
          } else {
            // A prefilled-amount deep link landed on the amount step of the
            // root /send route (no page to pop), so popping is a dead end.
            // Step back to recipient in place; the address is already filled.
            setState(() => _step = _SendStep.recipient);
          }
          return;
        }
        setState(() => _step = _SendStep.recipient);
      case _SendStep.review:
        if (widget.useRouteSteps && _canPopRoute) {
          context.pop();
          return;
        }
        if (_isDonation) {
          context.go('/donation');
          return;
        }
        // A review opened from the payment-request card enters through `go`,
        // which makes /send/review the whole stack: there is no page under it
        // to pop to. Step back in place instead, the way the deep-linked
        // amount step does; from there the recipient step's own fallback
        // still leads home.
        setState(() {
          _step = _SendStep.amount;
          _reviewFeeNotice = null;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _amountFocus.requestFocus();
        });
    }
  }

  _ReviewRecipientPresentation _reviewRecipientPresentation({
    required String address,
    required Iterable<AddressBookContact> contacts,
    required Map<String, AccountInfo> ownAccounts,
  }) {
    final contact = sendRecipientContactFor(
      contacts: contacts,
      address: address,
    );
    if (contact != null) {
      final label = contact.label.trim();
      return _ReviewRecipientPresentation(
        headline: label,
        verifyTitle: label,
        profilePictureId: contact.profilePictureId,
      );
    }

    final account = _ownAccountForAddress(ownAccounts, address);
    if (account != null) {
      return _ReviewRecipientPresentation(
        headline: account.name,
        verifyTitle: account.name,
        profilePictureId: account.profilePictureId,
      );
    }

    final rememberedContactLabel = _contactLabel?.trim();
    if (rememberedContactLabel != null && rememberedContactLabel.isNotEmpty) {
      return _ReviewRecipientPresentation(
        headline: rememberedContactLabel,
        verifyTitle: rememberedContactLabel,
        profilePictureId: _contactPictureId,
      );
    }

    final fallbackLabel = _fallbackAddressTypeLabel();
    return _ReviewRecipientPresentation(
      headline: fallbackLabel,
      verifyTitle: fallbackLabel,
      useZecIcon: true,
    );
  }

  String _fallbackAddressTypeLabel() {
    return switch (_addressType) {
      'quantum_safe' => context.l10n.poolQuantumSafe,
      'unified' => context.l10n.commonShieldedAddress,
      'sapling' => context.l10n.commonShieldedAddress,
      'transparent' => context.l10n.commonTransparentAddress,
      'tex' => context.l10n.sendAddressTypeTex,
      _ => context.l10n.commonZcashAddress,
    };
  }

  AccountInfo? _ownAccountForAddress(
    Map<String, AccountInfo> ownAccounts,
    String address,
  ) {
    final target = address.trim();
    if (target.isEmpty) return null;
    final account = ownAccounts[target];
    if (account == null || account.name.trim().isEmpty) return null;
    return account;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onAmountEdited != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reportAmountEditedIfChanged();
      });
    }
    ref.listen<double?>(zecLiveUsdUnitPriceProvider, (previous, next) {
      if (previous == next || !mounted) return;
      _handleZecUsdPriceChanged(next);
    });

    ref.listen(rpcEndpointProvider.select((v) => v.networkName), (
      previous,
      next,
    ) {
      if (previous != next) _handleAddressChanged();
    });
    ref.listen(accountProvider.select((v) => v.value?.activeAccountUuid), (
      previous,
      next,
    ) {
      if (previous == next) return;
      setState(() {
        // This requirement belongs to the recipient, not the sending account.
        _validateSeq++;
        _clearMaxMode();
        _invalidateReviewFeeQuote();
      });
    });
    final accountUuid = ref.watch(
      accountProvider.select((value) => value.value?.activeAccountUuid),
    );
    ref.watch(_mobileSendSpendableStateProvider(accountUuid));
    ref.watch(waitForFunding(accountUuid, _funding));
    // Funds that start or stop confirming change what an amount above the
    // spendable balance means, without changing that balance.
    // An amount that already fits is unaffected, and is not re-quoted.
    ref.listen(waitForFunding(accountUuid, _funding), (previous, next) {
      if (previous == next ||
          _isConfirmingSend ||
          _preserveConsolidationPlan ||
          _isMaxMode) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _isConfirmingSend ||
            _preserveConsolidationPlan ||
            _isMaxMode ||
            _amountError == null ||
            _step != _SendStep.amount ||
            _amountText.trim().isEmpty) {
          return;
        }
        unawaited(_validateAmount());
      });
    });
    ref.listen(_mobileSendSpendableStateProvider(accountUuid), (
      previous,
      next,
    ) {
      if (previous == next ||
          _isConfirmingSend ||
          _preserveConsolidationPlan ||
          _pendingCancellation != null) {
        return;
      }
      final releasedSnapshot =
          previous?.freshness == SpendableBalanceFreshness.lastCompletedSync &&
          next.freshness != SpendableBalanceFreshness.lastCompletedSync;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _isConfirmingSend ||
            _preserveConsolidationPlan ||
            _pendingCancellation != null) {
          return;
        }
        if (_isMaxMode) {
          // The native quote already waits for scanning; publishing history
          // need not restart an in-flight or completed quote.
          if (releasedSnapshot &&
              previous?.pools == next.pools &&
              (_isResolvingMax || _hasCurrentMaxQuote)) {
            return;
          }
          unawaited(_resolveMaxEstimate());
        } else if (_step == _SendStep.amount && _amountText.trim().isNotEmpty) {
          unawaited(_validateAmount());
        } else if (_step == _SendStep.review &&
            !_isRefreshingReviewFee &&
            (next.freshness == SpendableBalanceFreshness.lastCompletedSync ||
                !_hasCurrentReviewFeeQuote)) {
          unawaited(_refreshReviewQuote());
        }
      });
    });
    final colors = context.colors;
    final safePadding = MediaQuery.paddingOf(context);
    final showRecipientFocusOverlay = _showRecipientFocusOverlay;
    final showRecipientFieldLayer =
        _phase == _SendPhase.compose && _step == _SendStep.recipient;
    final recipientSupportingLine = showRecipientFieldLayer
        ? _buildAddressSupportingLine(context)
        : null;
    final recipientSupportingSpaceHeight = _addressSupportingSpaceHeight(
      recipientSupportingLine,
    );

    final title = switch (_phase) {
      _SendPhase.compose => switch (_step) {
        _SendStep.recipient => context.l10n.commonSelectRecipient,
        _SendStep.amount => context.l10n.sendStepEnterAmount,
        _SendStep.review =>
          _isDonation
              ? context.l10n.sendStepReviewDonation
              : _isAnsweringPaymentRequest
              ? context.l10n.commonReviewPayment
              : context.l10n.sendStepReviewSend,
      },
      _SendPhase.failed =>
        _isDonation
            ? context.l10n.sendStatusDonationFailed
            : context.l10n.commonSendFailed,
    };

    final body = switch (_phase) {
      _SendPhase.compose => switch (_step) {
        _SendStep.recipient => _buildRecipientStep(
          context,
          hasFocusedRecipient: showRecipientFocusOverlay,
        ),
        _SendStep.amount => _buildAmountStep(context),
        _SendStep.review => _buildReviewStep(context),
      },
      _ => _buildStatus(context),
    };

    return MobileSidebarExitScope(
      canNavigate: !_sendBusy,
      child: PopScope<void>(
        canPop: _routePopAllowed,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleBack();
        },
        child: Scaffold(
          backgroundColor: colors.background.window,
          resizeToAvoidBottomInset: true,
          body: AppToastHost(
            child: Stack(
              children: [
                SafeArea(
                  child: Column(
                    children: [
                      MobileTopNav.back(
                        title: title,
                        onBack: _sendBusy ? null : _handleBack,
                      ),
                      Expanded(
                        child: AbsorbPointer(
                          absorbing: _isConsolidationSheetOpen,
                          child: body,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showRecipientFieldLayer && recipientSupportingLine != null)
                  Positioned(
                    key: const ValueKey(
                      'mobile_send_recipient_supporting_layer',
                    ),
                    top:
                        safePadding.top +
                        kMobileTopNavHeight +
                        AppSpacing.s +
                        AppInputSizing.height,
                    left: safePadding.left + kMobilePageMargin,
                    right: safePadding.right + kMobilePageMargin,
                    child: _buildAddressErrorSpace(recipientSupportingLine),
                  ),
                if (showRecipientFocusOverlay) ...[
                  Positioned.fill(
                    key: const ValueKey(
                      'mobile_send_recipient_focus_scrim_layer',
                    ),
                    child: GestureDetector(
                      key: const ValueKey('mobile_send_recipient_focus_scrim'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _addressFocus.unfocus,
                      child: ColoredBox(color: colors.background.neutralScrim),
                    ),
                  ),
                ],
                if (showRecipientFieldLayer)
                  Positioned(
                    key: const ValueKey('mobile_send_recipient_field_layer'),
                    top: safePadding.top + kMobileTopNavHeight + AppSpacing.s,
                    // This layer sits outside SafeArea to paint the focus
                    // backdrop, but its controls share the body's safe bounds.
                    left: safePadding.left + kMobilePageMargin,
                    right: safePadding.right + kMobilePageMargin,
                    child: _buildAddressFieldGroup(
                      context,
                      supportingSpaceHeight: recipientSupportingSpaceHeight,
                    ),
                  ),
                if (showRecipientFocusOverlay) ...[
                  if (_showRecipientContinue)
                    Positioned(
                      key: const ValueKey(
                        'mobile_send_recipient_focus_continue_layer',
                      ),
                      left: safePadding.left + kMobilePageMargin,
                      right: safePadding.right + kMobilePageMargin,
                      bottom: safePadding.bottom + kMobileFooterGap,
                      child: _buildRecipientContinueButton(
                        context,
                        useBackdropColors: true,
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Step bodies ────────────────────────────────────────────────────

  /// Null until both lists first resolve, so Recents never arrives late and
  /// pushes Contacts down. A failed Recents load still shows Contacts.
  RecipientSuggestions<SendRecentRecipient>? _recipientSuggestions() {
    final accountUuid = ref.watch(
      accountProvider.select((state) => state.value?.activeAccountUuid),
    );
    final recents = accountUuid == null
        ? null
        : ref.watch(recentSendRecipientsProvider(accountUuid));
    final addressBook = ref.watch(addressBookProvider);
    bool pending(AsyncValue<Object?>? value) =>
        value != null && !value.hasValue && !value.hasError;
    if (pending(recents) || pending(addressBook)) return null;
    final allContacts =
        addressBook.value?.contacts ?? const <AddressBookContact>[];
    final ownAccounts =
        ref.watch(ownAccountAddressesProvider).value ??
        const <String, AccountInfo>{};
    return matchRecipientSuggestions(
      query: _addressController.text,
      network: AddressBookNetwork.zcash,
      recents: accountUuid == null
          ? const <SendRecentRecipient>[]
          : visibleSendRecentRecipients(
              stored: recents?.value ?? const [],
              accountUuid: accountUuid,
              ownAccounts: ownAccounts,
            ),
      recentAddress: (recent) => recent.address,
      // A recent sent to another account shows, and is found by, its name.
      recentLabel: (recent) => switch (sendReviewRecipientFor(
        contacts: allContacts,
        address: recent.address,
        ownAccounts: ownAccounts,
      )) {
        SendReviewContactRecipient(:final name) => name,
        _ => null,
      },
      contacts: filterAddressBookContacts(
        allContacts,
        query: '',
        networks: const {AddressBookNetwork.zcash},
      ),
    );
  }

  /// Field text that names a contact is a search, so the step keeps the
  /// matches instead of calling it an invalid address. The error also waits
  /// for the lists to load, so it does not flash before a match arrives.
  bool get _showAddressError {
    if (_recipientIssue != null) return true;
    if (_addressType != 'invalid' && _addressType != 'error') return false;
    final suggestions = _recipientSuggestions();
    return suggestions != null && !suggestions.isSearch;
  }

  void _selectRecent(SendRecentRecipient recent) {
    final address = recent.address.trim();
    final recipient = sendReviewRecipientFor(
      contacts: ref.read(addressBookProvider).value?.contacts ?? const [],
      address: address,
      ownAccounts: ref.read(ownAccountAddressesProvider).value ?? const {},
    );
    _addressController.value = TextEditingValue(
      text: address,
      selection: TextSelection.collapsed(offset: address.length),
    );
    // A named recent keeps its name, as picking it under Contacts does.
    final named = switch (recipient) {
      SendReviewContactRecipient(:final name) when name.isNotEmpty => recipient,
      _ => null,
    };
    setState(() {
      _contactLabel = named?.name;
      _contactPictureId = named?.profilePictureId;
    });
    _handleAddressChanged(clearContact: false);
  }

  Widget _buildRecipientStep(
    BuildContext context, {
    required bool hasFocusedRecipient,
  }) {
    final colors = context.colors;
    final suggestions = _recipientSuggestions();
    final allContacts =
        ref.watch(addressBookProvider).value?.contacts ??
        const <AddressBookContact>[];
    final ownAccounts =
        ref.watch(ownAccountAddressesProvider).value ??
        const <String, AccountInfo>{};

    Widget buildRecentRow(SendRecentRecipient recent) {
      final recipient = sendReviewRecipientFor(
        contacts: allContacts,
        address: recent.address,
        ownAccounts: ownAccounts,
      );
      final named = recipient is SendReviewContactRecipient ? recipient : null;
      return MobileRecipientRow(
        key: ValueKey('mobile_send_recent_${recent.address}'),
        name: named?.name,
        profilePictureId: named?.profilePictureId,
        address: recent.address,
        isShielded: recent.isShielded,
        isQuantumSafe: recent.addressType == 'quantum_safe',
        onTap: () => _selectRecent(recent),
      );
    }

    return Column(
      children: [
        Expanded(
          // The viewport starts below the pinned field layer, so scrolled
          // rows fade out there instead of showing around the field.
          child: Padding(
            padding: EdgeInsets.only(top: AppSpacing.s + _recipientFieldHeight),
            child: MobileTopScrollFade(
              child: MobileBottomScrollFade(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                    kMobilePageMargin,
                    AppSpacing.md,
                    kMobilePageMargin,
                    AppSpacing.md,
                  ),
                  children: [
                    Semantics(
                      button: true,
                      child: GestureDetector(
                        key: const ValueKey('mobile_send_scan_row'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => unawaited(_openScanner()),
                        child: SizedBox(
                          height: 44,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppAssetSize.padding,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  key: const ValueKey(
                                    'mobile_send_scan_icon_frame',
                                  ),
                                  width: AppAssetSize.size,
                                  height: AppAssetSize.size,
                                  decoration: BoxDecoration(
                                    color:
                                        colors.background.neutralSubtleOpacity,
                                    borderRadius: BorderRadius.circular(
                                      AppRadii.full,
                                    ),
                                  ),
                                  child: Center(
                                    child: AppIcon(
                                      AppIcons.qr,
                                      size: AppAssetSize.icon,
                                      color: colors.icon.accent,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.s),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      _RecipientLineText(
                                        context.l10n.sendScanQrTitle,
                                        color: colors.text.accent,
                                      ),
                                      const SizedBox(height: AppSpacing.xxs),
                                      _RecipientLineText(
                                        context.l10n.sendScanQrSubtitle,
                                        color: colors.text.secondary,
                                        fontWeight: FontWeight.w400,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (suggestions != null &&
                        suggestions.recents.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.md),
                      MobileRecipientSection(
                        key: const ValueKey('mobile_send_recents_section'),
                        title: context.l10n.sendRecentsSection,
                        children: [
                          for (final recent in suggestions.recents)
                            buildRecentRow(recent),
                        ],
                      ),
                    ],
                    if (suggestions != null &&
                        suggestions.contacts.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.md),
                      MobileRecipientSection(
                        key: const ValueKey('mobile_send_contacts_section'),
                        title: context.l10n.commonContacts,
                        children: [
                          for (final contact in suggestions.contacts)
                            MobileRecipientRow(
                              key: ValueKey(
                                'mobile_send_contact_${contact.id}',
                              ),
                              name: contact.label,
                              profilePictureId: contact.profilePictureId,
                              address: contact.address,
                              onTap: () => _selectContact(contact),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_showRecipientContinue && !hasFocusedRecipient)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              0,
              kMobilePageMargin,
              kMobileFooterGap,
            ),
            child: _buildRecipientContinueButton(context),
          ),
      ],
    );
  }

  Widget _buildAddressFieldGroup(
    BuildContext context, {
    required double supportingSpaceHeight,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _step != _SendStep.recipient) return;
      final box = _recipientFieldMeasureKey.currentContext?.findRenderObject();
      if (box is RenderBox &&
          box.hasSize &&
          (box.size.height - _recipientFieldHeight).abs() > 0.5) {
        setState(() => _recipientFieldHeight = box.size.height);
      }
    });
    return KeyedSubtree(
      key: _recipientFieldMeasureKey,
      child: Column(
        key: const ValueKey('mobile_send_address_field_group'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildAddressField(context),
          // The actual supporting line is below the scrim. Reserve its space
          // here without mounting a second copy or obscuring it.
          SizedBox(height: supportingSpaceHeight),
          if (_recipientTarget.canRequireTransparentInputs)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s),
              child: MobileSurfaceCard(
                key: const ValueKey('mobile_send_transparent_inputs_card'),
                child: TransparentInputsOption(
                  fromVault: _fromVault,
                  value: _requiresTransparentInputs,
                  onChanged: _isConfirmingSend
                      ? null
                      : _setRequiresTransparentInputs,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAddressField(BuildContext context) {
    final colors = context.colors;
    final showAction = _addressFocus.hasFocus;
    final hasAddressError = _showAddressError;
    return MobileTextField(
      key: const ValueKey('mobile_send_address_field'),
      fieldKey: const ValueKey('mobile_send_address_input'),
      controller: _addressController,
      focusNode: _addressFocus,
      hintText: context.l10n.sendRecipientHint,
      leading: SizedBox(
        width: AppInputSizing.iconWrapWidth,
        height: AppInputSizing.height,
        child: Align(
          alignment: Alignment.centerRight,
          child: AppIcon(
            AppIcons.plane,
            size: 20,
            color: _addressController.text.trim().isEmpty
                ? colors.icon.regular
                : colors.icon.accent,
          ),
        ),
      ),
      restingBorderColor: hasAddressError
          ? colors.border.utilityDestructive
          : null,
      focusedBorderColor: hasAddressError
          ? colors.border.utilityDestructive
          : const Color(0x00000000),
      focusedBoxShadow: const [],
      trailing: showAction
          ? SizedBox(
              key: const ValueKey('mobile_send_address_action_slot'),
              width: _kMobileSendAddressActionSlotWidth,
              height: AppInputSizing.height,
              child: Center(
                child: _AddressFieldActionButton(
                  action: _addressController.text.trim().isEmpty
                      ? _AddressFieldAction.paste
                      : _AddressFieldAction.clear,
                  onTap: _addressController.text.trim().isEmpty
                      ? () => unawaited(_pasteAddress())
                      : _clearAddress,
                ),
              ),
            )
          : null,
      inputFormatters: [sendRecipientInputFormatter(context)],
      onChanged: _handleAddressEdited,
      keyboardType: TextInputType.text,
    );
  }

  Widget? _buildAddressSupportingLine(BuildContext context) {
    final colors = context.colors;
    final showError = _showAddressError;
    // The reserved line shows the validation error, or — when the address is
    // valid and matches a saved contact / own account — the resolved name so
    // the user knows the pasted/typed address is the intended one.
    Widget? line;
    if (showError) {
      line = Text(
        _recipientIssue?.text(context.l10n) ??
            (_addressType == 'invalid'
                // A wrong-network address is well-formed, so "Invalid address"
                // would send the user hunting for a typo that is not there.
                ? (_addressWrongNetwork
                      ? context.l10n.sendRecipientWrongNetwork
                      : isZcashPaymentLink(_addressController.text)
                      ? context.l10n.sendRecipientUnreadableRequestLink
                      : context.l10n.sendInvalidAddress)
                : context.l10n.sendAddressValidationFailed),
        style: AppTypography.labelLarge.copyWith(
          color: colors.text.destructive,
        ),
      );
    } else if (_hasValidAddress) {
      final address = _addressController.text.trim();
      final ownAccounts =
          ref.watch(ownAccountAddressesProvider).value ?? const {};
      final recipient = sendReviewRecipientFor(
        contacts:
            ref.watch(addressBookProvider).value?.contacts ??
            const <AddressBookContact>[],
        address: address,
        ownAccounts: ownAccounts,
      );
      if (recipient is SendReviewContactRecipient) {
        line = ContactNameInline(
          key: const ValueKey('mobile_send_address_contact_match'),
          // An address of one of the user's own accounts is marked as theirs.
          name: ownAccounts.containsKey(address)
              ? context.l10n.sendRecipientOwnAccountName(recipient.name)
              : recipient.name,
          textStyle: AppTypography.labelLarge.copyWith(
            color: colors.text.secondary,
          ),
          iconSize: 16,
        );
      }
    }
    return line;
  }

  double _addressSupportingSpaceHeight(Widget? line) =>
      line == null && _recipientTarget.canRequireTransparentInputs
      ? AppSpacing.xs
      : _kMobileSendAddressErrorGap + _kMobileSendRecipientLineHeight;

  Widget _buildAddressErrorSpace(Widget? line) {
    return SizedBox(
      height: _addressSupportingSpaceHeight(line),
      child: line == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: _kMobileSendAddressErrorGap),
              child: Align(alignment: Alignment.topLeft, child: line),
            ),
    );
  }

  Widget _buildRecipientContinueButton(
    BuildContext context, {
    bool useBackdropColors = false,
  }) {
    final colors = context.colors;
    return SizedBox(
      width: double.infinity,
      child: AppButton(
        key: const ValueKey('mobile_send_continue'),
        expand: true,
        constrainContent: true,
        disabledBackgroundColor: useBackdropColors
            ? Color.alphaBlend(
                colors.button.disabled.bg,
                colors.surface.input.primary,
              )
            : null,
        enabledBorderColor: useBackdropColors
            ? colors.border.subtleOpacity
            : null,
        onPressed: _hasValidAddress ? _continueToAmount : null,
        child: Text(
          _addressController.text.trim().isEmpty
              ? context.l10n.sendEnterAddressToContinue
              : context.l10n.commonContinue,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }

  Widget _buildAmountStep(BuildContext context) {
    final colors = context.colors;
    final recipient = sendReviewRecipientFor(
      contacts:
          ref.watch(addressBookProvider).value?.contacts ??
          const <AddressBookContact>[],
      address: _addressController.text.trim(),
      ownAccounts: ref.watch(ownAccountAddressesProvider).value ?? const {},
    );
    final recipientLabel = recipient is SendReviewContactRecipient
        ? recipient.name
        : _contactLabel;
    final recipientPictureId = recipient is SendReviewContactRecipient
        ? recipient.profilePictureId
        : _contactPictureId;
    final zecUsdUnitPrice = ref.watch(zecLiveUsdUnitPriceProvider);
    final balance = _displaySpendable;
    final spendableText = balance == null
        ? context.l10n.sendFinishingSync
        : hideAmountIfPrivacyMode(
            ZecAmount.fromZatoshi(
              balance,
            ).pretty(denomStyle: ZecDenomStyle.upper).toString(),
            privacyModeEnabled: ref.watch(privacyModeProvider),
          );
    final limitNotice = _signerLimitNotice;
    final upgrade = _watchUpgradeFirst();
    final upgradeFirst = upgrade?.move;
    final sendable = _watchSendableWithoutUpgrade();
    // The button says the rest.
    final notice = upgrade != null && upgrade.confirming
        ? context.l10n.keySwitchConfirming
        : sendable == null
        ? _reviewFeeNotice
        : context.l10n.sendUpToNow(sendable);
    final showError =
        limitNotice != null ||
        (_amountError != null && _amountError!.isNotEmpty);
    final amountStyle = AppTypography.displayLarge.copyWith(
      color: showError ? colors.text.destructive : colors.text.accent,
      fontSize: _kMobileSendAmountFontSize,
      height: _kMobileSendAmountLineHeightPx / _kMobileSendAmountFontSize,
      fontWeight: FontWeight.w500,
    );
    final amountUnitStyle = amountStyle.copyWith(
      color: amountStyle.color?.withValues(alpha: 0.5),
      fontSize: _kMobileSendAmountUnitFontSize,
      height: _kMobileSendAmountLineHeightPx / _kMobileSendAmountUnitFontSize,
    );

    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              kMobilePageMargin,
              AppSpacing.sm,
              kMobilePageMargin,
              0,
            ),
            // Spare height gives the amount breathing room, split above and
            // below it. A short phone with the keyboard up keeps the compact
            // layout, and scrolls when a notice above the button takes more.
            child: LayoutBuilder(
              builder: (context, constraints) {
                final room =
                    (constraints.maxHeight - _kMobileSendAmountTopContentHeight)
                        .clamp(0.0, _kMobileSendAmountBreathingRoom)
                        .toDouble();
                return SingleChildScrollView(
                  child: SizedBox(
                    key: const ValueKey('mobile_send_amount_top_content'),
                    height: _kMobileSendAmountTopContentHeight + room,
                    width: double.infinity,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildAmountField(
                          context,
                          showError: showError,
                          spendableText: spendableText,
                          zecUsdUnitPrice: zecUsdUnitPrice,
                          amountStyle: amountStyle,
                          amountUnitStyle: amountUnitStyle,
                          room: room,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        SizedBox(
                          key: const ValueKey(
                            'mobile_send_amount_recipient_block',
                          ),
                          height: _kMobileSendAmountRecipientBlockHeight,
                          width: double.infinity,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                height: _kMobileSendAmountRecipientLabelHeight,
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    context.l10n.sendSendingToLabel,
                                    style: AppTypography.labelLarge.copyWith(
                                      color: colors.text.secondary,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: AppSpacing.xxs),
                              SizedBox(
                                key: const ValueKey(
                                  'mobile_send_amount_recipient_row',
                                ),
                                height: _kMobileSendAmountRecipientRowHeight,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: AppSpacing.s,
                                  ),
                                  child: Row(
                                    children: [
                                      AppProfilePicture(
                                        key: const ValueKey(
                                          'mobile_send_amount_recipient_picture',
                                        ),
                                        profilePictureId:
                                            recipientPictureId ?? '',
                                        size: AppProfilePictureSize.navLarge,
                                      ),
                                      const SizedBox(width: AppSpacing.s),
                                      Expanded(
                                        child: Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: recipientLabel == null
                                              ? [
                                                  _RecipientLineText(
                                                    truncatedLongAddress(
                                                      _addressController.text,
                                                    ),
                                                    color: colors.text.accent,
                                                  ),
                                                ]
                                              : [
                                                  _RecipientLineText(
                                                    recipientLabel,
                                                    color: colors.text.accent,
                                                  ),
                                                  const SizedBox(
                                                    height: AppSpacing.xxs,
                                                  ),
                                                  _RecipientLineText(
                                                    truncatedLongAddress(
                                                      _addressController.text,
                                                    ),
                                                    color:
                                                        colors.text.secondary,
                                                  ),
                                                ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (notice != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              0,
              AppSpacing.sm,
              AppSpacing.xs,
            ),
            child: Text(
              notice,
              key: const ValueKey('mobile_send_amount_notice'),
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            kMobilePageMargin,
            0,
            kMobilePageMargin,
            kMobileFooterGap,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_recipientTarget.canRequireTransparentInputs)
                AppButton(
                  key: const ValueKey('mobile_send_change_recipient'),
                  variant: AppButtonVariant.ghost,
                  onPressed: _editRecipient,
                  child: Text(context.l10n.sendChangeRecipient),
                ),
              if (_needsKeys)
                KeystoneKeyRequestButton(
                  accountUuid: _activeAccountUuid!,
                  onShared: _keysShared,
                )
              else
                AppButton(
                  key: const ValueKey('mobile_send_review_button'),
                  expand: true,
                  constrainContent: true,
                  growWithContent:
                      !_canConsolidateCurrentLimit && limitNotice != null,
                  onPressed: _canConsolidateCurrentLimit
                      ? () => unawaited(
                          _openConsolidateNotesSheet(_txLimitExceeded!),
                        )
                      : _amountReady
                      ? _continueToReview
                      : upgradeFirst != null
                      ? () => _openUpgrade(upgradeFirst)
                      : null,
                  child: Text(
                    _canConsolidateCurrentLimit
                        ? _amountCtaLabel
                        : (limitNotice ?? _amountCtaLabel),
                    textAlign: TextAlign.center,
                    maxLines:
                        (_canConsolidateCurrentLimit || limitNotice == null)
                        ? 1
                        : null,
                    overflow:
                        (_canConsolidateCurrentLimit || limitNotice == null)
                        ? TextOverflow.ellipsis
                        : TextOverflow.visible,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAmountField(
    BuildContext context, {
    required bool showError,
    required String spendableText,
    required double? zecUsdUnitPrice,
    required TextStyle amountStyle,
    required TextStyle amountUnitStyle,
    double room = 0,
  }) {
    return SizedBox(
      key: const ValueKey('mobile_send_amount_field'),
      // [room] is spare height: half above the amount, half below it.
      height: _kMobileSendAmountFieldHeight + room,
      width: double.infinity,
      child: Column(
        children: [
          _buildAmountBalanceRow(
            context,
            showError: showError,
            spendableText: spendableText,
          ),
          SizedBox(height: AppSpacing.md + room / 2),
          _buildAmountInputPanel(
            context,
            zecUsdUnitPrice: zecUsdUnitPrice,
            amountStyle: amountStyle,
            amountUnitStyle: amountUnitStyle,
          ),
        ],
      ),
    );
  }

  /// "+1.3 ZEC in 1–3 min" while funds are confirming, with the amount
  /// masked like the balance above it. The amount keeps the Home balance's
  /// digits, cut rather than rounded, so the line fits beside Max.
  Widget _buildAmountBalanceRow(
    BuildContext context, {
    required bool showError,
    required String spendableText,
  }) {
    final colors = context.colors;
    final textColor = showError ? colors.text.destructive : colors.text.accent;
    final accountUuid = _activeAccountUuid;
    final spendableWait = !_transparentDeposit
        ? ref.watch(waitForFunding(accountUuid, _funding))
        : null;
    final waitLine = spendableWaitLine(context, ref, spendableWait);
    final spendable = Text(
      spendableText,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.labelLarge.copyWith(
        color: textColor,
        fontWeight: FontWeight.w600,
      ),
    );
    return SizedBox(
      key: const ValueKey('mobile_send_amount_balance_row'),
      height: _kMobileSendAmountBalanceRowHeight,
      child: Row(
        children: [
          const _ReviewZecIcon(),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: waitLine == null
                ? spendable
                : Semantics(
                    button: true,
                    child: GestureDetector(
                      key: const ValueKey('mobile_send_spendable_wait_line'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => unawaited(
                        showMobileSpendableWaitSheet(
                          context,
                          accountUuid: accountUuid!,
                          funding: _funding,
                        ),
                      ),
                      child: SizedBox(
                        height: _kMobileSendAmountBalanceRowHeight,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            spendable,
                            const SizedBox(height: AppSpacing.xxs),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    waitLine,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.labelLarge.copyWith(
                                      color: colors.text.secondary,
                                    ),
                                  ),
                                ),
                                AppIcon(
                                  AppIcons.chevronForward,
                                  size: 14,
                                  color: colors.icon.muted,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Semantics(
            button: true,
            label: context.l10n.sendUseMaxSemanticsShort,
            child: GestureDetector(
              key: const ValueKey('mobile_send_max_button'),
              behavior: HitTestBehavior.opaque,
              onTap: _isResolvingMax ? null : _activateMaxMode,
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
                decoration: BoxDecoration(
                  color: colors.button.secondary.bg,
                  borderRadius: BorderRadius.circular(AppRadii.full),
                ),
                alignment: Alignment.center,
                child: Text(
                  context.l10n.sendMaxButton,
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.button.secondary.label,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAmountInputPanel(
    BuildContext context, {
    required double? zecUsdUnitPrice,
    required TextStyle amountStyle,
    required TextStyle amountUnitStyle,
  }) {
    return SizedBox(
      key: const ValueKey('mobile_send_amount_input_panel'),
      height:
          _kMobileSendAmountInputHeight +
          AppSpacing.s +
          _kMobileSendAmountMetaHeight,
      child: Column(
        children: [
          _buildAmountInputRow(
            context,
            amountStyle: amountStyle,
            amountUnitStyle: amountUnitStyle,
          ),
          const SizedBox(height: AppSpacing.s),
          _buildAmountConversionRow(context, zecUsdUnitPrice: zecUsdUnitPrice),
        ],
      ),
    );
  }

  Widget _buildAmountInputRow(
    BuildContext context, {
    required TextStyle amountStyle,
    required TextStyle amountUnitStyle,
  }) {
    final colors = context.colors;
    final activeText = _amountInputIsUsd ? _fiatAmountText : _amountText;
    final textScaler = MediaQuery.textScalerOf(context);
    final showAmountCursor = _amountInputIsUsd || activeText.trim().isNotEmpty;
    final showEmptyZecCursor =
        !_amountInputIsUsd &&
        activeText.trim().isEmpty &&
        _amountFocus.hasFocus;
    final hintStyle = amountStyle.copyWith(color: colors.text.disabled);
    final usdPrefixStyle = amountUnitStyle.copyWith(
      fontSize: _kMobileSendAmountUsdPrefixFontSize,
      height:
          _kMobileSendAmountLineHeightPx / _kMobileSendAmountUsdPrefixFontSize,
    );
    final inputFormatters = [
      const CommaToDotInputFormatter(),
      DecimalAmountInputFormatter(
        maxFractionDigits: _amountInputIsUsd ? 2 : 8,
        maxLength: _amountInputIsUsd ? 12 : 17,
      ),
    ];

    return SizedBox(
      height: _kMobileSendAmountInputHeight,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final affixWidth = _amountInputIsUsd
              ? _textWidth(r'$', usdPrefixStyle, textScaler: textScaler) +
                    AppSpacing.xs
              : _textWidth(
                      'ZEC', // l10n-ignore: currency ticker
                      amountUnitStyle,
                      textScaler: textScaler,
                    ) + // l10n-ignore: currency ticker
                    AppSpacing.xs;
          final inputWidth = _amountInputWidth(
            activeText,
            amountStyle,
            maxWidth: constraints.maxWidth - affixWidth,
            textScaler: textScaler,
          );

          return Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            textBaseline: TextBaseline.alphabetic,
            children: [
              if (_amountInputIsUsd) ...[
                Transform.translate(
                  offset: const Offset(
                    0,
                    _kMobileSendAmountUsdPrefixOpticalOffsetY,
                  ),
                  child: Text(r'$', style: usdPrefixStyle),
                ),
                const SizedBox(width: AppSpacing.xs),
              ],
              SizedBox(
                width: inputWidth,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    TextField(
                      key: const ValueKey('mobile_send_amount_input'),
                      controller: _amountController,
                      focusNode: _amountFocus,
                      autofocus: true,
                      onChanged: _handleAmountChanged,
                      onSubmitted: (_) => _amountFocus.unfocus(),
                      onTapOutside: (_) => _amountFocus.unfocus(),
                      textAlign: _amountInputIsUsd
                          ? TextAlign.left
                          : TextAlign.right,
                      textAlignVertical: TextAlignVertical.center,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      textInputAction: TextInputAction.done,
                      inputFormatters: inputFormatters,
                      maxLines: 1,
                      style: amountStyle,
                      showCursor: showAmountCursor,
                      cursorColor: colors.text.accent,
                      decoration: _amountInputDecoration(hintStyle),
                    ),
                    if (showEmptyZecCursor)
                      Positioned.fill(
                        child: _MobileSendAmountEmptyCursor(
                          style: amountStyle,
                          color: colors.text.accent,
                        ),
                      ),
                  ],
                ),
              ),
              if (!_amountInputIsUsd) ...[
                const SizedBox(width: AppSpacing.xs),
                Text(
                  'ZEC', // l10n-ignore: currency ticker
                  style: amountUnitStyle,
                ), // l10n-ignore: currency ticker
              ],
            ],
          );
        },
      ),
    );
  }

  InputDecoration _amountInputDecoration(TextStyle hintStyle) {
    if (_amountInputIsUsd) {
      return InputDecoration.collapsed(hintText: '0', hintStyle: hintStyle);
    }

    return InputDecoration.collapsed(
      hintText: null,
      hint: Padding(
        padding: const EdgeInsetsDirectional.only(
          end: _kMobileSendAmountZecHintEndInset,
        ),
        child: Text('0', style: hintStyle, textAlign: TextAlign.right),
      ),
    );
  }

  double _amountInputWidth(
    String text,
    TextStyle style, {
    required double maxWidth,
    required TextScaler textScaler,
  }) {
    final sample = text.trim().isEmpty ? '0' : text.trim();
    final measuredWidth = _textWidth(sample, style, textScaler: textScaler);
    final resolvedMaxWidth = maxWidth.isFinite
        ? maxWidth.clamp(_kMobileSendAmountInputMinWidth, double.infinity)
        : _kMobileSendAmountInputFallbackMaxWidth;
    return (measuredWidth + 10)
        .clamp(_kMobileSendAmountInputMinWidth, resolvedMaxWidth)
        .toDouble();
  }

  double _textWidth(
    String text,
    TextStyle style, {
    required TextScaler textScaler,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout();
    return painter.width;
  }

  Widget _buildAmountConversionRow(
    BuildContext context, {
    required double? zecUsdUnitPrice,
  }) {
    final colors = context.colors;
    final amountZatoshi = parseZecAmount(_amountText.trim());
    final canToggle = _amountInputIsUsd || zecUsdUnitPrice != null;
    final metaText = _amountInputIsUsd
        ? '${amountZatoshi == null ? '0' : ZecAmount.fromZatoshi(amountZatoshi).pretty().amountText} ZEC' // l10n-ignore: amount format
        : zecUsdUnitPrice == null
        ? null
        : r'$ ' +
              (amountZatoshi == null || amountZatoshi <= BigInt.zero
                  ? '0.00'
                  : sendUsdDisplayTextForZatoshi(
                      amountZatoshi,
                      zecUsdUnitPrice,
                    ));

    return SizedBox(
      height: _kMobileSendAmountMetaHeight,
      child: Center(
        child: Semantics(
          button: true,
          label: context.l10n.commonEnterAmountIn(
            _amountInputIsUsd ? 'ZEC' : 'USD', // l10n-ignore: currency codes
          ),
          enabled: canToggle,
          child: GestureDetector(
            key: const ValueKey('mobile_send_amount_mode_toggle'),
            behavior: HitTestBehavior.opaque,
            onTap: canToggle ? _toggleAmountInputMode : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.doubleArrowVertical,
                  size: 20,
                  color: colors.text.secondary,
                ),
                const SizedBox(width: AppSpacing.xxs),
                if (metaText == null) ...[
                  Text(
                    r'$',
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xxs),
                  const AmountPriceLoadingBar(
                    key: ValueKey('mobile_send_amount_price_loading'),
                    animated: true,
                  ),
                ] else
                  Text(
                    metaText,
                    key: const ValueKey('mobile_send_amount_conversion_text'),
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.secondary,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _reviewRecipientRow({
    required String address,
    required _ReviewRecipientPresentation recipient,
  }) {
    final colors = context.colors;
    final compactAddress = truncatedAddress(address);
    // A request only retitles the row. The headline stays the recipient the
    // wallet resolved, so an unverified link label never stands in for the
    // identity being paid.
    return ReviewInfoRow(
      leading: recipient.buildReviewLeading(),
      label: _isAnsweringPaymentRequest
          ? context.l10n.sendReviewRequestedBy
          : context.l10n.commonTo,
      value: recipient.headline,
      bottomLeftIconName: _addressType == 'quantum_safe'
          ? AppIcons.postQuantum
          : _isShieldedAddress
          ? AppIcons.shieldKeyhole
          : AppIcons.transparentBalance,
      bottomLeftIconColor: _isShieldedAddress
          ? colors.icon.brandCrimson
          : colors.icon.muted,
      bottomLeftText: _addressType == 'quantum_safe'
          ? '${context.l10n.poolQuantumSafe} - $compactAddress'
          : _isTexAddressType(_addressType)
          ? 'TEX - $compactAddress' // l10n-ignore: protocol name and address
          : compactAddress,
      trailingActionLabel: context.l10n.commonFullAddress,
      trailingActionKey: const ValueKey('mobile_send_full_address'),
      onTrailingAction: () =>
          unawaited(_showFullAddressSheet(address, recipient)),
    );
  }

  Widget _buildReviewStep(BuildContext context) {
    // Uppercase ticker per the mobile review frame ("123.12 ZEC").
    final amountText =
        ZecAmount.tryParse(_amountText)?.activityDetail.toString() ??
        '$_amountText ZEC'; // l10n-ignore: amount format
    final amountZatoshi = parseZecAmount(_amountText.trim());
    final amountFiatText = amountZatoshi == null
        ? null
        : fiatTextForZatoshi(
            amountZatoshi,
            zecUsdUnitPrice: ref.watch(zecLiveUsdUnitPriceProvider),
          );
    final feeText = _feeZatoshi == null
        ? '—'
        : ZecAmount.fromZatoshi(_feeZatoshi!).fee.toString();
    final address = _addressController.text.trim();
    final addressBookContacts =
        ref.watch(addressBookProvider).value?.contacts ??
        const <AddressBookContact>[];
    final ownAccounts =
        ref.watch(ownAccountAddressesProvider).value ??
        const <String, AccountInfo>{};
    final recipient = _reviewRecipientPresentation(
      address: address,
      contacts: addressBookContacts,
      ownAccounts: ownAccounts,
    );
    final hardwareSignerKind = _activeHardwareSignerKind;
    final isKeystone = hardwareSignerKind == HardwareSignerKind.keystone;
    final isLedger = hardwareSignerKind == HardwareSignerKind.ledger;

    final account = _activeAccountUuid;
    final coins =
        isLedger &&
            _funding == SendFunding.vault &&
            account != null &&
            amountZatoshi != null &&
            _hasCurrentReviewFeeQuote
        ? ref
              .watch(
                _ledgerReviewCoinsProvider((
                  account: account,
                  address: _transactionAddress,
                  amount: amountZatoshi,
                )),
              )
              .asData
              ?.value
        : null;
    final holdsOldKeys = ref.watch(
      syncProvider.select(
        (state) => PoolCrossing.ironwoodToNewKeys.holdsFundsIn(
          (state.value ?? SyncState()).scopedToAccount(account),
        ),
      ),
    );
    final sendable = _reviewFeeNotice == context.l10n.sendMigrateOldKeysFirst
        ? _watchSendableWithoutUpgrade()
        : null;
    final feeNotice = sendable == null
        ? _reviewFeeNotice
        : context.l10n.sendMigrateOldKeysFirstOrLess(sendable);
    final keySwitch =
        holdsOldKeys &&
            _funding == SendFunding.shielded &&
            account != null &&
            amountZatoshi != null &&
            _hasCurrentReviewFeeQuote
        ? ref
              .watch(
                _paymentKeySwitchProvider((
                  account: account,
                  address: _transactionAddress,
                  amount: amountZatoshi,
                )),
              )
              .value
        : null;
    return Padding(
      // The bottom gap is the shared footer gap above the safe area.
      padding: const EdgeInsets.only(
        top: AppSpacing.s,
        bottom: kMobileFooterGap,
      ),
      child: Column(
        children: [
          Expanded(
            // The side margins sit inside the scroll view, so the cards'
            // soft lift isn't clipped at their edges.
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: kMobilePageMargin,
              ),
              child: Column(
                children: [
                  if (_isDonation)
                    MobileDonationReviewContent(
                      amountText: amountText,
                      fiatText: amountFiatText,
                      feeText: feeText,
                      totalText: amountZatoshi == null || _feeZatoshi == null
                          ? '—'
                          : ZecAmount.fromZatoshi(
                              amountZatoshi + _feeZatoshi!,
                            ).activityDetail.toString(),
                      onFullAddress: () => unawaited(
                        showMobileAddressVerifySheet(
                          context,
                          title: context.l10n.sendDonationAddressTitle,
                          address: kVizorDonationAddress,
                          leading: const DonationVizorBadge(size: 40),
                        ),
                      ),
                      onFeeInfo: () => unawaited(_showFeeInfo()),
                    )
                  else
                    // Minimum height: CJK rows in the serif values run
                    // slightly taller.
                    ConstrainedBox(
                      key: const ValueKey('mobile_send_review_info'),
                      constraints: const BoxConstraints(
                        minHeight: _kMobileSendReviewInfoHeight,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.md,
                        ),
                        child: ReviewInfoFlow(
                          rows: [
                            ReviewInfoRow(
                              leading: const _ReviewZecIcon(),
                              label: context.l10n.commonAmount,
                              value: amountText,
                              valueKey: const ValueKey(
                                'mobile_send_review_amount',
                              ),
                              bottomLeftText: amountFiatText,
                              bottomLeftTextKey: const ValueKey(
                                'mobile_send_review_amount_fiat',
                              ),
                            ),
                            _reviewRecipientRow(
                              address: address,
                              recipient: recipient,
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (usesHybridEncryption(address))
                    HybridEncryptionIndicator.forRecipient(address),
                  if (_requestedAmountNotice != null) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      context.l10n.sendReviewRequestedAmount(
                        _requestedAmountNotice!,
                      ),
                      key: const ValueKey('mobile_send_review_requested'),
                      textAlign: TextAlign.center,
                      style: AppTypography.bodyMedium.copyWith(
                        color: context.colors.text.secondary,
                      ),
                    ),
                  ],
                  if (!_isDonation) ...[
                    const SizedBox(height: AppSpacing.base),
                    _ReviewWrap(
                      isShielded:
                          _isShieldedAddress &&
                          (_funding == SendFunding.shielded ||
                              _memo.isNotEmpty),
                      fundingSource: reviewFundingSource(
                        context.l10n,
                        widget.flowKind,
                        _fundingPool,
                      ),
                      memo: _effectiveMemo,
                      moved:
                          keySwitch == null ||
                              keySwitch.movedZatoshi == BigInt.zero
                          ? null
                          : poolMigrationAmountText(
                              ref,
                              keySwitch.movedZatoshi,
                            ),
                      signingTime: keySwitch != null && isKeystone
                          ? keystoneSigningTimeText(
                              context.l10n,
                              keySwitch.keystoneTime,
                            )
                          : ledgerSigningTimeText(context.l10n, coins ?? 0),
                      feeText: feeText,
                      onMemoTap:
                          _isConfirmingSend || _pendingCancellation != null
                          ? null
                          : () => unawaited(_editMemo()),
                      onFeeInfoTap: () => unawaited(_showFeeInfo()),
                    ),
                  ],
                  if ((_signerLimitNotice ?? feeNotice) case final notice?) ...[
                    const SizedBox(height: AppSpacing.s),
                    Text(
                      notice,
                      key: const ValueKey('mobile_send_review_fee_notice'),
                      textAlign: TextAlign.center,
                      style: AppTypography.bodyMedium.copyWith(
                        color: context.colors.text.secondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: kMobilePageMargin),
            child: SizedBox(
              key: const ValueKey('mobile_send_review_buttons'),
              height: _isDonation ? AppButtonSizing.largeHeight : 112,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_needsKeys)
                    KeystoneKeyRequestButton(
                      accountUuid: _activeAccountUuid!,
                      onShared: _keysShared,
                    )
                  else
                    AppButton(
                      key: const ValueKey('mobile_send_confirm'),
                      expand: true,
                      // Keeps a long status label on one line inside the page
                      // margins, like the amount step's button.
                      constrainContent: true,
                      onPressed: _canConsolidateCurrentLimit
                          ? () => unawaited(
                              _openConsolidateNotesSheet(_txLimitExceeded!),
                            )
                          : _isConfirmingSend ||
                                (_pendingCancellation == null &&
                                    (!_hasValidAddress ||
                                        _isResolvingMax ||
                                        (_isMaxMode && !_hasCurrentMaxQuote) ||
                                        (!_hasCurrentReviewFeeQuote &&
                                            !_reviewFeeRetryAvailable)))
                          ? null
                          : () => unawaited(
                              _pendingCancellation != null
                                  ? _retryCancelledProposal()
                                  : _reviewFeeRetryAvailable
                                  ? _refreshReviewQuote()
                                  : _confirmAndSend(),
                            ),
                      leading: _canConsolidateCurrentLimit
                          ? null
                          : AppIcon(
                              isKeystone ||
                                      hardwareSignerKind ==
                                          HardwareSignerKind.vault
                                  ? AppIcons.qr
                                  : isLedger
                                  ? AppIcons.ledger
                                  : _isDonation
                                  ? AppIcons.donation
                                  : AppIcons.plane,
                              size: 20,
                            ),
                      child: Text(
                        _canConsolidateCurrentLimit
                            ? context.l10n.sendConsolidateAction
                            : _isConfirmingSend
                            ? context.l10n.commonPreparingDots
                            : _pendingCancellation != null ||
                                  _reviewFeeRetryAvailable
                            ? context.l10n.commonTryAgain
                            : _isUsingCompletedSpendableSnapshot &&
                                  !_hasCurrentReviewFeeQuote
                            ? context.l10n.sendReviewFinishingSyncButton
                            : _isRefreshingReviewFee
                            ? context.l10n.sendReviewCalculatingFee
                            : !_hasCurrentReviewFeeQuote
                            ? context.l10n.sendReviewFeeUnavailable
                            : isLedger
                            ? context.l10n.sendReviewConfirmWithLedger
                            : hardwareSignerKind == HardwareSignerKind.vault
                            ? context.l10n.vaultConfirmWithVizorVault
                            : isKeystone
                            ? context.l10n.commonConfirmWithKeystone
                            : _isDonation
                            ? context.l10n.sendReviewConfirmDonation
                            : context.l10n.sendReviewConfirmAndSendMobile,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (!_isDonation) ...[
                    const SizedBox(height: AppSpacing.s),
                    AppButton(
                      key: const ValueKey('mobile_send_cancel'),
                      expand: true,
                      variant: AppButtonVariant.ghost,
                      onPressed:
                          _isConfirmingSend || _pendingCancellation != null
                          ? null
                          : _cancelSend,
                      child: Text(context.l10n.commonCancel),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatus(BuildContext context) {
    final colors = context.colors;
    final amountText =
        ZecAmount.tryParse(_amountText)?.receipt.toString() ??
        '$_amountText ZEC'; // l10n-ignore: amount format
    final toLabel = _isDonation
        ? 'Vizor Wallet' // l10n-ignore: product name
        : _contactLabel ?? truncatedAddress(_addressController.text.trim());

    return Padding(
      key: ValueKey('mobile_send_status_${_phase.name}'),
      padding: const EdgeInsets.symmetric(
        horizontal: kMobilePageMargin,
        vertical: AppSpacing.sm,
      ),
      child: Column(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AppIcon(
                  AppIcons.warning,
                  size: 48,
                  color: colors.text.destructive,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  _isDonation
                      ? context.l10n.sendStatusDonationFailed
                      : context.l10n.commonSendFailed,
                  textAlign: TextAlign.center,
                  style: AppTypography.displayLarge.copyWith(
                    color: colors.text.accent,
                  ),
                ),
                const SizedBox(height: AppSpacing.s),
                Text(
                  context.l10n.sendStatusFailureSummary(amountText, toLabel),
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    error.text(
                      privacyModeEnabled: ref.watch(privacyModeProvider),
                    ),
                    textAlign: TextAlign.center,
                    style: AppTypography.bodyMedium.copyWith(
                      color: colors.text.destructive,
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: AppButton(
              key: const ValueKey('mobile_send_try_again'),
              onPressed: () => setState(() => _phase = _SendPhase.compose),
              child: Text(context.l10n.commonTryAgain),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Semantics(
            button: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _exitSend(),
              child: SizedBox(
                height: 44,
                child: Center(
                  child: Text(
                    _isDonation
                        ? context.l10n.sendStatusMobileReturnToSettings
                        : context.l10n.commonBackToWallet,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.text.primary,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
        ],
      ),
    );
  }
}

class _MobileSendAmountEmptyCursor extends StatefulWidget {
  const _MobileSendAmountEmptyCursor({
    required this.style,
    required this.color,
  });

  final TextStyle style;
  final Color color;

  @override
  State<_MobileSendAmountEmptyCursor> createState() =>
      _MobileSendAmountEmptyCursorState();
}

class _MobileSendAmountEmptyCursorState
    extends State<_MobileSendAmountEmptyCursor> {
  static const _iosCursorOpacityKeyFrames = <_CursorOpacityKeyFrame>[
    _CursorOpacityKeyFrame(Duration.zero, 1),
    _CursorOpacityKeyFrame(Duration(milliseconds: 500), 1),
    _CursorOpacityKeyFrame(Duration(microseconds: 537500), 0.75),
    _CursorOpacityKeyFrame(Duration(milliseconds: 575), 0.5),
    _CursorOpacityKeyFrame(Duration(microseconds: 612500), 0.25),
    _CursorOpacityKeyFrame(Duration(milliseconds: 650), 0),
    _CursorOpacityKeyFrame(Duration(milliseconds: 850), 0),
    _CursorOpacityKeyFrame(Duration(microseconds: 887500), 0.25),
    _CursorOpacityKeyFrame(Duration(milliseconds: 925), 0.5),
    _CursorOpacityKeyFrame(Duration(microseconds: 962500), 0.75),
    _CursorOpacityKeyFrame(Duration(seconds: 1), 1),
  ];

  final _editableKey = GlobalKey();
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  Timer? _blinkTimer;
  Rect? _cursorRect;
  TargetPlatform? _blinkPlatform;
  bool? _blinkTickersEnabled;
  double _cursorOpacity = 1;
  bool _measurementScheduled = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '0')
      ..selection = const TextSelection.collapsed(offset: 1);
    _focusNode = FocusNode(canRequestFocus: false, skipTraversal: true);
  }

  @override
  void didUpdateWidget(covariant _MobileSendAmountEmptyCursor oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleMeasurement();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final platform = Theme.of(context).platform;
    final tickersEnabled = TickerMode.valuesOf(context).enabled;
    if (_blinkPlatform != platform || _blinkTickersEnabled != tickersEnabled) {
      _blinkPlatform = platform;
      _blinkTickersEnabled = tickersEnabled;
      _restartBlink(platform, tickersEnabled: tickersEnabled);
    }
    _scheduleMeasurement();
  }

  @override
  void dispose() {
    _blinkTimer?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final platform = Theme.of(context).platform;
    final cursorOffset = _usesCupertinoCursor(platform)
        ? Offset(-2.0 / MediaQuery.devicePixelRatioOf(context), 0)
        : Offset.zero;
    _scheduleMeasurement();

    return Stack(
      clipBehavior: Clip.none,
      children: [
        ExcludeSemantics(
          child: IgnorePointer(
            child: Offstage(
              child: EditableText(
                key: _editableKey,
                controller: _controller,
                focusNode: _focusNode,
                readOnly: true,
                showCursor: false,
                enableInteractiveSelection: false,
                style: widget.style,
                textAlign: TextAlign.right,
                textDirection: TextDirection.ltr,
                maxLines: 1,
                cursorColor: widget.color,
                backgroundCursorColor: widget.color,
                cursorWidth: 2,
                cursorOffset: cursorOffset,
              ),
            ),
          ),
        ),
        if (_cursorRect != null)
          Positioned.fromRect(
            rect: _cursorRect!,
            child: IgnorePointer(
              child: Opacity(
                key: const ValueKey('mobile_send_amount_empty_cursor'),
                opacity: _cursorOpacity,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.color,
                    borderRadius: _usesCupertinoCursor(platform)
                        ? BorderRadius.circular(2)
                        : BorderRadius.zero,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _restartBlink(TargetPlatform platform, {required bool tickersEnabled}) {
    _blinkTimer?.cancel();
    _blinkTimer = null;
    _cursorOpacity = tickersEnabled ? 1 : 0;
    if (!tickersEnabled || EditableText.debugDeterministicCursor) return;

    if (platform == TargetPlatform.iOS) {
      _scheduleIosBlinkKeyFrame(1);
      return;
    }

    _blinkTimer = Timer.periodic(_kMobileSendAmountCursorBlinkHalfPeriod, (_) {
      _setCursorOpacity(_cursorOpacity == 0 ? 1 : 0);
    });
  }

  void _scheduleIosBlinkKeyFrame(int index) {
    final next = _iosCursorOpacityKeyFrames[index];
    final previous = _iosCursorOpacityKeyFrames[index - 1];
    _blinkTimer = Timer(next.time - previous.time, () {
      if (!mounted ||
          _blinkPlatform != TargetPlatform.iOS ||
          _blinkTickersEnabled != true ||
          EditableText.debugDeterministicCursor) {
        return;
      }

      _setCursorOpacity(next.opacity);
      final nextIndex = index + 1;
      _scheduleIosBlinkKeyFrame(
        nextIndex < _iosCursorOpacityKeyFrames.length ? nextIndex : 1,
      );
    });
  }

  void _setCursorOpacity(double opacity) {
    if (_cursorOpacity == opacity) return;
    setState(() => _cursorOpacity = opacity);
  }

  void _scheduleMeasurement() {
    if (_measurementScheduled) return;
    _measurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measurementScheduled = false;
      if (!mounted) return;

      final renderObject = context.findRenderObject();
      final editableRenderObject = _editableKey.currentContext
          ?.findRenderObject();
      if (renderObject is! RenderBox || editableRenderObject == null) return;

      final editable = _findRenderEditable(editableRenderObject);
      if (editable == null || !editable.hasSize) return;

      final caretLocal = editable.getLocalRectForCaret(
        const TextPosition(offset: 1),
      );
      final caretTopLeft = renderObject.globalToLocal(
        editable.localToGlobal(caretLocal.topLeft),
      );
      final nextRect = caretTopLeft & caretLocal.size;
      if (!_rectNearlyEquals(_cursorRect, nextRect)) {
        setState(() => _cursorRect = nextRect);
      }
    });
  }

  bool _usesCupertinoCursor(TargetPlatform platform) {
    return platform == TargetPlatform.iOS || platform == TargetPlatform.macOS;
  }

  bool _rectNearlyEquals(Rect? a, Rect b) {
    if (a == null) return false;
    const tolerance = 0.01;
    return (a.left - b.left).abs() < tolerance &&
        (a.top - b.top).abs() < tolerance &&
        (a.width - b.width).abs() < tolerance &&
        (a.height - b.height).abs() < tolerance;
  }
}

class _CursorOpacityKeyFrame {
  const _CursorOpacityKeyFrame(this.time, this.opacity);

  final Duration time;
  final double opacity;
}

RenderEditable? _findRenderEditable(RenderObject root) {
  if (root is RenderEditable) return root;
  RenderEditable? found;
  root.visitChildren((child) {
    found ??= _findRenderEditable(child);
  });
  return found;
}

class _ReviewZecIcon extends StatelessWidget {
  const _ReviewZecIcon();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 40,
      height: 40,
      decoration: const BoxDecoration(
        // Zcash brand yellow — fixed brand color like the crimson shield,
        // not a theme token.
        color: Color(0xFFF4B728),
        shape: BoxShape.circle,
      ),
      child: const Center(
        child: AppIcon(
          AppIcons.zcashCurrency,
          size: 22,
          color: Color(0xFFFFFFFF),
        ),
      ),
    );
  }
}

class _ReviewWalletIcon extends StatelessWidget {
  const _ReviewWalletIcon();

  @override
  Widget build(BuildContext context) {
    // Neutral circular wallet badge for a raw (no-contact) recipient —
    // reuses the shared status badge instead of the Amount row's brand ZEC
    // coin, so the recipient leading matches the status receipts.
    return MobileReviewIconBadge(
      child: AppIcon(
        AppIcons.wallet,
        size: 18,
        color: context.colors.icon.regular,
      ),
    );
  }
}

bool _isTexAddressType(String addressType) =>
    addressType.trim().toLowerCase() == 'tex';

class _ReviewWrap extends StatelessWidget {
  const _ReviewWrap({
    required this.isShielded,
    this.fundingSource,
    this.moved,
    this.signingTime,
    required this.memo,
    required this.feeText,
    required this.onMemoTap,
    required this.onFeeInfoTap,
  });

  final bool isShielded;
  final String? fundingSource, signingTime;

  /// What the payment moves to the account's new keys, or null.
  final String? moved;
  final String memo;
  final String feeText;
  final VoidCallback? onMemoTap;
  final VoidCallback onFeeInfoTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // With both rows below the fee, the card only fits above the buttons if
    // they stand closer.
    final rowGap = moved != null && signingTime != null
        ? AppSpacing.xxs
        : AppSpacing.sm;
    final row = _kMobileSendReviewRowHeight + rowGap;
    return SizedBox(
      key: const ValueKey('mobile_send_review_wrap'),
      height:
          (isShielded ? _kMobileSendReviewWrapHeight : 96) +
          (fundingSource == null ? 0 : 48) +
          (moved == null ? 0 : row) +
          (signingTime == null ? 0 : row),
      child: MobileSurfaceCard(
        cornerRadius: AppRadii.xLarge - AppSpacing.xs,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: AppSpacing.base,
        ),
        child: Column(
          children: [
            if (fundingSource != null) ...[
              _ReviewListRow(
                leftLabel: context.l10n.sendFundingSource,
                rightLabel: fundingSource!,
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            if (isShielded) ...[
              _ReviewListRow(
                key: const ValueKey('mobile_send_memo_row'),
                onTap: onMemoTap,
                leftLabel: memo.isEmpty ? null : context.l10n.commonMessage,
                rightLabel: memo.isEmpty
                    ? context.l10n.sendMemoAddShortEncrypted
                    : memo,
                // A written message shows the expand chevrons, as the record's
                // Message row does.
                rightIcon: memo.isEmpty ? AppIcons.edit : AppIcons.expand,
                centered: memo.isEmpty,
              ),
              const SizedBox(height: AppSpacing.sm),
              Container(
                height: _kMobileSendReviewDividerHeight,
                color: colors.border.regular,
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            _ReviewListRow(
              leftLabel: context.l10n.txFeeInfoTitle,
              rightLabel: feeText,
              rightIcon: AppIcons.help,
              rightKey: const ValueKey('mobile_send_fee'),
              onTap: onFeeInfoTap,
              semanticLabel: context.l10n.sendFeeAboutSemantics,
            ),
            if (moved != null) ...[
              SizedBox(height: rowGap),
              _ReviewListRow(
                leftLabel: context.l10n.sendReviewMovedToNewKeys,
                rightLabel: moved!,
              ),
            ],
            if (signingTime != null) ...[
              SizedBox(height: rowGap),
              _ReviewListRow(
                leftLabel: context.l10n.sendReviewSigningTime,
                rightLabel: signingTime!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ReviewListRow extends StatelessWidget {
  const _ReviewListRow({
    required this.rightLabel,
    this.leftLabel,
    this.rightIcon,
    this.rightKey,
    this.onTap,
    this.semanticLabel,
    this.centered = false,
    super.key,
  });

  final String? leftLabel;
  final String rightLabel;
  final String? rightIcon;
  final Key? rightKey;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final right = Row(
      mainAxisSize: centered ? MainAxisSize.min : MainAxisSize.max,
      mainAxisAlignment: centered
          ? MainAxisAlignment.center
          : MainAxisAlignment.end,
      children: [
        if (rightIcon != null && centered) ...[
          AppIcon(rightIcon!, size: 20, color: colors.icon.muted),
          const SizedBox(width: AppSpacing.xxs),
        ],
        Flexible(
          fit: centered ? FlexFit.loose : FlexFit.tight,
          child: Text(
            rightLabel,
            key: rightKey,
            textAlign: centered ? TextAlign.left : TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodyMediumStrong.copyWith(
              color: centered && leftLabel == null
                  ? colors.text.secondary
                  : colors.text.accent,
            ),
          ),
        ),
        if (rightIcon != null && !centered) ...[
          const SizedBox(width: AppSpacing.xxs),
          AppIcon(rightIcon!, size: 20, color: colors.icon.muted),
        ],
      ],
    );

    final content = SizedBox(
      height: _kMobileSendReviewRowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
        child: centered
            ? Center(child: right)
            : Row(
                children: [
                  if (leftLabel != null)
                    Text(
                      leftLabel!,
                      style: AppTypography.bodyMediumStrong.copyWith(
                        color: colors.text.secondary,
                      ),
                    ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: right),
                ],
              ),
      ),
    );

    if (onTap == null) return content;
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: content,
      ),
    );
  }
}

/// Mobile counterpart of the desktop Sapling params prompt — same copy,
/// presented as a sheet. Pops true to download.
/// Shared with the Keystone signing screen, which needs the same
/// proving-parameters consent before preparing a Sapling-bound PCZT.
class MobileSaplingParamsSheet extends StatelessWidget {
  const MobileSaplingParamsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // Closing declines the download, like Cancel.
    void cancel() => Navigator.of(context).pop(false);
    return MobileModalScaffold(
      title: context.l10n.sendSaplingDownloadTitle,
      titleMaxLines: 2,
      onClose: cancel,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            context.l10n.sendSaplingDownloadBody,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.primary,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.l10n.sendSaplingDownloadNote,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            key: const ValueKey('mobile_send_sapling_download'),
            expand: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.commonDownload),
          ),
          const SizedBox(height: AppSpacing.s),
          AppButton(
            variant: AppButtonVariant.ghost,
            expand: true,
            onPressed: cancel,
            child: Text(context.l10n.commonCancel),
          ),
        ],
      ),
    );
  }
}

class _RecipientLineText extends StatelessWidget {
  const _RecipientLineText(
    this.text, {
    required this.color,
    this.fontWeight = FontWeight.w500,
  });

  final String text;
  final Color color;
  final FontWeight fontWeight;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: _kMobileSendRecipientLineHeight,
      child: Align(
        alignment: Alignment.centerLeft,
        child: MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.noScaling),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.labelLarge.copyWith(
              color: color,
              fontWeight: fontWeight,
            ),
          ),
        ),
      ),
    );
  }
}

/// Inline action pill in the recipient field's trailing slot — Figma
/// `Send to Focus` variants switch it between Paste and Clear.
enum _AddressFieldAction {
  paste(_kMobileSendAddressPasteWidth),
  clear(_kMobileSendAddressClearWidth);

  const _AddressFieldAction(this.width);

  /// Figma width; a longer translation grows the pill up to the slot width.
  final double width;
}

class _AddressFieldActionButton extends StatelessWidget {
  const _AddressFieldActionButton({required this.action, required this.onTap});

  final _AddressFieldAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final label = switch (action) {
      _AddressFieldAction.paste => context.l10n.sendPasteAction,
      _AddressFieldAction.clear => context.l10n.commonClear,
    };
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: IntrinsicWidth(
          key: ValueKey('mobile_send_address_${action.name}'),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: action.width,
              maxWidth: _kMobileSendAddressActionSlotWidth,
              minHeight: _kMobileSendAddressActionHeight,
              maxHeight: _kMobileSendAddressActionHeight,
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.button.secondary.bg,
                borderRadius: BorderRadius.circular(AppRadii.full),
              ),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                  ),
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.button.secondary.label,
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
