#[cfg(test)]
use std::cell::{Cell, RefCell};
#[cfg(not(test))]
use std::sync::{
    atomic::{AtomicU32, Ordering},
    Mutex, OnceLock,
};
use std::time::{Duration, Instant};
use zcash_client_backend::proto::service::LightdInfo;
use zcash_protocol::consensus::{
    BlockHeight, BranchId, Network, NetworkType, NetworkUpgrade, Parameters,
};

// Keep ordinary regtest builds Orchard-only unless an Ironwood E2E explicitly
// configures a controlled activation height.
const DEFAULT_REGTEST_NU6_3_ACTIVATION_HEIGHT: u32 = u32::MAX;
#[cfg(not(test))]
static REGTEST_NU6_3_ACTIVATION_HEIGHT: AtomicU32 =
    AtomicU32::new(DEFAULT_REGTEST_NU6_3_ACTIVATION_HEIGHT);

// NU7 stays inactive on regtest unless an NU7 E2E configures its height.
const DEFAULT_REGTEST_NU7_ACTIVATION_HEIGHT: u32 = u32::MAX;
#[cfg(not(test))]
static REGTEST_NU7_ACTIVATION_HEIGHT: AtomicU32 =
    AtomicU32::new(DEFAULT_REGTEST_NU7_ACTIVATION_HEIGHT);

const UNSET_RPC_HEIGHT: u32 = u32::MAX;
const NETWORK_COUNT: usize = 3;
const UPGRADE_COUNT: usize = 11;
const RPC_UPGRADE_CHECK_INTERVAL: Duration = Duration::from_secs(60);

const UPGRADES_IN_ORDER: [NetworkUpgrade; UPGRADE_COUNT] = [
    NetworkUpgrade::Overwinter,
    NetworkUpgrade::Sapling,
    NetworkUpgrade::Blossom,
    NetworkUpgrade::Heartwood,
    NetworkUpgrade::Canopy,
    NetworkUpgrade::Nu5,
    NetworkUpgrade::Nu6,
    NetworkUpgrade::Nu6_1,
    NetworkUpgrade::Nu6_2,
    NetworkUpgrade::Nu6_3,
    NetworkUpgrade::Nu7,
];

/// Compiled-in upgrades whose activation height may be learned from the active
/// server's `GetLightdInfo` reply when the network has no static height.
///
/// Once `zakura-protocol` includes `NetworkUpgrade::Nu8` (branch ID
/// `0x42e13092`, `zakura-core/common#787`) with `activation_height = None` on
/// Mainnet/Testnet, adding `NetworkUpgrade::Nu8` here lets shipped Vizor builds
/// adopt an emergency NU8 activation without waiting on an app store release.
///
/// Security invariants enforced by [`WalletNetwork::observe_lightd_info`]:
/// - Allowlist only: unknown branch IDs and unlisted upgrades are ignored, so
///   a server cannot direct signing to a foreign chain or fork.
/// - Forward only: static heights are immutable, and RPC-learned heights must
///   strictly follow every prior upgrade height and never roll backward on the
///   same or a lagging server.
const ALLOWLISTED_RPC_UPGRADES: &[NetworkUpgrade] = &[
    // NetworkUpgrade::Nu8, // enable once zakura-protocol includes Nu8 (0x42e13092)
];

#[derive(Default)]
struct RpcUpgradeMeta {
    override_endpoint: Option<String>,
    override_observed_tip: u32,
    last_checked: Option<(String, Instant)>,
}

#[cfg(not(test))]
static RPC_ACTIVATION_HEIGHTS: [[AtomicU32; UPGRADE_COUNT]; NETWORK_COUNT] = [
    [const { AtomicU32::new(UNSET_RPC_HEIGHT) }; UPGRADE_COUNT],
    [const { AtomicU32::new(UNSET_RPC_HEIGHT) }; UPGRADE_COUNT],
    [const { AtomicU32::new(UNSET_RPC_HEIGHT) }; UPGRADE_COUNT],
];

#[cfg(not(test))]
static RPC_UPGRADE_META: OnceLock<Mutex<[RpcUpgradeMeta; NETWORK_COUNT]>> = OnceLock::new();

#[cfg(test)]
thread_local! {
    static REGTEST_NU6_3_ACTIVATION_HEIGHT: Cell<u32> =
        const { Cell::new(DEFAULT_REGTEST_NU6_3_ACTIVATION_HEIGHT) };
    static REGTEST_NU7_ACTIVATION_HEIGHT: Cell<u32> =
        const { Cell::new(DEFAULT_REGTEST_NU7_ACTIVATION_HEIGHT) };
    static RPC_ACTIVATION_HEIGHTS: [[Cell<u32>; UPGRADE_COUNT]; NETWORK_COUNT] = const {
        [
            [const { Cell::new(UNSET_RPC_HEIGHT) }; UPGRADE_COUNT],
            [const { Cell::new(UNSET_RPC_HEIGHT) }; UPGRADE_COUNT],
            [const { Cell::new(UNSET_RPC_HEIGHT) }; UPGRADE_COUNT],
        ]
    };
    static RPC_UPGRADE_META: RefCell<[RpcUpgradeMeta; NETWORK_COUNT]> =
        RefCell::new(std::array::from_fn(|_| RpcUpgradeMeta::default()));
}

fn network_slot(network: WalletNetwork) -> usize {
    match network {
        WalletNetwork::Main => 0,
        WalletNetwork::Test => 1,
        WalletNetwork::Regtest => 2,
    }
}

fn upgrade_slot(nu: NetworkUpgrade) -> usize {
    match nu {
        NetworkUpgrade::Overwinter => 0,
        NetworkUpgrade::Sapling => 1,
        NetworkUpgrade::Blossom => 2,
        NetworkUpgrade::Heartwood => 3,
        NetworkUpgrade::Canopy => 4,
        NetworkUpgrade::Nu5 => 5,
        NetworkUpgrade::Nu6 => 6,
        NetworkUpgrade::Nu6_1 => 7,
        NetworkUpgrade::Nu6_2 => 8,
        NetworkUpgrade::Nu6_3 => 9,
        NetworkUpgrade::Nu7 => 10,
    }
}

fn load_rpc_height(network: WalletNetwork, nu: NetworkUpgrade) -> Option<BlockHeight> {
    let n = network_slot(network);
    let u = upgrade_slot(nu);
    #[cfg(not(test))]
    let height = RPC_ACTIVATION_HEIGHTS[n][u].load(Ordering::Acquire);
    #[cfg(test)]
    let height = RPC_ACTIVATION_HEIGHTS.with(|slots| slots[n][u].get());
    (height != UNSET_RPC_HEIGHT).then(|| BlockHeight::from_u32(height))
}

fn store_rpc_height(network: WalletNetwork, nu: NetworkUpgrade, height: u32) {
    let n = network_slot(network);
    let u = upgrade_slot(nu);
    #[cfg(not(test))]
    RPC_ACTIVATION_HEIGHTS[n][u].store(height, Ordering::Release);
    #[cfg(test)]
    RPC_ACTIVATION_HEIGHTS.with(|slots| slots[n][u].set(height));
}

fn clear_rpc_heights(network: WalletNetwork) {
    let n = network_slot(network);
    #[cfg(not(test))]
    for slot in &RPC_ACTIVATION_HEIGHTS[n] {
        slot.store(UNSET_RPC_HEIGHT, Ordering::Release);
    }
    #[cfg(test)]
    RPC_ACTIVATION_HEIGHTS.with(|slots| {
        for slot in &slots[n] {
            slot.set(UNSET_RPC_HEIGHT);
        }
    });
}

fn with_rpc_meta<T>(network: WalletNetwork, f: impl FnOnce(&mut RpcUpgradeMeta) -> T) -> T {
    let n = network_slot(network);
    #[cfg(not(test))]
    {
        let mutex = RPC_UPGRADE_META
            .get_or_init(|| Mutex::new(std::array::from_fn(|_| RpcUpgradeMeta::default())));
        let mut guard = mutex
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        f(&mut guard[n])
    }
    #[cfg(test)]
    {
        RPC_UPGRADE_META.with(|cell| f(&mut cell.borrow_mut()[n]))
    }
}

fn upgrade_name_matches(raw: &str, nu: NetworkUpgrade) -> bool {
    let normalize = |s: &str| s.trim().replace('_', ".");
    let candidate = normalize(raw);
    !candidate.is_empty() && candidate.eq_ignore_ascii_case(&normalize(&nu.to_string()))
}

fn parse_branch_id_hex(raw: &str) -> Result<Option<BranchId>, ()> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(None);
    }
    if trimmed.len() > 8 || !trimmed.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(());
    }
    let value = u32::from_str_radix(trimmed, 16).map_err(|_| ())?;
    BranchId::try_from(value).map(Some).map_err(|_| ())
}

pub fn configure_regtest_nu6_3_activation_height(height: u32) -> Result<(), String> {
    if height < 2 {
        return Err("Regtest NU6.3 activation height must be at least 2".to_string());
    }
    #[cfg(not(test))]
    REGTEST_NU6_3_ACTIVATION_HEIGHT.store(height, Ordering::SeqCst);
    #[cfg(test)]
    REGTEST_NU6_3_ACTIVATION_HEIGHT.set(height);
    Ok(())
}

fn regtest_nu6_3_activation_height() -> BlockHeight {
    #[cfg(not(test))]
    let height = REGTEST_NU6_3_ACTIVATION_HEIGHT.load(Ordering::SeqCst);
    #[cfg(test)]
    let height = REGTEST_NU6_3_ACTIVATION_HEIGHT.get();
    BlockHeight::from_u32(height)
}

/// Activates NU7 on regtest. It must follow NU6.3, which carries Ironwood.
pub fn configure_regtest_nu7_activation_height(height: u32) -> Result<(), String> {
    if height <= u32::from(regtest_nu6_3_activation_height()) {
        return Err("Regtest NU7 activation height must follow NU6.3".to_string());
    }
    #[cfg(not(test))]
    REGTEST_NU7_ACTIVATION_HEIGHT.store(height, Ordering::SeqCst);
    #[cfg(test)]
    REGTEST_NU7_ACTIVATION_HEIGHT.set(height);
    Ok(())
}

fn regtest_nu7_activation_height() -> Option<BlockHeight> {
    #[cfg(not(test))]
    let height = REGTEST_NU7_ACTIVATION_HEIGHT.load(Ordering::SeqCst);
    #[cfg(test)]
    let height = REGTEST_NU7_ACTIVATION_HEIGHT.get();
    (height != DEFAULT_REGTEST_NU7_ACTIVATION_HEIGHT).then(|| BlockHeight::from_u32(height))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum WalletNetwork {
    Main,
    Test,
    Regtest,
}

impl WalletNetwork {
    pub fn from_str(network: &str) -> Option<Self> {
        match network {
            "main" => Some(Self::Main),
            "test" => Some(Self::Test),
            "regtest" => Some(Self::Regtest),
            _ => None,
        }
    }

    pub(crate) fn chain_name(self) -> &'static str {
        match self {
            Self::Main => "main",
            Self::Test => "test",
            Self::Regtest => "regtest",
        }
    }

    fn static_activation_height(self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        match self {
            Self::Main => Network::MainNetwork.activation_height(nu),
            Self::Test => Network::TestNetwork.activation_height(nu),
            Self::Regtest => match nu {
                NetworkUpgrade::Overwinter
                | NetworkUpgrade::Sapling
                | NetworkUpgrade::Blossom
                | NetworkUpgrade::Heartwood
                | NetworkUpgrade::Canopy
                | NetworkUpgrade::Nu5
                | NetworkUpgrade::Nu6
                | NetworkUpgrade::Nu6_1
                | NetworkUpgrade::Nu6_2 => Some(BlockHeight::from_u32(1)),
                NetworkUpgrade::Nu6_3 => Some(regtest_nu6_3_activation_height()),
                NetworkUpgrade::Nu7 => regtest_nu7_activation_height(),
            },
        }
    }

    /// Highest real activation height (< `u32::MAX`) among upgrades strictly
    /// preceding `target`. Any RPC-learned height for `target` must exceed this.
    fn prior_upgrade_floor(self, target: NetworkUpgrade) -> u32 {
        UPGRADES_IN_ORDER
            .iter()
            .copied()
            .take_while(|&nu| nu != target)
            .filter_map(|nu| self.activation_height(nu).map(u32::from))
            .filter(|&h| h < u32::MAX)
            .max()
            .unwrap_or(0)
    }

    /// Whether sync should call `GetLightdInfo` on the active endpoint to check
    /// for an allowlisted unscheduled upgrade.
    pub(crate) fn needs_rpc_upgrade_check(self, endpoint_url: &str) -> bool {
        self.needs_rpc_upgrade_check_with_allowlist(endpoint_url, ALLOWLISTED_RPC_UPGRADES)
    }

    fn needs_rpc_upgrade_check_with_allowlist(
        self,
        endpoint_url: &str,
        allowlist: &[NetworkUpgrade],
    ) -> bool {
        if !allowlist
            .iter()
            .any(|&nu| self.static_activation_height(nu).is_none())
        {
            return false;
        }
        with_rpc_meta(self, |meta| match &meta.last_checked {
            Some((last_url, checked_at))
                if last_url == endpoint_url
                    && checked_at.elapsed() < RPC_UPGRADE_CHECK_INTERVAL =>
            {
                false
            }
            _ => true,
        })
    }

    /// Inspects a `GetLightdInfo` reply from the currently selected endpoint
    /// and applies any allowlisted, forward-only unscheduled upgrade height.
    ///
    /// Never call this from untrusted candidate-selection or settings probes.
    pub(crate) fn observe_lightd_info(self, endpoint_url: &str, info: &LightdInfo) {
        self.observe_lightd_info_with_allowlist(endpoint_url, info, ALLOWLISTED_RPC_UPGRADES);
    }

    fn observe_lightd_info_with_allowlist(
        self,
        endpoint_url: &str,
        info: &LightdInfo,
        allowlist: &[NetworkUpgrade],
    ) {
        if info.chain_name != self.chain_name() {
            return;
        }
        let Ok(tip) = u32::try_from(info.block_height) else {
            return;
        };
        if tip == 0 || tip == UNSET_RPC_HEIGHT {
            return;
        }
        let Ok(active_branch) = parse_branch_id_hex(&info.consensus_branch_id) else {
            // Unknown or malformed branch ID: never adopt and never roll back.
            return;
        };

        with_rpc_meta(self, |meta| {
            meta.last_checked = Some((endpoint_url.to_owned(), Instant::now()));

            // 1. Active allowlisted upgrade reported via consensusBranchId.
            if let Some(nu) = active_branch.and_then(|branch| branch.network_upgrade()) {
                if allowlist.contains(&nu) && self.static_activation_height(nu).is_none() {
                    let floor = self.prior_upgrade_floor(nu);
                    if tip <= floor {
                        return;
                    }
                    // Preserve an earlier pre-announced activation height if it
                    // has already passed; otherwise anchor activation at `tip`.
                    let height = load_rpc_height(self, nu)
                        .map(u32::from)
                        .filter(|&prev| prev > floor && prev <= tip)
                        .unwrap_or(tip);
                    if load_rpc_height(self, nu).map(u32::from) != Some(height) {
                        log::info!(
                            "network({}): activated allowlisted upgrade {} at height {} from {}",
                            self.chain_name(),
                            nu,
                            height,
                            endpoint_url,
                        );
                    }
                    store_rpc_height(self, nu, height);
                    meta.override_endpoint = Some(endpoint_url.to_owned());
                    meta.override_observed_tip = meta.override_observed_tip.max(tip);
                    return;
                }
            }

            // 2. Upcoming allowlisted upgrade reported via upgradeName + upgradeHeight.
            if info.upgrade_height > 0 {
                if let Some(&nu) = allowlist.iter().find(|&&nu| {
                    upgrade_name_matches(&info.upgrade_name, nu)
                        && self.static_activation_height(nu).is_none()
                }) {
                    let Ok(height) = u32::try_from(info.upgrade_height) else {
                        return;
                    };
                    let floor = self.prior_upgrade_floor(nu);
                    if height == UNSET_RPC_HEIGHT || height <= tip || height <= floor {
                        return;
                    }
                    // Never push an already-active upgrade back into the future.
                    if load_rpc_height(self, nu)
                        .map(u32::from)
                        .is_some_and(|prev| prev <= tip)
                    {
                        return;
                    }
                    if load_rpc_height(self, nu).map(u32::from) != Some(height) {
                        log::info!(
                            "network({}): scheduled allowlisted upgrade {} at height {} from {}",
                            self.chain_name(),
                            nu,
                            height,
                            endpoint_url,
                        );
                    }
                    store_rpc_height(self, nu, height);
                    meta.override_endpoint = Some(endpoint_url.to_owned());
                    meta.override_observed_tip = meta.override_observed_tip.max(tip);
                    return;
                }
            }

            // 3. Recover if the user switched away from an endpoint that set an
            // override to a non-lagging endpoint reporting a valid static branch.
            if active_branch.is_some()
                && meta
                    .override_endpoint
                    .as_deref()
                    .is_some_and(|prev| prev != endpoint_url)
                && tip >= meta.override_observed_tip
            {
                clear_rpc_heights(self);
                meta.override_endpoint = None;
                meta.override_observed_tip = 0;
                log::warn!(
                    "network({}): cleared RPC upgrade override after switching to {}",
                    self.chain_name(),
                    endpoint_url,
                );
            }
        });
    }
}

impl Parameters for WalletNetwork {
    fn network_type(&self) -> NetworkType {
        match self {
            Self::Main => NetworkType::Main,
            Self::Test => NetworkType::Test,
            Self::Regtest => NetworkType::Regtest,
        }
    }

    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        self.static_activation_height(nu)
            .or_else(|| load_rpc_height(*self, nu))
    }
}

#[cfg(test)]
mod regtest_tests {
    use super::*;
    use crate::wallet::network_upgrade;

    fn info(
        chain_name: &str,
        block_height: u64,
        consensus_branch_id: &str,
        upgrade_name: &str,
        upgrade_height: u64,
    ) -> LightdInfo {
        LightdInfo {
            chain_name: chain_name.to_string(),
            block_height,
            consensus_branch_id: consensus_branch_id.to_string(),
            upgrade_name: upgrade_name.to_string(),
            upgrade_height,
            ..Default::default()
        }
    }

    #[test]
    fn regtest_nu7_activates_only_when_configured_after_nu6_3() {
        let network = WalletNetwork::Regtest;
        assert_eq!(network.activation_height(NetworkUpgrade::Nu7), None);

        configure_regtest_nu6_3_activation_height(400).unwrap();
        assert!(configure_regtest_nu7_activation_height(400).is_err());
        configure_regtest_nu7_activation_height(1200).unwrap();
        assert_eq!(
            network.activation_height(NetworkUpgrade::Nu7),
            Some(BlockHeight::from_u32(1200))
        );
    }

    #[test]
    fn rpc_upgrade_schedules_and_preserves_height_across_activation() {
        let network = WalletNetwork::Regtest;
        configure_regtest_nu6_3_activation_height(400).unwrap();
        let allow = [NetworkUpgrade::Nu7];

        network.observe_lightd_info_with_allowlist(
            "http://a",
            &info("regtest", 1_100, "37a5165b", "NU7", 1_200),
            &allow,
        );
        assert_eq!(
            BranchId::for_height(&network, BlockHeight::from_u32(1_199)),
            BranchId::Nu6_3
        );
        assert_eq!(
            BranchId::for_height(&network, BlockHeight::from_u32(1_200)),
            BranchId::Nu7
        );
        assert_eq!(
            network_upgrade::hold_heights(&network, 1_195)
                .unwrap()
                .next_activation_height,
            1_200
        );

        // Once active on-chain, preserve the pre-announced 1_200 activation height.
        network.observe_lightd_info_with_allowlist(
            "http://a",
            &info("regtest", 1_205, "77190ad9", "", 0),
            &allow,
        );
        assert_eq!(
            network.activation_height(NetworkUpgrade::Nu7),
            Some(BlockHeight::from_u32(1_200))
        );
    }

    #[test]
    fn rpc_upgrade_activates_after_fact_and_enforces_security_bounds() {
        let network = WalletNetwork::Regtest;
        configure_regtest_nu6_3_activation_height(400).unwrap();
        let allow = [NetworkUpgrade::Nu7];

        // Unknown branch ID, wrong chain, below-floor tip, and unlisted upgrade are ignored.
        for (reply, list) in [
            (info("regtest", 1_500, "deadbeef", "", 0), &allow[..]),
            (info("test", 1_500, "77190ad9", "", 0), &allow[..]),
            (info("regtest", 400, "77190ad9", "", 0), &allow[..]),
            (info("regtest", 1_500, "77190ad9", "", 0), &[][..]),
        ] {
            network.observe_lightd_info_with_allowlist("http://a", &reply, list);
            assert_eq!(network.activation_height(NetworkUpgrade::Nu7), None);
        }

        // Static Mainnet heights are immutable even if listed.
        let static_mainnet_nu7 = WalletNetwork::Main.activation_height(NetworkUpgrade::Nu7);
        WalletNetwork::Main.observe_lightd_info_with_allowlist(
            "https://lwd",
            &info("main", 9_000_000, "77190ad9", "NU7", 9_000_100),
            &allow,
        );
        assert_eq!(
            WalletNetwork::Main.activation_height(NetworkUpgrade::Nu7),
            static_mainnet_nu7
        );

        // Joining after activation anchors Nu7 at observed tip without altering earlier heights.
        network.observe_lightd_info_with_allowlist(
            "http://a",
            &info("regtest", 1_500, "77190ad9", "", 0),
            &allow,
        );
        assert_eq!(
            BranchId::for_height(&network, BlockHeight::from_u32(1_499)),
            BranchId::Nu6_3
        );
        assert_eq!(
            BranchId::for_height(&network, BlockHeight::from_u32(1_501)),
            BranchId::Nu7
        );

        // Same endpoint or lagging alternate endpoint cannot roll back.
        network.observe_lightd_info_with_allowlist(
            "http://a",
            &info("regtest", 1_505, "37a5165b", "", 0),
            &allow,
        );
        network.observe_lightd_info_with_allowlist(
            "http://lagging",
            &info("regtest", 1_490, "37a5165b", "", 0),
            &allow,
        );
        assert_eq!(
            network.activation_height(NetworkUpgrade::Nu7),
            Some(BlockHeight::from_u32(1_500))
        );

        // Switching to a non-lagging honest endpoint on a static branch clears the override.
        network.observe_lightd_info_with_allowlist(
            "http://honest",
            &info("regtest", 1_505, "37a5165b", "", 0),
            &allow,
        );
        assert_eq!(network.activation_height(NetworkUpgrade::Nu7), None);
    }

    #[test]
    fn rpc_upgrade_check_skips_when_unneeded_and_throttles_per_endpoint() {
        assert!(!WalletNetwork::Main.needs_rpc_upgrade_check("https://lwd"));
        assert!(upgrade_name_matches("Nu6_3", NetworkUpgrade::Nu6_3));
        assert!(upgrade_name_matches("NU6.3", NetworkUpgrade::Nu6_3));
        assert!(!upgrade_name_matches("", NetworkUpgrade::Nu7));

        let network = WalletNetwork::Regtest;
        let allow = [NetworkUpgrade::Nu7];
        assert!(network.needs_rpc_upgrade_check_with_allowlist("http://a", &allow));
        network.observe_lightd_info_with_allowlist(
            "http://a",
            &info("regtest", 500, "37a5165b", "", 0),
            &allow,
        );
        assert!(!network.needs_rpc_upgrade_check_with_allowlist("http://a", &allow));
        assert!(network.needs_rpc_upgrade_check_with_allowlist("http://b", &allow));
    }
}
