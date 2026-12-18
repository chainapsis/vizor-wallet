#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=scripts/macos-dmg.sh
source "$(dirname "${BASH_SOURCE[0]}")/macos-dmg.sh"

# Stub the system commands so the retry policy can be tested without a mount.
hdiutil() {
  [[ $# == 2 && $1 == detach && $2 == /dev/test ]] || exit 1
  local result="${results[$calls]}"
  calls=$((calls + 1))
  return "$result"
}

sleep() {
  [[ $# == 1 && $1 == 2 ]] || exit 1
  waits=$((waits + 1))
}

lsof() {
  [[ $# == 4 && $1 == -nP && $2 == +f && $3 == -- && $4 == "/Volumes/Test DMG" ]] || exit 1
  diagnostics=$((diagnostics + 1))
  return 1 # No open files found. Must not replace the detach error.
}

check_detach() {
  local expected_status="$1" expected_diagnostics="$2"
  shift 2
  local results=("$@") calls=0 waits=0 diagnostics=0 actual=0
  detach_dmg /dev/test "/Volumes/Test DMG" || actual=$?
  if (( actual != expected_status || diagnostics != expected_diagnostics ||
        calls != $# || waits != $# - 1 )); then
    echo "For [$*] got status=$actual calls=$calls waits=$waits diagnostics=$diagnostics" >&2
    exit 1
  fi
}

# Expected exit status, lsof call count, then successive hdiutil exit statuses.
check_detach 0 0 0
check_detach 0 0 16 0
check_detach 0 0 16 16 16 16 16 0
check_detach 16 1 16 16 16 16 16 16
check_detach 1 0 1
check_detach 5 0 16 5
echo "DMG detach tests passed"
