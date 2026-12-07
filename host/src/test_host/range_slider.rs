use super::{CONTENT, TestHost, WINDOW};
use crate::backdrop::Material;
use crate::controls::range_slider::{Geometry, RangeSpec, Thumb, native::RangeSlider};
use crate::layout::scale;
use crate::raster::Pixels;
use crate::theme::ground;
use std::ptr::null_mut;
use windows_sys::Win32::Foundation::{COLORREF, HWND, LPARAM, POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::MapWindowPoints;
use windows_sys::Win32::System::SystemServices::MK_LBUTTON;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    VK_DOWN, VK_END, VK_HOME, VK_LEFT, VK_RIGHT, VK_SPACE, VK_UP,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CWP_SKIPDISABLED, CWP_SKIPINVISIBLE, ChildWindowFromPointEx, GetClientRect, GetWindowRect,
    HTCLIENT, SendMessageW, WM_KEYDOWN, WM_KEYUP, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE,
    WM_NCHITTEST,
};

fn pack_xy(x: i32, y: i32) -> LPARAM {
    let lx = (x as i16 as u16) as u32;
    let ly = (y as i16 as u16) as u32;
    ((ly << 16) | lx) as LPARAM
}

fn client_rect(hwnd: HWND) -> RECT {
    let mut rect = RECT::default();
    // SAFETY: `hwnd` is a live control on this UI thread.
    unsafe { GetClientRect(hwnd, &mut rect) };
    rect
}

fn placed_in_window(host: &TestHost, id: u32) -> RECT {
    let mut rect = RECT::default();
    // SAFETY: Both HWNDs are live on this UI thread.
    unsafe {
        GetWindowRect(host.handle(id), &mut rect);
        MapWindowPoints(
            null_mut(),
            host.window(),
            (&mut rect as *mut RECT).cast(),
            2,
        );
    }
    rect
}

fn flat_bake(window: HWND, rgb: [u8; 3]) -> Pixels {
    let mut client = RECT::default();
    // SAFETY: The test window is live on this thread.
    unsafe { GetClientRect(window, &mut client) };
    let width = (client.right - client.left).max(1) as u32;
    let height = (client.bottom - client.top).max(1) as u32;
    let mut bgra = Vec::with_capacity((width * height * 4) as usize);
    for _ in 0..(width * height) {
        bgra.extend_from_slice(&[rgb[2], rgb[1], rgb[0], 255]);
    }
    Pixels {
        width,
        height,
        bgra,
    }
}

fn pixel(frame: &(u32, u32, Vec<u8>), x: i32, y: i32) -> COLORREF {
    let at = ((y as usize) * (frame.0 as usize) + (x as usize)) * 4;
    let b = u32::from(frame.2[at]);
    let g = u32::from(frame.2[at + 1]);
    let r = u32::from(frame.2[at + 2]);
    r | (g << 8) | (b << 16)
}

#[test]
fn range_slider_natural_height_toggles_between_plain_and_histogram_modes() {
    let mut host = TestHost::mount("", |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("12"))
            .element(10, 3, 0, "ui-range-slider")
            .attr(10, "range-min", Some("0"))
            .attr(10, "range-max", Some("100"))
            .attr(10, "step", Some("1"))
            .attr(10, "low", Some("20"))
            .attr(10, "high", Some("80"));
    });

    let hwnd = host.handle(10);
    // SAFETY: `hwnd` is live on this UI thread.
    let dpi = unsafe { GetDpiForWindow(hwnd) }.max(96);
    let plain = client_rect(hwnd);
    assert_eq!(plain.bottom - plain.top, scale(dpi, 32));
    assert!(plain.right - plain.left >= scale(dpi, 140));
    assert_eq!(RangeSlider::actual(hwnd), (20, 80));

    // Adding bins relayouts to 64 DIP height.
    host.apply(|c| {
        c.attr(10, "bins", Some("10,40,80,30"));
    });
    let with_bins = client_rect(hwnd);
    assert_eq!(with_bins.bottom - with_bins.top, scale(dpi, 64));

    // Changing only low/high preserves layout height and updates actual bounds.
    host.apply(|c| {
        c.attr(10, "low", Some("35")).attr(10, "high", Some("75"));
    });
    assert_eq!(RangeSlider::actual(hwnd), (35, 75));
    assert_eq!(
        client_rect(hwnd).bottom - client_rect(hwnd).top,
        scale(dpi, 64)
    );

    // Clearing bins returns to 32 DIP height.
    host.apply(|c| {
        c.attr(10, "bins", Some(""));
    });
    assert_eq!(
        client_rect(hwnd).bottom - client_rect(hwnd).top,
        scale(dpi, 32)
    );
}

#[test]
fn range_slider_mouse_drag_low_high_overlap_pan_brush_and_track_jump() {
    let mut host = TestHost::mount("", |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("12"))
            .element(10, 3, 0, "ui-range-slider")
            .attr(10, "label", Some("Price"))
            .attr(10, "range-min", Some("0"))
            .attr(10, "range-max", Some("100"))
            .attr(10, "step", Some("5"))
            .attr(10, "low", Some("20"))
            .attr(10, "high", Some("60"))
            .attr(10, "bins", Some("5,25,80,60,15"));
    });
    host.show();

    let hwnd = host.handle(10);
    let rect = client_rect(hwnd);
    // SAFETY: `hwnd` is live on this UI thread.
    let dpi = unsafe { GetDpiForWindow(hwnd) }.max(96);
    let spec = RangeSpec::new(0, 100, 5).unwrap();
    let geom_for = |low: i32, high: i32| {
        Geometry::compute(rect.right, rect.bottom, dpi, true, false, spec, (low, high))
    };
    let x_for = |g: Geometry, pct: f32| -> i32 {
        g.track_left + ((g.track_right - g.track_left) as f32 * pct).round() as i32
    };

    // 1. Drag lower thumb right past high -> clamped at high (60), then drag left -> snapped to 10.
    let g = geom_for(20, 60);
    // SAFETY: Direct mouse message dispatch to live `RocRangeSlider` on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(g.low_x, g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_MOUSEMOVE,
            MK_LBUTTON as usize,
            pack_xy(x_for(g, 0.90), g.track_mid_y),
        );
        assert_eq!(RangeSlider::actual(hwnd), (60, 60));
        SendMessageW(
            hwnd,
            WM_MOUSEMOVE,
            MK_LBUTTON as usize,
            pack_xy(x_for(g, 0.10), g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_LBUTTONUP,
            0,
            pack_xy(x_for(g, 0.10), g.track_mid_y),
        );
    }
    assert_eq!(RangeSlider::actual(hwnd), (10, 60));

    // 2. Drag upper thumb to 85%.
    let g = geom_for(10, 60);
    // SAFETY: Live control on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(g.high_x, g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_MOUSEMOVE,
            MK_LBUTTON as usize,
            pack_xy(x_for(g, 0.85), g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_LBUTTONUP,
            0,
            pack_xy(x_for(g, 0.85), g.track_mid_y),
        );
    }
    assert_eq!(RangeSlider::actual(hwnd), (10, 85));

    // 3. Pan active track preserving (high - low) = 30.
    host.apply(|c| {
        c.attr(10, "low", Some("20")).attr(10, "high", Some("50"));
    });
    let g = geom_for(20, 50);
    let mid_x = (g.low_x + g.high_x) / 2;
    let target_x = x_for(g, 0.65);
    // SAFETY: Live control on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(mid_x, g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_MOUSEMOVE,
            MK_LBUTTON as usize,
            pack_xy(target_x, g.track_mid_y),
        );
        SendMessageW(hwnd, WM_LBUTTONUP, 0, pack_xy(target_x, g.track_mid_y));
    }
    let (panned_low, panned_high) = RangeSlider::actual(hwnd);
    assert_eq!(panned_high - panned_low, 30, "pan must preserve span");
    assert!(panned_low > 20, "pan must shift range right");

    // 4. Brush-select across histogram area directly above the track.
    let hist_y = g.hist_top + (g.hist_bottom - g.hist_top) / 2;
    let brush_start = x_for(g, 0.30);
    let brush_end = x_for(g, 0.70);
    // SAFETY: Live control on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(brush_start, hist_y),
        );
        assert_eq!(RangeSlider::actual(hwnd), (30, 30));
        SendMessageW(
            hwnd,
            WM_MOUSEMOVE,
            MK_LBUTTON as usize,
            pack_xy(brush_end, hist_y),
        );
        SendMessageW(hwnd, WM_LBUTTONUP, 0, pack_xy(brush_end, hist_y));
    }
    assert_eq!(RangeSlider::actual(hwnd), (30, 70));

    // 5. Click inactive track outside [30, 70] jumps nearest thumb.
    let jump_left = x_for(g, 0.10);
    let jump_right = x_for(g, 0.90);
    // SAFETY: Live control on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(jump_left, g.track_mid_y),
        );
        SendMessageW(hwnd, WM_LBUTTONUP, 0, pack_xy(jump_left, g.track_mid_y));
    }
    assert_eq!(RangeSlider::actual(hwnd), (10, 70));
    // SAFETY: Live control on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(jump_right, g.track_mid_y),
        );
        SendMessageW(hwnd, WM_LBUTTONUP, 0, pack_xy(jump_right, g.track_mid_y));
    }
    assert_eq!(RangeSlider::actual(hwnd), (10, 90));

    // 6. Overlapping thumbs (50, 50): dragging left moves low, dragging right moves high.
    host.apply(|c| {
        c.attr(10, "low", Some("50")).attr(10, "high", Some("50"));
    });
    assert_eq!(RangeSlider::actual(hwnd), (50, 50));
    let g = geom_for(50, 50);
    // SAFETY: Live control on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(g.low_x, g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_MOUSEMOVE,
            MK_LBUTTON as usize,
            pack_xy(x_for(g, 0.25), g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_LBUTTONUP,
            0,
            pack_xy(x_for(g, 0.25), g.track_mid_y),
        );
    }
    assert_eq!(RangeSlider::actual(hwnd), (25, 50));

    let key = host.tree.key(10).unwrap();
    host.surface_mut().restore_controlled_value(key).unwrap();
    assert_eq!(RangeSlider::actual(hwnd), (50, 50));
    let g = geom_for(50, 50);
    // SAFETY: Live control on this UI thread.
    unsafe {
        SendMessageW(
            hwnd,
            WM_LBUTTONDOWN,
            MK_LBUTTON as usize,
            pack_xy(g.low_x, g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_MOUSEMOVE,
            MK_LBUTTON as usize,
            pack_xy(x_for(g, 0.80), g.track_mid_y),
        );
        SendMessageW(
            hwnd,
            WM_LBUTTONUP,
            0,
            pack_xy(x_for(g, 0.80), g.track_mid_y),
        );
    }
    assert_eq!(RangeSlider::actual(hwnd), (50, 80));
}

#[test]
fn range_slider_keyboard_navigation_and_controlled_restore() {
    let mut host = TestHost::mount("", |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("12"))
            .element(10, 3, 0, "ui-range-slider")
            .attr(10, "range-min", Some("0"))
            .attr(10, "range-max", Some("100"))
            .attr(10, "step", Some("10"))
            .attr(10, "low", Some("20"))
            .attr(10, "high", Some("60"));
    });
    let hwnd = host.handle(10);
    let key = host.tree.key(10).unwrap();

    let send_key = |vk: u16| {
        // SAFETY: `hwnd` is live on this UI thread.
        unsafe {
            SendMessageW(hwnd, WM_KEYDOWN, usize::from(vk), 1);
            SendMessageW(hwnd, WM_KEYUP, usize::from(vk), (1 | (3u32 << 30)) as isize);
        }
    };

    assert_eq!(RangeSlider::active_thumb(hwnd), Thumb::Low);
    send_key(VK_RIGHT);
    assert_eq!(RangeSlider::actual(hwnd), (30, 60));
    send_key(VK_UP);
    assert_eq!(RangeSlider::actual(hwnd), (40, 60));
    send_key(VK_LEFT);
    assert_eq!(RangeSlider::actual(hwnd), (30, 60));
    send_key(VK_HOME);
    assert_eq!(RangeSlider::actual(hwnd), (0, 60));
    send_key(VK_END);
    assert_eq!(RangeSlider::actual(hwnd), (60, 60));

    // Space toggles focus to High thumb.
    send_key(VK_SPACE);
    assert_eq!(RangeSlider::active_thumb(hwnd), Thumb::High);
    send_key(VK_RIGHT);
    assert_eq!(RangeSlider::actual(hwnd), (60, 70));
    send_key(VK_END);
    assert_eq!(RangeSlider::actual(hwnd), (60, 100));
    send_key(VK_DOWN);
    assert_eq!(RangeSlider::actual(hwnd), (60, 90));
    send_key(VK_HOME);
    assert_eq!(RangeSlider::actual(hwnd), (60, 60));

    assert_eq!(host.surface().range_slider_change(key), Some((60, 60)));
    host.surface_mut().restore_controlled_value(key).unwrap();
    assert_eq!(RangeSlider::actual(hwnd), (20, 60));
    assert_eq!(host.surface().range_slider_change(key), None);
}

#[test]
fn range_slider_stays_unlayered_with_solid_hitboxes_and_paints_shader_backdrop() {
    crate::shader::register_for_tests();
    let host = TestHost::mount("dark;0,120,215;system;system", |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("16"))
            .element(10, 3, 0, "ui-range-slider")
            .attr(10, "label", Some("Frequency"))
            .attr(10, "range-min", Some("0"))
            .attr(10, "range-max", Some("100"))
            .attr(10, "step", Some("1"))
            .attr(10, "low", Some("20"))
            .attr(10, "high", Some("80"))
            .attr(10, "bins", Some("15,60,100,80,45,20"));
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });

    let window = host.window();
    let hwnd = host.handle(10);
    let (material, key_color) = ground::current(window).unwrap();
    assert_eq!(material, Material::Shader);
    assert!(
        !ground::is_layered(hwnd),
        "range slider must not have WS_EX_LAYERED over a shader backdrop"
    );
    assert!(
        !ground::wants_layer(hwnd),
        "range slider must not request WS_EX_LAYERED over a shader backdrop"
    );

    let backdrop: COLORREF = 0x00d0_6020; // COLORREF of [0x20, 0x60, 0xd0]
    ground::set_image(window, Some(&flat_bake(window, [0x20, 0x60, 0xd0])));
    host.show();
    host.repaint();

    let bounds = placed_in_window(&host, 10);
    let client = client_rect(hwnd);
    // SAFETY: `hwnd` is live on this UI thread.
    let dpi = unsafe { GetDpiForWindow(hwnd) }.max(96);
    let spec = RangeSpec::new(0, 100, 1).unwrap();
    let geom = Geometry::compute(
        client.right,
        client.bottom,
        dpi,
        true,
        false,
        spec,
        (20, 80),
    );

    let check_hit = |pt: POINT, desc: &str| {
        let mut screen = pt;
        // SAFETY: `window` and `hwnd` are live on this UI thread.
        unsafe {
            let hit = ChildWindowFromPointEx(window, pt, CWP_SKIPINVISIBLE | CWP_SKIPDISABLED);
            assert_eq!(
                hit, hwnd,
                "{desc}: ChildWindowFromPointEx must hit range slider"
            );
            MapWindowPoints(window, null_mut(), &mut screen, 1);
            let nc = SendMessageW(hwnd, WM_NCHITTEST, 0, pack_xy(screen.x, screen.y));
            assert_eq!(
                nc, HTCLIENT as isize,
                "{desc}: WM_NCHITTEST must return HTCLIENT"
            );
        }
    };

    // Hit-test empty corner, histogram region, active track, and inactive track.
    check_hit(
        POINT {
            x: bounds.left + 2,
            y: bounds.top + 2,
        },
        "RangeSlider empty top-left corner",
    );
    check_hit(
        POINT {
            x: bounds.left + (geom.low_x + geom.high_x) / 2,
            y: bounds.top + geom.hist_top + 6,
        },
        "RangeSlider histogram area",
    );
    check_hit(
        POINT {
            x: bounds.left + (geom.low_x + geom.high_x) / 2,
            y: bounds.top + geom.track_mid_y,
        },
        "RangeSlider active track",
    );

    let frame = crate::capture::print_window(window).unwrap();
    // Empty top-left corner shows the baked shader backdrop directly, not the color key.
    let corner_px = pixel(&frame, bounds.left + 2, bounds.top + 2);
    assert_eq!(
        corner_px, backdrop,
        "RangeSlider corner must paint baked shader backdrop directly"
    );
    assert_ne!(corner_px, key_color);

    // Center of active track renders accent fill (distinct from raw backdrop).
    let active_track_px = pixel(
        &frame,
        bounds.left + (geom.low_x + geom.high_x) / 2,
        bounds.top + geom.track_mid_y,
    );
    assert_ne!(
        active_track_px, backdrop,
        "RangeSlider active track must paint accent color over shader backdrop"
    );

    // Middle histogram bar (highest bin = 100) renders distinct pixels from raw backdrop.
    let hist_bar_px = pixel(
        &frame,
        bounds.left + (geom.low_x + geom.high_x) / 2,
        bounds.top + geom.hist_bottom - 4,
    );
    assert_ne!(
        hist_bar_px, backdrop,
        "RangeSlider histogram bar must paint over shader backdrop"
    );
}

#[test]
fn range_slider_spec_helpers_read_label_and_propose_range() {
    let mut host = TestHost::mount("", |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("12"))
            .element(10, 3, 0, "ui-range-slider")
            .attr(10, "label", Some("Price Range"))
            .attr(10, "range-min", Some("0"))
            .attr(10, "range-max", Some("200"))
            .attr(10, "step", Some("5"))
            .attr(10, "low", Some("25"))
            .attr(10, "high", Some("150"))
            .attr(10, "enabled", Some("true"));
    });
    let key = host.tree.key(10).unwrap();
    assert_eq!(
        host.surface().spec_label(key, "range-slider").as_deref(),
        Some("Price Range")
    );
    let (hwnd, initial) = host.surface().spec_range_slider(key, None).unwrap();
    assert_eq!(hwnd, host.handle(10));
    assert_eq!(initial, (25, 150));

    let (_, proposed) = host
        .surface()
        .spec_range_slider(key, Some((40, 120)))
        .unwrap();
    assert_eq!(proposed, (40, 120));
    assert_eq!(host.surface().range_slider_change(key), Some((40, 120)));

    // Disabled range slider rejects spec proposals.
    host.apply(|c| {
        c.attr(10, "enabled", Some("false"));
    });
    assert!(
        host.surface()
            .spec_range_slider(key, Some((10, 90)))
            .is_err()
    );
}

#[test]
fn range_slider_square_corners_paints_boxy_handles_and_sharp_bars() {
    let host = TestHost::mount("dark;0,120,215;system;system;system;system;square", |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("12"))
            .element(10, 3, 0, "ui-range-slider")
            .attr(10, "range-min", Some("0"))
            .attr(10, "range-max", Some("100"))
            .attr(10, "low", Some("25"))
            .attr(10, "high", Some("75"))
            .attr(10, "bins", Some("10,50,100,60,20"));
    });
    host.show();
    host.repaint();

    let window = host.window();
    let hwnd = host.handle(10);
    let bounds = placed_in_window(&host, 10);
    let client = client_rect(hwnd);
    // SAFETY: `hwnd` is live on this UI thread.
    let dpi = unsafe { GetDpiForWindow(hwnd) }.max(96);
    let spec = RangeSpec::new(0, 100, 1).unwrap();
    let geom = Geometry::compute(
        client.right,
        client.bottom,
        dpi,
        true,
        false,
        spec,
        (25, 75),
    );

    let frame = crate::capture::print_window(window).unwrap();
    let bg_px = pixel(&frame, bounds.left + 1, bounds.top + 1);
    let low_thumb_center = pixel(
        &frame,
        bounds.left + geom.low_x,
        bounds.top + geom.track_mid_y,
    );
    let high_thumb_center = pixel(
        &frame,
        bounds.left + geom.high_x,
        bounds.top + geom.track_mid_y,
    );
    let active_track_px = pixel(
        &frame,
        bounds.left + (geom.low_x + geom.high_x) / 2,
        bounds.top + geom.track_mid_y,
    );
    // Rectangular vertical accent bar inside both handles and active track render visibly.
    assert_ne!(low_thumb_center, bg_px);
    assert_ne!(high_thumb_center, bg_px);
    assert_ne!(active_track_px, bg_px);
    assert_eq!(
        low_thumb_center, active_track_px,
        "square range slider vertical thumb indicator must match active accent fill"
    );
}
