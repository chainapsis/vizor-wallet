//! The new keys that a Keystone shares by QR once. The wallet library then asks it to approve
//! each transaction, see [`super::sign_request`].

use rusqlite::{params, OptionalExtension};
use zcash_client_backend::pq_shielded::{keystone_keys_request, ViewingKeys};

use super::*;
use crate::wallet::{db::open_wallet_raw_conn_with_timeout, sync::READ_DB_BUSY_TIMEOUT};

/// Older versions stored the device's whole reply, which starts with this.
const REPLY_13: &[u8] = b"HWKS\x0d\x02";

/// The payload that asks a Keystone for the account's new keys, or `None` if the wallet has
/// them already.
pub(crate) fn keys_request(db_path: &str, account_uuid: &str) -> Result<Option<Vec<u8>>, String> {
    let known = viewing_keys(db_path, parse_account_uuid(account_uuid)?)?.is_some();
    Ok((!known).then(keystone_keys_request))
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
    let keys = ViewingKeys::from_keystone(reply).map_err(message)?;
    with_wallet_db_write_lock("key_switch.store_keys", || {
        let mut db = open_wallet_db(db_path, network)?;
        let owner = db.get_account(account).map_err(|e| e.to_string())?;
        let owner = owner.ok_or("Account not found")?;
        if signer(&owner) != Some(HardwareSignerKind::Keystone) {
            return Err("This account is not a Keystone account".into());
        }
        let viewed = owner.ufvk().and_then(|ufvk| ufvk.orchard());
        if viewed != Some(keys.legacy_viewing_key()) {
            return Err("The Keystone reply is for another account".into());
        }
        db.set_switched_ironwood_key(account, keys.payment_viewing_key())
            .map_err(|e| format!("Store the account's new keys: {e}"))?;
        let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
        conn.execute_batch(PROFILE_SCHEMA)
            .and_then(|()| {
                conn.execute(
                    "INSERT OR REPLACE INTO ext_vizor_new_keys VALUES (?1, ?2)",
                    params![account.expose_uuid(), keys.to_bytes()],
                )
            })
            .map_err(|e| format!("Store the account's new keys: {e}"))?;
        Ok(())
    })
}

/// The new keys that the account's Keystone shared, if it did.
pub(super) fn viewing_keys(
    db_path: &str,
    account: AccountUuid,
) -> Result<Option<ViewingKeys>, String> {
    let conn = open_readonly_conn(db_path)?;
    const READ_PROFILE: &str = "SELECT k.profile FROM ext_vizor_new_keys k
        JOIN accounts a ON a.uuid = k.account_uuid WHERE a.uuid = ?1 AND a.key_source = ?2";
    let read = || {
        if !conn.table_exists(None, "ext_vizor_new_keys")? {
            return Ok(None);
        }
        conn.query_row(
            READ_PROFILE,
            params![
                account.expose_uuid(),
                crate::wallet::keys::KEY_SOURCE_KEYSTONE
            ],
            |row| row.get::<_, Vec<u8>>(0),
        )
        .optional()
    };
    let stored = read().map_err(|e: rusqlite::Error| format!("Read the new keys: {e}"))?;
    Ok(stored.and_then(|bytes| {
        let keys = bytes.strip_prefix(REPLY_13).unwrap_or(&bytes);
        ViewingKeys::from_bytes(keys.try_into().ok()?)
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_client_backend::pq_shielded::SpendingKeys;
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
        let device =
            |seed| SpendingKeys::from_seed(&network, &[seed; 32], zip32::AccountId::ZERO).unwrap();
        let store = |device: SpendingKeys| {
            store_keys(&db_path, network, &account, &device.keystone_keys_reply())
        };

        assert!(keys_request(&db_path, &account).unwrap().is_some());
        assert_eq!(
            store(device(9)).unwrap_err(),
            "The Keystone reply is for another account"
        );
        assert!(keys_request(&db_path, &account).unwrap().is_some());
        store(device(7)).unwrap();
        assert!(keys_request(&db_path, &account).unwrap().is_none());

        // An account that was paired by an older version keeps its keys. A row that this version
        // can't read has the device asked again.
        let keys = device(7).viewing_keys().unwrap().to_bytes();
        let overwrite = |stored: Vec<u8>| {
            let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
            conn.execute("UPDATE ext_vizor_new_keys SET profile = ?1", [stored])
                .unwrap();
            let stored = viewing_keys(&db_path, parse_account_uuid(&account).unwrap()).unwrap();
            stored.map(|keys| keys.to_bytes())
        };
        assert_eq!(overwrite([REPLY_13, &keys].concat()), Some(keys));
        assert_eq!(overwrite([b"HWKS\x0c\x02", &keys[..]].concat()), None);
        assert!(keys_request(&db_path, &account).unwrap().is_some());
    }
}
