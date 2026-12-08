//! Large syncs in a shown window: a burst of structure changes must not
//! erase or paint synchronously inside the sync. Windows defers painting
//! to `WM_PAINT`, so the screen ends up the same as a fresh repaint.

use super::*;
use std::time::Instant;

const LIGHT: &str = "light;0,120,215;system;system";
const STACK: u32 = 3;
const LIST: u32 = 10;
const COLUMNS: usize = 4;
/// Buttons below the list, which a growing list moves.
const BUTTONS: std::ops::Range<u32> = 20..30;
/// Wire ids of rows, cells and texts start here.
const ROWS: u32 = 1_000;

/// The wire ids of one list row: the row, then each cell and its text.
fn row_ids(row: u32) -> (u32, Vec<(u32, u32)>) {
    let base = ROWS + row * 10;
    let cells = (0..COLUMNS as u32)
        .map(|column| (base + 1 + column * 2, base + 2 + column * 2))
        .collect();
    (base, cells)
}

fn add_row(c: &mut Commands, row: u32, before: u32) {
    add_table_row(c, false, row, before);
}

/// Add a row to the list view, or to the data grid when `grid`, whose
/// rows have no keys of their own.
fn add_table_row(c: &mut Commands, grid: bool, row: u32, before: u32) {
    let (id, cells) = row_ids(row);
    if grid {
        c.element(id, LIST, before, "ui-grid-row");
    } else {
        c.element(id, LIST, before, "ui-list-row")
            .attr(id, "list-key", Some(&format!("r{row}")));
    }
    let cell_tag = if grid { "ui-grid-cell" } else { "ui-list-cell" };
    for (column, (cell, text)) in cells.into_iter().enumerate() {
        c.element(cell, id, 0, cell_tag)
            .attr(cell, "list-key", Some(&format!("c{column}")))
            .text(text, cell, 0, &format!("Item {row} {column}"));
    }
}

fn buttons(c: &mut Commands) {
    for id in BUTTONS {
        c.element(id, STACK, 0, "ui-file-button")
            .text(id + 100, id, 0, &format!("Action {id}"));
    }
}

/// Wall time of one batch and its spans, printed under
/// `ROC_HOST_TEST_REPORT`.
fn timed(host: &mut TestHost, name: &str, edit: impl FnOnce(&mut Commands)) -> Work {
    use crate::work::{Span, Spans};
    let spans = Spans::now();
    let start = Instant::now();
    let work = host.apply(edit);
    let elapsed = start.elapsed();
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        let spans = Spans::since(spans);
        let phases: Vec<String> = Span::ALL
            .iter()
            .filter(|&&span| spans.calls(span) > 0)
            .map(|&span| format!("{}={}us", span.name(), spans.micros(span)))
            .collect();
        eprintln!(
            "{name}: {:.2} ms ({})",
            elapsed.as_secs_f64() * 1000.0,
            phases.join(" ")
        );
    }
    work
}

/// Show the window, in front only when the test reads screen pixels: the
/// tests that don't must not take the foreground from the user.
fn show(host: &TestHost, pixels: bool) {
    if pixels {
        host.show_in_front();
    } else {
        host.show();
    }
}

/// Let the deferred paints run, then check the screen matches a repaint
/// from scratch: nothing the sync suspended or deferred is left stale.
///
/// A transition still running, such as a tab strip's selection bar
/// sliding to a new tab, is waited out first: the screen shows it part
/// way and a repaint after it shows where it settles, which is no stale
/// paint. `pump` lasts about as long as a transition, so one that starts
/// at the first paint after the sync is still a pixel short of its end.
pub(super) fn assert_painted(host: &TestHost) {
    host.pump();
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(2);
    while crate::theme::motion::any_animating() && std::time::Instant::now() < deadline {
        host.pump();
    }
    let painted = host.screen();
    host.repaint();
    let fresh = host.screen();
    let width = fresh.0 as usize;
    let differing: Vec<(usize, usize)> = painted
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
        "{} pixels differ within {bounds:?} from a fresh repaint of a {}x{} client",
        differing.len(),
        fresh.0,
        fresh.1
    );
}

// A list that grows by 50 rows, rewrites 100 cells and shows more rows
// moves every control below it. Each move without SWP_DEFERERASE sent
// WM_SYNCPAINT, which erased the parent and painted frames inside the
// sync. Measured before deferring: nc-paint=1. The list itself, held
// through its move, repainted its new frame as it resumed (nc-paint=1)
// until its hold deferred that paint too.
#[test]
fn bulk_list_growth_defers_painting() {
    list_growth(false);
}

fn list_growth(pixels: bool) {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .element(LIST, STACK, 0, "ui-list-view")
            .attr(LIST, "label", Some("Items"))
            .attr(LIST, "visible-rows", Some("4"));
        for column in 0..COLUMNS as u32 {
            let node = 500 + column * 2;
            c.element(node, LIST, 0, "ui-list-column")
                .attr(node, "list-key", Some(&format!("c{column}")))
                .text(node + 1, node, 0, &format!("Column {column}"));
        }
        for row in 0..40 {
            add_row(c, row, 0);
        }
        buttons(c);
    });
    host.resync();
    show(&host, pixels);
    host.repaint();
    let before = host.rect(BUTTONS.start);
    let work = timed(&mut host, "bulk list growth", |c| {
        c.attr(LIST, "visible-rows", Some("12"));
        for row in 40..90 {
            add_row(c, row, row_ids(0).0);
        }
        for row in 0..25 {
            for (_, text) in row_ids(row).1 {
                c.set_text(text, &format!("Changed {row} {text}"));
            }
        }
    });
    assert_ne!(host.rect(BUTTONS.start), before, "the buttons should move");
    work.at_most(&[
        (Op::Erase, 0),
        (Op::NcPaint, 0),
        (Op::Paint, 0),
        (Op::RedrawBulk, 0),
    ]);
    if pixels {
        assert_painted(&host);
    }
}

// Removing panels destroys their windows and moves the controls below.
// Each destroy and move erased the parent synchronously. Measured before
// deferring: erase=16 for 200 panels. Doomed controls now hide first in one
// DeferWindowPos(..., SWP_NOREDRAW) batch per parent without ever sending
// WM_SETREDRAW to the top-level window (which clears WS_VISIBLE, drops the
// taskbar button, and flashes the frame).
#[test]
fn bulk_removal_defers_painting() {
    for removed in [10, 32, 200] {
        removal(removed, false);
    }
}

// What the deferred paints and batched hides leave on screen must equal a
// fresh repaint. Screen pixels need a visible, foreground, unobscured
// window on an interactive desktop, so it is ignored unless asked for,
// like `scrolled_pixels_match_a_full_repaint`.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn bulk_syncs_paint_like_a_fresh_repaint() {
    list_growth(true);
    for removed in [10, 32, 200] {
        removal(removed, true);
    }
}

fn removal(removed: u32, pixels: bool) {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{GetFocus, SetFocus};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GWL_STYLE, GetWindowLongPtrW, IsWindowVisible, WS_OVERLAPPEDWINDOW, WS_VISIBLE,
    };
    const PANELS: u32 = 2_000;
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack");
        for panel in 0..220 {
            let id = PANELS + panel * 4;
            c.element(id, STACK, 0, "ui-panel")
                .element(id + 1, id, 0, "ui-file-button")
                .text(id + 2, id + 1, 0, &format!("Panel {panel}"));
        }
        buttons(c);
    });
    host.resync();
    show(&host, pixels);
    host.repaint();
    let window = host.window();
    // SAFETY: The top-level test window is live on this thread.
    let style = unsafe { GetWindowLongPtrW(window, GWL_STYLE) as u32 };
    assert_eq!(
        style & WS_OVERLAPPEDWINDOW,
        WS_OVERLAPPEDWINDOW,
        "test host must exercise a real WS_OVERLAPPEDWINDOW top-level window"
    );
    assert_ne!(style & WS_VISIBLE, 0);
    // SAFETY: The top-level test window is live on this thread.
    assert_ne!(unsafe { IsWindowVisible(window) }, 0);
    let focused = host.handle(BUTTONS.start);
    // Focus and activation belong to this thread's input queue, so this
    // works with the window in the background and a user clicking other
    // windows can't move it.
    // SAFETY: The button is live on this thread.
    unsafe { SetFocus(focused) };
    // SAFETY: Read this thread's focus.
    assert_eq!(unsafe { GetFocus() }, focused, "the button takes the focus");
    let before = host.rect(BUTTONS.start);
    let work = timed(&mut host, &format!("removing {removed} panels"), |c| {
        for panel in 0..removed {
            c.remove(PANELS + panel * 4);
        }
    });
    assert_ne!(host.rect(BUTTONS.start), before, "the buttons should move");
    work.at_most(&[
        (Op::Erase, 0),
        (Op::NcPaint, 0),
        (Op::Paint, 0),
        (Op::RedrawBulk, 0),
        (Op::RedrawAllChildren, 0),
    ]);
    assert!(
        !host.touched(Op::SetRedraw).contains(&(window as usize)),
        "WM_SETREDRAW must never touch the top-level window: {work}"
    );
    // SAFETY: Read this thread's focus and top-level visibility.
    unsafe {
        assert_eq!(GetFocus(), focused, "the focus stays put");
        assert_ne!(IsWindowVisible(window), 0, "top-level window stays visible");
        assert_ne!(
            GetWindowLongPtrW(window, GWL_STYLE) as u32 & WS_VISIBLE,
            0,
            "top-level window keeps WS_VISIBLE"
        );
    }
    if pixels {
        assert_painted(&host);
    }
}

/// A column of `ROWS_LONG` buttons, wire ids `LONG + 2 * row`.
const LONG: u32 = 5_000;
const ROWS_LONG: u32 = 400;

// Removing rows from a column scrolled to its bottom shortens the content,
// so the scroll position clamps and the rows above the removed ones move
// on screen by the same amount. Arrange treated a clamp as a change of
// every placement and moved each such control with SetWindowPos, about
// 0.2 ms each even with erasing deferred. Measured before, removing the
// last 5 of 400: set-window-pos=400, arrange ~90-110 ms. Now one
// ScrollWindowEx moves every row when fewer rows changed their place in
// the content than kept it, and only the changed rows move one by one:
// set-window-pos=5 (the hides), arrange ~2 ms.
#[test]
fn clamped_scroll_moves_only_the_changed_controls() {
    for (name, first) in CLAMPS {
        clamped_scroll(name, first, false);
    }
}

// What the clamp's scroll leaves on screen must equal a fresh repaint.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn clamped_scroll_paints_like_a_fresh_repaint() {
    for (name, first) in CLAMPS {
        clamped_scroll(name, first, true);
    }
}

/// Where to remove 5 rows: the end, the middle, and near the start.
const CLAMPS: [(&str, u32); 3] = [("last", ROWS_LONG - 5), ("middle", 200), ("early", 20)];

/// Remove 5 rows from `first` of a long column scrolled to its bottom.
/// The rows above keep their place in the content and the rows below
/// shift up, so either one scroll moves every row and the rows below move
/// back, or the rows above move: whichever are fewer, plus hiding the 5.
fn clamped_scroll(name: &str, first: u32, pixels: bool) {
    let below = ROWS_LONG - first - 5;
    let budget = u64::from(first.min(below)) + 5;
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack");
        for row in 0..ROWS_LONG {
            let id = LONG + 2 * row;
            c.element(id, STACK, 0, "ui-file-button")
                .text(id + 1, id, 0, &format!("Row {row}"));
        }
    });
    host.resync();
    show(&host, pixels);
    host.scroll_to(i32::MAX);
    host.repaint();
    let bottom = |host: &TestHost, row: u32| {
        let (_, top, _, height) = host.rect(LONG + 2 * row);
        top + height
    };
    let page_end = bottom(&host, ROWS_LONG - 1);
    let work = timed(
        &mut host,
        &format!("clamped scroll, removing 5 {name}"),
        |c| {
            for row in first..first + 5 {
                c.remove(LONG + 2 * row);
            }
        },
    );
    // Fewer rows below than above: one scroll moves them all.
    assert_eq!(
        work.get(Op::ScrollWindow),
        u64::from(below < first),
        "{work}"
    );
    work.at_most(&[(Op::SetWindowPos, budget), (Op::Erase, 0), (Op::NcPaint, 0)]);
    // The content still ends at the bottom of the page.
    let last = if first + 5 == ROWS_LONG {
        first - 1
    } else {
        ROWS_LONG - 1
    };
    assert_eq!(bottom(&host, last), page_end, "the last row ends the page");
    // Arranging from scratch agrees with every place the sync left.
    host.arrange().at_most(&[(Op::SetWindowPos, 0)]);
    if pixels {
        assert_painted(&host);
    }
}

// budget sentry: a sync that rewrote 400 cells and inserted 50 rows of a
// large list spent 58 ms in one SetWindowPos batch inside arrange. A list
// view resized while painting scrolls and repaints its visible rows inside
// SetWindowPos, and a bulk edit resumed the list's painting before arrange
// placed it, and its scroll to keep the top row then painted it again.
// Measured before, with 1,500 rows scrolled to the end: growing the list
// spent 24-87 ms in window-pos, and the first edit-and-resize painted the
// list 8 times inside the sync. Now the list stays held until it is
// placed, window-pos takes 2-8 ms, and the list painted at most once, as
// it resumed (wall times vary with load; the paint counts do not).
// Resuming, a list view scrolls, fits its scroll bars and updates itself,
// its frame and its header at once, and its header repaints inside
// LVM_SETCOLUMNWIDTH while the list is suspended: paint=3 nc-paint=1 in
// the first resize, paint=2 in the first edit that widens columns, and an
// uncounted erase and frame in every resume. The hold now defers each of
// those paints to WM_PAINT after the sync: paint=0 nc-paint=0.
#[test]
fn bulk_list_edit_and_resize_defer_painting() {
    list_edit_and_resize(false, false);
}

#[test]
fn bulk_grid_edit_and_resize_defer_painting() {
    list_edit_and_resize(true, false);
}

// What the held list and its move leave on screen after each sync, with
// the list focused and a row selected, must equal a fresh repaint.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn bulk_list_edit_and_resize_paints_like_a_fresh_repaint() {
    list_edit_and_resize(false, true);
}

#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn bulk_grid_edit_and_resize_paints_like_a_fresh_repaint() {
    list_edit_and_resize(true, true);
}

thread_local! {
    /// `WM_PAINT`s the list took, however they reached it.
    static LIST_PAINTS: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
}

/// Count every `WM_PAINT` the list handles, including the synchronous
/// ones `UpdateWindow` sends from inside a scroll or a move, which the
/// message pump's `paint` counter never sees.
unsafe extern "system" fn count_paints(
    hwnd: HWND,
    message: u32,
    wparam: usize,
    lparam: isize,
    _: usize,
    _: usize,
) -> isize {
    use windows_sys::Win32::UI::Shell::DefSubclassProc;
    use windows_sys::Win32::UI::WindowsAndMessaging::WM_PAINT;
    if message == WM_PAINT {
        LIST_PAINTS.with(|paints| paints.set(paints.get() + 1));
    }
    // SAFETY: Forwards the message this subclass received.
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

/// Run one batch and check that nothing erased or painted inside the
/// sync, the list included: a list view resuming painting updates what it
/// invalidated while suspended at once (`RDW_UPDATENOW`), frame, scroll
/// bars and header included, and its hold defers all of it to `WM_PAINT`.
/// With `pixels`, the screen after those paints must equal a fresh repaint.
fn quiet(host: &mut TestHost, name: &str, pixels: bool, edit: impl FnOnce(&mut Commands)) {
    use crate::work::sentry::{Finding, judge};
    let paints = LIST_PAINTS.with(std::cell::Cell::get);
    let work = timed(host, name, edit);
    let painted = LIST_PAINTS.with(std::cell::Cell::get) - paints;
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!("{name}: the list painted {painted} times inside the sync");
    }
    assert_eq!(
        painted, 0,
        "{name}: the list painted inside the sync: {work}"
    );
    work.at_most(&[(Op::Erase, 0), (Op::NcPaint, 0), (Op::Paint, 0)]);
    let findings = judge(&work, 1, 0, false);
    assert!(
        !findings
            .iter()
            .any(|finding| matches!(finding, Finding::PaintInSync(_))),
        "{name}: {findings:?}: {work}"
    );
    if pixels {
        assert_painted(host);
    }
    if name.contains("cells") {
        assert_eq!(work.get(Op::SetRedraw), 2, "{name}: {work}");
    }
}

fn list_edit_and_resize(grid: bool, pixels: bool) {
    use windows_sys::Win32::UI::Controls::LVM_ENSUREVISIBLE;
    // A data grid holds at most 1,024 rows, and three rounds add 300.
    let rows_shown: u32 = if grid { 700 } else { 1_500 };
    let add_row = |c: &mut Commands, row, before| add_table_row(c, grid, row, before);
    let tag = if grid {
        crate::controls::grid::enable_for_tests();
        "ui-data-grid"
    } else {
        "ui-list-view"
    };
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .element(LIST, STACK, 0, tag)
            .attr(LIST, "label", Some("Items"))
            .attr(LIST, "visible-rows", Some("20"));
        if !grid {
            // The last row, in view once scrolled to the end, so every
            // resume repaints a selection.
            c.attr(LIST, "selected", Some(&format!("r{}", rows_shown - 1)));
        }
        for column in 0..COLUMNS as u32 {
            let node = 500 + column * 2;
            c.element(node, LIST, 0, "ui-list-column")
                .attr(node, "list-key", Some(&format!("c{column}")))
                .text(node + 1, node, 0, &format!("Column {column}"));
        }
        for row in 0..rows_shown {
            add_row(c, row, 0);
        }
        buttons(c);
    });
    host.resync();
    show(&host, pixels);
    let list = host.handle(LIST);
    crate::native::send(
        Op::ListMessage,
        list,
        LVM_ENSUREVISIBLE,
        rows_shown as usize - 1,
        0,
    );
    // SAFETY: The list is live on this thread; the subclass forwards
    // every message and goes with the window. Focused, the list paints
    // its focus and selection as active.
    unsafe {
        windows_sys::Win32::UI::Shell::SetWindowSubclass(list, Some(count_paints), 0x5041, 0);
        windows_sys::Win32::UI::Input::KeyboardAndMouse::SetFocus(list);
    }
    host.repaint();
    let mut next = rows_shown;
    for round in 0..3 {
        let before = host.rect(BUTTONS.start);
        quiet(&mut host, "resize to 30 rows", pixels, |c| {
            c.attr(LIST, "visible-rows", Some("30"));
        });
        assert_ne!(host.rect(BUTTONS.start), before, "the buttons should move");
        quiet(
            &mut host,
            "50 inserts, 400 cells, resize to 20 rows",
            pixels,
            |c| {
                c.attr(LIST, "visible-rows", Some("20"));
                for _ in 0..50 {
                    add_row(c, next, row_ids(0).0);
                    next += 1;
                }
                for row in 0..100 {
                    for (_, text) in row_ids(row).1 {
                        c.set_text(text, &format!("Changed {round} {row} {text}"));
                    }
                }
            },
        );
        quiet(&mut host, "50 inserts, 400 cells", pixels, |c| {
            for _ in 0..50 {
                add_row(c, next, row_ids(0).0);
                next += 1;
            }
            for row in 100..200 {
                for (_, text) in row_ids(row).1 {
                    c.set_text(text, &format!("Again {round} {row} {text}"));
                }
            }
        });
    }
}

/// Wire ids of the tab strip and its page, whose content each tab
/// replaces.
const TABS: u32 = 40;
const TAB_PANEL: u32 = 43;

/// The wire id of tab `tab`'s page root; its rows follow it.
fn tab_page(tab: u32) -> u32 {
    10_000 + tab * 1_000
}

/// Form rows on tab `tab`'s page: few on the first and many (>= 32 controls)
/// on the second, exercising both small and bulk control teardown.
fn tab_rows(tab: u32) -> u32 {
    if tab == 0 { 6 } else { 24 }
}

/// One tab's page: a stack of form rows, each a caption, a labelled text
/// field, a checkbox and a button, as a settings page has.
fn tab_content(c: &mut Commands, tab: u32) {
    let page = tab_page(tab);
    c.element(page, TAB_PANEL, 0, "ui-vstack");
    for row in 0..tab_rows(tab) {
        let id = page + 1 + row * 8;
        c.element(id, page, 0, "ui-hstack")
            .element(id + 1, id, 0, "ui-text")
            .text(id + 2, id + 1, 0, &format!("Setting {tab}.{row}"))
            .element(id + 3, id, 0, "ui-date-picker")
            .attr(id + 3, "label", Some(&format!("Value {row}")))
            .attr(id + 3, "value", Some("2026-01-15"))
            .element(id + 4, id, 0, "ui-time-picker")
            .attr(id + 4, "value", Some("09:30"))
            .element(id + 5, id, 0, "ui-file-button")
            .text(id + 6, id + 5, 0, &format!("Apply {row}"));
    }
    // A list on the second page, filled in the sync that creates it and
    // shown by that sync's arrange.
    if tab == 1 {
        let list = page + 900;
        c.element(list, page, 0, "ui-list-view")
            .attr(list, "label", Some("Recent"))
            .attr(list, "visible-rows", Some("6"));
        for column in 0..2 {
            let node = list + 1 + column * 2;
            c.element(node, list, 0, "ui-list-column")
                .attr(node, "list-key", Some(&format!("c{column}")))
                .text(node + 1, node, 0, &format!("Column {column}"));
        }
        for row in 0..20 {
            let id = page + 600 + row * 5;
            c.element(id, list, 0, "ui-list-row")
                .attr(id, "list-key", Some(&format!("r{row}")));
            for column in 0..2 {
                let cell = id + 1 + column * 2;
                c.element(cell, id, 0, "ui-list-cell")
                    .attr(cell, "list-key", Some(&format!("c{column}")))
                    .text(cell + 1, cell, 0, &format!("Item {row} {column}"));
            }
        }
    }
}

// Switching tabs removes one page and mounts the next in one sync. The
// observatory saw a switch that mounted 129 controls take 86 ms, 51 ms of
// it in arrange showing them one SetWindowPos at a time: the batch asked
// DeferWindowPos to defer erasing, which it refuses, so every batch fell
// back to single moves, and each move erased synchronously where a
// shown list changed its frame. Styling also invalidated each new control
// once or twice before it was ever shown (invalidate=74
// invalidate-erase=129). Measured here before, debug build, leaving the
// short page: 88-90 ms, 50 ms in window-pos, erase=8 nc-paint=7
// invalidate=75 invalidate-erase=97; after: 61-66 ms, 22 ms in
// window-pos, erase=1 nc-paint=1 and one invalidation. The erase and
// frame were the new list's: shown by the move, it fitted its scroll bar
// inside it. Held hidden through arrange and shown after, with its
// columns fitted to the width it will have, it erases and frames
// nothing in the sync. The one invalidation left was its header's,
// styled while the list was hidden: the header's own WS_VISIBLE is set,
// so the check took it for shown. Checking its ancestors too, none.
// The tab strip also repainted itself inside TCM_SETCURSEL, a paint the
// counters missed while only the message loop counted WM_PAINT (paint=1
// once every handler counts). Held through the sync, it paints after,
// and its one invalidation, as its hold ends, is the switch's only one.
#[test]
fn tab_switch_mounts_without_painting_or_invalidating_hidden_controls() {
    tab_switch(false);
}

// What the batched moves, shows and hides leave on screen must equal a
// fresh repaint.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn tab_switch_paints_like_a_fresh_repaint() {
    tab_switch(true);
}

fn tab_switch(pixels: bool) {
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .element(TABS, STACK, 0, "ui-tabs")
            .attr(TABS, "label", Some("Sections"))
            .attr(TABS, "selected", Some("t0"));
        for tab in 0..2 {
            let choice = TABS + 1 + tab;
            c.element(choice, TABS, 0, "ui-choice")
                .attr(choice, "key", Some(&format!("t{tab}")))
                .attr(choice, "label", Some(&format!("Tab {tab}")));
        }
        c.element(TAB_PANEL, TABS, 0, "ui-tab-panel");
        tab_content(c, 0);
        buttons(c);
    });
    host.resync();
    show(&host, pixels);
    host.repaint();
    // Leaving the second tab destroys > 100 controls in one sync on a
    // visible top-level window. Doomed controls hide in a deferred batch
    // without touching WM_SETREDRAW or WS_VISIBLE on the top-level window.
    let window = host.window() as usize;
    for (from, to) in [(0, 1), (1, 0), (0, 1)] {
        let work = timed(&mut host, &format!("tab switch {from} to {to}"), |c| {
            c.attr(TABS, "selected", Some(&format!("t{to}")))
                .remove(tab_page(from));
            tab_content(c, to);
        });
        assert!(
            host.rect(BUTTONS.start).3 > 0,
            "the buttons below the page stay placed"
        );
        work.at_most(&[
            (Op::Erase, 0),
            (Op::NcPaint, 0),
            (Op::Paint, 0),
            (Op::RedrawBulk, 0),
            (Op::RedrawAllChildren, 0),
            (Op::Invalidate, 1),
            (Op::InvalidateErase, 0),
        ]);
        assert!(
            !host.touched(Op::SetRedraw).contains(&window),
            "tab switch must never send WM_SETREDRAW to the top-level window: {work}"
        );
        let tabs = host.handle(TABS) as usize;
        assert!(
            host.touched(Op::Invalidate)
                .iter()
                .all(|&hwnd| hwnd == tabs),
            "only the tab strip is invalidated: {work}"
        );
        if pixels {
            assert_painted(&host);
        }
    }
}

// Regression test for taskbar icon bounce & frame flash on tab switch:
// tearing down a heavy tab page (including a ui-data-grid with its sibling
// status label and >= 200 controls) on a visible WS_OVERLAPPEDWINDOW must
// keep WS_VISIBLE set throughout, never send WM_SETREDRAW to the top-level
// HWND, and defer all erasing/painting to WM_PAINT.
#[test]
fn heavy_tab_switch_with_data_grid_preserves_top_level_visibility() {
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GWL_STYLE, GetWindowLongPtrW, IsWindowVisible, WS_OVERLAPPEDWINDOW, WS_VISIBLE,
    };
    crate::controls::grid::enable_for_tests();
    const HEAVY_GRID: u32 = 30_000;
    fn build_heavy_page(c: &mut Commands, tab: u32) {
        let page = tab_page(tab);
        c.element(page, TAB_PANEL, 0, "ui-vstack");
        if tab == 1 {
            // 55 rows * 4 controls = 220 child HWNDs plus a data grid.
            for row in 0..55 {
                let id = page + 1 + row * 8;
                c.element(id, page, 0, "ui-hstack")
                    .element(id + 1, id, 0, "ui-text")
                    .text(id + 2, id + 1, 0, &format!("Field {row}"))
                    .element(id + 3, id, 0, "ui-date-picker")
                    .attr(id + 3, "label", Some(&format!("Input {row}")))
                    .attr(id + 3, "value", Some("2026-01-15"))
                    .element(id + 4, id, 0, "ui-file-button")
                    .text(id + 5, id + 4, 0, &format!("Go {row}"));
            }
            c.element(HEAVY_GRID, page, 0, "ui-data-grid")
                .attr(HEAVY_GRID, "label", Some("Data"))
                .attr(HEAVY_GRID, "visible-rows", Some("6"));
            for col in 0..2u32 {
                let col_id = HEAVY_GRID + 1 + col * 2;
                c.element(col_id, HEAVY_GRID, 0, "ui-list-column")
                    .attr(col_id, "list-key", Some(&format!("c{col}")))
                    .text(col_id + 1, col_id, 0, &format!("Col {col}"));
            }
            for row in 0..10u32 {
                let row_id = HEAVY_GRID + 100 + row * 5;
                c.element(row_id, HEAVY_GRID, 0, "ui-grid-row");
                for col in 0..2u32 {
                    let cell_id = row_id + 1 + col * 2;
                    c.element(cell_id, row_id, 0, "ui-grid-cell")
                        .attr(cell_id, "list-key", Some(&format!("c{col}")))
                        .text(cell_id + 1, cell_id, 0, &format!("Cell {row},{col}"));
                }
            }
        } else {
            for row in 0..8 {
                let id = page + 1 + row * 2;
                c.element(id, page, 0, "ui-text").text(
                    id + 1,
                    id,
                    0,
                    &format!("Overview line {row}"),
                );
            }
        }
    }

    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .element(TABS, STACK, 0, "ui-tabs")
            .attr(TABS, "label", Some("Workbench"))
            .attr(TABS, "selected", Some("t1"));
        for tab in 0..2 {
            let choice = TABS + 1 + tab;
            c.element(choice, TABS, 0, "ui-choice")
                .attr(choice, "key", Some(&format!("t{tab}")))
                .attr(choice, "label", Some(&format!("Tab {tab}")));
        }
        c.element(TAB_PANEL, TABS, 0, "ui-tab-panel");
        build_heavy_page(c, 1);
        buttons(c);
    });
    host.resync();
    host.show();
    host.repaint();

    let window = host.window();
    // SAFETY: The top-level test window is live on this thread.
    let style = unsafe { GetWindowLongPtrW(window, GWL_STYLE) as u32 };
    assert_eq!(style & WS_OVERLAPPEDWINDOW, WS_OVERLAPPEDWINDOW);
    assert_ne!(style & WS_VISIBLE, 0);
    // SAFETY: The top-level test window is live on this thread.
    assert_ne!(unsafe { IsWindowVisible(window) }, 0);

    for (from, to) in [(1, 0), (0, 1), (1, 0)] {
        let work = timed(
            &mut host,
            &format!("heavy tab switch {from} to {to}"),
            |c| {
                c.attr(TABS, "selected", Some(&format!("t{to}")))
                    .remove(tab_page(from));
                build_heavy_page(c, to);
            },
        );
        work.at_most(&[
            (Op::Erase, 0),
            (Op::NcPaint, 0),
            (Op::Paint, 0),
            (Op::RedrawBulk, 0),
            (Op::RedrawAllChildren, 0),
        ]);
        assert!(
            !host.touched(Op::SetRedraw).contains(&(window as usize)),
            "WM_SETREDRAW must never be sent to top-level HWND: {work}"
        );
        // SAFETY: The top-level test window is live on this thread.
        unsafe {
            assert_ne!(IsWindowVisible(window), 0);
            assert_ne!(GetWindowLongPtrW(window, GWL_STYLE) as u32 & WS_VISIBLE, 0);
        }
    }
}
