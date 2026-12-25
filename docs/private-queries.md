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

Private wallet queries and swap recovery share a single server base. This
setting is independent of lightwalletd and voting. Candidate URLs come from
the pinned mainnet configuration or from the user's explicit Custom input.

- **Automatic** is the default for a new selection. An optional last working
  URL from the same list is rechecked first on restart. Otherwise the fastest
  compatible candidate wins. Routine performance changes require an idle
  wallet, 15 minutes of residence and a gain of at least 30% and 100 ms
  (150 ms on Tor).
- **Listed server** keeps the preferred URL even if it disappears. An outage
  or incompatible version allows a temporary replacement in list order.
  Two successful checks at least a minute apart allow an idle wallet to
  return. Old saved selections remain preferences because the old format
  did not distinguish an explicit pick from a default.
- **Custom** checks only the entered server, even for a known URL. The
  published configuration may still refresh. No query goes to a replacement.

Preflight fetches public Transparent, Enhance, Status and Receiver metadata
over the current network route. Rust checks it against the installed clients.
Compatibility and timing evidence lives only in memory. A compatible response
does not establish wallet-specific coverage or validate an anchor. Live
queries retain those checks. Without a usable initial selection, private
work waits and retries. A server change pauses sync, discards server-bound
state, and restarts work through the existing wallet mutation boundary.
