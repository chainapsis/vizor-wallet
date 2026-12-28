//! The phone: a wallet that holds only the viewing key, `s` and the Bonsai public
//! key. It finds its notes by trial decryption and picks the ones a transaction spends.

use key_switch::{
    build::{payment_fee, KeySwitchBatch, Prepared, LARGEST},
    config::PAYMENT_SIZES,
    device::Profile,
    tx::{hex_bytes, zec, Memo, H32},
    wire::{self, Response},
};
use orchard::{
    circuit::KeySwitchOrchardWitness,
    hardware_wallet::{TrapdoorSecret, KEY_SWITCH_ORCHARD_INPUTS},
    keys::{FullViewingKey, Scope},
    note_encryption::OrchardDomain,
    Address, Note,
};
use serde::{Deserialize, Serialize};
use zcash_note_encryption::try_compact_note_decryption;
use zpq_blake2_144::PUBLIC_KEY_BYTES;

use crate::chain::Chain;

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

    /// What the builder takes of the keys.
    pub fn profile(&self) -> Result<Profile, String> {
        let keys = self.keys()?;
        let old = FullViewingKey::from_bytes(&keys.fvk).ok_or("invalid viewing key")?;
        Profile::new(
            old,
            TrapdoorSecret::from_bytes(keys.secret),
            keys.public_key,
        )
    }

    /// The address this wallet gave out before its key switch.
    pub fn old_address(&self) -> Result<Address, String> {
        Ok(self.profile()?.old_fvk().address_at(0u32, Scope::External))
    }

    /// The wallet's new receive address at diversifier index `index`.
    pub fn new_address(&self, index: u32) -> Result<Address, String> {
        Ok(self.profile()?.new_fvk().address_at(index, Scope::External))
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
        let Ok(profile) = self.profile() else {
            return;
        };
        let (old_fvk, new_fvk) = (profile.old_fvk(), profile.new_fvk());
        for output in &chain.outputs[self.scanned..] {
            for (fvk, old) in [(old_fvk, true), (new_fvk, false)] {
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
                nullifier: H32(note.nullifier(old_fvk).to_bytes()),
                spent: false,
            });
        }
        self.scanned_orchard = chain.orchard.len();
        for note in &mut self.orchard {
            note.spent = chain.orchard_nullifiers.contains(&note.nullifier);
        }
        for owned in &mut self.notes {
            let fvk = if owned.old { old_fvk } else { new_fvk };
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
            let target = amount + payment_fee(size);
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
            zec(i128::from(amount))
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

    /// Builds a key switch of the notes at old addresses, the largest first since the first
    /// JoinSplit pays the fee.
    pub fn key_switch(&self, chain: &Chain) -> Result<Prepared, String> {
        let profile = self.profile()?;
        let tree = chain.orchard_tree();
        let old = tree.as_ref().map(|_| self.unspent_orchard());
        let old = old.unwrap_or_default();
        let mut notes = self.unspent(true);
        notes.sort_by_key(|owned| std::cmp::Reverse(owned.value()));
        let batch = KeySwitchBatch::next(notes.len(), old.len());
        notes.truncate(batch.ironwood_notes());
        let mut witnesses = Vec::new();
        if let Some(tree) = &tree {
            let proofs = old.chunks(KEY_SWITCH_ORCHARD_INPUTS);
            for notes in proofs.take(batch.orchard) {
                let paths = notes.iter().map(|note| tree.path(note.position));
                let paths = paths.collect::<Option<Vec<_>>>();
                witnesses.push(KeySwitchOrchardWitness::new(
                    profile.old_fvk().clone(),
                    tree.anchor(),
                    &paths.ok_or("note not in the Orchard tree")?,
                    rand::rng(),
                )?);
            }
        }
        let orchard = tree.filter(|_| !witnesses.is_empty());
        let orchard = orchard.map(|tree| (tree.anchor(), witnesses));
        profile.key_switch(chain.target(), &chain.inputs(&notes)?, orchard)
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
        let inputs = chain.inputs(&self.select(amount)?)?;
        (self.profile()?).payment(chain.target(), &inputs, recipient, amount, memo)
    }

    /// The notes that `prepared` spends, without the zero-value ones.
    pub fn spent<'a>(&'a self, prepared: &'a Prepared) -> impl Iterator<Item = &'a OwnedNote> {
        let inputs = prepared.built.iter().flat_map(|built| &built.inputs);
        inputs.filter_map(|note| {
            let note = wire::note_bytes(note);
            self.notes.iter().find(|owned| owned.note == note)
        })
    }
}

/// The total value of `notes`.
pub fn total(notes: &[OwnedNote]) -> u64 {
    notes.iter().map(OwnedNote::value).sum()
}

/// 32 random bytes.
pub fn random() -> [u8; 32] {
    let mut bytes = [0; 32];
    getrandom::getrandom(&mut bytes).expect("OS randomness");
    bytes
}
