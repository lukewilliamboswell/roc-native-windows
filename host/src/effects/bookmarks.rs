//! Persisted folder capability bookmarks and desktop path-based open helpers.

use std::collections::BTreeMap;
use std::ffi::OsStr;
use std::io;
use std::path::{Component, Path, PathBuf, Prefix};

use super::storage;
use crate::wire::service_answer;

const BOOKMARKS_FILE: &str = "bookmarks.tsv";
const MAX_PATH_BYTES: usize = 32_767;
pub(super) const OPEN_TIMEOUT_MS: u32 = 10_000;

pub(super) const BOOKMARK_NOT_FOUND: u8 = 1;
pub(super) const BOOKMARK_UNAVAILABLE: u8 = 2;
/// Reopening outlived `OPEN_TIMEOUT_MS`.
pub(super) const BOOKMARK_TIMED_OUT: u8 = 3;
/// The host could not run the reopen: its work queue was full or the open
/// ended without an answer.
pub(super) const BOOKMARK_REFUSED: u8 = 4;
/// `Grants.files` was not registered.
pub(super) const BOOKMARK_NOT_GRANTED: u8 = 253;

pub(super) const PATH_NOT_FOUND: u8 = 1;
pub(super) const PATH_WRONG_KIND: u8 = 2;
pub(super) const PATH_INVALID: u8 = 3;
pub(super) const PATH_ACCESS_DENIED: u8 = 4;
pub(super) const PATH_UNAVAILABLE: u8 = 5;
/// The open outlived `OPEN_TIMEOUT_MS`.
pub(super) const PATH_TIMED_OUT: u8 = 6;
/// The host could not run the open: its work queue was full or the open
/// ended without an answer.
pub(super) const PATH_REFUSED: u8 = 7;
/// Windows reported a sharing or lock violation on the target path.
pub(super) const PATH_SHARING_VIOLATION: u8 = 8;
/// `Grants.files` was not registered.
pub(super) const PATH_NOT_GRANTED: u8 = 253;

const ERROR_FILE_NOT_FOUND: i32 = 2;
const ERROR_PATH_NOT_FOUND: i32 = 3;
const ERROR_ACCESS_DENIED: i32 = 5;
const ERROR_SHARING_VIOLATION: i32 = 32;
const ERROR_LOCK_VIOLATION: i32 = 33;
const ERROR_BAD_NETPATH: i32 = 53;
const ERROR_BAD_NET_NAME: i32 = 67;
const ERROR_INVALID_NAME: i32 = 123;
const ERROR_BAD_PATHNAME: i32 = 161;
const ERROR_FILENAME_EXCED_RANGE: i32 = 206;
const ERROR_DIRECTORY: i32 = 267;

/// Persisted mapping from opaque capability tokens (`bm-<32 hex>`) to validated
/// filesystem paths, stored alongside the app's local storage.
pub(super) struct Store {
    local: storage::Local,
    entries: BTreeMap<String, PathBuf>,
}

impl Store {
    pub(super) fn new(local: storage::Local) -> Self {
        let entries = match local.read_named(OsStr::new(BOOKMARKS_FILE)) {
            Ok(text) => parse_bookmarks(&text),
            Err(_) => BTreeMap::new(),
        };
        Self { local, entries }
    }

    /// Return an existing bookmark token for `path`, or mint and persist a new one.
    pub(super) fn bookmark(&mut self, path: &Path) -> io::Result<String> {
        let raw = path.to_str().ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidInput, "path is not valid UTF-8")
        })?;
        let normalized = validate_path(raw, false).map_err(|_| {
            io::Error::new(io::ErrorKind::InvalidInput, "path cannot be bookmarked")
        })?;
        let target_key = path_key(&normalized);
        if let Some((token, _)) = self
            .entries
            .iter()
            .find(|(_, existing)| path_key(existing) == target_key)
        {
            return Ok(token.clone());
        }
        let token = loop {
            let candidate = mint_token()?;
            if !self.entries.contains_key(&candidate) {
                break candidate;
            }
        };
        self.entries.insert(token.clone(), normalized);
        let serialized = format_bookmarks(&self.entries);
        if let Err(error) = self
            .local
            .write_named(OsStr::new(BOOKMARKS_FILE), &serialized)
        {
            self.entries.remove(&token);
            return Err(error);
        }
        Ok(token)
    }

    /// Look up the folder path previously persisted for `token`.
    pub(super) fn lookup(&self, token: &str) -> Option<&Path> {
        if !valid_token(token) {
            return None;
        }
        self.entries.get(token).map(PathBuf::as_path)
    }
}

/// Validate and normalize a user- or app-supplied Windows path.
///
/// Accepts local drive-letter paths (`C:\...`) and UNC paths (`\\server\share\...`).
/// In spec mode (`allow_relative == true`), relative paths are resolved against the
/// current working directory. Rejects empty paths, control characters (including NUL),
/// raw device / verbatim prefixes (`\\.\`, `\\?\`, `\??\`), `..` traversal components,
/// reserved device names, and NTFS alternate data streams.
pub(super) fn validate_path(raw: &str, allow_relative: bool) -> Result<PathBuf, u8> {
    if raw.is_empty() || raw.len() > MAX_PATH_BYTES || raw.chars().any(|c| c < ' ') {
        return Err(PATH_INVALID);
    }
    if has_disallowed_prefix(raw) {
        return Err(PATH_INVALID);
    }
    if raw.split(['\\', '/']).any(|segment| segment == "..") {
        return Err(PATH_INVALID);
    }

    let mut components = Path::new(raw).components();
    match components.next() {
        Some(Component::Prefix(prefix)) => match prefix.kind() {
            Prefix::Disk(drive) if drive.is_ascii_alphabetic() => {
                if components.next() != Some(Component::RootDir) {
                    return Err(PATH_INVALID);
                }
                let mut out =
                    PathBuf::from(format!("{}:\\", char::from(drive.to_ascii_uppercase())));
                append_validated_tail(&mut out, components)?;
                Ok(out)
            }
            Prefix::UNC(server, share) => {
                let server = server.to_str().ok_or(PATH_INVALID)?;
                let share = share.to_str().ok_or(PATH_INVALID)?;
                if !valid_unc_segment(server) || !valid_unc_segment(share) {
                    return Err(PATH_INVALID);
                }
                if components.next() != Some(Component::RootDir) {
                    return Err(PATH_INVALID);
                }
                let mut out = PathBuf::from(format!(r"\\{server}\{share}"));
                append_validated_tail(&mut out, components)?;
                Ok(out)
            }
            _ => Err(PATH_INVALID),
        },
        Some(Component::RootDir) | Some(Component::ParentDir) | None => Err(PATH_INVALID),
        Some(first @ (Component::Normal(_) | Component::CurDir)) => {
            if !allow_relative {
                return Err(PATH_INVALID);
            }
            let base = std::env::current_dir().map_err(|_| PATH_UNAVAILABLE)?;
            let base_str = base.to_str().ok_or(PATH_UNAVAILABLE)?;
            let mut out = validate_path(base_str, false)?;
            append_validated_tail(&mut out, std::iter::once(first).chain(components))?;
            Ok(out)
        }
    }
}

pub(super) fn path_ok(path: &str) -> Vec<u8> {
    service_answer(true, 53, 0, path.as_bytes())
}

pub(super) fn path_err() -> Vec<u8> {
    service_answer(true, 54, 0, &[])
}

pub(super) fn path_not_granted() -> Vec<u8> {
    service_answer(true, 54, 0, &[253])
}

pub(super) fn bookmark_ok(token: &str) -> Vec<u8> {
    service_answer(true, 55, 0, token.as_bytes())
}

pub(super) fn bookmark_err() -> Vec<u8> {
    service_answer(true, 56, 0, &[])
}

pub(super) fn bookmark_not_granted() -> Vec<u8> {
    service_answer(true, 56, 0, &[253])
}

pub(super) fn open_bookmark_err(code: u8) -> Vec<u8> {
    service_answer(true, 58, 0, &[code])
}

pub(super) fn open_folder_err(code: u8) -> Vec<u8> {
    service_answer(true, 60, 0, &[code])
}

pub(super) fn open_file_err(code: u8) -> Vec<u8> {
    service_answer(true, 62, 0, &[code])
}

pub(super) fn is_not_found(error: &io::Error) -> bool {
    error.kind() == io::ErrorKind::NotFound
        || matches!(
            error.raw_os_error(),
            Some(
                ERROR_FILE_NOT_FOUND
                    | ERROR_PATH_NOT_FOUND
                    | ERROR_BAD_NETPATH
                    | ERROR_BAD_NET_NAME
            )
        )
}

pub(super) fn classify_folder_error(error: &io::Error) -> u8 {
    if is_not_found(error) {
        return PATH_NOT_FOUND;
    }
    if error.kind() == io::ErrorKind::NotADirectory || error.raw_os_error() == Some(ERROR_DIRECTORY)
    {
        return PATH_WRONG_KIND;
    }
    classify_common_error(error)
}

pub(super) fn classify_file_error(error: &io::Error) -> u8 {
    if is_not_found(error) {
        return PATH_NOT_FOUND;
    }
    if error.kind() == io::ErrorKind::IsADirectory {
        return PATH_WRONG_KIND;
    }
    classify_common_error(error)
}

fn classify_common_error(error: &io::Error) -> u8 {
    if matches!(
        error.raw_os_error(),
        Some(ERROR_SHARING_VIOLATION | ERROR_LOCK_VIOLATION)
    ) {
        return PATH_SHARING_VIOLATION;
    }
    if error.kind() == io::ErrorKind::PermissionDenied
        || error.raw_os_error() == Some(ERROR_ACCESS_DENIED)
    {
        return PATH_ACCESS_DENIED;
    }
    if error.kind() == io::ErrorKind::InvalidInput
        || matches!(
            error.raw_os_error(),
            Some(ERROR_INVALID_NAME | ERROR_BAD_PATHNAME | ERROR_FILENAME_EXCED_RANGE)
        )
    {
        return PATH_INVALID;
    }
    PATH_UNAVAILABLE
}

fn has_disallowed_prefix(raw: &str) -> bool {
    let bytes = raw.as_bytes();
    if matches!(
        bytes,
        [b'\\' | b'/', b'\\' | b'/', b'.' | b'?', ..] | [b'\\', b'?', b'?', b'\\', ..]
    ) {
        return true;
    }
    false
}

fn append_validated_tail<'a>(
    out: &mut PathBuf,
    components: impl Iterator<Item = Component<'a>>,
) -> Result<(), u8> {
    for part in components {
        match part {
            Component::CurDir => {}
            Component::Normal(segment) => {
                let text = segment.to_str().ok_or(PATH_INVALID)?;
                if !valid_path_component(text) {
                    return Err(PATH_INVALID);
                }
                out.push(text);
            }
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                return Err(PATH_INVALID);
            }
        }
    }
    Ok(())
}

fn valid_unc_segment(segment: &str) -> bool {
    !segment.is_empty()
        && segment != "."
        && segment != ".."
        && !segment
            .chars()
            .any(|c| c < ' ' || matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|'))
}

fn valid_path_component(name: &str) -> bool {
    if name.is_empty()
        || name.ends_with(['.', ' '])
        || name
            .chars()
            .any(|c| c < ' ' || matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|'))
    {
        return false;
    }
    let stem = name.split('.').next().unwrap_or("").to_ascii_uppercase();
    let stem = stem.trim_end_matches(' ');
    if matches!(stem, "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$") {
        return false;
    }
    !stem
        .strip_prefix("COM")
        .or_else(|| stem.strip_prefix("LPT"))
        .is_some_and(|number| {
            matches!(
                number,
                "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
            )
        })
}

fn mint_token() -> io::Result<String> {
    let mut random = [0u8; 16];
    if !crate::win32::crypto::random(&mut random) {
        return Err(io::Error::other("could not generate bookmark token"));
    }
    Ok(format!("bm-{}", hex(&random)))
}

fn valid_token(token: &str) -> bool {
    !token.is_empty() && !token.chars().any(|c| c < ' ')
}

fn parse_bookmarks(text: &str) -> BTreeMap<String, PathBuf> {
    let mut entries = BTreeMap::new();
    for line in text.lines() {
        let Some((token, raw_path)) = line.split_once('\t') else {
            continue;
        };
        if !valid_token(token) {
            continue;
        }
        if let Ok(path) = validate_path(raw_path, false) {
            entries.insert(token.to_owned(), path);
        }
    }
    entries
}

fn format_bookmarks(entries: &BTreeMap<String, PathBuf>) -> String {
    let mut out = String::new();
    for (token, path) in entries {
        if let Some(path_str) = path.to_str() {
            out.push_str(token);
            out.push('\t');
            out.push_str(path_str);
            out.push('\n');
        }
    }
    out
}

fn path_key(path: &Path) -> String {
    path.to_string_lossy().to_lowercase()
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
    use crate::Event;
    use crate::effects::{self, Effects, SpecOptions, files};
    use crate::wire::{Declarations, Reader, put_str};
    use std::sync::{Arc, mpsc};
    use std::time::{Duration, Instant};

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(label: &str) -> Self {
            let path = std::env::temp_dir().join(format!(
                "roc-bookmarks-{label}-{}-{}",
                std::process::id(),
                files::next_token()
            ));
            std::fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn next_event(effects: &mut Effects, receive: &mpsc::Receiver<Event>) -> Event {
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline {
            effects.poll();
            if let Ok(event) = receive.try_recv() {
                return event;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        panic!("timed out waiting for effect event");
    }

    fn spec_options(storage: PathBuf, output: PathBuf) -> SpecOptions {
        SpecOptions {
            storage,
            output,
            local: Vec::new(),
            session: Vec::new(),
            env: Vec::new(),
            initial_time: 0,
            live_time: false,
            live_http: false,
            live_entropy: false,
            regional: Default::default(),
            machine_id: None,
            worker_limit: 4,
            launch_url: None,
            launch_files: Vec::new(),
        }
    }

    #[test]
    fn validates_local_drive_and_unc_paths() {
        assert_eq!(validate_path(r"C:\", false), Ok(PathBuf::from(r"C:\")));
        assert_eq!(
            validate_path(r"c:\Users\alice\Docs\", false),
            Ok(PathBuf::from(r"C:\Users\alice\Docs"))
        );
        assert_eq!(
            validate_path("C:/Users/alice/Docs/file.xlsx", false),
            Ok(PathBuf::from(r"C:\Users\alice\Docs\file.xlsx"))
        );
        assert_eq!(
            validate_path(r"\\server\share", false),
            Ok(PathBuf::from(r"\\server\share"))
        );
        assert_eq!(
            validate_path(r"\\server\share\team\master.xlsx", false),
            Ok(PathBuf::from(r"\\server\share\team\master.xlsx"))
        );
        assert_eq!(
            validate_path(
                r"\\contoso.sharepoint.com@SSL\DavWWWRoot\sites\Pricing\Shared Documents",
                false
            ),
            Ok(PathBuf::from(
                r"\\contoso.sharepoint.com@SSL\DavWWWRoot\sites\Pricing\Shared Documents"
            ))
        );
        assert_eq!(
            validate_path("//server/share/sub/file.csv", false),
            Ok(PathBuf::from(r"\\server\share\sub\file.csv"))
        );
    }

    #[test]
    fn rejects_empty_nul_device_traversal_and_relative_paths() {
        for bad in [
            "",
            "   ",
            "C:\\foo\0bar",
            "C:\\foo\nbar",
            "C:\\foo\tbar",
            r"\",
            "/",
            r"\foo\bar",
            "/foo/bar",
            "C:",
            "C:relative",
            r"\\.\PhysicalDrive0",
            r"\\.\C:\Windows",
            "//./COM1",
            r"\\?\GLOBALROOT\Device\HarddiskVolume1\foo",
            r"\\?\C:\Users\alice",
            r"\\?\UNC\server\share",
            "//?/GLOBALROOT/foo",
            r"\??\C:\Users\alice",
            r"\\server",
            r"\\server\",
            r"C:\foo\..\bar",
            r"C:\foo\..",
            r"\\server\share\..\other",
            "C:/foo/../bar",
            r"C:\foo\bar:stream",
            r"C:\foo\CON",
            r"C:\foo\NUL.txt",
            r"C:\foo\COM1",
            r"C:\foo\LPT².log",
            r"C:\foo\bad*name",
            r"C:\foo\bad?name",
            r"C:\foo\file.",
            r"C:\foo\file ",
            "relative/path",
            r"relative\path",
        ] {
            assert_eq!(
                validate_path(bad, false),
                Err(PATH_INVALID),
                "expected InvalidPath for {bad:?}"
            );
        }
    }

    #[test]
    fn spec_mode_resolves_relative_paths_and_still_rejects_traversal() {
        let cwd = std::env::current_dir().unwrap();
        let resolved = validate_path("fixtures/project_acme", true).unwrap();
        assert_eq!(resolved, cwd.join("fixtures").join("project_acme"));

        let cur = validate_path("./fixtures/project_acme", true).unwrap();
        assert_eq!(cur, cwd.join("fixtures").join("project_acme"));

        for bad in [
            "",
            "../outside",
            "fixtures/../outside",
            "fixtures/bad\0name",
            r"\root-only",
            r"\\.\PhysicalDrive0",
            r"\\?\GLOBALROOT\Device\HarddiskVolume1",
        ] {
            assert_eq!(
                validate_path(bad, true),
                Err(PATH_INVALID),
                "expected InvalidPath in spec mode for {bad:?}"
            );
        }
    }

    #[test]
    fn bookmark_store_persists_deduplicates_and_isolates_per_storage_dir() {
        let dir_a = TempDir::new("store-a");
        let dir_b = TempDir::new("store-b");
        let target = TempDir::new("target");

        let local_a = storage::Local::fixture(&dir_a.0.join("storage")).unwrap();
        let local_b = storage::Local::fixture(&dir_b.0.join("storage")).unwrap();

        let mut store_a = Store::new(local_a.clone());
        let token1 = store_a.bookmark(&target.0).unwrap();
        assert!(token1.starts_with("bm-"));
        assert_eq!(token1.len(), 3 + 32);
        assert!(
            token1[3..]
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        );

        // Same path (and different casing / slash variant) reuses the same token.
        let token2 = store_a.bookmark(&target.0).unwrap();
        assert_eq!(token1, token2);
        let alt_case = PathBuf::from(target.0.to_string_lossy().to_lowercase().replace('\\', "/"));
        let token3 = store_a.bookmark(&alt_case).unwrap();
        assert_eq!(token1, token3);

        // Reloading from disk finds the persisted token.
        let reloaded = Store::new(local_a);
        assert_eq!(reloaded.lookup(&token1), Some(target.0.as_path()));
        assert_eq!(reloaded.lookup("bm-00000000000000000000000000000000"), None);
        assert_eq!(reloaded.lookup(""), None);

        // A separate storage directory (e.g. another spec) does not see it.
        let store_b = Store::new(local_b);
        assert_eq!(store_b.lookup(&token1), None);
    }

    #[test]
    fn bookmark_parser_skips_malformed_and_disallowed_lines() {
        let text = concat!(
            "not-a-tab-line\n",
            "\tC:\\missing-token\n",
            "bm-badpath\t\\\\.\\PhysicalDrive0\n",
            "bm-traversal\tC:\\a\\..\\b\n",
            "bm-0123456789abcdef0123456789abcdef\tC:\\Users\\alice\\project\n",
        );
        let parsed = parse_bookmarks(text);
        assert_eq!(parsed.len(), 1);
        assert_eq!(
            parsed.get("bm-0123456789abcdef0123456789abcdef"),
            Some(&PathBuf::from(r"C:\Users\alice\project"))
        );
    }

    #[test]
    fn entry_open_and_path_exposure_classify_errors_and_preserve_leaf_names() {
        let root = TempDir::new("entries");
        let folder_path = root.0.join("project");
        std::fs::create_dir(&folder_path).unwrap();
        let file_path = folder_path.join("master.txt");
        std::fs::write(&file_path, b"hello").unwrap();

        let folder = files::Entry::open_folder_at(folder_path.clone()).unwrap();
        assert_eq!(folder.path(), Some(folder_path.as_path()));
        let mut encoded = Vec::new();
        folder.encode(&mut encoded);
        assert!(encoded.windows(b"project".len()).any(|w| w == b"project"));

        let file = files::Entry::open_file_at(&file_path).unwrap();
        assert_eq!(file.path(), Some(file_path.as_path()));
        assert_eq!(file.read_range(0, 5).unwrap(), b"hello");

        // Listed children expose the resolved path, even if TEMP uses an 8.3 alias.
        let (children, _) = folder
            .folder
            .as_ref()
            .unwrap()
            .list(16, &[], &std::sync::atomic::AtomicBool::new(false))
            .unwrap();
        assert_eq!(children.len(), 1);
        let child_path = children[0].path().unwrap();
        assert_eq!(child_path.file_name(), file_path.file_name());
        assert_eq!(
            child_path.canonicalize().unwrap(),
            file_path.canonicalize().unwrap()
        );

        // Temporary worker files and decoded rasters have no path.
        let temp = files::Entry::temporary("temp.txt", "text/plain", b"abc").unwrap();
        assert_eq!(temp.path(), None);
        let pixels = Arc::new(crate::raster::Pixels::from_rgba(1, 1, vec![0, 0, 0, 255]).unwrap());
        let raster = files::Entry::image(pixels);
        assert_eq!(raster.path(), None);

        // Classification: file opened as folder -> NotADirectory; folder opened as file -> NotAFile.
        let err = files::Entry::open_folder_at(file_path.clone())
            .err()
            .unwrap();
        assert_eq!(classify_folder_error(&err), PATH_WRONG_KIND);

        let err = files::Entry::open_file_at(&folder_path).err().unwrap();
        assert_eq!(classify_file_error(&err), PATH_WRONG_KIND);

        let missing = root.0.join("does-not-exist");
        let err = files::Entry::open_folder_at(missing.clone()).err().unwrap();
        assert_eq!(classify_folder_error(&err), PATH_NOT_FOUND);
        let err = files::Entry::open_file_at(&missing).err().unwrap();
        assert_eq!(classify_file_error(&err), PATH_NOT_FOUND);

        // Sharing violation classification when another handle holds share_mode(0).
        {
            use std::os::windows::fs::OpenOptionsExt;
            let locked_path = folder_path.join("locked.xlsx");
            let _lock = std::fs::OpenOptions::new()
                .read(true)
                .write(true)
                .create(true)
                .truncate(false)
                .share_mode(0)
                .open(&locked_path)
                .unwrap();
            let err = files::Entry::open_file_at(&locked_path).err().unwrap();
            assert_eq!(classify_file_error(&err), PATH_SHARING_VIOLATION);
        }

        // Reparse point classification (test live symlink if permitted on this machine).
        let link_dir = root.0.join("dir-link");
        if std::os::windows::fs::symlink_dir(&folder_path, &link_dir).is_ok() {
            let err = files::Entry::open_folder_at(link_dir).err().unwrap();
            assert_eq!(classify_folder_error(&err), PATH_INVALID);
        }
        let link_file = root.0.join("file-link.txt");
        if std::os::windows::fs::symlink_file(&file_path, &link_file).is_ok() {
            let err = files::Entry::open_file_at(&link_file).err().unwrap();
            assert_eq!(classify_file_error(&err), PATH_INVALID);
        }
    }

    #[test]
    fn effects_dispatch_handles_paths_bookmarks_and_direct_opens() {
        effects::register_files_for_test();
        let root = TempDir::new("effects");
        let storage_dir = root.0.join("storage");
        let output_dir = root.0.join("out");
        let data_dir = root.0.join("data");
        std::fs::create_dir_all(&data_dir).unwrap();
        let note_path = data_dir.join("note.txt");
        std::fs::write(&note_path, b"pricing").unwrap();

        let (send, receive) = mpsc::channel();
        let mut fx = Effects::new(send, Declarations::default()).unwrap();
        fx.configure_spec(spec_options(storage_dir, output_dir))
            .unwrap();

        // Kind 51: open_folder_at
        let mut req = Vec::new();
        put_str(&mut req, data_dir.to_str().unwrap());
        let mut reader = Reader::new(&req);
        fx.start(1, 51, 0, &[], &mut reader).unwrap();
        assert!(reader.done());
        let Event::Answer {
            id,
            record,
            handles,
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected open_folder_at handle answer");
        };
        assert_eq!(id, 1);
        assert_eq!(handles.len(), 1);
        assert_eq!(u16::from_le_bytes([record[2], record[3]]), 59);
        let folder_handle = handles.take()[0];

        // Kind 48: Folder.path
        let mut empty = Reader::new(&[]);
        fx.start(2, 48, 0, &[folder_handle], &mut empty).unwrap();
        let Event::Answer {
            id,
            record: payload,
            ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected path answer");
        };
        assert_eq!(id, 2);
        assert_eq!(payload, path_ok(data_dir.to_str().unwrap()));

        // Kind 49: Folder.bookmark
        let mut empty = Reader::new(&[]);
        fx.start(3, 49, 0, &[folder_handle], &mut empty).unwrap();
        let Event::Answer {
            id,
            record: payload,
            ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected bookmark answer");
        };
        assert_eq!(id, 3);
        assert_eq!(u16::from_le_bytes([payload[2], payload[3]]), 55);
        let token = std::str::from_utf8(&payload[12..]).unwrap().to_owned();
        assert!(token.starts_with("bm-"));

        // Kind 50: Files.open_bookmark
        let mut req = Vec::new();
        put_str(&mut req, &token);
        let mut reader = Reader::new(&req);
        fx.start(4, 50, 0, &[], &mut reader).unwrap();
        assert!(reader.done());
        let Event::Answer {
            id,
            record,
            handles,
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected open_bookmark handle answer");
        };
        assert_eq!(id, 4);
        assert_eq!(handles.len(), 1);
        assert_eq!(u16::from_le_bytes([record[2], record[3]]), 57);
        let reopened_folder = handles.take()[0];

        // Kind 50: unknown bookmark -> NotFound (code 1)
        let mut req = Vec::new();
        put_str(&mut req, "bm-missing");
        let mut reader = Reader::new(&req);
        fx.start(5, 50, 0, &[], &mut reader).unwrap();
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected open_bookmark error");
        };
        assert_eq!(payload, open_bookmark_err(BOOKMARK_NOT_FOUND));

        // Kind 52: Files.open_file_at
        let mut req = Vec::new();
        put_str(&mut req, note_path.to_str().unwrap());
        let mut reader = Reader::new(&req);
        fx.start(6, 52, 0, &[], &mut reader).unwrap();
        let Event::Answer {
            id,
            record,
            handles,
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected open_file_at handle answer");
        };
        assert_eq!(id, 6);
        assert_eq!(handles.len(), 1);
        assert_eq!(u16::from_le_bytes([record[2], record[3]]), 61);
        let file_handle = handles.take()[0];

        // Kind 48: Files.file_path on opened file
        let mut empty = Reader::new(&[]);
        fx.start(7, 48, 0, &[file_handle], &mut empty).unwrap();
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected file path answer");
        };
        assert_eq!(payload, path_ok(note_path.to_str().unwrap()));

        // Kind 49 on a regular file (not a folder) returns error tag 56.
        let mut empty = Reader::new(&[]);
        fx.start(8, 49, 0, &[file_handle], &mut empty).unwrap();
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected bookmark error for file handle");
        };
        assert_eq!(payload, bookmark_err());

        // Kind 51 with invalid device path returns InvalidPath (3).
        let mut req = Vec::new();
        put_str(&mut req, r"\\.\PhysicalDrive0");
        let mut reader = Reader::new(&req);
        fx.start(9, 51, 0, &[], &mut reader).unwrap();
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected invalid path error");
        };
        assert_eq!(payload, open_folder_err(PATH_INVALID));

        // Kind 52 on a directory returns NotAFile (2).
        let mut req = Vec::new();
        put_str(&mut req, data_dir.to_str().unwrap());
        let mut reader = Reader::new(&req);
        fx.start(10, 52, 0, &[], &mut reader).unwrap();
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected NotAFile error");
        };
        assert_eq!(payload, open_file_err(PATH_WRONG_KIND));

        // Removing the bookmarked folder makes open_bookmark answer NotFound (1).
        files::discard_entries(vec![folder_handle, reopened_folder, file_handle]);
        std::fs::remove_dir_all(&data_dir).unwrap();
        let mut req = Vec::new();
        put_str(&mut req, &token);
        let mut reader = Reader::new(&req);
        fx.start(11, 50, 0, &[], &mut reader).unwrap();
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected NotFound error for deleted bookmarked folder");
        };
        assert_eq!(payload, open_bookmark_err(BOOKMARK_NOT_FOUND));
    }

    #[test]
    fn effects_respect_files_feature_gate() {
        effects::clear_files_for_test();
        let root = TempDir::new("gated");
        let (send, receive) = mpsc::channel();
        let mut fx = Effects::new(send, Declarations::default()).unwrap();
        fx.configure_spec(spec_options(root.0.join("storage"), root.0.join("out")))
            .unwrap();

        let mut req = Vec::new();
        put_str(&mut req, root.0.to_str().unwrap());
        let mut reader = Reader::new(&req);
        fx.start(1, 51, 0, &[], &mut reader).unwrap();
        assert!(reader.done());
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected NotGranted error when files feature is unregistered");
        };
        assert_eq!(payload, open_folder_err(PATH_NOT_GRANTED));

        let mut req = Vec::new();
        put_str(&mut req, "bm-anything");
        let mut reader = Reader::new(&req);
        fx.start(2, 50, 0, &[], &mut reader).unwrap();
        assert!(reader.done());
        let Event::Answer {
            record: payload, ..
        } = next_event(&mut fx, &receive)
        else {
            panic!("expected NotGranted error for open_bookmark when unregistered");
        };
        assert_eq!(payload, open_bookmark_err(BOOKMARK_NOT_GRANTED));
    }
}
