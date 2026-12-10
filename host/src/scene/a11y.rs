//! `accesskit_windows::Adapter` shell attached directly to a Win32 `HWND`.
//!
//! Keeps `ActivationHandler` `'static` (`Rc<RefCell<Option<TreeUpdate>>>`) per
//! Rust 2024 `use<H>` capture rules so `WM_GETOBJECT` responses can be raised
//! outside every `RefCell` borrow, wires [`HostProviderHook`] for UIA
//! sidecar extensions (`ControllerFor`, `ItemContainer`, `VirtualizedItem`,
//! `Scroll`, stable `RuntimeId`), and queues incoming UIA `ActionRequest`s
//! back onto the UI message queue via `PostMessageW` (zero COM re-entrancy).

use std::cell::RefCell;
use std::collections::{HashMap, VecDeque};
use std::rc::{Rc, Weak};
use std::sync::{Arc, Mutex, RwLock};

use accesskit::{ActionHandler, ActionRequest, ActivationHandler, TreeId, TreeUpdate};
use accesskit_windows::{
    Adapter, HWND as AkHwnd, LPARAM as AkLparam, LRESULT as AkLresult, QueuedEvents,
    WPARAM as AkWparam,
};
use host_a11y::{
    A11ySidecar, A11yTree, ScrollA11yMetrics, VirtualCollectionSnapshot, WINDOW_NODE_ID,
    a11y_to_scene_id, scene_to_a11y_id,
};
use host_scene::{A11yAnnouncement, A11yRole, NodeId, NodeKind, Scene, ScrollAxis};
use windows::Win32::UI::Accessibility::{
    IRawElementProviderSimple, UIA_DataItemControlTypeId, UIA_ListItemControlTypeId,
    UIA_TreeItemControlTypeId, UiaClientsAreListening,
};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::System::Threading::GetCurrentThreadId;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus;
use windows_sys::Win32::UI::WindowsAndMessaging::{OBJID_CLIENT, PostMessageW};

use crate::scene::IcuWordBreaker;
use crate::scene::uia_ext::{
    ActionDispatch, FindItemBroker, HostProviderHook, RealizeBroker, SendProvider,
    UiaSidecarSnapshot, raise_notification_event, stable_hash_to_i32,
};
use crate::win32::SCENE_A11Y_ACTION;

/// UIA `UiaRootObjectId` (`-25`).
const UIA_ROOT_OBJECT_ID: i32 = -25;

/// Upper bound on queued announcements retained if not drained between frames.
const MAX_PENDING_ANNOUNCEMENTS: usize = 64;

thread_local! {
    /// UI-thread registry mapping live scene HWNDs to their decoupled
    /// `A11yShellInner` so `WM_GETOBJECT` never fails when `RefCell<SceneHost>`
    /// is borrowed across DirectComposition / D3D11 STA COM calls.
    static A11Y_SHELLS: RefCell<HashMap<usize, Weak<RefCell<A11yShellInner>>>> =
        RefCell::new(HashMap::new());
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum ActivationState {
    Inactive,
    Placeholder,
    Active,
}

fn is_handled_objid(lparam: LPARAM) -> bool {
    let objid = (lparam & 0xFFFF_FFFF) as i32;
    !(objid < 0 && objid != UIA_ROOT_OBJECT_ID && objid != OBJID_CLIENT)
}

/// Returns `true` when `hwnd`'s AccessKit adapter responded to a re-entrant
/// `WM_GETOBJECT` with a placeholder root while `SceneHost` was borrowed and
/// is waiting for its full initial tree update.
pub(crate) fn is_placeholder(hwnd: HWND) -> bool {
    if hwnd.is_null() {
        return false;
    }
    A11Y_SHELLS.with(|map| {
        map.borrow()
            .get(&(hwnd as usize))
            .and_then(Weak::upgrade)
            .and_then(|shell| {
                shell
                    .try_borrow()
                    .ok()
                    .map(|s| s.state == ActivationState::Placeholder)
            })
            .unwrap_or(false)
    })
}

/// Look up the active root `IRawElementProviderSimple` for `hwnd` on the UI
/// thread (used by `HostProviderHook` when resolving `ControllerFor` targets).
pub(crate) fn root_provider_for_hwnd(hwnd: HWND) -> Option<IRawElementProviderSimple> {
    if hwnd.is_null() {
        return None;
    }
    A11Y_SHELLS.with(|map| {
        let shell = map.borrow().get(&(hwnd as usize)).and_then(Weak::upgrade)?;
        let inner = shell.try_borrow().ok()?;
        inner.adapter.provider_for_node(WINDOW_NODE_ID)
    })
}

/// Handle `WM_GETOBJECT` for `hwnd`, falling back to the decoupled `A11yShell`
/// registry when `RefCell<SceneHost>` is currently mutably borrowed (for
/// example during `compositor.present()` STA COM calls) so UIA never receives
/// a `0` `DefWindowProcW` fallback that permanently binds an empty Win32 proxy.
pub(crate) fn handle_wm_getobject_for_hwnd(
    hwnd: HWND,
    wparam: WPARAM,
    lparam: LPARAM,
) -> Option<DeferredGetObject> {
    if !is_handled_objid(lparam) {
        return None;
    }
    if let Some(deferred) = crate::scene::handle_wm_getobject(hwnd, wparam, lparam) {
        return Some(deferred);
    }
    let shell =
        A11Y_SHELLS.with(|map| map.borrow().get(&(hwnd as usize)).and_then(Weak::upgrade))?;
    let Ok(mut inner) = shell.try_borrow_mut() else {
        return None;
    };
    inner.handle_wm_getobject_detached(wparam, lparam)
}

fn enqueue_action_for_hwnd(
    hwnd_raw: usize,
    queue: &Mutex<VecDeque<ActionRequest>>,
    request: ActionRequest,
) {
    if let Ok(mut guard) = queue.lock() {
        guard.push_back(request);
    }
    // SAFETY: `PostMessageW` is thread-safe and safely ignores a stale HWND.
    unsafe {
        PostMessageW(hwnd_raw as HWND, SCENE_A11Y_ACTION, 0, 0);
    }
    crate::win32::wake_pump();
}

/// Thread-safe `ActionHandler` that queues incoming `ActionRequest`s and posts
/// `SCENE_A11Y_ACTION` to the owning HWND without ever re-entering Roc or
/// borrowing UI-thread state inside COM callbacks.
struct QueuedActionHandler {
    hwnd: usize,
    queue: Arc<Mutex<VecDeque<ActionRequest>>>,
}

impl ActionHandler for QueuedActionHandler {
    fn do_action(&mut self, request: ActionRequest) {
        enqueue_action_for_hwnd(self.hwnd, &self.queue, request);
    }
}

/// `'static` `ActivationHandler` backed by `Rc<RefCell<Option<TreeUpdate>>>`,
/// keeping the `impl Into<LRESULT> + use<H>` return value `'static` under
/// Rust 2024 lifetime-capture rules.
struct StaticActivation(Rc<RefCell<Option<TreeUpdate>>>);

impl ActivationHandler for StaticActivation {
    fn request_initial_tree(&mut self) -> Option<TreeUpdate> {
        self.0.borrow_mut().take()
    }
}

/// Owned `WM_GETOBJECT` response that can be converted into a Win32 `LRESULT`
/// after releasing all `RefCell` borrows on `App` / `SceneHost`.
pub(crate) struct DeferredGetObject(Box<dyn FnOnce() -> LRESULT>);

impl DeferredGetObject {
    /// Complete the `WM_GETOBJECT` hand-off to UIA (`UiaReturnRawElementProvider`).
    ///
    /// Must be called outside any `RefCell::borrow_mut()` of `App` or `SceneHost`
    /// because UIA may synchronously send a nested `WM_GETOBJECT`.
    pub(crate) fn into_lresult(self) -> LRESULT {
        (self.0)()
    }
}

struct A11yShellInner {
    hwnd: HWND,
    adapter: Adapter,
    tree: A11yTree,
    state: ActivationState,
    window_focused: bool,
    in_menu_loop: bool,
    in_size_move: bool,
    initial_slot: Rc<RefCell<Option<TreeUpdate>>>,
    pending_actions: Arc<Mutex<VecDeque<ActionRequest>>>,
    snapshot: Arc<RwLock<UiaSidecarSnapshot>>,
    realize_broker: Arc<RealizeBroker>,
    find_broker: Arc<FindItemBroker>,
    pending_announcements: Vec<(Option<IRawElementProviderSimple>, A11yAnnouncement)>,
}

impl A11yShellInner {
    fn apply_sidecar(&self, sidecar: &A11ySidecar) {
        let Ok(mut snap) = self.snapshot.write() else {
            return;
        };
        snap.stable_ids.clone_from(&sidecar.stable_ids);
        snap.scroll_metrics.clone_from(&sidecar.scroll_metrics);
        // Merge sidecar-built virtual collections (pure-Roc virtualized `prim-scroll`
        // containers) while keeping any host-registered snapshots (e.g. unit tests).
        for (&ak_id, vc) in &sidecar.virtual_collections {
            snap.virtual_collections.insert(ak_id, Arc::clone(vc));
        }
    }

    fn refresh_scroll_metrics_from_scene(&self, scene: &Scene) {
        let Ok(mut snap) = self.snapshot.write() else {
            return;
        };
        for (&ak_id, metrics) in &mut snap.scroll_metrics {
            let Some(node_id) = a11y_to_scene_id(ak_id) else {
                continue;
            };
            let Some(node) = scene.node(node_id) else {
                continue;
            };
            let scroll_node = if node.kind == NodeKind::Scroll {
                Some(node)
            } else {
                node.children
                    .iter()
                    .copied()
                    .find_map(|cid| scene.node(cid).filter(|c| c.kind == NodeKind::Scroll))
            };
            let Some(node) = scroll_node else {
                continue;
            };
            let view_w = node.abs_rect.width().max(0.0);
            let view_h = node.abs_rect.height().max(0.0);
            let (allow_x, allow_y) = match node.scroll_props.axis {
                ScrollAxis::Y => (false, true),
                ScrollAxis::X => (true, false),
                ScrollAxis::Both => (true, true),
            };
            *metrics = ScrollA11yMetrics {
                scroll_x: if allow_x { node.scroll_x } else { 0.0 },
                scroll_y: if allow_y { node.scroll_y } else { 0.0 },
                content_w: if allow_x { node.content_w } else { view_w },
                content_h: if allow_y { node.content_h } else { view_h },
                view_w,
                view_h,
            };
        }
    }

    fn refresh_snapshot_providers(&self, scene: &Scene) {
        let Ok(mut snap) = self.snapshot.write() else {
            return;
        };
        snap.root_provider = self
            .adapter
            .provider_for_node(WINDOW_NODE_ID)
            .map(SendProvider);

        snap.materialized_by_stable_hash.clear();
        snap.materialized_row_indices_by_runtime_id.clear();
        let stable_pairs: Vec<(accesskit::NodeId, u64)> =
            snap.stable_ids.iter().map(|(&k, &v)| (k, v)).collect();
        for (ak_id, hash) in stable_pairs {
            if let Some(p) = self.adapter.provider_for_node(ak_id) {
                snap.materialized_by_stable_hash
                    .insert(hash, SendProvider(p));
            }
        }

        snap.same_hwnd_controls.clear();
        let controlled_owners: Vec<accesskit::NodeId> =
            snap.controller_for.keys().copied().collect();
        for owner_ak_id in controlled_owners {
            if let Some(emitted) = self.tree.emitted_node(owner_ak_id) {
                let local: Vec<SendProvider> = emitted
                    .controls()
                    .iter()
                    .filter_map(|&cid| self.adapter.provider_for_node(cid).map(SendProvider))
                    .collect();
                if !local.is_empty() {
                    snap.same_hwnd_controls.insert(owner_ak_id, local);
                }
            }
        }

        snap.container_providers.clear();
        snap.container_item_control_types.clear();
        snap.materialized_rows.clear();
        let containers: Vec<accesskit::NodeId> = snap.virtual_collections.keys().copied().collect();
        for container_ak_id in containers {
            if let Some(p) = self.adapter.provider_for_node(container_ak_id) {
                snap.container_providers
                    .insert(container_ak_id, SendProvider(p));
            }
            let Some(container_scene_id) = a11y_to_scene_id(container_ak_id) else {
                continue;
            };
            let item_type = match scene.node(container_scene_id).and_then(|n| n.a11y.role) {
                Some(A11yRole::Tree) => UIA_TreeItemControlTypeId,
                Some(A11yRole::List | A11yRole::ListBox) => UIA_ListItemControlTypeId,
                _ => UIA_DataItemControlTypeId,
            };
            snap.container_item_control_types
                .insert(container_ak_id, item_type);

            let mut stack: Vec<NodeId> = scene
                .node(container_scene_id)
                .map(|n| n.children.clone())
                .unwrap_or_default();
            while let Some(desc_id) = stack.pop() {
                let Some(desc) = scene.node(desc_id) else {
                    continue;
                };
                if desc.a11y.hidden {
                    continue;
                }
                if matches!(
                    desc.a11y.role,
                    Some(
                        A11yRole::Grid
                            | A11yRole::Table
                            | A11yRole::TreeGrid
                            | A11yRole::List
                            | A11yRole::ListBox
                            | A11yRole::Tree
                    )
                ) {
                    continue;
                }
                if matches!(
                    desc.a11y.role,
                    Some(
                        A11yRole::Row
                            | A11yRole::ListItem
                            | A11yRole::ListBoxOption
                            | A11yRole::TreeItem
                    )
                ) && let Some(row_idx) = desc.a11y.row_index
                {
                    let desc_ak_id = scene_to_a11y_id(desc_id);
                    if let Some(p) = self.adapter.provider_for_node(desc_ak_id) {
                        snap.materialized_rows
                            .insert((container_ak_id, row_idx), SendProvider(p));
                        if let Some(&hash) = snap.stable_ids.get(&desc_ak_id) {
                            snap.materialized_row_indices_by_runtime_id
                                .insert(stable_hash_to_i32(hash), row_idx);
                        }
                    }
                    continue;
                }
                stack.extend_from_slice(&desc.children);
            }
        }
    }

    fn resolve_announcement_provider(&self, node: NodeId) -> Option<IRawElementProviderSimple> {
        self.adapter
            .provider_for_node(scene_to_a11y_id(node))
            .or_else(|| self.adapter.provider_for_node(WINDOW_NODE_ID))
    }

    fn queue_announcements(&mut self, announcements: Vec<A11yAnnouncement>) {
        if announcements.is_empty() {
            return;
        }
        for ann in announcements {
            let provider = self.resolve_announcement_provider(ann.node);
            self.pending_announcements.push((provider, ann));
        }
        if self.pending_announcements.len() > MAX_PENDING_ANNOUNCEMENTS {
            let excess = self.pending_announcements.len() - MAX_PENDING_ANNOUNCEMENTS;
            self.pending_announcements.drain(..excess);
        }
    }

    fn handle_wm_getobject(
        &mut self,
        scene: &mut Scene,
        window_title: &str,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> Option<DeferredGetObject> {
        if !is_handled_objid(lparam) {
            return None;
        }
        let mut initial_announcements = Vec::new();
        if self.state == ActivationState::Inactive {
            let breaker = IcuWordBreaker::new();
            let (initial, sidecar) =
                self.tree
                    .build_initial_update_with_sidecar(scene, window_title, &breaker);
            count_virtual_marks(&initial);
            self.apply_sidecar(&sidecar);
            initial_announcements = sidecar.announcements;
            *self.initial_slot.borrow_mut() = Some(initial);
        }
        let mut activation = StaticActivation(Rc::clone(&self.initial_slot));
        let response = self.adapter.handle_wm_getobject(
            AkWparam(wparam),
            AkLparam(lparam),
            &mut activation,
        )?;
        if self.state == ActivationState::Inactive && self.initial_slot.borrow().is_none() {
            self.state = ActivationState::Active;
            self.refresh_snapshot_providers(scene);
        }
        if !initial_announcements.is_empty() {
            self.queue_announcements(initial_announcements);
        }
        Some(DeferredGetObject(Box::new(move || {
            let lres: AkLresult = response.into();
            lres.0
        })))
    }

    fn handle_wm_getobject_detached(
        &mut self,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> Option<DeferredGetObject> {
        if !is_handled_objid(lparam) {
            return None;
        }
        *self.initial_slot.borrow_mut() = None;
        let mut activation = StaticActivation(Rc::clone(&self.initial_slot));
        let response = self.adapter.handle_wm_getobject(
            AkWparam(wparam),
            AkLparam(lparam),
            &mut activation,
        )?;
        if self.state == ActivationState::Inactive {
            self.state = ActivationState::Placeholder;
            if !self.hwnd.is_null() {
                // SAFETY: Posting to the owning HWND schedules immediate
                // promotion from `Placeholder` to `Active` on the UI thread.
                unsafe {
                    PostMessageW(self.hwnd, SCENE_A11Y_ACTION, 0, 0);
                }
                crate::win32::wake_pump();
            }
        }
        Some(DeferredGetObject(Box::new(move || {
            let lres: AkLresult = response.into();
            lres.0
        })))
    }
}

/// Per-HWND AccessKit accessibility shell pairing `accesskit_windows::Adapter`
/// with `host_a11y::A11yTree`, [`HostProviderHook`], and a re-entrancy-free
/// action queue.
pub(crate) struct A11yShell {
    hwnd: HWND,
    inner: Rc<RefCell<A11yShellInner>>,
}

impl Drop for A11yShell {
    fn drop(&mut self) {
        if let Ok(inner) = self.inner.try_borrow() {
            inner.realize_broker.cancel_all();
            inner.find_broker.cancel_all();
        }
        if self.hwnd.is_null() {
            return;
        }
        let key = self.hwnd as usize;
        let this = Rc::downgrade(&self.inner);
        A11Y_SHELLS.with(|map| {
            let mut map = map.borrow_mut();
            if map.get(&key).is_some_and(|cur| Weak::ptr_eq(cur, &this)) {
                map.remove(&key);
            }
        });
    }
}

impl A11yShell {
    /// Attach a new `accesskit_windows::Adapter` with [`HostProviderHook`] to `hwnd`.
    pub(crate) fn new(hwnd: HWND) -> Self {
        // SAFETY: Querying thread focus and thread ID is valid on the UI thread.
        let (focused, ui_thread_id) =
            unsafe { (!hwnd.is_null() && GetFocus() == hwnd, GetCurrentThreadId()) };
        let pending_actions = Arc::new(Mutex::new(VecDeque::new()));
        let snapshot = Arc::new(RwLock::new(UiaSidecarSnapshot::default()));
        let realize_broker = Arc::new(RealizeBroker::new(ui_thread_id));
        let find_broker = Arc::new(FindItemBroker::new(ui_thread_id));

        let hwnd_raw = hwnd as usize;
        let dispatch_queue = Arc::clone(&pending_actions);
        let dispatch_action: ActionDispatch = Arc::new(move |req| {
            enqueue_action_for_hwnd(hwnd_raw, &dispatch_queue, req);
        });

        let hook = Arc::new(HostProviderHook::new(
            hwnd,
            Arc::clone(&snapshot),
            Arc::clone(&realize_broker),
            Arc::clone(&find_broker),
            dispatch_action,
        ));
        let handler = QueuedActionHandler {
            hwnd: hwnd_raw,
            queue: Arc::clone(&pending_actions),
        };
        let adapter = Adapter::new_with_hook(AkHwnd(hwnd), focused, handler, hook);
        let inner = Rc::new(RefCell::new(A11yShellInner {
            hwnd,
            adapter,
            tree: A11yTree::new(),
            state: ActivationState::Inactive,
            window_focused: focused,
            in_menu_loop: false,
            in_size_move: false,
            initial_slot: Rc::new(RefCell::new(None)),
            pending_actions,
            snapshot,
            realize_broker,
            find_broker,
            pending_announcements: Vec::new(),
        }));
        if !hwnd.is_null() {
            A11Y_SHELLS.with(|map| {
                map.borrow_mut().insert(hwnd_raw, Rc::downgrade(&inner));
            });
        }
        Self { hwnd, inner }
    }

    /// Register or clear a virtualized collection backing snapshot for `node_id`
    /// (`IItemContainerProvider` + off-screen `IGridProvider::GetItem`).
    #[allow(dead_code)] // Wired by Phase 4 virtualized collection integration.
    pub(crate) fn set_virtual_collection(
        &mut self,
        node_id: NodeId,
        snapshot: Option<Arc<VirtualCollectionSnapshot>>,
    ) {
        let Ok(inner) = self.inner.try_borrow() else {
            return;
        };
        let ak_id = scene_to_a11y_id(node_id);
        let Ok(mut snap) = inner.snapshot.write() else {
            return;
        };
        match snapshot {
            Some(vc) => {
                snap.virtual_collections.insert(ak_id, vc);
                if let Some(p) = inner.adapter.provider_for_node(ak_id) {
                    snap.container_providers.insert(ak_id, SendProvider(p));
                }
            }
            None => {
                snap.virtual_collections.remove(&ak_id);
                snap.container_providers.remove(&ak_id);
                snap.container_item_control_types.remove(&ak_id);
                snap.materialized_rows
                    .retain(|&(container_id, _), _| container_id != ak_id);
            }
        }
    }

    /// Associate `anchor_node` with one or more live overlay HWNDs for
    /// `UIA_ControllerForPropertyId`. Pass an empty `Vec` to clear the link.
    #[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
    pub(crate) fn set_controller_for(&mut self, anchor_node: NodeId, overlay_hwnds: Vec<HWND>) {
        let Ok(inner) = self.inner.try_borrow() else {
            return;
        };
        let ak_id = scene_to_a11y_id(anchor_node);
        let Ok(mut snap) = inner.snapshot.write() else {
            return;
        };
        let targets: Vec<usize> = overlay_hwnds
            .into_iter()
            .filter(|h| !h.is_null())
            .map(|h| h as usize)
            .collect();
        if targets.is_empty() {
            snap.controller_for.remove(&ak_id);
            snap.same_hwnd_controls.remove(&ak_id);
        } else {
            snap.controller_for.insert(ak_id, targets);
            let local: Vec<SendProvider> = inner
                .tree
                .emitted_node(ak_id)
                .map(|emitted| {
                    emitted
                        .controls()
                        .iter()
                        .filter_map(|&cid| inner.adapter.provider_for_node(cid).map(SendProvider))
                        .collect()
                })
                .unwrap_or_default();
            if local.is_empty() {
                snap.same_hwnd_controls.remove(&ak_id);
            } else {
                snap.same_hwnd_controls.insert(ak_id, local);
            }
        }
    }

    /// Wake any thread waiting in `IVirtualizedItemProvider::Realize()` for
    /// `(container_node, row_index)` after the row has been materialized and synced.
    pub(crate) fn notify_realize_complete(&self, container_node: NodeId, row_index: usize) {
        if let Ok(inner) = self.inner.try_borrow() {
            inner
                .realize_broker
                .notify_complete(scene_to_a11y_id(container_node), row_index);
        }
    }

    /// Wake any thread waiting in `IItemContainerProvider::FindItemByProperty` for `seq`.
    pub(crate) fn notify_find_complete(&self, seq: u64, entry: Option<host_a11y::VirtualRowEntry>) {
        if let Ok(inner) = self.inner.try_borrow() {
            inner.find_broker.notify_complete(seq, entry);
        }
    }

    /// Return the live `IRawElementProviderSimple` for a scene node, if the
    /// adapter is active and the node currently exists in the AccessKit tree.
    #[allow(dead_code)] // Wired by Phase 4 overlay & announcement integration.
    pub(crate) fn provider_for_node(&self, node_id: NodeId) -> Option<IRawElementProviderSimple> {
        let inner = self.inner.try_borrow().ok()?;
        inner.adapter.provider_for_node(scene_to_a11y_id(node_id))
    }

    /// Return the live root `IRawElementProviderSimple` (`WINDOW_NODE_ID`) for
    /// this HWND if the adapter is active.
    #[allow(dead_code)] // Wired by Phase 4 overlay & announcement integration.
    pub(crate) fn root_provider(&self) -> Option<IRawElementProviderSimple> {
        let inner = self.inner.try_borrow().ok()?;
        inner.adapter.provider_for_node(WINDOW_NODE_ID)
    }

    /// Return the live root `IRawElementProviderSimple`, eagerly activating the
    /// AccessKit adapter when UIA clients are listening so newly opened dialog
    /// popups raise `UIA_Window_WindowOpenedEventId` on their `IWindowProvider`
    /// AccessKit root instead of a borderless Win32 `WS_POPUP` host proxy.
    pub(crate) fn ensure_active_root_provider(
        &mut self,
        scene: &mut Scene,
        window_title: &str,
    ) -> Option<IRawElementProviderSimple> {
        let mut inner = self.inner.try_borrow_mut().ok()?;
        if inner.state == ActivationState::Active {
            return inner.adapter.provider_for_node(WINDOW_NODE_ID);
        }
        // SAFETY: `UiaClientsAreListening` is a read-only UIA status check.
        if !unsafe { UiaClientsAreListening().as_bool() } {
            return None;
        }
        let breaker = IcuWordBreaker::new();
        let (initial, sidecar) =
            inner
                .tree
                .build_initial_update_with_sidecar(scene, window_title, &breaker);
        count_virtual_marks(&initial);
        inner.state = ActivationState::Active;
        inner.apply_sidecar(&sidecar);
        let provider = inner.adapter.activate_with_initial_tree(|| initial);
        inner.refresh_snapshot_providers(scene);
        inner.queue_announcements(sidecar.announcements);
        Some(provider)
    }

    /// Drain all queued imperative announcements paired with their resolved
    /// provider (falling back to [`Self::root_provider`] if a transient toast
    /// already unmounted before sync).
    #[allow(dead_code)] // Wired by Phase 4 announcement flush integration.
    pub(crate) fn take_pending_announcements(
        &mut self,
    ) -> Vec<(Option<IRawElementProviderSimple>, A11yAnnouncement)> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return Vec::new();
        };
        let mut items = std::mem::take(&mut inner.pending_announcements);
        for (provider, ann) in &mut items {
            if provider.is_none() {
                *provider = inner.resolve_announcement_provider(ann.node);
            }
        }
        items
    }

    /// Raise drained imperative announcements via `UiaRaiseNotificationEvent`
    /// (with `UIA_LiveRegionChangedEventId` fallback).
    ///
    /// Must be called outside every `RefCell` borrow on `App` / `SceneHost`.
    #[allow(dead_code)] // Wired by Phase 4 announcement flush integration.
    pub(crate) fn raise_pending_announcements(
        items: Vec<(Option<IRawElementProviderSimple>, A11yAnnouncement)>,
    ) {
        for (provider_opt, ann) in items {
            if let Some(provider) = provider_opt {
                raise_notification_event(&provider, &ann);
            }
        }
    }

    /// Sync `scene` and force a `UIA_AutomationFocusChangedEventId` on the
    /// currently focused node even if `prev_focus` already equaled that node
    /// (used when restoring owner focus after dismissing an overlay HWND).
    #[allow(dead_code)] // Wired by Phase 4 overlay focus restoration.
    pub(crate) fn force_reannounce_focus(
        &mut self,
        scene: &mut Scene,
        title: &str,
    ) -> Option<QueuedEvents> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return None;
        };
        match inner.state {
            ActivationState::Inactive => None,
            ActivationState::Placeholder => {
                let breaker = IcuWordBreaker::new();
                let (initial, sidecar) = inner
                    .tree
                    .build_initial_update_with_sidecar(scene, title, &breaker);
                count_virtual_marks(&initial);
                inner.state = ActivationState::Active;
                inner.window_focused = true;
                let _ = inner.adapter.update_window_focus_state(true);
                inner.apply_sidecar(&sidecar);
                let queued = inner.adapter.update_if_active(|| initial);
                inner.refresh_snapshot_providers(scene);
                inner.queue_announcements(sidecar.announcements);
                queued
            }
            ActivationState::Active => {
                inner.window_focused = true;
                let effective = !inner.in_menu_loop && !inner.in_size_move;
                let breaker = IcuWordBreaker::new();
                if let Some((update, sidecar)) =
                    inner.tree.diff_with_sidecar(scene, title, &breaker)
                {
                    count_virtual_marks(&update);
                    inner.apply_sidecar(&sidecar);
                    if effective {
                        let _ = inner.adapter.update_window_focus_state(true);
                        if update.focus != WINDOW_NODE_ID {
                            // Nudge focus through `WINDOW_NODE_ID` (unraised) so the
                            // following update always triggers `focus_moved` and emits
                            // `UIA_AutomationFocusChangedEventId`.
                            let _ = inner.adapter.update_if_active(|| TreeUpdate {
                                nodes: Vec::new(),
                                tree: None,
                                tree_id: TreeId::ROOT,
                                focus: WINDOW_NODE_ID,
                            });
                        }
                    }
                    let queued = inner.adapter.update_if_active(|| update);
                    inner.refresh_snapshot_providers(scene);
                    inner.queue_announcements(sidecar.announcements);
                    queued
                } else {
                    inner.refresh_scroll_metrics_from_scene(scene);
                    if !effective {
                        return None;
                    }
                    let _ = inner.adapter.update_window_focus_state(false);
                    inner.adapter.update_window_focus_state(true)
                }
            }
        }
    }

    /// Handle `WM_GETOBJECT` for this HWND.
    ///
    /// Returns a `DeferredGetObject` that MUST be converted via `.into_lresult()`
    /// AFTER releasing any `RefCell` borrow on `App` / `SceneHost`.
    pub(crate) fn handle_wm_getobject(
        &mut self,
        scene: &mut Scene,
        window_title: &str,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> Option<DeferredGetObject> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return None;
        };
        inner.handle_wm_getobject(scene, window_title, wparam, lparam)
    }

    /// Push a minimal `host_a11y::A11yTree` diff if the adapter has been
    /// activated, publishing updated sidecar metadata and queuing imperative
    /// announcements. Call `QueuedEvents::raise()` on the returned value
    /// outside every `RefCell` borrow.
    pub(crate) fn sync(&mut self, scene: &mut Scene, window_title: &str) -> Option<QueuedEvents> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return None;
        };
        match inner.state {
            ActivationState::Inactive => None,
            ActivationState::Placeholder => {
                let breaker = IcuWordBreaker::new();
                let (initial, sidecar) =
                    inner
                        .tree
                        .build_initial_update_with_sidecar(scene, window_title, &breaker);
                count_virtual_marks(&initial);
                inner.state = ActivationState::Active;
                inner.apply_sidecar(&sidecar);
                let queued = inner.adapter.update_if_active(|| initial);
                inner.refresh_snapshot_providers(scene);
                inner.queue_announcements(sidecar.announcements);
                queued
            }
            ActivationState::Active => {
                let breaker = IcuWordBreaker::new();
                let Some((update, sidecar)) =
                    inner.tree.diff_with_sidecar(scene, window_title, &breaker)
                else {
                    inner.refresh_scroll_metrics_from_scene(scene);
                    return None;
                };
                count_virtual_marks(&update);
                inner.apply_sidecar(&sidecar);
                let queued = inner.adapter.update_if_active(|| update);
                inner.refresh_snapshot_providers(scene);
                inner.queue_announcements(sidecar.announcements);
                queued
            }
        }
    }

    /// Handle `WM_SETFOCUS` / `WM_KILLFOCUS`.
    pub(crate) fn set_focus(&mut self, focused: bool) -> Option<QueuedEvents> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return None;
        };
        inner.window_focused = focused;
        let effective = focused && !inner.in_menu_loop && !inner.in_size_move;
        inner.adapter.update_window_focus_state(effective)
    }

    /// Handle `WM_ENTERMENULOOP` / `WM_EXITMENULOOP`.
    pub(crate) fn set_menu_loop(&mut self, active: bool) -> Option<QueuedEvents> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return None;
        };
        inner.in_menu_loop = active;
        if !active {
            // SAFETY: Query thread focus on the owning UI thread.
            inner.window_focused = !inner.hwnd.is_null() && unsafe { GetFocus() == inner.hwnd };
        }
        let effective = inner.window_focused && !inner.in_menu_loop && !inner.in_size_move;
        inner.adapter.update_window_focus_state(effective)
    }

    /// Handle `WM_ENTERSIZEMOVE` / `WM_EXITSIZEMOVE`.
    pub(crate) fn set_size_move(&mut self, active: bool) -> Option<QueuedEvents> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return None;
        };
        inner.in_size_move = active;
        if !active {
            // SAFETY: Query thread focus on the owning UI thread.
            inner.window_focused = !inner.hwnd.is_null() && unsafe { GetFocus() == inner.hwnd };
        }
        let effective = inner.window_focused && !inner.in_menu_loop && !inner.in_size_move;
        inner.adapter.update_window_focus_state(effective)
    }

    /// Drain all queued UIA `ActionRequest`s and apply them to `scene`.
    ///
    /// Returns `(applied, focus_requested)` where `focus_requested` is `true`
    /// when a UIA `SetFocus` action successfully focused a node in `scene`
    /// (signaling the caller to call Win32 `SetFocus(hwnd)` outside every
    /// borrow so UIA observes `HasKeyboardFocus == true`).
    pub(crate) fn apply_pending_actions(&mut self, scene: &mut Scene) -> (bool, bool) {
        let Ok(inner) = self.inner.try_borrow() else {
            return (false, false);
        };
        let needs_promotion = inner.state == ActivationState::Placeholder;
        let drained: Vec<ActionRequest> = match inner.pending_actions.lock() {
            Ok(mut guard) => guard.drain(..).collect(),
            Err(_) => return (needs_promotion, false),
        };
        if drained.is_empty() {
            return (needs_promotion, false);
        }
        let mut applied = needs_promotion;
        let mut focus_requested = false;
        for req in drained {
            if let Some(action) = inner.tree.translate_action(&req) {
                inner.tree.apply_action(scene, &action);
                if let host_a11y::SceneAction::Focus { node } = action
                    && scene.focused() == Some(node)
                {
                    focus_requested = true;
                }
                applied = true;
            }
        }
        (applied, focus_requested)
    }

    /// True if there are queued UIA action requests awaiting drain.
    #[cfg(test)]
    pub(crate) fn has_pending_actions(&self) -> bool {
        self.inner.try_borrow().is_ok_and(|inner| {
            inner
                .pending_actions
                .lock()
                .is_ok_and(|guard| !guard.is_empty())
        })
    }
}

/// Count virtual `GraphicsSymbol` mark nodes emitted into AccessKit.
pub(super) fn count_virtual_marks(update: &TreeUpdate) {
    let n = update
        .nodes
        .iter()
        .filter(|(id, _)| host_a11y::a11y_to_mark_id(*id).is_some())
        .count() as u64;
    if n > 0 {
        crate::work::add(crate::work::Op::A11yVirtualNodes, n);
    }
}

/// Serialize live Win32/UIA tests in `host::scene` so concurrent test windows
/// never steal foreground activation and light-dismiss each other's popups.
#[cfg(test)]
pub(crate) fn lock_live_uia_test() -> std::sync::MutexGuard<'static, ()> {
    static LOCK: Mutex<()> = Mutex::new(());
    LOCK.lock().unwrap_or_else(|e| e.into_inner())
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;
    use std::collections::HashMap;
    use std::ffi::c_void;
    use std::ptr::{null, null_mut};
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::{Duration, Instant};

    use host_a11y::{VirtualCollectionSnapshot, VirtualRowEntry};
    use host_scene::{NodeId, NodeKind, Scene, SceneEvent};
    use windows::Win32::Foundation::HWND as WinRsHwnd;
    use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, SAFEARRAY};
    use windows::Win32::System::Ole::{
        SafeArrayAccessData, SafeArrayDestroy, SafeArrayGetLBound, SafeArrayGetUBound,
        SafeArrayUnaccessData,
    };
    use windows::Win32::System::Variant::VARIANT;
    use windows::Win32::UI::Accessibility::{
        CUIAutomation, CUIAutomation8, IUIAutomation, IUIAutomation5, IUIAutomationElement,
        IUIAutomationGridItemPattern, IUIAutomationGridPattern, IUIAutomationInvokePattern,
        IUIAutomationItemContainerPattern, IUIAutomationNotificationEventHandler,
        IUIAutomationNotificationEventHandler_Impl, IUIAutomationRangeValuePattern,
        IUIAutomationScrollPattern, IUIAutomationSelectionItemPattern,
        IUIAutomationSelectionPattern, IUIAutomationTableItemPattern, IUIAutomationTablePattern,
        IUIAutomationTextPattern, IUIAutomationVirtualizedItemPattern, NotificationKind,
        NotificationKind_ActionAborted, NotificationKind_ActionCompleted, NotificationProcessing,
        NotificationProcessing_ImportantMostRecent, NotificationProcessing_MostRecent,
        ScrollAmount_LargeIncrement, ScrollAmount_NoAmount, TreeScope_Descendants,
        TreeScope_Subtree, UIA_AutomationIdPropertyId, UIA_ButtonControlTypeId,
        UIA_ControlTypePropertyId, UIA_DataGridControlTypeId, UIA_EditControlTypeId,
        UIA_GridItemPatternId, UIA_GridPatternId, UIA_HeaderItemControlTypeId, UIA_InvokePatternId,
        UIA_IsReadOnlyAttributeId, UIA_ItemContainerPatternId, UIA_ListControlTypeId,
        UIA_NamePropertyId, UIA_PROPERTY_ID, UIA_ProgressBarControlTypeId, UIA_RangeValuePatternId,
        UIA_ScrollPatternId, UIA_ScrollPatternNoScroll, UIA_SelectionItemIsSelectedPropertyId,
        UIA_SelectionItemPatternId, UIA_SelectionPatternId, UIA_TableItemPatternId,
        UIA_TablePatternId, UIA_TextPatternId, UIA_TreeControlTypeId, UIA_TreeItemControlTypeId,
        UIA_ValueValuePropertyId, UIA_VirtualizedItemPatternId,
    };
    use windows::core::{BSTR, Ref, Result as WinResult, implement};
    use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
    use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, MSG,
        PM_NOREMOVE, PeekMessageW, PostMessageW, PostQuitMessage, RegisterClassExW,
        SW_SHOWNOACTIVATE, ShowWindow, TranslateMessage, WM_APP, WM_CLOSE, WM_DESTROY,
        WM_GETOBJECT, WM_PAINT, WNDCLASSEXW, WS_CLIPCHILDREN, WS_EX_CONTROLPARENT,
        WS_OVERLAPPEDWINDOW,
    };
    use windows_sys::core::w;

    use super::{A11yShell, handle_wm_getobject_for_hwnd, is_placeholder};
    use crate::scene::uia_ext::{
        RealizeBroker, raise_menu_closed, raise_menu_mode_end, raise_menu_mode_start,
        raise_menu_opened, raise_tooltip_closed, raise_tooltip_opened, raise_window_closed,
        raise_window_opened, virtual_cell_stable_key, virtual_row_stable_key,
    };
    use crate::scene::{SceneHandle, SceneWireEvent, lookup_host};
    use crate::win32::SCENE_A11Y_ACTION;

    const SINGLE_SURFACE_UIA_CLASS: *const u16 = w!("RocSingleSurfaceUiaTest");
    const SHELL_HARNESS_UIA_CLASS: *const u16 = w!("RocA11yShellHarnessTest");
    const WM_RUN_HARNESS_CMD: u32 = WM_APP + 91;

    thread_local! {
        static TEST_WIRE_LOG: RefCell<Option<Arc<Mutex<Vec<SceneWireEvent>>>>> =
            const { RefCell::new(None) };
        static HARNESS_MAP: RefCell<HashMap<usize, HarnessEntry>> =
            RefCell::new(HashMap::new());
    }

    type HarnessCmd = (
        Box<dyn FnOnce(&mut Scene, &mut A11yShell) + Send>,
        mpsc::Sender<()>,
    );
    type HarnessActionHook = Box<dyn FnMut(&mut Scene, &mut A11yShell, Vec<SceneEvent>)>;
    type SendActionHook = Box<dyn FnMut(&mut Scene, &mut A11yShell, Vec<SceneEvent>) + Send>;

    struct HarnessEntry {
        scene: Scene,
        shell: A11yShell,
        title: String,
        cmds: Arc<Mutex<Vec<HarnessCmd>>>,
        on_actions: Option<HarnessActionHook>,
    }

    unsafe extern "system" fn single_surface_uia_wndproc(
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
            && let Ok(mut h) = host.try_borrow_mut()
        {
            let _ = h.handle_wm_paint();
            return 0;
        }
        if message == SCENE_A11Y_ACTION
            && let Some(host) = lookup_host(hwnd)
        {
            let (a11y_events, wire_events) = match host.try_borrow_mut() {
                Ok(mut h) => {
                    let (_, a11y) = h.handle_message(message, wparam, lparam);
                    let wire = h.drain_wire_events();
                    (a11y, wire)
                }
                Err(_) => {
                    // SAFETY: Retry once the concurrent host borrow ends.
                    unsafe { PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0) };
                    return 0;
                }
            };
            if let Some(ev) = a11y_events {
                ev.raise();
            }
            if !wire_events.is_empty() {
                TEST_WIRE_LOG.with(|slot| {
                    if let Some(log) = slot.borrow().as_ref()
                        && let Ok(mut guard) = log.lock()
                    {
                        guard.extend(wire_events);
                    }
                });
            }
            return 0;
        }
        if message == WM_CLOSE {
            // SAFETY: Destroys this test thread's window.
            unsafe { DestroyWindow(hwnd) };
            return 0;
        }
        if message == WM_DESTROY {
            // SAFETY: Exits this test thread's message loop.
            unsafe { PostQuitMessage(0) };
            return 0;
        }
        // SAFETY: Standard Win32 default window procedure.
        unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
    }

    unsafe extern "system" fn shell_harness_wndproc(
        hwnd: HWND,
        message: u32,
        wparam: WPARAM,
        lparam: LPARAM,
    ) -> LRESULT {
        let key = hwnd as usize;
        if message == WM_GETOBJECT {
            let deferred = HARNESS_MAP.with(|map| {
                let mut map = map.borrow_mut();
                let entry = map.get_mut(&key)?;
                entry
                    .shell
                    .handle_wm_getobject(&mut entry.scene, &entry.title, wparam, lparam)
            });
            if let Some(d) = deferred {
                return d.into_lresult();
            }
        }
        if message == SCENE_A11Y_ACTION {
            let (queued, announcements) = HARNESS_MAP.with(|map| {
                let mut map = map.borrow_mut();
                let Some(entry) = map.get_mut(&key) else {
                    return (None, Vec::new());
                };
                let _ = entry.shell.apply_pending_actions(&mut entry.scene);
                let events = entry.scene.drain_events();
                if let Some(mut hook) = entry.on_actions.take() {
                    hook(&mut entry.scene, &mut entry.shell, events);
                    entry.on_actions = Some(hook);
                }
                entry.scene.layout(640.0, 480.0, 1.0);
                let q = entry.shell.sync(&mut entry.scene, &entry.title);
                let anns = entry.shell.take_pending_announcements();
                (q, anns)
            });
            if let Some(ev) = queued {
                ev.raise();
            }
            A11yShell::raise_pending_announcements(announcements);
            return 0;
        }
        if message == WM_RUN_HARNESS_CMD {
            let (queued, announcements, done_senders) = HARNESS_MAP.with(|map| {
                let mut map = map.borrow_mut();
                let Some(entry) = map.get_mut(&key) else {
                    return (None, Vec::new(), Vec::new());
                };
                let cmds: Vec<HarnessCmd> = entry
                    .cmds
                    .lock()
                    .map(|mut g| g.drain(..).collect())
                    .unwrap_or_default();
                let mut senders = Vec::with_capacity(cmds.len());
                for (cmd, done) in cmds {
                    cmd(&mut entry.scene, &mut entry.shell);
                    senders.push(done);
                }
                entry.scene.layout(640.0, 480.0, 1.0);
                let q = entry.shell.sync(&mut entry.scene, &entry.title);
                let anns = entry.shell.take_pending_announcements();
                (q, anns, senders)
            });
            if let Some(ev) = queued {
                ev.raise();
            }
            A11yShell::raise_pending_announcements(announcements);
            for done in done_senders {
                let _ = done.send(());
            }
            return 0;
        }
        if message == WM_CLOSE {
            // SAFETY: Destroys this test thread's window.
            unsafe { DestroyWindow(hwnd) };
            return 0;
        }
        if message == WM_DESTROY {
            HARNESS_MAP.with(|map| {
                map.borrow_mut().remove(&key);
            });
            // SAFETY: Exits this test thread's message loop.
            unsafe { PostQuitMessage(0) };
            return 0;
        }
        // SAFETY: Standard Win32 default window procedure.
        unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
    }

    struct LiveShellHarness {
        hwnd_raw: usize,
        cmds: Arc<Mutex<Vec<HarnessCmd>>>,
        ui_thread: Option<std::thread::JoinHandle<()>>,
    }

    impl LiveShellHarness {
        fn spawn(
            title: &'static str,
            setup: impl FnOnce(&mut Scene, &mut A11yShell, HWND) + Send + 'static,
            on_actions: Option<SendActionHook>,
        ) -> Self {
            let (ready_tx, ready_rx) = mpsc::channel::<usize>();
            let cmds: Arc<Mutex<Vec<HarnessCmd>>> = Arc::new(Mutex::new(Vec::new()));
            let thread_cmds = Arc::clone(&cmds);
            let ui_thread = std::thread::spawn(move || {
                // SAFETY: Creates a dedicated headless test window and runs its Win32 message loop.
                unsafe {
                    let instance = GetModuleHandleW(null());
                    let wc = WNDCLASSEXW {
                        cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                        lpfnWndProc: Some(shell_harness_wndproc),
                        hInstance: instance,
                        lpszClassName: SHELL_HARNESS_UIA_CLASS,
                        ..WNDCLASSEXW::default()
                    };
                    let _ = RegisterClassExW(&wc);

                    let hwnd = CreateWindowExW(
                        WS_EX_CONTROLPARENT,
                        SHELL_HARNESS_UIA_CLASS,
                        w!("A11y Shell Harness"),
                        WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                        60,
                        60,
                        640,
                        480,
                        null_mut(),
                        null_mut(),
                        instance,
                        null(),
                    );
                    assert!(!hwnd.is_null(), "CreateWindowExW failed");

                    let mut scene = Scene::new();
                    let mut shell = A11yShell::new(hwnd);
                    setup(&mut scene, &mut shell, hwnd);
                    scene.layout(640.0, 480.0, 1.0);

                    let action_hook: Option<HarnessActionHook> =
                        on_actions.map(|h| h as HarnessActionHook);
                    HARNESS_MAP.with(|map| {
                        map.borrow_mut().insert(
                            hwnd as usize,
                            HarnessEntry {
                                scene,
                                shell,
                                title: title.to_owned(),
                                cmds: thread_cmds,
                                on_actions: action_hook,
                            },
                        );
                    });

                    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                    ready_tx.send(hwnd as usize).unwrap();

                    let mut msg = MSG::default();
                    while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                        TranslateMessage(&msg);
                        DispatchMessageW(&msg);
                    }
                }
            });
            let hwnd_raw = ready_rx
                .recv_timeout(Duration::from_secs(5))
                .expect("harness UI thread never started");
            Self {
                hwnd_raw,
                cmds,
                ui_thread: Some(ui_thread),
            }
        }

        fn run_on_ui(&self, f: impl FnOnce(&mut Scene, &mut A11yShell) + Send + 'static) {
            let (done_tx, done_rx) = mpsc::channel::<()>();
            if let Ok(mut guard) = self.cmds.lock() {
                guard.push((Box::new(f), done_tx));
            }
            // SAFETY: Posts command wakeup to the live harness HWND.
            unsafe { PostMessageW(self.hwnd_raw as HWND, WM_RUN_HARNESS_CMD, 0, 0) };
            done_rx
                .recv_timeout(Duration::from_secs(5))
                .expect("timed out waiting for UI harness command");
        }
    }

    impl Drop for LiveShellHarness {
        fn drop(&mut self) {
            // SAFETY: Always close the harness window on drop.
            unsafe { PostMessageW(self.hwnd_raw as HWND, WM_CLOSE, 0, 0) };
            if let Some(handle) = self.ui_thread.take() {
                let _ = handle.join();
            }
        }
    }

    fn read_runtime_id(el: &IUIAutomationElement) -> Vec<i32> {
        // SAFETY: `GetRuntimeId` returns an owned 1D `VT_I4` SAFEARRAY.
        unsafe {
            let sa: *mut SAFEARRAY = el.GetRuntimeId().expect("GetRuntimeId");
            assert!(!sa.is_null(), "GetRuntimeId returned null SAFEARRAY");
            let lb = SafeArrayGetLBound(sa, 1).expect("SafeArrayGetLBound");
            let ub = SafeArrayGetUBound(sa, 1).expect("SafeArrayGetUBound");
            let count = (ub - lb + 1) as usize;
            let mut data: *mut c_void = null_mut();
            SafeArrayAccessData(sa, &mut data).expect("SafeArrayAccessData");
            let slice = std::slice::from_raw_parts(data.cast::<i32>(), count).to_vec();
            let _ = SafeArrayUnaccessData(sa);
            let _ = SafeArrayDestroy(sa);
            slice
        }
    }

    fn wait_uia_control(
        uia: &IUIAutomation,
        parent: &IUIAutomationElement,
        name: &str,
        control_type: i32,
    ) -> IUIAutomationElement {
        let deadline = Instant::now() + Duration::from_secs(4);
        loop {
            // SAFETY: Standard UIA property condition search on a live element.
            let found = unsafe {
                let name_cond = uia
                    .CreatePropertyCondition(UIA_NamePropertyId, &VARIANT::from(name))
                    .expect("CreatePropertyCondition(Name)");
                let type_cond = uia
                    .CreatePropertyCondition(
                        UIA_ControlTypePropertyId,
                        &VARIANT::from(control_type),
                    )
                    .expect("CreatePropertyCondition(ControlType)");
                let both = uia
                    .CreateAndCondition(&name_cond, &type_cond)
                    .expect("CreateAndCondition");
                parent.FindFirst(TreeScope_Descendants, &both).ok()
            };
            if let Some(el) = found {
                return el;
            }
            assert!(
                Instant::now() < deadline,
                "timed out waiting for UIA element {name:?} (control_type={control_type})"
            );
            std::thread::sleep(Duration::from_millis(25));
        }
    }

    #[test]
    fn live_uia_single_surface_window_scroll_and_reentrant_borrow() {
        let _uia_guard = super::lock_live_uia_test();
        let wire_log: Arc<Mutex<Vec<SceneWireEvent>>> = Arc::new(Mutex::new(Vec::new()));
        let (ready_tx, ready_rx) = mpsc::channel::<usize>();
        let (elem_fetched_tx, elem_fetched_rx) = mpsc::channel::<()>();

        let ui_log = Arc::clone(&wire_log);
        let ui_thread = std::thread::spawn(move || {
            // SAFETY: Registers a test window class and runs a message loop on its own UI thread.
            unsafe {
                let instance = GetModuleHandleW(null());
                let wc = WNDCLASSEXW {
                    cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                    lpfnWndProc: Some(single_surface_uia_wndproc),
                    hInstance: instance,
                    lpszClassName: SINGLE_SURFACE_UIA_CLASS,
                    ..WNDCLASSEXW::default()
                };
                let _ = RegisterClassExW(&wc);

                let hwnd = CreateWindowExW(
                    WS_EX_CONTROLPARENT,
                    SINGLE_SURFACE_UIA_CLASS,
                    w!("Single Surface UIA Test"),
                    WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                    60,
                    60,
                    640,
                    480,
                    null_mut(),
                    null_mut(),
                    instance,
                    null(),
                );
                assert!(!hwnd.is_null(), "CreateWindowExW failed");

                TEST_WIRE_LOG.with(|slot| *slot.borrow_mut() = Some(ui_log));

                let handle = SceneHandle::new(hwnd, true, "Single Surface UIA Test");
                {
                    let mut host = handle.borrow_mut();
                    let s = host.scene_mut();

                    let scroll_root = NodeId(1);
                    s.create_node(scroll_root, NodeKind::Scroll);
                    s.set_attr(scroll_root, "spec-kind", "window-scroll");
                    s.set_attr(scroll_root, "layout-dir", "column");
                    s.set_attr(scroll_root, "layout-w", "100%");
                    s.set_attr(scroll_root, "layout-h", "100%");

                    let page = NodeId(2);
                    s.create_node(page, NodeKind::Box);
                    s.set_attr(page, "layout-dir", "column");
                    s.set_attr(page, "layout-gap", "8");
                    s.set_attr(page, "layout-pad", "16,16,16,16");

                    let decrease = NodeId(10);
                    s.create_node(decrease, NodeKind::Box);
                    s.set_attr(decrease, "layout-w", "100");
                    s.set_attr(decrease, "layout-h", "32");
                    s.set_attr(decrease, "a11y-role", "button");
                    s.set_attr(decrease, "a11y-name", "Decrease");
                    s.set_attr(decrease, "a11y-actions", "click,focus");
                    s.set_attr(decrease, "focusable", "true");

                    let picked_files = NodeId(20);
                    s.create_node(picked_files, NodeKind::Box);
                    s.set_attr(picked_files, "layout-w", "220");
                    s.set_attr(picked_files, "layout-h", "80");
                    s.set_attr(picked_files, "a11y-role", "list");
                    s.set_attr(picked_files, "a11y-name", "Picked files");

                    let grouped_tree = NodeId(30);
                    s.create_node(grouped_tree, NodeKind::Box);
                    s.set_attr(grouped_tree, "layout-w", "220");
                    s.set_attr(grouped_tree, "layout-h", "80");
                    s.set_attr(grouped_tree, "a11y-role", "tree");
                    s.set_attr(grouped_tree, "a11y-name", "Grouped files");

                    let tree_scroll = NodeId(31);
                    s.create_node(tree_scroll, NodeKind::Scroll);
                    s.set_attr(tree_scroll, "a11y-role", "generic");
                    s.set_attr(tree_scroll, "layout-dir", "column");

                    let group_txt = NodeId(32);
                    s.create_node(group_txt, NodeKind::Box);
                    s.set_attr(group_txt, "layout-h", "24");
                    s.set_attr(group_txt, "a11y-role", "tree-item");
                    s.set_attr(group_txt, "a11y-name", ".txt (1)");
                    s.set_attr(group_txt, "a11y-level", "1");
                    s.set_attr(group_txt, "a11y-expanded", "true");

                    let leaf_hello = NodeId(33);
                    s.create_node(leaf_hello, NodeKind::Box);
                    s.set_attr(leaf_hello, "layout-h", "24");
                    s.set_attr(leaf_hello, "a11y-role", "tree-item");
                    s.set_attr(leaf_hello, "a11y-name", "hello.txt");
                    s.set_attr(leaf_hello, "a11y-level", "2");

                    s.set_children(tree_scroll, &[group_txt, leaf_hello]);
                    s.set_children(grouped_tree, &[tree_scroll]);

                    let progress = NodeId(40);
                    s.create_node(progress, NodeKind::Box);
                    s.set_attr(progress, "layout-w", "240");
                    s.set_attr(progress, "layout-h", "8");
                    s.set_attr(progress, "a11y-role", "progress");
                    s.set_attr(progress, "a11y-name", "Transfer progress");
                    s.set_attr(progress, "a11y-read-only", "true");
                    s.set_attr(progress, "a11y-value-min", "0");
                    s.set_attr(progress, "a11y-value-max", "4");
                    s.set_attr(progress, "a11y-value-now", "1");

                    s.set_children(page, &[decrease, picked_files, grouped_tree, progress]);
                    s.set_children(scroll_root, &[page]);
                    s.set_root(Some(scroll_root));
                    host.layout_to_client();
                }

                ShowWindow(hwnd, SW_SHOWNOACTIVATE);

                // Hold a mutable borrow on `SceneHost` while the UIA client
                // sends `WM_GETOBJECT` (simulating `compositor.present()` COM
                // re-entrancy). `handle_wm_getobject_for_hwnd` must still return
                // a live AccessKit placeholder provider instead of falling back
                // to `DefWindowProcW`, then promote to Active once released.
                {
                    let _busy_guard = handle.borrow_mut();
                    ready_tx.send(hwnd as usize).unwrap();
                    let hold_deadline = Instant::now() + Duration::from_secs(3);
                    let mut msg = MSG::default();
                    while Instant::now() < hold_deadline {
                        // `PeekMessageW` dispatches incoming cross-thread sent
                        // messages (including `WM_GETOBJECT`) without removing
                        // posted messages.
                        let _ = PeekMessageW(&mut msg, null_mut(), 0, 0, PM_NOREMOVE);
                        if elem_fetched_rx.try_recv().is_ok() {
                            break;
                        }
                        std::thread::sleep(Duration::from_millis(5));
                    }
                    assert!(
                        is_placeholder(hwnd),
                        "re-entrant WM_GETOBJECT while SceneHost is borrowed must activate Placeholder"
                    );
                }

                let mut msg = MSG::default();
                while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                    TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }

                drop(handle);
                TEST_WIRE_LOG.with(|slot| *slot.borrow_mut() = None);
            }
        });

        let hwnd_raw = ready_rx
            .recv_timeout(Duration::from_secs(5))
            .expect("UI thread never created test HWND");

        let client_result = std::panic::catch_unwind(|| {
            // SAFETY: Live COM MTA IUIAutomation queries against the test HWND.
            unsafe {
                let _com = crate::win32::com::Apartment::mta().expect("CoInitializeEx MTA");
                let uia: IUIAutomation =
                    CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                        .expect("CoCreateInstance(CUIAutomation)");
                let root = uia
                    .ElementFromHandle(WinRsHwnd(hwnd_raw as *mut _))
                    .expect("ElementFromHandle");
                let framework = root
                    .CurrentFrameworkId()
                    .expect("CurrentFrameworkId")
                    .to_string();
                let _ = elem_fetched_tx.send(());
                assert_eq!(
                    framework, "AccessKit",
                    "re-entrant WM_GETOBJECT must bind AccessKit instead of Win32 HWND proxy"
                );

                let decrease = wait_uia_control(&uia, &root, "Decrease", UIA_ButtonControlTypeId.0);
                let invoke: IUIAutomationInvokePattern = decrease
                    .GetCurrentPatternAs(UIA_InvokePatternId)
                    .expect("Decrease lacks InvokePattern");
                invoke.Invoke().expect("Decrease.Invoke");

                let deadline = Instant::now() + Duration::from_secs(3);
                while Instant::now() < deadline {
                    if wire_log
                        .lock()
                        .is_ok_and(|g| g.iter().any(|ev| ev.node == 10 && ev.event == "click"))
                    {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(15));
                }
                assert!(
                    wire_log
                        .lock()
                        .is_ok_and(|g| g.iter().any(|ev| ev.node == 10 && ev.event == "click")),
                    "invoking Decrease over UIA must deliver a click wire event"
                );

                let _picked =
                    wait_uia_control(&uia, &root, "Picked files", UIA_ListControlTypeId.0);

                let tree = wait_uia_control(&uia, &root, "Grouped files", UIA_TreeControlTypeId.0);
                let group = wait_uia_control(&uia, &tree, ".txt (1)", UIA_TreeItemControlTypeId.0);
                let _leaf =
                    wait_uia_control(&uia, &group, "hello.txt", UIA_TreeItemControlTypeId.0);

                let progress = wait_uia_control(
                    &uia,
                    &root,
                    "Transfer progress",
                    UIA_ProgressBarControlTypeId.0,
                );
                let range: IUIAutomationRangeValuePattern = progress
                    .GetCurrentPatternAs(UIA_RangeValuePatternId)
                    .expect("Transfer progress lacks RangeValuePattern");
                assert!(
                    range
                        .CurrentIsReadOnly()
                        .expect("CurrentIsReadOnly")
                        .as_bool(),
                    "Transfer progress must be read-only"
                );
                let min = range.CurrentMinimum().expect("CurrentMinimum");
                let max = range.CurrentMaximum().expect("CurrentMaximum");
                let val = range.CurrentValue().expect("CurrentValue");
                let ratio = (val - min) / (max - min);
                assert!(
                    (ratio - 0.25).abs() < 0.001,
                    "expected quarter-complete progress ratio 0.25, got {ratio}"
                );
            }
        });

        // SAFETY: Always shut down the UI thread window even if an assertion failed.
        unsafe { PostMessageW(hwnd_raw as HWND, WM_CLOSE, 0, 0) };
        ui_thread.join().expect("UI thread panicked");

        if let Err(payload) = client_result {
            std::panic::resume_unwind(payload);
        }
    }

    #[test]
    fn live_uia_labeled_by_headers_grid_table_selection_and_readonly_text() {
        let _uia_guard = super::lock_live_uia_test();
        let on_actions = Box::new(
            |scene: &mut Scene, _shell: &mut A11yShell, events: Vec<SceneEvent>| {
                for ev in events {
                    if let SceneEvent::A11yAction { node, payload } = ev {
                        match payload.as_str() {
                            "select" => {
                                for cid in [
                                    NodeId(211),
                                    NodeId(212),
                                    NodeId(213),
                                    NodeId(221),
                                    NodeId(222),
                                    NodeId(223),
                                ] {
                                    scene.set_attr(
                                        cid,
                                        "a11y-selected",
                                        if cid == node { "true" } else { "false" },
                                    );
                                }
                            }
                            "add-to-selection" => {
                                scene.set_attr(node, "a11y-selected", "true");
                            }
                            "remove-from-selection" => {
                                scene.set_attr(node, "a11y-selected", "false");
                            }
                            _ => {}
                        }
                    }
                }
            },
        );

        let harness = LiveShellHarness::spawn(
            "UIA Parity Test",
            |s, _shell, _hwnd| {
                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-dir", "column");
                s.set_attr(root, "layout-w", "100%");
                s.set_attr(root, "layout-h", "100%");

                let lbl = NodeId(10);
                s.create_node(lbl, NodeKind::Text);
                s.set_attr(lbl, "a11y-id", "title-label");
                s.set_text(lbl, "Title");
                s.set_attr(lbl, "layout-w", "120");
                s.set_attr(lbl, "layout-h", "24");

                let edit = NodeId(11);
                s.create_node(edit, NodeKind::TextEdit);
                s.set_attr(edit, "a11y-name", "Title");
                s.set_attr(edit, "a11y-labelled-by", "title-label");
                s.set_attr(edit, "focusable", "true");
                s.set_attr(edit, "layout-w", "200");
                s.set_attr(edit, "layout-h", "32");
                s.set_text(edit, "Dune");

                let readonly_edit = NodeId(12);
                s.create_node(readonly_edit, NodeKind::TextEdit);
                s.set_attr(readonly_edit, "a11y-name", "Contents");
                s.set_attr(readonly_edit, "read-only", "true");
                s.set_attr(readonly_edit, "a11y-read-only", "true");
                s.set_attr(readonly_edit, "multiline", "true");
                s.set_attr(readonly_edit, "focusable", "true");
                s.set_attr(readonly_edit, "layout-w", "240");
                s.set_attr(readonly_edit, "layout-h", "60");
                s.set_text(readonly_edit, "hello from a fixture");

                let grid = NodeId(200);
                s.create_node(grid, NodeKind::Box);
                s.set_attr(grid, "layout-dir", "column");
                s.set_attr(grid, "layout-w", "420");
                s.set_attr(grid, "layout-h", "140");
                s.set_attr(grid, "a11y-role", "grid");
                s.set_attr(grid, "a11y-name", "Stock counts");
                s.set_attr(grid, "a11y-row-count", "2");
                s.set_attr(grid, "a11y-col-count", "3");
                s.set_attr(grid, "a11y-multiselectable", "true");

                let header = NodeId(201);
                s.create_node(header, NodeKind::Box);
                s.set_attr(header, "layout-dir", "row");
                s.set_attr(header, "layout-h", "28");
                s.set_attr(header, "a11y-role", "header");
                let headers = [
                    (202, "Item", "0"),
                    (203, "Expected", "1"),
                    (204, "Counted", "2"),
                ];
                let mut header_ids = Vec::new();
                for (id, name, col) in headers {
                    let nid = NodeId(id);
                    s.create_node(nid, NodeKind::Box);
                    s.set_attr(nid, "layout-w", "120");
                    s.set_attr(nid, "layout-h", "28");
                    s.set_attr(nid, "a11y-role", "column-header");
                    s.set_attr(nid, "a11y-name", name);
                    s.set_attr(nid, "a11y-col-index", col);
                    header_ids.push(nid);
                }
                s.set_children(header, &header_ids);

                let build_row =
                    |s: &mut Scene,
                     row_id: u64,
                     row_idx: &str,
                     row_name: &str,
                     stable_row: &str,
                     cells: [(u64, &str, &str, &str, bool); 3]| {
                        let r = NodeId(row_id);
                        s.create_node(r, NodeKind::Box);
                        s.set_attr(r, "layout-dir", "row");
                        s.set_attr(r, "layout-h", "28");
                        s.set_attr(r, "a11y-role", "row");
                        s.set_attr(r, "a11y-name", row_name);
                        s.set_attr(r, "a11y-row-index", row_idx);
                        s.set_attr(r, "a11y-stable-key", stable_row);
                        let mut cids = Vec::new();
                        for (cid, col, val, stable_cell, selected) in cells {
                            let cn = NodeId(cid);
                            s.create_node(cn, NodeKind::Box);
                            s.set_attr(cn, "layout-w", "120");
                            s.set_attr(cn, "layout-h", "28");
                            s.set_attr(cn, "a11y-role", "cell");
                            s.set_attr(cn, "a11y-name", val);
                            s.set_attr(cn, "a11y-value-text", val);
                            s.set_attr(cn, "a11y-row-index", row_idx);
                            s.set_attr(cn, "a11y-col-index", col);
                            s.set_attr(cn, "a11y-stable-key", stable_cell);
                            s.set_attr(
                                cn,
                                "a11y-selected",
                                if selected { "true" } else { "false" },
                            );
                            s.set_attr(
                                cn,
                                "a11y-actions",
                                "select,add-to-selection,remove-from-selection",
                            );
                            cids.push(cn);
                        }
                        s.set_children(r, &cids);
                        r
                    };

                let row_paper = build_row(
                    s,
                    210,
                    "0",
                    "Paper",
                    "row:paper",
                    [
                        (211, "0", "Paper", "cell:paper:0", false),
                        (212, "1", "5", "cell:paper:1", false),
                        (213, "2", "4", "cell:paper:2", true),
                    ],
                );
                let row_labels = build_row(
                    s,
                    220,
                    "1",
                    "Labels",
                    "row:labels",
                    [
                        (221, "0", "Labels", "cell:labels:0", false),
                        (222, "1", "8", "cell:labels:1", false),
                        (223, "2", "8", "cell:labels:2", false),
                    ],
                );

                s.set_children(grid, &[header, row_paper, row_labels]);
                s.set_children(root, &[lbl, edit, readonly_edit, grid]);
                s.set_root(Some(root));
            },
            Some(on_actions),
        );

        // SAFETY: Live COM MTA IUIAutomation queries against the harness HWND.
        unsafe {
            let _com = crate::win32::com::Apartment::mta().expect("CoInitializeEx MTA");
            let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                .expect("CoCreateInstance(CUIAutomation)");
            let root = uia
                .ElementFromHandle(WinRsHwnd(harness.hwnd_raw as *mut _))
                .expect("ElementFromHandle");

            // 1. LabeledBy
            let title_edit = wait_uia_control(&uia, &root, "Title", UIA_EditControlTypeId.0);
            let labeled_by = title_edit
                .CurrentLabeledBy()
                .expect("Title edit must expose CurrentLabeledBy");
            assert_eq!(
                labeled_by
                    .CurrentName()
                    .expect("LabeledBy.Name")
                    .to_string(),
                "Title"
            );

            // 2. IsReadOnlyAttribute on TextRange
            let contents = wait_uia_control(&uia, &root, "Contents", UIA_EditControlTypeId.0);
            let text_pat: IUIAutomationTextPattern = contents
                .GetCurrentPatternAs(UIA_TextPatternId)
                .expect("Contents lacks TextPattern");
            let doc = text_pat.DocumentRange().expect("DocumentRange");
            let doc_text = doc.GetText(-1).expect("GetText").to_string();
            assert!(
                doc_text.contains("hello from a fixture"),
                "unexpected DocumentRange text: {doc_text:?}"
            );
            let ro_attr = doc
                .GetAttributeValue(UIA_IsReadOnlyAttributeId)
                .expect("GetAttributeValue(IsReadOnly)");
            assert!(
                bool::try_from(&ro_attr).unwrap_or(false),
                "read-only TextEdit DocumentRange must report IsReadOnlyAttribute == true"
            );

            // 3. HeaderItem, Grid, Table, GridItem, TableItem, Selection
            let grid_el =
                wait_uia_control(&uia, &root, "Stock counts", UIA_DataGridControlTypeId.0);
            let _status_hdr =
                wait_uia_control(&uia, &grid_el, "Counted", UIA_HeaderItemControlTypeId.0);

            let grid_pat: IUIAutomationGridPattern = grid_el
                .GetCurrentPatternAs(UIA_GridPatternId)
                .expect("Stock counts lacks GridPattern");
            assert_eq!(grid_pat.CurrentRowCount().expect("RowCount"), 2);
            assert_eq!(grid_pat.CurrentColumnCount().expect("ColumnCount"), 3);

            let table_pat: IUIAutomationTablePattern = grid_el
                .GetCurrentPatternAs(UIA_TablePatternId)
                .expect("Stock counts lacks TablePattern");
            let col_headers = table_pat
                .GetCurrentColumnHeaders()
                .expect("GetCurrentColumnHeaders");
            assert_eq!(col_headers.Length().expect("headers.Length"), 3);
            let hdr_names: Vec<String> = (0..3)
                .map(|i| {
                    let h = col_headers.GetElement(i).expect("GetElement");
                    assert_eq!(
                        h.CurrentControlType().expect("hdr ControlType"),
                        UIA_HeaderItemControlTypeId
                    );
                    h.CurrentName().expect("hdr Name").to_string()
                })
                .collect();
            assert_eq!(hdr_names, vec!["Item", "Expected", "Counted"]);

            let cell_0_2 = grid_pat.GetItem(0, 2).expect("GetItem(0, 2)");
            let grid_item: IUIAutomationGridItemPattern = cell_0_2
                .GetCurrentPatternAs(UIA_GridItemPatternId)
                .expect("cell lacks GridItemPattern");
            assert_eq!(grid_item.CurrentRow().expect("Row"), 0);
            assert_eq!(grid_item.CurrentColumn().expect("Column"), 2);

            let table_item: IUIAutomationTableItemPattern = cell_0_2
                .GetCurrentPatternAs(UIA_TableItemPatternId)
                .expect("cell lacks TableItemPattern");
            let cell_headers = table_item
                .GetCurrentColumnHeaderItems()
                .expect("GetCurrentColumnHeaderItems");
            assert_eq!(cell_headers.Length().expect("cell_headers.Length"), 1);
            assert_eq!(
                cell_headers
                    .GetElement(0)
                    .expect("hdr 0")
                    .CurrentName()
                    .expect("hdr 0 Name")
                    .to_string(),
                "Counted"
            );

            // Multi-cell SelectionPattern + AddToSelection
            let sel_pat: IUIAutomationSelectionPattern = grid_el
                .GetCurrentPatternAs(UIA_SelectionPatternId)
                .expect("Stock counts lacks SelectionPattern");
            assert!(
                sel_pat
                    .CurrentCanSelectMultiple()
                    .expect("CanSelectMultiple")
                    .as_bool()
            );
            let initial_sel = sel_pat.GetCurrentSelection().expect("GetCurrentSelection");
            assert_eq!(initial_sel.Length().expect("initial_sel.Length"), 1);

            let cell_1_2 = grid_pat.GetItem(1, 2).expect("GetItem(1, 2)");
            let labels_cell_rid_before = read_runtime_id(&cell_1_2);
            let cell_1_2_sel: IUIAutomationSelectionItemPattern = cell_1_2
                .GetCurrentPatternAs(UIA_SelectionItemPatternId)
                .expect("cell (1,2) lacks SelectionItemPattern");
            cell_1_2_sel.AddToSelection().expect("AddToSelection");

            let deadline = Instant::now() + Duration::from_secs(3);
            let mut sel_len = 0;
            while Instant::now() < deadline {
                sel_len = sel_pat
                    .GetCurrentSelection()
                    .expect("GetCurrentSelection")
                    .Length()
                    .expect("Length");
                if sel_len == 2 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            assert_eq!(sel_len, 2, "AddToSelection must select both grid cells");

            // Reverse row order and verify stable RuntimeId invariance for Labels cell (now at row 0).
            harness.run_on_ui(|s, _shell| {
                s.set_attr(NodeId(220), "a11y-row-index", "0");
                for cid in [NodeId(221), NodeId(222), NodeId(223)] {
                    s.set_attr(cid, "a11y-row-index", "0");
                }
                s.set_attr(NodeId(210), "a11y-row-index", "1");
                for cid in [NodeId(211), NodeId(212), NodeId(213)] {
                    s.set_attr(cid, "a11y-row-index", "1");
                }
                s.set_children(NodeId(200), &[NodeId(201), NodeId(220), NodeId(210)]);
            });

            let moved_cell_0_2 = grid_pat.GetItem(0, 2).expect("GetItem(0, 2) after reorder");
            assert_eq!(
                read_runtime_id(&moved_cell_0_2),
                labels_cell_rid_before,
                "stable_runtime_id must preserve RuntimeId across row reorder"
            );
        }
    }

    #[derive(Clone, Debug)]
    struct CapturedNotification {
        kind: NotificationKind,
        processing: NotificationProcessing,
        display: String,
        activity: String,
    }

    #[implement(IUIAutomationNotificationEventHandler)]
    struct TestNotificationHandler {
        events: Arc<Mutex<Vec<CapturedNotification>>>,
    }

    #[allow(non_snake_case)]
    impl IUIAutomationNotificationEventHandler_Impl for TestNotificationHandler_Impl {
        fn HandleNotificationEvent(
            &self,
            _sender: Ref<IUIAutomationElement>,
            notificationkind: NotificationKind,
            notificationprocessing: NotificationProcessing,
            displaystring: &BSTR,
            activityid: &BSTR,
        ) -> WinResult<()> {
            if let Ok(mut guard) = self.events.lock() {
                guard.push(CapturedNotification {
                    kind: notificationkind,
                    processing: notificationprocessing,
                    display: displaystring.to_string(),
                    activity: activityid.to_string(),
                });
            }
            Ok(())
        }
    }

    #[test]
    fn live_uia5_notification_events_repeated_and_unmounted_toast_fallback() {
        let _uia_guard = super::lock_live_uia_test();
        let harness = LiveShellHarness::spawn(
            "Notification Test",
            |s, _shell, _hwnd| {
                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-dir", "column");
                s.set_attr(root, "layout-w", "100%");
                s.set_attr(root, "layout-h", "100%");

                let field = NodeId(10);
                s.create_node(field, NodeKind::Box);
                s.set_attr(field, "layout-w", "200");
                s.set_attr(field, "layout-h", "32");
                s.set_attr(field, "a11y-role", "status");
                s.set_attr(field, "a11y-name", "Date status");

                s.set_children(root, &[field]);
                s.set_root(Some(root));
            },
            None,
        );

        let captured: Arc<Mutex<Vec<CapturedNotification>>> = Arc::new(Mutex::new(Vec::new()));

        // SAFETY: Live COM MTA IUIAutomation5 notification subscription against harness HWND.
        unsafe {
            let _com = crate::win32::com::Apartment::mta().expect("CoInitializeEx MTA");
            let uia5: IUIAutomation5 =
                CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)
                    .expect("CoCreateInstance(CUIAutomation8 -> IUIAutomation5)");
            let root = uia5
                .ElementFromHandle(WinRsHwnd(harness.hwnd_raw as *mut _))
                .expect("ElementFromHandle");
            assert_eq!(
                root.CurrentFrameworkId().expect("FrameworkId").to_string(),
                "AccessKit"
            );

            let handler: IUIAutomationNotificationEventHandler = TestNotificationHandler {
                events: Arc::clone(&captured),
            }
            .into();
            uia5.AddNotificationEventHandler(&root, TreeScope_Subtree, None, &handler)
                .expect("AddNotificationEventHandler");

            // 1. Assertive validation error.
            harness.run_on_ui(|s, _shell| {
                s.set_attr(
                    NodeId(10),
                    "a11y-announce",
                    "1|assertive|action-aborted|roc.validation.date|Enter a valid date.",
                );
            });

            // 2. Repeated identical string with incremented sequence number.
            harness.run_on_ui(|s, _shell| {
                s.set_attr(
                    NodeId(10),
                    "a11y-announce",
                    "2|assertive|action-aborted|roc.validation.date|Enter a valid date.",
                );
            });

            // 3. Transient toast that unmounts BEFORE sync — must fall back to root_provider().
            harness.run_on_ui(|s, _shell| {
                let toast = NodeId(99);
                s.create_node(toast, NodeKind::Box);
                s.set_attr(toast, "a11y-role", "status");
                s.set_attr(
                    toast,
                    "a11y-announce",
                    "3|polite|action-completed|roc.toast.save|Saved successfully",
                );
                s.set_children(NodeId(1), &[NodeId(10), toast]);
                // Immediately unmount the transient toast before `sync` runs.
                s.set_children(NodeId(1), &[NodeId(10)]);
                s.remove_node(toast);
            });

            let deadline = Instant::now() + Duration::from_secs(4);
            while Instant::now() < deadline {
                if captured.lock().is_ok_and(|g| g.len() >= 3) {
                    break;
                }
                std::thread::sleep(Duration::from_millis(25));
            }

            let _ = uia5.RemoveNotificationEventHandler(&root, &handler);

            let events = captured.lock().unwrap().clone();
            assert!(
                events.len() >= 3,
                "expected 3 UIA NotificationEvents (first, repeated, unmounted toast), got {events:?}"
            );
            assert_eq!(events[0].kind, NotificationKind_ActionAborted);
            assert_eq!(
                events[0].processing,
                NotificationProcessing_ImportantMostRecent
            );
            assert_eq!(events[0].display, "Enter a valid date.");
            assert_eq!(events[0].activity, "roc.validation.date");

            assert_eq!(events[1].kind, NotificationKind_ActionAborted);
            assert_eq!(events[1].display, "Enter a valid date.");

            assert_eq!(events[2].kind, NotificationKind_ActionCompleted);
            assert_eq!(events[2].processing, NotificationProcessing_MostRecent);
            assert_eq!(events[2].display, "Saved successfully");
            assert_eq!(events[2].activity, "roc.toast.save");
        }
    }

    fn mount_virtual_grid_window(
        scene: &mut Scene,
        grid_id: NodeId,
        start_row: usize,
        visible_count: usize,
        total_rows: usize,
    ) {
        // Clear any previously mounted synthetic row nodes under `grid_id`.
        let old_children = scene
            .node(grid_id)
            .map(|n| n.children.clone())
            .unwrap_or_default();
        scene.set_children(grid_id, &[]);
        for child in old_children {
            let grandchildren = scene
                .node(child)
                .map(|n| n.children.clone())
                .unwrap_or_default();
            for gc in grandchildren {
                scene.remove_node(gc);
            }
            scene.remove_node(child);
        }

        let end_row = (start_row + visible_count).min(total_rows);
        let mut row_ids = Vec::with_capacity(end_row.saturating_sub(start_row));
        for (offset, row_idx) in (start_row..end_row).enumerate() {
            let slot = (row_idx as u32) + 1;
            let row_node = NodeId(10_000 + (offset as u64) * 10);
            scene.create_node(row_node, NodeKind::Box);
            scene.set_attr(row_node, "layout-dir", "row");
            scene.set_attr(row_node, "layout-h", "24");
            scene.set_attr(row_node, "a11y-role", "row");
            scene.set_attr(row_node, "a11y-name", &format!("Row {row_idx}"));
            scene.set_attr(row_node, "a11y-row-index", &row_idx.to_string());
            scene.set_attr(
                row_node,
                "a11y-stable-key",
                &virtual_row_stable_key(grid_id, slot),
            );

            let mut cell_ids = Vec::with_capacity(4);
            for col in 0..4usize {
                let cell_node = NodeId(row_node.0 + 1 + (col as u64));
                scene.create_node(cell_node, NodeKind::Box);
                scene.set_attr(cell_node, "layout-w", "120");
                scene.set_attr(cell_node, "layout-h", "24");
                scene.set_attr(cell_node, "a11y-role", "cell");
                let text = format!("R{row_idx}C{col}");
                scene.set_attr(cell_node, "a11y-name", &text);
                scene.set_attr(cell_node, "a11y-value-text", &text);
                scene.set_attr(cell_node, "a11y-row-index", &row_idx.to_string());
                scene.set_attr(cell_node, "a11y-col-index", &col.to_string());
                scene.set_attr(
                    cell_node,
                    "a11y-stable-key",
                    &virtual_cell_stable_key(grid_id, slot, col),
                );
                cell_ids.push(cell_node);
            }
            scene.set_children(row_node, &cell_ids);
            row_ids.push(row_node);
        }
        scene.set_children(grid_id, &row_ids);
    }

    #[test]
    fn live_uia_virtualized_100k_grid_item_container_realize_and_scroll() {
        let _uia_guard = super::lock_live_uia_test();
        const TOTAL_ROWS: usize = 100_000;
        const VISIBLE_ROWS: usize = 20;
        const SCROLL_ID: NodeId = NodeId(2);
        const GRID_ID: NodeId = NodeId(3);

        let rows: Vec<VirtualRowEntry> = (0..TOTAL_ROWS)
            .map(|i| VirtualRowEntry {
                row_index: i,
                stable_slot: (i as u32) + 1,
                stable_key: None,
                key: format!("row-{i}"),
                name: format!("Row {i}"),
                cell_values: vec![
                    format!("R{i}C0"),
                    format!("R{i}C1"),
                    format!("R{i}C2"),
                    format!("R{i}C3"),
                ],
                selected: i == 75_000,
            })
            .collect();
        let vc_snapshot = Arc::new(VirtualCollectionSnapshot {
            generation: 1,
            total_rows: TOTAL_ROWS,
            column_count: 4,
            rows,
        });

        let on_actions = Box::new(
            move |scene: &mut Scene, shell: &mut A11yShell, events: Vec<SceneEvent>| {
                for ev in events {
                    if let SceneEvent::A11yAction { node, payload } = ev
                        && node == GRID_ID
                        && let Some(row_str) = payload.strip_prefix("realize-row:")
                        && let Ok(row_idx) = row_str.parse::<usize>()
                    {
                        let start = row_idx.saturating_sub(5);
                        mount_virtual_grid_window(scene, GRID_ID, start, VISIBLE_ROWS, TOTAL_ROWS);
                        scene.layout(640.0, 480.0, 1.0);
                        let _ = shell.sync(scene, "Virtual 100k Grid");
                        shell.notify_realize_complete(GRID_ID, row_idx);
                    }
                }
            },
        );

        let setup_snap = Arc::clone(&vc_snapshot);
        let harness = LiveShellHarness::spawn(
            "Virtual 100k Grid",
            move |s, shell, _hwnd| {
                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-dir", "column");
                s.set_attr(root, "layout-w", "100%");
                s.set_attr(root, "layout-h", "100%");

                // Scrollable container with tall content (content_h > view_h) for IScrollProvider.
                s.create_node(SCROLL_ID, NodeKind::Scroll);
                s.set_attr(SCROLL_ID, "a11y-name", "Records viewport");
                s.set_attr(SCROLL_ID, "layout-dir", "column");
                s.set_attr(SCROLL_ID, "layout-w", "600");
                s.set_attr(SCROLL_ID, "layout-h", "200");
                s.set_attr(SCROLL_ID, "scroll-axis", "y");

                let tall_spacer = NodeId(50);
                s.create_node(tall_spacer, NodeKind::Box);
                s.set_attr(tall_spacer, "layout-w", "580");
                s.set_attr(tall_spacer, "layout-h", "2000");
                s.set_children(SCROLL_ID, &[tall_spacer]);

                // 100k-row virtualized DataGrid exposing only 20 live rows.
                s.create_node(GRID_ID, NodeKind::Box);
                s.set_attr(GRID_ID, "layout-dir", "column");
                s.set_attr(GRID_ID, "layout-w", "600");
                s.set_attr(GRID_ID, "layout-h", "240");
                s.set_attr(GRID_ID, "a11y-role", "grid");
                s.set_attr(GRID_ID, "a11y-name", "Big dataset");
                s.set_attr(GRID_ID, "a11y-row-count", &TOTAL_ROWS.to_string());
                s.set_attr(GRID_ID, "a11y-col-count", "4");

                mount_virtual_grid_window(s, GRID_ID, 0, VISIBLE_ROWS, TOTAL_ROWS);
                s.set_children(root, &[SCROLL_ID, GRID_ID]);
                s.set_root(Some(root));

                shell.set_virtual_collection(GRID_ID, Some(setup_snap));
            },
            Some(on_actions),
        );

        // SAFETY: Live COM MTA IUIAutomation queries against the 100k-row virtualized grid.
        unsafe {
            let _com = crate::win32::com::Apartment::mta().expect("CoInitializeEx MTA");
            let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                .expect("CoCreateInstance(CUIAutomation)");
            let root = uia
                .ElementFromHandle(WinRsHwnd(harness.hwnd_raw as *mut _))
                .expect("ElementFromHandle");

            let grid_el = wait_uia_control(&uia, &root, "Big dataset", UIA_DataGridControlTypeId.0);
            let grid_pat: IUIAutomationGridPattern = grid_el
                .GetCurrentPatternAs(UIA_GridPatternId)
                .expect("Big dataset lacks GridPattern");
            assert_eq!(
                grid_pat.CurrentRowCount().expect("RowCount"),
                TOTAL_ROWS as i32
            );
            assert_eq!(grid_pat.CurrentColumnCount().expect("ColumnCount"), 4);

            // 1. Bounded tree exposure: FindAll(Descendants) completes in < 250 ms.
            let true_cond = uia.CreateTrueCondition().expect("CreateTrueCondition");
            let t0 = Instant::now();
            let descendants = grid_el
                .FindAll(TreeScope_Descendants, &true_cond)
                .expect("FindAll");
            let find_all_elapsed = t0.elapsed();
            let desc_count = descendants.Length().expect("descendants.Length");
            assert!(
                find_all_elapsed < Duration::from_millis(250),
                "FindAll on 100k virtualized grid took {find_all_elapsed:?} (>= 250 ms)"
            );
            assert!(
                desc_count <= 200,
                "expected bounded materialized descendants (<= 200), got {desc_count}"
            );

            // 2. ItemContainer::FindItemByProperty over 100k rows completes in < 50 ms.
            let ic_pat: IUIAutomationItemContainerPattern = grid_el
                .GetCurrentPatternAs(UIA_ItemContainerPatternId)
                .expect("Big dataset lacks ItemContainerPattern");
            let t1 = Instant::now();
            let virtual_row = ic_pat
                .FindItemByProperty(None, UIA_NamePropertyId, &VARIANT::from("Row 75000"))
                .expect("FindItemByProperty(Row 75000)");
            let find_item_elapsed = t1.elapsed();
            assert!(
                find_item_elapsed < Duration::from_millis(50),
                "FindItemByProperty over 100k rows took {find_item_elapsed:?} (>= 50 ms)"
            );
            assert_eq!(
                virtual_row
                    .CurrentName()
                    .expect("virtual_row.Name")
                    .to_string(),
                "Row 75000"
            );
            assert!(
                virtual_row
                    .CurrentIsOffscreen()
                    .expect("virtual_row.IsOffscreen")
                    .as_bool(),
                "unmaterialized row 75000 must report IsOffscreen == true"
            );
            let virtual_row_rid = read_runtime_id(&virtual_row);

            // Off-screen Grid.GetItem(75000, 1) returns VirtualizedItem with stable RuntimeId.
            let virtual_cell = grid_pat
                .GetItem(75_000, 1)
                .expect("GetItem(75000, 1) before Realize");
            assert!(
                virtual_cell
                    .CurrentIsOffscreen()
                    .expect("virtual_cell.IsOffscreen")
                    .as_bool()
            );
            let virtual_cell_rid = read_runtime_id(&virtual_cell);

            // 3. Realize() brings row 75,000 into the materialized viewport with invariant RuntimeId.
            let virt_pat: IUIAutomationVirtualizedItemPattern = virtual_row
                .GetCurrentPatternAs(UIA_VirtualizedItemPatternId)
                .expect("virtual_row lacks VirtualizedItemPattern");
            virt_pat.Realize().expect("Realize(75000)");

            let realized_row = ic_pat
                .FindItemByProperty(None, UIA_NamePropertyId, &VARIANT::from("Row 75000"))
                .expect("FindItemByProperty(Row 75000) after Realize");
            assert_eq!(
                read_runtime_id(&realized_row),
                virtual_row_rid,
                "Row RuntimeId must be invariant across VirtualizedItem -> materialized PlatformNode"
            );

            let realized_cell = grid_pat
                .GetItem(75_000, 1)
                .expect("GetItem(75000, 1) after Realize");
            assert_eq!(
                read_runtime_id(&realized_cell),
                virtual_cell_rid,
                "Cell RuntimeId must be invariant across VirtualizedItem -> materialized PlatformNode"
            );
            assert_eq!(
                realized_cell
                    .CurrentName()
                    .expect("realized_cell.Name")
                    .to_string(),
                "R75000C1"
            );

            // Additional ItemContainer property queries: sequential walk (`property_id == 0`),
            // AutomationId, ValueValue, and SelectionItemIsSelected.
            let first_walk = ic_pat
                .FindItemByProperty(None, UIA_PROPERTY_ID(0), &VARIANT::default())
                .expect("FindItemByProperty(0, start=None)");
            assert_eq!(
                first_walk.CurrentName().expect("first_walk").to_string(),
                "Row 0"
            );
            let second_walk = ic_pat
                .FindItemByProperty(&first_walk, UIA_PROPERTY_ID(0), &VARIANT::default())
                .expect("FindItemByProperty(0, start=Row 0)");
            assert_eq!(
                second_walk.CurrentName().expect("second_walk").to_string(),
                "Row 1"
            );

            let by_auto = ic_pat
                .FindItemByProperty(
                    None,
                    UIA_AutomationIdPropertyId,
                    &VARIANT::from("row-50000"),
                )
                .expect("FindItemByProperty(AutomationId)");
            assert_eq!(
                by_auto.CurrentName().expect("by_auto").to_string(),
                "Row 50000"
            );

            let by_val = ic_pat
                .FindItemByProperty(None, UIA_ValueValuePropertyId, &VARIANT::from("R42000C2"))
                .expect("FindItemByProperty(ValueValue)");
            assert_eq!(
                by_val.CurrentName().expect("by_val").to_string(),
                "Row 42000"
            );

            let by_sel = ic_pat
                .FindItemByProperty(
                    None,
                    UIA_SelectionItemIsSelectedPropertyId,
                    &VARIANT::from(true),
                )
                .expect("FindItemByProperty(IsSelected)");
            assert_eq!(
                by_sel.CurrentName().expect("by_sel").to_string(),
                "Row 75000"
            );

            // 4. IScrollProvider on NodeKind::Scroll.
            let name_cond = uia
                .CreatePropertyCondition(UIA_NamePropertyId, &VARIANT::from("Records viewport"))
                .expect("CreatePropertyCondition");
            let scroll_el = root
                .FindFirst(TreeScope_Descendants, &name_cond)
                .expect("FindFirst(Records viewport)");
            let scroll_pat: IUIAutomationScrollPattern = scroll_el
                .GetCurrentPatternAs(UIA_ScrollPatternId)
                .expect("Records viewport lacks ScrollPattern");
            assert!(
                scroll_pat
                    .CurrentVerticallyScrollable()
                    .expect("VerticallyScrollable")
                    .as_bool(),
                "Records viewport must be vertically scrollable"
            );
            assert!(
                !scroll_pat
                    .CurrentHorizontallyScrollable()
                    .expect("HorizontallyScrollable")
                    .as_bool(),
                "Y-only scroll viewport must not be horizontally scrollable"
            );
            let view_size = scroll_pat
                .CurrentVerticalViewSize()
                .expect("VerticalViewSize");
            assert!(
                (view_size - 10.0).abs() < 1.0,
                "expected ~10% vertical view size (200/2000), got {view_size}"
            );

            scroll_pat
                .SetScrollPercent(UIA_ScrollPatternNoScroll, 50.0)
                .expect("SetScrollPercent(-1, 50)");
            let deadline = Instant::now() + Duration::from_secs(3);
            let mut pct = 0.0;
            while Instant::now() < deadline {
                pct = scroll_pat
                    .CurrentVerticalScrollPercent()
                    .expect("VerticalScrollPercent");
                if (pct - 50.0).abs() < 1.0 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            assert!(
                (pct - 50.0).abs() < 1.0,
                "expected VerticalScrollPercent ~50.0 after SetScrollPercent, got {pct}"
            );

            scroll_pat
                .Scroll(ScrollAmount_NoAmount, ScrollAmount_LargeIncrement)
                .expect("Scroll(NoAmount, LargeIncrement)");
            let deadline = Instant::now() + Duration::from_secs(3);
            let mut next_pct = pct;
            while Instant::now() < deadline {
                next_pct = scroll_pat
                    .CurrentVerticalScrollPercent()
                    .expect("VerticalScrollPercent after Scroll");
                if next_pct > pct + 1.0 {
                    break;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            assert!(
                next_pct > pct + 1.0,
                "expected VerticalScrollPercent to advance after LargeIncrement (before={pct}, after={next_pct})"
            );
        }
    }

    #[test]
    fn live_uia_controller_for_force_reannounce_focus_and_realize_reentrancy_guard() {
        let _uia_guard = super::lock_live_uia_test();
        // 1. RealizeBroker UI-thread re-entrancy guard must never block or deadlock.
        // SAFETY: `GetCurrentThreadId` has no preconditions.
        let this_tid = unsafe { windows_sys::Win32::System::Threading::GetCurrentThreadId() };
        let broker = RealizeBroker::new(this_tid);
        let t0 = Instant::now();
        assert!(
            !broker.wait_for_realize(accesskit::NodeId(42), 10, 0),
            "calling wait_for_realize on UI thread must return immediately without blocking"
        );
        assert!(
            t0.elapsed() < Duration::from_millis(50),
            "UI-thread re-entrancy guard must not wait for 1000 ms timeout"
        );

        // 2. Cross-HWND ControllerFor + force_reannounce_focus + overlay lifecycle event helpers.
        let overlay = LiveShellHarness::spawn(
            "Overlay Popup",
            |s, _shell, _hwnd| {
                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "a11y-role", "menu");
                s.set_attr(root, "a11y-name", "Options menu");
                s.set_root(Some(root));
            },
            None,
        );
        let overlay_hwnd_raw = overlay.hwnd_raw;

        let owner = LiveShellHarness::spawn(
            "Owner Window",
            move |s, shell, _hwnd| {
                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-w", "100%");
                s.set_attr(root, "layout-h", "100%");

                let btn = NodeId(10);
                s.create_node(btn, NodeKind::Box);
                s.set_attr(btn, "layout-w", "120");
                s.set_attr(btn, "layout-h", "32");
                s.set_attr(btn, "a11y-role", "button");
                s.set_attr(btn, "a11y-name", "Open menu");
                s.set_attr(btn, "focusable", "true");
                s.set_children(root, &[btn]);
                s.set_root(Some(root));
                let _ = s.set_focus(Some(btn));

                shell.set_controller_for(btn, vec![overlay_hwnd_raw as HWND]);
            },
            None,
        );

        // SAFETY: Live COM MTA IUIAutomation queries for ControllerFor.
        unsafe {
            let _com = crate::win32::com::Apartment::mta().expect("CoInitializeEx MTA");
            let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                .expect("CoCreateInstance(CUIAutomation)");
            let owner_root = uia
                .ElementFromHandle(WinRsHwnd(owner.hwnd_raw as *mut _))
                .expect("ElementFromHandle(owner)");
            let btn = wait_uia_control(&uia, &owner_root, "Open menu", UIA_ButtonControlTypeId.0);
            let controlled = btn.CurrentControllerFor().expect("CurrentControllerFor");
            assert_eq!(
                controlled.Length().expect("ControllerFor.Length"),
                1,
                "anchor button must expose the linked overlay HWND via ControllerFor"
            );
        }

        // Verify force_reannounce_focus & overlay lifecycle event helpers execute cleanly.
        owner.run_on_ui(|scene, shell| {
            let focus_events = shell.force_reannounce_focus(scene, "Owner Window");
            assert!(
                focus_events.is_some(),
                "force_reannounce_focus must produce QueuedEvents even when focus is unchanged"
            );
            if let Some(ev) = focus_events {
                ev.raise();
            }
            if let Some(root_p) = shell.root_provider() {
                raise_menu_mode_start(&root_p);
                raise_menu_opened(&root_p);
                raise_menu_closed(&root_p);
                raise_menu_mode_end(&root_p);
                raise_window_opened(&root_p);
                raise_window_closed(&root_p);
                raise_tooltip_opened(&root_p);
                raise_tooltip_closed(&root_p);
            }
            assert!(shell.provider_for_node(NodeId(10)).is_some());
        });
    }

    #[test]
    fn live_uia_controller_for_merges_same_hwnd_controls_and_overlay_hwnd() {
        let _uia_guard = super::lock_live_uia_test();
        let overlay = LiveShellHarness::spawn(
            "Overlay Popup",
            |s, _shell, _hwnd| {
                let root = NodeId(100);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-w", "160");
                s.set_attr(root, "layout-h", "80");
                s.set_attr(root, "a11y-role", "menu");
                s.set_attr(root, "a11y-name", "Popup menu");
                s.set_root(Some(root));
            },
            None,
        );
        let overlay_hwnd_raw = overlay.hwnd_raw;

        let owner = LiveShellHarness::spawn(
            "Owner Merge Window",
            move |s, shell, _hwnd| {
                let root = NodeId(1);
                s.create_node(root, NodeKind::Box);
                s.set_attr(root, "layout-w", "320");
                s.set_attr(root, "layout-h", "120");

                let panel = NodeId(11);
                s.create_node(panel, NodeKind::Box);
                s.set_attr(panel, "layout-w", "120");
                s.set_attr(panel, "layout-h", "32");
                s.set_attr(panel, "a11y-id", "local-panel");
                s.set_attr(panel, "a11y-role", "tab-panel");
                s.set_attr(panel, "a11y-name", "Local panel");

                let btn = NodeId(10);
                s.create_node(btn, NodeKind::Box);
                s.set_attr(btn, "layout-w", "120");
                s.set_attr(btn, "layout-h", "32");
                s.set_attr(btn, "a11y-role", "button");
                s.set_attr(btn, "a11y-name", "Merged controller");
                s.set_attr(btn, "a11y-controls", "local-panel");
                s.set_attr(btn, "focusable", "true");

                s.set_children(root, &[btn, panel]);
                s.set_root(Some(root));
                let _ = s.set_focus(Some(btn));

                shell.set_controller_for(btn, vec![overlay_hwnd_raw as HWND]);
            },
            None,
        );

        // SAFETY: Live COM MTA IUIAutomation queries for merged ControllerFor.
        unsafe {
            let _com = crate::win32::com::Apartment::mta().expect("CoInitializeEx MTA");
            let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                .expect("CoCreateInstance(CUIAutomation)");
            let owner_root = uia
                .ElementFromHandle(WinRsHwnd(owner.hwnd_raw as *mut _))
                .expect("ElementFromHandle(owner)");
            let btn = wait_uia_control(
                &uia,
                &owner_root,
                "Merged controller",
                UIA_ButtonControlTypeId.0,
            );
            let controlled = btn.CurrentControllerFor().expect("CurrentControllerFor");
            assert_eq!(
                controlled.Length().expect("ControllerFor.Length"),
                2,
                "ControllerFor must preserve same-HWND a11y-controls alongside cross-HWND overlay targets"
            );
        }
    }
}
