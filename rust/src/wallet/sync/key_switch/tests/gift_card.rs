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
async fn redeem(f: &mut Fixture, (seed, birthday): (u8, u64), value: u64) {
    let fee = CARD_CLAIM_FEE;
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
        redeem(&mut f, (7, 6), 1_000_000).await;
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

/// Makes a card of `value` from the new keys of an account, and redeems it.
async fn make_and_redeem(signer: Signer, value: u64) {
    let mut f = Fixture::new(signer, 1).await;
    let account = parse_account_uuid(&f.account).unwrap();
    let old = OldPool::Ironwood;
    let batch = get_plan(&f.path(), NETWORK, &f.account, old).unwrap()[0].clone();
    let (moved, fee) = (batch.input_zatoshi, batch.fee_zatoshi);
    let switch = propose(&f.path(), NETWORK, &f.account, old, FLOW, moved, fee).unwrap();
    f.approve(switch.proposal_id).await.unwrap();
    f.mine(Some(&f.sent()), 3);
    f.scan();

    let (birthday, seed) = (u64::from(f.tip()), 11);
    let card = SecretVec::new(vec![seed; 64]);
    let address = keys::derive_gift_address(NETWORK, &card, 0).unwrap();
    let (path, payment) = (f.path(), NotePayment::to(&address, value).unwrap());
    let made = propose_payment(&path, NETWORK, account, FLOW, payment).unwrap();
    f.approve(made.proposal_id).await.unwrap();
    f.mine(Some(&f.sent()), 120);
    redeem(&mut f, (seed, birthday), value).await;
}

#[test]
fn a_card_made_from_new_keys_is_redeemed() {
    run(make_and_redeem(Signer::Software, 500_000));
}

#[test]
fn a_card_made_with_a_keystone_from_new_keys_is_redeemed() {
    run(make_and_redeem(Signer::Keystone, 500_000));
}

/// What a card holds beyond the fee can be redeemed, down to the last zatoshi.
#[test]
fn a_card_that_barely_covers_the_fee_pays_what_is_left() {
    run(make_and_redeem(Signer::Software, CARD_CLAIM_FEE + 1));
}

/// The error is the one that a card without enough funds has before NU9.
#[test]
fn a_card_that_does_not_cover_the_fee_pays_nothing() {
    run(async {
        let mut f = Fixture::new(Signer::Software, 1).await;
        let card = usk(12).to_unified_full_viewing_key();
        let card = IronwoodFvk(card.orchard().unwrap().clone());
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
