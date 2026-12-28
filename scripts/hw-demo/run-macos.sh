#!/usr/bin/env bash
# Builds the hardware wallet key switch demo (lib/hw_demo_main.dart with the
# `hw-demo` Rust feature) as an unsigned macOS app and opens it.
# HW_DEMO_NODE, host:port of a node from run-node.sh, puts that in place of the demo's own
# chain. See rust/hw_demo/README.md. Arguments, such as
# --dart-define=VIZOR_E2E_QR_BRIDGE_DIR=<dir>, go to the Flutter build.
set -euo pipefail

VIZOR_RUST_FEATURES=hw-demo exec "$(dirname "$0")/../run-unsigned-macos.sh" \
  lib/hw_demo_main.dart "${HW_DEMO_BUNDLE_ID:-dev.adamtucker.vizor.hwdemo}" hw_demo "$@"
