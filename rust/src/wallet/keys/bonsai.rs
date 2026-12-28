//! Cache the fixed external PQ receiver. Ledger imports can display it before discovery.
use super::*;
use rusqlite::{params, Connection};
use zakura_pq_keys::SeedPqSigner;
use zcash_client_sqlite::wallet::pq_transparent::IssuedReceiver;
use zcash_keys::address::Address;

pub(crate) fn receive_bonsai_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    mnemonic: Option<&[u8]>,
) -> Result<Option<String>, String> {
    if crate::wallet::network::bonsai_activation(network).is_none() {
        return Err("Bonsai payments are not activated on this network".into());
    }
    let id = parse_account_uuid(uuid)?;
    ensure_db_migrated_once(path, network)?;
    let mut db = open_wallet_db_for_mutation(path, network)?;
    let account = db
        .get_account(id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    if hardware_signer_kind(account.source()) == Some(HardwareSignerKind::Vault) {
        if mnemonic.is_some() {
            return Err("Vault accounts use public keys from the account QR".into());
        }
        if let Some(range) = db
            .pq_transparent_refill_range(id)
            .map_err(|e| e.to_string())?
        {
            crate::wallet::sync::bonsai::vault::provision_shared(
                path, network, &mut db, id, range,
            )?;
        }
    } else if hardware_signer_kind(account.source()).is_some()
        && !(cfg!(feature = "bonsai-hardware") && mnemonic.is_none())
    {
        return Err("Bonsai receive addresses are not supported for hardware accounts".into());
    }
    if let Some(bytes) = mnemonic {
        let seed = mnemonic_bytes_to_seed(bytes)?;
        let height = db
            .chain_height()
            .map_err(|e| e.to_string())?
            .ok_or("Sync before issuing a Quantum-Safe address")?
            + 1;
        let mut signer = SeedPqSigner::new(&seed, &network, height).map_err(|e| e.to_string())?;
        if let Some(range) = db
            .pq_transparent_refill_range(id)
            .map_err(|e| e.to_string())?
        {
            with_wallet_db_write_lock("provision PQ keys", || {
                db.provision_pq_transparent_keys(id, &mut signer, range)
            })
            .map_err(|e| e.to_string())?;
        }
    }
    // Serialize the recheck, SDK issuance and publication. Concurrent first reads
    // or completion callbacks must publish the same address.
    with_wallet_db_write_lock("prepare current PQ receiver", || {
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
        ensure_receive_table(&conn)?;
        if let Some(address) = current(&conn, network, id)? {
            return Ok(Some(address));
        }
        let issued = db
            .issue_pq_transparent_receiver(id)
            .map_err(|e| e.to_string())?;
        let address = match issued {
            IssuedReceiver::Fresh(a) | IssuedReceiver::Reused(a) => a,
            IssuedReceiver::RefillRequired | IssuedReceiver::SyncRequired => return Ok(None),
            _ => return Err("A PQ transparent address is unavailable".into()),
        };
        let Some(Address::Unified(ua)) = Address::decode(&network, &address) else {
            return Err("SDK returned an invalid PQ address".into());
        };
        let (_, commitment) = ua.pq_transparent().ok_or("SDK returned no PQ receiver")?;
        // Reconcile the display cache with the SDK after discovery. A failed
        // write leaves the imported Ledger address intact.
        conn.execute(
            "INSERT INTO ext_vizor_bonsai_receive VALUES (?1,?2,?3,?4)
            ON CONFLICT(account_uuid,network) DO UPDATE SET
            commitment=excluded.commitment,address=excluded.address",
            params![
                id.expose_uuid(),
                network_label(network),
                commitment,
                address
            ],
        )
        .map_err(|e| e.to_string())?;
        Ok(Some(address))
    })
}

pub(super) fn ensure_receive_table(conn: &Connection) -> Result<(), String> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_receive (
            account_uuid BLOB NOT NULL, network TEXT NOT NULL,
            commitment BLOB NOT NULL, address TEXT NOT NULL,
            PRIMARY KEY(account_uuid, network))",
    )
    .map_err(|e| e.to_string())
}

#[cfg(feature = "bonsai-hardware")]
pub(super) fn record_import(
    ext: &zcash_client_sqlite::ExtensionTransaction<'_>,
    id: AccountUuid,
    network: WalletNetwork,
    receiver: &zcash_client_backend::pq_transparent::PqTransparentReceiver,
) -> rusqlite::Result<()> {
    ext.execute(
        "INSERT INTO ext_vizor_bonsai_receive (account_uuid, network, commitment, address)
         VALUES (?1, ?2, ?3, ?4)",
        params![
            id.expose_uuid(),
            network_label(network),
            receiver.commitment(),
            receiver.address()
        ],
    )?;
    Ok(())
}

fn network_label(network: WalletNetwork) -> &'static str {
    match network {
        WalletNetwork::Main => "main",
        WalletNetwork::Test => "test",
        WalletNetwork::Regtest => "regtest",
    }
}

fn current(
    conn: &Connection,
    network: WalletNetwork,
    id: AccountUuid,
) -> Result<Option<String>, String> {
    let exists: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master
        WHERE type='table' AND name='ext_vizor_bonsai_receive')",
            [],
            |r| r.get(0),
        )
        .map_err(|e| e.to_string())?;
    if !exists {
        return Ok(None);
    }
    // Join the SDK key store as well: an account deletion or key-store reset
    // cannot resurrect an address left in application metadata.
    conn.query_row(
        "SELECT c.address
        FROM ext_vizor_bonsai_receive c
        JOIN accounts a ON a.uuid=c.account_uuid
        JOIN pq_transparent_keys k ON k.account_id=a.id AND k.scope=0 AND k.key_index=0 AND k.issued=1 AND k.commitment=c.commitment
        WHERE c.account_uuid=?1 AND c.network=?2",
        params![id.expose_uuid(), network_label(network)],
        |r| r.get(0),
    )
    .optional()
    .map_err(|e| e.to_string())
}

/// Display-only read. No migrations, key issuance, sync wait or network I/O.
/// The displayed external receiver stays fixed after payment and discovery.
pub(crate) fn cached_bonsai_receive_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
) -> Result<Option<String>, String> {
    if crate::wallet::network::bonsai_activation(network).is_none() {
        return Err("Bonsai payments are not activated on this network".into());
    }
    let id = parse_account_uuid(uuid)?;
    let conn = open_readonly_conn_with_timeout(path, Some(READ_DB_BUSY_TIMEOUT))?;
    let issued = current(&conn, network, id)?;
    #[cfg(feature = "bonsai-hardware")]
    if issued.is_none() {
        // Display only. Discovery must still issue index zero through the SDK
        // before its scan and balance can be considered complete.
        return crate::wallet::sync::bonsai::ledger::imported_address(&conn, network, id);
    }
    Ok(issued)
}

/// What an account QR's Quantum-Safe keys mean for an account the wallet has.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum VaultKeys {
    /// The account is missing some of them.
    New,
    /// The account already has every one.
    Same,
    /// The account has a different key at one of their indices. Stored keys are
    /// never replaced.
    Different,
}

/// Compares `keys`, which start at index 0, with the account's stored keys: those
/// waiting from a QR and those discovery already uses.
pub(crate) fn compare_vault_keys(
    conn: &Connection,
    id: AccountUuid,
    commitment: &[u8; 32],
    keys: &[[u8; 40]],
) -> Result<VaultKeys, String> {
    let waiting: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master
             WHERE type='table' AND name='ext_vizor_bonsai_vault_keys')",
            [],
            |r| r.get(0),
        )
        .map_err(|e| e.to_string())?;
    let mut missing = false;
    for (index, key) in keys.iter().enumerate() {
        let mut stored: Vec<Vec<u8>> = vec![];
        if waiting {
            if let Some((owner, public_key)) = conn
                .query_row(
                    "SELECT account_commitment,public_key FROM ext_vizor_bonsai_vault_keys
                     WHERE account_uuid=?1 AND key_index=?2",
                    params![id.expose_uuid(), index as u32],
                    |r| Ok((r.get::<_, [u8; 32]>(0)?, r.get::<_, Vec<u8>>(1)?)),
                )
                .optional()
                .map_err(|e| e.to_string())?
            {
                if &owner != commitment {
                    return Ok(VaultKeys::Different);
                }
                stored.push(public_key);
            }
        }
        stored.extend(
            conn.query_row(
                "SELECT k.public_key FROM pq_transparent_keys k JOIN accounts a ON a.id=k.account_id
                 WHERE a.uuid=?1 AND k.scope=0 AND k.key_index=?2",
                params![id.expose_uuid(), index as u32],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?,
        );
        if stored
            .iter()
            .any(|stored| stored.as_slice() != key.as_slice())
        {
            return Ok(VaultKeys::Different);
        }
        missing |= stored.is_empty();
    }
    Ok(if missing {
        VaultKeys::New
    } else {
        VaultKeys::Same
    })
}

/// Stores the keys an account is missing. Discovery provisions them from here.
pub(crate) fn add_vault_keys(
    conn: &Connection,
    id: AccountUuid,
    commitment: &[u8; 32],
    keys: &[[u8; 40]],
) -> Result<VaultKeys, String> {
    conn.execute_batch(VAULT_KEYS_SCHEMA)
        .map_err(|e| e.to_string())?;
    let outcome = compare_vault_keys(conn, id, commitment, keys)?;
    if outcome == VaultKeys::New {
        for (index, key) in keys.iter().enumerate() {
            conn.execute(
                "INSERT OR IGNORE INTO ext_vizor_bonsai_vault_keys VALUES (?1,?2,?3,?4)",
                params![
                    id.expose_uuid(),
                    index as u32,
                    key.as_slice(),
                    commitment.as_slice()
                ],
            )
            .map_err(|e| e.to_string())?;
        }
    }
    Ok(outcome)
}

pub(crate) fn has_waiting_vault_key(conn: &Connection, id: AccountUuid) -> rusqlite::Result<bool> {
    let waiting: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master
         WHERE type='table' AND name='ext_vizor_bonsai_vault_keys')",
        [],
        |r| r.get(0),
    )?;
    if !waiting {
        return Ok(false);
    }
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM ext_vizor_bonsai_vault_keys
         WHERE account_uuid=?1 AND key_index=0)",
        [id.expose_uuid()],
        |r| r.get(0),
    )
}

pub(super) fn delete_cached_address(conn: &Connection, uuid: &[u8]) -> Result<(), String> {
    for table in ["ext_vizor_bonsai_receive", "ext_vizor_bonsai_vault_keys"] {
        let exists: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",
                [table],
                |r| r.get(0),
            )
            .map_err(|e| e.to_string())?;
        if exists {
            conn.execute(
                &format!("DELETE FROM {table} WHERE account_uuid=?1"),
                [uuid],
            )
            .map_err(|e| e.to_string())?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::network::{
        configure_bonsai, configure_regtest_nu6_3_activation_height,
        configure_regtest_nu7_activation_height,
    };

    #[test]
    fn cached_read_never_recreates_a_reset_wallet() {
        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(2, 5).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("deleted.db");
        assert!(cached_bonsai_receive_address(
            path.to_str().unwrap(),
            WalletNetwork::Regtest,
            &uuid::Uuid::new_v4().to_string()
        )
        .is_err());
        assert!(!path.exists());
    }

    #[test]
    fn only_a_hardware_build_issues_provisioned_bonsai_addresses_for_devices() {
        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(2, 5).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("hardware.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Regtest;
        let mnemonic = generate_mnemonic();
        let seed = mnemonic_to_seed(&mnemonic).unwrap();
        let fingerprint = SeedFingerprint::from_seed(seed.expose_secret()).unwrap();

        for (index, kind) in [HardwareSignerKind::Keystone, HardwareSignerKind::Ledger]
            .into_iter()
            .enumerate()
        {
            let ufvk = software_account_ufvk(network, &seed, index as u32)
                .unwrap()
                .encode(&network)
                .unwrap();
            let (uuid, _) = import_hardware_account(
                path,
                network,
                "Hardware",
                &ufvk,
                &fingerprint.to_bytes(),
                index as u32,
                Some(2),
                kind,
            )
            .unwrap();
            let account = parse_account_uuid(&uuid).unwrap();
            let mut db = open_wallet_db_for_mutation(path, network).unwrap();
            db.update_chain_tip(4.into()).unwrap();
            let range = db.pq_transparent_refill_range(account).unwrap().unwrap();
            let mut signer = SeedPqSigner::new(&seed, &network, 5.into()).unwrap();
            db.provision_pq_transparent_keys(account, &mut signer, range)
                .unwrap();
            let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
            conn.execute(
                "UPDATE pq_transparent_accounts SET initial_scan_required=0",
                [],
            )
            .unwrap();
            drop(db);

            let issued = receive_bonsai_address(path, network, &uuid, None);
            if cfg!(feature = "bonsai-hardware") {
                // Issued from keys already provisioned, as the device's would be.
                assert!(issued.unwrap().unwrap().starts_with("turegtest1"));
            } else {
                assert_eq!(
                    issued.unwrap_err(),
                    "Bonsai receive addresses are not supported for hardware accounts",
                );
                let mut db = open_wallet_db_for_mutation(path, network).unwrap();
                assert!(matches!(
                    db.issue_pq_transparent_receiver(account).unwrap(),
                    IssuedReceiver::Fresh(_),
                ));
            }
            // A device's keys never come from a seed.
            assert_eq!(
                receive_bonsai_address(path, network, &uuid, Some(mnemonic.as_bytes()))
                    .unwrap_err(),
                "Bonsai receive addresses are not supported for hardware accounts",
            );
        }
    }

    #[test]
    fn bonsai_regtest_issues_and_reopens_with_only_provisioned_public_keys() {
        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(2, 5).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("receive.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Regtest;
        let mnemonic = generate_mnemonic();
        let seed = mnemonic_to_seed(&mnemonic).unwrap();
        let (uuid, _) = init_db_and_create_account(path, network, &seed, None, "Regtest").unwrap();
        let receive = |phrase| receive_bonsai_address(path, network, &uuid, phrase);
        assert!(cached_bonsai_receive_address(path, network, &uuid)
            .unwrap()
            .is_none());
        let mut db = open_wallet_db_for_mutation(path, network).unwrap();
        db.update_chain_tip(3.into()).unwrap();
        assert!(receive(None).unwrap().is_none());
        db.update_chain_tip(4.into()).unwrap();
        drop(db);
        assert!(receive(None).unwrap().is_none());
        let wrong = generate_mnemonic();
        assert!(receive(Some(wrong.as_bytes())).is_err());
        assert!(receive(Some(mnemonic.as_bytes())).unwrap().is_none());
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "UPDATE pq_transparent_accounts SET initial_scan_required=0",
            [],
        )
        .unwrap();
        let first = receive(None).unwrap().unwrap();
        let second = receive(None).unwrap().unwrap();
        assert!(first.starts_with("turegtest1"));
        assert!(second.starts_with("turegtest1"));
        assert_eq!(first, second);
        assert_eq!(
            cached_bonsai_receive_address(path, network, &uuid).unwrap(),
            Some(first)
        );
        // Display reads succeed even while another connection holds a writer
        // transaction, and never attempt SDK issuance or change the issued flag.
        conn.execute_batch("BEGIN IMMEDIATE").unwrap();
        for _ in 0..3 {
            assert_eq!(
                cached_bonsai_receive_address(path, network, &uuid)
                    .unwrap()
                    .as_deref(),
                Some(second.as_str())
            );
        }
        conn.execute_batch("ROLLBACK").unwrap();
        assert!(
            cached_bonsai_receive_address(path, network, &uuid::Uuid::new_v4().to_string())
                .unwrap()
                .is_none()
        );
        // Settlement must neither rotate the displayed address nor provision another key.
        conn.execute(
            "INSERT INTO pq_transparent_transactions(txid,mined_height,raw)
            VALUES (?1,4,X'00')",
            [[1u8; 32].as_slice()],
        )
        .unwrap();
        conn.execute("INSERT INTO pq_transparent_receipts(txid,output_index,account_id,scope,key_index,value_zat)
                SELECT ?1,0,id,0,0,1000 FROM accounts WHERE uuid=?2",
                params![[1u8;32].as_slice(), parse_account_uuid(&uuid).unwrap().expose_uuid()]).unwrap();
        assert_eq!(receive(None).unwrap().as_deref(), Some(second.as_str()));
        conn.execute(
            "UPDATE pq_transparent_keys SET settled=1 WHERE scope=0 AND key_index=0",
            [],
        )
        .unwrap();
        receive(Some(mnemonic.as_bytes())).unwrap();
        assert!(!conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM pq_transparent_keys WHERE scope=0 AND key_index>0)",
                [],
                |r| r.get::<_, bool>(0)
            )
            .unwrap());
        assert_eq!(receive(None).unwrap(), Some(second.clone()));
        conn.execute("DELETE FROM pq_transparent_receipts", [])
            .unwrap();
        assert_eq!(
            cached_bonsai_receive_address(path, network, &uuid).unwrap(),
            Some(second)
        );
        // Explicit deletion removes metadata in the same transaction as the account.
        delete_account(path, network, &uuid).unwrap();
        assert!(cached_bonsai_receive_address(path, network, &uuid)
            .unwrap()
            .is_none());
        assert_eq!(
            conn.query_row("SELECT count(*) FROM ext_vizor_bonsai_receive", [], |r| r
                .get::<_, i64>(
                0
            ))
            .unwrap(),
            0
        );
    }
}
