#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
case "${1:-}" in
  test) feature=regtest-mlkem-e2e ;;
  run) feature=regtest-mlkem ;;
  *) echo 'usage: hybrid-macos.sh test|run' >&2; exit 2 ;;
esac
config=rust/cargokit.yaml
if [[ -e $config || -L $config ]]; then
  echo "Existing $config, refusing to overwrite" >&2
  exit 1
fi
set -C
printf 'cargo:\n  debug:\n    extra_flags: ["--features", "%s"]\n' "$feature" > "$config"
trap 'rm -f "$config"' EXIT
flags=(-d macos --dart-define=ZCASH_DEFAULT_NETWORK=regtest --dart-define=VIZOR_HYBRID_REGTEST=true)
if [[ $1 == test ]]; then
  fvm flutter test integration_test/hybrid_localnet_test.dart --reporter expanded "${flags[@]}" \
    --dart-define=VIZOR_HYBRID_E2E=true --dart-define=VIZOR_E2E_HIDDEN_WINDOW=true
else
  fvm flutter run "${flags[@]}"
fi
