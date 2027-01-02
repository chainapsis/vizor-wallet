//! Compares the ways to find payments on NU9 devnet, with a block server that follows it.
use std::collections::BTreeSet;

use anyhow::{ensure, Context, Result};
use secrecy::{ExposeSecret, SecretVec};
use tonic::transport::Channel;
use voting_crypto_deps::rand::rngs::OsRng;
use zcash_client_backend::{
    data_api::{
        chain::{scan_cached_blocks, ChainState},
        scanning::ScanPriority,
        wallet::{input_selection::LockFilter, ConfirmationsPolicy},
        Account, AccountBirthday, InputSource, WalletRead, WalletWrite,
    },
    pq_shielded::SpendingKeys,
    proto::service::compact_tx_streamer_client::CompactTxStreamerClient,
};
use zcash_client_sqlite::{util::SystemClock, wallet::init::init_wallet_db, AccountUuid};

use super::{compare, state, Mode, Search, State, WalletDatabase, WalletNetwork};
use crate::wallet::sync_engine::{download_scan_batch, lwd, validate_scan_batch};

const ACTIVATION: u32 = 4_795_153;
const START: u32 = 4_793_853;

/// The server, its tip, and the seed of the fixture.
async fn fixture(
    port: &str,
) -> Result<(
    CompactTxStreamerClient<Channel>,
    zcash_client_backend::proto::service::BlockId,
    SecretVec<u8>,
)> {
    crate::wallet::network::configure_testnet_nu9_activation_height(ACTIVATION)
        .map_err(anyhow::Error::msg)?;
    let channel = tonic::transport::Endpoint::from_shared(format!("http://127.0.0.1:{port}"))?
        .connect()
        .await?;
    let mut client = CompactTxStreamerClient::new(channel);
    let tip = lwd::get_latest_block(&mut client).await?;
    ensure!(tip.height >= u64::from(ACTIVATION));
    let mut phrase = zeroize::Zeroizing::new(String::new());
    std::io::stdin().read_line(&mut phrase)?;
    let seed = crate::wallet::keys::mnemonic_to_seed(phrase.trim())
        .ok()
        .context("Invalid fixture")?;
    Ok((client, tip, seed))
}

fn import(
    db: &mut WalletDatabase,
    seed: &SecretVec<u8>,
    prior: &ChainState,
    end: u32,
) -> Result<AccountUuid> {
    let birthday = AccountBirthday::from_parts(prior.clone(), None);
    let id = db
        .import_account_hd("Devnet", seed, 0u32.try_into()?, &birthday, None)?
        .0
        .id();
    let key = SpendingKeys::from_seed(&WalletNetwork::Test, seed.expose_secret(), 0u32.try_into()?)
        .context("Invalid account")?
        .payment_viewing_key()
        .context("Missing switched key")?;
    db.set_switched_ironwood_key(id, &key)?;
    db.update_chain_tip(end.into())?;
    Ok(id)
}

/// Restores the fixture by a full scan and by private lookup, compares both, and then recovers by a
/// full scan what the lookup could not find.
#[tokio::test]
#[ignore = "also requires a lookup server of this protocol, which VIZOR_DISCOVERY_PIR_URL can name"]
async fn discovery_modes_agree() -> Result<()> {
    let (mut client, tip, seed) = fixture(&std::env::var("NU9_ZTREAMER_PORT")?).await?;
    let end = u32::try_from(tip.height)?;
    let dir = tempfile::tempdir()?;
    let mut scanned = Restored::new(&mut client, &dir, "scanned", &seed, end).await?;
    scanned.scan(&mut client, end, None).await?;
    let mut searched = Restored::new(&mut client, &dir, "searched", &seed, end).await?;
    let search = Search::start(&mut searched.db, &searched.path, &|| false).await?;
    ensure!(search.has_answer(), "No usable answer: {:?}", state());
    searched.scan(&mut client, end, Some(search)).await?;
    ensure!(matches!(state(), State::SearchedTo(_)));

    let (all, found) = (scanned.notes(end)?, searched.notes(end)?);
    eprintln!(
        "To {end}, the scan found {} notes and the lookup {}",
        all.len(),
        found.len()
    );
    ensure!(!found.is_empty() && found.is_subset(&all));

    // Whatever has a tag that the wallet expects must be on both sides.
    compare(&scanned.db, WalletNetwork::Test, &scanned.path, &|| false).await;
    ensure!(
        matches!(state(), State::SearchedTo(_)),
        "The comparison ended with {:?}",
        state()
    );

    searched.db.queue_blocks_without_payloads()?;
    ensure!(!searched.db.suggest_scan_ranges()?.is_empty());
    searched.scan(&mut client, end, None).await?;
    ensure!(searched.notes(end)? == all);
    Ok(())
}

/// One wallet follows the chain while its user keeps changing the mode. A lookup has to find the
/// fixture's first payment with a tag, whatever the wallet found stays, and a full scan at the end
/// finds the rest.
#[tokio::test]
#[ignore = "also requires a lookup server of this protocol, which VIZOR_DISCOVERY_PIR_URL can name"]
async fn notes_survive_every_change_of_the_mode() -> Result<()> {
    let (mut client, tip, seed) = fixture(&std::env::var("NU9_ZTREAMER_PORT")?).await?;
    let end = u32::try_from(tip.height)?;
    let dir = tempfile::tempdir()?;
    let mut scanned = Restored::new(&mut client, &dir, "scanned", &seed, end).await?;
    scanned.scan(&mut client, end, None).await?;
    let all = scanned.received()?;
    let (tagged, block) = scanned.first_tagged(end)?;
    // The first mode stops before that payment, so that the lookup after it has to find it.
    let before_tagged = block - 1;

    let mut wallet = Restored::new(&mut client, &dir, "changing", &seed, end).await?;
    let modes = [
        Mode::Scanning,
        Mode::Pir,
        Mode::Both,
        Mode::Pir,
        Mode::Scanning,
    ];
    let mut before = BTreeSet::new();
    for (part, mode) in (1..).zip(modes) {
        // Each mode gets the next part of the chain, as if it had just been mined.
        let last = before_tagged + (end - before_tagged) * (part - 1) / (modes.len() as u32 - 1);
        let search = if mode.scans() {
            wallet.db.queue_blocks_without_payloads()?;
            None
        } else {
            let search = Search::start(&mut wallet.db, &wallet.path, &|| false).await?;
            ensure!(search.has_answer(), "No usable answer: {:?}", state());
            Some(search)
        };
        let ranges = wallet.db.suggest_scan_ranges()?;
        let unread = ranges
            .iter()
            .filter(|range| range.priority() > ScanPriority::Scanned);
        let first = unread.map(|range| range.block_range().start.into()).min();
        let first = first.context("Nothing is left to read")?;
        wallet
            .scan_from(&mut client, first, last, search)
            .await
            .with_context(|| format!("{mode:?} to {last}"))?;
        if mode == Mode::Both {
            compare(&wallet.db, WalletNetwork::Test, &wallet.path, &|| false).await;
        }
        ensure!(
            !matches!(state(), State::Failed | State::Differs(..)),
            "{mode:?} ended with {:?}",
            state()
        );
        let now = wallet.received()?;
        eprintln!("{mode:?} from {first} to {last}: {} notes", now.len());
        ensure!(before.is_subset(&now), "{mode:?} lost a note");
        ensure!(now.is_subset(&all), "{mode:?} made up a note");
        ensure!(
            now.contains(&tagged) == (last >= block),
            "{mode:?} to {last} and the payment in {block} do not fit"
        );
        before = now;
    }
    ensure!(before == all);
    ensure!(wallet.notes(end)? == scanned.notes(end)?);
    Ok(())
}

struct Restored {
    path: String,
    db: WalletDatabase,
    account: AccountUuid,
}

impl Restored {
    async fn new(
        client: &mut CompactTxStreamerClient<Channel>,
        dir: &tempfile::TempDir,
        name: &str,
        seed: &SecretVec<u8>,
        end: u32,
    ) -> Result<Self> {
        let path = dir.path().join(name).display().to_string();
        let mut db = WalletDatabase::for_path(&path, WalletNetwork::Test, SystemClock, OsRng)?;
        init_wallet_db(&mut db, None)
            .map_err(|_| anyhow::anyhow!("Wallet initialization failed"))?;
        let first = START.into();
        let (_, prior) =
            download_scan_batch(client, first, first, WalletNetwork::Test, false).await?;
        let account = import(&mut db, seed, &prior, end)?;
        Ok(Self { path, db, account })
    }

    /// Scans everything, with everyone's payloads or with those that a search found.
    async fn scan(
        &mut self,
        client: &mut CompactTxStreamerClient<Channel>,
        end: u32,
        search: Option<Search>,
    ) -> Result<()> {
        self.scan_from(client, START, end, search).await
    }

    async fn scan_from(
        &mut self,
        client: &mut CompactTxStreamerClient<Channel>,
        first: u32,
        end: u32,
        mut search: Option<Search>,
    ) -> Result<()> {
        let network = WalletNetwork::Test;
        for start in (first..=end).step_by(250) {
            let last = end.min(start + 249);
            let count = (last - start + 1) as usize;
            let (source, prior) =
                download_scan_batch(client, start.into(), last.into(), network, search.is_none())
                    .await?;
            validate_scan_batch(&source, &prior, start.into(), (last + 1).into())?;
            let first = start.into();
            match &mut search {
                Some(search) => search.scan(&network, &source, &mut self.db, first, &prior, count),
                None => scan_cached_blocks(&network, &source, &mut self.db, first, &prior, count),
            }
            .map_err(|e| anyhow::anyhow!("Scan at {start} failed: {e:?}"))?;
        }
        Ok(())
    }

    /// The transaction and output of each note, also of those that were spent.
    fn received(&self) -> Result<BTreeSet<([u8; 32], u16)>> {
        let conn = super::open_conn(&self.path).map_err(anyhow::Error::msg)?;
        let mut notes = conn.prepare(
            "SELECT t.txid, n.action_index FROM ironwood_received_notes n
             JOIN transactions t ON t.id_tx = n.transaction_id",
        )?;
        let notes = notes.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
        Ok(notes.collect::<rusqlite::Result<_>>()?)
    }

    /// The first unspent note with a tag, and its block.
    fn first_tagged(&self, end: u32) -> Result<(([u8; 32], u16), u32)> {
        let conn = super::open_conn(&self.path).map_err(anyhow::Error::msg)?;
        let mut first = None;
        for note in self.notes(end)? {
            let block: u32 = conn.query_row(
                "SELECT mined_height FROM transactions WHERE txid = ?1",
                [note.0],
                |row| row.get(0),
            )?;
            if first.is_none_or(|(_, earlier)| block < earlier) {
                first = Some((note, block));
            }
        }
        first.context("The fixture has no unspent payment with a tag")
    }

    /// The transaction and output of each unspent note.
    fn notes(&self, end: u32) -> Result<BTreeSet<([u8; 32], u16)>> {
        let notes = self.db.select_switched_ironwood_notes(
            self.account,
            zcash_protocol::consensus::BlockHeight::from_u32(end + 1).into(),
            ConfirmationsPolicy::MIN,
            &[],
            LockFilter::Unfiltered,
        )?;
        let id = |txid: &zcash_protocol::TxId| *txid.as_ref();
        Ok(notes
            .iter()
            .map(|note| (id(note.txid()), note.output_index()))
            .collect())
    }
}
