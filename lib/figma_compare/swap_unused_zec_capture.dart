import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../src/app_bootstrap.dart';
import '../src/core/layout/app_desktop_shell.dart';
import '../src/core/formatting/zec_amount.dart';
import '../src/core/layout/app_form_factor.dart';
import '../src/core/layout/mobile/mobile_top_nav.dart';
import '../src/core/theme/app_theme.dart';
import '../src/features/activity/screens/mobile/mobile_swap_activity_detail_screen.dart';
import '../src/features/activity/swap_activity_row_mapper.dart';
import '../src/features/activity/widgets/activity_feed.dart';
import '../src/features/address_book/providers/address_book_provider.dart';
import '../src/features/swap/models/swap_activity_navigation.dart';
import '../src/features/swap/models/swap_models.dart';
import '../src/features/swap/providers/pay_deposit_transaction_provider.dart';
import '../src/features/swap/providers/swap_payout_discovery_provider.dart';
import '../src/features/swap/providers/swap_state_provider.dart';
import '../src/features/swap/widgets/swap_activity_panel.dart';
import '../src/providers/account_provider.dart';
import '../src/providers/sync_provider.dart';
import '../src/rust/api/sync.dart' as rust_sync;

const _deposit =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _refund =
    'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';
const _delivery =
    '0xabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdef1234';

/// A completed exact-output swap or payment whose unused ZEC the wallet has
/// received, on the production Activity detail surface.
Widget buildSwapUnusedZecCapture(BuildContext context) =>
    _capture(context, payMode: false);

Widget buildPayUnusedZecCapture(BuildContext context) =>
    _capture(context, payMode: true);

/// The same Swap and Pay on the Activity feed, each with its unused ZEC
/// folded in as a sub row.
Widget buildSwapUnusedZecActivityCapture(BuildContext context) {
  const mobile = kAppFormFactor == AppFormFactor.mobile;
  final returned = ZecAmount.fromZatoshi(
    _refundTransaction.displayAmount,
  ).signedActivity.toString();
  final rows = [
    for (final payMode in [true, false])
      buildSwapActivityRow(
        context: context,
        item: SwapActivityRowItem.fromRecord(
          SwapIntentRecord.fromIntent(_intent(payMode: payMode)),
        ),
        onTap: () {},
        returnedAmountText: returned,
        onReturnedLegTap: () {},
      ),
  ];
  return ColoredBox(
    color: context.colors.background.window,
    child: Column(
      children: [
        if (mobile) MobileTopNav.back(title: 'Activity'),
        Expanded(
          child: Center(
            child: SizedBox(
              width: mobile ? null : 420,
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.only(
                      left: mobile ? AppSpacing.xxs : 0,
                      right: mobile ? AppSpacing.xxs : 0,
                      top: mobile ? AppSpacing.s : 48 + AppSpacing.sm,
                    ),
                    sliver: ActivityFeedSliver(
                      showHeader: !mobile,
                      cardWidth: mobile ? null : 396,
                      isLoading: false,
                      isLoadingMore: false,
                      sections: [
                        ActivityFeedSectionData(title: 'Today', rows: rows),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

SwapIntent _intent({required bool payMode}) => SwapIntent(
  id: payMode ? 'capture-pay-unused' : 'capture-swap-unused',
  pair: 'ZEC -> USDT',
  sellAmount: '710.96706127 ZEC',
  receiveEstimate: '500000 USDT',
  provider: 'NEAR Intents',
  status: SwapIntentStatus.complete,
  providerStatusRaw: 'SUCCESS',
  nextAction: 'Swap complete',
  totalFeesText: '4.76347931 ZEC',
  realisedSlippageText: '0 ZEC (0.05%)',
  providerRefundInfo: const SwapProviderRefundInfo(
    depositedAmountText: '725.18640253 ZEC',
    refundedAmountText: '14.21902126 ZEC',
    recordedRefundFeeText: '0.00032 ZEC',
  ),
  direction: SwapDirection.zecToExternal,
  externalAsset: SwapAsset.usdt,
  depositAddress: 't1V7jJp2rH2X8Qg7KDNpKc3Vn2m8yL9aBcD',
  depositTxHash: _deposit,
  originChainTxHash: _deposit,
  destinationChainTxHash: _delivery,
  originChainTxHashes: const [_deposit],
  destinationChainTxHashes: const [_delivery, _refund],
  providerSwapType: 'EXACT_OUTPUT',
  nearIntentHash: 'capture-near-intent',
  oneClickRecipient: '0x52908400098527886E0F7030069857D2E4169EE7',
  oneClickRefundTo: 'u1capturewalletrefundaddress',
  fiatValueBasis: SwapFiatValueBasis(
    sellUsdUnitPrice: 703.27,
    receiveUsdUnitPrice: 1,
    capturedAt: DateTime.utc(2026, 11, 3, 4, 30),
  ),
  accountUuid: 'capture-account',
  createdAt: DateTime.utc(2026, 11, 3, 4, 30),
  updatedAt: DateTime.utc(2026, 11, 3, 4, 38),
  completedAt: DateTime.utc(2026, 11, 3, 4, 38),
  payMode: payMode,
);

Widget _capture(BuildContext context, {required bool payMode}) {
  final intent = _intent(payMode: payMode);
  final refundTxid = swapChainTxidToWalletTxidHex(_refund);
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      accountProvider.overrideWith(_CaptureAccounts.new),
      addressBookProvider.overrideWith(_CaptureAddressBook.new),
      swapStateProvider.overrideWith(() => _CaptureSwap(intent)),
      // The wallet holds the refund, not the deposit's other legs.
      swapPayoutFoundProvider.overrideWith(
        (ref, key) async => key.walletTxid == refundTxid,
      ),
      // A Pay record reads its deposit's network fee from the wallet.
      syncProvider.overrideWith(_CaptureSync.new),
      payDepositTransactionProvider.overrideWith(
        (ref, query) async => _depositTransaction,
      ),
    ],
    child: kAppFormFactor == AppFormFactor.mobile
        ? MobileSwapActivityDetailScreen(swapIntentId: intent.id)
        : ColoredBox(
            color: context.colors.background.window,
            child: AppDesktopPane(
              padding: EdgeInsets.zero,
              child: SwapActivityDetailSurface(
                intentId: intent.id,
                returnTarget: SwapActivityReturnTarget.activity,
              ),
            ),
          ),
  );
}

final _refundTransaction = rust_sync.TransactionInfo(
  txidHex: swapChainTxidToWalletTxidHex(_refund)!,
  minedHeight: BigInt.from(3600010),
  expiredUnmined: false,
  accountBalanceDelta: 1421902126,
  fee: BigInt.zero,
  feeState: rust_sync.TransactionFeeState.notApplicable,
  detailsComplete: true,
  provisional: false,
  amountIncludesFee: false,
  blockTime: BigInt.from(1793680800),
  createdTime: BigInt.zero,
  isTransparent: false,
  txKind: 'received',
  displayAmount: BigInt.from(1421902126),
  displayPool: 'shielded',
);

final _depositTransaction = rust_sync.TransactionInfo(
  txidHex: swapChainTxidToWalletTxidHex(_deposit)!,
  minedHeight: BigInt.from(3600000),
  expiredUnmined: false,
  accountBalanceDelta: -72518650253,
  fee: BigInt.from(10000),
  feeState: rust_sync.TransactionFeeState.notApplicable,
  detailsComplete: true,
  provisional: false,
  amountIncludesFee: false,
  blockTime: BigInt.from(1793680200),
  createdTime: BigInt.zero,
  isTransparent: false,
  txKind: 'sent',
  displayAmount: BigInt.from(72518640253),
  displayPool: 'shielded',
);

class _CaptureSync extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState();
}

class _CaptureSwap extends SwapNotifier {
  _CaptureSwap(this.intent);
  final SwapIntent intent;

  @override
  SwapState build() => SwapState(
    direction: SwapDirection.zecToExternal,
    amountText: '',
    receiveAmountText: '',
    destinationText: '',
    externalAsset: SwapAsset.usdt,
    reviewVisible: false,
    intents: [intent],
    selectedIntentId: intent.id,
    payMode: intent.payMode,
  );

  @override
  void selectIntent(String intentId) {}
}

class _CaptureAccounts extends AccountNotifier {
  @override
  FutureOr<AccountState> build() => const AccountState();
}

class _CaptureAddressBook extends AddressBookNotifier {
  @override
  FutureOr<AddressBookState> build() => const AddressBookState();
}
