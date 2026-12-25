//! The phone: a wallet that holds only the viewing key, `s` and the Bonsai public
//! key. It finds its notes by trial decryption, builds transactions, asks the
//! device to approve them and makes the JoinSplit proofs.

use orchard::{
    circuit::{
        BonsaiAuthorization, JoinSplitWitness, KeyCommitment, KeyCommitmentExtra,
        KeyCommitmentTrapdoor, RecoveryAnchor,
    },
    hardware_wallet::{bonsai_viewing_key, TrapdoorSecret, KEY_SWITCH_INPUTS},
    keys::{FullViewingKey, Scope},
    value::NoteValue,
    Address, Note,
};
use serde::{Deserialize, Serialize};
use zpq_blake2_160::v2::PUBLIC_KEY_BYTES;

use crate::{
    chain::Chain,
    circuits::{Circuits, Timed, Witness},
    config::{EXPIRY_DELTA, FEE, KEY_SWITCH_NOTES, PAYMENT_SIZES},
    tx::{hex_bytes, ovk, JoinSplit, Kind, Output, Transaction, H32},
    wire::{self, Draft, Request, Response},
};

/// What the phone learns from the device.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Keys {
    /// The full viewing key of the old addresses.
    #[serde(with = "hex_bytes")]
    pub fvk: [u8; 96],
    /// The secret `s` that each key switch's trapdoor `r` comes from.
    #[serde(with = "hex_bytes")]
    pub secret: [u8; 32],
    /// The device's Bonsai public key, which the new addresses commit to.
    #[serde(with = "hex_bytes")]
    pub public_key: [u8; PUBLIC_KEY_BYTES],
}

/// A note of this wallet.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct OwnedNote {
    /// Its tree position.
    pub position: u32,
    /// The block that added it.
    pub height: u32,
    /// The note, as [`wire::note_bytes`].
    #[serde(with = "hex_bytes")]
    pub note: Vec<u8>,
    /// Whether it is at an old address, so only a key switch can spend it. A payment
    /// spends the others.
    pub old: bool,
    /// Whether the chain has its nullifier.
    pub spent: bool,
}

impl OwnedNote {
    /// The note.
    pub fn note(&self) -> Note {
        wire::note_from_bytes(&self.note).expect("stored notes parse")
    }

    /// Its value.
    fn value(&self) -> u64 {
        self.note().value().inner()
    }
}

/// A JoinSplit ready to prove, zero-value notes in its unused slots included.
#[derive(Debug)]
pub struct Built {
    /// The notes it spends.
    pub inputs: Vec<Note>,
    /// The notes it makes.
    pub outputs: Vec<Note>,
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
    /// The transaction, with no proof yet.
    pub tx: Transaction,
    /// Its SigHash, which the device computes too.
    pub sighash: [u8; 32],
    /// What opens a key switch's C beside the keys: its `extra` and its trapdoor `r`.
    pub opening: Option<(KeyCommitmentExtra, KeyCommitmentTrapdoor)>,
    /// The notes it spends.
    pub inputs: Vec<OwnedNote>,
}

impl Prepared {
    /// Builds the transaction of `kind` with the JoinSplits `built`, at the chain's next
    /// height.
    pub fn new(chain: &Chain, built: Vec<Built>, inputs: Vec<OwnedNote>, kind: Kind) -> Self {
        let tx = Transaction {
            expiry_height: chain.height() + EXPIRY_DELTA,
            fee: FEE,
            kind,
            joinsplits: built.iter().map(|built| built.joinsplit.clone()).collect(),
            anchor: chain.anchor(),
            proofs: Vec::new(),
        };
        Self {
            sighash: tx.sighash(),
            built,
            tx,
            opening: None,
            inputs,
        }
    }

    /// The request the device reviews.
    pub fn request(&self) -> Vec<u8> {
        let output = |note: &Note| {
            (
                note.recipient(),
                note.value().inner(),
                *note.rseed().as_bytes(),
            )
        };
        let joinsplits = self.built.iter().map(|built| Draft {
            inputs: built.inputs.clone(),
            outputs: built.outputs.iter().map(output).collect(),
        });
        let joinsplits = joinsplits.collect();
        let transaction = self.tx.with_payload_hashes().encode();
        match self.tx.kind {
            Kind::KeySwitch { .. } => Request::KeySwitch {
                transaction,
                joinsplits,
            },
            Kind::Payment => Request::Payment {
                transaction,
                joinsplits,
            },
        }
        .encode()
    }

    /// The transaction with its proofs, once the device's `response` approves it.
    pub fn prove(&self, response: Response, circuits: &Circuits) -> Result<Proven, String> {
        match response {
            Response::KeySwitch { auth_proof } => self.prove_key_switch(auth_proof, circuits),
            other => self.prove_payment(&authorization(other)?, circuits),
        }
    }

    /// The key switch with its authorization proof and a validity proof for each
    /// JoinSplit.
    pub fn prove_key_switch(
        &self,
        auth_proof: Vec<u8>,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        let kind = Kind::KeySwitch {
            commitment: *self.tx.kind.commitment().ok_or("not a key switch")?,
            auth_proof,
        };
        let (extra, trapdoor) = self.opening.as_ref().ok_or("not a key switch")?;
        self.finish(kind, |witness| {
            circuits.prove_validity(witness, extra, trapdoor, self.sighash)
        })
    }

    /// The payment with a proof for each JoinSplit, which `authorization` signs.
    pub fn prove_payment(
        &self,
        authorization: &BonsaiAuthorization,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        self.finish(self.tx.kind.clone(), |witness| {
            circuits.prove_payment(witness, authorization, self.sighash)
        })
    }

    /// The transaction with `kind` and each JoinSplit's proof from `prove`. It makes them
    /// one after another, so a phone never holds more than one proof's memory.
    fn finish(
        &self,
        kind: Kind,
        prove: impl Fn(&Witness) -> Result<Timed, String>,
    ) -> Result<Proven, String> {
        let mut proven = Proven {
            tx: self.tx.clone(),
            millis: Vec::new(),
            compile_millis: 0,
        };
        proven.tx.kind = kind;
        for built in &self.built {
            let timed = prove(&built.witness)?;
            proven.tx.proofs.push(timed.proof);
            proven.millis.push(timed.millis);
            proven.compile_millis += timed.compile_millis;
        }
        Ok(proven)
    }
}

/// The signature in the device's `response` to a payment.
pub fn authorization(response: Response) -> Result<BonsaiAuthorization, String> {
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
    })
}

/// A transaction with its proofs, and how long they took.
pub struct Proven {
    /// The transaction.
    pub tx: Transaction,
    /// Milliseconds to prove each JoinSplit.
    pub millis: Vec<u64>,
    /// Milliseconds spent compiling the statement, if the last proof used another.
    pub compile_millis: u64,
}

/// The phone's wallet state. Alice's software wallet keeps the same.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Phone {
    /// The keys from the device, once shared.
    pub keys: Option<Keys>,
    /// Every nonzero note it found, in tree order.
    pub notes: Vec<OwnedNote>,
    /// How many chain outputs it has tried.
    scanned: usize,
    /// The block height of its first key switch.
    pub switch_height: Option<u32>,
}

impl Phone {
    /// The keys, or an error before the device shared them.
    pub fn keys(&self) -> Result<&Keys, String> {
        self.keys
            .as_ref()
            .ok_or_else(|| "the device hasn't shared its keys yet".into())
    }

    /// The viewing key of the old addresses.
    pub fn old_fvk(&self) -> Result<FullViewingKey, String> {
        FullViewingKey::from_bytes(&self.keys()?.fvk).ok_or_else(|| "invalid viewing key".into())
    }

    /// The viewing key of the new addresses, which commit to the Bonsai public key.
    pub fn new_fvk(&self) -> Result<FullViewingKey, String> {
        bonsai_viewing_key(&self.old_fvk()?, &self.keys()?.public_key)
            .ok_or_else(|| "no viewing key for this wallet".into())
    }

    /// The trapdoor `r` of the key commitment to `extra`.
    pub fn trapdoor(&self, extra: &KeyCommitmentExtra) -> Result<KeyCommitmentTrapdoor, String> {
        Ok(TrapdoorSecret::from_bytes(self.keys()?.secret).trapdoor(extra))
    }

    /// The address this wallet gave out before its key switch.
    pub fn old_address(&self) -> Result<Address, String> {
        Ok(self.old_fvk()?.address_at(0u32, Scope::External))
    }

    /// The wallet's new receive address at diversifier index `index`.
    pub fn new_address(&self, index: u32) -> Result<Address, String> {
        Ok(self.new_fvk()?.address_at(index, Scope::External))
    }

    /// Stores the keys from an export response.
    pub fn accept_export(&mut self, response: &[u8]) -> Result<(), String> {
        match Response::decode(response)? {
            Response::Export {
                fvk,
                secret,
                public_key,
            } => {
                self.keys = Some(Keys {
                    fvk,
                    secret,
                    public_key,
                });
                Ok(())
            }
            Response::Rejected => Err("rejected on the device".into()),
            _ => Err("unexpected response".into()),
        }
    }

    /// Trial-decrypts the outputs added since the last scan with both viewing keys, and
    /// marks spent notes.
    pub fn scan(&mut self, chain: &Chain) {
        let (Ok(old_fvk), Ok(new_fvk)) = (self.old_fvk(), self.new_fvk()) else {
            return;
        };
        for output in &chain.outputs[self.scanned..] {
            for (fvk, old) in [(&old_fvk, true), (&new_fvk, false)] {
                let found = output.output.decrypt(fvk, &output.rho.0);
                let Some((note, _)) = found.filter(|(note, _)| note.value().inner() > 0) else {
                    continue;
                };
                self.notes.push(OwnedNote {
                    position: output.position,
                    height: output.height,
                    note: wire::note_bytes(&note),
                    old,
                    spent: false,
                });
            }
        }
        self.scanned = chain.outputs.len();
        for owned in &mut self.notes {
            let fvk = if owned.old { &old_fvk } else { &new_fvk };
            let nullifier = H32(owned.note().nullifier(fvk).to_bytes());
            owned.spent = chain.nullifiers.contains(&nullifier);
        }
    }

    /// The unspent notes at old addresses, or at new ones if not `old`, newest first.
    pub fn unspent(&self, old: bool) -> Vec<OwnedNote> {
        let unspent = self.notes.iter().rev();
        unspent
            .filter(|owned| !owned.spent && owned.old == old)
            .cloned()
            .collect()
    }

    /// The unspent balance at old and new addresses.
    pub fn balance(&self) -> u64 {
        total(&self.unspent(true)) + total(&self.unspent(false))
    }

    /// Unspent notes at new addresses, newest first, worth at least `target`, that fit
    /// one JoinSplit.
    fn select(&self, target: u64) -> Result<Vec<OwnedNote>, String> {
        let mut picked = Vec::new();
        for owned in self.unspent(false).into_iter().take(LARGEST) {
            if total(&picked) >= target {
                break;
            }
            picked.push(owned);
        }
        if total(&picked) < target {
            return Err(format!(
                "{LARGEST} notes at new addresses can't cover {}: one JoinSplit spends at most {LARGEST}",
                crate::zec(i128::from(target))
            ));
        }
        Ok(picked)
    }

    /// The `count` smallest unspent notes at new addresses, the newest of equal ones
    /// first.
    pub fn smallest(&self, count: usize) -> Result<Vec<OwnedNote>, String> {
        let mut unspent = self.unspent(false);
        if unspent.len() < count {
            return Err(format!(
                "the wallet has {} unspent notes at new addresses, not {count}",
                unspent.len()
            ));
        }
        unspent.sort_by_key(OwnedNote::value);
        unspent.truncate(count);
        Ok(unspent)
    }

    /// Builds a key switch of the notes at old addresses, up to [`KEY_SWITCH_NOTES`]. It
    /// moves them to the wallet's new change address, ten to a JoinSplit.
    pub fn key_switch(&self, chain: &Chain) -> Result<Prepared, String> {
        let (old, new) = (self.old_fvk()?, self.new_fvk()?);
        let change = new.address_at(0u32, Scope::Internal);
        let mut inputs = self.unspent(true);
        // The first JoinSplit pays the fee, so it takes the largest notes.
        inputs.sort_by_key(|owned| std::cmp::Reverse(owned.value()));
        inputs.truncate(KEY_SWITCH_NOTES);
        let built = build_all(&inputs, KEY_SWITCH_INPUTS, |inputs, amount| {
            let outputs = [(change, amount)];
            build_sized(&old, &new, chain, inputs, &outputs, Witness::KeySwitch)
        })?;
        let extra = KeyCommitmentExtra::for_key_switch(&built[0].inputs[0].nullifier(&old));
        let trapdoor = self.trapdoor(&extra)?;
        let kind = Kind::KeySwitch {
            commitment: KeyCommitment::derive(&old, &extra, &trapdoor).to_bytes(),
            auth_proof: Vec::new(),
        };
        Ok(Prepared {
            opening: Some((extra, trapdoor)),
            ..Prepared::new(chain, built, inputs, kind)
        })
    }

    /// Builds a payment of `amount` to `recipient`, spending the newest notes first.
    pub fn payment(
        &self,
        chain: &Chain,
        recipient: Address,
        amount: u64,
    ) -> Result<Prepared, String> {
        let inputs = self.select(amount + FEE)?;
        self.payment_from(chain, inputs, recipient, amount)
    }

    /// Builds a payment of `amount` to `recipient` that spends `inputs`, with change
    /// if any is left.
    pub fn payment_from(
        &self,
        chain: &Chain,
        inputs: Vec<OwnedNote>,
        recipient: Address,
        amount: u64,
    ) -> Result<Prepared, String> {
        let fvk = self.new_fvk()?;
        let change = fvk.address_at(0u32, Scope::Internal);
        let rest = total(&inputs)
            .checked_sub(amount + FEE)
            .ok_or("the notes don't cover the payment and its fee")?;
        let mut outputs = vec![(recipient, amount)];
        if rest > 0 {
            outputs.push((change, rest));
        }
        let built = build(&fvk, chain, &inputs, &outputs)?;
        Ok(Prepared::new(chain, vec![built], inputs, Kind::Payment))
    }

    /// Builds a payment to `recipient` of all that `inputs` hold but the fee, with a
    /// JoinSplit for every [`LARGEST`] of them.
    pub fn payment_of_all(
        &self,
        chain: &Chain,
        inputs: Vec<OwnedNote>,
        recipient: Address,
    ) -> Result<Prepared, String> {
        let fvk = self.new_fvk()?;
        let built = build_all(&inputs, LARGEST, |inputs, amount| {
            build(&fvk, chain, inputs, &[(recipient, amount)])
        })?;
        Ok(Prepared::new(chain, built, inputs, Kind::Payment))
    }
}

/// The total value of `notes`.
pub fn total(notes: &[OwnedNote]) -> u64 {
    notes.iter().map(OwnedNote::value).sum()
}

/// The largest payment JoinSplit, which bounds how many notes a payment of one JoinSplit
/// spends.
pub const LARGEST: usize = PAYMENT_SIZES[PAYMENT_SIZES.len() - 1];

/// Builds a JoinSplit with `build` for every `most` of `inputs`, which gets the notes and
/// the amount its outputs share. Each passes on all that its own notes hold and only the
/// first releases the fee, so no value balance shows what moves between them.
fn build_all(
    inputs: &[OwnedNote],
    most: usize,
    build: impl Fn(&[OwnedNote], u64) -> Result<Built, String>,
) -> Result<Vec<Built>, String> {
    if inputs.is_empty() {
        return Err("no notes to spend".into());
    }
    let mut fee = FEE;
    let mut built = Vec::new();
    for inputs in inputs.chunks(most) {
        let amount = total(inputs)
            .checked_sub(std::mem::take(&mut fee))
            .ok_or("the first notes don't cover the fee")?;
        built.push(build(inputs, amount)?);
    }
    Ok(built)
}

/// Builds the smallest payment JoinSplit from the new addresses of `fvk` that holds
/// `inputs` and `outputs`, see [`build_sized`].
pub fn build(
    fvk: &FullViewingKey,
    chain: &Chain,
    inputs: &[OwnedNote],
    outputs: &[(Address, u64)],
) -> Result<Built, String> {
    match inputs.len().max(outputs.len()) {
        0..=2 => build_sized(fvk, fvk, chain, inputs, outputs, Witness::Two),
        3..=5 => build_sized(fvk, fvk, chain, inputs, outputs, Witness::Five),
        notes => Err(format!("no JoinSplit holds {notes} notes")),
    }
}

/// Builds a JoinSplit that spends `N` notes under `fvk` and makes `M`, at the current
/// anchor. Zero-value inputs and zero-value outputs to the first output's address fill
/// the unused slots. The wallet whose new addresses `new` views can recover its outputs.
/// `witness` names its size.
fn build_sized<const N: usize, const M: usize>(
    fvk: &FullViewingKey,
    new: &FullViewingKey,
    chain: &Chain,
    inputs: &[OwnedNote],
    outputs: &[(Address, u64)],
    witness: fn(JoinSplitWitness<N, M>) -> Witness,
) -> Result<Built, String> {
    let mut rng = rand::rng();
    let mut spent = Vec::new();
    for owned in inputs {
        let note = owned.note();
        let path = chain.path(owned.position, &note);
        spent.push((note, path.ok_or("note not in the tree")?));
    }
    while spent.len() < N {
        spent.push(JoinSplitWitness::<N, M>::dummy_input(fvk, &mut rng));
    }
    let notes = spent.iter().map(|(note, _)| *note).collect();
    let filler = outputs.first().ok_or("a JoinSplit needs an output")?.0;
    let made = std::array::from_fn(|index| {
        let (address, value) = outputs.get(index).copied().unwrap_or((filler, 0));
        (address, NoteValue::from_raw(value))
    });
    let built = JoinSplitWitness::<N, M>::new(
        fvk.clone(),
        RecoveryAnchor::from_bytes(chain.anchor().0),
        spent.try_into().map_err(|_| "too many inputs")?,
        made,
        &mut rng,
    )?;
    Ok(Built {
        inputs: notes,
        outputs: built.output_notes().to_vec(),
        joinsplit: JoinSplit::new(
            &built.nullifiers(),
            built.value_balance(),
            (built.output_notes().iter())
                .map(|note| Output::encrypt(&ovk(new, note), note))
                .collect::<Result<_, _>>()?,
        ),
        witness: witness(built),
    })
}

/// 32 random bytes.
pub fn random() -> [u8; 32] {
    let mut bytes = [0; 32];
    getrandom::getrandom(&mut bytes).expect("OS randomness");
    bytes
}
