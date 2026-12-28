//! What a Keystone account asks its device by QR: once for its new keys, and then for the
//! approval of each transaction. `rust/key_switch/src/wire.rs` has the payloads.

use rusqlite::{params, OptionalExtension};

use super::*;
use crate::wallet::{db::open_wallet_raw_conn_with_timeout, sync::READ_DB_BUSY_TIMEOUT};
use ::key_switch::{device::Profile, wire::Request};

/// The payload that asks a Keystone for the account's new keys, or `None` if the wallet has
/// them already.
pub(crate) fn keys_request(db_path: &str, account_uuid: &str) -> Result<Option<Vec<u8>>, String> {
    let known = profile(db_path, parse_account_uuid(account_uuid)?)?.is_some();
    Ok((!known).then(|| Request::Export.encode()))
}

/// Stores the new keys in the Keystone's `reply` to [`keys_request`]. The wallet then finds
/// what the account received at its new addresses.
pub(crate) fn store_keys(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    reply: &[u8],
) -> Result<(), String> {
    let account = parse_account_uuid(account_uuid)?;
    let profile = Profile::decode(reply)?;
    with_wallet_db_write_lock("key_switch.store_keys", || {
        let mut db = open_wallet_db(db_path, network)?;
        let owner = db.get_account(account).map_err(|e| e.to_string())?;
        let owner = owner.ok_or("Account not found")?;
        if signer(&owner) != Some(HardwareSignerKind::Keystone) {
            return Err("This account is not a Keystone account".into());
        }
        let viewed = owner.ufvk().and_then(|ufvk| ufvk.orchard());
        if viewed.map(FullViewingKey::to_bytes) != Some(profile.old_fvk().to_bytes()) {
            return Err("The Keystone reply is for another account".into());
        }
        db.set_switched_ironwood_key(account, profile.new_fvk())
            .map_err(|e| format!("Store the account's new keys: {e}"))?;
        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS ext_vizor_new_keys (
                account_uuid BLOB PRIMARY KEY REFERENCES accounts(uuid) ON DELETE CASCADE,
                profile BLOB NOT NULL
            );",
        )
        .and_then(|()| {
            conn.execute(
                "INSERT OR REPLACE INTO ext_vizor_new_keys VALUES (?1, ?2)",
                params![account.expose_uuid(), reply],
            )
        })
        .map_err(|e| format!("Store the account's new keys: {e}"))?;
        Ok(())
    })
}

/// The new keys that the account's Keystone shared, if it did in the current format.
pub(super) fn profile(db_path: &str, account: AccountUuid) -> Result<Option<Profile>, String> {
    let conn = open_readonly_conn(db_path)?;
    let read = || {
        if !conn.table_exists(None, "ext_vizor_new_keys")? {
            return Ok(None);
        }
        conn.query_row(
            "SELECT profile FROM ext_vizor_new_keys WHERE account_uuid = ?1",
            [account.expose_uuid()],
            |row| row.get::<_, Vec<u8>>(0),
        )
        .optional()
    };
    let stored = read().map_err(|e: rusqlite::Error| format!("Read the new keys: {e}"))?;
    Ok(stored.and_then(|bytes| Profile::decode(&bytes).ok()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use ::key_switch::device::Device;
    use zcash_keys::keys::UnifiedSpendingKey;

    #[test]
    fn stores_the_new_keys_of_its_own_keystone_once() {
        let network = WalletNetwork::Test;
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("wallet.db").display().to_string();
        let usk =
            UnifiedSpendingKey::from_seed(&network, &[7; 32], zip32::AccountId::ZERO).unwrap();
        let (account, _) = crate::wallet::keys::import_hardware_account(
            &db_path,
            network,
            "Keystone",
            &(usk.to_unified_full_viewing_key().encode(&network)).unwrap(),
            &[1; 32],
            0,
            Some(4_000_000),
            HardwareSignerKind::Keystone,
        )
        .unwrap();
        let store =
            |device: Device| store_keys(&db_path, network, &account, &device.profile().encode());

        assert!(keys_request(&db_path, &account).unwrap().is_some());
        let other = Device::from_seed(&[9; 32]).unwrap();
        assert_eq!(
            store(other).unwrap_err(),
            "The Keystone reply is for another account"
        );
        assert!(keys_request(&db_path, &account).unwrap().is_some());
        store(Device::new(*usk.orchard()).unwrap()).unwrap();
        assert!(keys_request(&db_path, &account).unwrap().is_none());
    }
}
