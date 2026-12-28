//! Keep proving material in Wallet and bind the round to the exact signing copy.
use super::*;
use crate::wallet::vault::signing::{policy, round_plan::random_id};
use vizor_vault_core::{
    signing_round_verification::{prepare_request, PreparedCustodyFreeRound, SigningRoundLimits},
    spend::ReceiverKind,
};
use vizor_vault_protocol::{
    compute_request_digest,
    logical_manifest::LogicalOperationId,
    signing_round::{SigningRoundRequest, SigningRoundRequestChild},
    RequestDigest, SigningRequest,
};

/// Keep the full parent bound locally even though the peer signs the
/// compact round. Only payment_round constructs this immutable pair.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(in crate::wallet::sync::bonsai) struct BoundRound {
    original: RequestDigest,
    signing: SigningRoundRequest,
}

impl BoundRound {
    pub(in crate::wallet::sync::bonsai) fn signing_request(&self) -> &SigningRoundRequest {
        &self.signing
    }

    pub(super) fn matches_original(&self, parent: &[u8]) -> bool {
        let request = self.signing.children()[0].request();
        compute_request_digest(
            request.request_id,
            request.network,
            request.account_commitment,
            parent,
        )
        .is_ok_and(|digest| digest == self.original)
    }
}

pub(in crate::wallet::sync::bonsai) fn request(
    path: &str,
    db: &WalletDatabase,
    id: AccountUuid,
    account: &keys::VaultSigningAccount,
    pczt: &mut Pczt,
    owned: bool,
) -> Result<BoundRound, String> {
    if owned {
        let key = describe::receiving_key(path, id)?;
        let own = BonsaiReceiver::from_provisioned_key(&bonsai_network(), &key, target(db)?)
            .map_err(|_| "Invalid Vault receiver")?;
        let [output] = pczt.pq_transparent().outputs() else {
            return Err("Expected one Quantum-Safe payment".into());
        };
        if output.txout().commitment() != own.commitment() {
            return Err("Expected the fixed Quantum-Safe receiving key".into());
        }
        let origin = key_origin(db, id, &key)?;
        pczt.update_pq_output(0, |output| output.set_key_origin(&key.public_key, origin))
            .map_err(|_| "Invalid Vault origin")?;
    }
    pczt.finalize_io()
        .map_err(|e| format!("Finalize v7 payment: {e:?}"))?;
    let round = payment_round(account, &pczt.serialize(), None)?;
    let verified = review(account, round.signing_request())?;
    let payment = verified
        .member_reviews()
        .next()
        .and_then(|(_, m)| m.payment())
        .ok_or("Expected a payment")?;
    let pq_outputs = payment
        .outputs
        .iter()
        .filter(|o| o.receiver_kind == ReceiverKind::QuantumSafe)
        .count();
    let expected = if owned {
        pq_outputs == 1
    } else {
        (1..=vizor_vault_protocol::signing_limits::MAX_PQ_OUTPUTS).contains(&pq_outputs)
    };
    if !expected {
        return Err(if owned {
            "Expected one Quantum-Safe payment".into()
        } else {
            "Expected a bounded Quantum-Safe payment".into()
        });
    }
    Ok(round)
}

/// PCZT v3 has no Ironwood redactor. Encode each parsed witness, and the viewing
/// key of each spend Vault signs, in wire order and replace only its Option
/// field. Vault reviews those spends with its own key. Padding is already signed
/// and keeps its random key, which Vault checks. Reparse and require that merging
/// the omitted data back reproduces the exact IO-finalized wallet bytes.
fn signing_copy(parent: &[u8], network: WalletNetwork) -> Result<Vec<u8>, String> {
    let parse = |bytes: &[u8]| {
        Pczt::parse_on_device(bytes, network.network_type()).map_err(|_| "Invalid v7 payment")
    };
    let original = parse(parent)?;
    let Some(bundle) = original
        .ironwood_bundle()
        .map_err(|_| "Invalid Ironwood bundle")?
    else {
        return Ok(parent.to_vec());
    };

    // Never turn a mixed dummy pair into a valid compact shielding request.
    if !original.pq_transparent().inputs().is_empty() {
        let [first, second] = &bundle.actions()[..] else {
            return Err("Invalid Vault shielding action count".into());
        };
        if first.spend().witness().is_some() != second.spend().witness().is_some() {
            return Err("Incomplete Vault shielding witnesses".into());
        }
    }

    let mut copy = Vec::with_capacity(parent.len());
    let mut remaining = parent;
    let mut omit = |field: &[u8]| {
        let start = remaining
            .windows(field.len())
            .position(|bytes| bytes == field)
            .ok_or("Missing Ironwood field")?;
        copy.extend_from_slice(&remaining[..start]);
        copy.push(0);
        remaining = &remaining[start + field.len()..];
        Ok::<_, String>(())
    };
    for action in bundle.actions() {
        let spend = action.spend();
        if let (None, Some(key)) = (spend.spend_auth_sig(), spend.fvk()) {
            let mut field = zeroize::Zeroizing::new([1; 97]);
            field[1..].copy_from_slice(&key.to_bytes());
            omit(&*field)?;
        }
        if let Some(path) = spend.witness() {
            let field = postcard::to_allocvec(&Some((
                path.position(),
                path.auth_path().map(|node| node.to_bytes()),
            )))
            .map_err(|_| "Invalid Ironwood witness")?;
            omit(&field)?;
        }
    }
    copy.extend_from_slice(remaining);
    let compact = parse(&copy)?;
    let stripped = compact
        .ironwood_bundle()
        .map_err(|_| "Invalid Ironwood bundle")?
        .ok_or("Missing Ironwood bundle")?;
    if stripped.actions().len() != bundle.actions().len()
        || stripped.actions().iter().any(|action| {
            let spend = action.spend();
            spend.witness().is_some() || (spend.spend_auth_sig().is_none() && spend.fvk().is_some())
        })
        || compact
            .combine(original)
            .map_err(|_| "Invalid signing copy")?
            .serialize()
            != parent
    {
        return Err("Invalid Ironwood signing copy".into());
    }
    Ok(copy)
}

pub(in crate::wallet::sync::bonsai) fn payment_round(
    account: &keys::VaultSigningAccount,
    parent: &[u8],
    linked: Option<&[u8]>,
) -> Result<BoundRound, String> {
    let network = account.export.protocol_network();
    let copy = signing_copy(parent, account.export.network())?;
    let children = std::iter::once(copy.as_slice())
        .chain(linked)
        .enumerate()
        .map(|(ordinal, bytes)| {
            SigningRequest::new(request_id(), network, account.commitment, bytes.to_vec())
                .map(|request| SigningRoundRequestChild::new(ordinal as u32, request))
        })
        .collect::<Result<Vec<_>, _>>()
        .map_err(error)?;
    let signing = SigningRoundRequest::new(
        LogicalOperationId::new(random_id()),
        network,
        account.commitment,
        children,
    )
    .map_err(error)?;
    let original = compute_request_digest(
        signing.children()[0].request().request_id,
        network,
        account.commitment,
        parent,
    )
    .map_err(error)?;
    Ok(BoundRound { original, signing })
}

pub(in crate::wallet::sync::bonsai) fn review(
    account: &keys::VaultSigningAccount,
    round: &SigningRoundRequest,
) -> Result<PreparedCustodyFreeRound, String> {
    #[cfg(test)]
    tests::PQ_REQUEST_REVIEWS.with(|n| n.set(n.get() + 1));
    let context = account
        .export
        .signing_account_context()
        .map_err(|_| "Invalid Vault account")?;
    let prepared = prepare_request(
        &context,
        policy::round(round).map_err(|_| "Invalid v7 payment")?,
        round.clone(),
        SigningRoundLimits::for_signing_request().map_err(|_| "Invalid Vault limits")?,
    )
    .map_err(|e| format!("Vault refused v7 payment: {e:?}"))?;
    Ok(prepared)
}
