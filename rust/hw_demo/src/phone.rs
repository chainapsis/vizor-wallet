//! The phone: a wallet that holds only the viewing key, `r` and the Bonsai public
//! key. It tracks its notes, builds transactions, asks the device to approve them
//! and makes the JoinSplit proofs.

use std::time::Instant;

use orchard::{
    circuit::{
        hardware_wallet::{JoinSplitWitness, PaymentAuthorization, TreePath},
        KeyCommitment, KeyCommitmentExtra, KeyCommitmentTrapdoor,
    },
    keys::{FullViewingKey, Scope},
    Address, Note,
};
use serde::{Deserialize, Serialize};

use crate::{
    chain::Chain,
    config::{BONSAI_PROFILE, FEE},
    tx::{self, hex_bytes, Body, JoinSplit, Kind, Transaction},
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

/// A transaction the phone built and is waiting to have approved.
#[derive(Clone, Debug)]
pub struct Prepared {
    /// One witness per JoinSplit.
    pub witnesses: Vec<JoinSplitWitness>,
    /// Their public inputs.
    pub bodies: Vec<Body>,
    /// C, for a key switch.
    pub commitment: Option<[u8; 64]>,
    /// The SigHash the device should compute too.
    pub sighash: [u8; 32],
    /// The path of the registration leaf at the anchor, for a payment.
    pub registration: Option<TreePath>,
    /// The notes it spends.
    pub inputs: Vec<OwnedNote>,
}

impl Prepared {
    /// The request the device reviews.
    pub fn request(&self) -> Vec<u8> {
        let joinsplits = self
            .witnesses
            .iter()
            .map(|witness| Draft {
                anchor: witness.public().expect("checked when built").anchor,
                inputs: witness.input_notes(),
                outputs: witness.output_notes().map(|note| {
                    (
                        note.recipient(),
                        note.value().inner(),
                        *note.rseed().as_bytes(),
                    )
                }),
            })
            .collect();
        match self.commitment {
            Some(commitment) => Request::KeySwitch {
                commitment,
                joinsplits,
            },
            None => Request::Payment { joinsplits },
        }
        .encode()
    }

    /// Every output note, in order.
    pub fn outputs(&self) -> Vec<Note> {
        self.witnesses
            .iter()
            .flat_map(|witness| witness.output_notes())
            .collect()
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
    /// Every note of this wallet.
    pub notes: Vec<OwnedNote>,
    /// The tree position of this wallet's registration leaf, once switched.
    pub registration: Option<u32>,
    /// The block height of the key switch.
    pub switch_height: Option<u32>,
    /// How many deliveries it has scanned.
    pub scanned: usize,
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

    /// Picks up notes delivered since the last scan and marks spent ones.
    pub fn scan(&mut self, chain: &Chain) {
        let Ok(fvk) = self.fvk() else { return };
        for delivery in &chain.deliveries[self.scanned..] {
            let Ok(note) = wire::note_from_bytes(&delivery.note) else {
                continue;
            };
            if note.value().inner() > 0 && fvk.scope_for_address(&note.recipient()).is_some() {
                self.notes.push(OwnedNote {
                    position: delivery.position,
                    height: chain.leaves[delivery.position as usize].height,
                    note: delivery.note.clone(),
                    spent: false,
                });
            }
        }
        self.scanned = chain.deliveries.len();
        for owned in &mut self.notes {
            let nullifier = tx::H32(owned.note().nullifier(&fvk).to_bytes());
            owned.spent = chain.nullifiers.contains(&nullifier);
        }
    }

    /// The unspent balance.
    pub fn balance(&self) -> u64 {
        self.unspent()
            .map(|owned| owned.note().value().inner())
            .sum()
    }

    /// The unspent notes.
    pub fn unspent(&self) -> impl Iterator<Item = &OwnedNote> {
        self.notes.iter().filter(|owned| !owned.spent)
    }

    /// Builds the key switch transaction: it spends enough to pay the fee, keeps the
    /// rest as change and registers C.
    pub fn key_switch(&self, chain: &Chain) -> Result<Prepared, String> {
        if self.registration.is_some() {
            return Err("this wallet already switched".into());
        }
        let fvk = self.fvk()?;
        let inputs = self.select(FEE)?;
        let total = total(&inputs);
        let change = fvk.address_at(0u32, Scope::Internal);
        let witness = build(&fvk, chain, &inputs, [(change, total - FEE), (change, 0)])?;
        let commitment = self.commitment()?.to_bytes();
        Ok(prepared(vec![witness], inputs, Some(commitment), None))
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

    /// Builds a payment of `amount` to `recipient` that spends `inputs`.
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
        let witness = build(
            &fvk,
            chain,
            &inputs,
            [(recipient, amount), (change, total(&inputs) - amount - FEE)],
        )?;
        let registration = chain.path(position).ok_or("no registration leaf")?;
        Ok(prepared(vec![witness], inputs, None, Some(registration)))
    }

    /// Proves each JoinSplit of a key switch with the validity statement and attaches
    /// the device's authorization proof.
    pub fn prove_key_switch(
        &self,
        prepared: &Prepared,
        auth_proof: Vec<u8>,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        let commitment = prepared.commitment.ok_or("not a key switch")?;
        let (trapdoor, extra) = (self.trapdoor()?, self.extra()?);
        prove(
            prepared,
            Kind::KeySwitch {
                commitment,
                auth_proof,
            },
            |witness| {
                circuits
                    .validity
                    .prove(witness, &trapdoor, &extra, &prepared.sighash)
            },
        )
    }

    /// Proves each JoinSplit of a payment with the payment statement, under
    /// `authorization`, against the registration leaf at `registration`.
    pub fn prove_payment(
        &self,
        prepared: &Prepared,
        authorization: &PaymentAuthorization,
        registration: &TreePath,
        sighash: &[u8; 32],
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        let trapdoor = self.trapdoor()?;
        prove(prepared, Kind::Payment, |witness| {
            circuits
                .payment
                .prove(witness, &trapdoor, registration, sighash, authorization)
        })
    }

    /// Up to two unspent notes, newest first, worth at least `target`.
    fn select(&self, target: u64) -> Result<Vec<OwnedNote>, String> {
        let mut unspent: Vec<_> = self.unspent().cloned().collect();
        unspent.sort_by_key(|owned| std::cmp::Reverse(owned.position));
        let mut picked = Vec::new();
        for owned in unspent.into_iter().take(2) {
            if total(&picked) >= target {
                break;
            }
            picked.push(owned);
        }
        if total(&picked) < target {
            return Err(format!(
                "two notes can't cover {}: one JoinSplit spends at most two",
                crate::zec(i128::from(target))
            ));
        }
        Ok(picked)
    }
}

/// The total value of `notes`.
fn total(notes: &[OwnedNote]) -> u64 {
    notes.iter().map(|owned| owned.note().value().inner()).sum()
}

/// A JoinSplit witness spending `inputs`, padded with a zero-value input, into
/// `outputs`, at the current anchor.
fn build(
    fvk: &FullViewingKey,
    chain: &Chain,
    inputs: &[OwnedNote],
    outputs: [(Address, u64); 2],
) -> Result<JoinSplitWitness, String> {
    let mut spent = Vec::new();
    for owned in inputs {
        let path = chain.path(owned.position).ok_or("note not in the tree")?;
        spent.push((owned.note(), path));
    }
    while spent.len() < 2 {
        let dummy = (0..8)
            .find_map(|_| JoinSplitWitness::dummy_input(fvk, random(), random()))
            .ok_or("no dummy note")?;
        spent.push(dummy);
    }
    let spent: [(Note, TreePath); 2] = spent.try_into().map_err(|_| "more than two inputs")?;
    // Some rseeds give no note for a rho, so retry with fresh ones.
    let mut last = String::new();
    for _ in 0..8 {
        match JoinSplitWitness::new(
            fvk.clone(),
            chain.root(),
            spent.clone(),
            outputs.map(|(address, value)| (address, value, random())),
        ) {
            Ok(witness) => return Ok(witness),
            Err(error) => last = error,
        }
    }
    Err(last)
}

/// A prepared transaction with its SigHash.
fn prepared(
    witnesses: Vec<JoinSplitWitness>,
    inputs: Vec<OwnedNote>,
    commitment: Option<[u8; 64]>,
    registration: Option<TreePath>,
) -> Prepared {
    let bodies: Vec<Body> = witnesses
        .iter()
        .map(|witness| Body::from(&witness.public().expect("balance fits in i64")))
        .collect();
    let sighash = tx::sighash(commitment.as_ref(), bodies.iter());
    Prepared {
        witnesses,
        bodies,
        commitment,
        sighash,
        registration,
        inputs,
    }
}

/// Proves every JoinSplit of `prepared` with `prove` into a transaction of `kind`.
fn prove(
    prepared: &Prepared,
    kind: Kind,
    prove: impl Fn(&JoinSplitWitness) -> Result<Vec<u8>, String>,
) -> Result<Proven, String> {
    let mut joinsplits = Vec::new();
    let mut millis = Vec::new();
    for (witness, body) in prepared.witnesses.iter().zip(&prepared.bodies) {
        let start = Instant::now();
        let proof = prove(witness)?;
        millis.push(start.elapsed().as_millis() as u64);
        joinsplits.push(JoinSplit {
            body: body.clone(),
            proof,
        });
    }
    Ok(Proven {
        tx: Transaction { kind, joinsplits },
        millis,
    })
}

/// 32 random bytes.
pub fn random() -> [u8; 32] {
    let mut bytes = [0; 32];
    getrandom::getrandom(&mut bytes).expect("OS randomness");
    bytes
}
