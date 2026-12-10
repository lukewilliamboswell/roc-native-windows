use crate::Result;
use crate::window_chrome::{WindowDeclaration, elements};
use crate::wire::{Key, Kind, ROOT, Tree};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Debug, PartialEq, Eq)]
enum Title {
    App,
    Text(String),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum StartupPosition {
    #[default]
    System,
    Centered,
    At(i32, i32),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum StartupState {
    #[default]
    Normal,
    Minimized,
    Maximized,
    Fullscreen,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct Startup {
    position: StartupPosition,
    state: StartupState,
    /// The client width and height in DIP, or the system's default size.
    size: Option<(u32, u32)>,
}

/// The largest startup client side in DIP.
const MAX_STARTUP_SIDE: u32 = 16_384;

impl Startup {
    fn read(position: Option<&str>, state: Option<&str>, size: Option<&str>) -> Result<Self> {
        let size = match size {
            None | Some("system") => None,
            Some(value) => {
                let invalid = || "invalid startup window size".to_owned();
                let (width, height) = value.split_once(',').ok_or_else(invalid)?;
                let side = |text: &str| {
                    text.parse::<u32>()
                        .ok()
                        .filter(|side| (1..=MAX_STARTUP_SIDE).contains(side))
                        .ok_or_else(invalid)
                };
                Some((side(width)?, side(height)?))
            }
        };
        let position = match position {
            None | Some("system") => StartupPosition::System,
            Some("centered") => StartupPosition::Centered,
            Some(point) => {
                let invalid = || "invalid startup window position".to_owned();
                let (x, y) = point.split_once(',').ok_or_else(invalid)?;
                StartupPosition::At(
                    x.parse().map_err(|_| invalid())?,
                    y.parse().map_err(|_| invalid())?,
                )
            }
        };
        let state = match state {
            None | Some("normal") => StartupState::Normal,
            Some("minimized") => StartupState::Minimized,
            Some("maximized") => StartupState::Maximized,
            Some("fullscreen") => StartupState::Fullscreen,
            Some(_) => return Err("invalid startup window state".into()),
        };
        Ok(Self {
            position,
            state,
            size,
        })
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum WindowVisibility {
    #[default]
    Visible,
    Hidden,
    Minimized,
}

impl WindowVisibility {
    fn read(raw: Option<&str>) -> Result<Self> {
        match raw {
            None | Some("visible") => Ok(Self::Visible),
            Some("hidden") => Ok(Self::Hidden),
            Some("minimized") => Ok(Self::Minimized),
            Some(_) => Err("invalid window visibility declaration".into()),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Declaration {
    id: Key,
    wrapper: Option<Key>,
    content: Key,
    owner: Option<Key>,
    title: Title,
    request: Option<Key>,
    startup: Startup,
    visibility: WindowVisibility,
    tray: Option<Key>,
}

#[derive(Debug, PartialEq, Eq)]
struct WindowPlan {
    managed: bool,
    declarations: Vec<Declaration>,
    scopes: BTreeMap<Key, Key>,
    /// The nodes whose attributes or listeners the plan read. Tags and
    /// child lists are covered by the tree's structure revision.
    dependencies: Vec<Key>,
}

/// The last window plan, reused while every node the plan read is
/// unchanged, so a batch that edits only content costs no plan walk
/// (reconcile-9, wire-6). A batch that adds, removes or moves content
/// nodes, and leaves the child lists of the declarations alone, updates
/// the plan's scopes from the changed subtrees instead of reading it again.
#[derive(Default)]
pub(crate) struct PlanCache(Option<CachedPlan>);

struct CachedPlan {
    plan: WindowPlan,
    previous_mode: Option<bool>,
    structure: u64,
    removed: u64,
    revision: u64,
    /// What the plan read from each of `plan.dependencies`, in order.
    signatures: Vec<u64>,
    /// The child lists the plan's shape depends on: the root's, and every
    /// dependency's but a window's content root.
    shape: Vec<(Key, Vec<Key>)>,
}

impl CachedPlan {
    /// Whether every child list the plan's shape depends on, and every node
    /// it read, is as the plan saw it.
    fn shape_kept(&self, tree: &Tree) -> bool {
        self.shape.iter().all(|(key, children)| {
            tree.contains(*key) && tree.node(*key).children.iter().eq(children.iter())
        }) && self.plan.dependencies.iter().all(|&key| tree.contains(key))
    }

    /// Read the declarations again, and what the plan reads from each
    /// dependency, without walking any content: with the shape kept, the
    /// declarations' ids, wrappers, contents and owners stand, and only
    /// their chrome attributes and listeners can differ. `None` when the
    /// shape changed or a declaration is invalid, so the caller reads the
    /// plan afresh and reports exactly the error a fresh read would.
    fn redeclare(&self, tree: &Tree) -> Option<(Vec<Declaration>, Vec<u64>)> {
        if !self.shape_kept(tree) {
            return None;
        }
        let declarations = self
            .plan
            .declarations
            .iter()
            .map(|old| {
                crate::work::count(crate::work::Op::PlanVisit);
                match old.owner {
                    None => declare_window(tree, old.id, old.wrapper, self.plan.managed),
                    Some(owner) => declare_dialog(tree, old.id, old.content, owner),
                }
            })
            .collect::<Result<Vec<_>>>()
            .ok()?;
        let signatures = self
            .plan
            .dependencies
            .iter()
            .map(|&key| signature(tree, key))
            .collect();
        Some((declarations, signatures))
    }

    /// Bring the scopes up to date after a structural change that kept the
    /// plan's shape, visiting only subtrees changed since the plan was
    /// current. `false` when the change needs a fresh read: a declaration
    /// child list changed, or a window or dialog appeared in content.
    fn rescope(&mut self, tree: &Tree) -> bool {
        if !self.shape_kept(tree) {
            return false;
        }
        let since = self.revision;
        let mut scopes = std::mem::take(&mut self.plan.scopes);
        if self.removed != tree.removed_revision() {
            scopes.retain(|&key, _| tree.contains(key));
        }
        let roots: Vec<(Key, Key)> = self
            .plan
            .declarations
            .iter()
            .map(|declaration| (declaration.content, declaration.id))
            .collect();
        let declarations = &self.plan.declarations;
        let fits = roots.into_iter().all(|(content, owner)| {
            rescope(tree, content, owner, since, declarations, &mut scopes)
        });
        self.plan.scopes = scopes;
        fits
    }
}

/// Data-projected collection tags whose subtrees contain only rows, cells,
/// tree items, or options (never nested windows, dialogs, or independently
/// mounted views). Skipping them during window planning avoids thousands of
/// redundant plan visits and `scopes` entries on large tables.
fn is_data_collection(node: &crate::wire::Node) -> bool {
    match &node.kind {
        Kind::Element(tag) => {
            matches!(
                tag.as_str(),
                "ui-list-view" | "ui-data-grid" | "ui-tree-view"
            ) || (tag == "prim-box"
                && matches!(node.attr("spec-kind"), Some("combo-box" | "list-box")))
        }
        _ => false,
    }
}

/// Resolve the window scope that owns `key`: direct lookup in `scopes`, or
/// inherited from an enclosing data-collection ancestor whose subtree was
/// skipped during planning.
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn scope_of(tree: &Tree, scopes: &BTreeMap<Key, Key>, key: Key) -> Option<Key> {
    if let Some(&owner) = scopes.get(&key) {
        return Some(owner);
    }
    let mut at = tree.parent(key)?;
    loop {
        if is_data_collection(tree.node(at)) {
            return scopes.get(&at).copied();
        }
        at = tree.parent(at)?;
    }
}

/// Give every node below `key` changed since `since` the scope `owner`,
/// as `WindowPlan::visit` would. `false` on a window, on a dialog the plan
/// does not know, and on a known dialog under another owner than its
/// declaration's, which a fresh read must re-own or reject as nested.
fn rescope(
    tree: &Tree,
    key: Key,
    owner: Key,
    since: u64,
    declarations: &[Declaration],
    scopes: &mut BTreeMap<Key, Key>,
) -> bool {
    let node = tree.node(key);
    if node.subtree_revision() <= since {
        return true;
    }
    crate::work::count(crate::work::Op::PlanVisit);
    if let Kind::Element(tag) = &node.kind {
        match tag.as_str() {
            "ui-window" | "ui-windows" => return false,
            // A known dialog's body is its own declaration's content.
            "ui-dialog" => {
                return declarations
                    .iter()
                    .any(|declaration| declaration.id == key && declaration.owner == Some(owner));
            }
            _ if is_data_collection(node) => {
                scopes.insert(key, owner);
                return true;
            }
            _ => {}
        }
    }
    scopes.insert(key, owner);
    node.children
        .iter()
        .all(|&child| rescope(tree, child, owner, since, declarations, scopes))
}

/// What a window plan reads from a declaration node: every attribute but
/// the appearance and backdrop, which only the window's own sync reads, and whether it
/// has a close-request listener of which kind (`close_request` reads
/// neither its handler nor its route). Tags and children are covered by
/// the structure revision.
fn signature(tree: &Tree, key: Key) -> u64 {
    use std::hash::{Hash, Hasher};
    let node = tree.node(key);
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    for (name, value) in &node.attrs {
        if name != "appearance" && name != "backdrop" {
            (name, value).hash(&mut hasher);
        }
    }
    tree.mounted_event(key, "close-request")
        .map(|(_, listener)| listener.kind)
        .hash(&mut hasher);
    hasher.finish()
}

impl PlanCache {
    /// Make the cached plan current for `tree`, reading it again only when
    /// something it depends on changed. A dependency newer than the plan
    /// still counts as unchanged while what the plan reads from it is, so
    /// an appearance change reads no plan; a chrome change that keeps the
    /// plan's shape re-reads only the declarations. On error the old plan
    /// stays.
    fn refresh(&mut self, tree: &Tree, previous_mode: Option<bool>) -> Result<()> {
        if let Some(cached) = &mut self.0 {
            // A plan read as the first one is stricter than a later read.
            let mode = cached.previous_mode == previous_mode
                || (cached.previous_mode.is_none() && previous_mode == Some(cached.plan.managed));
            let structure = cached.structure == tree.structure_revision();
            let read = |cached: &CachedPlan| {
                cached
                    .plan
                    .dependencies
                    .iter()
                    .zip(&cached.signatures)
                    .all(|(&key, &read)| {
                        tree.contains(key)
                            && (tree.node(key).revision() <= cached.revision
                                || signature(tree, key) == read)
                    })
            };
            // `Some(None)`: the declarations stand; `Some(Some(..))`: they
            // were read again; `None`: the plan needs a fresh read.
            let declared = if !mode {
                None
            } else if read(cached) {
                Some(None)
            } else {
                cached.redeclare(tree).map(Some)
            };
            if let Some(redeclared) = declared
                && (structure || cached.rescope(tree))
            {
                if let Some((declarations, signatures)) = redeclared {
                    cached.plan.declarations = declarations;
                    cached.signatures = signatures;
                }
                cached.structure = tree.structure_revision();
                cached.removed = tree.removed_revision();
                cached.revision = tree.revision();
                return Ok(());
            }
        }
        let plan = WindowPlan::read(tree, previous_mode)?;
        let signatures = plan
            .dependencies
            .iter()
            .map(|&key| signature(tree, key))
            .collect();
        let contents: BTreeSet<Key> = plan
            .declarations
            .iter()
            .map(|declaration| declaration.content)
            .collect();
        let shape = std::iter::once(ROOT)
            .chain(elements(tree, ROOT).map(|(key, _)| key))
            .chain(plan.dependencies.iter().copied())
            .filter(|key| !contents.contains(key))
            .map(|key| (key, tree.node(key).children.iter().copied().collect()))
            .collect();
        self.0 = Some(CachedPlan {
            plan,
            previous_mode,
            structure: tree.structure_revision(),
            removed: tree.removed_revision(),
            revision: tree.revision(),
            signatures,
            shape,
        });
        Ok(())
    }

    /// The plan of the last successful refresh.
    fn plan(&self) -> Option<&WindowPlan> {
        self.0.as_ref().map(|cached| &cached.plan)
    }

    #[cfg_attr(not(windows), allow(dead_code))]
    fn scopes(&self) -> Option<&BTreeMap<Key, Key>> {
        self.plan().map(|plan| &plan.scopes)
    }
}

impl WindowPlan {
    fn read(tree: &Tree, previous_mode: Option<bool>) -> Result<Self> {
        let roots = elements(tree, ROOT).collect::<Vec<_>>();
        let collection = roots
            .iter()
            .find_map(|&(key, tag)| (tag == "ui-windows").then_some(key));
        let managed = collection.is_some();
        if previous_mode.is_some_and(|old| old != managed) {
            return Err("an app's outermost window mode cannot change while it runs".into());
        }

        let mut plan = Self {
            managed,
            declarations: Vec::new(),
            scopes: BTreeMap::new(),
            dependencies: Vec::new(),
        };
        if let Some(collection) = collection {
            if roots.len() != 1 {
                return Err("Ui.windows must be the single outermost element".into());
            }
            for (key, tag) in elements(tree, collection) {
                if tag != "ui-window" {
                    return Err(format!(
                        "Ui.windows accepts only Ui.window declarations, found {tag:?}"
                    ));
                }
                plan.window(tree, key, Some(key), true)?;
            }
            if previous_mode.is_none() && plan.declarations.is_empty() {
                return Err("Ui.windows must mount at least one window initially".into());
            }
        } else {
            let wrapper = roots
                .iter()
                .find_map(|&(key, tag)| (tag == "ui-window").then_some(key));
            if wrapper.is_some() && roots.len() != 1 {
                return Err("Ui.window must be the single outermost element".into());
            }
            plan.window(tree, ROOT, wrapper, false)?;
        }

        let mut owners = BTreeSet::new();
        for window in plan.declarations.clone() {
            plan.visit(tree, window.content, window.id, false, &mut owners)?;
            if let Some(wrapper) = window.wrapper {
                plan.scopes.insert(wrapper, window.id);
            }
        }
        Ok(plan)
    }

    fn window(&mut self, tree: &Tree, id: Key, wrapper: Option<Key>, managed: bool) -> Result<()> {
        if let Some(wrapper) = wrapper {
            // The wrapper's own attributes and listeners, and its status bar
            // and panes, which WindowDeclaration::read checks.
            self.dependencies.push(wrapper);
            for (child, tag) in elements(tree, wrapper) {
                self.dependencies.push(child);
                if tag == "ui-status-bar" {
                    self.dependencies
                        .extend(elements(tree, child).map(|(part, _)| part));
                } else if tag == "ui-tray" {
                    self.dependencies
                        .extend(elements(tree, child).map(|(part, _)| part));
                }
            }
        }
        let declaration = declare_window(tree, id, wrapper, managed)?;
        self.declarations.push(declaration);
        Ok(())
    }

    fn visit(
        &mut self,
        tree: &Tree,
        key: Key,
        owner: Key,
        in_dialog: bool,
        dialogs: &mut BTreeSet<Key>,
    ) -> Result<()> {
        crate::work::count(crate::work::Op::PlanVisit);
        let node = tree.node(key);
        match &node.kind {
            Kind::Element(tag) if tag == "ui-window" || tag == "ui-windows" => {
                return Err(format!("{tag} cannot be nested within window content"));
            }
            Kind::Element(tag) if tag == "ui-dialog" => {
                if in_dialog || !dialogs.insert(owner) {
                    return Err(
                        "only one open dialog per window is supported, with no nested dialogs"
                            .into(),
                    );
                }
                let mut children = elements(tree, key);
                let Some((body, "ui-dialog-content")) = children.next() else {
                    return Err("Ui.dialog needs a content element".into());
                };
                if children.next().is_some() {
                    return Err("Ui.dialog accepts one content element".into());
                }
                let declaration = declare_dialog(tree, key, body, owner)?;
                self.dependencies.push(key);
                self.declarations.push(declaration);
                self.scopes.insert(key, key);
                return self.visit(tree, body, key, true, dialogs);
            }
            _ => {}
        }
        self.scopes.insert(key, owner);
        if is_data_collection(node) {
            return Ok(());
        }
        for &child in &node.children {
            self.visit(tree, child, owner, in_dialog, dialogs)?;
        }
        Ok(())
    }
}

/// A window's declaration: what its wrapper's attributes and listeners
/// declare, with the status bar and panes checked.
fn declare_window(
    tree: &Tree,
    id: Key,
    wrapper: Option<Key>,
    managed: bool,
) -> Result<Declaration> {
    let chrome = WindowDeclaration::read(tree, wrapper, ROOT)?;
    let content = chrome.content;
    let tray = chrome.tray;
    let title = match wrapper.and_then(|key| tree.node(key).attr("window-title")) {
        None | Some("app") => Title::App,
        Some(raw) if raw.starts_with("text:") => Title::Text(raw[5..].into()),
        Some(_) => return Err("invalid window title declaration".into()),
    };
    let request = wrapper
        .map(|key| close_request(tree, key, managed))
        .transpose()?
        .flatten();
    let startup = Startup::read(
        wrapper.and_then(|key| tree.node(key).attr("startup-position")),
        wrapper.and_then(|key| tree.node(key).attr("startup-state")),
        wrapper.and_then(|key| tree.node(key).attr("startup-size")),
    )?;
    let visibility =
        WindowVisibility::read(wrapper.and_then(|key| tree.node(key).attr("window-visibility")))?;
    Ok(Declaration {
        id,
        wrapper,
        content,
        owner: None,
        title,
        request,
        startup,
        visibility,
        tray,
    })
}

/// A dialog's declaration, given its checked content element `body`.
fn declare_dialog(tree: &Tree, key: Key, body: Key, owner: Key) -> Result<Declaration> {
    let title = Title::Text(
        tree.node(key)
            .attr("dialog-title")
            .ok_or("Ui.dialog needs a title")?
            .into(),
    );
    let request = close_request(tree, key, true)?;
    Ok(Declaration {
        id: key,
        wrapper: None,
        content: body,
        owner: Some(owner),
        title,
        request,
        startup: Startup::default(),
        visibility: WindowVisibility::Visible,
        tray: None,
    })
}

fn close_request(tree: &Tree, key: Key, required: bool) -> Result<Option<Key>> {
    match tree.mounted_event(key, "close-request") {
        Some((_, listener)) if listener.kind == 1 => Ok(Some(key)),
        Some(_) => Err("a close-request needs a typed unit listener".into()),
        None if required => Err("managed windows and dialogs need a close-request handler".into()),
        None => Ok(None),
    }
}

/// Screen-space rectangle in virtual-screen pixels (`left <= right`, `top <= bottom`),
/// used by startup window placement clamping.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct PlacementRect {
    pub(crate) left: i32,
    pub(crate) top: i32,
    pub(crate) right: i32,
    pub(crate) bottom: i32,
}

/// Clamp `desired` into `work_area` so a restored or positioned startup window
/// is never opened off-screen (e.g. on an unplugged monitor or above a top
/// taskbar) and never exceeds the nearest monitor's work area.
///
/// - If `desired` already fits inside `work_area`, it is returned unchanged.
/// - Width and height are capped to `work_area`'s dimensions.
/// - Top-left is clamped into `[work_area.left, work_area.right - width]` and
///   `[work_area.top, work_area.bottom - height]`, keeping the title bar visible.
pub(crate) fn clamp_window_rect_to_work_area(
    desired: PlacementRect,
    work_area: PlacementRect,
) -> PlacementRect {
    let work_left = i64::from(work_area.left);
    let work_top = i64::from(work_area.top);
    let work_right = i64::from(work_area.right);
    let work_bottom = i64::from(work_area.bottom);
    let work_w = (work_right - work_left).max(0);
    let work_h = (work_bottom - work_top).max(0);

    let desired_w = (i64::from(desired.right) - i64::from(desired.left)).max(0);
    let desired_h = (i64::from(desired.bottom) - i64::from(desired.top)).max(0);

    let width = desired_w.min(work_w);
    let height = desired_h.min(work_h);

    let left = i64::from(desired.left).clamp(work_left, work_right - width);
    let top = i64::from(desired.top).clamp(work_top, work_bottom - height);

    PlacementRect {
        left: left as i32,
        top: top as i32,
        right: (left + width) as i32,
        bottom: (top + height) as i32,
    }
}

#[cfg(windows)]
mod native {
    use super::{
        Declaration, PlacementRect, PlanCache, Startup, StartupPosition, StartupState, Title,
        WindowVisibility, clamp_window_rect_to_work_area,
    };
    use crate::Result;
    use crate::display_preferences::DisplayPreferences;
    use crate::modal::{self, Modal};
    use crate::taskbar::native::Taskbar;
    use crate::typeface::FontRegistry;
    use crate::view::Surface;
    use crate::window::{create_window, window_proc};
    use crate::window_chrome::WindowDeclaration;
    use crate::window_icons::WindowIcons;
    use crate::wire::{Changes, Key, ROOT, Tree};
    use host_desktop::placement::{
        MonitorRect, PLACEMENT_DEBOUNCE_TIMER_ID, PlacementEvent, PlacementTracker, RectI32,
        STANDARD_DPI, WindowMode, WindowPlacement, placement_from_workspace_rect,
        px_to_dip_clamped,
    };
    use std::collections::{BTreeMap, BTreeSet};
    use std::ptr::null_mut;
    use std::sync::OnceLock;
    use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
    use windows_sys::Win32::Graphics::Gdi::{
        GetMonitorInfoW, HMONITOR, MONITOR_DEFAULTTONEAREST, MONITORINFO, MonitorFromPoint,
        MonitorFromRect, MonitorFromWindow,
    };
    use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
    use windows_sys::Win32::UI::HiDpi::{AdjustWindowRectExForDpi, GetDpiForWindow};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        DestroyWindow, GA_ROOT, GWL_EXSTYLE, GWL_STYLE, GetAncestor, GetClientRect,
        GetWindowLongPtrW, GetWindowPlacement, GetWindowRect, IsIconic, IsWindow, IsWindowVisible,
        KillTimer, SW_HIDE, SW_MINIMIZE, SW_RESTORE, SW_SHOW, SW_SHOWMAXIMIZED, SW_SHOWMINIMIZED,
        SW_SHOWMINNOACTIVE, SW_SHOWNORMAL, SWP_FRAMECHANGED, SWP_NOACTIVATE, SWP_NOMOVE,
        SWP_NOZORDER, SetForegroundWindow, SetTimer, SetWindowLongPtrW, ShowWindow,
        WINDOWPLACEMENT, WS_OVERLAPPEDWINDOW, WS_POPUP, WS_VSCROLL,
    };
    use windows_sys::core::w;

    type GetDpiForMonitorFn = unsafe extern "system" fn(HMONITOR, u32, *mut u32, *mut u32) -> i32;

    /// Query a monitor's effective DPI dynamically via `shcore.dll` (zero static
    /// `shcore.dll` import on `starter.exe`), falling back to `fallback_dpi`.
    fn monitor_effective_dpi(monitor: HMONITOR, fallback_dpi: u32) -> u32 {
        static GET_DPI: OnceLock<Option<GetDpiForMonitorFn>> = OnceLock::new();
        let func = *GET_DPI.get_or_init(|| {
            // SAFETY: Loading system `shcore.dll` and resolving `GetDpiForMonitor`
            // keeps it process-resident and avoids adding a static import.
            unsafe {
                let module = LoadLibraryW(w!("shcore.dll"));
                if module.is_null() {
                    return None;
                }
                let proc = GetProcAddress(module, c"GetDpiForMonitor".as_ptr().cast())?;
                Some(std::mem::transmute::<
                    unsafe extern "system" fn() -> isize,
                    GetDpiForMonitorFn,
                >(proc))
            }
        });
        if let Some(get_dpi) = func
            && !monitor.is_null()
        {
            let mut dpi_x = 0u32;
            let mut dpi_y = 0u32;
            // MDT_EFFECTIVE_DPI = 0
            // SAFETY: Valid HMONITOR and writable u32 out-pointers.
            if unsafe { get_dpi(monitor, 0, &mut dpi_x, &mut dpi_y) } == 0 && dpi_x >= 48 {
                return dpi_x;
            }
        }
        fallback_dpi.max(STANDARD_DPI)
    }

    /// Sample the current [`WindowPlacement`] of a live top-level window using
    /// `GetWindowPlacement` + `MonitorFromWindow` + `AdjustWindowRectExForDpi`.
    pub(crate) fn sample_window_placement(
        hwnd: HWND,
        cached_normal: Option<(i32, i32, u32, u32)>,
        is_fullscreen: bool,
    ) -> Option<WindowPlacement> {
        if hwnd.is_null() {
            return None;
        }
        // SAFETY: `hwnd` is a live top-level window owned by this UI thread.
        unsafe {
            let mut wp = WINDOWPLACEMENT {
                length: std::mem::size_of::<WINDOWPLACEMENT>() as u32,
                ..WINDOWPLACEMENT::default()
            };
            if GetWindowPlacement(hwnd, &mut wp) == 0 {
                return None;
            }
            let dpi = GetDpiForWindow(hwnd).max(STANDARD_DPI);
            let mode = if is_fullscreen {
                WindowMode::Fullscreen
            } else if wp.showCmd == SW_SHOWMAXIMIZED as u32 {
                WindowMode::Maximized
            } else if wp.showCmd == SW_SHOWMINIMIZED as u32 || IsIconic(hwnd) != 0 {
                WindowMode::Minimized
            } else {
                WindowMode::Normal
            };

            if mode == WindowMode::Normal {
                let mut outer = RECT::default();
                let mut client = RECT::default();
                if GetWindowRect(hwnd, &mut outer) != 0 && GetClientRect(hwnd, &mut client) != 0 {
                    let client_w = (client.right - client.left).max(1) as u32;
                    let client_h = (client.bottom - client.top).max(1) as u32;
                    return Some(WindowPlacement {
                        x: outer.left,
                        y: outer.top,
                        width: px_to_dip_clamped(client_w, dpi),
                        height: px_to_dip_clamped(client_h, dpi),
                        mode,
                        dpi,
                    });
                }
            }

            if let Some((x, y, width, height)) = cached_normal {
                return Some(WindowPlacement {
                    x,
                    y,
                    width,
                    height,
                    mode,
                    dpi,
                });
            }

            let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..MONITORINFO::default()
            };
            let mon_rect = if GetMonitorInfoW(monitor, &mut info) != 0 {
                MonitorRect {
                    monitor: RectI32 {
                        left: info.rcMonitor.left,
                        top: info.rcMonitor.top,
                        right: info.rcMonitor.right,
                        bottom: info.rcMonitor.bottom,
                    },
                    work: RectI32 {
                        left: info.rcWork.left,
                        top: info.rcWork.top,
                        right: info.rcWork.right,
                        bottom: info.rcWork.bottom,
                    },
                    dpi: monitor_effective_dpi(monitor, dpi),
                }
            } else {
                MonitorRect {
                    monitor: RectI32 {
                        left: 0,
                        top: 0,
                        right: 1920,
                        bottom: 1080,
                    },
                    work: RectI32 {
                        left: 0,
                        top: 0,
                        right: 1920,
                        bottom: 1080,
                    },
                    dpi,
                }
            };
            let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
            let extended = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            let mut frame = RECT {
                left: 0,
                top: 0,
                right: 0,
                bottom: 0,
            };
            let (nc_w, nc_h) = if AdjustWindowRectExForDpi(
                &mut frame,
                style & !WS_VSCROLL,
                0,
                extended,
                mon_rect.dpi,
            ) != 0
            {
                (
                    (frame.right - frame.left).max(0) as u32,
                    (frame.bottom - frame.top).max(0) as u32,
                )
            } else {
                (0, 0)
            };
            let ws = RectI32 {
                left: wp.rcNormalPosition.left,
                top: wp.rcNormalPosition.top,
                right: wp.rcNormalPosition.right,
                bottom: wp.rcNormalPosition.bottom,
            };
            Some(placement_from_workspace_rect(
                ws, &mon_rect, nc_w, nc_h, mode,
            ))
        }
    }

    impl From<RECT> for PlacementRect {
        fn from(rect: RECT) -> Self {
            Self {
                left: rect.left,
                top: rect.top,
                right: rect.right,
                bottom: rect.bottom,
            }
        }
    }

    impl From<PlacementRect> for RECT {
        fn from(rect: PlacementRect) -> Self {
            Self {
                left: rect.left,
                top: rect.top,
                right: rect.right,
                bottom: rect.bottom,
            }
        }
    }

    fn place_startup(hwnd: HWND, startup: Startup) -> Result<()> {
        if let Some((width, height)) = startup.size
            && startup.state != StartupState::Fullscreen
        {
            // Proposal 05 §6.2: when restoring to an explicit virtual-screen coordinate
            // on a mixed-DPI multi-monitor setup, query the target monitor's DPI before
            // computing the outer frame size so the first frame matches the saved DIPs.
            let dpi = match startup.position {
                StartupPosition::At(x, y) => {
                    // SAFETY: `MonitorFromPoint` and `GetDpiForWindow` validate inputs.
                    let target_mon =
                        unsafe { MonitorFromPoint(POINT { x, y }, MONITOR_DEFAULTTONEAREST) };
                    let fallback = unsafe { GetDpiForWindow(hwnd) }.max(STANDARD_DPI);
                    monitor_effective_dpi(target_mon, fallback)
                }
                StartupPosition::System | StartupPosition::Centered => {
                    // SAFETY: `hwnd` is a live window on this UI thread.
                    unsafe { GetDpiForWindow(hwnd) }.max(STANDARD_DPI)
                }
            };
            size_client_for_dpi(hwnd, width, height, dpi)?;
        }
        if startup.position == StartupPosition::System
            && startup.state != StartupState::Fullscreen
            && startup.size.is_none()
        {
            return Ok(());
        }
        // SAFETY: The validated HWND belongs to this thread and has yet to be shown.
        unsafe {
            let mut current = RECT::default();
            if GetWindowRect(hwnd, &mut current) == 0 {
                return Err("could not measure the startup window".into());
            }
            let cur_w = (current.right - current.left).max(0);
            let cur_h = (current.bottom - current.top).max(0);
            let probe = match startup.position {
                StartupPosition::At(x, y) => {
                    let left = x.min(i32::MAX - cur_w);
                    let top = y.min(i32::MAX - cur_h);
                    RECT {
                        left,
                        top,
                        right: left + cur_w,
                        bottom: top + cur_h,
                    }
                }
                StartupPosition::Centered | StartupPosition::System => current,
            };
            let monitor = MonitorFromRect(&probe, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..MONITORINFO::default()
            };
            if GetMonitorInfoW(monitor, &mut info) == 0 {
                return Err("could not read the startup window's monitor".into());
            }
            let mut flags = SWP_NOACTIVATE | SWP_NOZORDER;
            let bounds: RECT = if startup.state == StartupState::Fullscreen {
                let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
                if SetWindowLongPtrW(
                    hwnd,
                    GWL_STYLE,
                    ((style & !WS_OVERLAPPEDWINDOW) | WS_POPUP) as i32 as isize,
                ) == 0
                {
                    return Err("could not set the startup window's fullscreen style".into());
                }
                flags |= SWP_FRAMECHANGED;
                info.rcMonitor
            } else {
                let work = PlacementRect::from(info.rcWork);
                let desired = match startup.position {
                    StartupPosition::At(_, _) => PlacementRect::from(probe),
                    StartupPosition::System => PlacementRect::from(current),
                    StartupPosition::Centered => {
                        let work_w = (i64::from(work.right) - i64::from(work.left)).max(0);
                        let work_h = (i64::from(work.bottom) - i64::from(work.top)).max(0);
                        let width = i64::from(cur_w).min(work_w);
                        let height = i64::from(cur_h).min(work_h);
                        let left = (i64::from(work.left) + (work_w - width) / 2) as i32;
                        let top = (i64::from(work.top) + (work_h - height) / 2) as i32;
                        PlacementRect {
                            left,
                            top,
                            right: left.saturating_add(width as i32),
                            bottom: top.saturating_add(height as i32),
                        }
                    }
                };
                let clamped = clamp_window_rect_to_work_area(desired, work);
                if startup.position == StartupPosition::System
                    && clamped == PlacementRect::from(current)
                {
                    return Ok(());
                }
                clamped.into()
            };
            if !crate::native::set_window_pos(
                hwnd,
                null_mut(),
                bounds.left,
                bounds.top,
                bounds.right - bounds.left,
                bounds.bottom - bounds.top,
                flags,
            ) {
                return Err("could not place the startup window".into());
            }
        }
        Ok(())
    }

    /// Give a window a client area of `width` by `height` DIP at `dpi`.
    fn size_client_for_dpi(hwnd: HWND, width: u32, height: u32, dpi: u32) -> Result<()> {
        // SAFETY: The validated HWND belongs to this thread and has yet to be shown.
        unsafe {
            let dpi = dpi.max(STANDARD_DPI);
            let scale = |value: u32| crate::scale(dpi, value as i32);
            let mut rect = RECT {
                left: 0,
                top: 0,
                right: scale(width),
                bottom: scale(height),
            };
            let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
            let extended = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            if AdjustWindowRectExForDpi(&mut rect, style & !WS_VSCROLL, 0, extended, dpi) == 0
                || !crate::native::set_window_pos(
                    hwnd,
                    null_mut(),
                    0,
                    0,
                    rect.right - rect.left,
                    rect.bottom - rect.top,
                    SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
                )
            {
                return Err("could not size the startup window".into());
            }
        }
        Ok(())
    }

    #[cfg(test)]
    #[test]
    fn startup_placement_respects_work_area_and_fullscreen_bounds() {
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, GetClientRect, IsWindowVisible,
        };
        use windows_sys::core::w;

        // SAFETY: The test creates and checks a hidden HWND on this thread.
        unsafe {
            let window = OwnedWindow(CreateWindowExW(
                0,
                w!("STATIC"),
                w!(""),
                WS_OVERLAPPEDWINDOW,
                0,
                0,
                360,
                280,
                null_mut(),
                null_mut(),
                null_mut(),
                null_mut(),
            ));
            let hwnd = window.0;
            assert!(!hwnd.is_null());
            let monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            let mut info = MONITORINFO {
                cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                ..MONITORINFO::default()
            };
            assert_ne!(GetMonitorInfoW(monitor, &mut info), 0);
            let work = info.rcWork;
            let full = info.rcMonitor;
            let rect = || {
                let mut bounds = RECT::default();
                assert_ne!(GetWindowRect(hwnd, &mut bounds), 0);
                (bounds.left, bounds.top, bounds.right, bounds.bottom)
            };
            let initial = rect();
            place_startup(hwnd, Startup::default()).unwrap();
            assert_eq!(rect(), initial);

            place_startup(
                hwnd,
                Startup {
                    position: StartupPosition::Centered,
                    ..Startup::default()
                },
            )
            .unwrap();
            let width = 360.min(work.right - work.left);
            let height = 280.min(work.bottom - work.top);
            let x = work.left + (work.right - work.left - width) / 2;
            let y = work.top + (work.bottom - work.top - height) / 2;
            assert_eq!(rect(), (x, y, x + width, y + height));

            place_startup(
                hwnd,
                Startup {
                    size: Some((300, 200)),
                    ..Startup::default()
                },
            )
            .unwrap();
            let mut client = RECT::default();
            GetClientRect(hwnd, &mut client);
            let scale = |value| crate::scale(GetDpiForWindow(hwnd).max(96), value);
            assert_eq!((client.right, client.bottom), (scale(300), scale(200)));
            place_startup(
                hwnd,
                Startup {
                    size: None,
                    ..Startup::default()
                },
            )
            .unwrap();
            crate::native::set_window_pos(
                hwnd,
                null_mut(),
                0,
                0,
                360,
                280,
                SWP_NOMOVE | SWP_NOZORDER,
            );

            place_startup(
                hwnd,
                Startup {
                    position: StartupPosition::At(work.right - 1, work.bottom - 1),
                    ..Startup::default()
                },
            )
            .unwrap();
            assert_eq!(
                rect(),
                (
                    work.right - width,
                    work.bottom - height,
                    work.right,
                    work.bottom
                )
            );

            let current_work = || {
                let m = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
                let mut m_info = MONITORINFO {
                    cbSize: std::mem::size_of::<MONITORINFO>() as u32,
                    ..MONITORINFO::default()
                };
                assert_ne!(GetMonitorInfoW(m, &mut m_info), 0);
                PlacementRect {
                    left: m_info.rcWork.left,
                    top: m_info.rcWork.top,
                    right: m_info.rcWork.right,
                    bottom: m_info.rcWork.bottom,
                }
            };

            place_startup(
                hwnd,
                Startup {
                    position: StartupPosition::At(-100_000, -100_000),
                    ..Startup::default()
                },
            )
            .unwrap();
            let neg_rect = rect();
            let neg_work = current_work();
            assert!(
                neg_rect.0 >= neg_work.left
                    && neg_rect.1 >= neg_work.top
                    && neg_rect.2 <= neg_work.right
                    && neg_rect.3 <= neg_work.bottom,
                "unplugged negative monitor rect {neg_rect:?} must clamp inside work area {neg_work:?}"
            );

            place_startup(
                hwnd,
                Startup {
                    position: StartupPosition::At(100_000, 100_000),
                    ..Startup::default()
                },
            )
            .unwrap();
            let pos_rect = rect();
            let pos_work = current_work();
            assert!(
                pos_rect.0 >= pos_work.left
                    && pos_rect.1 >= pos_work.top
                    && pos_rect.2 <= pos_work.right
                    && pos_rect.3 <= pos_work.bottom,
                "unplugged positive monitor rect {pos_rect:?} must clamp inside work area {pos_work:?}"
            );

            place_startup(
                hwnd,
                Startup {
                    size: Some((16_000, 16_000)),
                    ..Startup::default()
                },
            )
            .unwrap();
            let big_rect = rect();
            let big_work = current_work();
            assert!(
                big_rect.0 >= big_work.left
                    && big_rect.1 >= big_work.top
                    && big_rect.2 <= big_work.right
                    && big_rect.3 <= big_work.bottom,
                "oversized startup rect {big_rect:?} must clamp inside work area {big_work:?}"
            );

            place_startup(
                hwnd,
                Startup {
                    state: StartupState::Fullscreen,
                    ..Startup::default()
                },
            )
            .unwrap();
            assert_eq!(rect(), (full.left, full.top, full.right, full.bottom));
            let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
            assert_ne!(style & WS_POPUP, 0);
            assert_eq!(style & WS_OVERLAPPEDWINDOW, 0);
            assert_eq!(IsWindowVisible(hwnd), 0);
        }
    }

    pub(crate) struct OwnedWindow(pub(crate) HWND);
    impl OwnedWindow {
        pub(crate) fn destroy(&mut self) {
            if !self.0.is_null() {
                let hwnd = std::mem::replace(&mut self.0, null_mut());
                crate::native::shown_by_app(hwnd, false);
                // SAFETY: This owner belongs to the UI thread.
                unsafe { DestroyWindow(hwnd) };
            }
        }
    }
    impl Drop for OwnedWindow {
        fn drop(&mut self) {
            self.destroy();
        }
    }

    pub(crate) struct SpecSurface {
        pub(crate) id: Key,
        pub(crate) handle: HWND,
        pub(crate) root: Key,
        pub(crate) title: String,
        pub(crate) is_dialog: bool,
        pub(crate) blocked: bool,
        pub(crate) owner: Option<Key>,
    }

    struct Mounted {
        declaration: Declaration,
        surface: Surface,
        icons: Option<WindowIcons>,
        taskbar: Option<Taskbar>,
        modal: Option<Modal>,
        title: String,
        window: OwnedWindow,
        /// The tree revision this window last synced at. While its
        /// declaration's subtree is no newer, nothing it shows changed.
        synced: u64,
        /// Whether this top-level window is currently hidden to the system tray.
        hidden_to_tray: bool,
        /// Last visibility mode applied to the HWND.
        applied_visibility: WindowVisibility,
        /// Pure debouncing state machine for `"window-placement"` persistence.
        placement: PlacementTracker,
    }

    impl Drop for Mounted {
        fn drop(&mut self) {
            if let Some(modal) = &mut self.modal {
                modal.release_owner();
            }
            if let Some(taskbar) = &mut self.taskbar {
                taskbar.clear();
            }
            // Destroy children and then the top-level HWND while Surface still
            // owns the HBRUSHes and HFONTs referenced by window properties.
            self.surface.clear_children();
            self.window.destroy();
        }
    }

    pub(crate) struct SurfaceRegistry {
        mounted: BTreeMap<Key, Mounted>,
        handles: BTreeMap<usize, Key>,
        plans: PlanCache,
        order: Vec<Key>,
        pending_legacy: Option<OwnedWindow>,
        selected: Key,
        managed: Option<bool>,
        driven: bool,
        app_title: String,
        preferences: DisplayPreferences,
        legacy_title: Option<String>,
        exited: bool,
        font_registry: FontRegistry,
    }

    impl SurfaceRegistry {
        pub(crate) fn new(
            window: OwnedWindow,
            title: String,
            driven: bool,
            preferences: DisplayPreferences,
        ) -> Self {
            Self {
                mounted: BTreeMap::new(),
                handles: BTreeMap::new(),
                plans: PlanCache::default(),
                order: Vec::new(),
                pending_legacy: Some(window),
                selected: ROOT,
                managed: None,
                driven,
                app_title: title,
                preferences,
                legacy_title: None,
                exited: false,
                font_registry: FontRegistry::default(),
            }
        }

        pub(crate) fn display_preferences(
            &mut self,
            tree: &Tree,
            preferences: DisplayPreferences,
        ) -> Result<()> {
            if self.preferences != preferences {
                self.preferences = preferences;
                for surface in self.surfaces_mut() {
                    surface.display_preferences(tree, preferences)?;
                }
            }
            Ok(())
        }

        /// Sync every window with the whole tree: the reference for
        /// `sync_changed`, and what a fresh mount does.
        pub(crate) fn sync(&mut self, tree: &Tree) -> Result<()> {
            let empty = BTreeMap::new();
            self.sync_with(tree, None, &empty)
        }

        /// Sync the windows `changes` touch, each with only what changed in
        /// it. A window whose declaration's subtree did not change since its
        /// last sync, and whose appearance and rasters did not either, is
        /// not visited at all (reconcile-9).
        #[cfg(test)]
        pub(crate) fn sync_changed(&mut self, tree: &Tree, changes: &Changes) -> Result<()> {
            let empty = BTreeMap::new();
            self.sync_with(tree, Some(changes), &empty)
        }

        /// Sync while skipping controlled writes to any control in `native_dirty`.
        pub(crate) fn sync_guarded(
            &mut self,
            tree: &Tree,
            changes: Option<&Changes>,
            native_dirty: &BTreeMap<Key, u64>,
        ) -> Result<()> {
            self.sync_with(tree, changes, native_dirty)
        }

        fn sync_with(
            &mut self,
            tree: &Tree,
            changes: Option<&Changes>,
            native_dirty: &BTreeMap<Key, u64>,
        ) -> Result<()> {
            if self.exited {
                return Ok(());
            }
            self.plans.refresh(tree, self.managed)?;
            let plan = self.plans.plan().expect("a refreshed plan");
            let managed = plan.managed;
            let declarations = plan.declarations.clone();
            self.managed = Some(managed);
            if managed {
                self.pending_legacy.take();
            }
            let live: BTreeSet<_> = declarations.iter().map(|wanted| wanted.id).collect();
            let modal_owners: BTreeSet<_> = declarations
                .iter()
                .filter_map(|wanted| wanted.owner)
                .collect();
            let previous_owner = self
                .mounted
                .get(&self.selected)
                .and_then(|entry| entry.declaration.owner);
            let mut removed = self
                .order
                .iter()
                .rev()
                .copied()
                .filter(|id| !live.contains(id))
                .collect::<Vec<_>>();
            // Owned panels precede owners even when the engine moves a declaration.
            removed.sort_by_key(|id| self.mounted[id].declaration.owner.is_none());
            let mut restore = Vec::new();
            for id in removed {
                let mut dead = self
                    .mounted
                    .remove(&id)
                    .expect("mounted window order is authoritative");
                self.handles.remove(&(dead.window.0 as usize));
                if let Some(mut modal) = dead.modal.take() {
                    let owner = dead.declaration.owner.expect("owned dialog has a guard");
                    let surviving = live.contains(&owner);
                    let focus =
                        surviving && !modal_owners.contains(&owner) && modal.can_restore_focus();
                    modal.release_owner();
                    restore.push((modal, focus));
                }
                drop(dead);
            }
            let mut opened = Vec::new();
            self.order.clear();
            for wanted in declarations {
                let id = wanted.id;
                let inherited_appearance = wanted
                    .owner
                    .map(|owner| self.mounted[&owner].surface.appearance().clone());
                let title = self.title_for(&wanted).to_owned();
                if !self.mounted.contains_key(&id) {
                    let window = if let Some(owner) = wanted.owner {
                        let parent = self.mounted[&owner].window.0;
                        OwnedWindow(modal::create(parent, Some(window_proc), &title)?)
                    } else if id == ROOT {
                        match self.pending_legacy.take() {
                            Some(window) => window,
                            None => create_window(&title)?,
                        }
                    } else {
                        create_window(&title)?
                    };
                    let hwnd = window.0;
                    if wanted.owner.is_none() && !self.driven {
                        place_startup(hwnd, wanted.startup)?;
                    }
                    let surface = Surface::new(hwnd, self.preferences, self.font_registry.clone())?;
                    let icons = wanted.owner.is_none().then(|| WindowIcons::new(hwnd));
                    let taskbar = if !self.driven && wanted.owner.is_none() {
                        Taskbar::new(hwnd)
                    } else {
                        None
                    };
                    self.handles.insert(hwnd as usize, id);
                    self.mounted.insert(
                        id,
                        Mounted {
                            declaration: wanted.clone(),
                            surface,
                            icons,
                            taskbar,
                            modal: None,
                            title: String::new(),
                            window,
                            synced: 0,
                            hidden_to_tray: false,
                            applied_visibility: wanted.visibility,
                            placement: PlacementTracker::new(),
                        },
                    );
                    opened.push(id);
                }
                let window = self.mounted.get_mut(&id).unwrap();
                if window.title != title {
                    window.surface.title(&title);
                    window.title = title;
                }
                let redeclared = window.declaration != wanted;
                let visibility_changed = !opened.contains(&id)
                    && window.declaration.owner.is_none()
                    && window.applied_visibility != wanted.visibility;
                window.declaration = wanted;
                if visibility_changed {
                    let hwnd = window.window.0;
                    let target_vis = window.declaration.visibility;
                    window.applied_visibility = target_vis;
                    match target_vis {
                        WindowVisibility::Hidden => {
                            window.hidden_to_tray = true;
                            if self.driven {
                                crate::native::shown_by_app(hwnd, false);
                            } else {
                                // SAFETY: Live top-level HWND owned by this UI thread.
                                unsafe { ShowWindow(hwnd, SW_HIDE) };
                            }
                        }
                        WindowVisibility::Visible => {
                            window.hidden_to_tray = false;
                            if self.driven {
                                crate::native::shown_by_app(hwnd, true);
                            } else {
                                // SAFETY: Live top-level HWND owned by this UI thread.
                                unsafe {
                                    ShowWindow(hwnd, SW_SHOW);
                                    if IsIconic(hwnd) != 0 {
                                        ShowWindow(hwnd, SW_RESTORE);
                                    }
                                    SetForegroundWindow(hwnd);
                                }
                            }
                        }
                        WindowVisibility::Minimized => {
                            window.hidden_to_tray = false;
                            if self.driven {
                                crate::native::shown_by_app(hwnd, false);
                            } else {
                                // SAFETY: Live top-level HWND owned by this UI thread.
                                unsafe { ShowWindow(hwnd, SW_MINIMIZE) };
                            }
                        }
                    }
                }
                let scope = window
                    .declaration
                    .wrapper
                    .unwrap_or(window.declaration.content);
                let stale = changes.is_none()
                    || redeclared
                    || opened.contains(&id)
                    || tree.node(id).subtree_revision() > window.synced
                    || window.surface.rasters_pending()
                    || inherited_appearance
                        .as_ref()
                        .is_some_and(|appearance| appearance != window.surface.appearance());
                if !stale {
                    self.order.push(id);
                    continue;
                }
                let chrome = WindowDeclaration::read(
                    tree,
                    window.declaration.wrapper,
                    window.declaration.content,
                )?;
                let appearance = inherited_appearance.unwrap_or_else(|| chrome.appearance.clone());
                let scopes = self.plans.scopes().unwrap();
                let views_changed = match changes {
                    Some(changes) => window.surface.sync_changed_guarded(
                        tree,
                        chrome,
                        scopes,
                        id,
                        appearance,
                        changes,
                        native_dirty,
                    )?,
                    None => {
                        window.surface.sync_guarded(
                            tree,
                            chrome,
                            scopes,
                            id,
                            appearance,
                            native_dirty,
                        )?;
                        true
                    }
                };
                window.synced = tree.revision();
                if let Some(taskbar) = &mut window.taskbar {
                    taskbar.update(window.surface.taskbar_progress());
                }
                if views_changed || changes.is_some_and(|changes| changes.changed.contains(&scope))
                {
                    window
                        .surface
                        .register_file_drop(tree.event(scope, "drop").is_some());
                }
                self.order.push(id);
            }
            if self.order.is_empty() {
                self.exited = true;
            } else if !self.mounted.contains_key(&self.selected) || self.blocked(self.selected) {
                self.selected = self
                    .mounted
                    .iter()
                    .find_map(|(&id, entry)| {
                        (entry.declaration.owner == Some(self.selected)).then_some(id)
                    })
                    .or_else(|| {
                        previous_owner.filter(|&owner| {
                            self.mounted.contains_key(&owner) && !self.blocked(owner)
                        })
                    })
                    .or_else(|| self.order.iter().copied().find(|&id| !self.blocked(id)))
                    .unwrap_or(self.order[0]);
            }

            for (guard, focus) in restore {
                guard.finish(focus && !self.driven);
            }
            for id in opened {
                let entry = &self.mounted[&id];
                let hwnd = entry.window.0;
                if let Some(owner) = entry.declaration.owner {
                    let owner_hwnd = self.mounted[&owner].window.0;
                    let measure = entry.surface.dialog_size(tree);
                    modal::position(hwnd, owner_hwnd, measure)?;
                    self.mounted.get_mut(&id).unwrap().surface.arrange(tree)?;
                    let guard = Modal::begin(owner_hwnd, hwnd);
                    if self.driven {
                        // The driver keeps it hidden; the app shows it.
                        crate::native::shown_by_app(hwnd, true);
                    } else {
                        guard.show();
                    }
                    self.mounted.get_mut(&id).unwrap().modal = Some(guard);
                } else if self.driven {
                    let hidden = entry.declaration.visibility == WindowVisibility::Hidden;
                    let minimized = entry.declaration.visibility == WindowVisibility::Minimized
                        || entry.declaration.startup.state == StartupState::Minimized;
                    if let Some(m) = self.mounted.get_mut(&id) {
                        m.hidden_to_tray = hidden;
                    }
                    // The driver keeps it hidden; the app shows it.
                    crate::native::shown_by_app(hwnd, !hidden && !minimized);
                    if let Some(initial) =
                        sample_window_placement(hwnd, None, self.is_fullscreen(id))
                        && let Some(m) = self.mounted.get_mut(&id)
                    {
                        m.placement.mark_settled(initial);
                    }
                } else {
                    if entry.declaration.visibility == WindowVisibility::Hidden {
                        if let Some(m) = self.mounted.get_mut(&id) {
                            m.hidden_to_tray = true;
                        }
                        // SAFETY: Live top-level HWND owned by this UI thread.
                        unsafe { ShowWindow(hwnd, SW_HIDE) };
                    } else {
                        // SAFETY: The validated surface already owns all its native children.
                        let show = if entry.declaration.visibility == WindowVisibility::Minimized {
                            SW_SHOWMINNOACTIVE
                        } else {
                            match entry.declaration.startup.state {
                                StartupState::Minimized => SW_SHOWMINNOACTIVE,
                                StartupState::Maximized => SW_SHOWMAXIMIZED,
                                StartupState::Normal | StartupState::Fullscreen => SW_SHOWNORMAL,
                            }
                        };
                        unsafe { ShowWindow(hwnd, show) };
                        if show == SW_SHOWMAXIMIZED {
                            // The synchronous WM_SIZE is suppressed while the registry is borrowed.
                            self.mounted.get_mut(&id).unwrap().surface.arrange(tree)?;
                        }
                    }
                    if let Some(initial) =
                        sample_window_placement(hwnd, None, self.is_fullscreen(id))
                        && let Some(m) = self.mounted.get_mut(&id)
                    {
                        m.placement.mark_settled(initial);
                    }
                }
            }
            Ok(())
        }

        fn title_for<'a>(&'a self, wanted: &'a Declaration) -> &'a str {
            match &wanted.title {
                Title::Text(title) => title,
                Title::App if wanted.id == ROOT => {
                    self.legacy_title.as_deref().unwrap_or(&self.app_title)
                }
                Title::App => &self.app_title,
            }
        }

        pub(crate) fn set_legacy_title(&mut self, title: String) {
            self.legacy_title = Some(title);
        }

        pub(crate) fn legacy_handle(&self) -> Option<HWND> {
            if self.managed == Some(true) {
                return None;
            }
            self.handle(ROOT)
                .or_else(|| self.pending_legacy.as_ref().map(|window| window.0))
        }

        pub(crate) fn all(&self) -> Vec<SpecSurface> {
            self.order
                .iter()
                .map(|&id| {
                    let entry = &self.mounted[&id];
                    SpecSurface {
                        id,
                        handle: entry.window.0,
                        root: entry.declaration.content,
                        title: entry.title.clone(),
                        is_dialog: entry.declaration.owner.is_some(),
                        blocked: self.blocked(id),
                        owner: entry.declaration.owner,
                    }
                })
                .collect()
        }

        pub(crate) fn selected(&self) -> Key {
            self.selected
        }

        pub(crate) fn select(&mut self, id: Key) -> bool {
            if self.mounted.contains_key(&id) {
                self.selected = id;
                true
            } else {
                false
            }
        }

        pub(crate) fn blocked(&self, id: Key) -> bool {
            self.mounted
                .values()
                .any(|entry| entry.declaration.owner == Some(id))
        }

        pub(crate) fn target(&self, id: Key) -> Option<Option<Key>> {
            self.mounted.get(&id).map(|entry| entry.declaration.request)
        }

        pub(crate) fn handle(&self, id: Key) -> Option<HWND> {
            self.mounted.get(&id).map(|entry| entry.window.0)
        }

        pub(crate) fn for_key(&self, tree: &Tree, key: Key) -> Option<Key> {
            self.plans
                .scopes()
                .and_then(|scopes| super::scope_of(tree, scopes, key))
                .filter(|id| self.mounted.contains_key(id))
        }

        pub(crate) fn for_handle(&self, handle: HWND) -> Option<Key> {
            if handle.is_null() {
                return None;
            }
            // SAFETY: GetAncestor returns a live top-level root, without following ownership.
            let root = unsafe { GetAncestor(handle, GA_ROOT) };
            self.handles.get(&(root as usize)).copied()
        }

        pub(crate) fn at(&self, id: Key) -> Option<&Surface> {
            Some(&self.mounted.get(&id)?.surface)
        }

        pub(crate) fn at_mut(&mut self, id: Key) -> Option<&mut Surface> {
            Some(&mut self.mounted.get_mut(&id)?.surface)
        }

        pub(crate) fn current(&self) -> Option<&Surface> {
            self.at(self.selected)
        }

        pub(crate) fn active(&self) -> Result<&Surface> {
            self.current().ok_or_else(|| "no active window".into())
        }

        pub(crate) fn surfaces_mut(&mut self) -> impl Iterator<Item = &mut Surface> {
            self.mounted.values_mut().map(|entry| &mut entry.surface)
        }

        pub(crate) fn is_dialog(&self, id: Key) -> bool {
            self.mounted
                .get(&id)
                .is_some_and(|entry| entry.declaration.owner.is_some())
        }

        pub(crate) fn is_fullscreen(&self, id: Key) -> bool {
            self.mounted.get(&id).is_some_and(|entry| {
                // SAFETY: The registry owns this live HWND on the UI thread.
                entry.declaration.owner.is_none()
                    && unsafe { GetWindowLongPtrW(entry.window.0, GWL_STYLE) } as u32 & WS_POPUP
                        != 0
            })
        }

        /// Whether the window is currently hidden to the system tray.
        #[cfg(test)]
        pub(crate) fn is_hidden_to_tray(&self, id: Key) -> bool {
            self.mounted
                .get(&id)
                .is_some_and(|entry| entry.hidden_to_tray)
        }

        /// The primary non-dialog window ID, if mounted.
        pub(crate) fn primary_window_id(&self) -> Option<Key> {
            self.order.iter().copied().find(|&id| !self.is_dialog(id))
        }

        /// The `<ui-tray>` node declared on any mounted top-level window (first wins),
        /// paired with its owning window ID.
        pub(crate) fn tray_declaration(&self) -> Option<(Key, Key)> {
            self.order.iter().copied().find_map(|id| {
                let entry = self.mounted.get(&id)?;
                entry.declaration.tray.map(|tray_key| (id, tray_key))
            })
        }

        /// Wrapper node that listens for `"minimize-request"`, if any.
        pub(crate) fn minimize_target(&self, tree: &Tree, id: Key) -> Option<Key> {
            let wrapper = self.mounted.get(&id)?.declaration.wrapper?;
            tree.mounted_event(wrapper, "minimize-request")
                .map(|_| wrapper)
        }

        /// Wrapper node that listens for `"window-placement"`, if any.
        pub(crate) fn placement_target(&self, tree: &Tree, id: Key) -> Option<Key> {
            let wrapper = self.mounted.get(&id)?.declaration.wrapper?;
            tree.mounted_event(wrapper, "window-placement")
                .map(|_| wrapper)
        }

        /// Whether the primary window is currently hidden to the system tray.
        pub(crate) fn is_primary_hidden_to_tray(&self) -> bool {
            self.primary_window_id()
                .and_then(|id| self.mounted.get(&id))
                .is_some_and(|e| e.hidden_to_tray)
        }

        /// Restore and focus the primary window (e.g. when `Tray.quit` triggers
        /// `close-request` under `leave_guarded`, or when `SingleInstance` forwards
        /// an activation).
        pub(crate) fn restore_primary_window(&mut self, include_hidden: bool) {
            let Some(id) = self.primary_window_id() else {
                return;
            };
            let Some(entry) = self.mounted.get_mut(&id) else {
                return;
            };
            if entry.hidden_to_tray && !include_hidden {
                return;
            }
            let hwnd = entry.window.0;
            if entry.hidden_to_tray {
                entry.hidden_to_tray = false;
                entry.applied_visibility = WindowVisibility::Visible;
                if self.driven {
                    crate::native::shown_by_app(hwnd, true);
                    return;
                }
                // SAFETY: Live top-level HWND owned by this UI thread.
                unsafe {
                    ShowWindow(hwnd, SW_SHOW);
                    if IsIconic(hwnd) != 0 {
                        ShowWindow(hwnd, SW_RESTORE);
                    }
                    SetForegroundWindow(hwnd);
                }
                return;
            }
            if !self.driven {
                // SAFETY: Live top-level HWND owned by this UI thread.
                unsafe {
                    if IsWindowVisible(hwnd) == 0 {
                        return;
                    }
                    if IsIconic(hwnd) != 0 {
                        ShowWindow(hwnd, SW_RESTORE);
                    }
                    SetForegroundWindow(hwnd);
                }
            }
        }

        fn apply_placement_events(
            hwnd: HWND,
            driven: bool,
            events: Vec<PlacementEvent>,
        ) -> Option<WindowPlacement> {
            let mut emitted = None;
            for ev in events {
                match ev {
                    PlacementEvent::ScheduleTimer { delay_ms } if !driven => {
                        let ms = u32::try_from(delay_ms).unwrap_or(u32::MAX).max(1);
                        // SAFETY: Live top-level HWND owned by this UI thread.
                        unsafe { SetTimer(hwnd, PLACEMENT_DEBOUNCE_TIMER_ID, ms, None) };
                    }
                    PlacementEvent::CancelTimer if !driven => {
                        // SAFETY: Live top-level HWND owned by this UI thread.
                        unsafe { KillTimer(hwnd, PLACEMENT_DEBOUNCE_TIMER_ID) };
                    }
                    PlacementEvent::Emit(placement) => emitted = Some(placement),
                    PlacementEvent::ScheduleTimer { .. } | PlacementEvent::CancelTimer => {}
                }
            }
            emitted
        }

        pub(crate) fn on_enter_size_move(&mut self, id: Key) {
            let driven = self.driven;
            if let Some(entry) = self.mounted.get_mut(&id)
                && entry.declaration.owner.is_none()
            {
                let events = entry.placement.on_enter_size_move();
                let _ = Self::apply_placement_events(entry.window.0, driven, events);
            }
        }

        pub(crate) fn on_placement_changed(
            &mut self,
            id: Key,
            now_ms: u64,
        ) -> Option<WindowPlacement> {
            let driven = self.driven;
            let fullscreen = self.is_fullscreen(id);
            let entry = self.mounted.get_mut(&id)?;
            if entry.declaration.owner.is_some() {
                return None;
            }
            let sampled = sample_window_placement(
                entry.window.0,
                entry.placement.cached_normal(),
                fullscreen,
            )?;
            let events = entry.placement.on_update(sampled, now_ms);
            Self::apply_placement_events(entry.window.0, driven, events)
        }

        pub(crate) fn on_exit_size_move(
            &mut self,
            id: Key,
            now_ms: u64,
        ) -> Option<WindowPlacement> {
            let driven = self.driven;
            let fullscreen = self.is_fullscreen(id);
            let entry = self.mounted.get_mut(&id)?;
            if entry.declaration.owner.is_some() {
                return None;
            }
            let sampled = sample_window_placement(
                entry.window.0,
                entry.placement.cached_normal(),
                fullscreen,
            )?;
            let events = entry.placement.on_exit_size_move(sampled, now_ms);
            Self::apply_placement_events(entry.window.0, driven, events)
        }

        pub(crate) fn on_placement_timer(
            &mut self,
            id: Key,
            now_ms: u64,
        ) -> Option<WindowPlacement> {
            let driven = self.driven;
            let entry = self.mounted.get_mut(&id)?;
            if entry.declaration.owner.is_some() {
                return None;
            }
            if !driven {
                // One-shot timer: stop it so it does not keep firing every 250 ms.
                // SAFETY: Live top-level HWND owned by this UI thread.
                unsafe { KillTimer(entry.window.0, PLACEMENT_DEBOUNCE_TIMER_ID) };
            }
            let events = entry.placement.on_timer(now_ms);
            Self::apply_placement_events(entry.window.0, driven, events)
        }

        pub(crate) fn on_window_close_flush(&mut self, id: Key) -> Option<WindowPlacement> {
            let driven = self.driven;
            let entry = self.mounted.get_mut(&id)?;
            if entry.declaration.owner.is_some() {
                return None;
            }
            let events = entry.placement.on_close();
            Self::apply_placement_events(entry.window.0, driven, events)
        }

        /// Update a window's placement tracker deterministically from spec steps
        /// (`move-window`, `resize-window`, `set-window-mode`).
        pub(crate) fn spec_update_placement(
            &mut self,
            id: Key,
            mutate: impl FnOnce(WindowPlacement) -> WindowPlacement,
            now_ms: u64,
        ) -> Option<WindowPlacement> {
            let fullscreen = self.is_fullscreen(id);
            let entry = self.mounted.get_mut(&id)?;
            if entry.declaration.owner.is_some() {
                return None;
            }
            let current = entry.placement.latest().or_else(|| {
                sample_window_placement(entry.window.0, entry.placement.cached_normal(), fullscreen)
            })?;
            let next = mutate(current);
            let events = entry.placement.on_update(next, now_ms);
            Self::apply_placement_events(entry.window.0, true, events)
        }

        /// Fire any spec-clock placement debounce timers whose deadline `<= now_ms`.
        pub(crate) fn spec_advance_placement_timers(
            &mut self,
            now_ms: u64,
        ) -> Vec<(Key, WindowPlacement)> {
            let mut out = Vec::new();
            let ids = self.order.clone();
            for id in ids {
                if let Some(entry) = self.mounted.get_mut(&id)
                    && entry.declaration.owner.is_none()
                    && entry.placement.is_timer_armed()
                    && entry
                        .placement
                        .deadline_ms()
                        .is_some_and(|deadline| now_ms >= deadline)
                {
                    let events = entry.placement.on_timer(now_ms);
                    if let Some(placement) =
                        Self::apply_placement_events(entry.window.0, true, events)
                    {
                        out.push((id, placement));
                    }
                }
            }
            out
        }

        pub(crate) fn poll(&mut self) {
            for entry in self.mounted.values_mut() {
                entry.surface.poll_shaders();
                if let Some(taskbar) = &mut entry.taskbar {
                    taskbar.poll();
                }
            }
        }

        pub(crate) fn sync_icons(&mut self, id: Key) {
            if let Some(icons) = self
                .mounted
                .get_mut(&id)
                .and_then(|entry| entry.icons.as_mut())
            {
                icons.sync();
            }
        }

        pub(crate) fn shutdown(&mut self) {
            let mut ids = self.mounted.keys().copied().collect::<Vec<_>>();
            ids.sort_by_key(|id| self.mounted[id].declaration.owner.is_none());
            for id in ids {
                if let Some(mut entry) = self.mounted.remove(&id) {
                    self.handles.remove(&(entry.window.0 as usize));
                    let mut guard = entry.modal.take();
                    if let Some(guard) = &mut guard {
                        guard.release_owner();
                    }
                    drop(entry);
                    if let Some(guard) = guard {
                        guard.finish(false);
                    }
                }
            }
            self.order.clear();
            self.plans = PlanCache::default();
            self.exited = true;
        }

        pub(crate) fn exited(&self) -> bool {
            self.exited
        }

        pub(crate) fn forget_destroyed(&mut self, hwnd: HWND) -> bool {
            let Some(id) = self.handles.remove(&(hwnd as usize)) else {
                return false;
            };
            // An unexpected native deletion must fail the process rather than dispatch with stale HWNDs.
            self.order.retain(|&other| other != id);
            if let Some(mut entry) = self.mounted.remove(&id) {
                if unsafe { IsWindow(entry.window.0) } != 0 {
                    // WM_NCDESTROY is already destroying this HWND. Avoid re-entry.
                    entry.window.0 = std::ptr::null_mut();
                }
                drop(entry);
            }
            true
        }
    }

    impl Drop for SurfaceRegistry {
        fn drop(&mut self) {
            self.shutdown();
        }
    }
}

#[cfg(windows)]
pub(crate) use native::{OwnedWindow, SpecSurface, SurfaceRegistry};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire_builder::Commands;

    fn element(tree: &mut Tree, id: u32, parent: u32, tag: &str) -> Key {
        Commands::new()
            .element(id, parent, 0, tag)
            .apply(tree)
            .unwrap();
        // These fixtures allocate element nodes in their wire ID order.
        let key = id as Key;
        assert_eq!(tree.key(id), Some(key));
        key
    }

    fn listen(tree: &mut Tree, id: u32) {
        Commands::new()
            .listen(id, id, "close-request")
            .apply(tree)
            .unwrap();
    }

    fn attr(tree: &mut Tree, id: u32, attribute: &str, value: &str) {
        Commands::new()
            .attr(id, attribute, Some(value))
            .apply(tree)
            .unwrap();
    }

    #[test]
    fn collection_validates_controlled_windows_before_honoring_last_close() {
        let mut tree = Tree::new();
        let collection = element(&mut tree, 1, 0, "ui-windows");
        assert_eq!(collection, 1);
        assert!(WindowPlan::read(&tree, None).is_err());

        let first = element(&mut tree, 2, 1, "ui-window");
        let content = element(&mut tree, 3, 2, "ui-window-content");
        assert!(WindowPlan::read(&tree, None).is_err());
        listen(&mut tree, 2);
        let plan = WindowPlan::read(&tree, None).unwrap();
        assert_eq!(plan.declarations[0].request, Some(first));
        assert_eq!(plan.scopes[&content], first);

        Commands::new().remove(2).apply(&mut tree).unwrap();
        let replacement_plan = WindowPlan::read(&tree, Some(true)).unwrap();
        assert!(replacement_plan.managed);
        assert!(replacement_plan.declarations.is_empty());

        Commands::new()
            .element(4, 1, 0, "ui-window")
            .apply(&mut tree)
            .unwrap();
        let replacement = *tree.node(collection).children.last().unwrap();
        Commands::new()
            .element(5, 4, 0, "ui-window-content")
            .apply(&mut tree)
            .unwrap();
        listen(&mut tree, 4);
        attr(&mut tree, 4, "window-title", "text:Replacement");
        let plan = WindowPlan::read(&tree, Some(true)).unwrap();
        assert_eq!(plan.declarations[0].id, replacement);
        assert_ne!(first, replacement);
        assert_eq!(
            plan.declarations[0].title,
            Title::Text("Replacement".into())
        );
    }

    #[test]
    fn window_decorations_must_be_outermost() {
        let mut tree = Tree::new();
        element(&mut tree, 1, 0, "ui-window");
        element(&mut tree, 2, 1, "ui-window-content");
        assert!(WindowPlan::read(&tree, None).is_ok());
        element(&mut tree, 3, 0, "ui-text");
        assert!(WindowPlan::read(&tree, None).is_err());
    }

    #[test]
    fn startup_options_are_validated_at_the_window_boundary() {
        let mut tree = Tree::new();
        element(&mut tree, 1, 0, "ui-window");
        element(&mut tree, 2, 1, "ui-window-content");
        let read = |tree: &Tree| WindowPlan::read(tree, None).unwrap().declarations[0].startup;
        assert_eq!(read(&tree), Startup::default());

        attr(&mut tree, 1, "startup-position", "-720,18");
        attr(&mut tree, 1, "startup-state", "maximized");
        attr(&mut tree, 1, "startup-size", "720,480");
        assert_eq!(
            read(&tree),
            Startup {
                position: StartupPosition::At(-720, 18),
                state: StartupState::Maximized,
                size: Some((720, 480)),
            }
        );
        attr(&mut tree, 1, "startup-size", "system");
        assert_eq!(read(&tree).size, None);
        for invalid in ["0,480", "720", "720,16385", "-1,2", "a,b"] {
            attr(&mut tree, 1, "startup-size", invalid);
            assert!(WindowPlan::read(&tree, None).is_err(), "{invalid}");
        }
        attr(&mut tree, 1, "startup-size", "system");

        attr(&mut tree, 1, "startup-position", "2147483648,18");
        assert!(WindowPlan::read(&tree, None).is_err());
        attr(&mut tree, 1, "startup-position", "centered");
        attr(&mut tree, 1, "startup-state", "unknown");
        assert!(WindowPlan::read(&tree, None).is_err());
    }

    /// A window holding `n` texts, keyed so text `i` has wire id `10 + i`.
    fn window_of_texts(n: usize) -> Tree {
        let mut tree = Tree::new();
        let mut batch = Commands::new();
        batch
            .element(1, 0, 0, "ui-window")
            .element(2, 1, 0, "ui-window-content")
            .element(3, 2, 0, "ui-vstack");
        for i in 0..n as u32 {
            batch.element(10 + i, 3, 0, "ui-text");
        }
        batch.apply(&mut tree).unwrap();
        tree
    }

    // reconcile-9 / wire-6: every batch re-reads the plan, so a change to
    // one leaf visits every node of every window.
    #[test]
    fn leaf_change_reads_the_window_plan_in_constant_work() {
        use crate::oracle::scale::{CONSTANT, assert_scales};
        use crate::work::{Op, measure};
        let points = assert_scales("plan visits per leaf batch", 200, CONSTANT, |n| {
            let mut tree = window_of_texts(n);
            let mut plans = PlanCache::default();
            plans.refresh(&tree, None).unwrap();
            let mut total = 0;
            for round in 0..4 {
                attr(&mut tree, 10, "text", &round.to_string());
                let (_, work) = measure(|| plans.refresh(&tree, Some(false)).unwrap());
                total += work.get(Op::PlanVisit);
            }
            assert_eq!(plans.plan(), Some(&WindowPlan::read(&tree, None).unwrap()));
            total
        });
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("plan visits: {points:?}");
        }
    }

    // layout-9 (fixed): any structural change read the whole plan again,
    // so moving one row to the front of a 420-row column visited 842
    // nodes. Now a change that keeps the declarations' child lists only
    // rescopes the subtrees it changed.
    #[test]
    fn moving_a_content_row_reads_the_window_plan_in_constant_work() {
        use crate::oracle::scale::{CONSTANT, assert_scales};
        use crate::work::{Op, measure};
        assert_scales("plan visits per row move", 200, CONSTANT, |n| {
            let mut tree = window_of_texts(n);
            let mut plans = PlanCache::default();
            plans.refresh(&tree, None).unwrap();
            let mut total = 0;
            for round in 0..4u32 {
                let mut batch = Commands::new();
                batch.move_before(10 + (n as u32 - 1 - round), 10);
                batch.element(5000 + round, 3, 0, "ui-text");
                batch.apply(&mut tree).unwrap();
                let (_, work) = measure(|| plans.refresh(&tree, Some(false)).unwrap());
                total += work.get(Op::PlanVisit);
            }
            assert_eq!(plans.plan(), Some(&WindowPlan::read(&tree, None).unwrap()));
            total
        });
    }

    // reconcile-9 (fixed): a status text, status pane or taskbar progress
    // change failed the cached plan's dependency check and read the whole
    // window again. Now a change that keeps the plan's shape re-reads only
    // the declarations.
    #[test]
    fn chrome_attribute_change_reads_the_window_plan_in_constant_work() {
        use crate::oracle::scale::{CONSTANT, assert_scales};
        use crate::work::{Op, measure};
        let points = assert_scales("plan visits per chrome batch", 200, CONSTANT, |n| {
            let mut tree = window_of_texts(n);
            Commands::new()
                .element(4, 1, 0, "ui-status-bar")
                .attr(4, "text", Some("Ready"))
                .element(5, 4, 0, "ui-status-part")
                .attr(5, "text", Some("Ln 1"))
                .apply(&mut tree)
                .unwrap();
            let mut plans = PlanCache::default();
            plans.refresh(&tree, None).unwrap();
            let mut total = 0;
            for round in 0..4u32 {
                let mut batch = Commands::new();
                batch
                    .attr(4, "text", Some(&format!("Saved {round}")))
                    .attr(5, "text", Some(&format!("Ln {round}")))
                    .attr(1, "taskbar-progress", Some(&format!("{round}/4")))
                    .attr(10, "text", Some(&round.to_string()))
                    .element(5000 + round, 3, 0, "ui-text");
                batch.apply(&mut tree).unwrap();
                let (_, work) = measure(|| plans.refresh(&tree, Some(false)).unwrap());
                total += work.get(Op::PlanVisit);
            }
            assert_eq!(plans.plan(), Some(&WindowPlan::read(&tree, None).unwrap()));
            total
        });
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("plan visits: {points:?}");
        }
    }

    // A rescoped plan keeps a known dialog's owner, so it must never meet
    // that dialog under another window. The wire moves a node only within
    // its parent, so a dialog cannot change windows while keeping its key;
    // rescope still checks the owner and reads afresh if it differs.
    #[test]
    fn a_known_dialog_keeps_its_owner_through_moves() {
        let mut tree = Tree::new();
        Commands::new()
            .element(1, 0, 0, "ui-windows")
            .element(2, 1, 0, "ui-window")
            .element(3, 2, 0, "ui-window-content")
            .element(7, 3, 0, "ui-text")
            .element(10, 3, 0, "ui-dialog")
            .element(11, 10, 0, "ui-dialog-content")
            .attr(10, "dialog-title", Some("Notes"))
            .listen(10, 10, "close-request")
            .element(4, 1, 0, "ui-window")
            .element(5, 4, 0, "ui-window-content")
            .element(6, 5, 0, "ui-text")
            .listen(2, 2, "close-request")
            .listen(4, 4, "close-request")
            .apply(&mut tree)
            .unwrap();
        let mut plans = PlanCache::default();
        plans.refresh(&tree, None).unwrap();
        let dialog = tree.key(10).unwrap();
        let first = tree.key(2).unwrap();
        let owner = |plans: &PlanCache| {
            plans
                .plan()
                .unwrap()
                .declarations
                .iter()
                .find(|declaration| declaration.id == dialog)
                .and_then(|declaration| declaration.owner)
        };
        assert_eq!(owner(&plans), Some(first));

        // Into the other window's content: the wire refuses it.
        assert!(Commands::new().move_before(10, 6).apply(&mut tree).is_err());
        plans.refresh(&tree, Some(true)).unwrap();
        assert_eq!(plans.plan(), Some(&WindowPlan::read(&tree, None).unwrap()));

        // Within its window: rescoped, with the same owner.
        Commands::new().move_before(10, 7).apply(&mut tree).unwrap();
        plans.refresh(&tree, Some(true)).unwrap();
        assert_eq!(plans.plan(), Some(&WindowPlan::read(&tree, None).unwrap()));
        assert_eq!(owner(&plans), Some(first));
    }

    // reconcile-9: the cached plan always equals a fresh read, through
    // random declaration, dialog, status bar and content edits.
    #[test]
    fn cached_plan_matches_a_fresh_read() {
        use crate::oracle::rng::{self, Rng};
        let seed = rng::seed();
        for case in 0..rng::iterations(300) as u64 {
            let mut rng = Rng::case(seed, case);
            let mut tree = window_of_texts(4);
            let mut plans = PlanCache::default();
            let mut mode = None;
            let mut next = 100;
            let mut parts = Vec::new();
            for step in 0..40 {
                let mut batch = Commands::new();
                let pick = |rng: &mut Rng, items: &[&'static str]| *rng.pick(items);
                match rng.index(17) {
                    // Content structure: a nested subtree, a dialog inside
                    // one, an edit inside the dialog, and a removal.
                    9 => {
                        next += 2;
                        batch.element(next - 1, 3, 0, "ui-hstack").element(
                            next,
                            next - 1,
                            0,
                            "ui-text",
                        );
                        if tree.key(50).is_none() && rng.chance(30) {
                            batch
                                .element(50, next - 1, 0, "ui-dialog")
                                .element(51, 50, 0, "ui-dialog-content")
                                .attr(50, "dialog-title", Some("Inner"))
                                .listen(50, 9, "close-request");
                        }
                    }
                    10 if tree.key(51).is_some() => {
                        next += 1;
                        batch.element(next, 51, 0, "ui-button");
                    }
                    11 if next > 100 => {
                        let victim = 101 + rng.index((next - 100) as usize) as u32;
                        if tree.key(victim).is_some() {
                            batch.remove(victim);
                        }
                    }
                    0 => {
                        let title = pick(&mut rng, &["app", "text:One", "text:Two", "bad"]);
                        batch.attr(1, "window-title", Some(title));
                    }
                    1 => {
                        let size = pick(&mut rng, &["720,480", "system", "0,1"]);
                        batch.attr(1, "startup-size", Some(size));
                    }
                    2 => {
                        let leaf = 10 + rng.index(4) as u32;
                        batch.attr(leaf, "text", Some(pick(&mut rng, &["a", "b"])));
                    }
                    3 if tree.key(50).is_none() => {
                        batch
                            .element(50, 3, 0, "ui-dialog")
                            .element(51, 50, 0, "ui-dialog-content")
                            .element(52, 51, 0, "ui-button")
                            .attr(50, "dialog-title", Some("Notes"));
                        if rng.chance(80) {
                            batch.listen(50, 9, "close-request");
                        }
                    }
                    4 if tree.key(50).is_some() => {
                        if rng.chance(50) {
                            batch.remove(50);
                        } else {
                            let title = pick(&mut rng, &["Notes", "Other"]);
                            batch.attr(50, "dialog-title", Some(title));
                        }
                    }
                    5 if tree.key(4).is_none() => {
                        batch.element(4, 1, 0, "ui-status-bar");
                    }
                    5 => {
                        next += 1;
                        parts.push(next);
                        batch.element(next, 4, 0, "ui-status-part").attr(
                            next,
                            "width",
                            Some(pick(&mut rng, &["64", "x"])),
                        );
                    }
                    6 if tree.key(4).is_some() => {
                        batch.remove(4);
                    }
                    7 => {
                        next += 1;
                        batch.element(next, 3, 0, "ui-text");
                    }
                    // Chrome attributes and listeners on existing nodes,
                    // which keep the plan's shape.
                    12 if tree.key(4).is_some() => {
                        batch.attr(4, "text", Some(pick(&mut rng, &["Ready", "Saved"])));
                    }
                    13 => {
                        parts.retain(|&part| tree.key(part).is_some());
                        if !parts.is_empty() {
                            let part = parts[rng.index(parts.len())];
                            if rng.chance(50) {
                                let width = pick(&mut rng, &["64", "96", "x"]);
                                batch.attr(part, "width", Some(width));
                            } else {
                                batch.attr(part, "text", Some(pick(&mut rng, &["Ln 1", "Ln 2"])));
                            }
                        }
                    }
                    14 => {
                        let progress = pick(&mut rng, &["idle", "2/5", "bad"]);
                        batch.attr(1, "taskbar-progress", Some(progress));
                    }
                    // Move the dialog within its parent, or try to move it
                    // under another parent, which the wire refuses.
                    16 if tree.key(50).is_some() => {
                        let anchor = *rng.pick(&[0u32, 10, 11]);
                        let parent = tree.parent(tree.key(50).unwrap());
                        let within = anchor == 0
                            || tree
                                .key(anchor)
                                .is_some_and(|key| tree.parent(key) == parent);
                        let moved = Commands::new().move_before(50, anchor).apply(&mut tree);
                        assert_eq!(moved.is_ok(), within);
                    }
                    15 => {
                        let handler = 9 + rng.index(3) as u32;
                        let target = if tree.key(50).is_some() && rng.chance(50) {
                            50
                        } else {
                            1
                        };
                        batch.listen(target, handler, "close-request");
                    }
                    _ => {
                        let leaf = 10 + rng.index(4) as u32;
                        batch.move_before(leaf, 0);
                    }
                }
                batch.apply(&mut tree).unwrap();
                let fresh = WindowPlan::read(&tree, mode);
                let cached = plans.refresh(&tree, mode);
                let context = format!("ROC_HOST_SEED={seed:#x} case {case} step {step}");
                assert_eq!(
                    fresh.is_ok(),
                    cached.is_ok(),
                    "{context}: {fresh:?} {cached:?}"
                );
                if let Ok(fresh) = fresh {
                    assert_eq!(plans.plan(), Some(&fresh), "{context}");
                    mode = Some(fresh.managed);
                }
            }
        }
    }

    #[test]
    fn dialog_controls_have_their_own_scope_and_owner() {
        let mut tree = Tree::new();
        let _stack = element(&mut tree, 1, 0, "ui-vstack");
        let owner_control = element(&mut tree, 2, 1, "ui-button");
        let dialog = element(&mut tree, 3, 1, "ui-dialog");
        let content = element(&mut tree, 4, 3, "ui-dialog-content");
        let dialog_control = element(&mut tree, 5, 4, "ui-button");
        listen(&mut tree, 3);
        attr(&mut tree, 3, "dialog-title", "Notes");
        let plan = WindowPlan::read(&tree, None).unwrap();
        assert_eq!(plan.scopes[&owner_control], ROOT);
        assert_eq!(plan.scopes[&dialog_control], dialog);
        assert_eq!(plan.declarations[1].owner, Some(ROOT));
        assert_eq!(plan.declarations[1].content, content);

        element(&mut tree, 6, 4, "ui-dialog");
        assert!(WindowPlan::read(&tree, Some(false)).is_err());
    }

    #[test]
    fn clamp_window_rect_keeps_on_screen_rect_unchanged() {
        let work = PlacementRect {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1040,
        };
        let desired = PlacementRect {
            left: 120,
            top: 80,
            right: 920,
            bottom: 680,
        };
        assert_eq!(clamp_window_rect_to_work_area(desired, work), desired);
    }

    #[test]
    fn clamp_window_rect_recovers_from_unplugged_monitors_and_top_taskbar() {
        let primary = PlacementRect {
            left: 0,
            top: 40, // Top taskbar
            right: 1920,
            bottom: 1080,
        };

        // Window saved on a disconnected monitor to the left (negative coords).
        let unplugged_left = PlacementRect {
            left: -2560,
            top: 120,
            right: -1760,
            bottom: 720,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(unplugged_left, primary),
            PlacementRect {
                left: 0,
                top: 120,
                right: 800,
                bottom: 720,
            }
        );

        // Window saved on a disconnected monitor to the right and below.
        let unplugged_right = PlacementRect {
            left: 3200,
            top: 1400,
            right: 4000,
            bottom: 2000,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(unplugged_right, primary),
            PlacementRect {
                left: 1120,
                top: 480,
                right: 1920,
                bottom: 1080,
            }
        );

        // Title bar hidden above top taskbar (y < work.top) is pushed down so it stays visible.
        let titlebar_hidden = PlacementRect {
            left: 200,
            top: -30,
            right: 1000,
            bottom: 570,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(titlebar_hidden, primary),
            PlacementRect {
                left: 200,
                top: 40,
                right: 1000,
                bottom: 640,
            }
        );
    }

    #[test]
    fn clamp_window_rect_caps_oversized_windows_and_handles_multi_monitor_coords() {
        let work = PlacementRect {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1040,
        };
        // Oversized height and width.
        let oversized = PlacementRect {
            left: 100,
            top: 100,
            right: 2600,
            bottom: 1800,
        };
        assert_eq!(clamp_window_rect_to_work_area(oversized, work), work);

        // Live secondary monitor to the left of primary (negative coordinates).
        let left_monitor = PlacementRect {
            left: -1920,
            top: 0,
            right: 0,
            bottom: 1040,
        };
        let on_left = PlacementRect {
            left: -1600,
            top: 100,
            right: -800,
            bottom: 700,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(on_left, left_monitor),
            on_left
        );
        let overhanging_left = PlacementRect {
            left: -2100,
            top: -50,
            right: -1300,
            bottom: 550,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(overhanging_left, left_monitor),
            PlacementRect {
                left: -1920,
                top: 0,
                right: -1120,
                bottom: 600,
            }
        );

        // Live secondary monitor to the right of primary (positive coordinates).
        let right_monitor = PlacementRect {
            left: 1920,
            top: 0,
            right: 3840,
            bottom: 1040,
        };
        let on_right = PlacementRect {
            left: 2000,
            top: 50,
            right: 2800,
            bottom: 650,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(on_right, right_monitor),
            on_right
        );
        let overhanging_right = PlacementRect {
            left: 3400,
            top: 700,
            right: 4200,
            bottom: 1300,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(overhanging_right, right_monitor),
            PlacementRect {
                left: 3040,
                top: 440,
                right: 3840,
                bottom: 1040,
            }
        );

        // Extreme coordinates never overflow.
        let extreme_neg = PlacementRect {
            left: i32::MIN,
            top: i32::MIN,
            right: i32::MIN + 800,
            bottom: i32::MIN + 600,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(extreme_neg, work),
            PlacementRect {
                left: 0,
                top: 0,
                right: 800,
                bottom: 600,
            }
        );
        let extreme_pos = PlacementRect {
            left: i32::MAX - 800,
            top: i32::MAX - 600,
            right: i32::MAX,
            bottom: i32::MAX,
        };
        assert_eq!(
            clamp_window_rect_to_work_area(extreme_pos, work),
            PlacementRect {
                left: 1120,
                top: 440,
                right: 1920,
                bottom: 1040,
            }
        );
    }
}
