//! Keystone Bonsai requests use the firmware's `app_zcash_bonsai` postcard format
//! inside a `zcash-pczt` UR. A signing reply is the signed PCZT itself.
use super::*;
use serde::{Deserialize, Serialize};
use zakura_pq_keys::{
    PqKeyOrigin, PqKeyScope, PqProvisioningSigner, PqPublicKeyRecord, PqSignature,
    PqSignerCapabilities,
};
use zcash_protocol::consensus::NetworkType;

const SIGN_REQUEST: &[u8] = b"ZBRQ\x01";
const KEY_REQUEST: &[u8] = b"ZBKQ\x01";
const KEY_REPLY: &[u8] = b"ZBKR\x01";

/// The most bytes a Keystone signs into one reply, `REPLY_CAPACITY` in the firmware's
/// signer crate. The reply leaves the device as an animated QR, so this also bounds the
/// time it takes to scan.
const REPLY_CAPACITY: usize = 64 * 1024;

/// A `zcash-pczt` CBOR map at the scan limit uses one byte each for the map
/// and its key, then three for the byte string header.
const REQUEST_CAPACITY: usize = 32 * 1024 - 5;

/// Both QRs must still fit if a smaller payment over the same inputs adds change.
const CHANGE_ROOM: usize = 256;

/// Reply bytes Vizor reads per second from the Keystone's animated QR, as measured.
const SCAN_BYTES_PER_SECOND: usize = 330;

/// Seconds a Keystone takes to sign one Quantum-Safe coin, as measured on a ForgeBox.
const SIGN_SECONDS_PER_PQ_COIN: usize = 4;

#[derive(Serialize)]
struct LegacyKey {
    internal: bool,
    index: u32,
}

/// The device displays change as an ordinary output and rejects trailing fields.
#[derive(Serialize)]
struct SignRequest {
    envelope: Vec<u8>,
    /// The PCZT names only its coin type, which Testnet and Regtest share.
    network: Network,
    seed_fingerprint: [u8; 32],
    account: u32,
    legacy_keys: Vec<LegacyKey>,
    pq_keys: Vec<u32>,
}

/// The network a request is for.
#[derive(Serialize, Deserialize, PartialEq)]
enum Network {
    Main,
    Test,
    Regtest,
}

#[derive(Serialize)]
struct KeyRequest {
    seed_fingerprint: [u8; 32],
    network: Network,
    account: u32,
    start: u32,
    count: u32,
}

#[derive(Deserialize)]
#[cfg_attr(test, derive(Serialize))]
struct KeyReply {
    seed_fingerprint: [u8; 32],
    network: Network,
    account: u32,
    start: u32,
    public_keys: Vec<Vec<u8>>,
}

/// The wire name of the network this build's Bonsai payments use.
fn network() -> Network {
    match bonsai_network().network_type() {
        NetworkType::Main => Network::Main,
        NetworkType::Test => Network::Test,
        NetworkType::Regtest => Network::Regtest,
    }
}

/// Stores device replies until the wallet can provision the requested key.
pub(super) fn create_device_keys(conn: &rusqlite::Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_device_keys (
            account_uuid BLOB NOT NULL REFERENCES accounts(uuid) ON DELETE CASCADE,
            key_index INTEGER NOT NULL, public_key BLOB NOT NULL,
            PRIMARY KEY(account_uuid, key_index)
        );",
    )
    .map_err(error)
}

/// Receiver 0 of a Keystone account, which the device's connect export carries.
pub(crate) struct ConnectKey {
    pub(crate) account: u32,
    public_key: Vec<u8>,
}

/// Stages the key a Keystone connect export carries for account `account` and `ufvk`, so
/// its import stores the key and the account needs no key request for receiver 0. Stages
/// nothing for a reply of another seed, account or receiver, for a UFVK of another network
/// than the reply's, or while Bonsai is off on that network. The scan runs before any
/// wallet network is in scope, so the reply's network is used. The import checks the key
/// again on the wallet's network.
pub(crate) fn stage_connect_key(seed_fingerprint: &[u8], account: u32, ufvk: &str, reply: &[u8]) {
    let Some((reply, rest)) = reply
        .strip_prefix(KEY_REPLY)
        .and_then(|body| postcard::take_from_bytes::<KeyReply>(body).ok())
    else {
        return;
    };
    let network = match reply.network {
        Network::Main => WalletNetwork::Main,
        Network::Test => WalletNetwork::Test,
        Network::Regtest => WalletNetwork::Regtest,
    };
    let key = match reply.public_keys.as_slice() {
        [public_key] => ConnectKey {
            account,
            public_key: public_key.clone(),
        },
        _ => return,
    };
    if !rest.is_empty()
        || reply.seed_fingerprint.as_slice() != seed_fingerprint
        || reply.account != account
        || reply.start != 0
        || zcash_keys::keys::UnifiedFullViewingKey::decode(&network, ufvk).is_err()
        || connect_receiver(network, &key).is_err()
    {
        return;
    }
    let staged = keys::stage_receive_key(keys::HardwareReceiveKey {
        ufvk: ufvk.into(),
        material: keys::PreparedReceiveKey::Keystone(key),
    });
    if let Err(e) = staged {
        log::warn!("Keystone connect key not staged: {e}");
    }
}

/// The Quantum-Safe receiver of `key`. Fails while Bonsai is off on `network`.
fn connect_receiver(network: WalletNetwork, key: &ConnectKey) -> Result<BonsaiReceiver, String> {
    let account =
        zip32::AccountId::try_from(key.account).map_err(|_| "Invalid Keystone account")?;
    BonsaiReceiver::from_provisioned_key(
        &network,
        &record(network, account, 0, &key.public_key)?,
        bonsai_activation(network).ok_or("Bonsai is not configured")?,
    )
    .map_err(|_| "Invalid Keystone receive key for this network".to_owned())
}

/// Readies the wallet at `path` to store `key` with its account's import, and returns its
/// receiver.
pub(crate) fn prepare_connect_key(
    path: &str,
    network: WalletNetwork,
    key: &ConnectKey,
) -> Result<BonsaiReceiver, String> {
    let receiver = connect_receiver(network, key)?;
    create_device_keys(&open_wallet_raw_conn_with_timeout(
        path,
        READ_DB_BUSY_TIMEOUT,
    )?)?;
    Ok(receiver)
}

/// Stores `key` for account `id` in its import's transaction. Discovery gives it to the SDK
/// through [`provision_stored`].
pub(crate) fn store_connect_key(
    ext: &zcash_client_sqlite::ExtensionTransaction<'_>,
    id: AccountUuid,
    key: &ConnectKey,
) -> rusqlite::Result<()> {
    ext.execute(
        "INSERT INTO ext_vizor_bonsai_device_keys VALUES (?1, 0, ?2)",
        params![id.expose_uuid(), key.public_key],
    )?;
    Ok(())
}

/// Writes `message` after its magic prefix.
fn encode(magic: &[u8], message: &impl Serialize) -> Result<Vec<u8>, String> {
    postcard::to_extend(message, magic.to_vec()).map_err(error)
}

/// QR bounds for an unsigned wallet proposal, before IO finalization.
pub(super) struct SigningSizes {
    request: usize,
    pub(super) reply: usize,
    pub(super) coins: usize,
}

impl SigningSizes {
    /// Max reserves space for change in both QRs.
    pub(super) fn fits(&self, change_room: bool) -> bool {
        let room = if change_room { CHANGE_ROOM } else { 0 };
        self.request <= REQUEST_CAPACITY - room && self.reply <= REPLY_CAPACITY - room
    }
}

/// Counts the serialized envelope once, without signing padding spends during quotes.
pub(super) fn signing_sizes(pczt: &Pczt) -> Option<SigningSizes> {
    let legacy = pczt.transparent().inputs().len();
    let pq = pczt.pq_transparent().inputs();
    let mut envelope = pczt.serialize().len();
    let mut notes = 0;
    if let Some(bundle) = pczt.ironwood_bundle().ok()? {
        // Finalization adds a binding key and replaces each 32-byte dummy key
        // with a 64-byte signature. Real spends stay unsigned until the reply.
        let padding = bundle
            .actions()
            .iter()
            .filter(|a| a.spend().dummy_sk().is_some())
            .count();
        envelope += 32 + 32 * padding;
        notes = bundle.actions().len() - padding;
    }
    // Postcard uses at most five bytes per index or length, plus one scope byte
    // per legacy key. The other fields are the magic, network and fingerprint.
    let request = envelope + SIGN_REQUEST.len() + 1 + 32 + 4 * 5 + 6 * legacy + 5 * pq.len();
    let mut reply = envelope + 64 * notes + 112 * legacy;
    for input in pq {
        let parameters = input.coin().parameters();
        reply += parameters.public_key_bytes() + parameters.signature_bytes();
    }
    Some(SigningSizes {
        request,
        reply,
        coins: notes + legacy + pq.len(),
    })
}

/// Whether the request and signed reply both fit in one QR round.
pub(super) fn signs(pczt: &Pczt, change_room: bool) -> bool {
    signing_sizes(pczt).is_some_and(|size| size.fits(change_room))
}

/// How long a Keystone takes over a reviewed payment.
pub(crate) struct SigningTime {
    /// The coins the payment spends.
    pub(crate) coins: usize,
    /// About how many seconds the device takes to sign them.
    pub(crate) sign_seconds: usize,
    /// About how many seconds Vizor takes to scan the device's signed reply.
    pub(crate) scan_seconds: usize,
}

/// How long the Keystone takes over a reviewed payment, or `None` when `handle` is not a
/// Bonsai payment of a Keystone account.
pub(crate) fn signing_time(
    path: &str,
    handle: u64,
    flow: &str,
) -> Result<Option<SigningTime>, String> {
    let Some(r) = REQUESTS.lock().map_err(error)?.get(&handle).cloned() else {
        return Ok(None);
    };
    if r.path != path || r.flow != flow {
        return Err("Proposal owner mismatch".into());
    }
    let _scope = crate::wallet::network::enter_pq_network(r.network);
    let db = open_wallet_db_for_read(path, bonsai_network())?;
    if !is_keystone(&db, r.account)? {
        return Ok(None);
    }
    let pczt = Pczt::parse(&r.envelope, &bonsai_network(), target(&db)?)
        .map_err(|e| format!("Invalid proposal: {e:?}"))?;
    let pq = pczt.pq_transparent().inputs().len();
    let size = signing_sizes(&pczt).ok_or("Invalid Keystone proposal")?;
    Ok(Some(SigningTime {
        coins: size.coins,
        sign_seconds: pq * SIGN_SECONDS_PER_PQ_COIN,
        scan_seconds: size.reply.div_ceil(SCAN_BYTES_PER_SECOND),
    }))
}

/// Returns whether the account's keys live on a Keystone.
pub(super) fn is_keystone(db: &WalletDatabase, id: AccountUuid) -> Result<bool, String> {
    let account = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    Ok(keys::hardware_signer_kind(account.source()) == Some(keys::HardwareSignerKind::Keystone))
}

/// Returns the seed fingerprint and HD account index a Keystone account was exported with.
fn keystone(
    db: &WalletDatabase,
    id: AccountUuid,
) -> Result<(zip32::fingerprint::SeedFingerprint, zip32::AccountId), String> {
    if !is_keystone(db, id)? {
        return Err("This account is not a Keystone account".into());
    }
    let account = db
        .get_account(id)
        .map_err(error)?
        .ok_or("Account not found")?;
    let derivation = account
        .source()
        .key_derivation()
        .ok_or("Missing derivation")?;
    Ok((*derivation.seed_fingerprint(), derivation.account_index()))
}

/// Ask Keystone for exactly the missing receiver range, if any.
pub(crate) async fn key_request(
    path: &str,
    url: &str,
    uuid: &str,
) -> Result<Option<Vec<u8>>, String> {
    schema(path)?;
    let id = keys::parse_account_uuid(uuid)?;
    let (seed, account) = keystone(&open_wallet_db_for_read(path, bonsai_network())?, id)?;
    let range = match discover(path, url, uuid, None).await? {
        Some(range) => range,
        None => match open_wallet_db_for_read(path, bonsai_network())?
            .pq_transparent_refill_range(id)
            .map_err(error)?
        {
            Some(range) => range,
            None => return Ok(None),
        },
    };
    encode(
        KEY_REQUEST,
        &KeyRequest {
            seed_fingerprint: seed.to_bytes(),
            network: network(),
            account: account.into(),
            start: range.start.index(),
            count: range.end.index() - range.start.index(),
        },
    )
    .map(Some)
}

/// Keystone keys for the range the SDK asks for. The SDK checks their seed, range and
/// origins against the account before it stores them.
struct DeviceKeys {
    seed: zip32::fingerprint::SeedFingerprint,
    keys: Vec<PqPublicKeyRecord>,
}

impl PqSigner for DeviceKeys {
    type Error = String;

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

    fn keygen_public(
        &mut self,
        account: zip32::AccountId,
        policy: PqKeyPolicy,
        indices: std::ops::Range<PqKeyIndex>,
    ) -> Result<Vec<PqPublicKeyRecord>, String> {
        let first = self.keys.first().map(|k| k.origin);
        let last = self.keys.last().map(|k| k.origin.index.index() + 1);
        if first
            .is_none_or(|o| o.account != account || o.policy != policy || o.index != indices.start)
            || last != Some(indices.end.index())
        {
            return Err("The Keystone reply covers other receiver keys".into());
        }
        Ok(self.keys.clone())
    }

    fn sign(&mut self, _: &[zakura_pq_keys::PqSignRequest]) -> Result<Vec<PqSignature>, String> {
        Err("Keystone signs Quantum-Safe payments by QR".into())
    }
}

impl PqProvisioningSigner for DeviceKeys {
    fn provision_keys(
        &mut self,
        account: zip32::AccountId,
        policy: PqKeyPolicy,
        indices: std::ops::Range<PqKeyIndex>,
    ) -> Result<(zip32::fingerprint::SeedFingerprint, Vec<PqPublicKeyRecord>), String> {
        Ok((self.seed, self.keygen_public(account, policy, indices)?))
    }
}

/// The SDK record of Keystone account `account`'s external receiver key `index` on
/// `network`.
fn record(
    network: WalletNetwork,
    account: zip32::AccountId,
    index: u32,
    key: &[u8],
) -> Result<PqPublicKeyRecord, String> {
    Ok(PqPublicKeyRecord {
        public_key: key.try_into().map_err(|_| "Invalid Bonsai public key")?,
        origin: PqKeyOrigin {
            network: network.network_type(),
            account,
            policy: PqKeyPolicy::first_slice(),
            scope: PqKeyScope::External,
            index: PqKeyIndex::new(index).ok_or("Invalid key index")?,
        },
    })
}

/// Stores the receiver keys of a Keystone reply to [`key_request`] and gives the SDK the
/// ones discovery needs now. The rest wait for [`provision_stored`].
pub(crate) fn provision(path: &str, uuid: &str, reply: &[u8]) -> Result<(), String> {
    proposal_locks::require_active_session()?;
    schema(path)?;
    let id = keys::parse_account_uuid(uuid)?;
    let mut db = open_wallet_db_for_read(path, bonsai_network())?;
    let (seed, account) = keystone(&db, id)?;
    let (reply, rest) = reply
        .strip_prefix(KEY_REPLY)
        .and_then(|body| postcard::take_from_bytes::<KeyReply>(body).ok())
        .ok_or("Scan the Keystone's Bonsai keys QR")?;
    // A stored key reaches the SDK's seed check only when the SDK takes it.
    if !rest.is_empty()
        || reply.seed_fingerprint != seed.to_bytes()
        || reply.network != network()
        || reply.account != u32::from(account)
        || reply.public_keys.is_empty()
    {
        return Err("The Keystone reply is for another account".into());
    }
    let keys = (reply.start..)
        .zip(&reply.public_keys)
        .map(|(index, key)| record(bonsai_network(), account, index, key))
        .collect::<Result<Vec<_>, String>>()?;
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    with_wallet_db_write_lock("bonsai.keystone_keys", || {
        keys.iter().try_for_each(|key| {
            conn.execute(
                "INSERT OR REPLACE INTO ext_vizor_bonsai_device_keys VALUES (?1,?2,?3)",
                params![
                    id.expose_uuid(),
                    key.origin.index.index(),
                    key.public_key.as_slice()
                ],
            )
            .map(|_| ())
            .map_err(error)
        })
    })?;
    let Some(range) = db.pq_transparent_refill_range(id).map_err(error)? else {
        return Ok(());
    };
    if provision_stored(path, &mut db, id, range)? {
        Ok(())
    } else {
        Err("The Keystone reply covers other receiver keys".into())
    }
}

/// Gives the SDK `range` from the keys earlier Keystone replies stored. Returns false,
/// changing nothing, when they don't cover it or the account isn't a Keystone's. Stored
/// keys up to the range's end go even if the SDK refuses them, so the next round asks
/// the device again.
pub(super) fn provision_stored(
    path: &str,
    db: &mut WalletDatabase,
    id: AccountUuid,
    range: std::ops::Range<PqKeyIndex>,
) -> Result<bool, String> {
    if !is_keystone(db, id)? {
        return Ok(false);
    }
    let (seed, account) = keystone(db, id)?;
    let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
    let Some(keys) = (range.start.index()..range.end.index())
        .map(|index| {
            conn.query_row(
                "SELECT public_key FROM ext_vizor_bonsai_device_keys WHERE account_uuid=?1 AND key_index=?2",
                params![id.expose_uuid(), index],
                |r| r.get::<_, Vec<u8>>(0),
            )
            .optional()
            .map_err(error)?
            .map(|key| record(bonsai_network(), account, index, &key))
            .transpose()
        })
        .collect::<Result<Option<Vec<_>>, String>>()?
    else {
        return Ok(false);
    };
    let mut signer = DeviceKeys { seed, keys };
    with_wallet_db_write_lock("bonsai.keystone_provision", || {
        proposal_locks::require_active_session()?;
        let provisioned = db
            .provision_pq_transparent_keys(id, &mut signer, range.clone())
            .map_err(error);
        conn.execute(
            "DELETE FROM ext_vizor_bonsai_device_keys WHERE account_uuid=?1 AND key_index<?2",
            params![id.expose_uuid(), range.end.index()],
        )
        .map_err(error)?;
        provisioned
    })?;
    Ok(true)
}

/// Returns the request Keystone signs for a reviewed payment, or `None` when `handle` is
/// not a Bonsai payment. With `signed`, leg A as Keystone signed it, returns instead the
/// leg B request of a payment to a TEX address, or `None` for any other payment.
pub(crate) async fn sign_request(
    path: &str,
    url: &str,
    handle: u64,
    flow: &str,
    signed: Option<&[u8]>,
) -> Result<Option<Vec<u8>>, WalletFailure> {
    let ready = |r: &Request| -> Result<(), String> {
        if r.path != path || r.flow != flow {
            return Err("Proposal owner mismatch".into());
        }
        if r.state != RequestState::Ready {
            return Err("Proposal already executing or consumed".into());
        }
        Ok(())
    };
    let wallet_network = {
        let requests = REQUESTS.lock().map_err(error)?;
        let Some(r) = requests.get(&handle) else {
            return Ok(None);
        };
        ready(r)?;
        r.network
    };
    let payment = signing_payment_target(url, wallet_network).await?;
    // Cancellation or another signing session may have consumed the proposal during RPC.
    let r = REQUESTS
        .lock()
        .map_err(error)?
        .get(&handle)
        .cloned()
        .ok_or("Proposal not found")?;
    ready(&r)?;
    let _scope = crate::wallet::network::enter_pq_network(r.network);
    let db = open_wallet_db_for_read(path, bonsai_network())?;
    let height = target(&db)?;
    let parse = || {
        Pczt::parse(&r.envelope, &bonsai_network(), height)
            .map_err(|e| format!("Invalid proposal: {e:?}"))
    };
    let mut pczt = parse()?;
    check_reviewed_payment(&pczt, &payment)?;
    if let Some(signed) = signed {
        let Some(leg) = &r.tex else {
            return Ok(None);
        };
        let b = tex::payment_bytes(path, r.account, leg, &tex::funding(signed, height)?, height)?;
        return super::super::pczt::prepare_tex_pczt_for_keystone(&b, bonsai_network(), None)
            .map(Some)
            .map_err(Into::into);
    }
    let (seed, account) = keystone(&db, r.account)?;
    let internal_change = signing_checks::legacy_change(&db, &r, &pczt)?;
    // Name the key of each legacy output that pays this account, so the device can show it
    // as the user's. A payment with no room for that in one QR round goes as reviewed.
    let viewing = db.get_unified_full_viewing_keys().map_err(error)?;
    if let Some(p2pkh) = viewing.get(&r.account).and_then(|v| v.p2pkh()) {
        let mut own: HashMap<_, _> = db
            .get_transparent_receivers(r.account, true, false)
            .map_err(error)?
            .into_iter()
            .filter_map(|(address, m)| Some((address, (m.scope()?, m.address_index()?))))
            .collect();
        if let Some((index, _)) = internal_change {
            let index = NonHardenedChildIndex::from_index(index).ok_or("Invalid change index")?;
            let key = p2pkh
                .derive_address_pubkey(TransparentKeyScope::INTERNAL, index)
                .map_err(error)?;
            own.insert(
                transparent::address::TransparentAddress::from_pubkey(&key),
                (TransparentKeyScope::INTERNAL, index),
            );
        }
        let paid: Vec<_> = pczt
            .transparent()
            .outputs()
            .iter()
            .map(|output| {
                transparent::address::TransparentAddress::from_script_pubkey(output.script_pubkey())
                    .and_then(|address| own.get(&address).copied())
            })
            .collect();
        let hardened = |i: u32| i | (1 << 31);
        for (i, (scope, index)) in paid
            .into_iter()
            .enumerate()
            .filter_map(|(i, key)| Some((i, key?)))
        {
            let scope_index = match scope {
                TransparentKeyScope::EXTERNAL => 0,
                TransparentKeyScope::INTERNAL => 1,
                _ => continue,
            };
            let key = p2pkh
                .derive_address_pubkey(scope, index)
                .map_err(error)?
                .serialize();
            let path = vec![
                hardened(44),
                hardened(bonsai_network().coin_type()),
                hardened(account.into()),
                scope_index,
                index.index(),
            ];
            let derivation = transparent::pczt::Bip32Derivation::parse(seed.to_bytes(), path)
                .map_err(|e| format!("Invalid derivation: {e:?}"))?;
            pczt.update_legacy_output(i, |mut output| {
                output.set_bip32_derivation(key, derivation);
                Ok(())
            })
            .map_err(|e| format!("Invalid proposal: {e:?}"))?;
        }
        if !signs(&pczt, false) {
            pczt = parse()?;
        }
    }
    // Reserved transparent-only proposals already have fixed inputs and outputs.
    if pczt.has_shielded_activity() {
        pczt.finalize_io()
            .map_err(|e| format!("Invalid proposal: {e:?}"))?;
    }
    let envelope = pczt.serialize();
    let legacy_keys = r
        .legacy
        .iter()
        .map(|(scope, index)| {
            let internal = match *scope {
                TransparentKeyScope::EXTERNAL => false,
                TransparentKeyScope::INTERNAL => true,
                _ => return Err("Keystone can't sign this transparent input".to_string()),
            };
            Ok(LegacyKey {
                internal,
                index: index.index(),
            })
        })
        .collect::<Result<_, _>>()?;
    let key_index_for_account = |origin: &zcash_primitives::transaction::pq::pczt::KeyOrigin| {
        let (key_account, index) = external_pq_key(origin)?;
        (key_account == u32::from(account) && origin.seed_fingerprint() == &seed.to_bytes())
            .then_some(index)
    };
    // The device indexes keys by PQ input, so take them in the envelope's input order.
    let pq_keys = pczt
        .pq_transparent()
        .inputs()
        .iter()
        .map(|input| {
            input
                .key_origins()
                .values()
                .filter_map(key_index_for_account)
                .find(|index| r.pq_keys.iter().any(|k| k.origin.index.index() == *index))
                .ok_or("Missing Quantum-Safe input key")
        })
        .collect::<Result<_, _>>()?;
    let request = encode(
        SIGN_REQUEST,
        &SignRequest {
            envelope,
            network: network(),
            seed_fingerprint: seed.to_bytes(),
            account: account.into(),
            legacy_keys,
            pq_keys,
        },
    )?;
    if request.len() > REQUEST_CAPACITY {
        return Err("This payment is too large for one Keystone request".into());
    }
    if internal_change.is_some() {
        super::expose_legacy_change(path, r.durable_id)?;
    }
    Ok(Some(request))
}

/// Proves the Ironwood actions of the signed PCZT Keystone returned for [`sign_request`],
/// then stores and broadcasts the payment. The SDK checks the signed payment against the
/// reviewed one before storing it. A failure that leaves the proposal open is coded
/// [`FailureCode::RetryAfterRecovery`], so the app can send the same signature again.
/// A TEX payment also needs `payment`, leg B as Keystone signed it for [`sign_request`].
pub(crate) async fn finish(
    path: &str,
    url: &str,
    handle: u64,
    flow: &str,
    signed: Vec<u8>,
    payment: Option<Vec<u8>>,
) -> Result<send::ExecuteProposalResult, WalletFailure> {
    let claim = claim_execution(path, handle, flow)?.ok_or("Proposal not found")?;
    claim
        .authorize(url, move |path, r, db, _, height| {
            keystone(db, r.account)?;
            let pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
                .map_err(|e| format!("Invalid proposal: {e:?}"))?;
            signing_checks::inputs(path, r, &pczt)?;
            let payment = match (&r.tex, &payment) {
                (Some(leg), Some(signed_b)) => {
                    use super::super::pczt::{
                        combine_pczts, ensure_signed_pczt_matches_base, finalize_and_extract,
                    };
                    let a = tex::funding(&signed, height)?;
                    // Rebuilt, so a signed leg B with other effects is refused.
                    let b = tex::payment_bytes(path, r.account, leg, &a, height)?;
                    ensure_signed_pczt_matches_base(&b, signed_b)?;
                    Some(finalize_and_extract(combine_pczts(&b, signed_b)?, None)?.raw_tx)
                }
                (None, None) => None,
                _ => return Err("Keystone reply does not match the payment".into()),
            };
            if !pczt.has_shielded_activity() {
                return Ok((signed, payment));
            }
            // Prove after signing to keep the proof out of both QRs.
            let mut signed = Pczt::parse(&signed, &bonsai_network(), height)
                .map_err(|e| format!("Invalid Keystone reply: {e:?}"))?;
            signed
                .prove(super::super::pczt::ironwood_orchard_proving_key())
                .map_err(|e| format!("Ironwood proof failed: {e:?}"))?;
            Ok((signed.serialize(), payment))
        })
        .await
        .map_err(|e| {
            if reopened(handle) {
                WalletFailure::coded(FailureCode::RetryAfterRecovery, e)
            } else {
                e.into()
            }
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    // Bytes the firmware's signer crate decodes to the same fields.
    #[test]
    fn requests_match_the_firmware_wire_format() {
        let key = encode(
            KEY_REQUEST,
            &KeyRequest {
                seed_fingerprint: [7; 32],
                network: Network::Regtest,
                account: 0,
                start: 3,
                count: 10,
            },
        )
        .unwrap();
        assert_eq!(
            hex::encode(key),
            format!("5a424b5101{}0200030a", "07".repeat(32))
        );
        let sign = encode(
            SIGN_REQUEST,
            &SignRequest {
                envelope: vec![1, 2],
                network: Network::Test,
                seed_fingerprint: [7; 32],
                account: 0,
                legacy_keys: vec![LegacyKey {
                    internal: true,
                    index: 5,
                }],
                pq_keys: vec![200],
            },
        )
        .unwrap();
        assert_eq!(
            hex::encode(sign),
            format!("5a4252510102010201{}0001010501c801", "07".repeat(32))
        );
        let mut reply = KEY_REPLY.to_vec();
        reply.extend([7; 32]);
        reply.extend([2, 0, 3, 1, 2, 9, 9]);
        let (decoded, rest) = postcard::take_from_bytes::<KeyReply>(&reply[5..]).unwrap();
        assert!(rest.is_empty() && decoded.network == Network::Regtest);
        assert_eq!(
            (decoded.account, decoded.start, decoded.public_keys),
            (0, 3, vec![vec![9, 9]])
        );
    }

    #[test]
    fn keystone_receive_key_presence_includes_staged_keys_for_this_account_only() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        conn.execute_batch(
            "CREATE TABLE accounts (id INTEGER PRIMARY KEY, uuid BLOB UNIQUE, key_source TEXT);
             CREATE TABLE pq_transparent_keys (account_id INTEGER, scope INTEGER, key_index INTEGER);",
        ).unwrap();
        let [a, b] = [Uuid::new_v4(), Uuid::new_v4()];
        conn.execute(
            "INSERT INTO accounts VALUES (1,?1,?3),(2,?2,?3)",
            params![a, b, keys::KEY_SOURCE_KEYSTONE],
        )
        .unwrap();
        let has_key = |id: Uuid| {
            crate::api::wallet::has_hardware_receive_key(path.into(), id.to_string()).unwrap()
        };
        conn.execute_batch("INSERT INTO pq_transparent_keys VALUES (1,1,0),(2,0,3)")
            .unwrap();
        assert!(!has_key(a));
        assert!(has_key(b));
        create_device_keys(&conn).unwrap();
        conn.execute(
            "INSERT INTO ext_vizor_bonsai_device_keys VALUES (?1,2,zeroblob(40))",
            [a],
        )
        .unwrap();
        assert!(has_key(a));
        conn.execute_batch("DELETE FROM pq_transparent_keys")
            .unwrap();
        assert!(!has_key(b));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn settlement_needs_no_second_keystone_key() {
        use crate::wallet::network::{
            configure_bonsai, configure_regtest_nu6_3_activation_height,
            configure_regtest_nu7_activation_height,
        };
        use zcash_client_backend::data_api::WalletWrite;

        #[derive(Serialize)]
        struct Reply {
            seed_fingerprint: [u8; 32],
            network: Network,
            account: u32,
            start: u32,
            public_keys: Vec<Vec<u8>>,
        }

        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(2, 5).unwrap();
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let network = WalletNetwork::Regtest;
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();
        let ufvk =
            UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), zip32::AccountId::ZERO)
                .unwrap()
                .to_unified_full_viewing_key()
                .encode(&network)
                .unwrap();
        let (uuid, _) = keys::import_hardware_account(
            path,
            network,
            "Keystone",
            &ufvk,
            &fingerprint,
            0,
            None,
            keys::HardwareSignerKind::Keystone,
        )
        .unwrap();
        let has_key =
            || crate::api::wallet::has_hardware_receive_key(path.into(), uuid.clone()).unwrap();
        assert!(!has_key(), "no keys before the first sync");
        open_wallet_db_for_read(path, network)
            .unwrap()
            .update_chain_tip(20.into())
            .unwrap();
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(20,?1,1000,X'000000')",
            [vec![0u8; 32]],
        )
        .unwrap();
        let indices = |table: &str| {
            conn.prepare(&format!("SELECT key_index FROM {table} ORDER BY key_index"))
                .unwrap()
                .query_map([], |r| r.get(0))
                .unwrap()
                .collect::<Result<Vec<u32>, _>>()
                .unwrap()
        };
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;

        let request = KeyRequest {
            seed_fingerprint: fingerprint,
            network: Network::Regtest,
            account: 0,
            start: 0,
            count: 1,
        };
        assert_eq!(
            key_request(path, &server.url, &uuid).await.unwrap(),
            Some(encode(KEY_REQUEST, &request).unwrap())
        );
        let device = SeedPqSigner::new(&seed, &network, 21.into())
            .unwrap()
            .keygen_public(
                zip32::AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
            )
            .unwrap();
        let reply = |seed_fingerprint| {
            let public_keys = device.iter().map(|k| k.public_key.to_vec()).collect();
            let reply = Reply {
                seed_fingerprint,
                network: Network::Regtest,
                account: 0,
                start: 0,
                public_keys,
            };
            encode(KEY_REPLY, &reply).unwrap()
        };
        assert!(provision(path, &uuid, &reply([7; 32])).is_err());
        assert!(indices("ext_vizor_bonsai_device_keys").is_empty());
        provision(path, &uuid, &reply(fingerprint)).unwrap();
        assert!(has_key(), "provisioned, awaiting discovery");
        assert_eq!(indices("pq_transparent_keys"), [0]);
        assert!(indices("ext_vizor_bonsai_device_keys").is_empty());
        assert!(refresh_at(path, &server.url, &uuid, None).await.unwrap());

        conn.execute(
            "UPDATE pq_transparent_keys SET issued=1,settled=1 WHERE key_index=0",
            [],
        )
        .unwrap();
        assert!(refresh_at(path, &server.url, &uuid, None).await.unwrap());
        assert_eq!(indices("pq_transparent_keys"), [0]);
        assert!(indices("ext_vizor_bonsai_device_keys").is_empty());
        assert!(has_key(), "settlement does not remove the key");
        assert_eq!(key_request(path, &server.url, &uuid).await.unwrap(), None);
    }

    /// The key in a connect export is stored when its account is imported, so the
    /// account's first key request finds every key it needs. A reply for another seed is
    /// not staged.
    #[tokio::test(flavor = "multi_thread")]
    async fn connect_export_key_needs_no_key_request() {
        use crate::wallet::network::{
            configure_bonsai, configure_regtest_nu6_3_activation_height,
            configure_regtest_nu7_activation_height,
        };
        use ur_registry::zcash::{
            zcash_accounts::ZcashAccounts,
            zcash_unified_full_viewing_key::ZcashUnifiedFullViewingKey,
        };
        use zcash_client_backend::data_api::WalletWrite;

        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(2, 5).unwrap();
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let network = WalletNetwork::Regtest;
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();
        let ufvk =
            UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), zip32::AccountId::ZERO)
                .unwrap()
                .to_unified_full_viewing_key()
                .encode(&network)
                .unwrap();
        let public_key = SeedPqSigner::new(&seed, &network, 21.into())
            .unwrap()
            .keygen_public(
                zip32::AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
            )
            .unwrap()[0]
            .public_key
            .to_vec();
        let export = |seed_fingerprint| {
            let reply = KeyReply {
                seed_fingerprint,
                network: Network::Regtest,
                account: 0,
                start: 0,
                public_keys: vec![public_key.clone()],
            };
            let account = ZcashUnifiedFullViewingKey::new(ufvk.clone(), 0, None);
            let mut accounts = ZcashAccounts::new(fingerprint.to_vec(), vec![account]);
            accounts.set_bonsai_keys(vec![encode(KEY_REPLY, &reply).unwrap()]);
            let cbor: Vec<u8> = accounts.try_into().unwrap();
            crate::api::keystone::decode_accounts_from_cbor(cbor).unwrap();
        };

        let uuid = {
            let _staging = keys::STAGING_TEST.lock().unwrap_or_else(|e| e.into_inner());
            export([7; 32]);
            assert!(!keys::with_receive_key(None, Some(&ufvk), |key| Ok(key.is_some())).unwrap());
            export(fingerprint);
            // A Ledger import of the same seed doesn't pick up the Keystone key.
            assert!(!keys::with_receive_key(None, None, |key| Ok(key.is_some())).unwrap());
            crate::api::wallet::import_hardware_account(
                path.into(),
                "regtest".into(),
                "Keystone".into(),
                ufvk.clone(),
                fingerprint.to_vec(),
                0,
                None,
                "keystone".into(),
                None,
            )
            .unwrap()
            .account_uuid
        };
        let id = keys::parse_account_uuid(&uuid).unwrap();
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
        assert!(has_pq_keys(&conn, id).unwrap());
        open_wallet_db_for_read(path, network)
            .unwrap()
            .update_chain_tip(20.into())
            .unwrap();
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(20,?1,1000,X'000000')",
            [vec![0u8; 32]],
        )
        .unwrap();
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;
        assert_eq!(key_request(path, &server.url, &uuid).await.unwrap(), None);
    }

    /// The Mainnet key of a connect export is stored at import, though the scan and the
    /// import run outside any Bonsai network scope.
    #[test]
    fn mainnet_connect_export_key_is_stored() {
        use ur_registry::zcash::{
            zcash_accounts::ZcashAccounts,
            zcash_unified_full_viewing_key::ZcashUnifiedFullViewingKey,
        };

        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let network = WalletNetwork::Main;
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();
        let ufvk =
            UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), zip32::AccountId::ZERO)
                .unwrap()
                .to_unified_full_viewing_key()
                .encode(&network)
                .unwrap();
        let public_key = SeedPqSigner::new(&seed, &network, bonsai_activation(network).unwrap())
            .unwrap()
            .keygen_public(
                zip32::AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
            )
            .unwrap()[0]
            .public_key
            .to_vec();
        let reply = KeyReply {
            seed_fingerprint: fingerprint,
            network: Network::Main,
            account: 0,
            start: 0,
            public_keys: vec![public_key],
        };
        let account = ZcashUnifiedFullViewingKey::new(ufvk.clone(), 0, None);
        let mut accounts = ZcashAccounts::new(fingerprint.to_vec(), vec![account]);
        accounts.set_bonsai_keys(vec![encode(KEY_REPLY, &reply).unwrap()]);

        let uuid = {
            let _staging = keys::STAGING_TEST.lock().unwrap_or_else(|e| e.into_inner());
            crate::api::keystone::decode_accounts_from_cbor(accounts.try_into().unwrap()).unwrap();
            crate::api::wallet::import_hardware_account(
                path.into(),
                "main".into(),
                "Keystone".into(),
                ufvk,
                fingerprint.to_vec(),
                0,
                None,
                "keystone".into(),
                None,
            )
            .unwrap()
            .account_uuid
        };
        let id = keys::parse_account_uuid(&uuid).unwrap();
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
        assert!(has_pq_keys(&conn, id).unwrap());
    }
}
