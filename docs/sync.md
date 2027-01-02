# Sync

How a wallet sync runs: the Rust engine that downloads and scans compact
blocks, and the Dart provider that starts it and keeps the wallet current.

## Sync Engine (Rust-only)

The entire sync loop runs in Rust (`rust/src/wallet/sync_engine/mod.rs`). A single call from Dart (`startFullSync()`) triggers the full pipeline:

1. tonic gRPC → lightwalletd (TLS via `tls-ring`)
2. Download subtree roots for Sapling, Orchard, and active Ironwood. Downloads overlap the second-to-last shard row and start earlier when any preceding row lacks a completion height. A first attempt on a fully scanned wallet within 1,000 blocks of the tip can skip this step when every completed shard has its root, including any older shard below the newest root, and each pool's newest root ends at least 100 blocks below the scanned tip. A failed eligibility check or a newly completed shard sends the sync through the download path. The downloaded completion heights are used for note stabilization. When needed, the pool streams run concurrently over the shared HTTP/2 channel while startup transparent UTXO refresh runs. `SubtreeFetch` aborts the background task on drop, including early errors and cancellation.
3. Download compact blocks into memory (in-memory `MemoryBlockSource`, no file I/O),
   four batches ahead of the scan (`PREFETCH_DEPTH`), each on its own request
   and planned with the same byte budget as the scan, so up to five batches'
   worth of compact blocks are held at once. Blocks stay protobuf-encoded
   until the scan reads them (`MemoryBlockSource`), since decoded they take
   about 1.8 times their wire size; a tip batch that cuts in between
   history batches keeps the queued ones, and a Verify range a new tip puts at
   the scan frontier is scanned together with the queued batch it falls in.
   A queued batch whose download fails with a network error sooner than any
   lightwalletd timeout (a stream reset, a refused connection) is retried in
   the background after 1 s and again after 4 s
   (`retry_quick_prefetch_failures`); a timeout, or a failure left after the
   retries, is downloaded again inline when the scan reaches the batch.
   With Tor and Private queries on, a session whose estimated download
   reaches `DIRECT_BLOCK_DOWNLOAD_MIN_BYTES` fetches its main-scan batches of
   ChainTip, Historic and LatestPoolActivation ranges, and Verify batches
   above the blocks scanned before the session, directly (see Direct block
   connection below).
4. Scan from memory: trial decryption (`decrypt_cached_blocks`), then the
   scan and write (`scan_decrypted_blocks`). While a batch is written
   (`put_blocks`), the next queued batch, if its download has finished, is
   already being decrypted on the scan's pool (`start_next_decryption`, see
   Scan power), so its decryption overlaps the write. The next scan uses that
   decryption only if it covers the same blocks with the same viewing keys,
   and decrypts again otherwise; it holds one more batch's decryption results
   in memory. A tip batch scanned between history batches keeps that
   decryption for the queued batch, whose work cannot be stopped once started.
   A batch takes as many blocks as fit a
   compact-block byte budget (about 31 MB on desktop, 11 MB on mobile), up to
   10,000 blocks on desktop, 1,000 on mobile and 300 in background mode (each
   batch also pays a fixed serial cost after its scan, so sparse history wants
   long batches). Bytes
   are estimated from the compiled mainnet tree sizes and the downloaded subtree
   completion heights, so the dense spam window gets short batches without
   hardcoded heights and the estimate sends no request; past the compiled table
   and off mainnet, where nothing says how dense blocks are, a batch takes at
   most 2,000 blocks (`UNPLANNED_BATCH_BLOCKS`). The wallet backend's
   `put_blocks` skips work on history scanned after newer ranges: when no height
   in a batch is retained and each tree already holds `max_checkpoints` newer
   checkpoints, the batch adds none, and a
   note-free shard wholly inside it that is already stored as its downloaded
   subtree root is not rebuilt. Rebuilding never compared that root with the
   computed one, and the roots above the shards, which anchors and witnesses
   use, come from the downloaded roots cached in the tree's cap either way, so
   the trust is unchanged. Only the shard's own row differs: it keeps the
   downloaded root instead of the computed subtree, which is read only if a
   truncation drops the cached roots above it. With matching roots the tree rows
   come out the same as without the skip. About one in 16 such shards (random
   per process), and every shard with a wallet note, is rebuilt and its stored
   root compared; a mismatch is logged once per process
   (`stored_root_mismatches`), fails nothing, and turns the skip off for the
   rest of the process. The backend also keeps a tree that a batch inserts
   nothing into, as Ironwood's is before its activation, to `max_checkpoints`
   checkpoints. Without that, it gains one at every height another pool
   checkpoints and prunes only some of them once inserts begin: about 1.4
   million Ironwood rows after a full restore, or about 1,600 with the history
   skip above, against 784 with the pruning.
5. Enhancement: before routing requests, try to restore missing sent records
   for mined Ironwood payments between wallet accounts. Deleting the sender
   can leave the transaction with the recipient. After reimport, the scan
   rediscovers the spent note. If the complete transaction is queued and
   stored locally, the wallet can decrypt it again without a network lookup.
   This also works for requests from an earlier policy generation. It never
   renews their network authorization. See the
   [enhancement guide](../rust/src/wallet/sync_engine/enhancement/README.md#local-shared-payments).
   Status observations come
   from `transaction_status_work()`, which routes each obligation to public
   `GetTransaction` or private Status PIR. Payload recovery comes from
   `transaction_enhancement_work()`. `transaction_data_requests()` feeds only
   transparent-address history (`TransactionsInvolvingAddress`). librustzcash
   persistently requests `GetStatus` only when compact-block scanning cannot
   observe the transaction's mined state. During recovery, Vizor separately
   excludes previously mined transactions from resubmission while a pending
   scan range can still restore their mined heights. A public payload request
   that fails with anything but "not found", or returns an unusable reply,
   stays queued and does not fail the attempt: the session holds that
   transaction back from later checkpoints for 30 s, then 60 s, 120 s and
   300 s, and a sync that ends with it held completes and leaves it for the
   next sync, as private payload work is. A local database failure while
   storing a payload still fails the attempt. A private status lookup that
   cannot tell whether its transaction is absent (`CoverageIncomplete`) fails
   the sync without a retry, unless this wallet built the transaction and the
   tip is within 100 blocks past its expiry: that one is asked again at the
   next block and the checkpoint continues (`status::coverage_may_arrive`). A
   ZIP 320 payment round is such a transaction on every TEX send. Imported
   transactions and those without an expiry keep the failure.
   Private Ironwood payload recovery drains sorted positions in batches of at
   most 4,096, keeping each PIR row together. Successful replies are stored as
   they arrive; uncovered positions stay pending without a public fallback.
   Between batches, 30-second-old routing is refreshed; if it remains stale,
   unfinished work waits for the next checkpoint. HTTP 409/410 forces one
   refresh and retry of unfinished work. Cancellation or request refusal stops
   the drain.
6. Progress streamed to Dart via FRB `StreamSink` per batch. Each event has a
   `kind` (`SyncEventKind` in `sync_engine/mod.rs`, which replaced the old
   `is_complete` flag): `Progress`, `Completed`, or `FollowupUpdated`.
7. After `Completed`, two follow-up loops run under the same cancellation and
   never fail the sync: private transparent recovery over the transparent PIR
   service (`transparent_followup`,
   `sync_engine/transparent_ledger.rs`, a no-op unless Private queries selects
   it) and transparent txid details (`sync_engine/transparent_details.rs`, over
   txid display PIR under private policy or gated `GetTransaction` otherwise).
   Background preparation syncs (mode 2) skip both. When one changes wallet
   data it reports `FollowupUpdated`, and Dart re-reads balances, history and
   open receipts without counting a second completion. The stream and the
   `SYNC_RUNNING` guard end only after the follow-ups (and the deferred
   inactive-account UTXO refresh) finish.

Single DB connection reused across entire sync (opened once, passed to all operations).

Private swap receiver recovery is not part of this pipeline. A separate bounded worker (`sync_engine/swap_private.rs`, see `docs/near-swap-receiving.md`) runs it over receiver PIR without occupying `SYNC_RUNNING`. It never adds scan keys, retains compact blocks or delays block sync.

In debug builds, every minute a session logs where its time went (`SyncTimingSummary`): batches and how many went direct, blocks and megabytes downloaded, time waiting for downloads and for tip checks, scan time and the scan power level. The direct block connection and its reconnects are described below.

Chain tip during a sync: fetched at the start, after batches within 10,000 blocks of the tip (`HISTORY_TIP_CHECK_DISTANCE`) at most once every 5 seconds (`FINAL_TIP_REFRESH_MIN_AGE`) and at most once a minute after batches below that (`HISTORY_TIP_CHECK_EVERY`), every 10 minutes and before completion. A rewind-free final batch matching the startup tip height and hash within 5 seconds (`batch_verifies_recent_initial_tip`) can skip the post-batch tip fetch and satisfy completion validation as of the startup observation. With no batch scanned, a startup tip proved unchanged can also satisfy completion validation within that window. Other batches that skip their post-batch check require completion validation. For the final-batch shortcut, a scan that outlasts the original 5-second window refreshes the tip before completing. Status lookups and any released-transaction fresh-tip check for the final-batch shortcut run at the completion checkpoint. A restore over Tor otherwise waited on a round trip after every batch. During scanning, status lookups run only on batches that check the tip, so a recovered status is completed against the check that follows its lookup; between checks, resubmission and status lookups wait. A transaction that compact blocks cannot show, such as the payment round of a TEX send, may be asked for the first time only after an absence that takes scanning past its expiry height. The backend stops offering the lookup 100 blocks past that height, so the checkpoint asks it separately (`dormant_statuses`), where no answer defers it to the next sync instead of failing this one or delaying its later checkpoints, and history shows the transaction as pending instead of expired until one answer from its expiry height or later. Private queries ask no public status: there history shows the transaction as pending until the private ledger covers the address it spends through its expiry height, which either shows the spend or settles the expiry (`uncovered_private_spends`). The post-batch fetch is requested when the batch's scan starts (`TipPrefetch`), so its round trip overlaps the scan; it counts as validated when it was requested, it runs whatever the wallet holds, and resubmission judges expiry against it. It predates the batch's status lookups, so a batch whose lookups released a transaction (with resubmission allowed) fetches the tip again after them, as the completion path does for its own releases. That second request is the only wallet state the tip requests show: that a status was released. After an unchanged tip the rebroadcast shows the same; after an advanced tip the rebroadcast waits for a later check. The mempool observer also writes new tips to the DB during a sync, so a ChainTip range can start past the loop's tip: the loop takes the first pending range at or below its tip (`next_pending_scan_range`), and with nothing else pending refreshes the tip once per range start (`refresh_tip_for_queued_range`) before ending the attempt with a continuity error.

When downloading the batch that reaches `current_tip_height`, the engine also prefetches `GetTreeState` for the predicted completion anchor (`current_tip_height - trusted_confirmations`) concurrently over the shared HTTP/2 channel so `repair_anchor_root_mismatch_if_needed` avoids a serial tail round trip. The prefetch is aborted on drop/exit, invalidated on any reorg or rewind, and falls back to a live `GetTreeState` call if the anchor height or block hash differs or the prefetch fails.

Rewinds (`ledger_discovery::truncate`, used after a scan continuity error, a reorg the tip hash proves, a payment-link claim and `rewind_to_height`): the backend truncates to the newest checkpoint at or below the requested height. A checkpoint row can point at a leaf its tree has already merged into a parent, and truncating to it fails (`CheckpointPruned`), so the rewind retries below it in a fresh transaction, first skipping that pool's other checkpoints whose leaves are gone. It can land thousands of blocks below the request and rescans from there; there is no depth limit, and the requested and reached heights are logged. Each rewind deletes the witness check's clean marker in its own transaction, so the next completion runs `check_witnesses` even when the replacement chain reaches the marked height or the run that rewound stops early. A rewind keeps the tree positions of the notes it un-mines. When the check returns repair ranges or a position past the tree, the positions of notes whose transaction is unmined are cleared first, since no rescan can mark a leaf the wallet does not own; a transaction mined again gets its position back on rescan.

Witness checks (`queue_witness_repairs_if_needed`) inspect a read-only wallet
outside the shared writer lock. After taking the lock, the same independent
observer connection compares `PRAGMA data_version`; any intervening commit
causes a serialized recheck, and a replaced wallet file is rejected. The lock
stays held through orphan-position cleanup, any follow-up check, and the clean
marker or repair-queue update.

Scan power (`sync_engine/scan_power.rs`): each batch scans at the level `set_sync_scan_power` last set. Full uses rayon's global pool (every core, default priority); Efficient a pool of half the cores at utility QoS (nice 10 on Android), which moves Apple devices to the efficiency cores. Efficient runs a batch's decryption, the decryption of the next batch started ahead and the write (`decrypt_cached_blocks`, `start_next_decryption`, `scan_decrypted_blocks`) on a worker of its pool, so the decryption tasks they spawn land there; the scanning thread blocks on their results while holding one worker, so the pool keeps at least two threads. On iOS and Android `SyncNotifier` listens to `com.zcash.wallet/device_power` (thermal state and Low Power Mode / Battery Saver), logs each state in debug builds (`Device power: thermal …`) and feeds `syncScanSlowdownProvider`, which gives a reason (critical before power saving; nothing through serious) once the sync job has run three minutes, so a catch-up that finishes sooner stays at Full; the job's clock survives retries and stops when a sync completes. `SyncNotifier` sets the level from that reason, Efficient while there is one, and the keep-awake screen shows it under "Vizor is syncing". Android maps its thermal status onto the iOS scale; it does not read the thermal headroom, which has no level past severe. Desktop stays at Full.

Progress percentage (`sync_engine/progress_work.rs`): the share of estimated scan work finished for one sync job. Work for a range is a weighted sum of its blocks, Sapling outputs, Orchard and Ironwood actions, and planned batches (counted with the engine's byte budget and foreground block cap); output counts come from the compiled mainnet tree sizes and downloaded subtree completion heights, so the estimate sends no request. Blocks alone stall for most of a full-history sync (the 2022 sandblasting window holds nearly all outputs), and outputs alone stall on the long sparse stretch before it. `mark_sync_started` claims the job (the stored one, including one whose scan finished before the attempt could complete, or a new id) in `ext_vizor_sync_meta`, where its id, total work and fraction stay until `mark_sync_completed` clears them, so retries, endpoint fallbacks and relaunches resume the same fraction (`get_sync_status` exposes it; the bootstrap carries only a cached balance, so an unlock and the first sync after a launch read it before starting). Within an attempt, new pending work (tip growth, rewinds, repairs, new ranges) raises the total; it never restarts the denominator. Work found after the main scan drains (witness and anchor repairs, blocks a final tip refresh adds) shows as Checking instead: events carry `checking` with that queue's own block fraction while `percentage` stays at 1.0, and `retry_progress.rs` keeps the Checking stage across `run_sync_inner` retries (the job already carries the main scan's fraction). A relaunch does not keep it: the work Checking found raised the job's total, so a process killed in that stage resumes at the lower fraction as a main scan. The job is saved every 15 seconds while an attempt scans, at once for the batch that finishes the scan, and once more, marked closed, when the attempt ends however it ends (completion clears it instead). Work that appeared between attempts (blocks mined meanwhile) keeps the stored fraction and rescales the rest; so does less work after a closed attempt, which went away unscanned (a deleted account). Less work after a killed process is scanning done since the last save and counts as progress. Only new work larger than what the job finished (and than one reference batch), or any real catch-up after a job that had scanned everything, replaces the job under a new id. The job also saves the work model it was counted in (every constant of the estimate, its code revision and the newest compiled checkpoint); a job saved under another model, as after an app update, keeps its fraction and rescales the rest whichever way the new measurement differs, unless its scan had finished. Every event carries `sync_job_id`; Dart restarts the display only for a new job.
Progress events carry `has_new_tx` to refresh balances and recent activity before completion. `ScanSummary` counts only Sapling and Orchard notes. When those counters are zero and a batch contains Ironwood actions, the sync reader checks for a wallet note received or spent in the committed scan range (inclusive start, exclusive end). A failed lookup requests a refresh and lets the scan continue.

Direct block connection (`open_block_download_lwd_transport` in `sync_engine/lwd.rs`, `DirectBlockRoute` in `sync_engine/mod.rs`): with Tor and Private queries on, a session whose estimated compact-block download, counting only the ranges it may fetch directly (`direct_download_bytes`), reaches `DIRECT_BLOCK_DOWNLOAD_MIN_BYTES` fetches its main-scan batches (`GetBlockRange`, the batch-start `GetTreeState`, and `GetBlock` for the predecessor's hash when the first block carries none) over a direct connection. Compact blocks are public, and one Tor circuit would take hours for a restore. The threshold is per platform, like the batch sizes: 256 MiB on desktop, which keeps syncing in the background (about 13 minutes on one circuit, roughly seven months of recent blocks), and 8 MiB on mobile, where sync runs only on screen (about 25 seconds, roughly five days). It applies only under Private queries: the direct connection opens alongside the session's Tor one, so the server can tie the two together by timing, and Private queries keep address and txid lookups off that Tor connection. Without them every block download stays on Tor. The opener skips the direct-route lease and never dials an onion server (`block_download_can_go_direct`): only Tor reaches one, and a direct dial would send its name to the system resolver. The connection opens with the session, before the Checking stage, only if Tor was already on when the session opened its route, and its opens stop with the session. The session still opens its Tor route first and fails closed with it.

Only main-scan batches of ChainTip, Historic and LatestPoolActivation ranges, and Verify batches above the blocks scanned before the session (the frontier continuity check, often merged into a full queued batch), use the direct connection (`batch_uses_direct_connection`). Checking-stage batches, Verify batches over already-scanned blocks (witness repairs a stopped session left), FoundNote and OpenAdjacent ranges, and every request that carries an address, txid or transaction stay on Tor.

If the direct connection cannot open, the session downloads over Tor. A direct batch that fails, queued or not, is downloaded again over Tor, and three failures in a row (`DIRECT_BLOCK_FAILURES_BEFORE_TOR`) move the session to Tor. After `DIRECT_BLOCK_RETRY_AFTER` (a minute, doubling with each demotion up to `DIRECT_BLOCK_RETRY_MAX`, ten minutes) the session opens a fresh direct connection at the next batch that would download directly, and restarts its queue. A connection that could not open within `DIRECT_BLOCK_OPEN_TIMEOUT` (20 seconds; the TCP connect timeout does not cover name resolution or the TLS handshake), or a reopened one whose first batch fails, waits again. A connection that stops answering fails every request on it while a fresh one to the same server works, as on a phone restore where three queued batches timed out together. HTTP/2 pings close such a connection about 35 seconds after its last frame, so requests sent after that reconnect instead of waiting out their deadlines; requests already in flight still end at their own. Only a multi-threaded runtime pings (`keep_alive_fits_runtime`): background migration preparation scans on its single runtime thread, and hyper checks the ping deadline before it reads the reply, so a long scan there would close a healthy connection.

A direct session shows the server the device's IP address with the birthday bucket or resume height, and a reconnect after the device changes networks shows the new one, which the continuing block range ties to the first. Timing can still tie the session's Tor requests to it. The ranges left on Tor still show: a FoundNote range scanned out of order ends a direct batch, or leaves a gap, at a public subtree boundary, so the server can infer which shards hold the wallet's notes. The connected settings copy therefore says Vizor uses Tor to protect the IP address rather than promising that every request goes through Tor, and does not list this exception.

Automatic retry: `run_sync_inner` wraps `run_sync_impl` with exponential backoff (3 retries, 2s/4s/8s). Cancel and mode-change are checked during retry wait. Both FRB and C FFI paths benefit. With Tor on, a retry opens its connection on a fresh isolated circuit, so a bad exit does not fail every attempt; a first attempt uses the client's shared circuit.

All sync log messages include `[Xs]` elapsed time from sync start (set once in `run_sync_inner`, consistent across retries). Errors are logged via `log` crate (forwarded to os_log subsystem `frb_user` by FRB `setup_default_user_utils()`). Log level set to `Info` to filter verbose rustls TLS logs. Rust logs are NOT visible in `flutter run` terminal — use `log stream --predicate 'subsystem == "frb_user"' --level info` in a separate terminal.

### Historical recovery

When the wallet opens after upgrade, it checks once for positive Sapling,
Orchard and Ironwood notes mined before their account birthday without a
commitment position. Triggers observe subsequent note writes and late mining
updates. The one-time key path retains its own rules. Each account has at most
one pending row in `ext_vizor_shielded_history_recovery`, keyed by UUID with
the earliest known height. Removing an account removes its request.

At a scan boundary the Rust owner lowers only the affected account's birthday
via `rewind_to_chain_state`, using the normal mainnet checkpoint grid. The
wallet shares a scan queue across accounts. It must replay through the tip to
find later spends, even when the original scan had reached the tip. A rewind
invalidates the progress job, witness marker and transparent freshness checks.
The request survives restart until scanning finishes and ordinary mined notes
in the affected range have positions and nullifiers. Completion checks for
new requests under the wallet write lock. If a transaction lookup has queued
more history, the same Rust sync resumes before reporting completion,
without consuming an error retry. With no active sync, polling checks local
completion even at an unchanged tip.

An affected account returns `ShieldedRecoveryRequired` while pending. Its
persisted display snapshot is removed and cannot be saved again during
recovery. Dart discards the remembered amount and stale in-flight reads while
retaining transaction history and accepting the replacement job's progress.

### Private transparent recovery

If a trusted, settled private pass leaves unmatched spends, Vizor may replay
from the start of the shard containing the requested start. The boundary
comes from the shard map already returned to Zakura. A known public receipt
missing from a candidate ledger can also justify an earlier start. Earlier
supported coverage is reused across runs. The extra pass shares the original
account deadline and still requires the normal anchor checks and activation
rules. Publication lag, capacity limits and cancellation cannot trigger it.

An older local public receipt outside that shard can justify a checkpoint
rescan when local block data is missing. PIR data alone cannot lower a chain
birthday. With no verifiable way to close the gap, a one-hour `MissingHistory`
hold reports a stalled transparent balance. An entirely unseen old deposit
with no later activity may remain undiscovered. Private recovery never sends
an address, outpoint or transaction ID to lightwalletd.

For a multi-account run, the initial passes share the two public transparent
history GETs (shard map and Init) in memory. Concurrent callers wait for a
single fetch of each document, with their own cancellation and deadlines.
Zakura still checks the map digest, schema and wallet chain for each account.
A publication refresh, stale revision or failed pass retires the shared
documents. A new server selection or network route also prevents reuse.
Retries and later runs fetch fresh data. Filters, manifests, setup, queries,
direct connection pools and Tor circuits are never shared across accounts.
Tor keeps a separate isolation context per network request.

The post-sync transparent follow-up starts with the active account and runs
at most two account lookups concurrently. On a switch, the newly selected
account gets the next free slot if still queued. This preserves in-flight
requests, the order of other accounts, and per-account retry deadlines.
Each account has its own companion and
shard boundary. The single wallet connection serializes settlements and
promotion. A service outage stops dispatch and cancels the in-flight peer
before the sync guard is released. Once the currently selected account has
settled and been considered for promotion, `FollowupUpdated` lets Dart
refresh it while other accounts finish. The normal final refresh still
covers all accounts. Neither event bypasses balance authority checks.

The post-sync follow-up in `sync_engine/transparent_ledger.rs` tracks retries
in memory per wallet and account. If PIR preflight detects a known server
incompatibility, recovery enters a one-hour `IncompatibleServer` hold immediately.
Other invalid passes (`SourceError::Invalid`) may reflect a temporary mismatch
between the chain and the recovery target.

- The first invalid pass delays the next attempt by 10 seconds. A second
  consecutive invalid pass delays it by 30 seconds from that failure. A new
  block cannot shorten either wait. Once a deadline passes, the tip poll can
  retry the accounts whose waits expired even at the same height.
- A third consecutive invalid pass clears the retry deadline and starts the
  same one-hour hold. A successful pass, even one with work pending, resets
  the count. Cancellation leaves it unchanged.

When the completed foreground stream closes, Flutter arms a one-shot tip
check for the earliest unheld account deadline, including publication lag
and capacity waits. Rust supplies the remaining time rounded up to the next
millisecond. The normal tip check revalidates eligibility and the periodic
poll remains a fallback. A new sync or stopping polling cancels the timer.

During the hold, sync skips private transparent recovery for that account.
When the hold expires, the account can participate in the next eligible run.
Expiry alone does not trigger a retry at the same tip.

Changing the selected private query server clears invalid-pass backoff and
`IncompatibleServer` holds across wallets. Rust also forgets each affected
wallet's last recovery tip, so the next sync can retry against the new server
without waiting for another block. Unrelated evidence holds and waits requested
by the service remain in effect.

### Post-quantum discovery

Before reporting completion, Rust runs Quantum-Safe (post-quantum, PQ)
discovery over the sync's own channel once the tip reaches the network's PQ
activation (`can_discover_bonsai`). Discovery needs public transparent
lookups, so it is skipped while Private queries are on, and ordinary sync
still completes. The rules:

- Only the active account is discovered (every account with PQ keys when no
  active account is known), so a new block costs the same however many
  accounts the wallet holds. Another account is also discovered while one of
  its signed payments waits to be rebroadcast (`awaiting_rebroadcast`), since
  only that account's discovery retries the payment. An account switch starts
  discovery for the new account from Dart (`refreshAfterAccountSwitch`).
- An account takes part only when it has stored PQ keys and this build
  supports its signer (`bonsai::supports`): software accounts, plus Keystone
  and Ledger accounts in the default `bonsai-hardware` build. An unsupported
  account with leftover keys still completes sync.
- A cancelled sync stops discovery. Like the transparent UTXO refresh, a
  discovery failure for the active account (any account, when none is known)
  fails the sync, which retries and then shows Home's sync-failure notice.
  Another account's failure waits for a later sync.
- Discovery (`within_refresh_limit`) and the rebroadcast pass after it each
  have a 60 s limit. A rebroadcast is best effort, like legacy
  resubmission: a failure skips that payment until a later refresh and never
  fails the sync. With Tor on, each PQ send and each rebroadcast, with its
  broadcast check, opens its own circuit (`open_isolated_lwd_channel`), as
  legacy sends do.
- Completed discovery fills the account's Receive address slot,
  `ext_vizor_bonsai_receive` in the wallet DB (`keys::receive_bonsai_address`).
  The slot holds the external receiver at key index 0, issued by the SDK once
  and never rotated: payments, later discovery and repeated syncs leave it
  alone, and a failed write keeps the address already there (a Ledger import
  can show its imported address before the first discovery). The SDK still
  owns the key window, held keys and settlement. Account deletion removes the
  slot in the same transaction, and a full reset removes it with the wallet
  DB. `get_cached_bonsai_receive_address` only reads the slot: no migration,
  issuance, discovery, network I/O or scan wait.
- Completed discovery also admits mined, legacy-funded PQ payments into the
  ordinary wallet's transaction and spend tables and the SDK's
  parent-retrieval queue (`bonsai/legacy_recovery.rs`). The SDK doesn't yet
  count a PQ output as wallet involvement, so without this a seed restore can
  miss an already-spent transparent ancestor and read a self-transfer as a
  receipt. Admission does no network I/O. The normal sync worker fetches the
  queued parents through the existing public/private route policy, so no
  address-query or Tor gate is bypassed.

### Hybrid payment discovery

On NU9 devnet an Ironwood output can carry a 1,690-byte post-quantum payload,
which the scanner needs to recognize a payment to the wallet's PQ address. How
the wallet gets those payloads is a choice of the user
(`sync_engine/discovery.rs`, `Mode`). Every other network always scans.

- **Scanning** (default) downloads everyone's payloads with the blocks and tries
  each. It also queues blocks that were read without payloads before, so
  changing back to it recovers what a search missed.
- **PIR** downloads full payloads only for required restore history. Before the scan, the wallet asks a
  private lookup server for the tags that it expects (`Search::start`). The
  ordinary blocks then go through the ordinary scanner, with the payloads that
  the server returned put in place, and count as searched. A search is never
  counted as a full scan.
- **Both** scans in full, and after completion compares the result with the
  server (`compare`). The comparison writes nothing to the wallet. The next sync
  waits for it, so it gets 15 s, and pauses for 10 minutes after a failure. A
  difference is reported until it is gone, and blocks are compared again when the
  wallet's accounts change.

The rules in PIR mode:

- If the server fails, lags, or follows another chain, the sync completes for all
  other funds and `state()` says so. Nothing is downloaded instead. The blocks
  stay unsearched, and a later sync searches them.
- What the server returns is untrusted. If it does not fit the blocks, the batch
  is scanned without it and the next search asks for everything again.
- One search takes at most 90 s of a sync attempt, and the next one goes on where
  it stopped. Requests follow the user's network route.
- A received payment is not fetched by its transaction ID, which would show whose
  it is. Its amount shows, and its memo stays pending. This also holds after a
  reorg removed the payment from its block (`withholds_lookup`). After a change to
  Scanning or Both, the wallet fetches the pending memos by transaction ID, as
  these modes do for every payment.
- A restored wallet may have sent payments that a search doesn't show, so it can
  send only after the blocks that it restored were scanned in full.
  `note_restore` decides once per account whether it was restored and stores where
  its history ends, before the first scan. The full scan must also cover the next
  122 blocks, about 50 minutes, since another copy of the seed may have sent
  something just before. An account whose birthday is in the last 122 blocks counts
  as new. Each sync reopens any blocks in that window still missing a full
  scan, even if PIR already searched them. New blocks use full payloads through
  the margin and return to private lookup automatically.
- A sync goes on downloading blocks in the mode in which it began. Lookups by
  transaction ID follow a new mode at once.
- Gift Card and payment link claims always scan in full. They use a wallet of
  their own for a short time, and what they ask for is not specific to it.

The choice needs a build with `--dart-define=VIZOR_PQ_DISCOVERY=true`, which is off
by default. Without it, a devnet wallet always scans, the setting is hidden, Copy PQ
Address gives the address that doesn't ask for tags, and no lookup server is
contacted. A choice saved by another build is ignored but kept. After PIR was in
use, such a build reads the blocks that were only searched again in full.

The setting is "PQ Payment Discovery" in the settings (`pqDiscoveryProvider`). It
is stored per wallet and network, apart from the other PIR settings, and a wallet
reset returns it to Scanning. A change restarts the sync and refreshes the PQ
address, which asks senders for tags in PIR and Both mode. The address of each kind
is fixed and has its own index, 0 without and 1 with the request, so that nobody who
sees both can link them. Scanning finds payments to both. The settings row shows when
the last search failed, when the server is more than five blocks behind the scan in
PIR mode, or when the two ways disagree.

Debug builds can use another server with `VIZOR_DISCOVERY_PIR_URL`.

## When a balance can still change

Block completion releases the scan as before. Each live account balance also
reports whether transparent recovery or private swap discovery is checking
payments or has failed. The wallet reads the transparent authority and swap
queue alongside the amounts. It remembers failed requests per account and
server in memory, so a cached amount or an ordinary wait for publication
doesn't by itself trigger a warning. On restart the local coverage and
outstanding lookups determine what needs rechecking.

A failed check shows “Partially synced” and marks the affected balance until
a fresh read covers the missed work. If the check fails during a balance
read, that read still shows the warning. A later read can clear it even at
the same block height. A last known transparent zero stays visible. A missing
swap payment or refund can affect the shielded balance.
A successful retry can leave the amount unchanged, so a pending check still
needs a refresh in that case. A memo or receipt details update by itself
doesn't affect the status. These indicators don't change spending authority.

Switching between existing accounts keeps an in-flight swap filter step,
including a same-tip retry. The step covers all watched accounts. The new
account's automatic round waits for the shared slot and for any newer
scan to finish. A pending retry timer is still cancelled, and an automatic
round already running still restarts for the newly selected account.
Only this scheduling change preserves completed filter reads across
cancellation. Late replies are discarded. The server, recovery token and
account's filter marker must still match on the next balance read.

When switching between existing accounts from a synced wallet, the label
and block height stay steady for up to two seconds while the incoming balance
loads. This covers both a first visit and an account restored from memory.
A new switch starts its own deadline, regardless of checks or warnings on
the account being left. A cached pending check waits for the first local
balance read or the deadline, whichever comes first. A pending check
confirmed by that read and any failure on the incoming account are shown
immediately. The delay never makes a cached amount spendable and doesn't
apply to an initial scan or an account still being imported.

A healthy private swap filter can trail the scanned tip without keeping
“Checking balance…” on screen. After a successful filter read for this
wallet, account and server, the usual synced label allows up to three
unpublished blocks, or four or five if the marker advanced from the previous
successful read. A stored marker alone cannot establish this after launch.
A new block can finish scanning before its filter step. The completion
keeps the previous healthy appearance during that step and the step
requests a fresh balance even if the amounts are unchanged.

When a successful read at the scanned tip confirms a larger gap and there
is no other swap work, the balance reports `FilterBehind`. The app shows
“Checking balance…” and [rechecks the filter](near-swap-receiving.md#filter-step)
without waiting for a block. An old marker, a failed request or a queued
payment cannot trigger this retry.

This allowance applies only to the filter gap. A queued lookup, an unfinished
restore, a payment waiting for admission, or a transparent check still has
its own status. Recent swap payments can appear later. A failed receiver
request keeps its warning until a fresh balance covers the missed range
and the queue is clear, even when the server is only one block behind.

## Dart Sync Provider

`lib/src/providers/sync_provider.dart` — Riverpod `AsyncNotifier`.

**Auto-sync lifecycle:**
- `build()` watches `accountProvider` via `ref.listen` (not `ref.watch` — avoids rebuild on switch/rename)
- Account count increase triggers `startSync()` + `_startPolling()` (both first account and additional accounts)
- `_checkAndSync()`: polls `getLatestBlockHeight` every 10s, re-syncs if tip > last synced height or previous sync incomplete (`!isSyncComplete`)
- The mempool observer's `newBlock` event (the server ended the stream, which lightwalletd does when a block is mined) runs `_checkAndSync()` at once, marked pending (`_newBlockCheckPending`, cleared when a check starts, and by `stopSync()`, the lock and app exit) so a check or sync already running is followed by another, even one that read the tip before the block; at most one such check per 5 s. The 10 s poll stays, since its tick also refreshes the upgrade status, pending-activity evidence and recovery restarts
- The observer also reads the tip before each subscription and again once the server accepts it, since lightwalletd ends a stream only for blocks it notices after the stream registered. A read above its previous one arrives as `observedTipHeight`. For the current endpoint it starts sync at once for a synced, idle wallet behind that tip, and records the read as the poll's check does (pending-activity evidence; a new tip starts the recovery restart schedule over). A check or sync in progress leaves one pending check instead
- lightwalletd v0.6.1 and v0.6.3 can withhold mempool stream response headers until the first transaction or a tip change. The observer waits up to three target block spacings (75 s from NU7, 225 s before). A header timeout resets the error backoff and retries after 1 s. RPC failures still use the 1 s / 30 s retry delays. VZR-184 Phase 2 (40 s tip polling) requires this start behavior before it can ship
- `_checkAndSync()`, `_refreshBalance()`, and `_onSyncProgress()` all bail out while
  locked and discard late async completions via `_sensitiveStateEpoch`
- Polling stops during `_checkAndSync` execution to prevent concurrent overlap, restarts after
- Duplicate sync guard: `_isSyncing` (Dart-side bool) + `isSyncRunning()` (Rust AtomicBool)
- `startSync()` / `startSyncAnyway()` called while this notifier's own stream is
  still open (the Rust guard is held through post-sync follow-ups) queue one
  start (`_queueSyncStart`) instead of being dropped. Repeats coalesce: a
  forced request upgrades a plain one and the highest tip carries over. The
  queued start runs when the stream ends, unless the app is now in the
  background.

**startSync() is fire-and-forget:**
- Sets up FRB stream listener and returns immediately (no Completer, no await)
- `_syncGen` generation counter: incremented by `stopSync()`, checked in `.then()` callbacks to invalidate pending operations after user-initiated stop
- Stream `onDone` (handled inline in `startSync()`): balance refresh + start polling, then any queued start
- `FollowupUpdated` event → `_onSyncFollowupUpdated()` (re-read balances and open receipts; not a new completion)
- Stream `onError` → after endpoint recovery is exhausted, records the failure and starts polling for auto-retry. A scan or expiry update may already have committed. Refresh recent history without changing the spendable snapshot or marking sync complete. Publish `activityRefreshRevision` with the first accepted history result from this read or a newer one. This lets open feeds and receipts refresh once even when the latest ten changed, stayed the same, or could not be read. Preflight and setup errors do not request this refresh.

**Sync control:**
- `stopSync()`: increments `_syncGen` + `cancelFullSync()` + `_stopPolling()`. Polling does not restart until next `onResume`
- `clearSensitiveStateForLock()`: increments `_syncGen`/`_sensitiveStateEpoch`,
  clears in-memory sync state, sends `setSyncMode(0)` + `cancelFullSync()`,
  and waits briefly for stale Rust sync / mempool work to stop
- `startSyncAnyway()`: unlock recovery path. If Rust is still running but already
  cancelling, waits for teardown before starting foreground sync; if teardown
  times out, it at least restores polling so a later retry can recover

**Lifecycle:**
- `onResume`: refreshes balance → `_checkAndSync()` (which starts polling)
- `onHide`: stops polling where the app does no work in the background (`canRunAppProcessWork`; mobile), so no network is wasted there
- `SyncState.recentTransactions`: latest 10 transactions, updated on `hasNewTx`, sync completion, terminal stream failure, and app resume
- `SyncState.pendingSpendable`: the shielded pending value that waits only on confirmations, by transaction, each with the blocks it still needs from the chain tip of the balance read it came with. Rust reads the entries in the same snapshot as the balance (`rust/src/wallet/sync/transactions/pending_spendable.rs`) with the wallet's confirmation policy, and lists none while blocks below the confirmation window are still to be scanned. `spendableWaitProvider` turns them into the "Available in …" waits on Send and receipts, taking a block off a mined entry for each block scanned past the read's tip (`scannedHeight`, never the unscanned chain tip); pending value with no entry is given no wait. Home and Activity rows keep their pool labels once a receipt is mined, even while it waits to become spendable
- `hasCachedBalance` permits Home to display the persisted snapshot without setting
  `hasBalanceData`, current pool balances, sync completion, or spendability. An
  accepted live read updates current balances independently of history. Persisted
  display snapshots follow the same release conditions as in-memory completed-sync
  snapshots: a valid balance at sync completion, or an explicit send, proposal-release,
  or account-switch refresh. Intermediate reads preserve spendable, pending, and
  holdings displays. `hasRecentTransactionsData` and `hasRecentTransactionsError`
  own the activity loading state.
- Only a live private recovery pass can establish server compatibility.
  `withCachedBalance` discards a cached `incompatibleServer` stop on restore.
  When the server changes, `onWalletPirServerChanged` invalidates in-flight
  balance reads and clears that stop from the current and remembered accounts
  before sync resumes. In both cases, `_withoutServerStop` marks the transparent
  balance as `lastKnown` if a prior amount exists or `unavailable` otherwise.
  Clearing the stop never makes cached funds spendable.
- For transfers between owned pools, Home, the sidebar and the Vault use
  `SyncState.homeBalances` for display only. If concurrent writes interrupt
  both read attempts, the affected rows keep their last consistent values and
  the saved snapshot stays intact. Live spendable balances can still advance
  and remain the source for funding decisions.
- Only completed-sync or explicit-release balance reads enqueue display-only
  snapshots through `walletBalanceCacheProvider`; intermediate reads leave the
  saved snapshot intact. Deletion/reset suspend and drain its writes.
  `ext_vizor_balance_cache` is in the wallet DB and removed with its account;
  writes open existing DB files only and do not invalidate the wallet-summary cache.
- All balance/history queries pass `activeAccountUuid` from `AccountProvider`.
  They share a request sequence and wallet transition guards. Balance and
  history track the latest published sequence independently. A history-only
  refresh cannot discard a pending post-send balance or its shielding status,
  and a new balance cannot supersede a pending history result.
- Post-quantum discovery for a software account checks NU8 at the greater of
  the chain tip and scanned height. Sync completion supplies the incoming
  event's heights and account switching uses the current wallet state. The
  UI watches sync separately. All three use the Rust schedule when available
  and otherwise use the current endpoint's activation status. If that check,
  discovery, or the follow-up balance read fails, completion keeps any valid
  first balance read subject to the usual account and freshness checks.
- Fee and Max estimates funded exclusively by Ironwood use ordinary spendable
  balance checks and read shielded notes without refreshing the PQ index. Vault
  deposit Max can reuse the account's cached receiver. Preparing a missing
  receiver, spending PQ funds and creating a proposal for a PQ recipient still
  require discovery.
- `quantumSafeDiscoveryProvider` runs foreground discovery (account switch,
  Receive, Send). It shares overlapping requests for the same account, unlock
  session, network and endpoint, and checks that all four are still current
  after each wait and before asking for signer credentials. It runs inside
  `quantumSafeOperationLifecycleProvider`, which account deletion and reset
  drain. Discovery doesn't start a sync; its caller re-reads balances after.
  The account-switch trigger skips it while Private queries are on
  (`_canDiscoverQuantumSafeAt`), as Rust's sync hook does.
- PQ balances stay out of the ordinary totals (`quantumSafeTotal` and
  `quantumSafeSpendable` on `WalletBalance`).
  `SyncState.hasQuantumSafeBalanceData` means a complete live PQ read at the
  known tip. `quantumSafeSnapshot` separately keeps the account's last complete
  PQ total and spendable amount for display during catch-up and unlock. An
  incomplete or older-tip read keeps it, and a complete current zero replaces
  it. The snapshot is an optional field of the version-1 balance cache, so
  older caches still decode. Restoring it never restores live authority, sync
  completion or spendability. UI reads `displayQuantumSafeTotalBalance` and
  `displayQuantumSafeBalance`.
- PQ quotes and proposals go through `runWithAuthoritativeSpendable` with
  `quantumSafe: true`: wait for a complete scan and authoritative balance
  (30 s bound), run discovery outside the lease that holds off new syncs, then
  check again inside the lease before the native call. This covers automatic
  payments from PQ funds to a legacy transparent address
  (`requiresQuantumSafeReadiness`). Scan wait and discovery times are logged
  separately. A known tip race (`isQuantumSafeTipRace`) catches up to the tip
  and tries again, three attempts in all; other errors propagate. Receive
  address preparation uses the same retry. A signed payment's broadcast check
  waits up to 60 s for sync to index a block that landed during it
  (`BROADCAST_CHECK_WAIT`); the SDK's stored transaction bytes are the only
  bytes broadcast. Ordinary non-PQ sends keep their existing readiness rules.

**Progress of a new sync job:** a new job shows 0% through its preparation phases (preflight, setup, active UTXO, chain prepare). Once scanning reports progress, the percentage is the job's share of scan work shown as 1-99% (`syncDisplayPercentageProvider`): a scanning job shows at least 1%, since the whole-percent label would round about the first minute of a full restore's scan to 0%. Checking keeps its own fraction, and only a completion shows 100%. A resumed job (relaunch, retry, endpoint fallback, unlock) keeps showing its stored percentage through preparation, including a job whose scan finished before the attempt could complete. After a wallet reset the next wallet's first sync is a new job. The status reads "N% Syncing…"; screen readers announce the same words without the ellipsis.

**Status during a catch-up:** a sync that starts from a completed one (`SyncState.startedFromCompletedSync`; unlock, and a launch with no bootstrap snapshot, restore a completed wallet from the stored status; a catch-up that a failure, a stop or a lock interrupted continues as one, and so does one the app was killed during, since its stored job records that it started from a completed sync (`progress_job_from_completed_sync`, reported by `get_sync_status`) unless its pending work reaches more than 100 blocks below that sync, as an added account's history does (checked when the job is measured and whenever the loop reads new ranges, so an account added during the catch-up counts too); a sync after an account was added is a rescan, not a catch-up) shows the sync status as "Syncing…" without a percentage on Home, the migration status and the desktop sidebar, with the synced look kept (the synced color and bar, no shimmer, and the sidebar's block height following the scan), keeps neither the screen awake nor the keep-awake privacy lock up, and leaves a keep-awake screen already showing "Sync Complete" on it, while it has at most 1,000 blocks to scan (about 21 hours of 75-second blocks) and has run under 10 seconds (`syncShortCatchUpProvider`). Past either limit the percentage shows with the syncing look, and it stays for the rest of that sync job, including its restarts after a failure, an endpoint fallback or a lock, which resume the job with fewer blocks left; a keep-awake screen that showed "Sync Complete" through the catch-up keeps showing it until the attempt ends. The mobile top nav reserves the width of "Vizor is synced" for its label, and percentages use tabular figures, so the label changes without moving the nav. Checking, failures, a failed Tor route and a Tor route still coming up keep their own labels; over a connected Tor route, the catch-up's wait for its first answer does not read as "Connecting to Tor…".
