#!/usr/bin/env bash
# Quantum vault: Move in from Transparent.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e vault-in-transparent integration_test/bonsai_vault_in_transparent_test.dart "$@"
