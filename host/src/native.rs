//! Counted wrappers for the Win32 calls that move, repaint, recolour or
//! allocate. `host/clippy.toml` forbids calling the raw functions anywhere
//! else, so every such call shows up in `crate::work`.
//!
//! While tracing (tests and spec runs), the wrappers also keep a shadow of
//! the last value each one wrote per HWND, to count writes that change
//! nothing.
#![allow(clippy::disallowed_methods)]

use crate::work::{self, Op, Span, count, touch, tracing};
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::ffi::c_void;
use std::ptr::null;
use windows_sys::Win32::Foundation::{
    COLORREF, HANDLE, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM,
};
use windows_sys::Win32::Graphics::Dwm::DwmSetWindowAttribute;
use windows_sys::Win32::Graphics::Gdi::{
    CombineRgn, CreateFontIndirectW, CreateRectRgn, CreateSolidBrush, DT_CALCRECT, DeleteObject,
    DrawTextW, GetTextExtentPoint32W, HBRUSH, HDC, HFONT, HGDIOBJ, HRGN, InvalidateRect, LOGFONTW,
    MapWindowPoints, OffsetRgn, RDW_ALLCHILDREN, RDW_ERASE, RDW_ERASENOW, RDW_FRAME,
    RDW_INVALIDATE, RDW_UPDATENOW, RGN_COPY, RGN_OR, RectInRegion, RedrawWindow, SetRectRgn,
};
use windows_sys::Win32::UI::Controls::SetScrollInfo;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::EnableWindow;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    BeginDeferWindowPos, DeferWindowPos, EndDeferWindowPos, GW_CHILD, GW_HWNDNEXT, GWL_EXSTYLE,
    GWL_STYLE, GetParent, GetWindow, GetWindowLongPtrW, GetWindowRect, SCROLLINFO, SW_ERASE,
    SW_HIDE, SW_INVALIDATE, SW_SCROLLCHILDREN, SWP_DEFERERASE, SWP_FRAMECHANGED, SWP_HIDEWINDOW,
    SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOREDRAW, SWP_NOSIZE, SWP_NOZORDER, SWP_SHOWWINDOW,
    ScrollWindowEx, SendMessageW, SetPropW, SetWindowPos, SetWindowTextW, ShowWindow, WM_SETFONT,
    WM_SETREDRAW, WS_EX_LAYERED, WS_VISIBLE,
};
use windows_sys::core::PCWSTR;

#[derive(Default)]
struct Shadow {
    position: Option<(usize, i32, i32, i32, i32, u32)>,
    text: Option<u64>,
    dwm: BTreeMap<u32, u32>,
}

thread_local! {
    static SHADOW: RefCell<BTreeMap<usize, Shadow>> = const { RefCell::new(BTreeMap::new()) };
    static INVALIDATED: RefCell<Vec<(usize, RECT)>> = const { RefCell::new(Vec::new()) };
    static FONT_EPOCH: std::cell::Cell<u64> = const { std::cell::Cell::new(0) };
    static COVERED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Run `f` with whole-window invalidations skipped when `covered`: the
/// caller has redrawn, or is about to redraw, the window and every child,
/// and no paint can run before that redraw does.
pub(crate) fn covered<R>(covered: bool, f: impl FnOnce() -> R) -> R {
    let outer = COVERED.with(|cell| cell.replace(covered));
    let result = f();
    COVERED.with(|cell| cell.set(outer));
    result
}

fn shadow(hwnd: HWND, update: impl FnOnce(&mut Shadow)) {
    if tracing() {
        SHADOW.with(|shadow| update(shadow.borrow_mut().entry(hwnd as usize).or_default()));
    }
}

/// Forget the shadow of a destroyed window, so a new window that reuses
/// its handle does not look redundant.
pub(crate) fn forget(hwnd: HWND) {
    if tracing() {
        SHADOW.with(|shadow| shadow.borrow_mut().remove(&(hwnd as usize)));
    }
}

/// Reset thread-local tracing shadow state between native unit tests.
#[cfg(test)]
pub(crate) fn clear_test_state() {
    SHADOW.with(|shadow| shadow.borrow_mut().clear());
    INVALIDATED.with(|rects| rects.borrow_mut().clear());
}

#[derive(Clone, Copy)]
pub(crate) struct WindowPosMove {
    pub(crate) hwnd: HWND,
    pub(crate) after: HWND,
    pub(crate) x: i32,
    pub(crate) y: i32,
    pub(crate) width: i32,
    pub(crate) height: i32,
    pub(crate) flags: u32,
}

fn record_window_pos(hwnd: HWND, after: HWND, x: i32, y: i32, width: i32, height: i32, flags: u32) {
    touch(Op::SetWindowPos, hwnd as usize);
    if flags & SWP_FRAMECHANGED != 0 {
        count(Op::FrameChanged);
    }
    shadow(hwnd, |shadow| {
        let next = Some((after as usize, x, y, width, height, flags));
        if shadow.position == next {
            count(Op::SetWindowPosRedundant);
        }
        shadow.position = next;
    });
}

pub(crate) fn set_window_pos(
    hwnd: HWND,
    after: HWND,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
    flags: u32,
) -> bool {
    let _span = work::span(Span::WindowPos);
    record_window_pos(hwnd, after, x, y, width, height, flags);
    let flags = unless_held(hwnd, flags);
    // SAFETY: The caller passes live HWNDs owned by this thread.
    unsafe { SetWindowPos(hwnd, after, x, y, width, height, flags) != 0 }
}

/// Apply multiple child window moves under the same parent in a single
/// `BeginDeferWindowPos`/`DeferWindowPos`/`EndDeferWindowPos` transaction,
/// falling back to direct `SetWindowPos` if Windows cannot build the HDWP.
///
/// `DeferWindowPos` refuses `SWP_DEFERERASE` with `ERROR_INVALID_PARAMETER`,
/// so a batch asking for it used to fail on its first move and fall back to
/// one `SetWindowPos` per window, each about three times the cost of its
/// share of a batch. A deferred move instead goes with `SWP_NOREDRAW`, and
/// one `RedrawWindow` afterwards invalidates and erases the places those
/// windows left and took, with their frames, for `WM_PAINT`: what
/// `SWP_DEFERERASE` leaves pending, with nothing painted inside the call.
pub(crate) fn apply_window_pos_batch(moves: &[WindowPosMove]) {
    if moves.is_empty() {
        return;
    }
    let _span = work::span(Span::WindowPos);
    let adjusted: Vec<WindowPosMove>;
    let moves = if HELD.with(|held| held.borrow().is_empty()) {
        moves
    } else {
        adjusted = moves
            .iter()
            .map(|m| WindowPosMove {
                flags: unless_held(m.hwnd, m.flags),
                ..*m
            })
            .collect();
        &adjusted
    };
    if moves.len() == 1 {
        let m = moves[0];
        set_window_pos(m.hwnd, m.after, m.x, m.y, m.width, m.height, m.flags);
        return;
    }
    for m in moves {
        record_window_pos(m.hwnd, m.after, m.x, m.y, m.width, m.height, m.flags);
    }
    // The places the deferred-erase moves leave and take, to invalidate.
    let mut parts = Vec::new();
    let mut redrawn = Vec::new();
    let batch: Vec<WindowPosMove> = moves
        .iter()
        .map(|m| {
            if m.flags & SWP_DEFERERASE == 0 {
                return *m;
            }
            if style_visible(m.hwnd) {
                parts.push(rect_in_parent(m.hwnd));
            }
            redrawn.push(m.hwnd);
            WindowPosMove {
                flags: m.flags & !SWP_DEFERERASE | SWP_NOREDRAW,
                ..*m
            }
        })
        .collect();
    if !defer(&batch) {
        for m in moves {
            // SAFETY: Live HWNDs on this thread.
            unsafe {
                SetWindowPos(m.hwnd, m.after, m.x, m.y, m.width, m.height, m.flags);
            }
        }
        return;
    }
    parts.extend(
        redrawn
            .into_iter()
            .filter(|&hwnd| style_visible(hwnd))
            .map(rect_in_parent),
    );
    // SAFETY: The windows share one live parent on this thread.
    let parent = unsafe { GetParent(moves[0].hwnd) };
    // A hidden parent, or one whose painting is suspended, paints nothing
    // now and everything when it shows or resumes. A window the app shows
    // but a spec keeps hidden counts as shown (shown_by_app).
    if !parts.is_empty() && !parent.is_null() && on_screen(parent) && !held(parent) {
        redraw_parts(
            parent,
            &parts,
            RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
        );
    }
}

/// Apply `moves` in one `DeferWindowPos` transaction, or say it failed. A
/// failed `DeferWindowPos` destroys the HDWP with every move deferred so
/// far, so none of them has happened.
fn defer(moves: &[WindowPosMove]) -> bool {
    // SAFETY: Caller guarantees every HWND in `moves` shares one live parent on this thread.
    let mut hdwp = unsafe { BeginDeferWindowPos(moves.len() as i32) };
    for m in moves {
        if hdwp.is_null() {
            return false;
        }
        // SAFETY: `hdwp` is valid and every HWND shares one live parent on this thread.
        hdwp =
            unsafe { DeferWindowPos(hdwp, m.hwnd, m.after, m.x, m.y, m.width, m.height, m.flags) };
    }
    // SAFETY: `hdwp` is a live handle returned by BeginDeferWindowPos/DeferWindowPos.
    !hdwp.is_null() && unsafe { EndDeferWindowPos(hdwp) } != 0
}

/// Hide the visible windows among `hwnds` without erasing or painting
/// inside the call. `ShowWindow(SW_HIDE)` erases the uncovered parent at
/// once (`WM_SYNCPAINT`); `SWP_HIDEWINDOW | SWP_DEFERERASE` leaves that to
/// the parent's next `WM_PAINT`. Siblings hide in one deferred batch. A
/// window that holds the focus keeps `ShowWindow`, which moves the focus
/// off it as before. Each hide counts as a `set-window-pos`.
pub(crate) fn hide(hwnds: &[HWND]) {
    use windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus;
    use windows_sys::Win32::UI::WindowsAndMessaging::IsChild;
    let _span = work::span(Span::Hide);
    // SAFETY: The caller passes windows owned by this thread; null and
    // destroyed handles read as hidden.
    let focus = unsafe { GetFocus() };
    let mut moves: Vec<(HWND, WindowPosMove)> = Vec::new();
    for &hwnd in hwnds {
        // A held window would show again when its painting resumes.
        release_redraw(hwnd);
        // SAFETY: As above.
        let visible = !hwnd.is_null()
            && unsafe { GetWindowLongPtrW(hwnd, GWL_STYLE) } as u32 & WS_VISIBLE != 0;
        if !visible {
            continue;
        }
        // SAFETY: As above.
        if !focus.is_null() && (focus == hwnd || unsafe { IsChild(hwnd, focus) } != 0) {
            touch(Op::SetWindowPos, hwnd as usize);
            shadow(hwnd, |shadow| shadow.position = None);
            // SAFETY: As above.
            unsafe { ShowWindow(hwnd, SW_HIDE) };
            continue;
        }
        moves.push((
            // SAFETY: As above.
            unsafe { GetParent(hwnd) },
            WindowPosMove {
                hwnd,
                after: std::ptr::null_mut(),
                x: 0,
                y: 0,
                width: 0,
                height: 0,
                flags: SWP_HIDEWINDOW
                    | SWP_NOMOVE
                    | SWP_NOSIZE
                    | SWP_NOZORDER
                    | SWP_NOACTIVATE
                    | SWP_DEFERERASE,
            },
        ));
    }
    moves.sort_by_key(|(parent, _)| *parent as usize);
    for siblings in moves.chunk_by(|a, b| a.0 == b.0) {
        let batch: Vec<WindowPosMove> = siblings.iter().map(|(_, m)| *m).collect();
        apply_window_pos_batch(&batch);
    }
}

/// Count every `WM_PAINT` that reaches `hwnd`'s own window procedure as a
/// `paint` (`work::paint`), however it was sent. A subclass added later
/// that paints the window itself opens its own scope.
pub(crate) fn count_paints(hwnd: HWND) {
    use windows_sys::Win32::UI::Shell::SetWindowSubclass;
    // SAFETY: The callback is static and the window belongs to this thread.
    unsafe { SetWindowSubclass(hwnd, Some(paint_counter), 0x5043, 0) };
}

unsafe extern "system" fn paint_counter(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass};
    use windows_sys::Win32::UI::WindowsAndMessaging::{WM_NCDESTROY, WM_PAINT};
    let _paint = (message == WM_PAINT).then(|| work::paint(hwnd as usize));
    // SAFETY: Windows calls this on the window's thread with its payloads.
    unsafe {
        if message == WM_NCDESTROY {
            RemoveWindowSubclass(hwnd, Some(paint_counter), id);
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

/// `WM_SETREDRAW`: stop or resume painting `hwnd` and its children. Off,
/// Windows also clears the window's `WS_VISIBLE` style, so only suspend a
/// visible window, and resume it before anything asks whether its
/// controls are visible.
pub(crate) fn set_redraw(hwnd: HWND, on: bool) {
    use windows_sys::Win32::UI::WindowsAndMessaging::WS_CHILD;
    // SAFETY: A live window on this thread; a destroyed one reads 0.
    if unsafe { GetWindowLongPtrW(hwnd, GWL_STYLE) } as u32 & WS_CHILD == 0 {
        TOP_LEVELS.with(|top| {
            let mut top = top.borrow_mut();
            top.suspended.retain(|&at| at != hwnd as usize);
            if !on {
                top.suspended.push(hwnd as usize);
            }
        });
    }
    send(Op::SetRedraw, hwnd, WM_SETREDRAW, usize::from(on), 0);
}

/// Top-level windows whose visibility the app and Windows disagree on.
#[derive(Default)]
struct TopLevels {
    /// Shown as far as the app knows, but kept hidden by whatever drives
    /// it: a spec, scenario or test host shows a window only to take
    /// pictures of it, so specs never take over the desktop.
    driven: Vec<usize>,
    /// Painting suspended (`WM_SETREDRAW`), which clears `WS_VISIBLE`.
    suspended: Vec<usize>,
}

thread_local! {
    static TOP_LEVELS: RefCell<TopLevels> = RefCell::new(TopLevels::default());
}

/// Record that the app shows top-level `hwnd`, or no longer has it, while
/// a driver keeps it hidden. Spec budgets then measure what the app does
/// for a shown window, not what a hidden one would skip: invalidation
/// (`invalidate`) and batched moves' repaints (`apply_window_pos_batch`)
/// treat it as shown.
pub(crate) fn shown_by_app(hwnd: HWND, shown: bool) {
    TOP_LEVELS.with(|top| {
        let mut top = top.borrow_mut();
        top.driven.retain(|&at| at != hwnd as usize);
        if shown {
            top.driven.push(hwnd as usize);
        }
    });
}

/// Whether top-level `hwnd` is shown: visible, or shown by the app while a
/// driver keeps it hidden, unless its painting is suspended.
fn top_level_shown(hwnd: HWND) -> bool {
    style_visible(hwnd)
        || TOP_LEVELS.with(|top| {
            let top = top.borrow();
            let at = hwnd as usize;
            top.driven.contains(&at) && !top.suspended.contains(&at)
        })
}
thread_local! {
    /// Windows whose painting is held until the outermost `RedrawHold`
    /// ends, each with its rectangle in its parent when held, or `None`
    /// for one held hidden to be shown when it resumes.
    static HELD: RefCell<Vec<(HWND, Option<RECT>)>> = const { RefCell::new(Vec::new()) };
    /// Windows whose paint messages are deferred for the current `RedrawHold`
    /// without suspending `WM_SETREDRAW` (such as a `ComboBox` that calls
    /// `UpdateWindow` inside `WM_SIZE`).
    static DEFERRED_IN_HOLD: RefCell<Vec<HWND>> = const { RefCell::new(Vec::new()) };
    /// Newly created hidden windows whose redraw was disabled (`WM_SETREDRAW(0)`)
    /// for bulk item insertion; re-enabled inside `defer_paints_during` once
    /// `arrange` has shown them.
    static HIDDEN_REDRAW_IN_HOLD: RefCell<Vec<HWND>> = const { RefCell::new(Vec::new()) };
    static HOLDS: std::cell::Cell<u32> = const { std::cell::Cell::new(0) };
}

/// While alive, `hold_redraw` can keep a control from painting until the
/// outermost hold ends, across a sync's edits and the arrange that places
/// the control. A list view resized while painting scrolls and repaints
/// its visible rows inside `SetWindowPos`, and one resuming painting
/// updates at once (`RDW_UPDATENOW`) whatever it invalidated while
/// suspended, so resuming it before arrange paints it twice inside the
/// sync, once at each size. Moving a held control costs no paint, and
/// whatever paint messages it and its children are still sent while held,
/// or as it resumes, are deferred (`defer_paints`). Resuming it after
/// invalidates it once, and its old place in the parent if it moved.
pub(crate) struct RedrawHold(());

impl RedrawHold {
    pub(crate) fn begin() -> Self {
        HOLDS.with(|holds| holds.set(holds.get() + 1));
        Self(())
    }
}

impl Drop for RedrawHold {
    fn drop(&mut self) {
        let outer = HOLDS.with(|holds| {
            holds.set(holds.get() - 1);
            holds.get() == 0
        });
        if outer {
            for (hwnd, was) in HELD.with(|held| std::mem::take(&mut *held.borrow_mut())) {
                resume(hwnd, was);
            }
            for hwnd in DEFERRED_IN_HOLD.with(|list| std::mem::take(&mut *list.borrow_mut())) {
                let flags = end_deferral(hwnd);
                if flags != 0 && on_screen(hwnd) && !COVERED.with(std::cell::Cell::get) {
                    redraw(hwnd, RDW_INVALIDATE | flags);
                }
            }
            for hwnd in HIDDEN_REDRAW_IN_HOLD.with(|list| std::mem::take(&mut *list.borrow_mut())) {
                // SAFETY: Destroyed windows read as not a window and are skipped.
                if unsafe { windows_sys::Win32::UI::WindowsAndMessaging::IsWindow(hwnd) } != 0
                    && style_visible(hwnd)
                {
                    defer_paints_during(hwnd, || set_redraw(hwnd, true));
                    invalidate(hwnd, false);
                }
            }
        }
    }
}

/// The rectangle of `hwnd` in its parent's client coordinates.
fn rect_in_parent(hwnd: HWND) -> RECT {
    use windows_sys::Win32::Graphics::Gdi::MapWindowPoints;
    use windows_sys::Win32::UI::WindowsAndMessaging::GetWindowRect;
    let mut rect = RECT::default();
    // SAFETY: Live windows on this thread; the rectangle is two points.
    unsafe {
        GetWindowRect(hwnd, &mut rect);
        MapWindowPoints(
            std::ptr::null_mut(),
            GetParent(hwnd),
            &mut rect as *mut RECT as *mut _,
            2,
        );
    }
    rect
}

fn style_visible(hwnd: HWND) -> bool {
    // SAFETY: A live window on this thread; a destroyed one reads 0.
    unsafe { GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & WS_VISIBLE != 0 }
}

/// Stop painting `hwnd` until the outermost `RedrawHold` ends, and say
/// whether a hold covers it: false with no hold open. A hidden window is
/// covered without suspending it, since `WM_SETREDRAW` would show it on
/// resume.
pub(crate) fn hold_redraw(hwnd: HWND) -> bool {
    if HOLDS.with(std::cell::Cell::get) == 0 {
        return false;
    }
    if held(hwnd) || !style_visible(hwnd) {
        return true;
    }
    let was = rect_in_parent(hwnd);
    set_redraw(hwnd, false);
    defer_paints(hwnd);
    HELD.with(|held| held.borrow_mut().push((hwnd, Some(was))));
    true
}

/// Suppress per-item redraw/recalculation on a hidden control (such as a newly
/// created `ComboBox` receiving hundreds of `CB_INSERTSTRING` items) during an
/// active `RedrawHold`, and re-enable `WM_SETREDRAW(true)` cleanly inside
/// `defer_paints_during` once `arrange` has shown it.
pub(crate) fn hold_redraw_hidden(hwnd: HWND) -> bool {
    if HOLDS.with(std::cell::Cell::get) == 0 || style_visible(hwnd) || held(hwnd) {
        return false;
    }
    let fresh = HIDDEN_REDRAW_IN_HOLD.with(|list| {
        let mut list = list.borrow_mut();
        if list.contains(&hwnd) {
            false
        } else {
            list.push(hwnd);
            true
        }
    });
    if fresh {
        set_redraw(hwnd, false);
    }
    true
}

/// A window inside a held one whose paint messages are deferred to
/// `WM_PAINT` after the hold, and which of them it was sent while held.
struct Deferred {
    hwnd: HWND,
    /// The held window it is, or is inside.
    held: HWND,
    /// `WM_ERASEBKGND` left the background unerased.
    erase: bool,
    /// `WM_NCPAINT` left the frame unpainted.
    frame: bool,
}

thread_local! {
    static DEFERRED: RefCell<Vec<Deferred>> = const { RefCell::new(Vec::new()) };
}

const DEFER_PAINTS: usize = 0x4446;

/// Leave every paint message `held` and its children are sent until the
/// hold ends unhandled, to be painted from `WM_PAINT` after the sync.
/// Suspending a window's painting does not stop all of them: a list
/// view's header repaints inside `LVM_SETCOLUMNWIDTH` while the list is
/// suspended, a tab control keeps `WS_VISIBLE` through `WM_SETREDRAW` and
/// repaints inside `TCM_SETCURSEL`, and a list view resuming after a
/// resize scrolls, fits its scroll bars and updates itself, its frame and
/// its header (`RDW_UPDATENOW`) inside `WM_SETREDRAW`. Unhandled, a
/// `WM_PAINT` leaves its update region invalid; `resume` invalidates
/// again what an unhandled `WM_ERASEBKGND` or `WM_NCPAINT` left.
fn defer_paints(held: HWND) {
    use windows_sys::Win32::UI::Shell::SetWindowSubclass;
    use windows_sys::Win32::UI::WindowsAndMessaging::EnumChildWindows;
    unsafe extern "system" fn add(hwnd: HWND, held: LPARAM) -> i32 {
        // One inside a window already held stays with that hold.
        let fresh = DEFERRED.with(|deferred| {
            let mut deferred = deferred.borrow_mut();
            let fresh = !deferred.iter().any(|at| at.hwnd == hwnd);
            if fresh {
                deferred.push(Deferred {
                    hwnd,
                    held: held as HWND,
                    erase: false,
                    frame: false,
                });
            }
            fresh
        });
        if fresh {
            // SAFETY: The callback is static and the window belongs to
            // this thread, as a child of one that does.
            unsafe { SetWindowSubclass(hwnd, Some(deferring), DEFER_PAINTS, 0) };
        }
        1
    }
    // SAFETY: A live window on this thread; the callback only records and
    // subclasses each child, and runs before the call returns.
    unsafe {
        add(held, held as LPARAM);
        EnumChildWindows(held, Some(add), held as LPARAM);
    }
}

unsafe extern "system" fn deferring(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass};
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        WM_ERASEBKGND, WM_NCDESTROY, WM_NCPAINT, WM_PAINT,
    };
    let mark = |erase: bool| {
        DEFERRED.with(|deferred| {
            if let Some(at) = deferred.borrow_mut().iter_mut().find(|at| at.hwnd == hwnd) {
                if erase {
                    at.erase = true;
                } else {
                    at.frame = true;
                }
            }
        });
    };
    match message {
        // Unhandled, it leaves the update region as it was.
        WM_PAINT => return 0,
        WM_ERASEBKGND => {
            mark(true);
            return 0;
        }
        WM_NCPAINT => {
            mark(false);
            return 0;
        }
        WM_NCDESTROY => {
            DEFERRED.with(|deferred| deferred.borrow_mut().retain(|at| at.hwnd != hwnd));
            // SAFETY: Removing this subclass from the window it is on.
            unsafe { RemoveWindowSubclass(hwnd, Some(deferring), id) };
        }
        _ => {}
    }
    // SAFETY: Windows calls this on the window's thread with its payloads.
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

/// Let `held` and its children paint again. A `WM_PAINT` left unhandled
/// is still pending, but a frame or background left unpainted is not:
/// each child's is invalidated again here, and the `RDW_` flags `held`
/// needs beyond its client are returned for `resume`.
fn end_deferral(held: HWND) -> u32 {
    use windows_sys::Win32::UI::Shell::RemoveWindowSubclass;
    let ended: Vec<Deferred> = DEFERRED.with(|deferred| {
        let mut deferred = deferred.borrow_mut();
        let (ended, kept) = std::mem::take(&mut *deferred)
            .into_iter()
            .partition(|at| at.held == held);
        *deferred = kept;
        ended
    });
    let mut own = 0;
    for at in ended {
        // SAFETY: A window subclassed by `defer_paints` and not destroyed,
        // which would have removed it from the list.
        unsafe { RemoveWindowSubclass(at.hwnd, Some(deferring), DEFER_PAINTS) };
        let flags = (if at.erase { RDW_ERASE } else { 0 }) | if at.frame { RDW_FRAME } else { 0 };
        if at.hwnd == held {
            own = flags;
        } else if flags != 0 {
            redraw(at.hwnd, RDW_INVALIDATE | flags);
        }
    }
    own
}

/// Defer synchronous paint messages on `hwnd` until the outermost `RedrawHold`
/// ends, without toggling `WM_SETREDRAW` or `WS_VISIBLE`. Used for controls
/// such as `ComboBox` that call `UpdateWindow` synchronously inside `WM_SIZE`.
pub(crate) fn defer_paint_in_hold(hwnd: HWND) {
    if hwnd.is_null() || HOLDS.with(std::cell::Cell::get) == 0 || held(hwnd) {
        return;
    }
    let fresh = DEFERRED_IN_HOLD.with(|list| {
        let mut list = list.borrow_mut();
        if list.contains(&hwnd) {
            false
        } else {
            list.push(hwnd);
            true
        }
    });
    if fresh {
        defer_paints(hwnd);
    }
}

/// Defer synchronous `WM_PAINT`, `WM_ERASEBKGND`, and `WM_NCPAINT` sent to
/// `hwnd` while `f` runs (for example `SB_SETTEXTW` / `SB_SETPARTS` on a
/// status bar, which call `UpdateWindow` synchronously). Unhandled `WM_PAINT`
/// leaves the update region dirty for the message loop after the sync; any
/// deferred erase or frame is re-invalidated when `f` returns.
pub(crate) fn defer_paints_during<R>(hwnd: HWND, f: impl FnOnce() -> R) -> R {
    use windows_sys::Win32::UI::Shell::{RemoveWindowSubclass, SetWindowSubclass};
    if hwnd.is_null() || !on_screen(hwnd) {
        return f();
    }
    let installed = DEFERRED.with(|deferred| {
        let mut deferred = deferred.borrow_mut();
        if deferred.iter().any(|at| at.hwnd == hwnd) {
            false
        } else {
            deferred.push(Deferred {
                hwnd,
                held: hwnd,
                erase: false,
                frame: false,
            });
            true
        }
    });
    if !installed {
        return f();
    }
    struct Guard(HWND);
    impl Drop for Guard {
        fn drop(&mut self) {
            let entry = DEFERRED.with(|deferred| {
                let mut deferred = deferred.borrow_mut();
                deferred
                    .iter()
                    .position(|at| at.hwnd == self.0)
                    .map(|index| deferred.swap_remove(index))
            });
            if let Some(at) = entry {
                // SAFETY: The subclass was installed on this thread and the window is still live
                // (WM_NCDESTROY would have removed the entry from `DEFERRED`).
                unsafe { RemoveWindowSubclass(at.hwnd, Some(deferring), DEFER_PAINTS) };
                let flags =
                    (if at.erase { RDW_ERASE } else { 0 }) | if at.frame { RDW_FRAME } else { 0 };
                if flags != 0 && on_screen(at.hwnd) && !COVERED.with(std::cell::Cell::get) {
                    redraw(at.hwnd, RDW_INVALIDATE | flags);
                }
            }
        }
    }
    // SAFETY: Static callback installed on a live window owned by this thread.
    unsafe { SetWindowSubclass(hwnd, Some(deferring), DEFER_PAINTS, 0) };
    let _guard = Guard(hwnd);
    f()
}

/// Hold `hwnd`, which arrange is about to show, until the outermost
/// `RedrawHold` ends, and say whether a hold covers it, as `hold_redraw`.
/// A hidden window stays hidden: the move that places it does not show
/// it, and the hold's end shows it without painting, with its frame and
/// children invalidated for `WM_PAINT`. A list view shown inside the move
/// fits its scroll bars there, and that frame change erases its parent
/// and paints its frame inside the sync. Its painting is not suspended
/// instead, since a list view resuming painting does not fit its scroll
/// bars at all. Held hidden, it has not fitted them yet when arrange lays
/// out its columns, so those are fitted to the client width it will have.
pub(crate) fn hold_redraw_to_show(hwnd: HWND) -> bool {
    if HOLDS.with(std::cell::Cell::get) == 0 {
        return false;
    }
    if held(hwnd) {
        return true;
    }
    if style_visible(hwnd) {
        return hold_redraw(hwnd);
    }
    HELD.with(|held| held.borrow_mut().push((hwnd, None)));
    true
}

/// Whether painting `hwnd` is held. Suspended painting clears
/// `WS_VISIBLE`, so a held window counts as shown.
pub(crate) fn held(hwnd: HWND) -> bool {
    HELD.with(|held| held.borrow().iter().any(|&(at, _)| at == hwnd))
}

/// Whether `hwnd` is shown, or held and so shown again on resume. One
/// held hidden is not yet: it is invalidated whole when it shows.
pub(crate) fn shown(hwnd: HWND) -> bool {
    style_visible(hwnd)
        || HELD.with(|held| {
            held.borrow()
                .iter()
                .any(|&(at, was)| at == hwnd && was.is_some())
        })
}

/// Whether `hwnd` is on screen: shown, as `shown` says, and so is every
/// window it is a child of, as `IsWindowVisible` asks but with a held
/// ancestor counted as shown. A window inside a hidden one, such as the
/// header of a list held hidden until arrange ends, paints nothing until
/// that ancestor shows, and showing it invalidates the whole subtree. The
/// top-level window counts as shown when the app shows it, even while a
/// spec or test host keeps it hidden (shown_by_app).
pub(crate) fn on_screen(hwnd: HWND) -> bool {
    use windows_sys::Win32::UI::WindowsAndMessaging::WS_CHILD;
    let mut at = hwnd;
    while !at.is_null() {
        // SAFETY: A live window on this thread; a destroyed one reads 0.
        if unsafe { GetWindowLongPtrW(at, GWL_STYLE) } as u32 & WS_CHILD == 0 {
            return top_level_shown(at);
        }
        if !shown(at) {
            return false;
        }
        // SAFETY: As above; a child's parent is a live window or null.
        at = unsafe { GetParent(at) };
    }
    true
}

/// Resume painting `hwnd` now if it is held, before it is hidden. One
/// held hidden to be shown is let go hidden.
pub(crate) fn release_redraw(hwnd: HWND) {
    let at = HELD.with(|held| {
        let mut held = held.borrow_mut();
        let at = held.iter().position(|&(at, _)| at == hwnd)?;
        Some(held.swap_remove(at))
    });
    if let Some((hwnd, Some(was))) = at {
        resume(hwnd, Some(was));
    }
}

/// Resume painting a held window and invalidate it, and, if it moved
/// while held, the place it left in its parent: a window that paints
/// nothing is not visible to `SetWindowPos`, which uncovers nothing. One
/// held hidden (`was` is `None`) shows as it resumes and has never
/// painted, so its frame and children are invalidated too.
fn resume(hwnd: HWND, was: Option<RECT>) {
    // SAFETY: A destroyed window reads as not a window and is skipped.
    if unsafe { windows_sys::Win32::UI::WindowsAndMessaging::IsWindow(hwnd) } == 0 {
        return;
    }
    let Some(was) = was else {
        // Shown where arrange placed it, painting nothing in the call,
        // then the window, its frame and its children, such as a list's
        // header, invalidated for `WM_PAINT`. That is one control, so it
        // counts as a `redraw`, not `redraw-all`, which names a window.
        touch(Op::SetWindowPos, hwnd as usize);
        touch(Op::Redraw, hwnd as usize);
        count(Op::RedrawErase);
        count(Op::RedrawFrame);
        // SAFETY: A live window on this thread; a null update rectangle
        // and region name the whole window.
        unsafe {
            SetWindowPos(
                hwnd,
                std::ptr::null_mut(),
                0,
                0,
                0,
                0,
                SWP_SHOWWINDOW
                    | SWP_NOMOVE
                    | SWP_NOSIZE
                    | SWP_NOZORDER
                    | SWP_NOACTIVATE
                    | SWP_NOREDRAW,
            );
            redraw_window(
                hwnd,
                std::ptr::null_mut(),
                RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
            );
        }
        return;
    };
    set_redraw(hwnd, true);
    let now = rect_in_parent(hwnd);
    if (now.left, now.top, now.right, now.bottom) != (was.left, was.top, was.right, was.bottom) {
        // SAFETY: A live window on this thread.
        let parent = unsafe { GetParent(hwnd) };
        if !parent.is_null() {
            invalidate_rect(parent, &was, true);
        }
    }
    // A list view resuming erases and updates its frame at once; left
    // unpainted, they are invalidated with the client for `WM_PAINT`.
    match end_deferral(hwnd) {
        0 => {
            invalidate(hwnd, false);
        }
        flags if on_screen(hwnd) && !COVERED.with(std::cell::Cell::get) => {
            redraw(hwnd, RDW_INVALIDATE | flags);
        }
        _ => {}
    }
}

/// A held window keeps its suspended state through a move: showing it
/// would set `WS_VISIBLE` while its painting is still off.
fn unless_held(hwnd: HWND, flags: u32) -> u32 {
    if flags & SWP_SHOWWINDOW != 0 && held(hwnd) {
        flags & !SWP_SHOWWINDOW
    } else {
        flags
    }
}

/// Repaint a whole window and every child after a bulk sync suspended
/// its redraw: invalidate, erase and frame everything, and let `WM_PAINT`
/// do the painting. Counted as `redraw-bulk`, not `redraw-all`, so the
/// budget sentry does not take it for a stray whole-window repaint.
pub(crate) fn redraw_bulk(hwnd: HWND) -> bool {
    touch(Op::RedrawBulk, hwnd as usize);
    // SAFETY: Null update region names the whole window.
    unsafe {
        redraw_window(
            hwnd,
            std::ptr::null_mut(),
            RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
        )
    }
}

/// Invalidate the whole client area, erasing first when `erase` is set.
///
/// A window not on screen, itself or through a hidden ancestor, is
/// skipped: Windows keeps no update region for it and invalidates all of
/// it when it, or that ancestor, shows, so the call would do nothing. A
/// sync styles each control it creates before arrange first shows it, so
/// a mounted page would otherwise invalidate every new control once or
/// twice for nothing, and a new list's header, whose own `WS_VISIBLE` is
/// set while the list is hidden, once. A held window counts as shown.
pub(crate) fn invalidate(hwnd: HWND, erase: bool) -> bool {
    if COVERED.with(std::cell::Cell::get) || !on_screen(hwnd) {
        return true;
    }
    touch(
        if erase {
            Op::InvalidateErase
        } else {
            Op::Invalidate
        },
        hwnd as usize,
    );
    // SAFETY: A null rectangle names the whole client area.
    unsafe { InvalidateRect(hwnd, null(), i32::from(erase)) != 0 }
}

/// Invalidate part of the client area. While tracing, tests can read the
/// rectangles back with `take_invalidated`.
pub(crate) fn invalidate_rect(hwnd: HWND, rect: &RECT, erase: bool) -> bool {
    touch(Op::InvalidateRect, hwnd as usize);
    if tracing() {
        INVALIDATED.with(|rects| rects.borrow_mut().push((hwnd as usize, *rect)));
    }
    // SAFETY: The rectangle is read before the call returns.
    unsafe { InvalidateRect(hwnd, rect, i32::from(erase)) != 0 }
}

/// The partial invalidations recorded since the last take.
#[cfg(test)]
pub(crate) fn take_invalidated() -> Vec<(usize, RECT)> {
    INVALIDATED.with(|rects| std::mem::take(&mut *rects.borrow_mut()))
}

/// Send a collection control message, counted as `op`: an item insert,
/// delete or text change, or a plain query.
pub(crate) fn send(op: Op, hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    touch(op, hwnd as usize);
    // SAFETY: The caller sends a documented message to a live HWND and keeps
    // any pointed-to payload alive until the synchronous call returns.
    unsafe { SendMessageW(hwnd, message, wparam, lparam) }
}

/// `RedrawWindow` over the whole window.
pub(crate) fn redraw(hwnd: HWND, flags: u32) -> bool {
    touch(Op::Redraw, hwnd as usize);
    if flags & RDW_ERASE != 0 {
        count(Op::RedrawErase);
    }
    if flags & RDW_FRAME != 0 {
        count(Op::RedrawFrame);
    }
    if flags & RDW_ALLCHILDREN != 0 {
        count(Op::RedrawAllChildren);
    }
    // SAFETY: Null update region names the whole window.
    unsafe { redraw_window(hwnd, std::ptr::null_mut(), flags) }
}

/// `RedrawWindow` over the union of `parts`, in `hwnd`'s client
/// coordinates, counted as one `redraw`. Children repaint only where they
/// meet the parts, so it never counts as `redraw-all`.
pub(crate) fn redraw_parts(hwnd: HWND, parts: &[RECT], flags: u32) -> bool {
    touch(Op::Redraw, hwnd as usize);
    // SAFETY: The regions are created, reused and deleted here; the rectangles
    // outlive the calls that read them.
    unsafe {
        let region = CreateRectRgn(0, 0, 0, 0);
        if region.is_null() {
            return false;
        }
        let piece = CreateRectRgn(0, 0, 0, 0);
        if !piece.is_null() {
            for part in parts {
                SetRectRgn(piece, part.left, part.top, part.right, part.bottom);
                CombineRgn(region, region, piece, RGN_OR);
            }
            DeleteObject(piece);
        }
        let done = redraw_window(hwnd, region, flags);
        DeleteObject(region);
        done
    }
}

/// Run `RedrawWindow` over `hwnd` (and `region`, or the whole window when
/// null), also invalidating visible `WS_EX_LAYERED` descendants when
/// `RDW_INVALIDATE | RDW_ALLCHILDREN` is set.
///
/// On Windows 8+, `RedrawWindow(ancestor, ..., RDW_INVALIDATE | RDW_ALLCHILDREN)`
/// does not propagate invalidation into `WS_EX_LAYERED` children because each
/// layered child owns an independent redirection surface. Without invalidating
/// them directly, batched `DeferWindowPos(..., SWP_NOREDRAW)` resizes leave
/// newly grown bitmap regions unpainted (solid black), and theme/backdrop/bulk
/// redraws skip layered controls completely.
unsafe fn redraw_window(hwnd: HWND, region: HRGN, flags: u32) -> bool {
    let propagate_layered =
        flags & (RDW_INVALIDATE | RDW_ALLCHILDREN) == (RDW_INVALIDATE | RDW_ALLCHILDREN);
    if !propagate_layered {
        // SAFETY: Upheld by caller.
        return unsafe { RedrawWindow(hwnd, null(), region, flags) != 0 };
    }
    let now_flags = flags & (RDW_UPDATENOW | RDW_ERASENOW);
    let inv_flags = flags & !(RDW_UPDATENOW | RDW_ERASENOW);
    // SAFETY: Upheld by caller; `hwnd` and optional `region` are live on this thread.
    let done = unsafe { RedrawWindow(hwnd, null(), region, inv_flags) != 0 };
    // SAFETY: `hwnd` and optional `region` (in `hwnd`'s client coords) are live on this thread.
    unsafe {
        let scratch = if region.is_null() {
            std::ptr::null_mut()
        } else {
            CreateRectRgn(0, 0, 0, 0)
        };
        invalidate_layered_descendants(hwnd, hwnd, region, scratch, inv_flags);
        if !scratch.is_null() {
            DeleteObject(scratch);
        }
    }
    if now_flags != 0 {
        // SAFETY: Upheld by caller; flush `hwnd` and every newly invalidated descendant.
        unsafe { RedrawWindow(hwnd, null(), region, now_flags | RDW_ALLCHILDREN) };
    }
    done
}

/// Walk visible descendants of `parent`, invalidating every `WS_EX_LAYERED`
/// descendant intersecting `root_region` (in `root`'s client coordinates,
/// or the whole descendant when `root_region` is null).
unsafe fn invalidate_layered_descendants(
    root: HWND,
    parent: HWND,
    root_region: HRGN,
    scratch: HRGN,
    inv_flags: u32,
) {
    // SAFETY: `root` and `parent` are live windows on this thread.
    let mut child = unsafe { GetWindow(parent, GW_CHILD) };
    while !child.is_null() {
        // SAFETY: `child` is a live child window on this thread.
        let (layered, first_grandchild) = unsafe {
            let ex = GetWindowLongPtrW(child, GWL_EXSTYLE) as u32;
            (ex & WS_EX_LAYERED != 0, GetWindow(child, GW_CHILD))
        };
        if (layered || !first_grandchild.is_null()) && style_visible(child) {
            let intersects = if root_region.is_null() {
                true
            } else {
                let mut bounds = RECT::default();
                // SAFETY: `child` and `root` are live on this thread.
                unsafe {
                    GetWindowRect(child, &mut bounds);
                    MapWindowPoints(
                        std::ptr::null_mut(),
                        root,
                        (&raw mut bounds).cast::<POINT>(),
                        2,
                    );
                    RectInRegion(root_region, &bounds) != 0
                }
            };
            if intersects {
                if layered {
                    if root_region.is_null() {
                        // SAFETY: `child` is live on this thread.
                        unsafe { RedrawWindow(child, null(), std::ptr::null_mut(), inv_flags) };
                    } else {
                        let mut origin = POINT::default();
                        // SAFETY: `child`, `root`, and `root_region` are live on this thread.
                        unsafe {
                            MapWindowPoints(child, root, &mut origin, 1);
                            if !scratch.is_null() {
                                CombineRgn(scratch, root_region, std::ptr::null_mut(), RGN_COPY);
                                OffsetRgn(scratch, -origin.x, -origin.y);
                                RedrawWindow(child, null(), scratch, inv_flags);
                            } else {
                                RedrawWindow(child, null(), std::ptr::null_mut(), inv_flags);
                            }
                        }
                    }
                }
                // A RocScrollView with no individually layered descendants has
                // all its non-layered children invalidated automatically by the
                // `RedrawWindow(child, ..., inv_flags)` above.
                let skip_scroll_children = crate::controls::scroll_view::is_scroll_view(child)
                    && !crate::theme::ground::has_layered_children(child);
                if !first_grandchild.is_null() && !skip_scroll_children {
                    // SAFETY: `child` is live on this thread.
                    unsafe {
                        invalidate_layered_descendants(
                            root,
                            child,
                            root_region,
                            scratch,
                            inv_flags,
                        );
                    }
                }
            }
        }
        // SAFETY: `child` is live on this thread.
        child = unsafe { GetWindow(child, GW_HWNDNEXT) };
    }
}

/// Erase and paint now whatever in `hwnd` and its children is already
/// invalid, invalidating nothing more: the `WM_PAINT`s a busy queue would
/// otherwise hold back. Counted as a `redraw`, not `redraw-all`, since it
/// repaints only what is pending.
pub(crate) fn paint_pending(hwnd: HWND) -> bool {
    use windows_sys::Win32::Graphics::Gdi::{RDW_ALLCHILDREN, RDW_ERASENOW, RDW_UPDATENOW};
    touch(Op::Redraw, hwnd as usize);
    // SAFETY: Null update rectangle and region; without RDW_INVALIDATE
    // this only processes the existing update regions.
    unsafe {
        RedrawWindow(
            hwnd,
            null(),
            std::ptr::null_mut(),
            RDW_UPDATENOW | RDW_ERASENOW | RDW_ALLCHILDREN,
        ) != 0
    }
}

/// Enable or disable a control's input, as a control's `enabled` asks.
pub(crate) fn enable(hwnd: HWND, enabled: bool) {
    touch(Op::EnableWindow, hwnd as usize);
    // SAFETY: The caller passes a live window on this thread.
    unsafe { EnableWindow(hwnd, i32::from(enabled)) };
}

/// Set a window's text from a NUL-terminated UTF-16 string.
pub(crate) fn set_text(hwnd: HWND, text: &[u16]) -> bool {
    debug_assert_eq!(text.last(), Some(&0));
    touch(Op::SetText, hwnd as usize);
    shadow(hwnd, |shadow| {
        use std::hash::{Hash, Hasher};
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        text.hash(&mut hasher);
        let next = Some(hasher.finish());
        if shadow.text == next {
            count(Op::SetTextRedundant);
        }
        shadow.text = next;
    });
    // SAFETY: The string is terminated and read before the call returns.
    unsafe { SetWindowTextW(hwnd, text.as_ptr()) != 0 }
}

pub(crate) fn dwm_set_dword(hwnd: HWND, attribute: u32, value: u32) -> bool {
    touch(Op::DwmSet, hwnd as usize);
    shadow(hwnd, |shadow| {
        if shadow.dwm.insert(attribute, value) == Some(value) {
            count(Op::DwmSetRedundant);
        }
    });
    // SAFETY: DWM copies the four-byte value before returning.
    unsafe {
        DwmSetWindowAttribute(hwnd, attribute, (&value as *const u32).cast::<c_void>(), 4) >= 0
    }
}

/// Send a message that makes the control repaint, such as a color, check
/// or style change. Plain queries keep using `SendMessageW`.
pub(crate) fn send_repaint(hwnd: HWND, message: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    touch(Op::RepaintMessage, hwnd as usize);
    // SAFETY: The caller sends a documented message to a live HWND.
    unsafe { SendMessageW(hwnd, message, wparam, lparam) }
}

/// `WM_SETFONT`, which remeasures and, with `redraw`, repaints a control.
pub(crate) fn set_font(hwnd: HWND, font: HFONT, redraw: bool) {
    touch(Op::SetFont, hwnd as usize);
    // SAFETY: The font outlives the control's use of it.
    unsafe { SendMessageW(hwnd, WM_SETFONT, font as usize, isize::from(redraw)) };
}

pub(crate) fn create_solid_brush(color: COLORREF) -> HBRUSH {
    count(Op::CreateBrush);
    // SAFETY: CreateSolidBrush has no pointer arguments.
    unsafe { CreateSolidBrush(color) }
}

pub(crate) fn create_font(metrics: &LOGFONTW) -> HFONT {
    count(Op::CreateFont);
    FONT_EPOCH.with(|epoch| epoch.set(epoch.get() + 1));
    // SAFETY: The metrics are read before the call returns.
    unsafe { CreateFontIndirectW(metrics) }
}

/// How many fonts this thread has created. A new font can reuse a deleted
/// font's handle, so text measurements keyed by handle are kept only
/// while this stays the same.
pub(crate) fn font_epoch() -> u64 {
    FONT_EPOCH.with(std::cell::Cell::get)
}

/// Put the font epoch back after work that created and deleted only its
/// own fonts, such as the spec verify mode's fresh twin. Measurements keyed
/// by the fonts that survived it stay valid, and any later font still
/// moves the epoch on.
pub(crate) fn restore_font_epoch(epoch: u64) {
    FONT_EPOCH.with(|current| current.set(epoch));
}

/// `ScrollWindowEx` with `SW_SCROLLCHILDREN`: shift the client pixels
/// inside `clip` by `(dx, dy)` and move every child window by the same
/// amount in one call, then invalidate and erase only the uncovered strip.
pub(crate) fn scroll_children(hwnd: HWND, dx: i32, dy: i32, clip: &RECT) -> bool {
    touch(Op::ScrollWindow, hwnd as usize);
    if tracing() {
        // The children moved without set_window_pos; keep their shadows true.
        SHADOW.with(|shadow| {
            for (&child, shadow) in shadow.borrow_mut().iter_mut() {
                if let Some(position) = &mut shadow.position
                    // SAFETY: GetParent tolerates a stale handle.
                    && unsafe { GetParent(child as HWND) } == hwnd
                {
                    position.1 += dx;
                    position.2 += dy;
                }
            }
        });
    }
    // SAFETY: The window is live on this thread and `clip` outlives the call.
    let scrolled = unsafe {
        ScrollWindowEx(
            hwnd,
            dx,
            dy,
            null(),
            clip,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            SW_SCROLLCHILDREN | SW_INVALIDATE | SW_ERASE,
        ) != 0
    };
    crate::theme::ground::scrolled(hwnd);
    scrolled
}

pub(crate) fn delete_object(object: HGDIOBJ) -> bool {
    count(Op::DeleteObject);
    // SAFETY: The caller owns the object and no DC still selects it.
    unsafe { DeleteObject(object) != 0 }
}

pub(crate) fn set_scroll_info(hwnd: HWND, bar: i32, info: &SCROLLINFO, redraw: bool) -> i32 {
    touch(Op::SetScrollInfo, hwnd as usize);
    // SAFETY: The info is fully initialised and read before returning.
    unsafe { SetScrollInfo(hwnd, bar, info, i32::from(redraw)) }
}

pub(crate) fn set_prop(hwnd: HWND, name: PCWSTR, value: HANDLE) -> bool {
    touch(Op::SetProp, hwnd as usize);
    // SAFETY: The name is a static terminated string.
    unsafe { SetPropW(hwnd, name, value) != 0 }
}

/// `DrawTextW` with a terminated string or an explicit length. Measuring
/// (`DT_CALCRECT`) is counted; painting is not.
///
/// # Safety
/// `text` must point to `length` UTF-16 units, or be terminated when
/// `length` is -1, and `dc` must be a live device context.
pub(crate) unsafe fn draw_text(
    dc: HDC,
    text: PCWSTR,
    length: i32,
    rect: &mut RECT,
    format: u32,
) -> i32 {
    if format & DT_CALCRECT != 0 {
        count(Op::MeasureText);
    }
    // SAFETY: Upheld by the caller.
    unsafe { DrawTextW(dc, text, length, rect, format) }
}

/// Measure one line of text in the DC's font.
pub(crate) fn text_extent(dc: HDC, text: &[u16]) -> SIZE {
    count(Op::MeasureText);
    let mut size = SIZE::default();
    // SAFETY: The length is the slice's, and size is writable.
    unsafe { GetTextExtentPoint32W(dc, text.as_ptr(), text.len() as i32, &mut size) };
    size
}

/// The GDI and USER objects this process holds, from `GetGuiResources`.
/// A Windows process can hold at most 10,000 of each, so the spec
/// runner's work report records them before and after every step.
pub(crate) fn gui_handles() -> (u32, u32) {
    use windows_sys::Win32::System::Threading::{
        GR_GDIOBJECTS, GR_USEROBJECTS, GetCurrentProcess, GetGuiResources,
    };
    // SAFETY: The pseudo-handle names this process and needs no closing.
    unsafe {
        let process = GetCurrentProcess();
        (
            GetGuiResources(process, GR_GDIOBJECTS),
            GetGuiResources(process, GR_USEROBJECTS),
        )
    }
}

/// The process's peak working set in bytes, or 0 when Windows will not say.
pub(crate) fn peak_working_set() -> u64 {
    use windows_sys::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    let mut counters = PROCESS_MEMORY_COUNTERS {
        cb: size_of::<PROCESS_MEMORY_COUNTERS>() as u32,
        ..Default::default()
    };
    // SAFETY: The record is writable and its size is passed with it.
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, counters.cb) };
    if ok != 0 {
        counters.PeakWorkingSetSize as u64
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_host::{CONTENT, TestHost};
    use crate::win32::wide;
    use crate::work::measure;

    const LIGHT: &str = "light;0,120,215;system;system";

    #[test]
    fn shadow_counts_redundant_writes_and_forgets_on_reset() {
        let host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-text").text(4, 3, 0, "Initial");
        });
        let hwnd = host.handle(3);
        let text = wide("Shadowed");

        let (_, first) = measure(|| {
            set_text(hwnd, &text);
            set_window_pos(
                hwnd,
                std::ptr::null_mut(),
                4,
                6,
                80,
                20,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
        });
        assert_eq!(first.get(Op::SetText), 1);
        assert_eq!(first.get(Op::SetTextRedundant), 0);
        assert_eq!(first.get(Op::SetWindowPos), 1);
        assert_eq!(first.get(Op::SetWindowPosRedundant), 0);

        let (_, repeated) = measure(|| {
            set_text(hwnd, &text);
            set_window_pos(
                hwnd,
                std::ptr::null_mut(),
                4,
                6,
                80,
                20,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
        });
        assert_eq!(repeated.get(Op::SetTextRedundant), 1);
        assert_eq!(repeated.get(Op::SetWindowPosRedundant), 1);

        let (_, after_forget) = measure(|| {
            forget(hwnd);
            set_text(hwnd, &text);
            set_window_pos(
                hwnd,
                std::ptr::null_mut(),
                4,
                6,
                80,
                20,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
        });
        assert_eq!(after_forget.get(Op::SetTextRedundant), 0);
        assert_eq!(after_forget.get(Op::SetWindowPosRedundant), 0);
    }

    #[test]
    fn covered_suppresses_whole_window_invalidations_and_restores_outer_state() {
        let host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-text").text(4, 3, 0, "Covered");
        });
        host.show();
        let hwnd = host.handle(3);

        let (_, work) = measure(|| {
            covered(true, || {
                invalidate(hwnd, false);
                invalidate(hwnd, true);
                covered(false, || {
                    invalidate(hwnd, false);
                });
                invalidate(hwnd, true);
            });
            invalidate(hwnd, false);
        });
        assert_eq!(work.get(Op::Invalidate), 2);
        assert_eq!(work.get(Op::InvalidateErase), 0);
    }

    #[test]
    fn invalidating_a_hidden_window_costs_no_call() {
        let host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-text").text(4, 3, 0, "Hidden");
        });
        let hwnd = host.handle(3);
        hide(&[hwnd]);
        let (_, work) = measure(|| {
            invalidate(hwnd, false);
            invalidate(hwnd, true);
        });
        assert_eq!(work.get(Op::Invalidate) + work.get(Op::InvalidateErase), 0);
    }

    // A paint sent straight to a control, as UpdateWindow sends it, comes
    // through no message loop; it counts once, though a field's WM_PAINT
    // passes through the Fluent painter and the counting subclass both.
    #[test]
    fn a_paint_sent_outside_the_message_loop_counts_once() {
        use windows_sys::Win32::Graphics::Gdi::UpdateWindow;
        let host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-text-field")
                .attr(3, "label", Some("Name"))
                .attr(3, "value", Some("Ada"));
        });
        host.show();
        let hwnd = host.handle(3);
        invalidate(hwnd, true);
        // SAFETY: A live control on this thread.
        let (_, work) = measure(|| unsafe { UpdateWindow(hwnd) });
        assert_eq!(work.get(Op::Paint), 1, "{work}");
    }

    // A list's header keeps its own WS_VISIBLE while the list is hidden;
    // it paints nothing until the list shows.
    #[test]
    fn invalidating_a_window_inside_a_hidden_one_costs_no_call() {
        use windows_sys::Win32::UI::Controls::LVM_GETHEADER;
        let host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-list-view")
                .attr(3, "label", Some("Items"))
                .element(5, 3, 0, "ui-list-column")
                .attr(5, "list-key", Some("name"))
                .text(6, 5, 0, "Name");
        });
        host.show();
        let list = host.handle(3);
        // SAFETY: A plain query of the live list view on this thread.
        let header = unsafe { SendMessageW(list, LVM_GETHEADER, 0, 0) } as HWND;
        hide(&[list]);
        assert!(shown(header), "the header itself is shown");
        let (_, work) = measure(|| {
            invalidate(header, false);
            invalidate(header, true);
        });
        assert_eq!(work.get(Op::Invalidate) + work.get(Op::InvalidateErase), 0);
    }

    // A test host, like a spec run, keeps its window hidden so tests never
    // take over the desktop, but the app has shown it, and its controls
    // are invalidated as in a shown window, so budgets measure the app.
    #[test]
    fn a_window_the_app_shows_counts_as_shown_while_kept_hidden() {
        let host = TestHost::mount(LIGHT, |c| {
            c.element(3, CONTENT, 0, "ui-text").text(4, 3, 0, "Inside");
        });
        let hwnd = host.handle(3);
        assert!(
            !style_visible(host.window()),
            "the test host keeps it hidden"
        );
        let (_, work) = measure(|| invalidate(hwnd, false));
        assert_eq!(work.get(Op::Invalidate), 1);
        // Its painting suspended, it is not, as a visible window is not.
        set_redraw(host.window(), false);
        let (_, work) = measure(|| invalidate(hwnd, false));
        set_redraw(host.window(), true);
        // Resuming sets WS_VISIBLE; the test host keeps the window hidden.
        // SAFETY: The test window is live on this thread.
        unsafe { ShowWindow(host.window(), SW_HIDE) };
        assert_eq!(work.get(Op::Invalidate), 0);
    }
    thread_local! {
        /// The position and paint messages the logged windows received.
        static POSITIONS: RefCell<Vec<(usize, u32)>> = const { RefCell::new(Vec::new()) };
    }

    unsafe extern "system" fn log_positions(
        hwnd: HWND,
        message: u32,
        wparam: usize,
        lparam: isize,
        _: usize,
        _: usize,
    ) -> isize {
        use windows_sys::Win32::UI::Shell::DefSubclassProc;
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            WM_ERASEBKGND, WM_NCPAINT, WM_PAINT, WM_WINDOWPOSCHANGED, WM_WINDOWPOSCHANGING,
        };
        if matches!(
            message,
            WM_WINDOWPOSCHANGING | WM_WINDOWPOSCHANGED | WM_ERASEBKGND | WM_NCPAINT | WM_PAINT
        ) {
            POSITIONS.with(|log| log.borrow_mut().push((hwnd as usize, message)));
        }
        // SAFETY: Forwards the message this subclass received.
        unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
    }

    // A batch of sibling moves that defers erasing used to fail its first
    // DeferWindowPos, which refuses SWP_DEFERERASE, and fall back to one
    // SetWindowPos per window: each window heard WM_WINDOWPOSCHANGED before
    // the next heard WM_WINDOWPOSCHANGING. The observatory saw a tab switch
    // spend 50 ms showing 130 controls that way. In one transaction every
    // window hears of its move before any moves, nothing erases or paints
    // inside the call, and what moved, showed and hid is left invalid for
    // WM_PAINT.
    #[test]
    fn sibling_moves_apply_in_one_transaction_and_paint_nothing() {
        use windows_sys::Win32::Graphics::Gdi::{
            CombineRgn, DeleteObject, GetUpdateRect, GetUpdateRgn, RGN_AND, ValidateRect,
        };
        use windows_sys::Win32::UI::Shell::SetWindowSubclass;
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            DestroyWindow, WM_WINDOWPOSCHANGED, WM_WINDOWPOSCHANGING,
        };
        let host = TestHost::mount(LIGHT, |_| {});
        host.show();
        let parent = host.window();
        let class = wide("STATIC");
        let children: Vec<HWND> = (0..4)
            .map(|index| {
                let style = if index == 3 { 0 } else { WS_VISIBLE };
                let child =
                    crate::win32::child(parent, std::ptr::null_mut(), 0, class.as_ptr(), style)
                        .unwrap();
                set_window_pos(
                    child,
                    std::ptr::null_mut(),
                    10,
                    10 + index * 30,
                    100,
                    20,
                    SWP_NOZORDER | SWP_NOACTIVATE,
                );
                child
            })
            .collect();
        host.repaint();
        // SAFETY: The windows are live on this thread; the subclass
        // forwards every message and goes with each window.
        unsafe {
            ValidateRect(parent, null());
            for &child in &children {
                ValidateRect(child, null());
                SetWindowSubclass(child, Some(log_positions), 0x5057, 0);
            }
        }
        POSITIONS.with(|log| log.borrow_mut().clear());
        let flags = SWP_NOZORDER | SWP_NOACTIVATE | SWP_DEFERERASE;
        let to = |hwnd, x, y, flags| WindowPosMove {
            hwnd,
            after: std::ptr::null_mut(),
            x,
            y,
            width: 100,
            height: 20,
            flags,
        };
        let (_, work) = measure(|| {
            apply_window_pos_batch(&[
                to(children[0], 150, 10, flags | SWP_SHOWWINDOW),
                to(children[1], 150, 40, flags | SWP_SHOWWINDOW),
                to(
                    children[2],
                    0,
                    0,
                    flags | SWP_HIDEWINDOW | SWP_NOMOVE | SWP_NOSIZE,
                ),
                to(children[3], 150, 100, flags | SWP_SHOWWINDOW),
            ]);
        });
        let log = POSITIONS.with(|log| std::mem::take(&mut *log.borrow_mut()));
        let last_changing = log
            .iter()
            .rposition(|&(_, message)| message == WM_WINDOWPOSCHANGING);
        let first_changed = log
            .iter()
            .position(|&(_, message)| message == WM_WINDOWPOSCHANGED);
        assert!(
            last_changing < first_changed,
            "the moves were not one transaction: {log:?}"
        );
        assert!(
            log.iter()
                .all(|&(_, message)| matches!(message, WM_WINDOWPOSCHANGING | WM_WINDOWPOSCHANGED)),
            "erased or painted inside the batch: {log:?}"
        );
        work.at_most(&[(Op::Erase, 0), (Op::NcPaint, 0), (Op::Paint, 0)]);
        assert_eq!(rect_in_parent(children[0]).left, 150);
        assert!(!style_visible(children[2]));
        assert!(style_visible(children[3]));
        // SAFETY: Live windows on this thread; the regions are deleted here.
        unsafe {
            for &child in [children[0], children[1], children[3]].iter() {
                let mut rect = RECT::default();
                assert_ne!(
                    GetUpdateRect(child, &mut rect, 0),
                    0,
                    "a moved or shown window is left to repaint"
                );
            }
            // The places the windows left, and the one the hidden window
            // uncovered, are left for the parent to erase.
            let update = CreateRectRgn(0, 0, 0, 0);
            GetUpdateRgn(parent, update, 0);
            for (left, top) in [(10, 10), (10, 40), (10, 70)] {
                let place = CreateRectRgn(left, top, left + 100, top + 20);
                let overlap = CombineRgn(place, place, update, RGN_AND);
                DeleteObject(place);
                assert_ne!(
                    overlap,
                    windows_sys::Win32::Graphics::Gdi::NULLREGION,
                    "the place at ({left}, {top}) is left to erase"
                );
            }
            DeleteObject(update);
            for child in children {
                DestroyWindow(child);
            }
        }
    }

    // Batched moves and parent-level RedrawWindow(..., RDW_ALLCHILDREN) must
    // also invalidate WS_EX_LAYERED descendants (which Win32's RedrawWindow
    // stops before on Windows 8+ manifested processes), while leaving untouched
    // siblings outside `parts` clean and painting nothing synchronously.
    #[test]
    fn redraw_propagates_invalidation_to_layered_descendants() {
        use windows_sys::Win32::Graphics::Gdi::{GetUpdateRect, ValidateRect};
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            DestroyWindow, LWA_ALPHA, LWA_COLORKEY, SetLayeredWindowAttributes, SetWindowLongPtrW,
        };
        let host = TestHost::mount(LIGHT, |_| {});
        host.show();
        let parent = host.window();
        let class = wide("STATIC");
        let make = |owner, x, y, w, h| {
            let child =
                crate::win32::child(owner, std::ptr::null_mut(), 0, class.as_ptr(), WS_VISIBLE)
                    .unwrap();
            set_window_pos(
                child,
                std::ptr::null_mut(),
                x,
                y,
                w,
                h,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
            // SAFETY: Live child window on this thread.
            unsafe {
                let ex = GetWindowLongPtrW(child, GWL_EXSTYLE) as u32;
                SetWindowLongPtrW(child, GWL_EXSTYLE, (ex | WS_EX_LAYERED) as isize);
                SetLayeredWindowAttributes(child, 0x00F0_F0F0, 255, LWA_COLORKEY | LWA_ALPHA);
            }
            child
        };
        let resized = make(parent, 10, 10, 80, 20);
        let moved = make(parent, 10, 40, 80, 20);
        let untouched = make(parent, 10, 200, 80, 20);
        let container = make(parent, 10, 80, 140, 60);
        let nested = make(container, 10, 10, 80, 20);
        let all = [resized, moved, untouched, container, nested];
        host.repaint();

        let validate_all = || {
            // SAFETY: Live windows on this thread.
            unsafe {
                ValidateRect(parent, null());
                for &hwnd in &all {
                    ValidateRect(hwnd, null());
                }
            }
        };
        let is_dirty = |hwnd: HWND| {
            let mut rect = RECT::default();
            // SAFETY: Live window on this thread.
            unsafe { GetUpdateRect(hwnd, &mut rect, 0) != 0 }
        };

        // 1. apply_window_pos_batch resizing/moving children invalidates them without painting.
        validate_all();
        let flags = SWP_NOZORDER | SWP_NOACTIVATE | SWP_DEFERERASE;
        let (_, work) = measure(|| {
            apply_window_pos_batch(&[
                WindowPosMove {
                    hwnd: resized,
                    after: std::ptr::null_mut(),
                    x: 10,
                    y: 10,
                    width: 220,
                    height: 20,
                    flags,
                },
                WindowPosMove {
                    hwnd: moved,
                    after: std::ptr::null_mut(),
                    x: 50,
                    y: 40,
                    width: 80,
                    height: 20,
                    flags,
                },
            ]);
        });
        work.at_most(&[(Op::Paint, 0), (Op::Erase, 0), (Op::NcPaint, 0)]);
        assert!(is_dirty(resized), "resized child must be invalidated");
        assert!(is_dirty(moved), "moved child must be invalidated");
        assert!(!is_dirty(untouched), "untouched sibling stays clean");

        // 2. redraw_parts invalidates intersecting nested descendants only.
        validate_all();
        let (_, work) = measure(|| {
            redraw_parts(
                parent,
                &[RECT {
                    left: 15,
                    top: 85,
                    right: 120,
                    bottom: 130,
                }],
                RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN,
            );
        });
        work.at_most(&[(Op::Paint, 0), (Op::RedrawAllChildren, 0)]);
        assert!(is_dirty(container), "intersecting container invalidated");
        assert!(is_dirty(nested), "intersecting nested child invalidated");
        assert!(!is_dirty(untouched), "non-intersecting sibling stays clean");

        // 3. redraw_bulk invalidates every visible descendant.
        validate_all();
        let (_, work) = measure(|| redraw_bulk(parent));
        work.at_most(&[(Op::Paint, 0)]);
        for &hwnd in &all {
            assert!(is_dirty(hwnd), "redraw_bulk must invalidate every child");
        }

        // 4. whole-window redraw(..., RDW_INVALIDATE | RDW_ALLCHILDREN) invalidates all.
        validate_all();
        let (_, work) = measure(|| {
            redraw(
                parent,
                RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN,
            )
        });
        work.at_most(&[(Op::Paint, 0)]);
        for &hwnd in &all {
            assert!(
                is_dirty(hwnd),
                "redraw(RDW_ALLCHILDREN) must invalidate all"
            );
        }

        // SAFETY: Live child windows on this thread.
        unsafe {
            for hwnd in [nested, container, untouched, moved, resized] {
                DestroyWindow(hwnd);
            }
        }
    }
}
