//! Offline V6 Ironwood proof timings. From rust/, compare on the same x86-64 CPU:
//! RAYON_NUM_THREADS=4 cargo test --locked --release --test ironwood_payment -- --ignored --nocapture --test-threads=1
//! RAYON_NUM_THREADS=4 cargo test --locked --release --features portable --test ironwood_payment -- --ignored --nocapture --test-threads=1

use std::time::Instant;

use incrementalmerkletree::Hashable;
use orchard::{
    builder::{Builder, BundleType},
    bundle::BundleVersion,
    keys::{FullViewingKey, Scope, SpendAuthorizingKey, SpendingKey},
    note::{RandomSeed, Rho},
    tree::{MerkleHashOrchard, MerklePath},
    value::NoteValue,
    Note, ValuePool,
};
use voting_crypto_deps::rand::rngs::OsRng;
use zcash_primitives::transaction::{
    builder::cached_orchard_proving_key,
    sighash::{signature_hash, SignableInput},
    txid::TxIdDigester,
    TransactionData, Unauthorized,
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId},
    memo::MemoBytes,
    value::ZatBalance,
};

// Spend one synthetic note and return change to the same pool. Each pool
// contributes two actions, including padding, to the conventional fee.
fn payment(source: ValuePool) -> (TransactionData<Unauthorized>, SpendAuthorizingKey) {
    let (version, change) = match source {
        ValuePool::Ironwood => (BundleVersion::ironwood_v3(), 30_000),
        ValuePool::Orchard => (BundleVersion::orchard_v3(), 20_000),
    };
    let sk = SpendingKey::from_bytes([7; 32]).unwrap();
    let fvk = FullViewingKey::from(&sk);
    let rho = Rho::from_bytes(&[1; 32]).unwrap();
    let note = Note::from_parts(
        fvk.address_at(0u32, Scope::External),
        NoteValue::from_raw(100_000),
        rho,
        RandomSeed::from_bytes([2; 32], &rho).unwrap(),
        version.note_version(),
    )
    .unwrap();
    let path = MerklePath::from_parts(
        0,
        std::array::from_fn(|level| {
            MerkleHashOrchard::empty_root(u8::try_from(level).unwrap().into())
        }),
    );
    let mut sender = Builder::new(
        BundleType::DEFAULT,
        version,
        version.default_flags(),
        path.root(note.commitment().into()),
    )
    .unwrap();
    sender.add_spend(fvk.clone(), note, path).unwrap();
    sender
        .add_change_output(
            fvk.clone(),
            Some(fvk.to_ovk(Scope::Internal)),
            fvk.address_at(0u32, Scope::Internal),
            NoteValue::from_raw(change),
            *MemoBytes::empty().as_array(),
        )
        .unwrap();

    let (orchard, mut ironwood) = match source {
        ValuePool::Ironwood => (None, sender),
        ValuePool::Orchard => {
            let output = BundleVersion::ironwood_v3();
            let receiver = Builder::new(
                BundleType::DEFAULT,
                output,
                output.default_flags(),
                orchard::Anchor::empty_tree(),
            )
            .unwrap();
            (
                Some(sender.build::<ZatBalance>(OsRng).unwrap().unwrap().0),
                receiver,
            )
        }
    };
    let recipient = FullViewingKey::from(&SpendingKey::from_bytes([9; 32]).unwrap());
    ironwood
        .add_output(
            Some(fvk.to_ovk(Scope::External)),
            recipient.address_at(0u32, Scope::External),
            NoteValue::from_raw(60_000),
            *MemoBytes::empty().as_array(),
        )
        .unwrap();
    let (ironwood, _) = ironwood.build::<ZatBalance>(OsRng).unwrap().unwrap();
    let tx = TransactionData::from_parts_v6(
        BranchId::Nu6_3,
        0,
        BlockHeight::from_u32(160),
        None,
        None,
        orchard,
        Some(ironwood),
    )
    .unwrap();
    (tx, SpendAuthorizingKey::from(&sk))
}

fn benchmark(source: ValuePool) {
    // Check CPU support before touching Pasta arithmetic.
    rust_lib_zcash_wallet::api::simple::init_app();
    let (tx, ask) = payment(source);
    let digest = signature_hash(&tx, &SignableInput::Shielded, &tx.digest(TxIdDigester)).unwrap();
    let pk = cached_orchard_proving_key(BundleVersion::ironwood_v3().circuit_version()).unwrap();
    let prepared = pk.prepare_proving();
    let vk = pk.verifying_key();

    for bundle in [tx.orchard_bundle(), tx.ironwood_bundle()]
        .into_iter()
        .flatten()
    {
        let pool = bundle.bundle_version().value_pool();
        assert_eq!(bundle.actions().len(), 2);
        let keys = if pool == source {
            std::slice::from_ref(&ask)
        } else {
            &[]
        };
        let prove = || {
            let unsigned = bundle.clone();
            let start = Instant::now();
            let proven = unsigned.create_proof(pk, OsRng).unwrap();
            let elapsed = start.elapsed();
            let signed = proven
                .apply_signatures(OsRng, *digest.as_ref(), keys)
                .unwrap();
            signed.verify_proof(&vk).unwrap();
            elapsed
        };

        prove(); // Warm up the prover before sampling.
        let mut samples = [(); 5].map(|_| prove());
        samples.sort_unstable();
        println!(
            "{source:?} to Ironwood, {pool:?} proof, 2 actions, arch={}, forced_x86_asm={}, prepared={prepared}, median={:.2?}, samples={samples:.2?}",
            std::env::consts::ARCH,
            cfg!(all(target_arch = "x86_64", feature = "x86_64-asm", not(feature = "portable"))),
            samples[samples.len() / 2],
        );
    }
}

#[test]
#[ignore = "opt-in benchmark with real Ironwood proofs"]
fn standard_ironwood_payment() {
    benchmark(ValuePool::Ironwood);
}

#[test]
#[ignore = "opt-in benchmark with separate Orchard and Ironwood proofs"]
fn orchard_to_ironwood_payment() {
    benchmark(ValuePool::Orchard);
}
