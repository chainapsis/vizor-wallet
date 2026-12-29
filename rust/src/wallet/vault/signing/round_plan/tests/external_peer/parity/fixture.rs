//! A single synthetic Testnet wallet for the Flutter E2E host. Dart imports
//! the account, makes the proposal and owns the actual payment. This process
//! provides mined notes, an independent request check and a capturing LWD.
//! The two private pipes are never forwarded to a log.
use super::*;
use serde::de::DeserializeOwned;
use vizor_vault_protocol::signing_round::{
    SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus,
};
use zcash_primitives::transaction::{Transaction, TxVersion};

fn read<T: DeserializeOwned>() -> T {
    let mut packet = Zeroizing::new(Vec::new());
    std::io::stdin()
        .lock()
        .take(2 * 1024 * 1024)
        .read_until(b'\n', &mut packet)
        .unwrap();
    assert!(packet.last() == Some(&b'\n'));
    serde_json::from_slice(&packet).expect("fixture packet")
}

fn reply(body: serde_json::Value) {
    // libtest may have written a partial test name, even with --nocapture.
    println!("\nVAULT_FIXTURE {body}");
    std::io::stdout().flush().unwrap();
}

// Deliberately include another receiver. A canonicalized Orchard-only
// destination would spend correctly but lose what the user entered.
fn entered_address() -> String {
    use zcash_address::unified::{Address, Container, Encoding, Receiver, Revision, Uitem};
    let (_, _, address) = Address::decode(&TEST.external_ua()).unwrap();
    let mut items = address.items_as_parsed().to_vec();
    items.push(Uitem::Data(Receiver::P2pkh([7; 20])));
    Address::try_from_items(Revision::R2, items)
        .unwrap()
        .encode(&TEST.n.network_type())
}

fn check_request(w: &Wallet, tex: bool) {
    let mut rx = SigningRoundRequestReassembler::new();
    let frames: Vec<Vec<u8>> = read();
    let mut request = None;
    for frame in frames {
        assert!(request.is_none());
        if let SigningRoundRequestReceiveStatus::Complete(decoded) =
            rx.receive(&frame, Duration::ZERO).unwrap()
        {
            request = Some(decoded);
        }
    }
    let request = request.expect("incomplete Flutter request");
    let source = AccountExport::decode(&w.qr).unwrap();
    assert!(request.account_commitment().as_bytes() == source.commitment());
    assert_eq!(request.children().len(), if tex { 2 } else { 1 });
    let keys = zcash_keys::keys::UnifiedFullViewingKey::decode(&w.chain.n, source.ufvk()).unwrap();
    let fvk = keys.orchard().unwrap().to_bytes();
    let body = request.encode_sensitive().unwrap();
    assert!(
        !body.windows(fvk.len()).any(|b| b == fvk),
        "account FVK in signing QR"
    );
    assert!(!body
        .windows(source.ufvk().len())
        .any(|b| b == source.ufvk().as_bytes()));
    reply(json!({"digest":hex::encode(request.round_digest().as_bytes())}));
}

pub(crate) async fn serve() {
    let case = std::env::var("VIZOR_VAULT_CASE").unwrap();
    assert!(matches!(
        case.as_str(),
        "vault.connect"
            | "vault.orchard"
            | "vault.ironwood"
            | "vault.bonsai"
            | "vault.tex"
            | "vault.gift-card"
            | "vault.recovery"
    ));
    let tex = case == "vault.tex";
    let pq = tex || case == "vault.bonsai";
    let orchard = case == "vault.orchard";
    let _scope = TEST.enter();
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").to_str().unwrap().to_owned();
    let birthday = if pq {
        TEST.pq_birthday
    } else {
        ordinary_birthday(TEST)
    };
    reply(json!({"path":path,"birthday":birthday}));
    let qr: Vec<u8> = read();
    let uuid = find_existing_vault_account(path.clone(), TEST.name.into(), qr.clone())
        .unwrap()
        .expect("Flutter import");
    let wallet = Wallet {
        _dir: dir,
        path,
        uuid,
        chain: TEST,
        qr,
    };
    if case == "vault.connect" {
        use zcash_keys::{address::Address, keys::UnifiedFullViewingKey};
        let source = AccountExport::decode(&wallet.qr).unwrap();
        let keys = UnifiedFullViewingKey::decode(&TEST.n, source.ufvk()).unwrap();
        reply(json!({"imported":true}));
        // Mobile uses a random diversifier for each address disclosure.
        // Both receivers must belong to this exact imported account.
        let addresses: [String; 2] = read();
        for address in addresses {
            let Some(Address::Unified(ua)) = Address::decode(&TEST.n, &address) else {
                panic!("expected Testnet unified address");
            };
            assert_eq!(
                keys.orchard()
                    .unwrap()
                    .scope_for_address(ua.orchard().unwrap()),
                Some(orchard::keys::Scope::External)
            );
        }
        reply(json!({"verified":true}));
        return;
    }
    let server = if pq {
        qs_coin(&wallet);
        CapturingLwd::start_for_bonsai_on(TEST.n, TEST.pq_tip.into(), target_hash(&wallet)).await
    } else {
        let pool = if orchard {
            Pool::Orchard
        } else {
            Pool::Ironwood
        };
        let tip = fund_notes(&wallet, pool, &[1_000_000], TEST.ordinary);
        CapturingLwd::start_for_broadcast_on(TEST.n, tip.into()).await
    };
    let recipient = if tex {
        TEST.tex([7; 20])
    } else if pq {
        entered_address()
    } else {
        TEST.external_ua()
    };
    reply(json!({"url":server.url,"recipient":recipient}));
    check_request(&wallet, tex);
    let txids: Vec<String> = read();
    assert_eq!(txids.len(), if tex { 2 } else { 1 });
    assert_eq!(server.count("/SendTransaction"), txids.len());
    let sent = server.sent_transactions();
    verify::all_sent(&sent, &txids, None);
    let parse =
        |bytes: &[u8]| Transaction::read(bytes, zcash_protocol::consensus::BranchId::Nu8).unwrap();
    let parent = parse(&sent[0]);
    if pq {
        assert_eq!(parent.version(), TxVersion::V7);
    } else if orchard {
        assert!(parent.orchard_bundle().is_some());
    } else {
        assert!(parent.ironwood_bundle().is_some());
    }
    if tex {
        let child = parse(&sent[1]);
        assert_eq!(child.version(), TxVersion::V5);
        assert_eq!(parent.transparent_bundle().unwrap().vout.len(), 1);
        assert_eq!(parent.expiry_height(), child.expiry_height());
        let bundle = child.transparent_bundle().unwrap();
        let [input] = bundle.vin.as_slice() else {
            panic!("one linked input")
        };
        assert!(input.prevout().hash() == parent.txid().as_ref());
        assert_eq!(input.prevout().n(), 0);
        let [out] = bundle.vout.as_slice() else {
            panic!("one TEX recipient")
        };
        assert_eq!(out.value().into_u64(), AMOUNT);
        assert_eq!(
            out.recipient_address(),
            Some(transparent::address::TransparentAddress::PublicKeyHash(
                [7; 20]
            ))
        );
    }
    reply(json!({"verified":true}));
}
