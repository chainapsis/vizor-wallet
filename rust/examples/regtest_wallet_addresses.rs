use rust_lib_zcash_wallet::{
    api::{sync, wallet},
    wallet::{keys, network::WalletNetwork},
};
use secrecy::ExposeSecret;
use serde_json::json;
use zcash_address::{ConversionError, ToAddress, TryFromAddress, ZcashAddress};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::NetworkType;

struct P2pkhBytes([u8; 20]);

impl TryFromAddress for P2pkhBytes {
    type Error = &'static str;

    fn try_from_transparent_p2pkh(
        _net: NetworkType,
        data: [u8; 20],
    ) -> Result<Self, ConversionError<Self::Error>> {
        Ok(P2pkhBytes(data))
    }
}

fn main() {
    let mut args = std::env::args().skip(1);
    let mnemonic = args
        .next()
        .expect("usage: cargo run --example regtest_wallet_addresses -- <mnemonic>");
    let address_count = args
        .next()
        .map(|value| {
            value
                .parse::<usize>()
                .expect("address count must be an integer")
        })
        .unwrap_or(1);
    assert!(address_count > 0, "address count must be positive");

    let sapling_address = sapling_address(&mnemonic);
    let tempdir = tempfile::tempdir().expect("tempdir");
    let db_path = tempdir.path().join("zcash_wallet.db");
    let db_path = db_path.to_str().expect("utf-8 db path").to_string();

    let result = wallet::import_wallet(
        mnemonic,
        String::new(),
        Some(1),
        "regtest".to_string(),
        db_path.clone(),
        Some("E2E Account".to_string()),
    )
    .expect("import regtest wallet");

    let transparent_address = wallet::get_transparent_receive_address(
        db_path.clone(),
        "regtest".to_string(),
        Some(result.account_uuid.clone()),
    )
    .expect("transparent address");
    let tex_address = tex_address_for_transparent(&transparent_address);
    let mut unified_addresses = vec![result.unified_address.clone()];
    sync::update_chain_tip(db_path.clone(), "regtest".to_string(), 1)
        .expect("initialize temporary wallet chain tip");
    for _ in 1..address_count {
        unified_addresses.push(
            sync::get_next_available_address(
                db_path.clone(),
                "regtest".to_string(),
                result.account_uuid.clone(),
                "orchard".to_string(),
            )
            .expect("diversified Orchard address"),
        );
    }

    println!(
        "{}",
        json!({
            "accountUuid": result.account_uuid,
            "unifiedAddress": result.unified_address,
            "unifiedAddresses": unified_addresses,
            "transparentAddress": transparent_address,
            "texAddress": tex_address,
            "saplingAddress": sapling_address,
        })
    );
}

/// The app never shows a Sapling address, so derive one from the seed.
fn sapling_address(mnemonic: &str) -> String {
    let seed = keys::mnemonic_to_seed(mnemonic).expect("seed");
    let ufvk = UnifiedSpendingKey::from_seed(
        &WalletNetwork::Regtest,
        seed.expose_secret(),
        zip32::AccountId::ZERO,
    )
    .expect("spending key")
    .to_unified_full_viewing_key();
    let address = ufvk.sapling().expect("Sapling key").default_address().1;
    ZcashAddress::from_sapling(NetworkType::Regtest, address.to_bytes()).encode()
}

fn tex_address_for_transparent(transparent_address: &str) -> String {
    let P2pkhBytes(data) = transparent_address
        .parse::<ZcashAddress>()
        .expect("parse transparent address")
        .convert_if_network(NetworkType::Regtest)
        .expect("regtest transparent P2PKH address");
    ZcashAddress::from_tex(NetworkType::Regtest, data).to_string()
}
