//! ZIP conformance property tests and model-based fuzzing harness for Vizor's
//! Bonsai PQ transparent wallet implementation (`bonsai` branch, post-#1337:
//! `common @ f5805b7c`, `wallet-libraries @ 3a4f48cc`, `zpq-blake2-160 0.4.0-rc.1`).
//!
//! Specification target: `valargroup/zips#45`
//! (`zips/draft-valargroup-post-quantum-transparent-wallet.md`).
//!
//! Test modes:
//! - Default (`cargo test --lib --features bonsai-regtest bonsai::conformance_tests`):
//!   runs all currently passing conformance properties + negative controls.
//! - Strict audit (`cargo test --lib --features "bonsai-regtest bonsai-conformance-strict" bonsai::conformance_tests`):
//!   also executes behavioural reproducers for known Vizor-layer and pinned-SDK
//!   conformance gaps (one property per test so gaps are tracked independently).

pub(super) mod addresses_and_uivk;
pub(super) mod keys_and_contexts;
pub(super) mod oracle;
pub(super) mod release_and_faults;
pub(super) mod state_machine_budget_and_settlement;
pub(super) mod transactions_and_pczt;
