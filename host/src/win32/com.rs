//! Shared COM/WinRT apartment guards and SAFEARRAY helpers.

use std::ffi::c_void;
use std::ptr::null_mut;
use windows::Win32::Foundation::E_OUTOFMEMORY;
use windows::Win32::System::Com::{
    COINIT_APARTMENTTHREADED, COINIT_MULTITHREADED, CoInitializeEx, CoUninitialize, SAFEARRAY,
};
use windows::Win32::System::Ole::{
    OleInitialize, OleUninitialize, SafeArrayCreateVector, SafeArrayDestroy, SafeArrayPutElement,
};
use windows::Win32::System::Variant::{VARENUM, VT_UNKNOWN};
use windows::Win32::System::WinRT::{RO_INIT_SINGLETHREADED, RoInitialize, RoUninitialize};
use windows::core::{Error, IUnknown, Interface};

#[derive(Clone, Copy)]
enum Mode {
    Com,
    Ole,
    WinRt,
}

/// RAII guard for a COM (STA or MTA), OLE, or WinRT (STA) apartment on the current thread.
pub(crate) struct Apartment(Mode);

impl Apartment {
    pub(crate) fn sta() -> windows::core::Result<Self> {
        // SAFETY: Balanced by `CoUninitialize` in `Drop` on the same thread.
        unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok()? };
        Ok(Self(Mode::Com))
    }

    pub(crate) fn ole() -> windows::core::Result<Self> {
        // SAFETY: Balanced by `OleUninitialize` in `Drop` on the same thread.
        unsafe { OleInitialize(None)? };
        Ok(Self(Mode::Ole))
    }

    pub(crate) fn mta() -> windows::core::Result<Self> {
        // SAFETY: Balanced by `CoUninitialize` in `Drop` on the same thread.
        unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok()? };
        Ok(Self(Mode::Com))
    }

    pub(crate) fn winrt_sta() -> Option<Self> {
        // SAFETY: Balanced by `RoUninitialize` in `Drop` on the same thread.
        unsafe { RoInitialize(RO_INIT_SINGLETHREADED) }
            .ok()
            .map(|()| Self(Mode::WinRt))
    }
}

impl Drop for Apartment {
    fn drop(&mut self) {
        // SAFETY: Balances the successful initialization above on this thread.
        unsafe {
            match self.0 {
                Mode::Com => CoUninitialize(),
                Mode::Ole => OleUninitialize(),
                Mode::WinRt => RoUninitialize(),
            }
        }
    }
}

/// Build a 1D `SAFEARRAY` of `VT_UNKNOWN` interfaces, or null when empty.
pub(crate) fn safe_array_unknown(
    values: impl IntoIterator<Item = IUnknown>,
) -> windows::core::Result<*mut SAFEARRAY> {
    let values = values.into_iter().collect::<Vec<_>>();
    safe_array(VT_UNKNOWN, values.len(), |at| {
        values[at].as_raw().cast_const()
    })
}

/// Build a 1D `SAFEARRAY` of `ty`, or null when `len == 0`.
pub(crate) fn safe_array(
    ty: VARENUM,
    len: usize,
    value: impl Fn(usize) -> *const c_void,
) -> windows::core::Result<*mut SAFEARRAY> {
    if len == 0 {
        return Ok(null_mut());
    }
    // SAFETY: Each element pointer matches the SAFEARRAY's type for the synchronous call.
    unsafe {
        let array = SafeArrayCreateVector(ty, 0, len as u32);
        if array.is_null() {
            return Err(Error::from_hresult(E_OUTOFMEMORY));
        }
        for index in 0..len {
            if let Err(error) = SafeArrayPutElement(array, &(index as i32), value(index)) {
                let _ = SafeArrayDestroy(array);
                return Err(error);
            }
        }
        Ok(array)
    }
}
