//! Mount a wire tree in a real, hidden native window and measure the work
//! each batch does. Budget tests here assert how much native work a change
//! may cause, while isolating thread-local tracing and ComCtl v6 state.

mod backdrop;
mod bulk;
mod collections;
mod columns;
mod range_slider;
mod reconcile;

use crate::display_preferences::DisplayPreferences;
use crate::surfaces::SurfaceRegistry;
use crate::view::Surface;
use crate::wire::{Key, ROOT, Tree};
use crate::wire_builder::Commands;
use crate::work::{self, Op, Work};
use std::collections::{BTreeMap, BTreeSet};
use windows_sys::Win32::Foundation::HWND;

/// The wire ids of the window declaration and its content root.
pub(crate) const WINDOW: u32 = 1;
pub(crate) const CONTENT: u32 = 2;

pub(crate) struct TestHost {
    pub(crate) tree: Tree,
    surfaces: SurfaceRegistry,
    trace: Vec<(Op, usize)>,
    /// Sync every batch with the full reference walk instead of only what
    /// changed, as the differential tests' reference does.
    full: bool,
}

impl TestHost {
    /// Mount `build`'s content (children of `CONTENT`) in a window with this
    /// appearance, exactly as the first `App::apply` does.
    pub(crate) fn mount(appearance: &str, build: impl FnOnce(&mut Commands)) -> Self {
        Self::mount_with(appearance, false, build)
    }

    /// Mount like `mount`, but sync every later batch with the full
    /// reference walk.
    pub(crate) fn reference(appearance: &str, build: impl FnOnce(&mut Commands)) -> Self {
        Self::mount_with(appearance, true, build)
    }

    fn mount_with(appearance: &str, full: bool, build: impl FnOnce(&mut Commands)) -> Self {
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
            trace: Vec::new(),
            full,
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
            if self.full {
                self.surfaces.sync(&self.tree).unwrap();
            } else {
                self.surfaces.sync_changed(&self.tree, &changes).unwrap();
            }
        });
        if let Some(guard) = visibility {
            guard.verify();
        }
        self.finish(work)
    }

    /// Apply a batch of raw commands, failing instead of panicking when
    /// the tree refuses one.
    pub(crate) fn try_apply(&mut self, batch: &Commands) -> crate::Result<Work> {
        self.try_apply_rasters(batch, &[])
    }

    /// Apply a batch and hand its raster inputs, by wire id, to the
    /// window before the sync, as `App::flush` does with the batch's
    /// attachments and finished images. Ids no longer in the tree are
    /// skipped.
    pub(crate) fn try_apply_rasters(
        &mut self,
        batch: &Commands,
        rasters: &[(u32, Option<std::sync::Arc<crate::raster::Pixels>>)],
    ) -> crate::Result<Work> {
        let visibility = TopLevelVisibilityGuard::watch(self.visible_window());
        work::take_trace();
        let start = Work::now();
        let applied = batch.apply(&mut self.tree);
        let changes = self.tree.take_changes();
        applied?;
        for (id, pixels) in rasters {
            if let Some(key) = self.tree.key(*id) {
                self.surface_mut().set_raster(key, pixels.clone());
            }
        }
        if self.full {
            self.surfaces.sync(&self.tree)?;
        } else {
            self.surfaces.sync_changed(&self.tree, &changes)?;
        }
        if let Some(guard) = visibility {
            guard.verify();
        }
        Ok(self.finish(Work::since(start)))
    }

    /// Sync again with no change.
    pub(crate) fn resync(&mut self) -> Work {
        self.apply(|_| {})
    }

    /// Scroll the window one line down, as WM_VSCROLL does.
    pub(crate) fn scroll_line(&mut self) -> Work {
        use windows_sys::Win32::UI::WindowsAndMessaging::SB_LINEDOWN;
        let visibility = TopLevelVisibilityGuard::watch(self.visible_window());
        work::take_trace();
        let key = self.window_key();
        let tree = &self.tree;
        let surface = self.surfaces.at_mut(key).unwrap();
        let ((), work) = work::measure(|| surface.scroll(tree, SB_LINEDOWN as u16, None).unwrap());
        if let Some(guard) = visibility {
            guard.verify();
        }
        self.finish(work)
    }

    /// Scroll the window to `position`, as dragging the thumb there does.
    pub(crate) fn scroll_to(&mut self, position: i32) -> Work {
        let visibility = TopLevelVisibilityGuard::watch(self.visible_window());
        work::take_trace();
        let key = self.window_key();
        let surface = self.surfaces.at_mut(key).unwrap();
        let (_, work) = work::measure(|| surface.scroll_for_tests(position).unwrap());
        if let Some(guard) = visibility {
            guard.verify();
        }
        self.finish(work)
    }

    /// Arrange the window again with no change, as a resize to the same
    /// size does.
    pub(crate) fn arrange(&mut self) -> Work {
        let visibility = TopLevelVisibilityGuard::watch(self.visible_window());
        work::take_trace();
        let key = self.window_key();
        let tree = &self.tree;
        let surface = self.surfaces.at_mut(key).unwrap();
        let ((), work) = work::measure(|| surface.arrange(tree).unwrap());
        if let Some(guard) = visibility {
            guard.verify();
        }
        self.finish(work)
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

    /// Show the window in front and let it paint, for the ignored tests
    /// that read the screen's pixels with `screen`. A test process isn't
    /// the foreground process the user started, so Windows refuses its
    /// `SetForegroundWindow`; sharing the foreground thread's input state
    /// for the call lets these opt-in tests take the foreground they need.
    pub(crate) fn show_in_front(&self) {
        use windows_sys::Win32::System::Threading::{AttachThreadInput, GetCurrentThreadId};
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            BringWindowToTop, GetForegroundWindow, GetWindowThreadProcessId, SW_SHOWNORMAL,
            SetForegroundWindow, ShowWindow,
        };
        let window = self.window();
        // SAFETY: The test window is live on this thread; the input states
        // are detached again before returning.
        unsafe {
            ShowWindow(window, SW_SHOWNORMAL);
            let current = GetCurrentThreadId();
            let foreground = GetWindowThreadProcessId(GetForegroundWindow(), std::ptr::null_mut());
            let attached = foreground != 0
                && foreground != current
                && AttachThreadInput(current, foreground, 1) != 0;
            BringWindowToTop(window);
            let raised = SetForegroundWindow(window);
            if attached {
                AttachThreadInput(current, foreground, 0);
            }
            if raised == 0 {
                unavailable("Windows refused to bring the test window to the foreground".into());
            }
        }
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

    /// Repaint the whole window and every child from scratch, frames,
    /// such as a list's scroll bars, included.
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

    /// The client area's pixels as the screen shows them. The window must
    /// be in front (`show_in_front`) and unobscured on an interactive
    /// desktop; otherwise this panics rather than compare pixels that
    /// aren't the window's, such as a locked desktop's zeros.
    pub(crate) fn screen(&self) -> (i32, i32, Vec<u32>) {
        use windows_sys::Win32::Foundation::{POINT, RECT};
        use windows_sys::Win32::Graphics::Gdi::{
            BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BitBlt, ClientToScreen, CreateCompatibleDC,
            CreateDIBSection, DIB_RGB_COLORS, DeleteDC, GdiFlush, GetDC, ReleaseDC, SRCCOPY,
            SelectObject,
        };
        use windows_sys::Win32::UI::WindowsAndMessaging::GetClientRect;
        let mut client = RECT::default();
        let mut origin = POINT::default();
        // SAFETY: The window is live; every DC and bitmap is released below.
        // The scrollbar is outside the client area, so this is the content
        // and the status bar only.
        unsafe {
            GetClientRect(self.window(), &mut client);
            ClientToScreen(self.window(), &mut origin);
            let (width, height) = (client.right.max(1), client.bottom.max(1));
            self.require_on_screen(origin, width, height);
            let screen = GetDC(std::ptr::null_mut());
            if screen.is_null() {
                unavailable(format!(
                    "GetDC(NULL) failed: {}",
                    std::io::Error::last_os_error()
                ));
            }
            let memory = CreateCompatibleDC(screen);
            let info = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: width,
                    biHeight: -height,
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB,
                    ..BITMAPINFOHEADER::default()
                },
                ..BITMAPINFO::default()
            };
            let mut bits = std::ptr::null_mut();
            let bitmap = CreateDIBSection(
                memory,
                &info,
                DIB_RGB_COLORS,
                &mut bits,
                std::ptr::null_mut(),
                0,
            );
            assert!(!bitmap.is_null(), "{}", std::io::Error::last_os_error());
            let previous = SelectObject(memory, bitmap);
            let copied = BitBlt(
                memory, 0, 0, width, height, screen, origin.x, origin.y, SRCCOPY,
            );
            let copy_error = std::io::Error::last_os_error();
            GdiFlush();
            let pixels =
                std::slice::from_raw_parts(bits.cast::<u32>(), (width * height) as usize).to_vec();
            SelectObject(memory, previous);
            crate::native::delete_object(bitmap);
            DeleteDC(memory);
            ReleaseDC(std::ptr::null_mut(), screen);
            if copied == 0 {
                unavailable(format!("BitBlt from the screen failed: {copy_error}"));
            }
            // Every test window shows controls on a background, so a capture
            // of one colour is a blank or disconnected desktop.
            if pixels.iter().all(|&pixel| pixel == pixels[0]) {
                unavailable(format!(
                    "the {width}x{height} capture is uniformly {:#010x}",
                    pixels[0]
                ));
            }
            let mut pixels = pixels;
            self.mask_rounded_corners(origin, width, &mut pixels);
            (width, height, pixels)
        }
    }

    /// Blank, to 0, the client pixels DWM draws at the window's rounded
    /// corners (`rounded_corner_pixels`). A window DWM does not round,
    /// before Windows 11 or asking for square corners, keeps every pixel.
    fn mask_rounded_corners(
        &self,
        origin: windows_sys::Win32::Foundation::POINT,
        width: i32,
        pixels: &mut [u32],
    ) {
        use windows_sys::Win32::Foundation::RECT;
        use windows_sys::Win32::Graphics::Dwm::{
            DWMWA_EXTENDED_FRAME_BOUNDS, DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_DONOTROUND,
            DWMWCP_ROUNDSMALL, DwmGetWindowAttribute,
        };
        use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
        let window = self.window();
        let mut preference = 0i32;
        let mut frame = RECT::default();
        // SAFETY: DWM writes at most the sizes given into live locals.
        let (rounded, framed, dpi) = unsafe {
            (
                DwmGetWindowAttribute(
                    window,
                    DWMWA_WINDOW_CORNER_PREFERENCE as u32,
                    (&raw mut preference).cast(),
                    std::mem::size_of::<i32>() as u32,
                ) >= 0,
                DwmGetWindowAttribute(
                    window,
                    DWMWA_EXTENDED_FRAME_BOUNDS as u32,
                    (&raw mut frame).cast(),
                    std::mem::size_of::<RECT>() as u32,
                ) >= 0,
                GetDpiForWindow(window).max(96),
            )
        };
        if !rounded || !framed || preference == DWMWCP_DONOTROUND {
            return;
        }
        let dip = if preference == DWMWCP_ROUNDSMALL {
            4
        } else {
            8
        };
        let radius = crate::layout::scale(dpi, dip);
        let height = pixels.len() as i32 / width;
        let frame = (frame.left, frame.top, frame.right, frame.bottom);
        for (x, y) in rounded_corner_pixels(frame, radius) {
            let (x, y) = (x - origin.x, y - origin.y);
            if (0..width).contains(&x) && (0..height).contains(&y) {
                pixels[(y * width + x) as usize] = 0;
            }
        }
    }
    /// Panic unless the window is the foreground window and its client
    /// area's corners and centre show it or one of its children, so a
    /// capture reads the window's own pixels.
    fn require_on_screen(&self, origin: windows_sys::Win32::Foundation::POINT, w: i32, h: i32) {
        use windows_sys::Win32::Foundation::POINT;
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            GetClassNameW, GetForegroundWindow, IsChild, WindowFromPoint,
        };
        let window = self.window();
        // SAFETY: These only query window state.
        let foreground = unsafe { GetForegroundWindow() };
        if foreground != window {
            unavailable(format!(
                "the foreground window is {foreground:?} ({}), not the test window {window:?}",
                class_name(foreground)
            ));
        }
        for (x, y) in [
            (0, 0),
            (w - 1, 0),
            (0, h - 1),
            (w - 1, h - 1),
            (w / 2, h / 2),
        ] {
            let point = POINT {
                x: origin.x + x,
                y: origin.y + y,
            };
            // SAFETY: These only query window state.
            let hit = unsafe { WindowFromPoint(point) };
            if hit != window && unsafe { IsChild(window, hit) } == 0 {
                unavailable(format!(
                    "client point ({x}, {y}) shows window {hit:?} ({}), not the test window {window:?}",
                    class_name(hit)
                ));
            }
        }

        fn class_name(hwnd: HWND) -> String {
            let mut class = [0u16; 128];
            // SAFETY: The buffer's length is passed; a stale handle yields 0.
            let len = unsafe { GetClassNameW(hwnd, class.as_mut_ptr(), class.len() as i32) };
            String::from_utf16_lossy(&class[..len.max(0) as usize])
        }
    }

    /// The wire ids of the mounted controls among `ids`, in the window's
    /// sibling z-order (which is also the tab order), topmost first.
    pub(crate) fn z_order(&self, ids: &[u32]) -> Vec<u32> {
        use windows_sys::Win32::UI::WindowsAndMessaging::{GW_CHILD, GW_HWNDNEXT, GetWindow};
        let by_handle: std::collections::BTreeMap<usize, u32> = ids
            .iter()
            .filter_map(|&id| {
                let key = self.tree.key(id)?;
                Some((self.surface().spec_handle(key)? as usize, id))
            })
            .collect();
        let mut order = Vec::new();
        // SAFETY: Walk this thread's live child windows.
        let mut child = unsafe { GetWindow(self.window(), GW_CHILD) };
        while !child.is_null() {
            if let Some(&id) = by_handle.get(&(child as usize)) {
                order.push(id);
            }
            child = unsafe { GetWindow(child, GW_HWNDNEXT) };
        }
        order
    }

    /// A control's rectangle in its parent's client coordinates.
    pub(crate) fn rect(&self, id: u32) -> (i32, i32, i32, i32) {
        use windows_sys::Win32::Foundation::RECT;
        use windows_sys::Win32::Graphics::Gdi::MapWindowPoints;
        use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowRect;
        let mut rect = RECT::default();
        // SAFETY: The control is live on this thread; a RECT is two POINTs.
        unsafe {
            GetWindowRect(self.handle(id), &mut rect);
            MapWindowPoints(
                std::ptr::null_mut(),
                self.window(),
                (&mut rect as *mut RECT).cast(),
                2,
            );
        }
        (
            rect.left,
            rect.top,
            rect.right - rect.left,
            rect.bottom - rect.top,
        )
    }

    fn finish(&mut self, work: Work) -> Work {
        self.trace = work::take_trace();
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!("work: {work}");
        }
        work
    }

    /// A single `ui-window` declares the app's first window, keyed `ROOT`.
    fn window_key(&self) -> Key {
        ROOT
    }

    /// Every element and text node in the tree.
    pub(crate) fn nodes(&self) -> u64 {
        self.tree.nodes().count() as u64
    }

    pub(crate) fn surface(&self) -> &Surface {
        self.surfaces.at(self.window_key()).unwrap()
    }

    pub(crate) fn surface_mut(&mut self) -> &mut Surface {
        let key = self.window_key();
        self.surfaces.at_mut(key).unwrap()
    }

    /// Run `f` and return the work it did, as `apply` does for a batch.
    pub(crate) fn measure(&mut self, f: impl FnOnce(&mut Self)) -> Work {
        work::take_trace();
        let ((), work) = work::measure(|| f(self));
        self.finish(work)
    }

    /// The native control mounted for a wire id.
    pub(crate) fn handle(&self, id: u32) -> HWND {
        let key = self.tree.key(id).unwrap();
        self.surface().spec_handle(key).unwrap()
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

    /// The windows the last batch touched with `op`.
    pub(crate) fn touched(&self, op: Op) -> BTreeSet<usize> {
        self.trace
            .iter()
            .filter(|(traced, _)| *traced == op)
            .map(|&(_, hwnd)| hwnd)
            .collect()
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

/// Fail a pixel test whose capture can't be the window's own pixels.
fn unavailable(reason: String) -> ! {
    panic!("desktop unavailable or window obscured: {reason}")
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
            crate::theme::reset_class_cache();
            crate::accessibility::disconnect_retired();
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

/// The screen pixels at the corners of a window with visible bounds
/// `frame` (left, top, right, bottom) that DWM rounds with `radius`.
///
/// Windows 11 clips a window to corners of 8 px at 96 DPI (4 px for small
/// ones, scaled with the DPI), strokes its 1 px border along the arc and
/// blends the arc with whatever is behind the window. The client area
/// meets the window's bottom corners, so those pixels are partly the
/// desktop's: a terminal printing the tests' output behind the window
/// changed 4 to 18 of them between the two captures a pixel test
/// compares, in the 7x7 bottom-left of a client (0..6, 474..480 of a
/// 607x481 one) or bottom-right. Of each corner's quarter square these
/// are the pixels whose centre lies outside the arc's inner edge, one
/// border width plus one blended pixel inside it: none of them is the
/// window's own paint, and every other pixel is.
fn rounded_corner_pixels(frame: (i32, i32, i32, i32), radius: i32) -> Vec<(i32, i32)> {
    let (left, top, right, bottom) = frame;
    let inner = f64::from(radius) - 2.0;
    let mut pixels = Vec::new();
    for (at_left, at_top) in [(true, true), (false, true), (true, false), (false, false)] {
        let x0 = if at_left { left } else { right - radius };
        let y0 = if at_top { top } else { bottom - radius };
        let cx = f64::from(if at_left {
            left + radius
        } else {
            right - radius
        });
        let cy = f64::from(if at_top {
            top + radius
        } else {
            bottom - radius
        });
        for y in y0..y0 + radius {
            for x in x0..x0 + radius {
                let (dx, dy) = (f64::from(x) + 0.5 - cx, f64::from(y) + 0.5 - cy);
                if dx.hypot(dy) > inner {
                    pixels.push((x, y));
                }
            }
        }
    }
    pixels
}

#[cfg(test)]
mod rounded_corners {
    use super::rounded_corner_pixels;

    // The window the corner flakes were seen in: visible bounds (111, 104)
    // to (737, 617) at 96 DPI, its client at (112, 135), 624x481. A capture
    // showed DWM's arc and the desktop behind it in the client's bottom
    // seven rows and seven columns at the left, through (6, 480) and
    // (0, 474), with the client's own background from (7, 480) and
    // (0, 473) on.
    #[test]
    fn the_mask_covers_the_arc_and_nothing_inside_it() {
        let pixels = rounded_corner_pixels((111, 104, 737, 617), 8);
        let client = |x: i32, y: i32| pixels.contains(&(112 + x, 135 + y));
        for i in 0..7 {
            assert!(client(i, 480), "bottom row, x {i}");
            assert!(client(0, 480 - i), "left column, y {}", 480 - i);
        }
        assert!(!client(7, 480) && !client(0, 473));
        assert!(!client(3, 476), "inside the arc is the window's");
        // Only the four corners' quarter squares, 36 of each one's 64.
        assert!(
            pixels
                .iter()
                .all(|&(x, y)| !(119..729).contains(&x) && !(112..609).contains(&y))
        );
        assert_eq!(pixels.len(), 4 * 36);
    }
}
