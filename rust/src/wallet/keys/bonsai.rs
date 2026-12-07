//! Offline issuance from the SDK's fixed recoverable PQ key window.
use super::*;
use zakura_pq_keys::SeedPqSigner;
use zcash_client_sqlite::wallet::pq_transparent::IssuedReceiver;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct IssuedBonsaiAddress {
    pub address: String,
    pub reused: bool,
}

pub(crate) fn receive_bonsai_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    mnemonic: Option<&[u8]>,
) -> Result<Option<IssuedBonsaiAddress>, String> {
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
        IssuedReceiver::Fresh(address) => Ok(Some(IssuedBonsaiAddress {
            address,
            reused: false,
        })),
        IssuedReceiver::Reused(address) => Ok(Some(IssuedBonsaiAddress {
            address,
            reused: true,
        })),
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

            for phrase in [None, Some(mnemonic.as_bytes())] {
                assert_eq!(
                    receive_bonsai_address(path, network, &uuid, phrase).unwrap_err(),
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
        let tip_hash = [0x44u8; 32];
        let activation = u32::from(
            zcash_protocol::consensus::Parameters::activation_height(
                &network,
                zcash_protocol::consensus::NetworkUpgrade::Nu8,
            )
            .unwrap(),
        );
        conn.execute(
            "INSERT OR REPLACE INTO blocks(height,hash,time,sapling_tree) VALUES(4,?1,1000,X'000000')",
            [tip_hash.as_slice()],
        )
        .unwrap();
        conn.execute(
            "UPDATE pq_transparent_key_pools SET initial_scan_required=0, target_height=4, target_hash=?1",
            [tip_hash.as_slice()],
        )
        .unwrap();
        conn.execute(
            "UPDATE pq_transparent_keys SET scanned_start=MAX(?1,(SELECT birthday_height FROM accounts WHERE accounts.id=account_id)), scanned_height=4, scanned_hash=?2",
            rusqlite::params![activation, tip_hash.as_slice()],
        )
        .unwrap();
        let first = receive(None).unwrap().unwrap();
        let second = receive(None).unwrap().unwrap();
        assert!(first.address.starts_with("turegtest1"));
        assert!(second.address.starts_with("turegtest1"));
        assert_ne!(first.address, second.address);
        assert!(!first.reused);
        assert!(!second.reused);
        let mut last = second.address;
        for _ in 2..10 {
            let next = receive(None).unwrap().unwrap();
            assert!(!next.reused);
            assert_ne!(next.address, last);
            last = next.address;
        }
        let reused = receive(None).unwrap().unwrap();
        assert!(reused.reused);
        assert_eq!(reused.address, last);
        assert!(receive_bonsai_address(path, WalletNetwork::Main, &uuid, None).is_err());
    }
}
