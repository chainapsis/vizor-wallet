use super::super::migration;
use super::*;

use std::cell::{Cell, RefCell};

use incrementalmerkletree::Position;
use rusqlite::{params, Connection};
use shardtree::store::ShardStore;
use transparent::bundle::{OutPoint, TxOut};
use zcash_client_backend::{data_api::WalletWrite, wallet::WalletTransparentOutput};
use zcash_keys::keys::{ReceiverRequirement, UnifiedSpendingKey};
use zcash_protocol::consensus::BlockHeight;

const MIGRATION_TEST_ACCOUNT: &str = "account-1";
const MIGRATION_TEST_PASSWORD: &[u8] = b"correct horse battery staple";
const MIGRATION_TEST_SALT: &str = "AQIDBAUGBwgJCgsMDQ4PEA==";

#[test]
fn gift_card_batch_request_accepts_fifty_distinct_payments() {
    let payments: Vec<_> = (1..=50)
        .map(|index| (gift_card_batch_address(index), 20_000))
        .collect();
    let request = build_payment_link_batch_request(&payments).unwrap();
    assert_eq!(request.payments().len(), 50);
    assert!(build_payment_link_batch_request(&payments[..1]).is_err());
    assert!(build_payment_link_batch_request(
        &[
            payments.clone(),
            vec![(gift_card_batch_address(51), 20_000)]
        ]
        .concat()
    )
    .is_err());
    let duplicate = vec![payments[0].clone(), payments[0].clone()];
    assert!(build_payment_link_batch_request(&duplicate).is_err());
}

#[test]
fn gift_card_batch_request_rejects_transparent_only_recipients() {
    let network = WalletNetwork::Main;
    let sapling = {
        let esk = sapling_crypto::zip32::ExtendedSpendingKey::master(&[9u8; 32]);
        Address::from(esk.default_address().1)
            .to_zcash_address(&network)
            .to_string()
    };
    assert!(build_payment_link_batch_request(&[
        (gift_card_batch_address(1), 20_000),
        (sapling, 20_000),
    ])
    .is_ok());

    for transparent in [
        Address::Transparent(taddr(2)),
        Address::Transparent(TransparentAddress::ScriptHash([2; 20])),
        Address::Tex([2; 20]),
    ] {
        let error = build_payment_link_batch_request(&[
            (gift_card_batch_address(1), 20_000),
            (transparent.to_zcash_address(&network).to_string(), 20_000),
        ])
        .unwrap_err();
        assert_eq!(error, "Gift Card batch address has no shielded receiver");
        // Card addresses are generated shielded; this is not a user-facing
        // batch rejection.
        assert!(!error.contains(PAYMENT_LINK_BATCH_REJECTION_PREFIX));
    }
}

fn resubmit_test_transaction(
    prevout_txid: [u8; 32],
    output_value: u64,
) -> super::super::transactions::ResubmittableTx {
    resubmit_test_transaction_for_branch(prevout_txid, output_value, consensus::BranchId::Nu5)
}

fn resubmit_test_transaction_for_branch(
    prevout_txid: [u8; 32],
    output_value: u64,
    branch: consensus::BranchId,
) -> super::super::transactions::ResubmittableTx {
    use transparent::{
        address::Script,
        bundle::{Authorized as TransparentAuthorized, Bundle, TxIn, TxOut},
    };
    use zcash_primitives::transaction::{Authorized, TransactionData};

    let transparent_bundle = Bundle {
        vin: vec![TxIn::from_parts(
            OutPoint::new(prevout_txid, 0),
            Script::default(),
            u32::MAX,
        )],
        vout: vec![TxOut::new(
            zcash_protocol::value::Zatoshis::from_u64(output_value).unwrap(),
            Script::default(),
        )],
        authorization: TransparentAuthorized,
    };
    let transaction = TransactionData::<Authorized>::from_parts(
        TxVersion::V5,
        branch,
        0,
        BlockHeight::from_u32(3_685_100),
        Some(transparent_bundle),
        None,
        None,
        None,
    )
    .freeze()
    .unwrap();
    let mut raw_tx = Vec::new();
    transaction.write(&mut raw_tx).unwrap();
    super::super::transactions::ResubmittableTx {
        txid_bytes: transaction.txid().as_ref().to_vec(),
        raw_tx,
        expiry_height: 3_685_100,
    }
}

#[tokio::test]
async fn cancellation_during_branch_lookup_stops_resubmission() {
    let _route = crate::network_privacy::test_route_policy::lock_route_policy();
    for cancel_on in [1, 2] {
        // This server refuses submission, so the second check guards the retry.
        let server =
            sync_engine::test_lwd::CapturingLwd::start_with(vec![], 3_685_010, |_| {}).await;
        let tx = resubmit_test_transaction_for_branch([7; 32], 20_000, consensus::BranchId::Nu8);
        let stats = resubmit_transactions(
            WalletNetwork::Main,
            &server.url,
            &mut server.client.clone(),
            3_685_010,
            vec![tx],
            || server.count("/GetLightdInfo") >= cancel_on,
        )
        .await;
        assert_eq!(server.count("/GetLightdInfo"), cancel_on);
        assert_eq!(server.count("/SendTransaction"), cancel_on - 1);
        assert_eq!((stats.succeeded, stats.failed), (0, cancel_on - 1));
    }
}

#[test]
fn resubmit_orders_transparent_parent_before_child() {
    let parent = resubmit_test_transaction([0x11; 32], 10_000);
    let child = resubmit_test_transaction(parent.txid_bytes.clone().try_into().unwrap(), 9_000);
    let parent_txid = parent.txid_bytes.clone();
    let child_txid = child.txid_bytes.clone();

    let ordered = order_resubmittable_transactions(vec![child, parent]);

    assert_eq!(ordered[0].tx.txid_bytes, parent_txid);
    assert_eq!(ordered[1].tx.txid_bytes, child_txid);
    assert_eq!(ordered[1].parent_txids, vec![parent_txid]);
}

#[test]
fn resubmit_defers_child_when_parent_failed_this_pass() {
    let parent = resubmit_test_transaction([0x22; 32], 10_000);
    let child = resubmit_test_transaction(parent.txid_bytes.clone().try_into().unwrap(), 9_000);
    let ordered = order_resubmittable_transactions(vec![child, parent]);
    let mut succeeded = HashSet::new();

    assert!(resubmit_dependencies_succeeded(&ordered[0], &succeeded));
    // Simulate both parent RPC attempts failing: its txid is never inserted.
    assert!(!resubmit_dependencies_succeeded(&ordered[1], &succeeded));

    succeeded.insert(ordered[0].tx.txid_bytes.clone());
    assert!(resubmit_dependencies_succeeded(&ordered[1], &succeeded));
}

#[test]
fn resubmit_ordering_isolates_a_malformed_candidate() {
    let parent = resubmit_test_transaction([0x33; 32], 10_000);
    let child = resubmit_test_transaction(parent.txid_bytes.clone().try_into().unwrap(), 9_000);
    let parent_txid = parent.txid_bytes.clone();
    let child_txid = child.txid_bytes.clone();
    let malformed = super::super::transactions::ResubmittableTx {
        txid_bytes: vec![0x44; 32],
        raw_tx: vec![0xff],
        expiry_height: 1_000_000,
    };

    let ordered = order_resubmittable_transactions(vec![child, malformed, parent]);
    let parent_index = ordered
        .iter()
        .position(|candidate| candidate.tx.txid_bytes == parent_txid)
        .unwrap();
    let child_index = ordered
        .iter()
        .position(|candidate| candidate.tx.txid_bytes == child_txid)
        .unwrap();

    assert_eq!(ordered.len(), 3);
    assert!(parent_index < child_index);
}

#[test]
fn draftless_denomination_request_replays_approved_targets() {
    let approved_schedule = vec![
        migration::MigrationScheduleEntry {
            part_index: Some(1),
            value_zatoshi: 5_000,
            block_offset: 4,
            blocks_per_reference_block: 1,
        },
        migration::MigrationScheduleEntry {
            part_index: Some(0),
            value_zatoshi: 5_000,
            block_offset: 8,
            blocks_per_reference_block: 1,
        },
    ];

    assert_eq!(
        migration_target_values_for_request(None, Some(&approved_schedule)).unwrap(),
        Some(vec![5_000, 5_000]),
    );
}

#[test]
fn draft_replay_uses_persisted_targets_instead_of_legacy_schedule_order() {
    let draft = migration::ActiveRun {
        run_id: "run-1".to_string(),
        phase: migration::PHASE_AWAITING_PREPARATION.to_string(),
        target_values_zatoshi: vec![5_000, 2_000, 2_000, 1_000],
        last_error: None,
    };
    let legacy_schedule = vec![
        migration::MigrationScheduleEntry {
            part_index: None,
            value_zatoshi: 2_000,
            block_offset: 4,
            blocks_per_reference_block: 1,
        },
        migration::MigrationScheduleEntry {
            part_index: None,
            value_zatoshi: 5_000,
            block_offset: 8,
            blocks_per_reference_block: 1,
        },
        migration::MigrationScheduleEntry {
            part_index: None,
            value_zatoshi: 2_000,
            block_offset: 12,
            blocks_per_reference_block: 1,
        },
        migration::MigrationScheduleEntry {
            part_index: None,
            value_zatoshi: 1_000,
            block_offset: 16,
            blocks_per_reference_block: 1,
        },
    ];

    assert_eq!(
        migration_target_values_for_request(Some(&draft), Some(&legacy_schedule)).unwrap(),
        Some(draft.target_values_zatoshi)
    );
}

#[test]
fn migration_stop_discards_only_what_local_scanning_proves_dead() {
    use MigrationStopDisposition::{Block, Discard, Tracked};

    assert_eq!(classify_migration_stop_candidate(true, 200, None), Tracked);
    assert_eq!(classify_migration_stop_candidate(true, 0, None), Tracked);
    assert_eq!(
        classify_migration_stop_candidate(false, 200, Some(200)),
        Discard
    );
    assert_eq!(
        classify_migration_stop_candidate(false, 200, Some(201)),
        Discard
    );
    assert_eq!(
        classify_migration_stop_candidate(false, 200, Some(199)),
        Block
    );
    assert_eq!(classify_migration_stop_candidate(false, 200, None), Block);
    // Zero is the legacy no-expiry sentinel and never proves absence.
    assert_eq!(
        classify_migration_stop_candidate(false, 0, Some(u32::MAX)),
        Block
    );
}

#[test]
fn stored_migration_transaction_holds_inputs_only_while_unexpired() {
    use migration::stop_evidence_holds_inputs as holds;

    // Scanning alone records no expiry, so it never holds the inputs.
    assert!(!holds(true, false, 200, Some(100)));
    assert!(!holds(true, false, 0, Some(100)));
    // A stored, mined transaction holds them whatever the expiry.
    assert!(holds(true, true, 200, Some(500)));
    // Stored bytes hold them only while the wallet counts it unexpired.
    assert!(holds(false, true, 200, Some(199)));
    assert!(holds(false, true, 0, Some(500)));
    assert!(!holds(false, true, 200, Some(200)));
    assert!(!holds(false, true, 200, None));
    assert!(!holds(false, false, 200, Some(100)));
}

/// Every upgrade through NU6.3 active from height 1; NU7 at `nu7`, if any.
#[derive(Clone, Copy, Debug)]
struct ExpiryTestNetwork {
    nu7: Option<u32>,
}

impl Parameters for ExpiryTestNetwork {
    fn network_type(&self) -> zcash_protocol::consensus::NetworkType {
        zcash_protocol::consensus::NetworkType::Test
    }

    fn activation_height(
        &self,
        nu: zcash_protocol::consensus::NetworkUpgrade,
    ) -> Option<BlockHeight> {
        match nu {
            zcash_protocol::consensus::NetworkUpgrade::Nu7 => self.nu7.map(BlockHeight::from_u32),
            zcash_protocol::consensus::NetworkUpgrade::Nu8
            | zcash_protocol::consensus::NetworkUpgrade::Nu9 => None,
            _ => Some(BlockHeight::from_u32(1)),
        }
    }
}

const PRE_NU7: ExpiryTestNetwork = ExpiryTestNetwork { nu7: None };

#[test]
fn send_proposal_expires_at_its_lock_boundary() {
    let min_target = BlockHeight::from_u32(1_000);
    assert!(!send_proposal_is_expired(
        &PRE_NU7,
        min_target,
        BlockHeight::from_u32(1_039)
    ));
    assert!(send_proposal_is_expired(
        &PRE_NU7,
        min_target,
        BlockHeight::from_u32(1_040)
    ));
    assert!(send_proposal_is_expired(
        &PRE_NU7,
        min_target,
        BlockHeight::from_u32(1_041)
    ));
}

#[test]
fn live_tip_extends_expiry_without_reviving_expired_proposal() {
    let min_target = BlockHeight::from_u32(100);
    assert_eq!(
        send_expiry_height_for_live_tip(&PRE_NU7, min_target, 110).unwrap(),
        BlockHeight::from_u32(151),
    );
    assert!(send_expiry_height_for_live_tip(&PRE_NU7, min_target, 139)
        .unwrap_err()
        .contains("expired against the live chain tip"));
}

#[test]
fn pending_upgrade_checks_live_and_wallet_targets_before_sending_or_shielding() {
    let network = WalletNetwork::Main;
    let tip = 3_676_059;
    // At tip + 1, a NU7 transaction expires on the last pre-upgrade block.
    let pending = sync_engine::PendingUpgrade::for_test(network, tip, tip + 122);
    let resolved = sync_engine::ResolvedSendNetwork {
        payment: consensus::BranchId::Nu7.into(),
        network: crate::wallet::network::RuntimeNetwork::from_base(network),
        tip_height: tip,
        skipped_pending: Some(pending),
    };
    for target in [tip - 1, tip + 1] {
        assert!(send_precedes_upgrade(network, target.into(), pending));
        assert_eq!(
            checked_internal_transfer_expiry(resolved, target.into()).unwrap(),
            (tip + 121).into()
        );
    }
    let temp = tempfile::tempdir().unwrap();
    let path = temp.path().join("wallet.db");
    let path = path.to_str().unwrap();
    crate::wallet::keys::ensure_db_initialized(path, network).unwrap();
    assert!(!shielding_precedes_upgrade(path, network, pending));
    seed_chain_tip(path, tip);
    assert!(shielding_precedes_upgrade(path, network, pending));
    seed_chain_tip(path, tip + 1);
    assert!(!shielding_precedes_upgrade(path, network, pending));

    // A wallet one block ahead cannot extend the shortcut into the upgrade.
    assert!(!send_precedes_upgrade(network, (tip + 2).into(), pending));
    assert_eq!(
        checked_internal_transfer_expiry(resolved, (tip + 2).into()).unwrap_err(),
        network_upgrade::SEND_HOLD_MESSAGE
    );
    // A stale proposal must use the live target for its expiry.
    let closer = sync_engine::PendingUpgrade::for_test(network, tip, tip + 121);
    assert!(!send_precedes_upgrade(network, (tip - 1).into(), closer));
}

#[test]
fn nu7_triples_the_default_expiry_delta() {
    let network = ExpiryTestNetwork { nu7: Some(1_000) };
    assert_eq!(
        send_expiry_height_for_target(&network, BlockHeight::from_u32(1_000)),
        BlockHeight::from_u32(1_120),
    );
    assert!(!send_proposal_is_expired(
        &network,
        BlockHeight::from_u32(1_000),
        BlockHeight::from_u32(1_119)
    ));
    assert_eq!(
        send_expiry_height_for_live_tip(&network, BlockHeight::from_u32(1_000), 1_100).unwrap(),
        BlockHeight::from_u32(1_221),
    );
    assert_eq!(
        shielding_expiry_for_proposal(&network, BlockHeight::from_u32(1_000), 1_100).unwrap(),
        BlockHeight::from_u32(1_221),
    );
}

#[test]
fn pre_activation_expiry_stops_before_the_next_upgrade() {
    let network = ExpiryTestNetwork { nu7: Some(1_020) };
    // A transaction signed for the pre-NU7 branch cannot be mined from 1,020.
    assert_eq!(
        send_expiry_height_for_target(&network, BlockHeight::from_u32(1_000)),
        BlockHeight::from_u32(1_019),
    );
    assert_eq!(
        send_expiry_height_for_target(&network, BlockHeight::from_u32(1_019)),
        BlockHeight::from_u32(1_019),
    );
    // Far enough before activation the default delta applies unchanged.
    assert_eq!(
        send_expiry_height_for_target(&network, BlockHeight::from_u32(900)),
        BlockHeight::from_u32(940),
    );
    // A proposal made before activation cannot be revived after it.
    assert!(send_proposal_is_expired(
        &network,
        BlockHeight::from_u32(1_000),
        BlockHeight::from_u32(1_020)
    ));
    assert!(
        send_expiry_height_for_live_tip(&network, BlockHeight::from_u32(1_000), 1_019)
            .unwrap_err()
            .contains("expired against the live chain tip")
    );
    // Cut short by the upgrade: a new proposal would be held as well.
    assert_eq!(
        send_expiry_height_for_live_tip(&network, BlockHeight::from_u32(1_000), 1_018).unwrap_err(),
        network_upgrade::SEND_HOLD_MESSAGE
    );
}

#[test]
fn sends_nodes_would_reject_as_expiring_soon_are_refused_before_the_upgrade() {
    let network = ExpiryTestNetwork { nu7: Some(1_020) };
    // Expiry 1,019 leaves the three blocks nodes require from 1,016.
    assert!(ensure_send_outside_upgrade_edge(&network, BlockHeight::from_u32(1_016)).is_ok());
    for target in [1_017, 1_019] {
        assert_eq!(
            ensure_send_outside_upgrade_edge(&network, BlockHeight::from_u32(target)).unwrap_err(),
            network_upgrade::SEND_HOLD_MESSAGE
        );
    }
    assert!(ensure_send_outside_upgrade_edge(&network, BlockHeight::from_u32(1_020)).is_ok());
    assert_eq!(
        send_expiry_height_for_live_tip(&network, BlockHeight::from_u32(1_000), 1_016).unwrap_err(),
        network_upgrade::SEND_HOLD_MESSAGE
    );
}

/// Every send check at each tip around an upgrade at 1,020.
#[test]
fn send_checks_by_tip_around_the_upgrade() {
    let network = ExpiryTestNetwork { nu7: Some(1_020) };
    let hold = network_upgrade::SEND_HOLD_MESSAGE;
    // A proposal reviewed at tip 1,014 and executed at each later tip.
    let reviewed_target = BlockHeight::from_u32(1_015);
    for (tip, new_send, execute, shield) in [
        (1_014, Ok(()), Ok(1_019), Ok(1_019)),
        (1_015, Ok(()), Ok(1_019), Ok(1_019)),
        (1_016, Err(hold), Err(hold), Err(hold)),
        (1_017, Err(hold), Err(hold), Err(hold)),
        (1_018, Err(hold), Err(hold), Err(hold)),
        // The next block is NU7: new sends target it, old proposals expired.
        (1_019, Ok(()), Err("expired"), Err(hold)),
        (1_020, Ok(()), Err("expired"), Ok(1_141)),
    ] {
        let target = BlockHeight::from_u32(tip + 1);
        assert_eq!(
            ensure_send_outside_upgrade_edge(&network, target).map_err(|e| e.contains(hold)),
            new_send.map_err(|_| true),
            "new send at tip {tip}"
        );
        let executed = send_expiry_height_for_live_tip(&network, reviewed_target, tip);
        match execute {
            Ok(expiry) => assert_eq!(executed, Ok(BlockHeight::from_u32(expiry)), "tip {tip}"),
            Err(expected) => assert!(
                executed.as_ref().unwrap_err().contains(expected),
                "execute at tip {tip}: {executed:?}"
            ),
        }
        // The wallet trails the live tip by a block.
        let shielded = shielding_expiry_for_proposal(&network, BlockHeight::from_u32(tip), tip);
        match shield {
            Ok(expiry) => assert_eq!(shielded, Ok(BlockHeight::from_u32(expiry)), "tip {tip}"),
            Err(expected) => assert_eq!(shielded.unwrap_err(), expected, "shield at tip {tip}"),
        }
    }
}

#[test]
fn upgrade_hold_heights_match_the_send_and_migration_refusals() {
    for network in [WalletNetwork::Main, WalletNetwork::Test] {
        check_upgrade_holds(network);
    }
}

fn check_upgrade_holds(network: WalletNetwork) {
    let activation = network
        .activation_height(consensus::NetworkUpgrade::Nu8)
        .map(u32::from)
        .unwrap();
    let window = network_upgrade::hold_heights(&network, activation - 30).unwrap();
    assert_eq!(window.migration_hold_from_tip, activation - 11);
    assert_eq!(window.send_hold_from_tip, activation - 4);
    assert!(window.holds_migrations_at(activation - 1));
    assert!(!window.holds_migrations_at(activation));
    let old_target = BlockHeight::from_u32(activation - 5);
    assert_eq!(
        send_expiry_height_for_live_tip(&network, old_target, activation - 5).unwrap(),
        BlockHeight::from_u32(activation - 1)
    );
    assert!(send_expiry_height_for_live_tip(&network, old_target, activation - 1).is_err());
    for tip in activation - 30..activation + 5 {
        let heights = network_upgrade::hold_heights(&network, tip);
        let before_upgrade = |from: fn(&network_upgrade::HoldHeights) -> u32| {
            heights.is_some_and(|heights| {
                tip >= from(&heights) && tip + 1 < heights.next_activation_height
            })
        };
        assert_eq!(
            before_upgrade(|heights| heights.send_hold_from_tip),
            ensure_send_outside_upgrade_edge(&network, BlockHeight::from_u32(tip + 1)).is_err(),
            "send hold at tip {tip}"
        );
        assert_eq!(
            before_upgrade(|heights| heights.migration_hold_from_tip),
            network_upgrade::holds_transaction(&network, tip + 1, tip),
            "migration hold at tip {tip}"
        );
    }
    assert_eq!(
        network_upgrade::hold_heights(&network, activation - 1).map(|h| h.next_activation_height),
        Some(activation)
    );
    assert_eq!(
        network_upgrade::hold_heights(&network, activation).map(|h| h.next_activation_height),
        None
    );
}

#[test]
fn shielding_is_refused_when_the_live_tip_reaches_the_upgrade_edge() {
    let network = ExpiryTestNetwork { nu7: Some(1_020) };
    // The wallet trails the live tip by a block in each case.
    assert_eq!(
        shielding_expiry_for_proposal(&network, BlockHeight::from_u32(1_015), 1_015).unwrap(),
        BlockHeight::from_u32(1_019)
    );
    for (wallet_target, live_tip) in [(1_016, 1_016), (1_019, 1_019)] {
        assert_eq!(
            shielding_expiry_for_proposal(&network, BlockHeight::from_u32(wallet_target), live_tip)
                .unwrap_err(),
            network_upgrade::SEND_HOLD_MESSAGE
        );
    }
    assert_eq!(
        shielding_expiry_for_proposal(&network, BlockHeight::from_u32(1_100), 1_100).unwrap(),
        BlockHeight::from_u32(1_221)
    );
}

#[test]
fn immediate_migration_lock_matches_zip318_transaction_expiry() {
    for target_height in [0, 3_428_143, 3_455_999, 3_456_000] {
        let target_height = BlockHeight::from_u32(target_height);
        assert_eq!(
            immediate_migration_lock_expiry(WalletNetwork::Main, target_height).unwrap(),
            BlockHeight::from_u32(
                migration::zip318_canonical_migration_expiry_height(
                    &WalletNetwork::Main,
                    u32::from(target_height)
                )
                .unwrap()
            )
        );
        assert!(
            immediate_migration_lock_expiry(WalletNetwork::Main, target_height).unwrap()
                > target_height
                    + zcash_primitives::transaction::builder::PRE_NU7_DEFAULT_TX_EXPIRY_DELTA
        );
    }
}

#[test]
fn immediate_migration_marks_restart_retention_before_broadcast() {
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_str().unwrap();
    let owner = LockOwner::new([7; 32]);
    let output = OutputRef::new(TxId::from_bytes([9; 32]), PoolType::ORCHARD, 0);
    super::super::proposal_locks::persist(
        db_path,
        owner,
        std::slice::from_ref(&output),
        BlockHeight::from_u32(100),
    )
    .unwrap();

    {
        let mut input_lock =
            ImmediateMigrationInputLock::new(db_path, WalletNetwork::Regtest, owner, vec![output]);
        input_lock.mark_broadcast_started().unwrap();
        assert!(input_lock.retain_on_drop);
    }

    let conn = Connection::open(db_path).unwrap();
    let retained: bool = conn
        .query_row(
            "SELECT retain_until_expiry
             FROM vizor_send_proposal_locks
             WHERE owner = ?1",
            params![owner.as_bytes().as_slice()],
            |row| row.get(0),
        )
        .unwrap();
    assert!(retained);
}

#[test]
fn immediate_migration_plan_ignores_zero_value_orchard_notes() {
    let target_height = BlockHeight::from_u32(500);
    let with_padding = immediate_migration_plan_for_values(
        WalletNetwork::Regtest,
        target_height,
        [0, 100_000, 0, 200_000, 0],
    )
    .unwrap()
    .unwrap();
    let without_padding = immediate_migration_plan_for_values(
        WalletNetwork::Regtest,
        target_height,
        [100_000, 200_000],
    )
    .unwrap()
    .unwrap();

    assert_eq!(with_padding, without_padding);
    assert_eq!(with_padding.total_input_zatoshi, 300_000);
    assert_eq!(with_padding.input_note_count, 2);
    assert_eq!(
        with_padding.migrated_zatoshi + with_padding.fee_zatoshi,
        with_padding.total_input_zatoshi
    );
    assert!(
        immediate_migration_plan_for_values(WalletNetwork::Regtest, target_height, [0, 0, 0],)
            .unwrap()
            .is_none()
    );
}

#[test]
fn immediate_migration_batches_software_keystone_and_ledger_inputs() {
    use super::super::{pczt, tx_limits, vault_send::tests::fund_orchard_account};
    use crate::wallet::{
        keys::HardwareSignerKind::{Keystone, Ledger},
        keystone, ledger,
    };

    let network = WalletNetwork::Test;
    for (signer, expected) in [(None, 63), (Some(Keystone), 28), (Some(Ledger), 32)] {
        assert_eq!(
            tx_limits::immediate_orchard_input_limit(false, signer),
            expected
        );
        assert_eq!(
            tx_limits::immediate_orchard_input_limit(true, signer),
            expected.min(31)
        );
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        // Smallest first, with dust below the marginal fee.
        let mut values = vec![1, 500_000];
        values.extend(std::iter::repeat_n(1_000_000, expected));
        let uuid = fund_orchard_account(path, signer, &values);
        let review = || {
            get_orchard_migration_immediate_plan(path, network, &uuid)
                .unwrap()
                .unwrap()
        };
        let plan = review();
        assert_eq!(plan.input_note_count as usize, expected);
        assert_eq!(plan.total_input_zatoshi, expected as u64 * 1_000_000);
        let built = build_orchard_migration_immediate_pczt(path, network, &uuid, plan).unwrap();
        assert_eq!(built.orchard_spend_action_indices.len(), expected);
        assert_eq!(
            built.fee_zatoshi + built.migrated_zatoshi,
            plan.total_input_zatoshi
        );
        match signer {
            Some(Keystone) => {
                let id = new_keystone_migration_request_id("immediate");
                let message = keystone::ZcashBatchMessageInput {
                    id: format!("{id}-transaction"),
                    pczt_bytes: pczt::redact_pczt_for_batch_signer(&built.base_pczt).unwrap(),
                    expected_signature_count: plan.input_note_count,
                };
                assert_eq!(
                    keystone::zcash_sign_batch_round_message_counts(&id, &[message], 1).unwrap(),
                    [1]
                );
            }
            Some(Ledger) => {
                let bytes = pczt::redact_pczt_for_signer(&built.base_pczt).unwrap();
                ledger::build_pczt_signing_plan(&bytes, ledger::LedgerAppSupport::NEWEST).unwrap();
            }
            None => {}
            _ => unreachable!(),
        }
        let remainder = review();
        // The one-zatoshi note replaces padding in this two-input batch.
        assert_eq!(remainder.total_input_zatoshi, 500_001);
        assert_eq!(remainder.input_note_count, 2);
        let phase = |spendable, pending| {
            migration::migration_status(
                path,
                network,
                &uuid,
                remainder.total_input_zatoshi,
                0,
                spendable,
                pending,
            )
            .unwrap()
            .phase
        };
        // The first batch's Ironwood can be pending, spendable or already spent.
        let output = plan.migrated_zatoshi;
        assert_eq!(
            [(0, output), (output, 0), (0, 0)].map(|(s, p)| phase(s, p)),
            [migration::PHASE_READY_IMMEDIATE; 3]
        );
        let last = build_orchard_migration_immediate_pczt(path, network, &uuid, remainder).unwrap();
        assert!(get_orchard_migration_immediate_plan(path, network, &uuid)
            .unwrap()
            .is_none());
        // A stale balance cannot make a locked remainder actionable.
        assert_eq!(phase(0, 0), migration::PHASE_NO_ORCHARD_FUNDS);
        assert_eq!(
            phase(0, output),
            migration::PHASE_WAITING_FOR_IRONWOOD_SPENDABILITY
        );
        drop(last);
        assert!(
            build_orchard_migration_immediate_pczt(path, network, &uuid, plan)
                .err()
                .unwrap()
                .contains("plan changed")
        );
        drop(built);
        assert_eq!(review(), plan);
    }
}

#[test]
fn migration_anchor_uses_latest_checkpoint_before_an_empty_bucket_boundary() {
    let checkpoints = [5_318, 5_450, 5_460, 5_500];

    assert_eq!(
        representative_orchard_checkpoint(&checkpoints, 5_472, 5_400),
        Some(5_460)
    );
}

#[test]
fn pre_scan_retention_covers_exact_and_empty_bucket_boundaries() {
    let checkpoints = [100_000, 100_007, 100_009, 100_020, 100_031, 100_032];

    let retained = checkpoint_representatives_for_scan(
        &checkpoints,
        100_000,
        100_000,
        100_033,
        uniform_grid(12),
    );

    assert_eq!(retained, BTreeSet::from([100_007, 100_020, 100_032]));
}

#[test]
fn pre_scan_retention_ignores_boundaries_at_or_before_activation() {
    let checkpoints = [99_996, 100_008];

    assert_eq!(
        checkpoint_representatives_for_scan(
            &checkpoints,
            100_000,
            99_990,
            100_009,
            uniform_grid(12)
        ),
        BTreeSet::from([100_008]),
    );
}

#[test]
fn pre_scan_retention_includes_a_new_frontier_checkpoint() {
    let checkpoints = [100_006, 100_008, 100_020];

    assert_eq!(
        checkpoint_representatives_for_scan(
            &checkpoints,
            100_000,
            100_008,
            100_021,
            uniform_grid(12)
        ),
        BTreeSet::from([100_008, 100_020]),
    );
}

#[test]
fn pre_scan_retention_survives_deep_sqlite_checkpoint_pruning() {
    use incrementalmerkletree::{Hashable, Retention};
    use orchard::tree::MerkleHashOrchard;

    crate::wallet::network::configure_regtest_nu6_3_activation_height(100_000).unwrap();
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_str().unwrap();
    let network = WalletNetwork::Regtest;
    let mnemonic = crate::wallet::keys::generate_mnemonic();
    let seed = crate::wallet::keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (account_uuid, _) = crate::wallet::keys::init_db_and_create_account(
        db_path,
        network,
        &seed,
        Some(1),
        "anchor-retention",
    )
    .unwrap();

    // Initialize the Vizor migration schema, then create the smallest active
    // run shape consumed by `prepared_anchor_retention_candidates`.
    assert!(
        migration::migration_anchor_retention_references(db_path, network)
            .unwrap()
            .is_empty()
    );
    let conn = open_wallet_raw_conn_with_timeout(db_path, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "INSERT INTO vizor_migration_runs
         (run_id, account_uuid, network, db_fingerprint, phase,
          created_at_ms, updated_at_ms, target_values_json, timing_policy)
         VALUES ('run-1', ?1, 'regtest', ?2, ?3, 1, 1, '[100]', 'fast_testnet')",
        params![
            account_uuid,
            db_path,
            migration::PHASE_WAITING_DENOM_CONFIRMATIONS,
        ],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO vizor_migration_prepared_notes
         (run_id, txid_hex, output_index, value_zatoshi, note_version, lock_state)
         VALUES ('run-1', ?1, 0, 100, 2, 'locked')",
        params![format!("{:064x}", 1)],
    )
    .unwrap();
    drop(conn);

    let activation_height = 100_000;
    let frontier_height = 100_000;
    let batch_end = 100_141;
    let incoming_checkpoint_heights = (100_001..batch_end)
        .filter(|height| *height != 100_008)
        .collect::<BTreeSet<_>>();
    assert!(!incoming_checkpoint_heights.contains(&100_008));

    let mut db = open_wallet_db(db_path, network).unwrap();
    let retained = retain_migration_anchor_checkpoints_before_scan(
        db_path,
        network,
        &mut db,
        frontier_height,
        batch_end,
        &incoming_checkpoint_heights,
    )
    .unwrap();
    assert!(retained > 0);
    assert!(
        migration::migration_anchor_retention_references(db_path, network)
            .unwrap()
            .contains(&("run-1".to_string(), 100_007))
    );

    let result: Result<(), ShardTreeError<commitment_tree::Error>> =
        db.with_orchard_tree_mut(|tree| {
            let leaf = <MerkleHashOrchard as Hashable>::empty_leaf();
            tree.append(leaf, Retention::Marked)?;
            tree.checkpoint(BlockHeight::from(frontier_height))?;
            for height in &incoming_checkpoint_heights {
                tree.append(leaf, Retention::Ephemeral)?;
                tree.checkpoint(BlockHeight::from(*height))?;
            }

            assert!(tree
                .root_at_checkpoint_id(&BlockHeight::from(100_007))?
                .is_some());
            assert!(tree
                .witness_at_checkpoint_id(Position::from(0), &BlockHeight::from(100_007))?
                .is_some());
            assert!(tree
                .root_at_checkpoint_id(&BlockHeight::from(100_008))?
                .is_none());
            assert!(tree
                .root_at_checkpoint_id(&BlockHeight::from(100_009))?
                .is_none());
            assert!(tree
                .store()
                .retained_checkpoints()
                .map_err(ShardTreeError::Storage)?
                .contains(&BlockHeight::from(100_007)));
            Ok(())
        });
    result.unwrap();

    // Keep this calculation in the same test so the fixture proves that the
    // retained SQLite checkpoint is the production representative for the
    // empty logical boundary, not merely an arbitrary pinned height.
    assert_eq!(
        checkpoint_representatives_for_scan(
            &[frontier_height, 100_007, 100_009],
            activation_height,
            frontier_height,
            100_010,
            uniform_grid(12),
        ),
        BTreeSet::from([100_007]),
    );
}

#[test]
fn migration_anchor_never_uses_a_checkpoint_before_the_prepared_note() {
    let checkpoints = [5_318, 5_399, 5_500];

    assert_eq!(
        representative_orchard_checkpoint(&checkpoints, 5_472, 5_400),
        None
    );
}

#[test]
fn migration_anchor_retention_rolls_forward_with_the_trusted_anchor() {
    let first_boundary = migration::anchor_boundary_containing_note_with_policy(
        WalletNetwork::Main,
        migration::MigrationTimingPolicy::Standard,
        5_401,
    )
    .unwrap();

    assert_eq!(first_boundary, 5_472);
    assert_eq!(
        migration_anchor_retention_boundary(
            WalletNetwork::Main,
            migration::MigrationTimingPolicy::Standard,
            first_boundary,
            5_401,
        ),
        Some(5_472),
    );
    assert_eq!(
        migration_anchor_retention_boundary(
            WalletNetwork::Main,
            migration::MigrationTimingPolicy::Standard,
            5_616,
            5_401,
        ),
        Some(5_616),
    );
    let aged_anchor = first_boundary
        + migration::ZIP318_ANCHOR_BUCKET_MODULUS * (migration::ZIP318_ANCHOR_AGE_CAP + 1);
    assert!(!migration::zip318_anchor_boundary_is_candidate_with_policy(
        WalletNetwork::Main,
        migration::MigrationTimingPolicy::Standard,
        first_boundary,
        aged_anchor,
        5_401,
        0,
    ));
    let rolled_boundary = migration_anchor_retention_boundary(
        WalletNetwork::Main,
        migration::MigrationTimingPolicy::Standard,
        aged_anchor,
        5_401,
    )
    .unwrap();
    assert_eq!(rolled_boundary, aged_anchor);
    assert!(migration::zip318_anchor_boundary_is_candidate_with_policy(
        WalletNetwork::Main,
        migration::MigrationTimingPolicy::Standard,
        rolled_boundary,
        aged_anchor + migration::ZIP318_ANCHOR_BUCKET_MODULUS,
        5_401,
        0,
    ));
    assert_eq!(
        representative_orchard_checkpoint(&[5_400, 5_460, 5_500], first_boundary, 5_401),
        Some(5_460),
    );
}

#[test]
fn migration_anchor_retention_keeps_the_latest_and_currently_eligible_buckets() {
    let retained = migration_anchor_checkpoints_to_retain(
        WalletNetwork::Main,
        migration::MigrationTimingPolicy::Standard,
        5_616,
        5_401,
        0,
        &[5_400, 5_460, 5_600],
    );

    assert_eq!(retained, BTreeSet::from([5_460, 5_600]));
}

#[test]
fn proof_readiness_checks_later_candidates_after_an_unready_child() {
    let mut checked = Vec::new();

    assert!(
        any_migration_proof_candidate_ready(&[0, 1, 2], |candidate| {
            checked.push(*candidate);
            Ok(*candidate == 1)
        })
        .unwrap()
    );
    assert_eq!(checked, vec![0, 1]);
}

#[test]
fn migration_anchor_counts_empty_buckets_with_the_same_root_once() {
    let checkpoints = [5_400, 5_800];

    assert_eq!(
        available_orchard_anchor_candidates(&[5_760, 5_616, 5_472], &checkpoints, 5_300),
        vec![(5_760, 5_400)]
    );
}

#[test]
fn keystone_migration_signing_accepts_multiple_firmware_rounds() {
    let messages = (0..=crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_MESSAGES)
        .map(|index| KeystoneMigrationMessage {
            id: format!("message-{index}"),
            redacted_pczt: vec![index as u8, 1],
            expected_signature_count: 0,
        })
        .collect::<Vec<_>>();

    validate_keystone_migration_messages(&messages).unwrap();
}

#[test]
fn deleting_account_discards_only_its_keystone_migration_requests() {
    const DELETED_ACCOUNT: &str = "keystone-delete-account";
    const KEPT_ACCOUNT: &str = "keystone-kept-account";
    let plan = migration::plan_denominations(1_000_000, 10_000, 15_000, 1).unwrap();

    for (request_id, account_uuid) in [
        ("delete-denomination-request", DELETED_ACCOUNT),
        ("keep-denomination-request", KEPT_ACCOUNT),
    ] {
        keystone_denomination_requests().lock().unwrap().insert(
            request_id.to_string(),
            StoredDenominationPczt {
                account_uuid: account_uuid.to_string(),
                network: WalletNetwork::Test,
                preparation_timing_policy: migration::PreparationTimingPolicy::Zip318Spaced,
                state: KeystoneMigrationRequestState::ProofReady,
                proof_error: None,
                draft_run_id: None,
                split_stages: vec![],
                direct_prepared_refs: vec![],
                total_migratable_zatoshi: plan.total_migratable_zatoshi,
                plan: plan.clone(),
            },
        );
    }
    for (request_id, account_uuid) in [
        ("delete-batch-request", DELETED_ACCOUNT),
        ("keep-batch-request", KEPT_ACCOUNT),
    ] {
        keystone_migration_requests().lock().unwrap().insert(
            request_id.to_string(),
            StoredMigrationPcztBatch {
                account_uuid: account_uuid.to_string(),
                network: WalletNetwork::Test,
                run_id: format!("run-{request_id}"),
                fallback_total_count: 0,
                fallback_migrated_zatoshi: 0,
                recovery_old_txids: vec![],
                state: KeystoneMigrationRequestState::ProofReady,
                proof_error: None,
                messages: vec![],
            },
        );
    }
    for (request_id, account_uuid) in [
        ("delete-single-request", DELETED_ACCOUNT),
        ("keep-single-request", KEPT_ACCOUNT),
    ] {
        keystone_single_qr_migration_requests()
            .lock()
            .unwrap()
            .insert(
                request_id.to_string(),
                StoredSingleQrMigrationPczt {
                    account_uuid: account_uuid.to_string(),
                    network: WalletNetwork::Test,
                    preparation_timing_policy: migration::PreparationTimingPolicy::Zip318Spaced,
                    state: KeystoneMigrationRequestState::ProofReady,
                    proof_error: None,
                    split_stages: vec![],
                    direct_prepared_refs: vec![],
                    total_migratable_zatoshi: plan.total_migratable_zatoshi,
                    plan: plan.clone(),
                    child_messages: vec![],
                    approved_schedule: vec![],
                },
            );
    }
    for (request_id, account_uuid) in [
        ("delete-immediate-request", DELETED_ACCOUNT),
        ("keep-immediate-request", KEPT_ACCOUNT),
    ] {
        keystone_immediate_migration_requests()
            .lock()
            .unwrap()
            .insert(
                request_id.to_string(),
                StoredImmediateMigrationPczt {
                    account_uuid: account_uuid.to_string(),
                    network: WalletNetwork::Test,
                    target_height: 0,
                    message_id: format!("{request_id}-transaction"),
                    state: KeystoneMigrationRequestState::ProofReady,
                    proof_error: None,
                    base_pczt: vec![],
                    pczt_with_proofs: Some(vec![]),
                    fee_zatoshi: 10_000,
                    migrated_zatoshi: 90_000,
                    input_lock: None,
                },
            );
    }

    discard_keystone_migration_requests_for_account(DELETED_ACCOUNT, WalletNetwork::Test).unwrap();

    for request_id in [
        "delete-denomination-request",
        "delete-batch-request",
        "delete-single-request",
        "delete-immediate-request",
    ] {
        assert!(keystone_migration_proof_status(request_id).is_err());
    }
    for request_id in [
        "keep-denomination-request",
        "keep-batch-request",
        "keep-single-request",
        "keep-immediate-request",
    ] {
        assert!(keystone_migration_proof_status(request_id).is_ok());
        discard_keystone_migration_request(request_id).unwrap();
    }
}

#[test]
fn stopping_stale_run_discards_only_its_keystone_migration_requests() {
    const ACCOUNT: &str = "keystone-stop-account";
    const OLD_RUN: &str = "keystone-old-run";
    const NEW_RUN: &str = "keystone-new-run";
    let plan = migration::plan_denominations(1_000_000, 10_000, 15_000, 1).unwrap();

    for (request_id, run_id) in [
        ("old-denomination-request", OLD_RUN),
        ("new-denomination-request", NEW_RUN),
    ] {
        keystone_denomination_requests().lock().unwrap().insert(
            request_id.to_string(),
            StoredDenominationPczt {
                account_uuid: ACCOUNT.to_string(),
                network: WalletNetwork::Test,
                preparation_timing_policy: migration::PreparationTimingPolicy::Zip318Spaced,
                state: KeystoneMigrationRequestState::ProofReady,
                proof_error: None,
                draft_run_id: Some(run_id.to_string()),
                split_stages: vec![],
                direct_prepared_refs: vec![],
                total_migratable_zatoshi: plan.total_migratable_zatoshi,
                plan: plan.clone(),
            },
        );
    }
    for (request_id, run_id) in [
        ("old-batch-request", OLD_RUN),
        ("new-batch-request", NEW_RUN),
    ] {
        keystone_migration_requests().lock().unwrap().insert(
            request_id.to_string(),
            StoredMigrationPcztBatch {
                account_uuid: ACCOUNT.to_string(),
                network: WalletNetwork::Test,
                run_id: run_id.to_string(),
                fallback_total_count: 0,
                fallback_migrated_zatoshi: 0,
                recovery_old_txids: vec![],
                state: KeystoneMigrationRequestState::ProofReady,
                proof_error: None,
                messages: vec![],
            },
        );
    }

    discard_keystone_migration_requests_for_run(ACCOUNT, WalletNetwork::Test, OLD_RUN).unwrap();

    for request_id in ["old-denomination-request", "old-batch-request"] {
        assert!(keystone_migration_proof_status(request_id).is_err());
    }
    for request_id in ["new-denomination-request", "new-batch-request"] {
        assert!(keystone_migration_proof_status(request_id).is_ok());
        discard_keystone_migration_request(request_id).unwrap();
    }
}

#[test]
fn foreground_migration_policy_keeps_existing_batch_behavior() {
    assert_eq!(MigrationBroadcastPolicy::FOREGROUND.limit(500), 500);
    assert_eq!(MigrationBroadcastPolicy::FOREGROUND.proof_limit(500), 500);
    assert!(!MigrationBroadcastPolicy::FOREGROUND.should_defer_broadcast(500));
    assert!(!MigrationBroadcastPolicy::FOREGROUND.is_cancelled());
}

#[test]
fn private_plan_timing_accounts_for_spaced_preparation_transactions() {
    let immediate = private_plan_proof_timing(
        WalletNetwork::Main,
        migration::PreparationTimingPolicy::Immediate,
        1008,
        1006,
        5,
        1,
        &[],
    )
    .unwrap();
    let spaced = private_plan_proof_timing(
        WalletNetwork::Main,
        migration::PreparationTimingPolicy::Zip318Spaced,
        1008,
        1006,
        5,
        1,
        &[],
    )
    .unwrap();

    assert_eq!(immediate, (144, Some(1154)));
    assert_eq!(spaced, (288, Some(1298)));
    // The upgrade gate takes every preparation delay at its maximum.
    let latest = plan_proof_timing_for_spacing(
        WalletNetwork::Main,
        1008,
        1006,
        1,
        &[],
        migration::latest_preparation_spacing_delay_blocks(
            WalletNetwork::Main,
            migration::PreparationTimingPolicy::Zip318Spaced,
            5,
        )
        .unwrap(),
    )
    .unwrap();
    assert!(latest.1 > spaced.1);
}

#[test]
fn private_plan_timing_advances_across_nu7_on_mainnet_and_testnet() {
    for network in [WalletNetwork::Main, WalletNetwork::Test] {
        let activation = u32::from(
            network
                .activation_height(consensus::NetworkUpgrade::Nu7)
                .unwrap(),
        );
        for (target, reference_blocks, mined_height, spacing_blocks) in [
            (activation - 20, 10, activation - 10, 10),
            (activation - 10, 10, activation, 10),
            (activation - 4, 10, activation + 18, 22),
            // Cross an anchor bucket too: a short span can round both the
            // correct and incorrect mined heights to the same proof window.
            (activation - 4, 200, activation + 588, 592),
            (activation, 10, activation + 30, 30),
            (activation + 4, 10, activation + 34, 30),
            (activation - 4, 0, activation - 4, 0),
        ] {
            assert_private_plan_timing(
                network,
                target,
                1,
                reference_blocks,
                mined_height,
                spacing_blocks,
            );
        }
        assert_eq!(
            plan_proof_timing_for_spacing(network, activation, activation - 2, 0, &[], 0).unwrap(),
            (0, None)
        );
    }
}

#[test]
fn private_plan_timing_includes_layer_confirmations_at_nu7() {
    for network in [WalletNetwork::Main, WalletNetwork::Test] {
        let activation = u32::from(
            network
                .activation_height(consensus::NetworkUpgrade::Nu7)
                .unwrap(),
        );
        let confirmations = migration::denomination_confirmations_required();
        // Layer confirmations reach activation before the remaining spacing.
        assert_private_plan_timing(
            network,
            activation - confirmations,
            2,
            432,
            activation + 1296,
            1296,
        );
    }
}

#[test]
fn private_plan_timing_advances_mean_and_maximum_preparation_estimates() {
    for network in [WalletNetwork::Main, WalletNetwork::Test] {
        let activation = u32::from(
            network
                .activation_height(consensus::NetworkUpgrade::Nu7)
                .unwrap(),
        );
        let policy = migration::PreparationTimingPolicy::Zip318Spaced;
        let mean =
            migration::estimated_preparation_spacing_delay_blocks(network, policy, 5).unwrap();
        let maximum =
            migration::latest_preparation_spacing_delay_blocks(network, policy, 5).unwrap();
        assert!(maximum > mean && mean > 4);
        for reference_blocks in [mean, maximum] {
            let mined_height = activation + 3 * (reference_blocks - 4);
            assert_private_plan_timing(
                network,
                activation - 4,
                1,
                reference_blocks,
                mined_height,
                4 + 3 * (reference_blocks - 4),
            );
        }
    }
}

fn assert_private_plan_timing(
    network: WalletNetwork,
    target: u32,
    layers: u32,
    reference_blocks: u32,
    mined_height: u32,
    spacing_blocks: u32,
) {
    let ready_height = migration::estimated_proof_ready_height(network, mined_height).unwrap();
    let confirmation_lag = migration::denomination_confirmations_required().saturating_sub(1);
    let anchor_wait = ready_height.saturating_sub(mined_height + confirmation_lag);
    assert_eq!(
        plan_proof_timing_for_spacing(network, target, target - 2, layers, &[], reference_blocks).unwrap(),
        (spacing_blocks + anchor_wait, Some(ready_height)),
        "network={network:?}, target={target}, layers={layers}, reference_blocks={reference_blocks}"
    );
}

#[test]
fn a_private_plan_whose_first_part_would_meet_the_upgrade_hold_is_refused() {
    let network = WalletNetwork::Test;
    let activation = network
        .activation_height(consensus::NetworkUpgrade::Nu7)
        .map(u32::from)
        .unwrap();
    let plan =
        |target_height: u32, latest_proof_ready_height: Option<u32>| OrchardMigrationPrivatePlan {
            target_values_zatoshi: vec![100_000],
            total_input_zatoshi: 0,
            total_migratable_zatoshi: 0,
            orchard_change_zatoshi: None,
            denomination_split_fee_zatoshi: 0,
            migration_fee_zatoshi: 0,
            estimated_total_fee_zatoshi: 0,
            planned_batch_count: 1,
            denomination_split_stage_count: 0,
            denomination_split_layer_count: 0,
            signing_batch_limit: 1,
            schedule_mean_delay_blocks: 0,
            schedule_max_delay_blocks: 0,
            proof_readiness_delay_blocks: 0,
            estimated_proof_ready_height: latest_proof_ready_height,
            latest_proof_ready_height,
            scheduled_transfers: Vec::new(),
            target_height,
        };
    let schedule = [migration::MigrationScheduleEntry {
        part_index: Some(0),
        value_zatoshi: 100_000,
        block_offset: 5,
        blocks_per_reference_block: 1,
    }];
    let refused = |plan: OrchardMigrationPrivatePlan| {
        plan.ensure_first_part_precedes_upgrade_hold(network, &schedule)
            .is_err()
    };

    assert!(!refused(plan(activation - 100, None)));
    // The first part leaves once its proofs are ready: at A − 12 it still
    // goes before the hold, from A − 11 it would be held and stopped.
    assert!(!refused(plan(activation - 100, Some(activation - 12))));
    assert!(refused(plan(activation - 100, Some(activation - 11))));
    // Its scheduled height alone can reach the hold too.
    assert!(!refused(plan(activation - 16, None)));
    assert!(refused(plan(activation - 15, None)));
    // Planned on the new branch, nothing is held.
    assert!(!refused(plan(activation, Some(activation + 500))));
}

#[test]
fn private_plan_timing_uses_direct_note_mined_height_without_split_layers() {
    let waiting = private_plan_proof_timing(
        WalletNetwork::Main,
        migration::PreparationTimingPolicy::Immediate,
        1008,
        1010,
        0,
        0,
        &[1008],
    )
    .unwrap();
    let already_ready = private_plan_proof_timing(
        WalletNetwork::Main,
        migration::PreparationTimingPolicy::Immediate,
        1008,
        1010,
        0,
        0,
        &[700],
    )
    .unwrap();

    assert_eq!(waiting, (144, Some(1154)));
    assert_eq!(already_ready, (0, Some(866)));
}

#[test]
fn incrementally_persisted_children_can_resume_proving() {
    let run = crate::wallet::sync::migration::ActiveRun {
        run_id: "run-1".to_string(),
        phase: crate::wallet::sync::migration::PHASE_BROADCAST_SCHEDULED.to_string(),
        target_values_zatoshi: vec![100, 200],
        last_error: None,
    };

    assert!(run_may_finalize_presigned_migration_children(&run));
}

#[test]
fn on_open_migration_policy_sends_at_most_one_due_transaction() {
    assert_eq!(MigrationBroadcastPolicy::ONE_FOREGROUND.limit(0), 0);
    assert_eq!(MigrationBroadcastPolicy::ONE_FOREGROUND.limit(1), 1);
    assert_eq!(MigrationBroadcastPolicy::ONE_FOREGROUND.limit(500), 1);
    assert_eq!(
        MigrationBroadcastPolicy::ONE_FOREGROUND.proof_limit(500),
        500
    );
    assert!(!MigrationBroadcastPolicy::ONE_FOREGROUND.should_defer_broadcast(500));
    assert!(MigrationBroadcastPolicy::ONE_FOREGROUND.reschedule_wallet_overdue);
    assert!(!MigrationBroadcastPolicy::ONE_FOREGROUND.is_cancelled());
}

#[test]
fn one_due_result_reports_only_transactions_accepted_by_this_call() {
    let result = one_due_migration_result(MigrationBroadcastAdvance {
        result: IronwoodMigrationResult {
            txids: "aggregate-a,aggregate-b".to_string(),
            status: migration::PHASE_BROADCAST_SCHEDULED.to_string(),
            broadcasted_count: 7,
            total_count: 8,
            message: None,
            fee_zatoshi: 10_000,
            migrated_zatoshi: 100_000,
        },
        accepted_txids: vec!["accepted-now".to_string()],
    });

    assert_eq!(result.txids, "accepted-now");
    assert_eq!(result.broadcasted_count, 7);
}

#[test]
fn one_due_result_does_not_report_aggregate_txids_when_nothing_was_accepted() {
    let result = one_due_migration_result(MigrationBroadcastAdvance::without_acceptance(
        IronwoodMigrationResult {
            txids: "previously-accepted".to_string(),
            status: migration::PHASE_BROADCAST_SCHEDULED.to_string(),
            broadcasted_count: 1,
            total_count: 2,
            message: None,
            fee_zatoshi: 10_000,
            migrated_zatoshi: 100_000,
        },
    ));

    assert!(result.txids.is_empty());
    assert_eq!(result.broadcasted_count, 1);
}

#[test]
fn one_due_result_preserves_acceptance_when_local_bookkeeping_fails() {
    let totals_before = migration::PendingMigrationTotals {
        txids: vec!["older-pending".to_string()],
        broadcasted_count: 2,
        total_count: 4,
        fee_zatoshi: 10_000,
        value_zatoshi: 100_000,
    };
    let result = one_due_migration_result(accepted_migration_processing_failure_result(
        &totals_before,
        vec!["accepted-now".to_string()],
        "db busy".to_string(),
        4,
        100_000,
    ));

    assert_eq!(result.txids, "accepted-now");
    assert_eq!(result.broadcasted_count, 3);
    assert!(result.message.as_deref().unwrap().contains("db busy"));
}

fn taddr(seed: u8) -> TransparentAddress {
    TransparentAddress::PublicKeyHash([seed; 20])
}

fn balance(value: u64) -> Balance {
    let mut balance = Balance::ZERO;
    balance
        .add_spendable_value(Zatoshis::from_u64(value).unwrap())
        .unwrap();
    balance
}

fn receiver(value: u64, scope: TransparentKeyScope) -> (TransparentKeyOrigin, Balance) {
    (TransparentKeyOrigin::Derived { scope }, balance(value))
}

fn migration_test_plan() -> migration::DenominationPlan {
    migration::DenominationPlan {
        migration_outputs: vec![100_000],
        orchard_change: None,
        split_fee_zatoshi: 10_000,
        migration_fee_zatoshi: 10_000,
        total_input_zatoshi: 120_000,
        total_migratable_zatoshi: 100_000,
    }
}

fn migration_test_note(txid_hex: &str) -> migration::PreparedOrchardNoteRef {
    migration::PreparedOrchardNoteRef {
        txid_hex: txid_hex.to_string(),
        output_index: 0,
        value_zatoshi: 100_000,
        note_version: 2,
        nullifier_hex: None,
    }
}

#[test]
fn missing_orchard_anchor_is_a_retryable_witness_error() {
    assert!(is_orchard_witness_not_ready_error(
        "Read Orchard witnesses: Proposal(AnchorNotFound(BlockHeight(509)))"
    ));
    assert!(!is_orchard_witness_not_ready_error(
        "Read Orchard witnesses: invalid note commitment"
    ));
}

#[test]
fn active_migration_restricts_ordinary_sends_to_ironwood() {
    let policy = ordinary_send_spend_policy(true);

    assert!(!policy.permits_shielded(ShieldedPool::Sapling));
    assert!(!policy.permits_shielded(ShieldedPool::Orchard));
    assert!(policy.permits_shielded(ShieldedPool::Ironwood));
    assert_eq!(policy.note_selection(), NoteSelection::ProactiveConsolidation(ConsolidationOptions::proactive_default()));
    assert_eq!(
        ordinary_send_spend_pools(true),
        vec![ShieldedPool::Ironwood]
    );
}

#[test]
fn ordinary_send_policy_spends_orchard_and_ironwood_without_migration() {
    let policy = ordinary_send_spend_policy(false);

    assert!(!policy.permits_shielded(ShieldedPool::Sapling));
    assert!(policy.permits_shielded(ShieldedPool::Orchard));
    assert!(policy.permits_shielded(ShieldedPool::Ironwood));
    assert_eq!(policy.note_selection(), NoteSelection::ProactiveConsolidation(ConsolidationOptions::proactive_default()));
}

/// Swap funding never selects Sapling or Orchard notes, whether or not a migration
/// reserves Orchard inputs.
#[test]
fn swap_funding_spends_only_ironwood_notes() {
    let swap_funding = SendRequest::SwapFunding {
        to_address: "t1deposit",
        amount_zatoshi: 100_000,
        refund_index: Some(0),
    };
    for orchard_reserved_for_migration in [false, true] {
        let policy = swap_funding.spend_policy(orchard_reserved_for_migration);
        assert!(!policy.permits_shielded(ShieldedPool::Sapling));
        assert!(!policy.permits_shielded(ShieldedPool::Orchard));
        assert!(policy.permits_shielded(ShieldedPool::Ironwood));
        assert_eq!(policy.note_selection(), NoteSelection::PreferConsolidation);
    }
    let ordinary = SendRequest::Single {
        to_address: "t1deposit",
        amount_zatoshi: 100_000,
        memo_str: None,
    };
    assert!(ordinary
        .spend_policy(false)
        .permits_shielded(ShieldedPool::Orchard));
}

/// A swap deposit that Ironwood notes cannot cover fails with
/// [`SWAP_FUNDING_NEEDS_IRONWOOD`].
#[test]
fn swap_funding_shortfall_asks_for_ironwood_funds() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(100).unwrap();
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_str().unwrap();
    let network = WalletNetwork::Regtest;
    let seed =
        crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic()).unwrap();
    let (account_uuid, _) =
        crate::wallet::keys::init_db_and_create_account(db_path, network, &seed, Some(100), "swap")
            .unwrap();

    // A wallet scanned to its tip, with trees checkpointed deep enough for the
    // proposal's anchor. It has no notes.
    let tip = BlockHeight::from_u32(110);
    let anchor = BlockHeight::from_u32(105);
    let mut db = open_wallet_db(db_path, network).unwrap();
    db.update_chain_tip(tip).unwrap();
    {
        type CheckpointError = WalletError<
            (),
            commitment_tree::Error,
            (),
            <ConservativeZip317FeeRule as FeeRule>::Error,
            (),
            ReceivedNoteId,
        >;
        let result: Result<_, CheckpointError> =
            db.with_sapling_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
        result.unwrap();
        let result: Result<_, CheckpointError> =
            db.with_orchard_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
        result.unwrap();
        let result: Result<_, CheckpointError> =
            db.with_ironwood_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
        result.unwrap();
    }
    Connection::open(db_path)
        .unwrap()
        .execute_batch(
            "INSERT INTO blocks(height,hash,time,sapling_tree) VALUES(110,zeroblob(32),0,X'000000');
             DELETE FROM scan_queue;
             INSERT INTO scan_queue(block_range_start,block_range_end,priority) VALUES(100,111,10);",
        )
        .unwrap();
    let deposit = Address::Transparent(taddr(7))
        .to_zcash_address(&network)
        .to_string();
    drop(db);

    let error = estimate_fee_with_swap_refund(db_path, network, &account_uuid, &deposit, 100_000)
        .unwrap_err();
    assert!(
        error.starts_with(&format!(
            "{SWAP_FUNDING_NEEDS_IRONWOOD}: Insufficient balance"
        )),
        "{error}"
    );
    // An ordinary send keeps the generic shortfall.
    let error = estimate_fee(db_path, network, &account_uuid, &deposit, 100_000, None)
        .unwrap_err()
        .message;
    assert!(
        error.starts_with("Propose failed: Insufficient balance"),
        "{error}"
    );
}

struct RecordingConsolidationSource {
    ordinary_selection_calls: Cell<usize>,
    consolidation_excludes: RefCell<Vec<Vec<u32>>>,
}

fn consolidation_test_orchard_note(
    note_id: u32,
    txid_byte: u8,
) -> ReceivedNote<u32, orchard::Note> {
    let spending_key = orchard::keys::SpendingKey::from_bytes([19; 32]).unwrap();
    let fvk = orchard::keys::FullViewingKey::from(&spending_key);
    let recipient = fvk.address_at(note_id, orchard::keys::Scope::External);
    let rho = orchard::note::Rho::from_bytes(&[txid_byte; 32]).unwrap();
    let rseed = (0u8..=255)
        .find_map(|byte| orchard::note::RandomSeed::from_bytes([byte; 32], &rho).into_option())
        .unwrap();
    let note = orchard::Note::from_parts(
        recipient,
        orchard::value::NoteValue::from_raw(100_000),
        rho,
        rseed,
        orchard::note::NoteVersion::V2,
    )
    .unwrap();
    ReceivedNote::from_parts(
        note_id,
        TxId::from_bytes([txid_byte; 32]),
        0,
        note,
        zip32::Scope::External,
        Position::from(note_id as u64),
        Some(BlockHeight::from_u32(20)),
        None,
    )
}

fn consolidation_test_sapling_note(
    note_id: u32,
    txid_byte: u8,
) -> ReceivedNote<u32, sapling_crypto::Note> {
    let spending_key = sapling_crypto::zip32::ExtendedSpendingKey::master(&[23; 32]);
    let (_, recipient) = spending_key.default_address();
    let note = sapling_crypto::Note::from_parts(
        recipient,
        sapling_crypto::value::NoteValue::from_raw(100_000),
        sapling_crypto::Rseed::AfterZip212([31; 32]),
    );
    ReceivedNote::from_parts(
        note_id,
        TxId::from_bytes([txid_byte; 32]),
        0,
        note,
        zip32::Scope::External,
        Position::from(note_id as u64),
        Some(BlockHeight::from_u32(20)),
        None,
    )
}

impl InputSource for RecordingConsolidationSource {
    type Error = String;
    type AccountId = u32;
    type NoteRef = u32;

    fn get_spendable_note(
        &self,
        _txid: &TxId,
        _protocol: ShieldedPool,
        _index: u32,
        _target_height: TargetHeight,
        _lock_filter: LockFilter<'_>,
    ) -> Result<Option<ReceivedNote<Self::NoteRef, Note>>, Self::Error> {
        Ok(None)
    }

    fn select_spendable_notes(
        &self,
        _account: Self::AccountId,
        _target_value: TargetValue,
        _sources: &[ShieldedPool],
        _target_height: TargetHeight,
        _confirmations_policy: ConfirmationsPolicy,
        _exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
    ) -> Result<ReceivedNotes<Self::NoteRef>, Self::Error> {
        self.ordinary_selection_calls
            .set(self.ordinary_selection_calls.get() + 1);
        Ok(ReceivedNotes::empty())
    }

    fn select_spendable_notes_for_consolidation(
        &self,
        _account: Self::AccountId,
        _value: Zatoshis,
        source: ShieldedPool,
        _target_height: TargetHeight,
        _confirmations_policy: ConfirmationsPolicy,
        exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
        max_additional_notes: usize,
    ) -> Result<ConsolidationNotes<Self::NoteRef>, Self::Error> {
        assert_eq!(max_additional_notes, 4);
        self.consolidation_excludes
            .borrow_mut()
            .push(exclude.to_vec());

        match source {
            ShieldedPool::Sapling => {
                let funding = if exclude.contains(&10) {
                    consolidation_test_sapling_note(11, 11)
                } else {
                    consolidation_test_sapling_note(10, 7)
                };
                Ok(ConsolidationNotes::from_parts(
                    ReceivedNotes::new(vec![funding], vec![], vec![]),
                    ReceivedNotes::empty(),
                ))
            }
            ShieldedPool::Orchard => {
                let funding = if exclude.contains(&7) {
                    consolidation_test_orchard_note(9, 9)
                } else {
                    consolidation_test_orchard_note(7, 7)
                };
                let additional = consolidation_test_orchard_note(8, 8);
                Ok(ConsolidationNotes::from_parts(
                    ReceivedNotes::new(vec![], vec![funding], vec![]),
                    ReceivedNotes::new(vec![], vec![additional], vec![]),
                ))
            }
            ShieldedPool::Ironwood => Err("unused in this test".to_string()),
        }
    }

    fn select_unspent_notes(
        &self,
        _account: Self::AccountId,
        _sources: &[ShieldedPool],
        _target_height: TargetHeight,
        _exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
    ) -> Result<ReceivedNotes<Self::NoteRef>, Self::Error> {
        Ok(ReceivedNotes::empty())
    }

    fn get_account_metadata(
        &self,
        _account: Self::AccountId,
        _selector: &NoteFilter,
        _target_height: TargetHeight,
        _exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
    ) -> Result<AccountMeta, Self::Error> {
        Err("unused in this test".to_string())
    }
}

#[test]
fn reserved_input_source_preserves_consolidation_selection_and_exclusions() {
    let inner = RecordingConsolidationSource {
        ordinary_selection_calls: Cell::new(0),
        consolidation_excludes: RefCell::new(vec![]),
    };
    let reserved = BTreeSet::from([6]);
    let migration_locks =
        BTreeSet::from([(format!("{}", TxId::from_bytes([7; 32])).to_lowercase(), 0)]);
    let source = ReservedInputSource {
        transparent_allowlist: None,
        inner: &inner,
        reserved: &reserved,
        migration_locks: &migration_locks,
    };

    let selected = source
        .select_spendable_notes_for_consolidation(
            1,
            Zatoshis::const_from_u64(50_000),
            ShieldedPool::Orchard,
            TargetHeight::from(BlockHeight::from_u32(100)),
            ConfirmationsPolicy::MIN,
            &[5],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
            4,
        )
        .unwrap();
    let (funding, additional) = selected.into_parts();

    assert_eq!(inner.ordinary_selection_calls.get(), 0);
    assert_eq!(
        inner.consolidation_excludes.into_inner(),
        vec![vec![5, 6], vec![5, 6, 7]],
    );
    assert_eq!(
        funding
            .orchard()
            .iter()
            .map(|note| *note.internal_note_id())
            .collect::<Vec<_>>(),
        vec![9],
    );
    assert_eq!(
        additional
            .orchard()
            .iter()
            .map(|note| *note.internal_note_id())
            .collect::<Vec<_>>(),
        vec![8],
    );
}

#[test]
fn reserved_input_source_does_not_apply_orchard_migration_locks_to_sapling() {
    let inner = RecordingConsolidationSource {
        ordinary_selection_calls: Cell::new(0),
        consolidation_excludes: RefCell::new(vec![]),
    };
    let reserved = BTreeSet::new();
    let migration_locks =
        BTreeSet::from([(format!("{}", TxId::from_bytes([7; 32])).to_lowercase(), 0)]);
    let source = ReservedInputSource {
        transparent_allowlist: None,
        inner: &inner,
        reserved: &reserved,
        migration_locks: &migration_locks,
    };

    let selected = source
        .select_spendable_notes_for_consolidation(
            1,
            Zatoshis::const_from_u64(50_000),
            ShieldedPool::Sapling,
            TargetHeight::from(BlockHeight::from_u32(100)),
            ConfirmationsPolicy::MIN,
            &[],
            LockFilter::Policy(&LockedInputPolicy::Exclude),
            4,
        )
        .unwrap();
    let (funding, additional) = selected.into_parts();

    assert_eq!(
        inner.consolidation_excludes.into_inner(),
        vec![Vec::<u32>::new()]
    );
    assert_eq!(
        funding
            .sapling()
            .iter()
            .map(|note| *note.internal_note_id())
            .collect::<Vec<_>>(),
        vec![10],
    );
    assert!(additional.sapling().is_empty());
}

fn migration_test_stage(
    input_txid_hex: &str,
    output_txid_hex: &str,
) -> migration::DenominationStageInsert {
    migration::DenominationStageInsert {
        stage_index: 0,
        base_pczt: vec![0xa0],
        sigs: Vec::new(),
        raw_tx: Some(vec![1, 2, 3, 4]),
        expected_txid_hex: output_txid_hex.to_string(),
        target_height: 90,
        scheduled_height: 91,
        expiry_height: 120,
        fee_zatoshi: 10_000,
        status: migration::DenominationStageStatus::Pending,
        inputs: vec![migration::DenominationStageInputRef {
            txid_hex: input_txid_hex.to_string(),
            output_index: 0,
            value_zatoshi: 120_000,
            note_version: 2,
            nullifier_hex: None,
        }],
        outputs: vec![migration::DenominationStageOutputRef {
            output_index: 0,
            value_zatoshi: 100_000,
            note_version: 2,
            kind: migration::DenominationStageOutputKind::Migration,
            part_index: Some(0),
        }],
    }
}

fn init_outbox_receipt_wallet(db_path: &str) {
    crate::wallet::keys::ensure_db_initialized(db_path, WalletNetwork::Test).unwrap();
    // These outbox fixtures use synthetic pre-Sapling heights. Provide the
    // chain frontier required to record conservative transaction creation evidence.
    Connection::open(db_path).unwrap().execute(
        "INSERT INTO scan_queue (block_range_start, block_range_end, priority) VALUES (0, 101, 0)",
        [],
    ).unwrap();
}

fn create_outbox_receipt_test_run(
    expiry_height: u32,
) -> (tempfile::TempDir, String, String, String) {
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir
        .path()
        .join("wallet.db")
        .to_string_lossy()
        .to_string();
    init_outbox_receipt_wallet(&db_path);
    let denomination_input_txid = "30".repeat(32);
    let selected_note_txid = "10".repeat(32);
    let pending_txid = "20".repeat(32);
    let selected_note = migration_test_note(&selected_note_txid);
    let run_id = migration::create_run_with_staged_denominations_and_signed_children(
        &db_path,
        MIGRATION_TEST_ACCOUNT,
        WalletNetwork::Test,
        &migration_test_plan(),
        std::slice::from_ref(&selected_note),
        Vec::new(),
        vec![migration_test_stage(
            &denomination_input_txid,
            &selected_note_txid,
        )],
        None,
        migration::PreparationTimingPolicy::Immediate,
        MIGRATION_TEST_PASSWORD,
        MIGRATION_TEST_SALT,
    )
    .unwrap();
    migration::insert_pending_txs(
        &db_path,
        &run_id,
        vec![migration::PendingMigrationTxInsert {
            part_index: 0,
            txid_hex: pending_txid.clone(),
            raw_tx: vec![5, 6, 7, 8],
            target_height: 100,
            anchor_boundary_height: Some(90),
            expiry_height,
            scheduled_height: 100,
            value_zatoshi: 100_000,
            fee_zatoshi: 10_000,
            selected_note: selected_note.clone(),
            metadata: migration::PendingMigrationTxMetadata {
                tx_kind: "migration".to_string(),
                funding_account_uuid: MIGRATION_TEST_ACCOUNT.to_string(),
                selected_note,
            },
        }],
        MIGRATION_TEST_PASSWORD,
        MIGRATION_TEST_SALT,
    )
    .unwrap();
    (temp_dir, db_path, run_id, pending_txid)
}

#[test]
fn parse_txid_hex_accepts_display_order_hex() {
    let txid_hex = "838813428b78712263511ed5c6fb9a108c939038a440b74f72bee6caedf602fd";
    let txid = parse_txid_hex(txid_hex).unwrap();

    assert_eq!(format!("{txid}"), txid_hex);
}

#[test]
fn shield_result_preserves_pending_broadcast_status() {
    let result = CreatedBroadcastResult {
        broadcast_failure_kind: None,
        txids: "abc123".to_string(),
        status: CreatedBroadcastResult::PENDING_BROADCAST,
        broadcasted_count: 0,
        total_count: 1,
        message: Some("Broadcast could not start".to_string()),
        notices: Vec::new(),
    }
    .into_shield_transparent_result(10_000, 90_000);

    assert_eq!(result.txids, "abc123");
    assert_eq!(result.status, CreatedBroadcastResult::PENDING_BROADCAST);
    assert_eq!(result.broadcasted_count, 0);
    assert_eq!(result.total_count, 1);
    assert_eq!(result.message.as_deref(), Some("Broadcast could not start"));
    assert_eq!(result.fee_zatoshi, 10_000);
    assert_eq!(result.shielded_zatoshi, 90_000);
}

#[test]
fn migration_rebuilds_only_after_explicit_server_rejection() {
    assert!(migration_broadcast_failure_requires_rebuild(
        "Broadcast rejected: bad-txns-inputs-spent (code 18)"
    ));
    assert!(!migration_broadcast_failure_requires_rebuild(
        "SendTransaction gRPC failed: connection unavailable"
    ));
}

#[test]
fn stop_skips_network_for_transactions_that_were_never_attempted() {
    let (_temp_dir, db_path, run_id, _) = create_outbox_receipt_test_run(69_120);
    let runtime = tokio::runtime::Runtime::new().unwrap();

    runtime
        .block_on(reconcile_scheduled_migration_txs_before_abandon(
            &db_path,
            "not-a-lightwalletd-url",
            WalletNetwork::Test,
            MIGRATION_TEST_ACCOUNT,
            &run_id,
            &[],
        ))
        .unwrap();
}

/// An outbox run inside a real wallet schema, which stop reads for local
/// evidence.
fn stop_candidate_test_run() -> (tempfile::TempDir, String, String, String) {
    let run = create_outbox_receipt_test_run(69_120);
    crate::wallet::keys::ensure_db_initialized(&run.1, WalletNetwork::Test).unwrap();
    run
}

/// Answers stop's chain reads from fixed values and records every block-hash
/// request. It never answers the chain tip: none of these cases need it.
#[derive(Default)]
struct FakeStopChain {
    current_hash: Option<zcash_primitives::block::BlockHash>,
    hash_requests: Vec<u32>,
}

impl MigrationStopChain for FakeStopChain {
    async fn tip_height(&mut self) -> Result<u32, String> {
        panic!("stop must not read the chain tip without a legacy row")
    }

    async fn block_hash(
        &mut self,
        height: u32,
    ) -> Result<zcash_primitives::block::BlockHash, String> {
        self.hash_requests.push(height);
        self.current_hash
            .ok_or_else(|| "lightwalletd unavailable".to_string())
    }
}

fn stop_with_native_attempts(
    chain: &mut FakeStopChain,
    db_path: &str,
    run_id: &str,
    attempted: &[String],
) -> Result<migration::StopEvidence, String> {
    tokio::runtime::Runtime::new()
        .unwrap()
        .block_on(reconcile_migration_stop_candidates(
            chain,
            db_path,
            WalletNetwork::Test,
            MIGRATION_TEST_ACCOUNT,
            run_id,
            attempted,
        ))
}

fn remaining_stop_candidate_txids(db_path: &str, run_id: &str) -> Vec<String> {
    migration::scheduled_migration_stop_candidates(
        db_path,
        MIGRATION_TEST_ACCOUNT,
        WalletNetwork::Test,
        run_id,
    )
    .unwrap()
    .into_iter()
    .map(|candidate| candidate.txid_hex)
    .collect()
}

fn seed_local_transaction_bytes(db_path: &str, txid_hex: &str) {
    Connection::open(db_path)
        .unwrap()
        .execute(
            "INSERT INTO transactions (txid, raw, expiry_height, min_observed_height)
             VALUES (?1, ?2, 69120, 100)
             ON CONFLICT(txid) DO UPDATE SET raw = excluded.raw,
                 expiry_height = excluded.expiry_height,
                 min_observed_height = excluded.min_observed_height",
            params![hex::decode(txid_hex).unwrap(), vec![5u8, 6, 7, 8]],
        )
        .unwrap();
}

const SEEDED_BLOCK_HASH: [u8; 32] = [0x42; 32];

fn seed_block(conn: &Connection, height: u32) {
    conn.execute(
        "INSERT INTO blocks (height, hash, time, sapling_tree, sapling_commitment_tree_size)
         VALUES (?1, ?2, 0, X'', 0)",
        params![height, SEEDED_BLOCK_HASH.to_vec()],
    )
    .unwrap();
}

/// Sets the wallet's chain tip, which decides whether a stored transaction
/// has expired, without marking any block scanned.
fn seed_chain_tip(db_path: &str, height: u32) {
    Connection::open(db_path)
        .unwrap()
        .execute(
            "INSERT INTO scan_queue (block_range_start, block_range_end, priority)
             VALUES (0, ?1, 0)
             ON CONFLICT (block_range_start) DO UPDATE SET block_range_end = excluded.block_range_end",
            params![height + 1],
        )
        .unwrap();
}

fn seed_local_mined_transaction(db_path: &str, txid_hex: &str, height: u32) {
    let conn = Connection::open(db_path).unwrap();
    seed_block(&conn, height);
    conn.execute(
        "INSERT INTO transactions (txid, block, mined_height, min_observed_height)
         VALUES (?1, ?2, ?2, ?2)",
        params![hex::decode(txid_hex).unwrap(), height],
    )
    .unwrap();
}

/// Makes `block_fully_scanned` report `height`: a wallet birthday, one
/// Scanned range starting at it, and the range's terminal block.
fn seed_fully_scanned_through(db_path: &str, height: u32) {
    let seed =
        crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic()).unwrap();
    crate::wallet::keys::init_db_and_create_account(
        db_path,
        WalletNetwork::Test,
        &seed,
        Some(100),
        "scanned",
    )
    .unwrap();
    let conn = Connection::open(db_path).unwrap();
    conn.execute("DELETE FROM scan_queue", []).unwrap();
    conn.execute(
        "INSERT INTO scan_queue (block_range_start, block_range_end, priority)
         VALUES (100, ?1, 10)",
        params![height + 1],
    )
    .unwrap();
    seed_block(&conn, height);
}

#[test]
fn attempted_stop_candidate_without_local_evidence_blocks_without_network() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    let mut chain = FakeStopChain::default();

    let error = stop_with_native_attempts(
        &mut chain,
        &db_path,
        &run_id,
        std::slice::from_ref(&pending_txid),
    )
    .unwrap_err();

    assert!(
        error.starts_with(&format!(
            "Migration cannot stop until transaction {pending_txid} is recorded locally or expires at block 69120."
        )),
        "{error}"
    );
    assert!(chain.hash_requests.is_empty());
}

#[test]
fn stop_accepts_an_attempted_transaction_the_wallet_already_stores() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_local_transaction_bytes(&db_path, &pending_txid);
    seed_chain_tip(&db_path, 100);
    let mut chain = FakeStopChain::default();

    let evidence = stop_with_native_attempts(
        &mut chain,
        &db_path,
        &run_id,
        std::slice::from_ref(&pending_txid),
    )
    .unwrap();

    assert_eq!(evidence.tracked, vec![tracked_pending(&pending_txid)]);
    assert!(chain.hash_requests.is_empty());
}

#[test]
fn stop_blocks_on_a_split_known_only_from_scanning() {
    let (_temp_dir, db_path, run_id, _) = stop_candidate_test_run();
    let stage_txid = "10".repeat(32);
    seed_local_mined_transaction(&db_path, &stage_txid, 95);
    seed_chain_tip(&db_path, 100);
    let mut chain = FakeStopChain::default();

    // Scanning records no expiry, so a reorg that unmines it would release the
    // inputs long before the transaction expires.
    let error = stop_with_native_attempts(
        &mut chain,
        &db_path,
        &run_id,
        std::slice::from_ref(&stage_txid),
    )
    .unwrap_err();

    assert!(
        error.contains("recorded locally or expires at block 120"),
        "{error}"
    );
    assert!(remaining_stop_candidate_txids(&db_path, &run_id).contains(&stage_txid));
    assert!(chain.hash_requests.is_empty());
}

#[test]
fn stored_stop_transaction_holds_inputs_through_its_expiry_after_a_reorg() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_block(&Connection::open(&db_path).unwrap(), 101);
    Connection::open(&db_path)
        .unwrap()
        .execute(
            "INSERT INTO transactions (txid, raw, block, mined_height, expiry_height, min_observed_height)
             VALUES (?1, X'05060708', 101, 101, 69120, 100)
             ON CONFLICT(txid) DO UPDATE SET raw = excluded.raw,
                 block = excluded.block, mined_height = excluded.mined_height,
                 expiry_height = excluded.expiry_height,
                 min_observed_height = excluded.min_observed_height",
            params![hex::decode(&pending_txid).unwrap()],
        )
        .unwrap();
    seed_chain_tip(&db_path, 110);
    let evidence = stop_with_native_attempts(
        &mut FakeStopChain::default(),
        &db_path,
        &run_id,
        std::slice::from_ref(&pending_txid),
    )
    .unwrap();
    assert_eq!(evidence.tracked, vec![tracked_pending(&pending_txid)]);

    // A reorg unmines it, and the tip moves past the default expiry window
    // counted from its first sighting, but not past its own expiry.
    let conn = Connection::open(&db_path).unwrap();
    conn.execute(
        "UPDATE transactions SET block = NULL, mined_height = NULL WHERE txid = ?1",
        params![hex::decode(&pending_txid).unwrap()],
    )
    .unwrap();
    seed_chain_tip(&db_path, 100 + 41);

    // The wallet keeps its actual expiry, so its inputs stay spent.
    let expiry: Option<u32> = conn
        .query_row(
            "SELECT expiry_height FROM transactions WHERE txid = ?1",
            params![hex::decode(&pending_txid).unwrap()],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(expiry, Some(69_120));
    assert!(
        migration::stop_candidate_holds_inputs(&conn, &pending_txid, 69_120, Some(141)).unwrap()
    );
    abandon_with(&db_path, &run_id, &evidence).unwrap();
}

#[test]
fn stop_discards_a_transaction_absent_through_its_expiry_on_the_current_chain() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_fully_scanned_through(&db_path, 69_120);
    let mut chain = FakeStopChain {
        current_hash: Some(zcash_primitives::block::BlockHash(SEEDED_BLOCK_HASH)),
        ..FakeStopChain::default()
    };

    stop_with_native_attempts(&mut chain, &db_path, &run_id, &[pending_txid]).unwrap();

    // Only the wallet's scanned height is sent, never a transaction ID.
    assert_eq!(chain.hash_requests, vec![69_120]);
}

#[test]
fn stop_blocks_when_a_reorg_replaced_the_scanned_blocks() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_fully_scanned_through(&db_path, 69_120);
    let mut chain = FakeStopChain {
        current_hash: Some(zcash_primitives::block::BlockHash([0x43; 32])),
        ..FakeStopChain::default()
    };

    let error =
        stop_with_native_attempts(&mut chain, &db_path, &run_id, &[pending_txid]).unwrap_err();

    assert!(error.contains("syncs the current chain"), "{error}");
}

#[test]
fn stop_checks_the_current_chain_for_a_stored_transaction_past_its_expiry() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_local_transaction_bytes(&db_path, &pending_txid);
    // The wallet's tip has passed the expiry, so it no longer holds the inputs.
    seed_fully_scanned_through(&db_path, 69_120);

    let mut reorged = FakeStopChain {
        current_hash: Some(zcash_primitives::block::BlockHash([0x43; 32])),
        ..FakeStopChain::default()
    };
    let error = stop_with_native_attempts(
        &mut reorged,
        &db_path,
        &run_id,
        std::slice::from_ref(&pending_txid),
    )
    .unwrap_err();
    assert!(error.contains("syncs the current chain"), "{error}");

    let mut current = FakeStopChain {
        current_hash: Some(zcash_primitives::block::BlockHash(SEEDED_BLOCK_HASH)),
        ..FakeStopChain::default()
    };
    stop_with_native_attempts(&mut current, &db_path, &run_id, &[pending_txid]).unwrap();
    assert_eq!(current.hash_requests, vec![69_120]);
}

fn tracked_pending(txid_hex: &str) -> migration::TrackedStopTransaction {
    migration::TrackedStopTransaction {
        kind: migration::MigrationStopCandidateKind::MigrationTransaction,
        txid_hex: txid_hex.to_string(),
        expiry_height: 69_120,
    }
}

fn abandon_with(
    db_path: &str,
    run_id: &str,
    evidence: &migration::StopEvidence,
) -> Result<(), String> {
    migration::abandon_run(
        db_path,
        MIGRATION_TEST_ACCOUNT,
        WalletNetwork::Test,
        run_id,
        evidence,
    )
}

#[test]
fn abandon_accepts_stop_evidence_that_still_holds() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_local_transaction_bytes(&db_path, &pending_txid);
    seed_chain_tip(&db_path, 100);
    let evidence = stop_with_native_attempts(
        &mut FakeStopChain::default(),
        &db_path,
        &run_id,
        std::slice::from_ref(&pending_txid),
    )
    .unwrap();

    abandon_with(&db_path, &run_id, &evidence).unwrap();

    // Abandon keeps the tracked transaction's row as broadcasted.
    let status: String = Connection::open(&db_path)
        .unwrap()
        .query_row(
            "SELECT status FROM vizor_migration_pending_txs WHERE txid_hex = ?1",
            params![pending_txid],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(status, "broadcasted");
}

#[test]
fn abandon_rechecks_that_a_stored_transaction_is_still_unexpired() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_local_transaction_bytes(&db_path, &pending_txid);
    seed_chain_tip(&db_path, 100);
    let evidence = stop_with_native_attempts(
        &mut FakeStopChain::default(),
        &db_path,
        &run_id,
        std::slice::from_ref(&pending_txid),
    )
    .unwrap();
    assert_eq!(evidence.tracked, vec![tracked_pending(&pending_txid)]);

    // A sync moves the wallet's tip past the expiry before abandon runs, so
    // the wallet no longer holds the inputs.
    seed_chain_tip(&db_path, 69_120);

    let error = abandon_with(&db_path, &run_id, &evidence).unwrap_err();
    assert!(error.contains("chain changed"), "{error}");

    // The failed attempt left the transaction unmarked, so a retry must prove
    // it again instead of skipping it.
    assert!(remaining_stop_candidate_txids(&db_path, &run_id).contains(&pending_txid));
    let error = stop_with_native_attempts(
        &mut FakeStopChain::default(),
        &db_path,
        &run_id,
        std::slice::from_ref(&pending_txid),
    )
    .unwrap_err();
    assert!(error.contains("expires at block 69120"), "{error}");
}

#[test]
fn abandon_rechecks_the_verified_scanned_block() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_fully_scanned_through(&db_path, 69_120);
    let mut chain = FakeStopChain {
        current_hash: Some(zcash_primitives::block::BlockHash(SEEDED_BLOCK_HASH)),
        ..FakeStopChain::default()
    };
    let evidence =
        stop_with_native_attempts(&mut chain, &db_path, &run_id, &[pending_txid]).unwrap();
    assert_eq!(evidence.verified_scan, Some((69_120, SEEDED_BLOCK_HASH)));

    // A reorg replaces the verified block before abandon runs.
    Connection::open(&db_path)
        .unwrap()
        .execute(
            "UPDATE blocks SET hash = ?1 WHERE height = 69120",
            params![vec![0x43u8; 32]],
        )
        .unwrap();

    let error = abandon_with(&db_path, &run_id, &evidence).unwrap_err();
    assert!(error.contains("chain changed"), "{error}");
}

#[test]
fn stop_blocks_when_the_current_chain_cannot_be_read() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_fully_scanned_through(&db_path, 69_120);
    let mut chain = FakeStopChain::default();

    let error =
        stop_with_native_attempts(&mut chain, &db_path, &run_id, &[pending_txid]).unwrap_err();

    assert_eq!(error, "lightwalletd unavailable");
}

#[test]
fn stop_blocks_while_scanning_has_not_reached_the_expiry() {
    let (_temp_dir, db_path, run_id, pending_txid) = stop_candidate_test_run();
    seed_fully_scanned_through(&db_path, 69_119);
    let mut chain = FakeStopChain::default();

    let error =
        stop_with_native_attempts(&mut chain, &db_path, &run_id, &[pending_txid]).unwrap_err();

    assert!(error.contains("expires at block 69120"), "{error}");
    assert!(chain.hash_requests.is_empty());
}

#[test]
fn legacy_attempt_state_reconciles_only_after_its_broadcast_height() {
    let candidate = migration::MigrationStopCandidate {
        kind: migration::MigrationStopCandidateKind::MigrationTransaction,
        txid_hex: "10".repeat(32),
        broadcast_height: 200,
        expiry_height: 69_120,
        attempt_state: migration::MigrationBroadcastAttemptState::UnknownLegacy,
    };

    assert!(!migration_stop_candidate_requires_reconciliation(
        &candidate,
        false,
        Some(199),
    ));
    assert!(migration_stop_candidate_requires_reconciliation(
        &candidate,
        false,
        Some(200),
    ));
    assert!(migration_stop_candidate_requires_reconciliation(
        &candidate,
        true,
        Some(199),
    ));
    // Without a tip, a legacy row fails closed as attempted.
    assert!(migration_stop_candidate_requires_reconciliation(
        &candidate, false, None,
    ));
}

#[test]
fn unbroadcast_recovery_requires_scheduled_transactions_past_the_safety_window() {
    let scheduled = migration::UnbroadcastMigrationRecoveryCandidate {
        txid_hex: "10".repeat(32),
        status: "scheduled".to_string(),
        scheduled_height: 100,
    };

    assert_eq!(
        validate_unbroadcast_migration_recovery_candidates(std::slice::from_ref(&scheduled), 109,)
            .unwrap_err(),
        "Migration recovery must wait until block 110"
    );
    validate_unbroadcast_migration_recovery_candidates(&[scheduled], 110).unwrap();
}

#[test]
fn unbroadcast_recovery_rejects_a_transaction_marked_as_broadcasted() {
    let broadcasted = migration::UnbroadcastMigrationRecoveryCandidate {
        txid_hex: "20".repeat(32),
        status: "broadcasted".to_string(),
        scheduled_height: 100,
    };

    assert_eq!(
        validate_unbroadcast_migration_recovery_candidates(&[broadcasted], 200).unwrap_err(),
        format!(
            "Migration transaction {} was already marked as broadcasted",
            "20".repeat(32)
        )
    );
}

#[test]
fn rejected_outbox_receipt_after_the_upgrade_stops_run() {
    let (_temp_dir, db_path, run_id, pending_txid) = create_outbox_receipt_test_run(69_120);
    let last_pre_nu7_height = 4_465_025;

    reconcile_orchard_migration_outbox_receipt(
        &db_path,
        WalletNetwork::Test,
        MIGRATION_TEST_ACCOUNT,
        &run_id,
        &pending_txid,
        "rejected",
        last_pre_nu7_height,
        Some("bad-tx-consensus-branch-id"),
        Vec::new(),
        None,
    )
    .unwrap();

    let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
    let phase: String = conn
        .query_row(
            "SELECT phase FROM vizor_migration_runs WHERE run_id = ?1",
            params![run_id],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(phase, migration::PHASE_STOPPED_BY_UPGRADE);

    // Later receipts for the stopped run are acknowledged without storing.
    reconcile_orchard_migration_outbox_receipt(
        &db_path,
        WalletNetwork::Test,
        MIGRATION_TEST_ACCOUNT,
        &run_id,
        &pending_txid,
        "accepted",
        last_pre_nu7_height,
        None,
        Vec::new(),
        Some(vec![1, 2, 3]),
    )
    .unwrap();
}

#[test]
fn rejected_outbox_receipt_retires_run_idempotently() {
    let (_temp_dir, db_path, run_id, pending_txid) = create_outbox_receipt_test_run(69_120);

    for _ in 0..2 {
        reconcile_orchard_migration_outbox_receipt(
            &db_path,
            WalletNetwork::Test,
            MIGRATION_TEST_ACCOUNT,
            &run_id,
            &pending_txid,
            "rejected",
            100,
            Some("policy reject"),
            Vec::new(),
            None,
        )
        .unwrap();
    }

    assert!(
        migration::active_migration_run(&db_path, MIGRATION_TEST_ACCOUNT, WalletNetwork::Test,)
            .unwrap()
            .is_none()
    );
    let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
    let phase: String = conn
        .query_row(
            "SELECT phase FROM vizor_migration_runs WHERE run_id = ?1",
            params![run_id],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(phase, migration::PHASE_FAILED_TERMINAL);
}

#[test]
fn expired_outbox_receipt_marks_parts_for_resign_at_remote_height() {
    let (_temp_dir, db_path, run_id, pending_txid) = create_outbox_receipt_test_run(69_120);

    for _ in 0..2 {
        reconcile_orchard_migration_outbox_receipt(
            &db_path,
            WalletNetwork::Test,
            MIGRATION_TEST_ACCOUNT,
            &run_id,
            &pending_txid,
            "expired",
            69_120,
            None,
            Vec::new(),
            None,
        )
        .unwrap();
    }

    let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
    let (phase, status): (String, String) = conn
        .query_row(
            "SELECT r.phase, p.status
             FROM vizor_migration_runs r
             JOIN vizor_migration_pending_txs p ON p.run_id = r.run_id
             WHERE r.run_id = ?1",
            params![run_id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .unwrap();
    assert_eq!(phase, migration::PHASE_READY_TO_MIGRATE);
    assert_eq!(status, "needs_resign");
}

#[test]
fn accepted_outbox_receipt_requires_the_native_raw_transaction() {
    let (_temp_dir, db_path, run_id, pending_txid) = create_outbox_receipt_test_run(69_120);

    let error = reconcile_orchard_migration_outbox_receipt(
        &db_path,
        WalletNetwork::Test,
        MIGRATION_TEST_ACCOUNT,
        &run_id,
        &pending_txid,
        "accepted",
        100,
        None,
        Vec::new(),
        None,
    )
    .unwrap_err();

    assert_eq!(
        error,
        "Accepted migration outbox receipt is missing its raw transaction"
    );
}

#[test]
fn accepted_outbox_receipt_recovers_a_part_marked_for_resign() {
    let (_temp_dir, db_path, run_id, pending_txid) = create_outbox_receipt_test_run(69_120);

    reconcile_orchard_migration_outbox_receipt(
        &db_path,
        WalletNetwork::Test,
        MIGRATION_TEST_ACCOUNT,
        &run_id,
        &pending_txid,
        "expired",
        69_120,
        None,
        Vec::new(),
        None,
    )
    .unwrap();

    migration::apply_accepted_migration_outbox_receipt(
        &db_path,
        MIGRATION_TEST_ACCOUNT,
        WalletNetwork::Test,
        &run_id,
        &pending_txid,
        69_121,
        &[],
    )
    .unwrap();

    let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
    let status: String = conn
        .query_row(
            "SELECT status FROM vizor_migration_pending_txs
             WHERE run_id = ?1 AND txid_hex = ?2",
            params![run_id, pending_txid],
            |row| row.get(0),
        )
        .unwrap();
    assert_eq!(status, "broadcasted");
}

#[test]
fn send_proposals_use_v6_after_nu6_3() {
    let network = WalletNetwork::Regtest;
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    let v2_only = SelectedOrchardNoteVersions {
        has_v2: true,
        has_v3: false,
    };

    // Pass-1 ceiling: no explicit version before activation, V6 after.
    let before = proposed_tx_version_for_send(network, TargetHeight::from(1));
    let after = proposed_tx_version_for_send(network, TargetHeight::from(2));
    assert_eq!(before, None);
    assert_eq!(after, Some(TxVersion::V6));

    // The pass-2 decision keys off that ceiling: a V2-only selection with a
    // non-Orchard payment downgrades a post-activation V6 proposal, never a
    // pre-activation one.
    assert!(should_downgrade_send_to_legacy_v5(after, &v2_only, false));
    assert!(!should_downgrade_send_to_legacy_v5(before, &v2_only, false));
}

#[test]
fn v5_downgrade_requires_v6_ceiling_and_v2_only_spends() {
    let versions = |has_v2, has_v3| SelectedOrchardNoteVersions { has_v2, has_v3 };

    // Canonical downgrade case: V6 ceiling, V2-only spends, non-Orchard
    // recipient.
    assert!(should_downgrade_send_to_legacy_v5(
        Some(TxVersion::V6),
        &versions(true, false),
        false,
    ));
    // Shielded-Orchard recipient: a legacy-V5 build would fail with
    // CrossAddressDisabled, so stay V6 even for V2-only spends.
    assert!(!should_downgrade_send_to_legacy_v5(
        Some(TxVersion::V6),
        &versions(true, false),
        true,
    ));
    // V3-only and mixed selections keep V6 (mixed keeps the V3 change).
    assert!(!should_downgrade_send_to_legacy_v5(
        Some(TxVersion::V6),
        &versions(false, true),
        false,
    ));
    assert!(!should_downgrade_send_to_legacy_v5(
        Some(TxVersion::V6),
        &versions(true, true),
        false,
    ));
    // No Orchard spends at all: nothing to preserve, keep V6.
    assert!(!should_downgrade_send_to_legacy_v5(
        Some(TxVersion::V6),
        &versions(false, false),
        false,
    ));
    // Pre-activation (no pass-1 ceiling) proposals are never rewritten.
    assert!(!should_downgrade_send_to_legacy_v5(
        None,
        &versions(true, false),
        false,
    ));
    assert!(!should_downgrade_send_to_legacy_v5(
        Some(TxVersion::V5),
        &versions(true, false),
        false,
    ));
}

/// Fabricates a transparent-recipient proposal spending one Orchard note
/// per entry in `versions` (plus a lone Sapling note when `versions` is
/// empty, so the proposal still has a shielded input), mirroring
/// `transparent_recipient_send_max_proposal_spends_shielded_notes`.
fn fabricated_shielded_spend_proposal(
    versions: &[orchard::note::NoteVersion],
) -> Proposal<WalletFeeRule, u32> {
    let network = WalletNetwork::Regtest;
    let orchard_notes = versions
        .iter()
        .enumerate()
        .map(|(index, version)| {
            let sk = orchard::keys::SpendingKey::from_bytes([7 + index as u8; 32]).unwrap();
            let fvk = orchard::keys::FullViewingKey::from(&sk);
            let recipient = fvk.address_at(0u32, orchard::keys::Scope::External);
            let rho = orchard::note::Rho::from_bytes(&[1; 32]).unwrap();
            let rseed = (0u8..=255)
                .find_map(|b| orchard::note::RandomSeed::from_bytes([b; 32], &rho).into_option())
                .expect("test rseed");
            let note = orchard::Note::from_parts(
                recipient,
                orchard::value::NoteValue::from_raw(100_000),
                rho,
                rseed,
                *version,
            )
            .unwrap();
            ReceivedNote::from_parts(
                index as u32,
                TxId::from_bytes([index as u8; 32]),
                0,
                note,
                zip32::Scope::External,
                Position::from(index as u64),
                Some(BlockHeight::from_u32(20)),
                None,
            )
        })
        .collect::<Vec<_>>();
    let sapling_notes = if orchard_notes.is_empty() {
        let spending_key = sapling_crypto::zip32::ExtendedSpendingKey::master(&[7u8; 32]);
        let (_, recipient) = spending_key.default_address();
        let note = sapling_crypto::Note::from_parts(
            recipient,
            sapling_crypto::value::NoteValue::from_raw(100_000),
            sapling_crypto::Rseed::AfterZip212([3u8; 32]),
        );
        vec![ReceivedNote::from_parts(
            100u32,
            TxId::from_bytes([100u8; 32]),
            0,
            note,
            zip32::Scope::External,
            Position::from(0u64),
            Some(BlockHeight::from_u32(20)),
            None,
        )]
    } else {
        vec![]
    };
    let recipient = Address::Transparent(taddr(9)).to_zcash_address(&network);

    build_transparent_recipient_send_max_proposal_from_notes(
        network,
        TargetHeight::from(BlockHeight::from_u32(1_000)),
        BlockHeight::from_u32(900),
        recipient,
        None,
        ReceivedNotes::new(sapling_notes, orchard_notes, vec![]),
        ConservativeZip317FeeRule::for_target(
            &crate::wallet::network::WalletNetwork::Regtest,
            zcash_protocol::consensus::BlockHeight::from_u32(120),
        ),
    )
    .expect("fabricated proposal should build")
}

/// Fabricates a single-step proposal that spends one V2 Orchard note and
/// pays a recipient in `payment_pool`, so `payment_pools()` reflects the
/// requested recipient pool. Used to exercise
/// [`proposal_has_orchard_payment`] and the recipient-pool guard.
fn fabricated_proposal_with_payment_pool(payment_pool: PoolType) -> Proposal<WalletFeeRule, u32> {
    let network = WalletNetwork::Regtest;
    let sk = orchard::keys::SpendingKey::from_bytes([7; 32]).unwrap();
    let fvk = orchard::keys::FullViewingKey::from(&sk);
    let orchard_recipient = fvk.address_at(0u32, orchard::keys::Scope::External);
    let rho = orchard::note::Rho::from_bytes(&[1; 32]).unwrap();
    let rseed = (0u8..=255)
        .find_map(|b| orchard::note::RandomSeed::from_bytes([b; 32], &rho).into_option())
        .expect("test rseed");
    let note = orchard::Note::from_parts(
        orchard_recipient,
        orchard::value::NoteValue::from_raw(100_000),
        rho,
        rseed,
        orchard::note::NoteVersion::V2,
    )
    .unwrap();
    let received_note = ReceivedNote::from_parts(
        0u32,
        TxId::from_bytes([0u8; 32]),
        0,
        note,
        zip32::Scope::External,
        Position::from(0u64),
        Some(BlockHeight::from_u32(20)),
        None,
    );

    // Recipient address matches the requested payment pool.
    let to = match payment_pool {
        PoolType::Transparent => Address::Transparent(taddr(9)).to_zcash_address(&network),
        PoolType::Shielded(ShieldedPool::Orchard) => {
            let ua = zcash_keys::address::UnifiedAddress::from_receivers(
                Some(orchard_recipient),
                None,
                None,
                None,
                None,
            )
            .expect("UA with an Orchard receiver is valid");
            Address::from(ua).to_zcash_address(&network)
        }
        PoolType::Shielded(ShieldedPool::Sapling) => {
            let esk = sapling_crypto::zip32::ExtendedSpendingKey::master(&[9u8; 32]);
            let (_, sapling_recipient) = esk.default_address();
            Address::from(sapling_recipient).to_zcash_address(&network)
        }
        PoolType::Shielded(ShieldedPool::Ironwood) => {
            unreachable!("this fixture never requests Ironwood payments")
        }
    };

    // No change: amount + fee must equal the single 100_000-zat input, or
    // `Proposal::single_step` rejects the unbalanced proposal.
    let fee = Zatoshis::const_from_u64(10_000);
    let amount = Zatoshis::const_from_u64(90_000);
    let payment = Payment::new(to, Some(amount), None, None, None, vec![]).unwrap();
    let request = TransactionRequest::new(vec![payment]).unwrap();
    // `ShieldedInputs` wants `ReceivedNote<_, wallet::Note>`; wrap the
    // orchard-typed note through `ReceivedNotes::into_vec` to get that form.
    let notes = ReceivedNotes::new(vec![], vec![received_note], vec![]).into_vec(&RetainAllNotes);
    let shielded_inputs = ShieldedInputs::from_parts(nonempty::NonEmpty::from_vec(notes).unwrap());
    let balance = TransactionBalance::new(vec![], fee).unwrap();

    Proposal::single_step(
        request,
        BTreeMap::from([(0usize, payment_pool)]),
        vec![],
        Some(shielded_inputs),
        BlockHeight::from_u32(900),
        balance,
        ConservativeZip317FeeRule::for_target(
            &crate::wallet::network::WalletNetwork::Regtest,
            zcash_protocol::consensus::BlockHeight::from_u32(120),
        ),
        TargetHeight::from(BlockHeight::from_u32(1_000)),
        ConfirmationsPolicy::default(),
        false,
        false,
    )
    .expect("fabricated payment-pool proposal should build")
}

#[test]
fn sapling_deposits_are_refused_once_nu8_is_active() {
    use zcash_protocol::consensus::NetworkUpgrade;

    let sapling = fabricated_proposal_with_payment_pool(PoolType::SAPLING);
    let orchard = fabricated_proposal_with_payment_pool(PoolType::ORCHARD);
    let target = BlockHeight::from(sapling.min_target_height());
    let nu8_active = crate::wallet::network::RuntimeNetwork::with_upgrade_activation(
        WalletNetwork::Regtest,
        NetworkUpgrade::Nu8,
        target,
    );
    let nu8_pending = crate::wallet::network::RuntimeNetwork::with_upgrade_activation(
        WalletNetwork::Regtest,
        NetworkUpgrade::Nu8,
        target + 1,
    );

    assert_eq!(
        refuse_sapling_deposit_after_nu8(&nu8_active, &sapling)
            .unwrap_err()
            .code,
        Some(crate::wallet::failure::FailureCode::SaplingDepositAfterNu8)
    );
    assert!(refuse_sapling_deposit_after_nu8(&nu8_pending, &sapling).is_ok());
    assert!(refuse_sapling_deposit_after_nu8(&nu8_active, &orchard).is_ok());
}

#[test]
fn proposal_has_orchard_payment_detects_recipient_pool() {
    // Orchard recipient => Orchard payment.
    assert!(proposal_has_orchard_payment(
        &fabricated_proposal_with_payment_pool(PoolType::Shielded(ShieldedPool::Orchard)),
    ));
    // Transparent recipient (Orchard change is not a payment pool) => none.
    assert!(!proposal_has_orchard_payment(
        &fabricated_proposal_with_payment_pool(PoolType::Transparent),
    ));
    // Sapling recipient => not an Orchard payment.
    assert!(!proposal_has_orchard_payment(
        &fabricated_proposal_with_payment_pool(PoolType::Shielded(ShieldedPool::Sapling)),
    ));
    // Change-only send-max proposal (transparent recipient, Orchard spend)
    // has no Orchard payment pool either.
    assert!(!proposal_has_orchard_payment(
        &fabricated_shielded_spend_proposal(&[orchard::note::NoteVersion::V2]),
    ));
}

#[test]
fn orchard_recipient_v2_send_keeps_v6_without_rerun() {
    // V2-only spend paying a shielded-Orchard recipient: must stay V6 (a V5
    // build would fail with CrossAddressDisabled), and the re-proposal
    // closure must never run.
    let pass1 = fabricated_proposal_with_payment_pool(PoolType::Shielded(ShieldedPool::Orchard));

    let (_, tx_version) = propose_with_note_version_downgrade(pass1, Some(TxVersion::V6), |_| {
        panic!("re-proposal must not run for a shielded-Orchard recipient")
    });

    assert_eq!(tx_version, Some(TxVersion::V6));
}

#[test]
fn transparent_recipient_v2_send_downgrades_to_v5() {
    // Contrast with the Orchard-recipient case: a transparent recipient with
    // the same V2-only spend downgrades to V5.
    let pass1 = fabricated_proposal_with_payment_pool(PoolType::Transparent);
    let rerun = fabricated_proposal_with_payment_pool(PoolType::Transparent);

    let (_, tx_version) =
        propose_with_note_version_downgrade(pass1, Some(TxVersion::V6), move |requested| {
            assert_eq!(requested, Some(TxVersion::V5));
            Ok(rerun)
        });

    assert_eq!(tx_version, Some(TxVersion::V5));
}

#[test]
fn proposal_selected_orchard_note_versions_detects_spent_versions() {
    use orchard::note::NoteVersion;

    let v2_only = proposal_selected_orchard_note_versions(&fabricated_shielded_spend_proposal(&[
        NoteVersion::V2,
    ]));
    assert!(v2_only.has_v2 && !v2_only.has_v3);

    let v3_only = proposal_selected_orchard_note_versions(&fabricated_shielded_spend_proposal(&[
        NoteVersion::V3,
    ]));
    assert!(!v3_only.has_v2 && v3_only.has_v3);

    let mixed = proposal_selected_orchard_note_versions(&fabricated_shielded_spend_proposal(&[
        NoteVersion::V2,
        NoteVersion::V3,
    ]));
    assert!(mixed.has_v2 && mixed.has_v3);

    // Sapling-only selection: no Orchard notes at all.
    let none = proposal_selected_orchard_note_versions(&fabricated_shielded_spend_proposal(&[]));
    assert!(!none.has_v2 && !none.has_v3);
}

#[test]
fn v5_rerun_falls_back_to_v6_proposal_on_failure() {
    let pass1 = fabricated_shielded_spend_proposal(&[orchard::note::NoteVersion::V2]);
    let pass1_fee = proposal_fee_zatoshi(&pass1);
    let rerun_calls = std::cell::Cell::new(0);

    let (proposal, tx_version) =
        propose_with_note_version_downgrade(pass1, Some(TxVersion::V6), |requested| {
            rerun_calls.set(rerun_calls.get() + 1);
            assert_eq!(requested, Some(TxVersion::V5));
            Err("simulated re-proposal failure".to_string())
        });

    // The failed downgrade keeps the pass-1 proposal under its V6 version.
    assert_eq!(rerun_calls.get(), 1);
    assert_eq!(tx_version, Some(TxVersion::V6));
    assert_eq!(proposal_fee_zatoshi(&proposal), pass1_fee);
}

#[test]
fn v5_rerun_returns_reproposed_v5_proposal_on_success() {
    use orchard::note::NoteVersion;

    let pass1 = fabricated_shielded_spend_proposal(&[NoteVersion::V2]);
    let rerun = fabricated_shielded_spend_proposal(&[NoteVersion::V2, NoteVersion::V2]);

    let (proposal, tx_version) =
        propose_with_note_version_downgrade(pass1, Some(TxVersion::V6), move |_| Ok(rerun));

    assert_eq!(tx_version, Some(TxVersion::V5));
    // The returned proposal is the re-proposed one (two spends, not one).
    let selected: Vec<_> = proposal
        .steps()
        .iter()
        .flat_map(|step| step.shielded_inputs().into_iter())
        .flat_map(|inputs| inputs.notes().iter())
        .collect();
    assert_eq!(selected.len(), 2);
}

#[test]
fn v3_only_spends_keep_v6_without_rerun() {
    let pass1 = fabricated_shielded_spend_proposal(&[orchard::note::NoteVersion::V3]);

    let (_, tx_version) = propose_with_note_version_downgrade(pass1, Some(TxVersion::V6), |_| {
        panic!("re-proposal must not run for a V3-only selection")
    });

    assert_eq!(tx_version, Some(TxVersion::V6));
}

// `estimate_send_max` deliberately quotes at the pass-1 V6 ceiling and does
// NOT apply the V2->V5 downgrade, so the quoted max is always realizable by
// `propose_send` (whose pass-1 is hard-gated at V6). A cheaper V5-priced max
// would over-quote for V2-only wallets and fail `propose_send` with
// InsufficientFunds. This test pins that policy: the same V2-only
// transparent-recipient max proposal that send-max builds *would* be
// downgraded by the shared decision, and the value send-max returns is the
// V6-ceiling summary, unchanged by any downgrade.
#[test]
fn estimate_send_max_stays_at_v6_ceiling_for_v2_only_spends() {
    // The pass-1 proposal send-max builds for a V2-only spend to a
    // transparent recipient.
    let pass1 = fabricated_shielded_spend_proposal(&[orchard::note::NoteVersion::V2]);

    // The shared decision WOULD downgrade this (V6 ceiling, V2-only spends,
    // transparent recipient), confirming send-max is intentionally opting
    // out rather than the case being ineligible.
    assert!(should_downgrade_send_to_legacy_v5(
        Some(TxVersion::V6),
        &proposal_selected_orchard_note_versions(&pass1),
        proposal_has_orchard_payment(&pass1),
    ));

    // The value send-max returns is the V6-ceiling summary. Running the
    // shared downgrade helper here (as the removed code did) would have
    // produced a different, V5-priced result; send-max must return the
    // undowngraded V6 summary instead.
    let v6_summary = summarize_send_max_proposal(&pass1).unwrap();
    let (downgraded, downgraded_version) =
        propose_with_note_version_downgrade(pass1, Some(TxVersion::V6), |tx_version| {
            assert_eq!(tx_version, Some(TxVersion::V5));
            // Stand in for a cheaper V5 re-proposal so the two paths differ.
            Ok(fabricated_shielded_spend_proposal(&[
                orchard::note::NoteVersion::V2,
                orchard::note::NoteVersion::V2,
            ]))
        });
    // Sanity: the downgrade path really does diverge from what send-max
    // returns (different selection/amount), so the assertion below is
    // meaningful rather than vacuous.
    assert_eq!(downgraded_version, Some(TxVersion::V5));
    assert_ne!(
        summarize_send_max_proposal(&downgraded)
            .unwrap()
            .amount_zatoshi,
        v6_summary.amount_zatoshi,
    );
}

#[test]
fn keystone_transparent_shielding_pczt_is_refused_before_nu6_3() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(200).unwrap();
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_str().unwrap();
    let network = WalletNetwork::Regtest;
    let mnemonic = crate::wallet::keys::generate_mnemonic();
    let seed = crate::wallet::keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (account_uuid, _) =
        crate::wallet::keys::init_db_and_create_account(db_path, network, &seed, Some(1), "shield")
            .unwrap();
    let account_id = parse_account_uuid(&account_uuid).unwrap();

    let mut db = open_wallet_db(db_path, network).unwrap();
    let tip = BlockHeight::from_u32(120);
    db.update_chain_tip(tip).unwrap();
    // Supply a scanned checkpoint one block behind the tip for the anchor.
    {
        let checkpoint_height = tip - 1;
        type CheckpointError = WalletError<
            (),
            commitment_tree::Error,
            (),
            <ConservativeZip317FeeRule as FeeRule>::Error,
            (),
            ReceivedNoteId,
        >;
        let result: Result<_, CheckpointError> =
            db.with_sapling_tree_mut(|tree| Ok(tree.checkpoint(checkpoint_height)?));
        assert!(result.unwrap(), "checkpointing the empty Sapling tree");
        let result: Result<_, CheckpointError> =
            db.with_orchard_tree_mut(|tree| Ok(tree.checkpoint(checkpoint_height)?));
        assert!(result.unwrap(), "checkpointing the empty Orchard tree");
        let result: Result<_, CheckpointError> =
            db.with_ironwood_tree_mut(|tree| Ok(tree.checkpoint(checkpoint_height)?));
        result.unwrap();
    }

    let ua_request = zcash_keys::keys::UnifiedAddressRequest::custom(
        ReceiverRequirement::Require,
        ReceiverRequirement::Require,
        ReceiverRequirement::Require,
    )
    .unwrap();
    let ua = db
        .get_last_generated_address_matching(account_id, ua_request)
        .unwrap()
        .unwrap();
    let taddr = *ua.transparent().unwrap();
    let outpoint = OutPoint::new([41u8; 32], 0);
    let txout = TxOut::new(Zatoshis::const_from_u64(1_000_000), taddr.script().into());
    let utxo =
        WalletTransparentOutput::from_parts(outpoint, txout, Some(tip), None, None, None).unwrap();
    db.put_received_transparent_utxo(&utxo).unwrap();
    drop(db);

    // The wallet libraries no longer build Orchard bundles before NU6.3.
    let error = create_shield_transparent_pczt_for_live_tip(
        db_path,
        network,
        &account_uuid,
        "shield-test",
        None,
    )
    .err()
    .unwrap();
    assert!(
        error.message.contains("Create shielding PCZT failed"),
        "{}",
        error.message
    );
}

#[test]
fn keystone_transparent_shielding_pczt_targets_ironwood_after_nu6_3() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_str().unwrap();
    let network = WalletNetwork::Regtest;
    let mnemonic = crate::wallet::keys::generate_mnemonic();
    let seed = crate::wallet::keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (account_uuid, _) =
        crate::wallet::keys::init_db_and_create_account(db_path, network, &seed, Some(1), "shield")
            .unwrap();
    let account_id = parse_account_uuid(&account_uuid).unwrap();

    let mut db = open_wallet_db(db_path, network).unwrap();
    let tip = BlockHeight::from_u32(120);
    db.update_chain_tip(tip).unwrap();
    // Supply a scanned checkpoint one block behind the tip for the anchor.
    {
        let checkpoint_height = tip - 1;
        type CheckpointError = WalletError<
            (),
            commitment_tree::Error,
            (),
            <ConservativeZip317FeeRule as FeeRule>::Error,
            (),
            ReceivedNoteId,
        >;
        let result: Result<_, CheckpointError> =
            db.with_sapling_tree_mut(|tree| Ok(tree.checkpoint(checkpoint_height)?));
        assert!(result.unwrap(), "checkpointing the empty Sapling tree");
        let result: Result<_, CheckpointError> =
            db.with_orchard_tree_mut(|tree| Ok(tree.checkpoint(checkpoint_height)?));
        assert!(result.unwrap(), "checkpointing the empty Orchard tree");
        let result: Result<_, CheckpointError> =
            db.with_ironwood_tree_mut(|tree| Ok(tree.checkpoint(checkpoint_height)?));
        result.unwrap();
    }

    let ua_request = zcash_keys::keys::UnifiedAddressRequest::custom(
        ReceiverRequirement::Require,
        ReceiverRequirement::Require,
        ReceiverRequirement::Require,
    )
    .unwrap();
    // Use the account's existing default address (no allocation) so the test
    // setup doesn't trip the transparent gap limit on a fresh account.
    let ua = db
        .get_last_generated_address_matching(account_id, ua_request)
        .unwrap()
        .unwrap();
    let taddr = *ua.transparent().unwrap();
    let outpoint = OutPoint::new([42u8; 32], 0);
    let txout = TxOut::new(Zatoshis::const_from_u64(1_000_000), taddr.script().into());
    let utxo =
        WalletTransparentOutput::from_parts(outpoint, txout, Some(tip), None, None, None).unwrap();
    db.put_received_transparent_utxo(&utxo).unwrap();
    drop(db);

    let result = create_shield_transparent_pczt_for_live_tip(
        db_path,
        network,
        &account_uuid,
        "shield-test",
        None,
    )
    .unwrap();
    let pczt = pczt::Pczt::parse(&result.pczt_bytes).unwrap();

    assert_eq!(
        *pczt.global().tx_version(),
        zcash_protocol::constants::V6_TX_VERSION
    );
    assert!(!pczt.ironwood().actions().is_empty());
    assert!(pczt.orchard().actions().is_empty());
    assert!(!result.needs_sapling_params);
    assert!(result.fee_zatoshi > 0);
    assert!(result.shielded_zatoshi > 0);
    let owner = super::super::proposal_locks::pczt_owner(&result.pczt_bytes)
        .unwrap()
        .expect("shielding PCZT must bind its reservation");
    let reserved = super::super::stored_proposal_lock(result.proposal_id, "shield-test").unwrap();
    assert_eq!(reserved.owner, owner);
    assert_eq!(reserved.inputs.len(), 1);
    assert_eq!(*reserved.inputs[0].txid().as_ref(), [42; 32]);
    assert!(
        create_shield_transparent_pczt_for_live_tip(
            db_path,
            network,
            &account_uuid,
            "other-flow",
            None,
        )
        .is_err(),
        "another flow must not select the reserved UTXO"
    );
    let signer = super::super::redact_pczt_for_signer(&result.pczt_bytes).unwrap();
    assert!(super::super::proposal_locks::pczt_owner(&signer)
        .unwrap()
        .is_none());
    assert!(super::super::discard_proposal(result.proposal_id, "wrong-flow").is_err());
    super::super::discard_proposal(result.proposal_id, "shield-test").unwrap();
    super::super::discard_proposal(result.proposal_id, "shield-test").unwrap();
    let retry = create_shield_transparent_pczt_for_live_tip(
        db_path,
        network,
        &account_uuid,
        "retry-flow",
        None,
    )
    .unwrap();
    super::super::discard_proposal(retry.proposal_id, "retry-flow").unwrap();
}

#[test]
fn split_broadcast_result_preserves_status_and_migrated_amount() {
    let result = migration_result_from_split_broadcast(
        CreatedBroadcastResult {
            broadcast_failure_kind: None,
            txids: "abc123,def456".to_string(),
            status: CreatedBroadcastResult::PARTIAL_BROADCAST,
            broadcasted_count: 1,
            total_count: 2,
            message: Some("Only one transaction broadcast".to_string()),
            notices: Vec::new(),
        },
        7,
        20_000,
        180_000,
    );

    assert_eq!(result.txids, "abc123,def456");
    assert_eq!(result.status, CreatedBroadcastResult::PARTIAL_BROADCAST);
    assert_eq!(result.broadcasted_count, 1);
    assert_eq!(result.total_count, 7);
    assert_eq!(
        result.message.as_deref(),
        Some("Only one transaction broadcast")
    );
    assert_eq!(result.fee_zatoshi, 20_000);
    assert_eq!(result.migrated_zatoshi, 180_000);
}

fn create_denomination_expiry_test_run(
    status: migration::DenominationStageStatus,
) -> (tempfile::TempDir, String, String) {
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir
        .path()
        .join("wallet.db")
        .to_string_lossy()
        .to_string();
    let denomination_input_txid = "30".repeat(32);
    let selected_note_txid = "10".repeat(32);
    let selected_note = migration_test_note(&selected_note_txid);
    let mut stage = migration_test_stage(&denomination_input_txid, &selected_note_txid);
    let stage_txid = stage.expected_txid_hex.clone();
    match status {
        migration::DenominationStageStatus::AwaitingInputs => {
            stage.raw_tx = None;
            stage.status = status;
        }
        migration::DenominationStageStatus::Pending
        | migration::DenominationStageStatus::Broadcasted => {}
        other => panic!("unsupported expiry test stage status: {other:?}"),
    }
    let run_id = migration::create_run_with_staged_denominations_and_signed_children(
        &db_path,
        MIGRATION_TEST_ACCOUNT,
        WalletNetwork::Test,
        &migration_test_plan(),
        &[selected_note],
        Vec::new(),
        vec![stage],
        None,
        migration::PreparationTimingPolicy::Immediate,
        MIGRATION_TEST_PASSWORD,
        MIGRATION_TEST_SALT,
    )
    .unwrap();
    if status == migration::DenominationStageStatus::Broadcasted {
        let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
        migration::mark_denomination_stage_broadcasted(&conn, &run_id, &stage_txid).unwrap();
    }
    (temp_dir, db_path, run_id)
}

#[test]
fn expired_unbroadcast_preparation_stages_retire_at_scanned_expiry() {
    for status in [
        migration::DenominationStageStatus::AwaitingInputs,
        migration::DenominationStageStatus::Pending,
    ] {
        let (_temp_dir, db_path, run_id) = create_denomination_expiry_test_run(status);

        assert!(
            retire_expired_denomination_run(&db_path, WalletNetwork::Test, &run_id, 119,)
                .unwrap()
                .is_none()
        );

        let result = retire_expired_denomination_run(&db_path, WalletNetwork::Test, &run_id, 120)
            .unwrap()
            .unwrap();
        assert_eq!(result.status, migration::PHASE_FAILED_TERMINAL);
        assert!(result
            .message
            .unwrap()
            .contains("expired before confirmation"));
        assert!(migration::active_migration_run(
            &db_path,
            MIGRATION_TEST_ACCOUNT,
            WalletNetwork::Test,
        )
        .unwrap()
        .is_none());
    }
}

#[test]
fn expired_broadcasted_preparation_stage_retires_at_scanned_expiry() {
    let (_temp_dir, db_path, run_id) =
        create_denomination_expiry_test_run(migration::DenominationStageStatus::Broadcasted);

    assert!(
        retire_expired_denomination_run(&db_path, WalletNetwork::Test, &run_id, 119,)
            .unwrap()
            .is_none()
    );

    let result = retire_expired_denomination_run(&db_path, WalletNetwork::Test, &run_id, 120)
        .unwrap()
        .unwrap();
    assert_eq!(result.status, migration::PHASE_FAILED_TERMINAL);
    assert!(result
        .message
        .unwrap()
        .contains("expired before confirmation"));
    assert!(
        migration::active_migration_run(&db_path, MIGRATION_TEST_ACCOUNT, WalletNetwork::Test,)
            .unwrap()
            .is_none()
    );
}

#[test]
fn rerandomized_preparation_stage_waits_for_its_effective_height() {
    let stage = migration::PendingRawDenominationStage {
        stage_index: 0,
        expected_txid_hex: "10".repeat(32),
        raw_tx: vec![1, 2, 3, 4],
        target_height: 100,
        scheduled_height: 100,
        broadcast_not_before_height: Some(124),
        expiry_height: 1_000,
        fee_zatoshi: 10_000,
    };

    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Zip318Spaced,
            &stage,
            123,
        ),
        DenominationStageBroadcastReadiness::AwaitingHeight,
    );
    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Zip318Spaced,
            &stage,
            124,
        ),
        DenominationStageBroadcastReadiness::Ready,
    );
    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Immediate,
            &stage,
            0,
        ),
        DenominationStageBroadcastReadiness::Ready,
    );
}

#[test]
fn legacy_zero_expiry_preparation_stage_remains_broadcastable() {
    let (_temp_dir, db_path, run_id) =
        create_denomination_expiry_test_run(migration::DenominationStageStatus::Pending);
    let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
    conn.execute(
        "UPDATE vizor_migration_denomination_stages
         SET expiry_height = 0
         WHERE run_id = ?1",
        rusqlite::params![run_id],
    )
    .unwrap();
    let stage = migration::pending_raw_denomination_stages(
        &conn,
        &run_id,
        MIGRATION_TEST_PASSWORD,
        MIGRATION_TEST_SALT,
    )
    .unwrap()
    .remove(0);

    assert_eq!(
        expired_denomination_stage_count(&conn, &run_id, u32::MAX).unwrap(),
        0
    );
    assert!(
        retire_expired_denomination_run(&db_path, WalletNetwork::Test, &run_id, u32::MAX,)
            .unwrap()
            .is_none()
    );

    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Zip318Spaced,
            &stage,
            stage.scheduled_height - 1,
        ),
        DenominationStageBroadcastReadiness::AwaitingHeight,
    );
    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Zip318Spaced,
            &stage,
            stage.scheduled_height,
        ),
        DenominationStageBroadcastReadiness::Ready,
    );
    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Immediate,
            &stage,
            0,
        ),
        DenominationStageBroadcastReadiness::Ready,
    );
}

#[test]
fn preparation_stage_expired_at_tip_waits_for_scanned_retirement() {
    let (_temp_dir, db_path, run_id) =
        create_denomination_expiry_test_run(migration::DenominationStageStatus::Pending);
    let conn = open_wallet_raw_conn_with_timeout(&db_path, READ_DB_BUSY_TIMEOUT).unwrap();
    let stage = migration::pending_raw_denomination_stages(
        &conn,
        &run_id,
        MIGRATION_TEST_PASSWORD,
        MIGRATION_TEST_SALT,
    )
    .unwrap()
    .remove(0);

    assert_eq!(
        expired_denomination_stage_count(&conn, &run_id, 119).unwrap(),
        0
    );
    assert_eq!(
        expired_denomination_stage_count(&conn, &run_id, 120).unwrap(),
        1
    );
    assert!(
        retire_expired_denomination_run(&db_path, WalletNetwork::Test, &run_id, 119)
            .unwrap()
            .is_none()
    );
    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Immediate,
            &stage,
            120,
        ),
        DenominationStageBroadcastReadiness::AwaitingExpiryScan,
    );
    assert!(
        migration::active_migration_run(&db_path, MIGRATION_TEST_ACCOUNT, WalletNetwork::Test,)
            .unwrap()
            .is_some()
    );

    assert!(
        retire_expired_denomination_run(&db_path, WalletNetwork::Test, &run_id, 120)
            .unwrap()
            .is_some()
    );
}

#[test]
fn immediate_preparation_policy_does_not_bypass_expiry() {
    let stage = migration::PendingRawDenominationStage {
        stage_index: 0,
        expected_txid_hex: "10".repeat(32),
        raw_tx: vec![1, 2, 3, 4],
        target_height: 100,
        scheduled_height: 100,
        broadcast_not_before_height: None,
        expiry_height: 120,
        fee_zatoshi: 10_000,
    };

    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Immediate,
            &stage,
            120,
        ),
        DenominationStageBroadcastReadiness::AwaitingExpiryScan,
    );
    assert_eq!(
        denomination_stage_broadcast_readiness(
            migration::PreparationTimingPolicy::Zip318Spaced,
            &stage,
            119,
        ),
        DenominationStageBroadcastReadiness::Ready,
    );
}

#[test]
fn scheduled_storage_failure_after_acceptance_marks_broadcasted() {
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_string_lossy().to_string();
    init_outbox_receipt_wallet(&db_path);
    let denomination_input_txid =
        "303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f";
    let selected_note_txid = "101112131415161718191a1b1c1d1e1f000102030405060708090a0b0c0d0e0f";
    let pending_txid = "202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f";
    let selected_note = migration_test_note(selected_note_txid);
    let plan = migration_test_plan();
    let run_id = migration::create_run_with_staged_denominations_and_signed_children(
        &db_path,
        MIGRATION_TEST_ACCOUNT,
        WalletNetwork::Test,
        &plan,
        std::slice::from_ref(&selected_note),
        Vec::new(),
        vec![migration_test_stage(
            denomination_input_txid,
            selected_note_txid,
        )],
        None,
        migration::PreparationTimingPolicy::Immediate,
        MIGRATION_TEST_PASSWORD,
        MIGRATION_TEST_SALT,
    )
    .unwrap();
    migration::insert_pending_txs(
        &db_path,
        &run_id,
        vec![migration::PendingMigrationTxInsert {
            part_index: 0,
            txid_hex: pending_txid.to_string(),
            raw_tx: vec![5, 6, 7, 8],
            target_height: 100,
            anchor_boundary_height: None,
            expiry_height: 69_120,
            scheduled_height: 100,
            value_zatoshi: 100_000,
            fee_zatoshi: 10_000,
            selected_note: selected_note.clone(),
            metadata: migration::PendingMigrationTxMetadata {
                tx_kind: "migration".to_string(),
                funding_account_uuid: MIGRATION_TEST_ACCOUNT.to_string(),
                selected_note,
            },
        }],
        MIGRATION_TEST_PASSWORD,
        MIGRATION_TEST_SALT,
    )
    .unwrap();
    let pending = migration::DuePendingMigrationTx {
        txid_hex: pending_txid.to_string(),
        raw_tx: vec![5, 6, 7, 8],
    };

    let result = record_accepted_scheduled_migration_tx(
        &db_path,
        WalletNetwork::Test,
        &run_id,
        &pending,
        1,
        100_000,
        |_db_path, _network, _raw_tx| Err("db busy".to_string()),
    )
    .unwrap()
    .unwrap();

    assert_eq!(result.txids, pending_txid);
    assert_eq!(
        result.status,
        migration::PHASE_WAITING_MIGRATION_CONFIRMATIONS
    );
    assert_eq!(result.broadcasted_count, 1);
    assert_eq!(result.total_count, 1);
    assert_eq!(result.fee_zatoshi, 10_000);
    assert_eq!(result.migrated_zatoshi, 100_000);
    let message = result.message.as_deref().unwrap();
    assert!(message.contains("accepted by lightwalletd"));
    assert!(message.contains("Vizor will retry"));
    // Critical: leave due selection so later parts are not HOL-blocked.
    assert_eq!(
        migration::scheduled_pending_count(&db_path, &run_id).unwrap(),
        0
    );
    assert_eq!(
        migration::pending_totals_for_run(&db_path, &run_id)
            .unwrap()
            .broadcasted_count,
        1
    );
    let active =
        migration::active_migration_run(&db_path, MIGRATION_TEST_ACCOUNT, WalletNetwork::Test)
            .unwrap()
            .unwrap();
    assert_eq!(
        active.phase,
        migration::PHASE_WAITING_MIGRATION_CONFIRMATIONS
    );
    assert_eq!(active.last_error.as_deref(), Some(message));

    let result = record_accepted_scheduled_migration_tx(
        &db_path,
        WalletNetwork::Test,
        &run_id,
        &pending,
        1,
        100_000,
        |_db_path, _network, _raw_tx| Ok(()),
    )
    .unwrap();

    assert!(result.is_none());
    assert_eq!(
        migration::scheduled_pending_count(&db_path, &run_id).unwrap(),
        0
    );
    assert_eq!(
        migration::pending_totals_for_run(&db_path, &run_id)
            .unwrap()
            .broadcasted_count,
        1
    );
    let active =
        migration::active_migration_run(&db_path, MIGRATION_TEST_ACCOUNT, WalletNetwork::Test)
            .unwrap()
            .unwrap();
    assert_eq!(
        active.phase,
        migration::PHASE_WAITING_MIGRATION_CONFIRMATIONS
    );
    assert_eq!(active.last_error, None);
}

#[test]
fn migration_child_bundle_shape_and_fee_are_two_plus_one() {
    let orchard_actions = orchard::builder::BundleType::DEFAULT
        .num_actions(
            orchard::bundle::BundleVersion::orchard_v3().default_flags(),
            1,
            0,
        )
        .unwrap();
    let ironwood_actions = orchard::builder::BundleType::UNPADDED
        .num_actions(
            orchard::bundle::BundleVersion::ironwood_v3().default_flags(),
            0,
            1,
        )
        .unwrap();

    assert_eq!(orchard_actions, MIGRATION_ORCHARD_ACTION_COUNT);
    assert_eq!(ironwood_actions, MIGRATION_IRONWOOD_ACTION_COUNT);

    let fee = ConservativeZip317FeeRule::for_target(
        &crate::wallet::network::WalletNetwork::Regtest,
        zcash_protocol::consensus::BlockHeight::from_u32(120),
    )
    .fee_required(
        &WalletNetwork::Regtest,
        BlockHeight::from_u32(120),
        std::iter::empty::<TransparentInputSize>(),
        std::iter::empty::<usize>(),
        0,
        0,
        orchard_actions,
        zcash_primitives::transaction::fees::IronwoodFeeInputs::without_payloads(ironwood_actions),
    )
    .unwrap();
    assert_eq!(u64::from(fee), 15_000);
}

#[test]
fn wallet_fee_switches_at_each_network_nu7_target_height() {
    for (network, activation) in [
        (WalletNetwork::Main, 3_543_405),
        (WalletNetwork::Test, 4_465_026),
    ] {
        assert_eq!(
            network
                .activation_height(consensus::NetworkUpgrade::Nu7)
                .map(u32::from),
            Some(activation)
        );
        for height in [
            activation - 1,
            activation,
            activation + 1,
            3_589_999,
            3_590_000,
        ] {
            let rate = if height < activation { 5_000 } else { 1_000 };
            let rule =
                ConservativeZip317FeeRule::for_target(&network, BlockHeight::from_u32(height));
            assert_eq!(u64::from(rule.marginal_fee()), rate);
            assert_eq!(rule.grace_actions(), 2);
            for actions in [1usize, 2, 3, 16] {
                let fee = rule
                    .fee_required(
                        &network,
                        BlockHeight::from_u32(height),
                        std::iter::empty::<TransparentInputSize>(),
                        std::iter::empty::<usize>(),
                        0,
                        0,
                        actions,
                        zcash_primitives::transaction::fees::IronwoodFeeInputs::default(),
                    )
                    .unwrap();
                assert_eq!(u64::from(fee), rate * actions.max(2) as u64);
            }
        }
    }
    assert_eq!(
        u64::from(
            ConservativeZip317FeeRule::for_target(
                &WalletNetwork::Regtest,
                BlockHeight::from_u32(9_000_000)
            )
            .marginal_fee()
        ),
        5_000
    );
}

#[test]
fn conservative_zip317_fee_rule_clamps_known_transparent_inputs_to_p2pkh_size() {
    let network = WalletNetwork::Regtest;
    let height = BlockHeight::from_u32(1_000);
    let undersized_inputs = vec![
        TransparentInputSize::Known(P2PKH_STANDARD_INPUT_SIZE - 50),
        TransparentInputSize::Known(P2PKH_STANDARD_INPUT_SIZE - 50),
        TransparentInputSize::Known(P2PKH_STANDARD_INPUT_SIZE - 50),
    ];
    let standard_inputs = vec![
        TransparentInputSize::Known(P2PKH_STANDARD_INPUT_SIZE),
        TransparentInputSize::Known(P2PKH_STANDARD_INPUT_SIZE),
        TransparentInputSize::Known(P2PKH_STANDARD_INPUT_SIZE),
    ];

    let conservative_fee = ConservativeZip317FeeRule::for_target(
        &crate::wallet::network::WalletNetwork::Regtest,
        zcash_protocol::consensus::BlockHeight::from_u32(120),
    )
    .fee_required(
        &network,
        height,
        undersized_inputs.clone(),
        std::iter::empty::<usize>(),
        0,
        0,
        0,
        zcash_primitives::transaction::fees::IronwoodFeeInputs::default(),
    )
    .unwrap();
    let standard_p2pkh_fee = ConservativeZip317FeeRule::for_target(&network, height)
        .primitive()
        .fee_required(
            &network,
            height,
            standard_inputs,
            std::iter::empty::<usize>(),
            0,
            0,
            0,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::default(),
        )
        .unwrap();
    let standard_undersized_fee = ConservativeZip317FeeRule::for_target(&network, height)
        .primitive()
        .fee_required(
            &network,
            height,
            undersized_inputs,
            std::iter::empty::<usize>(),
            0,
            0,
            0,
            zcash_primitives::transaction::fees::IronwoodFeeInputs::default(),
        )
        .unwrap();

    assert_eq!(conservative_fee, standard_p2pkh_fee);
    assert_eq!(u64::from(conservative_fee), 15_000);
    assert_eq!(u64::from(standard_undersized_fee), 10_000);
}

/// Builds a real IO-finalized v6 Orchard split PCZT, shared by the version and
/// signer-redaction tests below. Every action's spend is wallet-controlled (the
/// real spend plus the fabricated zero-value spend paired with the change
/// output), so all of them carry the wallet `fvk` on the wire and are signable
/// with the returned spending key.
fn built_v6_split_pczt() -> (BuiltPczt, orchard::keys::SpendingKey) {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    let network = WalletNetwork::Regtest;
    let target_height = 120;
    let expiry_height = 69_120;
    let sk = orchard::keys::SpendingKey::from_bytes([7; 32]).unwrap();
    let fvk = orchard::keys::FullViewingKey::from(&sk);
    let recipient_scope = orchard::keys::Scope::Internal;
    let recipient = fvk.address_at(0u32, recipient_scope);
    let internal_ovk = Some(fvk.to_ovk(recipient_scope));
    let memo = MemoBytes::empty();
    let output_value = 100_000;
    let fee_rule = ConservativeZip317FeeRule::for_target(
        &crate::wallet::network::WalletNetwork::Regtest,
        zcash_protocol::consensus::BlockHeight::from_u32(120),
    );

    let build_builder = |input_value| {
        let rho = orchard::note::Rho::from_bytes(&[1; 32]).unwrap();
        let rseed = (0u8..=255)
            .find_map(|b| orchard::note::RandomSeed::from_bytes([b; 32], &rho).into_option())
            .expect("test rseed");
        let note = orchard::Note::from_parts(
            recipient,
            orchard::value::NoteValue::from_raw(input_value),
            rho,
            rseed,
            orchard::note::NoteVersion::V2,
        )
        .unwrap();
        let merkle_path = dummy_orchard_merkle_path().unwrap();
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        let orchard_anchor = merkle_path.root(cmx);

        make_orchard_split_builder_with_padding(
            network,
            target_height,
            expiry_height,
            orchard_anchor,
            &[(note, merkle_path)],
            &fvk,
            internal_ovk.clone(),
            recipient,
            &[output_value],
            &memo,
            BundlePadding::DEFAULT,
        )
    };

    let fee = build_builder(1_000_000)
        .unwrap()
        .get_fee(&fee_rule)
        .unwrap();
    let builder = build_builder(output_value + u64::from(fee)).unwrap();
    let build_result = builder
        .build_for_pczt(voting_crypto_deps::rand::rngs::OsRng, &fee_rule)
        .unwrap();

    assert_eq!(build_result.pczt_parts.version, TxVersion::V6);
    assert_eq!(
        u32::from(build_result.pczt_parts.expiry_height),
        expiry_height
    );
    let built_pczt = pczt_from_build_result(build_result, network, None, 1, 1).unwrap();
    (built_pczt, sk)
}

#[test]
fn orchard_denomination_split_pczt_uses_v6_for_change_outputs() {
    let (built_pczt, _sk) = built_v6_split_pczt();
    crate::wallet::sync::pczt::redact_pczt_for_signer(&built_pczt.bytes).unwrap();
}

fn built_padded_v6_split_pczt() -> (BuiltPczt, UnifiedSpendingKey) {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    built_padded_v6_split_pczt_at(WalletNetwork::Regtest, 120, 80_000)
}

fn built_padded_v6_split_pczt_at(
    network: WalletNetwork,
    target_height: u32,
    expected_fee: u64,
) -> (BuiltPczt, UnifiedSpendingKey) {
    let expiry_height = 69_120;
    let usk = UnifiedSpendingKey::from_seed(&network, &[9; 32], zip32::AccountId::ZERO).unwrap();
    let fvk = orchard::keys::FullViewingKey::from(usk.orchard());
    let recipient_scope = orchard::keys::Scope::Internal;
    let recipient = fvk.address_at(0u32, recipient_scope);
    let internal_ovk = Some(fvk.to_ovk(recipient_scope));
    let memo = MemoBytes::empty();
    let outputs = vec![100_000u64; 10];
    let fee_rule =
        ConservativeZip317FeeRule::for_target(&network, BlockHeight::from_u32(target_height));
    let bundle_padding = BundlePadding {
        bundle_required: false,
        pad_to_minimum: Some(16),
    };

    let build_builder = |input_value| {
        let rho = orchard::note::Rho::from_bytes(&[2; 32]).unwrap();
        let rseed = (0u8..=255)
            .find_map(|b| orchard::note::RandomSeed::from_bytes([b; 32], &rho).into_option())
            .expect("test rseed");
        let note = orchard::Note::from_parts(
            recipient,
            orchard::value::NoteValue::from_raw(input_value),
            rho,
            rseed,
            orchard::note::NoteVersion::V2,
        )
        .unwrap();
        let merkle_path = dummy_orchard_merkle_path().unwrap();
        let cmx: orchard::note::ExtractedNoteCommitment = note.commitment().into();
        let anchor = merkle_path.root(cmx);
        make_orchard_split_builder_with_padding(
            network,
            target_height,
            expiry_height,
            anchor,
            &[(note, merkle_path)],
            &fvk,
            internal_ovk.clone(),
            recipient,
            &outputs,
            &memo,
            bundle_padding,
        )
    };

    let fee = build_builder(2_000_000)
        .unwrap()
        .get_fee(&fee_rule)
        .unwrap();
    assert_eq!(u64::from(fee), expected_fee);
    let input_value = outputs.iter().sum::<u64>() + u64::from(fee);
    let build_result = build_builder(input_value)
        .unwrap()
        .build_for_pczt(voting_crypto_deps::rand::rngs::OsRng, &fee_rule)
        .unwrap();
    assert_eq!(
        u32::from(build_result.pczt_parts.expiry_height),
        expiry_height
    );
    assert_eq!(
        build_result
            .pczt_parts
            .orchard
            .as_ref()
            .unwrap()
            .actions()
            .len(),
        16
    );
    let built = pczt_from_build_result(build_result, network, None, 1, outputs.len()).unwrap();
    (built, usk)
}

#[test]
fn padded_denomination_split_builds_exactly_sixteen_actions() {
    let (built, usk) = built_padded_v6_split_pczt();
    assert_eq!(
        pczt::Pczt::parse(&built.bytes)
            .unwrap()
            .orchard()
            .actions()
            .len(),
        16
    );
    assert_eq!(built.orchard_spend_action_indices.len(), 11);

    let signed = sign_orchard_migration_pczt_with_usk(
        &built.bytes,
        &built.orchard_spend_action_indices,
        &usk,
    )
    .unwrap();
    let sigs = crate::wallet::sync::pczt::extract_required_compact_sigs_from_signed_pczt(
        &built.bytes,
        &signed,
    )
    .unwrap();
    assert_eq!(sigs.len(), 11);
    crate::wallet::sync::pczt::preflight_orchard_spend_auth_signatures(&built.bytes, &sigs)
        .unwrap();
}

#[test]
fn keystone_round_partition_bounds_resolved_padded_splits() {
    let messages = (0..40)
        .map(|index| {
            let (built, _) = built_padded_v6_split_pczt();
            crate::wallet::keystone::ZcashBatchMessageInput {
                id: format!("split-{index}"),
                pczt_bytes: built.redacted_bytes,
                expected_signature_count: built.orchard_spend_action_indices.len() as u32,
            }
        })
        .collect::<Vec<_>>();
    let request_id = "migration-request";
    let unsplit_resolved =
        crate::wallet::keystone::resolved_zcash_sign_batch_request_len(&messages).unwrap();
    assert!(
        request_id.len() + unsplit_resolved > 512 * 1024,
        "fixture must reproduce the firmware's post-resolution overflow"
    );

    let counts =
        crate::wallet::keystone::zcash_sign_batch_round_message_counts(request_id, &messages, 40)
            .unwrap();
    assert!(counts.len() > 1);
    assert_eq!(
        counts.iter().map(|count| *count as usize).sum::<usize>(),
        messages.len()
    );

    let mut offset = 0usize;
    for (round_index, count) in counts.iter().enumerate() {
        let count = *count as usize;
        let round_request_id =
            format!("{request_id}-round-{}-of-{}", round_index + 1, counts.len());
        let resolved = crate::wallet::keystone::resolved_zcash_sign_batch_request_len(
            &messages[offset..offset + count],
        )
        .unwrap();
        assert!(
            round_request_id.len() + resolved
                <= crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_RESOLVED_TOTAL_BYTES
        );
        let round = &messages[offset..offset + count];
        let expected_signatures = round
            .iter()
            .map(|message| message.expected_signature_count as usize)
            .sum::<usize>();
        assert!(expected_signatures <= crate::wallet::keystone::ZCASH_SIGN_BATCH_MAX_SIGNATURES);
        crate::wallet::keystone::encode_zcash_sign_batch_ur_parts(
            &round_request_id,
            round,
            1_000_000,
        )
        .unwrap();
        offset += count;
    }
}

#[test]
fn transparent_recipient_send_max_proposal_spends_shielded_notes() {
    let network = WalletNetwork::Regtest;
    let input_value = 60_000u64;
    let spending_key = sapling_crypto::zip32::ExtendedSpendingKey::master(&[7u8; 32]);
    let (_, recipient) = spending_key.default_address();
    let note = sapling_crypto::Note::from_parts(
        recipient,
        sapling_crypto::value::NoteValue::from_raw(input_value),
        sapling_crypto::Rseed::AfterZip212([3u8; 32]),
    );
    let received_note = ReceivedNote::from_parts(
        1u32,
        TxId::from_bytes([4u8; 32]),
        0,
        note,
        zip32::Scope::External,
        Position::from(0u64),
        Some(BlockHeight::from_u32(20)),
        None,
    );
    let recipient = Address::Transparent(taddr(9)).to_zcash_address(&network);

    let proposal = build_transparent_recipient_send_max_proposal_from_notes(
        network,
        TargetHeight::from(BlockHeight::from_u32(1_000)),
        BlockHeight::from_u32(900),
        recipient,
        None,
        ReceivedNotes::new(vec![received_note], vec![], vec![]),
        ConservativeZip317FeeRule::for_target(
            &crate::wallet::network::WalletNetwork::Regtest,
            zcash_protocol::consensus::BlockHeight::from_u32(120),
        ),
    )
    .expect("transparent-recipient send-max should build from shielded notes");

    let step = proposal.steps().iter().next().unwrap();
    assert_eq!(step.payment_pools().get(&0), Some(&PoolType::TRANSPARENT));
    assert_eq!(step.transparent_inputs().len(), 0);
    assert_eq!(step.shielded_inputs().unwrap().notes().len(), 1);

    let estimate = summarize_send_max_proposal(&proposal).unwrap();
    assert_eq!(estimate.amount_zatoshi + estimate.fee_zatoshi, input_value);
    assert!(estimate.fee_zatoshi > 0);
    assert!(estimate.needs_sapling_params);
}

#[test]
fn transparent_recipient_send_max_supports_ironwood_only_inputs() {
    let network = WalletNetwork::Regtest;
    let input_value = 100_000u64;
    let spending_key = orchard::keys::SpendingKey::from_bytes([17; 32]).unwrap();
    let fvk = orchard::keys::FullViewingKey::from(&spending_key);
    let recipient = fvk.address_at(0u32, orchard::keys::Scope::External);
    let rho = orchard::note::Rho::from_bytes(&[3; 32]).unwrap();
    let rseed = (0u8..=255)
        .find_map(|byte| orchard::note::RandomSeed::from_bytes([byte; 32], &rho).into_option())
        .unwrap();
    let note = orchard::Note::from_parts(
        recipient,
        orchard::value::NoteValue::from_raw(input_value),
        rho,
        rseed,
        orchard::note::NoteVersion::V3,
    )
    .unwrap();
    let received_note = ReceivedNote::from_parts(
        1u32,
        TxId::from_bytes([5u8; 32]),
        0,
        note,
        zip32::Scope::External,
        Position::from(0u64),
        Some(BlockHeight::from_u32(20)),
        None,
    );
    let transparent_recipient = Address::Transparent(taddr(9)).to_zcash_address(&network);

    let proposal = build_transparent_recipient_send_max_proposal_from_notes(
        network,
        TargetHeight::from(BlockHeight::from_u32(1_000)),
        BlockHeight::from_u32(900),
        transparent_recipient,
        None,
        ReceivedNotes::new(vec![], vec![], vec![received_note]),
        ConservativeZip317FeeRule::for_target(
            &crate::wallet::network::WalletNetwork::Regtest,
            zcash_protocol::consensus::BlockHeight::from_u32(120),
        ),
    )
    .expect("transparent-recipient send-max should build from Ironwood notes");

    let step = proposal.steps().iter().next().unwrap();
    assert_eq!(step.payment_pools().get(&0), Some(&PoolType::TRANSPARENT));
    assert_eq!(step.shielded_inputs().unwrap().notes().len(), 1);
    let estimate = summarize_send_max_proposal(&proposal).unwrap();
    assert_eq!(estimate.amount_zatoshi + estimate.fee_zatoshi, input_value);
    assert!(!estimate.needs_sapling_params);
}

#[test]
fn batch_signer_redaction_compacts_and_preserves_signable_spends() {
    use pczt::roles::redactor::Redactor;
    use pczt::roles::signer::Signer;

    let (built_pczt, _) = built_v6_split_pczt();
    let request_bytes = built_pczt.bytes.clone();
    let request = pczt::Pczt::parse(&request_bytes).unwrap();
    let mut has_unsigned_zero_value_spend = false;
    pczt::roles::verifier::Verifier::new(request.clone())
        .with_orchard::<Infallible, _>(|bundle| {
            has_unsigned_zero_value_spend = bundle.actions().iter().any(|action| {
                action
                    .spend()
                    .value()
                    .as_ref()
                    .is_some_and(|value| value.inner() == 0)
                    && action.spend().spend_auth_sig().is_none()
            });
            Ok(())
        })
        .unwrap();
    assert!(has_unsigned_zero_value_spend);

    let standard = crate::wallet::sync::pczt::redact_pczt_for_signer(&request_bytes).unwrap();
    let batch = crate::wallet::sync::pczt::redact_pczt_for_batch_signer(&request_bytes).unwrap();
    assert_eq!(batch, built_pczt.redacted_bytes);

    let batch_parsed = pczt::Pczt::parse(&batch).unwrap();
    for index in 0..batch_parsed.orchard().actions().len() {
        let without_alpha = Redactor::new(batch_parsed.clone())
            .redact_orchard_with(|mut r| {
                r.redact_action(index, |mut ar| ar.clear_spend_alpha());
            })
            .finish()
            .serialize()
            .unwrap();
        assert_ne!(
            without_alpha, batch,
            "every wallet-controlled split spend must retain alpha",
        );
    }

    // The batch redaction additionally applies the compact-format elisions
    // (cv_net, decryptable ciphertexts as memo plaintext, bundle bsk and
    // anchor), so it must be meaningfully smaller than the standard signer
    // redaction.
    assert!(
        batch.len() + 1_000 < standard.len(),
        "batch redaction should elide compact-format fields ({} vs {} bytes)",
        batch.len(),
        standard.len(),
    );
    // The v6 sighash does not commit to anchors.
    assert!(batch_parsed.orchard().anchor().is_none());
    // Every action sheds `cv_net`. A ciphertext rides as stripped memo
    // plaintext whenever the wire note fields can decrypt it; only a
    // dummy output's randomized ciphertext may fail that swap and stay
    // encrypted on the wire.
    for action in batch_parsed.orchard().actions() {
        assert!(action.cv_net().is_none());
        assert!(action.output().cmx().is_none());
        if matches!(
            action.output().enc_ciphertext(),
            pczt::orchard::EncCiphertext::Encrypted(_)
        ) {
            assert_eq!(*action.output().value(), Some(0));
        }
    }
    assert!(
        batch_parsed.orchard().actions().iter().any(|action| {
            matches!(
                action.output().enc_ciphertext(),
                pczt::orchard::EncCiphertext::MemoPlaintext(_)
            )
        }),
        "at least the real split output's ciphertext must ride as memo plaintext",
    );

    // The compact-format contract: resolving the elided fields reproduces
    // the original values byte-identically.
    let mut refilled = batch_parsed;
    refilled.resolve_fields().unwrap();
    for (reb, orig) in refilled
        .orchard()
        .actions()
        .iter()
        .zip(request.orchard().actions().iter())
    {
        assert_eq!(reb.cv_net(), orig.cv_net());
        assert_eq!(reb.output().cmx(), orig.output().cmx());
        assert_eq!(
            reb.output().enc_ciphertext(),
            orig.output().enc_ciphertext()
        );
    }
    assert_eq!(
        Signer::new(refilled).unwrap().shielded_sighash(),
        Signer::new(request).unwrap().shielded_sighash(),
    );

    // Guard that the fvk clear is not vacuous: re-clearing the fvk on the batch
    // redaction changes nothing (it was already cleared), while the standard
    // redaction still carries the wire fvks.
    let clear_fvks = |bytes: &[u8]| {
        let parsed = pczt::Pczt::parse(bytes).unwrap();
        Redactor::new(parsed)
            .redact_orchard_with(|mut r| {
                r.redact_actions(|mut ar| {
                    ar.clear_spend_fvk();
                });
            })
            .redact_ironwood_with(|mut r| {
                r.redact_actions(|mut ar| {
                    ar.clear_spend_fvk();
                });
            })
            .finish()
            .serialize()
            .unwrap()
    };
    assert_eq!(
        clear_fvks(&batch),
        batch,
        "batch redaction must already have cleared the wire spend fvks",
    );
    assert_ne!(
        clear_fvks(&standard),
        standard,
        "standard redaction must retain the wire spend fvks",
    );
}

#[test]
#[ignore = "slow librustzcash transaction-construction regression (~100s); run explicitly when touching shielding transaction construction"]
fn many_utxo_shielding_builds_with_conservative_zip317_fee() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(2).unwrap();
    let temp_dir = tempfile::tempdir().unwrap();
    let db_path = temp_dir.path().join("wallet.db");
    let db_path = db_path.to_str().unwrap();
    let network = WalletNetwork::Regtest;
    let mnemonic = crate::wallet::keys::generate_mnemonic();
    let seed = crate::wallet::keys::mnemonic_to_seed(&mnemonic).unwrap();
    let (account_uuid, _) =
        crate::wallet::keys::init_db_and_create_account(db_path, network, &seed, Some(1), "repro")
            .unwrap();
    let account_id = parse_account_uuid(&account_uuid).unwrap();

    let mut db = open_wallet_db(db_path, network).unwrap();
    let tip = BlockHeight::from_u32(1_000);
    db.update_chain_tip(tip).unwrap();
    // Shielding derives target/anchor heights from scan progress, so record
    // empty-tree checkpoints one block behind the synthetic tip before
    // inserting UTXOs.
    {
        let anchor = tip - 1;
        type CheckpointError = WalletError<
            (),
            commitment_tree::Error,
            (),
            <ConservativeZip317FeeRule as FeeRule>::Error,
            (),
            ReceivedNoteId,
        >;
        let result: Result<_, CheckpointError> =
            db.with_sapling_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
        assert!(result.unwrap(), "checkpointing the empty Sapling tree");
        let result: Result<_, CheckpointError> =
            db.with_orchard_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
        assert!(result.unwrap(), "checkpointing the empty Orchard tree");
        let result: Result<_, CheckpointError> =
            db.with_ironwood_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
        result.unwrap();
    }

    let ua_request = zcash_keys::keys::UnifiedAddressRequest::custom(
        ReceiverRequirement::Require,
        ReceiverRequirement::Require,
        ReceiverRequirement::Require,
    )
    .unwrap();
    // Use the account's existing default address (no allocation) so the test
    // setup doesn't trip the transparent gap limit on a fresh account.
    let ua = db
        .get_last_generated_address_matching(account_id, ua_request)
        .unwrap()
        .unwrap();
    let taddr = *ua.transparent().unwrap();
    let value = Zatoshis::const_from_u64(1_000_000);

    for i in 0..322u32 {
        let mut txid = [0u8; 32];
        txid[..4].copy_from_slice(&i.to_le_bytes());
        txid[4..8].copy_from_slice(&0xfeed_beefu32.to_le_bytes());
        let outpoint = OutPoint::new(txid, 0);
        let txout = TxOut::new(value, taddr.script().into());
        let utxo =
            WalletTransparentOutput::from_parts(outpoint, txout, Some(tip), None, None, None)
                .unwrap();
        db.put_received_transparent_utxo(&utxo).unwrap();
    }

    let shielding_threshold = Zatoshis::const_from_u64(SHIELDING_THRESHOLD_ZATOSHI);
    let (proposal, selected_value) =
        build_shielding_proposal(&mut db, db_path, network, account_id, shielding_threshold)
            .unwrap();
    assert_eq!(u64::from(selected_value), 322_000_000);

    let seed = SecretVec::new(seed.expose_secret().to_vec());
    let usk = UnifiedSpendingKey::from_seed(&network, seed.expose_secret(), zip32::AccountId::ZERO)
        .unwrap();
    let spend_prover = NoOpSpendProver;
    let output_prover = NoOpOutputProver;
    let txids = create_proposed_transactions::<_, _, Infallible, _, Infallible, _>(
        &mut db,
        &network,
        &spend_prover,
        &output_prover,
        &wallet::SpendingKeys::from_unified_spending_key(usk),
        OvkPolicy::Sender,
        &proposal,
        None,
    )
    .expect("many-UTXO shielding should build without a fee/change mismatch");
    let change_values = proposal
        .steps()
        .iter()
        .flat_map(|step| step.balance().proposed_change().iter())
        .map(|change| u64::from(change.value()).to_string())
        .collect::<Vec<_>>()
        .join(",");
    eprintln!(
            "repro fixed: utxos=322 selected={} proposal_fee={} proposed_shielded={} change_values=[{}] txids={:?}",
            u64::from(selected_value),
            proposal_fee_zatoshi(&proposal),
            proposal_shielded_zatoshi(&proposal),
            change_values,
            txids,
        );

    assert_eq!(txids.len(), 1);
    assert_eq!(proposal_fee_zatoshi(&proposal), 1_630_000);
    assert_eq!(proposal_shielded_zatoshi(&proposal), 320_370_000);
}

#[test]
fn selects_fragmented_non_ephemeral_sources_by_aggregate_threshold() {
    let mut receivers = HashMap::new();
    receivers.insert(taddr(1), receiver(60_000, TransparentKeyScope::EXTERNAL));
    receivers.insert(taddr(2), receiver(50_000, TransparentKeyScope::INTERNAL));

    let threshold = Zatoshis::from_u64(100_000).unwrap();
    let (addresses, total) = select_shielding_sources(receivers, threshold).unwrap();

    assert_eq!(addresses.len(), 2);
    assert_eq!(u64::from(total), 110_000);
}

#[test]
fn rejects_non_ephemeral_sources_below_aggregate_threshold() {
    let mut receivers = HashMap::new();
    receivers.insert(taddr(1), receiver(40_000, TransparentKeyScope::EXTERNAL));
    receivers.insert(taddr(2), receiver(50_000, TransparentKeyScope::INTERNAL));

    let threshold = Zatoshis::from_u64(100_000).unwrap();
    let err = select_shielding_sources(receivers, threshold).unwrap_err();

    assert!(err.contains("No transparent funds available"));
}

#[test]
fn selects_largest_ephemeral_source_only() {
    let mut receivers = HashMap::new();
    receivers.insert(taddr(1), receiver(110_000, TransparentKeyScope::EPHEMERAL));
    receivers.insert(taddr(2), receiver(150_000, TransparentKeyScope::EPHEMERAL));

    let threshold = Zatoshis::from_u64(100_000).unwrap();
    let (addresses, total) = select_shielding_sources(receivers, threshold).unwrap();

    assert_eq!(addresses, vec![taddr(2)]);
    assert_eq!(u64::from(total), 150_000);
}

#[test]
fn prefers_non_ephemeral_sources_over_ephemeral_sources() {
    let mut receivers = HashMap::new();
    receivers.insert(taddr(1), receiver(140_000, TransparentKeyScope::EPHEMERAL));
    receivers.insert(taddr(2), receiver(120_000, TransparentKeyScope::EXTERNAL));

    let threshold = Zatoshis::from_u64(100_000).unwrap();
    let (addresses, total) = select_shielding_sources(receivers, threshold).unwrap();

    assert_eq!(addresses, vec![taddr(2)]);
    assert_eq!(u64::from(total), 120_000);
}

#[test]
fn execute_result_distinguishes_rejection_without_asserting_finality() {
    for (kind, expected) in [(Some("rejected"), "rejected"), (None, "unknown")] {
        let result = CreatedBroadcastResult {
            broadcast_failure_kind: kind,
            txids: "a,b".to_string(),
            status: CreatedBroadcastResult::PARTIAL_BROADCAST,
            broadcasted_count: 1,
            total_count: 2,
            message: Some("the sapling pool is frozen from height 60".into()),
            notices: Vec::new(),
        }
        .into_execute_result();
        // The refusal is reported beside the kind, which other flows act on.
        assert_eq!(result.frozen_pool.as_deref(), Some("sapling"));
        assert_eq!(result.broadcast_failure_kind.as_deref(), Some(expected));
        assert_eq!(result.status, "partial_broadcast");
        assert_eq!(result.broadcasted_count, 1);
        assert_eq!(result.total_count, 2);
    }
}

#[tokio::test]
async fn ledger_shielding_limits_inputs_and_preserves_account_scope_paths() {
    use crate::wallet::keys::{self, HardwareSignerKind};
    use transparent::keys::{IncomingViewingKey, NonHardenedChildIndex};
    use zcash_address::unified::{Encoding, Fvk};
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db");
    let path = path.to_str().unwrap();
    let network = WalletNetwork::Main;
    let seed=keys::mnemonic_to_seed("abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about").unwrap();
    let ufvk = UnifiedSpendingKey::from_seed(
        &network,
        seed.expose_secret(),
        zip32::AccountId::try_from(7).unwrap(),
    )
    .unwrap()
    .to_unified_full_viewing_key();
    let encoded = crate::wallet::keys::test_legacy_ufvk(vec![
        Fvk::Orchard(ufvk.orchard().unwrap().to_bytes()),
        Fvk::P2pkh(ufvk.transparent().unwrap().serialize().try_into().unwrap()),
    ])
    .unwrap()
    .encode(&network.network_type());
    let fp = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
        .unwrap()
        .to_bytes();
    let (uuid, _) = keys::import_hardware_account(
        path,
        network,
        "Ledger",
        &encoded,
        &fp,
        7,
        Some(2_500_000),
        HardwareSignerKind::Ledger,
    )
    .unwrap();
    let id = parse_account_uuid(&uuid).unwrap();
    let mut db = open_wallet_db(path, network).unwrap();
    // After NU6.3: the wallet libraries no longer build shielding before it.
    let tip = BlockHeight::from_u32(3_430_000);
    db.update_chain_tip(tip).unwrap();
    type CheckpointError = WalletError<
        (),
        commitment_tree::Error,
        (),
        <ConservativeZip317FeeRule as FeeRule>::Error,
        (),
        ReceivedNoteId,
    >;
    // Anchors sit at least one block behind the chain tip.
    let anchor = tip - 1;
    let _: Result<_, CheckpointError> =
        db.with_sapling_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
    let _: Result<_, CheckpointError> =
        db.with_orchard_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
    let _: Result<_, CheckpointError> =
        db.with_ironwood_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
    let external = ufvk.transparent().unwrap().derive_external_ivk().unwrap();
    let internal = ufvk.transparent().unwrap().derive_internal_ivk().unwrap();
    for i in 0..35u32 {
        let index = NonHardenedChildIndex::from_index(i / 2).unwrap();
        let address = if i % 2 == 0 {
            external.derive_address(index).unwrap()
        } else {
            internal.derive_address(index).unwrap()
        };
        let utxo = WalletTransparentOutput::from_parts(
            OutPoint::new([i as u8 + 1; 32], 0),
            TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
            Some(tip),
            None,
            None,
            None,
        )
        .unwrap();
        db.put_received_transparent_utxo(&utxo).unwrap();
    }
    assert!(
        !get_shield_transparent_status(path, network, &uuid)
            .unwrap()
            .can_shield
    );
    assert!(
        create_shield_transparent_pczt_for_live_tip(path, network, &uuid, "shield-test", None)
            .err()
            .unwrap()
            .message
            .contains("incomplete")
    );
    assert!(get_ledger_shielding_progress(path, network, &uuid)
        .await
        .unwrap_err()
        .message
        .contains("incomplete"));
    let progress = ledger_shielding_progress(&mut db, path, network, id).unwrap();
    assert_eq!(progress.input_limit, 32);
    assert_eq!(progress.input_count, 35);
    assert!(!progress.below_threshold);
    let (proposal, selected) =
        build_shielding_proposal(&mut db, path, network, id, shielding_threshold().unwrap())
            .unwrap();
    assert_eq!(proposal.steps().head.transparent_inputs().len(), 32);
    assert_eq!(proposal.steps().head.balance().proposed_change().len(), 1);
    assert_eq!(selected, Zatoshis::const_from_u64(32_000_000));
    let p = zcash_client_backend::data_api::wallet::create_pczt_from_proposal::<
        _,
        _,
        Infallible,
        _,
        Infallible,
        _,
    >(
        &mut db,
        &network,
        id,
        OvkPolicy::Sender,
        &proposal,
        None,
        BundlePadding::DEFAULT,
    )
    .unwrap();
    let bytes = p.serialize().unwrap();
    crate::wallet::ledger::validate_pczt_account(
        &bytes,
        crate::wallet::ledger::ExpectedAccount {
            account_index: 7,
            coin_type: 133,
            seed_fingerprint: fp,
            device_public_key: [0; 33],
        },
    )
    .unwrap();
    crate::wallet::ledger::build_pczt_full_signing_plan(
        &bytes,
        crate::wallet::ledger::LedgerAppSupport::OLDEST,
    )
    .unwrap();
    // Simulate the first round's inputs becoming spent, then select the remainder.
    // The persistent signed-operation pipeline already owns real broadcast recovery.
    let conn = Connection::open(path).unwrap();
    for input in proposal.steps().head.transparent_inputs() {
        conn.execute("DELETE FROM transparent_received_outputs WHERE transaction_id IN (SELECT id_tx FROM transactions WHERE txid=?1) AND output_index=?2",params![input.outpoint().hash().as_slice(),input.outpoint().n()]).unwrap();
    }
    let progress = ledger_shielding_progress(&mut db, path, network, id).unwrap();
    assert_eq!(progress.input_count, 3);
    let (next, _) =
        build_shielding_proposal(&mut db, path, network, id, shielding_threshold().unwrap())
            .unwrap();
    assert_eq!(next.steps().head.transparent_inputs().len(), 3);
    let first = proposal
        .steps()
        .head
        .transparent_inputs()
        .iter()
        .map(|u| u.outpoint())
        .collect::<HashSet<_>>();
    assert!(next
        .steps()
        .head
        .transparent_inputs()
        .iter()
        .all(|u| !first.contains(u.outpoint())));
    conn.execute("DELETE FROM transparent_received_outputs", [])
        .unwrap();
    assert_eq!(
        ledger_shielding_progress(&mut db, path, network, id)
            .unwrap()
            .input_count,
        0
    );
    let dust_address = external
        .derive_address(NonHardenedChildIndex::ZERO)
        .unwrap();
    let dust = WalletTransparentOutput::from_parts(
        OutPoint::new([240; 32], 0),
        // Above the spendable-output fee floor, below the shielding threshold.
        TxOut::new(
            Zatoshis::const_from_u64(50_000),
            dust_address.script().into(),
        ),
        Some(tip),
        None,
        None,
        None,
    )
    .unwrap();
    db.put_received_transparent_utxo(&dust).unwrap();
    let progress = ledger_shielding_progress(&mut db, path, network, id).unwrap();
    assert_eq!(progress.input_count, 1);
    assert!(progress.below_threshold);

    // A block leaves the coins unchecked. The overlay reads 0 inputs as
    // finished, so the read waits for them instead.
    let coin = |height| {
        WalletTransparentOutput::from_parts(
            OutPoint::new([241; 32], 0),
            TxOut::new(
                Zatoshis::const_from_u64(1_000_000),
                dust_address.script().into(),
            ),
            Some(height),
            None,
            None,
            None,
        )
        .unwrap()
    };
    conn.execute_batch(
        "CREATE TABLE ext_vizor_ledger_initial_discovery AS
         SELECT uuid AS account_uuid, 0 AS key_scope, 2 AS complete FROM accounts
         UNION ALL SELECT uuid, 1, 2 FROM accounts",
    )
    .unwrap();
    db.put_received_transparent_utxo(&coin(tip)).unwrap();
    db.update_chain_tip(tip + 1).unwrap();
    let mut read = std::pin::pin!(get_ledger_shielding_progress(path, network, &uuid));
    let wait = std::time::Duration::from_millis(700);
    assert!(tokio::time::timeout(wait, &mut read).await.is_err());
    // One coin checked could fund a shield, but not the amount shown.
    db.put_received_transparent_utxo(&coin(tip)).unwrap();
    assert!(tokio::time::timeout(wait, &mut read).await.is_err());
    db.put_received_transparent_utxo(&dust).unwrap();
    assert_eq!(read.await.unwrap().input_count, 2);

    // A leftover too small to shield still reads as one, not as none.
    conn.execute(
        "DELETE FROM transparent_received_outputs WHERE value_zat = 1000000",
        [],
    )
    .unwrap();
    db.update_chain_tip(tip + 2).unwrap();
    let mut read = std::pin::pin!(get_ledger_shielding_progress(path, network, &uuid));
    assert!(tokio::time::timeout(wait, &mut read).await.is_err());
    db.put_received_transparent_utxo(&dust).unwrap();
    let progress = read.await.unwrap();
    assert_eq!((progress.input_count, progress.below_threshold), (1, true));
}
#[test]
fn durable_private_transparent_policy_blocks_shielding_and_survives_startup() {
    use crate::wallet::keys::{self, HardwareSignerKind};
    use transparent::keys::{IncomingViewingKey, NonHardenedChildIndex};
    use zcash_address::unified::{Encoding, Fvk};
    const DISCOVERY_FORBIDDEN: &str = "Public transparent discovery is forbidden";
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db");
    let path = path.to_str().unwrap();
    let network = WalletNetwork::Main;
    let seed = keys::mnemonic_to_seed(
        "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
    )
    .unwrap();
    let ufvk = UnifiedSpendingKey::from_seed(
        &network,
        seed.expose_secret(),
        zip32::AccountId::try_from(7).unwrap(),
    )
    .unwrap()
    .to_unified_full_viewing_key();
    let encoded = crate::wallet::keys::test_legacy_ufvk(vec![
        Fvk::Orchard(ufvk.orchard().unwrap().to_bytes()),
        Fvk::P2pkh(ufvk.transparent().unwrap().serialize().try_into().unwrap()),
    ])
    .unwrap()
    .encode(&network.network_type());
    let fp = zip32::fingerprint::SeedFingerprint::from_seed(seed.expose_secret())
        .unwrap()
        .to_bytes();
    let (uuid, _) = keys::import_hardware_account(
        path,
        network,
        "Ledger",
        &encoded,
        &fp,
        7,
        Some(2_500_000),
        HardwareSignerKind::Ledger,
    )
    .unwrap();
    let id = parse_account_uuid(&uuid).unwrap();
    let mut db = open_wallet_db(path, network).unwrap();
    let tip = BlockHeight::from_u32(2_600_000);
    db.update_chain_tip(tip).unwrap();
    type CheckpointError = WalletError<
        (),
        commitment_tree::Error,
        (),
        <ConservativeZip317FeeRule as FeeRule>::Error,
        (),
        ReceivedNoteId,
    >;
    // Anchors sit at least one block behind the chain tip.
    let anchor = tip - 1;
    let _: Result<_, CheckpointError> =
        db.with_sapling_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
    let _: Result<_, CheckpointError> =
        db.with_orchard_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
    let _: Result<_, CheckpointError> =
        db.with_ironwood_tree_mut(|tree| Ok(tree.checkpoint(anchor)?));
    let external = ufvk.transparent().unwrap().derive_external_ivk().unwrap();
    for i in 0..3u32 {
        let address = external
            .derive_address(NonHardenedChildIndex::from_index(i).unwrap())
            .unwrap();
        let utxo = WalletTransparentOutput::from_parts(
            OutPoint::new([i as u8 + 1; 32], 0),
            TxOut::new(Zatoshis::const_from_u64(1_000_000), address.script().into()),
            Some(tip),
            None,
            None,
            None,
        )
        .unwrap();
        db.put_received_transparent_utxo(&utxo).unwrap();
    }
    let threshold = shielding_threshold().unwrap();
    // Under the public policy this build supports, the same wallet can shield.
    build_shielding_proposal(&mut db, path, network, id, threshold).unwrap();

    // A newer build durably applied PrivateRequired to this wallet.
    let conn = rusqlite::Connection::open(path).unwrap();
    conn.execute("UPDATE tpir_meta SET applied_mode = 2", [])
        .unwrap();
    let policy = |conn: &rusqlite::Connection| {
        conn.query_row(
            "SELECT applied_mode, policy_generation, min_reader_version FROM tpir_meta",
            [],
            |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, i64>(1)?,
                    row.get::<_, i64>(2)?,
                ))
            },
        )
        .unwrap()
    };

    // The handle opened before the transition resolves under it, as a fresh
    // handle does: private queries are off, so no private recovery runs, and
    // shielding is refused and says so.
    let error = build_shielding_proposal(&mut db, path, network, id, threshold).unwrap_err();
    assert_eq!(
        error,
        crate::wallet::failure::WalletFailure::coded(
            crate::wallet::failure::FailureCode::OptOutUnfinished,
            crate::wallet::sync::send::PRIVATE_QUERIES_OPT_OUT_UNFINISHED,
        )
    );
    let utxo = WalletTransparentOutput::from_parts(
        OutPoint::new([0xaa; 32], 0),
        TxOut::new(
            Zatoshis::const_from_u64(1_000_000),
            external
                .derive_address(NonHardenedChildIndex::ZERO)
                .unwrap()
                .script()
                .into(),
        ),
        Some(tip),
        None,
        None,
        None,
    )
    .unwrap();
    let error = db
        .put_received_transparent_utxo(&utxo)
        .unwrap_err()
        .to_string();
    // Nor does it record publicly discovered outputs under it.
    assert!(error.contains(DISCOVERY_FORBIDDEN), "{error}");

    // Startup migration keeps the stricter policy. A fresh handle honors it
    // instead of failing on the conflict, and shielding stays refused. With
    // private queries off no private recovery runs, so the refusal says so
    // instead of promising a recovery that will not come.
    keys::ensure_db_initialized(path, network).unwrap();
    assert_eq!(policy(&conn), (2, 0, 1));
    let mut reopened = open_wallet_db(path, network).unwrap();
    let error = build_shielding_proposal(&mut reopened, path, network, id, threshold).unwrap_err();
    assert_eq!(
        error,
        crate::wallet::failure::WalletFailure::coded(
            crate::wallet::failure::FailureCode::OptOutUnfinished,
            crate::wallet::sync::send::PRIVATE_QUERIES_OPT_OUT_UNFINISHED,
        )
    );
    assert_eq!(policy(&conn), (2, 0, 1));
}

#[test]
fn gift_card_ledger_preflight_counts_pool_actions_at_the_consensus_version() {
    use orchard::ValuePool;
    use zcash_protocol::consensus::BranchId;

    assert_eq!(
        super::payment_link_action_count(BranchId::Nu6_3, ValuePool::Orchard, 1, 31),
        Ok(32),
    );
    assert_eq!(
        super::payment_link_action_count(BranchId::Nu6_3, ValuePool::Orchard, 2, 31),
        Ok(33),
    );
    assert_eq!(
        super::payment_link_action_count(BranchId::Nu6_2, ValuePool::Orchard, 2, 31),
        Ok(31),
    );
    assert_eq!(
        super::payment_link_action_count(BranchId::Nu6_3, ValuePool::Ironwood, 1, 31),
        Ok(31),
    );
}

/// A distinct Orchard-only unified address for Gift Card card `index`.
fn gift_card_batch_address(index: u32) -> String {
    let ua = zcash_keys::address::UnifiedAddress::from_receivers(
        Some(gift_card_batch_orchard_receiver(index)),
        None,
        None,
        None,
        None,
    )
    .expect("UA with an Orchard receiver is valid");
    Address::from(ua)
        .to_zcash_address(&WalletNetwork::Main)
        .to_string()
}

fn gift_card_batch_orchard_receiver(index: u32) -> orchard::Address {
    let sk = orchard::keys::SpendingKey::from_bytes([42; 32]).unwrap();
    orchard::keys::FullViewingKey::from(&sk).address_at(index, orchard::keys::Scope::External)
}

/// Selected inputs of a fabricated Gift Card batch step, 100,000 zatoshis each.
#[derive(Clone, Copy, Default)]
struct BatchInputs {
    orchard: usize,
    ironwood: usize,
    sapling: usize,
}

/// Fabricates one step of a regtest Gift Card batch before NU6.3: `cards`
/// 1,000-zatoshi Orchard payments, a 10,000-zatoshi fee, and one Orchard
/// change output. `txid_seed` keeps inputs of separate steps distinct.
fn fabricated_batch_step(
    cards: u32,
    inputs: BatchInputs,
    txid_seed: u8,
) -> Proposal<WalletFeeRule, u32> {
    let network = WalletNetwork::Regtest;
    let input_value = 100_000u64;
    let rho = orchard::note::Rho::from_bytes(&[1; 32]).unwrap();
    let rseed = (0u8..=255)
        .find_map(|b| orchard::note::RandomSeed::from_bytes([b; 32], &rho).into_option())
        .expect("test rseed");
    let orchard_note = |version| {
        orchard::Note::from_parts(
            gift_card_batch_orchard_receiver(0),
            orchard::value::NoteValue::from_raw(input_value),
            rho,
            rseed,
            version,
        )
        .unwrap()
    };
    let orchard_notes: Vec<_> = (0..inputs.orchard)
        .map(|id| batch_received_note(id, txid_seed, orchard_note(orchard::note::NoteVersion::V2)))
        .collect();
    let ironwood_notes: Vec<_> = (inputs.orchard..inputs.orchard + inputs.ironwood)
        .map(|id| batch_received_note(id, txid_seed, orchard_note(orchard::note::NoteVersion::V3)))
        .collect();
    let sapling_recipient = sapling_crypto::zip32::ExtendedSpendingKey::master(&[7u8; 32])
        .default_address()
        .1;
    let first_sapling = inputs.orchard + inputs.ironwood;
    let sapling_notes: Vec<_> = (first_sapling..first_sapling + inputs.sapling)
        .map(|id| {
            let note = sapling_crypto::Note::from_parts(
                sapling_recipient,
                sapling_crypto::value::NoteValue::from_raw(input_value),
                sapling_crypto::Rseed::AfterZip212([3u8; 32]),
            );
            batch_received_note(id, txid_seed, note)
        })
        .collect();
    let input_count = (inputs.orchard + inputs.ironwood + inputs.sapling) as u64;
    let notes =
        ReceivedNotes::new(sapling_notes, orchard_notes, ironwood_notes).into_vec(&RetainAllNotes);
    let shielded_inputs = ShieldedInputs::from_parts(nonempty::NonEmpty::from_vec(notes).unwrap());

    let card_value = 1_000u64;
    let payments = (0..cards)
        .map(|index| {
            let ua = zcash_keys::address::UnifiedAddress::from_receivers(
                Some(gift_card_batch_orchard_receiver(index + 1)),
                None,
                None,
                None,
                None,
            )
            .unwrap();
            Payment::new(
                Address::from(ua).to_zcash_address(&network),
                Some(Zatoshis::const_from_u64(card_value)),
                None,
                None,
                None,
                vec![],
            )
            .unwrap()
        })
        .collect();
    let fee = 10_000u64;
    let change = input_count * input_value - u64::from(cards) * card_value - fee;
    let balance = TransactionBalance::new(
        vec![zcash_client_backend::fees::ChangeValue::shielded(
            ShieldedPool::Orchard,
            Zatoshis::from_u64(change).unwrap(),
            None,
        )],
        Zatoshis::const_from_u64(fee),
    )
    .unwrap();

    Proposal::single_step(
        TransactionRequest::new(payments).unwrap(),
        (0..cards as usize)
            .map(|i| (i, PoolType::ORCHARD))
            .collect(),
        vec![],
        Some(shielded_inputs),
        BlockHeight::from_u32(900),
        balance,
        ConservativeZip317FeeRule::for_target(
            &crate::wallet::network::WalletNetwork::Regtest,
            zcash_protocol::consensus::BlockHeight::from_u32(120),
        ),
        TargetHeight::from(BlockHeight::from_u32(1_000)),
        ConfirmationsPolicy::default(),
        false,
        false,
    )
    .expect("fabricated batch step should build")
}

fn batch_received_note<N>(id: usize, txid_seed: u8, note: N) -> ReceivedNote<u32, N> {
    let id = u32::try_from(id).unwrap();
    let mut txid = [txid_seed; 32];
    txid[..4].copy_from_slice(&id.to_le_bytes());
    ReceivedNote::from_parts(
        id,
        TxId::from_bytes(txid),
        0,
        note,
        zip32::Scope::External,
        Position::from(u64::from(id)),
        Some(BlockHeight::from_u32(20)),
        None,
    )
}

fn batch_orchard_inputs(orchard: usize) -> BatchInputs {
    BatchInputs {
        orchard,
        ..BatchInputs::default()
    }
}

fn validate_batch(
    proposal: &Proposal<WalletFeeRule, u32>,
    signer: Option<crate::wallet::keys::HardwareSignerKind>,
) -> Result<(), String> {
    let result = validate_payment_link_batch_proposal(proposal, WalletNetwork::Regtest, signer);
    if let Err(error) = &result {
        assert!(
            error
                .message
                .starts_with(PAYMENT_LINK_BATCH_REJECTION_PREFIX),
            "older builds show only prefixed batch errors: {}",
            error.message
        );
        assert!(
            error.code.is_some(),
            "the app picks its copy by code: {}",
            error.message
        );
    }
    result.map_err(String::from)
}

#[test]
fn gift_card_batch_rejects_more_than_one_funding_transaction_for_every_signer() {
    use crate::wallet::keys::HardwareSignerKind;

    let first = fabricated_batch_step(2, batch_orchard_inputs(1), 1);
    let second = fabricated_batch_step(2, batch_orchard_inputs(1), 2);
    let two_steps = Proposal::multi_step(
        ConservativeZip317FeeRule::for_target(
            &crate::wallet::network::WalletNetwork::Regtest,
            zcash_protocol::consensus::BlockHeight::from_u32(120),
        ),
        TargetHeight::from(BlockHeight::from_u32(1_000)),
        ConfirmationsPolicy::default(),
        nonempty::NonEmpty::from((
            first.steps().first().clone(),
            vec![second.steps().first().clone()],
        )),
    )
    .unwrap();

    for signer in [
        None,
        Some(HardwareSignerKind::Keystone),
        Some(HardwareSignerKind::Ledger),
        Some(HardwareSignerKind::Vault),
    ] {
        assert_eq!(
            validate_batch(&two_steps, signer).unwrap_err(),
            "This group can’t be funded in one transaction. \
             Try fewer cards or a smaller amount per card."
        );
        // Vault signs only on public networks from NU6.3, so its single
        // step is checked by the `vault_send` Gift Card tests instead.
        if signer != Some(HardwareSignerKind::Vault) {
            assert_eq!(validate_batch(&first, signer), Ok(()));
        }
    }
}

#[test]
fn gift_card_batch_hardware_signers_reject_sapling_inputs() {
    use crate::wallet::keys::HardwareSignerKind;

    let sapling = fabricated_batch_step(
        2,
        BatchInputs {
            orchard: 1,
            sapling: 1,
            ..BatchInputs::default()
        },
        1,
    );
    assert_eq!(validate_batch(&sapling, None), Ok(()));
    assert_eq!(
        validate_batch(&sapling, Some(HardwareSignerKind::Keystone)).unwrap_err(),
        "This group would spend older Sapling funds, which your Keystone can’t sign. \
         Try fewer cards or a smaller amount per card."
    );
    assert_eq!(
        validate_batch(&sapling, Some(HardwareSignerKind::Ledger)).unwrap_err(),
        "This group would spend older Sapling funds, which your Ledger can’t sign. \
         Try fewer cards or a smaller amount per card."
    );
    assert_eq!(
        validate_batch(&sapling, Some(HardwareSignerKind::Vault)).unwrap_err(),
        "This group would spend older Sapling funds, which Vizor Vault can’t sign in a group. \
         Try fewer cards or a smaller amount per card."
    );
}

/// Vault's own limits, not the Wallet's, decide which groups it signs: the
/// counts of the step meet `SpendPolicy::check_shape` and
/// `CompactSignerView::fit_one_request` from the vendored SDK.
#[test]
fn gift_card_batch_vault_counts_meet_the_sdk_limits() {
    use vault_core::spend::PROVISIONAL_MAX_REQUIRED_SIGNATURES as MAX_SIGNATURES;

    let admits = |cards: u32, inputs: usize| {
        let proposal = fabricated_batch_step(cards, batch_orchard_inputs(inputs), 1);
        let branch = consensus::BranchId::for_height(
            &WalletNetwork::Regtest,
            BlockHeight::from(proposal.min_target_height()),
        );
        let (shape, view) = vault_payment_link_batch_counts(&proposal, branch).unwrap();
        crate::wallet::vault::signing::policy::admits_one_payment(
            vault_protocol::NetworkId::Testnet,
            vault_core::SupportedConsensusBranch::latest(),
            shape,
            view,
        )
    };
    // The largest group, funded from as many notes as Vault signs for.
    assert!(admits(PAYMENT_LINK_BATCH_MAX_CARDS as u32, MAX_SIGNATURES));
    // One more note is one more signature, and an action past the pool's.
    assert!(!admits(
        PAYMENT_LINK_BATCH_MAX_CARDS as u32,
        MAX_SIGNATURES + 1
    ));
    // Spends alone can fill the request.
    assert!(!admits(2, MAX_SIGNATURES + 1));
}

/// Records the status observations actually sent.
struct RecordingStatusSource {
    observed: std::sync::Arc<std::sync::Mutex<Vec<TxId>>>,
}
impl zakura_pir_client::status::policy::StatusSource for RecordingStatusSource {
    type Session = Self;
    async fn open(self) -> Result<Self, zakura_pir_client::status::policy::StatusError> {
        Ok(self)
    }
}
impl zakura_pir_client::status::policy::StatusSession for RecordingStatusSource {
    async fn observe(
        &mut self,
        request: zakura_pir_client::status::policy::StatusRequest,
    ) -> Result<
        zakura_pir_client::status::policy::StatusObservation,
        zakura_pir_client::status::policy::StatusError,
    > {
        self.observed.lock().unwrap().push(request.txid);
        Ok(zakura_pir_client::status::policy::StatusObservation::NotFound)
    }
}

#[tokio::test]
async fn policy_transition_withholds_remaining_migration_status_checks() {
    let network = WalletNetwork::Regtest;
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
    let seed =
        crate::wallet::keys::mnemonic_to_seed(&crate::wallet::keys::generate_mnemonic()).unwrap();
    crate::wallet::keys::init_db_and_create_account(&path, network, &seed, Some(100), "migration")
        .unwrap();
    let policy = sync_engine::enhancement::EnhancementPolicy::for_preference(network, false);
    let mut status_db = super::super::open_wallet_db_for_read(&path, network).unwrap();
    policy.configure_db(&mut status_db);
    let candidates: Vec<_> = [0x41u8, 0x42]
        .iter()
        .map(
            |b| super::super::migration::UnbroadcastMigrationRecoveryCandidate {
                txid_hex: hex::encode([*b; 32]),
                status: "scheduled".into(),
                scheduled_height: 100,
            },
        )
        .collect();
    let txids = [0x41u8, 0x42].map(|b| TxId::from_bytes([b; 32]));
    // Every dispatch lands a transition that bumps the generation; the modes
    // keep public authority, so only the generation revokes.
    let _transitions = sync_engine::test_lwd::transition_on_every_dispatch(&path, network);
    let observed = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let gated_reader = |gate: &sync_engine::TransparentLookupGate| {
        sync_engine::enhancement::status::RoutedStatusReader::new(
            sync_engine::enhancement::status::gated(
                RecordingStatusSource {
                    observed: observed.clone(),
                },
                gate.clone(),
            ),
            RecordingStatusSource {
                observed: Default::default(),
            },
        )
    };
    let gate = |status_db: &super::super::WalletDatabase| {
        sync_engine::TransparentLookupGate::for_wallet(
            policy.public_transparent_lookups(status_db).unwrap(),
            &path,
            network,
        )
        .unwrap()
    };

    let first = gate(&status_db);
    let result = verify_unbroadcast_migration_txids_absent(
        &mut gated_reader(&first),
        &status_db,
        &first,
        &candidates,
        &txids,
        200,
    )
    .await;
    assert!(result.unwrap_err().contains("private transparent policy"));
    assert_eq!(*observed.lock().unwrap(), vec![txids[0]]);

    // A single candidate answered absent after a transition cannot retire the
    // run either: there is no later candidate to notice the revocation.
    let second = gate(&status_db);
    let result = verify_unbroadcast_migration_txids_absent(
        &mut gated_reader(&second),
        &status_db,
        &second,
        &candidates[..1],
        &txids[..1],
        200,
    )
    .await;
    assert!(result.unwrap_err().contains("private transparent policy"));
    assert_eq!(observed.lock().unwrap().len(), 2);
}

#[test]
fn gift_card_batch_ledger_rejects_fifth_recipient_before_signing() {
    use crate::wallet::keys::HardwareSignerKind;
    let proposal = fabricated_batch_step(5, batch_orchard_inputs(1), 1);
    assert_eq!(
        validate_batch(&proposal, Some(HardwareSignerKind::Ledger)).unwrap_err(),
        "This group has more shielded recipients than your Ledger can display (maximum 4). \
         Try fewer cards or a smaller amount per card."
    );
    // The device review budget does not constrain software or Keystone accounts.
    validate_batch(&proposal, None).unwrap();
    validate_batch(&proposal, Some(HardwareSignerKind::Keystone)).unwrap();
}

fn uniform_grid(interval: u32) -> zcash_protocol::zip318::AnchorGrid {
    zcash_protocol::zip318::AnchorGrid::new(
        zcash_protocol::zip318::AnchorBucketInterval::custom(
            std::num::NonZeroU32::new(interval).unwrap(),
        ),
        zcash_protocol::zip318::BlockSpacing::UNIFORM,
    )
}

#[test]
fn checkpoint_representatives_follow_the_nu7_grid() {
    // Testnet NU7 activates at 4,465,026: the last boundary before it is a
    // multiple of 144, the boundaries after it are multiples of 432.
    let checkpoints = [4_465_008, 4_465_152, 4_465_296, 4_465_584];
    let retained = checkpoint_representatives_for_scan(
        &checkpoints,
        4_134_000,
        4_465_000,
        4_465_600,
        migration::anchor_grid(
            WalletNetwork::Test,
            migration::MigrationTimingPolicy::Standard90Minutes,
        ),
    );
    assert_eq!(retained, BTreeSet::from([4_465_008, 4_465_152, 4_465_584]));
}

#[test]
fn nu7_padded_split_pczt_uses_reduced_fees_on_both_networks() {
    for (network, target) in [
        (WalletNetwork::Main, 3_543_405),
        (WalletNetwork::Test, 4_465_026),
    ] {
        let (pczt, _) = built_padded_v6_split_pczt_at(network, target, 16_000);
        crate::wallet::sync::pczt::redact_pczt_for_signer(&pczt.bytes).unwrap();
        let fee_rule =
            ConservativeZip317FeeRule::for_target(&network, BlockHeight::from_u32(target));
        let fee = fee_rule
            .fee_required(
                &network,
                BlockHeight::from_u32(target),
                vec![TransparentInputSize::Known(P2PKH_STANDARD_INPUT_SIZE - 50); 3],
                std::iter::empty::<usize>(),
                0,
                0,
                0,
                zcash_primitives::transaction::fees::IronwoodFeeInputs::default(),
            )
            .unwrap();
        assert_eq!(u64::from(fee), 3_000);
    }
}

#[test]
fn stored_legacy_migration_fees_remain_supported_without_changing_new_fees() {
    for (network, activation) in [
        (WalletNetwork::Main, 3_543_405),
        (WalletNetwork::Test, 4_465_026),
    ] {
        for target in [activation - 1, activation, activation + 1] {
            let canonical = if target < activation { 15_000 } else { 3_000 };
            assert_eq!(
                canonical_migration_fee_zatoshi(network, target).unwrap(),
                canonical
            );
            assert!(stored_migration_fee_is_supported(network, target, 15_000).unwrap());
            assert!(stored_migration_fee_is_supported(network, target, canonical).unwrap());
            assert_eq!(
                stored_migration_fee_is_supported(network, target, 3_000).unwrap(),
                target >= activation
            );
            for invalid in [0, 1_000, 4_000, 20_000] {
                assert!(!stored_migration_fee_is_supported(network, target, invalid).unwrap());
            }
        }
    }
}

#[test]
fn fee_rebuild_waits_for_upgrade_stop_but_reprices_new_branch_replacements() {
    let activation = 4_465_026;
    for (signed_target, held) in [(activation - 500, true), (activation, false)] {
        let (_temp_dir, db_path, run_id, txid) = create_outbox_receipt_test_run(69_120);
        let conn = Connection::open(&db_path).unwrap();
        conn.execute(
            "UPDATE vizor_migration_denomination_stages
             SET status = 'confirmed', confirmed_mined_height = 90,
                 confirmed_block_hash = zeroblob(32)
             WHERE run_id = ?1",
            params![run_id],
        )
        .unwrap();
        conn.execute(
            "UPDATE vizor_migration_pending_txs
             SET target_height = ?1, scheduled_height = ?1, expiry_height = ?2,
                 fee_zatoshi = 15000, status = 'needs_resign'
             WHERE run_id = ?3 AND txid_hex = ?4",
            params![
                signed_target,
                migration::zip318_canonical_migration_expiry_height(
                    &WalletNetwork::Test,
                    signed_target
                )
                .unwrap(),
                run_id,
                txid
            ],
        )
        .unwrap();
        drop(conn);
        // The tip can reach NU7 before scanning has stopped the old-branch run.
        assert_eq!(
            migration::network_upgrade_holds_broadcasts(
                &db_path,
                WalletNetwork::Test,
                &run_id,
                activation - 1
            )
            .unwrap(),
            held
        );
        let rebuild = pending_migration_policy_rebuild_message(
            &db_path,
            WalletNetwork::Test,
            &run_id,
            activation - 1,
        )
        .unwrap();
        if held {
            assert!(
                rebuild.is_none(),
                "An upgrade-held run must wait for its stop: {rebuild:?}"
            );
        } else {
            assert!(rebuild.unwrap().contains("outdated canonical fee"));
        }
    }
}

/// A wallet whose only spendable notes are the given legacy Orchard notes.
struct LegacyOrchardNotes(Vec<ReceivedNote<u32, orchard::Note>>);

impl LegacyOrchardNotes {
    fn selected(&self, sources: &[ShieldedPool], exclude: &[u32]) -> ReceivedNotes<u32> {
        let notes = if sources.contains(&ShieldedPool::Orchard) {
            self.0
                .iter()
                .filter(|note| !exclude.contains(note.internal_note_id()))
                .cloned()
                .collect()
        } else {
            vec![]
        };
        ReceivedNotes::new(vec![], notes, vec![])
    }
}

impl InputSource for LegacyOrchardNotes {
    type Error = String;
    type AccountId = u32;
    type NoteRef = u32;

    fn get_spendable_note(
        &self,
        _txid: &TxId,
        _protocol: ShieldedPool,
        _index: u32,
        _target_height: TargetHeight,
        _lock_filter: LockFilter<'_>,
    ) -> Result<Option<ReceivedNote<Self::NoteRef, Note>>, Self::Error> {
        Ok(None)
    }

    fn select_spendable_notes(
        &self,
        _account: Self::AccountId,
        _target_value: TargetValue,
        sources: &[ShieldedPool],
        _target_height: TargetHeight,
        _confirmations_policy: ConfirmationsPolicy,
        exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
    ) -> Result<ReceivedNotes<Self::NoteRef>, Self::Error> {
        Ok(self.selected(sources, exclude))
    }

    fn select_spendable_notes_for_consolidation(
        &self,
        _account: Self::AccountId,
        _value: Zatoshis,
        source: ShieldedPool,
        _target_height: TargetHeight,
        _confirmations_policy: ConfirmationsPolicy,
        exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
        _max_additional_notes: usize,
    ) -> Result<ConsolidationNotes<Self::NoteRef>, Self::Error> {
        Ok(ConsolidationNotes::from_parts(
            self.selected(&[source], exclude),
            ReceivedNotes::empty(),
        ))
    }

    fn select_unspent_notes(
        &self,
        _account: Self::AccountId,
        sources: &[ShieldedPool],
        _target_height: TargetHeight,
        exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
    ) -> Result<ReceivedNotes<Self::NoteRef>, Self::Error> {
        Ok(self.selected(sources, exclude))
    }

    fn get_account_metadata(
        &self,
        _account: Self::AccountId,
        _selector: &NoteFilter,
        _target_height: TargetHeight,
        exclude: &[Self::NoteRef],
        _lock_filter: LockFilter<'_>,
    ) -> Result<AccountMeta, Self::Error> {
        let selected = self.selected(&[ShieldedPool::Orchard], exclude);
        Ok(AccountMeta::new(
            None,
            Some(zcash_client_backend::data_api::PoolMeta::new(
                selected.orchard().len(),
                selected.total_value().map_err(|e| e.to_string())?,
            )),
            None,
        ))
    }
}

/// The send-max quote for `note_count` legacy Orchard notes of 100,000
/// zatoshis and a transparent recipient, with NU6.3 active, and the answer of
/// the send flow's selector and change strategy to a proposal of an amount.
fn legacy_orchard_send_max(
    note_count: u32,
) -> (
    SendMaxEstimateResult,
    impl FnMut(u64) -> Result<Result<SendMaxEstimateResult, u64>, String>,
) {
    let network = WalletNetwork::Regtest;
    let target_height = TargetHeight::from(BlockHeight::from_u32(1_000));
    let anchor_height = BlockHeight::from_u32(900);
    let notes: Vec<_> = (0..note_count)
        .map(|index| consolidation_test_orchard_note(7 + index, 7 + index as u8))
        .collect();
    let to = Address::Transparent(taddr(9)).to_zcash_address(&network);
    let fee_rule =
        move || ConservativeZip317FeeRule::for_target(&network, BlockHeight::from(target_height));

    let quote = summarize_send_max_proposal(
        &build_transparent_recipient_send_max_proposal_from_notes(
            network,
            target_height,
            anchor_height,
            to.clone(),
            None,
            ReceivedNotes::new(vec![], notes.clone(), vec![]),
            fee_rule(),
        )
        .unwrap(),
    )
    .unwrap();

    let source = LegacyOrchardNotes(notes);
    let propose = move |amount_zatoshi| {
        let (change_strategy, selector) =
            zip317_helper::<LegacyOrchardNotes>(fee_rule(), None, false);
        send_max_attempt(selector.propose_transaction(
            &network,
            &source,
            target_height,
            anchor_height,
            confirmations_policy(),
            0u32,
            build_send_request(&to.encode(), amount_zatoshi, None)?,
            &change_strategy,
            &ordinary_send_spend_policy(false),
            Some(TxVersion::V6),
        ))
    };
    (quote, propose)
}

// One note: the change output fits in the padding of the Orchard bundle.
#[test]
fn send_max_quote_for_one_legacy_orchard_note_is_unchanged() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(400).unwrap();
    let (quote, mut propose) = legacy_orchard_send_max(1);
    let (quoted_amount, quoted_fee) = (quote.amount_zatoshi, quote.fee_zatoshi);
    assert!(propose(quoted_amount).unwrap().is_ok());

    let max = realizable_send_max(quote, &mut propose).unwrap();
    assert_eq!(max.amount_zatoshi, quoted_amount);
    assert_eq!(max.fee_zatoshi, quoted_fee);
}

// Two notes and the change output make three Orchard actions from NU6.3,
// where the quote counts two.
#[test]
fn send_max_quote_pays_for_the_change_action_of_two_legacy_orchard_notes() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(400).unwrap();
    let (quote, mut propose) = legacy_orchard_send_max(2);
    let quoted_amount = quote.amount_zatoshi;
    assert_eq!(quoted_amount + quote.fee_zatoshi, 200_000);
    assert_eq!(propose(quoted_amount).unwrap().err(), Some(5_000));

    let max = realizable_send_max(quote, &mut propose).unwrap();
    assert_eq!(max.amount_zatoshi, quoted_amount - 5_000);
    assert_eq!(max.amount_zatoshi + max.fee_zatoshi, 200_000);
    assert!(propose(max.amount_zatoshi).unwrap().is_ok());
}

// The same shortfall at the NU7 marginal fee, for two and for three notes.
#[test]
fn send_max_quote_pays_for_the_change_action_after_nu7() {
    crate::wallet::network::configure_regtest_nu6_3_activation_height(400).unwrap();
    crate::wallet::network::configure_regtest_nu7_activation_height(500).unwrap();
    for note_count in [2, 3] {
        let input_total = 100_000 * u64::from(note_count);
        let (quote, mut propose) = legacy_orchard_send_max(note_count);
        let quoted_amount = quote.amount_zatoshi;
        assert_eq!(propose(quoted_amount).unwrap().err(), Some(1_000));

        let max = realizable_send_max(quote, &mut propose).unwrap();
        assert_eq!(max.amount_zatoshi, quoted_amount - 1_000);
        assert_eq!(max.amount_zatoshi + max.fee_zatoshi, input_total);
        assert!(propose(max.amount_zatoshi).unwrap().is_ok());
    }
}

#[test]
fn send_max_quote_fails_when_no_amount_is_proposable() {
    let quote = || SendMaxEstimateResult {
        amount_zatoshi: 10_000,
        fee_zatoshi: 5_000,
        needs_sapling_params: false,
    };
    // The shortfall is as large as the amount.
    assert!(realizable_send_max(quote(), |_| Ok(Err(10_000))).is_err());

    // The shortfall never ends.
    let mut attempts = 0;
    let result = realizable_send_max(quote(), |_| {
        attempts += 1;
        Ok(Err(1))
    });
    assert!(result.is_err());
    assert_eq!(attempts, SEND_MAX_QUOTE_ATTEMPTS);

    // A failure of the selector itself is passed on.
    let result = realizable_send_max(quote(), |_| Err("selector failed".to_string()));
    assert_eq!(result.err().as_deref(), Some("selector failed"));
}

#[test]
fn oversized_raw_tx_is_rejected_on_broadcast_and_resubmission_paths() {
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("resubmit_oversized.db");
    let db_path_str = db_path.to_str().unwrap();

    let oversized_raw = vec![0xAAu8; super::super::tx_limits::TX_SIZE_BYTES_MAX as usize + 1];
    let txid = TxId::from_bytes([0x77u8; 32]);

    // Minimal schema matching `get_resubmittable_txs` and `broadcast_created_transactions`.
    let conn = Connection::open(db_path_str).unwrap();
    conn.execute_batch(
        "CREATE TABLE transactions (
             id_tx INTEGER PRIMARY KEY,
             txid BLOB UNIQUE,
             mined_height INTEGER,
             expiry_height INTEGER,
             raw BLOB
         );
         CREATE TABLE v_transactions (
             txid BLOB,
             mined_height INTEGER,
             expiry_height INTEGER,
             account_balance_delta INTEGER,
             raw BLOB
         );
         CREATE TABLE tx_retrieval_queue (
             txid BLOB,
             query_type INTEGER
         );
         CREATE TABLE vizor_mined_transactions (
             txid BLOB
         );
         CREATE TABLE sapling_received_notes (
             transaction_id INTEGER,
             commitment_tree_position INTEGER
         );
         CREATE TABLE orchard_received_notes (
             transaction_id INTEGER,
             commitment_tree_position INTEGER
         );
         CREATE TABLE ironwood_received_notes (
             transaction_id INTEGER,
             commitment_tree_position INTEGER
         );",
    )
    .unwrap();
    conn.execute(
        "INSERT INTO transactions (id_tx, txid, mined_height, expiry_height, raw) VALUES (1, ?1, NULL, 1000, ?2)",
        params![txid.as_ref(), &oversized_raw],
    )
    .unwrap();
    conn.execute(
        "INSERT INTO v_transactions (txid, mined_height, expiry_height, account_balance_delta, raw)
         VALUES (?1, NULL, 1000, -100000, ?2)",
        params![txid.as_ref(), &oversized_raw],
    )
    .unwrap();
    drop(conn);

    let rt = tokio::runtime::Runtime::new().unwrap();
    rt.block_on(async {
        // 1. Common isolated broadcast path rejects locally with terminal "Broadcast rejected:".
        let url = "http://127.0.0.1:1";
        let network = WalletNetwork::Regtest;
        let isolated_err = broadcast_raw_transaction_isolated(url, network, &oversized_raw)
            .await
            .unwrap_err();
        assert!(
            isolated_err.starts_with("Broadcast rejected: TX_LIMIT_EXCEEDED:"),
            "unexpected isolated error: {isolated_err}"
        );

        // 2. Common gRPC client broadcast path rejects locally before sending over the wire.
        let channel = tonic::transport::Endpoint::from_static("http://127.0.0.1:1").connect_lazy();
        let mut client = zcash_client_backend::proto::service::compact_tx_streamer_client::CompactTxStreamerClient::new(channel);
        let direct_err = CheckedBroadcast::prepare(url, network, &oversized_raw, Some((&client, 100)))
            .await
            .err()
            .expect("oversized bytes must fail before the branch RPC")
            .to_string();
        assert!(
            direct_err.starts_with("Broadcast rejected: TX_LIMIT_EXCEEDED:"),
            "unexpected direct error: {direct_err}"
        );

        // 3. `broadcast_created_transactions` surfaces `broadcast_failure_kind == Some("rejected")`.
        let created = broadcast_created_transactions(
            db_path_str,
            url,
            network,
            &[txid],
            "test-oversized",
        )
        .await;
        assert_eq!(created.broadcast_failure_kind, Some("rejected"));
        assert_eq!(created.status, CreatedBroadcastResult::PENDING_BROADCAST);
        assert!(created
            .message
            .as_deref()
            .unwrap_or("")
            .starts_with("Broadcast rejected: TX_LIMIT_EXCEEDED:"));

        // 4. `resubmit_pending_transactions` refuses oversized tx terminally without retrying.
        let exit_checks = Cell::new(0usize);
        let stats = resubmit_pending_transactions(
            network,
            db_path_str,
            url,
            &mut client,
            100,
            &HashSet::new(),
            || {
                exit_checks.set(exit_checks.get() + 1);
                false
            },
        )
        .await;
        assert_eq!(stats.attempted, 1);
        assert_eq!(stats.succeeded, 0);
        assert_eq!(stats.failed, 1);
        // 1 initial check + 1 per-iteration check; NO retry check (which would be 3).
        assert_eq!(exit_checks.get(), 2);
    });
}
