//! What a wallet makes from an account's [`Profile`]: a key switch of notes at old addresses,
//! or a payment of notes at new ones. It builds the transaction, asks whatever holds the keys
//! to approve it ([`Prepared::request`]), and proves it with the answer
//! ([`Prepared::prove`]).

use orchard::{
    circuit::{
        ironwood_joinsplit::{BonsaiAuthorization, JoinSplitWitness},
        KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor, KeySwitchAuthKey,
        KeySwitchAuthProof, KeySwitchOrchardWitness, OrchardRecoveryPath, RecoveryAnchor,
        RecoveryPath,
    },
    hardware_wallet::{KEY_SWITCH_INPUTS, KEY_SWITCH_ORCHARD_INPUTS},
    keys::{FullViewingKey, Scope},
    value::NoteValue,
    Address, Note,
};
use zcash_primitives::transaction::v7::pq_shielded::FeeInputs;

use crate::{
    circuits::{Circuits, Timed, Witness},
    config::{KEY_SWITCH_NOTES, KEY_SWITCH_PROOFS, PAYMENT_SIZES},
    device::Profile,
    tx::{
        ovk, JoinSplit, Kind, Memo, OrchardBundle, OrchardSpend, Output, Transaction, EMPTY_MEMO,
        H32,
    },
    wire::{Draft, Request, Response},
};

/// The largest payment JoinSplit: how many notes one spends.
pub const LARGEST: usize = PAYMENT_SIZES[PAYMENT_SIZES.len() - 1];

/// The chain state that a transaction is built on.
#[derive(Clone, Copy, Debug)]
pub struct Target {
    /// The root of the Ironwood tree, which each [`Input`]'s path leads to.
    pub anchor: H32,
    /// The last height the transaction may be mined at.
    pub expiry_height: u32,
}

/// An Ironwood note to spend.
#[derive(Clone, Debug)]
pub struct Input {
    /// The note.
    pub note: Note,
    /// Its path in the rehashed note commitment tree.
    pub path: RecoveryPath,
}

/// A JoinSplit ready to prove, zero-value notes in its unused slots included.
#[derive(Debug)]
pub struct Built {
    /// The notes it spends.
    pub inputs: Vec<Note>,
    /// The notes it makes.
    pub outputs: Vec<Note>,
    /// The memo of each note it makes.
    pub memos: Vec<Memo>,
    /// What it puts on chain.
    pub joinsplit: JoinSplit,
    /// Its notes with their paths, for the prover.
    pub witness: Witness,
}

/// A transaction built and waiting for its approval and proof.
#[derive(Debug)]
pub struct Prepared {
    /// Its JoinSplits.
    pub built: Vec<Built>,
    /// The old Orchard notes that each other proof of a key switch spends.
    pub orchard: Vec<KeySwitchOrchardWitness>,
    /// The transaction, with no proof yet.
    pub tx: Transaction,
    /// Its SigHash, which the device computes too.
    pub sighash: [u8; 32],
    /// What opens a key switch's C beside the keys: its `extra` and its trapdoor `r`.
    pub opening: Option<(KeyCommitmentExtra, KeyCommitmentTrapdoor)>,
}

impl Prepared {
    /// The transaction of `kind` with the JoinSplits `built`, which release `fee`.
    pub fn new(target: Target, built: Vec<Built>, kind: Kind, fee: u64) -> Self {
        let tx = Transaction {
            expiry_height: target.expiry_height,
            fee,
            kind,
            orchard: None,
            joinsplits: built.iter().map(|built| built.joinsplit.clone()).collect(),
            anchor: target.anchor,
            proofs: Vec::new(),
        };
        Self {
            sighash: tx.sighash(),
            built,
            orchard: Vec::new(),
            tx,
            opening: None,
        }
    }

    /// The request that a [`Device`](crate::device::Device) in the app or a Keystone answers.
    pub fn request(&self) -> Vec<u8> {
        let output = |(note, memo): (&Note, &Memo)| {
            (
                note.recipient(),
                note.value().inner(),
                *note.rseed().as_bytes(),
                *memo,
                // The demo pays a receiver, not an address that someone entered.
                String::new(),
            )
        };
        let joinsplits = self.built.iter().map(|built| Draft {
            inputs: built.inputs.clone(),
            outputs: built.outputs.iter().zip(&built.memos).map(output).collect(),
        });
        let joinsplits = joinsplits.collect();
        let transaction = self.tx.with_payload_hashes().encode();
        match self.tx.kind {
            Kind::KeySwitch { .. } => Request::KeySwitch {
                transaction,
                joinsplits,
                orchard: (self.orchard.iter())
                    .map(KeySwitchOrchardWitness::notes)
                    .collect(),
            },
            Kind::Payment => Request::Payment {
                transaction,
                joinsplits,
            },
        }
        .encode()
    }

    /// Checks that `response` approves this key switch and not another, like the one before
    /// it. Proving a payment checks its signature.
    pub fn check(&self, response: &Response) -> Result<(), String> {
        let Response::KeySwitch { auth_proof } = response else {
            return Ok(());
        };
        let commitment = *self.tx.kind.commitment().ok_or("not a key switch")?;
        let proof = KeySwitchAuthProof::from_bytes(auth_proof.clone());
        KeySwitchAuthKey::new()?
            .verify(
                &KeyCommitment::from_bytes(commitment),
                &self.sighash,
                &proof,
            )
            .then_some(())
            .ok_or_else(|| "The signature is for another transaction".into())
    }

    /// The transaction with its proofs, once `response` approves it.
    pub fn prove(&self, response: Response, circuits: &Circuits) -> Result<Proven, String> {
        match response {
            Response::KeySwitch { auth_proof } => self.prove_key_switch(auth_proof, circuits),
            other => self.prove_payment(&self.authorization(other)?, circuits),
        }
    }

    /// The key switch with its authorization proof, the proofs of its old Orchard notes and
    /// a validity proof for each JoinSplit. The validity proofs come last because a node in
    /// the same process checks JoinSplits with the wallet's key.
    pub fn prove_key_switch(
        &self,
        auth_proof: Vec<u8>,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        let kind = Kind::KeySwitch {
            commitment: *self.tx.kind.commitment().ok_or("not a key switch")?,
            auth_proof,
        };
        let orchard = self.prove_orchard(circuits)?;
        let (extra, trapdoor) = self.opening.as_ref().ok_or("not a key switch")?;
        let mut proven = self.finish(kind, |witness, _| {
            circuits.prove_validity(witness, extra, trapdoor, self.sighash)
        })?;
        proven.compile_millis += orchard
            .iter()
            .map(|timed| timed.compile_millis)
            .sum::<u64>();
        proven.orchard_millis = orchard.iter().map(|timed| timed.millis).collect();
        if let Some(bundle) = &mut proven.tx.orchard {
            (bundle.proofs).extend(orchard.into_iter().map(|timed| timed.proof));
        }
        Ok(proven)
    }

    /// The proofs of a key switch's old Orchard notes, one after another. They need only the
    /// viewing key, so they authorize nothing.
    pub fn prove_orchard(&self, circuits: &Circuits) -> Result<Vec<Timed>, String> {
        let (extra, trapdoor) = self.opening.as_ref().ok_or("not a key switch")?;
        (self.orchard.iter())
            .map(|witness| circuits.prove_orchard(witness, extra, trapdoor, self.sighash))
            .collect()
    }

    /// The signature in the `response` to this payment. It covers all of its inputs.
    pub fn authorization(&self, response: Response) -> Result<BonsaiAuthorization, String> {
        let Response::Payment {
            public_key,
            signature,
        } = response
        else {
            return Err("unexpected response".into());
        };
        Ok(BonsaiAuthorization {
            public_key,
            signature: signature
                .try_into()
                .map_err(|_| "the Bonsai signature has the wrong length")?,
            inputs: self.tx.inputs(),
        })
    }

    /// The payment with a proof for each JoinSplit, which `authorization` signs.
    pub fn prove_payment(
        &self,
        authorization: &BonsaiAuthorization,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        self.finish(self.tx.kind.clone(), |witness, first_input| {
            circuits.prove_payment(witness, authorization, self.sighash, first_input)
        })
    }

    /// The transaction with `kind` and each JoinSplit's proof from `prove`, which takes its
    /// witness and the position of its first input. It makes them one after another, so a
    /// phone never holds more than one proof's memory.
    fn finish(
        &self,
        kind: Kind,
        prove: impl Fn(&Witness, u16) -> Result<Timed, String>,
    ) -> Result<Proven, String> {
        let mut proven = Proven {
            tx: self.tx.clone(),
            orchard_millis: Vec::new(),
            millis: Vec::new(),
            compile_millis: 0,
        };
        proven.tx.kind = kind;
        let mut first_input = 0;
        for built in &self.built {
            let timed = prove(&built.witness, first_input)?;
            first_input += built.inputs.len() as u16;
            proven.tx.proofs.push(timed.proof);
            proven.millis.push(timed.millis);
            proven.compile_millis += timed.compile_millis;
        }
        Ok(proven)
    }
}

/// A transaction with its proofs, and how long they took.
pub struct Proven {
    /// The transaction.
    pub tx: Transaction,
    /// Milliseconds to prove each spend of old Orchard notes.
    pub orchard_millis: Vec<u64>,
    /// Milliseconds to prove each JoinSplit.
    pub millis: Vec<u64>,
    /// Milliseconds spent compiling the statements, each unless the last proof used it.
    pub compile_millis: u64,
}

impl Profile {
    /// Builds a key switch of the Ironwood notes `inputs`, and of the old Orchard notes with
    /// the paths in `orchard`, which lead to its anchor. All of it goes to the wallet's new
    /// change address. See [`KeySwitchBatch`] for how many notes fit.
    pub fn key_switch(
        &self,
        target: Target,
        inputs: &[Input],
        orchard: Option<(RecoveryAnchor, &[OrchardRecoveryPath])>,
    ) -> Result<Prepared, String> {
        let mut witnesses = Vec::new();
        if let Some((anchor, paths)) = orchard {
            // Each proof makes the total of its notes public. Split them evenly, so that a
            // note left over from ten doesn't show its exact value.
            let proofs = paths.len().div_ceil(KEY_SWITCH_ORCHARD_INPUTS);
            for paths in paths.chunks(paths.len().div_ceil(proofs)) {
                let (old, rng) = (self.old.clone(), rand::rng());
                witnesses.push(KeySwitchOrchardWitness::new(old, anchor, paths, rng)?);
            }
        }
        let bundle = orchard.map(|(anchor, _)| OrchardBundle {
            spends: witnesses
                .iter()
                .map(|witness| OrchardSpend::new(&witness.nullifiers(), witness.value_balance()))
                .collect(),
            anchor: H32(anchor.to_bytes()),
            proofs: Vec::new(),
        });
        let mut prepared = self.key_switch_of(target, inputs, bundle)?;
        prepared.orchard = witnesses;
        Ok(prepared)
    }

    /// Builds a key switch of the Ironwood notes `inputs` and what `orchard` spends, as
    /// [`Self::key_switch`] does. The proofs of `orchard` are the caller's.
    pub fn key_switch_of(
        &self,
        target: Target,
        inputs: &[Input],
        orchard: Option<OrchardBundle>,
    ) -> Result<Prepared, String> {
        if inputs.is_empty() && orchard.is_none() {
            return Err("no notes to spend".into());
        }
        let change = self.new.address_at(0u32, Scope::Internal);
        let spends = orchard.iter().flat_map(|bundle| &bundle.spends);
        let batch = KeySwitchBatch {
            joinsplits: inputs.len().div_ceil(KEY_SWITCH_INPUTS).max(1),
            orchard: spends.clone().count(),
        };
        // The first JoinSplit takes what the old Orchard notes release, and pays the fee, so
        // no value balance shows what moves between the others.
        let mut released: u64 = spends.map(|spend| spend.value_balance as u64).sum();
        let mut fee = batch.fee();
        let alone = inputs.is_empty().then_some(inputs);
        let built = inputs.chunks(KEY_SWITCH_INPUTS).chain(alone).map(|inputs| {
            let amount = (total(inputs) + std::mem::take(&mut released))
                .checked_sub(std::mem::take(&mut fee))
                .ok_or("the first notes don't cover the fee")?;
            let outputs = [(change, amount, EMPTY_MEMO)];
            build_sized(
                (&self.old, &self.new),
                target,
                inputs,
                &outputs,
                Witness::KeySwitch,
            )
        });
        let built = built.collect::<Result<Vec<_>, String>>()?;
        let extra = KeyCommitmentExtra::for_key_switch(&built[0].inputs[0].nullifier(&self.old));
        let trapdoor = self.trapdoor(&extra);
        let kind = Kind::KeySwitch {
            commitment: KeyCommitment::derive(&self.old, &extra, &trapdoor).to_bytes(),
            auth_proof: Vec::new(),
        };
        let mut prepared = Prepared::new(target, built, kind, batch.fee());
        prepared.opening = Some((extra, trapdoor));
        prepared.tx.orchard = orchard;
        prepared.sighash = prepared.tx.sighash();
        Ok(prepared)
    }

    /// Builds a payment of `amount` to `recipient` with `memo` that spends all of `inputs`,
    /// with change if any is left. Each [`LARGEST`] of them take a JoinSplit, which balances
    /// on its own but for the fee, so no value balance shows what moves between them. The
    /// recipient then gets a note from each JoinSplit that the amount needs, the first with
    /// the memo.
    pub fn payment(
        &self,
        target: Target,
        inputs: &[Input],
        recipient: Address,
        amount: u64,
        memo: Memo,
    ) -> Result<Prepared, String> {
        let change = self.new.address_at(0u32, Scope::Internal);
        let whole_fee = payment_fee(inputs.len());
        if total(inputs) < amount + whole_fee {
            return Err("the notes don't cover the payment and its fee".into());
        }
        let (mut fee, mut left, mut memo) = (whole_fee, amount, Some(memo));
        let built = inputs.chunks(LARGEST).map(|inputs| {
            let held = total(inputs)
                .checked_sub(std::mem::take(&mut fee))
                .ok_or("the first notes don't cover the fee")?;
            let paid = left.min(held);
            left -= paid;
            let mut outputs = Vec::new();
            if paid > 0 {
                outputs.push((recipient, paid, memo.take().unwrap_or(EMPTY_MEMO)));
            }
            if held > paid {
                outputs.push((change, held - paid, EMPTY_MEMO));
            }
            self.joinsplit(target, inputs, &outputs)
        });
        let built = built.collect::<Result<Vec<_>, String>>()?;
        Ok(Prepared::new(target, built, Kind::Payment, whole_fee))
    }

    /// Builds the smallest payment JoinSplit that spends `inputs` and makes `outputs`.
    pub fn joinsplit(
        &self,
        target: Target,
        inputs: &[Input],
        outputs: &[(Address, u64, Memo)],
    ) -> Result<Built, String> {
        let keys = (&self.new, &self.new);
        match payment_size(inputs.len().max(outputs.len())) {
            2 => build_sized(keys, target, inputs, outputs, Witness::Two),
            _ => build_sized(keys, target, inputs, outputs, Witness::Five),
        }
    }
}

/// What a key switch takes: ten Ironwood notes to a JoinSplit and ten old Orchard notes to
/// each other proof, up to [`KEY_SWITCH_NOTES`] and [`KEY_SWITCH_PROOFS`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct KeySwitchBatch {
    /// Its JoinSplits, at least one, which old Orchard notes need too.
    pub joinsplits: usize,
    /// Its proofs of old Orchard notes.
    pub orchard: usize,
}

impl KeySwitchBatch {
    /// The next key switch of a wallet with this many notes at old addresses, in the
    /// Ironwood and the Orchard pool. The notes that don't fit take another.
    pub fn next(ironwood: usize, orchard: usize) -> Self {
        let joinsplits = ironwood
            .min(KEY_SWITCH_NOTES)
            .div_ceil(KEY_SWITCH_INPUTS)
            .max(1);
        Self {
            joinsplits,
            orchard: orchard
                .div_ceil(KEY_SWITCH_ORCHARD_INPUTS)
                .min(KEY_SWITCH_PROOFS - joinsplits),
        }
    }

    /// The most Ironwood notes it has room for.
    pub fn ironwood_notes(&self) -> usize {
        self.joinsplits * KEY_SWITCH_INPUTS
    }

    /// The most old Orchard notes it has room for.
    pub fn orchard_notes(&self) -> usize {
        self.orchard * KEY_SWITCH_ORCHARD_INPUTS
    }

    /// Its fee.
    pub fn fee(&self) -> u64 {
        minimum_fee(FeeInputs::KeySwitch {
            joinsplits: self.joinsplits,
            orchard_spends: self.orchard,
        })
    }
}

/// The fee of a payment that spends `notes` notes.
pub fn payment_fee(notes: usize) -> u64 {
    let rest = notes % LARGEST;
    let two = usize::from(rest > 0 && payment_size(rest) == 2);
    minimum_fee(FeeInputs::Payment {
        two,
        five: notes.div_ceil(LARGEST) - two,
    })
}

/// The fee of a transaction with these proofs: the least that nodes relay.
fn minimum_fee(proofs: FeeInputs) -> u64 {
    (proofs.minimum_fee())
        .expect("nodes relay every size the wallet builds")
        .into_u64()
}

/// How many notes the smallest payment JoinSplit with room for `notes` spends and makes, or
/// the largest if none has.
fn payment_size(notes: usize) -> usize {
    let size = PAYMENT_SIZES.into_iter().find(|&size| notes <= size);
    size.unwrap_or(LARGEST)
}

/// The total value of `inputs`.
fn total(inputs: &[Input]) -> u64 {
    inputs.iter().map(|input| input.note.value().inner()).sum()
}

/// Builds a JoinSplit that spends `N` notes under the first of `keys` and makes `M`.
/// Zero-value inputs and zero-value outputs to the first output's address fill the unused
/// slots. The wallet whose new addresses the second of `keys` views can recover its outputs.
/// `witness` names its size.
fn build_sized<const N: usize, const M: usize>(
    (fvk, new): (&FullViewingKey, &FullViewingKey),
    target: Target,
    inputs: &[Input],
    outputs: &[(Address, u64, Memo)],
    witness: fn(JoinSplitWitness<N, M>) -> Witness,
) -> Result<Built, String> {
    let mut rng = rand::rng();
    if outputs.len() > M {
        return Err("too many outputs".into());
    }
    let mut spent: Vec<_> = (inputs.iter())
        .map(|input| (input.note, input.path.clone()))
        .collect();
    while spent.len() < N {
        spent.push(JoinSplitWitness::<N, M>::dummy_input(fvk, &mut rng));
    }
    let notes = spent.iter().map(|(note, _)| *note).collect();
    let filler = outputs.first().ok_or("a JoinSplit needs an output")?.0;
    let outputs: [_; M] = std::array::from_fn(|index| {
        let filler = (filler, 0, EMPTY_MEMO);
        outputs.get(index).copied().unwrap_or(filler)
    });
    let made = outputs.map(|(address, value, _)| (address, NoteValue::from_raw(value)));
    let memos = outputs.map(|(.., memo)| memo);
    let built = JoinSplitWitness::<N, M>::new(
        fvk.clone(),
        RecoveryAnchor::from_bytes(target.anchor.0),
        spent.try_into().map_err(|_| "too many inputs")?,
        made,
        &mut rng,
    )?;
    Ok(Built {
        inputs: notes,
        outputs: built.output_notes().to_vec(),
        memos: memos.to_vec(),
        joinsplit: JoinSplit::new(
            &built.nullifiers(),
            built.value_balance(),
            (built.output_notes().iter().zip(&memos))
                .map(|(note, memo)| Output::encrypt(&ovk(new, note), note, memo))
                .collect::<Result<_, _>>()?,
        ),
        witness: witness(built),
    })
}
