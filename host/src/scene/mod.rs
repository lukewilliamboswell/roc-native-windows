//! Thin Win32 compositor, accessibility, IMM32, ICU word-breaking, and font
//! shell wrapping the pure `host-scene` and `host-a11y` crates.

pub(crate) mod a11y;
pub(crate) mod buffers;
pub(crate) mod choice;
pub(crate) mod compositor;
pub(crate) mod fonts;
pub(crate) mod icu;
pub(crate) mod ime;
pub(crate) mod input;
pub(crate) mod manipulation;
pub(crate) mod popup;
pub(crate) mod split_pane;
pub(crate) mod surface_bridge;
pub(crate) mod system_facts;
pub(crate) mod tokens;
pub(crate) mod uia_ext;

pub(crate) mod collections;
#[cfg(test)]
mod collections_tests;

pub(crate) mod overlay;
#[cfg(test)]
mod overlay_tests;

#[cfg(test)]
mod tests;

use std::cell::RefCell;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::Read;
use std::path::PathBuf;
use std::ptr::null_mut;
use std::rc::{Rc, Weak};
use std::time::Instant;

use accesskit_windows::QueuedEvents;
use host_a11y::{ScrollAmount as HostScrollAmount, VirtualCollectionSnapshot};
use host_scene::{
    A11yAnnouncement, A11yRole, CursorKind, DropAxis, DropPlacement, GestureSource,
    Key as SceneKey, LayoutDir, Modifiers, NodeId, NodeKind, PointerButton, PointerKind, Scene,
    SceneChromeColors, SceneEvent, ScrollAlign, ScrollBehavior, ViewportGesture, ViewportPhase,
};
use windows::Win32::UI::Accessibility::IRawElementProviderSimple;
use windows_sys::Win32::Foundation::{HWND, LPARAM, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::{
    BeginPaint, ClientToScreen, EndPaint, HDC, PAINTSTRUCT, ScreenToClient,
};
use windows_sys::Win32::UI::Controls::WM_MOUSELEAVE;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetCapture, GetKeyState, ReleaseCapture, SetCapture, SetFocus, TME_LEAVE, TRACKMOUSEEVENT,
    TrackMouseEvent, VK_ADD, VK_APPS, VK_BACK, VK_CONTROL, VK_DELETE, VK_DOWN, VK_END, VK_ESCAPE,
    VK_F1, VK_F10, VK_F12, VK_HOME, VK_LEFT, VK_LWIN, VK_MENU, VK_NEXT, VK_OEM_MINUS, VK_OEM_PLUS,
    VK_PRIOR, VK_RETURN, VK_RIGHT, VK_RWIN, VK_SHIFT, VK_SPACE, VK_SUBTRACT, VK_TAB, VK_UP,
};
use windows_sys::Win32::UI::Input::Pointer::{
    GetPointerInfo, GetPointerType, POINTER_FLAG_CANCELED, POINTER_FLAG_PRIMARY, POINTER_INFO,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    DM_POINTERHITTEST, GetClientRect, GetMessageExtraInfo, GetParent, IDC_ARROW, IDC_HAND,
    IDC_IBEAM, IDC_SIZENS, IDC_SIZEWE, KillTimer, LoadCursorW, PT_TOUCH, PT_TOUCHPAD, PostMessageW,
    SPI_GETCLIENTAREAANIMATION, SetCursor, SetTimer, SystemParametersInfoW, WA_INACTIVE,
    WM_ACTIVATE, WM_APP, WM_CANCELMODE, WM_CAPTURECHANGED, WM_CHAR, WM_CONTEXTMENU, WM_DPICHANGED,
    WM_ENTERMENULOOP, WM_ENTERSIZEMOVE, WM_EXITMENULOOP, WM_EXITSIZEMOVE, WM_IME_COMPOSITION,
    WM_IME_ENDCOMPOSITION, WM_IME_STARTCOMPOSITION, WM_KEYDOWN, WM_KEYUP, WM_KILLFOCUS,
    WM_LBUTTONDBLCLK, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MBUTTONDBLCLK, WM_MBUTTONDOWN, WM_MBUTTONUP,
    WM_MOUSEHWHEEL, WM_MOUSEMOVE, WM_MOUSEWHEEL, WM_POINTERCAPTURECHANGED, WM_POINTERDOWN,
    WM_POINTERUP, WM_POINTERUPDATE, WM_RBUTTONDBLCLK, WM_RBUTTONDOWN, WM_RBUTTONUP, WM_SETCURSOR,
    WM_SETFOCUS, WM_SIZE, WM_SYSKEYDOWN, WM_SYSKEYUP, WM_TIMER,
};

use crate::Result;
use crate::win32::{SCENE_A11Y_ACTION, last_error};
use crate::wire::{Key as WireKey, Kind as WireKind, Tree as WireTree};

use self::a11y::{A11yShell, DeferredGetObject};
use self::choice::{
    ChoiceKind, ChoicePalette, ChoiceTarget, ChoiceWidget, OpenComboPopup, is_synth_choice_node,
};
use self::collections::{
    CollectionKind, CollectionTarget, DataGridPalette, DataGridWidget, GridEditorState,
    GridSelectMode, ListItem, ListViewPalette, ListViewWidget, TreeViewPalette, TreeViewWidget,
    is_synth_collection_node,
};
use self::compositor::Compositor;
use self::icu::IcuWordBreaker;
use self::split_pane::{
    SplitOrientation, SplitPanePalette, SplitPaneWidget, SplitTarget, is_synth_split_node,
};
use self::tokens::{Density, SceneTokens};

/// Maximum packaged `.ttf`/`.otf` font file size loaded into `Scene` (16 MiB,
/// matching `host/src/typeface.rs`).
const MAX_FONT_ASSET_BYTES: u64 = 16 * 1024 * 1024;

/// Timer ID driving active `host_scene` property transitions (killed when settled).
pub(crate) const SCENE_ANIM_TIMER: usize = 0x5343_4E45;
/// Animation tick interval (~60 Hz while transitions are active).
const SCENE_ANIM_INTERVAL_MS: u32 = 16;
/// Posted from a `ScenePopup` or `OverlayBridge` surface to its top-level owner
/// window when it has wire events ready to dispatch into Roc.
pub(crate) const SCENE_CHILD_EVENTS: u32 = WM_APP + 14;

/// Returns `true` if `tag` is one of the composable UI primitive elements
/// (`prim-box`, `prim-text`, `prim-shape`, `prim-scroll`, `prim-text-edit`,
/// `prim-canvas`, `prim-layer`, `prim-image`).
pub(crate) fn is_primitive_tag(tag: &str) -> bool {
    NodeKind::from_tag(tag).is_some()
}

/// Wire event translated from `host_scene::SceneEvent` ready for `App::deliver_control_event`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SceneWireEvent {
    pub(crate) node: WireKey,
    pub(crate) event: &'static str,
    pub(crate) payload: String,
}

thread_local! {
    /// UI-thread registry mapping live `SceneHost` HWNDs to weak handles so
    /// `capture.rs`, `WM_GETOBJECT`, and child `RocSceneHost` WndProcs can look
    /// up hosts without holding a borrow on `APP`.
    static SCENE_HOSTS: RefCell<HashMap<usize, Weak<RefCell<SceneHost>>>> =
        RefCell::new(HashMap::new());
}

/// Owned handle keeping a `SceneHost` alive and registered for its HWND.
pub(crate) struct SceneHandle {
    hwnd: HWND,
    inner: Rc<RefCell<SceneHost>>,
}

impl SceneHandle {
    /// Attach a `SceneHost` directly to a top-level or child `hwnd`.
    pub(crate) fn new(hwnd: HWND, allow_dcomp: bool, title: impl Into<String>) -> Self {
        let host = Rc::new(RefCell::new(SceneHost::new(hwnd, allow_dcomp, title)));
        SCENE_HOSTS.with(|map| {
            map.borrow_mut().insert(hwnd as usize, Rc::downgrade(&host));
        });
        Self { hwnd, inner: host }
    }

    pub(crate) fn inner(&self) -> &Rc<RefCell<SceneHost>> {
        &self.inner
    }

    pub(crate) fn borrow_mut(&self) -> std::cell::RefMut<'_, SceneHost> {
        self.inner.borrow_mut()
    }
}

impl Drop for SceneHandle {
    fn drop(&mut self) {
        if let Ok(mut host) = self.inner.try_borrow_mut() {
            host.stop_animation_timer();
            host.close_combo_popup(false);
        }
        SCENE_HOSTS.with(|map| {
            map.borrow_mut().remove(&(self.hwnd as usize));
        });
    }
}

/// Enqueue a wire event onto `owner_hwnd`'s `SceneHost` and notify its
/// top-level owner window via `SCENE_CHILD_EVENTS` (used by `ScenePopup`
/// dropdowns to forward `"select"` events back into Roc).
pub(crate) fn enqueue_external_wire_event(owner_hwnd: HWND, event: SceneWireEvent) {
    if let Some(host) = lookup_host(owner_hwnd)
        && let Ok(mut h) = host.try_borrow_mut()
    {
        h.pending_wire_events.push(event);
    }
    if !owner_hwnd.is_null() {
        // SAFETY: Walk to the top-level window owning `owner_hwnd` and post `SCENE_CHILD_EVENTS`.
        unsafe {
            let mut root = owner_hwnd;
            loop {
                let up = GetParent(root);
                if up.is_null() {
                    break;
                }
                root = up;
            }
            PostMessageW(root, SCENE_CHILD_EVENTS, owner_hwnd as usize, 0);
        }
    }
}

/// Called by a `ScenePopup` dismiss callback to clear the owning `combo-box`'s
/// open popup state and update `a11y-expanded="false"`.
pub(crate) fn on_combo_popup_dismissed(owner_hwnd: HWND, owner_node: NodeId) {
    let (a11y_events, announcements) = lookup_host(owner_hwnd)
        .and_then(|host| {
            let Ok(mut h) = host.try_borrow_mut() else {
                return None;
            };
            if h.open_combo_popup
                .as_ref()
                .is_some_and(|p| p.owner_node == owner_node)
            {
                h.open_combo_popup = None;
            }
            let header_id = {
                let SceneHost { choices, scene, .. } = &mut *h;
                choices.get_mut(&owner_node).map(|widget| {
                    widget.popup_open = false;
                    widget.refresh_combo_header_visual(scene);
                    widget.control_node_id()
                })
            };
            if let Some(header_id) = header_id {
                h.a11y.set_controller_for(header_id, Vec::new());
            }
            let _ = h.present_if_dirty();
            let a11y = h.sync_a11y();
            let anns = h.take_pending_announcements();
            Some((a11y, anns))
        })
        .unwrap_or((None, Vec::new()));
    if let Some(events) = a11y_events {
        events.raise();
    }
    A11yShell::raise_pending_announcements(announcements);
}

/// Look up a live `SceneHost` registered for `hwnd` on the current UI thread.
pub(crate) fn lookup_host(hwnd: HWND) -> Option<Rc<RefCell<SceneHost>>> {
    SCENE_HOSTS.with(|map| map.borrow().get(&(hwnd as usize)).and_then(Weak::upgrade))
}

/// Deterministic offscreen `vello_cpu` capture hook used by `capture.rs`.
///
/// Returns `Some(Ok((w, h, bgra)))` if `hwnd` is backed by a `SceneHost`,
/// bypassing `WM_PRINT` + `LWA_COLORKEY` completely.
pub(crate) fn try_capture_hwnd(hwnd: HWND) -> Option<Result<(u32, u32, Vec<u8>)>> {
    let host = lookup_host(hwnd)?;
    let mut rect = RECT::default();
    // SAFETY: `hwnd` is a live window on this UI thread.
    if unsafe { GetClientRect(hwnd, &mut rect) } == 0 {
        return Some(Err(last_error("measure composited scene window")));
    }
    let width = match u32::try_from(rect.right) {
        Ok(w) if w > 0 => w,
        _ => return Some(Err("invalid capture width".into())),
    };
    let height = match u32::try_from(rect.bottom) {
        Ok(h) if h > 0 => h,
        _ => return Some(Err("invalid capture height".into())),
    };
    let mut host = host.borrow_mut();
    Some(host.capture_bgra(width, height))
}

/// Handle `WM_GETOBJECT` for any `SceneHost` registered on `hwnd`.
///
/// Releases its `RefCell` borrow BEFORE returning `DeferredGetObject` so the
/// caller can invoke `.into_lresult()` outside every lock.
pub(crate) fn handle_wm_getobject(
    hwnd: HWND,
    wparam: WPARAM,
    lparam: LPARAM,
) -> Option<DeferredGetObject> {
    let host = lookup_host(hwnd)?;
    let Ok(mut host) = host.try_borrow_mut() else {
        return None;
    };
    host.handle_wm_getobject(wparam, lparam)
}

/// Projected collection widget stored per owning wire node inside `SceneHost`.
enum CollectionWidget {
    ListView(ListViewWidget),
    TreeView(TreeViewWidget),
    DataGrid(DataGridWidget),
}

impl CollectionWidget {
    fn new(
        owner_wire_key: WireKey,
        kind: CollectionKind,
        owner_node: &crate::wire::Node,
        tokens: &SceneTokens,
    ) -> Self {
        match kind {
            CollectionKind::ListView => Self::ListView(ListViewWidget::new(
                owner_wire_key,
                ListViewPalette::from_wire_with_tokens(owner_node, None, tokens).0,
            )),
            CollectionKind::TreeView => Self::TreeView(TreeViewWidget::new(
                owner_wire_key,
                TreeViewPalette::from_wire_with_tokens(owner_node, None, tokens).0,
            )),
            CollectionKind::DataGrid => Self::DataGrid(DataGridWidget::new(
                owner_wire_key,
                DataGridPalette::from_wire_with_tokens(owner_node, None, tokens).0,
            )),
        }
    }

    const fn kind(&self) -> CollectionKind {
        match self {
            Self::ListView(_) => CollectionKind::ListView,
            Self::TreeView(_) => CollectionKind::TreeView,
            Self::DataGrid(_) => CollectionKind::DataGrid,
        }
    }

    fn set_owner_wire_key(&mut self, key: WireKey) {
        match self {
            Self::ListView(w) => w.owner_wire_key = key,
            Self::TreeView(w) => w.owner_wire_key = key,
            Self::DataGrid(w) => w.owner_wire_key = key,
        }
    }

    const fn focus_node_id(&self) -> NodeId {
        match self {
            Self::ListView(w) => w.scroll_node_id(),
            Self::TreeView(w) => w.scroll_node_id(),
            Self::DataGrid(w) => w.focus_node_id(),
        }
    }

    const fn scroll_node_id(&self) -> NodeId {
        match self {
            Self::ListView(w) => w.scroll_node_id(),
            Self::TreeView(w) => w.scroll_node_id(),
            Self::DataGrid(w) => w.scroll_node_id(),
        }
    }

    fn a11y_container_node_id(&self) -> NodeId {
        match self {
            Self::ListView(w) => w.a11y_container_node_id(),
            Self::TreeView(w) => w.a11y_container_node_id(),
            Self::DataGrid(w) => w.a11y_container_node_id(),
        }
    }

    fn virtual_snapshot(&self) -> std::sync::Arc<VirtualCollectionSnapshot> {
        match self {
            Self::ListView(w) => w.virtual_snapshot(),
            Self::TreeView(w) => w.virtual_snapshot(),
            Self::DataGrid(w) => w.virtual_snapshot(),
        }
    }

    fn realize_row(
        &mut self,
        row_index: usize,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        match self {
            Self::ListView(w) => w.realize_row(row_index, scene, targets),
            Self::TreeView(w) => w.realize_row(row_index, scene, targets),
            Self::DataGrid(w) => w.realize_row(row_index, scene, targets),
        }
    }

    fn set_viewport(
        &mut self,
        scroll_y: f32,
        viewport_h: f32,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        match self {
            Self::ListView(w) => w.set_viewport(scroll_y, viewport_h, scene, targets),
            Self::TreeView(w) => w.set_viewport(scroll_y, viewport_h, scene, targets),
            Self::DataGrid(w) => w.set_viewport(scroll_y, viewport_h, scene, targets),
        }
    }

    fn sync_from_wire(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
        tokens: &SceneTokens,
    ) -> Result<()> {
        match self {
            Self::ListView(w) => w.sync_from_wire_with_tokens(tree, scene, targets, tokens),
            Self::TreeView(w) => w.sync_from_wire_with_tokens(tree, scene, targets, tokens),
            Self::DataGrid(w) => w.sync_from_wire_with_tokens(tree, scene, targets, tokens),
        }
    }

    fn apply_host_tokens(
        &mut self,
        tokens: &SceneTokens,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        match self {
            Self::ListView(w) => w.apply_host_tokens(tokens, scene, targets),
            Self::TreeView(w) => w.apply_host_tokens(tokens, scene, targets),
            Self::DataGrid(w) => w.apply_host_tokens(tokens, scene, targets),
        }
    }

    fn remove_from_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) {
        match self {
            Self::ListView(w) => w.remove_from_scene(scene, targets),
            Self::TreeView(w) => w.remove_from_scene(scene, targets),
            Self::DataGrid(w) => w.remove_from_scene(scene, targets),
        }
    }

    fn sync_laid_out_viewport(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, CollectionTarget>,
    ) -> bool {
        match self {
            Self::ListView(w) => w.sync_laid_out_viewport(scene, targets),
            Self::TreeView(w) => w.sync_laid_out_viewport(scene, targets),
            Self::DataGrid(w) => w.sync_laid_out_viewport(scene, targets),
        }
    }

    fn needs_extended_fonts(&self) -> bool {
        match self {
            Self::ListView(lv) => {
                if fonts::needs_extended_fonts(&lv.a11y_name)
                    || lv
                        .columns
                        .iter()
                        .any(|c| fonts::needs_extended_fonts(&c.heading))
                {
                    return true;
                }
                for item in &lv.items[lv.viewport_window().visible_range()] {
                    match item {
                        ListItem::Group { label, .. } => {
                            if fonts::needs_extended_fonts(label) {
                                return true;
                            }
                        }
                        ListItem::Row(row) => {
                            if row
                                .cells
                                .iter()
                                .any(|c| fonts::needs_extended_fonts(&c.text))
                            {
                                return true;
                            }
                        }
                    }
                }
                false
            }
            Self::TreeView(tv) => {
                fonts::needs_extended_fonts(&tv.a11y_name)
                    || tv.visible_rows[tv.viewport_window().visible_range()]
                        .iter()
                        .any(|r| fonts::needs_extended_fonts(&r.label))
            }
            Self::DataGrid(dg) => {
                if fonts::needs_extended_fonts(&dg.a11y_name)
                    || dg
                        .columns
                        .iter()
                        .any(|c| fonts::needs_extended_fonts(&c.heading))
                {
                    return true;
                }
                if let GridEditorState::Open { draft, .. } = &dg.editor
                    && fonts::needs_extended_fonts(draft)
                {
                    return true;
                }
                dg.rows[dg.viewport_window().visible_range()]
                    .iter()
                    .any(|row| {
                        row.cells.iter().any(|c| {
                            fonts::needs_extended_fonts(&c.value)
                                || fonts::needs_extended_fonts(&c.feedback)
                        })
                    })
            }
        }
    }
}

/// Decoded `ServiceCommand` kind `122` (`scene_scroll`) payload queued on
/// `Window` and executed post-layout in `flush_with_focus`.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum SceneScrollCommand {
    ToIndex {
        target: String,
        index: u64,
        align: ScrollAlign,
        behavior: ScrollBehavior,
    },
    ToOffset {
        target: String,
        x: Option<f64>,
        y: Option<f64>,
        behavior: ScrollBehavior,
    },
    ByDelta {
        target: String,
        dx: f64,
        dy: f64,
        behavior: ScrollBehavior,
    },
}

impl SceneScrollCommand {
    pub(crate) fn target(&self) -> &str {
        match self {
            Self::ToIndex { target, .. }
            | Self::ToOffset { target, .. }
            | Self::ByDelta { target, .. } => target,
        }
    }
}

fn chrome_colors_from_tokens(tokens: &SceneTokens) -> SceneChromeColors {
    let pick = |name: &str, fallback| {
        tokens
            .resolve_rgba(name)
            .map_or(fallback, |c| SceneChromeColors::rgba8(c.r, c.g, c.b, c.a))
    };
    let d = SceneChromeColors::default();
    SceneChromeColors {
        scroll_thumb: pick("scroll.thumb", d.scroll_thumb),
        scroll_thumb_hover: pick("scroll.thumb.hover", d.scroll_thumb_hover),
        scroll_thumb_pressed: pick("scroll.thumb.pressed", d.scroll_thumb_pressed),
        scroll_track: pick("scroll.track", d.scroll_track),
        sticky_shadow: pick("grid.sticky.shadow", d.sticky_shadow),
        sticky_hairline: tokens.contrast_palette.is_some(),
        dnd_indicator: pick("dnd.indicator", d.dnd_indicator),
        dnd_target_fill: pick("dnd.target.fill", d.dnd_target_fill),
        dnd_ghost_border: pick("dnd.ghost.border", d.dnd_ghost_border),
        dnd_ghost_bg: pick("card.elevated", d.dnd_ghost_bg),
        dnd_ghost_text: pick("text.primary", d.dnd_ghost_text),
    }
}

/// Retained Win32 host pairing `host_scene::Scene`, `host_a11y::A11yTree`,
/// `Compositor`, `A11yShell`, and `IcuWordBreaker` for a single `HWND`.
pub(crate) struct SceneHost {
    hwnd: HWND,
    scene: Scene,
    compositor: Compositor,
    a11y: A11yShell,
    title: String,
    dpi: u32,
    allow_dcomp: bool,
    opaque_backdrop: Option<[u8; 3]>,
    tracking_mouse: bool,
    /// Fractional wheel / touchpad scroll carried between messages.
    wheel: input::WheelAccumulator,
    /// Two-finger touch pinch, and the canvas it drives.
    touch: input::TouchTracker,
    touch_canvas: Option<NodeId>,
    /// Precision touchpad gestures, created once the scene has a canvas.
    manipulation: Option<manipulation::Manipulation>,
    manipulation_tried: bool,
    anim_timer_active: bool,
    start_instant: Instant,
    extended_fonts_loaded: bool,
    assets_dir: Option<PathBuf>,
    loaded_font_assets: HashSet<String>,
    synced_nodes: HashMap<NodeId, NodeKind>,
    synced_attrs: HashMap<NodeId, BTreeMap<String, String>>,
    /// Compact host-owned Fluent 2 semantic token table derived once per appearance change.
    tokens: SceneTokens,
    /// Nodes currently carrying `@token`, `text-style`, `text-tone`, or `density`
    /// attributes for O(tokenized-nodes) live appearance/density re-resolution
    /// with zero Roc turns.
    tokenized_nodes: HashSet<NodeId>,
    /// Effective resolved `Density` per synced scene node (inherited down the
    /// scene tree from window `tokens.density` and subtree `density="..."` overrides).
    node_density: HashMap<NodeId, Density>,
    choices: HashMap<NodeId, ChoiceWidget>,
    choice_targets: HashMap<NodeId, ChoiceTarget>,
    collections: HashMap<NodeId, CollectionWidget>,
    collection_targets: HashMap<NodeId, CollectionTarget>,
    /// Tracks the currently registered UIA container `NodeId` per collection
    /// owner so `A11yShell::set_virtual_collection` stays exact across label changes and removals.
    collection_a11y_containers: HashMap<NodeId, NodeId>,
    /// `(container_node, row_index)` realizations waiting to signal
    /// `A11yShell::notify_realize_complete` once layout + `a11y.sync` complete.
    pending_realize_completions: Vec<(NodeId, usize)>,
    split_panes: HashMap<NodeId, SplitPaneWidget>,
    split_targets: HashMap<NodeId, SplitTarget>,
    /// Maps synced scene nodes inside a `spec-kind="context-menu"` subtree to
    /// their enclosing cursor-placed menu overlay `WireKey`.
    context_menu_targets: HashMap<NodeId, WireKey>,
    /// Maps `scroll-target="<name>"` strings on live `prim-scroll` nodes to
    /// their `NodeId` for O(1) `ServiceCommand(122)` dispatch.
    scroll_targets: HashMap<String, NodeId>,
    /// Tracks a `DataGridWidget` whose inline editor was just opened by a
    /// printable `WM_KEYDOWN` so the paired `WM_CHAR` updates the single-char
    /// draft (capturing Shift/layout casing) instead of duplicating it.
    grid_opened_by_keydown_char: Option<NodeId>,
    open_combo_popup: Option<OpenComboPopup>,
    pending_wire_events: Vec<SceneWireEvent>,
    pending_hwnd_focus: bool,
    non_activating: bool,
    /// Cached `(avail_w_bits, avail_h_bits, dpi, (w, h))` from `measure_preferred_dip`.
    measure_cache: Option<(u32, u32, u32, (f32, f32))>,
}

impl SceneHost {
    /// Construct a new `SceneHost` for `hwnd`, installing `IcuWordBreaker` and
    /// loading cached Windows system UI fonts.
    pub(crate) fn new(hwnd: HWND, allow_dcomp: bool, title: impl Into<String>) -> Self {
        let mut scene = Scene::new();
        scene.set_word_breaker(Box::new(IcuWordBreaker::new()));
        fonts::register_core_ui_fonts(&mut scene);

        // SAFETY: Querying DPI of a live or null HWND is safe on the UI thread.
        let dpi = if hwnd.is_null() {
            96
        } else {
            unsafe { GetDpiForWindow(hwnd) }.max(96)
        };

        let tokens = SceneTokens::default_light();
        scene.set_chrome_colors(chrome_colors_from_tokens(&tokens));

        Self {
            hwnd,
            scene,
            compositor: Compositor::new(allow_dcomp),
            a11y: A11yShell::new(hwnd),
            title: title.into(),
            dpi,
            allow_dcomp,
            opaque_backdrop: None,
            tracking_mouse: false,
            wheel: input::WheelAccumulator::default(),
            touch: input::TouchTracker::default(),
            touch_canvas: None,
            manipulation: None,
            manipulation_tried: false,
            anim_timer_active: false,
            start_instant: Instant::now(),
            extended_fonts_loaded: false,
            assets_dir: std::env::current_exe()
                .ok()
                .map(|exe| exe.with_file_name("assets")),
            loaded_font_assets: HashSet::new(),
            synced_nodes: HashMap::new(),
            synced_attrs: HashMap::new(),
            tokens,
            tokenized_nodes: HashSet::new(),
            node_density: HashMap::new(),
            choices: HashMap::new(),
            choice_targets: HashMap::new(),
            collections: HashMap::new(),
            collection_targets: HashMap::new(),
            collection_a11y_containers: HashMap::new(),
            pending_realize_completions: Vec::new(),
            split_panes: HashMap::new(),
            split_targets: HashMap::new(),
            context_menu_targets: HashMap::new(),
            scroll_targets: HashMap::new(),
            grid_opened_by_keydown_char: None,
            open_combo_popup: None,
            pending_wire_events: Vec::new(),
            pending_hwnd_focus: false,
            non_activating: false,
            measure_cache: None,
        }
    }

    /// Borrow the underlying `host_scene::Scene`.
    pub(crate) fn scene(&self) -> &Scene {
        &self.scene
    }

    /// Mutably borrow the underlying `host_scene::Scene`.
    pub(crate) fn scene_mut(&mut self) -> &mut Scene {
        &mut self.scene
    }

    /// Borrow the active Fluent 2 semantic token table owned by this `SceneHost`.
    #[allow(dead_code)]
    pub(crate) fn tokens(&self) -> &SceneTokens {
        &self.tokens
    }

    /// Update this `SceneHost`'s Fluent 2 semantic token table from a live
    /// `SystemFacts` snapshot and re-resolve all live tokenized nodes and
    /// host-themed widgets in O(nodes-with-tokens) with **zero Roc turns**.
    #[allow(dead_code)]
    pub(crate) fn set_system_facts(&mut self, facts: &system_facts::SystemFacts) {
        self.set_tokens(SceneTokens::from_system_facts(facts));
    }

    /// Update this `SceneHost`'s appearance (dark mode, accent RGB, UI font
    /// family, High Contrast palette) and re-resolve all live tokenized nodes
    /// and host-themed widgets with **zero Roc turns**.
    #[allow(dead_code)]
    pub(crate) fn set_appearance(
        &mut self,
        dark: bool,
        accent: [u8; 3],
        font_family: Option<&str>,
        high_contrast: Option<system_facts::ContrastPalette>,
    ) {
        let next = SceneTokens::derive(
            dark,
            system_facts::Rgba::rgb(accent[0], accent[1], accent[2]),
            self.tokens.reduced_motion,
            font_family,
            high_contrast,
        );
        self.set_tokens(next);
    }

    /// Replace the active `SceneTokens` table and re-resolve every tracked
    /// `@token` (color & density metric), `text-style`, `text-tone`, and
    /// host-themed projected widget in place without touching Roc.
    pub(crate) fn set_tokens(&mut self, tokens: SceneTokens) {
        if self.tokens == tokens {
            return;
        }
        let density_changed = self.tokens.density != tokens.density;
        self.tokens = tokens;
        self.measure_cache = None;
        self.scene.set_reduced_motion(self.tokens.reduced_motion);
        self.scene
            .set_forced_colors(self.tokens.contrast_palette.map(|p| p.forced_colors()));
        self.scene
            .set_chrome_colors(chrome_colors_from_tokens(&self.tokens));

        if density_changed && let Some(root) = self.scene.root() {
            self.recompute_subtree_density(root, self.tokens.density, false);
        }

        let tokenized: Vec<NodeId> = self.tokenized_nodes.iter().copied().collect();
        for id in tokenized {
            let Some(attrs) = self.synced_attrs.get(&id) else {
                continue;
            };
            let eff_density = self
                .node_density
                .get(&id)
                .copied()
                .unwrap_or(self.tokens.density);
            for (k, v) in attrs {
                if is_token_color_attr(k, v) || is_token_metric_attr(k, v) {
                    let resolved = resolve_attr_value(&self.tokens, eff_density, k, v);
                    self.scene.set_attr(id, k, &resolved);
                }
            }
            apply_text_shortcuts(&mut self.scene, &self.tokens, eff_density, id, attrs);
        }

        let open_popup_owner = self.open_combo_popup.as_ref().map(|p| p.owner_node);
        let mut refresh_popup_owner = None;
        {
            let SceneHost {
                choices,
                choice_targets,
                collections,
                collection_targets,
                split_panes,
                scene,
                tokens,
                ..
            } = self;
            for (&owner, widget) in choices.iter_mut() {
                if widget.apply_host_tokens(tokens, scene, choice_targets)
                    && open_popup_owner == Some(owner)
                {
                    refresh_popup_owner = Some(owner);
                }
            }
            for widget in collections.values_mut() {
                let _ = widget.apply_host_tokens(tokens, scene, collection_targets);
            }
            for widget in split_panes.values_mut() {
                let _ = widget.apply_host_tokens(tokens, scene);
            }
        }
        if let Some(owner) = refresh_popup_owner {
            let scale = self.scale();
            let hwnd = self.hwnd;
            if let (Some(popup), Some(widget)) =
                (self.open_combo_popup.as_mut(), self.choices.get(&owner))
            {
                popup.refresh(hwnd, &self.scene, scale, widget);
            }
        }
    }

    /// Update the accessible window title.
    pub(crate) fn set_title(&mut self, title: impl Into<String>) {
        self.title = title.into();
    }

    /// Update the opaque BGR fallback backdrop color used when compositing
    /// solid-backdrop windows/modal dialogs and deterministic PNG/GIF captures
    /// over transparent Mica/Acrylic backgrounds.
    pub(crate) fn set_backdrop_colorref(&mut self, colorref: u32) {
        let [r, g, b, _] = colorref.to_le_bytes();
        let bgr = Some([b, g, r]);
        self.opaque_backdrop = bgr;
        self.compositor.set_opaque_backdrop(bgr);
    }

    /// Update DPI (e.g. on `WM_DPICHANGED`).
    pub(crate) fn set_dpi(&mut self, dpi: u32) {
        let next = dpi.max(96);
        if self.dpi != next {
            self.dpi = next;
            self.measure_cache = None;
        }
    }

    /// Suppress Win32 `SetFocus(hwnd)` on pointer-down and UIA focus actions
    /// for non-activating overlay surfaces (such as Tooltips and
    /// `WS_EX_NOACTIVATE` popups).
    pub(crate) fn set_non_activating(&mut self, non_activating: bool) {
        self.non_activating = non_activating;
    }

    /// Returns `true` when Win32 `SetFocus(hwnd)` is suppressed for this host.
    #[cfg(test)]
    pub(crate) fn is_non_activating(&self) -> bool {
        self.non_activating
    }

    /// Current DPI scale factor (`dpi / 96.0`).
    pub(crate) fn scale(&self) -> f32 {
        (self.dpi as f32 / 96.0).max(0.25)
    }

    /// Current monotonic clock in milliseconds since host creation.
    pub(crate) fn now_ms(&self) -> u64 {
        self.start_instant.elapsed().as_millis() as u64
    }

    /// True if any `prim-text-edit` inside this scene has an active IME session.
    pub(crate) fn is_ime_composing(&self) -> bool {
        self.scene.is_ime_composing()
    }

    /// Ensure extended CJK/emoji fonts are loaded if `text` needs them.
    pub(crate) fn ensure_fonts_for_text(&mut self, text: &str) {
        if !self.extended_fonts_loaded && fonts::needs_extended_fonts(text) {
            fonts::register_extended_fallback_fonts(&mut self.scene);
            self.extended_fonts_loaded = true;
        }
    }

    /// Override the root directory used to resolve packaged `font-asset` files
    /// (defaults to `<exe_dir>/assets`).
    #[allow(dead_code)]
    pub(crate) fn set_assets_dir(&mut self, dir: PathBuf) {
        self.assets_dir = Some(dir);
    }

    /// Load and register a packaged `.ttf`/`.otf` font file from `<exe_dir>/assets/`
    /// (resolved through `asset_catalog` and opened strictly under `assets_dir`
    /// without path traversal) at most once per `SceneHost`.
    pub(crate) fn ensure_font_asset(&mut self, asset: &str) -> bool {
        let trimmed = asset.trim();
        if trimmed.is_empty() {
            return false;
        }
        if self.loaded_font_assets.contains(trimmed) {
            return true;
        }
        let Some(assets_dir) = self.assets_dir.as_deref() else {
            return false;
        };
        let Ok(resolved) = crate::asset_catalog::resolve(trimmed) else {
            return false;
        };
        let Ok(file) = crate::rooted::read_asset(assets_dir, resolved) else {
            return false;
        };
        let mut bytes = Vec::new();
        if file
            .take(MAX_FONT_ASSET_BYTES + 1)
            .read_to_end(&mut bytes)
            .is_err()
        {
            return false;
        }
        if bytes.is_empty() || bytes.len() as u64 > MAX_FONT_ASSET_BYTES {
            return false;
        }
        self.scene.register_font_data(bytes);
        self.loaded_font_assets.insert(trimmed.to_owned());
        true
    }

    /// Attach a premultiplied RGBA8 bitmap to a `prim-image` node and present if dirty.
    #[allow(dead_code)]
    pub(crate) fn set_image_premul_rgba(
        &mut self,
        id: NodeId,
        width: u32,
        height: u32,
        pixels: Vec<u8>,
    ) -> bool {
        let ok = self.scene.set_image_premul_rgba(id, width, height, pixels);
        if ok {
            let _ = self.present_if_dirty();
        }
        ok
    }

    /// Clear any retained bitmap attached to a `prim-image` node and present if dirty.
    #[allow(dead_code)]
    pub(crate) fn clear_image(&mut self, id: NodeId) {
        self.scene.clear_image(id);
        let _ = self.present_if_dirty();
    }

    /// Return the natural pixel dimensions `(width, height)` of a `prim-image` node's bitmap.
    #[allow(dead_code)]
    pub(crate) fn image_natural_size(&self, id: NodeId) -> Option<(u32, u32)> {
        self.scene.image_natural_size(id)
    }

    /// Attach a premultiplied RGBA8 bitmap to a `LayerKind::Images` layer by `image_id`.
    #[allow(dead_code)]
    pub(crate) fn set_layer_image_premul_rgba(
        &mut self,
        layer: NodeId,
        image_id: u32,
        width: u32,
        height: u32,
        pixels: Vec<u8>,
    ) -> bool {
        let ok = self
            .scene
            .set_layer_image_premul_rgba(layer, image_id, width, height, pixels);
        if ok {
            let _ = self.present_if_dirty();
        }
        ok
    }

    /// Render a single retained canvas (or other node) into an isolated
    /// off-screen premultiplied RGBA8 buffer at `scale`× without mutating the
    /// live retained frame or `LayerCaches`.
    pub(crate) fn render_node_rgba(
        &mut self,
        key: WireKey,
        scale: f32,
        bg_rgba: u32,
        include_screen_layers: bool,
    ) -> std::result::Result<host_scene::RenderedFrame, host_scene::ExportError> {
        let id = NodeId(key as u64);
        let bg = (bg_rgba != 0).then(|| host_scene::canvas::unpack_color(bg_rgba));
        self.scene
            .render_node_rgba(id, scale, bg, include_screen_layers)
    }

    /// Visible mark count on layer `layer_key` inside canvas `key` (for
    /// `(expect-mark-count ...)`).
    pub(crate) fn canvas_layer_visible_mark_count(
        &mut self,
        key: WireKey,
        layer_key: &str,
    ) -> Option<usize> {
        self.scene
            .canvas_layer_visible_mark_count(NodeId(key as u64), layer_key)
    }

    /// Accessible label of mark `mark_id` on layer `layer_key` inside canvas
    /// `key` (for `(expect-a11y-label ...)`).
    pub(crate) fn canvas_mark_a11y_label(
        &mut self,
        key: WireKey,
        layer_key: &str,
        mark_id: u32,
    ) -> Option<String> {
        self.scene
            .canvas_mark_a11y_label(NodeId(key as u64), layer_key, mark_id)
    }

    /// Return the current primary pane size in DIPs for an uncontrolled `split-pane`.
    #[allow(dead_code)]
    pub(crate) fn split_pane_primary_size(&self, owner: NodeId) -> Option<f32> {
        self.split_panes
            .get(&owner)
            .map(SplitPaneWidget::primary_size)
    }

    /// Directly set the primary pane size in DIPs for an uncontrolled `split-pane`
    /// (clamped to current bounds) and present if dirty.
    #[allow(dead_code)]
    pub(crate) fn set_split_pane_primary_size(&mut self, owner: NodeId, dip: f32) -> Option<f32> {
        let clamped = {
            let SceneHost {
                split_panes, scene, ..
            } = self;
            split_panes.get_mut(&owner)?.set_primary_size(dip, scene)
        };
        let _ = self.present_if_dirty();
        Some(clamped)
    }

    /// Reconcile a wire `Tree` subtree rooted at `root_key` into `self.scene`.
    ///
    /// Returns any queued UIA events that MUST be raised outside every `RefCell` borrow.
    pub(crate) fn sync_wire_tree(
        &mut self,
        tree: &WireTree,
        root_key: WireKey,
    ) -> Result<Option<QueuedEvents>> {
        self.measure_cache = None;
        let now_ms = self.now_ms();
        self.scene.set_now_ms(now_ms);
        // Canvas inertia and animated viewport jumps follow the OS setting.
        self.scene
            .set_reduced_motion(self.tokens.reduced_motion || !client_area_animation());
        // Canvas layers take the system colours under High Contrast.
        self.scene.set_forced_colors(
            self.tokens
                .contrast_palette
                .or_else(system_facts::ContrastPalette::read_live)
                .map(|p| p.forced_colors()),
        );

        let mut live_ids = HashSet::new();
        self.context_menu_targets.clear();
        let inherited_ctx_menu =
            overlay::bridge::context_menu_open_event(tree, root_key).map(|ev| ev.node);
        let root_density = self.tokens.density;
        self.sync_wire_node(
            tree,
            root_key,
            root_key,
            inherited_ctx_menu,
            root_density,
            &mut live_ids,
        )?;

        // Remove stale nodes that disappeared from the wire subtree.
        let stale: Vec<NodeId> = self
            .synced_nodes
            .keys()
            .copied()
            .filter(|id| {
                !live_ids.contains(id)
                    && !is_synth_choice_node(*id)
                    && !is_synth_collection_node(*id)
                    && !is_synth_split_node(*id)
            })
            .collect();
        for id in stale {
            if let Some(mut widget) = self.choices.remove(&id) {
                if self
                    .open_combo_popup
                    .as_ref()
                    .is_some_and(|p| p.owner_node == id)
                {
                    self.close_combo_popup(false);
                }
                widget.remove_from_scene(&mut self.scene, &mut self.choice_targets);
            }
            if let Some(mut widget) = self.collections.remove(&id) {
                widget.remove_from_scene(&mut self.scene, &mut self.collection_targets);
                self.clear_collection_virtual_snapshot(id);
            }
            if let Some(mut widget) = self.split_panes.remove(&id) {
                widget.remove_from_scene(&mut self.scene, &mut self.split_targets);
            }
            self.scene.remove_node(id);
            self.synced_nodes.remove(&id);
            self.synced_attrs.remove(&id);
            self.tokenized_nodes.remove(&id);
            self.node_density.remove(&id);
            self.scroll_targets.retain(|_, v| *v != id);
        }

        let root_id = NodeId(root_key as u64);
        if live_ids.contains(&root_id) {
            self.scene.set_root(Some(root_id));
        } else {
            self.scene.set_root(None);
        }
        // Canvases waiting for Roc to commit a gesture count this sync.
        self.scene.sync_completed();
        // Precision touchpad gestures need DirectManipulation once there
        // is a canvas to drive.
        if !self.manipulation_tried
            && self
                .synced_nodes
                .values()
                .any(|kind| *kind == NodeKind::Canvas)
        {
            self.manipulation_tried = true;
            self.manipulation = manipulation::Manipulation::new(self.hwnd);
        }

        self.collect_scene_events();
        self.sync_animation_timer();
        self.layout_to_client();
        Ok(self.a11y.sync(&mut self.scene, &self.title))
    }

    /// Recompute `node_density` across the subtree rooted at `node_id` given
    /// `inherited_density`. When `re_resolve` is `true`, any node whose effective
    /// density changed has its density metric attributes and `text-style`
    /// presets re-resolved immediately.
    pub(super) fn recompute_subtree_density(
        &mut self,
        node_id: NodeId,
        inherited_density: Density,
        re_resolve: bool,
    ) {
        let own_override = self
            .synced_attrs
            .get(&node_id)
            .and_then(|a| a.get("density"))
            .and_then(|v| parse_density_attr(Some(v.as_str())));
        let own_density = own_override.unwrap_or(inherited_density);
        let prev = self.node_density.insert(node_id, own_density);
        if re_resolve
            && prev != Some(own_density)
            && let Some(attrs) = self.synced_attrs.get(&node_id)
        {
            for (k, v) in attrs {
                if is_token_metric_attr(k, v) {
                    let resolved = resolve_attr_value(&self.tokens, own_density, k, v);
                    self.scene.set_attr(node_id, k, &resolved);
                }
            }
            apply_text_shortcuts(&mut self.scene, &self.tokens, own_density, node_id, attrs);
        }
        let children: Vec<NodeId> = self
            .scene
            .node(node_id)
            .map(|n| n.children.clone())
            .unwrap_or_default();
        for child in children {
            self.recompute_subtree_density(child, own_density, re_resolve);
        }
    }

    /// Move keyboard focus to the first focusable descendant of the next (or
    /// previous when `reverse` is true) mounted `a11y-landmark="true"` region,
    /// wrapping around. Returns `false` if no focusable landmark exists.
    pub(crate) fn cycle_landmark(&mut self, reverse: bool) -> bool {
        let Some(root) = self.scene.root() else {
            return false;
        };
        let mut landmarks: Vec<(NodeId, NodeId)> = Vec::new();
        collect_focusable_landmarks(&self.scene, root, &mut landmarks);
        if landmarks.is_empty() {
            return false;
        }
        let current_idx = self.scene.focused().and_then(|focused| {
            let mut cur = Some(focused);
            let mut depth = 0usize;
            while let Some(id) = cur {
                if let Some(idx) = landmarks.iter().position(|(lm, _)| *lm == id) {
                    return Some(idx);
                }
                depth += 1;
                if depth > self.scene.node_count() {
                    break;
                }
                cur = self.scene.node(id).and_then(|n| n.parent);
            }
            None
        });
        let len = landmarks.len();
        let next_idx = match current_idx {
            Some(idx) if reverse => (idx + len - 1) % len,
            Some(idx) => (idx + 1) % len,
            None if reverse => len - 1,
            None => 0,
        };
        let (_, target) = landmarks[next_idx];
        self.scene.set_focus(Some(target))
    }

    fn sync_wire_node(
        &mut self,
        tree: &WireTree,
        key: WireKey,
        root_key: WireKey,
        inherited_ctx_menu: Option<WireKey>,
        inherited_density: Density,
        live_ids: &mut HashSet<NodeId>,
    ) -> Result<Option<NodeId>> {
        if !tree.contains(key) {
            return Ok(None);
        }
        // Descendant `overlay-kind` subtrees are lifted into their own
        // `RocSceneOverlay` popup HWNDs by `OverlayBridge`; only sync an
        // overlay node when it is this `SceneHost`'s own root.
        if key != root_key && overlay::bridge::is_overlay_node(tree, key) {
            return Ok(None);
        }
        let node = tree.node(key);
        let WireKind::Element(tag) = &node.kind else {
            return Ok(None);
        };
        let Some(kind) = NodeKind::from_tag(tag) else {
            return Ok(None);
        };
        let active_ctx_menu = if node.attr("spec-kind") == Some("context-menu") {
            overlay::bridge::context_menu_open_event(tree, key)
                .map(|ev| ev.node)
                .or(inherited_ctx_menu)
        } else {
            inherited_ctx_menu
        };
        let id = NodeId(key as u64);
        live_ids.insert(id);
        let own_density = parse_density_attr(node.attr("density")).unwrap_or(inherited_density);
        let prev_density = self.node_density.insert(id, own_density);
        let density_changed = prev_density.is_some() && prev_density != Some(own_density);
        if let Some(menu_key) = active_ctx_menu {
            self.context_menu_targets.insert(id, menu_key);
        }

        let needs_create = self.synced_nodes.get(&id) != Some(&kind);
        if needs_create {
            if let Some(mut prev_choice) = self.choices.remove(&id) {
                if self
                    .open_combo_popup
                    .as_ref()
                    .is_some_and(|p| p.owner_node == id)
                {
                    self.close_combo_popup(false);
                }
                prev_choice.remove_from_scene(&mut self.scene, &mut self.choice_targets);
            }
            if let Some(mut prev_coll) = self.collections.remove(&id) {
                prev_coll.remove_from_scene(&mut self.scene, &mut self.collection_targets);
                self.clear_collection_virtual_snapshot(id);
            }
            if let Some(mut prev_split) = self.split_panes.remove(&id) {
                prev_split.remove_from_scene(&mut self.scene, &mut self.split_targets);
            }
            self.scene.create_node(id, kind);
            self.synced_nodes.insert(id, kind);
            self.synced_attrs.insert(id, BTreeMap::new());
        }

        // Scene-backed `combo-box` and `list-box` project `"ui-choice"` children directly.
        if kind == NodeKind::Box
            && let Some(choice_kind) = ChoiceKind::from_spec_kind(node.attr("spec-kind"))
        {
            if let Some(mut old_coll) = self.collections.remove(&id) {
                old_coll.remove_from_scene(&mut self.scene, &mut self.collection_targets);
                self.clear_collection_virtual_snapshot(id);
            }
            if let Some(mut old_split) = self.split_panes.remove(&id) {
                old_split.remove_from_scene(&mut self.scene, &mut self.split_targets);
            }
            let mut widget = match self.choices.remove(&id) {
                Some(mut existing) if existing.kind == choice_kind => {
                    existing.owner_wire_key = key;
                    existing
                }
                Some(mut mismatched) => {
                    if self
                        .open_combo_popup
                        .as_ref()
                        .is_some_and(|p| p.owner_node == id)
                    {
                        self.close_combo_popup(false);
                    }
                    mismatched.remove_from_scene(&mut self.scene, &mut self.choice_targets);
                    ChoiceWidget::new(
                        key,
                        choice_kind,
                        ChoicePalette::from_wire_with_tokens(node, None, choice_kind, &self.tokens)
                            .0,
                    )
                }
                None => ChoiceWidget::new(
                    key,
                    choice_kind,
                    ChoicePalette::from_wire_with_tokens(node, None, choice_kind, &self.tokens).0,
                ),
            };

            let sync_res = widget.sync_from_wire_with_tokens(
                tree,
                &mut self.scene,
                &mut self.choice_targets,
                &self.tokens,
            );
            if sync_res.is_ok() {
                self.ensure_fonts_for_text(&widget.visible_label);
                self.ensure_fonts_for_text(widget.selected_label());
                if widget.kind == ChoiceKind::ListBox {
                    for opt in &widget.options {
                        self.ensure_fonts_for_text(&opt.label);
                    }
                }
                if self
                    .open_combo_popup
                    .as_ref()
                    .is_some_and(|p| p.owner_node == id)
                {
                    if widget.disabled || widget.options.is_empty() {
                        self.close_combo_popup(false);
                        widget.popup_open = false;
                        widget.refresh_combo_header_visual(&mut self.scene);
                    } else {
                        let scale = self.scale();
                        let hwnd = self.hwnd;
                        if let Some(popup) = self.open_combo_popup.as_mut() {
                            popup.refresh(hwnd, &self.scene, scale, &widget);
                        }
                    }
                }
            }
            self.choices.insert(id, widget);
            sync_res?;
            return Ok(Some(id));
        }

        // Scene-backed `list-view`, `tree-view`, and `data-grid` project their
        // virtualized viewport directly into `self.scene`.
        if kind == NodeKind::Box
            && let Some(coll_kind) = CollectionKind::from_spec_kind(node.attr("spec-kind"))
        {
            if let Some(mut old_choice) = self.choices.remove(&id) {
                if self
                    .open_combo_popup
                    .as_ref()
                    .is_some_and(|p| p.owner_node == id)
                {
                    self.close_combo_popup(false);
                }
                old_choice.remove_from_scene(&mut self.scene, &mut self.choice_targets);
            }
            if let Some(mut old_split) = self.split_panes.remove(&id) {
                old_split.remove_from_scene(&mut self.scene, &mut self.split_targets);
            }
            let mut widget = match self.collections.remove(&id) {
                Some(mut existing) if existing.kind() == coll_kind => {
                    existing.set_owner_wire_key(key);
                    existing
                }
                Some(mut mismatched) => {
                    mismatched.remove_from_scene(&mut self.scene, &mut self.collection_targets);
                    CollectionWidget::new(key, coll_kind, node, &self.tokens)
                }
                None => CollectionWidget::new(key, coll_kind, node, &self.tokens),
            };

            let sync_res = widget.sync_from_wire(
                tree,
                &mut self.scene,
                &mut self.collection_targets,
                &self.tokens,
            );
            if sync_res.is_ok() {
                self.ensure_fonts_for_collection(&widget);
            }
            self.collections.insert(id, widget);
            self.sync_collection_virtual_snapshot(id);
            sync_res?;
            return Ok(Some(id));
        }

        // Scene-backed uncontrolled `split-pane` (`FluentLayout.hosted_uncontrolled_split_pane`
        // / `Ui.split_pane`): sync the two real wire child panes recursively first, then
        // project the synthetic splitter bar and grip pill between them.
        if kind == NodeKind::Box
            && node.attr("spec-kind") == Some("split-pane")
            && !node.listens("size")
            && let Some(pane_keys) = collect_split_pane_wire_children(tree, key)
        {
            if let Some(mut old_choice) = self.choices.remove(&id) {
                if self
                    .open_combo_popup
                    .as_ref()
                    .is_some_and(|p| p.owner_node == id)
                {
                    self.close_combo_popup(false);
                }
                old_choice.remove_from_scene(&mut self.scene, &mut self.choice_targets);
            }
            if let Some(mut old_coll) = self.collections.remove(&id) {
                old_coll.remove_from_scene(&mut self.scene, &mut self.collection_targets);
                self.clear_collection_virtual_snapshot(id);
            }

            // Preserve explicit outer container sizing/positioning attrs if specified on wire.
            for &attr_key in &[
                "layout-w",
                "layout-fill-w",
                "layout-align-self",
                "layout-max-w",
                "layout-max-h",
                "layout-margin",
                "layout-pos",
                "layout-inset",
            ] {
                let val = node
                    .attr(attr_key)
                    .unwrap_or_else(|| default_attr_value(attr_key));
                self.scene.set_attr(id, attr_key, val);
            }

            let primary = if let Some(&p_key) = pane_keys.first() {
                self.sync_wire_node(
                    tree,
                    p_key,
                    root_key,
                    active_ctx_menu,
                    own_density,
                    live_ids,
                )?
            } else {
                None
            };
            let secondary = if let Some(&s_key) = pane_keys.get(1) {
                self.sync_wire_node(
                    tree,
                    s_key,
                    root_key,
                    active_ctx_menu,
                    own_density,
                    live_ids,
                )?
            } else {
                None
            };

            let mut widget = match self.split_panes.remove(&id) {
                Some(mut existing) => {
                    existing.owner_wire_key = key;
                    existing
                }
                None => SplitPaneWidget::new(
                    key,
                    SplitPanePalette::from_wire_with_tokens(node, None, &self.tokens).0,
                ),
            };
            widget.sync_from_wire_with_tokens(
                tree,
                primary,
                secondary,
                &mut self.scene,
                &mut self.split_targets,
                &self.tokens,
            );
            self.ensure_fonts_for_text(&widget.a11y_name);
            self.split_panes.insert(id, widget);
            return Ok(Some(id));
        }

        // If this node used to be a projected choice, collection, or split-pane widget and
        // changed spec-kind, clean up its synthetic nodes.
        if let Some(mut old_widget) = self.choices.remove(&id) {
            if self
                .open_combo_popup
                .as_ref()
                .is_some_and(|p| p.owner_node == id)
            {
                self.close_combo_popup(false);
            }
            old_widget.remove_from_scene(&mut self.scene, &mut self.choice_targets);
        }
        if let Some(mut old_coll) = self.collections.remove(&id) {
            old_coll.remove_from_scene(&mut self.scene, &mut self.collection_targets);
            self.clear_collection_virtual_snapshot(id);
        }
        if let Some(mut old_split) = self.split_panes.remove(&id) {
            old_split.remove_from_scene(&mut self.scene, &mut self.split_targets);
        }

        self.scene.set_observes_size(id, node.listens("size"));

        // Apply attribute additions/updates and reset any removed attributes,
        // overlaying live `panel-theme` / `scroll-view-theme` carriers when present.
        let prev_attrs = self.synced_attrs.remove(&id).unwrap_or_default();
        let mut effective_attrs: BTreeMap<String, String> = node.attrs.clone();
        if kind == NodeKind::Box
            && node.attr("spec-kind") == Some("panel")
            && let Some(theme_node) = find_theme_carrier_child(tree, key, "panel-theme")
        {
            for &paint_key in &["fill", "border-color", "border-width", "radius"] {
                if let Some(val) = theme_node.attr(paint_key) {
                    effective_attrs.insert(paint_key.to_owned(), val.to_owned());
                } else {
                    effective_attrs.remove(paint_key);
                }
            }
        } else if kind == NodeKind::Scroll
            && node.attr("spec-kind") == Some("scroll-view")
            && let Some(theme_node) = find_theme_carrier_child(tree, key, "scroll-view-theme")
        {
            for (k, v) in &theme_node.attrs {
                if k.starts_with("sv-") {
                    effective_attrs.insert(k.clone(), v.clone());
                }
            }
        } else if kind == NodeKind::Canvas {
            if !has_non_empty(&effective_attrs, "canvas-focus-ring") {
                effective_attrs.insert(
                    "canvas-focus-ring".to_owned(),
                    "@stroke.focus.outer;@stroke.focus.inner".to_owned(),
                );
            }
            if !has_non_empty(&effective_attrs, "canvas-brush-style") {
                effective_attrs.insert(
                    "canvas-brush-style".to_owned(),
                    "@viz.brush.fill;@viz.brush.stroke".to_owned(),
                );
            }
            if !has_non_empty(&effective_attrs, "canvas-scale-bar-style") {
                effective_attrs.insert(
                    "canvas-scale-bar-style".to_owned(),
                    "@map.scalebar.bg;@map.scalebar.ink;@stroke.card.default".to_owned(),
                );
            }
        }

        let mut next_attrs = BTreeMap::new();
        let mut shortcuts_dirty = false;
        let mut has_semantic = false;
        for (k, v) in &effective_attrs {
            if is_semantic_attr(k, v) {
                has_semantic = true;
            }
            if k == "font-asset" && !v.is_empty() && prev_attrs.get(k) != Some(v) {
                self.ensure_font_asset(v);
            }
            if matches!(
                k.as_str(),
                "value"
                    | "edit-value"
                    | "placeholder"
                    | "edit-placeholder"
                    | "a11y-name"
                    | "a11y-value-text"
            ) {
                self.ensure_fonts_for_text(v);
            }
            if k == "text-style" || k == "text-tone" {
                if prev_attrs.get(k) != Some(v) || (k == "text-style" && density_changed) {
                    shortcuts_dirty = true;
                }
                next_attrs.insert(k.clone(), v.clone());
                continue;
            }
            let controlled_drift = kind == NodeKind::TextEdit
                && matches!(k.as_str(), "value" | "edit-value")
                && !self
                    .pending_wire_events
                    .iter()
                    .any(|ev| ev.node == key && ev.event == "input")
                && self
                    .scene
                    .node(id)
                    .and_then(|n| n.text_edit.as_ref())
                    .is_some_and(|e| e.committed_text() != *v);
            let metric_re_resolve = density_changed && is_token_metric_attr(k, v);
            if prev_attrs.get(k) != Some(v) || controlled_drift || metric_re_resolve {
                let resolved = resolve_attr_value(&self.tokens, own_density, k, v);
                self.scene.set_attr(id, k, &resolved);
                if matches!(
                    k.as_str(),
                    "font-family" | "font-size" | "font-weight" | "text-line-height" | "color"
                ) && v.is_empty()
                {
                    shortcuts_dirty = true;
                }
            }
            next_attrs.insert(k.clone(), v.clone());
        }
        for old_k in prev_attrs.keys() {
            if !next_attrs.contains_key(old_k) {
                if old_k == "text-style" {
                    for &field in &[
                        "font-family",
                        "font-size",
                        "font-weight",
                        "text-line-height",
                    ] {
                        if !has_non_empty(&next_attrs, field) {
                            self.scene.set_attr(id, field, default_attr_value(field));
                        }
                    }
                    continue;
                }
                if old_k == "text-tone" {
                    if !has_non_empty(&next_attrs, "color") {
                        self.scene
                            .set_attr(id, "color", default_attr_value("color"));
                    }
                    continue;
                }
                self.scene.set_attr(id, old_k, default_attr_value(old_k));
                if matches!(
                    old_k.as_str(),
                    "font-family" | "font-size" | "font-weight" | "text-line-height" | "color"
                ) {
                    shortcuts_dirty = true;
                }
            }
        }
        if shortcuts_dirty {
            apply_text_shortcuts(&mut self.scene, &self.tokens, own_density, id, &next_attrs);
        }
        if has_semantic {
            self.tokenized_nodes.insert(id);
        } else {
            self.tokenized_nodes.remove(&id);
        }
        self.synced_attrs.insert(id, next_attrs);
        self.update_scroll_target_index(id);

        if kind == NodeKind::Text {
            let text = tree.caption(key);
            self.ensure_fonts_for_text(&text);
            self.scene.set_text(id, &text);
        } else if kind != NodeKind::TextEdit {
            let mut child_ids = Vec::new();
            for &child_key in &node.children {
                if tree.contains(child_key)
                    && matches!(
                        tree.node(child_key).attr("spec-kind"),
                        Some("panel-theme" | "scroll-view-theme")
                    )
                {
                    continue;
                }
                if let Some(child_id) = self.sync_wire_node(
                    tree,
                    child_key,
                    root_key,
                    active_ctx_menu,
                    own_density,
                    live_ids,
                )? {
                    child_ids.push(child_id);
                }
            }
            self.scene.set_children(id, &child_ids);
        }

        Ok(Some(id))
    }

    /// Return a scene node's laid-out bounds `(x0, y0, x1, y1)` in DIPs, if mounted.
    pub(crate) fn node_abs_rect_dip(&self, node: NodeId) -> Option<(f64, f64, f64, f64)> {
        let rect = self.scene.node(node)?.abs_rect;
        Some((rect.x0, rect.y0, rect.x1, rect.y1))
    }

    /// Resolve a scene node's screen-space `RECT` from its current layout bounds.
    pub(crate) fn node_screen_rect(&self, node: NodeId) -> Option<RECT> {
        if self.hwnd.is_null() {
            return None;
        }
        let rect = self.scene.node(node)?.abs_rect;
        if rect.x1 <= rect.x0 || rect.y1 <= rect.y0 {
            return None;
        }
        let scale = self.scale();
        let mut tl = POINT {
            x: (rect.x0 as f32 * scale).round() as i32,
            y: (rect.y0 as f32 * scale).round() as i32,
        };
        let mut br = POINT {
            x: (rect.x1 as f32 * scale).round() as i32,
            y: (rect.y1 as f32 * scale).round() as i32,
        };
        // SAFETY: `self.hwnd` is live on this UI thread and both `POINT`s are local.
        unsafe {
            ClientToScreen(self.hwnd, &mut tl);
            ClientToScreen(self.hwnd, &mut br);
        }
        Some(RECT {
            left: tl.x,
            top: tl.y,
            right: br.x,
            bottom: br.y,
        })
    }

    /// Populate this `SceneHost` with a Fluent 2 styled tooltip surface
    /// (`docs/design/fluent/tooltip.md`) for controls carrying a plain `tooltip`
    /// attribute, returning its preferred `(width, height)` in DIPs.
    pub(crate) fn sync_plain_tooltip(
        &mut self,
        text: &str,
        dark: bool,
    ) -> ((f32, f32), Option<QueuedEvents>) {
        let box_id = NodeId(1);
        let text_id = NodeId(2);
        if self.scene.node(box_id).is_none() {
            self.scene.create_node(box_id, NodeKind::Box);
        }
        if self.scene.node(text_id).is_none() {
            self.scene.create_node(text_id, NodeKind::Text);
        }
        let tooltip_tokens = if self.tokens.high_contrast || self.tokens.dark == dark {
            self.tokens.clone()
        } else {
            SceneTokens::derive(
                dark,
                self.tokens.accent_input,
                self.tokens.reduced_motion,
                Some(&self.tokens.ui_font),
                None,
            )
        };
        let fill = tooltip_tokens
            .resolve_color("@tooltip.fill")
            .unwrap_or_else(|| "#F9F9F9FF".to_owned());
        let border = tooltip_tokens
            .resolve_color("@tooltip.border")
            .unwrap_or_else(|| "#0000000F".to_owned());
        let fg = tooltip_tokens
            .resolve_color("@tooltip.text")
            .unwrap_or_else(|| "#000000E4".to_owned());
        let caption_family = tooltip_tokens
            .resolve_text_style("caption")
            .map_or("Segoe UI Variable Small", |p| p.font_family);
        self.scene.set_attr(box_id, "layout-dir", "column");
        self.scene.set_attr(box_id, "layout-pad", "6,9,8,9");
        self.scene.set_attr(box_id, "layout-max-w", "320");
        self.scene.set_attr(box_id, "fill", &fill);
        self.scene.set_attr(box_id, "border-color", &border);
        self.scene.set_attr(box_id, "border-width", "1");
        self.scene.set_attr(box_id, "radius", "4");
        self.scene.set_attr(box_id, "a11y-role", "tooltip");
        self.scene.set_attr(box_id, "a11y-name", text);

        self.scene.set_attr(text_id, "font-family", caption_family);
        self.scene.set_attr(text_id, "font-size", "12");
        self.scene.set_attr(text_id, "font-weight", "400");
        self.scene.set_attr(text_id, "color", &fg);
        self.scene.set_attr(text_id, "text-wrap", "wrap");
        self.ensure_fonts_for_text(text);
        self.scene.set_text(text_id, text);
        self.scene.set_children(box_id, &[text_id]);
        self.scene.set_root(Some(box_id));
        self.set_title(text);
        let size = self.measure_preferred_dip(320.0, 200.0);
        let a11y = self.a11y.sync(&mut self.scene, &self.title);
        (size, a11y)
    }

    fn context_menu_target_for_node(&self, node: NodeId) -> Option<WireKey> {
        let resolved = if let Some(target) = self.resolve_choice_target(node) {
            match target {
                ChoiceTarget::ComboHeader { owner }
                | ChoiceTarget::ListScroll { owner }
                | ChoiceTarget::ListRow { owner, .. } => owner,
            }
        } else if let Some(target) = self.resolve_collection_target(node) {
            match target {
                CollectionTarget::ListScroll { owner }
                | CollectionTarget::ListHeader { owner, .. }
                | CollectionTarget::ListRow { owner, .. }
                | CollectionTarget::TreeScroll { owner }
                | CollectionTarget::TreeRow { owner, .. }
                | CollectionTarget::TreeChevron { owner, .. }
                | CollectionTarget::GridScroll { owner }
                | CollectionTarget::GridHeader { owner, .. }
                | CollectionTarget::GridCell { owner, .. }
                | CollectionTarget::GridRowChevron { owner, .. }
                | CollectionTarget::GridEditor { owner } => owner,
            }
        } else if let Some(target) = self.resolve_split_target(node) {
            match target {
                SplitTarget::Bar { owner } => owner,
            }
        } else {
            node
        };
        let mut cur = Some(resolved);
        while let Some(id) = cur {
            if let Some(&menu_key) = self.context_menu_targets.get(&id) {
                return Some(menu_key);
            }
            cur = self.scene.node(id).and_then(|n| n.parent);
        }
        None
    }

    /// Close any open `combo-box` dropdown popup owned by this `SceneHost`.
    pub(crate) fn close_combo_popup(&mut self, restore_owner_focus: bool) {
        if let Some(mut popup) = self.open_combo_popup.take() {
            let owner_node = popup.owner_node;
            let header_id = self
                .choices
                .get(&owner_node)
                .map(ChoiceWidget::control_node_id);
            if let Some(header_id) = header_id {
                self.a11y.set_controller_for(header_id, Vec::new());
            }
            popup.close(restore_owner_focus);
            if let Some(widget) = self.choices.get_mut(&owner_node) {
                widget.popup_open = false;
                widget.refresh_combo_header_visual(&mut self.scene);
            }
            if restore_owner_focus && let Some(header_id) = header_id {
                let _ = self.scene.set_focus(Some(header_id));
            }
        }
    }

    fn open_combo_popup(&mut self, owner: NodeId) {
        if self
            .open_combo_popup
            .as_ref()
            .is_some_and(|p| p.owner_node == owner)
        {
            return;
        }
        self.close_combo_popup(false);
        let scale = self.scale();
        let allow_dcomp = self.allow_dcomp;
        let Some(widget) = self.choices.get(&owner) else {
            return;
        };
        if widget.kind != ChoiceKind::ComboBox || widget.disabled || widget.options.is_empty() {
            return;
        }
        let header_id = widget.control_node_id();
        if let Ok(popup) = OpenComboPopup::open(self.hwnd, &self.scene, scale, widget, allow_dcomp)
        {
            self.open_combo_popup = Some(popup);
            if let Some(widget) = self.choices.get_mut(&owner) {
                widget.popup_open = true;
                widget.refresh_combo_header_visual(&mut self.scene);
            }
            if let Some(popup_hwnd) = overlay::active_popup_hwnd_for_owner(self.hwnd) {
                self.a11y.set_controller_for(header_id, vec![popup_hwnd]);
            }
        }
    }

    fn toggle_combo_popup(&mut self, owner: NodeId) {
        if self
            .open_combo_popup
            .as_ref()
            .is_some_and(|p| p.owner_node == owner)
        {
            self.close_combo_popup(true);
            return;
        }
        self.open_combo_popup(owner);
    }

    fn sync_collection_virtual_snapshot(&mut self, owner: NodeId) {
        let next = self
            .collections
            .get(&owner)
            .map(|w| (w.a11y_container_node_id(), w.virtual_snapshot()));
        if let Some(prev_container) = self.collection_a11y_containers.get(&owner).copied()
            && next.as_ref().is_none_or(|(c, _)| *c != prev_container)
        {
            self.a11y.set_virtual_collection(prev_container, None);
            self.collection_a11y_containers.remove(&owner);
        }
        if let Some((container_id, snapshot)) = next {
            self.collection_a11y_containers.insert(owner, container_id);
            self.a11y
                .set_virtual_collection(container_id, Some(snapshot));
        }
    }

    fn clear_collection_virtual_snapshot(&mut self, owner: NodeId) {
        if let Some(container_id) = self.collection_a11y_containers.remove(&owner) {
            self.a11y.set_virtual_collection(container_id, None);
        }
    }

    fn resolve_choice_target(&self, mut id: NodeId) -> Option<ChoiceTarget> {
        if !is_synth_choice_node(id) {
            return None;
        }
        let mut depth = 0usize;
        while depth < 16 {
            if let Some(&target) = self.choice_targets.get(&id) {
                return Some(target);
            }
            let parent = self.scene.node(id)?.parent?;
            if !is_synth_choice_node(parent) {
                return None;
            }
            id = parent;
            depth += 1;
        }
        None
    }

    fn resolve_collection_target(&self, mut id: NodeId) -> Option<CollectionTarget> {
        if !is_synth_collection_node(id) {
            return None;
        }
        let mut depth = 0usize;
        while depth < 16 {
            if let Some(&target) = self.collection_targets.get(&id) {
                return Some(target);
            }
            let parent = self.scene.node(id)?.parent?;
            if !is_synth_collection_node(parent) {
                return None;
            }
            id = parent;
            depth += 1;
        }
        None
    }

    fn resolve_split_target(&self, mut id: NodeId) -> Option<SplitTarget> {
        if !is_synth_split_node(id) {
            return None;
        }
        let mut depth = 0usize;
        while depth < 16 {
            if let Some(&target) = self.split_targets.get(&id) {
                return Some(target);
            }
            let parent = self.scene.node(id)?.parent?;
            if !is_synth_split_node(parent) {
                return None;
            }
            id = parent;
            depth += 1;
        }
        None
    }

    fn ensure_fonts_for_collection(&mut self, widget: &CollectionWidget) {
        if !self.extended_fonts_loaded && widget.needs_extended_fonts() {
            fonts::register_extended_fallback_fonts(&mut self.scene);
            self.extended_fonts_loaded = true;
        }
    }

    fn ensure_fonts_for_collection_owner(&mut self, owner: NodeId) {
        if self.extended_fonts_loaded {
            return;
        }
        if self
            .collections
            .get(&owner)
            .is_some_and(CollectionWidget::needs_extended_fonts)
        {
            fonts::register_extended_fallback_fonts(&mut self.scene);
            self.extended_fonts_loaded = true;
        }
    }

    /// Return the owning `NodeId` if keyboard focus sits on a `DataGridWidget`
    /// whose inline editor is currently closed.
    fn focused_closed_data_grid_owner(&self) -> Option<NodeId> {
        let focused = self.scene.focused()?;
        let owner = match self.resolve_collection_target(focused)? {
            CollectionTarget::GridScroll { owner }
            | CollectionTarget::GridCell { owner, .. }
            | CollectionTarget::GridHeader { owner, .. } => owner,
            _ => return None,
        };
        match self.collections.get(&owner) {
            Some(CollectionWidget::DataGrid(dg)) if !dg.disabled && !dg.is_editing() => Some(owner),
            _ => None,
        }
    }

    /// Handle `Tab` / `Shift+Tab` inside a focused `DataGridWidget` before
    /// `Scene::key_down` moves window focus away. Returns `true` if consumed.
    fn try_handle_grid_tab(&mut self, mods: Modifiers) -> bool {
        if mods.ctrl || mods.alt || mods.meta {
            return false;
        }
        let Some(focused) = self.scene.focused() else {
            return false;
        };
        let Some(owner) = (match self.resolve_collection_target(focused) {
            Some(
                CollectionTarget::GridEditor { owner }
                | CollectionTarget::GridScroll { owner }
                | CollectionTarget::GridCell { owner, .. }
                | CollectionTarget::GridHeader { owner, .. },
            ) => Some(owner),
            _ => None,
        }) else {
            return false;
        };
        let SceneHost {
            collections,
            scene,
            collection_targets,
            pending_wire_events,
            ..
        } = self;
        let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
            return false;
        };
        if !dg.can_handle_tab(mods.shift) {
            return false;
        }
        let events = dg.handle_key_down(&SceneKey::Tab, mods, scene, collection_targets);
        pending_wire_events.extend(events);
        self.sync_collection_virtual_snapshot(owner);
        true
    }

    /// Run `self.scene.layout(...)` and propagate measured container extents to
    /// all active `SplitPaneWidget`s and `CollectionWidget`s, re-running layout
    /// cleanly when clamping or scrollbar track reservation changes geometry.
    pub(crate) fn layout_scene_with_splits(&mut self, logical_w: f32, logical_h: f32, scale: f32) {
        self.scene.layout(logical_w, logical_h, scale);
        for _ in 0..3 {
            let splits_changed = self.sync_split_pane_extents();
            let collections_changed = self.sync_collection_viewports();
            if !splits_changed && !collections_changed {
                break;
            }
            self.scene.layout(logical_w, logical_h, scale);
        }
        self.drain_scene_work_counters();
    }

    fn drain_scene_work_counters(&mut self) {
        let shifts = self.scene.take_virtual_window_shifts();
        if shifts > 0 {
            crate::work::add(crate::work::Op::VirtualWindowShift, shifts);
        }
        let sticky = self.scene.take_sticky_resolves();
        if sticky > 0 {
            crate::work::add(crate::work::Op::StickyResolve, sticky);
        }
        let dnd = self.scene.take_dnd_hit_tests();
        if dnd > 0 {
            crate::work::add(crate::work::Op::DndHitTest, dnd);
        }
    }

    pub(super) fn update_scroll_target_index(&mut self, id: NodeId) {
        self.scroll_targets.retain(|_, v| *v != id);
        if let Some(node) = self.scene.node(id)
            && node.kind == NodeKind::Scroll
            && let Some(target) = node.scroll_props.scroll_target.as_ref()
        {
            self.scroll_targets.insert(target.clone(), id);
        }
    }

    pub(crate) fn has_scroll_target(&self, target: &str) -> bool {
        self.scroll_targets.contains_key(target)
    }

    pub(crate) fn execute_scroll_command(&mut self, cmd: &SceneScrollCommand) -> bool {
        let Some(&node_id) = self.scroll_targets.get(cmd.target()) else {
            return false;
        };
        if !self.scene.is_live_in_tree(node_id) {
            return false;
        }
        self.scene
            .set_now_ms(self.start_instant.elapsed().as_millis() as u64);
        match cmd {
            SceneScrollCommand::ToIndex {
                index,
                align,
                behavior,
                ..
            } => {
                self.scene
                    .scroll_to_index(node_id, *index, *align, *behavior);
            }
            SceneScrollCommand::ToOffset { x, y, behavior, .. } => {
                self.scene.scroll_to_offset(node_id, *x, *y, *behavior);
            }
            SceneScrollCommand::ByDelta {
                dx, dy, behavior, ..
            } => {
                self.scene.scroll_by_delta(node_id, *dx, *dy, *behavior);
            }
        }
        self.drain_scene_work_counters();
        self.collect_scene_events();
        self.sync_animation_timer();
        let _ = self.present_with_inset_if_dirty();
        if !self.pending_wire_events.is_empty() {
            notify_root(self.hwnd);
        }
        true
    }

    fn sync_collection_viewports(&mut self) -> bool {
        if self.collections.is_empty() {
            return false;
        }
        let mut needs_relayout = false;
        let SceneHost {
            collections,
            collection_targets,
            scene,
            ..
        } = self;
        for widget in collections.values_mut() {
            if widget.sync_laid_out_viewport(scene, collection_targets) {
                needs_relayout = true;
            }
        }
        needs_relayout
    }

    fn sync_split_pane_extents(&mut self) -> bool {
        if self.split_panes.is_empty() {
            return false;
        }
        let mut needs_relayout = false;
        let SceneHost {
            split_panes, scene, ..
        } = self;
        for (&owner, widget) in split_panes.iter_mut() {
            let Some(rect) = scene.node(owner).map(|n| n.abs_rect) else {
                continue;
            };
            let extent = match widget.orientation {
                SplitOrientation::Horizontal => rect.width() as f32,
                SplitOrientation::Vertical => rect.height() as f32,
            };
            if extent.is_finite() && extent > 0.0 {
                let extent_changed = widget
                    .container_extent_dip
                    .is_none_or(|prev| (prev - extent).abs() > f32::EPSILON);
                if extent_changed {
                    let prev_primary = widget.primary_size();
                    widget.update_container_extent(extent, scene);
                    if (widget.primary_size() - prev_primary).abs() > f32::EPSILON {
                        needs_relayout = true;
                    }
                }
            }
        }
        needs_relayout
    }

    /// Measure intrinsic size of the scene root in logical DIPs (for embedded
    /// `Control::Scene` inside legacy Win32 layout containers).
    pub(crate) fn measure_preferred_dip(&mut self, avail_w: f32, avail_h: f32) -> (f32, f32) {
        let cache_key = (avail_w.to_bits(), avail_h.to_bits(), self.dpi);
        if let Some((w_bits, h_bits, dpi, size)) = self.measure_cache
            && (w_bits, h_bits, dpi) == cache_key
            && !self.scene.damage().is_dirty()
            && self.split_panes.is_empty()
        {
            return size;
        }
        let scale = self.scale();
        self.layout_scene_with_splits(avail_w.max(1.0), avail_h.max(1.0), scale);
        let size =
            self.scene
                .root()
                .and_then(|id| self.scene.node(id))
                .map_or((120.0, 32.0), |n| {
                    (
                        (n.abs_rect.width() as f32).max(1.0),
                        (n.abs_rect.height() as f32).max(1.0),
                    )
                });
        self.measure_cache = Some((cache_key.0, cache_key.1, cache_key.2, size));
        size
    }

    /// Lay out the scene to match the HWND's current client rect minus any
    /// reserved bottom status-bar inset.
    pub(crate) fn layout_to_client(&mut self) -> (u32, u32) {
        let (w, h) = self.client_size_px();
        let eff_h = h.saturating_sub(self.compositor.bottom_inset_px());
        if w > 0 && eff_h > 0 {
            let scale = self.scale();
            self.layout_scene_with_splits(w as f32 / scale, eff_h as f32 / scale, scale);
        }
        (w, eff_h)
    }

    /// Render and present the scene to its HWND via DirectComposition (or GDI
    /// fallback), and update the animation timer.
    pub(crate) fn present(&mut self) -> Result<()> {
        let (w, h) = self.client_size_px();
        let eff_h = h.saturating_sub(self.compositor.bottom_inset_px());
        if w == 0 || eff_h == 0 {
            return Ok(());
        }
        let scale = self.scale();
        self.layout_scene_with_splits(w as f32 / scale, eff_h as f32 / scale, scale);
        self.compositor
            .present(self.hwnd, &mut self.scene, w, h, scale)?;
        self.collect_scene_events();
        if !self.pending_wire_events.is_empty() {
            notify_root(self.hwnd);
        }
        self.sync_animation_timer();
        Ok(())
    }

    /// Present only if `scene.damage().is_dirty()`.
    pub(crate) fn present_if_dirty(&mut self) -> Result<()> {
        if self.scene.damage().is_dirty() {
            self.present()?;
        }
        Ok(())
    }

    /// Handle `WM_PAINT` by painting cached or newly rendered pixels to `hdc`
    /// when not backed by DirectComposition (or presenting DirectComposition on
    /// first paint).
    pub(crate) fn handle_wm_paint(&mut self) -> Result<()> {
        let mut ps = PAINTSTRUCT::default();
        // SAFETY: `self.hwnd` is a live window on this UI thread.
        let hdc = unsafe { BeginPaint(self.hwnd, &mut ps) };
        let (w, h) = self.client_size_px();
        let eff_h = h.saturating_sub(self.compositor.bottom_inset_px());
        if w > 0 && eff_h > 0 {
            if self.compositor.is_direct_composition() {
                let _ = self.present_if_dirty();
            } else if !hdc.is_null() {
                let scale = self.scale();
                self.layout_scene_with_splits(w as f32 / scale, eff_h as f32 / scale, scale);
                self.compositor
                    .paint_cached_or_render(hdc, &mut self.scene, w, h, scale);
            }
        }
        // SAFETY: Balances `BeginPaint`.
        unsafe {
            EndPaint(self.hwnd, &ps);
        }
        Ok(())
    }

    /// Paint synchronously into an arbitrary `HDC` (e.g. `WM_PRINTCLIENT`).
    pub(crate) fn paint_to_dc(&mut self, hdc: HDC) {
        let (w, h) = self.client_size_px();
        let eff_h = h.saturating_sub(self.compositor.bottom_inset_px());
        if w > 0 && eff_h > 0 {
            let scale = self.scale();
            self.layout_scene_with_splits(w as f32 / scale, eff_h as f32 / scale, scale);
            self.compositor
                .paint_to_dc(hdc, &mut self.scene, w, h, scale);
        }
    }

    /// Deterministic offscreen `vello_cpu` BGRA8 capture for spec screenshots.
    pub(crate) fn capture_bgra(
        &mut self,
        width_px: u32,
        height_px: u32,
    ) -> Result<(u32, u32, Vec<u8>)> {
        let scale = self.scale();
        let eff_h = height_px
            .saturating_sub(self.compositor.bottom_inset_px())
            .max(1)
            .min(height_px);
        if width_px > 0 && height_px > 0 {
            self.layout_scene_with_splits(width_px as f32 / scale, eff_h as f32 / scale, scale);
        }
        self.compositor.capture_bgra(
            &mut self.scene,
            width_px,
            height_px,
            scale,
            self.opaque_backdrop,
        )
    }

    /// Handle `WM_GETOBJECT` and return a `'static` `DeferredGetObject`.
    pub(crate) fn handle_wm_getobject(
        &mut self,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> Option<DeferredGetObject> {
        self.layout_to_client();
        self.a11y
            .handle_wm_getobject(&mut self.scene, &self.title, wparam, lparam)
    }

    /// Sync the accessibility tree if activated and return `QueuedEvents` to
    /// raise outside borrows.
    pub(crate) fn sync_a11y(&mut self) -> Option<QueuedEvents> {
        self.a11y.sync(&mut self.scene, &self.title)
    }

    /// Sync `self.scene` and force a UIA `AutomationFocusChanged` event on the
    /// currently focused node even if focus did not change (used when restoring
    /// owner focus after dismissing an overlay HWND).
    pub(crate) fn force_reannounce_focus(&mut self) -> Option<QueuedEvents> {
        self.a11y
            .force_reannounce_focus(&mut self.scene, &self.title)
    }

    /// Drain queued imperative UIA announcements (`a11y-announce`) ready to be
    /// raised via `A11yShell::raise_pending_announcements` outside all borrows.
    pub(crate) fn take_pending_announcements(
        &mut self,
    ) -> Vec<(Option<IRawElementProviderSimple>, A11yAnnouncement)> {
        self.a11y.take_pending_announcements()
    }

    /// Associate `anchor_node` with live overlay HWNDs for `UIA_ControllerForPropertyId`.
    pub(crate) fn set_controller_for(&mut self, anchor_node: NodeId, overlay_hwnds: Vec<HWND>) {
        self.a11y.set_controller_for(anchor_node, overlay_hwnds);
    }

    /// Focus the first focus-eligible node in `self.scene`, returning it if found.
    pub(crate) fn focus_first_eligible(&mut self) -> Option<NodeId> {
        let first = self.scene.focusable_order().first().copied()?;
        self.scene.set_focus(Some(first)).then_some(first)
    }

    /// Drain all accumulated wire events ready for `App::deliver_control_event`.
    pub(crate) fn drain_wire_events(&mut self) -> Vec<SceneWireEvent> {
        self.collect_scene_events();
        std::mem::take(&mut self.pending_wire_events)
    }

    /// Returns `true` once when a UIA `Action::Focus` focused a scene node and
    /// the caller should call Win32 `SetFocus(hwnd)` outside every borrow.
    pub(crate) fn take_pending_hwnd_focus(&mut self) -> bool {
        std::mem::take(&mut self.pending_hwnd_focus)
    }

    /// Focus `target` if it is focus-eligible, otherwise focus the first
    /// focus-eligible node in the scene (used by `Engine.ref(...)` `Focus`).
    pub(crate) fn focus_node_or_first(&mut self, target: NodeId) -> Option<QueuedEvents> {
        let effective = self
            .choices
            .get(&target)
            .map(ChoiceWidget::control_node_id)
            .or_else(|| {
                self.collections
                    .get(&target)
                    .map(CollectionWidget::focus_node_id)
            })
            .or_else(|| {
                self.split_panes
                    .get(&target)
                    .map(SplitPaneWidget::bar_node_id)
            })
            .unwrap_or(target);
        if !self.scene.set_focus(Some(effective)) {
            let _ = self.scene.focus_next();
        }
        self.collect_scene_events();
        let _ = self.present_if_dirty();
        self.a11y.sync(&mut self.scene, &self.title)
    }

    /// Update a `prim-text-edit` node's text directly (used by spec runner `fill` and `ApplyValue`).
    pub(crate) fn set_text_edit_value(
        &mut self,
        target: NodeId,
        text: &str,
    ) -> Option<QueuedEvents> {
        self.measure_cache = None;
        self.ensure_fonts_for_text(text);
        self.scene.set_text(target, text);
        let _ = self.present_if_dirty();
        self.a11y.sync(&mut self.scene, &self.title)
    }

    /// Read the committed text of a `prim-text-edit` node in this scene.
    pub(crate) fn text_edit_value(&self, target: NodeId) -> Option<String> {
        self.scene
            .node(target)
            .and_then(|n| n.text_edit.as_ref())
            .map(host_scene::TextEditState::committed_text)
    }

    /// Select all text in a `prim-text-edit` node (used by `Engine.ref` select-all).
    pub(crate) fn select_all_text(&mut self, target: NodeId) -> Option<QueuedEvents> {
        if self.scene.select_all_text(target) {
            let _ = self.present_if_dirty();
            return self.a11y.sync(&mut self.scene, &self.title);
        }
        None
    }

    /// Whether the currently focused node in this scene consumes `VK_RETURN`
    /// directly (multiline text editor, button/link/disclosure, projected
    /// collection/grid widget, or explicit `key-down` listener such as `search-box`).
    pub(crate) fn focused_consumes_enter(&self, tree: &WireTree) -> bool {
        let Some(focused) = self.scene.focused() else {
            return false;
        };
        if self.resolve_collection_target(focused).is_some() {
            return true;
        }
        let Some(node) = self.scene.node(focused) else {
            return false;
        };
        if node.kind == NodeKind::TextEdit && node.text_edit_props.multiline {
            return true;
        }
        if matches!(
            node.a11y.role,
            Some(
                A11yRole::Button
                    | A11yRole::Link
                    | A11yRole::Disclosure
                    | A11yRole::ComboBox
                    | A11yRole::Tab
                    | A11yRole::MenuItem
            )
        ) {
            return true;
        }
        let wire_key = focused.0 as WireKey;
        tree.contains(wire_key) && tree.node(wire_key).listens("key-down")
    }

    /// Whether `node` is in this scene (the spec runner looks for the host
    /// of a located element).
    pub(crate) fn contains_node(&self, node: NodeId) -> bool {
        self.scene.node(node).is_some()
    }

    /// The client DIP point at fractions `(fx, fy)` of `node`'s layout box,
    /// through every transform.
    fn spec_point(&self, node: NodeId, (fx, fy): (f64, f64)) -> Result<(f64, f64)> {
        let n = self
            .scene
            .node(node)
            .filter(|n| n.abs_rect.width() > 0.0 && n.abs_rect.height() > 0.0)
            .ok_or("the located primitive has no layout box")?;
        let mut local = n.abs_rect.origin();
        local.x += n.abs_rect.width() * fx;
        local.y += n.abs_rect.height() * fy;
        let at = n.world_affine() * local;
        Ok((at.x, at.y))
    }

    /// Start a spec gesture: lay out, and freeze the clock for the whole
    /// gesture so every step lands in the same millisecond and no velocity,
    /// and so no inertia, depends on how fast the runner is.
    fn spec_begin(&mut self) {
        self.layout_to_client();
        self.scene.set_now_ms(self.now_ms());
        self.scene.set_input_modifiers(Modifiers::default());
        self.scene.set_pointer_kind(PointerKind::Mouse);
    }

    fn spec_finish(&mut self) {
        self.collect_scene_events();
        let _ = self.present_if_dirty();
    }

    /// Spec `key-press`: press and release `key` with `mods` as keyboard
    /// input would, with focus inside `node`. Focus already inside it
    /// stays; otherwise it moves to `prefer` (the node listening for keys)
    /// when that is focusable, else to the first node inside `node` that
    /// Tab would reach.
    pub(crate) fn spec_key(
        &mut self,
        node: NodeId,
        prefer: Option<NodeId>,
        key: SceneKey,
        mods: Modifiers,
    ) -> Result<()> {
        self.spec_begin();
        let node = self
            .choices
            .get(&node)
            .map(ChoiceWidget::control_node_id)
            .or_else(|| {
                self.collections
                    .get(&node)
                    .map(CollectionWidget::focus_node_id)
            })
            .or_else(|| {
                self.split_panes
                    .get(&node)
                    .map(SplitPaneWidget::bar_node_id)
            })
            .unwrap_or(node);
        let inside = |scene: &Scene, mut at: NodeId| loop {
            if at == node {
                return true;
            }
            match scene.node(at).and_then(|n| n.parent) {
                Some(parent) => at = parent,
                None => return false,
            }
        };
        let order = self.scene.focusable_order();
        let target = self
            .scene
            .focused()
            .filter(|&focused| inside(&self.scene, focused))
            .or_else(|| prefer.filter(|p| order.contains(p)))
            .or_else(|| order.into_iter().find(|&id| inside(&self.scene, id)))
            .ok_or("the located primitive has nothing that takes keyboard focus")?;
        if !self.scene.set_focus(Some(target)) {
            return Err("the located primitive cannot take keyboard focus".into());
        }
        self.scene.set_input_modifiers(mods);
        if matches!(key, SceneKey::Named(ref s) if s == "F6")
            && !mods.ctrl
            && !mods.alt
            && !mods.meta
            && self.cycle_landmark(mods.shift)
        {
            self.scene.set_input_modifiers(Modifiers::default());
            self.spec_finish();
            return Ok(());
        }
        if key == SceneKey::Tab && self.try_handle_grid_tab(mods) {
            self.scene.set_input_modifiers(Modifiers::default());
            self.spec_finish();
            return Ok(());
        }
        self.scene.key_down(key.clone(), mods);
        self.scene.key_up(key, mods);
        self.scene.set_input_modifiers(Modifiers::default());
        self.spec_finish();
        Ok(())
    }

    /// Spec `wheel` / `ctrl-wheel`: scroll `(dx, dy)` DIPs (positive right
    /// and down) at fractions `at` of `node`, as a normalized wheel message.
    pub(crate) fn spec_wheel(
        &mut self,
        node: NodeId,
        at: (f64, f64),
        (dx, dy): (f32, f32),
        ctrl: bool,
    ) -> Result<()> {
        self.spec_begin();
        let (x, y) = self.spec_point(node, at)?;
        let mods = Modifiers {
            ctrl,
            ..Modifiers::default()
        };
        self.scene.set_input_modifiers(mods);
        self.scene.wheel(x as f32, y as f32, dx, dy, mods);
        self.spec_finish();
        Ok(())
    }

    /// Spec `drag`: a primary-button mouse drag from fractions `from` to
    /// `to` of `node` in `steps` equal moves.
    pub(crate) fn spec_drag(
        &mut self,
        node: NodeId,
        from: (f64, f64),
        to: (f64, f64),
        steps: u32,
    ) -> Result<()> {
        self.spec_begin();
        let a = self.spec_point(node, from)?;
        let b = self.spec_point(node, to)?;
        self.scene
            .pointer_down(a.0 as f32, a.1 as f32, PointerButton::Primary);
        let total = steps.max(1);
        for step in 1..=total {
            let t = f64::from(step) / f64::from(total);
            self.scene.pointer_move(
                (a.0 + (b.0 - a.0) * t) as f32,
                (a.1 + (b.1 - a.1) * t) as f32,
                PointerButton::Primary,
            );
            // Multi-step drags render each intermediate frame while the
            // gesture is live, exercising the cached pan/hover path.
            if total > 1 {
                let _ = self.present_if_dirty();
            }
        }
        self.scene
            .pointer_up(b.0 as f32, b.1 as f32, PointerButton::Primary);
        self.spec_finish();
        Ok(())
    }

    /// Spec `scroll-to-index`: scroll a virtual `prim-scroll` (or nearest
    /// scrollable descendant) to logical row `index` immediately.
    pub(crate) fn spec_scroll_to_index(&mut self, node: NodeId, index: u64) -> Result<()> {
        self.spec_begin();
        let scroll_id = self
            .find_virtual_scroll_node(node)
            .ok_or("locator does not name a virtual scroll viewport")?;
        self.scene.scroll_to_index(
            scroll_id,
            index,
            ScrollAlign::Start,
            ScrollBehavior::Instant,
        );
        self.spec_finish();
        Ok(())
    }

    /// Spec `expect-window`: read the current `(start, count, total)` virtual
    /// window of a virtual `prim-scroll` (or nearest scrollable descendant).
    pub(crate) fn spec_virtual_window(&mut self, node: NodeId) -> Result<(u64, u64, u64)> {
        self.spec_begin();
        let scroll_id = self
            .find_virtual_scroll_node(node)
            .ok_or("locator does not name a virtual scroll viewport")?;
        self.scene
            .virtual_window(scroll_id)
            .ok_or_else(|| "scroll viewport is not in virtual mode".into())
    }

    fn find_virtual_scroll_node(&self, start: NodeId) -> Option<NodeId> {
        let mut stack = vec![start];
        let mut visited = 0usize;
        let limit = self.scene.node_count().max(1);
        while let Some(id) = stack.pop() {
            visited += 1;
            if visited > limit {
                break;
            }
            let Some(n) = self.scene.node(id) else {
                continue;
            };
            if n.kind == NodeKind::Scroll && n.scroll_props.is_virtual() {
                return Some(id);
            }
            for &cid in n.children.iter().rev() {
                stack.push(cid);
            }
        }
        None
    }

    /// Spec `drag-drop`: deterministically press on `src`, cross drag-threshold,
    /// hover over `dst` at the requested `DropPlacement` (`before | after | inside`),
    /// and release primary button to emit `drag-start`, `drag-over`, `drop`, `drag-end`.
    pub(crate) fn spec_drag_drop(
        &mut self,
        src: NodeId,
        dst: NodeId,
        placement: DropPlacement,
    ) -> Result<()> {
        self.spec_begin();
        let a = self.spec_point(src, (0.5, 0.5))?;
        let dst_node = self
            .scene
            .node(dst)
            .ok_or("drop destination node is not in the scene")?;
        let horizontal = match dst_node.drop_props.axis {
            DropAxis::Horizontal => true,
            DropAxis::Vertical => false,
            DropAxis::Auto => dst_node
                .parent
                .and_then(|pid| self.scene.node(pid))
                .is_some_and(|p| {
                    p.layout_props.dir == LayoutDir::Row
                        || (p.layout_props.is_grid()
                            && !p.layout_props.grid_tracks.is_empty()
                            && p.layout_props.grid_row_tracks.len() <= 1)
                }),
        };
        let frac = match placement {
            DropPlacement::Before => 0.1,
            DropPlacement::Inside => 0.5,
            DropPlacement::After => 0.9,
        };
        let target_frac = if horizontal { (frac, 0.5) } else { (0.5, frac) };
        let b = self.spec_point(dst, target_frac)?;

        self.scene
            .pointer_down(a.0 as f32, a.1 as f32, PointerButton::Primary);
        let threshold_pt = (a.0 + 10.0, a.1 + 10.0);
        self.scene.pointer_move(
            threshold_pt.0 as f32,
            threshold_pt.1 as f32,
            PointerButton::Primary,
        );
        self.scene.pointer_move(
            ((a.0 + b.0) * 0.5) as f32,
            ((a.1 + b.1) * 0.5) as f32,
            PointerButton::Primary,
        );
        self.scene
            .pointer_move(b.0 as f32, b.1 as f32, PointerButton::Primary);
        self.scene
            .pointer_up(b.0 as f32, b.1 as f32, PointerButton::Primary);
        self.spec_finish();
        Ok(())
    }

    /// Spec `shift-drag`: a `Shift`-modified primary-button drag from `from`
    /// to `to` (permille fractions) exercising host rectangle brushing.
    pub(crate) fn spec_shift_drag(
        &mut self,
        node: NodeId,
        from: (f64, f64),
        to: (f64, f64),
        steps: u32,
    ) -> Result<()> {
        self.spec_begin();
        let a = self.spec_point(node, from)?;
        let b = self.spec_point(node, to)?;
        let shift = Modifiers {
            shift: true,
            ..Modifiers::default()
        };
        self.scene.set_input_modifiers(shift);
        self.scene
            .pointer_down(a.0 as f32, a.1 as f32, PointerButton::Primary);
        let total = steps.max(1);
        for step in 1..=total {
            let t = f64::from(step) / f64::from(total);
            self.scene.pointer_move(
                (a.0 + (b.0 - a.0) * t) as f32,
                (a.1 + (b.1 - a.1) * t) as f32,
                PointerButton::Primary,
            );
            if total > 1 {
                let _ = self.present_if_dirty();
            }
        }
        self.scene
            .pointer_up(b.0 as f32, b.1 as f32, PointerButton::Primary);
        self.scene.set_input_modifiers(Modifiers::default());
        self.spec_finish();
        Ok(())
    }

    /// Spec `alt-lasso`: an `Alt`-modified primary-button freehand polygon
    /// lasso across permille vertex fractions `points` (`len >= 3`).
    pub(crate) fn spec_alt_lasso(&mut self, node: NodeId, points: &[(f64, f64)]) -> Result<()> {
        if points.len() < 3 {
            return Err("alt-lasso requires at least 3 vertices".into());
        }
        self.spec_begin();
        let mut dip_pts = Vec::with_capacity(points.len());
        for &pt in points {
            dip_pts.push(self.spec_point(node, pt)?);
        }
        let alt = Modifiers {
            alt: true,
            ..Modifiers::default()
        };
        self.scene.set_input_modifiers(alt);
        let first = dip_pts[0];
        self.scene
            .pointer_down(first.0 as f32, first.1 as f32, PointerButton::Primary);
        for &(x, y) in &dip_pts[1..] {
            self.scene
                .pointer_move(x as f32, y as f32, PointerButton::Primary);
            let _ = self.present_if_dirty();
        }
        let last = *dip_pts.last().unwrap();
        self.scene
            .pointer_up(last.0 as f32, last.1 as f32, PointerButton::Primary);
        self.scene.set_input_modifiers(Modifiers::default());
        self.spec_finish();
        Ok(())
    }

    /// Spec `click-mark`: resolve mark `mark_id` on `layer_key` via
    /// `CanvasTransform` and dispatch a real primary click at its projected
    /// DIP centre.
    pub(crate) fn spec_click_mark(
        &mut self,
        node: NodeId,
        layer_key: &str,
        mark_id: u32,
    ) -> Result<()> {
        self.spec_begin();
        let pt = self
            .scene
            .canvas_mark_center_dip(node, layer_key, mark_id)
            .ok_or_else(|| format!("mark {mark_id} on layer {layer_key:?} not found"))?;
        let (x, y) = (pt.x as f32, pt.y as f32);
        self.scene.set_input_modifiers(Modifiers::default());
        self.scene.pointer_move(x, y, PointerButton::None);
        self.scene.pointer_down(x, y, PointerButton::Primary);
        self.scene.pointer_up(x, y, PointerButton::Primary);
        self.spec_finish();
        Ok(())
    }

    /// Spec `pinch`: two touch contacts either side of fractions `at` of
    /// `node`, spread (or closed) by `factor` in one frame, then lifted,
    /// through the same tracker as `WM_POINTER*` touch input.
    pub(crate) fn spec_pinch(&mut self, node: NodeId, at: (f64, f64), factor: f64) -> Result<()> {
        if !(factor.is_finite() && factor > 0.0) {
            return Err("pinch scale must be positive".into());
        }
        self.spec_begin();
        let (width, height) = self
            .scene
            .node(node)
            .map_or((0.0, 0.0), |n| (n.abs_rect.width(), n.abs_rect.height()));
        // Contacts up to 16 DIPs either side, the second toward the box's
        // middle so it lands inside it.
        let half = (width.min(height) / 4.0).clamp(1.0, 16.0);
        let toward = if at.0 <= 0.5 { 1.0 } else { -1.0 };
        let offset = toward * half / width.max(1.0);
        let contact = |this: &Self, spread: f64| {
            Ok::<_, String>([
                this.spec_point(node, (at.0 - offset * spread, at.1))?,
                this.spec_point(node, (at.0 + offset * spread, at.1))?,
            ])
        };
        let [first, second] = contact(self, 1.0)?;
        let [first_to, second_to] = contact(self, factor)?;
        let ids = [u32::MAX - 1, u32::MAX];
        self.touch_cancel();
        self.touch_down(ids[0], first);
        self.touch_down(ids[1], second);
        if self.touch_canvas.is_none() {
            self.touch_cancel();
            self.spec_finish();
            return Err("pinch needs an interactive canvas at the position".into());
        }
        self.touch_moved(&[(ids[0], first_to), (ids[1], second_to)]);
        self.touch_up(ids[0]);
        self.touch_up(ids[1]);
        self.spec_finish();
        Ok(())
    }

    /// Spec `expect-canvas-pixel`: the deterministic `vello_cpu` capture's
    /// RGB at device pixel `(x, y)` from `node`'s top-left corner.
    pub(crate) fn spec_pixel(&mut self, node: NodeId, x: u32, y: u32) -> Result<[u8; 3]> {
        self.layout_to_client();
        let size = self.client_size_px();
        self.spec_pixel_in(node, (x, y), size)
    }

    fn spec_pixel_in(
        &mut self,
        node: NodeId,
        (x, y): (u32, u32),
        (width, height): (u32, u32),
    ) -> Result<[u8; 3]> {
        let scale = f64::from(self.scale());
        // Sample the pixel's centre, mapped through the element's transforms.
        let fx = (f64::from(x) + 0.5) / scale;
        let fy = (f64::from(y) + 0.5) / scale;
        let n = self
            .scene
            .node(node)
            .ok_or("the located primitive is not in this scene")?;
        let mut local = n.abs_rect.origin();
        local.x += fx;
        local.y += fy;
        let at = n.world_affine() * local;
        let (px, py) = ((at.x * scale).floor(), (at.y * scale).floor());
        if px < 0.0 || py < 0.0 || px >= f64::from(width) || py >= f64::from(height) {
            return Err(format!(
                "pixel ({x}, {y}) of the element is outside the {width}x{height} window"
            ));
        }
        let (_, _, bgra) = self.capture_bgra(width, height)?;
        let at = (py as usize * width as usize + px as usize) * 4;
        let pixel = bgra
            .get(at..at + 3)
            .ok_or("capture is smaller than the window")?;
        Ok([pixel[2], pixel[1], pixel[0]])
    }

    // -------------------------------------------------------------------------
    // Collection Spec Runner Helpers (ListView, TreeView, DataGrid)
    // -------------------------------------------------------------------------

    /// Return the currently selected row key of a `list-view`, or `""`.
    pub(crate) fn collection_list_selected(&self, owner: NodeId) -> Result<&str> {
        let Some(CollectionWidget::ListView(lv)) = self.collections.get(&owner) else {
            return Err("node is not a list-view".into());
        };
        Ok(lv.selected_key.as_str())
    }

    /// Select a `list-view` row by key (or clear selection when `row_key` is
    /// empty) and return the resulting `"select"` wire event.
    pub(crate) fn collection_list_select(
        &mut self,
        owner: NodeId,
        row_key: &str,
    ) -> Result<Option<SceneWireEvent>> {
        let (ev, focus_id) = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::ListView(lv)) = collections.get_mut(&owner) else {
                return Err("node is not a list-view".into());
            };
            let ev = if row_key.is_empty() {
                lv.clear_selection(scene, collection_targets)
            } else {
                let item_index = lv
                    .item_index_of_key(row_key)
                    .ok_or_else(|| format!("list row {row_key:?} not found"))?;
                lv.handle_row_click(item_index, scene, collection_targets)
            };
            let focus = (!lv.disabled).then(|| lv.scroll_node_id());
            (ev, focus)
        };
        if let Some(focus) = focus_id {
            let _ = self.scene.set_focus(Some(focus));
        }
        let _ = self.present_if_dirty();
        Ok(ev)
    }

    /// Activate (double-click / Enter) a `list-view` row by key and return `"activate"`.
    pub(crate) fn collection_list_activate(
        &mut self,
        owner: NodeId,
        row_key: &str,
    ) -> Result<Option<SceneWireEvent>> {
        let (ev, focus_id) = {
            let Some(CollectionWidget::ListView(lv)) = self.collections.get(&owner) else {
                return Err("node is not a list-view".into());
            };
            let item_index = lv
                .item_index_of_key(row_key)
                .ok_or_else(|| format!("list row {row_key:?} not found"))?;
            let ev = lv.handle_row_double_click(item_index);
            let focus = (!lv.disabled).then(|| lv.scroll_node_id());
            (ev, focus)
        };
        if let Some(focus) = focus_id {
            let _ = self.scene.set_focus(Some(focus));
        }
        Ok(ev)
    }

    /// Press a column header on a `list-view` (or `data-grid`) and return `"sort"`.
    pub(crate) fn collection_list_column_press(
        &mut self,
        owner: NodeId,
        col_key: &str,
    ) -> Result<Option<SceneWireEvent>> {
        match self.collections.get(&owner) {
            Some(CollectionWidget::ListView(lv)) => {
                let col_idx = lv
                    .columns
                    .iter()
                    .position(|c| c.key == col_key)
                    .ok_or_else(|| format!("list column {col_key:?} not found"))?;
                Ok(lv.handle_header_click(col_idx))
            }
            Some(CollectionWidget::DataGrid(dg)) => {
                let col_idx = dg
                    .columns
                    .iter()
                    .position(|c| c.key == col_key)
                    .ok_or_else(|| format!("grid column {col_key:?} not found"))?;
                Ok(dg.handle_header_click(col_idx))
            }
            _ => Err("node is not a list-view or data-grid".into()),
        }
    }

    /// Return the current sort indicator (`""`, `"+col"`, or `"-col"`) for a
    /// `list-view` or `data-grid`.
    pub(crate) fn collection_sort(&self, owner: NodeId) -> Result<String> {
        match self.collections.get(&owner) {
            Some(CollectionWidget::ListView(lv)) => Ok(lv.sort.to_wire_string()),
            Some(CollectionWidget::DataGrid(dg)) => Ok(dg.sort.to_wire_string()),
            _ => Err("expect-sort requires a list view or data grid".into()),
        }
    }

    /// Return `(row_key, cell_texts)` in displayed order for a `list-view` (or `data-grid`).
    pub(crate) fn collection_list_rows(&self, owner: NodeId) -> Option<Vec<(String, Vec<String>)>> {
        match self.collections.get(&owner)? {
            CollectionWidget::ListView(lv) => Some(
                lv.items
                    .iter()
                    .filter_map(|item| match item {
                        ListItem::Row(row) => Some((
                            row.key.clone(),
                            row.cells.iter().map(|c| c.text.clone()).collect(),
                        )),
                        ListItem::Group { .. } => None,
                    })
                    .collect(),
            ),
            CollectionWidget::DataGrid(dg) => Some(
                dg.rows
                    .iter()
                    .map(|row| {
                        (
                            row.key.clone(),
                            row.cells.iter().map(|c| c.value.clone()).collect(),
                        )
                    })
                    .collect(),
            ),
            CollectionWidget::TreeView(_) => None,
        }
    }

    /// Return the currently visible selected key of a `tree-view`, or `""`.
    pub(crate) fn collection_tree_selected(&self, owner: NodeId) -> Result<&str> {
        let Some(CollectionWidget::TreeView(tv)) = self.collections.get(&owner) else {
            return Err("node is not a tree-view".into());
        };
        Ok(tv.selected_key.as_str())
    }

    /// Select a visible `tree-view` item by key (or clear selection when
    /// `item_key` is empty) and return `"select"`.
    pub(crate) fn collection_tree_select(
        &mut self,
        owner: NodeId,
        item_key: &str,
    ) -> Result<Option<SceneWireEvent>> {
        let (ev, focus_id) = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::TreeView(tv)) = collections.get_mut(&owner) else {
                return Err("node is not a tree-view".into());
            };
            let ev = if item_key.is_empty() {
                tv.clear_selection(scene, collection_targets)
            } else {
                let vis_idx = tv
                    .visible_index_of(item_key)
                    .ok_or_else(|| format!("tree item {item_key:?} is not visible"))?;
                tv.handle_row_click(vis_idx, scene, collection_targets)
            };
            let focus = (!tv.disabled).then(|| tv.scroll_node_id());
            (ev, focus)
        };
        if let Some(focus) = focus_id {
            let _ = self.scene.set_focus(Some(focus));
        }
        let _ = self.present_if_dirty();
        Ok(ev)
    }

    /// Expand or collapse a visible `tree-view` branch and return ONLY the
    /// `"toggle"` event (preserving the app's controlled selection).
    pub(crate) fn collection_tree_expand(
        &mut self,
        owner: NodeId,
        item_key: &str,
        expand: bool,
    ) -> Result<Option<SceneWireEvent>> {
        let ev = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::TreeView(tv)) = collections.get_mut(&owner) else {
                return Err("node is not a tree-view".into());
            };
            let vis_idx = tv
                .visible_index_of(item_key)
                .ok_or_else(|| format!("tree item {item_key:?} is not visible"))?;
            tv.handle_spec_expand(vis_idx, expand, scene, collection_targets)?
        };
        self.ensure_fonts_for_collection_owner(owner);
        let _ = self.present_if_dirty();
        Ok(ev)
    }

    /// Return whether a `tree-view` item is currently expanded.
    pub(crate) fn collection_tree_is_expanded(
        &self,
        owner: NodeId,
        item_key: &str,
    ) -> Result<bool> {
        let Some(CollectionWidget::TreeView(tv)) = self.collections.get(&owner) else {
            return Err("node is not a tree-view".into());
        };
        let entry = tv
            .entries
            .iter()
            .find(|e| e.key == item_key)
            .ok_or_else(|| format!("tree item {item_key:?} not found"))?;
        let has_children = tv
            .entries
            .iter()
            .any(|c| c.parent.as_deref() == Some(item_key));
        Ok(has_children && entry.expanded)
    }

    /// Return whether `(row_index, col_key)` is the active cell in a `data-grid`.
    pub(crate) fn collection_grid_is_active_cell(
        &self,
        owner: NodeId,
        row_index: usize,
        col_key: &str,
    ) -> Result<bool> {
        let Some(CollectionWidget::DataGrid(dg)) = self.collections.get(&owner) else {
            return Err("node is not a data-grid".into());
        };
        let col_idx = dg
            .columns
            .iter()
            .position(|c| c.key == col_key)
            .ok_or_else(|| format!("grid column {col_key:?} not found"))?;
        if row_index >= dg.rows.len() {
            return Err(format!("grid row {row_index} out of bounds"));
        }
        Ok(dg.is_active_cell(row_index, col_idx))
    }

    /// Select cell `(row_index, col_key)` in a `data-grid` and return resulting wire events.
    pub(crate) fn collection_grid_select_cell(
        &mut self,
        owner: NodeId,
        row_index: usize,
        col_key: &str,
    ) -> Result<Vec<SceneWireEvent>> {
        let (ev, focus_id) = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
                return Err("node is not a data-grid".into());
            };
            let col_idx = dg
                .columns
                .iter()
                .position(|c| c.key == col_key)
                .ok_or_else(|| format!("grid column {col_key:?} not found"))?;
            if row_index >= dg.rows.len() {
                return Err(format!("grid row {row_index} out of bounds"));
            }
            let ev = dg.handle_cell_click(row_index, col_idx, scene, collection_targets);
            let focus = (!dg.disabled).then(|| dg.scroll_node_id());
            (ev, focus)
        };
        if let Some(focus) = focus_id {
            let _ = self.scene.set_focus(Some(focus));
        }
        let _ = self.present_if_dirty();
        Ok(ev.into_iter().collect())
    }

    /// Select a rectangular range from `(first_row, first_col)` to `(last_row, last_col)` in a `data-grid`.
    pub(crate) fn collection_grid_select_range(
        &mut self,
        owner: NodeId,
        first_row: usize,
        first_col: &str,
        last_row: usize,
        last_col: &str,
    ) -> Result<Vec<SceneWireEvent>> {
        let (ev, focus_id) = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
                return Err("node is not a data-grid".into());
            };
            let c0 = dg
                .columns
                .iter()
                .position(|c| c.key == first_col)
                .ok_or_else(|| format!("grid column {first_col:?} not found"))?;
            let c1 = dg
                .columns
                .iter()
                .position(|c| c.key == last_col)
                .ok_or_else(|| format!("grid column {last_col:?} not found"))?;
            let ev = dg.select_range(first_row, c0, last_row, c1, scene, collection_targets)?;
            let focus = (!dg.disabled).then(|| dg.scroll_node_id());
            (ev, focus)
        };
        if let Some(focus) = focus_id {
            let _ = self.scene.set_focus(Some(focus));
        }
        let _ = self.present_if_dirty();
        Ok(ev.into_iter().collect())
    }

    /// Select cell `(row_index, col_key)` and open its inline editor in a `data-grid`.
    pub(crate) fn collection_grid_begin_cell(
        &mut self,
        owner: NodeId,
        row_index: usize,
        col_key: &str,
    ) -> Result<Vec<SceneWireEvent>> {
        let events = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
                return Err("node is not a data-grid".into());
            };
            let col_idx = dg
                .columns
                .iter()
                .position(|c| c.key == col_key)
                .ok_or_else(|| format!("grid column {col_key:?} not found"))?;
            if row_index >= dg.rows.len() {
                return Err(format!("grid row {row_index} out of bounds"));
            }
            if dg.disabled {
                return Err("grid is disabled".into());
            }
            if !dg.rows[row_index]
                .cells
                .get(col_idx)
                .is_some_and(|c| c.editable)
            {
                return Err(format!(
                    "cannot edit read-only grid cell ({row_index}, {col_key:?})"
                ));
            }
            let sel_ev = dg.handle_cell_click(row_index, col_idx, scene, collection_targets);
            dg.begin_edit(None, scene, collection_targets)
                .map_err(|e| format!("cannot edit grid cell ({row_index}, {col_key:?}): {e:?}"))?;
            sel_ev.into_iter().collect()
        };
        let _ = self.present_if_dirty();
        Ok(events)
    }

    /// Replace the draft text of an open inline editor in a `data-grid`.
    pub(crate) fn collection_grid_fill_cell(&mut self, owner: NodeId, draft: &str) -> Result<()> {
        self.ensure_fonts_for_text(draft);
        {
            let SceneHost {
                collections, scene, ..
            } = self;
            let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
                return Err("node is not a data-grid".into());
            };
            if !dg.update_editor_draft(draft, scene) {
                return Err("no grid editor is open".into());
            }
        }
        let _ = self.present_if_dirty();
        Ok(())
    }

    /// Commit the open inline editor in a `data-grid`, or return `Ok(None)` when
    /// no editor is currently open (for example after the edited row was filtered out).
    pub(crate) fn collection_grid_commit_cell(
        &mut self,
        owner: NodeId,
    ) -> Result<Option<SceneWireEvent>> {
        let ev = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
                return Err("node is not a data-grid".into());
            };
            if !dg.is_editing() {
                return Ok(None);
            }
            let ev = dg
                .commit_edit(scene, collection_targets)
                .map_err(|e| format!("cannot commit grid cell: {e:?}"))?;
            Some(ev)
        };
        let _ = self.present_if_dirty();
        Ok(ev)
    }

    /// Cancel the open inline editor in a `data-grid`.
    pub(crate) fn collection_grid_cancel_cell(&mut self, owner: NodeId) -> Result<()> {
        {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
                return Err("node is not a data-grid".into());
            };
            let _ = dg.cancel_edit(scene, collection_targets);
        }
        let _ = self.present_if_dirty();
        Ok(())
    }

    /// Select, edit, and commit cell `(row_index, col_key)` with `draft` in a `data-grid`.
    #[cfg(test)]
    pub(crate) fn collection_grid_edit_cell(
        &mut self,
        owner: NodeId,
        row_index: usize,
        col_key: &str,
        draft: &str,
    ) -> Result<Vec<SceneWireEvent>> {
        self.ensure_fonts_for_text(draft);
        let events = {
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) else {
                return Err("node is not a data-grid".into());
            };
            let col_idx = dg
                .columns
                .iter()
                .position(|c| c.key == col_key)
                .ok_or_else(|| format!("grid column {col_key:?} not found"))?;
            if row_index >= dg.rows.len() {
                return Err(format!("grid row {row_index} out of bounds"));
            }
            if dg.disabled {
                return Err("grid is disabled".into());
            }
            if !dg.rows[row_index]
                .cells
                .get(col_idx)
                .is_some_and(|c| c.editable)
            {
                return Err(format!(
                    "cannot edit read-only grid cell ({row_index}, {col_key:?})"
                ));
            }
            let sel_ev = dg.handle_cell_click(row_index, col_idx, scene, collection_targets);
            dg.begin_edit(Some(draft), scene, collection_targets)
                .map_err(|e| format!("cannot edit grid cell ({row_index}, {col_key:?}): {e:?}"))?;
            let edit_ev = dg.commit_edit(scene, collection_targets).map_err(|e| {
                format!("cannot commit grid cell ({row_index}, {col_key:?}): {e:?}")
            })?;
            let mut out = Vec::with_capacity(2);
            if let Some(ev) = sel_ev {
                out.push(ev);
            }
            out.push(edit_ev);
            out
        };
        let _ = self.present_if_dirty();
        Ok(events)
    }

    /// Validate and emit a rectangular TSV paste on a `data-grid`.
    /// When the grid listens to `"grid-paste"` (`Ui.data_grid`), encodes the
    /// `Ui.grid_paste_from_payload` wire payload so Roc validates and delivers
    /// structured `GridPasteError`s to the app.
    pub(crate) fn collection_grid_paste(
        &mut self,
        owner: NodeId,
        tsv: &str,
    ) -> Result<Vec<SceneWireEvent>> {
        let Some(CollectionWidget::DataGrid(dg)) = self.collections.get(&owner) else {
            return Err("node is not a data-grid".into());
        };
        if dg.listens_grid_paste {
            let clip = crate::clipboard::read::ClipboardText::from_text(tsv);
            let ev = dg
                .handle_grid_paste(clip)
                .ok_or("the grid does not accept paste")?;
            return Ok(vec![ev]);
        }
        let (_plan, ev) = dg
            .handle_paste(tsv)
            .map_err(|e| format!("grid paste rejected: {e:?}"))?;
        Ok(vec![ev])
    }

    /// Return the committed text value of cell `(row_index, col_key)` in a `data-grid`.
    pub(crate) fn collection_grid_cell_text(
        &self,
        owner: NodeId,
        row_index: usize,
        col_key: &str,
    ) -> Option<String> {
        let CollectionWidget::DataGrid(dg) = self.collections.get(&owner)? else {
            return None;
        };
        let col_idx = dg.columns.iter().position(|c| c.key == col_key)?;
        let cell = dg.rows.get(row_index)?.cells.get(col_idx)?;
        Some(cell.value.clone())
    }

    /// Return the validation feedback message of cell `(row_index, col_key)` in a `data-grid`.
    pub(crate) fn collection_grid_cell_feedback(
        &self,
        owner: NodeId,
        row_index: usize,
        col_key: &str,
    ) -> Option<String> {
        let CollectionWidget::DataGrid(dg) = self.collections.get(&owner)? else {
            return None;
        };
        let col_idx = dg.columns.iter().position(|c| c.key == col_key)?;
        let cell = dg.rows.get(row_index)?.cells.get(col_idx)?;
        Some(cell.feedback.clone())
    }

    /// Advance active transitions on `WM_TIMER(SCENE_ANIM_TIMER)`.
    ///
    /// Kills the timer immediately when all transitions settle (0% idle CPU).
    pub(crate) fn on_animation_tick(&mut self) -> Result<()> {
        let now_ms = self.now_ms();
        self.scene.set_now_ms(now_ms);
        self.pump_touchpad();
        let still_active = self.scene.step_transitions(now_ms);
        if self.scene.damage().is_dirty() {
            self.present()?;
        }
        if !still_active && !self.touchpad_active() {
            self.stop_animation_timer();
        }
        // Touchpad gestures and coasting report `viewport-change` from the
        // timer, with no input message to carry them to Roc.
        self.collect_scene_events();
        if !self.pending_wire_events.is_empty() {
            notify_root(self.hwnd);
        }
        Ok(())
    }

    /// Process a Win32 input / focus / lifecycle / IME / UIA message on `self.hwnd`.
    ///
    /// Returns `(handled, a11y_events)` where `a11y_events` MUST be raised after
    /// releasing any `RefCell` borrow on `App` / `SceneHost`.
    pub(crate) fn handle_message(
        &mut self,
        message: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> (bool, Option<QueuedEvents>) {
        self.scene.set_now_ms(self.now_ms());
        // Mark events report the modifiers held during the pointer input.
        self.scene.set_input_modifiers(current_modifiers());
        if matches!(
            message,
            WM_LBUTTONDOWN
                | WM_RBUTTONDOWN
                | WM_MBUTTONDOWN
                | WM_LBUTTONDBLCLK
                | WM_RBUTTONDBLCLK
                | WM_MBUTTONDBLCLK
                | WM_LBUTTONUP
                | WM_RBUTTONUP
                | WM_MBUTTONUP
                | WM_MOUSEMOVE
        ) {
            // SAFETY: Reads the extra info of the message being dispatched
            // on this thread; no pointers are involved.
            let kind = input::promoted_pointer_kind(unsafe { GetMessageExtraInfo() });
            self.scene.set_pointer_kind(kind);
            // A finger that took part in a pinch is not also a mouse.
            if kind == PointerKind::Touch && self.touch.owns_input() {
                return (true, None);
            }
        }
        match message {
            // The scene window class has `CS_DBLCLKS`, so the second click
            // of a pair arrives as `*BUTTONDBLCLK`: treat it as a press,
            // except primary double-clicks on projected collection rows/cells
            // which activate a `ListView` row or open a `DataGrid` cell editor.
            WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN | WM_LBUTTONDBLCLK
            | WM_RBUTTONDBLCLK | WM_MBUTTONDBLCLK => {
                self.grid_opened_by_keydown_char = None;
                // SAFETY: Claim keyboard focus on click so key/IME routing activates
                // unless this host serves a non-activating overlay (e.g. Tooltip).
                if !self.non_activating && !self.hwnd.is_null() {
                    unsafe {
                        SetFocus(self.hwnd);
                    }
                }
                let (x_dip, y_dip) = self.lparam_to_dip(lparam);
                if let Some(open_owner) = self.open_combo_popup.as_ref().map(|p| p.owner_node) {
                    let hit_open_header = self
                        .scene
                        .hit_test(x_dip, y_dip)
                        .and_then(|hit| self.resolve_choice_target(hit))
                        .is_some_and(|t| matches!(t, ChoiceTarget::ComboHeader { owner } if owner == open_owner));
                    if !hit_open_header {
                        self.close_combo_popup(false);
                    }
                }
                if message == WM_LBUTTONDBLCLK
                    && let Some(hit) = self.scene.hit_test(x_dip, y_dip)
                    && let Some(target) = self.resolve_collection_target(hit)
                {
                    let mut consumed_dblclk = false;
                    match target {
                        CollectionTarget::ListRow { owner, item_index } => {
                            let focus_id = if let Some(CollectionWidget::ListView(lv)) =
                                self.collections.get(&owner)
                            {
                                if let Some(ev) = lv.handle_row_double_click(item_index) {
                                    self.pending_wire_events.push(ev);
                                }
                                (!lv.disabled).then(|| lv.scroll_node_id())
                            } else {
                                None
                            };
                            if let Some(focus) = focus_id {
                                let _ = self.scene.set_focus(Some(focus));
                            }
                            consumed_dblclk = true;
                        }
                        CollectionTarget::GridCell {
                            owner,
                            row_index,
                            col_index,
                        } => {
                            let SceneHost {
                                collections,
                                scene,
                                collection_targets,
                                pending_wire_events,
                                ..
                            } = self;
                            if let Some(CollectionWidget::DataGrid(dg)) =
                                collections.get_mut(&owner)
                            {
                                match dg.handle_cell_double_click(
                                    row_index,
                                    col_index,
                                    scene,
                                    collection_targets,
                                ) {
                                    Ok(ev) => pending_wire_events.push(ev),
                                    Err(_) if !dg.disabled => {
                                        let _ = scene.set_focus(Some(dg.scroll_node_id()));
                                    }
                                    Err(_) => {}
                                }
                            }
                            consumed_dblclk = true;
                        }
                        _ => {}
                    }
                    if consumed_dblclk {
                        ime::update_ime_window_position(self.hwnd, &mut self.scene);
                        self.collect_scene_events();
                        let _ = self.present_if_dirty();
                        let a11y = self.a11y.sync(&mut self.scene, &self.title);
                        return (true, a11y);
                    }
                }
                let button = match message {
                    WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => PointerButton::Primary,
                    WM_RBUTTONDOWN | WM_RBUTTONDBLCLK => PointerButton::Secondary,
                    _ => PointerButton::Middle,
                };
                self.scene.pointer_down(x_dip, y_dip, button);
                if self.scene.captured().is_some() && !self.hwnd.is_null() {
                    // SAFETY: `self.hwnd` belongs to this UI thread.
                    unsafe {
                        SetCapture(self.hwnd);
                    }
                }
                ime::update_ime_window_position(self.hwnd, &mut self.scene);
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                (true, a11y)
            }
            WM_MOUSEMOVE => {
                self.ensure_mouse_tracking();
                let (x_dip, y_dip) = self.lparam_to_dip(lparam);
                let button = wparam_to_button(wparam);
                self.scene.pointer_move(x_dip, y_dip, button);
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                (true, None)
            }
            WM_LBUTTONUP | WM_RBUTTONUP | WM_MBUTTONUP => {
                let (x_dip, y_dip) = self.lparam_to_dip(lparam);
                let button = match message {
                    WM_LBUTTONUP => PointerButton::Primary,
                    WM_RBUTTONUP => PointerButton::Secondary,
                    _ => PointerButton::Middle,
                };
                let was_captured = self.scene.captured().is_some();
                self.scene.pointer_up(x_dip, y_dip, button);
                if was_captured && self.scene.captured().is_none() {
                    // SAFETY: Release Win32 mouse capture acquired on press.
                    unsafe {
                        ReleaseCapture();
                    }
                }
                self.collect_scene_events();
                if message == WM_RBUTTONUP {
                    let target = self
                        .scene
                        .hit_test(x_dip, y_dip)
                        .or_else(|| self.scene.root());
                    if let Some(menu_key) =
                        target.and_then(|id| self.context_menu_target_for_node(id))
                    {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: menu_key,
                            event: "overlay-open-request",
                            payload: String::new(),
                        });
                    }
                } else if message == WM_MBUTTONUP
                    && let Some(mut cur) = self.scene.hit_test(x_dip, y_dip)
                {
                    loop {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: cur.0 as crate::wire::Key,
                            event: "middle-click",
                            payload: String::new(),
                        });
                        let Some(parent) = self.scene.node(cur).and_then(|n| n.parent) else {
                            break;
                        };
                        cur = parent;
                    }
                }
                let _ = self.present_if_dirty();
                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                (true, a11y)
            }
            WM_CONTEXTMENU => {
                let x_raw = (lparam as u32 & 0xFFFF) as i16 as i32;
                let y_raw = ((lparam as u32 >> 16) & 0xFFFF) as i16 as i32;
                let target = if x_raw == -1 && y_raw == -1 {
                    self.scene.focused().or_else(|| self.scene.root())
                } else {
                    let mut pt = POINT { x: x_raw, y: y_raw };
                    // SAFETY: Converting screen coordinates to client coordinates of our live HWND.
                    unsafe {
                        ScreenToClient(self.hwnd, &mut pt);
                    }
                    let scale = self.scale();
                    self.scene
                        .hit_test(pt.x as f32 / scale, pt.y as f32 / scale)
                        .or_else(|| self.scene.root())
                };
                if let Some(menu_key) = target.and_then(|id| self.context_menu_target_for_node(id))
                {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: menu_key,
                        event: "overlay-open-request",
                        payload: String::new(),
                    });
                    return (true, None);
                }
                (false, None)
            }
            WM_MOUSELEAVE => {
                self.tracking_mouse = false;
                self.wheel.reset();
                self.scene.pointer_leave();
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                (true, None)
            }
            WM_CAPTURECHANGED | WM_CANCELMODE => {
                self.scene.cancel_capture();
                // Releasing mouse capture as a pinch begins must not end it;
                // only the system cancelling every mode does.
                if message == WM_CANCELMODE {
                    self.touch_cancel();
                }
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                (false, None)
            }
            WM_MOUSEWHEEL | WM_MOUSEHWHEEL => {
                let delta_raw = (wparam >> 16) as i16;
                let mut pt = POINT {
                    x: (lparam & 0xFFFF) as i16 as i32,
                    y: ((lparam >> 16) & 0xFFFF) as i16 as i32,
                };
                // SAFETY: Convert screen coordinates to client coordinates of `self.hwnd`.
                unsafe {
                    ScreenToClient(self.hwnd, &mut pt);
                }
                let scale = self.scale();
                let x_dip = pt.x as f32 / scale;
                let y_dip = pt.y as f32 / scale;
                let mods = current_modifiers();
                let (axis, amount) =
                    input::wheel_axis(message == WM_MOUSEHWHEEL, delta_raw, mods.shift);
                let step = self.wheel.push(axis, amount, scale);
                if step == 0.0 {
                    return (true, None);
                }
                let (dx, dy) = match axis {
                    input::WheelAxis::X => (step, 0.0),
                    input::WheelAxis::Y => (0.0, step),
                };
                self.scene.wheel(x_dip, y_dip, dx, dy, mods);
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                (true, a11y)
            }
            WM_POINTERDOWN | WM_POINTERUPDATE | WM_POINTERUP => self.touch_pointer(message, wparam),
            WM_POINTERCAPTURECHANGED => {
                self.touch_cancel();
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                (false, None)
            }
            DM_POINTERHITTEST => (self.touchpad_hit_test(wparam, lparam), None),
            WM_SETCURSOR => {
                // Only override cursor inside the client area (HTCLIENT == 1).
                if (lparam & 0xFFFF) == 1 {
                    apply_cursor(self.scene.cursor());
                    return (true, None);
                }
                (false, None)
            }
            WM_KEYDOWN | WM_SYSKEYDOWN => {
                self.grid_opened_by_keydown_char = None;
                let mods = current_modifiers();
                if let Some(key) = vk_to_key(wparam as u16) {
                    if mods.ctrl
                        && !mods.alt
                        && !mods.meta
                        && let SceneKey::Character(ref ch) = key
                    {
                        if ch.eq_ignore_ascii_case("c") {
                            if let Some(selected) = self.scene.copy_selected_text() {
                                let _ = crate::clipboard::write(self.hwnd, &selected);
                            } else if let Some(owner) = self.focused_closed_data_grid_owner()
                                && let Some(CollectionWidget::DataGrid(dg)) =
                                    self.collections.get(&owner)
                                && let Some(tsv) = dg.copy_selection_tsv()
                            {
                                let _ = crate::clipboard::write(self.hwnd, &tsv);
                            }
                            return (true, None);
                        }
                        if ch.eq_ignore_ascii_case("x") {
                            if let Some(cut) = self.scene.cut_selected_text() {
                                let _ = crate::clipboard::write(self.hwnd, &cut);
                                ime::update_ime_window_position(self.hwnd, &mut self.scene);
                                self.collect_scene_events();
                                let _ = self.present_if_dirty();
                                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                                return (true, a11y);
                            }
                            return (true, None);
                        }
                        if ch.eq_ignore_ascii_case("v") {
                            let clip = crate::clipboard::read::read(self.hwnd);
                            if let crate::clipboard::read::ClipboardText::Text(ref text) = clip {
                                self.ensure_fonts_for_text(text);
                                if self.scene.paste_text(text) {
                                    ime::update_ime_window_position(self.hwnd, &mut self.scene);
                                    self.collect_scene_events();
                                    let _ = self.present_if_dirty();
                                    let a11y = self.a11y.sync(&mut self.scene, &self.title);
                                    return (true, a11y);
                                }
                            }
                            if let Some(owner) = self.focused_closed_data_grid_owner()
                                && let Some(CollectionWidget::DataGrid(dg)) =
                                    self.collections.get(&owner)
                            {
                                let wire_ev = if dg.listens_grid_paste {
                                    dg.handle_grid_paste(clip)
                                } else if let crate::clipboard::read::ClipboardText::Text(text) =
                                    clip
                                {
                                    dg.handle_paste(&text).ok().map(|(_plan, ev)| ev)
                                } else {
                                    None
                                };
                                if let Some(ev) = wire_ev {
                                    self.pending_wire_events.push(ev);
                                    let _ = self.present_if_dirty();
                                    let a11y = self.a11y.sync(&mut self.scene, &self.title);
                                    return (true, a11y);
                                }
                            }
                            return (true, None);
                        }
                    }
                    if matches!(key, SceneKey::Named(ref s) if s == "F6")
                        && !mods.ctrl
                        && !mods.alt
                        && !mods.meta
                        && self.cycle_landmark(mods.shift)
                    {
                        ime::update_ime_window_position(self.hwnd, &mut self.scene);
                        self.collect_scene_events();
                        let _ = self.present_if_dirty();
                        let a11y = self.a11y.sync(&mut self.scene, &self.title);
                        return (true, a11y);
                    }
                    if key == SceneKey::Tab && self.try_handle_grid_tab(mods) {
                        ime::update_ime_window_position(self.hwnd, &mut self.scene);
                        self.collect_scene_events();
                        let _ = self.present_if_dirty();
                        let a11y = self.a11y.sync(&mut self.scene, &self.title);
                        return (true, a11y);
                    }
                    let closed_grid_before = if matches!(key, SceneKey::Character(_))
                        && !mods.ctrl
                        && !mods.alt
                        && !mods.meta
                    {
                        self.focused_closed_data_grid_owner()
                    } else {
                        None
                    };
                    self.scene.key_down(key, mods);
                    ime::update_ime_window_position(self.hwnd, &mut self.scene);
                    self.collect_scene_events();
                    let vk = wparam as u16;
                    if vk == VK_APPS || (vk == VK_F10 && mods.shift && !mods.ctrl && !mods.alt) {
                        let target = self.scene.focused().or_else(|| self.scene.root());
                        if let Some(menu_key) =
                            target.and_then(|id| self.context_menu_target_for_node(id))
                        {
                            self.pending_wire_events.push(SceneWireEvent {
                                node: menu_key,
                                event: "overlay-open-request",
                                payload: String::new(),
                            });
                        }
                    }
                    if let Some(owner) = closed_grid_before
                        && let Some(CollectionWidget::DataGrid(dg)) = self.collections.get(&owner)
                        && dg.is_editing()
                    {
                        self.grid_opened_by_keydown_char = Some(owner);
                    }
                    let _ = self.present_if_dirty();
                    let a11y = self.a11y.sync(&mut self.scene, &self.title);
                    return (true, a11y);
                }
                (false, None)
            }
            WM_KEYUP | WM_SYSKEYUP => {
                let Some(key) = vk_to_key(wparam as u16) else {
                    return (false, None);
                };
                self.scene.key_up(key, current_modifiers());
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                // `WM_SYSKEYUP` still reaches `DefWindowProc` for Alt and F10.
                (message == WM_KEYUP, None)
            }
            WM_CHAR => {
                let code = wparam as u32;
                // Ignore control characters (handled by WM_KEYDOWN: Enter, Tab, Backspace, Escape).
                if code >= 0x20
                    && code != 0x7F
                    && let Some(ch) = char::from_u32(code)
                {
                    let mut buf = [0u8; 4];
                    let s = ch.encode_utf8(&mut buf);
                    self.ensure_fonts_for_text(s);
                    if let Some(owner) = self.grid_opened_by_keydown_char.take() {
                        let SceneHost {
                            collections, scene, ..
                        } = self;
                        if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner)
                            && dg.is_editing()
                        {
                            dg.update_editor_draft(s, scene);
                            scene.key_down(SceneKey::End, Modifiers::default());
                            ime::update_ime_window_position(self.hwnd, &mut self.scene);
                            self.collect_scene_events();
                            let _ = self.present_if_dirty();
                            let a11y = self.a11y.sync(&mut self.scene, &self.title);
                            return (true, a11y);
                        }
                    }
                    if let Some(owner) = self.focused_closed_data_grid_owner() {
                        let opened = {
                            let SceneHost {
                                collections,
                                scene,
                                collection_targets,
                                ..
                            } = self;
                            if let Some(CollectionWidget::DataGrid(dg)) =
                                collections.get_mut(&owner)
                            {
                                dg.begin_edit(Some(s), scene, collection_targets).is_ok()
                            } else {
                                false
                            }
                        };
                        if opened {
                            ime::update_ime_window_position(self.hwnd, &mut self.scene);
                            self.collect_scene_events();
                            let _ = self.present_if_dirty();
                            let a11y = self.a11y.sync(&mut self.scene, &self.title);
                            return (true, a11y);
                        }
                    }
                    self.scene.text_input(s);
                    ime::update_ime_window_position(self.hwnd, &mut self.scene);
                    self.collect_scene_events();
                    let _ = self.present_if_dirty();
                    let a11y = self.a11y.sync(&mut self.scene, &self.title);
                    return (true, a11y);
                }
                (false, None)
            }
            WM_IME_STARTCOMPOSITION => {
                let handled = ime::on_start_composition(self.hwnd, &mut self.scene);
                (handled, None)
            }
            WM_IME_COMPOSITION => {
                let handled = ime::on_composition(
                    self.hwnd,
                    lparam,
                    &mut self.scene,
                    &mut self.extended_fonts_loaded,
                );
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                (handled, a11y)
            }
            WM_IME_ENDCOMPOSITION => {
                let handled = ime::on_end_composition(&mut self.scene);
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                (handled, a11y)
            }
            WM_SETFOCUS => {
                if self.scene.focused().is_none() {
                    let _ = self.scene.focus_next();
                    self.collect_scene_events();
                    let _ = self.present_if_dirty();
                    let _ = self.a11y.sync(&mut self.scene, &self.title);
                }
                let a11y = self.a11y.set_focus(true);
                ime::update_ime_window_position(self.hwnd, &mut self.scene);
                (false, a11y)
            }
            WM_KILLFOCUS => {
                let a11y = self.a11y.set_focus(false);
                (false, a11y)
            }
            WM_ACTIVATE => {
                let active = (wparam & 0xFFFF) as u32 != WA_INACTIVE;
                self.scene.set_window_active(active);
                self.collect_scene_events();
                let _ = self.present_if_dirty();
                (false, None)
            }
            WM_ENTERMENULOOP => {
                self.close_combo_popup(false);
                self.scene.cancel_capture();
                self.collect_scene_events();
                let a11y = self.a11y.set_menu_loop(true);
                (false, a11y)
            }
            WM_EXITMENULOOP => {
                let a11y = self.a11y.set_menu_loop(false);
                (false, a11y)
            }
            WM_ENTERSIZEMOVE => {
                self.close_combo_popup(false);
                self.scene.cancel_capture();
                self.collect_scene_events();
                let a11y = self.a11y.set_size_move(true);
                (false, a11y)
            }
            WM_EXITSIZEMOVE => {
                let a11y = self.a11y.set_size_move(false);
                (false, a11y)
            }
            SCENE_A11Y_ACTION => {
                let (applied, focus_requested) = self.a11y.apply_pending_actions(&mut self.scene);
                if focus_requested && !self.non_activating {
                    self.pending_hwnd_focus = true;
                }
                if applied {
                    self.collect_scene_events();
                    if !self.pending_realize_completions.is_empty() {
                        self.layout_to_client();
                    }
                    let _ = self.present_if_dirty();
                    let a11y = self.a11y.sync(&mut self.scene, &self.title);
                    let completions = std::mem::take(&mut self.pending_realize_completions);
                    for (container_node, row_index) in completions {
                        self.a11y.notify_realize_complete(container_node, row_index);
                    }
                    return (true, a11y);
                }
                (true, None)
            }
            WM_TIMER if wparam == SCENE_ANIM_TIMER => {
                let _ = self.on_animation_tick();
                (true, None)
            }
            WM_SIZE => {
                self.layout_to_client();
                let _ = self.present();
                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                (false, a11y)
            }
            WM_DPICHANGED => {
                let new_dpi = (wparam & 0xFFFF) as u32;
                if new_dpi >= 48 {
                    self.dpi = new_dpi;
                }
                self.layout_to_client();
                let _ = self.present();
                let a11y = self.a11y.sync(&mut self.scene, &self.title);
                (false, a11y)
            }
            _ => (false, None),
        }
    }

    /// An interactive `prim-canvas` under `at` (DIPs), for touch and
    /// touchpad gestures.
    fn interactive_canvas_at(&self, at: (f64, f64)) -> Option<NodeId> {
        let canvas = self.scene.canvas_at(at.0 as f32, at.1 as f32)?;
        self.scene
            .node(canvas)
            .is_some_and(|n| n.canvas_props.interaction.interactive())
            .then_some(canvas)
    }

    /// `WM_POINTERDOWN` / `UPDATE` / `UP`. Only touch contacts are tracked:
    /// mouse and pen return unhandled so `DefWindowProc` promotes them to
    /// the mouse messages the scene already handles. A single finger is
    /// promoted the same way (tap, press, drag pan); a second finger
    /// landing on an interactive canvas starts a pinch, whose messages are
    /// then consumed so the system neither promotes them nor turns them
    /// into a legacy zoom gesture.
    fn touch_pointer(&mut self, message: u32, wparam: WPARAM) -> (bool, Option<QueuedEvents>) {
        let id = (wparam & 0xFFFF) as u32;
        let mut info = POINTER_INFO::default();
        // SAFETY: `info` is a writable `POINTER_INFO` and `id` comes from
        // the message being dispatched on this thread.
        if unsafe { GetPointerInfo(id, &mut info) } == 0 || info.pointerType != PT_TOUCH {
            return (false, None);
        }
        let at = self.screen_to_dip(info.ptPixelLocation);
        let owned = self.touch.owns_input();
        let consumed = match message {
            WM_POINTERDOWN => self.touch_down(id, at),
            WM_POINTERUPDATE => self.touch_moved(&[(id, at)]),
            _ if info.pointerFlags & POINTER_FLAG_CANCELED != 0 => {
                self.touch_cancel();
                owned
            }
            _ => {
                self.touch_up(id);
                // The primary contact's release still reaches
                // `DefWindowProc`, so its promoted mouse press is released.
                owned && info.pointerFlags & POINTER_FLAG_PRIMARY == 0
            }
        };
        self.collect_scene_events();
        let _ = self.present_if_dirty();
        (consumed, None)
    }

    /// A touch contact landed at `at` (DIPs). Returns whether the pinch
    /// owns touch input now.
    fn touch_down(&mut self, id: u32, at: (f64, f64)) -> bool {
        let canvas = self.interactive_canvas_at(at);
        if let (Some(step), Some(canvas)) = (self.touch.down(id, at, canvas.is_some()), canvas) {
            // The first finger arrived as a promoted mouse press: drop it,
            // and the drag pan it may have started, so the pinch owns the
            // canvas.
            self.scene.cancel_capture();
            // SAFETY: Queries and releases this thread's mouse capture.
            unsafe {
                if !self.hwnd.is_null() && GetCapture() == self.hwnd {
                    ReleaseCapture();
                }
            }
            self.touch_canvas = Some(canvas);
            self.apply_touch_step(step);
        }
        self.touch.owns_input()
    }

    /// Tracked touch contacts moved. Returns whether the pinch owns them.
    fn touch_moved(&mut self, contacts: &[(u32, (f64, f64))]) -> bool {
        if let Some(step) = self.touch.update(contacts) {
            self.apply_touch_step(step);
        }
        self.touch.owns_input()
    }

    fn touch_up(&mut self, id: u32) {
        if let Some(step) = self.touch.up(id) {
            self.apply_touch_step(step);
        }
    }

    fn touch_cancel(&mut self) {
        if let Some(step) = self.touch.cancel() {
            self.apply_touch_step(step);
        }
    }

    fn apply_touch_step(&mut self, step: input::PinchStep) {
        let Some(canvas) = self.touch_canvas else {
            return;
        };
        if matches!(step.phase, ViewportPhase::End | ViewportPhase::Cancel) {
            self.touch_canvas = None;
        }
        self.scene.viewport_gesture(
            canvas,
            ViewportGesture::Continuous {
                phase: step.phase,
                anchor: step.anchor.into(),
                delta: step.delta.into(),
                scale_factor: step.scale_factor,
                source: GestureSource::Touch,
                momentum: false,
            },
        );
    }

    /// `DM_POINTERHITTEST`: a touchpad contact over an interactive canvas
    /// goes to DirectManipulation; anything else keeps arriving as wheel
    /// messages.
    fn touchpad_hit_test(&mut self, wparam: WPARAM, lparam: LPARAM) -> bool {
        if self.manipulation.is_none() {
            return false;
        }
        let id = (wparam & 0xFFFF) as u32;
        let mut kind = 0;
        // SAFETY: `kind` is writable and `id` comes from the message being
        // dispatched on this thread.
        if unsafe { GetPointerType(id, &mut kind) } == 0 || kind != PT_TOUCHPAD {
            return false;
        }
        let at = self.screen_to_dip(POINT {
            x: i32::from((lparam & 0xFFFF) as i16),
            y: i32::from(((lparam >> 16) & 0xFFFF) as i16),
        });
        let Some(canvas) = self.interactive_canvas_at(at) else {
            return false;
        };
        let taken = self
            .manipulation
            .as_mut()
            .is_some_and(|m| m.set_contact(id, canvas, at));
        if taken {
            self.sync_animation_timer();
        }
        taken
    }

    fn touchpad_active(&self) -> bool {
        self.manipulation
            .as_ref()
            .is_some_and(manipulation::Manipulation::active)
    }

    /// Pump a DirectManipulation frame on the animation timer and feed its
    /// steps to their canvas.
    fn pump_touchpad(&mut self) {
        let scale = self.scale();
        let Some(manipulation) = self.manipulation.as_mut().filter(|m| m.active()) else {
            return;
        };
        for (canvas, gesture) in manipulation.pump(scale) {
            self.scene.viewport_gesture(canvas, gesture);
        }
    }

    /// A screen point as client DIPs.
    fn screen_to_dip(&self, mut pt: POINT) -> (f64, f64) {
        if !self.hwnd.is_null() {
            // SAFETY: Converts in place for this thread's live `self.hwnd`.
            unsafe {
                ScreenToClient(self.hwnd, &mut pt);
            }
        }
        let scale = f64::from(self.scale());
        (f64::from(pt.x) / scale, f64::from(pt.y) / scale)
    }

    fn client_size_px(&self) -> (u32, u32) {
        if self.hwnd.is_null() {
            return (0, 0);
        }
        let mut rect = RECT::default();
        // SAFETY: `self.hwnd` is live on this UI thread.
        if unsafe { GetClientRect(self.hwnd, &mut rect) } == 0 {
            return (0, 0);
        }
        (rect.right.max(0) as u32, rect.bottom.max(0) as u32)
    }

    fn lparam_to_dip(&self, lparam: LPARAM) -> (f32, f32) {
        let x_px = (lparam & 0xFFFF) as i16 as f32;
        let y_px = ((lparam >> 16) & 0xFFFF) as i16 as f32;
        let scale = self.scale();
        (x_px / scale, y_px / scale)
    }

    fn ensure_mouse_tracking(&mut self) {
        if self.tracking_mouse || self.hwnd.is_null() {
            return;
        }
        let mut tme = TRACKMOUSEEVENT {
            cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
            dwFlags: TME_LEAVE,
            hwndTrack: self.hwnd,
            dwHoverTime: 0,
        };
        // SAFETY: Valid `TRACKMOUSEEVENT` for this UI thread's HWND.
        if unsafe { TrackMouseEvent(&mut tme) } != 0 {
            self.tracking_mouse = true;
        }
    }

    fn sync_animation_timer(&mut self) {
        if self.hwnd.is_null() {
            return;
        }
        let need = self.scene.has_active_transitions() || self.touchpad_active();
        if need && !self.anim_timer_active {
            // SAFETY: Start periodic tick only while transitions are in flight.
            if unsafe { SetTimer(self.hwnd, SCENE_ANIM_TIMER, SCENE_ANIM_INTERVAL_MS, None) } != 0 {
                self.anim_timer_active = true;
            }
        } else if !need && self.anim_timer_active {
            self.stop_animation_timer();
        }
    }

    fn stop_animation_timer(&mut self) {
        if self.anim_timer_active && !self.hwnd.is_null() {
            // SAFETY: Kills the previously started timer on `self.hwnd`.
            unsafe {
                KillTimer(self.hwnd, SCENE_ANIM_TIMER);
            }
            self.anim_timer_active = false;
        }
    }

    /// Translate raw `SceneEvent`s from `self.scene` into wire events matching
    /// `platform/Primitive.roc`, honoring disabled click suppression, projected
    /// `combo-box`/`list-box` interaction, and Enter/Space click synthesis.
    fn collect_scene_events(&mut self) {
        let picks = self.scene.take_pick_candidates();
        if picks > 0 {
            crate::work::add(crate::work::Op::Pick, picks);
        }
        self.drain_scene_work_counters();
        let raw_events = self.scene.drain_events();
        let mut clicked_choice_nodes: HashSet<NodeId> = HashSet::new();
        let mut clicked_collection_nodes: HashSet<NodeId> = HashSet::new();
        for ev in raw_events {
            if self.handle_choice_scene_event(&ev, &mut clicked_choice_nodes) {
                continue;
            }
            if self.handle_collection_scene_event(&ev, &mut clicked_collection_nodes) {
                continue;
            }
            if self.handle_split_scene_event(&ev) {
                continue;
            }
            match ev {
                SceneEvent::Click { node } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "click",
                            payload: String::new(),
                        });
                    }
                }
                SceneEvent::PointerDown {
                    node,
                    x_frac,
                    y_frac,
                    x_dip,
                    y_dip,
                    button,
                } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "pointer-down",
                            payload: format_pointer_payload(x_frac, y_frac, x_dip, y_dip, button),
                        });
                    }
                }
                SceneEvent::PointerMove {
                    node,
                    x_frac,
                    y_frac,
                    x_dip,
                    y_dip,
                    button,
                } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "pointer-move",
                            payload: format_pointer_payload(x_frac, y_frac, x_dip, y_dip, button),
                        });
                    }
                }
                SceneEvent::PointerUp {
                    node,
                    x_frac,
                    y_frac,
                    x_dip,
                    y_dip,
                    button,
                } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "pointer-up",
                            payload: format_pointer_payload(x_frac, y_frac, x_dip, y_dip, button),
                        });
                    }
                }
                SceneEvent::PointerCancel { .. } => {}
                SceneEvent::HoverChange { node, hovered } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "hover-change",
                        payload: if hovered { "true" } else { "false" }.to_owned(),
                    });
                }
                SceneEvent::FocusChange { node, focused } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "focus-change",
                        payload: if focused { "true" } else { "false" }.to_owned(),
                    });
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: if focused { "focus" } else { "blur" },
                        payload: String::new(),
                    });
                }
                SceneEvent::KeyUp { node, key, mods } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "key-up",
                        payload: format_key_payload(&key, mods),
                    });
                }
                SceneEvent::KeyDown { node, key, mods } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "key-down",
                        payload: format_key_payload(&key, mods),
                    });
                    // Platform Primitive contract:
                    // - Enter or Space (unmodified) on an enabled `button`, `link`, `tab`,
                    //   `disclosure`, or `menu-item` synthesizes `click`.
                    // - Space (unmodified) on an enabled `checkbox`, `switch`, or `radio`
                    //   synthesizes `click` (required by Windows UIA / ToggleSwitch Space
                    //   interaction).
                    let synth_click = !mods.ctrl
                        && !mods.alt
                        && !mods.meta
                        && !is_effectively_disabled(&self.scene, node)
                        && self.scene.node(node).is_some_and(|n| match key {
                            SceneKey::Enter => matches!(
                                n.a11y.role,
                                Some(
                                    A11yRole::Button
                                        | A11yRole::Link
                                        | A11yRole::Disclosure
                                        | A11yRole::Tab
                                        | A11yRole::MenuItem
                                )
                            ),
                            SceneKey::Space => matches!(
                                n.a11y.role,
                                Some(
                                    A11yRole::Button
                                        | A11yRole::Link
                                        | A11yRole::Disclosure
                                        | A11yRole::Tab
                                        | A11yRole::MenuItem
                                        | A11yRole::CheckBox
                                        | A11yRole::Switch
                                        | A11yRole::Radio
                                )
                            ),
                            _ => false,
                        });
                    if synth_click {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "click",
                            payload: String::new(),
                        });
                    }
                }
                SceneEvent::TextInput { node, text } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "input",
                        payload: text,
                    });
                }
                SceneEvent::SelectionChange {
                    node,
                    anchor,
                    focus,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "selection-change",
                        payload: format!("{anchor},{focus}"),
                    });
                }
                SceneEvent::Wheel { node, dx, dy, mods } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "wheel",
                            payload: format!("{dx},{dy},{}", format_mods_plus(mods)),
                        });
                    }
                }
                SceneEvent::Scroll {
                    node,
                    x,
                    y,
                    view_w,
                    view_h,
                    content_w,
                    content_h,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "scroll",
                        payload: format!("{x},{y},{view_w},{view_h},{content_w},{content_h}"),
                    });
                }
                SceneEvent::ViewportWindow {
                    node,
                    start,
                    count,
                    total,
                    scroll_y,
                    view_height,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "viewport-window",
                        payload: format!("{start},{count},{total},{scroll_y},{view_height}"),
                    });
                }
                SceneEvent::DragStart {
                    node,
                    source_key,
                    channel,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "drag-start",
                        payload: format!("{source_key}\0{channel}"),
                    });
                }
                SceneEvent::DragOver {
                    node,
                    source_key,
                    target_key,
                    channel,
                    placement,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "drag-over",
                        payload: format!(
                            "{source_key}\0{target_key}\0{channel}\0{}",
                            placement.as_str()
                        ),
                    });
                }
                SceneEvent::Drop {
                    node,
                    source_key,
                    target_key,
                    channel,
                    placement,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "drop",
                        payload: format!(
                            "{source_key}\0{target_key}\0{channel}\0{}",
                            placement.as_str()
                        ),
                    });
                }
                SceneEvent::DragEnd {
                    node,
                    source_key,
                    channel,
                    accepted,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "drag-end",
                        payload: format!(
                            "{source_key}\0{channel}\0{}",
                            if accepted { "accepted" } else { "cancelled" }
                        ),
                    });
                }
                SceneEvent::Mark {
                    node,
                    kind,
                    layer_key,
                    mark_id,
                    world_x,
                    world_y,
                    x_dip,
                    y_dip,
                    button,
                    mods,
                    pointer,
                } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: kind.event_name(),
                            payload: format!(
                                "{layer_key}|{mark_id}|{world_x}|{world_y}|{x_dip}|{y_dip}|{}|{}|{}",
                                pointer_button_code(button),
                                format_mods(mods),
                                pointer.word(),
                            ),
                        });
                    }
                }
                SceneEvent::BufferError { node, slot, code } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "buffer-error",
                        payload: format!("{slot}:{}", code.word()),
                    });
                }
                SceneEvent::ViewportChange { node, change } => {
                    let v = change.viewport;
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "viewport-change",
                        payload: format!(
                            "{},{},{},{},{},{},{}",
                            change.phase.word(),
                            v.tx,
                            v.ty,
                            v.scale_x,
                            v.scale_y,
                            change.source.word(),
                            change.momentum
                        ),
                    });
                }
                SceneEvent::BrushChange {
                    node,
                    phase,
                    rect,
                    mods,
                } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        let axis = rect.axis.map_or("xy", host_scene::BrushAxis::word);
                        let w = rect.world;
                        let d = rect.dip;
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "brush-change",
                            payload: format!(
                                "{}|{}|{}|{}|{}|{}|{}|{}|{}|{}|{}",
                                phase.word(),
                                axis,
                                w.x0,
                                w.y0,
                                w.x1,
                                w.y1,
                                d.x0,
                                d.y0,
                                d.x1,
                                d.y1,
                                format_mods(mods),
                            ),
                        });
                    }
                }
                SceneEvent::LassoChange {
                    node,
                    phase,
                    world_points,
                    dip_points,
                    mods,
                } => {
                    if !is_effectively_disabled(&self.scene, node) {
                        let mut world_str = String::new();
                        for (idx, p) in world_points.iter().enumerate() {
                            if idx > 0 {
                                world_str.push(';');
                            }
                            use std::fmt::Write;
                            let _ = write!(world_str, "{},{}", p.x, p.y);
                        }
                        let mut dip_str = String::new();
                        for (idx, p) in dip_points.iter().enumerate() {
                            if idx > 0 {
                                dip_str.push(';');
                            }
                            use std::fmt::Write;
                            let _ = write!(dip_str, "{},{}", p.x, p.y);
                        }
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "lasso-change",
                            payload: format!(
                                "{}|{}|{}|{}",
                                phase.word(),
                                world_str,
                                dip_str,
                                format_mods(mods),
                            ),
                        });
                    }
                }
                SceneEvent::Size {
                    node,
                    width,
                    height,
                } => {
                    self.pending_wire_events.push(SceneWireEvent {
                        node: node.0 as WireKey,
                        event: "size",
                        payload: format!("{width},{height}"),
                    });
                }
                SceneEvent::A11yAction { node, payload } => {
                    // `platform/Primitive.roc::decode_a11y_action` accepts
                    // `click`, `increment`, `decrement`, `expand`, `collapse`,
                    // `select`, `add-to-selection`, `remove-from-selection`,
                    // and `set-value:<f64>`; canvases take
                    // `mark:<layer_key>:<mark_id>:<click|focus>`.
                    let valid_wire_action = payload == "click"
                        || payload == "increment"
                        || payload == "decrement"
                        || payload == "expand"
                        || payload == "collapse"
                        || payload == "select"
                        || payload == "add-to-selection"
                        || payload == "remove-from-selection"
                        || payload.starts_with("set-value:")
                        || payload.starts_with("mark:");
                    if valid_wire_action && !is_effectively_disabled(&self.scene, node) {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: node.0 as WireKey,
                            event: "a11y-action",
                            payload,
                        });
                    }
                }
            }
        }
    }

    fn select_choice_list_row(&mut self, owner: NodeId, index: usize) {
        let action = self.choices.get(&owner).and_then(|widget| {
            if widget.disabled {
                return None;
            }
            let ctrl = widget.control_node_id();
            let opt = widget.options.get(index)?;
            let emit =
                (opt.key != widget.selected_key).then(|| (widget.owner_wire_key, opt.key.clone()));
            Some((ctrl, emit))
        });
        if let Some((ctrl, emit)) = action {
            let _ = self.scene.set_focus(Some(ctrl));
            if let Some((wire_key, chosen)) = emit {
                self.pending_wire_events.push(SceneWireEvent {
                    node: wire_key,
                    event: "select",
                    payload: chosen,
                });
            }
        }
    }

    /// Intercept events originating from synthetic projected `combo-box` /
    /// `list-box` nodes so synthetic `NodeId`s never leak onto the wire.
    fn handle_choice_scene_event(
        &mut self,
        ev: &SceneEvent,
        clicked_choice_nodes: &mut HashSet<NodeId>,
    ) -> bool {
        let node = match ev {
            SceneEvent::Click { node }
            | SceneEvent::PointerDown { node, .. }
            | SceneEvent::PointerMove { node, .. }
            | SceneEvent::PointerUp { node, .. }
            | SceneEvent::PointerCancel { node }
            | SceneEvent::HoverChange { node, .. }
            | SceneEvent::FocusChange { node, .. }
            | SceneEvent::KeyDown { node, .. }
            | SceneEvent::KeyUp { node, .. }
            | SceneEvent::TextInput { node, .. }
            | SceneEvent::SelectionChange { node, .. }
            | SceneEvent::Wheel { node, .. }
            | SceneEvent::Scroll { node, .. }
            | SceneEvent::ViewportWindow { node, .. }
            | SceneEvent::DragStart { node, .. }
            | SceneEvent::DragOver { node, .. }
            | SceneEvent::Drop { node, .. }
            | SceneEvent::DragEnd { node, .. }
            | SceneEvent::A11yAction { node, .. }
            | SceneEvent::Mark { node, .. }
            | SceneEvent::BufferError { node, .. }
            | SceneEvent::ViewportChange { node, .. }
            | SceneEvent::BrushChange { node, .. }
            | SceneEvent::LassoChange { node, .. }
            | SceneEvent::Size { node, .. } => *node,
        };
        if !is_synth_choice_node(node) {
            return false;
        }
        let Some(target) = self.resolve_choice_target(node) else {
            return true;
        };

        match ev {
            SceneEvent::Click { .. } => {
                clicked_choice_nodes.insert(node);
                match target {
                    ChoiceTarget::ComboHeader { owner } => {
                        if let Some(widget) = self.choices.get(&owner)
                            && !widget.disabled
                        {
                            let ctrl = widget.control_node_id();
                            let _ = self.scene.set_focus(Some(ctrl));
                            self.toggle_combo_popup(owner);
                        }
                    }
                    ChoiceTarget::ListRow { owner, index } => {
                        self.select_choice_list_row(owner, index);
                    }
                    ChoiceTarget::ListScroll { .. } => {}
                }
            }
            SceneEvent::A11yAction { payload, .. } => match target {
                ChoiceTarget::ComboHeader { owner } => match payload.as_str() {
                    "expand" => {
                        let ctrl = self
                            .choices
                            .get(&owner)
                            .filter(|w| !w.disabled && !w.popup_open)
                            .map(ChoiceWidget::control_node_id);
                        if let Some(ctrl) = ctrl {
                            let _ = self.scene.set_focus(Some(ctrl));
                            self.open_combo_popup(owner);
                        }
                    }
                    "collapse" => {
                        let is_open = self.choices.get(&owner).is_some_and(|w| w.popup_open)
                            || self
                                .open_combo_popup
                                .as_ref()
                                .is_some_and(|p| p.owner_node == owner);
                        if is_open {
                            self.close_combo_popup(true);
                        }
                    }
                    "click" if !clicked_choice_nodes.contains(&node) => {
                        if let Some(widget) = self.choices.get(&owner)
                            && !widget.disabled
                        {
                            let ctrl = widget.control_node_id();
                            let _ = self.scene.set_focus(Some(ctrl));
                            self.toggle_combo_popup(owner);
                        }
                    }
                    _ => {}
                },
                ChoiceTarget::ListRow { owner, index } => {
                    if payload == "select"
                        || (payload == "click" && !clicked_choice_nodes.contains(&node))
                    {
                        self.select_choice_list_row(owner, index);
                    }
                }
                ChoiceTarget::ListScroll { .. } => {}
            },
            SceneEvent::HoverChange { hovered, .. } => match target {
                ChoiceTarget::ComboHeader { owner } => {
                    if let Some(widget) = self.choices.get_mut(&owner)
                        && widget.hovered_header != *hovered
                    {
                        widget.hovered_header = *hovered;
                        widget.refresh_combo_header_visual(&mut self.scene);
                    }
                }
                ChoiceTarget::ListRow { owner, index } => {
                    if let Some(widget) = self.choices.get_mut(&owner) {
                        let prev = widget.hovered_row;
                        if *hovered {
                            widget.hovered_row = Some(index);
                        } else if widget.hovered_row == Some(index) {
                            widget.hovered_row = None;
                        }
                        if prev != widget.hovered_row {
                            if let Some(p) = prev {
                                widget.update_listbox_row_visual(&mut self.scene, p);
                            }
                            if let Some(n) = widget.hovered_row {
                                widget.update_listbox_row_visual(&mut self.scene, n);
                            }
                        }
                    }
                }
                ChoiceTarget::ListScroll { .. } => {}
            },
            SceneEvent::FocusChange { focused, .. } => match target {
                ChoiceTarget::ComboHeader { owner } => {
                    if let Some(widget) = self.choices.get_mut(&owner)
                        && widget.focused != *focused
                    {
                        widget.focused = *focused;
                        widget.refresh_combo_header_visual(&mut self.scene);
                    }
                }
                ChoiceTarget::ListScroll { owner } => {
                    if let Some(widget) = self.choices.get_mut(&owner)
                        && widget.focused != *focused
                    {
                        widget.focused = *focused;
                        widget.refresh_listbox_focus_visual(&mut self.scene);
                    }
                }
                ChoiceTarget::ListRow { .. } => {}
            },
            SceneEvent::KeyDown { key, mods, .. } => match target {
                ChoiceTarget::ComboHeader { owner } => {
                    let open_key = (matches!(key, SceneKey::Space | SceneKey::Enter)
                        && !mods.ctrl
                        && !mods.alt
                        && !mods.meta)
                        || (*key == SceneKey::ArrowDown && mods.alt && !mods.ctrl && !mods.meta);
                    if open_key {
                        self.toggle_combo_popup(owner);
                    } else if let Some(widget) = self.choices.get(&owner)
                        && let Some((_, next_key)) = widget.step_selection(key, *mods)
                    {
                        self.pending_wire_events.push(SceneWireEvent {
                            node: widget.owner_wire_key,
                            event: "select",
                            payload: next_key,
                        });
                    }
                }
                ChoiceTarget::ListScroll { owner } | ChoiceTarget::ListRow { owner, .. } => {
                    let step = self.choices.get(&owner).and_then(|w| {
                        w.step_selection(key, *mods)
                            .map(|(i, k)| (w.owner_wire_key, i, k))
                    });
                    if let Some((wire_key, next_idx, next_key)) = step {
                        if let Some(widget) = self.choices.get(&owner) {
                            widget.ensure_listbox_row_visible(&mut self.scene, next_idx);
                        }
                        self.pending_wire_events.push(SceneWireEvent {
                            node: wire_key,
                            event: "select",
                            payload: next_key,
                        });
                    }
                }
            },
            _ => {}
        }
        true
    }

    /// Intercept events originating from synthetic projected `list-view`,
    /// `tree-view`, and `data-grid` nodes so synthetic `NodeId`s never leak
    /// onto the wire.
    fn handle_collection_scene_event(
        &mut self,
        ev: &SceneEvent,
        clicked_collection_nodes: &mut HashSet<NodeId>,
    ) -> bool {
        let node = match ev {
            SceneEvent::Click { node }
            | SceneEvent::PointerDown { node, .. }
            | SceneEvent::PointerMove { node, .. }
            | SceneEvent::PointerUp { node, .. }
            | SceneEvent::PointerCancel { node }
            | SceneEvent::HoverChange { node, .. }
            | SceneEvent::FocusChange { node, .. }
            | SceneEvent::KeyDown { node, .. }
            | SceneEvent::KeyUp { node, .. }
            | SceneEvent::TextInput { node, .. }
            | SceneEvent::SelectionChange { node, .. }
            | SceneEvent::Wheel { node, .. }
            | SceneEvent::Scroll { node, .. }
            | SceneEvent::ViewportWindow { node, .. }
            | SceneEvent::DragStart { node, .. }
            | SceneEvent::DragOver { node, .. }
            | SceneEvent::Drop { node, .. }
            | SceneEvent::DragEnd { node, .. }
            | SceneEvent::A11yAction { node, .. }
            | SceneEvent::Mark { node, .. }
            | SceneEvent::BufferError { node, .. }
            | SceneEvent::ViewportChange { node, .. }
            | SceneEvent::BrushChange { node, .. }
            | SceneEvent::LassoChange { node, .. }
            | SceneEvent::Size { node, .. } => *node,
        };
        let container_owner = self
            .collection_a11y_containers
            .iter()
            .find(|&(_, &cid)| cid == node)
            .map(|(&owner, _)| owner)
            .or_else(|| self.collections.contains_key(&node).then_some(node));
        if !is_synth_collection_node(node) && container_owner.is_none() {
            return false;
        }
        let target = if let Some(t) = self.resolve_collection_target(node) {
            t
        } else if let Some(owner) = container_owner
            && let Some(widget) = self.collections.get(&owner)
        {
            match widget.kind() {
                CollectionKind::ListView => CollectionTarget::ListScroll { owner },
                CollectionKind::TreeView => CollectionTarget::TreeScroll { owner },
                CollectionKind::DataGrid => CollectionTarget::GridScroll { owner },
            }
        } else {
            return true;
        };

        match ev {
            SceneEvent::Click { .. } => {
                clicked_collection_nodes.insert(node);
                self.dispatch_collection_click(target);
            }
            SceneEvent::Scroll { y, view_h, .. } => {
                let y = *y as f32;
                let view_h = *view_h as f32;
                let owner = match target {
                    CollectionTarget::ListScroll { owner } => {
                        let SceneHost {
                            collections,
                            scene,
                            collection_targets,
                            ..
                        } = self;
                        if let Some(CollectionWidget::ListView(lv)) = collections.get_mut(&owner) {
                            lv.set_viewport(y, view_h, scene, collection_targets);
                        }
                        Some(owner)
                    }
                    CollectionTarget::TreeScroll { owner } => {
                        let SceneHost {
                            collections,
                            scene,
                            collection_targets,
                            ..
                        } = self;
                        if let Some(CollectionWidget::TreeView(tv)) = collections.get_mut(&owner) {
                            tv.set_viewport(y, view_h, scene, collection_targets);
                        }
                        Some(owner)
                    }
                    CollectionTarget::GridScroll { owner } => {
                        let SceneHost {
                            collections,
                            scene,
                            collection_targets,
                            ..
                        } = self;
                        if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) {
                            dg.set_viewport(y, view_h, scene, collection_targets);
                        }
                        Some(owner)
                    }
                    _ => None,
                };
                if let Some(owner) = owner {
                    self.ensure_fonts_for_collection_owner(owner);
                }
            }
            SceneEvent::KeyDown { key, mods, .. } => match target {
                CollectionTarget::ListScroll { owner }
                | CollectionTarget::ListRow { owner, .. }
                | CollectionTarget::ListHeader { owner, .. } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        pending_wire_events,
                        ..
                    } = self;
                    if let Some(CollectionWidget::ListView(lv)) = collections.get_mut(&owner) {
                        pending_wire_events.extend(lv.handle_key_down(
                            key,
                            *mods,
                            scene,
                            collection_targets,
                        ));
                    }
                    self.sync_collection_virtual_snapshot(owner);
                }
                CollectionTarget::TreeScroll { owner }
                | CollectionTarget::TreeRow { owner, .. }
                | CollectionTarget::TreeChevron { owner, .. } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        pending_wire_events,
                        ..
                    } = self;
                    if let Some(CollectionWidget::TreeView(tv)) = collections.get_mut(&owner) {
                        pending_wire_events.extend(tv.handle_key_down(
                            key,
                            *mods,
                            scene,
                            collection_targets,
                        ));
                    }
                    self.sync_collection_virtual_snapshot(owner);
                }
                CollectionTarget::GridScroll { owner }
                | CollectionTarget::GridCell { owner, .. }
                | CollectionTarget::GridRowChevron { owner, .. }
                | CollectionTarget::GridHeader { owner, .. }
                | CollectionTarget::GridEditor { owner } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        pending_wire_events,
                        ..
                    } = self;
                    if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) {
                        pending_wire_events.extend(dg.handle_key_down(
                            key,
                            *mods,
                            scene,
                            collection_targets,
                        ));
                    }
                    self.sync_collection_virtual_snapshot(owner);
                }
            },
            SceneEvent::TextInput { text, .. } => match target {
                CollectionTarget::GridEditor { owner } => {
                    self.ensure_fonts_for_text(text);
                    let SceneHost {
                        collections, scene, ..
                    } = self;
                    if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) {
                        dg.update_editor_draft(text.clone(), scene);
                    }
                }
                CollectionTarget::GridScroll { owner }
                | CollectionTarget::GridCell { owner, .. }
                    if !text.is_empty() && !text.chars().any(char::is_control) =>
                {
                    self.ensure_fonts_for_text(text);
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        ..
                    } = self;
                    if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner)
                        && !dg.is_editing()
                    {
                        let _ = dg.begin_edit(Some(text), scene, collection_targets);
                    }
                }
                _ => {}
            },
            SceneEvent::A11yAction { payload, .. } => {
                if let Some(row_str) = payload.strip_prefix("realize-row:")
                    && let Ok(row_index) = row_str.parse::<usize>()
                    && let Some(owner) = collection_target_owner(target)
                {
                    let container_id = {
                        let SceneHost {
                            collections,
                            scene,
                            collection_targets,
                            ..
                        } = self;
                        collections.get_mut(&owner).map(|widget| {
                            let _ = widget.realize_row(row_index, scene, collection_targets);
                            widget.a11y_container_node_id()
                        })
                    };
                    if let Some(container_id) = container_id {
                        self.ensure_fonts_for_collection_owner(owner);
                        self.sync_collection_virtual_snapshot(owner);
                        self.pending_realize_completions
                            .push((container_id, row_index));
                        if node != container_id {
                            self.pending_realize_completions.push((node, row_index));
                        }
                    }
                    return true;
                }
                if let Some(rest) = payload.strip_prefix("scroll-to-percent:")
                    && let Some(owner) = collection_target_owner(target)
                {
                    self.apply_collection_scroll_to_percent(owner, rest);
                    return true;
                }
                if let Some(rest) = payload.strip_prefix("scroll-by-amount:")
                    && let Some(owner) = collection_target_owner(target)
                {
                    self.apply_collection_scroll_by_amount(owner, rest);
                    return true;
                }
                match target {
                    CollectionTarget::TreeRow {
                        owner,
                        visible_index,
                    }
                    | CollectionTarget::TreeChevron {
                        owner,
                        visible_index,
                    } => match payload.as_str() {
                        "expand" | "collapse" => {
                            let expand = payload == "expand";
                            let SceneHost {
                                collections,
                                scene,
                                collection_targets,
                                pending_wire_events,
                                ..
                            } = self;
                            if let Some(CollectionWidget::TreeView(tv)) =
                                collections.get_mut(&owner)
                            {
                                pending_wire_events.extend(tv.handle_a11y_expand_collapse(
                                    visible_index,
                                    expand,
                                    scene,
                                    collection_targets,
                                ));
                            }
                            self.ensure_fonts_for_collection_owner(owner);
                            self.sync_collection_virtual_snapshot(owner);
                        }
                        "select" => {
                            let SceneHost {
                                collections,
                                scene,
                                collection_targets,
                                pending_wire_events,
                                ..
                            } = self;
                            if let Some(CollectionWidget::TreeView(tv)) =
                                collections.get_mut(&owner)
                                && let Some(ev) =
                                    tv.handle_row_click(visible_index, scene, collection_targets)
                            {
                                pending_wire_events.push(ev);
                            }
                            self.sync_collection_virtual_snapshot(owner);
                        }
                        "click" if !clicked_collection_nodes.contains(&node) => {
                            self.dispatch_collection_click(target);
                        }
                        _ => {}
                    },
                    CollectionTarget::GridScroll { owner } => match payload.as_str() {
                        "expand" | "collapse" => {
                            let expand = payload == "expand";
                            if let Some(CollectionWidget::DataGrid(dg)) =
                                self.collections.get_mut(&owner)
                                && let Some(row_index) = dg.row_index_for_node(node)
                            {
                                self.pending_wire_events
                                    .extend(dg.handle_a11y_expand_collapse(row_index, expand));
                            }
                        }
                        _ => {}
                    },
                    CollectionTarget::GridRowChevron { owner, row_index } => {
                        match payload.as_str() {
                            "expand" | "collapse" => {
                                let expand = payload == "expand";
                                if let Some(CollectionWidget::DataGrid(dg)) =
                                    self.collections.get_mut(&owner)
                                {
                                    self.pending_wire_events
                                        .extend(dg.handle_a11y_expand_collapse(row_index, expand));
                                }
                            }
                            "click" if !clicked_collection_nodes.contains(&node) => {
                                self.dispatch_collection_click(target);
                            }
                            _ => {}
                        }
                    }
                    CollectionTarget::GridCell {
                        owner,
                        row_index,
                        col_index,
                    } => match payload.as_str() {
                        "select" | "add-to-selection" | "remove-from-selection" => {
                            let mode = match payload.as_str() {
                                "add-to-selection" => GridSelectMode::AddToSelection,
                                "remove-from-selection" => GridSelectMode::RemoveFromSelection,
                                _ => GridSelectMode::Select,
                            };
                            let SceneHost {
                                collections,
                                scene,
                                collection_targets,
                                pending_wire_events,
                                ..
                            } = self;
                            if let Some(CollectionWidget::DataGrid(dg)) =
                                collections.get_mut(&owner)
                            {
                                pending_wire_events.extend(dg.handle_a11y_select(
                                    row_index,
                                    col_index,
                                    mode,
                                    scene,
                                    collection_targets,
                                ));
                            }
                            self.sync_collection_virtual_snapshot(owner);
                        }
                        "click" if !clicked_collection_nodes.contains(&node) => {
                            self.dispatch_collection_click(target);
                        }
                        _ => {
                            if let Some(val) = payload.strip_prefix("set-value:") {
                                self.ensure_fonts_for_text(val);
                                let SceneHost {
                                    collections,
                                    scene,
                                    collection_targets,
                                    pending_wire_events,
                                    ..
                                } = self;
                                if let Some(CollectionWidget::DataGrid(dg)) =
                                    collections.get_mut(&owner)
                                {
                                    if let Some(sel_ev) = dg.handle_cell_click(
                                        row_index,
                                        col_index,
                                        scene,
                                        collection_targets,
                                    ) {
                                        pending_wire_events.push(sel_ev);
                                    }
                                    if dg.begin_edit(Some(val), scene, collection_targets).is_ok()
                                        && let Ok(edit_ev) =
                                            dg.commit_edit(scene, collection_targets)
                                    {
                                        pending_wire_events.push(edit_ev);
                                    }
                                }
                                self.sync_collection_virtual_snapshot(owner);
                            }
                        }
                    },
                    CollectionTarget::ListRow { owner, item_index } => match payload.as_str() {
                        "select" => {
                            let SceneHost {
                                collections,
                                scene,
                                collection_targets,
                                pending_wire_events,
                                ..
                            } = self;
                            if let Some(CollectionWidget::ListView(lv)) =
                                collections.get_mut(&owner)
                            {
                                pending_wire_events.extend(lv.handle_a11y_select(
                                    item_index,
                                    scene,
                                    collection_targets,
                                ));
                            }
                            self.sync_collection_virtual_snapshot(owner);
                        }
                        "click" if !clicked_collection_nodes.contains(&node) => {
                            self.dispatch_collection_click(target);
                        }
                        _ => {}
                    },
                    CollectionTarget::ListHeader { .. } | CollectionTarget::GridHeader { .. }
                        if payload == "click" && !clicked_collection_nodes.contains(&node) =>
                    {
                        self.dispatch_collection_click(target);
                    }
                    _ => {}
                }
            }
            SceneEvent::HoverChange { hovered, .. } => match target {
                CollectionTarget::ListHeader { owner, col_index } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        ..
                    } = self;
                    if let Some(CollectionWidget::ListView(lv)) = collections.get_mut(&owner) {
                        let next = if *hovered {
                            Some(col_index)
                        } else if lv.hovered_header == Some(col_index) {
                            None
                        } else {
                            lv.hovered_header
                        };
                        lv.set_hovered_header(next, scene, collection_targets);
                    }
                }
                CollectionTarget::ListRow { owner, item_index } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        ..
                    } = self;
                    if let Some(CollectionWidget::ListView(lv)) = collections.get_mut(&owner) {
                        let next = if *hovered {
                            Some(item_index)
                        } else if lv.hovered_row == Some(item_index) {
                            None
                        } else {
                            lv.hovered_row
                        };
                        lv.set_hovered_row(next, scene, collection_targets);
                    }
                }
                CollectionTarget::TreeRow {
                    owner,
                    visible_index,
                }
                | CollectionTarget::TreeChevron {
                    owner,
                    visible_index,
                } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        ..
                    } = self;
                    if let Some(CollectionWidget::TreeView(tv)) = collections.get_mut(&owner) {
                        let next = if *hovered {
                            Some(visible_index)
                        } else if tv.hovered_row == Some(visible_index) {
                            None
                        } else {
                            tv.hovered_row
                        };
                        tv.set_hovered_row(next, scene, collection_targets);
                    }
                }
                CollectionTarget::GridHeader { owner, col_index } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        ..
                    } = self;
                    if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) {
                        let next = if *hovered {
                            Some(col_index)
                        } else if dg.hovered_header == Some(col_index) {
                            None
                        } else {
                            dg.hovered_header
                        };
                        dg.set_hovered_header(next, scene, collection_targets);
                    }
                }
                CollectionTarget::GridCell {
                    owner, row_index, ..
                } => {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        ..
                    } = self;
                    if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) {
                        let next = if *hovered {
                            Some(row_index)
                        } else if dg.hovered_row == Some(row_index) {
                            None
                        } else {
                            dg.hovered_row
                        };
                        dg.set_hovered_row(next, scene, collection_targets);
                    }
                }
                _ => {}
            },
            SceneEvent::FocusChange { node, focused } => {
                if !*focused
                    && self.scene.focused() != Some(*node)
                    && let CollectionTarget::GridEditor { owner } = target
                {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        ..
                    } = self;
                    if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) {
                        dg.dismiss_editor_on_blur(scene, collection_targets);
                    }
                }
            }
            _ => {}
        }
        true
    }

    fn dispatch_collection_click(&mut self, target: CollectionTarget) {
        let focus_id = match target {
            CollectionTarget::ListHeader { owner, col_index } => {
                if let Some(CollectionWidget::ListView(lv)) = self.collections.get(&owner) {
                    if let Some(ev) = lv.handle_header_click(col_index) {
                        self.pending_wire_events.push(ev);
                    }
                    (!lv.disabled).then(|| lv.scroll_node_id())
                } else {
                    None
                }
            }
            CollectionTarget::ListRow { owner, item_index } => {
                let SceneHost {
                    collections,
                    scene,
                    collection_targets,
                    pending_wire_events,
                    ..
                } = self;
                if let Some(CollectionWidget::ListView(lv)) = collections.get_mut(&owner) {
                    if let Some(ev) = lv.handle_row_click(item_index, scene, collection_targets) {
                        pending_wire_events.push(ev);
                    }
                    (!lv.disabled).then(|| lv.scroll_node_id())
                } else {
                    None
                }
            }
            CollectionTarget::TreeRow {
                owner,
                visible_index,
            } => {
                let SceneHost {
                    collections,
                    scene,
                    collection_targets,
                    pending_wire_events,
                    ..
                } = self;
                if let Some(CollectionWidget::TreeView(tv)) = collections.get_mut(&owner) {
                    if let Some(ev) = tv.handle_row_click(visible_index, scene, collection_targets)
                    {
                        pending_wire_events.push(ev);
                    }
                    (!tv.disabled).then(|| tv.scroll_node_id())
                } else {
                    None
                }
            }
            CollectionTarget::TreeChevron {
                owner,
                visible_index,
            } => {
                let focus = {
                    let SceneHost {
                        collections,
                        scene,
                        collection_targets,
                        pending_wire_events,
                        ..
                    } = self;
                    if let Some(CollectionWidget::TreeView(tv)) = collections.get_mut(&owner) {
                        pending_wire_events.extend(tv.handle_chevron_click(
                            visible_index,
                            scene,
                            collection_targets,
                        ));
                        (!tv.disabled).then(|| tv.scroll_node_id())
                    } else {
                        None
                    }
                };
                self.ensure_fonts_for_collection_owner(owner);
                focus
            }
            CollectionTarget::GridHeader { owner, col_index } => {
                if let Some(CollectionWidget::DataGrid(dg)) = self.collections.get(&owner) {
                    if let Some(ev) = dg.handle_header_click(col_index) {
                        self.pending_wire_events.push(ev);
                    }
                    (!dg.disabled).then(|| dg.scroll_node_id())
                } else {
                    None
                }
            }
            CollectionTarget::GridCell {
                owner,
                row_index,
                col_index,
            } => {
                let SceneHost {
                    collections,
                    scene,
                    collection_targets,
                    pending_wire_events,
                    ..
                } = self;
                if let Some(CollectionWidget::DataGrid(dg)) = collections.get_mut(&owner) {
                    if let Some(ev) =
                        dg.handle_cell_click(row_index, col_index, scene, collection_targets)
                    {
                        pending_wire_events.push(ev);
                    }
                    (!dg.disabled).then(|| dg.scroll_node_id())
                } else {
                    None
                }
            }
            CollectionTarget::GridRowChevron { owner, row_index } => {
                if let Some(CollectionWidget::DataGrid(dg)) = self.collections.get_mut(&owner) {
                    self.pending_wire_events
                        .extend(dg.handle_row_chevron_click(row_index));
                    (!dg.disabled).then(|| dg.scroll_node_id())
                } else {
                    None
                }
            }
            CollectionTarget::ListScroll { .. }
            | CollectionTarget::TreeScroll { .. }
            | CollectionTarget::GridScroll { .. }
            | CollectionTarget::GridEditor { .. } => None,
        };
        if let Some(owner) = collection_target_owner(target) {
            self.sync_collection_virtual_snapshot(owner);
        }
        if let Some(focus) = focus_id {
            let _ = self.scene.set_focus(Some(focus));
        }
    }

    fn apply_collection_scroll_to_percent(&mut self, owner: NodeId, spec: &str) {
        let Some((h_str, v_str)) = spec.split_once(',') else {
            return;
        };
        let parse_pct = |s: &str| -> Option<f64> {
            let t = s.trim();
            if t == "none" {
                None
            } else {
                t.parse::<f64>()
                    .ok()
                    .filter(|v| v.is_finite())
                    .map(|v| v.clamp(0.0, 100.0))
            }
        };
        let horizontal = parse_pct(h_str);
        let vertical = parse_pct(v_str);
        let Some(scroll_id) = self
            .collections
            .get(&owner)
            .map(CollectionWidget::scroll_node_id)
        else {
            return;
        };
        if let Some((cur_x, cur_y, content_w, content_h, view_w, view_h)) =
            self.scene.node(scroll_id).map(|n| {
                (
                    n.scroll_x,
                    n.scroll_y,
                    n.content_w,
                    n.content_h,
                    n.abs_rect.width().max(0.0),
                    n.abs_rect.height().max(0.0),
                )
            })
        {
            let max_x = (content_w - view_w).max(0.0);
            let max_y = (content_h - view_h).max(0.0);
            let next_x = horizontal.map_or(cur_x, |pct| (pct / 100.0) * max_x);
            let next_y = vertical.map_or(cur_y, |pct| (pct / 100.0) * max_y);
            self.scene.scroll_to(scroll_id, next_x, next_y);
            let (y, vh) = self
                .scene
                .node(scroll_id)
                .map_or((next_y as f32, view_h as f32), |n| {
                    (n.scroll_y as f32, n.abs_rect.height() as f32)
                });
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            if let Some(widget) = collections.get_mut(&owner) {
                widget.set_viewport(y, vh, scene, collection_targets);
            }
            self.ensure_fonts_for_collection_owner(owner);
        }
    }

    fn apply_collection_scroll_by_amount(&mut self, owner: NodeId, spec: &str) {
        let Some((h_str, v_str)) = spec.split_once(',') else {
            return;
        };
        let horizontal = HostScrollAmount::from_wire(h_str).unwrap_or(HostScrollAmount::NoAmount);
        let vertical = HostScrollAmount::from_wire(v_str).unwrap_or(HostScrollAmount::NoAmount);
        let Some(scroll_id) = self
            .collections
            .get(&owner)
            .map(CollectionWidget::scroll_node_id)
        else {
            return;
        };
        if let Some((cur_x, cur_y, view_w, view_h)) = self.scene.node(scroll_id).map(|n| {
            (
                n.scroll_x,
                n.scroll_y,
                n.abs_rect.width().max(0.0),
                n.abs_rect.height().max(0.0),
            )
        }) {
            let delta = |amount: HostScrollAmount, view: f64| -> f64 {
                let small = 48.0_f64;
                let large = (view * 0.85).max(small);
                match amount {
                    HostScrollAmount::LargeDecrement => -large,
                    HostScrollAmount::SmallDecrement => -small,
                    HostScrollAmount::NoAmount => 0.0,
                    HostScrollAmount::SmallIncrement => small,
                    HostScrollAmount::LargeIncrement => large,
                }
            };
            let next_x = (cur_x + delta(horizontal, view_w)).max(0.0);
            let next_y = (cur_y + delta(vertical, view_h)).max(0.0);
            self.scene.scroll_to(scroll_id, next_x, next_y);
            let (y, vh) = self
                .scene
                .node(scroll_id)
                .map_or((next_y as f32, view_h as f32), |n| {
                    (n.scroll_y as f32, n.abs_rect.height() as f32)
                });
            let SceneHost {
                collections,
                scene,
                collection_targets,
                ..
            } = self;
            if let Some(widget) = collections.get_mut(&owner) {
                widget.set_viewport(y, vh, scene, collection_targets);
            }
            self.ensure_fonts_for_collection_owner(owner);
        }
    }

    /// Intercept events originating from synthetic projected `split-pane` nodes
    /// so synthetic `NodeId`s never leak onto the wire.
    fn handle_split_scene_event(&mut self, ev: &SceneEvent) -> bool {
        let node = match ev {
            SceneEvent::Click { node }
            | SceneEvent::PointerDown { node, .. }
            | SceneEvent::PointerMove { node, .. }
            | SceneEvent::PointerUp { node, .. }
            | SceneEvent::PointerCancel { node }
            | SceneEvent::HoverChange { node, .. }
            | SceneEvent::FocusChange { node, .. }
            | SceneEvent::KeyDown { node, .. }
            | SceneEvent::KeyUp { node, .. }
            | SceneEvent::TextInput { node, .. }
            | SceneEvent::SelectionChange { node, .. }
            | SceneEvent::Wheel { node, .. }
            | SceneEvent::Scroll { node, .. }
            | SceneEvent::ViewportWindow { node, .. }
            | SceneEvent::DragStart { node, .. }
            | SceneEvent::DragOver { node, .. }
            | SceneEvent::Drop { node, .. }
            | SceneEvent::DragEnd { node, .. }
            | SceneEvent::A11yAction { node, .. }
            | SceneEvent::Mark { node, .. }
            | SceneEvent::BufferError { node, .. }
            | SceneEvent::ViewportChange { node, .. }
            | SceneEvent::BrushChange { node, .. }
            | SceneEvent::LassoChange { node, .. }
            | SceneEvent::Size { node, .. } => *node,
        };
        if !is_synth_split_node(node) {
            return false;
        }
        let Some(SplitTarget::Bar { owner }) = self.resolve_split_target(node) else {
            return true;
        };
        let SceneHost {
            split_panes, scene, ..
        } = self;
        let Some(widget) = split_panes.get_mut(&owner) else {
            return true;
        };
        match ev {
            SceneEvent::PointerDown {
                x_dip,
                y_dip,
                button,
                ..
            } => {
                widget.handle_pointer_down(*x_dip, *y_dip, *button, scene);
            }
            SceneEvent::PointerMove { x_dip, y_dip, .. } => {
                widget.handle_pointer_move(*x_dip, *y_dip, scene);
            }
            SceneEvent::PointerUp { button, .. } => {
                widget.handle_pointer_up(*button, scene);
            }
            SceneEvent::PointerCancel { .. } => {
                widget.handle_pointer_cancel(scene);
            }
            SceneEvent::HoverChange { hovered, .. } => {
                widget.handle_hover_change(*hovered, scene);
            }
            SceneEvent::FocusChange { focused, .. } => {
                widget.handle_focus_change(*focused, scene);
            }
            SceneEvent::KeyDown { key, mods, .. } => {
                widget.handle_key_down(key, *mods, scene);
            }
            SceneEvent::A11yAction { payload, .. } => {
                widget.handle_a11y_action(payload, scene);
            }
            _ => {}
        }
        true
    }
}

/// Collect the real wire child pane keys under an uncontrolled `spec-kind="split-pane"`,
/// skipping any `spec-kind="split-theme"` carrier and descending through empty-tag
/// fragments. Returns `None` if a Roc-managed `spec-kind="splitter"` child is present
/// (controlled split pane) or if there are no pane children.
fn collect_split_pane_wire_children(tree: &WireTree, owner: WireKey) -> Option<Vec<WireKey>> {
    let mut panes = Vec::new();
    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some("split-theme") => {}
            WireKind::Element(_) if child.attr("spec-kind") == Some("splitter") => {
                return None;
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            WireKind::Element(tag) if NodeKind::from_tag(tag).is_some() => {
                panes.push(child_key);
            }
            WireKind::Element(_) => {}
            _ => {
                stack.extend(child.children.iter().rev().copied());
            }
        }
    }
    (!panes.is_empty()).then_some(panes)
}

/// Find a direct (or empty-tag-fragment-wrapped) theme carrier child matching
/// `spec-kind="<spec_kind>"` (such as `"panel-theme"` or `"scroll-view-theme"`).
fn find_theme_carrier_child<'a>(
    tree: &'a WireTree,
    owner: WireKey,
    spec_kind: &str,
) -> Option<&'a crate::wire::Node> {
    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some(spec_kind) => {
                return Some(child);
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            _ => {}
        }
    }
    None
}

/// Ask `hwnd`'s top-level window to drain its scene's wire events
/// (`SCENE_CHILD_EVENTS`), from where no input message will.
fn notify_root(hwnd: HWND) {
    if hwnd.is_null() {
        return;
    }
    // SAFETY: Walks the parent chain of this thread's live `hwnd` and posts
    // to the top-level window.
    unsafe {
        let mut root = hwnd;
        loop {
            let up = GetParent(root);
            if up.is_null() {
                break;
            }
            root = up;
        }
        PostMessageW(root, SCENE_CHILD_EVENTS, hwnd as usize, 0);
    }
}

fn is_effectively_disabled(scene: &Scene, mut id: NodeId) -> bool {
    let mut depth = 0usize;
    while let Some(node) = scene.node(id) {
        if !node.is_enabled() {
            return true;
        }
        depth += 1;
        if depth > scene.node_count() {
            break;
        }
        let Some(parent) = node.parent else {
            break;
        };
        id = parent;
    }
    false
}

fn format_pointer_payload(
    x_frac: f32,
    y_frac: f32,
    x_dip: f32,
    y_dip: f32,
    button: PointerButton,
) -> String {
    let btn = pointer_button_code(button);
    format!("{x_frac},{y_frac},{x_dip},{y_dip},{btn}")
}

/// Wire code of a pointer button (`0` primary, `1` middle, `2` secondary).
const fn pointer_button_code(button: PointerButton) -> u8 {
    match button {
        PointerButton::None | PointerButton::Primary => 0,
        PointerButton::Middle => 1,
        PointerButton::Secondary => 2,
    }
}

/// Comma-separated held modifiers (`ctrl,alt,shift,meta` order).
fn format_mods(mods: Modifiers) -> String {
    let mut mod_parts = Vec::with_capacity(4);
    if mods.ctrl {
        mod_parts.push("ctrl");
    }
    if mods.alt {
        mod_parts.push("alt");
    }
    if mods.shift {
        mod_parts.push("shift");
    }
    if mods.meta {
        mod_parts.push("meta");
    }
    mod_parts.join(",")
}

fn format_mods_plus(mods: Modifiers) -> String {
    let mut mod_parts = Vec::with_capacity(4);
    if mods.ctrl {
        mod_parts.push("ctrl");
    }
    if mods.alt {
        mod_parts.push("alt");
    }
    if mods.shift {
        mod_parts.push("shift");
    }
    if mods.meta {
        mod_parts.push("meta");
    }
    mod_parts.join("+")
}

fn format_key_payload(key: &SceneKey, mods: Modifiers) -> String {
    let key_str: &str = match key {
        SceneKey::Tab => "Tab",
        SceneKey::Enter => "Enter",
        SceneKey::Escape => "Escape",
        SceneKey::Space => "Space",
        SceneKey::Backspace => "Backspace",
        SceneKey::Delete => "Delete",
        SceneKey::ArrowLeft => "ArrowLeft",
        SceneKey::ArrowRight => "ArrowRight",
        SceneKey::ArrowUp => "ArrowUp",
        SceneKey::ArrowDown => "ArrowDown",
        SceneKey::Home => "Home",
        SceneKey::End => "End",
        SceneKey::PageUp => "PageUp",
        SceneKey::PageDown => "PageDown",
        SceneKey::Character(s) | SceneKey::Named(s) => s.as_str(),
    };
    format!("{key_str}|{}", format_mods(mods))
}

fn current_modifiers() -> Modifiers {
    // SAFETY: Standard Win32 virtual key state reads on the UI thread.
    unsafe {
        Modifiers {
            shift: GetKeyState(i32::from(VK_SHIFT)) < 0,
            ctrl: GetKeyState(i32::from(VK_CONTROL)) < 0,
            alt: GetKeyState(i32::from(VK_MENU)) < 0,
            meta: GetKeyState(i32::from(VK_LWIN)) < 0 || GetKeyState(i32::from(VK_RWIN)) < 0,
        }
    }
}

fn wparam_to_button(wparam: WPARAM) -> PointerButton {
    const MK_LBUTTON: usize = 0x0001;
    const MK_RBUTTON: usize = 0x0002;
    const MK_MBUTTON: usize = 0x0010;
    if wparam & MK_LBUTTON != 0 {
        PointerButton::Primary
    } else if wparam & MK_RBUTTON != 0 {
        PointerButton::Secondary
    } else if wparam & MK_MBUTTON != 0 {
        PointerButton::Middle
    } else {
        PointerButton::None
    }
}

/// `SPI_GETCLIENTAREAANIMATION`: whether the OS allows UI animation.
fn client_area_animation() -> bool {
    let mut animations = 1i32;
    // SAFETY: SPI_GETCLIENTAREAANIMATION writes one Win32 BOOL.
    unsafe {
        SystemParametersInfoW(
            SPI_GETCLIENTAREAANIMATION,
            0,
            (&mut animations as *mut i32).cast(),
            0,
        )
    };
    animations != 0
}

const fn collection_target_owner(target: CollectionTarget) -> Option<NodeId> {
    match target {
        CollectionTarget::ListHeader { owner, .. }
        | CollectionTarget::ListScroll { owner }
        | CollectionTarget::ListRow { owner, .. }
        | CollectionTarget::TreeScroll { owner }
        | CollectionTarget::TreeRow { owner, .. }
        | CollectionTarget::TreeChevron { owner, .. }
        | CollectionTarget::GridHeader { owner, .. }
        | CollectionTarget::GridScroll { owner }
        | CollectionTarget::GridCell { owner, .. }
        | CollectionTarget::GridRowChevron { owner, .. }
        | CollectionTarget::GridEditor { owner } => Some(owner),
    }
}

fn vk_to_key(vk: u16) -> Option<SceneKey> {
    match vk {
        VK_TAB => Some(SceneKey::Tab),
        VK_RETURN => Some(SceneKey::Enter),
        VK_ESCAPE => Some(SceneKey::Escape),
        VK_SPACE => Some(SceneKey::Space),
        VK_BACK => Some(SceneKey::Backspace),
        VK_DELETE => Some(SceneKey::Delete),
        VK_LEFT => Some(SceneKey::ArrowLeft),
        VK_RIGHT => Some(SceneKey::ArrowRight),
        VK_UP => Some(SceneKey::ArrowUp),
        VK_DOWN => Some(SceneKey::ArrowDown),
        VK_HOME => Some(SceneKey::Home),
        VK_END => Some(SceneKey::End),
        VK_PRIOR => Some(SceneKey::PageUp),
        VK_NEXT => Some(SceneKey::PageDown),
        VK_OEM_PLUS | VK_ADD => Some(SceneKey::Character("+".to_owned())),
        VK_OEM_MINUS | VK_SUBTRACT => Some(SceneKey::Character("-".to_owned())),
        VK_F1..=VK_F12 => Some(SceneKey::Named(format!("F{}", vk - VK_F1 + 1))),
        VK_APPS => Some(SceneKey::Named("ContextMenu".to_owned())),
        // ASCII letters (`A`..=`Z`) and digits (`0`..=`9`) for shortcuts like Ctrl+A.
        0x30..=0x39 => Some(SceneKey::Character(((vk as u8) as char).to_string())),
        0x41..=0x5A => Some(SceneKey::Character(
            ((vk as u8).to_ascii_lowercase() as char).to_string(),
        )),
        _ => None,
    }
}

fn apply_cursor(cursor: CursorKind) {
    let id = match cursor {
        CursorKind::Default => IDC_ARROW,
        CursorKind::Pointer => IDC_HAND,
        CursorKind::Text => IDC_IBEAM,
        CursorKind::EwResize => IDC_SIZEWE,
        CursorKind::NsResize => IDC_SIZENS,
    };
    // SAFETY: Standard system cursor resource IDs.
    unsafe {
        let hcursor = LoadCursorW(null_mut(), id);
        if !hcursor.is_null() {
            SetCursor(hcursor);
        }
    }
}

fn first_focusable_in_subtree(scene: &Scene, node_id: NodeId) -> Option<NodeId> {
    let node = scene.node(node_id)?;
    if !node.is_enabled() {
        return None;
    }
    if node.is_focus_eligible() {
        return Some(node_id);
    }
    for &cid in &node.children {
        if let Some(found) = first_focusable_in_subtree(scene, cid) {
            return Some(found);
        }
    }
    None
}

fn collect_focusable_landmarks(scene: &Scene, node_id: NodeId, out: &mut Vec<(NodeId, NodeId)>) {
    let Some(node) = scene.node(node_id) else {
        return;
    };
    if !node.is_enabled() {
        return;
    }
    if node.a11y.landmark
        && let Some(first_focusable) = first_focusable_in_subtree(scene, node_id)
    {
        out.push((node_id, first_focusable));
    }
    for &cid in &node.children {
        collect_focusable_landmarks(scene, cid, out);
    }
}

pub(super) fn parse_density_attr(value: Option<&str>) -> Option<Density> {
    match value.map(str::trim) {
        Some(v) if v.eq_ignore_ascii_case("compact") => Some(Density::Compact),
        Some(v) if v.eq_ignore_ascii_case("standard") => Some(Density::Standard),
        Some(v) if v.eq_ignore_ascii_case("comfortable") => Some(Density::Comfortable),
        _ => None,
    }
}

fn is_color_attr(key: &str) -> bool {
    matches!(
        key,
        "fill"
            | "border-color"
            | "color"
            | "stroke-color"
            | "hover-fill"
            | "pressed-fill"
            | "disabled-fill"
            | "focus-fill"
            | "hover-border-color"
            | "pressed-border-color"
            | "disabled-border-color"
            | "focus-border-color"
            | "hover-color"
            | "pressed-color"
            | "disabled-color"
            | "focus-color"
            | "selection-color"
            | "caret-color"
            | "placeholder-color"
            | "text-edit-selection"
            | "text-edit-caret"
            | "text-edit-placeholder-color"
            | "layer-fill"
            | "layer-stroke"
            | "layer-hover-fill"
            | "layer-hover-stroke"
            | "canvas-brush-style"
            | "canvas-scale-bar-style"
            | "canvas-focus-ring"
    )
}

fn is_token_color_attr(key: &str, value: &str) -> bool {
    is_color_attr(key) && tokens::has_color_token(value)
}

fn is_metric_attr(key: &str) -> bool {
    matches!(
        key,
        "layout-w"
            | "layout-h"
            | "layout-min-w"
            | "layout-min-h"
            | "layout-max-w"
            | "layout-max-h"
            | "layout-gap"
            | "layout-row-gap"
            | "layout-col-gap"
            | "layout-pad"
            | "layout-margin"
            | "font-size"
            | "text-line-height"
    )
}

pub(super) fn is_token_metric_attr(key: &str, value: &str) -> bool {
    is_metric_attr(key) && value.contains('@')
}

pub(super) fn is_semantic_attr(key: &str, value: &str) -> bool {
    key == "text-style"
        || key == "text-tone"
        || key == "density"
        || is_token_color_attr(key, value)
        || is_token_metric_attr(key, value)
}

pub(super) fn has_non_empty(attrs: &BTreeMap<String, String>, key: &str) -> bool {
    attrs.get(key).is_some_and(|v| !v.trim().is_empty())
}

fn format_metric_dip(v: f32) -> String {
    if v.fract().abs() < f32::EPSILON {
        format!("{}", v as i32)
    } else {
        format!("{v}")
    }
}

pub(super) fn resolve_attr_value<'a>(
    tokens: &SceneTokens,
    density: Density,
    key: &str,
    value: &'a str,
) -> std::borrow::Cow<'a, str> {
    if is_color_attr(key) && tokens::has_color_token(value) {
        return std::borrow::Cow::Owned(tokens.resolve_color_attr(value));
    }
    if is_metric_attr(key) && value.contains('@') {
        if value.contains(',') {
            let mut out = String::with_capacity(value.len());
            for (idx, part) in value.split(',').enumerate() {
                if idx > 0 {
                    out.push(',');
                }
                let trimmed = part.trim();
                if trimmed.starts_with('@') {
                    if let Some(dip) = tokens::resolve_metric_for(density, trimmed) {
                        out.push_str(&format_metric_dip(dip));
                    }
                } else {
                    out.push_str(trimmed);
                }
            }
            return std::borrow::Cow::Owned(out);
        }
        return std::borrow::Cow::Owned(
            tokens::resolve_metric_for(density, value)
                .map(format_metric_dip)
                .unwrap_or_default(),
        );
    }
    std::borrow::Cow::Borrowed(value)
}

pub(super) fn apply_text_shortcuts(
    scene: &mut Scene,
    tokens: &SceneTokens,
    density: Density,
    id: NodeId,
    attrs: &BTreeMap<String, String>,
) {
    if let Some(style_name) = attrs.get("text-style")
        && let Some(preset) = tokens.resolve_text_style_for(density, style_name)
    {
        if !has_non_empty(attrs, "font-family") {
            scene.set_attr(id, "font-family", preset.font_family);
        }
        if !has_non_empty(attrs, "font-size") {
            scene.set_attr(id, "font-size", &preset.font_size.to_string());
        }
        if !has_non_empty(attrs, "font-weight") {
            scene.set_attr(id, "font-weight", &preset.font_weight.to_string());
        }
        if !has_non_empty(attrs, "text-line-height") {
            match preset.line_height {
                Some(lh) => scene.set_attr(id, "text-line-height", &lh.to_string()),
                None => scene.set_attr(id, "text-line-height", ""),
            }
        }
    }
    if let Some(tone_name) = attrs.get("text-tone")
        && !has_non_empty(attrs, "color")
        && let Some(hex) = tokens.resolve_text_tone(tone_name)
    {
        scene.set_attr(id, "color", &hex);
    }
}

fn default_attr_value(key: &str) -> &'static str {
    match key {
        "layout-dir" => "column",
        "layout-gap" | "layout-pad" | "layout-margin" | "layout-grow" | "layout-stack-below"
        | "border-width" | "radius" | "stroke-width" => "0",
        "layout-wrap" => "nowrap",
        "layout-align" => "stretch",
        "layout-justify" => "start",
        "layout-shrink" | "opacity" | "scale" => "1",
        "layout-w" | "layout-h" | "layout-min-w" | "layout-min-h" | "layout-max-w"
        | "layout-max-h" => "auto",
        "layout-pos" => "relative",
        "layout-inset" => ",,,",
        "clip" | "multiline" | "edit-multiline" | "read-only" | "edit-read-only" | "focusable"
        | "text-tabular" | "a11y-disabled" | "a11y-read-only" | "a11y-invalid"
        | "a11y-landmark" | "a11y-required" => "false",
        "enabled" | "edit-enabled" => "true",
        "cursor" => "default",
        "capture-pointer" => "none",
        "a11y-live" => "off",
        "a11y-selected" => "",
        "text-align" => "start",
        "text-wrap" => "wrap",
        "scroll-axis" => "y",
        "scrollbar-mode" => "overlay",
        "virtual-window-start" => "0",
        "virtual-overscan" => "6",
        "layout-sticky" => "none",
        "drag-channel" => "default",
        "drag-threshold" => "4",
        "drag-axis" => "both",
        "drag-ghost" => "clone",
        "drop-modes" => "before,after",
        "drop-axis" => "auto",
        "image-fit" => "contain",
        "input-mode" | "edit-input-mode" => "plain",
        "font-size" => "14",
        "font-weight" => "400",
        _ => "",
    }
}

#[cfg(test)]
mod token_engine_tests {
    use std::ptr::null_mut;

    use host_scene::{NodeId, PointerButton, parse_color};

    use crate::wire::Tree;
    use crate::wire_builder::Commands;

    use super::system_facts::{ContrastPalette, Rgba};
    use super::tokens::DEFAULT_WINUI_ACCENT;
    use super::{CollectionWidget, SceneHost};

    fn aquatic_hc() -> ContrastPalette {
        ContrastPalette {
            window: Rgba::rgb(0x20, 0x20, 0x20),
            window_text: Rgba::rgb(0xFF, 0xFF, 0xFF),
            highlight: Rgba::rgb(0x8E, 0xE3, 0xF0),
            highlight_text: Rgba::rgb(0x26, 0x3B, 0x50),
            button: Rgba::rgb(0x20, 0x20, 0x20),
            button_text: Rgba::rgb(0xFF, 0xFF, 0xFF),
            hotlight: Rgba::rgb(0x75, 0xE9, 0xFC),
            gray_text: Rgba::rgb(0xA6, 0xA6, 0xA6),
        }
    }

    #[test]
    fn scene_host_resolves_semantic_tokens_text_shortcuts_and_live_appearance_with_zero_roc_turns()
    {
        let mut tree = Tree::new();
        let mut cmd = Commands::new();
        cmd.element(1, 0, 0, "prim-box");
        cmd.attr(1, "layout-dir", Some("column"));
        cmd.attr(1, "layout-w", Some("300"));
        cmd.attr(1, "layout-h", Some("200"));
        cmd.attr(1, "fill", Some("@bg.solid"));

        // Interactive tokenized button
        cmd.element(2, 1, 0, "prim-box");
        cmd.attr(2, "layout-w", Some("120"));
        cmd.attr(2, "layout-h", Some("32"));
        cmd.attr(2, "capture-pointer", Some("on-press"));
        cmd.attr(2, "fill", Some("@control.default"));
        cmd.attr(2, "hover-fill", Some("@control.secondary"));
        cmd.attr(2, "pressed-fill", Some("@control.tertiary"));
        cmd.attr(2, "disabled-fill", Some("@control.disabled"));
        cmd.attr(2, "border-color", Some("@stroke.control.default"));
        cmd.attr(2, "focus-border-color", Some("@stroke.focus.outer"));

        // Semantic text-style + text-tone label inside button
        cmd.element(3, 2, 0, "prim-text");
        cmd.attr(3, "text-style", Some("body-strong"));
        cmd.attr(3, "text-tone", Some("primary"));
        cmd.attr(3, "pressed-color", Some("@text.secondary"));
        cmd.attr(3, "disabled-color", Some("@text.disabled"));
        cmd.text(4, 3, 0, "Save");

        // Text-edit with semantic token colors
        cmd.element(5, 1, 0, "prim-text-edit");
        cmd.attr(5, "layout-w", Some("200"));
        cmd.attr(5, "layout-h", Some("32"));
        cmd.attr(5, "fill", Some("@field.rest.fill"));
        cmd.attr(5, "focus-fill", Some("@field.focused.fill"));
        cmd.attr(5, "text-edit-selection", Some("@field.selection"));
        cmd.attr(5, "text-edit-caret", Some("@field.caret"));
        cmd.attr(5, "text-edit-placeholder-color", Some("@field.placeholder"));

        // Explicit color override beats text-tone, explicit font-size beats text-style
        cmd.element(6, 1, 0, "prim-text");
        cmd.attr(6, "text-style", Some("title"));
        cmd.attr(6, "text-tone", Some("secondary"));
        cmd.attr(6, "color", Some("#123456FF"));
        cmd.attr(6, "font-size", Some("22"));
        cmd.text(7, 6, 0, "Custom");

        // Non-tokenized box (must not be tracked in tokenized_nodes)
        cmd.element(8, 1, 0, "prim-box");
        cmd.attr(8, "fill", Some("#AABBCCFF"));

        cmd.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let btn_id = NodeId(tree.key(2).unwrap() as u64);
        let label_id = NodeId(tree.key(3).unwrap() as u64);
        let edit_id = NodeId(tree.key(5).unwrap() as u64);
        let custom_id = NodeId(tree.key(6).unwrap() as u64);
        let static_id = NodeId(tree.key(8).unwrap() as u64);
        let root_id = NodeId(root_key as u64);

        let mut host = SceneHost::new(null_mut(), false, "Token Engine Test");
        host.sync_wire_tree(&tree, root_key).unwrap();
        host.scene_mut().layout(300.0, 200.0, 1.0);

        // Only nodes with `@token` / `text-style` / `text-tone` are tracked.
        assert!(host.tokenized_nodes.contains(&root_id));
        assert!(host.tokenized_nodes.contains(&btn_id));
        assert!(host.tokenized_nodes.contains(&label_id));
        assert!(host.tokenized_nodes.contains(&edit_id));
        assert!(host.tokenized_nodes.contains(&custom_id));
        assert!(!host.tokenized_nodes.contains(&static_id));

        // Light mode assertions
        assert_eq!(
            host.scene().node(root_id).unwrap().paint_props.fill,
            parse_color("#F3F3F3FF")
        );
        assert_eq!(
            host.scene().node(btn_id).unwrap().effective_fill(),
            parse_color("#FFFFFFB3")
        );
        let label = host.scene().node(label_id).unwrap();
        assert_eq!(label.text_props.font_family, "Segoe UI Variable Text");
        assert_eq!(label.text_props.font_size, 14.0);
        assert_eq!(label.text_props.font_weight, 600);
        assert_eq!(label.text_props.line_height, Some(20.0));
        assert_eq!(
            label.effective_text_color(),
            parse_color("#000000E4").unwrap()
        );

        // Explicit color + font-size overrides win over text-tone / text-style.
        let custom = host.scene().node(custom_id).unwrap();
        assert_eq!(custom.text_props.font_family, "Segoe UI Variable Display");
        assert_eq!(custom.text_props.font_size, 22.0);
        assert_eq!(custom.text_props.font_weight, 600);
        assert_eq!(custom.text_props.color, parse_color("#123456FF").unwrap());

        // Text-edit semantic tokens resolved cleanly.
        let edit = host.scene().node(edit_id).unwrap();
        assert_eq!(
            edit.text_edit_props.selection_color,
            parse_color("#0078D4FF").unwrap()
        );
        assert_eq!(
            edit.text_edit_props.caret_color,
            parse_color("#000000E4").unwrap()
        );
        assert_eq!(
            edit.text_edit_props.placeholder_color,
            parse_color("#0000009E").unwrap()
        );

        // Hover & press update visuals natively with ZERO wire sync!
        host.scene_mut()
            .pointer_move(20.0, 10.0, PointerButton::None);
        assert_eq!(
            host.scene().node(btn_id).unwrap().effective_fill(),
            parse_color("#F9F9F980")
        );
        host.scene_mut()
            .pointer_down(20.0, 10.0, PointerButton::Primary);
        assert_eq!(
            host.scene().node(btn_id).unwrap().effective_fill(),
            parse_color("#F9F9F94D")
        );
        assert_eq!(
            host.scene().node(label_id).unwrap().effective_text_color(),
            parse_color("#0000009E").unwrap()
        );
        host.scene_mut()
            .pointer_up(20.0, 10.0, PointerButton::Primary);
        host.scene_mut().pointer_leave();

        // Live appearance switch to Dark + custom font with ZERO wire sync / ZERO Roc turns!
        host.set_appearance(
            true,
            [
                DEFAULT_WINUI_ACCENT.r,
                DEFAULT_WINUI_ACCENT.g,
                DEFAULT_WINUI_ACCENT.b,
            ],
            Some("Inter"),
            None,
        );
        assert_eq!(
            host.scene().node(root_id).unwrap().paint_props.fill,
            parse_color("#202020FF")
        );
        assert_eq!(
            host.scene().node(btn_id).unwrap().effective_fill(),
            parse_color("#FFFFFF0F")
        );
        let label_dark = host.scene().node(label_id).unwrap();
        assert_eq!(label_dark.text_props.font_family, "Inter");
        assert_eq!(
            label_dark.effective_text_color(),
            parse_color("#FFFFFFFF").unwrap()
        );
        assert_eq!(
            host.scene().node(edit_id).unwrap().paint_props.focus_fill,
            parse_color("#1E1E1EB3")
        );
        // Untokenized node stays unchanged.
        assert_eq!(
            host.scene().node(static_id).unwrap().paint_props.fill,
            parse_color("#AABBCCFF")
        );

        // Live switch to High Contrast with ZERO wire sync!
        let hc = aquatic_hc();
        host.set_appearance(true, [0, 0x78, 0xD4], None, Some(hc));
        assert_eq!(
            host.scene().node(root_id).unwrap().paint_props.fill,
            parse_color("#202020FF")
        );
        assert_eq!(
            host.scene().node(btn_id).unwrap().paint_props.hover_fill,
            parse_color("#263B50FF")
        );
        assert_eq!(
            host.scene()
                .node(label_id)
                .unwrap()
                .text_props
                .disabled_color,
            parse_color("#A6A6A6FF")
        );
    }

    #[test]
    fn host_widgets_derive_default_palettes_from_scene_tokens_and_update_live() {
        let mut tree = Tree::new();
        let mut cmd = Commands::new();
        cmd.element(1, 0, 0, "prim-box");
        cmd.attr(1, "layout-dir", Some("column"));
        cmd.attr(1, "layout-w", Some("600"));
        cmd.attr(1, "layout-h", Some("600"));

        // 1. ListView with NO collection-theme carrier
        cmd.element(2, 1, 0, "prim-box");
        cmd.attr(2, "spec-kind", Some("list-view"));
        cmd.attr(2, "lv-columns", Some("name,fill,80,start,default,Name"));
        cmd.element(3, 2, 0, "ui-list-row");
        cmd.attr(3, "key", Some("r1"));
        cmd.element(4, 3, 0, "ui-list-cell");
        cmd.text(5, 4, 0, "Alpha");

        // 2. TreeView with NO collection-theme carrier
        cmd.element(6, 1, 0, "prim-box");
        cmd.attr(6, "spec-kind", Some("tree-view"));
        cmd.element(7, 6, 0, "ui-tree-node");
        cmd.attr(7, "key", Some("n1"));
        cmd.attr(7, "label", Some("Root"));

        // 3. DataGrid with NO grid-theme carrier
        cmd.element(8, 1, 0, "prim-box");
        cmd.attr(8, "spec-kind", Some("data-grid"));
        cmd.attr(
            8,
            "dg-columns",
            Some("col1\u{001F}120\u{001F}start\u{001F}false"),
        );
        cmd.element(9, 8, 0, "ui-grid-row");
        cmd.attr(9, "key", Some("g1"));
        cmd.element(10, 9, 0, "ui-grid-cell");
        cmd.attr(10, "value", Some("42"));

        // 4. ComboBox with NO choice-theme carrier
        cmd.element(11, 1, 0, "prim-box");
        cmd.attr(11, "spec-kind", Some("combo-box"));
        cmd.attr(11, "selected", Some("a"));
        cmd.element(12, 11, 0, "ui-choice");
        cmd.attr(12, "key", Some("a"));
        cmd.attr(12, "label", Some("Option A"));

        // 5. SplitPane with NO split-theme carrier
        cmd.element(13, 1, 0, "prim-box");
        cmd.attr(13, "spec-kind", Some("split-pane"));
        cmd.element(14, 13, 0, "prim-box");
        cmd.element(15, 13, 0, "prim-box");

        // 6. ListView WITH explicit collection-theme carrier (must stay honored!)
        cmd.element(16, 1, 0, "prim-box");
        cmd.attr(16, "spec-kind", Some("list-view"));
        cmd.attr(16, "lv-columns", Some("name,fill,80,start,default,Name"));
        cmd.element(17, 16, 0, "prim-box");
        cmd.attr(17, "spec-kind", Some("collection-theme"));
        cmd.attr(17, "lv-bg", Some("#112233FF"));

        cmd.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let lv_id = NodeId(tree.key(2).unwrap() as u64);
        let tv_id = NodeId(tree.key(6).unwrap() as u64);
        let dg_id = NodeId(tree.key(8).unwrap() as u64);
        let cb_id = NodeId(tree.key(11).unwrap() as u64);
        let sp_id = NodeId(tree.key(13).unwrap() as u64);
        let lv_explicit_id = NodeId(tree.key(16).unwrap() as u64);

        let mut host = SceneHost::new(null_mut(), false, "Widget Token Palette Test");
        host.sync_wire_tree(&tree, root_key).unwrap();

        // Initially Light defaults
        if let Some(CollectionWidget::ListView(lv)) = host.collections.get(&lv_id) {
            assert!(lv.uses_host_tokens);
            assert_eq!(lv.palette.bg, "#FFFFFFB3");
            assert_eq!(lv.palette.pill, "#005FB8FF");
        } else {
            panic!("expected ListView");
        }
        if let Some(CollectionWidget::ListView(lv)) = host.collections.get(&lv_explicit_id) {
            assert!(!lv.uses_host_tokens);
            assert_eq!(lv.palette.bg, "#112233FF");
        } else {
            panic!("expected explicit ListView");
        }

        // Switch SceneHost to Dark mode live (0 Roc turns!)
        host.set_appearance(true, [0x00, 0x78, 0xD4], None, None);

        if let Some(CollectionWidget::ListView(lv)) = host.collections.get(&lv_id) {
            assert_eq!(lv.palette.bg, "#FFFFFF0D");
            assert_eq!(lv.palette.pill, "#60CDFFFF");
        } else {
            panic!("expected ListView");
        }
        if let Some(CollectionWidget::TreeView(tv)) = host.collections.get(&tv_id) {
            assert_eq!(tv.palette.pill, "#60CDFFFF");
            assert_eq!(tv.palette.text, "#FFFFFFFF");
        } else {
            panic!("expected TreeView");
        }
        if let Some(CollectionWidget::DataGrid(dg)) = host.collections.get(&dg_id) {
            assert_eq!(dg.palette.editor_bg, "#1E1E1EB3");
            assert_eq!(dg.palette.cell_focus_border, "#60CDFFFF");
        } else {
            panic!("expected DataGrid");
        }
        let cb = host.choices.get(&cb_id).expect("expected ComboBox");
        assert_eq!(cb.palette.fill, "#FFFFFF0F");
        assert_eq!(cb.palette.popup_fill, "#2C2C2CFF");
        assert_eq!(cb.palette.accent_pill, "#60CDFFFF");

        let sp = host.split_panes.get(&sp_id).expect("expected SplitPane");
        assert_eq!(sp.palette.hover, "#FFFFFF0B");
        assert_eq!(sp.palette.grip, "#FFFFFF8B");

        // Explicit theme carrier ListView remains untouched!
        if let Some(CollectionWidget::ListView(lv)) = host.collections.get(&lv_explicit_id) {
            assert_eq!(lv.palette.bg, "#112233FF");
        }
    }

    #[test]
    fn overlay_bridge_inherits_dark_default_when_no_theme_carrier_present() {
        let mut tree = Tree::new();
        let mut cmd = Commands::new();
        cmd.element(1, 0, 0, "prim-box");
        cmd.attr(1, "overlay-kind", Some("menu"));
        cmd.attr(1, "overlay-open", Some("true"));
        cmd.apply(&mut tree).unwrap();

        let key = tree.key(1).unwrap();
        let light_spec = super::overlay::bridge::parse_overlay_spec_with_default(&tree, key, false)
            .expect("light spec");
        assert!(!light_spec.dark);

        let dark_spec = super::overlay::bridge::parse_overlay_spec_with_default(&tree, key, true)
            .expect("dark spec");
        assert!(dark_spec.dark);

        // Explicit `overlay-dark="false"` still wins over default_dark = true.
        let mut override_cmd = Commands::new();
        override_cmd.attr(1, "overlay-dark", Some("false"));
        override_cmd.apply(&mut tree).unwrap();
        let overridden = super::overlay::bridge::parse_overlay_spec_with_default(&tree, key, true)
            .expect("overridden spec");
        assert!(!overridden.dark);
    }

    #[test]
    fn split_pane_in_1120x700_vstack_fills_full_width_and_toolbar_has_zero_overlap() {
        // Reproduce CleanView's exact layout: root prim-scroll -> padded vstack (align: start)
        // -> uncontrolled split-pane (initial_primary=276, min_primary=210, min_secondary=480)
        // -> secondary pane containing an action_bar hstack with [flex(1, toolbar[3 btns]), fixed(220) search_box].
        let mut tree = Tree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-scroll")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-align", Some("stretch"))
            .attr(1, "layout-w", Some("100%"))
            .attr(1, "layout-h", Some("100%"));
        c.element(2, 1, 0, "prim-box")
            .attr(2, "layout-dir", Some("column"))
            .attr(2, "layout-align", Some("start"))
            .attr(2, "layout-fill-w", Some("true"))
            .attr(2, "layout-pad", Some("12,16,12,16"))
            .attr(2, "layout-gap", Some("8"));
        c.element(3, 2, 0, "prim-box")
            .attr(3, "spec-kind", Some("split-pane"))
            .attr(3, "layout-dir", Some("row"))
            .attr(3, "layout-align", Some("stretch"))
            .attr(3, "layout-fill-w", Some("true"))
            .attr(3, "layout-grow", Some("1"))
            .attr(3, "layout-min-w", Some("0"))
            .attr(3, "layout-min-h", Some("0"))
            .attr(3, "split-orientation", Some("horizontal"))
            .attr(3, "split-initial-primary", Some("276"))
            .attr(3, "split-min-primary", Some("210"))
            .attr(3, "split-min-secondary", Some("480"))
            .attr(3, "split-height", Some("fill"));
        // Primary pane
        c.element(4, 3, 0, "prim-box")
            .attr(4, "layout-dir", Some("column"))
            .attr(4, "layout-align", Some("stretch"))
            .attr(4, "clip", Some("true"));
        // Secondary pane
        c.element(5, 3, 0, "prim-box")
            .attr(5, "layout-dir", Some("column"))
            .attr(5, "layout-align", Some("stretch"))
            .attr(5, "clip", Some("true"));
        // Action bar inside secondary pane
        c.element(6, 5, 0, "prim-box")
            .attr(6, "layout-dir", Some("row"))
            .attr(6, "layout-align", Some("end"))
            .attr(6, "layout-fill-w", Some("true"))
            .attr(6, "layout-gap", Some("8"));
        // flex(1, toolbar)
        c.element(7, 6, 0, "prim-box")
            .attr(7, "layout-dir", Some("column"))
            .attr(7, "layout-align", Some("stretch"))
            .attr(7, "layout-fill-w", Some("true"))
            .attr(7, "layout-grow", Some("1"))
            .attr(7, "layout-min-w", Some("0"))
            .attr(7, "layout-min-h", Some("0"));
        c.element(8, 7, 0, "prim-box")
            .attr(8, "spec-kind", Some("toolbar"))
            .attr(8, "layout-dir", Some("row"))
            .attr(8, "layout-align", Some("center"))
            .attr(8, "layout-fill-w", Some("true"))
            .attr(8, "layout-gap", Some("4"))
            .attr(8, "layout-pad", Some("4"))
            .attr(8, "layout-min-w", Some("0"))
            .attr(8, "layout-min-h", Some("40"))
            .attr(8, "layout-wrap", Some("wrap"));
        // Three toolbar buttons totaling ~420 DIP
        for (idx, w) in [(9u32, "165"), (10u32, "170"), (11u32, "85")] {
            c.element(idx, 8, 0, "prim-box")
                .attr(idx, "layout-w", Some(w))
                .attr(idx, "layout-h", Some("32"))
                .attr(idx, "layout-shrink", Some("0"));
        }
        // Fixed(220) search box sibling
        c.element(12, 6, 0, "prim-box")
            .attr(12, "layout-dir", Some("column"))
            .attr(12, "layout-w", Some("220"))
            .attr(12, "layout-h", Some("32"))
            .attr(12, "layout-shrink", Some("0"));
        c.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let split_id = NodeId(tree.key(3).unwrap() as u64);
        let primary_id = NodeId(tree.key(4).unwrap() as u64);
        let secondary_id = NodeId(tree.key(5).unwrap() as u64);
        let action_bar_id = NodeId(tree.key(6).unwrap() as u64);
        let last_btn_id = NodeId(tree.key(11).unwrap() as u64);
        let search_box_id = NodeId(tree.key(12).unwrap() as u64);

        let mut host = SceneHost::new(null_mut(), false, "SplitPaneWidthTest");
        host.sync_wire_tree(&tree, root_key).unwrap();
        host.layout_scene_with_splits(1120.0, 700.0, 1.0);

        let split_rect = host.scene.node(split_id).unwrap().abs_rect;
        let primary_rect = host.scene.node(primary_id).unwrap().abs_rect;
        let secondary_rect = host.scene.node(secondary_id).unwrap().abs_rect;
        let bar_rect = host.scene.node(action_bar_id).unwrap().abs_rect;
        let last_btn_rect = host.scene.node(last_btn_id).unwrap().abs_rect;
        let search_rect = host.scene.node(search_box_id).unwrap().abs_rect;

        // SplitPane stretches to 100% of padded vstack width (1120 - 32 = 1088),
        // with secondary filling 1088 - 276 - 16 = 796 DIP (zero 30% dead space!).
        assert_eq!(split_rect.width(), 1088.0);
        assert_eq!(primary_rect.width(), 276.0);
        assert_eq!(secondary_rect.width(), 796.0);
        assert_eq!(secondary_rect.x1, split_rect.x1);
        assert_eq!(bar_rect.width(), 796.0);
        assert_eq!(search_rect.width(), 220.0);
        assert_eq!(search_rect.x1, secondary_rect.x1);
        assert!(
            last_btn_rect.x1 <= search_rect.x0 - 8.0 + 0.5,
            "toolbar button overlapped search box: btn.x1={} search.x0={}",
            last_btn_rect.x1,
            search_rect.x0
        );
    }

    #[test]
    fn root_scroll_with_bottom_inset_strictly_clips_rendered_pixels_above_status_bar() {
        let mut tree = Tree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-scroll")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-align", Some("stretch"))
            .attr(1, "layout-w", Some("100%"))
            .attr(1, "layout-h", Some("100%"));
        // Tall bright-red card taller than the 200px window (300px tall).
        c.element(2, 1, 0, "prim-box")
            .attr(2, "layout-w", Some("100%"))
            .attr(2, "layout-h", Some("300"))
            .attr(2, "fill", Some("#FF0000FF"));
        c.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let root_id = NodeId(root_key as u64);

        let mut host = SceneHost::new(null_mut(), false, "BottomInsetClipTest");
        host.set_bottom_inset_px(24);
        // COLORREF 0x00FF0000 -> R=0, G=0, B=255 (pure blue backdrop for inset band).
        host.set_backdrop_colorref(0x00FF_0000);
        host.sync_wire_tree(&tree, root_key).unwrap();

        let (w, h, bgra) = host.capture_bgra(400, 200).unwrap();
        assert_eq!((w, h), (400, 200));
        assert_eq!(host.scene.node(root_id).unwrap().abs_rect.height(), 176.0);
        assert_eq!(host.scene.node(root_id).unwrap().content_h, 300.0);

        let px = |x: u32, y: u32| -> [u8; 4] {
            let idx = ((y * w + x) * 4) as usize;
            [bgra[idx], bgra[idx + 1], bgra[idx + 2], bgra[idx + 3]]
        };
        // Above status bar (y = 170 < 176): red card renders cleanly (BGRA = [0, 0, 255, 255]).
        assert_eq!(px(200, 170), [0, 0, 255, 255]);
        // Inside 24px bottom status bar inset (y = 180 >= 176): strictly clipped to backdrop blue!
        assert_eq!(px(200, 180), [255, 0, 0, 255]);
        assert_eq!(px(200, 199), [255, 0, 0, 255]);
    }

    #[test]
    fn fluent_icon_pua_glyphs_do_not_trigger_extended_cjk_emoji_fonts() {
        assert!(!super::fonts::needs_extended_fonts("Activate License"));
        assert!(!super::fonts::needs_extended_fonts(
            "Search \u{E721} Sort \u{E70D} \u{E70E} \u{E73E}"
        ));
        assert!(super::fonts::needs_extended_fonts("Freight 貨物"));
        assert!(super::fonts::needs_extended_fonts("Status 🚀"));
    }

    #[test]
    fn live_uia_combobox_expand_collapse_and_treegrid_toggle_actions() {
        let _uia_guard = super::a11y::lock_live_uia_test();
        use std::ffi::c_void;
        use std::ptr::{null, null_mut};
        use std::sync::{Arc, Mutex, mpsc};
        use std::time::{Duration, Instant};

        use windows::Win32::Foundation::HWND as WinRsHwnd;
        use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
        use windows::Win32::System::Variant::VARIANT;
        use windows::Win32::UI::Accessibility::{
            CUIAutomation, ExpandCollapseState_Collapsed, ExpandCollapseState_Expanded,
            IUIAutomation, IUIAutomationElement, IUIAutomationExpandCollapsePattern,
            TreeScope_Descendants, UIA_ComboBoxControlTypeId, UIA_ControlTypePropertyId,
            UIA_ExpandCollapsePatternId, UIA_NamePropertyId,
        };
        use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
        use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, MSG,
            PostMessageW, PostQuitMessage, RegisterClassExW, SW_SHOWNOACTIVATE, ShowWindow,
            TranslateMessage, WM_CLOSE, WM_DESTROY, WM_GETOBJECT, WM_PAINT, WNDCLASSEXW,
            WS_CLIPCHILDREN, WS_EX_CONTROLPARENT, WS_OVERLAPPEDWINDOW,
        };
        use windows_sys::core::w;

        use std::cell::RefCell;

        use super::a11y::{A11yShell, handle_wm_getobject_for_hwnd, is_placeholder};
        use super::{SceneHandle, SceneWireEvent, lookup_host};
        use crate::win32::SCENE_A11Y_ACTION;

        const TEST_CLASS: *const u16 = w!("RocSceneHostComboTreeGridUiaTest");

        thread_local! {
            static EVENTS_LOG: RefCell<Option<Arc<Mutex<Vec<SceneWireEvent>>>>> =
                const { RefCell::new(None) };
        }

        unsafe extern "system" fn wndproc(
            hwnd: HWND,
            message: u32,
            wparam: WPARAM,
            lparam: LPARAM,
        ) -> LRESULT {
            if message == WM_GETOBJECT
                && let Some(deferred) = handle_wm_getobject_for_hwnd(hwnd, wparam, lparam)
            {
                return deferred.into_lresult();
            }
            if message == WM_PAINT
                && let Some(host) = lookup_host(hwnd)
            {
                let (a11y, anns) = match host.try_borrow_mut() {
                    Ok(mut h) => {
                        let _ = h.handle_wm_paint();
                        if is_placeholder(hwnd) {
                            (h.sync_a11y(), h.take_pending_announcements())
                        } else {
                            (None, Vec::new())
                        }
                    }
                    Err(_) => (None, Vec::new()),
                };
                if let Some(ev) = a11y {
                    ev.raise();
                }
                A11yShell::raise_pending_announcements(anns);
                return 0;
            }
            if message == SCENE_A11Y_ACTION
                && let Some(host) = lookup_host(hwnd)
            {
                let (a11y, anns, wire) = match host.try_borrow_mut() {
                    Ok(mut h) => {
                        let (_, a11y) = h.handle_message(message, wparam, lparam);
                        (a11y, h.take_pending_announcements(), h.drain_wire_events())
                    }
                    Err(_) => {
                        // SAFETY: Re-post while busy.
                        unsafe { PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0) };
                        return 0;
                    }
                };
                if let Some(ev) = a11y {
                    ev.raise();
                }
                A11yShell::raise_pending_announcements(anns);
                if !wire.is_empty() {
                    EVENTS_LOG.with(|slot| {
                        if let Some(log) = slot.borrow().as_ref()
                            && let Ok(mut g) = log.lock()
                        {
                            g.extend(wire);
                        }
                    });
                }
                return 0;
            }
            if message == WM_CLOSE {
                // SAFETY: Destroy our own test window.
                unsafe { DestroyWindow(hwnd) };
                return 0;
            }
            if message == WM_DESTROY {
                // SAFETY: Exit test UI message loop.
                unsafe { PostQuitMessage(0) };
                return 0;
            }
            // SAFETY: Default window proc.
            unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
        }

        let log: Arc<Mutex<Vec<SceneWireEvent>>> = Arc::new(Mutex::new(Vec::new()));
        let ui_log = Arc::clone(&log);
        let (ready_tx, ready_rx) = mpsc::channel::<(usize, usize)>();

        let ui_thread = std::thread::spawn(move || {
            EVENTS_LOG.with(|slot| *slot.borrow_mut() = Some(ui_log));
            // SAFETY: Create live test window hosting ComboBox + TreeGrid.
            unsafe {
                let instance = GetModuleHandleW(null());
                let wc = WNDCLASSEXW {
                    cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                    lpfnWndProc: Some(wndproc),
                    hInstance: instance,
                    lpszClassName: TEST_CLASS,
                    ..WNDCLASSEXW::default()
                };
                let _ = RegisterClassExW(&wc);
                let hwnd = CreateWindowExW(
                    WS_EX_CONTROLPARENT,
                    TEST_CLASS,
                    w!("Combo & TreeGrid UIA Test"),
                    WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                    80,
                    80,
                    680,
                    480,
                    null_mut(),
                    null_mut(),
                    instance,
                    null(),
                );
                assert!(!hwnd.is_null());

                let mut tree = Tree::new();
                let mut c = Commands::new();
                c.element(1, 0, 0, "prim-box")
                    .attr(1, "layout-dir", Some("column"))
                    .attr(1, "layout-gap", Some("12"))
                    .attr(1, "layout-w", Some("100%"))
                    .attr(1, "layout-h", Some("100%"))
                    // 1. ComboBox
                    .element(2, 1, 0, "prim-box")
                    .attr(2, "spec-kind", Some("combo-box"))
                    .attr(2, "a11y-name", Some("Theme"))
                    .attr(2, "selected", Some("light"))
                    .element(3, 2, 0, "ui-choice")
                    .attr(3, "key", Some("light"))
                    .attr(3, "label", Some("Light"))
                    .element(5, 2, 0, "ui-choice")
                    .attr(5, "key", Some("dark"))
                    .attr(5, "label", Some("Dark"))
                    // 2. TreeGrid
                    .element(10, 1, 0, "prim-box")
                    .attr(10, "spec-kind", Some("data-grid"))
                    .attr(10, "a11y-name", Some("Departments"))
                    .attr(
                        10,
                        "dg-columns",
                        Some("dept\u{001F}160\u{001F}start\u{001F}fixed\u{001F}Department\u{001E}headcount\u{001F}80\u{001F}end\u{001F}fixed\u{001F}Headcount"),
                    )
                    .attr(10, "visible-rows", Some("6"))
                    .element(11, 10, 0, "ui-grid-row")
                    .attr(11, "list-key", Some("eng"))
                    .attr(11, "row-depth", Some("0"))
                    .attr(11, "row-has-children", Some("true"))
                    .attr(11, "row-expanded", Some("false"))
                    .element(12, 11, 0, "ui-grid-cell")
                    .attr(12, "list-key", Some("dept"))
                    .attr(12, "value", Some("Engineering"))
                    .element(14, 11, 0, "ui-grid-cell")
                    .attr(14, "list-key", Some("headcount"))
                    .attr(14, "value", Some("42"))
                    .element(16, 10, 0, "ui-grid-row")
                    .attr(16, "list-key", Some("ops"))
                    .attr(16, "row-depth", Some("0"))
                    .attr(16, "row-has-children", Some("true"))
                    .attr(16, "row-expanded", Some("true"))
                    .element(17, 16, 0, "ui-grid-cell")
                    .attr(17, "list-key", Some("dept"))
                    .attr(17, "value", Some("Operations"))
                    .element(19, 16, 0, "ui-grid-cell")
                    .attr(19, "list-key", Some("headcount"))
                    .attr(19, "value", Some("18"));
                c.apply(&mut tree).expect("apply combo+treegrid tree");

                let root_key = tree.key(1).unwrap();
                let grid_key = tree.key(10).unwrap();
                let handle = SceneHandle::new(hwnd, false, "Combo & TreeGrid UIA Test".to_owned());
                {
                    let mut host = handle.borrow_mut();
                    let _ = host.sync_wire_tree(&tree, root_key).expect("sync");
                    let _ = host.present();
                }

                ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                ready_tx.send((hwnd as usize, grid_key)).unwrap();

                let mut msg = MSG::default();
                while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                    TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
                drop(handle);
            }
            EVENTS_LOG.with(|slot| *slot.borrow_mut() = None);
        });

        let (hwnd_raw, grid_key) = ready_rx
            .recv_timeout(Duration::from_secs(10))
            .expect("UI thread ready");

        let _com = crate::win32::com::Apartment::mta().expect("MTA COM");
        let client_res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe {
            let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                .expect("CUIAutomation");
            let root = uia
                .ElementFromHandle(WinRsHwnd(hwnd_raw as *mut c_void))
                .expect("ElementFromHandle");

            let wait_el = |name: &str, ctrl_type: Option<i32>| -> IUIAutomationElement {
                let deadline = Instant::now() + Duration::from_secs(4);
                loop {
                    let cond = if let Some(ct) = ctrl_type {
                        let nc = uia
                            .CreatePropertyCondition(UIA_NamePropertyId, &VARIANT::from(name))
                            .unwrap();
                        let tc = uia
                            .CreatePropertyCondition(UIA_ControlTypePropertyId, &VARIANT::from(ct))
                            .unwrap();
                        uia.CreateAndCondition(&nc, &tc).unwrap()
                    } else {
                        uia.CreatePropertyCondition(UIA_NamePropertyId, &VARIANT::from(name))
                            .unwrap()
                    };
                    if let Ok(el) = root.FindFirst(TreeScope_Descendants, &cond) {
                        return el;
                    }
                    assert!(
                        Instant::now() < deadline,
                        "timed out finding UIA element {name:?}"
                    );
                    std::thread::sleep(Duration::from_millis(20));
                }
            };

            // 1. ComboBox Expand/Collapse + ControllerFor.
            let combo = wait_el("Theme", Some(UIA_ComboBoxControlTypeId.0));
            let combo_ec: IUIAutomationExpandCollapsePattern = combo
                .GetCurrentPatternAs(UIA_ExpandCollapsePatternId)
                .expect("ComboBox ExpandCollapsePattern");
            assert_eq!(
                combo_ec.CurrentExpandCollapseState().unwrap(),
                ExpandCollapseState_Collapsed
            );
            combo_ec.Expand().expect("ComboBox Expand()");
            let deadline = Instant::now() + Duration::from_secs(4);
            while Instant::now() < deadline {
                if combo_ec.CurrentExpandCollapseState().ok() == Some(ExpandCollapseState_Expanded)
                {
                    break;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            assert_eq!(
                combo_ec.CurrentExpandCollapseState().unwrap(),
                ExpandCollapseState_Expanded,
                "ComboBox Expand() must open popup and report Expanded"
            );
            let controllers = combo.CurrentControllerFor().expect("CurrentControllerFor");
            assert_eq!(
                controllers.Length().expect("ControllerFor.Length"),
                1,
                "Expanded ComboBox must expose popup HWND via ControllerFor"
            );

            combo_ec.Collapse().expect("ComboBox Collapse()");
            let deadline = Instant::now() + Duration::from_secs(4);
            while Instant::now() < deadline {
                if combo_ec.CurrentExpandCollapseState().ok() == Some(ExpandCollapseState_Collapsed)
                {
                    break;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            assert_eq!(
                combo_ec.CurrentExpandCollapseState().unwrap(),
                ExpandCollapseState_Collapsed,
                "ComboBox Collapse() must close popup and report Collapsed"
            );
            let ctrl_after = combo
                .CurrentControllerFor()
                .map(|a| a.Length().unwrap_or(0))
                .unwrap_or(0);
            assert_eq!(ctrl_after, 0, "Collapsed ComboBox must clear ControllerFor");

            // 2. TreeGrid Row Expand & Collapse emit `"toggle"` wire events.
            let eng_row = wait_el("Engineering", None);
            let eng_ec: IUIAutomationExpandCollapsePattern = eng_row
                .GetCurrentPatternAs(UIA_ExpandCollapsePatternId)
                .expect("TreeGrid branch row ExpandCollapsePattern");
            assert_eq!(
                eng_ec.CurrentExpandCollapseState().unwrap(),
                ExpandCollapseState_Collapsed
            );
            eng_ec.Expand().expect("TreeGrid row Expand()");

            let ops_row = wait_el("Operations", None);
            let ops_ec: IUIAutomationExpandCollapsePattern = ops_row
                .GetCurrentPatternAs(UIA_ExpandCollapsePatternId)
                .expect("TreeGrid expanded branch row ExpandCollapsePattern");
            assert_eq!(
                ops_ec.CurrentExpandCollapseState().unwrap(),
                ExpandCollapseState_Expanded
            );
            ops_ec.Collapse().expect("TreeGrid row Collapse()");

            let deadline = Instant::now() + Duration::from_secs(4);
            while Instant::now() < deadline {
                if let Ok(guard) = log.lock() {
                    let saw_eng = guard
                        .iter()
                        .any(|e| e.node == grid_key && e.event == "toggle" && e.payload == "eng");
                    let saw_ops = guard
                        .iter()
                        .any(|e| e.node == grid_key && e.event == "toggle" && e.payload == "ops");
                    if saw_eng && saw_ops {
                        break;
                    }
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            let drained = log.lock().unwrap().clone();
            assert!(
                drained
                    .iter()
                    .any(|e| e.node == grid_key && e.event == "toggle" && e.payload == "eng"),
                "TreeGrid Expand() must emit toggle for 'eng', got {drained:?}"
            );
            assert!(
                drained
                    .iter()
                    .any(|e| e.node == grid_key && e.event == "toggle" && e.payload == "ops"),
                "TreeGrid Collapse() must emit toggle for 'ops', got {drained:?}"
            );
        }));

        // SAFETY: Shut down test window cleanly.
        unsafe { PostMessageW(hwnd_raw as HWND, WM_CLOSE, 0, 0) };
        let _ = ui_thread.join();
        if let Err(payload) = client_res {
            std::panic::resume_unwind(payload);
        }
    }

    #[test]
    fn live_uia_scene_host_100k_datagrid_realize_preserves_runtime_id() {
        let _uia_guard = super::a11y::lock_live_uia_test();
        use std::ffi::c_void;
        use std::ptr::{null, null_mut};
        use std::sync::mpsc;
        use std::time::{Duration, Instant};

        use windows::Win32::Foundation::HWND as WinRsHwnd;
        use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, SAFEARRAY};
        use windows::Win32::System::Ole::{
            SafeArrayAccessData, SafeArrayDestroy, SafeArrayGetLBound, SafeArrayGetUBound,
            SafeArrayUnaccessData,
        };
        use windows::Win32::System::Variant::VARIANT;
        use windows::Win32::UI::Accessibility::{
            CUIAutomation, IUIAutomation, IUIAutomationElement, IUIAutomationGridPattern,
            IUIAutomationItemContainerPattern, IUIAutomationVirtualizedItemPattern,
            TreeScope_Descendants, UIA_ControlTypePropertyId, UIA_DataGridControlTypeId,
            UIA_GridPatternId, UIA_ItemContainerPatternId, UIA_NamePropertyId,
            UIA_VirtualizedItemPatternId,
        };
        use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
        use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, MSG,
            PostMessageW, PostQuitMessage, RegisterClassExW, SW_SHOWNOACTIVATE, ShowWindow,
            TranslateMessage, WM_CLOSE, WM_DESTROY, WM_GETOBJECT, WM_PAINT, WNDCLASSEXW,
            WS_CLIPCHILDREN, WS_EX_CONTROLPARENT, WS_OVERLAPPEDWINDOW,
        };
        use windows_sys::core::w;

        use super::a11y::{A11yShell, handle_wm_getobject_for_hwnd, is_placeholder};
        use super::{SceneHandle, lookup_host};
        use crate::win32::SCENE_A11Y_ACTION;

        const TOTAL_ROWS: usize = 100_000;
        const TARGET_ROW: usize = 75_000;
        const TEST_CLASS: *const u16 = w!("RocSceneHost100kGridUiaTest");

        unsafe extern "system" fn wndproc(
            hwnd: HWND,
            message: u32,
            wparam: WPARAM,
            lparam: LPARAM,
        ) -> LRESULT {
            if message == WM_GETOBJECT
                && let Some(deferred) = handle_wm_getobject_for_hwnd(hwnd, wparam, lparam)
            {
                return deferred.into_lresult();
            }
            if message == WM_PAINT
                && let Some(host) = lookup_host(hwnd)
            {
                let (a11y, anns) = match host.try_borrow_mut() {
                    Ok(mut h) => {
                        let _ = h.handle_wm_paint();
                        if is_placeholder(hwnd) {
                            (h.sync_a11y(), h.take_pending_announcements())
                        } else {
                            (None, Vec::new())
                        }
                    }
                    Err(_) => (None, Vec::new()),
                };
                if let Some(ev) = a11y {
                    ev.raise();
                }
                A11yShell::raise_pending_announcements(anns);
                return 0;
            }
            if message == SCENE_A11Y_ACTION
                && let Some(host) = lookup_host(hwnd)
            {
                let (a11y, anns) = match host.try_borrow_mut() {
                    Ok(mut h) => {
                        let (_, a11y) = h.handle_message(message, wparam, lparam);
                        (a11y, h.take_pending_announcements())
                    }
                    Err(_) => {
                        // SAFETY: Re-post while busy.
                        unsafe { PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0) };
                        return 0;
                    }
                };
                if let Some(ev) = a11y {
                    ev.raise();
                }
                A11yShell::raise_pending_announcements(anns);
                return 0;
            }
            if message == WM_CLOSE {
                // SAFETY: Destroy our own test window.
                unsafe { DestroyWindow(hwnd) };
                return 0;
            }
            if message == WM_DESTROY {
                // SAFETY: Exit test UI message loop.
                unsafe { PostQuitMessage(0) };
                return 0;
            }
            // SAFETY: Default window proc.
            unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
        }

        let read_runtime_id = |el: &IUIAutomationElement| -> Vec<i32> {
            // SAFETY: `GetRuntimeId` returns an owned 1D `VT_I4` SAFEARRAY.
            unsafe {
                let sa: *mut SAFEARRAY = el.GetRuntimeId().expect("GetRuntimeId");
                assert!(!sa.is_null());
                let lb = SafeArrayGetLBound(sa, 1).unwrap();
                let ub = SafeArrayGetUBound(sa, 1).unwrap();
                let count = (ub - lb + 1) as usize;
                let mut data: *mut c_void = null_mut();
                SafeArrayAccessData(sa, &mut data).unwrap();
                let slice = std::slice::from_raw_parts(data.cast::<i32>(), count).to_vec();
                let _ = SafeArrayUnaccessData(sa);
                let _ = SafeArrayDestroy(sa);
                slice
            }
        };

        let (ready_tx, ready_rx) = mpsc::channel::<usize>();
        let ui_thread = std::thread::spawn(move || {
            // SAFETY: Create a live test window hosting a real 100k-row DataGridWidget via SceneHost.
            unsafe {
                let instance = GetModuleHandleW(null());
                let wc = WNDCLASSEXW {
                    cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                    lpfnWndProc: Some(wndproc),
                    hInstance: instance,
                    lpszClassName: TEST_CLASS,
                    ..WNDCLASSEXW::default()
                };
                let _ = RegisterClassExW(&wc);
                let hwnd = CreateWindowExW(
                    WS_EX_CONTROLPARENT,
                    TEST_CLASS,
                    w!("100k Virtual DataGrid SceneHost UIA Test"),
                    WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                    80,
                    80,
                    720,
                    480,
                    null_mut(),
                    null_mut(),
                    instance,
                    null(),
                );
                assert!(!hwnd.is_null());

                let mut tree = Tree::new();
                let mut c = Commands::new();
                c.element(1, 0, 0, "prim-box")
                    .attr(1, "spec-kind", Some("data-grid"))
                    .attr(1, "spec-label", Some("Virtual grid"))
                    .attr(1, "a11y-name", Some("Virtual grid"))
                    .attr(
                        1,
                        "dg-columns",
                        Some("row\u{001F}140\u{001F}start\u{001F}fixed\u{001F}Row\u{001E}code\u{001F}140\u{001F}start\u{001F}fixed\u{001F}Code"),
                    )
                    .attr(1, "visible-rows", Some("12"));
                for i in 0..TOTAL_ROWS {
                    let base = 10 + (i as u32) * 3;
                    c.element(base, 1, 0, "ui-grid-row")
                        .attr(base, "list-key", Some(&format!("r-{i}")))
                        .element(base + 1, base, 0, "ui-grid-cell")
                        .attr(base + 1, "list-key", Some("row"))
                        .attr(base + 1, "value", Some(&format!("Row {i}")))
                        .element(base + 2, base, 0, "ui-grid-cell")
                        .attr(base + 2, "list-key", Some("code"))
                        .attr(base + 2, "value", Some(&format!("VG-{i}")));
                }
                c.apply(&mut tree).expect("apply 100k grid wire tree");

                let root_key = tree.key(1).unwrap();
                let handle = SceneHandle::new(hwnd, false, "100k Virtual Grid".to_owned());
                {
                    let mut host = handle.borrow_mut();
                    let _ = host
                        .sync_wire_tree(&tree, root_key)
                        .expect("sync 100k grid");
                    let _ = host.present();
                }

                ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                ready_tx.send(hwnd as usize).unwrap();

                let mut msg = MSG::default();
                while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                    TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
                drop(handle);
            }
        });

        let hwnd_raw = ready_rx
            .recv_timeout(Duration::from_secs(30))
            .expect("100k grid UI thread ready");

        let _com = crate::win32::com::Apartment::mta().expect("MTA COM");
        let client_res = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe {
            let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                .expect("CUIAutomation");
            let root = uia
                .ElementFromHandle(WinRsHwnd(hwnd_raw as *mut c_void))
                .expect("ElementFromHandle");

            let grid_el = {
                let deadline = Instant::now() + Duration::from_secs(5);
                loop {
                    let nc = uia
                        .CreatePropertyCondition(UIA_NamePropertyId, &VARIANT::from("Virtual grid"))
                        .unwrap();
                    let tc = uia
                        .CreatePropertyCondition(
                            UIA_ControlTypePropertyId,
                            &VARIANT::from(UIA_DataGridControlTypeId.0),
                        )
                        .unwrap();
                    let cond = uia.CreateAndCondition(&nc, &tc).unwrap();
                    if let Ok(el) = root.FindFirst(TreeScope_Descendants, &cond) {
                        break el;
                    }
                    assert!(Instant::now() < deadline, "timed out finding Virtual grid");
                    std::thread::sleep(Duration::from_millis(20));
                }
            };

            let grid_pat: IUIAutomationGridPattern = grid_el
                .GetCurrentPatternAs(UIA_GridPatternId)
                .expect("Virtual grid GridPattern");
            assert_eq!(grid_pat.CurrentRowCount().unwrap(), TOTAL_ROWS as i32);
            assert_eq!(grid_pat.CurrentColumnCount().unwrap(), 2);

            let ic_pat: IUIAutomationItemContainerPattern = grid_el
                .GetCurrentPatternAs(UIA_ItemContainerPatternId)
                .expect("Virtual grid ItemContainerPattern");
            let virtual_row = ic_pat
                .FindItemByProperty(None, UIA_NamePropertyId, &VARIANT::from("Row 75000"))
                .expect("FindItemByProperty(Row 75000)");
            assert!(
                virtual_row.CurrentIsOffscreen().unwrap().as_bool(),
                "unmaterialized Row 75000 must report IsOffscreen == true"
            );
            let virtual_row_rid = read_runtime_id(&virtual_row);

            let virtual_cell = grid_pat
                .GetItem(TARGET_ROW as i32, 1)
                .expect("GetItem(75000, 1) before Realize");
            assert!(virtual_cell.CurrentIsOffscreen().unwrap().as_bool());
            let virtual_cell_rid = read_runtime_id(&virtual_cell);

            let virt_pat: IUIAutomationVirtualizedItemPattern = virtual_row
                .GetCurrentPatternAs(UIA_VirtualizedItemPatternId)
                .expect("VirtualizedItemPattern on Row 75000");
            virt_pat.Realize().expect("Realize(75000)");

            let realized_row = ic_pat
                .FindItemByProperty(None, UIA_NamePropertyId, &VARIANT::from("Row 75000"))
                .expect("FindItemByProperty(Row 75000) after Realize");
            assert_eq!(
                read_runtime_id(&realized_row),
                virtual_row_rid,
                "Row 75000 RuntimeId must match bit-for-bit across VirtualizedItem -> live PlatformNode"
            );

            let realized_cell = grid_pat
                .GetItem(TARGET_ROW as i32, 1)
                .expect("GetItem(75000, 1) after Realize");
            assert_eq!(
                read_runtime_id(&realized_cell),
                virtual_cell_rid,
                "Cell (75000, 1) RuntimeId must match bit-for-bit across VirtualizedItem -> live PlatformNode"
            );
            assert!(
                !realized_cell.CurrentIsOffscreen().unwrap().as_bool(),
                "realized cell (75000, 1) must be on-screen after Realize()"
            );
        }));

        // SAFETY: Shut down test window cleanly.
        unsafe { PostMessageW(hwnd_raw as HWND, WM_CLOSE, 0, 0) };
        let _ = ui_thread.join();
        if let Err(payload) = client_res {
            std::panic::resume_unwind(payload);
        }
    }

    #[test]
    fn scene_host_density_subtree_inheritance_zero_turn_switch_and_canvas_tokens() {
        let mut tree = Tree::new();
        let mut cmd = Commands::new();
        // Root inherits window density (initially Standard)
        cmd.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-w", Some("400"))
            .attr(1, "layout-h", Some("300"));
        // Child A inherits window density with metric tokens + body text-style
        cmd.element(2, 1, 0, "prim-box")
            .attr(2, "layout-h", Some("@size.control-h"))
            .attr(2, "layout-pad", Some("@space.pad-y,@space.pad-x"));
        cmd.element(3, 2, 0, "prim-text")
            .attr(3, "text-style", Some("body"))
            .text(4, 3, 0, "Window density");
        // Subtree B explicitly pinned to Comfortable
        cmd.element(5, 1, 0, "prim-box")
            .attr(5, "density", Some("comfortable"));
        cmd.element(6, 5, 0, "prim-box")
            .attr(6, "density", Some("inherit"))
            .attr(6, "layout-h", Some("@size.control-h"));
        cmd.element(7, 6, 0, "prim-text")
            .attr(7, "text-style", Some("body"))
            .text(8, 7, 0, "Pinned comfortable");
        // Canvas layer with gradient stop tokens + @map stroke
        cmd.element(9, 1, 0, "prim-canvas")
            .attr(9, "canvas-world", Some("0,0,100,100"))
            .attr(
                9,
                "canvas-brush-style",
                Some("@viz.brush.fill;@viz.brush.stroke"),
            );
        cmd.element(10, 9, 0, "prim-layer")
            .attr(10, "layer-kind", Some("rects"))
            .attr(
                10,
                "layer-fill",
                Some("linear(90,@viz.5*0.35@0,@viz.5*0.02@1)"),
            )
            .attr(10, "layer-stroke", Some("@map.land.stroke"));
        cmd.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let box_a = NodeId(tree.key(2).unwrap() as u64);
        let text_a = NodeId(tree.key(3).unwrap() as u64);
        let box_b = NodeId(tree.key(6).unwrap() as u64);
        let text_b = NodeId(tree.key(7).unwrap() as u64);
        let layer_id = NodeId(tree.key(10).unwrap() as u64);

        let mut host = SceneHost::new(null_mut(), false, "Density & Canvas Token Test");
        host.sync_wire_tree(&tree, root_key).unwrap();
        host.scene_mut().layout(400.0, 300.0, 1.0);

        // Initial: window Standard (32 DIP, 14px/20lh body), pinned subtree Comfortable (38 DIP, 14px/22lh body)
        assert_eq!(host.scene().node(box_a).unwrap().abs_rect.height(), 32.0);
        assert_eq!(host.scene().node(box_a).unwrap().layout_props.pad.top, 5.0);
        assert_eq!(
            host.scene().node(box_a).unwrap().layout_props.pad.left,
            12.0
        );
        assert_eq!(
            host.scene().node(text_a).unwrap().text_props.font_size,
            14.0
        );
        assert_eq!(
            host.scene().node(text_a).unwrap().text_props.line_height,
            Some(20.0)
        );
        assert_eq!(host.scene().node(box_b).unwrap().abs_rect.height(), 38.0);
        assert_eq!(
            host.scene().node(text_b).unwrap().text_props.line_height,
            Some(22.0)
        );
        assert!(host.tokenized_nodes.contains(&layer_id));

        // 0-Roc-turn live switch to Dark + Compact via SceneHost::set_tokens
        let mut dark_compact = super::tokens::SceneTokens::default_dark();
        dark_compact.density = super::tokens::Density::Compact;
        host.set_tokens(dark_compact);
        host.scene_mut().layout(400.0, 300.0, 1.0);

        // Inheriting subtree updates to Compact (24 DIP, pad 3/8, 13px/18lh body)
        assert_eq!(host.scene().node(box_a).unwrap().abs_rect.height(), 24.0);
        assert_eq!(host.scene().node(box_a).unwrap().layout_props.pad.top, 3.0);
        assert_eq!(host.scene().node(box_a).unwrap().layout_props.pad.left, 8.0);
        assert_eq!(
            host.scene().node(text_a).unwrap().text_props.font_size,
            13.0
        );
        assert_eq!(
            host.scene().node(text_a).unwrap().text_props.line_height,
            Some(18.0)
        );
        // Pinned Comfortable subtree remains 38 DIP / 22lh body!
        assert_eq!(host.scene().node(box_b).unwrap().abs_rect.height(), 38.0);
        assert_eq!(
            host.scene().node(text_b).unwrap().text_props.line_height,
            Some(22.0)
        );

        // Fast-sync changing Subtree B's density from comfortable -> compact updates descendants immediately
        let _ = tree.take_changes();
        let mut fast = Commands::new();
        fast.attr(5, "density", Some("compact"));
        fast.apply(&mut tree).unwrap();
        let changes = tree.take_changes();
        host.sync_wire_changes(&tree, root_key, &changes).unwrap();
        host.scene_mut().layout(400.0, 300.0, 1.0);
        assert_eq!(host.scene().node(box_b).unwrap().abs_rect.height(), 24.0);
        assert_eq!(
            host.scene().node(text_b).unwrap().text_props.font_size,
            13.0
        );
    }

    #[test]
    fn f6_and_shift_f6_cycle_mounted_focusable_landmarks_and_skip_empty_or_disabled() {
        let mut tree = Tree::new();
        let mut cmd = Commands::new();
        cmd.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-w", Some("400"))
            .attr(1, "layout-h", Some("300"));
        // Landmark 1: Navigation with two focusable buttons (first should be targeted)
        cmd.element(2, 1, 0, "prim-box")
            .attr(2, "a11y-role", Some("navigation"))
            .attr(2, "a11y-landmark", Some("true"));
        cmd.element(3, 2, 0, "prim-box")
            .attr(3, "focusable", Some("true"))
            .attr(3, "a11y-role", Some("button"));
        cmd.element(4, 2, 0, "prim-box")
            .attr(4, "focusable", Some("true"))
            .attr(4, "a11y-role", Some("button"));
        // Landmark 2: Empty landmark (no focusable children -> skipped)
        cmd.element(5, 1, 0, "prim-box")
            .attr(5, "a11y-role", Some("region"))
            .attr(5, "a11y-landmark", Some("true"));
        cmd.element(6, 5, 0, "prim-text")
            .text(7, 6, 0, "Static only");
        // Landmark 3: Disabled landmark (skipped)
        cmd.element(8, 1, 0, "prim-box")
            .attr(8, "a11y-landmark", Some("true"))
            .attr(8, "a11y-disabled", Some("true"));
        cmd.element(9, 8, 0, "prim-box")
            .attr(9, "focusable", Some("true"));
        // Landmark 4: Main content with focusable TextEdit
        cmd.element(10, 1, 0, "prim-box")
            .attr(10, "a11y-role", Some("region"))
            .attr(10, "a11y-landmark", Some("true"));
        cmd.element(11, 10, 0, "prim-text-edit");
        // Landmark 5: Focusable landmark container itself
        cmd.element(12, 1, 0, "prim-box")
            .attr(12, "a11y-role", Some("toolbar"))
            .attr(12, "a11y-landmark", Some("true"))
            .attr(12, "focusable", Some("true"));
        cmd.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let nav_first = NodeId(tree.key(3).unwrap() as u64);
        let nav_second = NodeId(tree.key(4).unwrap() as u64);
        let main_edit = NodeId(tree.key(11).unwrap() as u64);
        let toolbar_lm = NodeId(tree.key(12).unwrap() as u64);

        let mut host = SceneHost::new(null_mut(), false, "F6 Landmark Test");
        host.sync_wire_tree(&tree, root_key).unwrap();
        host.scene_mut().layout(400.0, 300.0, 1.0);

        // No focus yet -> F6 moves to first focusable landmark (nav_first)
        assert!(host.cycle_landmark(false));
        assert_eq!(host.scene().focused(), Some(nav_first));

        // Focus second child inside Landmark 1 -> F6 jumps to Landmark 4 (skipping 2 & 3)
        assert!(host.scene_mut().set_focus(Some(nav_second)));
        assert!(host.cycle_landmark(false));
        assert_eq!(host.scene().focused(), Some(main_edit));

        // F6 -> Landmark 5
        assert!(host.cycle_landmark(false));
        assert_eq!(host.scene().focused(), Some(toolbar_lm));

        // F6 wraps around -> Landmark 1
        assert!(host.cycle_landmark(false));
        assert_eq!(host.scene().focused(), Some(nav_first));

        // Shift+F6 wraps backwards -> Landmark 5 -> Landmark 4
        assert!(host.cycle_landmark(true));
        assert_eq!(host.scene().focused(), Some(toolbar_lm));
        assert!(host.cycle_landmark(true));
        assert_eq!(host.scene().focused(), Some(main_edit));

        // End-to-end via spec_key with F6 (0 Roc wire key-down events emitted)
        host.drain_wire_events();
        host.spec_key(
            main_edit,
            None,
            host_scene::Key::Named("F6".to_owned()),
            host_scene::Modifiers::default(),
        )
        .unwrap();
        assert_eq!(host.scene().focused(), Some(toolbar_lm));
        assert!(
            !host
                .drain_wire_events()
                .iter()
                .any(|ev| ev.event == "key-down"),
            "F6 landmark cycling must be host-internal without emitting key-down"
        );
    }

    #[test]
    fn scene_host_forwards_selection_change_and_focused_wheel_wire_events() {
        let mut tree = Tree::new();
        let mut cmd = Commands::new();
        cmd.element(1, 0, 0, "prim-scroll")
            .attr(1, "scroll-axis", Some("y"))
            .attr(1, "layout-w", Some("300"))
            .attr(1, "layout-h", Some("100"));
        cmd.element(2, 1, 0, "prim-box")
            .attr(2, "layout-dir", Some("column"))
            .attr(2, "layout-w", Some("300"))
            .attr(2, "layout-h", Some("300"));
        cmd.element(3, 2, 0, "prim-text-edit")
            .attr(3, "layout-w", Some("200"))
            .attr(3, "layout-h", Some("36"))
            .attr(3, "value", Some("1234"))
            .attr(3, "wheel-policy", Some("capture-when-focused"));
        cmd.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let edit_wire = tree.key(3).unwrap();
        let edit_node = NodeId(edit_wire as u64);

        let mut host = SceneHost::new(null_mut(), false, "Selection & Wheel Wire Test");
        host.sync_wire_tree(&tree, root_key).unwrap();
        host.scene_mut().layout(300.0, 100.0, 1.0);
        host.drain_wire_events();

        assert!(host.scene_mut().set_focus(Some(edit_node)));
        assert!(host.scene_mut().select_all_text(edit_node));
        host.scene_mut().wheel(
            50.0,
            18.0,
            0.0,
            -48.0,
            host_scene::Modifiers {
                ctrl: true,
                shift: true,
                ..host_scene::Modifiers::default()
            },
        );
        host.collect_scene_events();
        let wire_events = host.drain_wire_events();

        assert!(
            wire_events.iter().any(|ev| {
                ev.node == edit_wire && ev.event == "selection-change" && ev.payload == "0,4"
            }),
            "expected selection-change wire event 0,4, got {wire_events:?}"
        );
        assert!(
            wire_events.iter().any(|ev| {
                ev.node == edit_wire && ev.event == "wheel" && ev.payload == "0,-48,ctrl+shift"
            }),
            "expected wheel wire event 0,-48,ctrl+shift, got {wire_events:?}"
        );
    }

    #[test]
    fn scene_host_scroll_targets_virtual_window_and_nul_dnd_wire_events() {
        let mut tree = Tree::new();
        let mut cmd = Commands::new();
        cmd.element(1, 0, 0, "prim-scroll");
        cmd.attr(1, "layout-w", Some("300"));
        cmd.attr(1, "layout-h", Some("200"));
        cmd.attr(1, "scroll-axis", Some("y"));
        cmd.attr(1, "scroll-target", Some("orders-grid"));
        cmd.attr(1, "virtual-count", Some("10000"));
        cmd.attr(1, "virtual-row-height", Some("32"));
        cmd.attr(1, "virtual-window-start", Some("0"));
        cmd.attr(1, "virtual-overscan", Some("4"));

        cmd.element(2, 1, 0, "prim-box");
        cmd.attr(2, "layout-w", Some("300"));
        cmd.attr(2, "layout-h", Some("32"));
        cmd.attr(2, "layout-sticky", Some("top"));

        cmd.element(3, 1, 0, "prim-box");
        cmd.attr(3, "layout-w", Some("300"));
        cmd.attr(3, "layout-h", Some("32"));
        cmd.attr(3, "drag-source", Some("row,a"));
        cmd.attr(3, "drag-channel", Some("rows"));
        cmd.attr(3, "drop-zone", Some("row,a"));
        cmd.attr(3, "drop-accepts", Some("rows"));

        cmd.element(4, 1, 0, "prim-box");
        cmd.attr(4, "layout-w", Some("300"));
        cmd.attr(4, "layout-h", Some("32"));
        cmd.attr(4, "drag-source", Some("row,b"));
        cmd.attr(4, "drag-channel", Some("rows"));
        cmd.attr(4, "drop-zone", Some("row,b"));
        cmd.attr(4, "drop-accepts", Some("rows"));

        cmd.apply(&mut tree).unwrap();
        let root_key = tree.key(1).unwrap();
        let row_a = NodeId(tree.key(3).unwrap() as u64);
        let row_b = NodeId(tree.key(4).unwrap() as u64);

        let mut host = SceneHost::new(null_mut(), false, "VirtualDnD");
        host.sync_wire_tree(&tree, root_key).unwrap();
        host.layout_scene_with_splits(300.0, 200.0, 1.0);
        assert!(host.has_scroll_target("orders-grid"));
        assert!(!host.has_scroll_target("missing"));

        // Drain initial hydration viewport-window event (comma-delimited).
        let init_events = host.drain_wire_events();
        assert!(
            init_events
                .iter()
                .any(|ev| { ev.event == "viewport-window" && ev.payload.starts_with("0,") }),
            "expected initial comma-delimited viewport-window event, got {init_events:?}"
        );

        // Execute ServiceCommand(122) ToIndex via SceneScrollCommand.
        let before_work = crate::work::Work::now();
        assert!(
            host.execute_scroll_command(&super::SceneScrollCommand::ToIndex {
                target: "orders-grid".to_owned(),
                index: 500,
                align: host_scene::ScrollAlign::Start,
                behavior: host_scene::ScrollBehavior::Instant,
            })
        );
        let win_events = host.drain_wire_events();
        assert!(
            win_events
                .iter()
                .any(|ev| ev.event == "viewport-window" && ev.payload.contains(",10000,16000,")),
            "expected shifted viewport-window event at scroll_y=16000, got {win_events:?}"
        );
        let delta = crate::work::Work::since(before_work);
        assert!(delta.get(crate::work::Op::VirtualWindowShift) >= 1);
        assert!(delta.get(crate::work::Op::StickyResolve) >= 1);

        // Scroll back to top and drive spec_drag_drop from row 3 -> row 4 (After).
        assert!(
            host.execute_scroll_command(&super::SceneScrollCommand::ToOffset {
                target: "orders-grid".to_owned(),
                x: None,
                y: Some(0.0),
                behavior: host_scene::ScrollBehavior::Instant,
            })
        );
        let _ = host.drain_wire_events();

        let before_dnd = crate::work::Work::now();
        host.spec_drag_drop(row_a, row_b, host_scene::DropPlacement::After)
            .unwrap();
        let dnd_events = host.drain_wire_events();
        assert!(
            dnd_events
                .iter()
                .any(|ev| { ev.event == "drag-start" && ev.payload == "row,a\0rows" })
        );
        assert!(
            dnd_events
                .iter()
                .any(|ev| { ev.event == "drop" && ev.payload == "row,a\0row,b\0rows\0after" })
        );
        assert!(
            dnd_events
                .iter()
                .any(|ev| { ev.event == "drag-end" && ev.payload == "row,a\0rows\0accepted" })
        );
        let dnd_delta = crate::work::Work::since(before_dnd);
        assert!(dnd_delta.get(crate::work::Op::DndHitTest) >= 1);
    }
}
