//! The phone: a wallet that holds only the viewing key, `r` and the Bonsai public
//! key. It finds its notes by trial decryption, builds transactions, asks the
//! device to approve them and makes the JoinSplit proofs.

use std::time::Instant;

use orchard::{
    circuit::{
        hardware_wallet::{JoinSplitWitness, PaymentAuthorization, TreePath},
        KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor,
    },
    hardware_wallet::JOINSPLIT_SIZES,
    keys::{FullViewingKey, Scope},
    Address, Note,
};
use serde::{Deserialize, Serialize};

use crate::{
    chain::Chain,
    config::{BONSAI_PROFILE, EXPIRY_DELTA, FEE},
    tx::{hex_bytes, JoinSplit, Kind, Transaction, H32},
    wire::{self, Draft, Request, Response},
    Circuits,
};

/// What the phone learns from the device.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Keys {
    /// The full viewing key.
    #[serde(with = "hex_bytes")]
    pub fvk: [u8; 96],
    /// The key commitment trapdoor `r`.
    #[serde(with = "hex_bytes")]
    pub trapdoor: [u8; 32],
    /// The device's Bonsai public key.
    #[serde(with = "hex_bytes")]
    pub public_key: Vec<u8>,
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
    /// Whether the chain has its nullifier.
    pub spent: bool,
}

impl OwnedNote {
    /// The note.
    pub fn note(&self) -> Note {
        wire::note_from_bytes(&self.note).expect("stored notes parse")
    }
}

/// The notes one viewing key found on chain.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Notes {
    /// Every nonzero note found, in tree order.
    pub found: Vec<OwnedNote>,
    /// How many chain outputs it has tried.
    pub scanned: usize,
}

impl Notes {
    /// Trial-decrypts the outputs added since the last scan with `fvk`, and marks
    /// spent notes.
    pub fn scan(&mut self, fvk: &FullViewingKey, chain: &Chain) {
        for output in &chain.outputs[self.scanned..] {
            if let Some((note, _)) = output.output.decrypt(fvk, &output.rho.0) {
                if note.value().inner() > 0 {
                    self.found.push(OwnedNote {
                        position: output.position,
                        height: output.height,
                        note: wire::note_bytes(&note),
                        spent: false,
                    });
                }
            }
        }
        self.scanned = chain.outputs.len();
        for owned in &mut self.found {
            let nullifier = H32(owned.note().nullifier(fvk).to_bytes());
            owned.spent = chain.nullifiers.contains(&nullifier);
        }
    }

    /// The unspent notes.
    pub fn unspent(&self) -> impl Iterator<Item = &OwnedNote> {
        self.found.iter().filter(|owned| !owned.spent)
    }

    /// The unspent balance.
    pub fn balance(&self) -> u64 {
        total(&self.unspent().cloned().collect::<Vec<_>>())
    }

    /// Up to `most` unspent notes, newest first, worth at least `target`.
    pub fn select(&self, target: u64, most: usize) -> Result<Vec<OwnedNote>, String> {
        let mut unspent: Vec<_> = self.unspent().cloned().collect();
        unspent.sort_by_key(|owned| std::cmp::Reverse(owned.position));
        let mut picked = Vec::new();
        for owned in unspent.into_iter().take(most) {
            if total(&picked) >= target {
                break;
            }
            picked.push(owned);
        }
        if total(&picked) < target {
            return Err(format!(
                "{most} notes can't cover {}: one JoinSplit spends at most {most}",
                crate::zec(i128::from(target))
            ));
        }
        Ok(picked)
    }

    /// The `count` smallest unspent notes, which a JoinSplit size test spends.
    pub fn smallest(&self, count: usize) -> Result<Vec<OwnedNote>, String> {
        let mut unspent: Vec<_> = self.unspent().cloned().collect();
        if unspent.len() < count {
            return Err(format!(
                "the wallet has {} unspent notes, not {count}",
                unspent.len()
            ));
        }
        unspent.sort_by_key(|owned| (owned.note().value().inner(), owned.position));
        unspent.truncate(count);
        Ok(unspent)
    }
}

/// A transaction built and waiting for its approval and proofs.
#[derive(Clone, Debug)]
pub struct Prepared {
    /// One witness per JoinSplit.
    pub witnesses: Vec<JoinSplitWitness>,
    /// The transaction, with no proofs yet.
    pub tx: Transaction,
    /// Its SigHash, which the device computes too.
    pub sighash: [u8; 32],
    /// The path of this wallet's key switch in the key switch tree, for a payment.
    pub registration: Option<TreePath>,
    /// The key switch tree's root at the anchor's block, which the node looks up.
    pub key_switch_root: [u8; 32],
    /// The notes it spends.
    pub inputs: Vec<OwnedNote>,
}

impl Prepared {
    /// Builds the transaction of `kind` that the witnesses prove, at the chain's
    /// next height.
    pub fn new(
        chain: &Chain,
        witnesses: Vec<JoinSplitWitness>,
        inputs: Vec<OwnedNote>,
        kind: Kind,
        registration: Option<TreePath>,
    ) -> Result<Self, String> {
        let mut joinsplits = Vec::new();
        for witness in &witnesses {
            joinsplits.push(JoinSplit::new(&witness.public()?, &witness.output_notes()));
        }
        let anchor = chain.anchor();
        let tx = Transaction {
            expiry_height: chain.height() + EXPIRY_DELTA,
            fee: FEE,
            kind,
            joinsplits,
            anchor: anchor.notes,
            proofs: Vec::new(),
        };
        Ok(Self {
            sighash: tx.sighash(),
            witnesses,
            tx,
            registration,
            key_switch_root: anchor.key_switches.0,
            inputs,
        })
    }

    /// The request the device reviews.
    pub fn request(&self) -> Vec<u8> {
        let joinsplits = self
            .witnesses
            .iter()
            .map(|witness| Draft {
                inputs: witness.input_notes(),
                outputs: witness
                    .output_notes()
                    .iter()
                    .map(|note| {
                        (
                            note.recipient(),
                            note.value().inner(),
                            *note.rseed().as_bytes(),
                        )
                    })
                    .collect(),
            })
            .collect();
        let transaction = self.tx.encode();
        match self.tx.kind {
            Kind::KeySwitch { .. } => Request::KeySwitch {
                transaction,
                joinsplits,
            },
            _ => Request::Payment {
                transaction,
                joinsplits,
            },
        }
        .encode()
    }

    /// Proves every JoinSplit into the finished transaction, with `auth_proof` for a
    /// key switch: `key` gives the statement for a JoinSplit's size, compiling it on
    /// first use, and `prove` proves with it. Only `prove` is timed.
    pub fn prove<'k, K: 'k>(
        &self,
        auth_proof: Option<Vec<u8>>,
        key: impl Fn(usize) -> Result<&'k K, String>,
        prove: impl Fn(&K, &JoinSplitWitness) -> Result<Vec<u8>, String>,
    ) -> Result<Proven, String> {
        let mut tx = self.tx.clone();
        if let (
            Kind::KeySwitch {
                auth_proof: slot, ..
            },
            Some(proof),
        ) = (&mut tx.kind, auth_proof)
        {
            *slot = proof;
        }
        let mut millis = Vec::new();
        for witness in &self.witnesses {
            let key = key(witness.notes())?;
            let start = Instant::now();
            tx.proofs.push(prove(key, witness)?);
            millis.push(start.elapsed().as_millis() as u64);
        }
        Ok(Proven { tx, millis })
    }
}

/// A transaction with its proofs, and how long each took.
pub struct Proven {
    /// The transaction.
    pub tx: Transaction,
    /// Milliseconds per proof.
    pub millis: Vec<u64>,
}

/// The phone's wallet state.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Phone {
    /// The keys from the device, once shared.
    pub keys: Option<Keys>,
    /// The notes it found.
    pub notes: Notes,
    /// This wallet's position in the key switch tree, once switched.
    pub registration: Option<u32>,
    /// The block height of the key switch.
    pub switch_height: Option<u32>,
}

impl Phone {
    /// The keys, or an error before the device shared them.
    pub fn keys(&self) -> Result<&Keys, String> {
        self.keys
            .as_ref()
            .ok_or_else(|| "the device hasn't shared its keys yet".into())
    }

    /// The full viewing key.
    pub fn fvk(&self) -> Result<FullViewingKey, String> {
        FullViewingKey::from_bytes(&self.keys()?.fvk).ok_or_else(|| "invalid viewing key".into())
    }

    /// The trapdoor `r`.
    pub fn trapdoor(&self) -> Result<KeyCommitmentTrapdoor, String> {
        Ok(KeyCommitmentTrapdoor::from_bytes(self.keys()?.trapdoor))
    }

    /// The digest `k` of the device's Bonsai public key.
    pub fn extra(&self) -> Result<KeyCommitmentExtra, String> {
        Ok(BONSAI_PROFILE.key_digest(&self.keys()?.public_key))
    }

    /// The key commitment C.
    pub fn commitment(&self) -> Result<KeyCommitment, String> {
        Ok(KeyCommitment::derive(
            &self.fvk()?,
            &self.extra()?,
            &self.trapdoor()?,
        ))
    }

    /// The address this wallet gave out before its key switch.
    pub fn old_address(&self) -> Result<Address, String> {
        Ok(self.fvk()?.address_at(0u32, Scope::External))
    }

    /// The wallet's receive address at diversifier index 1. Alice's notes for the
    /// JoinSplit size tests go there, apart from the pre-switch address.
    pub fn second_address(&self) -> Result<Address, String> {
        Ok(self.fvk()?.address_at(1u32, Scope::External))
    }

    /// Stores the keys from an export response.
    pub fn accept_export(&mut self, response: &[u8]) -> Result<(), String> {
        match Response::decode(response)? {
            Response::Export {
                fvk,
                trapdoor,
                public_key,
            } => {
                if public_key.len() != BONSAI_PROFILE.public_key_bytes {
                    return Err("the Bonsai public key has the wrong length".into());
                }
                self.keys = Some(Keys {
                    fvk,
                    trapdoor,
                    public_key,
                });
                Ok(())
            }
            Response::Rejected => Err("rejected on the device".into()),
            _ => Err("unexpected response".into()),
        }
    }

    /// Finds notes in the outputs added since the last scan and marks spent ones.
    pub fn scan(&mut self, chain: &Chain) {
        if let Ok(fvk) = self.fvk() {
            self.notes.scan(&fvk, chain);
        }
    }

    /// Builds the key switch transaction: it spends enough to pay the fee, keeps the
    /// rest as change and registers C.
    pub fn key_switch(&self, chain: &Chain) -> Result<Prepared, String> {
        if self.registration.is_some() {
            return Err("this wallet already switched".into());
        }
        let fvk = self.fvk()?;
        let inputs = self.notes.select(FEE, LARGEST)?;
        let change = fvk.address_at(0u32, Scope::Internal);
        let witness = build(&fvk, chain, &inputs, &[(change, total(&inputs) - FEE)])?;
        let kind = Kind::KeySwitch {
            commitment: self.commitment()?.to_bytes(),
            auth_proof: Vec::new(),
        };
        Prepared::new(chain, vec![witness], inputs, kind, None)
    }

    /// Builds a payment of `amount` to `recipient`, spending the newest notes first.
    pub fn payment(
        &self,
        chain: &Chain,
        recipient: Address,
        amount: u64,
    ) -> Result<Prepared, String> {
        let inputs = self.notes.select(amount + FEE, LARGEST)?;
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
        let position = self.registration.ok_or("switch keys before paying")?;
        let fvk = self.fvk()?;
        let change = fvk.address_at(0u32, Scope::Internal);
        let rest = total(&inputs)
            .checked_sub(amount + FEE)
            .ok_or("the notes don't cover the payment and its fee")?;
        let mut outputs = vec![(recipient, amount)];
        if rest > 0 {
            outputs.push((change, rest));
        }
        let witness = build(&fvk, chain, &inputs, &outputs)?;
        let registration = chain
            .key_switch_path(position)
            .ok_or("no key switch at this position")?;
        Prepared::new(
            chain,
            vec![witness],
            inputs,
            Kind::Payment,
            Some(registration),
        )
    }

    /// Proves each JoinSplit of a key switch with the validity statement and attaches
    /// the device's authorization proof.
    pub fn prove_key_switch(
        &self,
        prepared: &Prepared,
        auth_proof: Vec<u8>,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        let (trapdoor, extra) = (self.trapdoor()?, self.extra()?);
        prepared.prove(
            Some(auth_proof),
            |size| circuits.validity(size),
            |key, witness| key.prove(witness, &trapdoor, &extra, &prepared.sighash),
        )
    }

    /// Proves each JoinSplit of a payment with the payment statement, under
    /// `authorization`, with `registration` as the path in the key switch tree.
    pub fn prove_payment(
        &self,
        prepared: &Prepared,
        authorization: &PaymentAuthorization,
        registration: &TreePath,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        let trapdoor = self.trapdoor()?;
        prepared.prove(
            None,
            |size| circuits.payment(size),
            |key, witness| {
                key.prove(
                    witness,
                    &trapdoor,
                    prepared.key_switch_root,
                    registration,
                    &prepared.sighash,
                    authorization,
                )
            },
        )
    }
}

/// The total value of `notes`.
pub fn total(notes: &[OwnedNote]) -> u64 {
    notes.iter().map(|owned| owned.note().value().inner()).sum()
}

/// The largest JoinSplit, which bounds how many notes one payment spends.
pub const LARGEST: usize = JOINSPLIT_SIZES[JOINSPLIT_SIZES.len() - 1];

/// A witness for the smallest JoinSplit that holds `inputs` and `outputs`, at the
/// current anchor. Zero-value inputs and zero-value outputs to the first output's
/// address fill the unused slots.
pub fn build(
    fvk: &FullViewingKey,
    chain: &Chain,
    inputs: &[OwnedNote],
    outputs: &[(Address, u64)],
) -> Result<JoinSplitWitness, String> {
    let notes = inputs.len().max(outputs.len());
    let size = JOINSPLIT_SIZES
        .into_iter()
        .find(|&size| size >= notes)
        .ok_or_else(|| format!("no JoinSplit holds {notes} notes"))?;
    let mut spent = Vec::new();
    for owned in inputs {
        let path = chain.path(owned.position).ok_or("note not in the tree")?;
        spent.push((owned.note(), path));
    }
    while spent.len() < size {
        let dummy = (0..8)
            .find_map(|_| JoinSplitWitness::dummy_input(fvk, random(), random()))
            .ok_or("no dummy note")?;
        spent.push(dummy);
    }
    let mut made = outputs.to_vec();
    let filler = made.first().ok_or("a JoinSplit needs an output")?.0;
    made.resize(size, (filler, 0));
    // Some rseeds give no note for a rho, so retry with fresh ones.
    let mut last = String::new();
    for _ in 0..8 {
        match JoinSplitWitness::new(
            fvk.clone(),
            chain.anchor().notes.0,
            spent.clone(),
            made.iter()
                .map(|&(address, value)| (address, value, random()))
                .collect(),
        ) {
            Ok(witness) => return Ok(witness),
            Err(error) => last = error,
        }
    }
    Err(last)
}

/// 32 random bytes.
pub fn random() -> [u8; 32] {
    let mut bytes = [0; 32];
    getrandom::getrandom(&mut bytes).expect("OS randomness");
    bytes
}
