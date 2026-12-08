#!/usr/bin/env bash
# The app quits after signing a Quantum-Safe payment and before broadcasting it,
# and the restarted app broadcasts it once. Then it quits after a new account
# saves its Quantum-Safe address and before showing it, and the restarted app
# shows and watches that address. Each quit uses a debug-only stop point.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e interrupted \
  integration_test/bonsai_interrupted_send_test.dart,integration_test/bonsai_interrupted_resume_test.dart,integration_test/bonsai_interrupted_receive_test.dart "$@"
