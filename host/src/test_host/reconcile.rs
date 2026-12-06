//! Core reconciliation, layout, paint, z-order, and scroll budget tests.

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
    host.show();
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
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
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
    // SAFETY: `host.window()` is a live window owned by `TestHost`.
    let dpi = unsafe { windows_sys::Win32::UI::HiDpi::GetDpiForWindow(host.window()) }.max(96);
    let line = crate::layout::scale(dpi, 18);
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
// new position. Screen pixels need a visible, foreground, unobscured
// window on an interactive desktop, so it is ignored unless asked for.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn scrolled_pixels_match_a_full_repaint() {
    let mut host = TestHost::mount(LIGHT, |c| {
        column(c, 60);
        c.element(400, WINDOW, 0, "ui-status-bar")
            .attr(400, "text", Some("Ready"));
    });
    host.resync();
    host.show_in_front();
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

// Batch-inserting N controls into an existing stack scales linearly
// (verifies fast preorder sorting and DeferWindowPos batching).
#[test]
fn batch_mounting_controls_scales_linearly() {
    use crate::oracle::scale::{LINEAR, assert_scales};
    assert_scales("batch mount controls", 40, LINEAR, |n| {
        let mut host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-vstack");
        });
        host.resync();
        let work = host.apply(|c| {
            for i in 0..n as u32 {
                let id = 10 + 2 * i;
                c.element(id, 3, 0, "ui-text").text(id + 1, id, 0, "Row");
            }
        });
        assert_eq!(work.get(Op::SetWindowPosRedundant), 0, "{work}");
        work.get(Op::SetWindowPos)
    });
}

// Repeated window resizes re-arrange linearly with zero redundant moves.
#[test]
fn repeated_window_resizes_scale_linearly_without_redundant_moves() {
    use crate::oracle::scale::{LINEAR, assert_scales};
    use windows_sys::Win32::UI::WindowsAndMessaging::{SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOZORDER};
    assert_scales("window resize arrange", 40, LINEAR, |n| {
        let mut host = TestHost::mount(LIGHT, |c| column(c, n as u32));
        host.resync();
        let mut total = 0;
        for width in [420, 640, 320, 560] {
            crate::native::set_window_pos(
                host.window(),
                std::ptr::null_mut(),
                0,
                0,
                width,
                400,
                SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE,
            );
            let work = host.arrange();
            assert_eq!(work.get(Op::SetWindowPosRedundant), 0, "{work}");
            total += work.get(Op::SetWindowPos);
        }
        total
    });
}

#[test]
fn button_captions_escape_ampersands_and_picker_buttons_support_icons() {
    use crate::win32::window_text;
    use windows_sys::Win32::UI::Controls::{BCM_GETIMAGELIST, BUTTON_IMAGELIST};
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::IsWindowEnabled;
    use windows_sys::Win32::UI::WindowsAndMessaging::SendMessageW;

    let assets = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .join("examples")
        .join("starter")
        .join("assets");
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(3, CONTENT, 0, "ui-vstack");
    });
    host.surface_mut().set_assets(assets);
    host.apply(|c| {
        c.element(10, 3, 0, "ui-button")
            .attr(10, "emphasis", Some("subtle"))
            .text(11, 10, 0, "Formats & Leading Zeroes")
            .element(12, 3, 0, "ui-file-button")
            .attr(12, "emphasis", Some("accent"))
            .attr(12, "command-icon", Some("reading-list.ico"))
            .attr(12, "enabled", Some("false"))
            .text(13, 12, 0, "Open & Inspect")
            .element(14, 3, 0, "ui-folder-button")
            .attr(14, "emphasis", Some("subtle"))
            .attr(14, "command-icon", Some("reading-list.ico"))
            .text(15, 14, 0, "Choose & Scan")
            .element(16, 3, 0, "ui-checkbox")
            .attr(16, "title", Some("Trim & Normalize"))
            .element(17, 3, 0, "ui-toggle-switch")
            .attr(17, "title", Some("Auto & Live"))
            .element(18, 3, 0, "ui-aggregate-checkbox")
            .attr(18, "title", Some("Select & All"))
            .element(19, 3, 0, "ui-file-drop-target")
            .attr(19, "label", Some("Drop & Load"))
            .element(20, 3, 0, "ui-radio-group")
            .attr(20, "label", Some("Mode & Style"))
            .attr(20, "selected", Some("a"))
            .element(21, 20, 0, "ui-choice")
            .attr(21, "key", Some("a"))
            .attr(21, "label", Some("Fast & Simple"));
    });

    // Native BUTTON window text escapes `&` to `&&` so Win32/UIA render literal `&`.
    assert_eq!(window_text(host.handle(10)), "Formats && Leading Zeroes");
    assert_eq!(window_text(host.handle(12)), "Open && Inspect");
    assert_eq!(window_text(host.handle(14)), "Choose && Scan");
    assert_eq!(window_text(host.handle(16)), "Trim && Normalize");
    assert_eq!(window_text(host.handle(17)), "Auto && Live");
    assert_eq!(window_text(host.handle(18)), "Select && All");
    assert_eq!(window_text(host.handle(19)), "Drop && Load");
    assert_eq!(window_text(host.handle(20)), "Mode && Style");
    let radio = host.surface().radio_handles(host.tree.key(20).unwrap())[0];
    assert_eq!(window_text(radio), "Fast && Simple");

    // Spec helpers return the unescaped Roc captions.
    for (id, kind, expected) in [
        (10, "button", "Formats & Leading Zeroes"),
        (12, "file-button", "Open & Inspect"),
        (14, "folder-button", "Choose & Scan"),
        (16, "checkbox", "Trim & Normalize"),
        (17, "toggle-switch", "Auto & Live"),
        (18, "aggregate-checkbox", "Select & All"),
        (19, "file-drop-target", "Drop & Load"),
        (20, "radio-group", "Mode & Style"),
    ] {
        let key = host.tree.key(id).unwrap();
        assert_eq!(
            host.surface().spec_label(key, kind).as_deref(),
            Some(expected)
        );
        assert_eq!(host.surface().spec_text(key).unwrap(), expected);
    }

    // FileButton and FolderButton attach command icons and respect enabled state.
    for id in [12, 14] {
        let mut images = BUTTON_IMAGELIST::default();
        // SAFETY: Querying BCM_GETIMAGELIST on a live button HWND.
        unsafe {
            SendMessageW(
                host.handle(id),
                BCM_GETIMAGELIST,
                0,
                (&mut images as *mut BUTTON_IMAGELIST) as isize,
            );
        }
        assert_ne!(images.himl, 0, "button {id} should have an icon image list");
    }
    // SAFETY: IsWindowEnabled queries a live HWND.
    assert_eq!(unsafe { IsWindowEnabled(host.handle(12)) }, 0);
    assert_ne!(unsafe { IsWindowEnabled(host.handle(14)) }, 0);
}

#[test]
fn appearance_packaged_font_applies_to_controls_preserves_overrides_and_falls_back_safely() {
    use crate::native_snapshot::NativeSnapshot;
    use std::ffi::c_void;
    use windows_sys::Win32::Graphics::Gdi::{GetObjectW, HFONT, HGDIOBJ, LOGFONTW};
    use windows_sys::Win32::UI::WindowsAndMessaging::{SendMessageW, WM_GETFONT};

    const SANS: &[u8] = include_bytes!("../../tests/fixtures/fonts/IBMPlexSans-Bold.ttf");
    const MONO: &[u8] =
        include_bytes!("../../../examples/http/assets/fonts/IBMPlexMono-Regular.ttf");

    let face_of = |hwnd| -> String {
        // SAFETY: Querying WM_GETFONT + GetObjectW on a live HWND.
        unsafe {
            let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
            assert!(!font.is_null());
            let mut log = LOGFONTW::default();
            assert_ne!(
                GetObjectW(
                    font as HGDIOBJ,
                    std::mem::size_of::<LOGFONTW>() as i32,
                    (&mut log as *mut LOGFONTW).cast::<c_void>(),
                ),
                0
            );
            let len = log
                .lfFaceName
                .iter()
                .position(|&unit| unit == 0)
                .unwrap_or(log.lfFaceName.len());
            String::from_utf16_lossy(&log.lfFaceName[..len])
        }
    };

    let scratch = Scratch::new("app-font");
    let assets = scratch.path().to_owned();
    std::fs::write(assets.join("sans.ttf"), SANS).unwrap();
    std::fs::write(assets.join("mono.ttf"), MONO).unwrap();

    let build_controls = |c: &mut Commands| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .element(10, 3, 0, "ui-button")
            .text(11, 10, 0, "Apply")
            .element(12, 3, 0, "ui-file-button")
            .text(13, 12, 0, "Open")
            .element(14, 3, 0, "ui-folder-button")
            .text(15, 14, 0, "Folder")
            .element(16, 3, 0, "ui-text-field")
            .attr(16, "label", Some("Name"))
            .attr(16, "value", Some("Ada"))
            .element(17, 3, 0, "ui-checkbox")
            .attr(17, "title", Some("Enabled"))
            .element(18, 3, 0, "ui-list-box")
            .attr(18, "label", Some("List"))
            .attr(18, "selected", Some("k1"))
            .element(19, 18, 0, "ui-choice")
            .attr(19, "key", Some("k1"))
            .attr(19, "label", Some("One"))
            .element(20, 3, 0, "ui-combo-box")
            .attr(20, "label", Some("Combo"))
            .attr(20, "selected", Some("c1"))
            .element(21, 20, 0, "ui-choice")
            .attr(21, "key", Some("c1"))
            .attr(21, "label", Some("Alpha"))
            .element(22, 3, 0, "ui-radio-group")
            .attr(22, "label", Some("Choice"))
            .attr(22, "selected", Some("r1"))
            .element(23, 22, 0, "ui-choice")
            .attr(23, "key", Some("r1"))
            .attr(23, "label", Some("First"))
            .element(24, 3, 0, "ui-toolbar")
            .attr(24, "label", Some("Actions"))
            .element(25, 24, 0, "ui-toolbar-button")
            .attr(25, "command-key", Some("run"))
            .text(26, 25, 0, "Run")
            .element(30, 3, 0, "ui-text")
            .text(31, 30, 0, "Body text")
            .element(32, 3, 0, "ui-text")
            .attr(32, "text-style", Some("heading"))
            .text(33, 32, 0, "Heading text")
            .element(34, 3, 0, "ui-text")
            .attr(34, "text-style", Some("monospace"))
            .text(35, 34, 0, "Monospace text")
            .element(36, 3, 0, "ui-text")
            .attr(36, "font-asset", Some("mono.ttf"))
            .attr(36, "font-family", Some("IBM Plex Mono"))
            .attr(36, "font-face", Some("regular"))
            .text(37, 36, 0, "Override text");
    };

    let packaged = "light;system;system;system;packaged|bold|IBM Plex Sans|sans.ttf";

    let mut host = TestHost::mount(LIGHT, |_| {});
    host.surface_mut().set_assets(assets.clone());
    host.apply(build_controls);
    let system_face = face_of(host.handle(10));
    assert_ne!(system_face, "IBM Plex Sans");

    // Incrementally switch to the packaged appearance font.
    host.apply(|c| {
        c.attr(WINDOW, "appearance", Some(packaged));
    });

    for id in [10, 12, 14, 16, 17, 18, 20, 22, 24, 30, 32] {
        assert_eq!(
            face_of(host.handle(id)),
            "IBM Plex Sans",
            "control {id} should use the app packaged font"
        );
    }
    let radio = host.surface().radio_handles(host.tree.key(22).unwrap())[0];
    assert_eq!(face_of(radio), "IBM Plex Sans");
    assert_eq!(face_of(host.handle(34)), "Consolas");
    assert_eq!(face_of(host.handle(36)), "IBM Plex Mono");

    // Fresh reference mount with the same packaged font produces an identical NativeSnapshot.
    let mut reference = TestHost::reference(LIGHT, |_| {});
    reference.surface_mut().set_assets(assets.clone());
    reference.apply(|c| {
        c.attr(WINDOW, "appearance", Some(packaged));
        build_controls(c);
    });
    assert_eq!(
        NativeSnapshot::take(host.window(), host.surface(), &host.tree),
        NativeSnapshot::take(reference.window(), reference.surface(), &reference.tree)
    );

    // Invalid/missing packaged font falls back safely to the system font.
    host.apply(|c| {
        c.attr(
            WINDOW,
            "appearance",
            Some("light;system;system;system;packaged|regular|Missing|missing.ttf"),
        );
    });
    for id in [10, 16, 30, 32] {
        assert_eq!(face_of(host.handle(id)), system_face);
    }
    assert_eq!(face_of(host.handle(34)), "Consolas");
    assert_eq!(face_of(host.handle(36)), "IBM Plex Mono");

    // Switching back to SystemFont restores the system font cleanly.
    host.apply(|c| {
        c.attr(WINDOW, "appearance", Some(LIGHT));
    });
    assert_eq!(face_of(host.handle(10)), system_face);

    drop(host);
    drop(reference);
    scratch.remove();
}

#[test]
fn accessible_only_labels_reserve_zero_height_keep_name_and_match_fresh_mount() {
    use crate::native_snapshot::NativeSnapshot;

    crate::controls::grid::enable_for_tests();

    let build = |c: &mut Commands, visibility: &str| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .element(10, 3, 0, "ui-tabs")
            .attr(10, "label", Some("Workspace tabs"))
            .attr(10, "label-visibility", Some(visibility))
            .attr(10, "selected", Some("t0"))
            .element(11, 10, 0, "ui-choice")
            .attr(11, "key", Some("t0"))
            .attr(11, "label", Some("Home"))
            .element(12, 10, 0, "ui-tab-panel")
            .element(20, 3, 0, "ui-list-view")
            .attr(20, "label", Some("Recent files"))
            .attr(20, "label-visibility", Some(visibility))
            .element(21, 20, 0, "ui-list-column")
            .attr(21, "list-key", Some("c0"))
            .text(22, 21, 0, "Name")
            .element(30, 3, 0, "ui-tree-view")
            .attr(30, "label", Some("Project tree"))
            .attr(30, "label-visibility", Some(visibility))
            .element(31, 30, 0, "ui-tree-node")
            .attr(31, "key", Some("root"))
            .attr(31, "label", Some("Root"))
            .attr(31, "parent", Some(""))
            .element(40, 3, 0, "ui-data-grid")
            .attr(40, "label", Some("Metrics grid"))
            .attr(40, "label-visibility", Some(visibility))
            .element(41, 40, 0, "ui-list-column")
            .attr(41, "list-key", Some("m0"))
            .text(42, 41, 0, "Metric")
            .element(50, 3, 0, "ui-file-drop-target")
            .attr(50, "label", Some("Upload drop zone"))
            .attr(50, "label-visibility", Some(visibility))
            .element(51, 50, 0, "ui-text")
            .text(52, 51, 0, "Drop here");
    };

    let visible = TestHost::mount(LIGHT, |c| build(c, "visible"));
    let mut incremental = TestHost::mount(LIGHT, |c| build(c, "visible"));
    incremental.apply(|c| {
        for id in [10, 20, 30, 40, 50] {
            c.attr(id, "label-visibility", Some("accessible-only"));
        }
    });
    let fresh = TestHost::mount(LIGHT, |c| build(c, "accessible-only"));

    // Every separate-label control reserves zero label height when accessible-only,
    // while keeping spec_label (and UIA NativeName annotation) intact.
    for (id, kind, expected) in [
        (10, "tabs", "Workspace tabs"),
        (20, "list-view", "Recent files"),
        (30, "tree-view", "Project tree"),
        (40, "data-grid", "Metrics grid"),
        (50, "file-drop-target", "Upload drop zone"),
    ] {
        let key = fresh.tree.key(id).unwrap();
        assert_eq!(
            fresh.surface().spec_label(key, kind).as_deref(),
            Some(expected)
        );
        assert_eq!(
            incremental.surface().spec_label(key, kind).as_deref(),
            Some(expected)
        );
        let vis_place = visible
            .surface()
            .placements()
            .iter()
            .find(|p| p.key == visible.tree.key(id).unwrap())
            .unwrap();
        let hid_place = fresh
            .surface()
            .placements()
            .iter()
            .find(|p| p.key == key)
            .unwrap();
        assert_eq!(
            hid_place.label_height, 0,
            "control {kind} should reserve zero label height"
        );
        assert!(
            hid_place.height < vis_place.height,
            "control {kind} should be shorter when accessible-only ({} vs {})",
            hid_place.height,
            vis_place.height
        );
    }

    // Incremental transition visible -> accessible-only matches a fresh mount identically.
    let inc_snap = NativeSnapshot::take(
        incremental.window(),
        incremental.surface(),
        &incremental.tree,
    );
    let fresh_snap = NativeSnapshot::take(fresh.window(), fresh.surface(), &fresh.tree);
    let diffs = inc_snap.differences(&fresh_snap, &incremental.tree);
    assert!(
        diffs.is_empty(),
        "incremental vs fresh mismatch: {diffs:#?}"
    );
    assert_eq!(
        incremental.surface().placements(),
        fresh.surface().placements()
    );

    // Toggling back accessible-only -> visible matches a fresh visible mount identically.
    incremental.apply(|c| {
        for id in [10, 20, 30, 40, 50] {
            c.attr(id, "label-visibility", Some("visible"));
        }
    });
    let inc_vis = NativeSnapshot::take(
        incremental.window(),
        incremental.surface(),
        &incremental.tree,
    );
    let fresh_vis = NativeSnapshot::take(visible.window(), visible.surface(), &visible.tree);
    let diffs = inc_vis.differences(&fresh_vis, &incremental.tree);
    assert!(diffs.is_empty(), "toggle-back mismatch: {diffs:#?}");
    assert_eq!(
        incremental.surface().placements(),
        visible.surface().placements()
    );
}

#[test]
fn borderless_drop_target_has_zero_inset_and_matches_fresh_mount() {
    use crate::native_snapshot::NativeSnapshot;

    let build = |c: &mut Commands, style: &str| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .element(10, 3, 0, "ui-file-drop-target")
            .attr(10, "label", Some("Drop anywhere"))
            .attr(10, "drop-style", Some(style))
            .element(11, 10, 0, "ui-text")
            .text(12, 11, 0, "Content");
    };

    let mut incremental = TestHost::mount(LIGHT, |c| build(c, "drop-zone"));
    let fresh_borderless = TestHost::mount(LIGHT, |c| build(c, "borderless"));

    let drop_key = fresh_borderless.tree.key(10).unwrap();
    let child_key = fresh_borderless.tree.key(11).unwrap();
    let drop_place = fresh_borderless
        .surface()
        .placements()
        .iter()
        .find(|p| p.key == drop_key)
        .unwrap();
    let child_place = fresh_borderless
        .surface()
        .placements()
        .iter()
        .find(|p| p.key == child_key)
        .unwrap();
    assert_eq!(
        (
            drop_place.x,
            drop_place.y,
            drop_place.width,
            drop_place.height
        ),
        (
            child_place.x,
            child_place.y,
            child_place.width,
            child_place.height
        ),
        "borderless drop target must add zero inset and zero header"
    );

    incremental.apply(|c| {
        c.attr(10, "drop-style", Some("borderless"));
    });
    let inc_snap = NativeSnapshot::take(
        incremental.window(),
        incremental.surface(),
        &incremental.tree,
    );
    let fresh_snap = NativeSnapshot::take(
        fresh_borderless.window(),
        fresh_borderless.surface(),
        &fresh_borderless.tree,
    );
    let diffs = inc_snap.differences(&fresh_snap, &incremental.tree);
    assert!(
        diffs.is_empty(),
        "borderless incremental vs fresh mismatch: {diffs:#?}"
    );
    assert_eq!(
        incremental.surface().placements(),
        fresh_borderless.surface().placements()
    );
}

// Restyling a panel that holds a collection (such as a list view with
// hundreds of row/cell DOM nodes) must not walk into the collection's
// data children, which have no native HWNDs in `self.views`.
#[test]
fn panel_restyle_skips_collection_subtree_nodes() {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(10, CONTENT, 0, "ui-panel")
            .attr(10, "surface", Some("transparent"))
            .element(11, 10, 0, "ui-list-view")
            .attr(11, "label", Some("Rows"))
            .element(12, 11, 0, "ui-list-column")
            .attr(12, "list-key", Some("name"))
            .attr(12, "heading", Some("Name"));
        for row in 0..50u32 {
            let row_id = 100 + row * 3;
            c.element(row_id, 11, 0, "ui-list-row")
                .attr(row_id, "list-key", Some(&format!("r{row}")))
                .element(row_id + 1, row_id, 0, "ui-list-cell")
                .attr(row_id + 1, "list-key", Some("name"))
                .text(row_id + 2, row_id + 1, 0, &format!("Row {row}"));
        }
    });
    host.resync();
    let work = host.apply(|c| {
        c.attr(10, "surface", Some("elevated"));
    });
    work.at_most(&[(Op::StyleVisit, 4)]);
}

// Updating the status bar must not trigger a synchronous WM_PAINT inside the
// sync (`msctls_statusbar32` calls `UpdateWindow` inside `SB_SETTEXTW`).
#[test]
fn status_bar_update_defers_painting_out_of_sync() {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(10, WINDOW, 0, "ui-status-bar")
            .attr(10, "text", Some("Idle"))
            .element(11, 10, 0, "ui-status-part")
            .attr(11, "text", Some("0 items"))
            .attr(11, "width", Some("120"));
    });
    host.show();
    host.repaint();
    let work = host.apply(|c| {
        c.attr(10, "text", Some("Scanning 5/31..."))
            .attr(11, "text", Some("5 items"));
    });
    work.at_most(&[(Op::Paint, 0), (Op::SetRedraw, 0)]);
}

// Mounting a new ComboBox with >8 options suppresses per-item redraw during
// insertion (one off/on pair, resumed after arrange) and never paints inside
// the sync.
#[test]
fn mounting_large_combo_box_does_not_paint_inside_sync() {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(10, CONTENT, 0, "ui-vstack");
    });
    host.show();
    host.repaint();
    let work = host.apply(|c| {
        c.element(20, 10, 0, "ui-combo-box")
            .attr(20, "label", Some("Carrier"));
        for i in 0..20u32 {
            let opt = 100 + i;
            c.element(opt, 20, 0, "ui-choice")
                .attr(opt, "key", Some(&format!("c{i}")))
                .attr(opt, "label", Some(&format!("Carrier {i}")));
        }
    });
    work.at_most(&[(Op::Paint, 0), (Op::SetRedraw, 2)]);
}

// perf: mounting styled texts, icons, and non-text custom-painted controls
// sends at most one WM_SETFONT per text/icon (directly with its target font
// instead of default body font followed by an immediate style font) and zero
// WM_SETFONT calls for panels, dividers, progress bars, and unlabeled sliders.
#[test]
fn mounting_styled_text_icons_and_panels_avoids_redundant_set_font() {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(10, CONTENT, 0, "ui-vstack");
    });
    host.resync();
    let work = host.apply(|c| {
        c.element(20, 10, 0, "ui-panel")
            .attr(20, "surface", Some("elevated"))
            .element(21, 10, 0, "ui-divider")
            .element(22, 10, 0, "ui-progress-bar")
            .attr(22, "value", Some("50"))
            .attr(22, "label-visibility", Some("accessible-only"))
            .element(23, 10, 0, "ui-slider")
            .attr(23, "value", Some("25"))
            .element(30, 10, 0, "ui-text")
            .attr(30, "text-style", Some("heading"))
            .text(31, 30, 0, "Heading")
            .element(32, 10, 0, "ui-text")
            .attr(32, "text-style", Some("title"))
            .text(33, 32, 0, "Title")
            .element(34, 10, 0, "ui-text")
            .attr(34, "text-style", Some("caption"))
            .text(35, 34, 0, "Caption")
            .element(36, 10, 0, "ui-text")
            .attr(36, "text-style", Some("monospace"))
            .text(37, 36, 0, "Mono")
            .element(40, 10, 0, "ui-icon")
            .attr(40, "glyph", Some("check"))
            .attr(40, "size", Some("16"))
            .element(41, 10, 0, "ui-icon")
            .attr(41, "glyph", Some("info"))
            .attr(41, "size", Some("24"));
    });
    work.at_most(&[(Op::SetFont, 6)]);
}
