//! Byte-driven replay entrypoints for coverage-guided fuzzing (`qa/fuzz/bonsai/`),
//! matching Zakura's `fuzz-impl` / `p2p-fuzz` thin-target architecture.
//!
//! Targets 1 and 2 combine raw-byte no-panic probing with **structure-aware**
//! encoding so fuzz inputs reliably penetrate Bech32m/F4Jumble checksums and
//! postcard PCZT v3 framing to exercise post-parse invariants.
//!
//! Gated strictly behind `#[cfg(feature = "bonsai-fuzz")]` so production builds
//! contain zero fuzz harness code.

use secrecy::SecretVec;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, BTreeSet};
use transparent::pq::{single_key, ParameterSet};
use zakura_pq_keys::{
    derive_pq_key_material, PqIssue, PqKeyIndex, PqKeyOrigin, PqKeyPolicy, PqPoolError,
    PqPoolState, PqProfile, PqScheme, PQ_KEY_WINDOW,
};
use zcash_address::{
    unified::{self, pq_lookup, Encoding, PqReceiver, PqScheme as AddrPqScheme},
    ZcashAddress,
};
use zcash_client_backend::pq_transparent::payment::Destination;
use zcash_keys::address::{Address, UnifiedAddress};
use zcash_primitives::transaction::{
    builder::PcztParts,
    pq::pczt as pq_pczt,
    TxVersion,
};
use zcash_protocol::consensus::{BlockHeight, BranchId, NetworkType};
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

fn check_address_candidate(s: &str, net: NetworkType, wnet: WalletNetwork) {
    // 1. No parser may panic on arbitrary or structured strings
    let _ = unified::Address::decode(s);
    let _ = unified::Uivk::decode(s);
    let _ = unified::Ufvk::decode(s);
    let _ = ZcashAddress::try_from_encoded(s);
    let decoded_keys = Address::decode(&wnet, s);

    // 2. If pq_lookup accepts `s`, uppercase and lowercase must produce identical canonical form
    if let Ok(parsed) = pq_lookup::parse(s, net) {
        let canon = parsed.canonical();
        let re_lower = pq_lookup::parse(canon, net).expect("canonical form must re-parse");
        let re_upper =
            pq_lookup::parse(&canon.to_uppercase(), net).expect("uppercase canonical must parse");
        assert_eq!(parsed.commitment(), re_lower.commitment());
        assert_eq!(parsed.commitment(), re_upper.commitment());
        assert_eq!(re_lower.canonical(), re_upper.canonical());
    }

    // 3. Vizor's `is_receiver` must NEVER return true for an address with Orchard or Sapling
    if is_receiver(s, wnet) {
        let Some(Address::Unified(ua)) = decoded_keys else {
            panic!("is_receiver returned true for non-unified address");
        };
        assert!(!ua.has_orchard(), "is_receiver must defer to Orchard when present");
        assert!(!ua.has_sapling(), "is_receiver must never match Sapling");
        assert!(ua.pq_transparent().is_some());
    }

    // 4. Destination classification must not panic and must copy scheme & commitment verbatim
    if let Ok(Some(Destination::PqTransparent(r))) =
        Destination::from_payment_address(&WalletNetwork::Regtest, BlockHeight::from_u32(20), s)
    {
        if let Some(Address::Unified(ua)) = Address::decode(&WalletNetwork::Regtest, s) {
            let (scheme, comm) = ua
                .pq_transparent()
                .expect("PqTransparent destination must have 0x04");
            assert_eq!(r.scheme(), scheme);
            assert_eq!(r.commitment(), comm);
            if r.scheme() == AddrPqScheme::Bonsai {
                assert!(r.address().starts_with("turegtest1"));
            }
        }
    }
}

/// Fuzz replay target 1: Unified Address, UIVK, `pq_lookup`, and Vizor receiver routing.
/// Covers ZIP properties `address-2`, `address-3`, `address-4`, `address-11`.
pub fn replay_pq_address_and_uivk(data: &[u8]) {
    ensure_fuzz_activations();
    if data.is_empty() {
        return;
    }
    let (net, wnet) = match data[0] % 3 {
        0 => (NetworkType::Main, WalletNetwork::Main),
        1 => (NetworkType::Test, WalletNetwork::Test),
        _ => (NetworkType::Regtest, WalletNetwork::Regtest),
    };

    // Raw string pass (no-panic fuzzing of Bech32m / F4Jumble / TLV parsers)
    let raw_s = String::from_utf8_lossy(&data[1..]);
    check_address_candidate(&raw_s, net, wnet);

    // Structure-aware pass: construct valid R2 PQ Unified Addresses from fuzz bytes so
    // post-parse invariants (canonical case, scheme preservation, Orchard preference,
    // `is_receiver`, `Destination`) execute on every fuzz input >= 36 bytes.
    if data.len() >= 36 {
        let scheme = match (data[1] % 4, data[2]) {
            (0, b) if b != 1 => AddrPqScheme::Unknown(b),
            _ => AddrPqScheme::Bonsai,
        };
        let commitment: [u8; 32] = data[3..35].try_into().unwrap();
        let flags = data[35];

        // Solo PQ R2 address (via pq_lookup::encode for Bonsai, or UnifiedAddress for any scheme)
        let solo_str = if scheme == AddrPqScheme::Bonsai && (flags & 2 != 0) {
            pq_lookup::encode(net, PqReceiver::new(scheme, commitment))
        } else {
            UnifiedAddress::from_pq_transparent_receiver(scheme, commitment, None, None)
                .to_zcash_address(net)
                .to_string()
        };
        let candidate = if flags & 1 != 0 && scheme == AddrPqScheme::Bonsai {
            solo_str.to_uppercase()
        } else {
            solo_str.clone()
        };
        check_address_candidate(&candidate, net, wnet);

        // Verify exact scheme & commitment survive decode on lowercase canonical encoding
        if let Some(Address::Unified(ua)) = Address::decode(&wnet, &solo_str) {
            assert_eq!(ua.pq_transparent(), Some((scheme, &commitment)));
            if net == NetworkType::Regtest && scheme == AddrPqScheme::Bonsai {
                assert!(is_receiver(&solo_str, WalletNetwork::Regtest));
            }
        } else {
            panic!("freshly encoded R2 PQ UnifiedAddress must decode");
        }

        // Also probe PQ + Orchard companion (must prefer Orchard, so is_receiver == false)
        if flags & 4 != 0 {
            let usk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
                &WalletNetwork::Regtest,
                &[0x42u8; 32],
                AccountId::ZERO,
            )
            .unwrap();
            let orchard_addr = orchard::keys::FullViewingKey::from(usk.orchard())
                .address_at(u32::from(data[2]), orchard::keys::Scope::External);
            let with_orchard = UnifiedAddress::from_receivers(
                Some(orchard_addr),
                None,
                None,
                None,
                None,
            )
            .unwrap()
            .with_pq_transparent_receiver(scheme, commitment)
            .unwrap()
            .to_zcash_address(net)
            .to_string();
            assert!(!is_receiver(&with_orchard, wnet));
            check_address_candidate(&with_orchard, net, wnet);
        }
    }
}

fn check_pczt_v3_candidate(
    candidate: &[u8],
    target: BlockHeight,
    must_parse: bool,
    expected_fee: Option<u64>,
) {
    // Hardware refusal gate: ANY PCZT v3 payload MUST be rejected before device work
    if candidate.starts_with(b"PCZT\x03\x00\x00\x00") {
        assert!(
            keystone::ensure_supported_pczt(candidate).is_err(),
            "Keystone MUST reject PCZT v3"
        );
        assert!(
            keystone::encode_pczt_to_ur(candidate).is_err(),
            "Keystone UR encoder MUST reject PCZT v3"
        );
        assert!(
            sync_pczt::prepare_pczt_for_keystone_batch(candidate).is_err(),
            "Keystone batch prep MUST reject PCZT v3"
        );
        assert!(
            ledger::finalize_pczt_signing(candidate, &[]).is_err(),
            "Ledger MUST reject PCZT v3"
        );
    }

    match ::pczt::v3::Pczt::parse(candidate, &WalletNetwork::Regtest, target) {
        Ok(pczt) => {
            let reserialized = pczt.serialize();
            let reparsed = ::pczt::v3::Pczt::parse(&reserialized, &WalletNetwork::Regtest, target)
                .expect("parsed PCZT v3 must round-trip serialize/parse");
            let fee = reparsed.fee().expect("validated PCZT v3 must compute fee");
            if let Some(exp) = expected_fee {
                assert_eq!(fee.into_u64(), exp);
            }
            let _ = reparsed.ironwood_outputs();
            // Self-combine idempotence: combining any parsed PCZT with an identical copy must succeed
            let combined = pczt
                .combine(reparsed)
                .expect("self-combining an identical parsed PCZT v3 must succeed");
            assert_eq!(combined.serialize(), reserialized);
        }
        Err(e) if must_parse => panic!("structured valid PCZT v3 failed to parse: {e:?}"),
        Err(_) => {}
    }
}

/// Fuzz replay target 2: PCZT v3 parsing, Combiner idempotence, fee safety,
/// and Keystone/Ledger hardware refusal gates.
/// Covers ZIP properties `transaction-3`, `transaction-11`, `device-omission-gate`.
pub fn replay_pczt_v3_and_signing_checks(data: &[u8]) {
    ensure_fuzz_activations();
    let target = BlockHeight::from_u32(21);

    // 1. Raw byte pass + v3-prefixed raw pass
    check_pczt_v3_candidate(data, target, false, None);
    let mut v3_prefixed = Vec::with_capacity(8 + data.len());
    v3_prefixed.extend_from_slice(b"PCZT\x03\x00\x00\x00");
    v3_prefixed.extend_from_slice(data);
    check_pczt_v3_candidate(&v3_prefixed, target, false, None);

    // 2. Structure-aware pass: construct a valid v3 PCZT from fuzz bytes so `Pczt::parse`,
    //    fee conservation, serialize/parse round-trip, self-combine idempotence, hardware gates,
    //    and single-byte near-valid wire mutations execute on every fuzz input >= 56 bytes.
    if data.len() >= 56 {
        let pk_40: [u8; 40] = data[0..40].try_into().unwrap();
        let body = single_key::body(ParameterSet::Bonsai, &pk_40).unwrap();
        let in_comm = single_key::commitment(ParameterSet::Bonsai, &pk_40).unwrap();
        let txid: [u8; 32] = {
            let mut t = [0u8; 32];
            t[..8].copy_from_slice(&data[40..48]);
            t[0] |= 1; // avoid null txid
            t
        };
        let coin_val = 200_000u64 + (u64::from(u16::from_le_bytes([data[48], data[49]])) * 100);
        let send_val = 10_000u64 + (u64::from(data[50]) * 500);
        let has_change = data[51] & 1 != 0;
        let change_val = if has_change {
            (coin_val - send_val).saturating_sub(15_000)
        } else {
            0
        };
        let out_comm = [data[52]; 32];
        let mut pq_outputs = vec![
            pq_pczt::Output::parse(send_val, 0, 1, out_comm, None, BTreeMap::new()).unwrap(),
        ];
        if has_change && change_val > 0 {
            pq_outputs.push(
                pq_pczt::Output::parse(change_val, 0, 1, in_comm, None, BTreeMap::new()).unwrap(),
            );
        }
        let outputs_sum = send_val + if has_change { change_val } else { 0 };
        let expected_fee = coin_val - outputs_sum;

        let pq_input = pq_pczt::Input::parse(
            txid,
            u32::from(data[53] % 4),
            None,
            coin_val,
            0,
            1,
            in_comm,
            body.0,
            None,
            None,
            None,
            BTreeMap::new(),
        )
        .unwrap();
        let pq_bundle = pq_pczt::Bundle::parse(vec![pq_input], pq_outputs).unwrap();
        let parts = PcztParts {
            params: WalletNetwork::Regtest,
            version: TxVersion::V7,
            consensus_branch_id: BranchId::Nu8,
            lock_time: 0,
            expiry_height: BlockHeight::from_u32(40),
            transparent: None,
            sapling: None,
            orchard: None,
            ironwood: None,
            pq_transparent: Some(pq_bundle),
        };
        let valid_bytes = ::pczt::v3::Pczt::from_parts(parts, target)
            .expect("structured valid PCZT v3 must build")
            .serialize();

        // Must parse, preserve exact fee, self-combine idempotently, and fail all hardware gates
        check_pczt_v3_candidate(&valid_bytes, target, true, Some(expected_fee));

        // Also fuzz a single-byte mutation inside the serialized v3 payload (after the 8-byte header)
        if valid_bytes.len() > 8 {
            let mut mutated = valid_bytes;
            let pos = 8 + (usize::from(data[54]) % (mutated.len() - 8));
            mutated[pos] ^= data[55].max(1);
            check_pczt_v3_candidate(&mutated, target, false, None);
        }
    }
}

/// Fuzz replay target 3: PQ key derivation boundaries, origin separation, secret redaction,
/// and single-key bodies.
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
    let _reserved = data[9];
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
        let valid_seed_len = (32..=252).contains(&seed_slice.len());

        // Invalid seed lengths must ALWAYS fail; Test/Regtest with valid seed must succeed.
        // Do NOT assert `is_ok()` for Mainnet so this target stays valid once `key-4`
        // refuses provisional Mainnet derivation upstream (wallet-libraries#463).
        if !valid_seed_len {
            assert!(res.is_err());
        } else if net != NetworkType::Main {
            assert!(res.is_ok());
        }

        if let Ok(mat) = res {
            // Determinism
            let mat2 = derive_pq_key_material(&secret, &origin).expect("deterministic re-derive");
            assert_eq!(mat.expose_secret(), mat2.expose_secret());

            // key-2: opposite profile must separate both 20-byte halves of K and S
            let other_profile = match profile {
                PqProfile::Regular => PqProfile::HighVolume,
                PqProfile::HighVolume => PqProfile::Regular,
            };
            let mut alt = origin;
            alt.policy.profile = other_profile;
            if let Ok(alt_mat) = derive_pq_key_material(&secret, &alt) {
                assert_ne!(&mat.expose_secret()[0..20], &alt_mat.expose_secret()[0..20]);
                assert_ne!(&mat.expose_secret()[20..40], &alt_mat.expose_secret()[20..40]);
                assert_ne!(&mat.expose_secret()[40..60], &alt_mat.expose_secret()[40..60]);
            }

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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fuzz_targets_execute_structure_aware_paths_without_panic() {
        // Target 1: exercises solo Bonsai, unknown scheme, uppercase, and Orchard companion
        for flags in [0u8, 1, 2, 3, 4, 7] {
            let mut data = vec![2u8, 1, 0x7f]; // Regtest, Bonsai, unknown scheme code
            data.extend_from_slice(&[0xAB; 32]);
            data.push(flags);
            replay_pq_address_and_uivk(&data);
        }
        let mut unk_data = vec![2u8, 0, 0x7f];
        unk_data.extend_from_slice(&[0xCD; 32]);
        unk_data.push(4);
        replay_pq_address_and_uivk(&unk_data);

        // Target 2: exercises valid structured PCZT v3 parse + fee + self-combine + mutation
        for has_change in [0u8, 1] {
            let mut data = vec![0x42u8; 40]; // pk_40
            data.extend_from_slice(&[0x11; 8]); // txid prefix
            data.extend_from_slice(&100u16.to_le_bytes()); // coin_val offset
            data.push(5); // send_val offset
            data.push(has_change);
            data.push(0xEE); // out_comm
            data.push(0); // prevout_index
            data.push(12); // mutation offset
            data.push(0x55); // mutation mask
            replay_pczt_v3_and_signing_checks(&data);
        }

        // Target 3: exercises all networks (Main/Test/Regtest), key-2 separation, key-7 redaction, tx-10
        for net_byte in [0u8, 1, 2] {
            let mut data = vec![net_byte];
            data.extend_from_slice(&0u32.to_le_bytes()); // account 0
            data.extend_from_slice(&7u32.to_le_bytes()); // index 7
            data.push(1); // reserved
            data.push(0); // Regular profile
            data.push(1); // Bonsai scheme
            data.extend_from_slice(&[0x33u8; 40]); // 40-byte seed (also hits single_key::body!)
            replay_pq_derivation_and_contexts(&data);
        }

        // Target 4: exercises pool replenish, issue, receive, settle, reorg, from_parts
        replay_pq_pool_state_machine(&[0, 0, 1, 0, 2, 0, 3, 0, 4, 1, 5, 0x37, 0, 0, 1, 0]);
    }
}
