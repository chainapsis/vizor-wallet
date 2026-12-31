use std::{
    collections::HashSet,
    path::Path,
    sync::{Mutex, OnceLock},
};

use bip0039::{Count, English, Language, Mnemonic};
use rusqlite::{named_params, OptionalExtension};
use secrecy::{ExposeSecret, SecretVec};
use transparent::keys::{IncomingViewingKey as _, NonHardenedChildIndex};
use zcash_client_backend::data_api::{
    chain::ChainState, Account as _, AccountBirthday, AccountPurpose, AccountSource, WalletRead,
    WalletWrite, Zip32Derivation,
};
use zcash_client_backend::pq_shielded::SpendingKeys;
use zcash_client_sqlite::{error::SqliteClientError, wallet::init::init_wallet_db, AccountUuid};
use zcash_keys::{
    address::UnifiedAddress,
    encoding::encode_transparent_address,
    keys::{UnifiedFullViewingKey, UnifiedSpendingKey},
};
use zcash_primitives::block::BlockHash;
use zcash_protocol::consensus::{BlockHeight, NetworkConstants, NetworkUpgrade, Parameters};
use zeroize::Zeroizing;
use zip32::fingerprint::SeedFingerprint;

use crate::wallet::{
    addresses,
    db::{
        ensure_mined_transaction_history, open_readonly_conn_with_timeout,
        open_wallet_db_for_read_with_timeout, open_wallet_db_readonly_with_timeout,
        open_wallet_db_with_timeout, open_wallet_raw_conn_with_timeout, with_wallet_db_write_lock,
        WalletDatabase, ACCOUNT_MUTATION_DB_BUSY_TIMEOUT, READ_DB_BUSY_TIMEOUT,
        WALLET_DB_BUSY_TIMEOUT,
    },
    network::WalletNetwork,
    signer_capability::{self, SignerCapability},
    sync::key_switch,
};

#[cfg(feature = "bonsai-regtest")]
mod bonsai;
#[cfg(feature = "bonsai-regtest")]
pub(crate) use bonsai::{
    add_vault_keys, cached_bonsai_receive_address, compare_vault_keys, has_waiting_vault_key,
    receive_bonsai_address,
};

pub(crate) const DUPLICATE_SOFTWARE_ACCOUNT_MESSAGE: &str =
    "This account is already in your wallet.";
const DUPLICATE_KEYSTONE_ACCOUNT_MESSAGE: &str = "This Keystone account is already in your wallet.";
const DUPLICATE_LEDGER_ACCOUNT_MESSAGE: &str = "This Ledger account is already in your wallet.";
const DUPLICATE_VAULT_ACCOUNT_MESSAGE: &str = "This account is already in Vizor.";
const EXISTING_ACCOUNT_CHECK_FAILED_MESSAGE: &str = "Existing account could not be checked";
pub(crate) const KEY_SOURCE_KEYSTONE: &str = "vizor.hardware.keystone.v1";
pub(crate) const KEY_SOURCE_LEDGER: &str = "vizor.hardware.ledger.v1";
pub(crate) const KEY_SOURCE_VAULT: &str = "vizor.hardware.vault.v1";
const MIN_MNEMONIC_WORD_COUNT: usize = 12;
const MAX_MNEMONIC_WORD_COUNT: usize = 24;
const MNEMONIC_WORD_COUNT_STEP: usize = 3;
const TRANSPARENT_EXTERNAL_KEY_SCOPE: i64 = 0;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ExternalTransparentAddress {
    pub child_index: u32,
    pub address: String,
    pub has_received: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HardwareSignerKind {
    Keystone,
    Ledger,
    Vault,
    Unavailable,
}

impl HardwareSignerKind {
    pub fn parse(value: &str) -> Result<Self, String> {
        match value.trim().to_ascii_lowercase().as_str() {
            "keystone" => Ok(Self::Keystone),
            "ledger" => Ok(Self::Ledger),
            _ => Err(format!("Unsupported hardware signer kind: {value}")),
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Keystone => "keystone",
            Self::Ledger => "ledger",
            Self::Vault => "vault",
            Self::Unavailable => "unavailable",
        }
    }

    fn legacy_key_source(self) -> Result<&'static str, String> {
        match self {
            Self::Keystone => Ok(KEY_SOURCE_KEYSTONE),
            Self::Ledger => Ok(KEY_SOURCE_LEDGER),
            Self::Vault | Self::Unavailable => {
                Err("This signer requires a dedicated account import".to_string())
            }
        }
    }
}

pub(crate) fn hardware_signer_kind(source: &AccountSource) -> Option<HardwareSignerKind> {
    HardwareSignerKind::from_key_source(source.key_source())
}

impl HardwareSignerKind {
    pub(crate) fn from_key_source(source: Option<&str>) -> Option<Self> {
        match source {
            Some(KEY_SOURCE_KEYSTONE) => Some(Self::Keystone),
            Some(KEY_SOURCE_LEDGER) => Some(Self::Ledger),
            Some(KEY_SOURCE_VAULT) => Some(Self::Vault),
            Some(_) => Some(Self::Unavailable),
            None => None,
        }
    }
}

fn map_account_import_error(
    error: SqliteClientError,
    duplicate_message: &str,
    fallback_prefix: &str,
) -> String {
    match error {
        SqliteClientError::AccountCollision(_) => duplicate_message.to_string(),
        other => format!("{fallback_prefix}: {other}"),
    }
}

fn open_wallet_db_for_init(
    db_path: &str,
    network: WalletNetwork,
) -> Result<WalletDatabase, String> {
    open_wallet_db_with_timeout(db_path, network, WALLET_DB_BUSY_TIMEOUT)
}

fn open_wallet_db_for_mutation(
    db_path: &str,
    network: WalletNetwork,
) -> Result<WalletDatabase, String> {
    open_wallet_db_with_timeout(db_path, network, ACCOUNT_MUTATION_DB_BUSY_TIMEOUT)
}

fn open_wallet_db_for_read(
    db_path: &str,
    network: WalletNetwork,
) -> Result<WalletDatabase, String> {
    open_wallet_db_for_read_with_timeout(db_path, network, READ_DB_BUSY_TIMEOUT)
}

/// Generate a new 24-word BIP-39 mnemonic phrase.
pub fn generate_mnemonic() -> String {
    let mnemonic = Mnemonic::<English>::generate(Count::Words24);
    mnemonic.phrase().to_string()
}

/// Recover the original English BIP-39 entropy, validating word count and checksum.
/// This is secret material, not the derived wallet seed. Errors omit input data.
pub fn mnemonic_to_entropy(phrase: &str) -> Result<Vec<u8>, String> {
    if phrase.len() > 512 {
        return Err("Invalid gift recovery phrase".to_string());
    }
    let invalid = || "Invalid gift recovery phrase".to_string();
    let mnemonic = Mnemonic::<English>::from_phrase(phrase).map_err(|_| invalid())?;
    let canonical = Mnemonic::<English>::from_entropy(mnemonic.entropy()).map_err(|_| invalid())?;
    // Legacy parsing can accept different whitespace. Compact sharing must not
    // change the mnemonic string used by retained claim-cache identities.
    if canonical.phrase() != phrase {
        return Err(invalid());
    }
    Ok(mnemonic.entropy().to_vec())
}

/// Reconstruct an English BIP-39 phrase from 16, 20, 24, 28, or 32 entropy bytes.
/// Call the normal mnemonic-to-seed path afterwards to derive wallet keys.
pub fn mnemonic_from_entropy(entropy: &[u8]) -> Result<String, String> {
    if !matches!(entropy.len(), 16 | 20 | 24 | 28 | 32) {
        return Err("Invalid gift entropy length".to_string());
    }
    Mnemonic::<English>::from_entropy(entropy)
        .map(|mnemonic| mnemonic.phrase().to_string())
        .map_err(|_| "Invalid gift entropy".to_string())
}

/// Return the BIP-39 English word list used for mnemonic validation.
pub fn mnemonic_word_list() -> Vec<String> {
    English::WORD_LIST
        .iter()
        .map(|word| (*word).to_string())
        .collect()
}

fn is_supported_mnemonic_word_count(count: usize) -> bool {
    (MIN_MNEMONIC_WORD_COUNT..=MAX_MNEMONIC_WORD_COUNT).contains(&count)
        && count.is_multiple_of(MNEMONIC_WORD_COUNT_STEP)
}

/// Convert a mnemonic phrase and optional BIP39 passphrase to a 64-byte seed.
/// The seed is zeroized from memory when the SecretVec is dropped.
pub fn mnemonic_to_seed_with_passphrase(
    phrase: &str,
    bip39_passphrase: &str,
) -> Result<SecretVec<u8>, String> {
    let word_count = phrase.split_whitespace().count();
    if !is_supported_mnemonic_word_count(word_count) {
        return Err(
            "Invalid mnemonic word count: expected 12, 15, 18, 21, or 24 words".to_string(),
        );
    }

    // bip0039's `UnknownWord` carries the typed word, and this error is logged
    // by its Dart callers (e.g. `createAccountFromMnemonic: ERROR: $e`).
    let mnemonic = Mnemonic::<English>::from_phrase(phrase).map_err(|e| match e {
        bip0039::Error::UnknownWord(_) => "Invalid mnemonic: unknown word".to_string(),
        other => format!("Invalid mnemonic: {other}"),
    })?;
    let seed = Zeroizing::new(mnemonic.to_seed(bip39_passphrase));
    drop(mnemonic);
    let secret_seed = SecretVec::new(seed.to_vec());
    drop(seed);
    Ok(secret_seed)
}

/// Convert a mnemonic without a BIP39 passphrase.
pub fn mnemonic_to_seed(phrase: &str) -> Result<SecretVec<u8>, String> {
    mnemonic_to_seed_with_passphrase(phrase, "")
}

/// Convert UTF-8 mnemonic bytes to a 64-byte seed wrapped in SecretVec.
/// The caller remains responsible for zeroizing the input bytes.
pub fn mnemonic_bytes_to_seed(phrase: &[u8]) -> Result<SecretVec<u8>, String> {
    let phrase = std::str::from_utf8(phrase).map_err(|_| "Mnemonic must be valid UTF-8")?;
    let envelope = phrase.trim_start();
    if envelope.starts_with('{') {
        #[derive(serde::Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct StoredSoftwareWalletSecret {
            version: u8,
            mnemonic: Zeroizing<String>,
            bip39_passphrase: Zeroizing<String>,
        }

        let secret = serde_json::from_str::<StoredSoftwareWalletSecret>(envelope)
            .map_err(|_| "Stored software wallet secret is malformed".to_string())?;
        if secret.version != 1 {
            return Err(format!(
                "Unsupported software wallet secret version: {}",
                secret.version
            ));
        }
        return mnemonic_to_seed_with_passphrase(&secret.mnemonic, &secret.bip39_passphrase);
    }
    mnemonic_to_seed(phrase)
}

/// Parse network string to wallet network enum.
pub fn parse_network(network: &str) -> Result<WalletNetwork, String> {
    WalletNetwork::from_str(network).ok_or_else(|| format!("Unknown network: {network}"))
}

/// Common 7 changes PQ receiver encoding and fixes the recovery window at ten.
/// The prototype used the same SDK migration UUID for incompatible tables.
/// Preserve that database and require an explicit re-import into a fresh regtest wallet.
fn reject_legacy_bonsai_schema(path: &str) -> Result<(), String> {
    if !Path::new(path).exists() {
        return Ok(());
    }
    let conn = open_readonly_conn_with_timeout(path, Some(READ_DB_BUSY_TIMEOUT))?;
    let legacy: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='bonsai_keys')",
            [],
            |r| r.get(0),
        )
        .map_err(|e| e.to_string())?;
    if legacy {
        return Err("This wallet uses the earlier Bonsai regtest format. Preserve its database and seed, then import into a separate wallet on the matching new regtest chain. No wallet data was deleted.".into());
    }
    Ok(())
}

/// Initialize the wallet database schema. Idempotent — safe to call multiple times.
/// Called without seed to avoid SeedNotRelevant errors when only Imported accounts exist.
pub fn ensure_db_initialized(db_path: &str, network: WalletNetwork) -> Result<(), String> {
    with_wallet_db_write_lock("keys.ensure_db_initialized", || {
        reject_legacy_bonsai_schema(db_path)?;
        let mut db = open_wallet_db_for_init(db_path, network)?;
        init_wallet_db(&mut db, None).map_err(|e| format!("Failed to init wallet DB: {e}"))?;
        crate::wallet::shielded_history::initialize(&open_wallet_raw_conn_with_timeout(
            db_path,
            ACCOUNT_MUTATION_DB_BUSY_TIMEOUT,
        )?)
        .map_err(|e| format!("Initialize shielded history recovery: {e}"))?;
        ensure_mined_transaction_history(&open_wallet_raw_conn_with_timeout(
            db_path,
            ACCOUNT_MUTATION_DB_BUSY_TIMEOUT,
        )?)?;
        Ok(())
    })
}

/// Ensure the wallet DB schema is initialized and migrated once per process.
///
/// This intentionally runs without a seed. Most migrations, including the
/// current zcash_client_sqlite 0.20.x migrations, do not require one; passing an
/// arbitrary seed would be incorrect for Imported-only and multi-seed wallets.
pub fn ensure_db_migrated_once(db_path: &str, network: WalletNetwork) -> Result<(), String> {
    static MIGRATED_DBS: OnceLock<Mutex<HashSet<(String, WalletNetwork)>>> = OnceLock::new();

    let key = (db_path.to_string(), network);
    let migrated_dbs = MIGRATED_DBS.get_or_init(|| Mutex::new(HashSet::new()));
    let mut migrated = match migrated_dbs.lock() {
        Ok(guard) => guard,
        Err(poisoned) => {
            log::error!("wallet DB migration gate poisoned; continuing");
            poisoned.into_inner()
        }
    };

    if migrated.contains(&key) {
        return Ok(());
    }

    log::info!("wallet DB migration gate: ensuring schema for {db_path}");
    ensure_db_initialized(db_path, network)?;
    crate::wallet::sync::proposal_locks::recover_before_balance(db_path, network)?;
    crate::wallet::ledger::recover_shield_reservations(db_path, network)?;
    migrated.insert(key);
    Ok(())
}

/// Initialize DB with seed for the first account (creates a Derived account).
/// The seed is needed so that seed-requiring migrations can run in the future.
fn ensure_db_initialized_with_seed(
    db_path: &str,
    network: WalletNetwork,
    seed: &SecretVec<u8>,
) -> Result<(), String> {
    with_wallet_db_write_lock("keys.ensure_db_initialized_with_seed", || {
        reject_legacy_bonsai_schema(db_path)?;
        let mut db = open_wallet_db_for_init(db_path, network)?;
        init_wallet_db(&mut db, Some(SecretVec::new(seed.expose_secret().to_vec())))
            .map_err(|e| format!("Failed to init wallet DB: {e}"))?;
        crate::wallet::shielded_history::initialize(&open_wallet_raw_conn_with_timeout(
            db_path,
            ACCOUNT_MUTATION_DB_BUSY_TIMEOUT,
        )?)
        .map_err(|e| format!("Initialize shielded history recovery: {e}"))?;
        ensure_mined_transaction_history(&open_wallet_raw_conn_with_timeout(
            db_path,
            ACCOUNT_MUTATION_DB_BUSY_TIMEOUT,
        )?)?;
        Ok(())
    })
}

fn make_birthday(
    network: WalletNetwork,
    birthday_height: Option<u64>,
) -> Result<AccountBirthday, String> {
    let height = match birthday_height {
        Some(h) => {
            let height = u32::try_from(h)
                .ok()
                .filter(|height| *height > 0)
                .ok_or_else(|| {
                    format!(
                        "Invalid birthday height: expected 1..={}, got {h}",
                        u32::MAX
                    )
                })?;
            BlockHeight::from_u32(height)
        }
        None => network
            .activation_height(NetworkUpgrade::Sapling)
            .expect("Sapling activation height must be known"),
    };
    let chain_state = ChainState::empty(height - 1, BlockHash([0u8; 32]));
    Ok(AccountBirthday::from_parts(chain_state, None))
}

fn zip32_account_id(account_index: u32) -> Result<zip32::AccountId, String> {
    zip32::AccountId::try_from(account_index)
        .map_err(|_| format!("Invalid ZIP32 account index: {account_index}"))
}

pub(crate) fn unified_spending_key_for_account(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<UnifiedSpendingKey, String> {
    let account_id = zip32_account_id(account_index)?;
    UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), account_id)
        .map_err(|e| format!("USK derivation failed for account {account_index}: {e:?}"))
}

fn software_account_ufvk(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<UnifiedFullViewingKey, String> {
    Ok(
        unified_spending_key_for_account(network, seed, account_index)?
            .to_unified_full_viewing_key(),
    )
}

/// Derive a standalone Orchard-only Gift Card address without importing an account.
/// This can use a different diversifier index from the account receive address.
pub fn derive_gift_address(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<String, String> {
    let ufvk = software_account_ufvk(network, seed, account_index)?;
    let (ua, _di) = ufvk
        .default_address(addresses::receive_address_request())
        .map_err(|e| format!("Failed to derive address: {e}"))?;
    Ok(ua.encode(&network))
}

/// The address under the new keys of a Gift Card made from NU9 on. A wallet doesn't look for funds
/// at it in earlier blocks.
pub(crate) fn derive_new_gift_address(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
) -> Result<String, String> {
    let address = new_viewing_key(network, seed)?.address_at(0u32, zip32::Scope::External);
    UnifiedAddress::from_receivers(Some(address), None, None, None, None)
        .map(|address| address.encode(&network))
        .ok_or_else(|| "Failed to encode the Gift Card address".into())
}

/// The viewing key of the new keys of a Gift Card's `seed`.
fn new_viewing_key(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
) -> Result<orchard::keys::FullViewingKey, String> {
    SpendingKeys::from_seed(&network, seed.expose_secret(), zip32::AccountId::ZERO)
        .and_then(|keys| keys.payment_viewing_key())
        .ok_or_else(|| "Failed to derive the Gift Card's new keys".into())
}

/// The addresses under the old keys of a Gift Card's `seed`, its default one first. That one
/// names a received card, whichever keys its funds are at.
pub(crate) fn gift_address_variants(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
) -> Result<Vec<String>, String> {
    let ufvk = software_account_ufvk(network, seed, 0)?;
    addresses::gift_address_variants(&ufvk, network)
}

/// Validate a Gift Card identity against its current or historical default address, or the one
/// under its new keys, which takes longer to derive.
pub(crate) fn validate_gift_address(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    address: &str,
) -> Result<(), String> {
    let ufvk = software_account_ufvk(network, seed, 0)?;
    let old = addresses::validate_gift_address(&ufvk, network, address);
    if old.is_err()
        && network.activation_height(NetworkUpgrade::Nu9).is_some()
        && derive_new_gift_address(network, seed)? == address
    {
        return Ok(());
    }
    old
}

#[cfg(test)]
pub(crate) fn derive_legacy_software_address(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<String, String> {
    let ufvk = software_account_ufvk(network, seed, account_index)?;
    Ok(addresses::legacy_default_address(&ufvk)?.encode(&network))
}

#[cfg(test)]
pub(crate) fn derive_legacy_software_orchard_projection(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<String, String> {
    let ufvk = software_account_ufvk(network, seed, account_index)?;
    addresses::orchard_projection(&addresses::legacy_default_address(&ufvk)?, network)
}

/// Return the transparent receiver at `m/44'/coin_type'/account'/0/0`.
pub fn software_account_first_external_transparent_address(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<String, String> {
    let taddr = software_account_first_external_transparent_receiver(network, seed, account_index)?;
    Ok(encode_transparent_address(
        &network.b58_pubkey_address_prefix(),
        &network.b58_script_address_prefix(),
        &taddr,
    ))
}

/// The transparent receiver at `m/44'/coin_type'/account'/0/0`, unencoded.
pub(crate) fn software_account_first_external_transparent_receiver(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<transparent::address::TransparentAddress, String> {
    let ufvk = software_account_ufvk(network, seed, account_index)?;
    let transparent_key = ufvk
        .p2pkh()
        .ok_or("Software account does not have a transparent key")?;
    let external_ivk = transparent_key
        .derive_external_ivk()
        .map_err(|e| format!("Failed to derive transparent external IVK: {e}"))?;
    external_ivk
        .derive_address(NonHardenedChildIndex::ZERO)
        .map_err(|e| format!("Failed to derive transparent address index 0: {e}"))
}

/// Return the standard transparent receivers for `account'` across the first
/// external and internal BIP44 address indexes.
pub fn software_account_transparent_addresses(
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
    address_count_per_scope: u32,
) -> Result<Vec<String>, String> {
    let ufvk = software_account_ufvk(network, seed, account_index)?;
    let transparent_key = ufvk
        .p2pkh()
        .ok_or("Software account does not have a transparent key")?;
    let external_ivk = transparent_key
        .derive_external_ivk()
        .map_err(|e| format!("Failed to derive transparent external IVK: {e}"))?;
    let internal_ivk = transparent_key
        .derive_internal_ivk()
        .map_err(|e| format!("Failed to derive transparent internal IVK: {e}"))?;

    let mut addresses = Vec::with_capacity(address_count_per_scope as usize * 2);
    for i in 0..address_count_per_scope {
        let child_index = NonHardenedChildIndex::from_index(i)
            .ok_or_else(|| format!("Invalid transparent address index: {i}"))?;
        let external_taddr = external_ivk
            .derive_address(child_index)
            .map_err(|e| format!("Failed to derive transparent external address {i}: {e}"))?;
        addresses.push(encode_transparent_address(
            &network.b58_pubkey_address_prefix(),
            &network.b58_script_address_prefix(),
            &external_taddr,
        ));

        let internal_taddr = internal_ivk
            .derive_address(child_index)
            .map_err(|e| format!("Failed to derive transparent internal address {i}: {e}"))?;
        addresses.push(encode_transparent_address(
            &network.b58_pubkey_address_prefix(),
            &network.b58_script_address_prefix(),
            &internal_taddr,
        ));
    }

    Ok(addresses)
}

fn import_ufvk_account(
    db_path: &str,
    network: WalletNetwork,
    name: &str,
    seed: &SecretVec<u8>,
    birthday_height: Option<u64>,
    account_index: u32,
) -> Result<(String, String), String> {
    let birthday = make_birthday(network, birthday_height)?;
    let seed_fp = SeedFingerprint::from_seed(seed.expose_secret())
        .ok_or("Invalid seed length for fingerprint")?;
    let account_id = zip32_account_id(account_index)?;
    let usk = unified_spending_key_for_account(network, seed, account_index)?;
    let ufvk = usk.to_unified_full_viewing_key();
    let derivation = Zip32Derivation::new(seed_fp, account_id);
    let purpose = AccountPurpose::Spending {
        derivation: Some(derivation),
    };

    let address = addresses::default_receive_address(&ufvk, network)?;

    let account_id = with_wallet_db_write_lock("keys.import_ufvk_account", || {
        addresses::ensure_receive_table(db_path)?;
        let mut db = open_wallet_db_for_mutation(db_path, network)?;
        db.transactionally_with_extension(|db, ext| {
            let account = db.import_account_ufvk(name, &ufvk, &birthday, purpose, None)?;
            // Restoring a wallet finds what it had moved to its new keys.
            db.store_switched_key_of_seed(account.id(), seed)?;
            addresses::record_current_receive(ext, account.id(), &address)?;
            Ok::<_, SqliteClientError>(account.id())
        })
        .map_err(|e| {
            map_account_import_error(
                e,
                DUPLICATE_SOFTWARE_ACCOUNT_MESSAGE,
                "Failed to import account",
            )
        })
    })?;

    let uuid = account_id.expose_uuid().to_string();
    Ok((uuid, address))
}

/// Idempotent, seed-free registration for the isolated Gift Card observer DB.
/// The caller serializes all observer DB operations, including scans.
pub(crate) fn register_gift_card_observer(
    db_path: &str,
    network: WalletNetwork,
    mnemonic: &[u8],
    expected_address: &str,
    birthday_height: u64,
) -> Result<String, String> {
    if birthday_height == 0 || birthday_height > u32::MAX as u64 {
        return Err("Invalid Gift Card birthday".into());
    }
    let seed = mnemonic_bytes_to_seed(mnemonic)?;
    let ufvk = software_account_ufvk(network, &seed, 0)?;
    validate_gift_address(network, &seed, expected_address)?;
    // A claim from NU9 on leaves a rest at the new keys, whichever keys the card was made with.
    let new_key = network
        .activation_height(NetworkUpgrade::Nu9)
        .map(|_| new_viewing_key(network, &seed))
        .transpose()?;
    drop(seed);
    ensure_db_migrated_once(db_path, network)?;
    let mut db = open_wallet_db_for_mutation(db_path, network)?;
    let account =
        if let Some(account) = db.get_account_for_ufvk(&ufvk).map_err(|e| e.to_string())? {
            if !matches!(account.purpose(), AccountPurpose::ViewOnly) {
                return Err("Gift Card observer must be view-only".into());
            }
            account.id()
        } else {
            db.import_account_ufvk(
                "Gift Card observer",
                &ufvk,
                &make_birthday(network, Some(birthday_height))?,
                AccountPurpose::ViewOnly,
                None,
            )
            .map_err(|e| e.to_string())?
            .id()
        };
    // A retry stores it if this fails.
    if let Some(key) = new_key {
        db.set_switched_ironwood_key(account, &key)
            .map_err(|e| format!("Store the Gift Card's new viewing key: {e}"))?;
    }
    Ok(account.expose_uuid().to_string())
}

/// Add an additional account (from a different seed) to the wallet database.
/// Uses import_account_ufvk with AccountPurpose::Spending so that accounts from
/// different seeds can coexist in the same DB (create_account enforces single-seed).
/// The first account should be created via init_db_and_create_account (Derived).
pub fn add_account(
    db_path: &str,
    network: WalletNetwork,
    name: &str,
    seed: &SecretVec<u8>,
    birthday_height: Option<u64>,
) -> Result<(String, String), String> {
    add_account_at_index(db_path, network, name, seed, birthday_height, 0)
}

/// Add a software account for a specific ZIP32 account index as an imported UFVK.
pub fn add_account_at_index(
    db_path: &str,
    network: WalletNetwork,
    name: &str,
    seed: &SecretVec<u8>,
    birthday_height: Option<u64>,
    account_index: u32,
) -> Result<(String, String), String> {
    import_ufvk_account(db_path, network, name, seed, birthday_height, account_index)
}

// Onboarding imports one account at a time. A new approval replaces an abandoned
// one, and a failed database transaction leaves the same approval available for retry.
#[cfg(feature = "bonsai-hardware")]
static PENDING_RECEIVE_KEY: Mutex<Option<(String, HardwareReceiveKey)>> = Mutex::new(None);

#[cfg(feature = "bonsai-hardware")]
pub(crate) fn stage_receive_key(key: HardwareReceiveKey) -> Result<String, String> {
    let handle = hex::encode(rand::random::<[u8; 32]>());
    let mut pending = PENDING_RECEIVE_KEY
        .lock()
        .map_err(|_| "Ledger import unavailable")?;
    *pending = Some((handle.clone(), key));
    Ok(handle)
}

pub(crate) fn with_receive_key<T>(
    handle: Option<&str>,
    import: impl FnOnce(Option<&HardwareReceiveKey>) -> Result<T, String>,
) -> Result<T, String> {
    let Some(_handle) = handle else {
        return import(None);
    };
    #[cfg(feature = "bonsai-hardware")]
    {
        let mut pending = PENDING_RECEIVE_KEY
            .lock()
            .map_err(|_| "Ledger import unavailable")?;
        let (_, key) = pending
            .as_ref()
            .filter(|(id, _)| id == _handle)
            .ok_or("Ledger approval expired. Reconnect the Ledger and approve the import again.")?;
        let result = import(Some(key))?;
        *pending = None;
        Ok(result)
    }
    #[cfg(not(feature = "bonsai-hardware"))]
    Err("Ledger PQ transparent support is disabled".into())
}

/// Keep device-specific public material in Rust until the account transaction commits.
pub(crate) struct HardwareReceiveKey {
    #[cfg(feature = "bonsai-hardware")]
    pub(crate) ufvk: String,
    #[cfg(feature = "bonsai-hardware")]
    pub(crate) material: PreparedReceiveKey,
}

#[cfg(feature = "bonsai-hardware")]
pub(crate) enum PreparedReceiveKey {
    Ledger(crate::wallet::ledger::bonsai::LedgerBonsaiKey),
}

#[cfg(feature = "bonsai-hardware")]
impl HardwareReceiveKey {
    fn prepare_import(
        &self,
        path: &str,
        network: WalletNetwork,
        kind: HardwareSignerKind,
        ufvk: &str,
        account_index: u32,
    ) -> Result<zcash_client_backend::pq_transparent::PqTransparentReceiver, String> {
        if self.ufvk != ufvk || crate::wallet::network::bonsai_activation(network).is_none() {
            return Err("Prepared receive key does not match this account".into());
        }
        match &self.material {
            PreparedReceiveKey::Ledger(key) => {
                if kind != HardwareSignerKind::Ledger
                    || key.account != account_index
                    || key.index != 0
                {
                    return Err("Prepared receive key does not match this Ledger account".into());
                }
                let receiver = crate::wallet::sync::bonsai::ledger::receiver(network, key)?;
                crate::wallet::sync::bonsai::ledger::ensure_import_table(path)?;
                bonsai::ensure_receive_table(&open_wallet_raw_conn_with_timeout(
                    path,
                    READ_DB_BUSY_TIMEOUT,
                )?)?;
                Ok(receiver)
            }
        }
    }

    fn store(
        &self,
        ext: &zcash_client_sqlite::ExtensionTransaction<'_>,
        id: AccountUuid,
    ) -> rusqlite::Result<()> {
        match &self.material {
            PreparedReceiveKey::Ledger(key) => {
                crate::wallet::sync::bonsai::ledger::store_import_key(ext, id, key)
            }
        }
    }
}

/// Import a hardware wallet account using a UFVK string (no seed/mnemonic needed).
/// The UFVK is obtained from the hardware device. Seed fingerprint and zip32 index
/// are provided by the device for Zip32Derivation metadata.
///
/// Hardware accounts may be the first account in the wallet. If no `Derived`
/// account exists yet, this can leave the wallet DB containing only `Imported`
/// accounts. Callers accept the future seed-requiring migration recovery
/// tradeoff for Keystone-first onboarding.
pub fn import_hardware_account(
    db_path: &str,
    network: WalletNetwork,
    name: &str,
    ufvk_string: &str,
    seed_fingerprint_bytes: &[u8],
    zip32_index: u32,
    birthday_height: Option<u64>,
    hardware_signer_kind: HardwareSignerKind,
) -> Result<(String, String), String> {
    import_hardware_account_with_key(
        db_path,
        network,
        name,
        ufvk_string,
        seed_fingerprint_bytes,
        zip32_index,
        birthday_height,
        hardware_signer_kind,
        None,
        None,
    )
}

pub(crate) fn import_hardware_account_with_key(
    db_path: &str,
    network: WalletNetwork,
    name: &str,
    ufvk_string: &str,
    seed_fingerprint_bytes: &[u8],
    zip32_index: u32,
    birthday_height: Option<u64>,
    hardware_signer_kind: HardwareSignerKind,
    hardware_receive_key: Option<&HardwareReceiveKey>,
    new_keys: Option<&[u8]>,
) -> Result<(String, String), String> {
    let key_source = hardware_signer_kind.legacy_key_source()?;
    import_external_account(
        db_path,
        network,
        name,
        ufvk_string,
        seed_fingerprint_bytes,
        zip32_index,
        birthday_height,
        key_source,
        match hardware_signer_kind {
            HardwareSignerKind::Keystone => DUPLICATE_KEYSTONE_ACCOUNT_MESSAGE,
            HardwareSignerKind::Ledger => DUPLICATE_LEDGER_ACCOUNT_MESSAGE,
            HardwareSignerKind::Vault | HardwareSignerKind::Unavailable => {
                unreachable!("legacy kind checked")
            }
        },
        None,
        None,
        hardware_receive_key,
        new_keys,
    )
}

pub fn import_vault_account(
    db_path: &str,
    network: WalletNetwork,
    name: &str,
    admitted: &crate::wallet::vault::AdmittedAccountExport,
    birthday_height: u64,
) -> Result<(String, String), String> {
    let account = admitted.account();
    // admit() validated the account; only tie it to this wallet's network.
    if account.network() != network {
        return Err(crate::wallet::vault::Error::UnsupportedNetwork.to_string());
    }
    if birthday_height == 0 || birthday_height > u32::MAX as u64 {
        return Err("Wallet birthday height must be between 1 and 4294967295".to_string());
    }
    // Preserve the user's confirmed UI height; only the stored scan start moves
    // earlier, through the same network-aware restore grid as other restores.
    let birthday_height = crate::wallet::tree_states::restore_birthday(network, birthday_height);
    let watch_ufvk = account
        .effective_watch_ufvk()
        .map_err(|error| error.to_string())?;
    import_external_account(
        db_path,
        network,
        name,
        &watch_ufvk,
        account.seed_fingerprint(),
        account.account_index(),
        Some(birthday_height),
        KEY_SOURCE_VAULT,
        DUPLICATE_VAULT_ACCOUNT_MESSAGE,
        vault_quantum_safe_keys(account, network).map(|keys| (account.commitment(), keys)),
        vault_shielded_viewing_keys(account, network)?,
        None,
        None,
    )
}

/// Where a Vizor Vault account's Quantum-Safe keys wait until discovery asks for
/// them. They come from the account QR, so they are kept as the Vault sent them.
pub(crate) const VAULT_KEYS_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS ext_vizor_bonsai_vault_keys(
    account_uuid BLOB NOT NULL, key_index INTEGER NOT NULL,
    public_key BLOB NOT NULL, account_commitment BLOB NOT NULL, PRIMARY KEY(account_uuid, key_index))";

fn vault_shielded_viewing_keys(
    account: &crate::wallet::vault::AccountExport,
    network: WalletNetwork,
) -> Result<Option<zcash_client_backend::pq_shielded::ViewingKeys>, String> {
    if network != WalletNetwork::Test || account.network() != WalletNetwork::Test {
        return Ok(None);
    }
    account.shielded_viewing_keys().map_err(|e| e.to_string())
}

/// Retain public keys at import, independently of when spending activates.
pub(crate) fn vault_quantum_safe_keys(
    account: &crate::wallet::vault::AccountExport,
    network: WalletNetwork,
) -> Option<&[[u8; 40]]> {
    let usable = cfg!(feature = "bonsai-regtest")
        && matches!(network, WalletNetwork::Main | WalletNetwork::Test)
        && account.network() == network;
    usable.then(|| account.pq_keys()).flatten()
}

fn import_external_account(
    db_path: &str,
    network: WalletNetwork,
    name: &str,
    ufvk_string: &str,
    seed_fingerprint_bytes: &[u8],
    zip32_index: u32,
    birthday_height: Option<u64>,
    key_source: &str,
    duplicate_message: &str,
    vault_pq_keys: Option<(&[u8; 32], &[[u8; 40]])>,
    shielded: Option<zcash_client_backend::pq_shielded::ViewingKeys>,
    hardware_receive_key: Option<&HardwareReceiveKey>,
    new_keys: Option<&[u8]>,
) -> Result<(String, String), String> {
    #[cfg(not(feature = "bonsai-hardware"))]
    if hardware_receive_key.is_some() {
        return Err("Ledger PQ transparent support is disabled".into());
    }
    let birthday = make_birthday(network, birthday_height)?;
    // Ensure DB is initialized (without seed — hardware wallet has no local seed)
    ensure_db_migrated_once(db_path, network)?;

    // Parse UFVK from string
    let ufvk = zcash_keys::keys::UnifiedFullViewingKey::decode(&network, ufvk_string)
        .map_err(|e| format!("Failed to parse UFVK: {e}"))?;

    let new_keys = new_keys.map(|shared| key_switch::connected_keys(network, &ufvk, shared));
    let new_keys = new_keys.transpose()?.flatten();

    // Build seed fingerprint from bytes
    let fp_bytes: [u8; 32] = seed_fingerprint_bytes
        .try_into()
        .map_err(|_| "Seed fingerprint must be 32 bytes")?;
    let seed_fp = SeedFingerprint::from_bytes(fp_bytes);
    let account_index =
        zip32::AccountId::try_from(zip32_index).map_err(|_| "Invalid zip32 account index")?;

    let derivation = Zip32Derivation::new(seed_fp, account_index);
    let purpose = AccountPurpose::Spending {
        derivation: Some(derivation),
    };

    let addr_str = addresses::default_receive_address(&ufvk, network)?;

    let account_id = with_wallet_db_write_lock("keys.import_hardware_account", || {
        addresses::ensure_receive_table(db_path)?;
        if vault_pq_keys.is_some() {
            // The import's own transaction cannot create tables.
            open_wallet_raw_conn_with_timeout(db_path, WALLET_DB_BUSY_TIMEOUT)?
                .execute_batch(VAULT_KEYS_SCHEMA)
                .map_err(|e| e.to_string())?;
        }
        #[cfg(feature = "bonsai-hardware")]
        let prepared = hardware_receive_key
            .map(|key| {
                key.prepare_import(
                    db_path,
                    network,
                    HardwareSignerKind::from_key_source(Some(key_source))
                        .ok_or("Missing hardware signer")?,
                    ufvk_string,
                    zip32_index,
                )
                .map(|receiver| (key, receiver))
            })
            .transpose()?;
        let mut db = open_wallet_db_for_mutation(db_path, network)?;

        db.transactionally_with_extension(|db, ext| {
            if key_source == KEY_SOURCE_VAULT {
                if let Some(existing) = db.get_account_for_ufvk(&ufvk)? {
                    // A new connection never upgrades or reclassifies another
                    // account or restores metadata from a discarded development connection.
                    return Err(SqliteClientError::AccountCollision(existing.id()));
                }
            }
            let account =
                db.import_account_ufvk(name, &ufvk, &birthday, purpose, Some(key_source))?;
            addresses::record_current_receive(ext, account.id(), &addr_str)?;
            // The keys commit with the account, so an account never arrives without them.
            if let Some((commitment, keys)) = vault_pq_keys {
                for (index, key) in keys.iter().enumerate() {
                    ext.execute(
                        "INSERT INTO ext_vizor_bonsai_vault_keys VALUES (?1,?2,?3,?4)",
                        rusqlite::params![
                            account.id().expose_uuid(),
                            index as u32,
                            key.as_slice(),
                            commitment.as_slice()
                        ],
                    )?;
                }
            }
            if let Some(keys) = new_keys.as_ref().or(shielded.as_ref()) {
                db.set_switched_viewing_keys(account.id(), keys)?;
            }
            #[cfg(feature = "bonsai-hardware")]
            if let Some((key, receiver)) = &prepared {
                key.store(ext, account.id())?;
                bonsai::record_import(ext, account.id(), network, receiver)?;
            }
            Ok::<_, SqliteClientError>(account.id())
        })
        .map_err(|e| {
            map_account_import_error(e, duplicate_message, "Failed to import hardware account")
        })
    })?;

    let uuid_str = account_id.expose_uuid().to_string();
    log::info!("Imported hardware account: uuid={}", uuid_str);
    Ok((uuid_str, addr_str))
}

/// Init DB + create the bootstrap software account as Derived.
/// This pins the DB seed fingerprint for seed-aware initialization, but the
/// account may later be deleted like any other non-final account.
/// Returns (account_uuid, unified_address).
pub fn init_db_and_create_account(
    db_path: &str,
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    birthday_height: Option<u64>,
    name: &str,
) -> Result<(String, String), String> {
    let birthday = make_birthday(network, birthday_height)?;
    let usk = unified_spending_key_for_account(network, seed, 0)?;

    ensure_db_initialized_with_seed(db_path, network, seed)?;

    let (account_id, address) = with_wallet_db_write_lock("keys.create_account", || {
        addresses::ensure_receive_table(db_path)?;
        let mut db = open_wallet_db_for_mutation(db_path, network)?;
        db.transactionally_with_extension(|db, ext| {
            let (id, _) = db.create_account(name, seed, &birthday, None)?;
            db.store_switched_key_of_seed(id, seed)?;
            let (ua, _) = usk
                .to_unified_full_viewing_key()
                .default_address(addresses::receive_address_request())
                .map_err(SqliteClientError::AddressGeneration)?;
            let address = ua.encode(&network);
            addresses::record_current_receive(ext, id, &address)?;
            Ok::<_, SqliteClientError>((id, address))
        })
        .map_err(|e| format!("Failed to create account: {e}"))
    })?;

    let uuid_str = account_id.expose_uuid().to_string();
    Ok((uuid_str, address))
}

/// Import a same-seed software account for a specific ZIP32 account index as a
/// derived account. This is used only after the first seed-anchor account has
/// initialized the wallet DB with the same seed.
pub fn import_derived_account_at_index(
    db_path: &str,
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    birthday_height: Option<u64>,
    name: &str,
    account_index: u32,
) -> Result<(String, String), String> {
    let birthday = make_birthday(network, birthday_height)?;
    let account_id = zip32_account_id(account_index)?;

    let usk = unified_spending_key_for_account(network, seed, account_index)?;
    let address = addresses::default_receive_address(&usk.to_unified_full_viewing_key(), network)?;

    let account = with_wallet_db_write_lock("keys.import_derived_account_at_index", || {
        addresses::ensure_receive_table(db_path)?;
        let mut db = open_wallet_db_for_mutation(db_path, network)?;
        db.transactionally_with_extension(|db, ext| {
            let (account, _) = db.import_account_hd(name, seed, account_id, &birthday, None)?;
            db.store_switched_key_of_seed(account.id(), seed)?;
            addresses::record_current_receive(ext, account.id(), &address)?;
            Ok::<_, SqliteClientError>(account)
        })
        .map_err(|e| format!("Failed to import derived account: {e}"))
    })?;

    let uuid = account.id().expose_uuid().to_string();
    Ok((uuid, address))
}

pub struct AccountInfo {
    pub uuid: String,
    pub name: String,
    pub birthday_height: u32,
    pub zip32_account_index: Option<u32>,
    pub is_seed_anchor: bool,
    pub is_hardware: bool,
    pub hardware_signer_kind: Option<HardwareSignerKind>,
}

pub struct AccountExportMetadata {
    pub zip32_account_index: Option<u32>,
    pub hardware_ufvk: Option<String>,
    pub seed_fingerprint: Option<Vec<u8>>,
}

/// Read-only duplicate preflight using the exact UFVK collision rule enforced
/// by import_external_account. This never changes a stored signer or grants authority.
pub(crate) fn existing_account_for_vault_import(
    db_path: &str,
    network: WalletNetwork,
    account: &crate::wallet::vault::AdmittedAccountExport,
) -> Result<Option<(String, Option<HardwareSignerKind>)>, String> {
    let ufvk = UnifiedFullViewingKey::decode(
        &network,
        account
            .account()
            .effective_watch_ufvk()
            .map_err(|_| "Vault account viewing key is unavailable")?
            .as_str(),
    )
    .map_err(|_| "Vault account viewing key is invalid")?;
    // Callers only run this check once the wallet has accounts, so a missing
    // file is an inconsistent state, not "no duplicate". Opening read-only
    // keeps the check fail-closed without creating a database at `db_path`.
    let db = open_wallet_db_readonly_with_timeout(db_path, network, READ_DB_BUSY_TIMEOUT).map_err(
        |error| {
            log::warn!("vault duplicate preflight: wallet DB could not be opened: {error}");
            EXISTING_ACCOUNT_CHECK_FAILED_MESSAGE.to_string()
        },
    )?;
    db.get_account_for_ufvk(&ufvk)
        .map(|existing| {
            existing.map(|value| {
                (
                    value.id().expose_uuid().to_string(),
                    hardware_signer_kind(value.source()),
                )
            })
        })
        .map_err(|error| {
            log::warn!("vault duplicate preflight: account lookup failed: {error}");
            EXISTING_ACCOUNT_CHECK_FAILED_MESSAGE.to_string()
        })
}

/// What an account QR's Quantum-Safe keys mean for an account the wallet has.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum VaultKeys {
    /// The account is missing some of them.
    New,
    /// Only the switched shielded profile is missing.
    NewShielded,
    /// The account already has every one.
    Same,
    /// The account has a different key at one of their indices. Stored keys are
    /// never replaced.
    Different,
}

/// Compare both optional key sets in one snapshot. Only a confirmed target
/// may fill gaps, and a conflict in either set prevents both writes.
pub(crate) fn vault_account_quantum_safe_keys(
    db_path: &str,
    network: WalletNetwork,
    account: &crate::wallet::vault::AdmittedAccountExport,
    target: Option<&str>,
) -> Result<Option<(String, VaultKeys)>, String> {
    let export = account.account();
    let transparent = vault_quantum_safe_keys(export, network);
    let shielded = vault_shielded_viewing_keys(export, network)?;
    if transparent.is_none() && shielded.is_none() {
        return Ok(None);
    }
    let Some((uuid, _)) = existing_account_for_vault_import(db_path, network, account)? else {
        return Ok(None);
    };
    if target.is_some_and(|target| target != uuid) {
        return Err("This account QR is for another Vizor Vault account".into());
    }
    let id = parse_account_uuid(&uuid)?;
    let check = |tx: &rusqlite::Transaction<'_>| -> Result<VaultKeys, String> {
        let stored = get_vault_signing_account_on(tx, network, &uuid)?
            .ok_or("This account is not a Vizor Vault account")?;
        if stored.export != *export
            || (shielded.is_some() && stored.export.seed_fingerprint() != export.seed_fingerprint())
        {
            return Err("This account QR is for another Vizor Vault account".into());
        }
        let mut db = zcash_client_sqlite::WalletDb::from_connection(
            zcash_client_sqlite::SqlTransaction::new(tx),
            network,
            zcash_client_sqlite::util::SystemClock,
            voting_crypto_deps::rand::rngs::OsRng,
        );
        let mut outcome = VaultKeys::Same;
        if let Some(keys) = &shielded {
            let switched = db.get_switched_ironwood_keys().map_err(|e| e.to_string())?;
            match switched.get(&id) {
                Some(key) if key != keys.payment_viewing_key() => return Ok(VaultKeys::Different),
                None => outcome = VaultKeys::NewShielded,
                _ => {}
            }
            let matches = tx
                .query_row(
                    "SELECT viewing_keys = ?2 FROM switched_ironwood_keys k
                 JOIN accounts a ON a.id = k.account_id WHERE a.uuid = ?1",
                    rusqlite::params![id.expose_uuid(), Zeroizing::new(keys.to_bytes()).as_slice()],
                    |row| row.get::<_, Option<bool>>(0),
                )
                .optional()
                .map_err(|e| e.to_string())?
                .flatten();
            match matches {
                Some(false) => return Ok(VaultKeys::Different),
                None => outcome = VaultKeys::NewShielded,
                _ => {}
            }
        }
        #[cfg(feature = "bonsai-regtest")]
        if let Some(keys) = transparent {
            let compare = if target.is_some() {
                add_vault_keys
            } else {
                compare_vault_keys
            };
            match compare(tx, id, export.commitment(), keys)? {
                VaultKeys::Different => return Ok(VaultKeys::Different),
                VaultKeys::New => outcome = VaultKeys::New,
                _ => {}
            }
        }
        if let Some(keys) = shielded
            .as_ref()
            .filter(|_| target.is_some() && outcome != VaultKeys::Same)
        {
            db.set_switched_viewing_keys(id, keys)
                .map_err(|e| e.to_string())?;
        }
        Ok(outcome)
    };
    let outcome = if target.is_some() {
        with_wallet_db_write_lock("keys.vault_quantum_safe_keys", || {
            let mut conn = crate::wallet::db::open_existing_wallet_raw_conn_with_timeout(
                db_path,
                WALLET_DB_BUSY_TIMEOUT,
            )?;
            let tx = conn
                .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
                .map_err(|_| "Could not start Vault key update")?;
            let outcome = check(&tx)?;
            tx.commit().map_err(|_| "Could not store Vault keys")?;
            Ok::<_, String>(outcome)
        })?
    } else {
        let mut conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
        let tx = conn
            .transaction()
            .map_err(|_| "Could not check Vault keys")?;
        check(&tx)?
    };
    Ok(Some((uuid, outcome)))
}

/// Compare an interrupted setup journal with the authoritative native identity.
/// No metadata is created or restored by this check.
pub(crate) fn vault_account_identity_matches(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    account_index: u32,
    expected_ufvk: &str,
    expected_seed_fingerprint: &[u8],
) -> Result<bool, String> {
    let Some(source) = get_verified_vault_signing_account(db_path, network, account_uuid)? else {
        return Ok(false);
    };
    Ok(source.export.account_index() == account_index
        && source.export.ufvk() == expected_ufvk
        && source.export.seed_fingerprint().as_slice() == expected_seed_fingerprint)
}

pub(crate) struct VaultSigningAccount {
    pub export: crate::wallet::vault::AccountExport,
    pub commitment: vizor_vault_protocol::AccountCommitment,
}

/// Hardware identity and viewing context share one native snapshot.
pub(crate) fn get_verified_vault_signing_account(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Option<VaultSigningAccount>, String> {
    let mut conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
    let tx = conn
        .transaction()
        .map_err(|_| "Vault signing account snapshot could not be opened")?;
    get_vault_signing_account_on(&tx, network, account_uuid)
}

/// Read the same verified account within a caller-owned SQLite snapshot.
pub(crate) fn get_vault_signing_account_on(
    conn: &rusqlite::Connection,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Option<VaultSigningAccount>, String> {
    let db = zcash_client_sqlite::WalletDb::from_connection(
        conn,
        network,
        zcash_client_sqlite::util::SystemClock,
        voting_crypto_deps::rand::rngs::OsRng,
    );
    let id = parse_account_uuid(account_uuid)?;
    let Some(account) = db
        .get_account(id)
        .map_err(|_| "Vault signing account could not be read")?
    else {
        return Ok(None);
    };
    if hardware_signer_kind(account.source()) != Some(HardwareSignerKind::Vault) {
        return Ok(None);
    }
    let Some(derivation) = account.source().key_derivation() else {
        return Ok(None);
    };
    if account.ufvk().is_none() {
        return Ok(None);
    }
    // Use the authoritative persisted UFVK text, never a new library encoding.
    let stored_ufvk: String = conn
        .query_row(
            &format!(
                "SELECT CASE WHEN typeof(ufvk)='text'
            AND length(CAST(ufvk AS BLOB)) BETWEEN 1 AND {max_ufvk} THEN ufvk END
            FROM accounts WHERE uuid=?1",
                max_ufvk = vizor_vault_protocol::MAX_UFVK_BYTES
            ),
            [id.expose_uuid().as_bytes().as_slice()],
            |row| row.get(0),
        )
        .map_err(|_| "Vault native account viewing key is unavailable")?;
    let identity = crate::wallet::vault::AccountExport::from_native(
        network,
        u32::from(derivation.account_index()),
        derivation.seed_fingerprint().to_bytes(),
        &stored_ufvk,
    )
    .map_err(|_| "Vault native hardware identity is invalid")?;
    let commitment = vizor_vault_protocol::AccountCommitment::new(*identity.commitment());
    identity
        .signing_context()
        .map_err(|_| "Vault signing context is invalid")?;
    Ok(Some(VaultSigningAccount {
        export: identity,
        commitment,
    }))
}

pub(crate) struct LedgerAccountSigningMetadata {
    pub account_index: u32,
    pub seed_fingerprint: [u8; 32],
    /// First external BIP-44 public key, used to check the device before signing.
    pub device_public_key: [u8; 33],
}

pub struct SoftwareSeedAccountState {
    pub account_indices: HashSet<u32>,
    pub has_derived_account: bool,
}

impl SoftwareSeedAccountState {
    pub fn is_empty(&self) -> bool {
        self.account_indices.is_empty()
    }

    pub fn contains(&self, account_index: u32) -> bool {
        self.account_indices.contains(&account_index)
    }
}

pub fn existing_software_seed_account_state(
    db_path: &str,
    network: WalletNetwork,
    seed: &SecretVec<u8>,
) -> Result<SoftwareSeedAccountState, String> {
    let seed_fp = SeedFingerprint::from_seed(seed.expose_secret())
        .ok_or("Invalid seed length for fingerprint")?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_ids = db
        .get_account_ids()
        .map_err(|e| format!("Failed to list accounts: {e}"))?;

    let mut account_indices = HashSet::new();
    let mut has_derived_account = false;
    for id in account_ids {
        let account = db
            .get_account(id)
            .map_err(|e| format!("Failed to get account: {e}"))?
            .ok_or_else(|| format!("Account not found: {}", id.expose_uuid()))?;
        let Some(derivation) = account.source().key_derivation() else {
            continue;
        };
        if derivation.seed_fingerprint() != &seed_fp {
            continue;
        }

        account_indices.insert(u32::from(derivation.account_index()));
        if matches!(account.source(), AccountSource::Derived { .. }) {
            has_derived_account = true;
        }
    }

    Ok(SoftwareSeedAccountState {
        account_indices,
        has_derived_account,
    })
}

/// The software account whose viewing key `seed` derives at `account_index`, if any.
pub fn software_account_uuid_for_seed(
    db_path: &str,
    network: WalletNetwork,
    seed: &SecretVec<u8>,
    account_index: u32,
) -> Result<Option<String>, String> {
    let expected = software_account_ufvk(network, seed, account_index)?
        .encode(&network)
        .map_err(|e| format!("Unable to encode derived viewing key: {e:?}"))?;
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_ids = db
        .get_account_ids()
        .map_err(|e| format!("Failed to list accounts: {e}"))?;
    for id in account_ids {
        let account = db
            .get_account(id)
            .map_err(|e| format!("Failed to get account: {e}"))?
            .ok_or_else(|| format!("Account not found: {}", id.expose_uuid()))?;
        // A Vault account of the same words has the same complete viewing key.
        if hardware_signer_kind(account.source()).is_some() {
            continue;
        }
        if account
            .ufvk()
            .map(|ufvk| ufvk.encode(&network))
            .transpose()
            .map_err(|e| format!("Unable to encode account viewing key: {e:?}"))?
            .as_ref()
            == Some(&expected)
        {
            return Ok(Some(id.expose_uuid().to_string()));
        }
    }
    Ok(None)
}

/// List all accounts in the wallet database.
pub fn list_accounts(db_path: &str, _network: WalletNetwork) -> Result<Vec<AccountInfo>, String> {
    // A list needs metadata, not decoded viewing keys or receive addresses.
    // Keep this projection aligned with the pinned wallet schema. In particular,
    // imported view-only accounts do not expose a spending derivation.
    let conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
    let mut stmt = conn
        .prepare(
            "SELECT uuid, name, birthday_height, account_kind, key_source,
                CASE WHEN account_kind = 0 OR has_spend_key
                     THEN hd_account_index END AS account_index
         FROM accounts ORDER BY id",
        )
        .map_err(|e| format!("Failed to prepare account metadata: {e}"))?;
    let accounts = stmt
        .query_map([], |row| {
            let uuid: Vec<u8> = row.get(0)?;
            let key_source: Option<String> = row.get(4)?;
            let signer = HardwareSignerKind::from_key_source(key_source.as_deref());
            Ok((
                uuid,
                row.get::<_, Option<String>>(1)?,
                row.get::<_, u32>(2)?,
                row.get::<_, u32>(3)?,
                row.get::<_, Option<u32>>(5)?,
                signer,
            ))
        })
        .map_err(|e| format!("Failed to list account metadata: {e}"))?;
    accounts
        .map(|row| {
            let (uuid, name, birthday_height, kind, index, signer) =
                row.map_err(|e| format!("Failed to read account metadata: {e}"))?;
            if kind > 1 || index.is_some_and(|i| i >= (1 << 31)) {
                return Err("Invalid account metadata".to_string());
            }
            Ok(AccountInfo {
                uuid: uuid::Uuid::from_slice(&uuid)
                    .map_err(|e| e.to_string())?
                    .to_string(),
                name: name.unwrap_or_default(),
                birthday_height,
                zip32_account_index: index,
                is_seed_anchor: kind == 0,
                is_hardware: signer.is_some(),
                hardware_signer_kind: signer,
            })
        })
        .collect()
}

/// Preserve stored hardware accounts while moving signer identity into the
/// wallet database. The caller supplies the account UUID and stored signer kind.
///
/// UFVK shape is used only as a migration safety check. New and recovered
/// account identity is always read from `accounts.key_source`.
pub fn backfill_legacy_hardware_accounts(
    db_path: &str,
    network: WalletNetwork,
    accounts: &[(String, HardwareSignerKind)],
) -> Result<u32, String> {
    for (_, kind) in accounts {
        kind.legacy_key_source()?;
    }
    if accounts.is_empty() {
        return Ok(0);
    }

    // Stored UI metadata may keep offering already-migrated hardware accounts
    // on every launch. Filter with metadata before opening/decoding any key.
    let missing_signers = {
        let conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
        let mut stmt = conn
            .prepare("SELECT uuid FROM accounts WHERE key_source IS NULL")
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([], |row| row.get::<_, Vec<u8>>(0))
            .map_err(|e| e.to_string())?;
        rows.collect::<Result<std::collections::HashSet<_>, _>>()
            .map_err(|e| e.to_string())?
    };
    let accounts: Vec<_> = accounts
        .iter()
        .filter(|(uuid, _)| {
            uuid::Uuid::parse_str(uuid)
                .is_ok_and(|id| missing_signers.contains(id.as_bytes().as_slice()))
        })
        .collect();
    if accounts.is_empty() {
        return Ok(0);
    }

    with_wallet_db_write_lock("keys.backfill_legacy_hardware_accounts", || {
        let db = open_wallet_db_for_mutation(db_path, network)?;
        let mut validated_account_ids = Vec::new();

        for (account_uuid, hardware_signer_kind) in &accounts {
            let Ok(account_id) = parse_account_uuid(account_uuid) else {
                continue;
            };
            let Some(account) = db
                .get_account(account_id)
                .map_err(|e| format!("Failed to load legacy hardware account: {e}"))?
            else {
                continue;
            };
            if account.source().key_source().is_some() {
                continue;
            }
            if account.ufvk().is_some_and(is_legacy_hardware_ufvk) {
                validated_account_ids.push((account_id, *hardware_signer_kind));
            }
        }
        drop(db);

        if validated_account_ids.is_empty() {
            return Ok(0);
        }

        let mut conn = rusqlite::Connection::open(db_path)
            .map_err(|e| format!("Failed to open wallet DB for hardware metadata backfill: {e}"))?;
        conn.busy_timeout(ACCOUNT_MUTATION_DB_BUSY_TIMEOUT)
            .map_err(|e| format!("Failed to configure hardware metadata backfill: {e}"))?;
        let tx = conn
            .transaction()
            .map_err(|e| format!("Failed to begin hardware metadata backfill: {e}"))?;
        let mut updated = 0usize;
        for (account_id, hardware_signer_kind) in validated_account_ids {
            updated += tx
                .execute(
                    "UPDATE accounts SET key_source = ?1 WHERE uuid = ?2 AND key_source IS NULL",
                    rusqlite::params![
                        hardware_signer_kind.legacy_key_source()?,
                        account_id.expose_uuid().as_bytes().as_slice()
                    ],
                )
                .map_err(|e| format!("Failed to backfill hardware signer metadata: {e}"))?;
        }
        tx.commit()
            .map_err(|e| format!("Failed to commit hardware metadata backfill: {e}"))?;

        u32::try_from(updated).map_err(|_| "Too many hardware accounts to backfill".into())
    })
}

pub fn get_account_export_metadata(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<AccountExportMetadata, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("Failed to get account: {e}"))?
        .ok_or_else(|| format!("Account not found: {}", account_id.expose_uuid()))?;

    let signer = hardware_signer_kind(account.source());
    signer_capability::require(signer, SignerCapability::WalletLinkExport)?;
    let is_hardware = signer.is_some();
    let hardware_ufvk = if is_hardware {
        account
            .ufvk()
            .map(|ufvk| ufvk.encode(&network))
            .transpose()
            .map_err(|error| format!("Unable to encode account viewing key: {error:?}"))?
    } else {
        None
    };
    let (zip32_account_index, seed_fingerprint) =
        if let Some(derivation) = account.source().key_derivation() {
            (
                Some(u32::from(derivation.account_index())),
                is_hardware.then(|| derivation.seed_fingerprint().to_bytes().to_vec()),
            )
        } else {
            (None, None)
        };

    Ok(AccountExportMetadata {
        zip32_account_index,
        hardware_ufvk,
        seed_fingerprint,
    })
}

pub(crate) fn ledger_device_public_key(ufvk: &UnifiedFullViewingKey) -> Result<[u8; 33], String> {
    Ok(ufvk
        .p2pkh()
        .ok_or("Ledger account has no transparent viewing key")?
        .derive_address_pubkey(
            transparent::keys::TransparentKeyScope::EXTERNAL,
            NonHardenedChildIndex::ZERO,
        )
        .map_err(|e| format!("Derive Ledger account public key: {e}"))?
        .serialize())
}

pub(crate) fn get_ledger_account_signing_metadata(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<LedgerAccountSigningMetadata, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| format!("Failed to get Ledger account: {e}"))?
        .ok_or_else(|| format!("Ledger account not found: {}", account_id.expose_uuid()))?;

    if hardware_signer_kind(account.source()) != Some(HardwareSignerKind::Ledger) {
        return Err(format!(
            "Account {} is not backed by Ledger",
            account_id.expose_uuid()
        ));
    }
    let derivation = account
        .source()
        .key_derivation()
        .ok_or("Ledger account derivation metadata is unavailable")?;

    let device_public_key =
        ledger_device_public_key(account.ufvk().ok_or("Ledger account has no viewing key")?)?;
    Ok(LedgerAccountSigningMetadata {
        account_index: u32::from(derivation.account_index()),
        seed_fingerprint: derivation.seed_fingerprint().to_bytes(),
        device_public_key,
    })
}

pub fn list_account_uuids_from_db(db_path: &str) -> Result<Vec<String>, String> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
    list_account_uuids(&conn)
}

pub(crate) fn list_account_uuids(conn: &rusqlite::Connection) -> Result<Vec<String>, String> {
    let mut stmt = conn
        .prepare("SELECT uuid FROM accounts ORDER BY id ASC")
        .map_err(|e| format!("Failed to prepare account UUID query: {e}"))?;
    let rows = stmt
        .query_map([], |row| row.get::<_, Vec<u8>>(0))
        .map_err(|e| format!("Failed to list account UUIDs: {e}"))?;

    let mut uuids = Vec::new();
    for row in rows {
        let bytes = row.map_err(|e| format!("Failed to read account UUID: {e}"))?;
        let uuid = uuid::Uuid::from_slice(&bytes)
            .map_err(|e| format!("Invalid account UUID bytes in DB: {e}"))?;
        uuids.push(uuid.to_string());
    }
    Ok(uuids)
}

/// Delete an existing account and its lifecycle state atomically.
///
/// The library checks durable policy compatibility before deleting wallet-owned
/// rows. Vizor cleanup shares the caller-owned transaction; any refusal or cleanup
/// failure rolls back both. Cache eviction and process-local cleanup follow commit.
/// The UI handles deleting the last account as a full wallet reset.
///
/// The account's transparent PIR companions are deleted after the wallet write
/// lock is released: a recovery source holding one may be waiting for that lock
/// to apply its commits. A companion left behind is deleted at the next sync
/// start (`remove_orphan_companions`) or when another account's companion is
/// next opened.
pub fn delete_account(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<(), String> {
    let account_id = parse_account_uuid(account_uuid)?;
    with_wallet_db_write_lock("keys.delete_account", || {
        let db = open_wallet_db_for_mutation(db_path, network)?;
        db.get_account(account_id)
            .map_err(|e| format!("Failed to load account: {e}"))?
            .ok_or_else(|| format!("Account not found: {}", account_id.expose_uuid()))?;

        drop(db);
        delete_account_rows(db_path, network, account_id)?;
        crate::wallet::sync_engine::payment_checks::forget(db_path, Some(account_id));
        crate::wallet::wallet_summary_cache::evict_db(db_path);
        crate::wallet::sync::history_pages::evict_db(db_path);
        Ok::<_, String>(())
    })?;
    // After the lock: a one-step request releases its inputs through the same
    // write lock when it is dropped.
    if let Err(error) =
        crate::wallet::sync::discard_keystone_migration_requests_for_account(account_uuid, network)
    {
        log::warn!("Failed to discard Keystone migration requests after deleting account: {error}");
    }
    if let Err(error) = crate::wallet::sync_engine::transparent_ledger::pir::remove_companions(
        db_path,
        account_uuid,
    ) {
        log::warn!("Failed to delete transparent PIR companions after deleting account: {error}");
    }
    Ok(())
}

fn delete_account_rows(
    db_path: &str,
    network: WalletNetwork,
    account_id: AccountUuid,
) -> Result<(), String> {
    let mut conn = rusqlite::Connection::open(db_path)
        .map_err(|e| format!("Failed to open wallet DB: {e}"))?;
    conn.busy_timeout(ACCOUNT_MUTATION_DB_BUSY_TIMEOUT)
        .map_err(|e| format!("Failed to configure wallet DB busy timeout: {e}"))?;
    rusqlite::vtab::array::load_module(&conn)
        .map_err(|e| format!("Failed to load SQLite array module: {e}"))?;
    conn.execute("PRAGMA foreign_keys = ON", [])
        .map_err(|e| format!("Failed to enable SQLite foreign keys: {e}"))?;

    let tx = conn
        .transaction()
        .map_err(|e| format!("Failed to begin account delete transaction: {e}"))?;
    let account_uuid = account_id.expose_uuid();
    let account_uuid_text = account_uuid.to_string();
    let account_uuid_bytes = account_uuid.as_bytes().as_slice();

    // The library owns wallet deletion and its compatibility/lifecycle checks. Borrow
    // our transaction so all Vizor cleanup either commits with it or rolls back with it.
    {
        use crate::wallet::sync_engine::enhancement::transparent_ledger_mode_for;
        let mut db = zcash_client_sqlite::WalletDb::from_connection(
            zcash_client_sqlite::SqlTransaction::new(&tx),
            network,
            zcash_client_sqlite::util::SystemClock,
            voting_crypto_deps::rand::rngs::OsRng,
        )
        .with_transparent_ledger_mode(transparent_ledger_mode_for(db_path, network));
        use zcash_client_backend::data_api::WalletWrite;
        db.delete_account(account_id)
            .map_err(|e| format!("Failed to delete account: {e}"))?;
    }

    #[cfg(feature = "bonsai-regtest")]
    bonsai::delete_cached_address(&tx, account_uuid_bytes)?;
    addresses::delete_account(&tx, account_uuid_bytes)?;
    crate::wallet::balance_cache::delete_account(&tx, account_uuid_bytes)?;
    crate::wallet::sync_engine::ledger_discovery::delete_account(&tx, account_uuid_bytes)?;
    crate::wallet::sync::delete_account_migration_rows_with_tx(&tx, &account_uuid_text)?;
    crate::wallet::ledger::delete_signed_operations_for_account_with_tx(
        &tx,
        network,
        &account_uuid_text,
    )?;
    crate::wallet::sync::vault_send::deposit::delete_for_account_with_tx(
        &tx,
        network,
        &account_uuid_text,
    )?;

    // Restore the "below the wallet birthday = Ignored" invariant for any
    // historical scan range that only the just-deleted account required. See
    // `prune_orphaned_scan_ranges_in_conn` for the full rationale (VZR-89).
    prune_orphaned_scan_ranges_in_conn(&tx)
        .map_err(|e| format!("Failed to prune orphaned scan ranges after deletion: {e}"))?;

    tx.commit()
        .map_err(|e| format!("Failed to commit account deletion: {e}"))
}

/// Demote orphaned historical scan ranges that lie below the remaining
/// accounts' minimum birthday back to `Ignored`.
///
/// librustzcash never garbage-collects `scan_queue` when an account is deleted
/// (neither upstream `delete_account` nor our `delete_account_rows`), and
/// importing an account with an old birthday force-rescans the whole chain,
/// demoting already-`Scanned` history to `Historic`. When that imported account
/// is later removed, the historical range it required is left pending in
/// `scan_queue` even though no remaining account needs it. The sync engine's
/// progress denominator is the sum of all pending ranges, so that orphan pins
/// progress near 0% and wastes hours re-scanning irrelevant blocks (VZR-89).
///
/// This restores the normal "below the wallet birthday = `Ignored`" invariant:
/// EVERY non-`Ignored` range strictly below `MIN(birthday_height)` is set to
/// `Ignored` — both leftover `Historic` (never-scanned orphan) AND leftover
/// `Scanned` ranges. The `Scanned` case matters: a deleted old-birthday account
/// that was only partially synced leaves a `Scanned` range below the surviving
/// birthday, and librustzcash's `block_fully_scanned` takes the *first*
/// `Scanned` range starting at/below the birthday and reports its end as the
/// wallet's fully-scanned height. If that leftover `Scanned` range is left in
/// place, an `Ignored` gap above it pins the fully-scanned height there forever
/// and sync can never complete (`ensure_complete_scan_state` blocks it). Scan
/// ranges are disjoint, so at most one range straddles the birthday; it is split
/// so the portion at/above the birthday keeps its priority. Ranges at/above the
/// birthday (including the live chain-tip gap) are never touched.
///
/// Idempotent and a no-op for healthy wallets (their sub-birthday range is
/// already `Ignored`), so it is safe to call on every sync start as a rescue
/// for wallets already stuck by a pre-fix deletion. Returns the number of
/// `scan_queue` rows whose coverage was demoted (a split counts once).
fn prune_orphaned_scan_ranges_in_conn(conn: &rusqlite::Connection) -> rusqlite::Result<usize> {
    // scan_queue priority code for `Ignored` (zcash_client_backend ScanPriority).
    // We demote anything ABOVE this (Scanned=10, Historic=20, ...) that sits
    // below the birthday, so the whole sub-birthday region becomes uniformly
    // Ignored — matching the shape librustzcash produces for a fresh wallet.
    const PRIORITY_IGNORED: i64 = 0;

    let min_birthday: Option<i64> =
        conn.query_row("SELECT MIN(birthday_height) FROM accounts", [], |row| {
            row.get(0)
        })?;
    let Some(min_birthday) = min_birthday else {
        // No accounts remain (full reset handles that path); nothing to prune.
        return Ok(0);
    };

    let mut demoted = 0usize;

    // Split the single non-Ignored range (if any) that straddles the birthday:
    // [start, min_birthday) becomes Ignored, [min_birthday, end) keeps priority.
    let straddling_start: Option<i64> = conn
        .query_row(
            "SELECT block_range_start FROM scan_queue \
             WHERE block_range_start < :b AND block_range_end > :b AND priority > :ignored \
             LIMIT 1",
            named_params![":b": min_birthday, ":ignored": PRIORITY_IGNORED],
            |row| row.get(0),
        )
        .optional()?;

    if let Some(start) = straddling_start {
        // Shrink the existing row to [min_birthday, end), preserving its
        // priority. Ranges are disjoint, so `min_birthday` is free as a new
        // start bound (no other row can start at or span it).
        conn.execute(
            "UPDATE scan_queue SET block_range_start = :b WHERE block_range_start = :start",
            named_params![":b": min_birthday, ":start": start],
        )?;
        // Insert the below-birthday remainder as Ignored. `start` was just
        // freed, and `min_birthday` is free as an end bound (disjoint invariant).
        conn.execute(
            "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
             VALUES (:start, :b, :ignored)",
            named_params![":start": start, ":b": min_birthday, ":ignored": PRIORITY_IGNORED],
        )?;
        demoted += 1;
    }

    // Demote every non-Ignored range that lies entirely below the birthday
    // (orphaned Historic AND leftover Scanned from a deleted account's partial
    // sync) so no Scanned range remains below the birthday to confuse
    // `block_fully_scanned`.
    demoted += conn.execute(
        "UPDATE scan_queue SET priority = :ignored \
         WHERE block_range_end <= :b AND priority > :ignored",
        named_params![":ignored": PRIORITY_IGNORED, ":b": min_birthday],
    )?;

    Ok(demoted)
}

/// Path-based wrapper around [`prune_orphaned_scan_ranges_in_conn`] for callers
/// that are not already inside a wallet-DB write transaction (e.g. the sync
/// engine's startup rescue pass). Acquires the wallet-DB write lock, runs the
/// prune in its own transaction, and commits. Returns the number of ranges
/// demoted.
pub fn prune_orphaned_scan_ranges(db_path: &str) -> Result<usize, String> {
    with_wallet_db_write_lock("keys.prune_orphaned_scan_ranges", || {
        let mut conn = rusqlite::Connection::open(db_path)
            .map_err(|e| format!("Failed to open wallet DB: {e}"))?;
        conn.busy_timeout(ACCOUNT_MUTATION_DB_BUSY_TIMEOUT)
            .map_err(|e| format!("Failed to configure wallet DB busy timeout: {e}"))?;
        let tx = conn
            .transaction()
            .map_err(|e| format!("Failed to begin scan-queue prune transaction: {e}"))?;
        let demoted = prune_orphaned_scan_ranges_in_conn(&tx)
            .map_err(|e| format!("Failed to prune orphaned scan ranges: {e}"))?;
        tx.commit()
            .map_err(|e| format!("Failed to commit scan-queue prune: {e}"))?;
        Ok(demoted)
    })
}

/// Parse an account UUID string into AccountUuid.
pub fn parse_account_uuid(s: &str) -> Result<AccountUuid, String> {
    let uuid = uuid::Uuid::parse_str(s).map_err(|e| format!("Invalid account UUID: {e}"))?;
    Ok(AccountUuid::from_uuid(uuid))
}

/// Resolve account_id: if uuid provided, parse it; otherwise take first account.
fn resolve_account_id(
    db: &WalletDatabase,
    account_uuid: Option<&str>,
) -> Result<AccountUuid, String> {
    match account_uuid {
        Some(uuid_str) => parse_account_uuid(uuid_str),
        None => {
            let ids = db
                .get_account_ids()
                .map_err(|e| format!("Failed to list accounts: {e}"))?;
            ids.into_iter()
                .next()
                .ok_or_else(|| "No accounts found in wallet".to_string())
        }
    }
}

fn resolve_account_uuid_bytes_for_read(
    conn: &rusqlite::Connection,
    account_uuid: Option<&str>,
) -> Result<Vec<u8>, String> {
    match account_uuid {
        Some(uuid_str) => {
            let account_id = parse_account_uuid(uuid_str)?;
            Ok(account_id.expose_uuid().as_bytes().to_vec())
        }
        None => conn
            .query_row(
                "SELECT uuid FROM accounts ORDER BY id ASC LIMIT 1",
                [],
                |row| row.get::<_, Vec<u8>>(0),
            )
            .optional()
            .map_err(|e| format!("Failed to resolve first account: {e}"))?
            .ok_or_else(|| "No accounts found in wallet".to_string()),
    }
}

/// Get the Unified Address from an existing wallet database.
pub fn get_address_from_db(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: Option<&str>,
) -> Result<String, String> {
    let db = open_wallet_db_for_read(db_path, network)?;

    let account_id = resolve_account_id(&db, account_uuid)?;

    let account = db
        .get_account(account_id)
        .map_err(|e| format!("Failed to get account: {e}"))?
        .ok_or("Account not found")?;

    let ufvk = account.ufvk().ok_or("Account does not have a UFVK")?;

    addresses::current_receive_address(&db, db_path, network, account_id, ufvk)
}

pub fn get_receive_address_aliases(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Vec<String>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;
    let account = db
        .get_account(account_id)
        .map_err(|e| e.to_string())?
        .ok_or("Account not found")?;
    let ufvk = account.ufvk().ok_or("Account does not have a UFVK")?;
    addresses::receive_address_aliases(&db, db_path, network, account_id, ufvk)
}

/// Export the account's full and incoming viewing keys. Vault exposes the
/// Orchard and transparent components, while its internal UFVK retains
/// Sapling discovery and signing context.
pub fn get_account_viewing_keys(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<(String, String), String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let account_id = parse_account_uuid(account_uuid)?;

    let account = db
        .get_account(account_id)
        .map_err(|e| format!("Failed to get account: {e}"))?
        .ok_or_else(|| format!("Account not found: {}", account_id.expose_uuid()))?;

    let ufvk = account.ufvk().ok_or("Account does not have a UFVK")?;
    if hardware_signer_kind(account.source()) == Some(HardwareSignerKind::Vault) {
        use zcash_address::unified::{Encoding, Fvk, Revision, Ufvk, Uitem};
        let orchard = ufvk
            .orchard()
            .ok_or("Vault Orchard viewing key is missing")?;
        let transparent = ufvk
            .p2pkh()
            .ok_or("Vault transparent viewing key is missing")?;
        let encoded = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(Fvk::Orchard(orchard.to_bytes())),
                Uitem::Data(Fvk::P2pkh(
                    transparent
                        .serialize()
                        .try_into()
                        .map_err(|_| "Vault transparent viewing key is invalid")?,
                )),
            ],
        )
        .map_err(|_| "Vault viewing-key export is invalid")?
        .encode(&network.network_type());
        let projected = UnifiedFullViewingKey::decode(&network, &encoded)
            .map_err(|_| "Vault viewing-key export is invalid")?;
        return Ok((
            encoded,
            projected
                .to_unified_incoming_viewing_key()
                .encode(&network)
                .map_err(|_| "Vault viewing-key export is invalid")?,
        ));
    }
    Ok((
        ufvk.encode(&network)
            .map_err(|e| format!("Unable to encode full viewing key: {e:?}"))?,
        ufvk.to_unified_incoming_viewing_key()
            .encode(&network)
            .map_err(|e| format!("Unable to encode incoming viewing key: {e:?}"))?,
    ))
}

// Legacy Ledger and Keystone metadata predates native signer tags. Vault
// identity is always explicit and never follows this key-shape heuristic.
fn is_legacy_hardware_ufvk(ufvk: &UnifiedFullViewingKey) -> bool {
    ufvk.orchard().is_some() && ufvk.sapling().is_none()
}

/// Get the first external transparent receive address that has no received output.
///
/// zcash_client_sqlite pre-generates external transparent gap-limit rows for
/// each account. This function intentionally reads those rows without calling
/// get_next_available_address, so displaying receive UI does not reserve or
/// expose a new address.
pub fn get_transparent_receive_address_from_db(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: Option<&str>,
) -> Result<String, String> {
    let addresses =
        get_external_transparent_receive_addresses_from_db(db_path, network, account_uuid)?;
    first_unused_external_transparent_address(&addresses)
        .ok_or_else(|| "No unused external transparent receive address available".to_string())
}

pub(crate) fn get_external_transparent_receive_addresses_from_db(
    db_path: &str,
    _network: WalletNetwork,
    account_uuid: Option<&str>,
) -> Result<Vec<ExternalTransparentAddress>, String> {
    let conn = open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))?;
    external_transparent_receive_addresses(&conn, account_uuid)
}

pub(crate) fn external_transparent_receive_addresses(
    conn: &rusqlite::Connection,
    account_uuid: Option<&str>,
) -> Result<Vec<ExternalTransparentAddress>, String> {
    let account_uuid_bytes = resolve_account_uuid_bytes_for_read(conn, account_uuid)?;

    let mut stmt = conn
        .prepare(
            r#"
            SELECT a.transparent_child_index,
                   a.cached_transparent_receiver_address,
                   EXISTS (
                       SELECT 1
                       FROM transparent_received_outputs tro
                       WHERE tro.address_id = a.id
                   ) AS has_received
            FROM addresses a
            JOIN accounts acct ON acct.id = a.account_id
            WHERE acct.uuid = :account_uuid
              AND a.key_scope = :external_scope
              AND a.transparent_child_index IS NOT NULL
              AND a.cached_transparent_receiver_address IS NOT NULL
            ORDER BY a.transparent_child_index ASC
            "#,
        )
        .map_err(|e| format!("Failed to prepare external transparent address query: {e}"))?;

    let rows = stmt
        .query_map(
            named_params! {
                ":account_uuid": account_uuid_bytes.as_slice(),
                ":external_scope": TRANSPARENT_EXTERNAL_KEY_SCOPE,
            },
            |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, i64>(2)? != 0,
                ))
            },
        )
        .map_err(|e| format!("Failed to get external transparent addresses: {e}"))?;

    let mut addresses = Vec::new();
    for row in rows {
        let (child_index, address, has_received) =
            row.map_err(|e| format!("Failed to read external transparent address: {e}"))?;
        let child_index = u32::try_from(child_index)
            .map_err(|e| format!("Invalid transparent child index {child_index}: {e}"))?;
        addresses.push(ExternalTransparentAddress {
            child_index,
            address,
            has_received,
        });
    }

    Ok(addresses)
}

pub fn get_recent_transparent_receive_addresses_from_db(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: Option<&str>,
    limit: u32,
) -> Result<Vec<String>, String> {
    if limit == 0 {
        return Ok(Vec::new());
    }
    let addresses =
        get_external_transparent_receive_addresses_from_db(db_path, network, account_uuid)?;
    Ok(recent_external_transparent_addresses(
        &addresses,
        limit.min(100) as usize,
    ))
}

pub(crate) fn first_unused_external_transparent_address(
    addresses: &[ExternalTransparentAddress],
) -> Option<String> {
    addresses
        .iter()
        .filter(|address| !address.has_received)
        .min_by_key(|address| address.child_index)
        .map(|address| address.address.clone())
}

pub(crate) fn recent_external_transparent_addresses(
    addresses: &[ExternalTransparentAddress],
    limit: usize,
) -> Vec<String> {
    if limit == 0 {
        return Vec::new();
    }

    let Some(latest_index) = addresses
        .iter()
        .filter(|address| !address.has_received)
        .map(|address| address.child_index)
        .min()
        .or_else(|| addresses.iter().map(|address| address.child_index).max())
    else {
        return Vec::new();
    };

    let mut recent = addresses
        .iter()
        .filter(|address| address.child_index <= latest_index)
        .collect::<Vec<_>>();
    recent.sort_by_key(|address| std::cmp::Reverse(address.child_index));
    recent
        .into_iter()
        .take(limit)
        .map(|address| address.address.clone())
        .collect()
}

/// Validate that a wallet database exists and has at least one account.
pub fn wallet_exists(db_path: &str) -> bool {
    Path::new(db_path).exists()
}

#[cfg(test)]
pub(crate) fn test_legacy_ufvk(
    items: Vec<zcash_address::unified::Fvk>,
) -> Result<zcash_address::unified::Ufvk, zcash_address::unified::ParseError> {
    use zcash_address::unified::{Encoding, Revision, Ufvk, Uitem};
    Ufvk::try_from_items(Revision::R0, items.into_iter().map(Uitem::Data).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn birthday_height_rejects_zero_and_overflow_without_truncation() {
        for network in [
            WalletNetwork::Main,
            WalletNetwork::Test,
            WalletNetwork::Regtest,
        ] {
            for height in [0, u64::from(u32::MAX) + 1, u64::MAX] {
                let error = make_birthday(network, Some(height)).unwrap_err();
                assert!(error.contains("Invalid birthday height"));
                assert!(error.contains(&height.to_string()));
            }
        }
    }

    #[test]
    fn birthday_height_preserves_none_and_valid_inclusive_boundaries() {
        for network in [
            WalletNetwork::Main,
            WalletNetwork::Test,
            WalletNetwork::Regtest,
        ] {
            let default = make_birthday(network, None).unwrap();
            assert_eq!(
                default.height(),
                network.activation_height(NetworkUpgrade::Sapling).unwrap()
            );
            for height in [1, 2_500_000, u32::MAX] {
                assert_eq!(
                    make_birthday(network, Some(u64::from(height)))
                        .unwrap()
                        .height(),
                    BlockHeight::from_u32(height)
                );
            }
        }
    }

    #[test]
    fn invalid_birthday_is_rejected_before_creating_a_wallet_database() {
        let temp = tempfile::tempdir().unwrap();
        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        for height in [0, u64::from(u32::MAX) + 1, u64::MAX] {
            let path = temp.path().join(format!("invalid-{height}.db"));
            let error = init_db_and_create_account(
                path.to_str().unwrap(),
                WalletNetwork::Main,
                &seed,
                Some(height),
                "test",
            )
            .unwrap_err();
            assert!(error.contains("Invalid birthday height"));
            assert!(!path.exists());
        }
    }

    fn hardware_style_ufvk(seed: &SecretVec<u8>, account_index: zip32::AccountId) -> String {
        use zcash_address::unified::{Encoding, Fvk};
        use zcash_protocol::consensus::NetworkType;

        let full_ufvk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            seed.expose_secret(),
            account_index,
        )
        .unwrap()
        .to_unified_full_viewing_key();
        let orchard_fvk = full_ufvk.orchard().unwrap().to_bytes();
        let transparent_fvk = full_ufvk
            .transparent()
            .unwrap()
            .serialize()
            .try_into()
            .unwrap();
        crate::wallet::keys::test_legacy_ufvk(vec![
            Fvk::Orchard(orchard_fvk),
            Fvk::P2pkh(transparent_fvk),
        ])
        .unwrap()
        .encode(&NetworkType::Main)
    }

    /// A second Vault account: account zero of another seed.
    fn other_vault_account(network: WalletNetwork) -> crate::wallet::vault::AccountExport {
        use zcash_address::unified::{Encoding, Fvk, Revision, Ufvk, Uitem};

        let ufvk = UnifiedSpendingKey::from_seed(&network, &[7; 32], zip32::AccountId::ZERO)
            .unwrap()
            .to_unified_full_viewing_key();
        let encoded = Ufvk::try_from_items(
            Revision::R0,
            vec![
                Uitem::Data(Fvk::Orchard(ufvk.orchard().unwrap().to_bytes())),
                Uitem::Data(Fvk::Sapling(ufvk.sapling().unwrap().to_bytes())),
                Uitem::Data(Fvk::P2pkh(
                    ufvk.p2pkh().unwrap().serialize().try_into().unwrap(),
                )),
            ],
        )
        .unwrap()
        .encode(&zcash_protocol::consensus::NetworkType::Test);
        crate::wallet::vault::AccountExport::from_native(network, 0, [7; 32], &encoded).unwrap()
    }

    #[test]
    fn two_vault_accounts_coexist_with_their_own_identities() {
        let network = WalletNetwork::Test;
        let bytes = include_bytes!("vault/fixtures/sapling-viewing-account/testnet-account.pb");
        let first = crate::wallet::vault::AccountExport::decode(bytes).unwrap();
        let second = other_vault_account(network);
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.sqlite");
        let path = path.to_str().unwrap();
        let import = |name, account: &crate::wallet::vault::AccountExport| {
            let admitted = account.clone().admit(network).unwrap();
            import_vault_account(path, network, name, &admitted, 3_500_123)
                .unwrap()
                .0
        };
        let first_uuid = import("First", &first);
        let second_uuid = import("Second", &second);

        assert_ne!(first_uuid, second_uuid);
        let listed = list_accounts(path, network).unwrap();
        assert_eq!(listed.len(), 2);
        assert!(listed
            .iter()
            .all(|a| a.hardware_signer_kind == Some(HardwareSignerKind::Vault)));
        for (uuid, account) in [(&first_uuid, &first), (&second_uuid, &second)] {
            let stored = get_verified_vault_signing_account(path, network, uuid)
                .unwrap()
                .unwrap();
            assert_eq!(stored.export.ufvk(), account.ufvk());
            assert_eq!(stored.export.account_index(), 0);
            assert_eq!(stored.export.seed_fingerprint(), account.seed_fingerprint());
        }
        assert!(!vault_account_identity_matches(
            path,
            network,
            &first_uuid,
            0,
            second.ufvk(),
            second.seed_fingerprint(),
        )
        .unwrap());
        // Importing the same Vault again is still refused.
        let admitted = first.clone().admit(network).unwrap();
        assert!(import_vault_account(path, network, "Again", &admitted, 3_500_123).is_err());
    }

    #[test]
    fn vault_import_floors_only_the_stored_mainnet_birthday() {
        let bytes = include_bytes!("vault/fixtures/sapling-viewing-account/mainnet-account.pb");
        let account = crate::wallet::vault::AccountExport::decode(bytes)
            .unwrap()
            .admit(WalletNetwork::Main)
            .unwrap();
        for (requested, expected) in [
            (3_500_123, 3_500_001),
            (3_500_000, 3_490_001),
            (3_550_123, 3_540_001),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("wallet.sqlite");
            let path = path.to_str().unwrap();
            let (_uuid, _address) = import_vault_account(
                path,
                WalletNetwork::Main,
                "Public fixture",
                &account,
                requested,
            )
            .unwrap();
            let conn = rusqlite::Connection::open(path).unwrap();
            let stored: u64 = conn
                .query_row("SELECT birthday_height FROM accounts", [], |row| row.get(0))
                .unwrap();
            assert_eq!(stored, expected);
            assert!(stored <= requested);
        }
        for invalid in [0, u64::from(u32::MAX) + 1] {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("wallet.sqlite");
            assert!(import_vault_account(
                path.to_str().unwrap(),
                WalletNetwork::Main,
                "Public fixture",
                &account,
                invalid
            )
            .is_err());
            assert!(
                !path.exists(),
                "invalid raw height must fail before opening a database"
            );
        }
    }

    #[test]
    fn vault_import_keeps_testnet_birthday_exact() {
        let bytes = include_bytes!("vault/fixtures/sapling-viewing-account/testnet-account.pb");
        let account = crate::wallet::vault::AccountExport::decode(bytes)
            .unwrap()
            .admit(WalletNetwork::Test)
            .unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.sqlite");
        import_vault_account(
            path.to_str().unwrap(),
            WalletNetwork::Test,
            "Public fixture",
            &account,
            3_500_123,
        )
        .unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        let stored: u64 = conn
            .query_row("SELECT birthday_height FROM accounts", [], |row| row.get(0))
            .unwrap();
        assert_eq!(stored, 3_500_123);
    }

    #[test]
    fn vault_import_retains_sapling_and_exports_only_hardware_viewing_keys() {
        use zcash_keys::{address::Address, keys::UnifiedIncomingViewingKey};

        for (network, bytes) in [
            (
                WalletNetwork::Main,
                include_bytes!("vault/fixtures/sapling-viewing-account/mainnet-account.pb")
                    .as_slice(),
            ),
            (
                WalletNetwork::Test,
                include_bytes!("vault/fixtures/sapling-viewing-account/testnet-account.pb")
                    .as_slice(),
            ),
        ] {
            let account = crate::wallet::vault::AccountExport::decode(bytes)
                .unwrap()
                .admit(network)
                .unwrap();
            let directory = tempfile::tempdir().unwrap();
            let path = directory.path().join("wallet.sqlite");
            let path = path.to_str().unwrap();
            let (uuid, initial) =
                import_vault_account(path, network, "Public fixture", &account, 3_500_123).unwrap();
            {
                let db = open_wallet_db_for_read(path, network).unwrap();
                let id = parse_account_uuid(&uuid).unwrap();
                let stored = db.get_account(id).unwrap().unwrap();
                let stored_ufvk = stored.ufvk().unwrap();
                assert_eq!(
                    stored_ufvk.encode(&network).unwrap(),
                    account.account().ufvk()
                );
                assert!(stored_ufvk.sapling().is_some());
                assert_eq!(
                    hardware_signer_kind(stored.source()),
                    Some(HardwareSignerKind::Vault)
                );
            }

            let (full, incoming) = get_account_viewing_keys(path, network, &uuid).unwrap();
            let full = UnifiedFullViewingKey::decode(&network, &full).unwrap();
            let incoming = UnifiedIncomingViewingKey::decode(&network, &incoming).unwrap();
            assert!(full.sapling().is_none());
            assert!(full.orchard().is_some() && full.p2pkh().is_some());
            assert!(incoming.sapling().is_none());
            assert!(incoming.orchard().is_some() && incoming.p2pkh().is_some());

            let receive = addresses::get_next_available_address(
                path,
                network,
                &uuid,
                addresses::AddressRequestKind::Shielded,
            )
            .unwrap();
            let swap = addresses::get_next_available_address(
                path,
                network,
                &uuid,
                addresses::AddressRequestKind::Orchard,
            )
            .unwrap();
            assert_eq!(
                get_address_from_db(path, network, Some(&uuid)).unwrap(),
                receive
            );
            assert_ne!(receive, swap);
            for value in [initial, receive, swap] {
                let Some(Address::Unified(ua)) = Address::decode(&network, &value) else {
                    panic!("expected a Unified Address");
                };
                assert!(ua.orchard().is_some());
                assert!(ua.sapling().is_none() && ua.transparent().is_none());
            }
        }
    }

    #[test]
    fn test_generate_mnemonic_is_24_words() {
        let phrase = generate_mnemonic();
        let words: Vec<&str> = phrase.split_whitespace().collect();
        assert_eq!(words.len(), 24);
    }

    #[test]
    fn test_mnemonic_to_seed_roundtrip() {
        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        assert_eq!(seed.expose_secret().len(), 64);
    }

    #[test]
    fn software_address_derivation_is_deterministic_and_network_scoped() {
        let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
        let seed = mnemonic_to_seed(phrase).unwrap();

        let main = derive_gift_address(WalletNetwork::Main, &seed, 0).unwrap();
        let main_again = derive_gift_address(WalletNetwork::Main, &seed, 0).unwrap();
        let test = derive_gift_address(WalletNetwork::Test, &seed, 0).unwrap();

        assert_eq!(main, main_again);
        assert!(main.starts_with("u1"));
        assert!(test.starts_with("utest1"));
        assert_ne!(main, test);
    }

    #[test]
    fn test_mnemonic_to_seed_with_passphrase_matches_bip39_vector() {
        let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
        let seed = mnemonic_to_seed_with_passphrase(phrase, "TREZOR").unwrap();
        assert_eq!(
            hex::encode(seed.expose_secret()),
            "c55257c360c07c72029aebc1b53c05ed0362ada38ead3e3e9efa3708e53495531f09a6987599d18264c1e1c92f2cf141630c7a3c4ab7c81b2f001698e7463b04"
        );
    }

    #[test]
    fn test_bip39_passphrase_applies_nfkd_without_trimming_or_case_folding() {
        let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
        let composed = mnemonic_to_seed_with_passphrase(phrase, "caf\u{e9}").unwrap();
        let decomposed = mnemonic_to_seed_with_passphrase(phrase, "cafe\u{301}").unwrap();
        let leading_space = mnemonic_to_seed_with_passphrase(phrase, " caf\u{e9}").unwrap();
        let different_case = mnemonic_to_seed_with_passphrase(phrase, "CAF\u{c9}").unwrap();

        assert_eq!(composed.expose_secret(), decomposed.expose_secret());
        assert_ne!(composed.expose_secret(), leading_space.expose_secret());
        assert_ne!(composed.expose_secret(), different_case.expose_secret());
    }

    #[test]
    fn test_mnemonic_bytes_to_seed_decodes_versioned_secret() {
        let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
        let stored = serde_json::json!({
            "version": 1,
            "mnemonic": phrase,
            "bip39Passphrase": "TREZOR",
        })
        .to_string();
        let decoded = mnemonic_bytes_to_seed(stored.as_bytes()).unwrap();
        let direct = mnemonic_to_seed_with_passphrase(phrase, "TREZOR").unwrap();
        assert_eq!(decoded.expose_secret(), direct.expose_secret());
        assert_ne!(
            decoded.expose_secret(),
            mnemonic_to_seed(phrase).unwrap().expose_secret()
        );
    }

    #[test]
    fn test_mnemonic_bytes_to_seed_rejects_malformed_secret_envelopes() {
        for stored in [
            r#"{"version":1"#,
            r#"{"version":1,"mnemonic":"abandon"}"#,
            r#"{"version":1,"mnemonic":"abandon","bip39Passphrase":"fixture"} trailing"#,
            r#"{"version":1,"mnemonic":"abandon","bip39Passphrase":false}"#,
        ] {
            let error = match mnemonic_bytes_to_seed(stored.as_bytes()) {
                Ok(_) => panic!("malformed software wallet secret was accepted"),
                Err(error) => error,
            };
            assert_eq!(error, "Stored software wallet secret is malformed");
        }
    }

    #[test]
    fn test_mnemonic_bytes_to_seed_rejects_unsupported_secret_version() {
        let stored = serde_json::json!({
            "version": 2,
            "mnemonic": "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
            "bip39Passphrase": "secret",
        })
        .to_string();

        let error = match mnemonic_bytes_to_seed(stored.as_bytes()) {
            Ok(_) => panic!("unsupported software wallet secret was accepted"),
            Err(error) => error,
        };
        assert_eq!(error, "Unsupported software wallet secret version: 2");
    }

    #[test]
    fn test_mnemonic_to_seed_accepts_supported_word_counts() {
        for count in [
            Count::Words12,
            Count::Words15,
            Count::Words18,
            Count::Words21,
            Count::Words24,
        ] {
            let phrase = Mnemonic::<English>::generate(count).phrase().to_string();
            let seed = mnemonic_to_seed(&phrase).unwrap();
            assert_eq!(seed.expose_secret().len(), 64);
        }
    }

    #[test]
    fn test_mnemonic_to_seed_rejects_unsupported_word_counts() {
        for count in [11, 13, 25] {
            let phrase = std::iter::repeat_n("abandon", count)
                .collect::<Vec<_>>()
                .join(" ");
            let error = match mnemonic_to_seed(&phrase) {
                Ok(_) => panic!("unsupported mnemonic word count should be rejected"),
                Err(error) => error,
            };
            assert!(error.contains("expected 12, 15, 18, 21, or 24 words"));
        }
    }

    #[test]
    fn test_invalid_mnemonic() {
        let result = mnemonic_to_seed("invalid words here");
        assert!(result.is_err());
    }

    #[test]
    fn invalid_mnemonic_errors_do_not_repeat_the_unknown_word() {
        let phrase = std::iter::repeat_n("abandon", 11)
            .chain(["vizorpassword"])
            .collect::<Vec<_>>()
            .join(" ");
        let error = match mnemonic_to_seed(&phrase) {
            Ok(_) => panic!("an unknown word should be rejected"),
            Err(error) => error,
        };
        assert_eq!(error, "Invalid mnemonic: unknown word");
    }

    #[test]
    fn test_parse_network() {
        assert!(matches!(parse_network("main"), Ok(WalletNetwork::Main)));
        assert!(matches!(parse_network("test"), Ok(WalletNetwork::Test)));
        assert!(matches!(
            parse_network("regtest"),
            Ok(WalletNetwork::Regtest)
        ));
        assert!(parse_network("invalid").is_err());
    }

    #[test]
    fn test_create_wallet_and_get_address() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        let (_uuid, address) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        // Mainnet unified addresses start with "u1"
        assert!(
            address.starts_with("u1"),
            "Expected u1 prefix, got: {address}"
        );

        // Verify we can read the address back
        let address2 = get_address_from_db(db_path_str, WalletNetwork::Main, None).unwrap();
        assert_eq!(address, address2);
    }

    #[test]
    fn test_get_account_viewing_keys_matches_derived_account() {
        for network in [WalletNetwork::Main, WalletNetwork::Test] {
            let temp_dir = tempfile::tempdir().unwrap();
            let db_path = temp_dir.path().join("wallet.db");
            let db_path_str = db_path.to_str().unwrap();
            let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
            let (uuid, _) =
                init_db_and_create_account(db_path_str, network, &seed, None, "test").unwrap();
            let (ufvk, uivk) = get_account_viewing_keys(db_path_str, network, &uuid).unwrap();
            let expected = software_account_ufvk(network, &seed, 0).unwrap();
            assert_eq!(ufvk, expected.encode(&network).unwrap());
            assert_eq!(
                uivk,
                expected
                    .to_unified_incoming_viewing_key()
                    .encode(&network)
                    .unwrap()
            );
            assert!(uivk.starts_with(if network == WalletNetwork::Main {
                "uivk1"
            } else {
                "uivktest1"
            }));
        }
    }

    #[test]
    fn software_account_lookup_skips_a_vault_with_the_same_seed() {
        let network = WalletNetwork::Test;
        let seed = SecretVec::new(vec![7; 32]);
        let account = other_vault_account(network);
        assert_eq!(
            software_account_ufvk(network, &seed, 0)
                .unwrap()
                .encode(&network)
                .unwrap(),
            account.ufvk()
        );
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.sqlite");
        let path = path.to_str().unwrap();
        let admitted = account.admit(network).unwrap();
        import_vault_account(path, network, "Vault", &admitted, 3_500_123).unwrap();

        assert_eq!(
            software_account_uuid_for_seed(path, network, &seed, 0).unwrap(),
            None
        );
    }

    #[test]
    fn test_software_account_uuid_for_seed_matches_only_its_account() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();
        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        let other = mnemonic_to_seed(&generate_mnemonic()).unwrap();

        let (uuid, _) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        let found =
            software_account_uuid_for_seed(db_path_str, WalletNetwork::Main, &seed, 0).unwrap();
        assert_eq!(found, Some(uuid));
        let missing =
            software_account_uuid_for_seed(db_path_str, WalletNetwork::Main, &other, 0).unwrap();
        assert_eq!(missing, None);
    }

    #[test]
    fn test_get_account_viewing_keys_round_trips_hardware_account() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let account_index = zip32::AccountId::ZERO;
        let ufvk_string = hardware_style_ufvk(&seed, account_index);
        let seed_fingerprint = SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();

        let (uuid, _address) = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            "Keystone",
            &ufvk_string,
            &seed_fingerprint,
            u32::from(account_index),
            None,
            HardwareSignerKind::Keystone,
        )
        .unwrap();

        let (full, incoming) =
            get_account_viewing_keys(db_path_str, WalletNetwork::Main, &uuid).unwrap();
        assert_eq!(full, ufvk_string);
        let expected = UnifiedFullViewingKey::decode(&WalletNetwork::Main, &ufvk_string)
            .unwrap()
            .to_unified_incoming_viewing_key();
        assert_eq!(incoming, expected.encode(&WalletNetwork::Main).unwrap());
    }

    #[test]
    fn test_get_account_viewing_keys_rejects_unknown_account() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test").unwrap();

        let unknown_uuid = uuid::Uuid::new_v4().to_string();
        let result = get_account_viewing_keys(db_path_str, WalletNetwork::Main, &unknown_uuid);
        assert!(result.is_err());
    }

    #[test]
    fn test_software_first_external_transparent_address_uses_zip32_account_index() {
        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        let account_0 =
            software_account_first_external_transparent_address(WalletNetwork::Main, &seed, 0)
                .unwrap();
        let account_1 =
            software_account_first_external_transparent_address(WalletNetwork::Main, &seed, 1)
                .unwrap();

        assert!(account_0.starts_with("t1"));
        assert!(account_1.starts_with("t1"));
        assert_ne!(account_0, account_1);
    }

    #[test]
    fn test_software_transparent_address_preview_range_includes_first_external_address() {
        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        let first_external =
            software_account_first_external_transparent_address(WalletNetwork::Main, &seed, 1)
                .unwrap();
        let addresses =
            software_account_transparent_addresses(WalletNetwork::Main, &seed, 1, 2).unwrap();

        assert_eq!(addresses.len(), 4);
        assert_eq!(addresses[0], first_external);
        assert!(addresses.iter().all(|address| address.starts_with("t1")));
        assert_eq!(
            addresses.iter().collect::<HashSet<_>>().len(),
            addresses.len()
        );
    }

    #[test]
    fn test_import_derived_account_at_index_records_zip32_index() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "first").unwrap();
        let (uuid, _address) = import_derived_account_at_index(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            None,
            "third",
            2,
        )
        .unwrap();

        let listed_account = list_accounts(db_path_str, WalletNetwork::Main)
            .unwrap()
            .into_iter()
            .find(|account| account.uuid == uuid)
            .unwrap();
        assert!(listed_account.is_seed_anchor);
        let export_metadata =
            get_account_export_metadata(db_path_str, WalletNetwork::Main, &uuid).unwrap();
        assert_eq!(export_metadata.zip32_account_index, Some(2));
        assert_eq!(export_metadata.hardware_ufvk, None);
        assert_eq!(export_metadata.seed_fingerprint, None);

        let account_id = parse_account_uuid(&uuid).unwrap();
        let db = open_wallet_db_for_read(db_path_str, WalletNetwork::Main).unwrap();
        let account = db.get_account(account_id).unwrap().unwrap();
        let derivation = account.source().key_derivation().unwrap();
        assert_eq!(u32::from(derivation.account_index()), 2);
    }

    #[test]
    fn test_get_address_returns_last_generated_receive_address() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        let (uuid, default_address) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();
        let renewed_address = crate::wallet::sync::get_next_available_address(
            db_path_str,
            WalletNetwork::Main,
            &uuid,
            crate::wallet::sync::AddressRequestKind::Shielded,
        )
        .unwrap();

        assert_ne!(default_address, renewed_address);
        assert_eq!(
            renewed_address,
            get_address_from_db(db_path_str, WalletNetwork::Main, Some(&uuid)).unwrap()
        );
    }

    #[test]
    fn test_reserved_orchard_addresses_are_distinct_without_becoming_current() {
        use zcash_keys::address::Address;

        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let (uuid, current_address) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();
        let reserve_address = || {
            crate::wallet::sync::get_next_available_address(
                db_path_str,
                WalletNetwork::Main,
                &uuid,
                crate::wallet::sync::AddressRequestKind::Orchard,
            )
            .unwrap()
        };
        let first = reserve_address();
        let second = reserve_address();

        assert_ne!(first, second);
        for encoded in [first, second] {
            let address = Address::decode(&WalletNetwork::Main, &encoded).unwrap();
            let Address::Unified(address) = address else {
                panic!("expected a Unified Address");
            };
            assert!(address.has_orchard());
            assert!(!address.has_sapling());
            assert!(!address.has_transparent());
        }
        assert_eq!(
            get_address_from_db(db_path_str, WalletNetwork::Main, Some(&uuid)).unwrap(),
            current_address
        );
    }

    #[test]
    fn test_get_transparent_receive_address_returns_first_unused_external_address() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let (uuid, _) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        let (_, first_external, exposed_before) = external_transparent_address_row(&conn, &uuid, 0);

        let receive_address =
            get_transparent_receive_address_from_db(db_path_str, WalletNetwork::Main, Some(&uuid))
                .unwrap();
        let (_, _, exposed_after) = external_transparent_address_row(&conn, &uuid, 0);

        assert_eq!(receive_address, first_external);
        assert_eq!(exposed_after, exposed_before);
    }

    #[test]
    fn test_get_transparent_receive_address_skips_received_external_address() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let (uuid, _) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        conn.execute("PRAGMA foreign_keys = ON", []).unwrap();
        let (first_id, first_external, _) = external_transparent_address_row(&conn, &uuid, 0);
        let (_, second_external, second_exposed_before) =
            external_transparent_address_row(&conn, &uuid, 1);

        mark_transparent_address_received(&conn, &uuid, first_id, &first_external, 1);

        let receive_address =
            get_transparent_receive_address_from_db(db_path_str, WalletNetwork::Main, Some(&uuid))
                .unwrap();
        let (_, _, second_exposed_after) = external_transparent_address_row(&conn, &uuid, 1);

        assert_eq!(receive_address, second_external);
        assert_eq!(second_exposed_after, second_exposed_before);
    }

    #[test]
    fn test_get_recent_transparent_receive_addresses_walks_down_from_current_receive() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let (uuid, _) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        conn.execute("PRAGMA foreign_keys = ON", []).unwrap();
        let rows = external_transparent_address_rows(&conn, &uuid);
        assert!(rows.len() >= 4);

        mark_transparent_address_received(&conn, &uuid, rows[0].0, &rows[0].1, 1);
        mark_transparent_address_received(&conn, &uuid, rows[1].0, &rows[1].1, 2);

        let recent = get_recent_transparent_receive_addresses_from_db(
            db_path_str,
            WalletNetwork::Main,
            Some(&uuid),
            3,
        )
        .unwrap();

        assert_eq!(
            recent,
            vec![rows[2].1.clone(), rows[1].1.clone(), rows[0].1.clone()]
        );
    }

    #[test]
    fn test_get_recent_transparent_receive_addresses_honors_limit() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let (uuid, _) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        conn.execute("PRAGMA foreign_keys = ON", []).unwrap();
        let rows = external_transparent_address_rows(&conn, &uuid);
        assert!(rows.len() >= 4);
        mark_transparent_address_received(&conn, &uuid, rows[0].0, &rows[0].1, 1);
        mark_transparent_address_received(&conn, &uuid, rows[1].0, &rows[1].1, 2);
        mark_transparent_address_received(&conn, &uuid, rows[2].0, &rows[2].1, 3);

        let recent = get_recent_transparent_receive_addresses_from_db(
            db_path_str,
            WalletNetwork::Main,
            Some(&uuid),
            2,
        )
        .unwrap();

        assert_eq!(recent, vec![rows[3].1.clone(), rows[2].1.clone()]);
    }

    #[test]
    fn test_get_transparent_receive_address_does_not_return_internal_or_ephemeral() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let (uuid, _) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        conn.execute("PRAGMA foreign_keys = ON", []).unwrap();
        let account_id = account_row_id(&conn, &uuid);
        let non_external_count: i64 = conn
            .query_row(
                r#"
                SELECT COUNT(*)
                FROM addresses
                WHERE account_id = ?1
                  AND key_scope IN (1, 2)
                  AND cached_transparent_receiver_address IS NOT NULL
                "#,
                rusqlite::params![account_id],
                |row| row.get(0),
            )
            .unwrap();
        assert!(non_external_count > 0);

        let external_rows = external_transparent_address_rows(&conn, &uuid);
        assert!(!external_rows.is_empty());
        for (index, (address_id, address)) in external_rows.iter().enumerate() {
            mark_transparent_address_received(&conn, &uuid, *address_id, address, index as u32);
        }

        let error =
            get_transparent_receive_address_from_db(db_path_str, WalletNetwork::Main, Some(&uuid))
                .unwrap_err();
        assert!(error.contains("No unused external transparent receive address available"));
    }

    #[test]
    fn test_get_next_available_address_rotates_keystone_style_imported_account() {
        use zcash_address::unified::{Encoding, Fvk};
        use zcash_protocol::consensus::NetworkType;

        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let account_index = zip32::AccountId::ZERO;
        let usk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            seed.expose_secret(),
            account_index,
        )
        .unwrap();
        let full_ufvk = usk.to_unified_full_viewing_key();
        let orchard_fvk = full_ufvk.orchard().unwrap().to_bytes();
        let transparent_fvk = full_ufvk
            .transparent()
            .unwrap()
            .serialize()
            .try_into()
            .unwrap();
        let keystone_style_ufvk = crate::wallet::keys::test_legacy_ufvk(vec![
            Fvk::Orchard(orchard_fvk),
            Fvk::P2pkh(transparent_fvk),
        ])
        .unwrap()
        .encode(&NetworkType::Main);
        let seed_fingerprint = SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();

        let (uuid, default_address) = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            "Keystone",
            &keystone_style_ufvk,
            &seed_fingerprint,
            u32::from(account_index),
            None,
            HardwareSignerKind::Keystone,
        )
        .unwrap();
        let listed_account = list_accounts(db_path_str, WalletNetwork::Main)
            .unwrap()
            .into_iter()
            .find(|account| account.uuid == uuid)
            .unwrap();
        assert!(listed_account.is_hardware);
        assert_eq!(
            listed_account.hardware_signer_kind,
            Some(HardwareSignerKind::Keystone)
        );
        let export_metadata =
            get_account_export_metadata(db_path_str, WalletNetwork::Main, &uuid).unwrap();
        assert_eq!(export_metadata.zip32_account_index, Some(0));
        assert_eq!(
            export_metadata.hardware_ufvk.as_deref(),
            Some(keystone_style_ufvk.as_str())
        );
        assert_eq!(
            export_metadata.seed_fingerprint,
            Some(seed_fingerprint.to_vec())
        );

        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();
        let renewed_address = crate::wallet::sync::get_next_available_address(
            db_path_str,
            WalletNetwork::Main,
            &uuid,
            crate::wallet::sync::AddressRequestKind::Shielded,
        )
        .unwrap();
        assert_ne!(default_address, renewed_address);
        assert_eq!(
            renewed_address,
            get_address_from_db(db_path_str, WalletNetwork::Main, Some(&uuid)).unwrap()
        );

        let reserved_address = crate::wallet::sync::get_next_available_address(
            db_path_str,
            WalletNetwork::Main,
            &uuid,
            crate::wallet::sync::AddressRequestKind::Orchard,
        )
        .unwrap();

        assert_ne!(renewed_address, reserved_address);
        assert_eq!(
            renewed_address,
            get_address_from_db(db_path_str, WalletNetwork::Main, Some(&uuid)).unwrap()
        );

        for address in [renewed_address, reserved_address] {
            let za = zcash_address::ZcashAddress::try_from_encoded(&address).unwrap();
            let debug = format!("{:?}", za);
            assert!(debug.contains("Orchard"));
            assert!(!debug.contains("Sapling"));
            assert!(!debug.contains("P2pkh"));
        }
    }

    #[test]
    fn test_list_accounts_preserves_ledger_signer_kind() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let account_index = zip32::AccountId::try_from(7).unwrap();
        let birthday_height = 2_500_000;
        let usk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            seed.expose_secret(),
            account_index,
        )
        .unwrap();
        let ufvk_string = usk
            .to_unified_full_viewing_key()
            .encode(&WalletNetwork::Main)
            .unwrap();
        let seed_fingerprint = SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();

        let (uuid, _) = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            "Ledger",
            &ufvk_string,
            &seed_fingerprint,
            u32::from(account_index),
            Some(birthday_height),
            HardwareSignerKind::Ledger,
        )
        .unwrap();

        let listed = list_accounts(db_path_str, WalletNetwork::Main)
            .unwrap()
            .into_iter()
            .find(|account| account.uuid == uuid)
            .unwrap();
        assert!(listed.is_hardware);
        assert_eq!(
            listed.hardware_signer_kind,
            Some(HardwareSignerKind::Ledger)
        );
        assert_eq!(listed.birthday_height, birthday_height as u32);
        assert_eq!(listed.zip32_account_index, Some(7));

        let signing =
            get_ledger_account_signing_metadata(db_path_str, WalletNetwork::Main, &uuid).unwrap();
        assert_eq!(signing.account_index, 7);
        assert_eq!(signing.seed_fingerprint, seed_fingerprint);
        assert_eq!(
            signing.device_public_key,
            usk.to_unified_full_viewing_key()
                .transparent()
                .unwrap()
                .derive_address_pubkey(
                    transparent::keys::TransparentKeyScope::EXTERNAL,
                    transparent::keys::NonHardenedChildIndex::ZERO,
                )
                .unwrap()
                .serialize()
        );
    }

    #[test]
    fn test_backfill_legacy_hardware_accounts_is_validated_and_idempotent() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let seed_fingerprint = SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();
        let keystone_index = zip32::AccountId::ZERO;
        let ledger_index = zip32::AccountId::try_from(1).unwrap();
        let invalid_index = zip32::AccountId::try_from(2).unwrap();
        let (keystone_uuid, _) = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            "Keystone",
            &hardware_style_ufvk(&seed, keystone_index),
            &seed_fingerprint,
            u32::from(keystone_index),
            Some(2_400_000),
            HardwareSignerKind::Keystone,
        )
        .unwrap();
        let (ledger_uuid, _) = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            "Ledger",
            &hardware_style_ufvk(&seed, ledger_index),
            &seed_fingerprint,
            u32::from(ledger_index),
            Some(2_500_000),
            HardwareSignerKind::Ledger,
        )
        .unwrap();
        let full_ufvk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            seed.expose_secret(),
            invalid_index,
        )
        .unwrap()
        .to_unified_full_viewing_key()
        .encode(&WalletNetwork::Main)
        .unwrap();
        let (invalid_uuid, _) = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            "Full UFVK",
            &full_ufvk,
            &seed_fingerprint,
            u32::from(invalid_index),
            Some(2_600_000),
            HardwareSignerKind::Ledger,
        )
        .unwrap();

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        for uuid in [&keystone_uuid, &ledger_uuid, &invalid_uuid] {
            conn.execute(
                "UPDATE accounts SET key_source = NULL WHERE uuid = ?1",
                rusqlite::params![uuid::Uuid::parse_str(uuid).unwrap().as_bytes().as_slice()],
            )
            .unwrap();
        }
        drop(conn);

        let before = list_accounts(db_path_str, WalletNetwork::Main).unwrap();
        assert!(before.iter().all(|account| !account.is_hardware));

        assert_eq!(
            backfill_legacy_hardware_accounts(
                db_path_str,
                WalletNetwork::Main,
                &[
                    (keystone_uuid.clone(), HardwareSignerKind::Keystone),
                    (ledger_uuid.clone(), HardwareSignerKind::Ledger),
                    (invalid_uuid.clone(), HardwareSignerKind::Ledger),
                    (uuid::Uuid::new_v4().to_string(), HardwareSignerKind::Ledger),
                    ("invalid uuid".to_string(), HardwareSignerKind::Keystone),
                ],
            )
            .unwrap(),
            2
        );
        // Already-migrated keys are not even decoded on a later startup.
        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        conn.execute(
            "UPDATE accounts SET ufvk = 'invalid' WHERE uuid = ?1",
            [uuid::Uuid::parse_str(&keystone_uuid)
                .unwrap()
                .as_bytes()
                .as_slice()],
        )
        .unwrap();
        drop(conn);
        assert_eq!(
            backfill_legacy_hardware_accounts(
                db_path_str,
                WalletNetwork::Main,
                &[
                    (keystone_uuid.clone(), HardwareSignerKind::Ledger),
                    (ledger_uuid.clone(), HardwareSignerKind::Keystone),
                    (invalid_uuid.clone(), HardwareSignerKind::Ledger),
                ],
            )
            .unwrap(),
            0
        );

        let after = list_accounts(db_path_str, WalletNetwork::Main).unwrap();
        let keystone = after
            .iter()
            .find(|account| account.uuid == keystone_uuid)
            .unwrap();
        assert!(keystone.is_hardware);
        assert_eq!(
            keystone.hardware_signer_kind,
            Some(HardwareSignerKind::Keystone)
        );
        assert_eq!(keystone.birthday_height, 2_400_000);
        assert_eq!(keystone.zip32_account_index, Some(0));
        let ledger = after
            .iter()
            .find(|account| account.uuid == ledger_uuid)
            .unwrap();
        assert!(ledger.is_hardware);
        assert_eq!(
            ledger.hardware_signer_kind,
            Some(HardwareSignerKind::Ledger)
        );
        assert_eq!(ledger.birthday_height, 2_500_000);
        assert_eq!(ledger.zip32_account_index, Some(1));
        let invalid = after
            .iter()
            .find(|account| account.uuid == invalid_uuid)
            .unwrap();
        assert!(!invalid.is_hardware);
        assert_eq!(invalid.hardware_signer_kind, None);
    }

    #[test]
    fn test_add_account_duplicate_seed_returns_user_message() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "first").unwrap();

        let error = add_account(db_path_str, WalletNetwork::Main, "duplicate", &seed, None)
            .expect_err("duplicate seed import should fail");

        assert_eq!(error, DUPLICATE_SOFTWARE_ACCOUNT_MESSAGE);
    }

    #[test]
    fn test_import_hardware_duplicate_ufvk_returns_user_message() {
        assert_hardware_duplicate_message(
            HardwareSignerKind::Keystone,
            DUPLICATE_KEYSTONE_ACCOUNT_MESSAGE,
        );
        assert_hardware_duplicate_message(
            HardwareSignerKind::Ledger,
            DUPLICATE_LEDGER_ACCOUNT_MESSAGE,
        );
    }

    fn assert_hardware_duplicate_message(signer: HardwareSignerKind, expected: &str) {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();
        let account_index = zip32::AccountId::ZERO;
        let usk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            seed.expose_secret(),
            account_index,
        )
        .unwrap();
        let ufvk = usk.to_unified_full_viewing_key();
        let ufvk_string = ufvk.encode(&WalletNetwork::Main).unwrap();
        let seed_fingerprint = SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes();

        import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            signer.as_str(),
            &ufvk_string,
            &seed_fingerprint,
            u32::from(account_index),
            None,
            signer,
        )
        .unwrap();

        let error = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            signer.as_str(),
            &ufvk_string,
            &seed_fingerprint,
            u32::from(account_index),
            None,
            signer,
        )
        .expect_err("duplicate hardware UFVK import should fail");

        assert_eq!(error, expected);
    }

    #[test]
    fn test_delete_account_removes_account_from_wallet_db() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let first_phrase = generate_mnemonic();
        let first_seed = mnemonic_to_seed(&first_phrase).unwrap();
        let (first_uuid, first_address) = init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &first_seed,
            None,
            "first",
        )
        .unwrap();

        let second_phrase = generate_mnemonic();
        let second_seed = mnemonic_to_seed(&second_phrase).unwrap();
        let (second_uuid, _) = add_account(
            db_path_str,
            WalletNetwork::Main,
            "second",
            &second_seed,
            None,
        )
        .unwrap();

        assert_eq!(
            list_accounts(db_path_str, WalletNetwork::Main)
                .unwrap()
                .len(),
            2
        );
        let accounts_before_delete = list_accounts(db_path_str, WalletNetwork::Main).unwrap();
        assert!(accounts_before_delete
            .iter()
            .any(|account| account.name == "first" && account.is_seed_anchor));
        assert!(accounts_before_delete
            .iter()
            .any(|account| account.name == "second" && !account.is_seed_anchor));
        delete_account(db_path_str, WalletNetwork::Main, &second_uuid).unwrap();

        let accounts = list_accounts(db_path_str, WalletNetwork::Main).unwrap();
        assert_eq!(accounts.len(), 1);
        assert!(accounts.iter().all(|account| account.uuid != second_uuid));
        assert_eq!(accounts[0].uuid, first_uuid);
        assert_eq!(
            get_address_from_db(db_path_str, WalletNetwork::Main, Some(&accounts[0].uuid)).unwrap(),
            first_address
        );
    }

    #[test]
    fn test_delete_ledger_account_removes_only_its_signed_operations() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let software_seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &software_seed,
            None,
            "software",
        )
        .unwrap();

        let ledger_seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        let account_index = zip32::AccountId::ZERO;
        let ledger_ufvk = UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            ledger_seed.expose_secret(),
            account_index,
        )
        .unwrap()
        .to_unified_full_viewing_key()
        .encode(&WalletNetwork::Main)
        .unwrap();
        let seed_fingerprint = SeedFingerprint::from_seed(ledger_seed.expose_secret())
            .unwrap()
            .to_bytes();
        let (ledger_uuid, _) = import_hardware_account(
            db_path_str,
            WalletNetwork::Main,
            "Ledger",
            &ledger_ufvk,
            &seed_fingerprint,
            u32::from(account_index),
            None,
            HardwareSignerKind::Ledger,
        )
        .unwrap();

        let other_account_uuid = uuid::Uuid::new_v4().to_string();
        {
            let conn = rusqlite::Connection::open(db_path_str).unwrap();
            conn.execute(
                "INSERT INTO vizor_ledger_signed_operations
                     (network, operation_id, account_uuid, kind, proof_pczt, signature_pczt,
                      state, created_at_ms, updated_at_ms)
                 VALUES
                     ('main', 'op-1', ?1, 'send', x'00', x'00', 'signed_pending_broadcast', 0, 0),
                     ('main', 'op-2', ?2, 'send', x'00', x'00', 'signed_pending_broadcast', 0, 0),
                     ('test', 'op-3', ?1, 'send', x'00', x'00', 'signed_pending_broadcast', 0, 0)",
                rusqlite::params![ledger_uuid, other_account_uuid],
            )
            .unwrap();
        }

        delete_account(db_path_str, WalletNetwork::Main, &ledger_uuid).unwrap();

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        let remaining: Vec<(String, String)> = conn
            .prepare(
                "SELECT network, account_uuid FROM vizor_ledger_signed_operations
                 ORDER BY network, account_uuid",
            )
            .unwrap()
            .query_map([], |row| Ok((row.get(0)?, row.get(1)?)))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
        assert_eq!(
            remaining,
            vec![
                ("main".to_string(), other_account_uuid),
                ("test".to_string(), ledger_uuid),
            ]
        );
    }

    // --- VZR-89: orphaned scan-range pruning -------------------------------

    fn scan_min_birthday(db_path: &str) -> i64 {
        let conn = rusqlite::Connection::open(db_path).unwrap();
        conn.query_row("SELECT MIN(birthday_height) FROM accounts", [], |r| {
            r.get(0)
        })
        .unwrap()
    }

    fn pending_scan_coverage_below(db_path: &str, height: i64) -> bool {
        let conn = rusqlite::Connection::open(db_path).unwrap();
        conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM scan_queue \
             WHERE block_range_start < :h AND priority > 10)",
            named_params![":h": height],
            |r| r.get(0),
        )
        .unwrap()
    }

    fn pending_scan_coverage_at_or_above(db_path: &str, height: i64) -> bool {
        let conn = rusqlite::Connection::open(db_path).unwrap();
        conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM scan_queue \
             WHERE block_range_end > :h AND priority > 10)",
            named_params![":h": height],
            |r| r.get(0),
        )
        .unwrap()
    }

    /// Reproduces the issue #272 / VZR-89 sequence end-to-end: an existing
    /// recent-birthday wallet, an additional import with an old (Sapling
    /// activation) birthday that force-rescans the whole chain, then deletion
    /// of that import. After deletion no pending scan range may remain below the
    /// surviving account's birthday, while its own near-tip range is preserved.
    #[test]
    fn test_delete_account_prunes_orphaned_scan_ranges_below_birthday() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let existing_seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &existing_seed,
            Some(2_400_000),
            "existing",
        )
        .unwrap();
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();

        // Capture the surviving account's birthday BEFORE the import: this is
        // the threshold the orphan must end up below. (MIN(birthday) read after
        // the import would include the imported account's old birthday.)
        let surviving_birthday = scan_min_birthday(db_path_str);

        let imported_seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        let (imported_uuid, _) = add_account(
            db_path_str,
            WalletNetwork::Main,
            "imported-old",
            &imported_seed,
            Some(419_200),
        )
        .unwrap();

        // Sanity: importing the old-birthday account force-rescanned the chain,
        // queuing pending (Historic) coverage below the surviving birthday.
        assert!(
            pending_scan_coverage_below(db_path_str, surviving_birthday),
            "old-birthday import should queue a historical range below the existing birthday",
        );

        delete_account(db_path_str, WalletNetwork::Main, &imported_uuid).unwrap();

        assert!(
            !pending_scan_coverage_below(db_path_str, surviving_birthday),
            "deleting the old-birthday account must prune the orphaned historical scan range",
        );
        assert!(
            pending_scan_coverage_at_or_above(db_path_str, surviving_birthday),
            "the surviving account's own near-tip scan range must be preserved",
        );
    }

    /// Directly exercises the standalone rescue used at sync start: a wallet
    /// already stuck by a pre-fix deletion (orphaned pending ranges injected
    /// below the birthday, including one straddling range) is healed by
    /// `prune_orphaned_scan_ranges`, and the pass is idempotent.
    #[test]
    fn test_prune_orphaned_scan_ranges_rescues_stuck_wallet_and_splits_straddling() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            Some(2_400_000),
            "existing",
        )
        .unwrap();
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();

        let min_birthday = scan_min_birthday(db_path_str);
        let below_start = min_birthday - 2_000_000;
        let below_end = min_birthday - 1_000_000;
        let straddle_end = min_birthday + 50_000;
        let tip_end = min_birthday + 100_000;

        // Simulate the leftover stuck state explicitly so the test does not
        // depend on the on-delete pruning: a fully-below Historic orphan, a
        // Historic range straddling the birthday, and a legitimate near-tip
        // ChainTip range above the birthday.
        {
            let conn = rusqlite::Connection::open(db_path_str).unwrap();
            conn.execute("DELETE FROM scan_queue", []).unwrap();
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (:s, :e, 20)",
                named_params![":s": below_start, ":e": below_end],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (:s, :e, 20)",
                named_params![":s": below_end, ":e": straddle_end],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (:s, :e, 50)",
                named_params![":s": straddle_end, ":e": tip_end],
            )
            .unwrap();
        }

        let demoted = prune_orphaned_scan_ranges(db_path_str).unwrap();
        assert!(
            demoted >= 1,
            "expected to demote at least the straddling range"
        );

        // Rescue: nothing pending remains below the birthday.
        assert!(!pending_scan_coverage_below(db_path_str, min_birthday));

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        // Straddling range split: [birthday, straddle_end) preserved as Historic.
        let upper_kept: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM scan_queue \
                 WHERE block_range_start = :b AND block_range_end = :e AND priority = 20)",
                named_params![":b": min_birthday, ":e": straddle_end],
                |r| r.get(0),
            )
            .unwrap();
        assert!(upper_kept, "split must keep [birthday, end) as Historic");
        // ...and its below-birthday remainder became Ignored.
        let lower_ignored: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM scan_queue \
                 WHERE block_range_start = :s AND block_range_end = :b AND priority = 0)",
                named_params![":s": below_end, ":b": min_birthday],
                |r| r.get(0),
            )
            .unwrap();
        assert!(
            lower_ignored,
            "split must Ignore the [start, birthday) remainder"
        );
        // Near-tip range above the birthday is untouched.
        let tip_untouched: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM scan_queue \
                 WHERE block_range_start = :s AND block_range_end = :e AND priority = 50)",
                named_params![":s": straddle_end, ":e": tip_end],
                |r| r.get(0),
            )
            .unwrap();
        assert!(tip_untouched, "ranges above the birthday must be preserved");
        drop(conn);

        // Idempotent: a second pass demotes nothing.
        assert_eq!(prune_orphaned_scan_ranges(db_path_str).unwrap(), 0);
    }

    fn scan_queue_snapshot(db_path: &str) -> Vec<(i64, i64, i64)> {
        let conn = rusqlite::Connection::open(db_path).unwrap();
        let mut stmt = conn
            .prepare(
                "SELECT block_range_start, block_range_end, priority \
                 FROM scan_queue ORDER BY block_range_start",
            )
            .unwrap();
        let rows = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .unwrap();
        rows.map(|r| r.unwrap()).collect()
    }

    /// The prune must be a strict no-op on a healthy, librustzcash-produced
    /// wallet (one that never imported+deleted an old-birthday account): its
    /// sub-birthday range is already `Ignored`, so nothing is pending below the
    /// birthday. This pins the docstring's "no-op for healthy wallets" contract
    /// directly, since the prune runs on every sync start for every user.
    #[test]
    fn test_prune_orphaned_scan_ranges_is_noop_on_healthy_wallet() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            Some(2_400_000),
            "healthy",
        )
        .unwrap();
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();

        let before = scan_queue_snapshot(db_path_str);
        let demoted = prune_orphaned_scan_ranges(db_path_str).unwrap();
        let after = scan_queue_snapshot(db_path_str);

        assert_eq!(
            demoted, 0,
            "a healthy wallet has no pending coverage below its birthday to demote",
        );
        assert_eq!(
            before, after,
            "scan_queue must be byte-for-byte unchanged on a healthy wallet",
        );
    }

    fn lowest_scanned_range_start(db_path: &str) -> Option<i64> {
        let conn = rusqlite::Connection::open(db_path).unwrap();
        conn.query_row(
            "SELECT block_range_start FROM scan_queue \
             WHERE priority = 10 ORDER BY block_range_start ASC LIMIT 1",
            [],
            |r| r.get(0),
        )
        .optional()
        .unwrap()
    }

    /// Regression for the real-device failure: a deleted old-birthday account
    /// that was only PARTIALLY synced leaves a `Scanned` range below the
    /// surviving account's birthday. The prune must demote that leftover
    /// `Scanned` range to `Ignored` too — otherwise librustzcash's
    /// `block_fully_scanned` keys off it (first Scanned range) and, with the
    /// Ignored gap the prune creates above it, pins the fully-scanned height
    /// there forever, blocking sync completion
    /// ("fully scanned height N below wallet DB chain tip").
    #[test]
    fn test_prune_orphaned_scan_ranges_demotes_leftover_scanned_below_birthday() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            Some(2_400_000),
            "surviving",
        )
        .unwrap();
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();

        let birthday = scan_min_birthday(db_path_str);

        // Reproduce the post-delete state from a partially-synced old-birthday
        // import: a leftover Scanned range below the birthday, plus a Historic
        // remainder that straddles the birthday.
        {
            let conn = rusqlite::Connection::open(db_path_str).unwrap();
            conn.execute("DELETE FROM scan_queue", []).unwrap();
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (419200, 746400, 10)", // Scanned, fully below birthday
                [],
            )
            .unwrap();
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (746400, 2500001, 20)", // Historic, straddles the birthday
                [],
            )
            .unwrap();
        }

        // Before the fix this leftover Scanned range was left in place.
        assert_eq!(lowest_scanned_range_start(db_path_str), Some(419200));

        let demoted = prune_orphaned_scan_ranges(db_path_str).unwrap();
        assert!(demoted >= 1);

        // KEY: no Scanned range may remain below the birthday — otherwise
        // block_fully_scanned would pin the fully-scanned height to its end.
        match lowest_scanned_range_start(db_path_str) {
            None => {}
            Some(start) => assert!(
                start >= birthday,
                "a Scanned range must not remain below the birthday (found start {start} < {birthday})",
            ),
        }
        // The whole sub-birthday region is now Ignored; no pending coverage below.
        assert!(!pending_scan_coverage_below(db_path_str, birthday));
        // The straddle's at/above-birthday portion is preserved as pending.
        assert!(pending_scan_coverage_at_or_above(db_path_str, birthday));

        // Idempotent.
        assert_eq!(prune_orphaned_scan_ranges(db_path_str).unwrap(), 0);
    }

    /// Adversarial probe for state S14: the single straddling range is a
    /// HIGH-priority range (FoundNote=40), not Historic/Scanned. This exercises
    /// the load-bearing split-vs-demote dispatch on the straddler: the straddle
    /// SELECT uses `priority > Ignored`, so FoundNote must be caught by the
    /// split (preserving the above-birthday FoundNote coverage the survivor
    /// still needs), NOT blanket-demoted (which would Ignore a real note-bearing
    /// range above the birthday). The below-birthday remainder — a note-discovery
    /// hint that belonged only to the deleted account — is correctly Ignored.
    #[test]
    fn test_prune_splits_high_priority_foundnote_straddler_preserving_above_birthday() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            Some(2_400_000),
            "surviving",
        )
        .unwrap();
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();

        let birthday = scan_min_birthday(db_path_str);
        let straddle_start = birthday - 50_000;
        let straddle_end = birthday + 50_000; // B + x, x = 50_000

        // State S14: a single FoundNote (priority 40) range straddling the
        // birthday and NO leftover Scanned range. (A note straddling B could be
        // queued by OpenAdjacent/FoundNote propagation or a Verify lookahead
        // belonging to the now-deleted old-birthday account.)
        {
            let conn = rusqlite::Connection::open(db_path_str).unwrap();
            conn.execute("DELETE FROM scan_queue", []).unwrap();
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (:s, :e, 40)",
                named_params![":s": straddle_start, ":e": straddle_end],
            )
            .unwrap();
        }

        let demoted = prune_orphaned_scan_ranges(db_path_str).unwrap();
        assert_eq!(demoted, 1, "the straddler split counts exactly once");

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        // EXACT post-prune scan_queue: [straddle_start, B) pri=0, [B, B+x) pri=40.
        let rows: Vec<(i64, i64, i64)> = conn
            .prepare(
                "SELECT block_range_start, block_range_end, priority \
                 FROM scan_queue ORDER BY block_range_start ASC",
            )
            .unwrap()
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .unwrap()
            .map(|r| r.unwrap())
            .collect();
        assert_eq!(
            rows,
            vec![
                (straddle_start, birthday, 0), // below-B remainder -> Ignored
                (birthday, straddle_end, 40),  // at/above-B portion -> FoundNote kept
            ],
            "split must demote only the below-birthday remainder and preserve \
             the high-priority FoundNote coverage at/above the birthday",
        );

        // The above-birthday FoundNote portion must NOT have been blanket-demoted:
        // it is the survivor's real note-discovery work and must remain pending.
        assert!(
            pending_scan_coverage_at_or_above(db_path_str, birthday),
            "the FoundNote portion above the birthday must survive as pending",
        );
        // No pending coverage below the birthday (the deleted account's hint is gone).
        assert!(!pending_scan_coverage_below(db_path_str, birthday));
        // No Scanned range below the birthday => block_fully_scanned will not be
        // pinned to a stale low height (it returns None here, summary falls back
        // to birthday-1, and the FoundNote range remains as legitimate work).
        match lowest_scanned_range_start(db_path_str) {
            None => {}
            Some(start) => assert!(start >= birthday),
        }

        // Idempotent: a second pass changes nothing.
        assert_eq!(prune_orphaned_scan_ranges(db_path_str).unwrap(), 0);
    }

    /// State S7 — the exact real-device VZR-89 shape: a deleted lower-birthday
    /// (Imported) account that synced PAST the surviving (higher) birthday before
    /// deletion leaves a `Scanned` range that STRADDLES the risen birthday. The
    /// split must keep `[B, end)` as `Scanned` (real blocks back it) and Ignore
    /// only `[start, B)`, so the lowest `Scanned` range starts at/above the
    /// birthday and `block_fully_scanned` is not pinned below it. Distinct from
    /// the FoundNote straddler test: here the kept upper half is `Scanned` — the
    /// exact priority `block_fully_scanned` keys off.
    #[test]
    fn test_prune_splits_scanned_straddler_keeps_upper_half_scanned() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            Some(2_400_000),
            "surviving",
        )
        .unwrap();
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();

        let birthday = scan_min_birthday(db_path_str);
        let straddle_start = birthday - 1_000_000; // below B
        let straddle_end = birthday + 30_000; // above B

        {
            let conn = rusqlite::Connection::open(db_path_str).unwrap();
            conn.execute("DELETE FROM scan_queue", []).unwrap();
            // Scanned range straddling the risen birthday.
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (:s, :e, 10)",
                named_params![":s": straddle_start, ":e": straddle_end],
            )
            .unwrap();
            // Pending remainder up to the tip (legitimate work above the birthday).
            conn.execute(
                "INSERT INTO scan_queue (block_range_start, block_range_end, priority) \
                 VALUES (:s, 2500001, 20)",
                named_params![":s": straddle_end],
            )
            .unwrap();
        }

        // Before the fix the lowest Scanned range started below the birthday.
        assert_eq!(
            lowest_scanned_range_start(db_path_str),
            Some(straddle_start)
        );

        let demoted = prune_orphaned_scan_ranges(db_path_str).unwrap();
        assert!(demoted >= 1);

        let conn = rusqlite::Connection::open(db_path_str).unwrap();
        // [B, straddle_end) stays Scanned ...
        let upper_scanned: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM scan_queue \
                 WHERE block_range_start = :b AND block_range_end = :e AND priority = 10)",
                named_params![":b": birthday, ":e": straddle_end],
                |r| r.get(0),
            )
            .unwrap();
        assert!(
            upper_scanned,
            "the split must keep [birthday, end) as Scanned"
        );
        // ... and [start, B) became Ignored.
        let lower_ignored: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM scan_queue \
                 WHERE block_range_start = :s AND block_range_end = :b AND priority = 0)",
                named_params![":s": straddle_start, ":b": birthday],
                |r| r.get(0),
            )
            .unwrap();
        assert!(
            lower_ignored,
            "the below-birthday half of the Scanned straddler must be Ignored",
        );
        drop(conn);

        // KEY: no Scanned range remains below the birthday, so block_fully_scanned
        // keys off [B, end) rather than a stale low height.
        assert!(lowest_scanned_range_start(db_path_str).unwrap() >= birthday);
        assert!(!pending_scan_coverage_below(db_path_str, birthday));
        assert!(pending_scan_coverage_at_or_above(db_path_str, birthday));

        // Idempotent.
        assert_eq!(prune_orphaned_scan_ranges(db_path_str).unwrap(), 0);
    }

    /// Codex follow-up: proves the rescue prune must run AFTER `update_chain_tip`.
    /// When the blocks table's `max_scanned` sits BELOW the surviving birthday
    /// (a deleted account that synced only a low region left a scanned block
    /// there), librustzcash's `update_chain_tip` anchors new ranges at
    /// `max_scanned + 1` WITHOUT clamping to the birthday, so it re-creates
    /// sub-birthday pending work. A prune that ran only before `update_chain_tip`
    /// would miss it; the prune run afterwards demotes it.
    #[test]
    fn test_prune_cleans_subbirthday_range_recreated_by_update_chain_tip() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            Some(2_400_000),
            "survivor",
        )
        .unwrap();
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();
        let birthday = scan_min_birthday(db_path_str);

        // Simulate a deleted account's leftover scanned block BELOW the birthday:
        // a single blocks-table row at 746399 makes max_scanned < birthday.
        {
            let conn = rusqlite::Connection::open(db_path_str).unwrap();
            conn.execute(
                "INSERT INTO blocks (height, hash, time, sapling_tree) \
                 VALUES (746399, X'00', 0, X'')",
                [],
            )
            .unwrap();
        }

        // Re-run update_chain_tip (as the sync does). With max_scanned (746399)
        // below the birthday, it re-creates sub-birthday pending work anchored at
        // max_scanned + 1, NOT clamped to the birthday.
        crate::wallet::sync::update_chain_tip(db_path_str, WalletNetwork::Main, 2_500_000).unwrap();
        assert!(
            pending_scan_coverage_below(db_path_str, birthday),
            "update_chain_tip should re-create sub-birthday pending work from max_scanned+1",
        );

        // The rescue prune, run AFTER update_chain_tip, must demote it.
        prune_orphaned_scan_ranges(db_path_str).unwrap();
        assert!(
            !pending_scan_coverage_below(db_path_str, birthday),
            "prune after update_chain_tip must demote the re-created sub-birthday range",
        );
        assert!(pending_scan_coverage_at_or_above(db_path_str, birthday));
    }

    #[test]
    fn test_delete_account_handles_internal_sent_note_to_deleted_account() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let first_phrase = generate_mnemonic();
        let first_seed = mnemonic_to_seed(&first_phrase).unwrap();
        let (first_uuid, _) = init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &first_seed,
            None,
            "first",
        )
        .unwrap();

        let second_phrase = generate_mnemonic();
        let second_seed = mnemonic_to_seed(&second_phrase).unwrap();
        let (second_uuid, _) = add_account(
            db_path_str,
            WalletNetwork::Main,
            "second",
            &second_seed,
            None,
        )
        .unwrap();

        seed_internal_sent_note_to_account(db_path_str, &first_uuid, &second_uuid);

        delete_account(db_path_str, WalletNetwork::Main, &second_uuid).unwrap();

        let accounts = list_accounts(db_path_str, WalletNetwork::Main).unwrap();
        assert_eq!(accounts.len(), 1);
        assert!(accounts.iter().all(|account| account.uuid != second_uuid));
        assert_internal_sent_note_rewritten(db_path_str);
    }

    #[test]
    fn test_delete_account_allows_last_seed_anchor_with_remaining_accounts() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let first_phrase = generate_mnemonic();
        let first_seed = mnemonic_to_seed(&first_phrase).unwrap();
        let (first_uuid, _) = init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &first_seed,
            None,
            "first",
        )
        .unwrap();

        let second_phrase = generate_mnemonic();
        let second_seed = mnemonic_to_seed(&second_phrase).unwrap();
        add_account(
            db_path_str,
            WalletNetwork::Main,
            "second",
            &second_seed,
            None,
        )
        .unwrap();

        delete_account(db_path_str, WalletNetwork::Main, &first_uuid).unwrap();

        let accounts = list_accounts(db_path_str, WalletNetwork::Main).unwrap();
        assert_eq!(accounts.len(), 1);
        assert!(accounts.iter().all(|account| account.uuid != first_uuid));
        assert!(accounts.iter().all(|account| !account.is_seed_anchor));
    }

    fn seed_internal_sent_note_to_account(db_path: &str, from_uuid: &str, to_uuid: &str) {
        let conn = rusqlite::Connection::open(db_path).unwrap();
        conn.execute("PRAGMA foreign_keys = ON", []).unwrap();

        let from_account_id = account_row_id(&conn, from_uuid);
        let to_account_id = account_row_id(&conn, to_uuid);
        let funding_txid = vec![0xCD_u8; 32];
        conn.execute(
            "INSERT INTO transactions (txid, mined_height, min_observed_height)
             VALUES (?1, ?2, ?2)",
            rusqlite::params![funding_txid, 9_i64],
        )
        .unwrap();
        let funding_transaction_id = conn.last_insert_rowid();

        conn.execute(
            "INSERT INTO sapling_received_notes (
                 transaction_id, output_index, account_id, diversifier, value,
                 rcm, is_change
             ) VALUES (?1, 0, ?2, x'01', 2000, x'01', 0)",
            rusqlite::params![funding_transaction_id, from_account_id],
        )
        .unwrap();
        let from_received_note_id = conn.last_insert_rowid();

        let txid = vec![0xAB_u8; 32];
        conn.execute(
            "INSERT INTO transactions (txid, mined_height, min_observed_height)
             VALUES (?1, ?2, ?2)",
            rusqlite::params![txid, 10_i64],
        )
        .unwrap();
        let transaction_id = conn.last_insert_rowid();

        conn.execute(
            "INSERT INTO sapling_received_note_spends (
                 sapling_received_note_id, transaction_id
             ) VALUES (?1, ?2)",
            rusqlite::params![from_received_note_id, transaction_id],
        )
        .unwrap();

        conn.execute(
            "INSERT INTO addresses (account_id, key_scope, address, receiver_flags)
             VALUES (?1, -1, ?2, 0)",
            rusqlite::params![to_account_id, "u1internalrecipient"],
        )
        .unwrap();
        let address_id = conn.last_insert_rowid();

        conn.execute(
            "INSERT INTO sapling_received_notes (
                 transaction_id, output_index, account_id, diversifier, value,
                 rcm, is_change, address_id
             ) VALUES (?1, 0, ?2, x'00', 1000, x'00', 0, ?3)",
            rusqlite::params![transaction_id, to_account_id, address_id],
        )
        .unwrap();

        conn.execute(
            "INSERT INTO sent_notes (
                 transaction_id, output_pool, output_index, from_account_id,
                 to_account_id, value
             ) VALUES (?1, 2, 0, ?2, ?3, 1000)",
            rusqlite::params![transaction_id, from_account_id, to_account_id],
        )
        .unwrap();
    }

    fn assert_internal_sent_note_rewritten(db_path: &str) {
        let conn = rusqlite::Connection::open(db_path).unwrap();
        let sent_note_count: i64 = conn
            .query_row("SELECT COUNT(*) FROM sent_notes", [], |row| row.get(0))
            .unwrap();
        assert_eq!(sent_note_count, 1);

        let (to_address, to_account_id): (Option<String>, Option<i64>) = conn
            .query_row(
                "SELECT to_address, to_account_id FROM sent_notes",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .unwrap();
        assert_eq!(to_address.as_deref(), Some("u1internalrecipient"));
        assert_eq!(to_account_id, None);
    }

    fn account_row_id(conn: &rusqlite::Connection, account_uuid: &str) -> i64 {
        let uuid = uuid::Uuid::parse_str(account_uuid).unwrap();
        conn.query_row(
            "SELECT id FROM accounts WHERE uuid = ?1",
            rusqlite::params![uuid.as_bytes().as_slice()],
            |row| row.get(0),
        )
        .unwrap()
    }

    fn external_transparent_address_row(
        conn: &rusqlite::Connection,
        account_uuid: &str,
        child_index: i64,
    ) -> (i64, String, Option<i64>) {
        let account_id = account_row_id(conn, account_uuid);
        conn.query_row(
            r#"
            SELECT id, cached_transparent_receiver_address, exposed_at_height
            FROM addresses
            WHERE account_id = ?1
              AND key_scope = ?2
              AND transparent_child_index = ?3
              AND cached_transparent_receiver_address IS NOT NULL
            "#,
            rusqlite::params![account_id, TRANSPARENT_EXTERNAL_KEY_SCOPE, child_index],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .unwrap()
    }

    fn external_transparent_address_rows(
        conn: &rusqlite::Connection,
        account_uuid: &str,
    ) -> Vec<(i64, String)> {
        let account_id = account_row_id(conn, account_uuid);
        let mut stmt = conn
            .prepare(
                r#"
                SELECT id, cached_transparent_receiver_address
                FROM addresses
                WHERE account_id = ?1
                  AND key_scope = ?2
                  AND transparent_child_index IS NOT NULL
                  AND cached_transparent_receiver_address IS NOT NULL
                ORDER BY transparent_child_index ASC
                "#,
            )
            .unwrap();
        stmt.query_map(
            rusqlite::params![account_id, TRANSPARENT_EXTERNAL_KEY_SCOPE],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .unwrap()
        .map(Result::unwrap)
        .collect()
    }

    fn mark_transparent_address_received(
        conn: &rusqlite::Connection,
        account_uuid: &str,
        address_id: i64,
        address: &str,
        tx_suffix: u32,
    ) {
        let account_id = account_row_id(conn, account_uuid);
        let mut txid = vec![0_u8; 32];
        txid[0] = 0xAB;
        txid[28..32].copy_from_slice(&tx_suffix.to_be_bytes());
        let height = 10_i64 + i64::from(tx_suffix);

        conn.execute(
            "INSERT INTO transactions (txid, mined_height, min_observed_height)
             VALUES (?1, ?2, ?2)",
            rusqlite::params![txid, height],
        )
        .unwrap();
        let transaction_id = conn.last_insert_rowid();

        conn.execute(
            "INSERT INTO transparent_received_outputs (
                 transaction_id, output_index, account_id, address, script,
                 value_zat, max_observed_unspent_height, address_id
             ) VALUES (?1, 0, ?2, ?3, x'51', 1000, ?4, ?5)",
            rusqlite::params![transaction_id, account_id, address, height, address_id],
        )
        .unwrap();
    }

    #[test]
    fn voting_and_vizor_read_the_same_funded_wallet() {
        // Voting reads the wallet with its own release of the wallet libraries.
        use zcash_voting::backend::zcash_client_backend::data_api::WalletRead as _;
        use zcash_voting::{SqliteWalletDbOpener, WalletDbOpener};

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        let (uuid, _) =
            init_db_and_create_account(path, WalletNetwork::Regtest, &seed, None, "Regtest")
                .unwrap();
        open_wallet_db_for_mutation(path, WalletNetwork::Regtest)
            .unwrap()
            .update_chain_tip(11.into())
            .unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        let (id, address, _) = external_transparent_address_row(&conn, &uuid, 0);
        mark_transparent_address_received(&conn, &uuid, id, &address, 1);
        drop(conn);

        let voting = SqliteWalletDbOpener::new(path, zcash_voting::Network::Regtest)
            .open_for_read()
            .unwrap();
        let wallet = open_wallet_db_for_read(path, WalletNetwork::Regtest).unwrap();
        let mut txid = [0u8; 32];
        txid[0] = 0xab;
        txid[31] = 1;
        let accounts = voting.get_account_ids().unwrap();
        assert_eq!(
            accounts
                .iter()
                .map(|id| id.expose_uuid())
                .collect::<Vec<_>>(),
            vec![parse_account_uuid(&uuid).unwrap().expose_uuid()]
        );
        let height = wallet
            .get_tx_height(zcash_primitives::transaction::TxId::from_bytes(txid))
            .unwrap();
        assert_eq!(height, Some(11.into()));
        let voting_height = voting
            .get_tx_height(
                zcash_voting::backend::zcash_primitives::transaction::TxId::from_bytes(txid),
            )
            .unwrap();
        assert_eq!(voting_height.map(u32::from), height.map(u32::from));
    }

    #[test]
    fn test_create_testnet_wallet() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        let (_, address) =
            init_db_and_create_account(db_path_str, WalletNetwork::Test, &seed, None, "test")
                .unwrap();

        assert!(
            address.starts_with("utest1"),
            "Expected utest1 prefix, got: {address}"
        );
    }

    #[test]
    fn test_deterministic_address_from_same_seed() {
        let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art";
        let seed = mnemonic_to_seed(phrase).unwrap();

        let temp1 = tempfile::tempdir().unwrap();
        let db1 = temp1.path().join("wallet.db");
        let (_, addr1) = init_db_and_create_account(
            db1.to_str().unwrap(),
            WalletNetwork::Main,
            &seed,
            None,
            "test",
        )
        .unwrap();

        let temp2 = tempfile::tempdir().unwrap();
        let db2 = temp2.path().join("wallet.db");
        let (_, addr2) = init_db_and_create_account(
            db2.to_str().unwrap(),
            WalletNetwork::Main,
            &seed,
            None,
            "test",
        )
        .unwrap();

        assert_eq!(addr1, addr2, "Same seed should produce same address");
    }

    #[test]
    fn test_list_accounts_does_not_decode_viewing_keys() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let seed = mnemonic_to_seed(&generate_mnemonic()).unwrap();
        let (uuid, _) =
            init_db_and_create_account(path, WalletNetwork::Main, &seed, None, "test").unwrap();
        let conn = rusqlite::Connection::open(path).unwrap();
        conn.execute("UPDATE accounts SET ufvk = 'not-a-viewing-key'", [])
            .unwrap();
        let listed = list_accounts(path, WalletNetwork::Main).unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].uuid, uuid);
        assert!(listed[0].is_seed_anchor);
        assert_eq!(listed[0].zip32_account_index, Some(0));
        assert!(get_address_from_db(path, WalletNetwork::Main, Some(&uuid)).is_err());
    }

    #[test]
    fn test_startup_metadata_and_cache_reads_with_many_accounts() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let mut conn = rusqlite::Connection::open(path).unwrap();
        // Deliberately omit viewing keys and address tables: listing must not
        // depend on either. This measures only our startup SQL, not full unlock.
        conn.execute_batch(
            "CREATE TABLE accounts (
            id INTEGER PRIMARY KEY, uuid BLOB UNIQUE, name TEXT,
            birthday_height INTEGER, account_kind INTEGER, key_source TEXT,
            hd_account_index INTEGER, has_spend_key INTEGER)",
        )
        .unwrap();
        let first = uuid::Uuid::new_v4();
        let mut inserted = 0;
        for count in [1, 10, 100, 1000] {
            let tx = conn.transaction().unwrap();
            for i in inserted..count {
                let uuid = if i == 0 { first } else { uuid::Uuid::new_v4() };
                tx.execute(
                    "INSERT INTO accounts VALUES (?1, ?2, 'Account', 3000000, ?3, NULL, 0, 1)",
                    rusqlite::params![
                        i + 1,
                        uuid.as_bytes().as_slice(),
                        if i == 0 { 0 } else { 1 }
                    ],
                )
                .unwrap();
            }
            tx.commit().unwrap();
            inserted = count;
            crate::wallet::balance_cache::save(path, "main", &first.to_string(), "snapshot")
                .unwrap();
            let start = std::time::Instant::now();
            for _ in 0..20 {
                let accounts = list_accounts(path, WalletNetwork::Main).unwrap();
                assert_eq!(accounts.len(), count as usize);
                assert_eq!(accounts[0].uuid, first.to_string());
            }
            let metadata_us = start.elapsed().as_micros() / 20;
            let start = std::time::Instant::now();
            for _ in 0..20 {
                assert_eq!(
                    crate::wallet::balance_cache::load(path, "main", &first.to_string())
                        .unwrap()
                        .as_deref(),
                    Some("snapshot")
                );
            }
            eprintln!("startup SQL fixture: accounts={count}, metadata_mean_us={metadata_us}, cache_mean_us={}", start.elapsed().as_micros() / 20);
        }
    }

    #[test]
    fn test_receive_address_is_orchard_only() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();

        let phrase = generate_mnemonic();
        let seed = mnemonic_to_seed(&phrase).unwrap();

        let (_, address) =
            init_db_and_create_account(db_path_str, WalletNetwork::Main, &seed, None, "test")
                .unwrap();
        let listed_account = list_accounts(db_path_str, WalletNetwork::Main)
            .unwrap()
            .into_iter()
            .next()
            .unwrap();
        assert!(!listed_account.is_hardware);

        // Decode and verify receiver types
        let za = zcash_address::ZcashAddress::try_from_encoded(&address).unwrap();
        let debug = format!("{:?}", za);
        assert!(
            debug.contains("Orchard"),
            "UA should contain Orchard receiver"
        );
        assert!(
            !debug.contains("Sapling"),
            "UA should NOT contain Sapling receiver"
        );
        assert!(
            !debug.contains("P2pkh"),
            "UA should NOT contain transparent receiver"
        );

        assert_eq!(
            get_address_from_db(db_path_str, WalletNetwork::Main, Some(&listed_account.uuid))
                .unwrap(),
            address
        );
    }
}
