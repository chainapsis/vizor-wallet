import '../../../../core/l10n/l10n.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import '../../../../core/layout/mobile/mobile_navigation_scope.dart';
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../send/models/send_funding.dart';
import '../../../send/widgets/spendable_wait_breakdown.dart';
import 'package:go_router/go_router.dart';

import '../../widgets/near_intents_service_notice_host.dart';

import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/formatting/zec_amount.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/layout/mobile/app_mobile_tab_bar.dart';
import '../../../../core/layout/mobile/mobile_tab_root_scroll_fades.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/privacy/privacy_mask.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_icon.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/privacy_mode_provider.dart';
import '../../../address_book/contact_label_generator.dart';
import '../../../address_book/models/address_book_contact.dart';
import '../../../address_book/providers/address_book_provider.dart';
import '../../../address_book/widgets/address_book_contact_picker_modal.dart';
import '../../../address_scan/widgets/address_scan_resolver.dart';
import '../../../address_scan/widgets/mobile_address_scan_card.dart';
import '../../../settings/widgets/wallet_pir_server_popup.dart';
import '../../models/swap_address_book_helpers.dart';
import '../../models/swap_models.dart';
import '../../providers/swap_state_provider.dart';
import '../../providers/swap_address_wait_provider.dart';
import '../../providers/swap_funding_balance_provider.dart';
import '../../providers/swap_zec_staging_address_service.dart';
import '../../widgets/mobile/mobile_swap_address_edit_modal.dart';
import '../../widgets/mobile/mobile_swap_asset_selector_modal.dart';
import '../../widgets/swap_near_intents_attribution.dart';
import '../../widgets/mobile/mobile_swap_composer_ticket.dart';
import '../../widgets/mobile/mobile_swap_slippage_stepper_modal.dart';
import '../../widgets/swap_quote_error_text.dart';
import '../../widgets/swap_confidential_ui.dart';

enum _SwapModalSurface {
  assetSelector,
  addressEditor,
  addressScanner,
  contactPicker,
  slippageSettings,
}

/// Mobile swap composer — Figma `Swap` / `Swap v1` (4691:102452,
/// 4686:101421): the same NEAR-intents composer as the desktop pane,
/// laid out for the phone with the modal surfaces presented over the
/// tab. Review pushes /swap/review.
class MobileSwapScreen extends ConsumerStatefulWidget {
  const MobileSwapScreen({super.key});

  @override
  ConsumerState<MobileSwapScreen> createState() => _MobileSwapScreenState();
}

class _MobileSwapScreenState extends ConsumerState<MobileSwapScreen> {
  final _toastOverlayContextKey = GlobalKey(
    debugLabel: 'mobile_swap_toast_overlay_context',
  );

  /// A ValueNotifier (rather than plain setState state) because the
  /// modal route lives on the root navigator and doesn't rebuild with
  /// this screen — its content listens to this directly.
  final ValueNotifier<_SwapModalSurface?> _swapModal =
      ValueNotifier<_SwapModalSurface?>(null);
  bool _modalRouteOpen = false;

  final _confidentialReveal = SwapConfidentialRevealCounter();

  /// The last surface the modal drew. The route's future completes when it
  /// pops, before the sheet has slid out, so the sheet keeps drawing this
  /// surface instead of emptying mid-exit.
  _SwapModalSurface? _lastModalSurface;
  String? _addressEditorDraftText;
  bool _addressEditorDraftRemember = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(swapStateProvider.notifier).prepareSwapComposer();
    });
  }

  int _sidebarExitGeneration = 0;

  @override
  void dispose() {
    _swapModal.dispose();
    super.dispose();
  }

  void _openModal(_SwapModalSurface surface) {
    setState(() => _swapModal.value = surface);
    if (_modalRouteOpen) return;
    _modalRouteOpen = true;
    // One shared mobile sheet hosts every surface, with the same entrance,
    // exit, scrim and drag-to-dismiss as the other mobile modals. Surface
    // switches (editor → scanner → contacts → editor) swap content inside
    // the open sheet instead of re-navigating.
    unawaited(
      showAppMobileSheet<void>(
        context: context,
        builder: (_) => _buildSwapModal(),
      ).whenComplete(() {
        _modalRouteOpen = false;
        if (mounted) {
          setState(() {
            _clearAddressEditorDraft();
            _settingsClosed();
            _swapModal.value = null;
          });
        }
      }),
    );
  }

  void _openAddressEditor({String? draftText, bool? draftRemember}) {
    _addressEditorDraftText = draftText ?? _addressEditorDraftText;
    _addressEditorDraftRemember = draftRemember ?? _addressEditorDraftRemember;
    _openModal(_SwapModalSurface.addressEditor);
  }

  void _captureAddressEditorDraft(String value, bool remember) {
    _addressEditorDraftText = value;
    _addressEditorDraftRemember = remember;
  }

  void _clearAddressEditorDraft() {
    _addressEditorDraftText = null;
    _addressEditorDraftRemember = false;
  }

  void _closeSwapModal() {
    if (_modalRouteOpen) {
      // State resets in the route's whenComplete.
      _clearAddressEditorDraft();
      Navigator.of(context, rootNavigator: true).pop();
      return;
    }
    if (_swapModal.value != null) {
      setState(() {
        _clearAddressEditorDraft();
        _settingsClosed();
        _swapModal.value = null;
      });
    }
  }

  /// Plays a reveal held back while the settings covered the composer.
  void _settingsClosed() {
    if (_swapModal.value != _SwapModalSurface.slippageSettings) return;
    _confidentialReveal.settingsClosed(
      confidential: ref.read(swapStateProvider).confidential,
    );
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

  /// Content of the modal sheet: re-renders on surface switches via
  /// [_swapModal] and on swap state changes via its own Consumer (the
  /// sheet doesn't rebuild with the screen). [showAppMobileSheet] supplies
  /// the card, margins and safe area.
  Widget _buildSwapModal() {
    return ValueListenableBuilder<_SwapModalSurface?>(
      valueListenable: _swapModal,
      builder: (context, current, _) {
        final surface = current ?? _lastModalSurface;
        if (surface == null) return const SizedBox.shrink();
        _lastModalSurface = surface;
        return Consumer(
          builder: (context, ref, _) {
            final swapState = ref.watch(swapStateProvider);
            final swapNotifier = ref.read(swapStateProvider.notifier);
            final scanNetwork = AddressBookNetwork.tryFromChainTicker(
              swapState.externalAsset.chainTicker,
            );
            final surfaceContent = switch (surface) {
              _SwapModalSurface.assetSelector => MobileSwapAssetSelectorModal(
                assets: swapState.supportedExternalAssets,
                selected: swapState.externalAsset,
                onSelected: (asset) {
                  swapNotifier.selectExternalAsset(asset);
                  _closeSwapModal();
                },
                onClose: _closeSwapModal,
              ),
              _SwapModalSurface.addressEditor => MobileSwapAddressEditModal(
                state: swapState,
                contacts:
                    ref.watch(addressBookProvider).value?.contacts ?? const [],
                initialAddress: _addressEditorDraftText,
                initialRememberAddress: _addressEditorDraftRemember,
                onSubmitted: (value, remember) {
                  // A chain-prefixed address (e.g. `usdttron:...`) can
                  // switch the resolved asset/chain, so update the
                  // destination first and remember against the resolved
                  // state — otherwise a prefixed value would be saved
                  // verbatim under the pre-switch chain.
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
                onScan: (value, remember) {
                  _captureAddressEditorDraft(value, remember);
                  _openModal(_SwapModalSurface.addressScanner);
                },
                onOpenContacts: (value, remember) {
                  _captureAddressEditorDraft(value, remember);
                  _openModal(_SwapModalSurface.contactPicker);
                },
                onCancel: _closeSwapModal,
              ),
              // The address scanner is a bottom-sheet camera card (Figma
              // `Address QR` 4697:106096); it shares the same MobileModalCard
              // surface as the other swap modals.
              _SwapModalSurface.addressScanner => MobileAddressScanCard(
                caption: scanNetwork == null
                    ? context.l10n.addressScanTitle
                    : addressBookQrScanTitle(context.l10n, scanNetwork),
                resolve: addressScanResolver(
                  context.l10n,
                  network: scanNetwork,
                  acceptChainPrefix: true,
                ),
                onScanned: (value) {
                  _openAddressEditor(draftText: value);
                },
                onClose: _openAddressEditor,
              ),
              _SwapModalSurface.contactPicker => AddressBookContactPickerModal(
                title: swapContactPickerTitle(context.l10n, swapState),
                networks: swapContactPickerNetworks(swapState),
                emptyTitle: swapContactPickerEmptyTitle(
                  context.l10n,
                  swapState,
                ),
                onSelected: _selectAddressBookContact,
                onCancel: _openAddressEditor,
              ),
              _SwapModalSurface.slippageSettings =>
                MobileSwapSlippageStepperModal(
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
            };
            return MobileSidebarExitScope(
              canSwitchAccount: !swapState.quoteLoading,
              onExit: () async {
                _sidebarExitGeneration++;
                swapNotifier.cancelReviewQuote();
                return true;
              },
              child: surfaceContent,
            );
          },
        );
      },
    );
  }

  /// Mobile convenience save: remembered swap addresses are saved hands-free
  /// with an auto-assigned persona label and a random avatar.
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
        final toastContext = _toastOverlayContextKey.currentContext;
        if (toastContext != null && toastContext.mounted) {
          showAppToast(
            toastContext,
            toastContext.l10n.swapContactAlreadyInAddressBook,
          );
        }
        return;
      }

      // Remembered mobile swap addresses use a deduped persona label and a
      // random avatar, without opening the full desktop nickname/avatar form.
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
        _closeSwapModal();
      },
    );
    ref.listen(swapStateProvider.select((state) => state.confidential), (
      previous,
      next,
    ) {
      if (previous == null || previous == next) return;
      final settingsOpen =
          _swapModal.value == _SwapModalSurface.slippageSettings;
      // Only the settings turn the route off on purpose. Leaving the
      // surface, switching accounts or Swap/Pay sessions, or retrying a
      // standard swap turns it off quietly.
      if (!next && !settingsOpen) return;
      // The settings row ticked as it flipped; turning on adds the heavier
      // tick when it applies, turning off adds none.
      if (next) unawaited(AppHaptics.privacyToggle());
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
    final waitLabel =
        _MobileSwapReviewButton.amountExceeds(swapState, zecSpendable)
        ? wait?.label(context, parseZecAmount(swapState.amountText.trim()))
        : null;
    final zecAvailableText = hideAmountIfPrivacyMode(
      ZecAmount.fromZatoshi(
        zecSpendable,
      ).pretty(denomStyle: ZecDenomStyle.upper).toString(),
      privacyModeEnabled: ref.watch(privacyModeProvider),
    );

    void openReview() {
      final generation = _sidebarExitGeneration;
      unawaited(() async {
        await swapNotifier.showReview();
        if (!context.mounted || generation != _sidebarExitGeneration) return;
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

    final shortfall = waitLabel != null
        ? null
        : swapIronwoodOnlyShortfallMessage(
            context.l10n,
            funding,
            (available) =>
                _MobileSwapReviewButton.amountExceeds(swapState, available),
            payment: false,
            privacyModeEnabled: ref.watch(privacyModeProvider),
          );
    final quoteError =
        swapState.quoteAmountPrecisionError(context.l10n) ??
        swapState.externalAssetSupportError(context.l10n) ??
        shortfall ??
        swapState.quoteError?.text(context.l10n);

    return NearIntentsServiceNoticeHost(
      direction: swapState.direction,
      externalAsset: swapState.externalAsset,
      blocked: _modalRouteOpen,
      child: SafeArea(
        bottom: false,
        child: Stack(
          children: [
            Column(
              children: [
                MobileTopNav.back(
                  title: context.l10n.swapPageTitle,
                  // Tab roots keep the large serif title.
                  titleStyle: AppTypography.headlineLarge,
                  trailing: const SwapNearIntentsAttribution(alignEnd: true),
                ),
                Expanded(
                  // Soft edges under the top nav and the tab bar, as on
                  // every tab.
                  child: MobileTabRootScrollFades(
                    child: SingleChildScrollView(
                      // Same insets as the other tab roots: 12px under the top
                      // nav, and clear of the floating tab bar.
                      padding: EdgeInsets.fromLTRB(
                        kMobilePageMargin,
                        AppSpacing.s,
                        kMobilePageMargin,
                        MobileNavigationScope.bottomClearanceOf(
                          context,
                          kMobileTabBarHeight + AppSpacing.lg,
                        ),
                      ),
                      child: Column(
                        children: [
                          MobileSwapComposerTicket(
                            state: swapState,
                            confidentialReveal: _confidentialReveal.value,
                            onAmountChanged: swapNotifier.updateAmount,
                            onAmountFiatChanged: swapNotifier.updateAmountFiat,
                            onReceiveAmountChanged:
                                swapNotifier.updateReceiveAmount,
                            onReceiveAmountFiatChanged:
                                swapNotifier.updateReceiveAmountFiat,
                            onToggleFiatInputMode:
                                swapNotifier.toggleFiatInputMode,
                            onToggleDirection: () {
                              unawaited(AppHaptics.selection());
                              swapNotifier.toggleDirection();
                            },
                            onOpenExternalAssetPicker: () =>
                                _openModal(_SwapModalSurface.assetSelector),
                            onOpenDestinationAddress: _openAddressEditor,
                            onUseMaxZecAmount: swapNotifier.useMaxZecAmount,
                            zecAvailableText: zecAvailableText,
                            destinationContactName: swapDestinationContactFor(
                              swapState,
                              ref.watch(addressBookProvider).value?.contacts ??
                                  const [],
                            )?.label,
                            oneTimeZecAddress: oneTimeZecAddress,
                            preparingOneTimeAddress:
                                addressWait == SwapAddressWait.preparing,
                          ),
                          if (wait != null)
                            Align(
                              alignment: Alignment.centerRight,
                              child: wait.details,
                            ),
                          const SizedBox(height: AppSpacing.md),
                          Row(
                            children: [
                              AppButton(
                                key: const ValueKey('swap_settings_button'),
                                variant: AppButtonVariant.secondary,
                                onPressed: swapState.quoteLoading
                                    ? null
                                    : () => _openModal(
                                        _SwapModalSurface.slippageSettings,
                                      ),
                                leading: SwapConfidentialIcon(
                                  on: swapState.confidential,
                                  reveal: _confidentialReveal.value,
                                  labeled: swapState.confidential,
                                ),
                                trailing: const AppIcon(AppIcons.cog),
                                child: Text(
                                  formatSwapSlippage(swapState.slippageBps),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.s),
                              Expanded(
                                child: _MobileSwapReviewButton(
                                  state: swapState,
                                  addressWait: addressWait,
                                  zecAvailableZatoshi: zecSpendable,
                                  waitLabel: waitLabel,
                                  onOpenDestinationAddress: _openAddressEditor,
                                  onReviewQuote: openReview,
                                  onGetConfidentialQuote: getConfidentialQuote,
                                  onRetryPricing: swapNotifier.retryPricing,
                                ),
                              ),
                            ],
                          ),
                          if (quoteError != null) ...[
                            const SizedBox(height: AppSpacing.s),
                            SwapQuoteErrorText(
                              message: quoteError,
                              textKey: const ValueKey(
                                'swap_quote_error_message',
                              ),
                              maxLines: quoteError == shortfall ? null : 2,
                              style: AppTypography.bodyMedium,
                              action: swapQuoteErrorAction(
                                context.l10n,
                                swapState.quoteError,
                                shown: quoteError,
                                onViewSwaps: () => context.go('/activity'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: AppToastHost(
                  key: const ValueKey('mobile_swap_toast_overlay_host'),
                  child: SizedBox.expand(key: _toastOverlayContextKey),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Same enable/label logic as the desktop `_SwapReviewFooter`, sized
/// for the mobile column.
class _MobileSwapReviewButton extends StatelessWidget {
  const _MobileSwapReviewButton({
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

  /// Whether the ZEC amount [state] sends is not below [available].
  static bool amountExceeds(SwapState state, BigInt available) {
    if (!state.direction.sendsZec) return false;
    final amount = parseZecAmount(state.amountText.trim());
    if (amount == null || amount <= BigInt.zero) return false;
    return amount >= available;
  }

  @override
  Widget build(BuildContext context) {
    final needsDestinationAddress = state.destinationText.trim().isEmpty;
    final destinationFormatError = state.destinationAddressFormatIssue
        ?.localizedMessage(context.l10n);
    final balanceExceeded = amountExceeds(state, zecAvailableZatoshi);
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
    final label = state.priceUnavailable
        ? context.l10n.commonRetry
        : needsDestinationAddress
        ? (state.direction.sendsZec
              ? context.l10n.swapActionAddRecipientAddress
              : context.l10n.swapActionAddRefundAddress)
        : destinationFormatError ??
              (balanceExceeded
                  ? waitLabel ?? context.l10n.commonNotEnoughZec
                  : state.quoteLoading
                  ? context.l10n.swapActionGettingQuote
                  : waiting
                  ? swapAddressWaitLabel(context.l10n, addressWait!)
                  : offersConfidential
                  ? context.l10n.swapActionGetConfidentialQuote
                  : context.l10n.commonContinueToReview);

    return AppButton(
      key: const ValueKey('mobile_swap_review_button'),
      expand: true,
      constrainContent: true,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.xs,
      ),
      onPressed: onPressed,
      child: _MobileSwapReviewButtonLabel(
        label: label,
        loading: state.priceUnavailable
            ? state.pricingLoading
            : state.quoteLoading && !needsDestinationAddress,
      ),
    );
  }
}

class _MobileSwapReviewButtonLabel extends StatelessWidget {
  const _MobileSwapReviewButtonLabel({
    required this.label,
    required this.loading,
  });

  final String label;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading) ...[
            const AppIcon(AppIcons.loader),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}
