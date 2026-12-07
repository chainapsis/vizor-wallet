//! Independent reference oracles, raw wire builders, and ZIP test interfaces
//! for `draft-valargroup-post-quantum-transparent-wallet` (valargroup/zips#45).
//!
//! Every oracle here is implemented from the ZIP specification using only
//! low-level hash/encoding primitives (`blake2`, `blake2b_simd`, `sha2`, `bech32`,
//! `zpq_blake2_160::verify`), independent of `zakura-pq-keys`, `zcash_address`,
//! and Vizor's wallet code.

use bech32::Fe32IterExt;
use blake2::{Blake2b512, Blake2s256};
use blake2b_simd::Params as Blake2bParams;
use sha2::{Digest, Sha256};
use std::sync::{Arc, Mutex};
use zcash_protocol::consensus::NetworkType;

use crate::wallet::network::{
    configure_bonsai, configure_regtest_nu6_3_activation_height,
    configure_regtest_nu7_activation_height,
};

// ---------------------------------------------------------------------------
// 1. Thread-safe Regtest Activation & Tokio Runtime Helper
// ---------------------------------------------------------------------------

/// Configures deterministic Regtest NU6.3 / NU7 / Bonsai activation heights on
/// the calling thread (`#[cfg(test)]` activation state is `thread_local!`).
pub(super) fn init_regtest_activations_on_thread() {
    configure_regtest_nu6_3_activation_height(2).expect("configure NU6.3");
    configure_regtest_nu7_activation_height(2).expect("configure NU7");
    configure_bonsai(2, 5).expect("configure Bonsai");
}

/// Builds a multi-thread Tokio runtime that initializes the `thread_local!`
/// Regtest activation heights on every worker thread (required because
/// `bonsai::execute` uses `tokio::task::block_in_place` and tasks can migrate
/// across workers across `.await` points).
pub(super) fn bonsai_test_runtime() -> tokio::runtime::Runtime {
    init_regtest_activations_on_thread();
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .on_thread_start(init_regtest_activations_on_thread)
        .build()
        .expect("build multi-thread test runtime")
}

// ---------------------------------------------------------------------------
// 2. Independent ZIP 32 Registered Derivation Oracle (`key-1`, `key-2`)
// ---------------------------------------------------------------------------

/// Independent implementation of ZIP 32 `RegKD` + `CKDreg` +
/// `derive_child_cryptovalue` for provisional PQ transparent derivation:
/// `m_ctx / zip_number' / coin_type' / account' / index'[version, scheme, profile, network]`.
///
/// Returns `(K[40], S[20])` = first 60 bytes of the 64-byte cryptovalue.
pub(super) fn independent_derive_pq_key_material(
    context_string: &[u8],
    zip_number: u16,
    seed: &[u8],
    coin_type: u32,
    account: u32,
    index: u32,
    tag: &[u8],
) -> Result<([u8; 40], [u8; 20]), &'static str> {
    if context_string.is_empty() || context_string.len() > 252 {
        return Err("invalid context string length");
    }
    if seed.len() < 32 || seed.len() > 252 {
        return Err("invalid seed length");
    }
    if account >= (1u32 << 31) || index >= (1u32 << 31) {
        return Err("non-hardened account or index");
    }

    // MKG: BLAKE2b-512("ZIPRegistered_KD", len(ctx) || ctx || len(seed) || seed)
    let mut state = Blake2bParams::new()
        .hash_length(64)
        .personal(b"ZIPRegistered_KD")
        .to_state();
    state.update(&[context_string.len() as u8]);
    state.update(context_string);
    state.update(&[seed.len() as u8]);
    state.update(seed);
    let master = state.finalize();
    let mut sk = [0u8; 32];
    let mut cc = [0u8; 32];
    sk.copy_from_slice(&master.as_bytes()[..32]);
    cc.copy_from_slice(&master.as_bytes()[32..64]);

    let prf_expand_ckd = |c_par: &[u8; 32],
                          sk_par: &[u8; 32],
                          hardened_i: u32,
                          lead: u8,
                          tag_slice: &[u8]|
     -> [u8; 64] {
        let mut s = Blake2bParams::new()
            .hash_length(64)
            .personal(b"Zcash_ExpandSeed")
            .to_state();
        s.update(c_par);
        s.update(&[0xAC]); // PrfExpand::REGISTERED_ZIP32_CHILD
        s.update(sk_par);
        s.update(&hardened_i.to_le_bytes());
        if !(lead == 0 && tag_slice.is_empty()) {
            s.update(&[lead]);
            s.update(tag_slice);
        }
        let h = s.finalize();
        let mut out = [0u8; 64];
        out.copy_from_slice(h.as_bytes());
        out
    };

    let ckd = |sk_cur: &mut [u8; 32], cc_cur: &mut [u8; 32], idx: u32| {
        let hardened = idx | (1u32 << 31);
        let out = prf_expand_ckd(cc_cur, sk_cur, hardened, 0, &[]);
        sk_cur.copy_from_slice(&out[..32]);
        cc_cur.copy_from_slice(&out[32..64]);
    };

    // zip_number', coin_type', account' with empty tags
    ckd(&mut sk, &mut cc, u32::from(zip_number));
    ckd(&mut sk, &mut cc, coin_type);
    ckd(&mut sk, &mut cc, account);

    // Final step: derive_child_cryptovalue at index'[tag] (lead = 1)
    let cryptovalue = prf_expand_ckd(&cc, &sk, index | (1u32 << 31), 1, tag);
    let mut k = [0u8; 40];
    let mut s = [0u8; 20];
    k.copy_from_slice(&cryptovalue[..40]);
    s.copy_from_slice(&cryptovalue[40..60]);
    Ok((k, s))
}

// ---------------------------------------------------------------------------
// 3. Independent Signing Context Framing & Single-Key Commitment Oracles
// ---------------------------------------------------------------------------

/// Expected `len || ctx` bytes from ZIP "Signing contexts" table (format 0, scheme 1).
pub(super) fn expected_len_and_ctx(network: NetworkType) -> &'static [u8] {
    match network {
        // 13 5a434153482f50512f4f55542f6d61696e 00 01 (20 bytes; total M = 52 bytes)
        NetworkType::Main => b"\x13ZCASH/PQ/OUT/main\x00\x01",
        // 13 5a434153482f50512f4f55542f74657374 00 01 (20 bytes; total M = 52 bytes)
        NetworkType::Test => b"\x13ZCASH/PQ/OUT/test\x00\x01",
        // 16 5a434153482f50512f4f55542f72656774657374 00 01 (23 bytes; total M = 55 bytes)
        NetworkType::Regtest => b"\x16ZCASH/PQ/OUT/regtest\x00\x01",
    }
}

/// Builds `M = len || ctx || digest` independently from the ZIP table.
pub(super) fn independent_framed_message(network: NetworkType, digest: &[u8; 32]) -> Vec<u8> {
    let prefix = expected_len_and_ctx(network);
    let mut m = Vec::with_capacity(prefix.len() + 32);
    m.extend_from_slice(prefix);
    m.extend_from_slice(digest);
    m
}

/// Independent verification over `M = len || ctx || digest` using `zpq_blake2_160::verify`.
pub(super) fn independent_verify_framed(
    pk: &[u8],
    network: NetworkType,
    digest: &[u8; 32],
    sig: &[u8],
) -> bool {
    let m = independent_framed_message(network, digest);
    zpq_blake2_160::verify(pk, &m, sig)
}

/// Independent single-key body commitment: `SHA256(0x28 || pk || 0xba)` (`transaction-10`).
pub(super) fn independent_single_key_commitment(pk: &[u8; 40]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update([0x28]);
    hasher.update(pk);
    hasher.update([0xba]);
    hasher.finalize().into()
}

// ---------------------------------------------------------------------------
// 4. Independent Bonsai Verifier & `is_canonical` Smallest-Counter Oracle
//    (`release-5`, `release-6`, `release-14`)
// ---------------------------------------------------------------------------

const N: usize = 20;
const FORS_TREES: usize = 18;
const FORS_HEIGHT: usize = 10;
const HEIGHTS: [usize; 3] = [8, 8, 16];
const TOTAL_HEIGHT: usize = 32;
const WOTS_DIGIT_BITS: usize = 3;
const WOTS_MAX_DIGIT: u32 = 7;
const WOTS_LEADING_ZERO_BITS: usize = 1;
const WOTS_CHAINS: usize = 53;
const WOTS_DIGIT_SUM: u32 = 232;
const WOTS_COUNTER_BYTES: usize = 4;
const MESSAGE_LABEL: &[u8] = b"ZPQ-B2SB-160/FORS/v1";
const DIGEST_LABEL: &[u8] = b"ZPQ-B2SB-160/DGST/v1";
const WOTS_LABEL: &[u8] = b"ZPQ-B2SB-160/WOTS/v1";
const PRUNED_NODE_LABEL: &[u8] = b"ZPQ-B2SB-160/pruned-node/v1";
const KEY_LABEL: &[u8] = b"ZPQ-B2SB-160/key/v1";

fn read_bits(data: &[u8], start: usize, count: usize) -> u32 {
    (start..start + count).fold(0u32, |acc, bit| {
        (acc << 1) | u32::from((data[bit / 8] >> (7 - (bit % 8))) & 1)
    })
}

fn bonsai_address(layer: usize, tree: u32, kind: u8, words: [u32; 3]) -> [u8; 22] {
    let mut out = [0u8; 22];
    out[0] = layer as u8;
    out[1..9].copy_from_slice(&u64::from(tree).to_be_bytes());
    out[9] = kind;
    for (slot, w) in out[10..].chunks_exact_mut(4).zip(words) {
        slot.copy_from_slice(&w.to_be_bytes());
    }
    out
}

fn hash_f(pk_seed: &[u8; N], addr: &[u8; 22], val: &[u8; N]) -> [u8; N] {
    let mut padded = [0u8; 64];
    padded[..N].copy_from_slice(pk_seed);
    let mut h = Blake2s256::new();
    h.update(padded);
    h.update(addr);
    h.update(val);
    let d = h.finalize();
    let mut out = [0u8; N];
    out.copy_from_slice(&d[..N]);
    out
}

fn hash_h(pk_seed: &[u8; N], addr: &[u8; 22], left: &[u8; N], right: &[u8; N]) -> [u8; N] {
    let mut padded = [0u8; 64];
    padded[..N].copy_from_slice(pk_seed);
    let mut h = Blake2s256::new();
    h.update(padded);
    h.update(addr);
    h.update(left);
    h.update(right);
    let d = h.finalize();
    let mut out = [0u8; N];
    out.copy_from_slice(&d[..N]);
    out
}

fn hash_t(pk_seed: &[u8; N], addr: &[u8; 22], nodes: &[[u8; N]]) -> [u8; N] {
    let mut padded = [0u8; 128];
    padded[..N].copy_from_slice(pk_seed);
    let mut h = Blake2b512::new();
    h.update(padded);
    h.update(addr);
    for n in nodes {
        h.update(n);
    }
    let d = h.finalize();
    let mut out = [0u8; N];
    out.copy_from_slice(&d[..N]);
    out
}

fn wots_digits_and_qualifies(
    pk_seed: &[u8; N],
    layer: usize,
    tree: u32,
    leaf: u32,
    msg: &[u8; N],
    counter: u32,
) -> (bool, [u32; WOTS_CHAINS]) {
    let addr = bonsai_address(layer, tree, 0, [leaf, 0, 0]);
    let mut h = Blake2s256::new();
    h.update(WOTS_LABEL);
    h.update(pk_seed);
    h.update(addr);
    h.update(msg);
    h.update(counter.to_be_bytes());
    let d = h.finalize();
    let leading_ok = read_bits(&d, 0, WOTS_LEADING_ZERO_BITS) == 0;
    let digits = core::array::from_fn(|c| {
        read_bits(&d, WOTS_LEADING_ZERO_BITS + c * WOTS_DIGIT_BITS, WOTS_DIGIT_BITS)
    });
    let sum: u32 = digits.iter().sum();
    (leading_ok && sum == WOTS_DIGIT_SUM, digits)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct IndependentVerifyReport {
    pub valid: bool,
    /// For each hypertree layer `0..3`: `(published_counter, is_smallest_counter)`.
    pub layer_counters: [(u32, bool); 3],
    /// The 20-byte node signed at each layer (FORS pk at layer 0, lower roots at layers 1..2).
    pub signed_nodes: [[u8; N]; 3],
}

/// Pure-SHA2 independent verifier AND smallest-counter (`is_canonical`) rescan
/// checker using only `(public_key, message, signature)` (`release-5`, `release-6`).
pub(super) fn independent_verify_and_check_canonical(
    pk: &[u8],
    message: &[u8],
    sig: &[u8],
) -> IndependentVerifyReport {
    let empty = IndependentVerifyReport {
        valid: false,
        layer_counters: [(0, false); 3],
        signed_nodes: [[0u8; N]; 3],
    };
    if pk.len() != 2 * N || sig.len() != zpq_blake2_160::SIGNATURE_BYTES {
        return empty;
    }
    let pk_seed: [u8; N] = pk[..N].try_into().unwrap();
    let pk_root: [u8; N] = pk[N..2 * N].try_into().unwrap();

    let mut pos = 0usize;
    let mut take = |len: usize| -> &[u8] {
        let s = &sig[pos..pos + len];
        pos += len;
        s
    };

    let randomizer: [u8; N] = take(N).try_into().unwrap();

    // Two-stage message digest (BLAKE2b-512)
    let inner = {
        let mut h = Blake2b512::new();
        h.update(MESSAGE_LABEL);
        h.update(randomizer);
        h.update(pk);
        h.update(message);
        h.finalize()
    };
    let digest = {
        let mut h = Blake2b512::new();
        h.update(DIGEST_LABEL);
        h.update(randomizer);
        h.update(pk_seed);
        h.update(inner);
        h.update([0u8; 4]);
        h.finalize()
    };

    let fors_bits = FORS_TREES * FORS_HEIGHT;
    let fors_leaves: [u32; FORS_TREES] =
        core::array::from_fn(|t| read_bits(&digest, t * FORS_HEIGHT, FORS_HEIGHT));
    let mut index = read_bits(&digest, fors_bits, TOTAL_HEIGHT);

    // Recover FORS public key
    let bottom_tree = index >> HEIGHTS[0];
    let bottom_leaf = index & ((1 << HEIGHTS[0]) - 1);
    let mut fors_roots = [[0u8; N]; FORS_TREES];
    for (tree_idx, root_slot) in fors_roots.iter_mut().enumerate() {
        let mut node_idx = ((tree_idx as u32) << FORS_HEIGHT) + fors_leaves[tree_idx];
        let secret: [u8; N] = take(N).try_into().unwrap();
        let mut node = hash_f(
            &pk_seed,
            &bonsai_address(0, bottom_tree, 3, [bottom_leaf, 0, node_idx]),
            &secret,
        );
        let path = take(FORS_HEIGHT * N);
        for (h, sib_slice) in (1u32..).zip(path.chunks_exact(N)) {
            let sib: [u8; N] = sib_slice.try_into().unwrap();
            let (left, right) = if node_idx & 1 == 0 { (&node, &sib) } else { (&sib, &node) };
            node_idx >>= 1;
            node = hash_h(
                &pk_seed,
                &bonsai_address(0, bottom_tree, 3, [bottom_leaf, h, node_idx]),
                left,
                right,
            );
        }
        *root_slot = node;
    }
    let mut signed = hash_t(
        &pk_seed,
        &bonsai_address(0, bottom_tree, 4, [bottom_leaf, 0, 0]),
        &fors_roots,
    );

    let mut layer_counters = [(0u32, false); 3];
    let mut signed_nodes = [[0u8; N]; 3];

    for (layer, &height) in HEIGHTS.iter().enumerate() {
        let tree = index >> height;
        let leaf = index & ((1 << height) - 1);
        signed_nodes[layer] = signed;

        let counter_bytes: [u8; WOTS_COUNTER_BYTES] = take(WOTS_COUNTER_BYTES).try_into().unwrap();
        let counter = u32::from_be_bytes(counter_bytes);
        let (qualifies, digits) =
            wots_digits_and_qualifies(&pk_seed, layer, tree, leaf, &signed, counter);
        if !qualifies {
            return IndependentVerifyReport {
                valid: false,
                layer_counters,
                signed_nodes,
            };
        }

        // Rescan all smaller counters 0..counter to verify smallest qualifying counter
        let mut smallest = true;
        for c in 0..counter {
            if wots_digits_and_qualifies(&pk_seed, layer, tree, leaf, &signed, c).0 {
                smallest = false;
                break;
            }
        }
        layer_counters[layer] = (counter, smallest);

        let mut tops = [[0u8; N]; WOTS_CHAINS];
        for (chain, (&digit, top)) in digits.iter().zip(tops.iter_mut()).enumerate() {
            let mut val: [u8; N] = take(N).try_into().unwrap();
            for step in digit..WOTS_MAX_DIGIT {
                val = hash_f(
                    &pk_seed,
                    &bonsai_address(layer, tree, 0, [leaf, chain as u32, step]),
                    &val,
                );
            }
            *top = val;
        }
        let wots_pk = hash_t(
            &pk_seed,
            &bonsai_address(layer, tree, 1, [leaf, 0, 0]),
            &tops,
        );
        let path = take(height * N);
        let mut node = wots_pk;
        let mut idx = leaf;
        for (h, sib_slice) in (1u32..).zip(path.chunks_exact(N)) {
            let sib: [u8; N] = sib_slice.try_into().unwrap();
            let (left, right) = if idx & 1 == 0 { (&node, &sib) } else { (&sib, &node) };
            idx >>= 1;
            node = hash_h(&pk_seed, &bonsai_address(layer, tree, 2, [0, h, idx]), left, right);
        }
        signed = node;
        index = tree;
    }

    debug_assert_eq!(pos, sig.len());
    IndependentVerifyReport {
        valid: signed == pk_root,
        layer_counters,
        signed_nodes,
    }
}

/// Produces a **second-qualifying-counter** valid Bonsai signature at `target_layer`
/// from raw key material `(sk_seed || sk_prf || pk_seed)` for negative controls
/// and precursor exposure fixtures (`release-6`, `release-14`).
///
/// The returned signature verifies under `zpq_sha2_160::verify` (ordinary verifier
/// accepts it!), while `independent_verify_and_check_canonical` flags
/// `layer_counters[target_layer].1 == false`.
pub(super) fn forge_second_counter_signature(
    seed_60: &[u8; 60],
    mode: zpq_blake2_160::KeyMode,
    message: &[u8],
    target_layer: usize,
) -> ([u8; 40], Vec<u8>, Vec<u8>) {
    assert!(target_layer < 3);
    let secret_40: [u8; 2 * N] = seed_60[..2 * N].try_into().unwrap();
    let pk_seed_in: [u8; N] = seed_60[2 * N..3 * N].try_into().unwrap();
    let sk = zpq_blake2_160::SigningKey::from_seed(mode, secret_40, pk_seed_in);
    let pk = sk.public_key();
    let honest = sk.sign(message);

    let sk_seed = derive_bonsai_sk_seed(&secret_40, mode);
    let pk_seed: [u8; N] = pk[..N].try_into().unwrap();

    let honest_report = independent_verify_and_check_canonical(&pk, message, &honest);
    assert!(honest_report.valid);
    assert!(honest_report.layer_counters.iter().all(|(_, s)| *s));

    let randomizer: [u8; N] = honest[..N].try_into().unwrap();
    let inner = {
        let mut h = Blake2b512::new();
        h.update(MESSAGE_LABEL);
        h.update(randomizer);
        h.update(pk);
        h.update(message);
        h.finalize()
    };
    let digest = {
        let mut h = Blake2b512::new();
        h.update(DIGEST_LABEL);
        h.update(randomizer);
        h.update(pk_seed);
        h.update(inner);
        h.update([0u8; 4]);
        h.finalize()
    };
    let mut index = read_bits(&digest, FORS_TREES * FORS_HEIGHT, TOTAL_HEIGHT);

    // Locate offset of target_layer's WOTS signature in `honest`
    let mut offset = N + FORS_TREES * (1 + FORS_HEIGHT) * N;
    for l in 0..target_layer {
        offset += WOTS_COUNTER_BYTES + WOTS_CHAINS * N + HEIGHTS[l] * N;
        index >>= HEIGHTS[l];
    }
    let tree = index >> HEIGHTS[target_layer];
    let leaf = index & ((1 << HEIGHTS[target_layer]) - 1);
    let signed_node = honest_report.signed_nodes[target_layer];
    let first_counter = honest_report.layer_counters[target_layer].0;

    // Find the next qualifying counter strictly greater than first_counter
    let (second_counter, digits) = ((first_counter + 1)..=u32::MAX)
        .find_map(|c| {
            let (ok, d) = wots_digits_and_qualifies(&pk_seed, target_layer, tree, leaf, &signed_node, c);
            ok.then_some((c, d))
        })
        .expect("find second qualifying counter");

    // Recompute only the WOTS chains at target_layer using SK.seed
    let mut second_sig = honest.clone();
    second_sig[offset..offset + WOTS_COUNTER_BYTES].copy_from_slice(&second_counter.to_be_bytes());
    let mut chain_off = offset + WOTS_COUNTER_BYTES;
    for (chain, &digit) in digits.iter().enumerate() {
        let secret = hash_f(
            &pk_seed,
            &bonsai_address(target_layer, tree, 5, [leaf, chain as u32, 0]),
            &sk_seed,
        );
        let mut val = secret;
        for step in 0..digit {
            val = hash_f(
                &pk_seed,
                &bonsai_address(target_layer, tree, 0, [leaf, chain as u32, step]),
                &val,
            );
        }
        second_sig[chain_off..chain_off + N].copy_from_slice(&val);
        chain_off += N;
    }

    (pk, honest.to_vec(), second_sig.to_vec())
}

fn derive_bonsai_sk_seed(raw_k_40: &[u8; 40], mode: zpq_blake2_160::KeyMode) -> [u8; N] {
    // Matches zpq-blake2-160 0.4.0-rc.1 PARAMETER_BLOCK + KeyedBlake2b(K, KEY_LABEL || mode || 0 || BLAKE2b-512(PB))
    let mut pb = Vec::new();
    let ints: [u32; 16] = [
        N as u32,
        FORS_TREES as u32,
        FORS_HEIGHT as u32,
        0, // GRIND_BITS
        HEIGHTS.len() as u32,
        8, 7, // layer 0
        8, 7, // layer 1
        16, 9, // layer 2
        WOTS_DIGIT_BITS as u32,
        WOTS_CHAINS as u32,
        WOTS_DIGIT_SUM,
        WOTS_LEADING_ZERO_BITS as u32,
        WOTS_COUNTER_BYTES as u32,
    ];
    for v in ints {
        pb.extend_from_slice(&v.to_be_bytes());
    }
    for label in [
        MESSAGE_LABEL,
        DIGEST_LABEL,
        WOTS_LABEL,
        PRUNED_NODE_LABEL,
        b"BLAKE2s-256".as_slice(),
    ] {
        pb.extend_from_slice(&(label.len() as u32).to_be_bytes());
        pb.extend_from_slice(label);
    }
    let params_hash = Blake2b512::digest(&pb);
    let mode_byte: u8 = match mode {
        zpq_blake2_160::KeyMode::Regular => 0,
        zpq_blake2_160::KeyMode::Custody => 1,
    };
    let mut mac = Blake2bParams::new()
        .hash_length(64)
        .key(raw_k_40)
        .to_state();
    mac.update(KEY_LABEL);
    mac.update(&[mode_byte, 0u8]);
    mac.update(&params_hash);
    let out = mac.finalize();
    let mut res = [0u8; N];
    res.copy_from_slice(&out.as_bytes()[..N]);
    res
}

// ---------------------------------------------------------------------------
// 5. Independent Raw ZIP 316 R0 / R2 Unified Address, UIVK & UFVK Encoder
//    (`address-1`..`address-8`)
// ---------------------------------------------------------------------------

pub(super) fn push_compact_size(buf: &mut Vec<u8>, n: usize) {
    if n < 0xfd {
        buf.push(n as u8);
    } else if n <= 0xffff {
        buf.push(0xfd);
        buf.extend_from_slice(&(n as u16).to_le_bytes());
    } else {
        buf.push(0xfe);
        buf.extend_from_slice(&(n as u32).to_le_bytes());
    }
}

/// Independent ZIP 316 F4Jumble (4-round unbalanced Feistel using BLAKE2b).
pub(super) fn f4jumble(mut message: Vec<u8>) -> Vec<u8> {
    assert!((38..=4_194_368).contains(&message.len()));
    let left_len = 64usize.min(message.len() / 2);
    let (left, right) = message.split_at_mut(left_len);

    let xor_h = |round: u8, l: &mut [u8], r: &[u8]| {
        let mut p = *b"UA_F4Jumble_H\0\0\0";
        p[13] = round;
        let h = Blake2bParams::new()
            .hash_length(l.len())
            .personal(&p)
            .hash(r);
        for (a, b) in l.iter_mut().zip(h.as_bytes()) {
            *a ^= *b;
        }
    };
    let xor_g = |round: u8, l: &[u8], r: &mut [u8]| {
        for (j, chunk) in r.chunks_mut(64).enumerate() {
            let mut p = *b"UA_F4Jumble_G\0\0\0";
            p[13] = round;
            p[14..16].copy_from_slice(&(j as u16).to_le_bytes());
            let h = Blake2bParams::new()
                .hash_length(64)
                .personal(&p)
                .hash(l);
            for (a, b) in chunk.iter_mut().zip(h.as_bytes()) {
                *a ^= *b;
            }
        }
    };

    xor_g(0, left, right);
    xor_h(0, left, right);
    xor_g(1, left, right);
    xor_h(1, left, right);
    message
}

/// Encodes raw TLV `(typecode, data)` items into a ZIP 316 Bech32m string with
/// arbitrary `hrp` (e.g., `"u"`, `"tu"`, `"zu"`, `"uivk"`, `"uivktest"`, `"uview"`, etc.).
/// Deliberately bypasses all validation rules so negative / adversarial cases can be crafted.
pub(super) fn encode_raw_unified_bech32m(hrp: &str, items: &[(u32, &[u8])]) -> String {
    let mut raw = Vec::new();
    for &(tc, data) in items {
        push_compact_size(&mut raw, tc as usize);
        push_compact_size(&mut raw, data.len());
        raw.extend_from_slice(data);
    }
    // 16-byte HRP padding
    let mut pad = [0u8; 16];
    let hrp_bytes = hrp.as_bytes();
    assert!(hrp_bytes.len() <= 16);
    pad[..hrp_bytes.len()].copy_from_slice(hrp_bytes);
    raw.extend_from_slice(&pad);

    let jumbled = f4jumble(raw);
    let hrp_parsed = bech32::Hrp::parse(hrp).expect("valid hrp");
    bech32::encode::<bech32::Bech32m>(hrp_parsed, &jumbled).expect("encode bech32m")
}

/// Converts raw bytes to 5-bit Bech32 fields with optional mutation of leftover
/// padding bits (setting a non-zero bit or appending an extra zero 5-bit group)
/// and re-signs with a valid Bech32m checksum (`address-2`).
pub(super) fn mutate_bech32m_padding(
    valid_bech32m: &str,
    set_nonzero_pad_bit: bool,
    append_extra_zero_group: bool,
) -> Option<String> {
    let (hrp, bytes) = bech32::decode(valid_bech32m).ok()?;
    let total_bits = bytes.len() * 8;
    let rem = total_bits % 5;
    let pad_bits = if rem == 0 { 0 } else { 5 - rem };

    let mut fe: Vec<bech32::Fe32> = bytes
        .iter()
        .copied()
        .collect::<Vec<_>>()
        .into_iter()
        .fold((Vec::new(), 0u32, 0usize), |(mut out, mut acc, mut bits), b| {
            acc = (acc << 8) | u32::from(b);
            bits += 8;
            while bits >= 5 {
                bits -= 5;
                out.push(bech32::Fe32::try_from(((acc >> bits) & 31) as u8).unwrap());
            }
            (out, acc, bits)
        })
        .0;

    // Recompute exact leftover bits for final partial 5-bit group
    let leftover = total_bits % 5;
    if leftover != 0 {
        let last_byte = *bytes.last()?;
        let mask = (1u8 << leftover) - 1;
        let mut last_val = (last_byte & mask) << (5 - leftover);
        if set_nonzero_pad_bit {
            last_val |= 1; // lowest padding bit = 1
        }
        fe.push(bech32::Fe32::try_from(last_val).unwrap());
    } else if set_nonzero_pad_bit {
        return None; // no padding bits to flip
    }

    if append_extra_zero_group {
        // ZIP address-2: add extra group only when pad_bits <= 2 so leftover > 4 bits & no extra byte
        if pad_bits > 2 {
            return None;
        }
        fe.push(bech32::Fe32::Q); // Q = 0 in bech32 alphabet
    }

    let encoded: String = fe
        .into_iter()
        .with_checksum::<bech32::Bech32m>(&hrp)
        .chars()
        .collect();
    Some(encoded)
}

// ---------------------------------------------------------------------------
// 6. ZIP Test Interfaces: EventTrace, CountingSink & Negative-Control Runner
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) enum TraceEvent {
    ReservationRequested { pk_hash: [u8; 32], profile: u8 },
    ReservationCommitted { pk_hash: [u8; 32], unit: u64 },
    ReservationRefused { pk_hash: [u8; 32] },
    SecretWorkStarted { pk_hash: [u8; 32] },
    ComputationStarted { pass: u8 },
    ComputationCompleted { pass: u8 },
    ByteComparison { passed: bool },
    FinalVerification { passed: bool },
    CounterCheck { layer: u8, passed: bool },
    BuffersErased,
    Released { bytes: usize },
}

#[derive(Default, Clone)]
pub(super) struct EventTrace {
    events: Arc<Mutex<Vec<TraceEvent>>>,
}

impl EventTrace {
    pub(super) fn record(&self, event: TraceEvent) {
        self.events.lock().unwrap().push(event);
    }

    pub(super) fn snapshot(&self) -> Vec<TraceEvent> {
        self.events.lock().unwrap().clone()
    }

    pub(super) fn secret_work_count(&self) -> usize {
        self.events
            .lock()
            .unwrap()
            .iter()
            .filter(|e| matches!(e, TraceEvent::SecretWorkStarted { .. }))
            .count()
    }

    pub(super) fn total_released_bytes(&self) -> usize {
        self.events
            .lock()
            .unwrap()
            .iter()
            .filter_map(|e| match e {
                TraceEvent::Released { bytes } => Some(*bytes),
                _ => None,
            })
            .sum()
    }
}

/// Runs a negative control closure that MUST panic (proving the property test
/// catches the deliberately broken implementation or attack, per ZIP "Format").
pub(super) fn assert_negative_control_fails(label: &str, f: impl FnOnce() + std::panic::UnwindSafe) {
    let result = std::panic::catch_unwind(f);
    assert!(
        result.is_err(),
        "negative control `{label}` unexpectedly passed — property test failed to detect violation"
    );
}

#[cfg(test)]
mod self_tests {
    use super::*;

    #[test]
    fn oracle_second_counter_signature_verifies_ordinarily_and_fails_canonical_check() {
        let seed_60 = [0x42u8; 60];
        let msg = independent_framed_message(NetworkType::Regtest, &[0x11u8; 32]);
        let (pk, honest, second) =
            forge_second_counter_signature(&seed_60, zpq_blake2_160::KeyMode::Regular, &msg, 0);

        // Honest signature: valid AND canonical on all 3 layers
        assert!(zpq_blake2_160::verify(&pk, &msg, &honest));
        let rep_h = independent_verify_and_check_canonical(&pk, &msg, &honest);
        assert!(rep_h.valid);
        assert!(rep_h.layer_counters.iter().all(|(_, smallest)| *smallest));

        // Second-counter signature: ordinary verifier ACCEPTS it, canonical check REJECTS layer 0!
        assert_ne!(honest, second);
        assert!(zpq_blake2_160::verify(&pk, &msg, &second));
        let rep_s = independent_verify_and_check_canonical(&pk, &msg, &second);
        assert!(rep_s.valid);
        assert!(!rep_s.layer_counters[0].1, "layer 0 must be non-canonical");
        assert!(rep_s.layer_counters[1].1);
        assert!(rep_s.layer_counters[2].1);
    }

    #[test]
    fn oracle_raw_unified_bech32m_roundtrips_with_zcash_address() {
        let commitment = [0xABu8; 32];
        let mut pq_item = [0u8; 33];
        pq_item[0] = 0x01; // Bonsai
        pq_item[1..].copy_from_slice(&commitment);
        let encoded = encode_raw_unified_bech32m("turegtest", &[(0x04, &pq_item)]);
        let parsed = zcash_address::unified::pq_lookup::parse(&encoded, NetworkType::Regtest)
            .expect("oracle-encoded R2 tu address must decode cleanly");
        assert_eq!(parsed.commitment(), &commitment);
    }
}
