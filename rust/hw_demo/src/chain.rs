//! The demo chain: an in-process node that holds the note commitment tree, the
//! nullifier set, every anchor and every encrypted output, and the closed Orchard pool with
//! nullifiers of its own. It accepts a transaction only when the real verifiers accept its
//! proofs. With a Zakura [`Node`], that decides and mines instead, and this keeps what the
//! wallets read from its blocks.

use std::{collections::BTreeSet, time::Instant};

use key_switch::{
    build::{Input, Target},
    circuits::Circuits,
    config::EXPIRY_DELTA,
    tx::{hex_bytes, Kind, Output, Payload, Transaction, EMPTY_MEMO, H32},
};
use orchard::{
    circuit::{LegacyLeaf, OrchardRecoveryTree, RecoveryTree},
    keys::OutgoingViewingKey,
    note::{ExtractedNoteCommitment, Nullifier, RandomSeed, Rho},
    note_encryption::{CompactAction, OrchardDomain, OrchardNoteEncryption},
    value::NoteValue,
    Address, Note, NoteVersion,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use zcash_note_encryption::{Domain, EphemeralKeyBytes, ShieldedOutput, COMPACT_NOTE_SIZE};

use crate::{
    node::{Failure, Node},
    phone::{random, OwnedNote},
    verify::{self, KeySwitchKeys},
};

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

/// An action of the closed Orchard pool, as a compact block carries it.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct OrchardAction {
    /// The nullifier it revealed, which its note takes as `rho`.
    nullifier: H32,
    /// The commitment of the note it made.
    cmx: H32,
    /// The ephemeral public key.
    epk: H32,
    /// The start of the encrypted note plaintext: all of the note but its memo.
    #[serde(with = "hex_bytes")]
    enc: [u8; 52],
}

impl OrchardAction {
    /// The action that made `note`, an Orchard note.
    fn new(note: &Note) -> Self {
        let encryption = OrchardNoteEncryption::new(None, *note, EMPTY_MEMO);
        let enc = encryption.encrypt_note_plaintext();
        Self {
            nullifier: H32(note.rho().to_bytes()),
            cmx: H32(ExtractedNoteCommitment::from(note.commitment()).to_bytes()),
            epk: H32(OrchardDomain::epk_bytes(encryption.epk()).0),
            enc: *enc.first_chunk().expect("the note comes first"),
        }
    }

    /// This action as orchard's type.
    pub fn compact(&self) -> CompactAction {
        let nullifier = Option::from(Nullifier::from_bytes(&self.nullifier.0));
        let cmx = Option::from(ExtractedNoteCommitment::from_bytes(&self.cmx.0));
        CompactAction::from_parts(
            nullifier.expect("made from a note"),
            cmx.expect("made from a note"),
            EphemeralKeyBytes(self.epk.0),
            self.enc,
        )
    }
}

impl From<CompactAction> for OrchardAction {
    /// An action that a node mined.
    fn from(action: CompactAction) -> Self {
        let output: &dyn ShieldedOutput<OrchardDomain, COMPACT_NOTE_SIZE> = &action;
        Self {
            nullifier: H32(action.nullifier().to_bytes()),
            cmx: H32(action.cmx().to_bytes()),
            epk: H32(output.ephemeral_key().0),
            enc: *output.enc_ciphertext(),
        }
    }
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
    /// Every check, all passed.
    pub checks: Vec<Check>,
}

/// A rejected transaction: the first failed check, and every check.
#[derive(Clone, Debug)]
pub struct Rejection {
    /// What failed first.
    pub reason: String,
    /// Every check the node ran. None if it gave no answer, so it may still accept the
    /// transaction.
    pub checks: Vec<Check>,
}

impl From<String> for Rejection {
    /// No answer from the node.
    fn from(reason: String) -> Self {
        Self {
            reason,
            checks: Vec::new(),
        }
    }
}

/// The demo chain's state.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Chain {
    /// Every revealed nullifier.
    pub nullifiers: BTreeSet<H32>,
    /// The tree's root after each block: the anchors a transaction may use.
    pub anchors: Vec<H32>,
    /// The blocks.
    pub blocks: Vec<Block>,
    /// Every output, in tree order: the note commitment tree's leaves.
    pub outputs: Vec<ChainOutput>,
    /// Every action of the Orchard pool, which closed before this chain's first block.
    pub orchard: Vec<OrchardAction>,
    /// Every nullifier that a key switch of old Orchard notes revealed.
    pub orchard_nullifiers: BTreeSet<H32>,
    /// The Zakura node whose chain this follows, if any.
    pub node: Option<Node>,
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
    /// The note commitment tree, or `None` if it has no note yet.
    fn notes(&self) -> Option<RecoveryTree> {
        RecoveryTree::build(self.outputs.iter().map(ChainOutput::leaf))
    }

    /// The current root. Callers wait for a note, since an empty tree has none.
    pub fn anchor(&self) -> H32 {
        self.root().expect("a note")
    }

    /// The current root, or `None` if the tree has no note yet.
    fn root(&self) -> Option<H32> {
        self.notes().map(|notes| H32(notes.anchor().to_bytes()))
    }

    /// The tree of the closed Orchard pool, or `None` if it never had a note.
    pub fn orchard_tree(&self) -> Option<OrchardRecoveryTree> {
        let actions: Vec<_> = self.orchard.iter().map(OrchardAction::compact).collect();
        OrchardRecoveryTree::build(&actions)
    }

    /// The next block height.
    pub fn height(&self) -> u32 {
        self.blocks.len() as u32
    }

    /// What a transaction for the next block is built on.
    pub fn target(&self) -> Target {
        Target {
            anchor: self.anchor(),
            expiry_height: self.height() + EXPIRY_DELTA,
        }
    }

    /// The `notes` with their paths to the current root.
    pub fn inputs(&self, notes: &[OwnedNote]) -> Result<Vec<Input>, String> {
        let tree = self.notes().ok_or("the tree has no note")?;
        let input = |owned: &OwnedNote| {
            let note = owned.note();
            let path = tree.path(owned.position, LegacyLeaf::from(&note));
            path.map(|path| Input { note, path })
        };
        let inputs = notes.iter().map(input).collect::<Option<_>>();
        inputs.ok_or_else(|| "note not in the tree".into())
    }

    /// Makes the notes the wallets start with, each a value to an address: `orchard` in the
    /// pool that closes, then one block for each list of `ironwood`. On a Zakura node, which
    /// needs a new chain, the blocks' rewards pay them, and the rest of each goes to `rest`.
    pub fn fund(
        &mut self,
        orchard: &[(Address, u64)],
        ironwood: &[Vec<(Address, u64)>],
        rest: Address,
    ) -> Result<(), String> {
        const LABEL: &str = "Starting notes";
        let Some(node) = self.node.clone() else {
            let notes = |notes: &[(Address, u64)], version| {
                let notes = notes.iter();
                notes
                    .map(|&(address, value)| new_note(address, value, version))
                    .collect::<Result<Vec<_>, _>>()
            };
            self.mint_orchard(&notes(orchard, NoteVersion::V2)?);
            for rewards in ironwood {
                self.mint(LABEL, &notes(rewards, NoteVersion::V3)?);
            }
            return Ok(());
        };
        if node.height()? > 0 {
            return Err("the node already has blocks. Start it again for a new chain".into());
        }
        node.mine_reward(orchard, rest)?;
        for rewards in ironwood {
            node.mine_reward(rewards, rest)?;
        }
        self.sync(&node, LABEL, None)?;
        Ok(())
    }

    /// Adds the blocks that `node` mined since the last one here. The block with `ours` gets
    /// `label`, or all of them if there is no such transaction. Returns that block's height
    /// and what the transaction added to the note tree.
    fn sync(
        &mut self,
        node: &Node,
        label: &str,
        ours: Option<&Transaction>,
    ) -> Result<Option<(u32, Vec<u32>)>, String> {
        let txid = ours.map(|tx| H32(tx.txid()));
        let tip = node.height()?;
        let mut found = None;
        for height in self.height()..=tip {
            let mut positions = Vec::new();
            let mut mined_ours = false;
            for mined in node.block(height)? {
                self.orchard.extend(mined.orchard);
                self.orchard_nullifiers.extend(mined.orchard_nullifiers);
                self.nullifiers.extend(mined.nullifiers);
                let outputs = mined.outputs.into_iter();
                let added: Vec<_> = outputs
                    .map(|(rho, output)| self.add_output(rho, output))
                    .collect();
                positions.extend(&added);
                if Some(mined.txid) == txid {
                    mined_ours = true;
                    found = Some((height, added));
                }
            }
            let label = if mined_ours || ours.is_none() {
                label
            } else {
                "Block reward"
            };
            self.close_block(label, ours.filter(|_| mined_ours).cloned(), positions);
        }
        // The wallets' proofs need the node's tree, down to the last leaf.
        if node.root(tip)? != self.root() {
            return Err(
                "the node has another note tree. If it was started again, start over here too"
                    .into(),
            );
        }
        Ok(found)
    }

    /// Has `node` verify `tx` and mine it in a new block, and adds that here.
    fn submit_to_node(
        &mut self,
        node: &Node,
        label: &str,
        tx: &Transaction,
    ) -> Result<Receipt, Rejection> {
        // The chain already has a transaction that an app sent right before it closed.
        let mut mined = self.sync(node, label, Some(tx))?;
        let mut checks = Vec::new();
        if mined.is_none() {
            let start = Instant::now();
            let answer = node.call("sendrawtransaction", json!([hex::encode(tx.encode())]));
            let mut check = |name: &str, ok| {
                checks.push(Check {
                    name: name.into(),
                    ok,
                    millis: start.elapsed().as_millis() as u64,
                });
            };
            match answer {
                Ok(_) => check("the Zakura node verifies it", true),
                Err(Failure::Refused(reason)) => {
                    check("the Zakura node verifies it", false);
                    return Err(Rejection { reason, checks });
                }
                Err(failure) => return Err(String::from(failure).into()),
            }
            node.call("generate", json!([1])).map_err(String::from)?;
            mined = self.sync(node, label, Some(tx))?;
        }
        let (height, positions) =
            mined.ok_or_else(|| "the node's next block doesn't have it".to_owned())?;
        Ok(Receipt {
            height,
            positions,
            checks,
        })
    }

    /// Mints `notes` in one block, as encrypted outputs that anyone can read, like a
    /// shielded coinbase's.
    pub fn mint(&mut self, label: &str, notes: &[Note]) -> Vec<u32> {
        let ovk = OutgoingViewingKey::from([0; 32]);
        let positions = notes
            .iter()
            .map(|note| {
                let output = Output::encrypt(&ovk, note, &EMPTY_MEMO).expect("an Ironwood note");
                self.add_output(H32(note.rho().to_bytes()), output)
            })
            .collect::<Vec<_>>();
        self.close_block(label, None, positions.clone());
        positions
    }

    /// Adds `notes` to the Orchard pool, as if they were made before it closed.
    pub fn mint_orchard(&mut self, notes: &[Note]) {
        self.orchard.extend(notes.iter().map(OrchardAction::new));
    }

    /// Verifies `tx` and, if every check passes, adds it in a new block.
    pub fn submit(
        &mut self,
        label: &str,
        tx: Transaction,
        circuits: &Circuits,
    ) -> Result<Receipt, Rejection> {
        if let Some(node) = self.node.clone() {
            return self.submit_to_node(&node, label, &tx);
        }
        let checks = self.verify(&tx, circuits);
        if let Some(failed) = checks.iter().find(|check| !check.ok) {
            return Err(Rejection {
                reason: failed.name.clone(),
                checks,
            });
        }
        let height = self.height();
        let mut positions = Vec::new();
        for spend in tx.orchard.iter().flat_map(|bundle| &bundle.spends) {
            self.orchard_nullifiers.extend(&spend.nullifiers);
        }
        for joinsplit in &tx.joinsplits {
            self.nullifiers.extend(&joinsplit.nullifiers);
            for (nullifier, output) in joinsplit.nullifiers.iter().zip(&joinsplit.outputs) {
                // An output's rho is the nullifier of the input in its slot.
                positions.push(self.add_output(*nullifier, output.clone()));
            }
        }
        self.close_block(label, Some(tx), positions.clone());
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
        check("has every output's payload".into(), &mut || {
            tx.outputs()
                .all(|output| matches!(output.payload, Payload::Full(_)))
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
        if let Some(bundle) = &tx.orchard {
            check("only a key switch spends Orchard notes".into(), &mut || {
                tx.kind.commitment().is_some()
            });
            check(
                "has one proof per spend of Orchard notes".into(),
                &mut || !bundle.spends.is_empty() && bundle.proofs.len() == bundle.spends.len(),
            );
            check(
                "Orchard anchor is the closed pool's root".into(),
                &mut || {
                    (self.orchard_tree())
                        .is_some_and(|tree| tree.anchor().to_bytes() == bundle.anchor.0)
                },
            );
            let mut seen = BTreeSet::new();
            for (i, spend) in bundle.spends.iter().enumerate() {
                check(
                    format!("Orchard spend {i}: nullifiers are new"),
                    &mut || {
                        spend.nullifiers.iter().all(|nullifier| {
                            !self.orchard_nullifiers.contains(nullifier) && seen.insert(*nullifier)
                        })
                    },
                );
            }
        }
        let mut seen = BTreeSet::new();
        for (i, joinsplit) in tx.joinsplits.iter().enumerate() {
            check(format!("JoinSplit {i}: nullifiers are new"), &mut || {
                joinsplit.nullifiers.iter().all(|nullifier| {
                    !self.nullifiers.contains(nullifier) && seen.insert(*nullifier)
                })
            });
        }
        match &tx.kind {
            Kind::KeySwitch {
                commitment,
                auth_proof,
            } => {
                // A node has these keys ready, so compiling them isn't part of the check's time.
                let keys = KeySwitchKeys::new(circuits);
                let proofs = match tx.orchard {
                    Some(_) => "the authorization proof and every validity and Orchard proof",
                    None => "the authorization proof and every validity proof",
                };
                check(format!("{proofs} verify for C"), &mut || {
                    keys.as_ref().is_ok_and(|keys| {
                        verify::key_switch(circuits, keys, tx, commitment, auth_proof)
                    })
                })
            }
            Kind::Payment => {
                let mut first_input = 0;
                for (i, (joinsplit, proof)) in tx.joinsplits.iter().zip(&tx.proofs).enumerate() {
                    check(
                        format!("JoinSplit {i}: payment proof verifies"),
                        &mut || {
                            let anchor = tx.anchor.0;
                            verify::payment(
                                circuits,
                                joinsplit,
                                anchor,
                                sighash,
                                first_input,
                                proof,
                            )
                        },
                    );
                    first_input += joinsplit.nullifiers.len() as u16;
                }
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

    /// Records a block and the root after it as an anchor.
    fn close_block(&mut self, label: &str, tx: Option<Transaction>, positions: Vec<u32>) {
        self.blocks.push(Block {
            height: self.height(),
            label: label.into(),
            tx,
            positions,
        });
        self.anchors.extend(self.root());
    }
}

/// A note of `value` and `version` to `address`, with fresh randomness.
pub(crate) fn new_note(address: Address, value: u64, version: NoteVersion) -> Result<Note, String> {
    for _ in 0..8 {
        let rho = random();
        let mut rho_bytes = rho;
        rho_bytes[31] &= 0x3f;
        let Some(rho) = Option::from(Rho::from_bytes(&rho_bytes)) else {
            continue;
        };
        let Some(rseed) = Option::from(RandomSeed::from_bytes(random(), &rho)) else {
            continue;
        };
        let value = NoteValue::from_raw(value);
        if let Some(note) = Option::from(Note::from_parts(address, value, rho, rseed, version)) {
            return Ok(note);
        }
    }
    Err("no note for this randomness".into())
}
