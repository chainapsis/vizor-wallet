//! Keystone derives Bonsai receiver keys and signs Bonsai payments. Requests and
//! replies travel in `zcash-pczt` URs as a magic prefix and a postcard body. The structs
//! here mirror the firmware's `keystone-bonsai-regtest-signer` crate field for field.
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

#[derive(Serialize)]
struct LegacyKey {
    internal: bool,
    index: u32,
}

#[derive(Serialize)]
struct ChangeKey {
    pq_output: u32,
    key_index: u32,
}

#[derive(Serialize)]
struct SignRequest {
    envelope: Vec<u8>,
    seed_fingerprint: [u8; 32],
    account: u32,
    legacy_keys: Vec<LegacyKey>,
    pq_keys: Vec<u32>,
    change: Option<ChangeKey>,
}

/// The network a key request derives receivers for.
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

/// Writes `message` after its magic prefix.
fn encode(magic: &[u8], message: &impl Serialize) -> Result<Vec<u8>, String> {
    postcard::to_extend(message, magic.to_vec()).map_err(error)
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

/// Runs discovery and returns the request for the receiver keys it or the next receive
/// address needs, or `None` when the account has every key it needs.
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

/// The keys of one Keystone reply. The SDK checks the reply's seed, range and origins
/// against the account before it stores them.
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

/// Stores the receiver keys of a Keystone reply to [`key_request`].
pub(crate) fn provision(path: &str, uuid: &str, reply: &[u8]) -> Result<(), String> {
    proposal_locks::require_active_session()?;
    let id = keys::parse_account_uuid(uuid)?;
    let mut db = open_wallet_db_for_read(path, bonsai_network())?;
    let (_, account) = keystone(&db, id)?;
    let (reply, rest) = reply
        .strip_prefix(KEY_REPLY)
        .and_then(|body| postcard::take_from_bytes::<KeyReply>(body).ok())
        .ok_or("Scan the Keystone's Bonsai keys QR")?;
    if !rest.is_empty()
        || reply.network != network()
        || reply.account != u32::from(account)
        || reply.public_keys.is_empty()
    {
        return Err("The Keystone reply is for another account".into());
    }
    let keys = (reply.start..)
        .zip(&reply.public_keys)
        .map(|(index, key)| {
            Ok(PqPublicKeyRecord {
                public_key: key
                    .as_slice()
                    .try_into()
                    .map_err(|_| "Invalid Bonsai public key")?,
                origin: PqKeyOrigin {
                    network: bonsai_network().network_type(),
                    account,
                    policy: PqKeyPolicy::first_slice(),
                    scope: PqKeyScope::External,
                    index: PqKeyIndex::new(index).ok_or("Invalid key index")?,
                },
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let range = keys[0].origin.index..keys[keys.len() - 1].origin.index.saturating_add(1);
    let mut signer = DeviceKeys {
        seed: zip32::fingerprint::SeedFingerprint::from_bytes(reply.seed_fingerprint),
        keys,
    };
    with_wallet_db_write_lock("bonsai.keystone_provision", || {
        proposal_locks::require_active_session()?;
        db.provision_pq_transparent_keys(id, &mut signer, range)
            .map_err(error)
    })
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
    let pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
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
    // The device indexes keys by PQ input, so take them in the envelope's input order.
    let pq_keys = pczt
        .pq_transparent()
        .inputs()
        .iter()
        .map(|input| {
            input
                .key_origin()
                .map(|origin| origin.key_index())
                .filter(|index| r.pq_keys.iter().any(|k| k.origin.index.index() == *index))
                .ok_or("Missing Quantum-Safe input key")
        })
        .collect::<Result<_, _>>()?;
    let change = r
        .change_index
        .map(|key_index| {
            let output = pczt
                .pq_transparent()
                .outputs()
                .iter()
                .position(|o| o.key_origin().is_some_and(|k| k.key_index() == key_index))
                .ok_or("Missing Quantum-Safe change")?;
            Ok::<_, String>(ChangeKey {
                pq_output: u32::try_from(output).map_err(error)?,
                key_index,
            })
        })
        .transpose()?;
    encode(
        SIGN_REQUEST,
        &SignRequest {
            envelope: r.envelope,
            seed_fingerprint: seed.to_bytes(),
            account: account.into(),
            legacy_keys,
            pq_keys,
            change,
        },
    )
    .map(Some)
}

/// Stores and broadcasts a payment from the signed PCZT Keystone returned for
/// [`sign_request`].
pub(crate) async fn finish(
    path: &str,
    url: &str,
    handle: u64,
    flow: &str,
    signed: Vec<u8>,
) -> Result<send::ExecuteProposalResult, String> {
    authorize(path, url, handle, flow, move |path, r, db, _, height| {
        keystone(db, r.account)?;
        let pczt = Pczt::parse(&r.envelope, &bonsai_network(), height)
            .map_err(|e| format!("Invalid proposal: {e:?}"))?;
        signing_checks::inputs(path, r, &pczt)?;
        Ok(signed)
    })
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
                seed_fingerprint: [7; 32],
                account: 0,
                legacy_keys: vec![LegacyKey {
                    internal: true,
                    index: 5,
                }],
                pq_keys: vec![200],
                change: Some(ChangeKey {
                    pq_output: 1,
                    key_index: 4,
                }),
            },
        )
        .unwrap();
        assert_eq!(
            hex::encode(sign),
            format!("5a42525101020102{}0001010501c801010104", "07".repeat(32))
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
}
