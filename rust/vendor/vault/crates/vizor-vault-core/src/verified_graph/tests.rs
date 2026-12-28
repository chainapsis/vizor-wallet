use super::*;
use crate::transparent_inputs::TransparentOutputClassification;
fn empty_prefix() -> VerifiedGraphFacts {
    VerifiedGraphFacts {
        shielded_inputs: vec![],
        shielded_outputs: vec![],
        transparent_inputs: vec![],
        transparent_outputs: vec![],
        consumed_outputs: vec![],
    }
}
fn shielded_input(ordinal: u32, pool: PoolId, action: u32, cmx: u8) -> RetainedShieldedInput {
    RetainedShieldedInput {
        ordinal,
        pool,
        action_index: action,
        value_zat: 10,
        recipient: [cmx; 43],
        nullifier: [action as u8 + 1; 32],
        note_commitment: [cmx; 32],
    }
}
fn shielded_output(ordinal: u32, pool: PoolId, action: u32, cmx: u8) -> RetainedShieldedOutput {
    RetainedShieldedOutput {
        ordinal,
        pool,
        action_index: action,
        value_zat: 10,
        receiver: Some([cmx; 43]),
        role: Some(OutputRole::OwnedInternal),
        note_commitment: [cmx; 32],
    }
}
#[test]
fn intermediate_limit_counts_matched_edges_across_pools_only() {
    let mut facts = empty_prefix();
    for index in 0..65u8 {
        let pool = if index < 32 {
            PoolId::Orchard
        } else {
            PoolId::Ironwood
        };
        let parent = u32::from(index >= 32);
        let action = u32::from(if parent == 0 { index } else { index - 32 });
        facts
            .shielded_inputs
            .push(shielded_input(parent + 2, pool, action, index));
        facts
            .shielded_outputs
            .push(shielded_output(parent, pool, action, index));
    }
    validate_unique_inputs(&facts).unwrap();
    assert_eq!(
        actual_edges_for_request(&facts, 4),
        Err(GraphCheckError::GrowthOverflow)
    );

    // The remaining inputs are still present but have no in-request parent.
    for count in [64, 63, 0] {
        facts.shielded_outputs.truncate(count);
        assert_eq!(actual_edges_for_request(&facts, 4).unwrap().len(), count);
    }
}

#[test]
fn child_traversal_does_not_depend_on_input_traversal_order() {
    let mut facts = empty_prefix();
    facts.shielded_outputs.extend([
        shielded_output(0, PoolId::Orchard, 5, 1),
        shielded_output(1, PoolId::Ironwood, 1, 2),
    ]);
    facts.shielded_inputs.extend([
        shielded_input(2, PoolId::Ironwood, 9, 2),
        shielded_input(2, PoolId::Orchard, 3, 1),
    ]);
    let edges = actual_edges_for_request(&facts, 3).unwrap();
    assert_eq!(edges.len(), 2);
    assert_eq!(edges.first().unwrap().parent_ordinal, 0);
}
#[test]
fn zero_padding_ambiguity_and_backwards_relations_fail_closed() {
    let round = 2;
    let mut zero = empty_prefix();
    zero.shielded_outputs
        .push(shielded_output(0, PoolId::Orchard, 0, 1));
    zero.shielded_outputs[0].value_zat = 0;
    zero.shielded_outputs[0].receiver = None;
    zero.shielded_outputs[0].role = None;
    zero.shielded_inputs
        .push(shielded_input(1, PoolId::Orchard, 0, 1));
    assert_eq!(
        actual_edges_for_request(&zero, round),
        Err(GraphCheckError::InvalidDependencyFacts)
    );

    let mut ambiguous = zero.clone();
    ambiguous.shielded_outputs.clear();
    ambiguous.shielded_outputs.extend([
        shielded_output(0, PoolId::Orchard, 0, 1),
        shielded_output(0, PoolId::Orchard, 1, 1),
    ]);
    assert_eq!(
        actual_edges_for_request(&ambiguous, round),
        Err(GraphCheckError::AmbiguousDependency)
    );

    let mut backwards = empty_prefix();
    backwards
        .shielded_inputs
        .push(shielded_input(0, PoolId::Orchard, 0, 1));
    backwards
        .shielded_outputs
        .push(shielded_output(1, PoolId::Orchard, 0, 1));
    assert_eq!(
        actual_edges_for_request(&backwards, round),
        Err(GraphCheckError::BackwardDependency)
    );
}
#[test]
fn duplicate_nullifier_is_rejected_across_members() {
    let mut facts = empty_prefix();
    facts.shielded_inputs.extend([
        shielded_input(0, PoolId::Ironwood, 0, 1),
        shielded_input(1, PoolId::Ironwood, 0, 2),
    ]);
    facts.shielded_inputs[1].nullifier = facts.shielded_inputs[0].nullifier;
    assert_eq!(
        validate_unique_inputs(&facts),
        Err(GraphCheckError::DuplicateInput)
    );
}
#[test]
fn transparent_dependency_matches_value_owner_script_and_outpoint() {
    use zcash_script::script::Evaluable;

    let pubkey = secp256k1::PublicKey::from_secret_key(
        &secp256k1::SecretKey::from_secret_bytes([3; 32]).unwrap(),
    )
    .serialize();
    let script = transparent::address::TransparentAddress::from_pubkey(
        &secp256k1::PublicKey::from_slice(&pubkey).unwrap(),
    )
    .script()
    .to_bytes();
    let mut facts = empty_prefix();
    facts.transparent_outputs.push(RetainedTransparentOutput {
        ordinal: 0,
        parent_effect_hash: [4; 32],
        fact: ReviewedTransparentOutput {
            action_index: 2,
            value_zat: 50,
            script_pubkey: script,
            classification: TransparentOutputClassification::VerifiedChange {
                pubkey,
                scope: crate::transparent_inputs::TransparentInputScope::Ephemeral,
                child_index: 7,
            },
        },
    });
    facts.transparent_inputs.push(RetainedTransparentInput {
        ordinal: 1,
        fact: ReviewedTransparentInput {
            action_index: 5,
            prevout_txid: [4; 32],
            prevout_index: 2,
            value_zat: 50,
            pubkey,
            scope: crate::transparent_inputs::TransparentInputScope::Ephemeral,
            child_index: 7,
            sighash_type: 1,
            sighash: [6; 32],
        },
    });
    let edges = actual_edges_for_request(&facts, 2).unwrap();
    assert_eq!(
        edges,
        vec![EdgeCoordinate {
            parent_ordinal: 0,
            parent_pool: PoolId::Transparent as u8,
            parent_output_index: 2,
            child_ordinal: 1,
            child_pool: PoolId::Transparent as u8,
            child_input_index: 5,
        }]
    );
    facts.transparent_outputs[0].fact.value_zat = 0;
    assert_eq!(
        actual_edges_for_request(&facts, 2),
        Err(GraphCheckError::InvalidDependencyFacts)
    );
}
