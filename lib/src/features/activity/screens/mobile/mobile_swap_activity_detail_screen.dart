import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/layout/mobile/mobile_top_nav.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../../swap/models/swap_activity_navigation.dart';
import '../../../swap/models/swap_activity_status_mapper.dart';
import '../../../swap/models/swap_deposit_deadline.dart';
import '../../../swap/models/swap_models.dart';
import '../../../swap/providers/swap_payout_discovery_provider.dart';
import '../../../swap/providers/swap_state_provider.dart';
import '../../../swap/widgets/swap_activity_panel.dart';
import '../../../../core/l10n/l10n.dart';

/// Mobile host for the swap intent detail — Figma `Review Progress`
/// (4752:30028), `Swap Completed` (4752:82692), the deposit QR quote
/// (4731:96923), and the expired `Swap failed` frame (4752:28424).
/// The shared [SwapActivityDetailSurface] keeps all orchestration
/// (status refresh, deposit submission, Keystone signing); this host
/// provides the mobile chrome and the status-driven serif title.
class MobileSwapActivityDetailScreen extends ConsumerStatefulWidget {
  const MobileSwapActivityDetailScreen({
    required this.swapIntentId,
    this.returnTarget = SwapActivityReturnTarget.activity,
    this.autoSignZecDeposit = false,
    super.key,
  });

  final String swapIntentId;
  final SwapActivityReturnTarget returnTarget;
  final bool autoSignZecDeposit;

  @override
  ConsumerState<MobileSwapActivityDetailScreen> createState() =>
      _MobileSwapActivityDetailScreenState();
}

class _MobileSwapActivityDetailScreenState
    extends ConsumerState<MobileSwapActivityDetailScreen> {
  @override
  Widget build(BuildContext context) {
    final swapIntentId = widget.swapIntentId;
    final returnTarget = widget.returnTarget;
    final colors = context.colors;
    final state = ref.watch(swapStateProvider);
    final canPop = Navigator.of(context).canPop();
    SwapIntent? intent;
    for (final candidate in state.intents) {
      if (candidate.id == swapIntentId.trim()) {
        intent = candidate;
        break;
      }
    }
    final pending = state.pendingHardwareSigningIntent;
    final sending = state.sendingHardwareDepositId == swapIntentId.trim();
    // An order whose deposit has not left is only in memory (see
    // [SwapActivityDetailSurface]).
    final unsentOrder =
        pending?.id == swapIntentId.trim() && (intent == null || sending)
        ? pending
        : null;

    return PopScope<void>(
      canPop: canPop && !sending,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !canPop && !sending) context.go(returnTarget.path);
      },
      child: Scaffold(
        backgroundColor: colors.background.window,
        body: AppToastHost(
          child: SafeArea(
            child: Column(
              children: [
                MobileTopNav.back(
                  title: unsentOrder != null
                      ? _unsentOrderTitle(
                          context.l10n,
                          unsentOrder,
                          sending: sending,
                        )
                      : mobileSwapActivityTitle(
                          context.l10n,
                          state,
                          intent,
                          findingPayout:
                              intent != null &&
                              watchIntentFindingPayout(ref, intent),
                        ),
                  // Normal flow/row entry has a predecessor. Direct entry or
                  // restoration may have only this page, so use its return target.
                  // While a signed deposit is sent there is no way back.
                  onBack: sending
                      ? null
                      : () {
                          if (canPop) {
                            context.pop();
                          } else {
                            context.go(returnTarget.path);
                          }
                        },
                ),
                Expanded(
                  child: SwapActivityDetailSurface(
                    intentId: swapIntentId,
                    returnTarget: returnTarget,
                    autoSignZecDeposit: widget.autoSignZecDeposit,
                    layout: SwapActivityDetailLayout.mobile,
                    // The title follows to the page's "Time's up".
                    onDepositDeadline: () => setState(() {}),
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

String _unsentOrderTitle(
  AppLocalizations l10n,
  SwapIntent order, {
  required bool sending,
}) {
  if (sending || !swapDepositDeadlinePassed(order)) {
    return l10n.swapDepositTitle;
  }
  return order.payMode ? l10n.commonPaymentFailed : l10n.commonSwapFailed;
}

String mobileSwapActivityTitle(
  AppLocalizations l10n,
  SwapState state,
  SwapIntent? intent, {
  bool findingPayout = false,
}) {
  if (intent == null) return l10n.activitySwapTitle;
  final presentation = swapActivityStatusPresentationForIntent(
    l10n,
    state,
    intent,
    findingPayout: findingPayout,
  );
  if (presentation.paymentMode) {
    return switch (intent.status) {
      SwapIntentStatus.complete => l10n.activityPayPaid,
      SwapIntentStatus.incompleteDeposit => l10n.activityPayIncomplete,
      SwapIntentStatus.refunded => l10n.commonPaymentRefunded,
      SwapIntentStatus.failed ||
      SwapIntentStatus.expired => l10n.commonPaymentFailed,
      _ => l10n.activityPayPaying,
    };
  }
  if (intent.status == SwapIntentStatus.expired) {
    return l10n.commonSwapFailed;
  }
  if (swapActivityShowsExternalDepositPage(intent)) {
    return l10n.commonReviewQuote;
  }
  return presentation.title;
}
