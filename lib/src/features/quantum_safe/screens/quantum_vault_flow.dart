/// Desktop Quantum vault (Bonsai Regtest): the v2 views in
/// `quantum_vault_screens.dart`, fed with wallet state and routed.
///
/// Move in pays an amount to this account's own Quantum-Safe address through
/// the Send proposal (Ironwood notes with `fundingPool: 'ironwood'`, otherwise
/// legacy transparent coins); Move out is Home's same-account conversion of
/// everything in the vault. Confirming hands the proposal to the Send status
/// route, which owns authentication, signing and broadcast.
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/feedback/app_haptics.dart';
import '../../../core/formatting/address_display.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../providers/account_provider.dart';
import '../../../providers/privacy_mode_provider.dart';
import '../../../providers/receive_address_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/sync_provider.dart';
import '../../../providers/zec_price_change_provider.dart';
import '../../../rust/api/sync.dart' as rust_sync;
import '../../home/widgets/home_balance_breakdown.dart';
import '../../home/widgets/quantum_safe_conversion_actions.dart';
import '../../send/services/send_flow.dart';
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
final quantumVaultReceiverLoaderProvider = Provider<QuantumVaultReceiverLoader>(
  (_) => (ref, account, {prepareForSend = false}) async {
    final service = ref.read(receiveAddressServiceProvider);
    return prepareForSend
        ? service.prepareBonsaiReceiveAddress(account)
        : service.loadBonsaiReceiveAddress(account);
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

  String? get fundingPool =>
      source == QuantumVaultSource.shielded ? 'ironwood' : 'transparent';
}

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

/// Uses the same native conversion path as Home, with a deterministic test seam.
final quantumVaultProposeMoveOutProvider =
    Provider<Future<SendReviewArgs> Function(WidgetRef, String)>(
      (_) =>
          (ref, account) => proposeQuantumSafeConversionArgs(
            ref,
            account,
            'quantum_safe',
            newSendFlowId(),
          ),
    );

String _amount(BigInt? value, bool hidden) => value == null
    ? '—'
    : hideAmountIfPrivacyMode(
        ZecAmount.fromZatoshi(value).activityDetail.amountText,
        privacyModeEnabled: hidden,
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

void _copy(BuildContext context, String address) {
  unawaited(Clipboard.setData(ClipboardData(text: address)));
  unawaited(AppHaptics.copy());
  showAppToast(context, context.l10n.commonAddressCopied);
}

/// Settings › Quantum vault: first visit when empty, otherwise the vault.
class QuantumVaultStorageRoute extends ConsumerWidget {
  const QuantumVaultStorageRoute({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Option A's page carries the unavailable state, and a hardware account's
    // vault, which receives but doesn't convert (see that page's `converts`).
    if (!homeShowsQuantumSafe(ref) ||
        ref.watch(accountProvider).value?.activeAccount?.isHardware == true) {
      return const QuantumSafeStorageScreen();
    }
    final total = homeQuantumSafeTotal(ref);
    final hidden = ref.watch(privacyModeProvider);
    void moveIn() {
      unawaited(AppHaptics.action());
      unawaited(context.push(kQuantumSafeMoveInRoute));
    }

    void howItWorks() => unawaited(context.push(kQuantumSafeHowItWorksRoute));
    if (total == BigInt.zero) {
      return QuantumVaultEmptyView(onMoveIn: moveIn, onHowItWorks: howItWorks);
    }
    return QuantumVaultView(
      amountText: _amount(total, hidden),
      fiatText: _fiat(ref, total, hidden),
      // shortcut: no per-transaction vault history from the wallet yet; add
      // entries once Activity can tell vault moves apart.
      activity: const [],
      onMoveIn: moveIn,
      // The vault total, not the tip-only available amount, which a fast
      // chain's constant catch-up syncs keep unknown.
      onMoveOut: total != null && total > BigInt.zero
          ? () {
              unawaited(AppHaptics.action());
              unawaited(context.push(kQuantumVaultMoveOutRoute));
            }
          : null,
      onShowAddress: () => unawaited(context.push(kQuantumVaultAddressRoute)),
      onHowItWorks: howItWorks,
    );
  }
}

/// Vault › Show vault address.
class QuantumVaultAddressRoute extends StatelessWidget {
  const QuantumVaultAddressRoute({super.key});

  @override
  Widget build(BuildContext context) =>
      const ReceiveScreen(initialType: ReceiveAddressType.transparent);
}

/// Move in: source, amount and Max; Continue opens "Before you move".
class QuantumVaultMoveInRoute extends ConsumerStatefulWidget {
  const QuantumVaultMoveInRoute({super.key});

  @override
  ConsumerState<QuantumVaultMoveInRoute> createState() =>
      _QuantumVaultMoveInRouteState();
}

class _QuantumVaultMoveInRouteState
    extends ConsumerState<QuantumVaultMoveInRoute> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  QuantumVaultSource? _source;

  /// Discovery, then this account's Quantum-Safe address, started lazily by
  /// Max or Continue so preparing the wallet never holds up the amount form.
  Future<String>? _address;
  Object? _error;
  bool _busy = false;
  String? _account;
  int _accountGeneration = 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(() => setState(() {}));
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
    if (account == null) return;
    // Defer discovery and key issuance until Max or Continue is requested.
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(String address) action) async {
    final account = _account;
    final generation = _accountGeneration;
    if (account == null || _busy) return;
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
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      final receiver = await (_address ??= ref.read(
        quantumVaultReceiverLoaderProvider,
      )(ref, account, prepareForSend: true));
      if (!mounted ||
          _accountGeneration != generation ||
          _account != account ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      await action(receiver);
    } catch (error) {
      if (mounted && _accountGeneration == generation && _account == account) {
        _address = null;
        setState(() => _error = error);
      }
    } finally {
      if (mounted && _accountGeneration == generation && _account == account) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _max(String account, QuantumVaultSource source) {
    final generation = _accountGeneration;
    return _run((address) async {
      final estimate = await ref
          .read(syncProvider.notifier)
          .runWithAuthoritativeSpendable(
            accountUuid: account,
            quantumSafe: true,
            operation: () async => rust_sync.estimateSendMax(
              dbPath: await getWalletDbPath(),
              network: ref.read(rpcEndpointProvider).networkName,
              accountUuid: account,
              toAddress: address,
              fundingPool: source == QuantumVaultSource.shielded
                  ? 'ironwood'
                  : 'transparent',
            ),
          );
      if (mounted &&
          _accountGeneration == generation &&
          _account == account &&
          (_source ?? source) == source) {
        _controller.text = ZecAmount.fromZatoshi(
          estimate.amountZatoshi,
        ).activityDetail.amountText;
      }
    });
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
      context.push<void>(
        kQuantumSafeBeforeMoveRoute,
        extra: QuantumVaultMoveDraft(
          accountUuid: account,
          source: source,
          address: address,
          amountZatoshi: amount,
        ),
      ),
      owner,
    );
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (!homeShowsQuantumSafe(ref)) return const QuantumSafeMoveInScreen();
    final account = ref.watch(accountProvider).value?.activeAccountUuid;
    final sync = ref.watch(syncProvider).value;
    final hidden = ref.watch(privacyModeProvider);
    // The last balances read for this account show at once; a catch-up sync
    // need not finish first. Max and the proposal re-check spendability.
    final known =
        account != null &&
        sync != null &&
        sync.accountUuid == account &&
        sync.hasDisplayBalance;
    final shielded = known ? sync.displayIronwoodBalance : null;
    final transparent = known ? sync.transparentBalance : null;
    final source =
        _source ??
        (shielded != null && shielded > BigInt.zero
            ? QuantumVaultSource.shielded
            : QuantumVaultSource.transparent);
    final available = source == QuantumVaultSource.shielded
        ? shielded
        : transparent;
    final amount = parseZecAmount(_controller.text);
    final valid =
        amount != null &&
        amount > BigInt.zero &&
        available != null &&
        amount <= available;
    final status = switch (null) {
      _ when _error != null => l10n.quantumSafeMoveInFailed,
      _ when !known || !_ready(ref) => l10n.quantumSafeMoveInSyncing,
      _ => null,
    };
    return QuantumVaultMoveInView(
      source: source,
      controller: _controller,
      focusNode: _focusNode,
      shieldedText: _amount(shielded, hidden),
      transparentText: _amount(transparent, hidden),
      totalText: '',
      amountText: '',
      fiatText: _fiat(ref, amount, hidden),
      vaultAddress: '',
      status: status,
      statusBusy: status != null && _error == null,
      onSourceChanged: (value) {
        unawaited(AppHaptics.selection());
        setState(() {
          _source = value;
          _controller.clear();
        });
        // Back to the amount, which also keeps the switch free of a focus ring.
        _focusNode.requestFocus();
      },
      onMax: account != null && !_busy
          ? () => unawaited(_max(account, source))
          : null,
      onContinue: valid && account != null && !_busy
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
  String? _error;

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
          setState(() => _error = context.l10n.commonCancelFailedRetry);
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
        reviewNavigation = context.push<void>(
          kQuantumVaultReviewRoute,
          extra: args,
        );
      });
      // Review owns the proposal after publication. A Send completion or sidebar
      // go() can remove it without completing push(), so its route lifetime must
      // not keep the account's creation lease and block the next Vault move.
      if (reviewNavigation != null) {
        await _waitForVaultNavigation(reviewNavigation!, route);
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = friendlyProposeSendError(
            context.l10n,
            error,
            privacyModeEnabled: ref.read(privacyModeProvider),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _proposing = false);
    }
  }

  @override
  Widget build(BuildContext context) => QuantumVaultBeforeMoveView(
    amountText: _amount(
      widget.draft.amountZatoshi,
      ref.watch(privacyModeProvider),
    ),
    understood: _understood,
    error: _error,
    onUnderstoodChanged: _proposing
        ? null
        : () {
            unawaited(AppHaptics.selection());
            setState(() => _understood = !_understood);
          },
    onContinue: _proposing ? null : _continue,
    onBack: () => context.pop(),
  );
}

/// Shared by Review and Move out. The cleanup owner outlives a removed route;
/// a normal Cancel stays here until native release and balance refresh succeed.
mixin _ProposalReview<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  SendReviewArgs? get proposal;
  Future<void>? get pendingCreation => null;
  bool _handedOff = false;
  bool _released = false;
  bool _abandoned = false;
  bool _cancelling = false;
  late final SyncNotifier _syncNotifier;
  late final QuantumVaultProposalCleanup _cleanup;

  bool get canConfirm => !_abandoned && !_cancelling && !_released;

  void confirm() {
    final args = proposal;
    if (!mounted ||
        args == null ||
        _handedOff ||
        !canConfirm ||
        ModalRoute.of(context)?.isCurrent == false ||
        ref.read(accountProvider).value?.activeAccountUuid !=
            args.proposalAccountUuid) {
      return;
    }
    setState(() => _handedOff = true);
    unawaited(AppHaptics.action());
    ref.read(sendStatusRoutePayloadProvider.notifier).retain(args);
    unawaited(
      context.push<void>(sendStatusRouteLocation(args.sendFlowId), extra: args),
    );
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
        args == null || await _cleanup.release(args, _syncNotifier);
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

  Widget guardReview(Widget child) => PopScope<Object?>(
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

  @override
  void initState() {
    super.initState();
    _syncNotifier = ref.read(syncProvider.notifier);
    _cleanup = ref.read(quantumVaultProposalCleanupProvider);
  }

  Future<void> releaseAfterExit() async {
    _abandoned = true;
    final args = proposal;
    if (args != null && !_handedOff && !_released) {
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
  SendReviewArgs get proposal => widget.args;

  @override
  Widget build(BuildContext context) {
    final args = widget.args;
    final hidden = ref.watch(privacyModeProvider);
    return guardReview(
      QuantumVaultReviewView(
        kind: args.fundingPool == 'ironwood'
            ? QuantumVaultMoveKind.shielded
            : QuantumVaultMoveKind.transparent,
        amountText: _amount(args.amountZatoshi, hidden),
        fiatText: _fiat(ref, args.amountZatoshi, hidden),
        shieldedText: '',
        transparentText: '',
        feeText: _amount(args.feeZatoshi, hidden),
        vaultAddressText: truncatedAddress(args.address),
        onCopyAddress: () => _copy(context, args.address),
        cancelling: _cancelling,
        onConfirm: canConfirm ? confirm : null,
        onCancel: _cancelling ? null : () => unawaited(cancel()),
      ),
    );
  }
}

/// Move out: everything available in the vault back to shielded.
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
  Object? _error;
  Future<void>? _creation;

  @override
  SendReviewArgs? get proposal => _args;
  @override
  Future<void>? get pendingCreation => _creation;

  @override
  void initState() {
    super.initState();
    final account = ref.read(accountProvider).value?.activeAccountUuid;
    if (account == null) return;
    unawaited(
      _creation = () async {
        try {
          if (!await _cleanup.reconcileAccount(account)) {
            if (mounted) setState(() => _error = true);
            return;
          }
          if (!mounted ||
              ModalRoute.of(context)?.isCurrent == false ||
              ref.read(accountProvider).value?.activeAccountUuid != account) {
            return;
          }
          await _cleanup.trackCreation(account, () async {
            final args = await ref.read(quantumVaultProposeMoveOutProvider)(
              ref,
              account,
            );
            if (mounted &&
                ModalRoute.of(context)?.isCurrent != false &&
                ref.read(accountProvider).value?.activeAccountUuid == account) {
              setState(() => _args = args);
            } else {
              await _cleanup.release(args, _syncNotifier);
            }
          });
        } catch (error) {
          if (mounted) setState(() => _error = error);
        }
      }(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final args = _args;
    final hidden = ref.watch(privacyModeProvider);
    final amount = args?.amountZatoshi;
    final fee = args?.feeZatoshi;
    return guardReview(
      QuantumVaultMoveOutView(
        amountText: _amount(amount, hidden),
        fiatText: _fiat(ref, amount, hidden),
        coins: null,
        feeText: _amount(fee, hidden),
        receiveText: _amount(amount, hidden),
        status: switch (null) {
          _ when _error != null => l10n.quantumSafeMoveInFailed,
          _ when args == null => l10n.quantumVaultMoveOutPreparing,
          _ => null,
        },
        statusBusy: _error == null && args == null,
        cancelling: _cancelling,
        onConfirm: args != null && canConfirm ? confirm : null,
        onCancel: _cancelling ? null : () => unawaited(cancel()),
      ),
    );
  }
}
