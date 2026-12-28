//! Closed signing eras. Admission selects one era; validated policies are exact.

use zcash_protocol::consensus::{BranchId, NetworkUpgrade, Parameters as _};

use crate::{Error, NetworkId, bounded, network_params};

/// The node's maximum transaction expiry height.
const MAX_EXPIRY_HEIGHT: u32 = 499_999_999;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SupportedConsensusBranch {
    Nu6_3,
    Nu7,
    Nu8,
}

impl SupportedConsensusBranch {
    pub const fn latest() -> Self {
        Self::Nu7
    }

    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Nu6_3 => "NU6.3",
            Self::Nu7 => "NU7",
            Self::Nu8 => "NU8",
        }
    }

    pub fn from_pczt(bytes: &[u8], max_bytes: usize) -> Result<Self, Error> {
        // Never let branch discovery bypass the allocation-bounded parser.
        bounded::inspect_purpose(bytes, max_bytes)?;
        if crate::spend::v7::is_v3(bytes) {
            let crate::spend::v7::SupportedBranchId(branch) =
                crate::spend::v7::preflight_any_network(bytes, max_bytes)?;
            return Self::try_from(branch);
        }
        let pczt = pczt::Pczt::parse(bytes).map_err(|e| Error::Parse(format!("{e:?}")))?;
        Self::try_from(*pczt.global().consensus_branch_id())
    }

    pub fn validate_expiry(self, network: NetworkId, expiry: u32) -> Result<(), Error> {
        if self == Self::Nu7 && expiry != 0 {
            let activation = network_params(network)
                .activation_height(NetworkUpgrade::Nu7)
                .ok_or(Error::UnsupportedConsensusBranch)?;
            if expiry < u32::from(activation) {
                return Err(Error::ConsensusBranchExpiry);
            }
        }
        if self == Self::Nu8 {
            // Zero (no expiry) and anything above the node's maximum are refused as
            // out of range. An expiry below NU8 activation expires before NU8 starts.
            if expiry == 0 || expiry > MAX_EXPIRY_HEIGHT {
                return Err(Error::ExpiryOutOfRange);
            }
            let params = network_params(network);
            let floor = params
                .activation_height(NetworkUpgrade::Nu8)
                .ok_or(Error::UnsupportedConsensusBranch)?;
            if expiry < u32::from(floor) {
                return Err(Error::ConsensusBranchExpiry);
            }
        }
        Ok(())
    }
}

impl TryFrom<u32> for SupportedConsensusBranch {
    type Error = Error;

    fn try_from(raw: u32) -> Result<Self, Self::Error> {
        match BranchId::try_from(raw) {
            Ok(BranchId::Nu6_3) => Ok(Self::Nu6_3),
            Ok(BranchId::Nu7) => Ok(Self::Nu7),
            Ok(BranchId::Nu8) => Ok(Self::Nu8),
            _ => Err(Error::UnsupportedConsensusBranch),
        }
    }
}

impl From<SupportedConsensusBranch> for BranchId {
    fn from(value: SupportedConsensusBranch) -> Self {
        match value {
            SupportedConsensusBranch::Nu6_3 => Self::Nu6_3,
            SupportedConsensusBranch::Nu7 => Self::Nu7,
            SupportedConsensusBranch::Nu8 => Self::Nu8,
        }
    }
}

impl From<SupportedConsensusBranch> for u32 {
    fn from(value: SupportedConsensusBranch) -> Self {
        u32::from(BranchId::from(value))
    }
}
