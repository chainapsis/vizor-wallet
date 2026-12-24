# Sapling regtest

A Zebra 8.0.1 and lightwalletd v0.7.0 chain for moving Sapling funds to
Ironwood, before and after the Sapling pool is frozen.

```sh
scripts/sapling-regtest/run-rust-test.sh   # both cases through the E2E runner
python3 scripts/e2e/e2e_runner.py --backends zebra rust.sapling.freeze
python3 scripts/e2e/e2e_runner.py --backends zebra rust.sapling.open
scripts/sapling-regtest/up.sh              # or keep one running
scripts/sapling-regtest/down.sh
```

- NU8 activates at `SAPLING_REGTEST_NU8_HEIGHT` (40). Nothing can enter
  Sapling after it, so fund a wallet before it: `generatetoaddress` mines
  coinbases to a Sapling address.
- The freeze case uses `SAPLING_REGTEST_FREEZE_HEIGHT` (default 60). The open
  case always omits the freeze. For manual `up.sh`, set the variable to an
  empty string to keep Sapling open.
- Sapling proofs need the parameters in `~/.zcash-params`, or
  `SAPLING_PARAMS_DIR`.
- Automated cases use separate Compose projects with dynamic loopback ports.
  Each case writes a report entry and logs under `.regtest-logs/suite-rust-*/`.
  The wrapper accepts runner flags such as `--quiet` and `--continue-on-error`.
- With manual `up.sh`, Zebra RPC listens on 48332 (`SAPLING_REGTEST_RPC_PORT`) and lightwalletd on
  49167 (`SAPLING_REGTEST_LIGHTWALLETD_PORT`), loopback only.
