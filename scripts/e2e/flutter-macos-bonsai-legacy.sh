#!/usr/bin/env bash
# Quantum-Safe payments across pools: PQ to legacy, legacy to PQ, and mixed inputs.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e legacy integration_test/bonsai_legacy_test.dart "$@"
