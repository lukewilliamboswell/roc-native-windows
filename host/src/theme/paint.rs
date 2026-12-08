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

/// Custom-draw Fluent list views, tree views, push buttons, and icon buttons.
pub(crate) fn custom_draw(lparam: LPARAM) -> Option<LRESULT> {
    // SAFETY: The caller checked NM_CUSTOMDRAW, so lparam is an NMCUSTOMDRAW.
    let details = unsafe { &*(lparam as *const NMCUSTOMDRAW) };
    let control = details.hdr.hwndFrom;
    let class = class_of(control);
    if class == Class::ListView {
        return list_draw(lparam, control);
    }
    if class == Class::TreeView {
        return tree_draw(lparam, control);
    }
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

/// Paint a crisp 2px antialiased rounded focus ring on `dc`, excluding the
/// interior so previously drawn text and glyphs are never overwritten.
unsafe fn paint_focus_ring(
    hwnd: HWND,
    dc: HDC,
    rect: RECT,
    radius: f32,
    bg: COLORREF,
    focus_color: COLORREF,
    dpi: u32,
) {
    let width = rect.right - rect.left;
    let height = rect.bottom - rect.top;
    if dc.is_null() || width < 4 || height < 4 {
        return;
    }
    let stroke = crate::layout::scale(dpi, 2).max(2) as f32;
    let stroke_px = stroke.ceil() as i32;
    let corner = (radius.ceil() as i32)
        .max(stroke_px)
        .min(width / 2)
        .min(height / 2);
    // SAFETY: SaveDC/RestoreDC and ExcludeClipRect operate on this live paint DC
    // without allocating any GDI handles.
    unsafe {
        let saved = SaveDC(dc);
        if width > corner * 2 && height > stroke_px * 2 {
            ExcludeClipRect(
                dc,
                rect.left + corner,
                rect.top + stroke_px,
                rect.right - corner,
                rect.bottom - stroke_px,
            );
        }
        if width > stroke_px * 2 && height > corner * 2 {
            ExcludeClipRect(
                dc,
                rect.left + stroke_px,
                rect.top + corner,
                rect.right - stroke_px,
                rect.bottom - corner,
            );
        }
        let strips = [
            RECT {
                left: rect.left,
                top: rect.top,
                right: rect.right,
                bottom: (rect.top + corner).min(rect.bottom),
            },
            RECT {
                left: rect.left,
                top: (rect.bottom - corner).max(rect.top + corner),
                right: rect.right,
                bottom: rect.bottom,
            },
            RECT {
                left: rect.left,
                top: rect.top + corner,
                right: (rect.left + stroke_px).min(rect.right),
                bottom: (rect.bottom - corner).max(rect.top + corner),
            },
            RECT {
                left: (rect.right - stroke_px).max(rect.left + stroke_px),
                top: rect.top + corner,
                right: rect.right,
                bottom: (rect.bottom - corner).max(rect.top + corner),
            },
        ];
        for strip in strips {
            if strip.right > strip.left && strip.bottom > strip.top {
                let (mut canvas, _) = canvas_on(hwnd, strip, bg);
                canvas.ring(rect, radius, stroke, focus_color);
                blit(dc, &canvas);
            }
        }
        RestoreDC(dc, saved);
    }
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

/// Modern Fluent report row custom draw: rounded selection + accent bar,
/// hover highlight, subtle row hairlines, semantic tones, and pill badges.
/// The grid's focus rectangle still draws after paint (`CDDS_POSTPAINT`).
fn list_draw(lparam: LPARAM, control: HWND) -> Option<LRESULT> {
    let list = list_colors(control)?;

    // SAFETY: List views send the extended custom-draw payload.
    let draw = unsafe { &mut *(lparam as *mut NMLVCUSTOMDRAW) };
    match draw.nmcd.dwDrawStage {
        CDDS_PREPAINT => Some((CDRF_NOTIFYITEMDRAW | CDRF_NOTIFYPOSTPAINT) as LRESULT),
        CDDS_ITEMPREPAINT => {
            let row = draw.nmcd.dwItemSpec;
            // SAFETY: The list view is live and the item index is its own.
            let state = unsafe {
                SendMessageW(
                    control,
                    LVM_GETITEMSTATE,
                    row,
                    (LVIS_SELECTED | LVIS_FOCUSED) as LPARAM,
                )
            } as u32;
            let selected = state & LVIS_SELECTED != 0;
            let focused = state & LVIS_FOCUSED != 0;
            if list.high_contrast {
                if !row_has_pill(control, row)
                    && !row_has_heat(control, row)
                    && !list_any_tabular(control)
                {
                    return Some(CDRF_DODEFAULT as LRESULT);
                }
                // SAFETY: The DC belongs to the list view's paint cycle.
                unsafe { paint_high_contrast_list_row(control, &draw.nmcd, selected, focused) };
                return Some(CDRF_SKIPDEFAULT as LRESULT);
            }
            let hovered = hovered_row(control) == Some(row);
            // SAFETY: The DC belongs to the list view's paint cycle.
            unsafe {
                paint_fluent_list_row(control, &draw.nmcd, list, selected, focused, hovered);
            }
            Some(CDRF_SKIPDEFAULT as LRESULT)
        }
        // Let the grid draw its range after the rows.
        CDDS_POSTPAINT => None,
        _ => None,
    }
}

/// Paint one modern Fluent report row: field background, 1px hairline divider,
/// rounded selection/hover highlight + accent indicator bar, per-cell semantic
/// foregrounds, antialiased pill badges, and focus cue.
unsafe fn paint_fluent_list_row(
    control: HWND,
    details: &NMCUSTOMDRAW,
    list: ListColors,
    selected: bool,
    focused: bool,
    hovered: bool,
) {
    // SAFETY: The list view is live; buffers and RECTs are valid for each message.
    unsafe {
        let dc = details.hdc;
        let row = details.dwItemSpec;
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut bounds = RECT {
            left: LVIR_BOUNDS as i32,
            ..RECT::default()
        };
        if SendMessageW(
            control,
            LVM_GETITEMRECT,
            row,
            (&mut bounds as *mut RECT) as LPARAM,
        ) == 0
        {
            return;
        }
        let mut client = RECT::default();
        GetClientRect(control, &mut client);
        let row_right = bounds.right.max(client.right);
        let full_row = RECT {
            right: row_right,
            ..bounds
        };
        fill_rect(dc, &full_row, list.field);

        let content_bottom = (bounds.bottom - 1).max(bounds.top);
        let divider = RECT {
            left: bounds.left,
            top: content_bottom,
            right: row_right,
            bottom: bounds.bottom,
        };
        fill_rect(dc, &divider, list.divider);

        let control_focused = GetFocus() == control;
        let rtl =
            list.rtl || (GetWindowLongPtrW(control, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING != 0);
        let inset_x = dip(4);
        let inset_y = dip(2);
        let highlight = RECT {
            left: bounds.left + inset_x,
            top: bounds.top + inset_y,
            right: (row_right - inset_x).max(bounds.left + inset_x),
            bottom: (content_bottom - inset_y).max(bounds.top + inset_y),
        };
        let row_bg = if selected
            && highlight.right > highlight.left
            && highlight.bottom > highlight.top
        {
            let fill = if control_focused {
                list.selected_fill
            } else {
                list.selected_inactive
            };
            let mut canvas = Canvas::new(highlight, list.field);
            let row_radius = if list.square {
                dip(1).max(1) as f32
            } else {
                dip(4) as f32
            };
            canvas.fill(highlight, row_radius, fill);
            let bar_w = dip(3).max(2);
            let highlight_h = highlight.bottom - highlight.top;
            let bar_h = ((highlight_h * 56) / 100).max(dip(12).min(highlight_h));
            let bar_top = highlight.top + (highlight_h - bar_h) / 2;
            let bar = if rtl {
                RECT {
                    left: highlight.right - bar_w,
                    top: bar_top,
                    right: highlight.right,
                    bottom: bar_top + bar_h,
                }
            } else {
                RECT {
                    left: highlight.left,
                    top: bar_top,
                    right: highlight.left + bar_w,
                    bottom: bar_top + bar_h,
                }
            };
            let bar_radius = if list.square { 0.0 } else { bar_w as f32 / 2.0 };
            canvas.fill(bar, bar_radius, list.accent_bar);
            blit(dc, &canvas);
            fill
        } else if hovered && highlight.right > highlight.left && highlight.bottom > highlight.top {
            let mut canvas = Canvas::new(highlight, list.field);
            let row_radius = if list.square {
                dip(1).max(1) as f32
            } else {
                dip(4) as f32
            };
            canvas.fill(highlight, row_radius, list.hover);
            blit(dc, &canvas);
            list.hover
        } else {
            list.field
        };

        let header = SendMessageW(control, LVM_GETHEADER, 0, 0) as HWND;
        let columns = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let saved = SaveDC(dc);
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);

        let semantic = if selected && control_focused {
            &list.selected_semantic
        } else {
            &list.semantic
        };
        let pad = dip(10);
        let row_h = (content_bottom - bounds.top).max(1);

        for column in 0..columns {
            let mut cell = RECT {
                top: column as i32,
                left: LVIR_BOUNDS as i32,
                ..RECT::default()
            };
            if SendMessageW(
                control,
                LVM_GETSUBITEMRECT,
                row,
                (&mut cell as *mut RECT) as LPARAM,
            ) == 0
            {
                continue;
            }
            if column == 0 {
                cell.right = cell.left + SendMessageW(control, LVM_GETCOLUMNWIDTH, 0, 0) as i32;
            }
            cell.bottom = content_bottom;
            let subitem_rect = cell;
            let lead = if column == 0 { dip(12) } else { pad };
            if rtl {
                cell.left += pad;
                cell.right -= lead;
            } else {
                cell.left += lead;
                cell.right -= pad;
            }
            if subitem_rect.right <= subitem_rect.left {
                continue;
            }

            let mut buffer = [0u16; 512];
            let mut item = LVITEMW {
                iSubItem: column as i32,
                pszText: buffer.as_mut_ptr(),
                cchTextMax: buffer.len() as i32,
                ..LVITEMW::default()
            };
            let len = SendMessageW(
                control,
                LVM_GETITEMTEXTW,
                row,
                (&mut item as *mut LVITEMW) as LPARAM,
            )
            .clamp(0, buffer.len() as isize) as usize;

            let mut info = LVCOLUMNW {
                mask: LVCF_FMT,
                ..LVCOLUMNW::default()
            };
            SendMessageW(
                control,
                LVM_GETCOLUMNW,
                column,
                (&mut info as *mut LVCOLUMNW) as LPARAM,
            );
            let justify = info.fmt & LVCFMT_JUSTIFYMASK;
            let style = list_cell_style(control, row, column);
            let tabular = list_column_tabular(control, column);

            if let Some(level) = style.heat_level()
                && len > 0
            {
                let heat = list.heat[level.min(list.heat.len() - 1)];
                let heat_rect = RECT {
                    left: subitem_rect.left + 1,
                    top: bounds.top + 1,
                    right: (subitem_rect.right - 1).max(subitem_rect.left + 1),
                    bottom: (content_bottom - 1).max(bounds.top + 1),
                };
                if heat_rect.right > heat_rect.left && heat_rect.bottom > heat_rect.top {
                    fill_rect(dc, &heat_rect, heat.fill);
                    if selected {
                        let outline = if control_focused {
                            list.accent_bar
                        } else {
                            list.selected_inactive
                        };
                        let top_line = RECT {
                            bottom: (heat_rect.top + 1).min(heat_rect.bottom),
                            ..heat_rect
                        };
                        let bottom_line = RECT {
                            top: (heat_rect.bottom - 1).max(heat_rect.top),
                            ..heat_rect
                        };
                        fill_rect(dc, &top_line, outline);
                        fill_rect(dc, &bottom_line, outline);
                    }
                }
                if cell.right > cell.left {
                    SetTextColor(dc, heat.text);
                    let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                    format |= match justify {
                        LVCFMT_RIGHT => DT_RIGHT,
                        LVCFMT_CENTER => DT_CENTER,
                        _ => DT_LEFT,
                    };
                    if rtl {
                        format |= DT_RTLREADING;
                    }
                    if tabular {
                        draw_tabular_text(dc, &buffer[..len], cell, format);
                    } else {
                        crate::native::draw_text(
                            dc,
                            buffer.as_ptr(),
                            len as i32,
                            &mut cell,
                            format,
                        );
                    }
                }
            } else if style.is_pill() && len > 0 && cell.right > cell.left {
                let mut measured = RECT::default();
                crate::native::draw_text(
                    dc,
                    buffer.as_ptr(),
                    len as i32,
                    &mut measured,
                    DT_SINGLELINE | DT_NOPREFIX | DT_CALCRECT,
                );
                let text_w = (measured.right - measured.left).max(0);
                let text_h = (measured.bottom - measured.top).max(1);
                let avail_w = (cell.right - cell.left).max(0);
                let pill_h = (text_h + dip(6))
                    .min((row_h - dip(6)).max(text_h))
                    .min(row_h)
                    .max(1);
                let pill_w = (text_w + dip(16)).min(avail_w).max(0);
                if pill_w > 0 {
                    let pill_left = match justify {
                        LVCFMT_RIGHT => cell.right - pill_w,
                        LVCFMT_CENTER => cell.left + (avail_w - pill_w) / 2,
                        _ => cell.left,
                    };
                    let pill_top = bounds.top + (row_h - pill_h) / 2;
                    let pill_rect = RECT {
                        left: pill_left,
                        top: pill_top,
                        right: pill_left + pill_w,
                        bottom: pill_top + pill_h,
                    };
                    let pill_colors = semantic.pill[style.tone.index()];
                    let mut canvas = Canvas::new(pill_rect, row_bg);
                    let pill_radius = if list.square {
                        dip(1).max(1) as f32
                    } else {
                        pill_h as f32 / 2.0
                    };
                    canvas.fill(pill_rect, pill_radius, pill_colors.fill);
                    blit(dc, &canvas);

                    SetTextColor(dc, pill_colors.text);
                    let h_inset = dip(8).min(pill_w / 4);
                    let mut label_rect = RECT {
                        left: pill_rect.left + h_inset,
                        right: pill_rect.right - h_inset,
                        ..pill_rect
                    };
                    let mut pill_fmt =
                        DT_SINGLELINE | DT_VCENTER | DT_CENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                    if rtl {
                        pill_fmt |= DT_RTLREADING;
                    }
                    if tabular {
                        draw_tabular_text(dc, &buffer[..len], label_rect, pill_fmt);
                    } else {
                        crate::native::draw_text(
                            dc,
                            buffer.as_ptr(),
                            len as i32,
                            &mut label_rect,
                            pill_fmt,
                        );
                    }
                }
            } else if cell.right > cell.left {
                SetTextColor(dc, semantic.text[style.tone.index()]);
                let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                format |= match justify {
                    LVCFMT_RIGHT => DT_RIGHT,
                    LVCFMT_CENTER => DT_CENTER,
                    _ => DT_LEFT,
                };
                if rtl {
                    format |= DT_RTLREADING;
                }
                if tabular {
                    draw_tabular_text(dc, &buffer[..len], cell, format);
                } else {
                    crate::native::draw_text(dc, buffer.as_ptr(), len as i32, &mut cell, format);
                }
            }
        }
        RestoreDC(dc, saved);
        if focused && control_focused && focus_cues(control) {
            paint_focus_ring(
                control,
                dc,
                highlight,
                dip(4) as f32,
                row_bg,
                semantic.text[0],
                dpi,
            );
        }
    }
}

/// High Contrast report row containing pill cells: uses paired system colors
/// (`COLOR_WINDOW`/`COLOR_WINDOWTEXT` and `COLOR_HIGHLIGHT`/`COLOR_HIGHLIGHTTEXT`)
/// and draws a crisp 1px pill outline instead of a colored tint.
unsafe fn paint_high_contrast_list_row(
    control: HWND,
    details: &NMCUSTOMDRAW,
    selected: bool,
    focused: bool,
) {
    // SAFETY: The list view is live; buffers and RECTs are valid for each message.
    unsafe {
        let dc = details.hdc;
        let row = details.dwItemSpec;
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut bounds = RECT {
            left: LVIR_BOUNDS as i32,
            ..RECT::default()
        };
        if SendMessageW(
            control,
            LVM_GETITEMRECT,
            row,
            (&mut bounds as *mut RECT) as LPARAM,
        ) == 0
        {
            return;
        }
        let (fill, text) = if selected {
            (
                GetSysColor(COLOR_HIGHLIGHT),
                GetSysColor(COLOR_HIGHLIGHTTEXT),
            )
        } else {
            (GetSysColor(COLOR_WINDOW), GetSysColor(COLOR_WINDOWTEXT))
        };
        fill_rect(dc, &bounds, fill);

        let header = SendMessageW(control, LVM_GETHEADER, 0, 0) as HWND;
        let columns = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let pad = dip(10);
        let saved = SaveDC(dc);
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, text);
        let rtl = GetWindowLongPtrW(control, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING != 0;
        let row_h = (bounds.bottom - bounds.top).max(1);

        for column in 0..columns {
            let mut cell = RECT {
                top: column as i32,
                left: LVIR_BOUNDS as i32,
                ..RECT::default()
            };
            if SendMessageW(
                control,
                LVM_GETSUBITEMRECT,
                row,
                (&mut cell as *mut RECT) as LPARAM,
            ) == 0
            {
                continue;
            }
            if column == 0 {
                cell.right = cell.left + SendMessageW(control, LVM_GETCOLUMNWIDTH, 0, 0) as i32;
            }
            let subitem_rect = cell;
            cell.left += pad;
            cell.right -= pad;
            if subitem_rect.right <= subitem_rect.left {
                continue;
            }
            let mut buffer = [0u16; 512];
            let mut item = LVITEMW {
                iSubItem: column as i32,
                pszText: buffer.as_mut_ptr(),
                cchTextMax: buffer.len() as i32,
                ..LVITEMW::default()
            };
            let len = SendMessageW(
                control,
                LVM_GETITEMTEXTW,
                row,
                (&mut item as *mut LVITEMW) as LPARAM,
            )
            .clamp(0, buffer.len() as isize) as usize;
            let mut info = LVCOLUMNW {
                mask: LVCF_FMT,
                ..LVCOLUMNW::default()
            };
            SendMessageW(
                control,
                LVM_GETCOLUMNW,
                column,
                (&mut info as *mut LVCOLUMNW) as LPARAM,
            );
            let justify = info.fmt & LVCFMT_JUSTIFYMASK;
            let style = list_cell_style(control, row, column);
            let tabular = list_column_tabular(control, column);
            if style.heat_level().is_some() && len > 0 {
                let heat_rect = RECT {
                    left: subitem_rect.left + 1,
                    top: bounds.top + 1,
                    right: (subitem_rect.right - 1).max(subitem_rect.left + 1),
                    bottom: (bounds.bottom - 1).max(bounds.top + 1),
                };
                if heat_rect.right > heat_rect.left && heat_rect.bottom > heat_rect.top {
                    frame_rect(dc, &heat_rect, text);
                }
                if cell.right > cell.left {
                    let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                    format |= match justify {
                        LVCFMT_RIGHT => DT_RIGHT,
                        LVCFMT_CENTER => DT_CENTER,
                        _ => DT_LEFT,
                    };
                    if rtl {
                        format |= DT_RTLREADING;
                    }
                    if tabular {
                        draw_tabular_text(dc, &buffer[..len], cell, format);
                    } else {
                        crate::native::draw_text(
                            dc,
                            buffer.as_ptr(),
                            len as i32,
                            &mut cell,
                            format,
                        );
                    }
                }
            } else if style.is_pill() && len > 0 && cell.right > cell.left {
                let mut measured = RECT::default();
                crate::native::draw_text(
                    dc,
                    buffer.as_ptr(),
                    len as i32,
                    &mut measured,
                    DT_SINGLELINE | DT_NOPREFIX | DT_CALCRECT,
                );
                let text_w = (measured.right - measured.left).max(0);
                let text_h = (measured.bottom - measured.top).max(1);
                let avail_w = (cell.right - cell.left).max(0);
                let pill_h = (text_h + dip(6))
                    .min((row_h - dip(6)).max(text_h))
                    .min(row_h)
                    .max(1);
                let pill_w = (text_w + dip(16)).min(avail_w).max(0);
                if pill_w > 0 {
                    let pill_left = match justify {
                        LVCFMT_RIGHT => cell.right - pill_w,
                        LVCFMT_CENTER => cell.left + (avail_w - pill_w) / 2,
                        _ => cell.left,
                    };
                    let pill_top = bounds.top + (row_h - pill_h) / 2;
                    let pill_rect = RECT {
                        left: pill_left,
                        top: pill_top,
                        right: pill_left + pill_w,
                        bottom: pill_top + pill_h,
                    };
                    let mut canvas = Canvas::new(pill_rect, fill);
                    canvas.ring(pill_rect, pill_h as f32 / 2.0, dip(1).max(1) as f32, text);
                    blit(dc, &canvas);
                    let h_inset = dip(8).min(pill_w / 4);
                    let mut label_rect = RECT {
                        left: pill_rect.left + h_inset,
                        right: pill_rect.right - h_inset,
                        ..pill_rect
                    };
                    let pill_fmt =
                        DT_SINGLELINE | DT_VCENTER | DT_CENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                    if tabular {
                        draw_tabular_text(dc, &buffer[..len], label_rect, pill_fmt);
                    } else {
                        crate::native::draw_text(
                            dc,
                            buffer.as_ptr(),
                            len as i32,
                            &mut label_rect,
                            pill_fmt,
                        );
                    }
                }
            } else if cell.right > cell.left {
                let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                format |= match justify {
                    LVCFMT_RIGHT => DT_RIGHT,
                    LVCFMT_CENTER => DT_CENTER,
                    _ => DT_LEFT,
                };
                if rtl {
                    format |= DT_RTLREADING;
                }
                if tabular {
                    draw_tabular_text(dc, &buffer[..len], cell, format);
                } else {
                    crate::native::draw_text(dc, buffer.as_ptr(), len as i32, &mut cell, format);
                }
            }
        }
        RestoreDC(dc, saved);
        if focused && GetFocus() == control && focus_cues(control) {
            SetTextColor(dc, text);
            SetBkColor(dc, fill);
            DrawFocusRect(dc, &bounds);
        }
    }
}

/// The dark list view theme rules every column through the body; Fluent
/// lists have no column lines, so paint them over with the field.
unsafe fn erase_column_lines(control: HWND, dc: HDC, background: COLORREF) {
    // SAFETY: The list view and its header are live on this thread.
    unsafe {
        let header = SendMessageW(control, LVM_GETHEADER, 0, 0) as HWND;
        let mut client = RECT::default();
        GetClientRect(control, &mut client);
        let mut top = client.top;
        let mut frame = RECT::default();
        if !header.is_null() && GetWindowRect(header, &mut frame) != 0 {
            top += frame.bottom - frame.top;
        }
        let rows = SendMessageW(control, LVM_GETITEMCOUNT, 0, 0).max(0) as usize;
        if rows > 0 {
            let mut last = RECT {
                left: LVIR_BOUNDS as i32,
                ..RECT::default()
            };
            if SendMessageW(
                control,
                LVM_GETITEMRECT,
                rows - 1,
                (&mut last as *mut RECT) as LPARAM,
            ) != 0
            {
                top = top.max(last.bottom);
            }
        }
        if top >= client.bottom {
            return;
        }
        let columns = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        for column in 0..columns {
            let mut item = RECT::default();
            if SendMessageW(
                header,
                HDM_GETITEMRECT,
                column,
                (&mut item as *mut RECT) as LPARAM,
            ) == 0
            {
                continue;
            }
            let line = RECT {
                left: item.right - 2,
                top,
                right: item.right + 1,
                bottom: client.bottom,
            };
            let pixel = GetPixel(dc, item.right - 2, client.bottom - 1);
            if pixel != background && pixel != CLR_INVALID {
                fill_rect(dc, &line, background);
            }
        }
    }
}

/// The horizontal boxes of a Fluent tree row at nesting depth `level`:
/// its chevron, its icon when the tree reserves `icon` pixels for one, and
/// its label, in reading order from the row's start edge.
struct TreeRow {
    chevron: RECT,
    icon: Option<RECT>,
    label: RECT,
}

fn tree_row_geometry(
    bounds: RECT,
    level: i32,
    indent: i32,
    dpi: u32,
    rtl: bool,
    icon: Option<i32>,
) -> TreeRow {
    let dip = |value| crate::layout::scale(dpi, value);
    let chev_w = dip(16).max(12);
    let lead = dip(8) + level.max(0) * indent;
    let gap = dip(4);
    let icon_gap = dip(8);
    let pad_end = dip(8);
    let row = |left: i32, right: i32| RECT {
        left,
        top: bounds.top,
        right,
        bottom: bounds.bottom,
    };
    if rtl {
        let chev_right = (bounds.right - lead).max(bounds.left);
        let chev_left = (chev_right - chev_w).max(bounds.left);
        let mut end = chev_left - gap;
        let icon = icon.map(|edge| {
            let right = end.max(bounds.left);
            end = right - edge - icon_gap;
            row((right - edge).max(bounds.left), right)
        });
        TreeRow {
            chevron: row(chev_left, chev_right),
            icon,
            label: row(bounds.left + pad_end, end.max(bounds.left + pad_end)),
        }
    } else {
        let chev_left = bounds.left + lead;
        let chev_right = (chev_left + chev_w).min(bounds.right);
        let mut start = chev_right + gap;
        let icon = icon.map(|edge| {
            let left = start.min(bounds.right);
            start = left + edge + icon_gap;
            row(left, (left + edge).min(bounds.right))
        });
        TreeRow {
            chevron: row(chev_left, chev_right),
            icon,
            label: row(start.min(bounds.right), (bounds.right - pad_end).max(start)),
        }
    }
}

/// The tree's icon image list and the edge of its icons, if it has one.
fn tree_images(control: HWND) -> Option<(HIMAGELIST, i32)> {
    // SAFETY: Plain queries of a live tree view and its image list.
    unsafe {
        let himl = SendMessageW(control, TVM_GETIMAGELIST, TVSIL_NORMAL as usize, 0);
        if himl == 0 {
            return None;
        }
        let (mut width, mut height) = (0, 0);
        ImageList_GetIconSize(himl, &mut width, &mut height);
        (width > 0).then_some((himl, width))
    }
}

/// Draw the glyph a tree item's blank image slot stands for, where the
/// native tree drew the slot, in the item's native text color. High
/// Contrast trees paint natively and take their glyphs this way.
unsafe fn paint_native_tree_glyph(
    control: HWND,
    draw: &NMTVCUSTOMDRAW,
    selection: Option<Selection>,
) {
    // SAFETY: The DC and item handle come from this live tree's paint cycle.
    unsafe {
        let hitem = draw.nmcd.dwItemSpec as HTREEITEM;
        let mut item = TVITEMW {
            mask: TVIF_IMAGE | TVIF_STATE,
            hItem: hitem,
            stateMask: TVIS_SELECTED,
            ..TVITEMW::default()
        };
        SendMessageW(
            control,
            TVM_GETITEMW,
            0,
            (&mut item as *mut TVITEMW) as LPARAM,
        );
        let Some((glyph, font)) = tree_glyph(control, item.iImage) else {
            return;
        };
        let Some((_, edge)) = tree_images(control) else {
            return;
        };
        let mut text = RECT::default();
        std::ptr::write_unaligned((&mut text as *mut RECT).cast::<HTREEITEM>(), hitem);
        if SendMessageW(
            control,
            TVM_GETITEMRECT,
            1,
            (&mut text as *mut RECT) as LPARAM,
        ) == 0
        {
            return;
        }
        // The native tree draws the image `edge` pixels wide, three
        // pixels before the text.
        let right = text.left - 3;
        let rect = RECT {
            left: right - edge,
            top: text.top,
            right,
            bottom: text.bottom,
        };
        let focused = GetFocus() == control;
        let color = if IsWindowEnabled(control) == 0 {
            GetSysColor(COLOR_GRAYTEXT)
        } else if item.state & TVIS_SELECTED != 0 {
            match selection {
                Some(selection) => selected_colors(control, selection).1,
                None if focused => GetSysColor(COLOR_HIGHLIGHTTEXT),
                None => GetSysColor(COLOR_WINDOWTEXT),
            }
        } else {
            match SendMessageW(control, TVM_GETTEXTCOLOR, 0, 0) as i32 {
                -1 => GetSysColor(COLOR_WINDOWTEXT),
                color => color as COLORREF,
            }
        };
        // The native row leaves its selection fill as the text background.
        let previous = SetBkMode(draw.nmcd.hdc, TRANSPARENT as i32);
        draw_glyph(draw.nmcd.hdc, glyph, font, color, rect);
        SetBkMode(draw.nmcd.hdc, previous);
    }
}

fn tree_draw(lparam: LPARAM, control: HWND) -> Option<LRESULT> {
    if let Some(fc) = field_colors(control) {
        // SAFETY: Tree views send the extended custom-draw payload.
        let draw = unsafe { &mut *(lparam as *mut NMTVCUSTOMDRAW) };
        return match draw.nmcd.dwDrawStage {
            CDDS_PREPAINT => Some(CDRF_NOTIFYITEMDRAW as LRESULT),
            CDDS_ITEMPREPAINT => {
                // SAFETY: The DC and item handle come from this live tree's paint cycle.
                unsafe { paint_fluent_tree_row(control, draw, fc) };
                Some(CDRF_SKIPDEFAULT as LRESULT)
            }
            _ => None,
        };
    }
    let selection = selection(control);
    let glyphs = has_tree_glyphs(control);
    if selection.is_none() && !glyphs {
        return None;
    }
    // SAFETY: Tree views send the extended custom-draw payload.
    let draw = unsafe { &mut *(lparam as *mut NMTVCUSTOMDRAW) };
    match draw.nmcd.dwDrawStage {
        CDDS_PREPAINT => Some(CDRF_NOTIFYITEMDRAW as LRESULT),
        CDDS_ITEMPREPAINT => {
            if let Some(selection) = selection
                && draw.nmcd.uItemState & CDIS_SELECTED != 0
            {
                let (fill, text) = selected_colors(control, selection);
                draw.clrText = text;
                draw.clrTextBk = fill;
                draw.nmcd.uItemState &= !(CDIS_SELECTED | CDIS_HOT);
                fill_rect(draw.nmcd.hdc, &draw.nmcd.rc, fill);
            }
            let post = if glyphs { CDRF_NOTIFYPOSTPAINT } else { 0 };
            Some((CDRF_DODEFAULT | post) as LRESULT)
        }
        CDDS_ITEMPOSTPAINT => {
            // SAFETY: The DC and item handle come from this live tree's paint cycle.
            unsafe { paint_native_tree_glyph(control, draw, selection) };
            Some(CDRF_DODEFAULT as LRESULT)
        }
        _ => None,
    }
}

/// Paint one modern Windows 11 Explorer-style tree row: full-row field fill,
/// rounded hover/selected pill + leading accent indicator bar, crisp antialiased
/// expand/collapse chevron, clean label text, and rounded focus ring.
unsafe fn paint_fluent_tree_row(control: HWND, draw: &NMTVCUSTOMDRAW, fc: FieldColors) {
    // SAFETY: The tree view and paint DC belong to this UI thread.
    unsafe {
        let dc = draw.nmcd.hdc;
        let hitem = draw.nmcd.dwItemSpec as HTREEITEM;
        let mut client = RECT::default();
        GetClientRect(control, &mut client);
        let bounds = RECT {
            left: draw.nmcd.rc.left.min(client.left),
            top: draw.nmcd.rc.top,
            right: draw.nmcd.rc.right.max(client.right),
            bottom: draw.nmcd.rc.bottom,
        };
        if bounds.right <= bounds.left || bounds.bottom <= bounds.top {
            return;
        }
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let rtl = (fc.rtl
            || GetWindowLongPtrW(control, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING != 0)
            && GetLayout(dc) & LAYOUT_RTL == 0;
        let selected = draw.nmcd.uItemState & CDIS_SELECTED != 0;
        let focused = draw.nmcd.uItemState & CDIS_FOCUS != 0;
        let control_focused = GetFocus() == control;
        let hovered = field_hovered_item(control) == Some(hitem);
        let enabled = IsWindowEnabled(control) != 0;

        let mut text_buf = [0u16; 260];
        let mut item = TVITEMW {
            mask: TVIF_TEXT | TVIF_STATE | TVIF_IMAGE,
            hItem: hitem,
            pszText: text_buf.as_mut_ptr(),
            cchTextMax: text_buf.len() as i32,
            stateMask: TVIS_EXPANDED,
            ..TVITEMW::default()
        };
        SendMessageW(
            control,
            TVM_GETITEMW,
            0,
            (&mut item as *mut TVITEMW) as LPARAM,
        );
        let has_children = SendMessageW(control, TVM_GETNEXTITEM, TVGN_CHILD as usize, hitem) != 0;
        let expanded = item.state & TVIS_EXPANDED != 0;
        let indent = (SendMessageW(control, TVM_GETINDENT, 0, 0) as i32).clamp(dip(14), dip(24));
        let images = tree_images(control);
        let TreeRow {
            chevron: chevron_rect,
            icon: icon_rect,
            label: mut label_rect,
        } = tree_row_geometry(
            bounds,
            draw.iLevel,
            indent,
            dpi,
            rtl,
            images.map(|(_, edge)| edge),
        );

        let inset_x = dip(4);
        let inset_y = dip(2);
        let highlight = RECT {
            left: bounds.left + inset_x,
            top: bounds.top + inset_y,
            right: (bounds.right - inset_x).max(bounds.left + inset_x),
            bottom: (bounds.bottom - inset_y).max(bounds.top + inset_y),
        };
        let mut canvas = Canvas::new(bounds, fc.fill);
        let row_bg = if selected
            && highlight.right > highlight.left
            && highlight.bottom > highlight.top
        {
            let pill_fill = if control_focused {
                fc.selected_fill
            } else {
                fc.selected_inactive
            };
            canvas.fill(highlight, dip(4) as f32, pill_fill);
            let bar_w = dip(3).max(2);
            let hh = highlight.bottom - highlight.top;
            let bar_h = ((hh * 56) / 100).max(dip(12).min(hh));
            let bar_top = highlight.top + (hh - bar_h) / 2;
            let bar = if rtl {
                RECT {
                    left: highlight.right - bar_w,
                    top: bar_top,
                    right: highlight.right,
                    bottom: bar_top + bar_h,
                }
            } else {
                RECT {
                    left: highlight.left,
                    top: bar_top,
                    right: highlight.left + bar_w,
                    bottom: bar_top + bar_h,
                }
            };
            canvas.fill(bar, bar_w as f32 / 2.0, fc.accent);
            pill_fill
        } else if hovered && highlight.right > highlight.left && highlight.bottom > highlight.top {
            canvas.fill(highlight, dip(4) as f32, fc.hover_row);
            fc.hover_row
        } else {
            fc.fill
        };

        if has_children && chevron_rect.right > chevron_rect.left {
            let cx = (chevron_rect.left + chevron_rect.right) as f32 / 2.0;
            let cy = (chevron_rect.top + chevron_rect.bottom) as f32 / 2.0;
            let r = (dip(3) as f32).max(2.5);
            let stroke_w = (dip(1) as f32 * 1.35).max(1.3);
            let chev_color = if !enabled {
                mix(fc.muted_text, fc.fill, 45)
            } else if selected || hovered {
                fc.text
            } else {
                fc.muted_text
            };
            let pts = if expanded {
                // Downward chevron (v)
                [
                    (cx - r, cy - r * 0.45),
                    (cx, cy + r * 0.55),
                    (cx + r, cy - r * 0.45),
                ]
            } else if rtl {
                // Leftward chevron (<) in RTL
                [
                    (cx + r * 0.45, cy - r),
                    (cx - r * 0.55, cy),
                    (cx + r * 0.45, cy + r),
                ]
            } else {
                // Rightward chevron (>)
                [
                    (cx - r * 0.45, cy - r),
                    (cx + r * 0.55, cy),
                    (cx - r * 0.45, cy + r),
                ]
            };
            canvas.polyline(&pts, stroke_w, chev_color);
        }
        blit(dc, &canvas);

        let text_color = if enabled {
            fc.text
        } else {
            mix(fc.text, fc.fill, 45)
        };
        if let (Some((himl, edge)), Some(icon)) = (images, icon_rect)
            && icon.right > icon.left
        {
            // The icon is decorative: it takes the label's color, and an
            // asset fades toward the row like disabled text.
            if let Some((glyph, font)) = tree_glyph(control, item.iImage) {
                let previous = SetBkMode(dc, TRANSPARENT as i32);
                draw_glyph(dc, glyph, font, text_color, icon);
                SetBkMode(dc, previous);
            } else if item.iImage > 0 {
                let y = icon.top + (icon.bottom - icon.top - edge) / 2;
                const NONE: COLORREF = CLR_NONE as COLORREF;
                let (style, blend) = if enabled {
                    (ILD_TRANSPARENT, NONE)
                } else {
                    (ILD_TRANSPARENT | ILD_BLEND50, row_bg)
                };
                ImageList_DrawEx(
                    himl,
                    item.iImage,
                    dc,
                    icon.left,
                    y,
                    edge,
                    edge,
                    NONE,
                    blend,
                    style,
                );
            }
        }

        let text_len = text_buf
            .iter()
            .position(|&unit| unit == 0)
            .unwrap_or(text_buf.len());
        if text_len > 0 && label_rect.right > label_rect.left {
            let saved = SaveDC(dc);
            let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
            if !font.is_null() {
                SelectObject(dc, font);
            }
            SetBkMode(dc, TRANSPARENT as i32);
            SetTextColor(dc, text_color);
            let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
            if rtl {
                format |= DT_RIGHT | DT_RTLREADING;
            }
            crate::native::draw_text(
                dc,
                text_buf.as_ptr(),
                text_len as i32,
                &mut label_rect,
                format,
            );
            RestoreDC(dc, saved);
        }

        if focused && control_focused && focus_cues(control) {
            paint_focus_ring(control, dc, highlight, dip(4) as f32, row_bg, fc.focus, dpi);
        }
    }
}

/// Focused lists fill selected rows with the accent; others use the muted
/// mix, as Windows does for inactive selection.
fn selected_colors(control: HWND, selection: Selection) -> (COLORREF, COLORREF) {
    // SAFETY: GetFocus only reads this thread's focus.
    if unsafe { GetFocus() } == control {
        (selection.fill, selection.text)
    } else {
        (selection.muted, selection.muted_text)
    }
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

/// Subclass a list view's header control so it keeps Fluent 32 DIP height
/// and releases its theme properties on destroy.
pub(crate) fn attach_header(hwnd: HWND) {
    // SAFETY: The callback is static and the header HWND belongs to this thread.
    unsafe { SetWindowSubclass(hwnd, Some(header_proc), 0x6864, 0) };
    crate::native::count_paints(hwnd);
}

unsafe fn header_hit_item(hwnd: HWND, lparam: LPARAM) -> Option<usize> {
    let mut hit = HDHITTESTINFO {
        pt: POINT {
            x: i32::from((lparam & 0xffff) as u16 as i16),
            y: i32::from(((lparam >> 16) & 0xffff) as u16 as i16),
        },
        flags: 0,
        iItem: -1,
    };
    // SAFETY: `hwnd` is a live SysHeader32 on this UI thread.
    let index = unsafe {
        SendMessageW(
            hwnd,
            HDM_HITTEST,
            0,
            (&mut hit as *mut HDHITTESTINFO) as LPARAM,
        )
    };
    (index >= 0 && hit.flags & HHT_ONHEADER != 0).then_some(index as usize)
}

unsafe extern "system" fn header_proc(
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
            RemoveWindowSubclass(hwnd, Some(header_proc), id);
            return DefSubclassProc(hwnd, message, wparam, lparam);
        }
        if let Some((colors, rtl)) = header_colors(hwnd) {
            match message {
                HDM_LAYOUT if lparam != 0 => {
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    if result != 0 {
                        let layout = &mut *(lparam as *mut HDLAYOUT);
                        if !layout.pwpos.is_null() && !layout.prc.is_null() {
                            let min_h = crate::layout::scale(dpi(hwnd), 32);
                            let pwpos = &mut *layout.pwpos;
                            let prc = &mut *layout.prc;
                            if pwpos.cy < min_h {
                                let delta = min_h - pwpos.cy;
                                pwpos.cy = min_h;
                                prc.top += delta;
                            }
                        }
                    }
                    return result;
                }
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let _paint = crate::work::paint(hwnd as usize);
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    buffered(hwnd, dc, |target| paint_header(hwnd, target, colors, rtl));
                    EndPaint(hwnd, &paint);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    paint_header(hwnd, wparam as HDC, colors, rtl);
                    return 0;
                }
                WM_MOUSEMOVE => {
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    let hot = header_hit_item(hwnd, lparam);
                    let (changed, arm_leave) = set_header_hot(hwnd, hot);
                    if arm_leave {
                        let mut track = TRACKMOUSEEVENT {
                            cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
                            dwFlags: TME_LEAVE,
                            hwndTrack: hwnd,
                            dwHoverTime: 0,
                        };
                        TrackMouseEvent(&mut track);
                    }
                    if changed {
                        crate::native::invalidate(hwnd, false);
                    }
                    return result;
                }
                WM_MOUSELEAVE => {
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    if leave_header_hot(hwnd) {
                        crate::native::invalidate(hwnd, false);
                    }
                    return result;
                }
                WM_LBUTTONDOWN => {
                    let pressed = header_hit_item(hwnd, lparam);
                    if set_header_pressed(hwnd, pressed) {
                        crate::native::invalidate(hwnd, false);
                    }
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    if GetCapture() != hwnd && set_header_pressed(hwnd, None) {
                        crate::native::invalidate(hwnd, false);
                    }
                    return result;
                }
                WM_LBUTTONUP | WM_CAPTURECHANGED => {
                    if set_header_pressed(hwnd, None) {
                        crate::native::invalidate(hwnd, false);
                    }
                }
                HDM_SETITEMW | HDM_INSERTITEMW | HDM_DELETEITEM | HDM_SETORDERARRAY => {
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    crate::native::invalidate(hwnd, false);
                    return result;
                }
                _ => {}
            }
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

/// Paint every column header directly in Fluent colors: a flat fill with subtle
/// hover/pressed state, full-width bottom hairline, subtle vertical dividers,
/// crisp text with alignment/RTL/ellipsis, and sort chevron. Painting directly
/// in `header_proc` completely bypasses Windows 11 `DarkMode_ItemsView`
/// buffered theme transitions that can drop `NM_CUSTOMDRAW` text until hover.
unsafe fn paint_header(header: HWND, dc: HDC, colors: HeaderColors, rtl: bool) {
    if dc.is_null() {
        return;
    }
    // SAFETY: `header` and `dc` are live on this UI thread for this paint cycle.
    unsafe {
        let mut client = RECT::default();
        GetClientRect(header, &mut client);
        if client.right <= client.left || client.bottom <= client.top {
            return;
        }
        let dpi = dpi(header);
        let dip = |value| crate::layout::scale(dpi, value);

        // Flat fill across the full header strip and a 1px bottom hairline.
        fill_rect(dc, &client, colors.fill);
        let bottom_rule = RECT {
            top: (client.bottom - 1).max(client.top),
            ..client
        };
        fill_rect(dc, &bottom_rule, colors.line);

        let interaction = header_interaction(header);
        let count = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let saved = SaveDC(dc);
        let font = SendMessageW(header, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, colors.text);

        let pad = dip(10);
        for index in 0..count {
            let mut rect = RECT::default();
            if SendMessageW(
                header,
                HDM_GETITEMRECT,
                index,
                (&mut rect as *mut RECT) as LPARAM,
            ) == 0
                || rect.right <= rect.left
                || rect.bottom <= rect.top
            {
                continue;
            }
            let fill = if interaction.pressed_item == Some(index) {
                mix(colors.fill, colors.text, 10)
            } else if interaction.hot_item == Some(index) {
                mix(colors.fill, colors.text, 5)
            } else {
                colors.fill
            };
            let body = RECT {
                bottom: (rect.bottom - 1).max(rect.top),
                ..rect
            };
            fill_rect(dc, &body, fill);
            let rule = RECT {
                top: (rect.bottom - 1).max(rect.top),
                ..rect
            };
            fill_rect(dc, &rule, colors.line);

            if rect.right < client.right {
                let divider = RECT {
                    left: rect.right - 1,
                    top: rect.top + dip(6),
                    right: rect.right,
                    bottom: (rect.bottom - dip(6)).max(rect.top + dip(6)),
                };
                fill_rect(dc, &divider, colors.line);
            }

            let mut text = [0u16; 260];
            let mut info = HDITEMW {
                mask: HDI_TEXT | HDI_FORMAT,
                pszText: text.as_mut_ptr(),
                cchTextMax: text.len() as i32,
                ..HDITEMW::default()
            };
            SendMessageW(
                header,
                HDM_GETITEMW,
                index,
                (&mut info as *mut HDITEMW) as LPARAM,
            );

            let format = info.fmt;
            let mut format_flags = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
            format_flags |= if format & HDF_CENTER != 0 {
                DT_CENTER
            } else if format & HDF_RIGHT != 0 {
                DT_RIGHT
            } else {
                DT_LEFT
            };
            if rtl {
                format_flags |= DT_RTLREADING;
            }
            let lead = if index == 0 { dip(12) } else { pad };
            let mut label = if rtl {
                RECT {
                    left: rect.left + pad,
                    right: rect.right - lead,
                    ..rect
                }
            } else {
                RECT {
                    left: rect.left + lead,
                    right: rect.right - pad,
                    ..rect
                }
            };
            if label.right > label.left {
                crate::native::draw_text(dc, text.as_ptr(), -1, &mut label, format_flags);
            }

            if format & (HDF_SORTUP | HDF_SORTDOWN) != 0 {
                // A small chevron centered above the label, as in Explorer.
                let center = (rect.left + rect.right) / 2;
                let (width, height) = (dip(4), dip(2).max(2));
                let top = rect.top + dip(2);
                let up = format & HDF_SORTUP != 0;
                let (tip, base) = if up {
                    (top, top + height)
                } else {
                    (top + height, top)
                };
                let previous = SelectObject(dc, GetStockObject(DC_PEN));
                let previous_color = SetDCPenColor(dc, colors.text);
                let points = [
                    POINT {
                        x: center - width,
                        y: base,
                    },
                    POINT { x: center, y: tip },
                    POINT {
                        x: center + width + 1,
                        y: base + if up { 1 } else { -1 },
                    },
                ];
                Polyline(dc, points.as_ptr(), points.len() as i32);
                SetDCPenColor(dc, previous_color);
                SelectObject(dc, previous);
            }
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

unsafe fn invalidate_list_row(hwnd: HWND, row: usize) {
    let mut bounds = RECT {
        left: LVIR_BOUNDS as i32,
        ..RECT::default()
    };
    // SAFETY: The live ListView writes the row's client bounding rectangle.
    if unsafe {
        SendMessageW(
            hwnd,
            LVM_GETITEMRECT,
            row,
            (&mut bounds as *mut RECT) as LPARAM,
        )
    } != 0
    {
        let mut client = RECT::default();
        // SAFETY: `hwnd` is live on this thread.
        unsafe { GetClientRect(hwnd, &mut client) };
        bounds.right = bounds.right.max(client.right);
        crate::native::invalidate_rect(hwnd, &bounds, false);
    }
}

unsafe fn invalidate_tree_item(hwnd: HWND, hitem: HTREEITEM) {
    let mut bounds = RECT::default();
    // TVM_GETITEMRECT takes the HTREEITEM in the first pointer-sized bytes of the RECT.
    // SAFETY: `bounds` is at least pointer-sized (16 bytes >= 8 bytes) and live for the call.
    unsafe {
        std::ptr::write_unaligned((&mut bounds as *mut RECT).cast::<HTREEITEM>(), hitem);
        if SendMessageW(
            hwnd,
            TVM_GETITEMRECT,
            0,
            (&mut bounds as *mut RECT) as LPARAM,
        ) != 0
        {
            crate::native::invalidate_rect(hwnd, &bounds, false);
        }
    }
}

fn arm_mouse_leave(hwnd: HWND) {
    let mut track = TRACKMOUSEEVENT {
        cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
        dwFlags: TME_LEAVE,
        hwndTrack: hwnd,
        dwHoverTime: 0,
    };
    // SAFETY: `hwnd` is live on this UI thread and `track` is sized correctly.
    unsafe { TrackMouseEvent(&mut track) };
}

unsafe fn tree_item_level(hwnd: HWND, mut item: HTREEITEM) -> i32 {
    let mut level = 0;
    // SAFETY: TVM_GETNEXTITEM reads the live tree hierarchy on this thread.
    unsafe {
        while let parent = SendMessageW(hwnd, TVM_GETNEXTITEM, TVGN_PARENT as usize, item)
            && parent != 0
        {
            level += 1;
            item = parent;
        }
    }
    level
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
        } else if message == WM_MOUSEMOVE && has_fluent_list(hwnd) {
            let mut hit = LVHITTESTINFO {
                pt: POINT {
                    x: (lparam as i16) as i32,
                    y: ((lparam >> 16) as i16) as i32,
                },
                ..LVHITTESTINFO::default()
            };
            let index = SendMessageW(
                hwnd,
                LVM_HITTEST,
                0,
                (&mut hit as *mut LVHITTESTINFO) as LPARAM,
            );
            let next = usize::try_from(index).ok();
            if let Some((previous, arm_leave)) = update_hover(hwnd, next) {
                if previous != next {
                    if let Some(row) = previous {
                        invalidate_list_row(hwnd, row);
                    }
                    if let Some(row) = next {
                        invalidate_list_row(hwnd, row);
                    }
                }
                if arm_leave {
                    arm_mouse_leave(hwnd);
                }
            }
        } else if message == WM_MOUSELEAVE && has_fluent_list(hwnd) {
            if let Some(previous) = leave_hover(hwnd) {
                invalidate_list_row(hwnd, previous);
            }
        } else if matches!(
            message,
            WM_MOUSEMOVE | WM_MOUSELEAVE | WM_LBUTTONDOWN | WM_SETFOCUS | WM_KILLFOCUS
        ) && has_fluent_field(hwnd)
        {
            match (class_of(hwnd), message) {
                (Class::Edit, WM_MOUSEMOVE) => {
                    let (changed, arm_leave) = set_field_hover(hwnd, true);
                    if arm_leave {
                        arm_mouse_leave(hwnd);
                    }
                    if changed {
                        crate::native::redraw(hwnd, RDW_FRAME | RDW_INVALIDATE);
                    }
                }
                (Class::Edit, WM_MOUSELEAVE) => {
                    if leave_field_hover(hwnd) {
                        crate::native::redraw(hwnd, RDW_FRAME | RDW_INVALIDATE);
                    }
                }
                (Class::Edit, WM_SETFOCUS | WM_KILLFOCUS) => {
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    crate::native::redraw(hwnd, RDW_FRAME | RDW_INVALIDATE);
                    return result;
                }
                (Class::TreeView, WM_MOUSEMOVE) => {
                    let mut hit = TVHITTESTINFO {
                        pt: POINT {
                            x: (lparam as i16) as i32,
                            y: ((lparam >> 16) as i16) as i32,
                        },
                        ..TVHITTESTINFO::default()
                    };
                    let item = SendMessageW(
                        hwnd,
                        TVM_HITTEST,
                        0,
                        (&mut hit as *mut TVHITTESTINFO) as LPARAM,
                    );
                    let next = (item != 0).then_some(item);
                    if let Some((previous, arm_leave)) = update_field_hovered_item(hwnd, next) {
                        if previous != next {
                            if let Some(old) = previous {
                                invalidate_tree_item(hwnd, old);
                            }
                            if let Some(curr) = next {
                                invalidate_tree_item(hwnd, curr);
                            }
                        }
                        if arm_leave {
                            arm_mouse_leave(hwnd);
                        }
                    }
                }
                (Class::TreeView, WM_MOUSELEAVE) => {
                    if let Some(previous) = leave_field_hovered_item(hwnd) {
                        invalidate_tree_item(hwnd, previous);
                    }
                }
                (Class::TreeView, WM_LBUTTONDOWN) => {
                    let x = (lparam as i16) as i32;
                    let y = ((lparam >> 16) as i16) as i32;
                    let mut hit = TVHITTESTINFO {
                        pt: POINT { x, y },
                        ..TVHITTESTINFO::default()
                    };
                    let hitem = SendMessageW(
                        hwnd,
                        TVM_HITTEST,
                        0,
                        (&mut hit as *mut TVHITTESTINFO) as LPARAM,
                    );
                    if hitem != 0
                        && hit.flags & TVHT_ONITEMBUTTON == 0
                        && SendMessageW(hwnd, TVM_GETNEXTITEM, TVGN_CHILD as usize, hitem) != 0
                        && let Some(fc) = field_colors(hwnd)
                    {
                        let mut bounds = RECT::default();
                        std::ptr::write_unaligned(
                            (&mut bounds as *mut RECT).cast::<HTREEITEM>(),
                            hitem,
                        );
                        if SendMessageW(
                            hwnd,
                            TVM_GETITEMRECT,
                            0,
                            (&mut bounds as *mut RECT) as LPARAM,
                        ) != 0
                        {
                            let dpi = dpi(hwnd);
                            let dip = |value| crate::layout::scale(dpi, value);
                            let indent = (SendMessageW(hwnd, TVM_GETINDENT, 0, 0) as i32)
                                .clamp(dip(14), dip(24));
                            let level = tree_item_level(hwnd, hitem);
                            let rtl = fc.rtl
                                || GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING
                                    != 0;
                            let chevron =
                                tree_row_geometry(bounds, level, indent, dpi, rtl, None).chevron;
                            if x >= chevron.left && x < chevron.right {
                                // Trigger native expand/collapse via double-click on the item's
                                // text rect so TVN_ITEMEXPANDINGW / TVN_ITEMEXPANDEDW always fire.
                                let mut text_rect = RECT::default();
                                std::ptr::write_unaligned(
                                    (&mut text_rect as *mut RECT).cast::<HTREEITEM>(),
                                    hitem,
                                );
                                if SendMessageW(
                                    hwnd,
                                    TVM_GETITEMRECT,
                                    1,
                                    (&mut text_rect as *mut RECT) as LPARAM,
                                ) != 0
                                {
                                    let tx = (text_rect.left + text_rect.right) / 2;
                                    let ty = (text_rect.top + text_rect.bottom) / 2;
                                    let packed =
                                        ((ty as u32 & 0xffff) << 16) | (tx as u32 & 0xffff);
                                    return DefSubclassProc(
                                        hwnd,
                                        WM_LBUTTONDBLCLK,
                                        wparam,
                                        packed as LPARAM,
                                    );
                                }
                            }
                        }
                    }
                }
                _ => {}
            }
        } else if !matches!(
            message,
            WM_NCPAINT | WM_PAINT | WM_PRINTCLIENT | WM_PRINT | WM_ERASEBKGND
        ) {
            // Mouse, keyboard and list messages pass straight through.
        } else if let Some(colors) = colors(hwnd) {
            let class = class_of(hwnd);
            let drop_cfg = (class == Class::Button)
                .then(|| drop_target(hwnd))
                .flatten();
            let field_cfg = field_colors(hwnd);
            let status_fluent = class == Class::Status && !colors.high_contrast;
            // Group boxes leave their interior unpainted, so they are filled
            // in both schemes. Fluent drop targets and status bars custom-paint
            // in both light and dark outside High Contrast.
            let group = class == Class::Button;
            let painted = group || status_fluent;
            let fluent_list = class == Class::ListView && has_fluent_list(hwnd);
            let fluent_edit = class == Class::Edit && field_cfg.is_some();
            let fluent_box_edge = class == Class::TreeView && field_cfg.is_some();
            let flat_edge =
                !painted && (colors.dark || fluent_list || fluent_edit || fluent_box_edge);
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
                        if let Some(fc) = field_cfg.filter(|_| fluent_edit) {
                            paint_edit_frame(hwnd, dc, fc, colors);
                        } else {
                            paint_edge(hwnd, dc, colors, fluent_list || fluent_box_edge);
                        }
                        ReleaseDC(hwnd, dc);
                    }
                    return 0;
                }
                WM_PAINT | WM_PRINTCLIENT if colors.dark && class == Class::ListView => {
                    let _paint = (message == WM_PAINT).then(|| crate::work::paint(hwnd as usize));
                    // The dark list theme rules every column below items after
                    // custom draw ends, so render first and then erase the rules.
                    let render = |dc: HDC| {
                        DefSubclassProc(
                            hwnd,
                            WM_PRINTCLIENT,
                            dc as WPARAM,
                            (PRF_CLIENT | PRF_ERASEBKGND) as LPARAM,
                        );
                        erase_column_lines(hwnd, dc, colors.background);
                    };
                    if message == WM_PAINT {
                        let mut paint = PAINTSTRUCT::default();
                        let dc = BeginPaint(hwnd, &mut paint);
                        buffered(hwnd, dc, render);
                        EndPaint(hwnd, &paint);
                    } else {
                        render(wparam as HDC);
                    }
                    return 0;
                }
                WM_PRINT if flat_edge && lparam & PRF_NONCLIENT as LPARAM != 0 => {
                    // Captures print the frame without WM_NCPAINT.
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    if let Some(fc) = field_cfg.filter(|_| fluent_edit) {
                        paint_edit_frame(hwnd, wparam as HDC, fc, colors);
                    } else {
                        paint_edge(hwnd, wparam as HDC, colors, fluent_list || fluent_box_edge);
                    }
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

/// Paint a Fluent 4 DIP rounded border in the non-client frame of `Edit` /
/// `TextArea` / `DatePicker` / `TimePicker`, with rest bottom elevation stroke,
/// hover tint, 2px accent bottom focus bar, or 2px critical bottom bar when invalid.
unsafe fn paint_edit_frame(hwnd: HWND, dc: HDC, fc: FieldColors, colors: Colors) {
    // SAFETY: The DC is this live control's window or print DC; clip state is restored.
    unsafe {
        if dc.is_null() || GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_CLIENTEDGE == 0 {
            return;
        }
        let mut rect = RECT::default();
        GetWindowRect(hwnd, &mut rect);
        OffsetRect(&mut rect, -rect.left, -rect.top);
        let width = rect.right - rect.left;
        let height = rect.bottom - rect.top;
        if width < 6 || height < 6 {
            return;
        }
        let dpi = dpi(hwnd);
        let dip = |value| crate::layout::scale(dpi, value);
        let radius = if fc.square {
            dip(1).max(1) as f32
        } else {
            dip(4) as f32
        };
        let stroke = dip(1).max(1) as f32;
        let accent_stroke = dip(2).max(2) as f32;
        let enabled = IsWindowEnabled(hwnd) != 0;
        let focused = enabled && GetFocus() == hwnd;
        let invalid = field_invalid(hwnd);
        let hovered = enabled && field_hovered(hwnd);

        let inner_fill = if !enabled && colors.dark {
            colors_of_root(hwnd).map_or(fc.outer, |root| root.background)
        } else {
            fc.fill
        };
        let (border, bottom) = if invalid {
            (fc.critical, Some((accent_stroke, fc.critical)))
        } else if !enabled {
            (mix(fc.outer, fc.text, 16), None)
        } else if focused {
            (fc.border, Some((accent_stroke, fc.accent)))
        } else if hovered {
            (fc.border_hover, Some((stroke, fc.bottom_border)))
        } else {
            (fc.border, Some((stroke, fc.bottom_border)))
        };

        let edge_px = 2;
        let corner = (radius.ceil() as i32)
            .max(accent_stroke.ceil() as i32)
            .max(edge_px)
            .min(width / 2)
            .min(height / 2);

        let saved = SaveDC(dc);
        // Preserve the entire client interior and vertical scrollbar, leaving
        // only the 2px client edge and tiny 4-corner rounding squares unclipped.
        if width > corner * 2 && height > edge_px * 2 {
            ExcludeClipRect(dc, corner, edge_px, width - corner, height - edge_px);
        }
        if width > edge_px * 2 && height > corner * 2 {
            ExcludeClipRect(dc, edge_px, corner, width - edge_px, height - corner);
        }

        let strips = [
            RECT {
                left: 0,
                top: 0,
                right: width,
                bottom: corner,
            },
            RECT {
                left: 0,
                top: (height - corner).max(corner),
                right: width,
                bottom: height,
            },
            RECT {
                left: 0,
                top: corner,
                right: edge_px,
                bottom: (height - corner).max(corner),
            },
            RECT {
                left: (width - edge_px).max(edge_px),
                top: corner,
                right: width,
                bottom: (height - corner).max(corner),
            },
        ];
        for strip in strips {
            if strip.right > strip.left && strip.bottom > strip.top {
                let mut canvas = Canvas::new(strip, fc.outer);
                canvas.fill(rect, radius, inner_fill);
                canvas.ring(rect, radius, stroke, border);
                if let Some((bottom_w, bottom_color)) = bottom {
                    canvas.bottom_stroke(rect, radius, bottom_w, bottom_color);
                }
                blit(dc, &canvas);
            }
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
unsafe fn paint_edge(hwnd: HWND, dc: HDC, colors: Colors, fluent_list: bool) {
    // SAFETY: The DC is live for this paint cycle; DC_BRUSH is a stock object.
    unsafe {
        if dc.is_null() || GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32 & WS_EX_CLIENTEDGE == 0 {
            return;
        }
        let mut rect = RECT::default();
        GetWindowRect(hwnd, &mut rect);
        OffsetRect(&mut rect, -rect.left, -rect.top);
        let weight = if fluent_list {
            if colors.dark { 22 } else { 16 }
        } else {
            35
        };
        frame_rect(dc, &rect, mix(colors.background, colors.foreground, weight));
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
