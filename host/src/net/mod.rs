//! The Win32 shells of TCP and TLS. Their pure core is the `host-net`
//! crate; this module holds what needs Windows.
//!
//! Linking (D11). Nothing exported from the host refers to this module
//! yet: it will be reached only from the `Tcp` feature's registration
//! (`roc_windows_register_tcp`, workstream N). Until then the linker drops
//! all of it from an optimised app, so an app imports neither `secur32`
//! nor `crypt32` (`check_linked_features!` in `scripts/build.roc` asserts
//! it). Keep it that way: no exported function, `Effects.job` field or
//! always-registered feature may call into it.

// Unreached until the Tcp registration lands; see above.
#![cfg_attr(not(test), allow(dead_code, unused_imports))]

pub(crate) mod tls;
