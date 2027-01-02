//! Native host for the Roc signals engine. The wire model is portable, while
//! the allocator ABI and HWNDs are confined to the Windows host.

// The Windows test harness replaces the Roc-linked entry point, and portable
// test builds omit the Win32 shell that drives shared modules. Production
// builds still lint the native runtime with `dead_code` enabled.
#![cfg_attr(test, allow(dead_code))]

#[cfg(windows)]
mod abi;
#[cfg(all(test, windows))]
mod abi_test_app;
#[cfg(windows)]
mod asset_catalog;
#[cfg(any(test, windows))]
mod backdrop;
#[cfg(windows)]
mod buffer_bridge;
#[cfg(any(test, windows))]
mod capture;
#[cfg(any(test, windows))]
mod civil;
#[cfg(any(test, windows))]
mod clipboard;
#[cfg(windows)]
mod context;
#[cfg(any(test, windows))]
mod controls;
#[cfg(windows)]
mod display_preferences;
#[cfg(windows)]
mod drop_target;
#[cfg(windows)]
mod effects;
#[cfg(windows)]
mod grants;
#[cfg(any(test, windows))]
mod media_query;
#[cfg(windows)]
mod modal;
#[cfg(windows)]
mod native;
#[cfg(windows)]
mod net;
#[cfg(windows)]
mod notifications;
#[cfg(any(test, windows))]
#[cfg_attr(not(windows), allow(dead_code))]
mod observe;
#[cfg(test)]
mod oracle;
#[cfg(windows)]
mod print;
#[cfg(windows)]
mod print_winrt;
#[cfg(any(test, windows))]
mod raster;
#[cfg(windows)]
mod raster_bridge;
#[cfg(any(test, windows))]
mod regional;
#[cfg(windows)]
#[allow(clippy::all)]
// Roc 0.1.0's glue generator predates Rust 2024 `unsafe` blocks inside `unsafe fn`.
#[allow(unsafe_op_in_unsafe_fn)]
mod roc_platform_abi;
#[cfg(windows)]
mod rooted;
#[cfg(windows)]
pub(crate) mod scene;
#[cfg(any(test, windows))]
mod shader;
#[cfg(windows)]
mod single_instance;
#[cfg(any(test, windows))]
mod spec;
#[cfg(any(test, windows))]
mod style;
#[cfg(any(test, windows))]
mod surface_input;
#[cfg(any(test, windows))]
mod surfaces;
#[cfg(any(test, windows))]
mod taskbar;
#[cfg(all(test, windows))]
mod test_host;
#[cfg(windows)]
mod theme;
#[cfg(windows)]
mod tray;
#[cfg(windows)]
mod typeface;
#[cfg(windows)]
mod video;
#[cfg(windows)]
mod view;
#[cfg(windows)]
mod win32;
#[cfg(windows)]
mod window;
#[cfg(any(test, windows))]
mod window_chrome;
#[cfg(windows)]
mod window_icons;
#[cfg(any(test, windows))]
pub(crate) mod wire;
#[cfg(test)]
mod wire_builder;
#[cfg(any(test, windows))]
#[cfg_attr(not(windows), allow(dead_code))]
mod work;

#[cfg(any(test, windows))]
pub(crate) type Result<T> = std::result::Result<T, String>;

/// Scale a device-independent pixel value to physical pixels at `dpi`.
#[cfg(any(test, windows))]
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn scale(dpi: u32, value: i32) -> i32 {
    ((i64::from(value) * i64::from(dpi) + 48) / 96) as i32
}

#[cfg(windows)]
thread_local! {
    static SPEC_ACTIVE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Whether the host is currently running under a deterministic spec runner.
#[cfg(windows)]
pub(crate) fn spec_active() -> bool {
    SPEC_ACTIVE.with(std::cell::Cell::get)
}

/// Record whether the host is running under a spec runner.
#[cfg(windows)]
pub(crate) fn set_spec_active(active: bool) {
    SPEC_ACTIVE.with(|cell| cell.set(active));
}

#[cfg(windows)]
pub(crate) enum Event {
    Turn {
        node: u32,
        handler: u32,
        payload: Vec<u8>,
    },
    Files {
        node: u32,
        handler: u32,
        record: Vec<u8>,
        handles: effects::FileHandles,
    },
    Answer {
        id: u64,
        record: Vec<u8>,
        handles: effects::FileHandles,
    },
}
