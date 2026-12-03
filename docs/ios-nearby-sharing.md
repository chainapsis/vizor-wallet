# iOS SharePlay nearby sharing

On iOS 17+, Vizor registers a `GroupActivity` with the visible UIKit responder's
`activityItemsConfiguration`. Bringing iPhones together can start SharePlay over
AirDrop. The activity contains an opaque ID, direction, and localized title;
it contains no receiving address, amount, memo, or transport key. Vizor no longer
exports a payment file through this proximity configuration.

The setting defaults off. Both phones need Vizor, AirDrop enabled, and (under
Apple's documented proximity SharePlay requirements) each other in Contacts.
iOS owns invitation and acceptance and may create a Messages conversation and
expose the participants' identity. This does not require app access to Contacts.
The flow uses Group Activities infrastructure, so it is not promised to work
entirely offline. UWB and Nearby Interaction are not used.

## User flow and lifetime

- Home and Activity offer the active account's existing shielded address.
- Receive offers the selected pool's address.
- Request ZEC offers only its confirmed result, not a draft.
- Send's empty recipient step offers receive-only mode. Typing a recipient,
  progressing to amount/review, or leaving that route withdraws it.
- The initiating activity determines direction. An address/request offer sends
  from the initiator to the invitee; a receive-only activity asks the invitee
  for its currently offered address/request. Joining never sends both ways.
- Offers are bound to an immutable account/network snapshot and a Dart offer
  token. Navigation, popups, protected operations, locks, account/network
  changes, backgrounding and disabling sharing revoke the offer and connection.
- Revocation cannot recall bytes the operating system has already transmitted.
- A temporary foreground-inactive state is allowed for system SharePlay UI.
  Native background and device-lock signals revoke immediately.
- Incoming cold-start sessions wait at most 15 seconds for an eligible Flutter
  screen. No session join or data exchange occurs while waiting. A locked or
  disabled wallet must unlock/enable and retry if this window has expired.
- Only one remote participant is selected. Additional participants, departure,
  invalidation and timeouts abort the exchange. Never infer physical proximity,
  legal identity, address ownership, or payment approval from SharePlay.

## Transport

After both app instances join, `GroupSessionMessenger` exchanges only readiness
and a bounded bootstrap with the selected participant (`.only`). The bootstrap
contains an activity ID, random transfer ID/Bonjour name, 256-bit random TLS PSK,
and short expiry. It does not contain payment parameters. It is protected by
Group Activities' end-to-end encryption and never broadcast to later joiners.

`NWListener`, `NWBrowser`, and `NWConnection` perform the actual transfer. They
use `includePeerToPeer = true` and advertise `_vizor-zec._tcp`. Bonjour advertises
only a fresh random name, never a wallet/account identifier or payment data.
Discovery stops before connecting. The authenticated connection uses TLS 1.2
with `TLS_PSK_WITH_AES_128_GCM_SHA256`, a fresh per-transfer key, and no certificate
verification bypass or plaintext fallback. Network.framework TLS-PSK does not
support TLS 1.3; no promise of TLS 1.3 or QUIC is made.

P2P Wi-Fi is enabled, not forced. iOS may choose infrastructure Wi-Fi when both
phones share a network. Only a local Bonjour endpoint is dialled and cellular
interfaces are prohibited for the app-owned transfer. This explicit local
connection is outside Tor; the setting explains that. No Vizor relay/backend
is involved. SharePlay itself still uses Apple's infrastructure.

One side listens and the other connects, independently of who supplies the
payment terms. At most four pending TLS handshakes are retained. The first
PSK-authenticated connection wins. All discovery, sockets and timers are stopped
on revocation, completion, or the maximum 45-second session deadline. The session
leaves after a brief receipt-drain interval; it never ends the user's entire
SharePlay conversation with `end()`.

## Message and receipt

The length-prefixed JSON request contains `version`, `transferID`, `kind`, and
`uri`. ZIP-321 is the only representation of address/amount/memo; they are not
duplicated in separate fields. A receipt contains the same transfer ID and no
URI. Frames are limited to 32 KiB and URIs to 16 KiB. Length is validated before
allocating/reading the body. Unsupported versions, wrong transfer IDs/direction,
malformed frames and non-`zcash:` payloads fail closed.

A receipt confirms transport delivery, not address ownership, user approval,
or payment. The receiver's Dart bridge rechecks live eligibility before accepting a callback, rejects revoked offer
tokens and deduplicates by transfer ID (up to 32 receipts per offer). A valid URI enters the existing untrusted shared-content request review
as `PaymentRequestSource.pastedLink`, preserving network checks, fee/precheck,
locked/busy surface policy and final send confirmation. Nearby sharing never
signs or broadcasts a transaction. Existing send drafts are not silently filled.

The older `.vizorrequest` document importer remains for compatibility with
already-shared files. QR/image sharing and ordinary incoming links remain
available; the new proximity transport does not create temporary request files.

## Validation

```sh
# Real TLS loopback and protocol bounds, without Bonjour or SharePlay.
scripts/test-ios-nearby-transfer.sh
scripts/test-ios-payment-request-document.sh
fvm flutter test test/core/sharing test/app_incoming_link_host_test.dart test/l10n
fvm flutter test --tags mobile --run-skipped --dart-define=VIZOR_FORM_FACTOR=mobile test/core/navigation/mobile_routes_test.dart test/features/receive test/features/settings/mobile_settings_screen_test.dart
fvm flutter analyze
```

Native `RunnerTests` also includes responder registration/revocation and the
transport tests. The app needs the Group Activities capability in its signing
profile and local-network permission with the declared Bonjour service.

## Two-iPhone release validation

Simulator builds, loopback tests and mocked Flutter callbacks do not establish
that proximity SharePlay or physical P2P Wi-Fi succeeds. Validate with two
physical iPhones before release:

- Different Apple Accounts, mutual Contacts, AirDrop/Bring Devices Together on,
  Vizor installed, unlocked and sharing enabled on both phones.
- Receive -> Send and confirmed Request -> peer review, including amounts/memos;
  start from either phone and verify exactly one request and no automatic send.
- Shared Wi-Fi, different networks/AP disconnected with internet available to
  SharePlay, and a separate completely-offline attempt. Record actual results;
  do not equate `includePeerToPeer` with proof of a particular radio path.
- First-run local-network permission granted, denied, then restored in Settings.
- Cold app, locked wallet, cancelled invitation, background/device lock, changed
  account/network/pool, filled Send recipient, and retry after failure.
- A third session participant and a remotely invited participant must not get
  payment terms or the selected pair's PSK.
- Contacts missing, same Apple Account, SharePlay/AirDrop disabled, and older iOS
  should fail or remain unavailable without replacing an existing request.

## Apple references

- [Presenting SharePlay activities](https://developer.apple.com/documentation/groupactivities/promoting-shareplay-activities-from-your-apps-ui)
- [Starting SharePlay by proximity](https://support.apple.com/guide/iphone/start-shareplay-instantly-ipha845e253a/27/ios/27)
- [Synchronizing session data](https://developer.apple.com/documentation/groupactivities/synchronizing-data-during-a-shareplay-activity)
- [Network API choice](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api)
- [TLS-PSK limitations](https://developer.apple.com/documentation/technotes/tn3213-moving-from-multipeer-connectivity-to-network-framework)
- [Local-network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
