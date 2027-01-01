mod focus;
mod spec;
mod sync;

pub(crate) use focus::{DefaultButtonTarget, canonical_lines};
pub(crate) use spec::{
    spec_radio_choice_target, spec_scene_click_target, spec_scene_key_target, spec_scene_text_edit,
    spec_tabs_choice_target,
};

use crate::Result;
use crate::backdrop::{Backdrop, Material};
use crate::controls::progress::Progress;
use crate::display_preferences::DisplayPreferences;
use crate::native;
use crate::raster::Pixels;
use crate::scene::overlay::bridge::OverlayBridge;
use crate::shader::{self, BackdropBake, Inputs as ShaderInputs};
use crate::style::{
    Appearance, AppearanceFont,
    native::{FontRole, Fonts, Palette},
};
use crate::theme::{self, Brushes};
use crate::typeface::{FontRegistry, PackagedFont, Typeface};
use crate::win32::{set_text, window_text};
use crate::window_chrome::WindowDeclaration;
use crate::wire::{Changes, Key, Kind, Node, ROOT, Tree, enabled_flag};
use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    GetActiveWindow, GetFocus, IsWindowEnabled, SetFocus,
};
use windows_sys::Win32::UI::WindowsAndMessaging::*;

/// App-wide packaged body font handle for the window's native status bar.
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
    brushes: Brushes,
    /// The dark state last applied to the window frame.
    framed: Option<bool>,
    repaint: bool,
    dpi: u32,
    preferences: DisplayPreferences,
    assets: PathBuf,
    raster_inputs: BTreeMap<Key, Arc<Pixels>>,
    /// Mounted buttons marked `window-default`, for O(1) lookup and uniqueness checks.
    default_buttons: BTreeSet<Key>,
    /// Per-window Fluent 2 overlay bridge (`RocSceneOverlay` popups & tooltips).
    overlays: OverlayBridge,
    /// Wire keys in this window's subtree carrying `overlay-kind`, maintained incrementally.
    overlay_keys: BTreeSet<Key>,
    /// Active OLE `IDropTarget` registration for live drag-over highlights.
    ole_drop: Option<crate::drop_target::RegisteredDropTarget>,
    /// Image and shader rasters set since the last sync.
    raster_changes: BTreeSet<Key>,
    /// Whether this surface has had its first, full sync.
    mounted: bool,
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
    /// Deferred AccessKit UIA events queued during `sync` to be raised outside `APP` borrows.
    pending_a11y: Vec<accesskit_windows::QueuedEvents>,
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
            taskbar_progress: Progress::Idle,
            font: fonts.get(FontRole::Body),
            fonts,
            ui_fonts: None,
            font_registry,
            palette,
            appearance,
            backdrop: Backdrop::default(),
            bake: None,
            brushes: Brushes::default(),
            framed: None,
            repaint: false,
            dpi,
            preferences,
            assets,
            raster_inputs: BTreeMap::new(),
            default_buttons: BTreeSet::new(),
            overlays,
            overlay_keys: BTreeSet::new(),
            ole_drop: None,
            raster_changes: BTreeSet::new(),
            mounted: false,
            scene_host: None,
            scene_root: None,
            scene_drop_targets: BTreeSet::new(),
            active_scene_drop: Cell::new(None),
            scene_images: BTreeSet::new(),
            scene_assets: BTreeMap::new(),
            scene_rasters: BTreeMap::new(),
            scene_shader_keys: BTreeSet::new(),
            scene_shaders: BTreeMap::new(),
            pending_a11y: Vec::new(),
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

    /// Clear per-node scene/tooltip listener state when Roc executes `UNLISTEN`.
    pub(crate) fn clear_unlistened_scene_state(&mut self, key: Key, event: &str) {
        let id = host_scene::NodeId(key as u64);
        match event {
            "hover-change" | "hover" => {
                let _ = self.overlays.tooltip_pointer_leave(key);
                if let Some(host) = &self.scene_host
                    && let Ok(mut host) = host.inner().try_borrow_mut()
                {
                    host.scene_mut().clear_hover_for_node(id);
                }
            }
            "pointer-down" | "pointer-move" | "pointer-up" | "pointer-cancel" | "pointer" => {
                if let Some(host) = &self.scene_host
                    && let Ok(mut host) = host.inner().try_borrow_mut()
                {
                    host.scene_mut().clear_pointer_for_node(id);
                }
            }
            "focus-change" | "blur" => {
                let _ = self.overlays.tooltip_blur(key);
            }
            "size" => {
                if let Some(host) = &self.scene_host
                    && let Ok(mut host) = host.inner().try_borrow_mut()
                {
                    host.scene_mut().set_observes_size(id, false);
                }
            }
            _ => {}
        }
    }

    /// Compare an incrementally synced surface against a fresh mount of the
    /// same wire tree (used by `ROC_WINDOWS_SPEC_VERIFY=fresh`).
    pub(crate) fn verify_matches(&self, fresh: &Self, tree: &Tree) -> Vec<String> {
        let mut problems = Vec::new();
        if self.has_scene_host() != fresh.has_scene_host() {
            problems.push(format!(
                "scene_host mounted mismatch: synced={}, fresh={}",
                self.has_scene_host(),
                fresh.has_scene_host()
            ));
        }
        if self.status_texts(tree) != fresh.status_texts(tree) {
            problems.push(format!(
                "status_texts mismatch: synced={:?}, fresh={:?}",
                self.status_texts(tree),
                fresh.status_texts(tree)
            ));
        }
        if self.taskbar_progress != fresh.taskbar_progress {
            problems.push(format!(
                "taskbar_progress mismatch: synced={:?}, fresh={:?}",
                self.taskbar_progress, fresh.taskbar_progress
            ));
        }
        if self.default_buttons != fresh.default_buttons {
            problems.push(format!(
                "default_buttons mismatch: synced={:?}, fresh={:?}",
                self.default_buttons, fresh.default_buttons
            ));
        }
        if self.overlay_keys != fresh.overlay_keys {
            problems.push(format!(
                "overlay_keys mismatch: synced={:?}, fresh={:?}",
                self.overlay_keys, fresh.overlay_keys
            ));
        }
        if self.scene_drop_targets != fresh.scene_drop_targets {
            problems.push(format!(
                "scene_drop_targets mismatch: synced={:?}, fresh={:?}",
                self.scene_drop_targets, fresh.scene_drop_targets
            ));
        }
        problems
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

    #[cfg(test)]
    pub(crate) fn scene_node_rect(&self, key: Key) -> Option<(f64, f64, f64, f64)> {
        let host = self.scene_host.as_ref()?;
        let h = host.inner().try_borrow().ok()?;
        let r = h.scene().node(host_scene::NodeId(key as u64))?.abs_rect;
        Some((r.x0, r.y0, r.x1, r.y1))
    }

    #[cfg(test)]
    pub(crate) fn focus_scene_node(&mut self, key: Key) {
        if let Some(host) = &self.scene_host {
            let mut h = host.borrow_mut();
            let _ = h.focus_node_or_first(host_scene::NodeId(key as u64));
        }
    }

    #[cfg(test)]
    pub(crate) fn scene_node_screen_center(&self, key: Key) -> Option<POINT> {
        let host = self.scene_host.as_ref()?;
        let h = host.inner().try_borrow().ok()?;
        let rect = h.scene().node(host_scene::NodeId(key as u64))?.abs_rect;
        let scale = h.scale();
        let mut pt = POINT {
            x: (((rect.x0 + rect.x1) * 0.5) as f32 * scale).round() as i32,
            y: (((rect.y0 + rect.y1) * 0.5) as f32 * scale).round() as i32,
        };
        // SAFETY: `self.window` is live on this thread.
        unsafe { windows_sys::Win32::Graphics::Gdi::ClientToScreen(self.window, &mut pt) };
        Some(pt)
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

    pub(crate) fn register_file_drop(&mut self, root_listener: bool) {
        let accepted = root_listener || !self.scene_drop_targets.is_empty();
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

    pub(crate) fn drop_target(&self, _tree: &Tree, point: POINT) -> Option<Key> {
        let host = self.scene_host.as_ref()?;
        host.inner()
            .try_borrow()
            .ok()
            .and_then(|h| h.hit_test_drop_target(point, &self.scene_drop_targets))
    }

    /// Resolve the wire key under `target_hwnd` / `screen_pt` for a
    /// `WM_CONTEXTMENU` notification (mouse right-click or Shift+F10 keyboard).
    pub(crate) fn context_menu_hit_key(
        &self,
        _tree: &Tree,
        _target_hwnd: HWND,
        screen_pt: POINT,
    ) -> Option<Key> {
        let keyboard = screen_pt.x == -1 && screen_pt.y == -1;
        if keyboard {
            // SAFETY: Reading this thread's focused window.
            let focus = unsafe { GetFocus() };
            self.focus_key(focus)
        } else {
            let host = self.scene_host.as_ref()?;
            let h = host.inner().try_borrow().ok()?;
            h.hit_test_screen_wire_key(screen_pt)
        }
    }

    pub(crate) fn overlays(&self) -> &OverlayBridge {
        &self.overlays
    }

    pub(crate) fn overlays_mut(&mut self) -> &mut OverlayBridge {
        &mut self.overlays
    }

    /// Synchronize top-level DWM backdrop (Mica/Acrylic/Shader) and feed any
    /// active window shader backdrop bake.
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
        if ground_changed
            && let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.invalidate_backdrop_no_present();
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

    pub(crate) fn register_video(
        &self,
        key: Key,
        view: &std::rc::Rc<std::cell::RefCell<crate::video::View>>,
    ) {
        if let Some(host) = &self.scene_host {
            host.borrow_mut()
                .register_video(host_scene::NodeId(key as u64), view);
        }
    }

    pub(crate) fn shader_stats(&self) -> impl Iterator<Item = crate::scene::SceneWireEvent> + '_ {
        self.scene_shaders.iter().filter_map(|(&node, entry)| {
            let (fps, duration) = entry.bake.live()?.stats.lock().unwrap().take()?;
            Some(crate::scene::SceneWireEvent {
                node,
                event: "shader-stats",
                payload: format!("{fps},{duration}"),
            })
        })
    }

    pub(crate) fn step_shader_clock(&mut self, ms: u32) {
        for entry in self.scene_shaders.values_mut() {
            entry.bake.step(ms);
        }
    }

    pub(crate) fn poll_shaders(&mut self) {
        if let Some(bake) = &mut self.bake
            && let Some(baked) = bake.poll()
        {
            theme::ground::set_image(self.window, baked);
            if let Some(host) = &self.scene_host
                && let Ok(mut host) = host.inner().try_borrow_mut()
            {
                let _ = host.invalidate_backdrop_and_present();
            }
        }
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            let mut updated = false;
            host.clear_shader_bindings();
            for (&key, entry) in &mut self.scene_shaders {
                if let Some(live) = entry.bake.live() {
                    host.register_shader(host_scene::NodeId(key as u64), live);
                    if live.chain.lock().unwrap().is_some() {
                        entry.status = "rendered";
                    }
                }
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
            host.poll_video_frames();
            host.sync_live_shaders();
            if updated {
                let _ = host.present_with_inset_if_dirty();
            }
        }
    }

    pub(crate) fn shader_status(&self, key: Key) -> Result<&'static str> {
        self.scene_shaders
            .get(&key)
            .map(|entry| entry.status)
            .ok_or_else(|| "step requires a shader view".into())
    }

    pub(crate) fn shader_pixel(&self, key: Key, x: u32, y: u32) -> Result<[u8; 3]> {
        let entry = self
            .scene_shaders
            .get(&key)
            .ok_or("step requires a shader view")?;
        let frame = entry
            .last_frame
            .as_ref()
            .filter(|_| entry.status == "rendered")
            .ok_or("shader frame has not been committed")?;
        if x >= frame.width || y >= frame.height {
            return Err("shader pixel is outside the committed frame".into());
        }
        let index = (y as usize * frame.width as usize + x as usize) * 4;
        Ok([
            frame.bgra[index + 2],
            frame.bgra[index + 1],
            frame.bgra[index],
        ])
    }

    pub(crate) fn taskbar_progress(&self) -> Progress {
        self.taskbar_progress
    }

    pub(crate) fn status_texts(&self, tree: &Tree) -> Vec<String> {
        let Some(root) = self.scene_root.or(Some(self.content)) else {
            return Vec::new();
        };
        let Some(bar_key) = find_spec_kind(tree, root, "status-bar") else {
            return Vec::new();
        };
        let mut parts = Vec::new();
        collect_spec_kind(tree, bar_key, "status-part", &mut parts);
        let bar_rect = self.scene_host.as_ref().and_then(|host| {
            host.inner()
                .try_borrow()
                .ok()
                .and_then(|h| h.node_abs_rect_dip(host_scene::NodeId(bar_key as u64)))
        });
        let mut out = Vec::new();
        for part_key in parts {
            let node = tree.node(part_key);
            let is_primary = node.attr("spec-status-primary") == Some("true");
            if !is_primary
                && let Some((_, _, bar_x1, _)) = bar_rect
                && bar_x1 > 0.0
                && let Some((px0, _, px1, _)) = self.scene_host.as_ref().and_then(|host| {
                    host.inner()
                        .try_borrow()
                        .ok()
                        .and_then(|h| h.node_abs_rect_dip(host_scene::NodeId(part_key as u64)))
                })
                && (px1 - px0 < 1.0 || px1 > bar_x1 + 1.0)
            {
                continue;
            }
            let text = node
                .attr("spec-text")
                .map(str::to_owned)
                .unwrap_or_else(|| collect_subtree_text(tree, part_key));
            out.push(text);
        }
        out
    }

    #[cfg(test)]
    pub(crate) fn reference(&mut self, tree: &Tree, op: u8, key: Key) -> Result<()> {
        self.reference_guarded(tree, op, key, false, false, false)
    }

    pub(crate) fn reference_guarded(
        &mut self,
        tree: &Tree,
        op: u8,
        key: Key,
        focus_changed: bool,
        native_dirty: bool,
        allow_background: bool,
    ) -> Result<()> {
        let active = self.active();
        let can_focus = active || allow_background;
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
                }
            }
            return Ok(());
        }
        if op == 2
            && can_focus
            && !focus_changed
            && let Some(host) = &self.scene_host
        {
            let mut h = host.borrow_mut();
            if let Some(events) = h.clear_focus() {
                self.pending_a11y.push(events);
            }
            return Ok(());
        }
        if matches!(op, 1 | 3 | 5) && can_focus && !focus_changed {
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
                if active {
                    // SAFETY: The top-level scene window is live and active on this UI thread.
                    unsafe { SetFocus(self.window) };
                }
            }
        }
        Ok(())
    }

    /// Re-lay out and re-present the single-surface scene.
    pub(crate) fn arrange(&mut self, tree: &Tree) -> Result<()> {
        if let Some(host) = &self.scene_host {
            let mut host = host.borrow_mut();
            host.set_dpi(self.dpi);
            host.set_bottom_inset_px(0);
            let _ = host.present_with_inset();
            if let Some(events) = host.sync_a11y() {
                self.pending_a11y.push(events);
            }
        }
        let empty = BTreeSet::new();
        self.sync_scene_media(tree, &empty, &empty, true)?;
        self.feed_bake();
        Ok(())
    }

    /// Resize and re-lay out the surface (called on `WM_SIZE` and display
    /// preference changes): re-layouts the scene, refreshes shader card/view
    /// bake sizes, re-presents, and updates the window backdrop bake.
    pub(crate) fn resize(&mut self, _tree: &Tree) -> Result<()> {
        if let Some(host) = &self.scene_host {
            let mut host = host.borrow_mut();
            host.set_dpi(self.dpi);
            host.set_bottom_inset_px(0);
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
        Ok(())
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
        self.font = font;
        self.fonts = fonts;
        self.ui_fonts = ui_fonts;
        self.overlays.set_dark(self.palette.dark());
        self.dpi = dpi;
        if let Some(host) = &self.scene_host
            && let Ok(mut host) = host.inner().try_borrow_mut()
        {
            host.set_dpi(self.dpi);
            host.set_backdrop_colorref(self.palette.background());
            host.set_bottom_inset_px(0);
            host.layout_to_client_with_inset();
            let _ = host.present_with_inset();
            if let Some(events) = host.sync_a11y() {
                self.pending_a11y.push(events);
            }
        }
        self.refresh_scene_shaders(tree, true)?;
        self.feed_bake();
        self.sync_overlays(tree)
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
        self.restyle();
        self.sync_ground()?;
        self.dpi_changed(tree)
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
    /// any valid packaged app font) and propagate it to `scene_host` and
    /// `overlays` with zero Roc turns.
    pub(crate) fn scene_tokens(&self, font_loaded: bool) -> crate::scene::tokens::SceneTokens {
        let mut facts = self.system_facts();
        if font_loaded && let Some(font) = &self.appearance.font {
            facts.ui_font.clone_from(&font.family);
        }
        let mut tokens = crate::scene::tokens::SceneTokens::from_system_facts(&facts);
        tokens.density = self.appearance.density;
        tokens
    }

    pub(crate) fn propagate_scene_tokens(&mut self) {
        let mut font_loaded = false;
        if let Some(scene) = &self.scene_host
            && let Ok(mut host) = scene.inner().try_borrow_mut()
        {
            font_loaded = self
                .appearance
                .font
                .as_ref()
                .is_some_and(|f| host.ensure_font_asset(&f.asset));
            host.set_tokens(self.scene_tokens(font_loaded));
            let _ = host.present_with_inset_if_dirty();
        }
        let tokens = self.scene_tokens(font_loaded);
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
        self.ole_drop = None;
        self.overlays.dismiss_all();
        self.overlays.clear_attr_tooltips();
        self.overlay_keys.clear();
        self.clear_scene_state();
        self.default_buttons.clear();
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

fn find_spec_kind(tree: &Tree, key: Key, target: &str) -> Option<Key> {
    if !tree.contains(key) {
        return None;
    }
    let node = tree.node(key);
    if node.attr("spec-kind") == Some(target) {
        return Some(key);
    }
    for &child in &node.children {
        if let Some(found) = find_spec_kind(tree, child, target) {
            return Some(found);
        }
    }
    None
}

fn collect_spec_kind(tree: &Tree, key: Key, target: &str, out: &mut Vec<Key>) {
    if !tree.contains(key) {
        return;
    }
    let node = tree.node(key);
    if node.attr("spec-kind") == Some(target) {
        out.push(key);
    }
    for &child in &node.children {
        collect_spec_kind(tree, child, target, out);
    }
}

fn collect_subtree_text(tree: &Tree, key: Key) -> String {
    let mut out = String::new();
    fn visit(tree: &Tree, key: Key, out: &mut String) {
        if !tree.contains(key) {
            return;
        }
        let node = tree.node(key);
        if matches!(&node.kind, Kind::Text) {
            out.push_str(&node.text);
        } else if let Some(text) = node.attr("text") {
            out.push_str(text);
        }
        for &child in &node.children {
            visit(tree, child, out);
        }
    }
    visit(tree, key, &mut out);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire_builder::Commands;

    fn example_assets() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .join("examples")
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

        // Mount a single-surface Fluent status bar inside the window frame:
        // status_texts() inspects spec-kind="status-bar" / "status-part" nodes
        // and omits non-primary panes that overflow narrow windows.
        let mut with_status = Tree::new();
        let mut sc = Commands::new();
        sc.element(10, 0, 0, "ui-window")
            .element(11, 10, 0, "ui-window-content")
            .element(12, 11, 0, "prim-box")
            .attr(12, "layout-dir", Some("column"))
            .attr(12, "layout-w", Some("100%"))
            .attr(12, "layout-h", Some("100%"))
            .element(13, 12, 0, "prim-box")
            .attr(13, "layout-grow", Some("1"))
            .attr(13, "fill", Some("#305090FF"))
            .element(14, 12, 0, "prim-box")
            .attr(14, "spec-kind", Some("status-bar"))
            .attr(14, "layout-dir", Some("row"))
            .attr(14, "layout-w", Some("100%"))
            .attr(14, "layout-h", Some("@size.status-bar-h"))
            .element(15, 14, 0, "prim-box")
            .attr(15, "spec-kind", Some("status-part"))
            .attr(15, "spec-status-primary", Some("true"))
            .attr(15, "spec-text", Some("Ready"))
            .attr(15, "layout-grow", Some("1"))
            .attr(15, "layout-min-w", Some("72"))
            .element(16, 14, 0, "prim-box")
            .attr(16, "spec-kind", Some("status-part"))
            .attr(16, "spec-text", Some("0 unread"))
            .attr(16, "layout-w", Some("128"))
            .attr(16, "layout-shrink", Some("0"));
        sc.apply(&mut with_status).unwrap();
        let wrapper_key = with_status.key(10).unwrap();
        let content_key = with_status.key(12).unwrap();
        sync_surface(&mut surface, &with_status, content_key, Some(wrapper_key));
        assert!(surface.has_scene_host());
        assert_eq!(
            surface.status_texts(&with_status),
            vec!["Ready", "0 unread"]
        );
    }

    #[test]
    fn animated_shader_presents_without_baking_and_sleeps_when_hidden() {
        crate::shader::register_for_tests();
        crate::window::register_test_class();
        let window = crate::window::create_window("animated-shader").unwrap();
        // SAFETY: Set a client area without showing the test HWND.
        unsafe {
            MoveWindow(window.0, 0, 0, 320, 320, 0);
        }
        let mut tree = Tree::new();
        let mut cmds = Commands::new();
        cmds.element(1, 0, 0, "prim-box")
            .attr(1, "layout-w", Some("100%"))
            .attr(1, "layout-h", Some("100%"))
            .element(2, 1, 0, "prim-image")
            .attr(2, "spec-kind", Some("shader-view"))
            .attr(2, "shader", Some("fluent/assets/glow.cso"))
            .attr(2, "parameters", Some("hue=0.5\nstrength=1"))
            .attr(2, "shader-clock", Some("running"))
            .attr(2, "shader-fps", Some("30"))
            .attr(2, "shader-stats", Some("enabled"))
            .attr(2, "layout-w", Some("64"))
            .attr(2, "layout-h", Some("48"));
        cmds.apply(&mut tree).unwrap();
        let key = tree.key(2).unwrap();
        let mut surface = Surface::new(
            window.0,
            DisplayPreferences {
                text_scale: 1.0,
                animations: true,
            },
            FontRegistry::default(),
        )
        .unwrap();
        surface.set_assets(example_assets());
        sync_surface(&mut surface, &tree, tree.key(1).unwrap(), None);
        let until = std::time::Instant::now() + std::time::Duration::from_secs(15);
        while surface.shader_status(key).unwrap() == "pending" {
            surface.poll_shaders();
            assert!(std::time::Instant::now() < until);
            std::thread::sleep(std::time::Duration::from_millis(5));
        }
        assert_eq!(surface.shader_status(key).unwrap(), "rendered");
        assert!(surface.shader_pixel(key, 0, 0).is_err());
        let live = surface.scene_shaders[&key].bake.live().unwrap();
        let chain = live.chain.lock().unwrap().clone().unwrap();
        // SAFETY: Querying DXGI presentation counts does not bind the render context.
        let count = || unsafe { chain.GetLastPresentCount().unwrap() };
        let first = count();
        assert!(!live.visible());
        let started = std::time::Instant::now();
        live.show(true);
        while live.stats.lock().unwrap().is_none() {
            assert!(std::time::Instant::now() < until);
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        live.show(false);
        let (fps, ms) = live.stats.lock().unwrap().unwrap();
        assert!(fps.is_finite() && fps > 0.0 && (fps * ms - 1000.0).abs() < 0.01);
        // The cap schedules frame starts. A slow first Present can shorten
        // the meter's first completion-to-completion sample. Count actual
        // presents from visibility instead, allowing the first immediately.
        let presented = count() - first;
        let elapsed = started.elapsed();
        assert!(presented >= 2);
        let period = std::time::Duration::from_nanos(1_000_000_000 / 30);
        assert!(
            period * (presented - 1) <= elapsed,
            "{presented} presents in {elapsed:?} at a 30 fps cap"
        );
        std::thread::sleep(std::time::Duration::from_millis(100));
        let hidden = count();
        std::thread::sleep(std::time::Duration::from_millis(100));
        assert_eq!(count(), hidden);
    }

    #[test]
    fn prim_image_raster_asset_and_scene_shaders_render_in_top_level_scene_host() {
        crate::shader::register_for_tests();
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
            .attr(3, "asset", Some("counter/assets/counter.png"))
            .attr(3, "layout-w", Some("40"))
            .attr(3, "layout-h", Some("40"))
            // 3. Card ShaderSurface (`prim-box` with `backdrop="shader\nglow.cso\n..."`)
            .element(4, 1, 0, "prim-box")
            .attr(
                4,
                "backdrop",
                Some("shader\nfluent/assets/glow.cso\nhue=0.6\nstrength=1"),
            )
            .attr(4, "radius", Some("8"))
            .attr(4, "layout-w", Some("64"))
            .attr(4, "layout-h", Some("48"))
            // 4. `shader-view` (`prim-image` with `spec-kind="shader-view"`)
            .element(5, 1, 0, "prim-image")
            .attr(5, "spec-kind", Some("shader-view"))
            .attr(5, "shader", Some("fluent/assets/glow.cso"))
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
        surface.set_assets(example_assets());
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
                "expected decoded counter.png in SceneHost, got {asset_size:?}"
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
        let dark_appearance =
            Appearance::parse("dark;system;system;system;system;system;system;standard").unwrap();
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
    }
}
