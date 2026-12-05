//! Issue and provision Bonsai receive addresses for the configured Regtest wallet.
use super::*;
use std::num::NonZeroU32;
use zakura_pq_keys::{PqKeyPolicy, PqSigner, SeedPqSigner};
use zcash_client_sqlite::wallet::bonsai::IssuedReceiver;
use zcash_protocol::consensus::NetworkType;

pub(crate) fn receive_bonsai_address(
    path: &str,
    network: WalletNetwork,
    uuid: &str,
    mnemonic: Option<&[u8]>,
) -> Result<Option<String>, String> {
    if network != WalletNetwork::Regtest {
        return Err("Bonsai payments require Regtest".into());
    }
    let activation = crate::wallet::network::bonsai_activation();
    let account_id = parse_account_uuid(uuid)?;
    ensure_db_migrated_once(path, network)?;
    let mut db = open_wallet_db_for_mutation(path, network)?;
    let account = db
        .get_account(account_id)
        .map_err(|err| err.to_string())?
        .ok_or("Bonsai account not found")?;
    let device = hardware_signer_kind(account.source());
    if device == Some(HardwareSignerKind::Ledger) {
        return Err("Ledger cannot derive this wallet's Bonsai addresses".into());
    }
    let issue = |db: &mut WalletDatabase| {
        with_wallet_db_write_lock("issue Bonsai address", || {
            db.issue_bonsai_receiver(account_id, activation)
        })
        .map_err(|err| err.to_string())
    };
    let result = |issued| match issued {
        IssuedReceiver::Fresh(address) | IssuedReceiver::Reused(address) => Ok(Some(address)),
        IssuedReceiver::AwaitingSettlement => {
            Err("Wait for the previous Bonsai payment to settle".to_owned())
        }
        IssuedReceiver::RefillRequired => Ok(None),
    };
    if let Some(address) = result(issue(&mut db)?)? {
        return Ok(Some(address));
    }
    if device.is_some() {
        return Err("Reconnect Keystone to provision its Bonsai public keys".into());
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
    let window = NonZeroU32::new(4).unwrap();
    if let Some(range) = db
        .bonsai_refill_range(account_id, activation, window)
        .map_err(|err| err.to_string())?
    {
        let keys = SeedPqSigner::new(&seed, NetworkType::Regtest)
            .keygen_public(
                derivation.account_index(),
                PqKeyPolicy::first_slice(window),
                range,
            )
            .map_err(|_| "Unable to derive Bonsai receive keys")?;
        with_wallet_db_write_lock("provision Bonsai keys", || {
            db.provision_bonsai_keys(account_id, activation, &keys)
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
        assert!(receive(None).is_err());
        db.update_chain_tip(4.into()).unwrap();
        drop(db);
        assert!(receive(None).unwrap().is_none());
        let wrong = generate_mnemonic();
        assert!(receive(Some(wrong.as_bytes())).is_err());
        let first = receive(Some(mnemonic.as_bytes())).unwrap().unwrap();
        let second = receive(None).unwrap().unwrap();
        assert!(first.starts_with("turegtest1"));
        assert!(second.starts_with("turegtest1"));
        assert_ne!(first, second);
        assert!(receive_bonsai_address(path, WalletNetwork::Main, &uuid, None).is_err());
    }
}
