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
use windows_sys::Win32::UI::Controls::{
    HDF_SORTDOWN, HDF_SORTUP, HDI_FORMAT, HDITEMW, HDM_GETITEMCOUNT, HDM_GETITEMW, LVIF_TEXT,
    LVITEMW, LVM_GETHEADER, LVM_GETITEMCOUNT, LVM_GETITEMTEXTW, PBM_GETPOS, PBS_MARQUEE, TCIF_TEXT,
    TCITEMW, TCM_GETCURSEL, TCM_GETITEMCOUNT, TCM_GETITEMW, TVGN_CARET, TVGN_CHILD, TVGN_NEXT,
    TVGN_ROOT, TVIF_STATE, TVIF_TEXT, TVIS_EXPANDED, TVITEMW, TVM_GETCOUNT, TVM_GETITEMW,
    TVM_GETNEXTITEM,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BM_GETCHECK, BS_TYPEMASK, CB_GETCOUNT, CB_GETCURSEL, CB_GETLBTEXT, CB_GETLBTEXTLEN,
    ES_MULTILINE, ES_PASSWORD, ES_READONLY, GW_CHILD, GW_HWNDNEXT, GWL_STYLE, GetClassNameW,
    GetParent, GetScrollInfo, GetWindow, GetWindowLongPtrW, GetWindowRect, LB_GETCOUNT,
    LB_GETCURSEL, LB_GETTEXT, LB_GETTEXTLEN, SB_VERT, SCROLLINFO, SIF_POS, SendMessageW,
    WM_GETFONT, WS_DISABLED, WS_TABSTOP, WS_VISIBLE,
};

/// TBM_GETPOS, which windows-sys does not export.
const TBM_GETPOS: u32 = windows_sys::Win32::UI::WindowsAndMessaging::WM_USER;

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
        "msctls_progress32" => mask |= PBS_MARQUEE,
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

fn read_choice_items(hwnd: HWND, count_msg: u32, len_msg: u32, text_msg: u32) -> Vec<String> {
    // SAFETY: Plain read-only queries against a live ComboBox or ListBox.
    unsafe {
        let count = SendMessageW(hwnd, count_msg, 0, 0).max(0) as usize;
        (0..count)
            .map(|index| {
                let len = SendMessageW(hwnd, len_msg, index, 0);
                if len <= 0 {
                    return String::new();
                }
                let mut buffer = vec![0u16; len as usize + 1];
                let copied = SendMessageW(hwnd, text_msg, index, buffer.as_mut_ptr() as isize);
                let actual = copied.clamp(0, len) as usize;
                String::from_utf16_lossy(&buffer[..actual])
            })
            .collect()
    }
}

fn read_tab_items(hwnd: HWND) -> Vec<String> {
    // SAFETY: Plain read-only queries against a live TabControl.
    unsafe {
        let count = SendMessageW(hwnd, TCM_GETITEMCOUNT, 0, 0).max(0) as usize;
        (0..count)
            .map(|index| {
                let mut buffer = [0u16; 256];
                let mut item = TCITEMW {
                    mask: TCIF_TEXT,
                    pszText: buffer.as_mut_ptr(),
                    cchTextMax: buffer.len() as i32,
                    ..TCITEMW::default()
                };
                SendMessageW(hwnd, TCM_GETITEMW, index, &mut item as *mut _ as isize);
                let len = buffer
                    .iter()
                    .position(|&unit| unit == 0)
                    .unwrap_or(buffer.len());
                // Without the filler that makes room for a badge.
                String::from_utf16_lossy(crate::theme::tab_item_label(&buffer[..len]))
            })
            .collect()
    }
}

fn read_list_view_parts(hwnd: HWND) -> Vec<String> {
    // SAFETY: Plain read-only queries against a live SysListView32 and its header.
    unsafe {
        let header = SendMessageW(hwnd, LVM_GETHEADER, 0, 0) as HWND;
        let columns = if header.is_null() {
            0
        } else {
            SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize
        };
        let mut out = Vec::new();
        out.push(format!("cols:{columns}"));
        for index in 0..columns {
            let mut item = HDITEMW {
                mask: HDI_FORMAT,
                ..HDITEMW::default()
            };
            SendMessageW(header, HDM_GETITEMW, index, &mut item as *mut _ as isize);
            let up = item.fmt & HDF_SORTUP != 0;
            let down = item.fmt & HDF_SORTDOWN != 0;
            if up || down {
                out.push(format!("sort:{index}{}", if up { "+" } else { "-" }));
            }
        }
        let rows = SendMessageW(hwnd, LVM_GETITEMCOUNT, 0, 0).max(0) as usize;
        for row in 0..rows {
            let mut cells = Vec::with_capacity(columns);
            for col in 0..columns {
                let mut buffer = [0u16; 256];
                let mut item = LVITEMW {
                    mask: LVIF_TEXT,
                    iItem: row as i32,
                    iSubItem: col as i32,
                    pszText: buffer.as_mut_ptr(),
                    cchTextMax: buffer.len() as i32,
                    ..LVITEMW::default()
                };
                let len = SendMessageW(hwnd, LVM_GETITEMTEXTW, row, &mut item as *mut _ as isize)
                    .clamp(0, buffer.len() as isize) as usize;
                cells.push(String::from_utf16_lossy(&buffer[..len]));
            }
            out.push(format!("row:{row}:{}", cells.join("|")));
        }
        out
    }
}

fn read_tree_parts(hwnd: HWND) -> Vec<String> {
    let next = |relation: u32, item: isize| {
        // SAFETY: Plain read-only traversal of a live SysTreeView32.
        unsafe { SendMessageW(hwnd, TVM_GETNEXTITEM, relation as usize, item) }
    };
    let read_item = |item: isize| {
        let mut buffer = [0u16; 256];
        let mut native = TVITEMW {
            mask: TVIF_TEXT | TVIF_STATE,
            hItem: item,
            stateMask: TVIS_EXPANDED,
            pszText: buffer.as_mut_ptr(),
            cchTextMax: buffer.len() as i32,
            ..TVITEMW::default()
        };
        // SAFETY: The tree writes at most `cchTextMax` wide chars into `buffer`.
        unsafe { SendMessageW(hwnd, TVM_GETITEMW, 0, &mut native as *mut _ as isize) };
        let len = buffer
            .iter()
            .position(|&unit| unit == 0)
            .unwrap_or(buffer.len());
        (
            String::from_utf16_lossy(&buffer[..len]),
            native.state & TVIS_EXPANDED != 0,
        )
    };
    let mut out = Vec::new();
    let mut pending = vec![(0usize, next(TVGN_ROOT, 0))];
    while let Some((depth, item)) = pending.pop() {
        if item == 0 {
            continue;
        }
        let (label, expanded) = read_item(item);
        let child = next(TVGN_CHILD, item);
        let state = if child == 0 {
            "leaf"
        } else if expanded {
            "open"
        } else {
            "closed"
        };
        out.push(format!("node:{depth}:{state}:{label}"));
        pending.push((depth, next(TVGN_NEXT, item)));
        pending.push((depth + 1, child));
    }
    let caret = next(TVGN_CARET, 0);
    if caret != 0 {
        out.push(format!("caret:{}", read_item(caret).0));
    }
    out
}

/// Control-specific projected parts (list-view headers & rows, combo/list/tab
/// items, tree hierarchy & caret, or a radio group's individual radios).
fn parts(surface: &Surface, key: Key, hwnd: HWND, class: &str) -> Vec<String> {
    match class {
        "SysListView32" => read_list_view_parts(hwnd),
        "ComboBox" => read_choice_items(hwnd, CB_GETCOUNT, CB_GETLBTEXTLEN, CB_GETLBTEXT),
        "ListBox" => read_choice_items(hwnd, LB_GETCOUNT, LB_GETTEXTLEN, LB_GETTEXT),
        "SysTabControl32" => read_tab_items(hwnd),
        "SysTreeView32" => read_tree_parts(hwnd),
        "RocRangeSlider" => {
            let (low, high) = crate::controls::range_slider::native::RangeSlider::actual(hwnd);
            vec![format!("range:{low},{high}")]
        }
        _ => surface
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
            .collect(),
    }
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
            // A civil date or time field also keeps an uncommitted draft.
            let editing = node.attr("value").is_none()
                || hwnd == focus
                || surface.kind(key).civil().is_some();
            let text = (class != "Edit" || !editing).then(|| window_text(hwnd));
            // SAFETY: Every message below only reads the control's state.
            let state = match class.as_str() {
                "Button" => Some(unsafe { SendMessageW(hwnd, BM_GETCHECK, 0, 0) }),
                "msctls_trackbar32" => Some(unsafe { SendMessageW(hwnd, TBM_GETPOS, 0, 0) }),
                "msctls_progress32" => Some(unsafe { SendMessageW(hwnd, PBM_GETPOS, 0, 0) }),
                "ComboBox" => Some(unsafe { SendMessageW(hwnd, CB_GETCURSEL, 0, 0) }),
                "ListBox" => Some(unsafe { SendMessageW(hwnd, LB_GETCURSEL, 0, 0) }),
                "SysTabControl32" => Some(unsafe { SendMessageW(hwnd, TCM_GETCURSEL, 0, 0) }),
                "SysTreeView32" => Some(unsafe { SendMessageW(hwnd, TVM_GETCOUNT, 0, 0) }),
                _ => None,
            };
            let flags = meaningful_flags(&class, style);
            let font = font_spec(hwnd);
            let parts = parts(surface, key, hwnd, &class);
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

#[cfg(test)]
mod tests {
    use super::NativeSnapshot;
    use crate::test_host::{CONTENT, TestHost};

    const LIGHT: &str = "light;0,120,215;system;system";

    fn take(host: &TestHost) -> NativeSnapshot {
        NativeSnapshot::take(host.window(), host.surface(), &host.tree)
    }

    #[test]
    fn snapshot_detects_font_progress_choice_and_tree_differences() {
        let mut a = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-text")
                .text(11, 10, 0, "Heading")
                .element(20, 3, 0, "ui-progress-bar")
                .attr(20, "progress", Some("2/10"))
                .element(30, 3, 0, "ui-combo-box")
                .attr(30, "selected", Some("k0"))
                .element(31, 30, 0, "ui-choice")
                .attr(31, "key", Some("k0"))
                .attr(31, "label", Some("One"))
                .element(32, 30, 0, "ui-choice")
                .attr(32, "key", Some("k1"))
                .attr(32, "label", Some("Two"))
                .element(40, 3, 0, "ui-tree-view")
                .attr(40, "label", Some("Files"))
                .element(41, 40, 0, "ui-tree-node")
                .attr(41, "key", Some("root"))
                .attr(41, "label", Some("Root"))
                .attr(41, "parent", Some(""))
                .attr(41, "expanded", Some("false"))
                .element(42, 40, 0, "ui-tree-node")
                .attr(42, "key", Some("leaf"))
                .attr(42, "label", Some("Leaf"))
                .attr(42, "parent", Some("1root"));
        });
        let baseline = take(&a);

        // Font change on text (title vs body) must be detected via LOGFONTW.
        a.apply(|c| {
            c.attr(10, "text-style", Some("title"));
        });
        let font_diff = baseline.differences(&take(&a), &a.tree);
        assert!(
            font_diff.iter().any(|line| line.contains("ui-text")),
            "expected font mismatch on ui-text: {font_diff:?}"
        );

        // Progress bar value change must be detected via PBM_GETPOS.
        let before_progress = take(&a);
        a.apply(|c| {
            c.attr(20, "progress", Some("8/10"));
        });
        let progress_diff = before_progress.differences(&take(&a), &a.tree);
        assert!(
            progress_diff
                .iter()
                .any(|line| line.contains("ui-progress-bar")),
            "expected progress mismatch: {progress_diff:?}"
        );

        // ComboBox item label & selection change must be detected.
        let before_combo = take(&a);
        a.apply(|c| {
            c.attr(32, "label", Some("Second"))
                .attr(30, "selected", Some("k1"));
        });
        let combo_diff = before_combo.differences(&take(&a), &a.tree);
        assert!(
            combo_diff.iter().any(|line| line.contains("ui-combo-box")),
            "expected combo mismatch: {combo_diff:?}"
        );

        // TreeView expansion change must be detected.
        let before_tree = take(&a);
        a.apply(|c| {
            c.attr(41, "expanded", Some("true"));
        });
        let tree_diff = before_tree.differences(&take(&a), &a.tree);
        assert!(
            tree_diff.iter().any(|line| line.contains("ui-tree-view")),
            "expected tree mismatch: {tree_diff:?}"
        );
    }

    #[test]
    fn snapshot_detects_list_view_cells_tabs_and_style_flags() {
        let mut a = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-vstack")
                .element(10, 3, 0, "ui-button")
                .text(11, 10, 0, "Save")
                .element(20, 3, 0, "ui-list-view")
                .attr(20, "label", Some("Items"))
                .element(21, 20, 0, "ui-list-column")
                .attr(21, "list-key", Some("c0"))
                .text(22, 21, 0, "Name")
                .element(23, 20, 0, "ui-list-row")
                .attr(23, "list-key", Some("r0"))
                .element(24, 23, 0, "ui-list-cell")
                .attr(24, "list-key", Some("c0"))
                .text(25, 24, 0, "Alpha")
                .element(30, 3, 0, "ui-tabs")
                .attr(30, "selected", Some("t0"))
                .element(31, 30, 0, "ui-choice")
                .attr(31, "key", Some("t0"))
                .attr(31, "label", Some("General"))
                .element(32, 30, 0, "ui-choice")
                .attr(32, "key", Some("t1"))
                .attr(32, "label", Some("Advanced"))
                .element(33, 30, 0, "ui-tab-panel");
        });

        let before_btn = take(&a);
        a.apply(|c| {
            c.attr(10, "window-default", Some("true"));
        });
        let btn_diff = before_btn.differences(&take(&a), &a.tree);
        assert!(
            btn_diff.iter().any(|line| line.contains("ui-button")),
            "expected default button flag mismatch: {btn_diff:?}"
        );

        let before_cell = take(&a);
        a.apply(|c| {
            c.set_text(25, "Beta");
        });
        let cell_diff = before_cell.differences(&take(&a), &a.tree);
        assert!(
            cell_diff.iter().any(|line| line.contains("ui-list-view")),
            "expected list-view cell mismatch: {cell_diff:?}"
        );

        let before_tabs = take(&a);
        a.apply(|c| {
            c.attr(30, "selected", Some("t1"));
        });
        let tabs_diff = before_tabs.differences(&take(&a), &a.tree);
        assert!(
            tabs_diff.iter().any(|line| line.contains("ui-tabs")),
            "expected tab selection mismatch: {tabs_diff:?}"
        );
    }
}
