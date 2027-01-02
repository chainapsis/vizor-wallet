use std::panic;

use crate::wallet::sync_engine::transparent_ledger::import_discovery::PrivateAccountDiscovery;
use crate::wallet::sync_engine::{
    enhancement::EnhancementPolicy, TipRequestScope, TransparentLookupGate,
};
use crate::wallet::{keys, network::WalletNetwork, transparent_receive_cache};
use bip0039::{Count, English, Mnemonic};
use tonic::transport::Channel;
use zcash_client_backend::proto::service::{
    compact_tx_streamer_client::CompactTxStreamerClient, BlockId,
};
use zeroize::Zeroizing;

/// Returned before any request when the transparent policy withholds public
/// UTXO lookups; an unavailable preview is not a zero balance.
const TRANSPARENT_PREVIEW_UNAVAILABLE: &str =
    "Transparent balance preview is unavailable under the private transparent policy";

/// Returned when the transparent policy withholds an account discovery probe
/// on a network with no transparent PIR service to ask instead: a withheld
/// probe proves nothing about higher accounts, so import stops rather than
/// silently importing only the primary account.
pub(crate) const SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE: &str =
    "Vizor can't check this recovery phrase for additional accounts while \
     Private queries is on. Turn off Private queries to import it.";

/// Returned when private account discovery fails or does not cover every
/// candidate: import stops rather than offering a shorter list, and the user
/// retries.
pub(crate) const SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED: &str =
    "Vizor couldn't privately check this recovery phrase for additional \
     accounts. Try again.";

/// [`SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED`] for an import into an existing
/// wallet, whose Settings can turn Private queries off; a first wallet has no
/// Settings yet.
pub(crate) const SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED_IN_WALLET: &str =
    "Vizor couldn't privately check this recovery phrase for additional \
     accounts. Try again, or turn off Private queries in Settings and import \
     it again.";
use zcash_protocol::consensus::{BlockHeight, NetworkUpgrade, Parameters};

const SOFTWARE_ACCOUNT_DISCOVERY_MAX_INDEX: u32 = 20;
const SOFTWARE_ACCOUNT_DISCOVERY_BATCHES: &[(u32, u32)] = &[(1, 4), (5, 9), (10, 14), (15, 20)];
const SOFTWARE_ACCOUNT_BALANCE_PREVIEW_ADDRESSES_PER_SCOPE: u32 = 20;

/// Result of wallet creation, containing the mnemonic, unified address, and account UUID.
pub struct WalletCreationResult {
    pub mnemonic: String,
    pub unified_address: String,
    pub account_uuid: String,
}

/// Result of wallet import, containing the unified address and account UUID.
pub struct WalletImportResult {
    pub unified_address: String,
    pub account_uuid: String,
}

/// Result of adding an account to an existing wallet.
pub struct AccountCreationResult {
    pub account_uuid: String,
    pub unified_address: String,
}

/// A generated software account that has not been imported into the wallet DB.
pub struct GeneratedSoftwareAccount {
    pub mnemonic: String,
    pub unified_address: String,
}

/// Result of software mnemonic import with ZIP32 account discovery.
pub struct SoftwareWalletImportWithDiscoveryResult {
    pub accounts: Vec<SoftwareWalletImportAccount>,
    pub did_import_primary_account: bool,
}

/// A higher ZIP32 software account that can be imported by user choice.
pub struct SoftwareWalletDiscoveredAccount {
    pub zip32_account_index: u32,
    pub first_transparent_address: String,
}

/// Software account discovery result for an import attempt.
pub struct SoftwareWalletImportDiscoveryResult {
    pub primary_account_already_exists: bool,
    pub accounts: Vec<SoftwareWalletDiscoveredAccount>,
}

/// A software account created by mnemonic import.
pub struct SoftwareWalletImportAccount {
    pub account_uuid: String,
    pub unified_address: String,
    pub zip32_account_index: u32,
    pub name: String,
    pub is_seed_anchor: bool,
}

/// Account info returned by list_accounts.
pub struct AccountInfo {
    pub uuid: String,
    pub name: String,
    pub birthday_height: u32,
    pub zip32_account_index: Option<u32>,
    pub is_seed_anchor: bool,
    pub is_hardware: bool,
    pub hardware_signer_kind: Option<String>,
}

/// Stored hardware signer metadata used to migrate pre-key_source accounts.
pub struct LegacyHardwareAccount {
    pub account_uuid: String,
    pub hardware_signer_kind: String,
}

/// Sensitive metadata for explicit encrypted wallet export flows.
pub struct AccountExportMetadata {
    pub zip32_account_index: Option<u32>,
    pub hardware_ufvk: Option<String>,
    pub seed_fingerprint: Option<Vec<u8>>,
}

/// Connected lightwalletd chain state relevant to Ironwood rollout decisions.
pub struct ChainUpgradeStatus {
    pub network: String,
    pub lightwalletd_chain_name: String,
    pub tip_height: u64,
    pub lightwalletd_reported_height: u64,
    pub lightwalletd_estimated_height: u64,
    pub lightwalletd_consensus_branch_id: String,
    pub lightwalletd_upgrade_name: String,
    pub lightwalletd_upgrade_height: u64,
    pub nu6_3_activation_height: Option<u64>,
    pub ironwood_active_at_tip: bool,
    pub endpoint_matches_network: bool,
}

/// Chain upgrade activation state computed from a known chain tip height.
pub struct ChainUpgradeActivationStatus {
    pub network: String,
    pub tip_height: u64,
    pub nu6_3_activation_height: Option<u64>,
    pub ironwood_active_at_tip: bool,
}

/// Target block spacing before and from NU7, for time estimates in the UI.
pub struct BlockSpacingSchedule {
    pub nu7_activation_height: Option<u64>,
    pub pre_nu7_block_seconds: u32,
    pub nu7_block_seconds: u32,
}

/// The next network upgrade after a chain tip and the tip from which the
/// wallet refuses transactions before it. The refusal holds while the next
/// block is still before the upgrade.
pub struct NetworkUpgradeWindow {
    pub next_activation_height: u64,
    pub send_hold_from_tip: u64,
}

/// Catches panics and converts them to Result<T, String>.
pub(super) fn catch<T>(
    f: impl FnOnce() -> Result<T, String> + panic::UnwindSafe,
) -> Result<T, String> {
    match panic::catch_unwind(f) {
        Ok(result) => result,
        Err(e) => Err(super::panic_message(e.as_ref())),
    }
}

fn parse_network_and_migrate(db_path: &str, network: &str) -> Result<WalletNetwork, String> {
    let network = keys::parse_network(network)?;
    keys::ensure_db_migrated_once(db_path, network)?;
    Ok(network)
}

fn network_name(network: WalletNetwork) -> &'static str {
    match network {
        WalletNetwork::Main => "main",
        WalletNetwork::Test => "test",
        WalletNetwork::Regtest => "regtest",
    }
}

fn block_height_from_u64(height: u64) -> Result<BlockHeight, String> {
    let height = u32::try_from(height)
        .map_err(|_| format!("block height {height} exceeds supported range"))?;
    Ok(BlockHeight::from_u32(height))
}

fn is_ironwood_active_at_height(network: WalletNetwork, height: u64) -> Result<bool, String> {
    Ok(network.is_nu_active(NetworkUpgrade::Nu6_3, block_height_from_u64(height)?))
}

fn nu6_3_activation_height(network: WalletNetwork) -> Option<u64> {
    network
        .activation_height(NetworkUpgrade::Nu6_3)
        .map(|height| u32::from(height) as u64)
}

/// Get the latest block height from lightwalletd.
pub fn get_latest_block_height(lightwalletd_url: String, network: String) -> Result<u64, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        rt.block_on(async {
            let tip_scope = crate::wallet::sync_engine::TipRequestScope::capture();
            let mut client = crate::wallet::sync_engine::open_lwd_channel(&lightwalletd_url)
                .await
                .map_err(|e| e.to_string())?;
            let tip = crate::wallet::sync_engine::get_latest_block_recorded(
                &mut client,
                &lightwalletd_url,
                network,
                tip_scope,
                || false,
            )
            .await
            .map_err(|e| e.to_string())?;

            Ok(tip.height)
        })
    })
}

/// Get the lightwalletd chain name ("main" or "test") for endpoint validation.
pub fn get_lightwalletd_chain_name(lightwalletd_url: String) -> Result<String, String> {
    probe_lightwalletd_endpoint(lightwalletd_url).map(|probe| probe.chain_name)
}

/// A chain-info response timed inside Rust, excluding bridge execution queues.
pub struct LightwalletdEndpointProbe {
    pub chain_name: String,
    pub latency_ms: u32,
}

/// Time connection establishment and the chain-info RPC on the selected route.
pub fn probe_lightwalletd_endpoint(
    lightwalletd_url: String,
) -> Result<LightwalletdEndpointProbe, String> {
    catch(|| {
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        rt.block_on(async {
            // Bound channel establishment as well as the RPC response. Endpoint
            // editors hold dismissal while verifying; timing out only in Dart
            // would let the original request persist its result afterwards.
            tokio::time::timeout(std::time::Duration::from_secs(30), async {
                use zcash_client_backend::proto::service::Empty;

                let started_at = std::time::Instant::now();
                let mut client = crate::wallet::sync_engine::open_lwd_channel(&lightwalletd_url)
                    .await
                    .map_err(|e| e.to_string())?;
                let info = tokio::time::timeout(
                    std::time::Duration::from_secs(10),
                    client.get_lightd_info(Empty {}),
                )
                .await
                .map_err(|_| "get_lightd_info: timed out waiting for response".to_string())?
                .map_err(|e| format!("get_lightd_info: {e}"))?
                .into_inner();

                Ok(LightwalletdEndpointProbe {
                    chain_name: info.chain_name,
                    // The request is bounded by the 30-second outer timeout.
                    latency_ms: started_at.elapsed().as_millis() as u32,
                })
            })
            .await
            .map_err(|_| "endpoint verification: timed out".to_string())?
        })
    })
}

/// A healthy public candidate measured on one routed connection. No wallet
/// address, transaction identifier or birthday is sent by the measurement.
pub struct LightwalletdCandidateProbe {
    pub url: String,
    pub height: u64,
    pub latency_ms: u32,
    pub connect_ms: u32,
    pub rpc_ms: u32,
    /// Local GetLatestBlock receipt time, in UNIX epoch milliseconds.
    pub observed_at_ms: u64,
}

/// Probe a bounded set of public candidates. Initial selection may stop after
/// a short comparison window; `wait_for_all` collects the full bounded batch.
/// Each selection ID must first be reserved with [begin_lightwalletd_selection].
/// The caller waits for route readiness before starting; route failures are
/// returned separately from server health.
pub fn probe_lightwalletd_candidates(
    lightwalletd_urls: Vec<String>,
    expected_network: String,
    selection_id: String,
    probe_timeout_ms: u32,
    total_timeout_ms: u32,
    max_concurrency: u32,
    wait_for_all: bool,
) -> Result<Vec<LightwalletdCandidateProbe>, String> {
    catch(|| {
        crate::wallet::endpoint_selection::probe_candidates(
            lightwalletd_urls,
            &expected_network,
            &selection_id,
            probe_timeout_ms,
            total_timeout_ms,
            max_concurrency,
            wait_for_all,
        )
        .map(|probes| {
            probes
                .into_iter()
                .map(|probe| LightwalletdCandidateProbe {
                    url: probe.url,
                    height: probe.height,
                    latency_ms: probe.latency_ms,
                    connect_ms: probe.connect_ms,
                    rpc_ms: probe.rpc_ms,
                    observed_at_ms: probe.observed_at_ms,
                })
                .collect()
        })
    })
}

/// Read one live tip from a recently chain-verified endpoint on the selected
/// route. The caller must reserve a unique selection ID before dispatch and
/// must only use this fast path while its endpoint verification is fresh.
/// Unlike a full candidate probe, this sends only GetLatestBlock.
pub fn read_lightwalletd_tip(
    lightwalletd_url: String,
    expected_network: String,
    selection_id: String,
    timeout_ms: u32,
) -> Result<LightwalletdCandidateProbe, String> {
    catch(|| {
        crate::wallet::endpoint_selection::read_tip(
            lightwalletd_url,
            &expected_network,
            &selection_id,
            timeout_ms,
        )
        .map(|probe| LightwalletdCandidateProbe {
            url: probe.url,
            height: probe.height,
            latency_ms: probe.latency_ms,
            connect_ms: probe.connect_ms,
            rpc_ms: probe.rpc_ms,
            observed_at_ms: probe.observed_at_ms,
        })
    })
}

/// Reserves one bounded selection slot before its async FRB dispatch. IDs
/// must be unique. A cancelled queued call keeps this slot until its worker
/// consumes it, so queue delays can never make cancelled work live again.
#[flutter_rust_bridge::frb(sync)]
pub fn begin_lightwalletd_selection(selection_id: String) -> Result<(), String> {
    crate::wallet::endpoint_selection::begin_selection(&selection_id)
}

/// Cancels only the selection with this ID, including a call whose FRB worker
/// has not started yet. Kept synchronous so busy workers cannot delay a lock
/// or route change behind a slow probe.
#[flutter_rust_bridge::frb(sync)]
pub fn cancel_lightwalletd_selection(selection_id: String) {
    crate::wallet::endpoint_selection::cancel_selection(&selection_id);
}

/// Get the connected chain upgrade state used to decide whether Ironwood is active.
pub fn get_chain_upgrade_status(
    lightwalletd_url: String,
    network: String,
) -> Result<ChainUpgradeStatus, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        rt.block_on(async {
            use zcash_client_backend::proto::service::Empty;

            let tip_scope = crate::wallet::sync_engine::TipRequestScope::capture();
            let mut client = crate::wallet::sync_engine::open_lwd_channel(&lightwalletd_url)
                .await
                .map_err(|e| e.to_string())?;
            let tip = crate::wallet::sync_engine::get_latest_block_recorded(
                &mut client,
                &lightwalletd_url,
                network,
                tip_scope,
                || false,
            )
            .await
            .map_err(|e| e.to_string())?;
            let info = tokio::time::timeout(
                std::time::Duration::from_secs(10),
                client.get_lightd_info(Empty {}),
            )
            .await
            .map_err(|_| "get_lightd_info: timed out waiting for response".to_string())?
            .map_err(|e| format!("get_lightd_info: {e}"))?
            .into_inner();

            let expected_network = network_name(network).to_string();
            Ok(ChainUpgradeStatus {
                network: expected_network.clone(),
                endpoint_matches_network: info.chain_name == expected_network,
                lightwalletd_chain_name: info.chain_name,
                tip_height: tip.height,
                lightwalletd_reported_height: info.block_height,
                lightwalletd_estimated_height: info.estimated_height,
                lightwalletd_consensus_branch_id: info.consensus_branch_id,
                lightwalletd_upgrade_name: info.upgrade_name,
                lightwalletd_upgrade_height: info.upgrade_height,
                nu6_3_activation_height: nu6_3_activation_height(network),
                ironwood_active_at_tip: is_ironwood_active_at_height(network, tip.height)?,
            })
        })
    })
}

/// Compute chain upgrade activation state from a known chain tip height.
pub fn get_chain_upgrade_status_at_height(
    network: String,
    tip_height: u64,
) -> Result<ChainUpgradeActivationStatus, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        Ok(ChainUpgradeActivationStatus {
            network: network_name(network).to_string(),
            tip_height,
            nu6_3_activation_height: nu6_3_activation_height(network),
            ironwood_active_at_tip: is_ironwood_active_at_height(network, tip_height)?,
        })
    })
}

/// Target block spacing for `network`; the NU7 height is absent until scheduled.
#[flutter_rust_bridge::frb(sync)]
pub fn get_block_spacing_schedule(network: String) -> Result<BlockSpacingSchedule, String> {
    let network = keys::parse_network(&network)?;
    Ok(BlockSpacingSchedule {
        nu7_activation_height: network
            .activation_height(NetworkUpgrade::Nu7)
            .map(|height| u64::from(u32::from(height))),
        pre_nu7_block_seconds: crate::wallet::block_times::PRE_NU7_BLOCK_SECONDS,
        nu7_block_seconds: crate::wallet::block_times::NU7_BLOCK_SECONDS,
    })
}

/// The upgrade window after `tip_height` on `network`, or none when no
/// upgrade is scheduled after it.
#[flutter_rust_bridge::frb(sync)]
pub fn get_network_upgrade_window(
    network: String,
    tip_height: u64,
) -> Result<Option<NetworkUpgradeWindow>, String> {
    let network = keys::parse_network(&network)?;
    let tip = u32::try_from(tip_height).map_err(|_| "Chain tip exceeds u32".to_string())?;
    Ok(
        crate::wallet::network_upgrade::hold_heights(&network, tip).map(|heights| {
            NetworkUpgradeWindow {
                next_activation_height: heights.next_activation_height.into(),
                send_hold_from_tip: heights.send_hold_from_tip.into(),
            }
        }),
    )
}

/// Create a new Zcash wallet with a fresh mnemonic.
/// birthday_height should be the current chain tip (from get_latest_block_height).
/// It is stored exactly: a tip birthday reveals only that a wallet was created
/// now, and rounding it would only add blocks to scan.
pub fn create_wallet(
    network: String,
    db_path: String,
    birthday_height: Option<u64>,
    account_name: Option<String>,
) -> Result<WalletCreationResult, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        let mnemonic = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&mnemonic)?;
        let name = account_name.as_deref().unwrap_or("Account 1");

        let (account_uuid, unified_address) =
            keys::init_db_and_create_account(&db_path, network, &seed, birthday_height, name)?;

        Ok(WalletCreationResult {
            mnemonic,
            unified_address,
            account_uuid,
        })
    })
}

/// Create the first account of a wallet from a caller-provided mnemonic.
///
/// The birthday is stored as given. Its callers are the create-wallet flow
/// (the chain tip) and payment-link claims (the height from the shared link).
/// Restores go through [`import_software_wallet_with_account_discovery`], which
/// rounds the birthday instead.
pub fn import_wallet(
    mnemonic: String,
    bip39_passphrase: String,
    birthday_height: Option<u64>,
    network: String,
    db_path: String,
    account_name: Option<String>,
) -> Result<WalletImportResult, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let bip39_passphrase = Zeroizing::new(bip39_passphrase);
    catch(|| {
        let network = keys::parse_network(&network)?;
        let seed = keys::mnemonic_to_seed_with_passphrase(&mnemonic, &bip39_passphrase)?;
        drop(mnemonic);
        drop(bip39_passphrase);
        let name = account_name.as_deref().unwrap_or("Account 1");

        let (account_uuid, unified_address) =
            keys::init_db_and_create_account(&db_path, network, &seed, birthday_height, name)?;

        Ok(WalletImportResult {
            unified_address,
            account_uuid,
        })
    })
}

/// Add a newly created account to an existing wallet database.
///
/// The birthday is stored as given; callers pass the chain tip. Restored
/// accounts go through [`import_software_wallet_with_account_discovery`],
/// which rounds the birthday instead.
pub fn add_account(
    db_path: String,
    network: String,
    name: String,
    mnemonic: String,
    bip39_passphrase: String,
    birthday_height: Option<u64>,
) -> Result<AccountCreationResult, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let bip39_passphrase = Zeroizing::new(bip39_passphrase);
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let seed = keys::mnemonic_to_seed_with_passphrase(&mnemonic, &bip39_passphrase)?;
        drop(mnemonic);
        drop(bip39_passphrase);

        // DB is already initialized by the first account — do not call ensure_db_initialized
        // with a different seed (seed fingerprint mismatch would cause an error).
        let (account_uuid, unified_address) =
            keys::add_account(&db_path, network, &name, &seed, birthday_height)?;

        Ok(AccountCreationResult {
            account_uuid,
            unified_address,
        })
    })
}

/// Generate a 12-word BIP-39 mnemonic and shielded address for Gift Card funding
/// without touching the wallet DB. Regular wallets and Gift Card recipients
/// continue using the 24-word [`keys::generate_mnemonic`] generator.
///
/// `new_keys` is that of the fee policy that the card is funded under, and picks which of its keys
/// the address belongs to.
pub fn generate_software_account(
    network: String,
    new_keys: bool,
) -> Result<GeneratedSoftwareAccount, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        let mnemonic = Mnemonic::<English>::generate(Count::Words12)
            .phrase()
            .to_string();
        let seed = keys::mnemonic_to_seed(&mnemonic)?;
        let unified_address = if new_keys {
            keys::derive_new_gift_address(network, &seed)?
        } else {
            keys::derive_gift_address(network, &seed, 0)?
        };

        Ok(GeneratedSoftwareAccount {
            mnemonic,
            unified_address,
        })
    })
}

/// Validate and recover original English BIP-39 entropy without deriving keys or doing I/O.
#[flutter_rust_bridge::frb(sync)]
pub fn gift_mnemonic_to_entropy(mnemonic: String) -> Result<Vec<u8>, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    keys::mnemonic_to_entropy(&mnemonic)
}

/// Reconstruct an English BIP-39 phrase without deriving keys or doing I/O.
#[flutter_rust_bridge::frb(sync)]
pub fn gift_mnemonic_from_entropy(entropy: Vec<u8>) -> Result<String, String> {
    let entropy = Zeroizing::new(entropy);
    keys::mnemonic_from_entropy(entropy.as_slice())
}

/// Compare the Orchard receivers of two Unified Addresses on the same network.
#[flutter_rust_bridge::frb(sync)]
pub fn same_orchard_receiver(network: String, first: String, second: String) -> bool {
    let network = match keys::parse_network(&network) {
        Ok(network) => network,
        Err(_) => return false,
    };
    crate::wallet::addresses::same_orchard_receiver(network, &first, &second)
}

/// Check locally retained gift metadata before sharing an address-free link.
/// Profile zero uses an empty BIP-39 passphrase and ZIP32 account zero, matching funding.
pub fn validate_gift_address(
    mnemonic: String,
    network: String,
    address: String,
) -> Result<(), String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let validate = || {
        let network = keys::parse_network(&network)?;
        let seed = keys::mnemonic_to_seed(&mnemonic)?;
        drop(mnemonic);
        keys::validate_gift_address(network, &seed, address.trim())?;
        Ok(())
    };
    validate().map_err(|_: String| "Gift address could not be verified".to_string())
}

/// Derive the addresses under a Gift Card's old keys once, for matching retained receipts. The
/// first one names a card that is received from now on.
pub fn get_gift_address_variants(mnemonic: String, network: String) -> Result<Vec<String>, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let derive = || {
        let network = keys::parse_network(&network)?;
        let seed = keys::mnemonic_to_seed(&mnemonic)?;
        drop(mnemonic);
        keys::gift_address_variants(network, &seed)
    };
    derive().map_err(|_: String| "Gift address could not be verified".to_string())
}

/// Whether a Gift Card's claim wallet has to be made again to see funds at the card's new address.
pub fn gift_card_wallet_needs_reimport(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<bool, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        crate::wallet::sync::key_switch::card_wallet_needs_reimport(
            &db_path,
            network,
            &account_uuid,
        )
    })
}

/// Discover higher ZIP32 software accounts with transparent history that are
/// not already present in the wallet DB for this mnemonic.
pub fn discover_software_wallet_import_accounts(
    mnemonic: String,
    bip39_passphrase: String,
    birthday_height: Option<u64>,
    network: String,
    db_path: String,
    lightwalletd_url: String,
    is_first_wallet_account: bool,
) -> Result<SoftwareWalletImportDiscoveryResult, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let bip39_passphrase = Zeroizing::new(bip39_passphrase);
    catch(|| {
        let network = if is_first_wallet_account {
            keys::parse_network(&network)?
        } else {
            parse_network_and_migrate(&db_path, &network)?
        };
        let seed = keys::mnemonic_to_seed_with_passphrase(&mnemonic, &bip39_passphrase)?;
        drop(mnemonic);
        drop(bip39_passphrase);
        let existing_seed_accounts = if is_first_wallet_account {
            None
        } else {
            Some(keys::existing_software_seed_account_state(
                &db_path, network, &seed,
            )?)
        };
        let primary_account_already_exists = existing_seed_accounts
            .as_ref()
            .is_some_and(|state| state.contains(0));
        let gate = import_gate(
            network,
            &db_path,
            is_first_wallet_account,
            EnhancementPolicy::current(network),
        )?;

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        let discovered_accounts = rt
            .block_on(discover_used_software_accounts(
                network,
                &seed,
                birthday_height,
                &lightwalletd_url,
                &gate,
                &PrivateAccountDiscovery::new(&db_path, network),
            ))
            .map_err(|error| discovery_error(error, is_first_wallet_account))?;

        let accounts = discovered_accounts
            .into_iter()
            .filter(|account| {
                !existing_seed_accounts
                    .as_ref()
                    .is_some_and(|state| state.contains(account.zip32_account_index))
            })
            .collect();

        Ok(SoftwareWalletImportDiscoveryResult {
            primary_account_already_exists,
            accounts,
        })
    })
}

/// Preview the spendable transparent UTXO balance for a software ZIP32 account.
///
/// This does not import the account. It checks a bounded standard BIP44
/// transparent address range so the onboarding modal can update balance rows
/// after discovery has already returned.
///
/// Importing into an existing wallet reads that wallet's durably applied
/// transparent policy, like discovery; only a first account, which has no
/// wallet database, is limited to the captured mode.
pub fn preview_software_account_transparent_balance(
    mnemonic: String,
    bip39_passphrase: String,
    network: String,
    db_path: String,
    lightwalletd_url: String,
    zip32_account_index: u32,
    is_first_wallet_account: bool,
) -> Result<u64, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let bip39_passphrase = Zeroizing::new(bip39_passphrase);
    catch(|| {
        let network = if is_first_wallet_account {
            keys::parse_network(&network)?
        } else {
            parse_network_and_migrate(&db_path, &network)?
        };
        let gate = import_gate(
            network,
            &db_path,
            is_first_wallet_account,
            EnhancementPolicy::current(network),
        )?;
        let seed = keys::mnemonic_to_seed_with_passphrase(&mnemonic, &bip39_passphrase)?;
        drop(mnemonic);
        drop(bip39_passphrase);
        let addresses = keys::software_account_transparent_addresses(
            network,
            &seed,
            zip32_account_index,
            SOFTWARE_ACCOUNT_BALANCE_PREVIEW_ADDRESSES_PER_SCOPE,
        )?;

        let rt = tokio::runtime::Runtime::new().map_err(|e| format!("tokio: {e}"))?;
        rt.block_on(preview_transparent_balance_for_addresses(
            &lightwalletd_url,
            addresses,
            &gate,
        ))
    })
}

/// Import a software mnemonic. `account'=0` must be imported successfully;
/// higher account indices are imported only when selected by the caller.
pub fn import_software_wallet_with_account_discovery(
    mnemonic: String,
    bip39_passphrase: String,
    birthday_height: Option<u64>,
    network: String,
    db_path: String,
    first_account_name: Option<String>,
    is_first_wallet_account: bool,
    next_account_number: u32,
    additional_account_indices: Vec<u32>,
) -> Result<SoftwareWalletImportWithDiscoveryResult, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let bip39_passphrase = Zeroizing::new(bip39_passphrase);
    catch(|| {
        let network = if is_first_wallet_account {
            keys::parse_network(&network)?
        } else {
            parse_network_and_migrate(&db_path, &network)?
        };
        let seed = keys::mnemonic_to_seed_with_passphrase(&mnemonic, &bip39_passphrase)?;
        drop(mnemonic);
        drop(bip39_passphrase);
        let birthday_height = restored_birthday(network, birthday_height);
        let first_account_number = next_account_number.max(1);
        let first_name = first_account_name
            .filter(|name| !name.trim().is_empty())
            .unwrap_or_else(|| format!("Account {first_account_number}"));
        let mut additional_account_indices = additional_account_indices;
        additional_account_indices.retain(|index| *index != 0);
        additional_account_indices.sort_unstable();
        additional_account_indices.dedup();

        import_discovered_software_wallet_accounts(
            network,
            &db_path,
            &seed,
            birthday_height,
            first_name,
            is_first_wallet_account,
            first_account_number,
            additional_account_indices,
        )
    })
}

/// Import exactly one software ZIP32 account for encrypted wallet-link imports.
///
/// Account 0 remains a Derived seed-anchor when it is the first wallet account.
/// If the first selected account is a higher ZIP32 index, the wallet is
/// initialized without a seed and that selected account is imported by UFVK so
/// the mobile import matches the user's selection instead of silently adding
/// account 0.
pub fn import_software_account_at_index(
    mnemonic: String,
    bip39_passphrase: String,
    birthday_height: Option<u64>,
    network: String,
    db_path: String,
    name: String,
    zip32_account_index: u32,
    is_first_wallet_account: bool,
) -> Result<SoftwareWalletImportAccount, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let bip39_passphrase = Zeroizing::new(bip39_passphrase);
    catch(|| {
        let network = if is_first_wallet_account && zip32_account_index == 0 {
            keys::parse_network(&network)?
        } else {
            parse_network_and_migrate(&db_path, &network)?
        };
        let seed = keys::mnemonic_to_seed_with_passphrase(&mnemonic, &bip39_passphrase)?;
        drop(mnemonic);
        drop(bip39_passphrase);
        let birthday_height = restored_birthday(network, birthday_height);

        let (account_uuid, unified_address, is_seed_anchor) = if is_first_wallet_account {
            if zip32_account_index == 0 {
                let (account_uuid, unified_address) = keys::init_db_and_create_account(
                    &db_path,
                    network,
                    &seed,
                    birthday_height,
                    &name,
                )?;
                (account_uuid, unified_address, true)
            } else {
                let (account_uuid, unified_address) = keys::add_account_at_index(
                    &db_path,
                    network,
                    &name,
                    &seed,
                    birthday_height,
                    zip32_account_index,
                )?;
                (account_uuid, unified_address, false)
            }
        } else {
            let existing_seed_accounts =
                keys::existing_software_seed_account_state(&db_path, network, &seed)?;
            if existing_seed_accounts.contains(zip32_account_index) {
                return Err(keys::DUPLICATE_SOFTWARE_ACCOUNT_MESSAGE.to_string());
            }
            if existing_seed_accounts.has_derived_account {
                let (account_uuid, unified_address) = keys::import_derived_account_at_index(
                    &db_path,
                    network,
                    &seed,
                    birthday_height,
                    &name,
                    zip32_account_index,
                )?;
                (account_uuid, unified_address, true)
            } else {
                let (account_uuid, unified_address) = keys::add_account_at_index(
                    &db_path,
                    network,
                    &name,
                    &seed,
                    birthday_height,
                    zip32_account_index,
                )?;
                (account_uuid, unified_address, false)
            }
        };

        Ok(SoftwareWalletImportAccount {
            account_uuid,
            unified_address,
            zip32_account_index,
            name,
            is_seed_anchor,
        })
    })
}

pub fn is_software_wallet_link_account_imported(
    mnemonic: String,
    bip39_passphrase: String,
    network: String,
    db_path: String,
    zip32_account_index: u32,
) -> Result<bool, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    let bip39_passphrase = Zeroizing::new(bip39_passphrase);
    catch(|| {
        if !keys::wallet_exists(&db_path) {
            return Ok(false);
        }
        let network = parse_network_and_migrate(&db_path, &network)?;
        let seed = keys::mnemonic_to_seed_with_passphrase(&mnemonic, &bip39_passphrase)?;
        drop(mnemonic);
        drop(bip39_passphrase);
        let existing_seed_accounts =
            keys::existing_software_seed_account_state(&db_path, network, &seed)?;
        Ok(existing_seed_accounts.contains(zip32_account_index))
    })
}

fn import_discovered_software_wallet_accounts(
    network: WalletNetwork,
    db_path: &str,
    seed: &secrecy::SecretVec<u8>,
    birthday_height: Option<u64>,
    first_name: String,
    is_first_wallet_account: bool,
    first_account_number: u32,
    discovered_indices: Vec<u32>,
) -> Result<SoftwareWalletImportWithDiscoveryResult, String> {
    let existing_seed_accounts = if is_first_wallet_account {
        None
    } else {
        Some(keys::existing_software_seed_account_state(
            db_path, network, seed,
        )?)
    };
    let primary_already_exists = existing_seed_accounts
        .as_ref()
        .is_some_and(|state| state.contains(0));
    let import_as_derived = is_first_wallet_account
        || existing_seed_accounts
            .as_ref()
            .is_some_and(|state| state.has_derived_account);

    let mut accounts = Vec::new();
    let mut did_import_primary_account = false;
    if primary_already_exists {
        log::info!(
            "software account discovery: account 0 already exists for this mnemonic; scanning for higher accounts"
        );
    }

    if !primary_already_exists {
        let (account_uuid, unified_address) = if is_first_wallet_account {
            keys::init_db_and_create_account(db_path, network, seed, birthday_height, &first_name)?
        } else if import_as_derived {
            keys::import_derived_account_at_index(
                db_path,
                network,
                seed,
                birthday_height,
                &first_name,
                0,
            )?
        } else {
            keys::add_account_at_index(db_path, network, &first_name, seed, birthday_height, 0)?
        };

        accounts.push(SoftwareWalletImportAccount {
            account_uuid,
            unified_address,
            zip32_account_index: 0,
            name: first_name.clone(),
            is_seed_anchor: import_as_derived,
        });
        did_import_primary_account = true;
    }

    let mut next_name_number =
        first_account_number + if did_import_primary_account { 1 } else { 0 };
    let mut missing_account_import_error = None;
    for account_index in discovered_indices {
        if existing_seed_accounts
            .as_ref()
            .is_some_and(|state| state.contains(account_index))
        {
            log::info!(
                "software account discovery: account {account_index} already exists for this mnemonic"
            );
            continue;
        }

        let name = if accounts.is_empty() && !did_import_primary_account {
            first_name.clone()
        } else {
            format!("Account {next_name_number}")
        };
        let import_result = if import_as_derived {
            keys::import_derived_account_at_index(
                db_path,
                network,
                seed,
                birthday_height,
                &name,
                account_index,
            )
        } else {
            keys::add_account_at_index(
                db_path,
                network,
                &name,
                seed,
                birthday_height,
                account_index,
            )
        };

        match import_result {
            Ok((account_uuid, unified_address)) => {
                accounts.push(SoftwareWalletImportAccount {
                    account_uuid,
                    unified_address,
                    zip32_account_index: account_index,
                    name,
                    is_seed_anchor: import_as_derived,
                });
                next_name_number += 1;
            }
            Err(e) => {
                log::warn!(
                    "software account discovery: failed to import account {account_index}: {e}"
                );
                if e != keys::DUPLICATE_SOFTWARE_ACCOUNT_MESSAGE
                    && missing_account_import_error.is_none()
                {
                    missing_account_import_error = Some(e);
                }
            }
        }
    }

    if accounts.is_empty() {
        if let Some(error) = missing_account_import_error {
            return Err(error);
        }
        if existing_seed_accounts
            .as_ref()
            .is_some_and(|state| !state.is_empty())
        {
            return Err(keys::DUPLICATE_SOFTWARE_ACCOUNT_MESSAGE.to_string());
        }
    }

    Ok(SoftwareWalletImportWithDiscoveryResult {
        accounts,
        did_import_primary_account,
    })
}

/// The message for a failed discovery: a failed private check into an existing
/// wallet names the Settings escape a first wallet does not have.
fn discovery_error(error: String, is_first_wallet_account: bool) -> String {
    if !is_first_wallet_account && error == SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED {
        SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED_IN_WALLET.to_owned()
    } else {
        error
    }
}

/// Gates import-time lookups under `policy`, captured for the request. A first
/// account has no wallet database, so only the captured mode applies; an
/// existing wallet's durably applied policy may be stricter and wins, and a
/// transition by another connection revokes it.
pub(crate) fn import_gate(
    network: WalletNetwork,
    db_path: &str,
    is_first_wallet_account: bool,
    policy: EnhancementPolicy,
) -> Result<TransparentLookupGate, String> {
    if is_first_wallet_account {
        // Fenced as the wallet it is about to create, so a transition on
        // another wallet never waits for it.
        return Ok(TransparentLookupGate::pre_database(
            policy.pre_db_public_transparent_lookups(),
            db_path,
        ));
    }
    let db = crate::wallet::sync::open_wallet_db_for_read(db_path, network)?;
    let lookups = policy
        .public_transparent_lookups(&db)
        .map_err(|e| e.to_string())?;
    TransparentLookupGate::for_wallet(lookups, db_path, network).map_err(|e| e.to_string())
}

/// Probes ZIP 32 account indices for transparent history. Each probe sends an
/// account's first transparent address to lightwalletd, so `gate` authorizes
/// every probe. When it withholds one, at the start or mid-run, discovery
/// asks `private` about every candidate (see [`discover_privately`]) and keeps
/// the accounts the public probes already found; asking privately discloses
/// less than the user allowed either way.
pub(crate) async fn discover_used_software_accounts(
    network: WalletNetwork,
    seed: &secrecy::SecretVec<u8>,
    birthday_height: Option<u64>,
    lightwalletd_url: &str,
    gate: &TransparentLookupGate,
    private: &PrivateAccountDiscovery,
) -> Result<Vec<SoftwareWalletDiscoveredAccount>, String> {
    if !gate.is_allowed() {
        log::info!("software account discovery: public lookups withheld; checking privately");
        if !private.is_available() {
            return Err(SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE.to_string());
        }
        // The tip request names nothing of the wallet's. It skips the tip cache:
        // a cached tip can be behind a block that holds an account's only
        // receipt.
        let scope = TipRequestScope::capture();
        let mut client = crate::wallet::sync_engine::open_lwd_channel(lightwalletd_url)
            .await
            .map_err(|_| SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED.to_string())?;
        let tip = crate::wallet::sync_engine::get_latest_block_recorded(
            &mut client,
            lightwalletd_url,
            network,
            scope,
            || false,
        )
        .await
        .map_err(|e| {
            log::warn!("software account discovery: could not get chain tip: {e}");
            SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED.to_string()
        })?;
        return discover_privately(
            network,
            seed,
            birthday_height,
            private,
            DiscoveryChain {
                tip,
                scope,
                client: &mut client,
            },
            &[],
        )
        .await;
    }
    let start_height = discovery_start_height(network, birthday_height);
    let tip_scope = crate::wallet::sync_engine::TipRequestScope::capture();
    let transport = match crate::wallet::sync_engine::open_lwd_transport(lightwalletd_url).await {
        Ok(transport) => transport,
        Err(e) => {
            log::warn!("software account discovery: could not open lightwalletd channel: {e}");
            return Ok(Vec::new());
        }
    };
    let mut client = CompactTxStreamerClient::new(transport.clone());
    let gate = gate.clone().with_transport(transport);
    let tip = match crate::wallet::sync_engine::get_latest_block_recorded(
        &mut client,
        lightwalletd_url,
        network,
        tip_scope,
        || false,
    )
    .await
    {
        Ok(tip) => tip,
        Err(e) => {
            log::warn!("software account discovery: could not get chain tip: {e}");
            return Ok(Vec::new());
        }
    };
    if tip.height < start_height {
        log::warn!(
            "software account discovery: birthday height {start_height} is above chain tip {}",
            tip.height
        );
        return Ok(Vec::new());
    }

    let mut discovered = Vec::new();
    for &(start, end) in SOFTWARE_ACCOUNT_DISCOVERY_BATCHES {
        let mut found_in_batch = false;
        for account_index in start..=end.min(SOFTWARE_ACCOUNT_DISCOVERY_MAX_INDEX) {
            match discover_software_account_at_index(
                &mut client,
                &gate,
                network,
                seed,
                account_index,
                start_height,
                tip.height,
            )
            .await
            {
                Probe::Used(account) => {
                    discovered.push(account);
                    found_in_batch = true;
                }
                Probe::Unused => {}
                Probe::Withheld => {
                    log::info!(
                        "software account discovery: public lookups withheld mid-run; checking privately"
                    );
                    let found: Vec<u32> = discovered
                        .iter()
                        .map(|account: &SoftwareWalletDiscoveredAccount| {
                            account.zip32_account_index
                        })
                        .collect();
                    return discover_privately(
                        network,
                        seed,
                        birthday_height,
                        private,
                        DiscoveryChain {
                            tip,
                            scope: tip_scope,
                            client: &mut client,
                        },
                        &found,
                    )
                    .await;
                }
            }
        }
        if !found_in_batch {
            break;
        }
    }

    Ok(discovered)
}

struct DiscoveryChain<'a> {
    tip: BlockId,
    scope: TipRequestScope,
    client: &'a mut CompactTxStreamerClient<Channel>,
}

impl DiscoveryChain<'_> {
    /// The public directory can advance while discovery waits. The only
    /// extra request names its public terminal height, never a wallet item.
    async fn matches(&mut self, anchor: &BlockId, private: &PrivateAccountDiscovery) -> bool {
        let current = || self.scope.ensure_current(|| private.revoked()).is_ok();
        if anchor.height < self.tip.height || !current() {
            return false;
        }
        if anchor.height == self.tip.height && !self.tip.hash.is_empty() {
            return self.tip.hash == anchor.hash;
        }
        let hash =
            crate::wallet::sync_engine::get_compact_block_hash(self.client, anchor.height).await;
        current() && hash.is_ok_and(|hash| hash.0.as_slice() == anchor.hash)
    }
}

/// Account discovery under private queries: the same candidates, floor and
/// batch rule as the public probes, answered by the transparent PIR service.
/// Accounts in `found`, which public probes confirmed before the policy
/// withheld them, count as used too. Fails with
/// [`SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED`] unless every candidate was
/// covered through `tip`, the chain tip, and with
/// [`SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE`] on a network with no service.
async fn discover_privately(
    network: WalletNetwork,
    seed: &secrecy::SecretVec<u8>,
    birthday_height: Option<u64>,
    private: &PrivateAccountDiscovery,
    mut chain: DiscoveryChain<'_>,
    found: &[u32],
) -> Result<Vec<SoftwareWalletDiscoveredAccount>, String> {
    if !private.is_available() {
        return Err(SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE.to_string());
    }
    let failed = || SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED.to_string();
    let floor = discovery_start_height(network, birthday_height);
    let indices: Vec<u32> = (1..=SOFTWARE_ACCOUNT_DISCOVERY_MAX_INDEX).collect();
    let candidates = indices
        .iter()
        .map(|&index| {
            keys::software_account_first_external_transparent_receiver(network, seed, index)
        })
        .collect::<Result<Vec<_>, _>>()
        .map_err(|_| failed())?;
    let (active, anchor) = private
        .active(floor, chain.tip.height, candidates)
        .await
        .map_err(|_| failed())?;
    if !chain.matches(&anchor, private).await {
        return Err(failed());
    }
    let used: std::collections::BTreeSet<u32> = active
        .into_iter()
        .filter_map(|position| indices.get(position).copied())
        .chain(found.iter().copied())
        .collect();
    accounts_within_used_batches(&used)
        .into_iter()
        .map(|account_index| {
            Ok(SoftwareWalletDiscoveredAccount {
                zip32_account_index: account_index,
                first_transparent_address:
                    keys::software_account_first_external_transparent_address(
                        network,
                        seed,
                        account_index,
                    )
                    .map_err(|_| failed())?,
            })
        })
        .collect()
}

/// The used accounts the public probes would report: every used account in
/// each batch of [`SOFTWARE_ACCOUNT_DISCOVERY_BATCHES`], stopping at the first
/// batch with none.
fn accounts_within_used_batches(used: &std::collections::BTreeSet<u32>) -> Vec<u32> {
    let mut accounts = Vec::new();
    for &(start, end) in SOFTWARE_ACCOUNT_DISCOVERY_BATCHES {
        let in_batch: Vec<u32> = used
            .range(start..=end.min(SOFTWARE_ACCOUNT_DISCOVERY_MAX_INDEX))
            .copied()
            .collect();
        if in_batch.is_empty() {
            break;
        }
        accounts.extend(in_batch);
    }
    accounts
}

/// The outcome of probing one account index.
enum Probe {
    Used(SoftwareWalletDiscoveredAccount),
    Unused,
    /// The gate withheld the request; nothing was sent.
    Withheld,
}

async fn discover_software_account_at_index(
    client: &mut CompactTxStreamerClient<Channel>,
    gate: &TransparentLookupGate,
    network: WalletNetwork,
    seed: &secrecy::SecretVec<u8>,
    account_index: u32,
    start_height: u64,
    tip_height: u64,
) -> Probe {
    let address = match keys::software_account_first_external_transparent_address(
        network,
        seed,
        account_index,
    ) {
        Ok(address) => address,
        Err(e) => {
            log::warn!(
                    "software account discovery: could not derive account {account_index} transparent address: {e}"
                );
            return Probe::Unused;
        }
    };

    let mut stream = match gate
        .taddress_txids(client, address.clone(), start_height, tip_height)
        .await
    {
        Ok(Some(stream)) => stream,
        Ok(None) => return Probe::Withheld,
        Err(e) => {
            log::warn!(
                "software account discovery: failed to query account {account_index} address {address} from {start_height} to {tip_height}: {e}"
            );
            return Probe::Unused;
        }
    };

    match crate::wallet::sync_engine::next_stream_message(
        &mut stream,
        "software account discovery get_taddress_txids stream",
    )
    .await
    {
        Ok(Some(_)) => {
            log::info!(
                "software account discovery: account {account_index} has transparent history"
            );
            Probe::Used(SoftwareWalletDiscoveredAccount {
                zip32_account_index: account_index,
                first_transparent_address: address,
            })
        }
        Ok(None) => Probe::Unused,
        Err(e) => {
            log::warn!(
                "software account discovery: failed while reading account {account_index} address {address} from {start_height} to {tip_height}: {e}"
            );
            Probe::Unused
        }
    }
}

/// Birthday stored for a restored account. On mainnet it is rounded down to
/// just past a grid point, every 10,000 blocks before NU7 and 30,000 from it
/// (see [`crate::wallet::tree_states::restore_birthday`]), so lightwalletd
/// learns only the bucket and never the exact requested height.
fn restored_birthday(network: WalletNetwork, birthday_height: Option<u64>) -> Option<u64> {
    birthday_height.map(|height| crate::wallet::tree_states::restore_birthday(network, height))
}

/// Start of the transparent history read during import discovery. It uses the
/// same rounded birthday the account will store.
fn discovery_start_height(network: WalletNetwork, birthday_height: Option<u64>) -> u64 {
    restored_birthday(network, birthday_height).unwrap_or_else(|| {
        network
            .activation_height(NetworkUpgrade::Sapling)
            .map(|h| u32::from(h) as u64)
            .unwrap_or(0)
    })
}

/// Opening the channel yields, so the gate authorizes the RPC after it; the
/// captured check before it only avoids opening a channel for nothing.
pub(crate) async fn preview_transparent_balance_for_addresses(
    lightwalletd_url: &str,
    addresses: Vec<String>,
    gate: &TransparentLookupGate,
) -> Result<u64, String> {
    if !gate.is_allowed() {
        return Err(TRANSPARENT_PREVIEW_UNAVAILABLE.to_string());
    }
    if addresses.is_empty() {
        return Ok(0);
    }

    let transport = crate::wallet::sync_engine::open_lwd_transport(lightwalletd_url)
        .await
        .map_err(|e| e.to_string())?;
    let mut client = CompactTxStreamerClient::new(transport.clone());
    let Some(mut stream) = gate
        .clone()
        .with_transport(transport)
        .address_utxos(&mut client, addresses, BlockHeight::from_u32(0))
        .await
        .map_err(|e| e.to_string())?
    else {
        return Err(TRANSPARENT_PREVIEW_UNAVAILABLE.to_string());
    };

    let mut balance = 0u64;
    while let Some(reply) = stream
        .message()
        .await
        .map_err(|e| format!("get_address_utxos_stream message: {e}"))?
    {
        let value = u64::try_from(reply.value_zat)
            .map_err(|_| format!("invalid transparent UTXO value: {}", reply.value_zat))?;
        balance = balance
            .checked_add(value)
            .ok_or_else(|| "transparent balance preview overflow".to_string())?;
    }

    Ok(balance)
}

/// Import a hardware wallet account using a UFVK (no mnemonic/seed needed). A Keystone's
/// connect code can also have the account's `keystone_new_keys`.
pub fn import_hardware_account(
    db_path: String,
    network: String,
    name: String,
    ufvk_string: String,
    seed_fingerprint: Vec<u8>,
    zip32_index: u32,
    birthday_height: Option<u64>,
    hardware_signer_kind: String,
    hardware_receive_key: Option<String>,
    keystone_new_keys: Option<Vec<u8>>,
) -> Result<AccountCreationResult, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let birthday_height = restored_birthday(network, birthday_height);
        let hardware_signer_kind = keys::HardwareSignerKind::parse(&hardware_signer_kind)?;
        let (account_uuid, unified_address) =
            keys::with_receive_key(hardware_receive_key.as_deref(), |key| {
                keys::import_hardware_account_with_key(
                    &db_path,
                    network,
                    &name,
                    &ufvk_string,
                    &seed_fingerprint,
                    zip32_index,
                    birthday_height,
                    hardware_signer_kind,
                    key,
                    keystone_new_keys.as_deref(),
                )
            })?;
        Ok(AccountCreationResult {
            account_uuid,
            unified_address,
        })
    })
}

/// Backfill stored hardware accounts that predate authoritative Rust signer
/// metadata.
pub fn backfill_legacy_hardware_accounts(
    db_path: String,
    network: String,
    accounts: Vec<LegacyHardwareAccount>,
) -> Result<u32, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let accounts = accounts
            .into_iter()
            .map(|account| {
                keys::HardwareSignerKind::parse(&account.hardware_signer_kind)
                    .map(|kind| (account.account_uuid, kind))
            })
            .collect::<Result<Vec<_>, _>>()?;
        keys::backfill_legacy_hardware_accounts(&db_path, network, &accounts)
    })
}

/// List all accounts in the wallet database.
pub fn list_accounts(db_path: String, network: String) -> Result<Vec<AccountInfo>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let accounts = keys::list_accounts(&db_path, network)?;
        Ok(accounts
            .into_iter()
            .map(|a| AccountInfo {
                uuid: a.uuid,
                name: a.name,
                birthday_height: a.birthday_height,
                zip32_account_index: a.zip32_account_index,
                is_seed_anchor: a.is_seed_anchor,
                is_hardware: a.is_hardware,
                hardware_signer_kind: a.hardware_signer_kind.map(|kind| kind.as_str().to_string()),
            })
            .collect())
    })
}

pub fn get_account_export_metadata(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<AccountExportMetadata, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let metadata = keys::get_account_export_metadata(&db_path, network, &account_uuid)?;
        Ok(AccountExportMetadata {
            zip32_account_index: metadata.zip32_account_index,
            hardware_ufvk: metadata.hardware_ufvk,
            seed_fingerprint: metadata.seed_fingerprint,
        })
    })
}

/// Delete an account from the wallet database.
pub fn delete_account(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<(), String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        keys::delete_account(&db_path, network, &account_uuid)?;
        if let Err(e) = transparent_receive_cache::delete_account(&db_path, &account_uuid) {
            log::warn!(
                "transparent receive cache: failed to delete account {}: {}",
                account_uuid,
                e
            );
        }
        Ok(())
    })
}

/// Drop process-local wallet summary data after the wallet DB is deleted.
pub fn evict_wallet_summary_cache(db_path: String) {
    crate::wallet::wallet_summary_cache::evict_db(&db_path);
    crate::wallet::sync::history_pages::evict_db(&db_path);
    crate::wallet::sync_engine::payment_checks::forget(&db_path, None);
}

/// Optional shielded hybrid address for a specific NU9 devnet account.
/// `request_discovery_tags` makes it ask senders for a tag that the wallet can look up over PIR.
pub fn get_hybrid_receive_address(
    db_path: String,
    network: String,
    account_uuid: String,
    request_discovery_tags: bool,
) -> Result<Option<String>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        crate::wallet::sync::key_switch::hybrid_receive_address(
            &db_path,
            network,
            keys::parse_account_uuid(&account_uuid)?,
            request_discovery_tags,
        )
    })
}

/// Current and legacy receive representations owned by a local account.
pub fn get_receive_address_aliases(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<Vec<String>, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        keys::get_receive_address_aliases(&db_path, network, &account_uuid)
    })
}

/// Get the Unified Address for a specific account (or first account if uuid is None).
pub fn get_unified_address(
    db_path: String,
    network: String,
    account_uuid: Option<String>,
) -> Result<String, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        keys::get_address_from_db(&db_path, network, account_uuid.as_deref())
    })
}

/// The wallet account encrypted software recovery material derives at
/// `zip32_account_index`, matched by viewing key. Accepts either a legacy plain
/// mnemonic or the versioned mnemonic + BIP-39 passphrase storage envelope.
/// Returns `None` when the wallet or account is missing.
pub fn find_software_account_for_mnemonic(
    mnemonic: String,
    network: String,
    db_path: String,
    zip32_account_index: u32,
) -> Result<Option<String>, String> {
    let mnemonic = Zeroizing::new(mnemonic);
    catch(|| {
        if !keys::wallet_exists(&db_path) {
            return Ok(None);
        }
        let network = parse_network_and_migrate(&db_path, &network)?;
        let seed = keys::mnemonic_bytes_to_seed(mnemonic.as_bytes())?;
        drop(mnemonic);
        keys::software_account_uuid_for_seed(&db_path, network, &seed, zip32_account_index)
    })
}

/// The full and incoming viewing keys for the same account and network.
pub struct AccountViewingKeys {
    pub ufvk: String,
    pub uivk: String,
}

/// Export a single account's Unified Full Viewing Key (UFVK).
pub fn get_account_ufvk(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<String, String> {
    get_account_viewing_keys(db_path, network, account_uuid).map(|keys| keys.ufvk)
}

/// Export full and incoming viewing keys for a software or hardware account.
pub fn get_account_viewing_keys(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<AccountViewingKeys, String> {
    catch(|| {
        let network = parse_network_and_migrate(&db_path, &network)?;
        let (ufvk, uivk) = keys::get_account_viewing_keys(&db_path, network, &account_uuid)?;
        Ok(AccountViewingKeys { ufvk, uivk })
    })
}

/// Generate a new 24-word BIP-39 mnemonic phrase.
#[flutter_rust_bridge::frb(sync)]
pub fn generate_mnemonic() -> String {
    keys::generate_mnemonic()
}

/// Get the BIP-39 English word list used for mnemonic validation.
#[flutter_rust_bridge::frb(sync)]
pub fn mnemonic_word_list() -> Vec<String> {
    keys::mnemonic_word_list()
}

/// Check if a wallet database exists at the given path.
#[flutter_rust_bridge::frb(sync)]
pub fn wallet_exists(db_path: String) -> bool {
    keys::wallet_exists(&db_path)
}

/// Ensure an existing wallet database has the schema required by this build.
pub fn ensure_wallet_db_migrated(db_path: String, network: String) -> Result<(), String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        keys::ensure_db_migrated_once(&db_path, network)
    })
}

/// Validate a mnemonic phrase (checks word count and validity).
#[flutter_rust_bridge::frb(sync)]
pub fn validate_mnemonic(mnemonic: String) -> bool {
    let mnemonic = Zeroizing::new(mnemonic);
    keys::mnemonic_to_seed(&mnemonic).is_ok()
}

/// On a receive cache miss, distinguish a stored key awaiting discovery
/// from a missing key. This never connects to a device. Database errors propagate.
pub fn has_hardware_receive_key(db_path: String, account_uuid: String) -> Result<bool, String> {
    #[cfg(feature = "bonsai-regtest")]
    {
        catch(|| {
            crate::wallet::sync::bonsai::has_receive_key(
                &db_path,
                keys::parse_account_uuid(&account_uuid)?,
            )
        })
    }
    #[cfg(not(feature = "bonsai-regtest"))]
    {
        let _ = (db_path, account_uuid);
        Ok(false)
    }
}

/// Read the last SDK-issued Bonsai receive address without waiting for sync or issuing a key.
pub fn get_cached_bonsai_receive_address(
    db_path: String,
    network: String,
    account_uuid: String,
) -> Result<Option<String>, String> {
    #[cfg(feature = "bonsai-regtest")]
    {
        catch(|| {
            keys::cached_bonsai_receive_address(
                &db_path,
                keys::parse_network(&network)?,
                &account_uuid,
            )
        })
    }
    #[cfg(not(feature = "bonsai-regtest"))]
    {
        let _ = (db_path, network, account_uuid);
        Err("This build does not include Bonsai Regtest".into())
    }
}

/// Prepares the current Bonsai receiver after discovery, retaining it until paid. A software wallet
/// returns None when its unlocked seed is needed to replenish the key window.
pub fn get_bonsai_receive_address(
    db_path: String,
    network: String,
    account_uuid: String,
    mnemonic_bytes: Option<Vec<u8>>,
) -> Result<Option<String>, String> {
    let mnemonic = mnemonic_bytes.map(zeroize::Zeroizing::new);
    #[cfg(feature = "bonsai-regtest")]
    {
        catch(|| {
            keys::receive_bonsai_address(
                &db_path,
                keys::parse_network(&network)?,
                &account_uuid,
                mnemonic.as_ref().map(|bytes| bytes.as_slice()),
            )
        })
    }
    #[cfg(not(feature = "bonsai-regtest"))]
    {
        let _ = (db_path, network, account_uuid, mnemonic);
        Err("This build does not include Bonsai Regtest".into())
    }
}

/// Get the next transparent receive address for a specific account.
///
/// This is read-only: it returns the first tracked external transparent address
/// that has not received a transparent output.
pub fn get_transparent_receive_address(
    db_path: String,
    network: String,
    account_uuid: Option<String>,
) -> Result<String, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        if let Some(account_uuid) = account_uuid.as_deref() {
            match transparent_receive_cache::get_clean_address(&db_path, network, account_uuid) {
                Ok(Some(address)) => return Ok(address),
                Ok(None) => {}
                Err(e) => log::warn!("transparent receive cache: read failed: {e}"),
            }
        }

        keys::ensure_db_migrated_once(&db_path, network)?;
        match account_uuid.as_deref() {
            Some(account_uuid) => transparent_receive_cache::refresh_account_from_wallet_db(
                &db_path,
                network,
                account_uuid,
                None,
            ),
            None => keys::get_transparent_receive_address_from_db(&db_path, network, None),
        }
    })
}

pub fn get_recent_transparent_receive_addresses(
    db_path: String,
    network: String,
    account_uuid: Option<String>,
    limit: u32,
) -> Result<Vec<String>, String> {
    catch(|| {
        let network = keys::parse_network(&network)?;
        if let Some(account_uuid) = account_uuid.as_deref() {
            match transparent_receive_cache::get_recent_addresses(
                &db_path,
                network,
                account_uuid,
                limit,
            ) {
                Ok(Some(addresses)) => return Ok(addresses),
                Ok(None) => {}
                Err(e) => log::warn!("transparent receive cache: recent read failed: {e}"),
            }
        }

        keys::ensure_db_migrated_once(&db_path, network)?;
        if let Some(account_uuid) = account_uuid.as_deref() {
            match transparent_receive_cache::refresh_account_cache_from_wallet_db(
                &db_path,
                network,
                account_uuid,
                None,
            ) {
                Ok(()) => match transparent_receive_cache::get_recent_addresses(
                    &db_path,
                    network,
                    account_uuid,
                    limit,
                ) {
                    Ok(Some(addresses)) => return Ok(addresses),
                    Ok(None) => {}
                    Err(e) => log::warn!(
                        "transparent receive cache: recent read after refresh failed: {e}"
                    ),
                },
                Err(e) => log::warn!(
                    "transparent receive cache: recent refresh failed for account {}: {}",
                    account_uuid,
                    e
                ),
            }
        }

        keys::get_recent_transparent_receive_addresses_from_db(
            &db_path,
            network,
            account_uuid.as_deref(),
            limit,
        )
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endpoint_probe_excludes_caller_wait_and_includes_rpc_wait() {
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        use std::time::{Duration, Instant};

        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let rt = tokio::runtime::Runtime::new().unwrap();
        rt.block_on(async {
            let lwd = CapturingLwd::start(Vec::new()).await;
            let gate = lwd.hold_responses("/GetLightdInfo");
            let url = lwd.url.clone();
            let caller_started_at = Instant::now();
            let task = tokio::task::spawn_blocking(move || {
                // Simulate time queued before the API starts executing.
                std::thread::sleep(Duration::from_millis(250));
                super::probe_lightwalletd_endpoint(url).unwrap()
            });
            tokio::time::timeout(Duration::from_secs(5), async {
                while !lwd
                    .requests()
                    .iter()
                    .any(|path| path.ends_with("/GetLightdInfo"))
                {
                    tokio::time::sleep(Duration::from_millis(1)).await;
                }
            })
            .await
            .expect("probe must reach lightwalletd");
            // Delay the real RPC response, which must count towards latency.
            tokio::time::sleep(Duration::from_millis(50)).await;
            gate.notify_one();
            let probe = task.await.unwrap();
            assert_eq!(probe.chain_name, "main");
            assert!(probe.latency_ms >= 50, "RPC response wait must be counted");
            assert!(
                caller_started_at.elapsed().as_millis() >= u128::from(probe.latency_ms) + 250,
                "caller-side wait must not be counted"
            );
            gate.notify_one();
            let url = lwd.url.clone();
            assert_eq!(
                tokio::task::spawn_blocking(move || super::get_lightwalletd_chain_name(url))
                    .await
                    .unwrap()
                    .unwrap(),
                "main",
                "the existing validation API must retain its result"
            );
        });
    }

    #[test]
    fn discovery_reads_history_from_the_rounded_birthday() {
        assert_eq!(
            discovery_start_height(WalletNetwork::Main, Some(2_345_678)),
            2_340_001
        );
        assert_eq!(
            discovery_start_height(WalletNetwork::Test, Some(2_345_678)),
            2_345_678
        );
        assert_eq!(discovery_start_height(WalletNetwork::Main, None), 419_200);
    }

    fn stored_birthdays(db_path: &str) -> std::collections::HashMap<String, u32> {
        keys::list_accounts(db_path, WalletNetwork::Main)
            .unwrap()
            .into_iter()
            .map(|account| (account.uuid, account.birthday_height))
            .collect()
    }

    fn temp_db(dir: &tempfile::TempDir, name: &str) -> String {
        dir.path().join(name).to_str().unwrap().to_string()
    }

    #[test]
    fn mainnet_created_accounts_and_claims_keep_their_birthday() {
        let dir = tempfile::tempdir().unwrap();
        let main = || "main".to_string();

        // Create-wallet flows: fresh mnemonic, then a new additional account.
        let created_db = temp_db(&dir, "created.db");
        let created = create_wallet(main(), created_db.clone(), Some(2_345_678), None).unwrap();
        let added = add_account(
            created_db.clone(),
            main(),
            "New".into(),
            keys::generate_mnemonic(),
            String::new(),
            Some(2_345_679),
        )
        .unwrap();
        let birthdays = stored_birthdays(&created_db);
        assert_eq!(birthdays[&created.account_uuid], 2_345_678);
        assert_eq!(birthdays[&added.account_uuid], 2_345_679);

        // Onboarding's reveal-then-confirm create flow and payment-link
        // claims both use import_wallet.
        let from_mnemonic_db = temp_db(&dir, "from_mnemonic.db");
        let from_mnemonic = import_wallet(
            keys::generate_mnemonic(),
            String::new(),
            Some(2_345_678),
            main(),
            from_mnemonic_db.clone(),
            None,
        )
        .unwrap();
        assert_eq!(
            stored_birthdays(&from_mnemonic_db)[&from_mnemonic.account_uuid],
            2_345_678
        );
    }

    #[test]
    fn mainnet_software_restores_round_their_birthday() {
        let dir = tempfile::tempdir().unwrap();
        let main = || "main".to_string();

        // Mnemonic restore, as onboarding and "add existing wallet" run it.
        let restored_db = temp_db(&dir, "restored.db");
        let restored = import_software_wallet_with_account_discovery(
            keys::generate_mnemonic(),
            String::new(),
            Some(2_345_678),
            main(),
            restored_db.clone(),
            None,
            true,
            1,
            Vec::new(),
        )
        .unwrap();
        // A second restored mnemonic, past the compiled table: still rounded.
        let recent = import_software_wallet_with_account_discovery(
            keys::generate_mnemonic(),
            String::new(),
            Some(9_000_123),
            main(),
            restored_db.clone(),
            None,
            false,
            2,
            Vec::new(),
        )
        .unwrap();
        // Wallet-link import of one account.
        let linked = import_software_account_at_index(
            keys::generate_mnemonic(),
            String::new(),
            Some(2_345_678),
            main(),
            restored_db.clone(),
            "Linked".into(),
            0,
            false,
        )
        .unwrap();

        let birthdays = stored_birthdays(&restored_db);
        assert_eq!(birthdays[&restored.accounts[0].account_uuid], 2_340_001);
        assert_eq!(birthdays[&recent.accounts[0].account_uuid], 9_000_001);
        assert_eq!(birthdays[&linked.account_uuid], 2_340_001);
    }

    #[test]
    fn mainnet_hardware_imports_round_their_birthday() {
        use secrecy::ExposeSecret;

        let dir = tempfile::tempdir().unwrap();
        let db_path = temp_db(&dir, "hardware.db");
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let ufvk = zcash_keys::keys::UnifiedSpendingKey::from_seed(
            &WalletNetwork::Main,
            seed.expose_secret(),
            zip32::AccountId::ZERO,
        )
        .unwrap()
        .to_unified_full_viewing_key()
        .encode(&WalletNetwork::Main)
        .unwrap();
        let fingerprint = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
            .unwrap()
            .to_bytes()
            .to_vec();

        let imported = import_hardware_account(
            db_path.clone(),
            "main".into(),
            "Keystone".into(),
            ufvk,
            fingerprint,
            0,
            Some(2_345_678),
            "keystone".into(),
            None,
            None,
        )
        .unwrap();
        assert_eq!(
            stored_birthdays(&db_path)[&imported.account_uuid],
            2_340_001
        );
    }

    #[test]
    fn other_networks_keep_restored_birthdays_exact() {
        for network in [WalletNetwork::Test, WalletNetwork::Regtest] {
            assert_eq!(restored_birthday(network, Some(2_345_678)), Some(2_345_678));
        }
        assert_eq!(restored_birthday(WalletNetwork::Main, None), None);
    }

    #[test]
    fn gift_entropy_preserves_wallet_and_rejects_invalid_inputs() {
        use secrecy::ExposeSecret;
        for length in [16, 20, 24, 28, 32] {
            let entropy: Vec<u8> = (0..length).collect();
            let phrase = gift_mnemonic_from_entropy(entropy.clone()).unwrap();
            assert_eq!(gift_mnemonic_to_entropy(phrase.clone()).unwrap(), entropy);
            assert!(gift_mnemonic_to_entropy(phrase.replace(' ', "  ")).is_err());
            let original = bip0039::Mnemonic::<bip0039::English>::from_entropy(entropy).unwrap();
            let restored_seed = keys::mnemonic_to_seed(&phrase).unwrap();
            assert_eq!(
                restored_seed.expose_secret().as_slice(),
                original.to_seed("")
            );
            for network in [WalletNetwork::Main, WalletNetwork::Regtest] {
                let current = keys::derive_gift_address(network, &restored_seed, 0).unwrap();
                let legacy =
                    keys::derive_legacy_software_address(network, &restored_seed, 0).unwrap();
                let legacy_projection =
                    keys::derive_legacy_software_orchard_projection(network, &restored_seed, 0)
                        .unwrap();
                for address in [&current, &legacy, &legacy_projection] {
                    validate_gift_address(
                        phrase.clone(),
                        network_name(network).into(),
                        address.to_string(),
                    )
                    .unwrap();
                }
                assert!(validate_gift_address(
                    phrase.clone(),
                    network_name(network).into(),
                    format!("{current}x")
                )
                .is_err());
                let other_network = match network {
                    WalletNetwork::Main => WalletNetwork::Regtest,
                    _ => WalletNetwork::Main,
                };
                assert!(validate_gift_address(
                    phrase.clone(),
                    network_name(other_network).into(),
                    current.clone(),
                )
                .is_err());
                let other_phrase =
                    keys::mnemonic_from_entropy(&vec![1; usize::from(length)]).unwrap();
                assert!(
                    validate_gift_address(other_phrase, network_name(network).into(), current,)
                        .is_err()
                );
            }
        }
        for length in [0, 15, 17, 31, 33, 512] {
            assert!(gift_mnemonic_from_entropy(vec![0; length]).is_err());
        }
        for phrase in [
            "private-input-invalid".to_string(),
            "abandon ".repeat(12),
            "a".repeat(513),
        ] {
            let error = gift_mnemonic_to_entropy(phrase.clone()).unwrap_err();
            assert!(!error.contains(&phrase));
        }
    }

    #[test]
    fn gift_address_validation_accepts_nonzero_legacy_index_projection_only() {
        let network = WalletNetwork::Main;
        let (phrase, current, legacy, projection) = (0u8..=u8::MAX)
            .find_map(|marker| {
                let phrase = keys::mnemonic_from_entropy(&[marker; 32]).ok()?;
                let seed = keys::mnemonic_to_seed(&phrase).ok()?;
                let current = keys::derive_gift_address(network, &seed, 0).ok()?;
                let legacy = keys::derive_legacy_software_address(network, &seed, 0).ok()?;
                let projection =
                    keys::derive_legacy_software_orchard_projection(network, &seed, 0).ok()?;
                (projection != current).then_some((phrase, current, legacy, projection))
            })
            .expect("a fixture with a nonzero legacy Sapling-compatible diversifier index");

        assert_ne!(projection, current);
        assert_ne!(projection, legacy);
        validate_gift_address(phrase.clone(), "main".into(), legacy).unwrap();
        validate_gift_address(phrase.clone(), "main".into(), projection.clone()).unwrap();
        assert!(validate_gift_address(phrase, "main".into(), format!("{projection}x")).is_err());
    }

    #[test]
    fn orchard_receiver_comparison_is_network_scoped() {
        const LEGACY_BIP39_VECTOR_MAINNET_UA: &str =
            "u1flce76a85e0zvdtrqaqj59mdk2mv35d074lafaeej5s09qjm4vflc9gndayyxt37v6tekfgram4p9209ygugkz7es438hc9gsujwmcm0trr7zt5lcz8xmpfg9rqyfyznc83ax697lc5ur3nem8wwyen732wemtxcg6lxr4n2agm437m2";

        assert!(same_orchard_receiver(
            "main".into(),
            LEGACY_BIP39_VECTOR_MAINNET_UA.into(),
            BIP39_VECTOR_MAINNET_UA.into(),
        ));
        assert!(!same_orchard_receiver(
            "regtest".into(),
            LEGACY_BIP39_VECTOR_MAINNET_UA.into(),
            BIP39_VECTOR_MAINNET_UA.into(),
        ));
        assert!(!same_orchard_receiver(
            "main".into(),
            LEGACY_BIP39_VECTOR_MAINNET_UA.into(),
            format!("{BIP39_VECTOR_MAINNET_UA}x"),
        ));
        assert!(!same_orchard_receiver(
            "main".into(),
            LEGACY_BIP39_VECTOR_MAINNET_UA.into(),
            BIP39_VECTOR_MAINNET_TADDR.into(),
        ));
    }

    const BIP39_VECTOR_MNEMONIC: &str =
        "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
    const BIP39_VECTOR_PASSPHRASE: &str = "TREZOR";
    const BIP39_VECTOR_MAINNET_UA: &str =
        "u16yrmgarlnpx3ktaxq4l8mmc8wwnw3nmml02nujwghr2enf3jggmfjqax44yqts3csnxrtq8pyshk9ryew2zlrp3x5lyc64usqsnwnu0v";
    const BIP39_VECTOR_MAINNET_TADDR: &str = "t1eB9Q9aDobjEnazefA9hdGyx3ku7dHshw5";

    #[test]
    fn generated_gift_entropy_recovers_the_funded_account() {
        use secrecy::ExposeSecret;

        for network in [WalletNetwork::Main, WalletNetwork::Regtest] {
            let network_name = network_name(network).to_string();
            let account = generate_software_account(network_name.clone(), false).unwrap();
            assert_eq!(account.mnemonic.split_whitespace().count(), 12);
            assert!(validate_mnemonic(account.mnemonic.clone()));

            let entropy = gift_mnemonic_to_entropy(account.mnemonic.clone()).unwrap();
            assert_eq!(entropy.len(), 16);
            let restored = gift_mnemonic_from_entropy(entropy).unwrap();
            assert_eq!(restored, account.mnemonic);
            assert_eq!(
                keys::mnemonic_to_seed(&restored).unwrap().expose_secret(),
                keys::mnemonic_to_seed(&account.mnemonic)
                    .unwrap()
                    .expose_secret(),
            );
            validate_gift_address(
                restored.clone(),
                network_name.clone(),
                account.unified_address.clone(),
            )
            .unwrap();

            // Claiming imports the decoded secret into an isolated wallet.
            let dir = tempfile::tempdir().unwrap();
            let db_path = temp_db(&dir, "claim.db");
            let imported = import_wallet(
                restored.clone(),
                String::new(),
                Some(3_483_141),
                network_name.clone(),
                db_path.clone(),
                Some("Gift Card".to_string()),
            )
            .unwrap();
            assert_eq!(imported.unified_address, account.unified_address);
            assert_eq!(
                find_software_account_for_mnemonic(restored, network_name, db_path, 0).unwrap(),
                Some(imported.account_uuid),
            );
        }

        // Recipient setup continues to use the ordinary 24-word generator.
        assert_eq!(generate_mnemonic().split_whitespace().count(), 24);
    }

    #[test]
    fn bip39_passphrase_import_matches_independent_mainnet_address_vectors() {
        // These expected addresses were generated outside this crate from the
        // BIP39 TREZOR vector: bip_utils for m/44'/133'/0'/0/0, and the
        // Python zcash-test-vectors implementation for the Orchard-only
        // default Unified Address. Keep them as fixed external oracles instead
        // of deriving the expected values with the production Rust code.
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap().to_string();

        let imported = import_wallet(
            BIP39_VECTOR_MNEMONIC.to_string(),
            BIP39_VECTOR_PASSPHRASE.to_string(),
            None,
            "main".to_string(),
            db_path.clone(),
            Some("BIP39 vector".to_string()),
        )
        .unwrap();

        assert_eq!(imported.unified_address, BIP39_VECTOR_MAINNET_UA);
        assert_eq!(
            get_transparent_receive_address(
                db_path,
                "main".to_string(),
                Some(imported.account_uuid),
            )
            .unwrap(),
            BIP39_VECTOR_MAINNET_TADDR,
        );
    }

    #[test]
    fn bip39_passphrase_changes_the_imported_wallet() {
        fn import_with_passphrase(passphrase: &str) -> WalletImportResult {
            let temp_dir = tempfile::tempdir().unwrap();
            let db_path = temp_dir.path().join("wallet.db");
            import_wallet(
                BIP39_VECTOR_MNEMONIC.to_string(),
                passphrase.to_string(),
                None,
                "main".to_string(),
                db_path.to_str().unwrap().to_string(),
                Some("Passphrase isolation".to_string()),
            )
            .unwrap()
        }

        let expected = import_with_passphrase(BIP39_VECTOR_PASSPHRASE);
        let empty = import_with_passphrase("");
        let wrong_case = import_with_passphrase("trezor");

        assert_ne!(expected.unified_address, empty.unified_address);
        assert_ne!(expected.unified_address, wrong_case.unified_address);
        assert_ne!(empty.unified_address, wrong_case.unified_address);
    }

    #[test]
    fn ironwood_activation_status_follows_nu6_3_height() {
        for network in [WalletNetwork::Main, WalletNetwork::Test] {
            let activation = nu6_3_activation_height(network).expect("NU6.3 activation height");
            assert!(activation > 0);
            assert!(!is_ironwood_active_at_height(network, activation - 1).unwrap());
            assert!(is_ironwood_active_at_height(network, activation).unwrap());
            assert!(is_ironwood_active_at_height(network, activation + 1).unwrap());
        }
    }

    #[test]
    fn chain_upgrade_status_at_height_reports_ironwood_activation() {
        let activation = nu6_3_activation_height(WalletNetwork::Main).unwrap();

        let before =
            get_chain_upgrade_status_at_height("main".to_string(), activation - 1).unwrap();
        assert_eq!(before.network, "main");
        assert_eq!(before.tip_height, activation - 1);
        assert_eq!(before.nu6_3_activation_height, Some(activation));
        assert!(!before.ironwood_active_at_tip);

        let at_activation =
            get_chain_upgrade_status_at_height("main".to_string(), activation).unwrap();
        assert_eq!(at_activation.tip_height, activation);
        assert!(at_activation.ironwood_active_at_tip);
    }

    #[test]
    fn block_spacing_schedule_reports_nu7_heights_and_spacing() {
        let main = get_block_spacing_schedule("main".to_string()).unwrap();
        assert_eq!(main.nu7_activation_height, Some(3_543_405));
        assert_eq!(
            (main.pre_nu7_block_seconds, main.nu7_block_seconds),
            (75, 25)
        );

        let test = get_block_spacing_schedule("test".to_string()).unwrap();
        assert_eq!(test.nu7_activation_height, Some(4_465_026));
    }

    #[test]
    fn regtest_ironwood_activation_status_uses_local_activation_height() {
        let activation = u32::MAX as u64;
        assert_eq!(
            nu6_3_activation_height(WalletNetwork::Regtest),
            Some(activation)
        );
        assert!(!is_ironwood_active_at_height(WalletNetwork::Regtest, activation - 1).unwrap());
        assert!(is_ironwood_active_at_height(WalletNetwork::Regtest, activation).unwrap());
    }

    #[test]
    fn test_reimport_existing_mnemonic_adds_only_missing_higher_accounts() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();
        let mnemonic = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();

        keys::init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            None,
            "Account 1",
        )
        .unwrap();

        let result = import_discovered_software_wallet_accounts(
            WalletNetwork::Main,
            db_path_str,
            &seed,
            None,
            "Imported vault".to_string(),
            false,
            2,
            vec![1],
        )
        .unwrap();

        assert!(!result.did_import_primary_account);
        assert_eq!(result.accounts.len(), 1);
        assert_eq!(result.accounts[0].zip32_account_index, 1);
        assert_eq!(result.accounts[0].name, "Imported vault");
        assert!(result.accounts[0].is_seed_anchor);

        let state =
            keys::existing_software_seed_account_state(db_path_str, WalletNetwork::Main, &seed)
                .unwrap();
        assert!(state.contains(0));
        assert!(state.contains(1));
        assert!(state.has_derived_account);
    }

    #[test]
    fn test_reimport_existing_mnemonic_without_new_accounts_keeps_duplicate_error() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();
        let mnemonic = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();

        keys::init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            None,
            "Account 1",
        )
        .unwrap();

        let error = match import_discovered_software_wallet_accounts(
            WalletNetwork::Main,
            db_path_str,
            &seed,
            None,
            "Account 2".to_string(),
            false,
            2,
            vec![],
        ) {
            Ok(_) => panic!("same mnemonic without missing accounts should fail"),
            Err(error) => error,
        };

        assert_eq!(error, keys::DUPLICATE_SOFTWARE_ACCOUNT_MESSAGE);
    }

    #[test]
    fn test_software_wallet_link_imported_preflight_matches_existing_index() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path_str = db_path.to_str().unwrap();
        let mnemonic = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&mnemonic).unwrap();

        keys::init_db_and_create_account(
            db_path_str,
            WalletNetwork::Main,
            &seed,
            None,
            "Account 1",
        )
        .unwrap();

        assert!(is_software_wallet_link_account_imported(
            mnemonic.clone(),
            String::new(),
            "main".to_string(),
            db_path_str.to_string(),
            0,
        )
        .unwrap());
        assert!(!is_software_wallet_link_account_imported(
            mnemonic,
            String::new(),
            "main".to_string(),
            db_path_str.to_string(),
            1,
        )
        .unwrap());
    }

    /// A pre-database gate under private queries: public lookups withheld.
    fn private_gate(network: WalletNetwork) -> TransparentLookupGate {
        use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;
        let gate = TransparentLookupGate::pre_db(
            EnhancementPolicy::for_preference(network, true)
                .with_transparent_mode(TransparentLedgerMode::PrivateRequired)
                .pre_db_public_transparent_lookups(),
        );
        assert!(!gate.is_allowed());
        gate
    }

    #[test]
    fn a_failed_private_discovery_names_settings_only_inside_a_wallet() {
        let failed = SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED.to_owned();
        assert_eq!(discovery_error(failed.clone(), true), failed);
        assert_eq!(
            discovery_error(failed, false),
            SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED_IN_WALLET
        );
        // Every other error is the caller's as it was.
        for first in [true, false] {
            assert_eq!(
                discovery_error(SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE.to_owned(), first),
                SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE
            );
        }
    }

    #[test]
    fn private_discovery_keeps_the_public_batch_rule() {
        for (used, expected) in [
            (vec![], vec![]),
            (vec![1, 2], vec![1, 2]),
            // Nothing in the first batch: the public probes stop there.
            (vec![5], vec![]),
            (vec![1, 7], vec![1, 7]),
            // Nothing in 5 to 9: 12 is never reached.
            (vec![1, 12], vec![1]),
            (vec![4, 9, 14, 20], vec![4, 9, 14, 20]),
        ] {
            assert_eq!(
                accounts_within_used_batches(&used.iter().copied().collect()),
                expected,
                "{used:?}"
            );
        }
    }

    #[tokio::test]
    async fn private_queries_ask_lightwalletd_only_for_the_tip() {
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let network = WalletNetwork::Main;
        let gate = private_gate(network);
        let lwd = CapturingLwd::start_with(Vec::new(), 3_000_000, |_| {}).await;
        let url = lwd.url.clone();
        // An older tip that another request just cached must not stand in.
        crate::wallet::sync_engine::record_latest_block(
            &url,
            network,
            zcash_client_backend::proto::service::BlockId {
                height: 2_999_999,
                hash: vec![0; 32],
            },
        );
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let addresses = keys::software_account_transparent_addresses(network, &seed, 0, 2).unwrap();
        // The service finds accounts 1 and 7.
        let private = PrivateAccountDiscovery::canned(Ok([0, 6].into()));

        let discovered =
            discover_used_software_accounts(network, &seed, Some(2_345_678), &url, &gate, &private)
                .await
                .unwrap();

        let first = |index| {
            keys::software_account_first_external_transparent_address(network, &seed, index)
                .unwrap()
        };
        assert_eq!(
            discovered
                .iter()
                .map(|account| (
                    account.zip32_account_index,
                    account.first_transparent_address.clone()
                ))
                .collect::<Vec<_>>(),
            vec![(1, first(1)), (7, first(7))]
        );
        // Asked once, from the rounded birthday, for accounts 1 to 20 in order.
        let candidates: Vec<_> = (1..=20)
            .map(|index| {
                keys::software_account_first_external_transparent_receiver(network, &seed, index)
                    .unwrap()
            })
            .collect();
        assert_eq!(private.asked(), vec![(2_340_001, candidates)]);
        assert_eq!(
            preview_transparent_balance_for_addresses(&url, addresses, &gate).await,
            Err(TRANSPARENT_PREVIEW_UNAVAILABLE.to_string()),
            "an unavailable preview is not a zero balance"
        );
        assert_eq!(lwd.requests().len(), 1);
        assert_eq!(lwd.count("/GetLatestBlock"), 1);
    }

    #[tokio::test]
    async fn private_discovery_verifies_missing_and_newer_tip_hashes_by_height() {
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let lwd = CapturingLwd::start_for_bonsai_at_tip(101, [7; 32]).await;
        let scope = TipRequestScope::capture();
        let mut client = crate::wallet::sync_engine::open_lwd_channel(&lwd.url)
            .await
            .unwrap();
        let private = PrivateAccountDiscovery::canned(Ok(Default::default()));
        let anchor = BlockId {
            height: 101,
            hash: vec![7; 32],
        };
        for tip in [
            BlockId {
                height: 100,
                hash: vec![6; 32],
            },
            BlockId {
                height: 101,
                hash: vec![],
            },
        ] {
            let mut chain = DiscoveryChain {
                tip,
                scope,
                client: &mut client,
            };
            assert!(chain.matches(&anchor, &private).await);
            let orphan = BlockId {
                height: 101,
                hash: vec![9; 32],
            };
            assert!(!chain.matches(&orphan, &private).await);
        }
        assert_eq!(lwd.count("/GetBlock"), 4);
        assert_eq!(lwd.requests().len(), 4);
    }

    #[tokio::test]
    async fn a_failed_private_discovery_is_not_an_empty_one() {
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let network = WalletNetwork::Main;
        let lwd = CapturingLwd::start_with(Vec::new(), 3_000_000, |_| {}).await;
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        // Without a chain tip, nothing says how far the service must reach.
        for (url, asked) in [(lwd.url.as_str(), 1), ("http://127.0.0.1:1", 0)] {
            let private = PrivateAccountDiscovery::canned(Err(
                crate::wallet::sync_engine::transparent_ledger::import_discovery::PrivateDiscoveryFailed,
            ));
            assert_eq!(
                discover_used_software_accounts(
                    network,
                    &seed,
                    None,
                    url,
                    &private_gate(network),
                    &private
                )
                .await
                .err(),
                Some(SOFTWARE_ACCOUNT_DISCOVERY_PRIVATE_FAILED.to_string())
            );
            assert_eq!(private.asked().len(), asked);
        }
        assert_eq!(lwd.requests().len(), 1);
    }

    #[tokio::test]
    async fn without_a_private_service_a_withheld_discovery_stays_unavailable() {
        let network = WalletNetwork::Test;
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let private = PrivateAccountDiscovery::new(path.to_str().unwrap(), network);

        assert_eq!(
            discover_used_software_accounts(
                network,
                &seed,
                None,
                "http://127.0.0.1:1",
                &private_gate(network),
                &private
            )
            .await
            .err(),
            Some(SOFTWARE_ACCOUNT_DISCOVERY_UNAVAILABLE.to_string())
        );
    }

    #[test]
    fn existing_wallet_preview_honors_the_durable_transparent_policy() {
        use zcash_client_backend::data_api::transparent_ledger::{
            TransparentLedgerMode, TransparentLedgerWrite,
        };
        let network = WalletNetwork::Main;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let phrase = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&phrase).unwrap();
        keys::init_db_and_create_account(path, network, &seed, Some(2_000_000), "existing")
            .unwrap();
        // A newer build or another connection made the wallet strictly private.
        crate::wallet::db::open_wallet_db_with_timeout(
            path,
            network,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap()
        .apply_transparent_policy(TransparentLedgerMode::PrivateRequired)
        .unwrap();
        // Any connection to this endpoint would be a disclosure.
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());

        let preview = |is_first_wallet_account| {
            preview_software_account_transparent_balance(
                phrase.clone(),
                String::new(),
                "main".into(),
                path.into(),
                url.clone(),
                1,
                is_first_wallet_account,
            )
        };
        // Reads honor the stricter durable policy, so the preview is
        // withheld: unavailable, never a zero balance.
        assert_eq!(
            preview(false),
            Err(TRANSPARENT_PREVIEW_UNAVAILABLE.to_string())
        );

        listener.set_nonblocking(true).unwrap();
        assert_eq!(
            listener.accept().map(|_| ()).unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock,
            "no request reaches lightwalletd"
        );
    }

    #[tokio::test]
    async fn preview_rechecks_policy_after_opening_the_channel() {
        use crate::wallet::sync_engine::test_lwd::CapturingLwd;
        use zcash_client_backend::data_api::transparent_ledger::{
            TransparentLedgerMode, TransparentLedgerWrite,
        };
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let network = WalletNetwork::Main;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        keys::init_db_and_create_account(path, network, &seed, Some(2_000_000), "existing")
            .unwrap();
        // Authorized when captured, revoked before the RPC: the captured check
        // lets the channel open, and the dispatch check reads the new policy.
        let gate = import_gate(network, path, false, EnhancementPolicy::current(network)).unwrap();
        crate::wallet::db::open_wallet_db_with_timeout(
            path,
            network,
            crate::wallet::db::SYNC_DB_BUSY_TIMEOUT,
        )
        .unwrap()
        .apply_transparent_policy(TransparentLedgerMode::PrivateRequired)
        .unwrap();
        let lwd = CapturingLwd::start(Vec::new()).await;

        let result =
            preview_transparent_balance_for_addresses(&lwd.url, vec!["t1address".into()], &gate)
                .await;

        assert_eq!(result, Err(TRANSPARENT_PREVIEW_UNAVAILABLE.to_string()));
        assert_eq!(lwd.count("/GetAddressUtxosStream"), 0);
    }

    #[tokio::test]
    async fn transition_during_software_discovery_continues_privately() {
        use crate::wallet::sync_engine::test_lwd::{transition_on_first, CapturingLwd};
        // Discovery opens its own direct channel, which reads the route policy.
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let network = WalletNetwork::Main;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        keys::init_db_and_create_account(path, network, &seed, Some(2_000_000), "existing")
            .unwrap();
        let gate = import_gate(network, path, false, EnhancementPolicy::current(network)).unwrap();
        // Every probe finds history, so an unrevoked run probes every index.
        // The toggle ends Public, keeping public authority; only the
        // generation revokes.
        let lwd = CapturingLwd::start_with(
            vec![0],
            3_000_000,
            transition_on_first("/GetTaddressTxids", path, network),
        )
        .await;

        // The service finds account 3 only.
        let private = PrivateAccountDiscovery::canned(Ok([2].into()));

        let discovered = discover_used_software_accounts(
            network,
            &seed,
            Some(2_000_000),
            &lwd.url,
            &gate,
            &private,
        )
        .await
        .unwrap();

        assert_eq!(lwd.count("/GetTaddressTxids"), 1);
        // Account 1 was found publicly before the transition; the service,
        // asked about every candidate, finds account 3, and both are offered.
        assert_eq!(private.asked().len(), 1);
        assert_eq!(
            discovered
                .iter()
                .map(|account| account.zip32_account_index)
                .collect::<Vec<_>>(),
            vec![1, 3]
        );
    }

    /// Runs alone: the transition's budget must measure only this case's
    /// lookups and writers, not other tests holding the wallet write lock.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn slow_public_response_does_not_hold_discovery_transition() {
        if crate::wallet::db::isolated_test(
            module_path!(),
            "slow_public_response_does_not_hold_discovery_transition",
        ) {
            return;
        }
        use crate::wallet::sync_engine::test_lwd::{apply_fenced, CapturingLwd};
        use std::time::Duration;
        use zcash_client_backend::data_api::transparent_ledger::TransparentLedgerMode;
        let _route = crate::network_privacy::test_route_policy::lock_route_policy();
        let network = WalletNetwork::Main;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
        let seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
        keys::init_db_and_create_account(&path, network, &seed, Some(2_000_000), "existing")
            .unwrap();
        let gate = import_gate(network, &path, false, EnhancementPolicy::current(network)).unwrap();
        let lwd = CapturingLwd::start_with(vec![0], 3_000_000, |_| {}).await;
        let release = lwd.hold_responses("/GetTaddressTxids");
        let url = lwd.url.clone();
        let discovery = tokio::spawn(async move {
            let private = PrivateAccountDiscovery::canned(Ok(Default::default()));
            let discovered = discover_used_software_accounts(
                network,
                &seed,
                Some(2_000_000),
                &url,
                &gate,
                &private,
            )
            .await;
            (discovered, private.asked().len())
        });
        tokio::time::timeout(Duration::from_secs(10), async {
            while lwd.count("/GetTaddressTxids") == 0 {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .unwrap();
        let transition = apply_fenced(&path, network, TransparentLedgerMode::PrivateRequired).await;
        release.notify_one();
        assert!(transition.is_ok(), "{transition:?}");
        let (discovered, asked) = discovery.await.unwrap();
        assert_eq!(lwd.count("/GetTaddressTxids"), 1);
        // The held probe found account 1 before the transition; the next probe
        // is withheld and hands discovery to the private service, which finds
        // nothing more, and account 1 is kept.
        assert_eq!(asked, 1);
        assert_eq!(
            discovered.map(|accounts| accounts
                .iter()
                .map(|account| account.zip32_account_index)
                .collect::<Vec<_>>()),
            Ok(vec![1])
        );
    }
}
