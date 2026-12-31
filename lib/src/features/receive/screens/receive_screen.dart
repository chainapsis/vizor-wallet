import '../../onboarding/vault/vault_account_scan_screen.dart'
    show kVaultQuantumSafeScanLocation;
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart' show Colors, ScaffoldMessenger, SnackBar;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
import '../widgets/hardware_receive_prompt.dart';
import '../widgets/receive_key_help.dart';
import '../widgets/vault_hybrid_address_qr.dart';
import '../widgets/post_quantum_receive_content.dart';
import '../../../../main.dart' show log;
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_layout.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_copy_feedback.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/wallet_provider.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../quantum_safe/private_retrieval.dart';
import '../../settings/settings_focus.dart';
import '../services/request_qr_export.dart';
import '../services/zec_request_draft.dart';
import '../widgets/receive_address_widgets.dart';
import '../widgets/transparent_receive_selector.dart';
import '../widgets/receive_selection_motion.dart';
import '../widgets/request/request_amount_card.dart';
import '../widgets/request/request_amount_model.dart';

bool _shouldRefreshTransparentAddressAfterSyncUpdate(
  SyncState previous,
  SyncState next,
) {
  final completedAt = next.lastSyncCompletedAt;
  final failedAt = next.lastSyncFailedAt;

  return (previous.isSyncing && !next.isSyncing) ||
      (completedAt != null && completedAt != previous.lastSyncCompletedAt) ||
      (failedAt != null && failedAt != previous.lastSyncFailedAt);
}

class ReceiveScreen extends ConsumerStatefulWidget {
  const ReceiveScreen({
    this.initialType = ReceiveAddressType.shielded,
    this.initialTransparentKind = TransparentReceiveKind.quantumSafe,
    super.key,
  });

  final ReceiveAddressType initialType;
  final TransparentReceiveKind initialTransparentKind;

  @override
  ConsumerState<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends ConsumerState<ReceiveScreen> {
  ReceiveAddressType _selectedType = ReceiveAddressType.shielded;
  TransparentReceiveKind _transparentKind = TransparentReceiveKind.quantumSafe;
  bool get _usesQuantumSafe =>
      ref.read(quantumSafeReceiveAvailableProvider) &&
      _transparentKind == TransparentReceiveKind.quantumSafe;
  String get _transparentReceiver {
    final account = ref.read(accountProvider).value?.activeAccountUuid;
    return _usesQuantumSafe && account != null
        ? ref.read(bonsaiReceiveAddressProvider(account)).value ?? ''
        : _transparentAddress ?? '';
  }

  String? _shieldedAddress;
  String? _transparentAddress;
  String? _activeAccountUuid;
  // Each error keeps the untranslated text behind it for "Show details";
  // setting a new error clears it.
  String? _errorTextValue;
  String? _errorDetails;
  String? get _errorText => _errorTextValue;
  set _errorText(String? value) {
    _errorTextValue = value;
    _errorDetails = null;
  }

  String? _transparentErrorTextValue;
  String? _transparentErrorDetails;
  String? get _transparentErrorText => _transparentErrorTextValue;
  set _transparentErrorText(String? value) {
    _transparentErrorTextValue = value;
    _transparentErrorDetails = null;
  }

  String? _transparentLoadingAccountUuid;
  String? _verificationAddress;
  void _closeVerification() => setState(() => _verificationAddress = null);

  HardwareSignerKind? _helpSigner;
  void _closeKeyHelp() => setState(() => _helpSigner = null);

  ReceiveAddressType? _infoDialogType;
  bool _infoDialogQuantumSafe = false;
  ZecRequestDraft? _requestDraft;
  RequestModalStep _requestStep = RequestModalStep.compose;

  /// The request as it was when the user pressed Next. The result step
  /// renders this snapshot, not the live draft: a USD request converts at the
  /// live price, and a price tick after the user confirmed must not rewrite
  /// the QR they are already showing someone.
  ZecRequestView? _requestResult;
  bool _requestMessageExpanded = false;
  final TextEditingController _requestAmountController =
      TextEditingController();
  final TextEditingController _requestMessageController =
      TextEditingController();
  bool _isLoading = true;
  bool _isLoadingTransparent = false;
  bool _isRenewingShielded = false;
  late final PageController _qrPageController = PageController(
    initialPage: _selectedType.index,
  );

  @override
  void dispose() {
    _qrPageController.dispose();
    _requestAmountController.dispose();
    _requestMessageController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _selectedType = widget.initialType;
    _transparentKind = widget.initialTransparentKind;
    _qrPageController.addListener(_loadTransparentWhenRevealed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(appLayoutProvider.notifier).setMode(AppLayoutMode.large);
      _loadAddresses();
    });
  }

  Future<void> _loadAddresses() async {
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    final walletAddress = ref.read(walletProvider).value?.unifiedAddress;
    if (accountUuid == null) {
      if (!mounted) return;
      setState(() {
        _activeAccountUuid = null;
        _shieldedAddress = null;
        _transparentAddress = null;
        _isLoading = false;
        _errorText = context.l10n.commonNoActiveAccount;
      });
      return;
    }

    final service = ref.read(receiveAddressServiceProvider);
    final cachedTransparentAddress = service.getCachedTransparentAddress(
      accountUuid,
    );

    setState(() {
      _isLoading = true;
      _errorText = null;
      _transparentErrorText = null;
      _activeAccountUuid = accountUuid;
      _isRenewingShielded = false;
      _isLoadingTransparent = false;
      _transparentLoadingAccountUuid = null;
      _shieldedAddress = walletAddress;
      _transparentAddress = cachedTransparentAddress;
    });

    // Prepare Legacy before a first selection, independently of Shielded.
    unawaited(_loadTransparentReceiveAddress(accountUuid: accountUuid));

    try {
      final shieldedAddress = await service.loadShieldedAddress(
        accountUuid: accountUuid,
        currentShieldedAddress: walletAddress,
      );
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        return;
      }
      setState(() {
        _shieldedAddress = shieldedAddress;
        _isLoading = false;
      });
    } catch (e) {
      log('Receive: ERROR loading addresses: $e');
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        return;
      }
      setState(() {
        _shieldedAddress ??= walletAddress;
        _isLoading = false;
        _errorText = context.l10n.receiveShieldedAddressLoadFailed;
        _errorDetails = e.toString();
      });
    }
  }

  Future<void> _loadTransparentReceiveAddress({String? accountUuid}) async {
    final targetAccountUuid =
        accountUuid ?? ref.read(accountProvider).value?.activeAccountUuid;
    if (targetAccountUuid == null) return;

    final service = ref.read(receiveAddressServiceProvider);
    final cachedAddress = service.getCachedTransparentAddress(
      targetAccountUuid,
    );
    if (cachedAddress != null) {
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid !=
          targetAccountUuid) {
        return;
      }
      setState(() {
        _transparentAddress = cachedAddress;
        _transparentErrorText = null;
      });
    }

    if (_transparentLoadingAccountUuid == targetAccountUuid) {
      return;
    }

    setState(() {
      _isLoadingTransparent = true;
      _transparentLoadingAccountUuid = targetAccountUuid;
      _transparentErrorText = null;
    });

    try {
      final address = await service.loadTransparentReceiveAddress(
        accountUuid: targetAccountUuid,
      );
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid !=
          targetAccountUuid) {
        return;
      }
      setState(() {
        _transparentAddress = address;
        _isLoadingTransparent = false;
        _transparentLoadingAccountUuid = null;
      });
    } catch (e) {
      log('Receive: ERROR loading transparent address: $e');
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid !=
          targetAccountUuid) {
        return;
      }
      setState(() {
        _isLoadingTransparent = false;
        _transparentLoadingAccountUuid = null;
        _transparentErrorText =
            context.l10n.receiveTransparentAddressLoadFailed;
        _transparentErrorDetails = e.toString();
      });
    }
  }

  Future<void> _refreshTransparentReceiveAddressAfterSync() async {
    if (_selectedType != ReceiveAddressType.transparent) return;

    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;

    try {
      final address = await ref
          .read(receiveAddressServiceProvider)
          .loadTransparentReceiveAddress(accountUuid: accountUuid);
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        return;
      }
      if (_selectedType != ReceiveAddressType.transparent) return;
      if (_transparentAddress == address) return;

      setState(() {
        _transparentAddress = address;
        _transparentErrorText = null;
      });
    } catch (e) {
      log('Receive: ERROR refreshing transparent address after sync: $e');
    }
  }

  Future<void> _renewShieldedAddress() async {
    if (_isRenewingShielded) return;

    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;

    setState(() {
      _isRenewingShielded = true;
      _errorText = null;
    });

    try {
      final newAddress = await ref
          .read(receiveAddressServiceProvider)
          .renewShieldedAddress(accountUuid: accountUuid);
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        setState(() => _isRenewingShielded = false);
        return;
      }
      setState(() {
        _shieldedAddress = newAddress;
        _isRenewingShielded = false;
      });
      log('Receive: renewed shielded diversified address');
    } catch (e) {
      log('Receive: ERROR renewing shielded address: $e');
      if (!mounted) return;
      if (ref.read(accountProvider).value?.activeAccountUuid != accountUuid) {
        return;
      }
      setState(() {
        _isRenewingShielded = false;
        _errorText = context.l10n.receiveRenewAddressError;
        _errorDetails = e.toString();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.receiveRenewAddressError)),
      );
    }
  }

  void _copyHybridAddress(String account, String address) {
    if (ref.read(accountProvider).value?.activeAccountUuid != account ||
        ref.read(hybridReceiveAddressProvider(account)).asData?.value !=
            address) {
      return;
    }
    _copyAddress(address);
  }

  void _copyAddress(String address) {
    if (address.isEmpty) return;
    copyTextWithToast(
      context,
      text: address,
      toastMessage: context.l10n.commonAddressCopied,
    );
  }

  void _selectAddressType(ReceiveAddressType type) {
    if (_selectedType == type) return;

    _showAddressType(type);
    if (!_qrPageController.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _qrPageController.jumpToPage(type.index);
    } else {
      unawaited(
        _qrPageController.animateToPage(
          type.index,
          duration: ReceiveSelectionMotion.duration,
          curve: ReceiveSelectionMotion.curve,
        ),
      );
    }
  }

  // A drag shows the transparent card before the page change selects it, so
  // start its first load as soon as it comes into view. A failed load waits
  // for the selection to retry rather than retrying on every drag frame.
  void _loadTransparentWhenRevealed() {
    if (_selectedType == ReceiveAddressType.transparent) return;
    if (!_qrPageController.position.haveDimensions) return;
    if (_qrPageController.page! <= ReceiveAddressType.shielded.index) return;
    if ((_transparentAddress ?? '').isNotEmpty) return;
    if (_transparentLoadingAccountUuid != null) return;
    if (_transparentErrorText != null) return;
    unawaited(_loadTransparentReceiveAddress());
  }

  // A drag already moves the pager; only the selection follows it.
  void _handleQrPageChanged(int page) {
    final type = ReceiveAddressType.values[page];
    if (_selectedType == type) return;
    _showAddressType(type);
  }

  void _showAddressType(ReceiveAddressType type) {
    setState(() => _selectedType = type);
    if (type == ReceiveAddressType.transparent) {
      unawaited(_loadTransparentReceiveAddress());
    }
  }

  String get _selectedAddress {
    return switch (_selectedType) {
      ReceiveAddressType.shielded => _shieldedAddress ?? '',
      ReceiveAddressType.transparent => _transparentReceiver,
    };
  }

  /// Opens the system share menu beside [anchor], the options button.
  Future<void> _shareSelectedAddress(BuildContext anchor) async {
    final address = _selectedAddress;
    if (address.isEmpty) return;
    final box = anchor.findRenderObject()! as RenderBox;
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: address,
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (e) {
      log('Receive: ERROR sharing address: $e');
      if (!mounted) return;
      showAppToast(
        context,
        context.l10n.receiveShareFailed,
        iconName: AppIcons.cancel,
        tone: AppToastTone.destructive,
      );
    }
  }

  /// Opens the request modal against the address currently on screen.
  ///
  /// The address is snapshotted here rather than read live: renewing the
  /// shielded address afterwards must not repoint a link already handed out,
  /// and switching tabs behind the modal must not silently change the pool
  /// the request is asking to be paid into.
  void _openRequest() {
    final address = _selectedAddress;
    if (address.isEmpty) return;
    _requestAmountController.clear();
    _requestMessageController.clear();
    setState(() {
      _requestDraft = ZecRequestDraft(address: address);
      _requestStep = RequestModalStep.compose;
      _requestResult = null;
      _requestMessageExpanded = false;
    });
  }

  void _closeRequest() {
    if (_requestDraft == null) return;
    setState(() {
      _requestDraft = null;
      _requestStep = RequestModalStep.compose;
      _requestResult = null;
      _requestMessageExpanded = false;
    });
  }

  /// Moves to the artefact step.
  ///
  /// Guarded on the same `isReady` the button is disabled by, so a stray
  /// programmatic call cannot land on a QR of the bare address.
  void _showRequestResult() {
    final draft = _requestDraft;
    if (draft == null) return;
    final result = draft.resolve(
      zecUsdUnitPrice: ref.read(zecLiveUsdUnitPriceProvider),
    );
    if (!result.isReady) return;
    setState(() {
      _requestResult = result;
      _requestStep = RequestModalStep.result;
    });
  }

  /// Returns to the form with the composed amount and message intact. The
  /// form is live again from here: the next Next takes a fresh snapshot.
  void _editRequestAgain() {
    if (_requestStep == RequestModalStep.compose) return;
    setState(() {
      _requestResult = null;
      _requestStep = RequestModalStep.compose;
      _requestResult = null;
    });
  }

  void _handleRequestAmountChanged(String value) {
    final draft = _requestDraft;
    if (draft == null) return;
    // Through the draft's own setter, not `copyWith`: in USD mode it also
    // records the ZEC the dollars currently mean, so a price that expires
    // before the user switches back does not take the amount with it.
    setState(
      () => _requestDraft = draft.withInput(
        value,
        zecUsdUnitPrice: ref.read(zecLiveUsdUnitPriceProvider),
      ),
    );
  }

  void _handleRequestMessageChanged(String value) {
    final draft = _requestDraft;
    if (draft == null) return;
    final next = draft.copyWith(message: value);
    // The draft drops the characters a ZIP-321 memo cannot carry. The field
    // keeps whatever was typed unless it is told, so write the result back:
    // the field, the byte counter and the link have to be the same string.
    final stripped = next.message ?? '';
    if (stripped != value) {
      final offset = _requestMessageController.selection.baseOffset;
      _requestMessageController.value = TextEditingValue(
        text: stripped,
        selection: TextSelection.collapsed(
          offset: offset < 0 || offset > stripped.length
              ? stripped.length
              : offset,
        ),
      );
    }
    setState(() => _requestDraft = next);
  }

  void _toggleRequestAmountUnit() {
    final draft = _requestDraft;
    if (draft == null) return;
    final next = draft.toggledUnit(
      zecUsdUnitPrice: ref.read(zecLiveUsdUnitPriceProvider),
    );
    if (next.inputIsUsd == draft.inputIsUsd) return;
    _requestAmountController.value = TextEditingValue(
      text: next.input,
      selection: TextSelection.collapsed(offset: next.input.length),
    );
    setState(() => _requestDraft = next);
  }

  void _expandRequestMessage() {
    if (_requestMessageExpanded) return;
    setState(() => _requestMessageExpanded = true);
  }

  /// Closes the memo editor, which is what its clear button says it does.
  ///
  /// The field's own clear already emptied the text and reported it through
  /// [_handleRequestMessageChanged]; the draft is cleared here as well so the
  /// collapse never leaves a message the prompt no longer shows.
  void _closeRequestMessage() {
    final draft = _requestDraft;
    _requestMessageController.clear();
    setState(() {
      _requestMessageExpanded = false;
      if (draft != null) {
        _requestDraft = draft.copyWith(clearMessage: true);
      }
    });
  }

  Future<void> _saveRequestQrImage(Uint8List png, String amountZec) async {
    try {
      final saved = await saveRequestQrPng(
        png: png,
        amountZec: amountZec,
        pickSaveLocation: ref.read(
          requestQrSaveLocationPickerProvider(context.l10n),
        ),
      );
      // Cancelling the save dialog is not an outcome worth a toast.
      if (saved == null) return;
      if (!mounted) return;
      showAppToast(context, context.l10n.receiveQrSaved(saved.folderName));
    } catch (e) {
      log('Receive: ERROR saving request QR image: $e');
      if (!mounted) return;
      _reportRequestQrSaveFailed();
    }
  }

  /// The one thing there is to say when the QR does not reach a file, whether
  /// the encode or the write is what failed.
  ///
  /// The exception stays in the log: a FileSystemException with a path and an
  /// errno pushes the one actionable sentence off the toast. Two lines need
  /// longer than the two-second default to read.
  void _reportRequestQrSaveFailed() {
    showAppToast(
      context,
      context.l10n.receiveQrSaveFailed,
      iconName: AppIcons.cancel,
      tone: AppToastTone.destructive,
      duration: const Duration(seconds: 4),
    );
  }

  void _showAddressInfo(ReceiveAddressType type) {
    setState(() {
      _infoDialogType = type;
      _infoDialogQuantumSafe =
          type == ReceiveAddressType.transparent && _usesQuantumSafe;
    });
  }

  void _dismissAddressInfo() {
    if (_infoDialogType == null) return;
    setState(() => _infoDialogType = null);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(accountProvider, (previous, next) {
      final nextUuid = next.value?.activeAccountUuid;
      if (nextUuid != _activeAccountUuid) {
        _verificationAddress = null;
        _helpSigner = null;
        _transparentKind = TransparentReceiveKind.quantumSafe;
        // The request modal covers only the trailing pane, so the sidebar's
        // account selector stays reachable behind it. A draft snapshotted
        // for the previous account would keep handing out that account's
        // address — on the QR, the copied link, the saved image — under the
        // new account's name. Close it rather than repoint it: the user
        // opened it for the account they were looking at.
        _closeRequest();
        unawaited(_loadAddresses());
      }
    });
    ref.listen(syncProvider, (previous, next) {
      final previousState = previous?.asData?.value;
      final nextState = next.asData?.value;
      if (previousState != null &&
          nextState != null &&
          _shouldRefreshTransparentAddressAfterSyncUpdate(
            previousState,
            nextState,
          )) {
        unawaited(_refreshTransparentReceiveAddressAfterSync());
      }
    });

    final supportsQuantumSafe = ref.watch(quantumSafeReceiveAvailableProvider);
    final account = ref.watch(accountProvider).value?.activeAccountUuid;
    final quantumAddress = supportsQuantumSafe && account != null
        ? ref.watch(bonsaiReceiveAddressProvider(account))
        : const AsyncValue<String>.loading();
    final activeAccount = ref.watch(accountProvider).value?.activeAccount;
    final hybridAddress =
        account != null && _selectedType == ReceiveAddressType.shielded
        ? ref.watch(hybridReceiveAddressProvider(account)).asData?.value
        : null;
    final prompt = HardwareReceivePrompt.resolve(
      ref,
      activeAccount,
      _usesQuantumSafe ? quantumAddress : null,
    );
    final quantumSafe = _usesQuantumSafe;
    // Retrying or showing the SDK text can't help: explain and offer Settings.
    final privateQueries =
        quantumSafe &&
        prompt == null &&
        isPrivateRetrievalRequired(quantumAddress.error);
    final isShielded = _selectedType == ReceiveAddressType.shielded;
    final transparentLoading = quantumSafe
        ? quantumAddress.isLoading && !quantumAddress.hasValue
        : _isLoadingTransparent ||
              (_transparentAddress == null && _transparentErrorText == null);
    final selectedErrorText = isShielded
        ? _errorText
        : quantumSafe
        ? (prompt == null && quantumAddress.hasError && !privateQueries
              ? context.l10n.receiveAddressLoadFailed
              : null)
        : _transparentErrorText;
    final infoDialogType = _infoDialogType;
    final zecUsdUnitPrice = ref.watch(zecLiveUsdUnitPriceProvider);
    final requestDraft = _requestDraft;
    final requestView = requestDraft?.resolve(zecUsdUnitPrice: zecUsdUnitPrice);
    // What the result step shows, copies and saves is the confirmed snapshot;
    // the compose step is the live draft.
    final shownRequest = _requestStep == RequestModalStep.result
        ? (_requestResult ?? requestView)
        : requestView;

    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Column(
              children: [
                const AppPaneToolbar(
                  leading: AppRouteBackLink(
                    key: ValueKey('receive_pane_back_button'),
                    minWidth: 60,
                  ),
                ),
                Expanded(
                  child: PostQuantumReceiveContent(
                    onScanVaultAccount: prompt?.needsVaultKey == true
                        ? () {
                            if (ref
                                    .read(accountProvider)
                                    .value
                                    ?.activeAccountUuid ==
                                account) {
                              context.push(kVaultQuantumSafeScanLocation);
                            }
                          }
                        : null,
                    type: _selectedType,
                    controller: _qrPageController,
                    onTypeChanged: _selectAddressType,
                    onPageChanged: _handleQrPageChanged,
                    shieldedAddress: _shieldedAddress ?? '',
                    transparentAddress: _transparentReceiver,
                    legacyTransparentAddress: _transparentAddress ?? '',
                    postQuantumAddress: quantumAddress.value ?? '',
                    loadingShielded: _isLoading,
                    loadingTransparent: transparentLoading,
                    quantumSafe: quantumSafe,
                    signer: activeAccount?.hardwareSignerKind,
                    renewing: _isRenewingShielded,
                    onRenew: _renewShieldedAddress,
                    accountName: activeAccount?.name ?? '',
                    pictureId: activeAccount?.profilePictureId,
                    transparentSelector: supportsQuantumSafe
                        ? TransparentReceiveSelector(
                            width: 232,
                            selected: _transparentKind,
                            onChanged: (kind) =>
                                setState(() => _transparentKind = kind),
                          )
                        : null,
                    hardwarePrompt: prompt,
                    onPrivateQueriesSettings: privateQueries
                        ? () => openSettingsAt(
                            context,
                            ref,
                            SettingsFocus.privateQueries,
                          )
                        : null,
                    onKeyHelp: (signer) => setState(() => _helpSigner = signer),
                    errorText: selectedErrorText,
                    errorDetails: isShielded
                        ? _errorDetails
                        : quantumSafe
                        ? prompt == null && !privateQueries
                              ? quantumAddress.error?.toString()
                              : null
                        : _transparentErrorDetails,
                    onCopy: () => _copyAddress(_selectedAddress),
                    onVerifyPq:
                        hybridAddress != null &&
                            activeAccount?.isVaultSigner == true
                        ? () => setState(
                            () => _verificationAddress = hybridAddress,
                          )
                        : null,
                    onCopyPq: hybridAddress == null || account == null
                        ? null
                        : () => _copyHybridAddress(account, hybridAddress),
                    // Linux has no system share menu; share_plus would open a
                    // mail draft there.
                    onShare: defaultTargetPlatform == TargetPlatform.linux
                        ? null
                        : _shareSelectedAddress,
                    onRequest: _openRequest,
                    onAbout: () => !isShielded && quantumSafe
                        ? unawaited(context.push(kQuantumSafeHowItWorksRoute))
                        : _showAddressInfo(_selectedType),
                  ),
                ),
              ],
            ),
            if (requestDraft != null && requestView != null)
              RequestAmountSurface(
                key: const ValueKey('receive_request_modal'),
                // The receive pane stays visible under the scrim: the request
                // is composed on top of the address it pays to, not on a
                // screen that replaced it.
                background: const SizedBox.expand(),
                request: shownRequest!,
                step: _requestStep,
                messageExpanded: _requestMessageExpanded,
                amountController: _requestAmountController,
                messageController: _requestMessageController,
                onClose: _closeRequest,
                onNext: _showRequestResult,
                onBack: _editRequestAgain,
                onAmountChanged: _handleRequestAmountChanged,
                onMessageChanged: _handleRequestMessageChanged,
                onCloseMessage: _closeRequestMessage,
                onToggleAmountUnit: requestDraft.canToggleUnit(zecUsdUnitPrice)
                    ? _toggleRequestAmountUnit
                    : null,
                onAddMessage: _expandRequestMessage,
                onCopyLink: () {
                  final uri = shownRequest.requestUri;
                  if (uri == null) return;
                  copyTextWithToast(
                    context,
                    text: uri,
                    toastMessage: context.l10n.receiveRequestLinkCopied,
                  );
                },
                onSaveQrImage: (png) =>
                    _saveRequestQrImage(png, shownRequest.amountZec),
                onSaveQrImageError: _reportRequestQrSaveFailed,
              ),
            if (hybridAddress != null &&
                _verificationAddress == hybridAddress &&
                activeAccount?.isVaultSigner == true)
              AppPaneModalOverlay(
                onDismiss: _closeVerification,
                child: VaultHybridAddressQr(
                  address: hybridAddress,
                  onClose: _closeVerification,
                ),
              ),
            if (_helpSigner case final signer?)
              AppPaneModalOverlay(
                onDismiss: _closeKeyHelp,
                child: ReceiveKeyGuide(signer: signer, onClose: _closeKeyHelp),
              ),
            if (infoDialogType != null)
              AppPaneModalOverlay(
                onDismiss: _dismissAddressInfo,
                child: _ReceiveInfoDialog(
                  type: infoDialogType,
                  quantumSafe: _infoDialogQuantumSafe,
                  onClose: _dismissAddressInfo,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ReceiveInfoDialog extends StatelessWidget {
  const _ReceiveInfoDialog({
    required this.type,
    required this.onClose,
    this.quantumSafe = false,
  });

  final ReceiveAddressType type;
  final bool quantumSafe;
  final VoidCallback onClose;

  bool get _isShielded => type == ReceiveAddressType.shielded;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (quantumSafe) {
      return Container(
        key: const ValueKey('receive_quantum_safe_info_modal'),
        width: 312,
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.background.ground,
          borderRadius: BorderRadius.circular(AppRadii.large),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.receiveBonsaiTransparent,
              style: AppTypography.bodyLarge.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.s),
            Text(
              context.l10n.quantumVaultReceiveNote,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.secondary,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              onPressed: onClose,
              expand: true,
              variant: AppButtonVariant.secondary,
              child: Text(context.l10n.commonClose),
            ),
          ],
        ),
      );
    }
    final title = receiveAddressInfoTitle(context.l10n, type);
    final subtitle = receiveAddressInfoSubtitle(context.l10n, type);
    // Copy and icons come from the shared explainer content; the fixed
    // row heights are desktop-dialog layout.
    final infoItems = receiveAddressInfoItems(
      context.l10n,
      type,
      touchUi: false,
    );
    final heights = _isShielded
        ? const [63.0, 63.0, 63.0]
        : const [42.0, 84.0, 105.0, 105.0];
    final items = [
      for (var i = 0; i < infoItems.length; i++)
        _InfoItemData(
          iconName: infoItems[i].iconName,
          height: heights[i],
          text: infoItems[i].text,
        ),
    ];

    return Container(
      key: ValueKey(
        _isShielded
            ? 'receive_shielded_info_modal'
            : 'receive_transparent_info_modal',
      ),
      width: 312,
      height: _isShielded ? 382 : 516,
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
      decoration: BoxDecoration(
        color: colors.background.ground,
        borderRadius: BorderRadius.circular(AppRadii.large),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 280,
            height: 45,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodyLarge.copyWith(
                    color: colors.text.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodyMedium.copyWith(
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            width: 280,
            height: _isShielded ? 205 : 360,
            child: Column(
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  _InfoItem(data: items[i]),
                  if (i != items.length - 1)
                    const SizedBox(height: AppSpacing.xs),
                ],
              ],
            ),
          ),
          const Spacer(),
          SizedBox(
            width: 280,
            height: 36,
            child: AppButton(
              onPressed: onClose,
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.medium,
              height: 36,
              minWidth: 280,
              child: Text(context.l10n.commonClose),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoItemData {
  const _InfoItemData({
    required this.iconName,
    required this.height,
    required this.text,
  });

  final String iconName;
  final double height;
  final String text;
}

class _InfoItem extends StatelessWidget {
  const _InfoItem({required this.data});

  final _InfoItemData data;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: data.height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 24,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: AppIcon(
                data.iconName,
                size: AppIconSize.medium,
                color: colors.icon.accent,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.s),
          Expanded(
            child: Text(
              data.text,
              maxLines: (data.height / 21).floor(),
              overflow: TextOverflow.ellipsis,
              style: AppTypography.bodyMedium.copyWith(
                color: colors.text.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
