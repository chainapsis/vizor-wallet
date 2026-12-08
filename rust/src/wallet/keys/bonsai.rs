//! Offline issuance of the account's single PQ transparent receiver (ZIP 333, key 0).
use super::*;
use rusqlite::{params, Connection};
use zakura_pq_keys::SeedPqSigner;
use zcash_client_sqlite::wallet::pq_transparent::IssuedReceiver;
use zcash_keys::address::Address;

/// What the receive screen can show for an account's PQ transparent receiver.
///
/// Under ZIP 333's initial rules each account gives out a single PQ receiver,
/// the receiver of key 0. Every payment to it is publicly linked to the others,
/// so once it has been paid the wallet shows it again only after the user agrees.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum BonsaiReceive {
    /// Show this address. `reused` is true when it was shown before and has been paid.
    Ready { address: String, reused: bool },
    /// The receiver has been paid. Ask the user before showing it again.
    ReuseConsentRequired,
    /// The signer must provide key 0 before the wallet can issue the receiver.
    RefillRequired,
}

/// The message shown for a PQ transparent key or issuance error.
pub(crate) fn pq_issuance_error(error: SqliteClientError) -> String {
    use zcash_client_sqlite::error::PqTransparentWalletError;
    match error {
        SqliteClientError::PqTransparent(PqTransparentWalletError::ProvisionalMainnet) => {
            "PQ transparent addresses are not available on Mainnet yet".into()
        }
        e => e.to_string(),
    }
}

pub(crate) fn receive_bonsai_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    mnemonic: Option<&[u8]>,
    allow_reuse: bool,
) -> Result<BonsaiReceive, String> {
    if network != WalletNetwork::Regtest || crate::wallet::network::bonsai_activation().is_none() {
        return Err("Bonsai payments require an activated Regtest".into());
    }
    let id = parse_account_uuid(uuid)?;
    ensure_db_migrated_once(path, network)?;
    let mut db = open_wallet_db_for_mutation(path, network)?;
    let account = db
        .get_account(id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    if hardware_signer_kind(account.source()).is_some() {
        return Err("Bonsai receive addresses are not supported for hardware accounts".into());
    }
    let seed = mnemonic.map(mnemonic_bytes_to_seed).transpose()?;
    let mut signer = match seed.as_ref() {
        Some(seed) => {
            let height = db
                .chain_height()
                .map_err(|e| e.to_string())?
                .ok_or("Sync before issuing a Quantum-Safe address")?
                + 1;
            Some(SeedPqSigner::new(seed, &network, height).map_err(|e| e.to_string())?)
        }
        None => None,
    };
    let provision = |db: &mut WalletDatabase, signer: &mut SeedPqSigner| {
        if let Some(range) = db
            .pq_transparent_refill_range(id)
            .map_err(pq_issuance_error)?
        {
            with_wallet_db_write_lock("provision PQ keys", || {
                db.provision_pq_transparent_keys(id, signer, range)
            })
            .map_err(pq_issuance_error)?;
        }
        Ok::<_, String>(())
    };
    if let Some(signer) = signer.as_mut() {
        provision(&mut db, signer)?;
    }
    // Serialize the recheck, SDK issuance and publication so concurrent first
    // reads or completion callbacks publish one display slot.
    let issue = |db: &mut WalletDatabase| {
        with_wallet_db_write_lock("prepare current PQ receiver", || {
            let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT)?;
            conn.execute_batch(
                "CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_receive (
                account_uuid BLOB NOT NULL, network TEXT NOT NULL,
                commitment BLOB NOT NULL, address TEXT NOT NULL,
                PRIMARY KEY(account_uuid, network))",
            )
            .map_err(|e| e.to_string())?;
            match current(&conn, network, id)? {
                // Not paid yet: showing it again links nothing.
                Some((address, false)) => {
                    return Ok(BonsaiReceive::Ready {
                        address,
                        reused: false,
                    })
                }
                // Paid: ask before the SDK reissues it.
                Some((_, true)) if !allow_reuse => return Ok(BonsaiReceive::ReuseConsentRequired),
                _ => {}
            }
            let (address, reused) = match db
                .issue_pq_transparent_receiver(id)
                .map_err(pq_issuance_error)?
            {
                IssuedReceiver::Fresh(a) => (a, false),
                IssuedReceiver::Reused(_) if !allow_reuse => {
                    return Ok(BonsaiReceive::ReuseConsentRequired)
                }
                IssuedReceiver::Reused(a) => (a, true),
                IssuedReceiver::RefillRequired => return Ok(BonsaiReceive::RefillRequired),
                IssuedReceiver::SyncRequired => {
                    return Err("Finish Quantum-Safe discovery before requesting an address".into())
                }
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
            Ok(BonsaiReceive::Ready { address, reused })
        })
    };
    match (issue(&mut db)?, signer.as_mut()) {
        // Provision key 0, then retry once.
        (BonsaiReceive::RefillRequired, Some(signer)) => {
            provision(&mut db, signer)?;
            issue(&mut db)
        }
        (outcome, _) => Ok(outcome),
    }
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
) -> Result<Option<(String, bool)>, String> {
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
        "SELECT c.address, EXISTS(SELECT 1 FROM pq_transparent_receipts r
            WHERE r.account_id=k.account_id AND r.key_index=k.key_index)
        FROM ext_vizor_bonsai_receive c
        JOIN accounts a ON a.uuid=c.account_uuid
        JOIN pq_transparent_keys k ON k.account_id=a.id AND k.commitment=c.commitment
        WHERE c.account_uuid=?1 AND c.network=?2",
        params![id.expose_uuid(), network_label(network)],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
    .optional()
    .map_err(|e| e.to_string())
}

/// Display-only read. No migrations, key issuance, sync wait or network I/O.
/// A paid receiver is returned only when the user agreed to show it again.
pub(crate) fn cached_bonsai_receive_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    allow_reuse: bool,
) -> Result<Option<BonsaiReceive>, String> {
    if network != WalletNetwork::Regtest || crate::wallet::network::bonsai_activation().is_none() {
        return Err("Bonsai payments require an activated Regtest".into());
    }
    let id = parse_account_uuid(uuid)?;
    let conn = open_readonly_conn_with_timeout(path, Some(READ_DB_BUSY_TIMEOUT))?;
    Ok(
        current(&conn, network, id)?.map(|(address, paid)| match (paid, allow_reuse) {
            (true, false) => BonsaiReceive::ReuseConsentRequired,
            (reused, _) => BonsaiReceive::Ready { address, reused },
        }),
    )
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
            &uuid::Uuid::new_v4().to_string(),
            false,
        )
        .is_err());
        assert!(!path.exists());
    }

    #[test]
    fn hardware_accounts_cannot_issue_preprovisioned_bonsai_addresses() {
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
                "UPDATE pq_transparent_key_pools SET initial_scan_required=0",
                [],
            )
            .unwrap();
            drop(db);

            for phrase in [None, Some(mnemonic.as_bytes())] {
                assert_eq!(
                    receive_bonsai_address(path, network, &uuid, phrase, true).unwrap_err(),
                    "Bonsai receive addresses are not supported for hardware accounts",
                );
            }
            let mut db = open_wallet_db_for_mutation(path, network).unwrap();
            assert!(matches!(
                db.issue_pq_transparent_receiver(account).unwrap(),
                IssuedReceiver::Fresh(_),
            ));
        }
    }

    fn ready(address: &str, reused: bool) -> BonsaiReceive {
        BonsaiReceive::Ready {
            address: address.into(),
            reused,
        }
    }

    #[test]
    fn bonsai_regtest_shows_its_one_receiver_again_only_with_consent() {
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
        let receive = |phrase, allow| receive_bonsai_address(path, network, &uuid, phrase, allow);
        let cached = |allow| cached_bonsai_receive_address(path, network, &uuid, allow).unwrap();
        assert!(cached(true).is_none());
        let mut db = open_wallet_db_for_mutation(path, network).unwrap();
        db.update_chain_tip(3.into()).unwrap();
        assert_eq!(receive(None, false).unwrap(), BonsaiReceive::RefillRequired);
        db.update_chain_tip(4.into()).unwrap();
        drop(db);
        // Without the seed, key 0 cannot be provisioned.
        assert_eq!(receive(None, false).unwrap(), BonsaiReceive::RefillRequired);
        let wrong = generate_mnemonic();
        assert!(receive(Some(wrong.as_bytes()), false).is_err());
        // The seed provisions key 0, but discovery must finish before issuance.
        assert!(receive(Some(mnemonic.as_bytes()), false).is_err());
        let conn = open_wallet_raw_conn_with_timeout(path, READ_DB_BUSY_TIMEOUT).unwrap();
        conn.execute(
            "UPDATE pq_transparent_key_pools SET initial_scan_required=0",
            [],
        )
        .unwrap();
        let BonsaiReceive::Ready {
            address: first,
            reused: false,
        } = receive(None, false).unwrap()
        else {
            panic!("key 0 is issued fresh");
        };
        assert!(first.starts_with("turegtest1"));
        // An unpaid receiver is shown again without asking: nothing links yet.
        assert_eq!(receive(None, false).unwrap(), ready(&first, false));
        assert_eq!(cached(false), Some(ready(&first, false)));
        // Display reads succeed while another connection holds a writer
        // transaction, and never attempt SDK issuance.
        conn.execute_batch("BEGIN IMMEDIATE").unwrap();
        assert_eq!(cached(false), Some(ready(&first, false)));
        conn.execute_batch("ROLLBACK").unwrap();
        assert!(cached_bonsai_receive_address(
            path,
            network,
            &uuid::Uuid::new_v4().to_string(),
            true
        )
        .unwrap()
        .is_none());
        conn.execute(
            "INSERT INTO pq_transparent_transactions(txid,mined_height,raw)
            VALUES (?1,4,X'00')",
            [[1u8; 32].as_slice()],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO pq_transparent_receipts(txid,output_index,account_id,key_index,value_zat)
            SELECT ?1,0,id,0,1000 FROM accounts WHERE uuid=?2",
            params![
                [1u8; 32].as_slice(),
                parse_account_uuid(&uuid).unwrap().expose_uuid()
            ],
        )
        .unwrap();
        // Once paid, the receiver is shown again only with the user's consent,
        // and it is the same receiver: the window holds one key.
        assert_eq!(
            receive(None, false).unwrap(),
            BonsaiReceive::ReuseConsentRequired
        );
        assert_eq!(cached(false), Some(BonsaiReceive::ReuseConsentRequired));
        let BonsaiReceive::Ready {
            address: again,
            reused: true,
        } = receive(None, true).unwrap()
        else {
            panic!("a paid receiver is reused with consent");
        };
        let commitment = |a: &str| match Address::decode(&network, a) {
            Some(Address::Unified(ua)) => ua.pq_transparent().unwrap().1.to_vec(),
            _ => panic!("not a unified address"),
        };
        assert_eq!(commitment(&again), commitment(&first));
        assert_eq!(cached(true), Some(ready(&again, true)));
        assert!(receive_bonsai_address(path, WalletNetwork::Main, &uuid, None, true).is_err());
        // Explicit deletion removes metadata in the same transaction as the account.
        delete_account(path, network, &uuid).unwrap();
        assert!(cached(true).is_none());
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
