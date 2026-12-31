use std::cell::Cell;
#[cfg(not(test))]
use std::sync::atomic::{AtomicU32, Ordering};
use zcash_protocol::consensus::{
    BlockHeight, BranchId, Network, NetworkType, NetworkUpgrade, Parameters,
};

/// Compiled-in unscheduled network upgrades eligible for stateless send-time
/// activation from `GetLightdInfo`.
pub(crate) const RPC_UPGRADE_ALLOWLIST: &[NetworkUpgrade] = &[NetworkUpgrade::Nu8];

const TESTNET_NU8_ACTIVATION_HEIGHT: u32 = 4_726_000;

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

#[cfg(test)]
thread_local! {
    // Short synthetic Testnet chains can serve the full Ironwood recovery range.
    pub(crate) static TESTNET_IRONWOOD_START: Cell<Option<BlockHeight>> = const { Cell::new(None) };
    static REGTEST_NU6_3_ACTIVATION_HEIGHT: Cell<u32> =
        const { Cell::new(DEFAULT_REGTEST_NU6_3_ACTIVATION_HEIGHT) };
    static REGTEST_NU7_ACTIVATION_HEIGHT: Cell<u32> =
        const { Cell::new(DEFAULT_REGTEST_NU7_ACTIVATION_HEIGHT) };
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

/// Activates NU7 on regtest. It can activate in the same block as NU6.3.
pub fn configure_regtest_nu7_activation_height(height: u32) -> Result<(), String> {
    if height < u32::from(regtest_nu6_3_activation_height()) {
        return Err("Regtest NU7 activation height precedes NU6.3".to_string());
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

/// The NU9 height of a private fork of public Testnet, or 0 on every other chain.
#[cfg(not(test))]
static TESTNET_NU9_ACTIVATION_HEIGHT: AtomicU32 = AtomicU32::new(0);
#[cfg(test)]
thread_local! { static TESTNET_NU9_ACTIVATION_HEIGHT: Cell<u32> = const { Cell::new(0) }; }

/// Activates NU9 at `height` on a private fork of public Testnet. Call once at startup.
/// Public Testnet has no NU9 height, so a process that never calls this keeps its schedule.
pub(crate) fn configure_testnet_nu9_activation_height(height: u32) -> Result<(), String> {
    if height <= TESTNET_NU8_ACTIVATION_HEIGHT {
        return Err("Testnet NU9 must activate after NU8".to_string());
    }
    #[cfg(not(test))]
    TESTNET_NU9_ACTIVATION_HEIGHT.store(height, Ordering::SeqCst);
    #[cfg(test)]
    TESTNET_NU9_ACTIVATION_HEIGHT.set(height);
    Ok(())
}

/// The height given to [`configure_testnet_nu9_activation_height`].
pub(crate) fn testnet_nu9_activation_height() -> Option<BlockHeight> {
    #[cfg(not(test))]
    let height = TESTNET_NU9_ACTIVATION_HEIGHT.load(Ordering::SeqCst);
    #[cfg(test)]
    let height = TESTNET_NU9_ACTIVATION_HEIGHT.get();
    (height != 0).then(|| BlockHeight::from_u32(height))
}

#[cfg(not(test))]
static REGTEST_NU9_ACTIVATION_HEIGHT: std::sync::OnceLock<u32> = std::sync::OnceLock::new();

pub(crate) fn configure_regtest_nu9_activation_height(height: u32) -> Result<(), String> {
    let nu8 = WalletNetwork::Regtest
        .activation_height(NetworkUpgrade::Nu8)
        .ok_or("Configure Regtest NU8 before NU9")?;
    if height <= u32::from(nu8) {
        return Err("Regtest NU9 must activate after NU8".into());
    }
    #[cfg(not(test))]
    let configured = *REGTEST_NU9_ACTIVATION_HEIGHT.get_or_init(|| height);
    #[cfg(test)]
    let configured = REGTEST_NU9_ACTIVATION_HEIGHT.get().unwrap_or(height);
    if configured != height {
        return Err("Regtest NU9 height already configured".into());
    }
    #[cfg(test)]
    REGTEST_NU9_ACTIVATION_HEIGHT.set(Some(height));
    Ok(())
}

#[cfg(test)]
thread_local! {
    pub(crate) static REGTEST_NU9_ACTIVATION_HEIGHT: Cell<Option<u32>> = const { Cell::new(None) };
}

/// The one Bonsai chain this process serves. Bonsai code reads its network from here; see
/// [`bonsai_network`].
#[cfg(feature = "bonsai-regtest")]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct BonsaiActivation {
    network: WalletNetwork,
    /// Common's `NetworkUpgrade::Nu8`, which the Regtest defines call NU7.1.
    nu8: BlockHeight,
    /// The first height at which PQ transparent inputs and outputs are valid.
    pq: BlockHeight,
}

#[cfg(feature = "bonsai-regtest")]
fn with_bonsai_activation<T>(read: impl FnOnce(&std::sync::OnceLock<BonsaiActivation>) -> T) -> T {
    #[cfg(not(test))]
    {
        static ACTIVATION: std::sync::OnceLock<BonsaiActivation> = std::sync::OnceLock::new();
        read(&ACTIVATION)
    }
    #[cfg(test)]
    {
        thread_local! { static ACTIVATION: std::sync::OnceLock<BonsaiActivation> = const { std::sync::OnceLock::new() }; }
        ACTIVATION.with(read)
    }
}

/// Records the process's Bonsai chain once. Repeating the same schedule succeeds; any other
/// schedule, including one for another network, is refused.
#[cfg(feature = "bonsai-regtest")]
fn set_bonsai_activation(activation: BonsaiActivation) -> Result<(), String> {
    if with_bonsai_activation(|state| *state.get_or_init(|| activation)) != activation {
        return Err("Bonsai activation already configured for another chain".into());
    }
    Ok(())
}

#[cfg(feature = "bonsai-regtest")]
fn configured_bonsai(network: WalletNetwork) -> Option<BonsaiActivation> {
    with_bonsai_activation(|state| state.get().copied()).filter(|a| a.network == network)
}

#[cfg(feature = "bonsai-regtest")]
pub(crate) fn configure_bonsai(nu7_1: u32, pq: u32) -> Result<(), String> {
    let nu7 = regtest_nu7_activation_height().ok_or("Configure Regtest NU7 first")?;
    if nu7_1 < u32::from(nu7) || pq < nu7_1 {
        return Err("Regtest NU7.1 must activate between NU7 and Bonsai".into());
    }
    set_bonsai_activation(BonsaiActivation {
        network: WalletNetwork::Regtest,
        nu8: nu7_1.into(),
        pq: pq.into(),
    })
}

/// Activates NU8 and Bonsai payments together at `height` on a private fork of public
/// Testnet, in place of Common's Testnet NU8 height. A process that never calls this keeps
/// Common's Testnet schedule and offers no Bonsai payments.
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn configure_testnet_bonsai(height: u32) -> Result<(), String> {
    if Network::TestNetwork
        .activation_height(NetworkUpgrade::Nu7)
        .is_none_or(|nu7| height <= u32::from(nu7))
    {
        return Err("Testnet Bonsai must activate after NU7".into());
    }
    set_bonsai_activation(BonsaiActivation {
        network: WalletNetwork::Test,
        nu8: height.into(),
        pq: height.into(),
    })
}

/// The height from which `network` accepts Bonsai payments, or `None` when this process
/// did not configure Bonsai for that network.
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn bonsai_activation(network: WalletNetwork) -> Option<BlockHeight> {
    configured_bonsai(network)
        .map(|a| a.pq)
        .or_else(|| network.activation_height(NetworkUpgrade::Nu8))
}

#[cfg(feature = "bonsai-regtest")]
thread_local! { static PQ_ACTIVE_NETWORK: Cell<Option<WalletNetwork>> = const { Cell::new(None) }; }
#[cfg(feature = "bonsai-regtest")]
tokio::task_local! { static PQ_TASK_NETWORK: WalletNetwork; }

/// A synchronous native entry point's context. Never hold across an await.
#[cfg(feature = "bonsai-regtest")]
pub(crate) struct PqNetworkScope(
    Option<WalletNetwork>,
    std::marker::PhantomData<std::rc::Rc<()>>,
);
#[cfg(feature = "bonsai-regtest")]
impl Drop for PqNetworkScope {
    fn drop(&mut self) {
        PQ_ACTIVE_NETWORK.with(|slot| slot.set(self.0));
    }
}
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn enter_pq_network(network: WalletNetwork) -> PqNetworkScope {
    PqNetworkScope(
        PQ_ACTIVE_NETWORK.with(|slot| slot.replace(Some(network))),
        std::marker::PhantomData,
    )
}
#[cfg(feature = "bonsai-regtest")]
pub(crate) async fn in_pq_network<F: std::future::Future>(
    network: WalletNetwork,
    work: F,
) -> F::Output {
    PQ_TASK_NETWORK.scope(network, work).await
}
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn bonsai_network() -> WalletNetwork {
    PQ_TASK_NETWORK
        .try_with(|network| *network)
        .ok()
        .or_else(|| PQ_ACTIVE_NETWORK.with(Cell::get))
        .or_else(|| with_bonsai_activation(|state| state.get().map(|a| a.network)))
        .unwrap_or(WalletNetwork::Regtest)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum WalletNetwork {
    Main,
    Test,
    Regtest,
}

impl WalletNetwork {
    pub(crate) fn hybrid_domain(
        self,
    ) -> Option<zcash_client_backend::pq_shielded::hybrid_ironwood::Network> {
        use zcash_client_backend::pq_shielded::hybrid_ironwood::Network;
        self.activation_height(NetworkUpgrade::Nu9)?;
        match self {
            Self::Main => None,
            Self::Test => Some(Network::TESTNET),
            // Zakura Regtest genesis in block header byte order.
            Self::Regtest => Some(Network::regtest([
                0x27, 0xe3, 0x01, 0x34, 0xd6, 0x20, 0xe9, 0xfe, 0x61, 0xf7, 0x19, 0x93, 0x83, 0x20,
                0xba, 0xb6, 0x3e, 0x7e, 0x72, 0xc9, 0x1b, 0x5e, 0x23, 0x02, 0x56, 0x76, 0xf9, 0x0e,
                0xd8, 0x11, 0x9f, 0x02,
            ])),
        }
    }

    pub fn from_str(network: &str) -> Option<Self> {
        match network {
            "main" => Some(Self::Main),
            "test" => Some(Self::Test),
            "regtest" => Some(Self::Regtest),
            _ => None,
        }
    }

    /// Whether this network has private lookup servers. Public Testnet and Regtest have none.
    pub(crate) fn has_private_lookups(self) -> bool {
        match self {
            Self::Main => true,
            Self::Test => testnet_nu9_activation_height().is_some(),
            Self::Regtest => false,
        }
    }
}

/// The network and genesis hash, in internal byte order, that private lookup servers must commit
/// to: Testnet's for a build that follows the NU9 devnet, a fork of it, and mainnet's for every
/// other build.
pub(crate) fn private_lookup_chain() -> (NetworkType, [u8; 32]) {
    let (network, display) = match testnet_nu9_activation_height() {
        Some(_) => (
            NetworkType::Test,
            "05a60a92d99d85997cce3b87616c089f6124d7342af37106edc76126334a2c38",
        ),
        None => (
            NetworkType::Main,
            "00040fe8ec8471911baa1db1266ea15dd06b4a8a5c453883c000b031973dce08",
        ),
    };
    let mut hash = [0; 32];
    hex::decode_to_slice(display, &mut hash).expect("fixed genesis hash");
    hash.reverse();
    (network, hash)
}

/// Converts a duration measured in 75-second reference blocks to whole blocks
/// at the target spacing in effect at the supplied height.
pub(crate) fn blocks_at_spacing(
    network: WalletNetwork,
    height: BlockHeight,
    reference_blocks: u32,
) -> u32 {
    let seconds =
        zcash_protocol::zip318::BlockSpacing::for_network(&network).target_spacing_seconds(height);
    let duration =
        u64::from(reference_blocks) * u64::from(zcash_protocol::consensus::SECONDS_PER_BLOCK);
    u32::try_from(duration.div_ceil(u64::from(seconds))).unwrap_or(u32::MAX)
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
        match self {
            Self::Main => Network::MainNetwork.activation_height(nu),
            // Testnet's NU8 height is final. Building it in keeps paths that
            // use compiled-in heights (Ironwood migrations, the iOS background
            // outbox) on the NU8 branch after activation.
            Self::Test => {
                #[cfg(test)]
                if let Some(height) = TESTNET_IRONWOOD_START.get() {
                    // Compact recovery scans from each pool's first block.
                    // The synthetic chain starts one block before Ironwood.
                    use NetworkUpgrade::*;
                    match nu {
                        Nu5 | Nu6 | Nu6_1 | Nu6_2 => return Some(height - 1),
                        Nu6_3 | Nu7 | Nu8 => return Some(height),
                        _ => {}
                    }
                }
                #[cfg(feature = "bonsai-regtest")]
                if nu == NetworkUpgrade::Nu8 {
                    if let Some(activation) = configured_bonsai(*self) {
                        return Some(activation.nu8);
                    }
                }
                match nu {
                    NetworkUpgrade::Nu8 => {
                        Some(BlockHeight::from_u32(TESTNET_NU8_ACTIVATION_HEIGHT))
                    }
                    NetworkUpgrade::Nu9 => testnet_nu9_activation_height(),
                    _ => Network::TestNetwork.activation_height(nu),
                }
            }
            Self::Regtest => match nu {
                NetworkUpgrade::Overwinter
                | NetworkUpgrade::Sapling
                | NetworkUpgrade::Blossom
                | NetworkUpgrade::Heartwood
                | NetworkUpgrade::Canopy
                | NetworkUpgrade::Nu5 => Some(BlockHeight::from_u32(1)),
                NetworkUpgrade::Nu6 | NetworkUpgrade::Nu6_1 | NetworkUpgrade::Nu6_2 => {
                    // The Bonsai demo chain activates NU6 through NU6.3 together.
                    #[cfg(feature = "bonsai-regtest")]
                    if bonsai_activation(*self).is_some() {
                        return Some(regtest_nu6_3_activation_height());
                    }
                    Some(BlockHeight::from_u32(1))
                }
                NetworkUpgrade::Nu6_3 => Some(regtest_nu6_3_activation_height()),
                NetworkUpgrade::Nu7 => regtest_nu7_activation_height(),
                #[cfg(feature = "bonsai-regtest")]
                NetworkUpgrade::Nu8 => configured_bonsai(*self).map(|a| a.nu8),
                #[cfg(not(feature = "bonsai-regtest"))]
                NetworkUpgrade::Nu8 => None,
                #[cfg(test)]
                NetworkUpgrade::Nu9 => REGTEST_NU9_ACTIVATION_HEIGHT.get().map(Into::into),
                #[cfg(not(test))]
                NetworkUpgrade::Nu9 => REGTEST_NU9_ACTIVATION_HEIGHT.get().copied().map(Into::into),
            },
        }
    }
}

/// Stack-scoped [`Parameters`] for a single send or broadcast check.
///
/// Overrides at most one allowlisted unscheduled upgrade without mutating
/// global [`WalletNetwork`] state.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct RuntimeNetwork {
    base: WalletNetwork,
    upgrade_override: Option<(NetworkUpgrade, BlockHeight)>,
}

impl RuntimeNetwork {
    pub(crate) fn from_base(base: WalletNetwork) -> Self {
        Self {
            base,
            upgrade_override: None,
        }
    }

    pub(crate) fn with_upgrade_activation(
        base: WalletNetwork,
        upgrade: NetworkUpgrade,
        activation_height: BlockHeight,
    ) -> Self {
        Self {
            base,
            upgrade_override: Some((upgrade, activation_height)),
        }
    }
}

impl Parameters for RuntimeNetwork {
    fn network_type(&self) -> NetworkType {
        self.base.network_type()
    }

    fn activation_height(&self, nu: NetworkUpgrade) -> Option<BlockHeight> {
        if let Some((overridden, height)) = self.upgrade_override {
            if overridden == nu {
                return Some(height);
            }
        }
        self.base.activation_height(nu)
    }
}

fn preceding_upgrade(nu: NetworkUpgrade) -> Option<NetworkUpgrade> {
    match nu {
        NetworkUpgrade::Overwinter => None,
        NetworkUpgrade::Sapling => Some(NetworkUpgrade::Overwinter),
        NetworkUpgrade::Blossom => Some(NetworkUpgrade::Sapling),
        NetworkUpgrade::Heartwood => Some(NetworkUpgrade::Blossom),
        NetworkUpgrade::Canopy => Some(NetworkUpgrade::Heartwood),
        NetworkUpgrade::Nu5 => Some(NetworkUpgrade::Canopy),
        NetworkUpgrade::Nu6 => Some(NetworkUpgrade::Nu5),
        NetworkUpgrade::Nu6_1 => Some(NetworkUpgrade::Nu6),
        NetworkUpgrade::Nu6_2 => Some(NetworkUpgrade::Nu6_1),
        NetworkUpgrade::Nu6_3 => Some(NetworkUpgrade::Nu6_2),
        NetworkUpgrade::Nu7 => Some(NetworkUpgrade::Nu6_3),
        NetworkUpgrade::Nu8 => Some(NetworkUpgrade::Nu7),
        NetworkUpgrade::Nu9 => Some(NetworkUpgrade::Nu8),
    }
}

/// Whether consensus branch `earlier` strictly precedes `later`.
pub(crate) fn branch_precedes(earlier: BranchId, later: BranchId) -> bool {
    if earlier == later {
        return false;
    }
    let Some(later_nu) = later.network_upgrade() else {
        return false;
    };
    let Some(earlier_nu) = earlier.network_upgrade() else {
        return true; // Sprout precedes every upgrade.
    };
    let mut cursor = preceding_upgrade(later_nu);
    while let Some(nu) = cursor {
        if nu == earlier_nu {
            return true;
        }
        cursor = preceding_upgrade(nu);
    }
    false
}

/// Highest statically-known activation height on `network` strictly preceding
/// `upgrade` (excluding regtest's `u32::MAX` inactive sentinel).
pub(crate) fn highest_known_activation_before(
    network: WalletNetwork,
    upgrade: NetworkUpgrade,
) -> Option<u32> {
    let mut best = None;
    let mut cursor = preceding_upgrade(upgrade);
    while let Some(nu) = cursor {
        if let Some(height) = network.activation_height(nu).map(u32::from) {
            if height != u32::MAX {
                best = Some(best.map_or(height, |prev: u32| prev.max(height)));
            }
        }
        cursor = preceding_upgrade(nu);
    }
    best
}

#[cfg(test)]
mod regtest_tests {
    use super::*;

    #[test]
    fn regtest_nu7_activates_at_or_after_nu6_3() {
        let network = WalletNetwork::Regtest;
        assert_eq!(network.activation_height(NetworkUpgrade::Nu7), None);

        configure_regtest_nu6_3_activation_height(400).unwrap();
        assert!(configure_regtest_nu7_activation_height(399).is_err());
        configure_regtest_nu7_activation_height(400).unwrap();
        assert_eq!(
            network.activation_height(NetworkUpgrade::Nu7),
            Some(BlockHeight::from_u32(400))
        );
        configure_regtest_nu7_activation_height(1200).unwrap();
        assert_eq!(
            network.activation_height(NetworkUpgrade::Nu7),
            Some(BlockHeight::from_u32(1200))
        );
        assert_eq!(network.activation_height(NetworkUpgrade::Nu8), None);
    }

    #[test]
    fn nu8_follows_nu7_and_is_allowlisted() {
        assert_eq!(RPC_UPGRADE_ALLOWLIST, &[NetworkUpgrade::Nu8]);
        assert!(branch_precedes(BranchId::Nu7, BranchId::Nu8));
        assert!(!branch_precedes(BranchId::Nu8, BranchId::Nu7));
        assert_eq!(
            highest_known_activation_before(WalletNetwork::Main, NetworkUpgrade::Nu8),
            WalletNetwork::Main
                .activation_height(NetworkUpgrade::Nu7)
                .map(u32::from)
        );
    }

    #[test]
    fn testnet_has_nu9_only_when_configured() {
        let network = WalletNetwork::Test;
        assert!(!network.has_private_lookups());
        assert_eq!(private_lookup_chain().0, NetworkType::Main);
        assert_eq!(network.activation_height(NetworkUpgrade::Nu9), None);
        assert!(configure_testnet_nu9_activation_height(TESTNET_NU8_ACTIVATION_HEIGHT).is_err());

        configure_testnet_nu9_activation_height(4_795_153).unwrap();
        assert!(network.has_private_lookups());
        assert_eq!(private_lookup_chain().0, NetworkType::Test);
        let before = BranchId::for_height(&network, 4_795_152.into());
        assert_eq!(before, BranchId::Nu8);
        assert_eq!(
            BranchId::for_height(&network, 4_795_153.into()),
            BranchId::Nu9
        );
        for other in [WalletNetwork::Main, WalletNetwork::Regtest] {
            assert_eq!(other.activation_height(NetworkUpgrade::Nu9), None);
        }
    }

    #[cfg(feature = "bonsai-regtest")]
    #[tokio::test(flavor = "multi_thread")]
    async fn pq_context_is_isolated_between_tasks_and_restores_sync_scope() {
        let _outer = enter_pq_network(WalletNetwork::Regtest);
        {
            let _inner = enter_pq_network(WalletNetwork::Test);
            assert_eq!(bonsai_network(), WalletNetwork::Test);
        }
        assert_eq!(bonsai_network(), WalletNetwork::Regtest);
        let tasks = [WalletNetwork::Test, WalletNetwork::Main].map(|network| {
            tokio::spawn(in_pq_network(network, async move {
                tokio::task::yield_now().await;
                assert_eq!(bonsai_network(), network);
                tokio::task::yield_now().await;
                assert_eq!(bonsai_network(), network);
            }))
        });
        for task in tasks {
            task.await.unwrap();
        }
        assert_eq!(bonsai_network(), WalletNetwork::Regtest);
    }

    #[cfg(feature = "bonsai-regtest")]
    #[test]
    fn official_testnet_uses_nu8_schedule_and_fork_can_override_it() {
        let network = WalletNetwork::Test;
        assert_eq!(
            network.activation_height(NetworkUpgrade::Nu8),
            Some(BlockHeight::from_u32(4_726_000))
        );
        assert_eq!(bonsai_activation(network), Some(4_726_000.into()));

        assert!(configure_testnet_bonsai(4_465_026).is_err());
        configure_testnet_bonsai(4_708_038).unwrap();
        let fork = Some(BlockHeight::from_u32(4_708_038));
        assert_eq!(network.activation_height(NetworkUpgrade::Nu8), fork);
        assert_eq!(bonsai_activation(network), fork);
        assert_eq!(bonsai_network(), network);
        assert_eq!(bonsai_activation(WalletNetwork::Regtest), None);
        assert_eq!(
            WalletNetwork::Main.activation_height(NetworkUpgrade::Nu8),
            Some(3_685_000.into())
        );

        configure_testnet_bonsai(4_708_038).unwrap();
        assert!(configure_testnet_bonsai(4_708_039).is_err());
        assert_eq!(network.activation_height(NetworkUpgrade::Nu8), fork);
    }
}
