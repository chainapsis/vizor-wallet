//! Select the pinned Zakura consensus schedule for the requested network.

use zcash_protocol::consensus::Network;

use crate::NetworkId;

pub fn network_parameters(network: NetworkId) -> Network {
    match network {
        NetworkId::Mainnet => Network::MainNetwork,
        NetworkId::Testnet => Network::TestNetwork,
    }
}
