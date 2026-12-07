//! ZIP conformance property tests and model-based fuzzing harness for Vizor's
//! Bonsai PQ transparent wallet implementation (`release/v0.0.68-bonsai.0`).
//!
//! Specification target: `valargroup/zips#45`
//! (`zips/draft-valargroup-post-quantum-transparent-wallet.md`).
//!
//! Test modes:
//! - Default (`cargo test --lib --features bonsai-regtest bonsai::conformance_tests`):
//!   runs all currently passing conformance properties + every negative control.
//! - Strict audit (`cargo test --lib --features "bonsai-regtest bonsai-conformance-strict" bonsai::conformance_tests`):
//!   also executes tests for known conformance gaps on `v0.0.68-bonsai.0`, surfacing
//!   live reproducers for both Vizor-layer and pinned-SDK gaps.

pub(super) mod addresses_and_uivk;
pub(super) mod keys_and_contexts;
pub(super) mod oracle;
pub(super) mod release_and_faults;
pub(super) mod state_machine_budget_and_settlement;
pub(super) mod transactions_and_pczt;
