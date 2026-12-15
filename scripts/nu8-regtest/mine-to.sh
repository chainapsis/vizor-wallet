#!/usr/bin/env bash
# Mines until the tip reaches HEIGHT, for example A-30 with mine-to.sh $((A - 30)).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
target="${1:?usage: mine-to.sh HEIGHT}"
tip="$(nu8_node_height)"
if ((tip < target)); then
  nu8_mine $((target - tip))
fi
nu8_node_height
