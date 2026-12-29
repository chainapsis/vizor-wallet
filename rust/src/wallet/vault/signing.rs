//! Account-bound round validation and retained-original signature application.
//! These custody-free values grant no proposal, input reservation or submission authority.

use crate::wallet::sync::{self as wallet_pczt, proposal_locks};
use pczt::{
    roles::{
        redactor::Redactor,
        signer::{Signer, SpendAuthSignature},
    },
    Pczt,
};
use sha2::Sha256;
use vizor_vault_protocol::PoolId;
pub(crate) mod governance_context;
pub(crate) mod governance_original;
pub mod policy;
pub mod round_application;
pub mod round_limits;
pub(crate) mod round_plan;
mod sapling;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    AccountUnavailable,
    ProvingParameters,
    UnsupportedProfile,
    MalformedMessage,
    UnsupportedRequest,
    InvalidReview,
    RequestTooLarge,
    OriginalMismatch,
    ResponseBinding,
    SignatureSet,
    InvalidSignature,
    Finalization,
}

impl std::fmt::Display for Error {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(match self {
            Self::AccountUnavailable => "Vault signing account is unavailable",
            Self::ProvingParameters => "Verified Sapling proving parameters are required",
            Self::UnsupportedProfile => "Vault transaction profile is unsupported",
            Self::UnsupportedRequest => "Update Vizor to read this QR.",
            Self::MalformedMessage => "Vault signing message is invalid",
            Self::InvalidReview => "Vault transaction review could not be verified",
            Self::RequestTooLarge => {
                "This transaction is too large for Vizor Vault to sign at once."
            }
            Self::OriginalMismatch => "Vault request does not match its original transaction",
            Self::ResponseBinding => "Vault response does not match its request and review",
            Self::SignatureSet => "Vault response signature locations are invalid",
            Self::InvalidSignature => "Vault transaction signature is invalid",
            Self::Finalization => "Vault transaction could not be finalized",
        })
    }
}

impl std::error::Error for Error {}

/// The compact signer view of a payment: [`compact_signer_view`] without the
/// ZIP 32 key path of each shielded spend. Vault matches those spends by the
/// account's viewing key and never reads the path, which takes 48 bytes in
/// each. Transparent key derivations stay, because Vault derives from them.
/// Governance requests keep every path: Vault refuses one without it.
pub(crate) fn payment_signer_view(original: Pczt) -> Result<Vec<u8>, Error> {
    let clear = |mut bundle: pczt::roles::redactor::orchard::OrchardRedactor<'_>| {
        bundle.redact_actions(|mut action| action.clear_spend_zip32_derivation());
    };
    compact_signer_view(
        Redactor::new(original)
            .redact_orchard_with(clear)
            .redact_ironwood_with(clear)
            .redact_sapling_with(|mut bundle| {
                bundle.redact_spends(|mut spend| spend.clear_zip32_derivation());
            })
            .finish(),
    )
}

pub(crate) fn compact_signer_view(original: Pczt) -> Result<Vec<u8>, Error> {
    use zcash_client_backend::data_api::wallet::{redact_pczt_for_signer, SignerView};
    let view = redact_pczt_for_signer(&original, SignerView::Compact);
    // At IO finalization only padding already has a signature. Vault verifies
    // those spends with their random keys and derives every other key locally,
    // including the one-time keys identified by the per-spend hints.
    let clear = |source: &pczt::orchard::Bundle,
                 mut bundle: pczt::roles::redactor::orchard::OrchardRedactor<'_>| {
        for (index, action) in source.actions().iter().enumerate() {
            if action.spend().spend_auth_sig().is_none() {
                bundle.redact_action(index, |mut action| action.clear_spend_fvk());
            }
        }
    };
    let view = Redactor::new(view)
        .redact_orchard_with(|bundle| clear(original.orchard(), bundle))
        .redact_ironwood_with(|bundle| clear(original.ironwood(), bundle))
        .redact_global_with(|mut global| {
            global.redact_proprietary(proposal_locks::OWNER_KEY);
        })
        .finish();
    // The protocol reservation is checked by location. Outside metadata grants
    // no authority; the known wallet-private owner annotation was stripped above.
    let reserved = vizor_vault_protocol::reserved_pczt_prefix();
    if view
        .global()
        .proprietary()
        .keys()
        .any(|key| key.starts_with(reserved))
        || view.transparent().inputs().iter().any(|input| {
            input
                .proprietary()
                .keys()
                .any(|key| key.starts_with(reserved))
        })
        || view.transparent().outputs().iter().any(|output| {
            output
                .proprietary()
                .keys()
                .any(|key| key.starts_with(reserved))
        })
        || view.sapling().spends().iter().any(|spend| {
            spend
                .proprietary()
                .keys()
                .any(|key| key.starts_with(reserved))
        })
        || view.sapling().outputs().iter().any(|output| {
            output
                .proprietary()
                .keys()
                .any(|key| key.starts_with(reserved))
        })
        || view.orchard().actions().iter().any(|action| {
            action
                .spend()
                .proprietary()
                .keys()
                .any(|key| key.starts_with(reserved))
                || action
                    .output()
                    .proprietary()
                    .keys()
                    .any(|key| key.starts_with(reserved))
        })
    {
        return Err(Error::UnsupportedProfile);
    }
    crate::wallet::one_time_ivk::signing::validate_compact(&view)
        .map_err(|_| Error::UnsupportedProfile)?;
    view.serialize().map_err(|_| Error::UnsupportedProfile)
}

fn effect(bytes: &[u8]) -> Result<[u8; 32], Error> {
    wallet_pczt::txid_from_io_finalized_pczt(bytes)
        .map(|id| *id.as_ref())
        .map_err(|_| Error::OriginalMismatch)
}
