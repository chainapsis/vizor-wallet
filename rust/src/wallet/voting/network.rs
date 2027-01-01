use voting_crypto_deps::rand::rngs::OsRng;
use zcash_voting::backend::zcash_client_sqlite::{util::SystemClock, WalletDb};

use crate::wallet::db::{open_wallet_raw_conn_with_timeout, READ_DB_BUSY_TIMEOUT};
use crate::wallet::network::WalletNetwork;

/// Voting must see the same NU9 activation height as the wallet scanner.
pub(crate) type VotingWalletDb = WalletDb<rusqlite::Connection, WalletNetwork, SystemClock, OsRng>;

/// Opens the wallet at `db_path` for the voting SDK to read, with Vizor's busy timeout.
pub(crate) fn open_voting_wallet_db(
    db_path: &str,
    network: zcash_voting::Network,
) -> Result<VotingWalletDb, String> {
    let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT)?;
    Ok(WalletDb::from_connection(
        conn,
        wallet_network(network),
        SystemClock,
        OsRng,
    ))
}

/// Convert wallet-network enum values to vote-protocol network values.
pub(crate) fn voting_network(network: WalletNetwork) -> zcash_voting::Network {
    match network {
        WalletNetwork::Main => zcash_voting::Network::Mainnet,
        WalletNetwork::Test => zcash_voting::Network::Testnet,
        WalletNetwork::Regtest => zcash_voting::Network::Regtest,
    }
}

/// Convert vote-protocol network enum values back to wallet network values.
pub(crate) fn wallet_network(network: zcash_voting::Network) -> WalletNetwork {
    match network {
        zcash_voting::Network::Mainnet => WalletNetwork::Main,
        zcash_voting::Network::Testnet => WalletNetwork::Test,
        zcash_voting::Network::Regtest => WalletNetwork::Regtest,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn converts_wallet_network_to_voting_network() {
        assert_eq!(
            voting_network(WalletNetwork::Main),
            zcash_voting::Network::Mainnet
        );
        assert_eq!(
            voting_network(WalletNetwork::Test),
            zcash_voting::Network::Testnet
        );
        assert_eq!(
            voting_network(WalletNetwork::Regtest),
            zcash_voting::Network::Regtest
        );
    }

    #[test]
    fn converts_voting_network_to_wallet_network() {
        assert_eq!(
            wallet_network(zcash_voting::Network::Mainnet),
            WalletNetwork::Main
        );
        assert_eq!(
            wallet_network(zcash_voting::Network::Testnet),
            WalletNetwork::Test
        );
        assert_eq!(
            wallet_network(zcash_voting::Network::Regtest),
            WalletNetwork::Regtest
        );
    }
}
