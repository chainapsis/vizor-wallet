# Vizor Bonsai Conformance & Fuzzing Report (`bonsai` post-#1337)

Vizor-layer conformance property tests, fuzzing harnesses, and Flutter boundary tests for `chainapsis/vizor-wallet` on branch `bonsai` (base `b8146ae69`, post-PR `#1337`) against `valargroup/zips#45`.

Upstream SDK/crypto crate conformance (`zakura-core/common`, `zakura-core/wallet-libraries`, `zpq-blake2-160`) is tracked in those repositories rather than duplicated here; this suite focuses strictly on Vizor's own integration layer.

---

## 1. Evidence Record

| Field | Value |
|---|---|
| **Base branch / commit** | `chainapsis/vizor-wallet` · `bonsai` (`b8146ae69`, post-`#1337`) |
| **Pinned SDK & crypto crates** | `common @ f5805b7c` (`7.0.0-alpha.5`) · `wallet-libraries @ 3a4f48cc` (`#491`) · `zpq-blake2-160 0.4.0-rc.1` |
| **Specification target** | `valargroup/zips#45` (`zips/draft-valargroup-post-quantum-transparent-wallet.md`) |
| **Default Rust Vizor conformance (`bonsai::conformance_tests`)** | **11 passed, 0 failed, 3 strict Vizor gaps ignored** |
| **Strict Rust Vizor conformance (`bonsai-conformance-strict`)** | **11 passed, 3 failed, 0 ignored** (all 3 Vizor-local reproducers fail cleanly) |
| **Existing Vizor Bonsai baseline (`bonsai::tests`)** | **26 passed, 0 failed** |
| **Fuzz replay unit smoke test (`bonsai::fuzz::tests`)** | **1 passed, 0 failed** |
| **Flutter/Dart boundary suite** | **8 passed, 0 failed** (0 analyzer issues) |
| **Structure-aware `cargo-fuzz` targets (`rust/qa/fuzz/bonsai/`)** | **121,663 ASan runs** across 2 Vizor targets (10s each) · **0 crashes** |

---

## 2. How to Run

```bash
# 1. Default CI-safe Vizor conformance tests
cargo test --manifest-path rust/Cargo.toml --lib --features bonsai-regtest bonsai::conformance_tests

# 2. Strict audit (also runs the 3 live Vizor-local gap reproducers)
cargo test --manifest-path rust/Cargo.toml --lib --features "bonsai-regtest bonsai-conformance-strict" bonsai::conformance_tests

# 3. Fuzz replay unit test
cargo test --manifest-path rust/Cargo.toml --lib --features bonsai-fuzz bonsai::fuzz::tests

# 4. Coverage-guided libFuzzer campaigns (requires nightly + cargo-fuzz)
cd rust/qa/fuzz/bonsai
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_address_and_uivk -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pczt_v3_and_signing_checks -- -max_total_time=60 -rss_limit_mb=4096

# 5. Flutter/Dart boundary tests
flutter test test/features/quantum_safe/bonsai_conformance_boundary_test.dart
```

---

## 3. Vizor-Layer Gaps Reproduced by `bonsai-conformance-strict`

1. **`transaction-5` — `signing_checks::change` split/hostile labelled change bypass** (`rust/src/wallet/sync/bonsai/signing_checks.rs:56`, fixed in PR `#1338`)
   - *Threat model:* Defence-in-depth over Vizor's in-memory PCZT envelope (`Request.envelope`).
   - *Bug:* Uses `.iter().any(...)` so a PCZT containing the genuine change output plus a second attacker-owned output carrying a `key_origin` passes.
   - *Reproducer:* `transaction_5_strict_vizor_signing_checks_must_reject_split_hostile_labelled_change`
2. **`address-11` — `bonsai::is_receiver` drops unknown PQ scheme `0x7f`** (`rust/src/wallet/sync/bonsai.rs:251`, fixed in PR `#1339`)
   - *Bug:* Filters for `s == PqScheme::Bonsai` instead of accepting any format-0 `0x04` receiver.
   - *Reproducer:* `address_11_strict_vizor_routes_unknown_scheme_pq_receiver_verbatim`
3. **`address-2` — `bonsai::is_receiver` inherits non-canonical Bech32m padding acceptance** (`rust/src/wallet/sync/bonsai.rs:251`)
   - *Bug:* Delegates to `Address::decode` / `ZcashAddress::try_from_encoded`, which accepts non-zero Bech32m padding bits and extra zero 5-bit groups (tracked upstream in `common#833`/`#849`).
   - *Reproducer:* `address_2_strict_vizor_is_receiver_rejects_noncanonical_bech32m_padding`
4. **`Window` SHOULD — Reused-receiver warning suppressed across FFI** (`rust/src/wallet/keys/bonsai.rs:47`, fixed in PR `#1340` with dedicated Rust + Flutter tests).

---

## 4. `cargo-fuzz` Targets (`rust/qa/fuzz/bonsai/`)

| Fuzz Target | Vizor Surface Covered | Executions (10s ASan) | Crashes |
|---|---|---:|---:|
| `pq_address_and_uivk` (decoder v2) | `bonsai::is_receiver`, `pq_lookup`, `Destination` (`address-2/3/11`) | 5,107 (`cov: 2714, ft: 4636`) | 0 |
| `pczt_v3_and_signing_checks` (decoder v2) | Keystone & Ledger PCZT v3 refusal gates + v3 round-trip/self-combine (`transaction-3/11`, `device-omission-gate`) | 116,556 | 0 |
| **Total** | | **121,663** | **0** |

---

## 5. Scope & Formal Omissions

- **Omitted (`device-1`..`device-8`, `release-11`..`release-13`):** Hardware Bonsai signing is disabled on Keystone and Ledger; enforced in Rust (`device_boundary_*`, `pczt_v3_and_signing_checks`) and Flutter (`bonsai_conformance_boundary_test.dart`).
- **Upstream SDK/crypto gaps (not duplicated here):** Durable signing budget (`wallet-libraries#469`), linked 1,000-block settlement (`wallet-libraries#470`), checked release (`valargroup/bonsai#23/#25`), R2 UIVK/UFVK validation (`common#833/#834`), and checked PCZT signer (`common#828`).
