#[cfg(test)]
use std::cell::Cell;
#[cfg(not(test))]
use std::sync::atomic::{AtomicU32, Ordering};
use zcash_protocol::consensus::{BlockHeight, Network, NetworkType, NetworkUpgrade, Parameters};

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

/// Activates Bonsai on official Testnet using Common's NU8 schedule unless a private
/// fork supplies an explicit height override. Startup calls this before opening a DB.
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn configure_testnet_bonsai(height: Option<u32>) -> Result<(), String> {
    let height = height
        .map(BlockHeight::from_u32)
        .or_else(|| Network::TestNetwork.activation_height(NetworkUpgrade::Nu8))
        .ok_or("The SDK does not define a Testnet NU8 activation height")?;
    if Network::TestNetwork
        .activation_height(NetworkUpgrade::Nu7)
        .is_none_or(|nu7| height <= nu7)
    {
        return Err("Testnet Bonsai must activate after NU7".into());
    }
    set_bonsai_activation(BonsaiActivation {
        network: WalletNetwork::Test,
        nu8: height,
        pq: height,
    })
}

/// The height from which `network` accepts Bonsai payments, or `None` when this process
/// did not configure Bonsai for that network.
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn bonsai_activation(network: WalletNetwork) -> Option<BlockHeight> {
    configured_bonsai(network).map(|a| a.pq)
}

/// The network Bonsai was configured for, or Regtest when it was not configured. Bonsai
/// entry points check [`bonsai_activation`] before relying on it.
#[cfg(feature = "bonsai-regtest")]
pub(crate) fn bonsai_network() -> WalletNetwork {
    with_bonsai_activation(|state| state.get().map(|a| a.network)).unwrap_or(WalletNetwork::Regtest)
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
            Self::Test => {
                #[cfg(feature = "bonsai-regtest")]
                if nu == NetworkUpgrade::Nu8 {
                    if let Some(activation) = configured_bonsai(*self) {
                        return Some(activation.nu8);
                    }
                }
                Network::TestNetwork.activation_height(nu)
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
            },
        }
    }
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
    }

    #[cfg(feature = "bonsai-regtest")]
    #[test]
    fn testnet_bonsai_uses_sdk_schedule_by_default() {
        let sdk_height = Network::TestNetwork.activation_height(NetworkUpgrade::Nu8);
        assert!(sdk_height.is_some());
        assert_eq!(bonsai_activation(WalletNetwork::Test), None);

        configure_testnet_bonsai(None).unwrap();
        assert_eq!(bonsai_activation(WalletNetwork::Test), sdk_height);
        assert_eq!(
            WalletNetwork::Test.activation_height(NetworkUpgrade::Nu8),
            sdk_height
        );
        assert_eq!(bonsai_network(), WalletNetwork::Test);
        assert_eq!(bonsai_activation(WalletNetwork::Main), None);
        assert_eq!(bonsai_activation(WalletNetwork::Regtest), None);
        assert_eq!(
            WalletNetwork::Main.activation_height(NetworkUpgrade::Nu8),
            None
        );
        assert_eq!(
            WalletNetwork::Regtest.activation_height(NetworkUpgrade::Nu8),
            None
        );
        configure_testnet_bonsai(None).unwrap();
        configure_testnet_bonsai(sdk_height.map(u32::from)).unwrap();
        assert!(configure_testnet_bonsai(sdk_height.map(|h| u32::from(h) + 1)).is_err());
    }

    #[cfg(feature = "bonsai-regtest")]
    #[test]
    fn testnet_bonsai_preserves_private_fork_override() {
        let network = WalletNetwork::Test;
        assert_eq!(
            network.activation_height(NetworkUpgrade::Nu8),
            Network::TestNetwork.activation_height(NetworkUpgrade::Nu8)
        );
        assert_eq!(bonsai_activation(network), None);

        assert!(configure_testnet_bonsai(Some(4_465_026)).is_err());
        assert!(configure_testnet_bonsai(Some(0)).is_err());
        configure_testnet_bonsai(Some(4_708_038)).unwrap();
        let fork = Some(BlockHeight::from_u32(4_708_038));
        assert_eq!(network.activation_height(NetworkUpgrade::Nu8), fork);
        assert_eq!(bonsai_activation(network), fork);
        assert_eq!(bonsai_network(), network);
        assert_eq!(bonsai_activation(WalletNetwork::Regtest), None);
        assert_eq!(
            WalletNetwork::Main.activation_height(NetworkUpgrade::Nu8),
            None
        );

        configure_testnet_bonsai(Some(4_708_038)).unwrap();
        assert!(configure_testnet_bonsai(Some(4_708_039)).is_err());
        assert!(configure_testnet_bonsai(None).is_err());
        assert_eq!(network.activation_height(NetworkUpgrade::Nu8), fork);
    }
}
