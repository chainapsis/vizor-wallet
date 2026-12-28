//! Additional dependency rules for coin-funded version 7 members.
use super::*;
use crate::spend::{AddressKind, ReceiverKind};
use crate::transparent_inputs::TransparentInputScope;

pub(super) fn check(
    members: &[OrderedValidatedMember<'_>],
    edges: &[EdgeCoordinate],
) -> Result<(), SigningRoundPrepareError> {
    use SigningRoundPrepareError::Graph;
    let mut seen = Vec::new();
    for member in members {
        let r = member.validated.review();
        for i in &r.quantum_safe_inputs {
            let point = (i.prevout_txid, i.prevout_index);
            if seen.contains(&point)
                || members
                    .iter()
                    .any(|m| *m.validated.effect_hash() == i.prevout_txid)
            {
                return Err(Graph);
            }
            seen.push(point);
        }
    }
    for member in members {
        let r = member.validated.review();
        for i in &r.transparent_inputs {
            if seen.contains(&(i.prevout_txid, i.prevout_index))
                || members.iter().any(|m| {
                    *m.validated.effect_hash() == i.prevout_txid
                        && m.validated.review().outputs.iter().any(|o| {
                            o.receiver_kind == ReceiverKind::QuantumSafe
                                && o.action_index == i.prevout_index
                        })
                })
            {
                return Err(Graph);
            }
        }
        if !member.validated.is_v7() {
            continue;
        }
        let facts = member.validated.verified_facts();
        if !r.quantum_safe_inputs.is_empty() {
            for output in facts.transparent_outputs() {
                let edge = edges.iter().find(|e| {
                    e.parent_ordinal == member.ordinal
                        && e.parent_pool == PoolId::Transparent as u8
                        && e.parent_output_index == output.action_index
                });
                let TransparentOutputClassification::VerifiedChange {
                    scope: TransparentInputScope::Ephemeral,
                    child_index,
                    pubkey,
                } = output.classification
                else {
                    if edge.is_some() {
                        return Err(Graph);
                    }
                    continue;
                };
                let edge = edge.ok_or(Graph)?;
                let child = members
                    .iter()
                    .find(|m| m.ordinal == edge.child_ordinal)
                    .ok_or(Graph)?;
                let b = child.validated.review();
                let [input] = b.transparent_inputs.as_slice() else {
                    return Err(Graph);
                };
                if !child.validated.is_v7()
                    || b.outputs.len() != 1
                    || b.outputs[0].address_kind != AddressKind::Tex
                    || b.expiry_height != r.expiry_height
                    || input.scope != TransparentInputScope::Ephemeral
                    || input.child_index != child_index
                    || input.pubkey != pubkey
                    || output.action_index != 0
                    || facts.transparent_outputs().len() != 1
                    || !facts.shielded_outputs().is_empty()
                    || r.outputs.len() >= vault_protocol::signing_limits::MAX_PQ_OUTPUTS
                    || r.outputs
                        .iter()
                        .skip(1)
                        .any(|o| o.role != OutputRole::ClaimedOwnPayment)
                {
                    return Err(Graph);
                }
            }
        } else if !r.transparent_inputs.is_empty() {
            let tex = r.outputs.iter().any(|o| o.address_kind == AddressKind::Tex);
            let mut incoming = edges.iter().filter(|e| e.child_ordinal == member.ordinal);
            if tex {
                let edge = incoming.next().ok_or(Graph)?;
                if !members.iter().any(|m| {
                    m.ordinal == edge.parent_ordinal
                        && !m.validated.review().quantum_safe_inputs.is_empty()
                }) {
                    return Err(Graph);
                }
            }
            if incoming.next().is_some() || edges.iter().any(|e| e.parent_ordinal == member.ordinal)
            {
                return Err(Graph);
            }
        }
    }
    Ok(())
}
