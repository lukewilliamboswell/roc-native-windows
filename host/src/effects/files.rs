use super::{Result, folders::Folder, handles, pickers, put_string};
use crate::rooted::identity;
use crate::wire::{Reader, service_answer};

use host_handles::slot::{Destroy, KindSpec, Owner, Sharing};
use host_handles::table::{KindOps, KindTable, Refused};
use host_handles::token::{Kind, Token};
use std::ffi::OsString;
use std::fs::{File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::os::windows::ffi::OsStringExt;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::AsRawHandle;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex, PoisonError};
use windows_sys::Win32::Foundation::{
    ERROR_ACCESS_DENIED, ERROR_BAD_PATHNAME, ERROR_DIRECTORY, ERROR_DISK_FULL,
    ERROR_FILENAME_EXCED_RANGE, ERROR_HANDLE_DISK_FULL, ERROR_INVALID_NAME, ERROR_LOCK_VIOLATION,
    ERROR_SHARING_VIOLATION, ERROR_WRITE_PROTECT, HWND,
};
use windows_sys::Win32::Storage::FileSystem::{
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_DELETE_ON_CLOSE,
    FILE_FLAG_OPEN_REPARSE_POINT, FILE_NAME_NORMALIZED, FILE_TYPE_DISK, GetFileType,
    GetFinalPathNameByHandleW, VOLUME_NAME_DOS,
};

pub(super) const MAX_FILE_BYTES: u64 = 256 << 20;
/// Maximum inline `Bytes`/`Text` payload accepted by `Files.save_file` (64 MiB).
pub(crate) const MAX_SAVE_INLINE_BYTES: usize = 64 * 1024 * 1024;
/// Service kind and answer tags for `Files.save_file` (`docs/allocations.adoc`).
pub(crate) const SAVE_FILE_KIND: u16 = 65;
pub(crate) const SAVE_FILE_OK_TAG: u16 = 264;
pub(crate) const SAVE_FILE_ERR_TAG: u16 = 265;
/// Service kind and answer tags for `Files.pick_save_file` and `SaveTarget.write` (`docs/allocations.adoc`).
pub(crate) const PICK_SAVE_TARGET_KIND: u16 = 68;
pub(crate) const PICK_SAVE_TARGET_OK_TAG: u16 = 274;
pub(crate) const PICK_SAVE_TARGET_ERR_TAG: u16 = 275;
pub(crate) const WRITE_SAVE_TARGET_KIND: u16 = 69;
pub(crate) const WRITE_SAVE_TARGET_OK_TAG: u16 = 276;
pub(crate) const WRITE_SAVE_TARGET_ERR_TAG: u16 = 277;
const SAVE_COPY_CHUNK: usize = 64 * 1024;
/// Files open at once, process-wide: live plus retired, so a burst of
/// drops the reaper has yet to finish still counts.
pub(super) const MAX_HANDLES: usize = 4096;
/// Files one job attempt or request may hold at once.
pub(super) const MAX_JOB_FILES: u32 = 256;
/// The file kind, matching `FileInternal.handle_kind`.
pub(crate) const KIND: Kind = Kind(1);

/// Deferred destination bound by `Files.pick_save_file` or `Ui.save_file_button`.
pub(super) enum SaveTargetState {
    Destination(pickers::Destination),
    Path { path: PathBuf, create_parent: bool },
}

impl SaveTargetState {
    pub(super) fn name(&self) -> String {
        match self {
            Self::Destination(dest) => dest.name().to_owned(),
            Self::Path { path, .. } => path
                .file_name()
                .unwrap_or(path.as_os_str())
                .to_string_lossy()
                .into_owned(),
        }
    }

    pub(super) fn path(&self) -> PathBuf {
        match self {
            Self::Destination(dest) => dest.path(),
            Self::Path { path, .. } => path.clone(),
        }
    }
}

#[derive(Clone)]
pub(super) struct Entry {
    pub(super) size: u64,
    name: String,
    mime: String,
    pub(super) path: Option<PathBuf>,
    pub(super) folder: Option<Arc<Folder>>,
    file: Option<Arc<Mutex<File>>>,
    pub(super) image: Option<Arc<crate::raster::Pixels>>,
    pub(super) save_target: Option<Arc<Mutex<Option<SaveTargetState>>>>,
}

impl Entry {
    fn new(path: PathBuf) -> io::Result<Self> {
        Self::open_picked(&path)
    }

    pub(super) fn open_picked(path: &Path) -> io::Result<Self> {
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)?;
        Self::from_path(path, file)
    }

    pub(super) fn open_asset(reference: &str) -> io::Result<Self> {
        let name = crate::asset_catalog::resolve(reference).map_err(|_| io::ErrorKind::NotFound)?;
        let root = std::env::current_exe()?.with_file_name("assets");
        let file = crate::rooted::read_asset(&root, name).map_err(io::Error::other)?;
        Self::from_path(&root.join(name), file)
    }

    pub(super) fn open_file_at(path: &Path) -> io::Result<Self> {
        if remaining_handles() == 0 {
            return Err(io::ErrorKind::WouldBlock.into());
        }
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)?;
        let meta = file.metadata()?;
        if meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "reparse points are not allowed",
            ));
        }
        if meta.is_dir() {
            return Err(io::Error::from(io::ErrorKind::IsADirectory));
        }
        Self::from_path(path, file)
    }

    pub(super) fn open_folder_at(path: PathBuf) -> io::Result<Self> {
        match Self::for_folder(path.clone()) {
            Ok(entry) => Ok(entry),
            Err(error) if error.kind() == io::ErrorKind::InvalidInput => {
                if let Ok(meta) = std::fs::symlink_metadata(&path)
                    && meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0
                    && !meta.is_dir()
                {
                    return Err(io::Error::from(io::ErrorKind::NotADirectory));
                }
                Err(error)
            }
            Err(error) => Err(error),
        }
    }

    pub(super) fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    fn from_path(path: &Path, file: File) -> io::Result<Self> {
        let meta = file.metadata()?;
        if !meta.is_file()
            || !is_disk_file(&file)
            || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "expected a regular file",
            ));
        }
        let name = path
            .file_name()
            .unwrap_or(path.as_os_str())
            .to_string_lossy()
            .into_owned();
        let mime = mime(path).to_owned();
        Ok(Self {
            size: meta.len(),
            name,
            mime,
            path: Some(clean_win32_path(path.to_path_buf())),
            folder: None,
            file: Some(Arc::new(Mutex::new(file))),
            image: None,
            save_target: None,
        })
    }

    pub(super) fn for_folder(path: PathBuf) -> io::Result<Self> {
        if remaining_handles() == 0 {
            return Err(io::ErrorKind::WouldBlock.into());
        }
        let folder = Arc::new(Folder::open(&path)?);
        let name = path
            .file_name()
            .unwrap_or(std::ffi::OsStr::new("Selected folder"))
            .to_string_lossy()
            .into_owned();
        Ok(Self {
            size: 0,
            name,
            mime: String::new(),
            path: Some(clean_win32_path(path)),
            folder: Some(folder),
            file: None,
            image: None,
            save_target: None,
        })
    }

    pub(super) fn child_folder(name: String, folder: Folder) -> Self {
        let path = folder.with_handle(final_path);
        Self {
            size: 0,
            name,
            mime: String::new(),
            path,
            folder: Some(Arc::new(folder)),
            file: None,
            image: None,
            save_target: None,
        }
    }

    pub(super) fn folder_file(path: PathBuf, file: File, size: u64) -> Self {
        let name = path
            .file_name()
            .unwrap_or(path.as_os_str())
            .to_string_lossy()
            .into_owned();
        let mime = mime(&path).into();
        let resolved_path = if path.is_absolute() {
            Some(clean_win32_path(path))
        } else {
            final_path(&file)
        };
        Self {
            size,
            name,
            mime,
            path: resolved_path,
            folder: None,
            file: Some(Arc::new(Mutex::new(file))),
            image: None,
            save_target: None,
        }
    }

    pub(super) fn temporary(name: &str, mime: &str, bytes: &[u8]) -> io::Result<Self> {
        static NEXT_TEMPORARY: AtomicU64 = AtomicU64::new(1);
        let path = std::env::temp_dir().join(format!(
            "roc-windows-{}-{}.tmp",
            std::process::id(),
            NEXT_TEMPORARY.fetch_add(1, Ordering::Relaxed)
        ));
        let mut file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .custom_flags(FILE_FLAG_DELETE_ON_CLOSE)
            .open(&path)?;
        file.write_all(bytes)?;
        Ok(Self {
            size: bytes.len() as u64,
            name: name.into(),
            mime: mime.into(),
            path: None,
            folder: None,
            file: Some(Arc::new(Mutex::new(file))),
            image: None,
            save_target: None,
        })
    }

    pub(super) fn image(pixels: Arc<crate::raster::Pixels>) -> Self {
        Self {
            size: 0,
            name: "Image".into(),
            mime: "application/x-roc-windows-raster".into(),
            path: None,
            folder: None,
            file: None,
            image: Some(pixels),
            save_target: None,
        }
    }

    pub(super) fn from_save_target(state: SaveTargetState, encode_path_as_mime: bool) -> Self {
        let name = state.name();
        let clean = clean_win32_path(state.path());
        let mime = if encode_path_as_mime {
            clean.to_string_lossy().into_owned()
        } else {
            mime(&clean).to_owned()
        };
        Self {
            size: 0,
            name,
            mime,
            path: Some(clean),
            folder: None,
            file: None,
            image: None,
            save_target: Some(Arc::new(Mutex::new(Some(state)))),
        }
    }

    pub(super) fn path_string(&self) -> String {
        self.path
            .as_ref()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default()
    }

    pub(super) fn take_save_target(&self) -> Option<SaveTargetState> {
        let slot = self.save_target.as_ref()?;
        slot.lock().unwrap_or_else(PoisonError::into_inner).take()
    }

    pub(super) fn read_range(&self, start: u64, len: u64) -> io::Result<Vec<u8>> {
        self.check_range(start, len)?;
        let mut data = vec![0; len as usize];
        self.read_range_into(start, &mut data)?;
        Ok(data)
    }

    /// Whether `start..start + len` lies in the file and under the read
    /// limit, so a caller can check before allocating `len` bytes.
    pub(super) fn check_range(&self, start: u64, len: u64) -> io::Result<()> {
        if len > MAX_FILE_BYTES || !start.checked_add(len).is_some_and(|end| end <= self.size) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "file range is outside the supported bounds",
            ));
        }
        Ok(())
    }

    /// Fill `out` from `start`. A Roc worker reads straight into the list
    /// it hands back, so a read costs one buffer of its size rather than a
    /// growing `Vec` plus a copy of it.
    pub(super) fn read_range_into(&self, start: u64, out: &mut [u8]) -> io::Result<()> {
        self.check_range(start, out.len() as u64)?;
        super::potato::delay_file_read(out.len());
        let mut file = self.lock_file()?;
        file.seek(SeekFrom::Start(start))?;
        file.read_exact(out).map_err(|error| {
            if error.kind() == io::ErrorKind::UnexpectedEof {
                io::Error::new(error.kind(), "file changed while being read")
            } else {
                error
            }
        })
    }

    pub(super) fn lock_file(&self) -> io::Result<std::sync::MutexGuard<'_, File>> {
        let file = self.file.as_ref().ok_or_else(|| {
            if self.folder.is_some() {
                io::Error::from(io::ErrorKind::IsADirectory)
            } else {
                io::Error::from(io::ErrorKind::InvalidInput)
            }
        })?;
        file.lock()
            .map_err(|_| io::Error::other("file handle lock poisoned"))
    }

    pub(super) fn encode(&self, record: &mut Vec<u8>) {
        record.extend(self.size.to_le_bytes());
        put_string(record, &self.name);
        put_string(record, &self.mime);
    }

    #[cfg(test)]
    pub(super) fn name(&self) -> &str {
        &self.name
    }

    #[cfg(test)]
    pub(super) fn mime(&self) -> &str {
        &self.mime
    }

    /// Watches the OS file this entry shares, which closes when the last
    /// clone holding it drops.
    #[cfg(test)]
    pub(super) fn file_watch(&self) -> Option<std::sync::Weak<Mutex<File>>> {
        self.file.as_ref().map(Arc::downgrade)
    }
}

fn read_range(file: &mut File, start: u64, len: u64) -> io::Result<Vec<u8>> {
    file.seek(SeekFrom::Start(start))?;
    let mut data = Vec::new();
    file.take(len).read_to_end(&mut data)?;
    if data.len() as u64 != len {
        return Err(io::Error::new(
            io::ErrorKind::UnexpectedEof,
            "file changed while being read",
        ));
    }
    Ok(data)
}

/// What a file slot holds.
pub(super) enum FileRes {
    /// A file: the page's, or one a job was handed.
    File(Entry),
    /// A job's own handle. Its builder, or the file it finished, lives in
    /// the job's table, whose memory is charged to the job; the slot gives
    /// the handle its token, box, caps and retirement.
    Job,
}

/// A file's destructor drops its entry: the last reference closes the
/// file (and deletes a temporary one). Runs on the reaper thread.
impl Destroy for FileRes {
    fn destroy(self: Box<Self>) {}
}

/// The file kind's slots in the handle heap.
static TABLE: LazyLock<Arc<KindTable<FileRes>>> = LazyLock::new(|| {
    let table = Arc::new(KindTable::new(
        KindSpec {
            kind: KIND,
            global_cap: MAX_HANDLES as u32,
            per_owner_cap: MAX_JOB_FILES,
            sharing: Sharing::Shared,
            resource_byte_cap: 0,
        },
        handles::memory(),
    ));
    handles::heap().register(table.clone());
    table
});

/// Slots promised to folder writes (`reserve_handle`) and not yet minted.
/// Page mints take this lock, so a promised slot is never taken by another.
static RESERVED: Mutex<usize> = Mutex::new(0);

/// Tokens that name no slot, for tests.
#[cfg(test)]
static NEXT_TOKEN: AtomicU64 = AtomicU64::new(1);

#[cfg(test)]
pub(super) fn next_token() -> u64 {
    let id = NEXT_TOKEN.fetch_add(1, Ordering::Relaxed);
    // Bits 16..24 carry handle kind 1 (Blob), matching FileInternal.handle_kind.
    ((id & !0xffff) << 8) | (1 << 16) | (id & 0xffff)
}

/// Retire page files that never reached Roc (an answer that was not
/// delivered), or that a test is done with.
pub(super) fn discard_entries(tokens: Vec<u64>) {
    for token in tokens {
        handles::heap().retire_owned(Token(token).slot_ref(), Owner::Page);
    }
}

fn page_only(owner: Owner) -> bool {
    owner == Owner::Page
}

pub(super) fn resolve(token: u64) -> Result<Entry> {
    TABLE
        .with(Token(token), &page_only, |resource| match resource {
            FileRes::File(entry) => Some(entry.clone()),
            FileRes::Job => None,
        })
        .ok()
        .flatten()
        .ok_or_else(|| format!("unknown file handle {token}"))
}

/// Mint a job's own handle for `owner`, an attempt. At a cap,
/// `Err(pending)`: whether retired slots on their way to the reaper will
/// make room for it, so the job may wait (H7). Coordinates with `RESERVED`
/// so workers cannot steal slots promised to page mints or folder writes.
pub(super) fn mint_job(owner: Owner) -> std::result::Result<Token, bool> {
    mint_job_in(&TABLE, &RESERVED, handle_limit(), owner)
}

fn mint_job_in(
    table: &KindTable<FileRes>,
    reserved_lock: &Mutex<usize>,
    limit: usize,
    owner: Owner,
) -> std::result::Result<Token, bool> {
    let reserved = reserved_lock.lock().unwrap_or_else(PoisonError::into_inner);
    let counts = table.counts();
    if (counts.resources as usize).saturating_add(*reserved) >= limit {
        return Err(counts.retired > 0);
    }
    table
        .mint(owner, FileRes::Job)
        .map_err(|Refused::AtCap { pending, .. }| pending)
}

/// Whether `owner` may take `adding` more file handles now.
pub(super) fn has_room(owner: Owner, adding: usize) -> bool {
    let reserved = reserved();
    adding <= room(*reserved)
        && u32::try_from(adding).is_ok_and(|adding| TABLE.has_room(owner, adding))
}

pub(super) struct Selection {
    pub(super) requested: u32,
    pub(super) entries: Vec<Entry>,
}

#[cfg(test)]
thread_local! {
    /// Makes the handle table look full to this thread only, so a test of
    /// the ceiling need not fill the table every parallel test shares.
    static CEILING_REACHED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// How many handles the table holds, as seen by this thread.
fn handle_limit() -> usize {
    #[cfg(test)]
    if CEILING_REACHED.get() {
        return 0;
    }
    MAX_HANDLES
}

/// Run `f` as if the handle table were full, on this thread only.
#[cfg(test)]
pub(super) fn at_handle_ceiling<T>(f: impl FnOnce() -> T) -> T {
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            CEILING_REACHED.set(false);
        }
    }
    CEILING_REACHED.set(true);
    let _reset = Reset;
    f()
}

fn reserved() -> std::sync::MutexGuard<'static, usize> {
    RESERVED.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Room for page files, with `reserved` slots promised.
fn room(reserved: usize) -> usize {
    let open = TABLE.counts().resources as usize;
    handle_limit().saturating_sub(open + reserved)
}

pub(super) fn remaining_handles() -> usize {
    room(*reserved())
}

/// RAII reservation of one handle-table slot so mutating folder operations
/// refuse cleanly before touching the filesystem when at `MAX_HANDLES`.
pub(super) struct HandleReservation {
    active: bool,
}

pub(super) fn reserve_handle() -> Option<HandleReservation> {
    let mut reserved = reserved();
    if room(*reserved) == 0 {
        return None;
    }
    *reserved += 1;
    Some(HandleReservation { active: true })
}

impl HandleReservation {
    pub(super) fn mint(mut self, entry: Entry, record: &mut Vec<u8>) -> Option<u64> {
        let mut reserved = reserved();
        debug_assert!(self.active && *reserved > 0);
        self.active = false;
        *reserved -= 1;
        let start_len = record.len();
        entry.encode(record);
        match mint_page(entry) {
            Some(token) => Some(token),
            None => {
                record.truncate(start_len);
                None
            }
        }
    }
}

impl Drop for HandleReservation {
    fn drop(&mut self) {
        if self.active {
            let mut reserved = reserved();
            *reserved = reserved.saturating_sub(1);
            self.active = false;
        }
    }
}

pub(super) fn selection(paths: Vec<PathBuf>) -> Option<(Vec<u8>, Vec<u64>)> {
    let requested = paths.len() as u32;
    let entries = paths
        .into_iter()
        .filter_map(|path| Entry::new(path).ok())
        .take(remaining_handles())
        .collect();
    selection_record(Selection { requested, entries })
}

pub(super) fn selection_record(selection: Selection) -> Option<(Vec<u8>, Vec<u64>)> {
    let Selection { requested, entries } = selection;
    if requested == 0 {
        return None;
    }
    let accepted = entries.len() as u32;
    let mut record = Vec::new();
    record.extend(accepted.to_le_bytes());
    record.extend((requested - accepted).to_le_bytes());
    let handles = mint_entries(entries, &mut record)?;
    Some((record, handles))
}

/// Mint `entry` as a page file, returning `None` if the table is at its cap.
fn mint_page_in(table: &KindTable<FileRes>, entry: Entry) -> Option<u64> {
    table
        .mint(Owner::Page, FileRes::File(entry))
        .ok()
        .map(|token| token.0)
}

fn mint_page(entry: Entry) -> Option<u64> {
    mint_page_in(&TABLE, entry)
}

fn mint_entries_in(
    table: &KindTable<FileRes>,
    reserved_lock: &Mutex<usize>,
    limit: usize,
    entries: Vec<Entry>,
    record: &mut Vec<u8>,
) -> Option<Vec<u64>> {
    let reserved = reserved_lock.lock().unwrap_or_else(PoisonError::into_inner);
    let open = table.counts().resources as usize;
    if entries.len() > limit.saturating_sub(open + *reserved) {
        return None;
    }
    let start_len = record.len();
    let mut handles = Vec::with_capacity(entries.len());
    for entry in entries {
        entry.encode(record);
        let Some(token) = mint_page_in(table, entry) else {
            record.truncate(start_len);
            drop(reserved);
            discard_entries(handles);
            return None;
        };
        handles.push(token);
    }
    Some(handles)
}

pub(super) fn mint_entries(entries: Vec<Entry>, record: &mut Vec<u8>) -> Option<Vec<u64>> {
    mint_entries_in(&TABLE, &RESERVED, handle_limit(), entries, record)
}

pub(super) fn folder_selection(path: Option<PathBuf>) -> (Vec<u8>, Vec<u64>) {
    folder_record(path.and_then(|path| Entry::for_folder(path).ok()))
}

pub(super) fn folder_record(entry: Option<Entry>) -> (Vec<u8>, Vec<u64>) {
    if let Some(entry) = entry {
        let mut record = vec![1, 0, 0, 0, 0, 0, 0, 0];
        if let Some(handles) = mint_entries(vec![entry], &mut record) {
            return (record, handles);
        }
    }
    (vec![0, 0, 0, 0, 1, 0, 0, 0], Vec::new())
}

enum Operation {
    Read(u8, u64),
    Digest,
    Url,
}
pub(super) struct FileTask {
    entry: Entry,
    start: u64,
    len: u64,
    operation: Operation,
}

// Codes in a file task's error answer (13).
pub(super) const FILE_UNREADABLE: u8 = 1;
pub(super) const FILE_TOO_LARGE: u8 = 2;
/// Windows could not supply the result, or the files feature is absent.
pub(super) const FILE_UNAVAILABLE: u8 = 3;
/// The host could not run the task: its work queue was full or the task
/// ended without an answer.
pub(super) const FILE_REFUSED: u8 = 4;

pub(super) fn task_error(code: u8) -> Vec<u8> {
    service_answer(true, 13, 0, &[code])
}

impl FileTask {
    pub(super) fn read(kind: u16, handles: &[u64], reader: &mut Reader<'_>) -> Result<Self> {
        if handles.len() != 1 {
            return Err("file effect requires one file handle".into());
        }
        let mode = if kind == 14 { 0 } else { reader.u8()? };
        let entry = resolve(handles[0])?;
        let start = reader.u64()?;
        let len = reader.u64()?;
        let operation = match (kind, mode) {
            (11, 1 | 2) => Operation::Read(15 + mode, reader.u64()?),
            (13, 1) => Operation::Digest,
            (14, 0) => Operation::Url,
            _ => return Err(format!("invalid file effect {kind} mode {mode}")),
        };
        Ok(Self {
            entry,
            start,
            len,
            operation,
        })
    }

    pub(super) fn run(self, stop: &AtomicBool) -> Vec<u8> {
        if let Operation::Url = self.operation {
            // A file URL would give the pathname rather than the opened object.
            return task_error(FILE_UNAVAILABLE);
        }
        let limit = match self.operation {
            Operation::Read(_, limit) => limit,
            _ => MAX_FILE_BYTES,
        };
        if self.len > limit.min(MAX_FILE_BYTES) {
            return task_error(FILE_TOO_LARGE);
        }
        if stop.load(Ordering::Relaxed) {
            return task_error(FILE_UNAVAILABLE);
        }
        let Ok(data) = self.entry.read_range(self.start, self.len) else {
            return task_error(FILE_UNREADABLE);
        };
        match self.operation {
            Operation::Read(tag, _) => service_answer(true, u16::from(tag), 0, &data),
            Operation::Digest => crate::win32::crypto::sha256(&data).map_or_else(
                || task_error(FILE_UNAVAILABLE),
                |digest| service_answer(true, 18, 0, &digest),
            ),
            Operation::Url => unreachable!(),
        }
    }
}

/// The copy that a Save As runs off the UI thread.
pub(super) type SaveJob = Box<dyn FnOnce() -> Result<()> + Send>;

/// Ask where to save on the UI thread, and return the copy to run on a
/// worker, or `None` when the user cancels.
pub(super) fn save(
    window: HWND,
    token: u64,
    start: u64,
    len: u64,
    name: &str,
) -> Result<Option<SaveJob>> {
    let entry = resolve(token)?;
    Ok(
        pickers::save(window, name, &[], None)?.map(|destination| -> SaveJob {
            Box::new(move || write_range(entry, start, len, || destination.open()))
        }),
    )
}

/// Wire error codes for `Files.save_file` (answer tag `265`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum SaveFileError {
    NotGranted = 1,
    NotAllowed = 2,
    TooLarge = 3,
    AccessDenied = 4,
    DiskFull = 5,
    InvalidName = 6,
    Unavailable = 7,
    Refused = 8,
}

/// Decoded payload to write in `Files.save_file`.
pub(super) enum SavePayload {
    Bytes(Vec<u8>),
    File { entry: Entry, start: u64, len: u64 },
}

pub(crate) fn save_file_cancelled_answer() -> Vec<u8> {
    service_answer(true, SAVE_FILE_OK_TAG, 0, &[0])
}

pub(crate) fn save_file_saved_answer(name: &str, bytes_written: u64) -> Vec<u8> {
    let mut body = Vec::with_capacity(1 + 8 + 4 + name.len());
    body.push(1);
    body.extend(bytes_written.to_le_bytes());
    put_string(&mut body, name);
    service_answer(true, SAVE_FILE_OK_TAG, 0, &body)
}

pub(crate) fn save_file_err_answer(code: SaveFileError) -> Vec<u8> {
    service_answer(true, SAVE_FILE_ERR_TAG, 0, &[code as u8])
}

/// Wire error codes for `Files.pick_save_file` (answer tag `275`) and `Ui.save_file_button`.
#[allow(dead_code)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(crate) enum PickSaveFileError {
    NotGranted = 1,
    NotAllowed = 2,
    AccessDenied = 3,
    InvalidName = 4,
    Unavailable = 5,
    Refused = 6,
}

pub(crate) fn pick_save_target_cancelled_answer() -> Vec<u8> {
    service_answer(true, PICK_SAVE_TARGET_OK_TAG, 0, &[0])
}

pub(crate) fn pick_save_target_err_answer(code: PickSaveFileError) -> Vec<u8> {
    service_answer(true, PICK_SAVE_TARGET_ERR_TAG, 0, &[code as u8])
}

pub(crate) fn pick_save_target_chosen_answer(entry: Entry) -> Option<(Vec<u8>, Vec<u64>)> {
    let path = entry.path_string();
    let name = entry.name.clone();
    let mut dummy_record = Vec::new();
    let handles = mint_entries(vec![entry], &mut dummy_record)?;
    let mut body = Vec::with_capacity(1 + 4 + name.len() + 4 + path.len());
    body.push(1);
    put_string(&mut body, &name);
    put_string(&mut body, &path);
    Some((
        service_answer(true, PICK_SAVE_TARGET_OK_TAG, handles.len(), &body),
        handles,
    ))
}

pub(super) fn save_target_button_record(entry: Option<Entry>, refused: u32) -> (Vec<u8>, Vec<u64>) {
    if let Some(entry) = entry {
        let mut record = vec![1, 0, 0, 0, 0, 0, 0, 0];
        if let Some(handles) = mint_entries(vec![entry], &mut record) {
            return (record, handles);
        }
    }
    let mut record = vec![0, 0, 0, 0];
    record.extend(refused.to_le_bytes());
    (record, Vec::new())
}

pub(crate) fn write_save_target_ok_answer(name: &str, path: &str, bytes_written: u64) -> Vec<u8> {
    let mut body = Vec::with_capacity(8 + 4 + name.len() + 4 + path.len());
    body.extend(bytes_written.to_le_bytes());
    put_string(&mut body, name);
    put_string(&mut body, path);
    service_answer(true, WRITE_SAVE_TARGET_OK_TAG, 0, &body)
}

pub(crate) fn write_save_target_err_answer(code: SaveFileError) -> Vec<u8> {
    service_answer(true, WRITE_SAVE_TARGET_ERR_TAG, 0, &[code as u8])
}

pub(super) fn classify_save_io_error(error: &io::Error) -> SaveFileError {
    if let Some(code) = error.raw_os_error() {
        let code = code as u32;
        if code == ERROR_DISK_FULL || code == ERROR_HANDLE_DISK_FULL {
            return SaveFileError::DiskFull;
        }
        if matches!(
            code,
            ERROR_ACCESS_DENIED
                | ERROR_SHARING_VIOLATION
                | ERROR_LOCK_VIOLATION
                | ERROR_WRITE_PROTECT
        ) {
            return SaveFileError::AccessDenied;
        }
        if matches!(
            code,
            ERROR_INVALID_NAME | ERROR_BAD_PATHNAME | ERROR_FILENAME_EXCED_RANGE | ERROR_DIRECTORY
        ) {
            return SaveFileError::InvalidName;
        }
    }
    match error.kind() {
        io::ErrorKind::StorageFull => SaveFileError::DiskFull,
        io::ErrorKind::PermissionDenied => SaveFileError::AccessDenied,
        io::ErrorKind::InvalidInput => SaveFileError::InvalidName,
        _ => SaveFileError::Unavailable,
    }
}

pub(super) fn write_save_payload(
    payload: SavePayload,
    destination: impl FnOnce() -> io::Result<File>,
    stop: &AtomicBool,
) -> std::result::Result<u64, SaveFileError> {
    if stop.load(Ordering::Relaxed) {
        return Err(SaveFileError::Unavailable);
    }
    match payload {
        SavePayload::Bytes(data) => {
            if data.len() > MAX_SAVE_INLINE_BYTES {
                return Err(SaveFileError::TooLarge);
            }
            let mut output = destination().map_err(|err| classify_save_io_error(&err))?;
            if !is_disk_file(&output)
                || !output
                    .metadata()
                    .map_err(|err| classify_save_io_error(&err))?
                    .is_file()
            {
                return Err(SaveFileError::InvalidName);
            }
            output
                .set_len(0)
                .map_err(|err| classify_save_io_error(&err))?;
            for chunk in data.chunks(SAVE_COPY_CHUNK) {
                if stop.load(Ordering::Relaxed) {
                    return Err(SaveFileError::Unavailable);
                }
                output
                    .write_all(chunk)
                    .map_err(|err| classify_save_io_error(&err))?;
            }
            output.flush().map_err(|err| classify_save_io_error(&err))?;
            Ok(data.len() as u64)
        }
        SavePayload::File { entry, start, len } => {
            let end = start
                .checked_add(len)
                .filter(|&end| end <= entry.size)
                .ok_or(SaveFileError::Unavailable)?;
            let mut input = entry.lock_file().map_err(|_| SaveFileError::Unavailable)?;
            let current_size = input
                .metadata()
                .map_err(|_| SaveFileError::Unavailable)?
                .len();
            if end > current_size {
                return Err(SaveFileError::Unavailable);
            }
            let source_id = identity(&input).map_err(|_| SaveFileError::Unavailable)?;
            let mut output = destination().map_err(|err| classify_save_io_error(&err))?;
            if !is_disk_file(&output)
                || !output
                    .metadata()
                    .map_err(|err| classify_save_io_error(&err))?
                    .is_file()
            {
                return Err(SaveFileError::InvalidName);
            }
            let destination_id = identity(&output).map_err(|err| classify_save_io_error(&err))?;
            if source_id == destination_id {
                if start == 0 && len == current_size {
                    return Ok(len);
                }
                if len > MAX_FILE_BYTES {
                    return Err(SaveFileError::TooLarge);
                }
                let bytes =
                    read_range(&mut input, start, len).map_err(|_| SaveFileError::Unavailable)?;
                output
                    .seek(SeekFrom::Start(0))
                    .map_err(|err| classify_save_io_error(&err))?;
                output
                    .write_all(&bytes)
                    .map_err(|err| classify_save_io_error(&err))?;
                output
                    .set_len(len)
                    .map_err(|err| classify_save_io_error(&err))?;
                output.flush().map_err(|err| classify_save_io_error(&err))?;
                return Ok(len);
            }
            input
                .seek(SeekFrom::Start(start))
                .map_err(|_| SaveFileError::Unavailable)?;
            output
                .set_len(0)
                .map_err(|err| classify_save_io_error(&err))?;
            let mut remaining = len;
            let mut buf = vec![0u8; SAVE_COPY_CHUNK];
            while remaining > 0 {
                if stop.load(Ordering::Relaxed) {
                    return Err(SaveFileError::Unavailable);
                }
                let want = (remaining as usize).min(buf.len());
                let read = input
                    .read(&mut buf[..want])
                    .map_err(|_| SaveFileError::Unavailable)?;
                if read == 0 {
                    return Err(SaveFileError::Unavailable);
                }
                output
                    .write_all(&buf[..read])
                    .map_err(|err| classify_save_io_error(&err))?;
                remaining -= read as u64;
            }
            output.flush().map_err(|err| classify_save_io_error(&err))?;
            Ok(len)
        }
    }
}

pub(super) fn run_save_file_to_destination(
    payload: SavePayload,
    destination: pickers::Destination,
    stop: &AtomicBool,
) -> Vec<u8> {
    let name = destination.name().to_owned();
    match write_save_payload(payload, || destination.open(), stop) {
        Ok(bytes_written) => save_file_saved_answer(&name, bytes_written),
        Err(err) => save_file_err_answer(err),
    }
}

pub(super) fn run_save_file_to_path(
    payload: SavePayload,
    path: PathBuf,
    name: String,
    stop: &AtomicBool,
) -> Vec<u8> {
    match write_save_payload(payload, || open_fixture_export(&path), stop) {
        Ok(bytes_written) => save_file_saved_answer(&name, bytes_written),
        Err(err) => save_file_err_answer(err),
    }
}

pub(super) fn run_save_target_write(
    payload: SavePayload,
    state: SaveTargetState,
    stop: &AtomicBool,
) -> Vec<u8> {
    let name = state.name();
    let path = clean_win32_path(state.path())
        .to_string_lossy()
        .into_owned();
    let outcome = match state {
        SaveTargetState::Destination(destination) => {
            write_save_payload(payload, || destination.open(), stop)
        }
        SaveTargetState::Path {
            path: dest_path,
            create_parent,
        } => write_save_payload(
            payload,
            || {
                if create_parent && let Some(parent) = dest_path.parent() {
                    std::fs::create_dir_all(parent)?;
                }
                open_fixture_export(&dest_path)
            },
            stop,
        ),
    };
    match outcome {
        Ok(bytes_written) => write_save_target_ok_answer(&name, &path, bytes_written),
        Err(err) => write_save_target_err_answer(err),
    }
}

pub(super) fn save_to(token: u64, start: u64, len: u64, destination: PathBuf) -> Result<SaveJob> {
    let entry = resolve(token)?;
    Ok(Box::new(move || {
        write_range(entry, start, len, || open_fixture_export(&destination))
    }))
}

fn open_fixture_export(destination: &Path) -> io::Result<File> {
    OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .open(destination)
}

fn write_range(
    entry: Entry,
    start: u64,
    len: u64,
    destination: impl FnOnce() -> io::Result<File>,
) -> Result<()> {
    let end = start
        .checked_add(len)
        .filter(|&end| end <= entry.size)
        .ok_or("save range is outside the file")?;
    let mut input = entry.lock_file().map_err(file_error)?;
    let current_size = input.metadata().map_err(file_error)?.len();
    if end > current_size {
        return Err("file changed before it could be saved".into());
    }
    let source_id = identity(&input).map_err(file_error)?;
    let mut output = destination().map_err(file_error)?;
    if !is_disk_file(&output) || !output.metadata().map_err(file_error)?.is_file() {
        return Err("expected a regular file for export".into());
    }
    let destination_id = identity(&output).map_err(file_error)?;
    if source_id == destination_id {
        if start == 0 && len == current_size {
            return Ok(());
        }
        if len > MAX_FILE_BYTES {
            return Err("in-place export range exceeds the supported size".into());
        }
        let bytes = read_range(&mut input, start, len).map_err(file_error)?;
        output.write_all(&bytes).map_err(file_error)?;
        return output.set_len(len).map_err(file_error);
    }
    input.seek(SeekFrom::Start(start)).map_err(file_error)?;
    output.set_len(0).map_err(file_error)?;
    if io::copy(&mut (&mut *input).take(len), &mut output).map_err(file_error)? != len {
        return Err("file changed while being saved".into());
    }
    Ok(())
}

fn is_disk_file(file: &File) -> bool {
    // SAFETY: The handle is live for the duration of the Win32 call.
    unsafe { GetFileType(file.as_raw_handle()) == FILE_TYPE_DISK }
}

pub(super) fn final_path(file: &File) -> Option<PathBuf> {
    // SAFETY: Query the required UTF-16 buffer length (including NUL) for the live handle.
    let required = unsafe {
        GetFinalPathNameByHandleW(
            file.as_raw_handle(),
            std::ptr::null_mut(),
            0,
            FILE_NAME_NORMALIZED | VOLUME_NAME_DOS,
        )
    };
    if required == 0 {
        return None;
    }
    let mut buffer = vec![0u16; required as usize];
    // SAFETY: `buffer` holds `required` UTF-16 code units for the live handle.
    let written = unsafe {
        GetFinalPathNameByHandleW(
            file.as_raw_handle(),
            buffer.as_mut_ptr(),
            buffer.len() as u32,
            FILE_NAME_NORMALIZED | VOLUME_NAME_DOS,
        )
    };
    if written == 0 || written as usize >= buffer.len() {
        return None;
    }
    Some(clean_win32_path(PathBuf::from(OsString::from_wide(
        &buffer[..written as usize],
    ))))
}

fn clean_win32_path(path: PathBuf) -> PathBuf {
    if let Some(text) = path.to_str() {
        if let Some(unc) = text.strip_prefix(r"\\?\UNC\") {
            return PathBuf::from(format!(r"\\{unc}"));
        }
        if let Some(rest) = text.strip_prefix(r"\\?\")
            && rest.as_bytes().first().is_some_and(u8::is_ascii_alphabetic)
            && rest.as_bytes().get(1) == Some(&b':')
        {
            return PathBuf::from(rest);
        }
    }
    path
}

fn file_error(error: io::Error) -> String {
    format!("file operation failed: {error}")
}

fn mime(path: &Path) -> &'static str {
    match path
        .extension()
        .unwrap_or_default()
        .to_string_lossy()
        .to_ascii_lowercase()
        .as_str()
    {
        "txt" | "log" => "text/plain",
        "csv" => "text/csv",
        "md" => "text/markdown",
        "json" => "application/json",
        "pdf" => "application/pdf",
        "bmp" => "image/bmp",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        _ => "application/octet-stream",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct TestDirectory(PathBuf);

    impl TestDirectory {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!(
                "roc-file-tests-{}-{}",
                std::process::id(),
                next_token()
            ));
            std::fs::create_dir(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TestDirectory {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn simulated_folder_path_keeps_chosen_and_refused_records() {
        let directory = TestDirectory::new();
        let (chosen, tokens) = folder_selection(Some(directory.0.clone()));
        assert_eq!(&chosen[..8], &[1, 0, 0, 0, 0, 0, 0, 0]);
        assert!(resolve(tokens[0]).unwrap().folder.is_some());
        discard_entries(tokens);

        let (refused, tokens) = folder_selection(Some(directory.0.join("missing")));
        assert_eq!(&refused, &[0, 0, 0, 0, 1, 0, 0, 0]);
        assert!(tokens.is_empty());
    }

    #[test]
    fn selection_reads_and_exports_the_open_object_after_its_path_changes() {
        let directory = TestDirectory::new();
        let selected = directory.0.join("selected.txt");
        let renamed = directory.0.join("renamed.txt");
        let exported = directory.0.join("exported.txt");
        std::fs::write(&selected, b"first").unwrap();

        let (_, tokens) = selection(vec![selected.clone()]).unwrap();
        let entry = resolve(tokens[0]).unwrap();
        discard_entries(tokens);
        std::fs::rename(&selected, &renamed).unwrap();
        std::fs::write(&selected, b"other").unwrap();

        assert_eq!(entry.read_range(0, 5).unwrap(), b"first");
        let url = FileTask {
            entry: entry.clone(),
            start: 0,
            len: 5,
            operation: Operation::Url,
        };
        assert_eq!(
            url.run(&AtomicBool::new(false)),
            task_error(FILE_UNAVAILABLE)
        );
        write_range(entry, 1, 3, || open_fixture_export(&exported)).unwrap();
        assert_eq!(std::fs::read(exported).unwrap(), b"irs");
        assert_eq!(std::fs::read(selected).unwrap(), b"other");
    }

    #[test]
    fn a_shortened_source_leaves_the_export_target_untouched() {
        let directory = TestDirectory::new();
        let selected = directory.0.join("selected.txt");
        let target = directory.0.join("export.txt");
        std::fs::write(&selected, b"first").unwrap();
        std::fs::write(&target, b"existing").unwrap();

        let entry = Entry::new(selected.clone()).unwrap();
        std::fs::write(selected, b"x").unwrap();

        assert!(write_range(entry, 0, 5, || open_fixture_export(&target)).is_err());
        assert_eq!(std::fs::read(target).unwrap(), b"existing");
    }

    #[test]
    fn worker_temporary_bytes_are_read_from_the_open_handle() {
        let entry = Entry::temporary("built.txt", "text/plain", b"worker output").unwrap();
        assert_eq!(entry.read_range(0, 13).unwrap(), b"worker output");
        assert_eq!(entry.read_range(7, 6).unwrap(), b"output");
    }

    #[test]
    fn export_to_an_alias_reads_before_truncation() {
        let directory = TestDirectory::new();
        let selected = directory.0.join("selected.txt");
        let alias = directory.0.join("alias.txt");
        std::fs::write(&selected, b"first").unwrap();
        std::fs::hard_link(&selected, &alias).unwrap();

        let entry = Entry::new(selected.clone()).unwrap();
        write_range(entry, 1, 3, || open_fixture_export(&alias)).unwrap();

        assert_eq!(std::fs::read(selected).unwrap(), b"irs");
    }

    #[test]
    fn a_dropped_page_file_box_is_destroyed_once_the_batch_is_published() {
        let directory = TestDirectory::new();
        let file = directory.0.join("tracked.txt");
        std::fs::write(&file, b"payload").unwrap();

        let (_, tokens) = selection(vec![file]).unwrap();
        let token = tokens[0];
        let payload = handles::slot_box(Token(token));
        let base = payload
            .cast::<u8>()
            .wrapping_sub(8)
            .cast::<std::ffi::c_void>();
        assert!(handles::is_slot(base));
        // SAFETY: Roc frees a box at refcount zero through `roc_dealloc`.
        unsafe { crate::roc_platform_abi::roc_dealloc(base, 8) };
        // The batch rule: still usable until the batch is published.
        assert!(resolve(token).is_ok());
        handles::publish_page();
        assert!(resolve(token).is_err());
    }

    #[test]
    fn entry_new_rejects_directories_consistently_with_open_picked() {
        let directory = TestDirectory::new();
        assert!(Entry::new(directory.0.clone()).is_err());
        assert!(Entry::open_picked(&directory.0).is_err());
    }

    #[test]
    fn mint_page_and_mint_job_coordinate_without_panicking_at_cap() {
        use host_handles::memory::NoMemory;
        use host_handles::slot::{AttemptKey, RequestKey};

        let table = Arc::new(KindTable::new(
            KindSpec {
                kind: Kind(251),
                global_cap: 3,
                per_owner_cap: 3,
                sharing: Sharing::Shared,
                resource_byte_cap: 0,
            },
            Arc::new(NoMemory),
        ));
        let reserved = Arc::new(Mutex::new(0usize));
        let entry = Entry::temporary("a.txt", "text/plain", b"hi").unwrap();
        let owner = Owner::Attempt(AttemptKey {
            request: RequestKey(1),
            generation: 1,
        });

        // Reserve 1 slot out of 3: workers can only take 2, never the reserved slot.
        *reserved.lock().unwrap() = 1;
        assert!(mint_job_in(&table, &reserved, 3, owner).is_ok());
        assert!(mint_job_in(&table, &reserved, 3, owner).is_ok());
        assert_eq!(mint_job_in(&table, &reserved, 3, owner), Err(false));

        // Releasing the reservation lets the page take its promised slot cleanly.
        *reserved.lock().unwrap() = 0;
        let mut record = Vec::new();
        let minted = mint_entries_in(&table, &reserved, 3, vec![entry.clone()], &mut record);
        assert_eq!(minted.as_ref().map(Vec::len), Some(1));
        assert!(!record.is_empty());

        // Even if `limit` exceeds the table's actual `global_cap`, hitting
        // `Refused::AtCap` returns `None` and rolls back `record` instead of panicking.
        let mut rolled_back = b"prefix".to_vec();
        let refused = mint_entries_in(&table, &reserved, 10, vec![entry], &mut rolled_back);
        assert!(refused.is_none());
        assert_eq!(rolled_back, b"prefix");
    }

    #[test]
    fn save_file_writes_bytes_and_file_slices_through_bound_destination() {
        let root = std::env::temp_dir().join(format!(
            "roc-save-file-unit-{}-{}",
            std::process::id(),
            next_token()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let stop = AtomicBool::new(false);

        // 1. Write Bytes through TOCTOU-safe Destination.
        let bytes_dest = root.join("export.png");
        let bound = pickers::Destination::bind(&bytes_dest).unwrap();
        let ans = run_save_file_to_destination(
            SavePayload::Bytes(b"\x89PNG\r\n\x1a\nhello".to_vec()),
            bound,
            &stop,
        );
        assert_eq!(ans, save_file_saved_answer("export.png", 13));
        assert_eq!(
            std::fs::read(&bytes_dest).unwrap(),
            b"\x89PNG\r\n\x1a\nhello"
        );

        // 2. Stream a slice of an existing File handle off the UI thread.
        let src_path = root.join("source.bin");
        std::fs::write(&src_path, b"0123456789abcdef").unwrap();
        let entry = Entry::open_picked(&src_path).unwrap();
        let slice_dest = root.join("slice.bin");
        let bound_slice = pickers::Destination::bind(&slice_dest).unwrap();
        let slice_ans = run_save_file_to_destination(
            SavePayload::File {
                entry: entry.clone(),
                start: 4,
                len: 6,
            },
            bound_slice,
            &stop,
        );
        assert_eq!(slice_ans, save_file_saved_answer("slice.bin", 6));
        assert_eq!(std::fs::read(&slice_dest).unwrap(), b"456789");

        // 3. In-place slice save truncates safely without clobbering before reading.
        let bound_inplace = pickers::Destination::bind(&src_path).unwrap();
        let inplace_ans = run_save_file_to_destination(
            SavePayload::File {
                entry,
                start: 10,
                len: 6,
            },
            bound_inplace,
            &stop,
        );
        assert_eq!(inplace_ans, save_file_saved_answer("source.bin", 6));
        assert_eq!(std::fs::read(&src_path).unwrap(), b"abcdef");

        // 4. Cancelled Stop flag aborts before writing.
        let cancelled_stop = AtomicBool::new(true);
        let aborted_dest = root.join("aborted.txt");
        let bound_aborted = pickers::Destination::bind(&aborted_dest).unwrap();
        let aborted_ans = run_save_file_to_destination(
            SavePayload::Bytes(b"never".to_vec()),
            bound_aborted,
            &cancelled_stop,
        );
        assert_eq!(
            aborted_ans,
            save_file_err_answer(SaveFileError::Unavailable)
        );
        assert!(!aborted_dest.exists());

        // 5. OS error classification maps disk-full, access-denied, and invalid-name.
        assert_eq!(
            classify_save_io_error(&io::Error::from_raw_os_error(ERROR_DISK_FULL as i32)),
            SaveFileError::DiskFull
        );
        assert_eq!(
            classify_save_io_error(&io::Error::from_raw_os_error(ERROR_ACCESS_DENIED as i32)),
            SaveFileError::AccessDenied
        );
        assert_eq!(
            classify_save_io_error(&io::Error::from_raw_os_error(ERROR_INVALID_NAME as i32)),
            SaveFileError::InvalidName
        );

        // 6. SaveTarget does not create or truncate on bind, writes once, and cannot double-write.
        let target_new_path = root.join("rejected.txt");
        let bound_new = pickers::Destination::bind(&target_new_path).unwrap();
        let rejected_entry =
            Entry::from_save_target(SaveTargetState::Destination(bound_new), false);
        assert!(!target_new_path.exists());
        drop(rejected_entry);
        assert!(!target_new_path.exists());

        let existing_path = root.join("existing.txt");
        std::fs::write(&existing_path, b"original-data").unwrap();
        let bound_existing = pickers::Destination::bind(&existing_path).unwrap();
        let entry = Entry::from_save_target(SaveTargetState::Destination(bound_existing), false);
        assert_eq!(std::fs::read(&existing_path).unwrap(), b"original-data");
        let state = entry.take_save_target().unwrap();
        let ok_ans = run_save_target_write(SavePayload::Bytes(b"replaced".to_vec()), state, &stop);
        let expected_path = clean_win32_path(existing_path.clone())
            .to_string_lossy()
            .into_owned();
        assert_eq!(
            ok_ans,
            write_save_target_ok_answer("existing.txt", &expected_path, 8)
        );
        assert_eq!(std::fs::read(&existing_path).unwrap(), b"replaced");
        assert!(entry.take_save_target().is_none());

        let _ = std::fs::remove_dir_all(&root);
    }
}
