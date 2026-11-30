# Onboarding

This document describes the mobile onboarding behavior integrated in PR #793
and the planned desktop integration. Desktop entry paths retain their existing
behavior until the relevant slices below are merged. Shared account persistence,
credentials, bootstrap, and recovery changes also apply to desktop and are
validated in the desktop test lane. Mobile builds, tests, and captures use
`--dart-define=VIZOR_FORM_FACTOR=mobile`.

## Entry and account setup

| Entry | Account preparation | Completion |
| --- | --- | --- |
| Create a wallet | Passcode when needed, automatic account creation | Optional Face ID, then Home with backup and Learn Zcash cards |
| Import a secret passphrase | Phrase entry and review, wallet birthday, account customisation, passcode when needed | Optional Face ID for initial setup, then Home |
| Import a hardware wallet | Existing Keystone or Ledger connection, account/birthday steps, account customisation, passcode when needed | Existing capability and device gates apply |
| Recover from iOS Keychain | Existing passcode and wallet birthday | Home with account rescan |
| Link Vizor Desktop | Introduction, scan, account selection, contacts, passcode when needed | Optional Face ID for initial setup, then Home |
| Redeem a gift card into a new wallet | Card inspection, passcode when needed | Claim handoff, optional Face ID, then Home |
| Redeem a gift card into an imported wallet | Card inspection, existing import flow, receiving-account selection when needed | Claim handoff, optional Face ID, then Home |

- Both Welcome and Add account offer the gift card entry, with new-account
  creation and wallet-import choices after inspection. Add account reuses the
  configured passcode, preserves existing accounts, and returns to Home without
  repeating biometric setup. It creates the recipient via the normal additional
  software-account path, never by replacing the wallet DB.
- A gift link opened without a wallet uses the same card entry screen. Existing
  wallets retain their unlock and gift card routes; other arriving cards remain
  queued while setup is in progress.
- Welcome uses the native video player with a static WebP poster underneath.
  The poster is also used for deterministic previews, reduced motion, or decoder
  failure. The mobile video includes a brief loop crossfade. Playback follows
  both route visibility and app lifecycle.
- Ordinary and Gift Card account creation generate a name and profile picture
  without showing account customisation. The generated persona remains fixed
  through credential confirmation and retries; Settings can edit it afterward.
  Ordinary creation skips education and phrase display before Home. First accounts
  generate their seed only after credential confirmation; additional accounts
  create directly from Welcome using the unlocked credential. Submission, error
  and recovery remain on Welcome (or the inspected Card for Gift creation).
  Both creation paths set account-specific backup and education reminders on Home;
  completing education never marks backup complete.
- Passphrase, Keystone and Ledger import retain account customisation, including
  imports entered from a Gift Card. Wallet Link retains imported account names.
- Back from Gift credential setup returns to the inspected Card and clears the
  attempted credential. Leaving setup releases only its owned inspection; durable
  partial-account journals continue to protect recovery.
- The passcode is six digits, using the existing wallet credential model. The
  keypad's reset/help action appears only on the app-start unlock screen.
- Placeholder Terms/Privacy links are excluded until their documents exist.

## iOS reinstall

When the wallet database is missing and at least one software account can be
recovered from Keychain, the app shows a previous-wallet screen before Welcome.
It offers the same language and network controls as the first-run Welcome.
Recoverable accounts have an encrypted mnemonic and a known ZIP32 index.
Existing local accounts with no stored index use index zero. The app backfills
missing indices when the original DB is readable. Hardware wallets and older
Wallet Link accounts with an unknown index can be imported again.

Recovery verifies the existing passcode, asks for the wallet birthday, then
asks the user to enter and confirm the passcode to use after recovery. The user
can reuse the existing passcode or choose a different one. One creation time
applies to the recovered accounts. Users with several accounts select the
earliest date. The replacement database and password rotation commit together.
Bootstrap finishes an interrupted commit while locked. Recovered wallets then
offer biometric unlock for the confirmed passcode. If the app closes before the
choice is complete, the next unlock resumes that choice.
Starting fresh from the previous-wallet screen requires confirmation and the
existing device-owner check. It keeps the selected language and Private queries,
and resets Tor and the server setting. On a confirmed reinstall with no recoverable
accounts, startup clears the leftover wallet records and credentials before
opening Welcome. Device preferences such as language and theme stay in place.
A normal app update opens the existing database as usual.

## Progress bar

Progress describes the current position in **account preparation**. It does not
measure elapsed time, QR decoding, wallet sync, or gift claim completion.

`OnboardingProgressPlan` derives positions from semantic steps and an immutable
entry snapshot of whether a passcode must be created. The snapshot affects UI
only; authentication and account mutations still use the current security state.

Let `A = 60 / 196` (about 30.6%), `N` be the number of preparation steps, and `i`
be the step's position starting at 1:

```text
Entry position: A
Preparation step: A + (1 - A) × i / (N + 1)
Account ready: 1
```

| Flow | Preparation steps after the entry position |
| --- | --- |
| Create | Passcode |
| Passphrase import | Phrase entry → Phrase review → Birthday → Customise account → Passcode |
| Keystone | Device intro → Device scan → Account selection → Birthday → Customise account → Passcode |
| Ledger | Device connect → Birthday → Customise account → Passcode |
| Keychain recovery | Existing passcode → Birthday |
| Wallet Link | Link intro → Link scan → Account selection → Contact selection → Passcode |
| Gift creation | Passcode |

- Welcome does not show a progress bar. Introduction and method/device selection
  use the common entry position.
- An existing passcode removes only its creation step. Keychain recovery always verifies the existing passcode.
  Account-ready/Face ID is 100%; the final preparation step stays below 100%.
- Back returns to that screen's position. Choosing another method starts that
  method's plan rather than carrying forward a previous maximum.
- Legacy education/phrase fixtures retain their original progress plan. Production
  creation uses a separate passcode-only plan. Paste/manual entry, passcode
  confirmation, retries, and modal sheets retain their current position.
- Progress is not persisted. The route context carries no duplicate credential
  or mnemonic data, and invalid flow/step combinations fail explicitly.

## Gift inspection, storage, and claim

### Before account creation

Explicit paste or scan inspects the card in a temporary claim wallet without a
receiving account. Checking uses the shared skeleton, hides amount/artwork, and
disables dismissal. Error and unavailable-card states expose their existing
exit/retry controls. Opening the scanner or reading/validating clipboard text
keeps the entry card; the skeleton begins only when a valid card is inspected.
Old birthdays keep the existing long-scan warning sheet.

Price lookup is independent of inspection and claim execution. Entering the
card screen reuses a fresh persisted ZEC price or fetches it once in the
background. A stored card fiat snapshot takes precedence; otherwise an available
price supplies the approximate value. While price is missing or unavailable,
only ZEC is shown. No loading indicator, periodic refresh, or awaited price
request is added to account setup, binding, or claiming. Non-mainnet pricing
keeps the existing feature gate.

Inspection is a snapshot. It does not guarantee that funds remain available or
that a later claim succeeds. A checked or confirmation-waiting card can proceed
to wallet setup.

### New-wallet commit boundary

1. Create on the inspected Card retains an automatically generated name and
   profile picture in memory. For a first wallet it opens credential setup without
   creating the account or preparing the credential. An additional account reuses
   the configured credential and completes directly on the inspected Card.
2. Passcode confirmation prepares the credential, creates the account, and durably
   saves its metadata and the incoming card with the receiving account UUID.
3. Commit the credential and finish the setup journal before handing the checked
   inspection to `PaymentLinkClaimCoordinator.claimSetupCard`.
4. Continue to optional Face ID and Home without waiting for binding, broadcast,
   or confirmations. The coordinator owns that work independently of the screen.

Pre-account failures remain inline and can roll back the newly prepared
credential. If account creation may already have succeeded, retain the credential
and recover the same account. A known UUID with incomplete storage is recovered
immediately; repeated failures disable Back and offer **Retry setup** on the
final passcode screen. Retrying does not create another account or prepare its
credential again. An uncertain database result uses startup recovery and disables
recreation.

The recovery journal preserves whether the inspected creation date is provisional.
After recovery, a later funding scan can still replace it with the transaction's
block time; an already resolved date remains unchanged.

The live flow retains the inspection/persona through route refresh and clears
them on completion or exit. They are not serialized into route restoration or
browser history. Locking routes to unlock; the durable journal supports recovery.

### Import and receiving-account selection

Choosing an existing wallet saves the card and the pre-import account UUIDs in
OS secure storage before leaving the card screen. All existing import methods
remain available: secret passphrase, Link Vizor Desktop, and the hardware wallet
options under their existing capability gates.

At startup, this import handoff also identifies unfinished first-wallet setup.
If no account exists, discard the prepared credential so the next import asks
for a passcode again; keep the bearer journal for recovery. A durable account
keeps its credential and routes to unlock. An unreadable account DB blocks
startup without removing either credential or journal.

In a live import, a sole imported account receives the card automatically.
Multiple imported accounts reuse **Choose receiving account**, including additional ZIP32 accounts.
Confirmation switches Home to that account, saves the pinned recipient, registers
the existing inspection, and clears the import journal before Face ID.

Closing the sheet continues to Face ID/Home with an unbound, unclaimed card in
**Settings > My gift cards > Received**. Restart before selection also preserves
it for manual claim. Restart before any recipient binding also preserves a
single-account import for manual selection: a new UUID alone cannot prove it
belongs to the interrupted import. Cancelling the import clears its durable
handoff even if no live request survived. A receiving choice already saved
survives interruption during journal cleanup. Removing a received card cancels
its matching handoff before deletion so restart recovery cannot recreate it.

### Execution and recovery

- Binding reuses the inspected database and re-estimates amount/fee for the
  saved recipient. **Do not add another sync or a background freshness scan at
  this handoff.** Existing later claim/recovery scans remain unchanged.
- Confirmation waiting remains pending. Definitive rejection/failure stays
  actionable in Received. An uncertain submission retains recovery state rather
  than being treated as a definite failure. Preparation timeouts remain
  retryable; pausing an inspection does not persist an intermediate no-balance
  result onto an automatically recoverable setup card. A malformed import
  handoff is preserved and cannot block recovery of other Received cards.
- Eligible saved setup claims can resume after restart, unlock, foreground
  entry, or the existing retry timer, after setup journals/start markers are
  cleared. Completing durable account recovery explicitly wakes claim recovery,
  including when the account UUID was already present. Account switching cannot
  redirect claims to another recipient.
- Failed, rejected, spent-elsewhere, archived, and terminal empty cards do not
  automatically submit. A missing receiving account is not substituted.
- Submitted claims use the existing Home Activity transaction identity. Waiting
  or failure without a txid does not create a synthetic transaction row.
- A failed live setup-claim attempt shows a dismissible Home toast with
  **View card**, once the recipient's Home is visible. Face ID defers the notice.
  Leaving Home, either wallet/privacy lock, or account switching hides the notice
  without acknowledging it; it returns on the recipient's unlocked Home until
  dismissed or opened. Temporary copy feedback restores the persistent notice
  afterward. There is no Gift status banner, return page, or setup-failure screen.
- Received lists saved incoming cards, including pending/unsuccessful ones; it
  does not imply an on-chain receipt. Inspection/binding alone does not save a
  card, so setup must persist it before claim handoff.
- Destructive operations drain accepted setup/claim work before deleting account
  data. After account removal, reconciliation forgets unclaimed setup cards bound
  to that recipient and deletes their temporary claim wallets. It preserves cards
  bound to other accounts and unbound cards. Cleanup failure retains the record
  for retry; it never chooses a replacement recipient. Removing the final account
  resets Vizor and clears the entire Received store. Successful claims clean up
  their temporary claim wallet and recovery secrets after the existing
  six-scanned-confirmation condition.

### Shared account-setup safety

Ordinary first-wallet creation and passphrase import write encrypted recovery
material before the Rust DB mutation. Import recovery includes the BIP39
passphrase and all discovered ZIP32 accounts. A DB account that may already
exist keeps its credential; restart/unlock finishes its original secret and
metadata writes instead of creating a replacement account. Existing stored
recovery material is verified against the DB before any missing secret is added.

Pre-account rollback deletes the pending journal before removing its credential.
A failed cleanup blocks a replacement credential until retry succeeds. Successful
hardware/Wallet Link setup clears its start marker without deleting a pending
mnemonic journal. Forgot passcode explicitly warns that resetting an unbacked
account makes its funds unrecoverable.

Abandoned account-setup inspections are released only when no account handoff owns
them. The cleanup service preserves a cache while account-setup recovery material
is pending. The existing lock-time cleanup guard still defers deletion; scheduling
that deferred cleanup across unlock/restart remains a separate follow-up.

Mobile root back dispatch includes Gift routes, and the themed system-bar region
restores icon contrast after leaving Welcome in the same light/dark theme.

## Home, backup, and education

Home's setup carousel is **manual**, using swipe and page indicators. It contains
account-scoped backup guidance and Zcash education, with no chevron or automatic
rotation. Creation assigns the account persona automatically; neither carousel item
asks the user to name the account. Imports complete customisation before Home.

The backup entry opens an introduction before revealing the phrase. **Remind me
later** hides that account's Home reminder without marking backup complete. Its
stored delays are 2 days, then 14 days, then 30 days for later deferrals; the
button does not promise a fixed number of days. Foreground entry and the deadline
refresh visibility. Settings still provides access during deferral.

Passcode or available biometric re-confirmation gates the reveal. Wallet birthday
height and best-effort date load alongside the phrase and have separate copy
actions when available. **I’ve written it down** saves explicit backup completion,
clears reminder deferral, and returns after persistence. The account remains
accessible in Settings even after Home guidance disappears. These reminder and
completion controls belong to post-creation backup, not the ordinary creation
screen's phrase/Continue step.

Zcash introduction, address types, and things-to-know screens complete education
independently of backup. Removing an unbacked account shows its backup warning;
removing the last account becomes **Reset Vizor**. Combined removal warnings
remain scrollable at enlarged text sizes and use button confirmation without
requiring typed `remove`.

## Preview and verification

Widgetbook: **Screens > Gift Cards > Mobile > Onboarding - Full walkthrough**.
Focused cases cover entry, checking, inspected card, passcode,
Face ID, long-scan warning, storage recovery, failure toast, and imported
receiving-account selection. Preview broadcast/confirmation adapters are
simulated; they are not evidence of a real transfer.

Deterministic capture scenarios include `mobile-gift-onboarding-entry`,
`mobile-gift-onboarding-checking`, `mobile-gift-onboarding-inspected`, and
`mobile-gift-onboarding-passcode`. Use the widget renderer for content comparison:

```bash
scripts/figma-compare.sh widget --form-factor mobile --scenario <scenario> --theme <light|dark>
fvm flutter test --tags mobile --run-skipped --dart-define=VIZOR_FORM_FACTOR=mobile
fvm flutter test
fvm flutter analyze
```

Permanent iOS simulator regtest coverage runs with:

```bash
SIMULATOR_UDID=<simulator-uuid> scripts/e2e/flutter-ios-regtest-mobile-gift-onboarding.sh
scripts/e2e/flutter-ios-regtest-mobile-create-sync.sh
scripts/e2e/flutter-ios-regtest-mobile-import-sync.sh
```

The Gift runner covers an unfunded card's exit, first-wallet creation and import,
automatic real 0.1 TAZ receipt in Home balance/Activity, manual carousel selection,
backup deferral and completion, loaded birthday metadata, and Zcash education.
It also removes an unconfirmed card's recipient after adding another account
and verifies removal of both the saved Card and temporary claim DB. Finalized
receipts retain transaction evidence while deleting the bearer and temporary DB
after six scanned confirmations. It is part of the full mobile E2E runner;
the older Settings Gift round trip remains a separate scenario. No mnemonic or
bearer link is logged or captured. Simulator runs choose **Not now** on Face ID.

On 2026-10-02, all three Gift scenarios and the existing ordinary creation and
funded-import scenarios passed on iPhone 17 Pro / iOS 26.3. The import-restart
fix also passed 73 focused bootstrap/setup-recovery tests; scoped analysis of
six affected Dart files found no issues. Each Gift scenario mounts a fresh app
and drains accepted claim work before teardown. It does not clear storage under
a live flow. The full 19-scenario mobile suite was not run in this verification.

Integrated validation on 2026-10-02 used an iPhone 17 Pro / iOS 26.3 simulator
and an isolated Zcash regtest chain. It covered native Welcome playback, a real
0.1 TAZ claim, Home balance/Activity, manual carousel, reminder deferral and
completion, birthday, education, Received, six scanned confirmations, and
ordinary creation/additional import. The walkthrough masked all 24 mnemonic
words before rendering; capture-only source changes and harnesses were removed.

A subsequent native run exercised **Accounts > Reset Vizor → create a wallet →
import an additional account**, without replacing the app root or directly
clearing storage after entry. It verified account/passcode reset, two accounts
after recreation/import, and no widget exceptions. This exposed and fixed an
unsupported Ledger outbox read during removal checks on regtest: recovery now
uses the existing Ledger capability gate, while mainnet lookup errors remain
errors. Focused regression tests cover both non-mainnet networks and mainnet.

An earlier combined harness that replaced app roots and directly reset storage
failed with an unmounted widget reference and a covered import-route payload
error. The supported UI sequence above did not reproduce those errors; their
exact cause in that artificial harness remains unconfirmed.

The recording used **Not now** on Face ID. Physical device/hardware pairing,
biometric enrollment/authentication, OS process termination of the claimed
wallet, native screenshot exclusion, and the complete repository test suite
remain unverified by this walkthrough. Native storage reload/unlock is not an
OS process-restart test.

Known follow-up: the deferred failure toast is in memory. Restart before Home
can lose the notice while the card remains durably recoverable in Received.
Persisting unseen notices is separate from the completed flow connection.

The subsequent local repair passed 436 selected tests with mobile tokens and
59 selected tests with desktop tokens, including ordinary setup, BIP39 import,
partial storage failure/restart, rollback, claim retry, cancellation, removal,
privacy lock, root back, and notification replacement. These counts overlap.
Scoped analysis of 34 changed Dart files found no issues. Deterministic mobile
captures confirmed the reset warning in both themes at 393 × 852. Native
Rust/storage adapters were faked or fault-injected for these tests; the earlier
native results above do not validate this subsequent patch. Native E2E, Android
Activity behavior, and Linux concurrent keyring operations were not rerun.

Separate follow-ups remain: confirmation evidence for nonstandard/split card
funding, and a typed Rust execution outcome that can distinguish definitive
pre-broadcast failure from interrupted/ambiguous submission. The current patch
retains ambiguous submission state; moving the durable submission marker after
the Rust call would lose recovery for broadcasts interrupted before returning.

## Implementation references

- [Mobile routes and immutable progress context](../lib/src/core/navigation/mobile_onboarding_routes.dart)
- [Progress model](../lib/src/features/onboarding/mobile/mobile_onboarding_progress.dart)
- [Welcome media lifecycle](../lib/src/features/onboarding/shared/welcome_video_backdrop.dart)
- [Gift setup and handoff](../lib/src/features/payment_links/services/gift_claim_setup_coordinator.dart)
- [Credential/account setup boundary](../lib/src/features/payment_links/services/gift_wallet_setup.dart)
- [Claim coordinator](../lib/src/features/payment_links/providers/payment_link_claim_coordinator_provider.dart)
- [Post-creation backup](../lib/src/features/settings/screens/mobile/mobile_seed_phrase_screen.dart)
- [Home reminder visibility](../lib/src/features/home/providers/backup_reminder_provider.dart)
- [Account metadata and removal](../lib/src/providers/account_provider.dart)

## Interrupted first-wallet imports

Wallet Link writes an encrypted recovery journal before importing its first
account. If Rust creates accounts but mnemonic or account-metadata persistence
fails, the prepared credential is retained. Bootstrap lists the existing DB;
unlock matches each journal entry by seed and account index, restores only
accounts already present, and clears the journal after durable storage. Entries
not yet imported are not created during recovery. The existing nonempty-DB guard
continues to prevent a retry from replacing those accounts.

First Keystone and Ledger imports also retain the credential if the DB contains
an account or its state cannot be verified after a failure. The hardware UFVK
is already in Rust; no software mnemonic journal is needed. Desktop Ledger uses
the same failure boundary.

## Desktop integration

Desktop onboarding is delivered through a draft umbrella based on `main` after
#826. Its child PRs target the umbrella in the order below. The existing shared
account journals, credential retention, and unlock recovery apply to desktop;
the recovery slice connects and verifies desktop retry and navigation behavior.

1. Import-method and hardware selectors: first/additional-account entry,
   Back/Cancel destinations, and testnet capability copy.
2. Welcome: desktop video/poster, WebP playback, gradient, buttons, and network
   settings. Gift activation is connected in the later Gift slices.
3. Ordinary setup screens: introduction, password and account customisation,
   using the existing shared name/profile controls.
4. Interrupted setup: preserve existing accounts and credentials across storage
   failure, lock and restart; retry recovery instead of creating replacements.
5. Post-creation backup: password confirmation, phrase and birthday, explicit
   completion and Remind me later, with continued Settings access.
6. Gift into a new account: inspection, customisation, password if needed,
   durable setup and claim handoff, then Home; include additional accounts.
7. Gift into an imported account: software/Keystone/Ledger import, recipient
   selection when needed, and cancellation/restart recovery.
8. Home guidance and education: manual carousel, account-specific backup state
   and Zcash education. Do not add Gift status banners.
9. Full-flow E2E and walkthroughs: ordinary and Gift setup, first/additional
   accounts, failures, lock and restart. Hide mnemonic text in recordings.

Complete recovery and backup before integrating Gift onboarding. Desktop keeps
its existing password flow rather than adopting the mobile passcode/Face ID
screens. Link Vizor Desktop is excluded from the desktop import selector because
it is a phone-to-desktop QR flow. Ledger choices and summary copy follow the
existing capability gates; this work does not expand Ledger network support.

### Desktop import selection

Welcome and Add account open `/import/method`, offering secret-passphrase and
hardware import. `/import/hardware` offers Keystone and, where the existing
capability allows it, Ledger. The summary uses the same capability gate.
Selector-origin parameters survive birthday, password and customisation steps
without changing typed route extras. Cancel returns to the originating Welcome
or Add account screen; direct import/device entry retains its original fallback.

Preview the selectors from Widgetbook's desktop Welcome use case by clicking
Import wallet. The `desktop-onboarding-import` and
`desktop-onboarding-hardware` capture scenarios render deterministic content.

### Desktop Welcome

Welcome uses the desktop video and static WebP poster with the adjusted gradient
and shared accent-button effects. macOS uses the existing video player;
Windows/Linux use animated WebP without another player dependency. Both animation
assets contain the loop crossfade. Reduced motion and deterministic captures use
the poster; playback follows route visibility and app lifecycle.

Get started opens password setup for a first wallet, or creates an additional
account directly using the existing unlocked credential. Education and phrase
display are deferred to Home, using the same reminders as Gift creation. Import wallet opens the selectors above,
including the additional-account return context. Initial Welcome retains network
settings; additional-account Welcome retains Back. The initial Welcome Gift
button now opens desktop Gift setup. Additional-account Welcome offers the same
entry without preparing a second password.

Widgetbook has Large and Add account Welcome entries. Deterministic captures use
`desktop-onboarding-welcome` and `desktop-onboarding-add-account-welcome`.

The Figma Welcome reference (`8648:104679`, 1080 × 720) includes a Terms/Privacy
footer that is not implemented in this slice. Record it as a remaining visual
difference in review. Gift setup is integrated by the later new-account slice.

### Desktop interrupted setup recovery

Ordinary creation journals the generated seed in encrypted storage before the
Rust mutation for both first and additional accounts. Recovery attaches the same
seed and restores the persona, backup and education flags before Home. A completed
journal left by cleanup failure preserves later backup/education completion and
account selection; an incomplete journal selects the account it just recovered.


Creation forwards its generated persona to password setup; imports forward their
Customise draft. Neither creates an account before credential confirmation;
additional accounts retain their existing credential and skip password setup.

If account persistence is interrupted or its DB state cannot be confirmed,
The final password step (or additional-account Welcome) disables Back and offers **Retry setup**.
Retry locks the session and reloads the existing startup snapshot without
creating another account or preparing another password. Startup inspects the
DB: an existing account goes to Unlock, confirmed empty setup goes to Welcome,
and an unreadable DB goes to the existing startup error/retry screen. Unlock
must finish pending storage writes before Home opens. A lock during setup
reloads the snapshot before the router can expose Unlock.

This connection includes Ledger's final password screen. Ordinary
errors before account creation retain editable fields and the existing inline
retry flow. The durable recovery journal and restart/unlock behavior remain
shared with mobile; this slice connects the desktop retry action.

Deterministic widget captures use `desktop-onboarding-recovery`,
`desktop-onboarding-recovery-uncertain`,
`desktop-onboarding-recovery-retry-error`,
`desktop-onboarding-recovery-pending`, `desktop-onboarding-ledger-recovery`,
and `desktop-onboarding-submit-error` in both light and dark themes.

### Desktop post-creation backup

The desktop `/setup/backup` route accepts an account UUID in `extra` and opens
the existing Settings secret-passphrase screen with a warning first. Continue
opens its password confirmation gate; the warning never reads or reveals a
secret. Normal Settings entry continues to open the password gate directly.
The Home carousel entry is connected in the later Home-guidance slice.

For software accounts with `setupPending`, **Remind me later** calls the shared
account-scoped reminder deferral without marking backup complete. After password
confirmation reveals the phrase, **I’ve written it down** calls the shared backup
completion operation. Hardware accounts and accounts already backed up do not
offer these actions. The existing birthday, copy, privacy shield, and account
selection checks are retained.

Both actions wait for persistence before leaving. Backup-route entry returns to
Home; Settings entry returns to its previous route, falling back to Home when
there is no previous route. A failed write retains the current screen and offers
retry, and pending writes disable submission. Phrase content scrolls when the
completion action exceeds the available height.

Deterministic desktop captures cover `desktop-backup-intro`,
`desktop-backup-gate`, `desktop-backup-reveal`, `desktop-backup-save-error`,
`desktop-backup-save-pending`, `desktop-backup-defer-error`,
`desktop-backup-defer-pending`, and `desktop-settings-phrase`. Capture credentials,
masked words, birthday values, and writes are local fixtures; they use no wallet
DB, production secrets, network, or Rust state.

### Desktop Gift into a new account

Welcome and Add account now open `/gift` for paste or QR inspection. A fresh
wallet continues directly to `/gift/set-password` with a generated persona. An unlocked
existing wallet creates the receiving account directly on the inspected Card. Both
use the shared Gift setup coordinator, account journal, and claim runner.

The Gift is inspected before account creation. During a long scan, the user
explicitly chooses whether to continue. Invalid links keep paste/scan retry
available; network errors offer another inspection. Wallet/password setup
completes and the checked Card is retained with its destination before Home;
Home does not wait for claim broadcast or confirmations. Interrupted persistence
uses desktop startup/unlock recovery without creating another account.

Incoming Gift links can enter the empty desktop Welcome when transport is ready.
An open network editor or connecting transport keeps the link queued; the
existing listeners resume entry after the editor closes or transport becomes
ready. Existing-wallet links retain the Received Gift Card entry policy.

The imported-wallet branch and recipient selection remain the next child PR.
`Claim with an existing wallet` stays disabled on this desktop entry until that
branch is connected; mobile retains its existing import action.

Widgetbook: Screens -> Onboarding -> Gift onboarding - Desktop. Deterministic desktop captures
cover `desktop-gift-entry`, `desktop-gift-checking`, `desktop-gift-inspected`,
`desktop-gift-password`, `desktop-gift-check-error`, and
`desktop-gift-long-scan` in both themes. These fixtures use no production wallet
state, storage, network, camera, or Rust operations.

### Desktop Gift into an imported account

The inspected card's **Claim with an existing wallet** action opens the existing
import selector at `/import/method?from=gift`. Secret passphrase, Keystone, and
Ledger keep their normal desktop steps and capability gates. The Gift origin
survives each Back destination. Cancel clears the secure import handoff before
returning to the inspected card; if clearing fails, the selector stays available
for retry.

Software and Keystone share Customise account completion; Ledger's route invokes
the same Gift import coordinator. Password/account persistence runs under one
Linux mutation owner, then releases it before opening recipient selection so
account switching can acquire its own owner. The shared router pause continues
through the handoff.

Only accounts added by this import are eligible recipients. A sole account is
bound automatically. Multiple accounts open **Choose receiving account** in a
desktop modal centered in the content pane, reusing the mobile choice content
and selected-row check. The scrim still blocks the whole window.
Confirmation switches to the chosen account, persists its UUID, reuses the
existing inspection, and starts the shared claim runner without waiting for
binding or broadcast before Home. Closing the choice keeps an unbound Received
card and continues to Home. Desktop and mobile both restore interrupted import
handoffs from the shared journal after unlock and account metadata restoration.
Recovery transfers the card to Received without guessing a recipient, preserving
any already persisted binding. Failed Received writes retain the journal for
retry, and recovery does not race a live import handoff.

Deterministic component captures: `desktop-gift-receiving-account`,
`desktop-gift-receiving-many`, `desktop-gift-receiving-pending`, and
`desktop-gift-receiving-error`. Widgetbook: Screens -> Onboarding -> Gift
onboarding - Desktop. They render the production modal content over desktop
Customise account using local fixtures; route tests separately drive the actual
selector, import completion, dialog, Cancel/Close, retry, and Linux ownership.
Native hardware, Linux Secret Service, and full-flow E2E remain in the final
integration validation slice.

### Desktop Home guidance and education

Home shows account-specific backup and deferred Zcash education below its
balance/actions, including during the initial scan. The manual carousel displays
one card at rest, without faded neighboring cards or automatic rotation. Drag,
arrow keys, and page indicators change the selected card; click, Enter, or Space
opens its action. Hardware accounts never receive software-backup guidance.
Locked or empty wallets expose no setup actions.

Backup opens the existing account-pinned `/setup/backup` flow and uses the shared
completion/snooze policy. Education reuses the existing desktop introduction,
address-types, and things-to-know content at `/setup/education/*`, with a
three-step sidebar and a Home return. Only Skip or the final Continue persists
education completion, through the same account notifier as mobile. Leaving keeps
the reminder pending; save failures keep the page actionable for retry. Education
completion never completes backup, and account changes do not retarget an open
education flow.

Widgetbook: Screens -> Onboarding -> Home setup guidance - Desktop. Deterministic
captures use `desktop-home-setup`, `desktop-home-setup-importing`,
`desktop-gift-education`, `desktop-gift-education-address-types`, and
`desktop-gift-education-things-to-know`, in light and dark themes at 1080 x 720.
The importing layout retains its progress/illustration positions and removes
unused lower spacing so both the card and page indicators fit the default window.
Final native and full-flow E2E validation remains the next integration slice.

### Desktop integration validation

The UI slices through #852 are merged into the desktop umbrella. The validation
slice updates the existing E2E import entries to pass through the new method
selector and follows the Welcome create button's actual action. Six macOS
regtest runners (seven native test executions) passed, including creation,
first/additional import, real sends, Gift claim, and process-restart/unlock
recovery. Coverage, reproduction commands, and remaining native/hardware gates
are tracked in [Desktop integration validation](onboarding/desktop-integration-validation.md).
