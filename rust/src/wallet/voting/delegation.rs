//! Delegation stages for the FRB boundary, driven by the SDK pipeline.
//!
//! `zcash_voting::DelegationPipeline` owns note selection, bundle setup,
//! witnesses, PIR warm-up with endpoint failover, proving, and signing. Vizor
//! keeps only what the SDK deliberately leaves to the host: the lightwalletd
//! anchor fetched over the wallet's network route, the wallet-database opener,
//! the seed-owning signer, and the choice of PIR transport.
//!
//! PIR warm-up and proof fetches follow the selected wallet network route.
//! A selected but unavailable Tor route must never fall back to direct HTTP.

use std::sync::Arc;

use zcash_voting::config::PirLayout;
pub use zcash_voting::delegate::DelegationProgress;
use zcash_voting::delegate::{DelegationLwdInputs, DelegationProofStatus};
use zcash_voting::precompute::SnapshotBundlePrecomputeReport;
use zcash_voting::round::BundleLayout;
use zcash_voting::selection::select_notes_with_wallet_db;
pub use zcash_voting::VotingEligibilityReport;
use zcash_voting::{
    BundlePolicy, DelegationPipeline, NoopProgressReporter, VotingError, VotingHotkey,
    WalletDbOpener,
};

use zcash_client_backend::data_api::{Account, WalletRead};

use crate::wallet::keys::{hardware_signer_kind, parse_account_uuid, HardwareSignerKind};
use crate::wallet::sync::open_wallet_db_for_read;
use crate::wallet::voting::network::{open_voting_wallet_db, wallet_network, VotingWalletDb};

use super::db::open_voting_db;
use super::network_clients::pir_fleet;
use super::observability;
use super::transport::fetch_snapshot_tree_state;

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

/// Round inputs every delegation stage needs.
#[derive(Clone, Debug)]
pub struct RoundInputs {
    pub db_path: String,
    pub account_uuid: String,
    pub lightwalletd_url: String,
    pub network: zcash_voting::Network,
    pub round_params: zcash_voting::wire::VotingRoundParams,
    pub round_name: String,
    pub session_json: Option<String>,
    pub bundle_policy: BundlePolicy,
}

/// Opens the wallet database for reads through Vizor's busy-timeout settings.
pub struct VizorWalletDbOpener {
    db_path: String,
    network: zcash_voting::Network,
}

impl WalletDbOpener for VizorWalletDbOpener {
    type Conn = rusqlite::Connection;
    type Params = crate::wallet::network::WalletNetwork;
    type Clock = zcash_voting::backend::zcash_client_sqlite::util::SystemClock;
    type Rng = voting_crypto_deps::rand::rngs::OsRng;

    fn open_for_read(&self) -> Result<VotingWalletDb, VotingError> {
        open_voting_wallet_db(&self.db_path, self.network)
            .map_err(|message| VotingError::Storage { message })
    }
}

pub type VizorDelegationPipeline = DelegationPipeline<VizorWalletDbOpener>;

/// Binds the SDK pipeline for `inputs`, fetching the snapshot anchor over the
/// wallet's network route first.
pub async fn open_pipeline(
    inputs: &RoundInputs,
    hotkey: Option<VotingHotkey>,
) -> Result<Arc<VizorDelegationPipeline>, VotingError> {
    open_pipeline_with_snapshot_error(inputs, hotkey, internal).await
}

/// Lets callers distinguish a snapshot transport failure from an invalid
/// saved delegation when deciding whether the voter can try again.
pub(crate) async fn open_pipeline_with_snapshot_error<E: From<VotingError>>(
    inputs: &RoundInputs,
    hotkey: Option<VotingHotkey>,
    snapshot_error: impl FnOnce(String) -> E,
) -> Result<Arc<VizorDelegationPipeline>, E> {
    zcash_voting::validate_round_params(&inputs.round_params)
        .map_err(|error| invalid_input(format!("Invalid voting round params: {error}")))?;
    let tree_state = fetch_snapshot_tree_state(
        &inputs.lightwalletd_url,
        inputs.round_params.snapshot_height,
    )
    .await
    .map_err(snapshot_error)?;
    let lwd = DelegationLwdInputs::from_anchor_tree_state(
        inputs.network,
        inputs.round_params.clone(),
        &inputs.round_name,
        &tree_state,
    )?;
    let voting_db = open_voting_db(&inputs.db_path, &inputs.account_uuid)?;
    let opener = VizorWalletDbOpener {
        db_path: inputs.db_path.clone(),
        network: inputs.network,
    };
    let wallet = open_wallet_db_for_read(&inputs.db_path, wallet_network(inputs.network))
        .map_err(|message| VotingError::Storage { message })?;
    let account_id = parse_account_uuid(&inputs.account_uuid).map_err(invalid_input)?;
    let account = wallet
        .get_account(account_id)
        .map_err(|error| internal(format!("Read voting account: {error}")))?
        .ok_or_else(|| invalid_input("Voting account not found"))?;
    let is_ledger = hardware_signer_kind(account.source()) == Some(HardwareSignerKind::Ledger);
    drop(wallet);
    let pipeline = DelegationPipeline::new(
        voting_db,
        opener,
        lwd,
        &inputs.account_uuid,
        hotkey,
        inputs.bundle_policy,
        inputs.session_json.as_deref(),
    )?;
    // Ledger needs a recoverable hotkey output and a printable ASCII memo.
    // Keep account-OVK recovery disabled for software and Keystone accounts.
    Ok(Arc::new(if is_ledger {
        pipeline.with_ledger_output_review()
    } else {
        pipeline
    }))
}

async fn blocking<T: Send + 'static>(
    label: &'static str,
    work: impl FnOnce() -> Result<T, VotingError> + Send + 'static,
) -> Result<T, VotingError> {
    tokio::task::spawn_blocking(work)
        .await
        .map_err(|error| internal(format!("{label} task failed: {error}")))?
}

/// Runs proving work on a dedicated large-stack thread.
async fn proving<T: Send + 'static>(
    label: &'static str,
    work: impl FnOnce() -> Result<T, VotingError> + Send + 'static,
) -> Result<T, VotingError> {
    const PROVING_STACK_BYTES: usize = 64 * 1024 * 1024;
    let (tx, rx) = tokio::sync::oneshot::channel();
    std::thread::Builder::new()
        .name(format!("voting-{label}"))
        .stack_size(PROVING_STACK_BYTES)
        .spawn(move || {
            let _ = tx.send(work());
        })
        .map_err(|error| internal(format!("failed to spawn {label} thread: {error}")))?;
    rx.await
        .map_err(|_| internal(format!("{label} thread exited without a result")))?
}

/// Start process-lifetime Halo2 proving-key warm-up if it has not started yet.
pub fn start_proving_cache_warmup() {
    report_proving_pool_width();
    zcash_voting::start_proving_cache_warmup();
}

/// Records how wide a pool the SDK will prove on, once per process.
///
/// halo2 evaluates commitments through its prepared tables only on pools of at
/// most eight effective threads (ten for `K = 11` on AArch64 macOS), falling
/// back to the planned multiexp past that. Whether those tables were *built*
/// is a property of the build and is the same everywhere; whether they are
/// *used* depends on this number, which is the part that varies by device.
///
/// The SDK's default `ProvingPolicy` takes its worker count from
/// `available_parallelism` and Vizor never calls `configure_proving_runtime`,
/// so that is the width reported. Revisit if Vizor ever sets a policy.
fn report_proving_pool_width() {
    static REPORTED: std::sync::Once = std::sync::Once::new();

    REPORTED.call_once(|| match std::thread::available_parallelism() {
        Ok(width) => log::info!(
            "voting: proving pool width {width}; halo2 uses prepared \
             commitment tables at 8 or fewer"
        ),
        Err(error) => log::warn!("voting: could not read proving pool width: {error}"),
    });
}

/// Select notes and create/reuse delegation bundle rows for a round.
///
/// **Participation exclusions are deliberately not applied here.** The note
/// set has to be derived identically everywhere it is derived, and the SDK
/// derives it again on its own: `prepare_delegation_bundle`, reached through
/// the round session while proving, re-plans from an unfiltered selection and
/// then calls `require_bundle_notes` against the rows this persisted. A plan
/// stored from a filtered set fails that check outright — "notes do not match
/// persisted setup" — so filtering only here would break delegation for
/// exactly the wallets the filter exists for.
///
/// `participation::filter_notes` therefore stays unused by planning until the
/// SDK can filter its own selection. See `docs/voting-participation.md`.
pub async fn setup_delegation_bundles(inputs: RoundInputs) -> Result<BundleLayout, VotingError> {
    let pipeline = open_pipeline(&inputs, None).await?;
    blocking("bundle setup", move || {
        observability::report(
            "setup_delegation_bundles",
            pipeline.setup_bundles_with_report(observability::options()),
        )
    })
    .await
}

/// Select notes and check whether a wallet can vote without persisting bundles.
///
/// Eligibility failures carry the snapshot height so the app can say which
/// block the check was made at.
pub async fn check_voting_eligibility(
    inputs: RoundInputs,
) -> Result<VotingEligibilityReport, VotingError> {
    let snapshot_height = inputs.round_params.snapshot_height;
    let pipeline = open_pipeline(&inputs, None).await?;
    blocking("eligibility", move || {
        // Unfiltered for the same reason as bundle setup: this has to describe
        // the plan the round will actually derive.
        pipeline
            .eligibility()
            .map_err(|error| error.with_snapshot_height(snapshot_height))
    })
    .await
}

/// Persist the snapshot-stable bundle plan and warm PIR for every bundle.
pub async fn precompute_snapshot_bundles(
    inputs: RoundInputs,
    pir_server_url: &str,
    pir_layout: PirLayout,
) -> Result<SnapshotBundlePrecomputeReport, VotingError> {
    start_proving_cache_warmup();
    let fleet = pir_fleet(&[pir_server_url.to_string()], pir_layout)?;
    let pipeline = open_pipeline(&inputs, None).await?;
    let network = inputs.network;
    let bundle_policy = inputs.bundle_policy;
    blocking("snapshot bundle precompute", move || {
        pipeline.ensure_round()?;
        let notes = pipeline.select_notes()?;
        let round_id = pipeline.round_id().to_string();
        fleet.with_failover(|session| {
            observability::report(
                "precompute_snapshot_bundles",
                zcash_voting::precompute::precompute_snapshot_bundles_with_report(
                    &pipeline.voting_db(),
                    &round_id,
                    &notes,
                    bundle_policy,
                    session,
                    network,
                    observability::options(),
                ),
            )
        })
    })
    .await
}

/// Prepare and persist ZKP1 for a software or Keystone bundle without signing.
///
/// Returns `true` when this call generated the proof and `false` when a
/// persisted proof was reused.
pub async fn precompute_delegation_proof(
    inputs: RoundInputs,
    pir_server_urls: &[String],
    pir_layout: PirLayout,
    hotkey: VotingHotkey,
    bundle_index: u32,
) -> Result<bool, VotingError> {
    let fleet = pir_fleet(pir_server_urls, pir_layout)?;
    let pipeline = open_pipeline(&inputs, Some(hotkey)).await?;
    let status = proving("delegation-proof", move || {
        observability::report(
            "precompute_delegation_proof",
            pipeline.ensure_proof_with_report(
                bundle_index,
                &fleet,
                &NoopProgressReporter,
                observability::options(),
            ),
        )
    })
    .await?;
    Ok(matches!(status, DelegationProofStatus::Generated))
}

/// Outcome of the bundle-independent background PIR proof cache warm-up.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PirCacheWarmupOutcome {
    pub note_count: u32,
    pub cached_count: u32,
    pub fetched_count: u32,
    pub served_root: Vec<u8>,
    /// Always `0` on this crate pin: the SDK prunes internally without a count.
    pub pruned_count: u32,
}

/// Warms the bundle-independent PIR proof cache for the account's eligible
/// notes at `snapshot_height`.
pub async fn warm_pir_proof_cache(
    db_path: &str,
    account_uuid: &str,
    lightwalletd_url: &str,
    network: zcash_voting::Network,
    snapshot_height: u64,
    pir_server_url: &str,
    pir_layout: PirLayout,
) -> Result<PirCacheWarmupOutcome, VotingError> {
    let fleet = pir_fleet(&[pir_server_url.to_string()], pir_layout)?;
    let anchor_tree_state = fetch_snapshot_tree_state(lightwalletd_url, snapshot_height)
        .await
        .map_err(|error| internal(format!("voting note selection failed: {error}")))?;
    let db_path = db_path.to_string();
    let account_uuid = account_uuid.to_string();
    blocking("PIR proof cache warm-up", move || {
        let voting_db = open_voting_db(&db_path, &account_uuid)?;
        let wallet_db = open_voting_wallet_db(&db_path, network)
            .map_err(|message| VotingError::Storage { message })?;
        let selected = select_notes_with_wallet_db(
            &wallet_db,
            network,
            &account_uuid,
            snapshot_height,
            anchor_tree_state,
        )?;
        let notes = selected.voting_note_infos();
        let note_count = u32::try_from(notes.len())
            .map_err(|_| internal("selected note count does not fit in u32"))?;
        let bundle_policy = zcash_voting::recoverable_bundle_policy_v1();
        let result = fleet.with_failover(|session| {
            observability::report(
                "warm_pir_proof_cache",
                zcash_voting::precompute::precompute_pir_proofs_with_report(
                    &voting_db,
                    &notes,
                    bundle_policy,
                    network,
                    session,
                    observability::options(),
                ),
            )
        })?;
        Ok(PirCacheWarmupOutcome {
            note_count,
            cached_count: result.cached_count,
            fetched_count: result.fetched_count,
            served_root: result.served_root,
            pruned_count: 0,
        })
    })
    .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{Read, Write},
        net::TcpListener,
        thread,
        time::{Duration, Instant},
    };

    #[test]
    fn delegation_reads_the_wallet_testnet_fork_height() {
        use crate::wallet::network::configure_testnet_nu9_activation_height;
        use zcash_protocol::consensus::{NetworkUpgrade, Parameters};

        let file = tempfile::NamedTempFile::new().unwrap();
        let opener = VizorWalletDbOpener {
            db_path: file.path().to_str().unwrap().to_owned(),
            network: zcash_voting::Network::Testnet,
        };
        zcash_client_sqlite::wallet::init::init_wallet_db(
            &mut opener.open_for_read().unwrap(),
            None,
        )
        .unwrap();
        let height = || {
            opener
                .open_for_read()
                .unwrap()
                .params()
                .activation_height(NetworkUpgrade::Nu9)
        };
        assert_eq!(height(), None);
        configure_testnet_nu9_activation_height(4_795_153).unwrap();
        assert_eq!(height(), Some(4_795_153.into()));
    }

    #[test]
    fn pir_fleet_rechecks_route_and_never_falls_back_when_tor_fails() {
        let _policy = crate::network_privacy::test_route_policy::lock_route_policy();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let fleet = pir_fleet(
            &[format!("http://{}", listener.local_addr().unwrap())],
            PirLayout {
                pir_depth: 19,
                tier0_layers: 12,
                tier1_layers: 7,
                poly_len: 4096,
            },
        )
        .unwrap();

        // Reuse a fleet created in direct mode: the policy is selected at each
        // request, including when a warm-up outlives a settings change.
        for tor_failed in [false, true, false] {
            if tor_failed {
                crate::network_privacy::begin_tor_enable();
                crate::network_privacy::fail_tor_enable();
            } else {
                crate::network_privacy::disable_tor();
            }
            let server_listener = listener.try_clone().unwrap();
            let server = thread::spawn(move || {
                let deadline = Instant::now() + Duration::from_secs(2);
                while Instant::now() < deadline {
                    match server_listener.accept() {
                        Ok((mut stream, _)) => {
                            // On macOS the accepted socket can inherit the listener's nonblocking mode.
                            stream.set_nonblocking(false).unwrap();
                            stream
                                .set_read_timeout(Some(Duration::from_secs(1)))
                                .unwrap();
                            let mut request = [0; 2048];
                            let count = stream.read(&mut request).unwrap();
                            assert!(request[..count].starts_with(b"GET /root "));
                            // End the real PIR handshake deterministically without
                            // constructing cryptographic server fixtures.
                            stream.write_all(b"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").unwrap();
                            return true;
                        }
                        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                            thread::sleep(Duration::from_millis(5));
                        }
                        Err(error) => panic!("accept failed: {error}"),
                    }
                }
                false
            });
            let error = fleet.connect().err().expect("handshake must fail");
            assert!(
                matches!(error, VotingError::PirUnavailable { .. }),
                "{error}"
            );
            assert_eq!(server.join().unwrap(), !tor_failed);
        }
    }
}
