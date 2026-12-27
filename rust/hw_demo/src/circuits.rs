//! The compiled statements that the wallets, the device and the node share. A payment
//! JoinSplit is 2x2 or 5x5, sizes that are types in orchard, so this module picks the
//! statement that fits a JoinSplit.

use std::{
    any::Any,
    sync::{Mutex, OnceLock},
    time::Instant,
};

use orchard::{
    circuit::{
        ironwood_joinsplit::{
            BonsaiAuthorization, BonsaiJoinSplitKey, JoinSplitInstance, JoinSplitWitness,
        },
        KeyCommitment, KeySwitchAuthKey, KeySwitchAuthProof, KeySwitchOrchardInstance,
        KeySwitchOrchardKey, KeySwitchOrchardWitness, KeySwitchValidityKey, RecoveryAnchor,
    },
    hardware_wallet::{
        KeyCommitmentExtra, KeyCommitmentTrapdoor, KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS,
    },
    keys::SpendingKey,
    note::{ExtractedNoteCommitment, Nullifier},
    Proof,
};
use serde_json::{json, Value};

use crate::{
    device::KeySwitchProver,
    tx::{JoinSplit, OrchardSpend, Transaction, H32},
};

/// A JoinSplit's notes and their paths, ready to prove.
// Only one exists at a time, so the smaller size's unused room doesn't matter.
#[allow(clippy::large_enum_variant)]
#[derive(Debug)]
pub enum Witness {
    /// A key switch's.
    KeySwitch(JoinSplitWitness<KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS>),
    /// A payment's two inputs and two outputs.
    Two(JoinSplitWitness<2>),
    /// A payment's five inputs and five outputs.
    Five(JoinSplitWitness<5>),
}

/// A proof, and how long it took.
pub struct Timed {
    /// Its bytes.
    pub proof: Vec<u8>,
    /// Milliseconds to prove.
    pub millis: u64,
    /// Milliseconds spent first on compiling the statement: zero if the last proof used it too.
    pub compile_millis: u64,
}

/// Every statement of the demo.
///
/// The wallet, the node and the virtual Keystone share one app here, so this keeps nothing in
/// memory that a real wallet wouldn't have. The node checks JoinSplits with the wallet's own
/// key. The Keystone's key only exists while the virtual one or the node uses it, and the
/// node's key for old Orchard notes only while the node does.
#[derive(Default)]
pub struct Circuits {
    /// The key the wallet proves with. A key takes hundreds of MB, so like a real wallet the
    /// demo holds only the last one it used, and drops it before it compiles another.
    proving: Mutex<Option<Box<dyn Any + Send>>>,
    /// How long the key switch validity, 2x2, 5x5 and old Orchard notes statements first took to
    /// compile.
    millis: [OnceLock<u64>; 4],
    /// How long the key switch authorization statement first took to compile.
    auth_millis: OnceLock<u64>,
}

impl KeySwitchProver for Circuits {
    /// The virtual Keystone's proof.
    fn prove(
        &self,
        sk: &SpendingKey,
        extra: &KeyCommitmentExtra,
        trapdoor: &KeyCommitmentTrapdoor,
        message: &[u8; 32],
    ) -> Result<Vec<u8>, String> {
        KeySwitchProver::prove(&self.auth()?, sk, extra, trapdoor, message)
    }
}

impl Circuits {
    /// The Keystone's key switch authorization statement, compiled for the caller, who drops
    /// it. It takes about 0.1 s. Like every key, it's checked against the digest that orchard
    /// pins.
    pub fn auth(&self) -> Result<KeySwitchAuthKey, String> {
        let start = Instant::now();
        let key = KeySwitchAuthKey::new()?;
        self.auth_millis
            .get_or_init(|| start.elapsed().as_millis() as u64);
        Ok(key)
    }

    /// The node's statement for old Orchard notes, compiled for the caller, who drops it. A node
    /// checks a key switch with it even if that spends no Orchard notes.
    pub fn orchard(&self) -> Result<KeySwitchOrchardKey, String> {
        let start = Instant::now();
        let key = KeySwitchOrchardKey::new()?;
        self.millis[3].get_or_init(|| start.elapsed().as_millis() as u64);
        Ok(key)
    }

    /// Runs `run` with the wallet's proving key `K`, compiling it if the wallet holds
    /// another. Returns the result and the milliseconds spent on compiling.
    fn with_key<K: Any + Send, T>(
        &self,
        first_millis: &OnceLock<u64>,
        compile: impl FnOnce() -> Result<K, String>,
        run: impl FnOnce(&K) -> T,
    ) -> Result<(T, u64), String> {
        let mut held = self
            .proving
            .lock()
            .map_err(|_| "proving key lock poisoned")?;
        let mut millis = 0;
        if !held.as_ref().is_some_and(|key| key.is::<K>()) {
            *held = None;
            let start = Instant::now();
            *held = Some(Box::new(compile()?));
            millis = start.elapsed().as_millis() as u64;
            first_millis.get_or_init(|| millis);
        }
        let key = held.as_ref().and_then(|key| key.downcast_ref());
        Ok((run(key.ok_or("no proving key")?), millis))
    }

    /// Proves with the wallet's key `K` and times it, apart from compiling the key.
    fn timed<K: Any + Send>(
        &self,
        first_millis: &OnceLock<u64>,
        compile: impl FnOnce() -> Result<K, String>,
        prove: impl FnOnce(&K) -> Result<Proof, String>,
    ) -> Result<Timed, String> {
        let (timed, compile_millis) = self.with_key(first_millis, compile, |key| {
            let start = Instant::now();
            prove(key).map(|proof| (proof, start.elapsed().as_millis() as u64))
        })?;
        let (proof, millis) = timed?;
        Ok(Timed {
            proof: proof.as_ref().to_vec(),
            millis,
            compile_millis,
        })
    }

    /// Proves the JoinSplit of a key switch from the viewing key of `witness`.
    pub fn prove_validity(
        &self,
        witness: &Witness,
        extra: &KeyCommitmentExtra,
        trapdoor: &KeyCommitmentTrapdoor,
        sighash: [u8; 32],
    ) -> Result<Timed, String> {
        let Witness::KeySwitch(witness) = witness else {
            return Err("not a key switch".into());
        };
        self.timed(
            &self.millis[0],
            KeySwitchValidityKey::new,
            |key: &KeySwitchValidityKey| key.prove(witness, extra, trapdoor, sighash),
        )
    }

    /// Proves that a key switch spends the old Orchard notes of `witness`, from its viewing
    /// key.
    pub fn prove_orchard(
        &self,
        witness: &KeySwitchOrchardWitness,
        extra: &KeyCommitmentExtra,
        trapdoor: &KeyCommitmentTrapdoor,
        sighash: [u8; 32],
    ) -> Result<Timed, String> {
        self.timed(
            &self.millis[3],
            KeySwitchOrchardKey::new,
            |key: &KeySwitchOrchardKey| key.prove(witness, extra, trapdoor, sighash),
        )
    }

    /// Proves the JoinSplit of a payment that `authorization` signs, from a software or
    /// a hardware wallet.
    pub fn prove_payment(
        &self,
        witness: &Witness,
        authorization: &BonsaiAuthorization,
        sighash: [u8; 32],
    ) -> Result<Timed, String> {
        match witness {
            Witness::Two(witness) => self.timed(
                &self.millis[1],
                BonsaiJoinSplitKey::new,
                |key: &BonsaiJoinSplitKey<2>| key.prove(authorization, witness, sighash),
            ),
            Witness::Five(witness) => self.timed(
                &self.millis[2],
                BonsaiJoinSplitKey::new,
                |key: &BonsaiJoinSplitKey<5>| key.prove(authorization, witness, sighash),
            ),
            Witness::KeySwitch(_) => Err("not a payment".into()),
        }
    }

    /// Whether `authorization` and the proofs of `tx` prove a key switch to `commitment`:
    /// one check over all of its JoinSplits and its spends of old Orchard notes.
    pub fn verify_key_switch(
        &self,
        auth: &KeySwitchAuthKey,
        orchard: &KeySwitchOrchardKey,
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
                auth,
                orchard,
                &KeyCommitment::from_bytes(*commitment),
                &KeySwitchAuthProof::from_bytes(authorization.to_vec()),
                &instances.iter().zip(&proofs).collect::<Vec<_>>(),
                &recoveries.iter().zip(&orchard_proofs).collect::<Vec<_>>(),
            )
        };
        self.with_key(&self.millis[0], KeySwitchValidityKey::new, verify)
            .is_ok_and(|(verifies, _)| verifies)
    }

    /// Whether `proof` proves the payment `joinsplit`. A real node's smaller key, a
    /// `BonsaiJoinSplitVerifier`, is faster, but building one here would add to the wallet's
    /// memory.
    pub fn verify_payment(
        &self,
        joinsplit: &JoinSplit,
        anchor: [u8; 32],
        sighash: [u8; 32],
        proof: &[u8],
    ) -> bool {
        let proof = Proof::new(proof.to_vec());
        let verified = match joinsplit.nullifiers.len() {
            2 => self.with_key(
                &self.millis[1],
                BonsaiJoinSplitKey::new,
                |key: &BonsaiJoinSplitKey<2>| {
                    instance(joinsplit, anchor, sighash)
                        .is_some_and(|instance| key.verify(&instance, &proof))
                },
            ),
            5 => self.with_key(
                &self.millis[2],
                BonsaiJoinSplitKey::new,
                |key: &BonsaiJoinSplitKey<5>| {
                    instance(joinsplit, anchor, sighash)
                        .is_some_and(|instance| key.verify(&instance, &proof))
                },
            ),
            _ => return false,
        };
        verified.is_ok_and(|(verifies, _)| verifies)
    }

    /// Each compiled statement and its compile time, for the circuits panel.
    pub(crate) fn list(&self) -> Vec<Value> {
        const PINNED: &str = "pinned digest checked";
        [
            (
                "Key switch authorization (whoever holds sk)",
                PINNED,
                &self.auth_millis,
            ),
            (
                "Key switch validity 10x2 (every wallet)",
                PINNED,
                &self.millis[0],
            ),
            (
                "Key switch of ten old Orchard notes (every wallet)",
                "digest not pinned yet",
                &self.millis[3],
            ),
            (
                "Payment 2x2 (every wallet, and the node)",
                PINNED,
                &self.millis[1],
            ),
            (
                "Payment 5x5 (every wallet, and the node)",
                PINNED,
                &self.millis[2],
            ),
        ]
        .into_iter()
        .filter_map(|(name, digest, millis)| {
            let millis = millis.get()?;
            Some(json!({"name": name, "digest": digest, "compile_ms": millis}))
        })
        .collect()
    }
}

/// The compiled statements, shared by the process.
pub fn circuits() -> &'static Circuits {
    static CIRCUITS: OnceLock<Circuits> = OnceLock::new();
    CIRCUITS.get_or_init(Circuits::default)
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
