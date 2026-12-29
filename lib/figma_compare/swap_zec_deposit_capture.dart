import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../src/app_bootstrap.dart';
import '../src/core/layout/app_desktop_shell.dart';
import '../src/core/layout/app_form_factor.dart';
import '../src/core/theme/app_theme.dart';
import '../src/features/activity/screens/mobile/mobile_swap_activity_detail_screen.dart';
import '../src/features/address_book/providers/address_book_provider.dart';
import '../src/features/swap/models/swap_activity_navigation.dart';
import '../src/features/swap/models/swap_models.dart';
import '../src/features/swap/providers/swap_state_provider.dart';
import '../src/features/swap/widgets/swap_activity_panel.dart';
import '../src/providers/account_provider.dart';
import '../src/providers/sync_provider.dart';

Widget buildSwapZecDepositCapture(BuildContext context) => _capture(context);

/// Only Vizor Vault orders can return unused ZEC to a one-time address.
Widget buildSwapZecDepositOneTimeRefundCapture(BuildContext context) =>
    _capture(context, oneTimeRefund: true);

Widget buildPayZecDepositCapture(BuildContext context) =>
    _capture(context, payMode: true);

Widget buildSwapZecDepositSendingCapture(BuildContext context) =>
    _capture(context, sending: true);

/// The production deposit page of a hardware account's order, which is only in
/// memory. No device, wallet, storage or network.
Widget _capture(
  BuildContext context, {
  bool payMode = false,
  bool oneTimeRefund = false,
  bool sending = false,
}) {
  final intent = SwapIntent(
    id: 'capture-zec-deposit',
    pair: 'ZEC -> USDC',
    sellAmount: '1.5000 ZEC',
    receiveEstimate: '105.00 USDC',
    provider: 'NEAR Intents',
    accountUuid: 'account-1',
    status: SwapIntentStatus.awaitingDeposit,
    nextAction: 'Sign ZEC deposit',
    direction: SwapDirection.zecToExternal,
    externalAsset: SwapAsset.usdc,
    depositAddress: 't1V7jJp2rH2X8Qg7KDNpKc3Vn2m8yL9aBcD',
    oneClickRecipient: '0x52908400098527886E0F7030069857D2E4169EE7',
    oneClickRefundTo: 'u1capturewalletrefundaddress',
    privateAddress: oneTimeRefund,
    fiatValueBasis: SwapFiatValueBasis(
      sellUsdUnitPrice: 70,
      receiveUsdUnitPrice: 1,
      capturedAt: DateTime.utc(2026, 12, 29),
    ),
    createdAt: DateTime.utc(2026, 12, 29),
    payMode: payMode,
  );
  final returnTarget = payMode
      ? SwapActivityReturnTarget.pay
      : SwapActivityReturnTarget.swap;
  return ProviderScope(
    overrides: [
      appBootstrapProvider.overrideWithValue(AppBootstrapState.empty),
      accountProvider.overrideWith(
        () => _CaptureAccounts(
          oneTimeRefund
              ? HardwareSignerKind.vault
              : HardwareSignerKind.keystone,
        ),
      ),
      addressBookProvider.overrideWith(_CaptureAddressBook.new),
      syncProvider.overrideWith(_CaptureSync.new),
      swapStateProvider.overrideWith(
        () => _CaptureSwap(intent, sending: sending),
      ),
    ],
    child: kAppFormFactor == AppFormFactor.mobile
        ? MobileSwapActivityDetailScreen(
            swapIntentId: intent.id,
            returnTarget: returnTarget,
          )
        : ColoredBox(
            color: context.colors.background.window,
            child: AppDesktopPane(
              padding: EdgeInsets.zero,
              child: SwapActivityDetailSurface(
                intentId: intent.id,
                returnTarget: returnTarget,
              ),
            ),
          ),
  );
}

class _CaptureSwap extends SwapNotifier {
  _CaptureSwap(this.intent, {required this.sending});

  final SwapIntent intent;
  final bool sending;

  @override
  SwapState build() => SwapState(
    direction: SwapDirection.zecToExternal,
    amountText: '',
    receiveAmountText: '',
    destinationText: '',
    externalAsset: SwapAsset.usdc,
    reviewVisible: false,
    intents: const [],
    pendingHardwareSigningIntent: intent,
    sendingHardwareDepositId: sending ? intent.id : null,
    payMode: intent.payMode,
  );
}

class _CaptureAccounts extends AccountNotifier {
  _CaptureAccounts(this.signer);

  final HardwareSignerKind signer;

  @override
  FutureOr<AccountState> build() => AccountState(
    activeAccountUuid: 'account-1',
    accounts: [
      AccountInfo(
        uuid: 'account-1',
        name: 'Hardware',
        order: 0,
        isHardware: true,
        hardwareSignerKind: signer,
      ),
    ],
  );
}

class _CaptureAddressBook extends AddressBookNotifier {
  @override
  FutureOr<AddressBookState> build() => const AddressBookState();
}

class _CaptureSync extends SyncNotifier {
  @override
  Future<SyncState> build() async => SyncState();
}
