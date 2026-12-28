//! Verified public coin facts for a version 7 round member.
use super::*;
use crate::spend::{QuantumSafeInput, ReceiverKind};
use crate::transparent_inputs::{
    ReviewedTransparentInput, ReviewedTransparentOutput, TransparentInputScope,
    TransparentOutputClassification,
};
use transparent::keys::TransparentKeyScope;
use vizor_vault_protocol::ActionSignature;

pub(crate) struct Coins {
    pub value: u64,
    pub claims: Vec<PqOwnKeyClaim>,
    pub pq: Vec<QuantumSafeInput>,
    pub ordinary: Vec<ReviewedTransparentInput>,
    pub outputs: Vec<CoinOutput>,
    pub facts: Vec<ReviewedTransparentOutput>,
    pub tex: bool,
    pub unusual: bool,
}

fn scope(key: &transparent_key::Key) -> Result<TransparentInputScope, PqError> {
    match key.scope {
        TransparentKeyScope::EXTERNAL => Ok(TransparentInputScope::External),
        TransparentKeyScope::INTERNAL => Ok(TransparentInputScope::Internal),
        TransparentKeyScope::EPHEMERAL => Ok(TransparentInputScope::Ephemeral),
        _ => Err(PqError::KeyOrigin),
    }
}

fn tex_child(account: &PqAccount, pczt: &Pczt) -> Result<Spent, PqError> {
    let [key] = move_in::keys(account, pczt)?
        .try_into()
        .map_err(|_| PqError::InputCount)?;
    let [output] = pczt.transparent().outputs().as_slice() else {
        return Err(PqError::Unsupported);
    };
    if key.scope != TransparentKeyScope::EPHEMERAL {
        return Err(PqError::ReviewChanged);
    }
    let Some(TransparentAddress::PublicKeyHash(hash)) =
        TransparentAddress::from_script_pubkey(output.script_pubkey())
    else {
        return Err(PqError::Unsupported);
    };
    let address = ZcashAddress::from_tex(account.params().network_type(), hash).encode();
    if output.user_address().as_ref() != Some(&address)
        || TransparentAddress::PublicKeyHash(hash).script() != *output.script_pubkey()
    {
        return Err(PqError::ReviewChanged);
    }
    Ok(Spent {
        input_value: pczt.transparent().inputs()[0].value().into_u64(),
        claims: vec![],
        outputs: vec![CoinOutput {
            kind: PqOutputKind::Transparent,
            address,
            value: output.value().into_u64(),
            claimed_own_key: false,
            unusual_index: false,
        }],
        signing: Signing::MoveIn(vec![move_in::tex_input(key, pczt)?]),
    })
}

pub(crate) fn review(bytes: &[u8], account: &PqAccount, pczt: &mut Pczt) -> Result<Coins, PqError> {
    let tex =
        pczt.pq_transparent().inputs().is_empty() && pczt.pq_transparent().outputs().is_empty();
    let spent = if !pczt.pq_transparent().inputs().is_empty() {
        let pre = preflight::pczt(bytes, account.params().network_type().coin_type())?;
        checked_coins(account, pczt, pre.ironwood.as_ref())?
    } else if tex {
        tex_child(account, pczt)?
    } else {
        move_in::checked_inputs(account, pczt)?
    };
    if spent.outputs.iter().any(|o| o.value == 0) {
        return Err(PqError::Amounts);
    }
    let mut pq = Vec::new();
    let mut ordinary = Vec::new();
    match &spent.signing {
        Signing::PqCoins(coins) => {
            for (i, (input, coin)) in pczt.pq_transparent().inputs().iter().zip(coins).enumerate() {
                pq.push(QuantumSafeInput {
                    receiver_kind: ReceiverKind::QuantumSafe,
                    action_index: i as u32,
                    prevout_txid: *input.prevout_txid().as_ref(),
                    prevout_index: input.prevout_index(),
                    value_zat: input.coin().value().into_u64(),
                    commitment: *input.coin().commitment(),
                    key_index: coin.key.index.index(),
                    digest: coin.message.digest,
                });
            }
        }
        Signing::MoveIn(keys) => {
            if keys.len() != pczt.transparent().inputs().len() {
                return Err(PqError::InputCount);
            }
            for (i, (input, k)) in pczt.transparent().inputs().iter().zip(keys).enumerate() {
                ordinary.push(ReviewedTransparentInput {
                    action_index: i as u32,
                    prevout_txid: *input.prevout_txid().as_ref(),
                    prevout_index: *input.prevout_index(),
                    value_zat: input.value().into_u64(),
                    pubkey: k.key.public_key.serialize(),
                    scope: scope(&k.key)?,
                    child_index: k.key.child.index(),
                    sighash_type: transparent::sighash::SIGHASH_ALL,
                    sighash: k.digest(),
                });
            }
        }
    }
    let mut facts = Vec::new();
    for (i, output) in pczt.transparent().outputs().iter().enumerate() {
        let script = Script::from(output.script_pubkey());
        let classification = if !output.bip32_derivation().is_empty() {
            let key = transparent_key::prove(account, output.bip32_derivation(), &script)?;
            let pubkey = key.public_key.serialize();
            let child_index = key.child.index();
            match scope(&key)? {
                TransparentInputScope::External => TransparentOutputClassification::OwnedExternal {
                    pubkey,
                    child_index,
                },
                scope => TransparentOutputClassification::VerifiedChange {
                    pubkey,
                    scope,
                    child_index,
                },
            }
        } else if !ordinary.is_empty() && !tex {
            let index = pczt
                .transparent()
                .inputs()
                .iter()
                .position(|input| Script::from(input.script_pubkey()) == script)
                .ok_or(PqError::NotOwned)?;
            let key = &ordinary[index];
            TransparentOutputClassification::VerifiedChange {
                pubkey: key.pubkey,
                scope: key.scope,
                child_index: key.child_index,
            }
        } else {
            TransparentOutputClassification::External
        };
        facts.push(ReviewedTransparentOutput {
            action_index: i as u32,
            value_zat: output.value().into_u64(),
            script_pubkey: script.0.0,
            classification,
        });
    }
    let claims = spent
        .claims
        .iter()
        .map(|c| PqOwnKeyClaim {
            index: c.key.index.index(),
            commitment: c.commitment,
        })
        .collect();
    Ok(Coins {
        value: spent.input_value,
        pq,
        ordinary,
        claims,
        unusual: spent.outputs.iter().any(|o| o.unusual_index),
        outputs: spent.outputs,
        facts,
        tex,
    })
}

pub(crate) fn verify(
    pczt: &mut Pczt,
    rows: &[QuantumSafeInput],
    signatures: &[ActionSignature],
) -> Result<(), PqError> {
    let messages = signing_messages(pczt)?;
    if messages.len() != rows.len() || rows.len() != signatures.len() {
        return Err(PqError::InputCount);
    }
    for (index, ((row, message), sig)) in rows.iter().zip(messages).zip(signatures).enumerate() {
        let input = pczt
            .pq_transparent()
            .inputs()
            .get(index)
            .ok_or(PqError::InputCount)?;
        if row.action_index as usize != index
            || row.receiver_kind != ReceiverKind::QuantumSafe
            || row.prevout_txid != *input.prevout_txid().as_ref()
            || row.prevout_index != input.prevout_index()
            || row.value_zat != input.coin().value().into_u64()
            || message.digest != row.digest
            || commitment(&message.public_key)? != row.commitment
            || sig.action_index != row.action_index
        {
            return Err(PqError::ReviewChanged);
        }
        verify_signature_result(&message, &sig.signature)?;
    }
    Ok(())
}

/// Sign only the verified coin inputs of a retained v7 payment. The native owner
/// must first authorize the complete round and prove all members' claims.
pub fn sign_coin_member(
    member: crate::spend::ValidatedSpend,
    approval: crate::signing_round_verification::ApprovedPaymentMember,
    seed: &[u8],
) -> Result<Vec<ActionSignature>, PqError> {
    sign_member(member, approval, seed, None)
}

impl ProvenPqOwnKeys<'_> {
    pub fn sign_coin_member(
        &self,
        member: crate::spend::ValidatedSpend,
        approval: crate::signing_round_verification::ApprovedPaymentMember,
    ) -> Result<Vec<ActionSignature>, PqError> {
        sign_member(member, approval, self.seed, Some(self))
    }
}

fn sign_member(
    member: crate::spend::ValidatedSpend,
    approval: crate::signing_round_verification::ApprovedPaymentMember,
    seed: &[u8],
    proven: Option<&ProvenPqOwnKeys<'_>>,
) -> Result<Vec<ActionSignature>, PqError> {
    if member.review_hash() != &approval.0 {
        return Err(PqError::ReviewChanged);
    }
    let mut member = member
        .revalidate_exact()
        .map_err(|_| PqError::ReviewChanged)?;
    if !member.is_v7() {
        return Err(PqError::Unsupported);
    }
    let ctx = member.account_context();
    let account = PqAccount {
        network: ctx.network(),
        account_index: ctx.account_index(),
        commitment: ctx.account_commitment(),
        transparent_account: ctx.transparent_account_pubkey(),
        orchard_viewing_key: ctx.orchard_fvk_bytes(),
        seed_fingerprint: member
            .transparent_context()
            .ok_or(PqError::WrongAccount)?
            .seed_fingerprint(),
    };
    let params = account.params();
    let crate::spend::RevalidatedTransaction::V7(mut pczt) = member
        .take_revalidated_transaction()
        .map_err(|_| PqError::ReviewChanged)?
    else {
        return Err(PqError::Unsupported);
    };
    let review = member.review();
    let claims = member.pq_own_key_claims();
    if let Some(proven) = proven {
        if proven.account != account {
            return Err(PqError::WrongAccount);
        }
        if !claims.iter().all(|claim| proven.claims.contains(claim)) {
            return Err(PqError::NotOwned);
        }
    } else {
        prove_own_keys(seed, &account, claims)?;
    }
    if !review.quantum_safe_inputs.is_empty() {
        let rows = &review.quantum_safe_inputs;
        let messages = signing_messages(&mut pczt)?;
        if messages.len() != rows.len() {
            return Err(PqError::ReviewChanged);
        }
        let mut coins = Vec::with_capacity(rows.len());
        for ((message, input), row) in messages
            .into_iter()
            .zip(pczt.pq_transparent().inputs())
            .zip(rows)
        {
            if row.digest != message.digest
                || row.value_zat != input.coin().value().into_u64()
                || row.commitment != commitment(&message.public_key)?
            {
                return Err(PqError::ReviewChanged);
            }
            let key = keys::origin(
                params.network_type(),
                account.account_index,
                PqKeyIndex::new(row.key_index).ok_or(PqError::KeyOrigin)?,
            );
            coins.push(PqCoin { key, message });
        }
        return sign_pq_coins(&SecretVec::new(seed.to_vec()), params, &coins);
    }
    if review.transparent_inputs.is_empty() {
        return Err(PqError::Unsupported);
    }
    let spent = if pczt.pq_transparent().outputs().is_empty() {
        tex_child(&account, &pczt)?
    } else {
        move_in::checked_inputs(&account, &pczt)?
    };
    let Signing::MoveIn(inputs) = spent.signing else {
        return Err(PqError::Unsupported);
    };
    if inputs
        .iter()
        .map(move_in::Input::digest)
        .ne(review.transparent_inputs.iter().map(|i| i.sighash))
    {
        return Err(PqError::ReviewChanged);
    }
    move_in::sign(seed, &account, &inputs)
}
