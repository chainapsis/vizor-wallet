# Integration & Regtest E2E Guidelines

Rules for adding, editing, and running Flutter regtest E2E tests under `integration_test/`.
See also [scripts/e2e/README.md](../scripts/e2e/README.md) for runner details and specialized suites.

## Backends & Runner

- **Zakura + Zebra only**: Regtest chains live exclusively under `docker/regtest/` (`compose.zakura.yml`, `compose.zebra.yml`, `compose.sapling.yml`, `zakura.toml`). Do not reintroduce legacy `zcashd` or `zero-zcashd` stacks.
- **Run only when explicitly requested**: Regtest E2E builds and drives live Docker chains (Python 3.11+, Docker Compose, `grpcurl`, Cargo, FVM).
- **Primary runner**: `scripts/e2e/e2e_runner.py` (prebuilt binary reuse via `flutter drive --no-pub --use-application-binary` + fixed loopback lane proxy in `scripts/e2e/e2e_lane_proxy.py`).
  - List all 60 scenarios (51 shared, two Zebra-only Sapling migrations and seven Vault host cases) with `python3 scripts/e2e/e2e_runner.py --list`.
  - Focused dual-backend run: `python3 scripts/e2e/e2e_runner.py --quiet --backends zakura,zebra <scenario>`
  - Platform wrappers: `./run-regtest-rust-tests.sh`, `scripts/e2e/flutter-macos-regtest-full.sh`, `scripts/e2e/flutter-ios-regtest-mobile-full.sh`, and per-scenario `scripts/e2e/flutter-*.sh` (default `E2E_BACKENDS=zakura`; set `E2E_BACKENDS=zakura,zebra` for both).
  - Unless visual verification is requested, keep macOS windows hidden (default; override with `VIZOR_E2E_HIDDEN_WINDOW=false`).
  - Each Regtest case gets a private Compose project (`vizor-<uuid>-<index>`), dynamic ports, backend activation heights, and teardown cleanup. Logs remain under `.regtest-logs/suite-*/`.
  - Vault signing uses a private Testnet fixture once per run. Use `flutter.macos.vault` to include the Regtest admission check on each selected backend, or `vault` for the host cases alone. See the [Vault host guide](../scripts/vault-e2e/README.md#simulator-modes).

## Adding or Updating a Regtest Scenario

1. **Extract a reusable entry function**: Export `Future<void> runRegtest<Name>Test(WidgetTester tester, ...)` from the standalone `integration_test/regtest_*_test.dart` file so both standalone `fvm flutter test` and the prebuilt suite runner invoke the exact same logic.
2. **Register in BOTH Dart and Python**:
   - Dispatch the scenario in `integration_test/regtest_suite_runner_test.dart` (macOS) or `integration_test/regtest_mobile_suite_runner_test.dart` (iOS).
   - Register the matching `ScenarioSpec` in `scripts/e2e/e2e_scenarios.py`.
   - `test_flutter_dispatch_exactly_matches_phases` in `scripts/e2e/test_e2e_runner.py` enforces exact parity between Python specs and Dart dispatch cases.
3. **Choose the right build profile**:
   - `default`: compiles with `ZCASH_E2E_LIGHTWALLETD_URL` pointing to the lane proxy.
   - `no_lwd_override`: omits `ZCASH_E2E_LIGHTWALLETD_URL` — **required** for any preset, fallback, custom-endpoint, or startup-stall scenario so genuine endpoint selection is tested.
   - Keep cached `.app` basenames (`Vizor.app`, `Runner.app`) unchanged; Flutter's iOS simulator `log stream` matches `processImagePath ENDSWITH`.
4. **Reuse shared helpers (no copy-pasted RPC/driver code)**:
   - **Desktop RPC, mining, and driver calls**: use `integration_test/support/regtest_rpc_client.dart` (`RegtestRpcClient`). Do not duplicate `_mineRegtestBlocks`, `_zcashdRpc`, or `_postDriver`.
   - **Desktop onboarding/birthday**: use `support/desktop_onboarding_flow.dart` and `support/desktop_regtest_flow.dart` (`desktopRegtestBirthdayHeightOverride`).
   - **Mobile flows & iOS 26+ native tab bar**: use `support/mobile_regtest_flow.dart` (`selectMobileTab`, `openHomeTab`, `openActivityTab`, `openSettingsTab`). Do not tap Flutter tab semantics directly on iOS, where UIKit owns the native `UITabBar` (`IosNativeTabBar`).
5. **Activation heights & runtime config**:
   - Read scenario, backend, activation heights (`nu63`, `nu7`, `nu8`, `pq`), and birthday height from `E2eRuntimeConfig` (`support/e2e_runtime_config.dart`). Never bake per-case ports or backend-specific heights into `--dart-define`.

## Wallet State, Storage & Isolation Rules

- Always run regtest app tests with `--dart-define=ZCASH_DEFAULT_NETWORK=regtest`; never use the legacy `ZCASH_USE_E2E_STORAGE` path. Secure storage and wallet DB names are network-scoped.
- Guard all state cleanup on `kZcashDefaultNetworkName == ZcashNetwork.regtest.name`, then delete `getWalletDbName()` plus its `-shm` / `-wal` files.
- **iOS simulator**:
  - The fast runner uses a dedicated disposable simulator (`vizor-e2e-mobile-lane<N>`) unless given `SIMULATOR_UDID` or `--ios-udid`. Never touch unrelated booted simulators.
  - Because `flutter test` reinstalls the app (clearing the DB container while Keychain persists until first launch), run `cleanupE2eWalletState()` at both test start and teardown. Cross-process restart phases require `--no-uninstall`.
  - Gift Card tests must also call `cleanupMobileE2ePaymentLinkClaimWallets()` in teardown. Tests that write to the pasteboard must clear it in teardown (simulator pasteboard outlives the app container).
  - The iOS simulator shares host loopback (`127.0.0.1` URLs, in-test `RegtestLightwalletdProxy`, and the Python driver work unchanged). Android emulators would require `10.0.2.2` and are out of scope.
- **Mempool & reorg tests**:
  - Mempool receive tests must use external Zakura/Zebra funding via the shared driver, not another in-app account.
  - Mempool-during-sync tests pre-mine regtest blocks and pass `ZCASH_E2E_SYNC_BATCH_SIZE` and `ZCASH_E2E_SYNC_BATCH_DELAY_MS`.
  - Mempool expiry and Gift Card reorg tests use a second isolated node to submit a longer coinbase-only branch; preserve real block, mempool, and finality checks.
- **Platform coverage notes**:
  - Desktop-only scenarios today: custom-endpoint privacy (no mobile endpoint settings UI), mempool during-sync / expiry variants, payment-request round trip, payment-URI locked-send, Gift Card restart/reorg recovery.
  - Mobile Gift Card round trip drives **Redeem a card → Paste card link** (universal-link claiming requires a publicly reachable HTTPS origin). Mobile payment-URI send injects `onUris` over `com.zcash.wallet/payment_uri`.
  - Ironwood NU6.3→NU7 migration, mobile Ironwood restart/gift-onboarding, and voting suites run on private Zakura or Zebra chains (`scripts/e2e/zebra_ironwood.py`, `scripts/nu7-regtest/`). Standalone wrappers default to Zebra and accept `--backends zakura,zebra` for sequential runs. The pre-activation Orchard signer requires NU6.3 at 500.

## Validation Before Committing E2E Changes

```bash
fvm flutter analyze integration_test/
python3 -m unittest discover -s scripts/e2e -p 'test_*.py' -v
bash -n scripts/e2e/*.sh scripts/nu7-regtest/*.sh
```
