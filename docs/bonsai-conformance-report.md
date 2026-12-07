# Vizor Bonsai Conformance & Fuzzing Report (`release/v0.0.68-bonsai.0`)

Executable conformance & fuzzing audit of `chainapsis/vizor-wallet` at tag `release/v0.0.68-bonsai.0` against the draft Post-Quantum Transparent Wallet ZIP (`valargroup/zips#45`, `zips/draft-valargroup-post-quantum-transparent-wallet.md`).

---

## 1. Evidence Record (per ZIP "Test interfaces -> Evidence record")

| Field | Value |
|---|---|
| **Wallet repo / tag / commit** | `chainapsis/vizor-wallet` · `release/v0.0.68-bonsai.0` (`48ef646b310f81318bd4728176ec1f18d03785df`) |
| **Test branch / worktree** | `feat/bonsai-conformance-fuzz` (`/home/ryqford/dev/zcash/vizor-wallet-bonsai-fuzz`) |
| **Specification target** | `valargroup/zips#45` (`evan/pq-wallet-zip`, head `93a9d924f403f8e1aeb56189f300718c351e8a5e`) |
| **Signature construction** | Bonsai (`ZPQ-SHA2-160`), fixed digit sum (`WOTS_DIGIT_SUM = 232`), Regular profile (`KeyMode::Regular`) |
| **Pinned crypto crate** | `zpq-sha2-160 = 0.2.0` (crates.io) |
| **Pinned SDK crates** | `zakura-core/common @ 7e8cd8ab` · `zakura-core/wallet-libraries @ f662b20c` |
| **Rust toolchains** | Stable `rustc 1.98.1` (`proptest 1.6.0`) · Nightly `rustc 1.101.0-nightly` (`cargo-fuzz 0.13.2`, `libfuzzer-sys 0.4`, ASan) |
| **Flutter toolchain** | `3.47.8` (FVM) |
| **Default Rust conformance suite** | **40 passed, 0 failed, 15 strict gaps ignored** (`5.29s`) |
| **Strict audit Rust suite (`bonsai-conformance-strict`)** | **40 passed, 15 failed, 0 ignored** (`5.45s`) — all 15 gap reproducers fail cleanly |
| **Existing Vizor Bonsai baseline tests** | **32 passed, 0 failed** (`5.59s`) |
| **Flutter/Dart boundary suite** | **6 passed, 0 failed** (`<1s`, including 50 randomized `QuantumSafeOperationLifecycle` trials) |
| **Coverage-guided fuzzing (`rust/qa/fuzz/bonsai/`)** | **8,906,814 total ASan-instrumented runs** across 4 targets (30s each) · **0 crashes** |

---

## 2. How to Run Every Suite (Zakura Stack Pattern)

```bash
# 1. Default CI-safe Rust property test suite (all passing properties + negative controls)
cargo test --manifest-path rust/Cargo.toml --lib --features bonsai-regtest bonsai::conformance_tests

# 2. Strict ZIP conformance audit (runs all 15 known v0.0.68-bonsai.0 gap reproducers)
cargo test --manifest-path rust/Cargo.toml --lib --features "bonsai-regtest bonsai-conformance-strict" bonsai::conformance_tests

# 3. Coverage-guided libFuzzer campaigns (Zakura qa/fuzz pattern; requires nightly + cargo-fuzz 0.13.2)
cd rust/qa/fuzz/bonsai
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_address_and_uivk -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pczt_v3_and_signing_checks -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_derivation_and_contexts -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_pool_state_machine -- -max_total_time=60 -rss_limit_mb=4096

# 4. Flutter/Dart boundary tests
flutter test test/features/quantum_safe/bonsai_conformance_boundary_test.dart
```

---

## 3. Concrete Findings & Conformance Gaps on `release/v0.0.68-bonsai.0`

### A. Vizor-Local Findings (Fixable Directly in `vizor-wallet`)

1. **`transaction-5` (High — Split/Hostile Labelled Change Bypass)**
   - **Where:** `rust/src/wallet/sync/bonsai/signing_checks.rs:55`
   - **Bug:** `signing_checks::change` checks `pczt.pq_transparent().outputs().iter().any(|output| origin.key_index() == index && commitment == expected.commitment())`. If a PCZT contains the genuine change output *plus* a second attacker-owned output also labelled with a `key_origin`, `.any(...)` returns `true` and approves the transaction.
   - **Live reproducer:** `transactions_and_pczt::transaction_5_strict_vizor_signing_checks_must_reject_split_hostile_labelled_change`
   - **Fix:** Validate *every* PQ output carrying `key_origin().is_some()` (reject any labelled output whose recomputed commitment fails to match its origin, or any labelled output beyond the expected change index).

2. **`address-11` (Medium — Unknown PQ Scheme `0x7f` Dropped by Router)**
   - **Where:** `rust/src/wallet/sync/bonsai.rs:272`
   - **Bug:** `bonsai::is_receiver` checks `a.pq_transparent().is_some_and(|(s, _)| s == PqScheme::Bonsai)`, preventing Vizor from routing a format-0 `0x04` receiver with an unknown scheme byte (`0x7f`) verbatim as required by ZIP `address-3` / `address-11`.
   - **Live reproducer:** `addresses_and_uivk::address_11_strict_vizor_routes_unknown_scheme_pq_receiver_verbatim`

3. **`Window` SHOULD — Reused-Receiver Warning Suppressed Across FFI**
   - **Where:** `rust/src/wallet/keys/bonsai.rs:47`
   - **Gap:** `IssuedReceiver::Fresh(a) | IssuedReceiver::Reused(a) => Ok(Some(a))` discards whether the receiver was reused, so Flutter cannot warn the user when the window is full and a receiver is reused.

4. **SQLite vs `PqPoolState::from_parts` Invariant Asymmetry (Found by `libFuzzer`)**
   - **Where:** `zakura/pq-keys/src/pool.rs:170` vs `pq_transparent_key_pools` `CHECK (issued_end <= provisioned_end)`
   - **Finding:** `libFuzzer` (`pq_pool_state_machine`) immediately found that `PqPoolState::from_parts` permits `issued_end > provisioned_end` when `highest_used` advances `received_end` beyond locally provisioned keys (`received_end <= issued_end <= provisioned_end.max(received_end)`), whereas SQLite's `pq_transparent_key_pools` schema enforces `CHECK (issued_end <= provisioned_end)`.

### B. Pinned `common @ 7e8cd8ab` Findings (Pre-`common#828` & Pre-`zips#42`)

5. **`address-2` (Found by `proptest!` — 3 BIP 350 Bugs in `ZcashAddress::try_from_encoded`)**
   - `ZcashAddress::try_from_encoded` (used by `Address::decode`) **(a)** rejects all-uppercase Revision 2 `TU1...` strings, **(b)** accepts non-zero Bech32m padding bits, and **(c)** accepts an extra zero 5-bit group (`> 4` leftover bits). By contrast, `zcash_address::unified::pq_lookup::parse` enforces all three correctly.
   - **Live reproducer:** `addresses_and_uivk::address_2_strict_zcash_address_enforces_bip350_case_and_padding`
6. **`address-1`, `address-4`, `address-6/7/8` (Pre-`zips#42`)**
   - Accepts `0x04` in Revision 0 UAs (with Orchard) and in UIVKs/UFVKs (`address-1`).
   - Rejects unknown companion typecode `0x05` beside `0x04` with `InvalidPqCompanion` (`address-4`).
   - Treats UIVK `0x04` as `Ivk::Unknown` without 33-byte framing, 65,536 bound, dedup, or companion checks (`address-6/7/8`).
7. **`transaction-2`, `transaction-7/8`, `transaction-9`, `transaction-10` (Pre-`common#828`)**
   - `pq::pczt::Input::parse` accepts the null outpoint (`transaction-2`).
   - `pq::pczt::Bundle::sign` skips inputs with bogus pre-existing signatures instead of verifying them before signing (`transaction-7/8`).
   - `pq::pczt::{Input,Output}::parse` accepts non-hardened `key_origin` account/index `>= 2^31` (`transaction-9`).
   - `PqOutput::committing_to` accepts a body containing legacy `OP_CHECKSIG` (`0xac`) (`transaction-10`).

### C. Pinned `wallet-libraries @ f662b20c` & `zpq-sha2-160 0.2.0` Findings

8. **`key-4`, `context-2` (Pre-`wallet-libraries#463`)** — `derive_pq_key_material` allows Mainnet derivation under provisional constants (Vizor's own FFI guards refuse Mainnet), and `SeedPqSigner::sign` accepts caller-supplied `ctx` (including Mainnet context on a Regtest signer) and non-32-byte messages.
9. **`budget-1..3, 7..12` (Pre-`wallet-libraries#469`)** — No durable signing-unit budget table, no copy-share cap (`2^17`/`2^24`), no reservation-before-sign commit, no saved-reply cache keyed by `(pk, M)`, and no exit reserve. (`budget-4` idempotent `store_signed_pq_transparent_payment` passes.)
10. **`settlement-1`, `settlement-2` (Pre-`wallet-libraries#470`)** — `blocks` table lacks `parent_hash` linkage, so settlement does not require 1,000 parent-linked scanned blocks. (`settlement-3/4/5` pass.)
11. **`key-5`, `release-1..4, 8..10, 14..15` (Pre-`valargroup/bonsai#23 & #25`)** — `zpq-sha2-160 0.2.0` uses single-pass unchecked signing/keygen, has no pre-release `is_canonical` gate, no key-material integrity record, no keyed-hash-state zeroization, and panics on exhausted search. (Our pure-SHA2 `is_canonical` oracle confirms current honest signatures pass `release-6`/`release-7` and catches all 3 second-counter precursor fixtures in `release-14`.)

---

## 4. `cargo-fuzz` Campaign Summary (`rust/qa/fuzz/bonsai/`)

| Fuzz Target | ZIP Properties Covered | Executions (30s ASan) | Exec/s | Crashes |
|---|---|---:|---:|---:|
| `pq_address_and_uivk` | `address-1..8`, `address-11` | 657,538 | ~21k | 0 |
| `pczt_v3_and_signing_checks` | `transaction-2,3,11`, `device-omission-gate` | 1,639,871 | ~53k | 0 |
| `pq_derivation_and_contexts` | `key-2,3,7`, `transaction-10` | 5,819,972 | ~188k | 0 |
| `pq_pool_state_machine` | `settlement-3,4` | 789,433 | ~25k | 0* |
| **Total** | | **8,906,814** | | **0** |

*\*Initial run surfaced the `PqPoolState::from_parts` vs SQLite `issued_end <= provisioned_end` distinction documented in §3.A.4; after aligning the harness assertion with `pool.rs:170`, 789,433 runs completed with 0 crashes.*

---

## 5. Upstream & Vizor PR Mapping (Checked 2026-12-07)

- **`chainapsis/vizor-wallet` `bonsai` (`#1337`, commit `b8146ae69`):** Upgraded Vizor to `common @ f5805b7c` (`7.0.0-alpha.5`), `wallet-libraries @ 3a4f48cc` (`#491`), and `zpq-blake2-160 0.4.0-rc.1`. Re-running this conformance suite on `bonsai` confirms **40 passed, 0 failed, 16 strict ignored** in default mode and **40 passed, 16 failed** in strict mode (the original 15 gaps plus `key_2_strict_testnet_and_regtest_keys_must_differ` from `wallet-libraries#479`'s two-byte tag; BLAKE2 `zpq-blake2-160 0.4.0-rc.1` still accepts forged second-counter precursor signatures at all 3 layers). None of `#1323`, `#1325`, `#1326`, `#1330`, or `#1337` fix the three Vizor-local findings (`#1338`, `#1339`, `#1340`) or pin Evan Forbes's upstream fixes.
- **Evan Forbes's upstream `zips#45` fuzzing & conformance PRs (open, awaiting merge):**
  - `zakura-core/common`: `#828` (checked PCZT signer), `#833` / `#849` (R2 & BIP 350 rules on `ZcashAddress`), `#834` (UIVK PQ list bounds/order), `#835` & `#848` (Bech32m char length & opaque receivers), `#852` (6 fuzz fixes; `FF-COMMON-06` non-canonical Bonsai signatures blocked on `is_canonical`).
  - `zakura-core/wallet-libraries`: `#463` (signing context & Mainnet refusal & zeroize), `#465` (checked signing route), `#469` (durable signature budget), `#470` (linked 1,000-block settlement), `#489` (6 wallet fuzz fixes including delete/reimport count wipe, deep-reorg settlement, `SeedPqSigner::new` seed length, key origin `< 2^31`), `#490` (51 conformance tests).
- **Roman's upstream protocol updates (`main` / open):** `common#838/#851` & `wallet-libraries#477` switched Bonsai to `zpq-blake2-160 0.3.0` / Bonsai `0.4.0-rc.1`; `wallet-libraries#479/#480/#481` updated derivation tag, context string, and change-to-spent-key (`#482/#483` open). Per `wallet-libraries#490`, `#479`'s two-byte derivation tag conflicts with `valargroup/zips#45` until one draft is chosen.

---

## 6. Formal Omissions & Informative Properties (per ZIP "Format")

- **Omitted (`device-1`..`device-8`, `release-11`..`release-13`):** Vizor `release/v0.0.68-bonsai.0` disables hardware Bonsai accounts and PCZT v3 signing on Keystone and Ledger. Both Rust (`device_boundary_proptest_keystone_and_ledger_refuse_all_pczt_v3_payloads`, `pczt_v3_and_signing_checks` fuzzer) and Flutter (`bonsai_conformance_boundary_test.dart`) enforce these refusal gates.
- **Omitted (`budget-5` shared count, `budget-6` offline allocations):** Single-copy software mobile/desktop wallet without multi-copy shared anchor or offline range allocations.
- **Informative (`settlement-6`):** Header proof-of-work verification against misstated mined heights is informative in `valargroup/zips#45` until decided.
