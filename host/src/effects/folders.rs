use super::{
    Result,
    files::{self, Entry},
};
use crate::wire::{Reader, service_answer};
use std::collections::BTreeMap;
use std::ffi::OsString;
use std::fs::{File, OpenOptions};
use std::io;
use std::mem::{offset_of, size_of};
use std::os::windows::ffi::OsStringExt;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::{AsRawHandle, FromRawHandle};
use std::path::{Component, Path, PathBuf};
use std::ptr::null;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use windows_sys::Wdk::Foundation::OBJECT_ATTRIBUTES;
use windows_sys::Wdk::Storage::FileSystem::{
    FILE_DIRECTORY_FILE, FILE_NON_DIRECTORY_FILE, FILE_OPEN, FILE_OPEN_REPARSE_POINT,
    FILE_SYNCHRONOUS_IO_NONALERT, NtCreateFile,
};
use windows_sys::Win32::Foundation::{
    ERROR_LOCK_VIOLATION, ERROR_NO_MORE_FILES, ERROR_SHARING_VIOLATION, RtlNtStatusToDosError,
    UNICODE_STRING,
};
use windows_sys::Win32::Storage::FileSystem::{
    BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_NORMAL,
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT,
    FILE_GENERIC_READ, FILE_ID_BOTH_DIR_INFO, FILE_LIST_DIRECTORY, FILE_READ_ATTRIBUTES,
    FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE, FILE_TRAVERSE, FILE_TYPE_DISK,
    FileIdBothDirectoryInfo, FileIdBothDirectoryRestartInfo, GetFileInformationByHandle,
    GetFileInformationByHandleEx, GetFileType, SYNCHRONIZE,
};
use windows_sys::Win32::System::IO::IO_STATUS_BLOCK;

const MAX_RESULTS: usize = 256;
const MAX_SCANNED: usize = 65_536;
const MAX_PATH_BYTES: usize = 32_767;
const MAX_PATH_SEGMENTS: usize = 128;
const NAME_LIMIT: usize = 255;
const OBJ_CASE_INSENSITIVE: u32 = 0x40;
const DIRECTORY_ACCESS: u32 =
    FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | FILE_TRAVERSE | SYNCHRONIZE;
const SHARE_ALL: u32 = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
pub(super) const TIMEOUT_MS: u32 = 10_000;

pub(super) struct Folder(Mutex<File>);

pub(super) struct ListRequest {
    pub(super) folder: Arc<Folder>,
    pub(super) limit: usize,
    pub(super) after: Vec<u16>,
}

pub(super) struct OpenRequest {
    pub(super) folder: Arc<Folder>,
    pub(super) rel_path: String,
}

pub(super) struct WalkRequest {
    pub(super) folder: Arc<Folder>,
    pub(super) max_entries: usize,
    pub(super) max_depth: usize,
}

pub(super) struct WalkEntry {
    pub(super) rel_path: String,
    pub(super) name: String,
    pub(super) is_dir: bool,
    pub(super) size: u64,
}

const MAX_WALK_ENTRIES: usize = 16_384;
const MAX_WALK_DEPTH: usize = 64;

/// The error answer of `Folder.files`.
pub(super) const FILES_ERROR: u16 = 41;
/// The error answer of `Folder.children` / `Folder.entries`.
pub(super) const CHILDREN_ERROR: u16 = 52;
/// The error answer of `Folder.subdirectories`.
pub(super) const SUBDIRS_ERROR: u16 = 279;
/// The error answer of `Folder.walk`.
pub(super) const WALK_ERROR: u16 = 281;

/// Why a folder listing produced no page: the code in a `FILES_ERROR` or
/// `CHILDREN_ERROR` answer.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ListError {
    /// Windows could not read the folder.
    Unavailable = 1,
    /// The listing outlived `TIMEOUT_MS`.
    TimedOut = 2,
    /// The host could not run the listing: its work queue was full or the
    /// listing ended without an answer.
    Refused = 3,
    /// `Grants.files` was not registered.
    NotGranted = 253,
}

pub(super) fn list_error(tag: u16, error: ListError) -> Vec<u8> {
    service_answer(true, tag, 0, &[error as u8])
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum OpenError {
    NotFound = 1,
    InvalidName = 2,
    Unavailable = 3,
    /// The open outlived `TIMEOUT_MS`.
    TimedOut = 4,
    /// The host could not run the open: its work queue was full or the
    /// open ended without an answer.
    Refused = 5,
    /// Windows reported a sharing or lock violation on the target file.
    SharingViolation = 6,
    /// `Grants.files` was not registered.
    NotGranted = 253,
}

impl OpenError {
    pub(super) fn code(self) -> u8 {
        self as u8
    }

    pub(super) fn answer(self, tag: u16) -> Vec<u8> {
        service_answer(true, tag, 0, &[self.code()])
    }
}

pub(super) fn list_request(
    handles: &[u64],
    reader: &mut Reader<'_>,
) -> Result<Option<ListRequest>> {
    if handles.len() != 1 {
        return Err("folder service expects one folder handle".into());
    }
    let start = reader.u64()?;
    let len = reader.u64()?;
    let limit = usize::from(reader.u16()?).clamp(1, MAX_RESULTS);
    let after = reader.string()?.encode_utf16().collect::<Vec<u16>>();
    let folder = files::resolve(handles[0])
        .ok()
        .and_then(|entry| entry.folder);
    Ok(if start == 0 && len == 0 {
        folder.map(|folder| ListRequest {
            folder,
            limit,
            after,
        })
    } else {
        None
    })
}

pub(super) fn open_request(
    handles: &[u64],
    reader: &mut Reader<'_>,
) -> Result<Option<OpenRequest>> {
    if handles.len() != 1 {
        return Err("folder service expects one folder handle".into());
    }
    let start = reader.u64()?;
    let len = reader.u64()?;
    let rel_path = reader.str()?;
    let folder = files::resolve(handles[0])
        .ok()
        .and_then(|entry| entry.folder);
    Ok(if start == 0 && len == 0 {
        folder.map(|folder| OpenRequest { folder, rel_path })
    } else {
        None
    })
}

pub(super) fn walk_request(
    handles: &[u64],
    reader: &mut Reader<'_>,
) -> Result<Option<WalkRequest>> {
    if handles.len() != 1 {
        return Err("folder walk expects one folder handle".into());
    }
    let start = reader.u64()?;
    let len = reader.u64()?;
    let max_entries = (reader.u32()? as usize).clamp(1, MAX_WALK_ENTRIES);
    let max_depth = usize::from(reader.u16()?).clamp(1, MAX_WALK_DEPTH);
    let folder = files::resolve(handles[0])
        .ok()
        .and_then(|entry| entry.folder);
    Ok(if start == 0 && len == 0 {
        folder.map(|folder| WalkRequest {
            folder,
            max_entries,
            max_depth,
        })
    } else {
        None
    })
}

pub(super) fn walk_answer(entries: &[WalkEntry], flags: u8) -> Vec<u8> {
    let mut body = Vec::with_capacity(5 + entries.len() * 32);
    body.push(flags);
    body.extend((entries.len() as u32).to_le_bytes());
    for entry in entries {
        super::put_string(&mut body, &entry.rel_path);
        super::put_string(&mut body, &entry.name);
        body.push(u8::from(entry.is_dir));
        body.extend(entry.size.to_le_bytes());
    }
    service_answer(true, 280, 0, &body)
}

pub(super) fn answer_body(count: usize, flags: u8) -> Vec<u8> {
    let mut record = Vec::with_capacity(5);
    record.push(flags);
    record.extend((count as u32).to_le_bytes());
    record
}

pub(super) fn entries_answer_body(kinds: &[u8], flags: u8) -> Vec<u8> {
    let mut record = Vec::with_capacity(5 + kinds.len());
    record.push(flags);
    record.extend((kinds.len() as u32).to_le_bytes());
    record.extend_from_slice(kinds);
    record
}

impl Folder {
    pub(super) fn with_handle<T>(&self, read: impl FnOnce(&File) -> T) -> T {
        let handle = self.0.lock().unwrap();
        read(&handle)
    }

    pub(super) fn open(path: &Path) -> io::Result<Self> {
        let handle = OpenOptions::new()
            .access_mode(DIRECTORY_ACCESS)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)?;
        let metadata = handle.metadata()?;
        if !is_disk_handle(&handle)
            || !metadata.is_dir()
            || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
        {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        Ok(Self(Mutex::new(handle)))
    }

    pub(super) fn from_directory(directory: crate::rooted::Directory) -> Self {
        Self(Mutex::new(directory.into_file()))
    }

    pub(super) fn clone_directory(&self) -> io::Result<crate::rooted::Directory> {
        let handle = self
            .0
            .lock()
            .map_err(|_| io::Error::other("folder handle lock poisoned"))?;
        crate::rooted::Directory::from_cloned(&handle)
    }

    pub(super) fn list(
        &self,
        limit: usize,
        after: &[u16],
        stop: &AtomicBool,
    ) -> io::Result<(Vec<Entry>, u8)> {
        let limit = limit.clamp(1, MAX_RESULTS);
        super::potato::delay_folder_op();
        let handle = self.0.lock().unwrap();
        let (names, mut issues) = candidates(&handle, limit, after, EntryFilter::FilesOnly, stop)?;
        let mut files = Vec::new();
        for (name, candidate) in names {
            check_cancelled(stop)?;
            match open_child_file(&handle, name, candidate.id) {
                Ok(file) => files.push(file),
                Err(_) => issues |= 2,
            }
        }
        Ok((files, issues))
    }

    pub(super) fn list_entries(
        &self,
        limit: usize,
        after: &[u16],
        stop: &AtomicBool,
    ) -> io::Result<(Vec<Entry>, Vec<u8>, u8)> {
        let limit = limit.clamp(1, MAX_RESULTS);
        super::potato::delay_folder_op();
        let handle = self.0.lock().unwrap();
        let (names, mut issues) =
            candidates(&handle, limit, after, EntryFilter::FilesAndDirs, stop)?;
        let mut entries = Vec::with_capacity(names.len());
        let mut kinds = Vec::with_capacity(names.len());
        for (name, candidate) in names {
            check_cancelled(stop)?;
            if candidate.is_dir {
                match open_child_dir(&handle, name, candidate.id) {
                    Ok(folder) => {
                        entries.push(folder);
                        kinds.push(1);
                    }
                    Err(_) => issues |= 2,
                }
            } else {
                match open_child_file(&handle, name, candidate.id) {
                    Ok(file) => {
                        entries.push(file);
                        kinds.push(0);
                    }
                    Err(_) => issues |= 2,
                }
            }
        }
        Ok((entries, kinds, issues))
    }

    pub(super) fn list_subdirectories(
        &self,
        limit: usize,
        after: &[u16],
        stop: &AtomicBool,
    ) -> io::Result<(Vec<Entry>, u8)> {
        let limit = limit.clamp(1, MAX_RESULTS);
        super::potato::delay_folder_op();
        let handle = self.0.lock().unwrap();
        let (names, mut issues) = candidates(&handle, limit, after, EntryFilter::DirsOnly, stop)?;
        let mut folders = Vec::with_capacity(names.len());
        for (name, candidate) in names {
            check_cancelled(stop)?;
            match open_child_dir(&handle, name, candidate.id) {
                Ok(folder) => folders.push(folder),
                Err(_) => issues |= 2,
            }
        }
        Ok((folders, issues))
    }

    pub(super) fn walk(
        &self,
        max_entries: usize,
        max_depth: usize,
        stop: &AtomicBool,
    ) -> io::Result<(Vec<WalkEntry>, u8)> {
        let max_entries = max_entries.clamp(1, MAX_WALK_ENTRIES);
        let max_depth = max_depth.clamp(1, MAX_WALK_DEPTH);
        super::potato::delay_folder_op();
        let handle = self.0.lock().unwrap();
        let mut out = Vec::new();
        let mut issues = 0u8;
        walk_dir(
            &handle,
            "",
            0,
            max_depth,
            max_entries,
            &mut out,
            &mut issues,
            stop,
        )?;
        Ok((out, issues))
    }

    pub(super) fn open_subdirectory(
        &self,
        rel_path: &str,
        stop: &AtomicBool,
    ) -> std::result::Result<Entry, OpenError> {
        let segments = parse_rel_path(rel_path)?;
        let mut iter = segments.into_iter();
        let (mut last_name, first_units) = iter.next().ok_or(OpenError::InvalidName)?;
        check_open_cancelled(stop)?;
        super::potato::delay_folder_op();
        let mut current = {
            let root = self.0.lock().unwrap();
            open_relative_dir(&root, first_units, true, 0)?
        };
        for (seg_name, units) in iter {
            check_open_cancelled(stop)?;
            current = open_relative_dir(&current, units, true, 0)?;
            last_name = seg_name;
        }
        Ok(Entry::child_folder(last_name, Folder(Mutex::new(current))))
    }

    pub(super) fn open_file(
        &self,
        rel_path: &str,
        stop: &AtomicBool,
    ) -> std::result::Result<Entry, OpenError> {
        let mut segments = parse_rel_path(rel_path)?;
        let (leaf_name, leaf_units) = segments.pop().ok_or(OpenError::InvalidName)?;
        check_open_cancelled(stop)?;
        super::potato::delay_folder_op();
        if segments.is_empty() {
            let root = self.0.lock().unwrap();
            let (file, size) = open_relative_file(&root, leaf_units, true, 0)?;
            return Ok(Entry::folder_file(PathBuf::from(leaf_name), file, size));
        }
        let mut iter = segments.into_iter();
        let (_, first_units) = iter.next().ok_or(OpenError::InvalidName)?;
        let mut current = {
            let root = self.0.lock().unwrap();
            open_relative_dir(&root, first_units, true, 0)?
        };
        for (_, units) in iter {
            check_open_cancelled(stop)?;
            current = open_relative_dir(&current, units, true, 0)?;
        }
        check_open_cancelled(stop)?;
        let (file, size) = open_relative_file(&current, leaf_units, true, 0)?;
        Ok(Entry::folder_file(PathBuf::from(leaf_name), file, size))
    }
}

#[derive(Clone, Copy)]
enum EntryFilter {
    FilesOnly,
    FilesAndDirs,
    DirsOnly,
}

impl EntryFilter {
    fn matches(self, is_dir: bool) -> bool {
        match self {
            Self::FilesOnly => !is_dir,
            Self::FilesAndDirs => true,
            Self::DirsOnly => is_dir,
        }
    }
}

struct Candidate {
    id: u64,
    is_dir: bool,
    size: u64,
}

type Names = BTreeMap<Vec<u16>, Candidate>;

#[allow(clippy::too_many_arguments)]
fn walk_dir(
    folder: &File,
    prefix: &str,
    depth: usize,
    max_depth: usize,
    max_entries: usize,
    out: &mut Vec<WalkEntry>,
    issues: &mut u8,
    stop: &AtomicBool,
) -> io::Result<()> {
    check_cancelled(stop)?;
    let (names, scan_issues) = candidates(
        folder,
        MAX_WALK_ENTRIES,
        &[],
        EntryFilter::FilesAndDirs,
        stop,
    )?;
    *issues |= scan_issues;
    for (name_utf16, candidate) in names {
        check_cancelled(stop)?;
        if out.len() >= max_entries {
            *issues |= 1;
            return Ok(());
        }
        let Ok(leaf) = validate_enumerated_leaf(&name_utf16) else {
            *issues |= 2;
            continue;
        };
        let name = leaf.to_string_lossy().into_owned();
        let rel_path = if prefix.is_empty() {
            name.clone()
        } else {
            format!("{prefix}/{name}")
        };
        out.push(WalkEntry {
            rel_path: rel_path.clone(),
            name,
            is_dir: candidate.is_dir,
            size: if candidate.is_dir { 0 } else { candidate.size },
        });
        if candidate.is_dir && depth + 1 < max_depth {
            if out.len() >= max_entries {
                *issues |= 1;
                return Ok(());
            }
            match open_relative_dir(folder, name_utf16, false, candidate.id) {
                Ok(child_dir) => {
                    walk_dir(
                        &child_dir,
                        &rel_path,
                        depth + 1,
                        max_depth,
                        max_entries,
                        out,
                        issues,
                        stop,
                    )?;
                    if *issues & 1 != 0 && out.len() >= max_entries {
                        return Ok(());
                    }
                }
                Err(_) => *issues |= 2,
            }
        }
    }
    Ok(())
}

fn candidates(
    folder: &File,
    limit: usize,
    after: &[u16],
    filter: EntryFilter,
    stop: &AtomicBool,
) -> io::Result<(Names, u8)> {
    let mut buffer = [0u64; 4096];
    let mut class = FileIdBothDirectoryRestartInfo;
    let mut names = Names::new();
    let mut scanned = 0;
    let mut issues = 0;
    'scan: loop {
        check_cancelled(stop)?;
        buffer.fill(0);
        // The buffer is eight-byte aligned for FILE_ID_BOTH_DIR_INFO.
        let ok = unsafe {
            GetFileInformationByHandleEx(
                folder.as_raw_handle(),
                class,
                buffer.as_mut_ptr().cast(),
                size_of_val(&buffer) as u32,
            )
        };
        if ok == 0 {
            let error = io::Error::last_os_error();
            if error.raw_os_error() == Some(ERROR_NO_MORE_FILES as i32) {
                break;
            }
            return Err(error);
        }
        class = FileIdBothDirectoryInfo;
        let bytes = unsafe {
            std::slice::from_raw_parts(buffer.as_ptr().cast::<u8>(), size_of_val(&buffer))
        };
        let mut remaining = bytes;
        loop {
            let item = directory_item(remaining)?;
            scanned += 1;
            if scanned > MAX_SCANNED {
                issues |= 1;
                break 'scan;
            }
            if !is_dot_entry(&item.name) && (after.is_empty() || item.name.as_slice() > after) {
                if item.attributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
                    issues |= 2;
                } else {
                    let is_dir = item.attributes & FILE_ATTRIBUTE_DIRECTORY != 0;
                    if filter.matches(is_dir) {
                        names.insert(
                            item.name,
                            Candidate {
                                id: item.id,
                                is_dir,
                                size: item.size,
                            },
                        );
                        if names.len() > limit {
                            names.pop_last();
                            issues |= 1;
                        }
                    }
                }
            }
            if item.next == 0 {
                break;
            }
            remaining = &remaining[item.next..];
        }
    }
    Ok((names, issues))
}

fn is_dot_entry(name: &[u16]) -> bool {
    name == [u16::from(b'.')] || name == [u16::from(b'.'), u16::from(b'.')]
}

struct DirectoryItem {
    next: usize,
    attributes: u32,
    id: u64,
    size: u64,
    name: Vec<u16>,
}

fn directory_item(bytes: &[u8]) -> io::Result<DirectoryItem> {
    type Info = FILE_ID_BOTH_DIR_INFO;
    const NAME: usize = offset_of!(Info, FileName);
    let invalid = || io::Error::from(io::ErrorKind::InvalidData);
    let header = bytes.get(..NAME).ok_or_else(invalid)?;
    let word = |at| u32::from_le_bytes(header[at..at + 4].try_into().unwrap());
    let length = word(offset_of!(Info, FileNameLength)) as usize;
    let next = word(offset_of!(Info, NextEntryOffset)) as usize;
    if length == 0
        || !length.is_multiple_of(2)
        || (next != 0 && !(NAME + length..bytes.len()).contains(&next))
    {
        return Err(invalid());
    }
    let name: Vec<u16> = bytes
        .get(NAME..NAME + length)
        .ok_or_else(invalid)?
        .as_chunks::<2>()
        .0
        .iter()
        .map(|&pair| u16::from_le_bytes(pair))
        .collect();
    let id_at = offset_of!(Info, FileId);
    let size_at = offset_of!(Info, EndOfFile);
    let end_of_file = i64::from_le_bytes(header[size_at..size_at + 8].try_into().unwrap());
    Ok(DirectoryItem {
        next,
        name,
        attributes: word(offset_of!(Info, FileAttributes)),
        id: u64::from_le_bytes(header[id_at..id_at + 8].try_into().unwrap()),
        size: end_of_file.max(0) as u64,
    })
}

fn parse_rel_path(rel_path: &str) -> std::result::Result<Vec<(String, Vec<u16>)>, OpenError> {
    if rel_path.is_empty() || rel_path.len() > MAX_PATH_BYTES {
        return Err(OpenError::InvalidName);
    }
    let mut segments = Vec::new();
    for segment in rel_path.split(['/', '\\']) {
        if segments.len() >= MAX_PATH_SEGMENTS {
            return Err(OpenError::InvalidName);
        }
        let units = checked_segment(segment).ok_or(OpenError::InvalidName)?;
        segments.push((segment.to_owned(), units));
    }
    if segments.is_empty() {
        return Err(OpenError::InvalidName);
    }
    Ok(segments)
}

fn checked_segment(segment: &str) -> Option<Vec<u16>> {
    let units = segment
        .encode_utf16()
        .take(NAME_LIMIT + 1)
        .collect::<Vec<_>>();
    if !(1..=NAME_LIMIT).contains(&units.len())
        || matches!(units.last(), Some(32 | 46))
        || units
            .iter()
            .any(|&c| c < 32 || matches!(c, 34 | 42 | 47 | 58 | 60 | 62 | 63 | 92 | 124))
    {
        return None;
    }
    let stem = units.split(|&u| u == u16::from(b'.')).next().unwrap();
    let stem = String::from_utf16_lossy(stem).to_ascii_uppercase();
    let stem = stem.trim_end_matches(' ');
    if matches!(stem, "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$")
        || stem
            .strip_prefix("COM")
            .or_else(|| stem.strip_prefix("LPT"))
            .is_some_and(|number| {
                matches!(
                    number,
                    "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            })
    {
        return None;
    }
    Some(units)
}

fn validate_enumerated_leaf(name: &[u16]) -> io::Result<OsString> {
    let leaf = OsString::from_wide(name);
    let mut parts = Path::new(&leaf).components();
    // The native open is relative to the retained directory. Reject stream syntax too.
    if !matches!(
        (parts.next(), parts.next()),
        (Some(Component::Normal(_)), None)
    ) || name.iter().any(|c| matches!(c, 0 | 47 | 58 | 92))
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    Ok(leaf)
}

fn open_child_file(folder: &File, name: Vec<u16>, expected_id: u64) -> io::Result<Entry> {
    let leaf = validate_enumerated_leaf(&name)?;
    let (file, size) = open_relative_file(folder, name, false, expected_id)
        .map_err(|_| io::Error::from(io::ErrorKind::InvalidData))?;
    Ok(Entry::folder_file(PathBuf::from(leaf), file, size))
}

fn open_child_dir(folder: &File, name: Vec<u16>, expected_id: u64) -> io::Result<Entry> {
    let leaf = validate_enumerated_leaf(&name)?;
    let dir = open_relative_dir(folder, name, false, expected_id)
        .map_err(|_| io::Error::from(io::ErrorKind::InvalidData))?;
    Ok(Entry::child_folder(
        leaf.to_string_lossy().into_owned(),
        Folder(Mutex::new(dir)),
    ))
}

fn open_relative_file(
    folder: &File,
    mut name: Vec<u16>,
    case_insensitive: bool,
    expected_id: u64,
) -> std::result::Result<(File, u64), OpenError> {
    let file = nt_open_relative(
        folder,
        &mut name,
        case_insensitive,
        FILE_GENERIC_READ,
        FILE_NON_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT,
    )?;
    if !is_disk_handle(&file) {
        return Err(OpenError::Unavailable);
    }
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } == 0 {
        return Err(OpenError::Unavailable);
    }
    let id = (u64::from(info.nFileIndexHigh) << 32) | u64::from(info.nFileIndexLow);
    if info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY) != 0
        || (expected_id != 0 && id != expected_id)
    {
        return Err(OpenError::Unavailable);
    }
    let size = (u64::from(info.nFileSizeHigh) << 32) | u64::from(info.nFileSizeLow);
    Ok((file, size))
}

fn open_relative_dir(
    folder: &File,
    mut name: Vec<u16>,
    case_insensitive: bool,
    expected_id: u64,
) -> std::result::Result<File, OpenError> {
    let dir = nt_open_relative(
        folder,
        &mut name,
        case_insensitive,
        DIRECTORY_ACCESS,
        FILE_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT,
    )?;
    if !is_disk_handle(&dir) {
        return Err(OpenError::Unavailable);
    }
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    if unsafe { GetFileInformationByHandle(dir.as_raw_handle(), &mut info) } == 0 {
        return Err(OpenError::Unavailable);
    }
    let id = (u64::from(info.nFileIndexHigh) << 32) | u64::from(info.nFileIndexLow);
    if info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY == 0
        || info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0
        || (expected_id != 0 && id != expected_id)
    {
        return Err(OpenError::Unavailable);
    }
    Ok(dir)
}

fn nt_open_relative(
    folder: &File,
    name: &mut [u16],
    case_insensitive: bool,
    desired_access: u32,
    create_options: u32,
) -> std::result::Result<File, OpenError> {
    let length = u16::try_from(name.len() * 2).map_err(|_| OpenError::InvalidName)?;
    let mut object_name = UNICODE_STRING {
        Length: length,
        MaximumLength: length,
        Buffer: name.as_mut_ptr(),
    };
    let attributes = OBJECT_ATTRIBUTES {
        Length: size_of::<OBJECT_ATTRIBUTES>() as u32,
        RootDirectory: folder.as_raw_handle(),
        ObjectName: &mut object_name,
        Attributes: if case_insensitive {
            OBJ_CASE_INSENSITIVE
        } else {
            0
        },
        ..Default::default()
    };
    let mut handle = std::ptr::null_mut();
    let mut status = IO_STATUS_BLOCK::default();
    // SAFETY: The root handle, bounded object name, and output storage remain
    // live throughout this synchronous call. NT does not consume the root
    // handle, and every returned handle is verified for type and reparse flags.
    let result = unsafe {
        NtCreateFile(
            &mut handle,
            desired_access,
            &attributes,
            &mut status,
            null(),
            FILE_ATTRIBUTE_NORMAL,
            SHARE_ALL,
            FILE_OPEN,
            create_options,
            null(),
            0,
        )
    };
    if result < 0 {
        return Err(nt_open_error(result));
    }
    // SAFETY: Successful NtCreateFile transferred ownership of a unique handle.
    Ok(unsafe { File::from_raw_handle(handle) })
}

fn nt_open_error(status: i32) -> OpenError {
    // SAFETY: Convert the NTSTATUS returned by NtCreateFile.
    let code = unsafe { RtlNtStatusToDosError(status) };
    if code == ERROR_SHARING_VIOLATION || code == ERROR_LOCK_VIOLATION {
        return OpenError::SharingViolation;
    }
    match io::Error::from_raw_os_error(code as i32).kind() {
        io::ErrorKind::NotFound => OpenError::NotFound,
        _ => OpenError::Unavailable,
    }
}

fn is_disk_handle(file: &File) -> bool {
    // SAFETY: The handle is live for the duration of the Win32 call.
    unsafe { GetFileType(file.as_raw_handle()) == FILE_TYPE_DISK }
}

fn check_cancelled(stop: &AtomicBool) -> io::Result<()> {
    if stop.load(Ordering::Relaxed) {
        return Err(io::ErrorKind::Interrupted.into());
    }
    Ok(())
}

fn check_open_cancelled(stop: &AtomicBool) -> std::result::Result<(), OpenError> {
    if stop.load(Ordering::Relaxed) {
        return Err(OpenError::Unavailable);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Scratch(PathBuf);

    impl Scratch {
        fn new(label: &str) -> Self {
            let path = std::env::temp_dir().join(format!(
                "roc-folder-{label}-{}-{}",
                std::process::id(),
                files::next_token()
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
    fn bounds_directory_records() {
        let name = offset_of!(FILE_ID_BOTH_DIR_INFO, FileName);
        let length = offset_of!(FILE_ID_BOTH_DIR_INFO, FileNameLength);
        let mut record = vec![0u8; name + 2];
        assert!(directory_item(&record).is_err());
        record[length..length + 4].copy_from_slice(&2u32.to_le_bytes());
        record[name..].copy_from_slice(&u16::from(b'x').to_le_bytes());
        assert_eq!(directory_item(&record).unwrap().name, [u16::from(b'x')]);
        record[..4].copy_from_slice(&1u32.to_le_bytes());
        assert!(directory_item(&record).is_err());
    }

    #[test]
    fn folder_files_keep_their_identity_after_names_are_reused() {
        let root = Scratch::new("identity");
        let selected = root.0.join("selected");
        let moved = root.0.join("moved");
        std::fs::create_dir_all(selected.join("nested")).unwrap();
        std::fs::write(selected.join("a.txt"), "chosen").unwrap();
        std::fs::write(selected.join("b.txt"), "second").unwrap();
        std::fs::write(selected.join("nested").join("inside.txt"), "nested").unwrap();

        let folder = Folder::open(&selected).unwrap();
        std::fs::rename(&selected, &moved).unwrap();
        std::fs::create_dir(&selected).unwrap();
        std::fs::write(selected.join("a.txt"), "replacement").unwrap();

        let (items, flags) = folder.list(1, &[], &AtomicBool::new(false)).unwrap();
        assert_eq!(items.len(), 1);
        assert_eq!(flags, 1);
        std::fs::rename(moved.join("a.txt"), moved.join("renamed.txt")).unwrap();
        std::fs::write(moved.join("a.txt"), "also a replacement").unwrap();
        assert_eq!(items[0].read_range(0, 6).unwrap(), b"chosen");
        assert!(folder.list(16, &[], &AtomicBool::new(true)).is_err());
    }

    #[test]
    fn folder_list_paginates_past_16_with_utf16_after_cursor() {
        let root = Scratch::new("paginate");
        for i in 1..=40 {
            let name = format!("file-{i:03}.txt");
            std::fs::write(root.0.join(name), format!("body-{i:03}")).unwrap();
        }
        let folder = Folder::open(&root.0).unwrap();
        let stop = AtomicBool::new(false);

        // Single call with limit > 16 returns all 40 files completely.
        let (all, flags) = folder.list(64, &[], &stop).unwrap();
        assert_eq!(all.len(), 40);
        assert_eq!(flags, 0);
        assert_eq!(all[0].name(), "file-001.txt");
        assert_eq!(all[39].name(), "file-040.txt");

        // Paginate in pages of 15 using exclusive `after` cursor.
        let mut collected = Vec::new();
        let mut cursor: Vec<u16> = Vec::new();
        let mut pages = 0;
        loop {
            let (page, flags) = folder.list(15, &cursor, &stop).unwrap();
            pages += 1;
            for entry in &page {
                collected.push(entry.name().to_owned());
            }
            if flags & 1 == 0 {
                break;
            }
            cursor = page.last().unwrap().name().encode_utf16().collect();
        }
        assert_eq!(pages, 3);
        assert_eq!(collected.len(), 40);
        let expected: Vec<String> = (1..=40).map(|i| format!("file-{i:03}.txt")).collect();
        assert_eq!(collected, expected);

        // Cursor past the last entry returns empty and complete.
        let last: Vec<u16> = "file-040.txt".encode_utf16().collect();
        let (empty, flags) = folder.list(16, &last, &stop).unwrap();
        assert!(empty.is_empty());
        assert_eq!(flags, 0);
    }

    #[test]
    fn folder_entries_lists_files_and_subdirectories_in_utf16_order_with_pagination() {
        let root = Scratch::new("entries");
        std::fs::write(root.0.join("alpha.txt"), "a").unwrap();
        std::fs::create_dir(root.0.join("beta")).unwrap();
        std::fs::write(root.0.join("beta").join("inner.txt"), "inside").unwrap();
        std::fs::write(root.0.join("gamma.csv"), "1,2").unwrap();
        std::fs::create_dir(root.0.join("delta")).unwrap();

        let folder = Folder::open(&root.0).unwrap();
        let stop = AtomicBool::new(false);

        let (entries, kinds, flags) = folder.list_entries(2, &[], &stop).unwrap();
        assert_eq!(flags, 1);
        assert_eq!(kinds, vec![0, 1]);
        assert_eq!(entries[0].name(), "alpha.txt");
        assert_eq!(entries[0].read_range(0, 1).unwrap(), b"a");
        assert_eq!(entries[1].name(), "beta");
        let beta = entries[1].folder.as_ref().unwrap();
        let (beta_files, beta_flags) = beta.list(16, &[], &stop).unwrap();
        assert_eq!(beta_flags, 0);
        assert_eq!(beta_files.len(), 1);
        assert_eq!(beta_files[0].name(), "inner.txt");
        assert_eq!(beta_files[0].read_range(0, 6).unwrap(), b"inside");

        let cursor: Vec<u16> = "beta".encode_utf16().collect();
        let (rest, rest_kinds, rest_flags) = folder.list_entries(10, &cursor, &stop).unwrap();
        assert_eq!(rest_flags, 0);
        assert_eq!(rest_kinds, vec![1, 0]);
        assert_eq!(rest[0].name(), "delta");
        assert_eq!(rest[1].name(), "gamma.csv");
        assert_eq!(rest[1].mime(), "text/csv");
    }

    #[test]
    fn subdirectory_and_file_traverse_nested_paths_and_survive_parent_rename() {
        let root = Scratch::new("traverse");
        let selected = root.0.join("selected");
        let moved = root.0.join("moved");
        std::fs::create_dir_all(selected.join("imports").join("2026")).unwrap();
        std::fs::write(
            selected.join("imports").join("2026").join("master.txt"),
            "pricing",
        )
        .unwrap();
        std::fs::write(selected.join("root.csv"), "a,b").unwrap();

        let folder = Folder::open(&selected).unwrap();
        std::fs::rename(&selected, &moved).unwrap();
        std::fs::create_dir_all(selected.join("imports").join("2026")).unwrap();
        std::fs::write(
            selected.join("imports").join("2026").join("master.txt"),
            "replaced",
        )
        .unwrap();

        let stop = AtomicBool::new(false);
        let sub_entry = folder.open_subdirectory("imports/2026", &stop).unwrap();
        assert_eq!(sub_entry.name(), "2026");
        assert_eq!(sub_entry.size, 0);
        assert_eq!(sub_entry.mime(), "");
        let sub = sub_entry.folder.as_ref().unwrap();
        let file_from_sub = sub.open_file("master.txt", &stop).unwrap();
        assert_eq!(file_from_sub.name(), "master.txt");
        assert_eq!(file_from_sub.mime(), "text/plain");
        assert_eq!(file_from_sub.read_range(0, 7).unwrap(), b"pricing");

        // Backslash-separated relative paths work too.
        let file_direct = folder.open_file(r"imports\2026\master.txt", &stop).unwrap();
        assert_eq!(file_direct.name(), "master.txt");
        assert_eq!(file_direct.read_range(0, 7).unwrap(), b"pricing");

        let root_file = folder.open_file("root.csv", &stop).unwrap();
        assert_eq!(root_file.name(), "root.csv");
        assert_eq!(root_file.mime(), "text/csv");
        assert_eq!(root_file.read_range(0, 3).unwrap(), b"a,b");
    }

    #[test]
    fn rejects_invalid_segments_missing_targets_and_type_mismatches() {
        let root = Scratch::new("errors");
        std::fs::create_dir(root.0.join("sub")).unwrap();
        std::fs::write(root.0.join("note.txt"), "hello").unwrap();

        let folder = Folder::open(&root.0).unwrap();
        let stop = AtomicBool::new(false);

        for bad in [
            "",
            ".",
            "..",
            "sub/../note.txt",
            "sub/./note.txt",
            "/sub",
            "\\sub",
            "sub/",
            "sub//a",
            "a\0b",
            "a\nb",
            "a:stream",
            "C:foo",
            "CON",
            "sub/NUL.txt",
            "COM1",
            "LPT³.log",
            "bad*name",
            "bad?name",
            "trailing.",
            "trailing ",
        ] {
            assert_eq!(
                folder.open_subdirectory(bad, &stop).err(),
                Some(OpenError::InvalidName),
                "subdirectory should reject {bad:?}"
            );
            assert_eq!(
                folder.open_file(bad, &stop).err(),
                Some(OpenError::InvalidName),
                "file should reject {bad:?}"
            );
        }

        assert_eq!(
            folder.open_subdirectory("missing", &stop).err(),
            Some(OpenError::NotFound)
        );
        assert_eq!(
            folder.open_file("missing.txt", &stop).err(),
            Some(OpenError::NotFound)
        );
        assert_eq!(
            folder.open_file("missing_dir/a.txt", &stop).err(),
            Some(OpenError::NotFound)
        );

        // Opening a file as a subdirectory or a directory as a file is refused.
        assert_eq!(
            folder.open_subdirectory("note.txt", &stop).err(),
            Some(OpenError::Unavailable)
        );
        assert_eq!(
            folder.open_file("sub", &stop).err(),
            Some(OpenError::Unavailable)
        );
        assert_eq!(
            folder.open_file("note.txt/child.txt", &stop).err(),
            Some(OpenError::Unavailable)
        );

        // Cancellation refuses cleanly.
        assert_eq!(
            folder
                .open_subdirectory("sub", &AtomicBool::new(true))
                .err(),
            Some(OpenError::Unavailable)
        );
        assert_eq!(
            folder.open_file("note.txt", &AtomicBool::new(true)).err(),
            Some(OpenError::Unavailable)
        );
    }

    #[test]
    fn skips_and_refuses_directory_junction_reparse_points() {
        let root = Scratch::new("junction");
        let outside = root.0.join("outside");
        let inside = root.0.join("inside");
        std::fs::create_dir_all(&outside).unwrap();
        std::fs::create_dir_all(&inside).unwrap();
        std::fs::write(outside.join("secret.txt"), "outside").unwrap();
        std::fs::write(inside.join("normal.txt"), "ok").unwrap();
        let link = inside.join("escape");

        let status = std::process::Command::new("cmd")
            .args([
                "/C",
                "mklink",
                "/J",
                link.to_str().unwrap(),
                outside.to_str().unwrap(),
            ])
            .status()
            .unwrap();
        assert!(status.success(), "mklink /J failed");

        let folder = Folder::open(&inside).unwrap();
        let stop = AtomicBool::new(false);

        let (entries, kinds, flags) = folder.list_entries(16, &[], &stop).unwrap();
        assert_eq!(flags, 2);
        assert_eq!(kinds, vec![0]);
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].name(), "normal.txt");

        assert_eq!(
            folder.open_subdirectory("escape", &stop).err(),
            Some(OpenError::Unavailable)
        );
        assert_eq!(
            folder.open_file("escape/secret.txt", &stop).err(),
            Some(OpenError::Unavailable)
        );
    }

    #[test]
    fn wire_request_decoders_clamp_limits_and_parse_after_and_rel_path() {
        let root = Scratch::new("wire");
        let (_, tokens) = files::folder_selection(Some(root.0.clone()));
        let token = tokens[0];

        // list_request clamps 0 -> 1 and 500 -> 256 and reads UTF-16 `after`.
        let mut payload = Vec::new();
        payload.extend_from_slice(&0u64.to_le_bytes());
        payload.extend_from_slice(&0u64.to_le_bytes());
        payload.extend_from_slice(&500u16.to_le_bytes());
        super::super::put_string(&mut payload, "Été.txt");
        let mut reader = Reader::new(&payload);
        let req = list_request(&[token], &mut reader).unwrap().unwrap();
        assert!(reader.done());
        assert_eq!(req.limit, MAX_RESULTS);
        assert_eq!(req.after, "Été.txt".encode_utf16().collect::<Vec<_>>());

        let mut payload_zero = Vec::new();
        payload_zero.extend_from_slice(&0u64.to_le_bytes());
        payload_zero.extend_from_slice(&0u64.to_le_bytes());
        payload_zero.extend_from_slice(&0u16.to_le_bytes());
        super::super::put_string(&mut payload_zero, "");
        let mut reader_zero = Reader::new(&payload_zero);
        let req_zero = list_request(&[token], &mut reader_zero).unwrap().unwrap();
        assert_eq!(req_zero.limit, 1);
        assert!(req_zero.after.is_empty());

        // open_request decodes rel_path and rejects non-zero range.
        let mut open_payload = Vec::new();
        open_payload.extend_from_slice(&0u64.to_le_bytes());
        open_payload.extend_from_slice(&0u64.to_le_bytes());
        super::super::put_string(&mut open_payload, "a/b.txt");
        let mut open_reader = Reader::new(&open_payload);
        let open_req = open_request(&[token], &mut open_reader).unwrap().unwrap();
        assert!(open_reader.done());
        assert_eq!(open_req.rel_path, "a/b.txt");

        let mut sliced = Vec::new();
        sliced.extend_from_slice(&1u64.to_le_bytes());
        sliced.extend_from_slice(&0u64.to_le_bytes());
        super::super::put_string(&mut sliced, "a/b.txt");
        let mut sliced_reader = Reader::new(&sliced);
        assert!(
            open_request(&[token], &mut sliced_reader)
                .unwrap()
                .is_none()
        );

        files::discard_entries(tokens);
    }

    #[test]
    fn subdirectories_walk_and_sharing_violation_behave_cleanly() {
        let root = Scratch::new("walk-subdirs");
        std::fs::create_dir_all(root.0.join("alpha").join("nested")).unwrap();
        std::fs::create_dir_all(root.0.join("beta")).unwrap();
        std::fs::write(root.0.join("root.csv"), "1,2,3").unwrap();
        std::fs::write(root.0.join("alpha").join("a.txt"), "hi").unwrap();
        std::fs::write(root.0.join("alpha").join("nested").join("deep.bin"), "abcd").unwrap();

        let folder = Folder::open(&root.0).unwrap();
        let stop = AtomicBool::new(false);

        let (subdirs, sub_flags) = folder.list_subdirectories(16, &[], &stop).unwrap();
        assert_eq!(sub_flags, 0);
        let subdir_names: Vec<&str> = subdirs.iter().map(|e| e.name()).collect();
        assert_eq!(subdir_names, vec!["alpha", "beta"]);

        let (walked, walk_flags) = folder.walk(64, 8, &stop).unwrap();
        assert_eq!(walk_flags, 0);
        let summary: Vec<(&str, bool, u64)> = walked
            .iter()
            .map(|e| (e.rel_path.as_str(), e.is_dir, e.size))
            .collect();
        assert_eq!(
            summary,
            vec![
                ("alpha", true, 0),
                ("alpha/a.txt", false, 2),
                ("alpha/nested", true, 0),
                ("alpha/nested/deep.bin", false, 4),
                ("beta", true, 0),
                ("root.csv", false, 5),
            ]
        );

        // Depth limit 1 returns immediate entries only.
        let (shallow, _) = folder.walk(64, 1, &stop).unwrap();
        assert_eq!(shallow.len(), 3);

        // Entry limit caps cleanly with limit_reached flag (1).
        let (capped, cap_flags) = folder.walk(2, 8, &stop).unwrap();
        assert_eq!(capped.len(), 2);
        assert_ne!(cap_flags & 1, 0);

        // Exclusively locked file returns SharingViolation.
        let locked_path = root.0.join("locked.xlsx");
        let _lock = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .share_mode(0)
            .open(&locked_path)
            .unwrap();
        assert_eq!(
            folder.open_file("locked.xlsx", &stop).err(),
            Some(OpenError::SharingViolation)
        );
    }
}
