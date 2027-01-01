use secrecy::SecretVec;
use zcash_voting::VotingError;
use zeroize::Zeroizing;

use crate::wallet::{keys, voting::network::voting_network};

fn invalid_input(message: impl Into<String>) -> VotingError {
    VotingError::InvalidInput {
        message: message.into(),
    }
}

pub(super) use crate::wallet::voting::delegation_policy as bundle_policy;

/// Derive a wallet seed from a BIP-39 mnemonic while zeroizing mnemonic bytes.
pub(super) fn seed_from_mnemonic(mnemonic: String) -> Result<SecretVec<u8>, VotingError> {
    let mnemonic = Zeroizing::new(mnemonic.into_bytes());
    keys::mnemonic_bytes_to_seed(mnemonic.as_slice()).map_err(invalid_input)
}

/// Parse local delegation inputs that do not require lightwalletd network I/O.
pub(super) fn delegation_static_inputs(
    network: &str,
    max_real_notes_per_bundle: Option<u32>,
) -> Result<(zcash_voting::Network, zcash_voting::BundlePolicy), VotingError> {
    let wallet_network = keys::parse_network(network).map_err(invalid_input)?;
    let voting_network = voting_network(wallet_network);
    let bundle_policy = bundle_policy(max_real_notes_per_bundle)?;
    Ok((voting_network, bundle_policy))
}
