import '../../../core/layout/app_form_factor.dart';
import '../../receive/screens/mobile/mobile_receive_screen.dart';
import '../../../core/widgets/app_icon.dart';
import 'post_quantum_amount_view.dart';
import '../../../providers/post_quantum_intro_provider.dart';

/// Shared Post-quantum vault routes for desktop and mobile.
/// Source choices stay exclusive through native funding selection.

import 'dart:async';

import '../../../providers/quantum_safe_discovery_provider.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/feedback/app_haptics.dart';
import '../../../core/config/network_config.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../post_quantum_native.dart' as rust_sync;
import '../../home/widgets/home_balance_breakdown.dart';
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import '../../send/services/send_flow.dart';
import '../../send/widgets/vault_sign_dialog.dart';
import '../../ledger/ledger_bonsai.dart';
import '../../migration/models/pool_crossing.dart';
import '../../send/screens/send_review_screen.dart';
import '../quantum_safe_hardware.dart';
import '../../send/widgets/spendable_wait_breakdown.dart';
import 'vault_private_queries_notice.dart';
import '../private_retrieval.dart';
import '../../send/models/send_funding.dart';
import '../quantum_safe_move_in.dart';
import '../quantum_vault_proposal_cleanup.dart';
import 'quantum_safe_storage_screens.dart';
import 'quantum_vault_screens.dart';
import '../../receive/screens/receive_screen.dart';
import '../../receive/widgets/receive_address_widgets.dart';

const kQuantumVaultAddressRoute = '$kQuantumSafeStorageRoute/address';
const kQuantumVaultMoveOutRoute = '$kQuantumSafeStorageRoute/move-out';
const kQuantumVaultReviewRoute = '$kQuantumSafeMoveInRoute/review';

// A normal pop completes push(), but go() can remove the whole flow without
// settling it. End screen-only waits when the owning route finishes removal as
// well; native creation and input release must still run to completion.
Future<void> _waitForVaultNavigation(
  Future<void> navigation,
  ModalRoute<dynamic>? owner,
) => owner == null
    ? navigation
    : Future.any<void>([navigation, owner.completed.then<void>((_) {})]);

typedef QuantumVaultReceiverLoader =
    Future<String> Function(
      WidgetRef ref,
      String account, {
      bool prepareForSend,
    });

/// Test/capture seam for the existing discovery and Receive services.
///
/// Max and Continue are user actions, so a hardware account may fetch missing
/// vault keys from its device here: a Ledger over USB or BLE, a Keystone by QR.
final quantumVaultReceiverLoaderProvider = Provider<QuantumVaultReceiverLoader>(
  (_) => (ref, account, {prepareForSend = false}) async {
    final service = ref.read(receiveAddressServiceProvider);
    if (!prepareForSend) return service.loadBonsaiReceiveAddress(account);
    Future<String> prepare() => service.prepareBonsaiReceiveAddress(
      account,
      policy: HardwareKeyPolicy.userInitiated,
    );
    try {
      return await prepare();
    } on KeystoneBonsaiKeysNeeded {
      if (!ref.context.mounted ||
          !await shareKeystoneBonsaiKeys(ref.context, account) ||
          !ref.context.mounted) {
        rethrow;
      }
      return prepare();
    }
  },
);

/// What Move in sends, carried from the amount page to "Before you move".
class QuantumVaultMoveDraft {
  const QuantumVaultMoveDraft({
    required this.accountUuid,
    required this.source,
    required this.address,
    required this.amountZatoshi,
  });

  final String accountUuid;
  final QuantumVaultSource source;
  final String address;
  final BigInt amountZatoshi;

  String get fundingPool => _depositFundingPool(source);
}

String _depositFundingPool(QuantumVaultSource source) => switch (source) {
  QuantumVaultSource.shielded => 'ironwood',
  QuantumVaultSource.transparent => 'transparent',
};

final quantumVaultProposeMoveProvider =
    Provider<Future<SendReviewArgs> Function(WidgetRef, QuantumVaultMoveDraft)>(
      (_) =>
          (ref, draft) => proposeSendTransfer(
            prepareHardwareKeys: true,
            ref: ref,
            accountUuid: draft.accountUuid,
            sendFlowId: newSendFlowId(),
            address: draft.address,
            addressType: 'quantum_safe',
            amountZatoshi: draft.amountZatoshi,
            fundingPool: draft.fundingPool,
            flowKind: SendFlowKind.quantumSafeMoveIn,
          ),
    );

/// Resolve the same native, account-owned receiver for display, Max and proposal.
final postQuantumWithdrawReceiverProvider =
    Provider<Future<String> Function(WidgetRef, String)>(
      (_) =>
          (ref, account) => ref
              .read(receiveAddressServiceProvider)
              .loadShieldedAddress(accountUuid: account),
    );

final postQuantumWithdrawMaxProvider =
    Provider<Future<BigInt> Function(WidgetRef, String, String)>(
      (_) =>
          (ref, account, address) => ref
              .read(syncProvider.notifier)
              .runWithAuthoritativeSpendable(
                accountUuid: account,
                quantumSafe: true,
                operation: () async => (await rust_sync.estimateVaultMax(
                  dbPath: await getWalletDbPath(),
                  network: ref.read(rpcEndpointProvider).networkName,
                  accountUuid: account,
                  toAddress: address,
                  fundingPool: 'quantum_safe_only',
                )).amountZatoshi,
              ),
    );

final postQuantumWithdrawProposerProvider =
    Provider<
      Future<SendReviewArgs> Function(WidgetRef, String, String, BigInt)
    >(
      (_) =>
          (ref, account, address, amount) => proposeSendTransfer(
            prepareHardwareKeys: true,
            ref: ref,
            accountUuid: account,
            sendFlowId: newSendFlowId(),
            address: address,
            addressType: 'unified',
            amountZatoshi: amount,
            fundingPool: 'quantum_safe_only',
            flowKind: SendFlowKind.quantumSafeMoveOut,
          ),
    );

String _amount(BigInt? value, bool hidden) => value == null
    ? '—'
    : hideAmountIfPrivacyMode(
        ZecAmount.fromZatoshi(value).activityDetail.amountText,
        privacyModeEnabled: hidden,
      );

bool _waitingForPrice(WidgetRef ref) =>
    kAppFormFactor == AppFormFactor.mobile &&
    ref.watch(zecHomeUsdUnitPriceProvider) == null &&
    ref.watch(
      zecHomeMarketDataStateProvider.select((state) => state.isLoading),
    );

String _fiat(WidgetRef ref, BigInt? value, bool hidden) {
  if (value == null || hidden) return '';
  return fiatTextForZatoshi(
        value,
        zecUsdUnitPrice: ref.watch(zecHomeUsdUnitPriceProvider),
      ) ??
      '';
}

/// Scanned to (nearly) the tip for the active account. A running catch-up
/// sync is fine: a fast chain (the devnet) almost always has one in flight, and the
/// proposal itself waits for authoritative spendable balances.
bool _ready(WidgetRef ref) {
  final account = ref.watch(accountProvider).value?.activeAccountUuid;
  final sync = ref.watch(syncProvider).value;
  return account != null &&
      sync != null &&
      sync.accountUuid == account &&
      sync.failure == null &&
      sync.error == null &&
      sync.chainTipHeight > 0 &&
      sync.chainTipHeight - sync.scannedHeight <= _kTipSlackBlocks;
}

/// Blocks a catch-up sync may trail the tip while the vault stays usable.
const _kTipSlackBlocks = 2;

// Only read the persisted receiver here. Discovery, refill and the authoritative
// choice of receiver stay on the Max/Continue path.
final vaultCachedReceiverProvider = FutureProvider.autoDispose
    .family<String?, String>((ref, account) {
      ref.watch(quantumSafeDiscoveryRevisionProvider);
      return ref
          .watch(receiveAddressServiceProvider)
          .readCachedBonsaiReceiveAddress(account);
    });

String _balance(BigInt? value, bool hidden) => value == null
    ? '—'
    : '${_amount(value, hidden)} $kZcashDefaultCurrencyTicker';

typedef VaultFeeQuery = ({
  String account,
  String address,
  String pool,
  String network,
  BigInt amount,
  BigInt available,
});

/// Read-only check. A changed draft stops watching the previous result.
/// Receiver discovery and hardware prompts remain explicit user actions.
final vaultFeeProvider = FutureProvider.autoDispose
    .family<BigInt, VaultFeeQuery>((ref, q) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (!ref.mounted) return BigInt.zero;
      final path = await ref.read(quantumSafeWalletDbPathProvider)();
      if (!ref.mounted) return BigInt.zero;
      return rust_sync.estimateFee(
        dbPath: path,
        network: q.network,
        accountUuid: q.account,
        toAddress: q.address,
        amountZatoshi: q.amount,
        fundingPool: q.pool,
      );
    }, retry: (_, _) => null);

/// A refusal under Private queries is explained once in a dialog or sheet,
/// not in the amount card: retrying can't help, only the setting can.
void _explainPrivateQueries(
  State<StatefulWidget> state,
  WidgetRef ref,
  Object? Function() error,
  VoidCallback clear,
) {
  final refused = error();
  if (!isPrivateRetrievalRequired(refused)) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    // Once per refusal, however often the page rebuilt before this frame.
    if (!state.mounted || !identical(error(), refused)) return;
    clear();
    unawaited(showVaultPrivateQueriesNotice(state.context, ref));
  });
}

VaultAmountNotice? _amountNotice(
  BuildContext context,
  WidgetRef ref, {
  required String? account,
  required String? address,
  required String pool,
  required BigInt? available,
  required BigInt? amount,
  required ValueChanged<BigInt> applySuggestion,
  required Object? error,
  required String? insufficient,
  required bool busy,
  required bool hidden,
}) {
  final l = context.l10n;
  if (busy) return null;
  if (!_ready(ref)) {
    return VaultAmountNotice(
      l.postQuantumFinishingSync,
      kind: VaultNoticeKind.syncing,
    );
  }
  if (insufficient != null) {
    return VaultAmountNotice(insufficient);
  }
  VoidCallback? retry;
  if (error == null) {
    if (account == null ||
        address == null ||
        address.isEmpty ||
        amount == null ||
        amount <= BigInt.zero ||
        available == null ||
        amount >= available) {
      return null;
    }
    final query = (
      account: account,
      address: address,
      pool: pool,
      amount: amount,
      available: available,
      network: ref.watch(rpcEndpointProvider).networkName,
    );
    final fee = ref.watch(vaultFeeProvider(query));
    if (fee.isLoading) {
      return VaultAmountNotice(
        l.postQuantumCheckingFee,
        kind: VaultNoticeKind.checking,
      );
    }
    if (!fee.hasError) {
      return amount + fee.requireValue > available
          ? VaultAmountNotice(l.postQuantumFeeShortfall)
          : null;
    }
    error = fee.error!;
    retry = () => ref.invalidate(vaultFeeProvider(query));
  }
  final limit = quantumSafeSignerLimit(error);
  if (limit != null &&
      limit.sendableZatoshi > BigInt.zero &&
      (amount == null || limit.sendableZatoshi < amount)) {
    final suggested = _balance(limit.sendableZatoshi, hidden);
    return VaultAmountNotice(
      l.postQuantumSignerLimit(suggested),
      action: l.postQuantumUseAmount,
      onAction: () => applySuggestion(limit.sendableZatoshi),
    );
  }
  final message = error.toString().toLowerCase();
  // Explained in a dialog instead (_explainPrivateQueries).
  if (isPrivateRetrievalRequired(error)) return null;
  final upgradeHold = networkUpgradeHoldMessage(l, error);
  if (upgradeHold != null) return VaultAmountNotice(upgradeHold);
  // A cached receiver can precede the PQ index. Continue runs the
  // authoritative discovery needed to bring it up to date.
  if (retry != null &&
      (message.contains('sync quantum-safe funds') ||
          message.contains('sync before sending'))) {
    return null;
  }
  if (isSendShortfall(message)) {
    // Old keys can't pay the vault from NU9 on.
    final upgradeFirst =
        pool == SendFunding.ironwood.pool &&
        ref.watch(
          syncProvider.select(
            (sync) => PoolCrossing.ironwoodToNewKeys.holdsFundsIn(
              sync.value ?? SyncState(),
            ),
          ),
        );
    return VaultAmountNotice(
      upgradeFirst ? l.sendMigrateOldKeysFirst : l.postQuantumFeeShortfall,
    );
  }
  if (limit != null ||
      message.contains('toolarge') ||
      message.contains('too large')) {
    return VaultAmountNotice(l.postQuantumTransactionTooLarge);
  }
  if (retry != null) {
    return VaultAmountNotice(
      l.postQuantumFeeUnavailable,
      kind: VaultNoticeKind.retry,
      action: l.commonRetry,
      onAction: retry,
    );
  }
  return VaultAmountNotice(
    l.quantumSafeMoveInFailed,
    kind: VaultNoticeKind.retry,
  );
}

/// Only a Max tap may replace the draft with the device limit. An exact
/// amount entered by hand still gets an explicit choice in _amountNotice.
class _VaultAmountController extends TextEditingController {
  String? _limitedBy;

  @override
  set value(TextEditingValue next) {
    if (next.text != text) _limitedBy = null;
    super.value = next;
  }

  void fill(BigInt amount, {String? limitedBy}) {
    final text = ZecAmount.fromZatoshi(amount).activityDetail.amountText;
    value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _limitedBy = limitedBy;
  }

  Object? handleMaxError(Object error) {
    final limit = quantumSafeSignerLimit(error);
    if (limit == null || limit.sendableZatoshi <= BigInt.zero) return error;
    fill(limit.sendableZatoshi, limitedBy: limit.device);
    return null;
  }

  VaultAmountNotice? warning(BuildContext context, bool hidden) {
    final device = _limitedBy;
    if (device == null) return null;
    return VaultAmountNotice(
      context.l10n.postQuantumSignerLimit(
        _balance(parseZecAmount(text), hidden),
      ),
      kind: VaultNoticeKind.capped,
    );
  }
}

/// Settings › Quantum vault: first visit when empty, otherwise the vault.
class QuantumVaultStorageRoute extends ConsumerWidget {
  const QuantumVaultStorageRoute({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Option A's page carries the unavailable state. Hardware accounts use this
    // vault too: Deposit and Withdraw are ordinary payments their device signs.
    if (!homeShowsQuantumSafe(ref)) return const QuantumSafeStorageScreen();
    final accountUuid = ref.watch(accountProvider).value?.activeAccountUuid;
    final canDeposit =
        ref.watch(
          signerRefusalProvider((
            accountUuid,
            SignerCapability.quantumSafeDeposit,
          )),
        ) ==
        null;
    final canWithdraw =
        ref.watch(
          signerRefusalProvider((
            accountUuid,
            SignerCapability.quantumSafeToOwnShielded,
          )),
        ) ==
        null;
    final total = vaultAccountTotal(ref);
    final displayed = homeQuantumSafeTotal(ref);
    final confirming = vaultConfirming(ref);
    final available = homeQuantumSafeAvailable(ref, total);
    final incoming = confirming != null && confirming > BigInt.zero;
    final funded = total != null && total > BigInt.zero;
    final canSpend =
        funded && (!incoming || (available ?? BigInt.zero) > BigInt.zero);
    final hidden = ref.watch(privacyModeProvider);
    void moveIn() {
      unawaited(AppHaptics.action());
      unawaited(context.push(kQuantumSafeMoveInRoute));
    }

    void howItWorks() => unawaited(context.push(kQuantumSafeHowItWorksRoute));
    final introduced = ref.watch(postQuantumIntroProvider);
    if (introduced.value != true) {
      return QuantumVaultEmptyView(
        onMoveIn: () =>
            unawaited(ref.read(postQuantumIntroProvider.notifier).complete()),
        onHowItWorks: howItWorks,
      );
    }
    return QuantumVaultView(
      amountText: _amount(displayed, hidden),
      balanceTooltip: incoming && !hidden
          ? context.l10n.quantumVaultBalanceTooltip(
              _balance(available, hidden),
              _balance(confirming, hidden),
            )
          : null,
      fiatText: _fiat(ref, displayed, hidden),
      // shortcut: no per-transaction vault history from the wallet yet; add
      // entries once Activity can tell vault moves apart.
      activity: const [],
      hasFunds: funded || incoming,
      onSend: !canSpend
          ? null
          : () => unawaited(
              context.push('/send', extra: vaultSendPrefill(context)),
            ),
      onMoveIn: canDeposit ? moveIn : null,
      onMoveOut: canWithdraw && canSpend
          ? () {
              unawaited(AppHaptics.action());
              unawaited(context.push(kQuantumVaultMoveOutRoute));
            }
          : null,
      onShowAddress: () => unawaited(context.push('/receive?pool=transparent')),
      onHowItWorks: howItWorks,
    );
  }
}

/// Vault › Show vault address.
class QuantumVaultAddressRoute extends StatelessWidget {
  const QuantumVaultAddressRoute({super.key});

  @override
  Widget build(BuildContext context) => kAppFormFactor == AppFormFactor.mobile
      ? const MobileReceiveScreen(initialType: ReceiveAddressType.transparent)
      : const ReceiveScreen(initialType: ReceiveAddressType.transparent);
}

/// Move in: source, amount and Max; Continue opens "Before you move".
class QuantumVaultMoveInRoute extends ConsumerStatefulWidget {
  const QuantumVaultMoveInRoute({super.key});

  @override
  ConsumerState<QuantumVaultMoveInRoute> createState() =>
      _QuantumVaultMoveInRouteState();
}

// The amount page and the modal subscribe independently. Max and the
// proposal still check spendability against the latest wallet state.
({BigInt? shielded, BigInt? transparent}) _depositBalances(
  WidgetRef ref,
  String? account,
) {
  return ref.watch(
    syncProvider.select((state) {
      final sync = state.value;
      if (account == null ||
          sync == null ||
          sync.accountUuid != account ||
          !sync.hasDisplayBalance) {
        return (shielded: null, transparent: null);
      }
      return (
        shielded: sync.displayIronwoodBalance,
        transparent: sync.transparentBalance,
      );
    }),
  );
}

WatchDepositBalances watchDepositBalances(String? account) => (ref) {
  final (:shielded, :transparent) = _depositBalances(ref, account);
  return (
    shielded: _amount(shielded, false),
    transparent: _amount(transparent, false),
  );
};

class _QuantumVaultMoveInRouteState
    extends ConsumerState<QuantumVaultMoveInRoute> {
  final _controller = _VaultAmountController();
  final _focusNode = FocusNode();
  QuantumVaultSource? _source;

  /// Discovery, then this account's Quantum-Safe address, started lazily by
  /// Max or Continue so preparing the wallet never holds up the amount form.
  Future<String>? _address;
  String? _preparedReceiver;
  Object? _error;
  bool _busy = false;
  String? _account;
  int _accountGeneration = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() => setState(() => _error = null));
    _load(ref.read(accountProvider).value?.activeAccountUuid);
    ref.listenManual(
      accountProvider.select((value) => value.value?.activeAccountUuid),
      (_, account) => setState(() => _load(account)),
    );
  }

  void _load(String? account) {
    _accountGeneration++;
    _account = account;
    _source = null;
    _busy = false;
    _error = null;
    _controller.clear();
    _address = null;
    _preparedReceiver = null;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function(String address) action, {
    QuantumVaultSource? maxSource,
  }) async {
    final account = _account;
    final generation = _accountGeneration;
    if (account == null || _busy) return;
    final source = _source;
    final text = _controller.text;
    bool sameDraft() => _source == source && _controller.text == text;
    final cleanup = ref.read(quantumVaultProposalCleanupProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await cleanup.reconcileAccount(account)) {
        if (mounted) {
          showAppToast(context, context.l10n.commonCancelFailedRetry);
        }
        return;
      }
      if (!mounted ||
          _accountGeneration != generation ||
          _account != account ||
          !sameDraft() ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      // A cached receiver suffices for a shielded quote. Never promote it
      // to the prepared address used by Continue or a transparent deposit.
      final cached = maxSource == QuantumVaultSource.shielded
          ? ref.read(vaultCachedReceiverProvider(account)).value
          : null;
      final receiver =
          cached ??
          await (_address ??= ref.read(quantumVaultReceiverLoaderProvider)(
            ref,
            account,
            prepareForSend: true,
          ));
      if (!mounted ||
          _accountGeneration != generation ||
          _account != account ||
          !sameDraft() ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      if (cached == null) setState(() => _preparedReceiver = receiver);
      await action(receiver);
    } catch (error) {
      if (mounted && _accountGeneration == generation && _account == account) {
        if (quantumSafeSignerLimit(error) == null) _address = null;
        if (sameDraft() && ModalRoute.of(context)?.isCurrent != false) {
          setState(() {
            _error = maxSource == null
                ? error
                : _controller.handleMaxError(error);
          });
        }
      }
    } finally {
      if (mounted && _accountGeneration == generation && _account == account) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _max(String account, QuantumVaultSource source) {
    final generation = _accountGeneration;
    final originalText = _controller.text;
    _source = source;
    final ironwoodQuote = source == QuantumVaultSource.shielded;
    return _run((address) async {
      final estimate = await ref
          .read(syncProvider.notifier)
          .runWithAuthoritativeSpendable(
            accountUuid: account,
            quantumSafe: !ironwoodQuote,
            operation: () async => rust_sync.estimateVaultMax(
              dbPath: await getWalletDbPath(),
              network: ref.read(rpcEndpointProvider).networkName,
              accountUuid: account,
              toAddress: address,
              fundingPool: _depositFundingPool(source),
            ),
          );
      if (mounted &&
          _accountGeneration == generation &&
          _account == account &&
          _controller.text == originalText &&
          (_source ?? source) == source) {
        _controller.fill(estimate.amountZatoshi);
      }
    }, maxSource: source);
  }

  Future<void> _continue(
    String account,
    QuantumVaultSource source,
    BigInt amount,
  ) => _run((address) async {
    unawaited(AppHaptics.action());
    if (!mounted) return;
    final owner = ModalRoute.of(context);
    await _waitForVaultNavigation(
      context
          .push<rust_sync.ApiWalletError>(
            kQuantumSafeBeforeMoveRoute,
            extra: QuantumVaultMoveDraft(
              accountUuid: account,
              source: source,
              address: address,
              amountZatoshi: amount,
            ),
          )
          .then<void>((error) {
            if (mounted &&
                error != null &&
                _account == account &&
                _source == source &&
                parseZecAmount(_controller.text) == amount) {
              setState(() => _error = error);
            }
          }),
      owner,
    );
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (!homeShowsQuantumSafe(ref)) return const QuantumSafeMoveInScreen();
    final account = ref.watch(accountProvider).value?.activeAccountUuid;
    final hidden = ref.watch(privacyModeProvider);
    final (:shielded, :transparent) = _depositBalances(ref, account);
    final known = shielded != null && transparent != null;
    final shieldedWait = FundingWait.watch(
      ref,
      account,
      shielded,
      funding: SendFunding.ironwood,
    );
    // A first deposit can be confirming before either source has spendable
    // funds. Keep the source stable when another pool becomes available.
    final canUseShielded =
        ref.watch(
          signerRefusalProvider((
            account,
            SignerCapability.shieldedToQuantumSafe,
          )),
        ) ==
        null;
    final source = !canUseShielded
        ? QuantumVaultSource.transparent
        : _source ??
              (known &&
                      (shielded > BigInt.zero ||
                          (transparent == BigInt.zero && shieldedWait != null))
                  ? QuantumVaultSource.shielded
                  : QuantumVaultSource.transparent);
    if (known && _controller.text.isNotEmpty) _source ??= source;
    final available = switch (source) {
      QuantumVaultSource.shielded => shielded,
      QuantumVaultSource.transparent => transparent,
    };
    final amount = parseZecAmount(_controller.text);
    final valid =
        amount != null &&
        amount > BigInt.zero &&
        available != null &&
        amount < available;
    final wait = source == QuantumVaultSource.shielded ? shieldedWait : null;
    final short =
        amount != null &&
        available != null &&
        amount >= available &&
        amount > BigInt.zero;
    final waitLabel = _error == null && !_busy && short
        ? wait?.label(context, amount)
        : null;
    final receiver =
        _preparedReceiver ??
        (account == null
            ? null
            : ref.watch(vaultCachedReceiverProvider(account)).value);
    _explainPrivateQueries(
      this,
      ref,
      () => _error,
      () => setState(() => _error = null),
    );
    final notice = _amountNotice(
      context,
      ref,
      account: account,
      address: receiver,
      pool: _depositFundingPool(source),
      available: available,
      amount: amount,
      applySuggestion: (value) => setState(() {
        _error = null;
        _controller.fill(value);
      }),
      error: _error,
      busy: _busy,
      hidden: hidden,
      insufficient: short && waitLabel == null
          ? (source == QuantumVaultSource.shielded
                ? l10n.sendInsufficientBalanceShielded
                : l10n.sendInsufficientBalanceTex)
          : null,
    );
    return QuantumVaultMoveInView(
      wait: wait,
      waitLabel: waitLabel,
      watchBalances: watchDepositBalances(account),
      source: source,
      controller: _controller,
      focusNode: _focusNode,
      shieldedText: _amount(shielded, hidden),
      transparentText: _amount(transparent, hidden),
      amountText: '',
      fiatText: _fiat(ref, amount, false),
      priceLoading: _waitingForPrice(ref),
      vaultAddress: receiver ?? '',
      vaultBalance: _balance(vaultAccountTotal(ref), hidden),
      notice: notice ?? _controller.warning(context, hidden),
      onSourceChanged: !canUseShielded
          ? null
          : (value) {
              if (_account != account || value == source) return;
              unawaited(AppHaptics.selection());
              setState(() {
                _source = value;
                // Clearing an already empty field does not notify its listeners.
                _error = null;
                _controller.clear();
              });
              // Back to the amount, which also keeps the switch free of a focus ring.
              _focusNode.requestFocus();
            },
      onMax:
          account != null &&
              notice?.kind != VaultNoticeKind.syncing &&
              !_busy &&
              (wait == null || available != BigInt.zero)
          ? () => unawaited(_max(account, source))
          : null,
      onContinue:
          valid &&
              account != null &&
              !_busy &&
              (notice == null ||
                  _error != null && notice.kind == VaultNoticeKind.retry)
          ? () async => _continue(account, source, amount)
          : null,
    );
  }
}

/// "Before you move": the acknowledgement, then the proposal and Review.
class QuantumVaultBeforeMoveRoute extends ConsumerStatefulWidget {
  const QuantumVaultBeforeMoveRoute({required this.draft, super.key});

  final QuantumVaultMoveDraft draft;

  @override
  ConsumerState<QuantumVaultBeforeMoveRoute> createState() =>
      _QuantumVaultBeforeMoveRouteState();
}

class _QuantumVaultBeforeMoveRouteState
    extends ConsumerState<QuantumVaultBeforeMoveRoute> {
  bool _understood = false;
  bool _proposing = false;
  SendErrorMessage? _error;

  Future<void> _continue() async {
    if (_proposing ||
        !_understood ||
        ref.read(accountProvider).value?.activeAccountUuid !=
            widget.draft.accountUuid) {
      return;
    }
    unawaited(AppHaptics.action());
    final draft = widget.draft;
    final syncNotifier = ref.read(syncProvider.notifier);
    final cleanup = ref.read(quantumVaultProposalCleanupProvider);
    final route = ModalRoute.of(context);
    setState(() {
      _proposing = true;
      _error = null;
    });
    try {
      if (!await cleanup.reconcileAccount(draft.accountUuid)) {
        if (mounted) {
          setState(
            () =>
                _error = SendErrorMessage(context.l10n.commonCancelFailedRetry),
          );
        }
        return;
      }
      if (!mounted ||
          route?.isCurrent == false ||
          ref.read(accountProvider).value?.activeAccountUuid !=
              draft.accountUuid) {
        return;
      }
      Future<void>? reviewNavigation;
      await cleanup.trackCreation(draft.accountUuid, () async {
        final args = await ref.read(quantumVaultProposeMoveProvider)(
          ref,
          draft,
        );
        if (!mounted ||
            route?.isCurrent == false ||
            ref.read(accountProvider).value?.activeAccountUuid !=
                draft.accountUuid) {
          await cleanup.release(args, syncNotifier);
          return;
        }
        reviewNavigation = context
            .push<rust_sync.ApiWalletError>(
              kQuantumVaultReviewRoute,
              extra: args,
            )
            .then<void>((error) {
              // Requoting after device cancellation can hit the same limit as the
              // initial proposal. Return it to the original amount entry.
              if (error != null && mounted && route?.isCurrent == true) {
                context.pop(error);
              }
            });
      });
      // Review owns the proposal after publication. A Send completion or sidebar
      // go() can remove it without completing push(), so its route lifetime must
      // not keep the account's creation lease and block the next Vault move.
      if (reviewNavigation != null) {
        await _waitForVaultNavigation(reviewNavigation!, route);
      }
    } catch (error) {
      if (mounted) {
        if (error is rust_sync.ApiWalletError &&
            quantumSafeSignerLimit(error) != null &&
            route?.isCurrent == true) {
          context.pop(error);
          return;
        }
        setState(() => _error = SendErrorMessage.proposal(context.l10n, error));
      }
    } finally {
      if (mounted) setState(() => _proposing = false);
    }
  }

  @override
  Widget build(BuildContext context) => QuantumVaultBeforeMoveView(
    amountText: _amount(widget.draft.amountZatoshi, false),
    understood: _understood,
    error: _error?.text(privacyModeEnabled: ref.watch(privacyModeProvider)),
    onUnderstoodChanged: _proposing
        ? null
        : () {
            unawaited(AppHaptics.selection());
            setState(() => _understood = !_understood);
          },
    onContinue: _proposing ? null : _continue,
  );
}

/// Shared by Review and Move out. The cleanup owner outlives a removed route;
/// a normal Cancel stays here until native release and balance refresh succeed.
mixin _ProposalReview<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  SendReviewArgs? get proposal;
  Future<void>? get pendingCreation => null;
  bool _handedOff = false;
  bool _needsProposal = false;
  bool _refreshing = false;
  void replaceProposal(SendReviewArgs next);
  void returnSignerLimit(rust_sync.ApiWalletError error);
  bool _released = false;
  bool _abandoned = false;
  bool _cancelling = false;
  late final SyncNotifier _syncNotifier;
  late final QuantumVaultProposalCleanup _cleanup;

  bool _desktopSigning = false;
  bool get canConfirm =>
      !_abandoned && !_cancelling && !_released && !_refreshing && !_handedOff;

  Future<void> confirm() async {
    final args = proposal;
    if (!mounted ||
        args == null ||
        !canConfirm ||
        ModalRoute.of(context)?.isCurrent == false ||
        ref.read(accountProvider).value?.activeAccountUuid !=
            args.proposalAccountUuid) {
      return;
    }
    final account = ref.read(accountProvider).value?.activeAccount;
    if (account == null ||
        !quantumSafeAccountSupported(
          account,
          ref.read(bonsaiHardwareEnabledProvider),
          networkName: ref.read(rpcEndpointProvider).networkName,
        )) {
      return;
    }
    unawaited(AppHaptics.action());
    if (_needsProposal) {
      await _refreshProposal(args);
      return;
    }
    await _signOrSubmit(args);
  }

  Future<void> _signOrSubmit(SendReviewArgs args) async {
    final account = ref.read(accountProvider).value?.activeAccount;
    if (account == null || account.uuid != args.proposalAccountUuid) return;
    if (account.isKeystone) return _signOnKeystone(args);
    if (!account.isVaultSigner) return _openStatus(args);

    setState(() => _handedOff = true);
    bool ownsReview() => mounted && !_abandoned && identical(proposal, args);
    try {
      final signed = await prepareSendStatus(
        ref,
        args,
        HardwareSignerKind.vault,
      );
      if (signed is VaultSignedReview) {
        if (mounted &&
            ownsReview() &&
            ModalRoute.of(context)?.isCurrent == true) {
          await _openStatus(signed);
          return;
        }
        await signed.payment.cancel();
      }
    } catch (error) {
      // A failed QR route or owner cancellation still needs native release.
      if (mounted &&
          ownsReview() &&
          ModalRoute.of(context)?.isCurrent == true) {
        final message = SendErrorMessage.proposal(context.l10n, error);
        showAppToast(context, message.visible, hiddenMessage: message.hidden);
      }
    }
    final released = await _cleanup.release(args, _syncNotifier);
    if (!ownsReview()) return;
    if (released) {
      _signingCancelled();
    } else {
      setState(() => _handedOff = false);
      await cancel();
    }
  }

  /// Shows [args] to the Keystone, then hands the signed payment to the
  /// status screen. A cancelled request keeps Review open for a new proposal.
  Future<void> _signOnKeystone(SendReviewArgs args) async {
    // The signer owns cleanup while its QR is live. Only a signed result
    // can transfer that responsibility to the status screen.
    setState(() {
      _handedOff = true;
      _desktopSigning = kAppFormFactor == AppFormFactor.desktop;
    });
    if (_desktopSigning) return;

    final signed = await context.push<KeystoneBroadcastArgs>(
      '/send/keystone-sign',
      extra: args,
    );
    if (!mounted ||
        _abandoned ||
        !identical(proposal, args) ||
        ModalRoute.of(context)?.isCurrent != true) {
      await _cleanup.release(args, _syncNotifier);
      return;
    }
    if (ref.read(accountProvider).value?.activeAccountUuid !=
        args.proposalAccountUuid) {
      setState(() => _handedOff = false);
      await cancel();
      return;
    }
    if (signed == null) {
      // Like a cancelled Ledger request, the next Confirm prepares a new
      // proposal. A failed release leaves through Cancel, which retries it.
      if (await _cleanup.release(args, _syncNotifier)) {
        if (mounted && identical(proposal, args)) _signingCancelled();
      } else if (mounted) {
        setState(() => _handedOff = false);
        await cancel();
      }
      return;
    }

    ref.read(sendStatusRoutePayloadProvider.notifier).retain(signed);
    unawaited(
      context.push<void>(
        sendStatusRouteLocation(args.sendFlowId),
        extra: signed,
      ),
    );
  }

  /// Returns to Review after the old proposal was released. A signature
  /// that came back after an account switch closes Review instead.
  void _signingCancelled() {
    setState(() {
      _handedOff = false;
      _desktopSigning = false;
      _needsProposal = true;
    });
    final args = proposal;
    if (args != null &&
        ref.read(accountProvider).value?.activeAccountUuid !=
            args.proposalAccountUuid) {
      unawaited(cancel());
    }
  }

  Future<void> _openStatus(SendReviewArgs args) async {
    setState(() => _handedOff = true);
    ref.read(sendStatusRoutePayloadProvider.notifier).retain(args);
    final result = await context.push<Object?>(
      sendStatusRouteLocation(args.sendFlowId),
      extra: args,
    );
    if (!mounted || result is! LedgerReviewReturn || proposal != args) return;
    // Status already discarded the old proposal and refreshed its inputs.
    setState(() {
      _handedOff = false;
      _needsProposal = true;
    });
    if (result == LedgerReviewReturn.notAccepted) {
      showAppToast(context, context.l10n.ledgerFailureMsgRejectedNewRequest);
    }
  }

  // Never replay the previous signing stream. Only an explicit second tap
  // may reserve inputs again, and a changed fee needs another review.
  Future<void> _refreshProposal(SendReviewArgs old) async {
    setState(() => _refreshing = true);
    final account = old.proposalAccountUuid;
    final route = ModalRoute.of(context);
    bool current() =>
        mounted &&
        !_abandoned &&
        proposal == old &&
        route?.isCurrent != false &&
        ref.read(accountProvider).value?.activeAccountUuid == account;
    try {
      if (!await _cleanup.reconcileAccount(account)) {
        if (mounted && current()) {
          showAppToast(context, context.l10n.commonCancelFailedRetry);
        }
        return;
      }
      if (!current()) return;
      await _cleanup.trackCreation(account, () async {
        final next = old.flowKind == SendFlowKind.quantumSafeMoveOut
            ? await ref.read(postQuantumWithdrawProposerProvider)(
                ref,
                account,
                old.address,
                old.amountZatoshi,
              )
            : await ref.read(quantumVaultProposeMoveProvider)(
                ref,
                QuantumVaultMoveDraft(
                  accountUuid: account,
                  address: old.address,
                  amountZatoshi: old.amountZatoshi,
                  source: old.fundingPool == 'ironwood'
                      ? QuantumVaultSource.shielded
                      : QuantumVaultSource.transparent,
                ),
              );
        if (!mounted || !current()) {
          await _cleanup.release(next, _syncNotifier);
          return;
        }
        setState(() {
          replaceProposal(next);
          _needsProposal = false;
        });
        if (next.feeZatoshi != old.feeZatoshi ||
            next.address != old.address ||
            next.amountZatoshi != old.amountZatoshi ||
            next.fundingPool != old.fundingPool) {
          showAppToast(context, context.l10n.sendFeeUpdatedAfterSync);
          return;
        }
        unawaited(_signOrSubmit(next));
      });
    } catch (error) {
      if (mounted && current()) {
        if (error is rust_sync.ApiWalletError &&
            quantumSafeSignerLimit(error) != null) {
          returnSignerLimit(error);
          return;
        }
        showAppToast(
          context,
          friendlyProposeSendError(
            context.l10n,
            error,
            privacyModeEnabled: ref.read(privacyModeProvider),
            flowKind: old.flowKind,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> cancel() async {
    if (!mounted ||
        _cancelling ||
        _handedOff ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    if (_released) {
      context.pop();
      return;
    }
    final route = ModalRoute.of(context);
    setState(() {
      _abandoned = true;
      _cancelling = true;
    });
    await pendingCreation;
    final args = proposal;
    final released =
        args == null ||
        _needsProposal ||
        await _cleanup.release(args, _syncNotifier);
    if (!mounted) return;
    setState(() {
      _released = released;
      _cancelling = false;
    });
    if (!released) {
      showAppToast(context, context.l10n.commonCancelFailedRetry);
      return;
    }
    // Let PopScope accept the programmatic pop before navigating.
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && route?.isCurrent != false) context.pop();
  }

  Widget guardReview(Widget child) {
    if (_desktopSigning && proposal != null) {
      return SendReviewScreen.vaultKeystone(
        args: proposal!,
        vaultReview: child,
        onCancelled: _signingCancelled,
      );
    }
    return PopScope<Object?>(
      canPop:
          _released ||
          _handedOff ||
          (proposal == null && pendingCreation == null),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(releaseAfterExit());
        } else {
          unawaited(cancel());
        }
      },
      child: child,
    );
  }

  @override
  void initState() {
    super.initState();
    _syncNotifier = ref.read(syncProvider.notifier);
    _cleanup = ref.read(quantumVaultProposalCleanupProvider);
  }

  Future<void> releaseAfterExit() async {
    _abandoned = true;
    final args = proposal;
    if (args != null && !_needsProposal && !_handedOff && !_released) {
      _released = await _cleanup.release(args, _syncNotifier);
    }
  }

  @override
  void dispose() {
    unawaited(releaseAfterExit());
    super.dispose();
  }
}

/// Review move: the proposed move into the vault.
class QuantumVaultReviewRoute extends ConsumerStatefulWidget {
  const QuantumVaultReviewRoute({required this.args, super.key});

  final SendReviewArgs args;

  @override
  ConsumerState<QuantumVaultReviewRoute> createState() =>
      _QuantumVaultReviewRouteState();
}

class _QuantumVaultReviewRouteState
    extends ConsumerState<QuantumVaultReviewRoute>
    with _ProposalReview {
  @override
  SendReviewArgs get proposal => _replacement ?? widget.args;
  SendReviewArgs? _replacement;
  @override
  void replaceProposal(SendReviewArgs next) => _replacement = next;

  @override
  void returnSignerLimit(rust_sync.ApiWalletError error) {
    // The cancelled proposal was already discarded by the status route.
    context.pop(error);
  }

  @override
  Widget build(BuildContext context) {
    final args = proposal;
    return guardReview(
      QuantumVaultReviewView(
        kind: args.fundingPool == 'ironwood'
            ? QuantumVaultMoveKind.shielded
            : QuantumVaultMoveKind.transparent,
        amountText: _amount(args.amountZatoshi, false),
        fiatText: _fiat(ref, args.amountZatoshi, false),
        shieldedText: '',
        transparentText: '',
        feeText: _amount(args.feeZatoshi, false),
        vaultAddressText: args.address,
        pictureId: ref
            .watch(accountProvider)
            .value
            ?.activeAccount
            ?.profilePictureId,
        cancelling: _cancelling,
        onConfirm: canConfirm ? confirm : null,
        onCancel: _cancelling ? null : () => unawaited(cancel()),
      ),
    );
  }
}

/// Withdraw a receiver amount from the vault to this account's shielded pool.
class QuantumVaultMoveOutRoute extends ConsumerStatefulWidget {
  const QuantumVaultMoveOutRoute({super.key});

  @override
  ConsumerState<QuantumVaultMoveOutRoute> createState() =>
      _QuantumVaultMoveOutRouteState();
}

class _QuantumVaultMoveOutRouteState
    extends ConsumerState<QuantumVaultMoveOutRoute>
    with _ProposalReview {
  SendReviewArgs? _args;
  int _signingCoins = 0;
  Object? _error;
  Future<void>? _creation;
  bool _busy = false;
  String? _account;
  int _generation = 0;
  Future<String>? _receiver;
  String? _address;
  final _amountController = _VaultAmountController();

  @override
  SendReviewArgs? get proposal => _args;
  @override
  void returnSignerLimit(rust_sync.ApiWalletError error) {
    setState(() {
      _needsProposal = false;
      _args = null;
      _signingCoins = 0;
      _error = error;
    });
  }

  @override
  void replaceProposal(SendReviewArgs next) {
    // Retain the estimate under the signing sheet after native handoff.
    _args = next;
    _signingCoins =
        ref.read(accountProvider).value?.activeAccount?.isLedger == true
        ? ledgerBonsaiProposalCoins(ref, next)
        : 0;
  }

  @override
  Future<void>? get pendingCreation => _creation;

  @override
  void initState() {
    super.initState();
    _amountController.addListener(_amountChanged);
    _load(ref.read(accountProvider).value?.activeAccountUuid);
    ref.listenManual(
      accountProvider.select((value) => value.value?.activeAccountUuid),
      (_, account) => setState(() => _load(account)),
    );
  }

  void _load(String? account) {
    final previous = _args;
    if (previous != null && !_handedOff && !_needsProposal) {
      unawaited(_cleanup.release(previous, _syncNotifier));
    }
    // The old signer still owns its proposal. Its return is ignored after
    // an account change, so the new draft must clear the handoff itself.
    _handedOff = false;
    _desktopSigning = false;
    _signingCoins = 0;
    _needsProposal = false;
    _generation++;
    _account = account;
    _args = null;
    _error = null;
    _creation = null;
    _busy = false;
    _address = null;
    _receiver = null;
    _amountController.clear();
    if (account != null) unawaited(_loadReceiver(account, _generation));
  }

  Future<String> _loadReceiver(String account, int generation) async {
    try {
      final address = await (_receiver ??= ref.read(
        postQuantumWithdrawReceiverProvider,
      )(ref, account));
      if (_current(account, generation)) setState(() => _address = address);
      return address;
    } catch (error) {
      if (_current(account, generation)) {
        _receiver = null;
        setState(() => _error = error);
      }
      // Initial display loads are best effort; actions retry and report errors.
      return '';
    }
  }

  bool _current(String account, int generation) =>
      mounted &&
      _generation == generation &&
      _account == account &&
      !_abandoned &&
      !_handedOff &&
      ref.read(accountProvider).value?.activeAccountUuid == account;

  void _amountChanged() => setState(() => _error = null);

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  Future<void> _run(String account, {BigInt? amount}) async {
    if (_busy || !canConfirm || _args != null) return;
    final generation = _generation;
    final originalText = _amountController.text;
    bool currentDraft() =>
        _current(account, generation) && _amountController.text == originalText;
    setState(() {
      _busy = true;
      _error = null;
    });
    final work = () async {
      try {
        if (!await _cleanup.reconcileAccount(account)) {
          throw StateError('Pending proposal cleanup');
        }
        if (!mounted ||
            !currentDraft() ||
            ModalRoute.of(context)?.isCurrent == false) {
          return;
        }
        final address = await _loadReceiver(account, generation);
        if (!mounted ||
            !currentDraft() ||
            ModalRoute.of(context)?.isCurrent == false) {
          return;
        }
        if (address.isEmpty) throw StateError('Missing shielded receiver');
        if (amount == null) {
          final max = await ref.read(postQuantumWithdrawMaxProvider)(
            ref,
            account,
            address,
          );
          if (mounted &&
              currentDraft() &&
              ModalRoute.of(context)?.isCurrent != false) {
            _amountController.fill(max);
          }
        } else {
          await _cleanup.trackCreation(account, () async {
            final args = await ref.read(postQuantumWithdrawProposerProvider)(
              ref,
              account,
              address,
              amount,
            );
            if (mounted &&
                currentDraft() &&
                ModalRoute.of(context)?.isCurrent != false) {
              setState(() => replaceProposal(args));
            } else {
              await _cleanup.release(args, _syncNotifier);
            }
          });
        }
      } catch (error) {
        if (mounted &&
            currentDraft() &&
            ModalRoute.of(context)?.isCurrent != false) {
          setState(
            () => _error = amount == null
                ? _amountController.handleMaxError(error)
                : error,
          );
        }
      } finally {
        if (mounted && _generation == generation) {
          setState(() {
            _busy = false;
            _creation = null;
          });
        }
      }
    }();
    _creation = work;
    await work;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final args = _args;
    final hidden = ref.watch(privacyModeProvider);
    if (args == null) {
      final available = homeQuantumSafeAvailable(ref, vaultAccountTotal(ref));
      final account = ref.watch(accountProvider).value?.activeAccountUuid;
      final sync = ref.watch(syncProvider).value;
      final shielded =
          account != null &&
              sync != null &&
              sync.accountUuid == account &&
              sync.hasDisplayBalance
          ? sync.displayShieldedBalance
          : null;
      final value = parseZecAmount(_amountController.text);
      final wait = FundingWait.watch(
        ref,
        account,
        available,
        funding: SendFunding.vault,
      );
      final short =
          value != null &&
          available != null &&
          value >= available &&
          value > BigInt.zero;
      final waitLabel = short && _error == null && !_busy
          ? wait?.label(context, value)
          : null;
      _explainPrivateQueries(
        this,
        ref,
        () => _error,
        () => setState(() => _error = null),
      );
      final notice = _amountNotice(
        context,
        ref,
        account: account,
        address: _address,
        pool: 'quantum_safe_only',
        available: available,
        amount: value,
        applySuggestion: (value) => setState(() {
          _error = null;
          _amountController.fill(value);
        }),
        error: _error,
        busy: _busy,
        hidden: hidden,
        insufficient: short && waitLabel == null
            ? l10n.sendQuantumSafeInsufficient
            : null,
      );
      return guardReview(
        PostQuantumAmountView(
          wait: wait,
          waitLabel: waitLabel,
          title: kAppFormFactor == AppFormFactor.mobile
              ? l10n.postQuantumWithdrawMobileTitle
              : l10n.postQuantumWithdrawTitle,
          sourceLabel: kAppFormFactor == AppFormFactor.mobile
              ? l10n.poolQuantumSafe
              : l10n.quantumSafeStorageTitle,
          sourceIcon: AppIcons.postQuantum,
          controller: _amountController,
          fiatText: _fiat(ref, value, false),
          priceLoading: _waitingForPrice(ref),
          availableText: _balance(available, hidden),
          destinationBalance: _balance(shielded, hidden),
          destinationLabel: kAppFormFactor == AppFormFactor.mobile
              ? l10n.poolShielded
              : l10n.commonShieldedBalance,
          destinationIcon: AppIcons.shieldKeyhole,
          destinationAddress: _address ?? '',
          onMax:
              account != null &&
                  notice?.kind != VaultNoticeKind.syncing &&
                  !_busy &&
                  canConfirm &&
                  (wait == null || available != BigInt.zero)
              ? () => unawaited(_run(account))
              : null,
          onContinue:
              account != null &&
                  value != null &&
                  value > BigInt.zero &&
                  available != null &&
                  value < available &&
                  (notice == null ||
                      _error != null && notice.kind == VaultNoticeKind.retry) &&
                  !_busy &&
                  canConfirm
              ? () => unawaited(_run(account, amount: value))
              : null,
          notice: notice ?? _amountController.warning(context, hidden),
        ),
      );
    }
    final amount = args.amountZatoshi;
    final fee = args.feeZatoshi;
    return guardReview(
      QuantumVaultMoveOutView(
        amountText: _amount(amount, false),
        fiatText: _fiat(ref, amount, false),
        address: args.address,
        pictureId: ref
            .watch(accountProvider)
            .value
            ?.activeAccount
            ?.profilePictureId,
        feeText: _amount(fee, false),
        signingTime: ledgerSigningTimeText(context.l10n, _signingCoins),
        receiveText: _amount(amount, false),
        status: switch (null) {
          _ when _error != null => l10n.quantumSafeMoveInFailed,
          _ => null,
        },
        statusBusy: false,
        cancelling: _cancelling,
        onConfirm: canConfirm ? confirm : null,
        onCancel: _cancelling ? null : () => unawaited(cancel()),
      ),
    );
  }
}
