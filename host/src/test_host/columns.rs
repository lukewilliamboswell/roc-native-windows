//! Column widths of a large report list, set when a sync edits the list
//! and arrange shows it.

use super::*;
use crate::work::{Span, Spans};
use std::cell::Cell;
use std::time::Instant;
use windows_sys::Win32::UI::Controls::{LVM_GETCOLUMNWIDTH, LVM_SETCOLUMNWIDTH};

const LIGHT: &str = "light;0,120,215;system;system";
const STACK: u32 = 3;
const HOST_PANEL: u32 = 5;
const HIDER: u32 = 6;
const LIST: u32 = 10;
const COLUMNS: u32 = 10;
/// Columns sized to their content; the rest share the leftover width.
const AUTO: u32 = 7;
/// Wire ids of rows, cells and texts start here.
const ROWS: u32 = 1_000;

fn row_id(row: u32) -> u32 {
    ROWS + row * 32
}

fn text_id(row: u32, column: u32) -> u32 {
    row_id(row) + 2 + column * 2
}

fn add_row(c: &mut Commands, row: u32, before: u32) {
    let id = row_id(row);
    c.element(id, LIST, before, "ui-list-row")
        .attr(id, "list-key", Some(&format!("r{row}")));
    for column in 0..COLUMNS {
        let cell = text_id(row, column) - 1;
        c.element(cell, id, 0, "ui-list-cell")
            .attr(cell, "list-key", Some(&format!("c{column}")))
            .text(cell + 1, cell, 0, &format!("{row}"));
    }
}

thread_local! {
    /// `WM_PAINT`s and `LVM_SETCOLUMNWIDTH`s the list took, however they
    /// reached it.
    static PAINTS: Cell<u64> = const { Cell::new(0) };
    static COLUMN_SETS: Cell<u64> = const { Cell::new(0) };
}

/// Count the paints, including the synchronous ones a shown list view
/// sends itself from inside `LVM_SETCOLUMNWIDTH`, and the width sets.
unsafe extern "system" fn count(
    hwnd: HWND,
    message: u32,
    wparam: usize,
    lparam: isize,
    _: usize,
    _: usize,
) -> isize {
    use windows_sys::Win32::UI::Shell::DefSubclassProc;
    use windows_sys::Win32::UI::WindowsAndMessaging::WM_PAINT;
    let counter = match message {
        WM_PAINT => Some(&PAINTS),
        LVM_SETCOLUMNWIDTH => Some(&COLUMN_SETS),
        _ => None,
    };
    if let Some(counter) = counter {
        counter.with(|n| n.set(n.get() + 1));
    }
    // SAFETY: Forwards the message this subclass received.
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

fn widths(list: HWND) -> Vec<isize> {
    (0..COLUMNS as usize)
        .map(|column| crate::native::send(Op::ListRead, list, LVM_GETCOLUMNWIDTH, column, 0))
        .collect()
}

// budget sentry: three syncs that showed a list hidden in another tab and,
// in the same batch, inserted 50 rows and rewrote 350 cells spent 45-51 ms
// in column-width, most of their arrange. The list was hidden while the
// sync edited it, so the edit did not suspend its painting, and arrange
// showed it, at a new width, before setting the widths of its fill
// columns: a shown list view scrolls and synchronously repaints its rows
// inside every LVM_SETCOLUMNWIDTH (the observatory showed three sets
// 15 ms apart). Measured before, with 500 rows and 10 columns here:
// column-width spent 14-25 ms and the list painted 5 times inside the
// sync. Now the list's painting is held while its widths change and it
// paints once after the sync; column-width takes 0.2-0.3 ms (wall times
// vary with load; the paint counts do not).
#[test]
fn shown_list_sets_column_widths_without_painting() {
    column_widths(false);
}

// The widths set while the list was held must paint like a fresh repaint.
#[test]
#[ignore = "needs a visible, foreground, unobscured window on an interactive desktop"]
fn shown_list_column_widths_paint_like_a_fresh_repaint() {
    column_widths(true);
}

fn column_widths(pixels: bool) {
    const SHOWN: u32 = 500;
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .element(HOST_PANEL, STACK, 0, "ui-panel")
            .element(LIST, HOST_PANEL, 0, "ui-list-view")
            .attr(LIST, "label", Some("Items"))
            .attr(LIST, "visible-rows", Some("20"));
        for column in 0..COLUMNS {
            let node = 500 + column * 2;
            let width = if column < AUTO { "auto" } else { "fill" };
            c.element(node, LIST, 0, "ui-list-column")
                .attr(node, "list-key", Some(&format!("c{column}")))
                .attr(node, "list-width", Some(width))
                .text(node + 1, node, 0, &format!("C{column}"));
        }
        for row in 0..SHOWN {
            add_row(c, row, 0);
        }
    });
    host.resync();
    if pixels {
        host.show_in_front();
    } else {
        host.show();
    }
    let list = host.handle(LIST);
    // SAFETY: The list is live on this thread; the subclass forwards
    // every message and goes with the window.
    unsafe {
        windows_sys::Win32::UI::Shell::SetWindowSubclass(list, Some(count), 0x434f, 0);
    }
    let mut next = SHOWN;
    for round in 0..3 {
        // Hide the list by placing a first child ahead of it in the panel,
        // keeping its HWND mounted while layout hides it.
        let hider_id = HIDER + round as u32;
        host.apply(|c| {
            c.element(hider_id, HOST_PANEL, LIST, "ui-text");
        });
        host.pump();
        let before = widths(list);
        let (paints, sets) = (PAINTS.with(Cell::get), COLUMN_SETS.with(Cell::get));
        let spans = Spans::now();
        let start = Instant::now();
        // Show the list again at a new width and, in the same batch,
        // insert 50 rows and rewrite 350 cells, widening three of its
        // auto columns.
        let work = host.apply(|c| {
            c.remove(hider_id).attr(
                STACK,
                "padding",
                Some(&(20 * ((round + 1) % 2)).to_string()),
            );
            for _ in 0..50 {
                add_row(c, next, row_id(0));
                next += 1;
            }
            for row in 0..50 {
                for column in 0..AUTO {
                    let wide = if column < 3 { round + 2 } else { 0 };
                    c.set_text(text_id(row, column), &format!("{row}{}", "0".repeat(wide)));
                }
            }
        });
        let elapsed = start.elapsed();
        let spans = Spans::since(spans);
        let painted = PAINTS.with(Cell::get) - paints;
        let set = COLUMN_SETS.with(Cell::get) - sets;
        let after = widths(list);
        let changed = before.iter().zip(&after).filter(|(a, b)| a != b).count() as u64;
        if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
            eprintln!(
                "round {round}: {:.2} ms (arrange={}us column-width={}us), \
                 {set} column sets for {changed} changed widths, \
                 the list painted {painted} times inside the sync",
                elapsed.as_secs_f64() * 1000.0,
                spans.micros(Span::Arrange),
                spans.micros(Span::ColumnWidth),
            );
        }
        assert!(changed >= 3, "round {round}: {before:?} -> {after:?}");
        // Only changed widths are set; a fill column may be set twice,
        // while hidden at the width it had and once placed at its new one.
        assert!(
            set <= changed + u64::from(COLUMNS - AUTO),
            "round {round}: {set} column sets for {changed} changed: {work}"
        );
        assert_eq!(
            painted, 0,
            "round {round}: the list painted inside the sync: {work}"
        );
        // One suspension, resumed as the sync ends.
        work.at_most(&[(Op::SetRedraw, 2), (Op::Paint, 0)]);
        if pixels {
            super::bulk::assert_painted(&host);
        }
    }
}

// Regression test for Windows 11 DarkMode_ItemsView SysHeader32 bug: in Dark
// mode, every column header must paint its label text immediately after mount
// before any hover or click, never rendering as blank flat fills.
#[test]
fn dark_list_view_headers_paint_all_column_labels_before_hover_or_click() {
    use windows_sys::Win32::Foundation::{COLORREF, LPARAM, RECT};
    use windows_sys::Win32::Graphics::Gdi::{
        BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CreateCompatibleDC, CreateDIBSection, DIB_RGB_COLORS,
        DeleteDC, GetDC, ReleaseDC, SelectObject,
    };
    use windows_sys::Win32::UI::Controls::{HDM_GETITEMCOUNT, HDM_GETITEMRECT, LVM_GETHEADER};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        GetClientRect, PRF_CLIENT, SendMessageW, WM_PRINTCLIENT,
    };

    const DARK_SQUARE: &str = "dark;0,120,215;system;system;system;system;square";
    let host = TestHost::mount(DARK_SQUARE, |c| {
        c.element(STACK, CONTENT, 0, "ui-vstack")
            .attr(STACK, "padding", Some("12"))
            .element(LIST, STACK, 0, "ui-list-view")
            .attr(LIST, "label", Some("Holdings"))
            .attr(LIST, "visible-rows", Some("6"));
        let labels = ["Ticker", "Allocation", "Sharpe", "Max Drawdown"];
        for (idx, heading) in labels.iter().enumerate() {
            let node = 500 + (idx as u32) * 2;
            c.element(node, LIST, 0, "ui-list-column")
                .attr(node, "list-key", Some(&format!("col{idx}")))
                .attr(node, "list-width", Some("110"))
                .text(node + 1, node, 0, heading);
        }
        c.element(700, LIST, 0, "ui-list-row")
            .attr(700, "list-key", Some("r0"));
        for idx in 0..4u32 {
            let cell = 710 + idx * 2;
            c.element(cell, 700, 0, "ui-list-cell")
                .attr(cell, "list-key", Some(&format!("col{idx}")))
                .text(cell + 1, cell, 0, "10.0%");
        }
    });
    host.show();
    host.repaint();

    let list = host.handle(LIST);
    // SAFETY: `list` is a live SysListView32 on this UI thread.
    let header = unsafe { SendMessageW(list, LVM_GETHEADER, 0, 0) as HWND };
    assert!(!header.is_null(), "list view must have a SysHeader32");

    // SAFETY: `header` is live on this UI thread; DIB section is freed before return.
    unsafe {
        let mut client = RECT::default();
        GetClientRect(header, &mut client);
        let width = (client.right - client.left).max(1);
        let height = (client.bottom - client.top).max(1);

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
        let screen = GetDC(std::ptr::null_mut());
        let dc = CreateCompatibleDC(screen);
        let mut bits: *mut std::ffi::c_void = std::ptr::null_mut();
        let bitmap = CreateDIBSection(
            dc,
            &info,
            DIB_RGB_COLORS,
            &mut bits,
            std::ptr::null_mut(),
            0,
        );
        assert!(!bitmap.is_null() && !bits.is_null());
        let prev = SelectObject(dc, bitmap);

        SendMessageW(header, WM_PRINTCLIENT, dc as usize, PRF_CLIENT as isize);

        let pixels = std::slice::from_raw_parts(bits as *const u32, (width * height) as usize);
        let pixel_at = |x: i32, y: i32| -> COLORREF {
            let raw = pixels[(y as usize) * (width as usize) + (x as usize)];
            let [b, g, r, _] = raw.to_le_bytes();
            u32::from(r) | (u32::from(g) << 8) | (u32::from(b) << 16)
        };
        // Top-left interior pixel of column 0 is the flat header background fill.
        let flat_fill = pixel_at(2, 2);

        let count = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        assert_eq!(count, 4);
        for index in 0..count {
            let mut rect = RECT::default();
            assert_ne!(
                SendMessageW(
                    header,
                    HDM_GETITEMRECT,
                    index,
                    (&mut rect as *mut RECT) as LPARAM
                ),
                0
            );
            // Scan the interior text area (excluding vertical divider and bottom hairline).
            let x0 = (rect.left + 4).clamp(0, width - 1);
            let x1 = (rect.right - 4).clamp(x0, width);
            let y0 = (rect.top + 4).clamp(0, height - 1);
            let y1 = (rect.bottom - 4).clamp(y0, height);
            let mut bright_text_pixels = 0usize;
            for y in y0..y1 {
                for x in x0..x1 {
                    let px = pixel_at(x, y);
                    if px != flat_fill {
                        bright_text_pixels += 1;
                    }
                }
            }
            assert!(
                bright_text_pixels >= 12,
                "dark header column {index} ({},{},{},{}) had only {bright_text_pixels} non-fill pixels before hover/click",
                rect.left,
                rect.top,
                rect.right,
                rect.bottom
            );
        }

        SelectObject(dc, prev);
        crate::native::delete_object(bitmap);
        DeleteDC(dc);
        ReleaseDC(std::ptr::null_mut(), screen);
    }
}
