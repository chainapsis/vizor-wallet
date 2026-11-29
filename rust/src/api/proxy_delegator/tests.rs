//! Boundary checks for the delegator bridge on a real voting sidecar: one
//! happy path per call, the view mapping, and what Vizor owns (the
//! pending-round scan). zcash_voting's own tests cover the rules behind
//! each call.

use ff::PrimeField;
use pasta_curves::group::{Group, GroupEncoding};
use pasta_curves::pallas;
use zcash_vote_delegate::DelegateAddress;
use zcash_voting::governance::{construct_van, BALLOT_DIVISOR};
use zcash_voting::session::Decision;
use zcash_voting::storage::queries;
use zcash_voting::types::{Network, VotingHotkey};
use zcash_voting::wire::{
    DelegateBallotKind, DelegateBallotView, ProxyDelegateChoice, ProxyDelegationStage,
    VotingRoundParams,
};

use super::*;

/// The round under test.
const ROUND_ID: &str = "0101010101010101010101010101010101010101010101010101010101010101";
/// The account whose sidecar is seeded.
const ACCOUNT: &str = "550e8400-e29b-41d4-a716-446655440000";
/// The round's vote end.
const VOTE_END: u64 = 100_000;
/// The round's proposal ids.
const ROSTER: [u32; 1] = [1];

/// A sidecar beside a temporary wallet database whose round has bundles
/// `0, 1, …` holding `weights` whole ballots each, registered to the round
/// hotkey [`Sidecar::hotkey`], with every [`ROSTER`] proposal answered.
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
            queries::insert_round(
                &conn,
                ACCOUNT,
                Network::Testnet,
                &VotingRoundParams {
                    vote_round_id: ROUND_ID.to_owned(),
                    snapshot_height: 1_000,
                    ea_pk: pallas::Point::generator().to_bytes().to_vec(),
                    nc_root: vec![0xAA; 32],
                    nullifier_imt_root: vec![0xBB; 32],
                },
                None,
            )
            .unwrap();
            for (bundle_index, _) in weights.iter().enumerate() {
                queries::insert_bundle(&conn, ROUND_ID, ACCOUNT, bundle_index as u32, &[]).unwrap();
            }
        }
        for proposal_id in ROSTER {
            db.set_ballot_intent(ROUND_ID, proposal_id, Decision::Skipped, 2)
                .unwrap();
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

    /// [`preview_proxy_allocation`] of [`request`] at [`early`].
    fn preview(&self) -> Result<ProxyAllocationPreview, ProxyDelegationError> {
        let (now, start, end) = early();
        preview_proxy_allocation(
            self.db_path.clone(),
            ACCOUNT.to_owned(),
            request(),
            now,
            start,
            end,
        )
    }

    /// [`commit_proxy_allocation`] of [`request`] at [`early`].
    fn commit(
        &self,
        confirmed: &ProxyAllocationPreview,
        checks: Vec<DelegateCheck>,
    ) -> Result<(), ProxyDelegationError> {
        let (now, start, end) = early();
        commit_proxy_allocation(
            self.db_path.clone(),
            ACCOUNT.to_owned(),
            request(),
            confirmed.clone(),
            checks,
            now,
            start,
            end,
            ROSTER.to_vec(),
            self.hotkey.clone(),
        )
    }

    /// [`proxy_allocation_status`] from the ballot list `ballots` in
    /// `phase`.
    fn status(
        &self,
        ballots: &[u8],
        phase: ProxyRoundPhase,
    ) -> Result<Option<ProxyAllocationStatus>, ProxyDelegationError> {
        proxy_allocation_status(
            self.db_path.clone(),
            ACCOUNT.to_owned(),
            ROUND_ID.to_owned(),
            ballots.to_vec(),
            phase,
        )
    }

    /// [`proxy_delegation_progress`] from an empty ballot list.
    fn progress(&self) -> Result<Option<ProxyDelegationProgress>, ProxyDelegationError> {
        proxy_delegation_progress(
            self.db_path.clone(),
            ACCOUNT.to_owned(),
            ROUND_ID.to_owned(),
            b"{}".to_vec(),
            ProxyRoundPhase::Active,
        )
    }
}

/// A timing well before the round's last-moment window: now, the ceremony
/// start and the vote end.
fn early() -> (u64, Option<u64>, Option<u64>) {
    (10, Some(0), Some(VOTE_END))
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

/// Verdicts allowing both choices of [`request`].
fn allowed() -> Vec<DelegateCheck> {
    vec![DelegateCheck::Ok; 2]
}

/// The round's whole delegate ballot list as the REST API encodes it.
fn ballot_list(ballots: &[(u32, &[u32])]) -> Vec<u8> {
    use base64::{engine::general_purpose::STANDARD as BASE64, Engine as _};
    let round = BASE64.encode(hex::decode(ROUND_ID).unwrap());
    serde_json::to_vec(&serde_json::json!({
        "ballots": ballots
            .iter()
            .map(|(delegate_index, options)| serde_json::json!({
                "vote_round_id": round,
                "delegate_index": delegate_index,
                "options": options,
                "height": 12,
            }))
            .collect::<Vec<_>>(),
    }))
    .unwrap()
}

#[test]
fn a_previewed_plan_commits_once_and_reads_back_as_preparing() {
    let sidecar = Sidecar::with_bundle_weights(&[100, 50]);
    assert_eq!(
        sidecar.status(b"{}", ProxyRoundPhase::Active).unwrap(),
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

    sidecar.commit(&preview, allowed()).unwrap();

    let status = sidecar
        .status(b"{}", ProxyRoundPhase::Active)
        .unwrap()
        .unwrap();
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
    let progress = sidecar.progress().unwrap().unwrap();
    assert_eq!(progress.delegations, status.delegations);
}

#[test]
fn a_committed_allocation_owes_work() {
    let pending = |db_path: &str, accounts: &[&str]| {
        list_pending_proxy_rounds(
            db_path.to_owned(),
            accounts
                .iter()
                .map(|account| (*account).to_owned())
                .collect(),
        )
        .unwrap()
    };
    let empty = tempfile::tempdir().unwrap();
    let no_wallet = empty.path().join("wallet.db");
    let no_wallet = no_wallet.to_str().unwrap();
    assert!(pending(no_wallet, &[ACCOUNT]).is_empty());
    assert!(
        !VotingDb::wallet_sidecar_path(Path::new(no_wallet)).exists(),
        "no sidecar is created"
    );

    let sidecar = Sidecar::with_bundle_weights(&[100, 50]);
    assert!(
        pending(&sidecar.db_path, &[ACCOUNT]).is_empty(),
        "a round without an allocation owes nothing"
    );
    let preview = sidecar.preview().unwrap();
    sidecar.commit(&preview, allowed()).unwrap();
    assert_eq!(
        pending(&sidecar.db_path, &["", "another-account", ACCOUNT]),
        vec![ApiPendingShareRound {
            account_uuid: ACCOUNT.to_owned(),
            round_id: ROUND_ID.to_owned(),
            session_json: None,
        }]
    );
}

#[test]
fn each_delegate_s_ballot_reads_from_the_whole_round_list() {
    let sidecar = Sidecar::with_bundle_weights(&[100, 50]);
    let preview = sidecar.preview().unwrap();
    sidecar.commit(&preview, allowed()).unwrap();
    let list = ballot_list(&[(1, &[0, 1]), (3, &[1, 2]), (9, &[0, 0])]);
    let ballots = |status: ProxyAllocationStatus| -> Vec<_> {
        status
            .delegations
            .into_iter()
            .map(|view| (view.delegate_index, view.ballot))
            .collect()
    };

    let active = sidecar
        .status(&list, ProxyRoundPhase::Active)
        .unwrap()
        .unwrap();
    assert_eq!(
        ballots(active),
        vec![
            (
                3,
                DelegateBallotView {
                    kind: DelegateBallotKind::Submitted,
                    options: vec![1, 2],
                }
            ),
            (
                4,
                DelegateBallotView {
                    kind: DelegateBallotKind::NoBallotYet,
                    options: Vec::new(),
                }
            ),
        ]
    );
}

#[cfg(not(feature = "unstable-proxy-delegation"))]
#[test]
fn availability_is_unsupported_while_zcash_voting_is_dormant() {
    let sidecar = Sidecar::with_bundle_weights(&[100, 50]);
    let (now, start, end) = early();
    let availability = proxy_delegation_availability(
        sidecar.db_path.clone(),
        ACCOUNT.to_owned(),
        ROUND_ID.to_owned(),
        br#"{"proxy_delegation_version":1}"#.to_vec(),
        br#"{"round":{"proxy_delegation":{"enabled":true}}}"#.to_vec(),
        Some(br#"{"params":{}}"#.to_vec()),
        GovNullifierProof::Unspent,
        now,
        start,
        end,
    );
    assert!(!zcash_voting::proxy::PROXY_DELEGATION_ENABLED);
    assert_eq!(
        availability.unwrap(),
        ProxyAvailability {
            kind: zcash_voting::wire::ProxyAvailabilityKind::Unsupported,
            used_elsewhere: false,
        }
    );
}
