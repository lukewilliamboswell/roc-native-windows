//! `accesskit_windows::Adapter` shell attached directly to a Win32 `HWND`.
//!
//! Keeps `ActivationHandler` `'static` (`Rc<RefCell<Option<TreeUpdate>>>`) per
//! Rust 2024 `use<H>` capture rules so `WM_GETOBJECT` responses can be raised
//! outside every `RefCell` borrow, and queues incoming UIA `ActionRequest`s
//! back onto the UI message queue via `PostMessageW` (zero COM re-entrancy).

use std::cell::RefCell;
use std::collections::{HashMap, VecDeque};
use std::rc::{Rc, Weak};
use std::sync::{Arc, Mutex};

use accesskit::{ActionHandler, ActionRequest, ActivationHandler, TreeUpdate};
use accesskit_windows::{
    Adapter, HWND as AkHwnd, LPARAM as AkLparam, LRESULT as AkLresult, QueuedEvents,
    WPARAM as AkWparam,
};
use host_a11y::A11yTree;
use host_scene::Scene;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus;
use windows_sys::Win32::UI::WindowsAndMessaging::{OBJID_CLIENT, PostMessageW};

use crate::win32::SCENE_A11Y_ACTION;

/// UIA `UiaRootObjectId` (`-25`).
const UIA_ROOT_OBJECT_ID: i32 = -25;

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

/// Thread-safe `ActionHandler` that queues incoming `ActionRequest`s and posts
/// `SCENE_A11Y_ACTION` to the owning HWND without ever re-entering Roc or
/// borrowing UI-thread state inside COM callbacks.
struct QueuedActionHandler {
    hwnd: usize,
    queue: Arc<Mutex<VecDeque<ActionRequest>>>,
}

impl ActionHandler for QueuedActionHandler {
    fn do_action(&mut self, request: ActionRequest) {
        if let Ok(mut guard) = self.queue.lock() {
            guard.push_back(request);
        }
        // SAFETY: `PostMessageW` is thread-safe and safely ignores a stale HWND.
        unsafe {
            PostMessageW(self.hwnd as HWND, SCENE_A11Y_ACTION, 0, 0);
        }
        crate::win32::wake_pump();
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
}

impl A11yShellInner {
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
        if self.state == ActivationState::Inactive {
            let initial = self.tree.build_initial_update(scene, window_title);
            count_virtual_marks(&initial);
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
/// with `host_a11y::A11yTree` and a re-entrancy-free action queue.
pub(crate) struct A11yShell {
    hwnd: HWND,
    inner: Rc<RefCell<A11yShellInner>>,
}

impl Drop for A11yShell {
    fn drop(&mut self) {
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
    /// Attach a new `accesskit_windows::Adapter` to `hwnd`.
    pub(crate) fn new(hwnd: HWND) -> Self {
        // SAFETY: Querying thread focus is valid on the window's UI thread.
        let focused = !hwnd.is_null() && unsafe { GetFocus() == hwnd };
        let pending_actions = Arc::new(Mutex::new(VecDeque::new()));
        let handler = QueuedActionHandler {
            hwnd: hwnd as usize,
            queue: Arc::clone(&pending_actions),
        };
        let adapter = Adapter::new(AkHwnd(hwnd), focused, handler);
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
        }));
        if !hwnd.is_null() {
            A11Y_SHELLS.with(|map| {
                map.borrow_mut()
                    .insert(hwnd as usize, Rc::downgrade(&inner));
            });
        }
        Self { hwnd, inner }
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
    /// activated. Call `QueuedEvents::raise()` on the returned value outside
    /// every `RefCell` borrow.
    pub(crate) fn sync(&mut self, scene: &mut Scene, window_title: &str) -> Option<QueuedEvents> {
        let Ok(mut inner) = self.inner.try_borrow_mut() else {
            return None;
        };
        match inner.state {
            ActivationState::Inactive => None,
            ActivationState::Placeholder => {
                let initial = inner.tree.build_initial_update(scene, window_title);
                count_virtual_marks(&initial);
                inner.state = ActivationState::Active;
                inner.adapter.update_if_active(|| initial)
            }
            ActivationState::Active => {
                let update = inner.tree.diff(scene, window_title)?;
                count_virtual_marks(&update);
                inner.adapter.update_if_active(|| update)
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

#[cfg(test)]
mod tests {
    use std::ptr::{null, null_mut};
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::{Duration, Instant};

    use host_scene::{NodeId, NodeKind};
    use windows::Win32::Foundation::HWND as WinRsHwnd;
    use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
    use windows::Win32::System::Variant::VARIANT;
    use windows::Win32::UI::Accessibility::{
        CUIAutomation, IUIAutomation, IUIAutomationElement, IUIAutomationInvokePattern,
        IUIAutomationRangeValuePattern, TreeScope_Descendants, UIA_ButtonControlTypeId,
        UIA_ControlTypePropertyId, UIA_InvokePatternId, UIA_ListControlTypeId, UIA_NamePropertyId,
        UIA_ProgressBarControlTypeId, UIA_RangeValuePatternId, UIA_TreeControlTypeId,
        UIA_TreeItemControlTypeId,
    };
    use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
    use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, MSG,
        PM_NOREMOVE, PeekMessageW, PostMessageW, PostQuitMessage, RegisterClassExW,
        SW_SHOWNOACTIVATE, ShowWindow, TranslateMessage, WM_CLOSE, WM_DESTROY, WM_GETOBJECT,
        WM_PAINT, WNDCLASSEXW, WS_CLIPCHILDREN, WS_EX_CONTROLPARENT, WS_OVERLAPPEDWINDOW,
    };
    use windows_sys::core::w;

    use super::{handle_wm_getobject_for_hwnd, is_placeholder};
    use crate::scene::{SceneHandle, SceneWireEvent, lookup_host};
    use crate::win32::SCENE_A11Y_ACTION;

    const SINGLE_SURFACE_UIA_CLASS: *const u16 = w!("RocSingleSurfaceUiaTest");

    thread_local! {
        static TEST_WIRE_LOG: std::cell::RefCell<Option<Arc<Mutex<Vec<SceneWireEvent>>>>> =
            const { std::cell::RefCell::new(None) };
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
}
