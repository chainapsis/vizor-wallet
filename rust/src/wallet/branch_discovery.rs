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
use zcash_protocol::consensus::{
    BlockHeight, BranchId, NetworkType, NetworkUpgrade, Parameters, SigningContext,
};

type Client = CompactTxStreamerClient<Channel>;

#[derive(Clone, Copy, Debug)]
pub(crate) struct PaymentNetwork {
    pub network: WalletNetwork,
    branch: BranchId,
    target: BlockHeight,
}

impl Parameters for PaymentNetwork {
    fn network_type(&self) -> NetworkType {
        self.network.network_type()
    }
    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        self.network.activation_height(nu)
    }
    fn signing_context(&self, height: BlockHeight) -> Option<SigningContext> {
        match self.branch {
            BranchId::Compatible(ctx) if height == self.target => Some(ctx),
            _ => None,
        }
    }
}
impl PaymentNetwork {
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
        if matches!(self.branch, BranchId::Compatible(_)) {
            return Err("Hardware signing requires a supported network upgrade.".into());
        }
        Ok(())
    }
    pub fn branch(self) -> BranchId {
        self.branch
    }
}

// Proposals are synchronous and have no endpoint. Keep only the most recent
// observation per wallet. Signing always asks the actual route again, including
// after an endpoint change at the same height.
static PROPOSALS: LazyLock<Mutex<HashMap<String, PaymentNetwork>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

pub(crate) fn snapshot(
    path: &str,
    network: WalletNetwork,
    target: BlockHeight,
) -> Result<PaymentNetwork, String> {
    let cache = PROPOSALS.lock().map_err(|_| "Branch cache unavailable")?;
    if let Some(payment) = cache
        .get(path)
        .filter(|p| p.network == network && p.target == target)
    {
        return Ok(*payment);
    }
    Ok(PaymentNetwork {
        network,
        branch: BranchId::for_height(&network, target),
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
) -> Result<PaymentNetwork, String> {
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
    resolve_on(path, &mut client, network, tip).await
}

pub(crate) async fn resolve_on(
    path: &str,
    client: &mut Client,
    network: WalletNetwork,
    tip: u32,
) -> Result<PaymentNetwork, String> {
    let target = tip.checked_add(1).ok_or("Invalid network height")?.into();
    if BranchId::for_height(&network, tip.into()) != BranchId::Nu8 {
        return Ok(PaymentNetwork {
            network,
            branch: BranchId::for_height(&network, target),
            target,
        });
    }
    let info = metadata(client).await?;
    let branch = info
        .payment_branch(&network, tip.into())
        .map_err(|e| e.to_string())?;
    let payment = PaymentNetwork {
        network,
        branch,
        target,
    };
    PROPOSALS
        .lock()
        .map_err(|_| "Branch cache unavailable")?
        .insert(path.to_owned(), payment);
    Ok(payment)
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
    let info = metadata(client).await.map_err(tonic::Status::unavailable)?;
    let network = WalletNetwork::from_str(&info.chain_name)
        .ok_or_else(|| tonic::Status::failed_precondition("Unknown broadcast network"))?;
    let live = sync_engine::get_latest_block(client)
        .await
        .map_err(|e| tonic::Status::unavailable(e.to_string()))?;
    let tip = u32::try_from(live.height)
        .map_err(|_| tonic::Status::failed_precondition("Invalid broadcast height"))?;
    let current = info
        .payment_branch(&network, tip.into())
        .map_err(|e| tonic::Status::failed_precondition(e.to_string()))?;
    if u32::from(current) != signed {
        return Err(tonic::Status::failed_precondition(
            "Network upgrade changed. Sync and review the payment again.",
        ));
    }
    Ok(())
}
