// The PIR transport's nested async types exceed the default layout query depth.
#![recursion_limit = "256"]

pub mod api;
pub mod ffi;
mod frb_generated;
mod log_redaction;
pub mod migration_preparation;
pub mod network_privacy;
mod tor_update_relay;
pub mod wallet;

#[cfg(feature = "bonsai-fuzz")]
pub mod bonsai_fuzz {
    pub fn replay_pq_address_and_uivk(data: &[u8]) {
        crate::wallet::sync::bonsai::fuzz::replay_pq_address_and_uivk(data);
    }

    pub fn replay_pczt_v3_and_signing_checks(data: &[u8]) {
        crate::wallet::sync::bonsai::fuzz::replay_pczt_v3_and_signing_checks(data);
    }

    pub fn replay_pq_derivation_and_contexts(data: &[u8]) {
        crate::wallet::sync::bonsai::fuzz::replay_pq_derivation_and_contexts(data);
    }

    pub fn replay_pq_pool_state_machine(data: &[u8]) {
        crate::wallet::sync::bonsai::fuzz::replay_pq_pool_state_machine(data);
    }
}
