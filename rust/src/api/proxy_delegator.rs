//! The delegator's calls of zcash_voting's proxy client API for Dart
//! (contracts-v1 §15.1), reached only in a round created with proxy
//! delegation.
//!
//! zcash_voting decides everything: these calls hand over the bytes Dart
//! fetched and return zcash_voting's `wire` types. Every call fails with
//! zcash_voting's [`ProxyDelegationError`].
//!
//! Availability, preview and commit are [`VotingRoundSession`] methods:
//! they read the account's sidecar, the round, its roster and timing, and
//! for a commit the round hotkey, as the session binds them, at the wall
//! clock. The status read takes the round and the time from Dart. A wrong
//! time can at most pick the other share layout or show or hide the option:
//! the chain refuses a batch for a round that is not a proxy round without
//! spending the VAN.

use std::sync::Arc;

use zcash_voting::config::WalletCapabilities;
use zcash_voting::proxy::registry::ProvenRecord;
use zcash_voting::proxy::{self, DelegateBallotList, ProxyAvailabilityInputs};
use zcash_voting::session::Decision;
use zcash_voting::storage::VotingDb;
use zcash_voting::wire::{
    GovNullifierProof, ProxyAllocationOutcome, ProxyAllocationPreview, ProxyAllocationRequest,
    ProxyAvailability, ProxyDelegationError, ProxyDelegationErrorKind, ProxyDelegationView,
    ProxyRoundPhase,
};
use zcash_voting::RoundHostContext;

use crate::api::proxy_registry::proven_records;
use crate::api::voting_session::{unix_now_seconds, ApiBallotIntent, VotingRoundSession};
use crate::api::wallet::network_name;
use crate::wallet::voting::{db, network::wallet_network};

impl VotingRoundSession {
    /// Whether the bound round offers proxy delegation to this wallet
    /// (`proxy::offered`): availability's checks that need no chain answer.
    /// While false, [`Self::proxy_availability`] answers `Unsupported`, so
    /// Dart fetches its chain answers only once this is true.
    pub async fn proxy_offered(&self) -> Result<bool, ProxyDelegationError> {
        proxy::offered(
            &WalletCapabilities::default(),
            self.proxy_round()?,
            &self.inputs.round_params.vote_round_id,
        )
    }

    /// Whether the account may preview and commit a new allocation in the
    /// bound round (`proxy::availability`, contracts-v1 §11.4).
    ///
    /// The chain's answers are the bodies Dart fetched of `GET
    /// /shielded-vote/v1/protocol-capabilities` and `GET
    /// /shielded-vote/v1/proxy-delegation-params`, the last `None` when the
    /// chain answered 404. The round is the one the session binds.
    /// `gov_nullifier_spent` is what the participation reader proved about
    /// the account's governance nullifiers: `Some(false)` when none is spent,
    /// `Some(true)` when one is, `None` when nothing could be proven. The
    /// wallet capabilities are zcash_voting's defaults.
    pub async fn proxy_availability(
        &self,
        protocol_capabilities: Vec<u8>,
        proxy_delegation_params: Option<Vec<u8>>,
        gov_nullifier_spent: Option<bool>,
    ) -> Result<ProxyAvailability, ProxyDelegationError> {
        let capabilities = WalletCapabilities::default();
        let inputs = ProxyAvailabilityInputs {
            wallet_capabilities: &capabilities,
            protocol_capabilities: &protocol_capabilities,
            vote_round: self.proxy_round()?,
            proxy_delegation_params: proxy_delegation_params.as_deref(),
            gov_nullifiers: match gov_nullifier_spent {
                Some(false) => GovNullifierProof::Unspent,
                Some(true) => GovNullifierProof::Spent,
                None => GovNullifierProof::Unavailable,
            },
        };
        proxy::availability(
            &self.executor.database(),
            &self.inputs.round_params.vote_round_id,
            &inputs,
            &self.proxy_host(),
        )
    }

    /// Plans `request` for the account's bundles without recording it
    /// (`proxy::preview`).
    pub async fn proxy_preview(
        &self,
        request: ProxyAllocationRequest,
    ) -> Result<ProxyAllocationPreview, ProxyDelegationError> {
        proxy::preview(&self.executor.database(), &request, &self.proxy_host())
    }

    /// Records `request` as the round's one allocation (`proxy::commit`),
    /// with the bound roster and round hotkey, which the slots derive from.
    ///
    /// `confirmed` is the preview the delegator confirmed: a plan that no
    /// longer splits the same fails with `PlanChanged`. `evidence` is the
    /// registry evidence of `request`'s pre-proving check at submit, verified
    /// again under the bound network's anchor at the wall clock, and the
    /// commit checks each choice against it: only `Ok` commits, and evidence
    /// that does not verify fails with `CannotVerify`. `kept_answers` are
    /// the kept share's answers, recorded only with the allocation and in its
    /// transaction: a plan that keeps ballots fails with
    /// `KeptShareUnanswered` unless every roster proposal then has an intent.
    /// Fails without a bound hotkey.
    pub async fn proxy_commit(
        &self,
        request: ProxyAllocationRequest,
        confirmed: ProxyAllocationPreview,
        evidence: String,
        kept_answers: Vec<ApiBallotIntent>,
    ) -> Result<(), ProxyDelegationError> {
        let proven = proven_records(
            network_name(wallet_network(self.inputs.network)),
            &request,
            &evidence,
            unix_now_seconds(0) as i64,
        )?;
        self.commit_proven(request, confirmed, &proven, kept_answers)
    }

    /// [`Self::proxy_commit`] once its evidence gave `proven`.
    fn commit_proven(
        &self,
        request: ProxyAllocationRequest,
        confirmed: ProxyAllocationPreview,
        proven: &[ProvenRecord],
        kept_answers: Vec<ApiBallotIntent>,
    ) -> Result<(), ProxyDelegationError> {
        let hotkey_secret = self
            .hotkey_secret
            .as_deref()
            .ok_or_else(|| other("the session binds no round hotkey"))?;
        let roster = &self.binding.proposals;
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
        proxy::commit(
            &self.executor.database(),
            &request,
            &confirmed,
            proven,
            &self.proxy_host(),
            &roster,
            &kept_answers,
            hotkey_secret,
        )
    }

    /// The bound round's JSON, the `round` object of `GET /round/{id}`.
    fn proxy_round(&self) -> Result<&[u8], ProxyDelegationError> {
        self.inputs
            .session_json
            .as_deref()
            .map(str::as_bytes)
            .ok_or_else(|| other("the session binds no round JSON"))
    }

    /// The bound round's timing at the wall clock, as the proxy calls take
    /// it.
    fn proxy_host(&self) -> RoundHostContext {
        RoundHostContext::timing_only(
            unix_now_seconds(0),
            self.binding.ceremony_start_seconds,
            self.binding.vote_end_time_seconds,
        )
    }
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
    let Some(status) = proxy::status(&db, &round_id, ballots.as_ref(), phase(round_closed))? else {
        return Ok(None);
    };
    let outcome = status.outcome(now_seconds, vote_end_time_seconds.unwrap_or(u64::MAX));
    Ok(Some(ApiProxyAllocation {
        delegations: status.delegations,
        kept_ballots: status.kept_ballots,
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

#[cfg(test)]
mod tests;
