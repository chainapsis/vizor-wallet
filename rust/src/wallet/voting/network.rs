use std::time::{Duration, Instant};
use voting_crypto_deps::rand::rngs::OsRng;
use zcash_client_backend::data_api::WalletRead;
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
    if network == zcash_voting::Network::Testnet
        && crate::wallet::network::testnet_nu9_activation_height().is_some()
    {
        pin_voting_read(&conn, Duration::from_secs(15), || {
            let db = WalletDb::from_connection(&conn, wallet_network(network), SystemClock, OsRng);
            let tip = db.chain_height().map_err(|e| e.to_string())?;
            let scanned = db
                .block_fully_scanned()
                .map_err(|e| e.to_string())?
                .map(|block| block.block_height());
            Ok(tip == scanned)
        })?;
    }
    Ok(WalletDb::from_connection(
        conn,
        wallet_network(network),
        SystemClock,
        OsRng,
    ))
}

/// The scanner commits the new tip before scanning the corresponding blocks.
/// Release each incomplete read before waiting. Keep the successful SQLite
/// snapshot until the SDK drops this connection so its coverage check and
/// note selection see the same blocks. The SDK still checks every hybrid hash.
fn pin_voting_read(
    conn: &rusqlite::Connection,
    budget: Duration,
    mut caught_up: impl FnMut() -> Result<bool, String>,
) -> Result<(), String> {
    let start = Instant::now();
    loop {
        conn.execute_batch("BEGIN DEFERRED")
            .map_err(|e| e.to_string())?;
        if caught_up()? || start.elapsed() >= budget {
            // On timeout let the SDK report the actual missing coverage.
            return Ok(());
        }
        conn.execute_batch("ROLLBACK").map_err(|e| e.to_string())?;
        std::thread::sleep(Duration::from_millis(200));
    }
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
    fn voting_read_follows_scan_then_keeps_the_completed_view() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let writer = rusqlite::Connection::open(file.path()).unwrap();
        writer
            .execute_batch(
                "PRAGMA journal_mode=WAL; CREATE TABLE progress (tip, scanned);
            INSERT INTO progress VALUES (12, 11)",
            )
            .unwrap();
        let reader = rusqlite::Connection::open(file.path()).unwrap();
        let ready = || {
            reader
                .query_row("SELECT tip = scanned FROM progress", [], |row| {
                    row.get::<_, bool>(0)
                })
                .unwrap()
        };
        pin_voting_read(&reader, Duration::from_secs(2), || {
            let synced = ready();
            if !synced {
                writer
                    .execute_batch("UPDATE progress SET scanned = tip")
                    .unwrap();
            }
            Ok(synced)
        })
        .unwrap();
        writer
            .execute_batch("UPDATE progress SET tip = 13")
            .unwrap();
        assert!(ready());
        reader.execute_batch("ROLLBACK").unwrap();
        pin_voting_read(&reader, Duration::ZERO, || Ok(ready())).unwrap();
        assert!(!ready(), "an unresolved gap must stay visible to the SDK");
    }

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
