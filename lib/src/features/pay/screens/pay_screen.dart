import '../../../core/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../send/models/send_funding.dart';
import '../../send/widgets/spendable_wait_breakdown.dart';
import 'package:go_router/go_router.dart';

import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_button.dart';
import '../../../core/widgets/app_icon.dart';
import '../../../core/widgets/app_pane_modal_overlay.dart';
import '../../address_book/models/address_book_contact.dart';
import '../../address_scan/widgets/address_qr_scan_modal.dart';
import '../../address_scan/widgets/address_scan_resolver.dart';
import '../../send/widgets/verify_address_modal.dart';
import '../../../providers/account_provider.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../swap/providers/swap_address_wait_provider.dart';
import '../../swap/providers/swap_funding_balance_provider.dart';
import '../../swap/providers/swap_zec_staging_address_service.dart';
import '../models/pay_amount_input.dart';
import '../../swap/models/swap_activity_navigation.dart';
import '../../swap/models/swap_intent_presentation_mapper.dart'
    show swapIntentsFromRecords;
import '../../swap/models/swap_models.dart';
import '../../swap/providers/swap_activity_store.dart'
    show swapActivityRecordsProvider;
import '../../swap/providers/swap_state_provider.dart';
import '../../swap/screens/swap_review_screen.dart'
    show
        swapReviewFiatTextForAsset,
        swapReviewQuoteExceedsAvailableZec,
        swapReviewWaitLabel;
import '../../swap/widgets/swap_asset_selector_modal.dart';
import '../../swap/widgets/swap_confidential_ui.dart';
import '../../swap/widgets/swap_slippage_modal.dart';
import '../../swap/widgets/near_intents_service_notice_host.dart';
import '../models/pay_recent_recipients.dart';
import '../widgets/pay_add_contact_modal.dart';
import '../widgets/pay_amount_step.dart';
import '../widgets/pay_recipient_step.dart';
import '../widgets/pay_review_step.dart';
import '../widgets/pay_wizard_page.dart';

enum _PayModalSurface {
  assetSelector,
  addressScanner,
  contactPicker,
  addContact,
  slippage,
  verifyAddress,
}

enum _PayWizardStep { amount, recipient, review }

class PayScreen extends ConsumerStatefulWidget {
  const PayScreen({this.preservePreparedComposer = false, super.key});

  final bool preservePreparedComposer;

  @override
  ConsumerState<PayScreen> createState() => _PayScreenState();
}

class _PayScreenState extends ConsumerState<PayScreen> {
  late final ScrollController _scrollController;
  late final TextEditingController _amountController;
  late final FocusNode _amountFocusNode;
  late final TextEditingController _recipientController;
  _PayModalSurface? _payModal;
  var _wizardStep = _PayWizardStep.amount;
  var _startingIntent = false;
  var _reviewRequestGeneration = 0;
  Timer? _expiryTimer;
  DateTime? _expiryDeadline;
  Duration? _expiryRemaining;

  final _confidentialReveal = SwapConfidentialRevealCounter();

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _amountController = TextEditingController();
    _amountFocusNode = FocusNode(debugLabel: 'PayWizardAmount');
    _recipientController = TextEditingController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final preparedState = ref.read(swapStateProvider);
      if (!widget.preservePreparedComposer || !preparedState.payMode) {
        ref.read(swapStateProvider.notifier).preparePayFromShieldedZec();
      }
      setState(() => _wizardStep = _PayWizardStep.amount);
    });
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    _scrollController.dispose();
    _amountController.dispose();
    _amountFocusNode.dispose();
    _recipientController.dispose();
    super.dispose();
  }

  void _closePayModal() {
    if (_payModal == null) return;
    final settingsClosed = _payModal == _PayModalSurface.slippage;
    setState(() {
      _payModal = null;
      if (settingsClosed) {
        _confidentialReveal.settingsClosed(
          confidential: ref.read(swapStateProvider).confidential,
        );
      }
    });
  }

  void _syncController(TextEditingController controller, String value) {
    if (controller.text == value) return;
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
  }

  void _goToStep(_PayWizardStep step) {
    if (_wizardStep == step) return;
    _reviewRequestGeneration++;
    if (_wizardStep == _PayWizardStep.review ||
        ref.read(swapStateProvider).quoteLoading) {
      ref.read(swapStateProvider.notifier).cancelReviewQuote();
    }
    setState(() => _wizardStep = step);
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
    await _openReview();
  }

  Future<void> _reviewRecipientConfidentially(
    PayRecipientSelection selection,
  ) async {
    ref.read(swapStateProvider.notifier).selectConfidential(true);
    await _reviewRecipient(selection);
  }

  Future<void> _openReview() async {
    final requestGeneration = ++_reviewRequestGeneration;
    final originStep = _wizardStep;
    final notifier = ref.read(swapStateProvider.notifier);
    await notifier.showReview();
    if (!mounted ||
        requestGeneration != _reviewRequestGeneration ||
        _wizardStep != originStep) {
      return;
    }
    final next = ref.read(swapStateProvider);
    if (next.reviewVisible &&
        next.reviewQuote != null &&
        next.reviewAddressPlan != null) {
      setState(() => _wizardStep = _PayWizardStep.review);
    }
  }

  void _startIntent() {
    // No sidebar or link may leave a start under way, as on mobile.
    final lease = ref.read(externalActionGuardProvider.notifier).tryProtect();
    if (lease == null) return;
    unawaited(() async {
      try {
        if (!_startingIntent) {
          setState(() => _startingIntent = true);
        }
        final result = await ref.read(swapStateProvider.notifier).startIntent();
        if (!mounted) return;
        if (result == null) {
          setState(() => _startingIntent = false);
          return;
        }
        switch (result) {
          case SwapStartedActivity(:final intentId):
            context.go(
              swapActivityDetailUri(
                intentId: intentId,
                returnTarget: SwapActivityReturnTarget.pay,
              ).toString(),
            );
          case SwapStartedHardwareSigning(:final intentId):
            context.go(
              swapActivityDetailUri(
                intentId: intentId,
                returnTarget: SwapActivityReturnTarget.pay,
                autoSignZecDeposit: true,
              ).toString(),
            );
        }
      } finally {
        lease.releaseAfterNavigation();
      }
    }());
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

  /// Keeps the review countdown aligned with the active quote; a new quote
  /// (re-review) re-arms the ticker.
  void _ensureExpiryTicker(SwapQuote? quote) {
    final deadline = quote?.actionDeadline;
    if (deadline == _expiryDeadline) return;
    _expiryDeadline = deadline;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _expiryRemaining = deadline?.difference(DateTime.now());
    if (deadline == null) return;
    if (_expiryRemaining! <= Duration.zero) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _wizardStep != _PayWizardStep.review) return;
        ref.read(swapStateProvider.notifier).expireReviewQuote();
      });
      return;
    }
    _expiryTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final remaining = deadline.difference(DateTime.now());
      setState(() => _expiryRemaining = remaining);
      if (remaining <= Duration.zero) {
        _expiryTimer?.cancel();
        _expiryTimer = null;
        ref.read(swapStateProvider.notifier).expireReviewQuote();
      }
    });
  }

  String? get _expiresInText {
    final remaining = _expiryRemaining;
    if (remaining == null || remaining.isNegative) return null;
    final minutes = remaining.inMinutes;
    final seconds = remaining.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(swapStateProvider.select((state) => state.confidential), (
      previous,
      next,
    ) {
      if (previous == null || previous == next) return;
      final settingsOpen = _payModal == _PayModalSurface.slippage;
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

    final quote = swapState.reviewQuote;
    if (_wizardStep == _PayWizardStep.review) {
      _ensureExpiryTicker(quote);
      if ((quote == null || !swapState.reviewVisible) &&
          !swapState.quoteLoading &&
          !_startingIntent) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _wizardStep != _PayWizardStep.review) return;
          if (ref.read(swapStateProvider).reviewQuote == null) {
            setState(() => _wizardStep = _PayWizardStep.recipient);
          }
        });
      }
    } else {
      _ensureExpiryTicker(null);
    }

    final recipientAddress = swapState.destinationText.trim();
    final effectiveSelection = resolvePayRecipientSelection(
      contacts,
      recipientAddress,
      explicitSelection: swapState.userExternalContactId == null
          ? null
          : PayRecipientSelection(
              address: recipientAddress,
              contactId: swapState.userExternalContactId,
            ),
    );
    final recipientContact = payContactForSelection(
      contacts,
      effectiveSelection,
    );
    final oneTimeRefund = _wizardStep == _PayWizardStep.review
        ? (swapState.reviewAddressPlan?.oneTimeZecAddress ?? false)
        : ref.watch(swapUsesOneTimeAddressProvider);
    final funding = ref.watch(
      swapFundingBalanceProvider((
        accountUuid: _wizardStep == _PayWizardStep.review
            ? swapState.reviewAccountUuid ?? activeAccountUuid
            : activeAccountUuid,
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
    bool exceeds(BigInt available) =>
        quote != null && swapReviewQuoteExceedsAvailableZec(quote, available);
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final shortfall = swapIronwoodOnlyShortfallMessage(
      context.l10n,
      funding,
      exceeds,
      payment: true,
      privacyModeEnabled: privacyModeEnabled,
    );
    final reviewWait = swapReviewWaitLabel(
      context,
      ref,
      swapState,
      activeAccountUuid,
      funding.spendable,
    );
    final startBlockedReason = reviewWait != null || swapState.quoteExpired
        ? null
        : shortfall ??
              (exceeds(funding.spendable)
                  ? context.l10n.commonPayInsufficientZec
                  : null);

    final title = switch (_wizardStep) {
      _PayWizardStep.amount => context.l10n.payTitleAmount(
        swapState.externalAsset.symbol,
      ),
      _PayWizardStep.recipient => context.l10n.commonSelectRecipient,
      _PayWizardStep.review => context.l10n.commonReviewPayment,
    };
    final backLabel = switch (_wizardStep) {
      _PayWizardStep.amount => context.l10n.payBackHome,
      _PayWizardStep.recipient => context.l10n.commonAmount,
      _PayWizardStep.review => context.l10n.payStepRecipient,
    };
    // A payment sends ZEC, so a one-time refund address may wait for sync.
    final addressWait = ref.watch(swapAddressWaitProvider(true));
    final offersConfidential =
        swapState.externalAssetSupportError(context.l10n) == null &&
        swapState.offersConfidentialQuote;
    final recipientActions = PayRecipientActions(
      typedAddress: swapState.destinationText,
      addressError: swapState.destinationAddressFormatIssue?.localizedMessage(
        context.l10n,
      ),
      contacts: contacts,
      busy: swapState.quoteLoading,
      enabled: swapState.externalAssetIsAvailable && !addressBookInitialLoading,
      quoteError:
          swapState.externalAssetSupportError(context.l10n) ??
          swapState.quoteError?.text(context.l10n),
      waitLabel: addressWait == null
          ? null
          : swapAddressWaitLabel(context.l10n, addressWait),
      selectLabel: offersConfidential
          ? context.l10n.swapActionGetConfidentialQuote
          : null,
      onSelectRecipient: () => unawaited(
        offersConfidential
            ? _reviewRecipientConfidentially(effectiveSelection)
            : _reviewRecipient(effectiveSelection),
      ),
      onAddToContacts: network == null
          ? () {}
          : () => setState(() => _payModal = _PayModalSurface.addContact),
    );
    final starting = _startingIntent || swapState.startSubmitting;
    final actions = switch (_wizardStep) {
      _PayWizardStep.amount => PayAmountAction(
        waitLabel: waitLabel,
        state: swapState,
        onContinue: () => _goToStep(_PayWizardStep.recipient),
        onRetryPricing: swapNotifier.retryPricing,
      ),
      _PayWizardStep.recipient =>
        recipientActions.visible ? recipientActions : null,
      _PayWizardStep.review =>
        quote == null
            ? swapState.quoteLoading
                  ? const _PayReviewLoadingAction()
                  : null
            : PayReviewAction(
                waitLabel: reviewWait,
                expired: swapState.quoteExpired,
                starting: starting,
                startBlockedReason: startBlockedReason,
                wrapBlockedReason: shortfall != null,
                onConfirm: _startIntent,
                onReviewAgain: () => unawaited(_openReview()),
              ),
    };

    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: NearIntentsServiceNoticeHost(
          direction: SwapDirection.zecToExternal,
          externalAsset: swapState.externalAsset,
          payMode: true,
          enabled: _wizardStep == _PayWizardStep.amount,
          blocked: _payModal != null,
          child: Stack(
            children: [
              PayWizardPage(
                scrollController: _scrollController,
                title: title,
                currentIndex: _wizardStep.index,
                backLabel: backLabel,
                onBack: starting
                    ? null
                    : () {
                        switch (_wizardStep) {
                          case _PayWizardStep.amount:
                            if (context.canPop()) {
                              context.pop();
                            } else {
                              context.go('/home');
                            }
                          case _PayWizardStep.recipient:
                            _goToStep(_PayWizardStep.amount);
                          case _PayWizardStep.review:
                            _goToStep(_PayWizardStep.recipient);
                        }
                      },
                headingTrailing: _wizardStep == _PayWizardStep.amount
                    ? _PaySlippageControl(
                        label: formatSwapSlippage(swapState.slippageBps),
                        confidential: swapState.confidential,
                        confidentialReveal: _confidentialReveal.value,
                        selected: _payModal == _PayModalSurface.slippage,
                        onTap: () => setState(
                          () => _payModal = _PayModalSurface.slippage,
                        ),
                      )
                    : null,
                actions: actions,
                onStepSelected: starting
                    ? null
                    : (index) => _goToStep(_PayWizardStep.values[index]),
                child: switch (_wizardStep) {
                  _PayWizardStep.amount => PayAmountStep(
                    waitDetails: wait?.details,
                    state: swapState,
                    controller: _amountController,
                    focusNode: _amountFocusNode,
                    onAmountChanged: swapNotifier.updateReceiveAmount,
                    onFiatAmountChanged: swapNotifier.updateReceiveAmountFiat,
                    onToggleFiatInputMode: () => swapNotifier
                        .toggleFiatInputMode(SwapAmountInputSide.receive),
                    onOpenAssetSelector: () => setState(
                      () => _payModal = _PayModalSurface.assetSelector,
                    ),
                  ),
                  _PayWizardStep.recipient => PayRecipientStep(
                    controller: _recipientController,
                    typedAddress: swapState.destinationText,
                    addressError: swapState.destinationAddressFormatIssue
                        ?.localizedMessage(context.l10n),
                    network: network,
                    contacts: contacts,
                    recents: recents,
                    busy: swapState.quoteLoading,
                    enabled:
                        swapState.externalAssetIsAvailable &&
                        !addressBookInitialLoading,
                    selectedContactId: swapState.userExternalContactId,
                    onAddressChanged: _handleAddressChanged,
                    onOpenScanner: () => setState(
                      () => _payModal = _PayModalSurface.addressScanner,
                    ),
                    onChooseRecipient: _chooseRecipient,
                  ),
                  _PayWizardStep.review =>
                    quote == null
                        ? const SizedBox(height: 428)
                        : PayReviewStep(
                            quote: quote,
                            recipientAddress: recipientAddress,
                            recipientContact: recipientContact,
                            payingFiatText: swapReviewFiatTextForAsset(
                              swapState,
                              quote: quote,
                              asset: quote.receiveAsset,
                              amount: quote.receiveAmount,
                            ),
                            convertedFiatText: swapReviewFiatTextForAsset(
                              swapState,
                              quote: quote,
                              asset: quote.sellAsset,
                              amount: quote.sellAmount,
                            ),
                            expiresInText: _expiresInText,
                            expired: swapState.quoteExpired,
                            starting: starting,
                            startBlockedReason: startBlockedReason,
                            startError: swapState.statusError?.text(
                              context.l10n,
                            ),
                            onShowFullAddress: () => setState(
                              () => _payModal = _PayModalSurface.verifyAddress,
                            ),
                            flowConnector: quote.confidential
                                ? const SwapConfidentialRouteConnector.pay(
                                    review: true,
                                  )
                                : null,
                            onConfirm: _startIntent,
                            onReviewAgain: () => unawaited(_openReview()),
                          ),
                },
              ),
              if (_payModal != null)
                AppPaneModalOverlay(
                  onDismiss: _closePayModal,
                  child: Material(
                    type: MaterialType.transparency,
                    child: switch (_payModal!) {
                      _PayModalSurface.assetSelector => SwapAssetSelectorModal(
                        assets: swapState.supportedExternalAssets,
                        selected: swapState.externalAsset,
                        onSelected: (asset) {
                          ref
                              .read(swapStateProvider.notifier)
                              .selectPayExternalAsset(
                                asset,
                                clearDestinationOnChainChange: true,
                              );
                          _closePayModal();
                        },
                      ),
                      _PayModalSurface.addressScanner => AddressQrScanModal(
                        resolve: addressScanResolver(
                          context.l10n,
                          network: network,
                        ),
                        onAddressScanned: _handleAddressScanned,
                        onCancel: _closePayModal,
                      ),
                      // The contact picker surface is mobile-only; the desktop
                      // wizard surfaces contacts inline on the recipient step.
                      _PayModalSurface.contactPicker => const SizedBox.shrink(),
                      _PayModalSurface.addContact =>
                        network == null
                            ? const SizedBox.shrink()
                            : PayAddContactModal(
                                network: network,
                                address: recipientAddress,
                                onCancel: _closePayModal,
                                onSave: (label, profilePictureId) =>
                                    _saveContact(
                                      network,
                                      label,
                                      profilePictureId,
                                    ),
                              ),
                      _PayModalSurface.slippage => SwapSlippageModal(
                        slippageBps: swapState.slippageBps,
                        paymentMode: true,
                        confidential: swapState.confidential,
                        onSubmitted: (slippageBps, confidential) {
                          ref
                              .read(swapStateProvider.notifier)
                              .updateQuoteSettings(
                                slippageBps: slippageBps,
                                confidential: confidential,
                              );
                          _closePayModal();
                        },
                        onCancel: _closePayModal,
                      ),
                      _PayModalSurface.verifyAddress => VerifyAddressModal(
                        address: recipientAddress,
                        variant: recipientContact == null
                            ? VerifyAddressModalVariant.unknown
                            : VerifyAddressModalVariant.knownContact,
                        unknownAddressKind:
                            VerifyAddressModalAddressKind.external,
                        contactName: recipientContact?.label,
                        contactProfilePictureId:
                            recipientContact?.profilePictureId,
                        onClose: _closePayModal,
                      ),
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Slippage affordance right of the amount-step title — same anatomy as the
/// swap composer's `_SlippageControl`.
class _PaySlippageControl extends StatelessWidget {
  const _PaySlippageControl({
    required this.label,
    required this.confidential,
    required this.confidentialReveal,
    required this.selected,
    required this.onTap,
  });

  final String label;

  /// Marks the button while the confidential route is set inside it.
  final bool confidential;
  final int confidentialReveal;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: const ValueKey('pay_slippage_button'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 24,
          alignment: Alignment.center,
          padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
          decoration: BoxDecoration(
            color: selected
                ? colors.state.selectedOpacity
                : colors.background.ground.withValues(alpha: 0),
            borderRadius: BorderRadius.circular(AppRadii.full),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwapConfidentialIcon(
                on: confidential,
                reveal: confidentialReveal,
                labeled: confidential,
              ),
              const SizedBox(width: AppSpacing.xxs),
              Text(
                label,
                style: AppTypography.labelLarge.copyWith(
                  fontWeight: FontWeight.w400,
                  color: colors.text.secondary,
                ),
              ),
              const SizedBox(width: AppSpacing.xxs),
              AppIcon(AppIcons.cog, size: 16, color: colors.icon.muted),
            ],
          ),
        ),
      ),
    );
  }
}

class _PayReviewLoadingAction extends StatelessWidget {
  const _PayReviewLoadingAction();

  @override
  Widget build(BuildContext context) {
    return AppButton(
      key: const ValueKey('pay_review_refreshing_button'),
      onPressed: null,
      minWidth: 196,
      child: Text(context.l10n.payRefreshingQuote),
    );
  }
}
