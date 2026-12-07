//! Byte-driven replay entrypoints for coverage-guided fuzzing (`qa/fuzz/bonsai/`),
//! matching Zakura's `fuzz-impl` / `p2p-fuzz` thin-target architecture.
//!
//! Gated strictly behind `#[cfg(feature = "bonsai-fuzz")]` so production builds
//! contain zero fuzz harness code.

use std::collections::BTreeSet;
use secrecy::SecretVec;
use sha2::{Digest, Sha256};
use transparent::pq::{single_key, ParameterSet};
use zakura_pq_keys::{
    derive_pq_key_material, PqIssue, PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqPoolError,
    PqPoolState, PqProfile, PqScheme, PQ_KEY_WINDOW,
};
use zcash_address::{
    unified::{self, pq_lookup, Encoding, PqScheme as AddrPqScheme},
    ZcashAddress,
};
use zcash_client_backend::pq_transparent::payment::Destination;
use zcash_keys::address::Address;
use zcash_protocol::consensus::{BlockHeight, NetworkType};
use zip32::AccountId;

use super::is_receiver;
use crate::wallet::{
    keystone, ledger,
    network::{
        configure_bonsai, configure_regtest_nu6_3_activation_height,
        configure_regtest_nu7_activation_height, WalletNetwork,
    },
    sync::pczt as sync_pczt,
};

fn ensure_fuzz_activations() {
    let _ = configure_regtest_nu6_3_activation_height(2);
    let _ = configure_regtest_nu7_activation_height(2);
    let _ = configure_bonsai(2, 5);
}

/// Fuzz replay target 1: Unified Address, UIVK, `pq_lookup`, and Vizor receiver routing.
/// Covers ZIP properties `address-1`..`address-8`, `address-11`.
pub fn replay_pq_address_and_uivk(data: &[u8]) {
    ensure_fuzz_activations();
    if data.is_empty() {
        return;
    }
    let net_sel = data[0] % 3;
    let (net, wnet) = match net_sel {
        0 => (NetworkType::Main, WalletNetwork::Main),
        1 => (NetworkType::Test, WalletNetwork::Test),
        _ => (NetworkType::Regtest, WalletNetwork::Regtest),
    };
    let s = String::from_utf8_lossy(&data[1..]);

    // 1. No parser may panic on arbitrary strings
    let _ = unified::Address::decode(&s);
    let _ = unified::Uivk::decode(&s);
    let _ = unified::Ufvk::decode(&s);
    let _ = ZcashAddress::try_from_encoded(&s);
    let decoded_keys = Address::decode(&wnet, &s);

    // 2. If pq_lookup accepts `s`, uppercase and lowercase must produce identical canonical form
    if let Ok(parsed) = pq_lookup::parse(&s, net) {
        let canon = parsed.canonical();
        let re_lower = pq_lookup::parse(canon, net).expect("canonical form must re-parse");
        let re_upper =
            pq_lookup::parse(&canon.to_uppercase(), net).expect("uppercase canonical must parse");
        assert_eq!(parsed.commitment(), re_lower.commitment());
        assert_eq!(parsed.commitment(), re_upper.commitment());
        assert_eq!(re_lower.canonical(), re_upper.canonical());
    }

    // 3. Vizor's `is_receiver` must NEVER return true for an address with Orchard or Sapling
    let is_rec = is_receiver(&s, wnet);
    if is_rec {
        let Some(Address::Unified(ua)) = decoded_keys else {
            panic!("is_receiver returned true for non-unified address");
        };
        assert!(!ua.has_orchard(), "is_receiver must defer to Orchard when present");
        assert!(!ua.has_sapling(), "is_receiver must never match Sapling");
        assert!(ua.pq_transparent().is_some());
    }

    // 4. Destination classification must not panic and must copy scheme & commitment verbatim
    if let Ok(Some(Destination::PqTransparent(r))) =
        Destination::from_payment_address(&WalletNetwork::Regtest, BlockHeight::from_u32(20), &s)
    {
        if let Some(Address::Unified(ua)) = Address::decode(&WalletNetwork::Regtest, &s) {
            let (scheme, comm) = ua.pq_transparent().expect("PqTransparent destination must have 0x04");
            assert_eq!(r.scheme(), scheme);
            assert_eq!(r.commitment(), comm);
            // If it's a valid Bonsai receiver without Orchard/Sapling, address encoding uses tu prefix
            if r.scheme() == AddrPqScheme::Bonsai {
                assert!(r.address().starts_with("turegtest1"));
            }
        }
    }
}

/// Fuzz replay target 2: PCZT v3 parsing, Combiner idempotence, fee safety,
/// and Keystone/Ledger hardware refusal gates.
/// Covers ZIP properties `transaction-2`, `transaction-3`, `transaction-11`, `device-*`.
pub fn replay_pczt_v3_and_signing_checks(data: &[u8]) {
    ensure_fuzz_activations();

    // 1. Hardware refusal gate: ANY PCZT v3 payload MUST be rejected before device work
    if data.starts_with(b"PCZT\x03\x00\x00\x00") {
        assert!(
            keystone::ensure_supported_pczt(data).is_err(),
            "Keystone MUST reject PCZT v3"
        );
        assert!(
            keystone::encode_pczt_to_ur(data).is_err(),
            "Keystone UR encoder MUST reject PCZT v3"
        );
        assert!(
            sync_pczt::prepare_pczt_for_keystone_batch(data).is_err(),
            "Keystone batch prep MUST reject PCZT v3"
        );
        assert!(
            ledger::finalize_pczt_signing(data, &[]).is_err(),
            "Ledger MUST reject PCZT v3"
        );
    }

    // Also probe mutated v3 prefix from arbitrary bytes
    let mut v3_prefixed = Vec::with_capacity(8 + data.len());
    v3_prefixed.extend_from_slice(b"PCZT\x03\x00\x00\x00");
    v3_prefixed.extend_from_slice(data);
    assert!(keystone::ensure_supported_pczt(&v3_prefixed).is_err());
    assert!(ledger::finalize_pczt_signing(&v3_prefixed, &[]).is_err());

    // 2. Arbitrary bytes into PCZT v3 parser must never panic
    let target = BlockHeight::from_u32(21);
    for candidate in [data, v3_prefixed.as_slice()] {
        if let Ok(pczt) = ::pczt::v3::Pczt::parse(candidate, &WalletNetwork::Regtest, target) {
            let reserialized = pczt.serialize();
            let reparsed = ::pczt::v3::Pczt::parse(&reserialized, &WalletNetwork::Regtest, target)
                .expect("parsed PCZT v3 must round-trip serialize/parse");
            let _ = reparsed.fee();
            let _ = reparsed.ironwood_outputs();
            // Self-combine idempotence: combining any parsed PCZT with an identical copy must succeed
            let combined = pczt
                .combine(reparsed)
                .expect("self-combining an identical parsed PCZT v3 must succeed");
            assert_eq!(combined.serialize(), reserialized);
        }
    }
}

/// Fuzz replay target 3: PQ key derivation boundaries, secret redaction, and single-key bodies.
/// Covers ZIP properties `key-2`, `key-3`, `key-7`, `transaction-10`.
pub fn replay_pq_derivation_and_contexts(data: &[u8]) {
    ensure_fuzz_activations();
    if data.len() < 12 {
        return;
    }
    let net = match data[0] % 3 {
        0 => NetworkType::Main,
        1 => NetworkType::Test,
        _ => NetworkType::Regtest,
    };
    let account_u32 = u32::from_le_bytes(data[1..5].try_into().unwrap());
    let index_u32 = u32::from_le_bytes(data[5..9].try_into().unwrap());
    let version = data[9];
    let profile_code = data[10];
    let scheme_code = data[11];
    let seed_slice = &data[12..];

    // Enforce bounded scheme/profile codes
    if scheme_code != 1 {
        assert!(PqScheme::from_code(scheme_code).is_none());
    }
    if profile_code > 1 {
        assert!(PqProfile::from_code(profile_code).is_none());
    }

    // Enforce hardened account/index bounds (< 2^31)
    let acc_res = AccountId::try_from(account_u32);
    let idx_res = PqKeyIndex::new(index_u32);
    assert_eq!(acc_res.is_ok(), account_u32 < (1u32 << 31));
    assert_eq!(idx_res.is_some(), index_u32 < (1u32 << 31));

    if let (Ok(account), Some(index), Some(profile)) =
        (acc_res, idx_res, PqProfile::from_code(profile_code))
    {
        let origin = PqKeyOrigin {
            network: net,
            account,
            policy: PqKeyPolicy {
                scheme: PqScheme::Bonsai,
                profile,
            },
            index,
        };
        let secret = SecretVec::new(seed_slice.to_vec());
        let res = derive_pq_key_material(&secret, &origin);
        let expect_ok = (32..=252).contains(&seed_slice.len());
        let _ = version;
        assert_eq!(res.is_ok(), expect_ok);

        if let Ok(mat) = res {
            // key-7: Debug must never contain secret bytes
            let dbg = format!("{mat:?}");
            assert!(!dbg.contains(&hex::encode(&mat.expose_secret()[..8])));
            assert!(!dbg.contains(&hex::encode(&mat.expose_secret()[20..28])));
        }
    }

    // transaction-10: single-key commitment oracle check on arbitrary pubkey bytes
    let body_res = single_key::body(ParameterSet::Bonsai, seed_slice);
    let comm_res = single_key::commitment(ParameterSet::Bonsai, seed_slice);
    assert_eq!(body_res.is_ok(), seed_slice.len() == 40);
    assert_eq!(comm_res.is_ok(), seed_slice.len() == 40);
    if let Ok(comm) = comm_res {
        let mut h = Sha256::new();
        h.update([0x28]);
        h.update(seed_slice);
        h.update([0xba]);
        let expected: [u8; 32] = h.finalize().into();
        assert_eq!(comm, expected);
    }
}

/// Fuzz replay target 4: `PqPoolState` window & restore invariant state machine.
/// Covers ZIP properties `settlement-3`, `settlement-4`.
pub fn replay_pq_pool_state_machine(data: &[u8]) {
    let mut pool = PqPoolState::new();
    let mut issued = BTreeSet::<u32>::new();
    let mut paid = BTreeSet::<u32>::new();
    let mut settled = BTreeSet::<u32>::new();

    for chunk in data.chunks(2) {
        let op = chunk[0] % 6;
        let arg = chunk.get(1).copied().unwrap_or(0);
        match op {
            0 => {
                if let Some(range) = pool.replenish_request() {
                    pool.record_provisioned(range).expect("valid replenish range");
                }
            }
            1 => match pool.issue(|idx| paid.contains(&idx.index())) {
                Ok(PqIssue::Fresh(idx)) | Ok(PqIssue::Reused(idx)) => {
                    let window_end = settled
                        .iter()
                        .next_back()
                        .map_or(PQ_KEY_WINDOW, |&h| (h + 1) + PQ_KEY_WINDOW);
                    assert!(idx.index() < window_end, "issued past window end");
                    issued.insert(idx.index());
                }
                Ok(PqIssue::Empty) | Err(PqPoolError::AwaitingSettlement) => {}
                Err(e) => panic!("unexpected PqPoolState::issue error: {e:?}"),
            },
            2 => {
                let idx_u32 = u32::from(arg % 64);
                if idx_u32 < pool.provisioned_end().index() {
                    pool.record_received(PqKeyIndex::new(idx_u32).unwrap());
                    paid.insert(idx_u32);
                }
            }
            3 => {
                let idx_u32 = u32::from(arg % 64);
                if paid.contains(&idx_u32) {
                    pool.record_settled(PqKeyIndex::new(idx_u32).unwrap());
                    settled.insert(idx_u32);
                }
            }
            4 => {
                // Reorg drops unsettled payment
                let idx_u32 = u32::from(arg % 64);
                if !settled.contains(&idx_u32) {
                    paid.remove(&idx_u32);
                }
            }
            _ => {
                // Fuzz PqPoolState::from_parts deserialization validation (settlement-4)
                let u = if arg & 1 == 0 {
                    None
                } else {
                    PqKeyIndex::new(u32::from((arg >> 1) & 15))
                };
                let s = if arg & 2 == 0 {
                    None
                } else {
                    PqKeyIndex::new(u32::from((arg >> 2) & 15))
                };
                let i = PqKeyIndex::new(u32::from((arg >> 3) & 15)).unwrap();
                let p = PqKeyIndex::new(u32::from((arg >> 4) & 15)).unwrap();
                if let Ok(loaded) = PqPoolState::from_parts(u, s, i, p) {
                    let received_end = loaded
                        .highest_used()
                        .map_or(PqKeyIndex::ZERO, |idx| idx.saturating_add(1));
                    assert!(loaded.issued_end() >= received_end);
                    assert!(loaded.issued_end() <= loaded.provisioned_end().max(received_end));
                    assert!(loaded.provisioned_end() <= loaded.discovery_end());
                    if let Some(hs) = loaded.highest_settled() {
                        assert!(loaded.highest_used().is_some_and(|hu| hs <= hu));
                    }
                }
            }
        }

        // Verify settlement-3 restore invariant after every action
        let mut h_settled: Option<u32> = None;
        let restored_end = loop {
            let end = h_settled.map_or(PQ_KEY_WINDOW, |h| (h + 1) + PQ_KEY_WINDOW);
            let next_h = settled.iter().copied().filter(|&i| i < end).next_back();
            if next_h == h_settled {
                break end;
            }
            h_settled = next_h;
        };
        assert_eq!(pool.discovery_end().index(), restored_end);
        for &idx in &issued {
            assert!(idx < restored_end, "restore missed issued index {idx}");
        }
    }
}
