import '../../../../core/l10n/l10n.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import 'dart:async';

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../send/models/send_funding.dart';
import '../../../send/widgets/spendable_wait_breakdown.dart';
import 'package:go_router/go_router.dart';

import '../../../swap/widgets/near_intents_service_notice_host.dart';

import '../../../../core/feedback/app_haptics.dart';
import '../../../../core/layout/mobile/app_mobile_sheet.dart';
import '../../../../core/layout/mobile/mobile_bottom_safe_area.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../address_book/models/address_book_contact.dart';
import '../../../address_scan/widgets/address_scan_resolver.dart';
import '../../../address_scan/widgets/mobile_address_scan_card.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/privacy_mode_provider.dart';
import '../../../address_book/providers/address_book_provider.dart';
import '../../../swap/providers/swap_address_wait_provider.dart';
import '../../../swap/providers/swap_funding_balance_provider.dart';
import '../../../swap/providers/swap_zec_staging_address_service.dart';
import '../../../swap/models/swap_intent_presentation_mapper.dart'
    show swapIntentsFromRecords;
import '../../../swap/models/swap_models.dart';
import '../../../swap/providers/swap_activity_store.dart'
    show swapActivityRecordsProvider;
import '../../../swap/providers/swap_state_provider.dart';
import '../../../swap/widgets/mobile/mobile_swap_asset_selector_modal.dart';
import '../../../swap/widgets/mobile/mobile_swap_slippage_stepper_modal.dart';
import '../../models/pay_amount_input.dart';
import '../../../swap/widgets/swap_confidential_ui.dart';
import '../../models/pay_recent_recipients.dart';
import '../../widgets/mobile/mobile_pay_add_contact_card.dart';
import '../../widgets/mobile/mobile_pay_amount_step.dart';
import '../../widgets/mobile/mobile_pay_recipient_step.dart';

enum _PayModalSurface { assetSelector, addressScanner, addContact, slippage }

enum _MobilePayStep { amount, recipient }

class MobilePayScreen extends ConsumerStatefulWidget {
  const MobilePayScreen({this.preservePreparedComposer = false, super.key});

  final bool preservePreparedComposer;

  @override
  ConsumerState<MobilePayScreen> createState() => _MobilePayScreenState();
}

class _MobilePayScreenState extends ConsumerState<MobilePayScreen> {
  final ValueNotifier<_PayModalSurface?> _payModal =
      ValueNotifier<_PayModalSurface?>(null);
  late final TextEditingController _amountController;
  late final FocusNode _amountFocusNode;
  late final TextEditingController _recipientController;
  bool _modalRouteOpen = false;

  /// The last surface the modal drew, kept while the sheet slides out (its
  /// future completes on pop, before the exit animation ends).
  _PayModalSurface? _lastModalSurface;
  bool _reviewRequestInFlight = false;
  int _reviewRequestGeneration = 0;
  var _step = _MobilePayStep.amount;

  final _confidentialReveal = SwapConfidentialRevealCounter();

  @override
  void initState() {
    super.initState();
    _amountController = TextEditingController();
    _amountFocusNode = FocusNode(debugLabel: 'MobilePayAmount');
    _recipientController = TextEditingController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final preparedState = ref.read(swapStateProvider);
      if (!widget.preservePreparedComposer || !preparedState.payMode) {
        ref.read(swapStateProvider.notifier).preparePayFromShieldedZec();
      }
      setState(() => _step = _MobilePayStep.amount);
    });
  }

  @override
  void dispose() {
    _amountController.dispose();
    _amountFocusNode.dispose();
    _recipientController.dispose();
    _payModal.dispose();
    super.dispose();
  }

  void _syncController(TextEditingController controller, String value) {
    if (controller.text == value) return;
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  void _openModal(_PayModalSurface surface) {
    setState(() => _payModal.value = surface);
    if (_modalRouteOpen) return;
    _modalRouteOpen = true;
    // The shared mobile sheet: same entrance, exit, scrim and
    // drag-to-dismiss as the other mobile modals.
    unawaited(
      showAppMobileSheet<void>(
        context: context,
        builder: (_) => _buildPayModal(),
      ).whenComplete(() {
        _modalRouteOpen = false;
        if (mounted) {
          setState(() {
            _settingsClosed();
            _payModal.value = null;
          });
        }
      }),
    );
  }

  void _closePayModal() {
    if (_modalRouteOpen) {
      Navigator.of(context, rootNavigator: true).pop();
      return;
    }
    if (_payModal.value != null) {
      setState(() {
        _settingsClosed();
        _payModal.value = null;
      });
    }
  }

  /// Plays a reveal held back while the settings covered the amount step.
  void _settingsClosed() {
    if (_payModal.value != _PayModalSurface.slippage) return;
    _confidentialReveal.settingsClosed(
      confidential: ref.read(swapStateProvider).confidential,
    );
  }

  void _handleAssetSelected(SwapAsset asset) {
    ref
        .read(swapStateProvider.notifier)
        .selectPayExternalAsset(asset, clearDestinationOnChainChange: true);
    _closePayModal();
  }

  void _handleAddressScanned(String value) {
    _handleAddressChanged(value);
    _closePayModal();
  }

  void _handleAddressChanged(String value) {
    ref.read(swapStateProvider.notifier).updateDestination(value);
  }

  void _chooseRecipient(PayRecipientSelection selection) {
    final notifier = ref.read(swapStateProvider.notifier);
    final contactId = selection.contactId;
    if (contactId == null) {
      notifier.updateDestination(selection.address);
    } else {
      notifier.selectDestinationContact(
        address: selection.address,
        contactId: contactId,
      );
    }
  }

  Future<void> _reviewRecipient(PayRecipientSelection selection) async {
    _chooseRecipient(selection);
    await _openReview(selection);
  }

  Future<void> _reviewRecipientConfidentially(
    PayRecipientSelection selection,
  ) async {
    ref.read(swapStateProvider.notifier).selectConfidential(true);
    await _reviewRecipient(selection);
  }

  Future<void> _saveContact(
    AddressBookNetwork network,
    String label,
    String profilePictureId,
  ) async {
    final address = ref.read(swapStateProvider).destinationText.trim();
    await ref
        .read(addressBookProvider.notifier)
        .addContact(
          label: label,
          network: network,
          address: address,
          profilePictureId: profilePictureId,
        );
    if (!mounted) return;
    _closePayModal();
  }

  Widget _buildPayModal() {
    return ValueListenableBuilder<_PayModalSurface?>(
      valueListenable: _payModal,
      builder: (context, current, _) {
        final surface = current ?? _lastModalSurface;
        if (surface == null) return const SizedBox.shrink();
        _lastModalSurface = surface;
        return Consumer(
          builder: (context, ref, _) {
            final swapState = ref.watch(swapStateProvider);
            final swapNotifier = ref.read(swapStateProvider.notifier);
            final network = AddressBookNetwork.tryFromChainTicker(
              swapState.externalAsset.chainTicker,
            );
            final content = switch (surface) {
              _PayModalSurface.assetSelector => MobileSwapAssetSelectorModal(
                assets: swapState.supportedExternalAssets,
                selected: swapState.externalAsset,
                onSelected: _handleAssetSelected,
                onClose: _closePayModal,
              ),
              _PayModalSurface.addressScanner => MobileAddressScanCard(
                caption: context.l10n.payScanCaption,
                permissionTitle: context.l10n.payScanPermissionTitle,
                steadyHint: context.l10n.commonKeepQrSteady,
                resolve: addressScanResolver(
                  context.l10n,
                  network: network,
                  acceptChainPrefix: true,
                ),
                onScanned: _handleAddressScanned,
                onClose: _closePayModal,
              ),
              _PayModalSurface.addContact =>
                network == null
                    ? const SizedBox.shrink()
                    : MobilePayAddContactCard(
                        network: network,
                        address: swapState.destinationText.trim(),
                        onCancel: _closePayModal,
                        onSave: (label, profilePictureId) =>
                            _saveContact(network, label, profilePictureId),
                      ),
              _PayModalSurface.slippage => MobileSwapSlippageStepperModal(
                slippageBps: swapState.slippageBps,
                confidential: swapState.confidential,
                paymentMode: true,
                onSubmitted: (slippageBps, confidential) {
                  swapNotifier.updateQuoteSettings(
                    slippageBps: slippageBps,
                    confidential: confidential,
                  );
                  _closePayModal();
                },
                onCancel: _closePayModal,
              ),
            };
            // showAppMobileSheet supplies the card, margins and safe area.
            return content;
          },
        );
      },
    );
  }

  Future<void> _openReview(PayRecipientSelection selection) async {
    if (_reviewRequestInFlight) return;
    _reviewRequestInFlight = true;
    final requestGeneration = ++_reviewRequestGeneration;
    final originStep = _step;
    final notifier = ref.read(swapStateProvider.notifier);
    await notifier.showReview();
    if (requestGeneration == _reviewRequestGeneration) {
      _reviewRequestInFlight = false;
    }
    if (!mounted ||
        requestGeneration != _reviewRequestGeneration ||
        _step != originStep) {
      return;
    }
    final next = ref.read(swapStateProvider);
    if (next.reviewVisible &&
        next.reviewQuote != null &&
        next.reviewAddressPlan != null) {
      await context.push('/pay/review', extra: selection);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(swapStateProvider.select((state) => state.confidential), (
      previous,
      next,
    ) {
      if (previous == null || previous == next) return;
      final settingsOpen = _payModal.value == _PayModalSurface.slippage;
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
    final accountState = ref.watch(accountProvider).value;
    final activeAccountUuid = accountState?.activeAccountUuid;
    _syncController(
      _amountController,
      swapState.receiveAmountInputMode == SwapAmountInputMode.fiat
          ? swapState.receiveFiatText
          : swapState.receiveAmountText,
    );
    _syncController(_recipientController, swapState.destinationText);

    final network = AddressBookNetwork.tryFromChainTicker(
      swapState.externalAsset.chainTicker,
    );
    final addressBook = ref.watch(addressBookProvider);
    final addressBookInitialLoading =
        addressBook.isLoading && !addressBook.hasValue;
    final allContacts =
        addressBook.value?.contacts ?? const <AddressBookContact>[];
    final contacts = network == null
        ? const <AddressBookContact>[]
        : payCompatibleContacts(allContacts, network);
    final records = activeAccountUuid == null
        ? const <SwapIntentRecord>[]
        : ref.watch(swapActivityRecordsProvider(activeAccountUuid)).value ??
              const <SwapIntentRecord>[];
    final recents = network == null
        ? const <PayRecentRecipient>[]
        : payRecentRecipients(
            intents: swapIntentsFromRecords(records),
            network: network,
            contacts: contacts,
          );
    final effectiveSelection = resolvePayRecipientSelection(
      contacts,
      swapState.destinationText,
      explicitSelection: swapState.userExternalContactId == null
          ? null
          : PayRecipientSelection(
              address: swapState.destinationText,
              contactId: swapState.userExternalContactId,
            ),
    );
    final offersConfidential =
        swapState.externalAssetSupportError(context.l10n) == null &&
        swapState.offersConfidentialQuote;

    void back() {
      if (_step == _MobilePayStep.recipient) {
        _reviewRequestGeneration++;
        _reviewRequestInFlight = false;
        swapNotifier.cancelReviewQuote();
        setState(() => _step = _MobilePayStep.amount);
      } else if (context.canPop()) {
        context.pop();
      } else {
        context.go('/home');
      }
    }

    final title = switch (_step) {
      _MobilePayStep.amount => context.l10n.payTitleAmount(
        swapState.externalAsset.symbol,
      ),
      _MobilePayStep.recipient => context.l10n.commonSelectRecipient,
    };
    // A payment sends ZEC, so a one-time refund address may wait for sync.
    final addressWait = ref.watch(swapAddressWaitProvider(true));
    final oneTimeRefund = ref.watch(swapUsesOneTimeAddressProvider);
    final funding = ref.watch(
      swapFundingBalanceProvider((
        accountUuid: activeAccountUuid,
        oneTimeRefund: oneTimeRefund,
      )),
    );
    final wait = FundingWait.watch(
      ref,
      activeAccountUuid,
      funding.spendable,
      funding: oneTimeRefund ? SendFunding.ironwood : SendFunding.shielded,
    );
    final waitLabel =
        payAmountCanContinue(swapState) &&
            swapState.quoteError == null &&
            payAmountExceedsAvailableZec(swapState, funding.spendable)
        ? wait?.label(context, paySpendZatoshi(swapState))
        : null;

    return MobileSidebarExitScope(
      onExit: () async {
        _reviewRequestGeneration++;
        ref.read(swapStateProvider.notifier).cancelReviewQuote();
        return true;
      },
      child: NearIntentsServiceNoticeHost(
        direction: SwapDirection.zecToExternal,
        externalAsset: swapState.externalAsset,
        payMode: true,
        enabled: _step == _MobilePayStep.amount,
        blocked: _modalRouteOpen,
        child: Scaffold(
          backgroundColor: context.colors.background.window,
          body: SafeArea(
            bottom: false,
            child: Column(
              children: [
                if (_step == _MobilePayStep.amount)
                  const SizedBox(height: AppSpacing.s),
                MobileTopNav.back(title: title, onBack: back),
                Expanded(
                  child: MobileBottomSafeArea(
                    bottomPadding: kMobileFooterGap,
                    child: switch (_step) {
                      _MobilePayStep.amount => MobilePayAmountStep(
                        waitDetails: wait?.details,
                        waitLabel: waitLabel,
                        state: swapState,
                        controller: _amountController,
                        focusNode: _amountFocusNode,
                        zecAvailableZatoshi: funding.spendable,
                        balanceMessage: swapIronwoodOnlyShortfallMessage(
                          context.l10n,
                          funding,
                          (available) => payAmountExceedsAvailableZec(
                            swapState,
                            available,
                          ),
                          payment: true,
                          privacyModeEnabled: ref.watch(privacyModeProvider),
                        ),
                        onAmountChanged: swapNotifier.updateReceiveAmount,
                        onFiatAmountChanged:
                            swapNotifier.updateReceiveAmountFiat,
                        onToggleFiatInputMode: () => swapNotifier
                            .toggleFiatInputMode(SwapAmountInputSide.receive),
                        onOpenAssetSelector: () =>
                            _openModal(_PayModalSurface.assetSelector),
                        slippageLabel: formatSwapSlippage(
                          swapState.slippageBps,
                        ),
                        confidentialReveal: _confidentialReveal.value,
                        onOpenSlippage: () =>
                            _openModal(_PayModalSurface.slippage),
                        onRetryPricing: swapNotifier.retryPricing,
                        onContinue: () {
                          _amountFocusNode.unfocus();
                          setState(() => _step = _MobilePayStep.recipient);
                        },
                      ),
                      _MobilePayStep.recipient => MobilePayRecipientStep(
                        controller: _recipientController,
                        typedAddress: swapState.destinationText,
                        addressError: swapState.destinationAddressFormatIssue
                            ?.localizedMessage(context.l10n),
                        quoteError:
                            swapState.externalAssetSupportError(context.l10n) ??
                            swapState.quoteError?.text(context.l10n),
                        contacts: contacts,
                        recents: recents,
                        busy: swapState.quoteLoading,
                        enabled:
                            swapState.externalAssetIsAvailable &&
                            !addressBookInitialLoading,
                        waitLabel: addressWait == null
                            ? null
                            : swapAddressWaitLabel(context.l10n, addressWait),
                        selectedContactId: swapState.userExternalContactId,
                        externalAsset: swapState.externalAsset,
                        onAddressChanged: _handleAddressChanged,
                        onOpenScanner: () =>
                            _openModal(_PayModalSurface.addressScanner),
                        onChooseRecipient: _chooseRecipient,
                        // A missing standard quote offers the confidential
                        // route, as desktop Pay does.
                        selectLabel: offersConfidential
                            ? context.l10n.swapActionGetConfidentialQuote
                            : null,
                        onSelectRecipient: () => unawaited(
                          offersConfidential
                              ? _reviewRecipientConfidentially(
                                  effectiveSelection,
                                )
                              : _reviewRecipient(effectiveSelection),
                        ),
                        onAddToContacts: () =>
                            _openModal(_PayModalSurface.addContact),
                      ),
                    },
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
