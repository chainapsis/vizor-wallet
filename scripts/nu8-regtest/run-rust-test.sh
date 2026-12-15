#!/usr/bin/env bash
# Runs one NU8 regtest test target against a fresh lane: nu8_regtest_upgrade by
# default, or the target in NU8_REGTEST_TEST. The tests need room before A to fund
# and mature coinbase, so the lane starts from genesis unless RESET=0. Pass extra
# cargo test arguments after the script name.
#
#   NU8_REGTEST_LANE=2 NU8_REGTEST_NU8_HEIGHT=300 scripts/nu8-regtest/run-rust-test.sh
#   NU8_REGTEST_LANE=3 NU8_REGTEST_NU63_HEIGHT=120 NU8_REGTEST_NU7_HEIGHT=120 \
#     NU8_REGTEST_NU8_HEIGHT=340 NU8_REGTEST_TEST=nu8_regtest_migration scripts/nu8-regtest/run-rust-test.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
here="$NU8_ROOT_DIR/scripts/nu8-regtest"
if [[ "${RESET:-1}" == 1 ]]; then
  "$here/down.sh" --reset
fi
"$here/up.sh"
cd "$NU8_ROOT_DIR/rust"
cargo test --locked --test "${NU8_REGTEST_TEST:-nu8_regtest_upgrade}" "$@" -- --ignored --nocapture --test-threads=1
