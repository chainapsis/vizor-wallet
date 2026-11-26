/// Pure routing policy for a parked ZIP-321 `zcash:` payment URI.
///
/// `_IncomingLinkHost` in `app.dart` parks an arriving payment URI in
/// `paymentUriPrefillProvider` and then asks this policy what to do with it.
/// Everything here is a plain function of the app's observable state so the
/// whole decision table can be unit-tested without a router, a wallet, or a
/// widget tree; `app.dart` only executes the returned action.
///
/// The policy no longer blocks on where the user happens to be. A delivered
/// request is presented as a card over the current screen rather than a jump
/// to `/send`, so there is nothing to interrupt: the swap review and the
/// migration steps stay exactly where they were until the user answers the
/// card. The rows that remain are the ones about whether the request can be
/// shown at all — no wallet, mid-onboarding, locked, stale, or a wallet that
/// failed to load — plus the two surfaces that would lose something if a card
/// went over them: a hardware signing session, and a broadcast still running
/// on `/send/status`.
library;

import '../l10n/l10n.dart';
import '../zcash/zip321_payment_request.dart';
import 'app_route_predicates.dart';
import 'incoming_link_entry_policy.dart';

// Re-exported so a caller that already reasons about the drain (`appRedirect`
// in `app.dart`) does not need a second import for the two route questions
// this table asks.
export 'app_route_predicates.dart'
    show isAccountSetupLocation, isOnboardingLocation, isUnlockFlowLocation;

/// A parked prefill older than this is stale and is dropped instead of
/// delivered.
///
/// Without it, a link opened and then left parked (the user never unlocks, or
/// the wallet sits on an error screen) would fire as a payment on a much later,
/// unrelated wallet emission. `PaymentUriPrefillNotifier.takeIfFresh` enforces
/// the same age on the unlock-screen claim path.
const kPaymentUriParkTtl = Duration(minutes: 10);

/// What the payer is told about a `zcash:` link that is not being opened.
///
/// Decisions and parked state carry the code; the toast resolves it with
/// [text] in the locale of the moment it is shown.
enum PaymentUriNotice {
  /// The link cannot be opened at all: blocking storage failure or a wallet
  /// load error.
  ///
  /// It does not name a cause. A blocking failure is one of several things (a
  /// locked keyring, a failed DB migration), and `/storage-unavailable`
  /// already states the one that happened and offers Retry. What the payer
  /// needs here is the one thing that is always true: the link is gone, and
  /// re-opening it once the wallet is up recovers it.
  unavailable,

  /// A second `zcash:` link arrived before the first one was delivered or
  /// claimed. The prefill holds one link at a time (latest wins, no queue), so
  /// the earlier one is gone and the user is told rather than left to wonder
  /// which link opened.
  replaced,

  /// A parked link outlived [kPaymentUriParkTtl] before it could be delivered
  /// — most often a link tapped while locked and unlocked much later.
  ///
  /// The user acted on that link deliberately, so the drop is stated rather
  /// than silent, and the link itself is still good: opening it again pays it.
  expired,

  /// There is no wallet yet and the user is not already inside a setup flow.
  noWallet,

  /// The link arrived while the user is part-way through onboarding, import,
  /// or adding an account. Navigating away from those screens throws away a
  /// typed seed phrase or a generated mnemonic, so the link is dropped and the
  /// user is left exactly where they were.
  onboarding,

  /// A Private (Ironwood) migration has the account's whole spendable balance
  /// in flight, so the product disables sending entirely. Delivering the link
  /// would open a send form that cannot be submitted.
  migrationSendGate,

  /// The link parses but asks for a ZIP-321 feature Vizor does not implement
  /// yet: more than one recipient, a binary memo, a custom asset. Nothing
  /// about the link is wrong, so it does not tell the sender off.
  unsupported,

  /// The link cannot be parsed at all — bad encoding, a malformed amount, a
  /// missing address, a link too long to read.
  ///
  /// The parser's own message is spec wording written for us, not for the
  /// payer, and it echoes back fragments of the link's own text; it belongs in
  /// the log.
  malformed,

  /// The entry policy held the request behind another task; the wording is
  /// [IncomingLinkNotice.paymentBusy].
  busy;

  String text(AppLocalizations l10n) => switch (this) {
    unavailable => l10n.paymentUriUnavailable,
    replaced => l10n.paymentUriReplaced,
    expired => l10n.paymentUriExpired,
    noWallet => l10n.paymentUriNoWallet,
    onboarding => l10n.paymentUriOnboarding,
    migrationSendGate => l10n.paymentUriMigrationSendGate,
    unsupported => l10n.paymentUriUnsupported,
    malformed => l10n.paymentUriMalformed,
    busy => IncomingLinkNotice.paymentBusy.text(l10n),
  };
}

/// The one notice the payer sees when a `zcash:` link is refused.
///
/// Two buckets, because only two answers differ for the user: wait for Vizor
/// to support the feature, or ask the sender for a link that works.
/// [Zip321UnsupportedRequestException] carries the first, every other rejection
/// the second.
PaymentUriNotice paymentUriRejectionNotice(Object error) =>
    error is Zip321UnsupportedRequestException
    ? PaymentUriNotice.unsupported
    : PaymentUriNotice.malformed;

/// What `_drainPendingPrefill` should do with the parked prefill.
enum PaymentUriDrainAction {
  /// Leave the prefill parked and do nothing. Something else (the unlock
  /// screen, a later wallet emission) still owns it.
  wait,

  /// Drop the prefill and show [PaymentUriDrainDecision.notice].
  dropWithMessage,

  /// Leave the prefill parked and route to `/unlock`; the unlock flow claims
  /// it after a successful unlock.
  routeToUnlock,

  /// Drop the prefill, route to `/welcome`, and show the notice.
  routeToWelcome,

  /// Clear the prefill and present it as a payment-request card.
  deliver,
}

/// The action plus everything needed to execute it.
class PaymentUriDrainDecision {
  const PaymentUriDrainDecision(this.action, {this.notice});

  final PaymentUriDrainAction action;

  /// Toast notice, when the action carries one.
  final PaymentUriNotice? notice;

  @override
  String toString() => 'PaymentUriDrainDecision($action, notice: $notice)';
}

const _waitDecision = PaymentUriDrainDecision(PaymentUriDrainAction.wait);

/// The send receipt route, desktop and mobile — both register `/send/status`.
///
/// `sendStatusLocation()` appends a `flow` query parameter, which
/// `matchedLocation` does not carry, so the comparison is on the path alone.
bool isSendStatusLocation(String matchedLocation) =>
    matchedLocation == '/send/status';

/// Whether a wallet emission is the reset transition — the wallet existed a
/// moment ago and does not any more (uninstall, lost-password reset).
///
/// A parked link must be dropped silently on that edge: draining it would
/// follow the wipe with a "Set up or import a wallet" snackbar and a jump to
/// `/welcome`, which reads as an error caused by the reset the user just
/// asked for.
///
/// [previousHasWallet] is null only when no wallet value has been observed
/// yet. That is not a reset, so it does not drop: the caller seeds the
/// baseline from the bootstrap snapshot precisely so a session that starts
/// locked (and therefore never emits before the reset) still sees `true` here.
bool paymentUriShouldDropOnWalletTransition({
  required bool? previousHasWallet,
  required bool hasWallet,
}) => previousHasWallet == true && !hasWallet;

/// Decides what to do with the parked payment-URI prefill.
///
/// The rows, in order:
///
/// | condition                                   | action                    |
/// |---------------------------------------------|---------------------------|
/// | nothing parked                              | wait                      |
/// | parked longer than [kPaymentUriParkTtl]      | drop + expired msg        |
/// | blocking storage failure / wallet error      | drop + unavailable msg    |
/// | wallet still loading                         | wait                      |
/// | `/welcome`, no wallet                        | drop + no-wallet msg      |
/// | onboarding / import / add-account location   | drop + onboarding msg     |
/// | a busy overlay is up                         | wait (present when it goes)|
/// | another send proposal owns inputs            | wait (present when freed)  |
/// | a broadcast is running on `/send/status`      | wait (present on receipt) |
/// | no wallet, anywhere else                     | `/welcome` + no-wallet msg|
/// | locked, already on `/unlock`/`/lost-password`| wait (stay parked)        |
/// | locked, anywhere else                        | `/unlock` (stay parked)   |
/// | unlocked but still on `/unlock`              | wait (unlock screen owns) |
/// | migration disables sending                   | drop + migration msg      |
/// | otherwise                                    | present the card          |
///
/// [parkedFor] is how long the prefill has been parked (null when nothing is
/// parked, or when the park time is unknown). [hasBusySurface] is true while a
/// hardware signing session is mounted — see `externalActionGuardProvider`.
/// [hasActiveSendProposal] is true while the current desktop send-review route
/// owns a proposal and its selected inputs. A second proposal must wait until
/// that route releases the first one. [sendIsInFlight] is the negation of
/// `sendStatusTerminalProvider`: the send
/// on the receipt screen has not finished. It is read only on
/// [isSendStatusLocation], because the flag is also false when no send has run
/// at all. [sendGatedByMigration] is true when the product disables sending
/// because a Private migration holds the whole spendable balance — see
/// `migrationSendGateProvider`. It is deliberately the last row: the gate is
/// only meaningful for an unlocked wallet (see the comment on that row).
PaymentUriDrainDecision decidePaymentUriDrain({
  required bool hasParkedPrefill,
  required Duration? parkedFor,
  required bool hasBlockingFailure,
  required bool walletIsLoading,
  required bool walletHasError,
  required bool hasWallet,
  required bool isUnlocked,
  required String matchedLocation,
  bool iosRecoveryBiometricsPending = false,
  bool hasBusySurface = false,
  bool navigationBlocked = false,
  bool hasActiveSendProposal = false,
  bool sendIsInFlight = false,
  bool sendGatedByMigration = false,
}) {
  if (!hasParkedPrefill) return _waitDecision;

  // Age first, whatever screen the app happens to be on. The user opened this
  // link on purpose, so the drop is said out loud: without it the link simply
  // never arrives and nothing ever explains why.
  if (parkedFor != null && parkedFor > kPaymentUriParkTtl) {
    return const PaymentUriDrainDecision(
      PaymentUriDrainAction.dropWithMessage,
      notice: PaymentUriNotice.expired,
    );
  }

  // A bootstrap retry rebuilds the ProviderScope and takes the parked prefill
  // with it, so staying silent here means the link disappears without the user
  // ever being told.
  if (hasBlockingFailure || walletHasError) {
    return const PaymentUriDrainDecision(
      PaymentUriDrainAction.dropWithMessage,
      notice: PaymentUriNotice.unavailable,
    );
  }

  // Wallet existence is not known yet; a later emission re-runs the drain.
  if (walletIsLoading) return _waitDecision;

  if (iosRecoveryBiometricsPending &&
      matchedLocation == kMobileBiometricsPath) {
    return _waitDecision;
  }

  // Setup flows hold state that only lives in the widget tree (a typed seed
  // phrase, a freshly generated mnemonic, an in-flight account creation).
  // A card over a half-typed seed phrase is the one presentation that would
  // still cost the user something, so onboarding keeps its drop.
  if (isAccountSetupLocation(matchedLocation)) {
    // On the welcome screen with no wallet nothing has been started yet, so
    // the plain no-wallet wording fits better than "finish setting up".
    return PaymentUriDrainDecision(
      PaymentUriDrainAction.dropWithMessage,
      notice: matchedLocation == '/welcome' && !hasWallet
          ? PaymentUriNotice.noWallet
          : PaymentUriNotice.onboarding,
    );
  }

  final entry = decideIncomingLinkEntry(
    kind: IncomingLinkKind.paymentRequest,
    location: matchedLocation,
    navigationBlocked: navigationBlocked,
    paymentRequestBlocked: hasBusySurface,
    activeSendProposal: hasActiveSendProposal,
    sendInFlight: sendIsInFlight,
  );
  if (entry.action == IncomingLinkEntryAction.wait) {
    return PaymentUriDrainDecision(
      PaymentUriDrainAction.wait,
      notice: entry.notice == null ? null : PaymentUriNotice.busy,
    );
  }

  if (!hasWallet) {
    return const PaymentUriDrainDecision(
      PaymentUriDrainAction.routeToWelcome,
      notice: PaymentUriNotice.noWallet,
    );
  }

  if (!isUnlocked) {
    // Already at the unlock/reset flow: leave it alone and keep the prefill
    // parked for the unlock screen to claim.
    if (isUnlockFlowLocation(matchedLocation)) return _waitDecision;
    return const PaymentUriDrainDecision(PaymentUriDrainAction.routeToUnlock);
  }

  // Unlocked but still on the unlock screen: the unlock flow's own claim owns
  // the handoff. Presenting here too would race it.
  if (matchedLocation == '/unlock') return _waitDecision;

  // The send the card offers is one the product has already taken away, so
  // the user needs the migration explanation rather than a card whose Review
  // and Edit both lead nowhere.
  //
  // Read last, and only for an unlocked wallet that is past the unlock flow,
  // because the gate cannot be trusted before that point:
  // `migrationSendGateProvider` is `cta == resume && ironwoodBalance <= 0`,
  // and locking resets `syncProvider` to a bare `SyncState()`, so the balance
  // half is unconditionally true while locked and the Home CTA cache keeps
  // answering `resume` across that gap
  // (`test/core/navigation/payment_uri_migration_gate_test.dart` measures
  // both). Dropping a parked link on that reading would refuse a payment on
  // the strength of a balance the lock itself zeroed. Nothing is lost by
  // waiting: `claimParkedPaymentUriAfterUnlock` runs this same table once the
  // wallet is open, when the gate is answering about a real balance.
  if (sendGatedByMigration) {
    return const PaymentUriDrainDecision(
      PaymentUriDrainAction.dropWithMessage,
      notice: PaymentUriNotice.migrationSendGate,
    );
  }

  return const PaymentUriDrainDecision(PaymentUriDrainAction.deliver);
}
