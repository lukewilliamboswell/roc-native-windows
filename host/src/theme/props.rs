//! Window properties (`SetPropW`) storing per-HWND colors, palettes, and cached class atoms.

use super::*;

const BRUSH: PCWSTR = w!("RocWindows.ThemeBrush");
const COLORS: PCWSTR = w!("RocWindows.ThemeColors");
const SWITCH: PCWSTR = w!("RocWindows.SwitchColors");
const SELECTION: PCWSTR = w!("RocWindows.Selection");
const SELECTION_MUTED: PCWSTR = w!("RocWindows.SelectionMuted");
const BUTTON: PCWSTR = w!("RocWindows.Button");
const BUTTON_STATES: PCWSTR = w!("RocWindows.ButtonStates");
const BUTTON_BORDER: PCWSTR = w!("RocWindows.ButtonBorder");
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
const ALL_PROPS: [PCWSTR; 15] = [
    BRUSH,
    COLORS,
    SWITCH,
    SELECTION,
    SELECTION_MUTED,
    BUTTON,
    BUTTON_STATES,
    BUTTON_BORDER,
    FACE,
    FACE_BORDER,
    RANGE,
    RANGE_THUMB,
    HEADER,
    HEADER_LINE,
    CAPTION,
];
const RTL_FLAG: usize = 1;
const BORDER_FLAG: usize = 2;
const BOTTOM_BORDER_FLAG: usize = 4;

/// Remove every window property installed by `theme` before HWND destruction.
pub(crate) fn clear_props(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    let key = hwnd as usize;
    TABLE_STATES.with(|states| {
        states.borrow_mut().remove(&key);
    });
    TAB_STYLES.with(|map| {
        map.borrow_mut().remove(&key);
    });
    TAB_BADGES.with(|map| {
        map.borrow_mut().remove(&key);
    });
    TAB_HOVER.with(|map| {
        map.borrow_mut().remove(&key);
    });
    DROP_TARGETS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    DROP_ACTIVE.with(|set| {
        set.borrow_mut().remove(&key);
    });
    MENU_CHEVRONS.with(|set| {
        set.borrow_mut().remove(&key);
    });
    BADGES.with(|map| {
        map.borrow_mut().remove(&key);
    });
    LINKS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    EXPANDER_HEADERS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    ICON_BUTTONS.with(|map| {
        map.borrow_mut().remove(&key);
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
#[allow(clippy::too_many_arguments)]
pub(crate) fn set_colors(
    hwnd: HWND,
    brush: HBRUSH,
    background: COLORREF,
    foreground: COLORREF,
    dark: bool,
    field: bool,
    high_contrast: bool,
    rtl: bool,
) {
    let packed = (background as usize & 0xff_ffff)
        | ((foreground as usize & 0xff_ffff) << 24)
        | (usize::from(dark) << 48)
        | (1 << 49)
        | (usize::from(field) << 50)
        | (usize::from(high_contrast) << 51)
        | (usize::from(rtl) << 52);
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
    pub(super) high_contrast: bool,
    pub(super) rtl: bool,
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
        high_contrast: packed & (1 << 51) != 0,
        rtl: packed & (1 << 52) != 0,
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

/// Paint a push button in Fluent rounded style and, when disabled, as a flat
/// disabled face. `None` keeps native drawing (used in High Contrast themes).
pub(crate) fn set_button(
    hwnd: HWND,
    button: Option<ButtonPalette>,
    disabled: Option<ButtonFace>,
    rtl: bool,
) {
    let rtl_flag = if rtl { RTL_FLAG } else { 0 };
    let button_flags = button.map_or(0, |colors| {
        rtl_flag
            | if colors.border.is_some() {
                BORDER_FLAG
            } else {
                0
            }
            | if colors.bottom_border.is_some() {
                BOTTOM_BORDER_FLAG
            } else {
                0
            }
    });
    let changes = [
        set_pair(
            hwnd,
            BUTTON,
            button.map(|colors| (colors.fill, colors.text)),
            button_flags,
        ),
        set_pair(
            hwnd,
            BUTTON_STATES,
            button.map(|colors| (colors.hover, colors.pressed)),
            0,
        ),
        set_pair(
            hwnd,
            BUTTON_BORDER,
            button.map(|colors| {
                (
                    colors.border.unwrap_or(0),
                    colors.bottom_border.unwrap_or(0),
                )
            }),
            0,
        ),
        set_pair(
            hwnd,
            FACE,
            disabled.map(|face| (face.fill, face.text)),
            rtl_flag,
        ),
        set_pair(hwnd, FACE_BORDER, disabled.map(|face| (face.border, 0)), 0),
    ];
    repaint_if(hwnd, changes.contains(&true));
}

pub(super) fn button_palette(hwnd: HWND) -> Option<(ButtonPalette, bool)> {
    let (fill, text, flags) = pair(hwnd, BUTTON)?;
    let (hover, pressed, _) = pair(hwnd, BUTTON_STATES)?;
    let (border_color, bottom_color, _) = pair(hwnd, BUTTON_BORDER)?;
    Some((
        ButtonPalette {
            fill,
            hover,
            pressed,
            text,
            border: (flags & BORDER_FLAG != 0).then_some(border_color),
            bottom_border: (flags & BOTTOM_BORDER_FLAG != 0).then_some(bottom_color),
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

/// Visual configuration for Fluent custom-painted tab strips.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct TabStyleConfig {
    pub(crate) colors: TabColors,
    pub(crate) segmented: bool,
    pub(crate) rtl: bool,
}

/// Visual configuration for Fluent custom-painted file drop targets.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct DropTargetConfig {
    pub(crate) colors: DropTargetColors,
    pub(crate) borderless: bool,
    pub(crate) show_label: bool,
    pub(crate) radius: i32,
    pub(crate) rtl: bool,
}

thread_local! {
    static TAB_STYLES: std::cell::RefCell<std::collections::HashMap<usize, TabStyleConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static TAB_BADGES: std::cell::RefCell<std::collections::HashMap<usize, Vec<String>>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static TAB_HOVER: std::cell::RefCell<std::collections::HashMap<usize, i32>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static DROP_TARGETS: std::cell::RefCell<std::collections::HashMap<usize, DropTargetConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static DROP_ACTIVE: std::cell::RefCell<std::collections::HashSet<usize>> =
        std::cell::RefCell::new(std::collections::HashSet::new());
}

/// Set Fluent tab strip styling for `hwnd`, or `None` to fall back to native painting.
pub(crate) fn set_tab_style(hwnd: HWND, config: Option<TabStyleConfig>) {
    if hwnd.is_null() {
        return;
    }
    let changed = TAB_STYLES.with(|map| {
        let mut map = map.borrow_mut();
        match config {
            Some(config) => map.insert(hwnd as usize, config) != Some(config),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn tab_style(hwnd: HWND) -> Option<TabStyleConfig> {
    TAB_STYLES.with(|map| map.borrow().get(&(hwnd as usize)).copied())
}

pub(super) fn has_tab_style(hwnd: HWND) -> bool {
    TAB_STYLES.with(|map| map.borrow().contains_key(&(hwnd as usize)))
}

/// Record per-tab badge strings for `hwnd`. Repaints only if badges changed.
pub(crate) fn set_tab_badges(hwnd: HWND, badges: Vec<String>) {
    if hwnd.is_null() {
        return;
    }
    let any = badges.iter().any(|badge| !badge.is_empty());
    let changed = TAB_BADGES.with(|map| {
        let mut map = map.borrow_mut();
        if !any {
            map.remove(&(hwnd as usize)).is_some()
        } else if map.get(&(hwnd as usize)) == Some(&badges) {
            false
        } else {
            map.insert(hwnd as usize, badges);
            true
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn with_tab_badges<R>(hwnd: HWND, f: impl FnOnce(&[String]) -> R) -> R {
    TAB_BADGES.with(|map| {
        let map = map.borrow();
        f(map.get(&(hwnd as usize)).map_or(&[], Vec::as_slice))
    })
}

pub(super) fn tab_hover(hwnd: HWND) -> i32 {
    TAB_HOVER.with(|map| map.borrow().get(&(hwnd as usize)).copied().unwrap_or(-1))
}

pub(super) fn set_tab_hover(hwnd: HWND, index: i32) -> bool {
    TAB_HOVER.with(|map| {
        let mut map = map.borrow_mut();
        if index < 0 {
            map.remove(&(hwnd as usize)).is_some_and(|old| old >= 0)
        } else {
            map.insert(hwnd as usize, index).unwrap_or(-1) != index
        }
    })
}

/// Set Fluent file drop target styling for `hwnd`, or `None` for native painting.
pub(crate) fn set_drop_target(hwnd: HWND, config: Option<DropTargetConfig>) {
    if hwnd.is_null() {
        return;
    }
    let changed = DROP_TARGETS.with(|map| {
        let mut map = map.borrow_mut();
        match config {
            Some(config) => map.insert(hwnd as usize, config) != Some(config),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn drop_target(hwnd: HWND) -> Option<DropTargetConfig> {
    DROP_TARGETS.with(|map| map.borrow().get(&(hwnd as usize)).copied())
}

/// Set whether an active file drag is currently hovering over `hwnd`.
pub(crate) fn set_drop_target_active(hwnd: HWND, active: bool) {
    if hwnd.is_null() {
        return;
    }
    let changed = DROP_ACTIVE.with(|set| {
        let mut set = set.borrow_mut();
        if active {
            set.insert(hwnd as usize)
        } else {
            set.remove(&(hwnd as usize))
        }
    });
    repaint_if(hwnd, changed);
}

pub(crate) fn drop_target_active(hwnd: HWND) -> bool {
    DROP_ACTIVE.with(|set| set.borrow().contains(&(hwnd as usize)))
}

/// Visual configuration for standalone `Ui.badge` pills.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct BadgeConfig {
    pub(crate) outer_bg: COLORREF,
    pub(crate) fill: COLORREF,
    pub(crate) text: COLORREF,
    pub(crate) high_contrast: bool,
    pub(crate) rtl: bool,
}

/// Visual configuration for a `Ui.expander` header button.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ExpanderHeaderConfig {
    pub(crate) colors: ExpanderColors,
    pub(crate) expanded: bool,
    pub(crate) subtitle: String,
    pub(crate) strong_font: usize,
    pub(crate) caption_font: usize,
}

/// Vector glyph for compact Fluent icon buttons (dismiss/clear).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum IconGlyph {
    Close,
}

/// Visual configuration for compact Fluent icon buttons (`×` dismiss/clear).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct IconButtonConfig {
    pub(crate) glyph: IconGlyph,
    pub(crate) background: COLORREF,
    pub(crate) hover: COLORREF,
    pub(crate) pressed: COLORREF,
    pub(crate) foreground: COLORREF,
    pub(crate) disabled: COLORREF,
    pub(crate) high_contrast: bool,
}

thread_local! {
    static MENU_CHEVRONS: std::cell::RefCell<std::collections::HashSet<usize>> =
        std::cell::RefCell::new(std::collections::HashSet::new());
    static BADGES: std::cell::RefCell<std::collections::HashMap<usize, BadgeConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static LINKS: std::cell::RefCell<std::collections::HashMap<usize, LinkColors>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static EXPANDER_HEADERS: std::cell::RefCell<std::collections::HashMap<usize, ExpanderHeaderConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static ICON_BUTTONS: std::cell::RefCell<std::collections::HashMap<usize, IconButtonConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

/// Mark a push button as a `Ui.menu_button` so it renders a trailing downward chevron.
pub(crate) fn set_menu_chevron(hwnd: HWND, enabled: bool) {
    if hwnd.is_null() {
        return;
    }
    let changed = MENU_CHEVRONS.with(|set| {
        let mut set = set.borrow_mut();
        if enabled {
            set.insert(hwnd as usize)
        } else {
            set.remove(&(hwnd as usize))
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn has_menu_chevron(hwnd: HWND) -> bool {
    MENU_CHEVRONS.with(|set| set.borrow().contains(&(hwnd as usize)))
}

/// Set standalone `Ui.badge` pill configuration.
pub(crate) fn set_badge(hwnd: HWND, config: Option<BadgeConfig>) {
    if hwnd.is_null() {
        return;
    }
    let changed = BADGES.with(|map| {
        let mut map = map.borrow_mut();
        match config {
            Some(config) => map.insert(hwnd as usize, config) != Some(config),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn badge_config(hwnd: HWND) -> Option<BadgeConfig> {
    BADGES.with(|map| map.borrow().get(&(hwnd as usize)).copied())
}

/// Set `Ui.link` hyperlink colors.
pub(crate) fn set_link(hwnd: HWND, colors: Option<LinkColors>) {
    if hwnd.is_null() {
        return;
    }
    let changed = LINKS.with(|map| {
        let mut map = map.borrow_mut();
        match colors {
            Some(colors) => map.insert(hwnd as usize, colors) != Some(colors),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn link_colors(hwnd: HWND) -> Option<LinkColors> {
    LINKS.with(|map| map.borrow().get(&(hwnd as usize)).copied())
}

/// Set `Ui.expander` header card configuration.
pub(crate) fn set_expander_header(hwnd: HWND, config: Option<ExpanderHeaderConfig>) {
    if hwnd.is_null() {
        return;
    }
    let changed = EXPANDER_HEADERS.with(|map| {
        let mut map = map.borrow_mut();
        match config {
            Some(config) => map.insert(hwnd as usize, config.clone()) != Some(config),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn with_expander_header<R>(
    hwnd: HWND,
    f: impl FnOnce(&ExpanderHeaderConfig) -> R,
) -> Option<R> {
    EXPANDER_HEADERS.with(|map| map.borrow().get(&(hwnd as usize)).map(f))
}

/// Set compact icon button configuration (dismiss / clear `×` buttons).
pub(crate) fn set_icon_button(hwnd: HWND, config: Option<IconButtonConfig>) {
    if hwnd.is_null() {
        return;
    }
    let changed = ICON_BUTTONS.with(|map| {
        let mut map = map.borrow_mut();
        match config {
            Some(config) => map.insert(hwnd as usize, config) != Some(config),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn icon_button(hwnd: HWND) -> Option<IconButtonConfig> {
    ICON_BUTTONS.with(|map| map.borrow().get(&(hwnd as usize)).copied())
}

#[cfg(test)]
pub(crate) fn reset_class_cache() {
    CLASSES.with(|cache| cache.borrow_mut().clear());
}
