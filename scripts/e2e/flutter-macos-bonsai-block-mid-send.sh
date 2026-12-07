#!/usr/bin/env bash
# A Quantum-Safe send keeps going when blocks land while Send checks the
# recipient, between Review and Confirm, and while the status screen waits.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e block-mid-send integration_test/bonsai_block_mid_send_test.dart "$@"
