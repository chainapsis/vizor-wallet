//! Read-only participation discovery. No spending key, hotkey, PIR or proof
//! generation is needed. Network transport stays at the wallet boundary.
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tendermint::validator;
#[path = "participation_evidence.rs"]
mod evidence;
use evidence::*;
use zcash_client_backend::data_api::{Account, WalletRead};
use zcash_voting::{
    governance, proxy::registry::RegistryProofRequest, selection::select_snapshot_note_infos,
    types::NoteInfo,
};

use super::network::{voting_network, wallet_network};
use crate::wallet::sync::open_wallet_db_for_read;

// Explicit consensus-key trust, independent of the server returning a proof.
// The manifest records reviewed pins; the application never advances them.
// See docs/voting-participation.md before updating these trust anchors.
#[derive(Deserialize)]
struct TrustAnchor {
    chain_id: String,
    validator_set_hash: String,
}
fn trust_anchor(network: &str) -> Result<TrustAnchor, String> {
    let mut anchors: std::collections::BTreeMap<String, TrustAnchor> =
        serde_json::from_str(include_str!("trust/anchors.json")).map_err(|_| INVALID)?;
    anchors.remove(network).ok_or_else(|| INVALID.into())
}
// Chain ids are built in, so a chain id change ships in a Vizor release.
const MAIN_CHAIN_ID: &str = "zvote-1";
const STAGE_CHAIN_ID: &str = "svote-1";
// Set only by the local integration harness. Production/testnet never consult
// this anchor; their compiled trust roots remain authoritative.
static REGTEST_TRUST: std::sync::OnceLock<(String, String)> = std::sync::OnceLock::new();
pub fn configure_regtest_trust(chain: String, validator_hash: String) -> Result<(), String> {
    let _: tendermint::chain::Id = chain.parse().map_err(|_| INVALID)?;
    let hash = hex::decode(&validator_hash).map_err(|_| INVALID)?;
    if hash.len() != 32 {
        return Err(INVALID.into());
    }
    let anchor = (chain, validator_hash.to_uppercase());
    // `get_or_init` keeps two callers setting the same anchor from racing.
    if REGTEST_TRUST.get_or_init(|| anchor.clone()) == &anchor {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}

const MAX_NOTES: usize = 1024;
const MAX_JSON: usize = 8 * 1024 * 1024;

/// Most registry entries one evidence answer proves: the delegates one
/// allocation may name (contracts-v1 §11.6).
const MAX_REGISTRY_ENTRIES: usize = 8;

/// A kind of `vote` store key the reader proves. Any kind may be proven
/// absent; the kind sets which value a membership proof may claim
/// (contracts-v1 §11.6).
#[derive(Clone, Debug, PartialEq, Eq)]
enum KeyKind {
    /// `[1, 0] || round(32) || nf(32)`: a spent governance nullifier, whose
    /// value is exactly `[1]`.
    GovernanceNullifier,
    /// A registry entry, under zcash_voting's value rule for it
    /// ([`RegistryProofRequest::admits`]).
    Registry(RegistryProofRequest),
}

impl KeyKind {
    /// Whether a membership proof may claim `value`, which is non-empty: an
    /// empty value claims absence.
    fn admits(&self, value: &[u8]) -> bool {
        match self {
            Self::GovernanceNullifier => value == [1],
            Self::Registry(request) => request.admits(value),
        }
    }
}

/// A store key the reader proves, with its kind.
struct ProvenKey {
    kind: KeyKind,
    bytes: Vec<u8>,
}

impl ProvenKey {
    /// A governance-nullifier key from its hex form.
    fn governance_nullifier(key: &str) -> Result<Self, String> {
        let bytes = hex::decode(key).map_err(|_| INVALID)?;
        if bytes.len() != 66 || bytes[..2] != [1, 0] {
            return Err(INVALID.into());
        }
        Ok(Self {
            kind: KeyKind::GovernanceNullifier,
            bytes,
        })
    }

    /// The registry entry key of delegate `delegate_index`.
    fn registry(delegate_index: u32) -> Self {
        let request = RegistryProofRequest { delegate_index };
        Self {
            bytes: request.store_key(),
            kind: KeyKind::Registry(request),
        }
    }
}

#[derive(Serialize, Deserialize)]
pub struct Candidates {
    pub keys: Vec<String>,
    pub fingerprint: String,
    #[serde(default)]
    pub confirmed: Vec<String>,
}

fn notes(
    db_path: &str,
    account: &str,
    network: &str,
    round: &str,
    snapshot: u64,
) -> Result<(Vec<NoteInfo>, Candidates), String> {
    let net = voting_network(crate::wallet::keys::parse_network(network)?);
    let db = open_wallet_db_for_read(db_path, wallet_network(net))?;
    let height = db
        .block_fully_scanned()
        .map_err(|_| INVALID)?
        .map(|m| u64::from(u32::from(m.block_height())))
        .unwrap_or(0);
    if height < snapshot {
        return Err("Voting snapshot is not synced".into());
    }
    let uuid = zcash_client_sqlite::AccountUuid::from_uuid(account.parse().map_err(|_| INVALID)?);
    let account_info = db.get_account(uuid).map_err(|_| INVALID)?.ok_or(INVALID)?;
    let fvk = account_info
        .ufvk()
        .and_then(|u| u.orchard())
        .ok_or(INVALID)?
        .to_bytes();
    let round_bytes = hex::decode(round).map_err(|_| INVALID)?;
    if round_bytes.len() != 32 {
        return Err(INVALID.into());
    }
    let dom = governance::compute_nullifier_domain(&round_bytes).map_err(|_| INVALID)?;
    let mut notes = select_snapshot_note_infos(&db, account, snapshot).map_err(|_| INVALID)?;
    notes.sort_by(|a, b| a.nullifier.cmp(&b.nullifier));
    notes.dedup_by(|a, b| a.nullifier == b.nullifier);
    if notes.len() > MAX_NOTES {
        return Err("Voting participation note limit exceeded".into());
    }
    let keys = notes
        .iter()
        .map(|n| {
            let nf = governance::derive_gov_nullifier(&fvk[32..64], &dom, &n.nullifier)
                .map_err(|_| INVALID)?;
            let mut key = vec![1, 0];
            key.extend_from_slice(&round_bytes);
            key.extend(nf);
            Ok(hex::encode(key))
        })
        .collect::<Result<Vec<_>, String>>()?;
    let fingerprint = hex::encode(Sha256::digest(
        serde_json::to_vec(&(network, round, snapshot, &keys)).map_err(|_| INVALID)?,
    ));
    let confirmed = confirmed_keys(db_path, account, round, &notes, &keys)?;
    Ok((
        notes,
        Candidates {
            keys,
            fingerprint,
            confirmed,
        },
    ))
}

fn confirmed_keys(
    db_path: &str,
    account: &str,
    round: &str,
    notes: &[NoteInfo],
    keys: &[String],
) -> Result<Vec<String>, String> {
    let db = super::db::open_voting_db(db_path, account).map_err(|e| e.to_string())?;
    let mut found = Vec::new();
    for index in 0..db.get_bundle_count(round).map_err(|_| INVALID)? {
        if db.load_van_position(round, index).is_err() {
            continue;
        }
        let positions = zcash_voting::storage::queries::load_bundle_note_positions(
            &db.conn(),
            round,
            account,
            index,
        )
        .map_err(|_| INVALID)?;
        let bundle: Vec<NoteInfo> = positions
            .iter()
            .filter_map(|p| notes.iter().find(|n| n.position == *p).cloned())
            .collect();
        if zcash_voting::storage::queries::require_bundle_notes(
            &db.conn(),
            round,
            account,
            index,
            &bundle,
        )
        .is_err()
        {
            continue;
        }
        for n in bundle {
            if let Some(i) = notes
                .iter()
                .position(|candidate| candidate.nullifier == n.nullifier)
            {
                found.push(keys[i].clone());
            }
        }
    }
    Ok(found)
}

pub fn prepare(
    db_path: &str,
    account: &str,
    network: &str,
    round: &str,
    snapshot: u64,
) -> Result<String, String> {
    serde_json::to_string(&notes(db_path, account, network, round, snapshot)?.1)
        .map_err(|_| INVALID.into())
}

#[derive(Deserialize)]
struct Evidence {
    commit: Envelope<CommitResult>,
    validators: Envelope<ValidatorsResult>,
    queries: Vec<Envelope<QueryResult>>,
}

fn bundled_validators(network: &str) -> Result<&'static validator::Set, String> {
    static MAIN: std::sync::OnceLock<Result<validator::Set, String>> = std::sync::OnceLock::new();
    static TEST: std::sync::OnceLock<Result<validator::Set, String>> = std::sync::OnceLock::new();
    let (slot, json, chain) = match network {
        "main" => (
            &MAIN,
            include_str!("trust/main-validators.json"),
            MAIN_CHAIN_ID,
        ),
        "test" => (
            &TEST,
            include_str!("trust/test-validators.json"),
            STAGE_CHAIN_ID,
        ),
        _ => return Err(INVALID.into()),
    };
    slot.get_or_init(|| {
        let validators = serde_json::from_str(json).map_err(|_| INVALID)?;
        let set = checked_validator_set(&ValidatorsResult { validators })?;
        let anchor = trust_anchor(network)?;
        if set.hash().to_string() != anchor.validator_set_hash || anchor.chain_id != chain {
            return Err(INVALID.into());
        }
        Ok(set)
    })
    .as_ref()
    .map_err(Clone::clone)
}

/// Sets the regtest anchor every Rust test shares: the stage chain and its
/// bundled validator set, so registry tests can run on `regtest`.
#[cfg(test)]
pub(crate) fn configure_test_regtest_trust() {
    configure_regtest_trust(
        STAGE_CHAIN_ID.into(),
        trust_anchor("test").unwrap().validator_set_hash,
    )
    .unwrap();
}

/// The vote chain id the reader trusts for `network`: built in for mainnet
/// and testnet, and the local harness's for regtest once configured.
pub fn vote_chain_id(network: &str) -> Result<String, String> {
    match network {
        "main" => Ok(MAIN_CHAIN_ID.to_owned()),
        "test" => Ok(STAGE_CHAIN_ID.to_owned()),
        "regtest" => REGTEST_TRUST
            .get()
            .map(|(chain, _)| chain.clone())
            .ok_or_else(|| INVALID.to_owned()),
        _ => Err(INVALID.into()),
    }
}

fn verify_header(
    commit: &CommitResult,
    validators: &ValidatorsResult,
    network: &str,
    now: i64,
) -> Result<(), String> {
    let set = checked_validator_set(validators)?;
    let (chain, trusted) = match network {
        "main" => (MAIN_CHAIN_ID, bundled_validators("main")?),
        "test" => (STAGE_CHAIN_ID, bundled_validators("test")?),
        "regtest" => {
            let (chain, pin) = REGTEST_TRUST.get().ok_or(INVALID)?;
            if set.hash().to_string() != *pin {
                return Err(INVALID.into());
            }
            (chain.as_str(), &set)
        }
        _ => return Err(INVALID.into()),
    };
    verify_header_with_trust(commit, &set, chain, trusted, now)
}

/// Proves `key` of `kind` from one `abci_query` answer under `app_hash`: the
/// proven value, or `None` when the answer proves the key absent.
fn verify_kind_query(
    q: &QueryResponse,
    kind: &KeyKind,
    key: &[u8],
    app_hash: &[u8],
    height: u64,
) -> Result<Option<Vec<u8>>, String> {
    verify_query_value(q, key, app_hash, height, |value| kind.admits(value))
}

/// Verifies `evidence` for governance-nullifier `keys`, in order: whether
/// each nullifier is spent.
pub fn verify(
    keys: &[String],
    network: &str,
    evidence: &str,
    now: i64,
) -> Result<Vec<bool>, String> {
    let keys = keys
        .iter()
        .map(|key| ProvenKey::governance_nullifier(key))
        .collect::<Result<Vec<_>, _>>()?;
    Ok(verify_keys(&keys, network, evidence, now)?
        .iter()
        .map(Option::is_some)
        .collect())
}

/// Verifies `evidence` for `keys` under `network`'s trust anchor, in order:
/// each key's proven value, or `None` where the chain proves it absent.
fn verify_keys(
    keys: &[ProvenKey],
    network: &str,
    evidence: &str,
    now: i64,
) -> Result<Vec<Option<Vec<u8>>>, String> {
    verify_evidence(keys, evidence, |commit, validators| {
        verify_header(commit, validators, network, now)
    })
}

/// [`verify_keys`] with the header check passed in, so tests can bring
/// their own trust anchor.
fn verify_evidence(
    keys: &[ProvenKey],
    evidence: &str,
    header_check: impl FnOnce(&CommitResult, &ValidatorsResult) -> Result<(), String>,
) -> Result<Vec<Option<Vec<u8>>>, String> {
    if evidence.len() > MAX_JSON || keys.len() > MAX_NOTES {
        return Err(INVALID.into());
    }
    let e: Evidence = serde_json::from_str(evidence).map_err(|_| INVALID)?;
    header_check(&e.commit.result, &e.validators.result)?;
    if keys.len() != e.queries.len() {
        return Err(INVALID.into());
    }
    let h = &e.commit.result.signed_header.header;
    let height = h.height.value().checked_sub(1).ok_or(INVALID)?;
    keys.iter()
        .zip(&e.queries)
        .map(|(key, q)| {
            verify_kind_query(
                &q.result.response,
                &key.kind,
                &key.bytes,
                h.app_hash.as_bytes(),
                height,
            )
        })
        .collect()
}

/// The registry entry keys of delegates `indices`, in order (contracts-v1
/// §11.6). A check names 1 to [`MAX_REGISTRY_ENTRIES`] distinct indices,
/// never 0, which the chain never assigns.
fn registry_keys(indices: &[u32]) -> Result<Vec<ProvenKey>, String> {
    let distinct = indices
        .iter()
        .collect::<std::collections::HashSet<_>>()
        .len();
    if indices.is_empty()
        || indices.len() > MAX_REGISTRY_ENTRIES
        || distinct != indices.len()
        || indices.contains(&0)
    {
        return Err(format!(
            "A registry check names 1 to {MAX_REGISTRY_ENTRIES} distinct nonzero delegate indices"
        ));
    }
    Ok(indices.iter().copied().map(ProvenKey::registry).collect())
}

/// The `vote` store keys that prove delegate entries `indices`, in order,
/// under [`registry_keys`]'s rule.
pub fn registry_entry_keys(indices: &[u32]) -> Result<Vec<Vec<u8>>, String> {
    Ok(registry_keys(indices)?
        .into_iter()
        .map(|key| key.bytes)
        .collect())
}

/// Verifies `evidence` for the registry entries of delegates `indices`, in
/// order: each entry's proven bytes, or `None` where the chain proves it
/// absent. zcash_voting decodes the entries, the reader only proves them.
pub fn verify_registry_entries(
    indices: &[u32],
    network: &str,
    evidence: &str,
    now: i64,
) -> Result<Vec<Option<Vec<u8>>>, String> {
    verify_keys(&registry_keys(indices)?, network, evidence, now)
}

// Call only with candidates freshly read from the wallet DB. Empty evidence is
// meaningful only when that locally verified snapshot still contains no notes.
#[cfg(test)]
fn verify_prepared_candidates(
    candidates: &Candidates,
    fingerprint: &str,
    network: &str,
    evidence: &str,
    now: i64,
) -> Result<Vec<bool>, String> {
    if candidates.fingerprint != fingerprint {
        return Err(INVALID.into());
    }
    if candidates.keys.is_empty() && evidence.is_empty() {
        return Ok(Vec::new());
    }
    verify(&candidates.keys, network, evidence, now)
}

/// A local observation is bound to the full governance store key. It is a
/// disposable app cache, not remote evidence or authority to submit a vote.
#[derive(Clone, Serialize, Deserialize)]
struct Observation {
    used: bool,
    height: u64,
}

fn incremental_observations(
    candidates: &Candidates,
    network: &str,
    evidence: &str,
    now: i64,
) -> Result<std::collections::BTreeMap<String, Observation>, String> {
    let value: serde_json::Value = serde_json::from_str(evidence).map_err(|_| INVALID)?;
    let mut cached: std::collections::BTreeMap<String, Observation> =
        serde_json::from_value(value["cached"].clone()).map_err(|_| INVALID)?;
    cached.retain(|key, _| candidates.keys.contains(key));
    let keys: Vec<String> =
        serde_json::from_value(value["queryKeys"].clone()).map_err(|_| INVALID)?;
    if keys.len() > MAX_NOTES
        || keys.iter().any(|k| !candidates.keys.contains(k))
        || keys.iter().collect::<std::collections::HashSet<_>>().len() != keys.len()
    {
        return Err(INVALID.into());
    }
    if keys.is_empty() {
        return Ok(cached);
    }
    let commit: Envelope<CommitResult> =
        serde_json::from_value(value["commit"].clone()).map_err(|_| INVALID)?;
    let validators: Envelope<ValidatorsResult> =
        serde_json::from_value(value["validators"].clone()).map_err(|_| INVALID)?;
    verify_header(&commit.result, &validators.result, network, now)?;
    let queries = value["queries"].as_array().ok_or(INVALID)?;
    if keys.len() != queries.len() {
        return Err(INVALID.into());
    }
    let h = &commit.result.signed_header.header;
    let height = h.height.value().checked_sub(1).ok_or(INVALID)?;
    for (key, raw) in keys.iter().zip(queries) {
        let Ok(query) = serde_json::from_value::<Envelope<QueryResult>>(raw.clone()) else {
            continue;
        };
        let bytes = hex::decode(key).map_err(|_| INVALID)?;
        if let Ok(used) = verify_query(
            &query.result.response,
            &bytes,
            h.app_hash.as_bytes(),
            height,
        ) {
            let old = cached.get(key);
            if old.is_some_and(|o| o.used || o.height > height) {
                continue;
            }
            cached.insert(key.clone(), Observation { used, height });
        }
    }
    Ok(cached)
}

/// Re-read the note set after network I/O, rejecting a changed restore/snapshot.
/// No remote result can mark a different account or note set as unavailable.
pub fn evaluate(
    db_path: &str,
    account: &str,
    network: &str,
    round: &str,
    snapshot: u64,
    fingerprint: &str,
    evidence: &str,
    now: i64,
    max_real_notes: Option<u32>,
) -> Result<String, String> {
    let (notes, candidates) = notes(db_path, account, network, round, snapshot)?;
    if fingerprint != candidates.fingerprint || evidence.len() > MAX_JSON {
        return Err(INVALID.into());
    }
    let mut observations = incremental_observations(&candidates, network, evidence, now)?;
    for key in &candidates.confirmed {
        observations.insert(
            key.clone(),
            Observation {
                used: true,
                height: 0,
            },
        );
    }
    let used: Vec<Option<bool>> = candidates
        .keys
        .iter()
        .map(|k| observations.get(k).map(|o| o.used))
        .collect();
    let excluded: Vec<String> = notes
        .iter()
        .zip(&used)
        .filter_map(|(n, u)| (*u != Some(false)).then(|| hex::encode(&n.nullifier)))
        .collect();
    let remaining: Vec<_> = notes
        .into_iter()
        .zip(&used)
        .filter_map(|(n, used)| (*used == Some(false)).then_some(n))
        .collect();
    let policy = match max_real_notes {
        None => zcash_voting::recoverable_bundle_policy_v1(),
        Some(n) => zcash_voting::BundlePolicy::from_optional_max_real_notes_per_bundle(Some(n))
            .map_err(|_| INVALID)?,
    };
    let eligible = if remaining.is_empty() {
        false
    } else {
        zcash_voting::minimum_voting_eligibility_and_plan_for_notes(&remaining, policy)
            .map_err(|_| INVALID)?
            .0
            .is_eligible()
    };
    let local_state = save_exclusions(db_path, account, round, snapshot, &excluded)?;
    serde_json::to_string(&serde_json::json!({
        "localState": local_state,
        "fingerprint": fingerprint,
        "usedCount": used.iter().filter(|v| **v == Some(true)).count(),
        "complete": used.iter().all(Option::is_some),
        "observations": observations,
        "noteCount": used.len(),
        "remainingEligible": eligible,
    }))
    .map_err(|_| INVALID.into())
}

const TABLE: &str = "CREATE TABLE IF NOT EXISTS vizor_voting_participation (
 wallet_id TEXT NOT NULL, round_id TEXT NOT NULL, snapshot INTEGER NOT NULL,
 excluded TEXT NOT NULL, PRIMARY KEY(wallet_id, round_id))";

fn save_exclusions(
    db_path: &str,
    account: &str,
    round: &str,
    snapshot: u64,
    excluded: &[String],
) -> Result<bool, String> {
    // No sidecar write lock: it existed because delegation bundles held
    // independent SQLite connections that could race each other. Every handle
    // for one sidecar now shares a single connection with SDK-owned busy
    // handling, so opening and writing here is already serialized.
    let db = super::db::open_voting_db(db_path, account).map_err(|_| INVALID)?;
    let excluded = serde_json::to_string(excluded).map_err(|_| INVALID)?;
    // One guard across the check and the write. Individually serialized
    // statements are not enough here: `setup_bundles` committing a bundle plan
    // between them would leave this recording exclusions for a round the
    // wallet has just started, and reporting "not started locally" for it —
    // which is what makes Home cache an active round as unavailable. The
    // bundle count is queried inline rather than through `get_bundle_count`
    // because that re-locks the same connection.
    let conn = db.conn();
    conn.execute_batch(TABLE).map_err(|_| INVALID)?;
    let bundles: i64 = conn
        .query_row(
            "SELECT COUNT(*) FROM bundles WHERE round_id = ?1 AND wallet_id = ?2",
            rusqlite::params![round, db.wallet_id()],
            |row| row.get(0),
        )
        .map_err(|_| INVALID)?;
    // Never replan a round someone has already started locally, including
    // a concurrently prepared round. Existing recovery remains authoritative.
    if bundles > 0 {
        return Ok(true);
    }
    conn.execute(
        "INSERT OR REPLACE INTO vizor_voting_participation VALUES (?1,?2,?3,?4)",
        rusqlite::params![account, round, snapshot, excluded],
    )
    .map_err(|_| INVALID)?;
    Ok(false)
}

pub fn filter_notes(
    db: &zcash_voting::storage::VotingDb,
    round: &str,
    snapshot: u64,
    notes: &[NoteInfo],
) -> Result<Vec<NoteInfo>, String> {
    use rusqlite::OptionalExtension;
    let conn = db.conn();
    let exists: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='vizor_voting_participation')", [], |r| r.get(0)).map_err(|_| INVALID)?;
    if !exists {
        return Ok(notes.to_vec());
    }
    let excluded: Option<String> = conn.query_row("SELECT excluded FROM vizor_voting_participation WHERE wallet_id=?1 AND round_id=?2 AND snapshot=?3",
        rusqlite::params![db.wallet_id(),round,snapshot], |r| r.get(0)).optional().map_err(|_| INVALID)?;
    let Some(raw) = excluded else {
        return Ok(notes.to_vec());
    };
    let excluded: std::collections::HashSet<String> =
        serde_json::from_str(&raw).map_err(|_| INVALID)?;
    Ok(notes
        .iter()
        .filter(|n| !excluded.contains(&hex::encode(&n.nullifier)))
        .cloned()
        .collect())
}

pub fn clear_account(db: &zcash_voting::storage::VotingDb) -> Result<(), String> {
    let conn = db.conn();
    let exists: bool = conn.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='vizor_voting_participation')", [], |r| r.get(0)).map_err(|_| INVALID)?;
    if exists {
        conn.execute(
            "DELETE FROM vizor_voting_participation WHERE wallet_id=?1",
            [db.wallet_id()],
        )
        .map_err(|_| INVALID)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD as B64, Engine};
    use tendermint::block::signed_header::SignedHeader;
    use tendermint_light_client_verifier::operations::voting_power::{
        ProdVotingPowerCalculator, VotingPowerCalculator,
    };

    pub(super) fn fixture(network: &str) -> (serde_json::Value, Vec<String>, i64) {
        let text = match network {
            "main" => include_str!("../../../tests/fixtures/voting-participation/main.json"),
            _ => include_str!("../../../tests/fixtures/voting-participation/test.json"),
        };
        let value: serde_json::Value = serde_json::from_str(text).unwrap();
        let keys = serde_json::from_value(value["keys"].clone()).unwrap();
        let header: SignedHeader =
            serde_json::from_value(value["commit"]["result"]["signed_header"].clone()).unwrap();
        let now = header.header.time.unix_timestamp();
        (value, keys, now)
    }

    #[test]
    fn refreshed_main_anchor_authenticates_transition_and_latest_commit() {
        let transition: serde_json::Value = serde_json::from_str(include_str!(
            "../../../tests/fixtures/voting-participation/main-anchor-refresh.json"
        ))
        .unwrap();
        let previous = checked_validator_set(&ValidatorsResult {
            validators: serde_json::from_value(transition["previous_validators"].clone()).unwrap(),
        })
        .unwrap();
        assert_eq!(
            previous.hash().to_string(),
            "621A1E2C532170C3C0BC2E951D26C1CCA7A0EFB009AA15820D648D336C64F6BD"
        );
        let historical: serde_json::Value = serde_json::from_str(include_str!(
            "../../../tests/fixtures/voting-participation/main-20261102.json"
        ))
        .unwrap();
        let current = checked_validator_set(
            &serde_json::from_value::<ValidatorsResult>(historical["validators"]["result"].clone())
                .unwrap(),
        )
        .unwrap();
        let bridge: CommitResult =
            serde_json::from_value(transition["commit"]["result"].clone()).unwrap();
        // The previous trusted committee authenticates the new validator-set
        // hash, with >2/3 valid signing power under both sets.
        verify_header_with_trust(
            &bridge,
            &current,
            "zvote-1",
            &previous,
            bridge.signed_header.header.time.unix_timestamp(),
        )
        .unwrap();

        // A latest /commit response need not contain every validator's signature.
        // This real commit has 90/130 current power but only 60/100 old power.
        let evidence = historical;
        let latest: CommitResult =
            serde_json::from_value(evidence["commit"]["result"].clone()).unwrap();
        let old_power = ProdVotingPowerCalculator::default()
            .voting_power_in(
                &latest.signed_header,
                &previous,
                tendermint::trust_threshold::TrustThresholdFraction::TWO_THIRDS,
            )
            .unwrap();
        assert_eq!((old_power.tallied, old_power.total), (60, 100));
        let now = latest.signed_header.header.time.unix_timestamp();
        assert!(verify_header_with_trust(&latest, &current, "zvote-1", &previous, now).is_err());
        verify_header_with_trust(&latest, &current, "zvote-1", &current, now).unwrap();
    }

    #[test]
    fn incremental_cache_keeps_valid_siblings_and_never_needs_fresh_evidence_for_known_notes() {
        let (mut value, keys, now) = fixture("main");
        let candidates = Candidates {
            keys: keys.clone(),
            fingerprint: "snapshot".into(),
            confirmed: Vec::new(),
        };
        value["cached"] = serde_json::json!({});
        value["queryKeys"] = serde_json::json!(keys);
        let all = incremental_observations(&candidates, "main", &value.to_string(), now).unwrap();
        assert_eq!(all.len(), keys.len());
        assert!(all.values().any(|o| o.used));
        assert!(all.values().any(|o| !o.used));
        value["queries"][0] = serde_json::json!({"malformed": true});
        let partial =
            incremental_observations(&candidates, "main", &value.to_string(), now).unwrap();
        assert_eq!(partial.len(), keys.len() - 1);
        assert!(!partial.contains_key(&keys[0]));
        let cached = serde_json::json!({"cached": all, "queryKeys": []});
        let restored =
            incremental_observations(&candidates, "main", &cached.to_string(), now + 86400)
                .unwrap();
        assert_eq!(restored.len(), keys.len());
        let changed = Candidates {
            keys: vec![keys[0].clone(), "0100".into()],
            fingerprint: "changed".into(),
            confirmed: Vec::new(),
        };
        let retained =
            incremental_observations(&changed, "main", &cached.to_string(), now).unwrap();
        assert_eq!(retained.len(), 1);
    }

    pub(super) fn test_validators(powers: &[(u8, u64)]) -> validator::Set {
        let validators = powers
            .iter()
            .map(|(id, power)| {
                let key = ed25519_consensus::SigningKey::from([*id; 32]);
                validator::Info::new(
                    tendermint::PublicKey::from_raw_ed25519(&key.verification_key().to_bytes())
                        .unwrap(),
                    (*power).try_into().unwrap(),
                )
            })
            .collect();
        checked_validator_set(&ValidatorsResult { validators }).unwrap()
    }

    fn signed_test_header(set: &validator::Set, signers: &[u8]) -> (CommitResult, i64) {
        signed_test_header_committing(set, signers, None)
    }

    /// The main fixture's header signed by `signers` of `set`, committing
    /// `app_hash` when given, with the fixture's time.
    pub(super) fn signed_test_header_committing(
        set: &validator::Set,
        signers: &[u8],
        app_hash: Option<&[u8]>,
    ) -> (CommitResult, i64) {
        use tendermint::{
            block::CommitSig,
            vote::{Type, Vote},
        };
        let (value, _, now) = fixture("main");
        let mut header: SignedHeader =
            serde_json::from_value(value["commit"]["result"]["signed_header"].clone()).unwrap();
        if let Some(app_hash) = app_hash {
            header.header.app_hash = tendermint::AppHash::try_from(app_hash.to_vec()).unwrap();
        }
        header.header.validators_hash = set.hash();
        header.commit.block_id.hash = header.header.hash();
        header.commit.signatures = set
            .validators
            .iter()
            .enumerate()
            .map(|(index, validator)| {
                let key = signers
                    .iter()
                    .map(|id| ed25519_consensus::SigningKey::from([*id; 32]))
                    .find(|key| {
                        tendermint::PublicKey::from_raw_ed25519(&key.verification_key().to_bytes())
                            .unwrap()
                            == validator.pub_key
                    });
                let Some(key) = key else {
                    return CommitSig::BlockIdFlagAbsent;
                };
                let vote = Vote {
                    vote_type: Type::Precommit,
                    height: header.commit.height,
                    round: header.commit.round,
                    block_id: Some(header.commit.block_id),
                    timestamp: Some(header.header.time),
                    validator_address: validator.address,
                    validator_index: index.try_into().unwrap(),
                    signature: None,
                    extension: vec![],
                    extension_signature: None,
                };
                let bytes = vote.into_signable_vec(header.header.chain_id.clone());
                CommitSig::BlockIdFlagCommit {
                    validator_address: validator.address,
                    timestamp: header.header.time,
                    signature: Some(
                        tendermint::Signature::try_from(key.sign(&bytes).to_bytes().to_vec())
                            .unwrap(),
                    ),
                }
            })
            .collect();
        (
            CommitResult {
                signed_header: header,
            },
            now,
        )
    }

    #[test]
    fn validator_changes_require_both_quorums() {
        let trusted = test_validators(&[(1, 1), (2, 1), (3, 1), (4, 1)]);
        for current in [
            test_validators(&[(1, 1), (2, 1), (3, 1), (4, 1)]),
            test_validators(&[(1, 1), (2, 1), (3, 1), (5, 1)]),
            test_validators(&[(1, 5), (2, 2), (3, 1), (5, 1)]),
        ] {
            let (commit, now) = signed_test_header(&current, &[1, 2, 3]);
            verify_header_with_trust(&commit, &current, "zvote-1", &trusted, now).unwrap();
            assert!(verify_header_with_trust(&commit, &current, "svote-1", &trusted, now).is_err());
        }
        // New validators alone, or inflated new powers for one old signer,
        // cannot establish a quorum under the original powers.
        for current in [
            test_validators(&[(5, 1), (6, 1), (7, 1)]),
            test_validators(&[(1, 100), (5, 1)]),
        ] {
            let (commit, now) = signed_test_header(&current, &[1, 5, 6, 7]);
            assert!(verify_header_with_trust(&commit, &current, "zvote-1", &trusted, now).is_err());
        }
        // Enough original power is insufficient without >2/3 current power.
        let current = test_validators(&[(1, 1), (2, 1), (3, 1), (5, 100)]);
        let (commit, now) = signed_test_header(&current, &[1, 2, 3]);
        assert!(verify_header_with_trust(&commit, &current, "zvote-1", &trusted, now).is_err());
        // Exactly 2/3 is rejected independently for each set.
        let old = test_validators(&[(1, 1), (2, 1), (3, 1)]);
        let current = test_validators(&[(1, 1), (2, 1)]);
        let (commit, now) = signed_test_header(&current, &[1, 2]);
        assert!(verify_header_with_trust(&commit, &current, "zvote-1", &old, now).is_err());
        let (commit, now) = signed_test_header(&old, &[1, 2]);
        assert!(verify_header_with_trust(&commit, &old, "zvote-1", &current, now).is_err());
    }

    #[test]
    fn rejects_forged_validator_addresses_duplicate_signers_and_signatures() {
        let trusted = test_validators(&[(1, 1), (2, 1), (3, 1)]);
        let mut forged = trusted.validators.clone();
        forged[0].address = test_validators(&[(5, 1)]).validators[0].address;
        assert!(checked_validator_set(&ValidatorsResult { validators: forged }).is_err());
        let mut duplicated = trusted.validators.clone();
        duplicated.push(duplicated[0].clone());
        assert!(checked_validator_set(&ValidatorsResult {
            validators: duplicated
        })
        .is_err());
        let (mut commit, now) = signed_test_header(&trusted, &[1, 2, 3]);
        commit.signed_header.commit.signatures[1] =
            commit.signed_header.commit.signatures[0].clone();
        assert!(verify_header_with_trust(&commit, &trusted, "zvote-1", &trusted, now).is_err());
        let (mut commit, now) = signed_test_header(&trusted, &[1, 2, 3]);
        if let tendermint::block::CommitSig::BlockIdFlagCommit { signature, .. } =
            &mut commit.signed_header.commit.signatures[0]
        {
            *signature = Some(tendermint::Signature::try_from(vec![0; 64]).unwrap());
        }
        assert!(verify_header_with_trust(&commit, &trusted, "zvote-1", &trusted, now).is_err());
    }

    #[test]
    fn empty_snapshot_requires_unchanged_local_candidates() {
        let empty = Candidates {
            confirmed: Vec::new(),
            keys: vec![],
            fingerprint: "empty".into(),
        };
        assert_eq!(
            verify_prepared_candidates(&empty, "empty", "main", "", 0).unwrap(),
            Vec::<bool>::new()
        );
        assert!(verify_prepared_candidates(&empty, "old", "main", "", 0).is_err());
        let populated = Candidates {
            confirmed: Vec::new(),
            keys: vec!["01".into()],
            fingerprint: "new".into(),
        };
        assert!(verify_prepared_candidates(&populated, "new", "main", "", 0).is_err());
        assert!(verify_prepared_candidates(&populated, "empty", "main", "", 0).is_err());
        assert!(verify_prepared_candidates(&empty, "empty", "main", "invalid", 0).is_err());
    }

    #[test]
    fn regtest_anchor_is_explicit_and_cannot_change_public_network_trust() {
        let (evidence, keys, now) = fixture("test");
        // Other tests may have set the process-wide anchor already.
        if REGTEST_TRUST.get().is_none() {
            assert!(verify(&keys, "regtest", &evidence.to_string(), now).is_err());
        }
        assert!(configure_regtest_trust("local".into(), "invalid".into()).is_err());
        configure_test_regtest_trust();
        assert_eq!(
            verify(&keys, "regtest", &evidence.to_string(), now).unwrap(),
            [true, false]
        );
        assert!(configure_regtest_trust(
            "different-chain".into(),
            trust_anchor("main").unwrap().validator_set_hash
        )
        .is_err());
        assert!(verify(&keys, "main", &evidence.to_string(), now).is_err());
        let (main, main_keys, main_now) = fixture("main");
        assert_eq!(
            verify(&main_keys, "main", &main.to_string(), main_now).unwrap(),
            [true, false]
        );
    }

    #[test]
    fn proof_specs_reject_other_hashes_before_calling_the_provider() {
        use ics23::{commitment_proof::Proof, CommitmentProof, HashOp};

        // Check each hash field in the real membership proofs and both
        // neighbors of absence proofs. Invalid operations must return false
        // before reaching an unsupported host function, without panicking.
        let hashes = [
            HashOp::NoHash as i32,
            HashOp::Sha256 as i32,
            HashOp::Sha512 as i32,
            HashOp::Keccak256 as i32,
            HashOp::Ripemd160 as i32,
            HashOp::Bitcoin as i32,
            HashOp::Sha512256 as i32,
            HashOp::Blake2b512 as i32,
            HashOp::Blake2s256 as i32,
            HashOp::Blake3 as i32,
            -1,
            i32::MAX,
        ];
        for network in ["main", "test"] {
            let (evidence, _, _) = fixture(network);
            for query in evidence["queries"].as_array().unwrap() {
                let ops = query["result"]["response"]["proofOps"]["ops"]
                    .as_array()
                    .unwrap();
                for (index, op) in ops.iter().enumerate() {
                    let commitment = proof(op["data"].as_str().unwrap()).unwrap();
                    let spec = if index == 0 {
                        ics23::iavl_spec()
                    } else {
                        ics23::tendermint_spec()
                    };
                    let witnesses: Vec<_> = match commitment.proof.as_ref().unwrap() {
                        Proof::Exist(witness) => vec![witness],
                        Proof::Nonexist(absence) => {
                            absence.left.iter().chain(&absence.right).collect()
                        }
                        _ => panic!("unexpected fixture proof format"),
                    };
                    for witness in witnesses {
                        let root =
                            ics23::calculate_existence_root::<VoteStoreHashes>(witness).unwrap();
                        for hash in hashes {
                            for field in 0..3 + witness.path.len() {
                                let mut changed = witness.clone();
                                let leaf = changed.leaf.as_mut().unwrap();
                                let operation = match field {
                                    0 => &mut leaf.hash,
                                    1 => &mut leaf.prehash_key,
                                    2 => &mut leaf.prehash_value,
                                    _ => &mut changed.path[field - 3].hash,
                                };
                                if *operation == hash {
                                    continue;
                                }
                                *operation = hash;
                                let changed = CommitmentProof {
                                    proof: Some(Proof::Exist(changed)),
                                };
                                assert!(!ics23::verify_membership::<VoteStoreHashes>(
                                    &changed,
                                    &spec,
                                    &root,
                                    &witness.key,
                                    &witness.value,
                                ));
                            }
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn verifies_real_membership_and_absence_on_both_chains() {
        for network in ["main", "test"] {
            let (v, k, now) = fixture(network);
            assert_eq!(
                verify(&k, network, &v.to_string(), now).unwrap(),
                [true, false]
            );
        }
    }
    #[test]
    fn rejects_wrong_network_key_height_stale_and_modified_proofs() {
        let (v, k, now) = fixture("main");
        assert!(verify(&k, "test", &v.to_string(), now).is_err());
        assert!(verify(&k, "main", &v.to_string(), now + 601).is_err());
        assert!(verify(&k, "main", &v.to_string(), now - 61).is_err());
        let mut keys = k.clone();
        keys.reverse();
        assert!(verify(&keys, "main", &v.to_string(), now).is_err());
        for path in ["value", "height"] {
            let mut corrupt = v.clone();
            corrupt["queries"][0]["result"]["response"][path] = serde_json::json!("0");
            assert!(verify(&k, "main", &corrupt.to_string(), now).is_err());
        }
        let mut corrupt = v.clone();
        corrupt["queries"][0]["result"]["response"]["proofOps"]["ops"][0]["data"] =
            serde_json::json!("AA==");
        assert!(verify(&k, "main", &corrupt.to_string(), now).is_err());
        let mut corrupt = v.clone();
        corrupt["commit"]["result"]["signed_header"]["header"]["app_hash"] =
            serde_json::json!("00".repeat(32));
        assert!(verify(&k, "main", &corrupt.to_string(), now).is_err());
        let mut corrupt = v.clone();
        corrupt["validators"]["result"]["validators"][0]["voting_power"] = serde_json::json!("1");
        assert!(verify(&k, "main", &corrupt.to_string(), now).is_err());
        let mut corrupt = v.clone();
        let signer = corrupt["commit"]["result"]["signed_header"]["commit"]["signatures"]
            .as_array_mut()
            .unwrap()
            .iter_mut()
            .find(|signature| signature["block_id_flag"] == 2)
            .unwrap();
        signer["signature"] = serde_json::json!(B64.encode([0; 64]));
        assert!(verify(&k, "main", &corrupt.to_string(), now).is_err());
    }
    #[test]
    fn confirmed_local_bundles_match_note_identity_not_only_position() {
        use super::super::test_support::{
            test_api_round_params, test_note_info, TEST_ACCOUNT_UUID,
        };
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let params = test_api_round_params();
        let note = test_note_info(1);
        let db = super::super::db::open_voting_db(path, TEST_ACCOUNT_UUID).unwrap();
        db.ensure_round(zcash_voting::Network::Mainnet, &params, None)
            .unwrap();
        db.ensure_bundles_with_skipped_suffix_with_policy(
            &params.vote_round_id,
            &[note.clone()],
            zcash_voting::recoverable_bundle_policy_v1(),
        )
        .unwrap();
        let keys = vec!["governance-key".to_string()];
        assert!(confirmed_keys(
            path,
            TEST_ACCOUNT_UUID,
            &params.vote_round_id,
            &[note.clone()],
            &keys
        )
        .unwrap()
        .is_empty());
        // The SDK made `store_van_position` crate-private; the lifecycle owns
        // it now. This fixture still needs a confirmed VAN position, so it
        // writes the row the SDK would have written.
        db.conn()
            .execute(
                "UPDATE bundles SET van_leaf_position = ?1 WHERE round_id = ?2 \
                 AND wallet_id = ?3 AND bundle_index = ?4",
                rusqlite::params![1i64, &params.vote_round_id, db.wallet_id(), 0i64],
            )
            .unwrap();
        assert_eq!(
            confirmed_keys(
                path,
                TEST_ACCOUNT_UUID,
                &params.vote_round_id,
                &[note.clone()],
                &keys
            )
            .unwrap(),
            keys
        );
        let mut replacement = note;
        replacement.nullifier[0] ^= 1;
        assert!(confirmed_keys(
            path,
            TEST_ACCOUNT_UUID,
            &params.vote_round_id,
            &[replacement],
            &keys
        )
        .unwrap()
        .is_empty());
    }

    #[test]
    fn exclusions_persist_and_never_rewrite_an_existing_bundle_plan() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let account = super::super::test_support::TEST_ACCOUNT_UUID;
        let params = super::super::test_support::test_api_round_params();
        let first = super::super::test_support::test_note_info(1);
        let second = super::super::test_support::test_note_info(2);
        let excluded = vec![hex::encode(&first.nullifier)];
        assert!(!save_exclusions(path, account, &params.vote_round_id, 100, &excluded).unwrap());
        let db = super::super::db::open_voting_db(path, account).unwrap();
        db.ensure_round(zcash_voting::Network::Mainnet, &params, None)
            .unwrap();
        let remaining = filter_notes(
            &db,
            &params.vote_round_id,
            100,
            &[first.clone(), second.clone()],
        )
        .unwrap();
        assert_eq!(remaining.len(), 1);
        db.ensure_bundles_with_skipped_suffix_with_policy(
            &params.vote_round_id,
            &remaining,
            zcash_voting::recoverable_bundle_policy_v1(),
        )
        .unwrap();
        assert!(save_exclusions(
            path,
            account,
            &params.vote_round_id,
            100,
            &[hex::encode(&second.nullifier)]
        )
        .unwrap());
        let reopened = super::super::db::open_voting_db(path, account).unwrap();
        let unchanged = filter_notes(
            &reopened,
            &params.vote_round_id,
            100,
            &[first, second.clone()],
        )
        .unwrap();
        assert_eq!(unchanged[0].nullifier, second.nullifier);
    }

    #[test]
    fn filtering_is_scoped_and_account_cleanup_preserves_others() {
        let db = zcash_voting::storage::VotingDb::open_in_memory().unwrap();
        db.set_wallet_id("test-wallet");
        let wallet = db.wallet_id();
        db.conn().execute_batch(TABLE).unwrap();
        let first = super::super::test_support::test_note_info(1);
        let second = super::super::test_support::test_note_info(2);
        db.conn()
            .execute(
                "INSERT INTO vizor_voting_participation VALUES (?1,'round',100,?2)",
                rusqlite::params![
                    wallet,
                    serde_json::to_string(&vec![hex::encode(&first.nullifier)]).unwrap()
                ],
            )
            .unwrap();
        db.conn()
            .execute(
                "INSERT INTO vizor_voting_participation VALUES ('other','round',100,'[]')",
                [],
            )
            .unwrap();
        let notes = vec![first, second.clone()];
        assert_eq!(filter_notes(&db, "round", 100, &notes).unwrap().len(), 1);
        assert_eq!(filter_notes(&db, "round", 101, &notes).unwrap().len(), 2);
        assert_eq!(
            filter_notes(&db, "different", 100, &notes).unwrap().len(),
            2
        );
        clear_account(&db).unwrap();
        assert_eq!(filter_notes(&db, "round", 100, &notes).unwrap().len(), 2);
        let count: i64 = db
            .conn()
            .query_row("SELECT COUNT(*) FROM vizor_voting_participation", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(count, 1);
    }
}

#[cfg(test)]
mod registry_tests;
