//! Ironwood witness routing. The scan and Ztreamer determine the block and root.
use tonic::transport::Channel;
use zakura_pir_client::recovery_witness::{ztreamer::Error as TreeError, Error, UpdateError};
use zcash_client_backend::{
    data_api::WalletRead,
    proto::recovery::{block::Selector, recovery_client::RecoveryClient, Block},
    recovery::zakura_recovery_tree::{Pool, RecoveryFrontier, TreeState},
};
use zcash_client_sqlite::error::SqliteClientError;

use super::WalletDatabase;
use crate::wallet::{
    network::{testnet_nu9_activation_height, WalletNetwork},
    pir_config::health::Epoch,
};

const DEVNET: &str = "https://recovery-pir-devnet.valargroup.dev";

/// Capture the choice once so retries and path reads agree on the source.
#[derive(Debug, PartialEq)]
pub(super) enum Recovery {
    Compact,
    Private(String),
    Unavailable,
}

pub(super) fn recovery(network: WalletNetwork, selected: Option<String>) -> Recovery {
    match network {
        WalletNetwork::Regtest => Recovery::Compact,
        WalletNetwork::Test if testnet_nu9_activation_height().is_some() => {
            if testnet_nu9_activation_height() == Some(4_795_153.into()) {
                Recovery::Private(devnet_origin().into())
            } else {
                Recovery::Compact
            }
        }
        _ => selected.map_or(Recovery::Unavailable, Recovery::Private),
    }
}

pub(super) type Prompt =
    std::sync::Arc<dyn Fn() -> flutter_rust_bridge::DartFnFuture<bool> + Send + Sync>;

/// A rejected head, proof, route or local wallet update never authorizes a downgrade.
pub(super) fn unavailable<E>(error: &TreeError<E>) -> bool {
    matches!(
        error,
        TreeError::Head(Error::Transport(_))
            | TreeError::Private(UpdateError::Pir(Error::Transport(_)))
    )
}

pub(super) async fn require_consent(prompt: Option<&Prompt>) -> Result<(), String> {
    let prompt = prompt.ok_or("Private Ironwood recovery is unavailable")?;
    let epoch = Epoch::current();
    if !tokio::time::timeout(std::time::Duration::from_secs(120), prompt())
        .await
        .unwrap_or(false)
    {
        return Err("Public Ironwood recovery cancelled".into());
    }
    if epoch != Epoch::current() {
        return Err("The PIR server or network route changed. Try again.".into());
    }
    Ok(())
}

fn devnet_origin() -> &'static str {
    #[cfg(debug_assertions)]
    if std::env::var("VIZOR_RECOVERY_WITNESS_PIR_URL").as_deref() == Ok("http://127.0.0.1:29874") {
        return "http://127.0.0.1:29874";
    }
    DEVNET
}

/// Orchard-only switches create Ironwood notes but spend none. They need just
/// the destination root at the scanned tip.
pub(super) async fn output_anchor(
    db: &WalletDatabase,
    channel: Channel,
    network: &str,
) -> Result<TreeState, TreeError<SqliteClientError>> {
    let tip = || {
        db.get_max_height_hash()
            .map_err(TreeError::Wallet)?
            .ok_or(TreeError::Behind)
    };
    let (height, hash) = tip()?;
    let response = RecoveryClient::new(channel)
        .get_recovery_tree_state(Block {
            selector: Some(Selector::Hash(hash.0.to_vec())),
        })
        .await?
        .into_inner();
    if response.network != network
        || response.height != u32::from(height)
        || response.hash != hash.0
    {
        return Err(TreeError::Invalid);
    }
    // Another wallet connection may have scanned a block during the request.
    if tip()? != (height, hash) {
        return Err(TreeError::Behind);
    }
    let state = response.ironwood.ok_or(TreeError::Behind)?;
    let frontier =
        RecoveryFrontier::from_bytes(Pool::Ironwood, &state.frontier).ok_or(TreeError::Invalid)?;
    let root = frontier.root().ok_or(TreeError::Invalid)?;
    let size = db
        .block_metadata(height)
        .map_err(TreeError::Wallet)?
        .and_then(|block| block.ironwood_tree_size());
    if frontier.notes() != state.notes
        || state.root.as_deref() != Some(root.as_slice())
        || size.is_some_and(|s| u64::from(s) != state.notes)
    {
        return Err(TreeError::Invalid);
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
                recovery(network, Some(base.into())),
                Recovery::Private(base.into())
            );
            assert_eq!(recovery(network, None), Recovery::Unavailable);
        }
    }

    #[test]
    fn only_outages_at_the_head_or_query_offer_public_recovery() {
        let outage = || Error::Transport("offline".into());
        assert!(unavailable::<()>(&TreeError::Head(outage())));
        assert!(unavailable::<()>(&TreeError::Private(UpdateError::Pir(
            outage()
        ))));
        for error in [
            TreeError::Invalid,
            TreeError::Behind,
            TreeError::Head(Error::Malformed),
            TreeError::Private(UpdateError::Pir(Error::Pir)),
            TreeError::Wallet(()),
        ] {
            assert!(!unavailable(&error));
        }
    }

    #[tokio::test]
    async fn public_recovery_requires_explicit_consent_each_time() {
        let yes: Prompt = std::sync::Arc::new(|| Box::pin(async { true }));
        let no: Prompt = std::sync::Arc::new(|| Box::pin(async { false }));
        assert!(require_consent(Some(&yes)).await.is_ok());
        assert!(require_consent(None).await.is_err());
        assert!(require_consent(Some(&no)).await.is_err());
    }

    #[test]
    fn private_forks_do_not_use_a_public_wallet_server() {
        let selected = || Some("https://public.example".to_string());
        configure_testnet_nu9_activation_height(4_795_152).unwrap();
        assert_eq!(recovery(WalletNetwork::Test, selected()), Recovery::Compact);
        configure_testnet_nu9_activation_height(4_795_153).unwrap();
        assert_eq!(
            recovery(WalletNetwork::Test, selected()),
            Recovery::Private(devnet_origin().into())
        );
        assert_eq!(
            recovery(WalletNetwork::Regtest, selected()),
            Recovery::Compact
        );
    }
}
