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
import '../../send/widgets/verify_address_modal.dart';
import '../models/swap_activity_navigation.dart';
import '../models/swap_activity_status_mapper.dart';
import '../models/swap_address_book_helpers.dart';
import '../models/swap_hardware_broadcast_result.dart';
import '../models/swap_models.dart';
import '../providers/pay_deposit_transaction_provider.dart';
import '../providers/swap_payout_discovery_provider.dart';
import '../providers/swap_state_provider.dart';
import '../providers/swap_ledger_completion_service.dart'
    show LedgerDepositBroadcastDisposition, classifyDepositBroadcast;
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
    super.key,
  });

  final String intentId;
  final SwapActivityReturnTarget? returnTarget;
  final bool autoSignZecDeposit;
  final SwapActivityDetailLayout layout;

  @override
  ConsumerState<SwapActivityDetailSurface> createState() =>
      _SwapActivityDetailSurfaceState();
}

class _SwapHardwareSigningRequest {
  const _SwapHardwareSigningRequest({
    required this.intent,
    required this.intentId,
    required this.accountUuid,
    this.removeUnsentIntentOnCancel = false,
    this.clearPendingIntentOnCancel = false,
  });

  final SwapIntent intent;
  final String intentId;
  final String accountUuid;
  final bool removeUnsentIntentOnCancel;
  final bool clearPendingIntentOnCancel;
}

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
  _SwapHardwareSigningRequest? _hardwareSigningRequest;
  String? _vaultSigningIntentId;
  bool _vaultBroadcasting = false;

  /// Rust's answer per Vault intent: whether its deposit may be signed.
  /// Missing means not asked yet, which offers no signature.
  final _vaultDepositSignable = <String, bool>{};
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
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _applyInitialIntent();
    });
  }

  @override
  void dispose() {
    _vaultDepositRecheckTimer?.cancel();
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
    final persistedIntent = _intentById(swapState.intents, intentId);
    final pendingIntent = widget.autoSignZecDeposit
        ? _pendingHardwareSigningIntentById(swapState, intentId)
        : null;
    final intent = persistedIntent ?? pendingIntent;
    if (intent == null) return;
    if (persistedIntent != null) {
      ref.read(swapStateProvider.notifier).selectIntent(intentId);
      unawaited(_recheckOnOpen(persistedIntent));
    }
    final needsAutoSign =
        widget.autoSignZecDeposit &&
        _isHardwareIntent(intent) &&
        _depositSignerRefusal(intent) == null &&
        intent.direction == SwapDirection.zecToExternal &&
        !(intent.depositTxHash?.trim().isNotEmpty ?? false);
    final request = needsAutoSign
        ? _SwapHardwareSigningRequest(
            intent: intent,
            intentId: intent.id,
            accountUuid: intent.accountUuid ?? _activeAccountUuid ?? '',
            // Ledger provider intents are durable recovery checkpoints. Keep
            // them visible in Activity when the user closes or rejects the
            // device request so signing can be resumed before expiry.
            removeUnsentIntentOnCancel:
                persistedIntent != null &&
                _hardwareSignerKindForIntent(intent) !=
                    HardwareSignerKind.ledger,
            clearPendingIntentOnCancel: pendingIntent != null,
          )
        : null;
    if (request != null &&
        _hardwareSignerKindForIntent(intent) == HardwareSignerKind.vault) {
      setState(() => _initialIntentApplied = true);
      unawaited(_signVaultDeposit(request));
      return;
    }
    if (request != null && widget.layout == SwapActivityDetailLayout.mobile) {
      setState(() => _initialIntentApplied = true);
      if (_hardwareSignerKindForIntent(intent) == HardwareSignerKind.ledger) {
        unawaited(_openMobileLedgerSigning(intent, request));
      } else {
        unawaited(_openMobileKeystoneSigning(intent, request));
      }
      return;
    }

    setState(() {
      _initialIntentApplied = true;
      if (request != null) {
        _hardwareSigningRequest = request;
      }
    });
  }

  String? get _activeAccountUuid =>
      ref.read(accountProvider).value?.activeAccountUuid;

  BuildContext _toastContext(BuildContext fallback) =>
      _toastOverlayContextKey.currentContext ?? fallback;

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
        _vaultDepositSignable.remove(selected.id);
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

  void _reviewFreshQuote() {
    final selectedIntent = ref.read(swapStateProvider).selectedIntentOrNull;
    final retryingPay = selectedIntent?.payMode ?? false;
    ref.read(swapStateProvider.notifier).prepareRetryFromSelectedIntent();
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

  void _signZecDeposit(SwapIntent intent) {
    final refusal = _depositSignerRefusal(intent);
    if (refusal != null) {
      showAppToast(_toastContext(context), refusal.text(context.l10n));
      return;
    }
    final request = _SwapHardwareSigningRequest(
      intent: intent,
      intentId: intent.id,
      accountUuid: intent.accountUuid ?? _activeAccountUuid ?? '',
    );
    if (_hardwareSignerKindForIntent(intent) == HardwareSignerKind.vault) {
      unawaited(_signVaultDeposit(request));
      return;
    }
    if (widget.layout == SwapActivityDetailLayout.mobile) {
      if (_hardwareSignerKindForIntent(intent) == HardwareSignerKind.ledger) {
        unawaited(_openMobileLedgerSigning(intent, request));
      } else {
        unawaited(_openMobileKeystoneSigning(intent, request));
      }
      return;
    }

    setState(() {
      _hardwareSigningRequest = request;
    });
  }

  void _closeHardwareSigning({bool cleanupCancelledRequest = false}) {
    final request = _hardwareSigningRequest;
    setState(() => _hardwareSigningRequest = null);
    if (!cleanupCancelledRequest || request == null) return;
    _cleanupCancelledHardwareSigningRequest(request);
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

  void _cleanupCancelledHardwareSigningRequest(
    _SwapHardwareSigningRequest request,
  ) {
    if (request.clearPendingIntentOnCancel) {
      ref
          .read(swapStateProvider.notifier)
          .clearPendingHardwareSigningIntent(request.intentId);
      if (mounted) {
        context.go((widget.returnTarget ?? SwapActivityReturnTarget.swap).path);
      }
      return;
    }
    if (request.removeUnsentIntentOnCancel) {
      unawaited(
        ref
            .read(swapStateProvider.notifier)
            .removeUnsentHardwareDepositIntent(request.intentId),
      );
    }
  }

  Future<void> _handleHardwareDepositBroadcast(
    BuildContext context,
    SwapHardwareBroadcastResult result,
  ) async {
    final request = _hardwareSigningRequest;
    if (request == null) return;
    await _submitHardwareDepositBroadcast(context, request, result);
    if (!mounted) return;
    _closeHardwareSigning();
  }

  /// Whether [intent]'s deposit page may offer a signature. A Vault deposit
  /// may be on the network after an earlier attempt, so only Rust's answer
  /// opens it; until that answer arrives the page offers nothing. A kept
  /// deposit offers Sign while Rust holds its attempt: it sends the same
  /// signatures again.
  bool _hardwareDepositSignable(SwapIntent intent) {
    if (_hardwareSignerKindForIntent(intent) != HardwareSignerKind.vault) {
      return true;
    }
    if (_vaultSigningIntentId == intent.id) return false;
    if (ref.watch(vaultDepositRetryProvider).contains(intent.id)) return true;
    final known = _vaultDepositSignable[intent.id];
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
    var signable = false;
    try {
      signable = await ref
          .read(swapStateProvider.notifier)
          .vaultDepositMaySign(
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
    setState(() => _vaultDepositSignable[intent.id] = signable);
    if (!signable) {
      _vaultDepositRecheckTimer?.cancel();
      _vaultDepositRecheckTimer = Timer(_vaultDepositRecheck, () {
        if (mounted) setState(() => _vaultDepositSignable.remove(intent.id));
      });
    }
  }

  /// Signs a Vault deposit on both layouts: Vault's own page carries the QR
  /// round, and this surface keeps the intent and its result.
  Future<void> _signVaultDeposit(_SwapHardwareSigningRequest request) async {
    if (_vaultSigningIntentId != null) return;
    setState(() => _vaultSigningIntentId = request.intentId);
    // A broadcast deposit is recorded even if this surface goes away.
    final swapNotifier = ref.read(swapStateProvider.notifier);
    final toastContext = _toastContext(context);
    final l10n = context.l10n;
    final returnTarget = widget.returnTarget ?? SwapActivityReturnTarget.swap;
    final service = ref.read(swapVaultDepositServiceProvider);
    final retry = ref.read(vaultDepositRetryProvider.notifier);
    // Signed earlier and refused until the wallet caught up: Rust holds the
    // attempt, so the same signatures go again without asking Vault.
    final kept = retry.take(request.intentId);
    SwapVaultDeposit? deposit = kept?.deposit;
    VaultPayment? payment = kept?.payment;
    SaplingParamsStatus? saplingParams = kept?.saplingParams;
    var cancelled = false;
    // Until the broadcast returns, the deposit's proposal is still ours to
    // release, whether or not Vault signed it.
    var broadcastReturned = false;
    // Kept again for another retry: Rust holds the proposal, nothing is
    // released.
    var keptForRetry = false;
    String? failure;
    String? sent;
    try {
      if (deposit == null || payment == null) {
        // Only Rust's answer allows another signature: an earlier attempt
        // may be on the network.
        final maySign = await swapNotifier.vaultDepositMaySign(
          intentId: request.intentId,
          accountUuid: request.accountUuid,
        );
        if (!maySign) {
          failure = l10n.swapNoticeBroadcastUnknown;
          return;
        }
        deposit = await service.propose(
          accountUuid: request.accountUuid,
          intent: request.intent,
        );
        if (deposit.needsSaplingParams && mounted) {
          saplingParams = await confirmSaplingParams(
            context,
            log: (message) => log('SwapVaultDeposit: $message'),
          );
        }
        if (!mounted || (deposit.needsSaplingParams && saplingParams == null)) {
          cancelled = true;
          return;
        }
        payment = await ref.read(vaultSignerProvider)(
          ref,
          accountUuid: deposit.accountUuid,
          open: service.opener(deposit, intentId: request.intentId),
        );
        if (payment == null) {
          cancelled = true;
          return;
        }
      }
      if (mounted) setState(() => _vaultBroadcasting = true);
      final result = await service.broadcast(
        deposit: deposit,
        payment: payment,
        intentId: request.intentId,
        saplingParams: saplingParams,
        retrying: kept != null,
      );
      broadcastReturned = true;
      // Classified as Ledger deposits are: only a result that may be on the
      // network is recorded.
      final recordable =
          classifyDepositBroadcast(
            status: result.status,
            txid: result.txHash,
          ) ==
          LedgerDepositBroadcastDisposition.accepted;
      if (!recordable) {
        failure =
            networkUpgradeHoldMessage(l10n, result.message ?? '') ??
            broadcastResultText(
              l10n,
              notices: result.notices,
              message: result.message,
            ) ??
            l10n.swapKeystoneStatusUncertain;
        return;
      }
      await swapNotifier.submitDepositTransactionForIntent(
        intentId: request.intentId,
        accountUuid: request.accountUuid,
        txHash: result.txHash,
        broadcastStatus: result.status,
        broadcastMessage: result.message,
        broadcastNotices: result.notices,
      );
      try {
        // Rust retains the transaction even after the intent records it.
        await service.acknowledge(request.intentId);
      } catch (error) {
        log('SwapVaultDeposit: acknowledgment failed: $error');
      }
      sent = result.isCertain
          ? l10n.swapPanelDepositSent
          : l10n.swapPanelDepositChecking;
    } catch (error) {
      log(
        'SwapVaultDeposit: signing failed '
        'intent=${shortSwapLogValue(request.intentId)}: $error',
      );
      if (payment != null &&
          deposit != null &&
          error is VaultDepositKeptForRetry) {
        // Nothing was sent; Rust kept the attempt, its inputs and the owner.
        retry.keep(
          request.intentId,
          KeptVaultDeposit(
            deposit: deposit,
            payment: payment,
            saplingParams: saplingParams,
          ),
        );
        keptForRetry = true;
        failure = l10n.sendStatusRetryAfterSync;
        return;
      }
      // Before signing nothing can have reached the network.
      cancelled = payment == null;
      failure = payment == null
          ? l10n.swapKeystoneIncomplete
          : l10n.swapKeystoneBroadcastFailed;
      if (payment != null) {
        // Rust says whether the attempt is still open: if so the deposit
        // may be on the network.
        try {
          if (!await swapNotifier.vaultDepositMaySign(
            intentId: request.intentId,
            accountUuid: request.accountUuid,
          )) {
            failure = l10n.swapNoticeBroadcastUnknown;
          }
        } catch (_) {
          failure = l10n.swapNoticeBroadcastUnknown;
        }
      }
    } finally {
      if (!broadcastReturned && !keptForRetry && deposit != null) {
        // The release every signer uses. Idempotent, and safe after the
        // deposit was checkpointed: Rust keeps those inputs.
        var released = false;
        try {
          released = await service.release(deposit);
        } catch (error) {
          log('SwapVaultDeposit: proposal release failed: $error');
        }
        if (!released) {
          // As for Keystone: the cancel did not finish, so the intent stays
          // where it is and the user is told rather than moved on.
          cancelled = false;
          failure = l10n.commonCancelFailedRetry;
        }
      }
      if (mounted) {
        setState(() {
          _vaultSigningIntentId = null;
          _vaultBroadcasting = false;
          _vaultDepositSignable.remove(request.intentId);
        });
        if (cancelled) {
          _cleanupCancelledHardwareSigningRequest(request);
          // The unsent intent is gone, so its page has nothing to show.
          if (request.removeUnsentIntentOnCancel && mounted) {
            context.go(returnTarget.path);
          }
        }
      }
      if (toastContext.mounted) {
        if (failure != null) {
          showAppToast(toastContext, failure, iconName: AppIcons.warning);
        } else if (sent != null) {
          showAppToast(toastContext, sent);
        }
      }
    }
  }

  Future<void> _openMobileKeystoneSigning(
    SwapIntent intent,
    _SwapHardwareSigningRequest request,
  ) async {
    final result = await context.push<MobileSwapKeystoneSignResult>(
      '/swap/keystone-sign',
      extra: MobileSwapKeystoneSignArgs(intent: intent),
    );
    if (!mounted) return;
    if (result == null) {
      _cleanupCancelledHardwareSigningRequest(request);
      return;
    }
    switch (result) {
      case MobileSwapKeystoneSignSuccess(:final broadcast):
        await _submitHardwareDepositBroadcast(context, request, broadcast);
      case MobileSwapKeystoneSignFailure(:final message):
        showAppToast(
          _toastContext(context),
          message,
          iconName: AppIcons.warning,
        );
        _cleanupCancelledHardwareSigningRequest(request);
    }
  }

  Future<void> _openMobileLedgerSigning(
    SwapIntent intent,
    _SwapHardwareSigningRequest request,
  ) async {
    final result = await context.push<MobileSwapLedgerSignSuccess>(
      '/swap/ledger-sign',
      extra: MobileSwapLedgerSignArgs(intent: intent),
    );
    if (!mounted) return;
    if (result == null) {
      _cleanupCancelledHardwareSigningRequest(request);
      return;
    }
    showAppToast(
      _toastContext(context),
      result.broadcast.isCertain
          ? _toastContext(context).l10n.swapPanelDepositSent
          : _toastContext(context).l10n.swapPanelDepositChecking,
    );
  }

  Future<void> _submitHardwareDepositBroadcast(
    BuildContext context,
    _SwapHardwareSigningRequest request,
    SwapHardwareBroadcastResult result,
  ) async {
    final toastContext = _toastContext(context);
    if (request.clearPendingIntentOnCancel) {
      await ref
          .read(swapStateProvider.notifier)
          .recordHardwareDepositBroadcast(
            intent: request.intent,
            broadcast: result,
          );
    } else {
      await ref
          .read(swapStateProvider.notifier)
          .submitDepositTransactionForIntent(
            intentId: request.intentId,
            accountUuid: request.accountUuid,
            txHash: result.txHash,
            broadcastStatus: result.status,
            broadcastMessage: result.message,
            broadcastNotices: result.notices,
          );
    }
    if (!toastContext.mounted) return;
    showAppToast(
      toastContext,
      result.isCertain
          ? toastContext.l10n.swapPanelDepositSent
          : toastContext.l10n.swapPanelDepositChecking,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(
      accountProvider.select((value) => value.value?.activeAccountUuid),
      (previous, next) {
        if (previous == next || !mounted) return;
        setState(() {
          _hardwareSigningRequest = null;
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
    final activityDetailIntent =
        _intentById(state.intents, initialIntentId) ??
        (widget.autoSignZecDeposit
            ? _pendingHardwareSigningIntentById(state, initialIntentId)
            : null);
    final hardwareSigningRequest = _hardwareSigningRequest;
    final hardwareSigningIntent =
        _intentById(state.intents, hardwareSigningRequest?.intentId) ??
        _pendingHardwareSigningIntentById(
          state,
          hardwareSigningRequest?.intentId,
        ) ??
        hardwareSigningRequest?.intent;
    final holdInitialAutoSignContent =
        !_initialIntentApplied &&
        widget.autoSignZecDeposit &&
        activityDetailIntent != null &&
        _isHardwareIntent(activityDetailIntent) &&
        activityDetailIntent.direction == SwapDirection.zecToExternal &&
        !(activityDetailIntent.depositTxHash?.trim().isNotEmpty ?? false);
    final hideTransientSigningContent =
        hardwareSigningRequest?.clearPendingIntentOnCancel == true &&
        activityDetailIntent?.id == hardwareSigningRequest?.intentId;

    final Widget pageContent = activityDetailIntent == null
        ? const _SwapActivityMissingPanel()
        : holdInitialAutoSignContent || hideTransientSigningContent
        ? const SizedBox.shrink()
        : SwapActivityDetailPagePanel(
            state: state,
            intent: activityDetailIntent,
            layout: widget.layout,
            depositChecking:
                _depositCheckingIntentId == activityDetailIntent.id,
            depositCheckWarning: null,
            onRefreshStatus: _refreshStatus,
            onMarkDeposited: _markDepositClaimed,
            onDepositTxHashChanged: ref
                .read(swapStateProvider.notifier)
                .updateDepositTxHash,
            onSubmitDepositTransaction: _submitDepositTransaction,
            onReviewFreshQuote: _reviewFreshQuote,
            onSignZecDeposit: _signZecDeposit,
            intentIsHardware: _isHardwareIntent(activityDetailIntent),
            hardwareDepositSignable: _hardwareDepositSignable(
              activityDetailIntent,
            ),
            onShowPayRecipientAddress: _showPayRecipientAddress,
            onShowSupport: () => _showSupport(activityDetailIntent),
            privacyModeEnabled: privacyModeEnabled,
          );

    // A Vault deposit in flight records its own result; Back waits for it
    // rather than leaving a deposit that may already be sent.
    return PopScope<Object?>(
      canPop: _vaultSigningIntentId == null,
      child: Stack(
        key: const ValueKey('swap_activity_detail_surface'),
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: _SwapActivityDetailPaneContent(
              returnTarget: widget.returnTarget,
              layout: widget.layout,
              child: pageContent,
            ),
          ),
          if (hardwareSigningRequest != null && hardwareSigningIntent != null)
            Positioned.fill(
              child:
                  _hardwareSignerKindForIntent(hardwareSigningIntent) ==
                      HardwareSignerKind.ledger
                  ? SwapLedgerSigningOverlay(
                      intent: hardwareSigningIntent,
                      onCancel: () =>
                          _closeHardwareSigning(cleanupCancelledRequest: true),
                      onDepositBroadcast: (result) async {
                        if (!mounted) return;
                        _closeHardwareSigning();
                        showAppToast(
                          _toastContext(context),
                          result.isCertain
                              ? _toastContext(context).l10n.swapPanelDepositSent
                              : _toastContext(
                                  context,
                                ).l10n.swapPanelDepositChecking,
                        );
                      },
                    )
                  : SwapKeystoneSigningOverlay(
                      intent: hardwareSigningIntent,
                      onCancel: () =>
                          _closeHardwareSigning(cleanupCancelledRequest: true),
                      onDepositBroadcast: (result) =>
                          _handleHardwareDepositBroadcast(context, result),
                    ),
            ),
          if (_vaultBroadcasting)
            Positioned.fill(
              child: AbsorbPointer(
                child: ColoredBox(
                  key: const ValueKey('swap_vault_broadcasting_surface'),
                  color: context.colors.background.neutralScrim,
                  child: Center(
                    child: Text(
                      context.l10n.swapKeystoneBroadcastingTitle,
                      style: AppTypography.bodyLarge.copyWith(
                        color: context.colors.text.accent,
                      ),
                    ),
                  ),
                ),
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
              activityDetailIntent != null &&
              swapNeedsSupportNotice(activityDetailIntent))
            AppPaneModalOverlay(
              onDismiss: () => setState(() => _supportOverlayVisible = false),
              child: SwapSupportNotice(intent: activityDetailIntent),
            ),
          if (widget.layout != SwapActivityDetailLayout.mobile)
            Positioned.fill(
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
    required this.intentIsHardware,
    required this.hardwareDepositSignable,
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
  final ValueChanged<SwapIntent> onSignZecDeposit;
  final bool intentIsHardware;

  /// Whether the hardware deposit page may offer a signature.
  final bool hardwareDepositSignable;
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
      intentIsHardware: intentIsHardware,
      hardwareDepositSignable: hardwareDepositSignable,
      onShowPayRecipientAddress: onShowPayRecipientAddress,
      onShowSupport: onShowSupport,
      privacyModeEnabled: privacyModeEnabled,
    );
    final isDepositPage = swapActivityShowsDepositPage(
      intent,
      intentIsHardware: intentIsHardware && hardwareDepositSignable,
    );

    if (layout == SwapActivityDetailLayout.mobile) {
      return Container(
        key: const ValueKey('swap_activity_detail_page'),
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
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: Align(
                    alignment: isDepositPage
                        ? Alignment.center
                        : Alignment.topCenter,
                    child: flowContent,
                  ),
                ),
              ),
            );
          },
        ),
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
    required this.intentIsHardware,
    required this.hardwareDepositSignable,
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
  final ValueChanged<SwapIntent> onSignZecDeposit;
  final bool intentIsHardware;

  /// Whether the hardware deposit page may offer a signature.
  final bool hardwareDepositSignable;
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
    final showHardwareDepositPage =
        hardwareDepositSignable &&
        swapActivityShowsHardwareZecDepositPage(
          intent,
          intentIsHardware: intentIsHardware,
        );
    final primaryContent = switch (intent.status) {
      SwapIntentStatus.expired =>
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
      _ when showHardwareDepositPage && depositInstruction != null =>
        SwapHardwareZecDepositPageContent(
          asset: swapActivitySellAsset(intent) ?? SwapAsset.zec,
          amountText: intent.sellAmount,
          // Only an in-wallet deposit records the private refund index.
          depositAddress: intent.privateAddress
              ? null
              : depositInstruction.address,
          expiresInLabel:
              swapDepositDeadlineLabel(context.l10n, intent) ?? '2hrs',
          expiresAt: intent.depositDeadline,
          memo: depositInstruction.memo,
          onDepositZec: () => onSignZecDeposit(intent),
          mobile: layout == SwapActivityDetailLayout.mobile,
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
