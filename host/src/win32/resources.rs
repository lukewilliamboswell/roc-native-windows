//! Embedded PE resource IDs and readers for the host executable.

use crate::Result;
use std::ptr::null;
use windows_sys::Win32::Foundation::{
    ERROR_RESOURCE_DATA_NOT_FOUND, ERROR_RESOURCE_NAME_NOT_FOUND, ERROR_RESOURCE_TYPE_NOT_FOUND,
    GetLastError,
};
use windows_sys::Win32::System::LibraryLoader::{
    FindResourceW, GetModuleHandleW, LoadResource, LockResource, SizeofResource,
};

pub(crate) const APP_ICON: u16 = 1;
pub(crate) const APP_NAME: u16 = 501;
pub(crate) const ASSET_CATALOG: u16 = 502;
pub(crate) const HTTP_POLICY: u16 = 503;
pub(crate) const EXECUTION_MODE: u16 = 504;

#[derive(Clone, Copy, Eq, PartialEq)]
pub(crate) enum ExecutionMode {
    Shipping,
    Scenario,
    Development,
}

pub(crate) fn execution_mode() -> Result<ExecutionMode> {
    const DEVELOPMENT: &[u8] = b"roc-windows-development-1";
    match embedded_app_data(EXECUTION_MODE, DEVELOPMENT.len())? {
        None => Ok(ExecutionMode::Shipping),
        Some(b"roc-windows-scenario-1") => Ok(ExecutionMode::Scenario),
        Some(DEVELOPMENT) => Ok(ExecutionMode::Development),
        Some(_) => Err("invalid embedded execution marker".into()),
    }
}

pub(crate) fn allow_corpus_recording() -> bool {
    if cfg!(test) {
        return true;
    }
    execution_mode() != Ok(ExecutionMode::Shipping)
}

/// Read an embedded `RT_RCDATA` resource from the current executable.
/// These descriptors live in the main executable image for the process lifetime.
pub(crate) fn embedded_app_data(id: u16, limit: usize) -> Result<Option<&'static [u8]>> {
    const RT_RCDATA: *const u16 = std::ptr::without_provenance(10);
    // SAFETY: Only the main executable is used, and its resource mapping remains loaded.
    unsafe {
        let instance = GetModuleHandleW(null());
        let resource = FindResourceW(
            instance,
            std::ptr::without_provenance(usize::from(id)),
            RT_RCDATA,
        );
        if resource.is_null() {
            return match GetLastError() {
                ERROR_RESOURCE_DATA_NOT_FOUND
                | ERROR_RESOURCE_NAME_NOT_FOUND
                | ERROR_RESOURCE_TYPE_NOT_FOUND => Ok(None),
                _ => Err(format!(
                    "locate embedded app metadata: {}",
                    std::io::Error::last_os_error()
                )),
            };
        }
        let len = SizeofResource(instance, resource) as usize;
        if len == 0 || len > limit {
            return Err("embedded app metadata has an invalid length".into());
        }
        let loaded = LoadResource(instance, resource);
        if loaded.is_null() {
            return Err(format!(
                "load embedded app metadata: {}",
                std::io::Error::last_os_error()
            ));
        }
        let data = LockResource(loaded);
        if data.is_null() {
            return Err("could not read embedded app metadata".into());
        }
        Ok(Some(std::slice::from_raw_parts(data.cast::<u8>(), len)))
    }
}
