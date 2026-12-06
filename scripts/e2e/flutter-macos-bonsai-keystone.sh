#!/usr/bin/env bash
# A Keystone account shares its Quantum-Safe keys with Vizor over QR, receives a
# Quantum-Safe payment, and pays a software account with a payment the Keystone
# simulator signs. Builds the simulator from the Bonsai firmware fork
# (keystone-signer/build.sh bonsai) and shows the app beside it, since the
# simulator reads Vizor's QR from the screen. BONSAI_PROFILE=devnet|local selects
# the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/vizor-bonsai-keystone.XXXXXX")"
server=""
cleanup() {
  if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/gui"
"$BONSAI_E2E_ROOT/scripts/e2e/keystone-signer/build.sh" "$work/gui/payment" bonsai
python3 "$BONSAI_E2E_ROOT/scripts/e2e/keystone-signer/server.py" \
  --gui-dir "$work/gui" --port-file "$work/port" &
server=$!
for ((i = 0; i < 100; i++)); do
  [[ -s "$work/port" ]] && break
  kill -0 "$server"
  sleep 0.1
done
# The runner sets its own EXIT trap, so give it a subshell.
(VIZOR_E2E_HIDDEN_WINDOW=false run_bonsai_macos_e2e keystone integration_test/bonsai_keystone_test.dart \
  --dart-define=KEYSTONE_SIGNER_URL="http://127.0.0.1:$(<"$work/port")" \
  --dart-define=KEYSTONE_ACCOUNT_UR="$(tr '\n' ' ' <"$work/gui/payment/account.ur")" \
  --dart-define=KEYSTONE_FIRMWARE="$(<"$work/gui/payment/firmware")" "$@")
