//! Fluent Windows 11 settings accordion card (`Ui.expander`).
//!
//! `view.handle` is the native focusable header `BUTTON` (rounded top corners,
//! or all 4 corners when collapsed, with title, optional subtitle, and right/down
//! chevron). When expanded, `ExpanderView` shows a sibling `STATIC` lower body
//! card (`HTTRANSPARENT`) with a 1px top horizontal divider and 8 DIP bottom
//! rounded corners placed cleanly behind its child controls in z-order.

use crate::Result;
use crate::layout::scale;
use crate::native;
use crate::style::native::{Canvas, ExpanderColors, blit_canvas, buffered};
use crate::theme::{self, ExpanderHeaderConfig};
use crate::win32::child;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::w;

const EXPANDER_BODY_SUBCLASS_ID: usize = 0x6578;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct BodyPaint {
    outer_bg: u32,
    fill: u32,
    border: u32,
    divider: u32,
    square: bool,
}

/// Manages the collapsible body card backdrop for an `Expander` control.
pub(crate) struct ExpanderView {
    pub(crate) body_bg: HWND,
    paint: Box<BodyPaint>,
    pub(crate) expanded: bool,
    pub(crate) subtitle: String,
}

impl ExpanderView {
    pub(crate) fn new(window: HWND, font: HFONT) -> Result<Self> {
        let body_bg = child(window, font, 0, w!("STATIC"), 0)?;
        let mut paint = Box::new(BodyPaint {
            outer_bg: 0x00ff_ffff,
            fill: 0x00ff_ffff,
            border: 0x00e0_e0e0,
            divider: 0x00e0_e0e0,
            square: false,
        });
        // SAFETY: `paint` remains boxed at a stable address until Drop / WM_NCDESTROY.
        if unsafe {
            SetWindowSubclass(
                body_bg,
                Some(expander_body_proc),
                EXPANDER_BODY_SUBCLASS_ID,
                (&mut *paint as *mut BodyPaint) as usize,
            )
        } == 0
        {
            unsafe { DestroyWindow(body_bg) };
            return Err("could not attach expander body painter".into());
        }
        Ok(Self {
            body_bg,
            paint,
            expanded: false,
            subtitle: String::new(),
        })
    }

    pub(crate) fn style(
        &mut self,
        header: HWND,
        colors: ExpanderColors,
        strong_font: HFONT,
        caption_font: HFONT,
    ) {
        let next = BodyPaint {
            outer_bg: colors.outer_bg,
            fill: colors.fill,
            border: colors.border,
            divider: colors.divider,
            square: colors.square,
        };
        if *self.paint != next {
            *self.paint = next;
            native::invalidate(self.body_bg, false);
        }
        theme::set_expander_header(
            header,
            Some(ExpanderHeaderConfig {
                colors,
                expanded: self.expanded,
                subtitle: self.subtitle.clone(),
                strong_font: strong_font as usize,
                caption_font: caption_font as usize,
            }),
        );
    }

    /// The windows to hide with the view; `native::hide` skips any
    /// already hidden and batches the rest.
    pub(crate) fn hidden_parts(&self, hidden: &mut Vec<HWND>) {
        hidden.push(self.body_bg);
    }
}

impl Drop for ExpanderView {
    fn drop(&mut self) {
        // SAFETY: `body_bg` belongs to this view on this UI thread.
        unsafe {
            RemoveWindowSubclass(
                self.body_bg,
                Some(expander_body_proc),
                EXPANDER_BODY_SUBCLASS_ID,
            );
            theme::clear_props(self.body_bg);
            DestroyWindow(self.body_bg);
            native::forget(self.body_bg);
            crate::view::forget_far(self.body_bg);
        }
    }
}

unsafe extern "system" fn expander_body_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    data: usize,
) -> LRESULT {
    // SAFETY: Windows invokes this on the UI thread with valid payloads.
    unsafe {
        match message {
            WM_NCDESTROY => {
                RemoveWindowSubclass(hwnd, Some(expander_body_proc), id);
            }
            WM_ERASEBKGND => return 1,
            WM_NCHITTEST => return HTTRANSPARENT as LRESULT,
            WM_PAINT => {
                let _paint = crate::work::paint(hwnd as usize);
                let mut paint = PAINTSTRUCT::default();
                let dc = BeginPaint(hwnd, &mut paint);
                let state = *(data as *const BodyPaint);
                buffered(hwnd, dc, |target| paint_body(hwnd, target, state));
                EndPaint(hwnd, &paint);
                return 0;
            }
            WM_PRINTCLIENT => {
                let state = *(data as *const BodyPaint);
                paint_body(hwnd, wparam as HDC, state);
                return 0;
            }
            _ => {}
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

unsafe fn paint_body(hwnd: HWND, dc: HDC, state: BodyPaint) {
    if dc.is_null() {
        return;
    }
    // SAFETY: `hwnd` and `dc` are live for this paint cycle; stock objects only.
    unsafe {
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        if client.right <= client.left || client.bottom <= client.top {
            return;
        }
        let dpi = GetDpiForWindow(hwnd).max(96);
        let radius = if state.square {
            scale(dpi, 1).max(1)
        } else {
            scale(dpi, 8)
        };
        let stroke = scale(dpi, 1).max(1) as f32;
        // Extending the rounded shape upward by `radius` clips its top corners
        // flat at `y = 0` while preserving 8 DIP rounded bottom corners and
        // seamless left/right hairline borders.
        let extended = RECT {
            left: client.left,
            top: client.top - radius,
            right: client.right,
            bottom: client.bottom,
        };
        let mut canvas = Canvas::new(client, state.outer_bg);
        if let Some(under) = crate::theme::ground::backdrop_under(hwnd, client, state.outer_bg) {
            canvas.seed(&under);
        }
        canvas.fill(extended, radius as f32, state.fill);
        canvas.ring(extended, radius as f32, stroke, state.border);
        blit_canvas(dc, &canvas);

        // Crisp 1px horizontal divider separating header and body.
        let divider = RECT {
            left: client.left,
            top: client.top,
            right: client.right,
            bottom: (client.top + 1).min(client.bottom),
        };
        let prev = SetDCBrushColor(dc, state.divider);
        FillRect(dc, &divider, GetStockObject(DC_BRUSH) as HBRUSH);
        SetDCBrushColor(dc, prev);
    }
}
