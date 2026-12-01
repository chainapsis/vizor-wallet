use std::{
    collections::{BTreeMap, HashSet},
    path::{Path, PathBuf},
    sync::{Mutex, OnceLock},
};

use redb::{Database, ReadableDatabase, ReadableTable, TableDefinition};
use serde::{Deserialize, Serialize};
use zcash_protocol::{consensus::BlockHeight, zip318::BlockSpacing};

use crate::wallet::{db::WalletDbReader, keys, network::WalletNetwork};

pub(crate) const RECEIVE_CACHE_SIDECAR_SUFFIX: &str = ".receive.redb";
// Keep v3 completions: existing accounts opt into recovery by re-importing.
const CACHE_VERSION: u32 = 3;
const CACHE_TABLE: TableDefinition<&str, &str> = TableDefinition::new("transparent_receive");
const TRANSPARENT_UTXO_REQUERY_LOOKBACK: u64 = 100;
/// The internal UTXO refresh interval in 75-second blocks, about 25 minutes.
const INTERNAL_UTXO_REFRESH_INTERVAL: u32 = 20;

#[cfg(any(target_os = "android", target_os = "ios"))]
const REDB_CACHE_SIZE_BYTES: usize = 256 * 1024;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
const REDB_CACHE_SIZE_BYTES: usize = 1024 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
struct CacheRecord {
    version: u32,
    network: String,
    dirty: bool,
    refreshed_scanned_height: Option<u64>,
    external_addresses: Vec<CachedExternalAddress>,
    #[serde(default)]
    utxo_sweep_next_offset: usize,
    #[serde(default)]
    utxo_checked_heights: Vec<CachedUtxoCheck>,
    // Encoded addresses avoid collisions between external and internal child indices.
    #[serde(default)]
    non_external_checked_heights: BTreeMap<String, u64>,
    #[serde(default)]
    last_external_sweep_at: Option<u64>,
    #[serde(default)]
    internal_sweep_next_offset: usize,
    #[serde(default)]
    last_internal_sweep_at: Option<u64>,
    // Old Ledger builds invalidated via a SQLite epoch. Retire those completions
    // once, including a rewind that committed before its sidecar was refreshed.
    // Main's v3 records lack this field and keep their valid completion heights.
    #[serde(default, rename = "rewind_epoch", skip_serializing)]
    legacy_rewind_epoch: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
struct CachedExternalAddress {
    child_index: u32,
    address: String,
    has_received: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
struct CachedUtxoCheck {
    child_index: u32,
    next_start_height: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct TransparentUtxoRefreshBatch {
    pub addresses: Vec<String>,
    pub child_indices: Vec<u32>,
    pub start_height: u64,
    pub next_sweep_offset: Option<usize>,
}

pub(crate) fn sidecar_path(db_path: &str) -> PathBuf {
    PathBuf::from(format!("{db_path}{RECEIVE_CACHE_SIDECAR_SUFFIX}"))
}

pub(crate) fn get_clean_address(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Option<String>, String> {
    with_cache_lock(|| {
        let path = sidecar_path(db_path);
        if !path.exists() {
            return Ok(None);
        }

        let db = open_existing_db(&path)?;
        let read_txn = db
            .begin_read()
            .map_err(|e| format!("transparent receive cache read txn: {e}"))?;
        let table = match read_txn.open_table(CACHE_TABLE) {
            Ok(table) => table,
            Err(redb::TableError::TableDoesNotExist(_)) => return Ok(None),
            Err(e) => return Err(format!("transparent receive cache open table: {e}")),
        };
        let Some(value) = table
            .get(account_uuid)
            .map_err(|e| format!("transparent receive cache get: {e}"))?
        else {
            return Ok(None);
        };

        let Some(record) = clean_record_from_json(value.value(), network)? else {
            return Ok(None);
        };

        Ok(keys::first_unused_external_transparent_address(
            &record.as_external_transparent_addresses(),
        ))
    })
}

pub(crate) fn get_recent_addresses(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    limit: u32,
) -> Result<Option<Vec<String>>, String> {
    if limit == 0 {
        return Ok(Some(Vec::new()));
    }

    with_cache_lock(|| {
        let path = sidecar_path(db_path);
        if !path.exists() {
            return Ok(None);
        }

        let db = open_existing_db(&path)?;
        let read_txn = db
            .begin_read()
            .map_err(|e| format!("transparent receive cache read txn: {e}"))?;
        let table = match read_txn.open_table(CACHE_TABLE) {
            Ok(table) => table,
            Err(redb::TableError::TableDoesNotExist(_)) => return Ok(None),
            Err(e) => return Err(format!("transparent receive cache open table: {e}")),
        };
        let Some(value) = table
            .get(account_uuid)
            .map_err(|e| format!("transparent receive cache get: {e}"))?
        else {
            return Ok(None);
        };

        let Some(record) = clean_record_from_json(value.value(), network)? else {
            return Ok(None);
        };
        Ok(Some(keys::recent_external_transparent_addresses(
            &record.as_external_transparent_addresses(),
            limit.min(100) as usize,
        )))
    })
}

pub(crate) fn mark_account_dirty(db_path: &str, account_uuid: &str) -> Result<(), String> {
    with_cache_lock(|| {
        let path = sidecar_path(db_path);
        if !path.exists() {
            return Ok(());
        }

        let db = open_existing_db(&path)?;
        let write_txn = db
            .begin_write()
            .map_err(|e| format!("transparent receive cache write txn: {e}"))?;
        {
            let mut table = write_txn
                .open_table(CACHE_TABLE)
                .map_err(|e| format!("transparent receive cache open table: {e}"))?;
            let encoded_record = {
                let Some(value) = table
                    .get(account_uuid)
                    .map_err(|e| format!("transparent receive cache get: {e}"))?
                else {
                    return Ok(());
                };
                value.value().to_string()
            };
            let mut record: CacheRecord = serde_json::from_str(&encoded_record)
                .map_err(|e| format!("transparent receive cache decode: {e}"))?;
            retire_legacy_completion(&mut record);
            record.dirty = true;
            let encoded = serde_json::to_string(&record)
                .map_err(|e| format!("transparent receive cache encode: {e}"))?;
            table
                .insert(account_uuid, encoded.as_str())
                .map_err(|e| format!("transparent receive cache insert: {e}"))?;
        }
        write_txn
            .commit()
            .map_err(|e| format!("transparent receive cache commit: {e}"))
    })
}

/// Marks every cached account dirty, so reads fall back to the wallet DB
/// until a refresh rewrites each record clean. Reads only the sidecar, never
/// creates one, and marks all records in one write or none.
pub(crate) fn mark_all_dirty(db_path: &str) -> Result<(), String> {
    with_cache_lock(|| {
        let path = sidecar_path(db_path);
        if !path.exists() {
            return Ok(());
        }

        let db = open_existing_db(&path)?;
        let write_txn = db
            .begin_write()
            .map_err(|e| format!("transparent receive cache write txn: {e}"))?;
        {
            let mut table = match write_txn.open_table(CACHE_TABLE) {
                Ok(table) => table,
                Err(redb::TableError::TableDoesNotExist(_)) => return Ok(()),
                Err(e) => return Err(format!("transparent receive cache open table: {e}")),
            };
            let mut records = Vec::new();
            for entry in table
                .iter()
                .map_err(|e| format!("transparent receive cache iterate: {e}"))?
            {
                let (key, value) =
                    entry.map_err(|e| format!("transparent receive cache entry: {e}"))?;
                records.push((key.value().to_string(), value.value().to_string()));
            }
            for (account_uuid, encoded_record) in records {
                let mut record: CacheRecord = serde_json::from_str(&encoded_record)
                    .map_err(|e| format!("transparent receive cache decode: {e}"))?;
                if record.dirty {
                    continue;
                }
                retire_legacy_completion(&mut record);
                record.dirty = true;
                let encoded = serde_json::to_string(&record)
                    .map_err(|e| format!("transparent receive cache encode: {e}"))?;
                table
                    .insert(account_uuid.as_str(), encoded.as_str())
                    .map_err(|e| format!("transparent receive cache insert: {e}"))?;
            }
        }
        write_txn
            .commit()
            .map_err(|e| format!("transparent receive cache commit: {e}"))
    })
}

pub(crate) fn delete_account(db_path: &str, account_uuid: &str) -> Result<(), String> {
    with_cache_lock(|| {
        let path = sidecar_path(db_path);
        if !path.exists() {
            return Ok(());
        }

        let db = open_existing_db(&path)?;
        let write_txn = db
            .begin_write()
            .map_err(|e| format!("transparent receive cache write txn: {e}"))?;
        {
            let mut table = match write_txn.open_table(CACHE_TABLE) {
                Ok(table) => table,
                Err(redb::TableError::TableDoesNotExist(_)) => return Ok(()),
                Err(e) => return Err(format!("transparent receive cache open table: {e}")),
            };
            table
                .remove(account_uuid)
                .map_err(|e| format!("transparent receive cache remove: {e}"))?;
        }
        write_txn
            .commit()
            .map_err(|e| format!("transparent receive cache commit: {e}"))
    })
}

pub(crate) fn refresh_account_from_wallet_db(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    scanned_height: Option<u64>,
) -> Result<String, String> {
    let addresses = keys::get_external_transparent_receive_addresses_from_db(
        db_path,
        network,
        Some(account_uuid),
    )?;
    if let Err(e) =
        write_clean_addresses(db_path, network, account_uuid, &addresses, scanned_height)
    {
        log::warn!(
            "transparent receive cache: failed to write clean addresses for account {}: {}",
            account_uuid,
            e
        );
    }
    keys::first_unused_external_transparent_address(&addresses)
        .ok_or_else(|| "No unused external transparent receive address available".to_string())
}

pub(crate) fn refresh_all_from_wallet_db(
    reader: &mut WalletDbReader<'_>,
    network: WalletNetwork,
    scanned_height: Option<u64>,
) -> Result<usize, String> {
    let db_path = reader.path();
    let conn = reader.connection()?;
    let account_uuids = keys::list_account_uuids(conn)?;
    let mut refreshed = 0;
    for account_uuid in account_uuids {
        match refresh_account_cache(conn, db_path, network, &account_uuid, scanned_height) {
            Ok(()) => refreshed += 1,
            Err(e) => log::warn!(
                "transparent receive cache: refresh failed for account {}: {}",
                account_uuid,
                e
            ),
        }
    }
    Ok(refreshed)
}

pub(crate) fn refresh_account_cache_from_wallet_db(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    scanned_height: Option<u64>,
) -> Result<(), String> {
    let conn = crate::wallet::sync::open_readonly_conn(db_path)?;
    refresh_account_cache(&conn, db_path, network, account_uuid, scanned_height)
}

fn refresh_account_cache(
    conn: &rusqlite::Connection,
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    scanned_height: Option<u64>,
) -> Result<(), String> {
    let addresses = keys::external_transparent_receive_addresses(conn, Some(account_uuid))?;
    write_clean_addresses(db_path, network, account_uuid, &addresses, scanned_height)
}

pub(crate) fn plan_external_utxo_refresh(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    addresses: &[keys::ExternalTransparentAddress],
    account_birthday_height: u64,
    safety_start_height: u64,
    recent_limit: usize,
    sweep_limit: usize,
) -> Result<Vec<TransparentUtxoRefreshBatch>, String> {
    let discovery_addresses = all_external_addresses(addresses);
    let cached_external_addresses = projected_external_addresses(addresses);
    with_cache_lock(|| {
        let path = sidecar_path(db_path);
        // Keep the handle through the existing planning commit. The read
        // transaction ends before that commit, and the handle is dropped
        // before any network work starts.
        let db = path.exists().then(|| open_existing_db(&path)).transpose()?;
        let existing = match &db {
            Some(db) => compatible_record(read_open_record(db, account_uuid)?, network),
            None => None,
        };
        let mut record = existing.unwrap_or_else(|| empty_record(network, None));
        record.version = CACHE_VERSION;
        record.network = network_cache_key(network).to_string();
        record.dirty = false;
        record.utxo_checked_heights = preserved_utxo_checked_heights(&record, &discovery_addresses);
        record.external_addresses = cached_external_addresses;

        let batches = external_utxo_refresh_batches(
            &discovery_addresses,
            &record.utxo_checked_heights,
            record.utxo_sweep_next_offset,
            account_birthday_height,
            safety_start_height,
            recent_limit,
            sweep_limit,
        );
        let db = match db {
            Some(db) => db,
            None => open_or_create_db(&path)?,
        };
        write_open_record(&db, account_uuid, &record)?;
        Ok(batches)
    })
}

pub(crate) fn mark_utxo_refresh_batch_complete(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    child_indices: &[u32],
    next_start_height: u64,
    next_sweep_offset: Option<usize>,
) -> Result<(), String> {
    if child_indices.is_empty() {
        return Ok(());
    }

    let mut record = match read_compatible_record(db_path, network, account_uuid)? {
        Some(record) => record,
        None => return Ok(()),
    };
    let mut checked = record
        .utxo_checked_heights
        .iter()
        .map(|entry| (entry.child_index, entry.next_start_height))
        .collect::<BTreeMap<_, _>>();
    for child_index in child_indices.iter().copied() {
        checked.insert(child_index, next_start_height);
    }
    record.utxo_checked_heights = checked
        .into_iter()
        .map(|(child_index, next_start_height)| CachedUtxoCheck {
            child_index,
            next_start_height,
        })
        .collect();
    if let Some(next_sweep_offset) = next_sweep_offset {
        record.utxo_sweep_next_offset = next_sweep_offset;
        record.last_external_sweep_at = Some(now_seconds());
    }

    write_record(db_path, account_uuid, &record)
}

/// Whether [`INTERNAL_UTXO_REFRESH_INTERVAL`] has passed since the completion
/// height `checked` (a past tip + 1), measured in time across NU7 activation.
fn internal_refresh_due(network: WalletNetwork, checked: u64, tip: u64) -> bool {
    let checked = BlockHeight::from_u32(u32::try_from(checked).unwrap_or(u32::MAX));
    let due = BlockSpacing::for_network(&network).advance(checked, INTERNAL_UTXO_REFRESH_INTERVAL);
    u64::from(u32::from(due)) <= tip.saturating_add(1)
}

/// Internal/change receivers have their own completion map. A v3 record without
/// this optional field deliberately treats them as unchecked; external progress
/// is retained. Completion is written only after wallet outputs are committed.
pub(crate) fn plan_non_external_utxo_refresh(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    addresses: &[String],
    birthday: u64,
    safety: u64,
    internal_addresses: &HashSet<String>,
    tip: u64,
) -> Result<Vec<(Vec<String>, u64)>, String> {
    let existing = read_compatible_record(db_path, network, account_uuid)?;
    let mut record = existing
        .clone()
        .unwrap_or_else(|| empty_record(network, None));
    let known: HashSet<_> = addresses.iter().collect();
    record
        .non_external_checked_heights
        .retain(|address, _| known.contains(address));
    // Planning never advances completion. Avoid a disk commit when nothing changed.
    if existing.as_ref() != Some(&record) {
        write_record(db_path, account_uuid, &record)?;
    }
    // Completion stores tip + 1. Use the oldest checked internal address to
    // refresh the checked group together; new discoveries cannot postpone it.
    let internal_due = addresses
        .iter()
        .filter(|address| internal_addresses.contains(*address))
        .filter_map(|address| record.non_external_checked_heights.get(address))
        .min()
        .is_some_and(|height| internal_refresh_due(network, *height, tip));
    let mut unchecked = Vec::new();
    let mut checked = Vec::new();
    for address in addresses {
        match record.non_external_checked_heights.get(address) {
            None => unchecked.push(address.clone()),
            Some(_) if !internal_addresses.contains(address) || internal_due => {
                checked.push(address.clone());
            }
            Some(_) => {}
        }
    }
    unchecked.sort();
    checked.sort();
    // Match main's multi-address request shape, separating only genesis discovery
    // from incremental refresh so a new address does not rewind its neighbors.
    Ok([unchecked, checked]
        .into_iter()
        .filter(|group| !group.is_empty())
        .map(|group| {
            let start = group
                .iter()
                .map(|address| {
                    record
                        .non_external_checked_heights
                        .get(address)
                        .map(|height| {
                            height
                                .saturating_sub(TRANSPARENT_UTXO_REQUERY_LOOKBACK)
                                .max(birthday.min(safety))
                        })
                        .unwrap_or(0)
                })
                .min()
                .unwrap_or(0);
            (group, start)
        })
        .collect())
}

pub(crate) fn mark_non_external_utxo_refresh_complete(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    addresses: &[String],
    next_start_height: u64,
) -> Result<(), String> {
    mark_non_external_utxo_refresh_complete_with_sweep(
        db_path,
        network,
        account_uuid,
        addresses,
        next_start_height,
        None,
    )
}

pub(crate) fn mark_non_external_utxo_refresh_complete_with_sweep(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    addresses: &[String],
    next_start_height: u64,
    next_sweep_offset: Option<usize>,
) -> Result<(), String> {
    let Some(mut record) = read_compatible_record(db_path, network, account_uuid)? else {
        return Ok(());
    };
    for address in addresses {
        record
            .non_external_checked_heights
            .insert(address.clone(), next_start_height);
    }
    if let Some(offset) = next_sweep_offset {
        record.internal_sweep_next_offset = offset;
        record.last_internal_sweep_at = Some(now_seconds());
    }
    write_record(db_path, account_uuid, &record)
}

/// Invalidate before truncating SQLite. A crash between the two writes can only
/// cause extra queries, never let a rewound wallet skip previously checked data.
/// Reset all completions rather than clamping to the rewind height: a reorg can
/// resurrect an older output whose *spend*, not receipt, was in the removed fork.
pub(crate) fn invalidate_utxo_checks(db_path: &str) -> Result<(), String> {
    for uuid in keys::list_account_uuids_from_db(db_path)? {
        if let Some(mut record) = read_record(db_path, &uuid)? {
            record.utxo_checked_heights.clear();
            record.non_external_checked_heights.clear();
            record.utxo_sweep_next_offset = 0;
            record.last_external_sweep_at = None;
            record.internal_sweep_next_offset = 0;
            record.last_internal_sweep_at = None;
            write_record(db_path, &uuid, &record)?;
        }
    }
    Ok(())
}

fn write_clean_addresses(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    addresses: &[keys::ExternalTransparentAddress],
    scanned_height: Option<u64>,
) -> Result<(), String> {
    let full_external_addresses = all_external_addresses(addresses);
    let mut record = read_compatible_record(db_path, network, account_uuid)?
        .unwrap_or_else(|| empty_record(network, scanned_height));
    record.utxo_checked_heights = preserved_utxo_checked_heights(&record, &full_external_addresses);
    record.external_addresses = projected_external_addresses(addresses);
    record.dirty = false;
    record.refreshed_scanned_height = scanned_height;
    write_record(db_path, account_uuid, &record)
}

fn all_external_addresses(
    addresses: &[keys::ExternalTransparentAddress],
) -> Vec<CachedExternalAddress> {
    let mut external_addresses = addresses
        .iter()
        .filter(|address| !address.address.is_empty())
        .map(|address| CachedExternalAddress {
            child_index: address.child_index,
            address: address.address.clone(),
            has_received: address.has_received,
        })
        .collect::<Vec<_>>();
    external_addresses.sort_by_key(|address| address.child_index);
    external_addresses
}

fn projected_external_addresses(
    addresses: &[keys::ExternalTransparentAddress],
) -> Vec<CachedExternalAddress> {
    let first_unused_index = addresses
        .iter()
        .filter(|address| !address.address.is_empty() && !address.has_received)
        .map(|address| address.child_index)
        .min();

    let mut external_addresses = addresses
        .iter()
        .filter(|address| {
            !address.address.is_empty()
                && (address.has_received || Some(address.child_index) == first_unused_index)
        })
        .map(|address| CachedExternalAddress {
            child_index: address.child_index,
            address: address.address.clone(),
            has_received: address.has_received,
        })
        .collect::<Vec<_>>();
    external_addresses.sort_by_key(|address| address.child_index);
    external_addresses
}

fn external_utxo_refresh_batches(
    addresses: &[CachedExternalAddress],
    utxo_checked_heights: &[CachedUtxoCheck],
    utxo_sweep_next_offset: usize,
    account_birthday_height: u64,
    safety_start_height: u64,
    recent_limit: usize,
    sweep_limit: usize,
) -> Vec<TransparentUtxoRefreshBatch> {
    if addresses.is_empty() {
        return Vec::new();
    }

    let mut eligible = addresses.to_vec();
    eligible.sort_by_key(|address| std::cmp::Reverse(address.child_index));

    let recent = eligible
        .iter()
        .take(recent_limit)
        .cloned()
        .collect::<Vec<_>>();
    let old = eligible
        .iter()
        .skip(recent.len())
        .cloned()
        .collect::<Vec<_>>();

    let checked_heights = utxo_checked_heights
        .iter()
        .map(|entry| (entry.child_index, entry.next_start_height))
        .collect::<BTreeMap<_, _>>();
    let mut batches = split_refresh_batches(
        recent,
        &checked_heights,
        account_birthday_height,
        safety_start_height,
        None,
    );
    if !old.is_empty() && sweep_limit > 0 {
        let offset = utxo_sweep_next_offset % old.len();
        let take = sweep_limit.min(old.len());
        let selected = (0..take)
            .map(|i| old[(offset + i) % old.len()].clone())
            .collect::<Vec<_>>();
        batches.extend(split_refresh_batches(
            selected,
            &checked_heights,
            account_birthday_height,
            safety_start_height,
            Some((offset + take) % old.len()),
        ));
    }

    batches
}

fn split_refresh_batches(
    addresses: Vec<CachedExternalAddress>,
    checked: &BTreeMap<u32, u64>,
    birthday: u64,
    safety: u64,
    next_sweep_offset: Option<usize>,
) -> Vec<TransparentUtxoRefreshBatch> {
    let (unchecked, checked_addresses): (Vec<_>, Vec<_>) = addresses
        .into_iter()
        .partition(|address| !checked.contains_key(&address.child_index));
    let mut batches = [unchecked, checked_addresses]
        .into_iter()
        .filter_map(|addresses| refresh_batch(addresses, checked, birthday, safety, None))
        .collect::<Vec<_>>();
    if let Some(last) = batches.last_mut() {
        last.next_sweep_offset = next_sweep_offset;
    }
    batches
}

fn refresh_batch(
    addresses: Vec<CachedExternalAddress>,
    checked_heights: &BTreeMap<u32, u64>,
    account_birthday_height: u64,
    safety_start_height: u64,
    next_sweep_offset: Option<usize>,
) -> Option<TransparentUtxoRefreshBatch> {
    if addresses.is_empty() {
        return None;
    }

    let initial_start_height = account_birthday_height.min(safety_start_height);
    let start_height = addresses
        .iter()
        .map(|address| {
            checked_heights
                .get(&address.child_index)
                .copied()
                .map(|height| {
                    height
                        .saturating_sub(TRANSPARENT_UTXO_REQUERY_LOOKBACK)
                        .max(initial_start_height)
                })
                .unwrap_or(0)
        })
        .min()
        .unwrap_or(0);
    Some(TransparentUtxoRefreshBatch {
        addresses: addresses
            .iter()
            .map(|address| address.address.clone())
            .collect(),
        child_indices: addresses
            .iter()
            .map(|address| address.child_index)
            .collect(),
        start_height,
        next_sweep_offset,
    })
}

fn preserved_utxo_checked_heights(
    record: &CacheRecord,
    external_addresses: &[CachedExternalAddress],
) -> Vec<CachedUtxoCheck> {
    let known = external_addresses
        .iter()
        .map(|address| address.child_index)
        .collect::<HashSet<_>>();
    record
        .utxo_checked_heights
        .iter()
        .filter(|entry| known.contains(&entry.child_index))
        .map(|entry| (entry.child_index, entry.next_start_height))
        .collect::<BTreeMap<_, _>>()
        .into_iter()
        .map(|(child_index, next_start_height)| CachedUtxoCheck {
            child_index,
            next_start_height,
        })
        .collect()
}

fn empty_record(network: WalletNetwork, scanned_height: Option<u64>) -> CacheRecord {
    CacheRecord {
        version: CACHE_VERSION,
        network: network_cache_key(network).to_string(),
        dirty: false,
        refreshed_scanned_height: scanned_height,
        external_addresses: Vec::new(),
        utxo_sweep_next_offset: 0,
        utxo_checked_heights: Vec::new(),
        non_external_checked_heights: BTreeMap::new(),
        last_external_sweep_at: None,
        internal_sweep_next_offset: 0,
        last_internal_sweep_at: None,
        legacy_rewind_epoch: None,
    }
}

fn write_record(db_path: &str, account_uuid: &str, record: &CacheRecord) -> Result<(), String> {
    with_cache_lock(|| {
        let db = open_or_create_db(&sidecar_path(db_path))?;
        write_open_record(&db, account_uuid, record)
    })
}

fn write_open_record(
    db: &Database,
    account_uuid: &str,
    record: &CacheRecord,
) -> Result<(), String> {
    let encoded = serde_json::to_string(record)
        .map_err(|e| format!("transparent receive cache encode: {e}"))?;
    let write_txn = db
        .begin_write()
        .map_err(|e| format!("transparent receive cache write txn: {e}"))?;
    {
        let mut table = write_txn
            .open_table(CACHE_TABLE)
            .map_err(|e| format!("transparent receive cache open table: {e}"))?;
        table
            .insert(account_uuid, encoded.as_str())
            .map_err(|e| format!("transparent receive cache insert: {e}"))?;
    }
    write_txn
        .commit()
        .map_err(|e| format!("transparent receive cache commit: {e}"))
}

fn open_existing_db(path: &Path) -> Result<Database, String> {
    let mut builder = Database::builder();
    builder.set_cache_size(REDB_CACHE_SIZE_BYTES);
    builder
        .open(path)
        .map_err(|e| format!("transparent receive cache open: {e}"))
}

fn open_or_create_db(path: &Path) -> Result<Database, String> {
    let mut builder = Database::builder();
    builder.set_cache_size(REDB_CACHE_SIZE_BYTES);
    builder
        .create(path)
        .map_err(|e| format!("transparent receive cache create/open: {e}"))
}

fn network_cache_key(network: WalletNetwork) -> &'static str {
    match network {
        WalletNetwork::Main => "main",
        WalletNetwork::Test => "test",
        WalletNetwork::Regtest => "regtest",
    }
}

fn retire_legacy_completion(record: &mut CacheRecord) {
    if record.legacy_rewind_epoch.take().is_some() {
        record.utxo_checked_heights.clear();
        record.non_external_checked_heights.clear();
        record.utxo_sweep_next_offset = 0;
        record.internal_sweep_next_offset = 0;
        record.last_external_sweep_at = None;
        record.last_internal_sweep_at = None;
    }
}

fn read_compatible_record(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<Option<CacheRecord>, String> {
    Ok(compatible_record(
        read_record(db_path, account_uuid)?,
        network,
    ))
}

fn compatible_record(record: Option<CacheRecord>, network: WalletNetwork) -> Option<CacheRecord> {
    let mut record = record?;
    if record.version == CACHE_VERSION && record.network == network_cache_key(network) {
        retire_legacy_completion(&mut record);
        Some(record)
    } else {
        None
    }
}

fn read_record(db_path: &str, account_uuid: &str) -> Result<Option<CacheRecord>, String> {
    with_cache_lock(|| {
        let path = sidecar_path(db_path);
        if !path.exists() {
            return Ok(None);
        }

        let db = open_existing_db(&path)?;
        read_open_record(&db, account_uuid)
    })
}

fn read_open_record(db: &Database, account_uuid: &str) -> Result<Option<CacheRecord>, String> {
    let read_txn = db
        .begin_read()
        .map_err(|e| format!("transparent receive cache read txn: {e}"))?;
    let table = match read_txn.open_table(CACHE_TABLE) {
        Ok(table) => table,
        Err(redb::TableError::TableDoesNotExist(_)) => return Ok(None),
        Err(e) => return Err(format!("transparent receive cache open table: {e}")),
    };
    let Some(value) = table
        .get(account_uuid)
        .map_err(|e| format!("transparent receive cache get: {e}"))?
    else {
        return Ok(None);
    };
    serde_json::from_str(value.value())
        .map(Some)
        .map_err(|e| format!("transparent receive cache decode: {e}"))
}

fn clean_record_from_json(
    json: &str,
    network: WalletNetwork,
) -> Result<Option<CacheRecord>, String> {
    let record: CacheRecord =
        serde_json::from_str(json).map_err(|e| format!("transparent receive cache decode: {e}"))?;
    if record.version != CACHE_VERSION
        || record.network != network_cache_key(network)
        || record.dirty
    {
        return Ok(None);
    }
    Ok(Some(record))
}

impl CacheRecord {
    fn as_external_transparent_addresses(&self) -> Vec<keys::ExternalTransparentAddress> {
        self.external_addresses
            .iter()
            .map(|address| keys::ExternalTransparentAddress {
                child_index: address.child_index,
                address: address.address.clone(),
                has_received: address.has_received,
            })
            .collect()
    }
}

fn with_cache_lock<T>(operation: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    static CACHE_LOCK: OnceLock<Mutex<()>> = OnceLock::new();
    let lock = CACHE_LOCK.get_or_init(|| Mutex::new(()));
    let _guard = match lock.lock() {
        Ok(guard) => guard,
        Err(poisoned) => {
            log::error!("transparent receive cache lock poisoned; continuing");
            poisoned.into_inner()
        }
    };
    operation()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read_cached_record(db_path: &str, account_uuid: &str) -> CacheRecord {
        let db = open_existing_db(&sidecar_path(db_path)).unwrap();
        let read_txn = db.begin_read().unwrap();
        let table = read_txn.open_table(CACHE_TABLE).unwrap();
        let value = table.get(account_uuid).unwrap().unwrap();
        serde_json::from_str(value.value()).unwrap()
    }

    fn test_addresses(count: u32) -> Vec<keys::ExternalTransparentAddress> {
        (0..count)
            .map(|child_index| keys::ExternalTransparentAddress {
                child_index,
                address: format!("t1child{child_index}"),
                has_received: false,
            })
            .collect()
    }

    #[test]
    fn external_utxo_planning_cleans_dirty_record_without_advancing_completion() {
        let dir = tempfile::tempdir().unwrap();
        let db_path = dir.path().join("wallet.db");
        let path = db_path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let addresses = test_addresses(2);
        let plan =
            || plan_external_utxo_refresh(path, network, "a", &addresses, 0, 0, 2, 0).unwrap();
        assert_eq!(plan()[0].start_height, 0);
        mark_utxo_refresh_batch_complete(path, network, "a", &[0, 1], 2_001, None).unwrap();
        let checked = read_cached_record(path, "a");
        mark_account_dirty(path, "a").unwrap();
        assert!(read_cached_record(path, "a").dirty);

        assert_eq!(plan()[0].start_height, 1_901);
        assert_eq!(read_cached_record(path, "a"), checked);
    }

    #[test]
    fn initial_lookup_and_new_children_start_at_genesis_then_refresh_incrementally() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let addresses = test_addresses(2);
        let plan = plan_external_utxo_refresh(
            path,
            WalletNetwork::Main,
            "a",
            &addresses,
            500,
            500,
            20,
            20,
        )
        .unwrap();
        assert_eq!(plan[0].start_height, 0);
        // Simulate cancellation: planning alone never completes the initial lookup.
        let retry = plan_external_utxo_refresh(
            path,
            WalletNetwork::Main,
            "a",
            &addresses,
            500,
            500,
            20,
            20,
        )
        .unwrap();
        assert_eq!(plan, retry);
        mark_utxo_refresh_batch_complete(
            path,
            WalletNetwork::Main,
            "a",
            &plan[0].child_indices,
            1001,
            None,
        )
        .unwrap();
        let grown = test_addresses(3);
        write_clean_addresses(path, WalletNetwork::Main, "a", &grown, Some(1000)).unwrap();
        let plan =
            plan_external_utxo_refresh(path, WalletNetwork::Main, "a", &grown, 500, 500, 20, 20)
                .unwrap();
        assert_eq!(plan.len(), 2);
        assert_eq!(
            (plan[0].child_indices.clone(), plan[0].start_height),
            (vec![2], 0)
        );
        assert_eq!(
            (plan[1].child_indices.clone(), plan[1].start_height),
            (vec![1, 0], 901)
        );
    }

    #[test]
    fn legacy_v3_external_progress_survives_and_internal_progress_is_independent() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        // Exact legacy shape: no optional internal completion field.
        let record: CacheRecord = serde_json::from_value(serde_json::json!({
            "version": 3, "network": "main", "dirty": false,
            "refreshed_scanned_height": 1000,
            "external_addresses": [{"child_index": 0, "address": "t1child0", "has_received": false}],
            "utxo_sweep_next_offset": 0,
            "utxo_checked_heights": [{"child_index": 0, "next_start_height": 1001}]
        })).unwrap();
        write_record(path, "a", &record).unwrap();
        let external = test_addresses(1);
        let plan =
            plan_external_utxo_refresh(path, WalletNetwork::Main, "a", &external, 500, 500, 20, 20)
                .unwrap();
        assert_eq!(plan[0].start_height, 901);
        let internal = vec!["t1internal0".to_string()];
        let plan = plan_non_external_utxo_refresh(
            path,
            WalletNetwork::Main,
            "a",
            &internal,
            500,
            500,
            &internal.iter().cloned().collect(),
            1000,
        )
        .unwrap();
        assert_eq!(plan[0].1, 0);
        mark_non_external_utxo_refresh_complete(path, WalletNetwork::Main, "a", &internal, 1001)
            .unwrap();
        write_clean_addresses(path, WalletNetwork::Main, "a", &external, Some(1000)).unwrap();
        assert_eq!(
            plan_non_external_utxo_refresh(
                path,
                WalletNetwork::Main,
                "a",
                &internal,
                500,
                500,
                &internal.iter().cloned().collect(),
                1020
            )
            .unwrap()[0]
                .1,
            901
        );
        let mut grown = internal.clone();
        grown.push("t1internal1".to_string());
        let plan = plan_non_external_utxo_refresh(
            path,
            WalletNetwork::Main,
            "a",
            &grown,
            500,
            500,
            &internal.iter().cloned().collect(),
            1000,
        )
        .unwrap();
        assert_eq!(plan, vec![(vec![grown[1].clone()], 0)]);
        delete_account(path, "a").unwrap();
        assert_eq!(
            plan_external_utxo_refresh(path, WalletNetwork::Main, "a", &external, 500, 500, 20, 20)
                .unwrap()[0]
                .start_height,
            0
        );
    }

    #[test]
    fn internal_interval_groups_addresses_and_retries_without_advancing_completion() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let addresses: Vec<_> = (0..200).map(|i| format!("internal{i:03}")).collect();
        let internal = addresses.iter().cloned().collect();
        let plan = |tip| {
            plan_non_external_utxo_refresh(
                path,
                WalletNetwork::Main,
                "a",
                &addresses,
                500,
                500,
                &internal,
                tip,
            )
            .unwrap()
        };
        assert_eq!(plan(1000), vec![(addresses.clone(), 0)]);
        assert_eq!(plan(1000), vec![(addresses.clone(), 0)]);
        // Successful empty responses also complete discovery.
        mark_non_external_utxo_refresh_complete(path, WalletNetwork::Main, "a", &addresses, 1001)
            .unwrap();
        assert!(plan(1000).is_empty());
        let request_count: usize = (1001..=1020).map(|tip| plan(tip).len()).sum();
        assert_eq!(request_count, 1);
        let due = vec![(addresses.clone(), 901)];
        assert_eq!(plan(1020), due);
        assert_eq!(
            plan(1020),
            due,
            "planning/cancellation does not advance completion"
        );
        // An older cache can contain differently aged entries. The unfinished
        // portion keeps the group due, even after partial completion.
        mark_non_external_utxo_refresh_complete(
            path,
            WalletNetwork::Main,
            "a",
            &addresses[..100],
            1021,
        )
        .unwrap();
        assert_eq!(plan(1020), due);
        mark_non_external_utxo_refresh_complete(path, WalletNetwork::Main, "a", &addresses, 1021)
            .unwrap();
        assert!(plan(1039).is_empty());
        assert_eq!(plan(1040), vec![(addresses, 921)]);
    }

    #[test]
    fn internal_new_discovery_does_not_postpone_refresh_or_throttle_other_scopes() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let old = "internal0".to_string();
        let new = "internal1".to_string();
        let other = "ephemeral".to_string();
        let internal = [old.clone(), new.clone()].into_iter().collect();
        let plan = |addresses: &[String], tip| {
            plan_non_external_utxo_refresh(
                path,
                WalletNetwork::Main,
                "a",
                addresses,
                950,
                950,
                &internal,
                tip,
            )
            .unwrap()
        };
        let initial = vec![old.clone(), other.clone()];
        assert_eq!(plan(&initial, 1000).len(), 1);
        mark_non_external_utxo_refresh_complete(path, WalletNetwork::Main, "a", &initial, 1001)
            .unwrap();
        assert_eq!(plan(&initial, 1000), vec![(vec![other.clone()], 950)]);
        let grown = vec![old.clone(), new.clone(), other.clone()];
        assert_eq!(
            plan(&grown, 1005),
            vec![(vec![new.clone()], 0), (vec![other.clone()], 950)]
        );
        mark_non_external_utxo_refresh_complete(
            path,
            WalletNetwork::Main,
            "a",
            &[new.clone(), other.clone()],
            1006,
        )
        .unwrap();
        assert_eq!(plan(&grown, 1019), vec![(vec![other.clone()], 950)]);
        assert_eq!(plan(&grown, 1020), vec![(vec![other, old, new], 950)]);
    }

    #[test]
    fn internal_refresh_interval_keeps_its_duration_across_nu7() {
        const NU7: u64 = 3_543_405;
        let due = |checked, tip| internal_refresh_due(WalletNetwork::Main, checked, tip);
        // 20 blocks before activation, 60 from it, prorated across it.
        assert!(!due(1_000, 1_018) && due(1_000, 1_019));
        assert!(!due(NU7, NU7 + 58) && due(NU7, NU7 + 59));
        assert!(!due(NU7 - 5, NU7 + 43) && due(NU7 - 5, NU7 + 44));
        assert!(!due(NU7 - 20, NU7 - 2) && due(NU7 - 20, NU7 - 1));
        // Regtest leaves NU7 unscheduled.
        assert!(internal_refresh_due(WalletNetwork::Regtest, NU7, NU7 + 19));
    }

    #[test]
    fn clean_cache_roundtrip() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();

        assert_eq!(
            get_clean_address(db_path, WalletNetwork::Main, "account-1").unwrap(),
            None
        );

        write_clean_addresses(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &[
                keys::ExternalTransparentAddress {
                    child_index: 0,
                    address: "t1used".to_string(),
                    has_received: true,
                },
                keys::ExternalTransparentAddress {
                    child_index: 1,
                    address: "t1exampleaddress".to_string(),
                    has_received: false,
                },
            ],
            Some(42),
        )
        .unwrap();

        assert_eq!(
            get_clean_address(db_path, WalletNetwork::Main, "account-1").unwrap(),
            Some("t1exampleaddress".to_string())
        );
        assert_eq!(
            get_clean_address(db_path, WalletNetwork::Test, "account-1").unwrap(),
            None
        );
    }

    #[test]
    fn recent_cache_returns_current_and_lower_external_addresses() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();

        write_clean_addresses(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &[
                keys::ExternalTransparentAddress {
                    child_index: 0,
                    address: "t1child0".to_string(),
                    has_received: true,
                },
                keys::ExternalTransparentAddress {
                    child_index: 1,
                    address: "t1child1".to_string(),
                    has_received: true,
                },
                keys::ExternalTransparentAddress {
                    child_index: 2,
                    address: "t1child2".to_string(),
                    has_received: false,
                },
                keys::ExternalTransparentAddress {
                    child_index: 3,
                    address: "t1child3".to_string(),
                    has_received: false,
                },
            ],
            Some(42),
        )
        .unwrap();

        assert_eq!(
            get_recent_addresses(db_path, WalletNetwork::Main, "account-1", 3).unwrap(),
            Some(vec![
                "t1child2".to_string(),
                "t1child1".to_string(),
                "t1child0".to_string()
            ])
        );
    }

    #[test]
    fn clean_cache_stores_used_addresses_and_only_the_first_unused_address() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();

        write_clean_addresses(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &[
                keys::ExternalTransparentAddress {
                    child_index: 0,
                    address: "t1child0".to_string(),
                    has_received: true,
                },
                keys::ExternalTransparentAddress {
                    child_index: 1,
                    address: "t1child1".to_string(),
                    has_received: true,
                },
                keys::ExternalTransparentAddress {
                    child_index: 2,
                    address: "t1child2".to_string(),
                    has_received: false,
                },
                keys::ExternalTransparentAddress {
                    child_index: 3,
                    address: "t1child3".to_string(),
                    has_received: false,
                },
                keys::ExternalTransparentAddress {
                    child_index: 4,
                    address: "t1child4".to_string(),
                    has_received: false,
                },
            ],
            Some(42),
        )
        .unwrap();

        let record = read_cached_record(db_path, "account-1");
        let cached = record
            .external_addresses
            .iter()
            .map(|address| {
                (
                    address.child_index,
                    address.address.as_str(),
                    address.has_received,
                )
            })
            .collect::<Vec<_>>();

        assert_eq!(
            cached,
            vec![
                (0, "t1child0", true),
                (1, "t1child1", true),
                (2, "t1child2", false),
            ]
        );
    }

    #[test]
    fn external_utxo_plan_uses_full_gap_window_but_stores_compact_receive_cache() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let addresses = (0..5)
            .map(|child_index| keys::ExternalTransparentAddress {
                child_index,
                address: format!("t1child{child_index}"),
                has_received: false,
            })
            .collect::<Vec<_>>();

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();

        assert_eq!(batches.len(), 1);
        assert_eq!(batches[0].child_indices, vec![4, 3, 2, 1, 0]);
        let record = read_cached_record(db_path, "account-1");
        let cached = record
            .external_addresses
            .iter()
            .map(|address| {
                (
                    address.child_index,
                    address.address.as_str(),
                    address.has_received,
                )
            })
            .collect::<Vec<_>>();
        assert_eq!(cached, vec![(0, "t1child0", false)]);

        mark_utxo_refresh_batch_complete(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &batches[0].child_indices,
            1_000,
            batches[0].next_sweep_offset,
        )
        .unwrap();
        write_clean_addresses(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            Some(42),
        )
        .unwrap();
        let record = read_cached_record(db_path, "account-1");
        assert_eq!(
            record
                .utxo_checked_heights
                .iter()
                .map(|entry| (entry.child_index, entry.next_start_height))
                .collect::<Vec<_>>(),
            vec![(0, 1_000), (1, 1_000), (2, 1_000), (3, 1_000), (4, 1_000),]
        );

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();
        assert_eq!(
            batches[0].start_height,
            1_000 - TRANSPARENT_UTXO_REQUERY_LOOKBACK
        );
    }

    #[test]
    fn external_utxo_plan_refreshes_recent_and_sweeps_old_addresses() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let addresses = (0..45)
            .map(|child_index| keys::ExternalTransparentAddress {
                child_index,
                address: format!("t1child{child_index}"),
                has_received: child_index < 44,
            })
            .collect::<Vec<_>>();

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();

        assert_eq!(batches.len(), 2);
        assert_eq!(batches[0].child_indices.first().copied(), Some(44));
        assert_eq!(batches[0].child_indices.last().copied(), Some(25));
        assert_eq!(batches[0].start_height, 0);
        assert_eq!(batches[1].child_indices.first().copied(), Some(24));
        assert_eq!(batches[1].child_indices.last().copied(), Some(5));
        assert_eq!(batches[1].next_sweep_offset, Some(20));

        mark_utxo_refresh_batch_complete(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &batches[1].child_indices,
            201,
            batches[1].next_sweep_offset,
        )
        .unwrap();

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();
        assert_eq!(batches[1].child_indices, vec![4, 3, 2, 1, 0]);
        assert_eq!(batches[1].start_height, 0);
        assert_eq!(batches[1].next_sweep_offset, None);
        assert_eq!(batches[2].child_indices.first().copied(), Some(24));
        assert_eq!(batches[2].child_indices.last().copied(), Some(10));
        assert_eq!(batches[2].start_height, 101);
        assert_eq!(batches[2].next_sweep_offset, Some(15));
    }

    #[test]
    fn external_utxo_plan_uses_checked_height_with_lookback() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let addresses = (0..3)
            .map(|child_index| keys::ExternalTransparentAddress {
                child_index,
                address: format!("t1child{child_index}"),
                has_received: child_index < 2,
            })
            .collect::<Vec<_>>();

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();
        mark_utxo_refresh_batch_complete(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &batches[0].child_indices,
            1_000,
            batches[0].next_sweep_offset,
        )
        .unwrap();

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();

        assert_eq!(
            batches[0].start_height,
            1_000 - TRANSPARENT_UTXO_REQUERY_LOOKBACK
        );
    }

    #[test]
    fn external_utxo_plan_does_not_rewind_checked_height_below_initial_start() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();
        let addresses = (0..2)
            .map(|child_index| keys::ExternalTransparentAddress {
                child_index,
                address: format!("t1child{child_index}"),
                has_received: child_index == 0,
            })
            .collect::<Vec<_>>();

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();
        mark_utxo_refresh_batch_complete(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &batches[0].child_indices,
            120,
            batches[0].next_sweep_offset,
        )
        .unwrap();

        let batches = plan_external_utxo_refresh(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &addresses,
            100,
            150,
            20,
            20,
        )
        .unwrap();

        assert_eq!(batches[0].start_height, 100);
    }

    #[test]
    fn legacy_epoch_completions_are_retired_once_without_invalidating_main_v3() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let uuid = "ledger";
        let external = test_addresses(2);
        plan_external_utxo_refresh(path, network, uuid, &external, 0, 0, 10, 20).unwrap();
        mark_utxo_refresh_batch_complete(path, network, uuid, &[0, 1], 1001, Some(0)).unwrap();
        // Simulate the previous v3 schema after SQLite may already have rewound.
        let mut json = serde_json::to_value(read_cached_record(path, uuid)).unwrap();
        json["rewind_epoch"] = serde_json::json!(0);
        let db = open_existing_db(&sidecar_path(path)).unwrap();
        let txn = db.begin_write().unwrap();
        txn.open_table(CACHE_TABLE)
            .unwrap()
            .insert(uuid, json.to_string().as_str())
            .unwrap();
        txn.commit().unwrap();
        drop(db);
        mark_account_dirty(path, uuid).unwrap();
        let batches =
            plan_external_utxo_refresh(path, network, uuid, &external, 0, 0, 10, 20).unwrap();
        assert!(batches.iter().all(|b| b.start_height == 0));
        assert_eq!(ledger_sweep_due(path, network, uuid).unwrap(), (true, true));
        mark_utxo_refresh_batch_complete(path, network, uuid, &[0, 1], 901, None).unwrap();
        let batches =
            plan_external_utxo_refresh(path, network, uuid, &external, 0, 0, 10, 20).unwrap();
        assert!(batches.iter().all(|b| b.start_height == 801));
        assert!(read_cached_record(path, uuid).legacy_rewind_epoch.is_none());
    }

    #[test]
    fn internal_cache_is_bounded_persistent_and_independent_of_external() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let addresses = (0..1000)
            .map(|i| (i, format!("internal-{i}")))
            .collect::<Vec<_>>();
        write_record(path, "account", &empty_record(WalletNetwork::Main, None)).unwrap();
        let mut seen = HashSet::new();
        for round in 0..50 {
            let batches =
                plan_internal_utxo_refresh(path, WalletNetwork::Main, "account", &addresses, 5, 20)
                    .unwrap();
            assert_eq!(batches.iter().map(|b| b.addresses.len()).sum::<usize>(), 25);
            assert!(batches.len() <= 4);
            for b in batches {
                if round == 0 {
                    assert_eq!(b.start_height, 0);
                }
                seen.extend(b.child_indices.iter().copied());
                mark_non_external_utxo_refresh_complete_with_sweep(
                    path,
                    WalletNetwork::Main,
                    "account",
                    &b.addresses,
                    1000,
                    b.next_sweep_offset,
                )
                .unwrap();
            }
        }
        assert_eq!(seen.len(), 1000);
        // Ordinary receive-cache regeneration must preserve internal progress.
        let external = vec![keys::ExternalTransparentAddress {
            child_index: 0,
            address: "external-0".into(),
            has_received: false,
        }];
        write_clean_addresses(path, WalletNetwork::Main, "account", &external, Some(900)).unwrap();
        let batches =
            plan_internal_utxo_refresh(path, WalletNetwork::Main, "account", &addresses, 5, 20)
                .unwrap();
        assert!(batches.iter().all(|b| b.start_height == 900));
        let external_batches = plan_external_utxo_refresh(
            path,
            WalletNetwork::Main,
            "account",
            &external,
            0,
            0,
            20,
            20,
        )
        .unwrap();
        assert_eq!(external_batches[0].start_height, 0);
        // An uncommitted/failed batch must be retried with the same plan.
        assert_eq!(
            batches,
            plan_internal_utxo_refresh(path, WalletNetwork::Main, "account", &addresses, 5, 20)
                .unwrap()
        );
        delete_account(path, "account").unwrap();
        assert!(plan_internal_utxo_refresh(
            path,
            WalletNetwork::Main,
            "account",
            &addresses,
            5,
            20
        )
        .unwrap()
        .iter()
        .all(|b| b.start_height == 0));
    }

    #[test]
    fn ledger_internal_rotation_reuses_address_completion_and_preserves_main_records() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let uuid = "ledger";
        let internal = (0..60)
            .map(|i| (i, format!("internal{i}")))
            .collect::<Vec<_>>();
        let external = test_addresses(60);
        plan_external_utxo_refresh(path, network, uuid, &external, 0, 0, 10, 20).unwrap();
        let batches = plan_internal_utxo_refresh(path, network, uuid, &internal, 5, 20).unwrap();
        assert_eq!(batches.iter().map(|b| b.addresses.len()).sum::<usize>(), 25);
        assert!(batches.iter().all(|b| b.start_height == 0));
        let first_sweep = batches.last().unwrap().addresses.clone();
        for batch in batches {
            mark_non_external_utxo_refresh_complete_with_sweep(
                path,
                network,
                uuid,
                &batch.addresses,
                1001,
                batch.next_sweep_offset,
            )
            .unwrap();
        }
        let known = internal
            .iter()
            .map(|(_, address)| address.clone())
            .collect::<Vec<_>>();
        let internal_set = known.iter().cloned().collect();
        plan_non_external_utxo_refresh(path, network, uuid, &known, 0, 0, &internal_set, 1000)
            .unwrap();
        let recent = plan_internal_utxo_refresh(path, network, uuid, &internal, 5, 0).unwrap();
        assert_eq!(recent.iter().map(|b| b.addresses.len()).sum::<usize>(), 5);
        assert!(recent.iter().all(|b| b.start_height == 901));
        let next = plan_internal_utxo_refresh(path, network, uuid, &internal, 5, 20).unwrap();
        assert!(next
            .last()
            .unwrap()
            .addresses
            .iter()
            .all(|a| !first_sweep.contains(a)));
        // External index 59 and internal index 59 cannot share completion.
        let external_plan =
            plan_external_utxo_refresh(path, network, uuid, &external, 0, 0, 10, 0).unwrap();
        assert!(external_plan.iter().all(|b| b.start_height == 0));
        write_clean_addresses(path, network, uuid, &external, Some(1000)).unwrap();
        let record = read_cached_record(path, uuid);
        assert_eq!(record.internal_sweep_next_offset, 20);
        assert!(record.last_internal_sweep_at.is_some());
        assert_eq!(record.non_external_checked_heights.len(), 25);
    }

    #[test]
    fn ledger_sweep_cooldown_only_advances_after_successful_sweep() {
        assert!(sweep_due(None, 1000));
        assert!(!sweep_due(Some(1000), 1599));
        assert!(sweep_due(Some(1000), 1600));
        assert!(sweep_due(Some(1000), 999));
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let uuid = "ledger";
        let external = test_addresses(60);
        let internal = (0..60)
            .map(|i| (i, format!("internal{i}")))
            .collect::<Vec<_>>();
        let batches =
            plan_external_utxo_refresh(path, network, uuid, &external, 0, 0, 10, 20).unwrap();
        assert_eq!(ledger_sweep_due(path, network, uuid).unwrap(), (true, true));
        // Finishing recent work must not postpone a failed older-address sweep.
        mark_utxo_refresh_batch_complete(
            path,
            network,
            uuid,
            &batches[0].child_indices,
            1001,
            None,
        )
        .unwrap();
        assert_eq!(ledger_sweep_due(path, network, uuid).unwrap(), (true, true));
        let sweep = batches.last().unwrap();
        mark_utxo_refresh_batch_complete(
            path,
            network,
            uuid,
            &sweep.child_indices,
            1001,
            sweep.next_sweep_offset,
        )
        .unwrap();
        assert_eq!(
            ledger_sweep_due(path, network, uuid).unwrap(),
            (false, true)
        );
        let batches = plan_internal_utxo_refresh(path, network, uuid, &internal, 5, 20).unwrap();
        let sweep = batches.last().unwrap();
        mark_non_external_utxo_refresh_complete_with_sweep(
            path,
            network,
            uuid,
            &sweep.addresses,
            1001,
            sweep.next_sweep_offset,
        )
        .unwrap();
        assert_eq!(
            ledger_sweep_due(path, network, uuid).unwrap(),
            (false, false)
        );
    }

    #[test]
    fn ledger_new_internal_candidates_do_not_rewind_checked_recent_addresses() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("wallet.db");
        let path = path.to_str().unwrap();
        let network = WalletNetwork::Main;
        let uuid = "ledger";
        plan_external_utxo_refresh(path, network, uuid, &[], 0, 0, 10, 20).unwrap();
        mark_non_external_utxo_refresh_complete(path, network, uuid, &["internal0".into()], 1001)
            .unwrap();
        let batches = plan_internal_utxo_refresh(
            path,
            network,
            uuid,
            &[(0, "internal0".into()), (1, "internal1".into())],
            5,
            0,
        )
        .unwrap();
        assert_eq!(batches.len(), 2);
        assert_eq!(batches[0].addresses, vec!["internal1"]);
        assert_eq!(batches[0].start_height, 0);
        assert_eq!(batches[1].addresses, vec!["internal0"]);
        assert_eq!(batches[1].start_height, 901);
    }

    #[test]
    fn dirty_cache_is_not_returned() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();

        write_clean_addresses(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &[keys::ExternalTransparentAddress {
                child_index: 0,
                address: "t1example".to_string(),
                has_received: false,
            }],
            None,
        )
        .unwrap();
        mark_account_dirty(db_path, "account-1").unwrap();

        assert_eq!(
            get_clean_address(db_path, WalletNetwork::Main, "account-1").unwrap(),
            None
        );
        assert_eq!(
            get_recent_addresses(db_path, WalletNetwork::Main, "account-1", 20).unwrap(),
            None
        );
    }

    #[test]
    fn delete_account_removes_cached_record() {
        let temp_dir = tempfile::tempdir().unwrap();
        let db_path = temp_dir.path().join("wallet.db");
        let db_path = db_path.to_str().unwrap();

        write_clean_addresses(
            db_path,
            WalletNetwork::Main,
            "account-1",
            &[keys::ExternalTransparentAddress {
                child_index: 0,
                address: "t1example".to_string(),
                has_received: false,
            }],
            None,
        )
        .unwrap();
        delete_account(db_path, "account-1").unwrap();

        assert_eq!(
            get_clean_address(db_path, WalletNetwork::Main, "account-1").unwrap(),
            None
        );
    }
}

fn now_seconds() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

fn sweep_due(last: Option<u64>, now: u64) -> bool {
    last.is_none_or(|last| now < last || now.saturating_sub(last) >= 600)
}

pub(crate) fn ledger_sweep_due(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
) -> Result<(bool, bool), String> {
    let record = read_compatible_record(db_path, network, account_uuid)?;
    let now = now_seconds();
    Ok((
        sweep_due(record.as_ref().and_then(|r| r.last_external_sweep_at), now),
        sweep_due(record.as_ref().and_then(|r| r.last_internal_sweep_at), now),
    ))
}

/// Ledger uses the common address-keyed completion map with a bounded rotation.
pub(crate) fn plan_internal_utxo_refresh(
    db_path: &str,
    network: WalletNetwork,
    account_uuid: &str,
    addresses: &[(u32, String)],
    recent_limit: usize,
    sweep_limit: usize,
) -> Result<Vec<TransparentUtxoRefreshBatch>, String> {
    let record = read_compatible_record(db_path, network, account_uuid)?
        .unwrap_or_else(|| empty_record(network, None));
    let checked = addresses
        .iter()
        .filter_map(|(index, address)| {
            record
                .non_external_checked_heights
                .get(address)
                .map(|height| CachedUtxoCheck {
                    child_index: *index,
                    next_start_height: *height,
                })
        })
        .collect::<Vec<_>>();
    let addresses = addresses
        .iter()
        .map(|(index, address)| CachedExternalAddress {
            child_index: *index,
            address: address.clone(),
            has_received: false,
        })
        .collect::<Vec<_>>();
    Ok(external_utxo_refresh_batches(
        &addresses,
        &checked,
        record.internal_sweep_next_offset,
        0,
        0,
        recent_limit,
        sweep_limit,
    ))
}
