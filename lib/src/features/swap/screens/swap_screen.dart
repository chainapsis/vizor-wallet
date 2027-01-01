import '../../../core/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../send/models/send_funding.dart';
import '../../send/widgets/spendable_wait_breakdown.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../address_book/contact_label_generator.dart';
import '../../address_book/models/address_book_contact.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../address_book/widgets/address_book_contact_picker_modal.dart';
import '../../settings/widgets/wallet_pir_server_popup.dart';
import '../models/swap_activity_status_mapper.dart';
import '../models/swap_models.dart';
import '../models/swap_address_book_helpers.dart';
import '../providers/swap_state_provider.dart';
import '../providers/swap_address_wait_provider.dart';
import '../providers/swap_funding_balance_provider.dart';
import '../providers/swap_zec_staging_address_service.dart';
import '../../address_scan/widgets/address_qr_scan_modal.dart';
import '../../address_scan/widgets/address_scan_resolver.dart';
import '../widgets/swap_address_edit_modal.dart';
import '../widgets/swap_asset_selector_modal.dart';
import '../widgets/swap_composer_panel.dart';
import '../widgets/swap_confidential_ui.dart';
import '../widgets/swap_near_intents_attribution.dart';
import '../widgets/swap_slippage_modal.dart';
import '../widgets/near_intents_service_notice_host.dart';

class SwapScreen extends ConsumerStatefulWidget {
  const SwapScreen({super.key});

  @override
  ConsumerState<SwapScreen> createState() => _SwapScreenState();
}

enum _SwapModalSurface {
  assetSelector,
  addressEditor,
  addressScanner,
  contactPicker,
  slippageSettings,
}

class _SwapScreenState extends ConsumerState<SwapScreen> {
  late final ScrollController _scrollController;
  late final FocusNode _shortcutFocusNode;
  final _toastOverlayContextKey = GlobalKey(
    debugLabel: 'swap_toast_overlay_context',
  );
  _SwapModalSurface? _swapModal;
  final _confidentialReveal = SwapConfidentialRevealCounter();

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _shortcutFocusNode = FocusNode(debugLabel: 'SwapScreenShortcuts');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(swapStateProvider.notifier).prepareSwapComposer();
      _shortcutFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _shortcutFocusNode.dispose();
    super.dispose();
  }

  void _openAssetSelector() {
    setState(() => _swapModal = _SwapModalSurface.assetSelector);
  }

  void _openAddressEditor() {
    setState(() => _swapModal = _SwapModalSurface.addressEditor);
  }

  void _openAddressScanner() {
    setState(() => _swapModal = _SwapModalSurface.addressScanner);
  }

  void _openAddressContactPicker() {
    setState(() => _swapModal = _SwapModalSurface.contactPicker);
  }

  void _openSlippageSettings() {
    setState(() => _swapModal = _SwapModalSurface.slippageSettings);
  }

  void _closeSwapModal() {
    if (_swapModal == null) return;
    final settingsClosed = _swapModal == _SwapModalSurface.slippageSettings;
    setState(() {
      _swapModal = null;
      if (settingsClosed) {
        _confidentialReveal.settingsClosed(
          confidential: ref.read(swapStateProvider).confidential,
        );
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _shortcutFocusNode.requestFocus();
    });
  }

  void _selectAddressBookContact(AddressBookContact contact) {
    ref
        .read(swapStateProvider.notifier)
        .selectDestinationContact(
          address: contact.address,
          contactId: contact.id,
        );
    _closeSwapModal();
  }

  Future<void> _rememberSwapAddress(String value, SwapState swapState) async {
    final address = value.trim();
    if (address.isEmpty) return;
    // Still prefixed means the asset switch is waiting on the live asset list,
    // so the chain to save it under isn't known yet.
    if (detectSwapPrefixedAddress(address) != null) return;
    final network = addressBookNetworkForSwapDestination(swapState);
    if (network == null) return;

    try {
      final current =
          ref.read(addressBookProvider).asData?.value ??
          await ref.read(addressBookProvider.future);
      if (current == null) return;
      final normalizedAddress = address.toLowerCase();
      final alreadySaved = current.contacts.any(
        (contact) =>
            contact.network == network &&
            contact.address.trim().toLowerCase() == normalizedAddress,
      );
      if (alreadySaved) {
        // Don't create a duplicate, but tell the user why nothing was saved —
        // otherwise the chosen label/avatar would vanish with no feedback.
        final toastContext = _toastOverlayContextKey.currentContext;
        if (toastContext != null && toastContext.mounted) {
          showAppToast(toastContext, toastContext.l10n.swapContactAlreadySaved);
        }
        return;
      }

      // Remembered addresses are saved hands-free: a persona name from the
      // app's keep-themed pool (deduped against existing labels) and a
      // random avatar stand in for the removed label/picture form.
      await ref
          .read(addressBookProvider.notifier)
          .addContact(
            label: generateContactLabel(
              existingLabels: [
                for (final contact in current.contacts) contact.label,
              ],
            ),
            network: network,
            address: address,
            profilePictureId: randomContactProfilePictureId(),
          );
    } catch (_) {
      // Saving a convenience contact must not block the swap form update.
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(
      accountProvider.select((value) => value.value?.activeAccountUuid),
      (previous, next) {
        if (previous == next || !mounted) return;
        setState(() => _swapModal = null);
      },
    );
    ref.listen(swapStateProvider.select((state) => state.confidential), (
      previous,
      next,
    ) {
      if (previous == null || previous == next) return;
      final settingsOpen = _swapModal == _SwapModalSurface.slippageSettings;
      // Only the settings turn the route off on purpose. Leaving the
      // surface, switching accounts or Swap/Pay sessions, or retrying a
      // standard swap turns it off quietly.
      if (!next && !settingsOpen) return;
      final changed = _confidentialReveal.changed(
        confidential: next,
        settingsOpen: settingsOpen,
      );
      if (changed) setState(() {});
    });
    final swapState = ref.watch(swapStateProvider);
    final swapNotifier = ref.read(swapStateProvider.notifier);
    final oneTimeZecAddress = ref.watch(swapUsesOneTimeAddressProvider);
    final addressWait = ref.watch(
      swapAddressWaitProvider(swapState.direction.sendsZec),
    );
    final activeAccountUuid = ref.watch(
      accountProvider.select((value) => value.value?.activeAccountUuid),
    );
    final funding = ref.watch(
      swapFundingBalanceProvider((
        accountUuid: activeAccountUuid,
        oneTimeRefund: oneTimeZecAddress && swapState.direction.sendsZec,
      )),
    );
    final zecSpendable = funding.spendable;
    final wait = swapState.direction.sendsZec
        ? FundingWait.watch(
            ref,
            activeAccountUuid,
            zecSpendable,
            funding: oneTimeZecAddress
                ? SendFunding.ironwood
                : SendFunding.shielded,
          )
        : null;
    final waitLabel = _reviewAmountExceedsAvailableZec(swapState, zecSpendable)
        ? wait?.label(context, parseZecAmount(swapState.amountText.trim()))
        : null;
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final zecAvailableText = hideAmountIfPrivacyMode(
      ZecAmount.fromZatoshi(
        zecSpendable,
      ).pretty(denomStyle: ZecDenomStyle.upper).toString(),
      privacyModeEnabled: privacyModeEnabled,
    );
    final balanceMessage = waitLabel != null
        ? null
        : swapIronwoodOnlyShortfallMessage(
            context.l10n,
            funding,
            (available) =>
                _reviewAmountExceedsAvailableZec(swapState, available),
            payment: false,
            privacyModeEnabled: privacyModeEnabled,
          );
    void openReview() {
      unawaited(() async {
        await swapNotifier.showReview();
        if (!context.mounted) return;
        final next = ref.read(swapStateProvider);
        if (next.reviewVisible &&
            next.reviewQuote != null &&
            next.reviewAddressPlan != null) {
          await context.push('/swap/review');
        }
      }());
    }

    void getConfidentialQuote() {
      swapNotifier.selectConfidential(true);
      openReview();
    }

    void refreshStatus() {
      final selected = ref.read(swapStateProvider).selectedIntentOrNull;
      if (selected == null || !canRefreshSwapIntentStatus(selected.status)) {
        return;
      }
      unawaited(swapNotifier.refreshSelectedIntentStatus());
    }

    KeyEventResult handleShortcut(FocusNode node, KeyEvent event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      final keyboard = HardwareKeyboard.instance;
      final commandPressed =
          keyboard.isMetaPressed || keyboard.isControlPressed;
      if (!commandPressed) return KeyEventResult.ignored;

      if (event.logicalKey == LogicalKeyboardKey.digit1) {
        context.go('/swap');
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.digit2) {
        context.go('/activity');
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyR) {
        refreshStatus();
        return KeyEventResult.handled;
      }

      return KeyEventResult.ignored;
    }

    return Focus(
      focusNode: _shortcutFocusNode,
      autofocus: true,
      onKeyEvent: handleShortcut,
      child: AppDesktopShell(
        sidebar: const AppMainSidebar(),
        pane: AppDesktopPane(
          padding: EdgeInsets.zero,
          child: NearIntentsServiceNoticeHost(
            direction: swapState.direction,
            externalAsset: swapState.externalAsset,
            blocked: _swapModal != null,
            child: Stack(
              children: [
                AppPaneScrollScaffold(
                  controller: _scrollController,
                  toolbar: const AppPaneToolbar(backLinkMinWidth: 60),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final panel = SwapComposerPanel(
                        confidentialReveal: _confidentialReveal.value,
                        state: swapState,
                        onAmountChanged: swapNotifier.updateAmount,
                        onAmountFiatChanged: swapNotifier.updateAmountFiat,
                        onReceiveAmountChanged:
                            swapNotifier.updateReceiveAmount,
                        onReceiveAmountFiatChanged:
                            swapNotifier.updateReceiveAmountFiat,
                        onToggleFiatInputMode: swapNotifier.toggleFiatInputMode,
                        onToggleDirection: swapNotifier.toggleDirection,
                        onOpenExternalAssetPicker: _openAssetSelector,
                        onOpenDestinationAddress: _openAddressEditor,
                        assetSelectorOpen:
                            _swapModal == _SwapModalSurface.assetSelector,
                        onOpenSlippageSettings: _openSlippageSettings,
                        slippageSettingsOpen:
                            _swapModal == _SwapModalSurface.slippageSettings,
                        onUseMaxZecAmount: swapNotifier.useMaxZecAmount,
                        zecAvailableText: zecAvailableText,
                        zecAvailableZatoshi: zecSpendable,
                        waitDetails: wait?.details,
                        waitingForFunds: waitLabel != null,
                        balanceMessage: balanceMessage,
                        onViewSwaps: () => context.go('/activity'),
                        destinationContactName: swapDestinationContactFor(
                          swapState,
                          ref.watch(addressBookProvider).value?.contacts ??
                              const [],
                        )?.label,
                        oneTimeZecAddress: oneTimeZecAddress,
                        preparingOneTimeAddress:
                            addressWait == SwapAddressWait.preparing,
                      );
                      // Figma container (420×656, 16px vertical padding): the
                      // title is pinned under the toolbar, the attribution and
                      // CTA are pinned at the bottom, and the swap section
                      // flexes to center the widget between them. Pinning only
                      // engages when the pane offers the design height;
                      // shorter panes pack the column and scroll instead.
                      final pinned =
                          constraints.minHeight >= _swapBodyPinnedMinHeight;
                      final column = Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const _SwapPageTitle(),
                          const SizedBox(height: AppSpacing.md),
                          if (pinned)
                            Expanded(child: Center(child: panel))
                          else
                            panel,
                          const SizedBox(height: AppSpacing.md),
                          const _SwapAttributionSlot(),
                          const SizedBox(height: AppSpacing.md),
                          _SwapReviewFooter(
                            state: swapState,
                            addressWait: addressWait,
                            zecAvailableZatoshi: zecSpendable,
                            waitLabel: waitLabel,
                            onOpenDestinationAddress: _openAddressEditor,
                            onReviewQuote: openReview,
                            onGetConfidentialQuote: getConfidentialQuote,
                            onRetryPricing: swapNotifier.retryPricing,
                          ),
                        ],
                      );
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.s,
                            ),
                            child: pinned
                                ? SizedBox(
                                    height: constraints.minHeight,
                                    child: column,
                                  )
                                : column,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                if (_swapModal != null)
                  AppPaneModalOverlay(
                    onDismiss: _closeSwapModal,
                    child: Material(
                      type: MaterialType.transparency,
                      child: switch (_swapModal!) {
                        _SwapModalSurface.assetSelector =>
                          SwapAssetSelectorModal(
                            assets: swapState.supportedExternalAssets,
                            selected: swapState.externalAsset,
                            onSelected: (asset) {
                              swapNotifier.selectExternalAsset(asset);
                              _closeSwapModal();
                            },
                          ),
                        _SwapModalSurface.addressEditor => SwapAddressEditModal(
                          state: swapState,
                          contacts:
                              ref.watch(addressBookProvider).value?.contacts ??
                              const [],
                          onSubmitted: (value, remember) {
                            // A chain-prefixed address (e.g. `usdttron:...`)
                            // can switch the resolved asset/chain, so update
                            // the destination first and remember against the
                            // resolved state, not the pre-switch chain.
                            swapNotifier.updateDestination(value);
                            if (remember) {
                              final resolvedState = ref.read(swapStateProvider);
                              unawaited(
                                _rememberSwapAddress(
                                  resolvedState.destinationText,
                                  resolvedState,
                                ),
                              );
                            }
                            _closeSwapModal();
                          },
                          onScan: _openAddressScanner,
                          onOpenContacts: _openAddressContactPicker,
                          onCancel: _closeSwapModal,
                        ),
                        _SwapModalSurface.addressScanner => AddressQrScanModal(
                          resolve: addressScanResolver(
                            context.l10n,
                            network: AddressBookNetwork.tryFromChainTicker(
                              swapState.externalAsset.chainTicker,
                            ),
                            acceptChainPrefix: true,
                          ),
                          onAddressScanned: (value) {
                            swapNotifier.updateDestination(value);
                            _closeSwapModal();
                          },
                          onCancel: _closeSwapModal,
                        ),
                        _SwapModalSurface.contactPicker =>
                          AddressBookContactPickerModal(
                            title: swapContactPickerTitle(
                              context.l10n,
                              swapState,
                            ),
                            networks: swapContactPickerNetworks(swapState),
                            emptyTitle: swapContactPickerEmptyTitle(
                              context.l10n,
                              swapState,
                            ),
                            onSelected: _selectAddressBookContact,
                            onCancel: _openAddressEditor,
                          ),
                        _SwapModalSurface.slippageSettings => SwapSlippageModal(
                          slippageBps: swapState.slippageBps,
                          confidential: swapState.confidential,
                          onSubmitted: (slippageBps, confidential) {
                            swapNotifier.updateQuoteSettings(
                              slippageBps: slippageBps,
                              confidential: confidential,
                            );
                            _closeSwapModal();
                          },
                          onCancel: _closeSwapModal,
                        ),
                      },
                    ),
                  ),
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
          ),
        ),
      ),
    );
  }
}

/// Design pane height (Figma content area 656 minus 16px vertical padding)
/// at which the pinned title/footer layout engages.
const double _swapBodyPinnedMinHeight = 624;

/// Figma '_Swap near Logo' slot: a 32dp-high box with the lockup centered.
class _SwapAttributionSlot extends StatelessWidget {
  const _SwapAttributionSlot();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 32,
      child: Center(child: SwapNearIntentsAttribution(centered: true)),
    );
  }
}

class _SwapPageTitle extends StatelessWidget {
  const _SwapPageTitle();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Text(
      context.l10n.swapPageTitle,
      key: const ValueKey('swap_page_title'),
      textAlign: TextAlign.center,
      style: appSerifDisplayStyle(color: colors.text.accent),
    );
  }
}

class _SwapReviewFooter extends StatelessWidget {
  const _SwapReviewFooter({
    required this.state,
    required this.addressWait,
    required this.zecAvailableZatoshi,
    required this.waitLabel,
    required this.onOpenDestinationAddress,
    required this.onReviewQuote,
    required this.onGetConfidentialQuote,
    required this.onRetryPricing,
  });

  final SwapState state;
  final SwapAddressWait? addressWait;
  final BigInt zecAvailableZatoshi;
  final String? waitLabel;
  final VoidCallback onOpenDestinationAddress;
  final VoidCallback onReviewQuote;
  final VoidCallback onGetConfidentialQuote;
  final VoidCallback onRetryPricing;

  @override
  Widget build(BuildContext context) {
    final balanceExceeded = _reviewAmountExceedsAvailableZec(
      state,
      zecAvailableZatoshi,
    );
    final needsDestinationAddress = state.destinationText.trim().isEmpty;
    final destinationFormatError = state.destinationAddressFormatIssue
        ?.localizedMessage(context.l10n);
    final waiting = addressWait != null && !state.quoteLoading;
    final canReview = state.canReviewQuote && !balanceExceeded && !waiting;
    final chooseServer =
        waiting &&
        addressWait == SwapAddressWait.server &&
        destinationFormatError == null &&
        !balanceExceeded;
    final offersConfidential = canReview && state.offersConfidentialQuote;
    final onPressed = state.priceUnavailable
        ? (state.pricingLoading ? null : onRetryPricing)
        : needsDestinationAddress
        ? onOpenDestinationAddress
        : offersConfidential
        ? onGetConfidentialQuote
        : canReview
        ? onReviewQuote
        : chooseServer
        ? () => unawaited(showWalletPirServerPopup(context))
        : null;
    final loading = state.priceUnavailable
        ? state.pricingLoading
        : state.quoteLoading && !needsDestinationAddress;
    final label = state.priceUnavailable
        ? context.l10n.commonRetry
        : needsDestinationAddress
        ? _destinationAddressActionLabel(context.l10n, state)
        : destinationFormatError ??
              (balanceExceeded
                  ? waitLabel ?? context.l10n.commonNotEnoughZec
                  : state.quoteLoading
                  ? context.l10n.swapActionGettingQuote
                  : waiting
                  ? swapAddressWaitLabel(context.l10n, addressWait!)
                  : offersConfidential
                  ? context.l10n.swapActionGetConfidentialQuote
                  : context.l10n.commonReviewSwap);
    final reviewReady =
        !state.priceUnavailable &&
        !needsDestinationAddress &&
        destinationFormatError == null &&
        !balanceExceeded &&
        !state.quoteLoading &&
        !waiting;

    return Center(
      child: SizedBox(
        width: 232,
        child: AppButton(
          key: const ValueKey('swap_review_button'),
          onPressed: onPressed,
          variant: AppButtonVariant.primary,
          size: AppButtonSize.large,
          minWidth: 232,
          child: SizedBox(
            width: 168,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _SwapReviewButtonLabel(
                label: label,
                loading: loading,
                showChevron: reviewReady,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SwapReviewButtonLabel extends StatelessWidget {
  const _SwapReviewButtonLabel({
    required this.label,
    required this.loading,
    this.showChevron = false,
  });

  final String label;
  final bool loading;
  final bool showChevron;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (loading) ...[
          const AppIcon(AppIcons.loader),
          const SizedBox(width: 4),
        ],
        Text(label, maxLines: 1),
        if (!loading && showChevron) ...[
          const SizedBox(width: 4),
          const AppIcon(AppIcons.chevronForward, size: 20),
        ],
      ],
    );
  }
}

String _destinationAddressActionLabel(AppLocalizations l10n, SwapState state) {
  return state.direction.sendsZec
      ? l10n.swapActionAddRecipientAddress
      : l10n.swapActionAddRefundAddress;
}

bool _reviewAmountExceedsAvailableZec(
  SwapState state,
  BigInt availableZatoshi,
) {
  if (!state.direction.sendsZec) return false;
  return _zecAmountTextExceedsAvailable(state.amountText, availableZatoshi);
}

bool _zecAmountTextExceedsAvailable(
  String amountText,
  BigInt availableZatoshi,
) {
  final amount = parseZecAmount(amountText);
  if (amount == null || amount <= BigInt.zero) return false;
  return amount >= availableZatoshi;
}
