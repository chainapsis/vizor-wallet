//! Cache the single external PQ receiver issued by the SDK.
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
    // Keystone provides its keys over QR before this call. A `ledger-bonsai` build
    // issues a Ledger account's receivers from the keys its device set up, and never
    // takes a seed for one. Other builds give a Ledger no Bonsai keys.
    let ledger_keys = cfg!(feature = "ledger-bonsai") && mnemonic.is_none();
    if hardware_signer_kind(account.source()) == Some(HardwareSignerKind::Ledger) && !ledger_keys {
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
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_receive (
            account_uuid BLOB NOT NULL, network TEXT NOT NULL,
            commitment BLOB NOT NULL, address TEXT NOT NULL,
            PRIMARY KEY(account_uuid, network))",
        )
        .map_err(|e| e.to_string())?;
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
        // The SDK has committed the issued key before we publish it. A failed
        // cache write leaves the previous address intact and never exposes a key
        // that recovery does not watch.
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
    current(&conn, network, id)
}

pub(super) fn delete_cached_address(conn: &Connection, uuid: &[u8]) -> Result<(), String> {
    let exists: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master
        WHERE type='table' AND name='ext_vizor_bonsai_receive')",
            [],
            |r| r.get(0),
        )
        .map_err(|e| e.to_string())?;
    if exists {
        conn.execute(
            "DELETE FROM ext_vizor_bonsai_receive WHERE account_uuid=?1",
            [uuid],
        )
        .map_err(|e| e.to_string())?;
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
    fn only_keystone_hardware_accounts_issue_provisioned_bonsai_addresses() {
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

            let ledger_keys = cfg!(feature = "ledger-bonsai") && kind == HardwareSignerKind::Ledger;
            let issued = receive_bonsai_address(path, network, &uuid, None);
            if kind == HardwareSignerKind::Keystone || ledger_keys {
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
            if ledger_keys {
                // A Ledger's keys come from its device, never from a seed.
                assert_eq!(
                    receive_bonsai_address(path, network, &uuid, Some(mnemonic.as_bytes()))
                        .unwrap_err(),
                    "Bonsai receive addresses are not supported for hardware accounts",
                );
            }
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
        // Payment and recovery of the next key must not rotate the displayed address.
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
                "SELECT issued FROM pq_transparent_keys WHERE scope=0 AND key_index=1",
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
