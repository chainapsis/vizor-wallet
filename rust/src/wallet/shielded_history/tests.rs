use super::*;
use rusqlite::{
    hooks::{AuthAction, Authorization},
    params,
};

fn fixture() -> Connection {
    let c = Connection::open_in_memory().unwrap();
    c.execute_batch(
        "CREATE TABLE accounts(id INTEGER PRIMARY KEY,uuid BLOB,name TEXT,birthday_height INTEGER);
        CREATE TABLE transactions(id_tx INTEGER PRIMARY KEY,mined_height INTEGER);
        INSERT INTO accounts VALUES(1,x'01010101010101010101010101010101','software',100);
        INSERT INTO accounts VALUES(2,x'02020202020202020202020202020202','hardware',50);
        INSERT INTO transactions VALUES(1,80);",
    )
    .unwrap();
    for pool in POOLS {
        c.execute_batch(&format!("CREATE TABLE {pool}_received_notes(id INTEGER PRIMARY KEY,transaction_id INTEGER,account_id INTEGER,value INTEGER,nf BLOB,commitment_tree_position INTEGER,one_time_key_id INTEGER);
            CREATE INDEX {pool}_tx ON {pool}_received_notes(transaction_id);")).unwrap();
    }
    c
}
fn note(c: &Connection, pool: &str, id: i64, account: i64, value: i64, position: Option<i64>) {
    c.execute(&format!("INSERT INTO {pool}_received_notes(id,transaction_id,account_id,value,commitment_tree_position) VALUES(?1,1,?2,?3,?4)"),params![id,account,value,position]).unwrap();
}

#[test]
fn legacy_audit_is_once_per_db_and_covers_all_pools_and_accounts() {
    let c = fixture();
    for pool in POOLS {
        note(&c, pool, 1, 1, 10000, None);
        note(&c, pool, 2, 2, 20000, None);
    }
    initialize(&c).unwrap();
    assert_eq!(requests(&c).unwrap().len(), 1);
    assert_eq!(requests(&c).unwrap()[0].height, 80);
    // A second initialization must not read any of the note tables.
    c.authorizer(Some(|ctx: rusqlite::hooks::AuthContext<'_>| {
        match ctx.action {
            AuthAction::Read { table_name, .. } if table_name.ends_with("_received_notes") => {
                Authorization::Deny
            }
            _ => Authorization::Allow,
        }
    }));
    initialize(&c).unwrap();
}

#[test]
fn event_detection_is_atomic_coalesced_and_covers_late_mining() {
    let mut c = fixture();
    initialize(&c).unwrap();
    c.execute(
        "INSERT INTO ext_vizor_balance_cache VALUES(?1,'main',1,'old')",
        [[1u8; 16].as_slice()],
    )
    .unwrap();
    {
        let tx = c.transaction().unwrap();
        note(&tx, "orchard", 1, 1, 12345, None);
        assert!(pending(&tx).unwrap());
        // Simulate a crash before ingestion commits.
    }
    assert!(!pending(&c).unwrap());
    assert_eq!(
        c.query_row("SELECT count(*) FROM ext_vizor_balance_cache", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        1
    );
    for pool in POOLS {
        note(&c, pool, 1, 1, 12345, None);
    }
    assert_eq!(requests(&c).unwrap().len(), 1);
    assert_eq!(
        c.query_row("SELECT count(*) FROM ext_vizor_balance_cache", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        0
    );
    c.execute("UPDATE transactions SET mined_height=60", [])
        .unwrap();
    assert_eq!(requests(&c).unwrap()[0].height, 60);
    c.execute("DELETE FROM ext_vizor_shielded_history_recovery", [])
        .unwrap();
    c.execute("UPDATE transactions SET mined_height=NULL", [])
        .unwrap();
    assert!(!pending(&c).unwrap());
    c.execute("UPDATE transactions SET mined_height=70", [])
        .unwrap();
    assert_eq!(requests(&c).unwrap()[0].height, 70);
    c.execute("DELETE FROM accounts WHERE id=1", []).unwrap();
    assert!(!pending(&c).unwrap());
}

#[test]
fn normal_scanning_and_pending_receipts_create_no_recovery_writes() {
    let c = fixture();
    initialize(&c).unwrap();
    let before = c.total_changes();
    for id in 1..=1000 {
        note(&c, "orchard", id, 1, 10000, Some(id));
    }
    assert_eq!(
        c.total_changes() - before,
        1000,
        "positioned scan outputs have no trigger-side writes"
    );
    note(&c, "sapling", 1, 1, 0, None);
    note(&c, "sapling", 2, 2, 10000, None); // height 80 is after account 2's birthday
    c.execute("UPDATE transactions SET mined_height=NULL", [])
        .unwrap();
    note(&c, "ironwood", 1, 1, 10000, None);
    assert!(!pending(&c).unwrap());
    c.execute("UPDATE ironwood_received_notes SET one_time_key_id=1", [])
        .unwrap();
    c.execute("UPDATE transactions SET mined_height=80", [])
        .unwrap();
    assert!(
        !pending(&c).unwrap(),
        "one-time-key history keeps its own explicit exclusion policy"
    );
}

#[test]
fn recovery_blocks_old_and_queued_display_snapshots() {
    let dir = tempfile::tempdir().unwrap();
    let p = dir.path().join("cache.db");
    let c = fixture();
    c.execute("VACUUM INTO ?1", [p.to_str().unwrap()]).unwrap();
    let c = Connection::open(&p).unwrap();
    initialize(&c).unwrap();
    let uuid = uuid::Uuid::from_bytes([1; 16]).to_string();
    super::super::balance_cache::save(p.to_str().unwrap(), "main", &uuid, "old").unwrap();
    note(&c, "orchard", 1, 1, 10000, None);
    super::super::balance_cache::save(p.to_str().unwrap(), "main", &uuid, "late queued write")
        .unwrap();
    assert_eq!(
        super::super::balance_cache::load(p.to_str().unwrap(), "main", &uuid).unwrap(),
        None
    );
    assert_eq!(
        c.query_row("SELECT count(*) FROM ext_vizor_balance_cache", [], |r| r
            .get::<_, i64>(0))
            .unwrap(),
        0
    );
}

#[test]
fn canonical_shorter_tip_can_finish_recovery_after_reorg() {
    let c = fixture();
    initialize(&c).unwrap();
    note(&c, "orchard", 1, 1, 10000, None);
    c.execute_batch(
        "CREATE TABLE scan_queue(priority INTEGER); INSERT INTO scan_queue VALUES(10);
        UPDATE ext_vizor_shielded_history_recovery SET scan_start=60,recovery_tip=120;
        UPDATE orchard_received_notes SET nf=zeroblob(32),commitment_tree_position=1;",
    )
    .unwrap();
    assert_eq!(finish(&c, 100).unwrap(), HistoryCompletion::Complete);
    assert!(!pending(&c).unwrap());
}
