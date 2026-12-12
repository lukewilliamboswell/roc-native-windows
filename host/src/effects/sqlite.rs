//! Worker-only SQLite effects. Only the host turns capabilities into filenames.

use super::{files, handles, preempt, storage, workers};
use crate::abi::{RocBox, RocList, try_box_worker_handle};
use crate::observe::sqlite::{Connection, Value};
use crate::rooted::{self, Directory};
use crate::wire::{Reader, put_str};
use host_handles::slot::{Destroy, KindSpec, Sharing};
use host_handles::table::KindTable;
use host_handles::token::{Kind, Token};
use host_policy::context::Effect;
use host_policy::grants::Feature;
use std::ffi::{OsStr, c_void};
use std::fs::File;
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, LazyLock, Mutex, OnceLock, mpsc};

const MAX_ROWS: u32 = 100_000;
const MAX_BYTES: usize = 16 << 20;
const MAX_DATABASES: u32 = 256;
const CLOSED: u8 = 48;
const INVALID_NAME: u8 = 216;
const INVALID_FILE: u8 = 217;
const TOO_MANY: u8 = 218;
const ERROR: u8 = 219;

static TABLE: LazyLock<Arc<KindTable<Slot>>> = LazyLock::new(|| {
    let table = Arc::new(KindTable::new(
        KindSpec {
            kind: Kind(84),
            global_cap: MAX_DATABASES,
            per_owner_cap: 32,
            sharing: Sharing::Exclusive,
            resource_byte_cap: 0,
        },
        handles::memory(),
    ));
    handles::heap().register(table.clone());
    table
});

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_sqlite() -> u8 {
    crate::grants::register(Feature::Sqlite, || {
        LazyLock::force(&TABLE);
    })
}

struct Slot {
    boxed: AtomicBool,
    db: Arc<Mutex<Option<Database>>>,
}

struct Database {
    connection: Connection,
    _pin: Option<File>,
    _permit: Permit,
}

// Closing the last connection may checkpoint WAL. Keep that work off the
// shared handle reaper. Each queued close retains its permit, bounding the queue.
static CLOSER: OnceLock<Result<mpsc::Sender<Database>, String>> = OnceLock::new();
static OPEN: AtomicUsize = AtomicUsize::new(0);
struct Permit;
impl Drop for Permit {
    fn drop(&mut self) {
        OPEN.fetch_sub(1, Ordering::Relaxed);
    }
}

impl Destroy for Slot {
    fn destroy(self: Box<Self>) {
        if let Some(Ok(sender)) = CLOSER.get()
            && let Some(db) = self.db.lock().unwrap().take()
        {
            let _ = sender.send(db);
        }
    }
}

fn permit() -> Result<Permit, Failure> {
    if let Err(message) = CLOSER.get_or_init(|| {
        let (sender, receiver) = mpsc::channel();
        std::thread::Builder::new()
            .name("roc-db-close".into())
            .spawn(move || {
                for db in receiver {
                    drop(db);
                }
            })
            .map_err(|e| e.to_string())?;
        Ok(sender)
    }) {
        return Err(Failure::Message(message.clone()));
    }
    OPEN.fetch_update(Ordering::Relaxed, Ordering::Relaxed, |count| {
        (count < MAX_DATABASES as usize).then_some(count + 1)
    })
    .map_err(|_| Failure::Code(TOO_MANY))?;
    Ok(Permit)
}

#[derive(Debug)]
enum Failure {
    Code(u8),
    Message(String),
}
impl From<String> for Failure {
    fn from(value: String) -> Self {
        Self::Message(value)
    }
}
impl From<io::Error> for Failure {
    fn from(error: io::Error) -> Self {
        Self::Message(error.to_string())
    }
}

// Covers a stop racing the start of a statement, before sqlite3_interrupt
// can see a running VM. Long scans also poll the active job every 1,000 ops.
unsafe extern "system" fn progress(_: *mut c_void) -> i32 {
    i32::from(preempt::should_stop())
}

fn check_name(name: &str) -> Result<(), Failure> {
    rooted::checked_name(OsStr::new(name)).map_err(|_| Failure::Code(INVALID_NAME))?;
    Ok(())
}

fn from_directory(directory: &Directory, name: &str, create: bool) -> Result<File, Failure> {
    check_name(name)?;
    let file = directory.pin_database(OsStr::new(name), create)?;
    rooted::single_link(&file)?;
    Ok(file)
}

fn from_file(file: &File) -> Result<File, Failure> {
    let path = files::final_path(file).ok_or(Failure::Code(INVALID_FILE))?;
    let parent = Directory::open(path.parent().ok_or(Failure::Code(INVALID_FILE))?)?;
    let pin = parent.pin_database(path.file_name().ok_or(Failure::Code(INVALID_FILE))?, false)?;
    if rooted::identity(file)? != rooted::identity(&pin)? {
        return Err(Failure::Code(INVALID_FILE));
    }
    Ok(pin)
}

fn open_disk(pin: File, read_only: bool, permit: Permit) -> Result<Database, Failure> {
    let path = files::final_path(&pin).ok_or(Failure::Code(INVALID_FILE))?;
    let parent = Directory::open(path.parent().ok_or(Failure::Code(INVALID_FILE))?)?;
    let name = path.file_name().ok_or(Failure::Code(INVALID_FILE))?;
    if rooted::identity(&parent.read(name)?)? != rooted::identity(&pin)? {
        return Err(Failure::Code(INVALID_FILE));
    }
    // SQLite opens its own sidecars. Reject pre-existing redirects and
    // hard links there just as we do on the main database.
    for suffix in ["-journal", "-wal", "-shm"] {
        let mut sidecar = name.to_owned();
        sidecar.push(suffix);
        match parent.read(&sidecar) {
            Ok(file) => rooted::single_link(&file)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
    }
    let connection = Connection::open(&path, read_only, progress)?;
    Ok(Database {
        connection,
        _pin: Some(pin),
        _permit: permit,
    })
}

fn open(bytes: &[u8]) -> Result<Vec<u8>, Failure> {
    if !crate::grants::sealed().is_some_and(|grants| grants.has(Feature::Sqlite)) {
        return Err(Failure::Code(253));
    }
    let mut reader = Reader::new(bytes);
    let mode = reader.u8()?;
    let permit = permit()?;
    let db = match mode {
        0 => Database {
            connection: Connection::open(Path::new(":memory:"), false, progress)?,
            _pin: None,
            _permit: permit,
        },
        1 => {
            let name = reader.string()?;
            check_name(name)?;
            let directory = storage::Local::databases()?;
            open_disk(
                from_directory(&directory, &format!("{name}.db"), true)?,
                false,
                permit,
            )?
        }
        2 => {
            let entry = workers::entry(reader.u64()?).ok_or(Failure::Code(INVALID_FILE))?;
            if reader.u64()? != 0 || reader.u64()? != entry.size || entry.path.is_none() {
                return Err(Failure::Code(INVALID_FILE));
            }
            let pin = from_file(&*entry.lock_file()?)?;
            open_disk(pin, true, permit)?
        }
        3 | 4 => {
            let folder = workers::entry(reader.u64()?)
                .and_then(|entry| entry.folder)
                .ok_or(Failure::Code(INVALID_FILE))?;
            let directory = folder.clone_directory()?;
            open_disk(
                from_directory(&directory, reader.string()?, mode == 4)?,
                mode == 3,
                permit,
            )?
        }
        _ => return Err(Failure::Code(INVALID_FILE)),
    };
    if !reader.done() {
        return Err(Failure::Code(INVALID_FILE));
    }
    let slot = Slot {
        boxed: AtomicBool::new(false),
        db: Arc::new(Mutex::new(Some(db))),
    };
    let token = workers::mint_for_job(&TABLE, slot).map_err(|_| Failure::Code(TOO_MANY))?;
    let mut reply = vec![0];
    reply.extend(token.0.to_le_bytes());
    Ok(reply)
}

fn params<'a>(reader: &mut Reader<'a>) -> crate::Result<Vec<Value<'a>>> {
    let mut args = Vec::new();
    while !reader.done() {
        if args.len() >= 32766 {
            return Err("too many SQLite parameters".into());
        }
        args.push(match reader.u8()? {
            0 => Value::Null,
            1 => Value::Int(reader.i64()?),
            2 => Value::Real(f64::from_bits(reader.u64()?)),
            3 => Value::Text(reader.string()?),
            4 => {
                let len = reader.u32()?;
                Value::Blob(reader.raw(len as usize)?)
            }
            _ => return Err("invalid SQLite parameter".into()),
        });
    }
    Ok(args)
}

fn columns(names: &[String]) -> crate::Result<Vec<u8>> {
    let mut bytes = vec![0, 0];
    bytes.extend((names.len() as u32).to_le_bytes());
    for name in names {
        if bytes.len() + 4 + name.len() > MAX_BYTES {
            return Err("SQLite column names exceed 16 MiB".into());
        }
        put_str(&mut bytes, name);
    }
    Ok(bytes)
}

fn append_row(bytes: &mut Vec<u8>, row: &[Value<'_>]) -> crate::Result<bool> {
    if preempt::should_stop() {
        return Err("interrupted".into());
    }
    let size: usize = row
        .iter()
        .map(|cell| match cell {
            Value::Null => 1,
            Value::Int(_) | Value::Real(_) => 9,
            Value::Text(text) => 5 + text.len(),
            Value::Blob(blob) => 5 + blob.len(),
        })
        .sum();
    if size > MAX_BYTES {
        return Err("one SQLite row exceeds 16 MiB".into());
    }
    if bytes.len() + size > MAX_BYTES {
        return Ok(false);
    }
    for &cell in row {
        match cell {
            Value::Null => bytes.push(0),
            Value::Int(n) => {
                bytes.push(1);
                bytes.extend(n.to_le_bytes());
            }
            Value::Real(n) => {
                bytes.push(2);
                bytes.extend(n.to_le_bytes());
            }
            Value::Text(text) => {
                bytes.push(3);
                put_str(bytes, text);
            }
            Value::Blob(blob) => {
                bytes.push(4);
                bytes.extend((blob.len() as u32).to_le_bytes());
                bytes.extend_from_slice(blob);
            }
        }
    }
    Ok(true)
}

fn run(connection: &mut Connection, bytes: &[u8]) -> crate::Result<Vec<u8>> {
    let mut reader = Reader::new(bytes);
    match reader.u8()? {
        0 => {
            let limit = reader.u32()?.min(MAX_ROWS);
            let skip = reader.u64()?;
            let sql = reader.string()?;
            let (mut reply, truncated) =
                connection.query(sql, &params(&mut reader)?, limit, skip, columns, append_row)?;
            reply[1] = u8::from(truncated);
            return Ok(reply);
        }
        1 => {
            let sql = reader.string()?;
            let (affected, rowid) = connection.execute(sql, &params(&mut reader)?)?;
            let mut reply = vec![0];
            reply.extend(affected.to_le_bytes());
            reply.extend(rowid.to_le_bytes());
            return Ok(reply);
        }
        2 if reader.done() => connection.begin()?,
        3 if reader.done() => connection.finish(true)?,
        4 if reader.done() => connection.finish(false)?,
        _ => return Err("invalid SQLite operation".into()),
    }
    Ok(vec![0])
}

fn operate(token: u64, bytes: &[u8]) -> Result<Vec<u8>, Failure> {
    let db = TABLE
        .with(
            Token(token),
            &|owner| workers::job_may_use(token, owner),
            |slot| Arc::clone(&slot.db),
        )
        .map_err(|_| Failure::Code(CLOSED))?;
    let mut guard = db.lock().unwrap();
    if bytes == [5] {
        guard.take();
        return Ok(vec![0]);
    }
    let connection = &mut guard.as_mut().ok_or(Failure::Code(CLOSED))?.connection;
    Ok(preempt::interruptible(connection.interrupt(), || {
        run(connection, bytes)
    })?)
}

fn effect(request: RocList, call: impl FnOnce(&[u8]) -> Result<Vec<u8>, Failure>) -> RocList {
    workers::job_effect(|| {
        let bytes = if crate::context::check(Effect::Sqlite).is_err() {
            vec![254]
        } else {
            preempt::mark_active_run();
            match call(request.bytes()) {
                Ok(reply) => reply,
                Err(Failure::Code(code)) => vec![code],
                Err(Failure::Message(reason)) => {
                    let mut reply = vec![ERROR];
                    reply.extend(reason.as_bytes());
                    reply
                }
            }
        };
        // SAFETY: Roc transferred one reference to the request.
        unsafe { request.release_bytes() };
        // The memory gate can abandon this attempt without unwinding its
        // stack. Put the owned response in its job record before reserving.
        let len = bytes.len();
        workers::with_job_run(|run| run.pending_answer = bytes);
        preempt::gate_reserve(workers::reserve_bytes_for_list(len));
        let reply = workers::with_job_run(|run| std::mem::take(&mut run.pending_answer));
        RocList::try_owned_bytes(&reply).unwrap_or_else(|| {
            preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
            RocList::EMPTY
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_sqlite_open(request: RocList) -> RocList {
    effect(request, open)
}

#[unsafe(no_mangle)]
extern "C" fn roc_sqlite_run(token: u64, request: RocList) -> RocList {
    effect(request, |bytes| operate(token, bytes))
}

#[unsafe(no_mangle)]
extern "C" fn roc_sqlite_box(token: u64) -> RocBox {
    workers::job_effect(|| {
        if crate::context::check(Effect::Sqlite).is_ok()
            && TABLE
                .with(Token(token), &workers::job_owns, |slot| {
                    !slot.boxed.swap(true, Ordering::Relaxed)
                })
                .unwrap_or(false)
        {
            return handles::slot_box(Token(token));
        }
        preempt::gate_reserve(workers::reserve_bytes_for_handles(1));
        try_box_worker_handle(0).unwrap_or_else(|| {
            preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
            std::ptr::null_mut()
        })
    })
}

#[cfg(test)]
#[path = "sqlite_tests.rs"]
mod tests;
