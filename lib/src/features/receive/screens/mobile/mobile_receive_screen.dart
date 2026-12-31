import '../../../onboarding/vault/vault_account_scan_screen.dart'
    show kVaultQuantumSafeScanLocation;
import 'dart:async';

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

import '../../../../../main.dart' show log;
import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/config/network_config.dart'
    show kZcashDefaultCurrencyTicker;
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/receive_address_provider.dart';
import '../../../../providers/sync_provider.dart';
import '../../../quantum_safe/private_retrieval.dart';
import '../../../quantum_safe/quantum_safe_navigation.dart';
import '../../../settings/settings_focus.dart';
import '../../widgets/mobile/receive_address_actions_sheet.dart';
import '../../widgets/mobile/receive_address_info_sheet.dart';
import '../../widgets/hardware_receive_prompt.dart';
import '../../widgets/receive_key_help.dart';
import '../../widgets/vault_hybrid_address_qr.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../widgets/post_quantum_receive_content.dart';
import '../../widgets/receive_address_widgets.dart';
import '../../widgets/receive_qr_card.dart';
import '../../widgets/receive_selection_motion.dart';
import '../../widgets/transparent_receive_selector.dart';
import 'mobile_receive_request_screen.dart';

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

/// Mobile receive screen — Figma `Receive` (4514:110524): pool tabs,
/// QR with the renew control on its bottom edge, compact address line,
/// and share/copy actions, composed from the shared receive widgets.
class MobileReceiveScreen extends ConsumerStatefulWidget {
  /// Route-local cap; the shell still limits ordinary mobile pages to 440.
  static const maximumWideWidth = 640.0;

  const MobileReceiveScreen({
    this.initialType = ReceiveAddressType.shielded,
    this.initialTransparentKind = TransparentReceiveKind.quantumSafe,
    super.key,
  });

  final ReceiveAddressType initialType;
  final TransparentReceiveKind initialTransparentKind;

  @override
  ConsumerState<MobileReceiveScreen> createState() =>
      _MobileReceiveScreenState();
}

class _MobileReceiveScreenState extends ConsumerState<MobileReceiveScreen> {
  late ReceiveAddressType _selectedType;
  late final PageController _pageController;
  // Keep the pager and its QR bitmaps mounted when it moves between columns.
  String? _shieldedAddress;
  String? _transparentAddress;
  bool _renewing = false;
  String? _activeAccountUuid;
  int _addressGeneration = 0;
  TransparentReceiveKind _transparentKind = TransparentReceiveKind.quantumSafe;
  bool get _supportsQuantumSafe =>
      ref.read(quantumSafeReceiveAvailableProvider);
  bool get _usesQuantumSafe =>
      _supportsQuantumSafe &&
      _transparentKind == TransparentReceiveKind.quantumSafe;
  AsyncValue<String> get _quantumAddress {
    final account = ref.read(accountProvider).value?.activeAccountUuid;
    return _usesQuantumSafe && account != null
        ? ref.read(bonsaiReceiveAddressProvider(account))
        : const AsyncLoading();
  }

  String get _transparentReceiver => _usesQuantumSafe
      ? _quantumAddress.value ?? ''
      : _transparentAddress ?? '';
  bool get _quantumLoading =>
      _usesQuantumSafe &&
      _quantumAddress.isLoading &&
      !_quantumAddress.hasValue;

  @override
  void initState() {
    super.initState();
    _selectedType = widget.initialType;
    _transparentKind = widget.initialTransparentKind;
    _pageController = PageController(initialPage: _selectedType.index);
    unawaited(_loadAddresses());
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _loadAddresses() async {
    final accountState = ref.read(accountProvider).value;
    final accountUuid = accountState?.activeAccountUuid;
    final generation = ++_addressGeneration;
    _activeAccountUuid = accountUuid;
    setState(() {
      _renewing = false;
      _shieldedAddress = accountState?.activeAddress;
      _transparentAddress = accountUuid == null
          ? null
          : ref
                .read(receiveAddressServiceProvider)
                .getCachedTransparentAddress(accountUuid);
    });
    bool current() =>
        mounted &&
        generation == _addressGeneration &&
        ref.read(accountProvider).value?.activeAccountUuid == accountUuid;
    if (accountUuid == null) {
      if (!current()) return;
      setState(() {
        _shieldedAddress = '';
        _transparentAddress = '';
      });
      return;
    }

    final service = ref.read(receiveAddressServiceProvider);
    Future<void> preloadTransparent() async {
      try {
        final transparent = await service.loadTransparentReceiveAddress(
          accountUuid: accountUuid,
        );
        if (!current()) return;
        setState(() => _transparentAddress = transparent);
      } catch (e) {
        log('MobileReceive: ERROR loading transparent address: $e');
        if (!current()) return;
        setState(() => _transparentAddress ??= '');
      }
    }

    // A slow Shielded read must not delay the public address prefetch.
    unawaited(preloadTransparent());
    try {
      final shielded = await service.loadShieldedAddress(
        accountUuid: accountUuid,
        currentShieldedAddress: accountState?.activeAddress,
      );
      if (!current()) return;
      setState(() => _shieldedAddress = shielded);
    } catch (e) {
      log('MobileReceive: ERROR loading shielded address: $e');
      if (!current()) return;
      setState(() => _shieldedAddress ??= '');
    }
  }

  Future<void> _refreshTransparentReceiveAddressAfterSync() async {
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
      if (_transparentAddress == address) return;

      setState(() => _transparentAddress = address);
    } catch (e) {
      log('MobileReceive: ERROR refreshing transparent address after sync: $e');
    }
  }

  String get _selectedAddress => switch (_selectedType) {
    ReceiveAddressType.shielded => _shieldedAddress ?? '',
    ReceiveAddressType.transparent => _transparentReceiver,
  };

  bool get _isShielded => _selectedType == ReceiveAddressType.shielded;

  void _selectType(ReceiveAddressType type) {
    if (_selectedType == type) return;
    setState(() => _selectedType = type);
    if (!_pageController.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(type.index);
    } else {
      unawaited(
        _pageController.animateToPage(
          type.index,
          duration: ReceiveSelectionMotion.duration,
          curve: ReceiveSelectionMotion.curve,
        ),
      );
    }
  }

  void _handlePageChanged(int page) {
    final type = ReceiveAddressType.values[page];
    if (_selectedType == type) return;
    // A swipe switches the pool without the tabs, so it ticks here; a tap
    // already ticked in the tabs and set the type before the pager moved.
    unawaited(AppHaptics.selection());
    setState(() => _selectedType = type);
  }

  Future<void> _renewShieldedAddress() async {
    if (_renewing) return;
    final accountUuid = ref.read(accountProvider).value?.activeAccountUuid;
    if (accountUuid == null) return;
    final generation = _addressGeneration;
    bool current() =>
        mounted &&
        generation == _addressGeneration &&
        ref.read(accountProvider).value?.activeAccountUuid == accountUuid;
    setState(() => _renewing = true);
    try {
      final address = await ref
          .read(receiveAddressServiceProvider)
          .renewShieldedAddress(accountUuid: accountUuid);
      if (!current()) return;
      setState(() => _shieldedAddress = address);
    } catch (e) {
      log('MobileReceive: ERROR renewing shielded address: $e');
      if (!mounted || !current()) return;
      showAppToast(context, context.l10n.receiveRenewAddressError);
    } finally {
      if (current()) setState(() => _renewing = false);
    }
  }

  Future<void> _copyAddress([String? overrideAddress]) async {
    final address = overrideAddress ?? _selectedAddress;
    if (address.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: address));
    unawaited(AppHaptics.copy());
    if (!mounted) return;
    showAppToast(context, context.l10n.commonAddressCopied);
  }

  Future<void> _openOptions(BuildContext anchor, String? hybridAddress) async {
    final address = _selectedAddress;
    if (address.isEmpty) return;
    final account = _activeAccountUuid;
    if (account == null) return;
    final type = _selectedType;
    final pq = !_isShielded && _usesQuantumSafe;
    final action = await showReceiveAddressActions(
      context,
      type: type,
      quantumSafe: pq,
      canCopyPq: hybridAddress != null,
      canVerifyPq:
          hybridAddress != null &&
          ref.read(accountProvider).value?.activeAccount?.isVaultSigner == true,
    );
    if (!mounted ||
        action == null ||
        account != _activeAccountUuid ||
        type != _selectedType ||
        address != _selectedAddress) {
      return;
    }
    switch (action) {
      case ReceiveAddressAction.verifyPq:
        if (hybridAddress == null ||
            ref.read(hybridReceiveAddressProvider(account)).asData?.value !=
                hybridAddress) {
          return;
        }
        await showAppMobileSheet<void>(
          context: context,
          builder: (sheet) => Consumer(
            builder: (context, ref, _) {
              final owner = ref.watch(accountProvider).value?.activeAccount;
              if (owner?.uuid != account ||
                  owner?.isVaultSigner != true ||
                  ref
                          .watch(hybridReceiveAddressProvider(account))
                          .asData
                          ?.value !=
                      hybridAddress) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (sheet.mounted &&
                      ModalRoute.of(sheet)?.isCurrent == true) {
                    Navigator.of(sheet).pop();
                  }
                });
                return const SizedBox.shrink();
              }
              return VaultHybridAddressQr(
                address: hybridAddress,
                onClose: () => Navigator.of(sheet).pop(),
              );
            },
          ),
        );
      case ReceiveAddressAction.copyPq:
        if (hybridAddress != null &&
            ref.read(hybridReceiveAddressProvider(account)).asData?.value ==
                hybridAddress) {
          await _copyAddress(hybridAddress);
        }
      case ReceiveAddressAction.share:
        if (!anchor.mounted) return;
        final box = anchor.findRenderObject() as RenderBox;
        try {
          await SharePlus.instance.share(
            ShareParams(
              text: address,
              sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
            ),
          );
        } catch (_) {
          if (mounted) showAppToast(context, context.l10n.receiveShareFailed);
        }
      case ReceiveAddressAction.request:
        await openReceiveRequest(context, (
          accountUuid: account,
          address: address,
        ));
      case ReceiveAddressAction.about:
        _showAbout();
    }
  }

  void _showAbout() {
    if (!_isShielded && _usesQuantumSafe) {
      unawaited(context.push(kQuantumSafeHowItWorksRoute));
    } else {
      unawaited(showReceiveAddressInfoSheet(context, _selectedType));
    }
  }

  @override
  Widget build(BuildContext context) {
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

    ref.listen(accountProvider, (_, next) {
      if (next.value?.activeAccountUuid != _activeAccountUuid) {
        _transparentKind = TransparentReceiveKind.quantumSafe;
        unawaited(_loadAddresses());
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
    // Retrying or showing the SDK text can't help: explain and offer Settings.
    final privateQueries =
        _usesQuantumSafe &&
        prompt == null &&
        isPrivateRetrievalRequired(quantumAddress.error);
    final showQuantumError =
        !_isShielded &&
        _usesQuantumSafe &&
        quantumAddress.hasError &&
        prompt == null &&
        !privateQueries;
    final router = GoRouter.maybeOf(context);
    final route = ModalRoute.of(context);
    final canPop = route == null || !route.isFirst;
    return PopScope(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && mounted) router?.go('/home');
      },
      child: Scaffold(
        backgroundColor: context.colors.background.window,
        body: AppToastHost(
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, box) {
                // Let short landscape windows scroll the nav away to expose the
                // full QR and its background, including on foldable panes.
                final scrollNav =
                    box.maxHeight <
                    kMobileTopNavHeight +
                        ReceiveQrCard.stageHeight(context, supportsQuantumSafe);
                final nav = MobileTopNav.back(
                  title: context.l10n.receiveTitle(kZcashDefaultCurrencyTicker),
                  onBack: () {
                    final r = GoRouter.maybeOf(context);
                    if (r == null) return;
                    if (r.canPop()) {
                      r.pop();
                    } else {
                      r.go('/home');
                    }
                  },
                );
                return Column(
                  children: [
                    if (!scrollNav) nav,
                    Expanded(
                      child: PostQuantumReceiveContent(
                        onScanVaultAccount: prompt?.needsVaultKey == true
                            ? () => context.push(kVaultQuantumSafeScanLocation)
                            : null,
                        scrollingHeader: scrollNav ? nav : null,
                        type: _selectedType,
                        controller: _pageController,
                        onTypeChanged: _selectType,
                        onPageChanged: _handlePageChanged,
                        shieldedAddress: _shieldedAddress ?? '',
                        transparentAddress: _transparentReceiver,
                        legacyTransparentAddress: _transparentAddress ?? '',
                        postQuantumAddress: quantumAddress.value ?? '',
                        loadingShielded: _shieldedAddress == null,
                        loadingTransparent: _usesQuantumSafe
                            ? _quantumLoading
                            : _transparentAddress == null,
                        accountName: activeAccount?.name ?? '',
                        pictureId: activeAccount?.profilePictureId,
                        signer: activeAccount?.hardwareSignerKind,
                        quantumSafe: _usesQuantumSafe,
                        transparentSelector: supportsQuantumSafe
                            ? TransparentReceiveSelector(
                                width: 280,
                                selected: _transparentKind,
                                onChanged: (kind) =>
                                    setState(() => _transparentKind = kind),
                              )
                            : null,
                        renewing: _renewing,
                        onRenew: () => unawaited(_renewShieldedAddress()),
                        hardwarePrompt: prompt,
                        onPrivateQueriesSettings: privateQueries
                            ? () => openSettingsAt(
                                context,
                                ref,
                                SettingsFocus.privateQueries,
                              )
                            : null,
                        onKeyHelp: (signer) => unawaited(
                          showMobileReceiveKeyHelp(context, signer),
                        ),
                        errorDetails: showQuantumError
                            ? quantumAddress.error?.toString()
                            : null,
                        onRetry: showQuantumError && account != null
                            ? () => ref.invalidate(
                                bonsaiReceiveAddressProvider(account),
                              )
                            : null,
                        onCopy: () => unawaited(_copyAddress()),
                        onMobileOptions: (anchor) =>
                            _openOptions(anchor, hybridAddress),
                        onAbout: _showAbout,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
