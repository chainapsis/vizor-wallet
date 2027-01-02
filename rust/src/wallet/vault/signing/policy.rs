//! Select one closed era from the retained request, never from the current tip.
//! The SDK still validates expiry, snapshot height and every member against it.

use vizor_vault_core::{
    spend::{CompactSignerView, SpendPolicy, SpendShape},
    SupportedConsensusBranch,
};
use vizor_vault_protocol::{signing_round::SigningRoundRequest, NetworkId, SigningRequest};

pub fn branch(
    request: &SigningRequest,
) -> Result<SupportedConsensusBranch, vizor_vault_core::Error> {
    let branch = vizor_vault_core::TransactionBranch::from_pczt(
        request.pczt(),
        vizor_vault_core::MAX_PCZT_BYTES,
    )?;
    match branch.rules() {
        SupportedConsensusBranch::Nu9 => Err(vizor_vault_core::Error::UnsupportedConsensusBranch),
        rules => Ok(rules),
    }
}

pub fn spend(request: &SigningRequest) -> Result<SpendPolicy, vizor_vault_core::Error> {
    Ok(SpendPolicy::provisional_exact(
        request.network,
        branch(request)?,
    ))
}

pub fn round(request: &SigningRoundRequest) -> Result<SpendPolicy, vizor_vault_core::Error> {
    let first = request
        .children()
        .first()
        .ok_or(vizor_vault_core::Error::UnsupportedConsensusBranch)?;
    Ok(SpendPolicy::provisional_exact(
        request.network(),
        branch(first.request())?,
    ))
}

/// Whether Vault would sign one payment of this shape and compact signer view
/// as the only member of a signing request. Every limit is Vault's own: its
/// spend policy for the era and the request's member, signature and byte
/// budgets ([`CompactSignerView::fit_one_request`]).
pub(crate) fn admits_one_payment(
    network: NetworkId,
    branch: SupportedConsensusBranch,
    shape: SpendShape,
    view: CompactSignerView,
) -> bool {
    CompactSignerView::fit_one_request(
        &SpendPolicy::provisional_exact(network, branch),
        &[(shape, view)],
    )
}
