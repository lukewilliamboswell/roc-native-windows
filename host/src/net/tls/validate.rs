//! Certificate chain validation, run by the host and not by SChannel.
//!
//! [`validate`] takes a [`ValidationRequest`] by reference and may run on
//! any thread: the request owns a reference to the peer's certificate (and
//! through it the intermediates the peer sent) and to the app's extra
//! roots. The handshake waits for the verdict; it does not hold the thread
//! that runs this.
//!
//! If the app supplied extra roots, the chain is first built against an
//! exclusive engine whose only roots are those (`hExclusiveRoot`), with
//! `CERT_CHAIN_CACHE_ONLY_URL_RETRIEVAL` so untrusted peer AIA URLs cannot
//! trigger outbound fetches and local private-CA chains never trigger
//! unnecessary system-store network fetches. If that fails only for want of a
//! trusted root (`CERT_E_UNTRUSTEDROOT`, `CERT_E_CHAINING`), or if no extra
//! roots were supplied, the chain is built against the Windows store (the
//! current user's chain engine, which includes the machine's roots and an
//! organisation's own authorities). Each build is checked with the SSL policy,
//! so the name, validity, key usage and signature checks run whichever root
//! the chain reaches. Extra roots therefore add trust and remove no check.
//! They must be self-signed roots; an intermediate given as a root is not
//! a trust anchor.
//!
//! Revocation. Checked from the local cache only
//! (`CERT_CHAIN_REVOCATION_CHECK_CACHE_ONLY`, end certificate and
//! intermediates, not the root), and soft-failing: a certificate the cache
//! says is revoked fails (`HandshakeFailed(0x80092010)`, `CRYPT_E_REVOKED`),
//! and one whose status is not cached passes
//! (`CERT_CHAIN_POLICY_IGNORE_ALL_REV_UNKNOWN_FLAGS`). Validation never
//! fetches a CRL or asks an OCSP responder. Fetching would contact hosts
//! the app was not granted, named by the certificate, for seconds, and
//! most clients soft-fail anyway; an app that needs hard revocation is out
//! of scope.
//!
//! The network. Two fetches remain, both by Windows' chain engine, both
//! bounded by [`URL_RETRIEVAL_TIMEOUT_MS`] each:
//! - a missing intermediate, from the `caIssuers` URL in the peer's
//!   certificate (Authority Information Access): a host the peer's CA
//!   chose, usually the CA's own web server;
//! - a root not yet on this machine, from Windows' automatic root update
//!   (`ctldl.windowsupdate.com`), because Windows installs most roots
//!   lazily, on first use. Turning that off would make public servers fail
//!   on a fresh machine.
//!
//! The exclusive engine for extra roots does neither: its roots are fixed.

use std::ptr;
use std::sync::Arc;

use host_net::pem::{self, PemError};
use host_net::tls::{TlsFailure, classify, status};
use windows_sys::Win32::Foundation::GetLastError;
use windows_sys::Win32::Security::Cryptography::{
    AUTHTYPE_SERVER, CERT_CHAIN_CACHE_ONLY_URL_RETRIEVAL, CERT_CHAIN_CONTEXT,
    CERT_CHAIN_ENGINE_CONFIG, CERT_CHAIN_PARA, CERT_CHAIN_POLICY_IGNORE_ALL_REV_UNKNOWN_FLAGS,
    CERT_CHAIN_POLICY_PARA, CERT_CHAIN_POLICY_SSL, CERT_CHAIN_POLICY_STATUS,
    CERT_CHAIN_REVOCATION_CHECK_CACHE_ONLY, CERT_CHAIN_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT,
    CERT_CONTEXT, CERT_STORE_ADD_ALWAYS, CERT_STORE_CREATE_NEW_FLAG, CERT_STORE_PROV_MEMORY,
    CertAddEncodedCertificateToStore, CertCloseStore, CertCreateCertificateChainEngine,
    CertFreeCertificateChain, CertFreeCertificateChainEngine, CertFreeCertificateContext,
    CertGetCertificateChain, CertOpenStore, CertVerifyCertificateChainPolicy, HCERTCHAINENGINE,
    HCERTSTORE, HTTPSPolicyCallbackData, USAGE_MATCH_TYPE_AND, X509_ASN_ENCODING,
    szOID_PKIX_KP_SERVER_AUTH,
};

/// The longest one URL fetch during chain building may take.
const URL_RETRIEVAL_TIMEOUT_MS: u32 = 5_000;

const CHAIN_FLAGS: u32 =
    CERT_CHAIN_REVOCATION_CHECK_CHAIN_EXCLUDE_ROOT | CERT_CHAIN_REVOCATION_CHECK_CACHE_ONLY;

fn last_error() -> u32 {
    // CryptoAPI reports HRESULTs through the thread's last error.
    unsafe { GetLastError() }
}

/// A counted reference to a certificate context.
pub(crate) struct Certificate(*const CERT_CONTEXT);

// A certificate context is reference counted and immutable once made;
// CryptoAPI allows it to be used and freed from any thread.
unsafe impl Send for Certificate {}
unsafe impl Sync for Certificate {}

impl Certificate {
    /// Takes ownership of one reference. `None` if `context` is null.
    ///
    /// # Safety
    ///
    /// `context` is null or a certificate context whose reference the
    /// caller owns and gives up.
    pub(crate) unsafe fn from_owned(context: *const CERT_CONTEXT) -> Option<Certificate> {
        (!context.is_null()).then_some(Certificate(context))
    }

    pub(crate) fn as_ptr(&self) -> *const CERT_CONTEXT {
        self.0
    }
}

impl Drop for Certificate {
    fn drop(&mut self) {
        unsafe { CertFreeCertificateContext(self.0) };
    }
}

/// Why extra roots were refused.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RootsError {
    Pem(PemError),
    /// The `index`th certificate (from 0) is not a certificate Windows can
    /// read.
    Certificate {
        index: usize,
        status: u32,
    },
    /// The in-memory store or chain engine could not be made.
    Unavailable(u32),
}

/// An app's extra trusted roots: an in-memory store, never a Windows
/// certificate store, and a chain engine whose only roots are its own.
pub(crate) struct TrustAnchors {
    store: HCERTSTORE,
    engine: HCERTCHAINENGINE,
    #[cfg(test)]
    count: usize,
}

// The store is not changed after construction, and CryptoAPI's stores and
// chain engines are safe to use from several threads at once.
unsafe impl Send for TrustAnchors {}
unsafe impl Sync for TrustAnchors {}

impl TrustAnchors {
    /// Reads PEM `CERTIFICATE` blocks, such as a CA file built into the
    /// app.
    pub(crate) fn from_pem(pem_bytes: &[u8]) -> Result<Arc<TrustAnchors>, RootsError> {
        let ders = pem::certificates(pem_bytes).map_err(RootsError::Pem)?;
        let store = unsafe {
            CertOpenStore(
                CERT_STORE_PROV_MEMORY,
                0,
                0,
                CERT_STORE_CREATE_NEW_FLAG,
                ptr::null(),
            )
        };
        if store.is_null() {
            return Err(RootsError::Unavailable(last_error()));
        }
        let mut anchors = TrustAnchors {
            store,
            engine: ptr::null_mut(),
            #[cfg(test)]
            count: 0,
        };
        for (index, der) in ders.iter().enumerate() {
            let added = unsafe {
                CertAddEncodedCertificateToStore(
                    store,
                    X509_ASN_ENCODING,
                    der.as_ptr(),
                    der.len() as u32,
                    CERT_STORE_ADD_ALWAYS,
                    ptr::null_mut(),
                )
            };
            if added == 0 {
                return Err(RootsError::Certificate {
                    index,
                    status: last_error(),
                });
            }
            #[cfg(test)]
            {
                anchors.count += 1;
            }
        }
        let mut config: CERT_CHAIN_ENGINE_CONFIG = unsafe { std::mem::zeroed() };
        config.cbSize = size_of::<CERT_CHAIN_ENGINE_CONFIG>() as u32;
        config.hExclusiveRoot = store;
        // Exclusive extra-root engines never fetch AIA intermediates or CTLs
        // from the network; their trust anchors are fixed.
        config.dwFlags = CERT_CHAIN_CACHE_ONLY_URL_RETRIEVAL;
        config.dwUrlRetrievalTimeout = URL_RETRIEVAL_TIMEOUT_MS;
        if unsafe { CertCreateCertificateChainEngine(&config, &mut anchors.engine) } == 0 {
            return Err(RootsError::Unavailable(last_error()));
        }
        Ok(Arc::new(anchors))
    }

    #[cfg(test)]
    pub(crate) fn len(&self) -> usize {
        self.count
    }
}

impl Drop for TrustAnchors {
    fn drop(&mut self) {
        unsafe {
            if !self.engine.is_null() {
                CertFreeCertificateChainEngine(self.engine);
            }
            CertCloseStore(self.store, 0);
        }
    }
}

/// What a handshake hands to validation. It can move to another thread.
pub(crate) struct ValidationRequest {
    pub(crate) certificate: Certificate,
    /// The name the app connected to, NUL-terminated UTF-16.
    pub(crate) server_name: Vec<u16>,
    pub(crate) roots: Option<Arc<TrustAnchors>>,
}

/// Validates the peer's chain for the name the app connected to. `Ok` if
/// it reaches a trusted root and passes the SSL policy.
pub(crate) fn validate(request: &ValidationRequest) -> Result<(), TlsFailure> {
    if let Some(roots) = &request.roots {
        // Check the app's extra roots first, strictly offline (cache-only), so
        // private-CA chains never trigger outbound system-store AIA/CTL fetches.
        match verify(
            roots.engine,
            CHAIN_FLAGS | CERT_CHAIN_CACHE_ONLY_URL_RETRIEVAL,
            request,
        ) {
            Err(status::CERT_E_UNTRUSTEDROOT | status::CERT_E_CHAINING) => {}
            verdict => return verdict.map_err(classify),
        }
    }
    // HCCE_CURRENT_USER: the Windows store as this user sees it.
    verify(ptr::null_mut(), CHAIN_FLAGS, request).map_err(classify)
}

struct Chain(*const CERT_CHAIN_CONTEXT);

impl Drop for Chain {
    fn drop(&mut self) {
        unsafe { CertFreeCertificateChain(self.0) };
    }
}

fn verify(engine: HCERTCHAINENGINE, flags: u32, request: &ValidationRequest) -> Result<(), u32> {
    let certificate = request.certificate.as_ptr();
    let mut usage = [szOID_PKIX_KP_SERVER_AUTH as *mut u8];
    let mut para: CERT_CHAIN_PARA = unsafe { std::mem::zeroed() };
    para.cbSize = size_of::<CERT_CHAIN_PARA>() as u32;
    para.RequestedUsage.dwType = USAGE_MATCH_TYPE_AND;
    para.RequestedUsage.Usage.cUsageIdentifier = usage.len() as u32;
    para.RequestedUsage.Usage.rgpszUsageIdentifier = usage.as_mut_ptr();
    para.dwUrlRetrievalTimeout = URL_RETRIEVAL_TIMEOUT_MS;
    let mut chain = ptr::null_mut();
    let built = unsafe {
        CertGetCertificateChain(
            engine,
            certificate,
            ptr::null(),
            // The intermediates the peer sent, which SChannel put in the
            // certificate's own store.
            (*certificate).hCertStore,
            &para,
            flags,
            ptr::null(),
            &mut chain,
        )
    };
    if built == 0 {
        return Err(last_error());
    }
    let chain = Chain(chain);

    let mut name = request.server_name.clone();
    let mut https: HTTPSPolicyCallbackData = unsafe { std::mem::zeroed() };
    https.Anonymous.cbSize = size_of::<HTTPSPolicyCallbackData>() as u32;
    https.dwAuthType = AUTHTYPE_SERVER;
    https.pwszServerName = name.as_mut_ptr();
    let policy = CERT_CHAIN_POLICY_PARA {
        cbSize: size_of::<CERT_CHAIN_POLICY_PARA>() as u32,
        dwFlags: CERT_CHAIN_POLICY_IGNORE_ALL_REV_UNKNOWN_FLAGS,
        pvExtraPolicyPara: (&raw mut https).cast(),
    };
    let mut outcome: CERT_CHAIN_POLICY_STATUS = unsafe { std::mem::zeroed() };
    outcome.cbSize = size_of::<CERT_CHAIN_POLICY_STATUS>() as u32;
    let checked = unsafe {
        CertVerifyCertificateChainPolicy(CERT_CHAIN_POLICY_SSL, chain.0, &policy, &mut outcome)
    };
    if checked == 0 {
        return Err(last_error());
    }
    match outcome.dwError {
        0 => Ok(()),
        error => Err(error),
    }
}
