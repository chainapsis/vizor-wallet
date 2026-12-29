//! The demo chain's proof checks. The node shares one app with the wallet here, so it checks
//! JoinSplits with the wallet's own key, which keeps nothing in memory that a real wallet
//! wouldn't have.

use key_switch::{
    circuits::{Circuits, Statement},
    tx::{JoinSplit, OrchardSpend, Transaction, H32},
};
use orchard::{
    circuit::{
        ironwood_joinsplit::{BonsaiJoinSplitKey, JoinSplitInstance},
        KeyCommitment, KeySwitchAuthKey, KeySwitchOrchardInstance, KeySwitchOrchardKey,
        KeySwitchValidityKey, RecoveryAnchor,
    },
    note::{ExtractedNoteCommitment, Nullifier},
    Proof,
};

/// The keys that a node checks a key switch with, beside the one that the wallet holds. It
/// needs the one for old Orchard notes even if the key switch spends none.
pub struct KeySwitchKeys {
    auth: KeySwitchAuthKey,
    orchard: KeySwitchOrchardKey,
}

impl KeySwitchKeys {
    /// Compiles both.
    pub fn new(circuits: &Circuits) -> Result<Self, String> {
        Ok(Self {
            auth: circuits.compile(Statement::Authorization, KeySwitchAuthKey::new)?,
            orchard: circuits.compile(Statement::Orchard, KeySwitchOrchardKey::new)?,
        })
    }
}

/// Whether `authorization` and the proofs of `tx` prove a key switch to `commitment`:
/// one check over all of its JoinSplits and its spends of old Orchard notes.
pub fn key_switch(
    circuits: &Circuits,
    keys: &KeySwitchKeys,
    tx: &Transaction,
    commitment: &[u8; 64],
    authorization: &[u8],
) -> bool {
    let sighash = tx.sighash();
    let instances: Option<Vec<_>> = (tx.joinsplits.iter())
        .map(|joinsplit| instance(joinsplit, tx.anchor.0, sighash))
        .collect();
    let recoveries: Option<Vec<_>> = (tx.orchard.iter())
        .flat_map(|bundle| bundle.spends.iter().map(|spend| (spend, bundle.anchor.0)))
        .map(|(spend, anchor)| orchard_instance(spend, anchor, sighash))
        .collect();
    let (Some(instances), Some(recoveries)) = (instances, recoveries) else {
        return false;
    };
    let proofs: Vec<_> = tx.proofs.iter().cloned().map(Proof::new).collect();
    let orchard_proofs = tx.orchard.iter().flat_map(|bundle| &bundle.proofs);
    let orchard_proofs: Vec<_> = orchard_proofs.cloned().map(Proof::new).collect();
    let verify = |key: &KeySwitchValidityKey| {
        key.verify(
            &keys.auth,
            &keys.orchard,
            &KeyCommitment::from_bytes(*commitment),
            authorization,
            &instances.iter().zip(&proofs).collect::<Vec<_>>(),
            &recoveries.iter().zip(&orchard_proofs).collect::<Vec<_>>(),
        )
    };
    circuits
        .with_key(Statement::Validity, KeySwitchValidityKey::new, verify)
        .is_ok_and(|(verifies, _)| verifies)
}

/// Whether `proof` proves the payment `joinsplit`, whose first input has position
/// `first_input` among those of the payment's JoinSplits. A real node's smaller key, a
/// `BonsaiJoinSplitVerifier`, is faster, but building one here would add to the wallet's
/// memory.
pub fn payment(
    circuits: &Circuits,
    joinsplit: &JoinSplit,
    anchor: [u8; 32],
    sighash: [u8; 32],
    first_input: u16,
    proof: &[u8],
) -> bool {
    let proof = Proof::new(proof.to_vec());
    let verified = match joinsplit.nullifiers.len() {
        2 => circuits.with_key(
            Statement::Two,
            BonsaiJoinSplitKey::new,
            |key: &BonsaiJoinSplitKey<2>| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verify(&instance, first_input, &proof))
            },
        ),
        5 => circuits.with_key(
            Statement::Five,
            BonsaiJoinSplitKey::new,
            |key: &BonsaiJoinSplitKey<5>| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verify(&instance, first_input, &proof))
            },
        ),
        _ => return false,
    };
    verified.is_ok_and(|(verifies, _)| verifies)
}

/// The public inputs of `joinsplit`, or `None` if it has another size or a value that
/// isn't canonical.
fn instance<const N: usize, const M: usize>(
    joinsplit: &JoinSplit,
    anchor: [u8; 32],
    sighash: [u8; 32],
) -> Option<JoinSplitInstance<N, M>> {
    let commitments = joinsplit
        .outputs
        .iter()
        .map(|output| ExtractedNoteCommitment::from_bytes(&output.cmx.0).into())
        .collect::<Option<Vec<_>>>()?;
    Some(JoinSplitInstance::from_parts(
        RecoveryAnchor::from_bytes(anchor),
        nullifiers(&joinsplit.nullifiers)?,
        commitments.try_into().ok()?,
        sighash,
        joinsplit.value_balance,
    ))
}

/// The public inputs of the proof for `spend`, or `None` as for [`instance`].
fn orchard_instance(
    spend: &OrchardSpend,
    anchor: [u8; 32],
    sighash: [u8; 32],
) -> Option<KeySwitchOrchardInstance> {
    Some(KeySwitchOrchardInstance::from_parts(
        RecoveryAnchor::from_bytes(anchor),
        nullifiers(&spend.nullifiers)?,
        sighash,
        spend.value_balance,
    ))
}

/// `list` as `N` nullifiers, if it has that many and each is canonical.
fn nullifiers<const N: usize>(list: &[H32]) -> Option<[Nullifier; N]> {
    let parsed = list
        .iter()
        .map(|nullifier| Nullifier::from_bytes(&nullifier.0).into());
    parsed.collect::<Option<Vec<_>>>()?.try_into().ok()
}
