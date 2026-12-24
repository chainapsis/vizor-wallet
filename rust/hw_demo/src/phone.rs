//! The phone: a wallet that holds only the viewing key, `s` and the Bonsai public
//! key. It finds its notes by trial decryption, builds transactions, asks the
//! device to approve them and makes the JoinSplit proofs.

use orchard::{
    circuit::{
        HardwareAuthorization, JoinSplitWitness, KeyCommitment, KeyCommitmentExtra,
        KeyCommitmentTrapdoor, KeySwitchPath, KeySwitchRoot, RecoveryAnchor, SpendAuthorization,
    },
    hardware_wallet::TrapdoorSecret,
    keys::{FullViewingKey, Scope, SpendingKey},
    value::NoteValue,
    Address, Note,
};
use serde::{Deserialize, Serialize};
use zpq_blake2_160::v2::PUBLIC_KEY_BYTES;

use crate::{
    chain::Chain,
    circuits::{Circuits, Timed, Witness},
    config::{EXPIRY_DELTA, FEE, JOINSPLIT_SIZES},
    device::Signature,
    tx::{hex_bytes, JoinSplit, Kind, Transaction, H32},
    wire::{self, Draft, Request, Response},
};

/// What the phone learns from the device.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Keys {
    /// The full viewing key.
    #[serde(with = "hex_bytes")]
    pub fvk: [u8; 96],
    /// The secret `s` that the key commitment's trapdoor `r` comes from.
    #[serde(with = "hex_bytes")]
    pub secret: [u8; 32],
    /// The device's Bonsai public key.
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

    /// The `count` smallest unspent notes, the newest of equal ones first.
    pub fn smallest(&self, count: usize) -> Result<Vec<OwnedNote>, String> {
        let mut unspent: Vec<_> = self.unspent().cloned().collect();
        if unspent.len() < count {
            return Err(format!(
                "the wallet has {} unspent notes, not {count}",
                unspent.len()
            ));
        }
        unspent.sort_by_key(|owned| {
            let newest_first = std::cmp::Reverse(owned.position);
            (owned.note().value().inner(), newest_first)
        });
        unspent.truncate(count);
        Ok(unspent)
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
    /// The path of this wallet's key switch in the key switch tree, for a payment from
    /// a hardware wallet.
    pub registration: Option<KeySwitchPath>,
    /// The key switch tree's root at the anchor's block, which the node looks up.
    pub key_switch_root: KeySwitchRoot,
    /// The notes it spends.
    pub inputs: Vec<OwnedNote>,
}

impl Prepared {
    /// Builds the transaction of `kind` with the JoinSplits `built`, at the chain's next
    /// height.
    pub fn new(
        chain: &Chain,
        built: Vec<Built>,
        inputs: Vec<OwnedNote>,
        kind: Kind,
        registration: Option<KeySwitchPath>,
    ) -> Self {
        let anchor = chain.anchor();
        let tx = Transaction {
            expiry_height: chain.height() + EXPIRY_DELTA,
            fee: FEE,
            kind,
            joinsplits: built.iter().map(|built| built.joinsplit.clone()).collect(),
            anchor: anchor.notes,
            proofs: Vec::new(),
        };
        Self {
            sighash: tx.sighash(),
            built,
            tx,
            registration,
            key_switch_root: KeySwitchRoot::from_bytes(anchor.key_switches.0),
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
        let transaction = self.tx.encode();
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

    /// The payment with its proof, authorized by the spending key `sk` as a software
    /// wallet does it.
    pub fn prove_with_spending_key(
        &self,
        sk: &SpendingKey,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        self.finish(self.tx.kind.clone(), |witness| {
            circuits.prove_payment(
                witness,
                SpendAuthorization::SpendingKey(sk),
                &self.key_switch_root,
                self.sighash,
            )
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

/// A transaction with its proofs, and how long they took.
pub struct Proven {
    /// The transaction.
    pub tx: Transaction,
    /// Milliseconds to prove each JoinSplit.
    pub millis: Vec<u64>,
    /// Milliseconds spent compiling the statement, if this was its first use.
    pub compile_millis: u64,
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

    /// The secret `s` that each trapdoor comes from.
    pub fn secret(&self) -> Result<TrapdoorSecret, String> {
        Ok(TrapdoorSecret::from_bytes(self.keys()?.secret))
    }

    /// The trapdoor `r` of the commitment to the device's Bonsai public key.
    pub fn trapdoor(&self) -> Result<KeyCommitmentTrapdoor, String> {
        Ok(self.secret()?.trapdoor(&self.extra()?))
    }

    /// The `extra` bytes of the key commitment: the device's Bonsai public key.
    pub fn extra(&self) -> Result<KeyCommitmentExtra, String> {
        Ok(KeyCommitmentExtra::from_bytes(self.keys()?.public_key))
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
        let built = build(&fvk, chain, &inputs, &[(change, total(&inputs) - FEE)])?;
        let kind = Kind::KeySwitch {
            commitment: self.commitment()?.to_bytes(),
            auth_proof: Vec::new(),
        };
        Ok(Prepared::new(chain, vec![built], inputs, kind, None))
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
        let fvk = self.fvk()?;
        let change = fvk.address_at(0u32, Scope::Internal);
        let rest = total(&inputs)
            .checked_sub(amount + FEE)
            .ok_or("the notes don't cover the payment and its fee")?;
        let mut outputs = vec![(recipient, amount)];
        if rest > 0 {
            outputs.push((change, rest));
        }
        let built = build(&fvk, chain, &inputs, &outputs)?;
        self.prepare(chain, vec![built], inputs)
    }

    /// Builds a payment to `recipient` of all that `inputs` hold but the fee, with a
    /// JoinSplit for every [`LARGEST`] of them. Each JoinSplit pays the recipient what its
    /// own notes hold and only the first releases the fee, so no value balance shows what
    /// moves between them.
    pub fn payment_of_all(
        &self,
        chain: &Chain,
        inputs: Vec<OwnedNote>,
        recipient: Address,
    ) -> Result<Prepared, String> {
        let fvk = self.fvk()?;
        let mut fee = FEE;
        let mut built = Vec::new();
        for inputs in inputs.chunks(LARGEST) {
            let amount = total(inputs)
                .checked_sub(std::mem::take(&mut fee))
                .ok_or("the first notes don't cover the fee")?;
            built.push(build(&fvk, chain, inputs, &[(recipient, amount)])?);
        }
        self.prepare(chain, built, inputs)
    }

    /// The payment with the JoinSplits `built`, which spend `inputs`, and the path of this
    /// wallet's key switch.
    fn prepare(
        &self,
        chain: &Chain,
        built: Vec<Built>,
        inputs: Vec<OwnedNote>,
    ) -> Result<Prepared, String> {
        let position = self.registration.ok_or("switch keys before paying")?;
        let registration = chain
            .key_switch_path(position)
            .ok_or("no key switch at this position")?;
        Ok(Prepared::new(
            chain,
            built,
            inputs,
            Kind::Payment,
            Some(registration),
        ))
    }

    /// Proves the JoinSplit of a key switch with the validity statement and attaches
    /// the device's authorization proof.
    pub fn prove_key_switch(
        &self,
        prepared: &Prepared,
        auth_proof: Vec<u8>,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        let kind = Kind::KeySwitch {
            commitment: *prepared.tx.kind.commitment().ok_or("not a key switch")?,
            auth_proof,
        };
        let (extra, trapdoor) = (self.extra()?, self.trapdoor()?);
        prepared.finish(kind, |witness| {
            circuits.prove_validity(witness, &extra, &trapdoor, prepared.sighash)
        })
    }

    /// Proves each JoinSplit of a payment that the device signed, with `path` as the
    /// path of this wallet's key switch to `root`.
    pub fn prove_payment(
        &self,
        prepared: &Prepared,
        signature: &Signature,
        path: &KeySwitchPath,
        root: &KeySwitchRoot,
        circuits: &Circuits,
    ) -> Result<Proven, String> {
        // C binds the key that signed, so its trapdoor is that key's.
        let extra = KeyCommitmentExtra::from_bytes(signature.public_key);
        let wallet = HardwareAuthorization {
            trapdoor: self.secret()?.trapdoor(&extra),
            path: path.clone(),
            public_key: signature.public_key,
            signature: (signature.signature.as_slice().try_into())
                .map_err(|_| "the Bonsai signature has the wrong length")?,
        };
        prepared.finish(Kind::Payment, |witness| {
            circuits.prove_payment(
                witness,
                SpendAuthorization::HardwareWallet(&wallet),
                root,
                prepared.sighash,
            )
        })
    }
}

/// The total value of `notes`.
pub fn total(notes: &[OwnedNote]) -> u64 {
    notes.iter().map(|owned| owned.note().value().inner()).sum()
}

/// The largest JoinSplit, which bounds how many notes a payment of one JoinSplit spends.
pub const LARGEST: usize = JOINSPLIT_SIZES[JOINSPLIT_SIZES.len() - 1];

/// Builds the smallest JoinSplit that holds `inputs` and `outputs`, at the current
/// anchor. Zero-value inputs and zero-value outputs to the first output's address fill
/// the unused slots.
pub fn build(
    fvk: &FullViewingKey,
    chain: &Chain,
    inputs: &[OwnedNote],
    outputs: &[(Address, u64)],
) -> Result<Built, String> {
    match inputs.len().max(outputs.len()) {
        0..=2 => build_sized(fvk, chain, inputs, outputs, Witness::Two),
        3..=5 => build_sized(fvk, chain, inputs, outputs, Witness::Five),
        notes => Err(format!("no JoinSplit holds {notes} notes")),
    }
}

/// Builds a JoinSplit of `N` notes, see [`build`]. `witness` names its size.
fn build_sized<const N: usize>(
    fvk: &FullViewingKey,
    chain: &Chain,
    inputs: &[OwnedNote],
    outputs: &[(Address, u64)],
    witness: fn(JoinSplitWitness<N>) -> Witness,
) -> Result<Built, String> {
    let mut rng = rand::rng();
    let mut spent = Vec::new();
    for owned in inputs {
        let note = owned.note();
        let path = chain.path(owned.position, &note);
        spent.push((note, path.ok_or("note not in the tree")?));
    }
    while spent.len() < N {
        spent.push(JoinSplitWitness::<N>::dummy_input(fvk, &mut rng));
    }
    let notes = spent.iter().map(|(note, _)| *note).collect();
    let filler = outputs.first().ok_or("a JoinSplit needs an output")?.0;
    let made = std::array::from_fn(|index| {
        let (address, value) = outputs.get(index).copied().unwrap_or((filler, 0));
        (address, NoteValue::from_raw(value))
    });
    let built = JoinSplitWitness::<N>::new(
        fvk.clone(),
        RecoveryAnchor::from_bytes(chain.anchor().notes.0),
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
            built.output_notes(),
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
