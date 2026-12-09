mod backdrops;
mod focus;
mod layout_bridge;
mod spec;
mod sync;

use focus::sort_by_preorder;
pub(crate) use focus::{DefaultButtonTarget, canonical_lines};
pub(crate) use layout_bridge::{far_origin, forget_far, position};
pub(crate) use spec::{
    spec_radio_choice_target, spec_scene_click_target, spec_scene_key_target, spec_scene_text_edit,
    spec_tabs_choice_target,
};

use crate::Result;
use crate::accessibility::{ElementProvider, Role, Semantics};
use crate::backdrop::{Backdrop, Material};
use crate::controls::picture::{Picture, Resize};
use crate::controls::progress::Progress;
use crate::controls::scroll_view::{self, ScrollView};
use crate::controls::split_pane::SplitPane;
use crate::display_preferences::DisplayPreferences;
#[cfg(test)]
use crate::layout::Placement;
use crate::layout::{
    Align, Cached, Change, Detail, Edges, Font, GridColumns, HeightSpec, Item, Justify, Layout,
    Leaf, Measure, Memo, Natural, ScrollAxis, SizeSpec, Source, TextCache, TextId, scale,
};
use crate::native;
use crate::raster::Pixels;
use crate::scene::overlay::bridge::OverlayBridge;
use crate::shader::{self, BackdropBake, Inputs as ShaderInputs, ShaderView};
use crate::style::{
    Appearance, AppearanceFont,
    native::{FontRole, Fonts, Paint, Palette, PanelBorder, PanelSurface, StyledWindow},
};
use crate::surface_input::native as surface_input;
use crate::theme::{self, Brushes, ControlTheme};
use crate::typeface::{FontRegistry, PackagedFont, Typeface};
use crate::win32::{child, escape_mnemonic, set_text, text_width, wide, window_text};
use crate::window_chrome::{WindowDeclaration, native::StatusBar};
use crate::wire::{Changes, Key, Kind, Node, ROOT, Tree, enabled_flag};
use crate::work::{self, Op};
use std::borrow::Cow;
use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::ptr::null_mut;
use std::sync::Arc;
use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::System::SystemServices::{SS_LEFT, SS_NOPREFIX};
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetActiveWindow, GetFocus, IsWindowEnabled, SetFocus,
};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::{PCWSTR, w};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Control {
    Panel,
    ScrollView,
    SplitPane,
    FileDropTarget,
    Image,
    ShaderView,
    /// Embedded `prim-*` composable UI scene subtree (`SceneHost` on a child HWND).
    Scene,
}

impl Control {
    fn from_tag(tag: &str) -> Result<Option<Self>> {
        let control = match tag {
            "" | "ui-vstack" | "ui-hstack" | "ui-spacer" | "ui-flex" | "ui-wrap" | "ui-grid"
            | "ui-window-content" | "ui-dialog-content" | "ui-image-raster" => {
                return Ok(None);
            }
            "ui-window" => return Err("Ui.window must be the single outermost element".into()),
            "ui-panel" => Self::Panel,
            "ui-scroll-view" => Self::ScrollView,
            "ui-split-pane" => Self::SplitPane,
            "ui-file-drop-target" => Self::FileDropTarget,
            "ui-asset-image" | "ui-image" => Self::Image,
            "ui-shader-view" => Self::ShaderView,
            "prim-box" | "prim-text" | "prim-shape" | "prim-scroll" | "prim-text-edit"
            | "prim-canvas" | "prim-layer" => Self::Scene,
            _ => return Err(format!("unsupported native control {tag}")),
        };
        Ok(Some(control))
    }

    pub(crate) fn is_button_class(self) -> bool {
        matches!(self, Self::FileDropTarget)
    }

    /// Whether changes inside this control's subtree are reconciled by the control itself
    /// rather than mounted as independent child views.
    pub(super) fn owns_subtree(self) -> bool {
        matches!(self, Self::ShaderView | Self::Scene)
    }

    fn theme(self) -> ControlTheme {
        match self {
            // The explorer class also darkens the scroll view's scrollbar.
            Self::ScrollView => ControlTheme::Explorer,
            _ => ControlTheme::None,
        }
    }

    fn separate_label(self) -> bool {
        let _ = self;
        false
    }

    fn class(self) -> (u32, PCWSTR, u32) {
        match self {
            Self::Panel | Self::ScrollView | Self::SplitPane => (0, w!("STATIC"), 0),
            Self::FileDropTarget => (0, w!("BUTTON"), BS_GROUPBOX as u32 | WS_CLIPSIBLINGS),
            Self::Image | Self::ShaderView => (0, w!("STATIC"), SS_LEFT | SS_NOPREFIX),
            Self::Scene => (0, w!("STATIC"), WS_TABSTOP),
        }
    }
}

struct View {
    handle: HWND,
    parent: HWND,
    label: HWND,
    semantics: Option<ElementProvider>,
    kind: Control,
    props: Props,
    styled: Option<StyledWindow>,
    label_style: Option<StyledWindow>,
    typeface: Option<Typeface>,
    packaged_font: Option<PackagedFont>,
    picture: Option<Picture>,
    shader: Option<Box<dyn ShaderView>>,
    scene: Option<crate::scene::SceneHandle>,
    scroll_view: Option<ScrollView>,
    split_pane: Option<SplitPane>,
    input_attached: bool,
    /// The (fill, text, dark) colors last applied to the native control.
    colors: Option<(u32, u32, bool)>,
    /// The brush and color of the container the control sits on.
    chrome: (HBRUSH, u32),
    /// The text last written to `label`, so arrange never reads it back.
    label_text: String,
    /// An image's size at the last arrange, so a new raster or `fit` can
    /// be shown without laying the window out again.
    picture_size: Option<(i32, i32)>,
    /// The background a panel gives its children, as last styled.
    surface_color: Option<u32>,
    /// The last of this view's windows in the sibling order, as its last
    /// arrange left it, so the next control can be put right after it.
    tail: HWND,
}

#[derive(Default)]
struct Props {
    caption: String,
    label: String,
    hide_label: bool,
    enabled: bool,
}

/// App-wide packaged body font handle for the window's default font.
pub(super) struct AppFonts {
    body: PackagedFont,
}

impl AppFonts {
    pub(super) fn resolve(
        window: HWND,
        assets: &Path,
        fonts: &Fonts,
        registry: &FontRegistry,
        requested: &AppearanceFont,
    ) -> Option<Self> {
        let typeface = Typeface::new(
            requested.asset.clone(),
            requested.family.clone(),
            requested.face.clone(),
        );
        let mut reg = registry.borrow_mut();
        let body = reg.font(
            window,
            assets,
            &typeface,
            fonts.packaged_metrics(FontRole::Body),
        )?;
        Some(Self { body })
    }

    pub(super) fn body(&self) -> HFONT {
        self.body.handle()
    }
}

impl View {
    fn new(window: HWND, font: HFONT, kind: Control) -> Result<Self> {
        let initial_font = if matches!(
            kind,
            Control::Panel | Control::Image | Control::ShaderView | Control::Scene
        ) {
            // None of these custom-painted or non-text controls read WM_GETFONT.
            null_mut()
        } else {
            font
        };
        let (handle, scroll_view, split_pane, scene) = match kind {
            Control::ScrollView => {
                let (hwnd, sv) = ScrollView::create(window)?;
                (hwnd, Some(sv), None, None)
            }
            Control::SplitPane => {
                let (hwnd, sp) = SplitPane::create(window)?;
                (hwnd, None, Some(sp), None)
            }
            Control::Scene => {
                let hwnd = crate::scene::create_child_scene_hwnd(window)?;
                let host = crate::scene::SceneHandle::new(hwnd, false, "");
                (hwnd, None, None, Some(host))
            }
            _ => {
                let (ex, class, style) = kind.class();
                (
                    child(window, initial_font, ex, class, style)?,
                    None,
                    None,
                    None,
                )
            }
        };
        let mount_parts = || -> Result<_> {
            let picture = (kind == Control::Image)
                .then(|| Picture::new(handle))
                .transpose()?;
            let shader = (kind == Control::ShaderView)
                .then(|| shader::attach(handle))
                .transpose()?;
            Ok((picture, shader))
        };
        let (picture, shader) = mount_parts().inspect_err(|_| {
            // SAFETY: The failed control mount belongs to this thread.
            unsafe { DestroyWindow(handle) };
        })?;
        let view = Self {
            handle,
            parent: window,
            label: null_mut(),
            semantics: None,
            kind,
            styled: None,
            label_style: None,
            typeface: None,
            packaged_font: None,
            props: Props {
                enabled: true,
                ..Props::default()
            },
            picture,
            shader,
            scene,
            scroll_view,
            split_pane,
            input_attached: false,
            colors: None,
            chrome: (null_mut(), 0),
            label_text: String::new(),
            picture_size: None,
            surface_color: None,
            tail: null_mut(),
        };
        if kind == Control::FileDropTarget {
            theme::attach_painter(handle);
        }
        Ok(view)
    }

    fn reparent(&mut self, parent: HWND) {
        if self.parent == parent {
            return;
        }
        // SAFETY: Both `self.handle` and `parent` are live HWNDs on this UI thread.
        unsafe {
            SetParent(self.handle, parent);
            theme::ground::reparented(self.handle, parent);
            if !self.label.is_null() {
                SetParent(self.label, parent);
                theme::ground::reparented(self.label, parent);
            }
        }
        self.parent = parent;
    }

    /// Hide the control and the windows that go with it: collect the
    /// control's own windows for one `native::hide`, which erases nothing
    /// inside the sync.
    fn hidden_parts(&self, hidden: &mut Vec<HWND>) {
        hidden.extend(
            [self.handle, self.label]
                .into_iter()
                .filter(|hwnd| !hwnd.is_null()),
        );
    }

    fn label_title(&self) -> Cow<'_, str> {
        Cow::Borrowed(&self.props.label)
    }

    fn font(&self, font: HFONT) {
        native::set_font(self.handle, font, false);
        if !self.label.is_null() {
            native::set_font(self.label, font, false);
        }
    }

    fn paint(&mut self, paint: Paint) -> Result<()> {
        if let Some(style) = &mut self.styled {
            style.update(paint);
        } else {
            self.styled = Some(StyledWindow::new(self.handle, paint)?);
        }
        Ok(())
    }

    fn update(&mut self, window: HWND, font: HFONT, desired: Props) -> Result<()> {
        if self.props.caption != desired.caption {
            if self.kind.is_button_class() {
                set_text(self.handle, &escape_mnemonic(&desired.caption));
            } else {
                set_text(self.handle, &desired.caption);
            }
        }
        if self.kind.separate_label() {
            if desired.hide_label && !self.label.is_null() {
                self.label_style = None;
                self.label_text.clear();
                let label = std::mem::replace(&mut self.label, null_mut());
                // SAFETY: `label` belongs to this view on this UI thread.
                unsafe {
                    theme::clear_props(label);
                    DestroyWindow(label);
                    native::forget(label);
                    forget_far(label);
                }
            }
            if !desired.hide_label && self.label.is_null() && !desired.label.is_empty() {
                self.label = child(window, font, 0, w!("STATIC"), SS_LEFT | SS_NOPREFIX)?;
            }
        }

        if self.props.enabled != desired.enabled {
            native::enable(self.handle, desired.enabled);
        }
        self.props = desired;
        Ok(())
    }
}

impl Drop for View {
    fn drop(&mut self) {
        drop(self.semantics.take());
        drop(self.picture.take());
        drop(self.shader.take());
        drop(self.scene.take());
        drop(self.scroll_view.take());
        drop(self.split_pane.take());
        // SAFETY: Children are owned by this surface and were created on
        // this thread. DestroyWindow also tolerates an already closed HWND.
        unsafe {
            theme::clear_props(self.handle);
            DestroyWindow(self.handle);
            native::forget(self.handle);
            forget_far(self.handle);
            if !self.label.is_null() {
                theme::clear_props(self.label);
                DestroyWindow(self.label);
                native::forget(self.label);
                forget_far(self.label);
            }
        }
    }
}

/// Active shader bake state for a `prim-box` `ShaderSurface` card or
/// `prim-image` `spec-kind="shader-view"` node inside a top-level `SceneHost`.
struct SceneShader {
    bake: Box<dyn BackdropBake>,
    status: &'static str,
    last_frame: Option<Arc<Pixels>>,
    last_inputs: Option<ShaderInputs>,
    last_size: Option<(i32, i32)>,
}

pub(crate) struct Surface {
    window: HWND,
    content: Key,
    status: Option<StatusBar>,
    taskbar_progress: Progress,
    font: HFONT,
    fonts: Fonts,
    ui_fonts: Option<AppFonts>,
    font_registry: FontRegistry,
    appearance: Appearance,
    palette: Palette,
    /// The window's declared backdrop; the palette decides whether it shows.
    backdrop: Backdrop,
    /// The shader backdrop's bakes while one shows.
    bake: Option<Box<dyn BackdropBake>>,
    /// Cards with their own shader backdrop.
    cards: backdrops::CardBackdrops,
    brushes: Brushes,
    /// The dark state last applied to the window frame.
    framed: Option<bool>,
    /// Whether the controls are keyed over a backdrop.
    ground_layered: bool,
    repaint: bool,
    dpi: u32,
    preferences: DisplayPreferences,
    assets: PathBuf,
    views: BTreeMap<Key, View>,
    raster_inputs: BTreeMap<Key, Arc<Pixels>>,
    handles: BTreeMap<usize, Key>,
    /// Views that need periodic polling (semantics, civil editors, or shader views).
    poll_views: BTreeSet<Key>,
    /// Mounted buttons marked `window-default`, for O(1) lookup and uniqueness checks.
    default_buttons: BTreeSet<Key>,
    /// Per-window Fluent 2 overlay bridge (`RocSceneOverlay` popups & tooltips).
    overlays: OverlayBridge,
    /// Wire keys in this window's subtree carrying `overlay-kind`, maintained incrementally.
    overlay_keys: BTreeSet<Key>,
    /// Active OLE `IDropTarget` registration for live drag-over highlights.
    ole_drop: Option<crate::drop_target::RegisteredDropTarget>,
    scroll_position: i32,
    last_focus: HWND,
    wheel_delta: i32,
    /// Text measurements kept across arranges.
    text_cache: TextCache,
    /// How far the content scrolls: its height less the page, from the
    /// last arrange.
    scroll_extent: i32,
    /// The client height the content scrolls in, above the status bar.
    page_height: i32,
    /// Measurements kept across arranges. An incremental sync invalidates
    /// the nodes whose layout changed and their ancestors; any other
    /// arrange starts again.
    layout_memo: Memo,
    /// A fingerprint of each node's layout description as last synced, so
    /// an incremental sync can tell whether a change moves anything.
    prints: HashMap<Key, u64>,
    /// Image and shader rasters set since the last sync.
    raster_changes: BTreeSet<Key>,
    /// Images shown since the pump last asked for resizes, so it asks only
    /// them rather than every view.
    shown_images: BTreeSet<Key>,
    /// Whether this surface has had its first, full sync.
    mounted: bool,
    /// The font epoch `layout_memo` measured in.
    memo_epoch: u64,
    /// Full-window composable primitive `SceneHost` when `content` is a `prim-*` root.
    scene_host: Option<crate::scene::SceneHandle>,
    /// Unwrapped `prim-*` root key synced into `scene_host` (may be `self.content`
    /// itself or the single primitive child inside `ui-window-content` / `ROOT`).
    scene_root: Option<Key>,
    /// Live `spec-kind="file-drop-target"` wire keys inside `scene_host`.
    scene_drop_targets: BTreeSet<Key>,
    /// Currently highlighted scene drop target during OLE drag-over.
    active_scene_drop: Cell<Option<Key>>,
    /// Live `prim-image` (`image`/`asset-image`) wire keys inside `scene_host`.
    scene_images: BTreeSet<Key>,
    /// Cached decoded packaged assets keyed by `prim-image` wire key.
    scene_assets: BTreeMap<Key, (String, Option<Arc<Pixels>>)>,
    /// Last uploaded `RasterBridge` raster per `prim-image` wire key.
    scene_rasters: BTreeMap<Key, Option<Arc<Pixels>>>,
    /// Live shader-backed wire keys (`prim-box` `backdrop="shader..."` or
    /// `prim-image` `spec-kind="shader-view"`) inside `scene_host`.
    scene_shader_keys: BTreeSet<Key>,
    /// Active shader bakes for `scene_shader_keys`.
    scene_shaders: BTreeMap<Key, SceneShader>,
    /// Last arranged status bar height in physical pixels (for `scene_host` inset).
    status_height_px: u32,
    /// Deferred AccessKit UIA events queued during `sync` to be raised outside `APP` borrows.
    pending_a11y: Vec<accesskit_windows::QueuedEvents>,
    /// The placements of the last arrange, for the differential tests.
    #[cfg(test)]
    placements: Vec<Placement>,
}

impl Surface {
    pub(crate) fn new(
        window: HWND,
        preferences: DisplayPreferences,
        font_registry: FontRegistry,
    ) -> Result<Self> {
        // SAFETY: The HWND has been created and lives on this thread.
        let dpi = unsafe { GetDpiForWindow(window) }.max(96);
        let assets = std::env::current_exe()
            .map_err(|error| format!("cannot locate app assets: {error}"))?
            .with_file_name("assets");
        let fonts = Fonts::new(dpi, preferences.text_scale)?;
        let appearance = Appearance::default();
        let palette = Palette::new(&appearance, window);
        let mut overlays = OverlayBridge::new(window);
        overlays.set_dark(palette.dark());
        Ok(Self {
            window,
            content: ROOT,
            status: None,
            taskbar_progress: Progress::Idle,
            font: fonts.get(FontRole::Body),
            fonts,
            ui_fonts: None,
            font_registry,
            palette,
            appearance,
            backdrop: Backdrop::default(),
            bake: None,
            cards: backdrops::CardBackdrops::default(),
            brushes: Brushes::default(),
            framed: None,
            ground_layered: false,
            repaint: false,
            dpi,
            preferences,
            assets,
            views: BTreeMap::new(),
            raster_inputs: BTreeMap::new(),
            handles: BTreeMap::new(),
            poll_views: BTreeSet::new(),
            default_buttons: BTreeSet::new(),
            overlays,
            overlay_keys: BTreeSet::new(),
            ole_drop: None,
            scroll_position: 0,
            last_focus: null_mut(),
            wheel_delta: 0,
            text_cache: TextCache::default(),
            scroll_extent: 0,
            page_height: 0,
            layout_memo: Memo::default(),
            prints: HashMap::new(),
            raster_changes: BTreeSet::new(),
            shown_images: BTreeSet::new(),
            mounted: false,
            memo_epoch: 0,
            scene_host: None,
            scene_root: None,
            scene_drop_targets: BTreeSet::new(),
            active_scene_drop: Cell::new(None),
            scene_images: BTreeSet::new(),
            scene_assets: BTreeMap::new(),
            scene_rasters: BTreeMap::new(),
            scene_shader_keys: BTreeSet::new(),
            scene_shaders: BTreeMap::new(),
            status_height_px: 0,
            pending_a11y: Vec::new(),
            #[cfg(test)]
            placements: Vec::new(),
        })
    }

    pub(crate) fn title(&self, title: &str) {
        set_text(self.window, title);
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.set_title(title);
        }
    }

    pub(crate) fn has_scene_host(&self) -> bool {
        self.scene_host.is_some()
    }

    /// Deterministic offscreen `vello_cpu` BGRA8 capture for a top-level
    /// `SceneHost` window.
    #[cfg(test)]
    pub(crate) fn capture_bgra(
        &mut self,
        width_px: u32,
        height_px: u32,
    ) -> Result<(u32, u32, Vec<u8>)> {
        let host = self
            .scene_host
            .as_ref()
            .ok_or("surface is not backed by a top-level SceneHost")?;
        host.borrow_mut().capture_bgra(width_px, height_px)
    }

    /// Push any pending `raster_changes` into `self.scene_host` (and re-present
    /// if dirty) without running a full tree sync.
    pub(crate) fn sync_rasters(&mut self, tree: &Tree) -> Result<()> {
        if self.scene_host.is_none() || self.raster_changes.is_empty() {
            return Ok(());
        }
        let changed = self.apply_pending_scene_rasters(tree)?;
        if changed
            && let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.present_with_inset_if_dirty()?;
        }
        Ok(())
    }

    /// Open `OverlayBridge` dialogs (`overlay-kind="dialog"`, `overlay-open="true"`)
    /// owned by this surface: `(dialog_key, overlay_hwnd, title, modal)`.
    pub(crate) fn overlay_dialogs(&self, tree: &Tree) -> Vec<(Key, HWND, String, bool)> {
        let mut out = Vec::new();
        for &key in &self.overlay_keys {
            let Some(spec) = crate::scene::overlay::bridge::parse_overlay_spec(tree, key) else {
                continue;
            };
            if spec.kind != crate::scene::overlay::OverlayKind::Dialog || !spec.open {
                continue;
            }
            if let Some((hwnd, _)) = crate::scene::surface_bridge::find_host_for_root(key) {
                out.push((key, hwnd, spec.title, spec.modal));
            }
        }
        out
    }

    /// Update the active OLE drag-over highlight (`drop-active`) on a
    /// `spec-kind="file-drop-target"` node inside `self.scene_host`.
    pub(crate) fn set_scene_drop_active(&self, next: Option<Key>) {
        let prev = self.active_scene_drop.get();
        if prev == next {
            return;
        }
        self.active_scene_drop.set(next);
        let Some(host) = &self.scene_host else {
            return;
        };
        let Ok(mut host) = host.inner().try_borrow_mut() else {
            return;
        };
        let (border, tint) = if self.palette.dark() {
            ("#60CDFFFF", "#60CDFF1F")
        } else {
            ("#0067C0FF", "#0067C014")
        };
        if let Some(old_key) = prev {
            host.set_drop_target_active(old_key, false, border, tint);
        }
        if let Some(new_key) = next {
            host.set_drop_target_active(new_key, true, border, tint);
        }
    }

    /// Currently highlighted scene drop target key during OLE drag-over.
    #[cfg(test)]
    pub(crate) fn active_scene_drop_target(&self) -> Option<Key> {
        self.active_scene_drop.get()
    }

    pub(crate) fn take_pending_a11y(&mut self) -> Vec<accesskit_windows::QueuedEvents> {
        std::mem::take(&mut self.pending_a11y)
    }

    pub(crate) fn raster(&self, key: Key) -> Option<Arc<Pixels>> {
        self.raster_inputs.get(&key).cloned()
    }

    pub(crate) fn set_raster(&mut self, key: Key, pixels: Option<Arc<Pixels>>) {
        let changed = match pixels {
            Some(pixels) => self
                .raster_inputs
                .insert(key, pixels.clone())
                .is_none_or(|old| !Arc::ptr_eq(&old, &pixels)),
            None => self.raster_inputs.remove(&key).is_some(),
        };
        if changed {
            self.raster_changes.insert(key);
        }
    }

    /// Whether a raster arrived since the last sync, so the next sync
    /// must show it even if the tree did not change.
    pub(crate) fn rasters_pending(&self) -> bool {
        !self.raster_changes.is_empty()
    }

    /// The resizes the images shown since the last call want, visiting
    /// only those images.
    pub(crate) fn image_resizes(&mut self) -> impl Iterator<Item = (Key, Resize)> + '_ {
        let shown = std::mem::take(&mut self.shown_images);
        let views = &mut self.views;
        shown.into_iter().filter_map(move |key| {
            views
                .get_mut(&key)?
                .picture
                .as_mut()?
                .take_resize()
                .map(|resize| (key, resize))
        })
    }

    pub(crate) fn accept_image_resize(
        &mut self,
        key: Key,
        source: Arc<Pixels>,
        image: Arc<Pixels>,
    ) -> Result<()> {
        if let Some(picture) = self
            .views
            .get_mut(&key)
            .and_then(|view| view.picture.as_mut())
        {
            picture.accept_resize(source, image)?;
        }
        Ok(())
    }

    pub(crate) fn key(&self, handle: HWND) -> Option<Key> {
        let addr = handle as usize;
        self.handles.get(&addr).copied()
    }

    pub(crate) fn register_file_drop(&mut self, root_listener: bool) {
        let accepted = root_listener
            || !self.scene_drop_targets.is_empty()
            || self
                .views
                .values()
                .any(|view| view.kind == Control::FileDropTarget);
        if accepted {
            if self.ole_drop.is_none()
                && let Ok(registered) =
                    crate::drop_target::RegisteredDropTarget::register(self.window)
            {
                self.ole_drop = Some(registered);
            }
        } else {
            self.ole_drop = None;
        }
        // Keep WM_DROPFILES enabled only as a fallback when OLE RegisterDragDrop
        // is unavailable (e.g., if OLE was not initialized on this thread).
        let fallback_accept = accepted && self.ole_drop.is_none();
        // SAFETY: This is the live app window on the UI thread.
        unsafe {
            let style = GetWindowLongPtrW(self.window, GWL_EXSTYLE);
            if ((style & WS_EX_ACCEPTFILES as isize) != 0) != fallback_accept {
                crate::effects::accept_drops(self.window, fallback_accept);
            }
        }
    }

    pub(crate) fn is_split_bar(&self, handle: HWND) -> bool {
        self.key(handle)
            .and_then(|key| self.views.get(&key))
            .is_some_and(|view| view.kind == Control::SplitPane)
    }

    pub(crate) fn split_pane_changed(&mut self, tree: &Tree, bar: HWND) -> Result<()> {
        let Some(key) = self.key(bar) else {
            return Ok(());
        };
        self.prints.remove(&key);
        self.relayout_node(tree, key)?;
        // The relayout's moves leave erasing and painting to WM_PAINT,
        // which Windows makes only once the queue is empty. A captured drag
        // keeps mouse input queued, so the old bar and the panes' uncovered
        // strips stayed on screen until the pointer paused. A split change
        // is one user step, never part of a sync, so finish its frame now:
        // erase and paint only what the moves left pending.
        native::paint_pending(self.window);
        Ok(())
    }

    /// Route a mouse wheel event at screen coordinates `point` to the innermost
    /// scrollable `Ui.scroll_view` under the cursor, if any consumes it.
    pub(crate) fn wheel_at(&self, point: POINT, vertical: bool, delta: i16) -> bool {
        // SAFETY: WindowFromPoint and GetParent inspect live HWNDs on this thread.
        unsafe {
            let mut hwnd = WindowFromPoint(point);
            while !hwnd.is_null() && hwnd != self.window {
                if scroll_view::is_scroll_view(hwnd) && scroll_view::wheel(hwnd, vertical, delta) {
                    return true;
                }
                hwnd = GetParent(hwnd);
            }
        }
        false
    }

    pub(crate) fn drop_target(&self, tree: &Tree, mut point: POINT) -> Option<Key> {
        if let Some(host) = &self.scene_host {
            return host
                .inner()
                .try_borrow()
                .ok()
                .and_then(|h| h.hit_test_drop_target(point, &self.scene_drop_targets));
        }
        // SAFETY: The point is in the root coordinate system. Walk down through
        // nested scroll view containers until reaching the leaf child HWND.
        let mut container = self.window;
        let hwnd = loop {
            let hit = unsafe { ChildWindowFromPointEx(container, point, CWP_SKIPINVISIBLE) };
            if hit.is_null() || hit == container {
                return None;
            }
            if scroll_view::is_scroll_view(hit) {
                unsafe {
                    MapWindowPoints(container, hit, (&mut point as *mut POINT).cast(), 1);
                }
                container = hit;
                continue;
            }
            break hit;
        };
        let mut key = self.key(hwnd).or_else(|| {
            self.views
                .iter()
                .find_map(|(&key, view)| (hwnd == view.label).then_some(key))
        })?;
        loop {
            if self
                .views
                .get(&key)
                .is_some_and(|view| view.kind == Control::FileDropTarget)
            {
                return Some(key);
            }
            key = tree.parent(key)?;
        }
    }

    pub(crate) fn kind(&self, key: Key) -> Control {
        self.views[&key].kind
    }

    /// Resolve the wire key under `target_hwnd` / `screen_pt` for a
    /// `WM_CONTEXTMENU` notification (mouse right-click or Shift+F10 keyboard).
    pub(crate) fn context_menu_hit_key(
        &self,
        tree: &Tree,
        target_hwnd: HWND,
        screen_pt: POINT,
    ) -> Option<Key> {
        let keyboard = screen_pt.x == -1 && screen_pt.y == -1;
        if keyboard {
            // SAFETY: Reading this thread's focused window.
            let focus = unsafe { GetFocus() };
            self.focus_key(focus).or_else(|| self.key(target_hwnd))
        } else {
            if let Some(host) = &self.scene_host
                && let Ok(h) = host.inner().try_borrow()
                && let Some(hit) = h.hit_test_screen_wire_key(screen_pt)
            {
                return Some(hit);
            }
            let from_hwnd = (target_hwnd != self.window)
                .then(|| self.focus_key(target_hwnd))
                .flatten();
            from_hwnd.or_else(|| self.hit_view_at(tree, screen_pt))
        }
    }

    /// Find the deepest visible view whose screen rectangle contains `screen_pt`,
    /// including `HTTRANSPARENT` panels and banners.
    fn hit_view_at(&self, tree: &Tree, screen_pt: POINT) -> Option<Key> {
        let mut best: Option<(usize, Key)> = None;
        for (&key, view) in &self.views {
            // SAFETY: Querying visibility and bounds of a live child HWND.
            let contains = unsafe {
                if GetWindowLongPtrW(view.handle, GWL_STYLE) as u32 & WS_VISIBLE == 0 {
                    false
                } else {
                    let mut rect = RECT::default();
                    GetWindowRect(view.handle, &mut rect) != 0 && PtInRect(&rect, screen_pt) != 0
                }
            };
            if contains {
                let mut depth = 0usize;
                let mut at = key;
                while let Some(parent) = tree.parent(at) {
                    depth += 1;
                    at = parent;
                }
                if best.is_none_or(|(best_depth, _)| depth >= best_depth) {
                    best = Some((depth, key));
                }
            }
        }
        best.map(|(_, key)| key)
    }

    pub(crate) fn overlays(&self) -> &OverlayBridge {
        &self.overlays
    }

    pub(crate) fn overlays_mut(&mut self) -> &mut OverlayBridge {
        &mut self.overlays
    }

    /// Apply the window ground and layer newly created controls while they are
    /// still hidden (before `place` shows them). Setting `WS_EX_LAYERED` and
    /// `SetLayeredWindowAttributes` on hidden `(0, 0)` HWNDs avoids synchronous
    /// DWM conversion stalls (~1 ms per visible child) and prevents visible
    /// controls such as `ComboBox` from painting synchronously inside
    /// `SetLayeredWindowAttributes`.
    pub(super) fn prepare_ground(&mut self, may_have_new_hwnds: bool) {
        let ground = self.palette.ground();
        let ground_changed = theme::ground::apply(self.window, ground);
        let layered = ground.is_some() || !self.cards.is_empty();
        if (layered || self.ground_layered)
            && (may_have_new_hwnds || ground_changed || layered != self.ground_layered)
        {
            theme::ground::layer_children(self.window, ground);
            self.ground_layered = layered;
        }
    }

    /// Finish ground synchronization after `place` has arranged card sizes:
    /// drive the window shader backdrop bake, sync shader cards, and refresh
    /// card-keyed layering only when shader cards are present or just cleared.
    pub(super) fn sync_ground(&mut self) -> Result<()> {
        let ground = self.palette.ground();
        let ground_changed = theme::ground::apply(self.window, ground);
        if ground.is_some_and(|(material, _)| material == Material::Shader) {
            if self.bake.is_none() {
                self.bake = Some(shader::backdrop()?);
            }
            self.feed_bake();
        } else if self.bake.take().is_some() {
            theme::ground::set_image(self.window, None);
            if let Some(host) = &self.scene_host
                && let Ok(mut host) = host.inner().try_borrow_mut()
            {
                host.invalidate_backdrop_no_present();
            }
        }
        if self.scene_host.is_some() {
            if ground_changed
                && let Some(host) = &self.scene_host
                && let Ok(mut host) = host.inner().try_borrow_mut()
            {
                host.invalidate_backdrop_no_present();
            }
            return Ok(());
        }
        let had_cards = !self.cards.is_empty();
        let views = &self.views;
        self.cards.sync(
            |key| views.contains_key(&key),
            &self.assets,
            self.palette.dark(),
            self.dpi,
        )?;
        let has_cards = !self.cards.is_empty();
        let layered = ground.is_some() || has_cards;
        if (layered || self.ground_layered)
            && (had_cards || has_cards || ground_changed || layered != self.ground_layered)
        {
            theme::ground::layer_children(self.window, ground);
            self.ground_layered = layered;
        }
        Ok(())
    }

    /// Give the shader backdrop its current inputs and the client size; it
    /// bakes again only when they changed.
    fn feed_bake(&mut self) {
        let Some(bake) = &mut self.bake else {
            return;
        };
        bake.set_inputs(ShaderInputs::backdrop(
            &self.assets,
            &self.backdrop.shader,
            &self.backdrop.parameters,
            self.palette.dark(),
            self.dpi as f32 / 96.0,
        ));
        let mut client = RECT::default();
        // SAFETY: The window is live on this thread.
        unsafe { GetClientRect(self.window, &mut client) };
        bake.set_size(client.right, client.bottom);
    }

    pub(crate) fn poll_shaders(&mut self) {
        if let Some(bake) = &mut self.bake
            && let Some(baked) = bake.poll()
        {
            theme::ground::set_image(self.window, baked.as_deref());
            if let Some(host) = &self.scene_host
                && let Ok(mut host) = host.inner().try_borrow_mut()
            {
                let _ = host.invalidate_backdrop_and_present();
            }
        }
        if !self.scene_shaders.is_empty()
            && let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            let mut updated = false;
            for (&key, entry) in &mut self.scene_shaders {
                if let Some(baked) = entry.bake.poll() {
                    let node_id = host_scene::NodeId(key as u64);
                    match baked {
                        Some(pixels) => {
                            let rgba = crate::scene::surface_bridge::bgra_to_rgba(&pixels.bgra);
                            host.set_node_image_premul_rgba(
                                node_id,
                                pixels.width,
                                pixels.height,
                                rgba,
                            );
                            entry.status = "rendered";
                            entry.last_frame = Some(pixels);
                        }
                        None => {
                            host.clear_node_image(node_id);
                            entry.status = "error";
                            entry.last_frame = None;
                        }
                    }
                    updated = true;
                }
            }
            if updated {
                let _ = host.present_with_inset_if_dirty();
            }
        }
        self.cards.poll();
        if self.poll_views.is_empty() {
            return;
        }
        let window = self.window;
        for &key in &self.poll_views {
            if let Some(view) = self.views.get_mut(&key) {
                if let Some(semantics) = &mut view.semantics {
                    semantics.announce();
                }
                if let Some(shader) = &mut view.shader {
                    shader.poll(window);
                }
            }
        }
    }

    pub(crate) fn shader_status(&self, key: Key) -> Result<&'static str> {
        if let Some(entry) = self.scene_shaders.get(&key) {
            return Ok(entry.status);
        }
        Ok(self.shader_at(key)?.status())
    }

    pub(crate) fn shader_pixel(&self, key: Key, x: u32, y: u32) -> Result<[u8; 3]> {
        if let Some(entry) = self.scene_shaders.get(&key) {
            let frame = entry
                .last_frame
                .as_ref()
                .filter(|_| entry.status == "rendered")
                .ok_or("shader frame has not been committed")?;
            if x >= frame.width || y >= frame.height {
                return Err("shader pixel is outside the committed frame".into());
            }
            let index = (y as usize * frame.width as usize + x as usize) * 4;
            return Ok([
                frame.bgra[index + 2],
                frame.bgra[index + 1],
                frame.bgra[index],
            ]);
        }
        self.shader_at(key)?.pixel(x, y)
    }

    fn shader_at(&self, key: Key) -> Result<&dyn ShaderView> {
        self.views
            .get(&key)
            .and_then(|view| view.shader.as_deref())
            .ok_or("step requires a shader view".into())
    }

    pub(crate) fn taskbar_progress(&self) -> Progress {
        self.taskbar_progress
    }

    pub(crate) fn status_texts(&self) -> Vec<String> {
        self.status.as_ref().map_or_else(Vec::new, StatusBar::texts)
    }

    #[cfg(test)]
    pub(crate) fn reference(&mut self, tree: &Tree, op: u8, key: Key) -> Result<()> {
        self.reference_guarded(tree, op, key, false, false)
    }

    pub(crate) fn reference_guarded(
        &mut self,
        tree: &Tree,
        op: u8,
        key: Key,
        focus_changed: bool,
        native_dirty: bool,
    ) -> Result<()> {
        let active = self.active();
        if !self.views.contains_key(&key) {
            // `Engine.ref(...)` may target a descendant inside a `Control::Scene`
            // or a full-window `self.scene_host`.
            if op == 4 && !native_dirty {
                if let Some(edit_key) = spec_scene_text_edit(tree, key) {
                    let desired = tree
                        .node(edit_key)
                        .attr("value")
                        .or_else(|| tree.node(edit_key).attr("edit-value"))
                        .unwrap_or("");
                    if let Some(host) = &self.scene_host {
                        let mut h = host.borrow_mut();
                        if let Some(events) =
                            h.set_text_edit_value(host_scene::NodeId(edit_key as u64), desired)
                        {
                            self.pending_a11y.push(events);
                        }
                        return Ok(());
                    }
                    let mut ancestor = tree.parent(key);
                    while let Some(parent_key) = ancestor {
                        if let Some(view) = self.views.get(&parent_key)
                            && view.kind == Control::Scene
                        {
                            if let Some(scene) = &view.scene {
                                let mut h = scene.borrow_mut();
                                if let Some(events) = h.set_text_edit_value(
                                    host_scene::NodeId(edit_key as u64),
                                    desired,
                                ) {
                                    self.pending_a11y.push(events);
                                }
                            }
                            return Ok(());
                        }
                        ancestor = tree.parent(parent_key);
                    }
                }
                return Ok(());
            }
            if op == 2
                && active
                && !focus_changed
                && let Some(host) = &self.scene_host
            {
                let mut h = host.borrow_mut();
                if let Some(events) = h.clear_focus() {
                    self.pending_a11y.push(events);
                }
                return Ok(());
            }
            if matches!(op, 1 | 3 | 5) && active && !focus_changed {
                if tree.contains(key) && self.spec_disabled(tree, key).unwrap_or(false) {
                    return Ok(());
                }
                let edit_key = (op == 3 && !native_dirty)
                    .then(|| spec_scene_text_edit(tree, key))
                    .flatten();
                if let Some(host) = &self.scene_host {
                    let mut h = host.borrow_mut();
                    if let Some(events) = h.focus_node_or_first(host_scene::NodeId(key as u64)) {
                        self.pending_a11y.push(events);
                    }
                    if let Some(ek) = edit_key
                        && let Some(events) = h.select_all_text(host_scene::NodeId(ek as u64))
                    {
                        self.pending_a11y.push(events);
                    }
                    drop(h);
                    // SAFETY: The top-level scene window is live on this UI thread.
                    unsafe { SetFocus(self.window) };
                    return Ok(());
                }
                let mut ancestor = tree.parent(key);
                while let Some(parent_key) = ancestor {
                    if let Some(view) = self.views.get(&parent_key)
                        && view.kind == Control::Scene
                    {
                        let handle = view.handle;
                        if let Some(scene) = &view.scene {
                            let mut h = scene.borrow_mut();
                            if let Some(events) =
                                h.focus_node_or_first(host_scene::NodeId(key as u64))
                            {
                                self.pending_a11y.push(events);
                            }
                            if let Some(ek) = edit_key
                                && let Some(events) =
                                    h.select_all_text(host_scene::NodeId(ek as u64))
                            {
                                self.pending_a11y.push(events);
                            }
                        }
                        if self.focus_eligible(handle) {
                            // SAFETY: The child scene HWND is live on this UI thread.
                            unsafe { SetFocus(handle) };
                            self.reveal_focus(tree, true)?;
                        }
                        return Ok(());
                    }
                    ancestor = tree.parent(parent_key);
                }
            }
            return Ok(());
        }
        let Some(view) = self.views.get_mut(&key) else {
            return Ok(());
        };
        let handle = view.handle;
        let kind = view.kind;
        match op {
            1 | 3 | 5 if active && !focus_changed => {
                if kind == Control::Scene {
                    if tree.contains(key) && self.spec_disabled(tree, key).unwrap_or(false) {
                        return Ok(());
                    }
                    let edit_key = (op == 3 && !native_dirty)
                        .then(|| spec_scene_text_edit(tree, key))
                        .flatten();
                    if let Some(scene) = &self.views[&key].scene {
                        let mut h = scene.borrow_mut();
                        if let Some(events) = h.focus_node_or_first(host_scene::NodeId(key as u64))
                        {
                            self.pending_a11y.push(events);
                        }
                        if let Some(ek) = edit_key
                            && let Some(events) = h.select_all_text(host_scene::NodeId(ek as u64))
                        {
                            self.pending_a11y.push(events);
                        }
                    }
                }
                if let Some(target) = self
                    .tab_order()
                    .into_iter()
                    .find(|&item| item == handle || self.focus_key(item) == Some(key))
                {
                    // SAFETY: The target has a live Tab stop on this active surface.
                    unsafe {
                        SetFocus(target);
                    }
                    self.reveal_focus(tree, true)?;
                }
            }
            2 if active && !focus_changed => {
                // SAFETY: The parent is on the current UI thread.
                unsafe { SetFocus(self.window) };
            }
            4 if !native_dirty => {
                if kind == Control::Scene
                    && let Some(edit_key) = spec_scene_text_edit(tree, key)
                {
                    let desired = tree
                        .node(edit_key)
                        .attr("value")
                        .or_else(|| tree.node(edit_key).attr("edit-value"))
                        .unwrap_or("");
                    if let Some(scene) = &view.scene {
                        let mut h = scene.borrow_mut();
                        if let Some(events) =
                            h.set_text_edit_value(host_scene::NodeId(edit_key as u64), desired)
                        {
                            self.pending_a11y.push(events);
                        }
                    }
                }
            }
            _ => {}
        }
        Ok(())
    }

    /// Resize and re-lay out the surface (called on `WM_SIZE` and display
    /// preference changes). In single-surface `SceneHost` mode, updates the
    /// status bar inset, re-layouts the scene, refreshes shader card/view bake
    /// sizes, re-presents, and updates the window backdrop bake.
    pub(crate) fn resize(&mut self, tree: &Tree) -> Result<()> {
        if self.scene_host.is_some() {
            let bar_height = self.arrange_status_height()?;
            self.status_height_px = bar_height;
            if let Some(host) = &self.scene_host {
                let mut host = host.borrow_mut();
                host.set_dpi(self.dpi);
                host.set_bottom_inset_px(bar_height);
                host.layout_to_client_with_inset();
                for (&key, entry) in &mut self.scene_shaders {
                    if let Some((w, h)) = host.node_pixel_size(host_scene::NodeId(key as u64))
                        && entry.last_size != Some((w, h))
                    {
                        entry.bake.set_size(w, h);
                        entry.last_size = Some((w, h));
                    }
                }
                let _ = host.present_with_inset();
                if let Some(events) = host.sync_a11y() {
                    self.pending_a11y.push(events);
                }
            }
            self.feed_bake();
            return Ok(());
        }
        self.arrange(tree)
    }

    pub(crate) fn dpi_changed(&mut self, tree: &Tree) -> Result<()> {
        // SAFETY: WM_DPICHANGED names our live root HWND.
        let dpi = unsafe { GetDpiForWindow(self.window) }.max(96);
        let fonts = Fonts::new(dpi, self.preferences.text_scale)?;
        let ui_fonts = self.appearance.font.as_ref().and_then(|requested| {
            AppFonts::resolve(
                self.window,
                &self.assets,
                &fonts,
                &self.font_registry,
                requested,
            )
        });
        let font = ui_fonts
            .as_ref()
            .map_or_else(|| fonts.get(FontRole::Body), AppFonts::body);
        for view in self.views.values_mut() {
            view.font(font);
        }
        if let Some(status) = &self.status {
            status.font(font);
        }
        self.font = font;
        self.fonts = fonts;
        self.ui_fonts = ui_fonts;
        self.overlays.set_dark(self.palette.dark());
        self.scroll_position =
            ((i64::from(self.scroll_position) * i64::from(dpi)) / i64::from(self.dpi)) as i32;
        self.dpi = dpi;
        // Icon widths and fonts are part of every layout fingerprint.
        self.prints.clear();
        if self.scene_host.is_some() {
            let bar_height = self.arrange_status_height()?;
            self.status_height_px = bar_height;
            if let Some(host) = &self.scene_host
                && let Ok(mut host) = host.inner().try_borrow_mut()
            {
                host.set_dpi(self.dpi);
                host.set_backdrop_colorref(self.palette.background());
                host.set_bottom_inset_px(bar_height);
                host.layout_to_client_with_inset();
                let _ = host.present_with_inset();
                if let Some(events) = host.sync_a11y() {
                    self.pending_a11y.push(events);
                }
            }
            self.refresh_scene_shaders(tree, true)?;
            self.feed_bake();
            self.sync_overlays(tree)?;
            return Ok(());
        }
        for view in self.views.values() {
            if let Some(scene) = &view.scene
                && let Ok(mut host) = scene.inner().try_borrow_mut()
            {
                host.set_dpi(self.dpi);
                let _ = host.present();
            }
        }
        self.arrange(tree)?;
        self.sync_overlays(tree)?;
        self.reveal_focus(tree, true)
    }

    pub(crate) fn display_preferences(
        &mut self,
        tree: &Tree,
        preferences: DisplayPreferences,
    ) -> Result<()> {
        let old = self.preferences;
        self.preferences = preferences;
        self.propagate_scene_tokens();
        if old.text_scale != preferences.text_scale {
            self.dpi_changed(tree)
        } else {
            self.resize(tree)
        }
    }

    pub(crate) fn theme_changed(&mut self, tree: &Tree) -> Result<()> {
        theme::refresh_policy();
        self.palette = Palette::new(&self.appearance, self.window);
        self.repaint = true;
        self.restyle(tree)?;
        self.sync_ground()?;
        self.dpi_changed(tree)
    }

    pub(crate) fn appearance(&self) -> &Appearance {
        &self.appearance
    }

    /// Snapshot effective `SystemFacts` for this surface's palette, display
    /// preferences, and DPI.
    pub(crate) fn system_facts(&self) -> crate::scene::system_facts::SystemFacts {
        crate::scene::system_facts::SystemFacts::from_surface(
            &self.palette,
            self.preferences,
            self.dpi,
        )
    }

    /// Derive the surface's single host-owned `SceneTokens` table (including
    /// any valid packaged app font) and propagate it to `scene_host`,
    /// `overlays`, and all embedded `Control::Scene`s with zero Roc turns.
    pub(crate) fn scene_tokens(&self, font_loaded: bool) -> crate::scene::tokens::SceneTokens {
        let mut facts = self.system_facts();
        if font_loaded && let Some(font) = &self.appearance.font {
            facts.ui_font.clone_from(&font.family);
        }
        crate::scene::tokens::SceneTokens::from_system_facts(&facts)
    }

    pub(crate) fn propagate_scene_tokens(&mut self) {
        let mut any_font_loaded = false;
        if let Some(scene) = &self.scene_host
            && let Ok(mut host) = scene.inner().try_borrow_mut()
        {
            let font_loaded = self
                .appearance
                .font
                .as_ref()
                .is_some_and(|f| host.ensure_font_asset(&f.asset));
            any_font_loaded |= font_loaded;
            host.set_tokens(self.scene_tokens(font_loaded));
            let _ = host.present_with_inset_if_dirty();
        }
        for view in self.views.values() {
            if let Some(scene) = &view.scene
                && let Ok(mut host) = scene.inner().try_borrow_mut()
            {
                let font_loaded = self
                    .appearance
                    .font
                    .as_ref()
                    .is_some_and(|f| host.ensure_font_asset(&f.asset));
                any_font_loaded |= font_loaded;
                host.set_tokens(self.scene_tokens(font_loaded));
                let _ = host.present_if_dirty();
            }
        }
        let tokens = self.scene_tokens(any_font_loaded);
        self.overlays.set_tokens(tokens);
    }

    #[cfg(test)]
    pub(crate) fn set_assets(&mut self, assets: PathBuf) {
        self.assets = assets.clone();
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.set_assets_dir(assets);
        }
    }

    pub(crate) fn clear_children(&mut self) {
        self.cards = backdrops::CardBackdrops::default();
        self.ole_drop = None;
        self.overlays.dismiss_all();
        self.overlays.clear_attr_tooltips();
        self.overlay_keys.clear();
        self.clear_scene_state();
        self.views.clear();
        self.handles.clear();
        self.poll_views.clear();
        self.default_buttons.clear();
        self.status = None;
        self.status_height_px = 0;
    }

    pub(super) fn clear_scene_state(&mut self) {
        self.scene_host = None;
        self.scene_root = None;
        self.scene_drop_targets.clear();
        self.active_scene_drop.set(None);
        self.scene_images.clear();
        self.scene_assets.clear();
        self.scene_rasters.clear();
        self.scene_shader_keys.clear();
        self.scene_shaders.clear();
    }
}

impl Drop for Surface {
    fn drop(&mut self) {
        self.clear_children();
        self.bake = None;
        theme::ground::forget(self.window);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire_builder::Commands;

    fn appearance_assets() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .join("examples")
            .join("appearance")
            .join("assets")
    }

    fn sync_surface(surface: &mut Surface, tree: &Tree, content: Key, status: Option<Key>) {
        let mut scopes = BTreeMap::new();
        for (k, _) in tree.nodes() {
            scopes.insert(k, ROOT);
        }
        let wrapper = match status {
            Some(wrapper_key) => WindowDeclaration::read(tree, Some(wrapper_key), content).unwrap(),
            None => WindowDeclaration::read(tree, None, content).unwrap(),
        };
        let empty = BTreeMap::new();
        surface
            .sync_guarded(tree, wrapper, &scopes, ROOT, Appearance::default(), &empty)
            .unwrap();
    }

    #[test]
    fn multiline_values_preserve_spacing_and_empty_lines() {
        assert_eq!(
            canonical_lines("first\r\n  second\r\n\r\n"),
            "first\n  second\n\n"
        );
        assert_eq!(
            canonical_lines("first\rsecond\r\nthird"),
            "first\nsecond\nthird"
        );
    }

    #[test]
    fn top_level_prim_box_mounts_zero_views_resizes_handles_dpi_status_inset_and_captures() {
        crate::window::register_test_class();
        let window = crate::window::create_window("single-surface").unwrap();
        // SAFETY: Resize test HWND on this UI thread.
        unsafe {
            MoveWindow(window.0, 0, 0, 320, 240, 0);
        }
        let mut tree = Tree::new();
        let mut cmds = Commands::new();
        cmds.element(1, 0, 0, "prim-box")
            .attr(1, "layout-w", Some("100%"))
            .attr(1, "layout-h", Some("100%"))
            .attr(1, "fill", Some("#204080FF"))
            .element(2, 1, 0, "prim-text")
            .text(3, 2, 0, "Hello Single Surface");
        cmds.apply(&mut tree).unwrap();
        let root_key = tree.key(1).unwrap();

        let mut surface = Surface::new(
            window.0,
            DisplayPreferences {
                text_scale: 1.0,
                animations: true,
            },
            FontRegistry::default(),
        )
        .unwrap();
        sync_surface(&mut surface, &tree, root_key, None);

        assert!(surface.has_scene_host());
        assert!(
            surface.views.is_empty(),
            "single-surface window must have 0 child control views"
        );

        // Deterministic, non-blank capture containing the root fill color (#204080 -> BGRA [0x80, 0x40, 0x20, 0xFF]).
        let (w1, h1, frame1) = surface.capture_bgra(160, 120).unwrap();
        let (w2, h2, frame2) = surface.capture_bgra(160, 120).unwrap();
        assert_eq!((w1, h1), (160, 120));
        assert_eq!((w2, h2), (160, 120));
        assert_eq!(frame1, frame2);
        let corner = (110 * 160 + 150) * 4;
        assert_eq!(&frame1[corner..corner + 4], &[0x80, 0x40, 0x20, 0xFF]);

        // Incremental 1-node #text change updates via fast path without dropping the host.
        let mut text_edit = Commands::new();
        text_edit.set_text(3, "Updated Single Surface");
        text_edit.apply(&mut tree).unwrap();
        let changes = tree.take_changes();
        let mut scopes = BTreeMap::new();
        for (k, _) in tree.nodes() {
            scopes.insert(k, ROOT);
        }
        let wrapper = WindowDeclaration::read(&tree, None, root_key).unwrap();
        let empty = BTreeMap::new();
        surface
            .sync_changed_guarded(
                &tree,
                wrapper,
                &scopes,
                ROOT,
                Appearance::default(),
                &changes,
                &empty,
            )
            .unwrap();
        assert!(surface.has_scene_host());
        assert!(surface.views.is_empty());

        // Resize & DPI change succeed cleanly.
        // SAFETY: Resize test HWND on this UI thread.
        unsafe {
            MoveWindow(window.0, 0, 0, 420, 300, 0);
        }
        surface.resize(&tree).unwrap();
        surface.dpi_changed(&tree).unwrap();
        let (rw, rh, resized_frame) = surface.capture_bgra(200, 150).unwrap();
        assert_eq!((rw, rh), (200, 150));
        assert!(resized_frame.iter().any(|&b| b != 0));

        // Mount a StatusBar wrapper alongside a top-level prim-box root: reserves bottom inset.
        let mut with_status = Tree::new();
        let mut sc = Commands::new();
        sc.element(10, 0, 0, "ui-window")
            .element(11, 10, 0, "ui-window-content")
            .element(12, 11, 0, "prim-box")
            .attr(12, "layout-w", Some("100%"))
            .attr(12, "layout-h", Some("100%"))
            .attr(12, "fill", Some("#305090FF"))
            .element(13, 10, 0, "ui-status-bar")
            .attr(13, "text", Some("Ready"));
        sc.apply(&mut with_status).unwrap();
        let wrapper_key = with_status.key(10).unwrap();
        let content_key = with_status.key(12).unwrap();
        sync_surface(&mut surface, &with_status, content_key, Some(wrapper_key));
        assert!(surface.has_scene_host());
        assert!(surface.status.is_some());
        assert!(
            surface.status_height_px > 0,
            "status bar must reserve positive height"
        );
        let inset = surface
            .scene_host
            .as_ref()
            .unwrap()
            .inner()
            .borrow()
            .bottom_inset_px();
        assert_eq!(inset, surface.status_height_px);
    }

    #[test]
    fn prim_image_raster_asset_and_scene_shaders_render_in_top_level_scene_host() {
        crate::shader::register_for_tests();
        crate::shader::configure(true);
        crate::window::register_test_class();
        let window = crate::window::create_window("scene-media").unwrap();
        // SAFETY: Give the test HWND a concrete client area for shader layout sizing.
        unsafe {
            MoveWindow(window.0, 0, 0, 320, 320, 0);
        }

        let mut tree = Tree::new();
        let mut cmds = Commands::new();
        cmds.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-w", Some("100%"))
            .attr(1, "layout-h", Some("100%"))
            // 1. RasterBridge `prim-image` (`spec-kind="image"`)
            .element(2, 1, 0, "prim-image")
            .attr(2, "spec-kind", Some("image"))
            .attr(2, "layout-w", Some("40"))
            .attr(2, "layout-h", Some("40"))
            .attr(2, "image-fit", Some("fill"))
            // 2. Packaged asset `prim-image` (`spec-kind="asset-image"`)
            .element(3, 1, 0, "prim-image")
            .attr(3, "spec-kind", Some("asset-image"))
            .attr(3, "asset", Some("appearance.png"))
            .attr(3, "layout-w", Some("40"))
            .attr(3, "layout-h", Some("40"))
            // 3. Card ShaderSurface (`prim-box` with `backdrop="shader\nglow.cso\n..."`)
            .element(4, 1, 0, "prim-box")
            .attr(4, "backdrop", Some("shader\nglow.cso\nhue=0.6\nstrength=1"))
            .attr(4, "radius", Some("8"))
            .attr(4, "layout-w", Some("64"))
            .attr(4, "layout-h", Some("48"))
            // 4. `shader-view` (`prim-image` with `spec-kind="shader-view"`)
            .element(5, 1, 0, "prim-image")
            .attr(5, "spec-kind", Some("shader-view"))
            .attr(5, "shader", Some("glow.cso"))
            .attr(5, "parameters", Some("hue=0.6\nstrength=1\ndark=0"))
            .attr(5, "layout-w", Some("64"))
            .attr(5, "layout-h", Some("48"));
        cmds.apply(&mut tree).unwrap();

        let root_key = tree.key(1).unwrap();
        let img_key = tree.key(2).unwrap();
        let asset_key = tree.key(3).unwrap();
        let card_key = tree.key(4).unwrap();
        let view_key = tree.key(5).unwrap();

        let mut surface = Surface::new(
            window.0,
            DisplayPreferences {
                text_scale: 1.0,
                animations: true,
            },
            FontRegistry::default(),
        )
        .unwrap();
        surface.set_assets(appearance_assets());
        sync_surface(&mut surface, &tree, root_key, None);

        // Deliver a solid orange 2x2 raster via `set_raster` + `sync_rasters`.
        let orange = Arc::new(Pixels::from_rgba(2, 2, [0xE0, 0x70, 0x10, 0xFF].repeat(4)).unwrap());
        surface.set_raster(img_key, Some(orange));
        assert!(surface.rasters_pending());
        surface.sync_rasters(&tree).unwrap();
        assert!(!surface.rasters_pending());

        // Verify `prim-image` raster and `asset-image` PNG both uploaded bitmaps into SceneHost.
        {
            let host = surface.scene_host.as_ref().unwrap().inner().borrow();
            assert_eq!(
                host.node_image_natural_size(host_scene::NodeId(img_key as u64)),
                Some((2, 2))
            );
            let asset_size = host.node_image_natural_size(host_scene::NodeId(asset_key as u64));
            assert!(
                asset_size.is_some_and(|(w, h)| w > 0 && h > 0),
                "expected decoded appearance.png in SceneHost, got {asset_size:?}"
            );
        }

        // Poll shader worker until both card ShaderSurface and shader-view finish baking.
        let start = std::time::Instant::now();
        while !crate::shader::ready()
            || surface.shader_status(card_key).unwrap() == "pending"
            || surface.shader_status(view_key).unwrap() == "pending"
        {
            surface.poll_shaders();
            assert!(
                start.elapsed() < std::time::Duration::from_secs(30),
                "scene shaders did not finish baking"
            );
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        surface.poll_shaders();

        assert_eq!(surface.shader_status(card_key).unwrap(), "rendered");
        assert_eq!(surface.shader_status(view_key).unwrap(), "rendered");
        let _ = surface.shader_pixel(view_key, 4, 4).unwrap();
        {
            let host = surface.scene_host.as_ref().unwrap().inner().borrow();
            assert!(
                host.node_image_natural_size(host_scene::NodeId(card_key as u64))
                    .is_some(),
                "card ShaderSurface synthetic image must receive baked shader pixels"
            );
            assert!(
                host.node_image_natural_size(host_scene::NodeId(view_key as u64))
                    .is_some(),
                "shader-view prim-image must receive baked shader pixels"
            );
        }

        // Capture confirms the orange `prim-image` pixel landed in BGRA order ([0x10, 0x70, 0xE0, 0xFF]).
        let (_, _, cap) = surface.capture_bgra(200, 220).unwrap();
        let px = (10 * 200 + 10) * 4;
        assert_eq!(&cap[px..px + 4], &[0x10, 0x70, 0xE0, 0xFF]);
    }

    #[test]
    fn top_level_scene_ole_drop_target_registers_hit_tests_and_highlights() {
        let _ole = crate::win32::com::Apartment::ole().expect("OleInitialize");
        crate::window::register_test_class();
        let window = crate::window::create_window("scene-drop").unwrap();
        // SAFETY: Size test window on this UI thread.
        unsafe {
            MoveWindow(window.0, 0, 0, 320, 240, 0);
        }

        let mut tree = Tree::new();
        let mut cmds = Commands::new();
        cmds.element(1, 0, 0, "prim-box")
            .attr(1, "layout-dir", Some("column"))
            .attr(1, "layout-w", Some("100%"))
            .attr(1, "layout-h", Some("100%"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "spec-kind", Some("file-drop-target"))
            .attr(2, "a11y-name", Some("Drop Files Here"))
            .attr(2, "layout-w", Some("160"))
            .attr(2, "layout-h", Some("80"))
            .listen(2, 9, "drop");
        cmds.apply(&mut tree).unwrap();
        let root_key = tree.key(1).unwrap();
        let drop_key = tree.key(2).unwrap();

        let mut surface = Surface::new(
            window.0,
            DisplayPreferences {
                text_scale: 1.0,
                animations: true,
            },
            FontRegistry::default(),
        )
        .unwrap();
        sync_surface(&mut surface, &tree, root_key, None);
        assert!(surface.views.is_empty());

        // OLE IDropTarget registers even with 0 child HWNDs because `scene_drop_targets` is non-empty.
        surface.register_file_drop(false);
        assert!(surface.ole_drop.is_some());

        // Hit-testing inside vs outside the scene drop target.
        let pt = surface.spec_drop_point(&tree, Some(drop_key)).unwrap();
        assert_eq!(surface.drop_target(&tree, pt), Some(drop_key));
        assert_eq!(surface.drop_target(&tree, POINT { x: 250, y: 180 }), None);

        // Toggling active drop highlight updates state and clears cleanly.
        surface.set_scene_drop_active(Some(drop_key));
        assert_eq!(surface.active_scene_drop_target(), Some(drop_key));
        surface.set_scene_drop_active(None);
        assert_eq!(surface.active_scene_drop_target(), None);

        // Removing the drop target revokes OLE IDropTarget.
        let mut remove_cmds = Commands::new();
        remove_cmds.remove(2);
        remove_cmds.apply(&mut tree).unwrap();
        let changes = tree.take_changes();
        let mut scopes = BTreeMap::new();
        for (k, _) in tree.nodes() {
            scopes.insert(k, ROOT);
        }
        let wrapper = WindowDeclaration::read(&tree, None, root_key).unwrap();
        let empty = BTreeMap::new();
        let changed = surface
            .sync_changed_guarded(
                &tree,
                wrapper,
                &scopes,
                ROOT,
                Appearance::default(),
                &changes,
                &empty,
            )
            .unwrap();
        assert!(
            changed,
            "removing last drop target must signal register_file_drop refresh"
        );
        surface.register_file_drop(false);
        assert!(surface.ole_drop.is_none());
    }

    #[test]
    fn ui_window_scroll_canvas_tree_and_dialog_mount_single_surface_zero_views() {
        crate::window::register_test_class();
        let window = crate::window::create_window("ui-single-surface").unwrap();
        // SAFETY: Give the test window concrete bounds on this UI thread.
        unsafe {
            MoveWindow(window.0, 0, 0, 640, 480, 0);
        }

        // 1. Ui.window shape (`ui-window` -> `ui-window-content` -> `prim-scroll` -> `prim-box` +
        //    `prim-canvas` + `tree-view` with `ui-tree-node`) runs on one SceneHost with 0 views.
        let mut tree = Tree::new();
        let mut cmds = Commands::new();
        cmds.element(1, 0, 0, "ui-window")
            .element(2, 1, 0, "ui-window-content")
            .element(3, 2, 0, "prim-scroll")
            .attr(3, "layout-w", Some("100%"))
            .attr(3, "layout-h", Some("100%"))
            .attr(3, "spec-kind", Some("window-scroll"))
            .element(4, 3, 0, "prim-box")
            .element(5, 4, 0, "prim-canvas")
            .attr(5, "layout-w", Some("200"))
            .attr(5, "layout-h", Some("120"))
            .element(6, 4, 1, "prim-box")
            .attr(6, "spec-kind", Some("tree-view"))
            .element(7, 6, 0, "ui-tree-node")
            .attr(7, "key", Some("docs"))
            .attr(7, "label", Some("Documents"))
            .attr(7, "parent", Some(""))
            .attr(7, "expanded", Some("false"));
        cmds.apply(&mut tree).unwrap();
        let win_key = tree.key(1).unwrap();
        let content_key = tree.key(2).unwrap();
        let canvas_key = tree.key(5).unwrap();

        let mut surface = Surface::new(
            window.0,
            DisplayPreferences {
                text_scale: 1.0,
                animations: true,
            },
            FontRegistry::default(),
        )
        .unwrap();
        sync_surface(&mut surface, &tree, content_key, Some(win_key));
        assert!(
            surface.has_scene_host(),
            "Ui.window must mount on top-level SceneHost"
        );
        assert!(
            surface.views.is_empty(),
            "Ui.window single-surface mode must create 0 child HWNDs"
        );

        // Canvas without explicit `canvas-focus-ring` gets live SceneTokens focus ring colors.
        let canvas_id = host_scene::NodeId(canvas_key as u64);
        let light_ring = surface
            .scene_host
            .as_ref()
            .unwrap()
            .inner()
            .borrow()
            .canvas_focus_ring_debug(canvas_id)
            .unwrap();
        let dark_appearance = Appearance::parse("dark;system;system;system").unwrap();
        let wrapper = WindowDeclaration::read(&tree, Some(win_key), content_key).unwrap();
        let mut scopes = BTreeMap::new();
        for (k, _) in tree.nodes() {
            scopes.insert(k, ROOT);
        }
        let empty = BTreeMap::new();
        surface
            .sync_guarded(&tree, wrapper, &scopes, ROOT, dark_appearance, &empty)
            .unwrap();
        let dark_ring = surface
            .scene_host
            .as_ref()
            .unwrap()
            .inner()
            .borrow()
            .canvas_focus_ring_debug(canvas_id)
            .unwrap();
        assert_ne!(
            light_ring, dark_ring,
            "canvas focus ring must update automatically from SceneTokens on light/dark switch"
        );

        // 2. Ui.dialog shape (`ui-dialog-content` -> `prim-box`) mounts single-surface with 0 views
        //    and measures its natural height in `dialog_size`.
        let dlg_win = crate::window::create_window("ui-dialog-single-surface").unwrap();
        let mut dlg_tree = Tree::new();
        let mut dcmds = Commands::new();
        dcmds
            .element(10, 0, 0, "ui-dialog-content")
            .element(11, 10, 0, "prim-box")
            .attr(11, "layout-w", Some("100%"))
            .attr(11, "layout-pad", Some("20,20,20,20"))
            .element(12, 11, 0, "prim-box")
            .attr(12, "layout-h", Some("180"));
        dcmds.apply(&mut dlg_tree).unwrap();
        let dlg_content = dlg_tree.key(10).unwrap();
        let mut dlg_surface = Surface::new(
            dlg_win.0,
            DisplayPreferences {
                text_scale: 1.0,
                animations: true,
            },
            FontRegistry::default(),
        )
        .unwrap();
        sync_surface(&mut dlg_surface, &dlg_tree, dlg_content, None);
        assert!(dlg_surface.has_scene_host());
        assert!(dlg_surface.views.is_empty());
        let (dlg_w, dlg_h) = dlg_surface.dialog_size(&dlg_tree);
        assert!(dlg_w > 0);
        assert!(
            dlg_h >= scale(dlg_surface.dpi, 220),
            "dialog_size must measure single-surface prim-box content height (20+180+20=220 DIP), got {dlg_h}px"
        );
    }
}
