//! `accesskit_windows::Adapter` shell attached directly to a Win32 `HWND`.
//!
//! Keeps `ActivationHandler` `'static` (`Rc<RefCell<Option<TreeUpdate>>>`) per
//! Rust 2024 `use<H>` capture rules so `WM_GETOBJECT` responses can be raised
//! outside every `RefCell` borrow, and queues incoming UIA `ActionRequest`s
//! back onto the UI message queue via `PostMessageW` (zero COM re-entrancy).

use std::cell::RefCell;
use std::collections::VecDeque;
use std::rc::Rc;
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

/// Per-HWND AccessKit accessibility shell pairing `accesskit_windows::Adapter`
/// with `host_a11y::A11yTree` and a re-entrancy-free action queue.
pub(crate) struct A11yShell {
    hwnd: HWND,
    adapter: Adapter,
    tree: A11yTree,
    activated: bool,
    window_focused: bool,
    in_menu_loop: bool,
    in_size_move: bool,
    initial_slot: Rc<RefCell<Option<TreeUpdate>>>,
    pending_actions: Arc<Mutex<VecDeque<ActionRequest>>>,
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
        Self {
            hwnd,
            adapter,
            tree: A11yTree::new(),
            activated: false,
            window_focused: focused,
            in_menu_loop: false,
            in_size_move: false,
            initial_slot: Rc::new(RefCell::new(None)),
            pending_actions,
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
        let objid = (lparam & 0xFFFF_FFFF) as i32;
        if objid < 0 && objid != UIA_ROOT_OBJECT_ID && objid != OBJID_CLIENT {
            return None;
        }
        if !self.activated {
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
        if !self.activated && self.initial_slot.borrow().is_none() {
            self.activated = true;
        }
        Some(DeferredGetObject(Box::new(move || {
            let lres: AkLresult = response.into();
            lres.0
        })))
    }

    /// Push a minimal `host_a11y::A11yTree` diff if the adapter has been
    /// activated. Call `QueuedEvents::raise()` on the returned value outside
    /// every `RefCell` borrow.
    pub(crate) fn sync(&mut self, scene: &mut Scene, window_title: &str) -> Option<QueuedEvents> {
        if !self.activated {
            return None;
        }
        let update = self.tree.diff(scene, window_title)?;
        count_virtual_marks(&update);
        self.adapter.update_if_active(|| update)
    }

    /// Handle `WM_SETFOCUS` / `WM_KILLFOCUS`.
    pub(crate) fn set_focus(&mut self, focused: bool) -> Option<QueuedEvents> {
        self.window_focused = focused;
        let effective = focused && !self.in_menu_loop && !self.in_size_move;
        self.adapter.update_window_focus_state(effective)
    }

    /// Handle `WM_ENTERMENULOOP` / `WM_EXITMENULOOP`.
    pub(crate) fn set_menu_loop(&mut self, active: bool) -> Option<QueuedEvents> {
        self.in_menu_loop = active;
        if !active {
            // SAFETY: Query thread focus on the owning UI thread.
            self.window_focused = !self.hwnd.is_null() && unsafe { GetFocus() == self.hwnd };
        }
        let effective = self.window_focused && !self.in_menu_loop && !self.in_size_move;
        self.adapter.update_window_focus_state(effective)
    }

    /// Handle `WM_ENTERSIZEMOVE` / `WM_EXITSIZEMOVE`.
    pub(crate) fn set_size_move(&mut self, active: bool) -> Option<QueuedEvents> {
        self.in_size_move = active;
        if !active {
            // SAFETY: Query thread focus on the owning UI thread.
            self.window_focused = !self.hwnd.is_null() && unsafe { GetFocus() == self.hwnd };
        }
        let effective = self.window_focused && !self.in_menu_loop && !self.in_size_move;
        self.adapter.update_window_focus_state(effective)
    }

    /// Drain all queued UIA `ActionRequest`s and apply them to `scene`.
    ///
    /// Returns `(applied, focus_requested)` where `focus_requested` is `true`
    /// when a UIA `SetFocus` action successfully focused a node in `scene`
    /// (signaling the caller to call Win32 `SetFocus(hwnd)` outside every
    /// borrow so UIA observes `HasKeyboardFocus == true`).
    pub(crate) fn apply_pending_actions(&mut self, scene: &mut Scene) -> (bool, bool) {
        let drained: Vec<ActionRequest> = match self.pending_actions.lock() {
            Ok(mut guard) => guard.drain(..).collect(),
            Err(_) => return (false, false),
        };
        if drained.is_empty() {
            return (false, false);
        }
        let mut applied = false;
        let mut focus_requested = false;
        for req in drained {
            if let Some(action) = self.tree.translate_action(&req) {
                self.tree.apply_action(scene, &action);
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
        self.pending_actions
            .lock()
            .is_ok_and(|guard| !guard.is_empty())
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
