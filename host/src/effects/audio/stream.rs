//! The media reader sees only the granted file range. It cannot reinterpret
//! an app-supplied string as a network URL or reopen a replaced path.
use super::Input;
use std::ffi::c_void;
use std::sync::Mutex;
use windows::Win32::Foundation::{
    E_INVALIDARG, E_NOTIMPL, E_POINTER, S_FALSE, S_OK, STG_E_ACCESSDENIED, STG_E_READFAULT,
};
use windows::Win32::System::Com::*;
use windows::core::{HRESULT, Ref, Result, implement};

#[implement(IStream)]
pub(super) struct Stream {
    input: Input,
    position: Mutex<u64>,
}

impl Stream {
    pub(super) fn wrap(input: Input) -> IStream {
        Self {
            input,
            position: Mutex::new(0),
        }
        .into()
    }
}

impl ISequentialStream_Impl for Stream_Impl {
    fn Read(&self, pv: *mut c_void, cb: u32, read: *mut u32) -> HRESULT {
        // SAFETY: COM's Read supplies a cb-byte output buffer and an
        // optional writable count. Never read beyond the declared extent.
        unsafe {
            if !read.is_null() {
                *read = 0;
            }
            if cb == 0 {
                return S_OK;
            }
            if pv.is_null() {
                return E_POINTER;
            }
            let mut pos = self.position.lock().unwrap();
            let n = self.input.len.saturating_sub(*pos).min(cb as u64) as usize;
            if n == 0 {
                return S_FALSE;
            }
            let buf = std::slice::from_raw_parts_mut(pv.cast::<u8>(), n);
            if self
                .input
                .entry
                .read_range_into(self.input.start + *pos, buf)
                .is_err()
            {
                return STG_E_READFAULT;
            }
            *pos += n as u64;
            if !read.is_null() {
                *read = n as u32;
            }
            if n == cb as usize { S_OK } else { S_FALSE }
        }
    }
    fn Write(&self, _: *const c_void, _: u32, _: *mut u32) -> HRESULT {
        STG_E_ACCESSDENIED
    }
}

impl IStream_Impl for Stream_Impl {
    fn Seek(&self, delta: i64, origin: STREAM_SEEK, new: *mut u64) -> Result<()> {
        let mut pos = self.position.lock().unwrap();
        let base = match origin {
            STREAM_SEEK_SET => 0,
            STREAM_SEEK_CUR => *pos,
            STREAM_SEEK_END => self.input.len,
            _ => return Err(E_INVALIDARG.into()),
        };
        *pos = base.checked_add_signed(delta).ok_or(E_INVALIDARG)?;
        if !new.is_null() {
            unsafe {
                *new = *pos;
            }
        }
        Ok(())
    }
    fn Stat(&self, out: *mut STATSTG, _: &STATFLAG) -> Result<()> {
        if out.is_null() {
            return Err(E_POINTER.into());
        }
        unsafe {
            out.write(STATSTG {
                r#type: STGTY_STREAM.0 as u32,
                cbSize: self.input.len,
                ..Default::default()
            })
        }
        Ok(())
    }
    fn Clone(&self) -> Result<IStream> {
        Ok(Stream {
            input: self.input.clone(),
            position: Mutex::new(*self.position.lock().unwrap()),
        }
        .into())
    }
    fn SetSize(&self, _: u64) -> Result<()> {
        Err(STG_E_ACCESSDENIED.into())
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
