//! The compiled statements that the wallets, the device and the node share. A payment
//! JoinSplit is 2x2 or 5x5, sizes that are types in orchard, so this module picks the
//! statement that fits a JoinSplit.

use std::{sync::OnceLock, time::Instant};

use orchard::{
    circuit::{
        BonsaiAuthorization, JoinSplitInstance, JoinSplitKey, JoinSplitVerifier, JoinSplitWitness,
        KeyCommitment, KeySwitchAuthKey, KeySwitchAuthProof, KeySwitchValidityKey, RecoveryAnchor,
    },
    hardware_wallet::{
        KeyCommitmentExtra, KeyCommitmentTrapdoor, KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS,
    },
    note::{ExtractedNoteCommitment, Nullifier},
    Proof,
};
use serde_json::{json, Value};

use crate::tx::{JoinSplit, Transaction};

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
    /// Milliseconds spent first on compiling the statement: zero after its first use.
    pub compile_millis: u64,
}

/// Every statement of the demo.
pub struct Circuits {
    /// The device's key switch authorization statement.
    pub auth: KeySwitchAuthKey,
    /// How long it took to compile.
    auth_millis: u64,
    /// The wallet's key switch validity statement.
    validity: Lazy<KeySwitchValidityKey>,
    /// The payment statement, which every wallet uses.
    payment: (Lazy<Payment<2>>, Lazy<Payment<5>>),
}

impl Circuits {
    /// Compiles the key switch authorization statement. The JoinSplit statements
    /// compile the first time a JoinSplit of their size needs them. Each one's key is
    /// checked against the digest that orchard pins.
    pub fn compile() -> Result<Self, String> {
        let start = Instant::now();
        let auth = KeySwitchAuthKey::new()?;
        Ok(Self {
            auth,
            auth_millis: start.elapsed().as_millis() as u64,
            validity: Lazy::new(KeySwitchValidityKey::new),
            payment: (Lazy::new(Payment::compile), Lazy::new(Payment::compile)),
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
        timed(&self.validity, |key| {
            key.prove(witness, extra, trapdoor, sighash)
        })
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
            Witness::Two(witness) => timed(&self.payment.0, |key| {
                key.prover.prove(authorization, witness, sighash)
            }),
            Witness::Five(witness) => timed(&self.payment.1, |key| {
                key.prover.prove(authorization, witness, sighash)
            }),
            Witness::KeySwitch(_) => Err("not a payment".into()),
        }
    }

    /// Whether `authorization` and the proofs of `tx` prove a key switch to `commitment`:
    /// one check over all of its JoinSplits.
    pub fn verify_key_switch(
        &self,
        tx: &Transaction,
        commitment: &[u8; 64],
        authorization: &[u8],
    ) -> bool {
        let sighash = tx.sighash();
        let instances: Option<Vec<_>> = (tx.joinsplits.iter())
            .map(|joinsplit| instance(joinsplit, tx.anchor.0, sighash))
            .collect();
        let (Ok(key), Some(instances)) = (self.validity.get(), instances) else {
            return false;
        };
        let proofs: Vec<_> = tx.proofs.iter().cloned().map(Proof::new).collect();
        key.verify(
            &self.auth,
            &KeyCommitment::from_bytes(*commitment),
            &KeySwitchAuthProof::from_bytes(authorization.to_vec()),
            &instances.iter().zip(&proofs).collect::<Vec<_>>(),
        )
    }

    /// Whether `proof` proves the payment `joinsplit`.
    pub fn verify_payment(
        &self,
        joinsplit: &JoinSplit,
        anchor: [u8; 32],
        sighash: [u8; 32],
        proof: &[u8],
    ) -> bool {
        let proof = Proof::new(proof.to_vec());
        match joinsplit.nullifiers.len() {
            2 => self.payment.0.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verifier.verify(&instance, &proof))
            }),
            5 => self.payment.1.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verifier.verify(&instance, &proof))
            }),
            _ => false,
        }
    }

    /// Each compiled statement and its compile time, for the circuits panel.
    pub(crate) fn list(&self) -> Vec<Value> {
        [
            (
                "Key switch authorization (whoever holds sk)",
                Some(self.auth_millis),
            ),
            (
                "Key switch validity 10x2 (every wallet)",
                self.validity.millis(),
            ),
            (
                "Payment 2x2 (every wallet, and the node)",
                self.payment.0.millis(),
            ),
            (
                "Payment 5x5 (every wallet, and the node)",
                self.payment.1.millis(),
            ),
        ]
        .into_iter()
        .filter_map(|(name, millis)| {
            millis.map(|millis| {
                json!({"name": name, "digest": "pinned digest checked", "compile_ms": millis})
            })
        })
        .collect()
    }
}

/// The payment statement, compiled for both sides.
struct Payment<const N: usize> {
    /// What a wallet proves with.
    prover: JoinSplitKey<N>,
    /// What the node verifies with, as a real one would. The wallet's key also verifies,
    /// but several times slower.
    verifier: JoinSplitVerifier<N>,
}

impl<const N: usize> Payment<N> {
    /// Compiles the statement once for each side. The verifier goes first and is small once
    /// built, so two full keys never sit in memory together.
    fn compile() -> Result<Self, String> {
        let verifier = JoinSplitKey::new()?.into_verifier();
        let prover = JoinSplitKey::new()?;
        Ok(Self { prover, verifier })
    }
}

/// The compiled statements, built once per process.
pub fn circuits() -> Result<&'static Circuits, String> {
    static CIRCUITS: OnceLock<Result<Circuits, String>> = OnceLock::new();
    CIRCUITS
        .get_or_init(Circuits::compile)
        .as_ref()
        .map_err(Clone::clone)
}

/// A statement compiled on first use.
struct Lazy<K> {
    compile: fn() -> Result<K, String>,
    /// The key and its compile time, or why it didn't compile.
    key: OnceLock<Result<(K, u64), String>>,
}

impl<K> Lazy<K> {
    /// Not compiled yet.
    fn new(compile: fn() -> Result<K, String>) -> Self {
        Self {
            compile,
            key: OnceLock::new(),
        }
    }

    /// The key, compiling it on first use.
    fn get(&self) -> Result<&K, String> {
        self.key
            .get_or_init(|| {
                let start = Instant::now();
                (self.compile)().map(|key| (key, start.elapsed().as_millis() as u64))
            })
            .as_ref()
            .map(|(key, _)| key)
            .map_err(Clone::clone)
    }

    /// The compile time, once compiled.
    fn millis(&self) -> Option<u64> {
        self.key.get()?.as_ref().ok().map(|(_, millis)| *millis)
    }
}

/// Runs `prove` with `key` and times it, apart from compiling the key on first use.
fn timed<K>(
    key: &Lazy<K>,
    prove: impl FnOnce(&K) -> Result<Proof, String>,
) -> Result<Timed, String> {
    let start = Instant::now();
    let key = key.get()?;
    let compile_millis = start.elapsed().as_millis() as u64;
    let start = Instant::now();
    let proof = prove(key)?;
    Ok(Timed {
        proof: proof.as_ref().to_vec(),
        millis: start.elapsed().as_millis() as u64,
        compile_millis,
    })
}

/// The public inputs of `joinsplit`, or `None` if it has another size or a value that
/// isn't canonical.
fn instance<const N: usize, const M: usize>(
    joinsplit: &JoinSplit,
    anchor: [u8; 32],
    sighash: [u8; 32],
) -> Option<JoinSplitInstance<N, M>> {
    let nullifiers = joinsplit
        .nullifiers
        .iter()
        .map(|nullifier| Nullifier::from_bytes(&nullifier.0).into())
        .collect::<Option<Vec<_>>>()?;
    let commitments = joinsplit
        .outputs
        .iter()
        .map(|output| ExtractedNoteCommitment::from_bytes(&output.cmx.0).into())
        .collect::<Option<Vec<_>>>()?;
    Some(JoinSplitInstance::from_parts(
        RecoveryAnchor::from_bytes(anchor),
        nullifiers.try_into().ok()?,
        commitments.try_into().ok()?,
        sighash,
        joinsplit.value_balance,
    ))
}
