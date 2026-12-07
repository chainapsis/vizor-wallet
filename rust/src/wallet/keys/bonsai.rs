//! Offline issuance from the SDK's fixed recoverable PQ key window.
use super::*;
use zakura_pq_keys::SeedPqSigner;
use zcash_client_sqlite::wallet::pq_transparent::IssuedReceiver;

pub(crate) fn receive_bonsai_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    mnemonic: Option<&[u8]>,
) -> Result<Option<String>, String> {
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
    let kind = hardware_signer_kind(account.source());
    // A `ledger-bonsai` build issues a Ledger account's receivers from the keys
    // its device set up; it never takes a seed for one.
    let ledger_keys = cfg!(feature = "ledger-bonsai")
        && kind == Some(HardwareSignerKind::Ledger)
        && mnemonic.is_none();
    if kind.is_some() && !ledger_keys {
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
    let issued =
        with_wallet_db_write_lock("issue PQ receiver", || db.issue_pq_transparent_receiver(id))
            .map_err(|e| e.to_string())?;
    match issued {
        IssuedReceiver::Fresh(a) | IssuedReceiver::Reused(a) => Ok(Some(a)),
        IssuedReceiver::RefillRequired | IssuedReceiver::SyncRequired => Ok(None),
        IssuedReceiver::HeldByPayments => {
            Err("Finish or cancel a pending payment before requesting another address".into())
        }
        IssuedReceiver::AwaitingSettlement => {
            Err("Wait for the previous Bonsai payment to settle".into())
        }
        _ => Err("A PQ transparent address is unavailable".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::network::{
        configure_bonsai, configure_regtest_nu6_3_activation_height,
        configure_regtest_nu7_activation_height,
    };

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

            let ledger_keys = cfg!(feature = "ledger-bonsai") && kind == HardwareSignerKind::Ledger;
            for phrase in [None, Some(mnemonic.as_bytes())] {
                let issued = receive_bonsai_address(path, network, &uuid, phrase);
                if ledger_keys && phrase.is_none() {
                    // Issued from keys already provisioned, as a Ledger's would be.
                    assert!(matches!(issued, Ok(Some(_))));
                } else {
                    assert_eq!(
                        issued.unwrap_err(),
                        "Bonsai receive addresses are not supported for hardware accounts",
                    );
                }
            }
            let mut db = open_wallet_db_for_mutation(path, network).unwrap();
            let issued = db.issue_pq_transparent_receiver(account).unwrap();
            assert!(matches!(issued, IssuedReceiver::Fresh(_)));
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
            "UPDATE pq_transparent_key_pools SET initial_scan_required=0",
            [],
        )
        .unwrap();
        let first = receive(None).unwrap().unwrap();
        let second = receive(None).unwrap().unwrap();
        assert!(first.starts_with("turegtest1"));
        assert!(second.starts_with("turegtest1"));
        assert_ne!(first, second);
        assert!(receive_bonsai_address(path, WalletNetwork::Main, &uuid, None).is_err());
    }
}
