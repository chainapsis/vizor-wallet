//! Offline, single-payment fixture. The public miner key is for local regtest only.
use std::{convert::Infallible, io::Read};

use orchard::Anchor;
use rust_lib_zcash_wallet::wallet::network::{
    configure_regtest_nu6_3_activation_height, WalletNetwork,
};
use sapling_crypto::prover::mock::{MockOutputProver, MockSpendProver};
use transparent::{address::TransparentAddress, builder::TransparentSigningSet, bundle::OutPoint};
use zcash_keys::address::Address;
use zcash_primitives::transaction::{
    builder::{BuildConfig, Builder, BundlePadding},
    fees::zip317,
    Transaction,
};
use zcash_protocol::{
    consensus::{BlockHeight, BranchId},
    memo::MemoBytes,
    value::Zatoshis,
};

fn main() {
    let mut args = std::env::args().skip(1);
    let recipient = args.next().expect("regtest address");
    let amount: u64 = args.next().expect("zatoshi").parse().unwrap();
    let height: u32 = args.next().expect("source height").parse().unwrap();
    let target: u32 = args.next().expect("target height").parse().unwrap();
    assert!(height >= 2 && target.saturating_sub(height) >= 100 && amount > 0);
    configure_regtest_nu6_3_activation_height(2).unwrap();
    let network = WalletNetwork::Regtest;
    let recipient = Address::decode(&network, &recipient).expect("invalid regtest address");
    let mut raw = String::new();
    std::io::stdin().read_to_string(&mut raw).unwrap();
    let tx = Transaction::read(
        &hex::decode(raw.trim()).unwrap()[..],
        BranchId::for_height(&network, BlockHeight::from_u32(height)),
    )
    .unwrap();
    let mut keys = TransparentSigningSet::new();
    let public = keys.add_key(secp256k1::SecretKey::from_secret_bytes([1; 32]).unwrap());
    let miner = TransparentAddress::from_pubkey(&public);
    let inputs = tx.transparent_bundle().unwrap();
    assert!(inputs.is_coinbase());
    let (index, coin) = inputs
        .vout
        .iter()
        .enumerate()
        .find(|(_, coin)| coin.recipient_address() == Some(miner))
        .expect("missing miner output");
    let builder = |change| {
        let mut b: Builder<_, ()> = Builder::new(
            network,
            target.into(),
            BuildConfig::Standard {
                sapling_anchor: None,
                orchard_anchor: None,
                ironwood_anchor: matches!(recipient, Address::Unified(_)).then(Anchor::empty_tree),
                orchard_padding: BundlePadding::DEFAULT,
                ironwood_padding: BundlePadding::DEFAULT,
            },
        );
        b.add_transparent_p2pkh_input(
            public,
            OutPoint::new(*tx.txid().as_ref(), index as u32),
            coin.clone(),
        )
        .unwrap();
        let value = Zatoshis::from_u64(amount).unwrap();
        match &recipient {
            Address::Unified(ua) => b
                .add_ironwood_output::<Infallible>(
                    None,
                    *ua.orchard().expect("missing receiver"),
                    value,
                    MemoBytes::empty(),
                )
                .unwrap(),
            Address::Transparent(address) => b.add_transparent_output(address, value).unwrap(),
            _ => panic!("expected a unified or transparent address"),
        }
        b.add_transparent_output(&miner, Zatoshis::from_u64(change).unwrap())
            .unwrap();
        b
    };
    let rule = zip317::FeeRule::standard();
    let fee = u64::from(builder(1).get_fee(&rule).unwrap());
    let change = u64::from(coin.value())
        .checked_sub(amount + fee)
        .expect("insufficient coinbase");
    // No Sapling actions. The node verifies the real Ironwood proof and signature.
    let result = builder(change)
        .build(
            &keys,
            &[],
            &[],
            voting_crypto_deps::rand::rngs::OsRng,
            &MockSpendProver,
            &MockOutputProver,
            &rule,
        )
        .unwrap();
    let mut bytes = vec![];
    result.transaction().write(&mut bytes).unwrap();
    println!("{}", hex::encode(bytes));
}
