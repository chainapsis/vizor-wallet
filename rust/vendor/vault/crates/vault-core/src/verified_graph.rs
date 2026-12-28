//! Derives dependencies from verified facts in one independent request.
use crate::{
    ReviewNetwork,
    spend::{OutputRole, ValidatedSpend},
    transparent_inputs::{
        ReviewedTransparentInput, ReviewedTransparentOutput, TransparentDependency,
    },
};
use vault_protocol::{
    NetworkId, PoolId, signing_limits::MAX_INTERMEDIATES, signing_round::SigningRoundRequest,
};
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct OutputCoordinate {
    pub(crate) ordinal: u32,
    pub(crate) pool: u8,
    pub(crate) action_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedShieldedInput {
    pub(crate) ordinal: u32,
    pub(crate) pool: PoolId,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) recipient: [u8; 43],
    pub(crate) nullifier: [u8; 32],
    pub(crate) note_commitment: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedShieldedOutput {
    pub(crate) ordinal: u32,
    pub(crate) pool: PoolId,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) receiver: Option<[u8; 43]>,
    pub(crate) role: Option<OutputRole>,
    pub(crate) note_commitment: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedTransparentInput {
    pub(crate) ordinal: u32,
    pub(crate) fact: ReviewedTransparentInput,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct RetainedTransparentOutput {
    pub(crate) ordinal: u32,
    pub(crate) parent_effect_hash: [u8; 32],
    pub(crate) fact: ReviewedTransparentOutput,
}

/// Verified facts for the current request only; no retained prefix or authority.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct VerifiedGraphFacts {
    pub(crate) shielded_inputs: Vec<RetainedShieldedInput>,
    pub(crate) shielded_outputs: Vec<RetainedShieldedOutput>,
    pub(crate) transparent_inputs: Vec<RetainedTransparentInput>,
    pub(crate) transparent_outputs: Vec<RetainedTransparentOutput>,
    pub(crate) consumed_outputs: Vec<OutputCoordinate>,
}

#[derive(Clone, Copy)]
pub(crate) struct OrderedValidatedMember<'a> {
    pub(crate) ordinal: u32,
    pub(crate) validated: &'a ValidatedSpend,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct EdgeCoordinate {
    pub(crate) parent_ordinal: u32,
    pub(crate) parent_pool: u8,
    pub(crate) parent_output_index: u32,
    pub(crate) child_ordinal: u32,
    pub(crate) child_pool: u8,
    pub(crate) child_input_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum GraphCheckError {
    MemberCount,
    MemberOrder,
    MemberIdentity,
    MemberNetwork,
    MemberAccount,
    DuplicateInput,
    AmbiguousDependency,
    BackwardDependency,
    InvalidDependencyFacts,
    DuplicateConsumption,
    GrowthOverflow,
}

pub(crate) fn check_verified_request(
    request: &SigningRoundRequest,
    members: &[OrderedValidatedMember<'_>],
    max_facts: usize,
) -> Result<(VerifiedGraphFacts, Vec<EdgeCoordinate>), GraphCheckError> {
    if members.len() != request.children().len() {
        return Err(GraphCheckError::MemberCount);
    }
    let mut graph = VerifiedGraphFacts {
        shielded_inputs: Vec::new(),
        shielded_outputs: Vec::new(),
        transparent_inputs: Vec::new(),
        transparent_outputs: Vec::new(),
        consumed_outputs: Vec::new(),
    };
    let counts = members.iter().try_fold([0usize; 4], |mut sum, member| {
        let facts = member.validated.verified_facts();
        let values = [
            facts.shielded_inputs().len(),
            facts.shielded_outputs().len(),
            facts.transparent_inputs().len(),
            facts.transparent_outputs().len(),
        ];
        for (sum, value) in sum.iter_mut().zip(values) {
            *sum = sum
                .checked_add(value)
                .ok_or(GraphCheckError::GrowthOverflow)?;
        }
        Ok::<_, GraphCheckError>(sum)
    })?;
    if counts
        .iter()
        .try_fold(0usize, |sum, value| sum.checked_add(*value))
        .is_none_or(|sum| sum > max_facts)
    {
        return Err(GraphCheckError::GrowthOverflow);
    }
    graph
        .shielded_inputs
        .try_reserve_exact(counts[0])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .shielded_outputs
        .try_reserve_exact(counts[1])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .transparent_inputs
        .try_reserve_exact(counts[2])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .transparent_outputs
        .try_reserve_exact(counts[3])
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    graph
        .consumed_outputs
        .try_reserve_exact(
            counts[0]
                .checked_add(counts[2])
                .ok_or(GraphCheckError::GrowthOverflow)?,
        )
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for (ordinal, (member, child)) in members.iter().zip(request.children()).enumerate() {
        if member.ordinal as usize != ordinal || child.ordinal() as usize != ordinal {
            return Err(GraphCheckError::MemberOrder);
        }
        if *member.validated.request_id() != child.request().request_id
            || *member.validated.request_digest() != child.request().request_digest
        {
            return Err(GraphCheckError::MemberIdentity);
        }
        if review_network(member.validated.review().network) != Some(request.network()) {
            return Err(GraphCheckError::MemberNetwork);
        }
        if member.validated.account_commitment() != request.account_commitment() {
            return Err(GraphCheckError::MemberAccount);
        }
        append_member(&mut graph, member.ordinal, member.validated)?;
    }
    validate_unique_inputs(&graph)?;
    let edges = actual_edges_for_request(&graph, members.len() as u32)?;
    for edge in &edges {
        let coordinate = OutputCoordinate {
            ordinal: edge.parent_ordinal,
            pool: edge.parent_pool,
            action_index: edge.parent_output_index,
        };
        if graph.consumed_outputs.contains(&coordinate) {
            return Err(GraphCheckError::DuplicateConsumption);
        }
        graph.consumed_outputs.push(coordinate);
    }
    Ok((graph, edges))
}
fn review_network(network: ReviewNetwork) -> Option<NetworkId> {
    match network {
        ReviewNetwork::Mainnet => Some(NetworkId::Mainnet),
        ReviewNetwork::Testnet => Some(NetworkId::Testnet),
    }
}
fn append_member(
    next: &mut VerifiedGraphFacts,
    ordinal: u32,
    validated: &ValidatedSpend,
) -> Result<(), GraphCheckError> {
    let facts = validated.verified_facts();
    for input in facts.shielded_inputs() {
        next.shielded_inputs.push(RetainedShieldedInput {
            ordinal,
            pool: input.pool().into(),
            action_index: input.action_index(),
            value_zat: input.value_zat(),
            recipient: *input.recipient(),
            nullifier: *input.nullifier(),
            note_commitment: *input.note_commitment(),
        });
    }
    for output in facts.shielded_outputs() {
        next.shielded_outputs.push(RetainedShieldedOutput {
            ordinal,
            pool: output.pool().into(),
            action_index: output.action_index(),
            value_zat: output.value_zat(),
            receiver: output.receiver().copied(),
            role: output.role(),
            note_commitment: *output.note_commitment(),
        });
    }
    next.transparent_inputs.extend(
        facts
            .transparent_inputs()
            .iter()
            .cloned()
            .map(|fact| RetainedTransparentInput { ordinal, fact }),
    );
    for output in facts.transparent_outputs() {
        let mut script_pubkey = Vec::new();
        script_pubkey
            .try_reserve_exact(output.script_pubkey.len())
            .map_err(|_| GraphCheckError::GrowthOverflow)?;
        script_pubkey.extend_from_slice(&output.script_pubkey);
        next.transparent_outputs.push(RetainedTransparentOutput {
            ordinal,
            parent_effect_hash: *facts.effect_hash(),
            fact: ReviewedTransparentOutput {
                action_index: output.action_index,
                value_zat: output.value_zat,
                script_pubkey,
                classification: output.classification.clone(),
            },
        });
    }
    Ok(())
}

fn validate_unique_inputs(facts: &VerifiedGraphFacts) -> Result<(), GraphCheckError> {
    let mut nullifiers = Vec::new();
    nullifiers
        .try_reserve_exact(facts.shielded_inputs.len())
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for input in &facts.shielded_inputs {
        let key = (input.pool as u8, input.nullifier);
        if nullifiers.contains(&key) {
            return Err(GraphCheckError::DuplicateInput);
        }
        nullifiers.push(key);
    }
    let mut outpoints = Vec::new();
    outpoints
        .try_reserve_exact(facts.transparent_inputs.len())
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for input in &facts.transparent_inputs {
        let key = (input.fact.prevout_txid, input.fact.prevout_index);
        if outpoints.contains(&key) {
            return Err(GraphCheckError::DuplicateInput);
        }
        outpoints.push(key);
    }
    Ok(())
}

fn push_verified_edge(
    edges: &mut Vec<EdgeCoordinate>,
    edge: EdgeCoordinate,
) -> Result<(), GraphCheckError> {
    if edges.contains(&edge) {
        return Err(GraphCheckError::AmbiguousDependency);
    }
    // Each matched edge contributes one intermediate to the shared round review.
    if edges.len() >= MAX_INTERMEDIATES {
        return Err(GraphCheckError::GrowthOverflow);
    }
    edges.push(edge);
    Ok(())
}

fn actual_edges_for_request(
    facts: &VerifiedGraphFacts,
    member_count: u32,
) -> Result<Vec<EdgeCoordinate>, GraphCheckError> {
    let current_inputs = facts
        .shielded_inputs
        .iter()
        .filter(|input| input.ordinal < member_count)
        .count()
        .checked_add(
            facts
                .transparent_inputs
                .iter()
                .filter(|input| input.ordinal < member_count)
                .count(),
        )
        .ok_or(GraphCheckError::GrowthOverflow)?;
    let mut edges = Vec::new();
    edges
        .try_reserve_exact(current_inputs.min(MAX_INTERMEDIATES))
        .map_err(|_| GraphCheckError::GrowthOverflow)?;
    for input in facts
        .shielded_inputs
        .iter()
        .filter(|input| input.ordinal < member_count)
    {
        let mut candidate = None;
        for output in facts.shielded_outputs.iter().filter(|output| {
            output.pool == input.pool && output.note_commitment == input.note_commitment
        }) {
            if output.ordinal >= input.ordinal {
                return Err(GraphCheckError::BackwardDependency);
            }
            if candidate.is_some() {
                return Err(GraphCheckError::AmbiguousDependency);
            }
            candidate = Some(output);
        }
        if let Some(output) = candidate {
            if output.value_zat == 0
                || output.value_zat != input.value_zat
                || output.receiver != Some(input.recipient)
                || !matches!(
                    output.role,
                    Some(OutputRole::OwnedExternalPayment | OutputRole::OwnedInternal)
                )
            {
                return Err(GraphCheckError::InvalidDependencyFacts);
            }
            let edge = EdgeCoordinate {
                parent_ordinal: output.ordinal,
                parent_pool: output.pool as u8,
                parent_output_index: output.action_index,
                child_ordinal: input.ordinal,
                child_pool: input.pool as u8,
                child_input_index: input.action_index,
            };
            if facts.consumed_outputs.contains(&OutputCoordinate {
                ordinal: output.ordinal,
                pool: output.pool as u8,
                action_index: output.action_index,
            }) {
                return Err(GraphCheckError::DuplicateConsumption);
            }
            push_verified_edge(&mut edges, edge)?;
        }
    }

    for input in facts
        .transparent_inputs
        .iter()
        .filter(|input| input.ordinal < member_count)
    {
        let mut candidate = None;
        for output in facts.transparent_outputs.iter().filter(|output| {
            output.parent_effect_hash == input.fact.prevout_txid
                && output.fact.action_index == input.fact.prevout_index
        }) {
            if output.ordinal >= input.ordinal {
                return Err(GraphCheckError::BackwardDependency);
            }
            if candidate.is_some() {
                return Err(GraphCheckError::AmbiguousDependency);
            }
            candidate = Some(output);
        }
        if let Some(output) = candidate {
            let parent = TransparentDependency {
                effect_hash: output.parent_effect_hash,
                index: output.fact.action_index,
                value_zat: output.fact.value_zat,
                script_pubkey: &output.fact.script_pubkey,
            };
            if !parent.spent_by(
                input.fact.prevout_txid,
                input.fact.prevout_index,
                input.fact.value_zat,
                &input.fact.pubkey,
            ) {
                return Err(GraphCheckError::InvalidDependencyFacts);
            }
            let coordinate = OutputCoordinate {
                ordinal: output.ordinal,
                pool: PoolId::Transparent as u8,
                action_index: output.fact.action_index,
            };
            if facts.consumed_outputs.contains(&coordinate) {
                return Err(GraphCheckError::DuplicateConsumption);
            }
            let edge = EdgeCoordinate {
                parent_ordinal: output.ordinal,
                parent_pool: PoolId::Transparent as u8,
                parent_output_index: output.fact.action_index,
                child_ordinal: input.ordinal,
                child_pool: PoolId::Transparent as u8,
                child_input_index: input.fact.action_index,
            };
            push_verified_edge(&mut edges, edge)?;
        }
    }

    // A later output matching any earlier required input is a backwards
    // relation within the independently verified request.
    for output in facts
        .shielded_outputs
        .iter()
        .filter(|output| output.ordinal < member_count)
    {
        if facts.shielded_inputs.iter().any(|input| {
            input.ordinal < output.ordinal
                && input.pool == output.pool
                && input.note_commitment == output.note_commitment
        }) {
            return Err(GraphCheckError::BackwardDependency);
        }
    }
    for output in facts
        .transparent_outputs
        .iter()
        .filter(|output| output.ordinal < member_count)
    {
        if facts.transparent_inputs.iter().any(|input| {
            input.ordinal < output.ordinal
                && input.fact.prevout_txid == output.parent_effect_hash
                && input.fact.prevout_index == output.fact.action_index
        }) {
            return Err(GraphCheckError::BackwardDependency);
        }
    }
    edges.sort_unstable();
    Ok(edges)
}

#[cfg(test)]
mod tests;
