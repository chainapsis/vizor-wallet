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
    ProxyAllocationStatus, ProxyAvailability, ProxyDelegationError, ProxyDelegationProgress,
    ProxyRoundPhase,
};
use zcash_voting::{ChainAdvancePolicy, RoundHostContext};

use crate::wallet::voting::db;

/// The round's timing as ordinary votes read it and the device clock. A
/// wrong time can at most pick the other share layout or show or hide the
/// option: the chain refuses a batch for a round that is not a proxy round
/// without spending the VAN.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ApiProxyRoundTiming {
    /// Unix seconds now.
    pub now_seconds: u64,
    /// The round's ceremony start, if known.
    pub ceremony_start_seconds: Option<u64>,
    /// The round's vote end, if known.
    pub vote_end_time_seconds: Option<u64>,
}

/// The vote chain's answers availability reads, as the bytes Dart fetched.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiProxyChainAnswers {
    /// The body of `GET /shielded-vote/v1/protocol-capabilities`.
    pub protocol_capabilities: Vec<u8>,
    /// The body of `GET /shielded-vote/v1/round/{round_id}`.
    pub vote_round: Vec<u8>,
    /// The body of `GET /shielded-vote/v1/proxy-delegation-params`, or
    /// `None` when the chain answered 404.
    pub proxy_delegation_params: Option<Vec<u8>>,
}

/// Whether a delegator may preview and commit a new allocation in
/// `round_id` (`proxy::availability`, contracts-v1 §11.4).
///
/// The wallet capabilities are zcash_voting's defaults, which offer proxy
/// delegation only once its `PROXY_DELEGATION_ENABLED` is set.
pub fn proxy_delegation_availability(
    db_path: String,
    account_uuid: String,
    round_id: String,
    chain: ApiProxyChainAnswers,
    gov_nullifiers: GovNullifierProof,
    timing: ApiProxyRoundTiming,
) -> Result<ProxyAvailability, ProxyDelegationError> {
    let db = open(&db_path, &account_uuid)?;
    let capabilities = WalletCapabilities::default();
    let inputs = ProxyAvailabilityInputs {
        wallet_capabilities: &capabilities,
        protocol_capabilities: &chain.protocol_capabilities,
        vote_round: &chain.vote_round,
        proxy_delegation_params: chain.proxy_delegation_params.as_deref(),
        gov_nullifiers,
    };
    proxy::availability(&db, &round_id, &inputs, &host(timing))
}

/// Plans `request` for the account's bundles without recording it
/// (`proxy::preview`).
pub fn preview_proxy_allocation(
    db_path: String,
    account_uuid: String,
    request: ProxyAllocationRequest,
    timing: ApiProxyRoundTiming,
) -> Result<ProxyAllocationPreview, ProxyDelegationError> {
    let db = open(&db_path, &account_uuid)?;
    proxy::preview(&db, &request, &host(timing))
}

/// Records `request` as the round's one allocation (`proxy::commit`).
///
/// `confirmed` is the preview the delegator confirmed: a plan that no
/// longer splits the same fails with `PlanChanged`. `checks` are the
/// confirm-time pre-proving verdicts, one per choice in order, and only
/// `Ok` commits. `roster` is the round's proposal ids: a plan that keeps
/// ballots fails with `KeptShareUnanswered` unless the ballot intents
/// recorded for them answer every one. `hotkey_secret` is the round
/// hotkey's stored secret, which the slots derive from.
pub fn commit_proxy_allocation(
    db_path: String,
    account_uuid: String,
    request: ProxyAllocationRequest,
    confirmed: ProxyAllocationPreview,
    checks: Vec<DelegateCheck>,
    timing: ApiProxyRoundTiming,
    roster: Vec<u32>,
    hotkey_secret: Vec<u8>,
) -> Result<(), ProxyDelegationError> {
    let db = open(&db_path, &account_uuid)?;
    proxy::commit(
        &db,
        &request,
        &confirmed,
        &checks,
        &host(timing),
        &roster,
        &hotkey_secret,
    )
}

/// The account's committed allocation in `round_id` as the delegator sees
/// it, or `None` before it commits one (`proxy::status`). `ballots` is the
/// body of the round's whole delegate ballot list
/// (`proxy::delegate_ballots_path`).
pub fn proxy_allocation_status(
    db_path: String,
    account_uuid: String,
    round_id: String,
    ballots: Vec<u8>,
    phase: ProxyRoundPhase,
) -> Result<Option<ProxyAllocationStatus>, ProxyDelegationError> {
    let ballots = DelegateBallotList::from_response(&round_id, &ballots)?;
    let db = open(&db_path, &account_uuid)?;
    proxy::status(&db, &round_id, &ballots, phase)
}

/// The delegation job's view of the account's committed allocation in
/// `round_id`, or `None` before it commits one (`proxy::progress`). Takes
/// what [`proxy_allocation_status`] takes.
pub fn proxy_delegation_progress(
    db_path: String,
    account_uuid: String,
    round_id: String,
    ballots: Vec<u8>,
    phase: ProxyRoundPhase,
) -> Result<Option<ProxyDelegationProgress>, ProxyDelegationError> {
    let ballots = DelegateBallotList::from_response(&round_id, &ballots)?;
    let db = open(&db_path, &account_uuid)?;
    proxy::progress(&db, &round_id, &ballots, phase)
}

/// One round whose committed proxy allocation still owes work.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiPendingProxyRound {
    /// The account whose sidecar scope holds the allocation.
    pub account_uuid: String,
    /// The round id, lowercase hex.
    pub round_id: String,
}

/// The rounds of `account_uuids` whose committed proxy allocation still
/// owes work, for the background restorer. That is a delegation not handed
/// off, or a share 0 planned at once whose reveal is not confirmed
/// (`proxy::progress` read as the delegation job reads it while a round
/// runs), or answers recorded for the kept share whose casts are not all
/// confirmed, including once every delegation is handed off. Whether each
/// round is still open is the caller's question.
///
/// It only reads. A wallet without a voting sidecar has no such round, and
/// none is created.
pub fn list_pending_proxy_rounds(
    db_path: String,
    account_uuids: Vec<String>,
) -> Result<Vec<ApiPendingProxyRound>, ProxyDelegationError> {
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
                pending.push(ApiPendingProxyRound {
                    account_uuid: account_uuid.clone(),
                    round_id: round.round_id,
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

/// The account's scoped voting sidecar.
fn open(db_path: &str, account_uuid: &str) -> Result<Arc<VotingDb>, ProxyDelegationError> {
    Ok(db::open_voting_db(db_path, account_uuid)?)
}

/// The round context the delegator calls read: only the timing, since none
/// of them runs a step.
fn host(timing: ApiProxyRoundTiming) -> RoundHostContext {
    RoundHostContext {
        configured_helper_urls: Vec::new(),
        now_seconds: timing.now_seconds,
        ceremony_start_seconds: timing.ceremony_start_seconds,
        vote_end_time_seconds: timing.vote_end_time_seconds,
        vote_tree_node_urls: Vec::new(),
        delegation: None,
        chain_policy: ChainAdvancePolicy::default(),
        max_proof_concurrency: 1,
    }
}

#[cfg(test)]
mod tests;
