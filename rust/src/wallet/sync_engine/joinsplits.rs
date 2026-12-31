//! Decode the server's JoinSplit records before handing a block to the wallet cache.
use anyhow::{ensure, Context, Result};
use prost::Message;
use tonic::{transport::Channel, Status};
use zcash_client_backend::proto::{
    compact_formats::{CompactBlock, CompactOrchardAction},
    service::{compact_tx_streamer_client::CompactTxStreamerClient, BlockRange},
};
use zcash_primitives::transaction::v7::ironwood_joinsplit::JoinSplitShape;
pub(crate) mod wire {
    tonic::include_proto!("cash.z.wallet.sdk.rpc");
}

/// Both clients share the selected connection, including its Tor circuit.
#[derive(Clone)]
pub(crate) struct ScanClient {
    pub(crate) wallet: CompactTxStreamerClient<Channel>,
    ranges: wire::compact_tx_streamer_client::CompactTxStreamerClient<Channel>,
}
impl std::ops::Deref for ScanClient {
    type Target = CompactTxStreamerClient<Channel>;
    fn deref(&self) -> &Self::Target {
        &self.wallet
    }
}
impl std::ops::DerefMut for ScanClient {
    fn deref_mut(&mut self) -> &mut Self::Target {
        &mut self.wallet
    }
}
impl ScanClient {
    pub(crate) fn new(channel: Channel) -> Self {
        Self {
            wallet: CompactTxStreamerClient::new(channel.clone()),
            ranges: wire::compact_tx_streamer_client::CompactTxStreamerClient::new(channel),
        }
    }

    #[allow(deprecated)]
    pub(crate) async fn range(
        &mut self,
        request: BlockRange,
        nu9: bool,
        nullifiers: bool,
    ) -> Result<tonic::Response<tonic::Streaming<wire::CompactBlock>>, Status> {
        if nu9 {
            let info = self
                .ranges
                .get_lightd_info(wire::Empty {})
                .await?
                .into_inner();
            capabilities(
                &info,
                request
                    .pool_types
                    .contains(&(wire::PoolType::IronwoodOpaquePayloads as i32)),
            )
            .map_err(|e| Status::failed_precondition(e.to_string()))?;
        }
        let request = wire::BlockRange::decode(request.encode_to_vec().as_slice())
            .map_err(|e| Status::internal(e.to_string()))?;
        if nullifiers {
            self.ranges.get_block_range_nullifiers(request).await
        } else {
            self.ranges.get_block_range(request).await
        }
    }
}

pub(crate) fn decode(
    block: wire::CompactBlock,
    payloads: bool,
    nullifiers: bool,
) -> Result<CompactBlock, Status> {
    normalize(block, payloads, nullifiers).map_err(|e| Status::data_loss(e.to_string()))
}

fn capabilities(info: &wire::LightdInfo, payloads: bool) -> Result<()> {
    ensure!(
        info.pq_shielded_support && (!payloads || info.ironwood_join_split_payload_support),
        "Server lacks direct JoinSplit support"
    );
    Ok(())
}

// Normalize only after decoding with the new schema. Preserve the unchanged
// pools and transaction metadata, and never accept old side lists as input.
fn normalize(
    mut block: wire::CompactBlock,
    payloads: bool,
    nullifiers: bool,
) -> Result<CompactBlock> {
    ensure!(
        block.ironwood_opaque_payloads_included == payloads,
        "Wrong coverage marker"
    );
    let records: Vec<_> = block
        .vtx
        .iter_mut()
        .map(|tx| std::mem::take(&mut tx.ironwood_join_splits))
        .collect();
    let mut result = CompactBlock::decode(block.encode_to_vec().as_slice())?;
    for (tx, records) in result.vtx.iter_mut().zip(records) {
        if tx.ironwood_bundle_variant == 0 {
            ensure!(records.is_empty(), "Unexpected JoinSplits");
            continue;
        }
        ensure!(
            tx.ironwood_bundle_variant == 1
                && !records.is_empty()
                && tx.ironwood_actions.is_empty(),
            "Invalid Ironwood variant or mixed encoding"
        );
        let mut switch = None;
        for record in records {
            let n = record.outputs.len();
            let output_count = if nullifiers {
                ensure!(n == 0, "Unexpected outputs in a nullifier projection");
                match record.nullifiers.len() {
                    2 | 10 => 2,
                    5 => 5,
                    _ => anyhow::bail!("Invalid nullifier projection"),
                }
            } else {
                n
            };
            let shape = JoinSplitShape::from_dimensions(record.nullifiers.len(), output_count)
                .context("Unsupported record shape")?;
            let is_switch = shape == JoinSplitShape::KeySwitch10x2;
            ensure!(
                *switch.get_or_insert(is_switch) == is_switch,
                "Mixed payment and key switch"
            );
            for nf in &record.nullifiers {
                ensure!(
                    bool::from(
                        orchard::note::Nullifier::from_bytes(nf.as_slice().try_into()?).is_some()
                    ),
                    "Noncanonical nullifier"
                );
            }
            if nullifiers {
                tx.ironwood_spend_nullifiers.extend(record.nullifiers);
                continue;
            }
            for (out, nf) in record.outputs.into_iter().zip(&record.nullifiers) {
                ensure!(
                    out.cmx.len() == 32
                        && out.ephemeral_key.len() == 32
                        && out.ciphertext.len() == 52
                        && out.opaque_payload.len() == if payloads { 1690 } else { 0 },
                    "Invalid output width"
                );
                tx.ironwood_actions.push(CompactOrchardAction {
                    nullifier: nf.clone(),
                    cmx: out.cmx,
                    ephemeral_key: out.ephemeral_key,
                    ciphertext: out.ciphertext,
                });
                if payloads {
                    tx.ironwood_opaque_payloads.push(out.opaque_payload);
                }
            }
            tx.ironwood_spend_nullifiers
                .extend(record.nullifiers.into_iter().skip(n));
        }
    }
    if payloads {
        zcash_client_backend::sync::validate_ironwood_payloads(&result)?;
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn nu9_scans_require_field_21_and_payloads_also_require_field_22() {
        // LightdInfo with neither flag, payloads alone, shielded scans alone, then both.
        for (bytes, compact, payloads) in [
            (&[][..], false, false),
            (&[0xb0, 1, 1], false, false),
            (&[0xa8, 1, 1], true, false),
            (&[0xa8, 1, 1, 0xb0, 1, 1], true, true),
        ] {
            let info = wire::LightdInfo::decode(bytes).unwrap();
            assert_eq!(capabilities(&info, false).is_ok(), compact);
            assert_eq!(capabilities(&info, true).is_ok(), payloads);
        }
    }
    #[test]
    fn second_switch_pairs_outputs_with_its_own_inputs() {
        let record = |first: u8| wire::CompactIronwoodJoinSplit {
            nullifiers: (first..first + 10).map(|n| vec![n; 32]).collect(),
            outputs: vec![
                wire::CompactIronwoodOutput {
                    cmx: vec![1; 32],
                    ephemeral_key: vec![2; 32],
                    ciphertext: vec![3; 52],
                    opaque_payload: vec![]
                };
                2
            ],
        };
        let tx = wire::CompactTx {
            ironwood_bundle_variant: 1,
            ironwood_join_splits: vec![record(1), record(11)],
            ..Default::default()
        };
        let b = normalize(
            wire::CompactBlock {
                vtx: vec![tx],
                ..Default::default()
            },
            false,
            false,
        )
        .unwrap();
        let tx = &b.vtx[0];
        assert_eq!(
            tx.ironwood_actions
                .iter()
                .map(|a| a.nullifier[0])
                .collect::<Vec<_>>(),
            [1, 2, 11, 12]
        );
        assert_eq!(
            tx.ironwood_spend_nullifiers
                .iter()
                .map(|n| n[0])
                .collect::<Vec<_>>(),
            (3..=10).chain(13..=20).collect::<Vec<_>>()
        );
    }
    #[test]
    fn malformed_records_fail_before_caching() {
        let output = wire::CompactIronwoodOutput {
            cmx: vec![0; 32],
            ephemeral_key: vec![0; 32],
            ciphertext: vec![0; 52],
            opaque_payload: vec![0; 1690],
        };
        let record = wire::CompactIronwoodJoinSplit {
            nullifiers: vec![vec![1; 32], vec![2; 32]],
            outputs: vec![output; 2],
        };
        let tx = wire::CompactTx {
            txid: vec![3; 32],
            ironwood_bundle_variant: 1,
            ironwood_join_splits: vec![record],
            ..Default::default()
        };
        let good = wire::CompactBlock {
            hash: vec![1; 32],
            prev_hash: vec![0; 32],
            ironwood_opaque_payloads_included: true,
            vtx: vec![tx],
            ..Default::default()
        };
        assert!(normalize(good.clone(), true, false).is_ok());
        let reject = |change: fn(&mut wire::CompactTx)| {
            let mut b = good.clone();
            change(&mut b.vtx[0]);
            assert!(normalize(b, true, false).is_err());
        };
        reject(|t| t.ironwood_bundle_variant = 2);
        reject(|t| t.ironwood_bundle_variant = 0);
        reject(|t| t.ironwood_actions.push(Default::default()));
        reject(|t| t.ironwood_join_splits.clear());
        reject(|t| t.ironwood_join_splits[0].nullifiers.push(vec![0; 32]));
        reject(|t| t.ironwood_join_splits[0].nullifiers[0] = vec![255; 32]);
        reject(|t| {
            t.ironwood_join_splits[0].outputs[0]
                .opaque_payload
                .truncate(1689)
        });
        reject(|t| t.ironwood_join_splits[0].outputs[0].ciphertext.clear());
        let mut missing = good;
        missing.ironwood_opaque_payloads_included = false;
        assert!(normalize(missing, true, false).is_err());
    }
}
