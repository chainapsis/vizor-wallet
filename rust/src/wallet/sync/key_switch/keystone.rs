//! The new keys of a Keystone account. The QR code that connects the account has them. An account
//! that was connected without them learns them from its first key switch.

use rusqlite::{params, OptionalExtension};
use zcash_client_backend::pq_shielded::ViewingKeys;
use zcash_client_sqlite::{error::SqliteClientError, ExtensionTransaction};
use zcash_keys::keys::UnifiedFullViewingKey;

use super::*;
use crate::wallet::{
    db::open_wallet_raw_conn_with_timeout, keystone::KeystoneAccountInfo,
    sync::READ_DB_BUSY_TIMEOUT,
};

/// The new keys in `shared`, which a Keystone's connect code has for the account with `ufvk`.
/// `None` on a network without NU9.
pub(crate) fn connected_keys(
    network: WalletNetwork,
    ufvk: &UnifiedFullViewingKey,
    shared: &[u8],
) -> Result<Option<ViewingKeys>, String> {
    if network.activation_height(NetworkUpgrade::Nu9).is_none() {
        return Ok(None);
    }
    let keys = (ufvk.orchard())
        .zip(shared.try_into().ok())
        .and_then(|(legacy, shared)| ViewingKeys::from_keystone(legacy, shared));
    keys.map(Some)
        .ok_or("The Keystone's code has bad new keys".into())
}

/// Makes the table of [`save_keys`], which can't do that in its transaction.
pub(crate) fn ensure_keys_table(db_path: &str) -> Result<(), String> {
    open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?
        .execute_batch(PROFILE_SCHEMA)
        .map_err(|e| format!("Store the account's new keys: {e}"))
}

/// Keeps the new `keys` of `account`, with which the wallet builds its transactions.
pub(crate) fn save_keys(
    ext: &ExtensionTransaction<'_>,
    account: AccountUuid,
    keys: &ViewingKeys,
) -> Result<(), SqliteClientError> {
    ext.execute(
        "INSERT OR REPLACE INTO ext_vizor_new_keys VALUES (?1, ?2)",
        params![account.expose_uuid(), keys.to_bytes()],
    )?;
    Ok(())
}

/// Whether the wallet lacks the new keys of a Keystone account, and so can't see what the
/// account holds at its new addresses.
pub(crate) fn keys_missing(db_path: &str, account_uuid: &str) -> Result<bool, String> {
    Ok(viewing_keys(db_path, parse_account_uuid(account_uuid)?)?.is_none())
}

/// Stores the new keys that the connect code of the account's Keystone has, whose accounts are
/// `shown`. The wallet then finds what the account received at its new addresses. Returns false
/// if the code has no new keys for this account.
pub(crate) fn store_keys(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    shown: &[KeystoneAccountInfo],
) -> Result<bool, String> {
    let account = parse_account_uuid(account_uuid)?;
    with_wallet_db_write_lock("key_switch.store_keys", || {
        let mut db = open_wallet_db(db_path, network)?;
        let owner = db.get_account(account).map_err(|e| e.to_string())?;
        let owner = owner.ok_or("Account not found")?;
        if signer(&owner) != Some(HardwareSignerKind::Keystone) {
            return Err("This account is not a Keystone account".into());
        }
        let old = owner.ufvk().and_then(|ufvk| ufvk.orchard());
        let found = shown.iter().find_map(|shown| {
            let ufvk = UnifiedFullViewingKey::decode(&network, &shown.ufvk).ok()?;
            let shared = shown.new_keys.as_ref()?;
            (old.is_some() && ufvk.orchard() == old).then_some((ufvk, shared))
        });
        let Some((ufvk, shared)) = found else {
            return Ok(false);
        };
        let Some(keys) = connected_keys(network, &ufvk, shared)? else {
            return Ok(false);
        };
        ensure_keys_table(db_path)?;
        db.transactionally_with_extension(|db, ext| {
            db.set_switched_ironwood_key(account, keys.payment_viewing_key())?;
            // The balance the app saved leaves out what the new addresses hold. Without it the app
            // says that it is still importing, also after a restart, until those are scanned.
            ext.execute(
                "DELETE FROM ext_vizor_balance_cache WHERE account_uuid = ?1",
                params![account.expose_uuid()],
            )?;
            save_keys(ext, account, &keys)
        })
        .map_err(|e| format!("Store the account's new keys: {e}"))?;
        Ok(true)
    })
}

/// The new keys of a Keystone account, if the wallet has them.
pub(super) fn viewing_keys(
    db_path: &str,
    account: AccountUuid,
) -> Result<Option<ViewingKeys>, String> {
    profile(db_path, account, crate::wallet::keys::KEY_SOURCE_KEYSTONE)
}

pub(super) fn profile(
    db_path: &str,
    account: AccountUuid,
    source: &str,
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
            params![account.expose_uuid(), source],
            |row| row.get::<_, Vec<u8>>(0),
        )
        .optional()
    };
    let stored = read().map_err(|e: rusqlite::Error| format!("Read the new keys: {e}"))?;
    Ok(stored.and_then(|bytes| {
        let bytes = zeroize::Zeroizing::new(bytes);
        ViewingKeys::from_bytes(bytes.as_slice().try_into().ok()?)
    }))
}
