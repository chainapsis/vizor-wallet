#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
compose down --volumes --remove-orphans
rm -rf "$STATE_DIR"
