//! CNG cryptographic primitives shared across effects, regional seeding, and rasters.

use std::ptr::{null, null_mut};
use std::sync::OnceLock;
use windows_sys::Win32::Security::Cryptography::{
    BCRYPT_ALG_HANDLE, BCRYPT_SHA256_ALGORITHM, BCRYPT_USE_SYSTEM_PREFERRED_RNG, BCryptGenRandom,
    BCryptHash, BCryptOpenAlgorithmProvider,
};

struct AlgHandle(BCRYPT_ALG_HANDLE);

// SAFETY: A CNG hash algorithm provider handle opened without stateful flags
// is safe to share across threads for concurrent `BCryptHash` calls.
unsafe impl Send for AlgHandle {}
unsafe impl Sync for AlgHandle {}

fn sha256_provider() -> Option<BCRYPT_ALG_HANDLE> {
    static PROVIDER: OnceLock<Option<AlgHandle>> = OnceLock::new();
    PROVIDER
        .get_or_init(|| {
            let mut handle: BCRYPT_ALG_HANDLE = null_mut();
            // SAFETY: Process-lifetime provider handle opened once for SHA-256 hashing.
            let status = unsafe {
                BCryptOpenAlgorithmProvider(&mut handle, BCRYPT_SHA256_ALGORITHM, null(), 0)
            };
            (status >= 0 && !handle.is_null()).then_some(AlgHandle(handle))
        })
        .as_ref()
        .map(|provider| provider.0)
}

/// Fill `bytes` from the Windows system-preferred CSPRNG.
pub(crate) fn random(bytes: &mut [u8]) -> bool {
    if bytes.is_empty() {
        return true;
    }
    // SAFETY: The system-preferred generator accepts a null algorithm
    // handle and fills the supplied writable buffer.
    unsafe {
        BCryptGenRandom(
            null_mut(),
            bytes.as_mut_ptr(),
            bytes.len() as u32,
            BCRYPT_USE_SYSTEM_PREFERRED_RNG,
        ) == 0
    }
}

/// Compute a SHA-256 digest using a cached CNG algorithm provider.
pub(crate) fn sha256(data: &[u8]) -> Option<[u8; 32]> {
    let provider = sha256_provider()?;
    let mut digest = [0u8; 32];
    // SAFETY: `provider` is a live process-lifetime SHA-256 handle and both slices are valid.
    let status = unsafe {
        BCryptHash(
            provider,
            null(),
            0,
            data.as_ptr(),
            data.len() as u32,
            digest.as_mut_ptr(),
            digest.len() as u32,
        )
    };
    (status >= 0).then_some(digest)
}
