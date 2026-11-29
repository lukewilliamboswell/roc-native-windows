//! Mount a wire tree in a real, hidden native window and measure the work
//! each batch does. Budget tests here assert how much native work a change
//! may cause. An `#[ignore]`d test is an open audit finding: its reason
//! names the finding and its comment records the work measured today.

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
        common_controls_v6();
        crate::window::register_test_class();
        work::begin_tracing();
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
        Ok(self.finish(Work::since(start)))
    }

    /// Sync again with no change.
    pub(crate) fn resync(&mut self) -> Work {
        self.apply(|_| {})
    }

    /// Scroll the window one line down, as WM_VSCROLL does.
    pub(crate) fn scroll_line(&mut self) -> Work {
        use windows_sys::Win32::UI::WindowsAndMessaging::SB_LINEDOWN;
        work::take_trace();
        let key = self.window_key();
        let tree = &self.tree;
        let surface = self.surfaces.at_mut(key).unwrap();
        let ((), work) = work::measure(|| surface.scroll(tree, SB_LINEDOWN as u16, None).unwrap());
        self.finish(work)
    }

    /// Scroll the window to `position`, as dragging the thumb there does.
    pub(crate) fn scroll_to(&mut self, position: i32) -> Work {
        work::take_trace();
        let key = self.window_key();
        let surface = self.surfaces.at_mut(key).unwrap();
        let (_, work) = work::measure(|| surface.scroll_for_tests(position).unwrap());
        self.finish(work)
    }

    /// Arrange the window again with no change, as a resize to the same
    /// size does.
    pub(crate) fn arrange(&mut self) -> Work {
        work::take_trace();
        let key = self.window_key();
        let tree = &self.tree;
        let surface = self.surfaces.at_mut(key).unwrap();
        let ((), work) = work::measure(|| surface.arrange(tree).unwrap());
        self.finish(work)
    }

    /// Show the window in front and let it paint.
    pub(crate) fn show(&self) {
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            SW_SHOWNORMAL, SetForegroundWindow, ShowWindow,
        };
        // SAFETY: The test window is live on this thread.
        unsafe {
            ShowWindow(self.window(), SW_SHOWNORMAL);
            SetForegroundWindow(self.window());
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

    /// Repaint the whole window and every child from scratch.
    pub(crate) fn repaint(&self) {
        use windows_sys::Win32::Graphics::Gdi::{
            RDW_ALLCHILDREN, RDW_ERASE, RDW_INVALIDATE, RDW_UPDATENOW,
        };
        crate::native::redraw(
            self.window(),
            RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW,
        );
        self.pump();
    }

    /// The client area's pixels as the screen shows them.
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
            let screen = GetDC(std::ptr::null_mut());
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
            let previous = SelectObject(memory, bitmap);
            BitBlt(
                memory, 0, 0, width, height, screen, origin.x, origin.y, SRCCOPY,
            );
            GdiFlush();
            let pixels =
                std::slice::from_raw_parts(bits.cast::<u32>(), (width * height) as usize).to_vec();
            SelectObject(memory, previous);
            crate::native::delete_object(bitmap);
            DeleteDC(memory);
            ReleaseDC(std::ptr::null_mut(), screen);
            (width, height, pixels)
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
        if std::env::var_os("ROC_HOST_WORK_REPORT").is_some() {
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

    /// The windows the last batch touched with `op`.
    pub(crate) fn touched(&self, op: Op) -> BTreeSet<usize> {
        self.trace
            .iter()
            .filter(|(traced, _)| *traced == op)
            .map(|&(_, hwnd)| hwnd)
            .collect()
    }
}

/// Use the app manifest's Common Controls 6 on this thread, as the
/// shipped executable does. The test binary carries no manifest.
fn common_controls_v6() {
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

#[cfg(test)]
mod tests {
    use super::*;

    const LIGHT: &str = "light;0,120,215;system;system";
    const LIGHT_HUE: &str = "light;0,200,56;system;system";

    /// A column of `n` texts, buttons and checkboxes, in that rotation,
    /// with wire ids from 10.
    fn column(c: &mut Commands, n: u32) {
        c.element(3, CONTENT, 0, "ui-vstack");
        for i in 0..n {
            let id = 10 + 2 * i;
            match i % 3 {
                0 => c.element(id, 3, 0, "ui-text").text(id + 1, id, 0, "Row"),
                1 => c.element(id, 3, 0, "ui-button").text(id + 1, id, 0, "Act"),
                _ => c
                    .element(id, 3, 0, "ui-checkbox")
                    .attr(id, "title", Some("Pick")),
            };
        }
    }

    /// Rows nested `depth` deep, each holding one text and one button.
    fn nested_rows(c: &mut Commands, depth: u32) {
        let mut parent = CONTENT;
        for level in 0..depth {
            let row = 100 + 4 * level;
            c.element(row, parent, 0, "ui-hstack")
                .element(row + 1, row, 0, "ui-text")
                .text(row + 2, row + 1, 0, "Cell")
                .element(row + 3, row, 0, "ui-button");
            parent = row;
        }
    }

    // (a) An unchanged re-sync writes nothing to any native window.
    #[test]
    fn unchanged_resync_writes_nothing() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        let work = host.resync();
        work.at_most(&[
            (Op::SetWindowPos, 0),
            (Op::Invalidate, 0),
            (Op::InvalidateErase, 0),
            (Op::Redraw, 0),
            (Op::SetText, 0),
            (Op::DwmSet, 0),
            (Op::SetProp, 0),
            (Op::SetTheme, 0),
            (Op::SetScrollInfo, 0),
            (Op::RepaintMessage, 0),
            (Op::SetFont, 0),
            (Op::CreateBrush, 0),
            (Op::CreateFont, 0),
            (Op::DeleteObject, 0),
        ]);
    }

    // reconcile-4 / paint-5 (fixed): an unchanged re-sync walked the whole
    // tree three times. Measured before with 30 controls (54 nodes):
    // sync-visit=52 style-visit=52 layout-visit=32 arrange=1. Now an
    // unchanged batch skips the window and visits nothing.
    #[test]
    fn unchanged_resync_visits_nothing() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        host.resync().at_most(&[
            (Op::SyncVisit, 0),
            (Op::StyleVisit, 0),
            (Op::LayoutVisit, 0),
            (Op::Arrange, 0),
        ]);
    }

    // reconcile-2 (fixed): arrange keeps text measurements per node text
    // across arranges, keyed by text, font and width. Before the cache, 30
    // controls measured measure-text=60 on every arrange; now 0.
    #[test]
    fn unchanged_resync_measures_nothing() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        host.resync().at_most(&[(Op::MeasureText, 0)]);
        // A caption change re-measures that text only. "Row" becomes the
        // longer "Rows", which wraps to the same height.
        let work = host.apply(|c| {
            c.set_text(11, "Rows");
        });
        work.at_most(&[(Op::MeasureText, 1), (Op::SetWindowPos, 0)]);
    }

    // (b) One attribute on one leaf touches only that control.
    #[test]
    fn one_checkbox_change_touches_one_control() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        // Row 2 is the first checkbox, at wire id 14.
        let work = host.apply(|c| {
            c.attr(14, "checked", Some("true"));
        });
        work.at_most(&[
            (Op::RepaintMessage, 1),
            (Op::SetWindowPos, 0),
            (Op::Invalidate, 0),
            (Op::InvalidateErase, 0),
            (Op::Redraw, 0),
            (Op::SetText, 0),
            (Op::DwmSet, 0),
            (Op::SetProp, 0),
            (Op::CreateBrush, 0),
        ]);
        let checkbox = host.handle(14) as usize;
        assert_eq!(host.touched(Op::RepaintMessage), BTreeSet::from([checkbox]));
    }

    #[test]
    fn one_text_change_touches_one_control() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        // The same width, so nothing moves.
        let work = host.apply(|c| {
            c.set_text(11, "Raw");
        });
        work.at_most(&[
            (Op::SetText, 1),
            (Op::SetWindowPos, 0),
            (Op::Invalidate, 0),
            (Op::InvalidateErase, 0),
            (Op::Redraw, 0),
            (Op::DwmSet, 0),
            (Op::SetProp, 0),
            (Op::CreateBrush, 0),
        ]);
        assert_eq!(
            host.touched(Op::SetText),
            BTreeSet::from([host.handle(10) as usize])
        );
    }

    // (c) A hue change repaints only the controls drawn in the accent.
    #[test]
    fn hue_change_invalidates_only_accent_controls() {
        let mut host = TestHost::mount(LIGHT, |c| {
            column(c, 30);
            c.element(200, 3, 0, "ui-slider")
                .attr(200, "label", Some("Hue"))
                .element(202, 3, 0, "ui-button")
                .attr(202, "emphasis", Some("accent"))
                .text(203, 202, 0, "Save");
        });
        host.resync();
        let work = host.apply(|c| {
            c.attr(WINDOW, "appearance", Some(LIGHT_HUE));
        });
        work.at_most(&[
            (Op::RedrawAllChildren, 0),
            (Op::RedrawErase, 0),
            (Op::RedrawFrame, 0),
            (Op::FrameChanged, 0),
            (Op::InvalidateErase, 0),
            (Op::SetWindowPos, 0),
            (Op::SetText, 0),
            (Op::SetTheme, 0),
            (Op::DwmSet, 0),
            (Op::CreateFont, 0),
        ]);
        let accent = BTreeSet::from([host.handle(200) as usize, host.handle(202) as usize]);
        let invalidated = host.touched(Op::Invalidate);
        assert!(
            !invalidated.is_empty() && invalidated.is_subset(&accent),
            "invalidated {invalidated:?}, accent controls {accent:?}\n{work}"
        );
        assert!(!invalidated.contains(&(host.window() as usize)));
    }

    // A scheme switch is the one change that repaints the whole frame.
    #[test]
    fn scheme_switch_repaints_the_frame_once() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        let work = host.apply(|c| {
            c.attr(WINDOW, "appearance", Some("dark;0,120,215;system;system"));
        });
        work.at_most(&[
            (Op::RedrawAllChildren, 1),
            (Op::FrameChanged, 1),
            (Op::SetWindowPos, 1),
            (Op::DwmSet, 2),
            (Op::SetText, 0),
            (Op::CreateFont, 0),
        ]);
    }

    // paint-9 / paint-1 (fixed): after the scheme switch redrew every
    // child, each recoloured control was invalidated again. Measured before
    // with 30 controls: redraw-all=1 invalidate=20 invalidate-erase=30
    // set-theme=21 set-prop=82. Now the one frame redraw covers them:
    // redraw-all=1 invalidate=0 invalidate-erase=0.
    #[test]
    fn scheme_switch_invalidates_nothing_beyond_the_frame_redraw() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        let work = host.apply(|c| {
            c.attr(WINDOW, "appearance", Some("dark;0,120,215;system;system"));
        });
        work.at_most(&[(Op::Invalidate, 0), (Op::InvalidateErase, 0)]);
    }

    // paint-9 (fixed): with an accent title bar, a hue tick wrote the
    // caption and text colours together although only the caption changed.
    // Measured before: dwm-set=2 dwm-set-redundant=1. Now dwm-set=1.
    #[test]
    fn accent_caption_hue_writes_only_the_changed_colour() {
        let mut host = TestHost::mount("light;0,120,215;system;accent", |c| column(c, 3));
        host.resync();
        let work = host.apply(|c| {
            c.attr(WINDOW, "appearance", Some("light;0,200,56;system;accent"));
        });
        work.at_most(&[(Op::DwmSet, 1), (Op::DwmSetRedundant, 0)]);
    }

    // (d) Work as a function of node count. reconcile-4 (fixed): every
    // batch walked the whole tree, so a one-leaf change cost O(n) sync,
    // style and layout visits. Measured with the full reference walk at
    // n = 100, 200, 400 controls, a checkbox tick: sync-visit 169/336/669,
    // style-visit 169/336/669, layout-visit 102/202/402, arrange=1. Now a
    // tick visits one node and lays nothing out, and a text change visits
    // one node and three in layout, at every size.
    #[test]
    fn one_leaf_change_does_constant_work() {
        type Edit = fn(&mut Commands);
        let changes: [(&str, Edit); 4] = [
            ("tick a checkbox", |c| {
                c.attr(14, "checked", Some("true"));
            }),
            ("relabel a text at the same width", |c| {
                c.set_text(11, "Raw");
            }),
            ("relabel a text wider", |c| {
                c.set_text(11, "A much longer row");
            }),
            ("disable a button", |c| {
                c.attr(12, "enabled", Some("false"));
            }),
        ];
        let ops = [
            Op::SyncVisit,
            Op::StyleVisit,
            Op::LayoutVisit,
            Op::MeasureText,
            Op::SetWindowPos,
            Op::Invalidate,
            Op::InvalidateErase,
            Op::SetText,
            Op::SetProp,
            Op::RepaintMessage,
        ];
        for (what, change) in changes {
            let mut works = BTreeMap::new();
            for full in [false, true] {
                for n in [100, 200, 400] {
                    let build = |c: &mut Commands| column(c, n as u32);
                    let mut host = if full {
                        TestHost::reference(LIGHT, build)
                    } else {
                        TestHost::mount(LIGHT, build)
                    };
                    host.resync();
                    works.insert((full, n), host.apply(change));
                }
            }
            if std::env::var_os("ROC_HOST_WORK_REPORT").is_some() {
                for ((full, n), work) in &works {
                    let mode = if *full { "full" } else { "incremental" };
                    eprintln!("{what}, {mode}, n={n}: {work}");
                }
            }
            for op in ops {
                crate::oracle::scale::assert_scales(
                    &format!("{what}: {}", op.name()),
                    100,
                    crate::oracle::scale::CONSTANT,
                    |n| works[&(false, n)].get(op),
                );
            }
            works[&(false, 400)].at_most(&[
                (Op::SyncVisit, 2),
                (Op::StyleVisit, 2),
                (Op::LayoutVisit, 4),
                (Op::Arrange, 1),
                (Op::MeasureText, 1),
            ]);
        }
    }

    // reconcile-1 (fixed): each hstack used to measure every child with a
    // full layout and then lay it out again, so layout visits doubled per
    // nesting level. Measured before, (depth, nodes, layout-visit,
    // measure-text) for one re-sync: (1, 7, 5, 7) (2, 11, 13, 21)
    // (3, 15, 29, 49) (4, 19, 61, 105) (5, 23, 125, 217) (6, 27, 253, 441)
    // (7, 31, 509, 889) (8, 35, 1021, 1785): layout-visit = 2^(d+2) - 3.
    // Now measuring is memoised per arrange and a rigid measurement answers
    // narrower queries, so each level costs exactly four visits: measuring
    // and placing the row, measuring the button and placing the text. The
    // re-sync measures no text at all (reconcile-2).
    #[test]
    fn nested_row_layout_is_linear_in_depth() {
        let mut series = Vec::new();
        for depth in 1..=8 {
            let mut host = TestHost::mount(LIGHT, |c| nested_rows(c, depth));
            host.resync();
            let work = host.resync();
            series.push((
                depth,
                host.nodes(),
                work.get(Op::LayoutVisit),
                work.get(Op::MeasureText),
            ));
        }
        for &(depth, nodes, layout, measure) in &series {
            assert!(
                layout <= 4 * u64::from(depth) && layout < nodes && measure == 0,
                "(depth, nodes, layout-visit, measure-text): {series:?}"
            );
        }
    }

    /// A column of `n` rows, each a text, a button and a checkbox, with
    /// wire ids from 100 in steps of 8.
    fn rows(c: &mut Commands, n: u32) {
        c.element(3, CONTENT, 0, "ui-vstack");
        for i in 0..n {
            let row = 100 + 8 * i;
            c.element(row, 3, 0, "ui-hstack")
                .element(row + 1, row, 0, "ui-text")
                .text(row + 2, row + 1, 0, "Item")
                .element(row + 3, row, 0, "ui-button")
                .text(row + 4, row + 3, 0, "Open")
                .element(row + 5, row, 0, "ui-checkbox")
                .attr(row + 5, "title", Some("Pick"));
        }
    }

    /// Panels nested `depth` deep, each a column of a text and the next
    /// panel, with the deepest text at wire id 1000.
    fn nested_panels(c: &mut Commands, depth: u32) {
        let mut parent = CONTENT;
        for level in 0..depth {
            let panel = 2000 + 4 * level;
            c.element(panel, parent, 0, "ui-panel")
                .element(panel + 1, panel, 0, "ui-vstack")
                .element(panel + 2, panel + 1, 0, "ui-text")
                .text(panel + 3, panel + 2, 0, "Level");
            parent = panel + 1;
        }
        c.element(1000, parent, 0, "ui-text")
            .text(1001, 1000, 0, "Item 0: 0");
    }

    // layout-7 (fixed): a change to one row re-placed every container,
    // and arrange read back every control's rectangle. The bench's
    // appearance scenario, rows like these, measured layout-visit
    // 38/70/134 at 32/64/128 rows for Change one. Now the column places
    // only the changed row, and the rows after it only when its height
    // moved them: four visits and only the controls that moved.
    #[test]
    fn one_row_change_places_only_that_row() {
        type Edit = fn(&mut Commands);
        let changes: [(&str, Edit); 3] = [
            ("relabel a text at the same width", |c| {
                c.set_text(102, "Itam");
            }),
            ("relabel a text wider", |c| {
                c.set_text(102, "A much longer item");
            }),
            ("relabel a button wider", |c| {
                c.set_text(104, "Open the item");
            }),
        ];
        for (what, change) in changes {
            let mut works = BTreeMap::new();
            for n in [100, 200, 400] {
                let mut host = TestHost::mount(LIGHT, |c| rows(c, n as u32));
                host.resync();
                works.insert(n, host.apply(change));
            }
            for op in [Op::LayoutVisit, Op::SetWindowPos, Op::MeasureText] {
                crate::oracle::scale::assert_scales(
                    &format!("{what}: {}", op.name()),
                    100,
                    crate::oracle::scale::CONSTANT,
                    |n| works[&n].get(op),
                );
            }
            works[&400].at_most(&[
                (Op::LayoutVisit, 4),
                (Op::SetWindowPos, 3),
                (Op::SetWindowPosRedundant, 0),
            ]);
        }
    }

    // layout-7 (fixed): a change to the deepest of nested panels placed
    // every level again (the bench's depth scenario at 8/16/32 levels:
    // layout-visit 26/50/98). A leaf outside a row that measures as before
    // changes nothing above it, so now only the leaf is measured and
    // placed.
    #[test]
    fn deep_leaf_change_places_only_the_leaf() {
        let mut works = BTreeMap::new();
        for depth in [8, 16, 32] {
            let mut host = TestHost::mount(LIGHT, |c| nested_panels(c, depth as u32));
            host.resync();
            works.insert(
                depth,
                host.apply(|c| {
                    c.set_text(1001, "Item 0: 1");
                }),
            );
        }
        crate::oracle::scale::assert_scales(
            "a deep leaf change: layout-visit",
            8,
            crate::oracle::scale::CONSTANT,
            |n| works[&n].get(Op::LayoutVisit),
        );
        works[&32].at_most(&[(Op::LayoutVisit, 1), (Op::SetWindowPos, 0)]);
    }

    // layout-8 (fixed): remounting rows of panels restyled each panel's
    // subtree and then each created control in it again: seven visits a
    // row (the bench's churn Toggle #2: style-visit 224/448/896 at 32/64/128
    // rows, against 184/344/664 before incremental sync). Now a control a
    // panel's restyle reached is not visited again, so each node is styled
    // once: five a row.
    #[test]
    fn remounted_panels_style_each_node_once() {
        let panels = |c: &mut Commands, n: u32| {
            for i in 0..n {
                let panel = 5000 + 8 * i;
                c.element(panel, 3, 0, "ui-panel")
                    .element(panel + 1, panel, 0, "ui-hstack")
                    .element(panel + 2, panel + 1, 0, "ui-text")
                    .text(panel + 3, panel + 2, 0, "Item")
                    .element(panel + 4, panel + 1, 0, "ui-checkbox")
                    .attr(panel + 4, "title", Some("Keep"));
            }
        };
        for n in [32, 64] {
            let mut host = TestHost::mount(LIGHT, |c| {
                c.element(3, CONTENT, 0, "ui-vstack");
            });
            host.resync();
            let work = host.apply(|c| panels(c, n));
            // A panel, its row, the text and its text node, the checkbox.
            work.at_most(&[(Op::StyleVisit, 5 * u64::from(n))]);
        }
    }

    // reconcile-3 (fixed): scrolling one line used to re-run the whole
    // layout and move every control. Measured before with 60 controls:
    // layout-visit=62 measure-text=120 set-window-pos=60 set-scroll-info=1.
    // Now a scroll keeps the layout and one ScrollWindowEx moves every
    // child: no layout, no measurement and no per-control move.
    #[test]
    fn scrolling_one_line_moves_nothing_per_control() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 60));
        host.resync();
        let (first, last) = (host.rect(10), host.rect(10 + 2 * 59));
        let work = host.scroll_line();
        assert_eq!(work.get(Op::ScrollWindow), 1, "{work}");
        work.at_most(&[
            (Op::LayoutVisit, 0),
            (Op::MeasureText, 0),
            (Op::Arrange, 0),
            (Op::SetWindowPos, 0),
            (Op::SetScrollInfo, 1),
            (Op::ScrollWindow, 1),
            (Op::Invalidate, 0),
            (Op::InvalidateErase, 0),
        ]);
        // Every child moved up one line, including the off-screen last one.
        let line = crate::layout::scale(96, 18);
        assert_eq!(host.rect(10), (first.0, first.1 - line, first.2, first.3));
        assert_eq!(
            host.rect(10 + 2 * 59),
            (last.0, last.1 - line, last.2, last.3)
        );
        // A full arrange at the new position agrees and moves nothing.
        host.arrange()
            .at_most(&[(Op::SetWindowPos, 0), (Op::MeasureText, 0)]);
    }

    #[test]
    fn scroll_work_is_constant_in_node_count() {
        for n in [60, 120, 240] {
            let mut host = TestHost::mount(LIGHT, |c| column(c, n));
            host.resync();
            let work = host.scroll_line();
            assert_eq!(work.get(Op::ScrollWindow), 1, "{work}");
            work.at_most(&[
                (Op::LayoutVisit, 0),
                (Op::SetWindowPos, 0),
                (Op::ScrollWindow, 1),
                (Op::Invalidate, 0),
                (Op::SetProp, 0),
            ]);
        }
    }

    /// A column of a text, a panel holding two buttons, and a checkbox.
    fn sections(c: &mut Commands, inserted: bool) {
        c.element(3, CONTENT, 0, "ui-vstack")
            .element(20, 3, 0, "ui-text")
            .text(21, 20, 0, "Intro")
            .element(30, 3, 0, "ui-panel")
            .element(31, 30, 0, "ui-vstack")
            .element(32, 31, 0, "ui-button")
            .text(33, 32, 0, "One")
            .element(34, 31, 0, "ui-button")
            .text(35, 34, 0, "Two")
            .element(40, 3, 0, "ui-checkbox")
            .attr(40, "title", Some("Last"));
        if inserted {
            inserted_sections(c);
        }
    }

    /// A panel with a button inserted before everything, a button inserted
    /// inside the existing panel, and a text appended.
    fn inserted_sections(c: &mut Commands) {
        c.element(50, 3, 20, "ui-panel")
            .element(51, 50, 0, "ui-button")
            .text(52, 51, 0, "Early")
            .element(53, 31, 32, "ui-button")
            .text(54, 53, 0, "Zero")
            .element(55, 3, 0, "ui-text")
            .text(56, 55, 0, "Outro");
    }

    const SECTIONS: &[u32] = &[20, 30, 32, 34, 40, 50, 51, 53, 55];

    // Z-order is tab order, so an incremental sync must leave the controls
    // in the same sibling order as a fresh mount of the same tree, even
    // though it skips moving controls whose place is unchanged.
    #[test]
    fn inserting_controls_keeps_the_fresh_mount_z_order() {
        let mut host = TestHost::mount(LIGHT, |c| sections(c, false));
        host.resync();
        host.apply(inserted_sections);
        let fresh = TestHost::mount(LIGHT, |c| sections(c, true));
        assert_eq!(host.z_order(SECTIONS), fresh.z_order(SECTIONS));
        // Moving a control and removing one keep agreeing too.
        host.apply(|c| {
            c.move_before(40, 30).remove(50);
        });
        let fresh = TestHost::mount(LIGHT, |c| {
            sections(c, true);
            c.move_before(40, 30).remove(50);
        });
        assert_eq!(host.z_order(SECTIONS), fresh.z_order(SECTIONS));
    }

    // A scroll blits the client pixels and moves the children instead of
    // repainting them, so what it shows must equal a full repaint at the
    // new position. Screen pixels need a visible, unobscured window on an
    // interactive desktop, so it is ignored unless asked for.
    #[test]
    #[ignore = "needs a visible, unobscured window on an interactive desktop"]
    fn scrolled_pixels_match_a_full_repaint() {
        let mut host = TestHost::mount(LIGHT, |c| {
            column(c, 60);
            c.element(400, WINDOW, 0, "ui-status-bar")
                .attr(400, "text", Some("Ready"));
        });
        host.resync();
        host.show();
        host.repaint();
        for step in 0..6 {
            assert_eq!(host.scroll_line().get(Op::ScrollWindow), 1);
            host.pump();
            let scrolled = host.screen();
            host.repaint();
            let fresh = host.screen();
            let width = fresh.0 as usize;
            let differing: Vec<(usize, usize)> = scrolled
                .2
                .iter()
                .zip(&fresh.2)
                .enumerate()
                .filter(|(_, (a, b))| a != b)
                .map(|(i, _)| (i % width, i / width))
                .collect();
            let bounds = differing.iter().fold(
                (usize::MAX, usize::MAX, 0, 0),
                |(x0, y0, x1, y1), &(x, y)| (x0.min(x), y0.min(y), x1.max(x), y1.max(y)),
            );
            assert!(
                differing.is_empty(),
                "step {step}: {} pixels differ within {bounds:?} of a {}x{} client",
                differing.len(),
                fresh.0,
                fresh.1
            );
        }
    }

    // A status bar is a child window too, so the scroll moves it and it
    // moves back and repaints: one move and one invalidation, whatever the
    // control count.
    #[test]
    fn scrolling_keeps_the_status_bar_in_place() {
        let mut host = TestHost::mount(LIGHT, |c| {
            column(c, 60);
            c.element(400, WINDOW, 0, "ui-status-bar")
                .attr(400, "text", Some("Ready"));
        });
        host.resync();
        let work = host.scroll_line();
        assert_eq!(work.get(Op::ScrollWindow), 1, "{work}");
        work.at_most(&[
            (Op::LayoutVisit, 0),
            (Op::SetWindowPos, 1),
            (Op::ScrollWindow, 1),
            (Op::InvalidateErase, 1),
            (Op::Invalidate, 0),
        ]);
        host.arrange().at_most(&[(Op::SetWindowPos, 0)]);
    }
}

/// Budgets for the list view, data grid, tree view, option lists and tab
/// strips: audit findings data-1 to data-10.
#[cfg(test)]
mod collections {
    use super::*;
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::VK_RIGHT;

    const LIGHT: &str = "light;0,120,215;system;system";
    const STACK: u32 = 3;
    const SLIDER: u32 = 4;

    /// Wire ids handed out in order, above the fixed ones.
    #[derive(Default)]
    struct Ids(u32);

    impl Ids {
        fn next(&mut self) -> u32 {
            self.0 += 1;
            self.0
        }
    }

    /// A mounted list view or data grid and the wire ids of its parts.
    #[derive(Default)]
    struct Report {
        id: u32,
        rows: Vec<u32>,
        /// The text node of each cell, by row then column.
        texts: Vec<Vec<u32>>,
    }

    fn report(c: &mut Commands, ids: &mut Ids, tag: &str, rows: usize, columns: usize) -> Report {
        let grid = tag == "ui-data-grid";
        let id = ids.next();
        c.element(id, STACK, 0, tag)
            .attr(id, "label", Some("Items"));
        for column in 0..columns {
            let node = ids.next();
            c.element(node, id, 0, "ui-list-column")
                .attr(node, "list-key", Some(&format!("c{column}")))
                .text(ids.next(), node, 0, &format!("Column {column}"));
        }
        let mut mounted = Report {
            id,
            ..Report::default()
        };
        for row in 0..rows {
            let (node, texts) = report_row(c, ids, id, grid, row, columns);
            if !grid {
                c.attr(node, "list-key", Some(&format!("r{row}")));
            }
            mounted.rows.push(node);
            mounted.texts.push(texts);
        }
        mounted
    }

    fn report_row(
        c: &mut Commands,
        ids: &mut Ids,
        parent: u32,
        grid: bool,
        row: usize,
        columns: usize,
    ) -> (u32, Vec<u32>) {
        let (row_tag, cell_tag) = if grid {
            ("ui-grid-row", "ui-grid-cell")
        } else {
            ("ui-list-row", "ui-list-cell")
        };
        let node = ids.next();
        c.element(node, parent, 0, row_tag);
        let texts = (0..columns)
            .map(|column| {
                let cell = ids.next();
                c.element(cell, node, 0, cell_tag).attr(
                    cell,
                    "list-key",
                    Some(&format!("c{column}")),
                );
                if grid {
                    c.listen(cell, 7, "grid-commit");
                }
                let text = ids.next();
                let value = format!("Item {row} {}", "w".repeat(column + row % 7));
                c.text(text, cell, 0, &value);
                text
            })
            .collect();
        (node, texts)
    }

    /// `branches` collapsed branches, each with one leaf. Returns the
    /// branch ids.
    fn tree(c: &mut Commands, ids: &mut Ids, branches: usize) -> (u32, Vec<u32>) {
        let id = ids.next();
        c.element(id, STACK, 0, "ui-tree-view")
            .attr(id, "label", Some("Folders"));
        let mut nodes = Vec::new();
        for branch in 0..branches {
            for (key, parent) in [
                (format!("b{branch}"), String::new()),
                (format!("l{branch}"), format!("1b{branch}")),
            ] {
                let node = ids.next();
                c.element(node, id, 0, "ui-tree-node")
                    .attr(node, "key", Some(&key))
                    .attr(node, "label", Some(&format!("Node {key}")))
                    .attr(node, "parent", Some(&parent))
                    .attr(node, "expanded", Some("false"));
                if parent.is_empty() {
                    nodes.push(node);
                }
            }
        }
        (id, nodes)
    }

    /// An option list or tab strip with `n` choices. Returns the choice ids.
    fn choices(c: &mut Commands, ids: &mut Ids, tag: &str, n: usize) -> (u32, Vec<u32>) {
        let id = ids.next();
        c.element(id, STACK, 0, tag)
            .attr(id, "label", Some("Pick"))
            .attr(id, "selected", Some("k0"));
        let choices = (0..n)
            .map(|index| {
                let node = ids.next();
                c.element(node, id, 0, "ui-choice")
                    .attr(node, "key", Some(&format!("k{index}")))
                    .attr(node, "label", Some(&format!("Option {index}")));
                node
            })
            .collect();
        if tag == "ui-tabs" {
            let panel = ids.next();
            c.element(panel, id, 0, "ui-tab-panel");
        }
        (id, choices)
    }

    /// Mount a slider and whatever `build` adds below it, and sync once more.
    fn mount(build: impl FnOnce(&mut Commands, &mut Ids)) -> TestHost {
        crate::controls::grid::enable_for_tests();
        let mut ids = Ids(100);
        let mut host = TestHost::mount(LIGHT, |c| {
            c.element(STACK, CONTENT, 0, "ui-vstack")
                .element(SLIDER, STACK, 0, "ui-slider")
                .attr(SLIDER, "label", Some("Hue"))
                .attr(SLIDER, "value", Some("10"));
            build(c, &mut ids);
        });
        host.resync();
        host
    }

    /// Every counter of list, option list, tree and grid automation work.
    const COLLECTION_WORK: [Op; 15] = [
        Op::ListRead,
        Op::ListInsert,
        Op::ListDelete,
        Op::ListSetText,
        Op::ChoiceRead,
        Op::ChoiceInsert,
        Op::ChoiceDelete,
        Op::ChoiceSet,
        Op::ChoiceMessage,
        Op::TreeRead,
        Op::TreeQuery,
        Op::TreeEdit,
        Op::UiaSnapshot,
        Op::UiaEvent,
        Op::InvalidateRect,
    ];

    fn none(ops: &[Op]) -> Vec<(Op, u64)> {
        ops.iter().map(|&op| (op, 0)).collect()
    }

    fn messages_to(host: &TestHost, op: Op, id: u32) -> u64 {
        let hwnd = host.handle(id) as usize;
        host.trace
            .iter()
            .filter(|&&(traced, at)| traced == op && at == hwnd)
            .count() as u64
    }

    // data-1 / data-8: a slider tick re-read and re-diffed every
    // collection. Measured (1000x3 list, 100x4 grid, 200-branch tree, two
    // 50-option lists, 5 tabs): list-read=3407 choice-read=105
    // choice-message=3 tree-read=400 tree-query=201 uia-snapshot=400, and
    // 5 messages to the list view. Budget: none.
    #[test]
    fn unrelated_change_does_no_collection_work() {
        let mut list = Report::default();
        let mut host = mount(|c, ids| {
            list = report(c, ids, "ui-list-view", 1000, 3);
            report(c, ids, "ui-data-grid", 100, 4);
            tree(c, ids, 200);
            choices(c, ids, "ui-combo-box", 50);
            choices(c, ids, "ui-list-box", 50);
            choices(c, ids, "ui-tabs", 5);
        });
        let work = host.apply(|c| {
            c.attr(SLIDER, "value", Some("11"));
        });
        work.at_most(&none(&COLLECTION_WORK));
        // Layout still asks the list for its row and header height
        // (LVM_GETITEMRECT, LVM_GETHEADER); the sync itself sends nothing.
        let messages = messages_to(&host, Op::ListMessage, list.id);
        assert!(
            messages <= 2,
            "the list view was sent {messages} messages\n{work}"
        );
    }

    // data-1 (fixed): deciding that nothing changed hashed every node of
    // each collection, because sync read no changed nodes (wire-2).
    // Measured before with a 1000x3 list: collection-scan=7007. Now an
    // unrelated change never reaches the list, and a collection whose
    // subtree revision is unchanged skips its rows: collection-scan=0.
    #[test]
    fn unrelated_change_scans_no_collection() {
        let mut host = mount(|c, ids| {
            report(c, ids, "ui-list-view", 1000, 3);
        });
        host.apply(|c| {
            c.attr(SLIDER, "value", Some("11"));
        })
        .at_most(&[(Op::CollectionScan, 0)]);
    }

    // data-2: one changed cell re-measured every cell of every auto column.
    // Measured with 400x3: 1203 texts beyond a re-sync. Budget: one.
    #[test]
    fn one_cell_change_measures_one_cell() {
        let mut list = Report::default();
        let mut host = mount(|c, ids| list = report(c, ids, "ui-list-view", 400, 3));
        let base = host.resync().get(Op::MeasureText);
        let work = host.apply(|c| {
            c.set_text(list.texts[7][1], "Item 7 changed");
        });
        let extra = work.get(Op::MeasureText).saturating_sub(base);
        assert!(
            extra <= 1,
            "measured {extra} texts beyond a re-sync\n{work}"
        );
        work.at_most(&[
            (Op::ListSetText, 1),
            (Op::ListInsert, 0),
            (Op::ListDelete, 0),
        ]);
    }

    // data-2: remounting a row with the same key and text re-measured
    // everything, because row equality included the wire mount keys.
    // Measured with 400x3: 1203 texts beyond a re-sync. Budget: none.
    #[test]
    fn remounted_row_with_the_same_text_measures_nothing() {
        let mut list = Report::default();
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            list = report(c, more, "ui-list-view", 400, 3);
            ids = Ids(more.0);
        });
        let base = host.resync().get(Op::MeasureText);
        let work = host.apply(|c| {
            c.remove(list.rows[5]);
            let (row, _) = report_row(c, &mut ids, list.id, false, 5, 3);
            c.attr(row, "list-key", Some("r5"))
                .move_before(row, list.rows[6]);
        });
        let extra = work.get(Op::MeasureText).saturating_sub(base);
        assert_eq!(extra, 0, "{work}");
        work.at_most(&[
            (Op::ListSetText, 0),
            (Op::ListInsert, 0),
            (Op::ListDelete, 0),
        ]);
    }

    // data-6: a reorder deleted and re-inserted every row it moved.
    // Measured reversing 120x3: list-insert=119 list-delete=119
    // list-set-text=238. Budget: no inserts or deletes, at most one text
    // per cell.
    #[test]
    fn reversing_rows_inserts_and_deletes_nothing() {
        let (n, columns) = (120, 3);
        let mut list = Report::default();
        let mut host = mount(|c, ids| list = report(c, ids, "ui-list-view", n, columns));
        let work = host.apply(|c| {
            for pair in list.rows.windows(2) {
                c.move_before(pair[1], pair[0]);
            }
        });
        work.at_most(&[
            (Op::ListInsert, 0),
            (Op::ListDelete, 0),
            (Op::ListSetText, (n * columns) as u64),
        ]);
    }

    // data-6: an insert at the top stays one insert.
    #[test]
    fn inserting_one_row_inserts_one_row() {
        let mut list = Report::default();
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            list = report(c, more, "ui-list-view", 120, 3);
            ids = Ids(more.0);
        });
        let work = host.apply(|c| {
            let (row, _) = report_row(c, &mut ids, list.id, false, 999, 3);
            c.attr(row, "list-key", Some("new"))
                .move_before(row, list.rows[0]);
        });
        work.at_most(&[
            (Op::ListInsert, 1),
            (Op::ListDelete, 0),
            (Op::ListSetText, 2),
        ]);
    }

    // data-7: moving the first option to the end deleted and re-inserted
    // every option. Measured with 100: choice-insert=99 choice-delete=99.
    // Budget: one move.
    #[test]
    fn rotating_options_moves_one_option() {
        for tag in ["ui-list-box", "ui-combo-box"] {
            let mut options = (0, Vec::new());
            let mut host = mount(|c, ids| options = choices(c, ids, tag, 100));
            let work = host.apply(|c| {
                c.move_before(options.1[0], 0);
            });
            work.at_most(&[(Op::ChoiceInsert, 1), (Op::ChoiceDelete, 1)]);
        }
    }

    #[test]
    fn renaming_one_option_replaces_one_option() {
        for tag in ["ui-list-box", "ui-combo-box"] {
            let mut options = (0, Vec::new());
            let mut host = mount(|c, ids| options = choices(c, ids, tag, 100));
            let work = host.apply(|c| {
                c.attr(options.1[40], "label", Some("Renamed"));
            });
            work.at_most(&[(Op::ChoiceInsert, 1), (Op::ChoiceDelete, 1)]);
        }
    }

    // data-7: one tab label change cleared and rebuilt the strip.
    // Measured with 6 tabs: choice-delete=1 (all) choice-insert=6. Budget:
    // one TCM_SETITEM.
    #[test]
    fn renaming_one_tab_sets_one_tab() {
        let mut tabs = (0, Vec::new());
        let mut host = mount(|c, ids| tabs = choices(c, ids, "ui-tabs", 6));
        let work = host.apply(|c| {
            c.attr(tabs.1[3], "label", Some("Renamed *"));
        });
        work.at_most(&[
            (Op::ChoiceSet, 1),
            (Op::ChoiceInsert, 0),
            (Op::ChoiceDelete, 0),
        ]);
    }

    // data-8: expanding one branch queried every branch's native state.
    // Measured with 100 branches: tree-query=102. Budget: that branch
    // before and after TVM_EXPAND, and the caret.
    #[test]
    fn expanding_one_branch_queries_one_branch() {
        let mut branches = (0, Vec::new());
        let mut host = mount(|c, ids| branches = tree(c, ids, 100));
        let work = host.apply(|c| {
            c.attr(branches.1[50], "expanded", Some("true"));
        });
        work.at_most(&[(Op::TreeQuery, 3), (Op::TreeEdit, 1)]);
    }

    // Per-row sync made one option's label cost one read. Budget: one
    // option read, replaced in place, for a list of 400.
    #[test]
    fn one_option_label_reads_one_option() {
        for tag in ["ui-list-box", "ui-combo-box"] {
            let mut options = (0, Vec::new());
            let mut host = mount(|c, ids| options = choices(c, ids, tag, 400));
            let work = host.apply(|c| {
                c.attr(options.1[200], "label", Some("Relabelled"));
            });
            work.at_most(&[
                (Op::ChoiceRead, 1),
                (Op::ChoiceInsert, 1),
                (Op::ChoiceDelete, 1),
                (Op::CollectionScan, 0),
            ]);
        }
    }

    // One tree label reads one node and renames one item. Budget: one
    // tree-read, one TVM_SETITEM, for 400 nodes.
    #[test]
    fn one_tree_label_reads_one_node() {
        let mut branches = (0, Vec::new());
        let mut host = mount(|c, ids| branches = tree(c, ids, 200));
        let work = host.apply(|c| {
            c.attr(branches.1[120], "label", Some("Renamed"));
        });
        work.at_most(&[
            (Op::TreeRead, 1),
            (Op::TreeEdit, 1),
            (Op::CollectionScan, 0),
        ]);
    }

    /// A radio group with `n` radios, each with an `enabled` attribute.
    fn radios(c: &mut Commands, ids: &mut Ids, n: usize) -> (u32, Vec<u32>) {
        let id = ids.next();
        c.element(id, STACK, 0, "ui-radio-group")
            .attr(id, "label", Some("Mode"))
            .attr(id, "selected", Some("k0"));
        let radios = (0..n)
            .map(|index| {
                let node = ids.next();
                c.element(node, id, 0, "ui-choice")
                    .attr(node, "key", Some(&format!("k{index}")))
                    .attr(node, "label", Some(&format!("Radio {index}")))
                    .attr(node, "enabled", Some("true"));
                node
            })
            .collect();
        (id, radios)
    }

    /// The radio buttons of a mounted group, in order.
    fn native_radios(host: &TestHost, group: u32) -> Vec<HWND> {
        let key = host.tree.key(group).unwrap();
        host.surface().radio_handles(key)
    }

    // A radio's label or availability touches that radio alone: one
    // SetWindowText or one EnableWindow, and no other window.
    #[test]
    fn one_radio_change_touches_one_radio() {
        let mut group = (0, Vec::new());
        let mut host = mount(|c, ids| group = radios(c, ids, 6));
        let handles = native_radios(&host, group.0);
        for (attr, value, op) in [
            ("label", "Renamed", Op::SetText),
            ("enabled", "false", Op::EnableWindow),
            ("enabled", "true", Op::EnableWindow),
        ] {
            let work = host.apply(|c| {
                c.attr(group.1[3], attr, Some(value));
            });
            let touched = host.touched(op);
            assert_eq!(
                touched,
                BTreeSet::from([handles[3] as usize]),
                "{attr}={value}\n{work}"
            );
            for other in [Op::SetText, Op::EnableWindow, Op::RepaintMessage] {
                if other != op {
                    assert!(host.touched(other).is_empty(), "{attr}: {other:?}\n{work}");
                }
            }
            work.at_most(&[(Op::ChoiceRead, 1), (Op::CollectionScan, 0)]);
        }
        // SAFETY: Plain queries of live radios.
        let label = unsafe {
            let mut buffer = [0u16; 32];
            let n = windows_sys::Win32::UI::WindowsAndMessaging::GetWindowTextW(
                handles[3],
                buffer.as_mut_ptr(),
                32,
            );
            String::from_utf16_lossy(&buffer[..n as usize])
        };
        assert_eq!(label, "Renamed");
    }

    #[test]
    fn radio_keys_stay_static() {
        let mut group = (0, Vec::new());
        let mut host = mount(|c, ids| group = radios(c, ids, 3));
        let mut batch = Commands::default();
        batch.attr(group.1[1], "key", Some("other"));
        let error = host.try_apply(&batch).err().unwrap();
        assert!(error.contains("radio keys are static"), "{error}");
    }

    // The sort arrow lives on the header: a change writes one or two
    // header items and reads, inserts or rewrites no row.
    #[test]
    fn sort_change_touches_only_the_header() {
        use windows_sys::Win32::UI::Controls::LVM_GETHEADER;
        use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
        for tag in ["ui-list-view", "ui-data-grid"] {
            let mut list = Report::default();
            let mut host = mount(|c, ids| list = report(c, ids, tag, 200, 3));
            // SAFETY: A plain query of the live report.
            let header =
                unsafe { SendMessageW(host.handle(list.id), LVM_GETHEADER, 0, 0) } as usize;
            let header_messages = |host: &TestHost| {
                host.trace
                    .iter()
                    .filter(|&&(op, at)| op == Op::ListMessage && at == header)
                    .count()
            };
            // An attribute the report ignores costs the same sync and arrange
            // (a grid queries its header's geometry), and no arrow.
            host.apply(|c| {
                c.attr(list.id, "data-probe", Some("1"));
            });
            let baseline = header_messages(&host);
            for sort in ["+c1", "-c1", "+c2", ""] {
                let work = host.apply(|c| {
                    c.attr(list.id, "sort", Some(sort));
                });
                work.at_most(&[
                    (Op::ListRead, 0),
                    (Op::ListInsert, 0),
                    (Op::ListDelete, 0),
                    (Op::ListSetText, 0),
                    (Op::UiaSnapshot, 0),
                    (Op::CollectionScan, 0),
                ]);
                // Read and write the old and the new arrow's header item.
                let to_header = header_messages(&host).saturating_sub(baseline);
                assert!(
                    to_header <= 4,
                    "{tag} {sort}: {to_header} header messages\n{work}"
                );
                let key = host.tree.key(list.id).unwrap();
                let expected = sort
                    .split_at_checked(1)
                    .map(|(sign, column)| (column.to_owned(), sign == "+"));
                assert_eq!(
                    host.surface().report_sort(key).unwrap(),
                    expected,
                    "{tag} {sort}"
                );
                assert_eq!(native_sort(header as HWND, 3), expected, "{tag} {sort}");
            }
        }
    }

    /// Each radio's label, whether it is enabled and whether it is checked.
    fn native_radio_states(host: &TestHost, group: u32) -> Vec<(String, bool, bool)> {
        use windows_sys::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;
        use windows_sys::Win32::UI::WindowsAndMessaging::*;
        native_radios(host, group)
            .into_iter()
            .map(|radio| {
                let mut buffer = [0u16; 64];
                // SAFETY: Plain queries of a live radio, within the buffer.
                unsafe {
                    let n = GetWindowTextW(radio, buffer.as_mut_ptr(), 64);
                    (
                        String::from_utf16_lossy(&buffer[..n as usize]),
                        IsWindowEnabled(radio) != 0,
                        SendMessageW(radio, BM_GETCHECK, 0, 0) == 1,
                    )
                }
            })
            .collect()
    }

    // Radio labels and availability, the group's availability and the
    // selection, changed in random batches, leave the same radios as a
    // fresh mount, and each batch reads only the radios it touched.
    #[test]
    fn random_radio_changes_match_a_fresh_mount() {
        let labels = ["Light", "Dark", "", "Ã‰tÃ©", "Use Windows setting"];
        let mut random = Random(0x2545_F491_4F6C_DD1D);
        let n = 5;
        let mut group = (0, Vec::new());
        let mut host = mount(|c, ids| group = radios(c, ids, n));
        let mut state: Vec<(String, bool)> = (0..n).map(|i| (format!("Radio {i}"), true)).collect();
        let (mut group_enabled, mut selected) = (true, 0);
        for step in 0..200 {
            let mut touched = BTreeSet::new();
            let work = host.apply(|c| {
                for _ in 0..1 + random.below(3) {
                    let at = random.below(n);
                    match random.below(5) {
                        0 => {
                            state[at].1 = !state[at].1;
                            let value = if state[at].1 { "true" } else { "false" };
                            c.attr(group.1[at], "enabled", Some(value));
                            touched.insert(at);
                        }
                        1 => {
                            group_enabled = !group_enabled;
                            let value = if group_enabled { "true" } else { "false" };
                            c.attr(group.0, "enabled", Some(value));
                        }
                        2 => {
                            selected = at;
                            c.attr(group.0, "selected", Some(&format!("k{at}")));
                        }
                        _ => {
                            state[at].0 = labels[random.below(labels.len())].to_owned();
                            c.attr(group.1[at], "label", Some(&state[at].0));
                            touched.insert(at);
                        }
                    }
                }
            });
            assert!(
                work.get(Op::ChoiceRead) <= touched.len() as u64,
                "step {step}: {work}"
            );
            let expected: Vec<_> = state
                .iter()
                .enumerate()
                .map(|(index, (label, enabled))| {
                    (label.clone(), *enabled && group_enabled, index == selected)
                })
                .collect();
            let native = native_radio_states(&host, group.0);
            assert_eq!(native, expected, "step {step}");
            if step % 20 == 0 {
                let mut fresh_group = 0;
                let fresh = mount(|c, ids| {
                    let (id, nodes) = radios(c, ids, n);
                    for (node, (label, enabled)) in nodes.iter().zip(&state) {
                        c.attr(*node, "label", Some(label)).attr(
                            *node,
                            "enabled",
                            Some(if *enabled { "true" } else { "false" }),
                        );
                    }
                    c.attr(
                        id,
                        "enabled",
                        Some(if group_enabled { "true" } else { "false" }),
                    )
                    .attr(id, "selected", Some(&format!("k{selected}")));
                    fresh_group = id;
                });
                assert_eq!(
                    native_radio_states(&fresh, fresh_group),
                    native,
                    "step {step}"
                );
            }
        }
    }

    // Sort arrows changed between random row edits and column rewrites
    // leave the same header as a fresh mount of the same report.
    #[test]
    fn random_sort_changes_match_a_fresh_mount() {
        use windows_sys::Win32::UI::Controls::LVM_GETHEADER;
        use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
        let header_of = |host: &TestHost, id: u32| {
            // SAFETY: A plain query of the live report.
            unsafe { SendMessageW(host.handle(id), LVM_GETHEADER, 0, 0) as HWND }
        };
        for tag in ["ui-list-view", "ui-data-grid"] {
            let mut random = Random(0x9E37_79B9_7F4A_7C15);
            let columns = 3;
            let mut list = Report::default();
            let mut host = mount(|c, more| list = report(c, more, tag, 6, columns));
            let mut sort = String::new();
            let mut headings: Vec<String> = (0..columns).map(|i| format!("Column {i}")).collect();
            // `report` gives each column an element and then its text.
            let heading_texts: Vec<u32> =
                (0..columns as u32).map(|i| list.id + 2 + 2 * i).collect();
            for step in 0..150 {
                host.apply(|c| {
                    match random.below(4) {
                        0 => {
                            // Rename a heading: the report rewrites its columns.
                            let at = random.below(columns);
                            headings[at] = format!("Column {at} {step}");
                            c.set_text(heading_texts[at], &headings[at]);
                        }
                        1 => {
                            let row = random.below(list.texts.len());
                            c.set_text(list.texts[row][0], &format!("Edited {step}"));
                        }
                        _ => {
                            sort = match random.below(3) {
                                0 => String::new(),
                                1 => format!("+c{}", random.below(columns)),
                                _ => format!("-c{}", random.below(columns)),
                            };
                            c.attr(list.id, "sort", Some(&sort));
                        }
                    }
                });
                let expected = sort
                    .split_at_checked(1)
                    .map(|(sign, column)| (column.to_owned(), sign == "+"));
                let native = native_sort(header_of(&host, list.id), columns);
                assert_eq!(native, expected, "{tag} step {step}");
                if step % 25 == 0 {
                    let mut fresh_list = Report::default();
                    let fresh = mount(|c, more| {
                        fresh_list = report(c, more, tag, 6, columns);
                        c.attr(fresh_list.id, "sort", Some(&sort));
                    });
                    assert_eq!(
                        native_sort(header_of(&fresh, fresh_list.id), columns),
                        native,
                        "{tag} step {step}"
                    );
                }
            }
        }
    }

    /// The column whose native header item has a sort arrow, as `c{index}`.
    fn native_sort(header: HWND, columns: usize) -> Option<(String, bool)> {
        use windows_sys::Win32::UI::Controls::*;
        use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
        let mut found = None;
        for index in 0..columns {
            let mut item = HDITEMW {
                mask: HDI_FORMAT,
                ..HDITEMW::default()
            };
            // SAFETY: A plain query of the live header.
            unsafe { SendMessageW(header, HDM_GETITEMW, index, &mut item as *mut _ as isize) };
            if item.fmt & (HDF_SORTUP | HDF_SORTDOWN) != 0 {
                assert!(found.is_none(), "two sorted columns");
                found = Some((format!("c{index}"), item.fmt & HDF_SORTUP != 0));
            }
        }
        found
    }

    // How a tree view's sync scales, to choose its node limit. Run with
    // `cargo test --release tree_scale -- --ignored --nocapture`. Measured
    // (x64 release): one label 0.1 ms at every size; one insert 8, 38 and
    // 200 ms, and mount 0.16, 0.83 and 14.7 s, at 4,096, 16,384 and 65,536
    // nodes. MAX_NODES is 16,384: in-place changes are constant and a
    // structural change stays near one frame budget's few multiples.
    #[test]
    #[ignore]
    fn tree_scale() {
        for branches in [2048, 8192, 32768] {
            let started = std::time::Instant::now();
            let mut owner = (0, Vec::new());
            let mut ids = Ids::default();
            let mut host = mount(|c, more| {
                owner = tree(c, more, branches);
                ids = Ids(more.0);
            });
            let mount = started.elapsed();
            let started = std::time::Instant::now();
            host.apply(|c| {
                c.attr(owner.1[branches / 2], "label", Some("Renamed"));
            });
            let label = started.elapsed();
            let started = std::time::Instant::now();
            host.apply(|c| {
                let id = ids.next();
                c.element(id, owner.0, owner.1[branches / 2], "ui-tree-node")
                    .attr(id, "key", Some("inserted"))
                    .attr(id, "label", Some("Inserted"))
                    .attr(id, "parent", Some(""))
                    .attr(id, "expanded", Some("false"));
            });
            let insert = started.elapsed();
            let started = std::time::Instant::now();
            host.apply(|c| {
                for &branch in owner.1.iter().step_by(16) {
                    c.attr(branch, "expanded", Some("true"));
                }
            });
            let expand = started.elapsed();
            eprintln!(
                "{} nodes: mount {mount:?}, one label {label:?}, one insert {insert:?}, expand 1/16 {expand:?}",
                2 * branches
            );
        }
    }

    // data-3: an arrange with no grid change copied every cell into a new
    // automation snapshot and queried each visible cell's rectangle.
    // Measured with 200x5: uia-snapshot=1000 list-message=113. Budget: no
    // copies, two queries per column and five for the whole grid.
    #[test]
    fn unchanged_grid_arrange_rebuilds_no_automation_snapshot() {
        let columns = 5;
        let mut grid = Report::default();
        let mut host = mount(|c, ids| grid = report(c, ids, "ui-data-grid", 200, columns));
        let work = host.resync();
        let messages = messages_to(&host, Op::ListMessage, grid.id);
        work.at_most(&[(Op::UiaSnapshot, 0)]);
        assert!(
            messages <= 2 * columns as u64 + 5,
            "{messages} grid messages for an unchanged arrange\n{work}"
        );
    }

    // data-10: moving one cell invalidated the whole grid. Measured:
    // invalidate=1. Budget: the old and the new focus rectangle.
    #[test]
    fn moving_one_cell_invalidates_two_focus_rects() {
        let mut grid = Report::default();
        let mut host = mount(|c, ids| grid = report(c, ids, "ui-data-grid", 20, 4));
        let key = host.tree.key(grid.id).unwrap();
        crate::native::take_invalidated();
        let work = host.measure(|host| {
            let (hwnd, grid) = host.surface_mut().grid_mut(key).unwrap();
            grid.navigate(hwnd, VK_RIGHT, false).unwrap();
        });
        work.at_most(&[
            (Op::Invalidate, 0),
            (Op::InvalidateErase, 0),
            (Op::InvalidateRect, 2),
        ]);
        let rects = crate::native::take_invalidated();
        assert!(!rects.is_empty(), "the focus rectangle was not repainted");
        for (_, rect) in rects {
            let height = rect.bottom - rect.top;
            assert!(
                height <= 40,
                "a {height} px invalidation is taller than one row"
            );
        }
    }

    /// xorshift64, enough to vary the native differential tests.
    struct Random(u64);

    impl Random {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            self.0
        }

        fn below(&mut self, n: usize) -> usize {
            (self.next() % n as u64) as usize
        }
    }

    // data-3: automation bounds now follow from one geometry read per
    // arrange. After random scrolls and resizes, every cell's derived
    // rectangle equals the one the grid used to query cell by cell.
    #[test]
    fn derived_grid_bounds_match_per_cell_queries() {
        use windows_sys::Win32::UI::Controls::{LVM_ENSUREVISIBLE, LVM_SCROLL};
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOZORDER, SendMessageW,
        };
        let (rows, columns) = (60, 6);
        let mut grid = Report::default();
        let host = mount(|c, ids| grid = report(c, ids, "ui-data-grid", rows, columns));
        let hwnd = host.handle(grid.id);
        let mut random = Random(0x5DEE_CE66_D1CE_4E5B);
        let mut seen = 0;
        for step in 0..300 {
            // SAFETY: The list view is live on this thread and takes scalar arguments.
            unsafe {
                match random.below(4) {
                    0 => {
                        let (dx, dy) = (
                            random.below(400) as isize - 200,
                            random.below(600) as isize - 300,
                        );
                        SendMessageW(hwnd, LVM_SCROLL, dx as usize, dy);
                    }
                    1 => {
                        SendMessageW(hwnd, LVM_ENSUREVISIBLE, random.below(rows), 0);
                    }
                    _ => {
                        let (width, height) = (60 + random.below(500), 40 + random.below(400));
                        crate::native::set_window_pos(
                            hwnd,
                            std::ptr::null_mut(),
                            0,
                            0,
                            width as i32,
                            height as i32,
                            SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
                        );
                    }
                }
            }
            seen += crate::controls::grid::derived_bounds_match_queried(hwnd, rows, columns)
                .unwrap_or_else(|error| panic!("step {step}: {error}"));
        }
        assert!(seen > 1000, "only {seen} visible cells were compared");
    }

    const TEXTS: [&str; 5] = ["", "a", "bb", "Ã‰tÃ© æ±äº¬", "a longer cell"];

    /// Distinct keys from a pool of 16 in a random order, each with a
    /// random text per column.
    fn random_rows(random: &mut Random, columns: usize) -> Vec<(String, Vec<&'static str>)> {
        let mut keys: Vec<usize> = (0..16).filter(|_| random.below(3) != 0).collect();
        for index in (1..keys.len()).rev() {
            keys.swap(index, random.below(index + 1));
        }
        keys.into_iter()
            .map(|key| {
                let texts = (0..columns)
                    .map(|_| TEXTS[random.below(TEXTS.len())])
                    .collect();
                (format!("r{key}"), texts)
            })
            .collect()
    }

    /// Every cell text the native list view holds, row by row.
    fn native_rows(hwnd: HWND, columns: usize) -> Vec<Vec<String>> {
        use windows_sys::Win32::UI::Controls::{LVITEMW, LVM_GETITEMCOUNT, LVM_GETITEMTEXTW};
        use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
        // SAFETY: The list view is live on this thread and writes within
        // the buffer each LVITEMW describes.
        unsafe {
            let count = SendMessageW(hwnd, LVM_GETITEMCOUNT, 0, 0) as usize;
            (0..count)
                .map(|row| {
                    (0..columns)
                        .map(|column| {
                            let mut buffer = [0u16; 128];
                            let mut item = LVITEMW {
                                iSubItem: column as i32,
                                pszText: buffer.as_mut_ptr(),
                                cchTextMax: buffer.len() as i32,
                                ..LVITEMW::default()
                            };
                            let length = SendMessageW(
                                hwnd,
                                LVM_GETITEMTEXTW,
                                row,
                                &mut item as *mut _ as isize,
                            ) as usize;
                            String::from_utf16_lossy(&buffer[..length])
                        })
                        .collect()
                })
                .collect()
        }
    }

    fn native_selection(hwnd: HWND) -> isize {
        use windows_sys::Win32::UI::Controls::{LVM_GETNEXTITEM, LVNI_SELECTED};
        // SAFETY: A plain query of the live list view.
        unsafe {
            windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW(
                hwnd,
                LVM_GETNEXTITEM,
                usize::MAX,
                LVNI_SELECTED as isize,
            )
        }
    }

    fn list_messages(work: &Work) -> u64 {
        work.get(Op::ListInsert) + work.get(Op::ListDelete) + work.get(Op::ListSetText)
    }

    // The native model test for data-6: random reports synced one after
    // another hold the same native rows and selection as a fresh mount of
    // each, and never send more insert, delete and text messages than
    // clearing the list and inserting every row.
    #[test]
    fn random_list_changes_match_a_fresh_mount() {
        let columns = 3;
        let mut random = Random(0x0123_4567_89AB_CDEF);
        let mut list = Report::default();
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            list = report(c, more, "ui-list-view", 0, columns);
            ids = Ids(more.0 + 100_000);
        });
        let hwnd = host.handle(list.id);
        let mut mounted: Vec<u32> = Vec::new();
        let mut old_len = 0;
        let (mut saved, mut steps) = (0, 0);
        for step in 0..150 {
            let rows = random_rows(&mut random, columns);
            let selected = (!rows.is_empty() && random.below(3) != 0)
                .then(|| rows[random.below(rows.len())].0.clone());
            let build = |c: &mut Commands, ids: &mut Ids, parent: u32| {
                rows.iter()
                    .map(|(key, texts)| {
                        let row = ids.next();
                        c.element(row, parent, 0, "ui-list-row")
                            .attr(row, "list-key", Some(key));
                        for (column, text) in texts.iter().enumerate() {
                            let cell = ids.next();
                            c.element(cell, row, 0, "ui-list-cell")
                                .attr(cell, "list-key", Some(&format!("c{column}")))
                                .text(ids.next(), cell, 0, text);
                        }
                        row
                    })
                    .collect::<Vec<_>>()
            };
            let work = host.apply(|c| {
                for &row in &mounted {
                    c.remove(row);
                }
                mounted = build(c, &mut ids, list.id);
                c.attr(list.id, "selected", selected.as_deref());
            });
            let expected: Vec<Vec<String>> = rows
                .iter()
                .map(|(_, texts)| texts.iter().map(|text| (*text).to_owned()).collect())
                .collect();
            let native = native_rows(hwnd, columns);
            assert_eq!(native, expected, "step {step}");
            let selection = selected
                .as_ref()
                .and_then(|key| rows.iter().position(|(row, _)| row == key))
                .map_or(-1, |index| index as isize);
            assert_eq!(native_selection(hwnd), selection, "step {step}");
            let rebuild = u64::from(old_len > 0)
                + rows
                    .iter()
                    .map(|(_, texts)| {
                        1 + texts[1..].iter().filter(|text| !text.is_empty()).count() as u64
                    })
                    .sum::<u64>();
            let messages = list_messages(&work);
            assert!(
                messages <= rebuild,
                "step {step}: {messages} > {rebuild}\n{work}"
            );
            saved += rebuild - messages;
            old_len = rows.len();
            if step % 15 == 0 {
                let mut fresh_list = Report::default();
                let mut fresh_ids = Ids::default();
                let fresh = mount(|c, more| {
                    fresh_list = report(c, more, "ui-list-view", 0, columns);
                    fresh_ids = Ids(more.0);
                    build(c, &mut fresh_ids, fresh_list.id);
                    c.attr(fresh_list.id, "selected", selected.as_deref());
                });
                let fresh_hwnd = fresh.handle(fresh_list.id);
                assert_eq!(native_rows(fresh_hwnd, columns), native, "step {step}");
                assert_eq!(native_selection(fresh_hwnd), selection, "step {step}");
            }
            steps += 1;
        }
        assert!(steps == 150 && saved > 0);
    }

    /// The labels and selected index a native option list or tab strip holds.
    fn native_choices(hwnd: HWND, tag: &str) -> (Vec<String>, isize) {
        use windows_sys::Win32::UI::Controls::{
            TCIF_TEXT, TCITEMW, TCM_GETCURSEL, TCM_GETITEMCOUNT, TCM_GETITEMW,
        };
        use windows_sys::Win32::UI::WindowsAndMessaging::*;
        // SAFETY: The control is live on this thread and writes within the
        // buffers it is given.
        unsafe {
            let (count, cursel) = match tag {
                "ui-list-box" => (LB_GETCOUNT, LB_GETCURSEL),
                "ui-combo-box" => (CB_GETCOUNT, CB_GETCURSEL),
                _ => (TCM_GETITEMCOUNT, TCM_GETCURSEL),
            };
            let labels = (0..SendMessageW(hwnd, count, 0, 0) as usize)
                .map(|index| {
                    let mut buffer = [0u16; 128];
                    let length = match tag {
                        "ui-list-box" => {
                            SendMessageW(hwnd, LB_GETTEXT, index, buffer.as_mut_ptr() as isize)
                        }
                        "ui-combo-box" => {
                            SendMessageW(hwnd, CB_GETLBTEXT, index, buffer.as_mut_ptr() as isize)
                        }
                        _ => {
                            let mut item = TCITEMW {
                                mask: TCIF_TEXT,
                                pszText: buffer.as_mut_ptr(),
                                cchTextMax: buffer.len() as i32,
                                ..TCITEMW::default()
                            };
                            SendMessageW(hwnd, TCM_GETITEMW, index, &mut item as *mut _ as isize);
                            buffer.iter().position(|&unit| unit == 0).unwrap() as isize
                        }
                    };
                    String::from_utf16_lossy(&buffer[..length.max(0) as usize])
                })
                .collect();
            (labels, SendMessageW(hwnd, cursel, 0, 0))
        }
    }

    // The native model test for data-7: random option lists and tab
    // strips synced one after another hold the same labels and selection
    // as a fresh mount, with no more messages than clearing and inserting.
    #[test]
    fn random_choice_changes_match_a_fresh_mount() {
        let labels = ["Alpha", "Beta", "", "Ã‰tÃ©", "Option"];
        for tag in ["ui-list-box", "ui-combo-box", "ui-tabs"] {
            let mut random = Random(0xA076_1D64_78BD_642F);
            let mut owner = (0, Vec::new());
            let mut ids = Ids::default();
            let mut host = mount(|c, more| {
                owner = choices(c, more, tag, 1);
                ids = Ids(more.0 + 100_000);
            });
            let hwnd = host.handle(owner.0);
            let mut mounted = owner.1.clone();
            let mut old_len = 1;
            for step in 0..120 {
                let mut keys: Vec<usize> = (0..12).filter(|_| random.below(3) != 0).collect();
                for index in (1..keys.len()).rev() {
                    keys.swap(index, random.below(index + 1));
                }
                if keys.is_empty() {
                    keys.push(0);
                }
                let options: Vec<_> = keys
                    .iter()
                    .map(|key| (format!("k{key}"), labels[random.below(labels.len())]))
                    .collect();
                let selected = if tag == "ui-tabs" || random.below(3) != 0 {
                    Some(options[random.below(options.len())].0.clone())
                } else {
                    None
                };
                let build = |c: &mut Commands, ids: &mut Ids, parent: u32| {
                    options
                        .iter()
                        .map(|(key, label)| {
                            let node = ids.next();
                            c.element(node, parent, 0, "ui-choice")
                                .attr(node, "key", Some(key))
                                .attr(node, "label", Some(label));
                            node
                        })
                        .collect::<Vec<_>>()
                };
                let work = host.apply(|c| {
                    for &node in &mounted {
                        c.remove(node);
                    }
                    mounted = build(c, &mut ids, owner.0);
                    c.attr(owner.0, "selected", selected.as_deref());
                });
                let expected: Vec<String> = options
                    .iter()
                    .map(|(_, label)| (*label).to_owned())
                    .collect();
                let selection = selected
                    .as_ref()
                    .and_then(|key| options.iter().position(|(option, _)| option == key))
                    .map_or(-1, |index| index as isize);
                let native = native_choices(hwnd, tag);
                assert_eq!(native, (expected, selection), "{tag} step {step}");
                let rebuild = u64::from(old_len > 0) + options.len() as u64;
                let messages = work.get(Op::ChoiceInsert)
                    + work.get(Op::ChoiceDelete)
                    + work.get(Op::ChoiceSet);
                assert!(
                    messages <= rebuild,
                    "{tag} step {step}: {messages} > {rebuild}\n{work}"
                );
                old_len = options.len();
                if step % 20 == 0 {
                    let mut fresh_owner = 0;
                    let fresh = mount(|c, more| {
                        let id = more.next();
                        c.element(id, STACK, 0, tag)
                            .attr(id, "label", Some("Pick"))
                            .attr(id, "selected", selected.as_deref());
                        build(c, more, id);
                        if tag == "ui-tabs" {
                            let panel = more.next();
                            c.element(panel, id, 0, "ui-tab-panel");
                        }
                        fresh_owner = id;
                    });
                    assert_eq!(
                        native_choices(fresh.handle(fresh_owner), tag),
                        native,
                        "{tag} step {step}"
                    );
                }
            }
        }
    }

    /// One native tree item: its depth, label, and expansion if a branch.
    type NativeTreeItem = (usize, String, Option<bool>);

    /// The native tree as (depth, label, expanded) in display order, with
    /// expansion reported for branches only, and the caret's label.
    fn native_tree(hwnd: HWND) -> (Vec<NativeTreeItem>, Option<String>) {
        use windows_sys::Win32::UI::Controls::*;
        use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;
        let next = |relation: u32, item: isize| {
            // SAFETY: A plain query of the live tree.
            unsafe { SendMessageW(hwnd, TVM_GETNEXTITEM, relation as usize, item) }
        };
        let label = |item: isize| {
            let mut buffer = [0u16; 128];
            let mut native = TVITEMW {
                mask: TVIF_TEXT | TVIF_STATE,
                hItem: item,
                stateMask: TVIS_EXPANDED,
                pszText: buffer.as_mut_ptr(),
                cchTextMax: buffer.len() as i32,
                ..TVITEMW::default()
            };
            // SAFETY: The tree writes within the buffer the item describes.
            unsafe { SendMessageW(hwnd, TVM_GETITEMW, 0, &mut native as *mut _ as isize) };
            let length = buffer.iter().position(|&unit| unit == 0).unwrap();
            (
                String::from_utf16_lossy(&buffer[..length]),
                native.state & TVIS_EXPANDED != 0,
            )
        };
        let mut items = Vec::new();
        let mut pending = vec![(0, next(TVGN_ROOT, 0))];
        while let Some((depth, item)) = pending.pop() {
            if item == 0 {
                continue;
            }
            let (text, expanded) = label(item);
            let child = next(TVGN_CHILD, item);
            items.push((depth, text, (child != 0).then_some(expanded)));
            pending.push((depth, next(TVGN_NEXT, item)));
            pending.push((depth + 1, child));
        }
        let caret = next(TVGN_CARET, 0);
        (items, (caret != 0).then(|| label(caret).0))
    }

    // data-8: the tree now restores only branches whose expansion could
    // differ. After random trees, expansions and selections, the native
    // tree's structure, labels, branch expansion and caret equal a fresh
    // mount of the same tree.
    #[test]
    fn random_tree_changes_match_a_fresh_mount() {
        let mut random = Random(0x94D0_49BB_1331_11EB);
        let mut owner = 0;
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            owner = tree(c, more, 0).0;
            ids = Ids(more.0 + 100_000);
        });
        let hwnd = host.handle(owner);
        let mut mounted: Vec<u32> = Vec::new();
        let mut expanded = [false; 10];
        for step in 0..200 {
            // Keep most of the shape between steps so handles are retained.
            let count = 1 + random.below(10);
            let nodes: Vec<(usize, Option<usize>)> = (0..count)
                .map(|node| {
                    (
                        node,
                        (node > 0 && random.below(3) != 0).then(|| random.below(node)),
                    )
                })
                .collect();
            for flag in &mut expanded {
                if random.below(3) == 0 {
                    *flag = !*flag;
                }
            }
            let selected = (random.below(3) != 0).then(|| format!("n{}", random.below(count)));
            let build = |c: &mut Commands, ids: &mut Ids, parent: u32| {
                nodes
                    .iter()
                    .map(|&(node, of)| {
                        let id = ids.next();
                        c.element(id, parent, 0, "ui-tree-node")
                            .attr(id, "key", Some(&format!("n{node}")))
                            .attr(id, "label", Some(&format!("Node {node} {}", step % 3)))
                            .attr(
                                id,
                                "parent",
                                Some(&of.map_or(String::new(), |of| format!("1n{of}"))),
                            )
                            .attr(
                                id,
                                "expanded",
                                Some(if expanded[node] { "true" } else { "false" }),
                            );
                        id
                    })
                    .collect::<Vec<_>>()
            };
            host.apply(|c| {
                for &node in &mounted {
                    c.remove(node);
                }
                mounted = build(c, &mut ids, owner);
                c.attr(owner, "selected", selected.as_deref());
            });
            let native = native_tree(hwnd);
            let mut fresh_owner = 0;
            let fresh = mount(|c, more| {
                fresh_owner = tree(c, more, 0).0;
                build(c, more, fresh_owner);
                c.attr(fresh_owner, "selected", selected.as_deref());
            });
            assert_eq!(
                native,
                native_tree(fresh.handle(fresh_owner)),
                "step {step}"
            );
            assert_eq!(native.0.len(), count, "step {step}");
        }
    }

    /// A column of `n` buttons, ids from 10, about 38 pixels apart.
    fn tall(c: &mut Commands, n: u32) {
        c.element(3, CONTENT, 0, "ui-vstack");
        for i in 0..n {
            let id = 10 + 2 * i;
            c.element(id, 3, 0, "ui-button").text(id + 1, id, 0, "Act");
        }
    }

    /// Every control of the last arrange sits where its layout puts it at
    /// scroll position `at`, or, where SetWindowPos cannot put it, off the
    /// page with its wanted place recorded. Returns how many are far.
    fn assert_in_place(host: &TestHost, at: i32, page: i32, context: &str) -> usize {
        use windows_sys::Win32::Foundation::RECT;
        use windows_sys::Win32::Graphics::Gdi::MapWindowPoints;
        use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowRect;
        let mut far = 0;
        for placement in host.surface().placements() {
            let handle = host.surface().spec_handle(placement.key).unwrap();
            let mut rect = RECT::default();
            // SAFETY: The control is live on this thread; a RECT is two POINTs.
            unsafe {
                GetWindowRect(handle, &mut rect);
                MapWindowPoints(
                    std::ptr::null_mut(),
                    host.window(),
                    (&mut rect as *mut RECT).cast(),
                    2,
                );
            }
            let wanted = placement.y - at;
            let size = (rect.right - rect.left, rect.bottom - rect.top);
            assert_eq!(
                (rect.left, size),
                (placement.x, (placement.width, placement.height)),
                "{context}: {placement:?}"
            );
            // A scroll can carry a control beyond the clamp exactly.
            if (-32_768..=32_767).contains(&wanted) || rect.top == wanted {
                assert_eq!(rect.top, wanted, "{context}: {placement:?}");
            } else {
                far += 1;
                assert!(
                    rect.top >= page || rect.bottom <= 0,
                    "{context}: far {placement:?} shows at {}",
                    rect.top
                );
                assert_eq!(
                    crate::view::far_origin(handle),
                    Some((placement.x, wanted)),
                    "{context}: {placement:?}"
                );
            }
        }
        far
    }

    // layout-6 (fixed): SetWindowPos clamps a child's top to 32,767, so in
    // content taller than that every control below the clamp sat at it.
    // Arrange read the clamped place back, saw it differ and moved every
    // one of them again on every change (breadth at 4,000 rows:
    // set-window-pos=6515, all redundant), and a scroll then carried them
    // all to the same wrong place, leaving the bottom of the window empty.
    // Now a far control is parked at the clamp, a change moves only the
    // controls whose placement changed, and a scroll moves each far control
    // that comes within reach to its place.
    #[test]
    fn content_taller_than_the_native_limit_stays_in_place() {
        let n = 2700;
        let mut host = TestHost::mount(LIGHT, |c| tall(c, n));
        host.resync();
        let bottom = host
            .surface()
            .placements()
            .iter()
            .map(|placement| placement.y + placement.height)
            .max()
            .unwrap();
        assert!(bottom > 100_000, "the column is {bottom} pixels tall");
        let (_, page) = host.surface_mut().scroll_for_tests(0).unwrap();
        assert!(assert_in_place(&host, 0, page, "mounted") > 1000);
        // A wider caption on the first button moves only that button.
        let work = host.apply(|c| {
            c.set_text(11, "Act at once");
        });
        work.at_most(&[
            (Op::SetWindowPos, 1),
            (Op::SetWindowPosRedundant, 0),
            (Op::LayoutVisit, 4),
        ]);
        for position in [18, 40_000, 99_000, i32::MAX, 50_123, 0, 70_000, 33_000] {
            let (at, page) = host.surface_mut().scroll_for_tests(position).unwrap();
            assert_in_place(&host, at, page, &format!("scrolled to {position}"));
        }
        // A change while scrolled far down places what it changed exactly.
        let last = 10 + 2 * (n - 1);
        let (_, page) = host.surface_mut().scroll_for_tests(i32::MAX).unwrap();
        host.apply(|c| {
            c.set_text(last + 1, "Act at the end");
        })
        .at_most(&[(Op::SetWindowPos, 1), (Op::SetWindowPosRedundant, 0)]);
        let (at, _) = host.surface_mut().scroll_for_tests(i32::MAX).unwrap();
        assert_in_place(&host, at, page, "changed at the bottom");
        // Removing the first rows pulls every control up.
        host.apply(|c| {
            for i in 0..200 {
                c.remove(10 + 2 * i);
            }
        });
        let (at, page) = host.surface_mut().scroll_for_tests(at).unwrap();
        assert_in_place(&host, at, page, "after removing rows");
        // A full arrange agrees and moves nothing.
        host.arrange().at_most(&[(Op::SetWindowPos, 0)]);
    }

    // data-1 / data-3: one cell change re-read and re-scanned the whole
    // collection. Measured with the bench's 100k-row list: collection-scan
    // 500,006 and list-read 200,002 for one changed row, and a grid's
    // uia-snapshot grew with its rows (512 at 128 rows, 4096 at 1024).
    // Now a cell change reads its row, scans nothing and copies one cell
    // into the grid's automation table, at every size.
    #[test]
    fn one_cell_change_does_constant_collection_work() {
        let ops = [Op::ListRead, Op::CollectionScan, Op::UiaSnapshot];
        let columns = 3;
        // A list of n rows beside a grid of n / 4, up to the grid's limit.
        let measure = |n: usize| {
            let (mut list, mut grid) = (Report::default(), Report::default());
            let grid_rows = (n / 4).min(1024);
            let mut host = mount(|c, ids| {
                list = report(c, ids, "ui-list-view", n, columns);
                grid = report(c, ids, "ui-data-grid", grid_rows, columns);
            });
            host.apply(|c| {
                c.set_text(list.texts[n / 2][1], "Changed")
                    .set_text(grid.texts[grid_rows / 2][1], "Changed");
            })
        };
        let works: BTreeMap<usize, Work> = [1000, 2000, 4000]
            .into_iter()
            .map(|n| (n, measure(n)))
            .collect();
        for op in ops {
            crate::oracle::scale::assert_scales(
                &format!("one cell change: {}", op.name()),
                1000,
                crate::oracle::scale::CONSTANT,
                |n| works[&n].get(op),
            );
        }
        // A 10k-row list and a full grid: two rows read, one cell copied.
        let work = measure(10_000);
        work.at_most(&[
            (Op::ListRead, 2 * columns as u64),
            (Op::CollectionScan, 0),
            (Op::UiaSnapshot, 1),
            (Op::ListSetText, 2),
            (Op::ListInsert, 0),
            (Op::ListDelete, 0),
        ]);
    }

    /// One mounted row of a random report: its element, key, cell and
    /// text elements, texts and feedback.
    #[derive(Clone)]
    struct ModelRow {
        id: u32,
        key: String,
        cells: Vec<u32>,
        texts: Vec<u32>,
        values: Vec<&'static str>,
        feedback: Vec<&'static str>,
    }

    /// Add a report row before `before` (0 for the end).
    fn add_row(c: &mut Commands, ids: &mut Ids, parent: u32, before: u32, row: &mut ModelRow) {
        let grid_row = row.key.is_empty();
        let (row_tag, cell_tag) = if grid_row {
            ("ui-grid-row", "ui-grid-cell")
        } else {
            ("ui-list-row", "ui-list-cell")
        };
        row.id = ids.next();
        c.element(row.id, parent, before, row_tag);
        if !grid_row {
            c.attr(row.id, "list-key", Some(&row.key));
        }
        row.cells.clear();
        row.texts.clear();
        for (column, value) in row.values.iter().enumerate() {
            let cell = ids.next();
            c.element(cell, row.id, 0, cell_tag).attr(
                cell,
                "list-key",
                Some(&format!("c{column}")),
            );
            if grid_row {
                c.listen(cell, 7, "grid-commit");
                if !row.feedback[column].is_empty() {
                    c.attr(cell, "feedback", Some(row.feedback[column]));
                }
            }
            let text = ids.next();
            c.text(text, cell, 0, value);
            row.cells.push(cell);
            row.texts.push(text);
        }
    }

    // data-1: batches that edit cells, keys and feedback in place and
    // insert, remove and move a few rows read only the rows they touch,
    // and leave the same native rows, selection and grid automation table
    // as a fresh mount of the same report.
    #[test]
    fn random_row_edits_match_a_fresh_mount() {
        let columns = 3;
        for tag in ["ui-list-view", "ui-data-grid"] {
            let grid = tag == "ui-data-grid";
            let mut random = Random(0x2F7B_1C3D_5E6F_7A8B);
            let mut list = Report::default();
            let mut ids = Ids::default();
            let mut host = mount(|c, more| {
                list = report(c, more, tag, 0, columns);
                ids = Ids(more.0 + 100_000);
            });
            let hwnd = host.handle(list.id);
            let key = host.tree.key(list.id).unwrap();
            let mut rows: Vec<ModelRow> = Vec::new();
            let mut next_key = 0;
            let fresh_row = |random: &mut Random, next_key: &mut usize| {
                *next_key += 1;
                ModelRow {
                    id: 0,
                    key: if grid {
                        String::new()
                    } else {
                        format!("r{next_key}")
                    },
                    cells: Vec::new(),
                    texts: Vec::new(),
                    values: (0..columns)
                        .map(|_| TEXTS[random.below(TEXTS.len())])
                        .collect(),
                    feedback: (0..columns)
                        .map(|_| ["", "", "Too long"][random.below(3)])
                        .collect(),
                }
            };
            let mut selected: Option<String> = None;
            for step in 0..240 {
                let mut in_place = true;
                let work = host.apply(|c| {
                    if step == 0 {
                        for _ in 0..10 {
                            let mut row = fresh_row(&mut random, &mut next_key);
                            add_row(c, &mut ids, list.id, 0, &mut row);
                            rows.push(row);
                        }
                        in_place = false;
                    }
                    for _ in 0..1 + random.below(3) {
                        let operation = random.below(8);
                        if rows.is_empty() && operation >= 1 {
                            continue;
                        }
                        match operation {
                            0 => {
                                let at = random.below(rows.len() + 1);
                                let before = rows.get(at).map_or(0, |row| row.id);
                                let mut row = fresh_row(&mut random, &mut next_key);
                                add_row(c, &mut ids, list.id, before, &mut row);
                                rows.insert(at, row);
                                in_place = false;
                            }
                            1 => {
                                let row = rows.remove(random.below(rows.len()));
                                c.remove(row.id);
                                in_place = false;
                            }
                            2 => {
                                let row = rows.remove(random.below(rows.len()));
                                let at = random.below(rows.len() + 1);
                                c.move_before(row.id, rows.get(at).map_or(0, |row| row.id));
                                rows.insert(at, row);
                                in_place = false;
                            }
                            3 if !grid => {
                                next_key += 1;
                                let row = random.below(rows.len());
                                rows[row].key = format!("r{next_key}");
                                c.attr(rows[row].id, "list-key", Some(&rows[row].key));
                            }
                            3 | 4 if grid => {
                                let at = random.below(rows.len());
                                let row = &mut rows[at];
                                let column = random.below(columns);
                                row.feedback[column] = ["", "Invalid", "Too long"][random.below(3)];
                                let value = Some(row.feedback[column]).filter(|f| !f.is_empty());
                                c.attr(row.cells[column], "feedback", value);
                            }
                            5 if !grid => {
                                selected = (random.below(3) != 0)
                                    .then(|| rows[random.below(rows.len())].key.clone());
                                c.attr(list.id, "selected", selected.as_deref());
                            }
                            _ => {
                                let at = random.below(rows.len());
                                let row = &mut rows[at];
                                let column = random.below(columns);
                                row.values[column] = TEXTS[random.below(TEXTS.len())];
                                c.set_text(row.texts[column], row.values[column]);
                            }
                        }
                    }
                });
                if in_place {
                    // At most three rows, each read once.
                    assert!(
                        work.get(Op::ListRead) <= 3 * columns as u64,
                        "{tag} step {step}: {work}"
                    );
                    assert_eq!(work.get(Op::CollectionScan), 0, "{tag} step {step}");
                }
                if selected
                    .as_ref()
                    .is_some_and(|key| !rows.iter().any(|row| row.key == *key))
                {
                    selected = None;
                }
                let expected: Vec<Vec<String>> = rows
                    .iter()
                    .map(|row| row.values.iter().map(|text| (*text).to_owned()).collect())
                    .collect();
                let native = native_rows(hwnd, columns);
                assert_eq!(native, expected, "{tag} step {step}");
                if grid {
                    let (_, mounted) = host.surface_mut().grid_mut(key).unwrap();
                    mounted
                        .check_automation()
                        .unwrap_or_else(|error| panic!("{tag} step {step}: {error}"));
                } else {
                    let selection = selected
                        .as_ref()
                        .and_then(|key| rows.iter().position(|row| row.key == *key))
                        .map_or(-1, |index| index as isize);
                    assert_eq!(native_selection(hwnd), selection, "{tag} step {step}");
                }
                if step % 20 == 19 {
                    let mut fresh_list = Report::default();
                    let fresh = mount(|c, more| {
                        fresh_list = report(c, more, tag, 0, columns);
                        for row in &rows {
                            add_row(c, more, fresh_list.id, 0, &mut row.clone());
                        }
                        if !grid {
                            c.attr(fresh_list.id, "selected", selected.as_deref());
                        }
                    });
                    let fresh_hwnd = fresh.handle(fresh_list.id);
                    assert_eq!(
                        native_rows(fresh_hwnd, columns),
                        native,
                        "{tag} step {step}"
                    );
                    // A grid keeps its active cell; a fresh one starts at
                    // the first row.
                    if !grid {
                        assert_eq!(
                            native_selection(fresh_hwnd),
                            native_selection(hwnd),
                            "{tag} step {step}"
                        );
                    }
                }
            }
        }
    }

    /// One node of a random tree: its element, key, label, parent key and
    /// expansion.
    #[derive(Clone)]
    struct ModelNode {
        id: u32,
        key: String,
        label: String,
        parent: Option<String>,
        expanded: bool,
    }

    fn add_node(c: &mut Commands, ids: &mut Ids, owner: u32, before: u32, node: &mut ModelNode) {
        node.id = ids.next();
        let parent = node
            .parent
            .as_ref()
            .map_or(String::new(), |key| format!("1{key}"));
        c.element(node.id, owner, before, "ui-tree-node")
            .attr(node.id, "key", Some(&node.key))
            .attr(node.id, "label", Some(&node.label))
            .attr(node.id, "parent", Some(&parent))
            .attr(
                node.id,
                "expanded",
                Some(if node.expanded { "true" } else { "false" }),
            );
    }

    // data-8: batches that relabel, expand and collapse nodes in place,
    // and insert, remove, move and reparent a few, leave the same native
    // tree as a fresh mount. The in-place batches read only the nodes
    // they touch.
    #[test]
    fn random_tree_edits_match_a_fresh_mount() {
        let mut random = Random(0x7C15_9E37_79B9_4A7F);
        let mut owner = 0;
        let mut ids = Ids::default();
        let mut host = mount(|c, more| {
            owner = tree(c, more, 0).0;
            ids = Ids(more.0 + 100_000);
        });
        let hwnd = host.handle(owner);
        let mut nodes: Vec<ModelNode> = Vec::new();
        let mut next_key = 0;
        let mut selected: Option<String> = None;
        for step in 0..200 {
            let mut in_place = step > 0;
            let work = host.apply(|c| {
                if step == 0 {
                    for _ in 0..12 {
                        next_key += 1;
                        let parent = (!nodes.is_empty() && random.below(3) != 0)
                            .then(|| nodes[random.below(nodes.len())].key.clone());
                        let mut node = ModelNode {
                            id: 0,
                            key: format!("n{next_key}"),
                            label: format!("Node {next_key}"),
                            parent,
                            expanded: random.below(2) == 0,
                        };
                        add_node(c, &mut ids, owner, 0, &mut node);
                        nodes.push(node);
                    }
                }
                for _ in 0..1 + random.below(3) {
                    if nodes.is_empty() {
                        break;
                    }
                    let at = random.below(nodes.len());
                    match random.below(9) {
                        0 => {
                            next_key += 1;
                            let parent = (random.below(3) != 0)
                                .then(|| nodes[random.below(nodes.len())].key.clone());
                            let mut node = ModelNode {
                                id: 0,
                                key: format!("n{next_key}"),
                                label: format!("New {next_key}"),
                                parent,
                                expanded: random.below(2) == 0,
                            };
                            let before = nodes.get(at).map_or(0, |node| node.id);
                            add_node(c, &mut ids, owner, before, &mut node);
                            nodes.insert(at, node);
                            in_place = false;
                        }
                        1 => {
                            // Only a leaf can go without orphaning a child.
                            let key = nodes[at].key.clone();
                            if !nodes.iter().any(|node| node.parent.as_ref() == Some(&key)) {
                                c.remove(nodes.remove(at).id);
                                in_place = false;
                            }
                        }
                        2 => {
                            let node = nodes.remove(at);
                            let to = random.below(nodes.len() + 1);
                            c.move_before(node.id, nodes.get(to).map_or(0, |node| node.id));
                            nodes.insert(to, node);
                            in_place = false;
                        }
                        3 => {
                            // Reparent onto a node outside its own subtree.
                            let key = nodes[at].key.clone();
                            let target = nodes[random.below(nodes.len())].key.clone();
                            let mut inside = false;
                            let mut candidate = Some(target.clone());
                            while let Some(ancestor) = candidate {
                                if ancestor == key {
                                    inside = true;
                                    break;
                                }
                                candidate = nodes
                                    .iter()
                                    .find(|node| node.key == ancestor)
                                    .and_then(|node| node.parent.clone());
                            }
                            let parent = (random.below(3) != 0 && !inside).then_some(target);
                            nodes[at].parent = parent.clone();
                            let value = parent.map_or(String::new(), |key| format!("1{key}"));
                            c.attr(nodes[at].id, "parent", Some(&value));
                            in_place = false;
                        }
                        4 | 5 => {
                            let node = &mut nodes[at];
                            node.expanded = !node.expanded;
                            let value = if node.expanded { "true" } else { "false" };
                            c.attr(node.id, "expanded", Some(value));
                        }
                        6 => {
                            selected = (random.below(3) != 0).then(|| nodes[at].key.clone());
                            c.attr(owner, "selected", selected.as_deref());
                        }
                        _ => {
                            let node = &mut nodes[at];
                            node.label = format!("Renamed {step} {}", random.below(5));
                            c.attr(node.id, "label", Some(&node.label));
                        }
                    }
                }
            });
            if in_place {
                assert!(work.get(Op::TreeRead) <= 3, "step {step}: {work}");
                assert_eq!(work.get(Op::CollectionScan), 0, "step {step}: {work}");
            }
            let native = native_tree(hwnd);
            let mut fresh_owner = 0;
            let fresh = mount(|c, more| {
                fresh_owner = tree(c, more, 0).0;
                for node in &nodes {
                    add_node(c, more, fresh_owner, 0, &mut node.clone());
                }
                c.attr(fresh_owner, "selected", selected.as_deref());
            });
            assert_eq!(
                native,
                native_tree(fresh.handle(fresh_owner)),
                "step {step}"
            );
            assert_eq!(native.0.len(), nodes.len(), "step {step}");
        }
    }

    // data-7: batches that relabel and rekey options in place, and
    // insert, remove and move a few, leave the same native options and
    // selection as a fresh mount, reading only the options they touch.
    #[test]
    fn random_option_edits_match_a_fresh_mount() {
        let labels = ["Alpha", "Beta", "", "Ã‰tÃ©", "Option"];
        for tag in ["ui-list-box", "ui-combo-box", "ui-tabs"] {
            let mut random = Random(0x1B87_3593_9E37_79B9);
            let mut owner = (0, Vec::new());
            let mut ids = Ids::default();
            let mut host = mount(|c, more| {
                owner = choices(c, more, tag, 8);
                ids = Ids(more.0 + 100_000);
            });
            let hwnd = host.handle(owner.0);
            // (element, key, label), as `choices` mounted them.
            let mut options: Vec<(u32, String, String)> = (owner.1.iter().enumerate())
                .map(|(index, &id)| (id, format!("k{index}"), format!("Option {index}")))
                .collect();
            let mut next_key = 100;
            let mut selected = Some("k0".to_owned());
            for step in 0..200 {
                let mut in_place = true;
                let work = host.apply(|c| {
                    for _ in 0..1 + random.below(3) {
                        let at = random.below(options.len());
                        match random.below(7) {
                            0 => {
                                next_key += 1;
                                let id = ids.next();
                                let key = format!("k{next_key}");
                                let label = labels[random.below(labels.len())];
                                let before = options[at].0;
                                c.element(id, owner.0, before, "ui-choice")
                                    .attr(id, "key", Some(&key))
                                    .attr(id, "label", Some(label));
                                options.insert(at, (id, key, label.to_owned()));
                                in_place = false;
                            }
                            1 if options.len() > 1 => {
                                c.remove(options.remove(at).0);
                                in_place = false;
                            }
                            2 => {
                                let option = options.remove(at);
                                let to = random.below(options.len() + 1);
                                c.move_before(option.0, options.get(to).map_or(0, |o| o.0));
                                options.insert(to, option);
                                in_place = false;
                            }
                            3 => {
                                next_key += 1;
                                options[at].1 = format!("k{next_key}");
                                c.attr(options[at].0, "key", Some(&options[at].1));
                            }
                            4 => {
                                selected = Some(options[random.below(options.len())].1.clone());
                                c.attr(owner.0, "selected", selected.as_deref());
                            }
                            _ => {
                                options[at].2 = labels[random.below(labels.len())].to_owned();
                                c.attr(options[at].0, "label", Some(&options[at].2));
                            }
                        }
                    }
                    // A tab strip needs a selected key from its tabs.
                    if tag == "ui-tabs"
                        && !selected
                            .as_ref()
                            .is_some_and(|key| options.iter().any(|o| o.1 == *key))
                    {
                        selected = Some(options[0].1.clone());
                        c.attr(owner.0, "selected", selected.as_deref());
                    }
                });
                if in_place {
                    assert!(work.get(Op::ChoiceRead) <= 3, "{tag} step {step}: {work}");
                    assert_eq!(work.get(Op::CollectionScan), 0, "{tag} step {step}");
                }
                let expected: Vec<String> = options.iter().map(|o| o.2.clone()).collect();
                let selection = selected
                    .as_ref()
                    .and_then(|key| options.iter().position(|o| o.1 == *key))
                    .map_or(-1, |index| index as isize);
                let native = native_choices(hwnd, tag);
                assert_eq!(native, (expected, selection), "{tag} step {step}");
                if step % 20 == 0 {
                    let mut fresh_owner = 0;
                    let fresh = mount(|c, more| {
                        let id = more.next();
                        c.element(id, STACK, 0, tag)
                            .attr(id, "label", Some("Pick"))
                            .attr(id, "selected", selected.as_deref());
                        for (_, key, label) in &options {
                            let node = more.next();
                            c.element(node, id, 0, "ui-choice")
                                .attr(node, "key", Some(key.as_str()))
                                .attr(node, "label", Some(label.as_str()));
                        }
                        if tag == "ui-tabs" {
                            let panel = more.next();
                            c.element(panel, id, 0, "ui-tab-panel");
                        }
                        fresh_owner = id;
                    });
                    assert_eq!(
                        native_choices(fresh.handle(fresh_owner), tag),
                        native,
                        "{tag} step {step}"
                    );
                }
            }
        }
    }
}
