#[cfg(test)]
use std::sync::Arc;
use std::{panic, path::Path, time::Instant};

use crate::frb_generated::StreamSink;

#[cfg(test)]
use super::voting_helpers::bundle_policy;
use super::voting_helpers::delegation_static_inputs;
use crate::wallet::voting::network_clients::{self, routed_transport};
use crate::wallet::{
    keys,
    voting::{db, delegation, hotkey, network::voting_network, observability},
};
use zcash_voting::config;
use zcash_voting::wire::{
    ConfigSwitchKind, DynamicConfigAttempt, PirLayout, ResolveVotingConfigOptions,
    ResolvedVotingConfig, ResolvedVotingConfigSummary, VotingErrorView,
};
use zcash_voting::VotingError;

pub use zcash_voting::vote::{DraftVote, SignedVoteCommitments};

/// Supplies the disposable local chain anchor for regtest integration tests.
/// This does not change mainnet/testnet trust or verification rules.
pub fn configure_regtest_voting_participation(
    chain_id: String,
    validator_hash: String,
) -> Result<(), String> {
    crate::wallet::voting::participation::configure_regtest_trust(chain_id, validator_hash)
}

/// UFVK-only preparation for read-only participation discovery (also Keystone).
pub fn prepare_voting_participation(ctx: ApiVotingRoundContext) -> Result<String, String> {
    crate::wallet::voting::participation::prepare(
        &ctx.db_path,
        &ctx.account_uuid,
        &ctx.network,
        &ctx.round_params.vote_round_id,
        ctx.round_params.snapshot_height,
    )
}

/// Verify consensus/storage evidence and evaluate the remaining snapshot notes.
pub fn evaluate_voting_participation(
    ctx: ApiVotingRoundContext,
    fingerprint: String,
    evidence: String,
    now_seconds: i64,
) -> Result<String, String> {
    crate::wallet::voting::participation::evaluate(
        &ctx.db_path,
        &ctx.account_uuid,
        &ctx.network,
        &ctx.round_params.vote_round_id,
        ctx.round_params.snapshot_height,
        &fingerprint,
        &evidence,
        now_seconds,
        ctx.max_real_notes_per_bundle,
    )
}

/// Selected PIR endpoint plus a diagnostic for every endpoint probed.
///
/// The full diagnostic set is part of the result, not debug output: the
/// delegation path builds its PIR failover list from the endpoints that
/// matched, and the status screen explains a failed resolution from the
/// heights the endpoints reported.
#[derive(Debug)]
pub struct ApiPirSnapshotResolution {
    /// `None` when every endpoint was probed and none matched the round.
    pub endpoint: Option<String>,
    pub diagnostics: Vec<zcash_voting::wire::PirSnapshotEndpointDiagnosticView>,
}

/// Probe every configured PIR endpoint and select one at the round's height.
///
/// Probing runs here rather than in Dart so the wallet has one PIR resolution
/// path instead of a probe on one side of the bridge and the selection policy
/// on the other. Traffic uses the routed transport, so the probe follows the
/// same network route as the rest of the wallet's foreground voting traffic.
///
/// Returns `endpoint: None` when endpoints were probed but none served the
/// round's snapshot height; that is a normal, recoverable outcome the caller
/// reports from the diagnostics. An empty `endpoints` list is an error,
/// because it means the round is misconfigured rather than the fleet behind.
pub async fn resolve_pir_snapshot_endpoint(
    endpoints: Vec<String>,
    expected_snapshot_height: u64,
) -> Result<ApiPirSnapshotResolution, VotingErrorView> {
    if endpoints.is_empty() {
        return Err(view(VotingError::InvalidInput {
            message: "no PIR endpoints configured".to_string(),
        }));
    }

    let transport = routed_transport();
    let diagnostics = futures::future::join_all(endpoints.iter().map(|endpoint| {
        probe_pir_snapshot_endpoint(transport.as_ref(), endpoint, expected_snapshot_height)
    }))
    .await;

    if zcash_voting::pir_snapshot::matching_pir_snapshot_endpoints(
        &diagnostics,
        expected_snapshot_height,
    )
    .is_empty()
    {
        return Ok(ApiPirSnapshotResolution {
            endpoint: None,
            diagnostics: diagnostics.into_iter().map(Into::into).collect(),
        });
    }

    // The SDK keeps selection deterministic and leaves the randomness to its
    // caller, so the spread across equally-valid endpoints is chosen here.
    let match_index = u64::from_le_bytes(rand::random::<[u8; 8]>());
    let resolution = zcash_voting::pir_snapshot::select_pir_snapshot_endpoint(
        &diagnostics,
        expected_snapshot_height,
        match_index,
    )
    .map_err(view)?;
    Ok(ApiPirSnapshotResolution {
        endpoint: Some(resolution.endpoint),
        diagnostics: resolution.diagnostics.into_iter().map(Into::into).collect(),
    })
}

/// Probe one endpoint's `/root` and normalize the outcome into a diagnostic.
///
/// Retries once immediately on a failure another attempt could clear, matching
/// the probe policy this replaced. Every failure becomes a diagnostic rather
/// than an error: one unreachable endpoint must not fail a resolution another
/// endpoint can satisfy.
async fn probe_pir_snapshot_endpoint<T: zcash_voting::pir::Transport + ?Sized>(
    transport: &T,
    endpoint: &str,
    expected_snapshot_height: u64,
) -> zcash_voting::pir_snapshot::PirSnapshotEndpointDiagnostic {
    let url = pir_snapshot_root_url(endpoint);
    let mut attempt =
        pir_snapshot_probe_attempt(transport, &url, endpoint, expected_snapshot_height).await;
    if attempt.retryable {
        attempt =
            pir_snapshot_probe_attempt(transport, &url, endpoint, expected_snapshot_height).await;
    }
    attempt.diagnostic
}

struct PirSnapshotProbeAttempt {
    diagnostic: zcash_voting::pir_snapshot::PirSnapshotEndpointDiagnostic,
    retryable: bool,
}

async fn pir_snapshot_probe_attempt<T: zcash_voting::pir::Transport + ?Sized>(
    transport: &T,
    url: &str,
    endpoint: &str,
    expected_snapshot_height: u64,
) -> PirSnapshotProbeAttempt {
    use zcash_voting::pir_snapshot::PirSnapshotEndpointStatus as Status;

    // The transport's own deadline covers a PIR query, which is a much larger
    // request than this probe; hold the probe to the wallet's own budget so a
    // single dead endpoint cannot stall resolution behind it.
    let response = match tokio::time::timeout(PIR_SNAPSHOT_PROBE_TIMEOUT, transport.get(url)).await
    {
        Err(_) => {
            return PirSnapshotProbeAttempt {
                diagnostic: pir_snapshot_failure(
                    endpoint,
                    Status::TimeoutOrNetworkError,
                    None,
                    Some(format!(
                        "no response within {}s",
                        PIR_SNAPSHOT_PROBE_TIMEOUT.as_secs()
                    )),
                ),
                retryable: true,
            };
        }
        Ok(Err(error)) => {
            let failure = zcash_voting::PirHttpFailure::from_error_chain(&error);
            let http_status = failure.and_then(|failure| failure.http_status);
            let status = match failure.map(|failure| failure.phase) {
                Some(zcash_voting::PirHttpFailurePhase::Status) => Status::NonSuccessStatus,
                _ => Status::TimeoutOrNetworkError,
            };
            return PirSnapshotProbeAttempt {
                diagnostic: pir_snapshot_failure(
                    endpoint,
                    status,
                    http_status,
                    Some(format!("{error:#}")),
                ),
                retryable: failure.map(|failure| failure.retryable()).unwrap_or(true),
            };
        }
        Ok(Ok(response)) => response,
    };

    if response.status != 200 {
        return PirSnapshotProbeAttempt {
            diagnostic: pir_snapshot_failure(
                endpoint,
                Status::NonSuccessStatus,
                Some(response.status),
                Some(String::from_utf8_lossy(&response.body).into_owned()),
            ),
            retryable: matches!(response.status, 408 | 429 | 500..=599),
        };
    }

    let root = match serde_json::from_slice::<serde_json::Value>(&response.body) {
        Ok(serde_json::Value::Object(root)) => root,
        Ok(_) => {
            return PirSnapshotProbeAttempt {
                diagnostic: pir_snapshot_failure(
                    endpoint,
                    Status::MalformedJson,
                    None,
                    Some("root response is not a JSON object".to_string()),
                ),
                retryable: false,
            };
        }
        Err(error) => {
            return PirSnapshotProbeAttempt {
                diagnostic: pir_snapshot_failure(
                    endpoint,
                    Status::MalformedJson,
                    None,
                    Some(error.to_string()),
                ),
                retryable: false,
            };
        }
    };

    // An absent height is a different signal from a corrupt one: the endpoint
    // answered, it just does not publish a snapshot the round can use.
    let Some(height) = root.get("height") else {
        return PirSnapshotProbeAttempt {
            diagnostic: pir_snapshot_failure(
                endpoint,
                Status::MissingHeight,
                None,
                Some("root response did not include height".to_string()),
            ),
            retryable: false,
        };
    };

    match pir_snapshot_height_field(height) {
        Some(height) => PirSnapshotProbeAttempt {
            diagnostic: zcash_voting::pir_snapshot::classify_pir_snapshot_height(
                endpoint,
                expected_snapshot_height,
                Some(height),
            ),
            retryable: false,
        },
        None => PirSnapshotProbeAttempt {
            diagnostic: pir_snapshot_failure(
                endpoint,
                Status::MalformedJson,
                None,
                Some("root field \"height\" is not a valid u64 height".to_string()),
            ),
            retryable: false,
        },
    }
}

/// Deadline for one `/root` probe.
const PIR_SNAPSHOT_PROBE_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(10);

/// Reads `/root.height`, which endpoints publish as a number or as a decimal
/// string. Returns `None` for anything else, including a value out of u64
/// range.
fn pir_snapshot_height_field(value: &serde_json::Value) -> Option<u64> {
    match value {
        serde_json::Value::Number(number) => number.as_u64(),
        serde_json::Value::String(text) => {
            if text.is_empty() || !text.bytes().all(|byte| byte.is_ascii_digit()) {
                return None;
            }
            text.parse::<u64>().ok()
        }
        _ => None,
    }
}

/// Appends `root` to an endpoint URL, keeping any base path it already has.
///
/// Built structurally rather than by concatenation so an endpoint carrying a
/// query string still probes `<path>/root?<query>` instead of a URL with the
/// segment buried in the query.
fn pir_snapshot_root_url(endpoint: &str) -> String {
    let Ok(mut url) = url::Url::parse(endpoint) else {
        return format!("{}/root", endpoint.trim_end_matches('/'));
    };
    match url.path_segments_mut() {
        Ok(mut segments) => {
            segments.pop_if_empty().push("root");
        }
        // Not a hierarchical URL, so it has no path to extend.
        Err(_) => return format!("{}/root", endpoint.trim_end_matches('/')),
    }
    url.to_string()
}

fn pir_snapshot_failure(
    endpoint: &str,
    status: zcash_voting::pir_snapshot::PirSnapshotEndpointStatus,
    http_status_code: Option<u16>,
    message: Option<String>,
) -> zcash_voting::pir_snapshot::PirSnapshotEndpointDiagnostic {
    zcash_voting::pir_snapshot::PirSnapshotEndpointDiagnostic {
        endpoint: endpoint.to_string(),
        status,
        reported_height: None,
        http_status_code,
        message,
    }
}

/// Prefix for coarse cast-vote stage timings (`log show` subsystem `frb_user`).
const VOTING_VOTE_LOG: &str = "[VOTING_VOTE]";

/// Return the shared last-moment helper-share buffer, in Unix seconds.
#[flutter_rust_bridge::frb(sync)]
pub fn last_moment_buffer_seconds(
    ceremony_start_seconds: u64,
    vote_end_time_seconds: u64,
) -> Option<u64> {
    zcash_voting::share::policy::last_moment_buffer_seconds(
        ceremony_start_seconds,
        vote_end_time_seconds,
    )
}

/// Return true when `now_seconds` is inside the active round's last-moment window.
#[flutter_rust_bridge::frb(sync)]
pub fn is_last_moment(
    now_seconds: u64,
    ceremony_start_seconds: u64,
    vote_end_time_seconds: u64,
) -> bool {
    zcash_voting::share::policy::is_last_moment(
        now_seconds,
        ceremony_start_seconds,
        vote_end_time_seconds,
    )
}

// Fixed-width Keystone payload fields used by adapter regression tests.
/// Inclusive bounds the vote circuit enforces on an on-chain proposal id.
///
/// Exposed so hosts can check their own copy against the SDK rather than
/// discover a mismatch as a parse failure in front of a voter. Read from
/// `zcash_voting` directly, so bumping the pinned SDK moves this with it.
pub struct ApiProposalIdRange {
    pub min: u32,
    pub max: u32,
}

/// Returns the proposal id range the pinned SDK enforces.
pub fn voting_proposal_id_range() -> ApiProposalIdRange {
    ApiProposalIdRange {
        min: zcash_voting::MIN_PROPOSAL_ID,
        max: zcash_voting::MAX_PROPOSAL_ID,
    }
}

#[cfg(test)]
const KEYSTONE_SIG_LEN: usize = 64;
#[cfg(test)]
const KEYSTONE_SIGHASH_LEN: usize = 32;
#[cfg(test)]
const KEYSTONE_RK_LEN: usize = 32;

#[derive(Clone, Debug, PartialEq)]
/// Shared delegation/voting round context passed across the FRB boundary.
///
/// This bundles the reusable round and wallet scope required by delegation setup,
/// proving, and keystone request flows.
pub struct ApiVotingRoundContext {
    pub db_path: String,
    pub lightwalletd_url: String,
    pub network: String,
    pub round_params: zcash_voting::wire::VotingRoundParams,
    pub round_name: String,
    pub session_json: Option<String>,
    pub account_uuid: String,
    pub max_real_notes_per_bundle: Option<u32>,
    /// Authenticated PIR geometry expected from the selected endpoint.
    pub pir_layout: PirLayout,
}

#[derive(Clone, Debug, PartialEq, Eq)]
/// Read-only minimum voting eligibility status for one round/account.
pub struct ApiVotingEligibility {
    pub is_eligible: bool,
    pub distinct_note_count: u32,
    pub eligible_weight_zatoshi: u64,
    /// Raw note value the privacy trim withholds from this round, not its
    /// bundle-quantized voting weight. Zero when nothing was withheld.
    pub privacy_trim_dropped_value_zatoshi: u64,
}

/// FRB-facing bundle layout for [`setup_delegation_bundles`].
///
/// Keeps the SDK's flat privacy-trim totals on the existing layout boundary so
/// Dart can surface withheld voting power without mirroring a nested policy.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiBundleLayout {
    pub bundle_count: u32,
    pub eligible_weight: u64,
    pub dropped_count: u32,
    pub privacy_trim_dropped_bundles: u32,
    pub privacy_trim_dropped_notes: u32,
    pub privacy_trim_dropped_value_zatoshi: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
/// PIR cache result for one snapshot-precomputed delegation bundle.
pub struct ApiSnapshotBundlePirResult {
    pub cached_count: u32,
    pub fetched_count: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
/// Snapshot bundle plan and PIR warm-up result exposed to Dart.
pub struct ApiSnapshotBundlePrecomputeResult {
    pub bundle_count: u32,
    pub eligible_weight: u64,
    pub dropped_count: u32,
    pub privacy_trim_dropped_bundles: u32,
    pub privacy_trim_dropped_notes: u32,
    pub privacy_trim_dropped_value_zatoshi: u64,
    pub bundles: Vec<ApiSnapshotBundlePirResult>,
}

impl From<zcash_voting::precompute::SnapshotBundlePrecomputeReport>
    for ApiSnapshotBundlePrecomputeResult
{
    fn from(report: zcash_voting::precompute::SnapshotBundlePrecomputeReport) -> Self {
        let layout = report.layout;
        Self {
            bundle_count: layout.bundle_count,
            eligible_weight: layout.eligible_weight,
            dropped_count: layout.dropped_count,
            privacy_trim_dropped_bundles: layout.privacy_trim_dropped_bundles,
            privacy_trim_dropped_notes: layout.privacy_trim_dropped_notes,
            privacy_trim_dropped_value_zatoshi: layout.privacy_trim_dropped_value_zatoshi,
            bundles: report
                .bundles
                .into_iter()
                .map(|bundle| ApiSnapshotBundlePirResult {
                    cached_count: bundle.cached,
                    fetched_count: bundle.fetched,
                })
                .collect(),
        }
    }
}

impl From<zcash_voting::wire::BundleLayout> for ApiBundleLayout {
    fn from(layout: zcash_voting::wire::BundleLayout) -> Self {
        Self {
            bundle_count: layout.bundle_count,
            eligible_weight: layout.eligible_weight,
            dropped_count: layout.dropped_count,
            privacy_trim_dropped_bundles: layout.privacy_trim_dropped_bundles,
            privacy_trim_dropped_notes: layout.privacy_trim_dropped_notes,
            privacy_trim_dropped_value_zatoshi: layout.privacy_trim_dropped_value_zatoshi,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
/// One Keystone delegation signature tuple to persist atomically.
pub struct ApiKeystoneSignatureInput {
    pub bundle_index: u32,
    pub sig: Vec<u8>,
    pub sighash: Vec<u8>,
    pub rk: Vec<u8>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
/// Outcome of an idempotent Keystone signature batch write.
///
/// A tuple for a different signing context fails the whole batch with
/// `VotingError::KeystoneSignatureConflict`, which names the bundle.
pub struct ApiKeystoneSignatureBatchResult {
    pub inserted: u32,
    pub already_present: u32,
}

/// One account and round with durable unconfirmed helper shares.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiPendingShareRound {
    pub account_uuid: String,
    pub round_id: String,
    pub session_json: Option<String>,
}

/// Build round params from server metadata while binding trusted `ea_pk`.
///
/// Trust model for the per-round parameters:
///
/// - `ea_pk` (the encryption-authority key votes are encrypted to) is the only
///   field that cannot be independently re-derived by the wallet, so it is
///   always sourced from the authenticated dynamic config and never from the
///   vote server's round response. This call ignores any server-supplied
///   `ea_pk` and substitutes the authenticated value for `round_id`.
/// - `snapshot_height` and `nc_root` are accepted from the server here but are
///   re-verified downstream against the wallet's own lightwalletd-synced
///   Orchard commitment tree: `zcash_voting`'s witness generation
///   (`validate_cached_tree_state_for_round`) requires the synced frontier
///   height and root to match these exactly, so a wrong value fails closed
///   before any vote material is produced.
/// - `nullifier_imt_root` is accepted from the server here but is used
///   downstream as the expected root that PIR nullifier proofs are verified
///   against; a wrong root makes proof verification fail closed rather than
///   enabling a forged non-membership claim.
///
/// In other words, every server-supplied field other than `ea_pk` is
/// cross-checked against an independent source (lightwalletd or PIR proofs)
/// downstream, and `ea_pk` is pinned to authenticated config here. A
/// compromised or stale endpoint therefore cannot steer voting to the wrong
/// authority or roots without being rejected.
pub fn trusted_voting_round_params_from_config(
    resolved_config: zcash_voting::config::ResolvedVotingConfig,
    round_id: String,
    snapshot_height: u64,
    nc_root: Vec<u8>,
    nullifier_imt_root: Vec<u8>,
) -> Result<zcash_voting::wire::VotingRoundParams, VotingErrorView> {
    catch(|| {
        resolved_config
            .trusted_voting_round_params(round_id, snapshot_height, nc_root, nullifier_imt_root)
            .map_err(|error| invalid_input(error.to_string()))
    })
}

/// Generate opaque voting hotkey bytes for a local voting account.
///
/// Vizor v2 uses the same random app-owned hotkey model for software and
/// Keystone accounts. The app persists this random per-round hotkey in secure
/// storage and reuses it for delegation setup and vote commitment signing.
pub fn generate_voting_hotkey(network: String) -> Result<Vec<u8>, VotingErrorView> {
    catch(|| {
        // Voting hotkeys are app-owned random secrets, not wallet-seed-derived.
        let network = keys::parse_network(&network).map_err(invalid_input)?;
        zcash_voting::hotkey::generate_random_voting_hotkey(voting_network(network)).map(|hotkey| {
            // FRB returns owned bytes, so this copy cannot be zeroized by Rust
            // after Dart receives it.
            hotkey.stored_secret().to_vec()
        })
    })
}

/// Executes an API helper and converts Rust panics into typed errors.
///
/// Every FRB entry point returns `VotingErrorView` so Dart classifies failures
/// by kind; a panic crossing this boundary becomes an `Internal` error instead
/// of an unwind crossing FFI.
fn catch<T>(
    f: impl FnOnce() -> Result<T, VotingError> + panic::UnwindSafe,
) -> Result<T, VotingErrorView> {
    match panic::catch_unwind(f) {
        Ok(result) => result.map_err(VotingErrorView::from),
        Err(e) => Err(VotingErrorView::from(internal(super::panic_message(
            e.as_ref(),
        )))),
    }
}

fn invalid_input(message: impl Into<String>) -> VotingError {
    VotingError::InvalidInput {
        message: message.into(),
    }
}

fn internal(message: impl Into<String>) -> VotingError {
    VotingError::Internal {
        message: message.into(),
    }
}

/// Converts a typed error at the FRB boundary.
fn view(error: VotingError) -> VotingErrorView {
    VotingErrorView::from(error)
}

/// Round inputs for the SDK delegation pipeline, from the FRB round context.
pub(super) fn delegation_static_inputs_for(
    ctx: &ApiVotingRoundContext,
) -> Result<delegation::RoundInputs, VotingError> {
    round_inputs(ctx)
}

fn round_inputs(ctx: &ApiVotingRoundContext) -> Result<delegation::RoundInputs, VotingError> {
    let (network, bundle_policy) =
        delegation_static_inputs(&ctx.network, ctx.max_real_notes_per_bundle)?;
    Ok(delegation::RoundInputs {
        db_path: ctx.db_path.clone(),
        account_uuid: ctx.account_uuid.clone(),
        lightwalletd_url: ctx.lightwalletd_url.clone(),
        network,
        round_params: ctx.round_params.clone(),
        round_name: ctx.round_name.clone(),
        session_json: ctx.session_json.clone(),
        bundle_policy,
    })
}

/// Select notes and persist bundle rows for the delegation pipeline.
///
/// # Errors
///
/// Returns an error if bundle policy parsing, opening the sidecar DB, note
/// selection, or bundle setup fails.
pub async fn setup_delegation_bundles(
    ctx: ApiVotingRoundContext,
) -> Result<ApiBundleLayout, VotingErrorView> {
    delegation::setup_delegation_bundles(round_inputs(&ctx).map_err(view)?)
        .await
        .map(Into::into)
        .map_err(view)
}

/// Check whether the account has enough selected notes to vote in this round.
///
/// This selects notes at the round snapshot height and returns the smart-bundle
/// eligibility result without initializing round rows or persisting delegation
/// bundles.
///
/// # Errors
///
/// Returns an error if bundle policy parsing, opening the sidecar DB, note
/// selection, or eligibility calculation fails.
pub async fn check_voting_eligibility(
    ctx: ApiVotingRoundContext,
) -> Result<ApiVotingEligibility, VotingErrorView> {
    let report = delegation::check_voting_eligibility(round_inputs(&ctx).map_err(view)?)
        .await
        .map_err(view)?;
    let eligibility = report.eligibility;
    let distinct_note_count = u32::try_from(eligibility.distinct_note_count)
        .map_err(|_| view(internal("distinct note count does not fit in u32")))?;
    Ok(ApiVotingEligibility {
        is_eligible: eligibility.is_eligible(),
        distinct_note_count,
        eligible_weight_zatoshi: eligibility.eligible_weight,
        privacy_trim_dropped_value_zatoshi: report.privacy_trim_dropped_value_zatoshi,
    })
}

/// Persist the snapshot-stable bundle plan and warm all bundle PIR inputs.
///
/// This is the vote-screen warm-up path. It requires an initialized round and
/// snapshot-selected notes, but no voting hotkey or wallet seed. The normal
/// prove path remains the correctness fallback for missing witnesses or PIR
/// cache rows.
pub async fn precompute_snapshot_bundles(
    ctx: ApiVotingRoundContext,
    pir_server_url: String,
) -> Result<ApiSnapshotBundlePrecomputeResult, VotingErrorView> {
    let pir_layout = ctx.pir_layout;
    delegation::precompute_snapshot_bundles(
        round_inputs(&ctx).map_err(view)?,
        &pir_server_url,
        pir_layout,
    )
    .await
    .map(Into::into)
    .map_err(view)
}

/// Generate and persist ZKP1 for one software delegation bundle without signing.
///
/// This is the account-bound continuation of snapshot PIR precompute. It uses
/// the stored app hotkey to prepare the bundle and persists the proof, but it
/// never receives the wallet mnemonic and cannot sign or submit a delegation.
/// Repeated calls reuse an existing proved, submitted, or confirmed bundle and
/// return `false`; a newly generated proof returns `true`.
///
/// # Errors
///
/// Returns an error if round inputs, hotkey validation, bundle preparation, PIR
/// access, or ZKP1 generation fails.
pub fn precompute_delegation_proof(
    ctx: ApiVotingRoundContext,
    pir_server_urls: Vec<String>,
    stored_hotkey_secret: Vec<u8>,
    bundle_index: u32,
) -> impl std::future::Future<Output = Result<bool, VotingErrorView>> {
    // Protect the owned input now, before the returned future can be dropped.
    let stored_hotkey_secret = zeroize::Zeroizing::new(stored_hotkey_secret);
    async move {
        let inputs = round_inputs(&ctx).map_err(view)?;
        let voting_hotkey = hotkey::voting_hotkey_from_stored_secret(
            stored_hotkey_secret.as_slice(),
            inputs.network,
        )
        .map_err(view)?;
        drop(stored_hotkey_secret);
        delegation::precompute_delegation_proof(
            inputs,
            &pir_server_urls,
            ctx.pir_layout,
            voting_hotkey,
            bundle_index,
        )
        .await
        .map_err(view)
    }
}

/// Kick off process-lifetime Halo2 proving-key warm-up for voting proofs.
///
/// Safe to call repeatedly; only the first call starts work. Returns
/// immediately so Dart can overlap warm-up with PIR resolve / bundle setup.
#[flutter_rust_bridge::frb(sync)]
pub fn warm_voting_proving_caches() {
    delegation::start_proving_cache_warmup();
}

#[derive(Clone, Debug, PartialEq, Eq)]
/// FRB-facing outcome of the bundle-independent PIR proof cache warm-up.
pub struct ApiPirCacheWarmupResult {
    /// Eligible notes selected at the snapshot height.
    pub note_count: u32,
    /// Nullifiers that already had a cached proof under the served root.
    pub cached_count: u32,
    /// Proofs fetched from the PIR server during this warm-up.
    pub fetched_count: u32,
    /// IMT root the PIR server served, as 32 little-endian bytes. Compare with
    /// the round's `nullifier_imt_root` to detect a stale snapshot.
    pub served_root: Vec<u8>,
    /// Cache rows evicted by automatic recency prune. Always `0` on this
    /// crate pin: `precompute_pir_proofs` prunes internally and does not
    /// report a count.
    pub pruned_count: u32,
}

impl From<delegation::PirCacheWarmupOutcome> for ApiPirCacheWarmupResult {
    fn from(outcome: delegation::PirCacheWarmupOutcome) -> Self {
        Self {
            note_count: outcome.note_count,
            cached_count: outcome.cached_count,
            fetched_count: outcome.fetched_count,
            served_root: outcome.served_root,
            pruned_count: outcome.pruned_count,
        }
    }
}

/// Warm the bundle-independent PIR proof cache for one account and snapshot.
///
/// `keep_roots` is accepted for FRB compatibility; the SDK prunes cache rows
/// by age and does not take a keep list.
pub async fn warm_pir_proof_cache(
    db_path: String,
    account_uuid: String,
    network: String,
    lightwalletd_url: String,
    snapshot_height: u64,
    pir_server_url: String,
    pir_layout: PirLayout,
    _keep_roots: Vec<Vec<u8>>,
) -> Result<ApiPirCacheWarmupResult, VotingErrorView> {
    let wallet_network =
        keys::parse_network(&network).map_err(|message| view(invalid_input(message)))?;
    let network = voting_network(wallet_network);
    delegation::warm_pir_proof_cache(
        &db_path,
        &account_uuid,
        &lightwalletd_url,
        network,
        snapshot_height,
        &pir_server_url,
        pir_layout,
    )
    .await
    .map(ApiPirCacheWarmupResult::from)
    .map_err(view)
}

/// Build and redact voting PCZTs that Keystone can sign in one or more batches.
///
/// # Errors
///
/// Returns an error if bundle indexes are empty or duplicated, round input
/// resolution fails, or PCZT construction and redaction for any requested
/// bundle fails.
pub fn build_keystone_delegation_requests(
    ctx: ApiVotingRoundContext,
    stored_hotkey_secret: Vec<u8>,
    bundle_indices: Vec<u32>,
) -> impl std::future::Future<
    Output = Result<Vec<zcash_voting::wire::KeystoneSigningRequest>, VotingErrorView>,
> {
    // Protect the owned input now, before the returned future can be dropped.
    let stored_hotkey_secret = zeroize::Zeroizing::new(stored_hotkey_secret);
    async move {
        if bundle_indices.is_empty() {
            return Err(view(invalid_input(
                "Keystone delegation bundle indexes must not be empty",
            )));
        }
        let unique_bundle_count = bundle_indices
            .iter()
            .copied()
            .collect::<std::collections::HashSet<_>>()
            .len();
        if unique_bundle_count != bundle_indices.len() {
            return Err(view(invalid_input(
                "Keystone delegation bundle indexes must be unique",
            )));
        }
        let inputs = round_inputs(&ctx).map_err(view)?;
        let voting_hotkey = hotkey::voting_hotkey_from_stored_secret(
            stored_hotkey_secret.as_slice(),
            inputs.network,
        )
        .map_err(view)?;
        drop(stored_hotkey_secret);
        let pipeline = delegation::open_pipeline(&inputs, Some(voting_hotkey))
            .await
            .map_err(view)?;
        tokio::task::spawn_blocking(move || {
            bundle_indices
                .into_iter()
                .map(|bundle_index| pipeline.keystone_request(bundle_index))
                .collect::<Result<Vec<_>, _>>()
        })
        .await
        .map_err(|error| view(internal(format!("Keystone request task failed: {error}"))))?
        .map_err(view)
    }
}

/// Recover the exact pending Ledger delegation after account-verified device
/// rejection of Ironwood data. Only the returned replacement may be signed.
pub fn recover_rejected_ledger_delegation(
    ctx: ApiVotingRoundContext,
    stored_hotkey_secret: Vec<u8>,
    bundle_index: u32,
    rejected_sighash: Vec<u8>,
) -> impl std::future::Future<Output = Result<zcash_voting::wire::KeystoneSigningRequest, VotingErrorView>>
{
    // Protect the owned input now, before the returned future can be dropped.
    let stored_hotkey_secret = zeroize::Zeroizing::new(stored_hotkey_secret);
    async move {
        let hash: [u8; 32] = rejected_sighash
            .try_into()
            .map_err(|_| view(invalid_input("Expected a 32-byte Ledger signing hash")))?;
        let inputs = round_inputs(&ctx).map_err(view)?;
        let hotkey = hotkey::voting_hotkey_from_stored_secret(
            stored_hotkey_secret.as_slice(),
            inputs.network,
        )
        .map_err(view)?;
        drop(stored_hotkey_secret);
        let pipeline =
            delegation::open_pipeline_with_snapshot_error(&inputs, Some(hotkey), |error| {
                // The snapshot fetch precedes the SDK transaction that spends the retry.
                VotingErrorView {
                    retryable: true,
                    ..view(internal(error))
                }
            })
            .await?;
        tokio::task::spawn_blocking(move || {
            pipeline.recover_rejected_ledger_request(bundle_index, &hash)
        })
        .await
        .map_err(|error| view(internal(format!("Ledger recovery task failed: {error}"))))?
        .map_err(view)
    }
}

/// Atomically persist a batch of Keystone delegation signatures.
///
/// The SDK checks each tuple against the bundle's current sighash and
/// randomized key in the storage transaction, including idempotent retries.
/// Missing or replaced setup returns `KeystoneSignatureConflict`. Existing
/// matching tuples remain idempotent even when signature bytes differ, and any
/// validation or database error rolls back the complete batch.
pub fn store_keystone_signatures_batch(
    db_path: String,
    account_uuid: String,
    round_id: String,
    signatures: Vec<ApiKeystoneSignatureInput>,
) -> Result<ApiKeystoneSignatureBatchResult, VotingErrorView> {
    catch(|| {
        let db = db::open_voting_db(&db_path, &account_uuid)?;
        let signatures = signatures
            .into_iter()
            .map(|signature| zcash_voting::storage::KeystoneSignatureInput {
                bundle_index: signature.bundle_index,
                sig: signature.sig,
                sighash: signature.sighash,
                rk: signature.rk,
            })
            .collect::<Vec<_>>();
        let result = db.store_keystone_signatures_batch(&round_id, &signatures)?;
        Ok(ApiKeystoneSignatureBatchResult {
            inserted: result.inserted,
            already_present: result.already_present,
        })
    })
}

/// Load persisted Keystone signatures for one voting round.
///
/// # Errors
///
/// Returns an error if opening the voting DB fails or signature rows cannot be
/// loaded.
pub fn get_keystone_signatures(
    db_path: String,
    account_uuid: String,
    round_id: String,
) -> Result<Vec<zcash_voting::wire::KeystoneSignatureRecord>, VotingErrorView> {
    catch(|| {
        // Load all persisted Keystone signatures for this round.
        let db = db::open_voting_db(&db_path, &account_uuid)?;
        db.get_keystone_signatures(&round_id)
    })
}

/// Delete bundle rows at or above `keep_count` for partial-bundle recovery.
///
/// Returns the number of deleted rows.
pub fn delete_skipped_bundles(
    db_path: String,
    account_uuid: String,
    round_id: String,
    keep_count: u32,
) -> Result<u32, VotingErrorView> {
    catch(|| {
        // Delete skipped bundle rows and downcast deleted count for FRB.
        let db = db::open_voting_db(&db_path, &account_uuid)?;
        db.delete_skipped_bundles(&round_id, keep_count)
            .and_then(|deleted| {
                u32::try_from(deleted).map_err(|_| {
                    internal(format!(
                        "deleted bundle count {deleted} does not fit in u32"
                    ))
                })
            })
    })
}

/// Sync vote commitment tree state for a voting round.
///
/// Returns the latest synced tree height. The underlying tree client is cached
/// per `(db_path, account_uuid)` so later VAN witness calls can reuse the synced
/// in-memory tree state.
///
/// # Errors
///
/// Returns an error if opening the voting DB fails or tree sync against
/// `node_url` fails for `round_id`.
pub fn sync_vote_tree(
    db_path: String,
    account_uuid: String,
    round_id: String,
    node_url: String,
) -> Result<u32, VotingErrorView> {
    catch(|| {
        // Sync and cache vote tree state for this wallet/round.
        let started = Instant::now();
        let db = db::open_voting_db(&db_path, &account_uuid)?;
        let height = network_clients::sync_vote_tree(&db, &round_id, &node_url)?;
        log::info!(
            "{VOTING_VOTE_LOG} sync-tree complete round={round_id} height={height} elapsed={:.3}s",
            started.elapsed().as_secs_f64()
        );
        Ok(height)
    })
}

/// Clear process-local vote-tree sync state for a wallet or round.
///
/// Passing a non-empty round ID clears only that round's cached vote-tree sync
/// state by calling `zcash_voting::precompute::reset_vote_tree(db, round_id)`.
/// Passing `None` or an empty round ID performs account-wide vote-tree cleanup
/// with `zcash_voting::precompute::reset_vote_tree(db, "")`.
///
/// This does not clear unsigned delegation setup fields, delete durable recovery
/// rows, or abort in-flight proof/vote work already running on worker threads.
pub fn reset_vote_tree(
    db_path: String,
    account_uuid: String,
    round_id: Option<String>,
) -> Result<(), VotingErrorView> {
    catch(|| {
        let db = db::open_voting_db(&db_path, &account_uuid)?;

        let scoped_round_id = round_id
            .as_deref()
            .filter(|id| !id.is_empty())
            .unwrap_or("");
        let reset_scope = if scoped_round_id.is_empty() {
            "account"
        } else {
            "round"
        };
        zcash_voting::precompute::reset_vote_tree(&db, scoped_round_id)?;
        log::info!(
            "voting: reset vote-tree state \
             (account_uuid={}, scope={}, round_id={:?})",
            account_uuid,
            reset_scope,
            round_id
        );
        Ok(())
    })
}

/// Clear process-local voting session state for a wallet or round.
///
/// Passing a non-empty round ID clears only that round's cached vote-tree sync
/// state and unsigned delegation setup fields by calling
/// `zcash_voting::precompute::reset_voting_session_state(db, round_id)`.
/// Passing `None` or an empty round ID performs account-wide vote-tree cleanup
/// with `zcash_voting::precompute::reset_voting_session_state(db, "")`.
///
/// This does not delete durable recovery rows or abort in-flight proof/vote
/// work already running on worker threads.
pub fn reset_voting_session_state(
    db_path: String,
    account_uuid: String,
    round_id: Option<String>,
) -> Result<(), VotingErrorView> {
    catch(|| {
        let db = db::open_voting_db(&db_path, &account_uuid)?;

        let scoped_round_id = round_id
            .as_deref()
            .filter(|id| !id.is_empty())
            .unwrap_or("");
        let reset_scope = if scoped_round_id.is_empty() {
            "account"
        } else {
            "round"
        };
        zcash_voting::precompute::reset_voting_session_state(&db, scoped_round_id)?;
        log::info!(
            "voting: reset process-local session state \
             (account_uuid={}, scope={}, round_id={:?})",
            account_uuid,
            reset_scope,
            round_id
        );
        Ok(())
    })
}

/// Delete all durable voting sidecar rows for an account.
///
/// This removes every persisted round scoped to `account_uuid`, relying on the
/// `zcash_voting` round deletion cascade for bundles, recovery rows, share
/// history, ballot intent, and cached tree state. It also deletes
/// round-independent `pir_proof_cache` rows for the same wallet id — browse-
/// only warm-up can persist those without ever creating a round. Use this only
/// at account deletion boundaries, not for ordinary voting-session retries.
pub fn delete_voting_account_state(
    db_path: String,
    account_uuid: String,
) -> Result<u32, VotingErrorView> {
    catch(|| {
        let db = db::open_voting_db(&db_path, &account_uuid)?;
        crate::wallet::voting::participation::clear_account(&db).map_err(internal)?;
        let round_count = db.clear_wallet_state()?;

        log::info!(
            "voting: deleted durable account state (account_uuid={}, rounds={})",
            account_uuid,
            round_count
        );
        Ok(round_count)
    })
}

/// List rounds with durable unconfirmed helper shares for the given accounts.
///
/// Accounts with no pending rounds contribute nothing. The result is sorted by
/// account and round.
pub fn list_pending_share_rounds(
    db_path: String,
    mut account_uuids: Vec<String>,
) -> Result<Vec<ApiPendingShareRound>, VotingErrorView> {
    account_uuids.retain(|account_uuid| !account_uuid.is_empty());
    catch(move || {
        let sidecar_path =
            zcash_voting::storage::VotingDb::wallet_sidecar_path(Path::new(&db_path));
        if !sidecar_path.exists() {
            return Ok(Vec::new());
        }
        let Some(first) = account_uuids.first().cloned() else {
            return Ok(Vec::new());
        };
        let db = db::open_voting_db(&db_path, &first)?;
        let wallet_ids: Vec<&str> = account_uuids.iter().map(String::as_str).collect();
        let mut pending = zcash_voting::share::pending_rounds_for_accounts(&db, &wallet_ids)?
            .into_iter()
            .map(|round| ApiPendingShareRound {
                account_uuid: round.wallet_id,
                round_id: round.round_id,
                session_json: round.session_json,
            })
            .collect::<Vec<_>>();
        pending.sort_by(|left, right| {
            (&left.account_uuid, &left.round_id).cmp(&(&right.account_uuid, &right.round_id))
        });
        Ok(pending)
    })
}

/// Compute the resumable voting-session plan for a round. The plan reports the
/// ordered remaining work (`next_steps`) and which proposals are still open.
pub fn get_round_plan(
    db_path: String,
    account_uuid: String,
    round_id: String,
    proposal_ids: Vec<u32>,
) -> Result<zcash_voting::wire::RoundPlanView, VotingErrorView> {
    catch(|| {
        // Derive resumable next steps and convert to wire view.
        let db = db::open_voting_db(&db_path, &account_uuid)?;
        let plan = zcash_voting::session::resume_plan(&db, &round_id, &proposal_ids)?;
        zcash_voting::wire::RoundPlanView::try_from(plan)
    })
}

/// One wallet-side fetch outcome for a single dynamic config mirror.
///
/// Flat by necessity: the crate's [`DynamicConfigAttempt`] carries a
/// `Result<Vec<u8>, String>`, which flutter_rust_bridge cannot represent as a
/// struct field. Exactly one of `bytes` / `error` is expected to be set;
/// `bytes: None` means this mirror did not produce usable bytes and `error`
/// explains why for logging and diagnostics.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiDynamicConfigAttempt {
    pub url: String,
    pub bytes: Option<Vec<u8>>,
    pub error: Option<String>,
}

impl From<ApiDynamicConfigAttempt> for DynamicConfigAttempt {
    fn from(attempt: ApiDynamicConfigAttempt) -> Self {
        match attempt.bytes {
            Some(bytes) => DynamicConfigAttempt::fetched(attempt.url, bytes),
            None => DynamicConfigAttempt::failed(
                attempt.url,
                attempt.error.unwrap_or_else(|| "fetch failed".to_string()),
            ),
        }
    }
}

/// A dynamic config mirror the resolver passed over, and why.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiDynamicConfigMirrorFailure {
    pub url: String,
    pub reason: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VotingConfigResolution {
    pub config: ResolvedVotingConfig,
    pub switch_kind: ConfigSwitchKind,
    /// Mirrors skipped before the one that resolved. Empty on the happy path.
    pub skipped_mirrors: Vec<ApiDynamicConfigMirrorFailure>,
}

/// Authenticate the static voting config bytes and surface the dynamic mirrors.
///
/// The wallet fetches the static trust anchor with its own transport and passes
/// the bytes here. Rust verifies the hash pin and decodes the static config,
/// returning the ordered `dynamic_config_urls` the wallet must walk before
/// calling [`resolve_voting_config_from_attempts`].
///
/// The returned list is always non-empty. A v1 static config names exactly one
/// URL and yields a single entry, so the v1 path is unchanged; a v2 config
/// yields its full mirror list, canonical origin first.
pub fn resolve_static_voting_config(
    source: String,
    static_bytes: Vec<u8>,
) -> Result<Vec<String>, ApiVotingConfigError> {
    config::resolve_static_voting_config(&source, &static_bytes)
        .map(|resolved| resolved.dynamic_config_urls)
        .map_err(config_error)
}

/// What the app does about a voting config failure, beyond showing its
/// message.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ApiVotingConfigErrorCode {
    /// Nothing more than the message.
    Other,
    /// The config needs a protocol version this build does not support. Only
    /// an app update can load it, so retrying never helps.
    UnsupportedVersion,
}

/// A voting config failure. Config failures are never retryable. Its Dart
/// `toString()` is the message.
#[flutter_rust_bridge::frb(dart_code = "
  @override
  String toString() => message;
")]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ApiVotingConfigError {
    pub code: ApiVotingConfigErrorCode,
    pub message: String,
}

/// Maps a resolver failure to its bridge error, keeping the SDK's message.
fn config_error(error: config::VotingConfigError) -> ApiVotingConfigError {
    let code = match error {
        config::VotingConfigError::UnsupportedVersion { .. } => {
            ApiVotingConfigErrorCode::UnsupportedVersion
        }
        _ => ApiVotingConfigErrorCode::Other,
    };
    ApiVotingConfigError {
        code,
        message: error.to_string(),
    }
}

/// Resolve and authenticate voting config from wallet-fetched bytes.
///
/// The wallet owns transport: it fetches the static bytes, calls
/// [`resolve_static_voting_config`] to learn the dynamic mirrors, fetches them
/// in order, and passes the accumulated per-mirror outcomes here. Rust picks the
/// first mirror that both decodes and authenticates, reports the ones it passed
/// over, and computes the config-switch classification against `previous`.
///
/// Callers are expected to re-invoke this after each mirror fetch rather than
/// gathering every mirror up front, so a healthy primary costs one request. A
/// mirror that resolves but authenticates no rounds is deprioritized rather than
/// skipped, so the caller should keep walking while `authenticated_rounds` is
/// empty and accept the round-less resolution only once the list is exhausted.
///
/// Transport failures never reach this layer; they arrive as failed attempts.
pub fn resolve_voting_config_from_attempts(
    source: String,
    static_bytes: Vec<u8>,
    attempts: Vec<ApiDynamicConfigAttempt>,
    previous: Option<ResolvedVotingConfig>,
) -> Result<VotingConfigResolution, ApiVotingConfigError> {
    let resolved_static =
        config::resolve_static_voting_config(&source, &static_bytes).map_err(config_error)?;
    let (next, skipped) = config::resolve_dynamic_voting_config_from_attempts(
        resolved_static,
        attempts
            .into_iter()
            .map(DynamicConfigAttempt::from)
            .collect(),
        ResolveVotingConfigOptions::default(),
    )
    .map_err(config_error)?;

    let switch_kind = config::decide_config_switch(
        previous.as_ref().map(ResolvedVotingConfigSummary::from),
        ResolvedVotingConfigSummary::from(&next),
    )
    .kind;

    Ok(VotingConfigResolution {
        config: next,
        switch_kind,
        skipped_mirrors: skipped
            .into_iter()
            .map(|failure| ApiDynamicConfigMirrorFailure {
                url: failure.url,
                reason: failure.reason,
            })
            .collect(),
    })
}

/// One SDK observability snapshot, flattened for codegen.
///
/// Mirrors [`crate::wallet::voting::observability::VotingObservabilitySnapshot`]
/// rather than re-exporting the SDK's types: those are `#[non_exhaustive]` and
/// nest `Vec`s of further structs, neither of which suits this surface.
/// `rendered` is the SDK's own `Display`, so a Dart line and its os_log
/// counterpart always say the same thing.
pub struct ApiVotingObservability {
    /// The Vizor call site that asked, not the SDK operation.
    pub context: String,
    pub operation: String,
    pub round_id: Option<String>,
    pub outcome: String,
    pub elapsed_us: u64,
    pub started_at_unix_us: u64,
    pub rendered: String,
    /// One entry per record that failed, was rejected, or may have been
    /// dispatched, each carrying the SDK's stable `error_kind`. Empty on a
    /// clean run. `rendered` cannot show these: it prints summaries, and a
    /// summary has an outcome but no error category.
    pub failures: Vec<String>,
}

/// Streams voting observability snapshots to Dart until the sink is closed.
///
/// Rust `log` records reach os_log, never the Flutter console, so a debugging
/// aid that lives only in `log stream` is invisible where developers actually
/// look. This is the second sink, not a replacement: os_log still receives
/// every line whether or not Dart ever registers.
///
/// Registering twice replaces the previous sink and closes it. Collection
/// itself stays governed by `VOTING_OBSERVABILITY_ENABLED`, so on a build with
/// observability off this stream is simply silent.
pub fn set_voting_observability_sink(sink: StreamSink<ApiVotingObservability>) {
    observability::set_observer(Some(Box::new(move |context, observability| {
        // A closed sink is the normal end of the stream, not an error worth
        // failing voting work over.
        let _ = sink.add(ApiVotingObservability {
            context: context.to_string(),
            operation: observability.operation.clone(),
            round_id: observability.round_id.clone(),
            outcome: observability.outcome.to_string(),
            elapsed_us: observability.elapsed_us,
            started_at_unix_us: observability.started_at_unix_us,
            rendered: observability.to_string(),
            failures: observability::failure_lines(observability),
        });
    })));
}

/// Stops streaming snapshots to Dart, closing any registered sink.
pub fn clear_voting_observability_sink() {
    observability::set_observer(None);
}

#[cfg(test)]
mod tests {
    /// Pins the SDK half of the proposal-id mirror.
    ///
    /// `kMinProposalId` / `kMaxProposalId` in
    /// `lib/src/features/voting/voting_flow_models.dart` carry the same two
    /// numbers, because the Dart parser is synchronous and cannot ask the SDK
    /// per proposal. Dart unit tests fake the Rust API rather than loading the
    /// native library, so they cannot read these constants either — this test
    /// is what makes an SDK bump fail the build instead of surfacing as a
    /// `FormatException` in front of a voter. Update both together.
    #[test]
    fn voting_proposal_id_range_matches_the_dart_mirror() {
        let range = super::voting_proposal_id_range();
        assert_eq!(
            (range.min, range.max),
            (1, 50),
            "proposal id range moved; update kMinProposalId/kMaxProposalId in \
             lib/src/features/voting/voting_flow_models.dart to match"
        );
    }

    use std::sync::Mutex;

    use super::*;

    /// Transport that answers `/root` from a script, so the probe path can be
    /// exercised end to end without a network.
    struct ScriptedPirTransport {
        responses: std::collections::HashMap<String, Vec<PirProbeAnswer>>,
        calls: Arc<Mutex<Vec<String>>>,
    }

    #[derive(Clone)]
    enum PirProbeAnswer {
        Body(u16, String),
        Failure(zcash_voting::PirHttpFailurePhase, Option<u16>),
        Hang,
    }

    impl ScriptedPirTransport {
        fn new(responses: &[(&str, Vec<PirProbeAnswer>)]) -> Self {
            Self {
                responses: responses
                    .iter()
                    .map(|(url, answers)| ((*url).to_string(), answers.clone()))
                    .collect(),
                calls: Arc::new(Mutex::new(Vec::new())),
            }
        }

        fn call_count(&self, url: &str) -> usize {
            self.calls
                .lock()
                .unwrap()
                .iter()
                .filter(|called| called.as_str() == url)
                .count()
        }
    }

    impl zcash_voting::pir::Transport for ScriptedPirTransport {
        fn get<'a>(&'a self, url: &'a str) -> zcash_voting::pir::TransportFuture<'a> {
            let attempt = self.call_count(url);
            self.calls.lock().unwrap().push(url.to_string());
            let answer = self
                .responses
                .get(url)
                .map(|answers| answers[attempt.min(answers.len() - 1)].clone());
            Box::pin(async move {
                match answer {
                    Some(PirProbeAnswer::Body(status, body)) => {
                        Ok(zcash_voting::pir::TransportResponse {
                            status,
                            headers: Vec::new(),
                            body: body.into_bytes(),
                        })
                    }
                    Some(PirProbeAnswer::Failure(phase, http_status)) => {
                        Err(anyhow::Error::new(zcash_voting::PirHttpFailure {
                            phase,
                            http_status,
                        }))
                    }
                    Some(PirProbeAnswer::Hang) => {
                        // Outlives the probe deadline without resolving.
                        std::future::pending::<()>().await;
                        unreachable!()
                    }
                    None => panic!("unscripted PIR probe for {url}"),
                }
            })
        }

        fn post<'a>(
            &'a self,
            _url: &'a str,
            _body: Vec<u8>,
        ) -> zcash_voting::pir::TransportFuture<'a> {
            unimplemented!("PIR snapshot probing only issues GETs")
        }
    }

    fn root_body(height: &str) -> PirProbeAnswer {
        PirProbeAnswer::Body(200, format!("{{\"height\": {height}}}"))
    }

    async fn probe(
        answer: PirProbeAnswer,
        expected_snapshot_height: u64,
    ) -> (
        zcash_voting::pir_snapshot::PirSnapshotEndpointDiagnostic,
        ScriptedPirTransport,
    ) {
        let transport = ScriptedPirTransport::new(&[("https://pir.example/root", vec![answer])]);
        let diagnostic = probe_pir_snapshot_endpoint(
            &transport,
            "https://pir.example",
            expected_snapshot_height,
        )
        .await;
        (diagnostic, transport)
    }

    #[tokio::test]
    async fn probing_classifies_a_served_height_against_the_round() {
        use zcash_voting::pir_snapshot::PirSnapshotEndpointStatus as Status;

        for (served, expected, status) in [
            ("123", 123, Status::Matched),
            ("120", 123, Status::Behind),
            ("125", 123, Status::Ahead),
        ] {
            let (diagnostic, _) = probe(root_body(served), expected).await;
            assert_eq!(diagnostic.status, status, "served {served}");
            assert_eq!(diagnostic.reported_height, Some(served.parse().unwrap()));
            assert_eq!(diagnostic.endpoint, "https://pir.example");
        }
    }

    #[tokio::test]
    async fn probing_accepts_a_decimal_string_height_and_ignores_other_fields() {
        // Endpoints publish the height both ways and carry identity fields the
        // wallet does not read; neither may turn a healthy root into a miss.
        let (diagnostic, _) = probe(
            PirProbeAnswer::Body(
                200,
                r#"{"zcash_network": "main", "height": "123", "pir_depth": 4}"#.to_string(),
            ),
            123,
        )
        .await;
        assert!(diagnostic.matched_at_height(123));
    }

    #[tokio::test]
    async fn probing_separates_an_absent_height_from_a_corrupt_one() {
        use zcash_voting::pir_snapshot::PirSnapshotEndpointStatus as Status;

        let (missing, _) = probe(
            PirProbeAnswer::Body(200, r#"{"zcash_network": "main"}"#.to_string()),
            123,
        )
        .await;
        assert_eq!(missing.status, Status::MissingHeight);

        for body in [
            r#"{"height": "twelve"}"#,
            r#"{"height": -1}"#,
            "not json",
            "[]",
        ] {
            let (diagnostic, _) = probe(PirProbeAnswer::Body(200, body.to_string()), 123).await;
            assert_eq!(diagnostic.status, Status::MalformedJson, "{body}");
        }
    }

    #[tokio::test]
    async fn probing_reports_a_non_success_status_with_its_code() {
        use zcash_voting::pir_snapshot::PirSnapshotEndpointStatus as Status;

        let (diagnostic, _) = probe(PirProbeAnswer::Body(404, "gone".to_string()), 123).await;
        assert_eq!(diagnostic.status, Status::NonSuccessStatus);
        assert_eq!(diagnostic.http_status_code, Some(404));
    }

    #[tokio::test]
    async fn probing_retries_once_when_another_attempt_could_clear_it() {
        // A connect failure may be transient; a 404 is the endpoint's answer.
        let transport = ScriptedPirTransport::new(&[(
            "https://pir.example/root",
            vec![
                PirProbeAnswer::Failure(zcash_voting::PirHttpFailurePhase::Connect, None),
                root_body("123"),
            ],
        )]);
        let diagnostic = probe_pir_snapshot_endpoint(&transport, "https://pir.example", 123).await;
        assert!(diagnostic.matched_at_height(123));
        assert_eq!(transport.call_count("https://pir.example/root"), 2);

        let (_, settled) = probe(PirProbeAnswer::Body(404, String::new()), 123).await;
        assert_eq!(settled.call_count("https://pir.example/root"), 1);
    }

    #[tokio::test(start_paused = true)]
    async fn probing_gives_up_on_an_endpoint_that_never_answers() {
        use zcash_voting::pir_snapshot::PirSnapshotEndpointStatus as Status;

        // Without its own deadline the probe would inherit the transport's much
        // larger PIR budget and stall resolution behind one dead endpoint.
        let (diagnostic, transport) = probe(PirProbeAnswer::Hang, 123).await;
        assert_eq!(diagnostic.status, Status::TimeoutOrNetworkError);
        // Timed out twice: the first pass is retryable.
        assert_eq!(transport.call_count("https://pir.example/root"), 2);
    }

    #[tokio::test]
    async fn resolving_selects_only_an_endpoint_serving_the_round_height() {
        let transport = ScriptedPirTransport::new(&[
            ("https://behind.example/root", vec![root_body("120")]),
            ("https://match.example/root", vec![root_body("123")]),
            (
                "https://down.example/root",
                vec![PirProbeAnswer::Failure(
                    zcash_voting::PirHttpFailurePhase::Connect,
                    None,
                )],
            ),
        ]);
        let diagnostics = futures::future::join_all(
            [
                "https://behind.example",
                "https://match.example",
                "https://down.example",
            ]
            .iter()
            .map(|endpoint| probe_pir_snapshot_endpoint(&transport, endpoint, 123)),
        )
        .await;

        let resolution =
            zcash_voting::pir_snapshot::select_pir_snapshot_endpoint(&diagnostics, 123, 0)
                .expect("one endpoint serves the round");
        assert_eq!(resolution.endpoint, "https://match.example");
        // Every probe is reported, because the caller builds its PIR failover
        // list and its error message from the full set.
        assert_eq!(resolution.diagnostics.len(), 3);
    }

    #[test]
    fn reads_root_height_as_number_or_decimal_string() {
        // Endpoints publish the height both ways, so both must resolve to the
        // same round rather than one of them reading as a corrupt root.
        assert_eq!(
            pir_snapshot_height_field(&serde_json::json!(123)),
            Some(123)
        );
        assert_eq!(
            pir_snapshot_height_field(&serde_json::json!("123")),
            Some(123)
        );
        assert_eq!(
            pir_snapshot_height_field(&serde_json::json!(u64::MAX.to_string())),
            Some(u64::MAX)
        );
    }

    #[test]
    fn rejects_root_heights_outside_the_unsigned_range() {
        for value in [
            serde_json::json!(-1),
            serde_json::json!(1.5),
            serde_json::json!("12a"),
            serde_json::json!(""),
            serde_json::json!("18446744073709551616"),
            serde_json::json!(null),
            serde_json::json!({}),
        ] {
            assert_eq!(pir_snapshot_height_field(&value), None, "{value}");
        }
    }

    #[test]
    fn root_url_keeps_any_base_path_the_endpoint_carries() {
        assert_eq!(
            pir_snapshot_root_url("https://pir.example"),
            "https://pir.example/root"
        );
        assert_eq!(
            pir_snapshot_root_url("https://pir.example/"),
            "https://pir.example/root"
        );
        assert_eq!(
            pir_snapshot_root_url("https://example.test/pir/"),
            "https://example.test/pir/root"
        );
        assert_eq!(
            pir_snapshot_root_url("https://example.test/pir"),
            "https://example.test/pir/root"
        );
        // A query belongs to the request, not to the path being extended.
        assert_eq!(
            pir_snapshot_root_url("https://example.test/pir?token=abc"),
            "https://example.test/pir/root?token=abc"
        );
    }

    #[tokio::test]
    async fn resolving_without_endpoints_is_an_error_not_an_empty_result() {
        // A round with no configured endpoints is misconfigured; that must not
        // read the same as a fleet that answered and is merely behind.
        let error = resolve_pir_snapshot_endpoint(Vec::new(), 123)
            .await
            .expect_err("empty endpoint list must fail");
        assert!(
            error.message.contains("no PIR endpoints configured"),
            "{}",
            error.message
        );
    }

    #[test]
    fn classified_diagnostics_survive_the_bridge_conversion() {
        // The delegation failover list and the status screen both read these
        // back on the Dart side, so the crossing must not lose the status or
        // the height the endpoint reported.
        let core = zcash_voting::pir_snapshot::classify_pir_snapshot_height(
            "https://pir.example",
            123,
            Some(120),
        );
        let view = zcash_voting::wire::PirSnapshotEndpointDiagnosticView::from(core.clone());
        assert_eq!(view.endpoint, core.endpoint);
        assert!(matches!(
            view.status,
            zcash_voting::wire::PirSnapshotEndpointStatusView::Behind
        ));
        assert_eq!(view.reported_height, Some(120));
        assert_eq!(view.http_status_code, None);
    }
    use crate::wallet::voting::test_support::{
        test_api_round_params, test_note_info, ROUND_ID, TEST_ACCOUNT_UUID,
    };
    use base64::Engine as _;
    use ff::PrimeField;
    use pasta_curves::group::{Group, GroupEncoding};
    use std::{
        io::{Read, Write},
        net::TcpListener,
        thread,
    };
    use zcash_client_backend::proto::service::TreeState;
    use zcash_voting::BundlePolicy;

    /// Sets a bundle's delegation transaction hash directly.
    ///
    /// The SDK's writer for this is crate-private: only its chain-submission
    /// lifecycle may record submissions. These fixtures set up durable state
    /// for adapter tests, so they write the row the same way.
    fn fixture_delegation_tx_hash(
        db: &zcash_voting::round::VotingDb,
        bundle_index: u32,
        tx_hash: &str,
    ) {
        let conn = db.conn();
        conn.execute(
            "UPDATE bundles SET delegation_tx_hash = ?1
             WHERE round_id = ?2 AND wallet_id = ?3 AND bundle_index = ?4",
            rusqlite::params![tx_hash, ROUND_ID, db.wallet_id(), i64::from(bundle_index)],
        )
        .unwrap();
    }

    /// Sets a vote's transaction hash directly. See `fixture_delegation_tx_hash`.
    fn fixture_vote_tx_hash(
        db: &zcash_voting::round::VotingDb,
        bundle_index: u32,
        proposal_id: u32,
        tx_hash: &str,
    ) {
        let conn = db.conn();
        conn.execute(
            "UPDATE votes SET tx_hash = ?1
             WHERE round_id = ?2 AND wallet_id = ?3 AND bundle_index = ?4 AND proposal_id = ?5",
            rusqlite::params![
                tx_hash,
                ROUND_ID,
                db.wallet_id(),
                i64::from(bundle_index),
                i64::from(proposal_id)
            ],
        )
        .unwrap();
    }

    /// Sets a bundle's VAN leaf position directly. See `fixture_delegation_tx_hash`.
    fn fixture_van_position(
        db: &zcash_voting::round::VotingDb,
        round_id: &str,
        bundle_index: u32,
        position: u32,
    ) {
        let conn = db.conn();
        conn.execute(
            "UPDATE bundles SET van_leaf_position = ?1
             WHERE round_id = ?2 AND wallet_id = ?3 AND bundle_index = ?4",
            rusqlite::params![
                i64::from(position),
                round_id,
                db.wallet_id(),
                i64::from(bundle_index)
            ],
        )
        .unwrap();
    }

    fn b64(bytes: impl AsRef<[u8]>) -> String {
        base64::engine::general_purpose::STANDARD.encode(bytes)
    }

    fn delegation_submission_wire_json(
        submission: zcash_voting::wire::SignedDelegationPayloadView,
    ) -> Result<String, String> {
        submission
            .submission
            .to_json()
            .map_err(|error| error.to_string())
    }

    fn vote_commitment_wire_json(
        commitment: zcash_voting::wire::VoteCommitmentWire,
    ) -> Result<String, String> {
        commitment.to_json().map_err(|error| error.to_string())
    }

    fn point_bytes(multiplier: u64) -> Vec<u8> {
        (pasta_curves::pallas::Point::generator() * pasta_curves::pallas::Scalar::from(multiplier))
            .to_bytes()
            .to_vec()
    }

    fn full_share_comms() -> Vec<[u8; 32]> {
        (0..16)
            .map(|index| pasta_curves::pallas::Base::from(index + 10).to_repr())
            .collect()
    }

    fn test_tx1_effects() -> Vec<u8> {
        let mut effects = vec![0; zcash_voting::tx1::TX1_EFFECTS_LEN];
        effects[0] = zcash_voting::tx1::TX1_EFFECTS_VERSION;
        effects
    }

    fn test_round_context(
        db_path: &std::path::Path,
        network: &str,
        account_uuid: &str,
    ) -> ApiVotingRoundContext {
        ApiVotingRoundContext {
            db_path: db_path.to_str().unwrap().to_string(),
            lightwalletd_url: "http://127.0.0.1:1".to_string(),
            network: network.to_string(),
            round_params: test_api_round_params(),
            round_name: "Demo".to_string(),
            session_json: None,
            account_uuid: account_uuid.to_string(),
            max_real_notes_per_bundle: None,
            pir_layout: test_pir_layout(),
        }
    }

    fn test_pir_layout() -> zcash_voting::wire::PirLayout {
        zcash_voting::wire::PirLayout {
            pir_depth: 19,
            tier0_layers: 12,
            tier1_layers: 7,
            poly_len: 4096,
        }
    }

    #[test]
    fn generate_voting_hotkey_happy_path_returns_valid_distinct_seeds() {
        let hotkey_a = generate_voting_hotkey("regtest".to_string()).unwrap();
        let hotkey_b = generate_voting_hotkey("regtest".to_string()).unwrap();
        assert_eq!(hotkey_a.len(), 64);
        assert_eq!(hotkey_b.len(), 64);
        assert_ne!(hotkey_a, hotkey_b);
    }

    #[test]
    fn warm_voting_proving_caches_is_idempotent() {
        warm_voting_proving_caches();
        warm_voting_proving_caches();
    }

    /// Opens a session over `db_path` the way Dart does for one activity.
    fn test_session(
        db_path: &std::path::Path,
        account_uuid: &str,
    ) -> super::super::voting_session::VotingRoundSession {
        test_session_with_helpers(db_path, account_uuid, Vec::new())
    }

    fn test_session_with_helpers(
        db_path: &std::path::Path,
        account_uuid: &str,
        helper_urls: Vec<String>,
    ) -> super::super::voting_session::VotingRoundSession {
        super::super::voting_session::open_voting_round_session(
            test_round_context(db_path, "regtest", account_uuid),
            super::super::voting_session::ApiRoundSessionBinding {
                chain_endpoints: vec!["http://127.0.0.1:1".to_string()],
                configured_helper_urls: helper_urls,
                vote_tree_node_urls: Vec::new(),
                pir_server_urls: Vec::new(),
                proposals: vec![
                    super::super::voting_session::ApiProposalRosterEntry {
                        proposal_id: 7,
                        num_options: 2,
                    },
                    super::super::voting_session::ApiProposalRosterEntry {
                        proposal_id: 8,
                        num_options: 2,
                    },
                ],
                ceremony_start_seconds: None,
                vote_end_time_seconds: None,
                max_proof_concurrency: 3,
            },
            None,
            1,
        )
        .unwrap()
    }

    #[test]
    fn database_leases_keep_only_the_shared_connection_until_the_last_drop() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("voting.sqlite");
        let session = test_session(&path, TEST_ACCOUNT_UUID);
        let open = || db::open_voting_db(path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        // A temporary table belongs to this SQLite connection alone.
        open()
            .conn()
            .execute_batch("CREATE TEMP TABLE lease_marker(id INTEGER)")
            .unwrap();
        let has_marker = || {
            open()
                .conn()
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM sqlite_temp_master WHERE name='lease_marker')",
                    [],
                    |row| row.get::<_, bool>(0),
                )
                .unwrap()
        };
        let first = session.retain_database();
        let second = session.retain_database();
        session.cancel();
        drop(session);
        assert!(has_marker());
        drop(first);
        let next = test_session(&path, TEST_ACCOUNT_UUID);
        assert!(!next.is_cancelled());
        drop(next);
        assert!(has_marker());
        drop(second);
        assert!(!has_marker());
    }

    #[test]
    fn cancelling_one_session_leaves_another_running() {
        // Background tracking and a foreground cast run on separate sessions
        // for the same round, so a destructive drain that stops tracking must
        // not abort the cast. Session-per-activity is what gives that; there
        // is no second cancellation handle any more.
        let temp_dir = tempfile::tempdir().unwrap();
        let first_path = temp_dir.path().join("first.sqlite");
        let second_path = temp_dir.path().join("second.sqlite");
        let first = test_session(&first_path, "account-1");
        let second = test_session(&second_path, "account-2");

        first.cancel();

        assert!(first.is_cancelled());
        assert!(!second.is_cancelled());
    }

    #[test]
    fn helper_health_is_shared_within_a_session_and_isolated_between_sessions() {
        // Health scores are ordering hints for one account and round. Initial
        // delivery and the tracking that follows now run on one session, so a
        // helper that failed during delivery is still deprioritised during
        // tracking instead of being relearned.
        let temp_dir = tempfile::tempdir().unwrap();
        let first_path = temp_dir.path().join("first.sqlite");
        let second_path = temp_dir.path().join("second.sqlite");
        let first = test_session(&first_path, "account-1");
        let second = test_session(&second_path, "account-2");
        let helper_url = "https://helper.example";

        first.record_helper_failure_for_test(helper_url, 100);

        assert_eq!(first.helper_failure_count_for_test(helper_url), 1);
        assert_eq!(second.helper_failure_count_for_test(helper_url), 0);
    }

    #[tokio::test]
    async fn focused_share_confirmation_persists_quorum_without_walking_round() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let first_helper = start_share_status_server();
        let second_helper = start_share_status_server();
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        seed_recovery_vote(&db, TEST_ACCOUNT_UUID, 0, 7, 1, 88);
        seed_recovery_vote(&db, TEST_ACCOUNT_UUID, 0, 8, 1, 89);
        zcash_voting::share::record_delivery_fixture(
            &db,
            ROUND_ID,
            0,
            7,
            0,
            &[first_helper.clone(), second_helper.clone()],
            &[],
            2,
            0,
        )
        .unwrap();
        zcash_voting::share::record_delivery_fixture(
            &db,
            ROUND_ID,
            0,
            8,
            0,
            &[first_helper.clone(), second_helper.clone()],
            &[],
            2,
            0,
        )
        .unwrap();
        drop(db);

        let session = test_session_with_helpers(
            &db_path,
            TEST_ACCOUNT_UUID,
            vec![first_helper, second_helper],
        );
        assert!(session.confirm_immediate_share(0, 7, 0).await.unwrap());

        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        assert!(zcash_voting::storage::queries::share_is_confirmed(
            &db.conn(),
            ROUND_ID,
            TEST_ACCOUNT_UUID,
            0,
            7,
            0,
        )
        .unwrap());
        assert!(
            !zcash_voting::storage::queries::share_is_confirmed(
                &db.conn(),
                ROUND_ID,
                TEST_ACCOUNT_UUID,
                0,
                8,
                0,
            )
            .unwrap(),
            "a focused confirmation must not walk the round's other shares",
        );
    }

    #[test]
    fn bundle_policy_happy_path_maps_optional_limit() {
        assert_eq!(
            bundle_policy(None).unwrap(),
            zcash_voting::recoverable_bundle_policy_v1()
        );
        assert_eq!(
            bundle_policy(Some(2)).unwrap(),
            BundlePolicy::from_optional_max_real_notes_per_bundle(Some(2)).unwrap()
        );
    }

    #[test]
    fn api_round_params_convert_to_core_round_params() {
        let api = test_api_round_params();

        let core: zcash_voting::VotingRoundParams = api.clone();

        assert_eq!(core.vote_round_id, api.vote_round_id);
        assert_eq!(core.snapshot_height, api.snapshot_height);
        assert_eq!(core.ea_pk, api.ea_pk);
        assert_eq!(core.nc_root, api.nc_root);
        assert_eq!(core.nullifier_imt_root, api.nullifier_imt_root);
    }

    #[test]
    fn trusted_round_params_use_config_ea_pk() {
        let trusted_ea_pk = vec![7u8; 32];
        let config = zcash_voting::config::ResolvedVotingConfig {
            source_fingerprint: "source".to_string(),
            trusted_key_fingerprint: "keys".to_string(),
            dynamic_config_fingerprint: "dynamic".to_string(),
            vote_servers: vec![],
            pir_endpoints: vec![],
            pir_layout: test_pir_layout(),
            supported_versions: zcash_voting::config::SupportedVersions {
                pir: vec!["v0".to_string()],
                vote_protocol: "v0".to_string(),
                tally: "v0".to_string(),
                vote_server: "v1".to_string(),
            },
            authenticated_rounds: vec![zcash_voting::config::AuthenticatedRound {
                round_id: ROUND_ID.to_string(),
                ea_pk: trusted_ea_pk.clone(),
            }],
            skipped_round_ids: vec![],
            conditions: vec![],
        };

        let params = trusted_voting_round_params_from_config(
            config,
            ROUND_ID.to_string(),
            123,
            vec![2u8; 32],
            vec![3u8; 32],
        )
        .unwrap();

        assert_eq!(params.vote_round_id, ROUND_ID);
        assert_eq!(params.snapshot_height, 123);
        assert_eq!(params.ea_pk, trusted_ea_pk);
        assert_eq!(params.nc_root, vec![2u8; 32]);
        assert_eq!(params.nullifier_imt_root, vec![3u8; 32]);
    }

    #[test]
    fn api_bundle_setup_result_preserves_core_fields() {
        let api = ApiBundleLayout::from(zcash_voting::wire::BundleLayout {
            bundle_count: 2,
            eligible_weight: 50,
            dropped_count: 0,
            privacy_trim_dropped_bundles: 1,
            privacy_trim_dropped_notes: 4,
            privacy_trim_dropped_value_zatoshi: 900,
            // The SDK also reports the trailing bundles a round intentionally
            // leaves out of its persisted prefix. Nothing surfaces those yet,
            // so they are not on this boundary and are left at zero here.
            skipped_suffix_bundles: 0,
            skipped_suffix_notes: 0,
            skipped_suffix_value_zatoshi: 0,
        });

        assert_eq!(api.bundle_count, 2);
        assert_eq!(api.eligible_weight, 50);
        assert_eq!(api.dropped_count, 0);
        // The privacy-trim totals are flat scalars so the Dart mirror stays a
        // field-level delta instead of gaining a nested class.
        assert_eq!(api.privacy_trim_dropped_bundles, 1);
        assert_eq!(api.privacy_trim_dropped_notes, 4);
        assert_eq!(api.privacy_trim_dropped_value_zatoshi, 900);
    }

    #[test]
    fn api_signed_delegation_payload_preserves_core_fields() {
        let api = zcash_voting::wire::SignedDelegationPayloadView::try_from(
            zcash_voting::delegate::SignedDelegationBundle {
                submission: zcash_voting::delegate::DelegationSubmission {
                    proof_key_fingerprint: None,
                    proof: vec![4],
                    rk: [5; 32],
                    nf_signed: [8; 32],
                    cmx_new: [9; 32],
                    gov_comm: [10; 32],
                    gov_nullifiers: [[11; 32]; 5],
                    alpha: [12; 32],
                    vote_round_id: "00010203".to_string(),
                    spend_auth_sig: [6; 64],
                    sighash: [7; 32],
                    tx1_effects: test_tx1_effects(),
                },
                pczt_bytes: vec![1, 2, 3],
                eligible_weight_zatoshi: 20,
                delegated_weight_zatoshi: 10,
                bundle_count: 2,
                bundle_index: 1,
            },
        )
        .unwrap();

        assert_eq!(api.pczt_bytes, vec![1, 2, 3]);
        assert_eq!(api.status, "ready_for_submission");
        assert_eq!(api.message, None);
        assert_eq!(api.submission.proof, b64(vec![4]));
        assert_eq!(api.submission.vote_round_id, b64([0, 1, 2, 3]));
        assert_eq!(api.eligible_weight_zatoshi, 20);
        assert_eq!(api.delegated_weight_zatoshi, 10);
        assert_eq!(api.bundle_count, 2);
        assert_eq!(api.bundle_index, 1);
    }

    #[test]
    fn api_keystone_delegation_request_preserves_display_memo() {
        let api = zcash_voting::wire::KeystoneSigningRequest {
            pczt_bytes: vec![1],
            redacted_pczt_bytes: vec![2],
            pczt_sighash: vec![3; 32],
            rk: vec![4; 32],
            action_index: 5,
            display_memo: "I am authorizing this hotkey.".to_string(),
            eligible_weight_zatoshi: 20,
            delegated_weight_zatoshi: 10,
            bundle_count: 2,
            bundle_index: 1,
        };

        assert_eq!(api.display_memo, "I am authorizing this hotkey.");
        assert_eq!(api.bundle_count, 2);
        assert_eq!(api.bundle_index, 1);
    }

    #[test]
    fn delegation_wire_json_matches_vote_chain_shape() {
        let wire =
            delegation_submission_wire_json(zcash_voting::wire::SignedDelegationPayloadView {
                pczt_bytes: vec![],
                status: "ready".to_string(),
                message: None,
                submission: zcash_voting::wire::DelegationSubmissionWire {
                    proof: b64(vec![8; 96]),
                    rk: b64(vec![1; 32]),
                    spend_auth_sig: b64(vec![2; 64]),
                    tx1_effects: b64(test_tx1_effects()),
                    nf_signed: b64(vec![4; 32]),
                    cmx_new: b64(vec![5; 32]),
                    gov_comm: b64(vec![6; 32]),
                    gov_nullifiers: vec![b64(vec![7; 32]); zcash_voting::BUNDLE_NOTE_SLOTS],
                    vote_round_id: b64([0, 1, 2, 3]),
                },
                eligible_weight_zatoshi: 0,
                delegated_weight_zatoshi: 0,
                bundle_count: 1,
                bundle_index: 0,
            })
            .unwrap();

        let wire: serde_json::Value = serde_json::from_str(&wire).unwrap();
        assert!(wire.get("signed_note_nullifier").is_some());
        assert!(wire.get("van_cmx").is_some());
        assert!(wire.get("sighash").is_none());
        assert!(wire.get("tx1_effects").is_some());
        assert_eq!(
            wire["gov_nullifiers"].as_array().unwrap().len(),
            zcash_voting::BUNDLE_NOTE_SLOTS
        );
        assert_eq!(
            base64::engine::general_purpose::STANDARD
                .decode(wire["vote_round_id"].as_str().unwrap())
                .unwrap(),
            vec![0, 1, 2, 3]
        );
    }

    #[test]
    fn cast_vote_wire_json_matches_vote_chain_shape() {
        let wire = vote_commitment_wire_json(zcash_voting::wire::VoteCommitmentWire {
            van_nullifier: b64(vec![1; 32]),
            vote_authority_note_new: b64(vec![2; 32]),
            vote_commitment: b64(vec![3; 32]),
            proposal_id: 7,
            proof: b64(vec![4; 96]),
            vote_round_id: b64(vec![0, 1, 2, 3]),
            anchor_height: 77,
            r_vpk: b64(vec![5; 32]),
            vote_auth_sig: b64(vec![6; 64]),
        })
        .unwrap();

        let wire: serde_json::Value = serde_json::from_str(&wire).unwrap();
        assert_eq!(wire["proposal_id"], 7);
        assert_eq!(wire["vote_comm_tree_anchor_height"], 77);
        assert_eq!(
            base64::engine::general_purpose::STANDARD
                .decode(wire["vote_round_id"].as_str().unwrap())
                .unwrap(),
            vec![0, 1, 2, 3]
        );
    }

    #[test]
    fn api_van_witness_preserves_core_fields() {
        let mut witness = vec![vec![0u8; 32]; zcash_voting::vote::VAN_AUTH_PATH_LEN];
        witness[0] = vec![1; 32];
        witness[1] = vec![2; 32];
        let api = zcash_voting::wire::VanWitness {
            auth_path: witness,
            position: 7,
            anchor_height: 123,
        };

        assert_eq!(api.auth_path[0], vec![1; 32]);
        assert_eq!(api.auth_path[1], vec![2; 32]);
        assert_eq!(api.position, 7);
        assert_eq!(api.anchor_height, 123);
    }

    #[test]
    fn api_note_selection_result_preserves_core_fields() {
        let divisor = zcash_voting::governance::BALLOT_DIVISOR;
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), "wallet-api-selection").unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        let selected = zcash_voting::SelectedNotes {
            notes: vec![
                test_note_ref(divisor / 2, divisor / 2, 3),
                test_note_ref(divisor / 2, divisor / 2, 7),
            ],
            snapshot_height: 100,
            anchor_tree_state: test_tree_state(100),
        };

        let api = zcash_voting::wire::VotingNoteSelectionResultView::from_selected_for_round(
            selected, &db, ROUND_ID,
        )
        .unwrap();

        assert_eq!(api.note_count, 2);
        // Two half-ballot notes fit one bundle, so nothing is trimmed.
        assert_eq!(api.privacy_trim, Default::default());
        assert_eq!(api.eligible_weight_zatoshi, divisor);
        assert_eq!(api.snapshot_height, 100);
        assert_eq!(api.anchor_height, 100);
        assert_eq!(api.notes[0].commitment_tree_position, 3);
        assert_eq!(api.notes[1].value_zatoshi, divisor / 2);
        assert_eq!(api.notes[1].voting_weight_zatoshi, divisor / 2);
    }

    #[test]
    fn delete_skipped_bundles_api_is_bundle_indexed() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), "wallet-api-bundles").unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        let notes: Vec<_> = (0..6).map(test_note_info).collect();
        db.ensure_bundles(ROUND_ID, &notes).unwrap();

        assert_eq!(
            delete_skipped_bundles(
                db_path.to_str().unwrap().to_string(),
                "wallet-api-bundles".to_string(),
                ROUND_ID.to_string(),
                1,
            )
            .unwrap(),
            1
        );
        assert_eq!(db.get_bundle_count(ROUND_ID).unwrap(), 1);
    }

    #[test]
    fn presync_tree_rechecks_route_and_reuses_cache_after_tor_failure() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("wallet.sqlite");
        let db = db::open_voting_db(path.to_str().unwrap(), "tree-route").unwrap();
        // The same shared Arc must survive across pre-sync and round executors.
        assert!(Arc::ptr_eq(
            &network_clients::routed_transport(),
            &network_clients::routed_transport()
        ));
        let server = start_tree_server(1, vec![fp_one_base64()], 4);
        let call = || {
            sync_vote_tree(
                path.to_str().unwrap().to_string(),
                "tree-route".into(),
                ROUND_ID.into(),
                server.clone(),
            )
        };
        assert_eq!(call().unwrap(), 1);
        let blocked = TcpListener::bind("127.0.0.1:0").unwrap();
        blocked.set_nonblocking(true).unwrap();
        crate::network_privacy::begin_tor_enable();
        crate::network_privacy::fail_tor_enable();
        assert!(sync_vote_tree(
            path.to_str().unwrap().into(),
            "tree-route".into(),
            ROUND_ID.into(),
            format!("http://{}", blocked.local_addr().unwrap())
        )
        .is_err());
        assert!(matches!(blocked.accept(), Err(e) if e.kind() == std::io::ErrorKind::WouldBlock));
        crate::network_privacy::disable_tor();
        // Only /latest is needed after recovery: a second tree client would
        // redownload the block range and exceed the server's request budget.
        assert_eq!(call().unwrap(), 1);
        assert!(
            zcash_voting::precompute::cached_vote_tree_rounds(&db).contains(&ROUND_ID.to_string())
        );
    }

    #[test]
    fn sync_vote_tree_api_happy_path_accepts_empty_tree() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let server = start_tree_server(0, vec![], 1);

        let height = sync_vote_tree(
            db_path.to_str().unwrap().to_string(),
            "wallet-api-empty-sync".to_string(),
            ROUND_ID.to_string(),
            server,
        )
        .unwrap();

        assert_eq!(height, 0);
    }

    #[test]
    fn generate_van_witness_api_happy_path_after_sync() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), "wallet-api-witness").unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        store_test_confirmed_van(&db, ROUND_ID, 0, 0);
        let server = start_tree_server(1, vec![fp_one_base64()], 3);

        let height = sync_vote_tree(
            db_path.to_str().unwrap().to_string(),
            "wallet-api-witness".to_string(),
            ROUND_ID.to_string(),
            server,
        )
        .unwrap();
        let witness = zcash_voting::precompute::van_witness(&db, ROUND_ID, 0, height).unwrap();

        assert_eq!(witness.position, 0);
        assert_eq!(witness.anchor_height, 1);
        assert_eq!(
            witness.auth_path.len(),
            zcash_voting::vote::VAN_AUTH_PATH_LEN
        );
        assert!(witness.auth_path.iter().all(|hash| hash.len() == 32));
    }

    #[test]
    fn reset_voting_session_state_with_round_drops_target_tree_sync() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let account_uuid = "wallet-api-round-reset";
        let db = db::open_voting_db(db_path.to_str().unwrap(), account_uuid).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        store_test_confirmed_van(&db, ROUND_ID, 0, 0);
        let server = start_tree_server(1, vec![fp_one_base64()], 3);

        let height = sync_vote_tree(
            db_path.to_str().unwrap().to_string(),
            account_uuid.to_string(),
            ROUND_ID.to_string(),
            server,
        )
        .unwrap();

        reset_voting_session_state(
            db_path.to_str().unwrap().to_string(),
            account_uuid.to_string(),
            Some(ROUND_ID.to_string()),
        )
        .unwrap();

        assert!(zcash_voting::precompute::van_witness(&db, ROUND_ID, 0, height).is_err());
    }

    #[test]
    fn reset_voting_session_state_with_round_keeps_other_round_tree_sync() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        const OTHER_ROUND_ID: &str =
            "0000000000000000000000000000000000000000000000000000000000000002";
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let account_uuid = "wallet-api-round-scope-reset";
        let db = db::open_voting_db(db_path.to_str().unwrap(), account_uuid).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        let mut other_round_params = test_api_round_params();
        other_round_params.vote_round_id = OTHER_ROUND_ID.to_string();
        db.init_round(zcash_voting::Network::Regtest, &other_round_params, None)
            .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        store_test_confirmed_van(&db, ROUND_ID, 0, 0);
        db.ensure_bundles(OTHER_ROUND_ID, &[test_note_info(0)])
            .unwrap();
        store_test_confirmed_van(&db, OTHER_ROUND_ID, 0, 0);

        let server_round_one = start_tree_server(1, vec![fp_one_base64()], 3);
        let round_one_height = sync_vote_tree(
            db_path.to_str().unwrap().to_string(),
            account_uuid.to_string(),
            ROUND_ID.to_string(),
            server_round_one,
        )
        .unwrap();

        let server_round_two = start_tree_server(1, vec![fp_one_base64()], 3);
        let round_two_height = sync_vote_tree(
            db_path.to_str().unwrap().to_string(),
            account_uuid.to_string(),
            OTHER_ROUND_ID.to_string(),
            server_round_two,
        )
        .unwrap();

        reset_voting_session_state(
            db_path.to_str().unwrap().to_string(),
            account_uuid.to_string(),
            Some(ROUND_ID.to_string()),
        )
        .unwrap();

        assert!(zcash_voting::precompute::van_witness(&db, ROUND_ID, 0, round_one_height).is_err());

        let round_two_witness =
            zcash_voting::precompute::van_witness(&db, OTHER_ROUND_ID, 0, round_two_height)
                .unwrap();
        assert_eq!(round_two_witness.position, 0);
    }

    #[test]
    fn reset_voting_session_state_without_round_drops_tree_sync() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let account_uuid = "wallet-api-account-reset";
        let db = db::open_voting_db(db_path.to_str().unwrap(), account_uuid).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        store_test_confirmed_van(&db, ROUND_ID, 0, 0);
        let server = start_tree_server(1, vec![fp_one_base64()], 3);

        let height = sync_vote_tree(
            db_path.to_str().unwrap().to_string(),
            account_uuid.to_string(),
            ROUND_ID.to_string(),
            server,
        )
        .unwrap();

        reset_voting_session_state(
            db_path.to_str().unwrap().to_string(),
            account_uuid.to_string(),
            None,
        )
        .unwrap();

        assert!(zcash_voting::precompute::van_witness(&db, ROUND_ID, 0, height).is_err());
    }

    #[test]
    fn recovery_api_preserves_round_summary_and_share_records() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let account_uuid = "wallet-api-recovery";
        let db = db::open_voting_db(db_path.to_str().unwrap(), account_uuid).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        let notes: Vec<_> = (0..6).map(test_note_info).collect();
        db.ensure_bundles(ROUND_ID, &notes).unwrap();
        fixture_delegation_tx_hash(&db, 0, "delegation-tx-0");
        let conn = db.conn();
        zcash_voting::storage::queries::store_vote(
            &conn,
            ROUND_ID,
            account_uuid,
            1,
            2,
            1,
            b"vote-1",
        )
        .unwrap();
        drop(conn);
        fixture_vote_tx_hash(&db, 1, 2, "vote-tx-1-2");
        {
            let conn = db.conn();
            conn.execute(
                "UPDATE votes SET commitment_bundle_json = :json, vc_tree_position = :pos
                 WHERE round_id = :round_id AND wallet_id = :wallet_id
                   AND bundle_index = :bundle_index AND proposal_id = :proposal_id",
                rusqlite::named_params! {
                    ":json": test_vote_recovery_json(1, 2, 1, 99),
                    ":pos": 99i64,
                    ":round_id": ROUND_ID,
                    ":wallet_id": account_uuid,
                    ":bundle_index": 1i64,
                    ":proposal_id": 2i64,
                },
            )
            .unwrap();
        }
        zcash_voting::share::record_delivery_fixture(
            &db,
            ROUND_ID,
            1,
            2,
            0,
            &["https://helper.example".to_string()],
            &["https://helper-unknown.example".to_string()],
            2,
            123,
        )
        .unwrap();

        let state = zcash_voting::wire::RoundRecoveryStateView::from(
            zcash_voting::recovery::round_snapshot(
                &db::open_voting_db(db_path.to_str().unwrap(), account_uuid).unwrap(),
                ROUND_ID,
            )
            .unwrap(),
        );

        assert_eq!(state.bundle_count, 2);
        assert_eq!(
            state.delegation[0].tx_hash.as_deref(),
            Some("delegation-tx-0")
        );
        assert_eq!(state.votes[0].proposal_id, 2);
        assert_eq!(state.votes[0].tx_hash.as_deref(), Some("vote-tx-1-2"));
        assert_eq!(state.commitment_bundles[0].vc_tree_position, 99);
        assert_eq!(state.share_delegations[0].sent_to_urls.len(), 1);
        assert_eq!(
            state.share_delegations[0].ambiguous_urls,
            vec!["https://helper-unknown.example"]
        );
        assert_eq!(state.share_delegations[0].target_count, 2);
        assert_eq!(state.unconfirmed_share_delegations.len(), 1);

        let db = db::open_voting_db(db_path.to_str().unwrap(), account_uuid).unwrap();
        db.conn()
            .execute(
                "UPDATE share_delegations SET confirmed = 1
                 WHERE round_id = :round_id AND wallet_id = :wallet_id
                   AND bundle_index = :bundle_index
                   AND proposal_id = :proposal_id
                   AND share_index = :share_index",
                rusqlite::named_params! {
                    ":round_id": ROUND_ID,
                    ":wallet_id": account_uuid,
                    ":bundle_index": 1i64,
                    ":proposal_id": 2i64,
                    ":share_index": 0i64,
                },
            )
            .unwrap();
        let confirmed_state = zcash_voting::wire::RoundRecoveryStateView::from(
            zcash_voting::recovery::round_snapshot(
                &db::open_voting_db(db_path.to_str().unwrap(), account_uuid).unwrap(),
                ROUND_ID,
            )
            .unwrap(),
        );
        assert!(confirmed_state.unconfirmed_share_delegations.is_empty());
    }

    #[test]
    fn delete_voting_account_state_clears_target_account_rounds_only() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let target_account_uuid = "wallet-delete-target";
        let other_account_uuid = "wallet-delete-other";

        let target_db = db::open_voting_db(db_path.to_str().unwrap(), target_account_uuid).unwrap();
        target_db
            .init_round(
                zcash_voting::Network::Regtest,
                &test_api_round_params(),
                None,
            )
            .unwrap();
        target_db
            .ensure_bundles(ROUND_ID, &[test_note_info(0)])
            .unwrap();

        let other_db = db::open_voting_db(db_path.to_str().unwrap(), other_account_uuid).unwrap();
        other_db
            .init_round(
                zcash_voting::Network::Regtest,
                &test_api_round_params(),
                None,
            )
            .unwrap();
        other_db
            .ensure_bundles(ROUND_ID, &[test_note_info(1)])
            .unwrap();
        drop(target_db);
        drop(other_db);

        let deleted = delete_voting_account_state(
            db_path.to_str().unwrap().to_string(),
            target_account_uuid.to_string(),
        )
        .unwrap();

        let target_db = db::open_voting_db(db_path.to_str().unwrap(), target_account_uuid).unwrap();
        let other_db = db::open_voting_db(db_path.to_str().unwrap(), other_account_uuid).unwrap();
        assert_eq!(deleted, 1);
        assert!(target_db.list_rounds().unwrap().is_empty());
        assert_eq!(other_db.list_rounds().unwrap().len(), 1);
        assert_eq!(other_db.get_bundle_count(ROUND_ID).unwrap(), 1);
    }

    #[test]
    fn delete_voting_account_state_clears_roundless_pir_cache() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let target_account_uuid = "wallet-delete-pir-target";
        let other_account_uuid = "wallet-delete-pir-other";

        let target_db = db::open_voting_db(db_path.to_str().unwrap(), target_account_uuid).unwrap();
        seed_pir_cache_row(&target_db, target_account_uuid, 0x11);
        assert!(target_db.list_rounds().unwrap().is_empty());
        assert_eq!(pir_cache_row_count(&target_db, target_account_uuid), 1);
        drop(target_db);

        let other_db = db::open_voting_db(db_path.to_str().unwrap(), other_account_uuid).unwrap();
        seed_pir_cache_row(&other_db, other_account_uuid, 0x22);
        assert_eq!(pir_cache_row_count(&other_db, other_account_uuid), 1);
        drop(other_db);

        let deleted = delete_voting_account_state(
            db_path.to_str().unwrap().to_string(),
            target_account_uuid.to_string(),
        )
        .unwrap();
        assert_eq!(deleted, 0);

        let target_db = db::open_voting_db(db_path.to_str().unwrap(), target_account_uuid).unwrap();
        let other_db = db::open_voting_db(db_path.to_str().unwrap(), other_account_uuid).unwrap();
        assert_eq!(pir_cache_row_count(&target_db, target_account_uuid), 0);
        assert_eq!(pir_cache_row_count(&other_db, other_account_uuid), 1);
    }

    #[test]
    fn list_pending_share_rounds_preserves_session_context() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let sidecar_path = zcash_voting::storage::VotingDb::wallet_sidecar_path(&db_path);
        assert!(list_pending_share_rounds(
            db_path.to_str().unwrap().to_string(),
            vec![TEST_ACCOUNT_UUID.to_string()],
        )
        .unwrap()
        .is_empty());
        assert!(!sidecar_path.exists());

        let session_json = r#"{"vote_end_time":4102444800}"#;
        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            Some(session_json),
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        seed_recovery_vote(&db, TEST_ACCOUNT_UUID, 0, 7, 1, 88);
        zcash_voting::share::record_delivery_fixture(
            &db,
            ROUND_ID,
            0,
            7,
            0,
            &["https://helper.example".to_string()],
            &[],
            1,
            123,
        )
        .unwrap();
        drop(db);

        assert_eq!(
            list_pending_share_rounds(
                db_path.to_str().unwrap().to_string(),
                vec![TEST_ACCOUNT_UUID.to_string(), TEST_ACCOUNT_UUID.to_string()],
            )
            .unwrap(),
            vec![ApiPendingShareRound {
                account_uuid: TEST_ACCOUNT_UUID.to_string(),
                round_id: ROUND_ID.to_string(),
                session_json: Some(session_json.to_string()),
            }]
        );
    }

    fn seed_keystone_signing_context(db_path: &std::path::Path) {
        rusqlite::Connection::open(zcash_voting::storage::VotingDb::wallet_sidecar_path(
            db_path,
        ))
        .unwrap()
        .execute(
            "UPDATE bundles SET pczt_sighash = ?1, rk = ?2
             WHERE round_id = ?3 AND wallet_id = ?4 AND bundle_index = 0",
            rusqlite::params![
                vec![8u8; KEYSTONE_SIGHASH_LEN],
                vec![9u8; KEYSTONE_RK_LEN],
                ROUND_ID,
                TEST_ACCOUNT_UUID
            ],
        )
        .unwrap();
    }

    #[test]
    fn keystone_signature_round_trip_and_length_validation() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        seed_keystone_signing_context(&db_path);

        let signature = |sig_len: usize| ApiKeystoneSignatureInput {
            bundle_index: 0,
            sig: vec![7; sig_len],
            sighash: vec![8; KEYSTONE_SIGHASH_LEN],
            rk: vec![9; KEYSTONE_RK_LEN],
        };
        store_keystone_signatures_batch(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![signature(KEYSTONE_SIG_LEN)],
        )
        .unwrap();
        let records = get_keystone_signatures(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
        )
        .unwrap();

        assert_eq!(records.len(), 1);
        assert_eq!(records[0].bundle_index, 0);
        assert_eq!(records[0].sig, vec![7; KEYSTONE_SIG_LEN]);

        let err = store_keystone_signatures_batch(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![signature(KEYSTONE_SIG_LEN - 1)],
        )
        .unwrap_err();
        assert!(err.message.contains("sig must be exactly"), "{err}");
    }

    #[test]
    fn keystone_signature_batch_accepts_resigning_same_context_and_rejects_conflicts() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        seed_keystone_signing_context(&db_path);
        drop(db);

        let signature = ApiKeystoneSignatureInput {
            bundle_index: 0,
            sig: vec![7; KEYSTONE_SIG_LEN],
            sighash: vec![8; KEYSTONE_SIGHASH_LEN],
            rk: vec![9; KEYSTONE_RK_LEN],
        };
        let first = store_keystone_signatures_batch(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![signature.clone()],
        )
        .unwrap();
        assert_eq!(first.inserted, 1);
        assert_eq!(first.already_present, 0);

        let retry = store_keystone_signatures_batch(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![signature.clone()],
        )
        .unwrap();
        assert_eq!(retry.inserted, 0);
        assert_eq!(retry.already_present, 1);

        let resigned = store_keystone_signatures_batch(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![ApiKeystoneSignatureInput {
                sig: vec![10; KEYSTONE_SIG_LEN],
                ..signature.clone()
            }],
        )
        .unwrap();
        assert_eq!(resigned.inserted, 0);
        assert_eq!(resigned.already_present, 1);

        let records = get_keystone_signatures(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
        )
        .unwrap();
        assert_eq!(records[0].sig, vec![7; KEYSTONE_SIG_LEN]);

        let conflict = store_keystone_signatures_batch(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![ApiKeystoneSignatureInput {
                sighash: vec![11; KEYSTONE_SIGHASH_LEN],
                ..signature
            }],
        )
        .unwrap_err();
        assert_eq!(
            conflict.kind,
            zcash_voting::wire::VotingErrorKindView::KeystoneSignatureConflict
        );
        assert_eq!(conflict.bundle_index, Some(0));
        let records = get_keystone_signatures(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
        )
        .unwrap();
        assert_eq!(records[0].sig, vec![7; KEYSTONE_SIG_LEN]);
    }

    #[test]
    fn keystone_signature_batch_rolls_back_on_later_insert_failure() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();
        seed_keystone_signing_context(&db_path);
        drop(db);

        let input = |bundle_index| ApiKeystoneSignatureInput {
            bundle_index,
            sig: vec![7; KEYSTONE_SIG_LEN],
            sighash: vec![8; KEYSTONE_SIGHASH_LEN],
            rk: vec![9; KEYSTONE_RK_LEN],
        };
        let err = store_keystone_signatures_batch(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![input(0), input(99)],
        )
        .unwrap_err();
        assert!(err.message.contains("bundle 99"));

        let records = get_keystone_signatures(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
        )
        .unwrap();
        assert!(records.is_empty());
    }

    #[test]
    fn round_plan_happy_path_returns_round_and_open_proposals() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();

        let plan = get_round_plan(
            db_path.to_str().unwrap().to_string(),
            TEST_ACCOUNT_UUID.to_string(),
            ROUND_ID.to_string(),
            vec![1, 2],
        )
        .unwrap();

        assert_eq!(plan.round_id, ROUND_ID);
        assert_eq!(plan.open_proposals, vec![1, 2]);
    }

    #[test]
    fn mark_delegation_submitted_updates_recovery_snapshot() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let db = db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap();
        db.init_round(
            zcash_voting::Network::Regtest,
            &test_api_round_params(),
            None,
        )
        .unwrap();
        db.ensure_bundles(ROUND_ID, &[test_note_info(0)]).unwrap();

        fixture_delegation_tx_hash(&db, 0, "delegation-submitted-tx");

        let snapshot = zcash_voting::wire::RoundRecoveryStateView::from(
            zcash_voting::recovery::round_snapshot(
                &db::open_voting_db(db_path.to_str().unwrap(), TEST_ACCOUNT_UUID).unwrap(),
                ROUND_ID,
            )
            .unwrap(),
        );
        assert_eq!(snapshot.delegation.len(), 1);
        assert_eq!(
            snapshot.delegation[0].tx_hash.as_deref(),
            Some("delegation-submitted-tx")
        );
    }

    #[test]
    fn setup_delegation_bundles_rejects_invalid_network_before_network_io() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(setup_delegation_bundles(test_round_context(
                &db_path, "bogus", "wallet-1",
            )))
            .unwrap_err();

        assert!(err.message.contains("Unknown network"));
    }

    #[test]
    fn precompute_snapshot_bundles_rejects_invalid_network_before_network_io() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(precompute_snapshot_bundles(
                test_round_context(&db_path, "bogus", "wallet-1"),
                "http://127.0.0.1:2".to_string(),
            ))
            .unwrap_err();

        assert!(err.message.contains("Unknown network"));
    }

    #[test]
    fn precompute_snapshot_bundles_rejects_empty_pir_url_before_network_io() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(precompute_snapshot_bundles(
                test_round_context(&db_path, "regtest", "wallet-1"),
                "  ".to_string(),
            ))
            .unwrap_err();

        assert!(
            err.message.contains("must not contain an empty URL"),
            "{err}"
        );
    }

    #[test]
    fn precompute_delegation_proof_rejects_invalid_network_before_network_io() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(precompute_delegation_proof(
                test_round_context(&db_path, "bogus", "wallet-1"),
                vec!["http://127.0.0.1:2".to_string()],
                vec![9; 64],
                0,
            ))
            .unwrap_err();

        assert!(err.message.contains("Unknown network"));
    }

    #[test]
    fn precompute_delegation_proof_rejects_invalid_hotkey_before_network_io() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(precompute_delegation_proof(
                test_round_context(&db_path, "regtest", "wallet-1"),
                vec!["http://127.0.0.1:2".to_string()],
                vec![9; 1],
                0,
            ))
            .unwrap_err();

        assert!(err.message.contains("Voting hotkey reconstruction failed"));
    }

    #[tokio::test]
    async fn ledger_repair_can_retry_when_the_snapshot_route_is_unavailable() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        crate::network_privacy::begin_tor_enable();
        crate::network_privacy::fail_tor_enable();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("voting.sqlite");
        let ctx = test_round_context(&path, "regtest", "wallet-1");
        let hotkey = generate_voting_hotkey("regtest".to_owned()).unwrap();
        let error = recover_rejected_ledger_delegation(ctx, hotkey, 0, vec![1; 32])
            .await
            .unwrap_err();
        assert!(error.retryable, "{}", error.message);
        assert!(error.message.contains("Tor"), "{}", error.message);
        assert!(!path.exists());
    }

    #[test]
    fn build_keystone_delegation_requests_reject_invalid_network_before_network_io() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(build_keystone_delegation_requests(
                test_round_context(&db_path, "bogus", "wallet-1"),
                vec![9; 64],
                vec![0],
            ))
            .unwrap_err();

        assert!(err.message.contains("Unknown network"));
    }

    #[test]
    fn build_keystone_delegation_requests_reject_invalid_hotkey_before_network_io() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(build_keystone_delegation_requests(
                test_round_context(&db_path, "regtest", "wallet-1"),
                vec![9; 1],
                vec![0],
            ))
            .unwrap_err();

        assert!(err.message.contains("Voting hotkey reconstruction failed"));
    }

    #[test]
    fn build_keystone_delegation_requests_rejects_empty_bundle_indexes() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(build_keystone_delegation_requests(
                test_round_context(&db_path, "regtest", "wallet-1"),
                vec![9; 64],
                vec![],
            ))
            .unwrap_err();

        assert!(err.message.contains("must not be empty"));
    }

    #[test]
    fn build_keystone_delegation_requests_rejects_duplicate_bundle_indexes() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("voting.sqlite");
        let err = tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(build_keystone_delegation_requests(
                test_round_context(&db_path, "regtest", "wallet-1"),
                vec![9; 64],
                vec![1, 1],
            ))
            .unwrap_err();

        assert!(err.message.contains("must be unique"));
    }

    #[test]
    fn dynamic_config_attempt_dto_maps_both_outcomes() {
        let fetched: DynamicConfigAttempt = ApiDynamicConfigAttempt {
            url: "https://mirror.example/dynamic.json".to_string(),
            bytes: Some(b"{}".to_vec()),
            error: None,
        }
        .into();
        assert_eq!(fetched.result.as_deref(), Ok(b"{}".as_slice()));

        let failed: DynamicConfigAttempt = ApiDynamicConfigAttempt {
            url: "https://mirror.example/dynamic.json".to_string(),
            bytes: None,
            error: Some("dns error".to_string()),
        }
        .into();
        assert_eq!(failed.result.as_ref().unwrap_err(), "dns error");

        // A caller that reports no bytes and no reason is still a failure, not
        // an empty-bodied success that would reach the resolver as valid input.
        let unexplained: DynamicConfigAttempt = ApiDynamicConfigAttempt {
            url: "https://mirror.example/dynamic.json".to_string(),
            bytes: None,
            error: None,
        }
        .into();
        assert!(unexplained.result.is_err());
    }

    #[test]
    fn unsupported_config_version_has_its_own_code() {
        let unsupported = config_error(config::VotingConfigError::UnsupportedVersion {
            component: "tally".to_string(),
            advertised: "v1".to_string(),
        });
        assert_eq!(
            unsupported,
            ApiVotingConfigError {
                code: ApiVotingConfigErrorCode::UnsupportedVersion,
                message: "unsupported version for tally: v1".to_string(),
            }
        );

        let decode = config_error(config::VotingConfigError::DecodeFailed {
            message: "bad json".to_string(),
        });
        assert_eq!(decode.code, ApiVotingConfigErrorCode::Other);
    }

    fn test_vote_recovery_json(
        bundle_index: u32,
        proposal_id: u32,
        vote_decision: u32,
        vc_tree_position: u64,
    ) -> String {
        zcash_voting::vote::serialize_recovery(&zcash_voting::vote::VoteRecoveryBundle {
            vote_round_id: ROUND_ID.to_string(),
            bundle_index,
            proposal_id,
            vote_decision,
            anchor_height: 100,
            vc_tree_position,
            single_share: false,
            num_options: 2,
            van_nullifier: [1u8; 32],
            vote_authority_note_new: [2u8; 32],
            vote_commitment: [3u8; 32],
            proof: vec![4u8; 8],
            shares_hash: [5u8; 32],
            r_vpk: [6u8; 32],
            alpha_v: [7u8; 32],
            vote_auth_sig: [8u8; 64],
            encrypted_shares: vec![zcash_voting::EncryptedShare {
                c1: point_bytes(9),
                c2: point_bytes(10),
                share_index: 0,
                plaintext_value: 1,
                randomness: vec![11u8; 32],
            }],
            share_blinds: vec![[12u8; 32]],
            share_comms: full_share_comms(),
            batch: None,
        })
        .unwrap()
    }

    fn seed_recovery_vote(
        db: &zcash_voting::storage::VotingDb,
        account_uuid: &str,
        bundle_index: u32,
        proposal_id: u32,
        vote_decision: u32,
        vc_tree_position: u64,
    ) {
        let recovery_json =
            test_vote_recovery_json(bundle_index, proposal_id, vote_decision, vc_tree_position);
        let recovery = zcash_voting::vote::parse_recovery(&recovery_json).unwrap();
        let commitment_bytes = serde_json::to_vec(&serde_json::json!({
            "van_nullifier": hex::encode(recovery.van_nullifier),
            "vote_authority_note_new": hex::encode(recovery.vote_authority_note_new),
            "vote_commitment": hex::encode(recovery.vote_commitment),
            "proof": hex::encode(recovery.proof),
        }))
        .unwrap();
        zcash_voting::storage::queries::store_vote(
            &db.conn(),
            ROUND_ID,
            account_uuid,
            bundle_index,
            proposal_id,
            vote_decision,
            &commitment_bytes,
        )
        .unwrap();
        db.conn()
            .execute(
                "UPDATE votes SET commitment_bundle_json = :json
                 WHERE round_id = :round_id AND wallet_id = :wallet_id
                   AND bundle_index = :bundle_index AND proposal_id = :proposal_id",
                rusqlite::named_params! {
                    ":json": recovery_json,
                    ":round_id": ROUND_ID,
                    ":wallet_id": account_uuid,
                    ":bundle_index": i64::from(bundle_index),
                    ":proposal_id": i64::from(proposal_id),
                },
            )
            .unwrap();
    }

    fn seed_pir_cache_row(db: &zcash_voting::storage::VotingDb, wallet_id: &str, marker: u8) {
        db.conn()
            .execute(
                "INSERT INTO pir_proof_cache
                    (wallet_id, network, nullifier, root, nf_bounds, leaf_pos, path, created_at, updated_at)
                 VALUES (:wallet_id, 'regtest', :nullifier, :root, X'00', 0, X'00', 1, 1)",
                rusqlite::named_params! {
                    ":wallet_id": wallet_id,
                    ":nullifier": [marker; 32],
                    ":root": [marker.wrapping_add(1); 32],
                },
            )
            .unwrap();
    }

    fn pir_cache_row_count(db: &zcash_voting::storage::VotingDb, wallet_id: &str) -> i64 {
        db.conn()
            .query_row(
                "SELECT COUNT(*) FROM pir_proof_cache WHERE wallet_id = :wallet_id",
                rusqlite::named_params! { ":wallet_id": wallet_id },
                |row| row.get(0),
            )
            .unwrap()
    }

    fn test_tree_state(height: u64) -> TreeState {
        TreeState {
            network: "test".to_string(),
            height,
            hash: String::new(),
            time: 0,
            sapling_tree: String::new(),
            orchard_tree: String::new(),
            ironwood_tree: String::new(),
        }
    }

    fn test_note_ref(
        value_zatoshi: u64,
        voting_weight_zatoshi: u64,
        commitment_tree_position: u64,
    ) -> zcash_voting::NoteRef {
        zcash_voting::NoteRef {
            pool: "orchard".to_string(),
            txid_hex: hex::encode([commitment_tree_position as u8; 32]),
            output_index: commitment_tree_position as u32,
            value_zatoshi,
            voting_weight_zatoshi,
            commitment: vec![commitment_tree_position as u8; 32],
            nullifier: vec![commitment_tree_position as u8 ^ 0xaa; 32],
            diversifier: vec![0x03; 11],
            rho: vec![0x04; 32],
            rseed: vec![0x05; 32],
            scope: 0,
            ufvk_str: String::new(),
            commitment_tree_position,
            mined_height: 1,
            anchor_height: 100,
        }
    }

    struct MockTreeBlock {
        height: u32,
        start_index: usize,
        leaf: String,
        root: String,
    }

    fn start_tree_server(height: u32, leaves: Vec<String>, expected_requests: usize) -> String {
        let (latest_root, blocks) = mock_tree_blocks(&leaves);
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        thread::spawn(move || {
            for _ in 0..expected_requests {
                let (mut stream, _) = listener.accept().unwrap();
                let mut request = [0u8; 2048];
                let len = stream.read(&mut request).unwrap();
                let request = String::from_utf8_lossy(&request[..len]);
                let path = request
                    .lines()
                    .next()
                    .and_then(|line| line.split_whitespace().nth(1))
                    .unwrap_or("/");
                let body = tree_response_body(path, height, latest_root.as_deref(), &blocks);
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    body.len(),
                    body
                );
                stream.write_all(response.as_bytes()).unwrap();
            }
        });
        url
    }

    fn start_share_status_server() -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = [0u8; 2048];
            let len = stream.read(&mut request).unwrap();
            let request = String::from_utf8_lossy(&request[..len]);
            assert!(request
                .lines()
                .next()
                .is_some_and(|line| line.contains("/shielded-vote/v1/share-status/")));
            let body = r#"{"status":"confirmed"}"#;
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            stream.write_all(response.as_bytes()).unwrap();
        });
        url
    }

    fn tree_response_body(
        path: &str,
        height: u32,
        latest_root: Option<&str>,
        blocks: &[MockTreeBlock],
    ) -> String {
        if path.ends_with("/latest") {
            match latest_root {
                Some(root) => format!(
                    r#"{{"tree":{{"next_index":{},"root":"{}","height":{}}}}}"#,
                    blocks.len(),
                    root,
                    height
                ),
                None => format!(
                    r#"{{"tree":{{"next_index":{},"height":{}}}}}"#,
                    blocks.len(),
                    height
                ),
            }
        } else if path.contains("/leaves?") {
            if height == 0 || blocks.is_empty() {
                r#"{"blocks":[]}"#.to_string()
            } else {
                let from_height = query_u32(path, "from_height").unwrap_or(0);
                let to_height = query_u32(path, "to_height").unwrap_or(height);
                let Some(block) = blocks
                    .iter()
                    .find(|block| block.height >= from_height && block.height <= to_height)
                else {
                    return r#"{"blocks":[],"next_from_height":0}"#.to_string();
                };
                let next_from_height = blocks
                    .iter()
                    .find(|next| next.height > block.height && next.height <= to_height)
                    .map(|next| format!(r#","next_from_height":{}"#, next.height))
                    .unwrap_or_default();
                format!(
                    r#"{{"blocks":[{{"height":{},"start_index":{},"leaves":["{}"],"root":"{}"}}]{}}}"#,
                    block.height, block.start_index, block.leaf, block.root, next_from_height
                )
            }
        } else {
            r#"{"tree":null}"#.to_string()
        }
    }

    fn mock_tree_blocks(leaves: &[String]) -> (Option<String>, Vec<MockTreeBlock>) {
        let mut server = vote_commitment_tree::MemoryTreeServer::empty();
        let mut blocks = Vec::new();

        for (idx, leaf_b64) in leaves.iter().enumerate() {
            let leaf_bytes = base64::engine::general_purpose::STANDARD
                .decode(leaf_b64)
                .unwrap();
            let leaf_bytes: [u8; 32] = leaf_bytes.try_into().unwrap();
            let leaf = vote_commitment_tree::MerkleHashVote::from_bytes(&leaf_bytes).unwrap();
            let height = (idx + 1) as u32;
            server.append(leaf.inner()).unwrap();
            server.checkpoint(height).unwrap();
            let root = vote_commitment_tree::MerkleHashVote::from_fp(server.root());
            blocks.push(MockTreeBlock {
                height,
                start_index: idx,
                leaf: leaf_b64.clone(),
                root: base64::engine::general_purpose::STANDARD.encode(root.to_bytes()),
            });
        }

        let latest_root = blocks.last().map(|block| block.root.clone());
        (latest_root, blocks)
    }

    fn query_u32(path: &str, key: &str) -> Option<u32> {
        path.split('?').nth(1)?.split('&').find_map(|pair| {
            let (name, value) = pair.split_once('=')?;
            (name == key).then(|| value.parse().ok()).flatten()
        })
    }

    fn fp_one_base64() -> String {
        "AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=".to_string()
    }

    /// Seeds the commitment and leaf position that a real confirmed delegation
    /// persists in separate proof-generation and confirmation steps.
    fn store_test_confirmed_van(
        db: &zcash_voting::storage::VotingDb,
        round_id: &str,
        bundle_index: u32,
        position: u32,
    ) {
        let commitment = base64::engine::general_purpose::STANDARD
            .decode(fp_one_base64())
            .unwrap();
        db.conn()
            .execute(
                "UPDATE bundles SET gov_comm = ?1
                 WHERE round_id = ?2 AND wallet_id = ?3 AND bundle_index = ?4",
                rusqlite::params![
                    commitment,
                    round_id,
                    db.wallet_id(),
                    i64::from(bundle_index)
                ],
            )
            .unwrap();
        fixture_van_position(db, round_id, bundle_index, position);
    }
}
