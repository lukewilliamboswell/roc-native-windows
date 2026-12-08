//! Premultiplied DirectComposition + `vello_cpu` presenter with dynamic DLL
//! loading (zero static `d3d11.dll`/`dxgi.dll`/`dcomp.dll` imports, preserving
//! D11 feature gating) and GDI `SetDIBitsToDevice` software fallback.

use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::OnceLock;

use host_scene::{RenderedFrame, Scene, SceneRenderer};
use windows::Win32::Foundation::{HMODULE, HWND as WinRsHwnd};
use windows::Win32::Graphics::Direct3D::{
    D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP, D3D_FEATURE_LEVEL,
    D3D_FEATURE_LEVEL_11_0,
};
use windows::Win32::Graphics::Direct3D11::{
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_CREATE_DEVICE_FLAG, D3D11_SDK_VERSION, ID3D11Device,
    ID3D11DeviceContext, ID3D11Texture2D,
};
use windows::Win32::Graphics::DirectComposition::{
    IDCompositionDevice, IDCompositionTarget, IDCompositionVisual,
};
use windows::Win32::Graphics::Dxgi::Common::{
    DXGI_ALPHA_MODE_PREMULTIPLIED, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC,
};
use windows::Win32::Graphics::Dxgi::{
    DXGI_PRESENT, DXGI_SCALING_STRETCH, DXGI_SWAP_CHAIN_DESC1, DXGI_SWAP_CHAIN_FLAG,
    DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL, DXGI_USAGE_RENDER_TARGET_OUTPUT, IDXGIDevice, IDXGIFactory2,
    IDXGISwapChain1,
};
use windows_core::{GUID, HRESULT, Interface};
use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, DIB_RGB_COLORS, GetDC, HDC, ReleaseDC, SetDIBitsToDevice,
};
use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows_sys::core::w;

use crate::Result;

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

struct DirectCompSurface {
    _device: ID3D11Device,
    context: ID3D11DeviceContext,
    dcomp: IDCompositionDevice,
    _target: IDCompositionTarget,
    _visual: IDCompositionVisual,
    swap_chain: IDXGISwapChain1,
    width: u32,
    height: u32,
}

impl DirectCompSurface {
    fn create(hwnd: HWND, width: u32, height: u32) -> Option<Self> {
        let dlls = load_comp_dlls()?;
        let w = width.max(1);
        let h = height.max(1);

        let (device, context) = create_d3d11_device(dlls, D3D_DRIVER_TYPE_HARDWARE)
            .or_else(|| create_d3d11_device(dlls, D3D_DRIVER_TYPE_WARP))?;

        let dxgi_device: IDXGIDevice = device.cast().ok()?;
        // SAFETY: COM calls on valid thread-owned DXGI/DirectComposition interfaces.
        unsafe {
            let adapter = dxgi_device.GetAdapter().ok()?;
            let factory: IDXGIFactory2 = adapter.GetParent().ok()?;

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
            let swap_chain = factory
                .CreateSwapChainForComposition(&device, &desc, None)
                .ok()?;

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
            let target = dcomp.CreateTargetForHwnd(WinRsHwnd(hwnd), true).ok()?;
            let visual = dcomp.CreateVisual().ok()?;
            visual.SetContent(&swap_chain).ok()?;
            target.SetRoot(&visual).ok()?;
            dcomp.Commit().ok()?;

            Some(Self {
                _device: device,
                context,
                dcomp,
                _target: target,
                _visual: visual,
                swap_chain,
                width: w,
                height: h,
            })
        }
    }

    fn present(&mut self, frame: &RenderedFrame) -> bool {
        let w = frame.width.max(1);
        let h = frame.height.max(1);
        let expected_len = (w as usize)
            .checked_mul(h as usize)
            .and_then(|p| p.checked_mul(4));
        if expected_len != Some(frame.pixels.len()) {
            return false;
        }
        // SAFETY: Swap chain and device context belong to this UI thread; pixel
        // buffer length was verified to match `w * h * 4` bytes.
        unsafe {
            if self.width != w || self.height != h {
                if self
                    .swap_chain
                    .ResizeBuffers(2, w, h, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SWAP_CHAIN_FLAG(0))
                    .is_err()
                {
                    return false;
                }
                self.width = w;
                self.height = h;
            }
            let Ok(backbuffer) = self.swap_chain.GetBuffer::<ID3D11Texture2D>(0) else {
                return false;
            };
            self.context.UpdateSubresource(
                &backbuffer,
                0,
                None,
                frame.pixels.as_ptr().cast(),
                w * 4,
                0,
            );
            if self.swap_chain.Present(0, DXGI_PRESENT(0)).is_err() {
                return false;
            }
            self.dcomp.Commit().is_ok()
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
    last_frame: Option<RenderedFrame>,
}

impl Compositor {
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
            last_frame: None,
        }
    }

    /// True if DirectComposition is currently active on this compositor.
    pub(crate) fn is_direct_composition(&self) -> bool {
        self.dcomp.is_some()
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
        if width_px == 0 || height_px == 0 {
            return Ok(());
        }
        let scale = scale.max(0.25);
        let logical_w = (width_px as f32) / scale;
        let logical_h = (height_px as f32) / scale;
        scene.layout(logical_w, logical_h, scale);

        let w = width_px.min(u32::from(u16::MAX)) as u16;
        let h = height_px.min(u32::from(u16::MAX)) as u16;
        let frame = self.renderer.render_bgra_premul(scene, w, h);

        if self.use_dcomp && !self.dcomp_attempted && !hwnd.is_null() {
            self.dcomp_attempted = true;
            self.dcomp = DirectCompSurface::create(hwnd, u32::from(w), u32::from(h));
        }

        let presented_dcomp = self
            .dcomp
            .as_mut()
            .is_some_and(|surface| surface.present(&frame));

        if !presented_dcomp && !hwnd.is_null() {
            // If DirectComposition lost device or failed, drop it and blit via GDI.
            if self.dcomp.is_some() {
                self.dcomp = None;
            }
            // SAFETY: `hwnd` is a live window on this UI thread.
            let hdc = unsafe { GetDC(hwnd) };
            if !hdc.is_null() {
                blit_frame_to_dc(hdc, &frame);
                // SAFETY: Matches the `GetDC` call above.
                unsafe { ReleaseDC(hwnd, hdc) };
            }
        }

        self.last_frame = Some(frame);
        scene.clear_damage();
        Ok(())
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
        if hdc.is_null() || width_px == 0 || height_px == 0 {
            return;
        }
        let scale = scale.max(0.25);
        let logical_w = (width_px as f32) / scale;
        let logical_h = (height_px as f32) / scale;
        scene.layout(logical_w, logical_h, scale);
        let w = width_px.min(u32::from(u16::MAX)) as u16;
        let h = height_px.min(u32::from(u16::MAX)) as u16;
        let frame = self.renderer.render_bgra_premul(scene, w, h);
        blit_frame_to_dc(hdc, &frame);
        self.last_frame = Some(frame);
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
        if !scene.damage().is_dirty()
            && let Some(ref frame) = self.last_frame
            && frame.width == width_px
            && frame.height == height_px
        {
            blit_frame_to_dc(hdc, frame);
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
        let h = u16::try_from(height_px)
            .ok()
            .filter(|&v| v > 0)
            .ok_or("invalid capture height")?;
        let scale = scale.max(0.25);
        scene.layout(f32::from(w) / scale, f32::from(h) / scale, scale);
        let mut frame = self.renderer.render_bgra_premul(scene, w, h);

        // Composite premultiplied BGRA over the window's fallback backdrop tone
        // when capturing an opaque PNG/GIF frame so transparent Mica/Acrylic
        // areas read as the deterministic Fluent fallback color.
        if let Some([bg_b, bg_g, bg_r]) = opaque_backdrop {
            for px in frame.pixels.as_chunks_mut::<4>().0 {
                let a = u16::from(px[3]);
                let inv_a = 255 - a;
                px[0] = (u16::from(px[0]) + (u16::from(bg_b) * inv_a + 127) / 255).min(255) as u8;
                px[1] = (u16::from(px[1]) + (u16::from(bg_g) * inv_a + 127) / 255).min(255) as u8;
                px[2] = (u16::from(px[2]) + (u16::from(bg_r) * inv_a + 127) / 255).min(255) as u8;
                px[3] = 255;
            }
        }

        Ok((frame.width, frame.height, frame.pixels))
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

fn blit_frame_to_dc(hdc: HDC, frame: &RenderedFrame) {
    if hdc.is_null() || frame.width == 0 || frame.height == 0 {
        return;
    }
    let expected = (frame.width as usize)
        .saturating_mul(frame.height as usize)
        .saturating_mul(4);
    if frame.pixels.len() != expected {
        return;
    }
    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: frame.width as i32,
            // Negative height selects a top-down DIB matching `vello_cpu` row order.
            biHeight: -(frame.height as i32),
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..BITMAPINFOHEADER::default()
        },
        bmiColors: Default::default(),
    };
    // SAFETY: `frame.pixels` has exact length `width * height * 4` and lives for
    // the duration of `SetDIBitsToDevice`.
    unsafe {
        SetDIBitsToDevice(
            hdc,
            0,
            0,
            frame.width,
            frame.height,
            0,
            0,
            0,
            frame.height,
            frame.pixels.as_ptr().cast(),
            &bmi,
            DIB_RGB_COLORS,
        );
    }
}

/// Ensure `null` import stays unused-free if needed on future refactors.
const _: fn() -> *const c_void = null;
