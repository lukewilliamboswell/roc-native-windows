//! The window ground under a backdrop.
//!
//! A window with a backdrop paints its own client area with the backdrop:
//! black for a system material, which DWM's extended frame replaces with
//! Mica or Acrylic, or the cached bitmap a shader backdrop baked. Every
//! control on it is a layered child window (Windows 8 and later) whose
//! pixels in the palette's ground key color are transparent, so labels,
//! transparent panels, rounded corners and shadows show the backdrop while
//! cards and fields stay opaque. Layered children are composited by DWM and
//! keep their own surfaces, so they need no repaint when the ground does,
//! and classic controls that draw outside `WM_PAINT` (edits, lists) keep
//! working.
//!
//! Captures through `WM_PRINT` see the same picture: the window prints its
//! ground (the solid key color in place of a system material, which only
//! DWM can draw) and the capture applies each child's color key.

use crate::backdrop::Material;
use crate::raster::Pixels;
use std::cell::RefCell;
use std::collections::HashMap;
use std::ptr::null_mut;
use std::sync::OnceLock;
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

/// The layered attributes a keyed child carries.
const KEYED: u32 = LWA_COLORKEY | LWA_ALPHA;

struct Ground {
    material: Material,
    key: COLORREF,
    image: Option<Image>,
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
}

impl Image {
    fn new(pixels: &Pixels, behind: COLORREF) -> Option<Self> {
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
            // The shader returns premultiplied color: composite whatever it
            // leaves uncovered over the ground color.
            for (out, pixel) in target
                .as_chunks_mut::<4>()
                .0
                .iter_mut()
                .zip(pixels.bgra.as_chunks::<4>().0)
            {
                let open = 255 - u32::from(pixel[3]);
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

/// Whether DWM draws system backdrops: Windows 11 22H2 or later. The
/// registry reports the real build whatever the executable's manifest says.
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
            if entry.material != material || entry.key != key {
                entry.image = None;
            }
            entry.material = material;
            entry.key = key;
        }
        None => {
            grounds.remove(&(window as usize));
        }
    });
    let was_system = previous.is_some_and(|(material, _)| material.system());
    if let Some(kind) = ground.and_then(|(material, _)| material.dwm_type()) {
        crate::native::dwm_set_dword(window, DWMWA_SYSTEMBACKDROP_TYPE as u32, kind);
        extend_frame(window, -1);
    } else if was_system {
        crate::native::dwm_set_dword(window, DWMWA_SYSTEMBACKDROP_TYPE as u32, DWMSBT_AUTO as u32);
        extend_frame(window, 0);
    }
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

/// Show a newly baked shader backdrop, or the solid ground again when the
/// bake failed. Keyed controls show it as it is; texts and transparent
/// panels, which paint the backdrop under them, repaint.
pub(crate) fn set_image(window: HWND, pixels: Option<&Pixels>) {
    let changed = GROUNDS.with_borrow_mut(|grounds| {
        let Some(ground) = grounds.get_mut(&(window as usize)) else {
            return false;
        };
        let had = ground.image.is_some();
        ground.image = pixels.and_then(|pixels| Image::new(pixels, ground.key));
        had || ground.image.is_some()
    });
    if changed {
        repaint_all(window);
    }
}

/// Repaint the controls after layout moved some over a shader backdrop. A
/// layered child keeps its pixels when it moves, but a text or image that
/// paints the backdrop under it must paint the part under its new place.
pub(crate) fn moved(window: HWND) {
    if baked(window) {
        repaint_all(window);
    }
}

/// Repaint `hwnd`'s ground and every control on it now, as the external
/// `RedrawWindow` a resize needs: layered children keep their pixels until
/// told, and the ground under keyed pixels must match what they paint.
fn repaint_all(hwnd: HWND) {
    crate::native::redraw(
        hwnd,
        RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW,
    );
}

/// Whether a control painting `fill` sits on a baked shader backdrop.
pub(crate) fn baked_under(hwnd: HWND, fill: COLORREF) -> bool {
    // SAFETY: GetAncestor only reads the window hierarchy.
    let root = unsafe { GetAncestor(hwnd, GA_ROOT) };
    GROUNDS.with_borrow(|grounds| {
        grounds
            .get(&(root as usize))
            .is_some_and(|ground| ground.key == fill && ground.image.is_some())
    })
}

/// Whether `window` shows a baked shader backdrop now.
pub(crate) fn baked(window: HWND) -> bool {
    GROUNDS.with_borrow(|grounds| {
        grounds
            .get(&(window as usize))
            .is_some_and(|ground| ground.image.is_some())
    })
}

/// Paint `window`'s ground for `WM_ERASEBKGND` and say whether it has one.
/// On screen a system material paints black, which the extended frame
/// shows as the material; a print paints the solid ground instead.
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
                    // A bake reduced to fit, or one for the previous size
                    // while the next bakes.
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

/// Paint the part of a baked shader backdrop that lies under `rect` of a
/// control on the window ground, so text and transparent panels draw over
/// the backdrop itself rather than over the key. Says whether it painted:
/// not for a fill other than the ground's, nor before a bake shows.
pub(crate) fn paint_under(hwnd: HWND, dc: HDC, rect: RECT, fill: COLORREF) -> bool {
    // SAFETY: GetAncestor only reads the window hierarchy.
    let root = unsafe { GetAncestor(hwnd, GA_ROOT) };
    GROUNDS.with_borrow(|grounds| {
        let Some(ground) = grounds.get(&(root as usize)) else {
            return false;
        };
        let Some(image) = ground.image.as_ref().filter(|_| ground.key == fill) else {
            return false;
        };
        let mut origin = POINT::default();
        let mut client = RECT::default();
        // SAFETY: Both windows are live on this thread and `dc` paints `hwnd`.
        unsafe {
            MapWindowPoints(hwnd, root, &mut origin, 1);
            GetClientRect(root, &mut client);
            let (x, y) = (origin.x + rect.left, origin.y + rect.top);
            let (width, height) = (rect.right - rect.left, rect.bottom - rect.top);
            if (image.width, image.height) == (client.right, client.bottom) {
                BitBlt(
                    dc, rect.left, rect.top, width, height, image.dc, x, y, SRCCOPY,
                );
            } else if client.right > 0 && client.bottom > 0 {
                let across = |at: i32, extent: i32, of: i32| at * extent / of;
                let mode = SetStretchBltMode(dc, HALFTONE as _);
                StretchBlt(
                    dc,
                    rect.left,
                    rect.top,
                    width,
                    height,
                    image.dc,
                    across(x, image.width, client.right),
                    across(y, image.height, client.bottom),
                    across(width, image.width, client.right).max(1),
                    across(height, image.height, client.bottom).max(1),
                    SRCCOPY,
                );
                SetStretchBltMode(dc, mode);
            }
        }
        true
    })
}

/// The baked backdrop pixels under `rect` of a control on the window
/// ground, blue first in top-down rows, for painting that blends with the
/// backdrop itself, such as a card's anti-aliased corners and its shadow.
/// `None` for a fill other than the ground's, or before a bake shows.
pub(crate) fn backdrop_under(hwnd: HWND, rect: RECT, fill: COLORREF) -> Option<Vec<u32>> {
    // SAFETY: GetAncestor only reads the window hierarchy.
    let root = unsafe { GetAncestor(hwnd, GA_ROOT) };
    GROUNDS.with_borrow(|grounds| {
        let ground = grounds.get(&(root as usize))?;
        let image = ground.image.as_ref().filter(|_| ground.key == fill)?;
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
        // SAFETY: The DIB section holds width * height pixels while the
        // image lives, and GDI finished writing it.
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

/// Repaint after `hwnd`, the window or a scroll view in it, scrolled its
/// pixels and moved its children over a shader backdrop: the backdrop stays
/// put, so the ground and the texts that paint it under them draw again.
pub(crate) fn scrolled(hwnd: HWND) {
    // SAFETY: GetAncestor only reads the window hierarchy.
    if baked(unsafe { GetAncestor(hwnd, GA_ROOT) }) {
        repaint_all(hwnd);
    }
}

/// Make every control on `window` a keyed layered child when `key` is
/// set, or an ordinary child again when it is not. Scroll views hold their
/// own children, which are keyed too.
pub(crate) fn layer_children(window: HWND, key: Option<COLORREF>) {
    // SAFETY: The window and its children live on this thread.
    unsafe {
        let mut child = GetWindow(window, GW_CHILD);
        while !child.is_null() {
            layer(child, key);
            if scroll_container(child) {
                layer_children(child, key);
            }
            child = GetWindow(child, GW_HWNDNEXT);
        }
    }
}

fn scroll_container(hwnd: HWND) -> bool {
    let mut name = [0u16; 16];
    // SAFETY: The buffer length is passed with it.
    let length = unsafe { GetClassNameW(hwnd, name.as_mut_ptr(), name.len() as i32) };
    length > 0 && String::from_utf16_lossy(&name[..length as usize]) == "RocScrollView"
}

/// Key one child, or clear its layering.
fn layer(hwnd: HWND, key: Option<COLORREF>) {
    // SAFETY: The child lives on this thread; the attribute reads write
    // only the locals.
    unsafe {
        let style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
        let layered = style & WS_EX_LAYERED != 0;
        match key {
            Some(key) => {
                if layered {
                    let (mut current, mut alpha, mut flags) = (0, 0, 0);
                    if GetLayeredWindowAttributes(hwnd, &mut current, &mut alpha, &mut flags) != 0
                        && flags == KEYED
                        && current == key
                        && alpha == 255
                    {
                        return;
                    }
                } else {
                    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (style | WS_EX_LAYERED) as isize);
                }
                SetLayeredWindowAttributes(hwnd, key, 255, KEYED);
            }
            None if layered => {
                SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (style & !WS_EX_LAYERED) as isize);
                crate::native::redraw(
                    hwnd,
                    RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
                );
            }
            None => {}
        }
    }
}

/// The color key a capture applies to `child`'s printed pixels.
pub(crate) fn child_key(child: HWND) -> Option<COLORREF> {
    // SAFETY: The reads write only the locals.
    unsafe {
        if GetWindowLongPtrW(child, GWL_EXSTYLE) as u32 & WS_EX_LAYERED == 0 {
            return None;
        }
        let (mut key, mut alpha, mut flags) = (0, 0, 0);
        (GetLayeredWindowAttributes(child, &mut key, &mut alpha, &mut flags) != 0
            && flags & LWA_COLORKEY != 0)
            .then_some(key)
    }
}
