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
    let (id, cells) = row_ids(row);
    c.element(id, LIST, before, "ui-list-row")
        .attr(id, "list-key", Some(&format!("r{row}")));
    for (column, (cell, text)) in cells.into_iter().enumerate() {
        c.element(cell, id, 0, "ui-list-cell")
            .attr(cell, "list-key", Some(&format!("c{column}")))
            .text(text, cell, 0, &format!("Item {row} {column}"));
    }
}

fn buttons(c: &mut Commands) {
    for id in BUTTONS {
        c.element(id, STACK, 0, "ui-button")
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
pub(super) fn assert_painted(host: &TestHost) {
    host.pump();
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
// through its move, repaints its new frame once when it resumes.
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
    work.at_most(&[(Op::Erase, 0), (Op::NcPaint, 1), (Op::RedrawBulk, 0)]);
    let list = host.handle(LIST) as usize;
    let framed = host.touched(Op::NcPaint);
    assert!(
        framed.iter().all(|&hwnd| hwnd == list),
        "{framed:?}: {work}"
    );
    if pixels {
        assert_painted(&host);
    }
}

// Removing panels destroys their windows and moves the controls below.
// Each destroy and move erased the parent synchronously. Measured before
// deferring: erase=16 for 200 panels. A few hide first with deferred
// erasing; many suspend the window's painting and redraw it once.
#[test]
fn bulk_removal_defers_painting() {
    for (removed, bulk) in [(10, 0), (200, 1)] {
        removal(removed, bulk, false);
    }
}

// What the deferred paints, the hides and the suspended redraw leave on
// screen must equal a fresh repaint. Screen pixels need a visible,
// foreground, unobscured window on an interactive desktop, so it is
// ignored unless asked for, like `scrolled_pixels_match_a_full_repaint`.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn bulk_syncs_paint_like_a_fresh_repaint() {
    list_growth(true);
    for (removed, bulk) in [(10, 0), (200, 1)] {
        removal(removed, bulk, true);
    }
}

fn removal(removed: u32, bulk: u64, pixels: bool) {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{GetFocus, SetFocus};
    const PANELS: u32 = 2_000;
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack");
        for panel in 0..220 {
            let id = PANELS + panel * 4;
            c.element(id, STACK, 0, "ui-panel")
                .element(id + 1, id, 0, "ui-button")
                .text(id + 2, id + 1, 0, &format!("Panel {panel}"));
        }
        buttons(c);
    });
    host.resync();
    show(&host, pixels);
    host.repaint();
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
    work.at_most(&[(Op::Erase, 0), (Op::NcPaint, 0)]);
    assert_eq!(work.get(Op::RedrawBulk), bulk);
    // SAFETY: Read this thread's focus.
    assert_eq!(unsafe { GetFocus() }, focused, "the focus stays put");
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
            c.element(id, STACK, 0, "ui-button")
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
// placed, window-pos takes 2-8 ms, and the list paints at most once, as
// it resumes (wall times vary with load; the paint counts do not).
#[test]
fn bulk_list_edit_and_resize_defer_painting() {
    list_edit_and_resize(false);
}

// What the held list and its move leave on screen must equal a fresh
// repaint.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn bulk_list_edit_and_resize_paints_like_a_fresh_repaint() {
    list_edit_and_resize(true);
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
/// sync but the list, once, when its painting resumes after it is placed:
/// a list view resuming painting updates what it invalidated while
/// suspended at once (`RDW_UPDATENOW`), frame and scroll bars included.
fn quiet(host: &mut TestHost, name: &str, list: HWND, edit: impl FnOnce(&mut Commands)) {
    let paints = LIST_PAINTS.with(std::cell::Cell::get);
    let work = timed(host, name, edit);
    let painted = LIST_PAINTS.with(std::cell::Cell::get) - paints;
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!("{name}: the list painted {painted} times inside the sync");
    }
    assert!(
        painted <= 1,
        "{name}: the list painted {painted} times: {work}"
    );
    work.at_most(&[(Op::Erase, 0), (Op::NcPaint, 1), (Op::Paint, 0)]);
    let framed = host.touched(Op::NcPaint);
    assert!(
        framed.iter().all(|&hwnd| hwnd == list as usize),
        "{name}: {framed:?}: {work}"
    );
    if name.contains("cells") {
        assert_eq!(work.get(Op::SetRedraw), 2, "{name}: {work}");
    }
}

fn list_edit_and_resize(pixels: bool) {
    use windows_sys::Win32::UI::Controls::LVM_ENSUREVISIBLE;
    const ROWS_SHOWN: u32 = 1_500;
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .element(LIST, STACK, 0, "ui-list-view")
            .attr(LIST, "label", Some("Items"))
            .attr(LIST, "visible-rows", Some("20"));
        for column in 0..COLUMNS as u32 {
            let node = 500 + column * 2;
            c.element(node, LIST, 0, "ui-list-column")
                .attr(node, "list-key", Some(&format!("c{column}")))
                .text(node + 1, node, 0, &format!("Column {column}"));
        }
        for row in 0..ROWS_SHOWN {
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
        ROWS_SHOWN as usize - 1,
        0,
    );
    // SAFETY: The list is live on this thread; the subclass forwards
    // every message and goes with the window.
    unsafe {
        windows_sys::Win32::UI::Shell::SetWindowSubclass(list, Some(count_paints), 0x5041, 0);
    }
    host.repaint();
    let mut next = ROWS_SHOWN;
    for round in 0..3 {
        let before = host.rect(BUTTONS.start);
        quiet(&mut host, "resize to 30 rows", list, |c| {
            c.attr(LIST, "visible-rows", Some("30"));
        });
        assert_ne!(host.rect(BUTTONS.start), before, "the buttons should move");
        quiet(
            &mut host,
            "50 inserts, 400 cells, resize to 20 rows",
            list,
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
        quiet(&mut host, "50 inserts, 400 cells", list, |c| {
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
        if pixels {
            assert_painted(&host);
        }
    }
}
