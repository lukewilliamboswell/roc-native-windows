//! Pure cores for opt-in Windows desktop integration features.
//!
//! This crate holds every non-Win32 state machine, validator, XML/wire codec,
//! and geometry calculation used by the Windows desktop integrations:
//!
//! - [`tray_replay`]: System tray icon lifecycle, Explorer `TaskbarCreated`
//!   replay planning, deterministic UUIDv5 GUID derivation, UTF-16 tooltip
//!   clamping, and KB135788 menu dismiss state transitions.
//! - [`toast_xml`]: Strict Windows 11 toast notification XML builder,
//!   XML 1.0 escaping and control-character validation, WinRT field bounds,
//!   and RFC 3986 percent-encoded activation argument round-tripping.
//! - [`print_layout`]: Page range parsing, paper/margin unit geometry,
//!   quality-capped DPI scaling, centering, and overflow-safe horizontal
//!   band slicing for `vello_cpu` printer-DC rasterization.
//! - [`launch`]: Startup and second-instance command-line classification
//!   (allowlisted custom URL schemes vs. Explorer launch files), scheme
//!   validation, deterministic single-instance IPC naming, and versioned
//!   `WM_COPYDATA` payload framing.
//! - [`placement`]: Debounced window placement tracker, drag/resize
//!   suppression, close flushing, workspace-to-virtual-screen coordinate
//!   conversion, wire codec, and `MONITOR_DEFAULTTONEAREST` startup clamping.
//!
//! It is a pure core: it has zero `windows` / `windows-sys` dependencies,
//! forbids `unsafe` code, starts no threads, reads no clocks, and owns no
//! global state.

#![forbid(unsafe_code)]

mod hash;
pub mod launch;
pub mod placement;
pub mod print_layout;
pub mod toast_xml;
pub mod tray_replay;
