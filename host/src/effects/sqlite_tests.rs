use super::*;
use crate::effects::arena::Region;
use preempt::{BudgetGate, JobBody, JobOutcome, StopCause, WorkerPool, WorkerPoolConfig};
use std::time::Duration;

fn memory() -> Connection {
    Connection::open(Path::new(":memory:"), false, progress).unwrap()
}

fn number(db: &mut Connection, sql: &str) -> i64 {
    db.query(
        sql,
        &[],
        1,
        0,
        |_| Ok(0),
        |out, row| {
            let [Value::Int(n)] = row else {
                panic!("expected one integer, got {row:?}");
            };
            *out = *n;
            Ok(true)
        },
    )
    .unwrap()
    .0
}

#[test]
fn grant_and_context_precede_file_access() {
    let grants = crate::grants::run_pass(|| vec![roc_windows_register_sqlite()]).unwrap();
    assert!(grants.has(Feature::Sqlite));
    assert_eq!(Feature::Sqlite as u8, 52);
    assert!(matches!(open(&[1]), Err(Failure::Code(253))));
    for context in [
        host_policy::context::Context::PageTurn,
        host_policy::context::Context::Preparation,
    ] {
        let _guard = crate::context::stand_in(context);
        let result = roc_sqlite_open(RocList::EMPTY);
        assert_eq!(result.bytes(), &[254]);
        // SAFETY: The caller owns the returned reference.
        unsafe { result.release_bytes() };
    }
}

#[test]
fn round_trip_every_storage_class_and_row_limit() {
    let mut db = memory();
    let mut query = vec![0];
    query.extend(1u32.to_le_bytes());
    query.extend(0u64.to_le_bytes());
    put_str(&mut query, "SELECT ?1 a, ?2 b, ?3 c, ?4 d, ?5 e, ?6 f");
    let values = [
        Value::Null,
        Value::Int(i64::MIN),
        Value::Real(-0.5),
        Value::Text("a\0σ"),
        Value::Blob(&[1, 0, 255]),
        Value::Blob(&[]),
    ];
    append_row(&mut query, &values).unwrap();
    let mut expected = columns(&["a", "b", "c", "d", "e", "f"].map(String::from)).unwrap();
    append_row(&mut expected, &values).unwrap();
    assert_eq!(run(&mut db, &query).unwrap(), expected);
    let (page, truncated) = db
        .query(
            "SELECT 1 UNION ALL SELECT 2",
            &[],
            1,
            1,
            columns,
            append_row,
        )
        .unwrap();
    assert!(!truncated);
    assert!(page.ends_with(&2i64.to_le_bytes()));
    for (cap, truncated) in [(0, true), (1, true), (2, false), (3, false)] {
        let (out, more) = db
            .query(
                "SELECT 1 UNION ALL SELECT 2",
                &[],
                cap,
                0,
                columns,
                append_row,
            )
            .unwrap();
        assert_eq!(more, truncated);
        assert_eq!(out.len(), 11 + 9 * cap.min(2) as usize);
    }
}

#[test]
fn reject_authority_changes_and_partial_execution() {
    let mut db = memory();
    for sql in [
        "ATTACH ':memory:' AS other",
        "VACUUM INTO 'escape.db'",
        "SELECT load_extension('x')",
        "PRAGMA foreign_keys=OFF",
        "PRAGMA writable_schema=ON",
        "PRAGMA temp_store_directory='.'",
        "PRAGMA query_only=OFF",
        "BEGIN",
        "SAVEPOINT x",
        "COMMIT",
        "ROLLBACK",
        "CREATE TABLE leaked(x); SELECT 2",
        "SELECT 1\0; SELECT 2",
        "SELECT ?1",
        "",
        "SELECT 1",
    ] {
        assert!(db.execute(sql, &[]).is_err(), "{sql}");
    }
    assert_eq!(number(&mut db, "SELECT count(*) FROM sqlite_master"), 0);
    assert_eq!(number(&mut db, "PRAGMA foreign_keys"), 1);
    assert!(
        db.query("CREATE TABLE unintended(x)", &[], 5, 0, columns, append_row)
            .is_err()
    );
}

#[test]
fn transactions_rollback_user_errors_and_deferred_constraint_failures() {
    let mut db = memory();
    db.execute("CREATE TABLE parent(id INTEGER PRIMARY KEY)", &[])
        .unwrap();
    db.execute(
        "CREATE TABLE child(parent_id REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED)",
        &[],
    )
    .unwrap();
    db.begin().unwrap();
    assert!(db.begin().is_err());
    assert_eq!(
        db.execute("INSERT INTO parent VALUES (?1)", &[Value::Int(42)])
            .unwrap(),
        (1, 42)
    );
    db.finish(false).unwrap();
    assert_eq!(number(&mut db, "SELECT count(*) FROM parent"), 0);
    db.begin().unwrap();
    db.execute("INSERT INTO child VALUES (1)", &[]).unwrap();
    assert!(db.finish(true).is_err());
    assert_eq!(number(&mut db, "SELECT count(*) FROM child"), 0);
    db.begin().unwrap();
    db.execute("INSERT INTO parent VALUES (1)", &[]).unwrap();
    db.finish(true).unwrap();
    assert_eq!(number(&mut db, "SELECT count(*) FROM parent"), 1);
    db.begin().unwrap();
    assert!(
        db.execute("INSERT OR ROLLBACK INTO parent VALUES (1)", &[])
            .is_err()
    );
    assert!(db.execute("INSERT INTO parent VALUES (2)", &[]).is_err());
    assert!(db.finish(true).is_err());
    assert_eq!(number(&mut db, "SELECT count(*) FROM parent"), 1);
}

#[test]
fn guard_disk_names_and_reopen_readonly() {
    for name in [
        "",
        "..",
        "../db",
        "NUL.db",
        "db:stream",
        r"C:\outside",
        "name.",
    ] {
        assert!(matches!(check_name(name), Err(Failure::Code(INVALID_NAME))));
    }
    let folder = std::env::temp_dir().join(format!(
        "roc-sqlite-{}-{}",
        std::process::id(),
        crate::observe::next_id()
    ));
    std::fs::create_dir(&folder).unwrap();
    let directory = Directory::open(&folder).unwrap();
    {
        let pin = from_directory(&directory, "sample.db", true).unwrap();
        let mut database = open_disk(pin, false, permit().unwrap()).unwrap();
        let db = &mut database.connection;
        db.execute("CREATE TABLE messages(body TEXT)", &[]).unwrap();
        db.execute("INSERT INTO messages VALUES (?1)", &[Value::Text("hello")])
            .unwrap();
        assert_eq!(
            number(db, "SELECT count(*) FROM pragma_table_info('messages')"),
            1
        );
        let (bytes, _) = db
            .query(
                "SELECT journal_mode FROM pragma_journal_mode",
                &[],
                1,
                0,
                columns,
                append_row,
            )
            .unwrap();
        assert!(bytes.ends_with(b"wal"));
    }
    {
        let path = folder.join("sample.db");
        let file = File::open(&path).unwrap();
        let mut database = open_disk(from_file(&file).unwrap(), true, permit().unwrap()).unwrap();
        let db = &mut database.connection;
        assert_eq!(number(db, "PRAGMA query_only"), 1);
        assert_eq!(number(db, "SELECT count(*) FROM messages"), 1);
        assert!(db.execute("DROP TABLE messages", &[]).is_err());
    }
    let path = folder.join("sample.db");
    std::fs::hard_link(&path, folder.join("alias.db")).unwrap();
    assert!(from_directory(&directory, "alias.db", true).is_err());
    drop(directory);
    std::fs::remove_dir_all(&folder).unwrap();
}

struct Scan(mpsc::Sender<()>);
impl JobBody for Scan {
    fn execute(&mut self) {
        preempt::enter_roc();
        preempt::host_call(|| {
            let mut db = memory();
            preempt::interruptible(db.interrupt(), || {
                self.0.send(()).unwrap();
                let error=db.query("WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<1000000000) SELECT sum(i) FROM n",&[],1,0,columns,append_row).unwrap_err();
                assert!(error.contains("interrupted"), "{error}");
            });
        });
    }
}

#[test]
fn stopping_or_timing_out_a_worker_interrupts_a_recursive_scan() {
    let pool = WorkerPool::new(WorkerPoolConfig {
        worker_count: 1,
        region: Some(Region::with_size(64 << 20, false).unwrap()),
        spec_mode: false,
        spec_yield_every_tail: false,
        forced_tier: None,
        slice_ms: 5,
    });
    for (stop, expected) in [
        (StopCause::Cancelled, JobOutcome::Cancelled),
        (StopCause::TimedOut, JobOutcome::Timeout),
    ] {
        let (sender, receiver) = mpsc::channel();
        let handle = pool.submit(
            workers::JobRun::new(),
            Scan(sender),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        receiver.recv_timeout(Duration::from_secs(5)).unwrap();
        std::thread::sleep(Duration::from_millis(25));
        assert!(handle.stop(stop));
        assert_eq!(
            handle.wait_timeout(Duration::from_secs(2)).unwrap().outcome,
            Some(expected)
        );
    }
}
