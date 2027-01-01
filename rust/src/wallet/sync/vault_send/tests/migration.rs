//! Vault signs each Orchard move through the ordinary payment path.
use super::*;
use crate::wallet::{
    sync::pool_migration::{
        one_step::{get_pool_migration_plan, propose_pool_migration_batch, PoolMigrationBatch},
        PoolCrossing,
    },
    sync_engine::test_lwd::CapturingLwd,
    vault::support_matrix::{rows, Pipeline},
};
use vizor_vault_core::spend::{OutputRole, ReviewPool};

const CROSSING: PoolCrossing = PoolCrossing::OrchardToIronwood;
const NET: WalletNetwork = WalletNetwork::Test;
struct Prepared {
    _file: tempfile::NamedTempFile,
    path: String,
    uuid: String,
    server: CapturingLwd,
    plan: PoolMigrationBatch,
}

async fn funded(pool: Funding, notes: u32) -> Prepared {
    funded_values(pool, &vec![1_000_000; notes as usize]).await
}

async fn funded_values(pool: Funding, values: &[u64]) -> Prepared {
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap().to_owned();
    let (uuid, tip) = fund_note_values(&path, pool, values);
    let plan = get_pool_migration_plan(&path, NET, &uuid, CROSSING).unwrap();
    assert_eq!(
        plan.iter().map(|b| b.note_count).sum::<u32>() as usize,
        values.len()
    );
    Prepared {
        _file: file,
        path,
        uuid,
        server: CapturingLwd::start_for_broadcast_on(NET, u64::from(tip)).await,
        plan: plan[0].clone(),
    }
}

async fn prepare(funded: &Prepared, profile: VaultRequestQrProfile) -> Result<Payment, String> {
    let proposal = propose_pool_migration_batch(
        &funded.path,
        NET,
        &funded.uuid,
        CROSSING,
        FLOW,
        funded.plan.input_zatoshi,
        funded.plan.fee_zatoshi,
    )?;
    Payment::prepare(
        funded.path.clone(),
        &funded.server.url,
        "test",
        funded.uuid.clone(),
        proposal.proposal_id,
        FLOW.into(),
        profile,
    )
    .await
}

/// Signs every round with the account's Vault signer.
fn sign(funded: &Prepared, migration: &mut Payment) {
    let signing = identity(&funded.path, WalletNetwork::Test, &funded.uuid)
        .unwrap()
        .signing_account_context()
        .unwrap();
    let (_, rounds, originals) = migration.progress();
    assert_eq!(originals, 1);
    for round in 0..rounds {
        let request = migration.request().unwrap();
        let response = sign_frames(&signing, &request);
        assert_eq!(migration.accept(&response).unwrap(), round + 1 == rounds);
        assert!(migration.accept(&response).is_err());
    }
}

/// The paid outputs Vault reviewed for the signed migration.
fn reviewed(funded: &Prepared, migration: &Payment) -> Vec<(ReviewPool, OutputRole, u64)> {
    let Payment::Ordinary(payment) = migration else {
        unreachable!()
    };
    let source = identity(&funded.path, NET, &funded.uuid).unwrap();
    let (members, _) = payment
        .plan
        .revalidate_accepted_with_sapling_keys(&source, &views(&payment.originals))
        .unwrap();
    assert_eq!(members.len(), 1);
    let review = members[0].review();
    assert_eq!(review.external_payment_zat, 0);
    assert_eq!(review.fee_zat, funded.plan.fee_zatoshi);
    review
        .outputs
        .iter()
        .filter(|o| o.amount_zat > 0)
        .map(|o| (o.pool, o.role, o.amount_zat))
        .collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn wallet_builds_exactly_the_migration_rows_the_matrix_claims() {
    let rows: Vec<_> = rows()
        .into_iter()
        .filter(|row| row.pipeline() == Pipeline::Migration)
        .collect();
    assert!(!rows.is_empty());
    for row in rows {
        let funded = funded(Funding::Orchard, 1).await;
        let builds = match prepare(&funded, VaultRequestQrProfile::Mobile).await {
            Ok(mut migration) => {
                sign(&funded, &mut migration);
                let paid = reviewed(&funded, &migration);
                migration.cancel().unwrap();
                // Every Orchard note to the account's own Ironwood address,
                // with no change: the row's own_shielded recipient in Ironwood.
                paid == [(
                    ReviewPool::Ironwood,
                    OutputRole::OwnedInternal,
                    funded.plan.input_zatoshi - funded.plan.fee_zatoshi,
                )] && row.recipient == "own_shielded"
                    && row.output_pool.as_deref() == Some("ironwood")
            }
            Err(error) => {
                crate::wallet::vault::support_matrix::require_refusal(&row, &error);
                false
            }
        };
        assert_eq!(builds, row.wallet_creates, "{}", row.id);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_vault_signed_immediate_migration_broadcasts_once() {
    for notes in [1, 3] {
        let funded = funded(Funding::Orchard, notes).await;
        let server = &funded.server;
        let mut migration = prepare(&funded, VaultRequestQrProfile::Mobile)
            .await
            .unwrap();
        assert!(prepare(&funded, VaultRequestQrProfile::Mobile)
            .await
            .is_err());
        assert!(migration.broadcast(&server.url, None, None).await.is_err());
        sign(&funded, &mut migration);
        let expected = migration.prepared_transactions().unwrap()[0].0.to_string();
        let result = migration.broadcast(&server.url, None, None).await.unwrap();
        assert_eq!(result.status, "broadcasted", "{:?}", result.message);
        assert_eq!(result.broadcasted_count, 1);
        assert_eq!(result.txids, expected);
        assert!(migration.broadcast(&server.url, None, None).await.is_err());
        assert_eq!(server.count("/SendTransaction"), 1);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn cancelling_releases_the_inputs_for_a_new_request() {
    let funded = funded(Funding::Orchard, 1).await;
    let migration = prepare(&funded, VaultRequestQrProfile::Mobile)
        .await
        .unwrap();
    assert!(prepare(&funded, VaultRequestQrProfile::Mobile)
        .await
        .is_err());
    migration.cancel().unwrap();
    migration.cancel().unwrap();
    prepare(&funded, VaultRequestQrProfile::Mobile)
        .await
        .unwrap()
        .cancel()
        .unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_response_for_another_request_is_refused() {
    let funded = funded(Funding::Orchard, 1).await;
    let first = prepare(&funded, VaultRequestQrProfile::Mobile)
        .await
        .unwrap();
    let request = first.request().unwrap();
    first.cancel().unwrap();
    let mut second = prepare(&funded, VaultRequestQrProfile::Mobile)
        .await
        .unwrap();
    let response = crate::wallet::vault::sign_host_request(&request);
    assert!(second.accept(&response).is_err());
    second.cancel().unwrap();
}

/// Private migration is not supported for Vault. Its Rust entries refuse a
/// Vault account before storing a draft or building a Keystone request.
#[tokio::test(flavor = "multi_thread")]
async fn private_migration_entries_refuse_a_vault_account() {
    let funded = funded(Funding::Orchard, 1).await;
    let coming = Err(crate::wallet::signer_capability::COMING_TO_VAULT.to_string());
    assert_eq!(
        crate::wallet::sync::create_or_resume_private_migration_draft(
            &funded.path,
            WalletNetwork::Test,
            &funded.uuid,
            vec![],
            crate::wallet::sync::PreparationTimingPolicy::from_spacing_enabled(false),
        ),
        coming
    );
    assert_eq!(
        crate::wallet::sync::prepare_orchard_migration_batch_pczt(
            &funded.path,
            WalletNetwork::Test,
            &funded.uuid,
        )
        .map(|request| request.request_id),
        coming
    );
    // Immediate migration stays available for the same account.
    prepare(&funded, VaultRequestQrProfile::Mobile)
        .await
        .unwrap()
        .cancel()
        .unwrap();
}

#[test]
fn immediate_migration_leaves_notes_that_cannot_pay_the_padded_fee() {
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let (uuid, _) = fund_note_values(path, Funding::Orchard, &[1_000, 2_500, 1_000]);
    assert!(get_pool_migration_plan(path, NET, &uuid, CROSSING)
        .unwrap()
        .is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn vault_reviews_the_small_orchard_spend_as_part_of_its_own_ironwood_output() {
    for pool in [Funding::Orchard, Funding::OrchardChange] {
        let funded = funded_values(pool, &[10_000, 500]).await;
        let mut migration = prepare(&funded, VaultRequestQrProfile::Mobile)
            .await
            .unwrap();
        sign(&funded, &mut migration);
        assert_eq!(
            reviewed(&funded, &migration),
            [(ReviewPool::Ironwood, OutputRole::OwnedInternal, 6_500)]
        );
        migration.cancel().unwrap();
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn immediate_migration_sizes_vault_requests_by_scope_and_releases_only_the_batch() {
    for pool in [Funding::Orchard, Funding::OrchardChange] {
        let funded = funded(pool, 70).await;
        let review = || get_pool_migration_plan(&funded.path, NET, &funded.uuid, CROSSING).unwrap();
        let plan = review();
        // Both scopes now reach the desktop action cap. The ordinary
        // proposal reserves two actions for the padded Ironwood output.
        assert_eq!(
            plan.iter().map(|b| b.note_count).collect::<Vec<_>>(),
            [62, 8]
        );
        for profile in [
            VaultRequestQrProfile::Mobile,
            VaultRequestQrProfile::Desktop,
        ] {
            let migration = prepare(&funded, profile).await.unwrap();
            let request = migration.request().unwrap();
            assert!(
                crate::api::vault_batch::pending_round_transport(&request, profile, false).is_ok()
            );
            assert_eq!(review(), plan[1..]);
            migration.cancel().unwrap();
            assert_eq!(review(), plan);
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn deleting_an_account_with_an_open_immediate_migration_releases_the_writer() {
    let funded = funded(Funding::Orchard, 1).await;
    let migration = prepare(&funded, VaultRequestQrProfile::Mobile)
        .await
        .unwrap();
    let (done, result) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let removed = keys::delete_account(&funded.path, WalletNetwork::Test, &funded.uuid);
        crate::wallet::db::with_wallet_db_write_lock("test.after_delete", || ());
        done.send(removed).unwrap();
    });
    result
        .recv_timeout(std::time::Duration::from_secs(10))
        .unwrap()
        .unwrap();
    assert!(migration.request().is_err());
}
