import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../main.dart' show log;

import '../../../core/formatting/address_display.dart';
import '../../../core/formatting/address_line.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/app_copy_feedback.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/widgets/mobile/mobile_address_verify_sheet.dart';
import '../../../core/zcash/broadcast_notice_text.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../providers/account_provider.dart';
import '../../activity/screens/activity_transaction_status_screen.dart';
import '../../activity/screens/mobile/mobile_transaction_status_screen.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../../rust/api/vault_send.dart' show VaultPayment;
import '../../send/services/sapling_params.dart';
import '../../send/widgets/sapling_params_prompt.dart';
import '../../send/widgets/vault_sign_dialog.dart';
import '../../address_book/models/address_book_contact.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../keystone/services/keystone_batch_signing.dart';
import '../../send/widgets/verify_address_modal.dart';
import '../models/swap_activity_navigation.dart';
import '../models/swap_activity_status_mapper.dart';
import '../models/swap_address_book_helpers.dart';
import '../models/swap_deposit_broadcast_result.dart';
import '../models/swap_deposit_deadline.dart';
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_models.dart';
import '../providers/pay_deposit_transaction_provider.dart';
import '../providers/swap_payout_discovery_provider.dart';
import '../providers/swap_state_provider.dart';
import '../providers/swap_hardware_signing_service.dart';
import '../providers/swap_signed_deposit_sender.dart';
import '../providers/swap_vault_deposit_service.dart';
import '../screens/mobile/mobile_swap_keystone_sign_screen.dart';
import '../screens/mobile/mobile_swap_ledger_sign_screen.dart';
import 'swap_deposit_tokens_page_content.dart';
import 'swap_support_notice.dart';
import 'swap_keystone_signing_overlay.dart';
import 'swap_ledger_signing_overlay.dart';
import 'mobile/mobile_swap_review_header.dart';
import 'mobile/mobile_swap_status_content.dart';
import 'mobile/mobile_swap_timeout_content.dart';
import 'pay_activity_status_content.dart';
import 'one_time_address_label.dart';
import 'swap_confidential_ui.dart';
import 'swap_status_page_content.dart';
import 'swap_unused_zec_card.dart';
import 'swap_zec_deposit_card.dart';
import 'swap_asset_icon.dart';
import '../../../core/l10n/l10n.dart';

/// Which rendering the detail surface uses. The orchestration (intent
/// selection, status refresh, deposit submission, hardware signing)
/// is identical; only the widgets differ — desktop keeps the 400pt
/// pane content, mobile renders the Figma mobile swap frames.
enum SwapActivityDetailLayout { desktop, mobile }

class SwapActivityDetailSurface extends ConsumerStatefulWidget {
  const SwapActivityDetailSurface({
    required this.intentId,
    this.returnTarget,
    this.autoSignZecDeposit = false,
    this.layout = SwapActivityDetailLayout.desktop,
    this.onDepositDeadline,
    super.key,
  });

  final String intentId;
  final SwapActivityReturnTarget? returnTarget;
  final bool autoSignZecDeposit;
  final SwapActivityDetailLayout layout;

  /// Called when the time of an unsent hardware deposit runs out here, so a
  /// host that titles the page can follow.
  final VoidCallback? onDepositDeadline;

  @override
  ConsumerState<SwapActivityDetailSurface> createState() =>
      _SwapActivityDetailSurfaceState();
}

typedef _PageToast = void Function(String message, {String iconName});

class _PayRecipientOverlayRequest {
  const _PayRecipientOverlayRequest({required this.address, this.contact});

  final String address;
  final AddressBookContact? contact;
}

class _SwapActivityDetailSurfaceState
    extends ConsumerState<SwapActivityDetailSurface> {
  final _toastOverlayContextKey = GlobalKey(
    debugLabel: 'swap_activity_toast_overlay_context',
  );
  late final SwapNotifier _swapNotifier;

  /// The order whose device approval, or the send after it, is under way.
  SwapIntent? _signingIntent;

  /// Whether the desktop approval modal of [_signingIntent] is open.
  bool _signingModalOpen = false;

  /// Rust's answer per saved Vault intent without a deposit hash: whether its
  /// deposit never left. Missing means not asked yet.
  final _vaultDepositUnsent = <String, bool>{};
  final _vaultDepositChecks = <String>{};

  /// While a Vault deposit is pending, Rust is asked again after this long:
  /// nothing else polls a deposit the intent has no hash for.
  static const _vaultDepositRecheck = Duration(seconds: 30);
  Timer? _vaultDepositRecheckTimer;
  _PayRecipientOverlayRequest? _payRecipientOverlayRequest;
  String? _depositCheckingIntentId;
  var _initialIntentApplied = false;
  bool _supportOverlayVisible = false;

  @override
  void initState() {
    super.initState();
    _swapNotifier = ref.read(swapStateProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _applyInitialIntent();
    });
  }

  @override
  void dispose() {
    _vaultDepositRecheckTimer?.cancel();
    // Leaving drops an order nothing was sent to. A disposal cannot write a
    // provider, so it waits for this one to return.
    final notifier = _swapNotifier;
    final intentId = widget.intentId.trim();
    scheduleMicrotask(
      () => notifier.clearPendingHardwareSigningIntent(intentId),
    );
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SwapActivityDetailSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.intentId != widget.intentId ||
        oldWidget.autoSignZecDeposit != widget.autoSignZecDeposit) {
      _initialIntentApplied = false;
      _supportOverlayVisible = false;
      _payRecipientOverlayRequest = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _applyInitialIntent();
      });
    }
  }

  void _showSupport(SwapIntent intent) {
    if (widget.layout == SwapActivityDetailLayout.mobile) {
      unawaited(
        showAppMobileSheet<void>(
          context: context,
          builder: (_) => SwapSupportNotice(intent: intent),
        ),
      );
      return;
    }
    setState(() => _supportOverlayVisible = true);
  }

  /// Checks the opened swap once if nothing polls what it may still learn
  /// (see [swapRechecksOnOpen]), even if the screen closes meanwhile.
  Future<void> _recheckOnOpen(SwapIntent intent) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final refundReceived = await readSwapRefundReceived(container, intent);
    await container
        .read(swapStateProvider.notifier)
        .recheckIntentOnOpen(intent.id, refundReceived: refundReceived);
  }

  void _applyInitialIntent() {
    if (_initialIntentApplied) return;
    final intentId = widget.intentId.trim();
    if (intentId.isEmpty) {
      _initialIntentApplied = true;
      return;
    }
    final swapState = ref.read(swapStateProvider);
    final saved = _intentById(swapState.intents, intentId);
    final pending = _pendingHardwareSigningIntentById(swapState, intentId);
    if (saved == null && pending == null) return;
    setState(() => _initialIntentApplied = true);
    if (saved != null) {
      _swapNotifier.selectIntent(intentId);
      unawaited(_recheckOnOpen(saved));
      return;
    }
    if (widget.autoSignZecDeposit) _signZecDeposit(pending!);
  }

  String? get _activeAccountUuid =>
      ref.read(accountProvider).value?.activeAccountUuid;

  BuildContext _toastContext(BuildContext fallback) =>
      _toastOverlayContextKey.currentContext ?? fallback;

  /// Shows toasts on this page after an await, for as long as it is there.
  _PageToast _pageToast() {
    final toastContext = _toastContext(context);
    return (message, {iconName = AppIcons.checkCircle}) {
      if (!toastContext.mounted) return;
      showAppToast(toastContext, message, iconName: iconName);
    };
  }

  bool _isHardwareIntent(SwapIntent intent) {
    final accountUuid = intent.accountUuid;
    if (accountUuid == null || accountUuid.trim().isEmpty) return false;
    final accountState = ref.read(accountProvider).value;
    final accountHardwareByUuid = {
      for (final account in accountState?.accounts ?? const <AccountInfo>[])
        account.uuid: account.isHardware,
    };
    return accountHardwareByUuid[accountUuid] ?? false;
  }

  HardwareSignerKind? _hardwareSignerKindForIntent(SwapIntent intent) {
    final accountUuid = intent.accountUuid;
    if (accountUuid == null || accountUuid.trim().isEmpty) return null;
    return ref
        .read(accountProvider.notifier)
        .hardwareSignerKindForAccount(accountUuid);
  }

  void _refreshStatus() {
    unawaited(_refreshStatusForSelectedIntent());
  }

  void _markDepositClaimed() {
    unawaited(
      ref.read(swapStateProvider.notifier).markSelectedDepositClaimed(),
    );
  }

  Future<void> _refreshStatusForSelectedIntent() async {
    final selected = ref.read(swapStateProvider).selectedIntentOrNull;
    if (selected == null || !canRefreshSwapIntentStatus(selected.status)) {
      return;
    }
    if (mounted) {
      setState(() {
        _depositCheckingIntentId = selected.id;
        // Ask Rust again: a pending Vault deposit may have settled.
        _vaultDepositUnsent.remove(selected.id);
      });
    }
    await ref.read(swapStateProvider.notifier).refreshSelectedIntentStatus();
    if (!mounted) return;

    setState(() {
      _depositCheckingIntentId = null;
    });
  }

  void _submitDepositTransaction() {
    unawaited(
      ref.read(swapStateProvider.notifier).submitSelectedDepositTransaction(),
    );
  }

  void _reviewFreshQuote(SwapIntent intent) {
    final retryingPay = intent.payMode;
    _swapNotifier.prepareRetryFromIntent(intent);
    if (retryingPay) {
      context.go(
        '/pay',
        extra: const PayComposerNavigationArgs(preservePreparedComposer: true),
      );
      return;
    }
    context.go('/swap');
  }

  SignerCapabilityException? _depositSignerRefusal(SwapIntent intent) =>
      ref.read(
        signerRefusalProvider((
          intent.accountUuid,
          SignerCapability.swapDeposit,
        )),
      );

  /// Opens the device approval of [intent], an order still in memory. A saved
  /// order is never signed here, whatever its record says about its deposit:
  /// that deposit may already be on the network.
  void _signZecDeposit(SwapIntent intent) {
    if (_signingIntent != null) return;
    final pending = _pendingHardwareSigningIntentById(
      ref.read(swapStateProvider),
      intent.id,
    );
    if (pending == null || swapDepositDeadlinePassed(pending)) return;
    final refusal = _depositSignerRefusal(pending);
    if (refusal != null) {
      showAppToast(_toastContext(context), refusal.text(context.l10n));
      return;
    }
    final mobile = widget.layout == SwapActivityDetailLayout.mobile;
    final kind = _hardwareSignerKindForIntent(pending);
    setState(() {
      _signingIntent = pending;
      _signingModalOpen = !mobile && kind != HardwareSignerKind.vault;
    });
    if (kind == HardwareSignerKind.vault) {
      unawaited(_signVaultDeposit(pending));
    } else if (mobile && kind == HardwareSignerKind.ledger) {
      unawaited(_openMobileLedgerSigning(pending));
    } else if (mobile) {
      unawaited(_openMobileKeystoneSigning(pending));
    }
  }

  /// Back to the deposit page, with the order still open.
  void _closeSigning() {
    if (!mounted) return;
    setState(() {
      _signingIntent = null;
      _signingModalOpen = false;
    });
  }

  void _showPayRecipientAddress(String address, AddressBookContact? contact) {
    setState(() {
      _payRecipientOverlayRequest = _PayRecipientOverlayRequest(
        address: address,
        contact: contact,
      );
    });
  }

  void _closePayRecipientAddress() {
    if (_payRecipientOverlayRequest == null) return;
    setState(() => _payRecipientOverlayRequest = null);
  }

  /// Whether the deposit of [intent], a saved order with no deposit hash, is
  /// known not to have left. Only Rust can say so for a Vault deposit, and may
  /// answer with the hash the order lost.
  bool _savedDepositUnsent(SwapIntent intent) {
    if (_hardwareSignerKindForIntent(intent) != HardwareSignerKind.vault) {
      return true;
    }
    final known = _vaultDepositUnsent[intent.id];
    if (known == null &&
        swapActivityShowsHardwareZecDepositPage(
          intent,
          intentIsHardware: true,
        ) &&
        _vaultDepositChecks.add(intent.id)) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_checkVaultDeposit(intent)),
      );
    }
    return known ?? false;
  }

  Future<void> _checkVaultDeposit(SwapIntent intent) async {
    var unsent = false;
    try {
      unsent = await _swapNotifier.vaultDepositMaySign(
        intentId: intent.id,
        accountUuid: intent.accountUuid ?? _activeAccountUuid ?? '',
      );
    } catch (error) {
      log(
        'SwapVaultDeposit: attempt check failed '
        'intent=${shortSwapLogValue(intent.id)}: $error',
      );
    } finally {
      _vaultDepositChecks.remove(intent.id);
    }
    if (!mounted) return;
    setState(() => _vaultDepositUnsent[intent.id] = unsent);
    if (!unsent) {
      _vaultDepositRecheckTimer?.cancel();
      _vaultDepositRecheckTimer = Timer(_vaultDepositRecheck, () {
        if (mounted) setState(() => _vaultDepositUnsent.remove(intent.id));
      });
    }
  }

  /// Signs a Vault deposit on both layouts: Vault's own page carries the QR
  /// round, and this page sends what it signed, even if it goes away.
  Future<void> _signVaultDeposit(SwapIntent intent) async {
    final toast = _pageToast();
    final l10n = context.l10n;
    final accountUuid = intent.accountUuid ?? _activeAccountUuid ?? '';
    final service = ref.read(swapVaultDepositServiceProvider);
    final sender = ref.read(swapSignedDepositSenderProvider);
    SwapVaultDeposit? deposit;
    VaultPayment? payment;
    SaplingParamsStatus? saplingParams;
    String? failure;
    try {
      // Only Rust's answer allows another signature: an earlier attempt may
      // be on the network.
      final maySign = await _swapNotifier.vaultDepositMaySign(
        intentId: intent.id,
        accountUuid: accountUuid,
      );
      if (maySign) {
        deposit = await service.propose(
          accountUuid: accountUuid,
          intent: intent,
        );
        if (deposit.needsSaplingParams && mounted) {
          saplingParams = await confirmSaplingParams(
            context,
            log: (message) => log('SwapVaultDeposit: $message'),
          );
        }
        if (mounted && (!deposit.needsSaplingParams || saplingParams != null)) {
          payment = await ref.read(vaultSignerProvider)(
            ref,
            accountUuid: deposit.accountUuid,
            open: service.opener(deposit, intentId: intent.id),
          );
        }
      } else {
        failure = l10n.swapNoticeBroadcastUnknown;
      }
    } catch (error) {
      log(
        'SwapVaultDeposit: signing failed '
        'intent=${shortSwapLogValue(intent.id)}: $error',
      );
      failure = l10n.swapKeystoneIncomplete;
    }
    final proposed = deposit;
    final signed = payment;
    if (proposed == null || signed == null) {
      if (proposed != null) {
        var released = false;
        try {
          released = await service.release(proposed);
        } catch (error) {
          log('SwapVaultDeposit: proposal release failed: $error');
        }
        if (!released) failure = l10n.commonCancelFailedRetry;
      }
      _closeSigning();
      if (failure != null) toast(failure, iconName: AppIcons.warning);
      return;
    }
    await _sendSignedDeposit(
      intent,
      toast,
      l10n,
      sender.send(
        intent: intent,
        txid: () => service.depositTxid(signed),
        broadcast: () => service.broadcast(
          deposit: proposed,
          payment: signed,
          intentId: intent.id,
          saplingParams: saplingParams,
        ),
        record: (result) => _swapNotifier.recordVaultDepositResultForIntent(
          intentId: intent.id,
          accountUuid: accountUuid,
          result: result,
        ),
        release: () => service.release(proposed, payment: signed),
      ),
    );
  }

  /// Sends the deposit of [intent] once Keystone signed it, even if this page
  /// went away meanwhile: what that needs is read now.
  Future<void> Function(SwapSignedKeystoneDeposit signed) _keystoneDepositSend(
    SwapIntent intent,
  ) {
    final toast = _pageToast();
    final l10n = context.l10n;
    final service = ref.read(swapHardwareSigningServiceProvider);
    final sender = ref.read(swapSignedDepositSenderProvider);
    return (signed) => _sendSignedDeposit(
      intent,
      toast,
      l10n,
      sender.send(
        intent: intent,
        txid: () async => service.depositTxid(signed.pcztWithProofs),
        broadcast: () async {
          final params = signed.draft.needsSaplingParams
              ? signed.saplingParams
              : null;
          final sent = await service.broadcastSignedPczt(
            draft: signed.draft,
            pcztWithProofsBytes: signed.pcztWithProofs,
            pcztWithSignaturesBytes: signed.signatures,
            spendParamsPath: params?.spendPath,
            outputParamsPath: params?.outputPath,
          );
          return SwapHardwareBroadcastResult(
            txHash: sent.txid,
            status: sent.status,
            message: sent.message,
            notices: sent.notices,
          );
        },
        record: (result) => _swapNotifier.recordHardwareDepositBroadcast(
          intent: intent,
          broadcast: result,
        ),
        release: () async {
          await service.discardPcztDraft(draft: signed.draft);
          return true;
        },
      ),
    );
  }

  Future<void> _sendSignedDeposit(
    SwapIntent intent,
    _PageToast toast,
    AppLocalizations l10n,
    Future<SwapSignedDepositOutcome> send,
  ) async {
    final outcome = await send;
    _closeSigning();
    switch (outcome) {
      case SwapSignedDepositSent(:final result):
        _showDepositSent(intent, toast, l10n, result);
      case SwapSignedDepositNotSent():
        if (!mounted) return;
        final message = _notSentMessage(l10n, intent, outcome);
        if (message != null) toast(message, iconName: AppIcons.warning);
    }
  }

  /// Why a signed deposit was not sent, or null when the page itself says so.
  String? _notSentMessage(
    AppLocalizations l10n,
    SwapIntent intent,
    SwapSignedDepositNotSent outcome,
  ) {
    if (!outcome.released) return l10n.commonCancelFailedRetry;
    final error = outcome.error;
    if (error is SwapDepositDeadlinePassed) return null;
    final refusal = outcome.refusal;
    final upgradeHold = networkUpgradeHoldMessage(
      l10n,
      error ?? refusal?.message ?? '',
    );
    if (upgradeHold != null) return upgradeHold;
    if (refusal != null) {
      final text = broadcastResultText(
        l10n,
        notices: refusal.notices,
        message: refusal.message,
      );
      if (text != null) return text;
    }
    if (error != null &&
        _hardwareSignerKindForIntent(intent) == HardwareSignerKind.keystone) {
      final text = keystoneBatchSigningFriendlyError(
        l10n,
        error,
        subject: KeystoneBatchSubject.deposit,
      );
      if (text != null) return text;
    }
    return l10n.swapKeystoneBroadcastFailed;
  }

  /// This page turns into the swap's progress. A payment on mobile goes on to
  /// its own submitted page, as a software account's does.
  void _showDepositSent(
    SwapIntent intent,
    _PageToast toast,
    AppLocalizations l10n,
    SwapDepositBroadcastResult result,
  ) {
    if (mounted &&
        intent.payMode &&
        widget.layout == SwapActivityDetailLayout.mobile &&
        widget.returnTarget == SwapActivityReturnTarget.pay) {
      context.pushReplacement(
        '/pay/submitted/${Uri.encodeComponent(intent.id)}',
      );
      return;
    }
    toast(
      result.isCertain
          ? l10n.swapPanelDepositSent
          : l10n.swapPanelDepositChecking,
    );
  }

  Future<void> _openMobileKeystoneSigning(SwapIntent intent) async {
    final send = _keystoneDepositSend(intent);
    final signed = await context.push<SwapSignedKeystoneDeposit>(
      '/swap/keystone-sign',
      extra: MobileSwapKeystoneSignArgs(intent: intent),
    );
    if (signed == null) {
      _closeSigning();
      return;
    }
    await send(signed);
  }

  Future<void> _openMobileLedgerSigning(SwapIntent intent) async {
    final result = await context.push<MobileSwapLedgerSignSuccess>(
      '/swap/ledger-sign',
      extra: MobileSwapLedgerSignArgs(intent: intent),
    );
    if (!mounted) return;
    _closeSigning();
    if (result != null) {
      _showDepositSent(intent, _pageToast(), context.l10n, result.broadcast);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(
      accountProvider.select((value) => value.value?.activeAccountUuid),
      (previous, next) {
        if (previous == next || !mounted) return;
        setState(() {
          _signingIntent = null;
          _signingModalOpen = false;
          _payRecipientOverlayRequest = null;
        });
        context.go('/activity');
      },
    );

    final state = ref.watch(swapStateProvider);
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final initialIntentId = widget.intentId.trim();
    if (!_initialIntentApplied && initialIntentId.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _applyInitialIntent();
      });
    }
    final saved = _intentById(state.intents, initialIntentId);
    final pending = _pendingHardwareSigningIntentById(state, initialIntentId);
    final sending = state.sendingHardwareDepositId == initialIntentId;
    // An order is saved right before its deposit is sent. Its page stays on
    // the deposit until the result is known.
    final intent = sending ? pending ?? saved : saved ?? pending;

    final Widget pageContent = intent == null
        ? const _SwapActivityMissingPanel()
        : SwapActivityDetailPagePanel(
            state: state,
            intent: intent,
            layout: widget.layout,
            depositChecking: _depositCheckingIntentId == intent.id,
            depositCheckWarning: null,
            onRefreshStatus: _refreshStatus,
            onMarkDeposited: _markDepositClaimed,
            onDepositTxHashChanged: _swapNotifier.updateDepositTxHash,
            onSubmitDepositTransaction: _submitDepositTransaction,
            onReviewFreshQuote: () => _reviewFreshQuote(intent),
            onSignZecDeposit: identical(intent, pending) && !sending
                ? _signZecDeposit
                : null,
            onDepositDeadline: () {
              setState(() {});
              widget.onDepositDeadline?.call();
            },
            depositSending: sending,
            intentIsHardware: _isHardwareIntent(intent),
            hardwareDepositUnsent:
                identical(intent, pending) || _savedDepositUnsent(intent),
            onShowPayRecipientAddress: _showPayRecipientAddress,
            onShowSupport: () => _showSupport(intent),
            privacyModeEnabled: privacyModeEnabled,
          );
    final signingIntent = _signingIntent;

    // Back waits for a signature under way, and for the result of its send.
    return PopScope<Object?>(
      canPop: signingIntent == null && !sending,
      child: Stack(
        key: const ValueKey('swap_activity_detail_surface'),
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: _SwapActivityDetailPaneContent(
              returnTarget: sending ? null : widget.returnTarget,
              layout: widget.layout,
              child: pageContent,
            ),
          ),
          if (_signingModalOpen && signingIntent != null)
            Positioned.fill(
              child:
                  _hardwareSignerKindForIntent(signingIntent) ==
                      HardwareSignerKind.ledger
                  ? SwapLedgerSigningOverlay(
                      intent: signingIntent,
                      onCancel: _closeSigning,
                      onDepositBroadcast: (result) async {
                        if (!mounted) return;
                        _closeSigning();
                        _showDepositSent(
                          signingIntent,
                          _pageToast(),
                          context.l10n,
                          result,
                        );
                      },
                    )
                  : SwapKeystoneSigningOverlay(
                      intent: signingIntent,
                      onCancel: _closeSigning,
                      onSigned: (signed) {
                        setState(() => _signingModalOpen = false);
                        unawaited(_keystoneDepositSend(signingIntent)(signed));
                      },
                    ),
            ),
          if (_payRecipientOverlayRequest case final request?)
            AppPaneModalOverlay(
              onDismiss: _closePayRecipientAddress,
              child: VerifyAddressModal(
                address: request.address,
                variant: request.contact == null
                    ? VerifyAddressModalVariant.unknown
                    : VerifyAddressModalVariant.knownContact,
                unknownAddressKind: VerifyAddressModalAddressKind.external,
                contactName: request.contact?.label,
                contactProfilePictureId: request.contact?.profilePictureId,
                onClose: _closePayRecipientAddress,
              ),
            ),
          if (_supportOverlayVisible &&
              intent != null &&
              swapNeedsSupportNotice(intent))
            AppPaneModalOverlay(
              onDismiss: () => setState(() => _supportOverlayVisible = false),
              child: SwapSupportNotice(intent: intent),
            ),
          if (widget.layout != SwapActivityDetailLayout.mobile)
            Positioned.fill(
              // Keyed, so closing a modal above keeps the toast it leaves.
              key: const ValueKey('swap_toast_overlay'),
              child: IgnorePointer(
                child: AppToastHost(
                  key: const ValueKey('swap_toast_overlay_host'),
                  child: SizedBox.expand(key: _toastOverlayContextKey),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SwapActivityDetailPaneContent extends StatelessWidget {
  const _SwapActivityDetailPaneContent({
    required this.child,
    required this.returnTarget,
    this.layout = SwapActivityDetailLayout.desktop,
  });

  final Widget child;
  final SwapActivityReturnTarget? returnTarget;
  final SwapActivityDetailLayout layout;

  @override
  Widget build(BuildContext context) {
    // The mobile host draws its own top nav and side padding.
    if (layout == SwapActivityDetailLayout.mobile) {
      return child;
    }
    final returnTarget = this.returnTarget;
    return AppPaneScrollScaffold(
      toolbar: AppPaneToolbar(
        // The surface is also embedded without a navigation origin (no back
        // affordance); the toolbar band stays for the shared scroll layout.
        leading: returnTarget == null
            ? const SizedBox.shrink()
            : AppBackLink(
                label: returnTarget.label(context.l10n),
                minWidth: 60,
                onTap: () => context.go(returnTarget.path),
              ),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: child,
    );
  }
}

SwapIntent? _intentById(List<SwapIntent> intents, String? intentId) {
  if (intentId == null) return null;
  for (final intent in intents) {
    if (intent.id == intentId) return intent;
  }
  return null;
}

SwapIntent? _pendingHardwareSigningIntentById(
  SwapState state,
  String? intentId,
) {
  if (intentId == null) return null;
  final pending = state.pendingHardwareSigningIntent;
  if (pending == null || pending.id != intentId) return null;
  return pending;
}

class SwapActivityDetailPagePanel extends StatelessWidget {
  const SwapActivityDetailPagePanel({
    required this.state,
    required this.intent,
    this.layout = SwapActivityDetailLayout.desktop,
    required this.depositChecking,
    required this.depositCheckWarning,
    required this.onRefreshStatus,
    required this.onMarkDeposited,
    required this.onDepositTxHashChanged,
    required this.onSubmitDepositTransaction,
    required this.onReviewFreshQuote,
    required this.onSignZecDeposit,
    this.onDepositDeadline,
    this.depositSending = false,
    required this.intentIsHardware,
    required this.hardwareDepositUnsent,
    this.onShowPayRecipientAddress,
    this.onShowSupport,
    this.privacyModeEnabled = false,
    super.key,
  });

  final VoidCallback? onShowSupport;
  final SwapState state;
  final SwapIntent intent;
  final SwapActivityDetailLayout layout;
  final bool depositChecking;
  final String? depositCheckWarning;
  final VoidCallback onRefreshStatus;
  final VoidCallback onMarkDeposited;
  final ValueChanged<String> onDepositTxHashChanged;
  final VoidCallback onSubmitDepositTransaction;
  final VoidCallback onReviewFreshQuote;

  /// Signs an order still in memory. Null for a saved one, whose deposit may
  /// already be on the network.
  final ValueChanged<SwapIntent>? onSignZecDeposit;

  /// Called when the hardware deposit page's time runs out.
  final VoidCallback? onDepositDeadline;

  /// The hardware deposit is signed and being sent.
  final bool depositSending;
  final bool intentIsHardware;

  /// Whether a hardware order without a deposit hash is known unsent, so its
  /// deposit page shows rather than its progress.
  final bool hardwareDepositUnsent;
  final void Function(String address, AddressBookContact? contact)?
  onShowPayRecipientAddress;

  /// Stored records mask their amounts in privacy mode, including right
  /// after a submit. The deposit pages show the amount the user must send
  /// (docs/privacy-mode.md).
  final bool privacyModeEnabled;

  @override
  Widget build(BuildContext context) {
    final flowContent = _SwapActivityFlowContent(
      state: state,
      intent: intent,
      layout: layout,
      depositChecking: depositChecking,
      depositCheckWarning: depositCheckWarning,
      onRefreshStatus: onRefreshStatus,
      onMarkDeposited: onMarkDeposited,
      onDepositTxHashChanged: onDepositTxHashChanged,
      onSubmitDepositTransaction: onSubmitDepositTransaction,
      onReviewFreshQuote: onReviewFreshQuote,
      onSignZecDeposit: onSignZecDeposit,
      onDepositDeadline: onDepositDeadline,
      depositSending: depositSending,
      intentIsHardware: intentIsHardware,
      hardwareDepositUnsent: hardwareDepositUnsent,
      onShowPayRecipientAddress: onShowPayRecipientAddress,
      onShowSupport: onShowSupport,
      privacyModeEnabled: privacyModeEnabled,
    );
    final isDepositPage = swapActivityShowsDepositPage(
      intent,
      intentIsHardware: intentIsHardware && hardwareDepositUnsent,
    );

    if (layout == SwapActivityDetailLayout.mobile) {
      final zecDepositCard = _showsZecDepositCard(
        intent,
        intentIsHardware: intentIsHardware,
        hardwareDepositUnsent: hardwareDepositUnsent,
        depositSending: depositSending,
      );
      final onSignZecDeposit = this.onSignZecDeposit;
      return Column(
        key: const ValueKey('swap_activity_detail_page'),
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return _ActivityDetailScrollArea(
                  // The side margins sit inside the scroll view, so the cards'
                  // soft lift isn't clipped at their edges.
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: kMobilePageMargin,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: constraints.maxHeight,
                      ),
                      child: Align(
                        alignment: isDepositPage && !zecDepositCard
                            ? Alignment.center
                            : Alignment.topCenter,
                        child: zecDepositCard
                            ? Padding(
                                padding: const EdgeInsets.only(
                                  top: AppSpacing.s,
                                  bottom: AppSpacing.md,
                                ),
                                child: flowContent,
                              )
                            : flowContent,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (zecDepositCard && (depositSending || onSignZecDeposit != null))
            MobileSwapZecDepositAction(
              onDepositZec: depositSending
                  ? null
                  : () => onSignZecDeposit!(intent),
            ),
        ],
      );
    }

    return KeyedSubtree(
      key: const ValueKey('swap_activity_detail_page'),
      child: Align(
        alignment: isDepositPage ? Alignment.center : Alignment.topCenter,
        child: flowContent,
      ),
    );
  }
}

/// Whether the page of [intent] is the card of a hardware account's ZEC
/// deposit: not known to have left, and still in time. Nothing polls an order
/// that is only in memory, so its deadline is checked here.
bool _showsZecDepositCard(
  SwapIntent intent, {
  required bool intentIsHardware,
  required bool hardwareDepositUnsent,
  required bool depositSending,
}) =>
    hardwareDepositUnsent &&
    swapActivityShowsHardwareZecDepositPage(
      intent,
      intentIsHardware: intentIsHardware,
    ) &&
    (depositSending || !swapDepositDeadlinePassed(intent));

class _SwapActivityFlowContent extends StatelessWidget {
  const _SwapActivityFlowContent({
    required this.state,
    required this.intent,
    this.layout = SwapActivityDetailLayout.desktop,
    required this.depositChecking,
    required this.depositCheckWarning,
    required this.onRefreshStatus,
    required this.onMarkDeposited,
    required this.onDepositTxHashChanged,
    required this.onSubmitDepositTransaction,
    required this.onReviewFreshQuote,
    required this.onSignZecDeposit,
    required this.onDepositDeadline,
    required this.depositSending,
    required this.intentIsHardware,
    required this.hardwareDepositUnsent,
    this.onShowPayRecipientAddress,
    this.onShowSupport,
    required this.privacyModeEnabled,
  });

  final VoidCallback? onShowSupport;
  final SwapState state;
  final SwapIntent intent;
  final SwapActivityDetailLayout layout;
  final bool depositChecking;
  final String? depositCheckWarning;
  final VoidCallback onRefreshStatus;
  final VoidCallback onMarkDeposited;
  final ValueChanged<String> onDepositTxHashChanged;
  final VoidCallback onSubmitDepositTransaction;
  final VoidCallback onReviewFreshQuote;

  /// Signs an order still in memory. Null for a saved one, whose deposit may
  /// already be on the network.
  final ValueChanged<SwapIntent>? onSignZecDeposit;

  /// Called when the hardware deposit page's time runs out.
  final VoidCallback? onDepositDeadline;

  /// The hardware deposit is signed and being sent.
  final bool depositSending;
  final bool intentIsHardware;

  /// Whether a hardware order without a deposit hash is known unsent, so its
  /// deposit page shows rather than its progress.
  final bool hardwareDepositUnsent;
  final void Function(String address, AddressBookContact? contact)?
  onShowPayRecipientAddress;
  final bool privacyModeEnabled;

  @override
  Widget build(BuildContext context) {
    // Nothing that could fund the swap shows before the wallet locks its
    // reservation (see [SwapIntent.startPending]).
    if (intent.startPending) {
      final failed = intent.status.isTerminal;
      final mobile = layout == SwapActivityDetailLayout.mobile;
      return SizedBox(
        key: const ValueKey('swap_activity_start_pending'),
        width: mobile ? null : 400,
        child: _ActivityStatusErrorPanel(
          message: failed
              ? context.l10n.swapNoticeStartNotFinished
              : context.l10n.swapStartPending,
          iconName: failed ? AppIcons.warningCircle : AppIcons.loader,
          iconColor: failed ? context.colors.icon.destructive : null,
        ),
      );
    }
    final depositInstruction = SwapActivityDepositInstruction.fromIntent(
      context.l10n,
      intent,
    );
    final statusError = intent.statusError ?? state.statusError;
    // The expired/failed layouts already tell the failure story; a stale
    // refresh error persisted by an earlier poll (e.g. "service temporarily
    // unavailable") only muddies it, so the warning panel stays hidden there.
    final showStatusError =
        statusError != null &&
        intent.status != SwapIntentStatus.expired &&
        intent.status != SwapIntentStatus.failed;
    final showExternalDepositPage = swapActivityShowsExternalDepositPage(
      intent,
    );
    final showZecDepositCard = _showsZecDepositCard(
      intent,
      intentIsHardware: intentIsHardware,
      hardwareDepositUnsent: hardwareDepositUnsent,
      depositSending: depositSending,
    );
    final hardwareDepositExpired =
        !showZecDepositCard &&
        hardwareDepositUnsent &&
        swapActivityShowsHardwareZecDepositPage(
          intent,
          intentIsHardware: intentIsHardware,
        );
    final zecDepositCard = _ZecDepositCardForIntent(
      state: state,
      intent: intent,
      sending: depositSending,
      mobile: layout == SwapActivityDetailLayout.mobile,
      onDepositDeadline: onDepositDeadline,
      onShowRecipientAddress: onShowPayRecipientAddress,
      // The amount to check on the device shows in privacy mode too. A saved
      // order can't be signed, so it is a record (docs/privacy-mode.md).
      privacyModeEnabled:
          privacyModeEnabled && onSignZecDeposit == null && !depositSending,
    );
    final primaryContent = switch (intent.status) {
      _
          when intent.status == SwapIntentStatus.expired ||
              hardwareDepositExpired =>
        layout == SwapActivityDetailLayout.mobile
            ? MobileSwapTimeoutContent(
                onRestart: onReviewFreshQuote,
                onLateDeposit: swapNeedsSupportNotice(intent)
                    ? onShowSupport
                    : null,
                depositClaimed: intent.depositClaimedAt != null,
              )
            : SwapDepositTimeoutPageContent(
                onRestart: onReviewFreshQuote,
                onLateDeposit: swapNeedsSupportNotice(intent)
                    ? onShowSupport
                    : null,
                depositClaimed: intent.depositClaimedAt != null,
              ),
      _ when showExternalDepositPage && depositInstruction != null =>
        SwapDepositTokensPageContent(
          asset: swapActivitySellAsset(intent) ?? SwapAsset.zec,
          amountText: intent.sellAmount,
          depositAddress: depositInstruction.address,
          expiresInLabel:
              swapDepositDeadlineLabel(context.l10n, intent) ?? '2hrs',
          expiresAt: intent.depositDeadline,
          memo: depositInstruction.memo,
          checking: depositChecking || state.statusRefreshing,
          checkWarning: depositCheckWarning,
          onDeposited: onMarkDeposited,
          mobile: layout == SwapActivityDetailLayout.mobile,
        ),
      // The mobile page docks its button under the scrolling card.
      _ when showZecDepositCard && layout == SwapActivityDetailLayout.mobile =>
        zecDepositCard,
      _ when showZecDepositCard => SwapHardwareZecDepositPageContent(
        card: zecDepositCard,
        sending: depositSending,
        onDepositZec: onSignZecDeposit == null
            ? null
            : () => onSignZecDeposit!(intent),
      ),
      _ => _SwapStatusForIntent(
        intent: intent,
        layout: layout,
        onShowPayRecipientAddress: onShowPayRecipientAddress,
        privacyModeEnabled: privacyModeEnabled,
      ),
    };

    final mobile = layout == SwapActivityDetailLayout.mobile;
    // All mobile branches now render native full-width content (deposit,
    // status, timeout), so no desktop-content down-scaling is needed.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: mobile
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.center,
      children: [
        primaryContent,
        if (showStatusError) ...[
          const SizedBox(height: AppSpacing.md),
          if (mobile)
            _ActivityStatusErrorPanel(message: statusError.text(context.l10n))
          else
            SizedBox(
              width: 400,
              child: _ActivityStatusErrorPanel(
                message: statusError.text(context.l10n),
              ),
            ),
        ],
        if (intent.status == SwapIntentStatus.failed &&
            swapNeedsSupportNotice(intent) &&
            onShowSupport != null)
          Padding(
            padding: EdgeInsets.only(
              top: mobile ? AppSpacing.s : AppSpacing.sm,
            ),
            child: SizedBox(
              width: mobile ? null : 400,
              child: SwapSupportPrompt(onTap: onShowSupport!, failedSwap: true),
            ),
          ),
        _SwapUpdateRequiredNotice(intent: intent, mobile: mobile),
      ],
    );
  }
}

/// Tells the user why a private swap's payout or refund stopped being looked
/// up while receiver recovery needs a newer app (see
/// [swapRecoveryUpdateRequiredProvider] and [swapUpdateRequiredText]).
/// Renders nothing otherwise.
class _SwapUpdateRequiredNotice extends ConsumerWidget {
  const _SwapUpdateRequiredNotice({required this.intent, required this.mobile});

  final SwapIntent intent;
  final bool mobile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final required =
        intent.privateAddress &&
        (ref.watch(swapRecoveryUpdateRequiredProvider).value ?? false);
    final message = required
        ? swapUpdateRequiredText(
            context.l10n,
            intent,
            findingPayout: watchIntentFindingPayout(ref, intent),
          )
        : null;
    if (message == null) return const SizedBox.shrink();
    final panel = _ActivityStatusErrorPanel(
      message: message,
      iconName: AppIcons.warningCircle,
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: mobile ? panel : SizedBox(width: 400, child: panel),
    );
  }
}

class _ZecDepositCardForIntent extends ConsumerWidget {
  const _ZecDepositCardForIntent({
    required this.state,
    required this.intent,
    required this.sending,
    required this.mobile,
    required this.onDepositDeadline,
    required this.onShowRecipientAddress,
    required this.privacyModeEnabled,
  });

  final SwapState state;
  final SwapIntent intent;
  final bool sending;
  final bool mobile;
  final VoidCallback? onDepositDeadline;
  final void Function(String address, AddressBookContact? contact)?
  onShowRecipientAddress;
  final bool privacyModeEnabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final contacts =
        ref.watch(addressBookProvider).value?.contacts ??
        const <AddressBookContact>[];
    final presentation = swapActivityStatusPresentationForIntent(
      l10n,
      state,
      intent,
      addressBookContacts: contacts,
      privacyModeEnabled: privacyModeEnabled,
    );
    final asset = presentation.receiveAsset;
    final recipient = mobileSwapStatusRecipientFullAddress(intent);
    final contactId = intent.userExternalContactId;
    return SwapZecDepositCard(
      payLabel: presentation.payLabel,
      payAmountText: presentation.payAmountText,
      payFiatText: presentation.payFiatText,
      receiveAsset: asset,
      receiveLabel: presentation.paymentMode
          ? l10n.commonRecipientGets
          : presentation.receiveLabel,
      receiveAmountText: presentation.receiveAmountText,
      recipientLine: recipient == null
          ? null
          : mobile
          ? _headerRecipientLine(
              l10n.swapPanelRecipientTo,
              recipient,
              presentation: presentation,
              contacts: contacts,
              contactId: contactId,
            )
          : presentation.receiveDetailAddress,
      onShowFullAddress: recipient == null
          ? null
          : mobile
          ? () => showMobileAddressVerifySheet(
              context,
              title: l10n.commonAddressForChain(asset.chainLabel),
              address: recipient,
              leading: SwapAssetIcon(
                asset: asset,
                size: 32,
                showChainBadge: false,
              ),
            )
          : () => onShowRecipientAddress?.call(
              recipient,
              addressBookContactForSwapAsset(
                contacts: contacts,
                asset: asset,
                address: recipient,
                contactId: contactId,
              ),
            ),
      expiresInLabel:
          swapDepositDeadlineLabel(l10n, intent) ??
          l10n.swapDepositHoursMany(2),
      expiresAt: intent.depositDeadline,
      openedAt: intent.createdAt,
      onExpired: onDepositDeadline,
      oneTimeRefund: presentation.oneTimeAddress == OneTimeAddressRole.refund,
      sending: sending,
      mobile: mobile,
    );
  }
}

class _SwapStatusForIntent extends ConsumerStatefulWidget {
  const _SwapStatusForIntent({
    required this.intent,
    this.layout = SwapActivityDetailLayout.desktop,
    this.onShowPayRecipientAddress,
    required this.privacyModeEnabled,
  });

  final SwapIntent intent;
  final SwapActivityDetailLayout layout;
  final void Function(String address, AddressBookContact? contact)?
  onShowPayRecipientAddress;
  final bool privacyModeEnabled;

  @override
  ConsumerState<_SwapStatusForIntent> createState() =>
      _SwapStatusForIntentState();
}

class _SwapStatusForIntentState extends ConsumerState<_SwapStatusForIntent> {
  SwapStatusTab _activeTab = SwapStatusTab.progress;
  bool _detailsExpanded = false;

  @override
  void didUpdateWidget(covariant _SwapStatusForIntent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.intent.id != widget.intent.id ||
        oldWidget.intent.payMode != widget.intent.payMode ||
        oldWidget.layout != widget.layout) {
      _activeTab = SwapStatusTab.progress;
      _detailsExpanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final intent = widget.intent;
    final state = ref.watch(swapStateProvider);
    final accountInfo = _accountInfoForIntent(
      ref.watch(accountProvider).value,
      intent,
    );
    final addressBookContacts =
        ref.watch(addressBookProvider).value?.contacts ?? const [];
    final depositTxid = _payDepositTxid(intent);
    final recipientAddress = intent.oneClickRecipient?.trim();
    final accountUuid = intent.accountUuid?.trim();
    final shouldLoadPayDeposit =
        intent.payMode &&
        intent.direction == SwapDirection.zecToExternal &&
        (payActivityStatusPhaseFor(intent.status) ==
                PayActivityStatusPhase.inProgress ||
            payActivityStatusPhaseFor(intent.status) ==
                PayActivityStatusPhase.completed) &&
        recipientAddress != null &&
        recipientAddress.isNotEmpty &&
        depositTxid != null &&
        depositTxid.isNotEmpty &&
        accountUuid != null &&
        accountUuid.isNotEmpty;
    rust_sync.TransactionInfo? depositTransaction;
    if (shouldLoadPayDeposit) {
      depositTransaction = ref.watch(
        syncProvider.select(
          (sync) =>
              _recentPayDepositTransaction(sync.value, intent, depositTxid),
        ),
      );
      depositTransaction ??= ref
          .watch(
            payDepositTransactionProvider((
              accountUuid: accountUuid,
              depositTxid: depositTxid,
            )),
          )
          .value;
    }
    final findingPayout = watchIntentFindingPayout(ref, intent);
    final presentation = swapActivityStatusPresentationForIntent(
      context.l10n,
      state,
      intent,
      findingPayout: findingPayout,
      refundReturnTxHash: watchSwapRefundReturnTxHash(ref, intent),
      accountDetail: accountInfo == null
          ? null
          : SwapActivityAccountDetail(
              name: accountInfo.name,
              profilePictureId: accountInfo.profilePictureId,
            ),
      addressBookContacts: addressBookContacts,
      confirmedDepositFeeZatoshi: _confirmedPayDepositFeeZatoshi(
        depositTransaction,
      ),
      privacyModeEnabled: widget.privacyModeEnabled,
    );
    final unusedZecFooter = SwapUnusedZecSlot(
      unusedZec: presentation.unusedZec,
      onOpenReceipt: (txidHex) => _openUnusedZecReceipt(txidHex, accountUuid),
    );
    if (widget.layout == SwapActivityDetailLayout.mobile) {
      final recipient = intent.oneClickRecipient?.trim();
      final hasRecipient = recipient != null && recipient.isNotEmpty;
      final recipientContactId = intent.direction == SwapDirection.externalToZec
          ? null
          : intent.userExternalContactId;
      final payStatus = presentation.payStatus;
      final recipientContact = hasRecipient
          ? addressBookContactForSwapAsset(
              contacts: addressBookContacts,
              asset: presentation.receiveAsset,
              address: recipient,
              contactId: recipientContactId,
            )
          : null;
      final recipientFullAddress = mobileSwapStatusRecipientFullAddress(intent);
      return MobileSwapStatusContent(
        presentation: presentation,
        paymentHeader:
            presentation.paymentMode && payStatus != null && hasRecipient
            ? MobilePayStatusHeader(
                asset: presentation.receiveAsset,
                amountText: trimSwapAmountText(presentation.receiveAmountText),
                fiatText: presentation.receiveFiatText,
                label: payActivityStatusAmountLabel(
                  context.l10n,
                  payStatus.phase,
                ),
                recipientAddress: recipient,
                recipientName: recipientContact?.label,
                recipientProfilePictureId: recipientContact?.profilePictureId,
                flowConnector: intent.confidential
                    ? SwapConfidentialRouteConnector.pay(
                        review: false,
                        flowing: swapConfidentialRouteFlows(intent.status),
                      )
                    : null,
              )
            : null,
        payHeaderRow: MobileSwapReviewHeaderRow(
          label: presentation.payLabel,
          amountText: trimSwapAmountText(presentation.payAmountText),
          asset: presentation.payAsset,
          bottomText: presentation.payDetailAddress == null
              ? presentation.payDetailText
              : null,
          bottomAddress: presentation.payDetailAddress,
          oneTimeAddress:
              presentation.oneTimeAddress == OneTimeAddressRole.refund
              ? OneTimeAddressRole.refund
              : null,
        ),
        receiveHeaderRow: MobileSwapReviewHeaderRow(
          label: presentation.receiveLabel,
          amountText: trimSwapAmountText(presentation.receiveAmountText),
          asset: presentation.receiveAsset,
          bottomText: hasRecipient ? null : presentation.receiveFiatText,
          bottomAddress: hasRecipient
              ? _headerRecipientLine(
                  context.l10n.swapPanelRecipientTo,
                  recipient,
                  presentation: presentation,
                  contacts: addressBookContacts,
                  contactId: recipientContactId,
                )
              : null,
          fullAddress: recipientFullAddress,
          oneTimeAddress:
              presentation.oneTimeAddress == OneTimeAddressRole.payout
              ? OneTimeAddressRole.payout
              : null,
        ),
        flowConnector: intent.confidential
            ? SwapConfidentialRouteConnector.swap(
                flowing: swapConfidentialRouteFlows(intent.status),
              )
            : null,
        activeTab: _activeTab,
        detailsExpanded: _detailsExpanded,
        onTabChanged: (tab) {
          setState(() {
            _activeTab = tab;
          });
        },
        onToggleDetails: () {
          setState(() {
            _detailsExpanded = !_detailsExpanded;
          });
        },
        footer: unusedZecFooter,
      );
    }

    final payStatus = presentation.payStatus;
    if (payStatus != null &&
        recipientAddress != null &&
        recipientAddress.isNotEmpty) {
      final recipientContact = addressBookContactForSwapAsset(
        contacts: addressBookContacts,
        asset: presentation.receiveAsset,
        address: recipientAddress,
        contactId: intent.userExternalContactId,
      );
      final txIdUri = payStatus.txIdUri;
      return PayActivityStatusContent(
        status: payStatus,
        amountAsset: presentation.receiveAsset,
        amountText: presentation.receiveAmountText,
        amountFiatText: presentation.receiveFiatText,
        recipientAddress: recipientAddress,
        recipientContact: recipientContact,
        progressPresentation: presentation,
        activeTab: _activeTab,
        onTabChanged: (tab) => setState(() => _activeTab = tab),
        flowConnector: intent.confidential
            ? SwapConfidentialRouteConnector.pay(
                review: false,
                flowing: swapConfidentialRouteFlows(intent.status),
              )
            : null,
        onShowFullAddress: () => widget.onShowPayRecipientAddress?.call(
          recipientAddress,
          recipientContact,
        ),
        onOpenExplorer: txIdUri == null
            ? null
            : () => unawaited(
                launchUrl(txIdUri, mode: LaunchMode.externalApplication),
              ),
        footer: unusedZecFooter,
      );
    }

    return SwapStatusPageContent(
      title: presentation.title,
      payAsset: presentation.payAsset,
      receiveAsset: presentation.receiveAsset,
      payAmountText: presentation.payAmountText,
      receiveAmountText: presentation.receiveAmountText,
      payLabel: presentation.payLabel,
      receiveLabel: presentation.receiveLabel,
      payDetailText: presentation.payDetailText,
      payDetailAddress: presentation.payDetailAddress,
      payDetailCopyText: presentation.payDetailCopyText,
      receiveDetailText: presentation.receiveDetailText,
      receiveDetailAddress: presentation.receiveDetailAddress,
      receiveDetailCopyText: presentation.receiveDetailCopyText,
      statusLabel: presentation.statusLabel,
      badgeKind: presentation.badgeKind,
      progressIndex: presentation.progressIndex,
      activeTab: _activeTab,
      steps: presentation.steps,
      details: presentation.details,
      progressTabLabel: presentation.progressTabLabel,
      paymentMode: presentation.paymentMode,
      flowConnector: intent.confidential
          ? SwapConfidentialRouteConnector.swap(
              flowing: swapConfidentialRouteFlows(intent.status),
            )
          : null,
      showTabs: presentation.showTabs,
      oneTimeAddress: presentation.oneTimeAddress,
      explorerUri: presentation.explorerUri,
      confidential: presentation.confidential,
      onTabChanged: (tab) {
        setState(() {
          _activeTab = tab;
        });
      },
      onCopy: (text) => copyTextWithToast(
        context,
        text: text,
        toastMessage: context.l10n.commonCopied,
      ),
      footer: unusedZecFooter,
    );
  }

  /// Opens the receipt of the transaction that returned the unused ZEC, as an
  /// Activity row of it would.
  void _openUnusedZecReceipt(String txidHex, String? accountUuid) {
    rust_sync.TransactionInfo? transaction;
    for (final tx
        in ref.read(syncProvider).value?.recentTransactions ??
            const <rust_sync.TransactionInfo>[]) {
      if (tx.txidHex.toLowerCase() == txidHex) transaction = tx;
    }
    final txKind = transaction?.txKind ?? 'received';
    context.push(
      Uri(
        path: '/activity/tx/$txidHex',
        queryParameters: {'kind': txKind},
      ).toString(),
      extra: widget.layout == SwapActivityDetailLayout.mobile
          ? MobileTransactionStatusArgs(
              txidHex: txidHex,
              txKind: txKind,
              initialTransaction: transaction,
              sourceAccountUuid: accountUuid,
            )
          : ActivityTransactionStatusArgs(
              txidHex: txidHex,
              txKind: txKind,
              initialTransaction: transaction,
              sourceAccountUuid: accountUuid,
            ),
    );
  }
}

BigInt? _confirmedPayDepositFeeZatoshi(rust_sync.TransactionInfo? transaction) {
  if (transaction == null ||
      transaction.expiredUnmined ||
      transaction.minedHeight <= BigInt.zero) {
    return null;
  }
  return transaction.fee > BigInt.zero ? transaction.fee : null;
}

rust_sync.TransactionInfo? _recentPayDepositTransaction(
  SyncState? syncState,
  SwapIntent intent,
  String? depositTxid,
) {
  if (syncState == null || syncState.accountUuid != intent.accountUuid) {
    return null;
  }
  final walletTxid = swapChainTxidToWalletTxidHex(depositTxid);
  if (walletTxid == null) return null;
  for (final transaction in syncState.recentTransactions) {
    if (transaction.txidHex.toLowerCase() == walletTxid) return transaction;
  }
  return null;
}

String? _payDepositTxid(SwapIntent intent) {
  final localDepositTxid = intent.depositTxHash?.trim();
  if (localDepositTxid != null && localDepositTxid.isNotEmpty) {
    return localDepositTxid;
  }
  final providerDepositTxid = intent.originChainTxHash?.trim();
  return providerDepositTxid == null || providerDepositTxid.isEmpty
      ? null
      : providerDepositTxid;
}

/// Header "To:" line — [template] around `"Rowan (0x0cd7 ... 27181)"` when
/// the recipient matches a saved contact on the receive asset's chain, the
/// plain truncated address otherwise.
AddressLine _headerRecipientLine(
  String Function(String recipient) template,
  String recipient, {
  required SwapActivityStatusPresentation presentation,
  required Iterable<AddressBookContact> contacts,
  String? contactId,
}) {
  return AddressLine.inTemplate(
    template,
    address: truncatedAddress(recipient),
    label: addressBookContactForSwapAsset(
      contacts: contacts,
      asset: presentation.receiveAsset,
      address: recipient,
      contactId: contactId,
    )?.label,
  );
}

String? mobileSwapStatusRecipientFullAddress(SwapIntent intent) {
  final recipient = intent.oneClickRecipient?.trim();
  if (recipient == null || recipient.isEmpty) return null;
  if (intent.direction == SwapDirection.externalToZec) return null;
  return recipient;
}

AccountInfo? _accountInfoForIntent(
  AccountState? accountState,
  SwapIntent intent,
) {
  if (accountState == null) return null;
  final accountUuid = intent.accountUuid?.trim();
  if (accountUuid != null && accountUuid.isNotEmpty) {
    for (final account in accountState.accounts) {
      if (account.uuid == accountUuid) return account;
    }
  }
  return accountState.activeAccount;
}

class _SwapActivityMissingPanel extends StatelessWidget {
  const _SwapActivityMissingPanel();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      key: const ValueKey('swap_activity_detail_missing'),
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.swapPanelLoadFailedTitle,
            style: AppTypography.headlineSmall.copyWith(
              color: colors.text.accent,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.l10n.swapPanelLoadFailedBody,
            style: AppTypography.bodyMedium.copyWith(
              color: colors.text.secondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActivityDetailScrollArea extends StatefulWidget {
  const _ActivityDetailScrollArea({required this.child});

  final Widget child;

  @override
  State<_ActivityDetailScrollArea> createState() =>
      _ActivityDetailScrollAreaState();
}

class _ActivityDetailScrollAreaState extends State<_ActivityDetailScrollArea> {
  late final ScrollController _controller;
  bool _hasScrollableExtent = false;

  @override
  void initState() {
    super.initState();
    _controller = ScrollController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _handleScrollMetrics(ScrollMetricsNotification notification) {
    final hasScrollableExtent = notification.metrics.maxScrollExtent > 0.5;
    if (hasScrollableExtent != _hasScrollableExtent) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() => _hasScrollableExtent = hasScrollableExtent);
        }
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _handleScrollMetrics,
      child: PrimaryScrollController(
        controller: _controller,
        child: SingleChildScrollView(
          physics: _hasScrollableExtent
              ? const AlwaysScrollableScrollPhysics()
              : const ClampingScrollPhysics(),
          child: widget.child,
        ),
      ),
    );
  }
}

class _ActivityStatusErrorPanel extends StatelessWidget {
  const _ActivityStatusErrorPanel({
    required this.message,
    this.iconName = AppIcons.sync,
    this.iconColor,
  });

  final String message;
  final String iconName;

  /// Defaults to the muted icon color.
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIcon(
            iconName,
            size: AppIconSize.large,
            color: iconColor ?? colors.icon.muted,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: AppTypography.bodySmall.copyWith(
                color: colors.text.secondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
