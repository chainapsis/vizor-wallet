# Vizor Bonsai Conformance & Fuzzing Report (`main`)

Vizor-layer conformance property tests, fuzzing harnesses, and Flutter boundary tests for `chainapsis/vizor-wallet` on `main` (rebased onto `bfa9b5aa0`) against `valargroup/zips#45`.

Upstream SDK/crypto crate conformance (`zakura-core/common`, `zakura-core/wallet-libraries`, `zpq-blake2-160`) is tracked in those repositories rather than duplicated here; this suite focuses strictly on Vizor's own integration layer.

---

## 1. Evidence Record

| Field | Value |
|---|---|
| **Base branch / commit** | `chainapsis/vizor-wallet` · `main` (`bfa9b5aa0`, post-NU8/Bonsai merge) |
| **Pinned SDK & crypto crates** | `zakura-* = 0.2.0-rc.3` · Common `= 7.0.0` · `bonsai-regtest` default feature |
| **Specification target** | `valargroup/zips#45` (`zips/draft-valargroup-post-quantum-transparent-wallet.md`) |
| **Default Rust Vizor conformance (`bonsai::conformance_tests`)** | **14 passed, 0 failed, 0 ignored** (all 3 former strict gaps now resolved on `main` and enabled by default) |
| **Fuzz replay unit smoke test (`bonsai::fuzz::tests`)** | **1 passed, 0 failed** |
| **Flutter/Dart boundary suite** | **7 passed, 0 failed** (0 analyzer issues) |
| **Structure-aware `cargo-fuzz` targets (`rust/qa/fuzz/bonsai/`)** | **121,663 ASan runs** across 2 Vizor targets (10s each) · **0 crashes** |

---

## 2. How to Run

```bash
# 1. Default CI-safe Vizor conformance tests (bonsai-regtest is a default feature)
cargo test --manifest-path rust/Cargo.toml --lib bonsai::conformance_tests

# 2. Fuzz replay unit test
cargo test --manifest-path rust/Cargo.toml --lib --features bonsai-fuzz bonsai::fuzz::tests

# 3. Coverage-guided libFuzzer campaigns (requires nightly + cargo-fuzz)
cd rust/qa/fuzz/bonsai
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_address_and_uivk -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pczt_v3_and_signing_checks -- -max_total_time=60 -rss_limit_mb=4096

# 4. Flutter/Dart boundary tests
fvm flutter test test/features/quantum_safe/bonsai_conformance_boundary_test.dart
```

---

## 3. Former Vizor-Layer Gaps Now Regression-Tested by Default

All three gaps originally reproduced under `bonsai-conformance-strict` are now fixed on `main` and run in default `cargo test`:

1. **`transaction-5` — `signing_checks::change` split/hostile labelled change bypass** (`rust/src/wallet/sync/bonsai/signing_checks.rs`, fixed in PR `#1338`)
   - *Regression test:* `transaction_5_vizor_signing_checks_rejects_split_hostile_labelled_change`
2. **`address-11` — `bonsai::is_receiver` unknown PQ scheme `0x7f` routing** (`rust/src/wallet/sync/bonsai.rs`, fixed in PR `#1339`)
   - *Regression test:* `address_11_vizor_routes_unknown_scheme_pq_receiver_verbatim`
3. **`address-2` — `bonsai::is_receiver` non-canonical Bech32m padding rejection** (`zakura-address = 7.0.0`, fixed upstream in `common#833`/`#849`)
   - *Regression test:* `address_2_vizor_is_receiver_rejects_noncanonical_bech32m_padding`
4. **`Window` SHOULD — Reused-receiver warning across FFI** (`rust/src/wallet/keys/bonsai.rs`, fixed in PR `#1340`).

---

## 4. `cargo-fuzz` Targets (`rust/qa/fuzz/bonsai/`)

| Fuzz Target | Vizor Surface Covered | Executions (10s ASan) | Crashes |
|---|---|---:|---:|
| `pq_address_and_uivk` (decoder v2) | `bonsai::is_receiver`, `pq_lookup`, `Destination` (`address-2/3/11`) | 5,107 (`cov: 2714, ft: 4636`) | 0 |
| `pczt_v3_and_signing_checks` (decoder v2) | Keystone & Ledger PCZT v3 refusal gates + v3 round-trip/self-combine (`transaction-3/11`, `device-omission-gate`) | 116,556 | 0 |
| **Total** | | **121,663** | **0** |

---

## 5. Scope & Formal Omissions

- **Omitted (`device-1`..`device-8`, `release-11`..`release-13`):** Hardware Bonsai signing is disabled on Keystone and Ledger; enforced in Rust (`device_boundary_*`, `pczt_v3_and_signing_checks`) and Flutter (`bonsai_conformance_boundary_test.dart` covering `postQuantumActiveProvider`, `quantumSafeReceiveAvailableProvider`, and `homeShowsQuantumSafe`).
- **Upstream SDK/crypto conformance (not duplicated here):** Tracked directly in `zakura-core/common` and `zakura-core/wallet-libraries`.
