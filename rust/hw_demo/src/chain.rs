//! The demo chain: an in-process node that holds the note commitment tree, the key
//! switch tree, the nullifier set, every anchor and every encrypted output, and
//! accepts a transaction only when the real verifiers accept its proofs.

use std::{collections::BTreeSet, time::Instant};

use orchard::{
    circuit::{
        KeyCommitment, KeySwitchPath, KeySwitchRoot, KeySwitchTree, LegacyLeaf, RecoveryPath,
        RecoveryTree,
    },
    keys::OutgoingViewingKey,
    note::{ExtractedNoteCommitment, Rho},
    Note,
};
use serde::{Deserialize, Serialize};

use crate::{
    circuits::Circuits,
    tx::{Kind, Output, Transaction, H32},
};

/// The roots of both trees after a block. A transaction names only the note root,
/// and the node looks up the key switch root that goes with it. The pair is unique
/// because every block adds notes, a key switch's included, and this chain never
/// reorganizes. A wallet that could pick the key switch root could use an old one,
/// which narrows down who is paying, or make one up.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Anchor {
    /// The note commitment tree's root.
    pub notes: H32,
    /// The key switch tree's root.
    pub key_switches: H32,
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
    /// The note tree positions it added.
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
    /// The note tree positions it added.
    pub positions: Vec<u32>,
    /// The key switch tree position it added, for a key switch.
    pub key_switch: Option<u32>,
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
    /// Every revealed nullifier.
    pub nullifiers: BTreeSet<H32>,
    /// The roots after each block: the anchors a transaction may use.
    pub anchors: Vec<Anchor>,
    /// The blocks.
    pub blocks: Vec<Block>,
    /// Every output, in tree order: the note commitment tree's leaves.
    pub outputs: Vec<ChainOutput>,
}

impl ChainOutput {
    /// Its leaf in the note commitment tree.
    fn leaf(&self) -> LegacyLeaf {
        let cmx = Option::from(ExtractedNoteCommitment::from_bytes(&self.output.cmx.0));
        let rho = Option::from(Rho::from_bytes(&self.rho.0));
        LegacyLeaf::from_parts(
            cmx.expect("the node checked the commitment"),
            rho.expect("the node checked the nullifier"),
        )
    }
}

impl Chain {
    /// The note commitment tree.
    fn notes(&self) -> RecoveryTree {
        RecoveryTree::build(self.outputs.iter().map(ChainOutput::leaf)).expect("a small tree")
    }

    /// The commitment `C` of every key switch, in the key switch tree's order. A
    /// repeated `C` adds another leaf.
    pub fn key_switches(&self) -> Vec<KeyCommitment> {
        self.blocks
            .iter()
            .filter_map(|block| block.tx.as_ref()?.kind.commitment())
            .map(|commitment| KeyCommitment::from_bytes(*commitment))
            .collect()
    }

    /// The key switch tree.
    fn key_switch_tree(&self) -> KeySwitchTree {
        KeySwitchTree::build(self.key_switches()).expect("a small tree")
    }

    /// The current roots.
    pub fn anchor(&self) -> Anchor {
        Anchor {
            notes: H32(self.notes().anchor().to_bytes()),
            key_switches: H32(self.key_switch_tree().root().to_bytes()),
        }
    }

    /// The next block height.
    pub fn height(&self) -> u32 {
        self.blocks.len() as u32
    }

    /// The path of `note` at `position` to the current note root.
    pub fn path(&self, position: u32, note: &Note) -> Option<RecoveryPath> {
        self.notes().path(position, LegacyLeaf::from(note))
    }

    /// The path of the key switch at `position` to the current key switch root.
    pub fn key_switch_path(&self, position: u32) -> Option<KeySwitchPath> {
        let commitment =
            KeyCommitment::from_bytes(self.key_switches().get(position as usize)?.to_bytes());
        self.key_switch_tree().path(position, &commitment)
    }

    /// Mints `notes` in one block, as encrypted outputs that anyone can read, like a
    /// shielded coinbase's.
    pub fn mint(&mut self, label: &str, notes: &[Note]) -> Vec<u32> {
        let ovk = OutgoingViewingKey::from([0; 32]);
        let positions = notes
            .iter()
            .map(|note| self.add_output(H32(note.rho().to_bytes()), Output::encrypt(&ovk, note)))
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
                positions.push(self.add_output(*nullifier, output.clone()));
            }
        }
        // The block's transaction adds the leaf, see `key_switches`.
        let key_switch = tx
            .kind
            .commitment()
            .map(|_| self.key_switches().len() as u32);
        self.close_block(label, Some(tx), positions.clone());
        Ok(Receipt {
            height,
            positions,
            key_switch,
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
        check("has every output's payload".into(), &mut || {
            tx.joinsplits
                .iter()
                .flat_map(|joinsplit| &joinsplit.outputs)
                .all(|output| output.payload.is_full())
        });
        check("not expired".into(), &mut || {
            tx.expiry_height == 0 || height <= tx.expiry_height
        });
        check("value pool deltas sum to zero".into(), &mut || {
            tx.balances()
        });
        let anchor = self.anchors.iter().find(|past| past.notes == tx.anchor);
        check("anchor is a past root".into(), &mut || anchor.is_some());
        let mut seen = BTreeSet::new();
        for (i, (joinsplit, proof)) in tx.joinsplits.iter().zip(&tx.proofs).enumerate() {
            check(format!("JoinSplit {i}: nullifiers are new"), &mut || {
                joinsplit.nullifiers.iter().all(|nullifier| {
                    !self.nullifiers.contains(nullifier) && seen.insert(*nullifier)
                })
            });
            match &tx.kind {
                Kind::KeySwitch {
                    commitment,
                    auth_proof,
                } => check(
                    format!("JoinSplit {i}: validity and authorization proofs verify for C"),
                    &mut || {
                        circuits.verify_key_switch(
                            joinsplit,
                            tx.anchor.0,
                            &KeyCommitment::from_bytes(*commitment),
                            auth_proof,
                            sighash,
                            proof,
                        )
                    },
                ),
                Kind::Payment => check(
                    format!("JoinSplit {i}: payment proof verifies"),
                    &mut || {
                        anchor.is_some_and(|anchor| {
                            circuits.verify_payment(
                                joinsplit,
                                tx.anchor.0,
                                &KeySwitchRoot::from_bytes(anchor.key_switches.0),
                                sighash,
                                proof,
                            )
                        })
                    },
                ),
            }
        }
        checks
    }

    /// Appends `output`, whose note takes `rho`, for wallets to scan. Returns its
    /// position in the note tree.
    fn add_output(&mut self, rho: H32, output: Output) -> u32 {
        let height = self.height();
        let position = self.outputs.len() as u32;
        self.outputs.push(ChainOutput {
            position,
            height,
            rho,
            output,
        });
        position
    }

    /// Records a block and the roots after it as an anchor.
    fn close_block(&mut self, label: &str, tx: Option<Transaction>, positions: Vec<u32>) {
        self.blocks.push(Block {
            height: self.height(),
            label: label.into(),
            tx,
            positions,
        });
        self.anchors.push(self.anchor());
    }
}
