//! Native Win32 file watcher (`Files.watch_paths`) backed by overlapped
//! `ReadDirectoryChangesW` on unique parent directories, filtered to exact
//! watched paths with per-path debouncing and Excel `~$*` filtering.

use std::collections::{BTreeMap, HashMap};
use std::mem::offset_of;
use std::path::{Path, PathBuf};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, mpsc};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use windows_sys::Win32::Foundation::{
    CloseHandle, GetLastError, HANDLE, INVALID_HANDLE_VALUE, WAIT_TIMEOUT,
};
use windows_sys::Win32::Storage::FileSystem::{
    CreateFileW, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OVERLAPPED, FILE_LIST_DIRECTORY,
    FILE_NOTIFY_CHANGE_CREATION, FILE_NOTIFY_CHANGE_FILE_NAME, FILE_NOTIFY_CHANGE_LAST_WRITE,
    FILE_NOTIFY_CHANGE_SIZE, FILE_NOTIFY_INFORMATION, FILE_SHARE_DELETE, FILE_SHARE_READ,
    FILE_SHARE_WRITE, OPEN_EXISTING, ReadDirectoryChangesW,
};
use windows_sys::Win32::System::IO::{
    CancelIoEx, CreateIoCompletionPort, GetQueuedCompletionStatus, OVERLAPPED,
    PostQueuedCompletionStatus,
};

use super::bookmarks;
use super::put_string;
use crate::wire::{Reader, service_answer};

pub(crate) const KIND_WATCH_PATHS: u16 = 66;
pub(crate) const TAG_WATCH_EVENT: u16 = 266;
pub(crate) const TAG_WATCH_ERROR: u16 = 267;

pub(crate) const ERR_INVALID_PATH: u8 = 1;
pub(crate) const ERR_UNAVAILABLE: u8 = 2;
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) const ERR_REFUSED: u8 = 3;
pub(crate) const ERR_NOT_GRANTED: u8 = 253;

pub(crate) const CHANGE_MODIFIED: u8 = 0;
pub(crate) const CHANGE_REMOVED: u8 = 1;

const MAX_WATCHED_PATHS: usize = 4096;
const MAX_DEBOUNCE_MS: u32 = 60_000;
const DIR_BUFFER_BYTES: usize = 64 * 1024;
const CANCEL_COMPLETION_KEY: usize = 0;
const NOTIFY_FILTER: u32 = FILE_NOTIFY_CHANGE_FILE_NAME
    | FILE_NOTIFY_CHANGE_LAST_WRITE
    | FILE_NOTIFY_CHANGE_SIZE
    | FILE_NOTIFY_CHANGE_CREATION;

pub(crate) struct WatchRequest {
    pub(crate) debounce: Duration,
    pub(crate) raw_paths: Vec<String>,
}

pub(crate) fn parse_request(
    handles: &[u64],
    reader: &mut Reader<'_>,
) -> crate::Result<WatchRequest> {
    if !handles.is_empty() {
        return Err("file watch request takes no handles".into());
    }
    let debounce_ms = reader.u32()?.min(MAX_DEBOUNCE_MS);
    let count = reader.u32()? as usize;
    if count > MAX_WATCHED_PATHS {
        return Err("too many watched paths".into());
    }
    let mut raw_paths = Vec::with_capacity(count);
    for _ in 0..count {
        raw_paths.push(reader.string()?.to_owned());
    }
    Ok(WatchRequest {
        debounce: Duration::from_millis(u64::from(debounce_ms)),
        raw_paths,
    })
}

pub(crate) fn encode_event(path: &str, kind: u8) -> Vec<u8> {
    let mut body = Vec::with_capacity(5 + path.len());
    body.push(kind);
    put_string(&mut body, path);
    service_answer(false, TAG_WATCH_EVENT, 0, &body)
}

pub(crate) fn encode_error(code: u8) -> Vec<u8> {
    service_answer(true, TAG_WATCH_ERROR, 0, &[code])
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct WatchedTarget {
    /// Lowercase filename for case-insensitive Windows matching.
    match_name: String,
    /// Exact path string returned to Roc when this file changes.
    caller_path: String,
    /// Normalized filesystem path for existence checks.
    full_path: PathBuf,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct ParentGroup {
    dir_path: PathBuf,
    targets: Vec<WatchedTarget>,
}

/// Returns `true` for Excel lock/temporary files (`~$*`).
pub(crate) fn is_ignored_temp_name(name: &str) -> bool {
    let leaf = name.rsplit(['\\', '/']).next().unwrap_or(name);
    leaf.starts_with("~$")
}

fn normalize_match_key(path: &Path) -> String {
    path.to_string_lossy().to_lowercase()
}

fn group_paths(
    raw_paths: &[String],
    allow_relative: bool,
) -> std::result::Result<Vec<ParentGroup>, u8> {
    let mut seen_paths = std::collections::HashSet::<String>::new();
    let mut by_dir = BTreeMap::<String, (PathBuf, Vec<WatchedTarget>)>::new();

    for raw in raw_paths {
        let validated =
            bookmarks::validate_path(raw, allow_relative).map_err(|_| ERR_INVALID_PATH)?;
        let Some(parent) = validated.parent().filter(|p| !p.as_os_str().is_empty()) else {
            return Err(ERR_INVALID_PATH);
        };
        let Some(file_name) = validated.file_name().and_then(|n| n.to_str()) else {
            return Err(ERR_INVALID_PATH);
        };
        if file_name.is_empty() {
            return Err(ERR_INVALID_PATH);
        }
        let full_key = normalize_match_key(&validated);
        if !seen_paths.insert(full_key) {
            continue;
        }
        let dir_key = normalize_match_key(parent);
        let entry = by_dir
            .entry(dir_key)
            .or_insert_with(|| (parent.to_path_buf(), Vec::new()));
        entry.1.push(WatchedTarget {
            match_name: file_name.to_lowercase(),
            caller_path: raw.clone(),
            full_path: validated,
        });
    }

    Ok(by_dir
        .into_values()
        .map(|(dir_path, targets)| ParentGroup { dir_path, targets })
        .collect())
}

/// Parse a raw `FILE_NOTIFY_INFORMATION` buffer into UTF-16-decoded relative file names.
pub(crate) fn parse_notify_records(bytes: &[u8]) -> Vec<String> {
    let mut names = Vec::new();
    let mut offset = 0usize;
    let name_offset = offset_of!(FILE_NOTIFY_INFORMATION, FileName);
    while offset + name_offset <= bytes.len() {
        let slice = &bytes[offset..];
        let next_entry = u32::from_le_bytes(slice[0..4].try_into().unwrap()) as usize;
        let name_bytes_len = u32::from_le_bytes(slice[8..12].try_into().unwrap()) as usize;
        if name_bytes_len >= 2
            && name_bytes_len.is_multiple_of(2)
            && name_offset + name_bytes_len <= slice.len()
        {
            let units: Vec<u16> = slice[name_offset..name_offset + name_bytes_len]
                .as_chunks::<2>()
                .0
                .iter()
                .map(|&pair| u16::from_le_bytes(pair))
                .collect();
            names.push(String::from_utf16_lossy(&units));
        }
        if next_entry == 0 {
            break;
        }
        let Some(next) = offset.checked_add(next_entry) else {
            break;
        };
        if next <= offset || next >= bytes.len() {
            break;
        }
        offset = next;
    }
    names
}

struct HandleGuard(HANDLE);

// SAFETY: Win32 directory and IOCP handles are owned exclusively and safe to
// move to the watcher thread or close on drop.
unsafe impl Send for HandleGuard {}
// SAFETY: Shared `HandleGuard` for IOCP is only passed to thread-safe Win32
// `PostQueuedCompletionStatus` / `CloseHandle`.
unsafe impl Sync for HandleGuard {}

impl Drop for HandleGuard {
    fn drop(&mut self) {
        if !self.0.is_null() && self.0 != INVALID_HANDLE_VALUE {
            // SAFETY: Handle is owned by this guard and closed once.
            unsafe { CloseHandle(self.0) };
        }
    }
}

struct DirWatcher {
    handle: HandleGuard,
    targets: Vec<WatchedTarget>,
    overlapped: Box<OVERLAPPED>,
    buffer: Vec<u8>,
    pending: bool,
}

// SAFETY: `DirWatcher` owns `handle`, boxed `overlapped`, and `buffer`
// exclusively; moving it once to the watcher thread preserves heap addresses
// of `overlapped` and `buffer`.
unsafe impl Send for DirWatcher {}

impl DirWatcher {
    fn arm(&mut self) -> bool {
        *self.overlapped = Default::default();
        // SAFETY: `self.handle`, `self.buffer`, and boxed `self.overlapped` stay
        // pinned at stable addresses for the lifetime of the pending I/O, and
        // `cancel_and_drain` waits for completion before `DirWatcher` drops.
        let ok = unsafe {
            ReadDirectoryChangesW(
                self.handle.0,
                self.buffer.as_mut_ptr().cast(),
                self.buffer.len() as u32,
                0, // bWatchSubtree = FALSE: watch this parent directory only
                NOTIFY_FILTER,
                null_mut(),
                &raw mut *self.overlapped,
                None,
            )
        };
        self.pending = ok != 0;
        self.pending
    }

    fn cancel(&mut self) {
        if !self.pending {
            return;
        }
        // SAFETY: Cancels the pending overlapped `ReadDirectoryChangesW` on `self.handle`;
        // completion is drained through the owning IOCP before dropping `self`.
        unsafe {
            CancelIoEx(self.handle.0, &raw mut *self.overlapped);
        }
    }
}

fn open_dir_for_watch(path: &Path) -> std::result::Result<HandleGuard, u8> {
    let mut wide: Vec<u16> = path.as_os_str().to_string_lossy().encode_utf16().collect();
    wide.push(0);
    // SAFETY: Null-terminated UTF-16 path; handle is wrapped in `HandleGuard`.
    let handle = unsafe {
        CreateFileW(
            wide.as_ptr(),
            FILE_LIST_DIRECTORY,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            null_mut(),
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
            null_mut(),
        )
    };
    if handle == INVALID_HANDLE_VALUE || handle.is_null() {
        return Err(ERR_UNAVAILABLE);
    }
    Ok(HandleGuard(handle))
}

struct LiveWatch {
    stopped: Arc<AtomicBool>,
    iocp: Arc<HandleGuard>,
    thread: Option<JoinHandle<()>>,
}

impl LiveWatch {
    fn stop(&mut self) {
        self.stopped.store(true, Ordering::Release);
        // SAFETY: `self.iocp` remains open via `Arc<HandleGuard>` while posting
        // the wake-up completion packet.
        unsafe {
            PostQueuedCompletionStatus(self.iocp.0, 0, CANCEL_COMPLETION_KEY, null_mut());
        }
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

impl Drop for LiveWatch {
    fn drop(&mut self) {
        self.stop();
    }
}

enum SubKind {
    Live(#[allow(dead_code)] LiveWatch),
    Simulated { targets: Vec<WatchedTarget> },
}

pub(in crate::effects) struct Watches {
    subs: HashMap<u32, SubKind>,
    incoming_send: mpsc::Sender<(u32, Vec<u8>)>,
    incoming_recv: mpsc::Receiver<(u32, Vec<u8>)>,
}

impl Default for Watches {
    fn default() -> Self {
        let (incoming_send, incoming_recv) = mpsc::channel();
        Self {
            subs: HashMap::new(),
            incoming_send,
            incoming_recv,
        }
    }
}

impl Watches {
    pub(in crate::effects) fn subscribe(
        &mut self,
        id: u32,
        req: WatchRequest,
        simulated: bool,
    ) -> std::result::Result<(), u8> {
        let groups = group_paths(&req.raw_paths, simulated)?;
        if simulated {
            let targets = groups.into_iter().flat_map(|g| g.targets).collect();
            self.subs.insert(id, SubKind::Simulated { targets });
            return Ok(());
        }
        if groups.is_empty() {
            // Empty watch list: keep subscription idle until cancelled/replaced.
            self.subs.insert(
                id,
                SubKind::Simulated {
                    targets: Vec::new(),
                },
            );
            return Ok(());
        }

        // SAFETY: Create a standalone IOCP with 1 concurrent thread.
        let raw_iocp = unsafe { CreateIoCompletionPort(INVALID_HANDLE_VALUE, null_mut(), 0, 1) };
        if raw_iocp.is_null() {
            return Err(ERR_UNAVAILABLE);
        }
        let iocp = Arc::new(HandleGuard(raw_iocp));

        let mut dirs = Vec::with_capacity(groups.len());
        for (idx, group) in groups.into_iter().enumerate() {
            let handle = open_dir_for_watch(&group.dir_path)?;
            let completion_key = idx + 1;
            // SAFETY: Associates the overlapped directory handle with `iocp`.
            let associated = unsafe { CreateIoCompletionPort(handle.0, iocp.0, completion_key, 0) };
            if associated.is_null() {
                return Err(ERR_UNAVAILABLE);
            }
            dirs.push(DirWatcher {
                handle,
                targets: group.targets,
                overlapped: Box::default(),
                buffer: vec![0u8; DIR_BUFFER_BYTES],
                pending: false,
            });
        }

        for dir in &mut dirs {
            if !dir.arm() {
                return Err(ERR_UNAVAILABLE);
            }
        }

        let stopped = Arc::new(AtomicBool::new(false));
        let thread_stopped = Arc::clone(&stopped);
        let thread_iocp = Arc::clone(&iocp);
        let sender = self.incoming_send.clone();
        let debounce = req.debounce;

        let thread = std::thread::Builder::new()
            .name(format!("file-watch-{id}"))
            .spawn(move || {
                run_watch_loop(id, dirs, debounce, thread_stopped, thread_iocp, sender);
            })
            .map_err(|_| ERR_UNAVAILABLE)?;

        self.subs.insert(
            id,
            SubKind::Live(LiveWatch {
                stopped,
                iocp,
                thread: Some(thread),
            }),
        );
        Ok(())
    }

    pub(in crate::effects) fn cancel(&mut self, id: u32) -> bool {
        self.subs.remove(&id).is_some()
    }

    pub(in crate::effects) fn poll(&mut self, answers: &mut Vec<(u32, Vec<u8>)>) {
        while let Ok((id, payload)) = self.incoming_recv.try_recv() {
            if self.subs.contains_key(&id) {
                answers.push((id, payload));
            }
        }
    }

    pub(in crate::effects) fn simulate_event(
        &self,
        raw_path: &str,
        kind: u8,
        answers: &mut Vec<(u32, Vec<u8>)>,
    ) -> crate::Result<()> {
        let normalized = bookmarks::validate_path(raw_path, true)
            .map_err(|_| format!("invalid simulated watch path {raw_path:?}"))?;
        let key = normalize_match_key(&normalized);
        for (&id, sub) in &self.subs {
            if let SubKind::Simulated { targets } = sub {
                for target in targets {
                    if normalize_match_key(&target.full_path) == key {
                        answers.push((id, encode_event(&target.caller_path, kind)));
                    }
                }
            }
        }
        Ok(())
    }
}

fn run_watch_loop(
    sub_id: u32,
    mut dirs: Vec<DirWatcher>,
    debounce: Duration,
    stopped: Arc<AtomicBool>,
    iocp: Arc<HandleGuard>,
    sender: mpsc::Sender<(u32, Vec<u8>)>,
) {
    // Keyed by `(dir_idx, target_idx)` -> debounce fire deadline.
    let mut pending_debounce = HashMap::<(usize, usize), Instant>::new();

    while !stopped.load(Ordering::Acquire) {
        let now = Instant::now();
        let mut due_keys = Vec::new();
        let mut earliest: Option<Instant> = None;
        for (&key, &deadline) in &pending_debounce {
            if deadline <= now {
                due_keys.push(key);
            } else {
                earliest = Some(match earliest {
                    Some(prev) => prev.min(deadline),
                    None => deadline,
                });
            }
        }
        for key in due_keys {
            pending_debounce.remove(&key);
            let target = &dirs[key.0].targets[key.1];
            let event_kind = if std::fs::symlink_metadata(&target.full_path).is_ok() {
                CHANGE_MODIFIED
            } else {
                CHANGE_REMOVED
            };
            let packet = encode_event(&target.caller_path, event_kind);
            if sender.send((sub_id, packet)).is_err() {
                return;
            }
            crate::win32::wake_pump();
        }

        let timeout_ms = match earliest {
            Some(deadline) => {
                let wait = deadline.saturating_duration_since(Instant::now());
                u32::try_from(wait.as_millis()).unwrap_or(u32::MAX).max(1)
            }
            None => u32::MAX, // INFINITE
        };

        let mut bytes: u32 = 0;
        let mut completion_key: usize = 0;
        let mut ov_ptr: *mut OVERLAPPED = null_mut();
        // SAFETY: `iocp` is live via `Arc<HandleGuard>`.
        let ok = unsafe {
            GetQueuedCompletionStatus(
                iocp.0,
                &raw mut bytes,
                &raw mut completion_key,
                &raw mut ov_ptr,
                timeout_ms,
            )
        };
        if stopped.load(Ordering::Acquire) {
            break;
        }
        if ok == 0 {
            // SAFETY: Read Win32 error code on timeout vs fatal IOCP error.
            let err = unsafe { GetLastError() };
            if err == WAIT_TIMEOUT {
                continue;
            }
            if ov_ptr.is_null() {
                let _ = sender.send((sub_id, encode_error(ERR_UNAVAILABLE)));
                crate::win32::wake_pump();
                break;
            }
        }
        if completion_key == CANCEL_COMPLETION_KEY {
            if ov_ptr.is_null() {
                break;
            }
            continue;
        }
        let dir_idx = completion_key - 1;
        let Some(dir) = dirs.get_mut(dir_idx) else {
            continue;
        };
        dir.pending = false;

        let event_time = Instant::now();
        let fire_at = event_time + debounce;
        if bytes == 0 {
            // Buffer overflow or directory-level notify: schedule all targets in this dir.
            for target_idx in 0..dir.targets.len() {
                pending_debounce.insert((dir_idx, target_idx), fire_at);
            }
        } else {
            let count = (bytes as usize).min(dir.buffer.len());
            let changed_names = parse_notify_records(&dir.buffer[..count]);
            for name in changed_names {
                if is_ignored_temp_name(&name) {
                    continue;
                }
                let lower = name.to_lowercase();
                for (target_idx, target) in dir.targets.iter().enumerate() {
                    if target.match_name == lower {
                        pending_debounce.insert((dir_idx, target_idx), fire_at);
                    }
                }
            }
        }

        if !dir.arm() {
            let _ = sender.send((sub_id, encode_error(ERR_UNAVAILABLE)));
            crate::win32::wake_pump();
            break;
        }
    }

    // Cancel and drain any still-armed overlapped `ReadDirectoryChangesW` operations
    // via `iocp` before `dirs` drops, ensuring Windows never touches freed buffers.
    for dir in &mut dirs {
        dir.cancel();
    }
    let drain_deadline = Instant::now() + Duration::from_secs(2);
    while dirs.iter().any(|dir| dir.pending) {
        let remaining = drain_deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            break;
        }
        let wait_ms = u32::try_from(remaining.as_millis()).unwrap_or(1000).max(1);
        let mut bytes: u32 = 0;
        let mut completion_key: usize = 0;
        let mut ov_ptr: *mut OVERLAPPED = null_mut();
        // SAFETY: `iocp` remains open while draining cancelled completions.
        let ok = unsafe {
            GetQueuedCompletionStatus(
                iocp.0,
                &raw mut bytes,
                &raw mut completion_key,
                &raw mut ov_ptr,
                wait_ms,
            )
        };
        if ok == 0 && ov_ptr.is_null() {
            break;
        }
        if completion_key > 0
            && let Some(dir) = dirs.get_mut(completion_key - 1)
        {
            dir.pending = false;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire::Reader;

    struct Scratch(PathBuf);

    impl Scratch {
        fn new(label: &str) -> Self {
            let path = std::env::temp_dir().join(format!(
                "roc-file-watch-{label}-{}-{}",
                std::process::id(),
                super::super::files::next_token()
            ));
            std::fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn groups_unique_parent_directories_and_ignores_excel_lock_files() {
        assert!(is_ignored_temp_name("~$Rates.xlsx"));
        assert!(is_ignored_temp_name(r"sub\~$Book.xlsx"));
        assert!(!is_ignored_temp_name("Rates.xlsx"));

        let scratch = Scratch::new("group");
        let sub = scratch.0.join("sub");
        std::fs::create_dir(&sub).unwrap();
        let p1 = scratch.0.join("Rates.xlsx");
        let p1_dup = scratch.0.join("rates.xlsx");
        let p2 = scratch.0.join("Master.xlsx");
        let p3 = sub.join("Zone.xlsx");

        let groups = group_paths(
            &[
                p1.to_string_lossy().into_owned(),
                p1_dup.to_string_lossy().into_owned(),
                p2.to_string_lossy().into_owned(),
                p3.to_string_lossy().into_owned(),
            ],
            false,
        )
        .unwrap();
        assert_eq!(groups.len(), 2);
        let total_targets: usize = groups.iter().map(|g| g.targets.len()).sum();
        assert_eq!(total_targets, 3);
        assert_eq!(
            group_paths(&[r"\\.\PhysicalDrive0".to_owned()], false),
            Err(ERR_INVALID_PATH)
        );
        assert_eq!(
            group_paths(&[r"C:\".to_owned()], false),
            Err(ERR_INVALID_PATH)
        );
    }

    #[test]
    fn watches_exact_paths_debounces_atomic_saves_and_ignores_other_files() {
        let scratch = Scratch::new("live");
        let watched = scratch.0.join("Rates.xlsx");
        let unwatched = scratch.0.join("Notes.txt");
        let excel_lock = scratch.0.join("~$Rates.xlsx");
        let temp_atomic = scratch.0.join("Rates.tmp");
        std::fs::write(&watched, b"v1").unwrap();

        let watched_str = watched.to_string_lossy().into_owned();
        let mut watches = Watches::default();
        watches
            .subscribe(
                7,
                WatchRequest {
                    debounce: Duration::from_millis(80),
                    raw_paths: vec![watched_str.clone()],
                },
                false,
            )
            .unwrap();

        // Unwatched files and Excel temp locks must not trigger events.
        std::fs::write(&unwatched, b"ignored").unwrap();
        std::fs::write(&excel_lock, b"lock").unwrap();
        std::thread::sleep(Duration::from_millis(160));
        let mut early = Vec::new();
        watches.poll(&mut early);
        assert!(
            early.is_empty(),
            "expected no events for unwatched/lock files"
        );

        // Atomic write-temp-and-rename replacement on `watched` debounces into Modified.
        std::fs::write(&temp_atomic, b"v2").unwrap();
        std::fs::remove_file(&watched).unwrap();
        std::fs::rename(&temp_atomic, &watched).unwrap();

        let deadline = Instant::now() + Duration::from_secs(3);
        let mut events = Vec::new();
        while Instant::now() < deadline {
            watches.poll(&mut events);
            if !events.is_empty() {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(!events.is_empty(), "expected debounced watch event");
        let (sub_id, packet) = &events[0];
        assert_eq!(*sub_id, 7);
        let mut reader = Reader::new(packet);
        let opcode = reader.u8().unwrap();
        let ends = reader.u8().unwrap();
        let tag = reader.u16().unwrap();
        let _handles = reader.u32().unwrap();
        let _len = reader.u32().unwrap();
        let kind = reader.u8().unwrap();
        let path = reader.string().unwrap();
        assert_eq!(opcode, 32);
        assert_eq!(ends, 0);
        assert_eq!(tag, TAG_WATCH_EVENT);
        assert_eq!(kind, CHANGE_MODIFIED);
        assert_eq!(path, watched_str);

        // Removing the watched file emits Removed after debounce.
        std::fs::remove_file(&watched).unwrap();
        let deadline = Instant::now() + Duration::from_secs(3);
        let mut removed_events = Vec::new();
        while Instant::now() < deadline {
            watches.poll(&mut removed_events);
            if !removed_events.is_empty() {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(!removed_events.is_empty(), "expected Removed watch event");
        let mut reader = Reader::new(&removed_events[0].1);
        let _ = (
            reader.u8(),
            reader.u8(),
            reader.u16(),
            reader.u32(),
            reader.u32(),
        );
        assert_eq!(reader.u8().unwrap(), CHANGE_REMOVED);
        assert_eq!(reader.string().unwrap(), watched_str);

        assert!(watches.cancel(7));
    }
}
