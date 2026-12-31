mod account;
pub(crate) mod hwks;
mod qr;
pub mod qr_transport;
pub(crate) mod session;

pub use account::{AccountExport, AdmittedAccountExport, Error};
pub use qr::{AccountQrDecoder, ScanStatus};

#[cfg(test)]
mod nu8_tests;
pub mod signing;
#[cfg(test)]
pub(crate) mod support_matrix;
#[cfg(test)]
mod tests;
pub(crate) mod voting;

#[cfg(test)]
pub(crate) fn synthetic_signer() -> vizor_vault_store::native_vault::VaultMaterial {
    synthetic_signer_for(vizor_vault_protocol::NetworkId::Testnet)
}

#[cfg(test)]
fn synthetic_signer_for(
    network: vizor_vault_protocol::NetworkId,
) -> vizor_vault_store::native_vault::VaultMaterial {
    // Published zero-entropy BIP39 vector used by Vault's fixtures.
    let mut words = [0u16; 24];
    words[23] = 102;
    vizor_vault_store::native_vault::VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap()
}

#[cfg(test)]
pub(crate) fn synthetic_account_qr(
    network: vizor_vault_protocol::NetworkId,
    with_keys: bool,
) -> Vec<u8> {
    let signer = synthetic_signer_for(network);
    let identity = signer.process_viewing_identity().unwrap();
    let keys = with_keys.then(|| signer.pq_account_keys(None, &identity).unwrap());
    let export = identity.account_export().unwrap().with_pq_keys(keys);
    let mut bytes = vizor_vault_protocol::Message::AccountExport(export)
        .encode_zeroizing()
        .unwrap();
    std::mem::take(&mut *bytes)
}

#[cfg(test)]
pub(crate) fn sign_host_request(bytes: &[u8]) -> Vec<u8> {
    sign_host_request_for(bytes, vizor_vault_protocol::NetworkId::Testnet)
}

#[cfg(test)]
pub(crate) fn sign_host_request_for(
    bytes: &[u8],
    network: vizor_vault_protocol::NetworkId,
) -> Vec<u8> {
    use vizor_vault_core::signing_round_verification::SigningRoundLimits;
    let request = vizor_vault_protocol::signing_round::SigningRoundRequest::decode(bytes).unwrap();
    assert_eq!(request.encode().unwrap(), bytes);
    let policy = signing::policy::round(&request).unwrap();
    assert_eq!(policy.network, network);
    let signer = synthetic_signer_for(network);
    let identity = signer.process_viewing_identity().unwrap();
    let prepare = || {
        identity
            .prepare_signing_request(
                policy,
                request.clone(),
                SigningRoundLimits::for_signing_request().unwrap(),
            )
            .unwrap()
    };
    let prepared = prepare();
    let binding = prepared.review().binding();
    let operation = if prepared.requires_one_time_address_verification() {
        // The pinned Vault disables live one-time signing. Check that boundary
        // before exercising the SDK's synthetic-only signature round trip.
        use vizor_vault_store::native_operation::SigningRoundApprovalError;
        assert!(matches!(
            prepare().approve(binding),
            Err(SigningRoundApprovalError::OneTimeAddressVerificationDisabled)
        ));
        prepared.approve_one_time_fixture(binding).unwrap()
    } else {
        prepared.approve(binding).unwrap()
    };
    let lease = *operation.lease_bytes();
    signer
        .finish_signing_round_authorized(operation, &lease, &identity)
        .unwrap()
        .canonical_response()
        .to_vec()
}
