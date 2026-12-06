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

#[cfg(feature = "bonsai-regtest")]
fn with_bonsai_activation<T>(
    read: impl FnOnce(&std::sync::OnceLock<(BlockHeight, BlockHeight)>) -> T,
) -> T {
    #[cfg(not(test))]
    {
        static ACTIVATION: std::sync::OnceLock<(BlockHeight, BlockHeight)> =
            std::sync::OnceLock::new();
        read(&ACTIVATION)
    }
    #[cfg(test)]
    {
        thread_local! { static ACTIVATION: std::sync::OnceLock<(BlockHeight, BlockHeight)> = const { std::sync::OnceLock::new() }; }
        ACTIVATION.with(read)
    }
}

#[cfg(feature = "bonsai-regtest")]
pub(crate) fn configure_bonsai(nu8: u32, pq: u32) -> Result<(), String> {
    let nu7 = regtest_nu7_activation_height().ok_or("Configure Regtest NU7 first")?;
    if nu8 < u32::from(nu7) || pq != nu8 {
        return Err("Regtest PQ transparent activation must match NU8 at or after NU7".into());
    }
    let activation = (nu8.into(), pq.into());
    if with_bonsai_activation(|state| *state.get_or_init(|| activation)) != activation {
        return Err("Regtest activation already configured for another chain".into());
    }
    Ok(())
}

#[cfg(feature = "bonsai-regtest")]
pub(crate) fn bonsai_activation() -> Option<BlockHeight> {
    with_bonsai_activation(|state| state.get().map(|(_, pq)| *pq))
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
            Self::Test => Network::TestNetwork.activation_height(nu),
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
                    if bonsai_activation().is_some() {
                        return Some(regtest_nu6_3_activation_height());
                    }
                    Some(BlockHeight::from_u32(1))
                }
                NetworkUpgrade::Nu6_3 => Some(regtest_nu6_3_activation_height()),
                NetworkUpgrade::Nu7 => regtest_nu7_activation_height(),
                #[cfg(feature = "bonsai-regtest")]
                NetworkUpgrade::Nu8 => {
                    with_bonsai_activation(|state| state.get().map(|(height, _)| *height))
                }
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
}
