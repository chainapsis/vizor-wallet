//! Vault wraps one HWKS v15 request per independent signing round.
use super::{signing::round_plan::random_id, AccountExport};
use vizor_vault_protocol::{
    logical_manifest::LogicalOperationId,
    signing_round::{
        ShieldedAuthorization, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
    },
    AccountCommitment, NetworkId, RequestFormat, RequestId, SigningRequest,
};
use zcash_client_backend::pq_shielded::ViewingKeys;
use zeroize::Zeroizing;

const INVALID: &str = "Invalid Vault shielded request";

/// Vault always supplies the viewing keys, so the v15 header must bind a sighash.
pub(crate) fn header(body: &[u8]) -> Result<(u32, &[u8; 32]), String> {
    let header = body.first_chunk::<55>().ok_or(INVALID)?;
    if header[22] != 1 {
        return Err(INVALID.into());
    }
    let expiry = u32::from_le_bytes(header[10..14].try_into().unwrap());
    Ok((expiry, header.last_chunk().unwrap()))
}

pub(crate) fn request(
    account: &AccountExport,
    body: Vec<u8>,
) -> Result<SigningRoundRequest, String> {
    let network = account.protocol_network();
    if network != NetworkId::Testnet {
        return Err("Vault shielded approvals require Testnet".into());
    }
    let format = match body.get(..6) {
        Some(b"HWKS\x0f\x01") => RequestFormat::HwksKeySwitch,
        Some(b"HWKS\x0f\x03") => RequestFormat::HwksPqShielded,
        _ => return Err(INVALID.into()),
    };
    let commitment = AccountCommitment::new(*account.commitment());
    let child = SigningRequest::with_format(
        RequestId::new(random_id()),
        network,
        commitment,
        format,
        body,
    )
    .map_err(|_| INVALID)?;
    SigningRoundRequest::new(
        LogicalOperationId::new(random_id()),
        network,
        commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )
    .map_err(|_| INVALID.into())
}

/// Translate the typed authorization into the wallet library's HWKS reply.
/// decode_for_request binds the operation, network, account, digest and format.
/// Only Draft::read_keystone_approval can authorize the retained transaction.
pub(crate) fn reply(
    request: &SigningRoundRequest,
    keys: &ViewingKeys,
    response: &[u8],
) -> Result<Zeroizing<Vec<u8>>, String> {
    const MISMATCH: &str = "Vault response does not match this shielded transfer";
    let response =
        SigningRoundResponse::decode_for_request(response, request, false).map_err(|_| MISMATCH)?;
    let profile = Zeroizing::new(keys.to_bytes());
    // The stored profile ends in secret || public. HWKS v15 puts public first.
    let (secret, public) = profile[96..].split_at(32);
    let (magic, bytes, sighash) = match response.children()[0].authorization().ok_or(MISMATCH)? {
        ShieldedAuthorization::KeySwitch(proof) => {
            let (_, sighash) = header(request.children()[0].request().body())?;
            (b"HWKS\x0f\x02", proof, Some(sighash))
        }
        ShieldedAuthorization::PqShielded(signature) => (b"HWKS\x0f\x04", signature, None),
    };
    let mut reply = Zeroizing::new(Vec::with_capacity(6 + 36 + 64 + 4 + bytes.len()));
    reply.extend_from_slice(magic);
    reply.extend_from_slice(public);
    if let Some(sighash) = sighash {
        reply.extend_from_slice(secret);
        reply.extend_from_slice(sighash);
    }
    reply.extend((bytes.len() as u32).to_le_bytes());
    reply.extend_from_slice(bytes);
    Ok(reply)
}
