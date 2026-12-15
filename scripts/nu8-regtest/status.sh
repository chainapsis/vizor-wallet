#!/usr/bin/env bash
# Prints the lane's tip, the node's branch for the next block, and what
# ztreamerd's GetLightdInfo announces. The in-field builds (v0.0.68, v0.0.69)
# and main without a configured NU8 read exactly these GetLightdInfo fields.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
info="$(nu8_rpc getblockchaininfo)"
lightd="$(nu8_lightd_info)"
python3 - "$info" "$lightd" "$NU8_REGTEST_NU8_HEIGHT" <<'PY'
import json, sys
info, lightd, nu8 = json.loads(sys.argv[1]), json.loads(sys.argv[2]), int(sys.argv[3])
tip = info["blocks"]
consensus = info.get("consensus", {})
print(json.dumps({
    "tip": tip,
    "blocksToNu8": nu8 - tip,
    "node": {"chain": info.get("chain"), "chaintip": consensus.get("chaintip"),
             "nextblock": consensus.get("nextblock")},
    "lightd": {k: lightd.get(k) for k in (
        "chainName", "blockHeight", "consensusBranchId", "upgradeName",
        "upgradeHeight", "pqTransparentSupport", "vendor", "version")},
}, indent=2))
PY
