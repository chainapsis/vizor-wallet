use super::*;
use crate::wallet::keys;

/// Only that account's own seed fills the gap.
#[test]
fn an_account_from_an_older_version_gets_its_new_keys_from_the_seed() {
    let network = WalletNetwork::Test;
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("wallet.db").display().to_string();
    let seed = SecretVec::new(vec![7; 32]);
    let birthday = Some(4_000_000);
    // The network has no NU9 yet, so this stores no new keys.
    keys::ensure_db_initialized(&db_path, network).unwrap();
    let (account, _) = keys::add_account(&db_path, network, "Old", &seed, birthday).unwrap();
    assert!(!needs_seed(&db_path, network, &account).unwrap());

    crate::wallet::network::configure_testnet_nu9_activation_height(4_795_153).unwrap();
    assert!(needs_seed(&db_path, network, &account).unwrap());
    let other = SecretVec::new(vec![9; 32]);
    assert!(store_seed_keys(&db_path, network, &account, &other).is_err());
    assert!(needs_seed(&db_path, network, &account).unwrap());
    store_seed_keys(&db_path, network, &account, &seed).unwrap();
    assert!(!needs_seed(&db_path, network, &account).unwrap());
}
