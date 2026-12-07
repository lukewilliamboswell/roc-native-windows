//! Window backdrops: a system material or a baked shader shows through the
//! window ground and the controls on it, while cards stay opaque.

use super::*;
use crate::backdrop::Material;
use crate::theme::ground;
use windows_sys::Win32::Foundation::{POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::MapWindowPoints;
use windows_sys::Win32::UI::WindowsAndMessaging::GetClientRect;

const LIGHT: &str = "light;0,120,215;system;system";
const DARK: &str = "dark;0,120,215;system;system";

/// A text on the window ground and a checkbox on an elevated card.
fn page(c: &mut Commands) {
    c.element(3, CONTENT, 0, "ui-vstack")
        .attr(3, "padding", Some("24"))
        .attr(3, "spacing", Some("16"))
        .element(10, 3, 0, "ui-text")
        .text(11, 10, 0, "On the ground")
        .element(12, 3, 0, "ui-panel")
        .attr(12, "surface", Some("elevated"))
        .attr(12, "padding", Some("16"))
        .element(13, 12, 0, "ui-checkbox")
        .attr(13, "title", Some("On a card"));
}

fn client(hwnd: HWND) -> RECT {
    let mut rect = RECT::default();
    // SAFETY: The test window and its controls are live on this thread.
    unsafe { GetClientRect(hwnd, &mut rect) };
    rect
}

/// A control's client rectangle in its window's client coordinates.
fn placed(host: &TestHost, id: u32) -> RECT {
    let control = host.handle(id);
    let mut rect = client(control);
    let mut corners = [
        POINT {
            x: rect.left,
            y: rect.top,
        },
        POINT {
            x: rect.right,
            y: rect.bottom,
        },
    ];
    // SAFETY: Both windows are live; the points are writable.
    unsafe { MapWindowPoints(control, host.window(), corners.as_mut_ptr(), 2) };
    rect = RECT {
        left: corners[0].x,
        top: corners[0].y,
        right: corners[1].x,
        bottom: corners[1].y,
    };
    rect
}

fn pixel(frame: &(u32, u32, Vec<u8>), x: i32, y: i32) -> u32 {
    let at = (y as usize * frame.0 as usize + x as usize) * 4;
    let [blue, green, red, _] = frame.2[at..at + 4] else {
        unreachable!()
    };
    u32::from_le_bytes([red, green, blue, 0])
}

/// Every control whose key a test checks.
const CONTROLS: [u32; 3] = [10, 12, 13];

/// Whether this process can key its controls. Windows makes a child
/// window layered only for an executable whose manifest declares Windows 8
/// or later. Apps link `windows.manifest`, which does; the unit test binary
/// has no manifest, so here the controls stay plain and the spec
/// screenshots check the keyed result.
fn keys_children(host: &TestHost, key: u32) -> bool {
    let keyed = CONTROLS.map(|id| ground::child_key(host.handle(id)));
    if keyed.iter().all(Option::is_none) {
        eprintln!("this process cannot make layered child windows; skipping key checks");
        return false;
    }
    // Text (10) and elevated card panel (12) sit on the window ground and key
    // it through; checkbox (13) sits on the opaque elevated card and uses fast
    // opaque LWA_ALPHA layering without a color key.
    assert_eq!(keyed, [Some(key), Some(key), None]);
    assert!(ground::is_layered(host.handle(13)));
    true
}

// A system material keys every control over the ground and asks DWM for
// the material; switching back to Solid undoes both. Captures print the
// solid ground, since only the compositor draws the material.
#[test]
fn system_backdrop_keys_controls_and_solid_restores_them() {
    let mut host = TestHost::mount(LIGHT, |c| {
        page(c);
        c.attr(WINDOW, "backdrop", Some("mica-alt"));
    });
    let window = host.window();
    let Some((material, key)) = ground::current(window) else {
        // Windows 10 keeps the solid ground.
        assert!(!ground::supported(Material::MicaAlt));
        return;
    };
    assert_eq!(material, Material::MicaAlt);
    keys_children(&host, key);
    host.show();
    let frame = crate::capture::print_window(window).unwrap();
    // The margin left of the text and the text's own background print the
    // solid ground; the card does not.
    let text = placed(&host, 10);
    let card = placed(&host, 12);
    assert_eq!(pixel(&frame, 4, 4), key);
    assert_eq!(pixel(&frame, text.right - 2, text.top + 1), key);
    assert_ne!(pixel(&frame, card.left + 8, card.top + 8), key);

    let work = host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("solid"));
    });
    assert!(ground::current(window).is_none(), "{work}");
    for id in CONTROLS {
        assert_eq!(ground::child_key(host.handle(id)), None, "control {id}");
    }
}

// The appearance word and the backdrop are separate attributes: a solid
// window does no ground work at all, and a backdrop leaves the appearance
// and the window plan alone.
#[test]
fn a_solid_window_does_no_ground_work() {
    let mut host = TestHost::mount(LIGHT, page);
    host.resync();
    assert!(ground::current(host.window()).is_none());
    let work = host.apply(|c| {
        c.attr(WINDOW, "appearance", Some(DARK));
    });
    work.at_most(&[(Op::PlanVisit, 0)]);
    for id in CONTROLS {
        assert_eq!(ground::child_key(host.handle(id)), None);
    }
}

fn assets() -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .join("examples")
        .join("appearance")
        .join("assets")
}

/// Poll the shader worker until the backdrop's bake shows, as the pump
/// does while shader work is pending.
fn bake(host: &mut TestHost) {
    let start = std::time::Instant::now();
    while !crate::shader::ready() || !ground::baked(host.window()) {
        host.surface_mut().poll_shaders();
        assert!(
            start.elapsed() < std::time::Duration::from_secs(30),
            "the backdrop did not bake"
        );
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    host.surface_mut().poll_shaders();
}

// A shader backdrop bakes the appearance example's glow on the Direct3D
// worker (hardware or WARP) and paints it as the ground. The text on the
// ground shows it through its keyed background in a spec capture; the
// card stays opaque. A parameter change bakes again without restyling a
// control or reading the window plan.
#[test]
fn shader_backdrop_bakes_once_and_shows_under_keyed_controls() {
    crate::shader::register_for_tests();
    crate::shader::configure(true);
    let mut host = TestHost::mount(LIGHT, page);
    host.surface_mut().set_assets(assets());
    host.apply(|c| {
        c.attr(
            WINDOW,
            "backdrop",
            Some("shader\nglow.cso\nhue=0.6\nstrength=1"),
        );
    });
    let window = host.window();
    let (material, key) = ground::current(window).unwrap();
    assert_eq!(material, Material::Shader);
    // Text (10) and elevated card panel (12) self-paint the shader backdrop,
    // and checkbox (13) sits on the opaque card: none require WS_EX_LAYERED.
    assert!(
        !ground::has_layered_children(window),
        "shader backdrop with only self-painted and opaque-card controls needs no layered children"
    );
    assert!(!crate::shader::ready(), "the first bake is pending");
    bake(&mut host);
    host.show();
    let frame = crate::capture::print_window(window).unwrap();
    let text = placed(&host, 10);
    let card = placed(&host, 12);
    let margin = pixel(&frame, 2, 2);
    let behind_text = pixel(&frame, text.right - 2, text.top + 1);
    assert_ne!(margin, key, "the ground shows the bake");
    assert_ne!(behind_text, key, "the text's background shows the bake");
    assert_ne!(pixel(&frame, card.left + 8, card.top + 8), behind_text);
    // The glow is not flat: its top-left pool tints the ground.
    let far = client(window);
    assert_ne!(margin, pixel(&frame, far.right - 2, far.bottom - 2));

    // A new hue only bakes again.
    let work = host.apply(|c| {
        c.attr(
            WINDOW,
            "backdrop",
            Some("shader\nglow.cso\nhue=0.1\nstrength=1"),
        );
    });
    work.at_most(&[
        (Op::PlanVisit, 0),
        (Op::StyleVisit, 0),
        (Op::SetProp, 0),
        (Op::Invalidate, 0),
        (Op::DwmSet, 0),
    ]);
    assert!(!crate::shader::ready(), "a parameter change bakes again");
    bake(&mut host);
    let after = crate::capture::print_window(window).unwrap();
    assert_ne!(pixel(&after, 2, 2), margin, "the new hue shows");

    // An unchanged sync bakes nothing.
    host.resync();
    assert!(crate::shader::ready());
    crate::shader::configure(false);
    crate::shader::shutdown();
}

// A missing shader asset falls back to the solid ground: the controls stay
// keyed and the ground prints the palette's window color.
#[test]
fn a_failed_bake_shows_the_solid_ground() {
    crate::shader::register_for_tests();
    crate::shader::configure(true);
    let mut host = TestHost::mount(LIGHT, page);
    host.surface_mut().set_assets(assets());
    host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });
    let window = host.window();
    let (_, key) = ground::current(window).unwrap();
    let start = std::time::Instant::now();
    while !crate::shader::ready() {
        host.surface_mut().poll_shaders();
        assert!(start.elapsed() < std::time::Duration::from_secs(30));
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    host.surface_mut().poll_shaders();
    assert!(!ground::baked(window));
    host.show();
    let frame = crate::capture::print_window(window).unwrap();
    assert_eq!(pixel(&frame, 2, 2), key);
    crate::shader::configure(false);
    crate::shader::shutdown();
}

/// A bake of one color the size of the window's client area.
fn flat_bake(window: HWND, color: [u8; 3]) -> crate::raster::Pixels {
    let area = client(window);
    let (width, height) = (area.right as u32, area.bottom as u32);
    let [red, green, blue] = color;
    crate::raster::Pixels {
        width,
        height,
        bgra: [blue, green, red, 255].repeat((width * height) as usize),
    }
}

// A rounded, elevated card on a shader backdrop blends its corners and
// casts its shadow onto the backdrop, rather than onto the color that keys
// it: before, the corners and the shadow kept a grey rim of the key.
#[test]
fn card_corners_and_shadows_blend_with_the_shader_backdrop() {
    crate::shader::register_for_tests();
    let host = TestHost::mount(LIGHT, |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("24"))
            .element(12, 3, 0, "ui-panel")
            .attr(12, "surface", Some("elevated"))
            .attr(12, "border", Some("subtle"))
            .attr(12, "radius", Some("8"))
            .attr(12, "padding", Some("24"))
            .element(13, 12, 0, "ui-text")
            .text(14, 13, 0, "A hero card");
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });
    let window = host.window();
    let (_, key) = ground::current(window).unwrap();
    let backdrop = 0x00d0_6020; // COLORREF of [0x20, 0x60, 0xd0]
    ground::set_image(window, Some(&flat_bake(window, [0x20, 0x60, 0xd0])));
    host.show();
    host.repaint();
    let frame = crate::capture::print_window(window).unwrap();
    let card = placed(&host, 12);
    // Outside the rounded corner the backdrop shows, not the key.
    assert_eq!(pixel(&frame, card.left, card.top), backdrop);
    assert_eq!(pixel(&frame, card.right - 1, card.top), backdrop);
    // The shadow row darkens the backdrop: the same hue, a little darker.
    let shadow = pixel(&frame, (card.left + card.right) / 2, card.bottom - 1);
    let [red, green, blue, _] = shadow.to_le_bytes();
    assert!(
        blue > green && green > red && blue < 0xd0 && blue > 0xa0,
        "shadow {shadow:06x}"
    );
    // No pixel of the card's edge is the grey key.
    for y in card.top..card.bottom {
        for x in [card.left, card.left + 1, card.right - 2, card.right - 1] {
            assert_ne!(pixel(&frame, x, y), key, "({x}, {y})");
        }
    }
}

/// The pixel area the backdrop repainted during `f`.
fn repainted(f: impl FnOnce()) -> i64 {
    ground::REPAINTED.with(|area| area.set(0));
    f();
    ground::REPAINTED.with(std::cell::Cell::get)
}

// perf: while a shader backdrop showed, every layout move or scroll
// repainted the window and all its controls synchronously. Now a move
// repaints only what paints the backdrop under it (a ground text, a card's
// corner and shadow bands), a change inside a card repaints nothing, and a
// scroll repaints the same bands rather than every control.
#[test]
fn backdrop_repaints_only_what_shows_it() {
    crate::shader::register_for_tests();
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("24"))
            .attr(3, "spacing", Some("16"))
            .element(10, 3, 0, "ui-text")
            .text(11, 10, 0, "On the ground")
            .element(12, 3, 0, "ui-panel")
            .attr(12, "surface", Some("elevated"))
            .attr(12, "radius", Some("8"))
            .attr(12, "padding", Some("16"))
            .element(13, 12, 0, "ui-vstack");
        for row in 0..40 {
            let id = 100 + row;
            c.element(id, 13, 0, "ui-checkbox")
                .attr(id, "title", Some("A setting on a card"));
        }
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });
    let window = host.window();
    ground::set_image(window, Some(&flat_bake(window, [0x20, 0x60, 0xd0])));
    host.show();
    host.repaint();
    let area = client(window);
    let whole = i64::from(area.right) * i64::from(area.bottom);

    let inside = repainted(|| {
        host.apply(|c| {
            c.attr(100, "checked", Some("true"));
        });
    });
    assert_eq!(inside, 0, "a change inside a card repaints no backdrop");

    let mut work = None;
    let moved = repainted(|| {
        work = Some(host.apply(|c| {
            c.attr(10, "text-style", Some("title"));
        }));
    });
    let work = work.unwrap();
    assert!(moved > 0, "the moved text and card edges repaint\n{work}");
    assert!(
        moved < whole / 5,
        "repainted {moved} of {whole} pixels\n{work}"
    );
    work.at_most(&[(Op::RedrawAllChildren, 0), (Op::Paint, 0)]);

    let scrolled = repainted(|| {
        host.scroll_line();
    });
    assert!(
        scrolled > 0 && scrolled < whole / 2,
        "{scrolled} of {whole}"
    );
}

// A hero card shows its own shader backdrop, baked for its size, on a
// window with a plain ground: the card's interior and the text on it show
// the bake, a missing shader leaves the card's elevated tone, and the
// window around it keeps its color.
#[test]
fn a_shader_card_bakes_its_own_backdrop() {
    crate::shader::register_for_tests();
    crate::shader::configure(true);
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("24"))
            .element(12, 3, 0, "ui-panel")
            .attr(12, "surface", Some("shader"))
            .attr(12, "backdrop", Some("shader\nmissing.cso"))
            .attr(12, "radius", Some("8"))
            .attr(12, "padding", Some("24"))
            .attr(12, "width", Some("fill"))
            .attr(12, "fill", Some("true"))
            .element(13, 12, 0, "ui-vstack")
            .element(14, 13, 0, "ui-text")
            .text(15, 14, 0, "Hero")
            .element(16, 13, 0, "ui-checkbox")
            .attr(16, "title", Some("On the hero card"));
    });
    host.surface_mut().set_assets(assets());
    let window = host.window();
    assert!(
        ground::current(window).is_none(),
        "the window ground stays plain"
    );
    host.show();
    let before = crate::capture::print_window(window).unwrap();
    let card = placed(&host, 12);
    let tone = pixel(&before, card.left + 12, card.top + 12);

    // The real glow bakes for the card's own size.
    host.apply(|c| {
        c.attr(
            12,
            "backdrop",
            Some("shader\nglow.cso\nhue=0.6\nstrength=1"),
        );
    });
    let start = std::time::Instant::now();
    while !crate::shader::ready() {
        host.surface_mut().poll_shaders();
        assert!(start.elapsed() < std::time::Duration::from_secs(30));
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    host.surface_mut().poll_shaders();
    host.repaint();
    let frame = crate::capture::print_window(window).unwrap();
    let corner = pixel(&frame, card.left + 12, card.top + 12);
    let far = pixel(&frame, card.right - 12, card.bottom - 12);
    assert_ne!(corner, tone, "the card shows its bake");
    assert_ne!(corner, far, "the glow varies across the card");
    let text = placed(&host, 14);
    assert_ne!(
        pixel(&frame, text.right - 2, text.top + 1),
        tone,
        "the text on the card paints the card's bake under it"
    );
    assert_eq!(
        pixel(&frame, 4, 4),
        pixel(&before, 4, 4),
        "the window ground is unchanged"
    );

    // A missing shader leaves the card's own key color, near its tone.
    host.apply(|c| {
        c.attr(12, "backdrop", Some("shader\nmissing.cso"));
    });
    while !crate::shader::ready() {
        host.surface_mut().poll_shaders();
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    host.surface_mut().poll_shaders();
    host.repaint();
    let failed = crate::capture::print_window(window).unwrap();
    assert_eq!(pixel(&failed, card.left + 12, card.top + 12), tone);
    crate::shader::configure(false);
    crate::shader::shutdown();
}

// perf: children inside a layered `ui-scroll-view` render into the scroll
// view's single redirection surface rather than paying per-child
// `WS_EX_LAYERED` DWM setup. Captures inherit the scroll view's color key so
// ground controls inside it still show the backdrop while cards stay opaque,
// and switching back to solid clears all layering.
#[test]
fn scroll_view_children_stay_unlayered_and_capture_keys_through_backdrop() {
    crate::shader::register_for_tests();
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(10, CONTENT, 0, "ui-scroll-view")
            .attr(10, "fill", Some("true"))
            .element(11, 10, 0, "ui-vstack")
            .attr(11, "padding", Some("24"))
            .attr(11, "spacing", Some("16"))
            .element(20, 11, 0, "ui-text")
            .text(21, 20, 0, "Scrolled ground")
            .element(22, 11, 0, "ui-panel")
            .attr(22, "surface", Some("elevated"))
            .attr(22, "padding", Some("16"))
            .element(23, 22, 0, "ui-checkbox")
            .attr(23, "title", Some("Scrolled card"));
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });
    let window = host.window();
    let scroll = host.handle(10);
    let (material, key) = ground::current(window).unwrap();
    assert_eq!(material, Material::Shader);
    assert!(
        !ground::has_layered_children(scroll),
        "scroll view children must stay unlayered when no shader card is nested inside"
    );
    for id in [20, 22, 23] {
        assert_eq!(
            ground::child_key(host.handle(id)),
            None,
            "control {id} inside scroll view should not carry its own color key"
        );
    }

    let backdrop = 0x00d0_6020; // COLORREF of [0x20, 0x60, 0xd0]
    ground::set_image(window, Some(&flat_bake(window, [0x20, 0x60, 0xd0])));
    host.show();
    host.repaint();
    let frame = crate::capture::print_window(window).unwrap();
    let text = placed(&host, 20);
    let card = placed(&host, 22);
    assert_eq!(
        pixel(&frame, text.right - 2, text.top + 1),
        backdrop,
        "ground text inside scroll view must show the baked backdrop"
    );
    let card_pixel = pixel(&frame, card.left + 8, card.top + 8);
    assert_ne!(
        card_pixel, backdrop,
        "elevated card inside scroll view stays opaque"
    );
    assert_ne!(
        card_pixel, key,
        "elevated card does not show the ground key"
    );

    // Switching back to a solid backdrop removes layering cleanly.
    host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("solid"));
    });
    assert!(ground::current(window).is_none());
    assert!(!ground::has_layered_children(window));
    assert!(!ground::has_layered_children(scroll));
}

// perf: on a shader backdrop (which keeps an ordinary opaque top-level frame
// without DwmExtendFrameIntoClientArea), opaque-card children and controls
// that self-paint the shader backdrop (Panel, Text, Icon, Divider, Image,
// InfoBar, Expander body, SearchBox frame) stay unlayered, avoiding per-child
// DWM redirection surfaces while still blending smoothly over the baked
// shader.
#[test]
fn shader_backdrop_keeps_opaque_card_and_self_painted_controls_unlayered() {
    crate::shader::register_for_tests();
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("16"))
            .attr(3, "spacing", Some("8"))
            .element(10, 3, 0, "ui-text")
            .text(11, 10, 0, "Header")
            .element(12, 3, 0, "ui-panel")
            .attr(12, "surface", Some("elevated"))
            .attr(12, "radius", Some("8"))
            .attr(12, "padding", Some("12"))
            .element(13, 12, 0, "ui-vstack")
            .element(14, 13, 0, "ui-button")
            .text(15, 14, 0, "Card Action")
            .element(16, 13, 0, "ui-search-box")
            .attr(16, "placeholder", Some("Filter"))
            .element(17, 3, 0, "ui-info-bar")
            .attr(17, "title", Some("Notice"))
            .attr(17, "message", Some("Ready"))
            .element(18, 3, 0, "ui-expander")
            .attr(18, "title", Some("Details"))
            .attr(18, "expanded", Some("true"))
            .element(19, 18, 0, "ui-text")
            .text(20, 19, 0, "Body");
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });
    let window = host.window();
    assert_eq!(
        ground::current(window).map(|(m, _)| m),
        Some(Material::Shader)
    );
    for id in [10, 12, 14, 16, 17, 18, 19] {
        assert!(
            !ground::is_layered(host.handle(id)),
            "control {id} should stay unlayered on shader backdrop"
        );
        assert!(
            !ground::wants_layer(host.handle(id)),
            "control {id} should not request WS_EX_LAYERED on shader backdrop"
        );
    }
    let (frame, clear) = host
        .surface()
        .search_box_handles(host.tree.key(16).unwrap())
        .unwrap();
    assert!(!ground::is_layered(frame));
    assert!(!ground::is_layered(clear));
    let body = host
        .surface()
        .expander_body_handle(host.tree.key(18).unwrap())
        .unwrap();
    assert!(!ground::is_layered(body));

    let backdrop = 0x00d0_6020;
    ground::set_image(window, Some(&flat_bake(window, [0x20, 0x60, 0xd0])));
    host.show();
    host.repaint();
    let capture = crate::capture::print_window(window).unwrap();
    let header = placed(&host, 10);
    assert_eq!(
        pixel(&capture, header.right - 2, header.top + 1),
        backdrop,
        "self-painted ground text shows baked shader without WS_EX_LAYERED"
    );

    // Transitioning shader -> mica-alt -> solid leaves no stale layer state.
    host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("mica-alt"));
    });
    host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("solid"));
    });
    assert!(ground::current(window).is_none());
    assert!(!ground::has_layered_children(window));
}

// Regression test for the WS_EX_LAYERED | LWA_COLORKEY click-through bug over
// shader backdrops: interactive controls sitting on a Material::Shader window
// ground or ShaderSurface card must self-paint the baked shader backdrop, keep
// plain unlayered HWNDs (neither is_layered nor wants_layer), show the baked
// shader in their padding/corners instead of the color key, and report solid
// Win32 hit-tests even at empty padding pixels far from their text glyphs.
#[test]
fn interactive_controls_over_shader_backdrop_stay_unlayered_and_hit_test_solidly() {
    use windows_sys::Win32::Foundation::LPARAM;
    use windows_sys::Win32::UI::WindowsAndMessaging::{
        CWP_SKIPDISABLED, CWP_SKIPINVISIBLE, ChildWindowFromPointEx, HTCLIENT, SendMessageW,
        WM_NCHITTEST,
    };

    crate::shader::register_for_tests();
    let mut host = TestHost::mount(LIGHT, |c| {
        c.element(3, CONTENT, 0, "ui-vstack")
            .attr(3, "padding", Some("16"))
            .attr(3, "spacing", Some("8"))
            .element(10, 3, 0, "ui-button")
            .attr(10, "emphasis", Some("subtle"))
            .attr(10, "width", Some("220"))
            .text(11, 10, 0, "Hi")
            .element(12, 3, 0, "ui-button")
            .attr(12, "emphasis", Some("standard"))
            .text(13, 12, 0, "Run")
            .element(14, 3, 0, "ui-toggle-switch")
            .attr(14, "title", Some("Auto sync"))
            .attr(14, "checked", Some("false"))
            .element(15, 3, 0, "ui-tabs")
            .attr(15, "label", Some("Views"))
            .attr(15, "tab-style", Some("underline"))
            .attr(15, "selected", Some("a"))
            .element(16, 15, 0, "ui-choice")
            .attr(16, "key", Some("a"))
            .attr(16, "label", Some("One"))
            .element(17, 15, 0, "ui-choice")
            .attr(17, "key", Some("b"))
            .attr(17, "label", Some("Two"))
            .element(18, 15, 0, "ui-tab-panel")
            .element(19, 3, 0, "ui-checkbox")
            .attr(19, "title", Some("Remember"))
            .element(20, 3, 0, "ui-link")
            .text(21, 20, 0, "Docs")
            .element(22, 3, 0, "ui-toolbar")
            .element(23, 22, 0, "ui-toolbar-button")
            .attr(23, "command-key", Some("open"))
            .text(230, 23, 0, "Open")
            .element(24, 3, 0, "ui-slider")
            .attr(24, "min", Some("0"))
            .attr(24, "max", Some("100"))
            .attr(24, "value", Some("40"))
            .element(25, 3, 0, "ui-progress-bar")
            .attr(25, "value", Some("50"))
            .attr(25, "total", Some("100"))
            .element(26, 3, 0, "ui-badge")
            .text(27, 26, 0, "Beta")
            .element(28, 3, 0, "ui-expander")
            .attr(28, "title", Some("More"))
            .element(29, 3, 0, "ui-file-drop-target")
            .attr(29, "drop-style", Some("borderless"))
            .attr(29, "label", Some("Drop"))
            .element(30, 3, 0, "ui-radio-group")
            .attr(30, "label", Some("Mode"))
            .attr(30, "selected", Some("r1"))
            .element(31, 30, 0, "ui-choice")
            .attr(31, "key", Some("r1"))
            .attr(31, "label", Some("Fast"))
            .element(32, 30, 0, "ui-choice")
            .attr(32, "key", Some("r2"))
            .attr(32, "label", Some("Safe"))
            .element(40, 3, 0, "ui-text-field")
            .attr(40, "value", Some("Field"));
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });

    let window = host.window();
    let (material, key) = ground::current(window).unwrap();
    assert_eq!(material, Material::Shader);

    let interactive_ids = [10, 12, 14, 15, 19, 20, 22, 24, 25, 26, 28, 29, 30];
    for id in interactive_ids {
        let hwnd = host.handle(id);
        assert!(
            !ground::is_layered(hwnd),
            "interactive control {id} must not have WS_EX_LAYERED over a shader backdrop"
        );
        assert!(
            !ground::wants_layer(hwnd),
            "interactive control {id} must not request WS_EX_LAYERED over a shader backdrop"
        );
    }
    // Non-self-painting fields on the ground still request layering for rounded corners.
    assert!(
        ground::wants_layer(host.handle(40)),
        "Edit field on shader ground still requests layering"
    );

    // Bake a distinct vivid backdrop and show the window.
    let backdrop = 0x00d0_6020; // COLORREF of [0x20, 0x60, 0xd0]
    ground::set_image(window, Some(&flat_bake(window, [0x20, 0x60, 0xd0])));
    host.show();
    host.repaint();

    // Real Win32 hit-testing at empty padding pixels far from text glyphs.
    let hit_test = |control: HWND, client_pt: POINT, desc: &str| {
        let mut screen = client_pt;
        // SAFETY: `window` and `control` are live on this thread.
        unsafe {
            let hit_child =
                ChildWindowFromPointEx(window, client_pt, CWP_SKIPINVISIBLE | CWP_SKIPDISABLED);
            assert_eq!(
                hit_child, control,
                "{desc}: ChildWindowFromPointEx must hit control, not parent/sibling"
            );
            MapWindowPoints(window, std::ptr::null_mut(), &mut screen, 1);
            let packed = ((screen.y as u32 & 0xffff) << 16) | (screen.x as u32 & 0xffff);
            let nc = SendMessageW(control, WM_NCHITTEST, 0, packed as LPARAM);
            assert_eq!(
                nc, HTCLIENT as isize,
                "{desc}: WM_NCHITTEST must return HTCLIENT"
            );
        }
    };

    // Subtle button: empty left and right padding far from centered "Hi".
    let subtle_rect = placed(&host, 10);
    hit_test(
        host.handle(10),
        POINT {
            x: subtle_rect.left + 4,
            y: (subtle_rect.top + subtle_rect.bottom) / 2,
        },
        "Subtle button left padding",
    );
    hit_test(
        host.handle(10),
        POINT {
            x: subtle_rect.right - 5,
            y: (subtle_rect.top + subtle_rect.bottom) / 2,
        },
        "Subtle button right padding",
    );

    // ToggleSwitch (unchecked): empty interior of the OFF track pill + padding.
    let switch_rect = placed(&host, 14);
    hit_test(
        host.handle(14),
        POINT {
            x: switch_rect.left + 26,
            y: (switch_rect.top + switch_rect.bottom) / 2,
        },
        "ToggleSwitch OFF track interior",
    );
    hit_test(
        host.handle(14),
        POINT {
            x: switch_rect.right - 2,
            y: switch_rect.top + 2,
        },
        "ToggleSwitch trailing padding",
    );

    // Standard button, Checkbox, Link all hit-test solidly at empty padding.
    for (id, name) in [(12, "Standard button"), (19, "Checkbox"), (20, "Link")] {
        let r = placed(&host, id);
        hit_test(
            host.handle(id),
            POINT {
                x: r.right - 2,
                y: r.top + 2,
            },
            name,
        );
    }
    // Tabs: empty corner padding inside tab 0's item rect hits the tab strip.
    let tabs_hwnd = host.handle(15);
    let tabs_rect = placed(&host, 15);
    let mut tab0 = RECT::default();
    // SAFETY: Live tab control on this thread.
    unsafe {
        assert_ne!(
            SendMessageW(
                tabs_hwnd,
                windows_sys::Win32::UI::Controls::TCM_GETITEMRECT,
                0,
                (&mut tab0 as *mut RECT) as LPARAM,
            ),
            0
        );
    }
    hit_test(
        tabs_hwnd,
        POINT {
            x: tabs_rect.left + tab0.left + 2,
            y: tabs_rect.top + tab0.top + 2,
        },
        "Tabs item 0 corner padding",
    );

    // Verify rendered pixels show the true baked shader backdrop (not color_key).
    let frame = crate::capture::print_window(window).unwrap();
    assert_eq!(
        pixel(
            &frame,
            subtle_rect.left + 4,
            (subtle_rect.top + subtle_rect.bottom) / 2
        ),
        backdrop,
        "Subtle button padding must show the baked shader backdrop, not key"
    );
    assert_ne!(
        pixel(
            &frame,
            subtle_rect.left + 4,
            (subtle_rect.top + subtle_rect.bottom) / 2
        ),
        key
    );
    let std_rect = placed(&host, 12);
    assert_eq!(
        pixel(&frame, std_rect.left, std_rect.top),
        backdrop,
        "Standard button outer corner must show the baked shader backdrop"
    );
    assert_eq!(
        pixel(
            &frame,
            switch_rect.left + 26,
            (switch_rect.top + switch_rect.bottom) / 2
        ),
        backdrop,
        "ToggleSwitch OFF track interior must show the baked shader backdrop"
    );
    let tabs_rect = placed(&host, 15);
    assert_eq!(
        pixel(&frame, tabs_rect.right - 2, tabs_rect.top + 2),
        backdrop,
        "Tabs strip empty area must show the baked shader backdrop"
    );
    let check_rect = placed(&host, 19);
    assert_eq!(
        pixel(&frame, check_rect.right - 2, check_rect.top + 2),
        backdrop,
        "Checkbox trailing area must show the baked shader backdrop"
    );
    let link_rect = placed(&host, 20);
    assert_eq!(
        pixel(&frame, link_rect.right - 2, link_rect.top + 2),
        backdrop,
        "Link padding must show the baked shader backdrop"
    );
    let drop_rect = placed(&host, 29);
    assert_eq!(
        pixel(&frame, drop_rect.left + 2, drop_rect.top + 2),
        backdrop,
        "Idle borderless FileDropTarget must show the baked shader backdrop"
    );

    // System backdrops (MicaAlt) still request layering on interactive controls
    // when DwmExtendFrameIntoClientArea(-1) is supported.
    if ground::supported(Material::MicaAlt) {
        host.apply(|c| {
            c.attr(WINDOW, "backdrop", Some("mica-alt"));
        });
        assert!(
            ground::wants_layer(host.handle(10)),
            "Subtle button still requests layering under MicaAlt system backdrop"
        );
    }

    host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("solid"));
    });
    assert!(ground::current(window).is_none());
    assert!(!ground::wants_layer(host.handle(10)));
}
