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
    /// Milliseconds spent first on compiling the statement: zero if the last proof used it too.
    pub compile_millis: u64,
    /// Milliseconds spent on the node's key for a payment's first use, which no wallet compiles.
    pub node_millis: u64,
}

/// Every statement of the demo.
pub struct Circuits {
    /// The device's key switch authorization statement.
    pub auth: KeySwitchAuthKey,
    /// How long it took to compile.
    auth_millis: u64,
    /// The key the wallet proves with. A key takes hundreds of MB, so like a real wallet the
    /// demo holds only the last one it used, and drops it before it compiles another.
    proving: Mutex<Option<Box<dyn Any + Send>>>,
    /// What the node verifies payments with, small once built.
    verifiers: (Lazy<JoinSplitVerifier<2>>, Lazy<JoinSplitVerifier<5>>),
    /// How long the key switch validity, 2x2 and 5x5 statements first took to compile.
    millis: [OnceLock<u64>; 3],
}

impl Circuits {
    /// Compiles the key switch authorization statement. A JoinSplit statement compiles
    /// when a proof needs it and the last one used another. Each one's key is checked
    /// against the digest that orchard pins.
    pub fn compile() -> Result<Self, String> {
        let start = Instant::now();
        let auth = KeySwitchAuthKey::new()?;
        Ok(Self {
            auth,
            auth_millis: start.elapsed().as_millis() as u64,
            proving: Mutex::new(None),
            verifiers: (Lazy::new(verifier), Lazy::new(verifier)),
            millis: Default::default(),
        })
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
            node_millis: 0,
        })
    }

    /// Compiles the node's key for a payment on first use and returns the milliseconds. The
    /// wallet's key goes first, so two full keys never sit in memory together.
    fn node_key<const N: usize>(
        &self,
        verifier: &Lazy<JoinSplitVerifier<N>>,
    ) -> Result<u64, String> {
        if verifier.key.get().is_some() {
            return Ok(0);
        }
        *self
            .proving
            .lock()
            .map_err(|_| "proving key lock poisoned")? = None;
        let start = Instant::now();
        verifier.get()?;
        Ok(start.elapsed().as_millis() as u64)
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

    /// Proves the JoinSplit of a payment that `authorization` signs, from a software or
    /// a hardware wallet.
    pub fn prove_payment(
        &self,
        witness: &Witness,
        authorization: &BonsaiAuthorization,
        sighash: [u8; 32],
    ) -> Result<Timed, String> {
        let (node_millis, timed) = match witness {
            Witness::Two(witness) => (
                self.node_key(&self.verifiers.0)?,
                self.timed(
                    &self.millis[1],
                    JoinSplitKey::new,
                    |key: &JoinSplitKey<2>| key.prove(authorization, witness, sighash),
                )?,
            ),
            Witness::Five(witness) => (
                self.node_key(&self.verifiers.1)?,
                self.timed(
                    &self.millis[2],
                    JoinSplitKey::new,
                    |key: &JoinSplitKey<5>| key.prove(authorization, witness, sighash),
                )?,
            ),
            Witness::KeySwitch(_) => return Err("not a payment".into()),
        };
        Ok(Timed {
            node_millis,
            ..timed
        })
    }

    /// Whether `authorization` and the proofs of `tx` prove a key switch to `commitment`:
    /// one check over all of its JoinSplits. Orchard has no smaller key for this check, so the
    /// node uses the one the wallet just proved with.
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
        let Some(instances) = instances else {
            return false;
        };
        let proofs: Vec<_> = tx.proofs.iter().cloned().map(Proof::new).collect();
        let verify = |key: &KeySwitchValidityKey| {
            key.verify(
                &self.auth,
                &KeyCommitment::from_bytes(*commitment),
                &KeySwitchAuthProof::from_bytes(authorization.to_vec()),
                &instances.iter().zip(&proofs).collect::<Vec<_>>(),
            )
        };
        self.with_key(&self.millis[0], KeySwitchValidityKey::new, verify)
            .is_ok_and(|(verifies, _)| verifies)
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
            2 => self.verifiers.0.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verify(&instance, &proof))
            }),
            5 => self.verifiers.1.get().is_ok_and(|key| {
                instance(joinsplit, anchor, sighash)
                    .is_some_and(|instance| key.verify(&instance, &proof))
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
                self.millis[0].get().copied(),
            ),
            (
                "Payment 2x2 (every wallet, and the node)",
                self.millis[1].get().copied(),
            ),
            (
                "Payment 5x5 (every wallet, and the node)",
                self.millis[2].get().copied(),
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

/// The key the node verifies a payment with, as a real one would. The wallet's key also
/// verifies, but several times slower.
fn verifier<const N: usize>() -> Result<JoinSplitVerifier<N>, String> {
    Ok(JoinSplitKey::new()?.into_verifier())
}

/// The compiled statements, built once per process.
pub fn circuits() -> Result<&'static Circuits, String> {
    static CIRCUITS: OnceLock<Result<Circuits, String>> = OnceLock::new();
    CIRCUITS
        .get_or_init(Circuits::compile)
        .as_ref()
        .map_err(Clone::clone)
}

/// A key compiled on first use.
struct Lazy<K> {
    compile: fn() -> Result<K, String>,
    /// The key, or why it didn't compile.
    key: OnceLock<Result<K, String>>,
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
            .get_or_init(self.compile)
            .as_ref()
            .map_err(Clone::clone)
    }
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
