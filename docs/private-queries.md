# Private queries

Settings has one Private queries toggle for shielded transaction queries and
transparent recovery. Turning it off requires confirmation when public lookups
would disclose wallet addresses and transaction IDs.

The toggle stays On until the transparent policy allows public lookups. If that
change fails, shielded queries also remain private, and the user retries with the
same toggle. Desktop settings, the network settings panel, and mobile settings
use the same state and action. A durably private wallet keeps the toggle visible
on networks where the private service is unavailable, so it can still be turned
off.

The saved turn-off intent survives a crash and is retried at startup. If startup
cannot finish it, the toggle remains On and supported private query paths remain
private. A successful change clears the intent and shows Off. Turning the toggle
on keeps private queries enabled while startup and sync retry any unsuccessful
transparent policy raise.

A full wallet reset keeps the saved install preference, clears any unfinished
opt-out belonging to the deleted wallet, and reapplies that saved choice to the
foreground and native background runtime before onboarding resumes. If an
enable cannot be saved, native background recovery is restored to the previous
setting too. Overlapping turn-off confirmations each apply Off, so a later
confirmation cannot turn private queries back on.

## Wallet PIR server selection

Private wallet queries, swap recovery and Ironwood recovery share a server base. This
setting is independent of lightwalletd and voting. Candidate URLs come from
the pinned mainnet configuration or from the user's explicit Custom input.

On Mainnet and public Testnet, [Ironwood spending](key-switch.md#how-vizor-recovers-spend-paths)
tries PIR independently of the toggle. Mainnet can still check server metadata
with the toggle off. Testnet uses a custom URL only. If the server is missing
or unreachable, each spend needs confirmation before a public scan.

- **Automatic** is the default for a new selection. An optional last working
  URL, the last comparison time and the Direct/Tor choice survive restart.
  A recent hint on the same route gets fresh preflight checks. A comparison
  is due after 15 minutes even across short launches. Changing routes or a
  hint at least 12 hours old forces a full comparison. A very slow response
  (2 seconds Direct or 5 seconds Tor) brings the comparison forward.
  Routine speed switches require an idle wallet, 15 minutes of residence
  after a new selection, and a gain of at least 30% and 100 ms (150 ms on
  Tor). A busy wallet rechecks candidates on the first eligible idle tick
  (normally within 10 seconds).
- **Listed server** keeps the preferred URL even if it disappears. An outage
  or incompatible version allows a temporary replacement in list order.
  Two successful checks at least a minute apart allow an idle wallet to
  return. Old saved selections remain preferences because the old format
  did not distinguish an explicit pick from a default.
- **Custom** checks only the entered server, even for a known URL. The
  published configuration may still refresh. No query goes to a replacement.
  Saving Custom pauses sync, clears the old base and drains outstanding
  requests before the write. A failed write permits restoring the old base.
  After a successful write only the saved base can be installed.

Preflight fetches public Transparent, Enhance, Status and Receiver metadata
over the current network route. Rust checks it against the installed clients.
Compatibility and latency samples live only in memory. A compatible response
does not establish wallet-specific coverage or validate an anchor. Live
queries retain those checks. Without a usable initial selection, private
work waits and retries. A server change pauses sync, discards server-bound
state, and restarts work through the existing wallet mutation boundary.

A connection failure, timeout or HTTP 5xx triggers replacement at the next
health check. Repeated refusals count separately by product. A successful
metadata check cannot clear a query failure. A live protocol mismatch
excludes that base for 30 minutes in memory. Health reports are scoped to
the selected server and network route. The app acknowledges each batch
after processing it, retaining newer reports for the next tick.

When a publication stops advancing for five minutes or queries repeatedly
miss coverage, compare the same product across candidates. An alternative
must be over ten blocks ahead on that product on two observations at least
a minute apart to displace a healthy preferred server for lag. Unknown
heights are ignored. A preferred server still behind cannot reclaim traffic.
