import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/l10n/app_localizations.dart';
import 'package:zcash_wallet/src/core/zcash/transparent_ledger_errors.dart';
import 'package:zcash_wallet/src/features/home/services/transparent_balance_display.dart';
import 'package:zcash_wallet/src/features/home/services/transparent_shielding_service.dart';
import 'package:zcash_wallet/src/providers/sync_provider.dart';
import '../../support/test_l10n.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;

String _format(BigInt zatoshi) => '${zatoshi}zat';

void main() {
  group('TransparentBalanceDisplay', () {
    test('shows the current amount, including pending value', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentBalance: BigInt.from(5),
          transparentPendingBalance: BigInt.from(2),
        ),
      );
      expect(display.text(testL10n, _format), '7zat');
      expect(display.visible, isTrue);
    });

    test('keeps funds a pending spend holds, as the total does', () {
      final reserved = TransparentBalanceDisplay.of(
        SyncState(transparentLockedBalance: BigInt.from(4)),
      );
      expect(reserved.text(testL10n, _format), '4zat');
      expect(reserved.visible, isTrue);

      final state = SyncState(
        transparentBalance: BigInt.from(5),
        transparentPendingBalance: BigInt.from(2),
        transparentLockedBalance: BigInt.from(4),
        totalBalance: BigInt.from(11),
      );
      expect(TransparentBalanceDisplay.of(state).amount, BigInt.from(11));
      // A demoted read keeps the same amount as last known.
      final demoted = state.carryingTransparentAuthority(
        privatePolicyMayApply: true,
        crossesTip: false,
      );
      expect(TransparentBalanceDisplay.of(demoted).amount, BigInt.from(11));
    });

    test('a failed check keeps the first deposit row visible at zero', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentPrivate: true,
          transparentCheck: rust_sync.PaymentCheck.failed,
          transparentAuthority: rust_sync.TransparentBalanceAuthority.lastKnown,
          transparentLastKnownBalance: BigInt.zero,
        ),
      );
      expect(display.visible, isTrue);
      expect(display.text(testL10n, _format), '0zat (last known)');
      expect(display.hint(testL10n), testL10n.syncTransparentWarning);
    });

    test('a failed check without a previous amount never implies zero', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentPrivate: true,
          transparentCheck: rust_sync.PaymentCheck.failed,
          transparentAuthority: rust_sync.TransparentBalanceAuthority.lastKnown,
        ),
      );
      expect(display.visible, isTrue);
      expect(
        display.text(testL10n, _format),
        testL10n.homeTransparentUnavailable,
      );
    });

    test('a newer failure marks a previously current zero as last known', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentPrivate: true,
          transparentCheck: rust_sync.PaymentCheck.failed,
          transparentAuthority: rust_sync.TransparentBalanceAuthority.current,
          transparentBalance: BigInt.zero,
        ),
      );
      expect(display.visible, isTrue);
      expect(display.text(testL10n, _format), '0zat (last known)');
      expect(display.hint(testL10n), testL10n.syncTransparentWarning);
    });

    test('says why Shield waits while coins are checked at the tip', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentBalance: BigInt.from(5),
          shieldTransparentCatchingUp: true,
        ),
      );
      expect(display.text(testL10n, _format), '5zat');
      expect(display.hint(testL10n), testL10n.homeTransparentCatchingUp);
      expect(
        TransparentBalanceDisplay.of(
          SyncState(transparentBalance: BigInt.from(5)),
        ).hint(testL10n),
        isNull,
      );
    });

    test('a failed check supersedes a stale Shield wait', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentPrivate: true,
          transparentBalance: BigInt.from(5),
          transparentCheck: rust_sync.PaymentCheck.failed,
          shieldTransparentCatchingUp: true,
        ),
      );
      expect(display.text(testL10n, _format), '5zat (last known)');
      expect(display.catchingUp, isFalse);
      expect(display.hint(testL10n), testL10n.syncTransparentWarning);
    });

    test('hides a current zero balance', () {
      expect(TransparentBalanceDisplay.of(SyncState()).visible, isFalse);
    });

    test('marks a last-known amount and never shows it as spendable', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentAuthority: rust_sync.TransparentBalanceAuthority.lastKnown,
          transparentLastKnownBalance: BigInt.from(9),
        ),
      );
      expect(display.text(testL10n, _format), '9zat (last known)');
      expect(display.visible, isTrue);
    });

    test('shows an unknown balance as unavailable, never zero', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentAuthority:
              rust_sync.TransparentBalanceAuthority.unavailable,
        ),
      );
      expect(display.text(testL10n, _format), 'Unavailable');
      expect(display.amount, isNull);
      expect(display.visible, isTrue);
      expect(display.hint(testL10n), isNull);
    });

    test('a stopped recovery says why for each reason', () {
      final hints = <String>{};
      for (final reason in rust_sync.TransparentStopReason.values) {
        final display = TransparentBalanceDisplay.of(
          SyncState(
            transparentAuthority: rust_sync.TransparentBalanceAuthority.stopped,
            transparentStop: reason,
          ),
        );
        expect(
          display.text(testL10n, _format),
          'Recovery stopped',
          reason: '$reason',
        );
        expect(display.amount, isNull, reason: '$reason');
        expect(display.visible, isTrue, reason: '$reason');
        final hint = display.hint(testL10n);
        expect(hint, isNotNull, reason: '$reason');
        hints.add(hint!);
      }
      expect(hints, hasLength(rust_sync.TransparentStopReason.values.length));
    });

    test('an incompatible server offers private recovery options', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentAuthority: rust_sync.TransparentBalanceAuthority.stopped,
          transparentStop: rust_sync.TransparentStopReason.incompatibleServer,
        ),
      );
      expect(display.textWithTicker(testL10n, _format), 'Recovery stopped');
      expect(
        display.hint(testL10n),
        contains('Choose another in Settings or update Vizor'),
      );
    });

    test('an unfinished opt-out says to turn Private queries off again', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentAuthority: rust_sync.TransparentBalanceAuthority.stopped,
          transparentStop: rust_sync.TransparentStopReason.optOutUnfinished,
        ),
      );
      expect(
        display.hint(testL10n),
        "Turning off Private queries didn't finish. Turn it off again in "
        'Settings to look up transparent funds publicly.',
      );
      expect(display.hint(testL10n), isNot(contains('until private recovery')));
      expect(display.hint(testL10n), isNot(contains('selected')));
    });

    test('conflicting records say turning off discards them', () {
      for (final reason in [
        rust_sync.TransparentStopReason.quarantined,
        rust_sync.TransparentStopReason.legacyDiscrepancy,
      ]) {
        final hint = TransparentBalanceDisplay.of(
          SyncState(
            transparentAuthority: rust_sync.TransparentBalanceAuthority.stopped,
            transparentStop: reason,
          ),
        ).hint(testL10n);
        expect(
          hint,
          contains(
            'Turning off Private queries discards privately recovered '
            'records and looks up transparent funds publicly.',
          ),
          reason: '$reason',
        );
        expect(hint, isNot(contains('restore public lookups')));
      }
    });

    test('a stopped recovery never reads as a spendable amount', () {
      final display = TransparentBalanceDisplay.of(
        SyncState(
          transparentAuthority: rust_sync.TransparentBalanceAuthority.stopped,
          transparentStop: rust_sync.TransparentStopReason.stalled,
          transparentLastKnownBalance: BigInt.from(9),
          // Nothing is spendable without authority.
          transparentBalance: BigInt.zero,
        ),
      );
      expect(
        display.text(testL10n, _format),
        '9zat (last known, recovery stopped)',
      );
      expect(
        display.authority,
        isNot(rust_sync.TransparentBalanceAuthority.current),
      );
      expect(display.visible, isTrue);
    });
  });

  group('SyncState transparent authority', () {
    test(
      'a fetched balance replaces the authority and its last-known amount',
      () {
        final lastKnown = SyncState().withFetchedAccountData(
          balance: _balance(
            rust_sync.TransparentBalanceAuthority.lastKnown,
            lastKnown: BigInt.from(9),
          ),
          syncComplete: true,
        );
        expect(
          lastKnown.transparentAuthority,
          rust_sync.TransparentBalanceAuthority.lastKnown,
        );
        expect(lastKnown.transparentLastKnownBalance, BigInt.from(9));

        final current = lastKnown.withFetchedAccountData(
          balance: _balance(rust_sync.TransparentBalanceAuthority.current),
          syncComplete: true,
        );
        expect(
          current.transparentAuthority,
          rust_sync.TransparentBalanceAuthority.current,
        );
        expect(current.transparentLastKnownBalance, isNull);
      },
    );

    test('a fetched balance carries its stop reason and private policy', () {
      final stopped = SyncState().withFetchedAccountData(
        balance: _balance(
          rust_sync.TransparentBalanceAuthority.stopped,
          lastKnown: BigInt.from(9),
          stop: rust_sync.TransparentStopReason.optOutUnfinished,
          private: true,
        ),
        syncComplete: true,
      );
      expect(
        stopped.transparentStop,
        rust_sync.TransparentStopReason.optOutUnfinished,
      );
      expect(stopped.transparentPrivate, isTrue);
      // An unrelated update keeps both.
      final updated = stopped.copyWith(percentage: 0.5);
      expect(
        updated.transparentStop,
        rust_sync.TransparentStopReason.optOutUnfinished,
      );
      expect(updated.transparentPrivate, isTrue);

      // Restored authority clears the stop reason.
      final current = stopped.withFetchedAccountData(
        balance: _balance(
          rust_sync.TransparentBalanceAuthority.current,
          private: true,
        ),
        syncComplete: true,
      );
      expect(current.transparentStop, isNull);
      expect(current.transparentPrivate, isTrue);
    });

    test('an unrelated update keeps the authority', () {
      final state = SyncState(
        transparentAuthority: rust_sync.TransparentBalanceAuthority.lastKnown,
        transparentLastKnownBalance: BigInt.from(9),
      ).copyWith(percentage: 0.5);
      expect(
        state.transparentAuthority,
        rust_sync.TransparentBalanceAuthority.lastKnown,
      );
      expect(state.transparentLastKnownBalance, BigInt.from(9));
    });
  });

  group('transparent recovery errors', () {
    // The library's and Vizor's refusals; the Rust guard test pins both.
    const libraryRefusal =
        'Transparent funds are unavailable: private transparent authority '
        'is required but not available';
    const shieldingRefusal =
        'Transparent recovery is incomplete; transparent funds are '
        'unavailable until it completes';
    // Vizor's shielding refusal for a private wallet while Private queries
    // is off arrives coded; its text decides nothing.
    const optOutUnfinishedRefusal = rust_sync.ApiWalletError(
      code: rust_sync.ApiWalletErrorCode.optOutUnfinished,
      message:
          'Turning off private queries did not finish; turn private queries '
          'off again to use transparent funds',
    );

    test('match the recovery-incomplete copy', () {
      expect(isTransparentRecoveryIncompleteError(libraryRefusal), isTrue);
      expect(isTransparentRecoveryIncompleteError(shieldingRefusal), isTrue);
      expect(
        isTransparentRecoveryIncompleteError('insufficient funds'),
        isFalse,
      );
    });

    test('shielding reports recovery, not insufficient funds', () {
      // Vizor's own refusal is coded, so any wording reports recovery.
      expect(
        friendlyShieldBalanceError(
          testL10n,
          const rust_sync.ApiWalletError(
            code: rust_sync.ApiWalletErrorCode.recoveryIncomplete,
            message: 'reworded',
          ),
        ),
        transparentRecoveryIncompleteMessage(testL10n),
      );
      // The library's refusal still reaches the app as text.
      expect(
        friendlyShieldBalanceError(testL10n, Exception(libraryRefusal)),
        transparentRecoveryIncompleteMessage(testL10n),
      );
    });

    test('coins not checked at the latest block ask for a sync', () {
      expect(
        friendlyShieldBalanceError(
          testL10n,
          const rust_sync.ApiWalletError(
            code: rust_sync.ApiWalletErrorCode.other,
            message:
                'Wallet must sync before shielding: transparent funds are '
                'not checked through the latest block',
          ),
        ),
        testL10n.homeShieldErrorWaitForSync,
      );
    });

    test('an unfinished opt-out never promises recovery', () {
      final copy = friendlyShieldBalanceError(
        testL10n,
        optOutUnfinishedRefusal,
      );
      expect(copy, privateQueriesOptOutUnfinishedMessage(testL10n));
      expect(copy, contains('Turn it off again'));
      expect(copy, isNot(contains('until private recovery completes')));
    });
  });

  group('shield errors raised before Rust', () {
    final ko = lookupAppLocalizations(const Locale('ko'));

    test('are explained in the shown language without an English detail', () {
      for (final (reason, copy) in [
        (ShieldPrecondition.balanceTooSmall, ko.homeShieldErrorTooSmall),
        (
          ShieldPrecondition.secretUnavailable,
          ko.homeShieldErrorSeedUnavailable,
        ),
        (ShieldPrecondition.noActiveAccount, ko.commonNoActiveAccountSentence),
      ]) {
        final error = ShieldPreconditionException(reason);
        expect(friendlyShieldBalanceError(ko, error), copy);
        expect(shieldBalanceErrorDetails(error), isNull);
      }
    });

    test('a stored-locally failure after broadcast is localized', () {
      expect(
        postBroadcastShieldErrorMessage(
          ko,
          Exception('Broadcast succeeded (txid=ab) but local storage failed.'),
        ),
        ko.homeShieldBroadcastNotStored,
      );
      expect(postBroadcastShieldErrorMessage(ko, Exception('timeout')), isNull);
    });
  });
}

rust_sync.WalletBalance _balance(
  rust_sync.TransparentBalanceAuthority authority, {
  BigInt? lastKnown,
  rust_sync.TransparentStopReason? stop,
  bool private = false,
}) {
  return rust_sync.WalletBalance(
    availability: rust_sync.WalletBalanceAvailability.available,
    transparentAuthority: authority,
    transparentPrivate: private,
    transparentStop: stop,
    transparentLastKnown: lastKnown,
    transparent: BigInt.zero,
    sapling: BigInt.zero,
    orchard: BigInt.zero,
    ironwood: BigInt.zero,
    transparentLocked: BigInt.zero,
    saplingLocked: BigInt.zero,
    orchardLocked: BigInt.zero,
    ironwoodLocked: BigInt.zero,
    transparentPending: BigInt.zero,
    saplingPending: BigInt.zero,
    orchardPending: BigInt.zero,
    ironwoodPending: BigInt.zero,
    changePendingConfirmation: BigInt.zero,
    pendingSpendable: const [],
    pendingSpendableTipHeight: 0,
    valuePendingSpendability: BigInt.zero,
    uneconomicValue: BigInt.zero,
    spendable: BigInt.zero,
    locked: BigInt.zero,
    total: BigInt.zero,
  );
}
