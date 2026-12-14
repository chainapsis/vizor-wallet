//! The selected lightwallet endpoint is trusted for branch selection.
//! A cached branch can prepare a proposal, but never authorizes signing.
use super::{network::WalletNetwork, sync_engine};
use std::{
    collections::HashMap,
    sync::{LazyLock, Mutex},
};
use tonic::transport::Channel;
use zcash_client_backend::proto::{
    service::{compact_tx_streamer_client::CompactTxStreamerClient, BlockId},
    BranchError, PaymentBranch,
};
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
        self.selection
            .require_device_support()
            .map_err(|e| e.to_string())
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
        self.selection
            .checked_expiry(self.target, proposed)
            .map_err(|e| match e {
                BranchError::ExpiringSoon => super::network_upgrade::SEND_HOLD_MESSAGE.into(),
                _ => e.to_string(),
            })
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

pub(crate) async fn live_on(
    path: &str,
    client: &mut Client,
    network: WalletNetwork,
) -> Result<(BlockId, PaymentTarget), String> {
    let live = client
        .fetch_payment_branch(&network)
        .await
        .map_err(|e| e.to_string())?;
    let payment = remember(path, network, live.target_height(), live.selection())?;
    Ok((live.tip().clone(), payment))
}

pub(crate) async fn resolve_on(
    path: &str,
    client: &mut Client,
    network: WalletNetwork,
    tip: u32,
) -> Result<PaymentTarget, String> {
    let selection = client
        .fetch_payment_branch_at_tip(&network, tip.into())
        .await
        .map_err(|e| e.to_string())?;
    remember(
        path,
        network,
        tip.checked_add(1).ok_or("Invalid network height")?.into(),
        selection,
    )
}

fn remember(
    path: &str,
    network: WalletNetwork,
    target: BlockHeight,
    selection: PaymentBranch,
) -> Result<PaymentTarget, String> {
    let payment = PaymentTarget {
        network,
        selection,
        target,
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
    use zcash_client_backend::proto::service::LightdInfo;

    #[test]
    fn branch_expiry_respects_the_relay_window_before_an_announced_upgrade() {
        let network = WalletNetwork::Test;
        let tip = 5_000_000u32;
        let payment = |upgrade_height| {
            let selection = LightdInfo {
                chain_name: "test".into(),
                block_height: tip.into(),
                consensus_branch_id: "01020304".into(),
                upgrade_height,
                ..Default::default()
            }
            .payment_branch(&network, tip.into())
            .unwrap();
            remember("test-upgrade-expiry", network, (tip + 1).into(), selection).unwrap()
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
