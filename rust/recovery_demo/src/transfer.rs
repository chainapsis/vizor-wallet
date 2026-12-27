//! The two frozen pools withdraw into a pair of Ironwood outputs. For the
//! Ironwood case the two real inputs come from rewards mined before NU9.
use super::scan::{ACTIVATION, Db, RECIPIENT, SENDER, Wallet, network};
use anyhow::{Context, Result, anyhow, ensure};
use orchard::{
    circuit::{
        ClosedPoolPath, LegacyLeaf, OrchardRecoveryKey, OrchardRecoveryWitness, RecoveryAnchor,
        RecoveryPath, SaplingRecoveryKey, SaplingRecoveryWitness,
        ironwood_joinsplit::{
            SpendingKeyJoinSplitInput, SpendingKeyJoinSplitKey, SpendingKeyJoinSplitWitness,
        },
    },
    keys::{FullViewingKey, Scope, SpendingKey},
    value::NoteValue,
};
use sapling::zip32::ExtendedSpendingKey;
use tonic::transport::Channel;
use zakura_pir_client::recovery_witness::{
    TreeState,
    ztreamer::{RootTrust, Ztreamer},
};
use zakura_recovery_tree::{Pool, SectionLevel};
use zcash_client_backend::{
    data_api::{InputSource, wallet::input_selection::LockFilter},
    proto::compact_formats::CompactBlock,
    recovery::RecoveryTreeRead,
    wallet::Note,
};
use zcash_primitives::transaction::v7::{
    Envelope, Header,
    ironwood_joinsplit::{
        Transaction,
        closed::{Source, Transfer},
    },
};
use zcash_protocol::{ShieldedPool, consensus::BranchId, value::Zatoshis};

pub fn key(seed: u8) -> SpendingKey {
    SpendingKey::from_zip32_seed(&[seed; 32], 1, zip32::AccountId::ZERO)
        .expect("valid public Regtest fixture")
}

fn sapling_parent() -> ExtendedSpendingKey {
    ExtendedSpendingKey::from_path(
        &ExtendedSpendingKey::master(&[SENDER; 32]),
        &[32, 1].map(zip32::ChildIndex::hardened),
    )
}

fn pair<T>(items: Vec<T>) -> Result<[T; 2]> {
    items
        .try_into()
        .map_err(|_| anyhow!("Expected two funded Regtest notes"))
}

pub enum Inputs {
    Sapling([(sapling::Note, u32); 2]),
    Orchard([(orchard::Note, u32); 2]),
    Ironwood([(orchard::Note, u32); 2]),
}

impl Inputs {
    pub fn load(wallet: &Wallet, records: &[CompactBlock], pool: Pool) -> Result<Self> {
        let db = &wallet.db;
        let account = wallet.account;
        let mut notes = Vec::new();
        match pool {
            Pool::Sapling => {
                for tx in records.iter().flat_map(|b| &b.vtx) {
                    for index in 0..tx.outputs.len() {
                        if let Some(note) = db.get_spendable_note(
                            &tx.txid(),
                            ShieldedPool::Sapling,
                            index.try_into()?,
                            (wallet.tip + 1).into(),
                            LockFilter::Unfiltered,
                        )? {
                            let Note::Sapling(n) = note.note() else {
                                anyhow::bail!("Wrong note pool")
                            };
                            notes.push((
                                n.clone(),
                                u64::from(note.note_commitment_tree_position()).try_into()?,
                            ));
                        }
                    }
                }
                Ok(Self::Sapling(pair(notes)?))
            }
            Pool::Orchard | Pool::Ironwood => {
                let selected = if pool == Pool::Orchard {
                    db.get_unspent_orchard_notes_at_historical_height(account, wallet.tip)?
                } else {
                    // Only the first two rewards. Later rewards and withdrawal proceeds
                    // must never substitute for these inputs.
                    db.get_unspent_ironwood_notes_at_historical_height(account, wallet.tip)?
                        .into_iter()
                        .filter(|n| matches!(n.mined_height().map(u32::from), Some(110 | 111)))
                        .collect()
                };
                let mut inputs = Vec::new();
                for note in selected {
                    inputs.push((
                        *note.note(),
                        u64::from(note.note_commitment_tree_position()).try_into()?,
                    ));
                }
                let inputs = pair(inputs)?;
                Ok(if pool == Pool::Orchard {
                    Self::Orchard(inputs)
                } else {
                    Self::Ironwood(inputs)
                })
            }
        }
    }

    pub fn value(&self) -> u64 {
        match self {
            Self::Sapling(notes) => notes.iter().map(|(n, _)| n.value().inner()).sum(),
            Self::Orchard(notes) | Self::Ironwood(notes) => {
                notes.iter().map(|(n, _)| n.value().inner()).sum()
            }
        }
    }

    pub fn fee(&self) -> u64 {
        if matches!(self, Self::Ironwood(_)) {
            64_000
        } else {
            128_000
        }
    }

    pub fn outputs(&self) -> Result<[u64; 2]> {
        let net = self
            .value()
            .checked_sub(self.fee())
            .filter(|v| *v >= 2)
            .context("Insufficient funds")?;
        Ok([net / 2, net - net / 2])
    }

    pub fn nullifiers(&self) -> [[u8; 32]; 2] {
        match self {
            Self::Sapling(notes) => {
                let nk = ExtendedSpendingKey::from_path(
                    &sapling_parent(),
                    &[zip32::ChildIndex::hardened(0)],
                )
                .to_diversifiable_full_viewing_key()
                .to_nk(zip32::Scope::External);
                std::array::from_fn(|i| notes[i].0.nf(&nk, notes[i].1.into()).0)
            }
            Self::Orchard(notes) | Self::Ironwood(notes) => {
                let fvk = FullViewingKey::from(&key(SENDER));
                notes.map(|(n, _)| n.nullifier(&fvk).to_bytes())
            }
        }
    }
}

fn siblings<const N: usize>(
    db: &Db,
    pool: Pool,
    position: u32,
    tree: &TreeState,
) -> Result<[Option<[u8; 32]>; N]> {
    let path = db
        .get_recovery_paths(SectionLevel::PRODUCTION, pool, &[position], tree)?
        .pop()
        .flatten()
        .context("Missing recovery path")?;
    ensure!(
        path.root() == &tree.root && path.path().position() == position,
        "Recovery path mismatch"
    );
    path.path()
        .siblings()
        .to_vec()
        .try_into()
        .map_err(|_| anyhow!("Wrong path depth"))
}

fn closed_path(db: &Db, pool: Pool, position: u32, tree: &TreeState) -> Result<ClosedPoolPath> {
    let leaf = db
        .recovery_notes(pool)?
        .into_iter()
        .find(|n| n.position == position)
        .and_then(|n| n.leaf)
        .context("Missing recovery leaf")?;
    // Both compact leaf formats end with the ephemeral key and compact ciphertext.
    let data = leaf.as_bytes();
    let (epk, ct) = data[data.len().checked_sub(84).context("Short recovery leaf")?..].split_at(32);
    Ok(ClosedPoolPath {
        position,
        epk: epk.try_into()?,
        ciphertext: ct.try_into()?,
        siblings: siblings(db, pool, position, tree)?,
    })
}

pub struct Signed {
    pub id: String,
    pub data: Vec<u8>,
}

impl Signed {
    fn encode(id: String, envelope: &Envelope) -> Result<Self> {
        let mut data = vec![];
        envelope.write(&mut data)?;
        Ok(Self { id, data })
    }
}

pub async fn prove(channel: Channel, wallet: &mut Wallet, inputs: Inputs) -> Result<Signed> {
    let recovery = Ztreamer::new(channel, "Regtest", RootTrust::TrustedEndpoint);
    let db = &mut wallet.db;
    let iw = recovery
        .update_compact(&network(), db, Pool::Ironwood)
        .await?
        .context("Missing Ironwood root")?;
    let header = Header {
        consensus_branch_id: BranchId::for_height(&network(), wallet.tip + 1).into(),
        expiry_height: u32::from(wallet.tip) + 20,
    };
    let fee = Zatoshis::from_u64(inputs.fee()).map_err(|_| anyhow!("Invalid fee"))?;
    let sk = key(SENDER);
    let recipient = FullViewingKey::from(&key(RECIPIENT)).address_at(0u32, Scope::External);
    let outputs = inputs
        .outputs()?
        .map(|v| (recipient, NoteValue::from_raw(v)));
    let mut rng = rand::rng();
    let iw_key = SpendingKeyJoinSplitKey::<2>::new().map_err(anyhow::Error::msg)?;
    let anchor = RecoveryAnchor::from_bytes(iw.root);
    if let Inputs::Ironwood(notes) = inputs {
        let mut spends = vec![];
        for (note, pos) in notes {
            let path = RecoveryPath::new(
                pos,
                LegacyLeaf::from(&note),
                siblings(db, Pool::Ironwood, pos, &iw)?,
            )
            .context("Invalid Ironwood path")?;
            spends.push(SpendingKeyJoinSplitInput::new(note, path));
        }
        let witness =
            SpendingKeyJoinSplitWitness::new(sk, anchor, pair(spends)?, outputs, &mut rng)
                .context("Invalid Ironwood witness")?;
        let tx = Transaction::prove(&iw_key, witness, header, fee, None, [[0; 512]; 2], &mut rng)
            .map_err(|e| anyhow!("Ironwood proof failed: {e:?}"))?;
        return Signed::encode(tx.txid().to_string(), tx.envelope());
    }

    let pool = if matches!(inputs, Inputs::Sapling(_)) {
        Pool::Sapling
    } else {
        Pool::Orchard
    };
    let frozen = recovery
        .update_compact_frozen(&network(), db, pool, ACTIVATION - 1)
        .await?
        .context("Missing frozen root")?;
    let (sap_key, sap, orchard_key, orchard);
    let source = match inputs {
        Inputs::Sapling(notes) => {
            let mut spends = vec![];
            for (note, pos) in notes {
                spends.push((
                    note,
                    zip32::Scope::External,
                    closed_path(db, pool, pos, &frozen)?,
                ));
            }
            sap = SaplingRecoveryWitness::new(&sapling_parent(), 0, frozen.root, pair(spends)?)
                .context("Invalid Sapling witness")?;
            sap_key = SaplingRecoveryKey::compile().map_err(anyhow::Error::msg)?;
            Source::Sapling(&sap_key, &sap)
        }
        Inputs::Orchard(notes) => {
            let mut spends = vec![];
            for (note, pos) in notes {
                spends.push((note, Scope::External, closed_path(db, pool, pos, &frozen)?));
            }
            orchard = OrchardRecoveryWitness::new(sk, frozen.root, pair(spends)?)
                .context("Invalid Orchard witness")?;
            orchard_key = OrchardRecoveryKey::compile().map_err(anyhow::Error::msg)?;
            Source::Orchard(&orchard_key, &orchard)
        }
        Inputs::Ironwood(_) => unreachable!("handled above"),
    };
    let fvk = FullViewingKey::from(&sk);
    let padding = std::array::from_fn(|_| SpendingKeyJoinSplitInput::dummy(&fvk, &mut rng));
    let witness = SpendingKeyJoinSplitWitness::new(sk, anchor, padding, outputs, &mut rng)
        .context("Invalid Ironwood outputs")?;
    let tx = Transfer::prove(source, &iw_key, witness, header, fee, &mut rng)
        .map_err(|e| anyhow!("Withdrawal proof failed: {e:?}"))?;
    Signed::encode(tx.txid().to_string(), tx.envelope())
}
