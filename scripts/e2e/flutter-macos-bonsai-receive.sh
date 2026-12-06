#!/usr/bin/env bash
# A fresh wallet receives Quantum-Safe funds; discovery shows them, spendable at six
# confirmations. BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e receive integration_test/bonsai_receive_test.dart "$@"
