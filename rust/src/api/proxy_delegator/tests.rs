//! Boundary checks for the delegator bridge on a real voting sidecar,
//! through a session as Dart opens one: one happy path per call and the
//! view mapping. zcash_voting's own tests cover the rules behind each call.

use ff::PrimeField;
use pasta_curves::group::{Group, GroupEncoding};
use pasta_curves::pallas;
use zcash_vote_delegate::{DelegateAddress, DelegateStatus, ProxyDelegateEntry};
use zcash_voting::governance::{construct_van, BALLOT_DIVISOR};
use zcash_voting::proxy::registry::{ProvenValue, RegistryProofRequest};
use zcash_voting::storage::queries;
use zcash_voting::types::{Network, VotingHotkey};
use zcash_voting::wire::{ProxyDelegateChoice, ProxyDelegationStage, VotingRoundParams};

use super::*;
use crate::api::voting::ApiVotingRoundContext;
use crate::api::voting_session::{
    open_voting_round_session, ApiProposalRosterEntry, ApiRoundSessionBinding,
};

/// The round under test.
const ROUND_ID: &str = "0101010101010101010101010101010101010101010101010101010101010101";
/// The account whose sidecar is seeded.
const ACCOUNT: &str = "550e8400-e29b-41d4-a716-446655440000";
/// The round's vote end for status reads.
const VOTE_END: u64 = 100_000;
/// How long a session's round runs from now: long enough that a call is
/// well before the last-moment window.
const VOTE_WINDOW: u64 = 30 * 24 * 60 * 60;
/// The round's one proposal, with two options.
const ROSTER: [ApiProposalRosterEntry; 1] = [ApiProposalRosterEntry {
    proposal_id: 1,
    num_options: 2,
}];

/// A sidecar beside a temporary wallet database whose round has bundles
/// `0, 1, …` holding `weights` whole ballots each, registered to the round
/// hotkey [`Sidecar::hotkey`].
struct Sidecar {
    _dir: tempfile::TempDir,
    db_path: String,
    /// The round hotkey's stored secret.
    hotkey: Vec<u8>,
}

impl Sidecar {
    /// Seeds the round and its bundles.
    fn with_bundle_weights(weights: &[u64]) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let db = db::open_voting_db(&db_path, ACCOUNT).unwrap();
        {
            let conn = db.conn();
            queries::insert_round(&conn, ACCOUNT, Network::Testnet, &round_params(), None).unwrap();
            for (bundle_index, _) in weights.iter().enumerate() {
                queries::insert_bundle(&conn, ROUND_ID, ACCOUNT, bundle_index as u32, &[]).unwrap();
            }
        }
        let sidecar = Self {
            _dir: dir,
            db_path,
            hotkey: crate::api::voting::generate_voting_hotkey("test".to_owned()).unwrap(),
        };
        for (bundle_index, &ballots) in weights.iter().enumerate() {
            sidecar.set_bundle_ballots(bundle_index as u32, ballots);
            sidecar.register(bundle_index as u32, ballots);
        }
        sidecar
    }

    /// Stores the registration of `bundle_index`, holding `ballots`, that
    /// the round hotkey reproduces: its VAN blinding, address index 0 and
    /// the VAN they commit to.
    fn register(&self, bundle_index: u32, ballots: u64) {
        let rand = pallas::Base::from(1_000 + u64::from(bundle_index)).to_repr();
        let target = VotingHotkey::from_stored_secret(&self.hotkey, Network::Testnet)
            .unwrap()
            .delegation_target();
        let (g_d_x, pk_d_x) = zcash_voting::action::derive_hotkey_x_coords_from_raw_address(
            target.raw_orchard_address(),
        )
        .unwrap();
        let van = construct_van(
            &g_d_x,
            &pk_d_x,
            ballots * BALLOT_DIVISOR,
            &hex::decode(ROUND_ID).unwrap(),
            &rand,
        )
        .unwrap();
        let db = db::open_voting_db(&self.db_path, ACCOUNT).unwrap();
        db.conn()
            .execute(
                "UPDATE bundles SET van_comm_rand = ?1, gov_comm = ?2, address_index = 0
                  WHERE round_id = ?3 AND wallet_id = ?4 AND bundle_index = ?5",
                (rand.to_vec(), van, ROUND_ID, ACCOUNT, bundle_index),
            )
            .unwrap();
    }

    /// Stores `ballots` whole ballots, plus a remainder planning drops, as
    /// `bundle_index`'s note total.
    fn set_bundle_ballots(&self, bundle_index: u32, ballots: u64) {
        let db = db::open_voting_db(&self.db_path, ACCOUNT).unwrap();
        let total = (ballots * BALLOT_DIVISOR + BALLOT_DIVISOR - 1) as i64;
        db.conn()
            .execute(
                "UPDATE bundles SET total_note_value = ?1
                  WHERE round_id = ?2 AND wallet_id = ?3 AND bundle_index = ?4",
                (total, ROUND_ID, ACCOUNT, bundle_index),
            )
            .unwrap();
    }

    /// A session over the sidecar bound to [`ROSTER`] and the round hotkey,
    /// in [`round_json`]'s round, which started now and runs for
    /// [`VOTE_WINDOW`].
    fn session(&self) -> VotingRoundSession {
        self.session_in(round_json())
    }

    /// [`Self::session`] in the round `session_json` describes.
    fn session_in(&self, session_json: String) -> VotingRoundSession {
        let now = unix_now_seconds(0);
        open_voting_round_session(
            ApiVotingRoundContext {
                db_path: self.db_path.clone(),
                account_uuid: ACCOUNT.to_owned(),
                network: "test".to_owned(),
                lightwalletd_url: "http://127.0.0.1:1".to_owned(),
                round_params: round_params(),
                round_name: "Proxy test".to_owned(),
                session_json: Some(session_json),
                max_real_notes_per_bundle: None,
                pir_layout: zcash_voting::config::PirLayout {
                    pir_depth: 19,
                    tier0_layers: 12,
                    tier1_layers: 7,
                    poly_len: 4096,
                },
            },
            ApiRoundSessionBinding {
                chain_endpoints: vec!["http://127.0.0.1:1".to_owned()],
                configured_helper_urls: Vec::new(),
                vote_tree_node_urls: Vec::new(),
                pir_server_urls: Vec::new(),
                proposals: ROSTER.to_vec(),
                ceremony_start_seconds: Some(now),
                vote_end_time_seconds: Some(now + VOTE_WINDOW),
                max_proof_concurrency: 1,
            },
            Some(self.hotkey.clone()),
            1,
        )
        .unwrap()
    }

    /// The session's preview of [`request`].
    fn preview(&self) -> Result<ProxyAllocationPreview, ProxyDelegationError> {
        futures::executor::block_on(self.session().proxy_preview(request()))
    }

    /// The session's commit of [`request`] with registry `evidence`,
    /// skipping the [`ROSTER`] proposal for the kept share.
    fn commit(
        &self,
        confirmed: &ProxyAllocationPreview,
        evidence: &str,
    ) -> Result<(), ProxyDelegationError> {
        futures::executor::block_on(self.session().proxy_commit(
            request(),
            confirmed.clone(),
            evidence.to_owned(),
            skip_roster(),
        ))
    }

    /// [`Self::commit`] once its evidence gave `proven`.
    fn commit_proven(
        &self,
        confirmed: &ProxyAllocationPreview,
        proven: &[ProvenRecord],
    ) -> Result<(), ProxyDelegationError> {
        self.session()
            .commit_proven(request(), confirmed.clone(), proven, skip_roster())
    }

    /// [`proxy_allocation_status`] from the ballot list `ballots`, in a
    /// closed round when `round_closed`, early in the round.
    fn status(
        &self,
        ballots: &[u8],
        round_closed: bool,
    ) -> Result<Option<ApiProxyAllocation>, ProxyDelegationError> {
        let (now, end) = early();
        proxy_allocation_status(
            self.db_path.clone(),
            ACCOUNT.to_owned(),
            ROUND_ID.to_owned(),
            Some(ballots.to_vec()),
            round_closed,
            now,
            end,
        )
    }
}

/// The round under test's parameters.
fn round_params() -> VotingRoundParams {
    VotingRoundParams {
        vote_round_id: ROUND_ID.to_owned(),
        snapshot_height: 1_000,
        ea_pk: pallas::Point::generator().to_bytes().to_vec(),
        nc_root: vec![0xAA; 32],
        nullifier_imt_root: vec![0xBB; 32],
    }
}

/// The round under test as `GET /round/{id}` holds it, with the proxy
/// flag.
fn round_json() -> String {
    use base64::Engine as _;
    serde_json::json!({
        "vote_round_id": base64::engine::general_purpose::STANDARD
            .encode(hex::decode(ROUND_ID).unwrap()),
        "proxy_delegation": { "enabled": true },
    })
    .to_string()
}

/// A status read's timing well before the vote end: now and the vote end.
fn early() -> (u64, Option<u64>) {
    (10, Some(VOTE_END))
}

/// Delegate `index`'s address, from fixed bytes.
fn delegate_address(index: u32) -> String {
    DelegateAddress::from_bytes([index as u8; 20]).encode()
}

/// Delegates 3 and 4 with half and a quarter of the weight, keeping the
/// rest.
fn request() -> ProxyAllocationRequest {
    let choice = |delegate_index: u32, percent_bps: u16| ProxyDelegateChoice {
        delegate_index,
        percent_bps,
        handle: format!("delegate{delegate_index}"),
        address: delegate_address(delegate_index),
    };
    ProxyAllocationRequest {
        round_id: ROUND_ID.to_owned(),
        choices: vec![choice(3, 5_000), choice(4, 2_500)],
    }
}

/// The kept share's answers: the [`ROSTER`] proposal skipped.
fn skip_roster() -> Vec<ApiBallotIntent> {
    vec![ApiBallotIntent {
        proposal_id: 1,
        skipped: true,
        choice: None,
    }]
}

/// Active registry entries holding both choices of [`request`], proven.
fn proven() -> Vec<ProvenRecord> {
    request()
        .choices
        .iter()
        .map(|choice| ProvenRecord {
            request: RegistryProofRequest {
                delegate_index: choice.delegate_index,
            },
            value: ProvenValue::Present(
                ProxyDelegateEntry {
                    index: choice.delegate_index,
                    address: DelegateAddress::decode(&choice.address).unwrap(),
                    handle: choice.handle.clone(),
                    proof_id: format!("17900000000000000{:02}", choice.delegate_index),
                    status: DelegateStatus::Active,
                    status_reason: 0,
                    registered_height: 10,
                }
                .encode(),
            ),
        })
        .collect()
}

#[test]
fn a_previewed_plan_commits_once_and_reads_back_as_preparing() {
    let sidecar = Sidecar::with_bundle_weights(&[100, 50]);
    assert_eq!(
        sidecar.status(b"{}", false).unwrap(),
        None,
        "nothing is committed yet"
    );
    let preview = sidecar.preview().unwrap();
    let delegated: Vec<_> = preview
        .delegations
        .iter()
        .map(|delegation| (delegation.delegate_index, delegation.ballots))
        .collect();
    assert_eq!(delegated, vec![(3, 75), (4, 38)]);
    assert_eq!(preview.kept_ballots, 37);
    assert!(!preview.single_share);

    // Evidence the bound network's anchor never signed proves no entry.
    assert_eq!(
        sidecar.commit(&preview, "{}").unwrap_err().kind,
        ProxyDelegationErrorKind::CannotVerify
    );
    assert_eq!(sidecar.status(b"{}", false).unwrap(), None);
    sidecar.commit_proven(&preview, &proven()).unwrap();

    let status = sidecar.status(b"{}", false).unwrap().unwrap();
    assert_eq!(status.kept_ballots, 37);
    let views: Vec<_> = status
        .delegations
        .iter()
        .map(|view| {
            (
                view.delegate_index,
                view.handle.as_str(),
                view.ballots,
                view.stage,
            )
        })
        .collect();
    assert_eq!(
        views,
        vec![
            (3, "delegate3", 75, ProxyDelegationStage::Preparing),
            (4, "delegate4", 38, ProxyDelegationStage::Preparing),
        ]
    );
    assert_eq!(status.outcome, ProxyAllocationOutcome::Preparing);
}

#[test]
fn a_round_offers_delegation_only_with_its_flag() {
    let sidecar = Sidecar::with_bundle_weights(&[100]);
    let offered = |round: String| {
        futures::executor::block_on(sidecar.session_in(round).proxy_offered()).unwrap()
    };
    assert!(offered(round_json()));
    let mut without_flag: serde_json::Value = serde_json::from_str(&round_json()).unwrap();
    without_flag
        .as_object_mut()
        .unwrap()
        .remove("proxy_delegation")
        .unwrap();
    assert!(!offered(without_flag.to_string()));
}
