#!/usr/bin/env bash
# Runs a Zakura node with a new Regtest chain for the hardware wallet key switch demo,
# which HW_DEMO_NODE points at it. The chain is gone once it stops. See
# rust/hw_demo/README.md.
#
#   ZAKURAD         a zakurad binary with the key switch rules
#   HW_DEMO_LISTEN  where the node takes calls, 127.0.0.1:18232 unless set
set -euo pipefail

: "${ZAKURAD:?}"

DIR="$(mktemp -d "${TMPDIR:-/tmp}/hw-demo-node.XXXXXX")"
trap 'rm -rf "$DIR"' EXIT

# The demo mines the wallets' old notes: Orchard ones in block 1, and Ironwood ones until
# NU9 activates. The first block pays out the lockbox because NU6.1 activates there too, and
# the funding stream fills it. The miner's address is only for the blocks after those.
cat >"$DIR/zakura.toml" <<TOML
[consensus]
checkpoint_sync = false

[network]
listen_addr = "127.0.0.1:0"
initial_testnet_peers = []
cache_dir = false
identity_dir = "$DIR"

[network.network.params]
network_name = "Regtest"
network_magic = [170, 232, 63, 95]
slow_start_interval = 0
target_difficulty_limit = "0f0f0f0000000000000000000000000000000000000000000000000000000000"
disable_pow = true
max_block_time_start_height = 2
genesis_hash = "029f11d80ef9765602235e1bc9727e3eb6ba20839319f761fee920d63401e327"
pre_blossom_halving_interval = 144
recovery_activation_height = 8

[network.network.params.activation_heights]
"NU6.2" = 1
"NU6.3" = 2
NU9 = 8

[[network.network.params.funding_streams]]
height_range = { start = 1, end = 1000 }
recipients = [{ receiver = "Deferred", numerator = 1, addresses = [] }]

[[network.network.params.lockbox_disbursements]]
address = "t2RnBRiqrN1nW4ecZs1Fj3WWjNdnSs4kiX8"
amount = 1500000

[network.zakura]
bootstrap_peers = []
listen_addr = "127.0.0.1:0"

[state]
cache_dir = "$DIR/state"
recovery_trees = true

[mempool]
debug_enable_at_height = 0

[rpc]
listen_addr = "${HW_DEMO_LISTEN:-127.0.0.1:18232}"
enable_cookie_auth = false

[mining]
miner_address = "uregtest1u7pw0wmfyxh4yef79w3e6zpwfjrr4wwudss3dg7slfk48laxj4mh5y3f5xqk3pxpew50pgj0pvsqnnk6n7urec647d9egl60gxccan2ph5a9jtxxtmr8vpn2q94y4lv77rndxuc4420"
TOML

"$ZAKURAD" --config "$DIR/zakura.toml" start
