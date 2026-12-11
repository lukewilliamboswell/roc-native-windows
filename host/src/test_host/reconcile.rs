//! Core single-surface reconciliation, frame theme, status bar, and spec label tests.

use super::*;
use crate::work::Op;

const LIGHT: &str = "light;0,120,215;system;system;system;system;system;standard";

/// A single-surface column of `n` scene texts and buttons, in that rotation,
/// with wire ids from 10.
fn column(c: &mut Commands, n: u32) {
    c.element(3, CONTENT, 0, "prim-box")
        .attr(3, "layout-dir", Some("col"));
    for i in 0..n {
        let id = 10 + 2 * i;
        match i % 3 {
            0 => c
                .element(id, 3, 0, "prim-text")
                .attr(id, "layout-w", Some("100%"))
                .text(id + 1, id, 0, "Row"),
            1 => c
                .element(id, 3, 0, "prim-box")
                .attr(id, "spec-kind", Some("file-button"))
                .attr(id, "layout-w", Some("80"))
                .attr(id, "layout-h", Some("32"))
                .attr(id, "a11y-name", Some("Act")),
            _ => c
                .element(id, 3, 0, "prim-box")
                .attr(id, "spec-kind", Some("folder-button"))
                .attr(id, "layout-w", Some("96"))
                .attr(id, "layout-h", Some("32"))
                .attr(id, "a11y-name", Some("Folder A")),
        };
    }
}

// An unchanged re-sync writes nothing to any native window.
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

// A scheme switch is the one change that repaints the whole frame.
#[test]
fn scheme_switch_repaints_the_frame_once() {
    let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
    host.resync();
    let work = host.apply(|c| {
        c.attr(
            WINDOW,
            "appearance",
            Some("dark;0,120,215;system;system;system;system;system;standard"),
        );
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

#[test]
fn scheme_switch_invalidates_nothing_beyond_the_frame_redraw() {
    let mut host = TestHost::mount(LIGHT, |c| column(c, 30));
    host.resync();
    let work = host.apply(|c| {
        c.attr(
            WINDOW,
            "appearance",
            Some("dark;0,120,215;system;system;system;system;system;standard"),
        );
    });
    work.at_most(&[(Op::Invalidate, 0), (Op::InvalidateErase, 0)]);
}

// With an accent title bar, a hue tick writes only the changed caption colour.
#[test]
fn accent_caption_hue_writes_only_the_changed_colour() {
    let mut host = TestHost::mount(
        "light;0,120,215;system;accent;system;system;system;standard",
        |c| column(c, 3),
    );
    host.resync();
    let work = host.apply(|c| {
        c.attr(
            WINDOW,
            "appearance",
            Some("light;0,200,56;system;accent;system;system;system;standard"),
        );
    });
    work.at_most(&[(Op::DwmSet, 1), (Op::DwmSetRedundant, 0)]);
}

#[test]
fn scene_labels_preserve_literal_ampersands() {
    let host = TestHost::mount(LIGHT, |c| {
        c.element(3, CONTENT, 0, "prim-box")
            .attr(3, "layout-dir", Some("col"))
            .element(10, 3, 0, "prim-box")
            .attr(10, "spec-kind", Some("button"))
            .attr(10, "a11y-name", Some("Formats & Leading Zeroes"))
            .element(12, 3, 0, "prim-box")
            .attr(12, "spec-kind", Some("file-button"))
            .attr(12, "a11y-name", Some("Open & Inspect"))
            .element(14, 3, 0, "prim-box")
            .attr(14, "spec-kind", Some("folder-button"))
            .attr(14, "a11y-name", Some("Choose & Scan"))
            .element(16, 3, 0, "prim-box")
            .attr(16, "spec-kind", Some("checkbox"))
            .attr(16, "a11y-name", Some("Trim & Normalize"))
            .element(17, 3, 0, "prim-box")
            .attr(17, "spec-kind", Some("toggle-switch"))
            .attr(17, "a11y-name", Some("Auto & Live"))
            .element(19, 3, 0, "prim-box")
            .attr(19, "spec-kind", Some("file-drop-target"))
            .attr(19, "a11y-name", Some("Drop & Load"))
            .element(20, 3, 0, "prim-box")
            .attr(20, "spec-kind", Some("radio-group"))
            .attr(20, "a11y-name", Some("Mode & Style"))
            .attr(20, "spec-selected", Some("a"))
            .element(21, 20, 0, "prim-box")
            .attr(21, "spec-choice-key", Some("a"))
            .attr(21, "a11y-name", Some("Fast & Simple"));
    });

    for (id, kind, expected) in [
        (10, "button", "Formats & Leading Zeroes"),
        (12, "file-button", "Open & Inspect"),
        (14, "folder-button", "Choose & Scan"),
        (16, "checkbox", "Trim & Normalize"),
        (17, "toggle-switch", "Auto & Live"),
        (19, "file-drop-target", "Drop & Load"),
        (20, "radio-group", "Mode & Style"),
    ] {
        let key = host.tree.key(id).unwrap();
        assert_eq!(
            host.surface().spec_label(&host.tree, key, kind).as_deref(),
            Some(expected)
        );
        if matches!(id, 10 | 12 | 14 | 19) {
            assert_eq!(host.surface().spec_text(&host.tree, key).unwrap(), expected);
        }
    }
}

// Updating a single-surface Fluent status bar must not trigger synchronous
// Win32 WM_PAINT or WM_SETREDRAW calls inside the sync.
#[test]
fn status_bar_update_defers_painting_out_of_sync() {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(10, CONTENT, 0, "prim-box")
            .attr(10, "spec-kind", Some("status-bar"))
            .attr(10, "layout-dir", Some("row"))
            .element(11, 10, 0, "prim-box")
            .attr(11, "spec-kind", Some("status-part"))
            .attr(11, "spec-text", Some("Idle"))
            .element(12, 10, 0, "prim-box")
            .attr(12, "spec-kind", Some("status-part"))
            .attr(12, "spec-text", Some("0 items"));
    });
    host.show();
    host.repaint();
    let work = host.apply(|c| {
        c.attr(11, "spec-text", Some("Scanning 5/31..."))
            .attr(12, "spec-text", Some("5 items"));
    });
    work.at_most(&[(Op::Paint, 0), (Op::SetRedraw, 0)]);
}

// Mounting a Scene ComboBox with many options syncs O(N) option metadata with
// zero synchronous WM_PAINT or WM_SETREDRAW calls inside the sync.
#[test]
fn mounting_large_combo_box_does_not_paint_inside_sync() {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(10, CONTENT, 0, "prim-box")
            .attr(10, "layout-dir", Some("col"));
    });
    host.show();
    host.repaint();
    let work = host.apply(|c| {
        c.element(20, 10, 0, "prim-box")
            .attr(20, "spec-kind", Some("combo-box"))
            .attr(20, "a11y-role", Some("combo-box"))
            .attr(20, "a11y-name", Some("Carrier"));
        for i in 0..20u32 {
            let opt = 100 + i;
            c.element(opt, 20, 0, "ui-choice")
                .attr(opt, "key", Some(&format!("c{i}")))
                .attr(opt, "label", Some(&format!("Carrier {i}")));
        }
    });
    work.at_most(&[(Op::Paint, 0), (Op::SetRedraw, 0)]);
}
