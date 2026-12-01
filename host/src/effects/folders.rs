use super::{
    Result,
    files::{self, Entry},
};
use crate::wire::Reader;
use std::collections::BTreeMap;
use std::ffi::OsString;
use std::fs::{File, OpenOptions};
use std::io;
use std::mem::{offset_of, size_of};
use std::os::windows::ffi::OsStringExt;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::{AsRawHandle, FromRawHandle};
use std::path::{Path, PathBuf};
use std::ptr::null;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use windows_sys::Wdk::Foundation::OBJECT_ATTRIBUTES;
use windows_sys::Wdk::Storage::FileSystem::{
    FILE_NON_DIRECTORY_FILE, FILE_OPEN, FILE_OPEN_REPARSE_POINT, FILE_SYNCHRONOUS_IO_NONALERT,
    NtCreateFile,
};
use windows_sys::Win32::Foundation::{ERROR_NO_MORE_FILES, RtlNtStatusToDosError, UNICODE_STRING};
use windows_sys::Win32::Storage::FileSystem::{
    BY_HANDLE_FILE_INFORMATION, FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_NORMAL,
    FILE_ATTRIBUTE_REPARSE_POINT, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OPEN_REPARSE_POINT,
    FILE_GENERIC_READ, FILE_ID_BOTH_DIR_INFO, FILE_LIST_DIRECTORY, FILE_READ_ATTRIBUTES,
    FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE, FILE_TRAVERSE, FileIdBothDirectoryInfo,
    FileIdBothDirectoryRestartInfo, GetFileInformationByHandle, GetFileInformationByHandleEx,
    SYNCHRONIZE,
};
use windows_sys::Win32::System::IO::IO_STATUS_BLOCK;

const MAX_RESULTS: usize = 16;
const MAX_SCANNED: usize = 4096;
pub(super) const TIMEOUT_MS: u32 = 10_000;

pub(super) struct Folder(Mutex<File>);

pub(super) struct Request {
    pub(super) folder: Arc<Folder>,
    pub(super) limit: usize,
}

pub(super) fn request(handles: &[u64], reader: &mut Reader<'_>) -> Result<Option<Request>> {
    if handles.len() != 1 {
        return Err("folder service expects one folder handle".into());
    }
    let start = reader.u64()?;
    let len = reader.u64()?;
    let limit = usize::from(reader.u8()?);
    let valid_limit = (1..=MAX_RESULTS).contains(&limit).then_some(limit);
    let folder = files::resolve(handles[0])
        .ok()
        .and_then(|entry| entry.folder);
    Ok(if start == 0 && len == 0 {
        folder
            .zip(valid_limit)
            .map(|(folder, limit)| Request { folder, limit })
    } else {
        None
    })
}

pub(super) fn answer_body(count: usize, flags: u8) -> Vec<u8> {
    let mut record = Vec::with_capacity(5);
    record.push(flags);
    record.extend((count as u32).to_le_bytes());
    record
}

impl Folder {
    pub(super) fn open(path: &Path) -> io::Result<Self> {
        let handle = OpenOptions::new()
            .access_mode(FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES | FILE_TRAVERSE | SYNCHRONIZE)
            .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)?;
        let metadata = handle.metadata()?;
        if !metadata.is_dir() || metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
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

    pub(super) fn list(&self, limit: usize, stop: &AtomicBool) -> io::Result<(Vec<Entry>, u8)> {
        let handle = self.0.lock().unwrap();
        let (names, mut issues) = candidates(&handle, limit, stop)?;
        let mut files = Vec::new();
        for (name, id) in names {
            check_cancelled(stop)?;
            match open_child(&handle, name, id) {
                Ok(file) => files.push(file),
                Err(_) => issues |= 2,
            }
        }
        Ok((files, issues))
    }
}

type Names = BTreeMap<Vec<u16>, u64>;

fn candidates(folder: &File, limit: usize, stop: &AtomicBool) -> io::Result<(Names, u8)> {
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
            if item.attributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
                issues |= 2;
            } else if item.attributes & FILE_ATTRIBUTE_DIRECTORY == 0 {
                names.insert(item.name, item.id);
                if names.len() > limit {
                    names.pop_last();
                    issues |= 1;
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

struct DirectoryItem {
    next: usize,
    attributes: u32,
    id: u64,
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
    Ok(DirectoryItem {
        next,
        name,
        attributes: word(offset_of!(Info, FileAttributes)),
        id: u64::from_le_bytes(header[id_at..id_at + 8].try_into().unwrap()),
    })
}

fn open_child(folder: &File, mut name: Vec<u16>, expected_id: u64) -> io::Result<Entry> {
    use std::path::Component;
    let leaf = OsString::from_wide(&name);
    let mut parts = Path::new(&leaf).components();
    // The native open is relative to the retained directory. Reject stream syntax too.
    if !matches!(
        (parts.next(), parts.next()),
        (Some(Component::Normal(_)), None)
    ) || name.iter().any(|c| matches!(c, 0 | 47 | 58 | 92))
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let length = u16::try_from(name.len() * 2).map_err(|_| io::ErrorKind::InvalidInput)?;
    let mut object_name = UNICODE_STRING {
        Length: length,
        MaximumLength: length,
        Buffer: name.as_mut_ptr(),
    };
    let attributes = OBJECT_ATTRIBUTES {
        Length: size_of::<OBJECT_ATTRIBUTES>() as u32,
        RootDirectory: folder.as_raw_handle(),
        ObjectName: &mut object_name,
        ..Default::default()
    };
    let mut handle = std::ptr::null_mut();
    let mut status = IO_STATUS_BLOCK::default();
    // The root handle keeps this operation scoped even if the folder is renamed.
    // Opening the reparse point itself lets us reject it before exposing a file.
    let result = unsafe {
        NtCreateFile(
            &mut handle,
            FILE_GENERIC_READ,
            &attributes,
            &mut status,
            null(),
            FILE_ATTRIBUTE_NORMAL,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            FILE_OPEN,
            FILE_NON_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT,
            null(),
            0,
        )
    };
    if result < 0 {
        let code = unsafe { RtlNtStatusToDosError(result) };
        return Err(io::Error::from_raw_os_error(code as i32));
    }
    let file = unsafe { File::from_raw_handle(handle) };
    let mut info = BY_HANDLE_FILE_INFORMATION::default();
    if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } == 0 {
        return Err(io::Error::last_os_error());
    }
    let id = (u64::from(info.nFileIndexHigh) << 32) | u64::from(info.nFileIndexLow);
    if info.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY) != 0
        || (expected_id != 0 && id != expected_id)
    {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let size = (u64::from(info.nFileSizeHigh) << 32) | u64::from(info.nFileSizeLow);
    Ok(Entry::folder_file(PathBuf::from(leaf), file, size))
}

fn check_cancelled(stop: &AtomicBool) -> io::Result<()> {
    if stop.load(Ordering::Relaxed) {
        return Err(io::ErrorKind::Interrupted.into());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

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
        struct Scratch(PathBuf);
        impl Drop for Scratch {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        let root = Scratch(std::env::temp_dir().join(format!(
            "roc-folder-test-{}-{}",
            std::process::id(),
            files::next_token()
        )));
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

        let (items, flags) = folder.list(1, &AtomicBool::new(false)).unwrap();
        assert_eq!(items.len(), 1);
        assert_eq!(flags, 1);
        std::fs::rename(moved.join("a.txt"), moved.join("renamed.txt")).unwrap();
        std::fs::write(moved.join("a.txt"), "also a replacement").unwrap();
        assert_eq!(items[0].read_range(0, 6).unwrap(), b"chosen");
        assert!(folder.list(16, &AtomicBool::new(true)).is_err());
    }
}
