//! The Win32 shell of `host_policy::http`: it reads the embedded HTTP
//! policy resource and hands the bytes to the pure core.

pub(super) use host_policy::http::{Policy, Target};

use crate::win32::resources::{HTTP_POLICY, embedded_app_data};

pub(super) fn load() -> crate::Result<Policy> {
    match embedded_app_data(HTTP_POLICY, 64 * 1024)? {
        Some(bytes) => Policy::parse(bytes).map_err(|error| error.to_string()),
        None => Ok(Policy::default()),
    }
}
