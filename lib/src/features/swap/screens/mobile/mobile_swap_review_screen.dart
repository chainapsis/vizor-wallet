import '../../../../core/l10n/l10n.dart';
import '../../../../core/navigation/mobile_sidebar_exit.dart';
import '../../../../core/navigation/mobile_destinations.dart';
import 'dart:async';

import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/layout/mobile/mobile_bottom_safe_area.dart';
import '../../../../core/layout/mobile/mobile_sticky_bottom_action.dart';
import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/profile_pictures.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../providers/account_provider.dart';
import '../../../../providers/privacy_mode_provider.dart';
import '../../../address_book/models/address_book_contact.dart';
import '../../../pay/widgets/mobile/mobile_pay_review_content.dart';
import '../../../pay/models/pay_recent_recipients.dart';
import '../../../address_book/providers/address_book_provider.dart';
import '../../providers/swap_funding_balance_provider.dart';
import '../../domain/swap_direction.dart';
import '../../domain/swap_quote.dart';
import '../../models/swap_activity_navigation.dart';
import '../../models/swap_state.dart';
import '../../providers/swap_state_provider.dart';
import '../../widgets/mobile/mobile_swap_review_content.dart';
import '../../widgets/swap_confidential_ui.dart';
import '../swap_review_screen.dart'
    show
        swapReviewFiatTextForAsset,
        swapReviewQuoteExceedsAvailableZec,
        swapReviewWaitLabel;
import 'mobile_swap_keystone_sign_screen.dart';
import 'mobile_swap_ledger_sign_screen.dart';

const _keystoneSigningReviewInactiveDelay = Duration(milliseconds: 500);

/// Mobile swap review — hosts the shared review content (a 400 pt
/// surface that fits the phone; smaller devices scale down) with the
/// same quote/start orchestration as the desktop review screen.
class MobileSwapReviewScreen extends ConsumerStatefulWidget {
  const MobileSwapReviewScreen({
    this.payMode = false,
    this.recipientSelection,
    super.key,
  });

  final bool payMode;
  final PayRecipientSelection? recipientSelection;

  @override
  ConsumerState<MobileSwapReviewScreen> createState() =>
      _MobileSwapReviewScreenState();
}

class _MobileSwapReviewScreenState
    extends ConsumerState<MobileSwapReviewScreen> {
  var _hadReviewState = false;
  var _startingIntent = false;
  var _startIntentInFlight = false;
  SwapState? _startingReviewSnapshot;
  var _keystoneSigningReviewInactive = false;
  int _sidebarExitGeneration = 0;
  Timer? _expiryTimer;
  DateTime? _expiryDeadline;
  Duration? _expiryRemaining;

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }

  String? _accountLabelFor(AccountState? accountState, String? accountUuid) {
    if (accountUuid == null || accountUuid.trim().isEmpty) return null;
    for (final account in accountState?.accounts ?? const <AccountInfo>[]) {
      if (account.uuid == accountUuid) return account.name;
    }
    return null;
  }

  String _accountProfilePictureIdFor(
    AccountState? accountState,
    String? accountUuid,
  ) {
    if (accountUuid == null || accountUuid.trim().isEmpty) {
      return kDefaultProfilePictureId;
    }
    for (final account in accountState?.accounts ?? const <AccountInfo>[]) {
      if (account.uuid == accountUuid) return account.profilePictureId;
    }
    return kDefaultProfilePictureId;
  }

  void _returnToSwap() {
    ref.read(swapStateProvider.notifier).cancelReviewQuote();
    if (widget.payMode && context.canPop()) {
      context.pop();
      return;
    }
    context.go(widget.payMode ? '/pay' : '/swap');
  }

  void _ensureExpiryTicker(SwapQuote? quote) {
    final deadline = quote?.actionDeadline;
    if (deadline == _expiryDeadline) return;
    _expiryDeadline = deadline;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    _expiryRemaining = deadline?.difference(DateTime.now());
    if (deadline == null) return;
    if (_expiryRemaining! <= Duration.zero) {
      final generation = _sidebarExitGeneration;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _sidebarExitGeneration) {
          ref.read(swapStateProvider.notifier).expireReviewQuote();
        }
      });
      return;
    }
    _expiryTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final remaining = deadline.difference(DateTime.now());
      setState(() => _expiryRemaining = remaining);
      if (remaining <= Duration.zero) {
        ref.read(swapStateProvider.notifier).expireReviewQuote();
        _expiryTimer?.cancel();
        _expiryTimer = null;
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

  void _reviewAgain() {
    final generation = _sidebarExitGeneration;
    unawaited(() async {
      await ref
          .read(swapStateProvider.notifier)
          .showReview(preserveCurrentReview: true);
      if (!mounted || generation != _sidebarExitGeneration) return;
      final next = ref.read(swapStateProvider);
      if (!next.reviewVisible ||
          next.reviewQuote == null ||
          next.reviewAddressPlan == null) {
        if (!widget.payMode) {
          context.go('/swap');
        } else if (context.canPop()) {
          context.pop();
        } else {
          context.go(
            '/pay',
            extra: const PayComposerNavigationArgs(
              preservePreparedComposer: true,
            ),
          );
        }
      }
    }());
  }

  void _startIntent() {
    if (_startIntentInFlight) return;
    unawaited(() async {
      final reviewSnapshot = ref.read(swapStateProvider);
      setState(() {
        _startIntentInFlight = true;
        if (!_startingIntent) {
          _startingIntent = true;
          _startingReviewSnapshot = reviewSnapshot;
          _keystoneSigningReviewInactive = false;
        }
      });
      SwapStartResult? result;
      try {
        result = await ref.read(swapStateProvider.notifier).startIntent();
      } finally {
        if (mounted) {
          setState(() => _startIntentInFlight = false);
        }
      }
      if (!mounted) return;
      if (result == null) {
        setState(() {
          _startingIntent = false;
          _startingReviewSnapshot = null;
          _keystoneSigningReviewInactive = false;
        });
        return;
      }
      final returnTarget = widget.payMode
          ? SwapActivityReturnTarget.pay
          : SwapActivityReturnTarget.swap;
      switch (result) {
        case SwapStartedActivity(:final intentId):
          _openStartedIntent(intentId);
        case SwapStartedHardwareSigning(:final intentId):
          final pendingIntent = ref
              .read(swapStateProvider)
              .pendingHardwareSigningIntent;
          if (pendingIntent != null && pendingIntent.id == intentId) {
            final signerKind = ref
                .read(accountProvider.notifier)
                .hardwareSignerKindForAccount(pendingIntent.accountUuid ?? '');
            if (signerKind == HardwareSignerKind.ledger) {
              final signingResult = await context
                  .push<MobileSwapLedgerSignSuccess>(
                    '/swap/ledger-sign',
                    extra: MobileSwapLedgerSignArgs.fromReview(
                      intent: pendingIntent,
                      returnTarget: returnTarget,
                    ),
                  );
              if (mounted && signingResult != null && _isCurrentReview) {
                _openStartedIntent(intentId);
              }
              return;
            }
            final signingRoute = context.push<MobileSwapKeystoneSignResult>(
              '/swap/keystone-sign',
              extra: MobileSwapKeystoneSignArgs.fromReview(
                intent: pendingIntent,
                returnTarget: returnTarget,
              ),
            );
            _scheduleKeystoneSigningReviewInactive();
            final signingResult = await signingRoute;
            if (!mounted) return;
            if (!_isCurrentReview) return;
            if (signingResult is MobileSwapKeystoneSignSuccess) {
              _openStartedIntent(intentId);
            } else {
              ref
                  .read(swapStateProvider.notifier)
                  .clearPendingHardwareSigningIntent(intentId);
              setState(() {
                _keystoneSigningReviewInactive = true;
              });
            }
            return;
          }
          context.pushReplacement(
            swapActivityDetailUri(
              intentId: intentId,
              returnTarget: returnTarget,
              autoSignZecDeposit: true,
            ).toString(),
          );
      }
    }());
  }

  bool get _isCurrentReview =>
      mobileVisiblePath(GoRouter.of(context)) ==
      (widget.payMode ? '/pay/review' : '/swap/review');

  void _openStartedIntent(String intentId) {
    // Replace the completed review, leaving its composer below the receipt.
    // Signing routes return here after saving the broadcast result so they
    // cannot leave a completed review between the receipt and the composer.
    context.pushReplacement(
      widget.payMode
          ? '/pay/submitted/${Uri.encodeComponent(intentId)}'
          : swapActivityDetailUri(
              intentId: intentId,
              returnTarget: SwapActivityReturnTarget.swap,
            ).toString(),
    );
  }

  void _scheduleKeystoneSigningReviewInactive() {
    unawaited(() async {
      await Future<void>.delayed(_keystoneSigningReviewInactiveDelay);
      if (!mounted || !_startingIntent || _startingReviewSnapshot == null) {
        return;
      }
      setState(() => _keystoneSigningReviewInactive = true);
    }());
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final liveSwapState = ref.watch(swapStateProvider);
    final reviewSnapshot = _startingIntent ? _startingReviewSnapshot : null;
    final liveHasReview =
        liveSwapState.reviewVisible &&
        liveSwapState.reviewQuote != null &&
        liveSwapState.reviewAddressPlan != null;
    final snapshotHasReview =
        reviewSnapshot != null &&
        reviewSnapshot.reviewVisible &&
        reviewSnapshot.reviewQuote != null &&
        reviewSnapshot.reviewAddressPlan != null;
    final inactiveReview =
        _keystoneSigningReviewInactive && snapshotHasReview && !liveHasReview;
    final swapState = liveHasReview
        ? liveSwapState
        : snapshotHasReview
        ? reviewSnapshot
        : liveSwapState;
    final quote = swapState.reviewQuote;
    final addressPlan = swapState.reviewAddressPlan;
    final addressBookContacts =
        ref.watch(addressBookProvider).value?.contacts ?? const [];
    if (!swapState.reviewVisible || quote == null || addressPlan == null) {
      if (!_hadReviewState || !_startingIntent) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) context.go(widget.payMode ? '/pay' : '/swap');
        });
      }
      return const SizedBox.shrink();
    }
    _hadReviewState = true;

    final accountState = ref.watch(accountProvider).value;
    final funding = ref.watch(
      swapFundingBalanceProvider((
        accountUuid:
            swapState.reviewAccountUuid ?? accountState?.activeAccountUuid,
        oneTimeRefund:
            addressPlan.oneTimeZecAddress && quote.direction.sendsZec,
      )),
    );
    bool exceeds(BigInt available) =>
        swapReviewQuoteExceedsAvailableZec(quote, available);
    final accountLabel = _accountLabelFor(
      accountState,
      swapState.reviewAccountUuid,
    );
    final accountProfilePictureId = _accountProfilePictureIdFor(
      accountState,
      swapState.reviewAccountUuid,
    );
    final reviewWait =
        (_expiryRemaining != null && _expiryRemaining! <= Duration.zero
        ? null
        : swapReviewWaitLabel(
            context,
            ref,
            swapState,
            accountState?.activeAccountUuid,
            funding.spendable,
          ));
    final startBlockedReason = reviewWait != null || swapState.quoteExpired
        ? null
        : swapIronwoodOnlyShortfallMessage(
                context.l10n,
                funding,
                exceeds,
                payment: widget.payMode,
                privacyModeEnabled: ref.watch(privacyModeProvider),
              ) ??
              (exceeds(funding.spendable)
                  ? widget.payMode
                        ? context.l10n.commonPayInsufficientZec
                        : context.l10n.swapReviewInsufficientZecSwap
                  : null);
    _ensureExpiryTicker(widget.payMode ? quote : null);
    final paymentQuoteExpired =
        swapState.quoteExpired ||
        (_expiryRemaining != null && _expiryRemaining! <= Duration.zero);
    final recipientAddress = addressPlan.userExternalAddress.trim();
    final recipientNetwork = AddressBookNetwork.tryFromChainTicker(
      quote.receiveAsset.chainTicker,
    );
    final recipientContacts = recipientNetwork == null
        ? const <AddressBookContact>[]
        : payCompatibleContacts(addressBookContacts, recipientNetwork);
    final recipientSelection =
        widget.recipientSelection ??
        payRecipientSelectionForAddress(recipientContacts, recipientAddress);
    final recipientContact = widget.payMode
        ? payContactForSelection(recipientContacts, recipientSelection)
        : null;
    final payingFiatText = widget.payMode
        ? swapReviewFiatTextForAsset(
            swapState,
            quote: quote,
            asset: quote.receiveAsset,
            amount: quote.receiveAmount,
          )
        : null;
    final convertedFiatText = widget.payMode
        ? swapReviewFiatTextForAsset(
            swapState,
            quote: quote,
            asset: quote.sellAsset,
            amount: quote.sellAmount,
          )
        : null;

    final content = Scaffold(
      backgroundColor: colors.background.window,
      body: SafeArea(
        child: Column(
          children: [
            MobileTopNav.back(
              title: widget.payMode
                  ? context.l10n.commonReviewPayment
                  : context.l10n.commonReviewQuote,
              onBack: _startIntentInFlight ? null : _returnToSwap,
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(
                  kMobilePageMargin,
                  AppSpacing.s,
                  kMobilePageMargin,
                  AppSpacing.s,
                ),
                child: widget.payMode
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          MobilePayReviewContent(
                            quote: quote,
                            recipientAddress: recipientAddress,
                            recipientContact: recipientContact,
                            payingFiatText: payingFiatText,
                            convertedFiatText: convertedFiatText,
                            expiresInText: _expiresInText,
                            expired: paymentQuoteExpired,
                            flowConnector: quote.confidential
                                ? const SwapConfidentialRouteConnector.pay(
                                    review: true,
                                  )
                                : null,
                          ),
                          for (final message in [
                            swapState.reviewAmountDifferenceWarning(
                              context.l10n,
                            ),
                            swapState.statusError?.text(context.l10n),
                            startBlockedReason,
                            if (inactiveReview)
                              context.l10n.swapReviewQuoteInactive,
                          ])
                            if (message != null) ...[
                              const SizedBox(height: AppSpacing.s),
                              Text(
                                message,
                                textAlign: TextAlign.center,
                                style: AppTypography.bodyMedium.copyWith(
                                  color: colors.text.destructive,
                                ),
                              ),
                            ],
                        ],
                      )
                    : MobileSwapReviewContent(
                        quote: quote,
                        flowConnector: quote.confidential
                            ? const SwapConfidentialRouteConnector.swap()
                            : null,
                        addressPlan: addressPlan,
                        addressBookContacts: addressBookContacts,
                        userExternalContactId: swapState.userExternalContactId,
                        accountLabel: accountLabel,
                        accountProfilePictureId: accountProfilePictureId,
                        expired: widget.payMode
                            ? paymentQuoteExpired
                            : swapState.quoteExpired,
                        amountWarning: swapState.reviewAmountDifferenceWarning(
                          context.l10n,
                        ),
                        startError: swapState.statusError?.text(context.l10n),
                        startBlockedReason: startBlockedReason,
                        inactiveMessage: inactiveReview
                            ? context.l10n.swapReviewQuoteInactive
                            : null,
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
                      ),
              ),
            ),
            MobileBottomSafeArea(
              bottomPadding: kMobileFooterGap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  kMobilePageMargin,
                  AppSpacing.s,
                  kMobilePageMargin,
                  kMobileFooterGap,
                ),
                child: widget.payMode
                    ? MobilePayReviewActions(
                        waitLabel: reviewWait,
                        expired: paymentQuoteExpired,
                        starting:
                            !inactiveReview &&
                            (_startingIntent || liveSwapState.startSubmitting),
                        inactive: inactiveReview,
                        startBlockedReason: startBlockedReason,
                        onConfirm: _startIntent,
                        onRefreshQuote: _reviewAgain,
                        onCancel: _returnToSwap,
                      )
                    : MobileSwapReviewActions(
                        waitLabel: reviewWait,
                        expired: swapState.quoteExpired,
                        starting:
                            !inactiveReview &&
                            (_startingIntent || liveSwapState.startSubmitting),
                        inactive: inactiveReview,
                        startBlockedReason: startBlockedReason,
                        sendsZec: quote.direction.sendsZec,
                        onReviewAgain: _reviewAgain,
                        onCancelReview: _returnToSwap,
                        onStartIntent: _startIntent,
                      ),
              ),
            ),
          ],
        ),
      ),
    );
    return MobileSidebarExitScope(
      canNavigate: !_startIntentInFlight && !_startingIntent,
      onExit: () async {
        _sidebarExitGeneration++;
        _expiryTimer?.cancel();
        ref.read(swapStateProvider.notifier).cancelReviewQuote();
        return true;
      },
      child: PopScope<void>(canPop: !_startIntentInFlight, child: content),
    );
  }
}
