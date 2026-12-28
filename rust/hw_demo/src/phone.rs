//! The phone: a wallet that holds only the viewing key, `s` and the Bonsai public
//! key. It finds its notes by trial decryption, builds transactions, asks the
//! device to approve them and makes the JoinSplit proofs.

use orchard::{
    circuit::{
        ironwood_joinsplit::{BonsaiAuthorization, JoinSplitWitness},
        KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor, KeySwitchOrchardWitness,
        RecoveryAnchor,
    },
    hardware_wallet::{
        bonsai_viewing_key, TrapdoorSecret, KEY_SWITCH_INPUTS, KEY_SWITCH_ORCHARD_INPUTS,
    },
    keys::{FullViewingKey, Scope},
    note_encryption::OrchardDomain,
    value::NoteValue,
    Address, Note,
};
use serde::{Deserialize, Serialize};
use zcash_note_encryption::try_compact_note_decryption;
use zcash_primitives::transaction::v7::bonsai_joinsplit::minimum_fee;
use zpq_blake2_144::PUBLIC_KEY_BYTES;

use crate::{
    chain::Chain,
    circuits::{Circuits, Timed, Witness},
    config::{EXPIRY_DELTA, KEY_SWITCH_NOTES, KEY_SWITCH_PROOFS, PAYMENT_SIZES},
    tx::{
        hex_bytes, ovk, JoinSplit, Kind, Memo, OrchardBundle, OrchardSpend, Output, Transaction,
        EMPTY_MEMO, H32,
    },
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

/// A note of this wallet in the closed Orchard pool, at an old address. Only a key switch
/// can spend it. The rest of it is in its ciphertext on the chain, which the proof opens.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct OrchardNote {
    /// Its position in the pool's tree.
    pub position: u32,
    /// Its value.
    pub value: u64,
    /// Its nullifier.
    nullifier: H32,
    /// Whether the chain has its nullifier.
    pub spent: bool,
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
    /// The Ironwood notes it spends.
    pub inputs: Vec<OwnedNote>,
}

impl Prepared {
    /// Builds the transaction of `kind` with the JoinSplits `built`, which release `fee`, at
    /// the chain's next height.
    pub fn new(
        chain: &Chain,
        built: Vec<Built>,
        inputs: Vec<OwnedNote>,
        kind: Kind,
        fee: u64,
    ) -> Self {
        let tx = Transaction {
            expiry_height: chain.height() + EXPIRY_DELTA,
            fee,
            kind,
            orchard: None,
            joinsplits: built.iter().map(|built| built.joinsplit.clone()).collect(),
            anchor: chain.anchor(),
            proofs: Vec::new(),
        };
        Self {
            sighash: tx.sighash(),
            built,
            orchard: Vec::new(),
            tx,
            opening: None,
            inputs,
        }
    }

    /// The request the device reviews.
    pub fn request(&self) -> Vec<u8> {
        let output = |(note, memo): (&Note, &Memo)| {
            (
                note.recipient(),
                note.value().inner(),
                *note.rseed().as_bytes(),
                *memo,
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

    /// The transaction with its proofs, once the device's `response` approves it.
    pub fn prove(&self, response: Response, circuits: &Circuits) -> Result<Proven, String> {
        match response {
            Response::KeySwitch { auth_proof } => self.prove_key_switch(auth_proof, circuits),
            other => self.prove_payment(&authorization(other)?, circuits),
        }
    }

    /// The key switch with its authorization proof, the proofs of its old Orchard notes and
    /// a validity proof for each JoinSplit. The validity proofs come last because the node
    /// checks JoinSplits with the wallet's key.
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
        let mut proven = self.finish(kind, |witness| {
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
            orchard_millis: Vec::new(),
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
    /// Milliseconds to prove each spend of old Orchard notes.
    pub orchard_millis: Vec<u64>,
    /// Milliseconds to prove each JoinSplit.
    pub millis: Vec<u64>,
    /// Milliseconds spent compiling the statements, each unless the last proof used it.
    pub compile_millis: u64,
}

/// The phone's wallet state. Alice's software wallet keeps the same.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Phone {
    /// The keys from the device, once shared.
    pub keys: Option<Keys>,
    /// Every nonzero note it found, in tree order.
    pub notes: Vec<OwnedNote>,
    /// Every nonzero note it found in the Orchard pool, in tree order.
    pub orchard: Vec<OrchardNote>,
    /// How many chain outputs it has tried.
    scanned: usize,
    /// How many actions of the Orchard pool it has tried.
    scanned_orchard: usize,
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

    /// Trial-decrypts the outputs added since the last scan with both viewing keys, and the
    /// Orchard pool's actions with the old one, and marks spent notes.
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
        let ivks = [Scope::External, Scope::Internal].map(|scope| old_fvk.to_ivk(scope).prepare());
        for (position, action) in (0..).zip(&chain.orchard).skip(self.scanned_orchard) {
            let action = action.compact();
            let domain = OrchardDomain::for_compact_action(&action);
            let mut found =
                (ivks.iter()).filter_map(|ivk| try_compact_note_decryption(&domain, ivk, &action));
            let Some((note, _)) = found.next().filter(|(note, _)| note.value().inner() > 0) else {
                continue;
            };
            self.orchard.push(OrchardNote {
                position,
                value: note.value().inner(),
                nullifier: H32(note.nullifier(&old_fvk).to_bytes()),
                spent: false,
            });
        }
        self.scanned_orchard = chain.orchard.len();
        for note in &mut self.orchard {
            note.spent = chain.orchard_nullifiers.contains(&note.nullifier);
        }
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

    /// The unspent notes in the Orchard pool, the largest first.
    pub fn unspent_orchard(&self) -> Vec<OrchardNote> {
        let unspent = self.orchard.iter().filter(|note| !note.spent);
        let mut unspent: Vec<_> = unspent.cloned().collect();
        unspent.sort_by_key(|note| std::cmp::Reverse(note.value));
        unspent
    }

    /// The unspent balance at old addresses, in both pools.
    pub fn old_balance(&self) -> u64 {
        let orchard = self.unspent_orchard();
        total(&self.unspent(true)) + orchard.iter().map(|note| note.value).sum::<u64>()
    }

    /// The unspent balance at old and new addresses.
    pub fn balance(&self) -> u64 {
        self.old_balance() + total(&self.unspent(false))
    }

    /// Unspent notes at new addresses, newest first, worth at least `amount` and the fee of
    /// the smallest JoinSplit that fits them.
    fn select(&self, amount: u64) -> Result<Vec<OwnedNote>, String> {
        for size in PAYMENT_SIZES {
            let target = amount + fee(&[size], 0);
            let mut picked = Vec::new();
            for owned in self.unspent(false).into_iter().take(size) {
                picked.push(owned);
                if total(&picked) >= target {
                    return Ok(picked);
                }
            }
        }
        Err(format!(
            "{LARGEST} notes at new addresses can't cover {} and its fee: one JoinSplit spends at most {LARGEST}",
            crate::zec(i128::from(amount))
        ))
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

    /// Builds a key switch of the notes at old addresses. It moves up to [`KEY_SWITCH_NOTES`]
    /// Ironwood notes to the wallet's new change address, ten to a JoinSplit, and as many old
    /// Orchard notes, ten to a proof, as [`KEY_SWITCH_PROOFS`] leaves room for.
    pub fn key_switch(&self, chain: &Chain) -> Result<Prepared, String> {
        let mut inputs = self.unspent(true);
        // The first JoinSplit pays the fee, so it takes the largest notes.
        inputs.sort_by_key(|owned| std::cmp::Reverse(owned.value()));
        inputs.truncate(KEY_SWITCH_NOTES);
        let joinsplits = inputs.len().div_ceil(KEY_SWITCH_INPUTS).max(1);
        let mut orchard = Vec::new();
        let tree = chain.orchard_tree();
        if let Some(tree) = &tree {
            let notes = self.unspent_orchard();
            let proofs = notes.chunks(KEY_SWITCH_ORCHARD_INPUTS);
            for notes in proofs.take(KEY_SWITCH_PROOFS - joinsplits) {
                let paths = notes.iter().map(|note| tree.path(note.position));
                let paths = paths.collect::<Option<Vec<_>>>();
                orchard.push(KeySwitchOrchardWitness::new(
                    self.old_fvk()?,
                    tree.anchor(),
                    &paths.ok_or("note not in the Orchard tree")?,
                    rand::rng(),
                )?);
            }
        }
        let spend = |witness: &KeySwitchOrchardWitness| {
            OrchardSpend::new(&witness.nullifiers(), witness.value_balance())
        };
        let bundle = (tree.filter(|_| !orchard.is_empty())).map(|tree| OrchardBundle {
            spends: orchard.iter().map(spend).collect(),
            anchor: H32(tree.anchor().to_bytes()),
            proofs: Vec::new(),
        });
        let mut prepared = self.key_switch_of(chain, inputs, bundle)?;
        prepared.orchard = orchard;
        Ok(prepared)
    }

    /// Builds a key switch of the Ironwood notes `inputs` and what `orchard` spends, all to
    /// the wallet's new change address. The proofs of `orchard` are the caller's.
    pub fn key_switch_of(
        &self,
        chain: &Chain,
        inputs: Vec<OwnedNote>,
        orchard: Option<OrchardBundle>,
    ) -> Result<Prepared, String> {
        let (old, new) = (self.old_fvk()?, self.new_fvk()?);
        let change = new.address_at(0u32, Scope::Internal);
        let released = orchard.iter().flat_map(|bundle| &bundle.spends);
        let released = released.map(|spend| spend.value_balance as u64).sum();
        let joinsplits = inputs.len().div_ceil(KEY_SWITCH_INPUTS).max(1);
        let spends = orchard.as_ref().map_or(0, |bundle| bundle.spends.len());
        let fee = fee(&vec![KEY_SWITCH_INPUTS; joinsplits], spends);
        let built = build_all(
            &inputs,
            KEY_SWITCH_INPUTS,
            released,
            fee,
            |inputs, amount| {
                let outputs = [(change, amount, EMPTY_MEMO)];
                build_sized(&old, &new, chain, inputs, &outputs, Witness::KeySwitch)
            },
        )?;
        let extra = KeyCommitmentExtra::for_key_switch(&built[0].inputs[0].nullifier(&old));
        let trapdoor = self.trapdoor(&extra)?;
        let kind = Kind::KeySwitch {
            commitment: KeyCommitment::derive(&old, &extra, &trapdoor).to_bytes(),
            auth_proof: Vec::new(),
        };
        let mut prepared = Prepared::new(chain, built, inputs, kind, fee);
        prepared.opening = Some((extra, trapdoor));
        prepared.tx.orchard = orchard;
        prepared.sighash = prepared.tx.sighash();
        Ok(prepared)
    }

    /// Builds a payment of `amount` to `recipient` with `memo`, spending the newest notes
    /// first.
    pub fn payment(
        &self,
        chain: &Chain,
        recipient: Address,
        amount: u64,
        memo: Memo,
    ) -> Result<Prepared, String> {
        let inputs = self.select(amount)?;
        self.payment_from(chain, inputs, recipient, amount, memo)
    }

    /// Builds a payment of `amount` to `recipient` with `memo` that spends `inputs`, with
    /// change if any is left.
    pub fn payment_from(
        &self,
        chain: &Chain,
        inputs: Vec<OwnedNote>,
        recipient: Address,
        amount: u64,
        memo: Memo,
    ) -> Result<Prepared, String> {
        let fvk = self.new_fvk()?;
        let change = fvk.address_at(0u32, Scope::Internal);
        // The payment and its change never need more room than the smallest size has.
        let fee = fee(&[payment_size(inputs.len())?], 0);
        let rest = total(&inputs)
            .checked_sub(amount + fee)
            .ok_or("the notes don't cover the payment and its fee")?;
        let mut outputs = vec![(recipient, amount, memo)];
        if rest > 0 {
            outputs.push((change, rest, EMPTY_MEMO));
        }
        let built = build(&fvk, chain, &inputs, &outputs)?;
        Ok(Prepared::new(
            chain,
            vec![built],
            inputs,
            Kind::Payment,
            fee,
        ))
    }

    /// Builds a payment to `recipient` of all that `inputs` hold but the fee, with a
    /// JoinSplit for every [`LARGEST`] of them.
    pub fn payment_of_all(
        &self,
        chain: &Chain,
        inputs: Vec<OwnedNote>,
        recipient: Address,
    ) -> Result<Prepared, String> {
        if inputs.is_empty() {
            return Err("no notes to spend".into());
        }
        let fvk = self.new_fvk()?;
        let sizes = inputs.chunks(LARGEST);
        let sizes = sizes.map(|inputs| payment_size(inputs.len()));
        let fee = fee(&sizes.collect::<Result<Vec<_>, _>>()?, 0);
        let built = build_all(&inputs, LARGEST, 0, fee, |inputs, amount| {
            build(&fvk, chain, inputs, &[(recipient, amount, EMPTY_MEMO)])
        })?;
        Ok(Prepared::new(chain, built, inputs, Kind::Payment, fee))
    }
}

/// The total value of `notes`.
pub fn total(notes: &[OwnedNote]) -> u64 {
    notes.iter().map(OwnedNote::value).sum()
}

/// The largest payment JoinSplit, which bounds how many notes a payment of one JoinSplit
/// spends.
pub const LARGEST: usize = PAYMENT_SIZES[PAYMENT_SIZES.len() - 1];

/// The fee of a transaction with a JoinSplit for each of `joinsplits`, its number of inputs,
/// and `orchard` proofs of old Orchard notes: the least that nodes relay.
pub fn fee(joinsplits: &[usize], orchard: usize) -> u64 {
    minimum_fee(joinsplits, orchard)
        .expect("nodes relay every size the wallet builds")
        .into_u64()
}

/// How many notes the smallest payment JoinSplit with room for `notes` spends and makes.
fn payment_size(notes: usize) -> Result<usize, String> {
    let size = PAYMENT_SIZES.into_iter().find(|&size| notes <= size);
    size.ok_or_else(|| format!("no JoinSplit holds {notes} notes"))
}

/// Builds a JoinSplit with `build` for every `most` of `inputs`, which gets the notes and
/// the amount its outputs share. Each passes on all that its own notes hold. Only the first
/// releases the `fee`, and takes the `orchard` zatoshis that a key switch's Orchard notes
/// release, so no value balance shows what moves between them.
fn build_all(
    inputs: &[OwnedNote],
    most: usize,
    orchard: u64,
    fee: u64,
    build: impl Fn(&[OwnedNote], u64) -> Result<Built, String>,
) -> Result<Vec<Built>, String> {
    if inputs.is_empty() && orchard == 0 {
        return Err("no notes to spend".into());
    }
    let (mut fee, mut orchard) = (fee, orchard);
    let mut built = Vec::new();
    // Orchard notes alone still need a JoinSplit to go to, which spends none of its own.
    let alone = inputs.is_empty().then_some(inputs);
    for inputs in inputs.chunks(most).chain(alone) {
        let amount = (total(inputs) + std::mem::take(&mut orchard))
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
    outputs: &[(Address, u64, Memo)],
) -> Result<Built, String> {
    match payment_size(inputs.len().max(outputs.len()))? {
        2 => build_sized(fvk, fvk, chain, inputs, outputs, Witness::Two),
        _ => build_sized(fvk, fvk, chain, inputs, outputs, Witness::Five),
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
    outputs: &[(Address, u64, Memo)],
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
    let outputs: [_; M] = std::array::from_fn(|index| {
        let filler = (filler, 0, EMPTY_MEMO);
        outputs.get(index).copied().unwrap_or(filler)
    });
    let made = outputs.map(|(address, value, _)| (address, NoteValue::from_raw(value)));
    let memos = outputs.map(|(.., memo)| memo);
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

/// 32 random bytes.
pub fn random() -> [u8; 32] {
    let mut bytes = [0; 32];
    getrandom::getrandom(&mut bytes).expect("OS randomness");
    bytes
}
