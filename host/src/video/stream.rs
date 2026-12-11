//! A seekable, read-only byte stream backed by the original file capability.
//! Media Foundation receives neither a path it could reopen nor a URL.

use crate::effects::FileSlice;
use std::ffi::c_void;
use std::sync::{Arc, Mutex};
use windows::Win32::Foundation::{
    E_ACCESSDENIED, E_FAIL, E_INVALIDARG, E_NOTIMPL, E_POINTER, S_FALSE, S_OK,
};
use windows::Win32::System::Com::{
    ISequentialStream_Impl, IStream, IStream_Impl, LOCKTYPE, STATFLAG, STATSTG, STGC, STGTY_STREAM,
    STREAM_SEEK, STREAM_SEEK_CUR, STREAM_SEEK_END, STREAM_SEEK_SET,
};
use windows_core::{HRESULT, Ref, Result, implement};

#[implement(IStream)]
struct Reader {
    source: Arc<FileSlice>,
    cursor: Mutex<u64>,
}

pub(super) fn open(input: FileSlice) -> IStream {
    Reader {
        source: Arc::new(input),
        cursor: Mutex::new(0),
    }
    .into()
}

impl ISequentialStream_Impl for Reader_Impl {
    fn Read(&self, out: *mut c_void, count: u32, read: *mut u32) -> HRESULT {
        if out.is_null() && count != 0 {
            return E_POINTER;
        }
        let Ok(mut at) = self.cursor.lock() else {
            return E_FAIL;
        };
        let Ok(bytes) = self.source.read_block(*at, count) else {
            return E_FAIL;
        };
        // SAFETY: IStream::Read supplies a writable buffer of count bytes and
        // an optional count pointer. read_block never returns more than count.
        unsafe {
            if !bytes.is_empty() {
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), out.cast(), bytes.len());
            }
            if !read.is_null() {
                read.write(bytes.len() as u32);
            }
        }
        *at += bytes.len() as u64;
        if bytes.len() == count as usize {
            S_OK
        } else {
            S_FALSE
        }
    }

    fn Write(&self, _: *const c_void, _: u32, _: *mut u32) -> HRESULT {
        E_ACCESSDENIED
    }
}

impl IStream_Impl for Reader_Impl {
    fn Seek(&self, delta: i64, origin: STREAM_SEEK, position: *mut u64) -> Result<()> {
        let mut at = self.cursor.lock().map_err(|_| E_FAIL)?;
        let base = match origin {
            STREAM_SEEK_SET => 0,
            STREAM_SEEK_CUR => *at,
            STREAM_SEEK_END => self.source.len(),
            _ => return Err(E_INVALIDARG.into()),
        };
        *at = base.checked_add_signed(delta).ok_or(E_INVALIDARG)?;
        if !position.is_null() {
            // SAFETY: The caller supplied a writable output position.
            unsafe { position.write(*at) };
        }
        Ok(())
    }

    fn Stat(&self, out: *mut STATSTG, _: &STATFLAG) -> Result<()> {
        if out.is_null() {
            return Err(E_POINTER.into());
        }
        // SAFETY: Stat transfers the initialized structure to its caller.
        unsafe {
            out.write(STATSTG {
                r#type: STGTY_STREAM.0 as u32,
                cbSize: self.source.len(),
                ..Default::default()
            });
        }
        Ok(())
    }

    fn Clone(&self) -> Result<IStream> {
        let position = *self.cursor.lock().map_err(|_| E_FAIL)?;
        Ok(Reader {
            source: self.source.clone(),
            cursor: Mutex::new(position),
        }
        .into())
    }

    fn SetSize(&self, _: u64) -> Result<()> {
        Err(E_ACCESSDENIED.into())
    }
    fn CopyTo(&self, _: Ref<IStream>, _: u64, _: *mut u64, _: *mut u64) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn Commit(&self, _: &STGC) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn Revert(&self) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn LockRegion(&self, _: u64, _: u64, _: &LOCKTYPE) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn UnlockRegion(&self, _: u64, _: u64, _: u32) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
}
