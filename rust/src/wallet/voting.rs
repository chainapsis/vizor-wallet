pub mod db;
pub mod delegation;
pub mod hotkey;
pub mod network;
pub(crate) mod network_clients;
pub mod observability;
pub mod participation;
pub(crate) mod route;
pub mod signer;
pub(crate) mod transport;

#[cfg(test)]
pub(crate) mod test_support;

pub mod snapshot_changes;

/// Preview, PIR warming and signing must agree on receiver boundaries.
pub(crate) fn delegation_policy(
    max_notes: Option<u32>,
) -> Result<zcash_voting::BundlePolicy, zcash_voting::VotingError> {
    let policy = match max_notes {
        Some(n) => zcash_voting::BundlePolicy::from_optional_max_real_notes_per_bundle(Some(n))?,
        None => zcash_voting::recoverable_bundle_policy_v1(),
    };
    Ok(if crate::wallet::network::nu9_voting_enabled() {
        policy.with_separate_receivers()
    } else {
        policy
    })
}

#[cfg(test)]
mod receiver_tests {
    #[test]
    fn receiver_grouping_applies_to_default_and_custom_capacity_on_nu9() {
        use super::delegation_policy;
        use zcash_voting::{
            recoverable_bundle_policy_v1, recoverable_bundle_policy_v2, BundlePolicy,
        };
        assert_eq!(
            delegation_policy(None).unwrap(),
            recoverable_bundle_policy_v1()
        );
        crate::wallet::network::configure_testnet_nu9_activation_height(4_795_153).unwrap();
        if option_env!("VIZOR_NU9_VOTING") == Some("1") {
            assert_eq!(
                delegation_policy(None).unwrap(),
                recoverable_bundle_policy_v2()
            );
            assert_eq!(
                delegation_policy(Some(2)).unwrap(),
                BundlePolicy::new(2).unwrap().with_separate_receivers()
            );
        }
    }
}
