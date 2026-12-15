# NU8 e2e harness

This harness tests Vizor across a network upgrade on a local Zakura regtest chain.
One chain lane runs `zakurad` and `ztreamerd` as native processes, so ten lanes fit
on one Linux machine. App scenarios reach a lane only through an HTTP driver, so
one scenario runs on the Linux desktop, the Android emulator and the iOS simulator.

## Pieces

| Path | What it is |
| --- | --- |
| `scripts/nu8-regtest/` | Chain lanes: `up.sh`, `down.sh`, `mine-to.sh`, `fund-coinbase.sh`, `snapshot.sh`, `run-rust-test.sh`, and `driver.py` (the HTTP driver). |
| `rust/tests/nu8_regtest_upgrade.rs` | Sends and shielding across activation, tip by tip. |
| `rust/tests/nu8_regtest_migration.rs` | Migration hold, `stopped_by_upgrade` and ZIP 219. It needs Orchard notes, which this chain cannot give. |
| `integration_test/e2e/` | App scenarios: `nu8_boundary_smoke_test.dart` and `nu8_boundary_send_test.dart`, with shared plumbing in `support/nu8_lane.dart`. |
| `scripts/e2e/linux-lane.sh` | A private X display, D-Bus session and keyring per desktop lane. |
| `scripts/e2e/nu8-boundary-smoke.sh`, `nu8-boundary-send.sh` | Run one scenario on a fresh lane, on Linux or a device. |
| `scripts/e2e/nu8-bundle-lanes.sh` | Run one prebuilt Linux bundle in several lanes at once. |
| `scripts/e2e/matrix.py` | Run the property matrix across refs and report it. |
| `e2e/matrix/` | Matrix manifests, one per ref, and overlays for refs whose API differs. |
| `e2e/catalog/nu8.json` | NU8 properties, in the same schema as `integration_test/bonsai/properties.json`. |
| `.github/workflows/nu8-e2e.yml` | Nightly CI: the matrix on a self-hosted Linux runner, and the Rust upgrade-window tests and a smoke build on Windows. The Linux job runs only when the repository variable `VIZOR_E2E_RUNNER` is `true`. |

## Lanes

Lane `N` (0–9) keeps its state in `.nu8-regtest/lane-N`. Its ports sit below the
Linux ephemeral range, so an emulator or browser cannot take them first:

| Port | Value |
| --- | --- |
| Node RPC | 21232 + 100N |
| lightwalletd | 23067 + 100N |
| Driver | 23088 + 100N |

`up.sh` pins the activation heights and ports in the lane directory. Set
`NU8_REGTEST_NU63_HEIGHT`, `NU8_REGTEST_NU7_HEIGHT` and `NU8_REGTEST_NU8_HEIGHT`
before the first `up.sh` of a lane.

## Quick start

```bash
NU8_REGTEST_LANE=2 scripts/nu8-regtest/run-rust-test.sh             # Rust crossing test, about 30 s
NU8_REGTEST_LANE=0 scripts/e2e/nu8-boundary-send.sh                 # Send across NU8, then a restart
FLUTTER_DEVICE=emulator-5560 NU8_REGTEST_LANE=3 scripts/e2e/nu8-boundary-send.sh
scripts/e2e/matrix.py run e2e/matrix/main.toml e2e/matrix/bonsai.toml
```

`nu8-boundary-send.sh` runs the phases in `NU8_E2E_PHASES` (default
`prepare resume after resume`). `after` receives, shields and sends after NU8;
`pq` runs the bonsai vault test from the `e2e/matrix/overlays/bonsai` overlay.
`NU8_E2E_PREPARE_ROOT=<worktree>` runs `prepare` in another build, which tests an
app update across NU8. `scripts/e2e/ledger-app-ragger.sh` runs a Ledger Zcash
app's own Ragger suites on Speculos; `VIZOR_LEDGER_APP_REPO` picks a fork for it
and for `ledger-speculos-docker.sh`.

The chain binaries come from `ZAKURAD`, `ZTREAMERD` and `PQNET_SMOKE`. The runs so
far used Zakura v1.10.1 (`f4df2a7e43`) and ztreamer `1213606` (v0.4.4). Zakura
enables NU8 without a feature flag.

## Writing a scenario

Call `startLane()` once per process: it reads the lane's heights from the driver's
`/profile` and configures the wallet. Write the endpoint with `writeLaneEndpoint`,
then drive the app. Report each property with `record(id, status, evidence)`; the
driver appends it to the run's `results.jsonl`. Move the chain only through the
driver (`/mine-to`, `/fund-coinbase`), never by shelling out from the app.
