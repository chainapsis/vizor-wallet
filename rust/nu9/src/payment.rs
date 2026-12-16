//! Build real Ironwood spends, including a full sweep and mixed output bundles.
use anyhow::{Context, Result, ensure};
use bip0039::{English, Mnemonic};
use ironwood_pki_discovery::chain::rpc_delivery;
use ironwood_pki_protocol::{
    DISCOVERY_ACTION_BYTES, DiscoveryTag, KemDerivationScope, REGISTRATION_ACTION_BYTES,
    ZIP317_MARGINAL_FEE_ZAT, encode_registration_action, zip317_delivery_logical_actions,
};
use ironwood_regtest::{
    hybrid::{Recipient, Wallet, dummy},
    node::{ACTIVATION, Node, bytes},
    transaction::{self, Hash, VERSION},
    wallet::path,
};
use orchard::{
    Action, Note,
    builder::{Builder, BundleType},
    keys::{FullViewingKey, Scope, SpendAuthorizingKey, SpendingKey},
    note::{ExtractedNoteCommitment, Nullifier, TransmittedNoteCiphertext},
    note_encryption::{IronwoodDomain, NoteBytesData},
    tree::{MerkleHashOrchard, MerklePath},
    value::{NoteValue, ValueCommitment},
};
use serde::Serialize;
use serde_json::{Value, json};
use std::collections::HashSet;
use zcash_note_encryption::try_note_decryption;
use zeroize::Zeroizing;
use zip32::AccountId;

pub fn derive(phrase: &str) -> Result<SpendingKey> {
    let mnemonic = Mnemonic::<English>::from_phrase(phrase)
        .map_err(|_| anyhow::anyhow!("invalid mnemonic"))?;
    let seed = Zeroizing::new(mnemonic.to_seed(""));
    SpendingKey::from_zip32_seed(&seed[..], 1, AccountId::ZERO)
        .map_err(|_| anyhow::anyhow!("ZIP 32 derivation failed"))
}

pub fn receiver(key: &SpendingKey, node: &Node, index: u32) -> Result<Wallet> {
    Wallet::restore(
        *key.to_bytes(),
        &node.genesis,
        KemDerivationScope::External,
        index,
    )
}

/// Trial-decrypt the confirmed RPC data with an independent, ordinary Ironwood
/// incoming viewing key. In particular, do not infer a legacy credit by
/// subtracting the PQ credit from the amount the sender intended to pay.
fn ordinary_notes(tx: &Value, fvk: &FullViewingKey, scope: Scope) -> Result<Vec<Note>> {
    let ivk = fvk.to_ivk(scope).prepare();
    let mut notes = Vec::new();
    for data in tx["ironwood"]["actions"]
        .as_array()
        .context("missing actions")?
    {
        let action = Action::from_parts(
            Option::from(Nullifier::from_bytes(&bytes(&data["nullifier"])?))
                .context("invalid nullifier")?,
            bytes::<32>(&data["rk"])?.try_into()?,
            Option::from(ExtractedNoteCommitment::from_bytes(&bytes(&data["cmx"])?))
                .context("invalid commitment")?,
            TransmittedNoteCiphertext {
                epk_bytes: bytes(&data["ephemeralKey"])?,
                enc_ciphertext: NoteBytesData(bytes(&data["encCiphertext"])?),
                out_ciphertext: bytes(&data["outCiphertext"])?,
            },
            Option::from(ValueCommitment::from_bytes(&bytes(&data["cv"])?))
                .context("invalid value commitment")?,
            (),
        )?;
        if let Some((note, _, _)) =
            try_note_decryption(&IronwoodDomain::for_action(&action), &ivk, &action)
        {
            notes.push(note);
        }
    }
    Ok(notes)
}

/// A regtest witness cache, independent of the PIR services. Rebuild on a fork.
/// Reading full blocks locally is intentional. PIR never substitutes for consensus.
#[derive(Default)]
pub struct Chain {
    head: Option<(u32, Hash)>,
    leaves: Vec<MerkleHashOrchard>,
    nullifiers: HashSet<Hash>,
}

impl Chain {
    pub async fn update(&mut self, node: &Node) -> Result<u32> {
        let tip = node.tip().await?;
        let target = node.hash(tip).await?;
        let start = match self.head {
            Some((height, hash)) if height <= tip && node.hash(height).await? == hash => height + 1,
            _ => ACTIVATION,
        };
        // Stage the entire update. An RPC interruption or a mid-scan fork must
        // not leave half a branch in the next retry's Merkle path.
        let mut delta = Self::default();
        for height in start..=tip {
            let block = node.block(height).await?;
            for tx in block["tx"].as_array().context("missing transactions")? {
                if let Some(actions) = tx["ironwood"]["actions"].as_array() {
                    for action in actions {
                        let cmx = bytes(&action["cmx"])?;
                        delta.leaves.push(
                            Option::from(MerkleHashOrchard::from_bytes(&cmx))
                                .context("invalid commitment")?,
                        );
                        ensure!(
                            delta.nullifiers.insert(bytes(&action["nullifier"])?),
                            "duplicate nullifier"
                        );
                    }
                }
            }
        }
        ensure!(
            node.hash(tip).await? == target,
            "chain changed during witness update"
        );
        if start == ACTIVATION {
            *self = delta;
        } else {
            ensure!(
                self.nullifiers.is_disjoint(&delta.nullifiers),
                "repeated nullifier"
            );
            self.leaves.append(&mut delta.leaves);
            self.nullifiers.extend(delta.nullifiers);
        }
        self.head = Some((tip, target));
        Ok(tip)
    }

    pub fn witness(&self, key: &SpendingKey, note: &Note) -> Result<MerklePath> {
        let fvk = FullViewingKey::from(key);
        ensure!(
            fvk.scope_for_address(&note.recipient()).is_some(),
            "foreign note"
        );
        ensure!(
            !self.nullifiers.contains(&note.nullifier(&fvk).to_bytes()),
            "spent note"
        );
        let cmx = ExtractedNoteCommitment::from(note.commitment()).to_bytes();
        let pos = self
            .leaves
            .iter()
            .position(|v| v.to_bytes() == cmx)
            .context("note off chain")?;
        path(self.leaves.clone(), pos)
    }
}

#[derive(Clone, Copy, Serialize)]
pub struct Fee {
    pub outputs: u32,
    pub bytes: u32,
    pub extra: u32,
    pub logical: u32,
    pub marginal: u64,
    pub fee: u64,
}
impl Fee {
    pub fn quote(outputs: u32, bytes: u32) -> Self {
        let extra = zip317_delivery_logical_actions(outputs, bytes);
        let logical = outputs + extra;
        let marginal = ZIP317_MARGINAL_FEE_ZAT;
        Self {
            outputs,
            bytes,
            extra,
            logical,
            marginal,
            fee: u64::from(logical) * marginal,
        }
    }
}

pub enum Plan<'a> {
    Registration(&'a Wallet),
    Send {
        to: &'a Recipient,
        tags: &'a [DiscoveryTag],
        each: u64,
        legacy: Option<(&'a FullViewingKey, u64)>,
        sweep: bool,
    },
}

impl Plan<'_> {
    fn amounts(&self) -> Result<(Fee, u64)> {
        match self {
            Self::Registration(_) => Ok((Fee::quote(2, REGISTRATION_ACTION_BYTES), 0)),
            Self::Send {
                tags, each, legacy, ..
            } => {
                let count = u32::try_from(tags.len())?;
                ensure!((1..=10).contains(&count) && *each > 0);
                let total = each
                    .checked_mul(u64::from(count))
                    .and_then(|v| v.checked_add(legacy.map_or(0, |(_, n)| n)))
                    .context("amount overflow")?;
                Ok((
                    Fee::quote(
                        count + u32::from(legacy.is_some()) + 1,
                        DISCOVERY_ACTION_BYTES,
                    ),
                    total,
                ))
            }
        }
    }
}

#[derive(Clone)]
pub struct Fund {
    pub key: SpendingKey,
    pub note: Note,
}
#[derive(Serialize, Clone)]
pub struct Receipt {
    pub txid: String,
    pub height: u32,
    pub variant: u64,
    pub amount: u64,
    pub change: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub legacy: Option<u64>,
    #[serde(flatten)]
    pub price: Fee,
    #[serde(skip)]
    pub kem: Vec<Hash>,
    #[serde(skip)]
    pub residual: Option<Note>,
}

impl Fund {
    pub fn value(&self) -> u64 {
        self.note.value().inner()
    }

    pub async fn spend(&self, node: &Node, chain: &mut Chain, plan: Plan<'_>) -> Result<Receipt> {
        let (price, amount) = plan.amounts()?;
        let change = self
            .value()
            .checked_sub(amount)
            .and_then(|v| v.checked_sub(price.fee))
            .context("not enough funds")?;
        ensure!(
            (change == 0) == matches!(plan, Plan::Send { sweep: true, .. }),
            "unexpected sweep remainder"
        );
        let tip = chain.update(node).await?;
        let witness = chain.witness(&self.key, &self.note)?;
        let mut builder = Builder::new(
            BundleType::Transactional {
                bundle_required: true,
                pad_to_minimum: Some(price.outputs as u8),
            },
            VERSION,
            VERSION.default_flags(),
            witness.root(self.note.commitment().into()),
        )?;
        let fvk = FullViewingKey::from(&self.key);
        builder.add_spend(fvk.clone(), self.note, witness)?;
        let mut next = 0;
        if let Plan::Send {
            to,
            tags,
            each,
            legacy,
            ..
        } = &plan
        {
            for _ in *tags {
                builder.add_output(
                    Some(fvk.to_ovk(Scope::External)),
                    to.address,
                    NoteValue::from_raw(*each),
                    [0; 512],
                )?;
                next += 1;
            }
            if let Some((recipient, n)) = legacy {
                builder.add_output(
                    None,
                    recipient.address_at(0u32, Scope::External),
                    NoteValue::from_raw(*n),
                    [0; 512],
                )?;
                next += 1;
            }
        }
        if change != 0 {
            builder.add_output(
                None,
                fvk.address_at(tip, Scope::Internal),
                NoteValue::from_raw(change),
                [0; 512],
            )?;
        }
        let (bundle, meta) = builder.build::<i64>(rand::rng())?.context("empty bundle")?;
        let index = |i| meta.output_action_index(i).context("missing output");
        let residual = if change == 0 {
            None
        } else {
            let (note, _, _) = bundle
                .decrypt_output_with_key(index(next)?, &fvk.to_ivk(Scope::Internal))
                .context("decrypt change")?;
            ensure!(note.value().inner() == change);
            Some(note)
        };
        let mut actions = transaction::actions(&bundle);
        ensure!(actions.len() == price.outputs as usize);
        let mut kem = Vec::new();
        let mut ordinary = None;
        let entries = match plan {
            Plan::Registration(identity) => {
                let mut pad = vec![0; REGISTRATION_ACTION_BYTES as usize];
                rand::fill(&mut pad[4..]);
                vec![
                    encode_registration_action(identity.identity.ek()).to_vec(),
                    pad,
                ]
            }
            Plan::Send {
                to, tags, legacy, ..
            } => {
                let mut entries = vec![Vec::new(); actions.len()];
                for (n, tag) in tags.iter().enumerate() {
                    let slot = index(n)?;
                    let (note, _, memo) = bundle
                        .recover_output_with_ovk(slot, &fvk.to_ovk(Scope::External))
                        .context("outgoing plaintext")?;
                    let (entry, secrets) =
                        to.seal(&node.genesis, *tag, note, &memo, &mut actions[slot])?;
                    entries[slot] = entry;
                    kem.push(secrets.kem);
                }
                ordinary = legacy;
                for entry in &mut entries {
                    if entry.is_empty() {
                        *entry = dummy()?;
                    }
                }
                entries
            }
        };
        ensure!(entries.iter().all(|e| e.len() == price.bytes as usize));
        let ask = SpendAuthorizingKey::from(&self.key);
        let expected = entries.clone();
        let signed = tokio::task::spawn_blocking(move || {
            transaction::sign(bundle, None, &[ask], &actions, &entries, tip + 40)
        })
        .await??;
        node.broadcast(&signed).await?;
        let height = node.confirm(&signed).await?;
        let tx = node
            .call("getrawtransaction", json!([signed.txid, 1]))
            .await?;
        ensure!(tx["vin"] == json!([]) && tx["ironwood"]["valueBalanceZat"] == price.fee);
        ensure!(rpc_delivery(&tx["ironwood"])? == expected);
        ensure!(ordinary_notes(&tx, &fvk, Scope::Internal)? == residual.as_slice());
        let legacy = if let Some((recipient, expected)) = ordinary {
            let notes = ordinary_notes(&tx, recipient, Scope::External)?;
            ensure!(notes.len() == 1 && notes[0].value().inner() == expected);
            Some(notes[0].value().inner())
        } else {
            None
        };
        Ok(Receipt {
            txid: signed.txid,
            height,
            variant: tx["ironwood"]["bundleVariant"]
                .as_u64()
                .context("bundle variant")?,
            amount,
            change,
            legacy,
            price,
            kem,
            residual,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn authenticate_rpc_output_and_require_unspent_owned_commitment() -> Result<()> {
        let sk = Option::<SpendingKey>::from(SpendingKey::from_bytes([11; 32])).unwrap();
        let other = Option::<SpendingKey>::from(SpendingKey::from_bytes([13; 32])).unwrap();
        let fvk = FullViewingKey::from(&sk);
        let mut builder = Builder::new(
            BundleType::Transactional {
                bundle_required: true,
                pad_to_minimum: Some(1),
            },
            VERSION,
            VERSION.default_flags(),
            orchard::Anchor::empty_tree(),
        )?;
        builder.add_output(
            None,
            fvk.address_at(1u32, Scope::External),
            NoteValue::from_raw(71),
            [0; 512],
        )?;
        let (bundle, _) = builder.build::<i64>(rand::rng())?.context("no output")?;
        let a = transaction::actions(&bundle)[0];
        let mut tx = json!({"ironwood":{"actions":[{
            "cv":hex::encode(&a[..32]), "nullifier":hex::encode(&a[32..64]),
            "rk":hex::encode(&a[64..96]), "cmx":hex::encode(&a[96..128]),
            "ephemeralKey":hex::encode(&a[128..160]), "encCiphertext":hex::encode(&a[160..740]),
            "outCiphertext":hex::encode(&a[740..])
        }]}});
        let found = ordinary_notes(&tx, &fvk, Scope::External)?;
        assert_eq!(found.len(), 1);
        let note = found[0];
        assert_eq!(note.value().inner(), 71);
        assert!(ordinary_notes(&tx, &fvk, Scope::Internal)?.is_empty());
        tx["ironwood"]["actions"][0]["encCiphertext"] = json!(hex::encode([0; 580]));
        assert!(ordinary_notes(&tx, &fvk, Scope::External)?.is_empty());
        let mut chain = Chain::default();
        assert!(chain.witness(&sk, &note).is_err());
        chain
            .leaves
            .push(MerkleHashOrchard::from_cmx(&note.commitment().into()));
        chain.witness(&sk, &note)?;
        assert!(chain.witness(&other, &note).is_err());
        chain.nullifiers.insert(note.nullifier(&fvk).to_bytes());
        assert!(chain.witness(&sk, &note).is_err());
        Ok(())
    }

    #[test]
    fn reject_empty_overflowing_or_oversized_payment_plans() -> Result<()> {
        let network = [1; 32];
        let wallet = Wallet::restore([11; 32], &network, KemDerivationScope::External, 0)?;
        let to = Recipient::from_uri(&wallet.request()?)?;
        let tags = [to.first(&network); 11];
        let amounts = |count: usize, each| {
            Plan::Send {
                to: &to,
                tags: &tags[..count],
                each,
                legacy: None,
                sweep: false,
            }
            .amounts()
        };
        for (n, amount) in [(0, 1), (1, 0), (2, u64::MAX), (11, 1)] {
            assert!(amounts(n, amount).is_err());
        }
        let (price, value) = amounts(10, 25_000)?;
        assert_eq!((price.outputs, price.fee, value), (11, 66_000, 250_000));
        Ok(())
    }

    #[test]
    fn fee_includes_delivery_and_padding() {
        for n in [2, 3, 11] {
            let f = Fee::quote(n, 1120);
            assert_eq!(f.extra, 5 * n);
            assert_eq!(f.fee, 6000 * u64::from(n));
        }
        assert_eq!(Fee::quote(2, 1188).fee, 12000);
    }

    #[test]
    fn rejects_invalid_seed_without_returning_user_input() {
        let err = derive("not-a-mnemonic").err().unwrap();
        assert_eq!(err.to_string(), "invalid mnemonic");
    }
}
