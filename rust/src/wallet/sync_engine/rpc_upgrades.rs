//! Resolve payment branches on the selected lightwallet connection.
//!
//! ## Trust model and scope boundaries
//!
//! - **Stateless & stack-scoped:** Global [`WalletNetwork`] is never mutated and
//!   no runtime upgrade heights are persisted. Each send, shielding, or PCZT
//!   creation/broadcast resolves a stack-scoped [`RuntimeNetwork`] from fresh
//!   `GetLightdInfo` metadata.
//! - Fetch a fresh tip and branch together even with a complete schedule.
//!   Unfamiliar IDs require NU8 rules and the same public agreement as an
//!   active allowlisted upgrade. Devices require a recognized ID.
//! - **Public 2-of-3 quorum on advertised upgrades:** Built-in mainnet catalog
//!   URLs (`https` + exact catalog host/port for `Stardust`, `Zec Rocks`,
//!   `Zcash Labs`, and built-in community presets) require agreement from at
//!   least two distinct reviewed operators (with tips within
//!   [`MAX_QUORUM_TIP_DRIFT_BLOCKS`]) before accepting an advertised active or
//!   pending upgrade. A transaction confined to the current branch and
//!   expiring strictly before a pending activation can use the base schedule
//!   without accepting the announcement or contacting other operators.
//!   Known scheduled IDs need no peer probes.
//! - **Custom / Testnet / Regtest:** Non-catalog URLs (including alternate
//!   ports), testnet, and regtest trust the pinned server directly with zero
//!   third-party probes.
//! - **Cold boot after activation:** An active allowlisted `consensusBranchId`
//!   works without any prior pending announcement by activating the upgrade on
//!   the stack-scoped [`RuntimeNetwork`] right after the highest preceding known
//!   upgrade.
//! - **Scope:** Covers ordinary sends, swaps, gift cards, shielding, and
//!   hardware PCZT creation/broadcast/storage. Ironwood migrations and the iOS
//!   background outbox stay on compiled-in activation heights.

use std::fmt;
use std::time::Duration;

use futures::stream::{FuturesUnordered, StreamExt};
use http::Uri;
use tonic::transport::Channel;
use zcash_client_backend::proto::service::{
    compact_tx_streamer_client::CompactTxStreamerClient, LightdInfo,
};
use zcash_client_backend::proto::{BranchError, BranchFetchError, PaymentBranch};
use zcash_protocol::consensus::{BlockHeight, BranchId, NetworkType, NetworkUpgrade, Parameters};

use crate::wallet::network::{
    highest_known_activation_before, RuntimeNetwork, WalletNetwork, RPC_UPGRADE_ALLOWLIST,
};

use super::{
    get_lightd_info, get_lightd_info_with_timeout, open_lwd_channel, SyncError, TipRequestScope,
};

const MIN_PUBLIC_OPERATOR_AGREEMENT: usize = 2;
const MAX_QUORUM_TIP_DRIFT_BLOCKS: u32 = 5;
const QUORUM_PROBE_TIMEOUT: Duration = Duration::from_secs(5);

const STARDUST_PROBE_URLS: &[&str] = &[
    "https://us.zec.stardust.rest:443",
    "https://eu.zec.stardust.rest:443",
];
const ZEC_ROCKS_PROBE_URLS: &[&str] = &["https://zec.rocks:443", "https://eu.zec.rocks:443"];
const ZCASH_LABS_PROBE_URLS: &[&str] = &["https://rpc.fastz.cash:443", "https://eu.fastz.cash:443"];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct ResolvedSendNetwork {
    pub network: RuntimeNetwork,
    pub payment: PaymentBranch,
    pub tip_height: u32,
    // Shielding builds its proposal after resolution and must recheck its actual expiry.
    pub skipped_pending: Option<PendingUpgrade>,
}

impl ResolvedSendNetwork {
    /// Caps `requested` at the branch's last block and requires the relay
    /// margin after `target`, the height the transaction is built for. Nodes
    /// refuse a transaction that expires within three blocks of the next block
    /// they would mine. The wallet's target can be ahead of this server's, so
    /// the margin counts from the later of the two.
    pub(crate) fn checked_expiry(
        self,
        target: BlockHeight,
        requested: BlockHeight,
    ) -> Result<BlockHeight, String> {
        let server_target = BlockHeight::from(self.tip_height.saturating_add(1));
        self.payment
            .checked_expiry(target.max(server_target), requested)
            .map_err(|_| crate::wallet::network_upgrade::SEND_HOLD_MESSAGE.to_string())
    }
}

/// lightwalletd answers `GetLatestBlock` from a block cache that its ingestor
/// refreshes every two seconds once it has caught up, and `GetLightdInfo` from
/// the node. For about two seconds after each block the two heights differ,
/// and the library's immediate retry of the pair usually lands in the same
/// window. These waits outlast it; a server whose heights still differ after
/// them fails the payment.
const STALE_TIP_RETRY_DELAYS: [Duration; 3] = [
    Duration::from_millis(500),
    Duration::from_millis(1_000),
    Duration::from_millis(1_500),
];

fn is_stale_tip(error: &BranchFetchError) -> bool {
    matches!(error, BranchFetchError::Branch(BranchError::StaleTip))
}

// Zebra reports its local Regtest chain as "test". Only retry a network-name
// mismatch for an explicitly configured Regtest wallet. Keep its own schedule
// (including private activations) for every branch and expiry check.
#[derive(Clone)]
struct ZebraRegtest<'a, P>(&'a P);

impl<P: Parameters> Parameters for ZebraRegtest<'_, P> {
    fn network_type(&self) -> NetworkType {
        NetworkType::Test
    }

    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        self.0.activation_height(nu)
    }
}

fn try_zebra_name<T>(network: &impl Parameters, result: &Result<T, BranchFetchError>) -> bool {
    network.network_type() == NetworkType::Regtest
        && matches!(
            result,
            Err(BranchFetchError::Branch(BranchError::WrongNetwork))
        )
}

/// Reads the tip and payment branch, waiting while the server's two heights differ.
async fn settled_payment_target(
    client: &mut CompactTxStreamerClient<Channel>,
    network: &impl Parameters,
) -> Result<zcash_client_backend::proto::PaymentTarget, BranchFetchError> {
    let mut delays = STALE_TIP_RETRY_DELAYS.iter();
    loop {
        let mut result = client.fetch_payment_branch(network).await;
        if try_zebra_name(network, &result) {
            result = client.fetch_payment_branch(&ZebraRegtest(network)).await;
        }
        match result {
            Err(e) if is_stale_tip(&e) => match delays.next() {
                Some(delay) => tokio::time::sleep(*delay).await,
                None => return Err(e),
            },
            result => return result,
        }
    }
}

/// Compares the signed branch with the server's, waiting while the server's
/// two heights differ.
async fn settled_transaction_branch(
    client: &mut CompactTxStreamerClient<Channel>,
    network: &impl Parameters,
    raw: &[u8],
) -> Result<(), BranchFetchError> {
    let mut delays = STALE_TIP_RETRY_DELAYS.iter();
    loop {
        let mut result = client.check_transaction_branch(network, raw).await;
        if try_zebra_name(network, &result) {
            result = client
                .check_transaction_branch(&ZebraRegtest(network), raw)
                .await;
        }
        match result {
            Err(e) if is_stale_tip(&e) => match delays.next() {
                Some(delay) => tokio::time::sleep(*delay).await,
                None => return Err(e),
            },
            result => return result,
        }
    }
}

/// Why a signed transaction was not sent.
#[derive(Debug)]
pub(crate) enum BroadcastCheckError {
    /// The server's next block is on a different branch from the signed one,
    /// so it will not accept these bytes.
    BranchChanged(String),
    /// Every other failure, including transport errors and bytes that do not
    /// decode. The same bytes may still be accepted later.
    Other(String),
}

impl fmt::Display for BroadcastCheckError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::BranchChanged(message) | Self::Other(message) => f.write_str(message),
        }
    }
}

impl BroadcastCheckError {
    /// Prefixes the message and keeps the kind.
    pub(crate) fn context(self, prefix: &str) -> Self {
        match self {
            Self::BranchChanged(message) => Self::BranchChanged(format!("{prefix}: {message}")),
            Self::Other(message) => Self::Other(format!("{prefix}: {message}")),
        }
    }
}

impl From<BroadcastCheckError> for String {
    fn from(error: BroadcastCheckError) -> Self {
        error.to_string()
    }
}

/// Only constructed when the selected server agrees with the compiled branch at the tip.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct PendingUpgrade {
    network: WalletNetwork,
    pub tip_height: u32,
    activation_height: u32,
}

impl PendingUpgrade {
    #[cfg(test)]
    pub(crate) fn for_test(
        network: WalletNetwork,
        tip_height: u32,
        activation_height: u32,
    ) -> Self {
        Self {
            network,
            tip_height,
            activation_height,
        }
    }

    pub(crate) fn allows(self, branch: BranchId, expiry: BlockHeight) -> bool {
        // Zero means no expiry. The next block must also be on this branch.
        u32::from(expiry) > self.tip_height
            && u32::from(expiry) < self.activation_height
            && branch == BranchId::for_height(&self.network, self.tip_height.into())
            && branch == BranchId::for_height(&self.network, expiry)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PublicOperator {
    Stardust,
    ZecRocks,
    ZcashLabs,
}

impl PublicOperator {
    const ALL: [Self; 3] = [Self::Stardust, Self::ZecRocks, Self::ZcashLabs];

    fn probe_urls(self) -> &'static [&'static str] {
        match self {
            Self::Stardust => STARDUST_PROBE_URLS,
            Self::ZecRocks => ZEC_ROCKS_PROBE_URLS,
            Self::ZcashLabs => ZCASH_LABS_PROBE_URLS,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum EndpointTrust {
    ReviewedPublic(PublicOperator),
    CommunityPublic,
    PinnedSingleServer,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum UpgradeClaim {
    None,
    Active(NetworkUpgrade),
    Compatible(u32),
    Pending {
        upgrade: NetworkUpgrade,
        activation_height: u32,
    },
}

impl fmt::Display for UpgradeClaim {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::None => write!(f, "none"),
            Self::Compatible(_) => write!(f, "unfamiliar branch"),
            Self::Active(nu) => write!(f, "active {nu}"),
            Self::Pending {
                upgrade,
                activation_height,
            } => write!(f, "pending {upgrade} at height {activation_height}"),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct ParsedObservation {
    branch: Option<BranchId>,
    tip_height: u32,
    claim: UpgradeClaim,
}

fn resolved_payment(
    network: RuntimeNetwork,
    tip_height: u32,
    payment: PaymentBranch,
) -> Result<ResolvedSendNetwork, SyncError> {
    if tip_height == 0 || tip_height == u32::MAX {
        return Err(SyncError::parse("Invalid payment tip"));
    }
    Ok(ResolvedSendNetwork {
        network,
        payment,
        tip_height,
        skipped_pending: None,
    })
}

/// Resolve an allowlisted private activation on the same connection the
/// SDK will use for its fresh payment check. Public schedules are compiled.
async fn broadcast_network(
    client: &mut CompactTxStreamerClient<Channel>,
    network: WalletNetwork,
) -> Result<RuntimeNetwork, SyncError> {
    let eligible = unscheduled_allowlist(network, RPC_UPGRADE_ALLOWLIST);
    if network != WalletNetwork::Regtest || eligible.is_empty() {
        return Ok(RuntimeNetwork::from_base(network));
    }
    let info = get_lightd_info(client).await?;
    let selected = parse_observation(network, &eligible, &info)?;
    apply_claim(network, selected.claim)
}

pub(crate) async fn fresh_payment_target(
    client: &mut CompactTxStreamerClient<Channel>,
    network: WalletNetwork,
) -> Result<zcash_client_backend::proto::PaymentTarget, SyncError> {
    let scope = TipRequestScope::capture();
    scope.ensure_current(|| false)?;
    let runtime = broadcast_network(client, network).await?;
    scope.ensure_current(|| false)?;
    let target = settled_payment_target(client, &runtime)
        .await
        .map_err(|e| SyncError::net(format!("Read payment branch: {e}")))?;
    scope.ensure_current(|| false)?;
    resolved_payment(
        runtime,
        u32::from(target.target_height()) - 1,
        target.selection(),
    )?;
    Ok(target)
}

/// Check the already signed transaction on the channel that will submit it.
pub(crate) async fn check_broadcast_branch(
    client: &mut CompactTxStreamerClient<Channel>,
    network: WalletNetwork,
    raw: &[u8],
) -> Result<(), BroadcastCheckError> {
    let other = |e: &dyn fmt::Display| BroadcastCheckError::Other(e.to_string());
    let scope = TipRequestScope::capture();
    let runtime = broadcast_network(client, network)
        .await
        .map_err(|e| other(&e))?;
    scope.ensure_current(|| false).map_err(|e| other(&e))?;
    settled_transaction_branch(client, &runtime, raw)
        .await
        .map_err(|e| match e {
            BranchFetchError::Branch(BranchError::BranchChanged) => {
                BroadcastCheckError::BranchChanged(e.to_string())
            }
            e => other(&e),
        })?;
    scope.ensure_current(|| false).map_err(|e| other(&e))
}

pub(crate) async fn resolve_send_network(
    lightwalletd_url: &str,
    network: WalletNetwork,
    before_upgrade: impl FnOnce(PendingUpgrade) -> bool,
) -> Result<ResolvedSendNetwork, SyncError> {
    let scope = TipRequestScope::capture();
    scope.ensure_current(|| false)?;
    let mut client = open_lwd_channel(lightwalletd_url).await?;
    resolve_send_network_with_client(
        &mut client,
        lightwalletd_url,
        network,
        scope,
        before_upgrade,
    )
    .await
}

pub(crate) async fn resolve_send_network_with_client(
    client: &mut CompactTxStreamerClient<Channel>,
    lightwalletd_url: &str,
    network: WalletNetwork,
    scope: TipRequestScope,
    before_upgrade: impl FnOnce(PendingUpgrade) -> bool,
) -> Result<ResolvedSendNetwork, SyncError> {
    let eligible = unscheduled_allowlist(network, RPC_UPGRADE_ALLOWLIST);
    resolve_with_policy(
        client,
        lightwalletd_url,
        network,
        scope,
        &eligible,
        before_upgrade,
        None,
    )
    .await
}

async fn resolve_with_policy(
    client: &mut CompactTxStreamerClient<Channel>,
    lightwalletd_url: &str,
    network: WalletNetwork,
    scope: TipRequestScope,
    eligible: &[NetworkUpgrade],
    before_upgrade: impl FnOnce(PendingUpgrade) -> bool,
    peer_override: Option<(EndpointTrust, Vec<Vec<String>>)>,
) -> Result<ResolvedSendNetwork, SyncError> {
    scope.ensure_current(|| false)?;
    let (selected, resolved) = if eligible.is_empty() {
        // A recent tip is only a hint. GetLightdInfo must confirm its height
        // on this connection, otherwise retry with a fresh pair of reads.
        let tip = super::latest_block_for_transaction_with_client(
            client,
            lightwalletd_url,
            network,
            scope,
        )
        .await?;
        let height =
            u32::try_from(tip.height).map_err(|_| SyncError::parse("chain tip exceeds u32"))?;
        let mut result = client
            .fetch_payment_branch_at_tip(&network, height.into())
            .await;
        if try_zebra_name(&network, &result) {
            result = client
                .fetch_payment_branch_at_tip(&ZebraRegtest(&network), height.into())
                .await;
        }
        let (tip_height, payment) = match result {
            Ok(payment) => (height, payment),
            Err(BranchFetchError::Branch(BranchError::StaleTip)) => {
                scope.ensure_current(|| false)?;
                let fresh = settled_payment_target(client, &network)
                    .await
                    .map_err(|e| SyncError::net(format!("Refresh payment branch: {e}")))?;
                (u32::from(fresh.target_height()) - 1, fresh.selection())
            }
            Err(e) => return Err(SyncError::net(format!("Read payment branch: {e}"))),
        };
        scope.ensure_current(|| false)?;
        let resolved = resolved_payment(RuntimeNetwork::from_base(network), tip_height, payment)?;
        if BranchId::try_from(payment.branch().raw()).is_ok() {
            return Ok(resolved);
        }
        (
            ParsedObservation {
                tip_height,
                branch: None,
                claim: UpgradeClaim::Compatible(payment.branch().raw()),
            },
            resolved,
        )
    } else {
        // Some private networks still need the allowlisted activation height
        // before the SDK can validate the advertised ID against their schedule.
        let mut info = get_lightd_info(client).await?;
        scope.ensure_current(|| false)?;
        let selected = parse_observation(network, eligible, &info)?;
        if network == WalletNetwork::Regtest && info.chain_name == "test" {
            info.chain_name = "regtest".into();
        }
        let runtime = apply_claim(network, selected.claim)?;
        let payment = info
            .payment_branch(&runtime, selected.tip_height.into())
            .map_err(|e| SyncError::parse(format!("Invalid payment branch: {e}")))?;
        let resolved = resolved_payment(runtime, selected.tip_height, payment)?;
        if selected.claim == UpgradeClaim::None {
            return Ok(resolved);
        }
        (selected, resolved)
    };

    let (trust, peer_groups) = peer_override.unwrap_or_else(|| {
        let trust = classify_endpoint(network, lightwalletd_url);
        (trust, default_peer_groups(trust))
    });

    if !matches!(trust, EndpointTrust::PinnedSingleServer) {
        if let UpgradeClaim::Pending {
            activation_height, ..
        } = selected.claim
        {
            let tip_height = selected.tip_height;
            let pending = PendingUpgrade {
                network,
                tip_height,
                activation_height,
            };
            if selected.branch == Some(BranchId::for_height(&network, tip_height.into()))
                && before_upgrade(pending)
            {
                scope.ensure_current(|| false)?;
                return Ok(ResolvedSendNetwork {
                    network: RuntimeNetwork::from_base(network),
                    tip_height,
                    payment: resolved.payment,
                    skipped_pending: Some(pending),
                });
            }
        }
        let initial_votes = usize::from(matches!(trust, EndpointTrust::ReviewedPublic(_)));
        verify_public_quorum(
            network,
            eligible,
            selected,
            initial_votes,
            &peer_groups,
            scope,
        )
        .await?;
    }

    scope.ensure_current(|| false)?;
    Ok(resolved)
}

async fn verify_public_quorum(
    network: WalletNetwork,
    eligible: &[NetworkUpgrade],
    selected: ParsedObservation,
    initial_votes: usize,
    peer_groups: &[Vec<String>],
    scope: TipRequestScope,
) -> Result<(), SyncError> {
    let mut pending: FuturesUnordered<_> = peer_groups
        .iter()
        .map(|urls| probe_operator_group(network, eligible, selected, urls, scope))
        .collect();

    let mut votes = initial_votes;
    let mut remaining = pending.len();
    while let Some(outcome) = pending.next().await {
        remaining -= 1;
        if outcome? {
            votes += 1;
            if votes >= MIN_PUBLIC_OPERATOR_AGREEMENT {
                return Ok(());
            }
        }
        if votes + remaining < MIN_PUBLIC_OPERATOR_AGREEMENT {
            break;
        }
    }

    Err(SyncError::net(format!(
        "Could not confirm advertised network upgrade ({}) across independent public servers; try again or switch server",
        selected.claim
    )))
}

async fn probe_operator_group(
    network: WalletNetwork,
    eligible: &[NetworkUpgrade],
    selected: ParsedObservation,
    urls: &[String],
    scope: TipRequestScope,
) -> Result<bool, SyncError> {
    for url in urls {
        scope.ensure_current(|| false)?;
        let fetched = tokio::time::timeout(QUORUM_PROBE_TIMEOUT, async {
            let mut client = open_lwd_channel(url).await?;
            get_lightd_info_with_timeout(&mut client, QUORUM_PROBE_TIMEOUT).await
        })
        .await;
        scope.ensure_current(|| false)?;

        let Ok(Ok(info)) = fetched else {
            continue;
        };
        if let UpgradeClaim::Compatible(raw) = selected.claim {
            if let Ok(tip) = u32::try_from(info.block_height) {
                if tip.abs_diff(selected.tip_height) <= MAX_QUORUM_TIP_DRIFT_BLOCKS
                    && info
                        .payment_branch(&network, tip.into())
                        .is_ok_and(|p| p.branch().raw() == raw)
                {
                    return Ok(true);
                }
            }
            continue;
        }
        let Ok(peer) = parse_observation(network, eligible, &info) else {
            continue;
        };
        let tips_close =
            peer.tip_height.abs_diff(selected.tip_height) <= MAX_QUORUM_TIP_DRIFT_BLOCKS;
        if tips_close && peer.claim == selected.claim {
            return Ok(true);
        }
    }
    Ok(false)
}

fn unscheduled_allowlist(
    network: WalletNetwork,
    allowlist: &[NetworkUpgrade],
) -> Vec<NetworkUpgrade> {
    allowlist
        .iter()
        .copied()
        .filter(|&nu| network.activation_height(nu).is_none())
        .collect()
}

fn classify_endpoint(network: WalletNetwork, lightwalletd_url: &str) -> EndpointTrust {
    if network != WalletNetwork::Main {
        return EndpointTrust::PinnedSingleServer;
    }
    let Some((scheme, host, port)) = normalized_endpoint(lightwalletd_url) else {
        return EndpointTrust::PinnedSingleServer;
    };
    if scheme != "https" {
        return EndpointTrust::PinnedSingleServer;
    }
    match (host.as_str(), port) {
        ("us.zec.stardust.rest" | "eu.zec.stardust.rest" | "kr.zec.stardust.rest", 443) => {
            EndpointTrust::ReviewedPublic(PublicOperator::Stardust)
        }
        ("zec.rocks" | "eu.zec.rocks" | "na.zec.rocks" | "sa.zec.rocks" | "ap.zec.rocks", 443) => {
            EndpointTrust::ReviewedPublic(PublicOperator::ZecRocks)
        }
        (
            "rpc.fastz.cash" | "eu.fastz.cash" | "na.fastz.cash" | "sa.fastz.cash"
            | "ap.fastz.cash",
            443,
        ) => EndpointTrust::ReviewedPublic(PublicOperator::ZcashLabs),
        ("z3.deepikaw.xyz" | "zprivacy.online", 443) | ("lwd.zcashexplorer.app", 9067) => {
            EndpointTrust::CommunityPublic
        }
        _ => EndpointTrust::PinnedSingleServer,
    }
}

fn default_peer_groups(trust: EndpointTrust) -> Vec<Vec<String>> {
    match trust {
        EndpointTrust::PinnedSingleServer => Vec::new(),
        EndpointTrust::ReviewedPublic(selected_op) => PublicOperator::ALL
            .into_iter()
            .filter(|&op| op != selected_op)
            .map(|op| op.probe_urls().iter().map(|s| (*s).to_string()).collect())
            .collect(),
        EndpointTrust::CommunityPublic => PublicOperator::ALL
            .into_iter()
            .map(|op| op.probe_urls().iter().map(|s| (*s).to_string()).collect())
            .collect(),
    }
}

fn normalized_endpoint(url: &str) -> Option<(String, String, u16)> {
    let uri = url.trim().parse::<Uri>().ok()?;
    let scheme = uri.scheme_str()?.to_ascii_lowercase();
    let host = uri.host()?.trim_end_matches('.').to_ascii_lowercase();
    let default_port = match scheme.as_str() {
        "https" => 443,
        "http" => 80,
        _ => return None,
    };
    Some((scheme, host, uri.port_u16().unwrap_or(default_port)))
}

fn chain_name_matches(network: WalletNetwork, chain_name: &str) -> bool {
    let name = chain_name.trim().to_ascii_lowercase();
    match network {
        WalletNetwork::Main => matches!(name.as_str(), "main" | "mainnet"),
        WalletNetwork::Test => matches!(name.as_str(), "test" | "testnet"),
        // zcashd reports "regtest", but Zebra reports its regtest as "test".
        WalletNetwork::Regtest => matches!(name.as_str(), "regtest" | "test"),
    }
}

fn parse_observation(
    network: WalletNetwork,
    eligible: &[NetworkUpgrade],
    info: &LightdInfo,
) -> Result<ParsedObservation, SyncError> {
    if !chain_name_matches(network, &info.chain_name) {
        return Err(SyncError::parse(format!(
            "GetLightdInfo chainName {:?} does not match {:?}",
            info.chain_name, network
        )));
    }
    let tip_height = u32::try_from(info.block_height)
        .map_err(|_| SyncError::parse("GetLightdInfo blockHeight exceeds u32"))?;
    if tip_height == 0 {
        return Err(SyncError::parse("GetLightdInfo returned blockHeight 0"));
    }

    let branch = parse_branch_id(&info.consensus_branch_id)?;
    if let Some(upgrade) = branch.and_then(|id| id.network_upgrade()) {
        if eligible.contains(&upgrade) {
            let floor = require_floor(network, upgrade)?;
            if tip_height <= floor {
                return Err(SyncError::parse(format!(
                    "GetLightdInfo claimed {upgrade} active at tip {tip_height} <= prior upgrade {floor}"
                )));
            }
            return Ok(ParsedObservation {
                branch,
                tip_height,
                claim: UpgradeClaim::Active(upgrade),
            });
        }
    }

    if let Some(upgrade) = match_allowlisted_upgrade_name(&info.upgrade_name, eligible) {
        if info.upgrade_height > u64::from(tip_height) {
            if let Ok(activation_height) = u32::try_from(info.upgrade_height) {
                let floor = require_floor(network, upgrade)?;
                if activation_height <= floor {
                    return Err(SyncError::parse(format!(
                        "GetLightdInfo claimed {upgrade} pending at {activation_height} <= prior upgrade {floor}"
                    )));
                }
                return Ok(ParsedObservation {
                    branch,
                    tip_height,
                    claim: UpgradeClaim::Pending {
                        upgrade,
                        activation_height,
                    },
                });
            }
        }
    }

    Ok(ParsedObservation {
        branch,
        tip_height,
        claim: UpgradeClaim::None,
    })
}

fn require_floor(network: WalletNetwork, upgrade: NetworkUpgrade) -> Result<u32, SyncError> {
    highest_known_activation_before(network, upgrade)
        .ok_or_else(|| SyncError::parse(format!("no preceding upgrade height for {upgrade}")))
}

fn parse_branch_id(raw: &str) -> Result<Option<BranchId>, SyncError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    let hex = trimmed
        .strip_prefix("0x")
        .or_else(|| trimmed.strip_prefix("0X"))
        .unwrap_or(trimmed);
    let branch_u32 = u32::from_str_radix(hex, 16)
        .map_err(|_| SyncError::parse(format!("invalid consensusBranchId {raw:?}")))?;
    Ok(BranchId::try_from(branch_u32).ok())
}

fn normalize_upgrade_name(name: &str) -> String {
    name.chars()
        .filter_map(|c| match c {
            '_' => Some('.'),
            c if c.is_ascii_alphanumeric() || c == '.' => Some(c.to_ascii_lowercase()),
            _ => None,
        })
        .collect()
}

fn match_allowlisted_upgrade_name(
    raw_name: &str,
    eligible: &[NetworkUpgrade],
) -> Option<NetworkUpgrade> {
    let normalized = normalize_upgrade_name(raw_name);
    (!normalized.is_empty()).then(|| {
        eligible
            .iter()
            .copied()
            .find(|nu| normalize_upgrade_name(&nu.to_string()) == normalized)
    })?
}

fn apply_claim(network: WalletNetwork, claim: UpgradeClaim) -> Result<RuntimeNetwork, SyncError> {
    match claim {
        UpgradeClaim::None | UpgradeClaim::Compatible(_) => Ok(RuntimeNetwork::from_base(network)),
        UpgradeClaim::Active(upgrade) => {
            let synthetic_height = require_floor(network, upgrade)?
                .checked_add(1)
                .ok_or_else(|| SyncError::parse("activation height overflow"))?;
            Ok(RuntimeNetwork::with_upgrade_activation(
                network,
                upgrade,
                BlockHeight::from_u32(synthetic_height),
            ))
        }
        UpgradeClaim::Pending {
            upgrade,
            activation_height,
        } => Ok(RuntimeNetwork::with_upgrade_activation(
            network,
            upgrade,
            BlockHeight::from_u32(activation_height),
        )),
    }
}

#[cfg(test)]
mod tests {
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };

    use bytes::Bytes;
    use http_body_util::Full;
    use hyper::service::service_fn;
    use prost::Message;

    use super::*;
    use crate::network_privacy;
    use crate::wallet::network_upgrade;
    use crate::wallet::sync_engine::test_lwd::v5_payment;

    struct MockInfoServer {
        url: String,
        client: CompactTxStreamerClient<Channel>,
        calls: Arc<AtomicUsize>,
        server: tokio::task::JoinHandle<()>,
    }

    impl Drop for MockInfoServer {
        fn drop(&mut self) {
            self.server.abort();
        }
    }

    impl MockInfoServer {
        async fn start(info: LightdInfo) -> Self {
            Self::start_lagging(info, Duration::ZERO).await
        }

        /// Like lightwalletd just after a block: for `lag` after the server
        /// starts, `GetLatestBlock` reads a block cache that still ends one
        /// block before the node's tip, which `GetLightdInfo` reports.
        async fn start_lagging(info: LightdInfo, lag: Duration) -> Self {
            let cache_current_at = std::time::Instant::now() + lag;
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            let calls = Arc::new(AtomicUsize::new(0));
            let calls_srv = calls.clone();
            let server = tokio::spawn(async move {
                while let Ok((stream, _)) = listener.accept().await {
                    let (info, calls) = (info.clone(), calls_srv.clone());
                    tokio::spawn(async move {
                        let svc = service_fn(move |req: hyper::Request<hyper::body::Incoming>| {
                            let (info, calls) = (info.clone(), calls.clone());
                            async move {
                                let mut payload = Vec::new();
                                if req.uri().path().ends_with("/GetLatestBlock") {
                                    let cached = std::time::Instant::now() >= cache_current_at;
                                    zcash_client_backend::proto::service::BlockId {
                                        height: info.block_height - u64::from(!cached),
                                        hash: vec![],
                                    }
                                    .encode(&mut payload)
                                    .unwrap();
                                } else {
                                    calls.fetch_add(1, Ordering::SeqCst);
                                    info.encode(&mut payload).unwrap();
                                }
                                let mut framed = Vec::with_capacity(5 + payload.len());
                                framed.push(0);
                                framed.extend_from_slice(&(payload.len() as u32).to_be_bytes());
                                framed.extend_from_slice(&payload);
                                Ok::<_, std::convert::Infallible>(
                                    hyper::Response::builder()
                                        .header("content-type", "application/grpc")
                                        .header("grpc-status", "0")
                                        .body(Full::new(Bytes::from(framed)))
                                        .unwrap(),
                                )
                            }
                        });
                        let _ = hyper::server::conn::http2::Builder::new(
                            hyper_util::rt::TokioExecutor::new(),
                        )
                        .serve_connection(hyper_util::rt::TokioIo::new(stream), svc)
                        .await;
                    });
                }
            });
            let url = format!("http://{addr}");
            let channel = tonic::transport::Endpoint::from_shared(url.clone())
                .unwrap()
                .connect()
                .await
                .unwrap();
            Self {
                url,
                client: CompactTxStreamerClient::new(channel),
                calls,
                server,
            }
        }
    }

    fn info(tip: u64, branch: BranchId, upgrade_name: &str, upgrade_height: u64) -> LightdInfo {
        LightdInfo {
            chain_name: "main".to_string(),
            block_height: tip,
            consensus_branch_id: format!("{:08x}", u32::from(branch)),
            upgrade_name: upgrade_name.to_string(),
            upgrade_height,
            ..Default::default()
        }
    }

    #[tokio::test]
    async fn scheduled_network_checks_rpc_branch_and_expiry() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let tip = 3_685_010;
        let mut selected = MockInfoServer::start(LightdInfo {
            consensus_branch_id: "12345678".into(),
            ..info(tip, BranchId::Nu8, "", tip + 10)
        })
        .await;
        let resolve = |url: String| async move {
            resolve_send_network(&url, WalletNetwork::Main, |_| false).await
        };
        let result = resolve(selected.url.clone()).await.unwrap();
        assert_eq!(result.payment.branch().raw(), 0x12345678);
        assert_eq!(result.payment.branch().rules(), BranchId::Nu8);
        assert!(result.payment.require_device_support().is_err());
        check_broadcast_branch(
            &mut selected.client,
            WalletNetwork::Main,
            &v5_payment(0x12345678),
        )
        .await
        .unwrap();
        let server_target = BlockHeight::from(tip as u32 + 1);
        assert_eq!(
            result
                .checked_expiry(server_target, 3_685_100.into())
                .unwrap(),
            3_685_019.into()
        );
        assert!(result
            .checked_expiry(server_target, 3_685_013.into())
            .is_err());
        // The wallet can target a later block than this server's tip. Nodes
        // count the relay margin from the next block they mine, so the later
        // target sets the margin, and an earlier one cannot widen it.
        assert_eq!(
            result
                .checked_expiry(server_target, 3_685_014.into())
                .unwrap(),
            3_685_014.into()
        );
        assert!(result
            .checked_expiry(server_target + 1, 3_685_014.into())
            .is_err());
        assert!(result
            .checked_expiry(3_685_017.into(), 3_685_100.into())
            .is_err());
        assert!(result.checked_expiry(1.into(), 3_685_013.into()).is_err());

        for raw in ["12345678", "87654321"] {
            let peer = MockInfoServer::start(LightdInfo {
                consensus_branch_id: raw.into(),
                ..info(tip, BranchId::Nu8, "", 0)
            })
            .await;
            let agreement = resolve_with_policy(
                &mut selected.client,
                &selected.url,
                WalletNetwork::Main,
                TipRequestScope::capture(),
                &[],
                |_| false,
                Some((
                    EndpointTrust::ReviewedPublic(PublicOperator::Stardust),
                    vec![vec![peer.url.clone()]],
                )),
            )
            .await;
            assert_eq!(agreement.is_ok(), raw == "12345678");
            assert_eq!(peer.calls.load(Ordering::SeqCst), 1);
        }

        let mut conflicting =
            MockInfoServer::start(info(3_684_999, BranchId::Nu7, "", 3_685_100)).await;
        assert!(resolve(conflicting.url.clone()).await.is_err());
        let raw = v5_payment(BranchId::Nu8.into());
        assert!(
            check_broadcast_branch(&mut conflicting.client, WalletNetwork::Main, &raw)
                .await
                .is_err()
        );
        let activation = MockInfoServer::start(info(3_684_999, BranchId::Nu7, "", 3_685_000)).await;
        assert_eq!(
            resolve(activation.url.clone())
                .await
                .unwrap()
                .payment
                .branch(),
            BranchId::Nu8.into()
        );
    }

    /// lightwalletd's block cache trails its node for about two seconds
    /// after each block. Every branch read waits that out on its connection.
    #[tokio::test]
    async fn branch_reads_wait_for_the_block_cache() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let tip = 3_685_010;
        let lagging = || {
            MockInfoServer::start_lagging(
                info(tip, BranchId::Nu8, "", 0),
                Duration::from_millis(1_200),
            )
        };

        let mut server = lagging().await;
        let target = fresh_payment_target(&mut server.client, WalletNetwork::Main)
            .await
            .unwrap();
        assert_eq!(target.target_height(), (tip as u32 + 1).into());

        let mut server = lagging().await;
        check_broadcast_branch(
            &mut server.client,
            WalletNetwork::Main,
            &v5_payment(BranchId::Nu8.into()),
        )
        .await
        .unwrap();

        let server = lagging().await;
        let resolved = resolve_send_network(&server.url, WalletNetwork::Main, |_| false)
            .await
            .unwrap();
        assert_eq!(resolved.tip_height, tip as u32);
    }

    /// A server whose heights never agree fails after the bounded waits.
    #[tokio::test]
    async fn branch_reads_stop_waiting_for_a_stale_cache() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let mut server = MockInfoServer::start_lagging(
            info(3_685_010, BranchId::Nu8, "", 0),
            Duration::from_secs(3_600),
        )
        .await;
        let started = std::time::Instant::now();
        let error = check_broadcast_branch(
            &mut server.client,
            WalletNetwork::Main,
            &v5_payment(BranchId::Nu8.into()),
        )
        .await
        .unwrap_err();
        assert!(matches!(error, BroadcastCheckError::Other(_)), "{error}");
        assert!(error.to_string().contains("Refresh wallet sync"), "{error}");
        let waited: Duration = STALE_TIP_RETRY_DELAYS.iter().sum();
        assert!(started.elapsed() >= waited);
        // Two reads of the pair per library call, one call per wait and one more.
        assert_eq!(
            server.calls.load(Ordering::SeqCst),
            2 * (STALE_TIP_RETRY_DELAYS.len() + 1)
        );
    }

    /// Keep a mismatch distinct from invalid bytes and a wrong network.
    /// A lagging server can report an older branch until it catches up.
    #[tokio::test]
    async fn broadcast_check_separates_branch_changes_from_other_failures() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let mut server = MockInfoServer::start(info(3_685_010, BranchId::Nu8, "", 0)).await;
        let changed = check_broadcast_branch(
            &mut server.client,
            WalletNetwork::Main,
            &v5_payment(BranchId::Nu7.into()),
        )
        .await
        .unwrap_err();
        assert!(
            matches!(changed, BroadcastCheckError::BranchChanged(_)),
            "{changed}"
        );
        let mut truncated = v5_payment(BranchId::Nu8.into());
        truncated.truncate(12);
        let invalid = check_broadcast_branch(&mut server.client, WalletNetwork::Main, &truncated)
            .await
            .unwrap_err();
        assert!(
            matches!(invalid, BroadcastCheckError::Other(_)),
            "{invalid}"
        );
        let mut testnet = MockInfoServer::start(LightdInfo {
            chain_name: "test".into(),
            ..info(3_685_010, BranchId::Nu8, "", 0)
        })
        .await;
        let wrong_network = check_broadcast_branch(
            &mut testnet.client,
            WalletNetwork::Main,
            &v5_payment(BranchId::Nu8.into()),
        )
        .await
        .unwrap_err();
        assert!(
            matches!(wrong_network, BroadcastCheckError::Other(_)),
            "{wrong_network}"
        );
    }

    #[test]
    fn allowlist_and_endpoint_trust_rules() {
        assert!(unscheduled_allowlist(WalletNetwork::Main, &[NetworkUpgrade::Nu7]).is_empty());
        assert!(unscheduled_allowlist(WalletNetwork::Test, &[NetworkUpgrade::Nu7]).is_empty());
        assert_eq!(
            unscheduled_allowlist(WalletNetwork::Regtest, &[NetworkUpgrade::Nu7]),
            vec![NetworkUpgrade::Nu7]
        );
        assert_eq!(
            classify_endpoint(WalletNetwork::Main, "https://EU.ZEC.STARDUST.REST.:443"),
            EndpointTrust::ReviewedPublic(PublicOperator::Stardust)
        );
        assert_eq!(
            classify_endpoint(WalletNetwork::Main, "https://lwd.zcashexplorer.app:9067"),
            EndpointTrust::CommunityPublic
        );
        for custom in [
            "https://nu8.fastz.cash:443",
            "https://rpc.fastz.cash:9067",
            "http://rpc.fastz.cash:443",
        ] {
            assert_eq!(
                classify_endpoint(WalletNetwork::Main, custom),
                EndpointTrust::PinnedSingleServer
            );
        }
        assert_eq!(
            classify_endpoint(WalletNetwork::Regtest, "http://127.0.0.1:9067"),
            EndpointTrust::PinnedSingleServer
        );
    }

    #[test]
    fn observation_parsing_and_expiry_cap() {
        let eligible = [NetworkUpgrade::Nu7];
        let floor =
            highest_known_activation_before(WalletNetwork::Main, NetworkUpgrade::Nu7).unwrap();

        // Cold-boot active upgrade (no upgradeName/upgradeHeight) resolves active branch.
        let active = parse_observation(
            WalletNetwork::Main,
            &eligible,
            &info(u64::from(floor + 100), BranchId::Nu7, "", 0),
        )
        .unwrap();
        let active_net = apply_claim(WalletNetwork::Main, active.claim).unwrap();
        assert_eq!(
            BranchId::for_height(&active_net, BlockHeight::from_u32(floor + 101)),
            BranchId::Nu7
        );

        // Pending upgrade normalizes separators and caps expiry at activation - 1.
        let pending = parse_observation(
            WalletNetwork::Main,
            &eligible,
            &info(
                u64::from(floor + 100),
                BranchId::Nu6_3,
                "nu-7",
                u64::from(floor + 110),
            ),
        )
        .unwrap();
        let pending_net = apply_claim(WalletNetwork::Main, pending.claim).unwrap();
        assert_eq!(
            network_upgrade::cap_expiry_at_branch_end(
                &pending_net,
                BlockHeight::from_u32(floor + 101),
                BlockHeight::from_u32(floor + 141),
            ),
            BlockHeight::from_u32(floor + 109)
        );

        // Stale pending ignored; invalid chain/height/hex rejected.
        assert_eq!(
            parse_observation(
                WalletNetwork::Main,
                &eligible,
                &info(
                    u64::from(floor + 110),
                    BranchId::Nu6_3,
                    "NU7",
                    u64::from(floor + 110)
                ),
            )
            .unwrap()
            .claim,
            UpgradeClaim::None
        );
        assert!(parse_observation(
            WalletNetwork::Main,
            &eligible,
            &info(u64::from(floor), BranchId::Nu7, "", 0),
        )
        .is_err());
        assert!(parse_observation(
            WalletNetwork::Main,
            &eligible,
            &LightdInfo {
                chain_name: "test".to_string(),
                block_height: u64::from(floor + 10),
                ..Default::default()
            },
        )
        .is_err());
    }

    #[tokio::test]
    async fn pending_quorum_depends_on_transaction_lifetime_and_current_branch() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        // Model the old unscheduled NU8 path. Use a different height from the
        // compiled schedule so an accidental override is observable.
        let tip = 3_676_059;
        let activation = 3_684_999u32;
        let announced = info(tip, BranchId::Nu7, "NU8", activation.into());
        let mut selected = MockInfoServer::start(announced.clone()).await;
        let silent = MockInfoServer::start(info(tip, BranchId::Nu7, "", 0)).await;
        let public = |peer: &MockInfoServer| {
            Some((
                EndpointTrust::ReviewedPublic(PublicOperator::Stardust),
                vec![vec![peer.url.clone()]],
            ))
        };
        let network = WalletNetwork::Main;
        for expiry in [3_676_180, activation - 1, activation, activation + 1, 0] {
            let result = resolve_with_policy(
                &mut selected.client,
                &selected.url,
                network,
                TipRequestScope::capture(),
                &[NetworkUpgrade::Nu8],
                |pending| pending.allows(BranchId::Nu7, expiry.into()),
                public(&silent),
            )
            .await;
            if expiry > 0 && expiry < activation {
                let resolved = result.unwrap();
                assert_eq!(resolved.network, RuntimeNetwork::from_base(network));
                assert!(resolved.skipped_pending.is_some());
                assert_eq!(silent.calls.load(Ordering::SeqCst), 0);
            } else {
                assert!(result
                    .unwrap_err()
                    .to_string()
                    .contains("Could not confirm"));
            }
        }
        assert_eq!(silent.calls.load(Ordering::SeqCst), 3);

        // The original quorum can still install a schedule that affects this send.
        let agreeing = MockInfoServer::start(announced.clone()).await;
        let resolved = resolve_with_policy(
            &mut selected.client,
            &selected.url,
            network,
            TipRequestScope::capture(),
            &[NetworkUpgrade::Nu8],
            |pending| pending.allows(BranchId::Nu7, activation.into()),
            public(&agreeing),
        )
        .await
        .unwrap();
        assert!(resolved.skipped_pending.is_none());
        assert_eq!(
            resolved.network.activation_height(NetworkUpgrade::Nu8),
            Some(activation.into())
        );

        for branch in [
            String::new(),
            "deadbeef".into(),
            format!("{:08x}", u32::from(BranchId::Nu6_3)),
        ] {
            let mut mismatched = MockInfoServer::start(LightdInfo {
                consensus_branch_id: branch,
                ..announced.clone()
            })
            .await;
            assert!(resolve_with_policy(
                &mut mismatched.client,
                &mismatched.url,
                network,
                TipRequestScope::capture(),
                &[NetworkUpgrade::Nu8],
                |_| panic!("no shortcut without a matching current branch"),
                public(&silent),
            )
            .await
            .is_err());
        }
    }

    #[test]
    fn pending_upgrade_requires_a_finite_current_branch_window() {
        let pending = PendingUpgrade::for_test(WalletNetwork::Main, 3_676_059, 3_685_100);
        assert!(!pending.allows(BranchId::Nu7, 0.into()));
        assert!(!pending.allows(BranchId::Nu7, 3_676_059.into()));
        assert!(!pending.allows(BranchId::Nu8, 3_676_180.into()));
        assert!(!pending.allows(BranchId::Nu7, 3_685_000.into()));
        let imminent = PendingUpgrade::for_test(WalletNetwork::Main, 3_676_059, 3_676_060);
        assert!(!imminent.allows(BranchId::Nu7, 3_676_060.into()));
    }

    #[tokio::test]
    async fn quorum_enforces_two_operators_and_pinned_custom_skips_peers() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        let tip = 3_500_000u32;
        let mut selected = MockInfoServer::start(info(u64::from(tip), BranchId::Nu7, "", 0)).await;
        let agreeing = MockInfoServer::start(info(u64::from(tip + 2), BranchId::Nu7, "", 0)).await;
        let disagreeing = MockInfoServer::start(info(u64::from(tip), BranchId::Nu6_3, "", 0)).await;

        // Custom pinned server activates on cold boot with zero peer calls.
        let resolved = resolve_with_policy(
            &mut selected.client,
            &selected.url,
            WalletNetwork::Main,
            TipRequestScope::capture(),
            &[NetworkUpgrade::Nu7],
            |_| panic!("active upgrades require the existing trust policy"),
            Some((
                EndpointTrust::PinnedSingleServer,
                vec![vec![disagreeing.url.clone()]],
            )),
        )
        .await
        .unwrap();
        assert_eq!(
            BranchId::for_height(&resolved.network, BlockHeight::from_u32(tip + 1)),
            BranchId::Nu7
        );
        assert_eq!(disagreeing.calls.load(Ordering::SeqCst), 0);

        // Public 2-of-3 quorum succeeds when 1 other reviewed operator agrees.
        assert!(resolve_with_policy(
            &mut selected.client,
            "https://us.zec.stardust.rest:443",
            WalletNetwork::Main,
            TipRequestScope::capture(),
            &[NetworkUpgrade::Nu7],
            |_| panic!("active upgrades require the existing trust policy"),
            Some((
                EndpointTrust::ReviewedPublic(PublicOperator::Stardust),
                vec![vec![agreeing.url.clone()], vec![disagreeing.url.clone()]],
            )),
        )
        .await
        .is_ok());

        // Single compromised public server without peer agreement is refused.
        assert!(resolve_with_policy(
            &mut selected.client,
            "https://us.zec.stardust.rest:443",
            WalletNetwork::Main,
            TipRequestScope::capture(),
            &[NetworkUpgrade::Nu7],
            |_| panic!("active upgrades require the existing trust policy"),
            Some((
                EndpointTrust::ReviewedPublic(PublicOperator::Stardust),
                vec![vec![disagreeing.url.clone()], vec![disagreeing.url.clone()],],
            )),
        )
        .await
        .is_err());

        // Stale or disagreeing first regional URL falls back to an agreeing
        // alternate endpoint for the same operator.
        let stale = MockInfoServer::start(info(
            u64::from(tip - MAX_QUORUM_TIP_DRIFT_BLOCKS - 5),
            BranchId::Nu7,
            "",
            0,
        ))
        .await;
        assert!(resolve_with_policy(
            &mut selected.client,
            "https://us.zec.stardust.rest:443",
            WalletNetwork::Main,
            TipRequestScope::capture(),
            &[NetworkUpgrade::Nu7],
            |_| panic!("active upgrades require the existing trust policy"),
            Some((
                EndpointTrust::ReviewedPublic(PublicOperator::Stardust),
                vec![
                    vec![stale.url.clone(), agreeing.url.clone()],
                    vec![disagreeing.url.clone()],
                ],
            )),
        )
        .await
        .is_ok());
        assert!(resolve_with_policy(
            &mut selected.client,
            "https://us.zec.stardust.rest:443",
            WalletNetwork::Main,
            TipRequestScope::capture(),
            &[NetworkUpgrade::Nu7],
            |_| panic!("active upgrades require the existing trust policy"),
            Some((
                EndpointTrust::ReviewedPublic(PublicOperator::Stardust),
                vec![
                    vec![disagreeing.url.clone(), agreeing.url.clone()],
                    vec![disagreeing.url.clone()],
                ],
            )),
        )
        .await
        .is_ok());
    }

    #[test]
    fn regtest_accepts_zcashd_and_zebra_chain_names() {
        for name in ["regtest", "test"] {
            assert!(chain_name_matches(WalletNetwork::Regtest, name));
        }
        assert!(!chain_name_matches(WalletNetwork::Regtest, "main"));
        assert!(!chain_name_matches(WalletNetwork::Main, "regtest"));
        assert!(!chain_name_matches(WalletNetwork::Test, "regtest"));
    }

    #[test]
    fn public_networks_use_compiled_nu8_without_rpc_agreement() {
        for (network, height) in [
            (WalletNetwork::Main, 3_685_000),
            (WalletNetwork::Test, 4_726_000),
        ] {
            assert!(unscheduled_allowlist(network, RPC_UPGRADE_ALLOWLIST).is_empty());
            let resolved = resolved_payment(
                RuntimeNetwork::from_base(network),
                height - 1u32,
                BranchId::Nu8.into(),
            )
            .unwrap();
            assert_eq!(
                BranchId::for_height(&resolved.network, (height - 1).into()),
                BranchId::Nu7
            );
            assert_eq!(
                BranchId::for_height(&resolved.network, height.into()),
                BranchId::Nu8
            );
            #[cfg(feature = "bonsai-regtest")]
            assert_eq!(
                crate::wallet::network::bonsai_activation(network),
                Some(height.into())
            );
        }
    }

    #[tokio::test]
    async fn unscheduled_network_statelessly_activates_allowlisted_nu8() {
        let _route = network_privacy::test_route_policy::lock_route_policy();
        use crate::wallet::network::{
            configure_regtest_nu6_3_activation_height, configure_regtest_nu7_activation_height,
        };
        configure_regtest_nu6_3_activation_height(2).unwrap();
        configure_regtest_nu7_activation_height(3).unwrap();
        let network = WalletNetwork::Regtest;
        let info = |tip, branch, name: &str, height| LightdInfo {
            chain_name: "regtest".into(),
            ..info(tip, branch, name, height)
        };
        let eligible = unscheduled_allowlist(network, RPC_UPGRADE_ALLOWLIST);
        assert_eq!(eligible, vec![NetworkUpgrade::Nu8]);
        assert_eq!(u32::from(BranchId::Nu8), 0x42e1_3092);

        let nu7 = u32::from(network.activation_height(NetworkUpgrade::Nu7).unwrap());
        let nu8 = nu7 + 50_000;
        let mut server = MockInfoServer::start(info(nu8.into(), BranchId::Nu8, "", 0)).await;
        let resolved = resolve_send_network(&server.url, network, |_| false)
            .await
            .unwrap();
        assert_eq!(resolved.payment.branch().rules(), BranchId::Nu8);
        let raw = v5_payment(resolved.payment.branch().raw());
        check_broadcast_branch(&mut server.client, network, &raw)
            .await
            .unwrap();

        let mut zebra = MockInfoServer::start(LightdInfo {
            chain_name: "test".into(),
            ..info(nu8.into(), BranchId::Nu8, "", 0)
        })
        .await;
        let selected = resolve_send_network(&zebra.url, network, |_| false)
            .await
            .unwrap();
        assert_eq!(selected.payment.branch(), resolved.payment.branch());
        let target = fresh_payment_target(&mut zebra.client, network)
            .await
            .unwrap();
        assert_eq!(target.branch(), selected.payment.branch());
        check_broadcast_branch(&mut zebra.client, network, &raw)
            .await
            .unwrap();

        // Pre-activation announcement via upgradeName + upgradeHeight.
        let pending = parse_observation(
            network,
            &eligible,
            &info(u64::from(nu8 - 100), BranchId::Nu7, "NU8", u64::from(nu8)),
        )
        .unwrap();
        let pending_net = apply_claim(network, pending.claim).unwrap();
        assert_eq!(
            pending_net.activation_height(NetworkUpgrade::Nu8),
            Some(BlockHeight::from_u32(nu8))
        );
        assert_eq!(
            BranchId::for_height(&pending_net, BlockHeight::from_u32(nu8 - 1)),
            BranchId::Nu7
        );
        assert_eq!(
            BranchId::for_height(&pending_net, BlockHeight::from_u32(nu8)),
            BranchId::Nu8
        );

        // Cold-boot after activation via consensusBranchId 42e13092 with empty upgradeName.
        let active = parse_observation(
            network,
            &eligible,
            &info(u64::from(nu8 + 5), BranchId::Nu8, "", 0),
        )
        .unwrap();
        let active_net = apply_claim(network, active.claim).unwrap();
        assert_eq!(
            BranchId::for_height(&active_net, BlockHeight::from_u32(nu8 + 5)),
            BranchId::Nu8
        );

        // Global WalletNetwork remains unmutated.
        assert_eq!(network.activation_height(NetworkUpgrade::Nu8), None);
    }
}
