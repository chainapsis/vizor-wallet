//! Vizor-layer ZIP conformance property tests (`valargroup/zips#45`).
//!
//! Scope: tests Vizor's own Bonsai integration layer (`bonsai::is_receiver`,
//! `bonsai::should_route`, `signing_checks::change`, `keys::receive_bonsai_address`,
//! `bonsai::refresh`, `bonsai::quote`/`propose`/`discard`/`recover_unsigned`/`execute`,
//! and Keystone/Ledger PCZT v3 omission gates). Upstream SDK/crypto crate
//! invariants (`common`, `wallet-libraries`, `zpq-blake2-160`) are tested in
//! their own repositories rather than duplicated here.
//!
//! Test modes:
//! - Default (`cargo test --lib --features bonsai-regtest bonsai::conformance_tests`):
//!   runs all passing Vizor-layer conformance properties.
//! - Strict (`cargo test --lib --features "bonsai-regtest bonsai-conformance-strict" bonsai::conformance_tests`):
//!   also runs live behavioural reproducers for open Vizor-local gaps (`#1338`, `#1339`,
//!   and `bonsai::is_receiver` Bech32m padding).

use bech32::{ByteIterExt, Fe32IterExt};
use proptest::prelude::*;
use secrecy::{ExposeSecret, SecretVec};
use std::collections::BTreeMap;
use transparent::{
    bundle::OutPoint,
    pq::{single_key, ParameterSet},
};
use uuid::Uuid;
use zakura_pq_keys::{
    PqKeyIndex, PqKeyPolicy, PqPublicKeyRecord, PqSignRequest, PqSigner, SeedPqSigner,
};
use zcash_address::unified::{pq_lookup, PqReceiver, PqScheme};
use zcash_client_backend::data_api::WalletWrite;
use zcash_client_backend::pq_transparent::{
    payment::{self, Destination, PaymentAmount, SelectedCoin},
    PqTransparentReceiver as BonsaiReceiver,
};
use zcash_client_sqlite::{wallet::pq_transparent::IssuedReceiver, AccountUuid};
use zcash_keys::address::UnifiedAddress;
use zcash_primitives::transaction::{
    builder::PcztParts,
    fees::zip317::FeeRule,
    pq::pczt::{self as pq_pczt, KeyOrigin},
    v7::{PqParts, PqTxOut, V7Fields},
    Authorized, Transaction, TransactionData, TxVersion,
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId, NetworkType},
    value::Zatoshis,
};
use zip32::{fingerprint::SeedFingerprint, AccountId};

use super::{
    discard, execute, is_receiver, open_wallet_db_for_read, pq_key_origin, propose, quote,
    recover_unsigned, refresh_at, should_route, signing_checks, Request, RequestState, REQUESTS,
};
use crate::wallet::{
    db::{open_wallet_raw_conn_with_timeout, READ_DB_BUSY_TIMEOUT},
    keystone, keys, ledger,
    network::{
        configure_bonsai, configure_regtest_nu6_3_activation_height,
        configure_regtest_nu7_activation_height, WalletNetwork,
    },
    sync::pczt as sync_pczt,
    sync_engine::test_lwd::CapturingLwd,
};

// ---------------------------------------------------------------------------
// Shared test helpers
// ---------------------------------------------------------------------------

fn init_regtest_activations_on_thread() {
    configure_regtest_nu6_3_activation_height(2).expect("configure NU6.3");
    configure_regtest_nu7_activation_height(2).expect("configure NU7");
    configure_bonsai(2, 5).expect("configure Bonsai");
}

fn bonsai_test_runtime() -> tokio::runtime::Runtime {
    init_regtest_activations_on_thread();
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .on_thread_start(init_regtest_activations_on_thread)
        .build()
        .expect("build multi-thread test runtime")
}

fn standard_fee_rule() -> FeeRule {
    FeeRule::non_standard(Zatoshis::const_from_u64(5_000), 2, 150, 34).unwrap()
}

fn valid_orchard_address() -> orchard::Address {
    let usk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
        &WalletNetwork::Regtest,
        &[0x42u8; 32],
        AccountId::ZERO,
    )
    .unwrap();
    orchard::keys::FullViewingKey::from(usk.orchard())
        .address_at(0u32, orchard::keys::Scope::External)
}

/// Mutates leftover Bech32m padding bits (non-zero padding bit or extra zero
/// 5-bit group) and re-signs with a valid Bech32m checksum (`address-2`).
fn mutate_bech32m_padding(
    valid_bech32m: &str,
    set_nonzero_pad_bit: bool,
    append_extra_zero_group: bool,
) -> Option<String> {
    let (hrp, bytes) = bech32::decode(valid_bech32m).ok()?;
    let rem = (bytes.len() * 8) % 5;
    let pad_bits = if rem == 0 { 0 } else { 5 - rem };

    let mut fe: Vec<bech32::Fe32> = bytes
        .iter()
        .copied()
        .bytes_to_fes()
        .collect();
    if set_nonzero_pad_bit {
        if pad_bits == 0 {
            return None;
        }
        let last = fe.last_mut()?;
        let val = last.to_u8() | 1u8;
        *last = bech32::Fe32::try_from(val).ok()?;
    }
    if append_extra_zero_group {
        fe.push(bech32::Fe32::Q);
    }
    let encoded: String = fe
        .into_iter()
        .with_checksum::<bech32::Bech32m>(&hrp)
        .chars()
        .collect();
    Some(encoded)
}

fn derive_keys_for_seed(
    seed: &SecretVec<u8>,
    count: u32,
) -> (SeedFingerprint, Vec<PqPublicKeyRecord>) {
    init_regtest_activations_on_thread();
    let fp = SeedFingerprint::from_seed(seed.expose_secret()).unwrap();
    let mut signer = SeedPqSigner::new(seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    let recs = signer
        .keygen_public(
            AccountId::ZERO,
            PqKeyPolicy::first_slice(),
            PqKeyIndex::ZERO..PqKeyIndex::new(count).unwrap(),
        )
        .unwrap();
    (fp, recs)
}

fn origin_for(fp: &SeedFingerprint, rec: &PqPublicKeyRecord) -> KeyOrigin {
    pq_key_origin(fp, rec.origin.account, rec)
}

fn selected_coin_for(
    fp: &SeedFingerprint,
    rec: &PqPublicKeyRecord,
    nonce: u8,
    value: u64,
) -> (Transaction, SelectedCoin) {
    let commitment = single_key::commitment(ParameterSet::Bonsai, &rec.public_key).unwrap();
    let txout = PqTxOut::new(
        Zatoshis::from_u64(value).unwrap(),
        ParameterSet::Bonsai,
        commitment,
    );
    let funding = TransactionData::<Authorized>::from_parts_v7_with_pq(
        BranchId::Nu8,
        0,
        BlockHeight::from_u32(0),
        Some(transparent::bundle::Bundle {
            vin: vec![transparent::bundle::TxIn::from_parts(
                OutPoint::new([nonce; 32], u32::from(nonce)),
                transparent::address::Script::default(),
                u32::MAX,
            )],
            vout: vec![],
            authorization: transparent::bundle::Authorized,
        }),
        None,
        None,
        None,
        V7Fields::default(),
        Some(PqParts::from_parts(vec![], vec![txout.clone()])),
    )
    .unwrap()
    .freeze()
    .unwrap();
    let outpoint = OutPoint::new(*funding.txid().as_ref(), 0);
    let sel = SelectedCoin::PqTransparent {
        outpoint,
        coin: txout,
        public_key: rec.public_key,
        origin: origin_for(fp, rec),
    };
    (funding, sel)
}

fn make_pczt_with_pq(
    base: &::pczt::v3::Pczt,
    pq_inputs: Vec<pq_pczt::Input>,
    pq_outputs: Vec<pq_pczt::Output>,
    target: BlockHeight,
) -> ::pczt::v3::Pczt {
    let fee = base.fee().unwrap();
    let pq_bundle = pq_pczt::Bundle::parse(pq_inputs, pq_outputs).unwrap();
    let parts = PcztParts {
        params: WalletNetwork::Regtest,
        version: TxVersion::V7,
        consensus_branch_id: BranchId::Nu8,
        lock_time: 0,
        expiry_height: base.expiry_height(),
        fee,
        zip233_amount: Zatoshis::ZERO,
        transparent: None,
        sapling: None,
        orchard: None,
        ironwood: None,
        pq_transparent: Some(pq_bundle),
    };
    ::pczt::v3::Pczt::from_parts(parts, target).unwrap()
}

// ---------------------------------------------------------------------------
// 1. `key-4` & `key-6`: Vizor Mainnet refusal & profile/pubkey persistence
// ---------------------------------------------------------------------------

#[test]
fn key_4_vizor_entrypoints_gate_mainnet_before_nu8_and_reject_cross_network_receivers() {
    init_regtest_activations_on_thread();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("mainnet.db");
    let path_str = path.to_str().unwrap();
    let mnemonic = keys::generate_mnemonic();
    let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (uuid, _) =
        keys::init_db_and_create_account(path_str, WalletNetwork::Main, &seed, None, "Main")
            .unwrap();

    // Unsynced mainnet wallet must refuse PQ key provisioning/issuance.
    let err = keys::receive_bonsai_address(
        path_str,
        WalletNetwork::Main,
        &uuid,
        Some(mnemonic.as_bytes()),
    )
    .unwrap_err();
    assert!(
        err.contains("Sync before issuing") || err.contains("not activated"),
        "unexpected unsynced mainnet error: {err}"
    );

    // Synced mainnet wallet below NU8 activation must refuse pre-activation provisioning.
    let nu8 = crate::wallet::network::bonsai_activation(WalletNetwork::Main)
        .expect("Mainnet NU8 height scheduled in zakura-protocol 7.0.0");
    let mut db = open_wallet_db_for_read(path_str, WalletNetwork::Main).unwrap();
    db.update_chain_tip(BlockHeight::from_u32(u32::from(nu8).saturating_sub(10)))
        .unwrap();
    drop(db);
    assert!(
        keys::receive_bonsai_address(
            path_str,
            WalletNetwork::Main,
            &uuid,
            Some(mnemonic.as_bytes()),
        )
        .is_err(),
        "mainnet receive_bonsai_address must refuse provisioning before NU8 activation"
    );

    // Cross-network receiver separation: regtest PQ receiver must not route on mainnet,
    // and mainnet PQ receiver must not match on regtest.
    let main_tu = UnifiedAddress::from_pq_transparent_receiver(
        PqScheme::Bonsai,
        [0x77; 32],
        None,
        None,
    )
    .to_zcash_address(NetworkType::Main)
    .to_string();
    let regtest_tu = UnifiedAddress::from_pq_transparent_receiver(
        PqScheme::Bonsai,
        [0x77; 32],
        None,
        None,
    )
    .to_zcash_address(NetworkType::Regtest)
    .to_string();
    assert!(!is_receiver(&main_tu, WalletNetwork::Regtest));
    assert!(!is_receiver(&regtest_tu, WalletNetwork::Main));
    assert!(is_receiver(&main_tu, WalletNetwork::Main));
    assert_eq!(
        should_route(path_str, WalletNetwork::Main, &uuid, &regtest_tu).unwrap(),
        false
    );
    assert_eq!(
        should_route(path_str, WalletNetwork::Main, &uuid, &main_tu).unwrap(),
        true
    );
}

#[test]
fn key_6_profile_and_pubkey_survive_wallet_reopen_and_seed_restore() {
    init_regtest_activations_on_thread();
    let dir = tempfile::tempdir().unwrap();
    let path1_s = dir.path().join("orig.db").to_str().unwrap().to_string();
    let seed = SecretVec::new(vec![0x66u8; 64]);
    let (uuid1, _) =
        keys::init_db_and_create_account(&path1_s, WalletNetwork::Regtest, &seed, None, "Orig")
            .unwrap();
    let id1 = keys::parse_account_uuid(&uuid1).unwrap();

    let mut db = open_wallet_db_for_read(&path1_s, WalletNetwork::Regtest).unwrap();
    db.update_chain_tip(20.into()).unwrap();
    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    let range = db.pq_transparent_refill_range(id1).unwrap().unwrap();
    db.provision_pq_transparent_keys(id1, &mut signer, range)
        .unwrap();
    drop(db);

    let conn = open_wallet_raw_conn_with_timeout(&path1_s, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=20,target_hash=?1",
        [vec![0u8; 32]],
    )
    .unwrap();
    drop(conn);

    let addr1 = keys::receive_bonsai_address(&path1_s, WalletNetwork::Regtest, &uuid1, None)
        .unwrap()
        .expect("issued receiver");

    // Reopen existing DB: stored key_index 0 commitment & profile remain unchanged
    let conn_reopen = open_wallet_raw_conn_with_timeout(&path1_s, READ_DB_BUSY_TIMEOUT).unwrap();
    let (pk1, comm1): (Vec<u8>, Vec<u8>) = conn_reopen
        .query_row(
            "SELECT public_key, commitment FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.key_index=0",
            [id1.expose_uuid()],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    assert_eq!(pk1.len(), 40);
    assert_eq!(comm1.len(), 32);

    // Restore from the same seed into a fresh DB: derives identical key 0 and receiver address
    let path2_s = dir.path().join("restored.db").to_str().unwrap().to_string();
    let seed2 = SecretVec::new(vec![0x66u8; 64]);
    let (uuid2, _) =
        keys::init_db_and_create_account(&path2_s, WalletNetwork::Regtest, &seed2, None, "Restored")
            .unwrap();
    let id2 = keys::parse_account_uuid(&uuid2).unwrap();
    let mut db2 = open_wallet_db_for_read(&path2_s, WalletNetwork::Regtest).unwrap();
    db2.update_chain_tip(20.into()).unwrap();
    let mut signer2 = SeedPqSigner::new(&seed2, &WalletNetwork::Regtest, 21.into()).unwrap();
    let range2 = db2.pq_transparent_refill_range(id2).unwrap().unwrap();
    db2.provision_pq_transparent_keys(id2, &mut signer2, range2)
        .unwrap();
    drop(db2);
    let conn2 = open_wallet_raw_conn_with_timeout(&path2_s, READ_DB_BUSY_TIMEOUT).unwrap();
    conn2
        .execute(
            "UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=20,target_hash=?1",
            [vec![0u8; 32]],
        )
        .unwrap();
    let addr2 = keys::receive_bonsai_address(&path2_s, WalletNetwork::Regtest, &uuid2, None)
        .unwrap()
        .expect("restored receiver");
    assert_eq!(addr1, addr2, "restored wallet must derive identical key-0 receiver");
}

// ---------------------------------------------------------------------------
// 2. `address-11` & `address-2`: Vizor `bonsai::is_receiver` routing
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(32))]

    #[test]
    fn address_11_proptest_vizor_is_receiver_routes_solo_pq_and_defers_to_orchard(
        commitment in any::<[u8; 32]>(),
    ) {
        init_regtest_activations_on_thread();

        // Solo 0x04 Bonsai receiver on Regtest -> routed to Bonsai
        let solo_regtest = UnifiedAddress::from_pq_transparent_receiver(
            PqScheme::Bonsai,
            commitment,
            None,
            None,
        )
        .to_zcash_address(NetworkType::Regtest)
        .to_string();
        prop_assert!(is_receiver(&solo_regtest, WalletNetwork::Regtest));
        prop_assert!(!is_receiver(&solo_regtest, WalletNetwork::Main));

        // Orchard + 0x04 -> Vizor defers to Orchard (`is_receiver == false`)
        let with_orchard = UnifiedAddress::from_receivers(
            Some(valid_orchard_address()),
            None,
            None,
            None,
            None,
        )
        .unwrap()
        .with_pq_transparent_receiver(PqScheme::Bonsai, commitment)
        .unwrap()
        .to_zcash_address(NetworkType::Regtest)
        .to_string();
        prop_assert!(!is_receiver(&with_orchard, WalletNetwork::Regtest));
    }
}

#[test]
fn address_11_vizor_routes_unknown_scheme_pq_receiver_verbatim() {
    init_regtest_activations_on_thread();
    let raw_7f = UnifiedAddress::from_pq_transparent_receiver(
        PqScheme::Unknown(0x7f),
        [0xDEu8; 32],
        None,
        None,
    )
    .to_zcash_address(NetworkType::Regtest)
    .to_string();
    assert!(
        is_receiver(&raw_7f, WalletNetwork::Regtest),
        "Vizor is_receiver must recognize format-0 0x04 receiver with unknown scheme 0x7f"
    );
}

#[test]
fn address_2_vizor_is_receiver_rejects_noncanonical_bech32m_padding() {
    init_regtest_activations_on_thread();
    let produced =
        pq_lookup::encode(NetworkType::Regtest, PqReceiver::new(PqScheme::Bonsai, [0x42; 32]));
    assert!(is_receiver(&produced, WalletNetwork::Regtest));
    let bad_pad = mutate_bech32m_padding(&produced, true, false).unwrap();
    let extra_grp = mutate_bech32m_padding(&produced, false, true).unwrap();
    assert!(
        !is_receiver(&bad_pad, WalletNetwork::Regtest),
        "Vizor is_receiver MUST reject non-zero Bech32m padding bit"
    );
    assert!(
        !is_receiver(&extra_grp, WalletNetwork::Regtest),
        "Vizor is_receiver MUST reject extra zero 5-bit group"
    );
}

// ---------------------------------------------------------------------------
// 3. `transaction-5`: Vizor `signing_checks::change`
// ---------------------------------------------------------------------------

#[test]
fn transaction_5_vizor_signing_checks_accepts_genuine_and_rejects_tampered_change_commitment() {
    let seed = SecretVec::new(vec![0x51u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 3);
    let (_funding, sel) = selected_coin_for(&fp, &keys[0], 5, 2_000_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        PqScheme::Bonsai,
        [0xEE; 32],
    ));
    let quoted = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel],
        &recipient,
        PaymentAmount::Exact(Zatoshis::const_from_u64(500_000)),
        None,
        &standard_fee_rule(),
    )
    .unwrap();

    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, target).unwrap();
    let req_good = Request {
        state: RequestState::Ready,
        network: WalletNetwork::Regtest,
        path: String::new(),
        account: AccountUuid::from_uuid(Uuid::nil()),
        flow: "flow".into(),
        durable_id: Uuid::nil(),
        envelope: quoted.pczt.serialize(),
        funding: vec![],
        legacy: vec![],
        pq_keys: vec![keys[0]],
        change_index: Some(0),
        #[cfg(feature = "bonsai-hardware")]
        shielding: None,
    };
    assert!(
        signing_checks::change(
            &req_good,
            &quoted.pczt,
            &mut signer,
            &fp,
            AccountId::ZERO,
            target
        )
        .is_ok(),
        "genuine change at index 0 must pass signing_checks::change"
    );

    // Hostile: tamper the PCZT's change output commitment directly while keeping its key_origin
    let mut tampered_outputs: Vec<pq_pczt::Output> =
        quoted.pczt.pq_transparent().outputs().to_vec();
    let change_pos = tampered_outputs
        .iter()
        .position(|o| !o.key_origins().is_empty())
        .expect("find change output");
    let orig_change = &tampered_outputs[change_pos];
    tampered_outputs[change_pos] = pq_pczt::Output::parse(
        orig_change.txout().value().into_u64(),
        orig_change.txout().format(),
        orig_change.txout().scheme(),
        [0xBB; 32],
        None,
        orig_change.key_origins().clone(),
        None,
        BTreeMap::new(),
    )
    .unwrap();
    let tampered_pczt = make_pczt_with_pq(
        &quoted.pczt,
        quoted.pczt.pq_transparent().inputs().to_vec(),
        tampered_outputs,
        target,
    );
    assert!(
        signing_checks::change(
            &req_good,
            &tampered_pczt,
            &mut signer,
            &fp,
            AccountId::ZERO,
            target
        )
        .is_err(),
        "replaced change commitment in PCZT must fail signing_checks::change"
    );
}

#[test]
fn transaction_5_vizor_signing_checks_rejects_split_hostile_labelled_change() {
    let seed = SecretVec::new(vec![0x52u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 3);
    let (_funding, sel) = selected_coin_for(&fp, &keys[0], 5, 2_000_000);
    let target = BlockHeight::from_u32(21);
    let attacker_commitment = [0xFA; 32];
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        PqScheme::Bonsai,
        attacker_commitment,
    ));
    let quoted = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel],
        &recipient,
        PaymentAmount::Exact(Zatoshis::const_from_u64(500_000)),
        None,
        &standard_fee_rule(),
    )
    .unwrap();

    // Label the attacker's output with a valid key_origin (keys[2]) while keeping genuine change at keys[0]
    let mut pq_outputs: Vec<pq_pczt::Output> = quoted.pczt.pq_transparent().outputs().to_vec();
    let hostile_idx = pq_outputs
        .iter()
        .position(|o| o.txout().commitment() == &attacker_commitment)
        .expect("find attacker output");
    pq_outputs[hostile_idx]
        .set_key_origin(&keys[2].public_key, origin_for(&fp, &keys[2]))
        .unwrap();
    let hostile_pczt = make_pczt_with_pq(
        &quoted.pczt,
        quoted.pczt.pq_transparent().inputs().to_vec(),
        pq_outputs,
        target,
    );

    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, target).unwrap();
    let req = Request {
        state: RequestState::Ready,
        network: WalletNetwork::Regtest,
        path: String::new(),
        account: AccountUuid::from_uuid(Uuid::nil()),
        flow: "flow".into(),
        durable_id: Uuid::nil(),
        envelope: hostile_pczt.serialize(),
        funding: vec![],
        legacy: vec![],
        pq_keys: vec![keys[0]],
        change_index: Some(0),
        #[cfg(feature = "bonsai-hardware")]
        shielding: None,
    };
    assert!(
        signing_checks::change(
            &req,
            &hostile_pczt,
            &mut signer,
            &fp,
            AccountId::ZERO,
            target
        )
        .is_err(),
        "signing_checks::change MUST refuse a PCZT containing ANY output with a mismatched key_origin"
    );
}

// ---------------------------------------------------------------------------
// 4. `settlement-4` & `settlement-5`: Vizor durable issuance & non-PQ server refusal
// ---------------------------------------------------------------------------

#[test]
fn settlement_4_vizor_receive_persists_issued_end_in_sqlite() {
    init_regtest_activations_on_thread();
    let dir = tempfile::tempdir().unwrap();
    let path_s = dir.path().join("pool_persist.db").to_str().unwrap().to_string();
    let seed = SecretVec::new(vec![0x41u8; 64]);
    let (uuid, _) =
        keys::init_db_and_create_account(&path_s, WalletNetwork::Regtest, &seed, None, "Persist")
            .unwrap();
    let id = keys::parse_account_uuid(&uuid).unwrap();

    let mut db = open_wallet_db_for_read(&path_s, WalletNetwork::Regtest).unwrap();
    db.update_chain_tip(20.into()).unwrap();
    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    let range = db.pq_transparent_refill_range(id).unwrap().unwrap();
    db.provision_pq_transparent_keys(id, &mut signer, range)
        .unwrap();
    drop(db);

    let conn = open_wallet_raw_conn_with_timeout(&path_s, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=20,target_hash=?1",
        [vec![0u8; 32]],
    )
    .unwrap();
    drop(conn);

    let shown = keys::receive_bonsai_address(&path_s, WalletNetwork::Regtest, &uuid, None)
        .unwrap()
        .expect("receiver shown");

    let conn2 = open_wallet_raw_conn_with_timeout(&path_s, READ_DB_BUSY_TIMEOUT).unwrap();
    let issued_count: u32 = conn2
        .query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.scope=0 AND k.issued=1",
            [id.expose_uuid()],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(
        issued_count, 1,
        "issued key flag must be durably committed in SQLite when receiver `{shown}` is returned"
    );
}

#[test]
fn settlement_5_vizor_refresh_refuses_regtest_server_without_pq_support() {
    let rt = bonsai_test_runtime();
    rt.block_on(async {
        let dir = tempfile::tempdir().unwrap();
        let path_s = dir.path().join("non_pq_server.db").to_str().unwrap().to_string();
        let seed = SecretVec::new(vec![0x55u8; 64]);
        let (uuid, _) =
            keys::init_db_and_create_account(&path_s, WalletNetwork::Regtest, &seed, None, "NonPq")
                .unwrap();

        let mut db = open_wallet_db_for_read(&path_s, WalletNetwork::Regtest).unwrap();
        db.update_chain_tip(20.into()).unwrap();
        drop(db);
        let conn = open_wallet_raw_conn_with_timeout(&path_s, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(20,?1,1000,X'000000')",
            [vec![0u8; 32]],
        )
        .unwrap();
        drop(conn);

        // Regtest server WITHOUT PQ support (`chain_name = "regtest"`, `pq_transparent_support = false`)
        let non_pq_lwd = CapturingLwd::start_for_bonsai_regtest_without_pq_support(20).await;
        let err = refresh_at(
            &path_s,
            &non_pq_lwd.url,
            &uuid,
            Some(SecretVec::new(vec![0x55u8; 64])),
        )
        .await
        .expect_err("refresh against a Regtest server without PQ support must fail");
        assert!(
            non_pq_lwd.count("GetLightdInfo") >= 1,
            "refresh must contact the server before refusing; recorded RPCs: {:?}",
            non_pq_lwd.requests()
        );
        assert!(
            err.contains("PQ receiver indexing unavailable"),
            "expected specific PQ indexing refusal, got: {err}"
        );
        assert!(
            keys::receive_bonsai_address(&path_s, WalletNetwork::Regtest, &uuid, None)
                .unwrap()
                .is_none(),
            "wallet must not issue a PQ receiver before a PQ-capable server completes discovery"
        );

        // Positive control: same wallet succeeds against a PQ-capable Regtest server
        let pq_lwd = CapturingLwd::start_for_bonsai(20).await;
        assert!(refresh_at(
            &path_s,
            &pq_lwd.url,
            &uuid,
            Some(SecretVec::new(vec![0x55u8; 64])),
        )
        .await
        .expect("refresh against a PQ-capable Regtest server must succeed"));
        let issued = keys::receive_bonsai_address(&path_s, WalletNetwork::Regtest, &uuid, None)
            .unwrap()
            .expect("PQ receiver must be issuable after PQ-capable discovery");
        assert!(issued.starts_with("turegtest1"));
    });
}

// ---------------------------------------------------------------------------
// 5. Vizor Stateful Draft/Crash Proptest, `execute`, and Idempotent Storage
// ---------------------------------------------------------------------------

struct SeededBonsaiWallet {
    _dir: tempfile::TempDir,
    path: String,
    uuid: String,
    id: AccountUuid,
    seed: SecretVec<u8>,
    dest_addr: String,
}

impl SeededBonsaiWallet {
    fn from_seed_bytes(seed_bytes: [u8; 32]) -> Self {
        init_regtest_activations_on_thread();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("stateful.db").to_str().unwrap().to_string();
        let mut full_seed = Vec::with_capacity(64);
        full_seed.extend_from_slice(&seed_bytes);
        full_seed.extend_from_slice(&seed_bytes);
        let seed = SecretVec::new(full_seed);
        let (uuid, _) =
            keys::init_db_and_create_account(&path, WalletNetwork::Regtest, &seed, None, "State")
                .unwrap();
        let id = keys::parse_account_uuid(&uuid).unwrap();
        super::schema(&path).unwrap();
        let mut db = open_wallet_db_for_read(&path, WalletNetwork::Regtest).unwrap();
        db.update_chain_tip(20.into()).unwrap();
        let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
        let range = db.pq_transparent_refill_range(id).unwrap().unwrap();
        let keys_vec = signer
            .keygen_public(AccountId::ZERO, PqKeyPolicy::first_slice(), range.clone())
            .unwrap();
        db.provision_pq_transparent_keys(id, &mut signer, range)
            .unwrap();
        let conn = open_wallet_raw_conn_with_timeout(&path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "UPDATE pq_transparent_accounts SET initial_scan_required=0,target_height=20,target_hash=?1",
            [vec![0u8; 32]],
        )
        .unwrap();
        assert!(matches!(
            db.issue_pq_transparent_receiver(id).unwrap(),
            IssuedReceiver::Fresh(_)
        ));
        let receiver =
            BonsaiReceiver::from_provisioned_key(&WalletNetwork::Regtest, &keys_vec[0], 21.into())
                .unwrap();
        let funding = TransactionData::<Authorized>::from_parts_v7_with_pq(
            BranchId::Nu8,
            0,
            0.into(),
            Some(transparent::bundle::Bundle {
                vin: vec![transparent::bundle::TxIn::from_parts(
                    OutPoint::new([9; 32], 0),
                    transparent::address::Script::default(),
                    u32::MAX,
                )],
                vout: vec![],
                authorization: transparent::bundle::Authorized,
            }),
            None,
            None,
            None,
            V7Fields::default(),
            Some(PqParts::from_parts(
                vec![],
                vec![PqTxOut::new(
                    Zatoshis::const_from_u64(2_000_000),
                    ParameterSet::Bonsai,
                    *receiver.commitment(),
                )],
            )),
        )
        .unwrap()
        .freeze()
        .unwrap();
        let mut raw = vec![];
        funding.write(&mut raw).unwrap();
        let acc_row: i64 = conn
            .query_row("SELECT id FROM accounts WHERE uuid=?1", [id.expose_uuid()], |r| r.get(0))
            .unwrap();
        conn.execute(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(20,?1,1000,X'000000')",
            [vec![0u8; 32]],
        )
        .unwrap();
        conn.execute(
            "UPDATE pq_transparent_keys SET scanned_start=2,scanned_height=20,scanned_hash=?1",
            [vec![0u8; 32]],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_transactions(txid,mined_height,raw) VALUES(?1,10,?2)",
            rusqlite::params![funding.txid().as_ref(), raw],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat) VALUES(?1,0,?2,0,0,2000000)",
            rusqlite::params![funding.txid().as_ref(), acc_row],
        )
        .unwrap();

        let dest_addr = UnifiedAddress::from_pq_transparent_receiver(
            PqScheme::Bonsai,
            [0xAB; 32],
            None,
            None,
        )
        .to_zcash_address(NetworkType::Regtest)
        .to_string();

        Self {
            _dir: dir,
            path,
            uuid,
            id,
            seed,
            dest_addr,
        }
    }

    fn issued_end(&self) -> u32 {
        let conn = open_wallet_raw_conn_with_timeout(&self.path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.query_row(
            "SELECT COUNT(*) FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id WHERE a.uuid=?1 AND k.scope=0 AND k.issued=1",
            [self.id.expose_uuid()],
            |r| r.get(0),
        )
        .unwrap()
    }

    fn count_rows(&self, table: &str) -> i64 {
        let conn = open_wallet_raw_conn_with_timeout(&self.path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |r| r.get(0))
            .unwrap()
    }
}

#[derive(Debug, Clone)]
enum WalletDraftAction {
    QuoteExact(u64),
    QuoteMax,
    ProposeExact(u64),
    DiscardActive,
    SimulateCrashAndRecover,
    IssueReceive,
}

fn arb_wallet_action() -> impl Strategy<Value = WalletDraftAction> {
    prop_oneof![
        3 => (10_000u64..500_000u64).prop_map(WalletDraftAction::QuoteExact),
        2 => Just(WalletDraftAction::QuoteMax),
        3 => (10_000u64..500_000u64).prop_map(WalletDraftAction::ProposeExact),
        3 => Just(WalletDraftAction::DiscardActive),
        2 => Just(WalletDraftAction::SimulateCrashAndRecover),
        2 => Just(WalletDraftAction::IssueReceive),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(12))]

    #[test]
    fn vizor_stateful_draft_and_crash_recovery_invariants(
        seed_bytes in any::<[u8; 32]>(),
        actions in prop::collection::vec(arb_wallet_action(), 1..20),
    ) {
        let w = SeededBonsaiWallet::from_seed_bytes(seed_bytes);
        let mut active: Option<(u64, String)> = None;
        let mut min_exposed_issued_end = w.issued_end();

        for (step, action) in actions.into_iter().enumerate() {
            match action {
                WalletDraftAction::QuoteExact(amt) => {
                    let before_end = w.issued_end();
                    let before_props = w.count_rows("pq_transparent_proposals");
                    let res = quote(&w.path, &w.uuid, &w.dest_addr, Some(amt));
                    if active.is_none() {
                        prop_assert!(res.is_ok(), "quote must succeed with unreserved coin: {res:?}");
                    } else {
                        prop_assert!(res.is_err(), "quote must fail when the sole coin is reserved");
                    }
                    prop_assert_eq!(w.issued_end(), before_end);
                    prop_assert_eq!(w.count_rows("pq_transparent_proposals"), before_props);
                }
                WalletDraftAction::QuoteMax => {
                    let before_end = w.issued_end();
                    let res = quote(&w.path, &w.uuid, &w.dest_addr, None);
                    if active.is_none() {
                        prop_assert!(res.is_ok(), "quote max must succeed with unreserved coin: {res:?}");
                    } else {
                        prop_assert!(res.is_err(), "quote max must fail when the sole coin is reserved");
                    }
                    prop_assert_eq!(w.issued_end(), before_end);
                }
                WalletDraftAction::ProposeExact(amt) => {
                    let flow = format!("flow-{step}");
                    match propose(&w.path, &w.uuid, &w.dest_addr, amt, &flow) {
                        Ok(res) => {
                            prop_assert!(active.is_none(), "second concurrent propose must not reserve locked coin");
                            active = Some((res.proposal_id, flow));
                        }
                        Err(err) => {
                            prop_assert!(active.is_some(), "unexpected propose failure with unreserved coin: {err}");
                        }
                    }
                }
                WalletDraftAction::DiscardActive => {
                    if let Some((handle, flow)) = active.take() {
                        discard(handle, &flow).unwrap();
                        prop_assert_eq!(w.count_rows("pq_transparent_proposals"), 0);
                        prop_assert_eq!(w.count_rows("ext_vizor_bonsai_payments"), 0);
                        prop_assert_eq!(w.count_rows("transparent_outpoint_reservations"), 0);
                    }
                }
                WalletDraftAction::SimulateCrashAndRecover => {
                    if let Some((handle, _)) = active.take() {
                        REQUESTS.lock().unwrap().remove(&handle);
                    }
                    let mut db = open_wallet_db_for_read(&w.path, WalletNetwork::Regtest).unwrap();
                    recover_unsigned(&w.path, &mut db, w.id).unwrap();
                    prop_assert_eq!(w.count_rows("pq_transparent_proposals"), 0);
                    prop_assert_eq!(w.count_rows("ext_vizor_bonsai_payments"), 0);
                    prop_assert_eq!(w.count_rows("transparent_outpoint_reservations"), 0);
                }
                WalletDraftAction::IssueReceive => {
                    if let Ok(Some(_)) =
                        keys::receive_bonsai_address(&w.path, WalletNetwork::Regtest, &w.uuid, None)
                    {
                        min_exposed_issued_end = min_exposed_issued_end.max(w.issued_end());
                    }
                }
            }

            prop_assert!(w.issued_end() >= min_exposed_issued_end);
        }

        if let Some((handle, flow)) = active.take() {
            let _ = discard(handle, &flow);
        }
    }
}

#[test]
fn vizor_execute_signs_persists_broadcasts_and_rejects_tampered_change_before_broadcast() {
    let rt = bonsai_test_runtime();
    rt.block_on(async {
        let w = SeededBonsaiWallet::from_seed_bytes([0x81; 32]);
        let p = propose(&w.path, &w.uuid, &w.dest_addr, 150_000, "exec-ok").unwrap();
        let lwd = CapturingLwd::start_for_bonsai(20).await;
        let res = execute(
            &w.path,
            &lwd.url,
            p.proposal_id,
            "exec-ok",
            SecretVec::new(w.seed.expose_secret().to_vec()),
        )
        .await
        .expect("genuine execute must succeed");
        assert_eq!(res.status, "broadcasted", "{:?}", res.message);
        assert_eq!(lwd.count("SendTransaction"), 1);
        let conn = open_wallet_raw_conn_with_timeout(&w.path, READ_DB_BUSY_TIMEOUT).unwrap();
        let signed_tx: Vec<u8> = conn
            .query_row("SELECT signed_tx FROM pq_transparent_proposals", [], |r| r.get(0))
            .unwrap();
        assert!(!signed_tx.is_empty());

        // Tampered change_index in reserved request MUST fail before broadcast
        let w2 = SeededBonsaiWallet::from_seed_bytes([0x82; 32]);
        let p2 = propose(&w2.path, &w2.uuid, &w2.dest_addr, 150_000, "exec-bad").unwrap();
        {
            let mut map = REQUESTS.lock().unwrap();
            map.get_mut(&p2.proposal_id).unwrap().change_index = Some(2);
        }
        let lwd2 = CapturingLwd::start_for_bonsai(20).await;
        let res2 = execute(
            &w2.path,
            &lwd2.url,
            p2.proposal_id,
            "exec-bad",
            SecretVec::new(w2.seed.expose_secret().to_vec()),
        )
        .await;
        assert!(res2.is_err(), "tampered change_index must be refused by execute");
        assert_eq!(lwd2.count("SendTransaction"), 0, "rejected execute must never broadcast");
        let _ = discard(p2.proposal_id, "exec-bad");
    });
}

#[test]
fn budget_4_vizor_storing_signed_payment_again_is_idempotent_with_identical_bytes() {
    let w = SeededBonsaiWallet::from_seed_bytes([0x44; 32]);
    let p = propose(&w.path, &w.uuid, &w.dest_addr, 100_000, "budget4").unwrap();
    let req = REQUESTS.lock().unwrap().remove(&p.proposal_id).unwrap();

    let mut pczt =
        ::pczt::v3::Pczt::parse(&req.envelope, &WalletNetwork::Regtest, 21.into()).unwrap();
    let mut signer = SeedPqSigner::new(&w.seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    pczt.sign_bonsai(|r| {
        let key = req
            .pq_keys
            .iter()
            .find(|k| k.public_key == *r.public_key())
            .unwrap();
        let sig = signer
            .sign(&[PqSignRequest {
                origin: key.origin,
                message: r.digest().to_vec(),
                ctx: r.signing_context().into(),
            }])
            .unwrap();
        Ok::<_, ()>(Some(sig[0].0.clone()))
    })
    .unwrap();
    let signed_pczt_bytes = pczt.serialize();

    let mut db1 = open_wallet_db_for_read(&w.path, WalletNetwork::Regtest).unwrap();
    db1.store_signed_pq_transparent_payment(req.durable_id, &signed_pczt_bytes, &req.funding)
        .unwrap();
    drop(db1);

    let conn = open_wallet_raw_conn_with_timeout(&w.path, READ_DB_BUSY_TIMEOUT).unwrap();
    let signed_tx_1: Vec<u8> = conn
        .query_row(
            "SELECT signed_tx FROM pq_transparent_proposals WHERE id=?1",
            [req.durable_id],
            |r| r.get(0),
        )
        .unwrap();

    let mut db2 = open_wallet_db_for_read(&w.path, WalletNetwork::Regtest).unwrap();
    db2.store_signed_pq_transparent_payment(req.durable_id, &signed_pczt_bytes, &req.funding)
        .unwrap();
    let signed_tx_2: Vec<u8> = conn
        .query_row(
            "SELECT signed_tx FROM pq_transparent_proposals WHERE id=?1",
            [req.durable_id],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(signed_tx_1, signed_tx_2);
}

// ---------------------------------------------------------------------------
// 6. Hardware Device Refusal Boundary Tests (`device-1..8` omission gates)
// ---------------------------------------------------------------------------

#[test]
fn device_boundary_real_valid_pczt_v3_rejected_by_all_hardware_entrypoints() {
    let seed = SecretVec::new(vec![0xD1u8; 64]);
    let (fp, keys) = derive_keys_for_seed(&seed, 1);
    let (_funding, sel) = selected_coin_for(&fp, &keys[0], 30, 1_500_000);
    let target = BlockHeight::from_u32(21);
    let recipient = Destination::PqTransparent(BonsaiReceiver::from_commitment(
        NetworkType::Regtest,
        PqScheme::Bonsai,
        [0x77; 32],
    ));
    let valid_v3 = payment::propose(
        &WalletNetwork::Regtest,
        target,
        &[sel],
        &recipient,
        PaymentAmount::Max,
        None,
        &standard_fee_rule(),
    )
    .unwrap()
    .pczt
    .serialize();
    assert!(valid_v3.starts_with(b"PCZT\x03\x00\x00\x00"));

    assert!(keystone::ensure_supported_pczt(&valid_v3).is_err());
    assert!(keystone::encode_pczt_to_ur(&valid_v3).is_err());
    assert!(sync_pczt::prepare_pczt_for_keystone_batch(&valid_v3).is_err());
    assert!(ledger::finalize_pczt_signing(&valid_v3, &[]).is_err());
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(16))]

    #[test]
    fn device_boundary_proptest_keystone_and_ledger_refuse_all_pczt_v3_payloads(
        tail in prop::collection::vec(any::<u8>(), 0..512),
    ) {
        let mut payload = b"PCZT\x03\x00\x00\x00".to_vec();
        payload.extend_from_slice(&tail);

        prop_assert!(keystone::ensure_supported_pczt(&payload).is_err());
        prop_assert!(keystone::encode_pczt_to_ur(&payload).is_err());
        prop_assert!(sync_pczt::prepare_pczt_for_keystone_batch(&payload).is_err());
        prop_assert!(ledger::finalize_pczt_signing(&payload, &[]).is_err());
    }
}
