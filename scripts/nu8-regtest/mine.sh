#!/usr/bin/env bash
# Mines N blocks (default 1) and waits until ztreamerd serves them. Prints the tip.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
blocks="${1:-1}"
if ! [[ "$blocks" =~ ^[0-9]+$ ]]; then
  echo "usage: mine.sh [blocks]" >&2
  exit 1
fi
nu8_mine "$blocks"
nu8_node_height
