//! Keystone Bonsai requests use the firmware's `app_zcash_bonsai` postcard format
//! inside a `zcash-pczt` UR. A signing reply is the signed PCZT itself.
use super::*;
use serde::{Deserialize, Serialize};
use zakura_pq_keys::{
    PqKeyOrigin, PqKeyScope, PqProvisioningSigner, PqPublicKeyRecord, PqSignature,
    PqSignerCapabilities, PQ_PUBLIC_KEY_BYTES,
};
use zcash_protocol::consensus::NetworkType;

const SIGN_REQUEST: &[u8] = b"ZBRQ\x01";
const KEY_REQUEST: &[u8] = b"ZBKQ\x01";
const KEY_REPLY: &[u8] = b"ZBKR\x01";

/// Receiver keys asked of the Keystone per round: the one discovery needs and the next.
/// The SDK takes one key at a time (ZIP 333's window of one), and the next only once a
/// payment to the last one settles. Until then the spare waits in
/// `ext_vizor_bonsai_device_keys`, so that payment needs no second round.
const KEYS_PER_ROUND: u32 = 2;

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

/// The wire name of `network`.
fn wire_network(network: NetworkType) -> Network {
    match network {
        NetworkType::Main => Network::Main,
        NetworkType::Test => Network::Test,
        NetworkType::Regtest => Network::Regtest,
    }
}

/// The wire name of the network this build's Bonsai payments use.
fn network() -> Network {
    wire_network(bonsai_network().network_type())
}

/// Reads a Keystone key reply, refusing trailing bytes.
fn decode_reply(bytes: &[u8]) -> Option<KeyReply> {
    let (reply, rest) =
        postcard::take_from_bytes::<KeyReply>(bytes.strip_prefix(KEY_REPLY)?).ok()?;
    rest.is_empty().then_some(reply)
}

/// Returns the account a Keystone key reply is for, or `None` when it is unreadable.
pub(crate) fn reply_account(reply: &[u8]) -> Option<u32> {
    decode_reply(reply).map(|reply| reply.account)
}

/// The receiver keys a Keystone puts in its connect QR (see
/// `KeystoneAccountInfo::bonsai_keys`), by key index. Import stores them with the spare
/// keys of [`provision`], so discovery takes them without a key request.
pub(crate) struct ConnectKeys(Vec<(u32, Vec<u8>)>);

impl ConnectKeys {
    /// Reads `reply`, refusing it unless it holds account `account`'s receiver keys on
    /// `network` for wallet `seed`, starting at index 0.
    pub(crate) fn check(
        reply: &[u8],
        network: NetworkType,
        seed: &zip32::fingerprint::SeedFingerprint,
        account: zip32::AccountId,
    ) -> Result<Self, String> {
        let reply = decode_reply(reply).ok_or("Unreadable Quantum-Safe keys in the Keystone QR")?;
        if reply.seed_fingerprint != seed.to_bytes()
            || reply.network != wire_network(network)
            || reply.account != u32::from(account)
            || reply.start != 0
            || reply.public_keys.is_empty()
            || reply
                .public_keys
                .iter()
                .any(|key| key.len() != PQ_PUBLIC_KEY_BYTES)
        {
            return Err("The Keystone QR has Quantum-Safe keys for another account".into());
        }
        Ok(Self((0..).zip(reply.public_keys).collect()))
    }

    /// Stores the keys for account `id` in its import's transaction, which can't create
    /// tables: call [`create_device_keys`] first.
    pub(crate) fn store(
        &self,
        ext: &zcash_client_sqlite::ExtensionTransaction<'_>,
        id: AccountUuid,
    ) -> rusqlite::Result<()> {
        self.0.iter().try_for_each(|(index, key)| {
            ext.execute(
                "INSERT INTO ext_vizor_bonsai_device_keys VALUES (?1,?2,?3)",
                params![id.expose_uuid(), index, key],
            )
            .map(|_| ())
        })
    }
}

/// Creates the table that keeps each round's spare receiver keys (see [`KEYS_PER_ROUND`]).
pub(crate) fn create_device_keys(conn: &rusqlite::Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_device_keys (
            account_uuid BLOB NOT NULL REFERENCES accounts(uuid) ON DELETE CASCADE,
            key_index INTEGER NOT NULL, public_key BLOB NOT NULL,
            PRIMARY KEY(account_uuid, key_index)
        );",
    )
    .map_err(error)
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

/// Runs discovery, which takes stored spare keys first, and returns the request for the
/// receiver keys it or the next receive address still needs, with a spare (see
/// [`KEYS_PER_ROUND`]). Returns `None` when the account has every key it needs.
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
            count: (range.end.index() - range.start.index()).max(KEYS_PER_ROUND),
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

/// The SDK record of Keystone account `account`'s external receiver key `index`.
fn record(account: zip32::AccountId, index: u32, key: &[u8]) -> Result<PqPublicKeyRecord, String> {
    Ok(PqPublicKeyRecord {
        public_key: key.try_into().map_err(|_| "Invalid Bonsai public key")?,
        origin: PqKeyOrigin {
            network: bonsai_network().network_type(),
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
    let reply = decode_reply(reply).ok_or("Scan the Keystone's Bonsai keys QR")?;
    // A stored key reaches the SDK's seed check only when the SDK takes it.
    if reply.seed_fingerprint != seed.to_bytes()
        || reply.network != network()
        || reply.account != u32::from(account)
        || reply.public_keys.is_empty()
    {
        return Err("The Keystone reply is for another account".into());
    }
    let keys = (reply.start..)
        .zip(&reply.public_keys)
        .map(|(index, key)| record(account, index, key))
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
            .map(|key| record(account, index, &key))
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
/// not a Bonsai payment.
pub(crate) fn sign_request(path: &str, handle: u64, flow: &str) -> Result<Option<Vec<u8>>, String> {
    let Some(r) = REQUESTS.lock().map_err(error)?.get(&handle).cloned() else {
        return Ok(None);
    };
    if r.path != path || r.flow != flow {
        return Err("Proposal owner mismatch".into());
    }
    let db = open_wallet_db_for_read(path, bonsai_network())?;
    let (seed, account) = keystone(&db, r.account)?;
    let height = target(&db)?;
    let mut pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
        .map_err(|e| format!("Invalid proposal: {e:?}"))?;
    // Reserved transparent-only proposals already have fixed inputs and outputs.
    let envelope = if pczt.has_shielded_activity() {
        pczt.finalize_io()
            .map_err(|e| format!("Invalid proposal: {e:?}"))?;
        pczt.serialize()
    } else {
        r.envelope
    };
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
    Ok(Some(request))
}

/// Proves the Ironwood actions of the signed PCZT Keystone returned for [`sign_request`],
/// then stores and broadcasts the payment. The SDK checks the signed payment against the
/// reviewed one before storing it.
pub(crate) async fn finish(
    path: &str,
    url: &str,
    handle: u64,
    flow: &str,
    signed: Vec<u8>,
) -> Result<send::ExecuteProposalResult, String> {
    authorize(
        path,
        url,
        handle,
        flow,
        BroadcastChannel::Reuse,
        move |path, r, db, _, height| {
            keystone(db, r.account)?;
            let pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
                .map_err(|e| format!("Invalid proposal: {e:?}"))?;
            signing_checks::inputs(path, r, &pczt)?;
            if !pczt.has_shielded_activity() {
                return Ok(signed);
            }
            // Prove after signing to keep the proof out of both QRs.
            let mut signed = Pczt::parse(&signed, &bonsai_network(), height)
                .map_err(|e| format!("Invalid Keystone reply: {e:?}"))?;
            signed
                .prove(super::super::pczt::ironwood_orchard_proving_key())
                .map_err(|e| format!("Ironwood proof failed: {e:?}"))?;
            Ok(signed.serialize())
        },
    )
    .await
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

    /// A connect QR's keys spare the account's first key request, and keys that aren't
    /// the account's refuse its import.
    #[tokio::test(flavor = "multi_thread")]
    async fn connect_qr_keys_spare_the_first_key_request() {
        use crate::wallet::network::{
            configure_bonsai, configure_regtest_nu6_3_activation_height,
            configure_regtest_nu7_activation_height,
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
        let device = SeedPqSigner::new(&seed, &network, 21.into())
            .unwrap()
            .keygen_public(
                zip32::AccountId::ZERO,
                PqKeyPolicy::first_slice(),
                PqKeyIndex::ZERO..PqKeyIndex::new(2).unwrap(),
            )
            .unwrap();
        let reply = |change: fn(&mut KeyReply)| {
            let mut reply = KeyReply {
                seed_fingerprint: fingerprint,
                network: Network::Regtest,
                account: 0,
                start: 0,
                public_keys: device.iter().map(|k| k.public_key.to_vec()).collect(),
            };
            change(&mut reply);
            encode(KEY_REPLY, &reply).unwrap()
        };
        let import = |reply: &[u8]| {
            keys::import_hardware_account(
                path,
                network,
                "Keystone",
                &ufvk,
                &fingerprint,
                0,
                None,
                keys::HardwareSignerKind::Keystone,
                Some(reply),
            )
        };
        for bad in [
            reply(|r| r.seed_fingerprint = [7; 32]),
            reply(|r| r.network = Network::Test),
            reply(|r| r.account = 1),
            reply(|r| r.start = 1),
            reply(|r| r.public_keys.clear()),
            reply(|r| {
                r.public_keys[1].pop();
            }),
            [reply(|_| ()), vec![0]].concat(),
        ] {
            assert!(import(&bad).is_err());
        }
        // Nothing of the refused imports remains, or this would be a duplicate.
        let (uuid, _) = import(&reply(|_| ())).unwrap();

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
        let keys_in = |table: &str| {
            conn.prepare(&format!(
                "SELECT public_key FROM {table} ORDER BY key_index"
            ))
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<Result<Vec<Vec<u8>>, _>>()
            .unwrap()
        };
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_bonsai(20).await;

        assert_eq!(key_request(path, &server.url, &uuid).await.unwrap(), None);
        assert_eq!(
            keys_in("pq_transparent_keys"),
            [device[0].public_key.to_vec()]
        );
        assert_eq!(
            keys_in("ext_vizor_bonsai_device_keys"),
            [device[1].public_key.to_vec()]
        );
    }

    /// Decoding a connect QR gives each key reply to the account it names, and refuses
    /// one for an account the QR doesn't export.
    #[test]
    fn connect_qr_key_replies_go_to_their_accounts() {
        use ur_registry::zcash::{
            zcash_accounts::ZcashAccounts,
            zcash_unified_full_viewing_key::ZcashUnifiedFullViewingKey,
        };

        let reply = |account| {
            let reply = KeyReply {
                seed_fingerprint: [7; 32],
                network: Network::Main,
                account,
                start: 0,
                public_keys: vec![vec![9; PQ_PUBLIC_KEY_BYTES]; 2],
            };
            encode(KEY_REPLY, &reply).unwrap()
        };
        let decode = |replies: Vec<Vec<u8>>| {
            let mut accounts = ZcashAccounts::new(
                vec![7; 32],
                (0..2)
                    .map(|index| {
                        ZcashUnifiedFullViewingKey::new(format!("uview{index}"), index, None)
                    })
                    .collect(),
            );
            accounts.set_bonsai_keys(replies);
            let cbor: Vec<u8> = accounts.try_into().unwrap();
            crate::api::keystone::decode_accounts_from_cbor(cbor)
        };

        let infos = decode(vec![reply(1)]).unwrap();
        assert_eq!(infos[0].bonsai_keys, None);
        assert_eq!(infos[1].bonsai_keys, Some(reply(1)));
        assert!(decode(vec![])
            .unwrap()
            .iter()
            .all(|info| info.bonsai_keys.is_none()));
        assert!(decode(vec![reply(2)]).is_err());
        assert!(decode(vec![reply(1), reply(1)]).is_err());
        assert!(decode(vec![vec![1, 2]]).is_err());
    }

    /// One round's spare key finishes discovery once a payment to the first key settles.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_spare_key_saves_the_next_round() {
        use crate::wallet::network::{
            configure_bonsai, configure_regtest_nu6_3_activation_height,
            configure_regtest_nu7_activation_height,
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
        let (uuid, _) = keys::import_hardware_account(
            path,
            network,
            "Keystone",
            &ufvk,
            &fingerprint,
            0,
            None,
            keys::HardwareSignerKind::Keystone,
            None,
        )
        .unwrap();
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
            count: 2,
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
                PqKeyIndex::ZERO..PqKeyIndex::new(2).unwrap(),
            )
            .unwrap();
        let reply = |seed_fingerprint| {
            let public_keys = device.iter().map(|k| k.public_key.to_vec()).collect();
            let reply = KeyReply {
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
        assert_eq!(indices("pq_transparent_keys"), [0]);
        assert_eq!(indices("ext_vizor_bonsai_device_keys"), [1]);
        assert!(refresh_at(path, &server.url, &uuid, None).await.unwrap());

        conn.execute(
            "UPDATE pq_transparent_keys SET issued=1,settled=1 WHERE key_index=0",
            [],
        )
        .unwrap();
        assert!(refresh_at(path, &server.url, &uuid, None).await.unwrap());
        assert_eq!(indices("pq_transparent_keys"), [0, 1]);
        assert!(indices("ext_vizor_bonsai_device_keys").is_empty());
        assert_eq!(key_request(path, &server.url, &uuid).await.unwrap(), None);
    }
}
