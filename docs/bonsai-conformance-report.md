# Vizor Bonsai Conformance & Fuzzing Report (`bonsai` post-#1337)

Executable conformance & fuzzing audit of `chainapsis/vizor-wallet` on branch `bonsai` (base `b8146ae69`, post-PR `#1337`) against the draft Post-Quantum Transparent Wallet ZIP (`valargroup/zips#45`, `zips/draft-valargroup-post-quantum-transparent-wallet.md`).

---

## 1. Evidence Record (per ZIP "Test interfaces -> Evidence record")

| Field | Value |
|---|---|
| **Wallet repo / base branch / commit** | `chainapsis/vizor-wallet` · `bonsai` (`b8146ae69`, post-`#1337`) |
| **Test branch / worktree** | `feat/bonsai-conformance-fuzz` |
| **Specification target** | `valargroup/zips#45` (`evan/pq-wallet-zip`, head `93a9d924f403f8e1aeb56189f300718c351e8a5e`) |
| **Signature construction** | Bonsai (`zpq-blake2-160`), fixed digit sum (`WOTS_DIGIT_SUM = 232`), Regular profile (`KeyMode::Regular`) |
| **Pinned crypto crate** | `zpq-blake2-160 = 0.4.0-rc.1` (crates.io) |
| **Pinned SDK crates** | `zakura-core/common @ f5805b7c` (`7.0.0-alpha.5`) · `zakura-core/wallet-libraries @ 3a4f48cc` (`#491`) |
| **Rust toolchains** | Stable `rustc 1.98.1` (`proptest 1.6.0`) · Nightly `rustc 1.101.0-nightly` (`cargo-fuzz 0.13.2`, `libfuzzer-sys 0.4.13`, ASan) |
| **Flutter toolchain** | `3.47.8` (FVM) |
| **Default Rust conformance suite** | **38 passed, 0 failed, 23 strict behavioural gaps ignored** (`8.17s`) |
| **Strict audit Rust suite (`bonsai-conformance-strict`)** | **38 passed, 23 failed, 0 ignored** (`8.25s`) — all 23 single-property behavioural reproducers fail cleanly |
| **Existing Vizor Bonsai baseline tests (`bonsai::tests`)** | **26 passed, 0 failed** (`5.09s`) |
| **Fuzz harness replay unit test (`bonsai::fuzz::tests`)** | **1 passed, 0 failed** (`0.01s`) |
| **Flutter/Dart boundary suite** | **8 passed, 0 failed** (`<1s`, 0 analyzer issues; includes 50 randomized `QuantumSafeOperationLifecycle` trials + software positive control) |
| **Coverage-guided fuzzing (`rust/qa/fuzz/bonsai/`)** | **1,255,426 total ASan-instrumented runs** across 4 targets (10s each, structure-aware decoder v2) · **0 crashes** |

---

## 2. How to Run Every Suite (Zakura Stack Pattern)

```bash
# 1. Default CI-safe Rust property test suite (all passing properties + negative controls)
cargo test --manifest-path rust/Cargo.toml --lib --features bonsai-regtest bonsai::conformance_tests

# 2. Strict ZIP conformance audit (runs all 23 single-property behavioural gap reproducers)
cargo test --manifest-path rust/Cargo.toml --lib --features "bonsai-regtest bonsai-conformance-strict" bonsai::conformance_tests

# 3. Fuzz replay unit smoke test (verifies structure-aware paths execute)
cargo test --manifest-path rust/Cargo.toml --lib --features bonsai-fuzz bonsai::fuzz::tests

# 4. Coverage-guided libFuzzer campaigns (Zakura qa/fuzz pattern; requires nightly + cargo-fuzz 0.13.2)
cd rust/qa/fuzz/bonsai
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_address_and_uivk -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pczt_v3_and_signing_checks -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_derivation_and_contexts -- -max_total_time=60 -rss_limit_mb=4096
ASAN_OPTIONS=detect_leaks=0 cargo +nightly fuzz run --fuzz-dir . pq_pool_state_machine -- -max_total_time=60 -rss_limit_mb=4096

# 5. Flutter/Dart boundary tests
flutter test test/features/quantum_safe/bonsai_conformance_boundary_test.dart
```

---

## 3. Concrete Findings & Conformance Gaps on `bonsai` (`b8146ae69`)

### A. Vizor-Local Findings (Fixable Directly in `vizor-wallet`)

1. **`transaction-5` (Defence-in-Depth — Split/Hostile Labelled Change Bypass; fixed in PR `#1338`)**
   - **Where:** `rust/src/wallet/sync/bonsai/signing_checks.rs:56`
   - **Threat model:** The PCZT checked here is Vizor's own in-memory envelope (`Request.envelope`), so this is a defence-in-depth / signer-boundary check rather than an untrusted-host attack in the current software-only build.
   - **Bug:** `signing_checks::change` checks `pczt.pq_transparent().outputs().iter().any(...)`, so a split-change PCZT carrying the genuine change output *plus* a second attacker-owned output labelled with a `key_origin` passes `.any(...)`. Additionally, `signing_checks::change` checks commitment/index only and does not independently verify the change output's zatoshi value or reject unexpected `key_origin` labels when `change_index == None`.
   - **Live reproducer:** `transactions_and_pczt::transaction_5_strict_vizor_signing_checks_must_reject_split_hostile_labelled_change`

2. **`address-11` (Medium — Unknown PQ Scheme `0x7f` Dropped by Router; fixed in PR `#1339`)**
   - **Where:** `rust/src/wallet/sync/bonsai.rs:251`
   - **Bug:** `bonsai::is_receiver` checks `a.pq_transparent().is_some_and(|(s, _)| s == PqScheme::Bonsai)`, preventing Vizor from routing a format-0 `0x04` receiver with an unknown scheme byte (`0x7f`) verbatim as required by ZIP `address-3` / `address-11`.
   - **Live reproducer:** `addresses_and_uivk::address_11_strict_vizor_routes_unknown_scheme_pq_receiver_verbatim`

3. **`address-2` (Low — `bonsai::is_receiver` Inherits Non-Canonical Bech32m Padding Acceptance)**
   - **Where:** `rust/src/wallet/sync/bonsai.rs:251` (via `zcash_keys::address::Address::decode`)
   - **Bug:** Because `bonsai::is_receiver` delegates to `Address::decode` / `ZcashAddress::try_from_encoded`, it accepts non-zero Bech32m padding bits and extra zero 5-bit groups on Regtest.
   - **Live reproducer:** `addresses_and_uivk::address_2_strict_vizor_is_receiver_rejects_noncanonical_bech32m_padding`

4. **`Window` SHOULD — Reused-Receiver Warning Suppressed Across FFI (fixed in PR `#1340`)**
   - **Where:** `rust/src/wallet/keys/bonsai.rs:47`
   - **Gap:** `IssuedReceiver::Fresh(a) | IssuedReceiver::Reused(a) => Ok(Some(a))` discards whether the receiver was reused, so Flutter cannot warn the user when the window is full and a receiver is reused. *(Not covered by a separate strict test in this PR; fixed with full FFI + UI tests in PR `#1340`.)*

### B. Pinned `common @ f5805b7c` Findings (Pre-`common#828` & Pre-`zips#42`)

5. **`address-2` (3 BIP 350 Bugs in `ZcashAddress::try_from_encoded`)**
   - `ZcashAddress::try_from_encoded` (used by `Address::decode`) **(a)** rejects all-uppercase Revision 2 `TU1...` strings, **(b)** accepts non-zero Bech32m padding bits, and **(c)** accepts an extra zero 5-bit group (`> 4` leftover bits). By contrast, `zcash_address::unified::pq_lookup::parse` enforces all three.
   - **Live reproducers:** `address_2_strict_zcash_address_accepts_uppercase_r2_tu`, `address_2_strict_zcash_address_rejects_nonzero_bech32m_padding`, `address_2_strict_zcash_address_rejects_extra_zero_group`.
6. **`address-1`, `address-4`, `address-6`, `address-7`, `address-8` (Pre-`zips#42`)**
   - Accepts `0x04` in Revision 0 UAs (with Orchard), Revision 0 UIVKs, and UFVKs (`address_1_strict_rejects_pq_item_in_r0_ua`, `address_1_strict_rejects_pq_item_in_r0_uivk`, `address_1_strict_rejects_pq_item_in_ufvk`).
   - Rejects unknown companion typecode `0x05` beside `0x04` with `InvalidPqCompanion` (`address_4_strict_ignores_unknown_typecode_0x05_beside_pq_receiver`).
   - Treats Revision 2 UIVK (`uvi`) typecode `0x04` as `Ivk::Unknown` without empty/33-byte framing, P2PKH companion rejection, or duplicate-entry rejection (`address_6_strict_*`, `address_7_strict_*`, `address_8_strict_*`, each guarded by an R2 `uvi` positive control).
7. **`transaction-2`, `transaction-7/8`, `transaction-9`, `transaction-10` (Pre-`common#828`)**
   - `pq::pczt::Input::parse` accepts the null outpoint (`transaction_2_strict_pq_pczt_parser_refuses_null_outpoint`).
   - `pq::pczt::Bundle::sign` skips inputs with bogus pre-existing signatures instead of verifying them before signing (`transaction_7_8_strict_invalid_existing_sig_stops_signing_other_inputs_with_zero_calls`).
   - `pq::pczt::Output::parse` accepts non-hardened `key_origin` account or index `>= 2^31` (`transaction_9_strict_pczt_parser_refuses_non_hardened_account`, `transaction_9_strict_pczt_parser_refuses_non_hardened_index`).
   - `PqOutput::committing_to` accepts a body containing legacy `OP_CHECKSIG` (`0xac`) (`transaction_10_strict_pq_output_committing_to_refuses_legacy_opcode_body`).

### C. Pinned `wallet-libraries @ 3a4f48cc` & `zpq-blake2-160 0.4.0-rc.1` Findings

8. **`key-2` (Spec Conflict — `wallet-libraries#479` vs `valargroup/zips#45`)** — `wallet-libraries#479` uses a 2-byte derivation tag `[scheme, profile]` without a network byte, so Testnet and Regtest derive identical keys (`key_2_strict_testnet_and_regtest_keys_must_differ`).
9. **`key-4`, `context-2` (Pre-`wallet-libraries#463`)** — `derive_pq_key_material` allows Mainnet derivation under provisional constants (`key_4_strict_sdk_provisional_derivation_must_refuse_mainnet`; Vizor's own FFI guards refuse Mainnet), and `SeedPqSigner::sign` accepts caller-supplied Mainnet `ctx` on a Regtest signer (`context_2_strict_regtest_signer_must_refuse_mainnet_ctx`) and non-32-byte messages (`context_2_strict_signer_must_refuse_non_32_byte_message`).
10. **`settlement-1` (Pre-`wallet-libraries#470`)** — Settlement checks `tip - mined >= 1000` without verifying 1,000 parent-linked scanned descendant blocks. While depth `999` correctly remains unsettled (`settlement_1_payment_at_999_blocks_depth_does_not_settle`), reporting a server tip 1,000 blocks ahead with zero scanned descendant blocks settles key 0 (`settlement_1_strict_unscanned_tip_1000_blocks_ahead_must_not_settle_payment`).
11. **SDK `PqPoolState::from_parts` vs SQLite `CHECK` Asymmetry (Found by `libFuzzer`)** — `zakura/pq-keys/src/pool.rs:174-178` permits `issued_end > provisioned_end` when `highest_used` advances `received_end` beyond locally provisioned keys (`received_end <= issued_end <= provisioned_end.max(received_end)`), whereas SQLite's `pq_transparent_key_pools` schema enforces `CHECK (issued_end <= provisioned_end)`.

### D. Unimplemented Upstream APIs (Tracked Gaps — Not Yet Testable Behaviourally)

These ZIP sections cannot be tested via behavioural reproducers until the corresponding upstream crates add the APIs:

- **`budget-1..3, 7..12` (Pre-`wallet-libraries#469`):** Neither Vizor nor `wallet-libraries @ 3a4f48cc` implements a durable per-key signing-unit budget counter, copy-share cap (`2^17` / `2^24`), reservation-before-sign commit, saved-reply cache keyed by `(pk, M)`, or exit reserve. (`budget-4` idempotent `store_signed_pq_transparent_payment` and end-to-end `bonsai::execute` signing/broadcast/tamper rejection are tested.)
- **`key-5`, `release-1..4, 8..10, 15` (Pre-`valargroup/bonsai#23 & #25`):** `zpq-blake2-160 0.4.0-rc.1` exposes single-pass signing/keygen without double computation, pre-release `is_canonical` gating, key-material integrity records, or fault-injection hooks. Our independent BLAKE2 oracle verifies that current honest signatures satisfy `release-6`/`release-7` (smallest qualifying counter at layers 0, 1, 2) and demonstrates in `release-14` that while the ordinary stateless verifier (`zpq_blake2_160::verify`) accepts any qualifying counter by spec design, a signer-side canonical rescan catches second-counter precursors at all 3 layers.

---

## 4. `cargo-fuzz` Campaign Summary (`rust/qa/fuzz/bonsai/`)

Structure-aware decoder v2 targets (`pq_address_and_uivk`, `pczt_v3_and_signing_checks`, `pq_derivation_and_contexts`) and state-machine target (`pq_pool_state_machine`), freshly executed for 10s each with ASan on HEAD:

| Fuzz Target | ZIP Properties Covered | Executions (10s ASan) | Coverage / Features | Crashes |
|---|---|---:|---|---:|
| `pq_address_and_uivk` (v2) | `address-2`, `address-3`, `address-4`, `address-11` | 5,107 | `cov: 2714, ft: 4636` | 0 |
| `pczt_v3_and_signing_checks` (v2) | `transaction-3`, `transaction-11`, `device-omission-gate` | 116,556 | valid v3 parse + fee + combine + mutations | 0 |
| `pq_derivation_and_contexts` (v2) | `key-2`, `key-3`, `key-7`, `transaction-10` | 889,936 | `cov: 339, ft: 465` | 0 |
| `pq_pool_state_machine` (v1) | `settlement-3`, `settlement-4` | 243,827 | full window / reorg / `from_parts` | 0 |
| **Total** | | **1,255,426** | | **0** |

---

## 5. Upstream & Vizor PR Mapping (Checked 2026-12-07)

- **`chainapsis/vizor-wallet` `bonsai` (`#1337`, commit `b8146ae69`):** Upgraded Vizor to `common @ f5805b7c` (`7.0.0-alpha.5`), `wallet-libraries @ 3a4f48cc` (`#491`), and `zpq-blake2-160 0.4.0-rc.1`. None of `#1323`, `#1325`, `#1326`, `#1330`, or `#1337` fix the three Vizor-local findings (`#1338`, `#1339`, `#1340`) or pin Evan Forbes's upstream conformance PRs.
- **Evan Forbes's upstream `zips#45` fuzzing & conformance PRs (open, awaiting merge):**
  - `zakura-core/common`: `#828` (checked PCZT signer), `#833` / `#849` (R2 & BIP 350 rules on `ZcashAddress`), `#834` (UIVK PQ list bounds/order), `#835` & `#848` (Bech32m char length & opaque receivers), `#852` (6 fuzz fixes; `FF-COMMON-06` non-canonical Bonsai signatures blocked on `is_canonical`).
  - `zakura-core/wallet-libraries`: `#463` (signing context & Mainnet refusal & zeroize), `#465` (checked signing route), `#469` (durable signature budget), `#470` (linked 1,000-block settlement), `#489` (6 wallet fuzz fixes including delete/reimport count wipe, deep-reorg settlement, `SeedPqSigner::new` seed length, key origin `< 2^31`), `#490` (51 conformance tests).
- **Roman's upstream protocol updates (`main` / open):** `common#838/#851` & `wallet-libraries#477` switched Bonsai to `zpq-blake2-160 0.3.0` / Bonsai `0.4.0-rc.1`; `wallet-libraries#479/#480/#481` updated derivation tag, context string, and change-to-spent-key (`#482/#483` open). Per `wallet-libraries#490`, `#479`'s two-byte derivation tag conflicts with `valargroup/zips#45` until one draft is chosen.

---

## 6. Formal Omissions, Scope Limits & Informative Properties

- **Omitted (`device-1`..`device-8`, `release-11`..`release-13`):** Vizor disables hardware Bonsai accounts and PCZT v3 signing on Keystone and Ledger. Both Rust (`device_boundary_real_valid_pczt_v3_rejected_by_all_hardware_entrypoints`, `device_boundary_proptest_*`, `pczt_v3_and_signing_checks` fuzzer) and Flutter (`bonsai_conformance_boundary_test.dart`) enforce these refusal gates.
- **Omitted (`budget-5` shared count, `budget-6` offline allocations):** Single-copy software mobile/desktop wallet without multi-copy shared anchor or offline range allocations.
- **Scope limits:** Durable signing-budget counting (`budget-1..3,7..12`) and checked-release fault injection (`release-1..4,8..10,15`) await upstream `wallet-libraries#469` and `valargroup/bonsai#23/#25`. Full cross-pool Ironwood/legacy tamper matrices and deep-reorg settlement tests (`settlement-2`) are tracked for follow-up once those upstream APIs land.
- **Informative (`settlement-6`):** Header proof-of-work verification against misstated mined heights is informative in `valargroup/zips#45` until decided.
