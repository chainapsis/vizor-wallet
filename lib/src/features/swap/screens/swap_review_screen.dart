import '../../../core/l10n/l10n.dart';
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../send/models/send_funding.dart';
import '../../send/widgets/spendable_wait_breakdown.dart';
import 'package:go_router/go_router.dart';

import '../../../core/formatting/zec_amount.dart';
import '../../../core/layout/app_desktop_shell.dart';
import '../../../core/layout/app_layout.dart';
import '../../../core/layout/app_main_sidebar.dart';
import '../../../core/layout/app_pane_scroll_scaffold.dart';
import '../../../core/navigation/external_action_guard_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/app_copy_feedback.dart';
import '../../../core/widgets/app_back_link.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/account_provider.dart';
import '../../address_book/providers/address_book_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../providers/swap_funding_balance_provider.dart';
import '../models/swap_activity_navigation.dart';
import '../models/swap_fiat_amount.dart';
import '../models/swap_fiat_value_formatting.dart';
import '../models/swap_models.dart';
import '../providers/swap_state_provider.dart';
import '../widgets/swap_confidential_ui.dart';
import '../widgets/swap_review_page_content.dart';

class SwapReviewScreen extends ConsumerStatefulWidget {
  const SwapReviewScreen({this.payMode = false, super.key});

  final bool payMode;

  @override
  ConsumerState<SwapReviewScreen> createState() => _SwapReviewScreenState();
}

class _SwapReviewScreenState extends ConsumerState<SwapReviewScreen> {
  final _toastOverlayContextKey = GlobalKey();
  var _hadReviewState = false;
  var _startingIntent = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(appLayoutProvider.notifier).setMode(AppLayoutMode.large);
    });
  }

  void _copyAddress(String value) {
    final address = value.trim();
    if (address.isEmpty) return;
    final toastContext = _toastOverlayContextKey.currentContext;
    if (toastContext == null || !toastContext.mounted) return;
    copyTextWithToast(
      toastContext,
      text: address,
      toastMessage: toastContext.l10n.commonAddressCopied,
    );
  }

  void _returnToSwap() {
    ref.read(swapStateProvider.notifier).cancelReviewQuote();
    context.go(widget.payMode ? '/pay' : '/swap');
  }

  void _reviewAgain() {
    unawaited(() async {
      await ref
          .read(swapStateProvider.notifier)
          .showReview(preserveCurrentReview: true);
      if (!mounted) return;
      final next = ref.read(swapStateProvider);
      if (!next.reviewVisible ||
          next.reviewQuote == null ||
          next.reviewAddressPlan == null) {
        context.go(widget.payMode ? '/pay' : '/swap');
      }
    }());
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
        final returnTarget = widget.payMode
            ? SwapActivityReturnTarget.pay
            : SwapActivityReturnTarget.swap;
        switch (result) {
          case SwapStartedActivity(:final intentId):
            context.go(
              swapActivityDetailUri(
                intentId: intentId,
                returnTarget: returnTarget,
              ).toString(),
            );
          case SwapStartedHardwareSigning(:final intentId):
            context.go(
              swapActivityDetailUri(
                intentId: intentId,
                returnTarget: returnTarget,
                autoSignZecDeposit: true,
              ).toString(),
            );
        }
      } finally {
        lease.releaseAfterNavigation();
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final swapState = ref.watch(swapStateProvider);
    final quote = swapState.reviewQuote;
    final addressPlan = swapState.reviewAddressPlan;
    if (!swapState.reviewVisible || quote == null || addressPlan == null) {
      if (!_hadReviewState || !_startingIntent) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) context.go(widget.payMode ? '/pay' : '/swap');
        });
      }
      return const SizedBox.shrink();
    }
    _hadReviewState = true;

    final activeAccountUuid = ref.watch(
      accountProvider.select((value) => value.value?.activeAccountUuid),
    );
    final funding = ref.watch(
      swapFundingBalanceProvider((
        accountUuid: swapState.reviewAccountUuid ?? activeAccountUuid,
        oneTimeRefund:
            addressPlan.oneTimeZecAddress && quote.direction.sendsZec,
      )),
    );
    bool exceeds(BigInt available) =>
        swapReviewQuoteExceedsAvailableZec(quote, available);
    final privacyModeEnabled = ref.watch(privacyModeProvider);
    final reviewWait = swapReviewWaitLabel(
      context,
      ref,
      swapState,
      activeAccountUuid,
      funding.spendable,
    );
    final startBlockedReason = reviewWait != null || swapState.quoteExpired
        ? null
        : swapIronwoodOnlyShortfallMessage(
                context.l10n,
                funding,
                exceeds,
                payment: widget.payMode,
                privacyModeEnabled: privacyModeEnabled,
              ) ??
              (exceeds(funding.spendable)
                  ? widget.payMode
                        ? context.l10n.commonPayInsufficientZec
                        : context.l10n.swapReviewInsufficientZecSwap
                  : null);

    final starting = _startingIntent || swapState.startSubmitting;
    return AppDesktopShell(
      sidebar: const AppMainSidebar(),
      pane: AppDesktopPane(
        padding: EdgeInsets.zero,
        child: Stack(
          fit: StackFit.expand,
          children: [
            AppPaneScrollScaffold(
              toolbar: AppPaneToolbar(
                leading: starting
                    ? const SizedBox.shrink()
                    : AppBackLink(
                        label: widget.payMode
                            ? context.l10n.swapReviewBackPay
                            : context.l10n.swapPageTitle,
                        minWidth: 60,
                        onTap: _returnToSwap,
                      ),
              ),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              child: Align(
                alignment: Alignment.topCenter,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwapReviewPageContent(
                      quote: quote,
                      addressPlan: addressPlan,
                      addressBookContacts:
                          ref.watch(addressBookProvider).value?.contacts ??
                          const [],
                      userExternalContactId: swapState.userExternalContactId,
                      expired: swapState.quoteExpired,
                      amountWarning: swapState.reviewAmountDifferenceWarning(
                        context.l10n,
                      ),
                      startError: swapState.statusError?.text(context.l10n),
                      startBlockedReason: startBlockedReason,
                      payFiatTextOverride: swapReviewFiatTextForAsset(
                        swapState,
                        quote: quote,
                        asset: quote.sellAsset,
                        amount: quote.sellAmount,
                      ),
                      receiveFiatTextOverride: swapReviewFiatTextForAsset(
                        swapState,
                        quote: quote,
                        asset: quote.receiveAsset,
                        amount: quote.receiveAmount,
                      ),
                      payMode: widget.payMode,
                      flowConnector: quote.confidential
                          ? const SwapConfidentialRouteConnector.swap()
                          : null,
                      onCopy: _copyAddress,
                    ),
                    const SizedBox(height: AppSpacing.base),
                    SwapReviewPageActions(
                      waitLabel: reviewWait,
                      expired: swapState.quoteExpired,
                      starting: starting,
                      startBlockedReason: startBlockedReason,
                      sendsZec: quote.direction.sendsZec,
                      payMode: widget.payMode,
                      receiveAmountText: quote.receiveEstimateText,
                      onReviewAgain: _reviewAgain,
                      onCancelReview: _returnToSwap,
                      onStartIntent: _startIntent,
                    ),
                  ],
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: AppToastHost(
                  key: const ValueKey('swap_review_toast_host'),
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

/// Shared with the mobile review screen.
String? swapReviewFiatTextForAsset(
  SwapState state, {
  required SwapQuote quote,
  required SwapAsset asset,
  required double amount,
}) {
  final usdValue =
      _reviewQuoteUsdValueForAsset(quote, asset: asset, amount: amount) ??
      swapUsdValueForAsset(state, asset: asset, amount: amount);
  return usdValue == null ? null : swapFormatCompactFiatValue(usdValue);
}

double? _reviewQuoteUsdValueForAsset(
  SwapQuote quote, {
  required SwapAsset asset,
  required double amount,
}) {
  final basis = quote.fiatValueBasis;
  if (basis == null) return null;
  if (asset == quote.sellAsset || asset.hasSameMarketAs(quote.sellAsset)) {
    return basis.sellUsdValue(amount);
  }
  if (asset == quote.receiveAsset ||
      asset.hasSameMarketAs(quote.receiveAsset)) {
    return basis.receiveUsdValue(amount);
  }
  return null;
}

BigInt? _reviewZatoshi(SwapQuote quote) => quote.direction.sendsZec
    ? parseZecAmount(quote.sellAmountText.split(' ').first.trim())
    : null;

/// Keep the locked quote and its original refund policy during review.
String? swapReviewWaitLabel(
  BuildContext context,
  WidgetRef ref,
  SwapState state,
  String? activeAccount,
  BigInt available,
) {
  final quote = state.reviewQuote;
  if (quote == null ||
      state.quoteExpired ||
      !swapReviewQuoteExceedsAvailableZec(quote, available)) {
    return null;
  }
  return FundingWait.watch(
    ref,
    state.reviewAccountUuid ?? activeAccount,
    available,
    funding: state.reviewAddressPlan?.oneTimeZecAddress == true
        ? SendFunding.ironwood
        : SendFunding.shielded,
  )?.label(context, _reviewZatoshi(quote));
}

/// Shared with the mobile review screen.
bool swapReviewQuoteExceedsAvailableZec(
  SwapQuote quote,
  BigInt availableZatoshi,
) {
  final amount = _reviewZatoshi(quote);
  if (amount == null || amount <= BigInt.zero) return false;
  return amount >= availableZatoshi;
}
