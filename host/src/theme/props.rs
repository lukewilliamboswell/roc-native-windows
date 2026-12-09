//! Window properties (`SetPropW`) storing per-HWND colors, palettes, and cached class atoms.

use super::*;

const BRUSH: PCWSTR = w!("RocWindows.ThemeBrush");
const COLORS: PCWSTR = w!("RocWindows.ThemeColors");
pub(super) const CAPTION: PCWSTR = w!("RocWindows.Caption");
pub(super) const BORDER_CORNERS: PCWSTR = w!("RocWindows.BorderCorners");
const STATUS_CLASS: &str = "msctls_statusbar32";
const BUTTON_CLASS: &str = "Button";
const ALL_PROPS: [PCWSTR; 4] = [BRUSH, COLORS, CAPTION, BORDER_CORNERS];

/// Remove every window property installed by `theme` before HWND destruction.
pub(crate) fn clear_props(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    super::ground::forget_child(hwnd);
    motion::cleanup(hwnd);
    let key = hwnd as usize;
    DROP_TARGETS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    DROP_ACTIVE.with(|set| {
        set.borrow_mut().remove(&key);
    });
    BUTTON_GLYPHS.with(|map| {
        map.borrow_mut().remove(&key);
    });
    MENU_CHEVRONS.with(|set| {
        set.borrow_mut().remove(&key);
    });
    BUTTONS.with(|map| {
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

#[derive(Clone, Copy, PartialEq, Eq)]
struct ButtonConfig {
    button: Option<ButtonPalette>,
    disabled: Option<ButtonFace>,
    rtl: bool,
}

thread_local! {
    static BUTTONS: std::cell::RefCell<std::collections::HashMap<usize, ButtonConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
}

/// The control classes the painters treat differently.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Class {
    Button,
    Edit,
    Status,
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
        (STATUS_CLASS, Class::Status),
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

fn repaint_if(hwnd: HWND, changed: bool) {
    if changed {
        // Every custom painter fills its whole area, so skip the erase.
        // SAFETY: The HWND is live on this thread.
        crate::native::invalidate(hwnd, false);
    }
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

pub(super) fn colors_of_root(hwnd: HWND) -> Option<Colors> {
    // SAFETY: GetAncestor only reads the window hierarchy.
    colors(unsafe { GetAncestor(hwnd, GA_ROOT) })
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
    static DROP_TARGETS: std::cell::RefCell<std::collections::HashMap<usize, DropTargetConfig>> =
        std::cell::RefCell::new(std::collections::HashMap::new());
    static DROP_ACTIVE: std::cell::RefCell<std::collections::HashSet<usize>> =
        std::cell::RefCell::new(std::collections::HashSet::new());
    static BUTTON_GLYPHS: std::cell::RefCell<std::collections::HashMap<usize, (char, usize)>> =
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

thread_local! {
    static MENU_CHEVRONS: std::cell::RefCell<std::collections::HashSet<usize>> =
        std::cell::RefCell::new(std::collections::HashSet::new());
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

#[cfg(test)]
pub(crate) fn reset_class_cache() {
    CLASSES.with(|cache| cache.borrow_mut().clear());
}
