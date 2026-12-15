//! Crosses NU8 on a zakurad and ztreamerd regtest chain (`scripts/nu8-regtest`) with a
//! funded wallet, one block at a time, and checks the rows of the tip table in
//! `docs/network-upgrades.md` that apply to sends and shielding.
//!
//! Run with `scripts/nu8-regtest/run-rust-test.sh`. One process serves one NU8 schedule
//! (the Bonsai activation is a process-wide `OnceLock`), so every test in this file uses the
//! heights in `NU8_REGTEST_*`.

mod nu8_regtest;

use nu8_regtest::*;
use rust_lib_zcash_wallet::api::wallet as wallet_api;

/// Blocks that funding takes after the starting tip: five coinbase blocks and maturity.
const FUNDING_BLOCKS: u64 = 5 + 100;

#[test]
#[ignore = "requires the NU8 regtest chain (scripts/nu8-regtest)"]
fn sends_and_shielding_cross_nu8_activation() {
    let heights = configure_wallet();
    let a = heights.nu8;
    run_harness("up.sh", &[]);
    assert!(
        latest_height() + FUNDING_BLOCKS + 12 <= a,
        "NU8 at {a} leaves no room to fund before A-12; reset the lane or raise NU8_REGTEST_NU8_HEIGHT"
    );

    let window =
        wallet_api::get_network_upgrade_window(NETWORK.into(), a - 20).expect("upgrade window");
    if nu8_from_rpc() {
        // The compiled schedule ends at NU7, so only the server can announce NU8.
        eprintln!(
            "nu8: wallet NU8 from GetLightdInfo; compiled window at A-20: {}",
            window.map_or("none".into(), |w| format!(
                "next {} hold from {}",
                w.next_activation_height, w.send_hold_from_tip
            ))
        );
    } else {
        let window = window.expect("NU8 is scheduled on this chain");
        assert_eq!(window.next_activation_height, a);
        assert_eq!(window.send_hold_from_tip, a - 4);
    }

    let wallet = Wallet::create("NU8 sender");
    // Ironwood coinbase for sends, transparent coinbase for shielding. Both need 100 confirmations.
    run_harness("fund-coinbase.sh", &[&wallet.unified_address, "3", "0"]);
    run_harness(
        "fund-coinbase.sh",
        &[&wallet.transparent_address, "2", "100"],
    );
    wallet.sync();
    let funded = wallet.balance();
    assert!(
        funded.ironwood > 0,
        "no Ironwood funds: {}",
        describe(&funded)
    );
    assert!(
        funded.transparent > 0,
        "no transparent funds: {}",
        describe(&funded)
    );
    eprintln!(
        "nu8: funded at tip {}: {}",
        latest_height(),
        describe(&funded)
    );

    // Up to A-12: normal. The send's expiry is capped at the last old-branch block.
    mine_to(a - 12);
    wallet.sync();
    let early = wallet.send_to_self().expect("send at A-12");
    assert_eq!(branch_id(&early), NU7_BRANCH_ID, "send at A-12");
    assert!(
        expiry_height(&early) <= a - 1,
        "send at A-12 expires after A-1"
    );
    mine(1);
    assert_eq!(
        mined_height(&early),
        Some(a - 11),
        "send at A-12 mines in the next block"
    );
    eprintln!(
        "nu8: A-12 send {early} branch 0x{:08x} expiry {} mined at A-11",
        branch_id(&early),
        expiry_height(&early)
    );

    // A-4 to A-2: sends and shielding are refused with the hold message.
    for tip in [a - 4, a - 3, a - 2] {
        mine_to(tip);
        wallet.sync();
        let send = wallet.send_to_self();
        assert!(
            send.as_ref().is_err_and(|e| e.contains(SEND_HOLD_TEXT)),
            "send at tip A-{}: {send:?}",
            a - tip
        );
        let shield = wallet.shield();
        assert!(
            shield.as_ref().is_err_and(|e| e.contains(SEND_HOLD_TEXT)),
            "shielding at tip A-{}: {shield:?}",
            a - tip
        );
        eprintln!(
            "nu8: tip A-{}: send and shielding refused with the hold message",
            a - tip
        );
    }

    // A-1: new transactions target block A on the NU8 branch and are accepted.
    mine_to(a - 1);
    wallet.sync();
    let edge_send = wallet.send_to_self().expect("send at A-1");
    assert_eq!(branch_id(&edge_send), NU8_BRANCH_ID, "send at A-1");
    let edge_shield = wallet.shield().expect("shielding at A-1");
    assert_eq!(branch_id(&edge_shield), NU8_BRANCH_ID, "shielding at A-1");
    mine(1);
    assert_eq!(
        mined_height(&edge_send),
        Some(a),
        "send at A-1 mines in block A"
    );
    assert_eq!(
        mined_height(&edge_shield),
        Some(a),
        "shielding at A-1 mines in block A"
    );
    eprintln!("nu8: A-1 send {edge_send} and shielding {edge_shield} on branch 0x{NU8_BRANCH_ID:08x}, mined in block A={a}");

    // After A: ordinary sends on the NU8 branch.
    mine(5);
    wallet.sync();
    let late = wallet.send_to_self().expect("send after A");
    assert_eq!(branch_id(&late), NU8_BRANCH_ID, "send after A");
    mine(1);
    assert_eq!(mined_height(&late), Some(a + 6));
    eprintln!("nu8: A+5 send {late} on branch 0x{NU8_BRANCH_ID:08x}, mined at A+6");
    // A fresh sync from the same DB keeps balances and history.
    wallet.sync();
    let before = wallet.balance();
    let history_before = wallet.history_txids();
    wallet.sync();
    assert_eq!(wallet.balance().total, before.total);
    let history_after = wallet.history_txids();
    assert_eq!(history_after, history_before);
    for txid in [&early, &edge_send, &edge_shield, &late] {
        assert!(
            history_after.contains(txid) || history_after.contains(&reversed_hex(txid)),
            "history lacks {txid}"
        );
    }
    eprintln!(
        "nu8: re-sync kept balance {} and {} history entries",
        before.total,
        history_after.len()
    );
}
