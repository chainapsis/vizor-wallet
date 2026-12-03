# Restored voting participation

Home schedules a client-side check for active candidate rounds (including those whose Home card is hidden) after
wallet sync settles with the snapshot available. Detail entry also waits for the same deduplicated
check before preparing voting power. The list preview and submission/recovery
jobs do not start another participation check. Home keeps its card hidden until a positive actionable result is confirmed.
Previously confirmed visibility is retained while checks wait or fail. Settings remains a permanent entry point.

Rust reads the account's Orchard full viewing key and snapshot notes. It derives
real-note governance nullifiers with the pinned `zcash_voting` SDK. This works for
UFVK-only Keystone accounts without QR interaction, spending keys, hotkeys, PIR,
or proof generation. Actual voting still uses the existing signer flow.

The queries name the voter's governance identifiers, so the Dart client sends them
over Rust's voting route (`voting_route_get`, policy in `rust/src/wallet/voting/route.rs`).
It reads `/commit`, `/validators`, then one `/abci_query` per previously unknown real note, four at a
time, at the signed header height minus one. Each request has a ten-second timeout;
a check has a four-minute budget and a 1,024-note cap. It does not query Lambda
with account identifiers. A vote RPC can observe and correlate the queried
governance identifiers; this is not private information retrieval. Do not log
query URLs, keys, evidence, or raw transport errors.

## Proof and trust boundary

The Cosmos vote store key is `01 00 || round_id || governance_nullifier`.
Rust verifies IAVL membership (value `01`) or non-membership, then the multistore
proof for `vote` against the signed header's app hash. It checks chain ID, height,
header hash, time (at most ten minutes old or one minute ahead), validator-set
hash and the Tendermint commit's signature quorum. Missing/pruned/invalid proofs
remain unknown. Valid sibling proofs are retained; unknown notes are not used to
prepare a new delegation. A partial result only changes visibility when its
proven unused subset already meets the voting threshold. Otherwise the prior
display decision is retained.
Without a previous decision, the card stays hidden.

Both proof specifications use SHA-256. ICS23 builds without default features;
verification uses the existing `sha2` dependency through a private hash provider.
The fixed specifications reject other hash operations before invoking that
provider, including operations in non-membership neighbors.

This is a reader anchored to a bundled consensus committee, not a full rotating
light client. The bundled public keys and original voting powers live in
`rust/src/wallet/voting/trust/`. Their hashes must match the pins in `trust/anchors.json`, shown below,
captured from the official RPCs on the listed dates:

<!-- voting-validator-anchors:start -->
| Network | Chain | RPC | Captured | Validator-set hash |
| --- | --- | --- | --- | --- |
| main | zvote-1 | https://vote-rpc-primary.valargroup.org | 2026-11-16 | C2CD3D284498035F3237D4072E1D65E6CB1D8D4962C43AD628B84821014D7866 |
| test | svote-1 | https://stage.vote-rpc-primary.valargroup.org | 2026-09-10 | 6E81F631CB63A527AB5A659529BA8942C46CCF78BA87D1B3AD4CF8AE5BDC2E8B |
<!-- voting-validator-anchors:end -->

The main anchor was refreshed on 2026-11-02 from ten validators with total
power 100 to thirteen with total power 130: four additions, one removal,
and no key or power changes for the nine retained validators. The signed header
at height 10033311 authenticates the refreshed set under both the previous
anchor (`621A1E2C532170C3C0BC2E951D26C1CCA7A0EFB009AA15820D648D336C64F6BD`)
and current quorums. The previous set and this header are retained in
`rust/tests/fixtures/voting-participation/main-anchor-refresh.json`.
The fixed `main-20261102.json` contains real membership/absence proofs and a latest
commit at height 10033812 with signing power 90/130 under the refreshed set
but only 60/100 under the previous anchor. Such latest commits were rejected
before the refresh even though the chain's current quorum was satisfied.
A later height-specific canonical commit can contain more signatures, so
historical full commits alone do not reproduce the intermittent failure.

The initial trust anchor relies on that official HTTPS bootstrap. The current
validator set must hash to the signed header, but need not hash to the bundled
pin. The same commit must have strictly more than two-thirds signing power under
both the bundled original powers and the current powers. Public-key/address
consistency, duplicate validators/signers and voting-power bounds are checked.
New powers cannot inflate a signer's contribution under the bundled anchor.

This permits limited validator replacement and power changes without more RPCs.
It does not advance the trust anchor or implement a time-bounded rotating light
client. Cumulative changes that lose the bundled >2/3 quorum require a reviewed
anchor update. The original committee remains a long-lived trust assumption;
this does not provide automatic protection against compromise of its retired
keys. Custom sources remain unsupported. Regtest retains its explicit disposable
exact-set anchor. Failed checks preserve the last confirmed display decision.

## Automated trust-anchor refresh

`.github/workflows/update-voting-validators.yml` checks the official production
and stage RPCs every other Monday, starting with the week of 2026-11-02. The
weekly cron uses a fixed-date week calculation, so ISO week 53 and month changes
do not shift the fortnight. `workflow_dispatch` bypasses the date gate.

The offline verifier in `tools/voting-validators` imports the wallet's exact
`participation_evidence.rs` implementation. The updater checks recent canonical
commits against both the checked-in and current powers, then verifies public
membership/absence fixture keys against the same header. It checks response
heights and completeness and refuses sets exceeding the wallet's 100-validator
limit. Failed authentication, unavailable RPCs, or invalid proofs stop the run
before any update files are written. It never bootstraps a replacement anchor
from unauthenticated RPC data, and it does not implement multi-hop rotation.

Only validator-set hash changes produce updates. Validator order and proposer
priority do not produce PRs; generated priorities are normalized to zero. Both
networks are checked by default. Changes update the validator JSON, the pin/date/
height in `trust/anchors.json`, the generated table above, active state-proof
fixtures, and `trust/<network>-transition.json`. The transition preserves the
previous anchor, its validators, and the signed header authenticating the new set.
Fixed historical regression fixtures are never regenerated.

After offline and network verification, the workflow opens or refreshes one PR
on `automation/voting-validators`. A successful check that matches `main` closes
any obsolete proposal on that branch; it never edits a fork's PR. Its body lists changed keys/powers, hashes,
the evidence height and timestamp, and verified signing power under both sets.
It does not merge the PR. A merged update reaches installed apps in a release.
If too much of the old committee has rotated to authenticate a recent header,
the workflow fails and a person must review the trust-anchor recovery.

To reproduce locally:

```bash
cargo build --manifest-path tools/voting-validators/Cargo.toml --locked
cargo test --manifest-path tools/voting-validators/Cargo.toml --locked
python3 scripts/test_voting_validators.py
python3 scripts/update-voting-validators.py --check
python3 scripts/update-voting-validators.py --summary-file /tmp/voting-validator-update.md
```

`--check` makes no network requests and uses fixture header times for replay.
Online verification always uses the current clock. `--network main` or
`--network test` scopes a manual update; selected updates are prepared together
and validated before publication. The tool only reads public committed fixture
keys and never opens wallet files or derives governance identifiers.

## Persistence and recovery

Before note inspection, the coordinator loads the durable local round plan
using the authenticated round's complete proposal IDs. Actionable recovery or
remaining local proposals restore Home visibility; full completion hides it.
These decisions do not require the participation RPC, even when the Home
summary is missing. Participation backoff does not block local recovery when
round details are already available. New round details still require the
existing config/status data path; this is not a fully offline discovery path.
An explicit forced check still inspects notes after saving the local decision.

Each verified note observation is stored in Dart app-private ordinary files beside
its wallet DB (`<wallet-db>.voting-cache`), not secure storage. The scope is
network / account UUID / round ID / snapshot / governance derivation version.
Records hold the full governance store key, a used/unused flag and proof height;
they contain no viewing keys, spend keys, note plaintext or vote secrets.
Both used and unused observations persist until the round ends. The current
policy assumes voting occurs only in this app and the Tendermint voting chain
has finality: no TTL or periodic revalidation of a known note is performed.

Full wallet reset sweeps wallet-named voting-cache directories in the app's
support directory after draining voting work. It does not depend on the current
secure-storage DB name, so cache deletion can be retried after a partial reset
has already erased that name. One failed directory does not prevent cleanup of
the others; failures still make reset report an error. Per-account deletion
continues to remove only that account's observations.

Rust re-derives the current snapshot candidates and calculates eligibility from
the known unused subset. Only unknown keys require RPC. A shared header is
verified once and each note proof independently; successful siblings survive
partial failures. Existing durable delegation confirmations promote matching
notes to used without an RPC, including confirmations recovered after restart.
Merging is monotonic: a late unused result cannot overwrite used.

Consecutive failures back off for 1, 2, 4, 8, 16, then at most 30 minutes, per
network/source/account/round. Home reentry, foregrounding, sync completion and
relevant provider changes can retry after that deadline; the deadline alone
does not start a retry, and the Home minute timer never checks participation.
Only remaining unknown notes are queried.
Backoff lives in memory and resets after success. Cancelled work (lock, account
or source change) and incomplete sync do not increase the delay.
Detail's **Check again** refreshes round details and reevaluates candidates and
eligibility, reusing known note observations.

Each durable fact stores an `unknown`, `show` or `hide` decision separately from
`needsRecheck`. A successful participation result confirms `show` only when
`remainingEligible` is true; `unavailable == false` alone is insufficient (it
also includes empty wallets). Existing local bundles require the recovery planner
with the round's proposal IDs before deciding whether work remains. Missing
proposals or a failed planner call preserves the previous successful observation.
Eligibility-only positive results are not enough to promote an unknown card.

Sync progress heights never invalidate a decision. Dart registers inspected
snapshot heights using tiny revision files. Rust changes those tokens before
an actual affected scan/rewind and after affected Orchard note mutations.
Scans entirely above a snapshot leave its token unchanged, regardless of how
many new blocks arrive. After sync, a changed token triggers local candidate
reevaluation; unchanged governance keys reuse their observations, and only new
keys are queried. A token change during evaluation rejects the round summary
while retaining verified note observations. This supports Zcash rescans/rewinds
without assuming monotonically increasing displayed progress.

Home summaries are also ordinary files. Home renders before loading them
asynchronously; a saved show decision restores independently of sync or RPC.
App bootstrap does not wait for voting storage. Loaded summaries stay in memory
across Home reentry.
There is no old-cache migration. A changed round snapshot discards the old
summary; closure, deadlines, completion and account/source/network scoping
remain independent of sync. Explicit terminal round status deletes its note
files and prevents late writes from recreating them. Missing listings or an
individual proposal ending do not delete the whole round cache. Tiny snapshot
revision/ended-round markers remain until wallet reset; account deletion removes
that account's notes. Real voting/recovery records are not disposed with caches.

Verified used notes are excluded from new eligibility, precomputation and all
software/Keystone delegation preparation paths. The adapter retains the SDK's
selection layout, witness, proof and signing algorithms. The sidecar's
`vizor_voting_participation` table belongs to Vizor and is cleared on account
deletion. Existing bundle plans are never rewritten: local recovery takes
precedence, including when a bundle was concurrently prepared.

If some unused notes still meet the SDK's voting threshold, voting remains
available with that subset. If used notes leave no eligible bundle and there is
no existing local bundle state, Home hides the card and detail explains that
voting cannot be restarted on this device. This means the snapshot voting rights
were used for delegation; it does **not** prove every proposal was voted on.
Lost voting hotkey secrets cannot be recreated from a wallet seed or Keystone UFVK.

All asynchronous checking/persistence registers with the account deletion/reset
drain before its first await. Account/network/source/lock changes cancel results;
queued checks are serialized and concurrent checks for a round share one future.

## Not enforced on the SDK round-session branch

Discovery still runs and still records the exclusion set, but **bundle
planning does not currently consult it.**

`participation::filter_notes` used to run inside `participation::prepare_bundle`,
which replaced the SDK's own bundle preparation. Once voting execution moved
into the SDK round session, the SDK derives the note set itself:
`delegate::prepare_delegation_bundle` (reached from
`delegation_pipeline/proving.rs` while proving) re-plans from an unfiltered
selection and then calls `require_bundle_notes` against the persisted rows.

That makes partial filtering worse than none. A plan persisted from a filtered
set fails the SDK's own check with `bundle_index N notes do not match persisted
setup`, so filtering in `setup_delegation_bundles` alone would break delegation
for precisely the wallets that have exclusions. The note set has to be derived
identically everywhere, and one of those places is inside the pinned SDK.

Re-enabling this needs the SDK to filter its own selection — a note-filter hook
on `DelegationPipeline`/`prepare_delegation_bundle` — after which
`setup_delegation_bundles`, `check_voting_eligibility`, and snapshot precompute
can all filter again. `prepare_bundle` is kept as the reference for what that
wiring looked like.

## Validation

The JSON fixtures in `rust/tests/fixtures/voting-participation` contain public
mainnet/stage signed headers, validator sets, and actual membership/non-membership
proofs. Tests use each fixture header's timestamp, so they remain deterministic.
Corruption tests cover signatures, validator power, app hash, query key/height,
proof bytes, value, wrong network and stale/future headers. Deterministic signed
headers also cover partial validator replacement, changed powers, both strict
quorum boundaries, forged validator addresses and duplicate signers. No private wallet
material is included.

## Mobile reinstall regtest E2E

Run `scripts/e2e/flutter-ios-regtest-mobile-voting-reinstall.sh` with an explicit
`SIMULATOR_UDID` when multiple simulators are booted. The existing mobile voting
runner also asserts that a fully completed vote removes its Home card and
persists the confirmed hidden decision. Before voting it checks unused note
observations on disk; after delegation it checks that used observations persist.

The reinstall runner keeps the same Zcash and vote chain alive between two
Flutter integration invocations. Phase one imports, syncs and votes through the
real mobile UI. The host verifies the app is uninstalled after Flutter test cleanup,
explicitly uninstalling it if the Flutter runner leaves it installed. Phase two asserts the old DB/sidecar are absent, clears only
the regtest app's surviving secure storage, and imports the same mnemonic from
birthday 1. The test checks that the ordinary voting-cache directory is absent
before cleanup, rather than inspecting an obsolete secure-storage key. No
database, voting hotkey, progress or participation cache is copied.

Tests configure transport/source support and the newly created local chain's
trust anchor. They do not override eligibility, participation, Home visibility,
or cryptographic verification. The regtest anchor is immutable for that process
and is never consulted for mainnet/testnet. The gateway relays actual CometBFT
proofs and records aggregate request counts without logging queried identifiers.

The restored Home assertion requires an active round in the actual cached list,
a synced snapshot, verified used notes, no remaining voting rights and no local
recovery state. It then asserts the card is absent, checks Settings/detail access,
and checks that Home reentry does not repeat participation RPCs. Request counts
are compared against the start of the restore phase so first-phase requests
cannot satisfy the restored-check assertion. Both unused and used observations
are reevaluated with a fresh client and a forced check, proving disk reuse without
additional participation RPCs. Initial hidden UI alone never satisfies the test:
it requires a confirmed hide decision. Screenshots are
saved under `.regtest-voting/logs/screenshots/`.

Home participation work stops at asynchronous boundaries when Home is left or
the app backgrounds. An already dispatched request may finish; subsequent
requests, evaluation and remaining rounds are skipped. A new Home visit gets a
new scope, while explicit detail checks remain independent of Home visibility.
Round details are retained in memory per network/config/account/round only while
waiting for snapshot sync, avoiding repeated detail requests during that wait.
Manual retries fetch fresh details.

Within one participation check, a transient HTTP failure retries only that request
once after 300 ms. Successful responses and the selected proof height are retained.
Permanent HTTP errors, malformed data and failed proof verification are not retried
inside the operation. The four-minute budget and Home cancellation still apply;
a final failure falls back to the coordinator's exponential backoff.

When preparation finds no unknown snapshot notes, no participation RPC is sent.
Rust rereads the wallet and reevaluates the same candidate fingerprint using
locally stored observations. The existing local result/persistence path still runs; zero notes never
means previously used voting rights. It confirms a hidden Home decision when
there is no actionable local recovery.

## Discovery revision regtest E2E

All voting runners use a loopback `/v1/voting/discovery/prod` endpoint. The
minimal implementation follows lambda-server's `src/voting/discovery.ts` and
`route.ts`: a canonical SHA-256 of the local static config checksum, dynamic
config, and sorted round ID/status/end/title fields, returned with schemaVersion,
scope and checkedAt. Mutable vote counters and tree roots do not change the
revision. It computes a fresh snapshot on demand; it does not reproduce the
Lambda scheduler, database or CDN. No deployment configuration, credentials or
production checksum is copied. Only the two public config files are served.

The integration override opts the exact local regtest source into discovery;
production scope selection remains unchanged. Mobile tests use Home's real
refresh lifecycle. Desktop tests explicitly invoke that refresh because their
sidebar entry is permanent. Every runner checks discovery/config/list counters
so silently bypassing discovery cannot pass.

Run `scripts/e2e/flutter-ios-regtest-mobile-voting-discovery.sh` for the hidden to
visible transition. It creates two real rounds, initially authenticates only A,
then votes A through the existing flow. Tab navigation proves unchanged revisions
retain the hidden entry without full refresh. A label-only config publication
changes the revision but keeps Home hidden. Publishing the signed B entry changes
the revision again; while config delivery is held, Home must remain hidden. After
release, real participation verification must show B and the Home card. The test
checks disk persistence, cache reuse on reentry and navigation into B. It never
clears caches, overrides the decision, advances the clock or forces a refresh.
The publication controls are enabled only for this dedicated runner and accept
fixed preverified local stages, never arbitrary config or filesystem paths.
