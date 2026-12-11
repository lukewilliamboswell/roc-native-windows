//! Windows SQLite connections exposed to worker tasks.

use super::*;
use std::sync::Arc;

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Value<'a> {
    Null,
    Int(i64),
    Real(f64),
    Text(&'a str),
    Blob(&'a [u8]),
}

// The connection uses FULLMUTEX. Only Connection can run SQL. Its interrupt
// callback holds the other reference until the worker clears the stop hook.
struct Shared(Db);

// SAFETY: No statement survives a call. A connection moves only between calls.
unsafe impl Send for Shared {}
// SAFETY: Only sqlite3_interrupt can run concurrently with a statement.
// It needs no connection lock and Arc keeps the database open until it returns.
unsafe impl Sync for Shared {}

pub(crate) struct Connection {
    shared: Arc<Shared>,
    in_transaction: bool,
}

// Raw transaction statements would bypass transaction!. ATTACH (including
// VACUUM INTO) and filesystem settings in PRAGMA escape the file capability.
unsafe extern "system" fn authorize(
    _: Raw,
    action: c_int,
    first: *const c_char,
    second: *const c_char,
    _: *const c_char,
    _: *const c_char,
) -> c_int {
    const PRAGMA: c_int = 19;
    const TRANSACTION: c_int = 22;
    const ATTACH: c_int = 24;
    const DETACH: c_int = 25;
    const FUNCTION: c_int = 31;
    const SAVEPOINT: c_int = 32;
    const DENY: c_int = 1;
    let matches_name = |name: *const c_char, wanted: &[u8]| {
        // SAFETY: SQLite supplies nullable C strings valid during the callback.
        !name.is_null()
            && unsafe { CStr::from_ptr(name) }
                .to_bytes()
                .eq_ignore_ascii_case(wanted)
    };
    match action {
        ATTACH | DETACH | TRANSACTION | SAVEPOINT => DENY,
        FUNCTION if matches_name(second, b"load_extension") => DENY,
        PRAGMA => {
            let metadata: &[&[u8]] = &[
                b"table_info",
                b"table_xinfo",
                b"index_list",
                b"index_info",
                b"index_xinfo",
                b"foreign_key_list",
            ];
            let settings: &[&[u8]] = &[
                b"foreign_keys",
                b"journal_mode",
                b"query_only",
                b"user_version",
                b"schema_version",
                b"page_count",
            ];
            if metadata.iter().any(|name| matches_name(first, name))
                || (second.is_null() && settings.iter().any(|name| matches_name(first, name)))
            {
                OK
            } else {
                DENY
            }
        }
        _ => OK,
    }
}

impl Connection {
    pub(crate) fn open(
        path: &Path,
        read_only: bool,
        stop: unsafe extern "system" fn(Raw) -> c_int,
    ) -> Result<Self, String> {
        let flags = if read_only {
            OPEN_READONLY
        } else {
            OPEN_READWRITE | OPEN_CREATE
        };
        let db = Db::open(path, flags | OPEN_FULLMUTEX)?;
        db.busy_timeout(250);
        // SAFETY: The function is static and reads no user data.
        unsafe {
            (db.api.progress_handler)(db.raw, 1000, stop, std::ptr::null_mut());
            (db.api.limit)(db.raw, 0, 16 << 20); // SQLITE_LIMIT_LENGTH
            (db.api.limit)(db.raw, 1, 1 << 20); // SQLITE_LIMIT_SQL_LENGTH
            (db.api.limit)(db.raw, 9, 32766); // SQLITE_LIMIT_VARIABLE_NUMBER
        }
        db.exec("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY")?;
        if read_only {
            db.exec("PRAGMA query_only=ON")?;
        } else if path != Path::new(":memory:") {
            let mut wal = db.prepare("PRAGMA journal_mode=WAL")?;
            if !wal.step()? || wal.column_text(0).as_deref() != Some("wal") {
                return Err("SQLite could not enable write-ahead logging".into());
            }
        }
        Ok(Self {
            shared: Arc::new(Shared(db)),
            in_transaction: false,
        })
    }

    pub(crate) fn interrupt(&self) -> impl Fn() + Send + 'static + use<> {
        let shared = Arc::clone(&self.shared);
        move || {
            let db = &shared.0;
            // SAFETY: shared remains live until this callback returns.
            unsafe { (db.api.interrupt)(db.raw) };
        }
    }

    fn authorizer(&self, callback: Option<Authorizer>) -> Result<(), String> {
        let db = &self.shared.0;
        // SAFETY: The authorizer function is static and uses no app data.
        if unsafe { (db.api.set_authorizer)(db.raw, callback, std::ptr::null_mut()) } != OK {
            return Err(db.error());
        }
        Ok(())
    }

    pub(crate) fn begin(&mut self) -> Result<(), String> {
        if self.in_transaction {
            return Err("a transaction is already active".into());
        }
        self.authorizer(None)?;
        self.shared.0.exec("BEGIN")?;
        self.in_transaction = true;
        Ok(())
    }

    fn autocommit(&self) -> bool {
        let db = &self.shared.0;
        // SAFETY: No other thread can execute statements on this connection.
        unsafe { (db.api.get_autocommit)(db.raw) != 0 }
    }

    pub(crate) fn finish(&mut self, commit: bool) -> Result<(), String> {
        if !self.in_transaction {
            return Err("no active transaction".into());
        }
        self.authorizer(None)?;
        self.in_transaction = false;
        if self.autocommit() {
            return if commit {
                Err("SQLite already rolled back this transaction".into())
            } else {
                Ok(())
            };
        }
        let db = &self.shared.0;
        if commit {
            match db.exec("COMMIT") {
                Ok(()) => Ok(()),
                Err(error) => {
                    if !self.autocommit() {
                        db.exec("ROLLBACK")?;
                    }
                    Err(error)
                }
            }
        } else {
            db.exec("ROLLBACK")
        }
    }

    fn prepare(&self, sql: &str, params: &[Value<'_>]) -> Result<Stmt, String> {
        if self.in_transaction == self.autocommit() {
            return Err("transaction aborted".into());
        }
        if sql.as_bytes().contains(&0) || sql.trim().is_empty() {
            return Err("expected one non-empty SQL statement without NUL".into());
        }
        self.authorizer(Some(authorize))?;
        let (mut statement, tail) = self.shared.0.prepare_one(sql)?;
        if !tail.trim().is_empty() {
            return Err("pass one SQL statement per call".into());
        }
        // SAFETY: The statement is live.
        let count = unsafe { (statement.api.bind_parameter_count)(statement.raw) } as usize;
        if count != params.len() {
            return Err(format!(
                "expected {count} parameters, received {}",
                params.len()
            ));
        }
        for (offset, value) in params.iter().enumerate() {
            let index = offset + 1;
            match *value {
                Value::Null => statement.bind_null(index)?,
                Value::Int(n) => statement.bind_i64(index, n)?,
                Value::Real(n) => statement.bind_f64(index, n)?,
                Value::Text(text) => statement.bind_text(index, text)?,
                Value::Blob(bytes) => {
                    // SAFETY: TRANSIENT copies the slice before returning.
                    let code = unsafe {
                        (statement.api.bind_blob64)(
                            statement.raw,
                            index as c_int,
                            bytes.as_ptr().cast(),
                            bytes.len() as u64,
                            TRANSIENT,
                        )
                    };
                    statement.check(code)?;
                }
            }
        }
        Ok(statement)
    }

    pub(crate) fn execute(
        &mut self,
        sql: &str,
        params: &[Value<'_>],
    ) -> Result<(u64, i64), String> {
        let mut statement = self.prepare(sql, params)?;
        let db = &self.shared.0;
        // SAFETY: Connection and statement remain open until this call ends.
        if unsafe { (db.api.column_count)(statement.raw) } != 0 {
            return Err("use query! for statements with result columns".into());
        }
        // SAFETY: SQLite preserves changes() for DDL. Check total_changes()
        // to distinguish that case from a write that affected rows.
        let before = unsafe { (db.api.total_changes)(db.raw) };
        statement.step()?;
        // SAFETY: The connection is still open.
        let changed = unsafe {
            if (db.api.total_changes)(db.raw) == before {
                0
            } else {
                (db.api.changes)(db.raw)
            }
        };
        Ok((changed as u64, db.last_insert_rowid()))
    }

    pub(crate) fn query<T>(
        &mut self,
        sql: &str,
        params: &[Value<'_>],
        max_rows: u32,
        mut skip_rows: u64,
        columns: impl FnOnce(&[String]) -> Result<T, String>,
        mut row: impl FnMut(&mut T, &[Value<'_>]) -> Result<bool, String>,
    ) -> Result<(T, bool), String> {
        let mut statement = self.prepare(sql, params)?;
        let api = statement.api;
        // SAFETY: The live statement owns its column names.
        let width = unsafe { (api.column_count)(statement.raw) };
        // SAFETY: Check before stepping to avoid executing a write.
        if width == 0 || unsafe { (api.stmt_readonly)(statement.raw) } == 0 {
            return Err("query! requires a read-only statement with result columns".into());
        }
        // A concurrent schema change can recompile SELECT * on the first step.
        let mut more = statement.step()?;
        // SAFETY: After stepping, use only indices from the current schema.
        let width = unsafe { (api.column_count)(statement.raw) };
        let names = (0..width)
            .map(|i| {
                // SAFETY: SQLite holds this pointer until the next step or finalize.
                unsafe {
                    let name = (api.column_name)(statement.raw, i);
                    if name.is_null() {
                        return Err("could not read column name");
                    }
                    Ok(CStr::from_ptr(name).to_string_lossy().into_owned())
                }
            })
            .collect::<Result<Vec<_>, _>>()?;
        let mut output = columns(&names)?;
        while more && skip_rows > 0 {
            skip_rows -= 1;
            more = statement.step()?;
        }
        let mut count = 0;
        while more && count < max_rows {
            let cells = (0..width)
                .map(|i| statement.value(i))
                .collect::<Result<Vec<_>, _>>()?;
            if !row(&mut output, &cells)? {
                return Ok((output, true));
            }
            count += 1;
            more = statement.step()?;
        }
        Ok((output, more))
    }
}

impl Stmt {
    fn value(&self, i: c_int) -> Result<Value<'_>, String> {
        let api = self.api;
        // SAFETY: Only called for indices of the current row. The caller
        // consumes the borrowed bytes before another step or finalization.
        unsafe {
            match (api.column_type)(self.raw, i) {
                1 => Ok(Value::Int((api.column_int64)(self.raw, i))),
                2 => Ok(Value::Real((api.column_double)(self.raw, i))),
                3 | 4 => {
                    let text = (api.column_type)(self.raw, i) == 3;
                    let ptr = if text {
                        (api.column_text)(self.raw, i)
                    } else {
                        (api.column_blob)(self.raw, i).cast()
                    };
                    let len = (api.column_bytes)(self.raw, i) as usize;
                    let bytes = if !text && len == 0 {
                        &[]
                    } else if ptr.is_null() {
                        return Err("could not read SQLite cell".into());
                    } else {
                        std::slice::from_raw_parts(ptr, len)
                    };
                    if text {
                        Ok(Value::Text(
                            std::str::from_utf8(bytes).map_err(|_| "SQLite text is not UTF-8")?,
                        ))
                    } else {
                        Ok(Value::Blob(bytes))
                    }
                }
                5 => Ok(Value::Null),
                _ => Err("unknown SQLite storage class".into()),
            }
        }
    }
}
