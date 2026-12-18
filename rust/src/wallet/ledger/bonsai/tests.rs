use std::{cell::RefCell, collections::VecDeque};

use super::*;

/// `H` is BLAKE2s-256 over the public seed padded to 64 bytes, the address and
/// the children, cut to a node. The expected node is from Python's `hashlib`.
#[test]
fn tree_hash_is_bonsai_h() {
    let seed = (0..NODE as u8).collect::<Vec<_>>();
    assert_eq!(
        hex::encode(TreeHash::new(&seed).node(1, 0, &[0xab; 2 * NODE])),
        "adeed53af59de4dd73e6df8222cc48e30f1f850e"
    );
}

/// A key whose tree is made up, with the root hashed into its public key.
pub(crate) fn synthetic_key(seed: u8) -> LedgerBonsaiKey {
    let tree = (0..TREE)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect::<Vec<_>>();
    let mut public_key = [seed; PUBLIC_KEY];
    let unchecked = LedgerBonsaiKey {
        account: 0,
        index: u32::from(seed),
        public_key,
        tag: [seed; TAG],
        tree: tree.clone(),
    };
    public_key[NODE..].copy_from_slice(&unchecked.root());
    LedgerBonsaiKey::new(0, u32::from(seed), public_key, [seed; TAG], tree).unwrap()
}

/// Walks a path from `leaf` to the root the way the device checks it.
fn root_from_path(key: &LedgerBonsaiKey, leaf: u16, path: &[u8]) -> [u8; NODE] {
    let hash = TreeHash::new(&key.public_key[..NODE]);
    let leaf = usize::from(leaf);
    let mut node: [u8; NODE] = key.tree[leaf * NODE..(leaf + 1) * NODE].try_into().unwrap();
    for (height, sibling) in path.chunks(NODE).enumerate() {
        let children = if (leaf >> height) & 1 == 0 {
            [&node[..], sibling].concat()
        } else {
            [sibling, &node[..]].concat()
        };
        node = hash.node(height + 1, leaf >> (height + 1), &children);
    }
    node
}

#[test]
fn every_top_path_hashes_to_the_public_key() {
    let key = synthetic_key(3);
    for leaf in [0, 1, 2, 255, 256, 510, 511] {
        let path = key.top_path(leaf).unwrap();
        assert_eq!(path.len(), 16 * NODE);
        assert_eq!(root_from_path(&key, leaf, &path), key.public_key[NODE..]);
    }
    assert!(key.top_path(512).is_err());
}

#[test]
fn a_tree_that_misses_the_root_is_refused() {
    let key = synthetic_key(5);
    let mut tree = key.tree().to_vec();
    tree[100] ^= 1;
    assert!(LedgerBonsaiKey::new(0, 5, key.public_key, key.tag, tree).is_err());
    assert!(LedgerBonsaiKey::new(0, 5, key.public_key, key.tag, vec![0; TREE - 1]).is_err());
}

/// Answers each command from a queue, recording what the host sent.
struct ScriptedDevice {
    completed: usize,
    replies: RefCell<VecDeque<Result<Vec<u8>, String>>>,
    sent: RefCell<Vec<(u8, u8, u8, Vec<u8>)>>,
}

impl ScriptedDevice {
    fn new(replies: impl IntoIterator<Item = Result<Vec<u8>, String>>) -> Self {
        Self {
            completed: 0,
            replies: RefCell::new(replies.into_iter().collect()),
            sent: RefCell::default(),
        }
    }
}

impl Device for ScriptedDevice {
    fn signature_received(&mut self) -> Result<(), String> {
        self.completed += 1;
        Ok(())
    }

    fn exchange(&self, ins: u8, p1: u8, p2: u8, data: Vec<u8>) -> Result<Vec<u8>, String> {
        self.sent.borrow_mut().push((ins, p1, p2, data));
        self.replies
            .borrow_mut()
            .pop_front()
            .unwrap_or_else(|| Err("unexpected command".into()))
    }
}

fn setup_replies(key: &LedgerBonsaiKey) -> Vec<Result<Vec<u8>, String>> {
    let mut replies = vec![Ok(vec![])];
    let leaves = &key.tree()[..LIVE_LEAVES * NODE];
    replies.extend(leaves.chunks(12 * NODE).map(|page| Ok(page.to_vec())));
    let mut reply = key.public_key.to_vec();
    reply.extend_from_slice(&key.tree()[LIVE_LEAVES * NODE..]);
    reply.extend_from_slice(&key.tag);
    replies.push(Ok(reply));
    replies
}

#[test]
fn key_setup_streams_leaves_and_checks_the_tree() {
    let key = synthetic_key(7);
    let device = ScriptedDevice::new(setup_replies(&key));
    let set_up = set_up_key(&device, 0, 7).unwrap();
    assert_eq!(set_up, key);
    let sent = device.sent.borrow();
    assert_eq!(sent.len(), 1 + LEAF_REPLIES + 1);
    assert_eq!(
        sent[0],
        (INS_BONSAI_KEY_SETUP, 0, 0, vec![0, 0, 0, 0, 0, 0, 0, 7])
    );
    assert!(sent[1..=LEAF_REPLIES]
        .iter()
        .all(|command| command.0 == INS_BONSAI_TOP_LEAVES && command.3.is_empty()));
    assert_eq!(sent.last().unwrap().0, INS_BONSAI_KEY);

    let mut wrong_root = setup_replies(&key);
    let reply = wrong_root.last_mut().unwrap().as_mut().unwrap();
    reply[NODE] ^= 1;
    assert!(set_up_key(&ScriptedDevice::new(wrong_root), 0, 7).is_err());
}

#[test]
fn combined_account_export_checks_the_scope_and_streams_one_key() {
    let key = synthetic_key(0);
    let mut replies = setup_replies(&key);
    let mut header = [1u32.to_be_bytes(), [0; 4], [0; 4]].concat();
    header.extend([9; 16]);
    header.extend(300u16.to_be_bytes());
    header.extend([b'a'; 225]);
    replies[0] = Ok(header);
    replies.insert(1, Ok(vec![b'a'; 75]));
    let device = ScriptedDevice::new(replies.clone());
    let cancelled = ScriptedDevice::new(replies.clone());
    assert_eq!(
        read_account(&cancelled, 0, 1, || Err("cancelled".into())).unwrap_err(),
        "cancelled"
    );
    assert_eq!(cancelled.sent.borrow().len(), 1);
    let mut disconnected = replies.clone();
    disconnected[3] = Err("USB disconnected".into());
    let interrupted = ScriptedDevice::new(disconnected);
    assert_eq!(
        read_account(&interrupted, 0, 1, || Ok(())).unwrap_err(),
        "USB disconnected"
    );
    assert_eq!(interrupted.sent.borrow().len(), 4);
    let mut approvals = 0;
    let (ufvk, actual) = read_account(&device, 0, 1, || {
        approvals += 1;
        Ok(())
    })
    .unwrap();
    assert_eq!(approvals, 1);
    assert_eq!(ufvk, "a".repeat(300));
    assert_eq!(actual, key);
    let sent = device.sent.borrow();
    assert_eq!(sent.len(), 2 + LEAF_REPLIES + 1);
    assert!(sent
        .iter()
        .enumerate()
        .all(|(i, c)| c.0 == 0x50 && c.1 == if i == 0 { 0 } else { 0x80 } && c.2 == 2));
    for (page, command) in sent.iter().enumerate().skip(1) {
        assert_eq!(command.3[..16], [9; 16]);
        assert_eq!(command.3[16], page as u8);
    }
    for (page, offset) in [
        (0, 3),
        (0, 7),
        (0, 11),
        (0, 28),
        (2, 0),
        (LEAF_REPLIES + 2, NODE),
    ] {
        let mut bad = replies.clone();
        bad[page].as_mut().unwrap()[offset] ^= 1;
        assert!(read_account(&ScriptedDevice::new(bad), 0, 1, || Ok(())).is_err());
    }
    for cut in [1, 2, 3, replies.len() - 1] {
        assert!(
            read_account(&ScriptedDevice::new(replies[..cut].to_vec()), 0, 1, || Ok(
                ()
            ))
            .is_err()
        );
    }
    for status in [0x6b00, 0x6985] {
        let device = ScriptedDevice::new([Err(super::super::apdu::map_status_word(status))]);
        let err = read_account(&device, 0, 1, || panic!("no approval")).unwrap_err();
        assert_eq!(
            err == "ledger_combined_export_unsupported",
            status == 0x6b00
        );
        assert_eq!(device.sent.borrow().len(), 1);
    }
}

#[test]
fn whole_entries_share_packets_after_the_count() {
    let inputs = vec![vec![1u8; 162]; 3];
    let packets = pack_entries(&inputs).unwrap();
    assert_eq!(packets.len(), 3);
    assert_eq!(packets[0].len(), 163);
    assert_eq!(packets[0][0], 3);
    assert!(packets[1..].iter().all(|packet| packet.len() == 162));

    let outputs = vec![vec![2u8; 43], vec![3u8; 123], vec![4u8; 123]];
    let packets = pack_entries(&outputs).unwrap();
    assert_eq!(packets.iter().map(Vec::len).collect::<Vec<_>>(), [167, 123]);
}

#[test]
fn input_keys_come_only_from_single_key_scripts() {
    let key = [9u8; PUBLIC_KEY];
    let body = [&[0x28][..], &key, &[0xba]].concat();
    assert_eq!(input_public_key(&body).unwrap(), key);
    assert!(input_public_key(&body[..body.len() - 1]).is_err());
    assert!(input_public_key(&[&[0x29][..], &key, &[0xba]].concat()).is_err());
}

#[test]
fn signing_reads_the_signature_until_an_empty_part() {
    let key = synthetic_key(11);
    let signature = (0..SIGNATURE).map(|i| i as u8).collect::<Vec<_>>();
    let mut replies = vec![Ok(vec![0x01, 0x02]), Ok(vec![]), Ok(vec![])];
    replies.extend(signature.chunks(255).map(|part| Ok(part.to_vec())));
    replies.push(Ok(vec![]));
    let mut device = ScriptedDevice::new(replies);
    assert_eq!(sign_input(&mut device, &key, 4).unwrap(), signature);
    assert_eq!(device.completed, 1);
    let sent = device.sent.borrow();
    assert_eq!(sent[0], (INS_PCZT_SIGN_PQ, 0, 4, vec![]));
    assert_eq!(
        (sent[1].0, sent[1].1, sent[1].3.len()),
        (INS_PCZT_SIGN_PQ_PATH, 0x80, 255)
    );
    assert_eq!(
        (sent[2].0, sent[2].1, sent[2].3.len()),
        (INS_PCZT_SIGN_PQ_PATH, 0x00, 65)
    );
    let mut path = sent[1].3.clone();
    path.extend_from_slice(&sent[2].3);
    assert_eq!(root_from_path(&key, 0x0102, &path), key.public_key[NODE..]);

    let mut short = ScriptedDevice::new([
        Ok(vec![0, 0]),
        Ok(vec![]),
        Ok(vec![]),
        Ok(vec![1; 10]),
        Ok(vec![]),
    ]);
    assert!(sign_input(&mut short, &key, 0)
        .unwrap_err()
        .contains("7812"));
    assert_eq!(short.completed, 0);
}

#[test]
fn ble_refill_verifies_the_wallet_before_streaming_any_key() {
    use super::super::device_account::DeviceAccountKey;
    #[cfg(target_os = "macos")]
    use super::set_up_keys;
    #[cfg(not(target_os = "macos"))]
    use mobile::set_up_keys;
    use std::sync::Mutex;
    let key = synthetic_key(7);
    let identity = secp256k1::PublicKey::from_secret_key(
        &secp256k1::SecretKey::from_secret_bytes([5; 32]).unwrap(),
    );
    let account = DeviceAccountKey {
        account_index: 0,
        coin_type: 1,
        public_key: identity.serialize(),
    };
    let mut replies = VecDeque::from(setup_replies(&key));
    replies.push_front(Ok([
        vec![65],
        identity.serialize_uncompressed().to_vec(),
        vec![0; 33],
    ]
    .concat()));
    let queue = Mutex::new(replies);
    let keys = mobile::with_exchange(
        Box::new(move |_| {
            let mut reply = queue.lock().unwrap().pop_front().unwrap().unwrap();
            reply.extend([0x90, 0]);
            Box::pin(async move { reply })
        }),
        || set_up_keys(&account, "3.13.0", &[7]),
    )
    .unwrap();
    assert_eq!(keys, [key]);
    mobile::with_exchange(
        Box::new(|cmd| {
            assert_eq!(cmd.ins, 0x40);
            Box::pin(async { vec![0x90, 0] })
        }),
        || assert!(set_up_keys(&account, "3.13.0", &[7]).is_err()),
    );
}

#[test]
fn ble_combined_export_binds_the_viewing_key_and_first_tree_to_the_device() {
    use crate::wallet::{keys, network::WalletNetwork};
    use std::sync::Mutex;
    let network = WalletNetwork::Regtest;
    let vk =
        zcash_keys::keys::UnifiedSpendingKey::from_seed(&network, &[5; 64], zip32::AccountId::ZERO)
            .unwrap()
            .to_unified_full_viewing_key();
    let encoded = vk.encode(&WalletNetwork::Test).unwrap();
    let identity =
        secp256k1::PublicKey::from_slice(&keys::ledger_device_public_key(&vk).unwrap()).unwrap();
    let mut replies = VecDeque::new();
    replies.push_back(
        [
            vec![65],
            identity.serialize_uncompressed().to_vec(),
            vec![0; 33],
        ]
        .concat(),
    );
    let mut header = [1u32.to_be_bytes(), [0; 4], [0; 4]].concat();
    header.extend([9; 16]);
    header.extend((encoded.len() as u16).to_be_bytes());
    header.extend(&encoded.as_bytes()[..225]);
    replies.push_back(header);
    replies.extend(
        encoded.as_bytes()[225..]
            .chunks(255)
            .map(|chunk| chunk.to_vec()),
    );
    let key = synthetic_key(0);
    replies.extend(setup_replies(&key).into_iter().skip(1).map(Result::unwrap));
    let queue = Mutex::new(replies);
    let mut approvals = 0;
    let export = mobile::with_exchange(
        Box::new(move |_| {
            let mut reply = queue.lock().unwrap().pop_front().unwrap();
            reply.extend([0x90, 0]);
            Box::pin(async move { reply })
        }),
        || {
            #[cfg(target_os = "macos")]
            use super::export_account;
            #[cfg(not(target_os = "macos"))]
            use mobile::export_account;
            export_account(network, 0, 1, "3.13.0", || {
                approvals += 1;
                Ok(())
            })
        },
    )
    .unwrap();
    assert_eq!(approvals, 1);
    assert_eq!(export.ufvk, vk.encode(&network).unwrap());
    assert!(matches!(export.material, keys::PreparedReceiveKey::Ledger(actual) if actual == key));
}

#[cfg(target_os = "macos")]
#[test]
fn macos_ble_stays_scoped_across_runtime_and_blocking_signer() {
    assert!(!mobile::exchange_active());
    mobile::with_exchange(Box::new(|_| Box::pin(async { vec![] })), || {
        tokio::runtime::Runtime::new().unwrap().block_on(async {
            tokio::task::yield_now().await;
            assert!(!tokio::spawn(async { mobile::exchange_active() })
                .await
                .unwrap());
            tokio::task::block_in_place(|| assert!(mobile::exchange_active()));
        });
    });
    assert!(!mobile::exchange_active());
}
