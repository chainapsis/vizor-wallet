mod common;

use common::lightwalletd_url;
use std::path::Path;
use std::sync::Mutex;

use rust_lib_zcash_wallet::api::{sync as sync_api, wallet as wallet_api};
use tempfile::TempDir;

const NETWORK: &str = "regtest";
const FUNDER_MNEMONIC: &str = "winter shiver fetch refuse absurd mail pistol eight market lounge manual roast miracle ethics found child scare curve congress renew salute pig better used";
// Keep ordinary spending in the four-confirmation tier (at least 10 ZEC).
const GIFT_ZATOSHI: u64 = 1_000_000_000;
const CLAIM_FEE_RESERVE_ZATOSHI: u64 = 10_000;
const CLAIM_CONFIRMATIONS: u32 = 2;
const ORDINARY_UNTRUSTED_CONFIRMATIONS: u32 = 4;

static STACK: Mutex<()> = Mutex::new(());

struct Wallet {
    _dir: TempDir,
    db: String,
    account: String,
    address: String,
}

/// A claim at two confirmations survives a one-block reorg, and only the
/// claim that discards its OVK hides the recipient from the link's seed.
#[test]
#[ignore = "requires the isolated Zebra fixture from scripts/e2e/ironwood-regtest-migration.sh"]
fn gift_card_claims_at_two_confirmations_and_discards_the_card_ovk() {
    let _guard = STACK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let activation_height = common::prepare_ironwood_chain();

    // One pre-activation Orchard note per funder, so both cards can be funded
    // in the same block without waiting for change.
    let second_funder_mnemonic = wallet_api::generate_mnemonic();
    let funder = import("Funder", FUNDER_MNEMONIC, 2);
    let second_funder = import("Second funder", &second_funder_mnemonic, 2);
    common::fund_orchard(2_200_000_000, &[&funder.address, &second_funder.address]);
    common::activate_ironwood(activation_height);
    mine(ORDINARY_UNTRUSTED_CONFIRMATIONS);
    sync(&funder.db);
    sync(&second_funder.db);

    let recipient = import(
        "Recipient",
        &wallet_api::generate_mnemonic(),
        latest_height(),
    );
    let discard_card_mnemonic = wallet_api::generate_mnemonic();
    let sender_card_mnemonic = wallet_api::generate_mnemonic();
    let card_birthday = latest_height();
    let discard_card = import("Discard card", &discard_card_mnemonic, card_birthday);
    let sender_card = import("Sender card", &sender_card_mnemonic, card_birthday);

    fund_card(&funder, FUNDER_MNEMONIC, &discard_card, "fund-discard");
    fund_card(
        &second_funder,
        &second_funder_mnemonic,
        &sender_card,
        "fund-sender",
    );
    mine(1);

    // One confirmation is not enough for the claim policy.
    claim_sync(&discard_card);
    assert!(
        claimable(&discard_card, &recipient) < GIFT_ZATOSHI,
        "a card must not be claimable after one confirmation"
    );

    mine(CLAIM_CONFIRMATIONS - 1);
    claim_sync(&discard_card);
    assert!(claimable(&discard_card, &recipient) >= GIFT_ZATOSHI);
    assert!(
        ordinary_claimable(&discard_card, &recipient) < GIFT_ZATOSHI,
        "the ordinary four-confirmation policy must still refuse this note"
    );

    let claim = sync_api::propose_payment_link_claim(
        discard_card.db.clone(),
        NETWORK.into(),
        discard_card.account.clone(),
        "claim-discard".into(),
        recipient.address.clone(),
        GIFT_ZATOSHI,
    )
    .expect("propose claim at two confirmations");
    let claim_result = execute(
        &discard_card,
        &discard_card_mnemonic,
        claim.proposal_id,
        "claim-discard",
    );
    assert_eq!(
        claim_result.status, "broadcasted",
        "{:?}",
        claim_result.message
    );

    // Replace the tip block. The claim's anchor is one block below the old tip,
    // so the reorg cannot invalidate it.
    let tip = latest_height();
    common::reorg_pending_claim(tip - 1, &claim_result.txids);
    mine(1);

    sync(&recipient.db);
    let received = sync_api::get_balance(
        recipient.db.clone(),
        NETWORK.into(),
        recipient.account.clone(),
    )
    .expect("recipient balance");
    assert_eq!(
        received.total, GIFT_ZATOSHI,
        "the claim must be mined after the one-block reorg"
    );

    // Control group: an ordinary send from the other card keeps the sender OVK.
    mine(ORDINARY_UNTRUSTED_CONFIRMATIONS);
    claim_sync(&sender_card);
    let control = sync_api::propose_send(
        sender_card.db.clone(),
        NETWORK.into(),
        sender_card.account.clone(),
        "claim-sender".into(),
        recipient.address.clone(),
        GIFT_ZATOSHI,
        None,
        None,
    )
    .expect("propose ordinary control send");
    let control_result = execute(
        &sender_card,
        &sender_card_mnemonic,
        control.proposal_id,
        "claim-sender",
    );
    assert_eq!(
        control_result.status, "broadcasted",
        "{:?}",
        control_result.message
    );
    mine(1);

    // A separate full-sync wallet restored from each link's seed.
    let discard_view = link_holder_view_of_spend(&discard_card_mnemonic, card_birthday);
    let sender_view = link_holder_view_of_spend(&sender_card_mnemonic, card_birthday);
    assert_eq!(sender_view.tx_kind, "sent", "control: {sender_view:?}");
    assert!(
        sender_view
            .outputs
            .iter()
            .any(|output| output.address.is_some() && output.amount_zatoshi == GIFT_ZATOSHI),
        "control: the sender OVK must recover the recipient output: {sender_view:?}"
    );
    // The link holder's history shows the card's note leaving as a send, but
    // none of the claim's outputs can be recovered from the link's seed.
    assert_eq!(discard_view.tx_kind, "sent", "{discard_view:?}");
    assert!(discard_view.outputs.is_empty(), "{discard_view:?}");
    assert!(
        discard_view
            .outputs
            .iter()
            .all(|output| output.address.is_none() || output.amount_zatoshi != GIFT_ZATOSHI),
        "the claim must not reveal the recipient to the link's seed: {discard_view:?}"
    );
}

#[derive(Debug)]
struct LinkHolderView {
    tx_kind: String,
    outputs: Vec<RecoveredOutput>,
}

#[derive(Debug)]
struct RecoveredOutput {
    address: Option<String>,
    amount_zatoshi: u64,
}

fn link_holder_view_of_spend(mnemonic: &str, birthday: u64) -> LinkHolderView {
    let observer = import("Link holder", mnemonic, birthday);
    sync(&observer.db);
    let history = sync_api::get_transaction_history(
        observer.db.clone(),
        NETWORK.into(),
        None,
        observer.account.clone(),
    )
    .expect("observer history");
    let spends: Vec<_> = history
        .iter()
        .filter(|tx| tx.account_balance_delta < 0)
        .collect();
    assert_eq!(
        spends.len(),
        1,
        "the link holder must see the card's note spent once: {:?}",
        history
            .iter()
            .map(|tx| (&tx.tx_kind, tx.account_balance_delta))
            .collect::<Vec<_>>()
    );
    let detail = sync_api::get_transaction_detail(
        observer.db.clone(),
        NETWORK.into(),
        observer.account.clone(),
        spends[0].txid_hex.clone(),
        spends[0].tx_kind.clone(),
    )
    .expect("observer transaction detail");
    LinkHolderView {
        tx_kind: spends[0].tx_kind.clone(),
        outputs: detail
            .outputs
            .into_iter()
            .map(|output| RecoveredOutput {
                address: output.address,
                amount_zatoshi: output.amount_zatoshi,
            })
            .collect(),
    }
}

fn import(name: &str, mnemonic: &str, birthday: u64) -> Wallet {
    let dir = tempfile::tempdir().expect("wallet tempdir");
    let db = path_string(&dir.path().join("zcash_wallet.db"));
    let wallet = wallet_api::import_wallet(
        mnemonic.to_string(),
        String::new(),
        Some(birthday),
        NETWORK.into(),
        db.clone(),
        Some(name.to_string()),
    )
    .unwrap_or_else(|error| panic!("import {name}: {error}"));
    Wallet {
        _dir: dir,
        db,
        account: wallet.account_uuid,
        address: wallet.unified_address,
    }
}

fn fund_card(funder: &Wallet, funder_mnemonic: &str, card: &Wallet, flow: &str) {
    let proposal = sync_api::propose_send(
        funder.db.clone(),
        NETWORK.into(),
        funder.account.clone(),
        flow.into(),
        card.address.clone(),
        GIFT_ZATOSHI + CLAIM_FEE_RESERVE_ZATOSHI,
        None,
        None,
    )
    .expect("propose card funding");
    let result = execute(funder, funder_mnemonic, proposal.proposal_id, flow);
    assert_eq!(result.status, "broadcasted", "{:?}", result.message);
}

fn execute(
    wallet: &Wallet,
    mnemonic: &str,
    proposal_id: u64,
    flow: &str,
) -> sync_api::ExecuteProposalResult {
    sync_api::execute_proposal(
        wallet.db.clone(),
        lightwalletd_url(),
        proposal_id,
        flow.into(),
        mnemonic.as_bytes().to_vec(),
        None,
        None,
    )
    .expect("execute proposal")
}

fn claimable(card: &Wallet, recipient: &Wallet) -> u64 {
    zero_when_insufficient(sync_api::estimate_payment_link_claim_max(
        card.db.clone(),
        NETWORK.into(),
        card.account.clone(),
        recipient.address.clone(),
    ))
}

fn ordinary_claimable(card: &Wallet, recipient: &Wallet) -> u64 {
    zero_when_insufficient(
        sync_api::estimate_send_max(
            card.db.clone(),
            NETWORK.into(),
            card.account.clone(),
            recipient.address.clone(),
            None,
            None,
        )
        .map_err(|error| error.message),
    )
}

fn zero_when_insufficient(result: Result<sync_api::SendMaxEstimateResult, String>) -> u64 {
    match result {
        Ok(estimate) => estimate.amount_zatoshi,
        Err(error) if error.to_lowercase().contains("insufficient") => 0,
        Err(error) => panic!("estimate claim: {error}"),
    }
}

fn claim_sync(card: &Wallet) {
    sync_api::run_payment_link_claim_sync(
        format!("claim-{}", card.account),
        card.db.clone(),
        lightwalletd_url(),
        NETWORK.into(),
        false,
    )
    .expect("claim sync");
}

fn sync(db: &str) {
    sync_api::run_full_sync_blocking(db.to_string(), lightwalletd_url(), NETWORK.into(), 1)
        .expect("sync wallet");
}

fn mine(blocks: u32) {
    common::mine_blocks(blocks);
}

fn latest_height() -> u64 {
    wallet_api::get_latest_block_height(lightwalletd_url(), NETWORK.into())
        .expect("read Ironwood regtest tip")
}

fn path_string(path: &Path) -> String {
    path.to_str().expect("UTF-8 path").to_string()
}
