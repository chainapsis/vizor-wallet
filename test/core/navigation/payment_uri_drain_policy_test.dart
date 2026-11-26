import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/navigation/payment_uri_drain_policy.dart';
import 'package:zcash_wallet/src/core/zcash/zip321_payment_request.dart';
import '../../support/test_l10n.dart';

/// Calls [decidePaymentUriDrain] with the "healthy, unlocked, on /home, link
/// just arrived" baseline so each test only states the row it exercises.
PaymentUriDrainDecision decide({
  bool hasParkedPrefill = true,
  Duration? parkedFor = Duration.zero,
  bool hasBlockingFailure = false,
  bool walletIsLoading = false,
  bool walletHasError = false,
  bool hasWallet = true,
  bool isUnlocked = true,
  String matchedLocation = '/home',
  bool iosRecoveryBiometricsPending = false,
  bool hasBusySurface = false,
  bool hasActiveSendProposal = false,
  bool sendIsInFlight = false,
  bool sendGatedByMigration = false,
}) => decidePaymentUriDrain(
  hasParkedPrefill: hasParkedPrefill,
  parkedFor: parkedFor,
  hasBlockingFailure: hasBlockingFailure,
  walletIsLoading: walletIsLoading,
  walletHasError: walletHasError,
  hasWallet: hasWallet,
  isUnlocked: isUnlocked,
  matchedLocation: matchedLocation,
  iosRecoveryBiometricsPending: iosRecoveryBiometricsPending,
  hasBusySurface: hasBusySurface,
  hasActiveSendProposal: hasActiveSendProposal,
  sendIsInFlight: sendIsInFlight,
  sendGatedByMigration: sendGatedByMigration,
);

void main() {
  test('keeps a parked request until iOS recovery biometrics are complete', () {
    expect(
      decide(
        matchedLocation: '/onboarding/biometrics',
        iosRecoveryBiometricsPending: true,
      ).action,
      PaymentUriDrainAction.wait,
    );
    expect(
      decide(matchedLocation: '/onboarding/biometrics').action,
      PaymentUriDrainAction.dropWithMessage,
    );
    expect(decide().action, PaymentUriDrainAction.deliver);
  });

  group('nothing to deliver', () {
    test('waits when no prefill is parked', () {
      expect(
        decide(hasParkedPrefill: false, parkedFor: null).action,
        PaymentUriDrainAction.wait,
      );
    });
  });

  group('stale prefill', () {
    test('drops a prefill parked longer than the TTL, and says so', () {
      final decision = decide(
        parkedFor: kPaymentUriParkTtl + const Duration(seconds: 1),
      );
      expect(decision.action, PaymentUriDrainAction.dropWithMessage);
      expect(decision.notice, PaymentUriNotice.expired);
    });

    test('the expired notice says the link can just be opened again', () {
      expect(
        PaymentUriNotice.expired.text(testL10n),
        'That request link timed out. Open it again to pay.',
      );
    });

    test('delivers a prefill parked for exactly the TTL', () {
      expect(
        decide(parkedFor: kPaymentUriParkTtl).action,
        PaymentUriDrainAction.deliver,
      );
    });

    test('age outranks every other row, including a busy surface', () {
      final decision = decide(
        parkedFor: kPaymentUriParkTtl + const Duration(minutes: 1),
        hasBusySurface: true,
        hasWallet: false,
        isUnlocked: false,
      );
      expect(decision.action, PaymentUriDrainAction.dropWithMessage);
      expect(decision.notice, PaymentUriNotice.expired);
    });

    test('no drop is silent any more', () {
      // Every drop the policy can decide carries a message. The TTL row was
      // the last one that did not, and it is the one following a deliberate
      // user action, so a silent drop there was the worst place for it.
      for (final decision in [
        decide(parkedFor: kPaymentUriParkTtl + const Duration(seconds: 1)),
        decide(hasBlockingFailure: true),
        decide(walletHasError: true),
        decide(matchedLocation: '/welcome', hasWallet: false),
        decide(matchedLocation: '/import'),
        decide(sendGatedByMigration: true),
        decide(hasWallet: false),
      ]) {
        expect(decision.notice, isNotNull, reason: '$decision');
      }
    });
  });

  group('the wallet cannot be opened', () {
    test('a blocking bootstrap failure drops with the unavailable message', () {
      final decision = decide(hasBlockingFailure: true);
      expect(decision.action, PaymentUriDrainAction.dropWithMessage);
      expect(decision.notice, PaymentUriNotice.unavailable);
    });

    test('a wallet load error drops with the unavailable message', () {
      final decision = decide(walletHasError: true);
      expect(decision.action, PaymentUriDrainAction.dropWithMessage);
      expect(decision.notice, PaymentUriNotice.unavailable);
    });

    test('waits while wallet existence is still unknown', () {
      expect(decide(walletIsLoading: true).action, PaymentUriDrainAction.wait);
    });
  });

  group('setup flows', () {
    test('drops on every onboarding location with the onboarding message', () {
      for (final location in [
        '/add-account',
        '/onboarding/create',
        '/import/seed',
        '/gift',
        '/gift/set-password',
        '/gift/customise',
        '/setup/backup',
        '/setup/education/intro',
        '/setup/education/address-types',
        '/setup/education/things-to-know',
      ]) {
        final decision = decide(matchedLocation: location);
        expect(
          decision.action,
          PaymentUriDrainAction.dropWithMessage,
          reason: location,
        );
        expect(decision.notice, PaymentUriNotice.onboarding, reason: location);
      }
    });

    test('/welcome with no wallet gets the plainer no-wallet wording', () {
      final decision = decide(matchedLocation: '/welcome', hasWallet: false);
      expect(decision.action, PaymentUriDrainAction.dropWithMessage);
      expect(decision.notice, PaymentUriNotice.noWallet);
    });

    test('/welcome with a wallet gets the onboarding wording', () {
      expect(
        decide(matchedLocation: '/welcome').notice,
        PaymentUriNotice.onboarding,
      );
    });
  });

  group('busy surface', () {
    test('waits rather than dropping while a signing session is up', () {
      final decision = decide(hasBusySurface: true);
      expect(decision.action, PaymentUriDrainAction.wait);
      expect(decision.notice, PaymentUriNotice.busy);
    });

    test('presents once the hold is given back', () {
      expect(
        decide(hasBusySurface: false).action,
        PaymentUriDrainAction.deliver,
      );
    });

    test('waiting outranks the migration gate and the wallet rows', () {
      expect(
        decide(
          hasBusySurface: true,
          sendGatedByMigration: true,
          hasWallet: false,
        ).action,
        PaymentUriDrainAction.wait,
      );
    });

    test('onboarding still outranks a busy surface', () {
      expect(
        decide(matchedLocation: '/import/seed', hasBusySurface: true).action,
        PaymentUriDrainAction.dropWithMessage,
      );
    });
  });

  group('an existing send proposal', () {
    test('waits until the review owner releases its selected inputs', () {
      expect(
        decide(
          matchedLocation: '/send/review',
          hasActiveSendProposal: true,
        ).action,
        PaymentUriDrainAction.wait,
      );
    });

    test('the route alone does not block a mobile draft with no proposal', () {
      expect(
        decide(matchedLocation: '/send/review').action,
        PaymentUriDrainAction.deliver,
      );
    });
  });

  // The card's Review and Edit both `go(...)`, which unmounts the status
  // screen; `runSendBroadcast` then discards the outcome at its
  // post-`executeProposal` checkpoint, so the transaction is on the network
  // with no txid and no receipt for the user. The link waits instead.
  group('a send mid-broadcast', () {
    test('waits while the broadcast is still running on /send/status', () {
      final decision = decide(
        matchedLocation: '/send/status',
        sendIsInFlight: true,
      );
      expect(decision.action, PaymentUriDrainAction.wait);
      expect(decision.notice, PaymentUriNotice.busy);
    });

    test('presents once the receipt is on screen', () {
      expect(
        decide(matchedLocation: '/send/status', sendIsInFlight: false).action,
        PaymentUriDrainAction.deliver,
      );
    });

    test('the flag alone holds nothing off the receipt route', () {
      // `sendStatusTerminalProvider` also reads false when no send has ever
      // run, so the flag is only meaningful paired with the location. Without
      // the pairing every link in a fresh session would park forever.
      for (final location in ['/home', '/send', '/send/review', '/swap']) {
        expect(
          decide(matchedLocation: location, sendIsInFlight: true).action,
          PaymentUriDrainAction.deliver,
          reason: location,
        );
      }
    });

    test('the TTL still outranks it, so the wait is bounded', () {
      final decision = decide(
        matchedLocation: '/send/status',
        sendIsInFlight: true,
        parkedFor: kPaymentUriParkTtl + const Duration(seconds: 1),
      );
      expect(decision.action, PaymentUriDrainAction.dropWithMessage);
      expect(decision.notice, PaymentUriNotice.expired);
    });

    test('waiting outranks the migration gate and the wallet rows', () {
      expect(
        decide(
          matchedLocation: '/send/status',
          sendIsInFlight: true,
          sendGatedByMigration: true,
          hasWallet: false,
          isUnlocked: false,
        ).action,
        PaymentUriDrainAction.wait,
      );
    });

    test('isSendStatusLocation matches the route both shells register', () {
      expect(isSendStatusLocation('/send/status'), isTrue);
      expect(isSendStatusLocation('/send/review'), isFalse);
      expect(isSendStatusLocation('/send'), isFalse);
    });
  });

  group('migration send gate', () {
    test('drops with the migration message', () {
      final decision = decide(sendGatedByMigration: true);
      expect(decision.action, PaymentUriDrainAction.dropWithMessage);
      expect(decision.notice, PaymentUriNotice.migrationSendGate);
    });

    test('is not read until the wallet is unlocked and past /unlock', () {
      // The gate cannot be trusted before that point: lock resets the sync
      // state, so its `ironwoodBalance <= 0` half is unconditionally true
      // while locked, and the Home CTA cache keeps answering `resume` across
      // the gap (measured in `payment_uri_migration_gate_test.dart`). The
      // link stays parked and `claimParkedPaymentUriAfterUnlock` runs this
      // same table once the wallet is open.
      expect(
        decide(sendGatedByMigration: true, isUnlocked: false).action,
        PaymentUriDrainAction.routeToUnlock,
      );
      expect(
        decide(
          sendGatedByMigration: true,
          isUnlocked: false,
          matchedLocation: '/unlock',
        ).action,
        PaymentUriDrainAction.wait,
      );
      expect(
        decide(sendGatedByMigration: true, matchedLocation: '/unlock').action,
        PaymentUriDrainAction.wait,
        reason: 'the unlock screen owns the handoff on its own route',
      );
    });

    test('the no-wallet row still outranks it', () {
      // The gate needs an active account to mean anything, so a wallet-less
      // app must not answer a link with the migration sentence.
      final decision = decide(sendGatedByMigration: true, hasWallet: false);
      expect(decision.action, PaymentUriDrainAction.routeToWelcome);
      expect(decision.notice, PaymentUriNotice.noWallet);
    });
  });

  group('no wallet', () {
    test('routes to /welcome with the no-wallet message', () {
      final decision = decide(hasWallet: false);
      expect(decision.action, PaymentUriDrainAction.routeToWelcome);
      expect(decision.notice, PaymentUriNotice.noWallet);
    });
  });

  group('locked wallet', () {
    test('routes to /unlock and keeps the prefill parked', () {
      final decision = decide(isUnlocked: false);
      expect(decision.action, PaymentUriDrainAction.routeToUnlock);
      expect(decision.notice, isNull);
    });

    test('waits on the unlock and reset flows instead of navigating', () {
      for (final location in ['/unlock', '/lost-password']) {
        expect(
          decide(isUnlocked: false, matchedLocation: location).action,
          PaymentUriDrainAction.wait,
          reason: location,
        );
      }
    });

    test('waits on /unlock after unlocking: the unlock screen presents', () {
      expect(
        decide(matchedLocation: '/unlock').action,
        PaymentUriDrainAction.wait,
      );
    });
  });

  group('no route blocks the card any more', () {
    test('presents over every surface that used to be blocked', () {
      for (final location in [
        // The send flow itself, mid-compose and mid-review.
        '/send',
        '/send/review',
        '/send/status',
        '/send/amount',
        // Swap and pay review.
        '/swap/review',
        '/pay/review',
        // The working migration screens.
        '/migration/prepare',
        '/migration/private/status',
        // Voting review and the uninstall flow.
        '/voting/poll/round-1/review',
        '/settings/uninstall',
        // A swap activity detail signing a ZEC deposit.
        '/activity/swap/swap-1',
      ]) {
        expect(
          decide(matchedLocation: location).action,
          PaymentUriDrainAction.deliver,
          reason: location,
        );
      }
    });
  });

  // These four sentences are the whole of what a user is told when a `zcash:`
  // link does not arrive. Each names what happened to the link and what to do
  // about it, so the text is pinned here rather than left to drift.
  group('notice copy', () {
    test('the unavailable notice states the recovery, not the cause', () {
      expect(
        PaymentUriNotice.unavailable.text(testL10n),
        "Vizor couldn't open this request link. "
        'Open it again once your wallet has loaded.',
      );
    });

    test('the replaced notice says how to get the earlier link back', () {
      expect(
        PaymentUriNotice.replaced.text(testL10n),
        'Only the newest request link was kept. Open the earlier one again to '
        'pay it.',
      );
    });

    test('the migration notice names the migration the user is in', () {
      expect(
        PaymentUriNotice.migrationSendGate.text(testL10n),
        'Finish your Ironwood migration before opening request links.',
      );
    });
  });

  // A refused `zcash:` link gets one of two sentences, never the parser's own
  // spec wording: that text is written for us, and it echoes fragments of the
  // link's own string back at the payer.
  group('rejection buckets', () {
    test('a request Vizor cannot answer yet reads as unsupported', () {
      expect(
        paymentUriRejectionNotice(
          const Zip321UnsupportedRequestException(
            'Multiple-recipient ZIP-321 requests are parsed but not supported '
            'yet.',
          ),
        ),
        PaymentUriNotice.unsupported,
      );
    });

    test('every real unsupported reason lands in the unsupported bucket', () {
      for (final raw in [
        // Multiple recipients.
        'zcash:?address=u1first&amount=0.5&address.1=u1second&amount.1=0.25',
        // A binary memo (0xFF is not valid UTF-8).
        'zcash:u1recipient?amount=0.5&memo=_w',
        // A custom asset.
        'zcash:u1recipient?req-asset=abcd',
      ]) {
        final request = Zip321PaymentRequest.parse(raw);
        expect(request.isSupported, isFalse, reason: raw);
        expect(
          paymentUriRejectionNotice(
            Zip321UnsupportedRequestException(request.unsupportedReason!),
          ),
          PaymentUriNotice.unsupported,
          reason: raw,
        );
      }
    });

    test('a parse failure reads as an invalid link, whatever the reason', () {
      for (final raw in [
        'zcash://u1recipient',
        'zcash:u1recipient?amount=not-a-number',
        'zcash:u1recipient?memo=%zz',
        'zcash:u1recipient?req-unknown=1',
        'zcash:u1recipient?amount=1&amount=2',
        'https://example.com/pay',
        '',
      ]) {
        final error = _parseError(raw);
        expect(error, isA<Zip321ParseException>(), reason: raw);
        expect(
          paymentUriRejectionNotice(error),
          PaymentUriNotice.malformed,
          reason: raw,
        );
      }
    });

    test('the two sentences never leak the parser wording', () {
      for (final message in [
        PaymentUriNotice.unsupported.text(testL10n),
        PaymentUriNotice.malformed.text(testL10n),
      ]) {
        expect(message, isNot(contains('ZIP-321')));
      }
    });
  });
}

/// The exception [Zip321PaymentRequest.parse] throws for [raw].
Object _parseError(String raw) {
  try {
    Zip321PaymentRequest.parse(raw);
  } catch (e) {
    return e;
  }
  fail('expected a parse failure for: $raw');
}
