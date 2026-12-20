//! The demo chain: an in-process node that holds the tree of note and
//! registration leaves, the nullifier set and every anchor, and accepts a
//! transaction only when the real verifiers accept its proofs.

use std::{collections::BTreeSet, time::Instant};

use orchard::{
    circuit::{
        hardware_wallet::{
            note_leaf, note_leaf_of_bytes, registration_leaf, HardwareTree, TreePath,
        },
        KeyCommitment, KeySwitchAuthProof,
    },
    note::ExtractedNoteCommitment,
    Note,
};
use serde::{Deserialize, Serialize};

use crate::{
    tx::{hex_bytes, Kind, Transaction, H32},
    wire, Circuits,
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

/// A note handed to whoever it's for, standing in for in-band note encryption.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Delivery {
    /// The note's tree position.
    pub position: u32,
    /// The note, as [`wire::note_bytes`].
    #[serde(with = "hex_bytes")]
    pub note: Vec<u8>,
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
    /// Notes delivered to wallets.
    pub deliveries: Vec<Delivery>,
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

    /// Mints `notes` in one block and delivers them.
    pub fn mint(&mut self, label: &str, notes: &[Note]) -> Vec<u32> {
        let height = self.height();
        let positions = notes
            .iter()
            .map(|note| {
                let position = self.append(note_leaf(note), LeafKind::Note, height);
                self.deliveries.push(Delivery {
                    position,
                    note: wire::note_bytes(note),
                });
                position
            })
            .collect::<Vec<_>>();
        self.close_block(label, None, positions.clone());
        positions
    }

    /// Verifies `tx` and, if every check passes, adds it in a new block and delivers
    /// `outputs`, which must be its output notes in order.
    pub fn submit(
        &mut self,
        label: &str,
        tx: Transaction,
        outputs: &[Note],
        circuits: &Circuits,
    ) -> Result<Receipt, Rejection> {
        let checks = self.verify(&tx, outputs, circuits);
        if let Some(failed) = checks.iter().find(|check| !check.ok) {
            return Err(Rejection {
                reason: failed.name.clone(),
                checks,
            });
        }
        let height = self.height();
        let mut positions = Vec::new();
        for (joinsplit, notes) in tx.joinsplits.iter().zip(outputs.chunks(2)) {
            for ((nullifier, commitment), note) in joinsplit
                .body
                .nullifiers
                .iter()
                .zip(&joinsplit.body.commitments)
                .zip(notes)
            {
                self.nullifiers.insert(*nullifier);
                // An output's rho is the nullifier of the input in its slot.
                let mut leaf = [0; 64];
                leaf[..32].copy_from_slice(&commitment.0);
                leaf[32..].copy_from_slice(&nullifier.0);
                let position = self.append(note_leaf_of_bytes(&leaf), LeafKind::Note, height);
                self.deliveries.push(Delivery {
                    position,
                    note: wire::note_bytes(note),
                });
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
    fn verify(&self, tx: &Transaction, outputs: &[Note], circuits: &Circuits) -> Vec<Check> {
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
        check("has a JoinSplit".into(), &mut || !tx.joinsplits.is_empty());
        check("fee is not negative".into(), &mut || tx.fee() >= 0);
        check("output notes delivered".into(), &mut || {
            outputs.len() == 2 * tx.joinsplits.len()
                && tx
                    .joinsplits
                    .iter()
                    .flat_map(|joinsplit| &joinsplit.body.commitments)
                    .zip(outputs)
                    .all(|(commitment, note)| {
                        ExtractedNoteCommitment::from(note.commitment()).to_bytes() == commitment.0
                    })
        });
        let mut seen = BTreeSet::new();
        for (i, joinsplit) in tx.joinsplits.iter().enumerate() {
            let body = &joinsplit.body;
            check(format!("JoinSplit {i}: anchor is a past root"), &mut || {
                self.anchors.contains(&body.anchor)
            });
            check(format!("JoinSplit {i}: nullifiers are new"), &mut || {
                body.nullifiers.iter().all(|nullifier| {
                    !self.nullifiers.contains(nullifier) && seen.insert(*nullifier)
                })
            });
            let public = body.public();
            match &tx.kind {
                Kind::KeySwitch { commitment, .. } => {
                    let commitment = KeyCommitment::from_bytes(*commitment);
                    check(
                        format!("JoinSplit {i}: validity proof verifies"),
                        &mut || {
                            circuits.validity.verify(
                                &public,
                                &commitment,
                                &sighash,
                                &joinsplit.proof,
                            )
                        },
                    );
                }
                Kind::Payment => check(
                    format!("JoinSplit {i}: payment proof verifies"),
                    &mut || circuits.payment.verify(&public, &sighash, &joinsplit.proof),
                ),
            }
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
