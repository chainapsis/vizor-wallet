#!/usr/bin/env bash
# Quantum vault: Move in from Shielded.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e vault-in-shielded integration_test/bonsai_vault_in_shielded_test.dart "$@"
