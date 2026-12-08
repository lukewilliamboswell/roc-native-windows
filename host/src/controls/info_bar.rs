//! Fluent inline notification banner (`Ui.info_bar`).
//!
//! Renders an 8 DIP rounded card with severity tint, subtle border, left
//! severity indicator badge (mirrored in RTL), semibold title, wrapped message,
//! optional native action push button, and optional native dismiss `×` button.

use crate::Result;
use crate::accessibility::NativeName;
use crate::layout::scale;
use crate::native;
use crate::style::native::{Canvas, InfoBarColors, blit_canvas, buffered};
use crate::style::{ButtonEmphasis, InfoBarSeverity};
use crate::theme::{self, IconButtonConfig, IconGlyph};
use crate::win32::{child, escape_mnemonic, set_text, wide};
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::*;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows_sys::Win32::UI::WindowsAndMessaging::*;
use windows_sys::core::w;

const INFO_BAR_SUBCLASS_ID: usize = 0x6962;

#[derive(Clone, Debug, PartialEq, Eq)]
struct PaintState {
    colors: InfoBarColors,
    title: String,
    message: String,
    body_font: usize,
    strong_font: usize,
    /// Trailing inset reserved for inline action/dismiss buttons, in pixels.
    trailing_reserve: i32,
}

/// Manages the painted banner card and optional sibling action / dismiss buttons.
pub(crate) struct InfoBarView {
    hwnd: HWND,
    pub(crate) action: Option<HWND>,
    pub(crate) dismiss: Option<HWND>,
    dismiss_name: Option<NativeName>,
    state: Box<PaintState>,
    action_label: String,
}

/// Content attributes synced into an `InfoBarView`.
pub(crate) struct InfoBarContent<'a> {
    pub(crate) title: &'a str,
    pub(crate) message: &'a str,
    pub(crate) has_action: bool,
    pub(crate) action_label: &'a str,
    pub(crate) dismissible: bool,
}

impl InfoBarView {
    pub(crate) fn new(hwnd: HWND, font: HFONT, strong_font: HFONT) -> Result<Self> {
        let mut state = Box::new(PaintState {
            colors: InfoBarColors {
                severity: InfoBarSeverity::Informational,
                outer_bg: 0x00ff_ffff,
                fill: 0x00f4_f4f4,
                border: 0x00d8_d8d8,
                icon_bg: 0x00d7_7800,
                icon_fg: 0x00ff_ffff,
                title: 0,
                message: 0x0044_4444,
                high_contrast: false,
                rtl: false,
                square: false,
            },
            title: String::new(),
            message: String::new(),
            body_font: font as usize,
            strong_font: strong_font as usize,
            trailing_reserve: 0,
        });
        // SAFETY: `state` stays boxed at a stable heap address until Drop / WM_NCDESTROY.
        if unsafe {
            SetWindowSubclass(
                hwnd,
                Some(info_bar_proc),
                INFO_BAR_SUBCLASS_ID,
                (&mut *state as *mut PaintState) as usize,
            )
        } == 0
        {
            return Err("could not attach info bar painter".into());
        }
        Ok(Self {
            hwnd,
            action: None,
            dismiss: None,
            dismiss_name: None,
            state,
            action_label: String::new(),
        })
    }

    pub(crate) fn sync_content(
        &mut self,
        window: HWND,
        font: HFONT,
        content: InfoBarContent<'_>,
    ) -> Result<(Vec<HWND>, Vec<HWND>)> {
        let mut added = Vec::new();
        let mut removed = Vec::new();
        let mut dirty = false;
        if self.state.title != content.title {
            self.state.title.clear();
            self.state.title.push_str(content.title);
            dirty = true;
        }
        if self.state.message != content.message {
            self.state.message.clear();
            self.state.message.push_str(content.message);
            dirty = true;
        }
        if content.has_action {
            let btn = match self.action {
                Some(btn) => btn,
                None => {
                    let btn = child(
                        window,
                        font,
                        0,
                        w!("BUTTON"),
                        WS_TABSTOP | BS_PUSHBUTTON as u32,
                    )?;
                    self.action = Some(btn);
                    self.action_label.clear();
                    added.push(btn);
                    btn
                }
            };
            if self.action_label != content.action_label {
                set_text(btn, &escape_mnemonic(content.action_label));
                self.action_label.clear();
                self.action_label.push_str(content.action_label);
            }
        } else if let Some(btn) = self.action.take() {
            self.action_label.clear();
            removed.push(btn);
            destroy_child(btn);
        }

        if content.dismissible {
            if self.dismiss.is_none() {
                let btn = child(
                    window,
                    font,
                    0,
                    w!("BUTTON"),
                    WS_TABSTOP | BS_PUSHBUTTON as u32,
                )?;
                set_text(btn, "Dismiss");
                NativeName::annotate(btn, "Dismiss", &mut self.dismiss_name);
                self.dismiss = Some(btn);
                added.push(btn);
            }
        } else if let Some(btn) = self.dismiss.take() {
            self.dismiss_name = None;
            removed.push(btn);
            destroy_child(btn);
        }

        if dirty {
            native::invalidate(self.hwnd, false);
        }
        Ok((added, removed))
    }

    pub(crate) fn set_fonts(&mut self, font: HFONT, strong_font: HFONT) {
        let changed =
            self.state.body_font != font as usize || self.state.strong_font != strong_font as usize;
        self.state.body_font = font as usize;
        self.state.strong_font = strong_font as usize;
        if let Some(btn) = self.action {
            native::set_font(btn, font, false);
        }
        if let Some(btn) = self.dismiss {
            native::set_font(btn, font, false);
        }
        if changed {
            native::invalidate(self.hwnd, false);
        }
    }

    pub(crate) fn style(
        &mut self,
        palette: &crate::style::native::Palette,
        colors: InfoBarColors,
        fill_brush: HBRUSH,
    ) {
        let changed = self.state.colors != colors;
        self.state.colors = colors;
        if let Some(btn) = self.action {
            theme::set_colors(
                btn,
                fill_brush,
                colors.fill,
                colors.title,
                palette.dark(),
                false,
                colors.high_contrast,
                colors.rtl,
            );
            let button = palette.button(colors.fill, ButtonEmphasis::Standard, false);
            let disabled = palette.disabled_button(colors.fill);
            theme::set_button(btn, button, disabled, colors.rtl);
        }
        if let Some(btn) = self.dismiss {
            theme::set_colors(
                btn,
                fill_brush,
                colors.fill,
                colors.title,
                palette.dark(),
                false,
                colors.high_contrast,
                colors.rtl,
            );
            let subtle = palette.button(colors.fill, ButtonEmphasis::Subtle, false);
            let (hover, pressed) = subtle
                .map(|b| (b.hover, b.pressed))
                .unwrap_or((colors.fill, colors.fill));
            theme::set_icon_button(
                btn,
                Some(IconButtonConfig {
                    glyph: IconGlyph::Close,
                    background: colors.fill,
                    hover,
                    pressed,
                    foreground: colors.title,
                    disabled: colors.message,
                    high_contrast: colors.high_contrast,
                    square: colors.square,
                }),
            );
        }
        if changed {
            native::invalidate(self.hwnd, false);
        }
    }

    /// Record the trailing horizontal pixels occupied by inline action/dismiss buttons
    /// so the painted title/message never overlaps them.
    pub(crate) fn set_trailing_reserve(&mut self, reserve: i32) {
        if self.state.trailing_reserve != reserve {
            self.state.trailing_reserve = reserve;
            native::invalidate(self.hwnd, false);
        }
    }

    /// The windows to hide with the view; `native::hide` skips any
    /// already hidden and batches the rest.
    pub(crate) fn hidden_parts(&self, hidden: &mut Vec<HWND>) {
        hidden.extend([self.action, self.dismiss].into_iter().flatten());
    }

    pub(crate) fn is_action(&self, hwnd: HWND) -> bool {
        self.action == Some(hwnd)
    }

    pub(crate) fn is_dismiss(&self, hwnd: HWND) -> bool {
        self.dismiss == Some(hwnd)
    }

    /// Whether the bar shows `text`: its title, its message, or both as
    /// announced. Spec text queries find a bar this way.
    pub(crate) fn shows(&self, text: &str) -> bool {
        !text.is_empty()
            && (self.state.title == text
                || self.state.message == text
                || self.announcement() == text)
    }

    pub(crate) fn announcement(&self) -> String {
        if self.state.message.is_empty() {
            self.state.title.clone()
        } else if self.state.title.is_empty() {
            self.state.message.clone()
        } else {
            format!("{}: {}", self.state.title, self.state.message)
        }
    }
}

impl Drop for InfoBarView {
    fn drop(&mut self) {
        self.dismiss_name = None;
        if let Some(btn) = self.action.take() {
            destroy_child(btn);
        }
        if let Some(btn) = self.dismiss.take() {
            destroy_child(btn);
        }
        // SAFETY: Removal is idempotent if WM_NCDESTROY already detached the subclass.
        unsafe {
            RemoveWindowSubclass(self.hwnd, Some(info_bar_proc), INFO_BAR_SUBCLASS_ID);
        }
    }
}

fn destroy_child(hwnd: HWND) {
    // SAFETY: The child HWND belongs to this thread and is cleaned up before drop.
    unsafe {
        theme::clear_props(hwnd);
        DestroyWindow(hwnd);
        native::forget(hwnd);
        crate::view::forget_far(hwnd);
    }
}

unsafe extern "system" fn info_bar_proc(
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
                RemoveWindowSubclass(hwnd, Some(info_bar_proc), id);
            }
            WM_ERASEBKGND => return 1,
            WM_NCHITTEST => return HTTRANSPARENT as LRESULT,
            WM_PAINT => {
                let _paint = crate::work::paint(hwnd as usize);
                let mut paint = PAINTSTRUCT::default();
                let dc = BeginPaint(hwnd, &mut paint);
                let state = &*(data as *const PaintState);
                buffered(hwnd, dc, |target| paint_info_bar(hwnd, target, state));
                EndPaint(hwnd, &paint);
                return 0;
            }
            WM_PRINTCLIENT => {
                let state = &*(data as *const PaintState);
                paint_info_bar(hwnd, wparam as HDC, state);
                return 0;
            }
            _ => {}
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

unsafe fn paint_info_bar(hwnd: HWND, dc: HDC, state: &PaintState) {
    if dc.is_null() {
        return;
    }
    // SAFETY: `hwnd` and `dc` are live for this paint cycle; stock GDI objects only.
    unsafe {
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        if client.right <= client.left || client.bottom <= client.top {
            return;
        }
        let dpi = GetDpiForWindow(hwnd).max(96);
        let dip = |value| scale(dpi, value);
        let colors = state.colors;
        let radius = crate::style::native::control_radius(colors.square, 8, dpi);
        let stroke = dip(1).max(1) as f32;

        let mut canvas = Canvas::new(client, colors.outer_bg);
        if let Some(under) = crate::theme::ground::backdrop_under(hwnd, client, colors.outer_bg) {
            canvas.seed(&under);
        }
        canvas.fill(client, radius, colors.fill);
        canvas.ring(client, radius, stroke, colors.border);

        // Severity circular icon badge on leading side (mirrored in RTL).
        let pad_x = dip(14);
        let pad_y = dip(12);
        let badge_size = dip(18);
        let icon_top = client.top + pad_y;
        let icon_left = if colors.rtl {
            client.right - pad_x - badge_size
        } else {
            client.left + pad_x
        };
        let icon_rect = RECT {
            left: icon_left,
            top: icon_top,
            right: icon_left + badge_size,
            bottom: icon_top + badge_size,
        };
        let icon_radius = if colors.square {
            dip(1).max(1) as f32
        } else {
            badge_size as f32 / 2.0
        };
        if colors.high_contrast {
            canvas.ring(icon_rect, icon_radius, stroke, colors.icon_bg);
        } else {
            canvas.fill(icon_rect, icon_radius, colors.icon_bg);
        }
        blit_canvas(dc, &canvas);

        let saved = SaveDC(dc);
        let glyph_color: COLORREF = if colors.high_contrast {
            colors.title
        } else {
            colors.icon_fg
        };
        draw_severity_glyph(dc, icon_rect, colors.severity, glyph_color, dpi);

        // Text column between severity icon and trailing action/dismiss buttons.
        let icon_gap = dip(10);
        let text_left = if colors.rtl {
            client.left + pad_x + state.trailing_reserve
        } else {
            icon_rect.right + icon_gap
        };
        let text_right = if colors.rtl {
            icon_rect.left - icon_gap
        } else {
            client.right - pad_x - state.trailing_reserve
        };
        if text_right > text_left {
            SetBkMode(dc, TRANSPARENT as i32);
            let mut base_fmt = DT_WORDBREAK | DT_NOPREFIX;
            if colors.rtl {
                base_fmt |= DT_RIGHT | DT_RTLREADING;
            } else {
                base_fmt |= DT_LEFT;
            }
            let mut cursor_y = client.top + pad_y;
            if !state.title.is_empty() {
                let strong = state.strong_font as HFONT;
                if !strong.is_null() {
                    SelectObject(dc, strong);
                }
                SetTextColor(dc, colors.title);
                let title_w = wide(&state.title);
                let mut measure = RECT {
                    left: text_left,
                    top: cursor_y,
                    right: text_right,
                    bottom: client.bottom - pad_y,
                };
                native::draw_text(
                    dc,
                    title_w.as_ptr(),
                    -1,
                    &mut measure,
                    base_fmt | DT_CALCRECT,
                );
                let mut title_rect = RECT {
                    left: text_left,
                    top: cursor_y,
                    right: text_right,
                    bottom: (cursor_y + (measure.bottom - measure.top)).min(client.bottom - pad_y),
                };
                native::draw_text(dc, title_w.as_ptr(), -1, &mut title_rect, base_fmt);
                cursor_y = title_rect.bottom + dip(3);
            }
            if !state.message.is_empty() && cursor_y < client.bottom - pad_y {
                let body = state.body_font as HFONT;
                if !body.is_null() {
                    SelectObject(dc, body);
                }
                SetTextColor(dc, colors.message);
                let msg_w = wide(&state.message);
                let mut msg_rect = RECT {
                    left: text_left,
                    top: cursor_y,
                    right: text_right,
                    bottom: client.bottom - pad_y,
                };
                native::draw_text(dc, msg_w.as_ptr(), -1, &mut msg_rect, base_fmt);
            }
        }
        RestoreDC(dc, saved);
    }
}

/// Draw crisp vector severity glyph inside `rect` using only stock GDI objects.
unsafe fn draw_severity_glyph(
    dc: HDC,
    rect: RECT,
    severity: InfoBarSeverity,
    color: COLORREF,
    dpi: u32,
) {
    let cx = (rect.left + rect.right) / 2;
    let cy = (rect.top + rect.bottom) / 2;
    let dip = |value| scale(dpi, value).max(1);
    // SAFETY: Stock DC_PEN and DC_BRUSH require no creation or deletion.
    unsafe {
        let prev_pen = SelectObject(dc, GetStockObject(DC_PEN));
        let prev_pen_color = SetDCPenColor(dc, color);
        let prev_brush_color = SetDCBrushColor(dc, color);
        let brush = GetStockObject(DC_BRUSH) as HBRUSH;
        match severity {
            InfoBarSeverity::Informational => {
                // Dot + vertical stem for "i".
                let dot = RECT {
                    left: cx - dip(1) / 2,
                    top: cy - dip(4),
                    right: cx - dip(1) / 2 + dip(2).max(2),
                    bottom: cy - dip(4) + dip(2).max(2),
                };
                FillRect(dc, &dot, brush);
                let stem = RECT {
                    left: cx - dip(1) / 2,
                    top: cy - dip(1),
                    right: cx - dip(1) / 2 + dip(2).max(2),
                    bottom: cy + dip(5),
                };
                FillRect(dc, &stem, brush);
            }
            InfoBarSeverity::Positive => {
                // Checkmark polyline (2px stroke via 1px vertical offset).
                for dy in 0..=1 {
                    let pts = [
                        POINT {
                            x: cx - dip(4),
                            y: cy + dy,
                        },
                        POINT {
                            x: cx - dip(1),
                            y: cy + dip(3) + dy,
                        },
                        POINT {
                            x: cx + dip(5),
                            y: cy - dip(3) + dy,
                        },
                    ];
                    Polyline(dc, pts.as_ptr(), pts.len() as i32);
                }
            }
            InfoBarSeverity::Warning => {
                // Stem + dot for "!".
                let stem = RECT {
                    left: cx - dip(1) / 2,
                    top: cy - dip(5),
                    right: cx - dip(1) / 2 + dip(2).max(2),
                    bottom: cy + dip(1),
                };
                FillRect(dc, &stem, brush);
                let dot = RECT {
                    left: cx - dip(1) / 2,
                    top: cy + dip(3),
                    right: cx - dip(1) / 2 + dip(2).max(2),
                    bottom: cy + dip(3) + dip(2).max(2),
                };
                FillRect(dc, &dot, brush);
            }
            InfoBarSeverity::Critical => {
                // Cross "×" polyline.
                let r = dip(3);
                for dx in 0..=1 {
                    let a = [
                        POINT {
                            x: cx - r + dx,
                            y: cy - r,
                        },
                        POINT {
                            x: cx + r + dx,
                            y: cy + r,
                        },
                    ];
                    let b = [
                        POINT {
                            x: cx + r + dx,
                            y: cy - r,
                        },
                        POINT {
                            x: cx - r + dx,
                            y: cy + r,
                        },
                    ];
                    Polyline(dc, a.as_ptr(), 2);
                    Polyline(dc, b.as_ptr(), 2);
                }
            }
        }
        SetDCBrushColor(dc, prev_brush_color);
        SetDCPenColor(dc, prev_pen_color);
        SelectObject(dc, prev_pen);
    }
}
