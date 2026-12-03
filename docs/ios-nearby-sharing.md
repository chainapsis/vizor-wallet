# iOS AirDrop proximity sharing

Vizor offers the current receiving address or confirmed ZEC request through
UIKit `activityItemsConfiguration` on iOS 17 and later. This is system content
sharing, not Nearby Interaction ranging: there is no app-owned BLE/UWB scan,
peer list, distance measurement, background mode, or automatic payment.

The Settings switch defaults off. Its description discloses AirDrop identity
sharing and other system sharing interfaces, including Siri. `.share` removes
the copy interaction; it does not make the configuration AirDrop-exclusive.
Other platforms and older iOS versions retain existing sharing behavior.

## Content and lifetime

- Home and the Activity list offer the active account's existing shielded address.
- Receive offers the address selected on that screen.
- Request ZEC offers only the confirmed result, never a half-written draft.
- Other routes, route transitions, popups, payment cards, privacy locks and
  protected operations suppress the offer. Checks include enclosing Navigators.
- Account/network changes, backgrounding and disabling sharing revoke the old
  item provider. Old async address results cannot become a new account's offer.
- Temporary foreground inactivity is allowed because the system's sharing UI
  may cause it. Background and device-lock signals revoke natively as well.
- An item provider rechecks its generation before materializing bytes. Once iOS
  has obtained the bytes, clearing a configuration cannot recall them.

The setting enables content availability, not unattended sending. AirDrop's
confirmation, recipient availability and proximity UI remain controlled by iOS.
The user cannot configure their AirDrop receiving settings through Vizor.

## Transport and intake

The exported `request.vizorrequest` file has UTType
`com.keplr.vizor.payment-request` and a small JSON body:

```json
{"version":1,"uri":"zcash:u1...?amount=0.12345678"}
```

Address-only documents use `zcash:<address>`. ZIP-321 is the sole payment
representation; there is no duplicate amount or network field. The existing
parser validates payment terms and the wallet's network. The envelope is
limited to 32 KiB and its URI to 16 KiB. Seed-bearing Gift Card URLs cannot be
exported in this document type.

The native exporter writes lazily into its own temporary directory, excluded
from backups and protected while the device is locked. The item provider owns
that directory until it is released. It does not delete a recipient's document.

`SceneDelegate` handles both cold and warm file-open events. Native intake reads
only bounded regular files, rejecting symlinks, then serializes document and
URL arrival processing together. Before Dart is ready, the existing intake
queue retains events. Document reads are bounded to four outstanding jobs and
five seconds of intake waiting, so a stalled file cannot strand later links.
Document provenance stays attached to its URI in the same ordered stream and
uses the existing shared-content review (without promising an original QR).
Invalid documents surface the existing invalid-payment
notice without overwriting a valid request. Received content passes through
ordinary untrusted link review, lock/TTL rules and final send confirmation;
proximity is never presented as authentication or proof of address ownership.

This document format is chosen to give iOS an explicit Vizor document handler.
Raw `zcash:` AirDrop routing and a new HTTPS payment-request endpoint are not
assumed to work. Existing QR/image sharing is retained. No Share Extension or
server endpoint is required to open a registered payment-request document.

## Validation

```sh
scripts/test-ios-payment-request-document.sh
fvm flutter test test/core/sharing test/services/incoming_uri_service_test.dart
fvm flutter test --tags mobile --run-skipped --dart-define=VIZOR_FORM_FACTOR=mobile test/features/receive test/features/settings/mobile_settings_screen_test.dart
fvm flutter analyze
```

For deterministic light/dark captures of the new setting:

```sh
fvm flutter test --tags mobile --run-skipped --update-goldens \
  --dart-define=VIZOR_FORM_FACTOR=mobile \
  --dart-define=NEARBY_SHARING_CAPTURE_DIR=/tmp/vizor-nearby-sharing \
  test/figma_compare/nearby_sharing_capture_mobile_test.dart
```

## Physical-device release checklist

The following require two physical iPhones and remain release validation work;
a simulator build or document-open test does not establish AirDrop success.

- Start proximity sharing without opening the share sheet on the sender.
- Confirm address-only and amount/memo documents arrive intact in Vizor.
- Test recipient app running, cold-started and wallet-locked.
- Test contacts, noncontacts and devices using the same Apple Account. On iOS
  26.2+, noncontacts may need an AirDrop code and a receiving-settings change.
- Test both phones offering content, selecting pools, Request editing, cancelled
  transfers, account/network changes, lock and background during preparation.
- Inspect the preview and Siri behavior; no balance or history is supplied.
- Verify system temporary-inactive transitions do not cancel a valid handoff.
- Verify AirDrop/Bring Devices Together disabled, and unsupported recipients.

Until this checklist is exercised, do not describe the proximity handoff or
automatic app routing as verified. The feature remains opt-in and off by default.
