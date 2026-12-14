//! The selected lightwallet endpoint is trusted for branch selection.
//! A cached branch can prepare a proposal, but never authorizes signing.
use super::{network::WalletNetwork, sync_engine};
use std::{
    collections::HashMap,
    sync::{LazyLock, Mutex},
    time::Duration,
};
use tonic::transport::Channel;
use zcash_client_backend::proto::service::{
    compact_tx_streamer_client::CompactTxStreamerClient, Empty, LightdInfo,
};
use zcash_client_backend::proto::{service::BlockId, PaymentBranch};
use zcash_primitives::transaction::TransactionBranch;
use zcash_protocol::consensus::{BlockHeight, BranchId};

type Client = CompactTxStreamerClient<Channel>;

#[derive(Clone, Copy, Debug)]
pub(crate) struct PaymentTarget {
    network: WalletNetwork,
    selection: PaymentBranch,
    target: BlockHeight,
}

impl PaymentTarget {
    // Builders use the reviewed minimum height, even if the tip moved since review.
    pub fn for_proposal(self, target: BlockHeight) -> Result<Self, String> {
        if target > self.target
            || BranchId::for_height(&self.network, target)
                != BranchId::for_height(&self.network, self.target)
        {
            return Err("Network upgrade changed. Review the payment again.".into());
        }
        Ok(Self { target, ..self })
    }
    pub fn require_device_support(self) -> Result<(), String> {
        if BranchId::try_from(self.branch().raw()).is_err() {
            return Err("Hardware signing requires a supported network upgrade.".into());
        }
        Ok(())
    }
    pub fn target(self) -> BlockHeight {
        self.target
    }
    pub fn branch(self) -> TransactionBranch {
        self.selection.branch()
    }
    pub fn selection(self) -> PaymentBranch {
        self.selection
    }
    pub fn checked_expiry(self, proposed: BlockHeight) -> Result<BlockHeight, String> {
        let expiry = self.selection.cap_expiry(proposed);
        if u32::from(expiry).saturating_sub(u32::from(self.target))
            < super::network_upgrade::TX_EXPIRING_SOON_BLOCKS
        {
            return Err(super::network_upgrade::SEND_HOLD_MESSAGE.into());
        }
        Ok(expiry)
    }
}

// Proposals are synchronous and have no endpoint. Keep only the most recent
// observation per wallet. Signing always asks the actual route again, including
// after an endpoint change at the same height.
static PROPOSALS: LazyLock<Mutex<HashMap<String, PaymentTarget>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

#[cfg(all(test, feature = "bonsai-regtest"))]
pub(crate) fn forget_snapshot(path: &str) {
    PROPOSALS.lock().unwrap().remove(path);
}

pub(crate) fn snapshot(
    path: &str,
    network: WalletNetwork,
    target: BlockHeight,
) -> Result<PaymentTarget, String> {
    let cache = PROPOSALS.lock().map_err(|_| "Branch cache unavailable")?;
    if let Some(payment) = cache
        .get(path)
        .filter(|p| p.network == network && p.target == target)
    {
        return Ok(*payment);
    }
    Ok(PaymentTarget {
        network,
        selection: BranchId::for_height(&network, target).into(),
        target,
    })
}

async fn metadata(client: &mut Client) -> Result<LightdInfo, String> {
    tokio::time::timeout(Duration::from_secs(10), client.get_lightd_info(Empty {}))
        .await
        .map_err(|_| "Network upgrade metadata timed out")?
        .map_err(|e| e.to_string())
        .map(|v| v.into_inner())
}

pub(crate) async fn resolve(
    path: &str,
    url: &str,
    network: WalletNetwork,
    tip: u32,
) -> Result<PaymentTarget, String> {
    if BranchId::for_height(&network, tip.into()) != BranchId::Nu8 {
        return snapshot(
            path,
            network,
            tip.checked_add(1).ok_or("Invalid network height")?.into(),
        );
    }
    let mut client = sync_engine::open_isolated_lwd_channel(url)
        .await
        .map_err(|e| e.to_string())?;
    live_on(path, &mut client, network)
        .await
        .map(|(_, payment)| payment)
}

// Read both observations on the payment connection. If a block arrives
// between them, retry the pair once before asking the user to sync.
pub(crate) async fn live_on(
    path: &str,
    client: &mut Client,
    network: WalletNetwork,
) -> Result<(BlockId, PaymentTarget), String> {
    let (block, info) = current_metadata(client).await?;
    let tip = u32::try_from(block.height).map_err(|_| "Invalid network height")?;
    let payment = from_info(path, network, tip, info)?;
    Ok((block, payment))
}

async fn current_metadata(client: &mut Client) -> Result<(BlockId, LightdInfo), String> {
    async fn observe(client: &mut Client) -> Result<(BlockId, LightdInfo), String> {
        let block = sync_engine::get_latest_block(client)
            .await
            .map_err(|e| e.to_string())?;
        Ok((block, metadata(client).await?))
    }
    let pair = observe(client).await?;
    if pair.0.height == pair.1.block_height {
        Ok(pair)
    } else {
        observe(client).await
    }
}

pub(crate) async fn resolve_on(
    path: &str,
    client: &mut Client,
    network: WalletNetwork,
    tip: u32,
) -> Result<PaymentTarget, String> {
    let target = tip.checked_add(1).ok_or("Invalid network height")?.into();
    if BranchId::for_height(&network, tip.into()) != BranchId::Nu8 {
        return Ok(PaymentTarget {
            network,
            selection: BranchId::for_height(&network, target).into(),
            target,
        });
    }
    from_info(path, network, tip, metadata(client).await?)
}

fn from_info(
    path: &str,
    network: WalletNetwork,
    tip: u32,
    info: LightdInfo,
) -> Result<PaymentTarget, String> {
    let selection = info
        .payment_branch(&network, tip.into())
        .map_err(|e| e.to_string())?;
    let payment = PaymentTarget {
        network,
        selection,
        target: tip.checked_add(1).ok_or("Invalid network height")?.into(),
    };
    PROPOSALS
        .lock()
        .map_err(|_| "Branch cache unavailable")?
        .insert(path.to_owned(), payment);
    Ok(payment)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn branch_expiry_respects_the_relay_window_before_an_announced_upgrade() {
        let network = WalletNetwork::Test;
        let tip = 5_000_000u32;
        let payment = |upgrade_height| {
            from_info(
                "test-upgrade-expiry",
                network,
                tip,
                LightdInfo {
                    chain_name: "test".into(),
                    block_height: tip.into(),
                    consensus_branch_id: "01020304".into(),
                    upgrade_height,
                    ..Default::default()
                },
            )
            .unwrap()
        };
        assert_eq!(
            payment(5_000_005).checked_expiry(5_000_100.into()).unwrap(),
            5_000_004.into()
        );
        assert_eq!(
            payment(5_000_004)
                .checked_expiry(5_000_100.into())
                .unwrap_err(),
            super::super::network_upgrade::SEND_HOLD_MESSAGE
        );
    }
}

/// Check the original signed bytes on the broadcast route, including retries.
/// A new branch requires a new payment review, never an automatic re-sign.
pub(crate) async fn check_broadcast(client: &mut Client, raw: &[u8]) -> Result<(), tonic::Status> {
    let Some([5..=7, 0, 0, 128, _, _, _, _, a, b, c, d]) = raw.get(..12) else {
        return Ok(());
    };
    let signed = u32::from_le_bytes([*a, *b, *c, *d]);
    if BranchId::try_from(signed).is_ok() && signed != u32::from(BranchId::Nu8) {
        return Ok(());
    }
    let (live, info) = current_metadata(client)
        .await
        .map_err(tonic::Status::unavailable)?;
    let network = WalletNetwork::from_str(&info.chain_name)
        .ok_or_else(|| tonic::Status::failed_precondition("Unknown broadcast network"))?;
    let tip = u32::try_from(live.height)
        .map_err(|_| tonic::Status::failed_precondition("Invalid broadcast height"))?;
    let current = info
        .payment_branch(&network, tip.into())
        .map_err(|e| tonic::Status::failed_precondition(e.to_string()))?;
    if current.branch().raw() != signed {
        return Err(tonic::Status::failed_precondition(
            "Network upgrade changed. Sync and review the payment again.",
        ));
    }
    Ok(())
}
