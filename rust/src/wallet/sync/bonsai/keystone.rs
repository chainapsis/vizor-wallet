//! Keystone derives Bonsai receiver keys and signs Bonsai payments, including ones that
//! spend or pay Ironwood notes. Requests and replies travel in `zcash-pczt` URs as a magic
//! prefix and a postcard body. The structs here mirror the firmware's `app_zcash_bonsai`
//! crate field for field.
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

/// Receiver keys asked of the Keystone per round: the one discovery needs and the next.
/// The SDK takes one key at a time (ZIP 333's window of one), and the next only once a
/// payment to the last one settles. Until then the spare waits in
/// `ext_vizor_bonsai_device_keys`, so that payment needs no second round.
const KEYS_PER_ROUND: u32 = 2;

/// The most bytes a Keystone signs into one reply, `REPLY_CAPACITY` in the firmware's
/// signer crate. The reply leaves the device as an animated QR, so this also bounds the
/// time it takes to scan.
const REPLY_CAPACITY: usize = 64 * 1024;

/// The most CBOR bytes a Keystone scans from one `zcash-pczt` UR. The UR wraps the request
/// in up to 8 bytes of CBOR, so a request may use the rest.
const REQUEST_CAPACITY: usize = 32 * 1024 - 8;

/// Request bytes besides the envelope: the magic prefix, the envelope's length, the
/// network, the seed fingerprint, the account and the two key lists' lengths, each at
/// its largest encoding.
const REQUEST_FIELDS: usize = 5 + 5 + 1 + 32 + 5 + 5 + 5;

/// The largest key list entry: a legacy key's flag and varint index, or a PQ key's index.
const REQUEST_BYTES_PER_INPUT: usize = 6;

/// What finalization and signing add to an Ironwood action at most. The IO finalizer
/// signs each padding spend and drops its key, and the device signs each other spend.
/// Either way a 64-byte spend authorization fills the action's empty slot.
const IRONWOOD_SIGNATURE_BYTES: usize = 64;

/// The binding key that finalization adds to the Ironwood bundle.
const IRONWOOD_BSK_BYTES: usize = 32;

/// Reply bytes a Max payment leaves free, so that a smaller amount over the same coins,
/// which adds a change output, still fits.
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

/// The firmware shows every output, change included, and refuses trailing bytes, so the
/// request names no change key.
#[derive(Serialize)]
struct SignRequest {
    /// The IO-finalized PCZT, so the device finds no padding spend left to sign.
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

/// Creates the table that keeps each round's spare receiver keys (see [`KEYS_PER_ROUND`]).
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

/// Writes `message` after its magic prefix.
fn encode(magic: &[u8], message: &impl Serialize) -> Result<Vec<u8>, String> {
    postcard::to_extend(message, magic.to_vec()).map_err(error)
}

/// The size of `pczt` once IO-finalized and signed by the device, at most: each Ironwood
/// action gains [`IRONWOOD_SIGNATURE_BYTES`] and the bundle its binding key. `None` if the
/// Ironwood bundle doesn't parse or the sum overflows.
fn signed_envelope_bound(pczt: &Pczt) -> Option<usize> {
    let actions = pczt
        .ironwood_bundle()
        .ok()?
        .map_or(0, |b| b.actions().len());
    let growth = match actions {
        0 => 0,
        n => n
            .checked_mul(IRONWOOD_SIGNATURE_BYTES)?
            .checked_add(IRONWOOD_BSK_BYTES)?,
    };
    pczt.serialize().len().checked_add(growth)
}

/// The size of the request for signing `pczt`, at most. The device scans one only up to
/// [`REQUEST_CAPACITY`].
fn request_bound(pczt: &Pczt) -> Option<usize> {
    pczt.transparent()
        .inputs()
        .len()
        .checked_add(pczt.pq_transparent().inputs().len())?
        .checked_mul(REQUEST_BYTES_PER_INPUT)?
        .checked_add(REQUEST_FIELDS)?
        .checked_add(signed_envelope_bound(pczt)?)
}

/// The reply size the firmware's `Request::review` reserves for signing `pczt`, which it
/// refuses above [`REPLY_CAPACITY`]: 112 bytes per legacy input, what each PQ input
/// waiting for a signature gains, and the request's envelope with its Ironwood
/// signatures (see [`signed_envelope_bound`]). `None` if the sum overflows.
pub(super) fn reply_bound(pczt: &Pczt) -> Option<usize> {
    let pq_signatures = pczt
        .pq_transparent()
        .inputs()
        .iter()
        .filter(|input| input.partial_signatures().is_empty() && input.input_script().is_none())
        .try_fold(0usize, |n, input| {
            n.checked_add(signature_reply_bytes(input.coin().parameters()))
        })?;
    pczt.transparent()
        .inputs()
        .len()
        .checked_mul(112)?
        .checked_add(pq_signatures)?
        .checked_add(signed_envelope_bound(pczt)?)
}

/// What a signature under `parameters` adds to its PQ input in the reply, as the firmware
/// counts it. The input maps each public key to its signature, so a signature adds a
/// public key and a signature.
fn signature_reply_bytes(parameters: transparent::pq::ParameterSet) -> usize {
    parameters.public_key_bytes() + parameters.signature_bytes()
}

/// Whether a Keystone scans the request for `pczt` and signs it in one reply. With
/// `change_room`, both must also leave [`CHANGE_ROOM`] bytes free.
pub(super) fn signs(pczt: &Pczt, change_room: bool) -> bool {
    let room = if change_room { CHANGE_ROOM } else { 0 };
    let fits = |bound: Option<usize>, capacity| {
        bound
            .and_then(|bound| bound.checked_add(room))
            .is_some_and(|bound| bound <= capacity)
    };
    fits(request_bound(pczt), REQUEST_CAPACITY) && fits(reply_bound(pczt), REPLY_CAPACITY)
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
    let reply = reply_bound(&pczt).ok_or("The Keystone reply is too large")?;
    Ok(Some(SigningTime {
        coins: pq + pczt.transparent().inputs().len(),
        sign_seconds: pq * SIGN_SECONDS_PER_PQ_COIN,
        scan_seconds: reply.div_ceil(SCAN_BYTES_PER_SECOND),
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
    // The device refuses a padding spend it would have to sign. Finalization signs them
    // and drops their keys, and changes nothing the device or the SDK checks.
    pczt.finalize_io()
        .map_err(|e| format!("Invalid proposal: {e:?}"))?;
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
            envelope: pczt.serialize(),
            network: network(),
            seed_fingerprint: seed.to_bytes(),
            account: account.into(),
            legacy_keys,
            pq_keys,
        },
    )?;
    // Proposals already passed `signs`. This guards the bound against an encoding change.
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
            if pczt
                .ironwood_bundle()
                .ok()
                .flatten()
                .is_none_or(|b| b.actions().is_empty())
            {
                return Ok(signed);
            }
            // The device doesn't prove. Its reply keeps every field the prover needs, and
            // a proof doesn't depend on the signatures, so neither QR carries one.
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
                network: Network::Regtest,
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
            format!("5a4252510102010202{}0001010501c801", "07".repeat(32))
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

    /// One round's spare key finishes discovery once a payment to the first key settles.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_spare_key_saves_the_next_round() {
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
