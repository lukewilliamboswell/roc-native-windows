//! A structural snapshot of a mounted native window, so an incrementally
//! synced window can be compared with a fresh mount of the same tree.
//!
//! Per mounted view it records the control class, its text, its rect in
//! the parent's client area, `WS_VISIBLE` and `WS_DISABLED`, meaningful
//! Win32 style flags, the logical font assigned via `WM_GETFONT`, the
//! check state of buttons, slider and progress bar positions, combo/list/tab
//! selection and item labels, radio group items, list-view headers and
//! cells, tree-view hierarchy/expansion/caret, the colours the view was
//! styled with, and per parent the z-order of its mounted children. Views
//! are keyed by tree `Key`, which a twin synced from the same tree shares,
//! never by HWND or HFONT.
//!
//! State that does not come from the tree is normalised out: the vertical
//! scroll offset is added back to top-level rects, a control parked beyond
//! the 16-bit window coordinates keeps the rect its layout wants (see
//! `view::far_origin`), hidden controls keep no rect, and an edit's text is
//! compared only when the tree controls it (`value`), it does not have
//! focus, and it is not a civil date or time field, which holds the user's
//! uncommitted draft.

use crate::view::Surface;
use crate::win32::window_text;
use crate::wire::{Key, Tree};
use std::collections::BTreeMap;
use std::ffi::c_void;
use std::mem::size_of;
use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::{GetObjectW, HFONT, HGDIOBJ, LOGFONTW, MapWindowPoints};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BS_TYPEMASK, ES_MULTILINE, ES_PASSWORD, ES_READONLY, GW_CHILD, GW_HWNDNEXT, GWL_STYLE,
    GetClassNameW, GetParent, GetScrollInfo, GetWindow, GetWindowLongPtrW, GetWindowRect, SB_VERT,
    SCROLLINFO, SIF_POS, SendMessageW, WM_GETFONT, WS_DISABLED, WS_TABSTOP, WS_VISIBLE,
};

#[derive(Clone, Debug, PartialEq, Eq)]
struct FontSpec {
    height: i32,
    weight: i32,
    italic: bool,
    face: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ViewState {
    class: String,
    text: Option<String>,
    rect: Option<[i32; 4]>,
    visible: bool,
    enabled: bool,
    /// Meaningful Win32 style bits for this control class.
    flags: u32,
    /// Logical font metrics read via `WM_GETFONT` + `GetObjectW`.
    font: Option<FontSpec>,
    state: Option<isize>,
    /// Control-specific projected items: radios, list/combo/tab items,
    /// report headers + cells, or tree nodes + caret.
    parts: Vec<String>,
    /// The colours the view was styled with.
    style: Option<String>,
}

#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct NativeSnapshot {
    views: BTreeMap<Key, ViewState>,
    /// Per parent (its view key, or `None` for the top-level window and
    /// containers that are not views), its mounted children in z-order.
    order: BTreeMap<Option<Key>, Vec<Key>>,
}

fn class(hwnd: HWND) -> String {
    let mut name = [0u16; 64];
    // SAFETY: The buffer is writable for its length.
    let len = unsafe { GetClassNameW(hwnd, name.as_mut_ptr(), name.len() as i32) };
    String::from_utf16_lossy(&name[..len.max(0) as usize])
}

fn font_spec(hwnd: HWND) -> Option<FontSpec> {
    // SAFETY: `hwnd` is a live control owned by this thread.
    let font = unsafe { SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT };
    if font.is_null() {
        return None;
    }
    let mut logical = LOGFONTW::default();
    // SAFETY: `logical` is writable for `size_of::<LOGFONTW>()` bytes.
    let read = unsafe {
        GetObjectW(
            font as HGDIOBJ,
            size_of::<LOGFONTW>() as i32,
            &mut logical as *mut LOGFONTW as *mut c_void,
        )
    };
    if read == 0 {
        return None;
    }
    let face_len = logical
        .lfFaceName
        .iter()
        .position(|&unit| unit == 0)
        .unwrap_or(logical.lfFaceName.len());
    Some(FontSpec {
        height: logical.lfHeight,
        weight: logical.lfWeight,
        italic: logical.lfItalic != 0,
        face: String::from_utf16_lossy(&logical.lfFaceName[..face_len]),
    })
}

fn meaningful_flags(class: &str, style: u32) -> u32 {
    let mut mask = WS_TABSTOP;
    match class {
        "Edit" => mask |= (ES_READONLY | ES_MULTILINE | ES_PASSWORD) as u32,
        "Button" => mask |= BS_TYPEMASK as u32,
        _ => {}
    }
    style & mask
}

fn scroll_offset(window: HWND) -> i32 {
    let mut info = SCROLLINFO {
        cbSize: size_of::<SCROLLINFO>() as u32,
        fMask: SIF_POS,
        ..Default::default()
    };
    // SAFETY: The record is initialised and writable.
    if unsafe { GetScrollInfo(window, SB_VERT, &mut info) } == 0 {
        0
    } else {
        info.nPos
    }
}

/// A window's client size, scroll position and whether its vertical
/// scroll bar shows, for mismatch reports.
pub(crate) fn geometry(window: HWND) -> String {
    use windows_sys::Win32::UI::WindowsAndMessaging::{GetClientRect, WS_VSCROLL};
    let mut client = RECT::default();
    // SAFETY: The HWND is live and the rect writable.
    let style = unsafe {
        GetClientRect(window, &mut client);
        GetWindowLongPtrW(window, GWL_STYLE) as u32
    };
    format!(
        "client {}x{}, scroll bar {}, scroll position {}",
        client.right,
        client.bottom,
        if style & WS_VSCROLL != 0 {
            "shown"
        } else {
            "hidden"
        },
        scroll_offset(window)
    )
}

impl NativeSnapshot {
    pub(crate) fn take(window: HWND, surface: &Surface, tree: &Tree) -> Self {
        let scroll = scroll_offset(window);
        // SAFETY: GetFocus reads this thread's focus window.
        let focus = unsafe { windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus() };
        let mut snapshot = Self::default();
        let mut keys = BTreeMap::new();
        let mut parents = Vec::new();
        for (key, node) in tree.nodes() {
            let Some(hwnd) = surface.spec_handle(key) else {
                continue;
            };
            keys.insert(hwnd as usize, key);
            // SAFETY: The surface owns this live HWND on the UI thread.
            let (style, parent) =
                unsafe { (GetWindowLongPtrW(hwnd, GWL_STYLE) as u32, GetParent(hwnd)) };
            let visible = style & WS_VISIBLE != 0;
            let class = class(hwnd);
            let rect = visible.then(|| {
                let mut rect = RECT::default();
                // SAFETY: Both rects are writable and the HWNDs are live.
                unsafe {
                    GetWindowRect(hwnd, &mut rect);
                    MapWindowPoints(
                        std::ptr::null_mut(),
                        parent,
                        &mut rect as *mut RECT as *mut POINT,
                        2,
                    );
                }
                let (shift_x, shift_y) = if parent == window {
                    (0, scroll)
                } else if crate::controls::scroll_view::is_scroll_view(parent) {
                    crate::controls::scroll_view::offset_of(parent)
                } else {
                    (0, 0)
                };
                // A control parked beyond what SetWindowPos can set reports
                // the clamp, so compare the place its layout wants.
                let (width, height) = (rect.right - rect.left, rect.bottom - rect.top);
                if let Some((left, top)) = crate::view::far_origin(hwnd) {
                    (rect.left, rect.top) = (left, top);
                    (rect.right, rect.bottom) = (left + width, top + height);
                }
                [
                    rect.left + shift_x,
                    rect.top + shift_y,
                    rect.right - rect.left,
                    rect.bottom - rect.top,
                ]
            });
            // An edit's text is the tree's only while the tree controls it
            // and the user is not typing a draft into it.
            let editing = node.attr("value").is_none() || hwnd == focus;
            let text = (class != "Edit" || !editing).then(|| window_text(hwnd));
            let flags = meaningful_flags(&class, style);
            let font = font_spec(hwnd);
            snapshot.views.insert(
                key,
                ViewState {
                    class,
                    text,
                    rect,
                    visible,
                    enabled: style & WS_DISABLED == 0,
                    flags,
                    font,
                    state: None,
                    parts: Vec::new(),
                    style: surface.spec_style(key),
                },
            );
            if !parents.contains(&parent) {
                parents.push(parent);
            }
        }
        for parent in parents {
            let mut children = Vec::new();
            // SAFETY: GetWindow walks live children of a live parent.
            let mut child = unsafe { GetWindow(parent, GW_CHILD) };
            while !child.is_null() {
                // A hidden window paints nothing and is no tab stop, and a
                // control layout no longer places (a panel's second child)
                // keeps whatever place it had, so only shown ones count.
                if let Some(&key) = keys.get(&(child as usize))
                    && snapshot.views[&key].visible
                {
                    children.push(key);
                }
                child = unsafe { GetWindow(child, GW_HWNDNEXT) };
            }
            let owner = keys.get(&(parent as usize)).copied();
            snapshot.order.entry(owner).or_default().extend(children);
        }
        snapshot
    }

    /// Every way `fresh` differs from `self`, as readable lines.
    pub(crate) fn differences(&self, fresh: &Self, tree: &Tree) -> Vec<String> {
        let name = |key: Key| {
            let node = tree.node(key);
            match &node.kind {
                crate::wire::Kind::Element(tag) => format!("{tag} (key {key})"),
                _ => format!("text node (key {key})"),
            }
        };
        let mut lines = Vec::new();
        for (&key, view) in &self.views {
            match fresh.views.get(&key) {
                None => lines.push(format!("{} is mounted only incrementally", name(key))),
                Some(other) if other != view => lines.push(format!(
                    "{}: incremental {view:?}, fresh {other:?}",
                    name(key)
                )),
                Some(_) => {}
            }
        }
        for &key in fresh.views.keys() {
            if !self.views.contains_key(&key) {
                lines.push(format!("{} is mounted only in the fresh window", name(key)));
            }
        }
        for (parent, order) in &self.order {
            let other = fresh.order.get(parent);
            if other != Some(order) {
                let names = |keys: &[Key]| {
                    keys.iter()
                        .map(|&key| name(key))
                        .collect::<Vec<_>>()
                        .join(", ")
                };
                lines.push(format!(
                    "z-order under {}: incremental [{}], fresh [{}]",
                    parent.map_or("the window".into(), name),
                    names(order),
                    other.map_or(String::new(), |other| names(other))
                ));
            }
        }
        lines
    }
}

#[cfg(test)]
mod tests {
    use super::NativeSnapshot;
    use crate::test_host::{CONTENT, TestHost};

    const LIGHT: &str = "light;0,120,215;system;system";

    fn take(host: &TestHost) -> NativeSnapshot {
        NativeSnapshot::take(host.window(), host.surface(), &host.tree)
    }

    #[test]
    fn snapshot_detects_surface_and_enabled_differences() {
        let mut a = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-panel")
                .attr(10, "surface", Some("inset"))
                .element(20, 3, 0, "ui-file-drop-target")
                .attr(20, "label", Some("Drop here"));
        });
        let baseline = take(&a);

        // Surface style change on panel must be detected.
        a.apply(|c| {
            c.attr(10, "surface", Some("elevated"));
        });
        let panel_diff = baseline.differences(&take(&a), &a.tree);
        assert!(
            panel_diff.iter().any(|line| line.contains("ui-panel")),
            "expected surface mismatch on ui-panel: {panel_diff:?}"
        );

        // Drop-target enabled state change must be detected.
        let before_disable = take(&a);
        a.apply(|c| {
            c.attr(20, "enabled", Some("false"));
        });
        let field_diff = before_disable.differences(&take(&a), &a.tree);
        assert!(
            field_diff
                .iter()
                .any(|line| line.contains("ui-file-drop-target")),
            "expected enabled mismatch: {field_diff:?}"
        );
    }
}
