use super::*;
use crate::wallet::vault::{
    signing::governance_context::capture_and_decorate, synthetic_account_qr, synthetic_signer_for,
};
use serde_json::Value;
use vizor_vault_protocol::{signing_round::SigningRoundResponse, NetworkId};
use zcash_voting::{
    delegate::{DelegationKeys, LightwalletdBranchIdProvider, PreparedDelegationBundle},
    storage::{queries, VotingDb},
    Network, NoteInfo, VotingHotkey, VotingRoundParams,
};

fn bytes(v: &Value) -> Vec<u8> {
    hex::decode(v.as_str().unwrap()).unwrap()
}

// Public synthetic governance-bip39-v1 vectors from the pinned Vault SDK checkout.
// Restore the persisted setup, including the short bundle's actual padding.
fn fixture() -> (VotingDb, String, AccountExport, Vec<Member>) {
    fixture_for(AccountExport::decode(&synthetic_account_qr(NetworkId::Mainnet, false)).unwrap())
}

/// The fixture's round for `source`, the account of the synthetic vector.
fn fixture_for(source: AccountExport) -> (VotingDb, String, AccountExport, Vec<Member>) {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("src/wallet/vault/fixtures/governance-bip39-v1/mainnet-6-notes");
    let m: Value =
        serde_json::from_slice(&std::fs::read(root.join("manifest.json")).unwrap()).unwrap();
    let network = Network::Mainnet;
    let full = zcash_voting::backend::zcash_keys::keys::UnifiedFullViewingKey::decode(
        &network,
        &source.effective_watch_ufvk().unwrap(),
    )
    .unwrap();
    let fvk = full.orchard().unwrap();
    let hotkey =
        VotingHotkey::from_stored_secret(&bytes(&m["public_synthetic_hotkey_secret_hex"]), network)
            .unwrap();
    let db = VotingDb::open_in_memory().unwrap();
    let wallet = m["account_uuid"].as_str().unwrap();
    db.set_wallet_id(wallet);
    let params = VotingRoundParams {
        vote_round_id: m["round_id"].as_str().unwrap().into(),
        snapshot_height: m["snapshot_height"].as_u64().unwrap(),
        ea_pk: vec![1; 32],
        nc_root: vec![2; 32],
        nullifier_imt_root: vec![3; 32],
    };
    db.init_round(network, &params, None).unwrap();
    let name = m["round_name"].as_str().unwrap();
    let mut bundles = vec![];
    for b in m["bundles"].as_array().unwrap() {
        let index = b["bundle_index"].as_u64().unwrap() as u32;
        let p = &b["producer_binding"];
        let notes = p["real_notes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|n| NoteInfo {
                commitment: bytes(&n["commitment_hex"]),
                nullifier: bytes(&n["nullifier_hex"]),
                value: n["value_zatoshi"].as_u64().unwrap(),
                position: n["position"].as_u64().unwrap(),
                diversifier: bytes(&n["diversifier_hex"]),
                rho: bytes(&n["rho_hex"]),
                rseed: bytes(&n["rseed_hex"]),
                scope: n["scope"].as_u64().unwrap() as u32,
                ufvk_str: full.encode(&network).unwrap(),
            })
            .collect::<Vec<_>>();
        let producer = KeystoneSigningRequest {
            pczt_bytes: std::fs::read(root.join(format!("bundle-{index}.pczt"))).unwrap(),
            redacted_pczt_bytes: vec![],
            pczt_sighash: bytes(&b["pczt_sighash_hex"]),
            rk: bytes(&b["rk_hex"]),
            action_index: 0,
            display_memo: b["display_memo"].as_str().unwrap().into(),
            eligible_weight_zatoshi: b["eligible_weight_zatoshi"].as_u64().unwrap(),
            delegated_weight_zatoshi: b["delegated_weight_zatoshi"].as_u64().unwrap(),
            bundle_count: 2,
            bundle_index: index,
        };
        let pad: Vec<u8> = p["padding_openings"]
            .as_array()
            .unwrap()
            .iter()
            .flat_map(|n| [bytes(&n["rho_hex"]), bytes(&n["rseed_hex"])].concat())
            .collect();
        let cmx: Vec<u8> = p["padded_commitments_hex"]
            .as_array()
            .unwrap()
            .iter()
            .flat_map(bytes)
            .collect();
        let conn = db.conn();
        queries::insert_bundle_notes(&conn, &params.vote_round_id, wallet, index, &notes).unwrap();
        conn.execute("UPDATE bundles SET delegation_pczt=?4,pczt_sighash=?5,rk=?6,padded_note_secrets=?7,padded_note_data=?8,van_comm_rand=?9,rho_signed=?10,gov_comm=?11 WHERE round_id=?1 AND wallet_id=?2 AND bundle_index=?3",rusqlite::params![params.vote_round_id,wallet,index,producer.pczt_bytes,producer.pczt_sighash,producer.rk,pad,cmx,bytes(&p["van_blinding_hex"]),bytes(&p["rho_signed_hex"]),bytes(&p["van_commitment_hex"])]).unwrap();
        drop(conn);
        let prepared = PreparedDelegationBundle {
            round_id: params.vote_round_id.clone(),
            round_params: params.clone(),
            bundle_index: index,
            layout: serde_json::from_value(m["layout"].clone()).unwrap(),
            bundle_note_infos: notes,
            delegation_keys: DelegationKeys::with_voting_hotkey(
                fvk.to_bytes().to_vec(),
                &hotkey,
                *source.seed_fingerprint(),
                0,
                name.into(),
            )
            .unwrap(),
            branch_id_provider: LightwalletdBranchIdProvider::for_height(
                network,
                params.snapshot_height,
            )
            .unwrap(),
            anchor_tree_state_bytes: vec![],
            network,
            round_name: name.into(),
        };
        bundles.push((prepared, producer));
    }
    let members = bundles
        .into_iter()
        .map(|(prepared, producer)| {
            let mapping = capture_and_decorate(
                &db,
                wallet,
                &prepared,
                &producer,
                fvk,
                hotkey.raw_orchard_address(),
            )
            .unwrap();
            Member { producer, mapping }
        })
        .collect();
    (db, params.vote_round_id, source, members)
}

pub(crate) fn attempt() {
    exercise(round_limits::MEMBERS);
}

fn exercise(limit: usize) {
    let (db, id, source, members) = fixture();
    let requests = build_plan(&source, &members, VaultRequestQrProfile::Mobile, limit).unwrap();
    assert_eq!(requests.len(), if limit == 1 { 2 } else { 1 });
    let mut previous = None::<Vec<u8>>;
    for request in requests {
        let signer = synthetic_signer_for(NetworkId::Mainnet);
        let identity = signer.process_viewing_identity().unwrap();
        let fvk = source
            .signing_account_context()
            .unwrap()
            .account_context()
            .orchard_fvk_bytes();
        assert!(!request.bytes.windows(fvk.len()).any(|bytes| bytes == fvk));
        let req = SigningRoundRequest::decode(&request.bytes).unwrap();
        let prepared = identity
            .prepare_signing_request(
                policy::round(&req).unwrap(),
                req,
                SigningRoundLimits::for_signing_request().unwrap(),
            )
            .unwrap();
        let binding = prepared.review().binding();
        assert_eq!(
            request.prepare(&source).unwrap().review().binding(),
            binding
        );
        let op = prepared.approve(binding).unwrap();
        let lease = *op.lease_bytes();
        let result = signer
            .finish_signing_round_authorized(op, &lease, &identity)
            .unwrap();
        let response = result.canonical_response();
        assert_eq!(
            SigningRoundResponse::decode(response)
                .unwrap()
                .aggregate_review_hash()
                .as_bytes(),
            binding.as_bytes()
        );
        if let Some(stale) = previous.as_ref() {
            assert!(request.extract(&source, &members, stale).is_err());
        }
        previous = Some(response.to_vec());
        let mut signatures = request.extract(&source, &members, response).unwrap();
        assert_eq!(signatures.len(), request.range.len());
        assert_eq!(
            db.store_keystone_signatures_batch(&id, &signatures)
                .unwrap()
                .inserted,
            signatures.len() as u32
        );
        assert_eq!(
            db.store_keystone_signatures_batch(&id, &signatures)
                .unwrap()
                .already_present,
            signatures.len() as u32
        );
        signatures[0].rk[0] ^= 1;
        assert_eq!(store(&db, &id, &signatures), Err(VotingFailure::Conflict));
    }
}
#[test]
fn governance_voting_reproduces_review_hash_and_extracts_signatures() {
    attempt()
}

#[test]
fn governance_voting_checks_names_before_signing() {
    assert!(valid_round_name("Café"));
    for name in ["", "Cafe\u{301}", "hidden\u{200b}name", &"a".repeat(385)] {
        assert!(!valid_round_name(name));
    }
}

/// R16-127-1: request bytes carry note openings. The plan lends them from its
/// zeroizing buffer and the transport borrows them; no plain owned copy exists.
#[test]
fn governance_voting_request_is_lent_not_copied() {
    fn lent(plan: &VotingRoundPlan) -> Option<&[u8]> {
        plan.request().ok().map(|(bytes, ..)| bytes)
    }
    let _: fn(&[u8], VaultRequestQrProfile) -> _ = crate::api::vault_batch::round_transport;
    let _ = lent;
}

/// Drift item 21: Dart passes every pending bundle, and the SDK's plan bound
/// picks the first `MAX_PLAN_ORIGINALS`.
#[test]
fn governance_voting_plans_the_first_bundles_the_sdk_admits() {
    let pending: Vec<u32> = (0..=MAX_MEMBERS as u32).collect();
    assert_eq!(
        next_plan(pending.clone()),
        Some(pending[..MAX_MEMBERS].to_vec())
    );
    assert_eq!(next_plan(vec![7]), Some(vec![7]));
    assert_eq!(next_plan(vec![]), None);
    assert_eq!(next_plan(vec![2, 1]), None);
    assert_eq!(next_plan(vec![1, 1]), None);
}

#[test]
fn governance_voting_split_rounds_reject_the_previous_response() {
    exercise(1);
}

/// The governance fixture for `source`, the account Wallet scanned from a
/// Vault outside this process, signed there: each request's bytes go to
/// `sign`, which returns Vault's response. Extracts and stores every
/// signature, refuses the previous round's response, and returns how many
/// signatures were stored.
pub(crate) fn sign_externally(
    source: AccountExport,
    mut sign: impl FnMut(Vec<u8>) -> Vec<u8>,
) -> usize {
    let (db, id, source, members) = fixture_for(source);
    let requests = build_plan(
        &source,
        &members,
        VaultRequestQrProfile::Mobile,
        round_limits::MEMBERS,
    )
    .unwrap();
    let mut stored = 0;
    let mut previous = None::<Vec<u8>>;
    for request in requests {
        let response = sign(request.bytes.to_vec());
        if let Some(stale) = previous.as_ref() {
            assert!(request.extract(&source, &members, stale).is_err());
        }
        let signatures = request.extract(&source, &members, &response).unwrap();
        assert_eq!(signatures.len(), request.range.len());
        store(&db, &id, &signatures).unwrap();
        // The stored signatures are the ones the voting submission reloads.
        assert_eq!(
            db.store_keystone_signatures_batch(&id, &signatures)
                .unwrap()
                .already_present,
            signatures.len() as u32
        );
        stored += signatures.len();
        previous = Some(response);
    }
    stored
}
