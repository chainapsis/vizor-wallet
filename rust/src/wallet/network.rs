#[cfg(test)]
use std::cell::Cell;
#[cfg(not(test))]
use std::sync::atomic::{AtomicU32, Ordering};
use zcash_protocol::consensus::{
    BlockHeight, BranchId, Network, NetworkType, NetworkUpgrade, Parameters,
};

/// Compiled-in unscheduled network upgrades eligible for stateless send-time
/// activation from `GetLightdInfo`.
pub(crate) const RPC_UPGRADE_ALLOWLIST: &[NetworkUpgrade] = &[NetworkUpgrade::Nu8];

/// Testnet NU8 activation height, matching Zakura's Testnet parameters.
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
            Self::Test => match nu {
                NetworkUpgrade::Nu8 => Some(BlockHeight::from_u32(TESTNET_NU8_ACTIVATION_HEIGHT)),
                _ => Network::TestNetwork.activation_height(nu),
            },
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
                NetworkUpgrade::Nu8 => None,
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
}
