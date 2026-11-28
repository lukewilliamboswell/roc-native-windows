//! Mount a wire tree in a real, hidden native window and measure the work
//! each batch does. Budget tests here assert how much native work a change
//! may cause. An `#[ignore]`d test is an open audit finding: its reason
//! names the finding and its comment records the work measured today.

use crate::display_preferences::DisplayPreferences;
use crate::view::Surface;
use crate::windows::SurfaceRegistry;
use crate::wire::{Key, ROOT, Tree};
use crate::wire_builder::Commands;
use crate::work::{self, Op, Work};
use std::collections::BTreeSet;
use windows_sys::Win32::Foundation::HWND;

/// The wire ids of the window declaration and its content root.
pub(crate) const WINDOW: u32 = 1;
pub(crate) const CONTENT: u32 = 2;

pub(crate) struct TestHost {
    pub(crate) tree: Tree,
    surfaces: SurfaceRegistry,
    trace: Vec<(Op, usize)>,
}

impl TestHost {
    /// Mount `build`'s content (children of `CONTENT`) in a window with this
    /// appearance, exactly as the first `App::apply` does.
    pub(crate) fn mount(appearance: &str, build: impl FnOnce(&mut Commands)) -> Self {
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
            self.surfaces.sync(&self.tree).unwrap();
        });
        self.finish(work)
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
        let manifest = crate::view::wide(concat!(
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

    // reconcile-4 / paint-5: an unchanged re-sync still walks the whole tree
    // three times. Measured with 30 controls (54 nodes): sync-visit=52
    // style-visit=52 layout-visit=32 arrange=1. Budget after dirty
    // tracking: no visits.
    #[test]
    #[ignore = "reconcile-4: every batch walks the whole tree (sync, style, layout)"]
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

    // reconcile-2: no measurement cache, so an unchanged arrange measures
    // every text again. Measured with 30 controls: measure-text=60.
    #[test]
    #[ignore = "reconcile-2: arrange re-measures every text with no cache"]
    fn unchanged_resync_measures_nothing() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        host.resync().at_most(&[(Op::MeasureText, 0)]);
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

    // paint-9 / paint-1: after the scheme switch redraws every child, each
    // recoloured control is invalidated again. Measured with 30 controls:
    // redraw-all=1 invalidate=20 invalidate-erase=30 set-theme=21
    // set-prop=82. Budget: the one frame redraw covers the controls.
    #[test]
    #[ignore = "paint-9: a scheme switch invalidates every control after redrawing all children"]
    fn scheme_switch_invalidates_nothing_beyond_the_frame_redraw() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
        host.resync();
        let work = host.apply(|c| {
            c.attr(WINDOW, "appearance", Some("dark;0,120,215;system;system"));
        });
        work.at_most(&[(Op::Invalidate, 0), (Op::InvalidateErase, 0)]);
    }

    // paint-9: with an accent title bar, a hue tick writes the caption and
    // text colours together although only the caption changed. Measured:
    // dwm-set=2 dwm-set-redundant=1.
    #[test]
    #[ignore = "paint-9: the frame rewrites an unchanged DWM text colour"]
    fn accent_caption_hue_writes_only_the_changed_colour() {
        let mut host = TestHost::mount("light;0,120,215;system;accent", |c| column(c, 3));
        host.resync();
        let work = host.apply(|c| {
            c.attr(WINDOW, "appearance", Some("light;0,200,56;system;accent"));
        });
        work.at_most(&[(Op::DwmSet, 1), (Op::DwmSetRedundant, 0)]);
    }

    // (d) Work as a function of node count. An unchanged re-sync's native
    // writes must not grow with n; its visits grow linearly (reconcile-4).
    #[test]
    fn resync_work_scales_linearly_with_node_count() {
        for n in [12, 24, 48, 96] {
            let mut host = TestHost::mount(LIGHT, |c| column(c, n));
            host.resync();
            let work = host.resync();
            let (nodes, controls) = (host.nodes(), u64::from(n));
            work.at_most(&[
                (Op::SetWindowPos, 0),
                (Op::SetProp, 0),
                (Op::Invalidate, 0),
                (Op::SyncVisit, nodes),
                (Op::StyleVisit, nodes),
                (Op::LayoutVisit, nodes),
                (Op::MeasureText, 2 * controls),
                (Op::Arrange, 1),
            ]);
        }
    }

    // reconcile-1: each hstack measures every child with a full layout and
    // then lays it out again, so layout visits double per nesting level.
    // Measured (depth, nodes, layout-visit, measure-text) for one re-sync:
    // (1, 7, 5, 7) (2, 11, 13, 21) (3, 15, 29, 49) (4, 19, 61, 105)
    // (5, 23, 125, 217) (6, 27, 253, 441) (7, 31, 509, 889)
    // (8, 35, 1021, 1785): layout-visit = 2^(d+2) - 3. Budget: at most one
    // layout visit and one measurement per node.
    #[test]
    #[ignore = "reconcile-1: hstack layout is exponential in nesting depth"]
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
        for &(_, nodes, layout, measure) in &series {
            assert!(
                layout <= nodes && measure <= nodes,
                "(depth, nodes, layout-visit, measure-text): {series:?}"
            );
        }
    }

    // reconcile-3: scrolling one line re-runs the whole layout and moves
    // every control. Measured with 60 controls: layout-visit=62
    // measure-text=120 set-window-pos=60 set-scroll-info=1. Budget: no
    // layout, at most one move (a scrolled container) or one
    // ScrollWindowEx.
    #[test]
    #[ignore = "reconcile-3: a scroll re-lays out and moves every control"]
    fn scrolling_one_line_moves_nothing_per_control() {
        let mut host = TestHost::mount(LIGHT, |c| column(c, 60));
        host.resync();
        let work = host.scroll_line();
        work.at_most(&[(Op::LayoutVisit, 0), (Op::SetWindowPos, 1)]);
    }

    #[test]
    fn arrange_work_scales_linearly_with_node_count() {
        // The scroll test's measured cost, as a ratchet: one layout visit
        // per node and one move per control until reconcile-3 is fixed.
        for n in [20, 40, 80] {
            let mut host = TestHost::mount(LIGHT, |c| column(c, n));
            host.resync();
            let work = host.scroll_line();
            work.at_most(&[
                (Op::LayoutVisit, u64::from(n) + 3),
                (Op::SetWindowPos, u64::from(n)),
                (Op::Invalidate, 0),
                (Op::SetProp, 0),
            ]);
        }
    }
}
