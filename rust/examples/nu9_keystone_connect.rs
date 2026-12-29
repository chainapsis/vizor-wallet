//! Prints the QR codes that connect a Keystone account to Vizor on the NU9 test network. The
//! firmware only shows a Mainnet viewing key, which a Testnet wallet refuses.
//! `scripts/nu9-devnet/connect-keystone.sh` runs it with the words in `KEYSTONE_WORDS`.

use bip0039::{English, Mnemonic};
use ur_registry::zcash::{
    zcash_accounts::ZcashAccounts, zcash_unified_full_viewing_key::ZcashUnifiedFullViewingKey,
};
use zcash_keys::keys::UnifiedSpendingKey;
use zcash_protocol::consensus::{MAIN_NETWORK, TEST_NETWORK};
use zip32::{fingerprint::SeedFingerprint, AccountId};

fn main() {
    let words = std::env::var("KEYSTONE_WORDS").expect("KEYSTONE_WORDS");
    let mnemonic = Mnemonic::<English>::from_phrase(words).expect("the wallet's words");
    let seed = mnemonic.to_seed("");
    // A Keystone derives Mainnet's keys, whatever network the wallet is on.
    let usk = UnifiedSpendingKey::from_seed(&MAIN_NETWORK, &seed, AccountId::ZERO).unwrap();
    let ufvk = usk.to_unified_full_viewing_key().encode(&TEST_NETWORK);
    let account = ZcashUnifiedFullViewingKey::new(ufvk.unwrap(), 0, Some("Keystone".into()));
    let fingerprint = SeedFingerprint::from_seed(&seed).unwrap();
    let cbor: Vec<u8> = ZcashAccounts::new(fingerprint.to_bytes().to_vec(), vec![account])
        .try_into()
        .unwrap();
    let mut encoder = ur::Encoder::new(&cbor, 140, "zcash-accounts").unwrap();
    for _ in 0..encoder.fragment_count() {
        println!("{}", encoder.next_part().unwrap().to_uppercase());
    }
}
