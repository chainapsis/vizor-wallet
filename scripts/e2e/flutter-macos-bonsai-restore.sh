#!/usr/bin/env bash
# A seed receives Quantum-Safe funds, then a fresh install restores it and
# rediscovers them. BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e restore \
  integration_test/bonsai_restore_prepare_test.dart,integration_test/bonsai_restore_resume_test.dart "$@"
