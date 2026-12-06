#!/usr/bin/env bash
# A Ledger account sets up its Quantum-Safe keys on the device, receives a
# Quantum-Safe payment, and pays a software account with a payment the device
# reviews and signs. Runs LEDGER_BONSAI_ELF, a Nano S Plus Regtest build of the
# Zcash app with Bonsai support, in Speculos, and builds the app with
# `ledger-bonsai` (docs/ledger/bonsai.md). LEDGER_BONSAI_FIRMWARE names that
# build in the property records. BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"

elf="${LEDGER_BONSAI_ELF:-}"
if [[ ! -f "$elf" ]]; then
  echo "set LEDGER_BONSAI_ELF to a Nano S Plus Regtest build of the Zcash app; see scripts/e2e/README.md \"Bonsai\"" >&2
  exit 1
fi
firmware="${LEDGER_BONSAI_FIRMWARE:-$(basename "$elf") sha256 $(shasum -a 256 "$elf" | cut -c1-12), Nano S Plus in Speculos}"
image="${VIZOR_LEDGER_SPECULOS_IMAGE:-ghcr.io/ledgerhq/speculos@sha256:56c7ec84c903147dac28e68706d3241218a3d9beb9562dd4a8c02947b2a24f47}"
work="$(mktemp -d "${TMPDIR:-/tmp}/vizor-bonsai-ledger.XXXXXX")"
container="vizor-bonsai-ledger-$(basename "$work" | tr '[:upper:]' '[:lower:]')"
cleanup() {
  docker rm -f "$container" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
cp "$elf" "$work/zcash-nanosplus.elf"
# Speculos uses its default seed, so every run sets up the same Bonsai keys.
docker run -d --name "$container" -p 127.0.0.1::5000 -v "$work:/apps:ro" "$image" \
  --model nanosp --display headless --api-port 5000 /apps/zcash-nanosplus.elf >/dev/null
port="$(docker inspect --format '{{(index (index .NetworkSettings.Ports "5000/tcp") 0).HostPort}}' "$container")"
speculos="http://127.0.0.1:$port"
for ((i = 0; i < 60; i++)); do
  curl --max-time 2 -fsS "$speculos/events?currentscreenonly=true" >/dev/null 2>&1 && break
  sleep 1
done
curl --max-time 2 -fsS "$speculos/events?currentscreenonly=true" >/dev/null

# The app's Rust library reads these in debug builds to reach Speculos instead of USB.
export VIZOR_LEDGER_SPECULOS_UFVK_API_URL="$speculos"
export VIZOR_LEDGER_SPECULOS_SIGNING_API_URL="$speculos"
# The runner sets its own EXIT trap, so give it a subshell.
(VIZOR_LEDGER_BONSAI=1 run_bonsai_macos_e2e ledger integration_test/bonsai_ledger_test.dart \
  --dart-define=LEDGER_SPECULOS_URL="$speculos" \
  --dart-define=LEDGER_FIRMWARE="$firmware" "$@")
