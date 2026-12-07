//! Fluent search input (`Ui.search_box`).
//!
//! `view.handle` is a borderless native single-line `EDIT` (full IME, clipboard,
//! selection, cue banner, and UIA). `SearchBoxView` owns two sibling HWNDs:
//! - `frame`: a `STATIC` (`HTTRANSPARENT`) behind the edit that draws the
//!   Fluent rounded field container, accent bottom focus bar, and crisp leading
//!   magnifying-glass icon.
//! - `clear`: a trailing `BUTTON` (`×`) shown only when the field is non-empty.

use crate::Result;
use crate::accessibility::NativeName;
use crate::layout::scale;
use crate::native;
use crate::style::native::{Canvas, SearchBoxColors, blit_canvas, buffered};
use crate::theme::{self, IconButtonConfig, IconGlyph};
use crate::win32::{child, set_text};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::GetFocus;
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::w;

const SEARCH_FRAME_SUBCLASS_ID: usize = 0x7362;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct FrameState {
    edit: usize,
    colors: SearchBoxColors,
    enabled: bool,
}

/// Manages the rounded Fluent frame + magnifying-glass icon and trailing clear `×` button.
pub(crate) struct SearchBoxView {
    pub(crate) frame: HWND,
    pub(crate) clear: HWND,
    clear_name: Option<NativeName>,
    state: Box<FrameState>,
    has_text: bool,
}

impl SearchBoxView {
    pub(crate) fn new(window: HWND, edit: HWND, font: HFONT) -> Result<Self> {
        let frame = child(window, font, 0, w!("STATIC"), 0)?;
        let clear = child(
            window,
            font,
            0,
            w!("BUTTON"),
            WS_TABSTOP | BS_PUSHBUTTON as u32,
        )
        .inspect_err(|_| {
            // SAFETY: Clean up `frame` if creating `clear` failed.
            unsafe { DestroyWindow(frame) };
        })?;
        set_text(clear, "Clear");
        let mut clear_name = None;
        NativeName::annotate(clear, "Clear search", &mut clear_name);
        let mut state = Box::new(FrameState {
            edit: edit as usize,
            colors: SearchBoxColors {
                outer_bg: 0x00ff_ffff,
                fill: 0x00ff_ffff,
                border: 0x00d8_d8d8,
                bottom_border: 0x0088_8888,
                focus_accent: 0x00d7_7800,
                icon: 0x0066_6666,
                hover_fill: 0x00f0_f0f0,
                pressed_fill: 0x00e4_e4e4,
                disabled_fill: 0x00f5_f5f5,
                disabled_text: 0x0099_9999,
                high_contrast: false,
                rtl: false,
                square: false,
            },
            enabled: true,
        });
        // SAFETY: `state` stays boxed at a stable heap address until Drop / WM_NCDESTROY.
        if unsafe {
            SetWindowSubclass(
                frame,
                Some(search_frame_proc),
                SEARCH_FRAME_SUBCLASS_ID,
                (&mut *state as *mut FrameState) as usize,
            )
        } == 0
        {
            unsafe {
                DestroyWindow(clear);
                DestroyWindow(frame);
            }
            return Err("could not attach search box frame painter".into());
        }
        Ok(Self {
            frame,
            clear,
            clear_name,
            state,
            has_text: false,
        })
    }

    pub(crate) fn set_font(&self, font: HFONT) {
        native::set_font(self.clear, font, false);
    }

    pub(crate) fn set_enabled(&mut self, enabled: bool) {
        if self.state.enabled != enabled {
            self.state.enabled = enabled;
            native::enable(self.clear, enabled);
            native::invalidate(self.frame, false);
        }
    }

    pub(crate) fn set_has_text(&mut self, has_text: bool) {
        if self.has_text != has_text {
            self.has_text = has_text;
        }
        let show = self.has_text && self.state.enabled;
        // SAFETY: `self.clear` is a live child HWND owned by this view.
        unsafe {
            let visible = GetWindowLongPtrW(self.clear, GWL_STYLE) as u32 & WS_VISIBLE != 0;
            if show && !visible {
                ShowWindow(self.clear, SW_SHOWNOACTIVATE);
            } else if !show && visible {
                crate::native::hide(&[self.clear]);
            }
        }
    }

    pub(crate) fn clear_visible(&self) -> bool {
        self.has_text && self.state.enabled
    }

    pub(crate) fn invalidate_frame(&self) {
        native::invalidate(self.frame, false);
    }

    pub(crate) fn style(
        &mut self,
        palette: &crate::style::native::Palette,
        colors: SearchBoxColors,
        field_brush: HBRUSH,
    ) {
        let changed = self.state.colors != colors;
        self.state.colors = colors;
        theme::set_colors(
            self.clear,
            field_brush,
            colors.fill,
            colors.icon,
            palette.dark(),
            false,
            colors.high_contrast,
            colors.rtl,
        );
        theme::set_icon_button(
            self.clear,
            Some(IconButtonConfig {
                glyph: IconGlyph::Close,
                background: colors.fill,
                hover: colors.hover_fill,
                pressed: colors.pressed_fill,
                foreground: colors.icon,
                disabled: colors.disabled_text,
                high_contrast: colors.high_contrast,
                square: colors.square,
            }),
        );
        if changed {
            native::invalidate(self.frame, false);
        }
    }

    /// The windows to hide with the view; `native::hide` skips any
    /// already hidden and batches the rest.
    pub(crate) fn hidden_parts(&self, hidden: &mut Vec<HWND>) {
        hidden.extend([self.frame, self.clear]);
    }
}

impl Drop for SearchBoxView {
    fn drop(&mut self) {
        self.clear_name = None;
        // SAFETY: Both HWNDs belong to this view on this UI thread.
        unsafe {
            RemoveWindowSubclass(
                self.frame,
                Some(search_frame_proc),
                SEARCH_FRAME_SUBCLASS_ID,
            );
            for hwnd in [self.clear, self.frame] {
                theme::clear_props(hwnd);
                DestroyWindow(hwnd);
                native::forget(hwnd);
                crate::view::forget_far(hwnd);
            }
        }
    }
}

unsafe extern "system" fn search_frame_proc(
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
                RemoveWindowSubclass(hwnd, Some(search_frame_proc), id);
            }
            WM_ERASEBKGND => return 1,
            WM_NCHITTEST => return HTTRANSPARENT as LRESULT,
            WM_PAINT => {
                let _paint = crate::work::paint(hwnd as usize);
                let mut paint = PAINTSTRUCT::default();
                let dc = BeginPaint(hwnd, &mut paint);
                let state = *(data as *const FrameState);
                buffered(hwnd, dc, |target| paint_frame(hwnd, target, state));
                EndPaint(hwnd, &paint);
                return 0;
            }
            WM_PRINTCLIENT => {
                let state = *(data as *const FrameState);
                paint_frame(hwnd, wparam as HDC, state);
                return 0;
            }
            _ => {}
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

unsafe fn paint_frame(hwnd: HWND, dc: HDC, state: FrameState) {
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
        let dip = |value| scale(dpi, value);
        let colors = state.colors;
        let focused = state.enabled && GetFocus() == state.edit as HWND;
        let fill = if state.enabled {
            colors.fill
        } else {
            colors.disabled_fill
        };
        let radius = crate::style::native::control_radius(colors.square, 4, dpi);
        let stroke = dip(1).max(1) as f32;

        let mut canvas = Canvas::new(client, colors.outer_bg);
        if let Some(under) = crate::theme::ground::backdrop_under(hwnd, client, colors.outer_bg) {
            canvas.seed(&under);
        }
        canvas.fill(client, radius, fill);
        canvas.ring(client, radius, stroke, colors.border);
        if focused {
            canvas.bottom_stroke(client, radius, dip(2).max(2) as f32, colors.focus_accent);
        } else if !colors.high_contrast {
            canvas.bottom_stroke(client, radius, stroke, colors.bottom_border);
        }

        // Antialiased circular lens of the magnifying glass on the leading edge.
        let icon_pad = dip(9);
        let lens = dip(10).max(8);
        let cy = (client.top + client.bottom) / 2;
        let icon_color = if state.enabled {
            colors.icon
        } else {
            colors.disabled_text
        };
        let lens_left = if colors.rtl {
            client.right - icon_pad - lens
        } else {
            client.left + icon_pad
        };
        let lens_top = cy - lens / 2 - dip(1);
        let lens_rect = RECT {
            left: lens_left,
            top: lens_top,
            right: lens_left + lens,
            bottom: lens_top + lens,
        };
        canvas.ring(lens_rect, lens as f32 / 2.0, stroke.max(1.2), icon_color);
        blit_canvas(dc, &canvas);

        // Diagonal handle of the magnifying glass using stock DC_PEN.
        let prev_pen = SelectObject(dc, GetStockObject(DC_PEN));
        let prev_color = SetDCPenColor(dc, icon_color);
        let handle_len = dip(4).max(3);
        let (hx0, hy0, hx1, hy1) = if colors.rtl {
            (
                lens_rect.left + dip(2),
                lens_rect.bottom - dip(2),
                lens_rect.left - handle_len + dip(2),
                lens_rect.bottom + handle_len - dip(2),
            )
        } else {
            (
                lens_rect.right - dip(2),
                lens_rect.bottom - dip(2),
                lens_rect.right + handle_len - dip(2),
                lens_rect.bottom + handle_len - dip(2),
            )
        };
        for offset in 0..=1 {
            let pts = [
                POINT {
                    x: hx0 + offset,
                    y: hy0,
                },
                POINT {
                    x: hx1 + offset,
                    y: hy1,
                },
            ];
            Polyline(dc, pts.as_ptr(), 2);
        }
        SetDCPenColor(dc, prev_color);
        SelectObject(dc, prev_pen);
    }
}
