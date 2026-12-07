//! Window properties (`SetPropW`) storing per-HWND colors, palettes, and cached class atoms.

use super::*;

const BRUSH: PCWSTR = w!("RocWindows.ThemeBrush");
const COLORS: PCWSTR = w!("RocWindows.ThemeColors");
const HEADER: PCWSTR = w!("RocWindows.Header");
const HEADER_LINE: PCWSTR = w!("RocWindows.HeaderLine");
pub(super) const CAPTION: PCWSTR = w!("RocWindows.Caption");
pub(super) const BORDER_CORNERS: PCWSTR = w!("RocWindows.BorderCorners");
const STATUS_CLASS: &str = "msctls_statusbar32";
const TAB_CLASS: &str = "SysTabControl32";
const BUTTON_CLASS: &str = "Button";
const ALL_PROPS: [PCWSTR; 6] = [BRUSH, COLORS, HEADER, HEADER_LINE, CAPTION, BORDER_CORNERS];
const RTL_FLAG: usize = 1;

/// Remove every window property installed by `theme` before HWND destruction.
pub(crate) fn clear_props(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    super::ground::forget_child(hwnd);
    motion::cleanup(hwnd);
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
    BUTTON_GLYPHS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    TOOLBAR_GLYPHS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    HEADER_INTERACTION.with(|map| {
        map.borrow_mut().remove(&key);
    });
    TAB_GLYPHS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    TREE_GLYPHS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    CHECK_COLORS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    FIELD_STATES.with(|map| {
        map.borrow_mut().remove(&key);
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
    SWITCHES.with(|map| {
        map.borrow_mut().remove(&key);
    });
    SELECTIONS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    BUTTONS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    RANGES.with(|map| {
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
        let prev_brush = GetPropW(hwnd, BRUSH);
        let prev_colors = GetPropW(hwnd, COLORS);
        let brush_changed = !std::ptr::eq(prev_brush, brush);
        let colors_changed = prev_colors as usize != packed;
        if !brush_changed && !colors_changed {
            return;
        }
        let first = prev_colors.is_null();
        if brush_changed {
            crate::native::set_prop(hwnd, BRUSH, brush as _);
        }
        if colors_changed {
            crate::native::set_prop(hwnd, COLORS, packed as _);
        }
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
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) struct Switch {
    pub(super) on: COLORREF,
    pub(super) off: COLORREF,
    pub(super) high_contrast: bool,
    pub(super) rtl: bool,
    pub(super) square: bool,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct ButtonConfig {
    button: Option<ButtonPalette>,
    disabled: Option<ButtonFace>,
    rtl: bool,
}

thread_local! {
    static SWITCHES: std::cell::RefCell<std::collections::HashMap<usize, Switch>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static SELECTIONS: std::cell::RefCell<std::collections::HashMap<usize, Selection>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static BUTTONS: std::cell::RefCell<std::collections::HashMap<usize, ButtonConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static RANGES: std::cell::RefCell<std::collections::HashMap<usize, RangeColors>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

/// Mark a check box as a toggle switch and record its colors for the
/// background it sits on.
pub(crate) fn set_switch(hwnd: HWND, palette: &Palette, background: COLORREF) {
    let colors = palette.switch(background);
    let next = Switch {
        on: colors.on,
        off: colors.off,
        high_contrast: palette.high_contrast(),
        rtl: palette.rtl(),
        square: palette.square_corners(),
    };
    let changed = SWITCHES.with(|map| {
        let mut map = map.borrow_mut();
        if map.get(&(hwnd as usize)) == Some(&next) {
            false
        } else {
            map.insert(hwnd as usize, next);
            true
        }
    });
    if changed {
        motion::cleanup(hwnd);
        crate::native::invalidate(hwnd, false);
    }
}

pub(super) fn switch_colors(hwnd: HWND) -> Option<Switch> {
    SWITCHES.with(|map| map.borrow().get(&(hwnd as usize)).copied())
}

/// The control classes the painters treat differently.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Class {
    Button,
    Edit,
    ComboBox,
    ListBox,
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
        ("ComboBox", Class::ComboBox),
        ("ListBox", Class::ListBox),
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
    let changed = SELECTIONS.with(|map| {
        let mut map = map.borrow_mut();
        match selection {
            Some(colors) if map.get(&(hwnd as usize)) == Some(&colors) => false,
            Some(colors) => {
                map.insert(hwnd as usize, colors);
                true
            }
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn selection(hwnd: HWND) -> Option<Selection> {
    SELECTIONS.with(|map| map.borrow().get(&(hwnd as usize)).copied())
}

/// Paint a push button in Fluent rounded style and, when disabled, as a flat
/// disabled face. `None` keeps native drawing (used in High Contrast themes).
pub(crate) fn set_button(
    hwnd: HWND,
    button: Option<ButtonPalette>,
    disabled: Option<ButtonFace>,
    rtl: bool,
) {
    let changed = BUTTONS.with(|map| {
        let mut map = map.borrow_mut();
        if button.is_none() && disabled.is_none() {
            map.remove(&(hwnd as usize)).is_some()
        } else {
            let next = ButtonConfig {
                button,
                disabled,
                rtl,
            };
            if map.get(&(hwnd as usize)) == Some(&next) {
                false
            } else {
                map.insert(hwnd as usize, next);
                true
            }
        }
    });
    if changed {
        motion::cleanup(hwnd);
    }
    repaint_if(hwnd, changed);
}

pub(super) fn button_palette(hwnd: HWND) -> Option<(ButtonPalette, bool)> {
    BUTTONS.with(|map| {
        let config = map.borrow().get(&(hwnd as usize)).copied()?;
        config.button.map(|palette| (palette, config.rtl))
    })
}

pub(super) fn disabled_face(hwnd: HWND) -> Option<(ButtonFace, bool)> {
    BUTTONS.with(|map| {
        let config = map.borrow().get(&(hwnd as usize)).copied()?;
        config.disabled.map(|face| (face, config.rtl))
    })
}

/// Paint a slider or progress bar with these colors, or natively.
pub(crate) fn set_range(hwnd: HWND, range: Option<RangeColors>) {
    let changed = RANGES.with(|map| {
        let mut map = map.borrow_mut();
        match range {
            Some(colors) if map.get(&(hwnd as usize)) == Some(&colors) => false,
            Some(colors) => {
                map.insert(hwnd as usize, colors);
                true
            }
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    // SAFETY: The HWND is live on this thread.
    unsafe {
        if changed && GetCapture() != hwnd && class_of(hwnd) == Class::Trackbar {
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
    repaint_if(hwnd, changed);
}

pub(super) fn range(hwnd: HWND) -> Option<RangeColors> {
    RANGES.with(|map| map.borrow().get(&(hwnd as usize)).copied())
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

#[derive(Clone, Copy, Default, PartialEq, Eq)]
pub(super) struct HeaderInteraction {
    pub(super) hot_item: Option<usize>,
    pub(super) pressed_item: Option<usize>,
    pub(super) tracking_leave: bool,
}

thread_local! {
    static HEADER_INTERACTION: std::cell::RefCell<std::collections::HashMap<usize, HeaderInteraction>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

pub(super) fn header_interaction(hwnd: HWND) -> HeaderInteraction {
    HEADER_INTERACTION.with(|map| {
        map.borrow()
            .get(&(hwnd as usize))
            .copied()
            .unwrap_or_default()
    })
}

pub(super) fn set_header_hot(hwnd: HWND, hot_item: Option<usize>) -> (bool, bool) {
    HEADER_INTERACTION.with(|map| {
        let mut map = map.borrow_mut();
        let state = map.entry(hwnd as usize).or_default();
        let changed = state.hot_item != hot_item;
        state.hot_item = hot_item;
        let arm_leave = hot_item.is_some() && !state.tracking_leave;
        if arm_leave {
            state.tracking_leave = true;
        }
        (changed, arm_leave)
    })
}

pub(super) fn leave_header_hot(hwnd: HWND) -> bool {
    HEADER_INTERACTION.with(|map| {
        let mut map = map.borrow_mut();
        let Some(state) = map.get_mut(&(hwnd as usize)) else {
            return false;
        };
        state.tracking_leave = false;
        state.hot_item.take().is_some()
    })
}

pub(super) fn set_header_pressed(hwnd: HWND, pressed_item: Option<usize>) -> bool {
    HEADER_INTERACTION.with(|map| {
        let mut map = map.borrow_mut();
        let state = map.entry(hwnd as usize).or_default();
        let changed = state.pressed_item != pressed_item;
        state.pressed_item = pressed_item;
        changed
    })
}

pub(super) fn colors_of_root(hwnd: HWND) -> Option<Colors> {
    // SAFETY: GetAncestor only reads the window hierarchy.
    colors(unsafe { GetAncestor(hwnd, GA_ROOT) })
}

#[derive(Default)]
struct TableState {
    colors: Option<ListColors>,
    styles: Option<TableStyles>,
    tabular: Vec<bool>,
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

/// Record which columns of a report table render with tabular numerals.
pub(crate) fn set_list_tabular(hwnd: HWND, tabular: Vec<bool>) {
    if hwnd.is_null() {
        return;
    }
    let changed = TABLE_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let entry = states.entry(hwnd as usize).or_default();
        if entry.tabular == tabular {
            return false;
        }
        entry.tabular = tabular;
        if entry.colors.is_none() && entry.styles.is_none() && entry.tabular.is_empty() {
            states.remove(&(hwnd as usize));
        }
        true
    });
    repaint_if(hwnd, changed);
}

pub(super) fn list_column_tabular(hwnd: HWND, column: usize) -> bool {
    TABLE_STATES.with(|states| {
        states
            .borrow()
            .get(&(hwnd as usize))
            .and_then(|state| state.tabular.get(column))
            .copied()
            .unwrap_or(false)
    })
}

pub(super) fn list_any_tabular(hwnd: HWND) -> bool {
    TABLE_STATES.with(|states| {
        states
            .borrow()
            .get(&(hwnd as usize))
            .is_some_and(|state| state.tabular.iter().any(|&flag| flag))
    })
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
            .is_some_and(|cells| cells.iter().any(|cell| cell.is_pill()))
    })
}

pub(super) fn row_has_heat(hwnd: HWND, row: usize) -> bool {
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
            .is_some_and(|cells| cells.iter().any(|cell| cell.heat_level().is_some()))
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

#[derive(Clone, Debug, PartialEq, Eq)]
struct ToolbarGlyphs {
    font: usize,
    glyphs: BTreeMap<u16, char>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct TreeGlyphs {
    font: usize,
    glyphs: BTreeMap<i32, char>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct TabGlyphs {
    font: usize,
    glyphs: Vec<Option<char>>,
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
    static BUTTON_GLYPHS: std::cell::RefCell<std::collections::HashMap<usize, (char, usize)>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static TOOLBAR_GLYPHS: std::cell::RefCell<std::collections::HashMap<usize, ToolbarGlyphs>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static TAB_GLYPHS: std::cell::RefCell<std::collections::HashMap<usize, TabGlyphs>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static TREE_GLYPHS: std::cell::RefCell<std::collections::HashMap<usize, TreeGlyphs>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

/// Record a vector glyph and cached Segoe Fluent Icons `HFONT` for a push button.
pub(crate) fn set_button_glyph(hwnd: HWND, glyph: Option<(char, HFONT)>) {
    if hwnd.is_null() {
        return;
    }
    let next = glyph.map(|(ch, font)| (ch, font as usize));
    let changed = BUTTON_GLYPHS.with(|map| {
        let mut map = map.borrow_mut();
        match next {
            Some(value) => map.insert(hwnd as usize, value) != Some(value),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn button_glyph(hwnd: HWND) -> Option<(char, HFONT)> {
    BUTTON_GLYPHS.with(|map| {
        map.borrow()
            .get(&(hwnd as usize))
            .map(|&(ch, font)| (ch, font as HFONT))
    })
}

/// Record per-command vector glyphs and cached icon `HFONT` for a toolbar.
pub(crate) fn set_toolbar_glyphs(hwnd: HWND, glyphs: BTreeMap<u16, char>, font: Option<HFONT>) {
    if hwnd.is_null() {
        return;
    }
    let next = (!glyphs.is_empty())
        .then_some(font)
        .flatten()
        .map(|font| ToolbarGlyphs {
            font: font as usize,
            glyphs,
        });
    let changed = TOOLBAR_GLYPHS.with(|map| {
        let mut map = map.borrow_mut();
        match next {
            Some(value) => map.insert(hwnd as usize, value.clone()) != Some(value),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn toolbar_glyph(hwnd: HWND, command_id: u16) -> Option<(char, HFONT)> {
    TOOLBAR_GLYPHS.with(|map| {
        let map = map.borrow();
        let entry = map.get(&(hwnd as usize))?;
        let &ch = entry.glyphs.get(&command_id)?;
        Some((ch, entry.font as HFONT))
    })
}

pub(super) fn has_toolbar_glyphs(hwnd: HWND) -> bool {
    TOOLBAR_GLYPHS.with(|map| map.borrow().contains_key(&(hwnd as usize)))
}

/// Record the vector glyph each blank image-list slot of a tree view shows,
/// and the cached icon `HFONT` to draw them with.
pub(crate) fn set_tree_glyphs(hwnd: HWND, glyphs: BTreeMap<i32, char>, font: Option<HFONT>) {
    if hwnd.is_null() {
        return;
    }
    let next = (!glyphs.is_empty())
        .then_some(font)
        .flatten()
        .map(|font| TreeGlyphs {
            font: font as usize,
            glyphs,
        });
    let changed = TREE_GLYPHS.with(|map| {
        let mut map = map.borrow_mut();
        match next {
            Some(value) => map.insert(hwnd as usize, value.clone()) != Some(value),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn tree_glyph(hwnd: HWND, image: i32) -> Option<(char, HFONT)> {
    TREE_GLYPHS.with(|map| {
        let map = map.borrow();
        let entry = map.get(&(hwnd as usize))?;
        let &ch = entry.glyphs.get(&image)?;
        Some((ch, entry.font as HFONT))
    })
}

pub(super) fn has_tree_glyphs(hwnd: HWND) -> bool {
    TREE_GLYPHS.with(|map| map.borrow().contains_key(&(hwnd as usize)))
}

/// Record per-tab vector glyphs and cached icon `HFONT` for a tab strip.
pub(crate) fn set_tab_glyphs(hwnd: HWND, glyphs: Vec<Option<char>>, font: Option<HFONT>) {
    if hwnd.is_null() {
        return;
    }
    let any = glyphs.iter().any(Option::is_some);
    let next = any.then_some(font).flatten().map(|font| TabGlyphs {
        font: font as usize,
        glyphs,
    });
    let changed = TAB_GLYPHS.with(|map| {
        let mut map = map.borrow_mut();
        match next {
            Some(value) => map.insert(hwnd as usize, value.clone()) != Some(value),
            None => map.remove(&(hwnd as usize)).is_some(),
        }
    });
    repaint_if(hwnd, changed);
}

pub(super) fn tab_glyph(hwnd: HWND, index: usize) -> Option<(char, HFONT)> {
    TAB_GLYPHS.with(|map| {
        let map = map.borrow();
        let entry = map.get(&(hwnd as usize))?;
        let ch = entry.glyphs.get(index).copied().flatten()?;
        Some((ch, entry.font as HFONT))
    })
}

pub(super) fn has_tab_glyphs(hwnd: HWND) -> bool {
    TAB_GLYPHS.with(|map| map.borrow().contains_key(&(hwnd as usize)))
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
    if changed {
        motion::cleanup(hwnd);
    }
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

#[derive(Default)]
struct FieldState {
    colors: Option<FieldColors>,
    invalid: bool,
    hovered: bool,
    pressed: bool,
    tracking_leave: bool,
    hovered_item: Option<isize>,
}

thread_local! {
    static CHECK_COLORS: std::cell::RefCell<std::collections::HashMap<usize, (CheckColors, bool)>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static FIELD_STATES: std::cell::RefCell<std::collections::HashMap<usize, FieldState>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

/// Record Fluent checkbox/radio colors for `hwnd`, or `None` for High Contrast native drawing.
pub(crate) fn set_check(hwnd: HWND, colors: Option<CheckColors>, rtl: bool) {
    if hwnd.is_null() {
        return;
    }
    let (changed, accent_only) = CHECK_COLORS.with(|map| {
        let mut map = map.borrow_mut();
        match colors {
            Some(next) => {
                let prev = map.insert(hwnd as usize, (next, rtl));
                match prev {
                    Some((old, old_rtl)) if old == next && old_rtl == rtl => (false, false),
                    Some((old, old_rtl))
                        if old_rtl == rtl
                            && old.field == next.field
                            && old.field_hover == next.field_hover
                            && old.field_pressed == next.field_pressed
                            && old.border == next.border
                            && old.border_hover == next.border_hover
                            && old.text == next.text
                            && old.focus == next.focus =>
                    {
                        (true, true)
                    }
                    _ => (true, false),
                }
            }
            None => (map.remove(&(hwnd as usize)).is_some(), false),
        }
    });
    if !changed {
        return;
    }
    if accent_only {
        // An unchecked checkbox or unselected radio shows no accent pixels,
        // so a pure accent-hue change does not need to repaint it.
        // SAFETY: `hwnd` is a live Button control on this thread.
        let checked = unsafe { SendMessageW(hwnd, BM_GETCHECK, 0, 0) } as u32 != BST_UNCHECKED;
        if !checked {
            return;
        }
    }
    repaint_if(hwnd, true);
}

pub(super) fn check_colors(hwnd: HWND) -> Option<(CheckColors, bool)> {
    if hwnd.is_null() {
        return None;
    }
    let found = CHECK_COLORS.with(|map| map.borrow().get(&(hwnd as usize)).copied());
    found.or_else(|| {
        // SAFETY: GetParent only reads the window hierarchy.
        let parent = unsafe { GetParent(hwnd) };
        if parent.is_null() {
            None
        } else {
            CHECK_COLORS.with(|map| map.borrow().get(&(parent as usize)).copied())
        }
    })
}

/// Record Fluent field colors for an edit, combo box, list box, or tree view.
/// `None` delegates back to Windows (used in High Contrast themes).
pub(crate) fn set_field_colors(hwnd: HWND, colors: Option<FieldColors>) {
    if hwnd.is_null() {
        return;
    }
    let (changed, had_previous, accent_only) = FIELD_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let entry = states.entry(hwnd as usize).or_default();
        let prev = entry.colors;
        let had_previous = prev.is_some();
        if prev == colors {
            return (false, had_previous, false);
        }
        let accent_only = matches!(
            (prev, colors),
            (Some(old), Some(next))
                if old.outer == next.outer
                    && old.fill == next.fill
                    && old.fill_hover == next.fill_hover
                    && old.fill_pressed == next.fill_pressed
                    && old.border == next.border
                    && old.border_hover == next.border_hover
                    && old.bottom_border == next.bottom_border
                    && old.critical == next.critical
                    && old.text == next.text
                    && old.muted_text == next.muted_text
                    && old.selected_inactive == next.selected_inactive
                    && old.hover_row == next.hover_row
                    && old.focus == next.focus
                    && old.rtl == next.rtl
        );
        entry.colors = colors;
        if entry.colors.is_none() && !entry.invalid {
            states.remove(&(hwnd as usize));
        }
        (true, had_previous, accent_only)
    });
    if !changed {
        return;
    }
    let class = class_of(hwnd);
    if accent_only && matches!(class, Class::Edit | Class::ComboBox) {
        // An unfocused edit or combo box shows no accent pixels.
        // SAFETY: GetFocus reads this thread's focus.
        if unsafe { GetFocus() } != hwnd {
            return;
        }
    }
    repaint_if(hwnd, true);
    if had_previous
        && (class == Class::Edit
            || (!accent_only && matches!(class, Class::ListBox | Class::TreeView)))
    {
        crate::native::redraw(hwnd, RDW_FRAME | RDW_INVALIDATE);
    }
}

/// Record whether an edit field currently has invalid validation feedback.
pub(crate) fn set_field_invalid(hwnd: HWND, invalid: bool) {
    if hwnd.is_null() {
        return;
    }
    let changed = FIELD_STATES.with(|states| {
        let mut states = states.borrow_mut();
        if !invalid {
            let Some(entry) = states.get_mut(&(hwnd as usize)) else {
                return false;
            };
            if !entry.invalid {
                return false;
            }
            entry.invalid = false;
            if entry.colors.is_none() {
                states.remove(&(hwnd as usize));
            }
            return true;
        }
        let entry = states.entry(hwnd as usize).or_default();
        if entry.invalid {
            return false;
        }
        entry.invalid = true;
        true
    });
    if changed {
        crate::native::redraw(hwnd, RDW_FRAME | RDW_INVALIDATE);
    }
}

pub(super) fn field_colors(hwnd: HWND) -> Option<FieldColors> {
    if hwnd.is_null() {
        return None;
    }
    FIELD_STATES.with(|states| states.borrow().get(&(hwnd as usize))?.colors)
}

pub(super) fn has_fluent_field(hwnd: HWND) -> bool {
    field_colors(hwnd).is_some()
}

pub(super) fn field_invalid(hwnd: HWND) -> bool {
    FIELD_STATES.with(|states| {
        states
            .borrow()
            .get(&(hwnd as usize))
            .is_some_and(|state| state.invalid)
    })
}

pub(super) fn field_hovered(hwnd: HWND) -> bool {
    FIELD_STATES.with(|states| {
        states
            .borrow()
            .get(&(hwnd as usize))
            .is_some_and(|state| state.hovered)
    })
}

pub(super) fn field_pressed(hwnd: HWND) -> bool {
    FIELD_STATES.with(|states| {
        states
            .borrow()
            .get(&(hwnd as usize))
            .is_some_and(|state| state.pressed)
    })
}

pub(super) fn set_field_hover(hwnd: HWND, hovered: bool) -> (bool, bool) {
    FIELD_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let Some(state) = states.get_mut(&(hwnd as usize)) else {
            return (false, false);
        };
        if state.colors.is_none() {
            return (false, false);
        }
        let changed = state.hovered != hovered;
        state.hovered = hovered;
        let arm_leave = hovered && !state.tracking_leave;
        if arm_leave {
            state.tracking_leave = true;
        }
        (changed, arm_leave)
    })
}

pub(super) fn leave_field_hover(hwnd: HWND) -> bool {
    FIELD_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let Some(state) = states.get_mut(&(hwnd as usize)) else {
            return false;
        };
        state.tracking_leave = false;
        std::mem::replace(&mut state.hovered, false)
    })
}

pub(super) fn set_field_pressed(hwnd: HWND, pressed: bool) -> bool {
    FIELD_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let Some(state) = states.get_mut(&(hwnd as usize)) else {
            return false;
        };
        if state.colors.is_none() {
            return false;
        }
        let changed = state.pressed != pressed;
        state.pressed = pressed;
        changed
    })
}

pub(super) fn field_hovered_item(hwnd: HWND) -> Option<isize> {
    FIELD_STATES.with(|states| states.borrow().get(&(hwnd as usize))?.hovered_item)
}

pub(super) fn update_field_hovered_item(
    hwnd: HWND,
    next: Option<isize>,
) -> Option<(Option<isize>, bool)> {
    FIELD_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let state = states.get_mut(&(hwnd as usize))?;
        state.colors?;
        let changed = state.hovered_item != next;
        let previous = state.hovered_item;
        state.hovered_item = next;
        let arm_leave = !state.tracking_leave && next.is_some();
        if arm_leave {
            state.tracking_leave = true;
        }
        (changed || arm_leave).then_some((previous, arm_leave))
    })
}

pub(super) fn leave_field_hovered_item(hwnd: HWND) -> Option<isize> {
    FIELD_STATES.with(|states| {
        let mut states = states.borrow_mut();
        let state = states.get_mut(&(hwnd as usize))?;
        state.tracking_leave = false;
        state.hovered_item.take()
    })
}

/// Visual configuration for standalone `Ui.badge` pills.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct BadgeConfig {
    pub(crate) outer_bg: COLORREF,
    pub(crate) fill: COLORREF,
    pub(crate) text: COLORREF,
    pub(crate) high_contrast: bool,
    pub(crate) rtl: bool,
    pub(crate) square: bool,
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
    pub(crate) square: bool,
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
