#!/usr/bin/env bash
# Send pays across Shielded and Quantum-Safe in both directions, and Activity
# lists each payment on both accounts.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e cross-pool-send integration_test/bonsai_cross_pool_send_test.dart "$@"
