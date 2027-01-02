//! Independent source-note oracle for the external devnet driver.
//! Never use the proposal being checked to decide which notes should have been spent.
use crate::scan::{Seed, Wallet};
use anyhow::{Result, anyhow};
use orchard::keys::{FullViewingKey, SpendingKey};
use sapling::zip32::ExtendedSpendingKey;
use secrecy::ExposeSecret;
use zakura_recovery_tree::Pool;
use zcash_client_backend::{
    data_api::{InputSource, wallet::input_selection::LockFilter},
    proto::compact_formats::CompactBlock,
    wallet::Note,
};
use zcash_protocol::ShieldedPool;

fn key(seed: &Seed) -> SpendingKey {
    SpendingKey::from_zip32_seed(seed.expose_secret(), 1, zip32::AccountId::ZERO)
        .expect("valid BIP39 fixture")
}

fn sapling_parent(seed: &Seed) -> ExtendedSpendingKey {
    ExtendedSpendingKey::from_path(
        &ExtendedSpendingKey::master(seed.expose_secret()),
        &[32, 1].map(zip32::ChildIndex::hardened),
    )
}

fn pair<T>(items: Vec<T>) -> Result<[T; 2]> {
    items
        .try_into()
        .map_err(|_| anyhow!("Expected two funded devnet notes"))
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
                    db.get_unspent_ironwood_notes_at_historical_height(account, wallet.tip)?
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

    pub fn nullifiers(&self, seed: &Seed) -> [[u8; 32]; 2] {
        match self {
            Self::Sapling(notes) => {
                let nk = ExtendedSpendingKey::from_path(
                    &sapling_parent(seed),
                    &[zip32::ChildIndex::hardened(0)],
                )
                .to_diversifiable_full_viewing_key()
                .to_nk(zip32::Scope::External);
                std::array::from_fn(|i| notes[i].0.nf(&nk, notes[i].1.into()).0)
            }
            Self::Orchard(notes) | Self::Ironwood(notes) => {
                let fvk = FullViewingKey::from(&key(seed));
                notes.map(|(n, _)| n.nullifier(&fvk).to_bytes())
            }
        }
    }
}
