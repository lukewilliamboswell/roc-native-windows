//! Premultiplied DirectComposition + `vello_cpu` presenter with dynamic DLL
//! loading (zero static `d3d11.dll`/`dxgi.dll`/`dcomp.dll` imports, preserving
//! D11 feature gating) and GDI `SetDIBitsToDevice` software fallback.

use std::cell::RefCell;
use std::collections::HashSet;
use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::OnceLock;

#[cfg(test)]
use host_scene::RenderedFrame;
use host_scene::{DamageRender, PixelRect, Scene, SceneRenderer, flip_upload_rects};
use windows::Win32::Foundation::{HMODULE, HWND as WinRsHwnd, RECT};
use windows::Win32::Graphics::Direct3D::{
    D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP, D3D_FEATURE_LEVEL,
    D3D_FEATURE_LEVEL_11_0,
};
use windows::Win32::Graphics::Direct3D11::{
    D3D11_BOX, D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_CREATE_DEVICE_FLAG, D3D11_SDK_VERSION,
    ID3D11Device, ID3D11DeviceContext, ID3D11RenderTargetView, ID3D11Texture2D,
};
use windows::Win32::Graphics::DirectComposition::{
    IDCompositionDevice, IDCompositionTarget, IDCompositionVisual,
};
use windows::Win32::Graphics::Dxgi::Common::{
    DXGI_ALPHA_MODE_PREMULTIPLIED, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC,
};
use windows::Win32::Graphics::Dxgi::{
    DXGI_PRESENT, DXGI_PRESENT_PARAMETERS, DXGI_SCALING_STRETCH, DXGI_SWAP_CHAIN_DESC1,
    DXGI_SWAP_CHAIN_FLAG, DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL, DXGI_USAGE_RENDER_TARGET_OUTPUT,
    IDXGIDevice, IDXGIFactory2, IDXGISwapChain1,
};
use windows_core::{GUID, HRESULT, Interface};
use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::Graphics::Dwm::DwmFlush;
use windows_sys::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, DIB_RGB_COLORS, GetDC, HDC, ReleaseDC, SRCCOPY,
    SetDIBitsToDevice, StretchDIBits, WindowFromDC,
};
use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows_sys::Win32::UI::WindowsAndMessaging::IsWindowVisible;
use windows_sys::core::w;

use crate::Result;
use crate::theme::ground::ChildBackdrop;
use crate::work::{self, Op, Span};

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

type DCompositionCreateDeviceFn = unsafe extern "system" fn(
    dxgi_device: *mut c_void,
    iid: *const GUID,
    dcomposition_device: *mut *mut c_void,
) -> HRESULT;

struct CompDlls {
    d3d11_create_device: D3D11CreateDeviceFn,
    dcomp_create_device: DCompositionCreateDeviceFn,
}

// SAFETY: Resolved function pointers live in process-lifetime system DLLs.
unsafe impl Send for CompDlls {}
// SAFETY: Function pointers are immutable and thread-safe to read.
unsafe impl Sync for CompDlls {}

static COMP_DLLS: OnceLock<Option<CompDlls>> = OnceLock::new();

fn load_comp_dlls() -> Option<&'static CompDlls> {
    COMP_DLLS
        .get_or_init(|| {
            // SAFETY: Dynamically loading `d3d11.dll` and `dcomp.dll` avoids static
            // PE imports (preserving D11 checks) and degrades cleanly on systems
            // without DirectComposition. Modules stay loaded for process lifetime.
            unsafe {
                let d3d11 = LoadLibraryW(w!("d3d11.dll"));
                if d3d11.is_null() {
                    return None;
                }
                let dcomp = LoadLibraryW(w!("dcomp.dll"));
                if dcomp.is_null() {
                    return None;
                }
                let create_device = GetProcAddress(d3d11, c"D3D11CreateDevice".as_ptr().cast())?;
                let create_dcomp =
                    GetProcAddress(dcomp, c"DCompositionCreateDevice".as_ptr().cast())?;
                Some(CompDlls {
                    d3d11_create_device: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        D3D11CreateDeviceFn,
                    >(create_device),
                    dcomp_create_device: std::mem::transmute::<
                        unsafe extern "system" fn() -> isize,
                        DCompositionCreateDeviceFn,
                    >(create_dcomp),
                })
            }
        })
        .as_ref()
}

/// Per-UI-thread D3D11 + DXGI + DirectComposition device bundle shared across
/// all `DirectCompSurface` instances on the same thread. Sharing a single
/// device pair avoids allocating ~5-8 MiB of driver heap per `Control::Scene`
/// HWND and follows DirectComposition's recommended one-device-per-thread model.
#[derive(Clone)]
struct SharedDCompDevice {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    factory: IDXGIFactory2,
    dcomp: IDCompositionDevice,
}

thread_local! {
    static SHARED_DCOMP: RefCell<Option<SharedDCompDevice>> = const { RefCell::new(None) };
    /// Top-level HWNDs currently inside an interactive `WM_ENTERSIZEMOVE`..`WM_EXITSIZEMOVE`
    /// drag-resize loop. While active, `DirectCompSurface` keeps swap-chain
    /// dimensions monotonic (`>= (w, h)`) so shrinking never commits a smaller
    /// visual before DWM latches the shrunk HWND bounds.
    static INTERACTIVE_SIZING: RefCell<HashSet<usize>> = RefCell::new(HashSet::new());
}

fn create_shared_dcomp() -> Option<SharedDCompDevice> {
    let _span = work::span(Span::D3d11Init);
    let dlls = load_comp_dlls()?;
    let (device, context) = create_d3d11_device(dlls, D3D_DRIVER_TYPE_HARDWARE)
        .or_else(|| create_d3d11_device(dlls, D3D_DRIVER_TYPE_WARP))?;

    let dxgi_device: IDXGIDevice = device.cast().ok()?;
    // SAFETY: COM calls on valid thread-owned DXGI/DirectComposition interfaces.
    unsafe {
        let adapter = dxgi_device.GetAdapter().ok()?;
        let factory: IDXGIFactory2 = adapter.GetParent().ok()?;

        let mut dcomp_raw: *mut c_void = null_mut();
        let hr = (dlls.dcomp_create_device)(
            dxgi_device.as_raw(),
            &IDCompositionDevice::IID,
            &mut dcomp_raw,
        );
        if hr.is_err() || dcomp_raw.is_null() {
            return None;
        }
        let dcomp = IDCompositionDevice::from_raw(dcomp_raw);
        Some(SharedDCompDevice {
            device,
            context,
            factory,
            dcomp,
        })
    }
}

fn acquire_shared_dcomp() -> Option<SharedDCompDevice> {
    SHARED_DCOMP.with(|slot| {
        let mut slot = slot.borrow_mut();
        if let Some(existing) = slot.as_ref() {
            // SAFETY: COM call on thread-owned D3D11 device; `S_OK` means live.
            let alive = unsafe { existing.device.GetDeviceRemovedReason().is_ok() };
            if alive {
                return Some(existing.clone());
            }
            *slot = None;
        }
        let created = create_shared_dcomp()?;
        *slot = Some(created.clone());
        Some(created)
    })
}

pub(crate) fn video_devices() -> Option<(ID3D11Device, IDCompositionDevice)> {
    let shared = acquire_shared_dcomp()?;
    Some((shared.device, shared.dcomp))
}

pub(crate) fn reset_shared_dcomp() {
    SHARED_DCOMP.with(|slot| {
        *slot.borrow_mut() = None;
    });
}

/// Probe whether DirectComposition + D3D11 can be created on this UI thread.
///
/// Called before `CreateWindowExW` so DirectComposition top-level windows can
/// set `WS_EX_NOREDIRECTIONBITMAP`, eliminating the opaque GDI redirection
/// bitmap that otherwise blocks DWM Mica/MicaAlt/Acrylic and flashes white on
/// resize.
pub(crate) fn dcomp_available() -> bool {
    acquire_shared_dcomp().is_some()
}

/// Track whether `hwnd` is inside an interactive `WM_ENTERSIZEMOVE`..`WM_EXITSIZEMOVE`
/// drag-resize loop. Returns `true` when the tracked state changed.
pub(crate) fn set_interactive_sizing(hwnd: HWND, active: bool) -> bool {
    if hwnd.is_null() {
        return false;
    }
    INTERACTIVE_SIZING.with(|set| {
        let mut set = set.borrow_mut();
        if active {
            set.insert(hwnd as usize)
        } else {
            set.remove(&(hwnd as usize))
        }
    })
}

fn is_interactive_sizing(hwnd: HWND) -> bool {
    if hwnd.is_null() {
        return false;
    }
    INTERACTIVE_SIZING.with(|set| set.borrow().contains(&(hwnd as usize)))
}

/// Normalized `[R, G, B, A]` clear color for the unused L-strip when holding
/// an oversized swap chain during interactive drag-shrink.
fn dcomp_clear_rgba(hwnd: HWND, opaque_backdrop: Option<[u8; 3]>) -> [f32; 4] {
    let is_system_material =
        crate::theme::ground::current(hwnd).is_some_and(|(material, _)| material.system());
    if is_system_material {
        return [0.0, 0.0, 0.0, 0.0];
    }
    match opaque_backdrop {
        Some([b, g, r]) => [
            f32::from(r) / 255.0,
            f32::from(g) / 255.0,
            f32::from(b) / 255.0,
            1.0,
        ],
        None => [0.0, 0.0, 0.0, 0.0],
    }
}

struct DirectCompSurface {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    dcomp: IDCompositionDevice,
    _target: IDCompositionTarget,
    visual: IDCompositionVisual,
    children: std::collections::HashMap<host_scene::NodeId, Child>,
    swap_chain: IDXGISwapChain1,
    width: u32,
    height: u32,
    /// Rectangles changed by the previous present: the flip-model back
    /// buffer still lacks them.
    prev_dirty: Vec<PixelRect>,
    /// The back buffers hold no frame yet (new or resized swap chain).
    needs_full: bool,
}

struct Child {
    visual: IDCompositionVisual,
    chain: windows_core::IUnknown,
    bounds: [i32; 6],
}

impl DirectCompSurface {
    fn create(hwnd: HWND, width: u32, height: u32) -> Option<Self> {
        let _span = work::span(Span::D3d11Init);
        let shared = acquire_shared_dcomp()?;
        let w = width.max(1);
        let h = height.max(1);

        // SAFETY: COM calls on valid thread-owned DXGI/DirectComposition interfaces.
        unsafe {
            let desc = DXGI_SWAP_CHAIN_DESC1 {
                Width: w,
                Height: h,
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                Stereo: false.into(),
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                BufferCount: 2,
                Scaling: DXGI_SCALING_STRETCH,
                SwapEffect: DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL,
                AlphaMode: DXGI_ALPHA_MODE_PREMULTIPLIED,
                Flags: 0,
            };
            let swap_chain = shared
                .factory
                .CreateSwapChainForComposition(&shared.device, &desc, None)
                .ok()?;

            let target = shared
                .dcomp
                .CreateTargetForHwnd(WinRsHwnd(hwnd), true)
                .ok()?;
            let visual = shared.dcomp.CreateVisual().ok()?;
            visual.SetContent(&swap_chain).ok()?;
            target.SetRoot(&visual).ok()?;
            shared.dcomp.Commit().ok()?;

            Some(Self {
                device: shared.device,
                context: shared.context,
                dcomp: shared.dcomp,
                _target: target,
                visual,
                children: Default::default(),
                swap_chain,
                width: w,
                height: h,
                prev_dirty: Vec::new(),
                needs_full: true,
            })
        }
    }

    fn is_device_lost(&self) -> bool {
        // SAFETY: COM call on thread-owned D3D11 device.
        unsafe { self.device.GetDeviceRemovedReason().is_err() }
    }

    /// Upload the changed parts of `pixels` (a `w * h` BGRA frame) and
    /// present them. Returns the bytes uploaded, or `None` on failure.
    fn present(
        &mut self,
        hwnd: HWND,
        w: u32,
        h: u32,
        pixels: &[u8],
        damage: &DamageRender,
        clear_rgba: [f32; 4],
    ) -> Option<u64> {
        let w = w.max(1);
        let h = h.max(1);
        let expected_len = (w as usize)
            .checked_mul(h as usize)
            .and_then(|p| p.checked_mul(4));
        if expected_len != Some(pixels.len()) {
            return None;
        }
        let interactive = is_interactive_sizing(hwnd);
        let target_w = if interactive { w.max(self.width) } else { w };
        let target_h = if interactive { h.max(self.height) } else { h };
        let shrinking = target_w < self.width || target_h < self.height;

        // SAFETY: Swap chain and device context belong to this UI thread; pixel
        // buffer length was verified to match `w * h * 4` bytes, and every
        // upload box lies inside `[0..w, 0..h] <= [0..target_w, 0..target_h]`.
        unsafe {
            if self.width != target_w || self.height != target_h {
                if shrinking && !hwnd.is_null() && IsWindowVisible(hwnd) != 0 {
                    let _ = DwmFlush();
                }
                self.swap_chain
                    .ResizeBuffers(
                        2,
                        target_w,
                        target_h,
                        DXGI_FORMAT_B8G8R8A8_UNORM,
                        DXGI_SWAP_CHAIN_FLAG(0),
                    )
                    .ok()?;
                self.width = target_w;
                self.height = target_h;
                self.needs_full = true;
            }
            let oversized = self.width > w || self.height > h;
            if !oversized && damage.dirty.is_empty() && !self.needs_full {
                return Some(0);
            }
            let backbuffer = self.swap_chain.GetBuffer::<ID3D11Texture2D>(0).ok()?;
            let stride = w * 4;
            let uploaded = if oversized {
                let mut rtv: Option<ID3D11RenderTargetView> = None;
                if self
                    .device
                    .CreateRenderTargetView(&backbuffer, None, Some(&mut rtv))
                    .is_ok()
                    && let Some(rtv) = rtv
                {
                    self.context.ClearRenderTargetView(&rtv, &clear_rgba);
                }
                let target = D3D11_BOX {
                    left: 0,
                    top: 0,
                    front: 0,
                    right: w,
                    bottom: h,
                    back: 1,
                };
                self.context.UpdateSubresource(
                    &backbuffer,
                    0,
                    Some(&target),
                    pixels.as_ptr().cast(),
                    stride,
                    0,
                );
                self.swap_chain.Present(0, DXGI_PRESENT(0)).ok().ok()?;
                self.prev_dirty.clear();
                self.needs_full = true;
                u64::from(stride) * u64::from(h)
            } else {
                let bytes = match flip_upload_rects(damage, &self.prev_dirty, self.needs_full, w, h)
                {
                    None => {
                        self.context.UpdateSubresource(
                            &backbuffer,
                            0,
                            None,
                            pixels.as_ptr().cast(),
                            stride,
                            0,
                        );
                        self.swap_chain.Present(0, DXGI_PRESENT(0)).ok().ok()?;
                        self.prev_dirty = vec![PixelRect { x: 0, y: 0, w, h }];
                        u64::from(stride) * u64::from(h)
                    }
                    Some(uploads) => {
                        let mut bytes = 0;
                        for rect in &uploads {
                            let target = D3D11_BOX {
                                left: rect.x,
                                top: rect.y,
                                front: 0,
                                right: rect.x + rect.w,
                                bottom: rect.y + rect.h,
                                back: 1,
                            };
                            let origin = (rect.y as usize * w as usize + rect.x as usize) * 4;
                            self.context.UpdateSubresource(
                                &backbuffer,
                                0,
                                Some(&target),
                                pixels[origin..].as_ptr().cast(),
                                stride,
                                0,
                            );
                            bytes += rect.area() * 4;
                        }
                        let mut dirty: Vec<RECT> = damage
                            .dirty
                            .iter()
                            .map(|r| RECT {
                                left: r.x as i32,
                                top: r.y as i32,
                                right: (r.x + r.w) as i32,
                                bottom: (r.y + r.h) as i32,
                            })
                            .collect();
                        let params = DXGI_PRESENT_PARAMETERS {
                            DirtyRectsCount: dirty.len() as u32,
                            pDirtyRects: dirty.as_mut_ptr(),
                            pScrollRect: null_mut(),
                            pScrollOffset: null_mut(),
                        };
                        self.swap_chain
                            .Present1(0, DXGI_PRESENT(0), &params)
                            .ok()
                            .ok()?;
                        self.prev_dirty.clone_from(&damage.dirty);
                        bytes
                    }
                };
                self.needs_full = false;
                bytes
            };
            self.dcomp.Commit().ok()?;
            Some(uploaded)
        }
    }
}

fn create_d3d11_device(
    dlls: &CompDlls,
    driver: D3D_DRIVER_TYPE,
) -> Option<(ID3D11Device, ID3D11DeviceContext)> {
    let feature_levels = [D3D_FEATURE_LEVEL_11_0];
    let mut device_raw: *mut c_void = null_mut();
    let mut context_raw: *mut c_void = null_mut();
    // SAFETY: `D3D11CreateDevice` writes valid COM pointers on S_OK.
    unsafe {
        let hr = (dlls.d3d11_create_device)(
            null_mut(),
            driver,
            HMODULE::default(),
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            feature_levels.as_ptr(),
            feature_levels.len() as u32,
            D3D11_SDK_VERSION,
            &mut device_raw,
            null_mut(),
            &mut context_raw,
        );
        if hr.is_err() || device_raw.is_null() || context_raw.is_null() {
            return None;
        }
        Some((
            ID3D11Device::from_raw(device_raw),
            ID3D11DeviceContext::from_raw(context_raw),
        ))
    }
}

/// Premultiplied `vello_cpu` + DirectComposition presenter with GDI fallback
/// and deterministic offscreen capture.
pub(crate) struct Compositor {
    renderer: SceneRenderer,
    dcomp: Option<DirectCompSurface>,
    dcomp_attempted: bool,
    use_dcomp: bool,
    last_hwnd: HWND,
    bottom_inset_px: u32,
    opaque_backdrop: Option<[u8; 3]>,
    force_full_upload: bool,
    blit_scratch: Vec<u8>,
}

impl Compositor {
    pub(super) fn sync_children(
        &mut self,
        layers: &[(host_scene::NodeId, windows_core::IUnknown, [i32; 6])],
    ) -> windows_core::Result<()> {
        let Some(surface) = self.dcomp.as_mut() else {
            return Ok(());
        };
        // SAFETY: Visuals and their parent stay on the UI thread. The producer
        // may present to the chain but never changes these visual bindings.
        unsafe {
            let before = surface.children.len();
            surface.children.retain(|id, child| {
                if layers.iter().any(|(key, _, _)| key == id) {
                    return true;
                }
                let _ = surface.visual.RemoveVisual(&child.visual);
                false
            });
            let mut changed = before != surface.children.len();
            for (id, chain, bounds) in layers {
                if let Some(child) = surface.children.get(id)
                    && child.bounds == *bounds
                    && child.chain == *chain
                {
                    continue;
                }
                let visual = if let Some(child) = surface.children.get(id) {
                    child.visual.clone()
                } else {
                    let child = surface.dcomp.CreateVisual()?;
                    surface
                        .visual
                        .AddVisual(&child, true, None::<&IDCompositionVisual>)?;
                    child
                };
                let [x, y, left, top, right, bottom] = *bounds;
                visual.SetContent(chain)?;
                visual.SetOffsetX2(x as f32)?;
                visual.SetOffsetY2(y as f32)?;
                visual.SetClip2(&windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F {
                    left: (left - x) as f32,
                    top: (top - y) as f32,
                    right: (right - x) as f32,
                    bottom: (bottom - y) as f32,
                })?;
                surface.children.insert(
                    *id,
                    Child {
                        visual,
                        chain: chain.clone(),
                        bounds: *bounds,
                    },
                );
                changed = true;
            }
            if changed {
                surface.dcomp.Commit()?;
            }
        }
        Ok(())
    }

    /// Create a compositor targeting `hwnd`.
    ///
    /// When `allow_dcomp` is `true`, DirectComposition is initialized lazily on
    /// first present over `hwnd` (with automatic GDI fallback if unavailable).
    /// Set `allow_dcomp = false` for embedded child HWNDs or pure GDI testing.
    pub(crate) fn new(allow_dcomp: bool) -> Self {
        Self {
            renderer: SceneRenderer::new(1, 1),
            dcomp: None,
            dcomp_attempted: false,
            use_dcomp: allow_dcomp,
            last_hwnd: null_mut(),
            bottom_inset_px: 0,
            opaque_backdrop: None,
            force_full_upload: false,
            blit_scratch: Vec::new(),
        }
    }

    /// Update the solid BGR backdrop color used to composite solid-backdrop
    /// windows and modal dialogs (when no DWM or baked shader ground is active).
    pub(crate) fn set_opaque_backdrop(&mut self, backdrop: Option<[u8; 3]>) {
        if self.opaque_backdrop != backdrop {
            self.opaque_backdrop = backdrop;
            self.force_full_upload = true;
            if let Some(surface) = &mut self.dcomp {
                surface.needs_full = true;
            }
        }
    }

    /// Record the owning HWND so offscreen captures (`capture_bgra`) can
    /// resolve baked window shader backdrops even before the first `present`.
    pub(crate) fn set_hwnd(&mut self, hwnd: HWND) {
        if !hwnd.is_null() {
            self.last_hwnd = hwnd;
        }
    }

    /// Reserve `inset_px` physical pixels at the bottom of the client area
    /// (for a native `StatusBar`) so the composited surface never overlaps it.
    pub(crate) fn set_bottom_inset_px(&mut self, inset_px: u32) {
        if self.bottom_inset_px != inset_px {
            self.bottom_inset_px = inset_px;
            self.force_full_upload = true;
            if let Some(surface) = &mut self.dcomp {
                surface.needs_full = true;
            }
        }
    }

    /// Currently reserved bottom inset in physical pixels.
    pub(crate) fn bottom_inset_px(&self) -> u32 {
        self.bottom_inset_px
    }

    /// Mark the window backdrop as changed (for example when a shader backdrop
    /// finishes baking or material changes) so the next present uploads a full
    /// composited frame even if scene node damage is empty.
    pub(crate) fn invalidate_backdrop(&mut self) {
        self.force_full_upload = true;
        if let Some(surface) = &mut self.dcomp {
            surface.needs_full = true;
        }
    }

    /// True if DirectComposition is currently active on this compositor.
    pub(crate) fn is_direct_composition(&self) -> bool {
        self.dcomp.is_some()
    }

    fn resolve_hwnd(&mut self, hdc: HDC) -> HWND {
        if !self.last_hwnd.is_null() {
            return self.last_hwnd;
        }
        // SAFETY: `WindowFromDC` only inspects `hdc` and returns null for
        // memory DCs (such as `WM_PRINTCLIENT` capture scratch DCs).
        let hwnd = unsafe { WindowFromDC(hdc) };
        if !hwnd.is_null() {
            self.last_hwnd = hwnd;
        }
        hwnd
    }

    /// Render `scene` at physical pixel dimensions `(width_px, height_px)` and
    /// DPI `scale`, then present to `hwnd` via DirectComposition (premultiplied
    /// alpha over Mica/Acrylic/Shader) or GDI fallback.
    pub(crate) fn present(
        &mut self,
        hwnd: HWND,
        scene: &mut Scene,
        width_px: u32,
        height_px: u32,
        scale: f32,
    ) -> Result<()> {
        if !hwnd.is_null() {
            self.last_hwnd = hwnd;
        }
        let eff_height_px = height_px.saturating_sub(self.bottom_inset_px);
        if width_px == 0 || eff_height_px == 0 {
            return Ok(());
        }
        let scale = scale.max(0.25);
        let logical_w = (width_px as f32) / scale;
        let logical_h = (eff_height_px as f32) / scale;
        scene.layout(logical_w, logical_h, scale);

        let w = width_px.min(u32::from(u16::MAX)) as u16;
        let h = eff_height_px.min(u32::from(u16::MAX)) as u16;
        let damage = self.render_damage(scene, w, h);

        if self.use_dcomp && !self.dcomp_attempted && !hwnd.is_null() {
            self.dcomp_attempted = true;
            self.dcomp = DirectCompSurface::create(hwnd, u32::from(w), u32::from(h));
        }

        let Some((fw, fh, pixels)) = self.renderer.bgra_frame() else {
            scene.clear_damage();
            return Ok(());
        };
        if self.force_full_upload
            && let Some(surface) = &mut self.dcomp
        {
            surface.needs_full = true;
        }
        let uploaded = {
            let _span = work::span(Span::SceneUpload);
            if let Some(surface) = self.dcomp.as_mut() {
                // Keep Mica/Acrylic transparent (`DXGI_ALPHA_MODE_PREMULTIPLIED`
                // over DWM). Composite when `Material::Shader` has baked window
                // pixels ready in `theme::ground`, or whenever no DWM system
                // material is active (solid windows, modal dialogs, and
                // `Material::Shader` before its first bake completes) over
                // `opaque_backdrop`.
                let upload_pixels = resolve_dcomp_upload_pixels(
                    hwnd,
                    fw,
                    fh,
                    pixels,
                    self.opaque_backdrop,
                    &mut self.blit_scratch,
                );
                let clear_rgba = dcomp_clear_rgba(hwnd, self.opaque_backdrop);
                surface.present(hwnd, fw, fh, upload_pixels, &damage, clear_rgba)
            } else {
                None
            }
        };

        if let Some(bytes) = uploaded {
            work::add(Op::SceneUpload, bytes);
        } else if !hwnd.is_null() {
            // If DirectComposition lost device or failed, drop it (clearing the
            // shared thread-local device if removed) and blit via GDI.
            if let Some(surface) = self.dcomp.take()
                && surface.is_device_lost()
            {
                reset_shared_dcomp();
            }
            // SAFETY: `hwnd` is a live window on this UI thread.
            let hdc = unsafe { GetDC(hwnd) };
            if !hdc.is_null() {
                blit_premul_to_dc(
                    hdc,
                    hwnd,
                    fw,
                    fh,
                    pixels,
                    self.opaque_backdrop,
                    &mut self.blit_scratch,
                );
                work::add(Op::SceneUpload, u64::from(fw) * u64::from(fh) * 4);
                // SAFETY: Matches the `GetDC` call above.
                unsafe { ReleaseDC(hwnd, hdc) };
            }
        }

        self.force_full_upload = false;
        scene.clear_damage();
        Ok(())
    }

    /// Bring the retained frame up to date, rasterizing only the damage.
    fn render_damage(&mut self, scene: &mut Scene, w: u16, h: u16) -> DamageRender {
        let _span = work::span(Span::SceneRaster);
        let damage = self.renderer.render_damage_bgra(scene, w, h);
        work::add(Op::SceneRaster, damage.rasterized_px);
        work::add(Op::LayerCacheHit, damage.layer_cache_hits);
        work::add(Op::LayerCacheMiss, damage.layer_cache_misses);
        work::add(Op::ExposedStripPx, damage.exposed_strip_px);
        damage
    }

    /// Paint the scene synchronously into `hdc` (used for `WM_PAINT` GDI fallback
    /// and `WM_PRINTCLIENT` on embedded child scene hosts).
    pub(crate) fn paint_to_dc(
        &mut self,
        hdc: HDC,
        scene: &mut Scene,
        width_px: u32,
        height_px: u32,
        scale: f32,
    ) {
        let eff_height_px = height_px.saturating_sub(self.bottom_inset_px);
        if hdc.is_null() || width_px == 0 || eff_height_px == 0 {
            return;
        }
        let hwnd = self.resolve_hwnd(hdc);
        let scale = scale.max(0.25);
        let logical_w = (width_px as f32) / scale;
        let logical_h = (eff_height_px as f32) / scale;
        scene.layout(logical_w, logical_h, scale);
        let w = width_px.min(u32::from(u16::MAX)) as u16;
        let h = eff_height_px.min(u32::from(u16::MAX)) as u16;
        self.render_damage(scene, w, h);
        if let Some((fw, fh, pixels)) = self.renderer.bgra_frame() {
            blit_premul_to_dc(
                hdc,
                hwnd,
                fw,
                fh,
                pixels,
                self.opaque_backdrop,
                &mut self.blit_scratch,
            );
        }
        self.force_full_upload = false;
        scene.clear_damage();
    }

    /// Blit the most recently rendered frame to `hdc` without re-rasterizing if
    /// its dimensions already match.
    pub(crate) fn paint_cached_or_render(
        &mut self,
        hdc: HDC,
        scene: &mut Scene,
        width_px: u32,
        height_px: u32,
        scale: f32,
    ) {
        let eff_height_px = height_px.saturating_sub(self.bottom_inset_px);
        if eff_height_px == 0 {
            return;
        }
        if !scene.damage().is_dirty()
            && !self.force_full_upload
            && self
                .renderer
                .bgra_frame()
                .is_some_and(|(fw, fh, _)| fw == width_px && fh == eff_height_px)
        {
            let hwnd = self.resolve_hwnd(hdc);
            if let Some((fw, fh, pixels)) = self.renderer.bgra_frame() {
                blit_premul_to_dc(
                    hdc,
                    hwnd,
                    fw,
                    fh,
                    pixels,
                    self.opaque_backdrop,
                    &mut self.blit_scratch,
                );
            }
            return;
        }
        self.paint_to_dc(hdc, scene, width_px, height_px, scale);
    }

    /// Deterministic offscreen `vello_cpu` BGRA8 capture for spec screenshots and
    /// GIF recording (bypasses `WM_PRINT` + `LWA_COLORKEY` completely).
    pub(crate) fn capture_bgra(
        &mut self,
        scene: &mut Scene,
        width_px: u32,
        height_px: u32,
        scale: f32,
        opaque_backdrop: Option<[u8; 3]>,
    ) -> Result<(u32, u32, Vec<u8>)> {
        let w = u16::try_from(width_px)
            .ok()
            .filter(|&v| v > 0)
            .ok_or("invalid capture width")?;
        let total_h = u16::try_from(height_px)
            .ok()
            .filter(|&v| v > 0)
            .ok_or("invalid capture height")?;
        let eff_h = height_px
            .saturating_sub(self.bottom_inset_px)
            .max(1)
            .min(height_px) as u16;
        let scale = scale.max(0.25);
        scene.layout(f32::from(w) / scale, f32::from(eff_h) / scale, scale);
        let mut frame = self.renderer.render_bgra_premul(scene, w, eff_h);

        // When `Material::Shader` is active and baked pixels exist for this
        // window, composite the premultiplied scene over the baked shader
        // backdrop. Otherwise fall back to the deterministic opaque Fluent tone
        // so Mica/Acrylic areas capture cleanly.
        if let Some(shader_bg) = window_shader_backdrop(self.last_hwnd, frame.width, frame.height)
            && composite_premul_over_backdrop(
                frame.width,
                frame.height,
                &frame.pixels,
                &shader_bg,
                &mut self.blit_scratch,
            )
        {
            frame.pixels.clear();
            frame.pixels.extend_from_slice(&self.blit_scratch);
        } else if let Some([bg_b, bg_g, bg_r]) = opaque_backdrop {
            for px in frame.pixels.as_chunks_mut::<4>().0 {
                let a = u16::from(px[3]);
                let inv_a = 255 - a;
                px[0] = (u16::from(px[0]) + (u16::from(bg_b) * inv_a + 127) / 255).min(255) as u8;
                px[1] = (u16::from(px[1]) + (u16::from(bg_g) * inv_a + 127) / 255).min(255) as u8;
                px[2] = (u16::from(px[2]) + (u16::from(bg_r) * inv_a + 127) / 255).min(255) as u8;
                px[3] = 255;
            }
        }

        if eff_h < total_h {
            let pad_rows = usize::from(total_h - eff_h);
            let pad_px = pad_rows * usize::from(w);
            let [bg_b, bg_g, bg_r] = opaque_backdrop.unwrap_or([0, 0, 0]);
            frame.pixels.reserve(pad_px * 4);
            for _ in 0..pad_px {
                frame.pixels.extend_from_slice(&[bg_b, bg_g, bg_r, 255]);
            }
        }

        Ok((u32::from(w), u32::from(total_h), frame.pixels))
    }

    /// Deterministic offscreen `vello_cpu` premultiplied RGBA8 capture.
    #[cfg(test)]
    pub(crate) fn capture_rgba(
        &mut self,
        scene: &mut Scene,
        width_px: u32,
        height_px: u32,
        scale: f32,
    ) -> Result<RenderedFrame> {
        let w = u16::try_from(width_px)
            .ok()
            .filter(|&v| v > 0)
            .ok_or("invalid capture width")?;
        let h = u16::try_from(height_px)
            .ok()
            .filter(|&v| v > 0)
            .ok_or("invalid capture height")?;
        let scale = scale.max(0.25);
        scene.layout(f32::from(w) / scale, f32::from(h) / scale, scale);
        Ok(self.renderer.render_rgba(scene, w, h))
    }
}

/// Return the baked window shader backdrop for `hwnd` when `Material::Shader`
/// is active and baked pixels exist in `theme::ground`. Returns `None` for
/// Mica, MicaAlt, Acrylic, Solid, or before the first shader bake completes.
fn window_shader_backdrop(hwnd: HWND, width: u32, height: u32) -> Option<ChildBackdrop> {
    if hwnd.is_null() || width == 0 || height == 0 {
        return None;
    }
    let (material, key) = crate::theme::ground::current(hwnd)?;
    if material != crate::backdrop::Material::Shader {
        return None;
    }
    let rect = windows_sys::Win32::Foundation::RECT {
        left: 0,
        top: 0,
        right: i32::try_from(width).ok()?,
        bottom: i32::try_from(height).ok()?,
    };
    crate::theme::ground::backdrop_under(hwnd, rect, key).map(ChildBackdrop::Baked)
}

/// Composite premultiplied BGRA8 `premul_bgra` over `backdrop` using Porter-Duff
/// `src_over` into `dst` (opaque BGRA8 with `alpha = 255`) so `SetDIBitsToDevice`
/// preserves transparency, semi-transparent fills, and anti-aliased rounded
/// corners without importing `msimg32.dll`.
fn composite_premul_over_backdrop(
    width: u32,
    height: u32,
    premul_bgra: &[u8],
    backdrop: &ChildBackdrop,
    dst: &mut Vec<u8>,
) -> bool {
    let Some(pixel_count) = (width as usize).checked_mul(height as usize) else {
        return false;
    };
    let Some(byte_len) = pixel_count.checked_mul(4) else {
        return false;
    };
    if premul_bgra.len() != byte_len {
        return false;
    }
    match backdrop {
        ChildBackdrop::Baked(bg_u32) => {
            if bg_u32.len() != pixel_count {
                return false;
            }
            dst.resize(byte_len, 0);
            for ((out, fg), &bg_px) in dst
                .as_chunks_mut::<4>()
                .0
                .iter_mut()
                .zip(premul_bgra.as_chunks::<4>().0)
                .zip(bg_u32.iter())
            {
                let bg_b = (bg_px & 0xFF) as u8;
                let bg_g = ((bg_px >> 8) & 0xFF) as u8;
                let bg_r = ((bg_px >> 16) & 0xFF) as u8;
                let inv_a = 255 - u16::from(fg[3]);
                out[0] = (u16::from(fg[0]) + (u16::from(bg_b) * inv_a + 127) / 255).min(255) as u8;
                out[1] = (u16::from(fg[1]) + (u16::from(bg_g) * inv_a + 127) / 255).min(255) as u8;
                out[2] = (u16::from(fg[2]) + (u16::from(bg_r) * inv_a + 127) / 255).min(255) as u8;
                out[3] = 255;
            }
            true
        }
        ChildBackdrop::Solid([bg_b, bg_g, bg_r]) => {
            dst.resize(byte_len, 0);
            let bg_b = u16::from(*bg_b);
            let bg_g = u16::from(*bg_g);
            let bg_r = u16::from(*bg_r);
            for (out, fg) in dst
                .as_chunks_mut::<4>()
                .0
                .iter_mut()
                .zip(premul_bgra.as_chunks::<4>().0)
            {
                let inv_a = 255 - u16::from(fg[3]);
                out[0] = (u16::from(fg[0]) + (bg_b * inv_a + 127) / 255).min(255) as u8;
                out[1] = (u16::from(fg[1]) + (bg_g * inv_a + 127) / 255).min(255) as u8;
                out[2] = (u16::from(fg[2]) + (bg_r * inv_a + 127) / 255).min(255) as u8;
                out[3] = 255;
            }
            true
        }
    }
}

/// Choose the BGRA8 pixel buffer to upload to DirectComposition.
///
/// - When `Material::Shader` has baked window pixels ready in `theme::ground`,
///   composite premultiplied `pixels` over the baked shader backdrop.
/// - When no DWM system material (`Mica` / `MicaAlt` / `Acrylic`) is active
///   (solid-backdrop windows, modal dialogs, and `Material::Shader` before its
///   first bake completes) and `opaque_backdrop` is configured, composite
///   premultiplied `pixels` over `opaque_backdrop` so transparent areas never
///   flash white or expose an un-erased Win32 surface.
/// - When a DWM system material (`Mica` / `MicaAlt` / `Acrylic`) is active
///   (`material.system()`), return `pixels` unchanged so
///   `DXGI_ALPHA_MODE_PREMULTIPLIED` lets the DWM backdrop show through cleanly.
fn resolve_dcomp_upload_pixels<'a>(
    hwnd: HWND,
    fw: u32,
    fh: u32,
    pixels: &'a [u8],
    opaque_backdrop: Option<[u8; 3]>,
    scratch: &'a mut Vec<u8>,
) -> &'a [u8] {
    if let Some(shader_bg) = window_shader_backdrop(hwnd, fw, fh)
        && composite_premul_over_backdrop(fw, fh, pixels, &shader_bg, scratch)
    {
        return scratch.as_slice();
    }
    let is_system_material =
        crate::theme::ground::current(hwnd).is_some_and(|(material, _)| material.system());
    if !is_system_material
        && let Some(bgr) = opaque_backdrop
        && composite_premul_over_backdrop(fw, fh, pixels, &ChildBackdrop::Solid(bgr), scratch)
    {
        return scratch.as_slice();
    }
    pixels
}

/// Blit a premultiplied BGRA8 frame to `hdc`, first compositing over `hwnd`'s
/// resolved parent surface / baked shader / Mica key (or `opaque_backdrop`)
/// when available.
fn blit_premul_to_dc(
    hdc: HDC,
    hwnd: HWND,
    width: u32,
    height: u32,
    premul_bgra: &[u8],
    opaque_backdrop: Option<[u8; 3]>,
    scratch: &mut Vec<u8>,
) {
    let backdrop = (!hwnd.is_null())
        .then(|| crate::theme::ground::child_backdrop(hwnd, width, height))
        .flatten()
        .or_else(|| opaque_backdrop.map(ChildBackdrop::Solid));
    if let Some(backdrop) = backdrop
        && composite_premul_over_backdrop(width, height, premul_bgra, &backdrop, scratch)
    {
        blit_frame_to_dc(hdc, width, height, scratch);
        return;
    }
    blit_frame_to_dc(hdc, width, height, premul_bgra);
}

fn blit_frame_to_dc(hdc: HDC, width: u32, height: u32, pixels: &[u8]) {
    if hdc.is_null() || width == 0 || height == 0 {
        return;
    }
    let expected = (width as usize)
        .saturating_mul(height as usize)
        .saturating_mul(4);
    if pixels.len() != expected {
        return;
    }
    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: width as i32,
            // Negative height selects a top-down DIB matching `vello_cpu` row order.
            biHeight: -(height as i32),
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..BITMAPINFOHEADER::default()
        },
        bmiColors: Default::default(),
    };
    // SAFETY: `pixels` has exact length `width * height * 4` and lives for
    // the duration of `SetDIBitsToDevice`.
    unsafe {
        SetDIBitsToDevice(
            hdc,
            0,
            0,
            width,
            height,
            0,
            0,
            0,
            height,
            pixels.as_ptr().cast(),
            &bmi,
            DIB_RGB_COLORS,
        );
    }
}

/// Composite a premultiplied BGRA8 strip over opaque white paper (`#FFFFFF`)
/// and blit it into a printer (or memory) `HDC` at the device rectangle for
/// `band` via `StretchDIBits` (top-down 32bpp `BI_RGB` DIB).
pub(crate) fn blit_print_band_to_dc(
    hdc: HDC,
    layout: &host_desktop::print_layout::PageLayout,
    band: &host_desktop::print_layout::BandSlice,
    premul_bgra: &[u8],
    scratch: &mut Vec<u8>,
) -> Result<()> {
    if hdc.is_null() {
        return Err("null printer device context".to_owned());
    }
    if layout.target_width_px == 0 || band.height_px == 0 {
        return Ok(());
    }
    if !composite_premul_over_backdrop(
        layout.target_width_px,
        band.height_px,
        premul_bgra,
        &ChildBackdrop::Solid([0xFF, 0xFF, 0xFF]),
        scratch,
    ) {
        return Err("print band pixel buffer length mismatch".to_owned());
    }
    blit_opaque_band_to_dc(hdc, layout, band, scratch)
}

/// Blit an already-opaque white-composited top-down 32bpp BGRA8 strip to `hdc`.
fn blit_opaque_band_to_dc(
    hdc: HDC,
    layout: &host_desktop::print_layout::PageLayout,
    band: &host_desktop::print_layout::BandSlice,
    opaque_bgra: &[u8],
) -> Result<()> {
    let expected = (layout.target_width_px as usize)
        .checked_mul(band.height_px as usize)
        .and_then(|p| p.checked_mul(4))
        .ok_or_else(|| "print band dimensions overflowed".to_owned())?;
    if opaque_bgra.len() != expected {
        return Err("opaque print band length mismatch".to_owned());
    }
    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: i32::try_from(layout.target_width_px)
                .map_err(|_| "print band width overflowed i32".to_owned())?,
            // Negative height selects a top-down DIB matching `vello_cpu` row order.
            biHeight: -i32::try_from(band.height_px)
                .map_err(|_| "print band height overflowed i32".to_owned())?,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..BITMAPINFOHEADER::default()
        },
        bmiColors: Default::default(),
    };
    let dest_x = i32::try_from(layout.device_dest_x_px)
        .map_err(|_| "print dest x overflowed i32".to_owned())?;
    let dest_y =
        i32::try_from(band.device_y_px).map_err(|_| "print dest y overflowed i32".to_owned())?;
    let dest_w = i32::try_from(layout.device_dest_width_px)
        .map_err(|_| "print dest width overflowed i32".to_owned())?;
    let dest_h = i32::try_from(band.device_height_px)
        .map_err(|_| "print dest height overflowed i32".to_owned())?;
    let src_w = i32::try_from(layout.target_width_px)
        .map_err(|_| "print src width overflowed i32".to_owned())?;
    let src_h =
        i32::try_from(band.height_px).map_err(|_| "print src height overflowed i32".to_owned())?;
    // SAFETY: `opaque_bgra` has exact length `target_width_px * band.height_px * 4`
    // and remains valid across `StretchDIBits`.
    let scanlines = unsafe {
        StretchDIBits(
            hdc,
            dest_x,
            dest_y,
            dest_w,
            dest_h,
            0,
            0,
            src_w,
            src_h,
            opaque_bgra.as_ptr().cast(),
            &bmi,
            DIB_RGB_COLORS,
            SRCCOPY,
        )
    };
    if scanlines == 0 {
        return Err("StretchDIBits failed while spooling print band".to_owned());
    }
    Ok(())
}

/// Rasterize `scene` (laid out at `content_size_dip` inside wrapper root
/// `wrapper_root`) into horizontal strips of at most `band_height_px` pixels,
/// composite each strip onto opaque white paper, and blit it into `hdc` via
/// `StretchDIBits`.
///
/// The caller may pass `cancel_check` to abort cleanly between bands when a
/// print job is cancelled.
pub(crate) fn paint_scene_to_printer_dc<F>(
    hdc: HDC,
    scene: &mut Scene,
    wrapper_root: host_scene::NodeId,
    content_size_dip: (f32, f32),
    layout: &host_desktop::print_layout::PageLayout,
    band_height_px: u32,
    mut cancel_check: F,
) -> Result<bool>
where
    F: FnMut() -> bool,
{
    let bands = host_desktop::print_layout::slice_bands(layout, band_height_px)
        .map_err(|e| e.to_string())?;
    let band_w = u16::try_from(layout.target_width_px)
        .map_err(|_| "print render width exceeds u16::MAX".to_owned())?;
    let max_band_h = u16::try_from(band_height_px.min(layout.target_height_px).max(1))
        .map_err(|_| "print band height exceeds u16::MAX".to_owned())?;
    let render_scale_x = (f64::from(layout.render_dpi_x) / host_desktop::print_layout::DIP_PER_INCH)
        .max(0.25) as f32;
    let y_aspect = f64::from(layout.render_dpi_y) / f64::from(layout.render_dpi_x.max(1));

    // Perform initial layout once at the content's logical size and render DPI.
    scene.layout(
        content_size_dip.0.max(1.0),
        content_size_dip.1.max(1.0),
        render_scale_x,
    );

    let mut renderer = SceneRenderer::new(band_w.max(1), max_band_h);
    let mut scratch = Vec::new();
    for band in &bands {
        if cancel_check() {
            return Ok(false);
        }
        let bh = u16::try_from(band.height_px)
            .map_err(|_| "print band height exceeds u16::MAX".to_owned())?;
        let tx = layout.offset_x_dip;
        let ty = (layout.offset_y_dip - band.y_offset_dip) * y_aspect;
        let sx = layout.scale;
        let sy = layout.scale * y_aspect;
        let transform = format!("origin(0,0) translate({tx:.4},{ty:.4}) scale({sx:.6},{sy:.6})");
        scene.set_attr(wrapper_root, "transform", &transform);
        let frame = renderer.render_bgra_premul(scene, band_w, bh);
        blit_print_band_to_dc(hdc, layout, band, &frame.pixels, &mut scratch)?;
    }
    Ok(true)
}

/// Rasterize `scene` (laid out at `content_size_dip` inside `wrapper_root`)
/// into a single full white-paper BGRA8 buffer at `(layout.target_width_px,
/// layout.target_height_px)` using the exact same banded pipeline as
/// `paint_scene_to_printer_dc` (used by deterministic spec print assertions).
pub(crate) fn render_scene_page_white_bgra(
    scene: &mut Scene,
    wrapper_root: host_scene::NodeId,
    content_size_dip: (f32, f32),
    layout: &host_desktop::print_layout::PageLayout,
    band_height_px: u32,
) -> Result<Vec<u8>> {
    let bands = host_desktop::print_layout::slice_bands(layout, band_height_px)
        .map_err(|e| e.to_string())?;
    let band_w = u16::try_from(layout.target_width_px)
        .map_err(|_| "print render width exceeds u16::MAX".to_owned())?;
    let max_band_h = u16::try_from(band_height_px.min(layout.target_height_px).max(1))
        .map_err(|_| "print band height exceeds u16::MAX".to_owned())?;
    let render_scale_x = (f64::from(layout.render_dpi_x) / host_desktop::print_layout::DIP_PER_INCH)
        .max(0.25) as f32;
    let y_aspect = f64::from(layout.render_dpi_y) / f64::from(layout.render_dpi_x.max(1));

    scene.layout(
        content_size_dip.0.max(1.0),
        content_size_dip.1.max(1.0),
        render_scale_x,
    );

    let total_bytes = (layout.target_width_px as usize)
        .checked_mul(layout.target_height_px as usize)
        .and_then(|p| p.checked_mul(4))
        .ok_or_else(|| "spec print page buffer overflowed".to_owned())?;
    let mut page = Vec::with_capacity(total_bytes);
    let mut renderer = SceneRenderer::new(band_w.max(1), max_band_h);
    let mut scratch = Vec::new();
    for band in &bands {
        let bh = u16::try_from(band.height_px)
            .map_err(|_| "print band height exceeds u16::MAX".to_owned())?;
        let tx = layout.offset_x_dip;
        let ty = (layout.offset_y_dip - band.y_offset_dip) * y_aspect;
        let sx = layout.scale;
        let sy = layout.scale * y_aspect;
        let transform = format!("origin(0,0) translate({tx:.4},{ty:.4}) scale({sx:.6},{sy:.6})");
        scene.set_attr(wrapper_root, "transform", &transform);
        let frame = renderer.render_bgra_premul(scene, band_w, bh);
        if !composite_premul_over_backdrop(
            layout.target_width_px,
            band.height_px,
            &frame.pixels,
            &ChildBackdrop::Solid([0xFF, 0xFF, 0xFF]),
            &mut scratch,
        ) {
            return Err("spec print band length mismatch".to_owned());
        }
        page.extend_from_slice(&scratch);
    }
    Ok(page)
}

/// Ensure `null` import stays unused-free if needed on future refactors.
const _: fn() -> *const c_void = null;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn composite_transparent_over_solid_uses_backdrop_not_black() {
        let fg = [0u8, 0, 0, 0];
        let backdrop = ChildBackdrop::Solid([0xF3, 0xF3, 0xF3]);
        let mut dst = Vec::new();
        assert!(composite_premul_over_backdrop(
            1, 1, &fg, &backdrop, &mut dst
        ));
        assert_eq!(dst, [0xF3, 0xF3, 0xF3, 0xFF]);
    }

    #[test]
    fn composite_semitransparent_white_over_light_card_avoids_muddy_gray() {
        // 70% premultiplied white (#FFFFFFB3) over Light card (#F3F3F3).
        let fg = [179u8, 179, 179, 179];
        let backdrop = ChildBackdrop::Solid([243, 243, 243]);
        let mut dst = Vec::new();
        assert!(composite_premul_over_backdrop(
            1, 1, &fg, &backdrop, &mut dst
        ));
        assert_eq!(dst, [251, 251, 251, 255]);
    }

    #[test]
    fn composite_premul_over_baked_shader_blends_per_pixel() {
        // 3x1 frame: transparent, 50% premultiplied red, and fully opaque pixel.
        let fg = [
            0u8, 0, 0, 0, // transparent
            0, 0, 128, 128, // 50% premultiplied red
            10, 20, 30, 255, // opaque
        ];
        let bg = ChildBackdrop::Baked(vec![
            u32::from_le_bytes([0x20, 0x60, 0xD0, 0xFF]),
            u32::from_le_bytes([0x40, 0x80, 0x20, 0xFF]),
            u32::from_le_bytes([0xFF, 0xFF, 0xFF, 0xFF]),
        ]);
        let mut dst = Vec::new();
        assert!(composite_premul_over_backdrop(3, 1, &fg, &bg, &mut dst));
        assert_eq!(
            dst,
            [
                0x20, 0x60, 0xD0, 0xFF, // exact baked pixel
                32, 64, 144, 255, // src_over(premul [0,0,128,128], [64,128,32])
                10, 20, 30, 255, // opaque pixel preserved
            ]
        );

        // Mismatched baked backdrop length returns false without panicking.
        let short_bg = ChildBackdrop::Baked(vec![0u32; 2]);
        assert!(!composite_premul_over_backdrop(
            3, 1, &fg, &short_bg, &mut dst
        ));
    }

    #[test]
    fn compositor_composites_baked_window_shader_preserves_mica_and_reserves_bottom_inset() {
        use crate::backdrop::Material;
        use crate::raster::Pixels;
        use crate::theme::ground;
        use host_scene::{NodeId, NodeKind};

        crate::window::register_test_class();
        let window = crate::window::create_window("comp-shader").unwrap();
        // SAFETY: Resize test HWND to a known non-empty client area on this thread.
        unsafe {
            windows_sys::Win32::UI::WindowsAndMessaging::MoveWindow(window.0, 0, 0, 120, 120, 0);
        }

        let mut scene = Scene::new();
        let root = NodeId(1);
        let child = NodeId(2);
        scene.create_node(root, NodeKind::Box);
        scene.set_attr(root, "layout-w", "100%");
        scene.set_attr(root, "layout-h", "100%");
        scene.create_node(child, NodeKind::Box);
        scene.set_attr(child, "layout-w", "8");
        scene.set_attr(child, "layout-h", "8");
        scene.set_attr(child, "fill", "#10A030FF");
        scene.set_children(root, &[child]);
        scene.set_root(Some(root));

        let mut comp = Compositor::new(true);
        comp.set_hwnd(window.0);

        // 1. Activate Material::Shader with baked BGRA [0x20, 0x60, 0xD0, 0xFF].
        let key = 0x00F3_F3F3;
        ground::apply(window.0, Some((Material::Shader, key)));
        let baked = Pixels {
            width: 32,
            height: 32,
            bgra: [0x20u8, 0x60, 0xD0, 0xFF].repeat(32 * 32),
        };
        ground::set_image(window.0, Some(baked.into()));

        comp.present(window.0, &mut scene, 32, 32, 1.0).unwrap();
        let (w, h, cap) = comp
            .capture_bgra(&mut scene, 32, 32, 1.0, Some([0xF3, 0xF3, 0xF3]))
            .unwrap();
        assert_eq!((w, h), (32, 32));
        // Inside the green child box (2, 2): green pixel (#10A030 -> BGRA [0x30, 0xA0, 0x10, 0xFF]).
        let inside = (2 * 32 + 2) * 4;
        assert_eq!(&cap[inside..inside + 4], &[0x30, 0xA0, 0x10, 0xFF]);
        // Outside the child box (20, 20): baked window shader color, NOT solid fallback.
        let outside = (20 * 32 + 20) * 4;
        assert_eq!(&cap[outside..outside + 4], &[0x20, 0x60, 0xD0, 0xFF]);

        // 2. Switch to Mica: window_shader_backdrop is None (keeping DComp transparent
        //    over DWM Mica), while capture_bgra uses deterministic opaque_backdrop.
        ground::apply(window.0, Some((Material::Mica, key)));
        assert!(window_shader_backdrop(window.0, 32, 32).is_none());
        let (_, _, mica_cap) = comp
            .capture_bgra(&mut scene, 32, 32, 1.0, Some([0xAA, 0xBB, 0xCC]))
            .unwrap();
        assert_eq!(&mica_cap[outside..outside + 4], &[0xAA, 0xBB, 0xCC, 0xFF]);

        // 3. Bottom status bar inset reserves the bottom 8 rows cleanly.
        comp.set_bottom_inset_px(8);
        assert_eq!(comp.bottom_inset_px(), 8);
        let (iw, ih, inset_cap) = comp
            .capture_bgra(&mut scene, 32, 32, 1.0, Some([0x11, 0x22, 0x33]))
            .unwrap();
        assert_eq!((iw, ih), (32, 32));
        let root_rect = scene.node(root).unwrap().abs_rect;
        assert!((root_rect.height() - 24.0).abs() < 0.5, "{root_rect:?}");
        let bottom_row = (30 * 32 + 4) * 4;
        assert_eq!(
            &inset_cap[bottom_row..bottom_row + 4],
            &[0x11, 0x22, 0x33, 0xFF]
        );

        ground::forget(window.0);
    }

    #[test]
    fn compositor_present_composites_solid_backdrop_and_preserves_mica_alpha() {
        use crate::backdrop::Material;
        use crate::theme::ground;
        use host_scene::{NodeId, NodeKind};

        crate::window::register_test_class();
        let window = crate::window::create_window("comp-solid-backdrop").unwrap();
        // SAFETY: Resize test HWND to a known non-empty client area on this thread.
        unsafe {
            windows_sys::Win32::UI::WindowsAndMessaging::MoveWindow(window.0, 0, 0, 64, 64, 0);
        }

        // 2x1 premultiplied frame: transparent pixel + opaque green pixel.
        let premul = [0u8, 0, 0, 0, 0x30, 0xA0, 0x10, 0xFF];
        let dark_bgr = [0x28u8, 0x1D, 0x1A];
        let mut scratch = Vec::new();

        // 1. Solid backdrop (no active DWM/shader ground): transparent pixels
        //    composite over `opaque_backdrop` with alpha=255.
        ground::apply(window.0, None);
        assert!(ground::current(window.0).is_none());
        let solid_upload =
            resolve_dcomp_upload_pixels(window.0, 2, 1, &premul, Some(dark_bgr), &mut scratch);
        assert_eq!(
            solid_upload,
            &[0x28, 0x1D, 0x1A, 0xFF, 0x30, 0xA0, 0x10, 0xFF]
        );

        // 2. Mica / MicaAlt / Acrylic grounds: premultiplied pixels stay
        //    transparent so DWM backdrop shows through cleanly.
        for material in [Material::Mica, Material::MicaAlt, Material::Acrylic] {
            ground::apply(window.0, Some((material, 0x0020_2020)));
            assert!(ground::current(window.0).is_some());
            let dwm_upload =
                resolve_dcomp_upload_pixels(window.0, 2, 1, &premul, Some(dark_bgr), &mut scratch);
            assert_eq!(
                dwm_upload, &premul,
                "{material:?} must preserve transparent premultiplied alpha"
            );
        }

        // 3. Full `Compositor::present` on a solid-backdrop HWND composites the
        //    scene's transparent regions over `opaque_backdrop` into `blit_scratch`.
        ground::apply(window.0, None);
        let mut scene = Scene::new();
        let root = NodeId(1);
        scene.create_node(root, NodeKind::Box);
        scene.set_attr(root, "layout-w", "100%");
        scene.set_attr(root, "layout-h", "100%");
        scene.set_root(Some(root));

        let mut comp = Compositor::new(true);
        comp.set_hwnd(window.0);
        comp.set_opaque_backdrop(Some(dark_bgr));
        comp.present(window.0, &mut scene, 16, 16, 1.0).unwrap();
        assert_eq!(comp.blit_scratch.len(), 16 * 16 * 4);
        assert_eq!(&comp.blit_scratch[0..4], &[0x28, 0x1D, 0x1A, 0xFF]);

        ground::forget(window.0);
    }

    #[test]
    fn resolve_dcomp_upload_pixels_composites_unbaked_shader_over_opaque_backdrop() {
        use crate::backdrop::Material;
        use crate::raster::Pixels;
        use crate::theme::ground;

        crate::window::register_test_class();
        let window = crate::window::create_window("comp-unbaked-shader").unwrap();
        // SAFETY: Resize test HWND to a known non-empty client area on this thread.
        unsafe {
            windows_sys::Win32::UI::WindowsAndMessaging::MoveWindow(window.0, 0, 0, 64, 64, 0);
        }

        // 2x1 premultiplied frame: transparent pixel + opaque green pixel.
        let premul = [0u8, 0, 0, 0, 0x30, 0xA0, 0x10, 0xFF];
        let dark_bgr = [0x20u8, 0x20, 0x20];
        let mut scratch = Vec::new();

        // Switch to `Material::Shader` before baking completes (`image: None`):
        // must composite over `opaque_backdrop` with alpha=255 so no white flash
        // is uploaded to DirectComposition.
        ground::apply(window.0, Some((Material::Shader, 0x0020_2020)));
        assert!(!ground::baked(window.0));
        let unbaked =
            resolve_dcomp_upload_pixels(window.0, 2, 1, &premul, Some(dark_bgr), &mut scratch);
        assert_eq!(
            unbaked,
            &[0x20, 0x20, 0x20, 0xFF, 0x30, 0xA0, 0x10, 0xFF],
            "unbaked Material::Shader must composite over opaque_backdrop, not upload alpha=0"
        );

        // Once shader baking finishes, upload composites over the baked shader pixels.
        let baked = Pixels {
            width: 2,
            height: 1,
            bgra: vec![0x44, 0x55, 0x66, 0xFF, 0x11, 0x22, 0x33, 0xFF],
        };
        ground::set_image(window.0, Some(baked.into()));
        let with_shader =
            resolve_dcomp_upload_pixels(window.0, 2, 1, &premul, Some(dark_bgr), &mut scratch);
        assert_eq!(
            with_shader,
            &[0x44, 0x55, 0x66, 0xFF, 0x30, 0xA0, 0x10, 0xFF],
            "baked Material::Shader must composite over baked shader pixels"
        );

        ground::forget(window.0);
    }

    #[test]
    fn interactive_sizing_holds_swap_chain_size_until_exit_and_clears_by_material() {
        use crate::backdrop::Material;
        use crate::theme::ground;
        use host_scene::{NodeId, NodeKind};

        crate::window::register_test_class();
        let window = crate::window::create_window("comp-interactive-shrink").unwrap();
        // SAFETY: Resize test HWND to a known non-empty client area on this thread.
        unsafe {
            windows_sys::Win32::UI::WindowsAndMessaging::MoveWindow(window.0, 0, 0, 120, 120, 0);
        }

        let dark_bgr = [0x20u8, 0x18, 0x10];
        ground::apply(window.0, None);
        assert_eq!(
            dcomp_clear_rgba(window.0, Some(dark_bgr)),
            [
                0x10 as f32 / 255.0,
                0x18 as f32 / 255.0,
                0x20 as f32 / 255.0,
                1.0
            ]
        );
        ground::apply(window.0, Some((Material::Mica, 0x0020_2020)));
        assert_eq!(
            dcomp_clear_rgba(window.0, Some(dark_bgr)),
            [0.0, 0.0, 0.0, 0.0]
        );
        ground::apply(window.0, None);

        let mut scene = Scene::new();
        let root = NodeId(1);
        scene.create_node(root, NodeKind::Box);
        scene.set_attr(root, "layout-w", "100%");
        scene.set_attr(root, "layout-h", "100%");
        scene.set_root(Some(root));

        let mut comp = Compositor::new(true);
        comp.set_hwnd(window.0);
        comp.set_opaque_backdrop(Some(dark_bgr));
        comp.present(window.0, &mut scene, 64, 64, 1.0).unwrap();
        if let Some(surface) = comp.dcomp.as_ref() {
            assert_eq!((surface.width, surface.height), (64, 64));

            // Shrinking during interactive drag keeps the swap chain at 64x64.
            assert!(set_interactive_sizing(window.0, true));
            comp.present(window.0, &mut scene, 32, 40, 1.0).unwrap();
            let surface = comp.dcomp.as_ref().unwrap();
            assert_eq!((surface.width, surface.height), (64, 64));

            // Exiting interactive drag shrinks the swap chain back down to 32x40.
            assert!(set_interactive_sizing(window.0, false));
            comp.present(window.0, &mut scene, 32, 40, 1.0).unwrap();
            let surface = comp.dcomp.as_ref().unwrap();
            assert_eq!((surface.width, surface.height), (32, 40));
        } else {
            let _ = set_interactive_sizing(window.0, false);
        }

        ground::forget(window.0);
    }
}
