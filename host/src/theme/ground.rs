//! The top-level window ground under a backdrop (`Mica`, `MicaAlt`, `Acrylic`,
//! or a baked `Shader` bitmap).

use crate::backdrop::Material;
use crate::raster::Pixels;
use std::cell::RefCell;
use std::collections::HashMap;
use std::ptr::null_mut;
use std::sync::{Arc, OnceLock};
use windows_sys::Win32::Foundation::{COLORREF, HWND, POINT, RECT};
use windows_sys::Win32::Graphics::Dwm::{
    DWMSBT_AUTO, DWMWA_SYSTEMBACKDROP_TYPE, DwmExtendFrameIntoClientArea,
};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::Registry::{HKEY_LOCAL_MACHINE, RRF_RT_REG_SZ, RegGetValueW};
use windows_sys::Win32::UI::Controls::MARGINS;
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::w;

/// The first Windows 11 build with `DWMWA_SYSTEMBACKDROP_TYPE` (22H2).
const SYSTEM_BACKDROP_BUILD: u32 = 22_621;

struct Ground {
    material: Material,
    key: COLORREF,
    image: Option<Image>,
}

fn root_of(hwnd: HWND) -> HWND {
    // SAFETY: GetAncestor only reads the window hierarchy.
    unsafe { GetAncestor(hwnd, GA_ROOT) }
}

/// A baked shader backdrop, selected into its own memory DC.
struct Image {
    dc: HDC,
    bitmap: HBITMAP,
    previous: HGDIOBJ,
    /// The DIB section's top-down blue-first pixels.
    bits: *const u32,
    width: i32,
    height: i32,
    /// Only translucent shaders need their original pixels to blend again
    /// when the palette behind them changes without a new shader bake.
    translucent: Option<Arc<Pixels>>,
}

impl Image {
    fn new(pixels: Arc<Pixels>, behind: COLORREF) -> Option<Self> {
        let (width, height) = (pixels.width as i32, pixels.height as i32);
        let info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: width,
                biHeight: -height,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB,
                ..BITMAPINFOHEADER::default()
            },
            ..BITMAPINFO::default()
        };
        let mut bits = null_mut();
        // SAFETY: The DIB section and DC are owned by the image and freed on
        // drop; the copy writes exactly width * height pixels.
        unsafe {
            let dc = CreateCompatibleDC(null_mut());
            if dc.is_null() {
                return None;
            }
            let bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
            if bitmap.is_null() || bits.is_null() {
                DeleteDC(dc);
                return None;
            }
            let target = std::slice::from_raw_parts_mut(bits.cast::<u8>(), pixels.bgra.len());
            let [red, green, blue, _] = behind.to_le_bytes();
            let mut translucent = false;
            for (out, pixel) in target
                .as_chunks_mut::<4>()
                .0
                .iter_mut()
                .zip(pixels.bgra.as_chunks::<4>().0)
            {
                let open = 255 - u32::from(pixel[3]);
                translucent |= open != 0;
                let under = |channel: u8, own: u8| {
                    (u32::from(own) + (u32::from(channel) * open + 127) / 255).min(255) as u8
                };
                *out = [
                    under(blue, pixel[0]),
                    under(green, pixel[1]),
                    under(red, pixel[2]),
                    255,
                ];
            }
            let previous = SelectObject(dc, bitmap);
            Some(Self {
                dc,
                bitmap,
                previous,
                bits: bits.cast::<u32>().cast_const(),
                width,
                height,
                translucent: translucent.then_some(pixels),
            })
        }
    }
}

impl Drop for Image {
    fn drop(&mut self) {
        // SAFETY: The image owns both objects; deselect before deleting.
        unsafe {
            SelectObject(self.dc, self.previous);
            crate::native::delete_object(self.bitmap);
            DeleteDC(self.dc);
        }
    }
}

thread_local! {
    static GROUNDS: RefCell<HashMap<usize, Ground>> = RefCell::new(HashMap::new());
}

/// Whether this system can show `material` at all. A shader backdrop that
/// later fails to bake shows the solid ground instead.
pub(crate) fn supported(material: Material) -> bool {
    match material {
        Material::Solid => false,
        Material::Shader => true,
        Material::Mica | Material::MicaAlt | Material::Acrylic => system_backdrops(),
    }
}

/// Whether DWM draws system backdrops: Windows 11 22H2 or later.
fn system_backdrops() -> bool {
    static SUPPORTED: OnceLock<bool> = OnceLock::new();
    *SUPPORTED.get_or_init(|| {
        let mut text = [0u16; 16];
        let mut size = std::mem::size_of_val(&text) as u32;
        // SAFETY: The buffer and its byte size outlive the call.
        let status = unsafe {
            RegGetValueW(
                HKEY_LOCAL_MACHINE,
                w!("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"),
                w!("CurrentBuildNumber"),
                RRF_RT_REG_SZ,
                null_mut(),
                text.as_mut_ptr().cast(),
                &mut size,
            )
        };
        status == 0
            && String::from_utf16_lossy(&text)
                .trim_end_matches('\0')
                .parse::<u32>()
                .is_ok_and(|build| build >= SYSTEM_BACKDROP_BUILD)
    })
}

/// The ground `window` shows now.
pub(crate) fn current(window: HWND) -> Option<(Material, COLORREF)> {
    GROUNDS.with_borrow(|grounds| {
        grounds
            .get(&(window as usize))
            .map(|ground| (ground.material, ground.key))
    })
}

/// Give `window` a ground, or take it away, and say whether it changed.
/// A system material asks DWM for it and extends the frame over the
/// client area; leaving one restores the plain frame.
pub(crate) fn apply(window: HWND, ground: Option<(Material, COLORREF)>) -> bool {
    let previous = current(window);
    if previous == ground {
        return false;
    }
    GROUNDS.with_borrow_mut(|grounds| match ground {
        Some((material, key)) => {
            let entry = grounds.entry(window as usize).or_insert(Ground {
                material,
                key,
                image: None,
            });
            if entry.material != material {
                entry.image = None;
            } else if let Some(source) = entry.image.as_ref().and_then(|i| i.translucent.as_ref()) {
                entry.image = Image::new(Arc::clone(source), key);
            }
            entry.material = material;
            entry.key = key;
        }
        None => {
            grounds.remove(&(window as usize));
        }
    });
    // The scene will present the new palette. Resetting an unchanged DWM
    // material or erasing the frame here exposes a blank surface in between.
    if previous.map(|(material, _)| material) == ground.map(|(material, _)| material) {
        return true;
    }
    let was_system = previous.is_some_and(|(material, _)| material.system());
    if let Some(kind) = ground.and_then(|(material, _)| material.dwm_type()) {
        crate::native::dwm_set_dword(window, DWMWA_SYSTEMBACKDROP_TYPE as u32, kind);
        if !was_system {
            extend_frame(window, -1);
        }
    } else if was_system {
        crate::native::dwm_set_dword(window, DWMWA_SYSTEMBACKDROP_TYPE as u32, DWMSBT_AUTO as u32);
        extend_frame(window, 0);
    }
    // This one frame redraw belongs to the material switch. Neither
    // palette changes nor shader parameter updates need this allowance.
    crate::work::count(crate::work::Op::RedrawMaterial);
    crate::native::redraw(
        window,
        RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
    );
    true
}

fn extend_frame(window: HWND, inset: i32) {
    let margins = MARGINS {
        cxLeftWidth: inset,
        cxRightWidth: inset,
        cyTopHeight: inset,
        cyBottomHeight: inset,
    };
    // SAFETY: DWM copies the margins before returning.
    unsafe { DwmExtendFrameIntoClientArea(window, &margins) };
}

/// Forget a destroyed window's ground.
pub(crate) fn forget(window: HWND) {
    GROUNDS.with_borrow_mut(|grounds| grounds.remove(&(window as usize)));
}

/// Store a newly baked window shader backdrop, or clear it when baking failed.
pub(crate) fn set_image(window: HWND, pixels: Option<Arc<Pixels>>) {
    let changed = GROUNDS.with_borrow_mut(|grounds| {
        let Some(ground) = grounds.get_mut(&(window as usize)) else {
            return false;
        };
        let had = ground.image.is_some();
        ground.image = pixels.and_then(|pixels| Image::new(pixels, ground.key));
        had || ground.image.is_some()
    });
    if changed {
        crate::native::redraw(window, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
    }
}

/// Whether `window` shows a baked shader backdrop now.
#[cfg(test)]
pub(crate) fn baked(window: HWND) -> bool {
    GROUNDS.with_borrow(|grounds| {
        grounds
            .get(&(window as usize))
            .is_some_and(|ground| ground.image.is_some())
    })
}

/// Paint `window`'s ground for `WM_ERASEBKGND` and say whether it has one.
pub(crate) fn paint(window: HWND, dc: HDC) -> bool {
    GROUNDS.with_borrow(|grounds| {
        let Some(ground) = grounds.get(&(window as usize)) else {
            return false;
        };
        let mut client = RECT::default();
        // SAFETY: The DC belongs to this window's erase or print.
        unsafe {
            GetClientRect(window, &mut client);
            let on_screen = WindowFromDC(dc) == window;
            if let Some(image) = &ground.image {
                if (image.width, image.height) == (client.right, client.bottom) {
                    BitBlt(dc, 0, 0, image.width, image.height, image.dc, 0, 0, SRCCOPY);
                } else {
                    let mode = SetStretchBltMode(dc, HALFTONE as _);
                    SetBrushOrgEx(dc, 0, 0, null_mut());
                    StretchBlt(
                        dc,
                        0,
                        0,
                        client.right,
                        client.bottom,
                        image.dc,
                        0,
                        0,
                        image.width,
                        image.height,
                        SRCCOPY,
                    );
                    SetStretchBltMode(dc, mode);
                }
            } else {
                let color = if ground.material.system() && on_screen {
                    0
                } else {
                    ground.key
                };
                SetDCBrushColor(dc, color);
                FillRect(dc, &client, GetStockObject(DC_BRUSH) as HBRUSH);
            }
        }
        true
    })
}

/// Sample the baked window shader backdrop pixels under `rect` of `hwnd`,
/// top-down little-endian `[B, G, R, A]`.
pub(crate) fn backdrop_under(hwnd: HWND, rect: RECT, fill: COLORREF) -> Option<Vec<u32>> {
    let root = root_of(hwnd);
    GROUNDS.with_borrow(|grounds| {
        let ground = grounds.get(&(root as usize))?;
        if ground.key != fill {
            return None;
        }
        let image = ground.image.as_ref()?;
        let mut origin = POINT::default();
        let mut client = RECT::default();
        // SAFETY: Both windows are live on this thread.
        unsafe {
            MapWindowPoints(hwnd, root, &mut origin, 1);
            GetClientRect(root, &mut client);
            GdiFlush();
        }
        if client.right <= 0 || client.bottom <= 0 {
            return None;
        }
        // SAFETY: The DIB section holds width * height pixels while the image lives.
        let bits = unsafe {
            std::slice::from_raw_parts(image.bits, (image.width * image.height) as usize)
        };
        let sample = |x: i32, y: i32| {
            let x = (x * image.width / client.right).clamp(0, image.width - 1);
            let y = (y * image.height / client.bottom).clamp(0, image.height - 1);
            bits[(y * image.width + x) as usize]
        };
        let mut pixels = Vec::with_capacity(
            ((rect.right - rect.left).max(0) * (rect.bottom - rect.top).max(0)) as usize,
        );
        for y in rect.top..rect.bottom {
            for x in rect.left..rect.right {
                pixels.push(sample(origin.x + x, origin.y + y));
            }
        }
        Some(pixels)
    })
}

/// The resolved ground behind an HWND for software premultiplied BGRA compositing.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum ChildBackdrop {
    /// Top-down `w * h` pixels (`0xAARRGGBB` / little-endian `[B, G, R, A]`).
    Baked(Vec<u32>),
    /// Solid `BGR` `[b, g, r]` fallback color.
    Solid([u8; 3]),
}

/// Convert a Win32 `COLORREF` (`0x00BBGGRR`) to `[b, g, r]`.
#[inline]
const fn colorref_to_bgr(color: COLORREF) -> [u8; 3] {
    [
        ((color >> 16) & 0xFF) as u8,
        ((color >> 8) & 0xFF) as u8,
        (color & 0xFF) as u8,
    ]
}

/// Resolve the ground surface for `hwnd` (`width` x `height` client pixels)
/// for software premultiplied BGRA compositing.
pub(crate) fn child_backdrop(hwnd: HWND, width: u32, height: u32) -> Option<ChildBackdrop> {
    if hwnd.is_null() || width == 0 || height == 0 {
        return None;
    }
    let width_i32 = i32::try_from(width).ok()?;
    let height_i32 = i32::try_from(height).ok()?;

    let root = root_of(hwnd);
    let fill = super::props::colors(hwnd)
        .map(|c| c.background)
        .or_else(|| {
            (!root.is_null())
                .then(|| current(root))
                .flatten()
                .map(|(_, key)| key)
        })?;

    let rect = RECT {
        left: 0,
        top: 0,
        right: width_i32,
        bottom: height_i32,
    };
    if let Some(pixels) = backdrop_under(hwnd, rect, fill) {
        return Some(ChildBackdrop::Baked(pixels));
    }
    Some(ChildBackdrop::Solid(colorref_to_bgr(fill)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::backdrop::Material;
    use crate::raster::Pixels;

    #[test]
    fn colorref_to_bgr_unpacks_win32_bgr_order() {
        assert_eq!(colorref_to_bgr(0x0012_3456), [0x12, 0x34, 0x56]);
        assert_eq!(colorref_to_bgr(0x00F3_F3F3), [0xF3, 0xF3, 0xF3]);
        assert_eq!(colorref_to_bgr(0x0000_00FF), [0x00, 0x00, 0xFF]);
    }

    #[test]
    fn child_backdrop_returns_none_for_null_or_zero_size() {
        assert_eq!(child_backdrop(null_mut(), 16, 16), None);
        crate::window::register_test_class();
        let window = crate::window::create_window("backdrop-zero").unwrap();
        assert_eq!(child_backdrop(window.0, 0, 16), None);
        assert_eq!(child_backdrop(window.0, 16, 0), None);
        assert_eq!(child_backdrop(window.0, 16, 16), None);
    }

    #[test]
    fn palette_change_keeps_the_dwm_material_and_avoids_frame_erase() {
        use crate::work::{Op, measure};
        crate::window::register_test_class();
        let window = crate::window::create_window("palette-switch").unwrap();
        for material in [Material::Mica, Material::MicaAlt, Material::Acrylic] {
            let (_, switch) = measure(|| apply(window.0, Some((material, 0x00F3_F3F3))));
            assert_eq!(switch.get(Op::DwmSet), 1);
            let palette = Some((material, 0x00FB_F3F4));
            let (changed, work) = measure(|| apply(window.0, palette));
            assert!(changed);
            assert_eq!(current(window.0), palette);
            assert!(!apply(window.0, palette));
            work.at_most(&[(Op::DwmSet, 0), (Op::Redraw, 0)]);
        }
        let (_, exit) = measure(|| apply(window.0, None));
        assert_eq!(exit.get(Op::DwmSet), 1);
    }

    #[test]
    fn translucent_shader_blends_against_the_new_palette_without_a_rebake() {
        crate::window::register_test_class();
        let window = crate::window::create_window("shader-palette").unwrap();
        let pixels = Arc::new(Pixels {
            width: 1,
            height: 1,
            bgra: vec![10, 20, 30, 128],
        });
        apply(window.0, Some((Material::Shader, 0)));
        set_image(window.0, Some(pixels));
        for (key, expected) in [(0x00FF_FFFF, [137, 147, 157, 255]), (0, [10, 20, 30, 255])] {
            assert!(apply(window.0, Some((Material::Shader, key))));
            assert_eq!(
                child_backdrop(window.0, 1, 1),
                Some(ChildBackdrop::Baked(vec![u32::from_le_bytes(expected)]))
            );
        }
        apply(window.0, Some((Material::Mica, 0)));
        assert!(!baked(window.0));
        forget(window.0);
    }

    #[test]
    fn child_backdrop_resolves_baked_shader_and_solid_fallback() {
        crate::window::register_test_class();
        let window = crate::window::create_window("window-backdrop").unwrap();
        // SAFETY: `window` belongs to this thread.
        unsafe {
            MoveWindow(window.0, 0, 0, 120, 120, 0);
        }
        assert_eq!(child_backdrop(window.0, 4, 4), None);

        let window_key: COLORREF = 0x00F3_F3F3;
        apply(window.0, Some((Material::Shader, window_key)));
        assert_eq!(
            child_backdrop(window.0, 4, 4),
            Some(ChildBackdrop::Solid([0xF3, 0xF3, 0xF3]))
        );

        let baked = Pixels {
            width: 16,
            height: 16,
            bgra: [0x20u8, 0x60, 0xD0, 0xFF].repeat(16 * 16),
        };
        let opaque = Arc::new(baked);
        set_image(window.0, Some(Arc::clone(&opaque)));
        assert_eq!(Arc::strong_count(&opaque), 1);
        assert!(apply(window.0, Some((Material::Shader, 0x0020_2020))));

        let expected_px = u32::from_le_bytes([0x20, 0x60, 0xD0, 0xFF]);
        assert_eq!(
            child_backdrop(window.0, 4, 4),
            Some(ChildBackdrop::Baked(vec![expected_px; 16]))
        );
        forget(window.0);
    }
}
