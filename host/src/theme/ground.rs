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
use std::collections::{HashMap, HashSet};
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

/// A backdrop and the window that shows it: a whole window's, or a
/// card's own (`Ui.PanelSurface.ShaderSurface`).
struct Ground {
    material: Material,
    key: COLORREF,
    image: Option<Image>,
    /// The top-level window the owner belongs to.
    root: usize,
}

/// The ground in `root` keyed on `fill` that shows a bake, by owner.
fn find(grounds: &HashMap<usize, Ground>, root: HWND, fill: COLORREF) -> Option<(HWND, &Image)> {
    grounds.iter().find_map(|(&owner, ground)| {
        (ground.root == root as usize && ground.key == fill)
            .then_some(())
            .and(ground.image.as_ref())
            .map(|image| (owner as HWND, image))
    })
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
                root: window as usize,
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
    LAYERED_COUNTS.with_borrow_mut(|counts| counts.remove(&(window as usize)));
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
        let root = root_of(window);
        if root == window {
            repaint_all(window);
        } else {
            // A card's bake repaints the card and what sits on it.
            let mut rect = RECT::default();
            // SAFETY: Both windows are live on this thread.
            unsafe {
                GetClientRect(window, &mut rect);
                MapWindowPoints(window, root, (&raw mut rect).cast::<POINT>(), 2);
            }
            crate::native::redraw_parts(
                root,
                &[rect],
                RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN,
            );
        }
    }
}

/// Give a card its own shader backdrop keyed on `key`, or take it away.
pub(crate) fn apply_card(card: HWND, key: Option<COLORREF>) {
    GROUNDS.with_borrow_mut(|grounds| match key {
        Some(key) => {
            let entry = grounds.entry(card as usize).or_insert(Ground {
                material: Material::Shader,
                key,
                image: None,
                root: root_of(card) as usize,
            });
            if entry.key != key {
                entry.key = key;
                entry.image = None;
            }
        }
        None => {
            grounds.remove(&(card as usize));
        }
    });
}

/// The keys of the cards in `window` that show their own backdrop.
fn card_keys(window: HWND) -> Vec<COLORREF> {
    GROUNDS.with_borrow(|grounds| {
        grounds
            .iter()
            .filter(|&(&owner, ground)| ground.root == window as usize && owner != window as usize)
            .map(|(_, ground)| ground.key)
            .collect()
    })
}

/// Repaint what layout moved over a shader backdrop. A layered child keeps
/// its pixels when it moves, so only the parts of moved controls that paint
/// the backdrop under them need painting again: a text's or image's whole
/// area, a card's corners and shadow. Controls that only key the backdrop
/// through, and everything inside cards, keep their pixels.
pub(crate) fn moved(window: HWND, controls: &[HWND]) {
    if !any_baked(window) || controls.is_empty() {
        return;
    }
    let moved_set: Option<HashSet<usize>> =
        (controls.len() > 8).then(|| controls.iter().map(|&hwnd| hwnd as usize).collect());
    let contains = |hwnd: HWND| match &moved_set {
        Some(set) => set.contains(&(hwnd as usize)),
        None => controls.contains(&hwnd),
    };
    let painters = PAINTERS.with_borrow(|painters| {
        if painters.is_empty() {
            return Vec::new();
        }
        painters
            .iter()
            .filter(|&(&painter, _)| {
                let mut at = painter as HWND;
                while !at.is_null() {
                    if contains(at) {
                        return true;
                    }
                    if at == window {
                        break;
                    }
                    // SAFETY: GetParent only reads the window hierarchy; a
                    // destroyed handle returns null and ends the walk.
                    at = unsafe { GetParent(at) };
                }
                false
            })
            .map(|(&painter, &band)| (painter as HWND, band))
            .collect::<Vec<_>>()
    });
    repaint_painters(window, &painters);
}

/// Invalidate the parts of `painters` that show the backdrop, and the ground
/// under them, for `WM_PAINT` after the sync or scroll.
fn repaint_painters(window: HWND, painters: &[(HWND, i32)]) {
    let mut parts = Vec::new();
    for &(painter, band) in painters {
        let mut rect = RECT::default();
        // SAFETY: Both windows are live on this thread; the points are
        // writable.
        unsafe {
            if IsWindow(painter) == 0 || IsWindowVisible(painter) == 0 {
                continue;
            }
            GetClientRect(painter, &mut rect);
            MapWindowPoints(painter, window, (&raw mut rect).cast::<POINT>(), 2);
        }
        if band <= 0 || band * 2 >= (rect.right - rect.left).min(rect.bottom - rect.top) {
            parts.push(rect);
        } else {
            parts.extend([
                RECT {
                    bottom: rect.top + band,
                    ..rect
                },
                RECT {
                    top: rect.bottom - band,
                    ..rect
                },
                RECT {
                    right: rect.left + band,
                    ..rect
                },
                RECT {
                    left: rect.right - band,
                    ..rect
                },
            ]);
        }
    }
    let mut client = RECT::default();
    // SAFETY: The window is live on this thread.
    unsafe { GetClientRect(window, &mut client) };
    // Only what shows needs painting.
    parts.retain_mut(|part| {
        part.left = part.left.max(0);
        part.top = part.top.max(0);
        part.right = part.right.min(client.right);
        part.bottom = part.bottom.min(client.bottom);
        part.left < part.right && part.top < part.bottom
    });
    if parts.is_empty() {
        return;
    }
    #[cfg(test)]
    REPAINTED.with(|area| {
        area.set(
            area.get()
                + parts
                    .iter()
                    .map(|part| {
                        i64::from(part.right - part.left) * i64::from(part.bottom - part.top)
                    })
                    .sum::<i64>(),
        )
    });
    crate::native::redraw_parts(window, &parts, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}

thread_local! {
    /// Controls that paint the backdrop under them, by handle, with the
    /// width of the edge band that does (0 for the whole control).
    static PAINTERS: RefCell<HashMap<usize, i32>> = RefCell::new(HashMap::new());
}

#[cfg(test)]
thread_local! {
    /// The pixel area the backdrop repaints covered, for the work tests.
    pub(crate) static REPAINTED: std::cell::Cell<i64> = const { std::cell::Cell::new(0) };
}

/// Remember that `hwnd` painted the backdrop under it, in a band this wide
/// along its edges or (0) all over.
fn note_painter(hwnd: HWND, band: i32) {
    PAINTERS.with_borrow_mut(|painters| {
        let entry = painters.entry(hwnd as usize).or_insert(band);
        if *entry != 0 && (band == 0 || band > *entry) {
            *entry = band;
        }
    });
}

/// Forget a control that no longer paints, such as a destroyed one.
pub(crate) fn forget_painter(hwnd: HWND) {
    PAINTERS.with_borrow_mut(|painters| painters.remove(&(hwnd as usize)));
}

/// Invalidate `hwnd`'s ground and every control on it for `WM_PAINT`:
/// layered children keep their pixels until told, and the ground under
/// keyed pixels must match what they paint.
fn repaint_all(hwnd: HWND) {
    crate::native::redraw(hwnd, RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN);
}

/// Whether a control painting `fill` sits on a baked shader backdrop.
pub(crate) fn baked_under(hwnd: HWND, fill: COLORREF) -> bool {
    let root = root_of(hwnd);
    GROUNDS.with_borrow(|grounds| find(grounds, root, fill).is_some())
}

/// Whether the window or any card in it shows a baked backdrop.
fn any_baked(window: HWND) -> bool {
    GROUNDS.with_borrow(|grounds| {
        grounds
            .values()
            .any(|ground| ground.root == window as usize && ground.image.is_some())
    })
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
    let root = root_of(hwnd);
    GROUNDS.with_borrow(|grounds| {
        let Some((owner, image)) = find(grounds, root, fill) else {
            return false;
        };
        // A card painting its own backdrop moves with it.
        if owner != hwnd {
            note_painter(hwnd, 0);
        }
        let mut origin = POINT::default();
        let mut client = RECT::default();
        // SAFETY: Both windows are live on this thread and `dc` paints `hwnd`.
        unsafe {
            MapWindowPoints(hwnd, owner, &mut origin, 1);
            GetClientRect(owner, &mut client);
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
    let root = root_of(hwnd);
    GROUNDS.with_borrow(|grounds| {
        let (owner, image) = find(grounds, root, fill)?;
        if owner != hwnd {
            note_painter(
                hwnd,
                (rect.right - rect.left).min(rect.bottom - rect.top).max(1),
            );
        }
        let mut origin = POINT::default();
        let mut client = RECT::default();
        // SAFETY: Both windows are live on this thread.
        unsafe {
            MapWindowPoints(hwnd, owner, &mut origin, 1);
            GetClientRect(owner, &mut client);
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
    let root = unsafe { GetAncestor(hwnd, GA_ROOT) };
    if !any_baked(root) {
        return;
    }
    // The window's own scroll shifted its ground; a scroll view's ground
    // is the key, which shifts to itself.
    if root == hwnd {
        crate::native::redraw(root, RDW_INVALIDATE | RDW_ERASE);
    }
    moved(root, &[hwnd]);
}

/// The layering state currently applied to a child HWND.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum LayerState {
    /// Layered opaque (`WS_EX_LAYERED` with `LWA_ALPHA` = 255): insulates a
    /// control on an opaque card from `DwmExtendFrameIntoClientArea(-1)` and
    /// keeps it composited above its layered sibling card.
    Opaque,
    /// Layered color-keyed (`WS_EX_LAYERED` with `LWA_COLORKEY | LWA_ALPHA`).
    Keyed(COLORREF),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct LayeredEntry {
    state: LayerState,
    parent: usize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct OuterSurface {
    background: COLORREF,
    /// Whether this HWND paints a baked shader backdrop directly into its own
    /// DC (`paint_under` / `backdrop_under`), so it needs no `WS_EX_LAYERED`
    /// color-keying on `Material::Shader` backdrops.
    self_paints_shader: bool,
}

thread_local! {
    /// Applied layering state per child HWND, avoiding redundant Win32
    /// `GetWindowLongPtrW` / `GetLayeredWindowAttributes` / `SetLayeredWindowAttributes`
    /// queries and calls on unchanged children.
    static LAYERED: RefCell<HashMap<usize, LayeredEntry>> = RefCell::new(HashMap::new());
    /// Number of currently layered direct children per parent HWND, so
    /// `layer_within` and `invalidate_layered_descendants` can skip subtrees
    /// (such as `RocScrollView` children) in O(1) when none are layered.
    static LAYERED_COUNTS: RefCell<HashMap<usize, usize>> = RefCell::new(HashMap::new());
    /// Container (outer) background surface recorded for each styled control
    /// HWND, so opaque-card and self-painting controls avoid unnecessary
    /// `WS_EX_LAYERED` surfaces on shader backdrops and use `LWA_ALPHA` on
    /// system backdrops.
    static OUTER_BG: RefCell<HashMap<usize, OuterSurface>> = RefCell::new(HashMap::new());
}

fn adjust_parent_count(parent: usize, delta: isize) {
    LAYERED_COUNTS.with_borrow_mut(|counts| {
        if delta > 0 {
            *counts.entry(parent).or_insert(0) += delta as usize;
        } else if let Some(count) = counts.get_mut(&parent) {
            *count = count.saturating_sub((-delta) as usize);
            if *count == 0 {
                counts.remove(&parent);
            }
        }
    });
}

/// Record the container background color that `hwnd` visually sits on, and
/// whether `hwnd` paints a baked shader backdrop directly into its own DC.
pub(crate) fn set_outer_bg(hwnd: HWND, background: COLORREF, self_paints_shader: bool) {
    if hwnd.is_null() {
        return;
    }
    OUTER_BG.with_borrow_mut(|map| {
        map.insert(
            hwnd as usize,
            OuterSurface {
                background,
                self_paints_shader,
            },
        );
    });
}

fn outer_surface_of(hwnd: HWND) -> Option<OuterSurface> {
    OUTER_BG
        .with_borrow(|map| map.get(&(hwnd as usize)).copied())
        .or_else(|| {
            super::props::colors(hwnd).map(|colors| OuterSurface {
                background: colors.background,
                self_paints_shader: false,
            })
        })
}

/// Update parent bookkeeping when a child control is reparented.
pub(crate) fn reparented(hwnd: HWND, new_parent: HWND) {
    if hwnd.is_null() {
        return;
    }
    let next = new_parent as usize;
    LAYERED.with_borrow_mut(|layered| {
        if let Some(entry) = layered.get_mut(&(hwnd as usize))
            && entry.parent != next
        {
            adjust_parent_count(entry.parent, -1);
            entry.parent = next;
            adjust_parent_count(next, 1);
        }
    });
}

/// Forget cached ground, outer-background, painter, and layer state for a
/// child HWND about to be destroyed.
pub(crate) fn forget_child(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    let key = hwnd as usize;
    OUTER_BG.with_borrow_mut(|map| map.remove(&key));
    PAINTERS.with_borrow_mut(|painters| painters.remove(&key));
    LAYERED_COUNTS.with_borrow_mut(|counts| counts.remove(&key));
    LAYERED.with_borrow_mut(|layered| {
        if let Some(entry) = layered.remove(&key) {
            adjust_parent_count(entry.parent, -1);
        }
    });
}

/// Whether `parent` currently has any direct `WS_EX_LAYERED` child tracked by
/// `ground`.
pub(crate) fn has_layered_children(parent: HWND) -> bool {
    LAYERED_COUNTS.with_borrow(|counts| counts.get(&(parent as usize)).copied().unwrap_or(0) > 0)
}

/// Layer the children of `window` that require `WS_EX_LAYERED` for `ground` or
/// any active shader cards, and remove `WS_EX_LAYERED` from the rest.
///
/// - On system backdrops (`Mica`, `MicaAlt`, `Acrylic`), `DwmExtendFrameIntoClientArea(-1)`
///   is active, so every direct child needs `WS_EX_LAYERED`: keyed on the
///   ground (`LWA_COLORKEY | LWA_ALPHA`) and opaque (`LWA_ALPHA`) on cards.
/// - On `Material::Shader` backdrops, the top-level window keeps an ordinary
///   opaque frame (no `DwmExtendFrameIntoClientArea`), so opaque-card controls
///   and controls that paint the baked shader directly (`Panel`, `Text`,
///   `Icon`, `Divider`, `Image`, `InfoBar`, `Expander`, `SearchBox` frame,
///   buttons, switches, checkboxes, radios, links, tabs, toolbars, sliders,
///   progress bars, badges, and drop targets) stay plain unlayered HWNDs,
///   avoiding both per-child DWM redirection surfaces and `LWA_COLORKEY`
///   click-through hit-test holes. Only other controls sitting directly on the
///   shader ground or a shader card are color-keyed.
/// - Inside a layered `RocScrollView`, non-layered children render directly
///   into the scroll view's single redirection surface and inherit its key.
pub(crate) fn layer_children(window: HWND, ground: Option<(Material, COLORREF)>) {
    let cards = card_keys(root_of(window));
    layer_within(window, None, ground, &cards);
}

fn desired_layer(
    child: HWND,
    parent_layer: Option<LayerState>,
    ground: Option<(Material, COLORREF)>,
    cards: &[COLORREF],
) -> Option<LayerState> {
    let system_backdrop = ground.is_some_and(|(material, _)| material.system());
    let key = ground.map(|(_, key)| key);
    let surface = if parent_layer.is_none() || !cards.is_empty() {
        outer_surface_of(child)
    } else {
        None
    };
    let outer_bg = surface.map(|s| s.background);
    let self_paints = surface.is_some_and(|s| s.self_paints_shader);
    let on_card = if cards.is_empty() {
        None
    } else {
        outer_bg.filter(|fill| cards.contains(fill))
    };
    if let Some(card_key) = on_card {
        if parent_layer == Some(LayerState::Keyed(card_key)) {
            None
        } else if self_paints {
            (parent_layer.is_none() && system_backdrop).then_some(LayerState::Opaque)
        } else {
            Some(LayerState::Keyed(card_key))
        }
    } else if parent_layer.is_some() {
        // Inside a layered RocScrollView: non-layered children draw
        // directly into the scroll view's redirection surface and
        // inherit its color key / opacity.
        None
    } else if let Some(wk) = key {
        if system_backdrop {
            if outer_bg.is_none_or(|bg| bg == wk) {
                Some(LayerState::Keyed(wk))
            } else {
                Some(LayerState::Opaque)
            }
        } else if outer_bg.is_none_or(|bg| bg == wk) && !self_paints {
            Some(LayerState::Keyed(wk))
        } else {
            None
        }
    } else {
        None
    }
}

/// Layer each child of `parent` according to `parent_layer` (when `parent` is
/// itself a layered `RocScrollView`), the window `ground`, and any shader
/// `cards`.
fn layer_within(
    parent: HWND,
    parent_layer: Option<LayerState>,
    ground: Option<(Material, COLORREF)>,
    cards: &[COLORREF],
) {
    // SAFETY: The window and its children live on this thread.
    unsafe {
        let mut child = GetWindow(parent, GW_CHILD);
        while !child.is_null() {
            let desired = desired_layer(child, parent_layer, ground, cards);
            layer(child, parent, desired);
            if crate::controls::scroll_view::is_scroll_view(child) {
                let effective = desired.or(parent_layer);
                if effective.is_none() || !cards.is_empty() || has_layered_children(child) {
                    layer_within(child, effective, ground, cards);
                }
            }
            child = GetWindow(child, GW_HWNDNEXT);
        }
    }
}

/// Apply `desired` layering state to `hwnd` under `parent`, using the
/// thread-local cache to skip unchanged children with zero Win32 calls.
fn layer(hwnd: HWND, parent: HWND, desired: Option<LayerState>) {
    let key = hwnd as usize;
    let cached = LAYERED.with_borrow(|map| map.get(&key).copied());
    match (cached, desired) {
        (None, None) => return,
        (Some(entry), Some(target)) if entry.state == target => {
            if entry.parent != parent as usize {
                reparented(hwnd, parent);
            }
            return;
        }
        _ => {}
    }
    // SAFETY: The child lives on this thread.
    unsafe {
        match desired {
            Some(target) => {
                let already_layered = if cached.is_some() {
                    true
                } else {
                    let style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
                    if style & WS_EX_LAYERED != 0 {
                        true
                    } else {
                        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (style | WS_EX_LAYERED) as isize);
                        GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_LAYERED != 0
                    }
                };
                if !already_layered {
                    // Process manifest does not enable layered child windows.
                    return;
                }
                match target {
                    LayerState::Keyed(color_key) => {
                        SetLayeredWindowAttributes(hwnd, color_key, 255, KEYED);
                    }
                    LayerState::Opaque => {
                        SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
                    }
                }
                LAYERED.with_borrow_mut(|layered| {
                    let parent_id = parent as usize;
                    if let Some(old) = layered.insert(
                        key,
                        LayeredEntry {
                            state: target,
                            parent: parent_id,
                        },
                    ) {
                        if old.parent != parent_id {
                            adjust_parent_count(old.parent, -1);
                            adjust_parent_count(parent_id, 1);
                        }
                    } else {
                        adjust_parent_count(parent_id, 1);
                    }
                });
            }
            None => {
                let style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
                if style & WS_EX_LAYERED != 0 {
                    SetWindowLongPtrW(hwnd, GWL_EXSTYLE, (style & !WS_EX_LAYERED) as isize);
                    crate::native::redraw(
                        hwnd,
                        RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
                    );
                }
                LAYERED.with_borrow_mut(|layered| {
                    if let Some(old) = layered.remove(&key) {
                        adjust_parent_count(old.parent, -1);
                    }
                });
            }
        }
    }
}

/// Whether `child` currently carries `WS_EX_LAYERED`.
#[cfg(test)]
pub(crate) fn is_layered(child: HWND) -> bool {
    // SAFETY: Plain style read on a live child HWND.
    unsafe { GetWindowLongPtrW(child, GWL_EXSTYLE) as u32 & WS_EX_LAYERED != 0 }
}

/// Whether `layer_within` requests `WS_EX_LAYERED` for `child` under its
/// window's current ground and shader cards (independent of whether the test
/// binary's manifest permits layered child HWNDs).
#[cfg(test)]
pub(crate) fn wants_layer(child: HWND) -> bool {
    let root = root_of(child);
    let ground = current(root);
    let cards = card_keys(root);
    let mut ancestors = Vec::new();
    // SAFETY: GetParent only reads the window hierarchy.
    let mut at = unsafe { GetParent(child) };
    while !at.is_null() && at != root {
        ancestors.push(at);
        at = unsafe { GetParent(at) };
    }
    let mut parent_layer = None;
    for ancestor in ancestors.into_iter().rev() {
        if crate::controls::scroll_view::is_scroll_view(ancestor) {
            parent_layer = desired_layer(ancestor, parent_layer, ground, &cards).or(parent_layer);
        }
    }
    desired_layer(child, parent_layer, ground, &cards).is_some()
}

/// The color key a capture applies to `child`'s printed pixels.
pub(crate) fn child_key(child: HWND) -> Option<COLORREF> {
    if let Some(entry) = LAYERED.with_borrow(|map| map.get(&(child as usize)).copied()) {
        return match entry.state {
            LayerState::Keyed(key) => Some(key),
            LayerState::Opaque => None,
        };
    }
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

/// The resolved ground directly behind a child `Control::Scene` HWND for
/// software premultiplied BGRA compositing.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum ChildBackdrop {
    /// Top-down `w * h` pixels (`0xAARRGGBB` / little-endian `[B, G, R, A]`,
    /// matching `backdrop_under`).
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

/// Resolve the ground surface directly behind `hwnd` for software premultiplied
/// BGRA compositing (`width` x `height` client pixels) without modifying parent
/// state.
///
/// Walks `hwnd` and its `GetParent` ancestors up to `root_of(hwnd)` to find the
/// nearest recorded `OUTER_BG` / `theme::props::colors` background `COLORREF`
/// so controls sitting on an opaque card never punch through onto a window
/// shader behind it. Falls back to `current(root)`'s ground key if no explicit
/// outer background is recorded yet. Returns `None` when `hwnd` is null,
/// zero-sized, or has no tracked theme/ground surface.
pub(crate) fn child_backdrop(hwnd: HWND, width: u32, height: u32) -> Option<ChildBackdrop> {
    if hwnd.is_null() || width == 0 || height == 0 {
        return None;
    }
    let width_i32 = i32::try_from(width).ok()?;
    let height_i32 = i32::try_from(height).ok()?;

    let root = root_of(hwnd);
    let mut fill = None;
    let mut at = hwnd;
    while !at.is_null() {
        if let Some(surface) = outer_surface_of(at) {
            fill = Some(surface.background);
            break;
        }
        if at == root {
            break;
        }
        // SAFETY: `GetParent` only reads the window hierarchy; a destroyed or
        // top-level handle returns null and ends the walk.
        at = unsafe { GetParent(at) };
    }
    let fill = fill.or_else(|| {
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
    fn child_backdrop_resolves_baked_shader_opaque_card_and_solid_fallback() {
        crate::window::register_test_class();
        let window = crate::window::create_window("child-backdrop").unwrap();
        let on_ground =
            crate::win32::child(window.0, null_mut(), 0, w!("STATIC"), WS_VISIBLE).unwrap();
        let on_card =
            crate::win32::child(window.0, null_mut(), 0, w!("STATIC"), WS_VISIBLE).unwrap();
        let unstyled =
            crate::win32::child(window.0, null_mut(), 0, w!("STATIC"), WS_VISIBLE).unwrap();

        // SAFETY: All HWNDs belong to this thread.
        unsafe {
            MoveWindow(window.0, 0, 0, 120, 120, 0);
            MoveWindow(on_ground, 4, 4, 16, 16, 0);
            MoveWindow(on_card, 24, 4, 16, 16, 0);
            MoveWindow(unstyled, 44, 4, 16, 16, 0);
        }

        // Unregistered window/children return None.
        assert_eq!(child_backdrop(on_ground, 4, 4), None);

        let window_key: COLORREF = 0x00F3_F3F3;
        let card_fill: COLORREF = 0x00FF_FFFF;
        apply(window.0, Some((Material::Shader, window_key)));

        // Before the shader finishes baking, fall back to the solid key color.
        set_outer_bg(on_ground, window_key, false);
        set_outer_bg(on_card, card_fill, false);
        assert_eq!(
            child_backdrop(on_ground, 4, 4),
            Some(ChildBackdrop::Solid([0xF3, 0xF3, 0xF3]))
        );
        assert_eq!(
            child_backdrop(on_card, 4, 4),
            Some(ChildBackdrop::Solid([0xFF, 0xFF, 0xFF]))
        );
        assert_eq!(
            child_backdrop(unstyled, 4, 4),
            Some(ChildBackdrop::Solid([0xF3, 0xF3, 0xF3]))
        );

        // Bake a flat shader backdrop (B=0x20, G=0x60, R=0xD0, A=0xFF).
        let mut bgra = Vec::with_capacity(16 * 16 * 4);
        for _ in 0..(16 * 16) {
            bgra.extend_from_slice(&[0x20, 0x60, 0xD0, 0xFF]);
        }
        let baked = Pixels {
            width: 16,
            height: 16,
            bgra,
        };
        set_image(window.0, Some(&baked));

        let expected_px = u32::from_le_bytes([0x20, 0x60, 0xD0, 0xFF]);
        assert_eq!(
            child_backdrop(on_ground, 4, 4),
            Some(ChildBackdrop::Baked(vec![expected_px; 16]))
        );
        // Opaque card child MUST keep its solid card fill and NOT punch through to the shader.
        assert_eq!(
            child_backdrop(on_card, 4, 4),
            Some(ChildBackdrop::Solid([0xFF, 0xFF, 0xFF]))
        );
        // Unstyled child inherits the root's baked shader backdrop.
        assert_eq!(
            child_backdrop(unstyled, 4, 4),
            Some(ChildBackdrop::Baked(vec![expected_px; 16]))
        );

        forget_child(on_ground);
        forget_child(on_card);
        forget_child(unstyled);
        forget(window.0);
    }
}
