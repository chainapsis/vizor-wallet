import 'package:characters/characters.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/core/zcash/network_upgrade_hold.dart';
import 'package:zcash_wallet/src/core/zcash/transparent_ledger_errors.dart';
import 'package:zcash_wallet/src/features/send/services/send_flow.dart';
import 'package:zcash_wallet/src/rust/api/sync.dart' as rust_sync;
import '../../support/test_l10n.dart';

void main() {
  test('late vault shortfalls identify the Post-quantum balance', () {
    expect(
      friendlyProposeSendError(
        testL10n,
        'Not enough funds',
        privacyModeEnabled: false,
        fromVault: true,
      ),
      testL10n.sendQuantumSafeInsufficient,
    );
    expect(
      friendlyBroadcastError(testL10n, 'InsufficientFunds', fromVault: true),
      testL10n.sendQuantumSafeInsufficient,
    );
  });
  group('friendlyProposeSendError', () {
    test('key provisioning explains how to reach the Ledger', () {
      for (final entry in {
        'ledger_status_5515: locked': testL10n.ledgerFailureMsgUnlock,
        'ledger_transport: disconnected':
            testL10n.ledgerFailureMsgReconnectUnlock,
        'ledger_status_6e00: wrong app': testL10n.ledgerFailureMsgOpenZcash,
      }.entries) {
        expect(ledgerPreparationError(testL10n, entry.key), entry.value);
        expect(
          friendlyProposeSendError(
            testL10n,
            entry.key,
            privacyModeEnabled: false,
          ),
          entry.value,
        );
      }
      expect(ledgerPreparationError(testL10n, 'grpc connect failed'), isNull);
    });

    test(
      'a stale PQ index explains the sync wait before review and signing',
      () {
        for (final raw in [
          'Sync Quantum-Safe funds before sending',
          'Quantum-Safe node and indexed wallet tips differ',
          'chain changed during discovery',
        ]) {
          expect(
            friendlyProposeSendError(testL10n, raw, privacyModeEnabled: false),
            testL10n.sendErrorSyncFinishing,
          );
          expect(
            friendlyBroadcastError(testL10n, raw),
            testL10n.sendErrorSyncFinishing,
          );
        }
      },
    );

    test('uses donation copy for an unknown donation proposal failure', () {
      expect(
        friendlyProposeSendError(
          testL10n,
          'proposal failed',
          flowKind: SendFlowKind.donation,
          privacyModeEnabled: false,
        ),
        'Donation failed. Try again.',
      );
      expect(
        friendlyProposeSendError(
          testL10n,
          'proposal failed',
          privacyModeEnabled: false,
        ),
        'Send failed. Try again.',
      );
    });

    test('preserves actionable proposal errors in the donation flow', () {
      for (final raw in [
        'InsufficientFunds',
        'Wallet must sync',
        'grpc connect failed',
        'proposal not found',
      ]) {
        expect(
          friendlyProposeSendError(
            testL10n,
            raw,
            flowKind: SendFlowKind.donation,
            privacyModeEnabled: false,
          ),
          friendlyProposeSendError(testL10n, raw, privacyModeEnabled: false),
        );
      }
    });

    test('names the hardware wallet limit and masks what fits when hidden', () {
      final error = rust_sync.ApiWalletError(
        code: rust_sync.ApiWalletErrorCode.quantumSafeSignerLimit,
        message: 'Your Keystone can sign up to 8 coins in one payment.',
        signerLimit: rust_sync.ApiSignerLimit(
          device: 'Keystone',
          coins: 8,
          needed: 9,
          sendableZatoshi: BigInt.from(79578000),
        ),
      );
      expect(
        friendlyProposeSendError(testL10n, error, privacyModeEnabled: false),
        'Your Keystone can sign up to 8 coins in one payment. This one needs '
        '9. You can send up to 0.79578 ZEC now.',
      );
      expect(
        friendlyProposeSendError(testL10n, error, privacyModeEnabled: true),
        'Your Keystone can sign up to 8 coins in one payment. This one needs '
        '9. You can send up to •••••• ZEC now.',
      );
    });

    test("maps Rust's own no-tip wording onto the sync message", () {
      expect(
        friendlyProposeSendError(
          testL10n,
          'Propose failed: Wallet must sync before sending max',
          privacyModeEnabled: false,
        ),
        'Finishing wallet sync. Try again shortly.',
      );
    });

    test('asks for a newer build when the wallet policy is stricter', () {
      expect(
        friendlyProposeSendError(
          testL10n,
          'Propose failed: Transparent ledger mode Some(Public) is weaker '
          "than the wallet's applied policy PrivateRequired; this build "
          "cannot operate on this wallet's transparent funds",
          privacyModeEnabled: false,
        ),
        transparentLedgerNeedsNewerBuildMessage(testL10n),
      );
    });

    test('asks for a Ledger app update when shielding is unsupported', () {
      expect(
        friendlyBroadcastError(
          testL10n,
          'ledger_shielding_unsupported: unknown instruction',
        ),
        testL10n.sendQuantumSafeLedgerUpdate,
      );
    });

    test('explains the hold right before a network upgrade', () {
      const raw =
          "Propose failed: Transactions can't be sent this close to the "
          'network upgrade. Try again after it activates.';
      expect(
        friendlyProposeSendError(testL10n, raw, privacyModeEnabled: false),
        networkUpgradeHoldText(testL10n),
      );
      expect(
        friendlyBroadcastError(testL10n, raw),
        networkUpgradeHoldText(testL10n),
      );
      expect(
        paymentRequestCheckIssueFor(raw).text(testL10n),
        networkUpgradeHoldText(testL10n),
      );
    });

    test('reports incomplete private recovery, not insufficient funds', () {
      expect(
        friendlyProposeSendError(
          testL10n,
          'Propose failed: Transparent funds are unavailable: private '
          'transparent authority is required but not available',
          privacyModeEnabled: false,
        ),
        transparentRecoveryIncompleteMessage(testL10n),
      );
    });
  });

  group('paymentRequestCheckIssueFor', () {
    test('names the network when the check could not reach it', () {
      expect(
        paymentRequestCheckIssueFor(
          'grpc connect failed: dns error',
        ).text(testL10n),
        "Couldn't reach the network — check your connection and try again",
      );
    });

    test('never claims a send happened for an unknown failure', () {
      final copy = paymentRequestCheckIssueFor('something odd').text(testL10n);
      expect(
        copy,
        "Couldn't check this request — try again or edit the details",
      );
      expect(copy.toLowerCase(), isNot(contains('send failed')));
    });
  });

  group('sanitisePaymentRequestLabel', () {
    test('drops characters that can restyle the review screen', () {
      // U+202E is not whitespace, so the collapse alone left an unterminated
      // right-to-left override running through the "Requested by" row on the
      // surface whose whole job is stating what the user is consenting to.
      final label = sanitisePaymentRequestLabel('Alice\u202Egnidnep');

      expect(label, 'Alicegnidnep');
      expect(label, isNot(contains('\u202E')));
    });

    test('an invisible-only label is nothing to show', () {
      expect(sanitisePaymentRequestLabel('\u202E\u200F '), isNull);
    });

    test('still collapses whitespace and clamps the length', () {
      expect(sanitisePaymentRequestLabel('  Coffee\n shop  '), 'Coffee shop');
      final long = sanitisePaymentRequestLabel('a' * 100)!;
      expect(long.length, kPaymentRequestLabelMaxLength);
      expect(long.endsWith('…'), isTrue);
    });

    test('never splits a surrogate pair at the clamp boundary', () {
      // 100 astral-plane code points is 200 UTF-16 code units, so a
      // `substring` clamp lands mid-pair and leaves an unpaired surrogate
      // rendering as U+FFFD in the "Requested by" row.
      const emoji = '\u{1F600}';
      final clamped = sanitisePaymentRequestLabel(emoji * 100)!;

      expect(clamped.endsWith('…'), isTrue);
      expect(clamped.characters.length, kPaymentRequestLabelMaxLength);
      expect(clamped, '${emoji * (kPaymentRequestLabelMaxLength - 1)}…');
      expect(
        clamped.runes.any((rune) => rune >= 0xD800 && rune <= 0xDFFF),
        isFalse,
      );
    });

    test('strips the control characters a memo may not carry either', () {
      // The same rule `stripUnsupportedZip321MemoText` applies to a memo: C0
      // and C1 controls out, tab/LF/CR left for the whitespace collapse to
      // fold. A label is rendered text like any other, and these are exactly
      // the code points that let a link's own string reorder or truncate the
      // row it sits in.
      expect(
        sanitisePaymentRequestLabel('Cof\u0000fee\u0007 shop\u009B'),
        'Coffee shop',
      );
      expect(sanitisePaymentRequestLabel('Coffee\tshop'), 'Coffee shop');
    });

    test('nothing to show reads as nothing, not as an empty name', () {
      // Null renders no requester row at all. An empty string would render
      // the row with nothing in it, which is worse than not naming a
      // requester the link never named.
      expect(sanitisePaymentRequestLabel(null), isNull);
      expect(sanitisePaymentRequestLabel(''), isNull);
      expect(sanitisePaymentRequestLabel('   \n  '), isNull);
    });

    test('one grapheme past the limit is the first one clamped', () {
      final justOver = 'a' * (kPaymentRequestLabelMaxLength + 1);
      final clamped = sanitisePaymentRequestLabel(justOver)!;

      expect(clamped.characters.length, kPaymentRequestLabelMaxLength);
      expect(clamped, '${'a' * (kPaymentRequestLabelMaxLength - 1)}…');
    });

    test('counts a label the way the payer reads it', () {
      // Exactly at the limit in grapheme clusters, twice it in code units:
      // nothing to clamp, so nothing is cut and no ellipsis is invented.
      const emoji = '\u{1F600}';
      final atLimit = emoji * kPaymentRequestLabelMaxLength;

      expect(sanitisePaymentRequestLabel(atLimit), atLimit);
    });
  });
}
