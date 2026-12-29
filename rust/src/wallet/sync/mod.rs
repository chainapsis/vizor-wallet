use zcash_client_backend::{
    data_api::{
        chain::{scan_cached_blocks, CommitmentTreeRoot},
        scanning::ScanPriority,
        WalletCommitmentTrees, WalletRead, WalletWrite,
    },
    proto::service::TreeState,
};
use zcash_client_sqlite::{
    chain::{init::init_blockmeta_db, BlockMeta},
    AccountUuid, FsBlockDb,
};
use zcash_primitives::block::BlockHash;
use zcash_protocol::consensus::BlockHeight;

use crate::wallet::{
    db::{
        open_readonly_conn_with_timeout, open_wallet_db_for_read_with_timeout,
        open_wallet_db_with_timeout, with_wallet_db_write_lock, WalletDatabase,
        READ_DB_BUSY_TIMEOUT, WALLET_DB_BUSY_TIMEOUT,
    },
    network::WalletNetwork,
};

mod broadcast;
pub(crate) mod broadcast_notice;
pub(crate) mod consolidation;
pub(crate) mod payment_link;
pub(crate) use payment_link::{payment_link_resubmit_exclusions, payment_link_spend_evidence};
pub(crate) mod hardware_authority;
pub(crate) mod key_switch;
mod migration;
mod migration_wallet_ops;
mod pczt;
#[cfg(test)]
pub(crate) use pczt::record_creation_of_fallback_round;
#[cfg(test)]
pub(crate) use pczt::{broadcast_orchard_verifying_key, broadcast_sapling_verifying_keys};
pub(crate) use pczt::{check_orchard_spend_auth_signatures, SpendAuthSignatureError};
pub(crate) mod pool_migration;
pub(crate) mod proposal_locks;
mod send;
pub(crate) mod vault_send;
pub(crate) use send::fee_policy_target;
pub(crate) use send::{current_chain_block_hash, wallet_fully_scanned_block};
mod transactions;
pub(crate) use transactions::has_recovered_status_work;
#[cfg(test)]
pub(crate) use transactions::private_shielding_tests;
pub(crate) use transactions::resolve_recovered_nonmined_status;
pub(crate) use transactions::unsettled_public_statuses;
pub(crate) use transactions::ResubmittableTx;
pub(crate) mod tx_limits;

// Keep the existing address API path while its implementation lives with address policy.
pub use crate::wallet::addresses::{
    get_next_available_address, parse_address_request_kind, AddressRequestKind,
};

// Re-export the split submodules at the `wallet::sync` path so every
// `crate::wallet::sync::propose_send` / `::get_wallet_balance` /
// `::add_proofs_to_pczt` etc. call path keeps resolving with
// the same visibility the monolithic `sync.rs` had before the refactor.
// Functions were `pub fn` in the old file → `pub use`. Return-value
// structs were `pub(crate) struct` → `pub(crate) use` (they're
// reachable from anywhere in the crate but not re-exported to
// downstream consumers, which matches the pre-refactor surface
// exactly).
pub(crate) use migration::{
    configure_fast_testnet_migration, delete_account_migration_rows_with_tx,
    denomination_confirmations_required, migration_preparation_snapshot_read_only,
    migration_status, observable_denomination_transaction_ids, proof_retry_height,
    reconcile_wallet_locks_after_sync, zip318_blocks_at, zip318_canonical_migration_expiry_height,
    MigrationPartState, MigrationPreparationOutputKind, MigrationPreparationTransactionState,
    MigrationScheduleEntry, MigrationStatus, PreparationTimingPolicy,
};
pub(crate) use pczt::{
    add_non_sapling_proofs_to_pczt, expiry_height_from_io_finalized_pczt,
    extract_compact_sigs_from_pczt, store_and_broadcast_signed_pczts,
    store_and_broadcast_signed_pczts_for_checkpointed_proposal, txid_from_io_finalized_pczt,
    validate_signed_pczts,
};
pub use pczt::{
    add_proofs_to_pczt, create_pczt_from_proposal, create_tex_pczts_from_proposal,
    discard_proposal, prepare_pczt_for_keystone_batch, redact_pczt_for_signer,
    retain_proposal_lock_until_expiry, start_orchard_proving_key_warmup,
    store_and_broadcast_pczts_with_compact_signatures_for_proposal,
    store_and_broadcast_signed_pczts_for_proposal, KeystoneBatchPczt, StoreAndBroadcastPcztsResult,
    TexPcztPair,
};
pub(crate) use consolidation::{
    complete_keystone_consolidation_round, consolidate_one_batch,
    consolidate_one_batch_with_seed_loader, discard_keystone_consolidation_round,
    get_note_consolidation_status, prepare_keystone_consolidation_round,
    propose_consolidation_batch, prove_keystone_consolidation_round,
};
#[allow(unused_imports)]
pub(crate) use consolidation::{
    KeystoneConsolidationCompleteResult, KeystoneConsolidationRoundMessage,
    KeystoneConsolidationRoundResult,
};
pub(crate) use proposal_locks::recover_previous_process as recover_orphaned_send_locks;
#[cfg(test)]
pub(crate) use send::await_shieldable_coins;
pub(crate) use send::estimate_send_max;
pub(crate) use send::{
    abandon_orchard_migration, advance_orchard_migration_preparation_for_run,
    complete_orchard_migration_batch_pczt, complete_orchard_migration_denominations_pczt,
    complete_orchard_migration_immediate_pczt, complete_orchard_migration_single_qr_pczt,
    create_or_resume_private_migration_draft, discard_all_keystone_migration_requests,
    discard_keystone_migration_request, discard_keystone_migration_requests_for_account,
    immediate_migration_original, keystone_migration_proof_status, migrate_orchard_to_ironwood,
    migrate_orchard_to_ironwood_immediately, orchard_migration_proof_readiness,
    orchard_migration_proof_readiness_at_scanned_height,
    orchard_migration_proof_readiness_read_only, prepare_orchard_migration_batch_pczt,
    prepare_orchard_migration_denominations_pczt, prepare_orchard_migration_immediate_pczt,
    prepare_orchard_migration_single_qr_pczt, retain_migration_anchor_checkpoints_before_scan,
    retain_prepared_note_anchor_checkpoints_after_scan, retire_unbroadcast_orchard_migration,
    KeystoneSignedMigrationMessage, OrchardMigrationImmediatePlan,
};
pub use send::{
    broadcast_due_orchard_migration_transactions, broadcast_one_due_orchard_migration_transaction,
    estimate_fee, estimate_payment_link_batch_fee, execute_proposal_with_seed_loader,
    ExecuteProposalResult, IronwoodMigrationResult,
};
pub(crate) use send::{
    create_shield_transparent_pczt, get_ledger_shielding_progress, get_shield_transparent_status,
    propose_vault_shield, shield_transparent_balance,
};
pub(crate) use send::{estimate_fee_with_swap_refund, propose_send, propose_send_with_swap_refund};
pub(crate) use send::{
    estimate_send_max_for_purpose, estimate_shielded_fee, propose_payment_link_batch,
    propose_send_for_purpose, SendPurpose,
};
pub(crate) use send::{get_orchard_migration_immediate_plan, get_orchard_migration_private_plan};
// Internal-only re-export for `sync_engine::run_sync_impl`'s
// auto-resubmit pass. Not part of the `wallet::sync` public surface.
pub(crate) use send::migration_anchor_retention_required;
#[allow(unused_imports)] // names reachable via `crate::wallet::sync::*`; pre-refactor surface
pub(crate) use send::ProposalResult;
#[allow(unused_imports)] // names reachable via `crate::wallet::sync::*`; pre-refactor surface
pub(crate) use send::SendMaxEstimateResult;
#[allow(unused_imports)] // names reachable via `crate::wallet::sync::*`; pre-refactor surface
pub(crate) use send::ShieldTransparentPcztResult;
#[allow(unused_imports)] // names reachable via `crate::wallet::sync::*`; pre-refactor surface
pub(crate) use send::ShieldTransparentResult;
#[allow(unused_imports)] // names reachable via `crate::wallet::sync::*`; pre-refactor surface
pub(crate) use send::ShieldTransparentStatus;
pub(crate) use send::{resubmit_pending_transactions, resubmit_transactions};
#[allow(unused_imports)] // names reachable via `crate::wallet::sync::*`; pre-refactor surface
pub(crate) use send::{KeystoneMigrationMessage, KeystoneMigrationSigningRequest};
#[cfg(test)]
pub(crate) use transactions::read_wallet_balances;
pub use transactions::{
    decrypt_and_store_transaction, get_previous_transaction_count_for_address,
    set_transaction_status,
};
#[allow(unused_imports)] // ditto
pub(crate) use transactions::{
    get_export_birthday_anchor, get_local_block_time, get_oldest_mined_transaction_anchor,
    get_transaction_data_requests, get_transaction_detail, get_transaction_history,
    get_transaction_rows, get_transaction_rows_for_txids,
    get_unmined_txids_with_mined_output_evidence, get_wallet_balance,
    get_wallet_balance_with_pending, get_wallet_balances, history_pages, ExportBirthdayAnchor,
    TransactionDetail, TransactionDetailOutput, TransactionFeeState, TransactionInfo,
    TransparentBalanceAuthority, TransparentDetailsView, TransparentRecipientRow,
    TransparentStopReason, TxDataRequest, WalletBalance, WalletBalanceAvailability,
};

pub(super) fn open_wallet_db(
    db_path: &str,
    network: WalletNetwork,
) -> Result<WalletDatabase, String> {
    open_wallet_db_with_timeout(db_path, network, WALLET_DB_BUSY_TIMEOUT)
}

pub(crate) fn open_wallet_db_for_read(
    db_path: &str,
    network: WalletNetwork,
) -> Result<WalletDatabase, String> {
    open_wallet_db_for_read_with_timeout(db_path, network, READ_DB_BUSY_TIMEOUT)
}

pub(crate) fn open_readonly_conn(db_path: &str) -> Result<rusqlite::Connection, String> {
    open_readonly_conn_with_timeout(db_path, Some(READ_DB_BUSY_TIMEOUT))
}

pub(crate) fn open_readonly_conn_fail_fast(db_path: &str) -> Result<rusqlite::Connection, String> {
    open_readonly_conn_with_timeout(db_path, None)
}

fn open_block_cache(cache_path: &str) -> Result<FsBlockDb, String> {
    std::fs::create_dir_all(cache_path).map_err(|e| format!("Failed to create cache dir: {e}"))?;
    let mut db_cache = FsBlockDb::for_path(cache_path)
        .map_err(|e| format!("Failed to open block cache: {e:?}"))?;
    init_blockmeta_db(&mut db_cache).map_err(|e| format!("Failed to init block cache: {e}"))?;
    Ok(db_cache)
}

// ======================== Sync ========================

pub fn update_chain_tip(db_path: &str, network: WalletNetwork, height: u64) -> Result<(), String> {
    with_wallet_db_write_lock("sync.update_chain_tip", || {
        let mut db = open_wallet_db(db_path, network)?;
        db.update_chain_tip(BlockHeight::from_u32(height as u32))
            .map_err(|e| format!("Failed to update chain tip: {e}"))
    })
}

/// Get next subtree indices to know where to start downloading from.
pub fn get_next_subtree_indices(
    db_path: &str,
    network: WalletNetwork,
) -> Result<(u64, u64, u64), String> {
    let summary = crate::wallet::wallet_summary_cache::get_wallet_summary_cached(db_path, network)?;
    match summary {
        Some(s) => Ok((
            s.next_sapling_subtree_index(),
            s.next_orchard_subtree_index(),
            s.next_ironwood_subtree_index(),
        )),
        None => Ok((0, 0, 0)),
    }
}

pub fn put_sapling_subtree_roots(
    db_path: &str,
    network: WalletNetwork,
    start_index: u64,
    roots: &[(u64, Vec<u8>)],
) -> Result<(), String> {
    let parsed: Vec<_> = roots
        .iter()
        .map(|(h, bytes)| {
            let arr: [u8; 32] = bytes.as_slice().try_into().map_err(|_| "bad hash len")?;
            let node =
                Option::from(sapling_crypto::Node::from_bytes(arr)).ok_or("bad sapling hash")?;
            Ok::<_, String>(CommitmentTreeRoot::from_parts(
                BlockHeight::from_u32(*h as u32),
                node,
            ))
        })
        .collect::<Result<Vec<_>, _>>()?;
    if parsed.is_empty() {
        Ok(())
    } else {
        with_wallet_db_write_lock("sync.put_sapling_subtree_roots", || {
            let mut db = open_wallet_db(db_path, network)?;
            db.put_sapling_subtree_roots(start_index, parsed.as_slice())
                .map_err(|e| format!("{e}"))
        })
    }
}

pub fn put_orchard_subtree_roots(
    db_path: &str,
    network: WalletNetwork,
    start_index: u64,
    roots: &[(u64, Vec<u8>)],
) -> Result<(), String> {
    let parsed: Vec<_> = roots
        .iter()
        .map(|(h, bytes)| {
            let arr: [u8; 32] = bytes.as_slice().try_into().map_err(|_| "bad hash len")?;
            let node = Option::from(orchard::tree::MerkleHashOrchard::from_bytes(&arr))
                .ok_or("bad orchard hash")?;
            Ok::<_, String>(CommitmentTreeRoot::from_parts(
                BlockHeight::from_u32(*h as u32),
                node,
            ))
        })
        .collect::<Result<Vec<_>, _>>()?;
    if parsed.is_empty() {
        Ok(())
    } else {
        with_wallet_db_write_lock("sync.put_orchard_subtree_roots", || {
            let mut db = open_wallet_db(db_path, network)?;
            db.put_orchard_subtree_roots(start_index, parsed.as_slice())
                .map_err(|e| format!("{e}"))
        })
    }
}

pub fn put_ironwood_subtree_roots(
    db_path: &str,
    network: WalletNetwork,
    start_index: u64,
    roots: &[(u64, Vec<u8>)],
) -> Result<(), String> {
    let parsed: Vec<_> = roots
        .iter()
        .map(|(h, bytes)| {
            let arr: [u8; 32] = bytes.as_slice().try_into().map_err(|_| "bad hash len")?;
            let node = Option::from(orchard::tree::MerkleHashOrchard::from_bytes(&arr))
                .ok_or("bad ironwood hash")?;
            Ok::<_, String>(CommitmentTreeRoot::from_parts(
                BlockHeight::from_u32(*h as u32),
                node,
            ))
        })
        .collect::<Result<Vec<_>, _>>()?;
    if parsed.is_empty() {
        Ok(())
    } else {
        with_wallet_db_write_lock("sync.put_ironwood_subtree_roots", || {
            let mut db = open_wallet_db(db_path, network)?;
            db.put_ironwood_subtree_roots(start_index, parsed.as_slice())
                .map_err(|e| format!("{e}"))
        })
    }
}

pub(crate) struct ScanRangeInfo {
    pub start: u64,
    pub end: u64,
    pub priority: u8,
}

pub(crate) fn suggest_scan_ranges(
    db_path: &str,
    network: WalletNetwork,
) -> Result<Vec<ScanRangeInfo>, String> {
    let db = open_wallet_db_for_read(db_path, network)?;
    let ranges = db.suggest_scan_ranges().map_err(|e| format!("{e}"))?;
    Ok(ranges
        .into_iter()
        .filter(|r| r.priority() != ScanPriority::Ignored && r.priority() != ScanPriority::Scanned)
        .map(|r| ScanRangeInfo {
            start: u32::from(r.block_range().start) as u64,
            end: u32::from(r.block_range().end) as u64,
            priority: match r.priority() {
                ScanPriority::Verify => 7,
                ScanPriority::ChainTip => 6,
                ScanPriority::FoundNote => 5,
                ScanPriority::OpenAdjacent => 4,
                ScanPriority::LatestPoolActivation => 3,
                ScanPriority::Historic => 2,
                ScanPriority::Scanned => 1,
                ScanPriority::Ignored => 0,
            },
        })
        .collect())
}

pub fn write_block_metadata(
    cache_path: &str,
    blocks: &[(u64, Vec<u8>, u32, u32, u32)],
) -> Result<(), String> {
    let db_cache = open_block_cache(cache_path)?;
    let metas: Vec<BlockMeta> = blocks
        .iter()
        .map(|(h, hash, time, sc, oc)| {
            let mut arr = [0u8; 32];
            arr[..hash.len().min(32)].copy_from_slice(&hash[..hash.len().min(32)]);
            BlockMeta {
                height: BlockHeight::from_u32(*h as u32),
                block_hash: BlockHash(arr),
                block_time: *time,
                sapling_outputs_count: *sc,
                orchard_actions_count: *oc,
            }
        })
        .collect();
    db_cache
        .write_block_metadata(&metas)
        .map_err(|e| format!("{e:?}"))
}

pub fn scan_blocks(
    db_path: &str,
    cache_path: &str,
    network: WalletNetwork,
    from_height: u64,
    ts_network: &str,
    ts_height: u64,
    ts_hash: &str,
    ts_time: u32,
    ts_sapling: &str,
    ts_orchard: &str,
    ts_ironwood: &str,
    limit: u64,
) -> Result<u64, String> {
    let db_cache = open_block_cache(cache_path)?;
    let from_state = if ts_hash.is_empty() {
        zcash_client_backend::data_api::chain::ChainState::empty(
            BlockHeight::from_u32((from_height - 1) as u32),
            BlockHash([0u8; 32]),
        )
    } else {
        TreeState {
            network: ts_network.into(),
            height: ts_height,
            hash: ts_hash.into(),
            time: ts_time,
            sapling_tree: ts_sapling.into(),
            orchard_tree: ts_orchard.into(),
            ironwood_tree: ts_ironwood.into(),
        }
        .to_chain_state()
        .map_err(|e| format!("{e}"))?
    };
    let result = with_wallet_db_write_lock("sync.scan_blocks", || {
        let mut db_data = open_wallet_db(db_path, network)?;
        scan_cached_blocks(
            &network,
            &db_cache,
            &mut db_data,
            BlockHeight::from_u32(from_height as u32),
            &from_state,
            limit as usize,
        )
        .map_err(|e| format!("{e}"))
    })?;
    Ok((u32::from(result.scanned_range().end) - u32::from(result.scanned_range().start)) as u64)
}

// ======================== Balance & Progress ========================

pub(crate) struct SyncProgress {
    pub scanned_height: u64,
    pub chain_tip_height: u64,
    pub is_syncing: bool,
    pub is_complete: bool,
}

fn is_completed_sync_status(
    scanned_height: u64,
    chain_tip_height: u64,
    last_completed_height: Option<u64>,
) -> bool {
    chain_tip_height > 0
        && scanned_height >= chain_tip_height
        && last_completed_height == Some(chain_tip_height)
}

/// Reads only the two wallet heights needed for status and completion checks.
///
/// `WalletSummary` uses `birthday - 1` before the first block has been fully
/// scanned, so preserve that behavior when `block_fully_scanned` has no value.
pub(crate) fn wallet_scan_heights(db: &mut WalletDatabase) -> Result<Option<(u64, u64)>, String> {
    wallet_scan_heights_in_snapshot(db, || {})
}

fn wallet_scan_heights_in_snapshot(
    db: &mut WalletDatabase,
    after_chain_height: impl FnOnce(),
) -> Result<Option<(u64, u64)>, String> {
    // The callback is a deterministic test seam: the first SELECT has fixed
    // the SQLite snapshot before a concurrent writer is allowed to commit.
    // Production callers always pass a no-op.
    let mut after_chain_height = Some(after_chain_height);
    db.transactionally(|db| {
        let Some(chain_tip_height) = db.chain_height()? else {
            return Ok(None);
        };
        if let Some(after_chain_height) = after_chain_height.take() {
            after_chain_height();
        }
        let scanned_height = match db.block_fully_scanned()? {
            Some(block) => u32::from(block.block_height()) as u64,
            None => {
                let Some(birthday_height) = db.get_wallet_birthday()? else {
                    return Ok(None);
                };
                u32::from(birthday_height).saturating_sub(1) as u64
            }
        };

        Ok(Some((scanned_height, u32::from(chain_tip_height) as u64)))
    })
    .map_err(|e: zcash_client_sqlite::error::SqliteClientError| format!("{e}"))
}

pub(crate) fn get_sync_progress(
    db_path: &str,
    network: WalletNetwork,
) -> Result<SyncProgress, String> {
    let mut db = open_wallet_db_for_read(db_path, network)?;
    match wallet_scan_heights(&mut db)? {
        Some((scanned_height, chain_tip_height)) => {
            let last_completed_height = super::sync_engine::completed_sync_height_for_status(
                db_path,
                scanned_height,
                chain_tip_height,
            )
            .unwrap_or_else(|e| {
                log::warn!("sync: completed-height metadata unavailable: {e}");
                None
            });
            Ok(SyncProgress {
                scanned_height,
                chain_tip_height,
                is_syncing: scanned_height < chain_tip_height,
                is_complete: is_completed_sync_status(
                    scanned_height,
                    chain_tip_height,
                    last_completed_height,
                ),
            })
        }
        None => Ok(SyncProgress {
            scanned_height: 0,
            chain_tip_height: 0,
            is_syncing: false,
            is_complete: false,
        }),
    }
}

// ======================== Rewind ========================

pub fn rewind_to_height(db_path: &str, network: WalletNetwork, height: u64) -> Result<u64, String> {
    crate::wallet::voting::snapshot_changes::record(db_path, height);
    let result = with_wallet_db_write_lock("sync.rewind_to_height", || {
        let mut db = open_wallet_db(db_path, network)?;
        // Invalidate before truncation, just as the sync-engine rewind paths do.
        // If SQLite fails afterward, replaying lookups is safe; stale completion
        // records after a successful rewind could skip transparent recovery.
        super::transparent_receive_cache::invalidate_utxo_checks(db_path)?;
        crate::wallet::sync_engine::ledger_discovery::truncate(
            db_path,
            &mut db,
            BlockHeight::from_u32(height as u32),
        )
        .map_err(|e| format!("{e}"))
    })?;
    let actual = u32::from(result) as u64;
    crate::wallet::voting::snapshot_changes::record(db_path, actual);
    Ok(actual)
}

/// Whether `bytes` carry a Bonsai PCZT header. wallet-libraries wrote these
/// as PCZT v3 and now writes v4 (scoped key origins), so hardware signing
/// paths refuse both. Builds without the `bonsai-regtest` feature keep
/// these guards too, so this lives outside the gated `bonsai` module.
pub(crate) fn is_bonsai_pczt(bytes: &[u8]) -> bool {
    [b"PCZT\x03\x00\x00\x00", b"PCZT\x04\x00\x00\x00"]
        .iter()
        .any(|header| bytes.starts_with(*header))
}

#[cfg(feature = "bonsai-regtest")]
pub(crate) mod bonsai;

// ======================== Address Validation ========================

/// What checking a user-entered address against the wallet's network found.
///
/// The third outcome — the string is not an address this wallet can send to at
/// all — is the `Err` of [`validate_address`], not a variant here.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AddressValidation {
    /// Parses, is a kind we can send to, and is encoded for this network.
    Valid {
        address_type: String,
        /// Equivalent TEX destination, only for a network-validated P2PKH address.
        tex_address: Option<String>,
        /// A valid address without a destination supported by the PQ builder.
        vault_unsupported: bool,
    },
    /// Parses and is a kind we can send to, but carries another network's
    /// encoding — a `utest1…` pasted into a mainnet wallet, say.
    ///
    /// `address_type` is the kind the string decodes to, not `"invalid"`: the
    /// address is well-formed, so the caller can say *why* it is refused.
    WrongNetwork { address_type: String },
}

/// Validate a recipient address for `network`.
///
/// Network matching is delegated entirely to
/// [`ZcashAddress::convert_if_network`], including its testnet/regtest
/// tolerance: transparent (and Sprout) encodings share one prefix across
/// testnet and regtest, so a `tm…` address is accepted while running on
/// regtest. Sapling, unified and TEX encodings have distinct per-network
/// prefixes and must match exactly. Nothing here adds prefix logic of its own.
pub fn validate_address(
    address: &str,
    network: WalletNetwork,
) -> Result<AddressValidation, String> {
    use zcash_address::{ConversionError, ZcashAddress};
    use zcash_keys::address::Address;
    use zcash_protocol::consensus::Parameters;

    let parsed = ZcashAddress::try_from_encoded(address).map_err(|e| format!("Invalid: {e}"))?;

    // Network-agnostic first. This is the check that says whether the string
    // is a kind of address we can send to at all (it is what rejects Sprout),
    // and it produces the label we report even when the network is wrong.
    let address_type = match parsed
        .clone()
        .convert::<Address>()
        .map_err(|e| format!("Invalid: {e}"))?
    {
        Address::Unified(ref a)
            if !a.has_orchard() && !a.has_sapling() && a.has_pq_transparent() =>
        {
            "quantum_safe"
        }
        // Payable only into Sapling, like a bare Sapling address.
        Address::Unified(ref a) if !a.has_orchard() && a.has_sapling() => "sapling",
        Address::Unified(_) => "unified",
        Address::Sapling(_) => "sapling",
        Address::Transparent(_) => "transparent",
        Address::Tex(_) => "tex",
    }
    .to_string();

    match parsed.convert_if_network::<Address>(network.network_type()) {
        Ok(address) => {
            use zcash_address::ToAddress;
            // Mirror bonsai::shielded::destination and bonsai::tex. Never fall back
            // from a shielded receiver to a public one.
            let vault_unsupported = match &address {
                Address::Transparent(_) | Address::Tex(_) => false,
                Address::Sapling(_) => true,
                Address::Unified(ua) => {
                    ua.expiry_height().is_some()
                        || ua.expiry_time().is_some()
                        || (!ua.has_orchard()
                            && (ua.has_sapling()
                                || (!ua.has_pq_transparent() && ua.transparent().is_none())))
                }
            };
            let tex_address = match address {
                Address::Transparent(transparent::address::TransparentAddress::PublicKeyHash(
                    hash,
                )) => Some(ZcashAddress::from_tex(network.network_type(), hash).to_string()),
                _ => None,
            };
            Ok(AddressValidation::Valid {
                address_type,
                tex_address,
                vault_unsupported,
            })
        }
        Err(ConversionError::IncorrectNetwork { .. }) => {
            Ok(AddressValidation::WrongNetwork { address_type })
        }
        Err(e) => Err(format!("Invalid: {e}")),
    }
}

// ======================== Send ========================

/// Propose a transfer. Returns (proposal_id, needs_sapling_params, fee_zatoshi).
/// The proposal is stored internally and referenced by proposal_id for execute_proposal.
// In-memory proposal store (proposals are short-lived, between
// propose and execute). Kept in `sync/mod.rs` because it is shared
// between the software send flow (`send::execute_proposal`) and the
// hardware PCZT pipeline (`pczt::create_pczt_from_proposal`); placing
// it in either submodule would create a cross-submodule dependency.
use std::collections::HashMap;
use std::sync::Mutex;

pub(super) struct StoredProposal {
    pub proposal_id: u64,
    pub proposal: zcash_client_backend::proposal::Proposal<
        send::WalletFeeRule,
        zcash_client_sqlite::ReceivedNoteId,
    >,
    pub proposed_tx_version: Option<zcash_primitives::transaction::TxVersion>,
    pub network: WalletNetwork,
    pub account_id: AccountUuid,
    pub send_flow_id: String,
    pub ovk_policy: StoredOvkPolicy,
}

/// Outgoing viewing key policy fixed when a proposal is created.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum StoredOvkPolicy {
    Sender,
    /// Gift Card claims: the link's seed is a shared bearer secret, so its
    /// OVK must not be able to recover the recipient address.
    Discard,
}

impl StoredOvkPolicy {
    pub(super) fn to_ovk_policy(self) -> zcash_client_backend::wallet::OvkPolicy {
        match self {
            Self::Sender => zcash_client_backend::wallet::OvkPolicy::Sender,
            Self::Discard => zcash_client_backend::wallet::OvkPolicy::Discard,
        }
    }
}

/// Target height from the scan queue's chain tip. Unlike
/// `get_target_and_anchor_heights`, this does not require an anchor
/// checkpoint at any confirmation depth.
pub(super) fn wallet_target_height(
    db: &WalletDatabase,
) -> Result<Option<zcash_client_backend::data_api::wallet::TargetHeight>, String> {
    Ok(db
        .chain_height()
        .map_err(|e| e.to_string())?
        .map(|height| zcash_client_backend::data_api::wallet::TargetHeight::from(height + 1)))
}

#[derive(Clone)]
pub(super) struct StoredProposalLock {
    pub inputs: Vec<zcash_client_backend::wallet::OutputRef>,
    pub network: WalletNetwork,
    pub db_path: String,
    pub owner: zcash_client_backend::wallet::LockOwner,
    pub send_flow_id: String,
}

/// Caller holds the wallet write lock. Recovery metadata precedes wallet locks
/// so a process killed during creation can release only its own inputs.
pub(super) fn reserve_proposal_inputs(
    db: &mut WalletDatabase,
    db_path: &str,
    network: WalletNetwork,
    inputs: Vec<zcash_client_backend::wallet::OutputRef>,
    expiry: BlockHeight,
    flow_id: &str,
) -> Result<(u64, zcash_client_backend::wallet::LockOwner), String> {
    use zcash_client_backend::{data_api::OutputLockStore, wallet::LockOwner};
    proposal_locks::require_active_session()?;
    if flow_id.trim().is_empty() {
        return Err("Signing flow ID must not be empty".into());
    }
    let owner = LockOwner::random(&mut voting_crypto_deps::rand::rngs::OsRng);
    proposal_locks::persist(db_path, owner, &inputs, expiry)?;
    if let Err(error) = db.lock_outputs(&inputs, owner, expiry) {
        let cleanup = proposal_locks::remove(db_path, owner);
        return Err(format!(
            "Lock proposal inputs: {error:?}; cleanup: {cleanup:?}"
        ));
    }
    let mut store = match PROPOSAL_STORE.lock() {
        Ok(store) => store,
        Err(error) => {
            // Keep recovery rows if releasing an input fails.
            for input in &inputs {
                db.unlock_output(input, owner)
                    .map_err(|e| format!("Release proposal after poisoned store: {e}"))?;
            }
            proposal_locks::release_with_timeout(db_path, owner, READ_DB_BUSY_TIMEOUT)?;
            return Err(format!("Lock proposal store: {error}"));
        }
    };
    let id = store.next_id;
    store.next_id += 1;
    store.locks.insert(
        id,
        StoredProposalLock {
            inputs,
            network,
            db_path: db_path.to_string(),
            owner,
            send_flow_id: flow_id.to_string(),
        },
    );
    Ok((id, owner))
}

pub(super) static PROPOSAL_STORE: std::sync::LazyLock<Mutex<ProposalStore>> =
    std::sync::LazyLock::new(|| {
        Mutex::new(ProposalStore {
            proposals: HashMap::new(),
            transfers: HashMap::new(),
            locks: HashMap::new(),
            broadcasting: Default::default(),
            next_id: 1,
        })
    });

pub(super) struct ProposalStore {
    pub proposals: HashMap<u64, StoredProposal>,
    /// Key switches and payments from new keys, which no ordinary proposal can describe.
    pub transfers: HashMap<u64, key_switch::Transfer>,
    pub locks: HashMap<u64, StoredProposalLock>,
    /// Proposals a [`ProposalBroadcast`] owns.
    broadcasting: std::collections::HashSet<u64>,
    pub next_id: u64,
}

/// The right to submit a hardware-signed proposal and settle its inputs, held
/// until the result is stored. A second submission is refused without cleanup,
/// since the inputs belong to the first.
pub(super) struct ProposalBroadcast(u64);

impl ProposalBroadcast {
    /// Claims `proposal_id` and returns its input lock.
    pub(super) fn claim(
        proposal_id: u64,
        send_flow_id: &str,
    ) -> Result<(Self, StoredProposalLock), String> {
        let claimed = PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock error: {e}"))?
            .broadcasting
            .insert(proposal_id);
        if !claimed {
            return Err("Proposal broadcast already in progress".into());
        }
        let claim = Self(proposal_id);
        let lock = stored_proposal_lock(proposal_id, send_flow_id)?;
        Ok((claim, lock))
    }
}

impl Drop for ProposalBroadcast {
    fn drop(&mut self) {
        if let Ok(mut store) = PROPOSAL_STORE.lock() {
            store.broadcasting.remove(&self.0);
        }
    }
}

pub(super) fn consume_stored_proposal(
    proposal_id: u64,
    send_flow_id: &str,
    not_found_message: &str,
) -> Result<StoredProposal, String> {
    proposal_locks::require_active_session()?;
    let mut store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock error: {e}"))?;

    match store.proposals.get(&proposal_id) {
        Some(stored) if stored.send_flow_id == send_flow_id => {}
        Some(_) => {
            log::warn!("proposal store: send flow mismatch for proposal_id={proposal_id}");
            return Err("Send flow mismatch".to_string());
        }
        None => return Err(not_found_message.to_string()),
    }

    store
        .proposals
        .remove(&proposal_id)
        .ok_or_else(|| not_found_message.to_string())
}

pub(super) fn stored_proposal_lock(
    proposal_id: u64,
    send_flow_id: &str,
) -> Result<StoredProposalLock, String> {
    proposal_locks::require_active_session()?;
    let store = PROPOSAL_STORE
        .lock()
        .map_err(|e| format!("Lock error: {e}"))?;
    match store.locks.get(&proposal_id) {
        Some(lock) if lock.send_flow_id == send_flow_id => Ok(lock.clone()),
        Some(_) => {
            log::warn!("proposal store: lock send flow mismatch for proposal_id={proposal_id}");
            Err("Send flow mismatch".to_string())
        }
        None => Err("Proposal input lock not found".to_string()),
    }
}

fn unlock_stored_proposal(
    proposal_id: u64,
    send_flow_id: &str,
    lock: StoredProposalLock,
    allow_durable: bool,
) -> Result<(), String> {
    with_wallet_db_write_lock("sync.unlock_stored_proposal", || {
        unlock_stored_proposal_locked(
            proposal_id,
            send_flow_id,
            &lock,
            allow_durable,
            WALLET_DB_BUSY_TIMEOUT,
        )
    })
}

/// Caller holds the wallet write lock. Shutdown uses zero SQLite busy timeout:
/// contention is left to recovery instead of restarting another multi-second wait.
fn unlock_stored_proposal_locked(
    proposal_id: u64,
    send_flow_id: &str,
    lock: &StoredProposalLock,
    allow_durable: bool,
    db_timeout: std::time::Duration,
) -> Result<(), String> {
    let metadata_timeout = db_timeout.min(READ_DB_BUSY_TIMEOUT);
    let mut db = open_wallet_db_with_timeout(&lock.db_path, lock.network, db_timeout)?;
    // The wallet write lock is always acquired before the proposal-store
    // mutex (the same order used while creating proposals). Re-checking
    // here prevents a retain call that won the race from being followed by
    // a stale DB unlock.
    let mut store = if db_timeout.is_zero() {
        PROPOSAL_STORE
            .try_lock()
            .map_err(|e| format!("Shutdown proposal cleanup deferred: {e}"))?
    } else {
        PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock proposal store before DB unlock: {e}"))?
    };
    let current = match store.locks.get(&proposal_id) {
        Some(current) if current.send_flow_id == send_flow_id => current.clone(),
        Some(_) => return Err("Send flow mismatch before DB unlock".to_string()),
        None => return Ok(()),
    };
    if !allow_durable
        && proposal_locks::is_durable_with_timeout(
            &current.db_path,
            current.owner,
            metadata_timeout,
        )?
    {
        return Ok(());
    }
    use zcash_client_backend::data_api::OutputLockStore;
    for input in &current.inputs {
        db.unlock_output(input, current.owner)
            .map_err(|e| format!("Unlock abandoned proposal input: {e}"))?;
    }
    proposal_locks::release_with_timeout(&current.db_path, current.owner, metadata_timeout)?;
    store.locks.remove(&proposal_id);
    Ok(())
}

pub(super) fn finish_stored_proposal(
    proposal_id: u64,
    send_flow_id: &str,
    release_inputs: bool,
) -> Result<(), String> {
    finish_stored_proposal_inner(proposal_id, send_flow_id, release_inputs, true)
}

/// Releases the proposal of a broadcast that failed with nothing sent. A
/// `checkpointed` reservation belongs to a durable record (a Vault deposit
/// attempt), which releases it when that record closes: it stays retained.
pub(super) fn release_failed_proposal(
    proposal_id: u64,
    send_flow_id: &str,
    checkpointed: bool,
) -> Result<(), String> {
    finish_stored_proposal_inner(proposal_id, send_flow_id, true, !checkpointed)
}

fn finish_stored_proposal_inner(
    proposal_id: u64,
    send_flow_id: &str,
    release_inputs: bool,
    allow_durable: bool,
) -> Result<(), String> {
    let lock = {
        let mut store = PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock proposal store for finish: {e}"))?;
        let Some(lock) = store.locks.get(&proposal_id).cloned() else {
            return Ok(());
        };
        if lock.send_flow_id != send_flow_id {
            return Err("Send flow mismatch".to_string());
        }
        if !release_inputs {
            store.locks.remove(&proposal_id);
            drop(store);
            return proposal_locks::remove(&lock.db_path, lock.owner);
        }
        lock.clone()
    };

    // The DB helper re-checks ownership while holding both locks. On DB
    // failure the owner record remains in place, allowing an idempotent retry.
    unlock_stored_proposal(proposal_id, send_flow_id, lock, allow_durable)
}

pub(super) fn discard_stored_proposal(proposal_id: u64, send_flow_id: &str) -> Result<(), String> {
    let should_release = {
        let mut store = PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock proposal store for discard: {e}"))?;
        match store.proposals.get(&proposal_id) {
            Some(stored) if stored.send_flow_id == send_flow_id => {
                store.proposals.remove(&proposal_id);
                true
            }
            Some(_) => return Err("Send flow mismatch".to_string()),
            None => match store.locks.get(&proposal_id) {
                Some(lock) if lock.send_flow_id == send_flow_id => {
                    store.transfers.remove(&proposal_id);
                    true
                }
                Some(_) => return Err("Send flow mismatch".to_string()),
                None => false,
            },
        }
    };
    if should_release {
        finish_stored_proposal_inner(proposal_id, send_flow_id, true, false)?;
    }
    Ok(())
}

/// Removes all in-memory capability to reuse or explicitly unlock a proposal,
/// while leaving its wallet-level input lock to expire at its original height.
///
/// This is used when a broadcast may have reached the network but local
/// transaction storage did not complete. Releasing the DB lock in that state
/// could allow an immediate conflicting send.
pub(super) fn retain_stored_proposal_lock_until_expiry(
    proposal_id: u64,
    send_flow_id: &str,
) -> Result<(), String> {
    let lock = {
        let store = PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock proposal store to inspect retained DB lock: {e}"))?;
        match store.locks.get(&proposal_id) {
            Some(lock) if lock.send_flow_id == send_flow_id => Some(lock.clone()),
            Some(_) => return Err("Send flow mismatch".to_string()),
            None => None,
        }
    };
    let Some(lock) = lock else {
        return Ok(());
    };

    with_wallet_db_write_lock("sync.retain_stored_proposal_lock", || {
        let mut store = PROPOSAL_STORE
            .lock()
            .map_err(|e| format!("Lock proposal store to retain DB lock: {e}"))?;
        let Some(current) = store.locks.get(&proposal_id) else {
            return Ok(());
        };
        if current.send_flow_id != send_flow_id || current.owner != lock.owner {
            return Err("Send flow changed before retaining DB lock".to_string());
        }
        proposal_locks::mark_retain_until_expiry(&lock.db_path, lock.owner)?;
        if let Some(proposal) = store.proposals.get(&proposal_id) {
            if proposal.send_flow_id != send_flow_id {
                return Err("Send flow mismatch".to_string());
            }
            store.proposals.remove(&proposal_id);
        }
        // Remove the unlock capability in the same critical section as the
        // replayable proposal. A concurrent discard can therefore observe
        // either the complete pre-retain state or the complete retained state,
        // never the gap between them.
        store.locks.remove(&proposal_id);
        Ok(())
    })
}

/// Persist the point of no automatic cancellation before the first RPC. The
/// write lock orders this transition against shutdown and ordinary discard.
/// Returns whether this call made the transition; an earlier attempt that did
/// may have sent the transaction.
pub(super) fn mark_proposal_broadcast_started(
    proposal_id: u64,
    send_flow_id: &str,
) -> Result<bool, String> {
    with_wallet_db_write_lock("sync.begin_hardware_broadcast", || {
        let lock = stored_proposal_lock(proposal_id, send_flow_id)?;
        let started = proposal_locks::is_durable_with_timeout(
            &lock.db_path,
            lock.owner,
            READ_DB_BUSY_TIMEOUT,
        )?;
        proposal_locks::mark_retain_until_expiry(&lock.db_path, lock.owner)?;
        Ok(!started)
    })
}

/// Reopens cancellation after [`mark_proposal_broadcast_started`] made the
/// transition and nothing was sent. On failure the inputs stay locked until
/// expiry, as they would without this.
pub(super) fn clear_unsent_proposal_broadcast(proposal_id: u64, send_flow_id: &str) {
    let cleared = with_wallet_db_write_lock("sync.clear_unsent_hardware_broadcast", || {
        let lock = stored_proposal_lock(proposal_id, send_flow_id)?;
        proposal_locks::clear_unsent_broadcast(&lock.db_path, lock.owner)
    });
    if let Err(error) = cleared {
        log::warn!("hardware broadcast: unsent reservation stays locked until expiry: {error}");
    }
}

/// Best-effort normal shutdown. Never waits on device approval or network I/O.
/// Startup recovery handles interruption of this cleanup, including SIGKILL.
pub fn shutdown_signing_reservations() -> Result<(), String> {
    use std::time::{Duration, Instant};

    proposal_locks::begin_shutdown();
    // Leave headroom within Dart's 300ms exit budget for bridge dispatch. This
    // deadline bounds lock acquisition and stops starting further cleanup work;
    // an already running SQLite operation is never forcibly interrupted.
    let deadline = Instant::now() + Duration::from_millis(250);
    crate::wallet::db::with_wallet_db_write_lock_until(
        "sync.shutdown_signing_reservations",
        deadline,
        || {
            // Never inspect an empty store before draining accepted creators.
            // If that drain times out, leave every reservation for startup.
            let proposals = {
                let store = PROPOSAL_STORE
                    .try_lock()
                    .map_err(|e| format!("Shutdown proposal snapshot deferred: {e}"))?;
                store
                    .locks
                    .iter()
                    .map(|(id, lock)| (*id, lock.clone()))
                    .collect::<Vec<_>>()
            };
            let mut errors = Vec::new();
            for (id, lock) in proposals {
                if Instant::now() >= deadline {
                    errors.push("Remaining shutdown cleanup deferred to startup recovery".into());
                    break;
                }
                // Recheck durable ownership under the same DB write lock.
                // The closed session gate already prevents replaying proposals.
                if let Err(error) = unlock_stored_proposal_locked(
                    id,
                    &lock.send_flow_id,
                    &lock,
                    false,
                    Duration::ZERO,
                ) {
                    errors.push(error);
                }
            }
            if errors.is_empty() {
                Ok(())
            } else {
                Err(errors.join("; "))
            }
        },
    )?
}

// ======================== Helpers ========================

pub fn get_blocks_dir(cache_path: &str) -> String {
    format!("{cache_path}/blocks")
}

#[cfg(test)]
mod tests {
    //! Regression tests for PROPOSAL_STORE lifecycle.
    //!
    //! These tests cover the parts of the proposal store that don't require a
    //! real wallet DB (note selection, fee computation, etc. are upstream of
    //! anything testable in isolation). Specifically:
    //!
    //! - `discard_proposal` is idempotent and tolerates nonexistent IDs
    //!   (called from the Dart cancel path and possibly more than once).
    //! - `create_pczt_from_proposal` returns a clean "not found" error for
    //!   an unknown ID instead of panicking or corrupting state — this is
    //!   the path that fires on a replay attempt after the proposal has
    //!   already been consumed.
    //!
    //! A full insert→consume→replay test would require constructing a real
    //! `Proposal<WalletFeeRule, ReceivedNoteId>`, which in turn needs a
    //! live wallet DB with spendable notes and a lightwalletd chain tip.
    //! That belongs in an integration test, not a unit test here.

    use super::*;

    #[test]
    fn sync_completion_requires_matching_persisted_tip() {
        assert!(is_completed_sync_status(100, 100, Some(100)));
        assert!(!is_completed_sync_status(100, 100, None));
        assert!(!is_completed_sync_status(100, 100, Some(99)));
        assert!(!is_completed_sync_status(99, 100, Some(100)));
        assert!(!is_completed_sync_status(0, 0, Some(0)));
    }

    #[test]
    fn sync_progress_preserves_pre_scan_birthday_height_without_wallet_summary() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let phrase = crate::wallet::keys::generate_mnemonic();
        let seed = crate::wallet::keys::mnemonic_to_seed(&phrase).unwrap();

        crate::wallet::keys::init_db_and_create_account(
            db_path,
            WalletNetwork::Regtest,
            &seed,
            Some(1_000),
            "test",
        )
        .unwrap();
        update_chain_tip(db_path, WalletNetwork::Regtest, 1_100).unwrap();

        let progress = get_sync_progress(db_path, WalletNetwork::Regtest).unwrap();
        assert_eq!(progress.scanned_height, 999);
        assert_eq!(progress.chain_tip_height, 1_100);
        assert!(progress.is_syncing);
        assert!(!progress.is_complete);
    }

    #[test]
    fn wallet_scan_heights_uses_one_sqlite_snapshot() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let phrase = crate::wallet::keys::generate_mnemonic();
        let seed = crate::wallet::keys::mnemonic_to_seed(&phrase).unwrap();

        crate::wallet::keys::init_db_and_create_account(
            db_path,
            WalletNetwork::Regtest,
            &seed,
            Some(1_000),
            "test",
        )
        .unwrap();
        update_chain_tip(db_path, WalletNetwork::Regtest, 1_100).unwrap();

        let mut db = open_wallet_db_for_read(db_path, WalletNetwork::Regtest).unwrap();
        let heights = wallet_scan_heights_in_snapshot(&mut db, || {
            let writer = rusqlite::Connection::open(db_path).unwrap();
            writer
                .execute("UPDATE accounts SET birthday_height = 500", [])
                .unwrap();
        })
        .unwrap();

        assert_eq!(heights, Some((999, 1_100)));
        let updated_birthday: u32 = rusqlite::Connection::open(db_path)
            .unwrap()
            .query_row("SELECT MIN(birthday_height) FROM accounts", [], |row| {
                row.get(0)
            })
            .unwrap();
        assert_eq!(updated_birthday, 500);
    }

    /// Pull a proposal ID that is guaranteed not to collide with anything a
    /// concurrent test might have inserted. We use a fresh counter so each
    /// call yields a distinct u64.
    fn unique_proposal_id() -> u64 {
        use std::sync::atomic::{AtomicU64, Ordering};
        // Start well above next_id's initial value (1) to avoid any overlap
        // with proposals that a parallel test might genuinely insert.
        static COUNTER: AtomicU64 = AtomicU64::new(1_000_000_000);
        COUNTER.fetch_add(1, Ordering::Relaxed)
    }

    /// A real mainnet unified address (same vector the account-derivation
    /// tests in `api::wallet` use).
    const MAINNET_UA: &str = "u1flce76a85e0zvdtrqaqj59mdk2mv35d074lafaeej5s09qjm4vflc9gndayyxt37v6tekfg\
                              ram4p9209ygugkz7es438hc9gsujwmcm0trr7zt5lcz8xmpfg9rqyfyznc83ax697lc5ur3ne\
                              m8wwyen732wemtxcg6lxr4n2agm437m2";

    /// A real regtest unified address (the vector `tests/regtest_import.rs`
    /// imports).
    const REGTEST_UA: &str = "uregtest1ykjd398elks624qyz0d0vffn6vpqkl6atp2wsr9795eql4kw47hwlffxyyfakv0\
                              l2twj635fpmxmeu3tzyrfhf5s9eg9ea8gsa0srdfwjudp3fs0qaaqxvkxr364a8vjy3y9vgl\
                              m7lf8rs0vsev9p5mzky52rq4wkr5lhc842vuf5lhn";

    fn assert_valid(address: &str, network: WalletNetwork, expected_type: &str) {
        assert!(matches!(
            validate_address(address, network).unwrap(),
            AddressValidation::Valid { address_type, .. } if address_type == expected_type
        ));
    }

    fn assert_wrong_network(address: &str, network: WalletNetwork, expected_type: &str) {
        assert_eq!(
            validate_address(address, network).unwrap(),
            AddressValidation::WrongNetwork {
                address_type: expected_type.to_string()
            }
        );
    }

    #[test]
    fn validate_address_offers_tex_only_for_network_valid_p2pkh() {
        use zcash_address::ToAddress;
        use zcash_protocol::consensus::Parameters;
        for network in [
            WalletNetwork::Main,
            WalletNetwork::Test,
            WalletNetwork::Regtest,
        ] {
            let hash = [7; 20];
            let address =
                zcash_address::ZcashAddress::from_transparent_p2pkh(network.network_type(), hash)
                    .to_string();
            let AddressValidation::Valid {
                tex_address: Some(tex),
                vault_unsupported: false,
                ..
            } = validate_address(&address, network).unwrap()
            else {
                panic!("missing TEX destination");
            };
            assert_eq!(
                tex,
                zcash_address::ZcashAddress::from_tex(network.network_type(), hash).to_string()
            );
            assert!(matches!(
                validate_address(&tex, network).unwrap(),
                AddressValidation::Valid {
                    tex_address: None,
                    vault_unsupported: false,
                    ..
                }
            ));
            let p2sh =
                zcash_address::ZcashAddress::from_transparent_p2sh(network.network_type(), hash)
                    .to_string();
            assert!(matches!(
                validate_address(&p2sh, network).unwrap(),
                AddressValidation::Valid {
                    tex_address: None,
                    ..
                }
            ));
        }
        let mainnet = zcash_address::ZcashAddress::from_transparent_p2pkh(
            zcash_protocol::consensus::NetworkType::Main,
            [7; 20],
        )
        .to_string();
        assert!(matches!(
            validate_address(&mainnet, WalletNetwork::Test).unwrap(),
            AddressValidation::WrongNetwork { .. }
        ));
        assert!(validate_address("t1invalid", WalletNetwork::Main).is_err());
    }

    #[test]
    fn validate_address_classifies_tex_addresses() {
        use zcash_address::ToAddress;

        assert_valid(
            "tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte",
            WalletNetwork::Main,
            "tex",
        );
        assert_valid(
            "textest1qyqszqgpqyqszqgpqyqszqgpqyqszqgpfcjgfy",
            WalletNetwork::Test,
            "tex",
        );
        // TEX has its own regtest encoding and no testnet-on-regtest
        // tolerance, unlike transparent P2PKH/P2SH.
        let tex_regtest = zcash_address::ZcashAddress::from_tex(
            zcash_protocol::consensus::NetworkType::Regtest,
            [0; 20],
        )
        .to_string();
        assert_valid(&tex_regtest, WalletNetwork::Regtest, "tex");
        assert_wrong_network(
            "textest1qyqszqgpqyqszqgpqyqszqgpqyqszqgpfcjgfy",
            WalletNetwork::Regtest,
            "tex",
        );
    }

    /// Sapling addresses are the one shielded kind with no regtest tolerance
    /// either: the vector is derived, not hard-coded, so it stays valid if the
    /// encoding crate changes its own test data.
    #[test]
    fn a_unified_address_without_an_orchard_receiver_is_a_sapling_one() {
        use zcash_keys::{address::UnifiedAddress, keys::UnifiedSpendingKey};

        let ufvk =
            UnifiedSpendingKey::from_seed(&WalletNetwork::Main, &[7; 32], zip32::AccountId::ZERO)
                .unwrap()
                .to_unified_full_viewing_key();
        let sapling = Some(ufvk.sapling().unwrap().default_address().1);
        let orchard = Some(
            ufvk.orchard()
                .unwrap()
                .address_at(0u32, orchard::keys::Scope::External),
        );
        let p2pkh = Some(transparent::address::TransparentAddress::PublicKeyHash(
            [7; 20],
        ));
        for (orchard, transparent, kind) in [
            (None, None, "sapling"),
            (None, p2pkh, "sapling"),
            (orchard, None, "unified"),
        ] {
            let address = UnifiedAddress::from_receivers(orchard, sapling, transparent, None, None)
                .unwrap()
                .encode(&WalletNetwork::Main);
            assert_valid(&address, WalletNetwork::Main, kind);
        }
    }

    #[test]
    fn validate_address_classifies_sapling_addresses_per_network() {
        use zcash_address::ToAddress;
        use zcash_protocol::consensus::NetworkType;

        let esk = sapling_crypto::zip32::ExtendedSpendingKey::master(&[7u8; 32]);
        let (_, payment_address) = esk.default_address();
        let raw = payment_address.to_bytes();
        let mainnet = zcash_address::ZcashAddress::from_sapling(NetworkType::Main, raw).to_string();
        let testnet = zcash_address::ZcashAddress::from_sapling(NetworkType::Test, raw).to_string();
        let regtest =
            zcash_address::ZcashAddress::from_sapling(NetworkType::Regtest, raw).to_string();
        assert!(mainnet.starts_with("zs1"));
        assert!(testnet.starts_with("ztestsapling1"));

        assert_valid(&mainnet, WalletNetwork::Main, "sapling");
        assert_valid(&testnet, WalletNetwork::Test, "sapling");
        assert_valid(&regtest, WalletNetwork::Regtest, "sapling");
        assert_wrong_network(&mainnet, WalletNetwork::Test, "sapling");
        assert_wrong_network(&testnet, WalletNetwork::Main, "sapling");
        assert_wrong_network(&testnet, WalletNetwork::Regtest, "sapling");
    }

    #[test]
    fn validate_address_accepts_unified_addresses_on_their_own_network() {
        assert_valid(MAINNET_UA, WalletNetwork::Main, "unified");
        assert_valid(REGTEST_UA, WalletNetwork::Regtest, "unified");
    }

    #[test]
    fn validate_address_reports_wrong_network_for_other_networks() {
        // The bug this exists for: a mainnet build used to call these valid,
        // and the send only failed later, at proposal time.
        assert_wrong_network(MAINNET_UA, WalletNetwork::Test, "unified");
        assert_wrong_network(MAINNET_UA, WalletNetwork::Regtest, "unified");
        assert_wrong_network(REGTEST_UA, WalletNetwork::Main, "unified");
        assert_wrong_network(
            "tex1s2rt77ggv6q989lr49rkgzmh5slsksa9khdgte",
            WalletNetwork::Test,
            "tex",
        );
        assert_wrong_network(
            "textest1qyqszqgpqyqszqgpqyqszqgpqyqszqgpfcjgfy",
            WalletNetwork::Main,
            "tex",
        );
    }

    /// Testnet and regtest share one transparent prefix, so `convert_if_network`
    /// deliberately accepts a `tm…` address while running on regtest. We keep
    /// that tolerance rather than adding prefix rules of our own.
    #[test]
    fn validate_address_keeps_transparent_testnet_regtest_tolerance() {
        use zcash_address::ToAddress;

        let testnet_p2pkh = zcash_address::ZcashAddress::from_transparent_p2pkh(
            zcash_protocol::consensus::NetworkType::Test,
            [0; 20],
        )
        .to_string();

        assert_valid(&testnet_p2pkh, WalletNetwork::Test, "transparent");
        assert_valid(&testnet_p2pkh, WalletNetwork::Regtest, "transparent");
        assert_wrong_network(&testnet_p2pkh, WalletNetwork::Main, "transparent");
    }

    #[test]
    fn validate_address_rejects_invalid_address() {
        assert!(validate_address("not-an-address", WalletNetwork::Main).is_err());
        assert!(validate_address("", WalletNetwork::Main).is_err());
        assert!(validate_address(MAINNET_UA.trim_end_matches('2'), WalletNetwork::Main).is_err());
    }

    #[test]
    fn validate_address_rejects_sprout_addresses() {
        use zcash_address::ToAddress;

        let sprout = zcash_address::ZcashAddress::from_sprout(
            zcash_protocol::consensus::NetworkType::Main,
            [0; 64],
        )
        .to_string();

        // Sprout is unsupported on every network, including the one it names.
        assert!(validate_address(&sprout, WalletNetwork::Main).is_err());
        assert!(validate_address(&sprout, WalletNetwork::Test).is_err());
    }

    #[test]
    fn discard_proposal_is_idempotent_for_missing_id() {
        // Should not panic, should not poison the mutex.
        let id = unique_proposal_id();
        discard_proposal(id, "missing-flow").unwrap();
        discard_proposal(id, "missing-flow").unwrap(); // second call must also be a no-op
    }

    #[tokio::test]
    async fn create_pczt_from_proposal_errors_for_missing_id() {
        // A replay attempt (or a bogus ID from stale UI state) must surface
        // a clean "not found" error rather than panicking or creating a
        // bogus PCZT. We pass an invalid db_path because the "not found"
        // check fires before any DB work; if the behavior regresses to
        // touching the DB first, this test will reveal it via a different
        // error message.
        let id = unique_proposal_id();
        let result = create_pczt_from_proposal(
            "/nonexistent/path/that/should/not/exist.db",
            "https://unused.invalid",
            WalletNetwork::Main,
            id,
            "missing-flow",
        )
        .await;

        match result {
            Err(msg) => {
                assert!(
                    msg.message.contains("Proposal not found"),
                    "expected 'Proposal not found' error, got: {msg}"
                );
            }
            Ok(_) => panic!("create_pczt_from_proposal succeeded for unknown id {id}"),
        }
    }

    #[tokio::test]
    async fn discard_proposal_after_create_pczt_failure_is_still_noop() {
        // Simulates the Dart `finally` cleanup path: after create_pczt
        // fails with "not found" (so the proposal was never there), the
        // finally block still calls discard_proposal. That call must be
        // safe even though the ID has never been in the store.
        let id = unique_proposal_id();
        let _ = create_pczt_from_proposal(
            "/nonexistent/path/that/should/not/exist.db",
            "https://unused.invalid",
            WalletNetwork::Main,
            id,
            "missing-flow",
        )
        .await;
        discard_proposal(id, "missing-flow").unwrap(); // cleanup must not panic
    }
}

#[cfg(test)]
pub(crate) use transactions::resubmission_tests::populate_recovery_wallet;
