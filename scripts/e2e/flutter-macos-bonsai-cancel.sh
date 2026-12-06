#!/usr/bin/env bash
# Send refuses too large a Quantum-Safe payment, and cancelling at Review releases
# the reserved coins. BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e cancel integration_test/bonsai_cancel_test.dart "$@"
