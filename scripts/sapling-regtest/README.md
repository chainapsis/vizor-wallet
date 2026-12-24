# Sapling regtest

A Zebra 8.0.1 and lightwalletd v0.7.0 chain for moving Sapling funds to
Ironwood, before and after the Sapling pool is frozen.

```sh
scripts/sapling-regtest/run-rust-test.sh   # both chains, then clean up
scripts/sapling-regtest/up.sh              # or keep one running
scripts/sapling-regtest/down.sh
```

- NU8 activates at `SAPLING_REGTEST_NU8_HEIGHT` (40). Nothing can enter
  Sapling after it, so fund a wallet before it: `generatetoaddress` mines
  coinbases to a Sapling address.
- Zebra freezes Sapling at `SAPLING_REGTEST_FREEZE_HEIGHT` (60). Set it empty
  for a node that has not adopted the freeze.
- Sapling proofs need the parameters in `~/.zcash-params`, or
  `SAPLING_PARAMS_DIR`.
- Zebra RPC listens on 48332 (`SAPLING_REGTEST_RPC_PORT`) and lightwalletd on
  49167 (`SAPLING_REGTEST_LIGHTWALLETD_PORT`), loopback only.
