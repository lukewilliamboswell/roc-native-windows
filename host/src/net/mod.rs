//! The Win32 shells of TCP and TLS. Their pure core is the `host-net`
//! crate; this module holds what needs Windows.
//!
//! Linking (D11). This module is reached only from the `Tcp` feature's
//! registration (`roc_windows_register_tcp`), so an app that does not
//! register `Tcp` links none of it and imports neither `secur32` nor
//! `crypt32` (`check_linked_features!` in `scripts/build.roc` asserts it).
//! Keep it that way: no always-registered feature or `Effects.job` field
//! may call into it.

pub(crate) mod tls;
