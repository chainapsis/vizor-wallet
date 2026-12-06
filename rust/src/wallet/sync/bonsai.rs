//! Software-only Regtest payments. The ordinary Send API dispatches here for PQ receivers.
//! Quotes have no durable effects; reviewed requests reserve both consensus input namespaces.
use super::*;
use crate::wallet::{
    db::{open_wallet_raw_conn_with_timeout, READ_DB_BUSY_TIMEOUT},
    keys,
    network::bonsai_activation,
};
use ::pczt::v3::Pczt;
use rusqlite::{params, OptionalExtension};
use secrecy::{ExposeSecret, SecretVec};
use std::{collections::HashMap, sync::LazyLock};
use transparent::keys::{NonHardenedChildIndex, TransparentKeyScope};
use uuid::Uuid;
use zakura_pq_keys::{PqKeyIndex, PqKeyPolicy, PqSignRequest, PqSigner, SeedPqSigner};
use zcash_client_backend::{
    data_api::{
        wallet::input_selection::{LockFilter, LockedInputPolicy},
        Account, CoinbaseFilter, InputSource, WalletRead,
    },
    pq_transparent::{
        payment::{self, Destination, PaymentAmount, QuotedPayment, SelectedCoin},
        PqTransparentReceiver,
    },
};
use zcash_client_sqlite::wallet::pq_transparent::{
    IssuedReceiver, PqTransparentBalanceStatus, PqTransparentSync,
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_primitives::transaction::{fees::zip317::FeeRule, Transaction};
use zcash_protocol::{
    consensus::{BlockHeight, NetworkType},
    value::Zatoshis,
};

pub(crate) mod history;

fn error(e: impl std::fmt::Display) -> String {
    e.to_string()
}
fn indexed_value(path: &str, id: AccountUuid) -> Result<u64, String> {
    let conn = open_readonly_conn(path)?;
    conn.query_row("SELECT COALESCE(SUM(r.value_zat),0) FROM pq_transparent_receipts r JOIN accounts a ON a.id=r.account_id WHERE a.uuid=?1 AND r.spent_by IS NULL",
        [id.expose_uuid()],|r|r.get(0)).map_err(error)
}

pub(crate) fn balance(path: &str, uuid: &str) -> Result<Option<(u64, u64)>, String> {
    let id = keys::parse_account_uuid(uuid)?;
    let mut db = open_wallet_db_for_read(path, WalletNetwork::Regtest)?;
    let Some(tip) = db.chain_height().map_err(error)? else {
        return Ok(None);
    };
    let height = tip + 1;
    if require_index(path, id, height).is_err() {
        return Ok(None);
    }
    let PqTransparentBalanceStatus::Complete(confirmed) =
        db.pq_transparent_balance(id).map_err(error)?
    else {
        return Ok(None);
    };
    let total = confirmed.value.into_u64();
    let spendable = db
        .spendable_pq_transparent_coins(id, height)
        .map_err(error)?
        .iter()
        .try_fold(0u64, |sum, c| sum.checked_add(c.output.value().into_u64()))
        .ok_or("Quantum-Safe balance overflow")?;
    Ok(Some((total, spendable)))
}

#[derive(Clone)]
struct Request {
    path: String,
    account: AccountUuid,
    flow: String,
    durable_id: Uuid,
    envelope: Vec<u8>,
    funding: Vec<Transaction>,
    legacy: Vec<(TransparentKeyScope, NonHardenedChildIndex)>,
    pq_keys: Vec<zakura_pq_keys::PqPublicKeyRecord>,
    change_index: Option<u32>,
}
static PROCESS: LazyLock<String> = LazyLock::new(|| Uuid::new_v4().to_string());
static REQUESTS: LazyLock<Mutex<HashMap<u64, Request>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// A durable staging row precedes key issuance. Every fallible creation step is either
/// unwound here or found by recovery after process death; no caller receives a half draft.
struct DraftReservation<'a> {
    path: &'a str,
    account: AccountUuid,
    stage: Uuid,
    durable: Option<Uuid>,
    handle: Option<u64>,
    change: Option<u32>,
    committed: bool,
}

impl Drop for DraftReservation<'_> {
    fn drop(&mut self) {
        if self.committed {
            return;
        }
        let cleanup = || -> Result<(), String> {
            let mut db = open_wallet_db_for_read(self.path, WalletNetwork::Regtest)?;
            if let Some(id) = self.durable {
                db.cancel_pq_transparent_payment(id).map_err(error)?;
            }
            if let Some(handle) = self.handle {
                let lock = PROPOSAL_STORE.lock().map_err(error)?.locks.remove(&handle);
                if let Some(lock) = lock {
                    use zcash_client_backend::data_api::OutputLockStore;
                    for input in &lock.inputs {
                        db.unlock_output(input, lock.owner).map_err(error)?;
                    }
                    proposal_locks::release_with_timeout(
                        self.path,
                        lock.owner,
                        READ_DB_BUSY_TIMEOUT,
                    )?;
                }
                REQUESTS.lock().map_err(error)?.remove(&handle);
            }
            let conn = open_wallet_raw_conn_with_timeout(self.path, READ_DB_BUSY_TIMEOUT)?;
            if let Some(index) = self.change {
                return_change(&conn, self.account, index)?;
            }
            conn.execute(
                "DELETE FROM ext_vizor_bonsai_payments WHERE proposal_id=?1 OR proposal_id=?2",
                params![self.stage, self.durable],
            )
            .map_err(error)?;
            Ok(())
        };
        if let Err(e) = cleanup() {
            log::warn!("Quantum-Safe draft cleanup deferred to recovery: {e}");
        }
    }
}

fn return_change(conn: &rusqlite::Connection, id: AccountUuid, index: u32) -> Result<(), String> {
    conn.execute("UPDATE pq_transparent_key_pools SET issued_end=?2 WHERE account_id=(SELECT id FROM accounts WHERE uuid=?1)
        AND issued_end=?2+1 AND (highest_used IS NULL OR highest_used<?2)",params![id.expose_uuid(),index]).map_err(error)?;
    Ok(())
}

fn schema(path: &str) -> Result<(), String> {
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    conn.execute_batch("CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_payments (
        proposal_id BLOB PRIMARY KEY,
        account_uuid BLOB NOT NULL REFERENCES accounts(uuid) ON DELETE CASCADE,
        address TEXT NOT NULL, value INTEGER NOT NULL, fee INTEGER NOT NULL,
        txid TEXT, created INTEGER NOT NULL DEFAULT (unixepoch()), submitted INTEGER NOT NULL DEFAULT 0,
        change_index INTEGER, owner_process TEXT NOT NULL, last_attempt INTEGER NOT NULL DEFAULT 0,
        source_pool TEXT NOT NULL, recipient_owned INTEGER NOT NULL, expiry_height INTEGER NOT NULL
    );").map_err(error)
}

fn account(db: &WalletDatabase, id: AccountUuid) -> Result<zip32::AccountId, String> {
    let account = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    if keys::hardware_signer_kind(account.source()).is_some() {
        return Err("Quantum-Safe payments are not supported for hardware accounts".into());
    }
    account
        .source()
        .key_derivation()
        .map(|d| d.account_index())
        .ok_or("Account has no software signer".into())
}

fn target(db: &WalletDatabase) -> Result<BlockHeight, String> {
    use zcash_client_backend::data_api::transparent_ledger::{
        TransparentLedgerMode, TransparentLedgerRead,
    };
    if db.applied_transparent_policy().map_err(error)?.mode
        == TransparentLedgerMode::PrivateRequired
    {
        return Err("Public transparent discovery is disabled for this wallet".into());
    }
    let height = db
        .chain_height()
        .map_err(error)?
        .ok_or("Wallet must sync before a Quantum-Safe payment")?;
    let height = height + 1;
    send::ensure_send_outside_upgrade_edge(&WalletNetwork::Regtest, height)?;
    Ok(height)
}

/// Receiver classification is independent from activation, so unsupported builds can explain it.
pub(crate) fn is_receiver(encoded: &str, network: WalletNetwork) -> bool {
    use zcash_address::unified::PqScheme;
    use zcash_keys::address::Address;
    matches!(Address::decode(&network, encoded), Some(Address::Unified(ref a))
        if !a.has_orchard() && !a.has_sapling() && matches!(a.pq_transparent(),Some((PqScheme::Bonsai,_))))
}

pub(crate) fn should_route(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    to: &str,
) -> Result<bool, String> {
    if is_receiver(to, network) {
        if network != WalletNetwork::Regtest || bonsai_activation().is_none() {
            return Err("Quantum-Safe payments require an activated Regtest build".into());
        }
        return Ok(true);
    }
    if network != WalletNetwork::Regtest || bonsai_activation().is_none() {
        return Ok(false);
    }
    let id = keys::parse_account_uuid(uuid)?;
    // Existing destinations retain their ordinary funding policy while shielded funds exist.
    // A PQ-only wallet can also pay a legacy transparent recipient.
    let legacy_destination = matches!(
        zcash_keys::address::Address::decode(&network, to),
        Some(zcash_keys::address::Address::Transparent(_))
    );
    if !legacy_destination || indexed_value(path, id)? == 0 {
        return Ok(false);
    }
    let b = transactions::get_wallet_balance(path, network, uuid)?;
    Ok(b.sapling + b.orchard + b.ironwood == 0)
}

pub(crate) async fn refresh(
    path: &str,
    url: &str,
    uuid: &str,
    seed: Option<SecretVec<u8>>,
) -> Result<bool, String> {
    tokio::time::timeout(
        std::time::Duration::from_secs(60),
        refresh_inner(path, url, uuid, seed),
    )
    .await
    .map_err(|_| "Quantum-Safe discovery timed out; retry after sync".to_string())?
}

async fn refresh_inner(
    path: &str,
    url: &str,
    uuid: &str,
    seed: Option<SecretVec<u8>>,
) -> Result<bool, String> {
    proposal_locks::require_active_session()?;
    schema(path)?;
    let id = keys::parse_account_uuid(uuid)?;
    let mut db = open_wallet_db_for_read(path, WalletNetwork::Regtest)?;
    account(&db, id)?;
    recover_unsigned(path, &mut db, id)?;
    let mut client = crate::wallet::sync_engine::open_lwd_channel(url)
        .await
        .map_err(error)?;
    // Network calls never hold Vizor's process-wide wallet write lock.
    loop {
        proposal_locks::require_active_session()?;
        match db
            .sync_pq_transparent_account(&mut client, id)
            .await
            .map_err(error)?
        {
            PqTransparentSync::Complete(_) => {
                rebroadcast_pending(path, &mut client, &mut db, id).await?;
                return Ok(true);
            }
            PqTransparentSync::Provision(range) => {
                let Some(seed) = seed.as_ref() else {
                    // A partial window cannot establish that the inputs remain unspent.
                    // Keep signed bytes queued until the signer completes discovery.
                    return Ok(false);
                };
                verify_seed(&db, id, seed)?;
                let mut signer = SeedPqSigner::new(seed, &WalletNetwork::Regtest, target(&db)?)
                    .map_err(error)?;
                with_wallet_db_write_lock("bonsai.provision", || {
                    proposal_locks::require_active_session()?;
                    db.provision_pq_transparent_keys(id, &mut signer, range)
                        .map_err(error)
                })?;
            }
        }
    }
}

fn recover_unsigned(path: &str, db: &mut WalletDatabase, id: AccountUuid) -> Result<(), String> {
    with_wallet_db_write_lock("bonsai.recover_unsigned", || {
        let active = REQUESTS
            .lock()
            .map_err(error)?
            .values()
            .map(|r| r.durable_id)
            .collect::<std::collections::HashSet<_>>();
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
        let mut stmt=conn.prepare("SELECT m.proposal_id,m.change_index,p.id IS NOT NULL FROM ext_vizor_bonsai_payments m LEFT JOIN pq_transparent_proposals p ON p.id=m.proposal_id
            WHERE m.account_uuid=?1 AND m.txid IS NULL AND p.signed_tx IS NULL ORDER BY m.change_index DESC").map_err(error)?;
        let drafts = stmt
            .query_map([id.expose_uuid()], |r| {
                Ok((
                    r.get::<_, Uuid>(0)?,
                    r.get::<_, Option<u32>>(1)?,
                    r.get::<_, bool>(2)?,
                ))
            })
            .map_err(error)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(error)?;
        for (proposal, index, exists) in drafts {
            if active.contains(&proposal) {
                continue;
            }
            if !exists || db.cancel_pq_transparent_payment(proposal).map_err(error)? {
                if let Some(index) = index {
                    return_change(&conn, id, index)?;
                }
                conn.execute(
                    "DELETE FROM ext_vizor_bonsai_payments WHERE proposal_id=?1",
                    [proposal],
                )
                .map_err(error)?;
            }
        }
        let mut stmt=conn.prepare("SELECT p.id FROM pq_transparent_proposals p JOIN accounts a ON a.id=p.account_id WHERE a.uuid=?1 AND p.signed_tx IS NULL
            AND NOT EXISTS(SELECT 1 FROM ext_vizor_bonsai_payments m WHERE m.proposal_id=p.id)").map_err(error)?;
        let orphaned = stmt
            .query_map([id.expose_uuid()], |r| r.get::<_, Uuid>(0))
            .map_err(error)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(error)?;
        for proposal in orphaned {
            if !active.contains(&proposal) {
                db.cancel_pq_transparent_payment(proposal).map_err(error)?;
            }
        }
        Ok(())
    })
}

async fn rebroadcast_pending(
    path: &str,
    client:&mut zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient<tonic::transport::Channel>,
    db: &mut WalletDatabase,
    id: AccountUuid,
) -> Result<(), String> {
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    let mut stmt=conn.prepare("SELECT m.proposal_id FROM ext_vizor_bonsai_payments m JOIN pq_transparent_proposals p ON p.id=m.proposal_id
        WHERE m.account_uuid=?1 AND p.signed_tx IS NOT NULL AND m.last_attempt<unixepoch()-20 AND NOT EXISTS(SELECT 1 FROM pq_transparent_transactions t WHERE lower(hex(t.txid))=m.txid)").map_err(error)?;
    let pending = stmt
        .query_map([id.expose_uuid()], |r| r.get::<_, Uuid>(0))
        .map_err(error)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(error)?;
    drop(stmt);
    for proposal in pending {
        proposal_locks::require_active_session()?;
        account(db, id)?;
        let live = crate::wallet::sync_engine::get_latest_block(client)
            .await
            .map_err(error)?;
        if require_live_index(path, id, &live).is_err() {
            continue;
        }
        let raw = match db
            .pq_transparent_payment_for_broadcast(proposal, client)
            .await
        {
            Ok(raw) => raw,
            Err(_) => continue,
        };
        let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
            .map_err(error)?;
        conn.execute(
            "UPDATE ext_vizor_bonsai_payments SET txid=?2,last_attempt=unixepoch() WHERE proposal_id=?1",
            params![proposal,hex::encode(tx.txid().as_ref())],
        )
        .map_err(error)?;
        match crate::wallet::sync_engine::send_transaction_with_status(client, &raw).await {
            Ok(response)
                if super::broadcast::send_response_rejection_error(&response).is_none() =>
            {
                conn.execute(
                    "UPDATE ext_vizor_bonsai_payments SET submitted=1 WHERE proposal_id=?1",
                    [proposal],
                )
                .map_err(error)?;
            }
            _ => {}
        }
    }
    Ok(())
}

fn verify_seed(db: &WalletDatabase, id: AccountUuid, seed: &SecretVec<u8>) -> Result<(), String> {
    let a = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    let origin = a.source().key_derivation().ok_or("Missing derivation")?;
    if zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret()).as_ref()
        != Some(origin.seed_fingerprint())
    {
        return Err("The unlocked seed belongs to another wallet".into());
    }
    Ok(())
}

struct Inputs {
    selected: Vec<SelectedCoin>,
    funding: Vec<Transaction>,
    legacy: Vec<(TransparentKeyScope, NonHardenedChildIndex)>,
    pq_keys: Vec<zakura_pq_keys::PqPublicKeyRecord>,
}

impl Inputs {
    fn truncate(&mut self, count: usize) {
        let pq = self.pq_keys.len();
        self.selected.truncate(count);
        self.funding.truncate(count);
        self.pq_keys.truncate(count.min(pq));
        self.legacy.truncate(count.saturating_sub(pq));
    }
}

fn select_quote(
    source: &mut Inputs,
    exact: bool,
    quote: impl Fn(&[SelectedCoin]) -> Result<QuotedPayment, payment::PaymentError>,
) -> Result<QuotedPayment, String> {
    if !exact {
        return quote(&source.selected).map_err(|e| format!("Quantum-Safe payment: {e:?}"));
    }
    for end in 1..=source.selected.len() {
        match quote(&source.selected[..end]) {
            Ok(quote) => {
                source.truncate(end);
                return Ok(quote);
            }
            Err(payment::PaymentError::InsufficientFunds) => {}
            Err(e) => return Err(format!("Quantum-Safe payment: {e:?}")),
        }
    }
    Err("Not enough Quantum-Safe or transparent funds".into())
}

fn key_origin(
    db: &WalletDatabase,
    id: AccountUuid,
) -> Result<impl Fn(u32) -> zcash_primitives::transaction::pq::pczt::KeyOrigin, String> {
    let owner = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Missing account")?;
    let hd = owner
        .source()
        .key_derivation()
        .ok_or("Missing signing account")?;
    let fingerprint = hd.seed_fingerprint().to_bytes();
    let account = u32::from(hd.account_index());
    let policy = PqKeyPolicy::first_slice();
    Ok(move |index| {
        zcash_primitives::transaction::pq::pczt::KeyOrigin::new(
            fingerprint,
            account,
            index,
            policy.profile.code(),
            policy.derivation_version,
        )
    })
}

fn inputs(
    path: &str,
    db: &WalletDatabase,
    id: AccountUuid,
    height: BlockHeight,
) -> Result<Inputs, String> {
    let mut result = Inputs {
        selected: vec![],
        funding: vec![],
        legacy: vec![],
        pq_keys: vec![],
    };
    // This API verifies the outpoint, raw funding transaction, key and commitment together.
    let origin = key_origin(db, id)?;
    for coin in db
        .spendable_pq_transparent_coins(id, height)
        .map_err(error)?
    {
        result.pq_keys.push(coin.key);
        result.funding.push(coin.funding);
        result.selected.push(SelectedCoin::PqTransparent {
            origin: origin(coin.key.origin.index.index()),
            outpoint: coin.outpoint,
            coin: coin.output,
            public_key: coin.key.public_key,
        });
    }
    let receivers = db
        .get_transparent_receivers(id, true, false)
        .map_err(error)?;
    let addresses = receivers.keys().copied().collect::<Vec<_>>();
    // Use the same authority checks and confirmation/lock policy as ordinary transparent spends.
    let balances = transactions::get_wallet_balance(
        path,
        WalletNetwork::Regtest,
        &id.expose_uuid().to_string(),
    )?;
    if balances.transparent_authority != transactions::TransparentBalanceAuthority::Current {
        return Ok(result);
    }
    let outputs = db
        .get_spendable_transparent_outputs_for_addresses(
            &addresses,
            height.into(),
            crate::wallet::confirmations_policy(),
            CoinbaseFilter::AllTransparentOutputs,
            LockFilter::Policy(&LockedInputPolicy::default()),
        )
        .map_err(error)?;
    let ufvk = db.get_unified_full_viewing_keys().map_err(error)?;
    let key = ufvk
        .get(&id)
        .and_then(|v| v.p2pkh())
        .ok_or("Missing transparent viewing key")?;
    for output in outputs {
        let Some(metadata) = receivers.get(output.recipient_address()) else {
            continue;
        };
        let (Some(scope), Some(index)) = (metadata.scope(), metadata.address_index()) else {
            continue;
        };
        let public_key = key.derive_address_pubkey(scope, index).map_err(error)?;
        let point = output.outpoint().clone();
        let Some(funding) = db.get_transaction(*point.txid()).map_err(error)? else {
            continue;
        };
        result.legacy.push((scope, index));
        result.funding.push(funding);
        result.selected.push(SelectedCoin::Legacy {
            outpoint: point,
            coin: output.txout().clone(),
            public_key,
        });
    }
    Ok(result)
}

fn require_index(path: &str, id: AccountUuid, height: BlockHeight) -> Result<(), String> {
    let conn = open_readonly_conn(path)?;
    let stale: bool = conn.query_row("SELECT NOT EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1)
        OR EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND (k.scanned_height IS NOT ?2
        OR k.scanned_hash IS NOT (SELECT hash FROM blocks WHERE height=?2)))", params![id.expose_uuid(),u32::from(height)-1], |r|r.get(0)).map_err(error)?;
    if stale {
        return Err("Sync Quantum-Safe funds before sending".into());
    }
    Ok(())
}

fn require_live_index(
    path: &str,
    id: AccountUuid,
    live: &zcash_client_backend::proto::service::BlockId,
) -> Result<(), String> {
    let height = u32::try_from(live.height)
        .map_err(error)?
        .checked_add(1)
        .ok_or("Invalid chain height")?;
    require_index(path, id, height.into())?;
    let conn = open_readonly_conn(path)?;
    let hash: Vec<u8> = conn
        .query_row(
            "SELECT hash FROM blocks WHERE height=?1",
            [live.height],
            |r| r.get(0),
        )
        .map_err(error)?;
    if live.hash.len() != 32 || live.hash != hash {
        return Err("Quantum-Safe node and indexed wallet tips differ; sync before sending".into());
    }
    Ok(())
}

fn plan(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
    reserve: Option<&str>,
) -> Result<(QuotedPayment, Option<u64>), String> {
    proposal_locks::require_active_session()?;
    schema(path)?;
    let mut db = open_wallet_db_for_read(path, WalletNetwork::Regtest)?;
    let id = keys::parse_account_uuid(uuid)?;
    account(&db, id)?;
    let height = target(&db)?;
    require_index(path, id, height)?;
    let recipient = Destination::from_payment_address(&WalletNetwork::Regtest, height, to)
        .map_err(|e| format!("Unsupported Quantum-Safe recipient: {e:?}"))?
        .ok_or("Shielded recipients are not supported for Quantum-Safe funds yet")?;
    let mut source = inputs(path, &db, id, height)?;
    if source.selected.is_empty() {
        return Err("Not enough Quantum-Safe or transparent funds".into());
    }
    let rule = FeeRule::non_standard(
        Zatoshis::from_u64(crate::wallet::fees::marginal_fee(
            &WalletNetwork::Regtest,
            height,
        ))
        .map_err(error)?,
        2,
        150,
        34,
    )
    .ok_or("Invalid fee rule")?;
    // Same encoded output size, with no key issuance or reservation during fee and Max reads.
    let conn = open_readonly_conn(path)?;
    let origin = key_origin(&db, id)?;
    let commitment:[u8;32]=conn.query_row("SELECT k.commitment FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.key_index=0",[id.expose_uuid()],|r|r.get(0)).map_err(error)?;
    let change = payment::Change::PqTransparent {
        receiver: PqTransparentReceiver::from_commitment(
            NetworkType::Regtest,
            zcash_address::unified::PqScheme::Bonsai,
            commitment,
        ),
        origin: origin(0),
    };
    let value = amount.map(Zatoshis::from_u64).transpose().map_err(error)?;
    let mut quote = select_quote(&mut source, amount.is_some(), |selected| {
        payment::propose(
            &WalletNetwork::Regtest,
            height,
            selected,
            &recipient,
            value.map_or(PaymentAmount::Max, PaymentAmount::Exact),
            Some(&change),
            &rule,
        )
    })?;
    let Some(flow) = reserve else {
        return Ok((quote, None));
    };
    if flow.is_empty() {
        return Err("Send flow id is required".into());
    }
    let source_pool = match (source.pq_keys.is_empty(), source.legacy.is_empty()) {
        (true, _) => "transparent",
        (_, true) => "quantum_safe",
        _ => "mixed",
    };
    let recipient_owned=match &recipient {
        Destination::PqTransparent(receiver)=>conn.query_row("SELECT EXISTS(SELECT 1 FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.commitment=?2)",params![id.expose_uuid(),receiver.commitment().as_slice()],|r|r.get::<_,bool>(0)).map_err(error)?,
        Destination::Ironwood{..}=>return Err("Shielded recipients are not supported for Quantum-Safe funds yet".into()),
        Destination::Legacy{address,..}=>db.get_transparent_receivers(id,true,true).map_err(error)?.contains_key(address),
    };
    let stage = Uuid::new_v4();
    let mut draft = DraftReservation {
        path,
        account: id,
        stage,
        durable: None,
        handle: None,
        change: None,
        committed: false,
    };
    let write_conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    write_conn.execute("INSERT INTO ext_vizor_bonsai_payments(proposal_id,account_uuid,address,value,fee,owner_process,source_pool,recipient_owned,expiry_height) VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
        params![stage,id.expose_uuid(),to,quote.recipient_value.into_u64(),quote.fee.into_u64(),PROCESS.as_str(),source_pool,recipient_owned,u32::from(quote.pczt.expiry_height())]).map_err(error)?;
    let mut change_index = None;
    if quote.change_value.is_positive() {
        change_index=Some(conn.query_row("SELECT p.issued_end FROM pq_transparent_key_pools p JOIN accounts a ON a.id=p.account_id WHERE a.uuid=?1",[id.expose_uuid()],|r|r.get::<_,u32>(0)).map_err(error)?);
        draft.change = change_index;
        write_conn
            .execute(
                "UPDATE ext_vizor_bonsai_payments SET change_index=?2 WHERE proposal_id=?1",
                params![stage, change_index],
            )
            .map_err(error)?;
        let IssuedReceiver::Fresh(address) = db.issue_pq_transparent_receiver(id).map_err(error)?
        else {
            return Err("Sync before requesting a fresh Quantum-Safe change address".into());
        };
        let Some(Destination::PqTransparent(receiver)) =
            Destination::from_payment_address(&WalletNetwork::Regtest, height, &address)
                .map_err(|e| format!("Invalid change: {e:?}"))?
        else {
            return Err("Missing change receiver".into());
        };
        let change = payment::Change::PqTransparent {
            receiver,
            origin: origin(change_index.ok_or("Missing change index")?),
        };
        quote = payment::propose(
            &WalletNetwork::Regtest,
            height,
            &source.selected,
            &recipient,
            value.map_or(PaymentAmount::Max, PaymentAmount::Exact),
            Some(&change),
            &rule,
        )
        .map_err(|e| format!("Quantum-Safe payment: {e:?}"))?;
    }
    let durable_id = db
        .reserve_pq_transparent_payment(id, &quote.pczt)
        .map_err(error)?;
    draft.durable = Some(durable_id);
    let (handle, _) = match super::reserve_proposal_inputs(
        &mut db,
        path,
        WalletNetwork::Regtest,
        // The wallet library reserves both legacy and PQ outpoints atomically.
        Vec::new(),
        quote.pczt.expiry_height(),
        flow,
    ) {
        Ok(v) => v,
        Err(e) => {
            db.cancel_pq_transparent_payment(durable_id)
                .map_err(error)?;
            return Err(e);
        }
    };
    draft.handle = Some(handle);
    let saved = Request {
        path: path.into(),
        account: id,
        flow: flow.into(),
        durable_id,
        envelope: quote.pczt.serialize(),
        funding: std::mem::take(&mut source.funding),
        legacy: source.legacy,
        pq_keys: source.pq_keys,
        change_index,
    };
    write_conn
        .execute(
            "UPDATE ext_vizor_bonsai_payments SET proposal_id=?2 WHERE proposal_id=?1",
            params![stage, durable_id],
        )
        .map_err(error)?;
    REQUESTS.lock().map_err(error)?.insert(handle, saved);
    draft.committed = true;
    Ok((quote, Some(handle)))
}

pub(crate) fn quote(
    path: &str,
    uuid: &str,
    to: &str,
    amount: Option<u64>,
) -> Result<(u64, u64), String> {
    let (q, _) = plan(path, uuid, to, amount, None)?;
    Ok((q.recipient_value.into_u64(), q.fee.into_u64()))
}
pub(crate) fn propose(
    path: &str,
    uuid: &str,
    to: &str,
    amount: u64,
    flow: &str,
) -> Result<send::ProposalResult, String> {
    with_wallet_db_write_lock("bonsai.propose", || {
        let (q, id) = plan(path, uuid, to, Some(amount), Some(flow))?;
        Ok(send::ProposalResult {
            proposal_id: id.unwrap(),
            needs_sapling_params: false,
            fee_zatoshi: q.fee.into_u64(),
        })
    })
}
pub(crate) fn request_context(
    handle: u64,
    flow: &str,
) -> Result<Option<(WalletNetwork, AccountUuid)>, String> {
    let requests = REQUESTS.lock().map_err(error)?;
    match requests.get(&handle) {
        Some(r) if r.flow == flow => Ok(Some((WalletNetwork::Regtest, r.account))),
        Some(_) => Err("Send flow mismatch".into()),
        None => Ok(None),
    }
}
pub(crate) fn discard(handle: u64, flow: &str) -> Result<(), String> {
    let request = REQUESTS.lock().map_err(error)?.get(&handle).cloned();
    if let Some(r) = request {
        if r.flow != flow {
            return Err("Send flow mismatch".into());
        }
        let cancelled = with_wallet_db_write_lock("bonsai.cancel", || {
            let mut db = open_wallet_db_for_read(&r.path, WalletNetwork::Regtest)?;
            let cancelled = db
                .cancel_pq_transparent_payment(r.durable_id)
                .map_err(error)?;
            if cancelled {
                let conn = open_wallet_raw_conn_with_timeout(&r.path, READ_DB_BUSY_TIMEOUT)?;
                if let Some(index) = r.change_index {
                    return_change(&conn, r.account, index)?;
                }
                conn.execute(
                    "DELETE FROM ext_vizor_bonsai_payments WHERE proposal_id=?1",
                    [r.durable_id],
                )
                .map_err(error)?;
            }
            Ok::<_, String>(cancelled)
        })?;
        REQUESTS.lock().map_err(error)?.remove(&handle);
        if cancelled {
            super::finish_stored_proposal(handle, flow, true)?;
        }
    }
    Ok(())
}

pub(crate) async fn execute(
    path: &str,
    url: &str,
    handle: u64,
    flow: &str,
    seed: SecretVec<u8>,
) -> Result<send::ExecuteProposalResult, String> {
    proposal_locks::require_active_session()?;
    let r = REQUESTS
        .lock()
        .map_err(error)?
        .get(&handle)
        .cloned()
        .ok_or("Proposal not found")?;
    if r.path != path || r.flow != flow {
        return Err("Proposal owner mismatch".into());
    }
    let mut client = crate::wallet::sync_engine::open_lwd_channel(url)
        .await
        .map_err(error)?;
    zcash_client_backend::pq_transparent::history::check_index(&mut client, NetworkType::Regtest)
        .await
        .map_err(error)?;
    let live = crate::wallet::sync_engine::get_latest_block(&mut client)
        .await
        .map_err(error)?;
    let mut durable = None;
    let signed = with_wallet_db_write_lock("bonsai.sign", || {
        let mut db = open_wallet_db_for_read(path, WalletNetwork::Regtest)?;
        let index = account(&db, r.account)?;
        verify_seed(&db, r.account, &seed)?;
        let height = target(&db)?;
        require_live_index(path, r.account, &live)?;
        if live.height.checked_add(1) != Some(u64::from(u32::from(height))) {
            return Err("Sync Quantum-Safe funds before sending".into());
        }
        let mut pczt = Pczt::parse(&r.envelope, &WalletNetwork::Regtest, height)
            .map_err(|e| format!("Invalid proposal: {e:?}"))?;
        // Review and authentication may span a sync. Check the exact reserved
        // outpoints again before asking the software signer for any signatures.
        let conn = open_readonly_conn(path)?;
        for input in pczt.pq_transparent().inputs() {
            let txid: &[u8] = input.prevout_txid().as_ref();
            let unspent: bool = conn
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM transparent_outpoint_reservations i
                 JOIN pq_transparent_receipts r USING(txid,output_index)
                 JOIN accounts a ON a.id=r.account_id
                 WHERE i.proposal_id=?1 AND a.uuid=?2 AND i.txid=?3
                 AND i.output_index=?4 AND r.spent_by IS NULL)",
                    params![
                        r.durable_id,
                        r.account.expose_uuid(),
                        txid,
                        input.prevout_index()
                    ],
                    |row| row.get(0),
                )
                .map_err(error)?;
            if !unspent {
                return Err(
                    "The selected PQ transparent coins changed. Review the payment again.".into(),
                );
            }
        }
        drop(conn);
        let usk =
            UnifiedSpendingKey::from_seed(&WalletNetwork::Regtest, seed.expose_secret(), index)
                .map_err(error)?;
        for (i, (scope, index)) in r.legacy.iter().enumerate() {
            let sk = usk
                .transparent()
                .derive_secret_key(*scope, *index)
                .map_err(error)?;
            pczt.sign_legacy(i, &sk, &r.funding)
                .map_err(|e| format!("Transparent signing failed: {e:?}"))?;
        }
        let mut signer =
            SeedPqSigner::new(&seed, &WalletNetwork::Regtest, height).map_err(error)?;
        if let Some(index) = r.change_index {
            let start = PqKeyIndex::new(index).ok_or("Invalid change key index")?;
            let keys = signer
                .keygen_public(
                    account(&db, r.account)?,
                    PqKeyPolicy::first_slice(),
                    start..start.saturating_add(1),
                )
                .map_err(error)?;
            let expected = PqTransparentReceiver::from_provisioned_key(
                &WalletNetwork::Regtest,
                keys.first().ok_or("Missing change key")?,
                height,
            )
            .map_err(|_| "Invalid change key")?;
            if !pczt.pq_transparent().outputs().iter().any(|o| {
                o.key_origin().is_some_and(|k| k.key_index() == index)
                    && o.txout().commitment() == expected.commitment()
            }) {
                return Err("Change does not belong to the signing account".into());
            }
        }
        pczt.sign_bonsai(&r.funding, |request| {
            let key = r
                .pq_keys
                .iter()
                .find(|k| k.public_key == *request.public_key())
                .ok_or(zakura_pq_keys::PqSignerError::InvalidRange)?;
            let sig = signer.sign(&[PqSignRequest {
                origin: key.origin,
                message: request.digest().to_vec(),
                ctx: request.signing_context().into(),
            }])?;
            Ok::<_, zakura_pq_keys::PqSignerError>(Some(sig.into_iter().next().unwrap().0))
        })
        .map_err(|e| format!("Quantum-Safe signing failed: {e:?}"))?;
        let lock = super::stored_proposal_lock(handle, flow)?;
        if !lock.inputs.is_empty() {
            proposal_locks::mark_retain_until_expiry(path, lock.owner)?;
        }
        db.store_signed_pq_transparent_payment(r.durable_id, &pczt.serialize(), &r.funding)
            .map_err(error)?;
        let signed = Pczt::parse(&pczt.serialize(), &WalletNetwork::Regtest, height)
            .and_then(Pczt::finalize)
            .and_then(|p| p.extract(&r.funding))
            .map_err(|e| format!("Invalid signed payment: {e:?}"))?;
        durable = Some(signed.txid().to_string());
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
        conn.execute(
            "UPDATE ext_vizor_bonsai_payments SET txid=?2,last_attempt=unixepoch() WHERE proposal_id=?1",
            params![r.durable_id, hex::encode(signed.txid().as_ref())],
        )
        .map_err(error)?;
        Ok::<_, String>(())
    });
    drop(seed);
    let checked = match signed {
        Ok(()) => open_wallet_db_for_read(path, WalletNetwork::Regtest)?
            .pq_transparent_payment_for_broadcast(r.durable_id, &mut client)
            .await
            .map_err(error),
        Err(e) => Err(e),
    };
    let raw = match checked {
        Ok(raw) => raw,
        Err(e) => {
            if let Some(txid) = durable {
                REQUESTS.lock().map_err(error)?.remove(&handle);
                return Ok(send::ExecuteProposalResult {
                    txids: txid,
                    status: "pending_broadcast".into(),
                    broadcasted_count: 0,
                    total_count: 1,
                    message: Some(e),
                    notices: vec![],
                    broadcast_failure_kind: Some("unknown".into()),
                });
            }
            return Err(e);
        }
    };
    // Recheck session/account after signing and before the first network submission.
    proposal_locks::require_active_session()?;
    account(
        &open_wallet_db_for_read(path, WalletNetwork::Regtest)?,
        r.account,
    )?;
    let response =
        crate::wallet::sync_engine::send_transaction_with_status(&mut client, &raw).await;
    let message = match response {
        Ok(resp) => super::broadcast::send_response_rejection_error(&resp),
        Err(e) => Some(e.to_string()),
    };
    let tx = Transaction::read(raw.as_slice(), zcash_protocol::consensus::BranchId::Nu8)
        .map_err(error)?;
    REQUESTS.lock().map_err(error)?.remove(&handle);
    Ok(send::ExecuteProposalResult {
        txids: tx.txid().to_string(),
        status: if message.is_none() {
            "broadcasted"
        } else {
            "pending_broadcast"
        }
        .into(),
        broadcasted_count: u32::from(message.is_none()),
        total_count: 1,
        message,
        notices: vec![],
        broadcast_failure_kind: None,
    })
}

#[cfg(test)]
mod tests;
