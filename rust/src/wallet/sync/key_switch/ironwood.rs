//! Ironwood witness routing. The scan and Ztreamer determine the block and root.
use tonic::transport::Channel;
use zcash_client_backend::{
    data_api::WalletRead,
    proto::recovery::{block::Selector, recovery_client::RecoveryClient, Block},
    recovery::zakura_recovery_tree::{Pool, RecoveryFrontier, TreeState},
};

use super::WalletDatabase;
use crate::wallet::network::{testnet_nu9_activation_height, WalletNetwork};

const DEVNET: &str = "https://recovery-pir-devnet.valargroup.dev";

/// Capture the choice once so retries and path reads agree on the source.
/// A missing server while Private queries is enabled must stop the spend.
#[derive(Debug, PartialEq)]
pub(super) enum Recovery {
    Compact,
    Private(String),
    Unavailable,
}

pub(super) fn recovery(
    network: WalletNetwork,
    private_queries: bool,
    selected: Option<String>,
) -> Recovery {
    match network {
        WalletNetwork::Regtest => Recovery::Compact,
        WalletNetwork::Test if testnet_nu9_activation_height().is_some() => {
            if testnet_nu9_activation_height() == Some(4_795_153.into()) {
                Recovery::Private(devnet_origin().into())
            } else {
                Recovery::Compact
            }
        }
        WalletNetwork::Main if !private_queries => Recovery::Compact,
        // Regular Testnet has no published list. Setting a custom URL opts in.
        WalletNetwork::Test if selected.is_none() && !private_queries => Recovery::Compact,
        _ => selected.map_or(Recovery::Unavailable, Recovery::Private),
    }
}

fn devnet_origin() -> &'static str {
    #[cfg(debug_assertions)]
    if std::env::var("VIZOR_RECOVERY_WITNESS_PIR_URL").as_deref() == Ok("http://127.0.0.1:29874") {
        return "http://127.0.0.1:29874";
    }
    DEVNET
}

/// Sapling withdrawals and Orchard-only switches create Ironwood notes but
/// spend none. They need just the destination root at the scanned tip.
pub(super) async fn output_anchor(
    db: &WalletDatabase,
    channel: Channel,
    network: &str,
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
    if response.network != network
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
    fn public_networks_use_the_applied_server_and_preserve_its_base_path() {
        let base = "https://selected.example/pir";
        for network in [WalletNetwork::Main, WalletNetwork::Test] {
            assert_eq!(
                recovery(network, true, Some(base.into())),
                Recovery::Private(base.into())
            );
            assert_eq!(recovery(network, true, None), Recovery::Unavailable);
            assert_eq!(recovery(network, false, None), Recovery::Compact);
        }
        assert_eq!(
            recovery(WalletNetwork::Main, false, Some(base.into())),
            Recovery::Compact
        );
        assert_eq!(
            recovery(WalletNetwork::Test, false, Some(base.into())),
            Recovery::Private(base.into())
        );
    }

    #[test]
    fn private_forks_do_not_use_a_public_wallet_server() {
        let selected = || Some("https://public.example".to_string());
        configure_testnet_nu9_activation_height(4_795_152).unwrap();
        assert_eq!(
            recovery(WalletNetwork::Test, true, selected()),
            Recovery::Compact
        );
        configure_testnet_nu9_activation_height(4_795_153).unwrap();
        assert_eq!(
            recovery(WalletNetwork::Test, true, selected()),
            Recovery::Private(devnet_origin().into())
        );
        assert_eq!(
            recovery(WalletNetwork::Regtest, true, selected()),
            Recovery::Compact
        );
    }
}
