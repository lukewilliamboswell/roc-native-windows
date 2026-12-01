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

/// Fill a window's client area with its palette background.
/// Transparent toolbars forward their erase with their own DC, so the
/// DC's window picks the brush.
pub(crate) fn erase(hwnd: HWND, dc: HDC) -> bool {
    // SAFETY: WindowFromDC only inspects the DC.
    let source = unsafe { WindowFromDC(dc) };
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

/// Fill toolbars with their container, and draw checkbox, radio and
/// toolbar text in palette colors when they differ from the system's.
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
    if !matches!(class, Class::Trackbar | Class::Toolbar | Class::Button) {
        return None;
    }
    let colors = inherited_colors(control)?;
    if class == Class::Trackbar {
        return slider_draw(details, control, colors);
    }
    if class == Class::Toolbar {
        return Some(match details.dwDrawStage {
            CDDS_PREPAINT => {
                // A flat toolbar otherwise shows its own fill on panels.
                if !colors.brush.is_null() {
                    // SAFETY: The paint DC and client rectangle are live.
                    unsafe { FillRect(details.hdc, &details.rc, colors.brush) };
                }
                if colors.custom() {
                    CDRF_NOTIFYITEMDRAW as LRESULT
                } else {
                    CDRF_DODEFAULT as LRESULT
                }
            }
            CDDS_ITEMPREPAINT => {
                // SAFETY: Toolbars send the extended custom-draw payload.
                let toolbar = unsafe { &mut *(lparam as *mut NMTBCUSTOMDRAW) };
                toolbar.clrText = if details.uItemState & CDIS_DISABLED != 0 {
                    mix(colors.foreground, colors.background, 45)
                } else {
                    colors.foreground
                };
                toolbar.clrTextHighlight = colors.foreground;
                toolbar.clrBtnFace = colors.background;
                toolbar.clrBtnHighlight = mix(colors.background, colors.foreground, 12);
                toolbar.clrHighlightHotTrack = mix(colors.background, colors.foreground, 12);
                // Themed toolbars draw system text unless told to use these.
                (CDRF_DODEFAULT | TBCDRF_USECDCOLORS) as LRESULT
            }
            _ => CDRF_DODEFAULT as LRESULT,
        });
    }
    if class != Class::Button || details.dwDrawStage != CDDS_PREPAINT {
        return None;
    }
    if let Some(switch) = switch_colors(control) {
        // SAFETY: The DC and rectangle come from the button's paint cycle.
        unsafe { paint_switch(control, details, colors, switch) };
        return Some(CDRF_SKIPDEFAULT as LRESULT);
    }
    // SAFETY: The control is a live button on this thread.
    let style = unsafe { GetWindowLongPtrW(control, GWL_STYLE) } as u32;
    let kind = style & BS_TYPEMASK as u32;
    if kind == BS_PUSHBUTTON as u32 || kind == BS_DEFPUSHBUTTON as u32 {
        // SAFETY: As above.
        let enabled = unsafe { IsWindowEnabled(control) } != 0;
        let face = if enabled {
            accent_button(control).map(ButtonPaint::Accent)
        } else {
            disabled_face(control).map(ButtonPaint::Disabled)
        }?;
        // SAFETY: The DC and rectangle come from the button's paint cycle.
        unsafe { paint_button(control, details, colors, face) };
        return Some(CDRF_SKIPDEFAULT as LRESULT);
    }
    if !colors.custom() {
        return None;
    }
    let part = match style & BS_TYPEMASK as u32 {
        kind if kind == BS_CHECKBOX as u32
            || kind == BS_AUTOCHECKBOX as u32
            || kind == BS_3STATE as u32
            || kind == BS_AUTO3STATE as u32 =>
        {
            BP_CHECKBOX
        }
        kind if kind == BS_RADIOBUTTON as u32 || kind == BS_AUTORADIOBUTTON as u32 => {
            BP_RADIOBUTTON
        }
        _ => return None,
    };
    let ux = super::uxtheme::uxtheme();
    let (open, close, draw, size_of) = (ux.open?, ux.close?, ux.draw_background?, ux.part_size?);
    // SAFETY: The DC and rectangle come from the button's paint cycle; the
    // theme handle is closed before returning.
    unsafe {
        let dc = details.hdc;
        let rect = details.rc;
        FillRect(dc, &rect, colors.brush);
        let check = SendMessageW(control, BM_GETCHECK, 0, 0) as u32;
        let item = details.uItemState;
        let offset = if item & CDIS_DISABLED != 0 {
            3
        } else if item & CDIS_SELECTED != 0 {
            2
        } else if item & CDIS_HOT != 0 {
            1
        } else {
            0
        };
        let checked = match check {
            BST_CHECKED => 4,
            BST_INDETERMINATE if part == BP_CHECKBOX => 8,
            _ => 0,
        };
        let state = CBS_UNCHECKEDNORMAL + checked + offset;
        let theme = cached_button_theme(control, colors.dark, open);
        let mut glyph = SIZE { cx: 13, cy: 13 };
        if theme != 0 {
            size_of(theme, dc, part, state, null(), TS_DRAW, &mut glyph);
        }
        let top = rect.top + (rect.bottom - rect.top - glyph.cy) / 2;
        let box_rect = RECT {
            left: rect.left,
            top,
            right: rect.left + glyph.cx,
            bottom: top + glyph.cy,
        };
        if theme != 0 {
            draw(theme, dc, part, state, &box_rect, null());
        }
        let _ = close;
        let mut text_rect = RECT {
            left: box_rect.right + (glyph.cx / 3).max(3),
            ..rect
        };
        let text = wide(&window_text(control));
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        let saved = SaveDC(dc);
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(
            dc,
            if item & CDIS_DISABLED != 0 {
                mix(colors.foreground, colors.background, 45)
            } else {
                colors.foreground
            },
        );
        let mut format = DT_SINGLELINE | DT_VCENTER;
        if item & CDIS_SHOWKEYBOARDCUES == 0 {
            format |= DT_HIDEPREFIX;
        }
        crate::native::draw_text(dc, text.as_ptr(), -1, &mut text_rect, format);
        if item & CDIS_FOCUS != 0 {
            let mut measured = text_rect;
            crate::native::draw_text(dc, text.as_ptr(), -1, &mut measured, format | DT_CALCRECT);
            let height = measured.bottom - measured.top;
            measured.top = rect.top + (rect.bottom - rect.top - height) / 2 - 1;
            measured.bottom = measured.top + height + 2;
            measured.left -= 1;
            measured.right = (measured.right + 1).min(rect.right);
            DrawFocusRect(dc, &measured);
        }
        RestoreDC(dc, saved);
    }
    Some(CDRF_SKIPDEFAULT as LRESULT)
}

unsafe fn paint_switch(control: HWND, details: &NMCUSTOMDRAW, colors: Colors, switch: Switch) {
    // SAFETY: The DC and rectangle come from the button's paint cycle and
    // the selected font is restored before returning.
    unsafe {
        let dc = details.hdc;
        let rect = details.rc;
        if !colors.brush.is_null() {
            FillRect(dc, &rect, colors.brush);
        }
        let on = SendMessageW(control, BM_GETCHECK, 0, 0) as u32 == BST_CHECKED;
        let item = details.uItemState;
        let disabled = item & CDIS_DISABLED != 0;
        let hot = !disabled && item & (CDIS_HOT | CDIS_SELECTED) != 0;
        // A mirrored DC already flips the drawing.
        let rtl = switch.rtl && GetLayout(dc) & LAYOUT_RTL == 0;
        let dpi = GetDpiForWindow(control).max(96);
        let layout = switch_layout(rect, dpi, on, hot, rtl);
        let mut palette = if switch.high_contrast {
            SwitchColors::system()
        } else {
            SwitchColors::accent(switch.on, switch.off, colors.foreground, colors.background)
        };
        if disabled {
            palette = palette.disabled(colors.background, switch.high_contrast);
        }
        let stroke = crate::layout::scale(dpi, 1).max(1) as f32;
        let track = layout.track;
        let (width, height) = (track.right - track.left, track.bottom - track.top);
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
        with_switch_pixels(&layout, palette, colors.background, on, stroke, |pixels| {
            SetDIBitsToDevice(
                dc,
                track.left,
                track.top,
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
        });
        let text = wide(&window_text(control));
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        let saved = SaveDC(dc);
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, palette.text);
        let mut format = DT_SINGLELINE | DT_VCENTER;
        if rtl {
            format |= DT_RIGHT | DT_RTLREADING;
        }
        if item & CDIS_SHOWKEYBOARDCUES == 0 {
            format |= DT_HIDEPREFIX;
        }
        let mut text_rect = layout.text;
        let labelled = text.len() > 1;
        if labelled {
            crate::native::draw_text(dc, text.as_ptr(), -1, &mut text_rect, format);
        }
        let cues = SendMessageW(control, WM_QUERYUISTATE, 0, 0) as u32;
        if item & CDIS_FOCUS != 0 && cues & UISF_HIDEFOCUS == 0 {
            let mut focus = track;
            if labelled {
                let mut measured = layout.text;
                crate::native::draw_text(
                    dc,
                    text.as_ptr(),
                    -1,
                    &mut measured,
                    format | DT_CALCRECT,
                );
                let width =
                    (measured.right - measured.left).min(layout.text.right - layout.text.left);
                if rtl {
                    focus.left = layout.text.right - width;
                } else {
                    focus.right = layout.text.left + width;
                }
            }
            let pad = crate::layout::scale(dpi, 2);
            InflateRect(&mut focus, pad, pad);
            let mut clipped = RECT::default();
            IntersectRect(&mut clipped, &focus, &rect);
            DrawFocusRect(dc, &clipped);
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

struct ButtonThemes(BTreeMap<(u32, bool), HTHEME>);

impl Drop for ButtonThemes {
    fn drop(&mut self) {
        if let Some(close) = uxtheme::uxtheme().close {
            for (_, handle) in std::mem::take(&mut self.0) {
                if handle != 0 {
                    // SAFETY: Each cached handle came from OpenThemeData on this thread.
                    unsafe { close(handle) };
                }
            }
        }
    }
}

thread_local! {
    static BUTTON_THEMES: std::cell::RefCell<ButtonThemes> =
        const { std::cell::RefCell::new(ButtonThemes(BTreeMap::new())) };
}

pub(super) fn clear_button_themes() {
    BUTTON_THEMES.with(|cache| {
        let mut cache = cache.borrow_mut();
        if let Some(close) = uxtheme::uxtheme().close {
            for (_, handle) in std::mem::take(&mut cache.0) {
                if handle != 0 {
                    // SAFETY: Each cached handle came from OpenThemeData on this thread.
                    unsafe { close(handle) };
                }
            }
        } else {
            cache.0.clear();
        }
    });
}

unsafe fn cached_button_theme(
    control: HWND,
    dark: bool,
    open: unsafe extern "system" fn(HWND, PCWSTR) -> HTHEME,
) -> HTHEME {
    let key = (dpi(control), dark);
    BUTTON_THEMES.with(|cache| {
        let mut cache = cache.borrow_mut();
        if let Some(&handle) = cache.0.get(&key) {
            return handle;
        }
        // SAFETY: `control` is a live Button HWND on this thread and the class name is static.
        let handle = unsafe { open(control, w!("Button")) };
        if handle != 0 {
            cache.0.insert(key, handle);
        }
        handle
    })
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

/// Replace the system-blue selection of a report list view with the
/// accent. The grid's focus rectangle still draws after paint.
fn list_draw(lparam: LPARAM, control: HWND) -> Option<LRESULT> {
    let selection = selection(control)?;

    // SAFETY: List views send the extended custom-draw payload.
    let draw = unsafe { &mut *(lparam as *mut NMLVCUSTOMDRAW) };
    match draw.nmcd.dwDrawStage {
        CDDS_PREPAINT => Some((CDRF_NOTIFYITEMDRAW | CDRF_NOTIFYPOSTPAINT) as LRESULT),
        CDDS_ITEMPREPAINT => {
            // SAFETY: The list view is live and the item index is its own.
            let state = unsafe {
                SendMessageW(
                    control,
                    LVM_GETITEMSTATE,
                    draw.nmcd.dwItemSpec,
                    (LVIS_SELECTED | LVIS_FOCUSED) as LPARAM,
                )
            } as u32;
            if state & LVIS_SELECTED == 0 {
                return Some(CDRF_DODEFAULT as LRESULT);
            }
            // The themed selection ignores custom colors, so selected rows
            // draw themselves.
            let (fill, text) = selected_colors(control, selection);
            // SAFETY: The DC belongs to the list view's paint cycle.
            unsafe { paint_list_row(control, &draw.nmcd, fill, text, state & LVIS_FOCUSED != 0) };
            Some(CDRF_SKIPDEFAULT as LRESULT)
        }
        // Let the grid draw its range after the rows.
        CDDS_POSTPAINT => None,
        _ => None,
    }
}

/// Paint one report row: the fill, each column's text in its column
/// alignment, and the focus rectangle when cues show.
unsafe fn paint_list_row(
    control: HWND,
    details: &NMCUSTOMDRAW,
    fill: COLORREF,
    text: COLORREF,
    focused: bool,
) {
    // SAFETY: The list view is live; buffers are sized for each message.
    unsafe {
        let dc = details.hdc;
        let row = details.dwItemSpec;
        let mut bounds = RECT {
            left: LVIR_BOUNDS as i32,
            ..RECT::default()
        };
        SendMessageW(
            control,
            LVM_GETITEMRECT,
            row,
            (&mut bounds as *mut RECT) as LPARAM,
        );
        fill_rect(dc, &bounds, fill);
        let header = SendMessageW(control, LVM_GETHEADER, 0, 0) as HWND;
        let columns = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let pad = crate::layout::scale(dpi(control), 6);
        let saved = SaveDC(dc);
        let font = SendMessageW(control, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);
        SetTextColor(dc, text);
        let rtl = GetWindowLongPtrW(control, GWL_EXSTYLE) as u32 & WS_EX_RTLREADING != 0;
        for column in 0..columns {
            let mut cell = RECT {
                top: column as i32,
                left: LVIR_LABEL as i32,
                ..RECT::default()
            };
            let found = if column == 0 {
                cell.left = LVIR_LABEL as i32;
                SendMessageW(
                    control,
                    LVM_GETITEMRECT,
                    row,
                    (&mut cell as *mut RECT) as LPARAM,
                )
            } else {
                SendMessageW(
                    control,
                    LVM_GETSUBITEMRECT,
                    row,
                    (&mut cell as *mut RECT) as LPARAM,
                )
            };
            if found == 0 {
                continue;
            }
            let mut buffer = [0u16; 512];
            let mut item = LVITEMW {
                iSubItem: column as i32,
                pszText: buffer.as_mut_ptr(),
                cchTextMax: buffer.len() as i32,
                ..LVITEMW::default()
            };
            SendMessageW(
                control,
                LVM_GETITEMTEXTW,
                row,
                (&mut item as *mut LVITEMW) as LPARAM,
            );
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
            let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
            format |= match info.fmt & LVCFMT_JUSTIFYMASK {
                LVCFMT_RIGHT => DT_RIGHT,
                LVCFMT_CENTER => DT_CENTER,
                _ => DT_LEFT,
            };
            if rtl {
                format |= DT_RTLREADING;
            }
            let lead = if column == 0 { pad / 3 } else { pad };
            cell.left += lead;
            cell.right -= pad;
            crate::native::draw_text(dc, item.pszText, -1, &mut cell, format);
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
unsafe fn erase_column_lines(
    control: HWND,
    dc: HDC,
    background: COLORREF,
    selected: Option<COLORREF>,
) {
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
            // The rule sits just inside each column's right edge.
            let line = RECT {
                left: item.right - 2,
                top,
                right: item.right + 1,
                bottom: client.bottom,
            };
            // Cover the rule only where the theme drew one: sample first.
            let pixel = GetPixel(dc, item.right - 2, client.bottom - 1);
            {
                if pixel != background && pixel != CLR_INVALID {
                    fill_rect(dc, &line, background);
                    if let Some(fill) = selected {
                        restore_selected(control, dc, &line, fill);
                    }
                }
            }
        }
    }
}

/// Repaint the selected rows' share of an erased column line.
unsafe fn restore_selected(control: HWND, dc: HDC, line: &RECT, fill: COLORREF) {
    // SAFETY: The list view is live; the RECT is writable.
    unsafe {
        let mut row = -1isize;
        loop {
            row = SendMessageW(
                control,
                LVM_GETNEXTITEM,
                row as usize,
                LVNI_SELECTED as LPARAM,
            );
            if row < 0 {
                break;
            }
            let mut bounds = RECT {
                left: LVIR_BOUNDS as i32,
                ..RECT::default()
            };
            SendMessageW(
                control,
                LVM_GETITEMRECT,
                row as usize,
                (&mut bounds as *mut RECT) as LPARAM,
            );
            let mut segment = RECT::default();
            if IntersectRect(&mut segment, line, &bounds) != 0 {
                fill_rect(dc, &segment, fill);
            }
        }
    }
}

fn tree_draw(lparam: LPARAM, control: HWND) -> Option<LRESULT> {
    let selection = selection(control)?;
    // SAFETY: Tree views send the extended custom-draw payload.
    let draw = unsafe { &mut *(lparam as *mut NMTVCUSTOMDRAW) };
    match draw.nmcd.dwDrawStage {
        CDDS_PREPAINT => Some(CDRF_NOTIFYITEMDRAW as LRESULT),
        CDDS_ITEMPREPAINT => {
            if draw.nmcd.uItemState & CDIS_SELECTED != 0 {
                let (fill, text) = selected_colors(control, selection);
                draw.clrText = text;
                draw.clrTextBk = fill;
                draw.nmcd.uItemState &= !(CDIS_SELECTED | CDIS_HOT);
                fill_rect(draw.nmcd.hdc, &draw.nmcd.rc, fill);
            }
            Some(CDRF_DODEFAULT as LRESULT)
        }
        _ => None,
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

/// A Fluent slider: a rounded track, an accent fill up to the thumb and a
/// round thumb with an accent center.
fn slider_draw(details: &NMCUSTOMDRAW, control: HWND, colors: Colors) -> Option<LRESULT> {
    let range = range(control)?;
    Some(match details.dwDrawStage {
        CDDS_PREPAINT => CDRF_NOTIFYITEMDRAW as LRESULT,
        CDDS_ITEMPREPAINT => match details.dwItemSpec as u32 {
            TBCD_CHANNEL => {
                // SAFETY: The DC comes from the trackbar's paint cycle.
                unsafe { paint_slider(control, details.hdc, colors, range) };
                CDRF_SKIPDEFAULT as LRESULT
            }
            // The channel stage draws the thumb; Fluent sliders show no ticks.
            TBCD_THUMB | TBCD_TICS => CDRF_SKIPDEFAULT as LRESULT,
            _ => CDRF_DODEFAULT as LRESULT,
        },
        _ => CDRF_DODEFAULT as LRESULT,
    })
}

unsafe fn paint_slider(control: HWND, dc: HDC, colors: Colors, range: RangeColors) {
    // SAFETY: The trackbar is live and fills the supplied rectangles.
    unsafe {
        let dpi = dpi(control);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut client = RECT::default();
        let mut channel = RECT::default();
        let mut thumb = RECT::default();
        GetClientRect(control, &mut client);
        SendMessageW(
            control,
            TBM_GETCHANNELRECT,
            0,
            (&mut channel as *mut RECT) as LPARAM,
        );
        SendMessageW(
            control,
            TBM_GETTHUMBRECT,
            0,
            (&mut thumb as *mut RECT) as LPARAM,
        );
        let enabled = IsWindowEnabled(control) != 0;
        let pressed = enabled && GetCapture() == control;
        let mut cursor = POINT::default();
        GetCursorPos(&mut cursor);
        ScreenToClient(control, &mut cursor);
        let hot = enabled && PtInRect(&thumb, cursor) != 0;
        let dim = |color| {
            if enabled {
                color
            } else {
                mix(color, colors.background, 45)
            }
        };
        let middle = (channel.top + channel.bottom) / 2;
        let height = dip(4);
        let track = RECT {
            left: channel.left,
            top: middle - height / 2,
            right: channel.right,
            bottom: middle - height / 2 + height,
        };
        let style = GetWindowLongPtrW(control, GWL_STYLE) as u32;
        let mut canvas = Canvas::new(client, colors.background);
        let round = height as f32 / 2.0;
        canvas.fill(track, round, dim(range.track));
        canvas.fill(
            slider_fill(track, thumb, style & TBS_REVERSED != 0),
            round,
            dim(range.fill),
        );
        let size = dip(20).min(client.bottom - client.top);
        let center = (thumb.left + thumb.right) / 2;
        let knob = RECT {
            left: center - size / 2,
            top: middle - size / 2,
            right: center - size / 2 + size,
            bottom: middle - size / 2 + size,
        };
        let radius = size as f32 / 2.0;
        canvas.fill(knob, radius, dim(range.thumb));
        canvas.ring(knob, radius, dip(1).max(1) as f32, dim(range.track));
        let dot = dip(if pressed {
            8
        } else if hot {
            12
        } else {
            10
        });
        let inner = RECT {
            left: center - dot / 2,
            top: middle - dot / 2,
            right: center - dot / 2 + dot,
            bottom: middle - dot / 2 + dot,
        };
        canvas.fill(inner, dot as f32 / 2.0, dim(range.fill));
        blit(dc, &canvas);
    }
}

pub(crate) enum ButtonPaint {
    Accent((AccentButton, bool)),
    Disabled((ButtonFace, bool)),
}

/// A Fluent push button over the native BUTTON: 4 DIP corners, accent or
/// disabled fill, centered icon and text, and an inner focus ring.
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
        let (fill, border, text, rtl) = match face {
            ButtonPaint::Accent((accent, rtl)) => (
                if pressed {
                    accent.pressed
                } else if hot {
                    accent.hover
                } else {
                    accent.fill
                },
                None,
                accent.text,
                rtl,
            ),
            ButtonPaint::Disabled((face, rtl)) => (face.fill, Some(face.border), face.text, rtl),
        };
        let mut canvas = Canvas::new(rect, colors.background);
        let mut shape = rect;
        InflateRect(&mut shape, -1, -1);
        let radius = dip(4) as f32;
        let stroke = dip(1).max(1) as f32;
        canvas.fill(shape, radius, fill);
        if let Some(border) = border {
            canvas.ring(shape, radius, stroke, border);
        }
        if item & CDIS_FOCUS != 0 && focus_cues(control) {
            let inset = dip(2) + 1;
            let mut ring = shape;
            InflateRect(&mut ring, -inset, -inset);
            canvas.ring(ring, (radius - inset as f32).max(1.0), stroke, text);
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
        let mut images = BUTTON_IMAGELIST::default();
        SendMessageW(
            control,
            BCM_GETIMAGELIST,
            0,
            (&mut images as *mut BUTTON_IMAGELIST) as LPARAM,
        );
        let (mut icon_width, mut icon_height) = (0, 0);
        if images.himl != 0 {
            ImageList_GetIconSize(images.himl, &mut icon_width, &mut icon_height);
        }
        let gap = if icon_width > 0 && text_width > 0 {
            dip(6)
        } else {
            0
        };
        let total = icon_width + gap + text_width;
        let mut left = rect.left + (rect.right - rect.left - total) / 2;
        // A mirrored DC flips the layout; otherwise right to left puts the
        // icon after the text.
        let mirrored = GetLayout(dc) & LAYOUT_RTL != 0;
        let icon_first = !rtl || mirrored;
        if icon_width > 0 {
            let x = if icon_first {
                left
            } else {
                left + text_width + gap
            };
            let y = rect.top + (rect.bottom - rect.top - icon_height) / 2;
            let blend = if matches!(face, ButtonPaint::Disabled(_)) {
                ILD_BLEND50
            } else {
                0
            };
            ImageList_Draw(images.himl, 0, dc, x, y, ILD_TRANSPARENT | blend);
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

/// Paint a progress bar's track and accent fill, or a sweeping segment
/// for a marquee. Contrast themes and the light system palette keep the
/// native bar.
pub(crate) fn attach_progress(hwnd: HWND) {
    // SAFETY: The callback is static and the HWND belongs to this thread.
    unsafe { SetWindowSubclass(hwnd, Some(progress_proc), 0x7072, 0) };
}

unsafe extern "system" fn progress_proc(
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
            RemoveWindowSubclass(hwnd, Some(progress_proc), id);
        } else if let Some(range) = range(hwnd) {
            match message {
                WM_ERASEBKGND => return 1,
                WM_PAINT => {
                    let mut paint = PAINTSTRUCT::default();
                    let dc = BeginPaint(hwnd, &mut paint);
                    buffered(hwnd, dc, |target| paint_progress(hwnd, target, range));
                    EndPaint(hwnd, &paint);
                    return 0;
                }
                WM_PRINTCLIENT => {
                    paint_progress(hwnd, wparam as HDC, range);
                    return 0;
                }
                WM_TIMER => {
                    // The native marquee timer advances our segment too.
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    if GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & PBS_MARQUEE != 0 {
                        crate::native::invalidate(hwnd, false);
                    }
                    return result;
                }
                _ => {}
            }
        }
        DefSubclassProc(hwnd, message, wparam, lparam)
    }
}

unsafe fn paint_progress(hwnd: HWND, dc: HDC, range: RangeColors) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The progress bar is live on this thread.
    unsafe {
        let background = inherited_colors(hwnd).map_or(0x00ff_ffff, |colors| colors.background);
        let dpi = dpi(hwnd);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        let middle = (client.top + client.bottom) / 2;
        let band = |height: i32| {
            let height = height.min(client.bottom - client.top).max(1);
            RECT {
                left: client.left,
                top: middle - height / 2,
                right: client.right,
                bottom: middle - height / 2 + height,
            }
        };
        let track = band(dip(2));
        let bar = band(dip(4));
        let marquee = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32 & PBS_MARQUEE != 0;
        let position = (!marquee).then(|| {
            let low = SendMessageW(hwnd, PBM_GETRANGE, 1, 0) as i32;
            let high = SendMessageW(hwnd, PBM_GETRANGE, 0, 0) as i32;
            let position = SendMessageW(hwnd, PBM_GETPOS, 0, 0) as i32;
            (position - low, high - low)
        });
        let mut canvas = Canvas::new(client, background);
        canvas.fill(track, track.bottom as f32, range.track);
        let fill = progress_fill(bar, position, GetTickCount64());
        canvas.fill(fill, (bar.bottom - bar.top) as f32 / 2.0, range.fill);
        blit(dc, &canvas);
    }
}

/// Column headers in palette colors: a flat fill, dividers, aligned text
/// and a sort chevron.
unsafe fn header_draw(details: &NMCUSTOMDRAW) -> Option<LRESULT> {
    let header = details.hdr.hwndFrom;
    let (colors, rtl) = header_colors(header)?;
    let dc = details.hdc;
    let dpi = dpi(header);
    let dip = |value| crate::layout::scale(dpi, value);
    // SAFETY: The DC and rectangles come from the header's paint cycle and
    // the selected font is restored before returning.
    unsafe {
        match details.dwDrawStage {
            CDDS_PREPAINT => {
                fill_rect(dc, &details.rc, colors.fill);
                let rule = RECT {
                    top: details.rc.bottom - 1,
                    ..details.rc
                };
                fill_rect(dc, &rule, colors.line);
                Some((CDRF_NOTIFYITEMDRAW | CDRF_NOTIFYPOSTPAINT) as LRESULT)
            }
            CDDS_POSTPAINT => {
                // The header fills the space past its last column itself.
                let count = SendMessageW(header, HDM_GETITEMCOUNT, 0, 0).max(0) as usize;
                let mut end = details.rc.left;
                for index in 0..count {
                    let mut item = RECT::default();
                    if SendMessageW(
                        header,
                        HDM_GETITEMRECT,
                        index,
                        (&mut item as *mut RECT) as LPARAM,
                    ) != 0
                    {
                        end = end.max(item.right);
                    }
                }
                if end < details.rc.right {
                    let rest = RECT {
                        left: end,
                        bottom: details.rc.bottom - 1,
                        ..details.rc
                    };
                    fill_rect(dc, &rest, colors.fill);
                }
                Some(CDRF_DODEFAULT as LRESULT)
            }
            CDDS_ITEMPREPAINT => {
                let rect = details.rc;
                let item = details.uItemState;
                let fill = if item & CDIS_SELECTED != 0 {
                    mix(colors.fill, colors.text, 14)
                } else if item & CDIS_HOT != 0 {
                    mix(colors.fill, colors.text, 7)
                } else {
                    colors.fill
                };
                fill_rect(
                    dc,
                    &RECT {
                        bottom: rect.bottom - 1,
                        ..rect
                    },
                    fill,
                );
                let divider = RECT {
                    left: rect.right - 1,
                    top: rect.top + dip(4),
                    right: rect.right,
                    bottom: rect.bottom - dip(4),
                };
                fill_rect(dc, &divider, colors.line);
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
                    details.dwItemSpec,
                    (&mut info as *mut HDITEMW) as LPARAM,
                );
                let saved = SaveDC(dc);
                let font = SendMessageW(header, WM_GETFONT, 0, 0) as HFONT;
                if !font.is_null() {
                    SelectObject(dc, font);
                }
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(dc, colors.text);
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
                let mut label = RECT {
                    left: rect.left + dip(8),
                    right: rect.right - dip(8),
                    ..rect
                };
                crate::native::draw_text(dc, text.as_ptr(), -1, &mut label, format_flags);
                if format & (HDF_SORTUP | HDF_SORTDOWN) != 0 {
                    // A small chevron centered above the label, as in Explorer.
                    let center = (rect.left + rect.right) / 2;
                    let (width, height) = (dip(4), dip(2).max(2));
                    let top = rect.top + dip(1);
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
                RestoreDC(dc, saved);
                Some(CDRF_SKIPDEFAULT as LRESULT)
            }
            _ => Some(CDRF_DODEFAULT as LRESULT),
        }
    }
}

/// Owner-drawn list boxes and dropdowns: palette colors, the accent or
/// system selection and a focus rectangle.
pub(crate) fn draw_item(lparam: LPARAM) -> Option<LRESULT> {
    // SAFETY: The caller checked WM_DRAWITEM, so lparam is a DRAWITEMSTRUCT.
    let item = unsafe { &*(lparam as *const DRAWITEMSTRUCT) };
    if item.CtlType != ODT_LISTBOX && item.CtlType != ODT_COMBOBOX {
        return None;
    }
    let control = item.hwndItem;
    let combo = item.CtlType == ODT_COMBOBOX;
    // SAFETY: GetSysColor has no preconditions.
    let system = |index| unsafe { GetSysColor(index) };
    let colors = inherited_colors(control);
    let (background, foreground) = colors
        .map_or((system(COLOR_WINDOW), system(COLOR_WINDOWTEXT)), |colors| {
            (colors.background, colors.foreground)
        });
    let state = item.itemState;
    let field = state & ODS_COMBOBOXEDIT != 0;
    let selected = state & ODS_SELECTED != 0;
    let disabled = state & ODS_DISABLED != 0;
    let accent = selection(control);
    let (fill, text) = if selected && !disabled {
        match accent {
            // An open dropdown always has the keyboard.
            Some(colors) if combo => (colors.fill, colors.text),
            Some(colors) => selected_colors(control, colors),
            None => (system(COLOR_HIGHLIGHT), system(COLOR_HIGHLIGHTTEXT)),
        }
    } else if disabled {
        let gray = if colors.is_some_and(|colors| colors.custom()) {
            mix(foreground, background, 45)
        } else {
            system(COLOR_GRAYTEXT)
        };
        (background, gray)
    } else {
        (background, foreground)
    };
    let dc = item.hDC;
    let rect = item.rcItem;
    let dpi = dpi(control);
    // SAFETY: The DC belongs to this owner-draw call; the text buffer is
    // sized from the control's reported length.
    unsafe {
        // The themed dropdown face shows through an unselected field.
        if !(field && !selected) {
            fill_rect(dc, &rect, fill);
        }
        if item.itemID != u32::MAX {
            let (length, read) = if combo {
                (CB_GETLBTEXTLEN, CB_GETLBTEXT)
            } else {
                (LB_GETTEXTLEN, LB_GETTEXT)
            };
            let len = SendMessageW(control, length, item.itemID as usize, 0);
            if len > 0 {
                let mut buffer = vec![0u16; len as usize + 1];
                SendMessageW(
                    control,
                    read,
                    item.itemID as usize,
                    buffer.as_mut_ptr() as LPARAM,
                );
                let style = GetWindowLongPtrW(control, GWL_EXSTYLE) as u32;
                let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                if style & WS_EX_RTLREADING != 0 {
                    format |= DT_RTLREADING;
                }
                if style & WS_EX_RIGHT != 0 {
                    format |= DT_RIGHT;
                }
                let pad = crate::layout::scale(dpi, if combo { 4 } else { 3 });
                let mut text_rect = RECT {
                    left: rect.left + pad,
                    right: rect.right - pad,
                    ..rect
                };
                let saved = SaveDC(dc);
                SetBkMode(dc, TRANSPARENT as i32);
                SetTextColor(dc, text);
                crate::native::draw_text(dc, buffer.as_ptr(), -1, &mut text_rect, format);
                RestoreDC(dc, saved);
            }
        }
        if state & ODS_FOCUS != 0 && state & ODS_NOFOCUSRECT == 0 {
            SetTextColor(dc, text);
            SetBkColor(dc, fill);
            DrawFocusRect(dc, &rect);
        }
    }
    Some(1)
}

/// Owner-drawn rows keep the native heights for the font: rows as tall as
/// the text and a dropdown field two pixels taller.
pub(crate) fn owner_draw_heights(hwnd: HWND, font: HFONT, combo: bool) {
    // SAFETY: The control is live on this thread; the DC and font selection
    // are restored before returning.
    unsafe {
        let dc = GetDC(hwnd);
        if dc.is_null() {
            return;
        }
        let previous = SelectObject(dc, font);
        let mut metrics = TEXTMETRICW::default();
        GetTextMetricsW(dc, &mut metrics);
        SelectObject(dc, previous);
        ReleaseDC(hwnd, dc);
        let row = metrics.tmHeight.max(1) as LPARAM;
        if combo {
            SendMessageW(hwnd, CB_SETITEMHEIGHT, usize::MAX, row + 2);
            SendMessageW(hwnd, CB_SETITEMHEIGHT, 0, row);
        } else {
            SendMessageW(hwnd, LB_SETITEMHEIGHT, 0, row);
        }
    }
}

/// Paint group box interiors, and group boxes, tabs and status bars in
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
        } else if message == WM_MOUSEMOVE && has_tab_style(hwnd) {
            let x = (lparam & 0xffff) as i16 as i32;
            let y = ((lparam >> 16) & 0xffff) as i16 as i32;
            let mut hit = TCHITTESTINFO {
                pt: POINT { x, y },
                flags: 0,
            };
            let index = SendMessageW(
                hwnd,
                TCM_HITTEST,
                0,
                (&mut hit as *mut TCHITTESTINFO) as LPARAM,
            ) as i32;
            let was = tab_hover(hwnd);
            if index >= 0 && was < 0 {
                let mut track = TRACKMOUSEEVENT {
                    cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
                    dwFlags: TME_LEAVE,
                    hwndTrack: hwnd,
                    dwHoverTime: 0,
                };
                TrackMouseEvent(&mut track);
            }
            if set_tab_hover(hwnd, index) {
                crate::native::invalidate(hwnd, false);
            }
        } else if message == WM_MOUSELEAVE && has_tab_style(hwnd) {
            if set_tab_hover(hwnd, -1) {
                crate::native::invalidate(hwnd, false);
            }
        } else if !matches!(
            message,
            WM_NOTIFY | WM_NCPAINT | WM_PAINT | WM_PRINTCLIENT | WM_PRINT | WM_ERASEBKGND
        ) {
            // Mouse, keyboard and list messages pass straight through.
        } else if message == WM_NOTIFY
            && lparam != 0
            && (*(lparam as *const NMHDR)).code == NM_CUSTOMDRAW
            && let Some(result) = header_draw(&*(lparam as *const NMCUSTOMDRAW))
        {
            // List view headers notify the list view, not the window.
            return result;
        } else if let Some(colors) = colors(hwnd) {
            let class = class_of(hwnd);
            let tab_cfg = (class == Class::Tab).then(|| tab_style(hwnd)).flatten();
            let drop_cfg = (class == Class::Button)
                .then(|| drop_target(hwnd))
                .flatten();
            // Group boxes leave their interior unpainted, so they are filled
            // in both schemes. Fluent tabs and drop targets custom-paint in
            // both light and dark outside High Contrast.
            let group = class == Class::Button;
            let painted = group
                || tab_cfg.is_some()
                || (colors.custom() && matches!(class, Class::Status | Class::Tab));
            let draw = |dc: HDC| {
                if let Some(config) = tab_cfg {
                    paint_fluent_tabs(hwnd, dc, colors, config);
                } else if let Some(config) = drop_cfg {
                    paint_drop_target(hwnd, dc, colors, config, drop_target_active(hwnd));
                } else if colors.custom() {
                    paint_custom(hwnd, dc, colors);
                } else if !dc.is_null() {
                    let mut client = RECT::default();
                    GetClientRect(hwnd, &mut client);
                    FillRect(dc, &client, colors.brush);
                    DefSubclassProc(hwnd, WM_PRINTCLIENT, dc as WPARAM, PRF_CLIENT as LPARAM);
                }
            };
            match message {
                WM_NCPAINT if colors.dark && !painted => {
                    crate::work::touch(crate::work::Op::NcPaint, hwnd as usize);
                    DefSubclassProc(hwnd, message, wparam, lparam);
                    let dc = GetWindowDC(hwnd);
                    if !dc.is_null() {
                        paint_edge(hwnd, dc, colors);
                        ReleaseDC(hwnd, dc);
                    }
                    return 0;
                }
                WM_PAINT | WM_PRINTCLIENT if colors.dark && class == Class::ListView => {
                    // The dark list theme rules every column after custom
                    // draw ends, so render first and then erase the rules.
                    let render = |dc: HDC| {
                        DefSubclassProc(
                            hwnd,
                            WM_PRINTCLIENT,
                            dc as WPARAM,
                            (PRF_CLIENT | PRF_ERASEBKGND) as LPARAM,
                        );
                        erase_column_lines(
                            hwnd,
                            dc,
                            colors.background,
                            selection(hwnd).map(|selection| selected_colors(hwnd, selection).0),
                        );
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
                WM_PRINT if colors.dark && !painted && lparam & PRF_NONCLIENT as LPARAM != 0 => {
                    // Captures print the frame without WM_NCPAINT.
                    let result = DefSubclassProc(hwnd, message, wparam, lparam);
                    paint_edge(hwnd, wparam as HDC, colors);
                    return result;
                }
                WM_PAINT | WM_PRINTCLIENT if colors.dark && colors.field && disabled_edit(hwnd) => {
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
        if class == Class::Tab {
            paint_tabs(hwnd, dc, colors, client, line_color);
        } else if class == Class::Status {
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
            FillRect(dc, &client, colors.brush);
            let caption = wide(&window_text(hwnd));
            let mut measured = RECT::default();
            crate::native::draw_text(
                dc,
                caption.as_ptr(),
                -1,
                &mut measured,
                DT_SINGLELINE | DT_CALCRECT | DT_NOPREFIX,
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
                FillRect(dc, &label, colors.brush);
                label.left += 2;
                crate::native::draw_text(
                    dc,
                    caption.as_ptr(),
                    -1,
                    &mut label,
                    DT_SINGLELINE | DT_NOPREFIX,
                );
            }
        }
        RestoreDC(dc, saved);
    }
}

/// Replace the light sunken client edge with a flat outline, on a DC
/// whose origin is the window's top-left corner.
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

unsafe fn paint_tabs(hwnd: HWND, dc: HDC, colors: Colors, client: RECT, line_color: COLORREF) {
    // SAFETY: The tab control is live and fills the supplied buffers.
    unsafe {
        FillRect(dc, &client, colors.brush);
        let count = SendMessageW(hwnd, TCM_GETITEMCOUNT, 0, 0).max(0) as usize;
        let selected = SendMessageW(hwnd, TCM_GETCURSEL, 0, 0);
        let fill_color = mix(colors.background, colors.foreground, 12);
        let mut bottom = client.top;
        for index in 0..count {
            let mut rect = RECT::default();
            if SendMessageW(
                hwnd,
                TCM_GETITEMRECT,
                index,
                (&mut rect as *mut RECT) as isize,
            ) == 0
            {
                continue;
            }
            bottom = bottom.max(rect.bottom);
            let mut text = [0u16; 128];
            let mut item = TCITEMW {
                mask: TCIF_TEXT,
                pszText: text.as_mut_ptr(),
                cchTextMax: text.len() as i32,
                ..TCITEMW::default()
            };
            SendMessageW(
                hwnd,
                TCM_GETITEMW,
                index,
                (&mut item as *mut TCITEMW) as isize,
            );
            if index as isize == selected {
                fill_rect(dc, &rect, fill_color);
                frame_rect(dc, &rect, line_color);
            }
            crate::native::draw_text(
                dc,
                item.pszText,
                -1,
                &mut rect,
                DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX,
            );
            if index as isize == selected && GetFocus() == hwnd {
                InflateRect(&mut rect, -3, -3);
                DrawFocusRect(dc, &rect);
            }
        }
        let rule = RECT {
            top: bottom - 1,
            bottom,
            ..client
        };
        fill_rect(dc, &rule, line_color);
    }
}

struct MeasuredTab {
    rect: RECT,
    text: Vec<u16>,
    badge: Vec<u16>,
    icon_index: i32,
    icon_rect: Option<RECT>,
    label_rect: RECT,
    badge_rect: Option<RECT>,
}

/// Paint modern Fluent underline or segmented tabs with hover highlights,
/// rounded accent indicator bar, optional icons, optional pill badges, and
/// focus ring. Uses a single antialiased `Canvas` blit and zero GDI allocations.
unsafe fn paint_fluent_tabs(hwnd: HWND, dc: HDC, colors: Colors, config: TabStyleConfig) {
    if dc.is_null() {
        return;
    }
    // SAFETY: The tab control and paint DC belong to this UI thread.
    unsafe {
        let mut client = RECT::default();
        GetClientRect(hwnd, &mut client);
        let count = SendMessageW(hwnd, TCM_GETITEMCOUNT, 0, 0).max(0) as usize;
        if count == 0 {
            FillRect(dc, &client, colors.brush);
            return;
        }
        let dpi = dpi(hwnd);
        let dip = |value| crate::layout::scale(dpi, value);
        let selected = SendMessageW(hwnd, TCM_GETCURSEL, 0, 0);
        let hovered = tab_hover(hwnd);
        let tc = config.colors;
        let rtl = config.rtl && GetLayout(dc) & LAYOUT_RTL == 0;
        let himl = SendMessageW(hwnd, TCM_GETIMAGELIST, 0, 0) as HIMAGELIST;
        let (mut icon_w, mut icon_h) = (0, 0);
        if himl != 0 {
            ImageList_GetIconSize(himl, &mut icon_w, &mut icon_h);
        }

        let saved = SaveDC(dc);
        let font = SendMessageW(hwnd, WM_GETFONT, 0, 0) as HFONT;
        if !font.is_null() {
            SelectObject(dc, font);
        }
        SetBkMode(dc, TRANSPARENT as i32);

        let mut strip_left = i32::MAX;
        let mut strip_top = i32::MAX;
        let mut strip_right = client.left;
        let mut strip_bottom = client.top;
        let mut tabs = Vec::with_capacity(count);
        let icon_gap = dip(6);
        let badge_gap = dip(6);
        let badge_pad_x = dip(6);
        let badge_pad_y = dip(2);
        let text_flags =
            DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | if rtl { DT_RTLREADING } else { 0 };

        with_tab_badges(hwnd, |badges| {
            for index in 0..count {
                let mut rect = RECT::default();
                if SendMessageW(
                    hwnd,
                    TCM_GETITEMRECT,
                    index,
                    (&mut rect as *mut RECT) as LPARAM,
                ) == 0
                {
                    continue;
                }
                strip_left = strip_left.min(rect.left);
                strip_top = strip_top.min(rect.top);
                strip_right = strip_right.max(rect.right);
                strip_bottom = strip_bottom.max(rect.bottom);

                let mut text_buf = [0u16; 128];
                let mut item = TCITEMW {
                    mask: TCIF_TEXT | if himl != 0 { TCIF_IMAGE } else { 0 },
                    pszText: text_buf.as_mut_ptr(),
                    cchTextMax: text_buf.len() as i32,
                    iImage: -1,
                    ..TCITEMW::default()
                };
                SendMessageW(
                    hwnd,
                    TCM_GETITEMW,
                    index,
                    (&mut item as *mut TCITEMW) as LPARAM,
                );
                let text_len = text_buf
                    .iter()
                    .position(|&unit| unit == 0)
                    .unwrap_or(text_buf.len());
                let mut text = text_buf[..text_len].to_vec();
                text.push(0);

                let label_w = if text_len > 0 {
                    let mut measured = RECT::default();
                    crate::native::draw_text(
                        dc,
                        text.as_ptr(),
                        text_len as i32,
                        &mut measured,
                        text_flags | DT_CALCRECT,
                    );
                    (measured.right - measured.left).max(0)
                } else {
                    0
                };

                let badge_str = badges.get(index).map_or("", String::as_str);
                let badge = if badge_str.is_empty() {
                    Vec::new()
                } else {
                    wide(badge_str)
                };
                let (badge_w, badge_h) = if badge.len() > 1 {
                    let mut measured = RECT::default();
                    crate::native::draw_text(
                        dc,
                        badge.as_ptr(),
                        -1,
                        &mut measured,
                        text_flags | DT_CALCRECT,
                    );
                    let tw = (measured.right - measured.left).max(0);
                    let th = (measured.bottom - measured.top).max(dip(12));
                    let max_h = ((rect.bottom - rect.top) - dip(6)).max(dip(12));
                    let bh = (th + badge_pad_y).min(max_h).max(dip(14));
                    let bw = (tw + badge_pad_x * 2).max(bh);
                    (bw, bh)
                } else {
                    (0, 0)
                };

                let has_icon = himl != 0 && item.iImage >= 0 && icon_w > 0 && icon_h > 0;
                let iw = if has_icon { icon_w } else { 0 };
                let g1 = if has_icon && label_w > 0 { icon_gap } else { 0 };
                let g2 = if badge_w > 0 && (has_icon || label_w > 0) {
                    badge_gap
                } else {
                    0
                };
                let avail_left = rect.left + dip(4);
                let avail_right = (rect.right - dip(4)).max(avail_left);
                let avail_w = (avail_right - avail_left).max(0);
                let natural_total = iw + g1 + label_w + g2 + badge_w;
                let shown_label_w = label_w.min((avail_w - iw - g1 - g2 - badge_w).max(0));
                let total = (iw + g1 + shown_label_w + g2 + badge_w).min(natural_total);
                let start_x = avail_left + ((avail_w - total) / 2).max(0);
                let tab_mid_y = (rect.top + rect.bottom) / 2;

                let (icon_rect, label_rect, badge_rect) = if !rtl {
                    let mut cursor = start_x;
                    let icon_rect = has_icon.then(|| {
                        let r = RECT {
                            left: cursor,
                            top: tab_mid_y - icon_h / 2,
                            right: cursor + icon_w,
                            bottom: tab_mid_y - icon_h / 2 + icon_h,
                        };
                        cursor += icon_w + g1;
                        r
                    });
                    let label_rect = RECT {
                        left: cursor,
                        top: rect.top,
                        right: (cursor + shown_label_w).min(avail_right),
                        bottom: rect.bottom,
                    };
                    cursor += shown_label_w + g2;
                    let badge_rect = (badge_w > 0).then(|| RECT {
                        left: cursor,
                        top: tab_mid_y - badge_h / 2,
                        right: (cursor + badge_w).min(avail_right),
                        bottom: tab_mid_y - badge_h / 2 + badge_h,
                    });
                    (icon_rect, label_rect, badge_rect)
                } else {
                    let mut cursor = start_x;
                    let badge_rect = (badge_w > 0).then(|| {
                        let r = RECT {
                            left: cursor,
                            top: tab_mid_y - badge_h / 2,
                            right: (cursor + badge_w).min(avail_right),
                            bottom: tab_mid_y - badge_h / 2 + badge_h,
                        };
                        cursor += badge_w + g2;
                        r
                    });
                    let label_rect = RECT {
                        left: cursor,
                        top: rect.top,
                        right: (cursor + shown_label_w).min(avail_right),
                        bottom: rect.bottom,
                    };
                    cursor += shown_label_w + g1;
                    let icon_rect = has_icon.then(|| RECT {
                        left: cursor,
                        top: tab_mid_y - icon_h / 2,
                        right: cursor + icon_w,
                        bottom: tab_mid_y - icon_h / 2 + icon_h,
                    });
                    (icon_rect, label_rect, badge_rect)
                };

                tabs.push(MeasuredTab {
                    rect,
                    text,
                    badge,
                    icon_index: item.iImage,
                    icon_rect,
                    label_rect,
                    badge_rect,
                });
            }
        });

        if tabs.is_empty() {
            FillRect(dc, &client, colors.brush);
            RestoreDC(dc, saved);
            return;
        }

        let mut canvas = Canvas::new(client, colors.background);
        if config.segmented {
            let tray = RECT {
                left: strip_left.max(client.left),
                top: strip_top.max(client.top),
                right: strip_right.min(client.right),
                bottom: strip_bottom.min(client.bottom),
            };
            canvas.fill(tray, dip(6) as f32, tc.surface);
            let inset = dip(3);
            let pill_radius = dip(4) as f32;
            let stroke = dip(1).max(1) as f32;
            for (index, tab) in tabs.iter().enumerate() {
                let pill = RECT {
                    left: tab.rect.left + inset,
                    top: tab.rect.top + inset,
                    right: tab.rect.right - inset,
                    bottom: tab.rect.bottom - inset,
                };
                if index as isize == selected {
                    canvas.fill(pill, pill_radius, tc.active_fill);
                    canvas.ring(pill, pill_radius, stroke, tc.active_border);
                } else if index as i32 == hovered {
                    canvas.fill(pill, pill_radius, tc.hover_fill);
                }
            }
        } else {
            let divider = RECT {
                left: client.left,
                top: (strip_bottom - 1).max(client.top),
                right: client.right,
                bottom: strip_bottom,
            };
            canvas.fill(divider, 0.0, tc.line);
            let hover_radius = dip(4) as f32;
            let indicator_h = dip(3).max(2);
            for (index, tab) in tabs.iter().enumerate() {
                let is_selected = index as isize == selected;
                let is_hovered = index as i32 == hovered;
                if is_hovered {
                    let pill = RECT {
                        left: tab.rect.left + dip(2),
                        top: tab.rect.top + dip(2),
                        right: tab.rect.right - dip(2),
                        bottom: (tab.rect.bottom - dip(4)).max(tab.rect.top + dip(2)),
                    };
                    canvas.fill(pill, hover_radius, tc.hover_fill);
                }
                if is_selected {
                    let tab_w = tab.rect.right - tab.rect.left;
                    let ind_w = (tab_w - dip(16)).max(dip(16)).min(tab_w);
                    let ind_left = tab.rect.left + (tab_w - ind_w) / 2;
                    let indicator = RECT {
                        left: ind_left,
                        top: (strip_bottom - indicator_h).max(tab.rect.top),
                        right: ind_left + ind_w,
                        bottom: strip_bottom,
                    };
                    canvas.fill(indicator, indicator_h as f32 / 2.0, tc.accent);
                }
            }
        }

        for (index, tab) in tabs.iter().enumerate() {
            if let Some(badge_rect) = tab.badge_rect {
                let is_selected = index as isize == selected;
                let fill = if is_selected {
                    tc.active_badge_fill
                } else {
                    tc.badge_fill
                };
                canvas.fill(
                    badge_rect,
                    (badge_rect.bottom - badge_rect.top) as f32 / 2.0,
                    fill,
                );
            }
        }
        blit(dc, &canvas);

        let show_focus = GetFocus() == hwnd && focus_cues(hwnd);
        for (index, tab) in tabs.iter().enumerate() {
            let is_selected = index as isize == selected;
            let is_hovered = index as i32 == hovered;
            if let Some(icon_rect) = tab.icon_rect {
                ImageList_Draw(
                    himl,
                    tab.icon_index,
                    dc,
                    icon_rect.left,
                    icon_rect.top,
                    ILD_TRANSPARENT,
                );
            }
            if tab.text.len() > 1 {
                SetTextColor(
                    dc,
                    if is_selected || is_hovered {
                        tc.text
                    } else {
                        tc.muted_text
                    },
                );
                let mut label_rect = tab.label_rect;
                crate::native::draw_text(
                    dc,
                    tab.text.as_ptr(),
                    -1,
                    &mut label_rect,
                    text_flags | DT_END_ELLIPSIS,
                );
            }
            if let Some(mut badge_rect) = tab.badge_rect {
                SetTextColor(
                    dc,
                    if is_selected {
                        tc.active_badge_text
                    } else {
                        tc.badge_text
                    },
                );
                crate::native::draw_text(
                    dc,
                    tab.badge.as_ptr(),
                    -1,
                    &mut badge_rect,
                    text_flags | DT_CENTER,
                );
            }
            if is_selected && show_focus {
                let mut focus = tab.rect;
                let inset = dip(3);
                InflateRect(&mut focus, -inset, -inset);
                if focus.right > focus.left && focus.bottom > focus.top {
                    DrawFocusRect(dc, &focus);
                }
            }
        }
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
            FillRect(dc, &client, colors.brush);
            return;
        }
        let dpi = dpi(hwnd);
        let dip = |value| crate::layout::scale(dpi, value);
        let mut shape = client;
        InflateRect(&mut shape, -1, -1);
        let radius = dip(config.radius.clamp(0, 64)) as f32;
        let mut canvas = Canvas::new(client, colors.background);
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
                let mut format = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX | DT_END_ELLIPSIS;
                if rtl {
                    format |= DT_RIGHT | DT_RTLREADING;
                }
                crate::native::draw_text(dc, caption.as_ptr(), -1, &mut label_rect, format);
                RestoreDC(dc, saved);
            }
        }
    }
}
