//! The compiled statements that the wallets, the device and the node share. Each
//! JoinSplit statement comes at 2x2 and 5x5, whose sizes are types in orchard, so
//! this module picks the one that fits a JoinSplit.

use std::{sync::OnceLock, time::Instant};

use orchard::{
    circuit::{
        JoinSplitInstance, JoinSplitKey, JoinSplitVerifier, JoinSplitWitness, KeyCommitment,
        KeySwitchAuthKey, KeySwitchAuthProof, KeySwitchRoot, KeySwitchValidityKey, RecoveryAnchor,
        SpendAuthorization,
    },
    hardware_wallet::{KeyCommitmentExtra, KeyCommitmentTrapdoor},
    note::{ExtractedNoteCommitment, Nullifier},
    Proof,
};
use serde_json::{json, Value};

use crate::{tx::JoinSplit, WALLET};

/// A JoinSplit's notes and their paths, ready to prove.
// Only one exists at a time, so the smaller size's unused room doesn't matter.
#[allow(clippy::large_enum_variant)]
#[derive(Debug)]
pub enum Witness {
    /// Two inputs and two outputs.
    Two(JoinSplitWitness<2>),
    /// Five inputs and five outputs.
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
    validity: (Lazy<KeySwitchValidityKey<2>>, Lazy<KeySwitchValidityKey<5>>),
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
            validity: (
                Lazy::new(KeySwitchValidityKey::new),
                Lazy::new(KeySwitchValidityKey::new),
            ),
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
        match witness {
            Witness::Two(witness) => timed(&self.validity.0, |key| {
                key.prove(witness, extra, trapdoor, sighash)
            }),
            Witness::Five(witness) => timed(&self.validity.1, |key| {
                key.prove(witness, extra, trapdoor, sighash)
            }),
        }
    }

    /// Proves the JoinSplit of a payment under `authorization`, from a software or a
    /// hardware wallet.
    pub fn prove_payment(
        &self,
        witness: &Witness,
        authorization: SpendAuthorization<'_>,
        root: &KeySwitchRoot,
        sighash: [u8; 32],
    ) -> Result<Timed, String> {
        match witness {
            Witness::Two(witness) => timed(&self.payment.0, |key| {
                key.prover.prove(authorization, witness, root, sighash)
            }),
            Witness::Five(witness) => timed(&self.payment.1, |key| {
                key.prover.prove(authorization, witness, root, sighash)
            }),
        }
    }

    /// Whether `proof` and the device's `authorization` prove a key switch to
    /// `commitment` that `joinsplit` pays for.
    pub fn verify_key_switch(
        &self,
        joinsplit: &JoinSplit,
        anchor: [u8; 32],
        commitment: &KeyCommitment,
        authorization: &[u8],
        sighash: [u8; 32],
        proof: &[u8],
    ) -> bool {
        let authorization = KeySwitchAuthProof::from_bytes(authorization.to_vec());
        let proof = Proof::new(proof.to_vec());
        match joinsplit.size() {
            2 => self.validity.0.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash).is_some_and(|instance| {
                    key.verify(&self.auth, &instance, commitment, &authorization, &proof)
                })
            }),
            5 => self.validity.1.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash).is_some_and(|instance| {
                    key.verify(&self.auth, &instance, commitment, &authorization, &proof)
                })
            }),
            _ => false,
        }
    }

    /// Whether `proof` proves the payment `joinsplit` at `root`, the key switch root
    /// that goes with `anchor`.
    pub fn verify_payment(
        &self,
        joinsplit: &JoinSplit,
        anchor: [u8; 32],
        root: &KeySwitchRoot,
        sighash: [u8; 32],
        proof: &[u8],
    ) -> bool {
        let proof = Proof::new(proof.to_vec());
        match joinsplit.size() {
            2 => self.payment.0.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verifier.verify(&instance, root, &proof))
            }),
            5 => self.payment.1.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verifier.verify(&instance, root, &proof))
            }),
            _ => false,
        }
    }

    /// Each compiled statement and its compile time, for the circuits panel.
    pub(crate) fn list(&self) -> Vec<Value> {
        let wallet = WALLET.to_lowercase();
        [
            (format!("Validity 2x2 ({wallet})"), self.validity.0.millis()),
            (format!("Validity 5x5 ({wallet})"), self.validity.1.millis()),
            (
                "Payment 2x2 (every wallet, and the node)".into(),
                self.payment.0.millis(),
            ),
            (
                "Payment 5x5 (every wallet, and the node)".into(),
                self.payment.1.millis(),
            ),
            (
                "Key switch authorization (device)".into(),
                Some(self.auth_millis),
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
fn instance<const N: usize>(
    joinsplit: &JoinSplit,
    anchor: [u8; 32],
    sighash: [u8; 32],
) -> Option<JoinSplitInstance<N>> {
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
