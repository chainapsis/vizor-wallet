//! The distinct vault companion account protocol. It grants no signing route.

use std::{
    sync::{Mutex, OnceLock},
    time::Instant,
};

use uuid::Uuid;

use crate::wallet::{
    keys,
    network::WalletNetwork,
    vault::{self, session::AccountScanSessions},
};

pub struct VaultAccountExport {
    pub canonical_bytes: Vec<u8>,
    pub ufvk: String,
    pub account_index: u32,
    pub seed_fingerprint: Vec<u8>,
    pub account_commitment: Vec<u8>,
    pub display_name: Option<String>,
    /// How many Quantum-Safe keys the QR carries that this build will use.
    pub quantum_safe_keys: u32,
    pub has_shielded_keys: bool,
}

fn account_to_api(account: vault::AccountExport) -> Result<VaultAccountExport, vault::Error> {
    let mut bytes = account.encode_zeroizing()?;
    Ok(VaultAccountExport {
        // Transfer the original buffer to the bridge without copying field 25.
        canonical_bytes: std::mem::take(&mut *bytes),
        ufvk: account.ufvk().to_owned(),
        account_index: account.account_index(),
        seed_fingerprint: account.seed_fingerprint().to_vec(),
        account_commitment: account.commitment().to_vec(),
        display_name: account.display_name().map(str::to_owned),
        has_shielded_keys: account.network() == WalletNetwork::Test && account.has_shielded_keys(),
        quantum_safe_keys: keys::vault_quantum_safe_keys(&account, account.network())
            .map_or(0, |keys| keys.len() as u32),
    })
}

pub fn validate_vault_account_export(
    canonical_bytes: Vec<u8>,
    wallet_network: String,
) -> Result<VaultAccountExport, String> {
    let canonical_bytes = zeroize::Zeroizing::new(canonical_bytes);
    let account =
        vault::AccountExport::decode(&canonical_bytes).map_err(|error| error.to_string())?;
    account
        .validate_identity(network(&wallet_network)?)
        .map_err(|error| error.to_string())?;
    account_to_api(account).map_err(|error| error.to_string())
}

pub struct VaultAccountScanResult {
    pub status: String,
    pub unique_parts: u32,
    pub source_parts: u32,
    pub account: Option<VaultAccountExport>,
}

fn sessions() -> &'static Mutex<AccountScanSessions> {
    static SESSIONS: OnceLock<Mutex<AccountScanSessions>> = OnceLock::new();
    SESSIONS.get_or_init(|| Mutex::new(AccountScanSessions::default()))
}

fn owner_id(id: &str) -> Result<Uuid, String> {
    if id.len() != 36 {
        return Err(vault::Error::Closed.to_string());
    }
    Uuid::parse_str(id).map_err(|_| vault::Error::Closed.to_string())
}

fn network(value: &str) -> Result<WalletNetwork, String> {
    WalletNetwork::from_str(value).ok_or_else(|| "Unsupported vault account network".to_string())
}

pub fn open_vault_account_scan(wallet_network: String) -> Result<String, String> {
    sessions()
        .lock()
        .map_err(|_| "Vault account scanner is unavailable".to_string())?
        .open(network(&wallet_network)?, Instant::now())
        .map(|id| id.to_string())
}

pub fn receive_vault_account_frame(
    owner: String,
    frame: Vec<u8>,
) -> Result<VaultAccountScanResult, String> {
    let frame = zeroize::Zeroizing::new(frame);
    let status = sessions()
        .lock()
        .map_err(|_| "Vault account scanner is unavailable".to_string())?
        .receive(owner_id(&owner)?, &frame, Instant::now());
    Ok(account_scan_result(status))
}

// Only presentation categories cross this boundary. The session has already
// validated the QR and retired a failed owner; no error becomes an account.
fn account_scan_result(result: Result<vault::ScanStatus, vault::Error>) -> VaultAccountScanResult {
    let status = match result {
        Ok(status) => status,
        Err(error) => {
            let status = match error {
                vault::Error::UnsupportedNetwork => "wrong_network",
                vault::Error::UnsupportedRequest => "update_required",
                vault::Error::FrameKind | vault::Error::UnsupportedMessage => "wrong_qr",
                vault::Error::Closed => "closed",
                _ => "invalid_qr",
            };
            return VaultAccountScanResult {
                status: status.to_owned(),
                unique_parts: 0,
                source_parts: 0,
                account: None,
            };
        }
    };
    let (status, unique_parts, source_parts, account) = match status {
        vault::ScanStatus::Pending {
            unique_parts,
            source_parts,
        } => ("pending", unique_parts as u32, source_parts, None),
        vault::ScanStatus::Duplicate {
            unique_parts,
            source_parts,
        } => ("duplicate", unique_parts as u32, source_parts, None),
        vault::ScanStatus::Complete(account) => match account_to_api(account) {
            Ok(account) => ("complete", 0, 0, Some(account)),
            Err(_) => ("invalid_qr", 0, 0, None),
        },
    };
    VaultAccountScanResult {
        status: status.to_string(),
        unique_parts,
        source_parts,
        account,
    }
}

pub fn close_vault_account_scan(owner: String) -> Result<bool, String> {
    Ok(sessions()
        .lock()
        .map_err(|_| "Vault account scanner is unavailable".to_string())?
        .close(owner_id(&owner)?))
}

/// Re-decode canonical bytes at import; Dart never assigns a signer vendor.
pub fn import_vault_account(
    db_path: String,
    wallet_network: String,
    name: String,
    canonical_bytes: Vec<u8>,
    birthday_height: u64,
) -> Result<crate::api::wallet::AccountCreationResult, String> {
    let canonical_bytes = zeroize::Zeroizing::new(canonical_bytes);
    let network = network(&wallet_network)?;
    let admitted = vault::AccountExport::decode(&canonical_bytes)
        .and_then(|account| account.admit(network))
        .map_err(|error| error.to_string())?;
    let (account_uuid, unified_address) =
        keys::import_vault_account(&db_path, network, &name, &admitted, birthday_height)?;
    Ok(crate::api::wallet::AccountCreationResult {
        account_uuid,
        unified_address,
    })
}

/// A match can belong to any signer. A software account has no hardware signer.
pub struct VaultAccountMatch {
    pub account_uuid: String,
    pub hardware_signer_kind: Option<String>,
}

/// Returns the existing record that native import would reject as a collision.
/// Canonical/network validation precedes lookup; no signer metadata is changed.
pub fn find_existing_vault_account(
    db_path: String,
    wallet_network: String,
    canonical_bytes: Vec<u8>,
) -> Result<Option<VaultAccountMatch>, String> {
    let canonical_bytes = zeroize::Zeroizing::new(canonical_bytes);
    let network = network(&wallet_network)?;
    let account = vault::AccountExport::decode(&canonical_bytes)
        .and_then(|account| account.admit(network))
        .map_err(|error| error.to_string())?;
    Ok(
        keys::existing_account_for_vault_import(&db_path, network, &account)?.map(
            |(account_uuid, signer)| VaultAccountMatch {
                account_uuid,
                hardware_signer_kind: signer.map(|kind| kind.as_str().to_owned()),
            },
        ),
    )
}

/// Compare the QR with the stored account. `add` includes a new public receiver,
/// `add_shielded` only adds shielded viewing keys. Other results are `same`,
/// `different` (conflicting keys) and `none` (no applicable keys or account).
pub fn vault_account_quantum_safe_keys(
    db_path: String,
    wallet_network: String,
    canonical_bytes: Vec<u8>,
) -> Result<String, String> {
    let canonical_bytes = zeroize::Zeroizing::new(canonical_bytes);
    let (network, account) = admitted(&wallet_network, &canonical_bytes)?;
    Ok(
        match keys::vault_account_quantum_safe_keys(&db_path, network, &account, None)? {
            None => "none",
            Some((_, keys::VaultKeys::New)) => "add",
            Some((_, keys::VaultKeys::NewShielded)) => "add_shielded",
            Some((_, keys::VaultKeys::Same)) => "same",
            Some((_, keys::VaultKeys::Different)) => "different",
        }
        .to_owned(),
    )
}

/// Stores the Quantum-Safe keys the account lacks and returns its ID. Refuses keys
/// that differ from stored ones, which are never replaced.
pub fn add_vault_account_quantum_safe_keys(
    account_uuid: String,
    db_path: String,
    wallet_network: String,
    canonical_bytes: Vec<u8>,
) -> Result<String, String> {
    let canonical_bytes = zeroize::Zeroizing::new(canonical_bytes);
    let (network, account) = admitted(&wallet_network, &canonical_bytes)?;
    match keys::vault_account_quantum_safe_keys(&db_path, network, &account, Some(&account_uuid))? {
        Some((
            uuid,
            keys::VaultKeys::New | keys::VaultKeys::NewShielded | keys::VaultKeys::Same,
        )) => Ok(uuid),
        Some((_, keys::VaultKeys::Different)) => Err("vault_keys_differ".into()),
        None => Err("This account QR has no Quantum-Safe keys to add".into()),
    }
}

fn admitted(
    wallet_network: &str,
    canonical_bytes: &[u8],
) -> Result<(WalletNetwork, vault::AdmittedAccountExport), String> {
    let network = network(wallet_network)?;
    let account = vault::AccountExport::decode(canonical_bytes)
        .and_then(|account| account.admit(network))
        .map_err(|error| error.to_string())?;
    Ok((network, account))
}

/// Whether this Testnet Vault account needs another export with shielded keys.
pub fn vault_new_keys_missing(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<bool, String> {
    let network = super::sync::parse_network_and_migrate(&db_path, &network)?;
    crate::wallet::sync::key_switch::vault_new_keys_missing(&db_path, network, &account_uuid)
}

pub fn vault_account_identity_matches(
    db_path: String,
    wallet_network: String,
    account_uuid: String,
    account_index: u32,
    ufvk: String,
    seed_fingerprint: Vec<u8>,
) -> Result<bool, String> {
    keys::vault_account_identity_matches(
        &db_path,
        network(&wallet_network)?,
        &account_uuid,
        account_index,
        &ufvk,
        &seed_fingerprint,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame() -> Vec<u8> {
        let bytes =
            include_bytes!("../wallet/vault/fixtures/sapling-viewing-account/testnet-account.pb");
        vizor_vault_protocol::QrFrameEncoder::from_encoded_message(
            vizor_vault_protocol::MessageKind::Account,
            bytes,
            1536,
        )
        .unwrap()
        .next_frame()
        .unwrap()
        .to_vec()
    }

    #[test]
    fn unknown_account_kind_is_an_update_notice_not_a_viewing_key_error() {
        let frame = vec![8, 1, 16, 127];
        let now = Instant::now();
        let mut sessions = AccountScanSessions::default();
        let owner = sessions.open(WalletNetwork::Test, now).unwrap();
        let result = account_scan_result(sessions.receive(owner, &frame, now));
        assert_eq!(result.status, "update_required");
        assert!(result.account.is_none());
        assert_eq!(
            sessions.receive(owner, &frame, now),
            Err(vault::Error::Closed)
        );
    }

    #[test]
    fn invalid_checksum_retires_the_scan() {
        let mut frame = frame();
        frame.push(0);
        let now = Instant::now();
        let mut sessions = AccountScanSessions::default();
        let owner = sessions.open(WalletNetwork::Test, now).unwrap();
        let result = account_scan_result(sessions.receive(owner, &frame, now));
        assert_eq!(result.status, "invalid_qr");
        assert!(result.account.is_none());
        assert_eq!(
            sessions.receive(owner, &frame, now),
            Err(vault::Error::Closed)
        );
    }

    #[test]
    fn scan_causes_preserve_native_network_type_and_canonical_checks() {
        for (network, frame, expected) in [
            (WalletNetwork::Main, frame(), "wrong_network"),
            (WalletNetwork::Test, vec![0xff], "wrong_qr"),
            (WalletNetwork::Test, vec![8, 1, 16, 1], "invalid_qr"),
        ] {
            let now = Instant::now();
            let mut sessions = AccountScanSessions::default();
            let owner = sessions.open(network, now).unwrap();
            let result = account_scan_result(sessions.receive(owner, &frame, now));
            assert_eq!(result.status, expected);
            assert!(result.account.is_none());
            assert_eq!((result.unique_parts, result.source_parts), (0, 0));
            assert_eq!(
                sessions.receive(owner, &frame, now),
                Err(vault::Error::Closed)
            );
        }
    }

    #[test]
    fn tag_25_round_trips_through_scan_and_validation() {
        use vizor_vault_protocol::{Message, QrFrameEncoder};

        let export = vault::synthetic_signer().account_export().unwrap();
        assert!(export.shielded_pq_keys.is_some());
        let message = Message::AccountExport(export);
        let bytes = message.encode_zeroizing().unwrap();
        let frame = QrFrameEncoder::for_account(&message)
            .unwrap()
            .next_frame()
            .unwrap();
        let now = Instant::now();
        let mut sessions = AccountScanSessions::default();
        let owner = sessions.open(WalletNetwork::Test, now).unwrap();
        let result = account_scan_result(sessions.receive(owner, &frame, now));
        assert_eq!(result.status, "complete");
        let scanned = result.account.unwrap();
        assert!(scanned.has_shielded_keys);
        assert!(scanned.canonical_bytes == *bytes);
        let validated =
            validate_vault_account_export(scanned.canonical_bytes, "test".into()).unwrap();
        assert!(validated.has_shielded_keys);
        assert!(validated.canonical_bytes == *bytes);
    }

    #[test]
    fn admitted_account_and_exact_bytes_are_unchanged() {
        let now = Instant::now();
        let mut sessions = AccountScanSessions::default();
        let owner = sessions.open(WalletNetwork::Test, now).unwrap();
        let result = account_scan_result(sessions.receive(owner, &frame(), now));
        assert_eq!(result.status, "complete");
        assert_eq!(
            result.account.unwrap().canonical_bytes,
            include_bytes!("../wallet/vault/fixtures/sapling-viewing-account/testnet-account.pb")
        );
    }
}
