#!/usr/bin/env bash
# Leave Review by Cancel and Back, the sidebar, or an account switch, then finish
# the same Send, Move in or Move out.
# BONSAI_PROFILE=devnet|local selects the chain.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-bonsai.sh"
run_bonsai_macos_e2e review-exits integration_test/bonsai_review_exits_test.dart "$@"
