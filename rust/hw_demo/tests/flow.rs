//! The whole demo, headless: setup, a key switch of 20 notes, a payment, Alice's late
//! note from her software wallet, a second key switch for it, a payment that spends it, a
//! 5x5 round, a rejection on the device, a restart, and every negative case. Then the same
//! over QR frames, and a key switch that the app closes on twice.

use std::{collections::BTreeSet, fs, time::Instant};

use hw_demo::{device::VirtualKeystone, wire::HardwareSigner, Demo, Signer, WALLET};
use serde_json::Value;
use ur_registry::{traits::RegistryItem, zcash::zcash_pczt::ZcashPczt};

/// Runs `action` and returns the log entries it added.
fn run(demo: &mut Demo, action: &str) -> Vec<Value> {
    let before = demo.snapshot()["log"].as_array().unwrap().len();
    let start = Instant::now();
    demo.run(action);
    let log = demo.snapshot()["log"].as_array().unwrap().clone();
    let added = log[before..].to_vec();
    for entry in &added {
        eprintln!(
            "[{action} {:>6} ms] {} / {}: {} ({})",
            start.elapsed().as_millis(),
            entry["step"].as_str().unwrap(),
            entry["actor"].as_str().unwrap(),
            entry["text"].as_str().unwrap(),
            entry["outcome"].as_str().unwrap(),
        );
        for fact in entry["facts"].as_array().unwrap() {
            eprintln!(
                "      {}: {}",
                fact[0].as_str().unwrap(),
                fact[1].as_str().unwrap()
            );
        }
    }
    added
}

/// Starts `action`, confirms on the Keystone and lets the phone finish.
fn confirmed(demo: &mut Demo, action: &str) -> Vec<Value> {
    let mut log = run(demo, action);
    assert_eq!(
        demo.snapshot()["awaiting"],
        "device",
        "{action} waits on the device"
    );
    assert!(demo.snapshot()["keystone"]["review"]["error"].is_null());
    log.extend(run(demo, "device_confirm"));
    log.extend(run(demo, "phone_continue"));
    assert!(demo.snapshot()["awaiting"].is_null());
    log
}

/// The outcomes of `log`'s entries from `actor`.
fn outcomes<'a>(log: &'a [Value], actor: &str) -> Vec<&'a str> {
    log.iter()
        .filter(|entry| entry["actor"] == actor)
        .map(|entry| entry["outcome"].as_str().unwrap())
        .collect()
}

/// Asserts that a negative case left `balance` alone and ended in `refused` refusals by
/// the prover and `rejected` rejections by the node.
fn stopped(demo: &Demo, log: &[Value], balance: &str, refused: usize, rejected: usize) {
    assert!(
        outcomes(log, WALLET)
            .iter()
            .all(|outcome| *outcome != "error"),
        "{log:#?}"
    );
    assert!(
        !outcomes(log, "Node").contains(&"ok"),
        "the node accepted an attack: {log:#?}"
    );
    let count = |outcome| {
        log.iter()
            .filter(|entry| entry["outcome"] == outcome)
            .count()
    };
    assert_eq!(count("refused"), refused, "{log:#?}");
    assert_eq!(count("rejected"), rejected, "{log:#?}");
    assert_eq!(demo.snapshot()["wallet"]["balance"], balance);
}

/// The C of each key switch from this wallet or Alice's, in chain order.
fn commitments(demo: &Demo) -> Vec<String> {
    let blocks = demo.snapshot()["chain"]["blocks"].clone();
    let facts = blocks.as_array().unwrap().iter();
    let facts = facts.filter_map(|block| block["on_chain"].as_array());
    facts
        .flatten()
        .filter(|fact| fact[0] == "On chain: C")
        .map(|fact| fact[1].as_str().unwrap().into())
        .collect()
}

#[test]
fn key_switch_payments_late_note_and_attacks() {
    let dir = std::env::temp_dir().join(format!("hw-demo-test-{}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    let mut demo = Demo::open(Some(&dir), Signer::Virtual).unwrap();
    let wallet = |demo: &Demo| demo.snapshot()["wallet"].clone();
    assert_eq!(wallet(&demo)["balance"], "29.00 ZEC");
    assert_eq!(wallet(&demo)["old_notes"], 20);

    // One key switch moves all 20 notes into two.
    let log = confirmed(&mut demo, "key_switch");
    assert_eq!(outcomes(&log, "Node"), ["ok"]);
    assert_eq!(wallet(&demo)["switched"], true);
    assert_eq!(wallet(&demo)["balance"], "28.9999 ZEC");
    assert_eq!(wallet(&demo)["old_notes"], 0);
    assert_eq!(wallet(&demo)["new_notes"], 2);

    let log = confirmed(&mut demo, "pay_bob_3");
    assert_eq!(outcomes(&log, "Node"), ["ok"]);
    assert_eq!(wallet(&demo)["balance"], "25.9998 ZEC");
    // Change from after the switch isn't a late note.
    assert_eq!(wallet(&demo)["has_late_note"], false);

    // Alice makes her own key switch and pays with the same payment proof, and the wallet
    // finds the note by trial decryption.
    assert_eq!(wallet(&demo)["alice_balance"], "5.00 ZEC");
    let log = run(&mut demo, "alice_late_note");
    assert_eq!(outcomes(&log, "Node"), ["ok", "ok"]);
    assert_eq!(wallet(&demo)["has_late_note"], true);
    assert_eq!(wallet(&demo)["old_notes"], 1);
    assert_eq!(wallet(&demo)["balance"], "27.9998 ZEC");
    assert_eq!(wallet(&demo)["alice_balance"], "2.9998 ZEC");

    // The attacks on a key switch need a note at an old address.
    let log = run(&mut demo, "negative:3");
    stopped(&demo, &log, "27.9998 ZEC", 0, 2);
    let log = run(&mut demo, "negative:4");
    stopped(&demo, &log, "27.9998 ZEC", 0, 1);
    let log = run(&mut demo, "negative:6");
    stopped(&demo, &log, "27.9998 ZEC", 0, 1);

    // The late note takes a second key switch, and no two share a C.
    let log = confirmed(&mut demo, "key_switch");
    assert_eq!(outcomes(&log, "Node"), ["ok"]);
    assert_eq!(wallet(&demo)["old_notes"], 0);
    assert_eq!(wallet(&demo)["balance"], "27.9997 ZEC");
    let commitments = commitments(&demo);
    assert_eq!(commitments.len(), 3);
    assert_eq!(commitments.iter().collect::<BTreeSet<_>>().len(), 3);

    let log = confirmed(&mut demo, "pay_bob_4");
    assert_eq!(outcomes(&log, "Node"), ["ok"]);
    assert_eq!(wallet(&demo)["balance"], "23.9996 ZEC");
    assert_eq!(wallet(&demo)["new_notes"], 2);

    // Alice sends five 1 ZEC notes in one 5x5 JoinSplit, and one 5x5 payment
    // spends them all.
    let log = run(&mut demo, "small_notes:5");
    assert_eq!(outcomes(&log, "Node"), ["ok"]);
    assert_eq!(wallet(&demo)["balance"], "28.9996 ZEC");
    assert_eq!(wallet(&demo)["new_notes"], 7);
    let log = confirmed(&mut demo, "pay_small:5");
    assert_eq!(outcomes(&log, "Node"), ["ok"]);
    assert_eq!(wallet(&demo)["balance"], "23.9996 ZEC");
    assert_eq!(wallet(&demo)["new_notes"], 2);

    // A rejection on the device sends nothing.
    run(&mut demo, "pay_bob_3");
    run(&mut demo, "device_reject");
    let log = run(&mut demo, "phone_continue");
    assert_eq!(outcomes(&log, WALLET), ["refused"]);
    assert_eq!(wallet(&demo)["balance"], "23.9996 ZEC");

    // The state survives a restart.
    let height = demo.snapshot()["chain"]["height"].clone();
    drop(demo);
    let mut demo = Demo::open(Some(&dir), Signer::Virtual).unwrap();
    assert_eq!(demo.snapshot()["chain"]["height"], height);
    assert_eq!(wallet(&demo)["balance"], "23.9996 ZEC");

    let log = run(&mut demo, "negative:1");
    stopped(&demo, &log, "23.9996 ZEC", 1, 1);
    let log = run(&mut demo, "negative:2");
    stopped(&demo, &log, "23.9996 ZEC", 1, 0);
    let log = confirmed(&mut demo, "negative:5");
    stopped(&demo, &log, "23.9996 ZEC", 1, 1);

    fs::remove_dir_all(&dir).unwrap();
}

/// The frames a Keystone shows for `reply`: a `zcash-pczt` UR, like its Bonsai
/// replies.
fn frames(reply: Vec<u8>) -> String {
    let cbor: Vec<u8> = ZcashPczt::new(reply).try_into().unwrap();
    let mut encoder =
        ur::Encoder::new(&cbor, 200, ZcashPczt::get_registry_type().get_type()).unwrap();
    let frames: Vec<String> = (0..encoder.fragment_count())
        .map(|_| encoder.next_part().unwrap())
        .collect();
    frames.join("\n")
}

/// The request the phone's frames carry.
fn request(frames: &Value) -> Vec<u8> {
    let mut decoder = ur::Decoder::default();
    for frame in frames.as_array().unwrap() {
        decoder
            .receive(&frame.as_str().unwrap().to_lowercase())
            .unwrap();
    }
    ZcashPczt::try_from(decoder.message().unwrap().unwrap())
        .unwrap()
        .get_data()
}

/// Pairing, a key switch of 20 notes and a payment of everything they held, over QR
/// frames, with a virtual Keystone scanning the phone's frames and showing its own.
#[test]
fn qr_keystone_spends_twenty_notes() {
    let circuits = hw_demo::circuits::circuits();
    let mut keystone = VirtualKeystone::from_seed("Keystone", &[7; 64]).unwrap();
    let mut demo = Demo::open(None, Signer::Qr).unwrap();
    for action in ["pairing", "key_switch", "pay_all"] {
        if action != "pairing" {
            run(&mut demo, action);
        }
        assert_eq!(demo.snapshot()["awaiting"], "device", "{action}");
        keystone
            .send(request(&demo.snapshot()["keystone"]["frames"]))
            .unwrap();
        keystone.confirm(circuits).unwrap();
        let reply = frames(keystone.receive().unwrap());
        run(&mut demo, &format!("qr:{reply}"));
        assert_eq!(demo.snapshot()["awaiting"], "phone", "{action}");
        // The camera can deliver more frames once the reply is complete.
        assert!(run(&mut demo, &format!("qr:{reply}")).is_empty());
        let log = run(&mut demo, "phone_continue");
        assert!(!outcomes(&log, WALLET).contains(&"error"), "{action}");
        assert!(demo.snapshot()["awaiting"].is_null(), "{action}");
    }
    let wallet = &demo.snapshot()["wallet"];
    assert_eq!(
        wallet["public_key"],
        demo.snapshot()["keystone"]["public_key"]
    );
    assert_eq!(wallet["switched"], true);
    assert_eq!(wallet["balance"], "0.00 ZEC");
    // Two 10x2 JoinSplits, then one 2x2. Only the first of each transaction shows a value
    // balance, the fee.
    let blocks = &demo.snapshot()["chain"]["blocks"];
    let joinsplits: Vec<_> = (blocks.as_array().unwrap().iter())
        .filter_map(|block| block["on_chain"].as_array())
        .flatten()
        .filter_map(|fact| {
            let (size, rest) = fact[1].as_str()?.split_once(": nullifiers ")?;
            let (_, balance) = rest.split_once("balance ")?;
            Some((size, balance.split(',').next()?))
        })
        .collect();
    assert_eq!(
        joinsplits,
        [
            ("10x2", "0.0001 ZEC"),
            ("10x2", "0.00 ZEC"),
            ("2x2", "0.0001 ZEC")
        ]
    );
}

/// The app closes while the Keystone makes its proof, and again once the reply is scanned.
/// The proof from before the first restart still finishes the key switch.
#[test]
fn restarts_keep_a_key_switch_and_its_reply() {
    let circuits = hw_demo::circuits::circuits();
    let dir = std::env::temp_dir().join(format!("hw-demo-restarts-{}", std::process::id()));
    fs::create_dir_all(&dir).unwrap();
    let open = || Demo::open(Some(&dir), Signer::Qr).unwrap();
    let mut keystone = VirtualKeystone::from_seed("Keystone", &[8; 64]).unwrap();
    let mut answer = |shown: &Value| {
        keystone.send(request(shown)).unwrap();
        keystone.confirm(circuits).unwrap();
        frames(keystone.receive().unwrap())
    };
    let shown = |demo: &Demo| demo.snapshot()["keystone"]["frames"].clone();
    // The one waiting transaction, and how many notes it holds.
    let waiting = |demo: &Demo| {
        let wallet = &demo.snapshot()["wallet"];
        let waiting = wallet["waiting"].as_array().unwrap();
        assert_eq!(waiting.len(), 1);
        let notes = wallet["notes"].as_array().unwrap().iter();
        let reserved = notes.filter(|note| note["reserved"] == true).count();
        (waiting[0].clone(), reserved)
    };

    let mut demo = open();
    let reply = answer(&shown(&demo));
    run(&mut demo, &format!("qr:{reply}"));
    run(&mut demo, "phone_continue");
    run(&mut demo, "key_switch");
    let request = shown(&demo);
    let reply = answer(&request);
    drop(demo);

    let mut demo = open();
    assert!(demo.snapshot()["awaiting"].is_null());
    let (before, reserved) = waiting(&demo);
    assert_eq!(reserved, 20);
    let action = format!("continue:{}", before["id"].as_str().unwrap());
    run(&mut demo, &action);
    assert_eq!(shown(&demo), request);
    run(&mut demo, &format!("qr:{reply}"));
    assert_eq!(demo.snapshot()["awaiting"], "phone");
    drop(demo);

    let mut demo = open();
    let (after, reserved) = waiting(&demo);
    assert_eq!(after["id"], before["id"]);
    assert_eq!(reserved, 20);
    let log = run(&mut demo, &action);
    assert_eq!(outcomes(&log, "Node"), ["ok"]);
    let wallet = &demo.snapshot()["wallet"];
    assert_eq!(wallet["switched"], true);
    assert_eq!(wallet["old_notes"], 0);
    assert!(wallet["waiting"].as_array().unwrap().is_empty());

    fs::remove_dir_all(&dir).unwrap();
}
