//! Scoped, rooted write operations on a user-granted `Files.Folder` capability.

use super::{
    Outcome, Result,
    files::{self, Entry},
    folders::Folder,
};
use crate::rooted::{self, Directory};
use crate::wire::{Reader, service_answer};
use std::ffi::OsStr;
use std::fmt::Write as _;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use windows_sys::Win32::Foundation::{
    ERROR_ACCESS_DENIED, ERROR_ALREADY_EXISTS, ERROR_BAD_PATHNAME, ERROR_DIRECTORY,
    ERROR_FILE_EXISTS, ERROR_FILE_NOT_FOUND, ERROR_FILENAME_EXCED_RANGE, ERROR_INVALID_NAME,
    ERROR_LOCK_VIOLATION, ERROR_PATH_NOT_FOUND, ERROR_SHARING_VIOLATION, ERROR_WRITE_PROTECT,
};

const MAX_INLINE_BYTES: usize = 32 * 1024 * 1024;
const MAX_PATH_LEN: usize = 32_767;
const MAX_SEGMENTS: usize = 64;
const COPY_CHUNK: usize = 64 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub(super) enum WriteError {
    NotFound = 1,
    AlreadyExists = 2,
    InvalidPath = 3,
    AccessDenied = 4,
    TooLarge = 5,
    Unreadable = 6,
    Unavailable = 7,
    /// The host could not run the write: its work queue was full or the
    /// write ended without an answer.
    Refused = 8,
    /// `Grants.files` was not registered.
    NotGranted = 253,
}

pub(super) fn error(tag: u16, code: WriteError) -> Vec<u8> {
    service_answer(true, tag, 0, &[code as u8])
}

pub(super) fn error_tag(kind: u16) -> u16 {
    match kind {
        53 => 64,
        54 => 66,
        55 => 68,
        56 => 70,
        57 => 72,
        58 => 74,
        _ => unreachable!("invalid folder write service kind {kind}"),
    }
}

pub(super) struct Request {
    folder: Arc<Folder>,
    operation: Operation,
    reservation: Option<files::HandleReservation>,
}

enum Operation {
    CreateDir {
        rel_path: String,
    },
    WriteBytes {
        rel_path: String,
        data: Vec<u8>,
        overwrite: bool,
    },
    WriteFile {
        source: Entry,
        src_start: u64,
        src_len: u64,
        rel_path: String,
        overwrite: bool,
    },
    CopyFile {
        from_path: String,
        to_path: String,
        overwrite: bool,
    },
    RenameFile {
        from_path: String,
        to_path: String,
        overwrite: bool,
    },
    DeleteFile {
        rel_path: String,
    },
}

impl Request {
    pub(super) fn read(
        kind: u16,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<std::result::Result<Self, WriteError>> {
        match kind {
            53 => {
                if handles.len() != 1 {
                    return Err("folder create_dir expects one folder handle".into());
                }
                let start = reader.u64()?;
                let len = reader.u64()?;
                let rel_path = reader.str()?;
                let Some(folder) = resolve_folder(handles[0], start, len) else {
                    return Ok(Err(WriteError::Unavailable));
                };
                let Some(reservation) = files::reserve_handle() else {
                    return Ok(Err(WriteError::Unavailable));
                };
                Ok(Ok(Self {
                    folder,
                    operation: Operation::CreateDir { rel_path },
                    reservation: Some(reservation),
                }))
            }
            54 => {
                if handles.len() != 1 {
                    return Err("folder write_bytes expects one folder handle".into());
                }
                let start = reader.u64()?;
                let len = reader.u64()?;
                let overwrite = read_overwrite(reader)?;
                let rel_path = reader.str()?;
                let data_len = reader.u32()? as usize;
                let data = reader.raw(data_len)?;
                if data_len > MAX_INLINE_BYTES {
                    return Ok(Err(WriteError::TooLarge));
                }
                let Some(folder) = resolve_folder(handles[0], start, len) else {
                    return Ok(Err(WriteError::Unavailable));
                };
                let Some(reservation) = files::reserve_handle() else {
                    return Ok(Err(WriteError::Unavailable));
                };
                Ok(Ok(Self {
                    folder,
                    operation: Operation::WriteBytes {
                        rel_path,
                        data: data.to_vec(),
                        overwrite,
                    },
                    reservation: Some(reservation),
                }))
            }
            55 => {
                if handles.len() != 2 {
                    return Err("folder write_file expects folder and source file handles".into());
                }
                let folder_start = reader.u64()?;
                let folder_len = reader.u64()?;
                let src_start = reader.u64()?;
                let src_len = reader.u64()?;
                let overwrite = read_overwrite(reader)?;
                let rel_path = reader.str()?;
                if src_len > files::MAX_FILE_BYTES {
                    return Ok(Err(WriteError::TooLarge));
                }
                let Some(folder) = resolve_folder(handles[0], folder_start, folder_len) else {
                    return Ok(Err(WriteError::Unavailable));
                };
                let Ok(source) = files::resolve(handles[1]) else {
                    return Ok(Err(WriteError::Unreadable));
                };
                if !src_start
                    .checked_add(src_len)
                    .is_some_and(|end| end <= source.size)
                {
                    return Ok(Err(WriteError::Unreadable));
                }
                let Some(reservation) = files::reserve_handle() else {
                    return Ok(Err(WriteError::Unavailable));
                };
                Ok(Ok(Self {
                    folder,
                    operation: Operation::WriteFile {
                        source,
                        src_start,
                        src_len,
                        rel_path,
                        overwrite,
                    },
                    reservation: Some(reservation),
                }))
            }
            56 => {
                if handles.len() != 1 {
                    return Err("folder copy_file expects one folder handle".into());
                }
                let start = reader.u64()?;
                let len = reader.u64()?;
                let overwrite = read_overwrite(reader)?;
                let from_path = reader.str()?;
                let to_path = reader.str()?;
                let Some(folder) = resolve_folder(handles[0], start, len) else {
                    return Ok(Err(WriteError::Unavailable));
                };
                let Some(reservation) = files::reserve_handle() else {
                    return Ok(Err(WriteError::Unavailable));
                };
                Ok(Ok(Self {
                    folder,
                    operation: Operation::CopyFile {
                        from_path,
                        to_path,
                        overwrite,
                    },
                    reservation: Some(reservation),
                }))
            }
            57 => {
                if handles.len() != 1 {
                    return Err("folder rename_file expects one folder handle".into());
                }
                let start = reader.u64()?;
                let len = reader.u64()?;
                let overwrite = read_overwrite(reader)?;
                let from_path = reader.str()?;
                let to_path = reader.str()?;
                let Some(folder) = resolve_folder(handles[0], start, len) else {
                    return Ok(Err(WriteError::Unavailable));
                };
                let Some(reservation) = files::reserve_handle() else {
                    return Ok(Err(WriteError::Unavailable));
                };
                Ok(Ok(Self {
                    folder,
                    operation: Operation::RenameFile {
                        from_path,
                        to_path,
                        overwrite,
                    },
                    reservation: Some(reservation),
                }))
            }
            58 => {
                if handles.len() != 1 {
                    return Err("folder delete_file expects one folder handle".into());
                }
                let start = reader.u64()?;
                let len = reader.u64()?;
                let rel_path = reader.str()?;
                let Some(folder) = resolve_folder(handles[0], start, len) else {
                    return Ok(Err(WriteError::Unavailable));
                };
                Ok(Ok(Self {
                    folder,
                    operation: Operation::DeleteFile { rel_path },
                    reservation: None,
                }))
            }
            _ => Err(format!("unsupported folder write service kind {kind}")),
        }
    }

    pub(super) fn run(self, stop: &AtomicBool) -> Outcome {
        let reservation = self.reservation;
        match self.operation {
            Operation::CreateDir { rel_path } => entry_outcome(
                63,
                64,
                reservation,
                create_dir(&self.folder, &rel_path, stop),
            ),
            Operation::WriteBytes {
                rel_path,
                data,
                overwrite,
            } => entry_outcome(
                65,
                66,
                reservation,
                write_bytes(&self.folder, &rel_path, &data, overwrite, stop),
            ),
            Operation::WriteFile {
                source,
                src_start,
                src_len,
                rel_path,
                overwrite,
            } => entry_outcome(
                67,
                68,
                reservation,
                write_file(
                    &self.folder,
                    &source,
                    src_start,
                    src_len,
                    &rel_path,
                    overwrite,
                    stop,
                ),
            ),
            Operation::CopyFile {
                from_path,
                to_path,
                overwrite,
            } => entry_outcome(
                69,
                70,
                reservation,
                copy_file(&self.folder, &from_path, &to_path, overwrite, stop),
            ),
            Operation::RenameFile {
                from_path,
                to_path,
                overwrite,
            } => entry_outcome(
                71,
                72,
                reservation,
                rename_file(&self.folder, &from_path, &to_path, overwrite, stop),
            ),
            Operation::DeleteFile { rel_path } => {
                match delete_file(&self.folder, &rel_path, stop) {
                    Ok(()) => Outcome::Bytes(service_answer(true, 73, 0, &[])),
                    Err(code) => Outcome::Bytes(error(74, code)),
                }
            }
        }
    }
}

fn entry_outcome(
    tag: u16,
    err_tag: u16,
    reservation: Option<files::HandleReservation>,
    result: std::result::Result<Entry, WriteError>,
) -> Outcome {
    match (result, reservation) {
        (Ok(entry), Some(reservation)) => Outcome::FolderWrite {
            tag,
            entry,
            reservation,
        },
        (Ok(_), None) => Outcome::Bytes(error(err_tag, WriteError::Unavailable)),
        (Err(code), _) => Outcome::Bytes(error(err_tag, code)),
    }
}

fn resolve_folder(token: u64, start: u64, len: u64) -> Option<Arc<Folder>> {
    if start != 0 || len != 0 {
        return None;
    }
    files::resolve(token).ok().and_then(|entry| entry.folder)
}

fn read_overwrite(reader: &mut Reader<'_>) -> Result<bool> {
    match reader.u8()? {
        0 => Ok(false),
        1 => Ok(true),
        other => Err(format!("invalid overwrite flag {other}")),
    }
}

fn parse_rel_path(path: &str) -> std::result::Result<Vec<&str>, WriteError> {
    if path.is_empty() || path.len() > MAX_PATH_LEN {
        return Err(WriteError::InvalidPath);
    }
    let parts: Vec<&str> = path.split(['/', '\\']).collect();
    if parts.is_empty() || parts.len() > MAX_SEGMENTS {
        return Err(WriteError::InvalidPath);
    }
    for &part in &parts {
        if rooted::checked_name(OsStr::new(part)).is_err() {
            return Err(WriteError::InvalidPath);
        }
    }
    Ok(parts)
}

fn check_stop(stop: &AtomicBool) -> std::result::Result<(), WriteError> {
    if stop.load(Ordering::Relaxed) {
        return Err(WriteError::Unavailable);
    }
    Ok(())
}

fn navigate_parents(
    folder: &Folder,
    parents: &[&str],
    stop: &AtomicBool,
) -> std::result::Result<Directory, WriteError> {
    let mut dir = folder.clone_directory().map_err(map_io_error)?;
    for &segment in parents {
        check_stop(stop)?;
        dir = dir.subdir(OsStr::new(segment)).map_err(map_parent_error)?;
    }
    Ok(dir)
}

fn create_dir(
    folder: &Folder,
    rel_path: &str,
    stop: &AtomicBool,
) -> std::result::Result<Entry, WriteError> {
    let parts = parse_rel_path(rel_path)?;
    let (&leaf, parents) = parts.split_last().ok_or(WriteError::InvalidPath)?;
    let mut dir = folder.clone_directory().map_err(map_io_error)?;
    for &segment in parents {
        check_stop(stop)?;
        dir = dir
            .create_subdir(OsStr::new(segment))
            .map_err(map_parent_error)?;
    }
    check_stop(stop)?;
    let created = dir
        .create_folder_subdir(OsStr::new(leaf))
        .map_err(map_create_dir_error)?;
    Ok(Entry::child_folder(
        leaf.to_owned(),
        Folder::from_directory(created),
    ))
}

fn write_bytes(
    folder: &Folder,
    rel_path: &str,
    data: &[u8],
    overwrite: bool,
    stop: &AtomicBool,
) -> std::result::Result<Entry, WriteError> {
    if data.len() > MAX_INLINE_BYTES {
        return Err(WriteError::TooLarge);
    }
    let parts = parse_rel_path(rel_path)?;
    let (&leaf, parents) = parts.split_last().ok_or(WriteError::InvalidPath)?;
    let dir = navigate_parents(folder, parents, stop)?;
    write_to_dir(&dir, leaf, overwrite, stop, |dest| {
        write_slice(data, dest, stop)
    })
}

fn write_file(
    folder: &Folder,
    source: &Entry,
    src_start: u64,
    src_len: u64,
    rel_path: &str,
    overwrite: bool,
    stop: &AtomicBool,
) -> std::result::Result<Entry, WriteError> {
    if src_len > files::MAX_FILE_BYTES {
        return Err(WriteError::TooLarge);
    }
    let parts = parse_rel_path(rel_path)?;
    let (&leaf, parents) = parts.split_last().ok_or(WriteError::InvalidPath)?;
    let end = src_start
        .checked_add(src_len)
        .filter(|&end| end <= source.size)
        .ok_or(WriteError::Unreadable)?;
    {
        let input = source.lock_file().map_err(|_| WriteError::Unreadable)?;
        let disk_size = input.metadata().map_err(|_| WriteError::Unreadable)?.len();
        if end > disk_size {
            return Err(WriteError::Unreadable);
        }
    }
    let dir = navigate_parents(folder, parents, stop)?;
    write_to_dir(&dir, leaf, overwrite, stop, |dest| {
        let mut input = source.lock_file().map_err(|_| WriteError::Unreadable)?;
        let disk_size = input.metadata().map_err(|_| WriteError::Unreadable)?.len();
        if end > disk_size {
            return Err(WriteError::Unreadable);
        }
        copy_stream(&mut input, src_start, src_len, dest, stop)
    })
}

fn copy_file(
    folder: &Folder,
    from_path: &str,
    to_path: &str,
    overwrite: bool,
    stop: &AtomicBool,
) -> std::result::Result<Entry, WriteError> {
    let from_parts = parse_rel_path(from_path)?;
    let to_parts = parse_rel_path(to_path)?;
    let (&from_leaf, from_parents) = from_parts.split_last().ok_or(WriteError::InvalidPath)?;
    let (&to_leaf, to_parents) = to_parts.split_last().ok_or(WriteError::InvalidPath)?;

    let from_dir = navigate_parents(folder, from_parents, stop)?;
    check_stop(stop)?;
    let source = from_dir.read(OsStr::new(from_leaf)).map_err(map_io_error)?;
    let size = source.metadata().map_err(|_| WriteError::Unreadable)?.len();
    if size > files::MAX_FILE_BYTES {
        return Err(WriteError::TooLarge);
    }

    let to_dir = navigate_parents(folder, to_parents, stop)?;
    let mut source = Some(source);
    write_to_dir(&to_dir, to_leaf, overwrite, stop, |dest| {
        // Take and drop the source handle before `write_to_dir` renames the
        // staging file into place, so copying a file onto itself succeeds.
        let mut input = source.take().ok_or(WriteError::Unreadable)?;
        copy_stream(&mut input, 0, size, dest, stop)
    })
}

fn rename_file(
    folder: &Folder,
    from_path: &str,
    to_path: &str,
    overwrite: bool,
    stop: &AtomicBool,
) -> std::result::Result<Entry, WriteError> {
    let from_parts = parse_rel_path(from_path)?;
    let to_parts = parse_rel_path(to_path)?;
    let (&from_leaf, from_parents) = from_parts.split_last().ok_or(WriteError::InvalidPath)?;
    let (&to_leaf, to_parents) = to_parts.split_last().ok_or(WriteError::InvalidPath)?;

    let from_dir = navigate_parents(folder, from_parents, stop)?;
    check_stop(stop)?;
    let source = from_dir
        .open_for_removal(OsStr::new(from_leaf))
        .map_err(map_io_error)?;
    rooted::single_link(&source).map_err(map_io_error)?;

    let to_dir = navigate_parents(folder, to_parents, stop)?;
    let to_leaf_os = OsStr::new(to_leaf);
    if overwrite {
        match to_dir.read(to_leaf_os) {
            Ok(existing) => {
                let same = matches!(
                    (rooted::identity(&existing), rooted::identity(&source)),
                    (Ok(existing_id), Ok(source_id)) if existing_id == source_id
                );
                if !same {
                    rooted::single_link(&existing).map_err(map_io_error)?;
                }
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(map_io_error(error)),
        }
    }
    check_stop(stop)?;
    to_dir
        .rename_into(&source, to_leaf_os, overwrite)
        .map_err(map_io_error)?;
    drop(source);
    open_file_snapshot(&to_dir, to_leaf)
}

fn delete_file(
    folder: &Folder,
    rel_path: &str,
    stop: &AtomicBool,
) -> std::result::Result<(), WriteError> {
    let parts = parse_rel_path(rel_path)?;
    let (&leaf, parents) = parts.split_last().ok_or(WriteError::InvalidPath)?;
    let dir = navigate_parents(folder, parents, stop)?;
    check_stop(stop)?;
    let file = dir
        .open_for_removal(OsStr::new(leaf))
        .map_err(map_io_error)?;
    rooted::single_link(&file).map_err(map_io_error)?;
    rooted::remove(&file).map_err(map_io_error)
}

fn write_to_dir(
    dir: &Directory,
    leaf: &str,
    overwrite: bool,
    stop: &AtomicBool,
    mut populate: impl FnMut(&mut File) -> std::result::Result<(), WriteError>,
) -> std::result::Result<Entry, WriteError> {
    check_stop(stop)?;
    let leaf_os = OsStr::new(leaf);
    if overwrite {
        match dir.read(leaf_os) {
            Ok(existing) => rooted::single_link(&existing).map_err(map_io_error)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(map_io_error(error)),
        }
        let mut staged = create_staging_file(dir)?;
        let commit = populate(&mut staged)
            .and_then(|()| {
                check_stop(stop)?;
                staged.sync_all().map_err(map_io_error)
            })
            .and_then(|()| {
                check_stop(stop)?;
                dir.rename_into(&staged, leaf_os, true)
                    .map_err(map_io_error)
            });
        if let Err(err) = commit {
            let _ = rooted::remove(&staged);
            return Err(err);
        }
        drop(staged);
    } else {
        let mut file = dir.create_file(leaf_os).map_err(map_io_error)?;
        let finish = populate(&mut file).and_then(|()| {
            check_stop(stop)?;
            file.sync_all().map_err(map_io_error)
        });
        if let Err(err) = finish {
            let _ = rooted::remove(&file);
            return Err(err);
        }
        drop(file);
    }
    open_file_snapshot(dir, leaf)
}

fn open_file_snapshot(dir: &Directory, leaf: &str) -> std::result::Result<Entry, WriteError> {
    let read_file = dir.read(OsStr::new(leaf)).map_err(map_io_error)?;
    let size = read_file.metadata().map_err(map_io_error)?.len();
    Ok(Entry::folder_file(PathBuf::from(leaf), read_file, size))
}

fn create_staging_file(dir: &Directory) -> std::result::Result<File, WriteError> {
    for _ in 0..8 {
        let mut random = [0u8; 16];
        if !crate::win32::crypto::random(&mut random) {
            return Err(WriteError::Unavailable);
        }
        let name = format!(".roc-tmp-{}.tmp", hex(&random));
        match dir.create_file(OsStr::new(&name)) {
            Ok(file) => return Ok(file),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(map_io_error(error)),
        }
    }
    Err(WriteError::Unavailable)
}

fn write_slice(
    data: &[u8],
    dest: &mut File,
    stop: &AtomicBool,
) -> std::result::Result<(), WriteError> {
    for chunk in data.chunks(COPY_CHUNK) {
        check_stop(stop)?;
        dest.write_all(chunk).map_err(map_io_error)?;
    }
    Ok(())
}

fn copy_stream(
    source: &mut File,
    start: u64,
    len: u64,
    dest: &mut File,
    stop: &AtomicBool,
) -> std::result::Result<(), WriteError> {
    source
        .seek(SeekFrom::Start(start))
        .map_err(|_| WriteError::Unreadable)?;
    let mut remaining = len;
    let mut buffer = vec![0u8; COPY_CHUNK.min(len as usize)];
    while remaining > 0 {
        check_stop(stop)?;
        let want = remaining.min(buffer.len() as u64) as usize;
        let read = source
            .read(&mut buffer[..want])
            .map_err(|_| WriteError::Unreadable)?;
        if read == 0 {
            return Err(WriteError::Unreadable);
        }
        dest.write_all(&buffer[..read]).map_err(map_io_error)?;
        remaining -= read as u64;
    }
    Ok(())
}

fn hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        let _ = write!(out, "{byte:02x}");
    }
    out
}

fn map_parent_error(error: io::Error) -> WriteError {
    if error.raw_os_error() == Some(ERROR_DIRECTORY as i32) {
        return WriteError::InvalidPath;
    }
    map_io_error(error)
}

fn map_create_dir_error(error: io::Error) -> WriteError {
    if error.raw_os_error() == Some(ERROR_DIRECTORY as i32) {
        return WriteError::AlreadyExists;
    }
    map_io_error(error)
}

fn map_io_error(error: io::Error) -> WriteError {
    if let Some(code) = error.raw_os_error() {
        match code as u32 {
            ERROR_FILE_NOT_FOUND | ERROR_PATH_NOT_FOUND => return WriteError::NotFound,
            ERROR_ALREADY_EXISTS | ERROR_FILE_EXISTS => return WriteError::AlreadyExists,
            ERROR_INVALID_NAME | ERROR_BAD_PATHNAME | ERROR_FILENAME_EXCED_RANGE => {
                return WriteError::InvalidPath;
            }
            ERROR_ACCESS_DENIED
            | ERROR_SHARING_VIOLATION
            | ERROR_LOCK_VIOLATION
            | ERROR_WRITE_PROTECT => return WriteError::AccessDenied,
            _ => {}
        }
    }
    match error.kind() {
        io::ErrorKind::NotFound => WriteError::NotFound,
        io::ErrorKind::AlreadyExists => WriteError::AlreadyExists,
        io::ErrorKind::PermissionDenied | io::ErrorKind::InvalidInput => WriteError::AccessDenied,
        io::ErrorKind::UnexpectedEof => WriteError::Unreadable,
        _ => WriteError::Unavailable,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Storage::FileSystem::{FILE_SHARE_READ, FILE_SHARE_WRITE};

    struct Scratch(PathBuf);

    impl Scratch {
        fn new(label: &str) -> Self {
            let path = std::env::temp_dir().join(format!(
                "roc-folder-write-{label}-{}-{}",
                std::process::id(),
                files::next_token()
            ));
            std::fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn folder(&self) -> Folder {
            Folder::open(&self.0).unwrap()
        }
    }

    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn create_dir_builds_nested_folders_idempotently_and_returns_usable_handle() {
        let scratch = Scratch::new("mkdir");
        let root = scratch.folder();
        let stop = AtomicBool::new(false);

        let entry = create_dir(&root, "imports/2026/raw", &stop).unwrap();
        assert_eq!(entry.size, 0);
        let child = entry.folder.as_ref().unwrap();

        // Idempotent when called again on an existing nested directory.
        let again = create_dir(&root, "imports\\2026\\raw", &stop).unwrap();
        assert!(again.folder.is_some());

        // Returned child folder handle supports both writes and listing.
        let written = write_bytes(child, "data.csv", b"a,b\n1,2\n", true, &stop).unwrap();
        assert_eq!(written.size, 8);
        assert_eq!(written.read_range(0, 8).unwrap(), b"a,b\n1,2\n");

        let (listed, flags) = child.list(16, &[], &stop).unwrap();
        assert_eq!(flags, 0);
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].read_range(0, 8).unwrap(), b"a,b\n1,2\n");

        // Creating a dir over an existing file fails with AlreadyExists.
        assert_eq!(
            create_dir(&root, "imports/2026/raw/data.csv", &stop).err(),
            Some(WriteError::AlreadyExists)
        );
    }

    #[test]
    fn write_bytes_enforces_overwrite_flag_and_atomic_replacement() {
        let scratch = Scratch::new("write-bytes");
        let root = scratch.folder();
        let stop = AtomicBool::new(false);

        // Missing parent directory is NotFound.
        assert_eq!(
            write_bytes(&root, "missing/a.txt", b"hello", true, &stop).err(),
            Some(WriteError::NotFound)
        );

        create_dir(&root, "notes", &stop).unwrap();

        // Exclusive create succeeds on a new file, then rejects duplicate.
        let created = write_bytes(&root, "notes/item.txt", b"first", false, &stop).unwrap();
        assert_eq!(created.size, 5);
        assert_eq!(created.read_range(0, 5).unwrap(), b"first");
        assert_eq!(
            write_bytes(&root, "notes/item.txt", b"second", false, &stop).err(),
            Some(WriteError::AlreadyExists)
        );
        assert_eq!(
            std::fs::read(scratch.0.join("notes").join("item.txt")).unwrap(),
            b"first"
        );

        // Overwrite atomically replaces and leaves no temp file behind, while
        // the previously returned immutable read handle still reads its old bytes.
        let replaced = write_bytes(&root, "notes/item.txt", b"updated!", true, &stop).unwrap();
        assert_eq!(created.read_range(0, 5).unwrap(), b"first");
        assert_eq!(replaced.size, 8);
        assert_eq!(replaced.read_range(0, 8).unwrap(), b"updated!");
        assert_eq!(
            std::fs::read(scratch.0.join("notes").join("item.txt")).unwrap(),
            b"updated!"
        );
        assert_eq!(
            std::fs::read_dir(scratch.0.join("notes")).unwrap().count(),
            1
        );

        // Failed atomic overwrite (target locked against delete) preserves old file and cleans temp file.
        let target_path = scratch.0.join("notes").join("item.txt");
        let locked = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
            .open(&target_path)
            .unwrap();
        assert_eq!(
            write_bytes(&root, "notes/item.txt", b"blocked", true, &stop).err(),
            Some(WriteError::AccessDenied)
        );
        drop(locked);
        assert_eq!(std::fs::read(&target_path).unwrap(), b"updated!");
        assert_eq!(
            std::fs::read_dir(scratch.0.join("notes")).unwrap().count(),
            1
        );
    }

    #[test]
    fn write_file_streams_slice_with_overwrite_semantics() {
        let scratch = Scratch::new("write-file");
        let root = scratch.folder();
        let stop = AtomicBool::new(false);

        let src_path = scratch.0.join("source.bin");
        std::fs::write(&src_path, b"0123456789abcdef").unwrap();
        let source = Entry::open_picked(&src_path).unwrap();

        create_dir(&root, "out", &stop).unwrap();
        let written = write_file(&root, &source, 4, 6, "out/slice.bin", false, &stop).unwrap();
        assert_eq!(written.size, 6);
        assert_eq!(written.read_range(0, 6).unwrap(), b"456789");

        // Exclusive create fails if target exists.
        assert_eq!(
            write_file(&root, &source, 0, 4, "out/slice.bin", false, &stop).err(),
            Some(WriteError::AlreadyExists)
        );

        // Overwrite replaces cleanly.
        let overwritten = write_file(&root, &source, 10, 6, "out/slice.bin", true, &stop).unwrap();
        assert_eq!(overwritten.size, 6);
        assert_eq!(overwritten.read_range(0, 6).unwrap(), b"abcdef");

        // Out-of-bounds range is Unreadable.
        assert_eq!(
            write_file(&root, &source, 12, 10, "out/bad.bin", true, &stop).err(),
            Some(WriteError::Unreadable)
        );

        // Oversized length is TooLarge.
        assert_eq!(
            write_file(
                &root,
                &source,
                0,
                files::MAX_FILE_BYTES + 1,
                "out/huge.bin",
                true,
                &stop
            )
            .err(),
            Some(WriteError::TooLarge)
        );
    }

    #[test]
    fn copy_file_copies_across_subdirs_and_respects_overwrite() {
        let scratch = Scratch::new("copy-file");
        let root = scratch.folder();
        let stop = AtomicBool::new(false);

        create_dir(&root, "imports", &stop).unwrap();
        create_dir(&root, "originals", &stop).unwrap();
        write_bytes(&root, "imports/raw.csv", b"col1,col2\n1,2\n", true, &stop).unwrap();

        let copied =
            copy_file(&root, "imports/raw.csv", "originals/raw.csv", false, &stop).unwrap();
        assert_eq!(copied.size, 14);
        assert_eq!(copied.read_range(0, 14).unwrap(), b"col1,col2\n1,2\n");
        // Original still exists untouched.
        assert_eq!(
            std::fs::read(scratch.0.join("imports").join("raw.csv")).unwrap(),
            b"col1,col2\n1,2\n"
        );

        // Exclusive copy refuses overwrite.
        assert_eq!(
            copy_file(&root, "imports/raw.csv", "originals/raw.csv", false, &stop).err(),
            Some(WriteError::AlreadyExists)
        );

        // Overwrite copy updates destination.
        write_bytes(&root, "imports/raw.csv", b"new-content", true, &stop).unwrap();
        let updated =
            copy_file(&root, "imports/raw.csv", "originals/raw.csv", true, &stop).unwrap();
        assert_eq!(updated.read_range(0, 11).unwrap(), b"new-content");

        // Missing source returns NotFound.
        assert_eq!(
            copy_file(&root, "imports/nope.csv", "originals/nope.csv", true, &stop).err(),
            Some(WriteError::NotFound)
        );
    }

    #[test]
    fn rename_file_moves_across_subdirs_and_respects_overwrite() {
        let scratch = Scratch::new("rename-file");
        let root = scratch.folder();
        let stop = AtomicBool::new(false);

        create_dir(&root, "imports", &stop).unwrap();
        create_dir(&root, "archive", &stop).unwrap();
        write_bytes(&root, "imports/old.xlsx", b"workbook-v1", true, &stop).unwrap();
        write_bytes(&root, "archive/existing.xlsx", b"old-archive", true, &stop).unwrap();

        // Cross-subdir rename with overwrite=false fails when target exists.
        assert_eq!(
            rename_file(
                &root,
                "imports/old.xlsx",
                "archive/existing.xlsx",
                false,
                &stop
            )
            .err(),
            Some(WriteError::AlreadyExists)
        );
        assert!(scratch.0.join("imports").join("old.xlsx").exists());

        // Cross-subdir rename to fresh name succeeds.
        let moved = rename_file(
            &root,
            "imports/old.xlsx",
            "archive/canonical.xlsx",
            false,
            &stop,
        )
        .unwrap();
        assert_eq!(moved.size, 11);
        assert_eq!(moved.read_range(0, 11).unwrap(), b"workbook-v1");
        assert!(!scratch.0.join("imports").join("old.xlsx").exists());
        assert!(scratch.0.join("archive").join("canonical.xlsx").exists());

        // Overwrite rename replaces existing target.
        let replaced = rename_file(
            &root,
            "archive/canonical.xlsx",
            "archive/existing.xlsx",
            true,
            &stop,
        )
        .unwrap();
        assert_eq!(replaced.read_range(0, 11).unwrap(), b"workbook-v1");
        assert!(!scratch.0.join("archive").join("canonical.xlsx").exists());
    }

    #[test]
    fn delete_file_removes_regular_file_and_rejects_missing_or_hard_linked() {
        let scratch = Scratch::new("delete-file");
        let root = scratch.folder();
        let stop = AtomicBool::new(false);

        let held = write_bytes(&root, "temp.txt", b"bye", true, &stop).unwrap();
        delete_file(&root, "temp.txt", &stop).unwrap();
        assert!(!scratch.0.join("temp.txt").exists());
        assert_eq!(held.read_range(0, 3).unwrap(), b"bye");
        // Deleted path can be immediately recreated while old read handle is still open.
        let recreated = write_bytes(&root, "temp.txt", b"fresh", false, &stop).unwrap();
        assert_eq!(recreated.read_range(0, 5).unwrap(), b"fresh");
        delete_file(&root, "temp.txt", &stop).unwrap();
        assert_eq!(
            delete_file(&root, "temp.txt", &stop).err(),
            Some(WriteError::NotFound)
        );

        // Hard-linked file is refused by single_link check.
        let outer = Scratch::new("delete-outer");
        let outer_file = outer.0.join("external.txt");
        std::fs::write(&outer_file, b"keep").unwrap();
        let link_inside = scratch.0.join("linked.txt");
        std::fs::hard_link(&outer_file, &link_inside).unwrap();

        assert_eq!(
            delete_file(&root, "linked.txt", &stop).err(),
            Some(WriteError::AccessDenied)
        );
        assert_eq!(
            write_bytes(&root, "linked.txt", b"overwrite", true, &stop).err(),
            Some(WriteError::AccessDenied)
        );
        assert_eq!(std::fs::read(&outer_file).unwrap(), b"keep");
    }

    #[test]
    fn rejects_traversal_absolute_paths_reserved_names_and_stays_rooted_after_folder_rename() {
        let scratch = Scratch::new("security");
        let selected = scratch.0.join("project");
        let moved = scratch.0.join("moved-project");
        std::fs::create_dir(&selected).unwrap();
        let folder = Folder::open(&selected).unwrap();
        let stop = AtomicBool::new(false);

        for bad in [
            "",
            ".",
            "..",
            "../escape.txt",
            "sub/../../escape.txt",
            "/leading.txt",
            "\\leading.txt",
            "trailing/",
            "double//slash.txt",
            "C:\\Windows\\win.ini",
            "C:/Windows/win.ini",
            "C:relative.txt",
            "\\\\server\\share\\file.txt",
            "CON",
            "con.txt",
            "NUL.log",
            "COM1",
            "LPT2.txt",
            "com¹.doc",
            "file.txt:ads",
            "trailing-space.txt ",
            "trailing-dot.",
            "bad\0null.txt",
        ] {
            assert_eq!(
                create_dir(&folder, bad, &stop).err(),
                Some(WriteError::InvalidPath),
                "create_dir should reject {bad:?}"
            );
            assert_eq!(
                write_bytes(&folder, bad, b"x", true, &stop).err(),
                Some(WriteError::InvalidPath),
                "write_bytes should reject {bad:?}"
            );
            assert_eq!(
                delete_file(&folder, bad, &stop).err(),
                Some(WriteError::InvalidPath),
                "delete_file should reject {bad:?}"
            );
        }

        // Rename the root directory externally and replace its old path with a decoy.
        // Writes via the held Folder handle must still go to the original moved directory.
        std::fs::rename(&selected, &moved).unwrap();
        std::fs::create_dir(&selected).unwrap();

        write_bytes(&folder, "scoped.txt", b"real", true, &stop).unwrap();
        assert_eq!(std::fs::read(moved.join("scoped.txt")).unwrap(), b"real");
        assert!(!selected.join("scoped.txt").exists());
    }

    #[test]
    fn wire_request_rejects_oversized_inline_payload() {
        let scratch = Scratch::new("wire-cap");
        let (_, tokens) = files::folder_selection(Some(scratch.0.clone()));
        let token = tokens[0];

        let mut payload = Vec::new();
        payload.extend_from_slice(&0u64.to_le_bytes()); // start
        payload.extend_from_slice(&0u64.to_le_bytes()); // len
        payload.push(1); // overwrite
        crate::wire::put_str(&mut payload, "big.bin");
        let big_len = (MAX_INLINE_BYTES + 1) as u32;
        payload.extend_from_slice(&big_len.to_le_bytes());
        payload.resize(payload.len() + big_len as usize, 0);

        let mut reader = Reader::new(&payload);
        let parsed = Request::read(54, &[token], &mut reader).unwrap();
        assert!(reader.done());
        assert_eq!(parsed.err(), Some(WriteError::TooLarge));
        files::discard_entries(tokens);
    }

    #[test]
    fn effects_dispatch_round_trips_all_six_folder_write_kinds() {
        use crate::Event;
        use crate::effects::{Effects, register_files_for_tests};
        use crate::wire::Declarations;
        use std::sync::mpsc;
        use std::time::{Duration, Instant};

        fn next_event(effects: &mut Effects, rx: &mpsc::Receiver<Event>) -> Event {
            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                effects.poll();
                if let Ok(event) = rx.try_recv() {
                    return event;
                }
                std::thread::sleep(Duration::from_millis(2));
            }
            panic!("timed out waiting for effect answer");
        }

        /// What arrived instead of the expected event: its kind, handler
        /// and raw service answer (tag at bytes 2..4, error code last).
        fn describe(event: &Event) -> String {
            match event {
                Event::Turn {
                    handler, payload, ..
                } => format!("Turn for handler {handler}: {payload:?}"),
                Event::Files {
                    handler, record, ..
                } => format!("Files for handler {handler}: {record:?}"),
                Event::Answer { id, record, .. } => format!("Answer for id {id}: {record:?}"),
            }
        }

        fn parse_answer(bytes: &[u8]) -> (u16, u32, &[u8]) {
            assert_eq!(bytes[0], 32);
            assert_eq!(bytes[1], 1);
            let tag = u16::from_le_bytes(bytes[2..4].try_into().unwrap());
            let handle_count = u32::from_le_bytes(bytes[4..8].try_into().unwrap());
            let body_len = u32::from_le_bytes(bytes[8..12].try_into().unwrap()) as usize;
            assert_eq!(bytes.len(), 12 + body_len);
            (tag, handle_count, &bytes[12..])
        }

        register_files_for_tests();
        let scratch = Scratch::new("dispatch");
        let (_, root_tokens) = files::folder_selection(Some(scratch.0.clone()));
        let root_token = root_tokens[0];
        let (tx, rx) = mpsc::channel();
        let mut effects = Effects::new(tx, Declarations::default()).unwrap();

        // 53: create_dir -> tag 63 + Folder handle
        let mut req = Vec::new();
        req.extend_from_slice(&0u64.to_le_bytes());
        req.extend_from_slice(&0u64.to_le_bytes());
        crate::wire::put_str(&mut req, "sub/dir");
        effects
            .start(1, 53, 0, &[root_token], &mut Reader::new(&req))
            .unwrap();
        let event = next_event(&mut effects, &rx);
        let Event::Answer {
            id,
            record,
            handles,
        } = event
        else {
            panic!(
                "expected Answer event for create_dir, got {}",
                describe(&event)
            );
        };
        assert_eq!(id, 1);
        let (tag, count, body) = parse_answer(&record);
        assert_eq!((tag, count, handles.len()), (63, 1, 1));
        let mut snap = Reader::new(body);
        assert_eq!(snap.u64().unwrap(), 0);
        assert_eq!(snap.string().unwrap(), "dir");
        assert_eq!(snap.string().unwrap(), "");
        assert!(snap.done());
        let subdir_token = handles.take()[0];

        // 54: write_bytes into returned subdir handle -> tag 65 + File handle
        let mut req = Vec::new();
        req.extend_from_slice(&0u64.to_le_bytes());
        req.extend_from_slice(&0u64.to_le_bytes());
        req.push(1);
        crate::wire::put_str(&mut req, "hello.txt");
        req.extend_from_slice(&5u32.to_le_bytes());
        req.extend_from_slice(b"hello");
        effects
            .start(2, 54, 0, &[subdir_token], &mut Reader::new(&req))
            .unwrap();
        let event = next_event(&mut effects, &rx);
        let Event::Answer {
            record, handles, ..
        } = event
        else {
            panic!(
                "expected Answer event for write_bytes, got {}",
                describe(&event)
            );
        };
        let (tag, count, body) = parse_answer(&record);
        assert_eq!((tag, count, handles.len()), (65, 1, 1));
        let mut snap = Reader::new(body);
        assert_eq!(snap.u64().unwrap(), 5);
        assert_eq!(snap.string().unwrap(), "hello.txt");
        assert_eq!(snap.string().unwrap(), "text/plain");
        let file_token = handles.take()[0];

        // 55: write_file from file_token slice -> tag 67 + File handle
        let mut req = Vec::new();
        req.extend_from_slice(&0u64.to_le_bytes());
        req.extend_from_slice(&0u64.to_le_bytes());
        req.extend_from_slice(&1u64.to_le_bytes());
        req.extend_from_slice(&3u64.to_le_bytes());
        req.push(0);
        crate::wire::put_str(&mut req, "sub/slice.txt");
        effects
            .start(3, 55, 0, &[root_token, file_token], &mut Reader::new(&req))
            .unwrap();
        let event = next_event(&mut effects, &rx);
        let Event::Answer {
            record, handles, ..
        } = event
        else {
            panic!(
                "expected Answer event for write_file, got {}",
                describe(&event)
            );
        };
        let (tag, count, body) = parse_answer(&record);
        assert_eq!((tag, count, handles.len()), (67, 1, 1));
        assert_eq!(
            files::resolve(handles[0])
                .unwrap()
                .read_range(0, 3)
                .unwrap(),
            b"ell"
        );
        let mut snap = Reader::new(body);
        assert_eq!(snap.u64().unwrap(), 3);
        assert_eq!(snap.string().unwrap(), "slice.txt");
        drop(handles);

        // 56: copy_file -> tag 69 + File handle
        let mut req = Vec::new();
        req.extend_from_slice(&0u64.to_le_bytes());
        req.extend_from_slice(&0u64.to_le_bytes());
        req.push(0);
        crate::wire::put_str(&mut req, "sub/slice.txt");
        crate::wire::put_str(&mut req, "sub/copied.txt");
        effects
            .start(4, 56, 0, &[root_token], &mut Reader::new(&req))
            .unwrap();
        let event = next_event(&mut effects, &rx);
        let Event::Answer {
            record, handles, ..
        } = event
        else {
            panic!(
                "expected Answer event for copy_file, got {}",
                describe(&event)
            );
        };
        let (tag, count, _) = parse_answer(&record);
        assert_eq!((tag, count, handles.len()), (69, 1, 1));
        drop(handles);

        // 57: rename_file -> tag 71 + File handle
        let mut req = Vec::new();
        req.extend_from_slice(&0u64.to_le_bytes());
        req.extend_from_slice(&0u64.to_le_bytes());
        req.push(0);
        crate::wire::put_str(&mut req, "sub/copied.txt");
        crate::wire::put_str(&mut req, "sub/moved.txt");
        effects
            .start(5, 57, 0, &[root_token], &mut Reader::new(&req))
            .unwrap();
        let event = next_event(&mut effects, &rx);
        let Event::Answer {
            record, handles, ..
        } = event
        else {
            panic!(
                "expected Answer event for rename_file, got {}",
                describe(&event)
            );
        };
        let (tag, count, _) = parse_answer(&record);
        assert_eq!((tag, count, handles.len()), (71, 1, 1));
        drop(handles);

        // 58: delete_file -> tag 73 empty Turn, then repeat -> tag 74 [1] (NotFound)
        let mut req = Vec::new();
        req.extend_from_slice(&0u64.to_le_bytes());
        req.extend_from_slice(&0u64.to_le_bytes());
        crate::wire::put_str(&mut req, "sub/moved.txt");
        effects
            .start(6, 58, 0, &[root_token], &mut Reader::new(&req))
            .unwrap();
        let event = next_event(&mut effects, &rx);
        let Event::Answer {
            record: payload, ..
        } = event
        else {
            panic!(
                "expected Answer event for delete_file, got {}",
                describe(&event)
            );
        };
        assert_eq!(parse_answer(&payload), (73, 0, &[][..]));

        effects
            .start(7, 58, 0, &[root_token], &mut Reader::new(&req))
            .unwrap();
        let event = next_event(&mut effects, &rx);
        let Event::Answer {
            record: payload, ..
        } = event
        else {
            panic!(
                "expected Answer event for missing delete_file, got {}",
                describe(&event)
            );
        };
        assert_eq!(parse_answer(&payload), (74, 0, &[1u8][..]));

        files::discard_entries(vec![root_token, subdir_token, file_token]);
    }

    #[test]
    fn folder_writes_refuse_at_handle_ceiling_without_mutating_disk() {
        let scratch = Scratch::new("ceiling");
        std::fs::write(scratch.0.join("keep.txt"), b"original").unwrap();
        let (_, root_tokens) = files::folder_selection(Some(scratch.0.clone()));
        let root_token = root_tokens[0];

        let mut create_req = Vec::new();
        create_req.extend_from_slice(&0u64.to_le_bytes());
        create_req.extend_from_slice(&0u64.to_le_bytes());
        crate::wire::put_str(&mut create_req, "should-not-exist");

        let mut write_req = Vec::new();
        write_req.extend_from_slice(&0u64.to_le_bytes());
        write_req.extend_from_slice(&0u64.to_le_bytes());
        write_req.push(1); // Overwrite
        crate::wire::put_str(&mut write_req, "keep.txt");
        write_req.extend_from_slice(&7u32.to_le_bytes());
        write_req.extend_from_slice(b"clobber");

        let mut delete_req = Vec::new();
        delete_req.extend_from_slice(&0u64.to_le_bytes());
        delete_req.extend_from_slice(&0u64.to_le_bytes());
        crate::wire::put_str(&mut delete_req, "keep.txt");

        // Reach the ceiling on this thread only: filling the shared table
        // would refuse handles to every test running alongside this one.
        let (create_res, write_res, delete_res) = files::at_handle_ceiling(|| {
            let create_res = Request::read(53, &[root_token], &mut Reader::new(&create_req))
                .unwrap()
                .err();
            let write_res = Request::read(54, &[root_token], &mut Reader::new(&write_req))
                .unwrap()
                .err();
            let delete_res = Request::read(58, &[root_token], &mut Reader::new(&delete_req))
                .unwrap()
                .is_ok();
            (create_res, write_res, delete_res)
        });

        assert_eq!(create_res, Some(WriteError::Unavailable));
        assert_eq!(write_res, Some(WriteError::Unavailable));
        assert!(delete_res);
        assert!(!scratch.0.join("should-not-exist").exists());
        assert_eq!(
            std::fs::read(scratch.0.join("keep.txt")).unwrap(),
            b"original"
        );

        // A failing write_bytes request (FailIfExists on keep.txt) drops its reservation cleanly.
        let mut conflict_req = Vec::new();
        conflict_req.extend_from_slice(&0u64.to_le_bytes());
        conflict_req.extend_from_slice(&0u64.to_le_bytes());
        conflict_req.push(0); // FailIfExists
        crate::wire::put_str(&mut conflict_req, "keep.txt");
        conflict_req.extend_from_slice(&3u32.to_le_bytes());
        conflict_req.extend_from_slice(b"new");
        let parsed = Request::read(54, &[root_token], &mut Reader::new(&conflict_req))
            .unwrap()
            .ok()
            .unwrap();
        let outcome = parsed.run(&AtomicBool::new(false));
        assert!(matches!(outcome, Outcome::Bytes(_)));
        assert_eq!(
            std::fs::read(scratch.0.join("keep.txt")).unwrap(),
            b"original"
        );

        files::discard_entries(root_tokens);
    }
}
