use super::*;
use crate::api::{vault::*, vault_batch::*};
use crate::wallet::network::{self, WalletNetwork};
use serde::Deserialize;
use serde_json::json;
use std::{
    io::{BufRead, BufReader, Read, Write},
    process::{Child, Command, Stdio},
    sync::mpsc::{self, Receiver, SyncSender},
    thread,
    time::{Duration, Instant},
};
const ORIGINAL: &[u8] = include_bytes!("../../../../fixtures/independent/original.pczt");
const PAY: &[u8] = include_bytes!("../../../../fixtures/independent/request.pb");

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    v: u8,
    seq: u32,
    event: String,
    frame: Option<Vec<u8>>,
    stage: Option<String>,
    code: Option<String>,
    #[serde(skip)]
    sim: Option<simulator::Event>,
}
mod optical;
pub(super) mod simulator;
struct Peer {
    version: u8,
    commitment: Option<String>,
    feed_review: Option<Zeroizing<String>>,
    optical: Option<optical::Optical>,
    child: Child,
    tx: Option<SyncSender<Zeroizing<Vec<u8>>>>,
    rx: Receiver<Reply>,
    seq: u32,
    deadline: Instant,
    io: Option<thread::JoinHandle<bool>>,
    err: Option<thread::JoinHandle<bool>>,
}
impl Drop for Peer {
    fn drop(&mut self) {
        self.tx.take();
        if self.child.try_wait().ok().flatten().is_none() {
            let _ = self.child.kill();
        }
        let _ = self.child.wait();
    }
}
impl Peer {
    fn new(case: &str) -> Self {
        if std::env::var_os("VIZOR_VAULT_SIM").is_some() {
            if let Some((_, chain)) = case.split_once('@') {
                return Self::on_network(
                    "base",
                    true,
                    match chain {
                        "main" => "mainnet",
                        "test" => "testnet",
                        _ => panic!("unknown network"),
                    },
                );
            }
            return match case {
                "pay-one" | "tex-review" | "ordinary-review" => Self::spawn_sim("base", false),
                _ => Self::account_case(case),
            };
        }
        // Explicit historical v1 lane only.
        let exe = std::env::var_os("VIZOR_VAULT_QR_PEER")
            .expect("VIZOR_VAULT_QR_PEER: run scripts/vault-e2e/run.sh");
        let mut p = Self::spawn(Command::new(exe), 1);
        p.expect(json!({"op":"open","case":case}), "ready");
        p
    }
    fn spawn(mut command: Command, version: u8) -> Self {
        let mut child = command
            .env_clear()
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        let mut input = child.stdin.take().unwrap();
        let mut output = BufReader::new(child.stdout.take().unwrap());
        let stderr = child.stderr.take().unwrap();
        let err = thread::spawn(move || {
            std::io::copy(&mut stderr.take(8192), &mut std::io::sink()).ok() == Some(0)
        });
        let (tx, requests) = mpsc::sync_channel::<Zeroizing<Vec<u8>>>(1);
        let (responses, rx) = mpsc::sync_channel(1);
        let io = thread::spawn(move || {
            for line in requests {
                if input.write_all(&line).is_err() {
                    return false;
                }
                let limit = if version == 2 {
                    simulator::REVIEW_LINE
                } else {
                    8192
                };
                let mut buf = Zeroizing::new(Vec::with_capacity(8192));
                if output
                    .by_ref()
                    .take(limit as u64)
                    .read_until(b'\n', &mut buf)
                    .is_err()
                    || buf.last() != Some(&b'\n')
                {
                    return false;
                }
                let reply = if version == 2 {
                    simulator::decode(&buf)
                } else {
                    serde_json::from_slice(&buf).ok()
                };
                let Some(reply) = reply else {
                    return false;
                };
                if responses.send(reply).is_err() {
                    return false;
                }
            }
            drop(input);
            output.fill_buf().is_ok_and(|b| b.is_empty())
        });
        Self {
            version,
            commitment: None,
            feed_review: None,
            optical: optical::Optical::new(),
            child,
            tx: Some(tx),
            rx,
            seq: 0,
            deadline: Instant::now() + Duration::from_secs(600),
            io: Some(io),
            err: Some(err),
        }
    }
    fn send(&mut self, mut obj: serde_json::Value) -> Reply {
        self.seq += 1;
        assert!(self.seq <= 1024);
        let op = obj["op"].as_str().unwrap().to_owned();
        let secs = match op.as_str() {
            "open" => 10,
            "approve" | "feed" | "export" | "account_qr" => 150,
            _ => 5,
        };
        if op == "feed" {
            if let Some(optical) = self.optical.as_mut() {
                let frame: Vec<u8> =
                    serde_json::from_value(obj["frame"].take()).expect("binary feed");
                obj["frame"] = json!(optical.pass(&frame, true));
            }
        }
        obj["seq"] = json!(self.seq);
        obj["v"] = json!(self.version);
        let mut line = Zeroizing::new(serde_json::to_vec(&obj).unwrap());
        line.push(b'\n');
        assert!(line.len() <= 8192);
        assert!(self.tx.as_ref().unwrap().try_send(line).is_ok());
        let r = self
            .rx
            .recv_timeout(
                self.deadline
                    .saturating_duration_since(Instant::now())
                    .min(Duration::from_secs(secs)),
            )
            .expect("peer timeout or EOF");
        assert!(r.seq == self.seq && r.v == self.version);
        if op == "feed" {
            if let Some(simulator::Event::Reviewed { raw, .. }) = &r.sim {
                self.feed_review = Some(Zeroizing::new(raw.clone()));
            }
        }
        assert!((r.event == "frame") == r.frame.is_some());
        assert!(
            (r.event == "error" || (self.version == 2 && r.event == "refused"))
                == r.stage.is_some()
                && r.stage.is_some() == r.code.is_some()
        );
        r
    }
    fn expect(&mut self, obj: serde_json::Value, event: &str) {
        let r = self.send(obj);
        assert!(r.event == event, "unexpected peer event at {}", self.seq);
    }
    fn frame(&mut self, family: vizor_vault_protocol::MessageKind) -> Vec<u8> {
        let r = self.send(if self.version == 2 {
            json!({"op":"next","render":if self.optical.is_some() {"both"}else{"bytes"}})
        } else {
            json!({"op":"next"})
        });
        assert!(r.event == "frame");
        let f = r.frame.unwrap();
        assert!(
            f.len() <= vizor_vault_protocol::MAX_QR_FRAME_BYTES
                && vizor_vault_protocol::frame_kind(&f) == family
        );
        if self.version == 2 {
            if let Some(o) = self.optical.as_mut() {
                let Some(simulator::Event::Frame(Some(png))) = r.sim else {
                    panic!("missing mobile PNG")
                };
                o.native(&f, &png);
            }
        }
        match self.optical.as_mut() {
            Some(o) => o.pass(&f, false),
            None => f,
        }
    }
    fn finish(mut self, status: i32) {
        self.tx.take();
        let until = Instant::now() + Duration::from_secs(5);
        loop {
            if let Some(s) = self.child.try_wait().unwrap() {
                assert_eq!(s.code(), Some(status));
                break;
            }
            assert!(Instant::now() < until, "peer exit timeout");
            thread::sleep(Duration::from_millis(5))
        }
        assert!(self.io.take().unwrap().join().unwrap());
        assert!(self.err.take().unwrap().join().unwrap());
        if let Some(o) = self.optical.as_mut() {
            o.report()
        }
    }
    fn close(mut self) {
        self.expect(json!({"op":"close"}), "closed");
        self.finish(0)
    }
    fn scan(&mut self) -> Vec<u8> {
        self.scan_on("test")
    }
    /// Scans the peer's account QR with Wallet's own scanner for `network`.
    fn scan_on(&mut self, network: &str) -> Vec<u8> {
        self.scan_at_density(network, 0)
    }
    fn scan_at_density(&mut self, network: &str, density: usize) -> Vec<u8> {
        self.expect(
            if self.version == 2 {
                json!({"op":"account_qr","density":density})
            } else {
                json!({"op":"export"})
            },
            "account_ready",
        );
        let owner = open_vault_account_scan(network.into()).unwrap();
        struct Scan(String);
        impl Drop for Scan {
            fn drop(&mut self) {
                let _ = close_vault_account_scan(self.0.clone());
            }
        }
        let _guard = Scan(owner.clone());
        for _ in 0..64 {
            let r = receive_vault_account_frame(
                owner.clone(),
                self.frame(vizor_vault_protocol::MessageKind::Account),
            )
            .unwrap();
            if let Some(a) = r.account {
                assert!(r.status == "complete" && a.account_index == 0);
                assert!(!close_vault_account_scan(owner.clone()).unwrap());
                if let Some(expected) = &self.commitment {
                    let actual = AccountExport::decode(&a.canonical_bytes).unwrap();
                    assert!(&hex::encode(actual.commitment()) == expected);
                    self.expect(json!({"op":"done"}), "ready");
                } else {
                    self.expect(json!({"op":"end_export"}), "ready");
                }
                return a.canonical_bytes;
            }
            assert!(matches!(r.status.as_str(), "pending" | "duplicate"));
        }
        panic!("account frame cap")
    }
}
fn account(case: &str) -> Vec<u8> {
    let mut p = Peer::new(case);
    let a = p.scan();
    p.close();
    a
}
fn setup() {
    network::configure_testnet_bonsai(4_708_038).unwrap();
}
#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn external_accounts() {
    accounts(account)
}
fn accounts(account: impl Fn(&str) -> Vec<u8>) {
    setup();
    let _scope = network::enter_pq_network(WalletNetwork::Test);
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("synthetic.db").to_str().unwrap().to_owned();
    let import = |a: &Vec<u8>, name: &str| {
        import_vault_account(
            path.clone(),
            "test".into(),
            name.into(),
            a.clone(),
            4_708_138,
        )
        .unwrap()
        .account_uuid
    };
    let find = |a: Vec<u8>| {
        find_existing_vault_account(path.clone(), "test".into(), a)
            .unwrap()
            .map(|m| m.account_uuid)
            .unwrap()
    };
    let base = account("acct-base");
    let id = import(&base, "Base");
    assert!(find(account("acct-base")) == id);
    let a = account("acct-a");
    let aid = import(&a, "A");
    let b = account("acct-b");
    let bid = import(&b, "B");
    assert!(aid != bid && aid != id && bid != id);
    assert!(find(account("acct-a-return")) == aid);
    assert!(validate_vault_account_export(base.clone(), "main".into()).is_err());
    let wrong = account("acct-wrong");
    assert!(find(wrong.clone()) == bid);
    let add = |uuid: String, bytes: Vec<u8>| {
        add_vault_account_quantum_safe_keys(uuid, path.clone(), "test".into(), bytes)
    };
    assert!(add(aid.clone(), wrong.clone()).is_err());
    assert!(find(a) == aid);
    assert!(add(bid.clone(), wrong).unwrap() == bid);
    let keys = account("acct-keys");
    let state =
        || vault_account_quantum_safe_keys(path.clone(), "test".into(), keys.clone()).unwrap();
    assert!(state() == "add");
    assert!(add(id.clone(), keys.clone()).unwrap() == id);
    assert!(state() == "same");
    assert!(find(keys) == id);
    tmp.close().unwrap();
}
enum End {
    Approve,
    CancelScan,
    CancelReview,
    Stale,
}
fn round(case: &str, end: End) {
    if let Some(peer) = fixed_round(Peer::new(case), end) {
        peer.close()
    }
}
fn fixed_round(mut peer: Peer, end: End) -> Option<Peer> {
    let qr = peer.scan();
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join("synthetic.db").to_str().unwrap().to_owned();
    let uuid = import_vault_account(
        path.clone(),
        "test".into(),
        "Base".into(),
        qr.clone(),
        4_708_138,
    )
    .unwrap()
    .account_uuid;
    assert!(
        find_existing_vault_account(path.clone(), "test".into(), qr.clone())
            .unwrap()
            .map(|m| m.account_uuid)
            .as_ref()
            == Some(&uuid)
    );
    let snapshot = || {
        crate::wallet::keys::get_verified_vault_signing_account(&path, WalletNetwork::Test, &uuid)
            .unwrap()
            .unwrap()
    };
    let source = snapshot().export;
    assert!(source == AccountExport::decode(&qr).unwrap());
    let profile = VaultRequestQrProfile::Mobile;
    let originals = [ORIGINAL];
    let mut plan = OrdinaryRoundPlan::new(&source, &originals, profile).unwrap();
    let generated = SigningRoundRequest::decode(plan.request_bytes().unwrap()).unwrap();
    let fixed = SigningRoundRequest::decode(PAY).unwrap();
    assert_eq!(generated.children().len(), 1);
    let child = SigningRequest::new(
        fixed.children()[0].request().request_id,
        generated.network(),
        generated.account_commitment(),
        generated.children()[0].request().pczt().to_vec(),
    )
    .unwrap();
    let rebuilt = SigningRoundRequest::new(
        fixed.operation_id(),
        generated.network(),
        generated.account_commitment(),
        vec![SigningRoundRequestChild::new(0, child)],
    )
    .unwrap();
    let body = rebuilt.encode_sensitive().unwrap();
    assert!(body.as_slice() == PAY);
    plan.requests[0].bytes = body;
    // Only the historical v1 peer pins the pre-redaction transport vector.
    // Exercise that peer separately from Wallet's current original binding.
    let request = if peer.version == 1 {
        include_bytes!("../../../../fixtures/independent/legacy-request.pb").as_slice()
    } else {
        plan.request_bytes().unwrap()
    };
    let t = vault_round_transport(request.to_vec(), profile).unwrap();
    struct Guard(VaultRoundTransport);
    impl Drop for Guard {
        fn drop(&mut self) {
            let _ = self.0.cancel();
        }
    }
    let guard = Guard(t);
    let t = &guard.0;
    let cancel = |mut p: Peer| {
        p.expect(json!({"op":"cancel"}), "cancelled");
        p.finish(0);
        t.cancel().unwrap();
        assert!(t.next_request_frame().is_err())
    };
    let before_feed = peer.seq;
    for i in 0..256 {
        let frame = t.next_request_frame().unwrap();
        let r = peer.send(json!({"op":"feed","frame":frame}));
        if matches!(end, End::CancelScan) {
            assert!(r.event == "progress");
            cancel(peer);
            return None;
        }
        if r.event == "reviewed" {
            break;
        }
        assert!(
            r.event == "progress" && i < 255,
            "review failed at frame {}",
            i + 1
        );
    }
    let n = peer.seq;
    if matches!(end, End::CancelReview) {
        cancel(peer);
        return None;
    }
    if matches!(end, End::Stale) && peer.version == 2 {
        let r = peer.send(json!({"op":"approve","binding":"00".repeat(32)}));
        assert!(
            matches!(r.sim,Some(simulator::Event::Refused(status)) if status=="BindingMismatch")
        );
        peer.finish(10);
        return None;
    }
    if matches!(end, End::Stale) {
        let r = peer.send(json!({"op":"approve","review_seq":n-1}));
        assert!(
            r.event == "error"
                && r.stage.as_deref() == Some("control")
                && r.code.as_deref() == Some("bad_state")
        );
        peer.finish(20);
        return None;
    }
    if peer.version == 2 {
        let review = peer.review(plan.request_bytes().unwrap());
        review.fixed();
        peer.approve(&review.binding);
    } else {
        peer.expect(json!({"op":"approve","review_seq":n}), "response_ready");
    }
    for i in 1..=64 {
        let f = peer.frame(vizor_vault_protocol::MessageKind::RoundResponse);
        let r = t.receive_response_frame(f).unwrap();
        assert!(!r.native_receipt);
        if let Some(bytes) = r.response {
            let bytes = Zeroizing::new(bytes);
            assert!(snapshot().export == source);
            if peer.version == 1 {
                use vizor_vault_core::signing_round_verification::{
                    prepare_request, SigningRoundLimits,
                };
                let legacy = SigningRoundRequest::decode(request).unwrap();
                prepare_request(
                    &source.signing_account_context().unwrap(),
                    crate::wallet::vault::signing::policy::round(&legacy).unwrap(),
                    legacy,
                    SigningRoundLimits::for_signing_request().unwrap(),
                )
                .unwrap()
                .verify_response(&bytes)
                .unwrap();
            } else {
                let staged = plan.stage_response(&source, &originals, &bytes).unwrap();
                plan.publish(staged).unwrap();
                assert!(plan.is_accepted());
                let (verified, keys) = plan
                    .revalidate_accepted_with_sapling_keys(&source, &originals)
                    .unwrap();
                assert!(verified.len() == 1 && keys.is_empty());
            }
            peer.expect(json!({"op":"done"}), "ready");
            t.cancel().unwrap();
            assert!(t.next_request_frame().is_err());
            tmp.close().unwrap();
            println!(
                "verified request_frames={} response_frames={}",
                n - before_feed,
                i
            );
            return Some(peer);
        }
    }
    panic!("response cap")
}
#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn external_pay() {
    round("pay-one", End::Approve)
}
#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn external_cancel_scan() {
    round("pay-one", End::CancelScan)
}
#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn external_cancel_review() {
    round("pay-one", End::CancelReview)
}
#[test]
#[ignore = "external Vault peer: scripts/vault-e2e/run.sh"]
fn external_stale() {
    round("pay-one", End::Stale)
}

mod dynamic;
mod nu9;
mod parity;
mod verify;
