#!/usr/bin/env bash
# A wallet with only Quantum-Safe funds pays a second wallet's Quantum-Safe address.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e pq-send integration_test/bonsai_pq_send_test.dart "$@"
