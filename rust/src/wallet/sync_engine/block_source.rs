//! In-memory [`BlockSource`] used by the sync loop.
//!
//! `scan_cached_blocks` expects a `BlockSource`-shaped input so it can
//! iterate compact blocks one at a time. Historically librustzcash
//! wallets pointed that input at an on-disk SQLite cache
//! (`FsBlockDb`). We deliberately skip the file-cache step and keep
//! compact blocks in memory: the batch being scanned and the few
//! downloaded ahead of it.
//!
//!   1. Batches are sized by a compact-block byte budget where the
//!      compiled mainnet estimate reaches, and by a smaller block cap past
//!      it, so the memory footprint stays bounded. Blocks stay encoded
//!      until the scan reads them: decoded, every output field is its own
//!      small allocation, and a batch takes about 1.8 times its wire size.
//!   2. Avoiding the cache DB means one less file format to keep in
//!      sync with librustzcash migrations and one less thing to clear
//!      on reorg / rewind.
//!   3. The sync loop was already downloading the blocks directly from
//!      lightwalletd; tee'ing them through a file would just slow the
//!      scan down.
//!
//! The type is visible only to the `sync_engine` module tree
//! (`pub(super)`); the download fills one with
//! [`MemoryBlockSource::with_capacity`] and [`MemoryBlockSource::push`],
//! and the scan reads it straight from there.

use std::collections::BTreeSet;
use std::fmt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

use prost::Message;
use zcash_client_backend::{
    data_api::chain::{self, error::Error as ChainError},
    proto::compact_formats::CompactBlock,
};
use zcash_protocol::consensus::BlockHeight;

/// Encoded batch size above which `with_blocks` streams one decoded block at a
/// time instead of retaining decoded `CompactBlock`s across passes.
///
/// Normal batches (`~1–2 MiB` wire) decode once per block in place and reuse
/// the decoded structs between `decrypt_cached_blocks` and
/// `scan_decrypted_blocks`. Dense spam batches (`~11 MiB` wire / `~20 MiB`
/// decoded) are ~98% trial-decryption bound, so retaining all decoded blocks
/// inflates mobile RSS and allocator `mmap`/`munmap` churn without improving
/// throughput.
const MAX_CACHED_DECODE_BYTES: usize = 4 * 1024 * 1024;

/// Holds a single batch of compact blocks in memory.
///
/// Queued prefetch batches stay compactly encoded as protobuf bytes so the
/// prefetch queue does not inflate mobile RSS. On the first scan read
/// (`with_blocks`), normal batches (`<= MAX_CACHED_DECODE_BYTES`) decode
/// incrementally per block in place — freeing each block's encoded bytes and
/// yielding `&CompactBlock` immediately to trial decryption without a
/// full-batch upfront decode stall — and reuse the decoded blocks on the
/// second scan pass. Very dense batches (`> MAX_CACHED_DECODE_BYTES`) stream
/// one decoded block at a time.
pub(super) struct MemoryBlockSource {
    blocks: Mutex<Vec<BlockEntry>>,
    has_been_read: AtomicBool,
    first_height: Option<u64>,
    last_height: Option<u64>,
    block_count: usize,
    encoded_bytes: usize,
    first_prev_hash: Option<Vec<u8>>,
    first_block_meta: Option<FirstBlockMeta>,
    orchard_checkpoint_heights: BTreeSet<u32>,
    /// Every block's transaction ids, for the enhancement queue.
    txids: Vec<Vec<u8>>,
}

#[derive(Clone, Copy)]
struct FirstBlockMeta {
    sapling_outputs: u64,
    orchard_actions: u64,
    ironwood_actions: u64,
    sapling_tree_size: u32,
    orchard_tree_size: u32,
    ironwood_tree_size: u32,
}

enum BlockEntry {
    Encoded { height: u64, bytes: Vec<u8> },
    Decoded(CompactBlock),
}

impl BlockEntry {
    fn height(&self) -> u64 {
        match self {
            Self::Encoded { height, .. } => *height,
            Self::Decoded(block) => block.height,
        }
    }

    fn decode_clone(&self) -> Result<CompactBlock, MemoryBlockSourceError> {
        match self {
            Self::Encoded { height, bytes } => CompactBlock::decode(bytes.as_slice())
                .map_err(|e| MemoryBlockSourceError(format!("decode block {height}: {e}"))),
            Self::Decoded(block) => Ok(block.clone()),
        }
    }

    fn ensure_decoded(&mut self) -> Result<&CompactBlock, MemoryBlockSourceError> {
        if let Self::Encoded { height, bytes } = self {
            let block = CompactBlock::decode(bytes.as_slice())
                .map_err(|e| MemoryBlockSourceError(format!("decode block {height}: {e}")))?;
            *self = Self::Decoded(block);
        }
        match self {
            Self::Decoded(block) => Ok(block),
            Self::Encoded { .. } => unreachable!("just decoded"),
        }
    }
}

impl MemoryBlockSource {
    pub(super) fn block_at(&self, height: BlockHeight) -> Option<CompactBlock> {
        let target = u64::from(u32::from(height));
        let guard = self.blocks.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .iter()
            .find(|entry| entry.height() == target)
            .and_then(|entry| entry.decode_clone().ok())
    }

    #[cfg(test)]
    pub(super) fn new(blocks: Vec<CompactBlock>) -> Self {
        let mut source = Self::with_capacity(blocks.len());
        for block in blocks {
            source.push(block);
        }
        source
    }

    pub(super) fn with_capacity(blocks: usize) -> Self {
        Self {
            blocks: Mutex::new(Vec::with_capacity(blocks)),
            has_been_read: AtomicBool::new(false),
            first_height: None,
            last_height: None,
            block_count: 0,
            encoded_bytes: 0,
            first_prev_hash: None,
            first_block_meta: None,
            orchard_checkpoint_heights: BTreeSet::new(),
            txids: Vec::new(),
        }
    }

    /// Appends `block`, keeping it encoded while queued and capturing the tiny
    /// header metadata and transaction ids needed before scanning begins.
    pub(super) fn push(&mut self, block: CompactBlock) {
        assert!(
            !self.has_been_read.load(Ordering::Acquire),
            "cannot push blocks into MemoryBlockSource after decoding"
        );
        if self.first_height.is_none() {
            self.first_height = Some(block.height);
            self.first_prev_hash = Some(block.prev_hash.clone());
            let metadata = block.chain_metadata.unwrap_or_default();
            let sapling_outputs: u64 = block.vtx.iter().map(|tx| tx.outputs.len() as u64).sum();
            let orchard_actions: u64 = block.vtx.iter().map(|tx| tx.actions.len() as u64).sum();
            let ironwood_actions: u64 = block
                .vtx
                .iter()
                .map(|tx| tx.ironwood_actions.len() as u64)
                .sum();
            self.first_block_meta = Some(FirstBlockMeta {
                sapling_outputs,
                orchard_actions,
                ironwood_actions,
                sapling_tree_size: metadata.sapling_commitment_tree_size,
                orchard_tree_size: metadata.orchard_commitment_tree_size,
                ironwood_tree_size: metadata.ironwood_commitment_tree_size,
            });
        }
        self.last_height = Some(block.height);
        self.block_count += 1;
        if block.vtx.iter().any(|tx| !tx.actions.is_empty()) {
            if let Ok(h) = u32::try_from(block.height) {
                self.orchard_checkpoint_heights.insert(h);
            }
        }
        self.txids
            .extend(block.vtx.iter().map(|tx| tx.txid.clone()));
        let bytes = block.encode_to_vec();
        self.encoded_bytes += bytes.len();
        self.blocks
            .get_mut()
            .unwrap_or_else(|e| e.into_inner())
            .push(BlockEntry::Encoded {
                height: block.height,
                bytes,
            });
    }

    pub(super) fn height_range(&self) -> Option<std::ops::RangeInclusive<u64>> {
        Some(self.first_height?..=self.last_height?)
    }

    /// The encoded size of the blocks, as downloaded.
    pub(super) fn encoded_bytes(&self) -> usize {
        self.encoded_bytes
    }

    pub(super) fn transaction_hashes(&self) -> impl Iterator<Item = &[u8]> {
        self.txids.iter().map(Vec::as_slice)
    }

    /// Returns whether this source contains exactly the requested half-open
    /// range in ascending, contiguous order.
    pub(super) fn contains_exact_range(&self, start: u32, end: u32) -> bool {
        let expected_len = end.saturating_sub(start) as usize;
        if self.block_count != expected_len {
            return false;
        }
        if expected_len == 0 {
            return true;
        }
        let guard = self.blocks.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .iter()
            .enumerate()
            .all(|(offset, entry)| entry.height() == u64::from(start) + offset as u64)
    }

    pub(super) fn first_block_prev_hash(&self) -> Option<Vec<u8>> {
        self.first_prev_hash.clone()
    }

    /// Whether the preceding tree state and first compact block have matching
    /// identities and satisfy the commitment-count invariant that `put_blocks`
    /// enforces. The zero hash identifies the synthetic pre-activation state.
    pub(super) fn starts_after(&self, from_state: &chain::ChainState) -> bool {
        let (Some(prev_hash), Some(meta)) = (&self.first_prev_hash, self.first_block_meta) else {
            return false;
        };
        let from_hash = from_state.block_hash().0;
        let predecessor_matches = from_hash == [0u8; 32] || prev_hash.as_slice() == from_hash;

        predecessor_matches
            && from_state.final_sapling_tree().tree_size() + meta.sapling_outputs
                == u64::from(meta.sapling_tree_size)
            && from_state.final_orchard_tree().tree_size() + meta.orchard_actions
                == u64::from(meta.orchard_tree_size)
            && from_state.final_ironwood_tree().tree_size() + meta.ironwood_actions
                == u64::from(meta.ironwood_tree_size)
    }

    /// Returns the block heights that scanning will add as Orchard subtree
    /// checkpoints before Orchard checkpoint pruning runs.
    pub(super) fn orchard_checkpoint_heights(&self) -> BTreeSet<u32> {
        self.orchard_checkpoint_heights.clone()
    }
}

/// Error type for the in-memory block source.
///
/// Decoding a block this source encoded fails only if its memory is
/// corrupted; otherwise iterating cannot fail. All other `with_blocks`
/// failures come from the caller closure via `ChainError`, not from
/// the source itself.
#[derive(Debug)]
pub(super) struct MemoryBlockSourceError(pub(super) String);

impl fmt::Display for MemoryBlockSourceError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl std::error::Error for MemoryBlockSourceError {}

impl chain::BlockSource for MemoryBlockSource {
    type Error = MemoryBlockSourceError;

    fn with_blocks<F, WalletErrT>(
        &self,
        from_height: Option<BlockHeight>,
        limit: Option<usize>,
        mut with_block: F,
    ) -> Result<(), ChainError<WalletErrT, Self::Error>>
    where
        F: FnMut(&CompactBlock) -> Result<(), ChainError<WalletErrT, Self::Error>>,
    {
        self.has_been_read.store(true, Ordering::Release);
        let start = from_height.map(u32::from).unwrap_or(0);
        let mut count = 0usize;
        let stream_only = self.encoded_bytes > MAX_CACHED_DECODE_BYTES;
        let mut guard = self.blocks.lock().unwrap_or_else(|e| e.into_inner());
        for entry in guard.iter_mut() {
            if (entry.height() as u32) < start {
                continue;
            }
            if let Some(lim) = limit {
                if count >= lim {
                    break;
                }
            }
            if stream_only {
                let block = entry.decode_clone().map_err(ChainError::BlockSource)?;
                with_block(&block)?;
            } else {
                let block = entry.ensure_decoded().map_err(ChainError::BlockSource)?;
                with_block(block)?;
            }
            count += 1;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use zcash_client_backend::proto::compact_formats::{CompactOrchardAction, CompactTx};
    use zcash_primitives::block::BlockHash;

    fn decoded_count(source: &MemoryBlockSource) -> usize {
        source
            .blocks
            .lock()
            .unwrap()
            .iter()
            .filter(|e| matches!(e, BlockEntry::Decoded(_)))
            .count()
    }

    fn encoded_count(source: &MemoryBlockSource) -> usize {
        source
            .blocks
            .lock()
            .unwrap()
            .iter()
            .filter(|e| matches!(e, BlockEntry::Encoded { .. }))
            .count()
    }

    #[test]
    fn blocks_read_back_as_they_were_pushed() {
        let blocks: Vec<CompactBlock> = (10..13)
            .map(|height| CompactBlock {
                height,
                prev_hash: vec![height as u8; 32],
                vtx: vec![CompactTx {
                    txid: vec![height as u8 + 100; 32],
                    actions: vec![CompactOrchardAction {
                        cmx: vec![7; 32],
                        ciphertext: vec![9; 52],
                        ..Default::default()
                    }],
                    ..Default::default()
                }],
                ..Default::default()
            })
            .collect();
        let source = MemoryBlockSource::new(blocks.clone());

        // Encoded path before any scan read decodes the batch.
        assert_eq!(decoded_count(&source), 0);
        assert_eq!(encoded_count(&source), 3);
        assert_eq!(
            source.block_at(BlockHeight::from_u32(11)),
            Some(blocks[1].clone())
        );
        assert_eq!(source.block_at(BlockHeight::from_u32(13)), None);
        assert_eq!(decoded_count(&source), 0);

        let mut read = Vec::new();
        chain::BlockSource::with_blocks::<_, ()>(&source, None, None, |block| {
            read.push(block.clone());
            Ok(())
        })
        .unwrap();
        assert_eq!(read, blocks);

        // Decoded path after `with_blocks`.
        assert_eq!(decoded_count(&source), 3);
        assert_eq!(encoded_count(&source), 0);
        assert_eq!(
            source.block_at(BlockHeight::from_u32(11)),
            Some(blocks[1].clone())
        );
        assert_eq!(source.block_at(BlockHeight::from_u32(13)), None);
        assert_eq!(
            source.transaction_hashes().collect::<Vec<_>>(),
            vec![&[110u8; 32][..], &[111u8; 32][..], &[112u8; 32][..]],
        );
        assert_eq!(source.first_block_prev_hash(), Some(vec![10u8; 32]));
    }

    #[test]
    fn orchard_checkpoint_heights_exclude_later_cross_pool_checkpoints() {
        let block = |height, tx: CompactTx| CompactBlock {
            height,
            vtx: vec![tx],
            ..Default::default()
        };
        let sapling = CompactTx {
            outputs: vec![Default::default()],
            ..Default::default()
        };
        let orchard = CompactTx {
            actions: vec![CompactOrchardAction::default()],
            ..Default::default()
        };
        let ironwood = CompactTx {
            ironwood_actions: vec![CompactOrchardAction::default()],
            ..Default::default()
        };

        let source = MemoryBlockSource::new(vec![
            block(10, CompactTx::default()),
            block(11, sapling),
            block(12, orchard),
            block(13, ironwood),
        ]);

        assert_eq!(source.orchard_checkpoint_heights(), BTreeSet::from([12]));
    }

    #[test]
    fn exact_range_requires_contiguous_order_and_no_extra_blocks() {
        let blocks = |heights: &[u64]| {
            MemoryBlockSource::new(
                heights
                    .iter()
                    .map(|height| CompactBlock {
                        height: *height,
                        ..Default::default()
                    })
                    .collect(),
            )
        };
        let decode = |source: &MemoryBlockSource| {
            chain::BlockSource::with_blocks::<_, ()>(source, None, None, |_| Ok(())).unwrap();
            assert_eq!(encoded_count(source), 0);
        };

        let contiguous = blocks(&[10, 11, 12]);
        assert!(contiguous.contains_exact_range(10, 13));
        decode(&contiguous);
        assert!(contiguous.contains_exact_range(10, 13));

        let gapped = blocks(&[10, 12]);
        assert!(!gapped.contains_exact_range(10, 13));
        decode(&gapped);
        assert!(!gapped.contains_exact_range(10, 13));

        let extra = blocks(&[10, 11, 12, 13]);
        assert!(!extra.contains_exact_range(10, 13));
        decode(&extra);
        assert!(!extra.contains_exact_range(10, 13));

        let out_of_order = blocks(&[11, 10, 12]);
        assert!(!out_of_order.contains_exact_range(10, 13));
        decode(&out_of_order);
        assert!(!out_of_order.contains_exact_range(10, 13));

        let same_len_gap = blocks(&[10, 12, 13]);
        assert!(!same_len_gap.contains_exact_range(10, 13));
        decode(&same_len_gap);
        assert!(!same_len_gap.contains_exact_range(10, 13));
    }

    #[test]
    fn first_block_must_extend_every_commitment_tree() {
        let from_state = chain::ChainState::empty(BlockHeight::from_u32(9), BlockHash([0u8; 32]));
        let mut block = CompactBlock {
            height: 10,
            prev_hash: vec![0u8; 32],
            chain_metadata: Some(Default::default()),
            vtx: vec![CompactTx {
                outputs: vec![Default::default()],
                actions: vec![CompactOrchardAction::default()],
                ironwood_actions: vec![CompactOrchardAction::default()],
                ..Default::default()
            }],
            ..Default::default()
        };
        let metadata = block.chain_metadata.as_mut().unwrap();
        metadata.sapling_commitment_tree_size = 1;
        metadata.orchard_commitment_tree_size = 1;
        metadata.ironwood_commitment_tree_size = 1;

        assert!(MemoryBlockSource::new(vec![block.clone()]).starts_after(&from_state));

        let identified_state =
            chain::ChainState::empty(BlockHeight::from_u32(9), BlockHash([1u8; 32]));
        assert!(!MemoryBlockSource::new(vec![block.clone()]).starts_after(&identified_state));
        block.prev_hash = vec![1u8; 32];
        assert!(MemoryBlockSource::new(vec![block.clone()]).starts_after(&identified_state));

        block
            .chain_metadata
            .as_mut()
            .unwrap()
            .orchard_commitment_tree_size = 0;
        assert!(!MemoryBlockSource::new(vec![block]).starts_after(&from_state));
        assert!(!MemoryBlockSource::new(vec![]).starts_after(&from_state));
    }

    #[test]
    fn decodes_lazily_once_and_drops_encoded_bytes() {
        let source = MemoryBlockSource::new(vec![
            CompactBlock {
                height: 100,
                vtx: vec![CompactTx {
                    txid: vec![0xaa; 32],
                    ..Default::default()
                }],
                ..Default::default()
            },
            CompactBlock {
                height: 101,
                ..Default::default()
            },
        ]);
        // Still encoded while queued in prefetch.
        let initial_encoded_bytes = source.encoded_bytes();
        assert!(initial_encoded_bytes > 0);
        assert_eq!(decoded_count(&source), 0);
        assert_eq!(encoded_count(&source), 2);

        let mut seen_first = Vec::new();
        chain::BlockSource::with_blocks::<_, ()>(&source, None, None, |b| {
            seen_first.push(b.height);
            Ok(())
        })
        .unwrap();
        assert_eq!(seen_first, vec![100, 101]);
        // Decoded once in place and encoded buffers replaced while reported size stays unchanged.
        assert_eq!(decoded_count(&source), 2);
        assert_eq!(encoded_count(&source), 0);
        assert_eq!(source.encoded_bytes(), initial_encoded_bytes);

        // Second pass reuses decoded blocks without re-decoding.
        let mut seen_second = Vec::new();
        chain::BlockSource::with_blocks::<_, ()>(
            &source,
            Some(BlockHeight::from_u32(101)),
            None,
            |b| {
                seen_second.push(b.height);
                Ok(())
            },
        )
        .unwrap();
        assert_eq!(seen_second, vec![101]);
        assert_eq!(
            source.transaction_hashes().collect::<Vec<_>>(),
            vec![&[0xaa; 32][..]],
        );
    }

    #[test]
    fn transaction_hashes_does_not_decode_blocks() {
        let source = MemoryBlockSource::new(vec![
            CompactBlock {
                height: 200,
                vtx: vec![CompactTx {
                    txid: vec![0x11; 32],
                    ..Default::default()
                }],
                ..Default::default()
            },
            CompactBlock {
                height: 201,
                vtx: vec![CompactTx {
                    txid: vec![0x22; 32],
                    ..Default::default()
                }],
                ..Default::default()
            },
        ]);
        let initial_encoded_bytes = source.encoded_bytes();
        assert_eq!(decoded_count(&source), 0);
        assert_eq!(encoded_count(&source), 2);

        let hashes: Vec<&[u8]> = source.transaction_hashes().collect();
        assert_eq!(hashes, vec![&[0x11; 32][..], &[0x22; 32][..]]);
        // Reading tx hashes must not force upfront decoding of the batch.
        assert_eq!(decoded_count(&source), 0);
        assert_eq!(encoded_count(&source), 2);
        assert_eq!(source.encoded_bytes(), initial_encoded_bytes);
    }

    #[test]
    fn large_batch_streams_without_retaining_decoded_blocks() {
        let mut source = MemoryBlockSource::new(vec![
            CompactBlock {
                height: 500,
                ..Default::default()
            },
            CompactBlock {
                height: 501,
                ..Default::default()
            },
        ]);
        source.encoded_bytes = MAX_CACHED_DECODE_BYTES + 1;

        let mut seen = Vec::new();
        chain::BlockSource::with_blocks::<_, ()>(&source, None, None, |b| {
            seen.push(b.height);
            Ok(())
        })
        .unwrap();
        assert_eq!(seen, vec![500, 501]);
        assert_eq!(decoded_count(&source), 0);
        assert_eq!(encoded_count(&source), 2);
    }

    #[test]
    fn decode_failure_returns_err_and_leaves_corrupt_entry_encoded() {
        let source = MemoryBlockSource::new(vec![
            CompactBlock {
                height: 300,
                ..Default::default()
            },
            CompactBlock {
                height: 301,
                ..Default::default()
            },
        ]);
        // Corrupt the second block's protobuf bytes with a truncated varint.
        let corrupt_bytes = vec![0x08, 0x80];
        source.blocks.lock().unwrap()[1] = BlockEntry::Encoded {
            height: 301,
            bytes: corrupt_bytes.clone(),
        };

        let with_blocks_err =
            chain::BlockSource::with_blocks::<_, ()>(&source, None, None, |_| Ok(()));
        assert!(matches!(with_blocks_err, Err(ChainError::BlockSource(_))));
        let guard = source.blocks.lock().unwrap();
        assert!(matches!(
            &guard[1],
            BlockEntry::Encoded { height: 301, bytes } if bytes == &corrupt_bytes
        ));
    }

    #[test]
    fn concurrent_with_blocks_block_at_and_contains_exact_range_do_not_race() {
        use std::sync::Barrier;

        for _ in 0..64 {
            let contiguous = MemoryBlockSource::new(
                (100..120)
                    .map(|height| CompactBlock {
                        height,
                        vtx: vec![CompactTx {
                            txid: vec![height as u8; 32],
                            ..Default::default()
                        }],
                        ..Default::default()
                    })
                    .collect(),
            );
            let out_of_order = MemoryBlockSource::new(vec![
                CompactBlock {
                    height: 101,
                    ..Default::default()
                },
                CompactBlock {
                    height: 100,
                    ..Default::default()
                },
                CompactBlock {
                    height: 102,
                    ..Default::default()
                },
            ]);
            let barrier = Barrier::new(5);

            std::thread::scope(|s| {
                s.spawn(|| {
                    barrier.wait();
                    chain::BlockSource::with_blocks::<_, ()>(&contiguous, None, None, |_| Ok(()))
                        .unwrap();
                });
                s.spawn(|| {
                    barrier.wait();
                    for h in 100..120 {
                        let block = contiguous.block_at(BlockHeight::from_u32(h));
                        assert_eq!(block.map(|b| b.height), Some(u64::from(h)));
                    }
                });
                s.spawn(|| {
                    barrier.wait();
                    for _ in 0..32 {
                        assert!(contiguous.contains_exact_range(100, 120));
                    }
                });
                s.spawn(|| {
                    barrier.wait();
                    chain::BlockSource::with_blocks::<_, ()>(&out_of_order, None, None, |_| Ok(()))
                        .unwrap();
                });
                s.spawn(|| {
                    barrier.wait();
                    for _ in 0..32 {
                        assert!(!out_of_order.contains_exact_range(100, 103));
                    }
                });
            });
        }
    }

    #[test]
    #[should_panic(expected = "cannot push blocks into MemoryBlockSource after decoding")]
    fn push_after_decode_panics() {
        let mut source = MemoryBlockSource::new(vec![CompactBlock {
            height: 400,
            ..Default::default()
        }]);
        chain::BlockSource::with_blocks::<_, ()>(&source, None, None, |_| Ok(())).unwrap();
        source.push(CompactBlock {
            height: 401,
            ..Default::default()
        });
    }
}
