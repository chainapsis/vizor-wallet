//! Issue and provision Bonsai receive addresses for the configured Regtest wallet.
use super::*;
use zakura_pq_keys::SeedPqSigner;
use zcash_client_sqlite::wallet::pq_transparent::IssuedReceiver;

pub(crate) fn receive_bonsai_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    mnemonic: Option<&[u8]>,
) -> Result<Option<String>, String> {
    if network != WalletNetwork::Regtest {
        return Err("Bonsai payments require Regtest".into());
    }

    let account_id = parse_account_uuid(uuid)?;
    ensure_db_migrated_once(path, network)?;
    let mut db = open_wallet_db_for_mutation(path, network)?;
    let account = db
        .get_account(account_id)
        .map_err(|err| err.to_string())?
        .ok_or("Bonsai account not found")?;
    if hardware_signer_kind(account.source()).is_some() {
        return Err("Bonsai receive addresses are not supported for hardware accounts".into());
    }
    let issue = |db: &mut WalletDatabase| {
        with_wallet_db_write_lock("issue Bonsai address", || {
            db.issue_pq_transparent_receiver(account_id)
        })
        .map_err(|err| err.to_string())
    };
    let result = |issued| match issued {
        IssuedReceiver::Fresh(address) | IssuedReceiver::Reused(address) => Ok(Some(address)),
        IssuedReceiver::AwaitingSettlement => {
            Err("Wait for the previous Bonsai payment to settle".to_owned())
        }
        IssuedReceiver::RefillRequired => Ok(None),
        IssuedReceiver::SyncRequired => {
            Err("Sync the account before requesting a PQ transparent address".into())
        }
    };
    if let Some(address) = result(issue(&mut db)?)? {
        return Ok(Some(address));
    }
    let derivation = account
        .source()
        .key_derivation()
        .ok_or("This account has no Bonsai signer")?;
    let Some(mnemonic) = mnemonic else {
        return Ok(None);
    };
    let seed = mnemonic_bytes_to_seed(mnemonic)?;
    let fingerprint =
        SeedFingerprint::from_seed(seed.expose_secret()).ok_or("Invalid seed length")?;
    if derivation.seed_fingerprint() != &fingerprint {
        return Err("The unlocked seed belongs to another wallet".into());
    }
    if let Some(range) = db
        .pq_transparent_refill_range(account_id)
        .map_err(|err| err.to_string())?
    {
        let target = db
            .chain_height()
            .map_err(|e| e.to_string())?
            .ok_or("Sync the account first")?
            + 1;
        let mut signer = SeedPqSigner::new(&seed, &network, target).map_err(|e| e.to_string())?;
        with_wallet_db_write_lock("provision PQ transparent keys", || {
            db.provision_pq_transparent_keys(account_id, &mut signer, range)
        })
        .map_err(|err| err.to_string())?;
    }
    result(issue(&mut db)?)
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
        configure_bonsai(5, 5).unwrap();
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
            drop(db);

            for phrase in [None, Some(mnemonic.as_bytes())] {
                assert_eq!(
                    receive_bonsai_address(path, network, &uuid, phrase).unwrap_err(),
                    "Bonsai receive addresses are not supported for hardware accounts",
                );
            }
            let db = open_wallet_db_for_mutation(path, network).unwrap();
            assert!(db.has_pq_transparent_keys(account).unwrap());
        }
    }

    #[test]
    fn restored_regtest_account_requires_discovery_before_issuing() {
        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(2).unwrap();
        configure_bonsai(5, 5).unwrap();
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
        assert!(receive(None).is_err());
        db.update_chain_tip(4.into()).unwrap();
        drop(db);
        assert!(receive(None).unwrap().is_none());
        let wrong = generate_mnemonic();
        assert!(receive(Some(wrong.as_bytes())).is_err());
        assert!(receive(Some(mnemonic.as_bytes()))
            .unwrap_err()
            .contains("Sync the account"));
        assert!(receive(None).unwrap_err().contains("Sync the account"));
        let db = open_wallet_db_for_mutation(path, network).unwrap();
        assert!(db
            .has_pq_transparent_keys(parse_account_uuid(&uuid).unwrap())
            .unwrap());
        assert!(receive_bonsai_address(path, WalletNetwork::Main, &uuid, None).is_err());
    }
}
