//! The proofs that a wallet makes. A payment JoinSplit is 2x2 or 5x5, sizes that are types in
//! orchard, so this module picks the statement that fits a JoinSplit.

use std::{
    any::Any,
    sync::{Mutex, OnceLock},
    time::Instant,
};

use orchard::{
    circuit::{
        ironwood_joinsplit::{BonsaiAuthorization, BonsaiJoinSplitKey, JoinSplitWitness},
        KeySwitchAuthKey, KeySwitchOrchardKey, KeySwitchOrchardWitness, KeySwitchValidityKey,
    },
    hardware_wallet::{
        KeyCommitmentExtra, KeyCommitmentTrapdoor, KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS,
    },
    keys::SpendingKey,
    Proof,
};

use crate::device::KeySwitchProver;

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

/// A statement that a transaction proves.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Statement {
    /// Whoever holds `sk` authorizes the key switch.
    Authorization,
    /// A key switch's JoinSplit.
    Validity,
    /// A key switch's spend of old Orchard notes.
    Orchard,
    /// A payment of two notes.
    Two,
    /// A payment of five notes.
    Five,
}

/// The statements, compiled when a proof needs one.
#[derive(Default)]
pub struct Circuits {
    /// The key of the last JoinSplit or Orchard proof. A key takes hundreds of MB, so this
    /// holds only the last one used, and drops it before it compiles another.
    proving: Mutex<Option<Box<dyn Any + Send>>>,
    /// How long each [`Statement`] first took to compile.
    millis: [OnceLock<u64>; 5],
}

impl KeySwitchProver for Circuits {
    /// Proves with orchard's prover, whose key is dropped after: it takes about 0.1 s to
    /// compile.
    fn prove(
        &self,
        sk: &SpendingKey,
        extra: &KeyCommitmentExtra,
        trapdoor: &KeyCommitmentTrapdoor,
        message: &[u8; 32],
    ) -> Result<Vec<u8>, String> {
        let key = self.compile(Statement::Authorization, KeySwitchAuthKey::new)?;
        KeySwitchProver::prove(&key, sk, extra, trapdoor, message)
    }
}

impl Circuits {
    /// Compiles `statement` with `new`, for the caller to drop, and notes how long that took
    /// the first time. Orchard checks each key against the digest it pins.
    pub fn compile<K>(
        &self,
        statement: Statement,
        new: impl FnOnce() -> Result<K, String>,
    ) -> Result<K, String> {
        let start = Instant::now();
        let key = new()?;
        self.millis[statement as usize].get_or_init(|| start.elapsed().as_millis() as u64);
        Ok(key)
    }

    /// How many milliseconds `statement` first took to compile, if it was.
    pub fn compile_millis(&self, statement: Statement) -> Option<u64> {
        self.millis[statement as usize].get().copied()
    }

    /// Drops the key of the last proof, which a wallet has no use for once it's done.
    pub fn release(&self) {
        if let Ok(mut held) = self.proving.lock() {
            *held = None;
        }
    }

    /// Runs `run` with the key `K` of `statement`, compiling it with `new` if the last proof
    /// used another. Returns the result and the milliseconds spent on compiling.
    pub fn with_key<K: Any + Send, T>(
        &self,
        statement: Statement,
        new: impl FnOnce() -> Result<K, String>,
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
            *held = Some(Box::new(self.compile(statement, new)?));
            millis = start.elapsed().as_millis() as u64;
        }
        let key = held.as_ref().and_then(|key| key.downcast_ref());
        Ok((run(key.ok_or("no proving key")?), millis))
    }

    /// Proves `statement` with its key `K` and times it, apart from compiling the key.
    fn timed<K: Any + Send>(
        &self,
        statement: Statement,
        new: impl FnOnce() -> Result<K, String>,
        prove: impl FnOnce(&K) -> Result<Proof, String>,
    ) -> Result<Timed, String> {
        let (timed, compile_millis) = self.with_key(statement, new, |key| {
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
            Statement::Validity,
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
            Statement::Orchard,
            KeySwitchOrchardKey::new,
            |key: &KeySwitchOrchardKey| key.prove(witness, extra, trapdoor, sighash),
        )
    }

    /// Proves the JoinSplit of a payment that `authorization` signs, from a software or
    /// a hardware wallet. Its first input has position `first_input` among the inputs of the
    /// payment's JoinSplits.
    pub fn prove_payment(
        &self,
        witness: &Witness,
        authorization: &BonsaiAuthorization,
        sighash: [u8; 32],
        first_input: u16,
    ) -> Result<Timed, String> {
        match witness {
            Witness::Two(witness) => self.timed(
                Statement::Two,
                BonsaiJoinSplitKey::new,
                |key: &BonsaiJoinSplitKey<2>| {
                    key.prove(authorization, witness, sighash, first_input)
                },
            ),
            Witness::Five(witness) => self.timed(
                Statement::Five,
                BonsaiJoinSplitKey::new,
                |key: &BonsaiJoinSplitKey<5>| {
                    key.prove(authorization, witness, sighash, first_input)
                },
            ),
            Witness::KeySwitch(_) => Err("not a payment".into()),
        }
    }
}

/// The compiled statements, shared by the process.
pub fn circuits() -> &'static Circuits {
    static CIRCUITS: OnceLock<Circuits> = OnceLock::new();
    CIRCUITS.get_or_init(Circuits::default)
}
