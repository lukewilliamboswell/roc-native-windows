//! Native Windows 11 Print Preview backend via WinRT `IPrintManagerInterop`,
//! `IPrintDocumentPageSource`, `IPrintPreviewPageCollection`,
//! `IPrintPreviewDxgiPackageTarget`, and Direct2D `ID2D1PrintControl`.
//!
//! All `combase.dll` (`RoGetActivationFactory`, `WindowsCreateString`,
//! `WindowsDeleteString`), `d3d11.dll` (`D3D11CreateDevice`), and `d2d1.dll`
//! (`D2D1CreateFactory`) entrypoints are loaded dynamically via
//! `LoadLibraryW` / `GetProcAddress`, and this module is reached exclusively
//! through `PrintVtable` installed by `roc_windows_register_print` (D11).
//!
//! When WinRT print activation is unavailable (for example Server Core, null
//! owner HWND, or environments without modern Print UI), this module returns
//! `WinRtPreviewOutcome::FallbackToDirectDialog` so `print.rs` degrades cleanly
//! to classic `PrintDlgExW`.

use std::ffi::c_void;
use std::mem::ManuallyDrop;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use host_desktop::print_layout::{
    DIP_PER_INCH, MIN_PRINTER_DPI, Orientation, PaperSizeDip, PrinterMetrics, dip_to_px_checked,
};
use windows::Foundation::{Rect, Size, TypedEventHandler};
use windows::Graphics::Printing::{
    IPrintDocumentSource, IPrintDocumentSource_Impl, IPrintTaskOptionsCore,
    IPrintTaskOptionsCoreProperties, PrintManager, PrintOrientation, PrintPageDescription,
    PrintTask, PrintTaskCompletedEventArgs, PrintTaskCompletion, PrintTaskRequestedEventArgs,
    PrintTaskSourceRequestedArgs, PrintTaskSourceRequestedHandler,
};
use windows::Win32::Foundation::{
    E_FAIL, E_INVALIDARG, HMODULE, HWND as WinRsHwnd, S_OK as WINRS_S_OK,
};
use windows::Win32::Graphics::Direct2D::Common::{
    D2D_RECT_F, D2D_SIZE_F, D2D_SIZE_U, D2D1_ALPHA_MODE_PREMULTIPLIED, D2D1_COLOR_F,
    D2D1_PIXEL_FORMAT,
};
use windows::Win32::Graphics::Direct2D::{
    D2D1_BITMAP_OPTIONS_CANNOT_DRAW, D2D1_BITMAP_OPTIONS_NONE, D2D1_BITMAP_OPTIONS_TARGET,
    D2D1_BITMAP_PROPERTIES1, D2D1_COLOR_SPACE_SRGB, D2D1_DEBUG_LEVEL_NONE,
    D2D1_DEVICE_CONTEXT_OPTIONS_NONE, D2D1_FACTORY_OPTIONS, D2D1_FACTORY_TYPE,
    D2D1_FACTORY_TYPE_MULTI_THREADED, D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC,
    D2D1_PRINT_CONTROL_PROPERTIES, D2D1_PRINT_FONT_SUBSET_MODE_DEFAULT, ID2D1Device,
    ID2D1DeviceContext, ID2D1Factory1, ID2D1Image,
};
use windows::Win32::Graphics::Direct3D::{
    D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP, D3D_FEATURE_LEVEL,
    D3D_FEATURE_LEVEL_11_0,
};
use windows::Win32::Graphics::Direct3D11::{
    D3D11_BIND_RENDER_TARGET, D3D11_BIND_SHADER_RESOURCE, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
    D3D11_CREATE_DEVICE_FLAG, D3D11_SDK_VERSION, D3D11_TEXTURE2D_DESC, D3D11_USAGE_DEFAULT,
    ID3D11Device, ID3D11Multithread, ID3D11Texture2D,
};
use windows::Win32::Graphics::Dxgi::Common::{DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC};
use windows::Win32::Graphics::Dxgi::{IDXGIDevice, IDXGISurface};
use windows::Win32::Graphics::Imaging::{CLSID_WICImagingFactory, IWICImagingFactory};
use windows::Win32::Graphics::Printing::{FinalPageCount, IPrintPreviewDxgiPackageTarget};
use windows::Win32::Storage::Xps::Printing::IPrintDocumentPackageTarget;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::WinRT::Printing::{
    IPrintDocumentPageSource, IPrintDocumentPageSource_Impl, IPrintManagerInterop,
    IPrintPreviewPageCollection, IPrintPreviewPageCollection_Impl,
};
use windows_core::{
    GUID, HRESULT, HSTRING, IInspectable, IUnknown, IUnknown_Vtbl, Interface, Ref, implement,
    interface,
};
use windows_sys::Win32::Foundation::{CloseHandle, HANDLE, HWND};
use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows_sys::Win32::System::Threading::{CreateEventW, SetEvent};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    DispatchMessageW, MSG, MsgWaitForMultipleObjects, PM_REMOVE, PeekMessageW, PostQuitMessage,
    QS_ALLINPUT, TranslateMessage, WM_QUIT,
};
use windows_sys::core::w;

use crate::print::{
    PreparedPrintJob, cancelled_answer, ok_answer, render_prepared_page_white_bgra,
    spool_failed_answer,
};

/// Sentinel page number passed by Windows Print Preview (`DocumentSource.h`).
pub(crate) const JOB_PAGE_APPLICATION_DEFINED: u32 = u32::MAX;

/// Minimum and maximum DPI used for interactive Print Preview DXGI textures.
const MIN_PREVIEW_DPI: f32 = 48.0;
const MAX_PREVIEW_DPI: f32 = 192.0;
const MAX_PREVIEW_TEXTURE_DIM: u32 = 2048;

/// Grace period after `ShowPrintUIForWindowAsync` resolves `true` before
/// assuming `PrintTaskRequested` will not fire and falling back to `PrintDlgExW`.
const SHOW_UI_TASK_GRACE: Duration = Duration::from_secs(3);

/// `AsyncStatus::Completed` from `Windows.Foundation.AsyncStatus`.
const ASYNC_STATUS_COMPLETED: i32 = 1;

/// Outcome of attempting to show the modern WinRT Print Preview dialog.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum WinRtPreviewOutcome {
    /// WinRT Print Preview ran to completion and produced the encoded service
    /// answer (`PrintSummary` or `PrintError`).
    Completed(Vec<u8>),
    /// WinRT Print Preview activation or UI presentation is unavailable in this
    /// environment; caller should fall back to classic `PrintDlgExW`.
    FallbackToDirectDialog,
}

// -----------------------------------------------------------------------------
// Dynamically loaded DLL entrypoints (zero static combase/d2d1/d3d11 imports)
// -----------------------------------------------------------------------------

type WindowsCreateStringFn = unsafe extern "system" fn(
    source_string: *const u16,
    length: u32,
    string: *mut *mut c_void,
) -> HRESULT;

type WindowsDeleteStringFn = unsafe extern "system" fn(string: *mut c_void) -> HRESULT;

type RoGetActivationFactoryFn = unsafe extern "system" fn(
    activatable_class_id: *mut c_void,
    iid: *const GUID,
    factory: *mut *mut c_void,
) -> HRESULT;

type D3D11CreateDeviceFn = unsafe extern "system" fn(
    p_adapter: *mut c_void,
    driver_type: D3D_DRIVER_TYPE,
    software: HMODULE,
    flags: D3D11_CREATE_DEVICE_FLAG,
    p_feature_levels: *const D3D_FEATURE_LEVEL,
    feature_levels: u32,
    sdk_version: u32,
    pp_device: *mut *mut c_void,
    p_feature_level: *mut D3D_FEATURE_LEVEL,
    pp_immediate_context: *mut *mut c_void,
) -> HRESULT;

type D2D1CreateFactoryFn = unsafe extern "system" fn(
    factory_type: D2D1_FACTORY_TYPE,
    riid: *const GUID,
    p_factory_options: *const D2D1_FACTORY_OPTIONS,
    pp_ifactory: *mut *mut c_void,
) -> HRESULT;

struct PrintWinRtDlls {
    windows_create_string: WindowsCreateStringFn,
    windows_delete_string: WindowsDeleteStringFn,
    ro_get_activation_factory: RoGetActivationFactoryFn,
    d3d11_create_device: D3D11CreateDeviceFn,
    d2d1_create_factory: D2D1CreateFactoryFn,
}

// SAFETY: Resolved function pointers live in process-lifetime system DLLs.
unsafe impl Send for PrintWinRtDlls {}
// SAFETY: Function pointers are immutable and thread-safe to read.
unsafe impl Sync for PrintWinRtDlls {}

static PRINT_WINRT_DLLS: OnceLock<Option<PrintWinRtDlls>> = OnceLock::new();

fn load_print_winrt_dlls() -> Option<&'static PrintWinRtDlls> {
    PRINT_WINRT_DLLS
        .get_or_init(|| {
            // SAFETY: Dynamically loading `combase.dll`, `d3d11.dll`, and
            // `d2d1.dll` avoids static PE imports (preserving D11 checks) and
            // lets the host degrade cleanly to `PrintDlgExW` on stripped OS
            // builds. Loaded modules remain pinned for process lifetime.
            unsafe {
                let combase = LoadLibraryW(w!("combase.dll"));
                if combase.is_null() {
                    return None;
                }
                let d3d11 = LoadLibraryW(w!("d3d11.dll"));
                if d3d11.is_null() {
                    return None;
                }
                let d2d1 = LoadLibraryW(w!("d2d1.dll"));
                if d2d1.is_null() {
                    return None;
                }
                let create_str =
                    GetProcAddress(combase, c"WindowsCreateString".as_ptr().cast())?;
                let delete_str =
                    GetProcAddress(combase, c"WindowsDeleteString".as_ptr().cast())?;
                let get_factory =
                    GetProcAddress(combase, c"RoGetActivationFactory".as_ptr().cast())?;
                let create_device =
                    GetProcAddress(d3d11, c"D3D11CreateDevice".as_ptr().cast())?;
                let create_d2d = GetProcAddress(d2d1, c"D2D1CreateFactory".as_ptr().cast())?;

                Some(PrintWinRtDlls {
                    windows_create_string: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        WindowsCreateStringFn,
                    >(create_str),
                    windows_delete_string: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        WindowsDeleteStringFn,
                    >(delete_str),
                    ro_get_activation_factory: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        RoGetActivationFactoryFn,
                    >(get_factory),
                    d3d11_create_device: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        D3D11CreateDeviceFn,
                    >(create_device),
                    d2d1_create_factory: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        D2D1CreateFactoryFn,
                    >(create_d2d),
                })
            }
        })
        .as_ref()
}

struct RawHString<'a> {
    dlls: &'a PrintWinRtDlls,
    raw: *mut c_void,
}

impl<'a> RawHString<'a> {
    fn new(dlls: &'a PrintWinRtDlls, text: &str) -> Option<Self> {
        let utf16: Vec<u16> = text.encode_utf16().collect();
        let mut raw: *mut c_void = null_mut();
        // SAFETY: `utf16` stays alive for the call; `WindowsCreateString` copies
        // the buffer into a runtime-allocated HSTRING owned by `Self`.
        let hr = unsafe {
            (dlls.windows_create_string)(utf16.as_ptr(), utf16.len() as u32, &mut raw)
        };
        if hr.is_ok() && !raw.is_null() {
            Some(Self { dlls, raw })
        } else {
            None
        }
    }
}

impl Drop for RawHString<'_> {
    fn drop(&mut self) {
        if !self.raw.is_null() {
            // SAFETY: `self.raw` was allocated by `WindowsCreateString`.
            unsafe {
                let _ = (self.dlls.windows_delete_string)(self.raw);
            }
            self.raw = null_mut();
        }
    }
}

fn activate_print_manager_interop(dlls: &PrintWinRtDlls) -> Option<IPrintManagerInterop> {
    let class_id = RawHString::new(dlls, "Windows.Graphics.Printing.PrintManager")?;
    let mut raw: *mut c_void = null_mut();
    // SAFETY: `class_id.raw` is a live HSTRING and `IPrintManagerInterop::IID`
    // matches the requested COM interface pointer.
    let hr = unsafe {
        (dlls.ro_get_activation_factory)(class_id.raw, &IPrintManagerInterop::IID, &mut raw)
    };
    if hr.is_err() || raw.is_null() {
        return None;
    }
    // SAFETY: `RoGetActivationFactory` returned an owned `IPrintManagerInterop`.
    Some(unsafe { IPrintManagerInterop::from_raw(raw) })
}

// -----------------------------------------------------------------------------
// Parameterized WinRT `IAsyncOperation<bool>` COM ABI (avoids extra crate deps)
// -----------------------------------------------------------------------------

/// `Windows.Foundation.IAsyncOperation<bool>` (`windows.graphics.printing.h`).
/// `Windows.Foundation.IAsyncOperation<bool>` (parameterized IID).
/// Inherits `IInspectable` (3 methods after `IUnknown`), followed by
/// `put_Completed`, `get_Completed`, and `GetResults`.
#[allow(non_snake_case)]
mod async_abi {
    use super::*;

    #[interface("cdb5efb3-5788-509d-9be1-71ccb8a3362a")]
    pub(super) unsafe trait IAsyncOperationBool: IUnknown {
        fn GetIids(&self, iid_count: *mut u32, iids: *mut *mut GUID) -> HRESULT;
        fn GetRuntimeClassName(&self, class_name: *mut *mut c_void) -> HRESULT;
        fn GetTrustLevel(&self, trust_level: *mut i32) -> HRESULT;
        fn put_Completed(&self, handler: *mut c_void) -> HRESULT;
        fn get_Completed(&self, handler: *mut *mut c_void) -> HRESULT;
        fn GetResults(&self, result: *mut bool) -> HRESULT;
    }

    impl IAsyncOperationBool {
        pub(super) unsafe fn put_completed(&self, handler: *mut c_void) -> HRESULT {
            // SAFETY: Caller provides a valid COM `IAsyncOperationCompletedHandler<bool>` pointer.
            unsafe { self.put_Completed(handler) }
        }

        pub(super) unsafe fn get_results(&self, result: *mut bool) -> HRESULT {
            // SAFETY: Caller provides a valid writable `bool` out-pointer in Completed state.
            unsafe { self.GetResults(result) }
        }
    }

    /// `Windows.Foundation.AsyncOperationCompletedHandler<bool>`.
    #[interface("c1d3d1a2-ae17-5a5f-b5a2-bdcc8844889a")]
    pub(super) unsafe trait IAsyncOperationBoolCompletedHandler: IUnknown {
        fn Invoke(&self, async_info: *mut c_void, async_status: i32) -> HRESULT;
    }
}

use async_abi::{
    IAsyncOperationBool, IAsyncOperationBoolCompletedHandler,
    IAsyncOperationBoolCompletedHandler_Impl,
};

#[implement(IAsyncOperationBoolCompletedHandler)]
struct ShowUiCompletedHandler {
    state: Arc<Mutex<PreviewSessionState>>,
    wake: Arc<WakeEvent>,
}

impl IAsyncOperationBoolCompletedHandler_Impl for ShowUiCompletedHandler_Impl {
    unsafe fn Invoke(&self, async_info: *mut c_void, async_status: i32) -> HRESULT {
        let mut shown = false;
        if async_status == ASYNC_STATUS_COMPLETED && !async_info.is_null() {
            // SAFETY: WinRT passes a live borrowed `IAsyncOperation<bool>` pointer
            // for the duration of `Invoke`; `from_raw_borrowed` does not release it.
            if let Some(op) = unsafe { IAsyncOperationBool::from_raw_borrowed(&async_info) } {
                let mut value = false;
                // SAFETY: `op` is a valid `IAsyncOperationBool` in `Completed` state.
                if unsafe { op.get_results(&mut value) }.is_ok() {
                    shown = value;
                }
            }
        }
        if let Ok(mut guard) = self.state.lock() {
            guard.show_ui_done = true;
            guard.show_ui_ok = shown;
        }
        self.wake.signal();
        WINRS_S_OK
    }
}

// -----------------------------------------------------------------------------
// RAII Win32 event + PrintManager token guards
// -----------------------------------------------------------------------------

struct WakeEvent(HANDLE);

// SAFETY: Win32 event handles are thread-safe kernel objects (`SetEvent` /
// `MsgWaitForMultipleObjects` / `CloseHandle`).
unsafe impl Send for WakeEvent {}
// SAFETY: `SetEvent` on a live kernel event handle is safe from any thread.
unsafe impl Sync for WakeEvent {}

impl WakeEvent {
    fn new() -> Option<Self> {
        // SAFETY: Creates an unnamed auto-reset kernel event initially non-signaled.
        let handle = unsafe { CreateEventW(null(), 0, 0, null()) };
        if handle.is_null() {
            None
        } else {
            Some(Self(handle))
        }
    }

    fn signal(&self) {
        if !self.0.is_null() {
            // SAFETY: `self.0` is a live kernel event handle.
            unsafe {
                SetEvent(self.0);
            }
        }
    }

    fn raw(&self) -> HANDLE {
        self.0
    }
}

impl Drop for WakeEvent {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: Exclusively owned kernel event handle.
            unsafe {
                CloseHandle(self.0);
            }
            self.0 = null_mut();
        }
    }
}

struct PrintTaskRequestedGuard {
    manager: PrintManager,
    token: i64,
}

impl Drop for PrintTaskRequestedGuard {
    fn drop(&mut self) {
        let _ = self.manager.RemovePrintTaskRequested(self.token);
    }
}

// -----------------------------------------------------------------------------
// D3D11 + Direct2D device bundle for preview & ID2D1PrintControl spooling
// -----------------------------------------------------------------------------

struct D2dPrintContext {
    d3d_device: ID3D11Device,
    d2d_device: ID2D1Device,
    d2d_context: ID2D1DeviceContext,
}

// SAFETY: `ID2D1Factory1` is created with `D2D1_FACTORY_TYPE_MULTI_THREADED`,
// `ID3D11Multithread::SetMultithreadProtected(true)` is enabled, and every use
// of `D2dPrintContext` is serialized behind a `Mutex`.
unsafe impl Send for D2dPrintContext {}

fn create_d3d11_device_for_print(
    dlls: &PrintWinRtDlls,
    driver_type: D3D_DRIVER_TYPE,
) -> Option<ID3D11Device> {
    let levels = [D3D_FEATURE_LEVEL_11_0];
    let mut device_raw: *mut c_void = null_mut();
    let mut context_raw: *mut c_void = null_mut();
    let mut obtained = D3D_FEATURE_LEVEL_11_0;
    // SAFETY: Dynamically invokes `D3D11CreateDevice` with valid out-pointers.
    let hr = unsafe {
        (dlls.d3d11_create_device)(
            null_mut(),
            driver_type,
            HMODULE(null_mut()),
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            levels.as_ptr(),
            levels.len() as u32,
            D3D11_SDK_VERSION,
            &mut device_raw,
            &mut obtained,
            &mut context_raw,
        )
    };
    if !context_raw.is_null() {
        // SAFETY: Release the immediate context we do not retain.
        unsafe {
            let _ = windows::Win32::Graphics::Direct3D11::ID3D11DeviceContext::from_raw(
                context_raw,
            );
        }
    }
    if hr.is_err() || device_raw.is_null() {
        if !device_raw.is_null() {
            // SAFETY: Release partially created device on error.
            unsafe {
                let _ = ID3D11Device::from_raw(device_raw);
            }
        }
        return None;
    }
    // SAFETY: `D3D11CreateDevice` succeeded and returned an owned `ID3D11Device`.
    Some(unsafe { ID3D11Device::from_raw(device_raw) })
}

fn create_d2d_print_context(dlls: &PrintWinRtDlls) -> Option<D2dPrintContext> {
    let d3d_device = create_d3d11_device_for_print(dlls, D3D_DRIVER_TYPE_HARDWARE)
        .or_else(|| create_d3d11_device_for_print(dlls, D3D_DRIVER_TYPE_WARP))?;

    if let Ok(mt) = d3d_device.cast::<ID3D11Multithread>() {
        // SAFETY: Enables D3D11 driver-level multithread protection for WinRT
        // print callbacks arriving on MTA/worker threads.
        let _ = unsafe { mt.SetMultithreadProtected(true) };
    }

    let dxgi_device: IDXGIDevice = d3d_device.cast().ok()?;
    let options = D2D1_FACTORY_OPTIONS {
        debugLevel: D2D1_DEBUG_LEVEL_NONE,
    };
    let mut factory_raw: *mut c_void = null_mut();
    // SAFETY: Dynamically calls `D2D1CreateFactory` for `ID2D1Factory1`.
    let hr = unsafe {
        (dlls.d2d1_create_factory)(
            D2D1_FACTORY_TYPE_MULTI_THREADED,
            &ID2D1Factory1::IID,
            &options,
            &mut factory_raw,
        )
    };
    if hr.is_err() || factory_raw.is_null() {
        return None;
    }
    // SAFETY: `D2D1CreateFactory` returned an owned `ID2D1Factory1`.
    let d2d_factory = unsafe { ID2D1Factory1::from_raw(factory_raw) };
    // SAFETY: Creates a multithreaded D2D1 device bound to our DXGI device.
    let d2d_device = unsafe { d2d_factory.CreateDevice(&dxgi_device) }.ok()?;
    // SAFETY: Creates a D2D1 device context for preview rendering and command lists.
    let d2d_context =
        unsafe { d2d_device.CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE) }.ok()?;

    Some(D2dPrintContext {
        d3d_device,
        d2d_device,
        d2d_context,
    })
}

// -----------------------------------------------------------------------------
// Pure preview / pagination geometry helpers (unit-tested directly)
// -----------------------------------------------------------------------------

/// Resolve a WinRT `MakePage` `desired_job_page` against the latest `Paginate`
/// page and total page count (`1..=total_pages`).
pub(crate) fn resolve_preview_page_number(
    desired_job_page: u32,
    last_paginated_page: u32,
    total_pages: u32,
) -> Option<u32> {
    if total_pages == 0 {
        return None;
    }
    let candidate = if desired_job_page == JOB_PAGE_APPLICATION_DEFINED {
        if last_paginated_page == JOB_PAGE_APPLICATION_DEFINED || last_paginated_page == 0 {
            1
        } else {
            last_paginated_page.clamp(1, total_pages)
        }
    } else {
        desired_job_page
    };
    if (1..=total_pages).contains(&candidate) {
        Some(candidate)
    } else {
        None
    }
}

/// Infer paper orientation from a WinRT `PrintPageDescription::PageSize`,
/// preserving `fallback` for square or invalid dimensions.
pub(crate) fn orientation_from_page_size(
    width_dip: f32,
    height_dip: f32,
    fallback: Orientation,
) -> Orientation {
    if !width_dip.is_finite() || !height_dip.is_finite() || width_dip <= 0.0 || height_dip <= 0.0 {
        return fallback;
    }
    if (width_dip - height_dip).abs() < 0.5 {
        fallback
    } else if width_dip > height_dip {
        Orientation::Landscape
    } else {
        Orientation::Portrait
    }
}

/// Compute `(texture_width_px, texture_height_px, preview_dpi)` for an
/// `IPrintPreviewDxgiPackageTarget::DrawPage` surface matching `page_size_dip`
/// and fitting inside `preview_size_dip` without distorting aspect ratio.
pub(crate) fn compute_preview_surface_spec(
    page_size_dip: (f32, f32),
    preview_size_dip: (f32, f32),
) -> (u32, u32, f32) {
    let page_w = if page_size_dip.0.is_finite() && page_size_dip.0 > 1.0 {
        page_size_dip.0
    } else {
        PaperSizeDip::LETTER.width_dip as f32
    };
    let page_h = if page_size_dip.1.is_finite() && page_size_dip.1 > 1.0 {
        page_size_dip.1
    } else {
        PaperSizeDip::LETTER.height_dip as f32
    };
    let req_w = if preview_size_dip.0.is_finite() && preview_size_dip.0 > 1.0 {
        preview_size_dip.0
    } else {
        page_w
    };
    let req_h = if preview_size_dip.1.is_finite() && preview_size_dip.1 > 1.0 {
        preview_size_dip.1
    } else {
        page_h
    };

    let dpi_x = req_w * (DIP_PER_INCH as f32) / page_w;
    let dpi_y = req_h * (DIP_PER_INCH as f32) / page_h;
    let mut dpi = dpi_x.min(dpi_y).clamp(MIN_PREVIEW_DPI, MAX_PREVIEW_DPI);

    let max_dim = MAX_PREVIEW_TEXTURE_DIM as f32;
    let max_dpi_w = max_dim * (DIP_PER_INCH as f32) / page_w;
    let max_dpi_h = max_dim * (DIP_PER_INCH as f32) / page_h;
    dpi = dpi.min(max_dpi_w).min(max_dpi_h).max(16.0);

    let tex_w = ((page_w * dpi / (DIP_PER_INCH as f32)).round() as u32)
        .clamp(1, MAX_PREVIEW_TEXTURE_DIM);
    let tex_h = ((page_h * dpi / (DIP_PER_INCH as f32)).round() as u32)
        .clamp(1, MAX_PREVIEW_TEXTURE_DIM);
    (tex_w, tex_h, dpi)
}

/// Convert a WinRT `PrintPageDescription` (sizes in 96-DPI DIPs) into
/// `host_desktop::print_layout::PrinterMetrics`, optionally overriding DPI
/// (for example to preview DPI during `MakePage`).
pub(crate) fn metrics_from_page_description(
    desc: &PrintPageDescription,
    dpi_override: Option<(u32, u32)>,
) -> PrinterMetrics {
    let (dpi_x, dpi_y) = match dpi_override {
        Some((dx, dy)) => (dx.max(MIN_PRINTER_DPI), dy.max(MIN_PRINTER_DPI)),
        None => (desc.DpiX.max(MIN_PRINTER_DPI), desc.DpiY.max(MIN_PRINTER_DPI)),
    };

    let page_w_dip = if desc.PageSize.Width.is_finite() && desc.PageSize.Width > 1.0 {
        f64::from(desc.PageSize.Width)
    } else {
        PaperSizeDip::LETTER.width_dip
    };
    let page_h_dip = if desc.PageSize.Height.is_finite() && desc.PageSize.Height > 1.0 {
        f64::from(desc.PageSize.Height)
    } else {
        PaperSizeDip::LETTER.height_dip
    };

    let physical_width_px = dip_to_px_checked(page_w_dip, dpi_x).unwrap_or(816).max(1);
    let physical_height_px = dip_to_px_checked(page_h_dip, dpi_y).unwrap_or(1056).max(1);

    let img_valid = desc.ImageableRect.Width.is_finite()
        && desc.ImageableRect.Height.is_finite()
        && desc.ImageableRect.X.is_finite()
        && desc.ImageableRect.Y.is_finite()
        && desc.ImageableRect.Width > 1.0
        && desc.ImageableRect.Height > 1.0;

    let (offset_x_px, offset_y_px, printable_w_px, printable_h_px) = if img_valid {
        let ox = dip_to_px_checked(f64::from(desc.ImageableRect.X.max(0.0)), dpi_x)
            .unwrap_or(0)
            .min(physical_width_px.saturating_sub(1));
        let oy = dip_to_px_checked(f64::from(desc.ImageableRect.Y.max(0.0)), dpi_y)
            .unwrap_or(0)
            .min(physical_height_px.saturating_sub(1));
        let max_w = physical_width_px.saturating_sub(ox).max(1);
        let max_h = physical_height_px.saturating_sub(oy).max(1);
        let pw = dip_to_px_checked(f64::from(desc.ImageableRect.Width), dpi_x)
            .unwrap_or(max_w)
            .clamp(1, max_w);
        let ph = dip_to_px_checked(f64::from(desc.ImageableRect.Height), dpi_y)
            .unwrap_or(max_h)
            .clamp(1, max_h);
        (ox, oy, pw, ph)
    } else {
        (0, 0, physical_width_px, physical_height_px)
    };

    PrinterMetrics {
        dpi_x,
        dpi_y,
        physical_width_px,
        physical_height_px,
        printable_width_px: printable_w_px,
        printable_height_px: printable_h_px,
        physical_offset_x_px: offset_x_px,
        physical_offset_y_px: offset_y_px,
    }
}

fn default_page_description(orientation: Orientation, dpi: u32) -> PrintPageDescription {
    let paper = PaperSizeDip::LETTER.oriented(orientation);
    let border = 18.0f32;
    let w = paper.width_dip as f32;
    let h = paper.height_dip as f32;
    PrintPageDescription {
        PageSize: Size {
            Width: w,
            Height: h,
        },
        ImageableRect: Rect {
            X: border,
            Y: border,
            Width: (w - border * 2.0).max(1.0),
            Height: (h - border * 2.0).max(1.0),
        },
        DpiX: dpi.max(MIN_PRINTER_DPI),
        DpiY: dpi.max(MIN_PRINTER_DPI),
    }
}

/// Map a WinRT `PrintTaskCompletion` + job stats into the encoded `Print.roc`
/// service answer (`PrintSummary` or `PrintError`).
pub(crate) fn map_completion_to_answer(
    completion: PrintTaskCompletion,
    pages_printed: u32,
    copies: u32,
    total_pages: u32,
    spool_error: Option<u32>,
) -> Vec<u8> {
    match completion {
        PrintTaskCompletion::Submitted => {
            if pages_printed > 0 {
                ok_answer(pages_printed, copies.max(1))
            } else if let Some(code) = spool_error {
                spool_failed_answer(code)
            } else {
                ok_answer(total_pages.max(1), copies.max(1))
            }
        }
        PrintTaskCompletion::Canceled | PrintTaskCompletion::Abandoned => cancelled_answer(),
        PrintTaskCompletion::Failed => spool_failed_answer(spool_error.unwrap_or(1)),
        _ => spool_failed_answer(spool_error.unwrap_or(1)),
    }
}

// -----------------------------------------------------------------------------
// WinRT `IPrintDocumentPageSource` & `IPrintPreviewPageCollection` COM objects
// -----------------------------------------------------------------------------

#[derive(Default)]
struct PrintJobStats {
    pages_printed: u32,
    copies: u32,
    spool_error: Option<u32>,
}

struct PreviewPaginationState {
    last_paginated_page: u32,
    options: Option<IPrintTaskOptionsCore>,
}

impl Default for PreviewPaginationState {
    fn default() -> Self {
        Self {
            last_paginated_page: 1,
            options: None,
        }
    }
}

#[implement(IPrintPreviewPageCollection)]
struct PrintPreviewPageCollection {
    job: Arc<PreparedPrintJob>,
    d2d: Arc<Mutex<D2dPrintContext>>,
    preview_target: IPrintPreviewDxgiPackageTarget,
    pagination: Mutex<PreviewPaginationState>,
}

impl IPrintPreviewPageCollection_Impl for PrintPreviewPageCollection_Impl {
    fn Paginate(
        &self,
        current_job_page: u32,
        print_task_options: Ref<IInspectable>,
    ) -> windows_core::Result<()> {
        let total_pages = (self.job.pages.len() as u32).max(1);
        let options = print_task_options
            .as_ref()
            .and_then(|insp| insp.cast::<IPrintTaskOptionsCore>().ok());
        if let Ok(mut guard) = self.pagination.lock() {
            if current_job_page != JOB_PAGE_APPLICATION_DEFINED && current_job_page >= 1 {
                guard.last_paginated_page = current_job_page.min(total_pages);
            }
            guard.options = options;
        }
        // SAFETY: `self.preview_target` is a valid WinRT preview package target.
        unsafe {
            self.preview_target
                .SetJobPageCount(FinalPageCount, total_pages)?;
        }
        Ok(())
    }

    fn MakePage(
        &self,
        desired_job_page: u32,
        width: f32,
        height: f32,
    ) -> windows_core::Result<()> {
        let total_pages = self.job.pages.len() as u32;
        let (last_page, options_opt) = match self.pagination.lock() {
            Ok(guard) => (guard.last_paginated_page, guard.options.clone()),
            Err(_) => (1, None),
        };
        let Some(page_num) = resolve_preview_page_number(desired_job_page, last_page, total_pages)
        else {
            return Err(E_INVALIDARG.into());
        };
        let Some(page) = self.job.pages.get((page_num - 1) as usize) else {
            return Err(E_INVALIDARG.into());
        };

        let page_desc = options_opt
            .as_ref()
            .and_then(|opts| opts.GetPageDescription(page_num).ok())
            .unwrap_or_else(|| default_page_description(self.job.options.orientation, 96));

        let page_orientation = orientation_from_page_size(
            page_desc.PageSize.Width,
            page_desc.PageSize.Height,
            self.job.options.orientation,
        );
        let (tex_w, tex_h, preview_dpi) = compute_preview_surface_spec(
            (page_desc.PageSize.Width, page_desc.PageSize.Height),
            (width, height),
        );
        let dpi_u32 = (preview_dpi.round() as u32).max(MIN_PRINTER_DPI);
        let metrics = metrics_from_page_description(&page_desc, Some((dpi_u32, dpi_u32)));

        let (layout, bgra) = render_prepared_page_white_bgra(
            page,
            &self.job.options,
            &metrics,
            Some(page_orientation),
        )
        .map_err(|_| windows_core::Error::from(E_FAIL))?;

        let dxgi_surface = {
            let guard = self
                .d2d
                .lock()
                .map_err(|_| windows_core::Error::from(E_FAIL))?;
            render_preview_surface(
                &guard,
                tex_w,
                tex_h,
                preview_dpi,
                layout.target_width_px,
                layout.target_height_px,
                &bgra,
                D2D_RECT_F {
                    left: layout.printable_rect_dip.x as f32,
                    top: layout.printable_rect_dip.y as f32,
                    right: (layout.printable_rect_dip.x + layout.printable_rect_dip.width) as f32,
                    bottom: (layout.printable_rect_dip.y + layout.printable_rect_dip.height) as f32,
                },
            )?
        };

        // SAFETY: `dxgi_surface` is a completed D3D11/D2D1 BGRA8 texture matching
        // `preview_dpi` and physical page aspect ratio.
        unsafe {
            self.preview_target
                .DrawPage(page_num, &dxgi_surface, preview_dpi, preview_dpi)?;
        }
        Ok(())
    }
}

#[allow(clippy::too_many_arguments)]
fn render_preview_surface(
    ctx: &D2dPrintContext,
    tex_w: u32,
    tex_h: u32,
    preview_dpi: f32,
    src_w: u32,
    src_h: u32,
    src_bgra: &[u8],
    dest_rect_dip: D2D_RECT_F,
) -> windows_core::Result<IDXGISurface> {
    let tex_desc = D3D11_TEXTURE2D_DESC {
        Width: tex_w,
        Height: tex_h,
        MipLevels: 1,
        ArraySize: 1,
        Format: DXGI_FORMAT_B8G8R8A8_UNORM,
        SampleDesc: DXGI_SAMPLE_DESC {
            Count: 1,
            Quality: 0,
        },
        Usage: D3D11_USAGE_DEFAULT,
        BindFlags: (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_SHADER_RESOURCE.0) as u32,
        CPUAccessFlags: 0,
        MiscFlags: 0,
    };

    let mut tex_opt: Option<ID3D11Texture2D> = None;
    // SAFETY: `tex_desc` has non-zero dimensions and valid BGRA8 RT flags.
    unsafe {
        ctx.d3d_device
            .CreateTexture2D(&tex_desc, None, Some(&mut tex_opt))?;
    }
    let texture = tex_opt.ok_or_else(|| windows_core::Error::from(E_FAIL))?;
    let dxgi_surface: IDXGISurface = texture.cast()?;

    let pixel_format = D2D1_PIXEL_FORMAT {
        format: DXGI_FORMAT_B8G8R8A8_UNORM,
        alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
    };
    let target_props = D2D1_BITMAP_PROPERTIES1 {
        pixelFormat: pixel_format,
        dpiX: preview_dpi,
        dpiY: preview_dpi,
        bitmapOptions: D2D1_BITMAP_OPTIONS_TARGET | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
        colorContext: ManuallyDrop::new(None),
    };
    // SAFETY: `dxgi_surface` is a compatible D3D11 BGRA8 render-target surface.
    let target_bitmap = unsafe {
        ctx.d2d_context
            .CreateBitmapFromDxgiSurface(&dxgi_surface, Some(&target_props))?
    };

    let src_props = D2D1_BITMAP_PROPERTIES1 {
        pixelFormat: pixel_format,
        dpiX: 96.0,
        dpiY: 96.0,
        bitmapOptions: D2D1_BITMAP_OPTIONS_NONE,
        colorContext: ManuallyDrop::new(None),
    };
    let pitch = src_w.saturating_mul(4);
    // SAFETY: `src_bgra` holds `src_w * src_h * 4` opaque BGRA8 pixels.
    let src_bitmap = unsafe {
        ctx.d2d_context.CreateBitmap(
            D2D_SIZE_U {
                width: src_w,
                height: src_h,
            },
            Some(src_bgra.as_ptr().cast()),
            pitch,
            &src_props,
        )?
    };

    let white = D2D1_COLOR_F {
        r: 1.0,
        g: 1.0,
        b: 1.0,
        a: 1.0,
    };
    let target_image: ID2D1Image = target_bitmap.cast()?;
    // SAFETY: Draws white paper + rendered page bitmap onto `target_bitmap`
    // using DIP coordinates at `preview_dpi`, then unbinds the target cleanly.
    unsafe {
        ctx.d2d_context.SetTarget(&target_image);
        ctx.d2d_context.SetDpi(preview_dpi, preview_dpi);
        ctx.d2d_context.BeginDraw();
        ctx.d2d_context.Clear(Some(&white));
        ctx.d2d_context.DrawBitmap(
            &src_bitmap,
            Some(&dest_rect_dip),
            1.0,
            D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC,
            None,
            None,
        );
        let draw_res = ctx.d2d_context.EndDraw(None, None);
        ctx.d2d_context.SetTarget(None::<&ID2D1Image>);
        draw_res?;
    }

    Ok(dxgi_surface)
}

#[implement(IPrintDocumentSource, IPrintDocumentPageSource)]
struct PrintDocumentSource {
    job: Arc<PreparedPrintJob>,
    d2d: Arc<Mutex<D2dPrintContext>>,
    stats: Arc<Mutex<PrintJobStats>>,
}

impl IPrintDocumentSource_Impl for PrintDocumentSource_Impl {}

impl IPrintDocumentPageSource_Impl for PrintDocumentSource_Impl {
    fn GetPreviewPageCollection(
        &self,
        doc_package_target: Ref<IPrintDocumentPackageTarget>,
    ) -> windows_core::Result<IPrintPreviewPageCollection> {
        let target = doc_package_target
            .as_ref()
            .ok_or_else(|| windows_core::Error::from(E_INVALIDARG))?;
        // SAFETY: `ID_PREVIEWPACKAGETARGET_DXGI` is `__uuidof(IPrintPreviewDxgiPackageTarget)`
        // per `PrintPreview.h`.
        let preview_target: IPrintPreviewDxgiPackageTarget =
            unsafe { target.GetPackageTarget(&IPrintPreviewDxgiPackageTarget::IID)? };
        let collection = PrintPreviewPageCollection {
            job: Arc::clone(&self.job),
            d2d: Arc::clone(&self.d2d),
            preview_target,
            pagination: Mutex::new(PreviewPaginationState::default()),
        };
        Ok(collection.into())
    }

    fn MakeDocument(
        &self,
        print_task_options: Ref<IInspectable>,
        doc_package_target: Ref<IPrintDocumentPackageTarget>,
    ) -> windows_core::Result<()> {
        let result = self.make_document_inner(print_task_options, doc_package_target);
        if let Err(ref err) = result
            && let Ok(mut guard) = self.stats.lock()
        {
            guard.spool_error = Some(err.code().0 as u32);
        }
        result
    }
}

impl PrintDocumentSource_Impl {
    fn make_document_inner(
        &self,
        print_task_options: Ref<IInspectable>,
        doc_package_target: Ref<IPrintDocumentPackageTarget>,
    ) -> windows_core::Result<()> {
        let target = doc_package_target
            .as_ref()
            .ok_or_else(|| windows_core::Error::from(E_INVALIDARG))?;
        let options_core = print_task_options
            .as_ref()
            .and_then(|insp| insp.cast::<IPrintTaskOptionsCore>().ok());
        let copies = print_task_options
            .as_ref()
            .and_then(|insp| insp.cast::<IPrintTaskOptionsCoreProperties>().ok())
            .and_then(|props| props.NumberOfCopies().ok())
            .unwrap_or(1)
            .max(1);

        // SAFETY: Creates the standard Windows Imaging Component factory
        // required by `ID2D1Device::CreatePrintControl`.
        let wic_factory: IWICImagingFactory =
            unsafe { CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER)? };

        let print_props = D2D1_PRINT_CONTROL_PROPERTIES {
            fontSubset: D2D1_PRINT_FONT_SUBSET_MODE_DEFAULT,
            rasterDPI: self.job.options.quality.max_dpi() as f32,
            colorSpace: D2D1_COLOR_SPACE_SRGB,
        };

        let ctx = self
            .d2d
            .lock()
            .map_err(|_| windows_core::Error::from(E_FAIL))?;

        // SAFETY: Creates `ID2D1PrintControl` bound to the WinRT print spool target.
        let print_control = unsafe {
            ctx.d2d_device
                .CreatePrintControl(&wic_factory, target, Some(&print_props))?
        };

        let pixel_format = D2D1_PIXEL_FORMAT {
            format: DXGI_FORMAT_B8G8R8A8_UNORM,
            alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
        };
        let src_props = D2D1_BITMAP_PROPERTIES1 {
            pixelFormat: pixel_format,
            dpiX: 96.0,
            dpiY: 96.0,
            bitmapOptions: D2D1_BITMAP_OPTIONS_NONE,
            colorContext: ManuallyDrop::new(None),
        };

        let mut pages_spooled = 0u32;
        for (idx, page) in self.job.pages.iter().enumerate() {
            let page_num = (idx + 1) as u32;
            let page_desc = options_core
                .as_ref()
                .and_then(|opts| opts.GetPageDescription(page_num).ok())
                .unwrap_or_else(|| {
                    default_page_description(
                        self.job.options.orientation,
                        self.job.options.quality.max_dpi(),
                    )
                });
            let page_orientation = orientation_from_page_size(
                page_desc.PageSize.Width,
                page_desc.PageSize.Height,
                self.job.options.orientation,
            );
            let metrics = metrics_from_page_description(&page_desc, None);
            let (layout, bgra) = render_prepared_page_white_bgra(
                page,
                &self.job.options,
                &metrics,
                Some(page_orientation),
            )
            .map_err(|_| windows_core::Error::from(E_FAIL))?;

            let pitch = layout.target_width_px.saturating_mul(4);
            // SAFETY: Uploads opaque white-paper BGRA8 pixels to a D2D1 bitmap.
            let src_bitmap = unsafe {
                ctx.d2d_context.CreateBitmap(
                    D2D_SIZE_U {
                        width: layout.target_width_px,
                        height: layout.target_height_px,
                    },
                    Some(bgra.as_ptr().cast()),
                    pitch,
                    &src_props,
                )?
            };

            let dest_rect = D2D_RECT_F {
                left: layout.printable_rect_dip.x as f32,
                top: layout.printable_rect_dip.y as f32,
                right: (layout.printable_rect_dip.x + layout.printable_rect_dip.width) as f32,
                bottom: (layout.printable_rect_dip.y + layout.printable_rect_dip.height) as f32,
            };

            // SAFETY: Records a single-page D2D1 command list in 96-DPI DIPs
            // and submits it to `ID2D1PrintControl`.
            let cmd_list = unsafe { ctx.d2d_context.CreateCommandList()? };
            let cmd_image: ID2D1Image = cmd_list.cast()?;
            unsafe {
                ctx.d2d_context.SetTarget(&cmd_image);
                ctx.d2d_context.SetDpi(96.0, 96.0);
                ctx.d2d_context.BeginDraw();
                ctx.d2d_context.DrawBitmap(
                    &src_bitmap,
                    Some(&dest_rect),
                    1.0,
                    D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC,
                    None,
                    None,
                );
                let draw_res = ctx.d2d_context.EndDraw(None, None);
                ctx.d2d_context.SetTarget(None::<&ID2D1Image>);
                draw_res?;
                cmd_list.Close()?;
            }

            let page_size = D2D_SIZE_F {
                width: page_desc.PageSize.Width.max(1.0),
                height: page_desc.PageSize.Height.max(1.0),
            };
            // SAFETY: Submits the closed command list as one physical XPS page.
            unsafe {
                print_control.AddPage(&cmd_list, page_size, None, None, None)?;
            }
            pages_spooled += 1;
        }

        // SAFETY: Flushes and finalizes the spooled document package.
        unsafe {
            print_control.Close()?;
        }

        if let Ok(mut guard) = self.stats.lock() {
            guard.pages_printed = pages_spooled;
            guard.copies = copies;
        }
        Ok(())
    }
}

// -----------------------------------------------------------------------------
// Interactive WinRT Print Preview session driver (runs on UI thread)
// -----------------------------------------------------------------------------

#[derive(Default)]
struct PreviewSessionState {
    show_ui_done: bool,
    show_ui_ok: bool,
    task_requested: bool,
    completion: Option<PrintTaskCompletion>,
}

/// Present the modern Windows 11 Print Preview dialog for `job` parented to
/// `owner` via `IPrintManagerInterop` + `ID2D1PrintControl`.
///
/// Pumps Win32 messages on the UI thread while the preview dialog is open so
/// STA COM marshaling and window painting stay responsive. Returns
/// `WinRtPreviewOutcome::FallbackToDirectDialog` whenever WinRT print
/// activation or presentation is unavailable.
pub(crate) fn run_native_print_preview(
    owner: HWND,
    job: &PreparedPrintJob,
) -> WinRtPreviewOutcome {
    if owner.is_null() {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    }
    let Some(dlls) = load_print_winrt_dlls() else {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    };
    let Some(interop) = activate_print_manager_interop(dlls) else {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    };
    let Some(d2d_ctx) = create_d2d_print_context(dlls) else {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    };
    let Some(wake) = WakeEvent::new() else {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    };

    let owner_winrs = WinRsHwnd(owner);
    // SAFETY: `owner_winrs` is a live top-level window HWND on the UI thread.
    let Ok(print_manager) = (unsafe { interop.GetForWindow::<PrintManager>(owner_winrs) }) else {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    };

    let job_arc = Arc::new(job.clone());
    let d2d_arc = Arc::new(Mutex::new(d2d_ctx));
    let stats_arc = Arc::new(Mutex::new(PrintJobStats::default()));
    let state_arc = Arc::new(Mutex::new(PreviewSessionState::default()));
    let wake_arc = Arc::new(wake);
    let task_attached = Arc::new(AtomicBool::new(false));

    let doc_title = if job.options.doc_name.trim().is_empty() {
        "Document".to_owned()
    } else {
        job.options.doc_name.clone()
    };
    let initial_orientation = match job.options.orientation {
        Orientation::Portrait => PrintOrientation::Portrait,
        Orientation::Landscape => PrintOrientation::Landscape,
    };

    let req_job = Arc::clone(&job_arc);
    let req_d2d = Arc::clone(&d2d_arc);
    let req_stats = Arc::clone(&stats_arc);
    let req_state = Arc::clone(&state_arc);
    let req_wake = Arc::clone(&wake_arc);
    let req_attached = Arc::clone(&task_attached);

    let requested_handler = TypedEventHandler::<PrintManager, PrintTaskRequestedEventArgs>::new(
        move |_sender, args| {
            let Some(args) = args.as_ref() else {
                return Ok(());
            };
            // Guard against spurious re-invocation while a task is already active.
            if req_attached.swap(true, Ordering::AcqRel) {
                return Ok(());
            }
            if let Ok(mut guard) = req_state.lock() {
                guard.task_requested = true;
            }
            req_wake.signal();

            let request = args.Request()?;
            let src_job = Arc::clone(&req_job);
            let src_d2d = Arc::clone(&req_d2d);
            let src_stats = Arc::clone(&req_stats);
            let source_handler = PrintTaskSourceRequestedHandler::new(
                move |source_args: Ref<PrintTaskSourceRequestedArgs>| {
                    let Some(source_args) = source_args.as_ref() else {
                        return Ok(());
                    };
                    let doc_source = PrintDocumentSource {
                        job: Arc::clone(&src_job),
                        d2d: Arc::clone(&src_d2d),
                        stats: Arc::clone(&src_stats),
                    };
                    let iface: IPrintDocumentSource = doc_source.into();
                    source_args.SetSource(&iface)
                },
            );

            let task = request.CreatePrintTask(&HSTRING::from(doc_title.as_str()), &source_handler)?;
            let _ = task.SetIsPreviewEnabled(true);
            if let Ok(opts) = task.Options() {
                let _ = opts.SetOrientation(initial_orientation);
            }

            let done_state = Arc::clone(&req_state);
            let done_wake = Arc::clone(&req_wake);
            let completed_handler = TypedEventHandler::<PrintTask, PrintTaskCompletedEventArgs>::new(
                move |_task, completed_args| {
                    let completion = completed_args
                        .as_ref()
                        .and_then(|a| a.Completion().ok())
                        .unwrap_or(PrintTaskCompletion::Failed);
                    if let Ok(mut guard) = done_state.lock() {
                        guard.completion = Some(completion);
                    }
                    done_wake.signal();
                    Ok(())
                },
            );
            task.Completed(&completed_handler)?;
            Ok(())
        },
    );

    let Ok(token) = print_manager.PrintTaskRequested(&requested_handler) else {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    };
    let _token_guard = PrintTaskRequestedGuard {
        manager: print_manager,
        token,
    };

    // SAFETY: Triggers the modern Windows 11 Print Preview dialog for `owner_winrs`.
    let Ok(show_op) = (unsafe { interop.ShowPrintUIForWindowAsync::<IAsyncOperationBool>(owner_winrs) })
    else {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    };

    let show_handler: IAsyncOperationBoolCompletedHandler = ShowUiCompletedHandler {
        state: Arc::clone(&state_arc),
        wake: Arc::clone(&wake_arc),
    }
    .into();
    // SAFETY: Attaches our COM completion callback to `IAsyncOperation<bool>`.
    let hr_put = unsafe { show_op.put_completed(show_handler.as_raw()) };
    if hr_put.is_err() {
        return WinRtPreviewOutcome::FallbackToDirectDialog;
    }

    let mut show_ui_finished_at: Option<Instant> = None;
    let completion = loop {
        // Check completion or failure state.
        let snapshot = state_arc.lock().ok().map(|g| {
            (
                g.completion,
                g.show_ui_done,
                g.show_ui_ok,
                g.task_requested,
            )
        });
        match snapshot {
            Some((Some(done), _, _, _)) => break done,
            Some((None, true, false, false)) => {
                return WinRtPreviewOutcome::FallbackToDirectDialog;
            }
            Some((None, true, true, false)) => {
                let since = *show_ui_finished_at.get_or_insert_with(Instant::now);
                if since.elapsed() >= SHOW_UI_TASK_GRACE {
                    return WinRtPreviewOutcome::FallbackToDirectDialog;
                }
            }
            None => return WinRtPreviewOutcome::FallbackToDirectDialog,
            _ => {}
        }

        // Pump pending UI-thread messages so COM STA marshaling and window
        // repainting continue cleanly while the Print Preview dialog is open.
        let mut msg = MSG::default();
        // SAFETY: Standard Win32 non-blocking message drain on the UI thread.
        while unsafe { PeekMessageW(&mut msg, null_mut(), 0, 0, PM_REMOVE) } != 0 {
            if msg.message == WM_QUIT {
                // SAFETY: Re-posts WM_QUIT so the outer app loop shuts down cleanly.
                unsafe { PostQuitMessage(msg.wParam as i32) };
                return WinRtPreviewOutcome::Completed(cancelled_answer());
            }
            // SAFETY: Dispatches the retrieved Win32 message.
            unsafe {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }

        let wait_handle = wake_arc.raw();
        // SAFETY: Waits until either `wake_arc` is signaled by a WinRT callback
        // or new Win32 messages arrive on the UI thread queue.
        unsafe {
            MsgWaitForMultipleObjects(1, &wait_handle, 0, 250, QS_ALLINPUT);
        }
    };

    let (pages_printed, copies, spool_error) = stats_arc
        .lock()
        .map(|g| (g.pages_printed, g.copies, g.spool_error))
        .unwrap_or((0, 1, None));

    WinRtPreviewOutcome::Completed(map_completion_to_answer(
        completion,
        pages_printed,
        copies,
        job.pages.len() as u32,
        spool_error,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::print::{PreparedPage, PrintOptions, ThemeMode, ok_answer, spool_failed_answer};
    use host_desktop::print_layout::{MarginsDip, PrintQuality, ScaleMode, compute_page_layout};

    #[test]
    fn preview_page_number_resolves_application_defined_and_bounds() {
        assert_eq!(resolve_preview_page_number(1, 1, 3), Some(1));
        assert_eq!(resolve_preview_page_number(3, 1, 3), Some(3));
        assert_eq!(
            resolve_preview_page_number(JOB_PAGE_APPLICATION_DEFINED, 2, 3),
            Some(2)
        );
        assert_eq!(
            resolve_preview_page_number(
                JOB_PAGE_APPLICATION_DEFINED,
                JOB_PAGE_APPLICATION_DEFINED,
                3
            ),
            Some(1)
        );
        assert_eq!(
            resolve_preview_page_number(JOB_PAGE_APPLICATION_DEFINED, 99, 3),
            Some(3)
        );
        assert_eq!(resolve_preview_page_number(0, 1, 3), None);
        assert_eq!(resolve_preview_page_number(4, 1, 3), None);
        assert_eq!(resolve_preview_page_number(1, 1, 0), None);
    }

    #[test]
    fn orientation_follows_winrt_page_size_with_square_fallback() {
        assert_eq!(
            orientation_from_page_size(816.0, 1056.0, Orientation::Landscape),
            Orientation::Portrait
        );
        assert_eq!(
            orientation_from_page_size(1056.0, 816.0, Orientation::Portrait),
            Orientation::Landscape
        );
        assert_eq!(
            orientation_from_page_size(500.0, 500.0, Orientation::Landscape),
            Orientation::Landscape
        );
        assert_eq!(
            orientation_from_page_size(0.0, 0.0, Orientation::Portrait),
            Orientation::Portrait
        );
    }

    #[test]
    fn preview_surface_spec_preserves_paper_aspect_and_clamps_bounds() {
        // US Letter Portrait (816x1056 DIP) into a 408x528 preview pane -> 48 DPI -> 408x528 px.
        let (w, h, dpi) = compute_preview_surface_spec((816.0, 1056.0), (408.0, 528.0));
        assert!((dpi - 48.0).abs() < 0.01);
        assert_eq!((w, h), (408, 528));

        // High-res preview pane caps DPI at 192 and preserves aspect ratio.
        let (w_hi, h_hi, dpi_hi) =
            compute_preview_surface_spec((816.0, 1056.0), (4000.0, 4000.0));
        assert!(dpi_hi <= MAX_PREVIEW_DPI);
        assert!(w_hi <= MAX_PREVIEW_TEXTURE_DIM && h_hi <= MAX_PREVIEW_TEXTURE_DIM);
        let paper_ratio = 816.0f32 / 1056.0f32;
        let tex_ratio = w_hi as f32 / h_hi as f32;
        assert!(
            (paper_ratio - tex_ratio).abs() < 0.01,
            "aspect mismatch: paper={paper_ratio} tex={tex_ratio}"
        );
    }

    #[test]
    fn metrics_from_page_description_builds_valid_layout_for_portrait_and_landscape() {
        let portrait = default_page_description(Orientation::Portrait, 300);
        let pm = metrics_from_page_description(&portrait, None);
        assert_eq!(pm.dpi_x, 300);
        assert_eq!(pm.dpi_y, 300);
        assert!(pm.physical_height_px > pm.physical_width_px);
        let layout = compute_page_layout(
            &pm,
            (720.0, 260.0),
            Orientation::Portrait,
            MarginsDip::uniform(36.0),
            ScaleMode::FitToPage,
            PrintQuality::Standard,
        )
        .expect("valid portrait preview layout");
        assert!(layout.target_width_px > 0 && layout.target_height_px > 0);

        let landscape = default_page_description(Orientation::Landscape, 150);
        let lm = metrics_from_page_description(&landscape, Some((96, 96)));
        assert_eq!(lm.dpi_x, 96);
        assert!(lm.physical_width_px > lm.physical_height_px);
        let l_layout = compute_page_layout(
            &lm,
            (720.0, 260.0),
            Orientation::Landscape,
            MarginsDip::uniform(36.0),
            ScaleMode::FitToPage,
            PrintQuality::Draft,
        )
        .expect("valid landscape preview layout");
        assert!(l_layout.printable_rect_dip.width > l_layout.printable_rect_dip.height);
    }

    #[test]
    fn completion_mapping_matches_print_wire_contract() {
        assert_eq!(
            map_completion_to_answer(PrintTaskCompletion::Submitted, 3, 2, 3, None),
            ok_answer(3, 2)
        );
        assert_eq!(
            map_completion_to_answer(PrintTaskCompletion::Submitted, 0, 1, 2, None),
            ok_answer(2, 1)
        );
        assert_eq!(
            map_completion_to_answer(PrintTaskCompletion::Submitted, 0, 1, 2, Some(1801)),
            spool_failed_answer(1801)
        );
        assert_eq!(
            map_completion_to_answer(PrintTaskCompletion::Canceled, 0, 1, 2, None),
            cancelled_answer()
        );
        assert_eq!(
            map_completion_to_answer(PrintTaskCompletion::Abandoned, 0, 1, 2, None),
            cancelled_answer()
        );
        assert_eq!(
            map_completion_to_answer(PrintTaskCompletion::Failed, 0, 1, 2, Some(5)),
            spool_failed_answer(5)
        );
    }

    #[test]
    fn null_owner_hwnd_falls_back_to_direct_dialog() {
        let job = PreparedPrintJob {
            options: PrintOptions {
                doc_name: "Fallback Test".to_owned(),
                orientation: Orientation::Portrait,
                scale: ScaleMode::FitToPage,
                quality: PrintQuality::Draft,
                margins: MarginsDip::uniform(36.0),
                theme: ThemeMode::LightPaper,
            },
            pages: vec![PreparedPage::RasterRgba {
                width: 2,
                height: 2,
                rgba: vec![255; 16],
            }],
            single_scene: true,
            dialog: crate::print::DialogMode::NativePreview,
        };
        assert_eq!(
            run_native_print_preview(null_mut(), &job),
            WinRtPreviewOutcome::FallbackToDirectDialog
        );
    }
}
