//! Native custody, storage, authorization and secret signing for Vizor Vault.
//! The online Companion depends on vizor-vault-core without this crate.

// Host fixture binaries use optimized builds. Never expose their software
// authorization helpers in a mobile target, even through feature unification.
#[cfg(all(
    feature = "test-authorization",
    any(target_os = "ios", target_os = "android")
))]
compile_error!("test-authorization is restricted to host fixtures");

/// Resolved feature state for the mobile library's compile-time boundary.
pub const TEST_AUTHORIZATION_ENABLED: bool = cfg!(feature = "test-authorization");

pub mod multi_wallet;
pub mod native_operation;
pub mod native_vault;
pub mod passphrase;

mod derivation;
mod governance;
mod inline_key_slot;
mod signing_member;
mod spend;
mod transparent_inputs;
#[cfg(test)]
mod zeroize_probe;

#[cfg(feature = "test-authorization")]
pub mod signing_round_capacity_fixture;
#[cfg(any(test, feature = "test-authorization"))]
pub mod synthetic_account;

#[cfg(test)]
#[path = "../../test-support/current_account.rs"]
mod current_account;
#[cfg(all(test, any(target_arch = "aarch64", target_arch = "x86_64")))]
#[path = "../../test-support/secret_memory.rs"]
mod secret_memory;

#[cfg(test)]
#[path = "../../test-support/wire_binding_vectors.rs"]
mod wire_binding_vectors;

#[cfg(test)]
pub(crate) use derivation::derive_matching_spending_key;
pub(crate) use derivation::{derive_sapling_dfvk, derive_spending_key};
use orchard::keys::FullViewingKey;
use vizor_vault_core::consensus_parameters::network_parameters as network_params;
use vizor_vault_core::{AccountContext, coin_type};

#[cfg(test)]
#[path = "../../test-support/public_test_contexts.rs"]
mod public_test_contexts;

#[cfg(test)]
mod one_time_tests;

#[cfg(test)]
mod test_support;
