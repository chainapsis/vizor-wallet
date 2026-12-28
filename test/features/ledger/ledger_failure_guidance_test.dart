import 'package:flutter/foundation.dart' show TargetPlatform;
import '../../support/test_l10n.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_capability.dart';
import 'package:zcash_wallet/src/features/ledger/ledger_error_codes.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_app_readiness_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_connection_service.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_failure_guidance.dart';
import 'package:zcash_wallet/src/features/ledger/services/ledger_mobile_ble_service.dart';

void main() {
  test(
    'invalid user-address metadata requires a new request, not reconnection',
    () {
      final error = StateError(
        'ledger_user_address: Ledger user address does not contain the paid receiver',
      );
      expect(
        LedgerRequestFailure.fromError(error),
        LedgerRequestFailure.requestRejected,
      );
      final guidance = ledgerFailureGuidance(testL10n, error)!;
      expect(guidance.retryable, isFalse);
      expect(guidance.showDeviceAppPrompt, isFalse);
      expect(guidance.message, testL10n.ledgerFailureMsgRejectedNewRequest);
    },
  );
  test(
    'only a newer signing review Deny loses the user-decision assumption',
    () {
      final denied = StateError('ledger_status_5501: Device declined');
      for (final version in ['3.11.1', '3.11.2']) {
        final error = ledgerSigningError(
          denied,
          appVersion: version,
          reviewing: true,
        );
        expect(error, isA<LedgerReviewRefused>());
        expect(
          LedgerRequestFailure.fromError(error),
          LedgerRequestFailure.other,
        );
        expect(
          ledgerFailureGuidance(testL10n, error)?.message,
          testL10n.ledgerFailureMsgReviewRefused,
        );
        expect(ledgerFailureGuidance(testL10n, error)?.retryable, isTrue);
      }
      for (final version in ['3.9.4', '3.10.0', '3.11.0', null]) {
        expect(
          ledgerSigningError(denied, appVersion: version, reviewing: true),
          same(denied),
        );
      }
      expect(
        ledgerSigningError(denied, appVersion: '3.11.2', reviewing: false),
        same(denied),
      );
      final invalid = StateError('ledger_status_6a80: Invalid data');
      expect(
        ledgerSigningError(invalid, appVersion: '3.11.2', reviewing: true),
        same(invalid),
      );
    },
  );
  test(
    'connection and native failures use localized text, not exception text',
    () {
      expect(
        ledgerFailureGuidance(
          testL10n,
          const LedgerConnectionRequiredException(
            'English log text',
            reason: LedgerConnectionRequiredReason.usb,
          ),
        )?.message,
        testL10n.ledgerConnectionRequiredUsb,
      );
      final wrongApp = ledgerFailureGuidance(
        testL10n,
        const LedgerMobileException(
          LedgerMobileFailure.wrongApp,
          'Native text',
        ),
      );
      expect(wrongApp?.message, testL10n.ledgerFailureMsgOpenZcash);
      expect(wrongApp?.showDeviceAppPrompt, isTrue);
      expect(
        ledgerFailureGuidance(
          testL10n,
          const LedgerMobileException(
            LedgerMobileFailure.unavailable,
            'Dart text',
          ),
        )?.message,
        testL10n.ledgerMobileUnavailable,
      );
      expect(
        ledgerFailureGuidance(
          testL10n,
          const LedgerMobileException(
            LedgerMobileFailure.unavailable,
            'Finish the pairing request on the device',
            platformText: true,
          ),
        )?.message,
        'Finish the pairing request on the device',
      );
    },
  );

  test('an NU7 transaction refused for an older app asks for an update', () {
    final error = StateError(ledgerAppUpdateRequiredError);
    final guidance = ledgerFailureGuidance(testL10n, error);
    expect(
      guidance?.message,
      testL10n.ledgerFailureMsgAppUpdateRequired(kLedgerNu7AppVersion),
    );
    // After the update a retry reads the new version.
    expect(guidance?.retryable, isTrue);
    expect(
      LedgerRequestFailure.fromError(error),
      LedgerRequestFailure.appUpdateRequired,
    );
  });

  test('an NU8 transaction refused for an older app names app 3.12.0', () {
    final error = StateError(ledgerNu8AppUpdateRequiredError);
    final guidance = ledgerFailureGuidance(testL10n, error);
    expect(
      guidance?.message,
      testL10n.ledgerFailureMsgAppUpdateRequired(kLedgerNu8AppVersion),
    );
    expect(guidance?.message, contains('3.12.0'));
    expect(guidance?.retryable, isTrue);
    expect(
      LedgerRequestFailure.fromError(error),
      LedgerRequestFailure.appUpdateRequired,
    );
  });

  test('a transaction keeping Orchard change says why it cannot be signed', () {
    final guidance = ledgerFailureGuidance(
      testL10n,
      StateError(ledgerOrchardChangeUnsupportedError),
    );
    expect(guidance?.message, testL10n.ledgerFailureMsgOrchardChange);
    // The same transaction fails again; the user has to change it.
    expect(guidance?.retryable, isFalse);
  });

  test('a Ledger swapped during a USB request asks for one Ledger', () {
    final guidance = ledgerFailureGuidance(
      testL10n,
      StateError(ledgerAppChangedError),
    );
    expect(guidance?.message, testL10n.ledgerChangedKeepOne);
    expect(guidance?.retryable, isTrue);
  });

  group('LedgerRequestFailure.fromError', () {
    const typed = {
      LedgerMobileFailure.busy: LedgerRequestFailure.busy,
      LedgerMobileFailure.permissionDenied: LedgerRequestFailure.transportLost,
      LedgerMobileFailure.locationDisabled: LedgerRequestFailure.transportLost,
      LedgerMobileFailure.bluetoothOff: LedgerRequestFailure.transportLost,
      LedgerMobileFailure.pairingRejected: LedgerRequestFailure.transportLost,
      LedgerMobileFailure.pairingInvalid: LedgerRequestFailure.transportLost,
      LedgerMobileFailure.disconnected: LedgerRequestFailure.transportLost,
      LedgerMobileFailure.locked: LedgerRequestFailure.deviceLocked,
      LedgerMobileFailure.rejected: LedgerRequestFailure.declined,
      LedgerMobileFailure.wrongApp: LedgerRequestFailure.wrongApp,
      LedgerMobileFailure.cancelled: LedgerRequestFailure.cancelled,
      LedgerMobileFailure.unavailable: LedgerRequestFailure.other,
    };

    test('covers every typed mobile failure', () {
      expect(typed.keys, containsAll(LedgerMobileFailure.values));
    });

    for (final MapEntry(key: failure, value: expected) in typed.entries) {
      test('typed $failure takes precedence over diagnostic text', () {
        expect(
          LedgerRequestFailure.fromError(
            LedgerMobileException(failure, 'ledger_status_6985: rejected'),
          ),
          expected,
        );
      });
    }

    const statuses = {
      'ledger_status_6985: Ledger request was rejected':
          LedgerRequestFailure.declined,
      'ledger_status_5501: Ledger request was rejected on the device':
          LedgerRequestFailure.declined,
      'ledger_status_6a80: Ledger rejected the PCZT data or key path':
          LedgerRequestFailure.requestRejected,
      'ledger_status_6986: Ledger Zcash app returned status 0x6986':
          LedgerRequestFailure.requestRejected,
      'ledger_status_5515: Ledger device is locked':
          LedgerRequestFailure.deviceLocked,
      'ledger_status_5502: Ledger device PIN is not set':
          LedgerRequestFailure.pinNotSet,
      'ledger_status_6e00: Ledger device does not support this command class':
          LedgerRequestFailure.wrongApp,
      'ledger_status_6807: The Zcash app is not installed on this Ledger':
          LedgerRequestFailure.appNotInstalled,
      'ledger_status_b007: Ledger Zcash app is in the wrong state':
          LedgerRequestFailure.appWrongState,
      'ledger_status_6601: Ledger device is busy switching apps':
          LedgerRequestFailure.busy,
      'ledger_status_5223: Ledger Zcash app returned status':
          LedgerRequestFailure.unexpectedStatus,
      'ledger_capacity: Ledger supports at most 32 transparent inputs; found 33':
          LedgerRequestFailure.requestTooLarge,
      'ledger_cancelled: Ledger operation was cancelled. Retry when ready.':
          LedgerRequestFailure.cancelled,
      'ledger_transport: Write Ledger HID packet: device disconnected':
          LedgerRequestFailure.transportLost,
      'ledger_signature_mismatch: Validate Ledger transparent signature 1':
          LedgerRequestFailure.signatureMismatch,
    };
    for (final MapEntry(key: error, value: expected) in statuses.entries) {
      test('${error.split(':').first} is $expected', () {
        expect(LedgerRequestFailure.fromError(StateError(error)), expected);
      });
    }

    test('nested connection and readiness wrappers preserve the cause', () {
      const rejection = LedgerMobileException(
        LedgerMobileFailure.rejected,
        'Device response',
      );
      expect(
        LedgerRequestFailure.fromError(
          const LedgerConnectionRequiredException(
            'Connection failed',
            reason: LedgerConnectionRequiredReason.usb,
            cause: LedgerAppReadinessException(
              LedgerAppReadinessFailure.unavailable,
              'App failed',
              cause: rejection,
            ),
          ),
        ),
        LedgerRequestFailure.declined,
      );
      expect(
        LedgerRequestFailure.fromError(
          const LedgerAppReadinessException(
            LedgerAppReadinessFailure.rejected,
            'Rejected',
            cause: LedgerMobileException(
              LedgerMobileFailure.cancelled,
              'Cancelled locally',
            ),
          ),
        ),
        LedgerRequestFailure.cancelled,
      );
    });

    test('readiness rejection without a cause remains declined', () {
      expect(
        LedgerRequestFailure.fromError(
          const LedgerAppReadinessException(
            LedgerAppReadinessFailure.rejected,
            'Device response',
          ),
        ),
        LedgerRequestFailure.declined,
      );
    });

    // Device decisions always carry a code; wording alone is not evidence.
    for (final message in ['Transaction rejected', 'APDU status 0x6985']) {
      test('uncoded text is not a rejection: $message', () {
        expect(
          LedgerRequestFailure.fromError(StateError(message)),
          LedgerRequestFailure.other,
        );
      });
    }

    test('unknown failures do not invent a rejection', () {
      expect(
        LedgerRequestFailure.fromError(StateError('Device response missing')),
        LedgerRequestFailure.other,
      );
      expect(
        LedgerRequestFailure.fromError(
          const LedgerConnectionRequiredException(
            'Connection failed',
            reason: LedgerConnectionRequiredReason.bluetooth,
          ),
        ),
        LedgerRequestFailure.transportLost,
      );
    });

    test('only a request the device cannot accept is not retryable', () {
      for (final failure in LedgerRequestFailure.values) {
        expect(
          failure.retryable,
          failure != LedgerRequestFailure.requestRejected &&
              failure != LedgerRequestFailure.requestTooLarge,
          reason: '$failure',
        );
      }
    });
  });

  group('ledgerFailureGuidance', () {
    test('0x6a80 is a request that must be rebuilt', () {
      final guidance = ledgerFailureGuidance(
        testL10n,
        StateError(
          'ledger_status_6a80: Ledger rejected the PCZT data or key path',
        ),
      )!;
      expect(guidance.retryable, isFalse);
      expect(guidance.message, testL10n.ledgerFailureMsgRejectedNewRequest);
      expect(guidance.message, contains('Create a new'));
      expect(guidance.showDeviceAppPrompt, isFalse);
      expect(
        LedgerRequestFailure.requestRejected.title(testL10n),
        'Request not accepted',
      );
    });

    test('unparseable requests must be rebuilt, not retried', () {
      for (final code in ['6f01', '6f02', '6b00', '6700']) {
        final error = 'ledger_status_$code: Ledger Zcash app could not parse';
        expect(
          LedgerRequestFailure.fromError(error),
          LedgerRequestFailure.requestRejected,
          reason: code,
        );
        final guidance = ledgerFailureGuidance(testL10n, error)!;
        expect(guidance.retryable, isFalse, reason: code);
        expect(guidance.message, testL10n.ledgerFailureMsgRejectedNewRequest);
      }
    });

    test('running out of device memory asks for a smaller transaction', () {
      final guidance = ledgerFailureGuidance(
        testL10n,
        'ledger_status_6a84: Ledger ran out of memory for this transaction; try a smaller amount',
      )!;
      expect(guidance.retryable, isFalse);
      expect(guidance.message, contains('Try a smaller amount'));
      expect(
        LedgerRequestFailure.fromError(
          'ledger_status_6a84: Ledger ran out of memory',
        ).title(testL10n),
        'Request too large',
      );
    });

    test('a wrong PIN asks the user to unlock the Ledger', () {
      const error = 'ledger_status_63c0: A wrong Ledger PIN was entered';
      expect(
        LedgerRequestFailure.fromError(error),
        LedgerRequestFailure.deviceLocked,
      );
      expect(
        ledgerFailureGuidance(testL10n, error)!.message,
        'Unlock your Ledger, then try again.',
      );
    });

    test('0x6985 stays with the caller as a decline', () {
      const error = 'ledger_status_6985: Ledger request was rejected';
      expect(ledgerFailureGuidance(testL10n, StateError(error)), isNull);
      expect(
        LedgerRequestFailure.fromError(StateError(error)),
        LedgerRequestFailure.declined,
      );
    });

    test('capacity is a non-retryable request rejection', () {
      final guidance = ledgerFailureGuidance(
        testL10n,
        'ledger_capacity: Ledger supports at most 32 transparent inputs; found 33',
      )!;
      expect(guidance.retryable, isFalse);
      expect(guidance.message, contains('Try a smaller amount'));
    });

    test('a status inside a connection failure reaches the guidance', () {
      final guidance = ledgerFailureGuidance(
        testL10n,
        const LedgerConnectionRequiredException(
          'Connect and unlock your Ledger with USB, then try again.',
          reason: LedgerConnectionRequiredReason.usb,
          cause: LedgerAppReadinessException(
            LedgerAppReadinessFailure.rejected,
            'Vizor could not prepare the Ledger Zcash app. Try again.',
            cause: 'ledger_status_6a80: Ledger rejected the PCZT data',
          ),
        ),
      )!;
      expect(guidance.retryable, isFalse);
      expect(guidance.message, testL10n.ledgerFailureMsgRejectedNewRequest);
    });

    test('a connection failure without a device cause keeps its message', () {
      final guidance = ledgerFailureGuidance(
        testL10n,
        const LedgerConnectionRequiredException(
          'Connect and unlock your Ledger with USB, then try again.',
          reason: LedgerConnectionRequiredReason.usb,
          cause: 'ledger_transport: No Ledger device found',
        ),
      )!;
      expect(
        guidance.message,
        'Connect and unlock your Ledger with USB, then try again.',
      );
      expect(guidance.retryable, isTrue);
    });

    test('only a wrong running app shows the open-app prompt', () {
      for (final error in [
        'ledger_status_6e00: Ledger device does not support this command class',
        'ledger_status_6d00: The running Ledger app does not support this command',
      ]) {
        expect(
          LedgerRequestFailure.fromError(error),
          LedgerRequestFailure.wrongApp,
          reason: error,
        );
        expect(
          ledgerFailureGuidance(testL10n, error)!.showDeviceAppPrompt,
          isTrue,
          reason: error,
        );
      }
      const notInstalled =
          'ledger_status_6807: The Zcash app is not installed on this Ledger';
      final installGuidance = ledgerFailureGuidance(testL10n, notInstalled)!;
      expect(
        installGuidance.message,
        LedgerRequestFailure.appNotInstalled.message(testL10n),
      );
      expect(installGuidance.showDeviceAppPrompt, isFalse);
      final updateGuidance = ledgerFailureGuidance(
        testL10n,
        const LedgerAppReadinessException(
          LedgerAppReadinessFailure.unsupportedVersion,
          'Update the Ledger Zcash app to version 3.9.3 or newer.',
        ),
      )!;
      expect(updateGuidance.showDeviceAppPrompt, isFalse);
      expect(
        ledgerFailureGuidance(
          testL10n,
          const LedgerAppReadinessException(
            LedgerAppReadinessFailure.unsupportedVersion,
            'Update the Ledger Zcash app to version 3.9.3 or newer.',
          ),
        )!.message,
        'Update the Ledger Zcash app to version 3.9.3 or newer.',
      );
      expect(
        LedgerRequestFailure.appUpdateRequired.message(testL10n),
        'Update the Zcash app to 3.9.3 or newer.',
      );
    });

    test('status codes map to their own guidance, not to rejection copy', () {
      final expected = {
        'ledger_status_6986: Ledger Zcash app returned status 0x6986':
            testL10n.ledgerFailureMsgRejectedNewRequest,
        'ledger_status_b007: Ledger Zcash app is in the wrong state; close and reopen the app':
            'Close and reopen the Zcash app.',
        'ledger_status_6601: Ledger device is busy switching apps; retry shortly':
            'Your Ledger is busy. Try again in a moment.',
        'ledger_status_6901: Ledger display is busy starting a review; retry shortly':
            'Your Ledger is busy. Try again in a moment.',
        'ledger_status_6807: The Zcash app is not installed on this Ledger':
            'Install the Zcash app with Ledger Wallet.',
        'ledger_status_5502: Ledger device PIN is not set':
            'Set up a PIN on your Ledger, then try again.',
        'ledger_status_5515: Ledger device is locked; unlock it and reopen the Zcash app':
            'Unlock your Ledger, then try again.',
      };
      for (final MapEntry(key: error, value: message) in expected.entries) {
        expect(
          ledgerFailureGuidance(testL10n, error)!.message,
          message,
          reason: error,
        );
        expect(message, isNot(contains('rejected')));
      }
      // Surfaces word these themselves.
      for (final error in [
        'ledger_status_6985: Ledger request was rejected or the PCZT was not finalized',
        'ledger_status_5501: Ledger request was rejected on the device',
        'ledger_cancelled: Ledger operation was cancelled. Retry when ready.',
        'ledger_transport: No Ledger device found',
        '0x6985',
        'network unavailable',
      ]) {
        expect(ledgerFailureGuidance(testL10n, error), isNull, reason: error);
      }
    });

    test('device internal failures request an app restart with their code', () {
      for (final code in ['5223', '6f00', '6f03', '6faa', '6400']) {
        final error = 'ledger_status_$code: Ledger Zcash app returned status';
        final guidance = ledgerFailureGuidance(testL10n, error)!;
        expect(guidance.retryable, isTrue);
        expect(
          guidance.message,
          allOf(
            contains('Reopen the Zcash app'),
            contains('(0x$code)'),
            isNot(contains('rejected')),
          ),
        );
      }
    });

    test('signatures from a different Ledger name the account mismatch', () {
      for (final error in [
        'ledger_signature_mismatch: Apply Orchard signature at action 0: InvalidSpendAuthSignature',
        'ledger_signature_mismatch: Validate Ledger transparent signature 1: InvalidSignature',
      ]) {
        final guidance = ledgerFailureGuidance(testL10n, error)!;
        expect(guidance.message, 'Connect the Ledger that holds this account.');
        expect(guidance.retryable, isTrue);
      }
      // Only the Rust prefix identifies a mismatch.
      expect(
        ledgerFailureGuidance(
          testL10n,
          'Apply Orchard signature at action 0: InvalidSpendAuthSignature',
        ),
        isNull,
      );
    });

    test('an unsupported transaction format is not a smaller transfer', () {
      const derivation =
          'Ledger supports at most 1 BIP32 derivation per transparent output';
      final guidance = ledgerFailureGuidance(testL10n, derivation)!;
      expect(guidance.retryable, isFalse);
      expect(guidance.message, isNot(contains('smaller amount')));
      expect(guidance.message, contains('Create a new'));
    });

    test(
      'capacity guidance follows the real action, not a generic amount edit',
      () {
        const error =
            'ledger_capacity: Ledger supports at most 32 transparent inputs; found 33';
        final messages = {
          for (final kind in LedgerRequestKind.values)
            kind: ledgerFailureGuidance(
              testL10n,
              error,
              requestKind: kind,
            )!.message,
        };
        expect(
          messages[LedgerRequestKind.send],
          contains('Try a smaller amount'),
        );
        expect(
          messages[LedgerRequestKind.swap],
          'Start a new swap with a smaller amount. This one is discarded.',
        );
        expect(
          messages[LedgerRequestKind.payment],
          allOf(
            contains('Start a new payment'),
            contains('Don’t send a smaller amount'),
          ),
        );
        expect(
          messages[LedgerRequestKind.shield],
          contains('Nothing was shielded'),
        );
        expect(
          messages[LedgerRequestKind.migration],
          'This migration transaction is too large for your Ledger to sign.',
        );
        expect(
          messages[LedgerRequestKind.voting],
          'This vote is too large for your Ledger to sign.',
        );
        expect(
          messages[LedgerRequestKind.giftCard],
          contains('Create a gift card with a smaller amount'),
        );
      },
    );

    test('host-rejected copy follows the request that was refused', () {
      const error =
          'ledger_status_6a80: Ledger rejected the PCZT data or key path';
      for (final kind in [
        LedgerRequestKind.voting,
        LedgerRequestKind.giftCard,
        LedgerRequestKind.viewingKey,
      ]) {
        final message = ledgerFailureGuidance(
          testL10n,
          error,
          requestKind: kind,
        )!.message;
        expect(
          message,
          isNot(testL10n.ledgerFailureMsgRejectedNewRequest),
          reason: '$kind',
        );
        expect(message, isNot(contains('rejected')), reason: '$kind');
      }
      expect(
        ledgerFailureGuidance(
          testL10n,
          error,
          requestKind: LedgerRequestKind.giftCard,
        )!.message,
        contains('Create a new gift card'),
      );
    });

    test('typed mobile failures keep their recovery flags', () {
      expect(
        ledgerFailureGuidance(
          testL10n,
          const LedgerMobileException(LedgerMobileFailure.bluetoothOff, 'off'),
        )!.bluetoothRecovery,
        isTrue,
      );
      final invalid = ledgerFailureGuidance(
        testL10n,
        const LedgerMobileException(
          LedgerMobileFailure.pairingInvalid,
          'invalid',
        ),
      )!;
      expect(invalid.pairingInvalid, isTrue);
      expect(invalid.pairingRecovery, isTrue);
      expect(
        ledgerFailureGuidance(
          testL10n,
          const LedgerMobileException(LedgerMobileFailure.wrongApp, 'Open'),
        )!.showDeviceAppPrompt,
        isTrue,
      );
    });
  });

  test('USB transport failures are told apart', () {
    const app = 'Open the Zcash app.';
    String? usb(
      String error, {
      TargetPlatform platform = TargetPlatform.macOS,
    }) => ledgerUsbErrorMessage(
      testL10n,
      error,
      appInstruction: app,
      platform: platform,
    );

    expect(
      usb('No Ledger device found. Connect and unlock the Nano S+.'),
      startsWith('Connect and unlock your Ledger.'),
    );
    expect(
      usb(
        "Open Ledger HID device: hidapi error: Failed to open a device with path '/dev/hidraw3': Permission denied",
        platform: TargetPlatform.linux,
      ),
      contains('udev'),
    );
    expect(
      usb(
        'Open Ledger HID device: hidapi error: Access is denied.',
        platform: TargetPlatform.windows,
      ),
      allOf(contains('USB device permissions'), isNot(contains('udev'))),
    );
    expect(
      usb(
        'Open Ledger HID device: hidapi error: exclusive access and device already open',
      ),
      contains('could not open it'),
    );
    expect(
      usb('Read Ledger HID packet: hidapi error: device disconnected'),
      contains('interrupted'),
    );
    expect(
      usb('ledger_transport: Write Ledger HID packet: device disconnected'),
      contains('interrupted'),
    );
    expect(usb('Proposal not found (expired or already consumed)'), isNull);
    expect(usb('User rejected approval (0x6985)'), isNull);
    expect(usb('connection reset by peer'), isNull);
  });
}
