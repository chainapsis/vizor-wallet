#!/usr/bin/env bash
# Proxy delegation through the real Vizor app on a full local stack:
#
# - Zcash: the Ironwood regtest stack (zcashd and lightwalletd in Docker) and
#   a wallet funded through the real Orchard-to-Ironwood migration;
# - PIR: vote-nullifier-pir built from a local checkout, over the regtest
#   nullifiers at the round's snapshot;
# - vote chain: vote-sdk's isolated PROXY=1 localnet (svoted built with
#   -tags proxyenabled, registration open, two vote managers), with two test
#   delegates registered through the coordinator action and a proxy round;
# - the voting config, signed by vote-sdk's voting-config with a throwaway
#   key, whose extensions.proxy_delegation_v1 names the gateway's proof hosts;
# - a test Vizor wallet list (contracts-v1 section 12.3) with a row for every
#   live entry of the chain's registry, signed with the same throwaway key;
# - a loopback gateway that serves the configs and the list and routes the
#   logical vote, PIR and proof hosts;
# - Vizor, built with VIZOR_PROXY_DELEGATION_ENABLED and zcash_voting's
#   dev-only unstable-proxy-delegation feature, driven by
#   integration_test/regtest_proxy_delegation_test.dart.
#
# Every checkout is local; nothing is cloned and nothing posts to X. See
# scripts/e2e/README.md, "Proxy delegation", for the commands, variables and
# ports.
#
#   flutter-macos-regtest-proxy-delegation.sh [--keep]   up, test, then down
#   flutter-macos-regtest-proxy-delegation.sh up         bring the stack up and leave it
#   flutter-macos-regtest-proxy-delegation.sh round      create and publish another proxy round
#   flutter-macos-regtest-proxy-delegation.sh test       run the Flutter test on the running stack
#   flutter-macos-regtest-proxy-delegation.sh ballots    post the delegates' ballots in the round
#   flutter-macos-regtest-proxy-delegation.sh app        run Vizor by hand against the stack
#   flutter-macos-regtest-proxy-delegation.sh status     show what runs
#   flutter-macos-regtest-proxy-delegation.sh down       stop and remove everything

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STATE_DIR="${E2E_PROXY_STATE_DIR:-$ROOT_DIR/.regtest-proxy-delegation}"
mkdir -p "$STATE_DIR"
STATE_DIR="$(cd "$STATE_DIR" && pwd -P)"
LOG_DIR="$STATE_DIR/logs"
PID_DIR="$STATE_DIR/pids"
STACK_ENV="$STATE_DIR/stack.env"

VOTE_SDK_DIR="$(cd "${E2E_VOTE_SDK_DIR:-$ROOT_DIR/../vote-sdk}" && pwd)"
PIR_DIR="${E2E_PIR_DIR:-$STATE_DIR/deps/vote-nullifier-pir}"
# vote-nullifier-pir v0.12.2, which builds from a warm cargo cache alone.
PIR_REV="${E2E_PIR_REV:-38a3ecd3b94653f0659fe39e62e11f9a352558e5}"

ACTIVATION_HEIGHT=500
export IRONWOOD_ACTIVATION_HEIGHT="$ACTIVATION_HEIGHT"
export IRONWOOD_REGTEST_STATE_DIR="$STATE_DIR/zcash"
export IRONWOOD_COMPOSE_PROJECT="${E2E_IRONWOOD_COMPOSE_PROJECT:-vizor-proxy-delegation-regtest}"
export IRONWOOD_LIGHTWALLETD_PORT="${E2E_IRONWOOD_LIGHTWALLETD_PORT:-29067}"
export IRONWOOD_ZCASHD_RPC_PORT="${E2E_IRONWOOD_ZCASHD_RPC_PORT:-29232}"
DRIVER_PORT="${E2E_DRIVER_PORT:-29078}"
PIR_PORT="${E2E_PIR_PORT:-23000}"
GATEWAY_PORT="${E2E_VOTING_GATEWAY_PORT:-28080}"
# The vote chain's listeners, off vote-sdk's defaults.
VOTE_PORT="${E2E_VOTE_PORT:-23317}"
VOTE_RPC_PORT="${E2E_VOTE_RPC_PORT:-38657}"
VOTE_P2P_PORT="${E2E_VOTE_P2P_PORT:-38656}"
VOTE_ABCI_PORT="${E2E_VOTE_ABCI_PORT:-38658}"
VOTE_PROMETHEUS_PORT="${E2E_VOTE_PROMETHEUS_PORT:-38660}"
VOTE_GRPC_PORT="${E2E_VOTE_GRPC_PORT:-29190}"
VOTE_GRPC_WEB_PORT="${E2E_VOTE_GRPC_WEB_PORT:-29191}"
VOTE_PPROF_PORT="${E2E_VOTE_PPROF_PORT:-26260}"
LOCALNET_DIR="$STATE_DIR/localnet"
# The localnet's own svoted, and validator 1's home, whose test keyring
# holds the vote managers' and the delegates' keys.
SVOTED="$LOCALNET_DIR/bin/svoted"
VOTE_HOME="$LOCALNET_DIR/val1"
VOTING_CONFIG="$STATE_DIR/bin/voting-config"
PIR_DATA_DIR="$STATE_DIR/pir-data"
# What the gateway serves: the static and dynamic configs and the list.
CONFIG_DIR="$STATE_DIR/config"
CONFIG_HOST="https://config.vizor-vote.invalid"
# The throwaway key that signs the config's rounds and the wallet list.
SIGNER_ID="vizor-regtest"
SIGNER_SEED="$STATE_DIR/signer.seed"

# The funded wallet: 1.01 ZEC migrates to eight 0.125 ZEC ballots.
FUNDING_AMOUNT="${E2E_PROXY_FUNDING_AMOUNT:-1.01}"
FUNDING_ZATOSHI="${E2E_PROXY_FUNDING_ZATOSHI:-101000000}"
# Voting opens when the round is created and the test waits for the close,
# so the window covers the app's build, delegation, the kept vote and the
# helpers' share reveal: about three minutes on a warm build. Set it longer
# for testing by hand.
VOTE_WINDOW_SECS="${E2E_PROXY_VOTE_WINDOW_SECS:-900}"
PROPOSAL_COUNT=2
# The delegates' ballots: one option per proposal.
DELEGATE_A_OPTIONS="${E2E_PROXY_DELEGATE_A_OPTIONS:-0,1}"
DELEGATE_B_OPTIONS="${E2E_PROXY_DELEGATE_B_OPTIONS:-1,0}"
TEST_FILE="${E2E_PROXY_TEST_FILE:-integration_test/regtest_proxy_delegation_test.dart}"
MANUAL_ENTRYPOINT="integration_test/support/regtest_proxy_delegation_manual_main.dart"

log() {
  echo "[proxy-regtest $(date +%H:%M:%S)] $*"
}

die() {
  echo "[proxy-regtest] ERROR: $*" >&2
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

# port_listening reports whether anything listens on TCP port $1.
port_listening() {
  lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1
}

# check_ports_free refuses to start when any of the stack's ports is taken.
check_ports_free() {
  local port busy=""
  for port in "$IRONWOOD_LIGHTWALLETD_PORT" "$IRONWOOD_ZCASHD_RPC_PORT" "$DRIVER_PORT" \
    "$PIR_PORT" "$GATEWAY_PORT" "$VOTE_PORT" "$VOTE_RPC_PORT" "$VOTE_P2P_PORT" "$VOTE_ABCI_PORT" \
    "$VOTE_PROMETHEUS_PORT" "$VOTE_GRPC_PORT" "$VOTE_GRPC_WEB_PORT" "$VOTE_PPROF_PORT"; do
    if port_listening "$port"; then
      busy="$busy $port"
    fi
  done
  [[ -z "$busy" ]] || die "ports in use:$busy; stop their owners or move the stack's ports (see README)"
}

# wait_http waits up to three minutes for $1 to answer 2xx.
wait_http() {
  local url="$1" label="$2"
  for _ in $(seq 1 180); do
    if curl -fsS "$url" >/dev/null 2>&1; then return; fi
    sleep 1
  done
  die "timed out waiting for $label at $url"
}

# start_bg runs a command in the background with its log and pid file.
start_bg() {
  local name="$1"
  shift
  mkdir -p "$PID_DIR"
  nohup "$@" </dev/null >"$LOG_DIR/$name.log" 2>&1 &
  echo "$!" >"$PID_DIR/$name.pid"
}

# stop_bg stops a process start_bg started, only while its pid still runs
# the command it was started with.
stop_bg() {
  local name="$1" pattern="$2" pid command
  [[ -f "$PID_DIR/$name.pid" ]] || return 0
  pid="$(cat "$PID_DIR/$name.pid")"
  command="$(ps -p "$pid" -o command= 2>/dev/null || true)"
  if [[ -n "$command" && "$command" == *"$pattern"* ]]; then
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 20); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.5
    done
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -f "$PID_DIR/$name.pid"
}

# localnet runs vote-sdk's isolated localnet target localnet-isolated-$1 on
# this stack's localnet directory.
localnet() {
  LOCALNET_DIR="$LOCALNET_DIR" make -C "$VOTE_SDK_DIR" --no-print-directory "localnet-isolated-$1"
}

# record sets $1 to $2 in the stack environment and in this shell,
# replacing an earlier value.
record() {
  sed -i '' "/^$1=/d" "$STACK_ENV"
  echo "$1=$2" >>"$STACK_ENV"
  printf -v "$1" '%s' "$2"
}

# vote_tx sends `svoted tx vote $2 ...` signed by key $1 of validator 1's
# test keyring, waits for the block that includes it and prints the
# committed tx as JSON, failing unless it succeeded.
vote_tx() {
  local from="$1" command="$2" sent hash committed code
  shift
  sent="$("$SVOTED" tx vote "$@" --from "$from" --keyring-backend test --home "$VOTE_HOME" \
    --chain-id "$CHAIN_ID" --node "tcp://127.0.0.1:$VOTE_RPC_PORT" --yes --output json \
    2>>"$LOG_DIR/svoted.log")" || die "$command from $from failed; see $LOG_DIR/svoted.log"
  code="$(jq -r '.code // 0' <<<"$sent")" || die "$command from $from answered: $sent"
  [[ "$code" == 0 ]] || die "$command from $from was refused: $(jq -c . <<<"$sent")"
  hash="$(jq -r .txhash <<<"$sent")"
  for _ in $(seq 1 30); do
    if committed="$("$SVOTED" query tx "$hash" --home "$VOTE_HOME" \
      --node "tcp://127.0.0.1:$VOTE_RPC_PORT" --output json 2>/dev/null)"; then
      code="$(jq -r '.code // 0' <<<"$committed")"
      [[ "$code" == 0 ]] || die "$command from $from failed in its block: $(jq -r .raw_log <<<"$committed")"
      echo "$committed"
      return
    fi
    sleep 1
  done
  die "$command from $from ($hash) was never committed"
}

# --- Bring-up steps ---------------------------------------------------------

# build_pir builds the PIR export tool and server from the local checkout,
# making that checkout from E2E_PIR_SOURCE (a local path) when it is absent.
build_pir() {
  if [[ ! -d "$PIR_DIR/.git" ]]; then
    [[ -n "${E2E_PIR_SOURCE:-}" ]] ||
      die "no vote-nullifier-pir checkout at $PIR_DIR; set E2E_PIR_DIR, or E2E_PIR_SOURCE to a local checkout to clone"
    [[ -d "$E2E_PIR_SOURCE" ]] || die "E2E_PIR_SOURCE must be a local directory, never a URL"
    git clone --quiet "$E2E_PIR_SOURCE" "$PIR_DIR"
    git -C "$PIR_DIR" checkout --quiet --detach "$PIR_REV"
  fi
  log "building the PIR server from $PIR_DIR ($(git -C "$PIR_DIR" rev-parse --short HEAD))"
  CARGO_TARGET_DIR="$STATE_DIR/build/pir" cargo build --release --offline \
    --manifest-path "$PIR_DIR/Cargo.toml" \
    -p pir-export --features cli -p nf-server --features serve >"$LOG_DIR/pir-build.log" 2>&1 ||
    { tail -n 30 "$LOG_DIR/pir-build.log" >&2; die "the PIR build failed"; }
}

# build_voting_config builds vote-sdk's voting-config into the state
# directory, leaving the checkout as it is.
build_voting_config() {
  log "building voting-config from $VOTE_SDK_DIR"
  mkdir -p "$(dirname "$VOTING_CONFIG")"
  go -C "$VOTE_SDK_DIR" build -mod=readonly -o "$VOTING_CONFIG" ./cmd/voting-config \
    >"$LOG_DIR/voting-config-build.log" 2>&1 ||
    { tail -n 30 "$LOG_DIR/voting-config-build.log" >&2; die "the voting-config build failed"; }
}

# init_vote_chain builds svoted and writes a fresh PROXY=1 localnet, whose
# genesis opens registration and names two vote managers.
init_vote_chain() {
  log "initializing the PROXY=1 vote chain in $LOCALNET_DIR"
  # An empty VM_PRIVKEYS has init generate the two vote managers.
  PROXY=1 VM_PRIVKEYS='' \
    LOCALNET_API_PORT="$VOTE_PORT" LOCALNET_RPC_PORT="$VOTE_RPC_PORT" \
    LOCALNET_P2P_PORT="$VOTE_P2P_PORT" LOCALNET_ABCI_PORT="$VOTE_ABCI_PORT" \
    LOCALNET_PROMETHEUS_PORT="$VOTE_PROMETHEUS_PORT" LOCALNET_GRPC_PORT="$VOTE_GRPC_PORT" \
    LOCALNET_GRPC_WEB_PORT="$VOTE_GRPC_WEB_PORT" LOCALNET_PPROF_PORT="$VOTE_PPROF_PORT" \
    localnet init >"$LOG_DIR/localnet-init.log" 2>&1 ||
    { tail -n 30 "$LOG_DIR/localnet-init.log" >&2; die "localnet init failed"; }
}

# fund_wallet resets the Ironwood chain and funds the deterministic wallet
# through the real migration, in a first Flutter run whose wallet the test
# reuses.
fund_wallet() {
  log "funding the wallet through the Orchard-to-Ironwood migration"
  E2E_LIGHTWALLETD_URL="http://127.0.0.1:$IRONWOOD_LIGHTWALLETD_PORT" \
    E2E_DRIVER_PORT="$DRIVER_PORT" \
    E2E_TEST_FILE=integration_test/regtest_voting_ironwood_setup_test.dart \
    E2E_ORCHARD_FUNDING_AMOUNT="$FUNDING_AMOUNT" \
    E2E_ORCHARD_FUNDING_ZATOSHI="$FUNDING_ZATOSHI" \
    E2E_ORCHARD_FUNDING_TEXT="$FUNDING_AMOUNT" \
    FLUTTER_DEVICE=macos VIZOR_FORM_FACTOR=desktop \
    VIZOR_E2E_HIDDEN_WINDOW="${VIZOR_E2E_HIDDEN_WINDOW:-true}" \
    E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true \
    VIZOR_UNSTABLE_PROXY_DELEGATION=1 \
    "$ROOT_DIR/scripts/ironwood-regtest/run-flutter-test.sh" 2>&1 |
    tee "$LOG_DIR/fund-wallet.log"
}

# start_pir exports the regtest nullifiers at the snapshot height and serves
# them with the PIR server.
start_pir() {
  local height="$1"
  log "exporting Ironwood nullifiers at $height and starting the PIR server"
  rm -rf "$PIR_DATA_DIR"
  mkdir -p "$PIR_DATA_DIR"
  python3 "$ROOT_DIR/scripts/e2e/export-regtest-ironwood-nullifiers.py" \
    --proto-dir "$ROOT_DIR/protos" \
    --endpoint "127.0.0.1:$IRONWOOD_LIGHTWALLETD_PORT" \
    --activation-height "$ACTIVATION_HEIGHT" \
    --snapshot-height "$height" \
    --output "$PIR_DATA_DIR/nullifiers.bin" >"$LOG_DIR/nullifier-export.json"
  python3 - "$PIR_DATA_DIR" "$height" <<'PY'
import json, pathlib, struct, sys
directory = pathlib.Path(sys.argv[1])
height = int(sys.argv[2])
(directory / "nullifiers.dataset.json").write_text(json.dumps({
    "zcash_network": "test", "nullifier_pool": "ironwood", "dataset_version": 2
}, indent=2) + "\n")
offset = (directory / "nullifiers.bin").stat().st_size
(directory / "nullifiers.checkpoint").write_bytes(struct.pack("<QQ", height, offset))
PY
  "$STATE_DIR/build/pir/release/pir-export" \
    --nullifiers "$PIR_DATA_DIR/nullifiers.bin" \
    --checkpoint "$PIR_DATA_DIR/nullifiers.checkpoint" \
    --output-dir "$PIR_DATA_DIR" 2>"$LOG_DIR/pir-export.log"
  SVOTE_PIR_CONFIG_URL='' SVOTE_PIR_PRECOMPUTED_BASE_URL='' SENTRY_DSN='' \
    start_bg pir-server "$STATE_DIR/build/pir/release/nf-server" serve \
    --zcash-network test --port "$PIR_PORT" \
    --pir-data-dir "$PIR_DATA_DIR" --lwd-url "http://127.0.0.1:$IRONWOOD_LIGHTWALLETD_PORT" \
    --stale-threshold-secs 0
  wait_http "http://127.0.0.1:$PIR_PORT/ready" "PIR server"
  jq -e --argjson height "$height" \
    '.height == $height and .nullifier_pool == "ironwood" and .dataset_version == 2' \
    < <(curl -fsS "http://127.0.0.1:$PIR_PORT/root") >/dev/null ||
    die "the PIR server does not serve the snapshot at $height"
}

# start_vote_chain starts the localnet and waits for its REST API.
start_vote_chain() {
  log "starting the vote chain"
  localnet start >"$LOG_DIR/localnet-start.log" 2>&1 ||
    { tail -n 30 "$LOG_DIR/localnet-start.log" >&2; die "localnet start failed"; }
  wait_http "http://127.0.0.1:$VOTE_PORT/shielded-vote/v1/proxy-delegation-params" "vote chain"
}

# write_stack_env starts the record of what the test, the app and the other
# commands read, with the snapshot height $1 and the chain's anchor.
write_stack_env() {
  local commit
  commit="$(curl -fsS "http://127.0.0.1:$VOTE_RPC_PORT/commit")" || die "the vote chain's RPC does not answer"
  {
    echo "# The running proxy delegation regtest stack."
    echo "SNAPSHOT_HEIGHT=$1"
    echo "LIGHTWALLETD_URL=http://127.0.0.1:$IRONWOOD_LIGHTWALLETD_PORT"
    echo "GATEWAY_URL=http://127.0.0.1:$GATEWAY_PORT"
    echo "CHAIN_ID=$(jq -r .result.signed_header.header.chain_id <<<"$commit")"
    echo "VALIDATOR_HASH=$(jq -r .result.signed_header.header.validators_hash <<<"$commit")"
  } >"$STACK_ENV"
  # shellcheck disable=SC1090
  . "$STACK_ENV"
}

# register_delegates makes delegates A and B accounts in the test keyring
# and registers each the way coordinators do (contracts-v1 section 5.3):
# vote manager 1 proposes MsgRegisterDelegate, vote manager 2 approves it,
# and the approval executes it. Nothing posts to X; the post ids are made up.
register_delegates() {
  local name upper handle address proposed action index post=1790000000000000000
  for name in a b; do
    handle="alice_regtest"
    [[ "$name" == b ]] && handle="bob_regtest"
    post=$((post + 1))
    "$SVOTED" keys add "delegate-$name" --keyring-backend test --home "$VOTE_HOME" \
      --output json >/dev/null 2>>"$LOG_DIR/svoted.log" || die "could not make delegate $name's key"
    address="$("$SVOTED" keys show "delegate-$name" -a --keyring-backend test --home "$VOTE_HOME")"
    log "registering delegate $name: @$handle, $address"
    proposed="$(vote_tx vote-manager-1 propose-register-delegate "$address" "$handle" "$post")"
    action="$(jq -r '[.events[] | select(.type == "propose_coordinator_action")
      | .attributes[] | select(.key == "action_id") | .value][0] // empty' <<<"$proposed")"
    [[ -n "$action" ]] || die "the registration of delegate $name named no action id"
    vote_tx vote-manager-2 approve-coordinator-action "$action" >/dev/null
    index="$(curl -fsS "http://127.0.0.1:$VOTE_PORT/shielded-vote/v1/delegates/by-address/$address" |
      jq -r --arg handle "$handle" '.delegate | select(.handle == $handle) | .index')"
    [[ "$index" =~ ^[0-9]+$ ]] || die "the registry holds no entry for @$handle at $address"
    upper="$(tr '[:lower:]' '[:upper:]' <<<"$name")"
    record "DELEGATE_${upper}_INDEX" "$index"
    record "DELEGATE_${upper}_HANDLE" "$handle"
    record "DELEGATE_${upper}_ADDRESS" "$address"
  done
}

# write_config writes the static config, which trusts the throwaway key made
# here, and the dynamic config, whose vote server, PIR and proof hosts are
# the gateway's logical hosts. The rounds' entries are signed in by
# publish_round.
write_config() {
  local key trusted
  mkdir -p "$CONFIG_DIR"
  key="$("$VOTING_CONFIG" keygen --signer-id "$SIGNER_ID" --out "$SIGNER_SEED" --force)" ||
    die "voting-config keygen failed"
  trusted="$(sed -n 's/^trusted_keys_entry: //p' <<<"$key")"
  record SIGNER_PUBLIC_KEY "$(sed -n 's/^public_key_b64: //p' <<<"$key")"
  [[ -n "$trusted" && -n "$SIGNER_PUBLIC_KEY" ]] || die "voting-config keygen printed no key"
  jq -n --arg url "$CONFIG_HOST/dynamic-voting-config.json" --argjson key "$trusted" \
    '{static_config_version: 1, dynamic_config_url: $url, trusted_keys: [$key]}' \
    >"$CONFIG_DIR/static-voting-config.json"
  jq -n '{
    config_version: 1,
    vote_servers: [{url: "https://vote.vizor-vote.invalid", label: "regtest vote chain"}],
    pir_endpoints: [{url: "https://pir.vizor-vote.invalid", label: "regtest PIR"}],
    pir_layout: {pir_depth: 19, tier0_layers: 12, tier1_layers: 7, poly_len: 4096},
    supported_versions: {pir: ["v0"], vote_protocol: "v0", tally: "v0", vote_server: "v1"},
    rounds: {},
    extensions: {proxy_delegation_v1: {proof_rpc_urls: [
      "https://proof-a.vizor-vote.invalid", "https://proof-b.vizor-vote.invalid"
    ]}}
  }' >"$CONFIG_DIR/dynamic-voting-config.json"
  record STATIC_CONFIG_SOURCE "$CONFIG_HOST/static-voting-config.json?checksum=sha256:$(
    shasum -a 256 "$CONFIG_DIR/static-voting-config.json" | cut -d' ' -f1)"
}

# sign_wallet_list signs a Vizor wallet list (contracts-v1 section 12.3)
# with a row for every entry of the chain's registry, which holds only the
# test delegates, checks it with the chain as config CI does, and serves it
# from the gateway. The app pins the key through VIZOR_PROXY_WALLET_LIST_KEY.
sign_wallet_list() {
  local draft="$STATE_DIR/wallet-list.json" now
  # A rising version, so an app that stored an earlier stack's list takes
  # this one.
  now="$(date +%s)"
  curl -fsS "http://127.0.0.1:$VOTE_PORT/shielded-vote/v1/delegates?limit=1000" |
    jq --arg chain "$CHAIN_ID" --argjson now "$now" '{
      format: "zcash-vote-wallet-list/v1",
      wallet_id: "vizor",
      chain_id: $chain,
      version: $now,
      issued_at: $now,
      reserved_names: [],
      delegates: [.delegates[]? | {index, handle, address, name: ("Regtest " + .handle)}]
    }' >"$draft"
  "$VOTING_CONFIG" wallet-list sign --list "$draft" \
    --signer-id "$SIGNER_ID" --privkey-file "$SIGNER_SEED" --out "$draft" \
    2>"$LOG_DIR/wallet-list-sign.log" ||
    { cat "$LOG_DIR/wallet-list-sign.log" >&2; die "signing the wallet list failed"; }
  "$VOTING_CONFIG" wallet-list verify --list "$draft" \
    --wallet-id vizor --chain-id "$CHAIN_ID" \
    --allowed-key "$SIGNER_ID=$SIGNER_PUBLIC_KEY" \
    --chain-check "http://127.0.0.1:$VOTE_PORT" >"$LOG_DIR/wallet-list-verify.log" 2>&1 ||
    { cat "$LOG_DIR/wallet-list-verify.log" >&2; die "the wallet list does not verify"; }
  mv "$draft" "$CONFIG_DIR/wallet-list.json"
  record WALLET_LIST_URL "$CONFIG_HOST/wallet-list.json"
  record WALLET_LIST_KEY "$SIGNER_ID:$SIGNER_PUBLIC_KEY"
  log "signed the wallet list with $(jq '.delegates | length' "$CONFIG_DIR/wallet-list.json") delegates"
}

# start_gateway serves the configs, the list, the logical vote, PIR and
# proof hosts, the participation RPC, discovery and the delegates' ballot
# trigger on loopback.
start_gateway() {
  start_bg gateway python3 "$ROOT_DIR/scripts/e2e/voting-regtest-gateway.py" \
    --port "$GATEWAY_PORT" --config-dir "$CONFIG_DIR" \
    --pir-target "http://127.0.0.1:$PIR_PORT" \
    --vote-target "http://127.0.0.1:$VOTE_PORT" \
    --rpc-target "http://127.0.0.1:$VOTE_RPC_PORT" \
    --delegate-ballot-command "$(printf '%q' "$ROOT_DIR/scripts/e2e/flutter-macos-regtest-proxy-delegation.sh") ballots"
  wait_http "http://127.0.0.1:$GATEWAY_PORT/health" "voting gateway"
}

# create_round creates a proxy round over the regtest snapshot with two
# vote-manager approvals and publishes its config, then records it in the
# stack environment.
create_round() {
  local shim="$STATE_DIR/shims" env
  mkdir -p "$shim"
  cat >"$shim/grpcurl" <<EOF
#!/usr/bin/env bash
exec "$(command -v grpcurl)" -plaintext -import-path "$ROOT_DIR/protos" -proto service.proto "\$@"
EOF
  chmod +x "$shim/grpcurl"
  log "creating a proxy round over snapshot $SNAPSHOT_HEIGHT (window ${VOTE_WINDOW_SECS}s)"
  # Without it the round creator would fall back to ~/.svoted and port 26657.
  env="$(localnet env)" || die "could not read the localnet's environment"
  (
    eval "$env"
    PATH="$shim:$PATH" \
      ZASHI_LIGHTWALLETD="127.0.0.1:$IRONWOOD_LIGHTWALLETD_PORT" \
      ZASHI_PIR_URL="http://127.0.0.1:$PIR_PORT" \
      ZASHI_SNAPSHOT_HEIGHT="$SNAPSHOT_HEIGHT" ZASHI_VOTE_WINDOW_SECS="$VOTE_WINDOW_SECS" \
      ZASHI_PROPOSAL_COUNT="$PROPOSAL_COUNT" ZASHI_PROXY_DELEGATION=1 \
      cargo test --release --manifest-path "$VOTE_SDK_DIR/e2e-tests/Cargo.toml" \
      --test create_round_for_zashi create_round_for_zashi -- --ignored --nocapture
  ) >"$LOG_DIR/create-round.log" 2>&1 ||
    { tail -n 40 "$LOG_DIR/create-round.log" >&2; die "round creation failed"; }
  local round
  round="$(sed -n 's/^\[create-round\] round_id: //p' "$LOG_DIR/create-round.log" | tail -n 1)"
  [[ "$round" =~ ^[0-9a-f]{64}$ ]] || die "no round id in $LOG_DIR/create-round.log"

  publish_round "$round"
  record ROUND_ID "$round"
  log "round $round is published"
}

# publish_round waits for round $1's ceremony to publish its ea_pk, signs
# the round's ordinary entry into the dynamic config and checks it as the
# config repository's CI does. There is no per-round proxy entry or vetting:
# every active entry can take delegations.
publish_round() {
  local round="$1" ea_pk="" staged="$CONFIG_DIR/dynamic.staged"
  log "waiting for round $round's ceremony"
  for _ in $(seq 1 150); do
    ea_pk="$(curl -fsS "http://127.0.0.1:$VOTE_PORT/shielded-vote/v1/round/$round" 2>/dev/null |
      jq -r '.round.ea_pk // ""' 2>/dev/null || true)"
    [[ -n "$ea_pk" ]] && break
    sleep 2
  done
  [[ -n "$ea_pk" ]] || die "round $round never published an ea_pk"
  log "signing round $round into the dynamic config"
  cp "$CONFIG_DIR/dynamic-voting-config.json" "$staged"
  {
    "$VOTING_CONFIG" sign --round-id "$round" --ea-pk "$ea_pk" \
      --signer-id "$SIGNER_ID" --privkey-file "$SIGNER_SEED" \
      --pir-depth 19 --tier0-layers 12 --tier1-layers 7 --poly-len 4096 --merge "$staged" &&
      "$VOTING_CONFIG" verify --config "$staged" \
        --static-config "$CONFIG_DIR/static-voting-config.json"
  } >"$LOG_DIR/config-$round.log" 2>&1 ||
    { tail -n 30 "$LOG_DIR/config-$round.log" >&2; rm -f "$staged"; die "config signing failed"; }
  mv "$staged" "$CONFIG_DIR/dynamic-voting-config.json"
}

# --- Commands ---------------------------------------------------------------

# cmd_up brings the whole stack up and leaves it running. Once its checks
# pass, this invocation owns the stack and arms the exit trap $1, if given.
cmd_up() {
  require_cmd cargo
  require_cmd curl
  require_cmd docker
  require_cmd fvm
  require_cmd go
  require_cmd grpcurl
  require_cmd jq
  require_cmd lsof
  require_cmd make
  require_cmd openssl
  require_cmd python3
  [[ ! -f "$STACK_ENV" ]] || die "a stack is recorded in $STACK_ENV; run '$0 down' first"
  mkdir -p "$LOG_DIR"
  check_ports_free
  # shellcheck disable=SC2064 # the handler's name expands now
  [[ -z "${1:-}" ]] || trap "$1" EXIT
  local started=$SECONDS height
  build_pir
  build_voting_config
  init_vote_chain
  fund_wallet
  height="$("$ROOT_DIR/scripts/ironwood-regtest/rpc.sh" getblockcount)"
  start_pir "$height"
  start_vote_chain
  write_stack_env "$height"
  register_delegates
  write_config
  sign_wallet_list
  start_gateway
  create_round
  log "stack up in $((SECONDS - started))s; settings in $STACK_ENV"
}

# cmd_test runs the Flutter integration test against the running stack.
cmd_test() {
  [[ -f "$STACK_ENV" ]] || die "no stack is up; run '$0 up' first"
  local started=$SECONDS
  log "running the Flutter proxy delegation test for round $ROUND_ID"
  cd "$ROOT_DIR"
  if ! VIZOR_UNSTABLE_PROXY_DELEGATION=1 fvm flutter test "$TEST_FILE" -d macos \
    "${app_defines[@]}" \
    --dart-define=ZCASH_E2E_REUSE_MIGRATED_WALLET=true \
    --dart-define=ZCASH_E2E_FIRST_UNLOCK_MNEMONIC_KEYCHAIN=true \
    --dart-define=VIZOR_E2E_HIDDEN_WINDOW="${VIZOR_E2E_HIDDEN_WINDOW:-true}" \
    --dart-define=ZCASH_E2E_SCREENSHOT_DIR="${E2E_PROXY_SCREENSHOT_DIR:-}" 2>&1 |
    tee "$LOG_DIR/flutter-test.log"; then
    die "the Flutter test failed; see $LOG_DIR/flutter-test.log"
  fi
  curl -fsS "http://127.0.0.1:$VOTE_PORT/shielded-vote/v1/vote-summary/$ROUND_ID" \
    >"$LOG_DIR/final-tally-$ROUND_ID.json"
  log "proxy delegation E2E passed in $((SECONDS - started))s; tally in $LOG_DIR/final-tally-$ROUND_ID.json"
}

# cmd_ballots posts both delegates' ballots in the stack's current round,
# each a MsgSubmitDelegateBallot signed by the delegate's own key.
cmd_ballots() {
  [[ -f "$STACK_ENV" ]] || die "no stack is up; run '$0 up' first"
  local name options
  for name in a b; do
    options="$DELEGATE_A_OPTIONS"
    [[ "$name" == b ]] && options="$DELEGATE_B_OPTIONS"
    vote_tx "delegate-$name" submit-delegate-ballot "$ROUND_ID" "$options" >/dev/null
    log "delegate $name ballots $options in round $ROUND_ID"
  done
}

# cmd_app runs Vizor by hand, in a visible window, against the stack.
cmd_app() {
  [[ -f "$STACK_ENV" ]] || die "no stack is up; run '$0 up' first"
  cd "$ROOT_DIR"
  VIZOR_UNSTABLE_PROXY_DELEGATION=1 exec fvm flutter run -t "$MANUAL_ENTRYPOINT" -d macos \
    "${app_defines[@]}"
}

# cmd_status shows what runs.
cmd_status() {
  local name
  for name in pir-server gateway; do
    if [[ -f "$PID_DIR/$name.pid" ]] && kill -0 "$(cat "$PID_DIR/$name.pid")" 2>/dev/null; then
      echo "$name: running (pid $(cat "$PID_DIR/$name.pid"))"
    else
      echo "$name: stopped"
    fi
  done
  if [[ -f "$LOCALNET_DIR/pids/val1.pid" ]] && kill -0 "$(cat "$LOCALNET_DIR/pids/val1.pid")" 2>/dev/null; then
    echo "vote chain: running (pid $(cat "$LOCALNET_DIR/pids/val1.pid"))"
  else
    echo "vote chain: stopped"
  fi
  docker compose -p "$IRONWOOD_COMPOSE_PROJECT" -f "$ROOT_DIR/docker-compose.zcash-ironwood-regtest.yml" ps || true
  [[ -f "$STACK_ENV" ]] && cat "$STACK_ENV"
}

# cmd_down stops and removes everything this harness started.
cmd_down() {
  log "tearing the stack down"
  stop_bg gateway voting-regtest-gateway.py
  stop_bg pir-server nf-server
  [[ -f "$LOCALNET_DIR/localnet.env" ]] && localnet stop >/dev/null 2>&1 || true
  if [[ -d "$IRONWOOD_REGTEST_STATE_DIR" ]]; then
    "$ROOT_DIR/scripts/ironwood-regtest/reset.sh" >/dev/null 2>&1 || true
  fi
  rm -f "$STACK_ENV"
  log "down; logs are kept in $LOG_DIR"
}

# down_on_failure tears the stack down when the script exits non-zero.
down_on_failure() {
  local status=$?
  [[ $status == 0 ]] || cmd_down
}

# Every Flutter run's defines, read from the stack environment.
app_defines=()
if [[ -f "$STACK_ENV" ]]; then
  # shellcheck disable=SC1090
  . "$STACK_ENV"
  app_defines=(
    --dart-define=ZCASH_DEFAULT_NETWORK=regtest
    --dart-define=VIZOR_PROXY_DELEGATION_ENABLED=true
    --dart-define=ZCASH_REGTEST_IRONWOOD_ACTIVATION_HEIGHT="$ACTIVATION_HEIGHT"
    --dart-define=ZCASH_E2E_LIGHTWALLETD_URL="$LIGHTWALLETD_URL"
    --dart-define=ZCASH_E2E_VOTING_GATEWAY_URL="$GATEWAY_URL"
    --dart-define=ZCASH_E2E_VOTING_STATIC_CONFIG_URL="${STATIC_CONFIG_SOURCE:-}"
    --dart-define=ZCASH_E2E_VOTE_CHAIN_ID="$CHAIN_ID"
    --dart-define=ZCASH_E2E_VOTE_VALIDATOR_HASH="$VALIDATOR_HASH"
    --dart-define=ZCASH_E2E_VOTE_ROUND_ID="${ROUND_ID:-}"
    --dart-define=VIZOR_PROXY_WALLET_LIST_URL="${WALLET_LIST_URL:-}"
    --dart-define=VIZOR_PROXY_WALLET_LIST_KEY="${WALLET_LIST_KEY:-}"
    # Each delegate as <index>:<ballot options>:<handle>:<sv1 address>.
    --dart-define=ZCASH_E2E_PROXY_DELEGATE_A="${DELEGATE_A_INDEX:-}:$DELEGATE_A_OPTIONS:${DELEGATE_A_HANDLE:-}:${DELEGATE_A_ADDRESS:-}"
    --dart-define=ZCASH_E2E_PROXY_DELEGATE_B="${DELEGATE_B_INDEX:-}:$DELEGATE_B_OPTIONS:${DELEGATE_B_HANDLE:-}:${DELEGATE_B_ADDRESS:-}"
  )
fi

case "${1:-}" in
  "" | --keep)
    # Without --keep, everything comes down however the run ends.
    if [[ "${1:-}" == --keep ]]; then cmd_up; else cmd_up cmd_down; fi
    # A fresh process reads the stack environment cmd_up wrote.
    "$ROOT_DIR/scripts/e2e/flutter-macos-regtest-proxy-delegation.sh" test
    ;;
  up)
    # A failed bring-up stops what it started.
    cmd_up down_on_failure
    ;;
  round)
    [[ -f "$STACK_ENV" ]] || die "no stack is up; run '$0 up' first"
    create_round
    ;;
  test) cmd_test ;;
  ballots) cmd_ballots ;;
  app) cmd_app ;;
  status) cmd_status ;;
  down) cmd_down ;;
  *) die "unknown command $1; see the header of $0" ;;
esac
