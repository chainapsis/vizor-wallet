//! Bonsai payments from Ledger accounts, built only with `bonsai-hardware`. See
//! `docs/ledger/bonsai.md`.
//!
//! The device derives each Bonsai key from its seed. Setting one up returns the
//! public key, a tag and the top-tree leaves, which are stored here because
//! every signature needs a path through them. The SDK then provisions the
//! public key like a software key, under the account's synthetic fingerprint.
use super::*;
use crate::wallet::ledger::{
    bonsai::{self as device, Funding, LedgerBonsaiKey, PaymentProgress},
    device_account::DeviceAccountKey,
};
use std::ops::Range;
// Tests stand in for the device; see `tests::MockLedger`.
#[cfg(not(test))]
use device::{set_up_keys, sign_payment};
#[cfg(test)]
use tests::{set_up_keys, sign_payment};
use zakura_pq_keys::{
    PqKeyOrigin, PqKeyScope, PqProvisioningSigner, PqPublicKeyRecord, PqSignature,
    PqSignerCapabilities,
};

/// The coin type the testnet build of the Zcash app derives under. Bonsai runs on
/// Regtest or a Testnet fork, and that build serves both.
const TESTNET_COIN_TYPE: u32 = 1;

/// The account's ZIP 32 index when it is a Ledger account, else `None`.
pub(super) fn account_index(
    db: &WalletDatabase,
    id: AccountUuid,
) -> Result<Option<zip32::AccountId>, String> {
    let account = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    if keys::hardware_signer_kind(account.source()) != Some(keys::HardwareSignerKind::Ledger) {
        return Ok(None);
    }
    account
        .source()
        .key_derivation()
        .map(|d| Some(d.account_index()))
        .ok_or("Ledger account derivation metadata is unavailable".into())
}

/// Discovers the account's Bonsai receipts, setting up keys on the Ledger
/// whenever discovery needs more. Unlike software discovery this has no
/// overall timeout: each key takes the device about 11 s, and the Ledger
/// operation itself bounds the wait.
pub(crate) async fn refresh(
    path: &str,
    url: &str,
    uuid: &str,
    app_version: String,
) -> Result<bool, String> {
    let mut client = crate::wallet::sync_engine::open_lwd_channel(url)
        .await
        .map_err(error)?;
    let complete = refresh_inner(
        path,
        &mut client,
        uuid,
        Some(KeySource::Ledger(app_version)),
    )
    .await?
    .is_none();
    if complete {
        rebroadcast_account(path, &mut client, url, uuid).await;
    }
    Ok(complete)
}

pub(crate) fn ensure_import_table(path: &str) -> Result<(), String> {
    schema(&open_wallet_raw_conn_with_timeout(
        path,
        READ_DB_BUSY_TIMEOUT,
    )?)
}

pub(crate) fn store_import_key(
    ext: &zcash_client_sqlite::ExtensionTransaction<'_>,
    id: AccountUuid,
    key: &LedgerBonsaiKey,
) -> rusqlite::Result<()> {
    ext.execute(
        "INSERT INTO ext_vizor_ledger_bonsai_keys
         (account_uuid, key_index, public_key, tag, tree) VALUES (?1, ?2, ?3, ?4, ?5)",
        params![
            id.expose_uuid(),
            key.index,
            key.public_key,
            key.tag,
            key.tree()
        ],
    )?;
    Ok(())
}

fn schema(conn: &rusqlite::Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_ledger_bonsai_keys (
            account_uuid BLOB NOT NULL REFERENCES accounts(uuid) ON DELETE CASCADE,
            key_index INTEGER NOT NULL,
            public_key BLOB NOT NULL,
            tag BLOB NOT NULL,
            tree BLOB NOT NULL,
            PRIMARY KEY (account_uuid, key_index)
        );",
    )
    .map_err(error)
}

fn has_key_table(conn: &rusqlite::Connection) -> Result<bool, String> {
    conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='ext_vizor_ledger_bonsai_keys')",
            [],
            |row| row.get(0),
        )
        .map_err(error)
}

/// Derive the fixed external receiver without assuming a scanned chain tip.
/// The activation height selects the configured rules, not a wallet sync height.
pub(crate) fn receiver(
    network: WalletNetwork,
    key: &LedgerBonsaiKey,
) -> Result<BonsaiReceiver, String> {
    if key.index != 0 {
        return Err("Expected the first Ledger receive key".into());
    }
    let account = zip32::AccountId::try_from(key.account).map_err(|_| "Invalid Ledger account")?;
    let record = public_record(network, account, key)?;
    BonsaiReceiver::from_provisioned_key(
        &network,
        &record,
        bonsai_activation(network).ok_or("Bonsai is not configured")?,
    )
    .map_err(|_| "Invalid Ledger receive key for this network".to_owned())
}

/// Before first discovery the wallet may have only the device export.
/// Validate it again on reopen, including for imports made before address caching.
pub(crate) fn imported_address(
    conn: &rusqlite::Connection,
    network: WalletNetwork,
    id: AccountUuid,
) -> Result<Option<String>, String> {
    if !has_key_table(conn)? {
        return Ok(None);
    }
    let row = conn.query_row(
        "SELECT a.hd_account_index, k.public_key, k.tag, k.tree, sdk.public_key
         FROM ext_vizor_ledger_bonsai_keys k JOIN accounts a ON a.uuid=k.account_uuid
         LEFT JOIN pq_transparent_keys sdk ON sdk.account_id=a.id AND sdk.scope=0 AND sdk.key_index=0
         WHERE a.uuid=?1 AND a.key_source=?2 AND k.key_index=0",
        params![id.expose_uuid(), keys::KEY_SOURCE_LEDGER],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get::<_, Option<[u8; 40]>>(4)?)),
    ).optional().map_err(error)?;
    let Some((account, public_key, tag, tree, sdk_key)) = row else {
        return Ok(None);
    };
    if sdk_key.is_some_and(|stored| stored != public_key) {
        return Err("Ledger receive key does not match the provisioned key".into());
    }
    let key = LedgerBonsaiKey::new(account, 0, public_key, tag, tree)?;
    Ok(Some(receiver(network, &key)?.address()))
}

/// The first receive key can be stored before discovery issues its address.
pub(crate) fn has_receive_key(path: &str, id: AccountUuid) -> Result<bool, String> {
    let conn = open_readonly_conn(path)?;
    if !has_key_table(&conn)? {
        return Ok(false);
    }
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM ext_vizor_ledger_bonsai_keys WHERE account_uuid=?1 AND key_index=0)",
        [id.expose_uuid()],
        |row| row.get(0),
    )
    .map_err(error)
}

/// The keys the account's Ledger has set up.
fn stored_keys(path: &str, id: AccountUuid) -> Result<Vec<LedgerBonsaiKey>, String> {
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    schema(&conn)?;
    let account = {
        let db = open_wallet_db_for_read(path, bonsai_network())?;
        account_index(&db, id)?.ok_or("Not a Ledger account")?
    };
    let mut stmt = conn
        .prepare(
            "SELECT key_index, public_key, tag, tree FROM ext_vizor_ledger_bonsai_keys
             WHERE account_uuid=?1 ORDER BY key_index",
        )
        .map_err(error)?;
    let rows = stmt
        .query_map([id.expose_uuid()], |r| {
            Ok((
                r.get::<_, u32>(0)?,
                r.get::<_, [u8; 40]>(1)?,
                r.get::<_, [u8; 32]>(2)?,
                r.get::<_, Vec<u8>>(3)?,
            ))
        })
        .map_err(error)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(error)?;
    rows.into_iter()
        .map(|(index, public_key, tag, tree)| {
            LedgerBonsaiKey::stored(u32::from(account), index, public_key, tag, tree)
        })
        .collect()
}

fn store(path: &str, id: AccountUuid, keys: &[LedgerBonsaiKey]) -> Result<(), String> {
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    schema(&conn)?;
    for key in keys {
        conn.execute(
            "INSERT OR REPLACE INTO ext_vizor_ledger_bonsai_keys
             (account_uuid, key_index, public_key, tag, tree) VALUES (?1, ?2, ?3, ?4, ?5)",
            params![
                id.expose_uuid(),
                key.index,
                key.public_key,
                key.tag,
                key.tree()
            ],
        )
        .map_err(error)?;
    }
    Ok(())
}

/// The paired account as the device proves it holds it.
fn device_account(path: &str, id: AccountUuid) -> Result<DeviceAccountKey, String> {
    let metadata = keys::get_ledger_account_signing_metadata(
        path,
        bonsai_network(),
        &id.expose_uuid().to_string(),
    )?;
    Ok(DeviceAccountKey {
        account_index: metadata.account_index,
        coin_type: TESTNET_COIN_TYPE,
        public_key: metadata.device_public_key,
    })
}

/// Sets up the keys in `range` the Ledger has not yet set up, then provisions
/// them. Device work runs before the wallet write lock is taken.
pub(super) fn provision(
    path: &str,
    db: &mut WalletDatabase,
    id: AccountUuid,
    range: Range<PqKeyIndex>,
    app_version: Option<&str>,
) -> Result<bool, String> {
    let Some(account) = account_index(db, id)? else {
        return Ok(false);
    };
    let mut stored = stored_keys(path, id)?;
    let missing = (range.start.index()..range.end.index())
        .filter(|index| !stored.iter().any(|key| key.index == *index))
        .collect::<Vec<_>>();
    if !missing.is_empty() {
        let Some(app_version) = app_version else {
            return Ok(false);
        };
        let new = set_up_keys(&device_account(path, id)?, app_version, &missing)?;
        store(path, id, &new)?;
        stored.extend(new);
    }
    let fingerprint = db
        .get_account(id)
        .map_err(error)?
        .and_then(|a| a.source().key_derivation().map(|d| *d.seed_fingerprint()))
        .ok_or("Ledger account derivation metadata is unavailable")?;
    let mut signer = SetUpKeys {
        fingerprint,
        records: stored
            .into_iter()
            .map(|key| public_record(bonsai_network(), account, &key))
            .collect::<Result<_, String>>()?,
    };
    with_wallet_db_write_lock("bonsai.ledger_provision", || {
        proposal_locks::require_active_session()?;
        db.provision_pq_transparent_keys(id, &mut signer, range)
            .map(|()| true)
            .map_err(error)
    })
}

fn public_record(
    network: WalletNetwork,
    account: zip32::AccountId,
    key: &LedgerBonsaiKey,
) -> Result<PqPublicKeyRecord, String> {
    Ok(PqPublicKeyRecord {
        origin: PqKeyOrigin {
            network: network.network_type(),
            account,
            policy: PqKeyPolicy::first_slice(),
            scope: PqKeyScope::External,
            index: PqKeyIndex::new(key.index).ok_or("Invalid key index")?,
        },
        public_key: key.public_key,
    })
}

/// Hands the SDK the public keys a Ledger set up. It holds no secret, so it
/// provisions keys but cannot sign.
struct SetUpKeys {
    fingerprint: zip32::fingerprint::SeedFingerprint,
    records: Vec<PqPublicKeyRecord>,
}

impl PqSigner for SetUpKeys {
    type Error = String;

    /// The one policy the device derives, the first slice's.
    fn capabilities(&self) -> PqSignerCapabilities {
        let policy = PqKeyPolicy::first_slice();
        PqSignerCapabilities {
            network: bonsai_network().network_type(),
            schemes: vec![policy.scheme],
            profiles: vec![policy.profile],
            max_keygen_batch: None,
            max_sign_batch: None,
        }
    }

    /// The set-up keys for `indices`, refusing any the device has not set up.
    fn keygen_public(
        &mut self,
        account: zip32::AccountId,
        policy: PqKeyPolicy,
        indices: Range<PqKeyIndex>,
    ) -> Result<Vec<PqPublicKeyRecord>, String> {
        (indices.start.index()..indices.end.index())
            .map(|index| {
                self.records
                    .iter()
                    .find(|r| {
                        r.origin.account == account
                            && r.origin.policy == policy
                            && r.origin.index.index() == index
                    })
                    .copied()
                    .ok_or_else(|| format!("Ledger has not set up Bonsai key {index}"))
            })
            .collect()
    }

    /// Signing goes through the device, never through this provisioner.
    fn sign(
        &mut self,
        _requests: &[zakura_pq_keys::PqSignRequest],
    ) -> Result<Vec<PqSignature>, String> {
        Err("Ledger Bonsai keys sign only on the device".into())
    }
}

impl PqProvisioningSigner for SetUpKeys {
    /// The account's synthetic fingerprint with its set-up keys.
    fn provision_keys(
        &mut self,
        account: zip32::AccountId,
        policy: PqKeyPolicy,
        indices: Range<PqKeyIndex>,
    ) -> Result<(zip32::fingerprint::SeedFingerprint, Vec<PqPublicKeyRecord>), String> {
        Ok((
            self.fingerprint,
            self.keygen_public(account, policy, indices)?,
        ))
    }
}

/// The payment shown in Vizor, kept independently of the encoded request.
#[derive(Clone)]
pub(super) struct Shielding {
    pub address: String,
    pub recipient: orchard::Address,
    pub value: Zatoshis,
    pub change: Zatoshis,
    pub fee: Zatoshis,
}

fn prepare_shielding(r: &Request, pczt: &mut Pczt) -> Result<(), String> {
    let invalid = "Ledger shielding does not match the reviewed payment";
    let parse_error = |e| format!("Invalid shielding request: {e:?}");
    let Some(expected) = &r.shielding else {
        return if pczt.ironwood_bundle().map_err(parse_error)?.is_none() {
            Ok(())
        } else {
            Err(invalid.into())
        };
    };
    let pq = pczt.pq_transparent();
    if pq.inputs().is_empty()
        || pq.inputs().len() > device::MAX_PQ_INPUTS
        || !pczt.transparent().inputs().is_empty()
        || !pczt.transparent().outputs().is_empty()
        || pczt.has_sapling_or_orchard()
        || pczt.spends_ironwood_notes().map_err(parse_error)?
        || pczt.fee().map_err(parse_error)? != expected.fee
    {
        return Err(invalid.into());
    }
    let outputs = pczt.ironwood_outputs().map_err(parse_error)?;
    let [payment] = outputs.as_slice() else {
        return Err(invalid.into());
    };
    if payment.recipient != expected.recipient || payment.value != expected.value {
        return Err(invalid.into());
    }
    match (&pq.outputs()[..], r.change_index) {
        ([], None) if expected.change == Zatoshis::ZERO => (),
        ([out], Some(index))
            if out.txout().value() == expected.change
                && out.key_origins().len() == 1
                && out
                    .key_origins()
                    .values()
                    .filter_map(external_pq_key)
                    .any(|(_, i)| i == index) =>
        {
            ()
        }
        _ => return Err(invalid.into()),
    }
    pczt.verify_spent_coins(&r.funding).map_err(parse_error)?;
    // Finalization signs the padding spends. No funded shielded spend is allowed.
    pczt.finalize_io().map_err(parse_error)?;
    pczt.prove(super::super::pczt::ironwood_orchard_proving_key())
        .map_err(|e| format!("Ironwood proof failed: {e:?}"))?;
    Ok(())
}

fn independent_funding(
    path: &str,
    r: &Request,
    pczt: &mut Pczt,
    account: u32,
) -> Result<Funding, String> {
    let invalid = "Ledger funding does not match the reviewed payment";
    let db = open_wallet_db_for_read(path, bonsai_network())?;
    let (address,value,fee,source):(String,u64,u64,String)=open_readonly_conn(path)?.query_row(
        "SELECT address,value,fee,source_pool FROM ext_vizor_bonsai_payments WHERE proposal_id=?1 AND account_uuid=?2 AND recipient_pool='quantum_safe'",
        params![r.durable_id,r.account.expose_uuid()],|row|Ok((row.get(0)?,row.get(1)?,row.get(2)?,row.get(3)?))).map_err(error)?;
    let Destination::PqTransparent(receiver) =
        shielded::destination(&db, r.account, &address, target(&db)?)?
    else {
        return Err(invalid.into());
    };
    let [output] = &pczt.pq_transparent().outputs()[..] else {
        return Err(invalid.into());
    };
    if r.change_index.is_some()
        || r.shielding.is_some()
        || pczt.has_sapling_or_orchard()
        || !pczt.pq_transparent().inputs().is_empty()
        || !output.key_origins().is_empty()
        || output.txout().commitment().as_slice() != receiver.commitment().as_slice()
        || output.txout().value().into_u64() != value
        || pczt.fee().map_err(|_| invalid)?.into_u64() != fee
    {
        return Err(invalid.into());
    }
    pczt.verify_spent_coins(&r.funding).map_err(|_| invalid)?;
    match source.as_str() {
        "transparent"
            if !r.legacy.is_empty() && r.legacy.len() == pczt.transparent().inputs().len() =>
        {
            let viewing = db.get_unified_full_viewing_keys().map_err(error)?;
            let key = viewing
                .get(&r.account)
                .and_then(|v| v.p2pkh())
                .ok_or(invalid)?;
            let mut keys = vec![];
            for (&(scope, index), input) in r.legacy.iter().zip(pczt.transparent().inputs()) {
                let pk = key.derive_address_pubkey(scope, index).map_err(error)?;
                let script: transparent::address::Script =
                    transparent::address::TransparentAddress::from_pubkey(&pk)
                        .script()
                        .into();
                if script != input.script_pubkey().clone().into() {
                    return Err(invalid.into());
                }
                let branch = if scope == TransparentKeyScope::EXTERNAL {
                    0
                } else if scope == TransparentKeyScope::INTERNAL {
                    1
                } else {
                    return Err(invalid.into());
                };
                keys.push((branch, index.index(), pk.serialize()));
            }
            let change = signing_checks::legacy_change(&db, r, pczt)?;
            if change.is_some() {
                super::expose_legacy_change(path, r.durable_id)?;
            }
            Ok(Funding::Legacy {
                account,
                keys,
                change,
            })
        }
        "ironwood"
            if r.legacy.is_empty() && pczt.spends_ironwood_notes().map_err(|_| invalid)? =>
        {
            let change =
                shielded::fvk(&db, r.account)?.address_at(0u32, orchard::keys::Scope::Internal);
            if pczt
                .ironwood_outputs()
                .map_err(|_| invalid)?
                .iter()
                .any(|o| o.recipient != change)
            {
                return Err(invalid.into());
            }
            pczt.finalize_io()
                .map_err(|e| format!("Invalid Ironwood spend: {e:?}"))?;
            pczt.prove(super::super::pczt::ironwood_orchard_proving_key())
                .map_err(|e| format!("Ironwood proof failed: {e:?}"))?;
            Ok(Funding::Ironwood(account))
        }
        _ => Err(invalid.into()),
    }
}

/// Signs the payment on the Ledger, after checking it pays the
/// change key the proposal reserved, then the second leg `payment` builds from
/// it, if any, and returns that leg's signed PCZT. Reports `Broadcasting` once
/// the device is done, since storing and broadcasting are all that's left.
pub(super) fn sign(
    path: &str,
    r: &Request,
    pczt: &mut Pczt,
    app_version: &str,
    payment: Option<&device::SecondLeg>,
    progress: &dyn Fn(PaymentProgress),
) -> Result<Option<Vec<u8>>, String> {
    let account = device_account(path, r.account)?;
    let source = if r.pq_keys.is_empty() {
        independent_funding(path, r, pczt, account.account_index)?
    } else {
        prepare_shielding(r, pczt)?;
        Funding::Pq(
            stored_keys(path, r.account)?,
            r.shielding.as_ref().map(|s| s.address.clone()),
        )
    };
    // The device serializer checks each change output's commitment against its key.
    if let Some(index) = r.change_index {
        let pays_change = pczt.pq_transparent().outputs().iter().any(|output| {
            output
                .key_origins()
                .values()
                .filter_map(external_pq_key)
                .any(|(_, i)| i == index)
        });
        if !pays_change {
            return Err("Change does not belong to the signing account".into());
        }
    }
    let signed = sign_payment(
        &account,
        app_version,
        pczt,
        &r.funding,
        &source,
        payment,
        progress,
    )?;
    progress(PaymentProgress::Broadcasting);
    Ok(signed)
}

#[cfg(test)]
pub(super) mod tests;
