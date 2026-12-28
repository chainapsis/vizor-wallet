//! Immediate Ironwood migration through a Vault round: the matrix's migration
//! row, and the gates the plan names. The original Wallet builds is checked
//! with Wallet's own round policy, signed by the vendored Vault signer, and
//! completed through the existing Immediate completion path.

use super::*;
use crate::wallet::{
    sync::vault_send::Migration,
    vault::support_matrix::{rows, Pipeline},
};
use vizor_vault_core::spend::{OutputRole, ReviewPool};

struct Prepared {
    _file: tempfile::NamedTempFile,
    path: String,
    uuid: String,
    tip: u32,
    plan: crate::wallet::sync::OrchardMigrationImmediatePlan,
}

fn funded(notes: u32) -> Prepared {
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap().to_owned();
    let (uuid, tip) = fund_notes(&path, Funding::Orchard, notes);
    let plan = crate::wallet::sync::get_orchard_migration_immediate_plan(
        &path,
        WalletNetwork::Test,
        &uuid,
    )
    .unwrap()
    .expect("an Immediate plan for the Orchard notes");
    assert_eq!(plan.input_note_count, notes);
    Prepared {
        _file: file,
        path,
        uuid,
        tip,
        plan,
    }
}

fn prepare(funded: &Prepared) -> Result<Migration, String> {
    Migration::prepare_immediate(
        funded.path.clone(),
        WalletNetwork::Test,
        funded.uuid.clone(),
        funded.plan.clone(),
        VaultRequestQrProfile::Mobile,
    )
}

/// Signs every round with the account's Vault signer.
fn sign(funded: &Prepared, migration: &mut Migration) {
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
fn reviewed(funded: &Prepared, migration: &Migration) -> Vec<(ReviewPool, OutputRole, u64)> {
    let (external, fee, paid) = migration.reviewed().unwrap();
    assert_eq!(external, 0);
    assert_eq!(fee, funded.plan.fee_zatoshi);
    paid
}

#[tokio::test(flavor = "multi_thread")]
async fn wallet_builds_exactly_the_migration_rows_the_matrix_claims() {
    let rows: Vec<_> = rows()
        .into_iter()
        .filter(|row| row.pipeline() == Pipeline::Migration)
        .collect();
    assert!(!rows.is_empty());
    for row in rows {
        let funded = funded(1);
        let builds = match prepare(&funded) {
            Ok(mut migration) => {
                sign(&funded, &mut migration);
                let paid = reviewed(&funded, &migration);
                migration.cancel().unwrap();
                // Every Orchard note to the account's own Ironwood address,
                // with no change: the row's own_shielded recipient in Ironwood.
                paid == [(
                    ReviewPool::Ironwood,
                    OutputRole::OwnedInternal,
                    funded.plan.migrated_zatoshi,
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

/// Gates 1 and 2: Wallet's Immediate original passes the current round path,
/// and the signatures Vault adds complete through the existing Immediate
/// function. One input, and several.
#[tokio::test(flavor = "multi_thread")]
async fn a_vault_signed_immediate_migration_completes_through_the_existing_path() {
    for notes in [1, 3] {
        let funded = funded(notes);
        let server = crate::wallet::sync_engine::test_lwd::CapturingLwd::start_for_broadcast_on(
            WalletNetwork::Test,
            u64::from(funded.tip),
        )
        .await;
        let mut migration = prepare(&funded).unwrap();
        // A second request for the same account waits for this one.
        assert!(prepare(&funded).is_err());
        assert!(migration.complete(&server.url).await.is_err());
        sign(&funded, &mut migration);
        let expected = crate::wallet::sync::pczt::txid_from_io_finalized_pczt(migration.original())
            .unwrap()
            .to_string();
        crate::wallet::sync::vault_send::proofs_ready(migration.request_id()).await;
        let result = migration.complete(&server.url).await.unwrap();
        // The Immediate path reports a sent transaction as broadcasting until
        // sync sees it mined.
        assert_eq!(result.status, "broadcasting", "{:?}", result.message);
        assert_eq!(result.broadcasted_count, 1);
        assert_eq!(result.txids, expected);
        assert_eq!(result.migrated_zatoshi, funded.plan.migrated_zatoshi);
        assert_eq!(server.count("/SendTransaction"), 1);
        // The request is spent: no second broadcast.
        assert!(migration.complete(&server.url).await.is_err());
        assert_eq!(server.count("/SendTransaction"), 1);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn cancelling_releases_the_inputs_for_a_new_request() {
    let funded = funded(1);
    let migration = prepare(&funded).unwrap();
    assert!(prepare(&funded).is_err());
    migration.cancel().unwrap();
    migration.cancel().unwrap();
    prepare(&funded).unwrap().cancel().unwrap();
}

#[test]
fn a_response_for_another_request_is_refused() {
    let funded = funded(1);
    let first = prepare(&funded).unwrap();
    let request = first.request().unwrap();
    first.cancel().unwrap();
    let mut second = prepare(&funded).unwrap();
    let response = crate::wallet::vault::sign_host_request(&request);
    assert!(second.accept(&response).is_err());
    second.cancel().unwrap();
}

/// Private migration is not supported for Vault. Its Rust entries refuse a
/// Vault account before storing a draft or building a Keystone request.
#[test]
fn private_migration_entries_refuse_a_vault_account() {
    let funded = funded(1);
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
    prepare(&funded).unwrap().cancel().unwrap();
}

#[test]
fn immediate_migration_uses_a_small_note_in_place_of_padding() {
    let file = tempfile::NamedTempFile::new().unwrap();
    let path = file.path().to_str().unwrap();
    let network = WalletNetwork::Test;
    // After NU7 the second note fills a paid action. A third would cost
    // another 1,000 zatoshi and add nothing to the Ironwood output.
    let (uuid, _) = fund_note_values(path, Funding::Orchard, &[1_000, 2_500, 1_000]);
    let plan = crate::wallet::sync::get_orchard_migration_immediate_plan(path, network, &uuid)
        .unwrap()
        .expect("two paid Orchard actions can cover the fee");
    assert_eq!(plan.input_note_count, 2);
    assert_eq!(plan.total_input_zatoshi, 3_500);
    assert_eq!(plan.fee_zatoshi, 3_000);
    assert_eq!(plan.migrated_zatoshi, 500);
    let migration = Migration::prepare_immediate(
        path.into(),
        network,
        uuid,
        plan,
        VaultRequestQrProfile::Mobile,
    )
    .unwrap();
    assert!(!migration.request().unwrap().is_empty());
    migration.cancel().unwrap();
}

#[test]
fn immediate_migration_sizes_vault_requests_by_scope_and_releases_only_the_batch() {
    use crate::wallet::sync::get_orchard_migration_immediate_plan;

    assert_eq!(
        crate::wallet::sync::tx_limits::immediate_orchard_input_limit(
            true,
            Some(keys::HardwareSignerKind::Vault)
        ),
        31
    );
    let mut sizes = Vec::new();
    for pool in [Funding::Orchard, Funding::OrchardChange] {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let (uuid, _) = fund_notes(path, pool, 70);
        let review = || {
            get_orchard_migration_immediate_plan(path, WalletNetwork::Test, &uuid)
                .unwrap()
                .unwrap()
        };
        let plan = review();
        sizes.push(plan.input_note_count);
        for profile in [
            VaultRequestQrProfile::Mobile,
            VaultRequestQrProfile::Desktop,
        ] {
            let migration = Migration::prepare_immediate(
                path.into(),
                WalletNetwork::Test,
                uuid.clone(),
                plan,
                profile,
            )
            .unwrap();
            assert!(!migration.request().unwrap().is_empty());
            let rest = review();
            assert_eq!(plan.input_note_count + rest.input_note_count, 70);
            assert_eq!(
                plan.total_input_zatoshi + rest.total_input_zatoshi,
                70_000_000
            );
            migration.cancel().unwrap();
            assert_eq!(review(), plan);
        }
    }
    assert!(
        sizes[0] < sizes[1],
        "external notes need more space: {sizes:?}"
    );
    assert_eq!(sizes[1], 63);
}

#[test]
fn deleting_an_account_with_an_open_immediate_migration_releases_the_writer() {
    let funded = funded(1);
    let migration = prepare(&funded).unwrap();
    let request_id = migration.request_id().to_owned();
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
    assert!(crate::wallet::sync::keystone_migration_proof_status(&request_id).is_err());
}
