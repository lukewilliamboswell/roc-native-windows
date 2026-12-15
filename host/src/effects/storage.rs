//! Local key/value storage confined to a host-selected Windows directory.

use std::collections::{BTreeMap, HashMap};
use std::ffi::{OsStr, OsString};
use std::io::{self, Read, Write};
use std::os::windows::ffi::OsStringExt;
use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Condvar, Mutex};
use windows_sys::Win32::System::Com::CoTaskMemFree;
use windows_sys::Win32::UI::Shell::{FOLDERID_LocalAppData, SHGetKnownFolderPath};

use crate::rooted::{self, Directory, single_link};

#[derive(Clone)]
pub(super) struct Local {
    root: PathBuf,
    layout: Vec<OsString>,
}

/// Write one key to disk, or remove it when `value` is `None`.
pub(super) type Persist = fn(&Local, &str, Option<&str>) -> io::Result<()>;

fn persist(local: &Local, key: &str, value: Option<&str>) -> io::Result<()> {
    match value {
        Some(value) => local.write(key, value),
        None => local.remove(key),
    }
}

/// Local storage whose writes and removals run on one background thread,
/// so the UI thread never waits for a file system flush.
///
/// Ordering and durability: a read sees the latest write at once, from an
/// in-memory overlay. The thread persists keys in the order of their last
/// update, and several updates to one key while it is busy write only the
/// last value. Each persisted write is staged, flushed to disk and renamed
/// into place, as before. Dropping the store, which happens when the app
/// exits normally, waits for every queued write. A process that is killed
/// can lose writes from the last moments. A failed write is reported on
/// stderr; its value stays visible to reads for the rest of the session.
pub(super) struct Store {
    local: Arc<Local>,
    shared: Arc<(Mutex<Queue>, Condvar)>,
    thread: Option<std::thread::JoinHandle<()>>,
}

#[derive(Default)]
struct Queue {
    next: u64,
    /// Updates not yet on disk, by key: the update's sequence and value.
    pending: BTreeMap<String, (u64, Option<String>)>,
    /// Updates that failed to persist, still shown to reads.
    failed: HashMap<String, Option<String>>,
    closing: bool,
}

impl Store {
    pub(super) fn start(local: Local) -> Self {
        Self::with_persist(local, persist)
    }

    pub(super) fn with_persist(local: Local, persist: Persist) -> Self {
        let local = Arc::new(local);
        let shared = Arc::new((Mutex::new(Queue::default()), Condvar::new()));
        let thread = std::thread::Builder::new()
            .name("roc-storage".into())
            .spawn({
                let local = Arc::clone(&local);
                let shared = Arc::clone(&shared);
                move || write_queued(&local, &shared, persist)
            })
            .ok();
        Self {
            local,
            shared,
            thread,
        }
    }

    /// Queue a write, or a removal when `value` is `None`.
    pub(super) fn set(&self, key: &str, value: Option<String>) {
        if self.thread.is_none() {
            // No writer thread: persist here, as before.
            if let Err(error) = persist(&self.local, key, value.as_deref()) {
                eprintln!("could not update local storage: {error}");
            }
            return;
        }
        let (queue, wake) = &*self.shared;
        let mut queue = queue.lock().unwrap();
        queue.next += 1;
        let sequence = queue.next;
        queue.failed.remove(key);
        queue.pending.insert(key.to_owned(), (sequence, value));
        crate::observe::GAUGES
            .storage_queued
            .store(queue.pending.len() as u64, Ordering::Relaxed);
        wake.notify_all();
    }

    pub(super) fn read(&self, key: &str) -> io::Result<String> {
        {
            let queue = self.shared.0.lock().unwrap();
            if let Some(value) = queue
                .pending
                .get(key)
                .map(|(_, value)| value)
                .or_else(|| queue.failed.get(key))
            {
                return value.clone().ok_or_else(|| io::ErrorKind::NotFound.into());
            }
        }
        self.local.read(key)
    }

    /// Every queued update is on disk or has failed.
    pub(super) fn idle(&self) -> bool {
        self.shared.0.lock().unwrap().pending.is_empty()
    }

    /// Wait until `idle`.
    #[cfg(test)]
    pub(super) fn flush(&self) {
        let (queue, wake) = &*self.shared;
        let mut queue = queue.lock().unwrap();
        while !queue.pending.is_empty() {
            queue = wake.wait(queue).unwrap();
        }
    }
}

impl Drop for Store {
    fn drop(&mut self) {
        self.shared.0.lock().unwrap().closing = true;
        self.shared.1.notify_all();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

fn write_queued(local: &Local, shared: &(Mutex<Queue>, Condvar), persist: Persist) {
    let (queue, wake) = shared;
    let mut state = queue.lock().unwrap();
    // Whether this thread has written since it last flushed its records.
    let mut wrote = false;
    loop {
        let Some((key, (sequence, value))) = state
            .pending
            .iter()
            .min_by_key(|(_, (sequence, _))| *sequence)
            .map(|(key, entry)| (key.clone(), entry.clone()))
        else {
            if wrote {
                // The queue is drained: hand this batch's records over.
                wrote = false;
                drop(state);
                crate::observe::flush_thread();
                state = queue.lock().unwrap();
                continue;
            }
            if state.closing {
                return;
            }
            state = wake.wait(state).unwrap();
            continue;
        };
        drop(state);
        let result = {
            let _span = crate::work::span_with(crate::work::Span::StorageWrite, sequence);
            persist(local, &key, value.as_deref())
        };
        wrote = true;
        state = queue.lock().unwrap();
        // A newer update to this key stays queued and is written next.
        if state.pending.get(&key).map(|(current, _)| *current) == Some(sequence) {
            state.pending.remove(&key);
            crate::observe::GAUGES
                .storage_queued
                .store(state.pending.len() as u64, Ordering::Relaxed);
            if let Err(error) = result {
                eprintln!("could not update local storage: {error}");
                state.failed.insert(key, value);
            }
        }
        wake.notify_all();
    }
}

static SPEC_ROOT: Mutex<Option<Local>> = Mutex::new(None);

pub(super) fn set_spec_root(root: Option<Local>) {
    *SPEC_ROOT.lock().unwrap() = root;
}

impl Local {
    pub(super) fn databases() -> io::Result<Directory> {
        let mut local = SPEC_ROOT
            .lock()
            .unwrap()
            .clone()
            .or_else(Self::discover)
            .ok_or_else(|| io::Error::other("local database directory unavailable"))?;
        local.layout.pop();
        local.layout.push("db".into());
        local.directory(true)
    }

    pub(super) fn discover() -> Option<Self> {
        let mut path = std::ptr::null_mut();
        // SAFETY: Request the current user's known folder and take ownership of
        // the returned task-memory string, including on failure if supplied.
        let root = unsafe {
            let result =
                SHGetKnownFolderPath(&FOLDERID_LocalAppData, 0, std::ptr::null_mut(), &mut path);
            if path.is_null() {
                return None;
            }
            let folder = (result >= 0)
                .then(|| PathBuf::from(OsString::from_wide(windows_core::PWSTR(path).as_wide())));
            CoTaskMemFree(path.cast());
            folder?
        };
        let executable = std::env::current_exe().ok()?;
        Some(Self {
            root,
            layout: vec![
                "roc-native-windows".into(),
                executable.file_stem()?.to_owned(),
                "storage".into(),
            ],
        })
    }

    pub(super) fn fixture(path: &std::path::Path) -> Option<Self> {
        Some(Self {
            root: path.parent()?.to_path_buf(),
            layout: vec![path.file_name()?.to_owned()],
        })
    }

    pub(super) fn read(&self, key: &str) -> io::Result<String> {
        let name = storage_name(key)?;
        self.read_named(OsStr::new(&name))
    }

    pub(super) fn read_named(&self, name: &OsStr) -> io::Result<String> {
        let mut file = self.directory(false)?.read(name)?;
        single_link(&file)?;
        let mut text = String::new();
        file.read_to_string(&mut text)?;
        Ok(text)
    }

    pub(super) fn write(&self, key: &str, value: &str) -> io::Result<()> {
        let name = storage_name(key)?;
        self.write_named(OsStr::new(&name), value)
    }

    pub(super) fn write_named(&self, name: &OsStr, value: &str) -> io::Result<()> {
        let directory = self.directory(true)?;
        match directory.read(name) {
            Ok(existing) => single_link(&existing)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }

        // Reserve a fresh sibling. Only the staged handle receives bytes; the
        // atomic replacement updates a single entry under the held parent.
        let mut random = [0; 16];
        if !crate::win32::crypto::random(&mut random) {
            return Err(io::Error::other(
                "could not name a local storage staging file",
            ));
        }
        let staging = format!(".{}.tmp", hex(&random));
        let mut file = directory.create_file(OsStr::new(&staging))?;
        let result = file
            .write_all(value.as_bytes())
            .and_then(|()| file.sync_all())
            .and_then(|()| directory.replace(&file, name));
        if result.is_err() {
            let _ = rooted::remove(&file);
        }
        result
    }

    pub(super) fn remove(&self, key: &str) -> io::Result<()> {
        let name = storage_name(key)?;
        let opened = self
            .directory(false)
            .and_then(|directory| directory.open_for_removal(OsStr::new(&name)));
        match opened {
            Ok(file) => {
                single_link(&file)?;
                rooted::remove(&file)
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error),
        }
    }

    fn directory(&self, create: bool) -> io::Result<Directory> {
        let mut directory = Directory::open(&self.root)?;
        for part in &self.layout {
            directory = if create {
                directory.create_subdir(part)?
            } else {
                directory.subdir(part)?
            };
        }
        Ok(directory)
    }
}

fn storage_name(key: &str) -> io::Result<String> {
    let hash = crate::win32::crypto::sha256(key.as_bytes())
        .ok_or_else(|| io::Error::other("could not hash a local storage key"))?;
    Ok(hex(&hash))
}

fn hex(bytes: &[u8]) -> String {
    use std::fmt::Write;

    let mut text = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        let _ = write!(text, "{byte:02x}");
    }
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Fixture(PathBuf);

    impl Fixture {
        fn new(name: &str) -> Self {
            let path = std::env::temp_dir()
                .join(format!("roc-local-storage-{name}-{}", std::process::id()));
            std::fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn storage(&self) -> Local {
            Local::fixture(&self.0.join("storage")).unwrap()
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn slow(local: &Local, key: &str, value: Option<&str>) -> io::Result<()> {
        std::thread::sleep(std::time::Duration::from_millis(100));
        persist(local, key, value)
    }

    /// A disk that blocks every write until the test opens `GATE`, and
    /// records what it wrote, so a test can prove callers never wait for
    /// it without measuring time.
    static GATE: (std::sync::Mutex<bool>, std::sync::Condvar) =
        (std::sync::Mutex::new(false), std::sync::Condvar::new());
    static WRITES: std::sync::Mutex<Vec<(String, Option<String>)>> =
        std::sync::Mutex::new(Vec::new());

    fn gated(local: &Local, key: &str, value: Option<&str>) -> io::Result<()> {
        let (open, wake) = &GATE;
        let guard = open
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let (_open, timeout) = wake
            .wait_timeout_while(guard, std::time::Duration::from_secs(60), |open| !*open)
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        assert!(!timeout.timed_out(), "the test never opened the disk gate");
        WRITES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .push((key.to_owned(), value.map(str::to_owned)));
        persist(local, key, value)
    }

    // effects-5: StorageSet ran the staged write, fsync and rename on the
    // UI thread. Before: 10 writes to a store whose disk takes 100 ms each
    // blocked the caller for about 1 s. Now they queue at once, reads see
    // them immediately and only the latest value per key is written. The
    // disk here blocks until the test opens it, so every set returning
    // while it is shut proves none waits, with no timing to flake.
    #[test]
    fn writes_return_at_once_and_persist_the_last_value_per_key_in_order() {
        let fixture = Fixture::new("writer");
        let store = Store::with_persist(fixture.storage(), gated);
        for index in 0..10 {
            store.set("drag", Some(format!("{index}")));
        }
        store.set("other", Some("kept".into()));
        store.set("gone", Some("soon".into()));
        store.set("gone", None);
        assert_eq!(store.read("drag").unwrap(), "9");
        assert_eq!(store.read("other").unwrap(), "kept");
        assert_eq!(
            store.read("gone").unwrap_err().kind(),
            io::ErrorKind::NotFound
        );
        assert!(!store.idle());
        {
            let (open, wake) = &GATE;
            *open
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = true;
            wake.notify_all();
        }
        store.flush();
        let disk = fixture.storage();
        assert_eq!(disk.read("drag").unwrap(), "9");
        assert_eq!(disk.read("other").unwrap(), "kept");
        assert!(disk.read("gone").is_err());
        // At most the first value, taken before the gate opened, and the
        // last were written to "drag".
        let writes = WRITES
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let drag = writes.iter().filter(|(key, _)| key == "drag").count();
        assert!((1..=2).contains(&drag), "{writes:?}");
        assert_eq!(writes.last().map(|(key, _)| key.as_str()), Some("gone"));
    }

    #[test]
    fn dropping_the_store_waits_for_queued_writes() {
        let fixture = Fixture::new("drop");
        let store = Store::with_persist(fixture.storage(), slow);
        store.set("key", Some("durable".into()));
        drop(store);
        assert_eq!(fixture.storage().read("key").unwrap(), "durable");
    }

    #[test]
    fn reads_legacy_sha256_entries_then_replaces_and_removes_them() {
        let fixture = Fixture::new("legacy");
        let folder = fixture.0.join("storage");
        std::fs::create_dir(&folder).unwrap();
        let entry = folder.join("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824");
        std::fs::write(&entry, "legacy").unwrap();

        let local = fixture.storage();
        assert_eq!(local.read("hello").unwrap(), "legacy");
        local.write("hello", "updated").unwrap();
        assert_eq!(local.read("hello").unwrap(), "updated");
        assert_eq!(std::fs::read_to_string(&entry).unwrap(), "updated");
        assert_eq!(std::fs::read_dir(folder).unwrap().count(), 1);
        local.remove("hello").unwrap();
        local.remove("hello").unwrap();
        assert!(!entry.exists());
    }

    #[test]
    fn finds_the_system_known_folder_and_keeps_the_executable_namespace() {
        let local = Local::discover().unwrap();
        assert!(local.root.is_absolute());
        assert_eq!(local.layout[0], "roc-native-windows");
        let executable = std::env::current_exe().unwrap();
        assert_eq!(local.layout[1], executable.file_stem().unwrap());
        assert_eq!(local.layout[2], "storage");
    }

    #[test]
    fn failed_replacement_keeps_existing_bytes_and_cleans_its_stage() {
        use std::os::windows::fs::OpenOptionsExt;
        use windows_sys::Win32::Storage::FileSystem::{FILE_SHARE_READ, FILE_SHARE_WRITE};

        let fixture = Fixture::new("busy");
        let local = fixture.storage();
        local.write("key", "original").unwrap();
        let folder = fixture.0.join("storage");
        let entry = folder.join(storage_name("key").unwrap());
        let locked = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
            .open(&entry)
            .unwrap();
        assert!(local.write("key", "replacement").is_err());
        assert_eq!(local.read("key").unwrap(), "original");
        assert_eq!(std::fs::read_dir(folder).unwrap().count(), 1);
        drop(locked);
        local.write("key", "replacement").unwrap();
    }

    #[test]
    fn creates_missing_directories_and_contains_arbitrary_keys() {
        let fixture = Fixture::new("create");
        let local = Local {
            root: fixture.0.clone(),
            layout: ["host", "app", "storage"].map(OsString::from).to_vec(),
        };
        let key = r"..\..\external.txt";
        local.remove(key).unwrap();
        local.write(key, "stored").unwrap();
        assert_eq!(local.read(key).unwrap(), "stored");
        assert!(!fixture.0.join("external.txt").exists());
    }

    #[test]
    fn refuses_hard_linked_entries_and_leaves_external_bytes_unchanged() {
        let fixture = Fixture::new("linked");
        let local = fixture.storage();
        let outer = fixture.0.join("outer.txt");
        std::fs::write(&outer, "outside").unwrap();
        let folder = fixture.0.join("storage");
        std::fs::create_dir(&folder).unwrap();
        let link = folder.join(storage_name("key").unwrap());
        std::fs::hard_link(&outer, &link).unwrap();

        assert!(local.read("key").is_err());
        assert!(local.write("key", "replacement").is_err());
        assert!(local.remove("key").is_err());
        assert_eq!(std::fs::read_to_string(outer).unwrap(), "outside");
        assert!(link.exists());
    }
}
