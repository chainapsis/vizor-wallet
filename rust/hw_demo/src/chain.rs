//! The demo chain: an in-process node that holds the tree of note and
//! registration leaves, the nullifier set, every anchor and every encrypted output,
//! and accepts a transaction only when the real verifiers accept its proofs.

use std::{collections::BTreeSet, time::Instant};

use orchard::{
    circuit::{
        hardware_wallet::{note_leaf_of_bytes, registration_leaf, HardwareTree, TreePath},
        KeyCommitment, KeySwitchAuthProof,
    },
    Note,
};
use serde::{Deserialize, Serialize};

use crate::{
    tx::{Kind, Output, Transaction, H32},
    Circuits,
};

/// What a leaf of the tree is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum LeafKind {
    /// A note commitment leaf, `H_note(cmx || rho)`.
    Note,
    /// A registration leaf, `H_reg(C)`.
    Registration,
}

/// A leaf and when it was added.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Leaf {
    /// The leaf digest.
    pub digest: H32,
    /// Its kind.
    pub kind: LeafKind,
    /// The block that added it.
    pub height: u32,
}

/// A block: one transaction, or notes the chain minted.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Block {
    /// Its height.
    pub height: u32,
    /// What it holds, for the UI.
    pub label: String,
    /// Its transaction, or `None` for a mint.
    pub tx: Option<Transaction>,
    /// The tree positions it added.
    pub positions: Vec<u32>,
}

/// An output as wallets scan it, as a compact block would carry it: its leaf's
/// position, the `rho` its note takes and its ciphertext.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ChainOutput {
    /// The leaf's tree position.
    pub position: u32,
    /// The block that added it.
    pub height: u32,
    /// The note's `rho`: for a JoinSplit output, the nullifier in its slot.
    pub rho: H32,
    /// The encrypted note.
    pub output: Output,
}

/// One check the node ran.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Check {
    /// What it checked.
    pub name: String,
    /// Whether it passed.
    pub ok: bool,
    /// How long it took.
    pub millis: u64,
}

/// An accepted transaction: where it went, and what the node checked.
#[derive(Clone, Debug)]
pub struct Receipt {
    /// The block height.
    pub height: u32,
    /// The leaves it added.
    pub positions: Vec<(u32, LeafKind)>,
    /// Every check, all passed.
    pub checks: Vec<Check>,
}

/// A rejected transaction: the first failed check, and every check.
#[derive(Clone, Debug)]
pub struct Rejection {
    /// What failed first.
    pub reason: String,
    /// Every check the node ran.
    pub checks: Vec<Check>,
}

/// The demo chain's state.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Chain {
    /// The tree's leaves, in position order.
    pub leaves: Vec<Leaf>,
    /// Every revealed nullifier.
    pub nullifiers: BTreeSet<H32>,
    /// The tree root after each block: the anchors a transaction may use.
    pub anchors: Vec<H32>,
    /// Every registered key commitment, as hex.
    pub registered: BTreeSet<String>,
    /// The blocks.
    pub blocks: Vec<Block>,
    /// Every output, in tree order.
    pub outputs: Vec<ChainOutput>,
}

impl Chain {
    /// The tree.
    pub fn tree(&self) -> HardwareTree {
        HardwareTree::from_leaves(self.leaves.iter().map(|leaf| leaf.digest.0).collect())
    }

    /// The current root.
    pub fn root(&self) -> [u8; 32] {
        self.tree().root()
    }

    /// The next block height.
    pub fn height(&self) -> u32 {
        self.blocks.len() as u32
    }

    /// The path of the leaf at `position` to the current root.
    pub fn path(&self, position: u32) -> Option<TreePath> {
        self.tree().path(position)
    }

    /// Mints `notes` in one block, as encrypted outputs.
    pub fn mint(&mut self, label: &str, notes: &[Note]) -> Vec<u32> {
        let positions = notes
            .iter()
            .map(|note| self.add_output(H32(note.rho().to_bytes()), Output::encrypt(note)))
            .collect::<Vec<_>>();
        self.close_block(label, None, positions.clone());
        positions
    }

    /// Verifies `tx` and, if every check passes, adds it in a new block.
    pub fn submit(
        &mut self,
        label: &str,
        tx: Transaction,
        circuits: &Circuits,
    ) -> Result<Receipt, Rejection> {
        let checks = self.verify(&tx, circuits);
        if let Some(failed) = checks.iter().find(|check| !check.ok) {
            return Err(Rejection {
                reason: failed.name.clone(),
                checks,
            });
        }
        let height = self.height();
        let mut positions = Vec::new();
        for joinsplit in &tx.joinsplits {
            for (nullifier, output) in joinsplit.nullifiers.iter().zip(&joinsplit.outputs) {
                self.nullifiers.insert(*nullifier);
                // An output's rho is the nullifier of the input in its slot.
                let position = self.add_output(*nullifier, output.clone());
                positions.push((position, LeafKind::Note));
            }
        }
        if let Kind::KeySwitch { commitment, .. } = &tx.kind {
            self.registered.insert(hex::encode(commitment));
            let leaf = registration_leaf(&KeyCommitment::from_bytes(*commitment));
            let position = self.append(leaf, LeafKind::Registration, height);
            positions.push((position, LeafKind::Registration));
        }
        self.close_block(
            label,
            Some(tx),
            positions.iter().map(|(position, _)| *position).collect(),
        );
        Ok(Receipt {
            height,
            positions,
            checks,
        })
    }

    /// Runs every consensus check on `tx`, in order.
    fn verify(&self, tx: &Transaction, circuits: &Circuits) -> Vec<Check> {
        let mut checks = Vec::new();
        let mut check = |name: String, run: &mut dyn FnMut() -> bool| {
            let start = Instant::now();
            let ok = run();
            checks.push(Check {
                name,
                ok,
                millis: start.elapsed().as_millis() as u64,
            });
        };
        let sighash = tx.sighash();
        let height = self.height();
        check("has a JoinSplit".into(), &mut || !tx.joinsplits.is_empty());
        check("has one proof per JoinSplit".into(), &mut || {
            tx.proofs.len() == tx.joinsplits.len()
        });
        check("not expired".into(), &mut || {
            tx.expiry_height == 0 || height <= tx.expiry_height
        });
        check("value pool deltas sum to zero".into(), &mut || {
            tx.balances()
        });
        check("anchor is a past root".into(), &mut || {
            self.anchors.contains(&tx.anchor)
        });
        let statement = match &tx.kind {
            Kind::Software => "spending-key",
            Kind::KeySwitch { .. } => "validity",
            Kind::Payment => "payment",
        };
        let mut seen = BTreeSet::new();
        for (i, (public, proof)) in tx.publics().iter().zip(&tx.proofs).enumerate() {
            check(format!("JoinSplit {i}: nullifiers are new"), &mut || {
                public.nullifiers.iter().all(|nullifier| {
                    !self.nullifiers.contains(&H32(*nullifier)) && seen.insert(*nullifier)
                })
            });
            check(
                format!("JoinSplit {i}: {statement} proof verifies"),
                &mut || {
                    let size = public.nullifiers.len();
                    match &tx.kind {
                        Kind::Software => circuits
                            .software(size)
                            .is_ok_and(|key| key.verify(public, &sighash, proof)),
                        Kind::KeySwitch { commitment, .. } => {
                            circuits.validity(size).is_ok_and(|key| {
                                key.verify(
                                    public,
                                    &KeyCommitment::from_bytes(*commitment),
                                    &sighash,
                                    proof,
                                )
                            })
                        }
                        Kind::Payment => circuits
                            .payment(size)
                            .is_ok_and(|key| key.verify(public, &sighash, proof)),
                    }
                },
            );
        }
        if let Kind::KeySwitch {
            commitment,
            auth_proof,
        } = &tx.kind
        {
            check("C is not registered yet".into(), &mut || {
                !self.registered.contains(&hex::encode(commitment))
            });
            check("authorization proof verifies for C".into(), &mut || {
                circuits.auth.verify(
                    &KeyCommitment::from_bytes(*commitment),
                    &sighash,
                    &KeySwitchAuthProof::from_bytes(auth_proof.clone()),
                )
            });
        }
        checks
    }

    /// Appends the note leaf of `output`, whose note takes `rho`, and records the
    /// output for wallets to scan. Returns its position.
    fn add_output(&mut self, rho: H32, output: Output) -> u32 {
        let height = self.height();
        let mut leaf = [0; 64];
        leaf[..32].copy_from_slice(&output.cmx.0);
        leaf[32..].copy_from_slice(&rho.0);
        let position = self.append(note_leaf_of_bytes(&leaf), LeafKind::Note, height);
        self.outputs.push(ChainOutput {
            position,
            height,
            rho,
            output,
        });
        position
    }

    /// Appends a leaf and returns its position.
    fn append(&mut self, digest: [u8; 32], kind: LeafKind, height: u32) -> u32 {
        self.leaves.push(Leaf {
            digest: H32(digest),
            kind,
            height,
        });
        self.leaves.len() as u32 - 1
    }

    /// Records a block and its root as an anchor.
    fn close_block(&mut self, label: &str, tx: Option<Transaction>, positions: Vec<u32>) {
        self.blocks.push(Block {
            height: self.height(),
            label: label.into(),
            tx,
            positions,
        });
        self.anchors.push(H32(self.root()));
    }
}
