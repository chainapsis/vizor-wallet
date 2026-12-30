// ignore_for_file: depend_on_referenced_packages
// widgetbook is dev-only; see `widgetbook.dart` for the boundary.

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:widgetbook/widgetbook.dart';

import '../src/core/layout/app_desktop_shell.dart';
import '../src/core/layout/app_form_factor.dart';
import '../src/core/layout/app_pane_scroll_scaffold.dart';
import '../src/core/layout/mobile/app_mobile_sheet.dart';
import '../src/core/layout/mobile/mobile_top_nav.dart';
import '../src/core/profile_pictures.dart';
import '../src/core/theme/app_theme.dart';
import '../src/core/widgets/app_back_link.dart';
import '../src/core/widgets/app_icon.dart';
import '../src/core/widgets/app_pane_modal_overlay.dart';
import '../src/core/widgets/app_profile_picture.dart';
import '../src/features/address_book/models/address_book_contact.dart';
import '../src/features/address_book/models/address_format_validator.dart';
import '../src/features/pay/models/pay_recent_recipients.dart';
import '../src/features/pay/widgets/mobile/mobile_pay_amount_step.dart';
import '../src/features/pay/widgets/mobile/mobile_pay_recipient_step.dart';
import '../src/features/pay/widgets/mobile/mobile_pay_review_content.dart';
import '../src/features/pay/widgets/pay_add_contact_modal.dart';
import '../src/features/pay/widgets/pay_amount_step.dart';
import '../src/features/pay/widgets/pay_recipient_step.dart';
import '../src/features/pay/widgets/pay_review_step.dart';
import '../src/features/pay/widgets/pay_wizard_page.dart';
import '../src/features/swap/models/swap_models.dart';
import '../src/features/swap/models/swap_activity_status_mapper.dart';
import '../src/features/swap/models/swap_intent_presentation_mapper.dart';
import '../src/features/swap/models/swap_status_presentation.dart';
import '../src/features/swap/widgets/mobile/mobile_swap_review_header.dart';
import '../src/features/swap/widgets/mobile/mobile_swap_status_content.dart';
import '../src/features/swap/widgets/pay_activity_status_content.dart';
import '../src/features/swap/widgets/swap_asset_picker.dart';
import '../src/core/l10n/l10n.dart';
import 'confidential_quote_feedback.dart';
import '../src/features/swap/widgets/swap_confidential_ui.dart';
import '../src/features/swap/widgets/mobile/mobile_swap_slippage_stepper_modal.dart';
import '../src/features/swap/widgets/swap_slippage_modal.dart';

part 'confidential_pay_use_cases.dart';

const _previewWindowSize = Size(1080, 720);
const _contactAddress = '0x52908400098527886E0F7030069857D2E4169EE7';
const _newRecipientAddress = '0x1234567890123456789012345678901234567890';
const _recipientQuoteError =
    'This route or address was rejected.\n'
    'Edit the details and request a new quote.';

Widget buildPayAmountUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayAmountPreview());
}

Widget buildPayAmountEmptyUnfocusedUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayAmountPreview(focused: false));
}

Widget buildPayAmountValueFocusedUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayAmountPreview(initialAmount: '25'));
}

Widget buildPayAmountValueUnfocusedUseCase(BuildContext context) {
  return const _PayDesktopFrame(
    child: _PayAmountPreview(initialAmount: '25', focused: false),
  );
}

Widget buildPayAmountPriceUnavailableUseCase(BuildContext context) {
  return const _PayDesktopFrame(
    child: _PayAmountPreview(
      initialAmount: '25',
      focused: false,
      priceUnavailable: true,
    ),
  );
}

Widget buildPayRecipientUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayRecipientPreview());
}

Widget buildPayRecipientNewAddressUseCase(BuildContext context) {
  return const _PayDesktopFrame(
    child: _PayRecipientPreview(initialAddress: _newRecipientAddress),
  );
}

Widget buildPayRecipientQuoteErrorUseCase(BuildContext context) {
  return const _PayDesktopFrame(
    child: _PayRecipientPreview(
      initialAddress: _newRecipientAddress,
      quoteError: _recipientQuoteError,
    ),
  );
}

Widget buildPayReviewUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayReviewPreview(expired: false));
}

Widget buildPayReviewExpiredUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayReviewPreview(expired: true));
}

Widget buildPayAssetSelectorUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayAssetSelectorPreview());
}

Widget buildPayAddContactUseCase(BuildContext context) {
  return const _PayDesktopFrame(child: _PayAddContactPreview());
}

Widget buildPayInProgressUseCase(BuildContext context) {
  return const _PayDesktopFrame(
    child: _PayStatusPreview(phase: PayActivityStatusPhase.inProgress),
  );
}

Widget buildPayCompletedUseCase(BuildContext context) {
  return const _PayDesktopFrame(
    child: _PayStatusPreview(phase: PayActivityStatusPhase.completed),
  );
}

Widget buildPayFailedOrRefundedUseCase(BuildContext context) {
  final scenario = context.knobs.object.dropdown<_PayFailureScenario>(
    label: 'Outcome',
    options: _PayFailureScenario.values,
    initialOption: _PayFailureScenario.failed,
    labelBuilder: (scenario) => scenario.label,
  );
  return _PayDesktopFrame(child: _PayStatusPreview(phase: scenario.phase));
}

Widget buildPayFailedCaptureUseCase(BuildContext context) =>
    const _PayDesktopFrame(
      child: _PayStatusPreview(phase: PayActivityStatusPhase.failed),
    );

Widget buildPayRefundedCaptureUseCase(BuildContext context) =>
    const _PayDesktopFrame(
      child: _PayStatusPreview(phase: PayActivityStatusPhase.refunded),
    );

enum _PayFailureScenario {
  failed('Failed · no refund', PayActivityStatusPhase.failed),
  refunded('Refunded · amount recorded', PayActivityStatusPhase.refunded);

  const _PayFailureScenario(this.label, this.phase);

  final String label;
  final PayActivityStatusPhase phase;
}

class _PayDesktopFrame extends StatelessWidget {
  const _PayDesktopFrame({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox.fromSize(
        size: _previewWindowSize,
        child: AppDesktopShell(
          sidebar: const _PayPreviewSidebar(),
          pane: AppDesktopPane(padding: EdgeInsets.zero, child: child),
        ),
      ),
    );
  }
}

class _PayAmountPreview extends StatefulWidget {
  const _PayAmountPreview({
    this.initialAmount = '',
    this.focused = true,
    this.priceUnavailable = false,
  });

  final String initialAmount;
  final bool focused;
  final bool priceUnavailable;

  @override
  State<_PayAmountPreview> createState() => _PayAmountPreviewState();
}

class _PayAmountPreviewState extends State<_PayAmountPreview> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  late SwapState _state;

  @override
  void initState() {
    super.initState();
    _state = SwapState(
      direction: SwapDirection.zecToExternal,
      quoteMode: SwapQuoteMode.exactOutput,
      amountText: '',
      receiveAmountText: widget.initialAmount,
      receiveFiatText: '',
      destinationText: '',
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: const [],
      pricingLoadFailed: widget.priceUnavailable,
      payMode: true,
    );
    _controller = TextEditingController(text: _state.receiveAmountText);
    _focusNode = FocusNode(
      debugLabel: 'WidgetbookPayAmount',
      canRequestFocus: widget.focused,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _toggleFiatMode() {
    final switchToFiat =
        _state.receiveAmountInputMode == SwapAmountInputMode.token;
    setState(() {
      _state = _state.copyWith(
        receiveAmountInputMode: switchToFiat
            ? SwapAmountInputMode.fiat
            : SwapAmountInputMode.token,
        receiveAmountText: '12',
        receiveFiatText: switchToFiat ? '840.00' : '',
      );
      _controller.value = TextEditingValue(
        text: switchToFiat ? '840.00' : '12',
        selection: TextSelection.collapsed(offset: switchToFiat ? 6 : 2),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return PayWizardPage(
      title: 'Pay in USDC',
      currentIndex: 0,
      backLabel: 'Home',
      onBack: () {},
      headingTrailing: const _PreviewSlippageControl(),
      actions: PayAmountAction(
        state: _state,
        onContinue: () {},
        onRetryPricing: () {},
      ),
      child: PayAmountStep(
        state: _state,
        controller: _controller,
        focusNode: _focusNode,
        onAmountChanged: (value) =>
            setState(() => _state = _state.copyWith(receiveAmountText: value)),
        onFiatAmountChanged: (value) =>
            setState(() => _state = _state.copyWith(receiveFiatText: value)),
        onToggleFiatInputMode: _toggleFiatMode,
        onOpenAssetSelector: () {},
      ),
    );
  }
}

class _PayRecipientPreview extends StatefulWidget {
  const _PayRecipientPreview({this.initialAddress = '', this.quoteError});

  final String initialAddress;
  final String? quoteError;

  @override
  State<_PayRecipientPreview> createState() => _PayRecipientPreviewState();
}

class _PayRecipientPreviewState extends State<_PayRecipientPreview> {
  late final TextEditingController _controller;
  late String _typedAddress;

  @override
  void initState() {
    super.initState();
    _typedAddress = widget.initialAddress;
    _controller = TextEditingController(text: _typedAddress);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _selectAddress(PayRecipientSelection selection) {
    final address = selection.address;
    setState(() {
      _typedAddress = address;
      _controller.value = TextEditingValue(
        text: address,
        selection: TextSelection.collapsed(offset: address.length),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final issue = _typedAddress.isEmpty
        ? null
        : addressFormatIssue(
            AddressBookNetwork.ethereum,
            _typedAddress,
          )?.localizedMessage(context.l10n);
    final actions = PayRecipientActions(
      typedAddress: _typedAddress,
      addressError: issue,
      contacts: _previewContacts,
      busy: false,
      quoteError: widget.quoteError,
      onSelectRecipient: () {},
      onAddToContacts: () {},
    );
    return PayWizardPage(
      title: 'Select Recipient',
      currentIndex: 1,
      backLabel: 'Amount',
      onBack: () {},
      actions: actions.visible ? actions : null,
      onStepSelected: (_) {},
      child: PayRecipientStep(
        controller: _controller,
        typedAddress: _typedAddress,
        addressError: issue,
        network: AddressBookNetwork.ethereum,
        contacts: _previewContacts,
        recents: _previewRecents,
        busy: false,
        onAddressChanged: (value) => setState(() => _typedAddress = value),
        onOpenScanner: () {},
        onChooseRecipient: _selectAddress,
      ),
    );
  }
}

class _PayReviewPreview extends StatelessWidget {
  const _PayReviewPreview({required this.expired});

  final bool expired;

  @override
  Widget build(BuildContext context) {
    return PayWizardPage(
      title: 'Review Payment',
      currentIndex: 2,
      backLabel: 'Recipient',
      onBack: () {},
      onStepSelected: (_) {},
      actions: PayReviewAction(
        expired: expired,
        starting: false,
        startBlockedReason: null,
        onConfirm: () {},
        onReviewAgain: () {},
      ),
      child: PayReviewStep(
        quote: _previewQuote,
        recipientAddress: _contactAddress,
        recipientContact: _previewContacts.first,
        payingFiatText: r'$990.10',
        convertedFiatText: r'$100.10',
        expiresInText: expired ? null : '1:30',
        expired: expired,
        starting: false,
        startBlockedReason: null,
        startError: null,
        onShowFullAddress: () {},
        onConfirm: () {},
        onReviewAgain: () {},
      ),
    );
  }
}

class _PayAssetSelectorPreview extends StatelessWidget {
  const _PayAssetSelectorPreview();

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const _PayAmountPreview(),
        AppPaneModalOverlay(
          onDismiss: () {},
          child: SwapAssetPicker(
            assets: swapExternalAssets,
            selected: SwapAsset.usdc,
            receiving: true,
            onSelected: (_) {},
            onClose: () {},
          ),
        ),
      ],
    );
  }
}

class _PayAddContactPreview extends StatelessWidget {
  const _PayAddContactPreview();

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const _PayRecipientPreview(initialAddress: _newRecipientAddress),
        AppPaneModalOverlay(
          onDismiss: () {},
          child: PayAddContactModal(
            network: AddressBookNetwork.ethereum,
            address: _newRecipientAddress,
            onCancel: () {},
            onSave: (_, _) async {},
          ),
        ),
      ],
    );
  }
}

class _PayStatusPreview extends StatefulWidget {
  const _PayStatusPreview({required this.phase});

  final PayActivityStatusPhase phase;

  @override
  State<_PayStatusPreview> createState() => _PayStatusPreviewState();
}

class _PayStatusPreviewState extends State<_PayStatusPreview> {
  SwapStatusTab _activeTab = SwapStatusTab.progress;
  PayActivityStatusPhase get phase => widget.phase;

  @override
  Widget build(BuildContext context) {
    final failurePresentation = switch (phase) {
      PayActivityStatusPhase.failed || PayActivityStatusPhase.refunded =>
        _payFailurePresentation(context.l10n, phase),
      _ => null,
    };
    return AppPaneScrollScaffold(
      toolbar: AppPaneToolbar(
        leading: AppBackLink(label: 'Activity', minWidth: 60, onTap: () {}),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: PayActivityStatusContent(
          status:
              failurePresentation?.payStatus ??
              PayActivityStatusPresentation(
                phase: phase,
                timestampText: '25 May, 13:30',
                txIdText: '0123123124512512',
                convertedFromText: '2.45125 ZEC',
                // Synthetic Figma fixture. Production shows this only after the
                // matching ZEC deposit transaction is confirmed in wallet history.
                transactionFeeText: '0.012 ZEC',
              ),
          amountAsset: SwapAsset.usdc,
          amountText: failurePresentation?.receiveAmountText ?? '990 USDC',
          amountFiatText: failurePresentation?.receiveFiatText ?? r'$990.12',
          recipientAddress: _newRecipientAddress,
          onShowFullAddress: () {},
          onOpenExplorer: () {},
          progressPresentation: phase == PayActivityStatusPhase.inProgress
              ? _payProgressPresentation(context.l10n)
              : null,
          activeTab: _activeTab,
          onTabChanged: (tab) => setState(() => _activeTab = tab),
        ),
      ),
    );
  }
}

SwapActivityStatusPresentation _payProgressPresentation(AppLocalizations l10n) {
  const intent = SwapIntent(
    id: 'widgetbook-pay-progress',
    pair: 'ZEC -> USDC',
    sellAmount: '2.45125 ZEC',
    receiveEstimate: '990 USDC',
    provider: 'NEAR Intents',
    status: SwapIntentStatus.processing,
    nextAction: 'Payment is processing',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: '0123123124512512',
    oneClickRecipient: _newRecipientAddress,
    payMode: true,
  );
  return swapActivityStatusPresentationForIntent(
    l10n,
    const SwapState(
      direction: SwapDirection.zecToExternal,
      amountText: '',
      receiveAmountText: '',
      destinationText: '',
      externalAsset: SwapAsset.usdc,
      reviewVisible: false,
      intents: [intent],
    ),
    intent,
  );
}

SwapActivityStatusPresentation _payFailurePresentation(
  AppLocalizations l10n,
  PayActivityStatusPhase phase,
) {
  final refunded = phase == PayActivityStatusPhase.refunded;
  final rawIntent = SwapIntent(
    id: 'widgetbook-pay-failure',
    pair: 'ZEC -> USDC',
    sellAmount: '2.45125 ZEC',
    receiveEstimate: '990 USDC',
    provider: 'NEAR Intents',
    status: SwapIntentStatus.failed,
    nextAction: 'Payment failed',
    providerStatusRaw: 'FAILED',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: '0123123124512512',
    oneClickRecipient: _newRecipientAddress,
    oneClickRefundTo: 'u1widgetbookpayrefundaddress',
    providerRefundInfo: SwapProviderRefundInfo(
      depositedAmountText: '2.45125 ZEC',
      refundedAmountText: refunded ? '2.45115 ZEC' : '0 ZEC',
      recordedRefundFeeText: refunded ? '0.0001 ZEC' : null,
    ),
    fiatValueBasis: SwapFiatValueBasis(
      sellUsdUnitPrice: 990.12 / 2.45125,
      receiveUsdUnitPrice: 990.12 / 990,
      capturedAt: DateTime.utc(2026, 5, 25, 13, 30),
    ),
    payMode: true,
    createdAt: DateTime.utc(2026, 5, 25, 13, 30),
    completedAt: DateTime.utc(2026, 5, 25, 13, 30),
  );
  final intent = swapIntentsFromRecords([
    SwapIntentRecord.fromIntent(rawIntent),
  ]).single;
  final state = SwapState(
    direction: SwapDirection.zecToExternal,
    quoteMode: SwapQuoteMode.exactOutput,
    amountText: '',
    receiveAmountText: '',
    receiveFiatText: '',
    destinationText: '',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: [intent],
    payMode: true,
  );
  return swapActivityStatusPresentationForIntent(l10n, state, intent);
}

class _PreviewSlippageControl extends StatelessWidget {
  const _PreviewSlippageControl();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 24,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '2%',
            style: AppTypography.labelLarge.copyWith(
              fontWeight: FontWeight.w400,
              color: context.colors.text.secondary,
            ),
          ),
          const SizedBox(width: AppSpacing.xxs),
          AppIcon(AppIcons.cog, size: 16, color: context.colors.icon.muted),
        ],
      ),
    );
  }
}

class _PayPreviewSidebar extends StatelessWidget {
  const _PayPreviewSidebar();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppDesktopSidebarSurface(
      glass: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _PreviewAccountHeader(),
            const SizedBox(height: AppSpacing.md),
            const AppSidebarItem(label: 'Home', iconName: AppIcons.home),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Swap',
              iconName: AppIcons.swapArrows,
              onTap: () {},
            ),
            const SizedBox(height: AppSpacing.xs),
            const AppSidebarItem(
              label: 'Pay',
              iconName: AppIcons.paid,
              active: true,
            ),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Vote',
              iconName: AppIcons.vote,
              onTap: () {},
            ),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Activity',
              iconName: AppIcons.history,
              onTap: () {},
            ),
            const Spacer(),
            AppSidebarItem(
              label: 'Settings',
              iconName: AppIcons.cog,
              onTap: () {},
            ),
            const SizedBox(height: AppSpacing.xs),
            AppSidebarItem(
              label: 'Sign out',
              iconName: AppIcons.logOut,
              onTap: () {},
            ),
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              height: 20,
              child: Row(
                children: [
                  Container(
                    width: 5,
                    decoration: BoxDecoration(
                      color: colors.sync.lightSuccess,
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(AppRadii.full),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    '34% Syncing…',
                    style: AppTypography.labelLarge.copyWith(
                      color: colors.sync.textSyncing,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewAccountHeader extends StatelessWidget {
  const _PreviewAccountHeader();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          const AppProfilePicture(
            profilePictureId: kDefaultProfilePictureId,
            size: AppProfilePictureSize.large,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Username',
                  style: AppTypography.labelLarge.copyWith(
                    color: colors.text.accent,
                  ),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  '142.23 ZEC',
                  style: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.w400,
                    color: colors.text.secondary,
                  ),
                ),
              ],
            ),
          ),
          AppIcon(AppIcons.copy, size: 16, color: colors.icon.muted),
        ],
      ),
    );
  }
}

final _previewContacts = [
  const AddressBookContact(
    id: 'mike',
    label: 'Mike',
    network: AddressBookNetwork.ethereum,
    address: _contactAddress,
    profilePictureId: 'pfp-01',
    createdAtMs: 0,
    updatedAtMs: 0,
  ),
  const AddressBookContact(
    id: 'contact-label',
    label: 'Contact label',
    network: AddressBookNetwork.ethereum,
    address: _contactAddress,
    profilePictureId: 'pfp-02',
    createdAtMs: 0,
    updatedAtMs: 0,
  ),
];

final _previewRecents = [
  PayRecentRecipient(
    address: _contactAddress,
    contactId: 'mike',
    amountText: '-24 USDC',
    lastUsedAt: DateTime.now().subtract(const Duration(days: 2)),
  ),
  PayRecentRecipient(
    address: _contactAddress,
    contactId: 'contact-label',
    amountText: '-18.50 USDC',
    lastUsedAt: DateTime.now().subtract(const Duration(days: 3)),
  ),
  PayRecentRecipient(
    address: '0x3333333333333333333333333333333333333333',
    amountText: '-12 USDC',
    lastUsedAt: DateTime(2026, 5, 14),
  ),
];

final _previewQuote = SwapQuote(
  direction: SwapDirection.zecToExternal,
  sellAsset: SwapAsset.zec,
  receiveAsset: SwapAsset.usdc,
  externalAsset: SwapAsset.usdc,
  mode: SwapQuoteMode.exactOutput,
  sellAmount: 2.124512,
  receiveAmount: 990,
  minimumReceiveAmount: 990,
  providerLabel: 'NEAR Intents',
  feeLabel: 'Included in shown rate',
  expiryLabel: '1:30',
  sellAmountTextOverride: '2.124512',
  receiveEstimateTextOverride: '990 USDC',
  minimumReceiveTextOverride: '990 USDC',
  depositInstruction: const SwapDepositInstruction(
    asset: SwapAsset.zec,
    address: 'widgetbook-zec-deposit',
    expiresInLabel: '1:30',
    reuseWarning: 'Do not reuse this address',
  ),
);
