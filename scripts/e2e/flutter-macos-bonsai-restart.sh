#!/usr/bin/env bash
# A new wallet shows its Quantum-Safe address, the app exits, and the restarted
# app shows the same address and spends a coin paid to it.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e restart \
  integration_test/bonsai_restart_prepare_test.dart,integration_test/bonsai_restart_resume_test.dart "$@"
