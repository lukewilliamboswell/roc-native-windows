//! Custom-draw, owner-draw, and subclass painters for native Win32 controls.

use super::props::*;
use super::*;

pub(crate) fn ctl_color(message: u32, wparam: WPARAM, lparam: LPARAM) -> Option<LRESULT> {
    if !matches!(
        message,
        WM_CTLCOLORSTATIC | WM_CTLCOLORBTN | WM_CTLCOLOREDIT | WM_CTLCOLORLISTBOX | WM_CTLCOLORDLG
    ) {
        return None;
    }
    let child = lparam as HWND;
    let mut found = inherited_colors(child)?;
    if message == WM_CTLCOLORSTATIC && found.field {
        // Read-only and disabled edits keep the system's light read-only
        // fill, or take the window background when dark.
        if !found.dark {
            return None;
        }
        // SAFETY: GetAncestor only reads the window hierarchy.
        let window = colors(unsafe { GetAncestor(child, GA_ROOT) })?;
        found.brush = window.brush;
        found.background = window.background;
    }
    if found.brush.is_null() {
        return None;
    }
    let dc = wparam as HDC;
    // SAFETY: Windows supplies the control's paint DC for this message.
    unsafe {
        SetTextColor(dc, found.foreground);
        SetBkColor(dc, found.background);
    }
    Some(found.brush as LRESULT)
}

/// Create a `Canvas` for `rect` on `hwnd`, seeding it with the baked shader
/// backdrop when `background` matches a baked window or shader-card ground.
/// Returns `(canvas, seeded)`.
fn canvas_on(hwnd: HWND, rect: RECT, background: COLORREF) -> (Canvas, bool) {
    let mut canvas = Canvas::new(rect, background);
    if let Some(under) = super::ground::backdrop_under(hwnd, rect, background) {
        canvas.seed(&under);
        (canvas, true)
    } else {
        (canvas, false)
    }
}

/// Fill `rect` of `hwnd` with the baked shader backdrop when one lies under
/// `background`, or fall back to `brush` / solid `background`.
unsafe fn fill_background(hwnd: HWND, dc: HDC, rect: RECT, background: COLORREF, brush: HBRUSH) {
    if super::ground::paint_under(hwnd, dc, rect, background) {
        return;
    }
    if !brush.is_null() {
        // SAFETY: The DC and brush are live for this paint cycle.
        unsafe { FillRect(dc, &rect, brush) };
    } else {
        fill_rect(dc, &rect, background);
    }
}

/// Fill a window's client area with its palette background.
/// Transparent toolbars forward their erase with their own DC, so the
/// DC's window picks the brush.
pub(crate) fn erase(hwnd: HWND, dc: HDC) -> bool {
    // SAFETY: WindowFromDC only inspects the DC.
    let source = unsafe { WindowFromDC(dc) };
    // A window with a backdrop paints it as its ground, on screen or in a
    // print's memory DC.
    if (source == hwnd || source.is_null()) && super::ground::paint(hwnd, dc) {
        return true;
    }
    if source != hwnd
        && !source.is_null()
        && let Some(source_colors) = colors(source)
    {
        let mut src_rect = RECT::default();
        // SAFETY: `source` is live on this thread and `dc` belongs to it.
        unsafe { GetClientRect(source, &mut src_rect) };
        if super::ground::paint_under(source, dc, src_rect, source_colors.background) {
            return true;
        }
    }
    let Some(colors) = (source != hwnd)
        .then(|| colors(source))
        .flatten()
        .or_else(|| colors(hwnd))
        .filter(|colors| !colors.brush.is_null())
    else {
        return false;
    };
    let mut rect = RECT::default();
    // SAFETY: The DC is supplied with WM_ERASEBKGND for this window.
    unsafe {
        GetClientRect(hwnd, &mut rect);
        FillRect(dc, &rect, colors.brush);
    }
    true
}

/// Custom-draw Fluent push buttons and icon buttons.
pub(crate) fn custom_draw(lparam: LPARAM) -> Option<LRESULT> {
    // SAFETY: The caller checked NM_CUSTOMDRAW, so lparam is an NMCUSTOMDRAW.
    let details = unsafe { &*(lparam as *const NMCUSTOMDRAW) };
    let control = details.hdr.hwndFrom;
    let class = class_of(control);
    if class != Class::Button || details.dwDrawStage != CDDS_PREPAINT {
        return None;
    }
    let colors = inherited_colors(control)?;
    // SAFETY: The control is a live button on this thread.
    let style = unsafe { GetWindowLongPtrW(control, GWL_STYLE) } as u32;
    let kind = style & BS_TYPEMASK as u32;
    if kind == BS_PUSHBUTTON as u32 || kind == BS_DEFPUSHBUTTON as u32 {
        // SAFETY: As above.
        let enabled = unsafe { IsWindowEnabled(control) } != 0;
        let face = if enabled {
            button_palette(control).map(ButtonPaint::Enabled)
        } else {
            disabled_face(control).map(ButtonPaint::Disabled)
        };
        if let Some(face) = face {
            // SAFETY: The DC and rectangle come from the button's paint cycle.
            unsafe { paint_button(control, details, colors, face) };
            return Some(CDRF_SKIPDEFAULT as LRESULT);
        }
        if button_glyph(control).is_some() {
            // SAFETY: High Contrast push button with a vector glyph uses system colors.
            unsafe { paint_high_contrast_glyph_button(control, details, colors, enabled) };
            return Some(CDRF_SKIPDEFAULT as LRESULT);
        }
        return None;
    }
    None
}

fn mix(from: COLORREF, toward: COLORREF, percent: u32) -> COLORREF {
    let from = from.to_le_bytes();
    let toward = toward.to_le_bytes();
    u32::from_le_bytes(std::array::from_fn(|index| {
        ((u32::from(from[index]) * (100 - percent) + u32::from(toward[index]) * percent) / 100)
            as u8
    }))
}

fn focus_cues(hwnd: HWND) -> bool {
    // SAFETY: WM_QUERYUISTATE only reads the window's UI state.
    unsafe { SendMessageW(hwnd, WM_QUERYUISTATE, 0, 0) as u32 & UISF_HIDEFOCUS == 0 }
}

fn dpi(hwnd: HWND) -> u32 {
    // SAFETY: The HWND is live on this thread.
    unsafe { GetDpiForWindow(hwnd) }.max(96)
}

/// Copy a canvas to its area of the DC.
unsafe fn blit(dc: HDC, canvas: &Canvas) {
    let area = canvas.area;
    let (width, height) = (area.right - area.left, area.bottom - area.top);
    if width <= 0 || height <= 0 {
        return;
    }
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
    canvas.with_bgr(|pixels| {
        // SAFETY: The pixel buffer holds width * height top-down DIB pixels.
        unsafe {
            SetDIBitsToDevice(
                dc,
                area.left,
                area.top,
                width as u32,
                height as u32,
                0,
                0,
                0,
                height as u32,
                pixels.as_ptr().cast(),
                &info,
                DIB_RGB_COLORS,
            );
        }
    });
}

fn fill_rect(dc: HDC, rect: &RECT, color: COLORREF) {
    // SAFETY: The DC belongs to the current paint cycle; DC_BRUSH is a stock object.
    unsafe {
        let previous = SetDCBrushColor(dc, color);
        FillRect(dc, rect, GetStockObject(DC_BRUSH) as HBRUSH);
        SetDCBrushColor(dc, previous);
    }
}

fn frame_rect(dc: HDC, rect: &RECT, color: COLORREF) {
    // SAFETY: The DC belongs to the current paint cycle; DC_BRUSH is a stock object.
    unsafe {
        let previous = SetDCBrushColor(dc, color);
        FrameRect(dc, rect, GetStockObject(DC_BRUSH) as HBRUSH);
        SetDCBrushColor(dc, previous);
    }
}

/// Render a single vector glyph centered inside `rect` with `glyph_font` and `color`,
/// restoring the previously selected font afterwards.
unsafe fn draw_glyph(dc: HDC, glyph: char, glyph_font: HFONT, color: COLORREF, mut rect: RECT) {
    if glyph_font.is_null() {
        return;
    }
    // SAFETY: `dc` is live for this paint cycle and `glyph_font` is cached on `Fonts`.
    unsafe {
        let prev_font = SelectObject(dc, glyph_font);
        let prev_color = SetTextColor(dc, color);
        let mut buf = [0u16; 2];
        let encoded = glyph.encode_utf16(&mut buf);
        crate::native::draw_text(
            dc,
            encoded.as_ptr(),
            encoded.len() as i32,
            &mut rect,
            DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX,
        );
        SetTextColor(dc, prev_color);
        if !prev_font.is_null() {
            SelectObject(dc, prev_font);
        }
    }
}

pub(crate) enum ButtonPaint {
    Enabled((ButtonPalette, bool)),
    Disabled((ButtonFace, bool)),
}

/// High Contrast push button with a vector glyph: uses paired system colors
/// (`COLOR_BTNFACE`/`COLOR_BTNTEXT`/`COLOR_GRAYTEXT`/`COLOR_HIGHLIGHT`/`COLOR_HIGHLIGHTTEXT`)
/// so the glyph tints cleanly without overlapping text.
unsafe fn paint_high_contrast_glyph_button(
    control: HWND,
    details: &NMCUSTOMDRAW,
    colors: Colors,
    enabled: bool,
) {
    // SAFETY: The DC and rectangle belong to this live button's paint cycle.
    unsafe {
        let dc = details.hdc;
        let rect = details.rc;
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let state = SendMessageW(control, BM_GETSTATE, 0, 0) as u32;
        let item = details.uItemState;
        let pressed = enabled && (state & BST_PUSHED != 0 || item & CDIS_SELECTED != 0);
        let hot = enabled && (state & BST_HOT != 0 || item & CDIS_HOT != 0);
        let (fill, text, border) = if !enabled {
            (
                GetSysColor(COLOR_BTNFACE),
                GetSysColor(COLOR_GRAYTEXT),
                GetSysColor(COLOR_GRAYTEXT),
            )
        } else if pressed || hot {
            (
                GetSysColor(COLOR_HIGHLIGHT),
                GetSysColor(COLOR_HIGHLIGHTTEXT),
                GetSysColor(COLOR_HIGHLIGHTTEXT),
            )
        } else {
            (
                GetSysColor(COLOR_BTNFACE),
                GetSysColor(COLOR_BTNTEXT),
                GetSysColor(COLOR_BTNTEXT),
            )
        };
        fill_rect(dc, &rect, fill);
        frame_rect(dc, &rect, border);
        if item & CDIS_FOCUS != 0 && focus_cues(control) {
            let mut focus = rect;
            InflateRect(&mut focus, -dip(3), -dip(3));
            SetTextColor(dc, text);
            SetBkColor(dc, fill);
            DrawFocusRect(dc, &focus);
        }
        let saved = SaveDC(dc);
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, text);
        let caption = wide(&window_text(control));
        let mut format = DT_SINGLELINE | DT_VCENTER;
        if item & CDIS_SHOWKEYBOARDCUES == 0 {
            format |= DT_HIDEPREFIX;
        }
        if colors.rtl {
            format |= DT_RTLREADING;
        }
        let mut measured = rect;
        crate::native::draw_text(
            dc,
            caption.as_ptr(),
            -1,
            &mut measured,
            format | DT_CALCRECT,
        );
        let text_width = if caption.len() > 1 {
            measured.right - measured.left
        } else {
            0
        };
        let glyph = button_glyph(control);
        let icon_width = if glyph.is_some() { dip(16) } else { 0 };
        let icon_height = icon_width;
        let gap = if icon_width > 0 && text_width > 0 {
            dip(6)
        } else {
            0
        };
        let total = icon_width + gap + text_width;
        let mut left = rect.left + (rect.right - rect.left - total) / 2;
        let mirrored = GetLayout(dc) & LAYOUT_RTL != 0;
        let icon_first = !colors.rtl || mirrored;
        if let Some((ch, glyph_font)) = glyph {
            let x = if icon_first {
                left
            } else {
                left + text_width + gap
            };
            let y = rect.top + (rect.bottom - rect.top - icon_height) / 2;
            let glyph_rect = RECT {
                left: x,
                top: y,
                right: x + icon_width,
                bottom: y + icon_height,
            };
            draw_glyph(dc, ch, glyph_font, text, glyph_rect);
            if icon_first {
                left += icon_width + gap;
            }
        }
        if text_width > 0 {
            let mut text_rect = RECT {
                left,
                right: (left + text_width).min(rect.right),
                ..rect
            };
            crate::native::draw_text(dc, caption.as_ptr(), -1, &mut text_rect, format);
        }
        RestoreDC(dc, saved);
    }
}

/// A Fluent push button over the native BUTTON: 4 DIP corners, standard/accent/
/// subtle/critical or disabled fill, optional elevation stroke, centered icon
/// (ICO asset or vector glyph) and text, and an inner focus ring.
unsafe fn paint_button(control: HWND, details: &NMCUSTOMDRAW, colors: Colors, face: ButtonPaint) {
    // SAFETY: The DC and rectangle come from the button's paint cycle and
    // the selected font is restored before returning.
    unsafe {
        let dc = details.hdc;
        let rect = details.rc;
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let state = SendMessageW(control, BM_GETSTATE, 0, 0) as u32;
        let item = details.uItemState;
        let pressed = state & BST_PUSHED != 0 || item & CDIS_SELECTED != 0;
        let hot = state & BST_HOT != 0 || item & CDIS_HOT != 0;
        let (fill, border, bottom_border, text, rtl, square) = match face {
            ButtonPaint::Enabled((palette, rtl)) => {
                let target_fill = if pressed {
                    palette.pressed
                } else if hot {
                    palette.hover
                } else {
                    palette.fill
                };
                (
                    motion::color(control, target_fill, colors.high_contrast),
                    palette.border,
                    if pressed { None } else { palette.bottom_border },
                    palette.text,
                    rtl,
                    palette.square,
                )
            }
            ButtonPaint::Disabled((face, rtl)) => (
                face.fill,
                Some(face.border),
                None,
                face.text,
                rtl,
                face.square,
            ),
        };
        let (mut canvas, seeded) = canvas_on(control, rect, colors.background);
        let mut shape = rect;
        InflateRect(&mut shape, -1, -1);
        let radius = if square {
            dip(1).max(1) as f32
        } else {
            dip(4) as f32
        };
        let stroke = dip(1).max(1) as f32;
        if !(seeded && fill == colors.background) {
            canvas.fill(shape, radius, fill);
        }
        if let Some(border) = border {
            canvas.ring(shape, radius, stroke, border);
        }
        if let Some(bottom) = bottom_border {
            canvas.bottom_stroke(shape, radius, stroke, bottom);
        }
        if item & CDIS_FOCUS != 0 && focus_cues(control) {
            let inset = dip(2) + 1;
            let mut ring = shape;
            InflateRect(&mut ring, -inset, -inset);
            let focus_radius = if square {
                0.0
            } else {
                (radius - inset as f32).max(1.0)
            };
            canvas.ring(ring, focus_radius, stroke, text);
        }
        blit(dc, &canvas);
        let saved = SaveDC(dc);
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, text);
        let caption = wide(&window_text(control));
        let mut format = DT_SINGLELINE | DT_VCENTER;
        if item & CDIS_SHOWKEYBOARDCUES == 0 {
            format |= DT_HIDEPREFIX;
        }
        if rtl {
            format |= DT_RTLREADING;
        }
        let mut measured = rect;
        crate::native::draw_text(
            dc,
            caption.as_ptr(),
            -1,
            &mut measured,
            format | DT_CALCRECT,
        );
        let text_width = if caption.len() > 1 {
            measured.right - measured.left
        } else {
            0
        };
        let glyph = button_glyph(control);
        let mut images = BUTTON_IMAGELIST::default();
        let (mut icon_width, mut icon_height) = (0, 0);
        if glyph.is_some() {
            icon_width = dip(16);
            icon_height = dip(16);
        } else {
            SendMessageW(
                control,
                BCM_GETIMAGELIST,
                0,
                (&mut images as *mut BUTTON_IMAGELIST) as LPARAM,
            );
            if images.himl != 0 {
                ImageList_GetIconSize(images.himl, &mut icon_width, &mut icon_height);
            }
        }
        let gap = if icon_width > 0 && text_width > 0 {
            dip(6)
        } else {
            0
        };
        let chevron = has_menu_chevron(control);
        let chevron_w = if chevron { dip(10) } else { 0 };
        let chevron_gap = if chevron && (icon_width > 0 || text_width > 0) {
            dip(6)
        } else {
            0
        };
        let total = icon_width + gap + text_width + chevron_gap + chevron_w;
        let mut left = rect.left + (rect.right - rect.left - total) / 2;
        // A mirrored DC flips the layout; otherwise right to left puts the
        // icon after the text and the chevron on the leading/left edge.
        let mirrored = GetLayout(dc) & LAYOUT_RTL != 0;
        let icon_first = !rtl || mirrored;
        if chevron && !icon_first {
            let cx = left + chevron_w / 2;
            let cy = (rect.top + rect.bottom) / 2;
            draw_chevron(dc, cx, cy, dpi, text, ChevronDirection::Down);
            left += chevron_w + chevron_gap;
        }
        if icon_width > 0 {
            let x = if icon_first {
                left
            } else {
                left + text_width + gap
            };
            let y = rect.top + (rect.bottom - rect.top - icon_height) / 2;
            if let Some((ch, glyph_font)) = glyph {
                let glyph_rect = RECT {
                    left: x,
                    top: y,
                    right: x + icon_width,
                    bottom: y + icon_height,
                };
                draw_glyph(dc, ch, glyph_font, text, glyph_rect);
            } else {
                let blend = if matches!(face, ButtonPaint::Disabled(_)) {
                    ILD_BLEND50
                } else {
                    0
                };
                ImageList_Draw(images.himl, 0, dc, x, y, ILD_TRANSPARENT | blend);
            }
            if icon_first {
                left += icon_width + gap;
            }
        }
        if text_width > 0 {
            let mut text_rect = RECT {
                left,
                right: (left + text_width).min(rect.right),
                ..rect
            };
            crate::native::draw_text(dc, caption.as_ptr(), -1, &mut text_rect, format);
        }
        if chevron && icon_first {
            let cx = left + text_width + chevron_gap + chevron_w / 2;
            let cy = (rect.top + rect.bottom) / 2;
            draw_chevron(dc, cx, cy, dpi, text, ChevronDirection::Down);
        }
        RestoreDC(dc, saved);
    }
}

/// Paint group box interiors, and group boxes and status bars in
/// palette colors when they differ from the system's. Also flatten the
/// light client edge of fields in dark windows.
pub(crate) fn attach_painter(hwnd: HWND) {
    // SAFETY: The callback is static and the HWND belongs to this thread.
    unsafe { SetWindowSubclass(hwnd, Some(painter), 0x7468, 0) };
}

unsafe extern "system" fn painter(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _: usize,
) -> LRESULT {
    // SAFETY: Windows invokes this on the UI thread with valid payloads.
    unsafe {
        if message == WM_NCDESTROY {
            clear_props(hwnd);
            RemoveWindowSubclass(hwnd, Some(painter), id);
        } else if !matches!(
            message,
            WM_NCPAINT | WM_PAINT | WM_PRINTCLIENT | WM_PRINT | WM_ERASEBKGND
        ) {
            // Mouse and keyboard messages pass straight through.
        } else if let Some(colors) = colors(hwnd) {
            let class = class_of(hwnd);
            let drop_cfg = (class == Class::Button)
                .then(|| drop_target(hwnd))
                .flatten();
            let status_fluent = class == Class::Status && !colors.high_contrast;
            // Group boxes leave their interior unpainted, so they are filled
            // in both schemes. Fluent drop targets and status bars custom-paint
            // in both light and dark outside High Contrast.
            let group = class == Class::Button;
            let painted = group || status_fluent;
            let flat_edge = !painted && colors.dark;
            let draw = |dc: HDC| {
                if let Some(config) = drop_cfg {
                    paint_drop_target(hwnd, dc, colors, config, drop_target_active(hwnd));
                } else if status_fluent {
                    paint_status_bar(hwnd, dc, colors);
                } else if colors.custom()
                    || (group && super::ground::baked_under(hwnd, colors.background))
                {
                    paint_custom(hwnd, dc, colors);
                } else if !dc.is_null() {
                    let mut client = RECT::default();
                    GetClientRect(hwnd, &mut client);
                    FillRect(dc, &client, colors.brush);
                    DefSubclassProc(hwnd, WM_PRINTCLIENT, dc as WPARAM, PRF_CLIENT as LPARAM);
                }
            };
            match message {
                WM_NCPAINT if flat_edge => {
                    crate::work::touch(crate::work::Op::NcPaint, hwnd as usize);
                    DefSubclassProc(hwnd, message, wparam, lparam);
                    let dc = GetWindowDC(hwnd);
                    if !dc.is_null() {
                        paint_edge(hwnd, dc, colors);
                        ReleaseDC(hwnd, dc);
                    }
                    return 0;
                }
                WM_PRINT if flat_edge && lparam & PRF_NONCLIENT as LPARAM != 0 => {
                    // Captures print the frame without WM_NCPAINT.
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    paint_edge(hwnd, wparam as HDC, colors);
                    return result;
                }
                WM_PAINT | WM_PRINTCLIENT if colors.dark && colors.field && disabled_edit(hwnd) => {
                    let _paint = (message == WM_PAINT).then(|| crate::work::paint(hwnd as usize));
                    if message == WM_PAINT {
                        let mut paint = PAINTSTRUCT::default();
                        let dc = BeginPaint(hwnd, &mut paint);
                        buffered(hwnd, dc, |target| paint_disabled_edit(hwnd, target, colors));
                        EndPaint(hwnd, &paint);
                    } else {
                        paint_disabled_edit(hwnd, wparam as HDC, colors);
                    }
                    return 0;
                }
                _ if !painted => {}
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let _paint = crate::work::paint(hwnd as usize);
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    buffered(hwnd, dc, draw);
                    EndPaint(hwnd, &paint);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    draw(wparam as HDC);
                    return 0;
                }
                _ => {}
            }
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

/// Paint a clean flat Fluent status bar in both default light and dark modes:
/// flat background, 1px top hairline, subtle vertical pane dividers, and clean padding.
unsafe fn paint_status_bar(hwnd: HWND, dc: HDC, colors: Colors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The DC belongs to this status bar's paint or print cycle.
    unsafe {
        let saved = SaveDC(dc);
        let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colors.foreground);
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        if !colors.brush.is_null() {
            FillRect(dc, &client, colors.brush);
        } else {
            fill_rect(dc, &client, colors.background);
        }
        let dpi = dpi(hwnd);
        let dip = |value| crate::layout::scale(dpi, value);
        let top_line = mix(
            colors.background,
            colors.foreground,
            if colors.dark { 18 } else { 14 },
        );
        let divider_line = mix(
            colors.background,
            colors.foreground,
            if colors.dark { 18 } else { 16 },
        );
        let top = RECT {
            bottom: client.top + 1,
            ..client
        };
        fill_rect(dc, &top, top_line);
        let rtl = colors.rtl && GetLayout(dc) & LAYOUT_RTL == 0;
        let parts = SendMessageW(hwnd, SB_GETPARTS, 0, 0).clamp(0, 255) as usize;
        let pad_lead = dip(8);
        let pad_trail = dip(6);
        let div_inset = dip(4);
        for index in 0..parts {
            let mut rect = RECT::default();
            if SendMessageW(hwnd, SB_GETRECT, index, (&mut rect as *mut RECT) as isize) == 0 {
                continue;
            }
            let len = SendMessageW(hwnd, SB_GETTEXTLENGTHW, index, 0) as u16 as usize;
            let mut text = vec![0u16; len + 1];
            SendMessageW(hwnd, SB_GETTEXTW, index, text.as_mut_ptr() as isize);
            if index > 0 {
                let divider = RECT {
                    left: rect.left - 1,
                    right: rect.left,
                    top: (rect.top + div_inset).min(rect.bottom),
                    bottom: (rect.bottom - div_inset).max(rect.top + div_inset),
                };
                fill_rect(dc, &divider, divider_line);
            }
            rect.left += pad_lead;
            rect.right = (rect.right - pad_trail).max(rect.left);
            let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
            if rtl {
                format |= DT_RTLREADING | DT_RIGHT;
            }
            crate::native::draw_text(dc, text.as_ptr(), len as i32, &mut rect, format);
        }
        RestoreDC(dc, saved);
    }
}

unsafe fn paint_custom(hwnd: HWND, dc: HDC, colors: Colors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The DC is this window's paint or print DC; objects are restored.
    unsafe {
        let saved = SaveDC(dc);
        let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colors.foreground);
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        let line_color = mix(colors.background, colors.foreground, 35);
        let class = class_of(hwnd);
        if class == Class::Status {
            FillRect(dc, &client, colors.brush);
            let top = RECT {
                bottom: client.top + 1,
                ..client
            };
            fill_rect(dc, &top, line_color);
            let parts = SendMessageW(hwnd, SB_GETPARTS, 0, 0).clamp(0, 255) as usize;
            for index in 0..parts {
                let mut rect = RECT::default();
                if SendMessageW(hwnd, SB_GETRECT, index, (&mut rect as *mut RECT) as isize) == 0 {
                    continue;
                }
                let len = SendMessageW(hwnd, SB_GETTEXTLENGTHW, index, 0) as u16 as usize;
                let mut text = vec![0u16; len + 1];
                SendMessageW(hwnd, SB_GETTEXTW, index, text.as_mut_ptr() as isize);
                if index > 0 {
                    let divider = RECT {
                        left: rect.left - 1,
                        right: rect.left,
                        top: rect.top + 3,
                        bottom: rect.bottom - 3,
                    };
                    fill_rect(dc, &divider, line_color);
                }
                rect.left += 6;
                rect.right -= 4;
                crate::native::draw_text(
                    dc,
                    text.as_ptr(),
                    len as i32,
                    &mut rect,
                    DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS,
                );
            }
        } else {
            // A group box: a 1 px outline below the caption's midline.
            fill_background(hwnd, dc, client, colors.background, colors.brush);
            let caption = wide(&window_text(hwnd));
            let mut measured = RECT::default();
            crate::native::draw_text(
                dc,
                caption.as_ptr(),
                -1,
                &mut measured,
                DT_SINGLELINE | DT_CALCRECT | DT_HIDEPREFIX,
            );
            let height = (measured.bottom - measured.top).max(1);
            let frame = RECT {
                top: client.top + height / 2,
                ..client
            };
            frame_rect(dc, &frame, line_color);
            if caption.len() > 1 {
                let inset = height / 2;
                let mut label = RECT {
                    left: client.left + inset,
                    top: client.top,
                    right: (client.left + inset + measured.right + 4).min(client.right),
                    bottom: client.top + height,
                };
                fill_background(hwnd, dc, label, colors.background, colors.brush);
                label.left += 2;
                crate::native::draw_text(
                    dc,
                    caption.as_ptr(),
                    -1,
                    &mut label,
                    DT_SINGLELINE | DT_HIDEPREFIX,
                );
            }
        }
        RestoreDC(dc, saved);
    }
}

/// Replace the sunken 3D client edge with a crisp 1px flat hairline outline,
/// on a DC whose origin is the window's top-left corner.
unsafe fn paint_edge(hwnd: HWND, dc: HDC, colors: Colors) {
    // SAFETY: The DC is live for this paint cycle; DC_BRUSH is a stock object.
    unsafe {
        if dc.is_null() || GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_CLIENTEDGE == 0 {
            return;
        }
        let mut rect = RECT::default();
        GetWindowRect(hwnd, &mut rect);
        OffsetRect(&mut rect, -rect.left, -rect.top);
        frame_rect(dc, &rect, mix(colors.background, colors.foreground, 35));
        InflateRect(&mut rect, -1, -1);
        FrameRect(dc, &rect, colors.brush);
    }
}

/// A disabled single-line edit, whose text Windows always draws in the
/// system gray, which barely shows on dark fields.
fn disabled_edit(hwnd: HWND) -> bool {
    // SAFETY: The HWND is live on this thread.
    unsafe {
        IsWindowEnabled(hwnd) == 0
            && GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & ES_MULTILINE as u32 == 0
            && class_of(hwnd) == Class::Edit
    }
}

unsafe fn paint_disabled_edit(hwnd: HWND, dc: HDC, colors: Colors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The DC is this edit's paint or print DC; objects are restored.
    unsafe {
        // Disabled fields sit on the window background, as WM_CTLCOLORSTATIC
        // answers for them.
        let window = colors_of_root(hwnd).unwrap_or(colors);
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        fill_rect(dc, &client, window.background);
        let mut text_rect = RECT::default();
        SendMessageW(hwnd, EM_GETRECT, 0, (&mut text_rect as *mut RECT) as LPARAM);
        let saved = SaveDC(dc);
        let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, mix(window.foreground, window.background, 40));
        let mut format = DT_SINGLELINE | DT_NOPREFIX | DT_EDITCONTROL | DT_END_ELLIPSIS;
        let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
        if style & ES_RIGHT as u32 != 0 {
            format |= DT_RIGHT;
        } else if style & ES_CENTER as u32 != 0 {
            format |= DT_CENTER;
        }
        if GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING != 0 {
            format |= DT_RTLREADING;
        }
        let text = wide(&window_text(hwnd));
        crate::native::draw_text(dc, text.as_ptr(), -1, &mut text_rect, format);
        RestoreDC(dc, saved);
    }
}

/// Paint a modern Fluent file drop target: rounded tinted surface with dashed
/// border (`DropZone`) or transparent wrapper (`Borderless`), with live accent
/// highlight when `active` is true.
unsafe fn paint_drop_target(
    hwnd: HWND,
    dc: HDC,
    colors: Colors,
    config: DropTargetConfig,
    active: bool,
) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The drop target and paint DC belong to this UI thread.
    unsafe {
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        if config.borderless && !active {
            fill_background(hwnd, dc, client, colors.background, colors.brush);
            return;
        }
        let dpi = dpi(hwnd);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut shape = client;
        InflateRect(&mut shape, -1, -1);
        let radius = dip(config.radius.clamp(0, 64)) as f32;
        let (mut canvas, _) = canvas_on(hwnd, client, colors.background);
        if config.borderless {
            canvas.fill(shape, radius, config.colors.active_fill);
            canvas.ring(shape, radius, dip(2).max(2) as f32, config.colors.accent);
        } else {
            let fill = if active {
                config.colors.active_fill
            } else {
                config.colors.idle_fill
            };
            canvas.fill(shape, radius, fill);
            let stroke = if active {
                dip(2).max(2) as f32
            } else {
                dip(1).max(1) as f32
            };
            let dash = dip(6).max(4) as f32;
            let gap = dip(4).max(3) as f32;
            let border = if active {
                config.colors.accent
            } else {
                config.colors.idle_border
            };
            canvas.dashed_ring(shape, radius, stroke, dash, gap, border);
        }
        blit(dc, &canvas);

        if !config.borderless && config.show_label {
            let caption = wide(&window_text(hwnd));
            if caption.len() > 1 {
                let saved = SaveDC(dc);
                let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
                if !font.is_null() {
                    SelectObject(dc, font);
                }
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(
                    dc,
                    if active {
                        config.colors.active_label_text
                    } else {
                        config.colors.label_text
                    },
                );
                let mut metrics = TEXTMETRICW::default();
                GetTextMetricsW(dc, &mut metrics);
                let header = dip(24).max(metrics.tmHeight + dip(6));
                let inset = dip(12);
                let mut label_rect = RECT {
                    left: client.left + inset,
                    top: client.top + dip(4),
                    right: (client.right - inset).max(client.left + inset),
                    bottom: (client.top + header).min(client.bottom),
                };
                let rtl = config.rtl && GetLayout(dc) & LAYOUT_RTL == 0;
                let mut format = DT_SINGLELINE | DT_VCENTER | DT_HIDEPREFIX | DT_END_ELLIPSIS;
                if rtl {
                    format |= DT_RIGHT | DT_RTLREADING;
                }
                crate::native::draw_text(dc, caption.as_ptr(), -1, &mut label_rect, format);
                RestoreDC(dc, saved);
            }
        }
    }
}

#[derive(Clone, Copy)]
enum ChevronDirection {
    Down,
}

/// Draw a crisp vector chevron centered at `(cx, cy)` using stock `DC_PEN` (zero GDI leaks).
unsafe fn draw_chevron(
    dc: HDC,
    cx: i32,
    cy: i32,
    dpi: u32,
    color: COLORREF,
    direction: ChevronDirection,
) {
    let dip = |value| crate::layout::scale(dpi, value).max(1);
    let half = dip(4);
    let depth = dip(2).max(2);
    // SAFETY: `DC_PEN` is a stock object requiring no creation or deletion.
    unsafe {
        let prev_pen = SelectObject(dc, GetStockObject(DC_PEN));
        let prev_color = SetDCPenColor(dc, color);
        match direction {
            ChevronDirection::Down => {
                for dy in 0..=1 {
                    let pts = [
                        POINT {
                            x: cx - half,
                            y: cy - depth / 2 + dy,
                        },
                        POINT {
                            x: cx,
                            y: cy + depth / 2 + dy + 1,
                        },
                        POINT {
                            x: cx + half + 1,
                            y: cy - depth / 2 + dy - 1,
                        },
                    ];
                    Polyline(dc, pts.as_ptr(), pts.len() as i32);
                }
            }
        }
        SetDCPenColor(dc, prev_color);
        SelectObject(dc, prev_pen);
    }
}
