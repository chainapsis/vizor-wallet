//! Disposable local Regtest faucet. Its fixed miner key never belongs to a real wallet.
#[cfg(not(feature = "bonsai-regtest"))]
fn main() {
    panic!("build with --features bonsai-regtest");
}

#[cfg(feature = "bonsai-regtest")]
fn main() {
    local::run();
}

#[cfg(feature = "bonsai-regtest")]
mod local {
    use serde_json::{json, Value};
    use std::process::Command;
    use transparent::bundle::OutPoint;
    use zcash_client_backend::pq_transparent::payment::{
        self, Change, Destination, PaymentAmount, SelectedCoin,
    };
    use zcash_primitives::transaction::{fees::zip317, Transaction};
    use zcash_protocol::{
        consensus::{BlockHeight, BranchId},
        local_consensus::LocalNetwork,
        value::Zatoshis,
    };

    const RPC: &str = "http://127.0.0.1:19232";
    const MINER: &str = "tmLPctKo9j49rtCSKpwEBpLBeykiTGomGQs";

    fn rpc(method: &str, params: Value) -> Value {
        let result = Command::new("curl")
            .args([
                "--fail",
                "--silent",
                "--show-error",
                "--max-time",
                "30",
                "-H",
                "Content-Type: application/json",
                "--data",
                &json!({"jsonrpc":"2.0","id":"local-faucet","method":method,"params":params})
                    .to_string(),
                RPC,
            ])
            .output()
            .unwrap();
        assert!(result.status.success(), "local node RPC failed");
        let value: Value = serde_json::from_slice(&result.stdout).unwrap();
        assert!(value["error"].is_null(), "RPC {method}: {}", value["error"]);
        value["result"].clone()
    }

    pub fn run() {
        let args: Vec<_> = std::env::args().collect();
        assert_eq!(
            args.len(),
            3,
            "usage: bonsai_cross_pool_funder <receiver> <zatoshi>"
        );
        assert_eq!(
            rpc("getblockhash", json!([0])),
            "029f11d80ef9765602235e1bc9727e3eb6ba20839319f761fee920d63401e327"
        );
        let info = rpc("getblockchaininfo", json!([]));
        assert_eq!(info["upgrades"]["42e13092"]["activationheight"], 103);
        let tip = info["blocks"].as_u64().unwrap();
        let target = BlockHeight::from_u32(u32::try_from(tip + 1).unwrap());
        let network = LocalNetwork {
            overwinter: Some(1.into()),
            sapling: Some(1.into()),
            blossom: Some(1.into()),
            heartwood: Some(1.into()),
            canopy: Some(1.into()),
            nu5: Some(1.into()),
            nu6: Some(103.into()),
            nu6_1: Some(103.into()),
            nu6_2: Some(103.into()),
            nu6_3: Some(103.into()),
            nu7: Some(103.into()),
            nu8: Some(103.into()),
            nu9: None,
        };
        let receiver = Destination::from_payment_address(&network, target, &args[1])
            .unwrap()
            .expect("a transparent or Bonsai recipient");
        let value: u64 = args[2].parse().unwrap();
        assert!(
            value > 0 && value <= 100_000_000,
            "local QA limit: one coin per request"
        );
        let coins = rpc("getaddressutxos", json!([{"addresses":[MINER]}]));
        let coin = coins
            .as_array()
            .unwrap()
            .iter()
            .find(|r| {
                r["height"]
                    .as_u64()
                    .is_some_and(|h| h > 0 && h + 100 <= tip)
                    && r["satoshis"].as_u64().is_some_and(|v| v > value + 100_000)
            })
            .expect("mine at least 110 blocks to mature the faucet");
        let bytes = hex::decode(
            rpc("getrawtransaction", json!([coin["txid"], 0]))
                .as_str()
                .unwrap(),
        )
        .unwrap();
        let funding = Transaction::read(bytes.as_slice(), BranchId::Nu8).unwrap();
        let output = u32::try_from(coin["outputIndex"].as_u64().unwrap()).unwrap();
        let mut secret = [0u8; 32];
        secret[31] = 1;
        let key = secp256k1::SecretKey::from_secret_bytes(secret).unwrap();
        let pk = secp256k1::PublicKey::from_secret_key(&key);
        let selected = SelectedCoin::Legacy {
            public_key: pk,
            outpoint: OutPoint::new(*funding.txid().as_ref(), output),
            coin: funding.transparent_bundle().unwrap().vout[output as usize].clone(),
        };
        let marginal = rpc("getstandardfee", json!([]))["standard_fee"]
            .as_u64()
            .unwrap();
        let rule = zip317::FeeRule::non_standard(Zatoshis::from_u64(marginal).unwrap(), 2, 150, 34)
            .unwrap();
        let change = Change::Legacy {
            network: zcash_protocol::consensus::NetworkType::Regtest,
            address: transparent::address::TransparentAddress::from_pubkey(&pk),
        };
        if let Destination::Legacy { address, .. } = receiver {
            use transparent::builder::TransparentSigningSet;
            use zcash_primitives::transaction::builder::{BuildConfig, Builder, BundlePadding};
            let SelectedCoin::Legacy { coin, outpoint, .. } = selected else {
                unreachable!()
            };
            let input_value = coin.value().into_u64();
            let saved_outpoint = outpoint.clone();
            let saved_coin = coin.clone();
            let mut builder = Builder::new(
                network,
                target,
                BuildConfig::Standard {
                    sapling_anchor: None,
                    orchard_anchor: None,
                    ironwood_anchor: None,
                    orchard_padding: BundlePadding::DEFAULT,
                    ironwood_padding: BundlePadding::DEFAULT,
                },
            );
            builder
                .add_transparent_p2pkh_input(pk, outpoint, coin)
                .unwrap();
            builder
                .add_transparent_output(&address, Zatoshis::from_u64(value).unwrap())
                .unwrap();
            // Include a change output when computing the actual ZIP-317 fee.
            builder
                .add_transparent_output(
                    &transparent::address::TransparentAddress::from_pubkey(&pk),
                    Zatoshis::ZERO,
                )
                .unwrap();
            let fee = builder.get_fee(&rule).unwrap().into_u64();
            let mut builder = Builder::new(
                network,
                target,
                BuildConfig::Standard {
                    sapling_anchor: None,
                    orchard_anchor: None,
                    ironwood_anchor: None,
                    orchard_padding: BundlePadding::DEFAULT,
                    ironwood_padding: BundlePadding::DEFAULT,
                },
            );
            builder
                .add_transparent_p2pkh_input(pk, saved_outpoint, saved_coin)
                .unwrap();
            builder
                .add_transparent_output(&address, Zatoshis::from_u64(value).unwrap())
                .unwrap();
            builder
                .add_transparent_output(
                    &transparent::address::TransparentAddress::from_pubkey(&pk),
                    Zatoshis::from_u64(input_value - value - fee).unwrap(),
                )
                .unwrap();
            let mut signing = TransparentSigningSet::new();
            signing.add_key(key);
            // No shielded anchors or outputs exist. These provers must remain unused;
            // the resulting ordinary transparent transaction is validated by the node.
            let built = builder
                .build(
                    &signing,
                    &[],
                    &[],
                    voting_crypto_deps::rand::rngs::OsRng,
                    &sapling_crypto::prover::mock::MockSpendProver,
                    &sapling_crypto::prover::mock::MockOutputProver,
                    &rule,
                )
                .unwrap();
            let tx = built.transaction();
            assert!(
                tx.sapling_bundle().is_none()
                    && tx.orchard_bundle().is_none()
                    && tx.ironwood_bundle().is_none()
            );
            let mut raw = vec![];
            tx.write(&mut raw).unwrap();
            let txid = rpc("sendrawtransaction", json!([hex::encode(raw)]));
            println!(
                "{}",
                json!({"txid":txid,"amount":value,"fee":fee,"targetHeight":u32::from(target)})
            );
            return;
        }
        let quote = payment::propose(
            &network,
            target,
            &[selected],
            &receiver,
            PaymentAmount::Exact(Zatoshis::from_u64(value).unwrap()),
            Some(&change),
            &rule,
        )
        .unwrap();
        let fee = quote.fee.into_u64();
        let mut signed = quote.pczt;
        signed
            .verify_spent_coins(std::slice::from_ref(&funding))
            .unwrap();
        signed.sign_legacy(0, &key).unwrap();
        let tx = signed.finalize().unwrap().extract().unwrap();
        let mut raw = vec![];
        tx.write(&mut raw).unwrap();
        let txid = rpc("sendrawtransaction", json!([hex::encode(raw)]));
        println!(
            "{}",
            json!({"txid":txid,"amount":value,"fee":fee,"targetHeight":u32::from(target)})
        );
    }
}
