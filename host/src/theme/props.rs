//! Window properties (`SetPropW`) storing per-HWND colors, palettes, and cached class atoms.

use super::*;

const BRUSH: PCWSTR = w!("RocWindows.ThemeBrush");
const COLORS: PCWSTR = w!("RocWindows.ThemeColors");
const SWITCH: PCWSTR = w!("RocWindows.SwitchColors");
const SELECTION: PCWSTR = w!("RocWindows.Selection");
const SELECTION_MUTED: PCWSTR = w!("RocWindows.SelectionMuted");
const ACCENT: PCWSTR = w!("RocWindows.Accent");
const ACCENT_STATES: PCWSTR = w!("RocWindows.AccentStates");
const FACE: PCWSTR = w!("RocWindows.DisabledFace");
const FACE_BORDER: PCWSTR = w!("RocWindows.DisabledBorder");
const RANGE: PCWSTR = w!("RocWindows.Range");
const RANGE_THUMB: PCWSTR = w!("RocWindows.RangeThumb");
const HEADER: PCWSTR = w!("RocWindows.Header");
const HEADER_LINE: PCWSTR = w!("RocWindows.HeaderLine");
pub(super) const CAPTION: PCWSTR = w!("RocWindows.Caption");
const STATUS_CLASS: &str = "msctls_statusbar32";
const TAB_CLASS: &str = "SysTabControl32";
const BUTTON_CLASS: &str = "Button";
const ALL_PROPS: [PCWSTR; 14] = [
    BRUSH,
    COLORS,
    SWITCH,
    SELECTION,
    SELECTION_MUTED,
    ACCENT,
    ACCENT_STATES,
    FACE,
    FACE_BORDER,
    RANGE,
    RANGE_THUMB,
    HEADER,
    HEADER_LINE,
    CAPTION,
];
const RTL_FLAG: usize = 1;

/// Remove every window property installed by `theme` before HWND destruction.
pub(crate) fn clear_props(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    TABLE_STATES.with(|states| {
        states.borrow_mut().remove(&(hwnd as usize));
    });
    // SAFETY: RemovePropW tolerates absent properties on live HWNDs.
    unsafe {
        for prop in ALL_PROPS {
            RemovePropW(hwnd, prop);
        }
    }
}
const _: () = assert!(
    usize::BITS == 64,
    "theme colors pack into a 64-bit property"
);

/// Record the colors a control's parent returns for `WM_CTLCOLOR*`.
/// A field is an edit, list or tree filled with the palette's field color.
pub(crate) fn set_colors(
    hwnd: HWND,
    brush: HBRUSH,
    background: COLORREF,
    foreground: COLORREF,
    dark: bool,
    field: bool,
) {
    let packed = (background as usize & 0xff_ffff)
        | ((foreground as usize & 0xff_ffff) << 24)
        | (usize::from(dark) << 48)
        | (1 << 49)
        | (usize::from(field) << 50);
    // SAFETY: The HWND is live; the properties hold plain values, and the
    // surface keeps the brush alive while any of its controls reference it.
    unsafe {
        let changed = !std::ptr::eq(GetPropW(hwnd, BRUSH), brush)
            || GetPropW(hwnd, COLORS) as usize != packed;
        if !changed {
            return;
        }
        let first = GetPropW(hwnd, COLORS).is_null();
        crate::native::set_prop(hwnd, BRUSH, brush as _);
        crate::native::set_prop(hwnd, COLORS, packed as _);
        if !first {
            // Repaint only what changed. Windows and dialogs paint their
            // background in WM_ERASEBKGND; controls paint opaquely.
            let top = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_CHILD == 0;
            crate::native::invalidate(hwnd, top);
        }
    }
}

#[derive(Clone, Copy)]
pub(super) struct Colors {
    pub(super) brush: HBRUSH,
    pub(super) background: COLORREF,
    pub(super) foreground: COLORREF,
    pub(super) dark: bool,
    pub(super) field: bool,
}

impl Colors {
    /// Whether text must be drawn by the host: themed buttons, group boxes,
    /// tabs and status bars ignore `SetTextColor` and use system text.
    pub(super) fn custom(&self) -> bool {
        // SAFETY: GetSysColor has no preconditions.
        self.dark || self.foreground != unsafe { GetSysColor(COLOR_WINDOWTEXT) }
    }
}

pub(super) fn colors(hwnd: HWND) -> Option<Colors> {
    if hwnd.is_null() {
        return None;
    }
    // SAFETY: GetPropW only reads values set by set_colors.
    let packed = unsafe { GetPropW(hwnd, COLORS) } as usize;
    if packed & (1 << 49) == 0 {
        return None;
    }
    Some(Colors {
        // SAFETY: As above.
        brush: unsafe { GetPropW(hwnd, BRUSH) } as HBRUSH,
        background: (packed & 0xff_ffff) as u32,
        foreground: ((packed >> 24) & 0xff_ffff) as u32,
        dark: packed & (1 << 48) != 0,
        field: packed & (1 << 50) != 0,
    })
}

/// Colors for a control or, for inner windows such as radio buttons and
/// combo box edits, the nearest styled ancestor.
pub(super) fn inherited_colors(hwnd: HWND) -> Option<Colors> {
    // SAFETY: GetParent only reads the window hierarchy.
    colors(hwnd).or_else(|| colors(unsafe { GetParent(hwnd) }))
}

/// The accent fill and outline a toggle switch paints with, plus how it
/// lays out. Contrast themes take system colors at paint time.
#[derive(Clone, Copy)]
pub(super) struct Switch {
    pub(super) on: COLORREF,
    pub(super) off: COLORREF,
    pub(super) high_contrast: bool,
    pub(super) rtl: bool,
}

/// Mark a check box as a toggle switch and record its colors for the
/// background it sits on.
pub(crate) fn set_switch(hwnd: HWND, palette: &Palette, background: COLORREF) {
    let colors = palette.switch(background);
    let packed = (colors.on as usize & 0xff_ffff)
        | ((colors.off as usize & 0xff_ffff) << 24)
        | (usize::from(palette.high_contrast()) << 48)
        | (1 << 49)
        | (usize::from(palette.rtl()) << 50);
    // SAFETY: The HWND is live and the property holds a plain value.
    let changed = unsafe { GetPropW(hwnd, SWITCH) } as usize != packed;
    if changed {
        crate::native::set_prop(hwnd, SWITCH, packed as _);
        crate::native::invalidate(hwnd, false);
    }
}

pub(super) fn switch_colors(hwnd: HWND) -> Option<Switch> {
    // SAFETY: GetPropW only reads values set by set_switch.
    let packed = unsafe { GetPropW(hwnd, SWITCH) } as usize;
    (packed & (1 << 49) != 0).then_some(Switch {
        on: (packed & 0xff_ffff) as u32,
        off: ((packed >> 24) & 0xff_ffff) as u32,
        high_contrast: packed & (1 << 48) != 0,
        rtl: packed & (1 << 50) != 0,
    })
}

/// The control classes the painters treat differently.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Class {
    Button,
    Edit,
    ListView,
    TreeView,
    Trackbar,
    Toolbar,
    Status,
    Tab,
    Other,
}

thread_local! {
    /// Classes by window-class atom. Atoms are stable for the process, so
    /// a class name is read once per class, not on every paint or notify.
    static CLASSES: std::cell::RefCell<std::collections::HashMap<usize, Class>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

pub(super) fn class_of(hwnd: HWND) -> Class {
    // SAFETY: GCW_ATOM reads the class of a live HWND on this thread.
    let atom = unsafe { GetClassLongPtrW(hwnd, GCW_ATOM) };
    if atom == 0 {
        return classify(hwnd);
    }
    CLASSES.with(|classes| {
        *classes
            .borrow_mut()
            .entry(atom)
            .or_insert_with(|| classify(hwnd))
    })
}

fn classify(hwnd: HWND) -> Class {
    crate::work::count(crate::work::Op::ClassName);
    let mut name = [0u16; 32];
    // SAFETY: The buffer length is passed with the writable buffer.
    let len = unsafe { GetClassNameW(hwnd, name.as_mut_ptr(), name.len() as i32) };
    let name = String::from_utf16_lossy(&name[..len.max(0) as usize]);
    [
        (BUTTON_CLASS, Class::Button),
        ("Edit", Class::Edit),
        ("SysListView32", Class::ListView),
        ("SysTreeView32", Class::TreeView),
        ("msctls_trackbar32", Class::Trackbar),
        ("ToolbarWindow32", Class::Toolbar),
        (STATUS_CLASS, Class::Status),
        (TAB_CLASS, Class::Tab),
    ]
    .into_iter()
    .find(|(known, _)| name.eq_ignore_ascii_case(known))
    .map_or(Class::Other, |(_, class)| class)
}

/// Store two colors and a few flags in one window property, or remove it.
/// Returns whether the value changed.
pub(super) fn set_pair(
    hwnd: HWND,
    name: PCWSTR,
    pair: Option<(COLORREF, COLORREF)>,
    flags: usize,
) -> bool {
    let packed = pair.map_or(0, |(first, second)| {
        (first as usize & 0xff_ffff)
            | ((second as usize & 0xff_ffff) << 24)
            | ((flags & 0x7fff) << 48)
            | (1 << 63)
    });
    // SAFETY: The HWND is live on this thread and the property holds a
    // plain value.
    unsafe {
        if GetPropW(hwnd, name) as usize == packed {
            return false;
        }
        if packed == 0 {
            RemovePropW(hwnd, name);
        } else {
            crate::native::set_prop(hwnd, name, packed as _);
        }
    }
    true
}

pub(super) fn pair(hwnd: HWND, name: PCWSTR) -> Option<(COLORREF, COLORREF, usize)> {
    // SAFETY: GetPropW only reads values set by set_pair.
    let packed = unsafe { GetPropW(hwnd, name) } as usize;
    (packed >> 63 != 0).then_some((
        (packed & 0xff_ffff) as u32,
        ((packed >> 24) & 0xff_ffff) as u32,
        (packed >> 48) & 0x7fff,
    ))
}

fn repaint_if(hwnd: HWND, changed: bool) {
    if changed {
        // Every custom painter fills its whole area, so skip the erase.
        // SAFETY: The HWND is live on this thread.
        crate::native::invalidate(hwnd, false);
    }
}

/// Draw a list's, tree's, grid's or dropdown's selected rows with these
/// colors, or with the native selection when `None`.
pub(crate) fn set_selection(hwnd: HWND, selection: Option<Selection>) {
    let first = set_pair(
        hwnd,
        SELECTION,
        selection.map(|colors| (colors.fill, colors.text)),
        0,
    );
    let second = set_pair(
        hwnd,
        SELECTION_MUTED,
        selection.map(|colors| (colors.muted, colors.muted_text)),
        0,
    );
    repaint_if(hwnd, first | second);
}

pub(super) fn selection(hwnd: HWND) -> Option<Selection> {
    let (fill, text, _) = pair(hwnd, SELECTION)?;
    let (muted, muted_text, _) = pair(hwnd, SELECTION_MUTED)?;
    Some(Selection {
        fill,
        text,
        muted,
        muted_text,
    })
}

/// Paint a push button as an accent button and, when disabled, as a flat
/// disabled face. `None` keeps the native drawing.
pub(crate) fn set_button(
    hwnd: HWND,
    accent: Option<AccentButton>,
    disabled: Option<ButtonFace>,
    rtl: bool,
) {
    let flags = if rtl { RTL_FLAG } else { 0 };
    let changes = [
        set_pair(
            hwnd,
            ACCENT,
            accent.map(|colors| (colors.fill, colors.text)),
            flags,
        ),
        set_pair(
            hwnd,
            ACCENT_STATES,
            accent.map(|colors| (colors.hover, colors.pressed)),
            0,
        ),
        set_pair(
            hwnd,
            FACE,
            disabled.map(|face| (face.fill, face.text)),
            flags,
        ),
        set_pair(hwnd, FACE_BORDER, disabled.map(|face| (face.border, 0)), 0),
    ];
    repaint_if(hwnd, changes.contains(&true));
}

pub(super) fn accent_button(hwnd: HWND) -> Option<(AccentButton, bool)> {
    let (fill, text, flags) = pair(hwnd, ACCENT)?;
    let (hover, pressed, _) = pair(hwnd, ACCENT_STATES)?;
    Some((
        AccentButton {
            fill,
            hover,
            pressed,
            text,
        },
        flags & RTL_FLAG != 0,
    ))
}

pub(super) fn disabled_face(hwnd: HWND) -> Option<(ButtonFace, bool)> {
    let (fill, text, flags) = pair(hwnd, FACE)?;
    let (border, _, _) = pair(hwnd, FACE_BORDER)?;
    Some((ButtonFace { fill, border, text }, flags & RTL_FLAG != 0))
}

/// Paint a slider or progress bar with these colors, or natively.
pub(crate) fn set_range(hwnd: HWND, range: Option<RangeColors>) {
    let first = set_pair(
        hwnd,
        RANGE,
        range.map(|colors| (colors.fill, colors.track)),
        0,
    );
    let second = set_pair(hwnd, RANGE_THUMB, range.map(|colors| (colors.thumb, 0)), 0);
    // SAFETY: The HWND is live on this thread.
    unsafe {
        if (first | second) && GetCapture() != hwnd && class_of(hwnd) == Class::Trackbar {
            // A trackbar repaints from its last rendering, and its cached
            // background brush, until its enabled state is reapplied.
            crate::native::send_repaint(
                hwnd,
                WM_ENABLE,
                usize::from(IsWindowEnabled(hwnd) != 0),
                0,
            );
        }
    }
    repaint_if(hwnd, first | second);
}

pub(super) fn range(hwnd: HWND) -> Option<RangeColors> {
    let (fill, track, _) = pair(hwnd, RANGE)?;
    let (thumb, _, _) = pair(hwnd, RANGE_THUMB)?;
    Some(RangeColors { fill, track, thumb })
}

/// Paint a list view's column header with these colors, or natively.
pub(crate) fn set_header(hwnd: HWND, colors: Option<HeaderColors>, rtl: bool) {
    if hwnd.is_null() {
        return;
    }
    let flags = if rtl { RTL_FLAG } else { 0 };
    let first = set_pair(
        hwnd,
        HEADER,
        colors.map(|colors| (colors.fill, colors.text)),
        flags,
    );
    let second = set_pair(hwnd, HEADER_LINE, colors.map(|colors| (colors.line, 0)), 0);
    repaint_if(hwnd, first | second);
}

pub(super) fn header_colors(hwnd: HWND) -> Option<(HeaderColors, bool)> {
    let (fill, text, flags) = pair(hwnd, HEADER)?;
    let (line, _, _) = pair(hwnd, HEADER_LINE)?;
    Some((HeaderColors { fill, text, line }, flags & RTL_FLAG != 0))
}

pub(super) fn colors_of_root(hwnd: HWND) -> Option<Colors> {
    // SAFETY: GetAncestor only reads the window hierarchy.
    colors(unsafe { GetAncestor(hwnd, GA_ROOT) })
}

#[derive(Default)]
struct TableState {
    colors: Option<ListColors>,
    styles: Option<TableStyles>,
    hovered: Option<usize>,
    tracking_leave: bool,
}

thread_local! {
    /// Per-HWND Fluent report table colors, shared cell style table, and hover state.
    static TABLE_STATES: std::cell::RefCell<std::collections::HashMap<usize, TableState>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

/// Record modern Fluent colors for a report table (`ListView` or `DataGrid`).
pub(crate) fn set_list_colors(hwnd: HWND, colors: Option<ListColors>) {
    if hwnd.is_null() {
        return;
    }
    let changed = TABLE_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let entry = states.entry(hwnd as usize).or_default();
        if entry.colors == colors {
            return false;
        }
        entry.colors = colors;
        if entry.colors.is_none() && entry.styles.is_none() {
            states.remove(&(hwnd as usize));
        }
        true
    });
    repaint_if(hwnd, changed);
}

/// Attach or detach a shared cell style table for `hwnd`'s custom draw.
pub(crate) fn set_list_styles(hwnd: HWND, styles: Option<TableStyles>) {
    if hwnd.is_null() {
        return;
    }
    TABLE_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let entry = states.entry(hwnd as usize).or_default();
        entry.styles = styles;
        if entry.colors.is_none() && entry.styles.is_none() {
            states.remove(&(hwnd as usize));
        }
    });
}

pub(super) fn list_colors(hwnd: HWND) -> Option<ListColors> {
    TABLE_STATES.with(|states| states.borrow().get(&(hwnd as usize))?.colors)
}

pub(super) fn has_fluent_list(hwnd: HWND) -> bool {
    TABLE_STATES.with(|states| {
        states
            .borrow()
            .get(&(hwnd as usize))
            .and_then(|state| state.colors)
            .is_some_and(|colors| !colors.high_contrast)
    })
}

pub(super) fn list_cell_style(hwnd: HWND, row: usize, column: usize) -> CellStyle {
    TABLE_STATES.with(|states| {
        let states = states.borrow();
        let Some(styles) = states
            .get(&(hwnd as usize))
            .and_then(|state| state.styles.as_ref())
        else {
            return CellStyle::default();
        };
        styles
            .borrow()
            .get(row)
            .and_then(|cells| cells.get(column))
            .copied()
            .unwrap_or_default()
    })
}

pub(super) fn row_has_pill(hwnd: HWND, row: usize) -> bool {
    TABLE_STATES.with(|states| {
        let states = states.borrow();
        let Some(styles) = states
            .get(&(hwnd as usize))
            .and_then(|state| state.styles.as_ref())
        else {
            return false;
        };
        styles
            .borrow()
            .get(row)
            .is_some_and(|cells| cells.iter().any(|cell| cell.pill))
    })
}

pub(super) fn hovered_row(hwnd: HWND) -> Option<usize> {
    TABLE_STATES.with(|states| states.borrow().get(&(hwnd as usize))?.hovered)
}

/// Update hovered row for a Fluent table. Returns `(previous_row, should_track_leave)`
/// when the hovered row changed or mouse-leave tracking must be armed.
pub(super) fn update_hover(hwnd: HWND, next: Option<usize>) -> Option<(Option<usize>, bool)> {
    TABLE_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let state = states.get_mut(&(hwnd as usize))?;
        if state.colors.is_none_or(|colors| colors.high_contrast) {
            return None;
        }
        let changed = state.hovered != next;
        let previous = state.hovered;
        state.hovered = next;
        let arm_leave = !state.tracking_leave && next.is_some();
        if arm_leave {
            state.tracking_leave = true;
        }
        (changed || arm_leave).then_some((previous, arm_leave))
    })
}

/// Clear hover state on `WM_MOUSELEAVE` and return the previously hovered row.
pub(super) fn leave_hover(hwnd: HWND) -> Option<usize> {
    TABLE_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let state = states.get_mut(&(hwnd as usize))?;
        state.tracking_leave = false;
        state.hovered.take()
    })
}

#[cfg(test)]
pub(crate) fn reset_class_cache() {
    CLASSES.with(|cache| cache.borrow_mut().clear());
}
