//! Per-payment replay domains. Discovery runs after scanning and never
//! substitutes a server hash for a block in the wallet database.
use super::{
    db::{open_existing_wallet_raw_conn_with_timeout, WALLET_DB_BUSY_TIMEOUT},
    network::WalletNetwork,
    sync_engine, tree_states,
};
use rusqlite::{Connection, OptionalExtension};
use std::{
    sync::Mutex,
    time::{Duration, Instant},
};
use zakura_branch_discovery::{
    self as discovery, Anchor, Client, Decision, Frontier, Hash, Height, Network,
};
use zcash_client_backend::proto::service::{Empty, LightdInfo};
use zcash_protocol::consensus::{
    BlockHeight, BranchId, NetworkType, NetworkUpgrade, Parameters, SigningContext,
};

#[derive(Clone, Copy, Debug)]
pub(crate) struct PaymentNetwork {
    pub network: WalletNetwork,
    branch: BranchId,
}
impl Parameters for PaymentNetwork {
    fn network_type(&self) -> NetworkType {
        self.network.network_type()
    }
    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        self.network.activation_height(nu)
    }
    fn signing_context(&self, _height: BlockHeight) -> Option<SigningContext> {
        match self.branch {
            BranchId::Compatible(ctx) => Some(ctx),
            _ => None,
        }
    }
}
impl PaymentNetwork {
    pub fn branch(self) -> BranchId {
        self.branch
    }
}

fn installed(network: WalletNetwork, tip: u32) -> Result<Anchor, String> {
    let (chain, checkpoint) = match network {
        WalletNetwork::Main => {
            let point = tree_states::checkpoint_at_or_before(tip.into())
                .and_then(|height| tree_states::mainnet_chain_state(network, height))
                .map(|state| {
                    Frontier::new(
                        Height(state.block_height().into()),
                        Hash(state.block_hash().0),
                    )
                });
            (Network::Mainnet, point)
        }
        WalletNetwork::Test => (Network::new_default_testnet(), None),
        WalletNetwork::Regtest => {
            use zakura_chain::parameters::testnet::{
                ConfiguredActivationHeights, Parameters as TestParameters, RegtestParameters,
            };
            let active = |upgrade| network.activation_height(upgrade).map(u32::from);
            let parameters = TestParameters::new_regtest(RegtestParameters {
                activation_heights: ConfiguredActivationHeights {
                    nu5: active(NetworkUpgrade::Nu5),
                    nu6: active(NetworkUpgrade::Nu6),
                    nu6_1: active(NetworkUpgrade::Nu6_1),
                    nu6_2: active(NetworkUpgrade::Nu6_2),
                    nu6_3: active(NetworkUpgrade::Nu6_3),
                    nu7: active(NetworkUpgrade::Nu7),
                    nu8: active(NetworkUpgrade::Nu8),
                    ..Default::default()
                },
                ..Default::default()
            })
            .map_err(|e| e.to_string())?;
            (Network::new_configured_testnet(parameters), None)
        }
    };
    Anchor::installed(chain, tip, checkpoint).map_err(|e| e.to_string())
}

fn scanned(db: &Connection, height: u32) -> Result<Option<[u8; 32]>, discovery::Error> {
    let bytes: Option<Vec<u8>> = db
        .query_row("SELECT hash FROM blocks WHERE height=?", [height], |row| {
            row.get(0)
        })
        .optional()?;
    bytes
        .map(|v| v.try_into().map_err(|_| discovery::Error::State))
        .transpose()
}

pub(crate) fn snapshot(
    path: &str,
    network: WalletNetwork,
    target: BlockHeight,
) -> Result<PaymentNetwork, String> {
    let compiled = BranchId::for_height(&network, target);
    let branch = if compiled == BranchId::Nu8 {
        let tip = u32::from(target).saturating_sub(1);
        let db = super::db::open_readonly_conn_with_timeout(
            path,
            Some(super::db::READ_DB_BUSY_TIMEOUT),
        )?;
        discovery::cached(&db, &installed(network, tip)?, compiled, tip, |h| {
            scanned(&db, h)
        })
        .map_err(|e| e.to_string())?
    } else {
        compiled
    };
    Ok(PaymentNetwork { network, branch })
}

struct Hint {
    url: String,
    info: LightdInfo,
    at: Instant,
}
static HINT: Mutex<Option<Hint>> = Mutex::new(None);

pub(crate) fn remember(url: &str, info: &LightdInfo) {
    if let Ok(mut cache) = HINT.lock() {
        *cache = Some(Hint {
            url: url.to_owned(),
            info: info.clone(),
            at: Instant::now(),
        });
    }
}

async fn metadata(client: &mut Client) -> Result<LightdInfo, String> {
    tokio::time::timeout(Duration::from_secs(10), client.get_lightd_info(Empty {}))
        .await
        .map_err(|_| "Network upgrade metadata timed out")?
        .map_err(|e| e.to_string())
        .map(|v| v.into_inner())
}

fn advertised(info: &LightdInfo) -> Result<u32, String> {
    let hex = info
        .consensus_branch_id
        .strip_prefix("0x")
        .unwrap_or(&info.consensus_branch_id);
    if hex.len() != 8 {
        return Err("Missing network upgrade information".into());
    }
    u32::from_str_radix(hex, 16).map_err(|_| "Invalid network upgrade information".into())
}

pub(crate) async fn resolve(
    path: &str,
    url: &str,
    network: WalletNetwork,
    tip: u32,
    peers: &[String],
    mut progress: impl FnMut(u32, u32) -> bool,
) -> Result<PaymentNetwork, String> {
    let target = tip.checked_add(1).ok_or("Invalid network height")?;
    let compiled = BranchId::for_height(&network, target.into());
    let current = BranchId::for_height(&network, tip.into());
    if current != BranchId::Nu8 {
        return Ok(PaymentNetwork {
            network,
            branch: compiled,
        });
    }
    let cached = HINT.lock().ok().and_then(|h| {
        h.as_ref()
            .filter(|h| {
                h.url == url
                    && h.at.elapsed() < Duration::from_secs(30)
                    && h.info.block_height == u64::from(tip)
            })
            .map(|h| h.info.clone())
    });
    let info = if let Some(info) = cached {
        info
    } else {
        let mut client = sync_engine::open_lwd_channel(url)
            .await
            .map_err(|e| e.to_string())?;
        let info = metadata(&mut client).await?;
        remember(url, &info);
        info
    };
    if WalletNetwork::from_str(&info.chain_name) != Some(network)
        || info.block_height != u64::from(tip)
    {
        return Err("Refresh wallet sync before sending".into());
    }
    let hint = advertised(&info)?;
    let db = open_existing_wallet_raw_conn_with_timeout(path, WALLET_DB_BUSY_TIMEOUT)?;
    let anchor = installed(network, tip)?;
    let decision = discovery::decide(&db, &anchor, current, hint, tip, |h| scanned(&db, h))
        .map_err(|e| e.to_string())?;
    let branch = match decision {
        Decision::Compiled => compiled,
        Decision::Verified(context) => context.branch_id(),
        Decision::Verify => {
            if !progress(0, tip) {
                return Err("Verification interrupted".into());
            }
            let mut clients = vec![sync_engine::open_lwd_channel(url)
                .await
                .map_err(|e| e.to_string())?];
            for peer in peers.iter().take(2) {
                if let Ok(client) = sync_engine::open_lwd_channel(peer).await {
                    clients.push(client);
                }
            }
            discovery::discover(db, anchor, hint, clients, scanned, progress)
                .await
                .map_err(|e| e.to_string())?
        }
    };
    Ok(PaymentNetwork { network, branch })
}

/// A changed replay domain requires a new review even for resubmissions.
pub(crate) async fn check_broadcast(client: &mut Client, raw: &[u8]) -> Result<(), tonic::Status> {
    let Some(header) = raw.get(..12) else {
        return Err(tonic::Status::invalid_argument("truncated transaction"));
    };
    let version = u32::from_le_bytes(header[..4].try_into().expect("four bytes"));
    if !matches!(version, 0x80000005..=0x80000007) {
        return Ok(());
    }
    let signed = u32::from_le_bytes(header[8..12].try_into().expect("four bytes"));
    if BranchId::try_from(signed).is_ok() && signed != u32::from(BranchId::Nu8) {
        return Ok(());
    }
    let info = metadata(client).await.map_err(tonic::Status::unavailable)?;
    if advertised(&info).map_err(tonic::Status::failed_precondition)? != signed {
        if let Ok(mut hint) = HINT.lock() {
            *hint = None;
        }
        return Err(tonic::Status::failed_precondition(
            "Network upgrade changed. Sync and review the payment again.",
        ));
    }
    Ok(())
}

/// Never retry a rejected payment here. Refresh the hint on the same route
/// and force the next resolution to reassess the branch before signing.
pub(crate) async fn observe_rejection(
    client: &mut Client,
    result: &Result<zcash_client_backend::proto::service::SendResponse, tonic::Status>,
) {
    let reason = match result {
        Ok(response) if response.error_code != 0 => response.error_message.as_str(),
        Err(status) => status.message(),
        _ => return,
    };
    let reason = reason.to_ascii_lowercase();
    if reason.contains("branch") || reason.contains("consensus") {
        if let Ok(mut hint) = HINT.lock() {
            *hint = None;
        }
        // This client can be an isolated broadcast channel without a known
        // endpoint identity. Do not cache its response against a different URL.
        if metadata(client).await.is_err() {
            log::warn!("Upgrade metadata unavailable after transaction rejection");
        }
    }
}
