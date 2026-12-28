//! The NU9 fork uses a separate witness service. It cannot choose the wallet's
//! block or root: update_private checks both against the scan and Ztreamer.
use tonic::transport::Channel;
use zcash_client_backend::{
    data_api::WalletRead,
    proto::recovery::{block::Selector, recovery_client::RecoveryClient, Block},
    recovery::zakura_recovery_tree::{Pool, RecoveryFrontier, TreeState},
};
use zcash_protocol::consensus::{NetworkUpgrade, Parameters};

use super::WalletDatabase;
use crate::wallet::network::WalletNetwork;

const DEVNET: &str = "https://recovery-pir-devnet.valargroup.dev";

/// A different chain needs its own publisher. Never query this fork with
/// notes from public Testnet, Mainnet or an unrelated Regtest.
pub(super) fn origin(network: WalletNetwork) -> Option<&'static str> {
    if network != WalletNetwork::Test
        || network.activation_height(NetworkUpgrade::Nu9) != Some(4_795_153.into())
    {
        return None;
    }
    #[cfg(debug_assertions)]
    if std::env::var("VIZOR_RECOVERY_WITNESS_PIR_URL").as_deref() == Ok("http://127.0.0.1:29874") {
        return Some("http://127.0.0.1:29874");
    }
    Some(DEVNET)
}

/// Sapling withdrawals and Orchard-only switches create Ironwood notes but
/// spend none. They need just the destination root at the scanned tip.
pub(super) async fn output_anchor(
    db: &WalletDatabase,
    channel: Channel,
) -> Result<TreeState, String> {
    let tip = || {
        db.get_max_height_hash()
            .map_err(|e| e.to_string())?
            .ok_or_else(|| "No scanned block".to_string())
    };
    let (height, hash) = tip()?;
    let response = RecoveryClient::new(channel)
        .get_recovery_tree_state(Block {
            selector: Some(Selector::Hash(hash.0.to_vec())),
        })
        .await
        .map_err(|e| format!("Read Ironwood root: {}", e.code()))?
        .into_inner();
    if response.network != "Testnet"
        || response.height != u32::from(height)
        || response.hash != hash.0
        || tip()? != (height, hash)
    {
        return Err("Ironwood root does not match the scanned tip".into());
    }
    let state = response.ironwood.ok_or("Missing Ironwood tree")?;
    let frontier = RecoveryFrontier::from_bytes(Pool::Ironwood, &state.frontier)
        .ok_or("Invalid Ironwood frontier")?;
    let root = frontier.root().ok_or("Empty Ironwood tree")?;
    let size = db
        .block_metadata(height)
        .map_err(|e| e.to_string())?
        .and_then(|block| block.ironwood_tree_size());
    if frontier.notes() != state.notes
        || state.root.as_deref() != Some(root.as_slice())
        || size.is_some_and(|s| u64::from(s) != state.notes)
    {
        return Err("Ironwood tree failed verification".into());
    }
    Ok(TreeState {
        height: height.into(),
        block_hash: hash.0,
        notes: state.notes,
        root,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wallet::network::configure_testnet_nu9_activation_height;

    #[test]
    fn only_the_nu9_fork_uses_its_witness_server() {
        assert_eq!(origin(WalletNetwork::Test), None);
        configure_testnet_nu9_activation_height(4_795_152).unwrap();
        assert_eq!(origin(WalletNetwork::Test), None);
        configure_testnet_nu9_activation_height(4_795_153).unwrap();
        assert!(origin(WalletNetwork::Test).is_some());
        assert_eq!(origin(WalletNetwork::Main), None);
        assert_eq!(origin(WalletNetwork::Regtest), None);
    }
}
