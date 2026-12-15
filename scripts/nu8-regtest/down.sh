#!/usr/bin/env bash
# Stops one lane. With --reset, also deletes its chain, index and pinned heights.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

nu8_stop ztreamerd
nu8_stop zakurad
if [[ "${1:-}" == "--reset" ]]; then
  rm -rf "$NU8_REGTEST_DIR"
  echo "lane $NU8_REGTEST_LANE stopped and reset"
else
  echo "lane $NU8_REGTEST_LANE stopped"
fi
