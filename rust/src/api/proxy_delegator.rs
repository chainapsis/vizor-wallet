//! The delegator's calls of zcash_voting's proxy client API for Dart
//! (contracts-v1 §15.1), reached only behind
//! `VIZOR_PROXY_DELEGATION_ENABLED`.
//!
//! zcash_voting decides everything: these calls open the account's voting
//! sidecar, hand over the bytes Dart fetched and return zcash_voting's
//! `wire` types. Every call fails with zcash_voting's
//! [`ProxyDelegationError`].

use std::sync::Arc;

use zcash_voting::config::WalletCapabilities;
use zcash_voting::proxy::{self, DelegateBallotList, ProxyAvailabilityInputs};
use zcash_voting::session::Decision;
use zcash_voting::storage::VotingDb;
use zcash_voting::wire::{
    DelegateCheck, GovNullifierProof, ProxyAllocationOutcome, ProxyAllocationPreview,
    ProxyAllocationRequest, ProxyAvailability, ProxyDelegationError, ProxyDelegationErrorKind,
    ProxyDelegationView, ProxyRoundPhase,
};
use zcash_voting::{ChainAdvancePolicy, RoundHostContext};

use crate::api::voting_session::{ApiBallotIntent, ApiProposalRosterEntry};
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
/// `Ok` commits. `roster` is the round's proposals with their option counts.
/// `kept_answers` are the kept share's answers, recorded only with the
/// allocation and in its transaction: a plan that keeps ballots fails with
/// `KeptShareUnanswered` unless every roster proposal then has an intent.
/// `hotkey_secret` is the round hotkey's stored secret, which the slots
/// derive from. The timing is as [`host`] takes it.
pub fn commit_proxy_allocation(
    db_path: String,
    account_uuid: String,
    request: ProxyAllocationRequest,
    confirmed: ProxyAllocationPreview,
    checks: Vec<DelegateCheck>,
    now_seconds: u64,
    ceremony_start_seconds: Option<u64>,
    vote_end_time_seconds: Option<u64>,
    roster: Vec<ApiProposalRosterEntry>,
    kept_answers: Vec<ApiBallotIntent>,
    hotkey_secret: Vec<u8>,
) -> Result<(), ProxyDelegationError> {
    let kept_answers = kept_answers
        .iter()
        .map(|answer| {
            let num_options = roster
                .iter()
                .find(|entry| entry.proposal_id == answer.proposal_id)
                .ok_or_else(|| other("a kept answer names a proposal outside the roster"))?
                .num_options;
            let decision = match (answer.skipped, answer.choice) {
                (true, _) => Decision::Skipped,
                (false, Some(choice)) => Decision::Choice(choice),
                (false, None) => return Err(other("a kept answer needs a choice")),
            };
            Ok((answer.proposal_id, decision, num_options))
        })
        .collect::<Result<Vec<_>, _>>()?;
    let roster: Vec<u32> = roster.iter().map(|entry| entry.proposal_id).collect();
    let db = open(&db_path, &account_uuid)?;
    let host = host(now_seconds, ceremony_start_seconds, vote_end_time_seconds);
    proxy::commit(
        &db,
        &request,
        &confirmed,
        &checks,
        &host,
        &roster,
        &kept_answers,
        &hotkey_secret,
    )
}

/// An input refusal described by `detail`.
fn other(detail: &str) -> ProxyDelegationError {
    ProxyDelegationError {
        kind: ProxyDelegationErrorKind::Other,
        detail: Some(detail.to_owned()),
    }
}

/// A committed allocation as the delegator's screens and the vote job read
/// it: zcash_voting's `proxy::status` with its outcome.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiProxyAllocation {
    /// One view per chosen delegate, in request order.
    pub delegations: Vec<ProxyDelegationView>,
    /// The ballots the wallet votes itself.
    pub kept_ballots: u64,
    /// Every landed DC's share sent at once has its reveal confirmed; true
    /// when none was sent at once.
    pub immediate_reveals_confirmed: bool,
    /// What the status means for the delegation job at the read's time.
    pub outcome: ProxyAllocationOutcome,
}

/// The account's committed allocation in `round_id`, or `None` before it
/// commits one (`proxy::status`), with its job outcome at `now_seconds`.
/// `ballots` is the body of the round's whole delegate ballot list, in one
/// answer (contracts-v1 §15.1, Status), or `None` for a read of local state
/// only, where no delegation carries a ballot. `round_closed` says the round
/// is tallying or finalized. Without `vote_end_time_seconds` the outcome is
/// never `Expired`.
pub fn proxy_allocation_status(
    db_path: String,
    account_uuid: String,
    round_id: String,
    ballots: Option<Vec<u8>>,
    round_closed: bool,
    now_seconds: u64,
    vote_end_time_seconds: Option<u64>,
) -> Result<Option<ApiProxyAllocation>, ProxyDelegationError> {
    let ballots = ballots
        .map(|body| DelegateBallotList::from_response(&round_id, &body))
        .transpose()?;
    let db = open(&db_path, &account_uuid)?;
    let Some(status) = proxy::status(&db, &round_id, ballots.as_ref(), phase(round_closed))?
    else {
        return Ok(None);
    };
    let outcome = status.outcome(now_seconds, vote_end_time_seconds.unwrap_or(u64::MAX));
    Ok(Some(ApiProxyAllocation {
        delegations: status.delegations,
        kept_ballots: status.kept_ballots,
        immediate_reveals_confirmed: status.immediate_reveals_confirmed,
        outcome,
    }))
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
