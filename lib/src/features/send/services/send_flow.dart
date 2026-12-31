/// The shared send pipeline: proposal lifecycle and broadcast,
/// extracted from the desktop send screens so the mobile wizard drives
/// the exact same code. The PROPOSAL_STORE invariants live here in one
/// place — consume-on-entry happens inside the Rust execute calls, and
/// every non-consuming exit path runs the idempotent discard.
library;

import '../../../core/config/bonsai_regtest.dart';
import 'quantum_safe_operation_lifecycle.dart';
import '../../../core/zcash/quantum_safe_tip_retry.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart'
    show AnyhowException;
import 'package:go_router/go_router.dart';

import '../../../../main.dart' show log;
import '../../../core/config/rpc_endpoint_config.dart';
import '../../../core/formatting/zec_amount.dart';
import '../../../core/l10n/l10n.dart';
import '../../../core/layout/app_form_factor.dart';
import '../../../core/privacy/privacy_mask.dart';
import '../../../core/storage/linux_keyring_coordinator.dart';
import '../../../core/storage/linux_secret_operation_guard.dart';
import '../../../core/storage/wallet_paths.dart';
import '../../../core/zcash/broadcast_notice_text.dart';
import '../models/send_funding.dart';
import '../widgets/ironwood_recovery_prompt.dart';
import '../../../rust/api/pool_migration.dart' as rust_pool;
import '../../../rust/api/vault_send.dart';
import '../../../core/zcash/transparent_ledger_errors.dart';
import '../../../core/zcash/wallet_error_code.dart';
import '../../../core/zcash/zip321_payment_request.dart'
    show stripUnsupportedZip321MemoText;
import '../../../providers/account_provider.dart';
import '../../../providers/pending_activity_evidence_provider.dart';
import '../../../providers/app_security_provider.dart';
import '../../../providers/rpc_endpoint_failover_provider.dart';
import '../../../providers/rpc_endpoint_provider.dart';
import '../../../providers/signer_capabilities.dart';
import '../../../providers/quantum_safe_discovery_provider.dart'
    show KeystoneBonsaiKeysNeeded, quantumSafeDiscoveryProvider;
import '../../../providers/sync_provider.dart';
import '../../../rust/api/ledger.dart' as rust_ledger;
import '../../../rust/api/sync.dart' as rust_sync;
import '../../keystone/widgets/keystone_bonsai_keys_dialog.dart';
import '../../ledger/ledger_bonsai.dart';
import '../../ledger/services/ledger_failure_guidance.dart';
import '../../quantum_safe/quantum_safe_hardware.dart';
import '../../ledger/services/ledger_bonsai_ble.dart';
import '../../ledger/services/ledger_mobile_ble_service.dart'
    show LedgerMobileException, LedgerMobileFailure;
import '../../ledger/services/ledger_operation_lifecycle.dart';
import '../../ledger/services/ledger_signed_operation_service.dart';
import '../../quantum_safe/quantum_safe_navigation.dart';
import 'note_consolidation_service.dart';
import 'recent_send_recipients.dart';
import 'sapling_params.dart';
import '../../../core/zcash/network_upgrade_hold.dart';
import '../models/payment_request_check_issue.dart';
import '../models/send_recipient_target.dart';

/// Longest requester label the review screens will render.
///
/// The label comes straight out of a `zcash:` link's `label` parameter, so it
/// is attacker-controlled. Sanitising is what keeps it a short, single-line
/// piece of quoted text instead of something that can restyle a review screen.
const int kPaymentRequestLabelMaxLength = 64;

/// One-line, length-clamped version of an untrusted requester label, or null
/// when there is nothing left to show.
///
/// Drops the code points a ZIP-321 memo may not carry first — bidi overrides
/// and C0/C1 controls, which `RegExp(r'\s+')` does not match and which the
/// clamp would otherwise spend on invisible characters — so one rule covers
/// every untrusted ZIP-321 string the wallet renders. Then collapses every run
/// of whitespace (newlines included) to a single space so the label cannot
/// grow the row it sits in, and clamps the length.
///
/// The clamp counts grapheme clusters, not UTF-16 code units. `substring`
/// would cut between a surrogate pair or off a combining mark \u2014 40 emoji is
/// 80 code units, so index 63 lands mid-pair \u2014 and the row would render a
/// replacement glyph before the ellipsis. It also makes the limit mean what
/// it reads as: 64 characters the way the payer counts them.
String? sanitisePaymentRequestLabel(String? raw) {
  final stripped = raw == null ? null : stripUnsupportedZip321MemoText(raw);
  final collapsed = stripped?.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (collapsed == null || collapsed.isEmpty) return null;
  final graphemes = collapsed.characters;
  if (graphemes.length <= kPaymentRequestLabelMaxLength) return collapsed;
  final kept = graphemes.take(kPaymentRequestLabelMaxLength - 1).string;
  return '$kept\u2026';
}

/// Route-extra payload for the review/status legs of the send flow.
enum SendFlowKind {
  send,
  donation,
  consolidation,

  /// Moving transparent funds into Quantum-Safe storage: a Send to the own
  /// Quantum-Safe address that starts and ends on the storage page.
  quantumSafeMoveIn,
  quantumSafeMoveOut,

  /// One transaction of a move out of a closing pool. It has no recipient and
  /// its own screens, which run it through [runSendBroadcast].
  poolMigration,
}

/// Only show a source on Vault sends and explicit moves between balances.
String? reviewFundingSource(
  AppLocalizations l10n,
  SendFlowKind kind,
  String? pool,
) {
  if (pool == SendFunding.vault.pool) return l10n.poolQuantumSafe;
  if (kind != SendFlowKind.quantumSafeMoveIn) return null;
  return switch (pool) {
    'transparent' => l10n.poolTransparent,
    'ironwood' => l10n.poolShielded,
    _ => null,
  };
}

/// Where a send flow returns when it ends; ordinary sends go Home.
String sendFlowExitLocation(SendFlowKind kind) => switch (kind) {
  SendFlowKind.send ||
  SendFlowKind.consolidation ||
  SendFlowKind.poolMigration => '/home',
  SendFlowKind.donation => '/settings',
  SendFlowKind.quantumSafeMoveIn ||
  SendFlowKind.quantumSafeMoveOut => '/settings/quantum-safe-storage',
};

void exitSendFlow(BuildContext context, SendFlowKind kind) {
  if (kind == SendFlowKind.quantumSafeMoveIn ||
      kind == SendFlowKind.quantumSafeMoveOut) {
    returnToQuantumSafeStorage(context);
  } else {
    context.go(sendFlowExitLocation(kind));
  }
}

class SendReviewArgs {
  const SendReviewArgs({
    required this.proposalId,
    required this.sendFlowId,
    required this.proposalAccountUuid,
    required this.address,
    required this.addressType,
    required this.amountZatoshi,
    required this.feeZatoshi,
    required this.needsSaplingParams,
    this.memo,
    this.fundingPool,
    this.isPaymentRequest = false,
    this.requestedBy,
    this.requestedAmountZatoshi,
    this.flowKind = SendFlowKind.send,
    this.requiresTransparentInputs = false,
    this.texAddress,
    this.consolidationTargetNotesMax,
    this.consolidationRemainingSpendable,
    this.consolidationPriorPendingOutputsCount = 0,
    this.consolidationNeedsMoreBatches = false,
    this.consolidationNeedsMoreAfterConfirmation = false,
  });

  final BigInt proposalId;
  final String sendFlowId;
  final String proposalAccountUuid;
  final String address;
  final String addressType;
  final bool requiresTransparentInputs;
  final String? texAddress;

  // Opted-in P2PKH sends retain the original address type for display.
  bool get _paysTex => addressType == 'tex' || requiresTransparentInputs;

  /// The ordinary two-transaction TEX send. A Vault payment to TEX is a
  /// Quantum-Safe payment instead (see [vaultTex]).
  bool get usesTexFlow => !fromVault && _paysTex;

  /// A Vault payment to a TEX address. A Keystone signs its Quantum-Safe
  /// payment, then the transaction that pays the TEX.
  bool get vaultTex => fromVault && _paysTex;
  final BigInt amountZatoshi;
  final BigInt feeZatoshi;
  final bool needsSaplingParams;
  final String? memo;
  final String? fundingPool;
  final SendFlowKind flowKind;
  bool get fromVault =>
      flowKind == SendFlowKind.send && fundingPool == SendFunding.vault.pool;

  /// Effective post-consolidation target note count preserved across hardware
  /// cancel-and-repropose in [SendReviewScreen].
  final int? consolidationTargetNotesMax;

  /// Spendable notes left by the exact proposal presented to the signer.
  final int? consolidationRemainingSpendable;

  /// Count of prior unconfirmed consolidation outputs already broadcast before
  /// this batch in the same run.
  final int consolidationPriorPendingOutputsCount;

  /// Whether additional consolidation batches are still needed after this batch.
  final bool consolidationNeedsMoreBatches;

  /// Whether another consolidation wave is still needed after confirmations
  /// when no immediately spendable notes remain.
  final bool consolidationNeedsMoreAfterConfirmation;

  /// This send answers a ZIP-321 payment request rather than being composed
  /// from scratch. The review framing reads it, and a completed broadcast
  /// skips Recents for it; the proposal and the receipt are identical.
  final bool isPaymentRequest;

  /// Sanitised requester label from the request, when it carried one.
  final String? requestedBy;

  /// The amount the request asked for, when it named one.
  ///
  /// Kept alongside [amountZatoshi] rather than replacing it so the review can
  /// say what was requested when the user edited the amount before confirming.
  final BigInt? requestedAmountZatoshi;

  bool get isShielded => addressType == 'unified' || addressType == 'sapling';

  /// The requested amount, but only when it differs from what is being sent.
  BigInt? get differingRequestedAmountZatoshi {
    final requested = requestedAmountZatoshi;
    if (requested == null || requested == amountZatoshi) return null;
    return requested;
  }
}

/// Only the proposal that produced the QR may carry its approval to status.
class VaultSignedReview extends SendReviewArgs {
  VaultSignedReview(
    SendReviewArgs review,
    this.network, {
    required this.payment,
    this.isRecoveryRetry = false,
  }) : super(
         proposalId: review.proposalId,
         sendFlowId: review.sendFlowId,
         proposalAccountUuid: review.proposalAccountUuid,
         address: review.address,
         addressType: review.addressType,
         amountZatoshi: review.amountZatoshi,
         feeZatoshi: review.feeZatoshi,
         needsSaplingParams: review.needsSaplingParams,
         memo: review.memo,
         fundingPool: review.fundingPool,
         flowKind: review.flowKind,
         consolidationTargetNotesMax: review.consolidationTargetNotesMax,
         consolidationRemainingSpendable:
             review.consolidationRemainingSpendable,
         consolidationPriorPendingOutputsCount:
             review.consolidationPriorPendingOutputsCount,
         consolidationNeedsMoreBatches: review.consolidationNeedsMoreBatches,
         consolidationNeedsMoreAfterConfirmation:
             review.consolidationNeedsMoreAfterConfirmation,
         isPaymentRequest: review.isPaymentRequest,
         requestedBy: review.requestedBy,
         requestedAmountZatoshi: review.requestedAmountZatoshi,
         requiresTransparentInputs: review.requiresTransparentInputs,
         texAddress: review.texAddress,
       );
  final String network;
  final VaultPayment payment;
  final bool isRecoveryRetry;

  VaultSignedReview forRecoveryRetry() =>
      VaultSignedReview(this, network, payment: payment, isRecoveryRetry: true);
}

/// The capability a payment of this shape needs, or null for a shape the table
/// does not name.
SignerCapability? sendCapability({
  required SendFlowKind flowKind,
  required String? fundingPool,
  required String addressType,
  required bool requiresTransparentInputs,
}) {
  SignerCapability? fromQuantumSafe() => requiresTransparentInputs
      ? (addressType == 'transparent'
            ? SignerCapability.quantumSafeToTex
            : null)
      : switch (addressType) {
          'transparent' ||
          'quantum_safe' ||
          'unified' => SignerCapability.quantumSafeSend,
          'tex' => SignerCapability.quantumSafeToTex,
          _ => null,
        };
  SignerCapability? fromShielded() {
    final supported = requiresTransparentInputs
        ? addressType == 'transparent'
        : const {
            'unified',
            'sapling',
            'transparent',
            'tex',
          }.contains(addressType);
    return supported ? SignerCapability.ordinarySend : null;
  }

  return switch (flowKind) {
    // Internal transfers have no Send funding selection. Rust builds the
    // consolidation from the approved notes, with only an internal output.
    SendFlowKind.consolidation || SendFlowKind.poolMigration =>
      addressType == 'unified' &&
              fundingPool == null &&
              !requiresTransparentInputs
          ? SignerCapability.ordinarySend
          : null,
    SendFlowKind.donation =>
      fundingPool == SendFunding.shielded.pool && addressType == 'unified'
          ? SignerCapability.donation
          : null,
    // A deposit from Shielded is a different request from a transparent one.
    SendFlowKind.quantumSafeMoveIn => switch ((fundingPool, addressType)) {
      ('ironwood', 'quantum_safe') => SignerCapability.shieldedToQuantumSafe,
      ('transparent', 'quantum_safe') => SignerCapability.quantumSafeDeposit,
      _ => null,
    },
    SendFlowKind.quantumSafeMoveOut =>
      fundingPool == SendFunding.vault.pool && addressType == 'unified'
          ? SignerCapability.quantumSafeToOwnShielded
          : null,
    SendFlowKind.send
        when fundingPool == 'transparent' &&
            addressType == 'quantum_safe' &&
            !requiresTransparentInputs =>
      SignerCapability.quantumSafeDeposit,
    SendFlowKind.send =>
      fundingPool == SendFunding.vault.pool
          ? fromQuantumSafe()
          : fundingPool == SendFunding.ironwood.pool &&
                addressType == 'quantum_safe' &&
                !requiresTransparentInputs
          ? SignerCapability.shieldedToQuantumSafe
          : fundingPool == SendFunding.shielded.pool
          ? fromShielded()
          : null,
  };
}

/// Every capability a payment of this shape may need, or null for a shape the
/// table does not name. Rust plans a Quantum-Safe payment to the account's own
/// transparent address as [SignerCapability.quantumSafeToOwnTransparent] and to
/// any other one as [SignerCapability.quantumSafeSend] (`bonsai.rs` `plan`).
/// The recipient's ownership is not known here, so both are required.
Set<SignerCapability>? sendCapabilities({
  required SendFlowKind flowKind,
  required String? fundingPool,
  required String addressType,
  required bool requiresTransparentInputs,
}) {
  final capability = sendCapability(
    flowKind: flowKind,
    fundingPool: fundingPool,
    addressType: addressType,
    requiresTransparentInputs: requiresTransparentInputs,
  );
  if (capability == null) return null;
  return {
    capability,
    if (capability == SignerCapability.quantumSafeSend &&
        addressType == 'transparent')
      SignerCapability.quantumSafeToOwnTransparent,
  };
}

void requireSendSigner({
  required AccountInfo? account,
  required String accountUuid,
  required String network,
  required SendFlowKind flowKind,
  required String? fundingPool,
  required String addressType,
  required bool requiresTransparentInputs,
}) {
  if (account == null || account.uuid != accountUuid) {
    throw const SignerCapabilityException();
  }
  final needed = sendCapabilities(
    flowKind: flowKind,
    fundingPool: fundingPool,
    addressType: addressType,
    requiresTransparentInputs: requiresTransparentInputs,
  );
  final capabilities = SignerCapabilities.of(account, network: network);
  // Other signers keep their own recipient rules and messages downstream.
  if (!capabilities.limitsPaymentShapes && needed == null) {
    return;
  }
  if (needed == null) throw capabilities.refused;
  for (final capability in needed) {
    final refusal = capabilities.refusal(capability);
    if (refusal != null) throw refusal;
  }
}

/// Hardware-wallet handoff payload: the phone-side proof PCZT plus the compact
/// Orchard/Ironwood signatures returned by Keystone's batch protocol. TEX is
/// the compatibility exception and carries the legacy full signer PCZT because the
/// batch response cannot represent its transparent-input signature.
class KeystoneBroadcastArgs {
  const KeystoneBroadcastArgs({
    required this.reviewArgs,
    required this.pcztWithProofs,
    required this.pcztWithSignatures,
    this.isRecoveryRetry = false,
    this.quantumSafe = false,
  });

  final SendReviewArgs reviewArgs;
  final List<List<int>> pcztWithProofs;
  final List<List<int>> pcztWithSignatures;

  /// Rust already retained this batch. Dart must not discard its proposal if
  /// a new attempt fails before reaching Rust.
  final bool isRecoveryRetry;

  /// The device signed the full PQ request. Rust proves it after the QR round.
  final bool quantumSafe;

  /// Reuses the signed payload after a retryable outcome. Local preparation
  /// failures during this attempt preserve Rust's existing reservation.
  KeystoneBroadcastArgs forRecoveryRetry() => KeystoneBroadcastArgs(
    reviewArgs: reviewArgs,
    pcztWithProofs: pcztWithProofs,
    pcztWithSignatures: pcztWithSignatures,
    quantumSafe: quantumSafe,
    isRecoveryRetry: true,
  );
}

/// Direct-USB Ledger handoff payload. The device-signed PCZT is combined with
/// the independently proved clone by the same finalizer used for Keystone.
class LedgerBroadcastArgs {
  const LedgerBroadcastArgs({
    required this.reviewArgs,
    required this.operationId,
    this.checkpointTxids,
  });

  final SendReviewArgs reviewArgs;
  final String operationId;
  final String? checkpointTxids;
}

class SendStatusRoutePayloadNotifier extends Notifier<Object?> {
  var _disposed = false;
  var _revision = 0;

  @override
  Object? build() {
    ref.onDispose(() => _disposed = true);
    return null;
  }

  void retain(Object payload) {
    _revision++;
    state = payload;
  }

  void clear() {
    _revision++;
    state = null;
  }

  void clearAfterNavigation() {
    final retainedRevision = _revision;
    unawaited(
      Future<void>(() {
        if (_disposed || _revision != retainedRevision) return;
        clear();
      }),
    );
  }
}

/// The native Ledger stream can outlive either page in the send flow.
/// Reattaching must wait for the original result, never ask for another signature.
class LedgerPaymentSession {
  SendReviewArgs? _args;
  Future<SendBroadcastOutcome>? _result;

  SendReviewArgs? get active => _args;

  bool owns(SendReviewArgs args) =>
      _args?.proposalId == args.proposalId &&
      _args?.sendFlowId == args.sendFlowId &&
      _args?.proposalAccountUuid == args.proposalAccountUuid;

  Future<SendBroadcastOutcome> run(
    SendReviewArgs args,
    Future<SendBroadcastOutcome> Function() start,
  ) {
    if (owns(args)) return _result!;
    if (_args != null) throw StateError('Another Ledger payment is active');
    _args = args;
    return _result = Future.sync(start).whenComplete(() {
      _args = null;
      _result = null;
    });
  }
}

final ledgerPaymentSessionProvider = Provider((ref) => LedgerPaymentSession());

final sendStatusRoutePayloadProvider =
    NotifierProvider<SendStatusRoutePayloadNotifier, Object?>(
      SendStatusRoutePayloadNotifier.new,
    );

/// Whether the send shown on `/send/status` has reached a terminal phase —
/// succeeded or failed — so nothing is lost by leaving that screen.
///
/// The status screens keep owning their own presentation phase; this publishes
/// only the "safe to leave" bit, which surfaces outside the send flow need.
/// `decidePaymentUriDrain` reads it as `sendIsInFlight` and holds a `zcash:`
/// link that arrives mid-broadcast until the receipt is on screen — the card's
/// Review and Edit unmount the status screen, which aborts the outcome after
/// the transaction has already gone out.
///
/// False is also what a session that has never sent reads, so the drain pairs
/// it with the `/send/status` location rather than trusting it alone.
///
/// A pending-broadcast outcome is deliberately NOT terminal: both status
/// screens still render it as in progress.
class SendStatusTerminalNotifier extends Notifier<bool> {
  var _disposed = false;
  var _revision = 0;

  @override
  bool build() {
    ref.onDispose(() => _disposed = true);
    return false;
  }

  /// The send finished (succeeded or failed).
  void markTerminal() {
    if (_disposed) return;
    _revision++;
    state = true;
  }

  /// A broadcast is starting: nothing is safe to leave yet.
  void reset() {
    if (_disposed) return;
    _revision++;
    state = false;
  }

  /// Releases the flag once the current lifecycle call has returned. The status
  /// screens call this from `dispose`, where Riverpod forbids a synchronous
  /// provider write; the revision guard stops a departing screen from clearing
  /// a newer one's flag. A microtask rather than a timer, so it cannot outlive
  /// a widget test's tree.
  ///
  /// A receipt left before its send went terminal — a pending broadcast the
  /// user walked away from — publishes terminal first. The payment-URI drain
  /// parks a `zcash:` link behind a running send and re-runs only on this
  /// flag's false → true edge; once the receipt is gone the route no longer
  /// blocks delivery, and a false → false release would leave the link parked
  /// until some unrelated wallet event happened to run the drain.
  ///
  /// [afterRelease] is the departing receipt's in-flight proposal release
  /// (`discardSendProposal`'s result); terminal is published once it lands, so
  /// the drain it triggers never pre-checks a parked request against inputs a
  /// dead send still holds. A release Rust did not confirm gets one more try
  /// through [retryRelease] after [debugUnconfirmedReleaseGrace], then the
  /// edge is published regardless: the card can re-check a shortfall, a
  /// silently expiring park cannot.
  void resetAfterNavigation({
    Future<bool>? afterRelease,
    Future<bool> Function()? retryRelease,
  }) {
    final retainedRevision = _revision;
    void finish() {
      if (_disposed || _revision != retainedRevision) return;
      if (!state) markTerminal();
      reset();
    }

    if (afterRelease == null) {
      scheduleMicrotask(finish);
      return;
    }
    unawaited(() async {
      var released = false;
      try {
        released = await afterRelease;
      } catch (_) {}
      if (!released) {
        await Future<void>.delayed(debugUnconfirmedReleaseGrace);
        if (_disposed || _revision != retainedRevision) return;
        if (retryRelease != null) await retryRelease();
      }
      finish();
    }());
  }
}

final sendStatusTerminalProvider =
    NotifierProvider<SendStatusTerminalNotifier, bool>(
      SendStatusTerminalNotifier.new,
    );

class SendStatusRoutePayloadObserver extends NavigatorObserver {
  SendStatusRoutePayloadObserver({required this.onLeaveStatus});

  final VoidCallback onLeaveStatus;

  bool _isSendStatus(Route<dynamic>? route) =>
      route?.settings.name?.startsWith('/send/status') ?? false;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_isSendStatus(route)) onLeaveStatus();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_isSendStatus(route)) onLeaveStatus();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (_isSendStatus(oldRoute) && !_isSendStatus(newRoute)) {
      onLeaveStatus();
    }
  }
}

String sendStatusRouteLocation(String sendFlowId) =>
    Uri(path: '/send/status', queryParameters: {'flow': sendFlowId}).toString();

String sendReviewRouteLocation(String sendFlowId) =>
    Uri(path: '/send/review', queryParameters: {'flow': sendFlowId}).toString();

SendReviewArgs? resolveSendReviewRoutePayload({
  required Object? routePayload,
  required Object? retainedPayload,
  required String? sendFlowId,
}) {
  if (routePayload is SendReviewArgs) return routePayload;
  return switch (retainedPayload) {
    SendReviewArgs(sendFlowId: final retainedFlowId)
        when retainedFlowId == sendFlowId =>
      retainedPayload,
    _ => null,
  };
}

Object? resolveSendStatusRoutePayload({
  required Object? routePayload,
  required Object? retainedPayload,
  required String? sendFlowId,
}) {
  if (routePayload is SendReviewArgs ||
      routePayload is KeystoneBroadcastArgs ||
      routePayload is LedgerBroadcastArgs) {
    return routePayload;
  }
  return switch (retainedPayload) {
    SendReviewArgs(sendFlowId: final retainedFlowId)
        when retainedFlowId == sendFlowId =>
      retainedPayload,
    KeystoneBroadcastArgs(
      reviewArgs: SendReviewArgs(sendFlowId: final retainedFlowId),
    )
        when retainedFlowId == sendFlowId =>
      retainedPayload,
    LedgerBroadcastArgs(
      reviewArgs: SendReviewArgs(sendFlowId: final retainedFlowId),
    )
        when retainedFlowId == sendFlowId =>
      retainedPayload,
    _ => null,
  };
}

String newSendFlowId() {
  final random = math.Random.secure();
  return List<int>.generate(
    16,
    (_) => random.nextInt(256),
  ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

/// Proposes the transfer and packages the route args. The caller owns
/// the proposal from here: push it into review/broadcast or release it
/// with [discardSendProposal]. A Keystone account whose Quantum-Safe discovery
/// needs receiver keys shares them from the device first.
Future<SendReviewArgs> proposeSendTransfer({
  bool prepareHardwareKeys = false,
  required WidgetRef ref,
  required String accountUuid,
  required String sendFlowId,
  required String address,
  required String addressType,
  bool requiresTransparentInputs = false,
  String? texAddress,
  required BigInt amountZatoshi,
  String? memo,
  String? fundingPool,
  bool isPaymentRequest = false,
  String? requestedBy,
  BigInt? requestedAmountZatoshi,
  SendFlowKind flowKind = SendFlowKind.send,
  Future<String> Function() loadDbPath = getWalletDbPath,
}) async {
  Future<SendReviewArgs> propose() => proposeSendTransferWith(
    readAccount: () => ref.read(accountProvider).value?.activeAccount,
    syncNotifier: ref.read(syncProvider.notifier),
    prepareHardwareKeys: prepareHardwareKeys,
    readEndpoint: () => ref.read(rpcEndpointProvider),
    accountUuid: accountUuid,
    sendFlowId: sendFlowId,
    address: address,
    addressType: addressType,
    requiresTransparentInputs: requiresTransparentInputs,
    texAddress: texAddress,
    amountZatoshi: amountZatoshi,
    memo: memo,
    fundingPool: fundingPool,
    isPaymentRequest: isPaymentRequest,
    requestedBy: requestedBy,
    requestedAmountZatoshi: requestedAmountZatoshi,
    flowKind: flowKind,
    loadDbPath: loadDbPath,
  );

  try {
    return await propose();
  } on KeystoneBonsaiKeysNeeded {
    if (!ref.context.mounted ||
        !await shareKeystoneBonsaiKeys(ref.context, accountUuid)) {
      rethrow;
    }
    if (!ref.context.mounted) rethrow;
    return propose();
  }
}

/// [proposeSendTransfer] with its two provider reads passed in.
///
/// `WidgetRef` and `Ref` share no common type, and the payment-request
/// pre-check runs from a `Notifier` rather than a widget. Naming the two
/// dependencies is what lets both callers reach the same proposal code.
/// [readEndpoint] stays lazy on purpose: the authoritative-spendable wait below
/// can outlast an endpoint failover, and the proposal must use the endpoint in
/// effect when it is actually made.
Future<SendReviewArgs> proposeSendTransferWith({
  required AccountInfo? Function() readAccount,
  bool prepareHardwareKeys = false,
  required SyncNotifier syncNotifier,
  required RpcEndpointConfig Function() readEndpoint,
  required String accountUuid,
  required String sendFlowId,
  required String address,
  required String addressType,
  bool requiresTransparentInputs = false,
  String? texAddress,
  required BigInt amountZatoshi,
  String? memo,
  String? fundingPool,
  bool isPaymentRequest = false,
  String? requestedBy,
  BigInt? requestedAmountZatoshi,
  SendFlowKind flowKind = SendFlowKind.send,
  Future<String> Function() loadDbPath = getWalletDbPath,
}) async {
  final target = SendRecipientTarget(
    address: address,
    addressType: addressType,
    texAddress: texAddress,
    requiresTransparentInputs: requiresTransparentInputs,
  );
  // Re-resolve at the shared boundary, including review retries. Only the
  // explicit Vault moves and transparent-to-PQ payments choose their own pool.
  final nativeFundingPool = switch (flowKind) {
    SendFlowKind.donation ||
    SendFlowKind.consolidation => SendFunding.shielded.pool,
    SendFlowKind.send
        when fundingPool == 'transparent' &&
            addressType == 'quantum_safe' &&
            readAccount()?.isVaultSigner == true =>
      fundingPool,
    SendFlowKind.send => SendFunding.resolve(
      fromVault: fundingPool == SendFunding.vault.pool,
      addressType: addressType,
    ).pool,
    SendFlowKind.quantumSafeMoveIn ||
    SendFlowKind.quantumSafeMoveOut => fundingPool,
    SendFlowKind.poolMigration => throw ArgumentError.value(
      flowKind,
      'flowKind',
      'PoolMigrationService proposes these',
    ),
  };
  void checkSigner(String network) => requireSendSigner(
    account: readAccount(),
    accountUuid: accountUuid,
    network: network,
    flowKind: flowKind,
    fundingPool: nativeFundingPool,
    addressType: addressType,
    requiresTransparentInputs: requiresTransparentInputs,
  );
  checkSigner(readEndpoint().networkName);
  final transactionAddress = target.transactionAddress;
  final proposal = await syncNotifier.runWithAuthoritativeSpendable(
    accountUuid: accountUuid,
    prepareHardwareKeys: prepareHardwareKeys,
    quantumSafe: syncNotifier.requiresQuantumSafeReadiness(
      accountUuid: accountUuid,
      addressType: addressType,
      fundingPool: nativeFundingPool,
    ),
    operation: () async {
      final dbPath = await loadDbPath();
      final endpoint = readEndpoint();
      checkSigner(endpoint.networkName);
      return rust_sync.proposeSend(
        dbPath: dbPath,
        network: endpoint.networkName,
        accountUuid: accountUuid,
        sendFlowId: sendFlowId,
        toAddress: transactionAddress,
        fundingPool: nativeFundingPool,
        amountZatoshi: amountZatoshi,
        memo: (memo != null && memo.isNotEmpty) ? memo : null,
      );
    },
  );
  return SendReviewArgs(
    proposalId: proposal.proposalId,
    sendFlowId: sendFlowId,
    proposalAccountUuid: accountUuid,
    address: address,
    addressType: addressType,
    requiresTransparentInputs: requiresTransparentInputs,
    texAddress: texAddress,
    amountZatoshi: amountZatoshi,
    feeZatoshi: proposal.feeZatoshi,
    memo: (memo != null && memo.isNotEmpty) ? memo : null,
    needsSaplingParams: proposal.needsSaplingParams,
    fundingPool: nativeFundingPool,
    isPaymentRequest: isPaymentRequest,
    requestedBy: sanitisePaymentRequestLabel(requestedBy),
    requestedAmountZatoshi: requestedAmountZatoshi,
    flowKind: flowKind,
  );
}

/// Pause before the one retry an unconfirmed proposal release gets; tests
/// shorten it.
Duration debugUnconfirmedReleaseGrace = const Duration(seconds: 3);

/// Idempotent proposal release for every non-consuming exit path.
///
/// Returns true only after Rust confirmed release and the account's balance
/// was reconciled. Never throws. A false result can be retried idempotently;
/// it must not enable signing the old proposal or proposing a replacement.
/// Capture [syncNotifier] before leaving a widget so disposal never reads ref.
Future<bool> discardSendProposal({
  VaultPayment? payment,
  required BigInt proposalId,
  required String sendFlowId,
  required String logContext,
  required SyncNotifier syncNotifier,
  required String accountUuid,
}) async {
  Object? lastError;
  var released = false;
  for (var attempt = 1; attempt <= 3; attempt++) {
    try {
      if (payment != null) {
        await payment.cancel();
      } else {
        await rust_sync.discardProposal(
          proposalId: proposalId,
          sendFlowId: sendFlowId,
        );
      }
      log('$logContext: released proposal $proposalId');
      released = true;
      break;
    } catch (e) {
      lastError = e;
      log('$logContext: discardProposal cleanup attempt $attempt failed: $e');
      if (attempt < 3) {
        await Future<void>.delayed(Duration(milliseconds: attempt * 100));
      }
    }
  }
  if (released) {
    try {
      await syncNotifier.refreshAfterProposalRelease(accountUuid);
      return true;
    } catch (e) {
      log('$logContext: proposal released but balance refresh failed: $e');
      return false;
    }
  }
  // Rust keeps the owner token when unlock fails, so another idempotent
  // cleanup call can retry while height-based expiry remains the fallback.
  log('$logContext: proposal cleanup remains pending: $lastError');
  return false;
}

Future<void> retainSendProposalLockUntilExpiry({
  required BigInt proposalId,
  required String sendFlowId,
  required String logContext,
}) async {
  try {
    await rust_sync.retainProposalLockUntilExpiry(
      proposalId: proposalId,
      sendFlowId: sendFlowId,
    );
    log('$logContext: retained proposal input lock until expiry $proposalId');
  } catch (e) {
    log('$logContext: retain proposal lock cleanup failed: $e');
  }
}

/// Classifies a propose-time failure for the payment-request card.
PaymentRequestCheckIssue paymentRequestCheckIssueFor(String raw) {
  final txLimit = parseTxLimitExceededError(raw);
  if (txLimit != null) {
    return txLimit.consolidatable
        ? PaymentRequestCheckIssue.txLimitConsolidatable
        : PaymentRequestCheckIssue.txLimitTooLarge;
  }
  switch (networkUpgradeHoldKind(raw)) {
    case NetworkUpgradeHold.hold:
      return PaymentRequestCheckIssue.networkUpgradeHold;
    case NetworkUpgradeHold.scheduleChanged:
      return PaymentRequestCheckIssue.networkUpgradeScheduleChanged;
    case null:
      break;
  }
  final lower = raw.toLowerCase();
  if (lower.contains('grpc connect failed') ||
      lower.contains('connection refused') ||
      lower.contains('dns error') ||
      lower.contains('tls error')) {
    return PaymentRequestCheckIssue.network;
  }
  return PaymentRequestCheckIssue.generic;
}

/// The device limit behind Rust's refusal of a Quantum-Safe payment that
/// spends more coins than the account's hardware wallet signs at once, or
/// `null` for any other error.
rust_sync.ApiSignerLimit? quantumSafeSignerLimit(Object error) =>
    error is rust_sync.ApiWalletError &&
        error.code == rust_sync.ApiWalletErrorCode.quantumSafeSignerLimit
    ? error.signerLimit
    : null;

/// The message for a hardware wallet's [limit]. The amount it offers comes
/// from the balance, so privacy mode masks it.
String quantumSafeSignerLimitMessage(
  AppLocalizations l10n,
  rust_sync.ApiSignerLimit limit, {
  required bool privacyModeEnabled,
}) => l10n.sendErrorQuantumSafeSignerLimit(
  limit.device,
  '${limit.coins}',
  '${limit.needed}',
  hideAmountIfPrivacyMode(
    ZecAmount.fromZatoshi(limit.sendableZatoshi).activityDetail.toString(),
    privacyModeEnabled: privacyModeEnabled,
  ),
);

String? ledgerPreparationError(AppLocalizations l10n, Object error) {
  final failure = LedgerRequestFailure.fromError(error);
  return switch (failure) {
    LedgerRequestFailure.deviceLocked ||
    LedgerRequestFailure.transportLost ||
    LedgerRequestFailure.wrongApp => failure.message(l10n),
    _ => null,
  };
}

bool sendNeedsWalletSync(String raw) {
  final lower = raw.toLowerCase();
  return isQuantumSafeTipRace(raw) ||
      lower.contains('wallet sync is still finishing') ||
      lower.contains('wallet sync failed before balance refresh') ||
      lower.contains('wallet must sync');
}

/// User copy for Rust's refusal to pay a kind of address from an account's new
/// keys, or null for other errors.
String? newKeysRecipientMessage(AppLocalizations l10n, Object error) =>
    walletErrorCode(error) == rust_sync.ApiWalletErrorCode.newKeysCantPayAddress
    ? l10n.sendErrorNewKeysAddress
    : null;

bool isSendShortfall(String lower) =>
    lower.contains('insufficient') || lower.contains('not enough');

/// Keep both presentations of a balance-derived limit so even a retained
/// error or toast can switch when the user hides or reveals amounts.
class SendErrorMessage {
  SendErrorMessage(this.visible, {this.hidden});

  factory SendErrorMessage.proposal(
    AppLocalizations l10n,
    Object error, {
    SendFlowKind flowKind = SendFlowKind.send,
    bool fromVault = false,
  }) {
    final limit = quantumSafeSignerLimit(error);
    if (limit != null) {
      String message(bool hidden) => quantumSafeSignerLimitMessage(
        l10n,
        limit,
        privacyModeEnabled: hidden,
      );
      return SendErrorMessage(message(false), hidden: message(true));
    }
    return SendErrorMessage(
      _otherProposalError(
        l10n,
        error,
        flowKind: flowKind,
        fromVault: fromVault,
      ),
    );
  }

  final String visible;
  final String? hidden;

  String text({required bool privacyModeEnabled}) =>
      privacyModeEnabled ? hidden ?? visible : visible;
}

String friendlyProposeSendError(
  AppLocalizations l10n,
  Object error, {
  SendFlowKind flowKind = SendFlowKind.send,
  required bool privacyModeEnabled,
  bool fromVault = false,
}) => SendErrorMessage.proposal(
  l10n,
  error,
  flowKind: flowKind,
  fromVault: fromVault,
).text(privacyModeEnabled: privacyModeEnabled);

String _otherProposalError(
  AppLocalizations l10n,
  Object error, {
  required SendFlowKind flowKind,
  required bool fromVault,
}) {
  final newKeysRecipient = newKeysRecipientMessage(l10n, error);
  if (newKeysRecipient != null) return newKeysRecipient;
  if (walletErrorCode(error) ==
      rust_sync.ApiWalletErrorCode.pqShieldedNeedsShieldedFunds) {
    return l10n.sendErrorPqShieldedFunds;
  }
  final raw = error.toString();
  final txLimit = parseTxLimitExceededError(raw);
  if (txLimit != null) {
    return friendlyTxLimitExceededMessage(l10n, txLimit);
  }
  if (raw.contains('requires an Ironwood receiver')) {
    return l10n.sendQuantumSafeIronwoodRequired;
  }
  if (raw.contains('too large for one Vizor Vault request')) {
    return l10n.vaultPaymentRequestTooLarge;
  }
  final deviceError = ledgerPreparationError(l10n, error);
  if (deviceError != null) return deviceError;
  for (final comingToVault in const [true, false]) {
    final refusal = SignerCapabilityException(comingToVault: comingToVault);
    if (raw.contains(refusal.toString())) return refusal.text(l10n);
  }
  final upgradeHold = networkUpgradeHoldMessage(l10n, error);
  if (upgradeHold != null) return upgradeHold;
  if (isTransparentLedgerNeedsNewerBuildError(raw)) {
    return transparentLedgerNeedsNewerBuildMessage(l10n);
  }
  if (isTransparentRecoveryIncompleteError(raw)) {
    return transparentRecoveryIncompleteMessage(l10n);
  }
  if (sendNeedsWalletSync(raw)) return l10n.sendErrorSyncFinishing;
  final lower = raw.toLowerCase();
  if (isSendShortfall(lower)) {
    return fromVault
        ? l10n.sendQuantumSafeInsufficient
        : l10n.sendErrorInsufficientShielded;
  }
  if (lower.contains('grpc connect failed') ||
      lower.contains('connection refused') ||
      lower.contains('dns error') ||
      lower.contains('tls error')) {
    return l10n.sendErrorNetwork;
  }
  // Partial broadcast must be checked before generic "broadcast rejected"
  if (lower.contains('broadcast failed after') && lower.contains('txs sent')) {
    return l10n.sendErrorPartiallySent;
  }
  if (lower.contains('broadcast rejected')) {
    return l10n.sendErrorRejectedTryAgain;
  }
  if (lower.contains('proposal not found') ||
      lower.contains('send flow mismatch')) {
    return l10n.sendErrorExpiredTryAgain;
  }
  return flowKind == SendFlowKind.donation
      ? l10n.sendErrorDonationFailed
      : l10n.sendErrorSendFailed;
}

String friendlyBroadcastError(
  AppLocalizations l10n,
  String raw, {
  bool fromVault = false,
}) {
  final txLimit = parseTxLimitExceededError(raw);
  if (txLimit != null) {
    return friendlyTxLimitExceededMessage(l10n, txLimit);
  }
  if (sendNeedsWalletSync(raw)) return l10n.sendErrorSyncFinishing;
  if (raw.contains('ledger_shielding_unsupported:')) {
    return l10n.sendQuantumSafeLedgerUpdate;
  }
  if (raw.contains('ledger_status_6a80:')) {
    return l10n.ledgerFailureMsgRejectedNewRequest;
  }
  final upgradeHold = networkUpgradeHoldMessage(l10n, raw);
  if (upgradeHold != null) return upgradeHold;
  final lower = raw.toLowerCase();
  if (isSendShortfall(lower)) {
    return fromVault
        ? l10n.sendQuantumSafeInsufficient
        : l10n.sendErrorInsufficientShielded;
  }
  if (lower.contains('grpc connect failed') ||
      lower.contains('connection refused') ||
      lower.contains('dns error') ||
      lower.contains('tls error')) {
    return l10n.sendErrorNetwork;
  }
  if (lower.contains('broadcast failed after') && lower.contains('txs sent')) {
    return l10n.sendErrorPartiallySent;
  }
  if (lower.contains('broadcast rejected')) {
    return l10n.sendErrorRejectedTryLater;
  }
  if (lower.contains('proposal not found') ||
      lower.contains('send flow mismatch')) {
    return l10n.sendErrorExpiredBeforeSent;
  }
  return l10n.sendErrorCouldNotBeSent;
}

typedef ConsolidationReviewResult = ({
  SendReviewArgs args,
  SendBroadcastPhase phase,
});

enum SendBroadcastPhase { succeeded, pendingBroadcast, failed, aborted }

class _LedgerPreparationCancelled implements Exception {
  const _LedgerPreparationCancelled();
}

enum LedgerReviewReturn { cancelled, notAccepted }

LedgerReviewReturn? ledgerReviewReturn(
  Object error, {
  required bool started,
  required bool reviewing,
}) {
  if (!started && error is _LedgerPreparationCancelled) {
    return LedgerReviewReturn.cancelled;
  }
  if (!started &&
      error is LedgerMobileException &&
      error.failure == LedgerMobileFailure.cancelled) {
    return LedgerReviewReturn.cancelled;
  }
  // The app uses 6985 both for refusal and for exceeding its review budget.
  // Never turn a transport failure or a later signing error into cancellation.
  if (reviewing && error is String && error.startsWith('ledger_status_6985:')) {
    return LedgerReviewReturn.notAccepted;
  }
  return null;
}

class SendBroadcastOutcome {
  final LedgerReviewReturn? reviewReturn;
  const SendBroadcastOutcome({
    this.reviewReturn,
    required this.phase,
    required this.proposalConsumed,
    this.txid,
    this.paymentTxid,
    this.statusMessage,
    this.error,
    this.errorHold,
    this.canRetryBroadcast = false,
    this.activityTxid,
    this.frozenPool,
  });

  final SendBroadcastPhase phase;

  /// Whether the Rust execute call took ownership of the proposal —
  /// when false the caller must not assume the proposal was released
  /// here unless the phase is [SendBroadcastPhase.aborted].
  final bool proposalConsumed;

  /// Rust retained the validated signed batch and its proposal for another
  /// attempt. Retry must reuse the same payload rather than create a new send.
  /// The proposal is then not consumed: a caller that leaves without retrying
  /// releases it, which Rust ignores once a submission has started.
  final bool canRetryBroadcast;

  /// The transaction shown on the receipt: the first one of a queued TEX
  /// payment, otherwise [paymentTxid].
  final String? txid;

  /// The transaction that pays the recipient: the second one of a TEX payment.
  /// Null while that one is unknown.
  final String? paymentTxid;

  /// The Activity row with the mined height of [paymentTxid]. A Vault payment
  /// to a TEX is listed under its first transaction, any other under the one
  /// that pays the recipient.
  final String? activityTxid;
  final String? statusMessage;

  /// The pool a node refused the transaction for touching because it is
  /// frozen. The transaction is saved and holds its inputs until it expires.
  final String? frozenPool;
  final String? error;

  /// The upgrade hold [error] explains, so screens need not compare its text.
  final NetworkUpgradeHold? errorHold;
}

String? _firstTxid(String txids) {
  for (final part in txids.split(',')) {
    final trimmed = part.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

String? _lastTxid(String txids) {
  for (final part in txids.split(',').reversed) {
    final trimmed = part.trim();
    if (trimmed.isNotEmpty) return trimmed;
  }
  return null;
}

/// The one of [txids] that pays the recipient, or null when a payment of
/// [totalCount] transactions has not reported its last one yet.
String? _paymentTxid(String txids, int totalCount) {
  final reported = txids
      .split(',')
      .where((part) => part.trim().isNotEmpty)
      .length;
  return reported < totalCount ? null : _lastTxid(txids);
}

String _broadcastStatusMessage(
  AppLocalizations l10n,
  String status,
  String? broadcastFailureKind,
) {
  if (status == 'partial_broadcast') {
    return l10n.sendBroadcastPartial;
  }
  // Rust sets this when the server answered with a rejection, and logs the
  // server's reason.
  if (broadcastFailureKind == 'rejected') {
    return l10n.sendBroadcastRejectedLocal;
  }
  return l10n.sendBroadcastLocalRetry;
}

String _pcztBroadcastStatusMessage(
  AppLocalizations l10n,
  rust_sync.StoreAndBroadcastPcztsResult result,
) {
  // Vault returns stored Quantum-Safe payments through the PCZT bridge.
  // Their message is diagnostic only, even for a partially submitted TEX.
  if (result.broadcastFailureKind != null) {
    return _broadcastStatusMessage(
      l10n,
      result.status,
      result.broadcastFailureKind,
    );
  }
  final detail = broadcastResultText(
    l10n,
    notices: result.notices,
    message: result.message,
  );
  if (result.status == 'broadcast_unknown') {
    return detail ?? l10n.sendBroadcastFirstUnknown;
  }
  if (result.status == 'partial_broadcast') {
    return detail ?? l10n.sendBroadcastDependentIncomplete;
  }
  if (result.status == 'broadcasted_storage_failed') {
    return detail ?? l10n.sendBroadcastTrackingFailed;
  }
  return detail ?? l10n.sendBroadcastIncomplete;
}

String _ledgerBroadcastStatusMessage(
  AppLocalizations l10n, {
  required String status,
  required String? message,
  required List<rust_sync.BroadcastNotice> notices,
}) {
  final detail = broadcastResultText(l10n, notices: notices, message: message);
  if (status == 'broadcast_unknown') {
    return detail ?? l10n.sendBroadcastLedgerFirstUnknown;
  }
  if (status == 'partial_broadcast') {
    return detail ?? l10n.sendBroadcastDependentIncomplete;
  }
  if (status == 'broadcasted_storage_failed') {
    return detail ?? l10n.sendBroadcastLedgerNotStored;
  }
  final rawMessage = message?.toLowerCase() ?? '';
  if (rawMessage.contains('broadcast rejected')) {
    return l10n.sendBroadcastLedgerRejected;
  }
  return l10n.sendBroadcastLocalRetry;
}

/// Runs the full broadcast leg for a proposed send — Sapling params
/// gate, software execute (macOS keychain or in-memory mnemonic) or
/// hardware PCZT combine+broadcast, endpoint failover, post-send
/// refresh. Shared by the desktop and mobile status screens.
///
/// [confirmSaplingParamsDownload] asks the user to approve the ~50MB
/// download; [shouldAbort] is polled around the long awaits (the
/// desktop screen aborts when unmounted). On abort the proposal and any
/// retained owner-scoped input lock are released here.
Future<SendBroadcastOutcome> runSendBroadcast({
  required WidgetRef ref,
  required AppLocalizations l10n,
  required SendReviewArgs args,
  KeystoneBroadcastArgs? keystone,
  LedgerBroadcastArgs? ledger,
  required Future<bool> Function() confirmSaplingParamsDownload,
  Future<bool> Function()? shouldAbort,
}) async {
  Future<SendBroadcastOutcome> execute() => _runSendBroadcast(
    ref: ref,
    l10n: l10n,
    args: args,
    keystone: keystone,
    ledger: ledger,
    confirmSaplingParamsDownload: confirmSaplingParamsDownload,
    shouldAbort: shouldAbort,
  );
  final session = ref.read(ledgerPaymentSessionProvider);
  final nativeLedger =
      ledger == null &&
      keystone == null &&
      (session.owns(args) ||
          (ref
                  .read(accountProvider.notifier)
                  .isLedgerAccount(args.proposalAccountUuid) &&
              isLedgerBonsaiProposal(ref, args)));
  if (ledger == null &&
      (keystone == null || keystone.quantumSafe) &&
      (nativeLedger ||
          args.addressType == 'quantum_safe' ||
          bonsaiConfigured)) {
    try {
      final lifecycle = ref.read(quantumSafeOperationLifecycleProvider);
      if (nativeLedger) {
        return await session.run(args, () {
          ref
              .read(ledgerBonsaiPaymentProgressProvider.notifier)
              .preparing(args.sendFlowId);
          return lifecycle.run(execute);
        });
      }
      return await lifecycle.run(execute);
    } catch (error) {
      return SendBroadcastOutcome(
        phase: SendBroadcastPhase.failed,
        proposalConsumed: false,
        error: friendlyBroadcastError(
          l10n,
          error.toString(),
          fromVault: args.fromVault,
        ),
      );
    }
  }
  if (ledger == null) return execute();
  try {
    return await ref.read(ledgerOperationLifecycleProvider).run(execute);
  } catch (error) {
    // A lock/reset may stop the lifecycle from taking a lease after device
    // approval. Its saved operation can still be sent by outbox recovery.
    if (args.flowKind == SendFlowKind.consolidation) {
      await retainSendProposalLockUntilExpiry(
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
        logContext:
            'SendBroadcast(ledger-consolidation)', // l10n-ignore: diagnostic label
      );
      return SendBroadcastOutcome(
        phase: SendBroadcastPhase.pendingBroadcast,
        proposalConsumed: true,
        statusMessage: l10n.sendBroadcastLocalRetry,
      );
    }
    return SendBroadcastOutcome(
      phase: SendBroadcastPhase.failed,
      proposalConsumed: true,
      error: friendlyBroadcastError(
        l10n,
        error.toString(),
        fromVault: args.fromVault,
      ),
    );
  }
}

Future<SendBroadcastOutcome> _runSendBroadcast({
  required WidgetRef ref,
  required AppLocalizations l10n,
  required SendReviewArgs args,
  KeystoneBroadcastArgs? keystone,
  LedgerBroadcastArgs? ledger,
  required Future<bool> Function() confirmSaplingParamsDownload,
  Future<bool> Function()? shouldAbort,
}) async {
  final vault = args is VaultSignedReview ? args : null;
  final hasHardwarePayload =
      ledger != null || keystone != null || vault != null;
  var proposalConsumed = hasHardwarePayload;
  // Rust keeps a retried Quantum-Safe request open, so Dart still releases it.
  var proposalReleased =
      (keystone?.isRecoveryRetry ?? false) && !keystone!.quantumSafe;
  var keystoneRustAttempted = false;
  var vaultPreparing = vault != null;
  var vaultSubmitting = false;
  var ledgerStarted = false;
  var ledgerReviewing = false;
  var ledgerBonsai = false;
  var recoveryDeclined = false;
  final ledgerOperations = ledger == null
      ? null
      : ref.read(ledgerSignedOperationServiceProvider);
  final owner = ref.context;
  LinuxSecretOperationGuard? secretGuard;
  final syncNotifier = ref.read(syncProvider.notifier);

  Future<bool> abortRequested() async {
    // Rust now owns signing and submission, even if the original page left.
    if (ledgerStarted || shouldAbort == null) return false;
    if (!await shouldAbort()) return false;
    if (!proposalReleased) {
      if (ledger != null) {
        await retainSendProposalLockUntilExpiry(
          proposalId: args.proposalId,
          sendFlowId: args.sendFlowId,
          logContext: 'SendBroadcast(ledger-abort)',
        );
      } else {
        // A release Rust never confirmed leaves the proposal for the receipt
        // to release; only a confirmed one counts as consumed.
        proposalConsumed = await discardSendProposal(
          payment: vault?.payment,
          proposalId: args.proposalId,
          sendFlowId: args.sendFlowId,
          logContext: 'SendBroadcast(abort)',
          syncNotifier: syncNotifier,
          accountUuid: args.proposalAccountUuid,
        );
      }
      proposalReleased = true;
    }
    return true;
  }

  SendBroadcastOutcome aborted() => SendBroadcastOutcome(
    phase: SendBroadcastPhase.aborted,
    proposalConsumed: proposalConsumed,
  );

  /// The outcome when the signed payment stays retained for a retry.
  /// The batch is the caller's again: a retry reuses it, and leaving, now or
  /// later, releases it. Rust keeps the inputs locked through that release
  /// once a submission has started.
  Future<SendBroadcastOutcome> retainedForRetry(String error) async {
    proposalReleased = false;
    if (await abortRequested()) return aborted();
    return SendBroadcastOutcome(
      phase: SendBroadcastPhase.failed,
      proposalConsumed: false,
      canRetryBroadcast: true,
      error: error,
    );
  }

  try {
    secretGuard = LinuxSecretOperationGuard(
      store: ref.read(linuxSecretOperationStoreProvider),
      coordinator: ref.read(linuxKeyringCoordinatorProvider),
      isRequestCurrent: () => ref.context.mounted,
      readAccounts: () => ref.read(accountProvider).value,
      accountUuid: args.proposalAccountUuid,
    );
    final dbPath = await getWalletDbPath();
    secretGuard.check();
    final endpointPreference = ref.read(rpcEndpointFailoverProvider).primary;
    var endpoint = await ref
        .read(rpcEndpointFailoverProvider.notifier)
        .ensureReady();
    secretGuard.check();
    if (await abortRequested()) return aborted();

    Future<void> refreshRetryEndpoint() async {
      if (await abortRequested() || !owner.mounted) {
        throw const _SendAborted();
      }
      // Failover keeps the same primary config object. A manual settings
      // change replaces it and must stop the payment.
      final route = ref.read(rpcEndpointFailoverProvider);
      if (!identical(route.primary, endpointPreference) ||
          route.current.networkName != endpoint.networkName) {
        throw StateError('Endpoint settings changed during payment retry.');
      }
      endpoint = route.current;
    }

    // A block can arrive after signing but before Rust stores the payment.
    // Vault can also report terminal failures with the same tip error text.
    Future<T> submitSigned<T>(Future<T> Function() submit) async {
      Object? retainedFailure;
      try {
        return await retryAfterQuantumSafeTipRace(
          () async {
            retainedFailure = null;
            try {
              return await submit();
            } catch (error) {
              if (walletErrorCode(error) ==
                  rust_sync.ApiWalletErrorCode.retryAfterRecovery) {
                retainedFailure = error;
              }
              rethrow;
            }
          },
          canRetry: () => vault == null || retainedFailure != null,
          catchUp: () async {
            await syncNotifier.catchUpToTip(
              accountUuid: args.proposalAccountUuid,
            );
            await refreshRetryEndpoint();
            // The wallet balance can be ready while PQ history is still behind.
            await ref
                .read(quantumSafeDiscoveryProvider)
                .refresh(args.proposalAccountUuid);
          },
          beforeRetry: refreshRetryEndpoint,
        );
      } on _SendAborted {
        rethrow;
      } catch (error) {
        // A failed catch-up leaves the last signed request open in Rust.
        final retained = retainedFailure;
        if (retained != null && !identical(error, retained)) throw retained;
        rethrow;
      }
    }

    var saplingParams = await loadSaplingParamsStatus();

    if (args.needsSaplingParams) {
      if (!saplingParams.complete) {
        if (await abortRequested()) return aborted();
        final downloadConfirmed = await confirmSaplingParamsDownload();
        if (!downloadConfirmed) {
          if (keystone?.isRecoveryRetry == true ||
              vault?.isRecoveryRetry == true) {
            return await retainedForRetry(
              l10n.sendBroadcastProofParamsRequired,
            );
          }
          if (await abortRequested()) return aborted();
          if (!proposalReleased) {
            if (ledger != null) {
              await retainSendProposalLockUntilExpiry(
                proposalId: args.proposalId,
                sendFlowId: args.sendFlowId,
                logContext: 'SendBroadcast(ledger-params-declined)',
              );
            } else {
              proposalConsumed = await discardSendProposal(
                payment: vault?.payment,
                proposalId: args.proposalId,
                sendFlowId: args.sendFlowId,
                logContext: 'SendBroadcast(params-declined)',
                syncNotifier: syncNotifier,
                accountUuid: args.proposalAccountUuid,
              );
            }
            proposalReleased = true;
          }
          return SendBroadcastOutcome(
            phase: SendBroadcastPhase.failed,
            proposalConsumed: proposalConsumed,
            error: l10n.sendBroadcastCancelledBeforeParams,
          );
        }

        await downloadMissingSaplingParams(
          saplingParams,
          log: (message) => log('SendBroadcast: $message'),
        );
        saplingParams = await loadSaplingParamsStatus();
        if (await abortRequested()) return aborted();
      }
    }

    secretGuard.check();
    final accountNotifier = ref.read(accountProvider.notifier);
    final isHardware = accountNotifier.isHardwareAccount(
      args.proposalAccountUuid,
    );

    final uncertainConsolidation = args.flowKind == SendFlowKind.consolidation
        ? ref
              .read(pendingActivityEvidenceProvider.notifier)
              .uncertainSubmissionObserver(args.proposalAccountUuid)
        : null;
    late final String txids;
    late final bool broadcastComplete;
    late final bool broadcastExpired;
    late final String? receiptTxid;
    final String? paymentTxid;
    late final String? pendingStatusMessage;
    String? broadcastMessageForFallback;
    String? frozenPool;
    // A Ledger reviews and signs a Quantum-Safe payment inside Rust, so it
    // arrives here without a hardware payload and runs like a software send.
    ledgerBonsai =
        isHardware &&
        !hasHardwarePayload &&
        accountNotifier.isLedgerAccount(args.proposalAccountUuid) &&
        isLedgerBonsaiProposal(ref, args);

    if (vault != null) {
      final rust_sync.StoreAndBroadcastPcztsResult result;
      try {
        result = await submitSigned(() {
          // Signing context mismatches are terminal, even on a retry.
          vaultPreparing = false;
          final account = ref.read(accountProvider).value?.activeAccount;
          if (!isHardware ||
              account?.isVaultSigner != true ||
              endpoint.networkName != vault.network ||
              ref.read(appSecurityProvider).requiresUnlock ||
              ledger != null ||
              keystone != null) {
            throw StateError('Vault signing context changed');
          }
          requireSendSigner(
            account: account,
            accountUuid: args.proposalAccountUuid,
            network: vault.network,
            flowKind: args.flowKind,
            fundingPool: args.fundingPool,
            addressType: args.addressType,
            requiresTransparentInputs: args.requiresTransparentInputs,
          );
          vaultSubmitting = true;
          return vault.payment.broadcast(
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            spendParamsPath: args.needsSaplingParams
                ? saplingParams.spendPath
                : null,
            outputParamsPath: args.needsSaplingParams
                ? saplingParams.outputPath
                : null,
          );
        });
      } on _SendAborted {
        return aborted();
      }
      vaultSubmitting = false;
      proposalReleased = true;
      txids = result.txids;
      if (result.status == 'broadcast_unknown' &&
          result.broadcastFailureKind != 'rejected' &&
          result.totalCount == 1) {
        uncertainConsolidation?.call(_firstTxid(txids) ?? '');
      }
      broadcastComplete = result.status == 'broadcasted';
      broadcastExpired = result.status == 'expired';
      paymentTxid = _paymentTxid(txids, result.totalCount);
      receiptTxid = broadcastExpired
          ? null
          : broadcastComplete
          ? paymentTxid
          : _firstTxid(txids);
      pendingStatusMessage = broadcastComplete || broadcastExpired
          ? null
          : _pcztBroadcastStatusMessage(l10n, result);
      broadcastMessageForFallback = result.message;
      frozenPool = result.frozenPool;
      // PCZT results carry the node refusal in the notice text. Match the
      // same consensus refusal as Rust's broadcast::frozen_pool, so a frozen
      // move does not fail over to another node or start the next batch.
      if (args.flowKind == SendFlowKind.poolMigration &&
          !broadcastComplete &&
          !broadcastExpired &&
          (result.message?.toLowerCase().contains(
                'the sapling pool is frozen from height',
              ) ??
              false)) {
        frozenPool = 'sapling';
      }
    } else if (isHardware && !ledgerBonsai) {
      if (!hasHardwarePayload) {
        throw Exception('Missing hardware transaction signature.');
      }
      proposalConsumed = true;
      if (ledger != null) {
        final result = await ledgerOperations!.broadcast(
          operationId: ledger.operationId,
          spendParamsPath: args.needsSaplingParams
              ? saplingParams.spendPath
              : null,
          outputParamsPath: args.needsSaplingParams
              ? saplingParams.outputPath
              : null,
        );
        if (result.status == 'broadcast_unknown' ||
            result.status == 'broadcasted_storage_failed') {
          await retainSendProposalLockUntilExpiry(
            proposalId: args.proposalId,
            sendFlowId: args.sendFlowId,
            logContext: 'SendBroadcast(ledger-uncertain)',
          );
        } else {
          await discardSendProposal(
            proposalId: args.proposalId,
            sendFlowId: args.sendFlowId,
            logContext: 'SendBroadcast(ledger-finish)',
            syncNotifier: syncNotifier,
            accountUuid: args.proposalAccountUuid,
          );
        }
        proposalReleased = true;
        txids = result.txid;
        if (result.status == 'broadcast_unknown') {
          uncertainConsolidation?.call(result.txid);
        }
        broadcastComplete = result.status == 'broadcasted';
        broadcastExpired = result.status == 'expired';
        paymentTxid = _paymentTxid(txids, args.usesTexFlow ? 2 : 1);
        receiptTxid = broadcastExpired
            ? null
            : broadcastComplete
            ? paymentTxid
            : _firstTxid(txids);
        pendingStatusMessage = broadcastComplete
            ? null
            : _ledgerBroadcastStatusMessage(
                l10n,
                status: result.status,
                message: result.message,
                notices: result.notices,
              );
        broadcastMessageForFallback = result.message;
      } else if (keystone!.quantumSafe) {
        // A TEX payment carries leg B's signed PCZT second.
        final [first, ...payment] = keystone.pcztWithSignatures;
        if (payment.length > 1) {
          throw Exception('Invalid Keystone signing round count.');
        }
        final signed = Uint8List.fromList(first);

        keystoneRustAttempted = true;
        final rust_sync.ExecuteProposalResult result;
        try {
          result = await submitSigned(
            () => rust_sync.bonsaiKeystoneFinish(
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              proposalId: args.proposalId,
              sendFlowId: args.sendFlowId,
              signedPczt: signed,
              paymentPczt: payment.isEmpty
                  ? null
                  : Uint8List.fromList(payment.single),
            ),
          );
        } on _SendAborted {
          return aborted();
        }
        txids = result.txids;
        broadcastComplete = result.status == 'broadcasted';
        broadcastExpired = false;
        paymentTxid = _paymentTxid(txids, result.totalCount);
        receiptTxid = broadcastComplete ? paymentTxid : _firstTxid(txids);
        pendingStatusMessage = broadcastComplete
            ? null
            : _broadcastStatusMessage(
                l10n,
                result.status,
                result.broadcastFailureKind,
              );
        broadcastMessageForFallback = result.message;
      } else {
        final payload = keystone;
        if (payload.pcztWithProofs.length !=
                payload.pcztWithSignatures.length ||
            payload.pcztWithProofs.isEmpty) {
          throw Exception('Invalid Keystone signing round count.');
        }
        // Rust owns proposal-lock bookkeeping from this point onward. It
        // preserves retryable mined-evidence errors and cleans up terminal
        // validation failures and completed outcomes.
        proposalReleased = true;
        keystoneRustAttempted = true;
        final rust_sync.StoreAndBroadcastPcztsResult result;
        if (args.usesTexFlow) {
          result = await rust_sync.storeAndBroadcastSignedPcztsForProposal(
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            network: endpoint.networkName,
            proposalId: args.proposalId,
            sendFlowId: args.sendFlowId,
            pcztWithProofs: payload.pcztWithProofs
                .map(Uint8List.fromList)
                .toList(),
            pcztWithSignatures: payload.pcztWithSignatures
                .map(Uint8List.fromList)
                .toList(),
            spendParamsPath: args.needsSaplingParams
                ? saplingParams.spendPath
                : null,
            outputParamsPath: args.needsSaplingParams
                ? saplingParams.outputPath
                : null,
          );
        } else {
          result = await rust_sync
              .storeAndBroadcastPcztsWithKeystoneSignaturesForProposal(
                dbPath: dbPath,
                lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                network: endpoint.networkName,
                proposalId: args.proposalId,
                sendFlowId: args.sendFlowId,
                pcztWithProofs: payload.pcztWithProofs
                    .map(Uint8List.fromList)
                    .toList(),
                signatureBlobs: payload.pcztWithSignatures
                    .map(Uint8List.fromList)
                    .toList(),
                spendParamsPath: args.needsSaplingParams
                    ? saplingParams.spendPath
                    : null,
                outputParamsPath: args.needsSaplingParams
                    ? saplingParams.outputPath
                    : null,
              );
        }
        txids = result.txids;
        broadcastComplete = result.status == 'broadcasted';
        broadcastExpired = result.status == 'expired';
        paymentTxid = _paymentTxid(txids, result.totalCount);
        receiptTxid = broadcastExpired
            ? null
            : broadcastComplete
            ? paymentTxid
            : _firstTxid(txids);
        pendingStatusMessage = broadcastComplete || broadcastExpired
            ? null
            : _pcztBroadcastStatusMessage(l10n, result);
        broadcastMessageForFallback = result.message;
      }
    } else {
      final guard = secretGuard;
      Future<rust_sync.ExecuteProposalResult> executeOnce() async {
        if (ledgerBonsai) {
          // The picker owns cancellation on macOS and mobile. USB-only
          // desktops can cancel the readiness poll before device review.
          var cancelled = false;
          void checkCancelled() {
            if (cancelled) throw const _LedgerPreparationCancelled();
          }

          final progress = ref.read(
            ledgerBonsaiPaymentProgressProvider.notifier,
          );
          if (kAppFormFactor == AppFormFactor.desktop) {
            progress.preparing(
              args.sendFlowId,
              onCancel: () {
                cancelled = true;
              },
            );
          }
          return ref
              .read(ledgerBonsaiTransportProvider)
              .run(
                args.proposalAccountUuid,
                (appVersion, ble) async {
                  if (await abortRequested() || !ref.context.mounted) {
                    throw const _SendAborted();
                  }
                  checkCancelled();
                  progress.preparing(
                    args.sendFlowId,
                    transport: ble == null
                        ? LedgerConnectionTransport.usb
                        : LedgerConnectionTransport.bluetooth,
                  );
                  rust_sync.ExecuteProposalResult? result;
                  try {
                    final events = ble == null
                        ? rust_ledger.ledgerBonsaiExecuteProposal(
                            dbPath: dbPath,
                            network: endpoint.networkName,
                            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                            proposalId: args.proposalId,
                            sendFlowId: args.sendFlowId,
                            appVersion: appVersion,
                          )
                        : rust_ledger.ledgerMobileBonsaiExecuteProposal(
                            exchange: ble.exchange,
                            dbPath: dbPath,
                            network: endpoint.networkName,
                            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
                            proposalId: args.proposalId,
                            sendFlowId: args.sendFlowId,
                            appVersion: appVersion,
                          );
                    await for (final event in events) {
                      // Rust emits Sending before device review. Never replay a
                      // stream once the device or broadcast may have been involved.
                      ledgerStarted = true;
                      ledgerReviewing =
                          event.step ==
                          rust_ledger.LedgerBonsaiPaymentStep.awaitingApproval;
                      if (event.result case final done?) {
                        result = done;
                      } else {
                        progress.report(args.sendFlowId, event);
                      }
                    }
                  } on AnyhowException catch (error) {
                    // The message itself, as the other execute paths throw it.
                    throw error.message;
                  }
                  return result ??
                      (throw StateError(
                        'Ledger Bonsai payment ended without a result',
                      ));
                },
                checkCancelled: checkCancelled,
                // Both signing surfaces render the pending device picker.
                inlinePicker: true,
              );
        }
        await registerIronwoodRecoveryPrompt(
          ref,
          proposalId: args.proposalId,
          sendFlowId: args.sendFlowId,
          accountUuid: args.proposalAccountUuid,
          onDeclined: () => recoveryDeclined = true,
        );
        if (await abortRequested()) throw const _SendAborted();
        if (Platform.isMacOS && !guard.enabled) {
          final password = ref
              .read(appSecurityProvider.notifier)
              .requireSessionPasswordForNativeSecretUse();
          return rust_sync.executeProposalWithMacosStoredMnemonic(
            dbPath: dbPath,
            lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
            proposalId: args.proposalId,
            sendFlowId: args.sendFlowId,
            password: password,
            spendParamsPath: args.needsSaplingParams
                ? saplingParams.spendPath
                : null,
            outputParamsPath: args.needsSaplingParams
                ? saplingParams.outputPath
                : null,
          );
        } else {
          final mnemonicBytes = await accountNotifier
              .getMnemonicBytesForAccount(args.proposalAccountUuid);
          late final Future<rust_sync.ExecuteProposalResult> resultFuture;
          try {
            if (guard.enabled) {
              if (await abortRequested()) throw const _SendAborted();
              guard.check();
            }
            if (mnemonicBytes == null || mnemonicBytes.isEmpty) {
              if (await abortRequested()) throw const _SendAborted();
              throw const _MnemonicMissing();
            }
            resultFuture = rust_sync.executeProposal(
              dbPath: dbPath,
              lightwalletdUrl: endpoint.normalizedLightwalletdUrl,
              proposalId: args.proposalId,
              sendFlowId: args.sendFlowId,
              mnemonicBytes: mnemonicBytes,
              spendParamsPath: args.needsSaplingParams
                  ? saplingParams.spendPath
                  : null,
              outputParamsPath: args.needsSaplingParams
                  ? saplingParams.outputPath
                  : null,
            );
          } finally {
            mnemonicBytes?.fillRange(0, mnemonicBytes.length, 0);
          }
          return resultFuture;
        }
      }

      late final rust_sync.ExecuteProposalResult result;
      try {
        result = await retryAfterQuantumSafeTipRace(
          executeOnce,
          canRetry: () => !ledgerStarted,
          catchUp: () async {
            if (ledgerBonsai) {
              ref
                  .read(ledgerBonsaiPaymentProgressProvider.notifier)
                  .syncing(args.sendFlowId);
            }
            await syncNotifier.catchUpToTip(
              accountUuid: args.proposalAccountUuid,
            );
            if (ledgerBonsai) {
              await refreshRetryEndpoint();
              // The block scan can finish before PQ discovery. Refresh the
              // index before Rust rechecks the same reviewed proposal.
              await ref
                  .read(quantumSafeDiscoveryProvider)
                  .refresh(args.proposalAccountUuid);
            }
          },
          beforeRetry: refreshRetryEndpoint,
        );
      } on _SendAborted {
        return aborted();
      } on _MnemonicMissing {
        return SendBroadcastOutcome(
          phase: SendBroadcastPhase.failed,
          proposalConsumed: proposalConsumed,
          error: l10n.sendBroadcastMnemonicMissing,
        );
      }
      proposalConsumed = true;
      txids = result.txids;
      broadcastComplete = result.status == 'broadcasted';
      broadcastExpired = false;
      paymentTxid = _paymentTxid(txids, result.totalCount);
      receiptTxid = broadcastComplete ? paymentTxid : _firstTxid(txids);
      pendingStatusMessage = broadcastComplete
          ? null
          : _broadcastStatusMessage(
              l10n,
              result.status,
              result.broadcastFailureKind,
            );
      broadcastMessageForFallback = result.message;
      frozenPool = result.frozenPool;
    }

    final canReadProviders =
        owner.mounted || (!ledgerStarted && !secretGuard.enabled);
    if (canReadProviders &&
        ledger == null &&
        !broadcastComplete &&
        !broadcastExpired &&
        // A freeze is the network's answer, not a fault of this server.
        frozenPool == null &&
        broadcastMessageForFallback != null) {
      final switched = await ref
          .read(rpcEndpointFailoverProvider.notifier)
          .switchToFallbackFor(
            broadcastMessageForFallback,
            endpoint: endpoint,
            operation: isHardware
                ? 'hardware send broadcast' // l10n-ignore: log label
                : 'send broadcast', // l10n-ignore: log label
          );
      if (switched) {
        unawaited(ref.read(syncProvider.notifier).restartSync());
      }
    }

    if (canReadProviders) {
      if (broadcastComplete &&
          !ref.read(appSecurityProvider).requiresUnlock &&
          (ref
                  .read(accountProvider)
                  .value
                  ?.accounts
                  .any((account) => account.uuid == args.proposalAccountUuid) ??
              false)) {
        ref
            .read(pendingActivityEvidenceProvider.notifier)
            .observe(
              accountUuid: args.proposalAccountUuid,
              txids: txids.split(','),
            );
        // Only mobile shows Recents; donations and payment requests (often
        // one-time invoice addresses) are not suggested. Awaited so a reset
        // cannot outrun the write.
        if (kAppFormFactor == AppFormFactor.mobile &&
            args.flowKind == SendFlowKind.send &&
            !args.isPaymentRequest) {
          final store = ref.read(sendRecentRecipientStoreProvider);
          final revision = ref.read(
            sendRecentRecipientsRevisionProvider.notifier,
          );
          try {
            await store.record(
              accountUuid: args.proposalAccountUuid,
              recipient: SendRecentRecipient(
                address: args.address,
                isShielded: args.isShielded,
                addressType: args.addressType,
              ),
            );
            revision.bump();
          } catch (e) {
            log(
              'SendBroadcast: recording the recipient failed (non-critical): $e',
            );
          }
        }
      }
      try {
        await ref.read(syncProvider.notifier).refreshAfterSend();
      } catch (e) {
        log('SendBroadcast: refreshAfterSend failed (non-critical): $e');
      }
    }

    if (!secretGuard.enabled && await abortRequested()) return aborted();
    final expiredHold = networkUpgradeHoldKind(
      broadcastMessageForFallback ?? '',
    );
    return SendBroadcastOutcome(
      phase: broadcastExpired
          ? SendBroadcastPhase.failed
          : broadcastComplete
          ? SendBroadcastPhase.succeeded
          : SendBroadcastPhase.pendingBroadcast,
      proposalConsumed: proposalConsumed,
      txid: receiptTxid,
      paymentTxid: paymentTxid,
      activityTxid:
          args.fromVault || ledgerBonsai || keystone?.quantumSafe == true
          ? _firstTxid(txids)
          : paymentTxid,
      statusMessage: pendingStatusMessage,
      frozenPool: frozenPool,
      error: broadcastExpired
          ? expiredHold?.message(l10n) ?? l10n.sendBroadcastHardwareExpired
          : null,
      errorHold: broadcastExpired ? expiredHold : null,
    );
  } catch (e) {
    final reviewReturn = ledgerBonsai
        ? ledgerReviewReturn(
            e,
            started: ledgerStarted,
            reviewing: ledgerReviewing,
          )
        : null;
    if (reviewReturn == null && !recoveryDeclined) {
      log('SendBroadcast: ERROR: $e');
    }
    // Only Rust can confirm, with its retry code, that a failed native call
    // retained the signed proposal.
    final canRetryBroadcast =
        (keystone?.isRecoveryRetry == true && !keystoneRustAttempted) ||
        (vault?.isRecoveryRetry == true && vaultPreparing) ||
        ((keystone != null || vaultSubmitting) &&
            walletErrorCode(e) ==
                rust_sync.ApiWalletErrorCode.retryAfterRecovery);
    final message = canRetryBroadcast
        ? l10n.sendStatusRetryAfterSync
        : saplingRecipientClosedMessage(l10n, e) ??
              friendlyBroadcastError(
                l10n,
                e.toString(),
                fromVault: args.fromVault,
              );
    if (canRetryBroadcast) return await retainedForRetry(message);
    // A terminal refusal has deleted the outbox entry. Release its proposal
    // even when the receipt was closed while the call was in flight.
    final terminalLedger =
        ledger != null && isTerminalLedgerSignedOperationError(e);
    if (!terminalLedger && await abortRequested()) return aborted();
    // The Ledger checkpoint predates endpoint selection. Even a failure
    // before the native broadcast can leave recovery responsible for sending.
    if (ledger != null && !proposalReleased && !terminalLedger) {
      await retainSendProposalLockUntilExpiry(
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
        logContext: 'SendBroadcast(ledger-retryable)',
      );
      proposalReleased = true;
      // A signed checkpoint survives endpoint and outbox read failures.
      // Use its validated IDs even if recovery already consumed the row.
      var ids = ledger.checkpointTxids;
      if (ids == null || ids.isEmpty) {
        // Older checkpoints may not have returned IDs. Retry a transient
        // read once without ever repeating the broadcast or signing request.
        for (var attempt = 0; attempt < 2; attempt++) {
          try {
            final operations = await ledgerOperations!.list();
            ids = operations
                .where(
                  (op) =>
                      op.operationId == ledger.operationId &&
                      op.accountUuid == args.proposalAccountUuid &&
                      op.kind == LedgerSignedOperationKind.send &&
                      op.state == 'signed_pending_broadcast',
                )
                .firstOrNull
                ?.txid;
            break;
          } catch (error) {
            log('SendBroadcast: Ledger outbox lookup failed: $error');
          }
        }
      }
      final signedIds = ids ?? '';
      final recipient = _paymentTxid(signedIds, args.usesTexFlow ? 2 : 1);
      return SendBroadcastOutcome(
        phase: SendBroadcastPhase.pendingBroadcast,
        proposalConsumed: true,
        txid: _firstTxid(signedIds),
        paymentTxid: recipient,
        activityTxid: recipient,
        statusMessage: l10n.sendBroadcastLocalRetry,
      );
    }
    if (!proposalReleased) {
      proposalConsumed = await discardSendProposal(
        payment: vault?.payment,
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
        logContext: 'SendBroadcast(pre-broadcast-failure)',
        syncNotifier: syncNotifier,
        accountUuid: args.proposalAccountUuid,
      );
      proposalReleased = true;
    }
    if (recoveryDeclined && proposalConsumed) return aborted();
    if (reviewReturn != null && proposalConsumed) {
      return SendBroadcastOutcome(
        phase: SendBroadcastPhase.aborted,
        proposalConsumed: true,
        reviewReturn: reviewReturn,
      );
    }
    return SendBroadcastOutcome(
      phase: SendBroadcastPhase.failed,
      proposalConsumed: proposalConsumed,
      canRetryBroadcast: canRetryBroadcast,
      error: message,
      errorHold: networkUpgradeHoldKind(e),
    );
  }
}

/// Whether [args] is a Quantum-Safe payment a Ledger signs in Rust, which
/// skips the PCZT signing modal.
bool isLedgerBonsaiProposal(WidgetRef ref, SendReviewArgs args) =>
    ref.read(bonsaiHardwareEnabledProvider) &&
    rust_ledger.ledgerBonsaiOwnsProposal(
      proposalId: args.proposalId,
      sendFlowId: args.sendFlowId,
    );

/// The Quantum-Safe coins a Ledger signs for [args], or 0 when it is not a
/// Bonsai payment.
int ledgerBonsaiProposalCoins(WidgetRef ref, SendReviewArgs args) =>
    ref.read(bonsaiHardwareEnabledProvider)
    ? rust_ledger.ledgerBonsaiProposalCoins(
        proposalId: args.proposalId,
        sendFlowId: args.sendFlowId,
      )
    : 0;

/// Completes the scan and PQ discovery only when a real operation needs them.
Future<void> prepareQuantumSafeSend(WidgetRef ref, String accountUuid) async {
  if (!bonsaiConfigured) return;
  await ref
      .read(syncProvider.notifier)
      .runWithAuthoritativeSpendable(
        accountUuid: accountUuid,
        quantumSafe: true,
        prepareHardwareKeys: true,
        operation: () async {},
      );
  if (ref.context.mounted) {
    await ref.read(syncProvider.notifier).refreshAfterSend();
  }
}

class PublicRecoveryCancelled implements Exception {
  const PublicRecoveryCancelled();
}

/// Only Rust knows whether this proposal needs the Ironwood tree. It retains the
/// callback only then and invokes it only when PIR is unavailable.
Future<void> registerIronwoodRecoveryPrompt(
  WidgetRef ref, {
  required BigInt proposalId,
  required String sendFlowId,
  required String accountUuid,
  required void Function() onDeclined,
}) async {
  final owner = ref.context;
  final route = ModalRoute.of(owner);
  bool current() =>
      owner.mounted &&
      (route == null || route.isCurrent) &&
      !ref.read(appSecurityProvider).requiresUnlock &&
      ref.read(accountProvider).value?.activeAccountUuid == accountUuid;
  await rust_pool.setIronwoodRecoveryPrompt(
    proposalId: proposalId,
    sendFlowId: sendFlowId,
    confirmPublic: () async {
      try {
        if (current() &&
            await confirmPublicIronwoodRecovery(owner) &&
            current()) {
          return true;
        }
      } catch (_) {
        // Losing the signing screen cannot grant public access.
      }
      onDeclined();
      return false;
    },
  );
}

/// What the account's Keystone signs for a reserved proposal, or null if that
/// is a PCZT. Throws [PublicRecoveryCancelled] if the user declines to read
/// the note tree without PIR.
Future<Uint8List?> prepareKeystoneSignRequest(
  WidgetRef ref, {
  required BigInt proposalId,
  required String sendFlowId,
  required String accountUuid,
  required String dbPath,
  required String lightwalletdUrl,
}) async {
  var declined = false;
  await registerIronwoodRecoveryPrompt(
    ref,
    proposalId: proposalId,
    sendFlowId: sendFlowId,
    accountUuid: accountUuid,
    onDeclined: () => declined = true,
  );
  try {
    return await rust_sync.bonsaiKeystoneSignRequest(
      dbPath: dbPath,
      lightwalletdUrl: lightwalletdUrl,
      proposalId: proposalId,
      sendFlowId: sendFlowId,
    );
  } catch (_) {
    if (declined) throw const PublicRecoveryCancelled();
    rethrow;
  }
}

class _SendAborted implements Exception {
  const _SendAborted();
}

class _MnemonicMissing implements Exception {
  const _MnemonicMissing();
}
