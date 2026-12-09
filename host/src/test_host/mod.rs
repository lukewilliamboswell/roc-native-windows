//! Mount a wire tree in a real, hidden native window and measure the work
//! each batch does. Budget tests here assert how much native work a change
//! may cause, while isolating thread-local tracing and ComCtl v6 state.

mod backdrop;
mod range_slider;
mod reconcile;

use crate::display_preferences::DisplayPreferences;
use crate::surfaces::SurfaceRegistry;
use crate::view::Surface;
use crate::wire::{Key, ROOT, Tree};
use crate::wire_builder::Commands;
use crate::work::{self, Work};
use windows_sys::Win32::Foundation::HWND;

/// The wire ids of the window declaration and its content root.
pub(crate) const WINDOW: u32 = 1;
pub(crate) const CONTENT: u32 = 2;

pub(crate) struct TestHost {
    pub(crate) tree: Tree,
    surfaces: SurfaceRegistry,
}

impl TestHost {
    /// Mount `build`'s content (children of `CONTENT`) in a window with this
    /// appearance, exactly as the first `App::apply` does.
    pub(crate) fn mount(appearance: &str, build: impl FnOnce(&mut Commands)) -> Self {
        crate::window::register_test_class();
        if ACTIVE_HOSTS.with(|n| {
            let prev = n.get();
            n.set(prev + 1);
            prev == 0
        }) {
            work::begin_tracing();
        }
        let window = crate::window::create_window("oracle").unwrap();
        let surfaces = SurfaceRegistry::new(
            window,
            "oracle".into(),
            true,
            DisplayPreferences {
                text_scale: 1.0,
                animations: false,
            },
        );
        let mut host = Self {
            tree: Tree::new(),
            surfaces,
        };
        host.apply(|c| {
            c.element(WINDOW, 0, 0, "ui-window")
                .element(CONTENT, WINDOW, 0, "ui-window-content");
            if !appearance.is_empty() {
                c.attr(WINDOW, "appearance", Some(appearance));
            }
            build(c);
        });
        host
    }

    /// Apply one batch and sync, as `App::apply` does, and return its work.
    pub(crate) fn apply(&mut self, edit: impl FnOnce(&mut Commands)) -> Work {
        let mut batch = Commands::new();
        edit(&mut batch);
        let visibility = TopLevelVisibilityGuard::watch(self.visible_window());
        work::take_trace();
        let ((), work) = work::measure(|| {
            batch.apply(&mut self.tree).unwrap();
            let changes = self.tree.take_changes();
            self.surfaces.sync_changed(&self.tree, &changes).unwrap();
        });
        if let Some(guard) = visibility {
            guard.verify();
        }
        self.finish(work)
    }

    /// Sync again with no change.
    pub(crate) fn resync(&mut self) -> Work {
        self.apply(|_| {})
    }

    pub(crate) fn set_display_preferences(&mut self, preferences: DisplayPreferences) {
        let key = self.window_key();
        let tree = &self.tree;
        let surface = self.surfaces.at_mut(key).unwrap();
        surface.display_preferences(tree, preferences).unwrap();
    }

    /// Show the window without activating it and let it paint. Tests that
    /// don't read screen pixels use this, so a test run never takes the
    /// foreground from whatever the user is doing. Focus and activation
    /// are per thread, so `SetFocus` and `GetFocus` still work on it.
    pub(crate) fn show(&self) {
        use windows_sys::Win32::UI::WindowsAndMessaging::{SW_SHOWNOACTIVATE, ShowWindow};
        // SAFETY: The test window is live on this thread.
        unsafe { ShowWindow(self.window(), SW_SHOWNOACTIVATE) };
        self.pump();
    }

    /// Dispatch every queued message, so pending paints happen, and wait
    /// for the compositor to present them.
    pub(crate) fn pump(&self) {
        use windows_sys::Win32::Graphics::Dwm::DwmFlush;
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            DispatchMessageW, MSG, PM_REMOVE, PeekMessageW, TranslateMessage,
        };
        for _ in 0..3 {
            let mut message = MSG::default();
            // SAFETY: Drain this thread's own queue.
            unsafe {
                while PeekMessageW(&mut message, std::ptr::null_mut(), 0, 0, PM_REMOVE) != 0 {
                    TranslateMessage(&message);
                    DispatchMessageW(&message);
                }
                DwmFlush();
            }
            std::thread::sleep(std::time::Duration::from_millis(30));
        }
    }

    /// Repaint the whole window and every child from scratch.
    pub(crate) fn repaint(&self) {
        use windows_sys::Win32::Graphics::Gdi::{
            RDW_ALLCHILDREN, RDW_ERASE, RDW_FRAME, RDW_INVALIDATE, RDW_UPDATENOW,
        };
        crate::native::redraw(
            self.window(),
            RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN | RDW_UPDATENOW,
        );
        self.pump();
    }

    fn finish(&mut self, work: Work) -> Work {
        let _ = work::take_trace();
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("work: {work}");
        }
        work
    }

    /// A single `ui-window` declares the app's first window, keyed `ROOT`.
    fn window_key(&self) -> Key {
        ROOT
    }

    pub(crate) fn surface(&self) -> &Surface {
        self.surfaces.at(self.window_key()).unwrap()
    }

    pub(crate) fn surface_mut(&mut self) -> &mut Surface {
        let key = self.window_key();
        self.surfaces.at_mut(key).unwrap()
    }

    pub(crate) fn window(&self) -> HWND {
        self.surfaces.handle(self.window_key()).unwrap()
    }

    fn visible_window(&self) -> Option<HWND> {
        let key = self.tree.key(WINDOW)?;
        let hwnd = self.surfaces.handle(key)?;
        // SAFETY: The surface window is live on this thread.
        (unsafe { windows_sys::Win32::UI::WindowsAndMessaging::IsWindowVisible(hwnd) } != 0)
            .then_some(hwnd)
    }
}

const TOP_LEVEL_VISIBILITY_SUBCLASS: usize = 0x5456;

thread_local! {
    static TOP_LEVEL_VIOLATIONS: std::cell::RefCell<Vec<(usize, Vec<String>)>> =
        const { std::cell::RefCell::new(Vec::new()) };
}

/// Watches a visible top-level window across a sync, arrange, or scroll and
/// fails the test if anything sends `WM_SETREDRAW`, hides the window, or
/// clears `WS_VISIBLE` (which drops its taskbar button and flashes the frame).
struct TopLevelVisibilityGuard {
    hwnd: HWND,
    active: bool,
}

impl TopLevelVisibilityGuard {
    fn watch(window: Option<HWND>) -> Option<Self> {
        use windows_sys::Win32::UI::Shell::SetWindowSubclass;
        let hwnd = window?;
        TOP_LEVEL_VIOLATIONS.with(|list| {
            let mut list = list.borrow_mut();
            list.retain(|(at, _)| *at != hwnd as usize);
            list.push((hwnd as usize, Vec::new()));
        });
        // SAFETY: The window is live on this thread; the static subclass is
        // removed on drop or WM_NCDESTROY.
        let installed = unsafe {
            SetWindowSubclass(
                hwnd,
                Some(watch_top_level_visibility),
                TOP_LEVEL_VISIBILITY_SUBCLASS,
                0,
            )
        } != 0;
        if !installed {
            TOP_LEVEL_VIOLATIONS
                .with(|list| list.borrow_mut().retain(|(at, _)| *at != hwnd as usize));
            return None;
        }
        Some(Self { hwnd, active: true })
    }

    fn detach(&mut self) -> Vec<String> {
        use windows_sys::Win32::UI::Shell::RemoveWindowSubclass;
        use windows_sys::Win32::UI::WindowsAndMessaging::IsWindow;
        if !self.active {
            return Vec::new();
        }
        self.active = false;
        // SAFETY: Removes the subclass installed by `watch` if the HWND is still live.
        unsafe {
            if IsWindow(self.hwnd) != 0 {
                RemoveWindowSubclass(
                    self.hwnd,
                    Some(watch_top_level_visibility),
                    TOP_LEVEL_VISIBILITY_SUBCLASS,
                );
            }
        }
        TOP_LEVEL_VIOLATIONS.with(|list| {
            let mut list = list.borrow_mut();
            list.iter()
                .position(|(at, _)| *at == self.hwnd as usize)
                .map(|index| list.swap_remove(index).1)
                .unwrap_or_default()
        })
    }

    #[track_caller]
    fn verify(mut self) {
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            GWL_STYLE, GetWindowLongPtrW, IsWindowVisible, WS_VISIBLE,
        };
        let mut violations = self.detach();
        // SAFETY: The window is live on this thread.
        unsafe {
            if IsWindowVisible(self.hwnd) == 0 {
                violations.push("IsWindowVisible became false".into());
            }
            if GetWindowLongPtrW(self.hwnd, GWL_STYLE) as u32 & WS_VISIBLE == 0 {
                violations.push("GWL_STYLE lost WS_VISIBLE".into());
            }
        }
        assert!(
            violations.is_empty(),
            "top-level window visibility/redraw disturbed during sync: {}",
            violations.join("; ")
        );
    }
}

impl Drop for TopLevelVisibilityGuard {
    fn drop(&mut self) {
        let _ = self.detach();
    }
}

unsafe extern "system" fn watch_top_level_visibility(
    hwnd: HWND,
    message: u32,
    wparam: usize,
    lparam: isize,
    id: usize,
    _: usize,
) -> isize {
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GWL_STYLE, STYLESTRUCT, SWP_HIDEWINDOW, WINDOWPOS, WM_NCDESTROY, WM_SETREDRAW,
        WM_SHOWWINDOW, WM_STYLECHANGED, WM_STYLECHANGING, WM_WINDOWPOSCHANGING, WS_VISIBLE,
    };
    let mut violation: Option<String> = None;
    match message {
        WM_SETREDRAW => {
            violation = Some(format!("WM_SETREDRAW(wparam={wparam})"));
        }
        WM_STYLECHANGING if wparam == GWL_STYLE as usize && lparam != 0 => {
            // SAFETY: Win32 passes a live STYLESTRUCT pointer for WM_STYLECHANGING.
            let styles = unsafe { &*(lparam as *const STYLESTRUCT) };
            if styles.styleOld & WS_VISIBLE != 0 && styles.styleNew & WS_VISIBLE == 0 {
                violation = Some("WM_STYLECHANGING cleared WS_VISIBLE".into());
            }
        }
        WM_STYLECHANGED if wparam == GWL_STYLE as usize && lparam != 0 => {
            // SAFETY: Win32 passes a live STYLESTRUCT pointer for WM_STYLECHANGED.
            let styles = unsafe { &*(lparam as *const STYLESTRUCT) };
            if styles.styleNew & WS_VISIBLE == 0 {
                violation = Some("WM_STYLECHANGED left WS_VISIBLE cleared".into());
            }
        }
        WM_SHOWWINDOW if wparam == 0 => {
            violation = Some("WM_SHOWWINDOW(FALSE)".into());
        }
        WM_WINDOWPOSCHANGING if lparam != 0 => {
            // SAFETY: Win32 passes a live WINDOWPOS pointer for WM_WINDOWPOSCHANGING.
            let pos = unsafe { &*(lparam as *const WINDOWPOS) };
            if pos.flags & SWP_HIDEWINDOW != 0 {
                violation = Some("WM_WINDOWPOSCHANGING set SWP_HIDEWINDOW".into());
            }
        }
        WM_NCDESTROY => {
            // SAFETY: Removing this subclass on destroy.
            unsafe { RemoveWindowSubclass(hwnd, Some(watch_top_level_visibility), id) };
        }
        _ => {}
    }
    if let Some(reason) = violation {
        TOP_LEVEL_VIOLATIONS.with(|list| {
            if let Some((_, reasons)) = list
                .borrow_mut()
                .iter_mut()
                .find(|(at, _)| *at == hwnd as usize)
            {
                reasons.push(reason);
            }
        });
    }
    // SAFETY: Forward every message unchanged.
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

/// A fresh directory under %TEMP% for a test's files, removed on drop,
/// so a failing test leaves nothing behind either.
pub(crate) struct Scratch(std::path::PathBuf);

impl Scratch {
    pub(crate) fn new(label: &str) -> Self {
        use std::sync::atomic::{AtomicUsize, Ordering};
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let path = std::env::temp_dir().join(format!(
            "roc-{label}-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&path).unwrap();
        Self(path)
    }

    pub(crate) fn path(&self) -> &std::path::Path {
        &self.0
    }

    /// Remove the directory now, failing if any file in it is still open.
    pub(crate) fn remove(mut self) {
        let path = std::mem::take(&mut self.0);
        std::fs::remove_dir_all(&path).unwrap_or_else(|error| panic!("{path:?}: {error}"));
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        if !self.0.as_os_str().is_empty() {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
}

thread_local! {
    static ACTIVE_HOSTS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

impl Drop for TestHost {
    fn drop(&mut self) {
        self.surfaces.shutdown();
        let last = ACTIVE_HOSTS.with(|n| {
            let next = n.get().saturating_sub(1);
            n.set(next);
            next == 0
        });
        if last {
            work::end_tracing();
            crate::native::clear_test_state();
        }
    }
}

/// Use the app manifest's Common Controls 6 on this thread, as the
/// shipped executable does. The test binary carries no manifest.
pub(crate) fn common_controls_v6() {
    use std::sync::OnceLock;
    #[repr(C)]
    struct ActivationContext {
        size: u32,
        flags: u32,
        source: *const u16,
        architecture: u16,
        language: u16,
        assembly_directory: *const u16,
        resource_name: *const u16,
        application_name: *const u16,
        module: *mut std::ffi::c_void,
    }
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn CreateActCtxW(context: *const ActivationContext) -> isize;
        fn ActivateActCtx(context: isize, cookie: *mut usize) -> i32;
    }
    static CONTEXT: OnceLock<isize> = OnceLock::new();
    thread_local! {
        static ACTIVE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    }
    if ACTIVE.with(|active| active.replace(true)) {
        return;
    }
    let context = *CONTEXT.get_or_init(|| {
        let manifest = crate::win32::wide(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/windows/windows.manifest"
        ));
        let request = ActivationContext {
            size: std::mem::size_of::<ActivationContext>() as u32,
            flags: 0,
            source: manifest.as_ptr(),
            architecture: 0,
            language: 0,
            assembly_directory: std::ptr::null(),
            resource_name: std::ptr::null(),
            application_name: std::ptr::null(),
            module: std::ptr::null_mut(),
        };
        // SAFETY: The request and its path outlive the call.
        let context = unsafe { CreateActCtxW(&request) };
        assert_ne!(context, -1, "{}", std::io::Error::last_os_error());
        context
    });
    let mut cookie = 0;
    // SAFETY: The context lives for the process; the thread never deactivates it.
    assert_ne!(unsafe { ActivateActCtx(context, &mut cookie) }, 0);
}
