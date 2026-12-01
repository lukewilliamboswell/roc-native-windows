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
    let key = hwnd as usize;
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

#[cfg(test)]
pub(crate) fn reset_class_cache() {
    CLASSES.with(|cache| cache.borrow_mut().clear());
}
