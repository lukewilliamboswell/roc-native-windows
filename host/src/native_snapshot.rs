//! A structural snapshot of a mounted native window, so an incrementally
//! synced window can be compared with a fresh mount of the same tree.
//!
//! Per mounted view it records the control class, its text, its rect in
//! the parent's client area, `WS_VISIBLE` and `WS_DISABLED`, the check
//! state of buttons, the position of sliders, each radio's label,
//! availability and check state, a report header's sort arrows and the
//! colours the view was styled with, and per parent the
//! z-order of its mounted children. Views are keyed by tree `Key`, which a
//! twin synced from the same tree shares, never by HWND.
//!
//! State that does not come from the tree is normalised out: the vertical
//! scroll offset is added back to top-level rects, a control parked beyond
//! the 16-bit window coordinates keeps the rect its layout wants (see
//! `view::far_origin`), hidden controls keep no
//! rect, and an edit's text is compared only when the tree controls it
//! (`value`), it does not have focus, and it is not a civil date or time
//! field, which holds the user's uncommitted draft.

use crate::view::Surface;
use crate::win32::window_text;
use crate::wire::{Key, Tree};
use std::collections::BTreeMap;

/// TBM_GETPOS, which windows-sys does not export.
const TBM_GETPOS: u32 = windows_sys::Win32::UI::WindowsAndMessaging::WM_USER;
use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::MapWindowPoints;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BM_GETCHECK, GW_CHILD, GW_HWNDNEXT, GWL_STYLE, GetClassNameW, GetParent, GetScrollInfo,
    GetWindow, GetWindowLongPtrW, GetWindowRect, SB_VERT, SCROLLINFO, SIF_POS, SendMessageW,
    WS_DISABLED, WS_VISIBLE,
};

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ViewState {
    class: String,
    text: Option<String>,
    rect: Option<[i32; 4]>,
    visible: bool,
    enabled: bool,
    state: Option<isize>,
    /// A radio group's radios, or a report's sorted header items.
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

fn scroll_offset(window: HWND) -> i32 {
    let mut info = SCROLLINFO {
        cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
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

/// Each radio of a group as label, availability and check state, or the
/// header items of a report that show a sort arrow.
fn parts(surface: &Surface, key: Key, hwnd: HWND, class: &str) -> Vec<String> {
    use windows_sys::Win32::UI::Controls::{
        HDF_SORTDOWN, HDF_SORTUP, HDI_FORMAT, HDITEMW, HDM_GETITEMCOUNT, HDM_GETITEMW,
        LVM_GETHEADER,
    };
    if class == "SysListView32" {
        // SAFETY: Plain queries of the live report and its header.
        unsafe {
            let header = SendMessageW(hwnd, LVM_GETHEADER, 0, 0) as HWND;
            let count = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
            return (0..count)
                .filter_map(|index| {
                    let mut item = HDITEMW {
                        mask: HDI_FORMAT,
                        ..HDITEMW::default()
                    };
                    SendMessageW(header, HDM_GETITEMW, index, &mut item as *mut _ as isize);
                    let up = item.fmt & HDF_SORTUP != 0;
                    let down = item.fmt & HDF_SORTDOWN != 0;
                    (up || down).then(|| format!("{index}{}", if up { "+" } else { "-" }))
                })
                .collect();
        }
    }
    surface
        .radio_handles(key)
        .into_iter()
        .map(|radio| {
            // SAFETY: Plain queries of a live radio.
            let (style, check) = unsafe {
                (
                    GetWindowLongPtrW(radio, GWL_STYLE) as u32,
                    SendMessageW(radio, BM_GETCHECK, 0, 0),
                )
            };
            format!(
                "{}|{}|{check}",
                window_text(radio),
                style & WS_DISABLED == 0
            )
        })
        .collect()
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
                let shift = if parent == window { scroll } else { 0 };
                // A control parked beyond what SetWindowPos can set reports
                // the clamp, so compare the place its layout wants.
                let (width, height) = (rect.right - rect.left, rect.bottom - rect.top);
                if let Some((left, top)) = crate::view::far_origin(hwnd) {
                    (rect.left, rect.top) = (left, top);
                    (rect.right, rect.bottom) = (left + width, top + height);
                }
                [
                    rect.left,
                    rect.top + shift,
                    rect.right - rect.left,
                    rect.bottom - rect.top,
                ]
            });
            // An edit's text is the tree's only while the tree controls it
            // and the user is not typing a draft into it.
            // A civil date or time field also keeps an uncommitted draft.
            let editing = node.attr("value").is_none()
                || hwnd == focus
                || surface.kind(key).civil().is_some();
            let text = (class != "Edit" || !editing).then(|| window_text(hwnd));
            // SAFETY: Both messages only read the control's state.
            let state = match class.as_str() {
                "Button" => Some(unsafe { SendMessageW(hwnd, BM_GETCHECK, 0, 0) }),
                "msctls_trackbar32" => Some(unsafe { SendMessageW(hwnd, TBM_GETPOS, 0, 0) }),
                _ => None,
            };
            let parts = parts(surface, key, hwnd, &class);
            snapshot.views.insert(
                key,
                ViewState {
                    class,
                    text,
                    rect,
                    visible,
                    enabled: style & WS_DISABLED == 0,
                    state,
                    parts,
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
