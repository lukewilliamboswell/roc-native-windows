//! The OS SQLite, `winsqlite3.dll`, loaded on demand.
//!
//! Windows 10 and later ship SQLite in System32, so the host links no C
//! library and bundles nothing; a process that never records never loads
//! it. Wine lacks the DLL, so loading is fallible and the observatory
//! reports why it is not recording. The functions are bound with
//! `GetProcAddress` as `extern "system"`: x64 and arm64 have one calling
//! convention, and x86 `winsqlite3` exports are `__stdcall`.

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::path::Path;
use std::sync::OnceLock;
use windows_sys::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};

pub(crate) const OK: c_int = 0;
pub(crate) const ROW: c_int = 100;
pub(crate) const DONE: c_int = 101;
pub(crate) const OPEN_READONLY: c_int = 0x1;
pub(crate) const OPEN_READWRITE: c_int = 0x2;
pub(crate) const OPEN_CREATE: c_int = 0x4;
pub(crate) const OPEN_FULLMUTEX: c_int = 0x1_0000;
/// `SQLITE_TRANSIENT`: SQLite copies bound text before the call returns.
const TRANSIENT: isize = -1;

type Raw = *mut c_void;
type Farproc = unsafe extern "system" fn() -> isize;

type OpenV2Fn = unsafe extern "system" fn(*const c_char, *mut Raw, c_int, *const c_char) -> c_int;
type CloseV2Fn = unsafe extern "system" fn(Raw) -> c_int;
type ExecFn = unsafe extern "system" fn(Raw, *const c_char, *const c_void, Raw, *mut Raw) -> c_int;
type PrepareV2Fn =
    unsafe extern "system" fn(Raw, *const c_char, c_int, *mut Raw, *mut *const c_char) -> c_int;
type StepFn = unsafe extern "system" fn(Raw) -> c_int;
type ResetFn = unsafe extern "system" fn(Raw) -> c_int;
type FinalizeFn = unsafe extern "system" fn(Raw) -> c_int;
type BindInt64Fn = unsafe extern "system" fn(Raw, c_int, i64) -> c_int;
type BindDoubleFn = unsafe extern "system" fn(Raw, c_int, f64) -> c_int;
type BindTextFn = unsafe extern "system" fn(Raw, c_int, *const c_char, c_int, isize) -> c_int;
type BindNullFn = unsafe extern "system" fn(Raw, c_int) -> c_int;
type ColumnInt64Fn = unsafe extern "system" fn(Raw, c_int) -> i64;
type ColumnTextFn = unsafe extern "system" fn(Raw, c_int) -> *const u8;
type ColumnBytesFn = unsafe extern "system" fn(Raw, c_int) -> c_int;
type ColumnTypeFn = unsafe extern "system" fn(Raw, c_int) -> c_int;
type ErrmsgFn = unsafe extern "system" fn(Raw) -> *const c_char;
type BusyTimeoutFn = unsafe extern "system" fn(Raw, c_int) -> c_int;
type LastInsertRowidFn = unsafe extern "system" fn(Raw) -> i64;

type Authorizer = unsafe extern "system" fn(
    Raw,
    c_int,
    *const c_char,
    *const c_char,
    *const c_char,
    *const c_char,
) -> c_int;
type BindBlob64Fn = unsafe extern "system" fn(Raw, c_int, *const c_void, u64, isize) -> c_int;
type BindParameterCountFn = unsafe extern "system" fn(Raw) -> c_int;
type ColumnCountFn = unsafe extern "system" fn(Raw) -> c_int;
type ColumnNameFn = unsafe extern "system" fn(Raw, c_int) -> *const c_char;
type ColumnBlobFn = unsafe extern "system" fn(Raw, c_int) -> *const c_void;
type ColumnDoubleFn = unsafe extern "system" fn(Raw, c_int) -> f64;
type ChangesFn = unsafe extern "system" fn(Raw) -> c_int;
type TotalChangesFn = unsafe extern "system" fn(Raw) -> c_int;
type GetAutocommitFn = unsafe extern "system" fn(Raw) -> c_int;
type InterruptFn = unsafe extern "system" fn(Raw);
type StmtReadonlyFn = unsafe extern "system" fn(Raw) -> c_int;
type SetAuthorizerFn = unsafe extern "system" fn(Raw, Option<Authorizer>, Raw) -> c_int;
type ProgressHandlerFn =
    unsafe extern "system" fn(Raw, c_int, unsafe extern "system" fn(Raw) -> c_int, Raw);
type LimitFn = unsafe extern "system" fn(Raw, c_int, c_int) -> c_int;

/// Shared by the recorder and opt-in worker databases.
struct Api {
    bind_blob64: BindBlob64Fn,
    bind_parameter_count: BindParameterCountFn,
    column_count: ColumnCountFn,
    column_name: ColumnNameFn,
    column_blob: ColumnBlobFn,
    column_double: ColumnDoubleFn,
    changes: ChangesFn,
    total_changes: TotalChangesFn,
    get_autocommit: GetAutocommitFn,
    interrupt: InterruptFn,
    stmt_readonly: StmtReadonlyFn,
    set_authorizer: SetAuthorizerFn,
    progress_handler: ProgressHandlerFn,
    limit: LimitFn,

    open_v2: OpenV2Fn,
    close_v2: CloseV2Fn,
    exec: ExecFn,
    prepare_v2: PrepareV2Fn,
    step: StepFn,
    reset: ResetFn,
    finalize: FinalizeFn,
    bind_int64: BindInt64Fn,
    bind_double: BindDoubleFn,
    bind_text: BindTextFn,
    bind_null: BindNullFn,
    column_int64: ColumnInt64Fn,
    column_text: ColumnTextFn,
    column_bytes: ColumnBytesFn,
    column_type: ColumnTypeFn,
    errmsg: ErrmsgFn,
    busy_timeout: BusyTimeoutFn,
    last_insert_rowid: LastInsertRowidFn,
}

/// Load `winsqlite3.dll` once per process. The module is never freed, so
/// the function pointers stay valid for the process lifetime.
fn api() -> Result<&'static Api, String> {
    static API: OnceLock<Result<Api, String>> = OnceLock::new();
    API.get_or_init(load).as_ref().map_err(Clone::clone)
}

/// Whether the OS SQLite can be loaded here.
pub(crate) fn available() -> Result<(), String> {
    api().map(|_| ())
}

fn load() -> Result<Api, String> {
    let name: Vec<u16> = "winsqlite3.dll\0".encode_utf16().collect();
    // SAFETY: The name is NUL-terminated, and System32-only search keeps a
    // DLL beside the executable from standing in for the OS one.
    let module = unsafe {
        LoadLibraryExW(
            name.as_ptr(),
            std::ptr::null_mut(),
            LOAD_LIBRARY_SEARCH_SYSTEM32,
        )
    };
    if module.is_null() {
        return Err(format!(
            "winsqlite3.dll is not available: {}",
            std::io::Error::last_os_error()
        ));
    }
    macro_rules! bind {
        ($name:literal as $ty:ty) => {{
            // SAFETY: The module is loaded and the name NUL-terminated.
            let found = unsafe { GetProcAddress(module, concat!($name, "\0").as_ptr()) };
            let Some(found) = found else {
                return Err(concat!("winsqlite3.dll lacks ", $name).into());
            };
            // SAFETY: The export has the signature SQLite documents, which
            // the field this is assigned to declares.
            unsafe { std::mem::transmute::<Farproc, $ty>(found) }
        }};
    }
    Ok(Api {
        bind_blob64: bind!("sqlite3_bind_blob64" as BindBlob64Fn),
        bind_parameter_count: bind!("sqlite3_bind_parameter_count" as BindParameterCountFn),
        column_count: bind!("sqlite3_column_count" as ColumnCountFn),
        column_name: bind!("sqlite3_column_name" as ColumnNameFn),
        column_blob: bind!("sqlite3_column_blob" as ColumnBlobFn),
        column_double: bind!("sqlite3_column_double" as ColumnDoubleFn),
        changes: bind!("sqlite3_changes" as ChangesFn),
        total_changes: bind!("sqlite3_total_changes" as TotalChangesFn),
        get_autocommit: bind!("sqlite3_get_autocommit" as GetAutocommitFn),
        interrupt: bind!("sqlite3_interrupt" as InterruptFn),
        stmt_readonly: bind!("sqlite3_stmt_readonly" as StmtReadonlyFn),
        set_authorizer: bind!("sqlite3_set_authorizer" as SetAuthorizerFn),
        progress_handler: bind!("sqlite3_progress_handler" as ProgressHandlerFn),
        limit: bind!("sqlite3_limit" as LimitFn),

        open_v2: bind!("sqlite3_open_v2" as OpenV2Fn),
        close_v2: bind!("sqlite3_close_v2" as CloseV2Fn),
        exec: bind!("sqlite3_exec" as ExecFn),
        prepare_v2: bind!("sqlite3_prepare_v2" as PrepareV2Fn),
        step: bind!("sqlite3_step" as StepFn),
        reset: bind!("sqlite3_reset" as ResetFn),
        finalize: bind!("sqlite3_finalize" as FinalizeFn),
        bind_int64: bind!("sqlite3_bind_int64" as BindInt64Fn),
        bind_double: bind!("sqlite3_bind_double" as BindDoubleFn),
        bind_text: bind!("sqlite3_bind_text" as BindTextFn),
        bind_null: bind!("sqlite3_bind_null" as BindNullFn),
        column_int64: bind!("sqlite3_column_int64" as ColumnInt64Fn),
        column_text: bind!("sqlite3_column_text" as ColumnTextFn),
        column_bytes: bind!("sqlite3_column_bytes" as ColumnBytesFn),
        column_type: bind!("sqlite3_column_type" as ColumnTypeFn),
        errmsg: bind!("sqlite3_errmsg" as ErrmsgFn),
        busy_timeout: bind!("sqlite3_busy_timeout" as BusyTimeoutFn),
        last_insert_rowid: bind!("sqlite3_last_insert_rowid" as LastInsertRowidFn),
    })
}

/// An open connection. Used from one thread at a time.
pub(crate) struct Db {
    raw: Raw,
    api: &'static Api,
}

impl Db {
    /// Open an existing file. The observatory creates the file itself
    /// first (`create_new`), so a capture never overwrites another.
    pub(crate) fn open(path: &Path, flags: c_int) -> Result<Db, String> {
        let api = api()?;
        let text = path
            .to_str()
            .ok_or_else(|| format!("{} is not valid Unicode", path.display()))?;
        let name = CString::new(text).map_err(|_| "the path contains NUL".to_string())?;
        let mut raw = std::ptr::null_mut();
        // SAFETY: The name is NUL-terminated and raw is a live out pointer.
        let code = unsafe { (api.open_v2)(name.as_ptr(), &mut raw, flags, std::ptr::null()) };
        let db = Db { raw, api };
        if code != OK {
            return Err(format!("open {}: {}", path.display(), db.error()));
        }
        Ok(db)
    }

    fn error(&self) -> String {
        if self.raw.is_null() {
            return "out of memory".into();
        }
        // SAFETY: The connection is open; errmsg returns a NUL-terminated
        // string owned by it, copied out here.
        unsafe { CStr::from_ptr((self.api.errmsg)(self.raw)) }
            .to_string_lossy()
            .into_owned()
    }

    /// Run one or more statements that return no rows the caller needs.
    pub(crate) fn exec(&self, sql: &str) -> Result<(), String> {
        let text = CString::new(sql).map_err(|_| "SQL contains NUL".to_string())?;
        // SAFETY: The connection is open and the SQL NUL-terminated; no
        // callback or error out pointer is passed.
        let code = unsafe {
            (self.api.exec)(
                self.raw,
                text.as_ptr(),
                std::ptr::null(),
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            )
        };
        if code != OK {
            return Err(format!("{}: {}", first_line(sql), self.error()));
        }
        Ok(())
    }

    pub(crate) fn prepare(&self, sql: &str) -> Result<Stmt, String> {
        self.prepare_one(sql).map(|(statement, _)| statement)
    }

    fn prepare_one<'a>(&self, sql: &'a str) -> Result<(Stmt, &'a str), String> {
        let mut tail = std::ptr::null();
        let len = c_int::try_from(sql.len()).map_err(|_| "SQL too long".to_string())?;
        let mut raw = std::ptr::null_mut();
        // SAFETY: The SQL pointer and length describe a live string, and
        // raw is a live out pointer.
        let code = unsafe {
            (self.api.prepare_v2)(self.raw, sql.as_ptr().cast(), len, &mut raw, &mut tail)
        };
        if code != OK || raw.is_null() {
            return Err(format!("prepare {}: {}", first_line(sql), self.error()));
        }
        // SAFETY: prepare_v2 returns a pointer into the supplied SQL.
        let used = unsafe { tail.cast::<u8>().offset_from(sql.as_ptr()) } as usize;
        Ok((
            Stmt {
                raw,
                db: self.raw,
                api: self.api,
            },
            &sql[used..],
        ))
    }

    pub(crate) fn busy_timeout(&self, ms: i32) {
        // SAFETY: The connection is open.
        unsafe { (self.api.busy_timeout)(self.raw, ms) };
    }

    pub(crate) fn last_insert_rowid(&self) -> i64 {
        // SAFETY: The connection is open.
        unsafe { (self.api.last_insert_rowid)(self.raw) }
    }

    /// The first column of the first row of `sql`, as an integer.
    pub(crate) fn query_i64(&self, sql: &str) -> Result<Option<i64>, String> {
        let mut stmt = self.prepare(sql)?;
        Ok(if stmt.step()? {
            Some(stmt.column_i64(0))
        } else {
            None
        })
    }

    /// Every row of `sql`, each column as text (NULL as `None`).
    pub(crate) fn query_rows(
        &self,
        sql: &str,
        columns: usize,
    ) -> Result<Vec<Vec<Option<String>>>, String> {
        let mut stmt = self.prepare(sql)?;
        let mut rows = Vec::new();
        while stmt.step()? {
            rows.push((0..columns).map(|i| stmt.column_text(i)).collect());
        }
        Ok(rows)
    }
}

impl Drop for Db {
    fn drop(&mut self) {
        if !self.raw.is_null() {
            // SAFETY: The connection is open and closed once; close_v2
            // defers the close until any remaining statements finalize.
            unsafe { (self.api.close_v2)(self.raw) };
        }
    }
}

/// A prepared statement. It holds the connection's raw handle rather than
/// borrowing the `Db`, so the writer can keep both in one struct; it must
/// be dropped before or with its `Db` (`close_v2` tolerates either order).
pub(crate) struct Stmt {
    raw: Raw,
    db: Raw,
    api: &'static Api,
}

impl Stmt {
    fn error(&self) -> String {
        // SAFETY: The connection outlives its statements; see the type.
        unsafe { CStr::from_ptr((self.api.errmsg)(self.db)) }
            .to_string_lossy()
            .into_owned()
    }

    fn check(&self, code: c_int) -> Result<(), String> {
        if code == OK {
            Ok(())
        } else {
            Err(format!("bind: {}", self.error()))
        }
    }

    /// Bind 1-based parameter `index`.
    pub(crate) fn bind_i64(&mut self, index: usize, value: i64) -> Result<(), String> {
        // SAFETY: The statement is live; SQLite range-checks the index.
        let code = unsafe { (self.api.bind_int64)(self.raw, index as c_int, value) };
        self.check(code)
    }

    pub(crate) fn bind_f64(&mut self, index: usize, value: f64) -> Result<(), String> {
        // SAFETY: As for bind_i64.
        let code = unsafe { (self.api.bind_double)(self.raw, index as c_int, value) };
        self.check(code)
    }

    pub(crate) fn bind_text(&mut self, index: usize, value: &str) -> Result<(), String> {
        let len = c_int::try_from(value.len()).map_err(|_| "text too long".to_string())?;
        // SAFETY: The pointer and length describe a live string, which
        // SQLite copies (TRANSIENT) before returning.
        let code = unsafe {
            (self.api.bind_text)(
                self.raw,
                index as c_int,
                value.as_ptr().cast(),
                len,
                TRANSIENT,
            )
        };
        self.check(code)
    }

    pub(crate) fn bind_null(&mut self, index: usize) -> Result<(), String> {
        // SAFETY: As for bind_i64.
        let code = unsafe { (self.api.bind_null)(self.raw, index as c_int) };
        self.check(code)
    }

    pub(crate) fn bind_opt_i64(&mut self, index: usize, value: Option<i64>) -> Result<(), String> {
        match value {
            Some(value) => self.bind_i64(index, value),
            None => self.bind_null(index),
        }
    }

    pub(crate) fn bind_opt_text(
        &mut self,
        index: usize,
        value: Option<&str>,
    ) -> Result<(), String> {
        match value {
            Some(value) => self.bind_text(index, value),
            None => self.bind_null(index),
        }
    }

    /// Advance: `true` when a row is ready to read, `false` when done.
    pub(crate) fn step(&mut self) -> Result<bool, String> {
        // SAFETY: The statement is live.
        match unsafe { (self.api.step)(self.raw) } {
            ROW => Ok(true),
            DONE => Ok(false),
            _ => {
                // The step error is reported by reset (and errmsg).
                // SAFETY: The statement is live.
                unsafe { (self.api.reset)(self.raw) };
                Err(self.error())
            }
        }
    }

    /// Run a statement that returns no rows, then reset it for reuse.
    pub(crate) fn run(&mut self) -> Result<(), String> {
        let result = self.step().map(|_| ());
        // SAFETY: The statement is live.
        unsafe { (self.api.reset)(self.raw) };
        result
    }

    pub(crate) fn column_i64(&self, index: usize) -> i64 {
        // SAFETY: The statement is on a row; SQLite range-checks the index.
        unsafe { (self.api.column_int64)(self.raw, index as c_int) }
    }

    pub(crate) fn column_text(&self, index: usize) -> Option<String> {
        const NULL: c_int = 5;
        // SAFETY: The statement is on a row. column_text returns a buffer
        // of column_bytes bytes owned by the statement until the next
        // step, copied out here.
        unsafe {
            if (self.api.column_type)(self.raw, index as c_int) == NULL {
                return None;
            }
            let text = (self.api.column_text)(self.raw, index as c_int);
            let len = (self.api.column_bytes)(self.raw, index as c_int);
            if text.is_null() {
                return Some(String::new());
            }
            let bytes = std::slice::from_raw_parts(text, len.max(0) as usize);
            Some(String::from_utf8_lossy(bytes).into_owned())
        }
    }
}

impl Drop for Stmt {
    fn drop(&mut self) {
        // SAFETY: The statement is live and finalized once.
        unsafe { (self.api.finalize)(self.raw) };
    }
}

mod worker;
pub(crate) use worker::{Connection, Value};

fn first_line(sql: &str) -> &str {
    sql.trim_start().lines().next().unwrap_or("")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn binds_and_reads_back() {
        if let Err(error) = available() {
            eprintln!("skipping: {error}");
            return;
        }
        let db = Db::open(Path::new(":memory:"), OPEN_READWRITE | OPEN_CREATE).unwrap();
        db.exec("CREATE TABLE t (a INTEGER, b REAL, c TEXT, d TEXT)")
            .unwrap();
        let mut insert = db.prepare("INSERT INTO t VALUES (?1, ?2, ?3, ?4)").unwrap();
        insert.bind_i64(1, -5).unwrap();
        insert.bind_f64(2, 1.5).unwrap();
        insert.bind_text(3, "h\u{e9}llo").unwrap();
        insert.bind_null(4).unwrap();
        insert.run().unwrap();
        assert_eq!(db.last_insert_rowid(), 1);
        let rows = db.query_rows("SELECT a, b, c, d FROM t", 4).unwrap();
        assert_eq!(
            rows,
            vec![vec![
                Some("-5".into()),
                Some("1.5".into()),
                Some("h\u{e9}llo".into()),
                None
            ]]
        );
        assert!(db.exec("SELECT * FROM missing").is_err());
        assert!(db.prepare("NOT SQL").is_err());
    }
}
