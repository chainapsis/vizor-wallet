#!/usr/bin/env bash
# Exercise the launch arguments without building or opening a wallet.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/scripts/nu9-devnet" "$tmp/build/nu9_devnet" "$tmp/bin"
cp "$(dirname "$0")/run-macos.sh" "$tmp/scripts/nu9-devnet/"
export PATH="$tmp/bin:$PATH"
unset NU9_TEST_WALLETS NU9_QR_BRIDGE SSH_CONNECTION VIZOR_NU9_SIMULATOR_DIR
unset VIZOR_LEDGER_SPECULOS_UFVK_API_URL VIZOR_LEDGER_SPECULOS_SIGNING_API_URL
for tool in fvm xcodebuild plutil; do
  printf '#!/bin/bash\nexit 0\n' > "$tmp/bin/$tool"
done
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/lsof"
printf '#!/bin/bash\necho "volume size used free"\necho "disk 100 0 100"\n' > "$tmp/bin/df"
cat > "$tmp/bin/open" <<'SH'
#!/bin/bash
set -eu
if [[ $1 == -a ]]; then
  exec bash "$3"
fi
printf '%s\n' "$@"
SH
chmod +x "$tmp"/bin/*
launch() {
  bash "$tmp/scripts/nu9-devnet/run-macos.sh" > "$tmp/args"
}
launch
if grep -q -- '--env' "$tmp/args"; then
  echo 'Unexpected simulator variables for a normal launch' >&2
  exit 1
fi
export VIZOR_NU9_SIMULATOR_DIR="$tmp/Keystone only"
launch
grep -Fx "VIZOR_NU9_SIMULATOR_DIR=$VIZOR_NU9_SIMULATOR_DIR" "$tmp/args"
export VIZOR_LEDGER_SPECULOS_UFVK_API_URL=http://127.0.0.1:51491
export VIZOR_LEDGER_SPECULOS_SIGNING_API_URL=http://127.0.0.1:51492
for SSH_CONNECTION in '' 'remote'; do
  export SSH_CONNECTION
  launch
  for key in VIZOR_NU9_SIMULATOR_DIR VIZOR_LEDGER_SPECULOS_UFVK_API_URL VIZOR_LEDGER_SPECULOS_SIGNING_API_URL; do
    grep -Fx "$key=${!key}" "$tmp/args"
  done
done
