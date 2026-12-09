//! Shared COM/WinRT apartment guards.

use windows::Win32::System::Com::{
    COINIT_APARTMENTTHREADED, COINIT_MULTITHREADED, CoInitializeEx, CoUninitialize,
};
use windows::Win32::System::Ole::{OleInitialize, OleUninitialize};
use windows::Win32::System::WinRT::{RO_INIT_SINGLETHREADED, RoInitialize, RoUninitialize};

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
