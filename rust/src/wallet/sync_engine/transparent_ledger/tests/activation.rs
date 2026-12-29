//! Private activation end to end, with fixtures only: a fenced transition to
//! `PrivateRequired`, recovery, per-account promotion, and the balance and
//! shielding paths reading the resulting authority.

use std::time::Duration;

use zcash_client_backend::data_api::transparent_ledger::TransparentAuthority;

use super::*;
use crate::wallet::sync::get_shield_transparent_status;
use crate::wallet::sync_engine::lwd::transparent_lookup::TransparentLookupGate;

/// Supplies a scanned checkpoint in every tree one block behind the tip,
/// so that proposals can find a usable anchor.
pub(super) fn checkpoint_trees(wallet: &mut Wallet, height: u32) {
    use shardtree::error::ShardTreeError;
    use zcash_client_backend::data_api::WalletCommitmentTrees;
    use zcash_client_sqlite::wallet::commitment_tree::Error;
    let height = BlockHeight::from_u32(height - 1);
    wallet
        .db
        .with_sapling_tree_mut::<_, _, ShardTreeError<Error>>(|tree| tree.checkpoint(height))
        .unwrap();
    wallet
        .db
        .with_orchard_tree_mut::<_, _, ShardTreeError<Error>>(|tree| tree.checkpoint(height))
        .unwrap();
    wallet
        .db
        .with_ironwood_tree_mut::<_, _, ShardTreeError<Error>>(|tree| tree.checkpoint(height))
        .unwrap();
}

#[tokio::test]
async fn a_complete_qualified_account_is_promoted_and_authorizes_its_outputs() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);

    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 1);
    assert_eq!(lifecycle(&wallet, wallet.account), AccountLifecycle::Active);

    let snapshot = wallet
        .db
        .transparent_ledger_snapshot(wallet.account, crate::wallet::confirmations_policy())
        .unwrap();
    assert_eq!(snapshot.authority, TransparentAuthority::Private);
    let balance = balance(&wallet, &wallet.uuid);
    assert_eq!(
        balance.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(balance.transparent, VALUE);
    assert_eq!(balance.transparent_last_known, None);

    // The production shielding entry point selects the projected output.
    checkpoint_trees(&mut wallet, TIP);
    let status = get_shield_transparent_status(&wallet.path, NETWORK, &wallet.uuid).unwrap();
    assert!(status.can_shield, "{}", status.reason);

    // Promotion is idempotent: a later run keeps the account active.
    let RunOutcome::Finished(again) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(again.promoted, 0);
    assert_eq!(lifecycle(&wallet, wallet.account), AccountLifecycle::Active);
}

#[tokio::test]
async fn an_unqualified_source_never_promotes() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = FixtureSource::new(main_hash);
    source.receive(receive(1, external(&wallet, 0), VALUE, 150));

    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 0);
    assert_complete(&wallet, &source);
    assert_eq!(
        lifecycle(&wallet, wallet.account),
        AccountLifecycle::Candidate
    );

    let snapshot = wallet
        .db
        .transparent_ledger_snapshot(wallet.account, crate::wallet::confirmations_policy())
        .unwrap();
    assert_eq!(snapshot.authority, TransparentAuthority::Unavailable);
    assert!(snapshot.blockers.contains(&RecoveryBlocker::NotActivated));
    let balance = balance(&wallet, &wallet.uuid);
    assert_ne!(
        balance.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(balance.transparent, 0, "nothing is spendable");

    let status = get_shield_transparent_status(&wallet.path, NETWORK, &wallet.uuid).unwrap();
    assert!(!status.can_shield);
    assert!(
        status.reason.contains("transparent funds are unavailable"),
        "reports recovery, not an empty balance: {}",
        status.reason
    );
}

#[tokio::test]
async fn accounts_promote_independently() {
    let mut wallet = wallet();
    let other_seed = keys::mnemonic_to_seed(&keys::generate_mnemonic()).unwrap();
    let (other_uuid, _) =
        keys::add_account(&wallet.path, NETWORK, "other", &other_seed, Some(100)).unwrap();
    let other = keys::parse_account_uuid(&other_uuid).unwrap();
    // Adding an account queues its range for scanning; mark it scanned again.
    scan(&wallet.path, wallet.birthday, wallet.birthday, TIP, 0);
    let _mode = activate(&mut wallet).await;

    // The other account's first address cannot be checked by the source.
    let other_address = wallet
        .db
        .transparent_watch_set(other)
        .unwrap()
        .addresses
        .into_iter()
        .find(|watched| {
            matches!(
                watched.origin,
                WatchOrigin::Derived { scope, index }
                    if scope == TransparentKeyScope::EXTERNAL && index.index() == 0
            )
        })
        .unwrap()
        .address;
    let source = funded_source(&wallet);
    source.unsupported(other_address);

    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 1);
    assert_eq!(lifecycle(&wallet, wallet.account), AccountLifecycle::Active);
    assert_eq!(lifecycle(&wallet, other), AccountLifecycle::Candidate);
    assert_eq!(
        balance(&wallet, &wallet.uuid).transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_ne!(
        balance(&wallet, &other_uuid).transparent_authority,
        TransparentBalanceAuthority::Current
    );
}

#[tokio::test]
async fn lag_and_outage_pause_authority_without_fallback() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    assert_eq!(
        balance(&wallet, &wallet.uuid).transparent_authority,
        TransparentBalanceAuthority::Current
    );

    // The chain advances while the source is down.
    scan(&wallet.path, wallet.birthday, TIP + 1, TIP + 1, 0);
    source.fail(Some(SourceError::Unavailable));
    assert_eq!(
        run_required(&mut wallet, &source).await,
        RunOutcome::SourceUnavailable
    );
    let paused = balance(&wallet, &wallet.uuid);
    assert_eq!(
        paused.transparent_authority,
        TransparentBalanceAuthority::LastKnown
    );
    assert_eq!(paused.transparent, 0);
    assert_eq!(paused.transparent_last_known, Some(VALUE));
    let status = get_shield_transparent_status(&wallet.path, NETWORK, &wallet.uuid).unwrap();
    assert!(!status.can_shield);
    assert!(
        status.reason.contains("transparent funds are unavailable"),
        "{}",
        status.reason
    );

    // Once the source covers the new tip, authority resumes.
    source.fail(None);
    run_required(&mut wallet, &source).await;
    let resumed = balance(&wallet, &wallet.uuid);
    assert_eq!(
        resumed.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(resumed.transparent, VALUE);
}

#[tokio::test]
async fn a_rewind_pauses_authority_until_recovery_covers_the_new_chain() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;

    // Blocks above 180 are replaced by a fork.
    with_wallet_db_write_lock("test.transparent_ledger.rewind", || {
        wallet.db.truncate_to_height(BlockHeight::from_u32(180))
    })
    .unwrap();
    scan(&wallet.path, wallet.birthday, 181, TIP, 1);
    assert_ne!(
        balance(&wallet, &wallet.uuid).transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(
        lifecycle(&wallet, wallet.account),
        AccountLifecycle::Active,
        "a rewind keeps activation"
    );

    source.rehash(|height| chain_hash(height, u8::from(height > 180)));
    run_required(&mut wallet, &source).await;
    let resumed = balance(&wallet, &wallet.uuid);
    assert_eq!(
        resumed.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(resumed.transparent, VALUE);
}

#[tokio::test]
async fn activation_stops_public_lookups_captured_before_it() {
    let mut wallet = wallet();
    let lookups = EnhancementPolicy::current(NETWORK)
        .public_transparent_lookups(&wallet.db)
        .unwrap();
    assert!(lookups.is_allowed());
    let gate = TransparentLookupGate::for_wallet(lookups, &wallet.path, NETWORK).unwrap();
    let _mode = activate(&mut wallet).await;

    let sent = std::sync::atomic::AtomicUsize::new(0);
    let dispatched = gate
        .dispatch(async { sent.fetch_add(1, std::sync::atomic::Ordering::SeqCst) })
        .await;
    // This build's Public policy handle cannot read the stricter policy, and
    // fails closed; either way nothing is sent.
    assert!(!matches!(dispatched, Ok(Some(_))));
    assert_eq!(sent.load(std::sync::atomic::Ordering::SeqCst), 0);

    // A handle configured for the durable policy resolves to withheld.
    let withheld = required().public_transparent_lookups(&wallet.db).unwrap();
    assert!(!withheld.is_allowed());
}

#[tokio::test]
async fn reopened_public_handle_displays_durable_private_authority() {
    let mut wallet = wallet();
    let mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    drop(mode); // Simulate restart: this build opens Public handles again.
    let current = balance(&wallet, &wallet.uuid);
    assert_eq!(
        current.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(current.transparent, VALUE);
    wallet
        .db
        .update_chain_tip(BlockHeight::from_u32(TIP + 1))
        .unwrap();
    // With private queries off nothing recovers the wallet, so the prior
    // amount is shown as stopped rather than awaiting recovery.
    let stale = balance(&wallet, &wallet.uuid);
    assert_eq!(
        stale.transparent_authority,
        TransparentBalanceAuthority::Stopped
    );
    assert_eq!(
        stale.transparent_stop,
        Some(crate::wallet::sync::TransparentStopReason::OptOutUnfinished)
    );
    assert_eq!(stale.transparent, 0);
    assert_eq!(stale.transparent_last_known, Some(VALUE));
}

#[tokio::test]
async fn reopened_public_handle_never_labels_candidate_funds_current() {
    let mut wallet = wallet();
    let mode = activate(&mut wallet).await;
    let source = FixtureSource::new(main_hash);
    source.receive(receive(1, external(&wallet, 0), VALUE, 150));
    run_required(&mut wallet, &source).await;
    drop(mode);
    let b = balance(&wallet, &wallet.uuid);
    assert_ne!(
        b.transparent_authority,
        TransparentBalanceAuthority::Current
    );
    assert_eq!(b.transparent, 0);
}

// Authorization tests use finalized transaction effects; signature/proof validation
// remains in the PCZT preparation layer before this shared dispatch boundary.
pub(super) fn hardware_tx(inputs: Vec<OutPoint>) -> zcash_primitives::transaction::Transaction {
    use transparent::{
        address::Script,
        bundle::{Authorized, Bundle, TxIn, TxOut},
    };
    use zcash_primitives::transaction::{TransactionData, TxVersion};
    TransactionData::<zcash_primitives::transaction::Authorized>::from_parts(
        TxVersion::V5,
        zcash_protocol::consensus::BranchId::Nu5,
        0,
        BlockHeight::from_u32(1000),
        Some(Bundle {
            vin: inputs
                .into_iter()
                .map(|p| TxIn::from_parts(p, Script::default(), u32::MAX))
                .collect(),
            vout: vec![TxOut::new(
                Zatoshis::const_from_u64(10_000),
                Script::default(),
            )],
            authorization: Authorized,
        }),
        None,
        None,
        None,
    )
    .freeze()
    .unwrap()
}

#[tokio::test]
async fn hardware_authority_blocks_revocation_and_preserves_inputs_on_rejection() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let funding = receive(1, external(&wallet, 0), VALUE, 150);
    let tx = hardware_tx(vec![funding.outpoint]);
    let before = snapshot_for_hardware(&wallet);
    let other = rusqlite::Connection::open(&wallet.path).unwrap();
    other.busy_timeout(Duration::ZERO).unwrap();
    let other = &other;
    let result = crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        TIP.into(),
        |dispatched| async move {
            // A concurrent policy/recovery/rewind writer cannot commit after
            // authorization but before the request has left.
            assert!(other
                .execute(
                    "UPDATE tpir_meta SET policy_generation = policy_generation",
                    []
                )
                .is_err());
            dispatched.fire();
            tokio::task::yield_now().await;
            // Once it has left, a later write cannot recall it, so writers
            // no longer wait for the response.
            other
                .execute(
                    "UPDATE tpir_meta SET policy_generation = policy_generation",
                    [],
                )
                .unwrap();
            Err::<(), _>("definite rejection")
        },
    )
    .await
    .unwrap();
    assert_eq!(result, Err("definite rejection"));
    assert_eq!(snapshot_for_hardware(&wallet), before);
    assert_eq!(
        count(
            &wallet.path,
            &format!(
                "SELECT COUNT(*) FROM transactions WHERE txid=x'{}'",
                hex::encode(tx.txid().as_ref())
            )
        ),
        0
    );
    other
        .execute(
            "UPDATE tpir_meta SET policy_generation = policy_generation",
            [],
        )
        .unwrap();
}

fn snapshot_for_hardware(
    wallet: &Wallet,
) -> zcash_client_backend::data_api::transparent_ledger::TransparentLedgerSnapshot<AccountUuid> {
    wallet
        .db
        .transparent_ledger_snapshot(wallet.account, crate::wallet::confirmations_policy())
        .unwrap()
}

#[tokio::test]
async fn hardware_authority_withholds_stale_or_withdrawn_inputs_before_dispatch() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let sent = std::cell::Cell::new(0);
    let sent = &sent;
    wallet
        .db
        .update_chain_tip(BlockHeight::from_u32(TIP + 1))
        .unwrap();
    // Recovery has yet to cover the new tip: withheld, but only until it does.
    assert!(matches!(
        crate::wallet::sync::hardware_authority::dispatch(
            &wallet.path,
            NETWORK,
            &tx,
            &[],
            (TIP + 1).into(),
            move |_| async move {
                sent.set(sent.get() + 1);
            }
        )
        .await,
        Err(crate::wallet::sync::hardware_authority::DispatchRefusal::CatchingUp(_))
    ));
    // Recovery covers the new block and withdraws the receive: final.
    scan(&wallet.path, wallet.birthday, TIP + 1, TIP + 1, 0);
    source.replace_events(vec![], vec![]);
    run_required(&mut wallet, &source).await;
    assert!(matches!(
        crate::wallet::sync::hardware_authority::dispatch(
            &wallet.path,
            NETWORK,
            &tx,
            &[],
            (TIP + 1).into(),
            move |_| async move {
                sent.set(sent.get() + 1);
            }
        )
        .await,
        Err(crate::wallet::sync::hardware_authority::DispatchRefusal::Refused(_))
    ));
    assert_eq!(sent.get(), 0);
}

/// A block that lands while the device signs leaves lightwalletd ahead of the
/// wallet. Private authority covers the block after the wallet's own tip, so
/// the signature is still sent.
#[tokio::test]
async fn hardware_authority_checks_private_inputs_after_the_wallets_own_tip() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let sent = std::cell::Cell::new(0);
    let sent = &sent;
    for network_tip in [TIP + 1, TIP + 3] {
        crate::wallet::sync::hardware_authority::dispatch(
            &wallet.path,
            NETWORK,
            &tx,
            &[],
            network_tip.into(),
            move |_| async move {
                sent.set(sent.get() + 1);
            },
        )
        .await
        .unwrap();
    }
    assert_eq!(sent.get(), 2);
}

/// Once the wallet scans a block that private recovery has yet to cover, the
/// refusal is a wait, not a failure: the same signature is authorized as soon
/// as recovery catches up, and nothing is sent before.
#[tokio::test(flavor = "multi_thread")]
async fn hardware_authority_waits_for_private_recovery_to_cover_a_new_block() {
    use crate::wallet::sync::hardware_authority::{await_authority_within, DispatchRefusal};

    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let path = wallet.path.clone();
    scan(&path, wallet.birthday, TIP + 1, TIP + 1, 0);

    // Without waiting it is refused as catching up, and nothing is sent.
    assert!(matches!(
        await_authority_within(&path, NETWORK, &tx, &[], (TIP + 1).into(), Duration::ZERO).await,
        Err(DispatchRefusal::CatchingUp(_))
    ));
    let sent = std::sync::atomic::AtomicUsize::new(0);
    let refusal = crate::wallet::sync::hardware_authority::dispatch(
        &path,
        NETWORK,
        &tx,
        &[],
        (TIP + 1).into(),
        |_| async {
            sent.fetch_add(1, Ordering::SeqCst);
        },
    )
    .await
    .unwrap_err();
    assert!(
        matches!(refusal, DispatchRefusal::CatchingUp(_)),
        "{refusal:?}"
    );
    assert_eq!(sent.load(Ordering::SeqCst), 0);

    // Recovery catches up while the broadcast waits.
    let (waited, _) = tokio::join!(
        await_authority_within(
            &path,
            NETWORK,
            &tx,
            &[],
            (TIP + 1).into(),
            Duration::from_secs(30),
        ),
        async {
            tokio::time::sleep(Duration::from_millis(300)).await;
            run_required(&mut wallet, &source).await
        }
    );
    assert_eq!(waited, Ok(()));
    crate::wallet::sync::hardware_authority::dispatch(
        &path,
        NETWORK,
        &tx,
        &[],
        (TIP + 1).into(),
        |_| async {
            sent.fetch_add(1, Ordering::SeqCst);
        },
    )
    .await
    .unwrap();
    assert_eq!(sent.load(Ordering::SeqCst), 1);
}

/// A wait that recovery does not end in time stays retryable, sends nothing,
/// and returns within its bound.
#[tokio::test(flavor = "multi_thread")]
async fn hardware_authority_wait_for_private_recovery_is_bounded() {
    use crate::wallet::sync::hardware_authority::{await_authority_within, DispatchRefusal};

    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    scan(&wallet.path, wallet.birthday, TIP + 1, TIP + 1, 0);
    let started = std::time::Instant::now();
    let refusal = await_authority_within(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        (TIP + 1).into(),
        Duration::from_millis(800),
    )
    .await
    .unwrap_err();
    assert!(
        matches!(refusal, DispatchRefusal::CatchingUp(_)),
        "{refusal:?}"
    );
    let took = started.elapsed();
    assert!(took >= Duration::from_millis(800), "{took:?}");
    assert!(took < Duration::from_secs(10), "{took:?}");
}

/// Refusals recovery cannot end are final at once: withdrawn evidence, an
/// unknown input, and a build that does not recover the wallet privately.
#[tokio::test(flavor = "multi_thread")]
async fn hardware_authority_refusals_recovery_cannot_end_do_not_wait() {
    use crate::wallet::sync::hardware_authority::{await_authority_within, DispatchRefusal};

    let mut wallet = wallet();
    let mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let funded = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let unknown = hardware_tx(vec![OutPoint::new([0x77; 32], 0)]);
    let wait = Duration::from_secs(30);
    let final_refusal = |result: Result<(), DispatchRefusal>| {
        assert!(
            matches!(result, Err(DispatchRefusal::Refused(_))),
            "{result:?}"
        );
    };

    let started = std::time::Instant::now();
    final_refusal(
        await_authority_within(&wallet.path, NETWORK, &unknown, &[], TIP.into(), wait).await,
    );
    // Even behind a new block, an unknown input is not waited for.
    scan(&wallet.path, wallet.birthday, TIP + 1, TIP + 1, 0);
    final_refusal(
        await_authority_within(&wallet.path, NETWORK, &unknown, &[], (TIP + 1).into(), wait).await,
    );
    // A build that does not recover privately never catches up.
    drop(mode);
    final_refusal(
        await_authority_within(&wallet.path, NETWORK, &funded, &[], (TIP + 1).into(), wait).await,
    );
    assert!(started.elapsed() < Duration::from_secs(10));
}

/// Locks the wallet at `path` from another connection, as another process or
/// a writer outside the process lock would, until `held` has passed.
fn lock_wallet_for(path: &str, held: Duration) -> std::thread::JoinHandle<()> {
    let path = path.to_owned();
    let (locked, on_locked) = std::sync::mpsc::channel();
    let locker = std::thread::spawn(move || {
        let conn = rusqlite::Connection::open(&path).unwrap();
        conn.execute_batch("BEGIN IMMEDIATE").unwrap();
        locked.send(()).unwrap();
        std::thread::sleep(held);
        conn.execute_batch("ROLLBACK").unwrap();
    });
    on_locked.recv().unwrap();
    locker
}

/// A wallet locked past SQLite's busy timeout decides nothing about the
/// transaction: the wait outlasts the lock and authorizes the same signature,
/// and a lock that outlasts the wait is a retryable refusal, never a final
/// one that would discard the signature.
#[tokio::test(flavor = "multi_thread")]
async fn hardware_authority_waits_out_a_busy_wallet() {
    use crate::wallet::sync::hardware_authority::{await_authority_within, DispatchRefusal};

    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let path = wallet.path.clone();

    let locker = lock_wallet_for(&path, Duration::from_secs(3));
    let refusal = await_authority_within(&path, NETWORK, &tx, &[], TIP.into(), Duration::ZERO)
        .await
        .unwrap_err();
    assert!(
        matches!(refusal, DispatchRefusal::Unavailable(_)),
        "{refusal:?}"
    );
    assert!(refusal.is_retryable());
    locker.join().unwrap();

    let locker = lock_wallet_for(&path, Duration::from_secs(3));
    assert_eq!(
        await_authority_within(
            &path,
            NETWORK,
            &tx,
            &[],
            TIP.into(),
            Duration::from_secs(30)
        )
        .await,
        Ok(())
    );
    locker.join().unwrap();

    // Once the tip is known the caller must repeat its lookup after
    // contention. No request can leave on the old observation.
    let writer = rusqlite::Connection::open(&path).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE").unwrap();
    let sent = std::sync::atomic::AtomicUsize::new(0);
    let dispatch = || {
        crate::wallet::sync::hardware_authority::dispatch(
            &path,
            NETWORK,
            &tx,
            &[],
            TIP.into(),
            |_| async {
                sent.fetch_add(1, Ordering::SeqCst);
            },
        )
    };
    assert!(matches!(
        dispatch().await,
        Err(DispatchRefusal::Unavailable(_))
    ));
    assert_eq!(sent.load(Ordering::SeqCst), 0);
    writer.execute_batch("ROLLBACK").unwrap();
    dispatch().await.unwrap();
    assert_eq!(sent.load(Ordering::SeqCst), 1);
}

/// A private recovery settlement of many commits steps aside between them for
/// a hardware broadcast waiting to reserve the wallet, so the broadcast is
/// authorized within about one commit rather than timing out behind the
/// batch.
#[tokio::test(flavor = "multi_thread")]
async fn hardware_authority_reserves_between_settlement_commits() {
    use super::super::pir::SettlementGate;
    use crate::wallet::sync::hardware_authority::await_authority_within;
    use zakura_pir_client::transparent::WriteGate as _;

    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let path = wallet.path.clone();

    // Each commit holds the wallet's write lock for 400 ms; the gaps between
    // them are far shorter than SQLite's busy back-off.
    let stop = Arc::new(AtomicBool::new(false));
    let started = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let settling = std::thread::spawn({
        let (path, stop, started) = (path.clone(), stop.clone(), started.clone());
        move || {
            let conn = rusqlite::Connection::open(&path).unwrap();
            conn.busy_timeout(Duration::from_secs(10)).unwrap();
            let exit = || stop.load(Ordering::SeqCst);
            let mut gate = SettlementGate { should_exit: &exit };
            let mut commits = 0;
            while gate
                .write(|| {
                    conn.execute_batch("BEGIN IMMEDIATE").unwrap();
                    started.fetch_add(1, Ordering::SeqCst);
                    std::thread::sleep(Duration::from_millis(400));
                    conn.execute_batch("COMMIT").unwrap();
                })
                .is_ok()
            {
                commits += 1;
            }
            commits
        }
    });
    // The broadcast arrives while a commit holds the lock.
    while started.load(Ordering::SeqCst) == 0 {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }

    let started = std::time::Instant::now();
    assert_eq!(
        await_authority_within(
            &path,
            NETWORK,
            &tx,
            &[],
            TIP.into(),
            Duration::from_secs(30)
        )
        .await,
        Ok(())
    );
    let took = started.elapsed();
    stop.store(true, Ordering::SeqCst);
    assert!(settling.join().unwrap() >= 1);
    assert!(took < Duration::from_millis(1500), "{took:?}");
}

#[tokio::test]
async fn hardware_authority_cancellation_releases_writer_reservation() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    // The request never finishes leaving, so the reservation lasts until the
    // attempt ends; here, until it is cancelled.
    let mut dispatch = Box::pin(crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        TIP.into(),
        |_unsent| std::future::pending::<()>(),
    ));
    assert!(futures::poll!(&mut dispatch).is_pending());
    let other = rusqlite::Connection::open(&wallet.path).unwrap();
    other.busy_timeout(Duration::ZERO).unwrap();
    assert!(other
        .execute(
            "UPDATE tpir_meta SET policy_generation = policy_generation",
            []
        )
        .is_err());
    drop(dispatch);
    other
        .execute(
            "UPDATE tpir_meta SET policy_generation = policy_generation",
            [],
        )
        .unwrap();
}

#[tokio::test]
async fn hardware_authority_releases_the_reservation_once_the_request_has_left() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let mut dispatch = Box::pin(crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        TIP.into(),
        |dispatched| async move {
            dispatched.fire();
            std::future::pending::<()>().await
        },
    ));
    assert!(futures::poll!(&mut dispatch).is_pending());
    let other = rusqlite::Connection::open(&wallet.path).unwrap();
    other.busy_timeout(Duration::ZERO).unwrap();
    other
        .execute(
            "UPDATE tpir_meta SET policy_generation = policy_generation",
            [],
        )
        .unwrap();
    assert!(futures::poll!(&mut dispatch).is_pending());
}

#[tokio::test]
async fn hardware_authority_admits_only_existing_chained_outputs() {
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let parent = hardware_tx(vec![]);
    let child = hardware_tx(vec![OutPoint::new(*parent.txid().as_ref(), 0)]);
    assert_eq!(
        crate::wallet::sync::hardware_authority::dispatch(
            &wallet.path,
            NETWORK,
            &child,
            &[&parent],
            TIP.into(),
            |_| async { true },
        )
        .await
        .unwrap(),
        true
    );
    let invalid = hardware_tx(vec![OutPoint::new(*parent.txid().as_ref(), 1)]);
    assert!(crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &invalid,
        &[&parent],
        TIP.into(),
        |_| async { panic!("withheld") },
    )
    .await
    .is_err());
}

#[tokio::test]
async fn hardware_authority_withholds_the_real_send_transaction_rpc_when_stale() {
    use crate::wallet::sync_engine::{send_transaction_signalling, test_lwd::CapturingLwd};
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let mut raw = Vec::new();
    tx.write(&mut raw).unwrap();
    let lwd = CapturingLwd::start(Vec::new()).await;
    // The capturing service records transport requests; it does not relay or
    // validate the fixture's synthetic signatures. This checks the real RPC
    // future's polling boundary independently of PCZT proof/signature tests.
    let before = snapshot_for_hardware(&wallet);
    let _response = crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        TIP.into(),
        |dispatched| send_transaction_signalling(lwd.channel.clone(), &raw, dispatched),
    )
    .await
    .unwrap();
    assert_eq!(lwd.count("/SendTransaction"), 1);
    assert_eq!(snapshot_for_hardware(&wallet), before);
    wallet
        .db
        .update_chain_tip(BlockHeight::from_u32(TIP + 1))
        .unwrap();
    assert!(crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        (TIP + 1).into(),
        |dispatched| send_transaction_signalling(lwd.channel.clone(), &raw, dispatched),
    )
    .await
    .is_err());
    assert_eq!(
        lwd.count("/SendTransaction"),
        1,
        "stale authority never polls the RPC"
    );
}

#[tokio::test]
async fn hardware_authority_lets_writers_commit_while_the_response_is_pending() {
    use crate::wallet::{
        db::{open_wallet_raw_conn_with_timeout, with_wallet_db_write_lock},
        sync_engine::{send_transaction_signalling, test_lwd::CapturingLwd},
    };
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    run_required(&mut wallet, &source).await;
    let tx = hardware_tx(vec![receive(1, external(&wallet, 0), VALUE, 150).outpoint]);
    let mut raw = Vec::new();
    tx.write(&mut raw).unwrap();
    let (lwd, gate) = CapturingLwd::start_for_held_broadcast(u64::from(TIP)).await;
    let path = wallet.path.clone();
    let channel = lwd.channel.clone();
    let send = tokio::spawn(async move {
        crate::wallet::sync::hardware_authority::dispatch(
            &path,
            NETWORK,
            &tx,
            &[],
            TIP.into(),
            |dispatched| send_transaction_signalling(channel, &raw, dispatched),
        )
        .await
    });
    while lwd.count("/SendTransaction") == 0 {
        tokio::task::yield_now().await;
    }
    // The server holds its response. A sync-style writer, with sync's short
    // busy timeout, commits through the in-process write lock meanwhile.
    let path = wallet.path.clone();
    tokio::task::spawn_blocking(move || {
        with_wallet_db_write_lock("test.writer_during_broadcast", || {
            let conn = open_wallet_raw_conn_with_timeout(&path, SYNC_DB_BUSY_TIMEOUT).unwrap();
            conn.execute(
                "UPDATE tpir_meta SET policy_generation = policy_generation",
                [],
            )
            .unwrap();
        })
    })
    .await
    .unwrap();
    assert!(!send.is_finished(), "the response is still held");
    gate.notify_one();
    let response = send.await.unwrap().unwrap().unwrap();
    assert_eq!(response.error_code, 0);
    assert_eq!(lwd.count("/SendTransaction"), 1);
}

/// History of projected activity: discovery found the effects, not the
/// transactions, so a debit is shown as a provisional net amount.
#[tokio::test]
async fn projected_history_shows_a_known_debit_with_change_as_provisional() {
    use crate::wallet::sync::{get_transaction_history, TransactionFeeState};

    const CHANGE: u64 = 600_000;
    let mut wallet = wallet();
    let _mode = activate(&mut wallet).await;
    let source = funded_source(&wallet);
    let funding = receive(1, external(&wallet, 0), VALUE, 150);
    let change = derived(&wallet, TransparentKeyScope::INTERNAL, 0);
    source
        .spend(spend(3, &funding, 170))
        .receive(receive(3, change, CHANGE, 170));

    let RunOutcome::Finished(stats) = run_required(&mut wallet, &source).await else {
        panic!("recovery finishes");
    };
    assert_eq!(stats.promoted, 1);

    let history = get_transaction_history(&wallet.path, NETWORK, None, &wallet.uuid).unwrap();
    let rows = |tag: u8| {
        let txid = hex::encode([tag; 32]);
        history
            .iter()
            .filter(|tx| tx.txid_hex == txid)
            .collect::<Vec<_>>()
    };

    let received = rows(1);
    assert_eq!(received.len(), 1);
    assert_eq!(received[0].tx_kind, "received");
    assert_eq!(received[0].display_amount, VALUE);
    assert_eq!(received[0].fee_state, TransactionFeeState::NotApplicable);
    assert!(received[0].details_complete);
    assert!(!received[0].provisional);

    // The change is not a receive, and the debit is not a payment amount.
    let sent = rows(3);
    assert_eq!(sent.len(), 1, "one row for the debit, none for its change");
    assert_eq!(sent[0].tx_kind, "sent");
    assert_eq!(sent[0].display_amount, VALUE - CHANGE);
    assert_eq!(sent[0].display_pool, "unknown");
    assert_eq!(sent[0].fee_state, TransactionFeeState::Unknown);
    assert_eq!(sent[0].fee, 0);
    assert!(!sent[0].details_complete);
    assert!(sent[0].provisional);

    let detail = crate::wallet::sync::get_transaction_detail(
        &wallet.path,
        NETWORK,
        &wallet.uuid,
        &sent[0].txid_hex,
        "sent",
    )
    .unwrap();
    assert!(!detail.details_complete);
    assert!(detail.provisional);
    assert_eq!(detail.primary_address, None, "no recipient is invented");
}

#[tokio::test]
async fn public_hardware_retry_of_own_stored_spend_reaches_submission() {
    use crate::wallet::sync_engine::{send_transaction_signalling, test_lwd::CapturingLwd};
    use transparent::bundle::TxOut;
    use zcash_client_backend::data_api::wallet::decrypt_and_store_transaction;
    use zcash_client_backend::wallet::WalletTransparentOutput;
    let mut wallet = wallet();
    wallet
        .db
        .update_chain_tip(BlockHeight::from_u32(TIP))
        .unwrap();
    let address = external(&wallet, 0);
    let funded = OutPoint::new([0x31; 32], 0);
    let output = WalletTransparentOutput::from_parts(
        funded.clone(),
        TxOut::new(Zatoshis::const_from_u64(VALUE), address.script().into()),
        Some(BlockHeight::from_u32(150)),
        Some(wallet.account),
        Some(TransparentKeyScope::EXTERNAL),
        None,
    )
    .unwrap();
    wallet.db.put_received_transparent_utxo(&output).unwrap();
    let tx = hardware_tx(vec![funded]);
    let mut raw = Vec::new();
    tx.write(&mut raw).unwrap();
    let lwd = CapturingLwd::start(Vec::new()).await;
    let _ambiguous_send = crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        TIP.into(),
        |dispatched| send_transaction_signalling(lwd.channel.clone(), &raw, dispatched),
    )
    .await
    .unwrap();
    assert_eq!(lwd.count("/SendTransaction"), 1);
    // The real post-broadcast fallback store links this transaction's own spend.
    decrypt_and_store_transaction(&NETWORK, &mut wallet.db, &tx, None).unwrap();
    let spend_count: u32 = rusqlite::Connection::open(&wallet.path).unwrap().query_row(
        "SELECT COUNT(*) FROM transparent_received_output_spends s JOIN transactions t ON t.id_tx=s.transaction_id WHERE t.txid=?1",
        [tx.txid().as_ref()], |r| r.get(0),
    ).unwrap();
    assert_eq!(spend_count, 1);
    // Retry the same signed bytes as Ledger outbox startup recovery does.
    let retry = crate::wallet::sync::hardware_authority::dispatch(
        &wallet.path,
        NETWORK,
        &tx,
        &[],
        TIP.into(),
        |dispatched| send_transaction_signalling(lwd.channel.clone(), &raw, dispatched),
    )
    .await;
    assert!(retry.is_ok(), "{retry:?}");
    assert_eq!(lwd.count("/SendTransaction"), 2);
}

/// A hardware round kept through chain-style storage, as every hardware TEX
/// pair is under the private policy, has what the private status lane needs
/// to wait for its record instead of failing the sync: a creation bound, and
/// stored bytes that still read back with their expiry while it is unmined.
#[test]
fn a_fallback_stored_hardware_round_can_wait_for_private_status() {
    use transparent::bundle::TxOut;
    use zcash_client_backend::data_api::status::{
        TransactionStatusMode, TransactionStatusRead, TransactionStatusWork,
    };
    use zcash_client_backend::data_api::wallet::decrypt_and_store_transaction;
    use zcash_client_backend::wallet::WalletTransparentOutput;
    let mut wallet = wallet();
    wallet
        .db
        .update_chain_tip(BlockHeight::from_u32(TIP))
        .unwrap();
    let funded = OutPoint::new([0x51; 32], 0);
    let output = WalletTransparentOutput::from_parts(
        funded.clone(),
        TxOut::new(
            Zatoshis::const_from_u64(VALUE),
            external(&wallet, 0).script().into(),
        ),
        Some(BlockHeight::from_u32(150)),
        Some(wallet.account),
        Some(TransparentKeyScope::EXTERNAL),
        None,
    )
    .unwrap();
    wallet.db.put_received_transparent_utxo(&output).unwrap();
    let tx = hardware_tx(vec![funded]);
    wallet.db.set_status_mode(TransactionStatusMode::Private);
    let bound = |db: &crate::wallet::db::WalletDatabase| {
        db.transaction_status_work()
            .unwrap()
            .into_iter()
            .find(|work| work.txid() == tx.txid())
            .map(|work| match work {
                TransactionStatusWork::Private(request) => request.earliest_possible_inclusion(),
                TransactionStatusWork::Public(_) => panic!("status work is private"),
            })
    };

    decrypt_and_store_transaction(&NETWORK, &mut wallet.db, &tx, None).unwrap();
    assert_eq!(bound(&wallet.db), Some(None), "queued without a bound");
    crate::wallet::sync::record_creation_of_fallback_round(&mut wallet.db, &NETWORK, &tx).unwrap();
    assert!(matches!(bound(&wallet.db), Some(Some(_))), "now bounded");
    let stored = wallet.db.get_transaction(tx.txid()).unwrap().unwrap();
    assert_eq!(stored.expiry_height(), tx.expiry_height());
}

/// A Public-mode hardware TEX send dispatches leg 1 from a wallet UTXO and
/// leg 2 from leg 1's ephemeral output, which exists only in `earlier`. An
/// input the wallet never received is withheld in Public mode too; the
/// Speculos TEX fixture once spent such an input.
#[tokio::test]
async fn public_hardware_tex_legs_dispatch_and_unknown_inputs_are_withheld() {
    use transparent::bundle::TxOut;
    use zcash_client_backend::wallet::WalletTransparentOutput;
    let mut wallet = wallet();
    wallet
        .db
        .update_chain_tip(BlockHeight::from_u32(TIP))
        .unwrap();
    let funded = OutPoint::new([0x41; 32], 0);
    let output = WalletTransparentOutput::from_parts(
        funded.clone(),
        TxOut::new(
            Zatoshis::const_from_u64(VALUE),
            external(&wallet, 0).script().into(),
        ),
        Some(BlockHeight::from_u32(150)),
        Some(wallet.account),
        Some(TransparentKeyScope::EXTERNAL),
        None,
    )
    .unwrap();
    wallet.db.put_received_transparent_utxo(&output).unwrap();
    let leg_1 = hardware_tx(vec![funded]);
    let leg_2 = hardware_tx(vec![OutPoint::new(*leg_1.txid().as_ref(), 0)]);
    async fn dispatch(
        path: &str,
        tx: &zcash_primitives::transaction::Transaction,
        earlier: &[&zcash_primitives::transaction::Transaction],
    ) -> Result<bool, String> {
        crate::wallet::sync::hardware_authority::dispatch(
            path,
            NETWORK,
            tx,
            earlier,
            TIP.into(),
            |_| async { true },
        )
        .await
        .map_err(String::from)
    }
    assert_eq!(dispatch(&wallet.path, &leg_1, &[]).await, Ok(true));
    assert_eq!(dispatch(&wallet.path, &leg_2, &[&leg_1]).await, Ok(true));

    let unknown = hardware_tx(vec![OutPoint::new([2; 32], 0)]);
    let error = dispatch(&wallet.path, &unknown, &[]).await.unwrap_err();
    assert!(error.contains("an input is not a wallet output"), "{error}");
}
