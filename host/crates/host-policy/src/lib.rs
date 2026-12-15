//! Grants and caller context for the Windows host.
//!
//! This crate canonicalises and matches HTTP origins and TCP endpoints,
//! holds the sealed, write-once grant table, and states which caller
//! contexts may call which effects. It is a pure core: it has no Win32, starts
//! no thread, reads no clock and owns no global. Reading registrations from
//! Roc is its shell, in the host crate.

pub mod context;
pub mod devices;
pub mod grants;
pub mod http;
pub mod notifications;
pub mod single_instance;
pub mod tcp;
