import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/l10n/l10n.dart' show AppLocalizations;
import '../../rust/api/ledger.dart' as rust_ledger;
import '../../providers/account_models.dart';
import '../../providers/pending_activity_evidence_provider.dart';
import '../../providers/sync_provider.dart';

// The signed transaction is already in local history before submission. Only
// network observation or a mined height can turn the pending receipt into success.
enum LedgerPaymentStatus { pending, observed, expired, fundingOnly, refused }

final ledgerPaymentStatus = Provider.autoDispose
    .family<LedgerPaymentStatus, (String, String)>((ref, payment) {
      final (account, txid) = payment;
      final evidence = ref.watch(pendingActivityEvidenceProvider);
      if (evidence.observedAt.containsKey(payment)) {
        return LedgerPaymentStatus.observed;
      }
      final sync = ref.watch(syncProvider).value;
      if (sync != null &&
          sync.accountUuid == account &&
          sync.recentTransactions.any(
            (tx) =>
                tx.minedHeight > BigInt.zero &&
                activityTxidKey(tx.txidHex) == txid,
          )) {
        return LedgerPaymentStatus.observed;
      }
      return switch (evidence.ledgerExpiries[payment]) {
        LedgerPaymentExpiry.refused => LedgerPaymentStatus.refused,
        LedgerPaymentExpiry.expired => LedgerPaymentStatus.expired,
        LedgerPaymentExpiry.fundingOnly => LedgerPaymentStatus.fundingOnly,
        null => LedgerPaymentStatus.pending,
      };
    });

/// How long a Ledger takes to sign one Quantum-Safe coin until a payment has
/// measured it. A Flex took 10.5 to 11.9 s a coin.
const kLedgerBonsaiCoinSigningTime = Duration(seconds: 11);

String? ledgerSigningTimeText(AppLocalizations l10n, int coins) => coins > 0
    ? l10n.sendReviewSigningTimeSeconds(
        '${(kLedgerBonsaiCoinSigningTime * coins).inSeconds}',
      )
    : null;

/// How far a Ledger Bonsai payment has got, for the send status screen.
@immutable
class LedgerBonsaiPaymentProgress {
  const LedgerBonsaiPaymentProgress({
    required this.sendFlowId,
    required this.step,
    this.isSyncing = false,
    this.onCancel,
    this.transport,
    this.coin = 0,
    this.coins = 0,
    this.coinStartedAt,
    this.signingStartedAt,
  });

  final String sendFlowId;
  final bool isSyncing;
  final VoidCallback? onCancel;
  final LedgerConnectionTransport? transport;
  final rust_ledger.LedgerBonsaiPaymentStep step;

  /// The coin being signed, counting from 1, while [step] is `signing`.
  final int coin;
  final int coins;

  /// When [coin] started signing.
  final DateTime? coinStartedAt;

  /// When the first coin started signing.
  final DateTime? signingStartedAt;

  bool get isSigning =>
      step == rust_ledger.LedgerBonsaiPaymentStep.signing &&
      coin > 0 &&
      coins >= coin &&
      coinStartedAt != null &&
      signingStartedAt != null;

  /// The time a coin takes: [kLedgerBonsaiCoinSigningTime] until one is done,
  /// then the average of the coins done.
  Duration get coinTime => isSigning && coin > 1
      ? coinStartedAt!.difference(signingStartedAt!) ~/ (coin - 1)
      : kLedgerBonsaiCoinSigningTime;

  /// The signing time left at [now]: the coins not started yet, and what is
  /// left of [coin].
  Duration timeLeft(DateTime now) {
    if (!isSigning) return Duration.zero;
    final current = coinTime - now.difference(coinStartedAt!);
    return coinTime * (coins - coin) +
        (current.isNegative ? Duration.zero : current);
  }

  /// The share of signing done at [now], from 0 to 1.
  double signedFraction(DateTime now) {
    if (!isSigning) return 0;
    final current = coinTime == Duration.zero
        ? 1.0
        : (now.difference(coinStartedAt!).inMicroseconds /
                  coinTime.inMicroseconds)
              .clamp(0.0, 1.0);
    return (coin - 1 + current) / coins;
  }
}

/// The progress of the last Ledger Bonsai payment, or null before its first
/// step. A Ledger signs one payment at a time.
class LedgerBonsaiPaymentProgressNotifier
    extends Notifier<LedgerBonsaiPaymentProgress?> {
  @override
  LedgerBonsaiPaymentProgress? build() => null;

  /// Forgets the last payment, so a new one shows no step until its first.
  void clear() => state = null;

  void preparing(
    String sendFlowId, {
    VoidCallback? onCancel,
    LedgerConnectionTransport? transport,
  }) {
    state = LedgerBonsaiPaymentProgress(
      sendFlowId: sendFlowId,
      onCancel: onCancel,
      transport: transport,
      step: rust_ledger.LedgerBonsaiPaymentStep.sending,
    );
  }

  void syncing(String sendFlowId) {
    state = LedgerBonsaiPaymentProgress(
      sendFlowId: sendFlowId,
      step: rust_ledger.LedgerBonsaiPaymentStep.sending,
      isSyncing: true,
    );
  }

  /// Records [event] of the payment [sendFlowId], which happened at [now].
  void report(
    String sendFlowId,
    rust_ledger.LedgerBonsaiPaymentEvent event, {
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    final previous = state?.sendFlowId == sendFlowId ? state : null;
    final signing = event.step == rust_ledger.LedgerBonsaiPaymentStep.signing;
    state = LedgerBonsaiPaymentProgress(
      sendFlowId: sendFlowId,
      step: event.step,
      transport: previous?.transport,
      coin: event.coin,
      coins: event.coins,
      coinStartedAt: signing ? at : previous?.coinStartedAt,
      signingStartedAt: signing && event.coin == 1
          ? at
          : previous?.signingStartedAt,
    );
  }
}

final ledgerBonsaiPaymentProgressProvider =
    NotifierProvider<
      LedgerBonsaiPaymentProgressNotifier,
      LedgerBonsaiPaymentProgress?
    >(LedgerBonsaiPaymentProgressNotifier.new);
