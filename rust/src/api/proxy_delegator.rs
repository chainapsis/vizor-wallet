//! The delegator's calls of zcash_voting's proxy client API for Dart
//! (contracts-v1 §15.1), reached only behind
//! `VIZOR_PROXY_DELEGATION_ENABLED`.
//!
//! zcash_voting decides everything: these calls open the account's voting
//! sidecar, hand over the bytes Dart fetched and return zcash_voting's
//! `wire` types. Every call fails with zcash_voting's
//! [`ProxyDelegationError`].

use std::path::Path;
use std::sync::Arc;

use zcash_voting::config::WalletCapabilities;
use zcash_voting::proxy::{self, DelegateBallotList, ProxyAvailabilityInputs};
use zcash_voting::storage::VotingDb;
use zcash_voting::wire::{
    DelegateCheck, GovNullifierProof, ProxyAllocationPreview, ProxyAllocationRequest,
    ProxyAvailability, ProxyDelegationError, ProxyDelegationView, ProxyRoundPhase,
};
use zcash_voting::{ChainAdvancePolicy, RoundHostContext};

use crate::api::voting::ApiPendingShareRound;
use crate::wallet::voting::db;

/// Whether a delegator may preview and commit a new allocation in
/// `round_id` (`proxy::availability`, contracts-v1 §11.4).
///
/// The chain's answers are the bodies Dart fetched of `GET
/// /shielded-vote/v1/protocol-capabilities`, `GET
/// /shielded-vote/v1/round/{round_id}` and `GET
/// /shielded-vote/v1/proxy-delegation-params`, the last `None` when the
/// chain answered 404. `gov_nullifier_spent` is what the participation
/// reader proved about the account's governance nullifiers: `Some(false)`
/// when none is spent, `Some(true)` when one is, `None` when nothing could
/// be proven. The timing is as [`host`] takes it. The wallet capabilities
/// are zcash_voting's defaults, which offer proxy delegation only once its
/// `PROXY_DELEGATION_ENABLED` is set.
pub fn proxy_delegation_availability(
    db_path: String,
    account_uuid: String,
    round_id: String,
    protocol_capabilities: Vec<u8>,
    vote_round: Vec<u8>,
    proxy_delegation_params: Option<Vec<u8>>,
    gov_nullifier_spent: Option<bool>,
    now_seconds: u64,
    ceremony_start_seconds: Option<u64>,
    vote_end_time_seconds: Option<u64>,
) -> Result<ProxyAvailability, ProxyDelegationError> {
    let db = open(&db_path, &account_uuid)?;
    let capabilities = WalletCapabilities::default();
    let inputs = ProxyAvailabilityInputs {
        wallet_capabilities: &capabilities,
        protocol_capabilities: &protocol_capabilities,
        vote_round: &vote_round,
        proxy_delegation_params: proxy_delegation_params.as_deref(),
        gov_nullifiers: match gov_nullifier_spent {
            Some(false) => GovNullifierProof::Unspent,
            Some(true) => GovNullifierProof::Spent,
            None => GovNullifierProof::Unavailable,
        },
    };
    let host = host(now_seconds, ceremony_start_seconds, vote_end_time_seconds);
    proxy::availability(&db, &round_id, &inputs, &host)
}

/// Plans `request` for the account's bundles without recording it
/// (`proxy::preview`). The timing is as [`host`] takes it.
pub fn preview_proxy_allocation(
    db_path: String,
    account_uuid: String,
    request: ProxyAllocationRequest,
    now_seconds: u64,
    ceremony_start_seconds: Option<u64>,
    vote_end_time_seconds: Option<u64>,
) -> Result<ProxyAllocationPreview, ProxyDelegationError> {
    let db = open(&db_path, &account_uuid)?;
    let host = host(now_seconds, ceremony_start_seconds, vote_end_time_seconds);
    proxy::preview(&db, &request, &host)
}

/// Records `request` as the round's one allocation (`proxy::commit`).
///
/// `confirmed` is the preview the delegator confirmed: a plan that no
/// longer splits the same fails with `PlanChanged`. `checks` are the
/// confirm-time pre-proving verdicts, one per choice in order, and only
/// `Ok` commits. `roster` is the round's proposal ids: a plan that keeps
/// ballots fails with `KeptShareUnanswered` unless the ballot intents
/// recorded for them answer every one. `hotkey_secret` is the round
/// hotkey's stored secret, which the slots derive from. The timing is as
/// [`host`] takes it.
pub fn commit_proxy_allocation(
    db_path: String,
    account_uuid: String,
    request: ProxyAllocationRequest,
    confirmed: ProxyAllocationPreview,
    checks: Vec<DelegateCheck>,
    now_seconds: u64,
    ceremony_start_seconds: Option<u64>,
    vote_end_time_seconds: Option<u64>,
    roster: Vec<u32>,
    hotkey_secret: Vec<u8>,
) -> Result<(), ProxyDelegationError> {
    let db = open(&db_path, &account_uuid)?;
    let host = host(now_seconds, ceremony_start_seconds, vote_end_time_seconds);
    proxy::commit(
        &db,
        &request,
        &confirmed,
        &checks,
        &host,
        &roster,
        &hotkey_secret,
    )
}

/// A committed allocation as the delegator's screens and the vote job read
/// it: zcash_voting's `proxy::status` with the share 0 and refusal flags of
/// `proxy::progress`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiProxyAllocation {
    /// One view per chosen delegate, in request order.
    pub delegations: Vec<ProxyDelegationView>,
    /// The ballots the wallet votes itself.
    pub kept_ballots: u64,
    /// Some landed DC's share 0 was planned with `submit_at = 0`, so the
    /// job completes only on its confirmed reveal.
    pub planned_immediate: bool,
    /// `planned_immediate`, and every such share 0's reveal is confirmed.
    pub immediate_reveal_confirmed: bool,
    /// The chain refused a sent batch's last attempt.
    pub refused_by_chain: bool,
}

/// The account's committed allocation in `round_id`, or `None` before it
/// commits one (`proxy::status` and `proxy::progress`). `ballots` is the
/// body of the round's whole delegate ballot list, in one answer
/// (contracts-v1 §15.1, Status), and `round_closed` says the round is
/// tallying or finalized.
pub fn proxy_allocation_status(
    db_path: String,
    account_uuid: String,
    round_id: String,
    ballots: Vec<u8>,
    round_closed: bool,
) -> Result<Option<ApiProxyAllocation>, ProxyDelegationError> {
    let ballots = DelegateBallotList::from_response(&round_id, &ballots)?;
    let db = open(&db_path, &account_uuid)?;
    let phase = phase(round_closed);
    let (Some(status), Some(progress)) = (
        proxy::status(&db, &round_id, &ballots, phase)?,
        proxy::progress(&db, &round_id, &ballots, phase)?,
    ) else {
        return Ok(None);
    };
    Ok(Some(ApiProxyAllocation {
        delegations: status.delegations,
        kept_ballots: status.kept_ballots,
        planned_immediate: progress.planned_immediate,
        immediate_reveal_confirmed: progress.immediate_reveal_confirmed,
        refused_by_chain: progress.refused_by_chain,
    }))
}

/// The rounds of `account_uuids` whose committed proxy allocation still
/// owes work, for the background restorer. That is a delegation not handed
/// off, or a share 0 planned at once whose reveal is not confirmed
/// (`proxy::progress` read as the delegation job reads it while a round
/// runs), or answers recorded for the kept share whose casts are not all
/// confirmed, including once every delegation is handed off. Whether each
/// round is still open is the caller's question. No row carries a session.
///
/// It only reads. A wallet without a voting sidecar has no such round, and
/// none is created.
pub fn list_pending_proxy_rounds(
    db_path: String,
    account_uuids: Vec<String>,
) -> Result<Vec<ApiPendingShareRound>, ProxyDelegationError> {
    if !VotingDb::wallet_sidecar_path(Path::new(&db_path)).exists() {
        return Ok(Vec::new());
    }
    let mut pending = Vec::new();
    for account_uuid in account_uuids.iter().filter(|uuid| !uuid.is_empty()) {
        let db = open(&db_path, account_uuid)?;
        for round in db.list_rounds()? {
            // Ballots change no stage, so an empty list serves.
            let ballots = DelegateBallotList::from_response(&round.round_id, b"{}")?;
            let Some(progress) =
                proxy::progress(&db, &round.round_id, &ballots, ProxyRoundPhase::Active)?
            else {
                continue;
            };
            if progress.owes_work() || owes_kept_casts(&db, &round.round_id)? {
                pending.push(ApiPendingShareRound {
                    account_uuid: account_uuid.clone(),
                    round_id: round.round_id,
                    session_json: None,
                });
            }
        }
    }
    Ok(pending)
}

/// Whether `round_id` has recorded answers whose casts are not all
/// confirmed: the round plan over the recorded proposals leaves no
/// proposal open yet has an undecided one.
fn owes_kept_casts(db: &VotingDb, round_id: &str) -> Result<bool, ProxyDelegationError> {
    let proposal_ids: Vec<u32> = db
        .ballot_intents(round_id)?
        .into_iter()
        .map(|(proposal_id, _)| proposal_id)
        .collect();
    if proposal_ids.is_empty() {
        return Ok(false);
    }
    let plan = zcash_voting::session::resume_plan(db, round_id, &proposal_ids)?;
    Ok(!plan.nothing_left_to_vote && plan.open_proposals.is_empty() && !plan.all_decided)
}

/// zcash_voting's round phase: closed once the round is tallying or
/// finalized.
fn phase(round_closed: bool) -> ProxyRoundPhase {
    if round_closed {
        ProxyRoundPhase::Closed
    } else {
        ProxyRoundPhase::Active
    }
}

/// The account's scoped voting sidecar.
fn open(db_path: &str, account_uuid: &str) -> Result<Arc<VotingDb>, ProxyDelegationError> {
    Ok(db::open_voting_db(db_path, account_uuid)?)
}

/// The round context the delegator calls read: only the timing, since none
/// of them runs a step. The timing is the device clock's `now_seconds` and
/// the round's ceremony start and vote end as ordinary votes read them, in
/// unix seconds. A wrong time can at most pick the other share layout or
/// show or hide the option: the chain refuses a batch for a round that is
/// not a proxy round without spending the VAN.
fn host(
    now_seconds: u64,
    ceremony_start_seconds: Option<u64>,
    vote_end_time_seconds: Option<u64>,
) -> RoundHostContext {
    RoundHostContext {
        configured_helper_urls: Vec::new(),
        now_seconds,
        ceremony_start_seconds,
        vote_end_time_seconds,
        vote_tree_node_urls: Vec::new(),
        delegation: None,
        chain_policy: ChainAdvancePolicy::default(),
        max_proof_concurrency: 1,
    }
}

#[cfg(test)]
mod tests;
