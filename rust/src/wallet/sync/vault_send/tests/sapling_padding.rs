//! Sapling can only fund a move to the account's own Ironwood balance.
//! Check the actual proposal, its serialization and every PCZT output.

use super::*;
use crate::wallet::sync::pool_migration::{
    one_step::{get_pool_migration_plan, propose_pool_migration_batch},
    PoolCrossing,
};
use zcash_client_backend::{
    fees::StandardFeeRule,
    proposal::{Proposal, Step},
    proto::proposal::Proposal as ProposalProto,
};
use zcash_protocol::{value::Zatoshis, PoolType};

fn zero_sapling_change<N>(step: &Step<N>) -> usize {
    step.balance()
        .proposed_change()
        .iter()
        .filter(|change| {
            change.output_pool() == PoolType::SAPLING && change.value() == Zatoshis::ZERO
        })
        .count()
}

/// The stored proposal, read without consuming it.
fn peek(
    id: u64,
) -> Proposal<super::super::super::send::WalletFeeRule, zcash_client_sqlite::ReceivedNoteId> {
    super::super::super::PROPOSAL_STORE
        .lock()
        .unwrap()
        .proposals
        .get(&id)
        .unwrap()
        .proposal
        .clone()
}

/// The proposal's steps under the standard fee rule, which is the only rule
/// the protobuf encoding names, decoded back against the wallet.
fn proto_round_trip(
    proposal: &Proposal<
        super::super::super::send::WalletFeeRule,
        zcash_client_sqlite::ReceivedNoteId,
    >,
    path: &str,
    n: WalletNetwork,
) {
    let standard = Proposal::multi_step(
        StandardFeeRule::Zip317,
        proposal.min_target_height(),
        proposal.confirmations_policy(),
        proposal.steps().clone(),
    )
    .unwrap();
    let encoded = ProposalProto::from_standard_proposal(&standard);
    let db = open_wallet_db_for_read(path, n).unwrap();
    let decoded = encoded.try_into_standard_proposal(&n, &db).unwrap();
    assert_eq!(decoded.steps().len(), proposal.steps().len());
    for (before, after) in proposal.steps().iter().zip(decoded.steps().iter()) {
        assert_eq!(after.balance(), before.balance());
        assert_eq!(zero_sapling_change(after), zero_sapling_change(before));
    }
}

pub(super) fn propose(path: &str, uuid: &str) -> u64 {
    let crossing = PoolCrossing::SaplingToIronwood;
    let network = WalletNetwork::Test;
    let plan = get_pool_migration_plan(path, network, uuid, crossing).unwrap();
    let batch = plan.first().expect("Vault migration batch");
    propose_pool_migration_batch(
        path,
        network,
        uuid,
        crossing,
        FLOW,
        batch.input_zatoshi,
        batch.fee_zatoshi,
    )
    .unwrap()
    .proposal_id
}

async fn check(notes: u32, params: Option<&std::path::Path>) {
    let id = "ordinary-sapling-own-ironwood";
    let n = WalletNetwork::Test;
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let (uuid, tip) = fund_notes(path, Funding::Sapling, notes);
    let source = identity(path, n, &uuid).unwrap();
    let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
        n,
        u64::from(tip),
    )
    .await;
    let proposal_id = propose(path, &uuid);
    let proposal = peek(proposal_id);
    let funded = proposal.steps().first();
    assert_eq!(
        funded.input_count_in_pool(PoolType::SAPLING),
        notes as usize
    );
    assert_eq!(funded.change_count_in_pool(PoolType::IRONWOOD), 2);
    assert_eq!(
        funded
            .balance()
            .proposed_change()
            .iter()
            .filter(|c| c.output_pool() == PoolType::IRONWOOD)
            .map(|c| u64::from(c.value()))
            .sum::<u64>(),
        u64::from(notes) * 1_000_000 - u64::from(funded.balance().fee_required())
    );
    let mut payment = Payment::prepare(
        path.into(),
        &server.url,
        "test",
        uuid.clone(),
        proposal_id,
        FLOW.into(),
        VaultRequestQrProfile::Mobile,
    )
    .await
    .unwrap_or_else(|e| panic!("{id}: {e}"));
    let Payment::Ordinary(ordinary) = &payment else {
        panic!("{id}: not an ordinary payment");
    };
    assert_eq!(
        ordinary.originals.len(),
        proposal.steps().len(),
        "{id}: one original per step"
    );
    let dfvk = zcash_keys::keys::UnifiedFullViewingKey::decode(
        &n,
        &source.effective_watch_ufvk().unwrap(),
    )
    .unwrap()
    .sapling()
    .unwrap()
    .clone();
    for (index, original) in ordinary.originals.iter().enumerate() {
        let pczt = pczt::Pczt::parse(original).unwrap();
        let spends = pczt.sapling().spends().len();
        let outputs = pczt.sapling().outputs();
        assert_eq!(
            spends,
            proposal.steps()[index].input_count_in_pool(PoolType::SAPLING),
            "{id}"
        );
        if spends == 0 {
            assert!(outputs.is_empty(), "{id}: Sapling outputs without spends");
            continue;
        }
        assert!(outputs.len() >= 2, "{id}");
        let mut zero = 0;
        for output in outputs {
            let recipient = output
                .recipient()
                .and_then(|bytes| sapling_crypto::PaymentAddress::from_bytes(&bytes))
                .unwrap_or_else(|| panic!("{id}: Sapling output without a recipient"));
            // Vault's own test: an address its key derives at the same
            // diversifier. `decrypt_diversifier` cannot be used, since it
            // rebuilds internal addresses with the external key.
            let diversifier = *recipient.diversifier();
            let scope = if dfvk.diversified_address(diversifier) == Some(recipient) {
                Some(zip32::Scope::External)
            } else if dfvk.diversified_change_address(diversifier) == Some(recipient) {
                Some(zip32::Scope::Internal)
            } else {
                None
            };
            assert!(scope.is_some(), "{id}: unowned Sapling output");
            if *output.value() == Some(0) {
                assert_eq!(scope, Some(zip32::Scope::Internal), "{id}");
                zero += 1;
            }
        }
        assert_eq!(
            zero,
            zero_sapling_change(&proposal.steps()[index]),
            "{id}: each zero-value change is one output"
        );
    }
    let signing = source.signing_account_context().unwrap();
    let request = payment.request().unwrap();
    assert!(payment.accept(&sign_frames(&signing, &request)).unwrap());
    let Payment::Ordinary(ordinary) = &payment else {
        unreachable!()
    };
    let (members, _) = ordinary
        .plan
        .revalidate_accepted_with_sapling_keys(&source, &views(&ordinary.originals))
        .unwrap();
    assert_eq!(members.len(), 1);
    if let Some(params) = params {
        let result = payment
            .broadcast(
                &server.url,
                Some(params.join("sapling-spend.params").to_str().unwrap()),
                Some(params.join("sapling-output.params").to_str().unwrap()),
            )
            .await
            .unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!(result.broadcasted_count, 1);
        return;
    }
    payment.cancel().unwrap();
    proto_round_trip(&proposal, path, n);
    // A cancelled signing round must release the exact inputs for retry.
    assert_eq!(
        get_pool_migration_plan(path, n, &uuid, PoolCrossing::SaplingToIronwood).unwrap()[0]
            .note_count,
        notes
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn vault_signs_sapling_migration_with_owned_padding() {
    for notes in [1, 8, 24] {
        check(notes, None).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "requires SAPLING_PARAMS_DIR with both proving parameter files"]
async fn vault_proves_and_broadcasts_sapling_migration_to_local_server() {
    let params = std::env::var_os("SAPLING_PARAMS_DIR").unwrap();
    check(1, Some(std::path::Path::new(&params))).await;
}
