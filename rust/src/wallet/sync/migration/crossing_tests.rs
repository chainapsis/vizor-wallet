use super::*;

/// The migration schema exactly as the last build without crossings left it.
const SCHEMA_BEFORE_CROSSING: &str = include_str!("schema_before_crossing.sql");

const ACCOUNT: &str = "550e8400-e29b-41d4-a716-446655440000";
const OTHER_ACCOUNT: &str = "650e8400-e29b-41d4-a716-446655440000";
const NET: WalletNetwork = WalletNetwork::Test;
const ORCHARD: PoolCrossing = PoolCrossing::OrchardToIronwood;
const SAPLING: PoolCrossing = PoolCrossing::SaplingToIronwood;

struct TestDb {
    _dir: tempfile::TempDir,
    path: String,
}

fn test_db(schema: &str) -> TestDb {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("wallet.db").to_str().unwrap().to_string();
    rusqlite::Connection::open(&path)
        .unwrap()
        .execute_batch(schema)
        .unwrap();
    TestDb { _dir: dir, path }
}

impl TestDb {
    fn conn(&self) -> rusqlite::Connection {
        rusqlite::Connection::open(&self.path).unwrap()
    }

    fn create(&self, account: &str, crossing: PoolCrossing) -> Result<String, String> {
        create_run(
            crossing,
            &self.path,
            account,
            NET,
            &plan(),
            &[note()],
            Vec::new(),
            Vec::new(),
            None,
            PreparationTimingPolicy::Immediate,
            b"password",
            "AQIDBAUGBwgJCgsMDQ4PEA==",
        )
    }
}

fn plan() -> DenominationPlan {
    DenominationPlan {
        migration_outputs: vec![100_000],
        orchard_change: None,
        split_fee_zatoshi: 0,
        migration_fee_zatoshi: 15_000,
        total_input_zatoshi: 115_000,
        total_migratable_zatoshi: 100_000,
    }
}

fn note() -> PreparedOrchardNoteRef {
    PreparedOrchardNoteRef {
        txid_hex: "11".repeat(32),
        output_index: 0,
        value_zatoshi: 115_000,
        note_version: 2,
        nullifier_hex: None,
    }
}

/// The statement every build before crossings saves a run with.
fn insert_as_an_older_build(conn: &rusqlite::Connection, run_id: &str, account: &str, phase: &str) {
    conn.execute(
        "INSERT INTO vizor_migration_runs
         (run_id, account_uuid, network, db_fingerprint, phase, created_at_ms,
          updated_at_ms, target_values_json, timing_policy, schedule_json,
          preparation_timing_policy)
         VALUES (?1, ?2, 'test', 'wallet.db', ?3, 1, 1, '[100000]', 'standard_90m', '[]',
                 'immediate')",
        params![run_id, account, phase],
    )
    .unwrap();
}

/// Everything a schema repair or a write would change.
fn contents(conn: &rusqlite::Connection) -> (i64, Vec<String>, Vec<String>) {
    let version = conn
        .query_row("PRAGMA schema_version", [], |row| row.get(0))
        .unwrap();
    let column = |sql: &str| {
        conn.prepare(sql)
            .unwrap()
            .query_map([], |row| row.get::<_, String>(0))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap()
    };
    (
        version,
        column("SELECT sql FROM sqlite_master WHERE sql IS NOT NULL ORDER BY name"),
        column("SELECT run_id || phase || updated_at_ms FROM vizor_migration_runs ORDER BY run_id"),
    )
}

/// Rewrites the runs table of a wallet as the last build without crossings
/// would have it, keeping its rows.
pub(in crate::wallet::sync) fn remove_crossings(conn: &rusqlite::Connection) {
    let runs_schema = SCHEMA_BEFORE_CROSSING
        .split_inclusive(";\n")
        .take(2)
        .collect::<String>();
    conn.execute_batch(&format!(
        "ALTER TABLE {RUNS_TABLE} RENAME TO newer_runs;
         DROP INDEX idx_vizor_migration_runs_active;
         {runs_schema}"
    ))
    .unwrap();
    let columns = columns(conn, RUNS_TABLE).join(", ");
    conn.execute_batch(&format!(
        "INSERT INTO {RUNS_TABLE} ({columns}) SELECT {columns} FROM newer_runs;
         DROP TABLE newer_runs;"
    ))
    .unwrap();
    assert!(!table_column_exists(conn, RUNS_TABLE, "crossing").unwrap());
}

fn columns(conn: &rusqlite::Connection, table: &str) -> Vec<String> {
    let mut columns = conn
        .prepare("SELECT name FROM pragma_table_info(?1)")
        .unwrap()
        .query_map([table], |row| row.get::<_, String>(0))
        .unwrap()
        .collect::<Result<Vec<_>, _>>()
        .unwrap();
    columns.sort();
    columns
}

#[test]
fn an_older_database_upgrades_and_its_runs_move_orchard() {
    let db = test_db(SCHEMA_BEFORE_CROSSING);
    let conn = db.conn();
    for (run_id, account, phase) in [
        ("preparing", ACCOUNT, PHASE_WAITING_DENOM_CONFIRMATIONS),
        ("sending", OTHER_ACCOUNT, PHASE_BROADCAST_SCHEDULED),
        ("done", ACCOUNT, PHASE_COMPLETE),
    ] {
        insert_as_an_older_build(&conn, run_id, account, phase);
    }

    ensure_schema(&conn).unwrap();
    ensure_schema(&conn).unwrap();

    for run_id in ["preparing", "sending", "done"] {
        assert_eq!(run_crossing_with_conn(&conn, run_id), Ok(ORCHARD));
    }
    let run = active_run_over(&conn, ACCOUNT, NET, ORCHARD).unwrap();
    assert_eq!(run.unwrap().run_id, "preparing");
    let run = active_run_over(&conn, OTHER_ACCOUNT, NET, ORCHARD).unwrap();
    assert_eq!(run.unwrap().run_id, "sending");
    let run = latest_completed_run(&conn, ACCOUNT, NET, ORCHARD).unwrap();
    assert_eq!(run.unwrap().run_id, "done");

    let fresh = rusqlite::Connection::open_in_memory().unwrap();
    ensure_schema(&fresh).unwrap();
    for table in [
        RUNS_TABLE,
        PREPARED_NOTES_TABLE,
        PENDING_TXS_TABLE,
        SIGNED_CHILD_PCZTS_TABLE,
        RETAINED_ANCHORS_TABLE,
        STAGES_TABLE,
        STAGE_INPUTS_TABLE,
        STAGE_OUTPUTS_TABLE,
    ] {
        assert_eq!(columns(&conn, table), columns(&fresh, table), "{table}");
    }
}

#[test]
fn a_run_added_after_a_downgrade_moves_orchard() {
    let db = test_db("");
    let conn = db.conn();
    ensure_schema(&conn).unwrap();
    insert_as_an_older_build(&conn, "run", ACCOUNT, PHASE_READY_TO_MIGRATE);
    assert_eq!(run_crossing_with_conn(&conn, "run"), Ok(ORCHARD));
}

/// The iOS background task and the send path can open a wallet before
/// anything has upgraded it. They must find its run and leave it alone.
#[test]
fn reads_of_an_older_database_find_its_run_and_change_nothing() {
    let db = test_db(SCHEMA_BEFORE_CROSSING);
    let conn = db.conn();
    insert_as_an_older_build(&conn, "run", ACCOUNT, PHASE_WAITING_DENOM_CONFIRMATIONS);
    conn.execute_batch(&format!(
        "INSERT INTO vizor_migration_denomination_stages
         (run_id, stage_index, encrypted_base_pczt, encrypted_compact_sigs, encrypted_raw_tx,
          expected_txid_hex, target_height, expiry_height, fee_zatoshi, status)
         VALUES ('run', 0, 'x', 'x', 'x', '{stage}', 10, 100, 80000, 'broadcasted');
         INSERT INTO vizor_migration_denomination_stage_inputs
         (run_id, stage_index, input_order, txid_hex, output_index, value_zatoshi, note_version)
         VALUES ('run', 0, 0, '{input}', 3, 195000, 2);",
        stage = "22".repeat(32),
        input = "33".repeat(32),
    ))
    .unwrap();
    let before = contents(&conn);

    assert_eq!(
        observable_denomination_transaction_ids(&db.path, ACCOUNT, NET, "run").unwrap(),
        ["22".repeat(32)]
    );
    let preparation = migration_preparation_snapshot_read_only(&db.path, ACCOUNT, NET, "run")
        .unwrap()
        .unwrap();
    assert_eq!(preparation.phase, PHASE_WAITING_DENOM_CONFIRMATIONS);
    assert_eq!(preparation.total_stage_count, 1);

    assert_eq!(run_crossing(&db.path, "run"), Ok(ORCHARD));
    for run in [
        active_migration_run(&db.path, ACCOUNT, NET).unwrap(),
        active_migration_run_over(&db.path, ACCOUNT, NET, ORCHARD).unwrap(),
    ] {
        assert_eq!(run.unwrap().run_id, "run");
    }
    assert!(migration_reserves_orchard_inputs(&db.path, ACCOUNT, NET).unwrap());
    assert_eq!(
        locked_migration_note_refs(&db.path, ACCOUNT).unwrap().len(),
        1
    );
    assert_eq!(contents(&conn), before);

    conn.execute(
        "UPDATE vizor_migration_runs SET phase = ?1, proof_retry_height = 7",
        [PHASE_READY_TO_MIGRATE],
    )
    .unwrap();
    let before = contents(&conn);
    let proof = migration_proof_snapshot_read_only(&db.path, ACCOUNT, NET, "run")
        .unwrap()
        .unwrap();
    assert_eq!(proof.next_proof_height, Some(7));
    assert_eq!(contents(&conn), before);
}

#[test]
fn an_account_has_one_run_in_progress_across_crossings() {
    for (first, second) in [(ORCHARD, SAPLING), (SAPLING, ORCHARD)] {
        let db = test_db("");
        let run_id = db.create(ACCOUNT, first).unwrap();
        let active = already_active_message(&run_id);
        assert_eq!(run_crossing(&db.path, &run_id), Ok(first));

        assert_eq!(db.create(ACCOUNT, first), Err(active.clone()));
        assert_eq!(db.create(ACCOUNT, second), Err(active.clone()));
        assert_eq!(
            create_or_resume_private_migration_draft(
                &db.path,
                ACCOUNT,
                NET,
                &[100_000],
                &[],
                PreparationTimingPolicy::Immediate,
            ),
            Err(active.clone())
        );
        // The rule holds in the insert itself, however the caller checked.
        let conn = db.conn();
        let tx = conn.unchecked_transaction().unwrap();
        let inserted = insert_run_with_tx(
            &tx,
            NewRun {
                run_id: "second",
                account_uuid: &ACCOUNT.to_uppercase(),
                network: NET,
                crossing: second,
                db_path: &db.path,
                phase: PHASE_READY_TO_MIGRATE,
                target_values_json: "[100000]",
                timing_policy: MigrationTimingPolicy::Standard,
                schedule_json: "[]",
                preparation_timing_policy: PreparationTimingPolicy::Immediate,
            },
        );
        assert_eq!(inserted, Err(active));
        drop(tx);
        let runs: u32 = conn
            .query_row("SELECT COUNT(*) FROM vizor_migration_runs", [], |row| {
                row.get(0)
            })
            .unwrap();
        assert_eq!(runs, 1);

        db.create(OTHER_ACCOUNT, second).unwrap();
        mark_run_phase(&db.path, &run_id, PHASE_COMPLETE, None).unwrap();
        db.create(ACCOUNT, second).unwrap();
    }
}

#[test]
fn a_run_over_another_crossing_is_not_mistaken_for_an_orchard_run() {
    let db = test_db("");
    let run_id = db.create(ACCOUNT, SAPLING).unwrap();

    // Orchard funds stay spendable, and Orchard's status shows no run.
    assert!(!migration_reserves_orchard_inputs(&db.path, ACCOUNT, NET).unwrap());
    let status = migration_status(&db.path, NET, ACCOUNT, 0, 1, 0, 0).unwrap();
    assert_eq!(status.active_run_id, None);
    assert_eq!(status.phase, PHASE_WAITING_FOR_SPENDABLE_ORCHARD);
    assert_eq!(
        active_migration_run_over(&db.path, ACCOUNT, NET, ORCHARD).unwrap_err(),
        already_active_message(&run_id)
    );
    let status =
        migration_status_over(SAPLING, &db.path, NET, ACCOUNT, 0, 1, 0, 0, Some(0)).unwrap();
    assert_eq!(status.active_run_id.as_deref(), Some(run_id.as_str()));

    // Its receipt belongs to its own crossing too.
    mark_run_phase(&db.path, &run_id, PHASE_COMPLETE, None).unwrap();
    let conn = db.conn();
    assert!(latest_run(&conn, ACCOUNT, NET, ORCHARD).unwrap().is_none());
    assert!(latest_completed_run(&conn, ACCOUNT, NET, ORCHARD)
        .unwrap()
        .is_none());
    let run = latest_completed_run(&conn, ACCOUNT, NET, SAPLING).unwrap();
    assert_eq!(run.unwrap().run_id, run_id);
}

/// An Orchard run that ended although the network took its transaction keeps
/// its funds reserved, and resumes only once the account is free.
#[test]
fn a_newer_run_neither_hides_nor_doubles_a_recoverable_orchard_run() {
    let db = test_db("");
    let conn = db.conn();
    ensure_schema(&conn).unwrap();
    insert_as_an_older_build(&conn, "ended", ACCOUNT, PHASE_FAILED_TERMINAL);
    conn.execute_batch(&format!(
        "UPDATE vizor_migration_runs
         SET last_error = 'Broadcast rejected: transaction is already in state (code -25)';
         INSERT INTO vizor_migration_pending_txs
         (run_id, txid_hex, part_index, encrypted_raw_tx, target_height, expiry_height,
          value_zatoshi, fee_zatoshi, selected_note_txid, selected_note_output_index,
          selected_note_value, scheduled_at_ms, scheduled_height, status, metadata_json)
         VALUES ('ended', '{}', 0, 'x', 10, 100, 100000, 15000, '{}', 0, 115000, 1, 20,
                 'scheduled', '{{}}');
         INSERT INTO vizor_migration_runs
         (run_id, account_uuid, network, db_fingerprint, phase, created_at_ms, updated_at_ms,
          target_values_json, crossing)
         VALUES ('newer', '{ACCOUNT}', 'test', 'wallet.db', 'ready_to_migrate', 2, 2,
                 '[100000]', 'sapling_to_ironwood');",
        "22".repeat(32),
        "11".repeat(32),
    ))
    .unwrap();

    recover_latest_idempotent_broadcast_failure(&conn, ACCOUNT, NET).unwrap();
    assert_eq!(run_phase(&db.path, "ended").unwrap(), PHASE_FAILED_TERMINAL);
    assert!(migration_reserves_orchard_inputs(&db.path, ACCOUNT, NET).unwrap());

    mark_run_phase(&db.path, "newer", PHASE_COMPLETE, None).unwrap();
    recover_latest_idempotent_broadcast_failure(&conn, ACCOUNT, NET).unwrap();
    assert_eq!(
        run_phase(&db.path, "ended").unwrap(),
        PHASE_BROADCAST_SCHEDULED
    );
}

#[test]
fn an_unknown_crossing_is_an_error_and_never_read_as_orchard() {
    let db = test_db("");
    let run_id = db.create(ACCOUNT, ORCHARD).unwrap();
    db.conn()
        .execute(
            "UPDATE vizor_migration_runs SET crossing = 'ironwood_to_somewhere'",
            [],
        )
        .unwrap();
    assert!(run_crossing(&db.path, &run_id).is_err());
    assert!(active_migration_run_over(&db.path, ACCOUNT, NET, ORCHARD).is_err());
    assert!(migration_reserves_orchard_inputs(&db.path, ACCOUNT, NET).is_err());
    // It still holds the account's one place.
    assert!(db.create(ACCOUNT, ORCHARD).is_err());
}

#[test]
fn a_crossing_without_a_preparation_stage_starts_ready_to_migrate() {
    let db = test_db("");
    let run_id = db.create(ACCOUNT, SAPLING).unwrap();
    assert_eq!(
        run_phase(&db.path, &run_id).unwrap(),
        PHASE_READY_TO_MIGRATE
    );

    let stage = DenominationStageInsert {
        stage_index: 0,
        base_pczt: vec![1],
        sigs: Vec::new(),
        raw_tx: Some(vec![1]),
        expected_txid_hex: "22".repeat(32),
        target_height: 10,
        scheduled_height: 10,
        expiry_height: 100,
        fee_zatoshi: 80_000,
        status: DenominationStageStatus::Pending,
        inputs: Vec::new(),
        outputs: Vec::new(),
    };
    let refused = create_run(
        SAPLING,
        &db.path,
        OTHER_ACCOUNT,
        NET,
        &plan(),
        &[note()],
        Vec::new(),
        vec![stage],
        None,
        PreparationTimingPolicy::Immediate,
        b"password",
        "AQIDBAUGBwgJCgsMDQ4PEA==",
    );
    assert!(refused.unwrap_err().contains("no preparation stage"));
}
