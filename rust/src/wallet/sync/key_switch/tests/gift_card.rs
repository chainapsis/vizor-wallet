//! Gift Cards on a chain past NU9.

use std::{
    collections::HashMap,
    sync::{atomic::AtomicBool, Arc},
};

use zcash_client_backend::decrypt_transaction;

use super::*;
use crate::wallet::{
    sync::send::{estimate_send_max_for_purpose, propose_send_for_purpose, SendPurpose},
    sync_engine::{
        gift_card_claim::{self, Snapshot},
        open_lwd_transport,
    },
};

/// The fee to redeem a card at an old address, that of the smallest key switch.
const SWITCH_FEE: u64 = 120_000;

/// The temporary wallet of someone who opened the link of the card with a seed.
struct Claimer {
    _dir: tempfile::TempDir,
    path: String,
    seed: u8,
    account: String,
}

impl Claimer {
    /// Opens the card of `seed`, which was made at `birthday`.
    fn open(seed: u8, birthday: u64) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("card.db").display().to_string();
        let secret = SecretVec::new(vec![seed; 64]);
        let (account, _) =
            keys::init_db_and_create_account(&path, NETWORK, &secret, Some(birthday), "Card")
                .unwrap();
        Self {
            _dir: dir,
            path,
            seed,
            account,
        }
    }

    /// Checks the card on the server's chain.
    async fn check(&self, server: &CapturingLwd) -> Result<Snapshot, String> {
        let cancel = Arc::new(AtomicBool::new(false));
        gift_card_claim::run(
            &self.path,
            &server.url,
            &[],
            NETWORK,
            cancel,
            true,
            |_, _, _, _| {},
        )
        .await
    }

    /// Whether the app still finds that this wallet belongs to the card.
    fn is_the_cards(&self) -> bool {
        let address = keys::get_address_from_db(&self.path, NETWORK, Some(&self.account));
        let seed = SecretVec::new(vec![self.seed; 64]);
        keys::validate_gift_address(NETWORK, &seed, &address.unwrap()).is_ok()
    }

    /// The most that this can pay to [`someone`], and its fee.
    fn largest(&self) -> Result<(u64, u64), WalletFailure> {
        let purpose = SendPurpose::PaymentLinkClaim;
        let to = someone();
        estimate_send_max_for_purpose(&self.path, NETWORK, &self.account, &to, None, purpose)
            .map(|max| (max.amount_zatoshi, max.fee_zatoshi))
    }

    /// Reserves a claim of `amount` for [`someone`].
    fn propose(&self, amount: u64) -> Result<ProposalResult, String> {
        propose_send_for_purpose(
            &self.path,
            NETWORK,
            &self.account,
            FLOW,
            &someone(),
            amount,
            None,
            SendPurpose::PaymentLinkClaim,
        )
    }

    /// Signs and sends the claim `id`.
    async fn send(
        &self,
        server: &CapturingLwd,
        id: u64,
    ) -> Result<ExecuteProposalResult, WalletFailure> {
        let seed = self.seed;
        let load = move |_, _| Ok(SecretVec::new(vec![seed; 64]));
        execute_proposal_with_seed_loader(&self.path, &server.url, id, FLOW, load, None, None).await
    }
}

/// What the keys of the wallet with this `seed` can read in `tx` as its sender.
fn read_as_sender(seed: u8, tx: &Transaction) -> Vec<u64> {
    let old = usk(seed).to_unified_full_viewing_key();
    let old = old.orchard().unwrap().clone();
    let new = spending_keys(seed).payment_viewing_key().unwrap();
    let scopes = [Scope::External, Scope::Internal];
    let ovks = [old, new].map(|key| scopes.map(|scope| key.to_ovk(scope)));
    let outputs = || tx.ironwood_joinsplits().unwrap().outputs();
    let read = |ovk| outputs().filter_map(move |item| item.output.recover(ovk, item.rho));
    (ovks.iter().flatten().flat_map(read))
        .map(|(note, _, _)| note.value().inner())
        .collect()
}

/// What the wallet with this `seed` receives in `tx`.
fn received(seed: u8, tx: &Transaction) -> Vec<u64> {
    let ufvk = usk(seed).to_unified_full_viewing_key();
    let accounts = HashMap::from([((), ufvk)]);
    let read = decrypt_transaction(&NETWORK, None, None, tx, &accounts);
    let outputs = read.ironwood_outputs().iter();
    outputs.map(|o| o.note().0.value().inner()).collect()
}

/// Opens the card of `seed` from `birthday`, redeems all of its `value` and mines that. Nothing is
/// left on the card and its link doesn't tell who has the funds.
async fn redeem(f: &mut Fixture, (seed, birthday): (u8, u64), value: u64, fee: u64) {
    let card = Claimer::open(seed, birthday);
    let state = card.check(&f.server).await.unwrap();
    assert_eq!((state.unspent, state.complete), (value, true));
    assert_eq!(card.largest().unwrap(), (value - fee, fee));
    let claim = card.propose(value - fee).unwrap();
    assert_eq!(claim.fee_zatoshi, fee);
    let sent = card.send(&f.server, claim.proposal_id).await.unwrap();
    assert_ne!(sent.status, "expired");
    let tx = f.sent();
    assert_eq!(read_as_sender(seed, &tx), Vec::<u64>::new());
    let [paid] = received(9, &tx)[..] else {
        panic!("one payment");
    };
    assert_eq!(paid, value - fee);
    f.mine(Some(&tx), 3);
    let state = card.check(&f.server).await.unwrap();
    assert_eq!((state.unspent, state.total), (0, value));
    assert!(card.is_the_cards());
}

/// The card's funds arrived before NU9, and the card is redeemed after it.
#[test]
fn a_card_from_before_nu9_is_redeemed_after_it() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        // More than the claim wallet scans to find the funds.
        f.mine(None, 120);
        redeem(&mut f, (7, 6), 1_000_000, SWITCH_FEE).await;
    });
}

/// Both of these have the card's link and check it before either redeems it.
#[test]
fn only_the_first_of_two_people_redeems_a_card() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        f.mine(None, 120);
        let [first, second, late] = [(); 3].map(|_| Claimer::open(7, 6));
        for card in [&first, &second, &late] {
            assert_eq!(card.check(&f.server).await.unwrap().unspent, 1_000_000);
        }
        let ids = [&first, &second, &late].map(|c| c.propose(880_000).unwrap().proposal_id);
        first.send(&f.server, ids[0]).await.unwrap();
        let tx = f.sent();
        // The second doesn't know of the first, so only one of these can be mined.
        second.send(&f.server, ids[1]).await.unwrap();
        assert_ne!(f.sent().txid(), tx.txid());
        f.mine(Some(&tx), 3);
        let sent = f.server.sent_transactions().len();
        // The last one finds out before sending anything.
        let error = late.send(&f.server, ids[2]).await.err().unwrap();
        assert_eq!(error.message, "Transaction inputs changed. Review again");
        assert_eq!(f.server.sent_transactions().len(), sent);
        for card in [&second, &late] {
            assert_eq!(card.check(&f.server).await.unwrap().unspent, 0);
            assert!(card.largest().is_err());
        }
    });
}

/// The first server loses the claim, so the next check sends it again.
#[test]
fn a_lost_claim_is_sent_again() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        f.mine(None, 120);
        let card = Claimer::open(7, 6);
        card.check(&f.server).await.unwrap();
        let claim = card.propose(880_000).unwrap();
        let sent = card.send(&f.server, claim.proposal_id).await.unwrap();
        assert_eq!(sent.status, "pending_broadcast");
        f.mine(None, 1);
        card.check(&f.server).await.unwrap();
        let [first, again] = &f.server.sent_transactions()[..] else {
            panic!("sent twice");
        };
        assert_eq!(first, again);
    });
}

/// The newest block is replaced after a claim scanned it, but before it could sign.
#[test]
fn a_claim_survives_a_replaced_block() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        f.mine(None, 120);
        let card = Claimer::open(7, 6);
        card.check(&f.server).await.unwrap();
        let claim = card.propose(880_000).unwrap();
        let mut db = open_wallet_db(&card.path, NETWORK).unwrap();
        let server = open_lwd_transport(&f.server.url).await.unwrap();
        let scan = gift_card_claim::scan_to_tip(&mut db, &card.path, NETWORK, &server);
        scan.await.unwrap();
        let mut blocks = f.blocks();
        blocks.last_mut().unwrap().hash[0] ^= 1;
        f.server.set_blocks(blocks);
        card.send(&f.server, claim.proposal_id).await.unwrap();
        assert_eq!(received(9, &f.sent()), [880_000]);
    });
}

/// The block that replaces the last one of a check has someone else's claim, and another follows.
#[test]
fn a_claim_finds_a_spend_in_a_replaced_block() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        f.mine(None, 120);
        let [first, late] = [(); 2].map(|_| Claimer::open(7, 6));
        first.check(&f.server).await.unwrap();
        let claim = first.propose(880_000).unwrap();
        first.send(&f.server, claim.proposal_id).await.unwrap();
        f.mine(Some(&f.sent()), 0);
        let mut blocks = f.blocks();
        let replaced = blocks.last_mut().unwrap();
        replaced.vtx.clear();
        replaced.hash[0] ^= 1;
        f.server.set_blocks(blocks);
        assert_eq!(late.check(&f.server).await.unwrap().unspent, 1_000_000);
        let claim = late.propose(880_000).unwrap();
        f.mine(None, 1);
        let error = late.send(&f.server, claim.proposal_id).await.err().unwrap();
        assert_eq!(error.message, "Transaction inputs changed. Review again");
        assert_eq!(f.server.sent_transactions().len(), 1);
    });
}

/// A claim stops because someone else's was mined, but then a block without that one replaces it.
#[test]
fn a_claim_survives_the_loss_of_another() {
    run(async {
        for new_keys in [false, true] {
            let mut f = switched(Signer::Software, 0).await;
            let birthday = make(&mut f, &card_address(11, new_keys), 500_000, 64_000).await;
            let fee = if new_keys { CARD_CLAIM_FEE } else { SWITCH_FEE };
            let [first, late] = [(); 2].map(|_| Claimer::open(11, birthday));
            for card in [&first, &late] {
                card.check(&f.server).await.unwrap();
            }
            let ids = [&first, &late].map(|c| c.propose(500_000 - fee).unwrap().proposal_id);
            first.send(&f.server, ids[0]).await.unwrap();
            f.mine(Some(&f.sent()), 0);
            let error = late.send(&f.server, ids[1]).await.err().unwrap();
            assert_eq!(error.message, "Transaction inputs changed. Review again");
            let mut blocks = f.blocks();
            let notes_before = blocks[blocks.len() - 2].chain_metadata.clone();
            let replaced = blocks.last_mut().unwrap();
            replaced.vtx.clear();
            replaced.chain_metadata = notes_before;
            replaced.hash[0] ^= 1;
            f.server.set_blocks(blocks.clone());
            assert_eq!(late.check(&f.server).await.unwrap().unspent, 500_000);
            assert_eq!(late.largest().unwrap(), (500_000 - fee, fee));
            // The other claim's block comes back before this sends, and is replaced again.
            let claim = late.propose(500_000 - fee).unwrap();
            f.server.set_blocks(f.blocks());
            let error = late.send(&f.server, claim.proposal_id).await.err().unwrap();
            assert_eq!(error.message, "Transaction inputs changed. Review again");
            f.server.set_blocks(blocks);
            assert_eq!(late.check(&f.server).await.unwrap().unspent, 500_000);
            let claim = late.propose(500_000 - fee).unwrap();
            late.send(&f.server, claim.proposal_id).await.unwrap();
            assert_eq!(received(9, &f.sent()), [500_000 - fee]);
        }
    });
}

/// Someone moved the card's note with two others, as its third input. A block lists that one
/// apart from the outputs.
#[test]
fn a_card_whose_note_was_spent_with_others_is_empty() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 3).await;
        let old = OldPool::Ironwood;
        let batch = get_plan(&f.path(), NETWORK, &f.account, old).unwrap()[0].clone();
        let (moved, fee) = (batch.input_zatoshi, batch.fee_zatoshi);
        let switch = propose(&f.path(), NETWORK, &f.account, old, FLOW, moved, fee).unwrap();
        f.approve(switch.proposal_id).await.unwrap();
        f.mine(Some(&f.sent()), 3);
        let card = Claimer::open(7, 8);
        let state = card.check(&f.server).await.unwrap();
        assert_eq!((state.unspent, state.total), (0, 1_000_000));
    });
}

/// The card was opened before its funds arrived.
#[test]
fn a_card_without_funds_can_be_opened_again() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        f.mine(None, 5);
        let card = Claimer::open(12, f.tip().into());
        card.check(&f.server).await.unwrap();
        assert!(card.is_the_cards());
    });
}

/// The address that a card of `seed` gets, before or from NU9 on.
fn card_address(seed: u8, new_keys: bool) -> String {
    let seed = SecretVec::new(vec![seed; 64]);
    if new_keys {
        keys::derive_new_gift_address(NETWORK, &seed).unwrap()
    } else {
        keys::derive_gift_address(NETWORK, &seed, 0).unwrap()
    }
}

/// An account whose funds are at its new address, 880,000 of them in one note and 300,000 in each
/// of `others`.
async fn switched(signer: Signer, others: usize) -> Fixture {
    let mut f = Fixture::new(signer, 1).await;
    let old = OldPool::Ironwood;
    let batch = get_plan(&f.path(), NETWORK, &f.account, old).unwrap()[0].clone();
    let (moved, fee) = (batch.input_zatoshi, batch.fee_zatoshi);
    let switch = propose(&f.path(), NETWORK, &f.account, old, FLOW, moved, fee).unwrap();
    f.approve(switch.proposal_id).await.unwrap();
    f.mine(Some(&f.sent()), 3);
    let new = IronwoodFvk(spending_keys(7).payment_viewing_key().unwrap());
    let value = Zatoshis::const_from_u64(300_000);
    for _ in 0..others {
        (f.chain).generate_next_block(&new, AddressType::DefaultExternal, value);
    }
    f.mine(None, 10);
    f.scan();
    f
}

/// Pays `value` to a card at `address` for a fee of `fee`, and returns the card's birthday.
async fn make(f: &mut Fixture, address: &str, value: u64, fee: u64) -> u64 {
    let birthday = f.tip().into();
    let account = parse_account_uuid(&f.account).unwrap();
    let payment = NotePayment::to(address, value).unwrap();
    let made = propose_payment(&f.path(), NETWORK, account, FLOW, payment).unwrap();
    assert_eq!(made.fee_zatoshi, fee);
    f.approve(made.proposal_id).await.unwrap();
    // More than the claim wallet scans to find the funds.
    f.mine(Some(&f.sent()), 120);
    birthday
}

#[test]
fn a_card_made_from_new_keys_is_redeemed() {
    run(async {
        let mut f = switched(Signer::Software, 0).await;
        let birthday = make(&mut f, &card_address(11, true), 500_000, 64_000).await;
        redeem(&mut f, (11, birthday), 500_000, CARD_CLAIM_FEE).await;
    });
}

#[test]
fn a_card_made_with_a_keystone_from_new_keys_is_redeemed() {
    run(async {
        let mut f = switched(Signer::Keystone, 0).await;
        let birthday = make(&mut f, &card_address(11, true), 500_000, 64_000).await;
        redeem(&mut f, (11, birthday), 500_000, CARD_CLAIM_FEE).await;
    });
}

/// Test networks have such cards from before new ones got new keys.
#[test]
fn a_card_made_at_an_old_address_after_nu9_is_redeemed() {
    run(async {
        let mut f = switched(Signer::Software, 0).await;
        let birthday = make(&mut f, &card_address(11, false), 500_000, 64_000).await;
        redeem(&mut f, (11, birthday), 500_000, SWITCH_FEE).await;
    });
}

/// Each proof of the funding pays the card one note. The app tells from the funding fee what the
/// claim will cost.
#[test]
fn a_card_funded_from_many_notes_is_redeemed() {
    run(async {
        for (others, value, funding, claim) in [
            (5, 2_100_000, 128_000..=160_000, CARD_CLAIM_FEE),
            (10, 3_600_000, 160_001..=280_000, 80_000),
        ] {
            let mut f = switched(Signer::Software, others).await;
            let account = parse_account_uuid(&f.account).unwrap();
            let address = card_address(11, true);
            let payment = NotePayment::to(&address, value).unwrap();
            let fee = estimate_payment_fee(&f.path(), NETWORK, account, payment).unwrap();
            assert!(funding.contains(&fee), "{fee}");
            let birthday = make(&mut f, &address, value, fee).await;
            redeem(&mut f, (11, birthday), value, claim).await;
        }
    });
}

/// The account's own funds are still at old addresses, so paying the card switches their keys.
#[test]
fn a_card_funded_by_a_key_switch_is_redeemed() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        let birthday = make(&mut f, &card_address(11, true), 500_000, SWITCH_FEE).await;
        redeem(&mut f, (11, birthday), 500_000, CARD_CLAIM_FEE).await;
    });
}

/// What a card holds beyond the fee can be redeemed, down to the last zatoshi.
#[test]
fn a_card_that_barely_covers_the_fee_pays_what_is_left() {
    run(async {
        let mut f = switched(Signer::Software, 0).await;
        let value = CARD_CLAIM_FEE + 1;
        let birthday = make(&mut f, &card_address(11, true), value, 64_000).await;
        redeem(&mut f, (11, birthday), value, CARD_CLAIM_FEE).await;
    });
}

/// Both people have the link of a card at a new address, and check it before either redeems it.
#[test]
fn only_the_first_of_two_people_redeems_a_new_card() {
    run(async {
        let mut f = switched(Signer::Software, 0).await;
        let birthday = make(&mut f, &card_address(11, true), 500_000, 64_000).await;
        let [first, late] = [(); 2].map(|_| Claimer::open(11, birthday));
        for card in [&first, &late] {
            assert_eq!(card.check(&f.server).await.unwrap().unspent, 500_000);
        }
        let ids = [&first, &late].map(|c| c.propose(436_000).unwrap().proposal_id);
        first.send(&f.server, ids[0]).await.unwrap();
        f.mine(Some(&f.sent()), 3);
        let error = late.send(&f.server, ids[1]).await.err().unwrap();
        assert_eq!(error.message, "Transaction inputs changed. Review again");
        assert_eq!(late.check(&f.server).await.unwrap().unspent, 0);
        assert!(late.largest().is_err());
    });
}

/// An older version followed the card without its new keys, and opened it without them.
#[test]
fn wallets_from_older_versions_find_a_new_card() {
    run(async {
        let mut f = switched(Signer::Software, 0).await;
        let phrase = keys::generate_mnemonic();
        let seed = keys::mnemonic_to_seed(&phrase).unwrap();
        let old = keys::derive_gift_address(NETWORK, &seed, 0).unwrap();
        let new = keys::derive_new_gift_address(NETWORK, &seed).unwrap();
        keys::validate_gift_address(NETWORK, &seed, &new).unwrap();
        assert_eq!(keys::gift_address_variants(NETWORK, &seed).unwrap()[0], old);
        let before = f.scanned.clone();
        f.mine(None, 1);
        let (path, birthday) = (f.path(), f.tip().into());
        let follow = |address: &str| {
            keys::register_gift_card_observer(&path, NETWORK, phrase.as_bytes(), address, birthday)
                .unwrap()
        };
        let observer = follow(&old);
        let forget_new_keys = |path: &str| {
            let db = rusqlite::Connection::open(path).unwrap();
            db.execute("DELETE FROM switched_ironwood_keys WHERE account_id=(SELECT MAX(id) FROM accounts)", [])
                .unwrap();
        };
        forget_new_keys(&path);
        f.scan();
        make(&mut f, &new, 500_000, 64_000).await;
        let txid = f.sent().txid().to_string();
        f.scan();
        let status = || {
            let seen = crate::wallet::gift_card_tracking::inspect(&path, &observer, &txid, 500_000);
            seen.unwrap().status
        };
        assert_eq!(status(), "unknown");
        // The app keeps observers in a wallet of their own, which sends nothing.
        let observers = rusqlite::Connection::open(&path).unwrap();
        observers
            .execute("UPDATE transactions SET created=NULL", [])
            .unwrap();
        assert!(card_wallet_needs_reimport(&path, NETWORK, &observer).unwrap());
        // Also if the card has an old address, since a claim leaves its rest at the new one.
        for address in [&old, &new] {
            assert_eq!(follow(address), observer);
            assert!(!card_wallet_needs_reimport(&path, NETWORK, &observer).unwrap());
        }
        f.scanned = before;
        f.scan();
        assert_eq!(status(), "unused");

        let card = Claimer::open(11, birthday);
        assert!(!card_wallet_needs_reimport(&card.path, NETWORK, &card.account).unwrap());
        forget_new_keys(&card.path);
        assert!(card_wallet_needs_reimport(&card.path, NETWORK, &card.account).unwrap());
    });
}

/// The error is the one that a card without enough funds has before NU9.
#[test]
fn a_card_that_does_not_cover_the_fee_pays_nothing() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        let card = IronwoodFvk(spending_keys(12).payment_viewing_key().unwrap());
        let value = Zatoshis::const_from_u64(CARD_CLAIM_FEE);
        let birthday = f.tip().into();
        (f.chain).generate_next_block(&card, AddressType::DefaultExternal, value);
        f.mine(None, 5);
        let card = Claimer::open(12, birthday);
        assert_eq!(card.check(&f.server).await.unwrap().unspent, CARD_CLAIM_FEE);
        let error = String::from(card.largest().unwrap_err());
        assert!(error.starts_with("Insufficient balance"), "{error}");
        assert!(card.propose(1).is_err());
    });
}
