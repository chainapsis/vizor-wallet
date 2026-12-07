//! Conformance property tests for ZIP sections:
//! - "Key derivation and generation" (`key-1`..`key-7`)
//! - "Signing contexts" (`context-1`..`context-3`)

use proptest::prelude::*;
use secrecy::SecretVec;
use transparent::pq::{output::signing_context, ParameterSet};
use zakura_pq_keys::{
    derive_pq_key_material, DerivationError, PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqProfile,
    PqScheme, PqSignRequest, PqSigner, PqSignerError, SeedPqSigner, PROVISIONAL_CONTEXT_STRING,
    PROVISIONAL_ZIP_NUMBER,
};
use zcash_client_backend::data_api::WalletWrite;
use zcash_protocol::consensus::{BlockHeight, NetworkConstants, NetworkType};
use zip32::AccountId;

use super::super::{open_wallet_db_for_read, should_route};
use super::oracle::{
    assert_negative_control_fails, independent_derive_pq_key_material, independent_verify_framed,
    init_regtest_activations_on_thread,
};
use crate::wallet::{
    db::{open_wallet_raw_conn_with_timeout, READ_DB_BUSY_TIMEOUT},
    keys,
    network::WalletNetwork,
};

fn arb_network() -> impl Strategy<Value = NetworkType> {
    prop_oneof![
        Just(NetworkType::Main),
        Just(NetworkType::Test),
        Just(NetworkType::Regtest),
    ]
}

fn arb_profile() -> impl Strategy<Value = PqProfile> {
    prop_oneof![Just(PqProfile::Regular), Just(PqProfile::HighVolume)]
}

fn arb_seed() -> impl Strategy<Value = Vec<u8>> {
    prop::collection::vec(any::<u8>(), 32..=252)
}

fn arb_hardened_u32() -> impl Strategy<Value = u32> {
    prop_oneof![
        Just(0u32),
        Just(1u32),
        Just(10u32),
        Just((1u32 << 31) - 1),
        0u32..((1u32 << 31) - 1),
    ]
}

// ---------------------------------------------------------------------------
// key-1: Derivation matches independent vectors
// ---------------------------------------------------------------------------

#[test]
fn key_1_derivation_matches_independent_oracle_all_networks_profiles_and_max_bounds() {
    let seed_252: Vec<u8> = (0u8..252).collect();
    let secret = SecretVec::new(seed_252.clone());
    let max_account = AccountId::try_from((1u32 << 31) - 1).unwrap();
    let max_index = PqKeyIndex::MAX;

    for network in [NetworkType::Main, NetworkType::Test, NetworkType::Regtest] {
        for profile in [PqProfile::Regular, PqProfile::HighVolume] {
            for (account, index) in [
                (AccountId::ZERO, PqKeyIndex::ZERO),
                (max_account, max_index),
            ] {
                let origin = PqKeyOrigin {
                    network,
                    account,
                    policy: PqKeyPolicy {
                        scheme: PqScheme::Bonsai,
                        profile,
                    },
                    index,
                };
                // Independent ZIP 32 oracle (wallet-libraries #479 two-byte tag [scheme, mode])
                let tag = [PqScheme::Bonsai.code(), profile.code()];
                let (exp_k, exp_s) = independent_derive_pq_key_material(
                    PROVISIONAL_CONTEXT_STRING,
                    PROVISIONAL_ZIP_NUMBER,
                    &seed_252,
                    network.coin_type(),
                    u32::from(account),
                    index.index(),
                    &tag,
                )
                .expect("oracle derivation");

                // Derive twice to verify determinism
                let mat1 = derive_pq_key_material(&secret, &origin).expect("derive 1");
                let mat2 = derive_pq_key_material(&secret, &origin).expect("derive 2");
                assert_eq!(mat1.expose_secret(), mat2.expose_secret());
                assert_eq!(&mat1.expose_secret()[..40], &exp_k);
                assert_eq!(&mat1.expose_secret()[40..60], &exp_s);

                // Verify public key matches direct zpq-blake2-160 keygen
                let mode = match profile {
                    PqProfile::Regular => zpq_blake2_160::KeyMode::Regular,
                    PqProfile::HighVolume => zpq_blake2_160::KeyMode::Custody,
                };
                let sk = zpq_blake2_160::SigningKey::from_seed(mode, exp_k, exp_s);
                let pk_expected = sk.public_key();
                if network == NetworkType::Regtest && profile == PqProfile::Regular && account == AccountId::ZERO && index == PqKeyIndex::ZERO {
                    init_regtest_activations_on_thread();
                    let mut signer =
                        SeedPqSigner::new(&secret, &WalletNetwork::Regtest, 5.into()).unwrap();
                    let recs = signer
                        .keygen_public(account, origin.policy, index..index.saturating_add(1))
                        .unwrap();
                    assert_eq!(recs[0].public_key, pk_expected);
                }
            }
        }
    }

    // Negative control: swapping two tag bytes must fail against independent oracle
    assert_negative_control_fails("key-1 swapped tag bytes", || {
        let origin = PqKeyOrigin {
            network: NetworkType::Regtest,
            account: AccountId::ZERO,
            policy: PqKeyPolicy::first_slice(),
            index: PqKeyIndex::ZERO,
        };
        let swapped_tag = [PqProfile::Regular.code(), PqScheme::Bonsai.code()];
        let (bad_k, bad_s) = independent_derive_pq_key_material(
            PROVISIONAL_CONTEXT_STRING,
            PROVISIONAL_ZIP_NUMBER,
            &seed_252,
            NetworkType::Regtest.coin_type(),
            0,
            0,
            &swapped_tag,
        )
        .unwrap();
        let mat = derive_pq_key_material(&secret, &origin).unwrap();
        assert_eq!(&mat.expose_secret()[..40], &bad_k);
        assert_eq!(&mat.expose_secret()[40..60], &bad_s);
    });
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    /// `key-1` randomized property: `derive_pq_key_material` always equals the
    /// independent ZIP 32 BLAKE2b oracle for arbitrary valid seeds/origins.
    #[test]
    fn key_1_proptest_matches_independent_oracle(
        seed in arb_seed(),
        network in arb_network(),
        profile in arb_profile(),
        account_u32 in arb_hardened_u32(),
        index_u32 in arb_hardened_u32(),
    ) {
        let secret = SecretVec::new(seed.clone());
        let account = AccountId::try_from(account_u32).unwrap();
        let index = PqKeyIndex::new(index_u32).unwrap();
        let origin = PqKeyOrigin {
            network,
            account,
            policy: PqKeyPolicy {
                scheme: PqScheme::Bonsai,
                profile,
            },
            index,
        };
        let tag = [PqScheme::Bonsai.code(), profile.code()];
        let (exp_k, exp_s) = independent_derive_pq_key_material(
            PROVISIONAL_CONTEXT_STRING,
            PROVISIONAL_ZIP_NUMBER,
            &seed,
            network.coin_type(),
            account_u32,
            index_u32,
            &tag,
        ).unwrap();
        let got = derive_pq_key_material(&secret, &origin).unwrap();
        prop_assert_eq!(&got.expose_secret()[..40], &exp_k);
        prop_assert_eq!(&got.expose_secret()[40..60], &exp_s);
    }

    /// `key-2`: Every origin field separates both 20-byte halves of K and S;
    /// S differs across profiles and across all three networks.
    #[test]
    fn key_2_proptest_every_origin_field_separates_keys(
        seed in arb_seed(),
        account_u32 in 0u32..((1u32 << 31) - 2),
        index_u32 in 0u32..((1u32 << 31) - 2),
        network in arb_network(),
        profile in arb_profile(),
    ) {
        let secret = SecretVec::new(seed.clone());
        let base_origin = PqKeyOrigin {
            network,
            account: AccountId::try_from(account_u32).unwrap(),
            policy: PqKeyPolicy {
                scheme: PqScheme::Bonsai,
                profile,
            },
            index: PqKeyIndex::new(index_u32).unwrap(),
        };
        let base = derive_pq_key_material(&secret, &base_origin).unwrap();
        let b = base.expose_secret();

        let assert_fully_distinct = |other: &[u8; 60]| {
            assert_ne!(&b[0..20], &other[0..20], "first 20 bytes of K collided");
            assert_ne!(&b[20..40], &other[20..40], "second 20 bytes of K collided");
            assert_ne!(&b[40..60], &other[40..60], "public seed S collided");
        };

        // Flip seed bit
        let mut flipped_seed = seed.clone();
        flipped_seed[0] ^= 1;
        let m_seed = derive_pq_key_material(&SecretVec::new(flipped_seed), &base_origin).unwrap();
        assert_fully_distinct(m_seed.expose_secret());

        // Change account
        let mut o_acc = base_origin;
        o_acc.account = AccountId::try_from(account_u32 + 1).unwrap();
        assert_fully_distinct(derive_pq_key_material(&secret, &o_acc).unwrap().expose_secret());

        // Change index
        let mut o_idx = base_origin;
        o_idx.index = PqKeyIndex::new(index_u32 + 1).unwrap();
        assert_fully_distinct(derive_pq_key_material(&secret, &o_idx).unwrap().expose_secret());

        // Change profile
        let mut o_prof = base_origin;
        o_prof.policy.profile = match profile {
            PqProfile::Regular => PqProfile::HighVolume,
            PqProfile::HighVolume => PqProfile::Regular,
        };
        assert_fully_distinct(derive_pq_key_material(&secret, &o_prof).unwrap().expose_secret());

        // Mainnet vs Testnet/Regtest are pairwise distinct (Testnet vs Regtest separation
        // is tracked separately in `key_2_strict_testnet_and_regtest_keys_must_differ` due to
        // the upstream wallet-libraries #479 vs valargroup/zips#45 two-byte tag conflict).
        let main_mat = {
            let mut o = base_origin;
            o.network = NetworkType::Main;
            *derive_pq_key_material(&secret, &o).unwrap().expose_secret()
        };
        for other_net in [NetworkType::Test, NetworkType::Regtest] {
            let mut o = base_origin;
            o.network = other_net;
            let other_mat = *derive_pq_key_material(&secret, &o).unwrap().expose_secret();
            prop_assert_ne!(&main_mat[0..20], &other_mat[0..20]);
            prop_assert_ne!(&main_mat[20..40], &other_mat[20..40]);
            prop_assert_ne!(&main_mat[40..60], &other_mat[40..60]);
        }
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "SPEC CONFLICT (key-2, wallet-libraries#479 vs zips#45): wallet-libraries#479 uses a 2-byte tag [scheme, mode] without a network byte, so Testnet and Regtest derive identical keys"
)]
fn key_2_strict_testnet_and_regtest_keys_must_differ() {
    let secret = SecretVec::new(vec![0x55u8; 32]);
    let mut o_test = PqKeyOrigin {
        network: NetworkType::Test,
        account: AccountId::ZERO,
        policy: PqKeyPolicy::first_slice(),
        index: PqKeyIndex::ZERO,
    };
    let m_test = derive_pq_key_material(&secret, &o_test).unwrap();
    o_test.network = NetworkType::Regtest;
    let m_reg = derive_pq_key_material(&secret, &o_test).unwrap();
    assert_ne!(
        m_test.expose_secret(),
        m_reg.expose_secret(),
        "zips#45 key-2 requires Testnet and Regtest keys to differ"
    );
}

#[test]
fn key_2_negative_control_dropping_network_byte_collides_testnet_and_regtest() {
    assert_negative_control_fails("key-2 missing network byte", || {
        let seed = [0x55u8; 32];
        // Tag omitting network differentiation (0 for both Testnet and Regtest)
        let broken_tag = [1u8, 0];
        let (k_test, s_test) = independent_derive_pq_key_material(
            PROVISIONAL_CONTEXT_STRING,
            PROVISIONAL_ZIP_NUMBER,
            &seed,
            NetworkType::Test.coin_type(),
            0,
            0,
            &broken_tag,
        )
        .unwrap();
        let (k_reg, s_reg) = independent_derive_pq_key_material(
            PROVISIONAL_CONTEXT_STRING,
            PROVISIONAL_ZIP_NUMBER,
            &seed,
            NetworkType::Regtest.coin_type(),
            0,
            0,
            &broken_tag,
        )
        .unwrap();
        assert_ne!(k_test, k_reg);
        assert_ne!(s_test, s_reg);
    });
}

// ---------------------------------------------------------------------------
// key-3: Derivation inputs are bounded
// ---------------------------------------------------------------------------

#[test]
fn key_3_derivation_inputs_are_bounded() {
    let valid_origin = PqKeyOrigin {
        network: NetworkType::Regtest,
        account: AccountId::try_from((1u32 << 31) - 1).unwrap(),
        policy: PqKeyPolicy::first_slice(),
        index: PqKeyIndex::new((1u32 << 31) - 1).unwrap(),
    };

    // Accepted boundaries: 32 and 252 bytes, index/account 2^31 - 1
    assert!(derive_pq_key_material(&SecretVec::new(vec![0x11; 32]), &valid_origin).is_ok());
    assert!(derive_pq_key_material(&SecretVec::new(vec![0x22; 252]), &valid_origin).is_ok());

    // Refused seed lengths: 0, 31, 253
    for bad_len in [0usize, 31, 253] {
        let err = derive_pq_key_material(&SecretVec::new(vec![0x33; bad_len]), &valid_origin)
            .unwrap_err();
        assert!(matches!(err, DerivationError::Zip32(_)));
    }

    // Refused account & index >= 2^31
    assert!(AccountId::try_from(1u32 << 31).is_err());
    assert!(PqKeyIndex::new(1u32 << 31).is_none());
    assert!(PqKeyIndex::new(u32::MAX).is_none());

    // Refused unknown tag bytes: scheme 0/2, profile 2
    assert!(PqScheme::from_code(0).is_none());
    assert!(PqScheme::from_code(2).is_none());
    assert!(PqProfile::from_code(2).is_none());

    // Negative control: reducing index modulo 2^31 accepts 2^31 and collides with index 0
    assert_negative_control_fails("key-3 modulo 2^31 index wrap", || {
        let wrapped = (1u32 << 31) & ((1u32 << 31) - 1);
        let idx = PqKeyIndex::new(wrapped);
        assert!(idx.is_none(), "2^31 must be rejected, not wrapped to 0");
    });
}

// ---------------------------------------------------------------------------
// key-4: Placeholder constants refuse Mainnet
// ---------------------------------------------------------------------------

#[test]
fn key_4_vizor_entrypoints_refuse_mainnet_even_when_bonsai_configured() {
    init_regtest_activations_on_thread();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("mainnet.db");
    let path_str = path.to_str().unwrap();
    let mnemonic = keys::generate_mnemonic();
    let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (uuid, _) =
        keys::init_db_and_create_account(path_str, WalletNetwork::Main, &seed, None, "Main")
            .unwrap();

    // Vizor's receive and routing entrypoints refuse Mainnet
    let err = keys::receive_bonsai_address(
        path_str,
        WalletNetwork::Main,
        &uuid,
        Some(mnemonic.as_bytes()),
    )
    .unwrap_err();
    assert!(err.contains("Regtest"), "unexpected error: {err}");

    let main_tu = zcash_keys::address::UnifiedAddress::from_pq_transparent_receiver(
        zcash_address::unified::PqScheme::Bonsai,
        [0x77; 32],
        None,
        None,
    )
    .to_zcash_address(NetworkType::Main)
    .to_string();
    assert!(should_route(path_str, WalletNetwork::Main, &uuid, &main_tu).is_err());
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (key-4): zakura-pq-keys @ f662b20c predates wallet-libraries#463 and allows Mainnet derivation & SeedPqSigner creation when NU8 activation is configured"
)]
fn key_4_strict_sdk_provisional_derivation_and_signer_must_refuse_mainnet() {
    let seed = SecretVec::new(vec![0x42u8; 64]);
    let main_origin = PqKeyOrigin {
        network: NetworkType::Main,
        account: AccountId::ZERO,
        policy: PqKeyPolicy::first_slice(),
        index: PqKeyIndex::ZERO,
    };
    assert!(
        derive_pq_key_material(&seed, &main_origin).is_err(),
        "provisional constants MUST refuse Mainnet derivation"
    );

    // Even if Mainnet had NU8 scheduled, SeedPqSigner must refuse while provisional
    assert!(
        SeedPqSigner::new(&seed, &WalletNetwork::Main, BlockHeight::from_u32(10)).is_err()
    );
}

// ---------------------------------------------------------------------------
// key-6: The profile survives restart and restore
// ---------------------------------------------------------------------------

#[test]
fn key_6_profile_and_pubkey_survive_wallet_reopen_and_seed_restore() {
    init_regtest_activations_on_thread();
    let dir = tempfile::tempdir().unwrap();
    let path1 = dir.path().join("orig.db");
    let path1_s = path1.to_str().unwrap();
    let mnemonic = keys::generate_mnemonic();
    let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (uuid1, _) =
        keys::init_db_and_create_account(path1_s, WalletNetwork::Regtest, &seed, None, "Orig")
            .unwrap();
    let id1 = keys::parse_account_uuid(&uuid1).unwrap();

    // Provision keys and record public keys
    let mut db = open_wallet_db_for_read(path1_s, WalletNetwork::Regtest).unwrap();
    db.update_chain_tip(20.into()).unwrap();
    let mut signer = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    let range = db.pq_transparent_refill_range(id1).unwrap().unwrap();
    db.provision_pq_transparent_keys(id1, &mut signer, range.clone())
        .unwrap();
    drop(db);

    let read_stored = |p: &str| -> Vec<(u32, u8, Vec<u8>)> {
        let conn = open_wallet_raw_conn_with_timeout(p, READ_DB_BUSY_TIMEOUT).unwrap();
        let mut stmt = conn
            .prepare(
                "SELECT k.key_index, p.profile, k.public_key
                 FROM pq_transparent_keys k
                 JOIN pq_transparent_key_pools p ON p.account_id = k.account_id
                 ORDER BY k.key_index",
            )
            .unwrap();
        stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap()
    };
    let before = read_stored(path1_s);
    assert!(!before.is_empty());

    // Restart: reopen DB and verify identical stored profile & public keys
    let after_reopen = read_stored(path1_s);
    assert_eq!(before, after_reopen);

    // Restore from seed into a fresh DB
    let path2 = dir.path().join("restored.db");
    let path2_s = path2.to_str().unwrap();
    let (uuid2, _) =
        keys::init_db_and_create_account(path2_s, WalletNetwork::Regtest, &seed, None, "Restored")
            .unwrap();
    let id2 = keys::parse_account_uuid(&uuid2).unwrap();
    let mut db2 = open_wallet_db_for_read(path2_s, WalletNetwork::Regtest).unwrap();
    db2.update_chain_tip(20.into()).unwrap();
    let mut signer2 = SeedPqSigner::new(&seed, &WalletNetwork::Regtest, 21.into()).unwrap();
    let range2 = db2.pq_transparent_refill_range(id2).unwrap().unwrap();
    db2.provision_pq_transparent_keys(id2, &mut signer2, range2)
        .unwrap();
    drop(db2);

    assert_eq!(before, read_stored(path2_s));

    // Negative control: loading a HighVolume key under Regular profile produces a different pubkey
    assert_negative_control_fails("key-6 wrong profile on load", || {
        let hv_origin = PqKeyOrigin {
            network: NetworkType::Regtest,
            account: AccountId::ZERO,
            policy: PqKeyPolicy {
                scheme: PqScheme::Bonsai,
                profile: PqProfile::HighVolume,
            },
            index: PqKeyIndex::ZERO,
        };
        let hv_mat = derive_pq_key_material(&seed, &hv_origin).unwrap();
        let hv_bytes = hv_mat.expose_secret();
        let hv_pk = zpq_blake2_160::SigningKey::from_seed(
            zpq_blake2_160::KeyMode::Custody,
            hv_bytes[0..40].try_into().unwrap(),
            hv_bytes[40..60].try_into().unwrap(),
        )
        .public_key();
        // Compare against stored Regular key at index 0
        assert_eq!(before[0].2.as_slice(), hv_pk.as_slice());
    });
}

// ---------------------------------------------------------------------------
// key-7: Secrets are erased and never printed
// ---------------------------------------------------------------------------

#[test]
fn key_7_secret_material_debug_and_errors_never_leak_secret_bytes() {
    let seed_bytes: Vec<u8> = (0xA0u8..0xE0u8).collect();
    let seed = SecretVec::new(seed_bytes.clone());
    let origin = PqKeyOrigin {
        network: NetworkType::Regtest,
        account: AccountId::ZERO,
        policy: PqKeyPolicy::first_slice(),
        index: PqKeyIndex::ZERO,
    };
    let mat = derive_pq_key_material(&seed, &origin).unwrap();
    let secret_hex = hex::encode(mat.expose_secret());
    let first_chunk_hex = hex::encode(&mat.expose_secret()[..8]);

    let dbg = format!("{mat:?}");
    assert!(dbg.contains("redacted"), "Debug must redact: {dbg}");
    assert!(!dbg.contains(&secret_hex));
    assert!(!dbg.contains(&first_chunk_hex));

    // Verify Debug on SeedPqSigner error paths doesn't expose raw seed bytes
    // (Note: SeedPqSigner::new defers seed-length validation until keygen_public/sign.)
    init_regtest_activations_on_thread();
    let short_seed = SecretVec::new(vec![0xDE; 10]);
    let mut bad_signer =
        SeedPqSigner::new(&short_seed, &WalletNetwork::Regtest, 5.into()).unwrap();
    let err = bad_signer
        .keygen_public(
            AccountId::ZERO,
            PqKeyPolicy::first_slice(),
            PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
        )
        .unwrap_err();
    let err_str = format!("{err:?} {err}");
    assert!(!err_str.contains("dedede"));

    // Negative control: formatting raw bytes would leak the secret
    assert_negative_control_fails("key-7 unredacted debug", || {
        let leaked = format!("{:02x?}", mat.expose_secret());
        assert!(!leaked.contains(&format!("{:02x}", mat.expose_secret()[0])));
    });
}

// ---------------------------------------------------------------------------
// context-1: The signed message matches the protocol framing
// ---------------------------------------------------------------------------

proptest! {
    #![proptest_config(ProptestConfig::with_cases(4))]

    /// `context-1`: Regtest signer produces signatures that verify independently
    /// over `16 || "ZCASH/PQ/OUT/regtest" || 00 || 01 || digest` (55 bytes),
    /// and fail over Mainnet and Testnet framings.
    #[test]
    fn context_1_proptest_signed_message_matches_protocol_framing(
        seed in arb_seed(),
        digest in any::<[u8; 32]>(),
    ) {
        init_regtest_activations_on_thread();
        let secret = SecretVec::new(seed);
        let mut signer = SeedPqSigner::new(&secret, &WalletNetwork::Regtest, 5.into()).unwrap();
        let policy = PqKeyPolicy::first_slice();
        let pk_rec = signer
            .keygen_public(AccountId::ZERO, policy, PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap())
            .unwrap()
            .pop()
            .unwrap();
        let ctx = signing_context(NetworkType::Regtest, ParameterSet::Bonsai).to_vec();
        let sigs = signer
            .sign(&[PqSignRequest {
                origin: pk_rec.origin,
                message: digest.to_vec(),
                ctx,
            }])
            .unwrap();
        let sig = &sigs[0].0;

        prop_assert!(independent_verify_framed(&pk_rec.public_key, NetworkType::Regtest, &digest, sig));
        prop_assert!(!independent_verify_framed(&pk_rec.public_key, NetworkType::Main, &digest, sig));
        prop_assert!(!independent_verify_framed(&pk_rec.public_key, NetworkType::Test, &digest, sig));
    }
}

#[test]
fn context_1_negative_control_omitting_len_or_wrong_network_name_fails_verification() {
    init_regtest_activations_on_thread();
    let secret = SecretVec::new(vec![0x33u8; 64]);
    let mut signer = SeedPqSigner::new(&secret, &WalletNetwork::Regtest, 5.into()).unwrap();
    let pk_rec = signer
        .keygen_public(
            AccountId::ZERO,
            PqKeyPolicy::first_slice(),
            PqKeyIndex::ZERO..PqKeyIndex::new(1).unwrap(),
        )
        .unwrap()
        .pop()
        .unwrap();
    let digest = [0x99u8; 32];
    let sig = signer
        .sign(&[PqSignRequest {
            origin: pk_rec.origin,
            message: digest.to_vec(),
            ctx: signing_context(NetworkType::Regtest, ParameterSet::Bonsai).to_vec(),
        }])
        .unwrap()
        .pop()
        .unwrap()
        .0;

    // Negative control: omitting len prefix fails independent verification
    assert_negative_control_fails("context-1 omitted length prefix", || {
        let mut no_len = signing_context(NetworkType::Regtest, ParameterSet::Bonsai).to_vec();
        no_len.extend_from_slice(&digest);
        assert!(zpq_blake2_160::verify(&pk_rec.public_key, &no_len, &sig));
    });
}

// ---------------------------------------------------------------------------
// context-2 & context-3: Own-network spends only & batch atomicity
// ---------------------------------------------------------------------------

#[test]
fn context_2_and_3_network_mismatch_and_batch_atomicity() {
    init_regtest_activations_on_thread();
    let secret = SecretVec::new(vec![0x77u8; 64]);
    let mut signer = SeedPqSigner::new(&secret, &WalletNetwork::Regtest, 5.into()).unwrap();

    let good_origin = PqKeyOrigin {
        network: NetworkType::Regtest,
        account: AccountId::ZERO,
        policy: PqKeyPolicy::first_slice(),
        index: PqKeyIndex::ZERO,
    };
    let good_req = PqSignRequest {
        origin: good_origin,
        message: vec![0xAA; 32],
        ctx: signing_context(NetworkType::Regtest, ParameterSet::Bonsai).to_vec(),
    };

    // Wrong origin.network is refused
    for foreign in [NetworkType::Main, NetworkType::Test] {
        let mut bad = good_req.clone();
        bad.origin.network = foreign;
        assert_eq!(
            signer.sign(&[bad]).unwrap_err(),
            PqSignerError::NetworkMismatch {
                signer: NetworkType::Regtest,
                request: foreign,
            }
        );
    }

    // Context > 255 bytes is refused
    let mut long_ctx = good_req.clone();
    long_ctx.ctx = vec![0x41; 256];
    assert_eq!(
        signer.sign(&[long_ctx]).unwrap_err(),
        PqSignerError::ContextTooLong(256)
    );

    // context-3: One bad request at ANY position in a batch stops the entire batch
    for bad_pos in 0..3 {
        let mut batch = vec![good_req.clone(), good_req.clone(), good_req.clone()];
        batch[bad_pos].origin.network = NetworkType::Main;
        assert!(
            signer.sign(&batch).is_err(),
            "batch with bad request at position {bad_pos} must fail atomically"
        );
    }
}

#[test]
#[cfg_attr(
    not(feature = "bonsai-conformance-strict"),
    ignore = "CONFORMANCE GAP (context-2): SeedPqSigner @ f662b20c predates wallet-libraries#463 and accepts caller-supplied Mainnet ctx & non-32-byte messages on a Regtest signer"
)]
fn context_2_strict_regtest_signer_must_refuse_foreign_ctx_and_non_32b_message() {
    init_regtest_activations_on_thread();
    let secret = SecretVec::new(vec![0x77u8; 64]);
    let mut signer = SeedPqSigner::new(&secret, &WalletNetwork::Regtest, 5.into()).unwrap();
    let origin = PqKeyOrigin {
        network: NetworkType::Regtest,
        account: AccountId::ZERO,
        policy: PqKeyPolicy::first_slice(),
        index: PqKeyIndex::ZERO,
    };

    // Mainnet signing context on a Regtest signer MUST be refused
    let mainnet_ctx_req = PqSignRequest {
        origin,
        message: vec![0xBB; 32],
        ctx: signing_context(NetworkType::Main, ParameterSet::Bonsai).to_vec(),
    };
    assert!(
        signer.sign(&[mainnet_ctx_req]).is_err(),
        "Regtest signer MUST refuse Mainnet spend context"
    );

    // Non-32-byte message MUST be refused
    let non_digest_req = PqSignRequest {
        origin,
        message: b"not a 32-byte digest".to_vec(),
        ctx: signing_context(NetworkType::Regtest, ParameterSet::Bonsai).to_vec(),
    };
    assert!(
        signer.sign(&[non_digest_req]).is_err(),
        "Signer MUST refuse message other than 32-byte digest"
    );
}
