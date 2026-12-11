//! Unit and integration tests for `host-scene`.

use host_scene::{
    ColorBrush, CursorKind, DefaultWordBreaker, Easing, ElevationAnchor, ElevationMapping, Key,
    Modifiers, NodeId, NodeKind, PointerButton, Scene, SceneEvent, ShadowLayer, WordBreaker,
    parse_color, parse_elevation_border, parse_shadows, resolve_font_stack,
};
use peniko::Color;

fn make_box(scene: &mut Scene, id: u64, w: &str, h: &str) -> NodeId {
    let nid = NodeId(id);
    scene.create_node(nid, NodeKind::Box);
    scene.set_attr(nid, "layout-w", w);
    scene.set_attr(nid, "layout-h", h);
    nid
}

#[test]
fn optical_size_font_stack_resolution() {
    assert!(resolve_font_stack("Segoe UI Variable", 10.0).starts_with("Segoe UI Variable Small,"));
    assert!(
        resolve_font_stack("Segoe UI Variable", 14.0)
            .starts_with("Segoe UI Variable Text, Segoe UI, sans-serif")
    );
    assert!(
        resolve_font_stack("Segoe UI Variable Text", 20.0)
            .starts_with("Segoe UI Variable Display,")
    );
    assert!(resolve_font_stack("Cascadia Code", 14.0).starts_with("Cascadia Code,"));
}

#[test]
fn layout_row_column_stack_and_absolute() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "400", "300");
    scene.set_attr(root, "layout-dir", "column");
    scene.set_attr(root, "layout-pad", "10,10,10,10");
    scene.set_attr(root, "layout-gap", "8");

    let row = make_box(&mut scene, 2, "100%", "40");
    scene.set_attr(row, "layout-dir", "row");
    scene.set_attr(row, "layout-gap", "10");

    let c1 = make_box(&mut scene, 3, "80", "40");
    let c2 = make_box(&mut scene, 4, "auto", "40");
    scene.set_attr(c2, "layout-grow", "1");
    scene.set_children(row, &[c1, c2]);

    let stack = make_box(&mut scene, 5, "200", "100");
    scene.set_attr(stack, "layout-dir", "stack");
    let s1 = make_box(&mut scene, 6, "200", "100");
    let s2 = make_box(&mut scene, 7, "50", "50");
    scene.set_children(stack, &[s1, s2]);

    let abs_badge = make_box(&mut scene, 8, "24", "24");
    scene.set_attr(abs_badge, "layout-pos", "absolute");
    scene.set_attr(abs_badge, "layout-inset", "12,12,,");

    scene.set_children(root, &[row, stack, abs_badge]);
    scene.set_root(Some(root));
    scene.layout(400.0, 300.0, 1.0);

    let r1 = scene.node(c1).unwrap().abs_rect;
    let r2 = scene.node(c2).unwrap().abs_rect;
    assert_eq!(r1.x0, 10.0);
    assert_eq!(r1.width(), 80.0);
    assert_eq!(r2.x0, 100.0);
    assert!((r2.width() - 290.0).abs() < 0.5);

    // Stack overlays s1 and s2 at the same origin.
    let rs1 = scene.node(s1).unwrap().abs_rect;
    let rs2 = scene.node(s2).unwrap().abs_rect;
    assert_eq!(rs1.x0, rs2.x0);
    assert_eq!(rs1.y0, rs2.y0);
    // Front-most child in stack (`s2`) wins hit test inside overlap.
    assert_eq!(
        scene.hit_test((rs2.x0 + 10.0) as f32, (rs2.y0 + 10.0) as f32),
        Some(s2)
    );
    // Outside `s2` but inside `s1`, `s1` wins.
    assert_eq!(
        scene.hit_test((rs1.x0 + 100.0) as f32, (rs1.y0 + 60.0) as f32),
        Some(s1)
    );

    // Absolute badge inset top=12, right=12 in 400x300 root.
    let rb = scene.node(abs_badge).unwrap().abs_rect;
    assert!((rb.y0 - 12.0).abs() < 0.5);
    assert!((rb.x1 - (400.0 - 12.0)).abs() < 0.5);
}

#[test]
fn hit_test_respects_circle_radius_and_clip() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "200", "200");
    scene.set_attr(root, "layout-dir", "stack");

    let clipped = make_box(&mut scene, 2, "100", "100");
    scene.set_attr(clipped, "clip", "true");
    let overflow_child = make_box(&mut scene, 3, "180", "180");
    scene.set_children(clipped, &[overflow_child]);

    let circle = NodeId(4);
    scene.create_node(circle, NodeKind::Shape);
    scene.set_attr(circle, "layout-pos", "absolute");
    scene.set_attr(circle, "layout-inset", "100,,,100");
    scene.set_attr(circle, "layout-w", "100");
    scene.set_attr(circle, "layout-h", "100");
    scene.set_attr(circle, "shape-kind", "circle");

    scene.set_children(root, &[clipped, circle]);
    scene.set_root(Some(root));
    scene.layout(200.0, 200.0, 1.0);

    // Inside clipped container hits overflow_child; outside hits root (not overflow_child).
    assert_eq!(scene.hit_test(50.0, 50.0), Some(overflow_child));
    assert_eq!(scene.hit_test(150.0, 50.0), Some(root));

    // Circle centered at (150, 150) radius 50: center hits circle, corner (102, 102) misses.
    assert_eq!(scene.hit_test(150.0, 150.0), Some(circle));
    assert_eq!(scene.hit_test(102.0, 102.0), Some(root));
}

#[test]
fn focus_tab_traversal_and_disable_reconciliation() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "300", "200");
    let a = make_box(&mut scene, 2, "100", "30");
    let b = make_box(&mut scene, 3, "100", "30");
    let c = make_box(&mut scene, 4, "100", "30");
    scene.set_attr(a, "focusable", "true");
    scene.set_attr(b, "focusable", "true");
    scene.set_attr(c, "focusable", "true");
    scene.set_children(root, &[a, b, c]);
    scene.set_root(Some(root));
    scene.layout(300.0, 200.0, 1.0);

    // Forward Tab cycle: None -> a -> b -> c -> a
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(a));
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(b));
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(c));
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(a));

    // Shift+Tab wraps backwards: a -> c
    scene.key_down(
        Key::Tab,
        Modifiers {
            shift: true,
            ..Default::default()
        },
    );
    assert_eq!(scene.focused(), Some(c));

    // Disabling the currently focused node clears focus and emits FocusChange(false).
    let _ = scene.drain_events();
    scene.set_attr(c, "a11y-disabled", "true");
    assert_eq!(scene.focused(), None);
    let evs = scene.drain_events();
    assert!(evs.contains(&SceneEvent::FocusChange {
        node: c,
        focused: false
    }));
}

#[test]
fn pointer_capture_latest_move_coalescing_and_normalized_coords() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "400", "200");
    let slider = make_box(&mut scene, 2, "200", "40");
    scene.set_attr(slider, "capture-pointer", "on-press");
    scene.set_attr(slider, "cursor", "ew-resize");
    scene.set_children(root, &[slider]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);

    scene.pointer_down(50.0, 20.0, PointerButton::Primary);
    assert_eq!(scene.captured(), Some(slider));
    assert_eq!(scene.cursor(), CursorKind::EwResize);

    // Rapid moves coalesce to LatestMove, even when dragging past slider bounds.
    scene.pointer_move(100.0, 20.0, PointerButton::Primary);
    scene.pointer_move(150.0, 20.0, PointerButton::Primary);
    scene.pointer_move(260.0, 20.0, PointerButton::Primary);
    scene.pointer_up(260.0, 20.0, PointerButton::Primary);

    assert_eq!(scene.captured(), None);
    let events = scene.drain_events();

    let moves: Vec<_> = events
        .iter()
        .filter(|e| matches!(e, SceneEvent::PointerMove { .. }))
        .collect();
    assert_eq!(moves.len(), 1, "consecutive moves must coalesce to 1");
    assert!(matches!(
        moves[0],
        SceneEvent::PointerMove { node, x_frac, .. }
            if *node == slider && (*x_frac - 1.0).abs() < 1e-5
    ));

    // Move must precede terminal PointerUp.
    let move_idx = events
        .iter()
        .position(|e| matches!(e, SceneEvent::PointerMove { .. }))
        .unwrap();
    let up_idx = events
        .iter()
        .position(|e| matches!(e, SceneEvent::PointerUp { .. }))
        .unwrap();
    assert!(move_idx < up_idx);
    // Released outside slider -> no Click event.
    assert!(!events.iter().any(|e| matches!(e, SceneEvent::Click { .. })));
}

#[test]
fn scroll_container_clamps_and_offsets_children() {
    let mut scene = Scene::new();
    let scroll = NodeId(1);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "layout-w", "200");
    scene.set_attr(scroll, "layout-h", "100");
    scene.set_attr(scroll, "scroll-axis", "y");

    let tall = make_box(&mut scene, 2, "200", "350");
    scene.set_children(scroll, &[tall]);
    scene.set_root(Some(scroll));
    scene.layout(200.0, 100.0, 1.0);

    assert_eq!(scene.node(tall).unwrap().abs_rect.y0, 0.0);
    scene.scroll(50.0, 50.0, 10.0, 120.0);
    assert_eq!(scene.node(tall).unwrap().abs_rect.y0, -120.0);

    // Clamp at max_y = 350 - 100 = 250.
    scene.scroll(50.0, 50.0, 0.0, 500.0);
    let evs = scene.drain_events();
    assert!(evs.iter().any(|e| matches!(
        e,
        SceneEvent::Scroll {
            node,
            x,
            y,
            view_h,
            content_h,
            ..
        } if *node == scroll
            && (*x - 0.0).abs() < 1e-3
            && (*y - 250.0).abs() < 1e-3
            && (*view_h - 100.0).abs() < 1e-3
            && (*content_h - 350.0).abs() < 1e-3
    )));
}

#[test]
fn layout_wrap_moves_overflowing_children_to_a_second_line() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "300", "200");
    scene.set_attr(root, "layout-dir", "column");
    scene.set_attr(root, "layout-align", "start");

    let bar = make_box(&mut scene, 2, "200", "auto");
    scene.set_attr(bar, "layout-dir", "row");
    scene.set_attr(bar, "layout-align", "start");
    scene.set_attr(bar, "layout-wrap", "wrap");
    let c1 = make_box(&mut scene, 3, "80", "20");
    let c2 = make_box(&mut scene, 4, "80", "20");
    let c3 = make_box(&mut scene, 5, "80", "20");
    scene.set_children(bar, &[c1, c2, c3]);
    scene.set_children(root, &[bar]);
    scene.set_root(Some(root));
    scene.layout(300.0, 200.0, 1.0);

    let r1 = scene.node(c1).unwrap().abs_rect;
    let r2 = scene.node(c2).unwrap().abs_rect;
    let r3 = scene.node(c3).unwrap().abs_rect;
    assert_eq!((r1.x0, r1.y0), (0.0, 0.0));
    assert_eq!((r2.x0, r2.y0), (80.0, 0.0));
    assert_eq!((r3.x0, r3.y0), (0.0, 20.0), "third child wraps");
    assert_eq!(r3.width(), 80.0, "wrapped children keep their size");
    assert_eq!(scene.node(bar).unwrap().abs_rect.height(), 40.0);

    // `nowrap` (or any other value) restores a single shrinking line.
    scene.set_attr(bar, "layout-wrap", "nowrap");
    scene.layout(300.0, 200.0, 1.0);
    let r3 = scene.node(c3).unwrap().abs_rect;
    assert_eq!(r3.y0, 0.0);
    assert!(r3.x0 > scene.node(c2).unwrap().abs_rect.x0);
}

#[test]
fn layout_stack_below_flips_row_to_column_when_narrow() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "100%", "100%");
    scene.set_attr(root, "layout-dir", "column");
    scene.set_attr(root, "layout-pad", "0,10,0,10");

    let row = make_box(&mut scene, 2, "auto", "auto");
    scene.set_attr(row, "layout-dir", "row");
    scene.set_attr(row, "layout-align", "start");
    scene.set_attr(row, "layout-stack-below", "400");
    let c1 = make_box(&mut scene, 3, "100", "20");
    let c2 = make_box(&mut scene, 4, "100", "20");
    scene.set_children(row, &[c1, c2]);
    scene.set_children(root, &[row]);
    scene.set_root(Some(root));

    // Wide: 600 - 20 padding = 580 available >= 400, stays a row.
    scene.layout(600.0, 200.0, 1.0);
    let r1 = scene.node(c1).unwrap().abs_rect;
    let r2 = scene.node(c2).unwrap().abs_rect;
    assert_eq!((r1.x0, r1.y0), (10.0, 0.0));
    assert_eq!((r2.x0, r2.y0), (110.0, 0.0));

    // Narrow: 405 - 20 padding = 385 available < 400, stacks as a column.
    scene.layout(405.0, 200.0, 1.0);
    let r1 = scene.node(c1).unwrap().abs_rect;
    let r2 = scene.node(c2).unwrap().abs_rect;
    assert_eq!((r1.x0, r1.y0), (10.0, 0.0));
    assert_eq!((r2.x0, r2.y0), (10.0, 20.0));
    assert_eq!(scene.node(row).unwrap().abs_rect.height(), 40.0);

    // Back to wide: the breakpoint is re-evaluated on every layout.
    scene.layout(420.0, 200.0, 1.0);
    let r2 = scene.node(c2).unwrap().abs_rect;
    assert_eq!((r2.x0, r2.y0), (110.0, 0.0));

    // `0` disables the breakpoint.
    scene.set_attr(row, "layout-stack-below", "0");
    scene.layout(200.0, 200.0, 1.0);
    let r2 = scene.node(c2).unwrap().abs_rect;
    assert_eq!(r2.y0, 0.0);
}

#[test]
fn visible_scroll_range_and_scroll_to_clamp() {
    let mut scene = Scene::new();
    let scroll = NodeId(1);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "layout-w", "200");
    scene.set_attr(scroll, "layout-h", "100");
    scene.set_attr(scroll, "scroll-axis", "y");
    let tall = make_box(&mut scene, 2, "200", "350");
    scene.set_children(scroll, &[tall]);
    scene.set_root(Some(scroll));

    // Requested before the first layout: clamped and reported once measured.
    scene.scroll_to(scroll, 0.0, 1000.0);
    assert!(scene.drain_events().is_empty());
    scene.layout(200.0, 100.0, 1.0);
    assert_eq!(scene.visible_scroll_range(scroll), Some((250.0, 100.0)));
    assert_eq!(scene.node(tall).unwrap().abs_rect.y0, -250.0);
    let scroll_ys = |events: Vec<SceneEvent>| -> Vec<f64> {
        events
            .into_iter()
            .filter_map(|e| match e {
                SceneEvent::Scroll { node, y, .. } if node == scroll => Some(y),
                _ => None,
            })
            .collect()
    };
    assert_eq!(scroll_ys(scene.drain_events()), vec![250.0]);

    // In range: applied directly, children follow, hit-testing tracks them.
    scene.scroll_to(scroll, 0.0, 120.0);
    assert_eq!(scene.visible_scroll_range(scroll), Some((120.0, 100.0)));
    assert_eq!(scene.node(tall).unwrap().abs_rect.y0, -120.0);
    assert_eq!(scroll_ys(scene.drain_events()), vec![120.0]);

    // Clamped at both ends; the disallowed x axis is left alone.
    scene.scroll_to(scroll, 50.0, -40.0);
    assert_eq!(scene.visible_scroll_range(scroll), Some((0.0, 100.0)));
    assert_eq!(scene.node(scroll).unwrap().scroll_x, 0.0);
    assert_eq!(scroll_ys(scene.drain_events()), vec![0.0]);
    scene.scroll_to(scroll, 0.0, 9999.0);
    assert_eq!(scene.visible_scroll_range(scroll), Some((250.0, 100.0)));
    assert_eq!(scroll_ys(scene.drain_events()), vec![250.0]);

    // No change, non-finite, and non-scroll targets emit nothing.
    scene.scroll_to(scroll, 0.0, 400.0);
    scene.scroll_to(scroll, 0.0, f64::NAN);
    scene.scroll_to(tall, 0.0, 10.0);
    assert!(scene.drain_events().is_empty());
    assert_eq!(scene.visible_scroll_range(tall), None);
    assert_eq!(scene.visible_scroll_range(NodeId(99)), None);
}

#[test]
fn resize_cursors_parse_from_wire_names() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "100", "100");
    scene.set_attr(root, "layout-dir", "row");
    let ew = make_box(&mut scene, 2, "50", "100");
    scene.set_attr(ew, "cursor", "ew-resize");
    let ns = make_box(&mut scene, 3, "50", "100");
    scene.set_attr(ns, "cursor", "ns-resize");
    scene.set_children(root, &[ew, ns]);
    scene.set_root(Some(root));
    scene.layout(100.0, 100.0, 1.0);

    scene.pointer_move(25.0, 50.0, PointerButton::None);
    assert_eq!(scene.cursor(), CursorKind::EwResize);
    scene.pointer_move(75.0, 50.0, PointerButton::None);
    assert_eq!(scene.cursor(), CursorKind::NsResize);
}

#[test]
fn elevation_border_wire_values_parse() {
    let control = parse_elevation_border("control-light").unwrap();
    assert_eq!(
        control.mapping,
        ElevationMapping::Absolute(ElevationAnchor::Bottom)
    );
    assert_eq!(control.stops[0].position, 0.99);
    assert_eq!(control.stops[0].color, Color::from_rgba8(0, 0, 0, 0x29));
    assert_eq!(control.stops[1].position, 3.0);
    assert_eq!(control.stops[1].color, Color::from_rgba8(0, 0, 0, 0x0F));
    assert_eq!(
        parse_elevation_border("control-dark").unwrap().mapping,
        ElevationMapping::Absolute(ElevationAnchor::Top)
    );
    let accent = parse_elevation_border("accent-dark").unwrap();
    assert_eq!(accent.stops[0].color, Color::from_rgba8(0, 0, 0, 0x23));
    assert_eq!(
        accent.stops[1].color,
        Color::from_rgba8(255, 255, 255, 0x14)
    );
    let text = parse_elevation_border("text-dark").unwrap();
    assert_eq!((text.stops[0].position, text.stops[1].position), (1.0, 2.0));
    assert_eq!(text.stops[0].color, Color::from_rgba8(255, 255, 255, 0x8B));
    let circle = parse_elevation_border("circle-light").unwrap();
    assert_eq!(circle.mapping, ElevationMapping::Relative);
    assert_eq!(
        (circle.stops[0].position, circle.stops[1].position),
        (0.5, 0.7)
    );
    let focused = parse_elevation_border("text-focused:#005FB8FF,#0000000F").unwrap();
    assert_eq!(focused.stops[0].position, 2.0);
    assert_eq!(focused.stops[1].position, 2.0);
    assert_eq!(
        focused.stops[0].color,
        Color::from_rgba8(0, 0x5F, 0xB8, 0xFF)
    );
    assert_eq!(focused.stops[1].color, Color::from_rgba8(0, 0, 0, 0x0F));
    assert_eq!(parse_elevation_border("none"), None);
    assert_eq!(parse_elevation_border("text-focused:#005FB8FF"), None);
    assert_eq!(parse_elevation_border("control-sepia"), None);
}

#[test]
fn shadow_wire_values_parse() {
    let dialog = parse_shadows("dialog-light");
    assert_eq!(
        dialog,
        vec![
            ShadowLayer {
                offset_x: 0.0,
                offset_y: 2.0,
                blur: 21.0,
                color: Color::from_rgba8(0, 0, 0, 0x26),
            },
            ShadowLayer {
                offset_x: 0.0,
                offset_y: 32.0,
                blur: 64.0,
                color: Color::from_rgba8(0, 0, 0, 0x30),
            },
        ]
    );
    assert_eq!(dialog[1].std_dev(), 32.0);
    let mixed = parse_shadows("1,-2,3,#11223344; flyout-dark ;bogus;1,2,#000000FF");
    assert_eq!(mixed.len(), 2);
    assert_eq!(mixed[0].offset_y, -2.0);
    assert_eq!(mixed[0].color, Color::from_rgba8(0x11, 0x22, 0x33, 0x44));
    assert_eq!(mixed[1].offset_y, 8.0);
    assert_eq!(mixed[1].blur, 16.0);
    assert_eq!(mixed[1].color, Color::from_rgba8(0, 0, 0, 0x42));
    assert!(parse_shadows("none").is_empty());
    assert!(parse_shadows("").is_empty());
    for preset in ["card-rest", "card-hover", "tooltip", "flyout", "dialog"] {
        assert!(!parse_shadows(&format!("{preset}-light")).is_empty());
        assert!(!parse_shadows(&format!("{preset}-dark")).is_empty());
    }
}

/// Render a 40x24 DIP border box carrying `attrs` into a 48x32 frame, twice,
/// asserting the two renders are bit-identical.
fn render_box(attrs: &[(&str, &str)]) -> Vec<u8> {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "48", "32");
    scene.set_attr(root, "layout-dir", "stack");
    let node = make_box(&mut scene, 2, "40", "24");
    for (key, value) in attrs {
        scene.set_attr(node, key, value);
    }
    scene.set_children(root, &[node]);
    scene.set_root(Some(root));
    scene.layout(48.0, 32.0, 1.0);
    let first = scene.render_rgba(48, 32);
    let second = scene.render_rgba(48, 32);
    assert_eq!(
        first.pixels, second.pixels,
        "vello_cpu must be bit-deterministic"
    );
    first.pixels
}

fn px(pixels: &[u8], width: usize, x: usize, y: usize) -> [u8; 4] {
    let i = (y * width + x) * 4;
    [pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]]
}

fn assert_near(actual: u8, expected: u8, what: &str) {
    assert!(
        actual.abs_diff(expected) <= 2,
        "{what}: got {actual}, expected about {expected}"
    );
}

fn distinct_alphas(pixels: &[u8]) -> usize {
    let (chunks, _) = pixels.as_chunks::<4>();
    let mut alphas: Vec<u8> = chunks.iter().map(|p| p[3]).collect();
    alphas.sort_unstable();
    alphas.dedup();
    alphas.len()
}

#[test]
fn elevation_borders_render_fluent_gradients() {
    let border = [("border-width", "1"), ("radius", "4")];

    // Light control: bottom-anchored 3 DIP band, darker at the bottom.
    let light = render_box(&[
        border[0],
        border[1],
        ("paint-elevation-border", "control-light"),
    ]);
    assert_near(px(&light, 48, 20, 23)[3], 0x29, "light bottom border");
    assert_near(px(&light, 48, 20, 0)[3], 0x0F, "light top border");
    assert_near(px(&light, 48, 0, 12)[3], 0x0F, "light side border");
    assert_eq!(px(&light, 48, 20, 12), [0, 0, 0, 0], "interior untouched");
    assert_eq!(px(&light, 48, 44, 28), [0, 0, 0, 0], "outside untouched");
    assert!(
        distinct_alphas(&light) > 3,
        "rounded corners are anti-aliased"
    );

    // A solid border of the same width covers the same pixels in one colour.
    let solid = render_box(&[border[0], border[1], ("border-color", "#0000000F")]);
    assert_near(
        px(&solid, 48, 20, 0)[3],
        px(&light, 48, 20, 0)[3],
        "solid top",
    );
    assert_near(px(&solid, 48, 20, 23)[3], 0x0F, "solid bottom");

    // Dark control: top-anchored band, lighter at the top.
    let dark = render_box(&[
        border[0],
        border[1],
        ("paint-elevation-border", "control-dark"),
    ]);
    assert_near(px(&dark, 48, 20, 0)[3], 0x18, "dark top border");
    assert_near(px(&dark, 48, 20, 23)[3], 0x12, "dark bottom border");
    let top = px(&dark, 48, 20, 0);
    assert_near(top[0], top[3], "white is premultiplied");

    // Focused text field: 2 DIP bottom border (`t,r,b,l`), hard-edged 2 DIP
    // accent bottom band.
    let focused = render_box(&[
        ("border-width", "1,1,2,1"),
        ("radius", "2"),
        ("paint-elevation-border", "text-focused:#005FB8FF,#0000000F"),
    ]);
    for y in [22, 23] {
        let accent = px(&focused, 48, 20, y);
        for (channel, expected) in accent.into_iter().zip([0, 0x5F, 0xB8, 0xFF]) {
            assert_near(channel, expected, "focused accent band");
        }
    }
    assert_near(
        px(&focused, 48, 0, 21)[3],
        0x0F,
        "focused side just above band",
    );
    assert_near(px(&focused, 48, 0, 12)[3], 0x0F, "focused side");
    assert_near(px(&focused, 48, 20, 0)[3], 0x0F, "focused top border");
    assert_eq!(
        px(&focused, 48, 20, 21),
        [0, 0, 0, 0],
        "padding box untouched"
    );
    assert!(distinct_alphas(&focused) > 3);

    // Without a border width there is no border to paint.
    let none = render_box(&[("paint-elevation-border", "control-light")]);
    assert!(none.iter().all(|&b| b == 0));

    // Slider thumb as a `prim-shape` circle: relative 0.5 -> 0.7 stroke ramp.
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "32", "32");
    scene.set_attr(root, "layout-dir", "stack");
    let thumb = NodeId(2);
    scene.create_node(thumb, NodeKind::Shape);
    scene.set_attr(thumb, "layout-w", "32");
    scene.set_attr(thumb, "layout-h", "32");
    scene.set_attr(thumb, "shape-kind", "circle");
    scene.set_attr(thumb, "stroke-color", "#FF0000FF");
    scene.set_attr(thumb, "stroke-width", "2");
    scene.set_attr(thumb, "paint-elevation-border", "circle-light");
    scene.set_children(root, &[thumb]);
    scene.set_root(Some(root));
    scene.layout(32.0, 32.0, 1.0);
    let circle = scene.render_rgba(32, 32).pixels;
    assert_eq!(circle, scene.render_rgba(32, 32).pixels);
    // The stroke is centred on the r = 16 circle: rows 0 and 31 at x = 16.
    let top = px(&circle, 32, 16, 0);
    let bottom = px(&circle, 32, 16, 31);
    assert_eq!(top[0], 0, "gradient replaces stroke-color");
    assert_near(top[3], 0x0F, "circle top");
    assert_near(bottom[3], 0x29, "circle bottom");
}

#[test]
fn drop_shadows_render_soft_falloff_outside_the_node() {
    let shadow_frame = |preset: &str, fill: Option<&str>| -> Vec<u8> {
        let mut scene = Scene::new();
        let root = make_box(&mut scene, 1, "200", "200");
        scene.set_attr(root, "layout-dir", "stack");
        let card = make_box(&mut scene, 2, "80", "40");
        scene.set_attr(card, "layout-pos", "absolute");
        scene.set_attr(card, "layout-inset", "60,,,60");
        scene.set_attr(card, "radius", "8");
        // `clip` clips the card's children, never its own shadow.
        scene.set_attr(card, "clip", "true");
        scene.set_attr(card, "paint-shadow", preset);
        if let Some(fill) = fill {
            scene.set_attr(card, "fill", fill);
        }
        let content = make_box(&mut scene, 3, "10", "10");
        scene.set_children(card, &[content]);
        scene.set_children(root, &[card]);
        scene.set_root(Some(root));
        scene.layout(200.0, 200.0, 1.0);
        let first = scene.render_rgba(200, 200);
        let second = scene.render_rgba(200, 200);
        assert_eq!(
            first.pixels, second.pixels,
            "{preset} must be deterministic"
        );
        first.pixels
    };
    // Card spans x 60..140, y 60..100.
    // Compare rows `d` DIPs below the bottom edge and above the top edge.
    for (preset, d) in [
        ("card-rest-light", 0),
        ("flyout-dark", 2),
        ("dialog-light", 10),
    ] {
        let pixels = shadow_frame(preset, Some("#FFFFFFFF"));
        let below = px(&pixels, 200, 100, 100 + d);
        let above = px(&pixels, 200, 100, 59 - d);
        assert!(below[3] > 0, "{preset}: shadow below the card");
        assert_eq!(below[..3], [0, 0, 0], "{preset}: shadow is black");
        assert!(
            below[3] > above[3],
            "{preset}: offset pushes the shadow down"
        );
        assert_eq!(px(&pixels, 200, 100, 80), [255; 4], "{preset}: fill on top");
        assert_eq!(px(&pixels, 200, 0, 0), [0; 4], "{preset}: falloff ends");
        assert!(
            distinct_alphas(&pixels) > 4,
            "{preset}: soft gradient falloff"
        );
    }

    // Translucent cards do not show their own shadow through the fill.
    let hollow = shadow_frame("flyout-dark", None);
    assert_eq!(px(&hollow, 200, 100, 80), [0; 4]);
    assert!(px(&hollow, 200, 100, 102)[3] > 0);
    let flyout = shadow_frame("flyout-dark", Some("#FFFFFFFF"));
    assert_eq!(px(&hollow, 200, 100, 102), px(&flyout, 200, 100, 102));

    // A zero-blur explicit layer is a hard, offset copy of the shape.
    let hard = shadow_frame("4,4,0,#FF0000FF", None);
    assert_eq!(px(&hard, 200, 142, 80), [255, 0, 0, 255]);
    assert_eq!(px(&hard, 200, 146, 80), [0; 4]);
    assert_eq!(px(&hard, 200, 100, 80), [0; 4]);
}

#[test]
fn shadow_changes_damage_the_shadow_extent() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "400", "400");
    scene.set_attr(root, "layout-dir", "stack");
    let card = make_box(&mut scene, 2, "80", "40");
    scene.set_attr(card, "layout-pos", "absolute");
    scene.set_attr(card, "layout-inset", "100,,,100");
    scene.set_children(root, &[card]);
    scene.set_root(Some(root));
    scene.layout(400.0, 400.0, 1.0);
    scene.clear_damage();

    scene.set_attr(card, "paint-shadow", "flyout-light");
    let viewport = kurbo::Rect::new(0.0, 0.0, 400.0, 400.0);
    let damage = scene.damage().bounds(viewport).expect("shadow damages");
    // flyout: y offset 8, sigma 8, so the shadow reaches 140 + 8 + 24 = 172.
    assert!(damage.y1 >= 172.0, "{damage:?}");
    assert!(damage.x0 <= 100.0 - 24.0, "{damage:?}");
    assert!(!damage.contains(kurbo::Point::new(10.0, 10.0)));
}

#[test]
fn transitions_interpolate_retarget_and_mark_damage() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "200", "100");
    scene.set_attr(root, "fill", "#000000FF");
    scene.set_attr(root, "scale", "1.0");
    scene.set_attr(root, "transition", "fill:100:linear,scale:200:ease-out");
    scene.set_root(Some(root));
    scene.layout(200.0, 100.0, 1.0);
    scene.clear_damage();

    scene.set_now_ms(1000);
    scene.set_attr(root, "fill", "#FFFFFFFF");
    scene.set_attr(root, "scale", "2.0");
    assert!(scene.damage().is_dirty());
    assert!(scene.has_active_transitions());

    scene.clear_damage();
    let still_active = scene.step_transitions(1050);
    assert!(still_active);
    assert!(scene.damage().is_dirty());
    let mid_fill = scene.node(root).unwrap().effective_fill().unwrap();
    assert!((mid_fill.components[0] - 0.5).abs() < 0.05);
    let mid_scale = scene.node(root).unwrap().effective_scale();
    assert!(mid_scale > 1.2 && mid_scale < 2.0);

    // Finish both transitions at t=1200.
    scene.clear_damage();
    let still_active = scene.step_transitions(1200);
    assert!(!still_active);
    assert!(scene.damage().is_dirty());
    assert_eq!(
        scene.node(root).unwrap().effective_fill(),
        Some(Color::from_rgba8(255, 255, 255, 255))
    );
    assert!((scene.node(root).unwrap().effective_scale() - 2.0).abs() < 1e-4);

    // Easing monotonicity sanity check.
    for ease in [
        Easing::Linear,
        Easing::Ease,
        Easing::EaseIn,
        Easing::EaseOut,
        Easing::EaseInOut,
    ] {
        assert!((ease.sample(0.0) - 0.0).abs() < 1e-4);
        assert!((ease.sample(1.0) - 1.0).abs() < 1e-4);
    }
}

#[test]
fn text_edit_ime_guard_password_mode_and_word_breaker() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "320", "120");
    let edit = NodeId(2);
    scene.create_node(edit, NodeKind::TextEdit);
    scene.set_attr(edit, "layout-w", "300");
    scene.set_attr(edit, "layout-h", "36");
    scene.set_attr(edit, "value", "hello world");

    let pw = NodeId(3);
    scene.create_node(pw, NodeKind::TextEdit);
    scene.set_attr(pw, "layout-w", "300");
    scene.set_attr(pw, "layout-h", "36");
    scene.set_attr(pw, "input-mode", "password");

    scene.set_children(root, &[edit, pw]);
    scene.set_root(Some(root));
    scene.layout(320.0, 120.0, 1.0);

    // Focus plain edit and start IME composition.
    assert!(scene.set_focus(Some(edit)));
    scene.ime_start_composition();
    scene.ime_preedit("にほん", Some((9, 9)));
    assert!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .is_composing()
    );

    // Controlled sync while composing MUST defer and NOT clobber preedit.
    scene.set_attr(edit, "value", "from-roc");
    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert!(st.is_composing());
        assert!(st.has_pending_controlled_sync());
        assert_eq!(st.committed_text(), "hello world");
        assert!(st.displayed_text().contains("にほん"));
    }

    // Empty preedit clears compose without panicking.
    scene.ime_preedit("", None);
    // End composition settles deferred controlled sync cleanly.
    scene.ime_end_composition();
    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert!(!st.is_composing());
        assert!(!st.has_pending_controlled_sync());
        assert_eq!(st.committed_text(), "from-roc");
    }

    // Password mode masks display text and clamps Ctrl+Left word jumps to start.
    assert!(scene.set_focus(Some(pw)));
    scene.text_input("my secret!pass");
    {
        let st = scene.node(pw).unwrap().text_edit.as_ref().unwrap();
        assert_eq!(st.committed_text(), "my secret!pass");
        assert_eq!(st.displayed_text().chars().count(), 14);
        assert!(st.displayed_text().chars().all(|c| c == '•'));
    }
    scene.key_down(
        Key::ArrowLeft,
        Modifiers {
            ctrl: true,
            ..Default::default()
        },
    );
    scene.text_input("X");
    assert_eq!(
        scene
            .node(pw)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "Xmy secret!pass"
    );

    // DefaultWordBreaker handles English contractions and CJK cleanly.
    let breaker = DefaultWordBreaker;
    assert_eq!(breaker.next_word_boundary("don't stop", 0), 5);
    assert_eq!(breaker.prev_word_boundary("don't stop", 10), 6);
    assert_eq!(breaker.next_word_boundary("日本語", 0), 3);

    // Custom WordBreaker override works via Scene::set_word_breaker.
    struct FixedStepBreaker;
    impl WordBreaker for FixedStepBreaker {
        fn prev_word_boundary(&self, _text: &str, byte_index: usize) -> usize {
            byte_index.saturating_sub(2)
        }
        fn next_word_boundary(&self, text: &str, byte_index: usize) -> usize {
            (byte_index + 2).min(text.len())
        }
    }
    scene.set_word_breaker(Box::new(FixedStepBreaker));
    assert!(scene.set_focus(Some(edit)));
    scene.key_down(
        Key::ArrowLeft,
        Modifiers {
            ctrl: true,
            ..Default::default()
        },
    );
    let _ = scene.drain_events();
}

#[test]
fn vello_cpu_rendering_is_bit_deterministic_and_swizzles_bgra() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "160", "120");
    scene.set_attr(root, "fill", "#203040FF");
    scene.set_attr(root, "radius", "8");
    scene.set_attr(root, "border-color", "#FFFFFFFF");
    scene.set_attr(root, "border-width", "2");
    scene.set_attr(root, "layout-pad", "12,12,12,12");
    scene.set_attr(root, "layout-gap", "8");

    let bars = NodeId(2);
    scene.create_node(bars, NodeKind::Shape);
    scene.set_attr(bars, "layout-w", "120");
    scene.set_attr(bars, "layout-h", "40");
    scene.set_attr(bars, "shape-kind", "bars");
    scene.set_attr(
        bars,
        "shape-bars",
        "0.0,0.5,0.4,0.5,2,#FF0000FF;0.5,0.0,0.4,1.0,2,#00FF00FF",
    );

    let path_shape = NodeId(3);
    scene.create_node(path_shape, NodeKind::Shape);
    scene.set_attr(path_shape, "layout-w", "40");
    scene.set_attr(path_shape, "layout-h", "40");
    scene.set_attr(path_shape, "shape-kind", "path");
    scene.set_attr(path_shape, "shape-path", "M 4 4 L 36 4 L 20 36 Z");
    scene.set_attr(path_shape, "fill", "#60CDFFFF");

    scene.set_children(root, &[bars, path_shape]);
    scene.set_root(Some(root));
    scene.layout(160.0, 120.0, 1.0);

    let frame1 = scene.render_rgba(160, 120);
    let frame2 = scene.render_rgba(160, 120);
    assert_eq!(
        frame1.pixels, frame2.pixels,
        "vello_cpu must be 100% bit-deterministic"
    );
    assert_eq!(frame1.pixels.len(), 160 * 120 * 4);
    assert!(frame1.pixels.iter().any(|&b| b != 0));

    let bgra = scene.render_bgra_premul(160, 120);
    assert_eq!(bgra.pixels.len(), frame1.pixels.len());
    let (rgba_px, _) = frame1.pixels.as_chunks::<4>();
    let (bgra_px, _) = bgra.pixels.as_chunks::<4>();
    for (r, b) in rgba_px.iter().zip(bgra_px.iter()) {
        assert_eq!(b[0], r[2]);
        assert_eq!(b[1], r[1]);
        assert_eq!(b[2], r[0]);
        assert_eq!(b[3], r[3]);
    }

    // Color parsing sanity check.
    assert_eq!(
        parse_color("#60CDFFFF"),
        Some(Color::from_rgba8(0x60, 0xCD, 0xFF, 0xFF))
    );
    assert_eq!(
        ColorBrush::default().0,
        Color::from_rgba8(255, 255, 255, 255)
    );
}

#[test]
fn negative_layout_margin_centers_thumb_and_parses_a11y_read_only() {
    let mut scene = Scene::new();
    let track = NodeId(1);
    scene.create_node(track, NodeKind::Box);
    scene.set_attr(track, "layout-w", "200");
    scene.set_attr(track, "layout-h", "24");

    let thumb = NodeId(2);
    scene.create_node(thumb, NodeKind::Box);
    scene.set_attr(thumb, "layout-pos", "absolute");
    scene.set_attr(thumb, "layout-inset", "1,,,50%");
    scene.set_attr(thumb, "layout-w", "22");
    scene.set_attr(thumb, "layout-h", "22");
    scene.set_attr(thumb, "layout-margin", "0,0,0,-11");

    let progress = NodeId(3);
    scene.create_node(progress, NodeKind::Box);
    scene.set_attr(progress, "a11y-role", "progress");
    scene.set_attr(progress, "a11y-read-only", "true");
    scene.set_attr(progress, "a11y-min", "0");
    scene.set_attr(progress, "a11y-max", "4");
    scene.set_attr(progress, "a11y-value", "1");

    scene.set_children(track, &[thumb, progress]);
    scene.set_root(Some(track));
    scene.layout(200.0, 24.0, 1.0);

    let thumb_node = scene.node(thumb).unwrap();
    assert_eq!(thumb_node.layout_props.margin.left, -11.0);
    // 50% of 200px = 100px; minus 11px left margin centers the 22px thumb at 89..111.
    assert!(
        (thumb_node.abs_rect.x0 - 89.0).abs() < 0.01
            && (thumb_node.abs_rect.x1 - 111.0).abs() < 0.01,
        "expected centered thumb rect [89, 111], got {:?}",
        thumb_node.abs_rect
    );

    let progress_node = scene.node(progress).unwrap();
    assert!(progress_node.a11y.read_only);
    assert_eq!(progress_node.a11y.value_min, Some(0.0));
    assert_eq!(progress_node.a11y.value_max, Some(4.0));
    assert_eq!(progress_node.a11y.value_now, Some(1.0));
}

#[test]
fn read_only_text_edit_blocks_mutation_but_allows_focus_selection_and_copy() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    let edit = NodeId(2);
    scene.create_node(root, NodeKind::Box);
    scene.create_node(edit, NodeKind::TextEdit);
    scene.set_attr(edit, "multiline", "true");
    scene.set_attr(edit, "edit-read-only", "true");
    scene.set_attr(edit, "edit-value", "line1\nline2");
    scene.set_children(root, &[edit]);
    scene.set_root(Some(root));
    scene.layout(300.0, 120.0, 1.0);

    // Focus must succeed on a read-only enabled editor.
    assert!(scene.set_focus(Some(edit)));
    assert_eq!(scene.focused(), Some(edit));
    let _ = scene.drain_events();

    // Typing, paste, cut, backspace, delete, Enter, and IME must not mutate text.
    scene.text_input("typed");
    assert!(!scene.paste_text("pasted"));
    scene.key_down(Key::Backspace, Modifiers::default());
    scene.key_down(Key::Delete, Modifiers::default());
    scene.key_down(Key::Enter, Modifiers::default());
    scene.ime_start_composition();
    assert!(!scene.is_ime_composing());
    scene.ime_commit("ime");
    let events = scene.drain_events();
    assert!(
        !events
            .iter()
            .any(|ev| matches!(ev, SceneEvent::TextInput { .. })),
        "read-only editor must not emit TextInput on user mutations: {events:?}"
    );
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "line1\nline2"
    );

    // Ctrl+A selection and clipboard copy must succeed, while cut is blocked.
    scene.key_down(
        Key::Character("a".to_owned()),
        Modifiers {
            ctrl: true,
            ..Modifiers::default()
        },
    );
    assert_eq!(scene.copy_selected_text().as_deref(), Some("line1\nline2"));
    assert_eq!(scene.cut_selected_text(), None);

    // Controlled updates from Roc still update the buffer.
    scene.set_attr(edit, "edit-value", "updated\ntext");
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "updated\ntext"
    );
}

#[test]
fn wave2c_a11y_roles_and_selected_attribute_parse() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);

    let cases = [
        (2u64, "tab-list", host_scene::A11yRole::TabList, ""),
        (3, "tab", host_scene::A11yRole::Tab, "true"),
        (4, "combo-box", host_scene::A11yRole::ComboBox, ""),
        (5, "list-box", host_scene::A11yRole::ListBox, ""),
        (
            6,
            "list-box-option",
            host_scene::A11yRole::ListBoxOption,
            "false",
        ),
        (7, "toolbar", host_scene::A11yRole::Toolbar, ""),
    ];
    for (raw, role_str, expected_role, sel_str) in cases {
        let id = NodeId(raw);
        scene.create_node(id, NodeKind::Box);
        scene.set_attr(id, "a11y-role", role_str);
        if !sel_str.is_empty() {
            scene.set_attr(id, "a11y-selected", sel_str);
        }
        let node = scene.node(id).unwrap();
        assert_eq!(node.a11y.role, Some(expected_role));
        let expected_sel = match sel_str {
            "true" => Some(true),
            "false" => Some(false),
            _ => None,
        };
        assert_eq!(node.a11y.selected, expected_sel);
    }
    scene.set_attr(NodeId(3), "a11y-selected", "");
    assert_eq!(scene.node(NodeId(3)).unwrap().a11y.selected, None);
}

#[test]
fn key_up_reaches_only_the_focused_node() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "100", "100");
    let field = make_box(&mut scene, 2, "40", "20");
    scene.set_attr(field, "focusable", "true");
    scene.set_children(root, &[field]);
    scene.set_root(Some(root));
    scene.layout(100.0, 100.0, 1.0);

    scene.key_up(Key::Named("F5".to_owned()), Modifiers::default());
    assert!(scene.drain_events().is_empty(), "no focus, no key-up");

    assert!(scene.set_focus(Some(field)));
    scene.drain_events();
    scene.key_up(Key::Tab, Modifiers::default());
    assert_eq!(
        scene.drain_events(),
        vec![SceneEvent::KeyUp {
            node: field,
            key: Key::Tab,
            mods: Modifiers::default(),
        }]
    );
    assert_eq!(scene.focused(), Some(field), "releasing Tab moves nothing");
}

#[test]
fn text_typography_attrs_parse_layout_and_invalidate_cache() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "300", "200");
    let text = NodeId(2);
    scene.create_node(text, NodeKind::Text);
    scene.set_attr(text, "font-size", "14");
    scene.set_attr(text, "text-wrap", "nowrap");
    scene.set_text(text, "12345");
    scene.set_children(root, &[text]);
    scene.set_root(Some(root));
    scene.layout(300.0, 200.0, 1.0);

    let default_props = &scene.node(text).unwrap().text_props;
    assert_eq!(default_props.line_height, None);
    assert!(!default_props.italic);
    assert!(!default_props.tabular);
    let default_h = scene.node(text).unwrap().abs_rect.height();
    assert!(default_h < 30.0, "default 14dp height: {default_h}");

    // Setting explicit line-height dirties layout, bumps content_rev, and updates height.
    scene.clear_damage();
    let rev0 = scene.node(text).unwrap().content_rev;
    scene.set_attr(text, "text-line-height", "36");
    assert_eq!(scene.node(text).unwrap().text_props.line_height, Some(36.0));
    assert_eq!(scene.node(text).unwrap().content_rev, rev0 + 1);
    assert!(scene.damage().is_dirty());
    scene.layout(300.0, 200.0, 1.0);
    assert!((scene.node(text).unwrap().abs_rect.height() - 36.0).abs() < 0.5);

    // Repeating the same value is a no-op (no damage or rev bump).
    scene.clear_damage();
    let rev1 = scene.node(text).unwrap().content_rev;
    scene.set_attr(text, "text-line-height", "36");
    assert_eq!(scene.node(text).unwrap().content_rev, rev1);
    assert!(!scene.damage().is_dirty());

    // Zero, negative, empty, and non-finite line-height clear back to None.
    for invalid in ["0", "-10", "", "NaN", "inf", "auto"] {
        scene.set_attr(text, "text-line-height", "28");
        scene.set_attr(text, "text-line-height", invalid);
        assert_eq!(
            scene.node(text).unwrap().text_props.line_height,
            None,
            "value {invalid:?} should clear line_height"
        );
    }
    scene.layout(300.0, 200.0, 1.0);
    assert!((scene.node(text).unwrap().abs_rect.height() - default_h).abs() < 0.5);

    // `text-italic` parsing and invalidation.
    scene.clear_damage();
    let rev_before_italic = scene.node(text).unwrap().content_rev;
    scene.set_attr(text, "text-italic", "true");
    assert!(scene.node(text).unwrap().text_props.italic);
    assert_eq!(scene.node(text).unwrap().content_rev, rev_before_italic + 1);
    assert!(scene.damage().is_dirty());
    scene.clear_damage();
    scene.set_attr(text, "text-italic", "true");
    assert!(!scene.damage().is_dirty());
    scene.set_attr(text, "text-italic", "false");
    assert!(!scene.node(text).unwrap().text_props.italic);
    scene.set_attr(text, "text-italic", "true");
    scene.set_attr(text, "text-italic", "");
    assert!(!scene.node(text).unwrap().text_props.italic);

    // `text-tabular` parsing and invalidation.
    scene.clear_damage();
    let rev_before_tabular = scene.node(text).unwrap().content_rev;
    scene.set_attr(text, "text-tabular", "true");
    assert!(scene.node(text).unwrap().text_props.tabular);
    assert_eq!(
        scene.node(text).unwrap().content_rev,
        rev_before_tabular + 1
    );
    assert!(scene.damage().is_dirty());
    scene.clear_damage();
    scene.set_attr(text, "text-tabular", "true");
    assert!(!scene.damage().is_dirty());
    scene.set_attr(text, "text-tabular", "false");
    assert!(!scene.node(text).unwrap().text_props.tabular);
    scene.set_attr(text, "text-tabular", "true");
    scene.set_attr(text, "text-tabular", "");
    assert!(!scene.node(text).unwrap().text_props.tabular);
}

#[test]
fn observes_size_emits_on_initial_layout_dedups_and_reemits_on_resize() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "100%", "100%");
    let observed = make_box(&mut scene, 2, "100%", "auto");
    scene.set_attr(observed, "layout-grow", "1");
    let unobserved = make_box(&mut scene, 3, "50", "50");
    scene.set_children(root, &[observed, unobserved]);
    scene.set_root(Some(root));

    scene.set_observes_size(observed, true);
    assert!(scene.node(observed).unwrap().observes_size);
    assert!(!scene.node(unobserved).unwrap().observes_size);

    // Initial layout emits Size for observed node only (`240 - 50 = 190`).
    scene.layout(400.0, 240.0, 1.0);
    assert_eq!(
        scene.drain_events(),
        vec![SceneEvent::Size {
            node: observed,
            width: 400,
            height: 190,
        }]
    );

    // Re-running layout with the same size does not re-emit, even when layout is dirtied.
    scene.set_attr(unobserved, "layout-w", "60");
    scene.layout(400.0, 240.0, 1.0);
    assert!(
        scene.drain_events().is_empty(),
        "unchanged observed node must not re-emit Size"
    );

    // Resizing the viewport re-emits with the updated rounded DIP size (`300.6 - 50 = 250.6 -> 251`).
    scene.layout(512.4, 300.6, 1.0);
    assert_eq!(
        scene.drain_events(),
        vec![SceneEvent::Size {
            node: observed,
            width: 512,
            height: 251,
        }]
    );

    // Toggling false -> true resets last_reported_size and emits on next layout even at the same size.
    scene.set_observes_size(observed, false);
    scene.layout(640.0, 360.0, 1.0);
    assert!(
        scene.drain_events().is_empty(),
        "disabled observer must not emit Size"
    );

    scene.set_observes_size(observed, true);
    scene.layout(640.0, 360.0, 1.0);
    assert_eq!(
        scene.drain_events(),
        vec![SceneEvent::Size {
            node: observed,
            width: 640,
            height: 310,
        }]
    );
}

#[test]
fn layout_grid_fixed_columns_and_dual_axis_gaps() {
    let mut scene = Scene::new();
    // 3 columns with 10 DIP col-gap inside 320 DIP -> each column is (320 - 20) / 3 = 100 DIP.
    let grid = make_box(&mut scene, 1, "320", "auto");
    scene.set_attr(grid, "layout-grid-tracks", "repeat(3,minmax(0px,1fr))");
    scene.set_attr(grid, "layout-col-gap", "10");
    scene.set_attr(grid, "layout-row-gap", "20");

    // 5 children -> 2 rows: row 0 has 3 items (tallest 60 DIP stretches siblings),
    // row 1 has 2 items (height 30 DIP).
    let c0 = make_box(&mut scene, 2, "auto", "auto");
    scene.set_attr(c0, "layout-min-h", "40");
    let c1 = make_box(&mut scene, 3, "auto", "auto");
    scene.set_attr(c1, "layout-min-h", "60");
    let c2 = make_box(&mut scene, 4, "auto", "auto");
    scene.set_attr(c2, "layout-min-h", "30");
    let c3 = make_box(&mut scene, 5, "auto", "30");
    let c4 = make_box(&mut scene, 6, "auto", "30");

    scene.set_children(grid, &[c0, c1, c2, c3, c4]);
    scene.set_root(Some(grid));
    scene.layout(320.0, 400.0, 1.0);

    let r0 = scene.node(c0).unwrap().abs_rect;
    let r1 = scene.node(c1).unwrap().abs_rect;
    let r2 = scene.node(c2).unwrap().abs_rect;
    let r3 = scene.node(c3).unwrap().abs_rect;
    let r4 = scene.node(c4).unwrap().abs_rect;

    // Row 0: 3 equal 100 DIP columns separated by 10 DIP col-gap.
    assert!((r0.x0 - 0.0).abs() < 0.1 && (r0.width() - 100.0).abs() < 0.1);
    assert!((r1.x0 - 110.0).abs() < 0.1 && (r1.width() - 100.0).abs() < 0.1);
    assert!((r2.x0 - 220.0).abs() < 0.1 && (r2.width() - 100.0).abs() < 0.1);
    assert_eq!((r0.y0, r1.y0, r2.y0), (0.0, 0.0, 0.0));
    // Default align_items stretches row 0 items to the row track height (60 DIP).
    assert!((r0.height() - 60.0).abs() < 0.1, "r0 stretched: {r0:?}");
    assert!((r1.height() - 60.0).abs() < 0.1, "r1 height: {r1:?}");
    assert!((r2.height() - 60.0).abs() < 0.1, "r2 stretched: {r2:?}");

    // Row 1 starts at 60 + 20 (row-gap) = 80 DIP with identical column widths.
    assert!((r3.y0 - 80.0).abs() < 0.1 && (r3.x0 - 0.0).abs() < 0.1);
    assert!((r4.y0 - 80.0).abs() < 0.1 && (r4.x0 - 110.0).abs() < 0.1);
    assert!((r3.width() - 100.0).abs() < 0.1 && (r4.width() - 100.0).abs() < 0.1);
    assert!((scene.node(grid).unwrap().abs_rect.height() - 110.0).abs() < 0.1);

    // Invalid or empty grid-tracks clears back to empty.
    for invalid in ["repeat(0,1fr)", "minmax(-5px,1fr)", "bogus", ""] {
        scene.set_attr(grid, "layout-grid-tracks", "repeat(3,1fr)");
        scene.set_attr(grid, "layout-grid-tracks", invalid);
        assert!(
            scene
                .node(grid)
                .unwrap()
                .layout_props
                .grid_tracks
                .is_empty(),
            "invalid value {invalid:?} should clear grid_tracks"
        );
    }
}

#[test]
fn layout_grid_auto_fill_reflows_with_available_width() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "100%", "100%");
    let grid = make_box(&mut scene, 2, "100%", "auto");
    scene.set_attr(
        grid,
        "layout-grid-tracks",
        "repeat(auto-fill,minmax(120px,1fr))",
    );
    scene.set_attr(grid, "layout-col-gap", "10");
    scene.set_attr(grid, "layout-row-gap", "12");

    let items: Vec<NodeId> = (3..=6)
        .map(|id| make_box(&mut scene, id, "auto", "30"))
        .collect();
    scene.set_children(grid, &items);
    scene.set_children(root, &[grid]);
    scene.set_root(Some(root));

    // At 400 DIP width: 3 * 120 + 2 * 10 = 380 <= 400 -> 3 columns.
    scene.layout(400.0, 300.0, 1.0);
    let rects_400: Vec<_> = items
        .iter()
        .map(|&id| scene.node(id).unwrap().abs_rect)
        .collect();
    assert_eq!(rects_400[0].y0, 0.0);
    assert_eq!(rects_400[1].y0, 0.0);
    assert_eq!(rects_400[2].y0, 0.0);
    assert!(
        (rects_400[3].y0 - 42.0).abs() < 0.1,
        "4th item wraps to row 1 at 30 + 12 = 42: {:?}",
        rects_400[3]
    );
    let expected_w3 = (400.0 - 20.0) / 3.0;
    for r in &rects_400 {
        assert!(
            (r.width() - expected_w3).abs() <= 1.0,
            "3-col width ~{expected_w3}, got {:?}",
            r
        );
    }
    assert_eq!(rects_400[0].x0, 0.0);
    assert_eq!(rects_400[2].x1, 400.0);

    // At 260 DIP width: 2 * 120 + 1 * 10 = 250 <= 260 < 380 -> reflows to 2 columns.
    scene.layout(260.0, 300.0, 1.0);
    let rects_260: Vec<_> = items
        .iter()
        .map(|&id| scene.node(id).unwrap().abs_rect)
        .collect();
    assert_eq!(rects_260[0].y0, 0.0);
    assert_eq!(rects_260[1].y0, 0.0);
    assert!(
        (rects_260[2].y0 - 42.0).abs() < 0.1,
        "3rd item wraps to row 1 at 260 DIP: {:?}",
        rects_260[2]
    );
    assert!((rects_260[3].y0 - 42.0).abs() < 0.1);
    let expected_w2 = (260.0 - 10.0) / 2.0;
    for r in &rects_260 {
        assert!(
            (r.width() - expected_w2).abs() <= 1.0,
            "2-col width ~{expected_w2}, got {:?}",
            r
        );
    }
    assert_eq!(rects_260[0].x0, 0.0);
    assert_eq!(rects_260[1].x1, 260.0);
}

#[test]
fn layout_wrap_honors_independent_col_gap_and_row_gap() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "300", "200");
    scene.set_attr(root, "layout-dir", "column");
    scene.set_attr(root, "layout-align", "start");

    // 200 DIP wide: two 80 DIP items + 16 DIP col-gap = 176 <= 200; 3rd item wraps.
    let bar = make_box(&mut scene, 2, "200", "auto");
    scene.set_attr(bar, "layout-dir", "row");
    scene.set_attr(bar, "layout-align", "start");
    scene.set_attr(bar, "layout-wrap", "wrap");
    scene.set_attr(bar, "layout-col-gap", "16");
    scene.set_attr(bar, "layout-row-gap", "6");

    let c1 = make_box(&mut scene, 3, "80", "20");
    let c2 = make_box(&mut scene, 4, "80", "20");
    let c3 = make_box(&mut scene, 5, "80", "20");
    scene.set_children(bar, &[c1, c2, c3]);
    scene.set_children(root, &[bar]);
    scene.set_root(Some(root));
    scene.layout(300.0, 200.0, 1.0);

    let r1 = scene.node(c1).unwrap().abs_rect;
    let r2 = scene.node(c2).unwrap().abs_rect;
    let r3 = scene.node(c3).unwrap().abs_rect;
    assert_eq!((r1.x0, r1.y0), (0.0, 0.0));
    assert_eq!((r2.x0, r2.y0), (96.0, 0.0), "16 DIP horizontal col-gap");
    assert_eq!((r3.x0, r3.y0), (0.0, 26.0), "6 DIP vertical row-gap");
    assert_eq!(scene.node(bar).unwrap().abs_rect.height(), 46.0);

    // Explicit `0` overrides a non-zero `layout-gap`, while empty clears back to `layout-gap`.
    scene.set_attr(bar, "layout-gap", "10");
    scene.set_attr(bar, "layout-col-gap", "0");
    scene.set_attr(bar, "layout-row-gap", "");
    scene.layout(300.0, 200.0, 1.0);
    let r2 = scene.node(c2).unwrap().abs_rect;
    let r3 = scene.node(c3).unwrap().abs_rect;
    assert_eq!(r2.x0, 80.0, "explicit col-gap=0 overrides layout-gap");
    assert_eq!(r3.y0, 30.0, "cleared row-gap falls back to layout-gap=10");
}

/// Build a 4x2 premultiplied RGBA8 test image: outer columns (x=0,3) are blue,
/// inner columns (x=1,2) are red.
fn make_4x2_banded_rgba() -> Vec<u8> {
    let mut pixels = Vec::with_capacity(4 * 2 * 4);
    for _y in 0..2 {
        for x in 0..4 {
            if x == 1 || x == 2 {
                pixels.extend_from_slice(&[255, 0, 0, 255]);
            } else {
                pixels.extend_from_slice(&[0, 0, 255, 255]);
            }
        }
    }
    pixels
}

#[test]
fn image_tag_validation_and_natural_aspect_ratio_layout() {
    assert_eq!(NodeKind::from_tag("prim-image"), Some(NodeKind::Image));
    assert_eq!(NodeKind::Image.as_tag(), "prim-image");

    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "300", "200");
    scene.set_attr(root, "layout-dir", "column");
    scene.set_attr(root, "layout-align", "start");

    let img = NodeId(2);
    scene.create_node(img, NodeKind::Image);
    scene.set_children(root, &[img]);
    scene.set_root(Some(root));

    // Empty image measures 0x0 when auto-sized.
    scene.layout(300.0, 200.0, 1.0);
    assert_eq!(scene.image_natural_size(img), None);
    let empty_rect = scene.node(img).unwrap().abs_rect;
    assert_eq!((empty_rect.width(), empty_rect.height()), (0.0, 0.0));

    // Invalid inputs are rejected cleanly without mutating state.
    assert!(!scene.set_image_premul_rgba(img, 0, 4, Vec::new()));
    assert!(!scene.set_image_premul_rgba(img, 4, 0, Vec::new()));
    assert!(!scene.set_image_premul_rgba(img, 4, 2, vec![0; 12]));
    assert!(!scene.set_image_premul_rgba(root, 4, 2, make_4x2_banded_rgba()));
    assert!(!scene.set_image_premul_rgba(NodeId(999), 4, 2, make_4x2_banded_rgba()));
    assert_eq!(scene.image_natural_size(img), None);

    // Valid 40x20 bitmap measures at its natural DIP size (40x20).
    let pixels_40x20 = vec![255u8; 40 * 20 * 4];
    assert!(scene.set_image_premul_rgba(img, 40, 20, pixels_40x20));
    assert_eq!(scene.image_natural_size(img), Some((40, 20)));
    scene.layout(300.0, 200.0, 1.0);
    let nat = scene.node(img).unwrap().abs_rect;
    assert_eq!((nat.width(), nat.height()), (40.0, 20.0));

    // Definite width + auto height preserves 2:1 aspect ratio -> 100x50.
    scene.set_attr(img, "layout-w", "100");
    scene.set_attr(img, "layout-h", "auto");
    scene.layout(300.0, 200.0, 1.0);
    let by_w = scene.node(img).unwrap().abs_rect;
    assert!((by_w.width() - 100.0).abs() < 0.1);
    assert!((by_w.height() - 50.0).abs() < 0.1);

    // Auto width + definite height preserves 2:1 aspect ratio -> 60x30.
    scene.set_attr(img, "layout-w", "auto");
    scene.set_attr(img, "layout-h", "30");
    scene.layout(300.0, 200.0, 1.0);
    let by_h = scene.node(img).unwrap().abs_rect;
    assert!((by_h.width() - 60.0).abs() < 0.1);
    assert!((by_h.height() - 30.0).abs() < 0.1);

    // Non-multiple-of-4 capacity Vec<u8> is handled safely without panicking.
    let mut odd_cap = Vec::with_capacity(33);
    odd_cap.extend_from_slice(&make_4x2_banded_rgba());
    assert!(scene.set_image_premul_rgba(img, 4, 2, odd_cap));
    assert_eq!(scene.image_natural_size(img), Some((4, 2)));
}

#[test]
fn image_fit_modes_radius_opacity_and_clear_render_correctly() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "60", "60");
    scene.set_attr(root, "layout-dir", "stack");

    // 40x40 image box positioned at (10, 10)..(50, 50) inside a 60x60 frame.
    let img = NodeId(2);
    scene.create_node(img, NodeKind::Image);
    scene.set_attr(img, "layout-pos", "absolute");
    scene.set_attr(img, "layout-inset", "10,,,10");
    scene.set_attr(img, "layout-w", "40");
    scene.set_attr(img, "layout-h", "40");
    assert!(scene.set_image_premul_rgba(img, 4, 2, make_4x2_banded_rgba()));
    assert_eq!(
        scene.node(img).unwrap().image_fit,
        host_scene::types::ImageFit::Contain
    );

    scene.set_children(root, &[img]);
    scene.set_root(Some(root));
    scene.layout(60.0, 60.0, 1.0);

    let mut renderer = host_scene::SceneRenderer::new(60, 60);

    // 1. Default `Contain`: 4x2 scaled by 10 -> 40x20 centered at y = 20..40.
    let contain = renderer.render_rgba(&mut scene, 60, 60);
    assert_eq!(
        px(&contain.pixels, 60, 30, 30),
        [255, 0, 0, 255],
        "contain center is red"
    );
    assert_eq!(
        px(&contain.pixels, 60, 14, 30),
        [0, 0, 255, 255],
        "contain left band is blue"
    );
    assert_eq!(
        px(&contain.pixels, 60, 30, 14),
        [0, 0, 0, 0],
        "contain top letterbox is empty"
    );
    assert_eq!(
        px(&contain.pixels, 60, 30, 46),
        [0, 0, 0, 0],
        "contain bottom letterbox is empty"
    );

    // 2. `Cover`: 4x2 scaled by 20 -> 80x40 centered at x = -10..70, clipped to 10..50.
    //    Only the middle red columns (x=1,2 -> 20 DIP each -> 10..50) remain inside the box!
    scene.set_attr(img, "image-fit", "cover");
    let cover = renderer.render_rgba(&mut scene, 60, 60);
    assert_eq!(
        px(&cover.pixels, 60, 30, 30),
        [255, 0, 0, 255],
        "cover center is red"
    );
    assert_eq!(
        px(&cover.pixels, 60, 30, 14),
        [255, 0, 0, 255],
        "cover fills top edge (no letterbox)"
    );
    assert_eq!(
        px(&cover.pixels, 60, 22, 30),
        [255, 0, 0, 255],
        "cover crops side blue bands"
    );
    let cover_near_edge = px(&cover.pixels, 60, 14, 30);
    assert!(
        cover_near_edge[0] > cover_near_edge[2] && cover_near_edge[3] == 255,
        "cover shifts blue band out past left edge: {cover_near_edge:?}"
    );
    assert_eq!(
        px(&cover.pixels, 60, 5, 30),
        [0, 0, 0, 0],
        "cover clips left overflow"
    );
    assert_eq!(
        px(&cover.pixels, 60, 55, 30),
        [0, 0, 0, 0],
        "cover clips right overflow"
    );

    // 3. `Fill`: 4x2 stretched to 40x40 (sx=10, sy=20) -> left quarter blue, center red, no letterbox.
    scene.set_attr(img, "image-fit", "fill");
    let fill = renderer.render_rgba(&mut scene, 60, 60);
    assert_eq!(
        px(&fill.pixels, 60, 30, 14),
        [255, 0, 0, 255],
        "fill top center is red"
    );
    assert_eq!(
        px(&fill.pixels, 60, 14, 14),
        [0, 0, 255, 255],
        "fill top-left band is blue"
    );
    assert_eq!(
        px(&fill.pixels, 60, 14, 46),
        [0, 0, 255, 255],
        "fill bottom-left band is blue"
    );

    // 4. `radius` clip and `opacity` modulation.
    scene.set_attr(img, "radius", "16");
    scene.set_attr(img, "opacity", "0.5");
    let styled = renderer.render_rgba(&mut scene, 60, 60);
    assert_eq!(
        px(&styled.pixels, 60, 10, 10),
        [0, 0, 0, 0],
        "rounded corner clips top-left pixel"
    );
    let center_half = px(&styled.pixels, 60, 30, 30);
    assert_near(center_half[0], 128, "half-opacity premul red");
    assert_eq!(center_half[1], 0);
    assert_eq!(center_half[2], 0);
    assert_near(center_half[3], 128, "half-opacity alpha");

    // 5. `clear_image` removes pixels, resets natural size, and marks damage.
    scene.clear_damage();
    scene.clear_image(img);
    assert_eq!(scene.image_natural_size(img), None);
    assert!(scene.damage().is_dirty(), "clear_image must mark damage");
    let cleared = renderer.render_rgba(&mut scene, 60, 60);
    assert_eq!(px(&cleared.pixels, 60, 30, 30), [0, 0, 0, 0]);
    assert!(cleared.pixels.iter().all(|&b| b == 0));
}

#[test]
fn a11y_roles_props_spans_and_extended_actions_parse() {
    use host_scene::A11yRole;

    let mut scene = Scene::new();
    let header = NodeId(10);
    let tree_grid = NodeId(11);
    let row_header = NodeId(12);
    for id in [header, tree_grid, row_header] {
        scene.create_node(id, NodeKind::Box);
    }

    scene.set_attr(header, "a11y-role", "header");
    scene.set_attr(tree_grid, "a11y-role", "tree-grid");
    scene.set_attr(tree_grid, "a11y-multiselectable", "true");
    scene.set_attr(tree_grid, "a11y-stable-key", "grid:stock");
    scene.set_attr(row_header, "a11y-role", "row-header");
    scene.set_attr(row_header, "a11y-row-span", "2");
    scene.set_attr(row_header, "a11y-col-span", "3");
    scene.set_attr(
        row_header,
        "a11y-actions",
        "expand,collapse,select,add-to-selection,remove-from-selection",
    );

    assert_eq!(
        scene.node(header).unwrap().a11y.role,
        Some(A11yRole::Header)
    );
    let tg = &scene.node(tree_grid).unwrap().a11y;
    assert_eq!(tg.role, Some(A11yRole::TreeGrid));
    assert!(tg.multiselectable);
    assert_eq!(tg.stable_key.as_deref(), Some("grid:stock"));

    let rh = &scene.node(row_header).unwrap().a11y;
    assert_eq!(rh.role, Some(A11yRole::RowHeader));
    assert_eq!(rh.row_span, Some(2));
    assert_eq!(rh.col_span, Some(3));
    assert!(!rh.actions.is_empty());
    assert!(rh.actions.expand);
    assert!(rh.actions.collapse);
    assert!(rh.actions.select);
    assert!(rh.actions.add_to_selection);
    assert!(rh.actions.remove_from_selection);

    // Zero spans are rejected.
    scene.set_attr(row_header, "a11y-row-span", "0");
    scene.set_attr(row_header, "a11y-col-span", "0");
    let rh = &scene.node(row_header).unwrap().a11y;
    assert_eq!(rh.row_span, None);
    assert_eq!(rh.col_span, None);
}

#[test]
fn a11y_announce_parsing_dedup_and_unmount_retention() {
    use host_scene::{A11yAnnouncement, AnnouncementKind, AnnouncementPoliteness};

    let mut scene = Scene::new();
    let toast = NodeId(20);
    let field = NodeId(21);
    scene.create_node(toast, NodeKind::Box);
    scene.create_node(field, NodeKind::Box);

    // Malformed / empty announcements are ignored.
    scene.set_attr(toast, "a11y-announce", "");
    scene.set_attr(toast, "a11y-announce", "bad|polite|other|id|msg");
    scene.set_attr(toast, "a11y-announce", "1|loud|other|id|msg");
    scene.set_attr(toast, "a11y-announce", "1|polite|bogus|id|msg");
    scene.set_attr(toast, "a11y-announce", "1|polite|other|id|");
    assert!(scene.drain_announcements().is_empty());

    // Valid announcement preserves embedded pipes in display text.
    scene.set_attr(
        toast,
        "a11y-announce",
        "1|polite|action-completed|roc.toast.save|Saved | 3 items",
    );
    // Duplicate (node, seq) is ignored.
    scene.set_attr(
        toast,
        "a11y-announce",
        "1|polite|action-completed|roc.toast.save|Saved | 3 items",
    );
    // Same seq on a DIFFERENT node is NOT deduplicated.
    scene.set_attr(
        field,
        "a11y-announce",
        "1|assertive|action-aborted|roc.validation.date|Enter a valid date.",
    );
    // Incremented seq with identical text re-announces cleanly.
    scene.set_attr(
        field,
        "a11y-announce",
        "2|assertive|action-aborted|roc.validation.date|Enter a valid date.",
    );
    // Remaining AnnouncementKind variants parse cleanly.
    scene.set_attr(toast, "a11y-announce", "2|polite|item-added|roc.list|Added");
    scene.set_attr(
        toast,
        "a11y-announce",
        "3|polite|item-removed|roc.list|Removed",
    );
    scene.set_attr(toast, "a11y-announce", "4|polite|other|roc.misc|Done");

    // Removing `toast` before draining preserves its already-queued announcements.
    scene.remove_node(toast);

    let drained = scene.drain_announcements();
    assert_eq!(drained.len(), 6);
    assert_eq!(
        drained[0],
        A11yAnnouncement {
            node: toast,
            seq: 1,
            politeness: AnnouncementPoliteness::Polite,
            kind: AnnouncementKind::ActionCompleted,
            activity_id: "roc.toast.save".to_owned(),
            text: "Saved | 3 items".to_owned(),
        }
    );
    assert_eq!(drained[1].node, field);
    assert_eq!(drained[1].seq, 1);
    assert_eq!(drained[1].politeness, AnnouncementPoliteness::Assertive);
    assert_eq!(drained[1].kind, AnnouncementKind::ActionAborted);
    assert_eq!(drained[2].node, field);
    assert_eq!(drained[2].seq, 2);
    assert_eq!(drained[2].text, "Enter a valid date.");
    assert_eq!(drained[3].kind, AnnouncementKind::ItemAdded);
    assert_eq!(drained[4].kind, AnnouncementKind::ItemRemoved);
    assert_eq!(drained[5].kind, AnnouncementKind::Other);
    assert!(scene.drain_announcements().is_empty());

    // Recreating `toast` with the same NodeId resets dedup state so seq 1 fires again.
    scene.create_node(toast, NodeKind::Box);
    scene.set_attr(
        toast,
        "a11y-announce",
        "1|polite|action-completed|roc.toast.save|Saved again",
    );
    assert_eq!(scene.drain_announcements().len(), 1);
}

#[test]
fn text_edit_selection_endpoints_handle_plain_and_password_modes() {
    let mut scene = Scene::new();
    let plain = NodeId(30);
    let pwd = NodeId(31);
    scene.create_node(plain, NodeKind::TextEdit);
    scene.set_attr(plain, "value", "hello world");
    scene.create_node(pwd, NodeKind::TextEdit);
    scene.set_attr(pwd, "input-mode", "password");
    scene.set_attr(pwd, "value", "abc");

    let mut plain_edit = scene.node_mut(plain).unwrap().text_edit.take().unwrap();
    {
        let (font_cx, layout_cx) = scene.text_contexts_mut();
        plain_edit.select_byte_range(6, 11, font_cx, layout_cx);
    }
    assert_eq!(plain_edit.selection_endpoints(), (6, 11));

    let mut pwd_edit = scene.node_mut(pwd).unwrap().text_edit.take().unwrap();
    let bullet_len = host_scene::DEFAULT_PASSWORD_MASK.len_utf8();
    {
        let (font_cx, layout_cx) = scene.text_contexts_mut();
        pwd_edit.select_byte_range(bullet_len, 3 * bullet_len, font_cx, layout_cx);
    }
    assert_eq!(pwd_edit.selection_endpoints(), (bullet_len, 3 * bullet_len));
}

#[test]
fn text_edit_max_length_enforces_unicode_scalars_paste_replace_and_ime_non_truncation() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "320", "160");
    let edit = NodeId(2);
    scene.create_node(edit, NodeKind::TextEdit);
    scene.set_attr(edit, "layout-w", "300");
    scene.set_attr(edit, "layout-h", "36");
    scene.set_attr(edit, "max-length", "5");

    let pwd = NodeId(3);
    scene.create_node(pwd, NodeKind::TextEdit);
    scene.set_attr(pwd, "layout-w", "300");
    scene.set_attr(pwd, "layout-h", "36");
    scene.set_attr(pwd, "input-mode", "password");
    scene.set_attr(pwd, "max-length", "4");

    scene.set_children(root, &[edit, pwd]);
    scene.set_root(Some(root));
    scene.layout(320.0, 160.0, 1.0);
    assert!(scene.set_focus(Some(edit)));
    let _ = scene.drain_events();

    // Multi-byte Unicode paste (2-byte accented, 3-byte CJK, 4-byte emoji) truncates cleanly
    // at 5 Unicode scalar values without splitting UTF-8 boundaries.
    assert!(scene.paste_text("aé日😀🎉XYZ"));
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "aé日😀🎉"
    );
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text()
            .chars()
            .count(),
        5
    );

    // Further typing at cap is rejected cleanly without emitting TextInput.
    let _ = scene.drain_events();
    scene.text_input("Q");
    assert!(
        !scene
            .drain_events()
            .iter()
            .any(|e| matches!(e, SceneEvent::TextInput { .. }))
    );

    // Selecting 2 scalars ("é日") and replacing with 4 scalars ("WXYZ") keeps total at 5 ("aWX😀🎉").
    scene.set_attr(edit, "selection-range", "1,3");
    assert!(scene.paste_text("WXYZ"));
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "aWX😀🎉"
    );

    // Accessibility replace_selected_text enforces max_length too.
    scene.set_attr(edit, "selection-range", "0,5");
    {
        let mut st = scene.node_mut(edit).unwrap().text_edit.take().unwrap();
        let (font_cx, layout_cx) = scene.text_contexts_mut();
        assert!(st.replace_selected_text("123456789", font_cx, layout_cx));
        assert_eq!(st.committed_text(), "12345");
        scene.node_mut(edit).unwrap().text_edit = Some(st);
    }

    // Active IME preedit is NEVER truncated even when preedit exceeds max-length!
    scene.set_attr(edit, "value", "ab");
    scene.set_attr(edit, "selection-range", "2,2");
    scene.ime_start_composition();
    scene.ime_preedit("にほんごにゅうりょく", Some((30, 30)));
    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert!(st.is_composing());
        assert!(
            st.displayed_text().contains("にほんごにゅうりょく"),
            "IME preedit must not be truncated by max-length, got {:?}",
            st.displayed_text()
        );
    }
    // IME commit enforces max-length (2 existing + 5-scalar commit -> capped to 3 more = 5 total).
    scene.ime_commit("日本語変換");
    scene.ime_end_composition();
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "ab日本語"
    );

    // Password mode also enforces Unicode scalar max-length.
    assert!(scene.set_focus(Some(pwd)));
    assert!(scene.paste_text("p😀ssword"));
    assert_eq!(
        scene
            .node(pwd)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "p😀ss"
    );
}

#[test]
fn text_edit_selection_range_clamps_defers_during_ime_and_emits_selection_change() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "320", "120");
    let edit = NodeId(2);
    scene.create_node(edit, NodeKind::TextEdit);
    scene.set_attr(edit, "layout-w", "300");
    scene.set_attr(edit, "layout-h", "36");
    // Simulate BTreeMap alphabetical attribute order: `selection-range` arrives BEFORE `value`.
    scene.set_attr(edit, "selection-range", "1,4");
    scene.set_attr(edit, "value", "aé日😀z");
    scene.set_children(root, &[edit]);
    scene.set_root(Some(root));
    scene.layout(320.0, 120.0, 1.0);
    let _ = scene.drain_events();

    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert_eq!(st.selection_char_range(), (1, 4));
        assert_eq!(st.selected_text(), "é日😀");
    }

    // Out-of-bounds and reversed controlled selection ranges clamp safely.
    scene.set_attr(edit, "selection-range", "99,2");
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .selection_char_range(),
        (5, 2)
    );
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .selected_text(),
        "日😀z"
    );

    // User select_all emits SceneEvent::SelectionChange.
    assert!(scene.set_focus(Some(edit)));
    let _ = scene.drain_events();
    assert!(scene.select_all_text(edit));
    let events = scene.drain_events();
    assert!(
        events.contains(&SceneEvent::SelectionChange {
            node: edit,
            anchor: 0,
            focus: 5,
        }),
        "expected SelectionChange(0, 5), got {events:?}"
    );

    // Controlled selection-range pushed during active IME composition MUST defer
    // without clobbering preedit, and SelectionChange MUST NOT emit while composing.
    scene.ime_start_composition();
    scene.ime_preedit("かな", Some((6, 6)));
    let _ = scene.drain_events();
    scene.set_attr(edit, "selection-range", "2,4");
    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert!(st.is_composing());
        assert!(st.has_pending_controlled_selection());
        assert!(st.displayed_text().contains("かな"));
    }
    assert!(
        !scene
            .drain_events()
            .iter()
            .any(|e| matches!(e, SceneEvent::SelectionChange { .. })),
        "SelectionChange must be deferred while IME composition is active"
    );

    // Ending IME composition settles deferred controlled selection cleanly.
    scene.ime_end_composition();
    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert!(!st.is_composing());
        assert!(!st.has_pending_controlled_selection());
        assert_eq!(st.selection_char_range(), (2, 4));
    }

    // User text_input after IME ends emits both TextInput and SelectionChange.
    let _ = scene.drain_events();
    scene.text_input("!");
    let after_input = scene.drain_events();
    assert!(
        after_input
            .iter()
            .any(|e| matches!(e, SceneEvent::TextInput { node, .. } if *node == edit))
    );
    assert!(
        after_input
            .iter()
            .any(|e| matches!(e, SceneEvent::SelectionChange { node, .. } if *node == edit)),
        "expected SelectionChange after text_input, got {after_input:?}"
    );
}

#[test]
fn wheel_policy_capture_when_focused_gates_on_focus_and_pointer_subtree() {
    let mut scene = Scene::new();
    let scroll = NodeId(1);
    let content = NodeId(2);
    let number_box_wrap = NodeId(3);
    let number_edit = NodeId(4);
    let spin_btn = NodeId(5);
    let other_row = NodeId(6);

    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "scroll-axis", "y");
    scene.set_attr(scroll, "layout-w", "300");
    scene.set_attr(scroll, "layout-h", "120");

    scene.create_node(content, NodeKind::Box);
    scene.set_attr(content, "layout-dir", "column");
    scene.set_attr(content, "layout-w", "300");
    scene.set_attr(content, "layout-h", "400");

    // Wrapper box carries `wheel-policy="capture-when-focused"` around the edit + spin button.
    scene.create_node(number_box_wrap, NodeKind::Box);
    scene.set_attr(number_box_wrap, "layout-dir", "row");
    scene.set_attr(number_box_wrap, "layout-w", "200");
    scene.set_attr(number_box_wrap, "layout-h", "36");
    scene.set_attr(number_box_wrap, "wheel-policy", "capture-when-focused");

    scene.create_node(number_edit, NodeKind::TextEdit);
    scene.set_attr(number_edit, "layout-w", "160");
    scene.set_attr(number_edit, "layout-h", "36");
    scene.set_attr(number_edit, "value", "42");

    scene.create_node(spin_btn, NodeKind::Box);
    scene.set_attr(spin_btn, "layout-w", "40");
    scene.set_attr(spin_btn, "layout-h", "36");

    scene.create_node(other_row, NodeKind::Box);
    scene.set_attr(other_row, "layout-w", "300");
    scene.set_attr(other_row, "layout-h", "364");

    scene.set_children(number_box_wrap, &[number_edit, spin_btn]);
    scene.set_children(content, &[number_box_wrap, other_row]);
    scene.set_children(scroll, &[content]);
    scene.set_root(Some(scroll));
    scene.layout(300.0, 120.0, 1.0);
    let _ = scene.drain_events();

    // 1. Unfocused NumberBox: wheel over it MUST scroll parent `prim-scroll` and NOT emit Wheel.
    scene.wheel(50.0, 18.0, 0.0, 48.0, Modifiers::default());
    let events = scene.drain_events();
    assert!(
        !events.iter().any(|e| matches!(e, SceneEvent::Wheel { .. })),
        "unfocused wheel must not emit SceneEvent::Wheel"
    );
    assert!(
        scene.node(scroll).unwrap().scroll_y > 0.0,
        "unfocused wheel should scroll ancestor prim-scroll"
    );
    scene.set_scroll_offset(scroll, 0.0, 0.0);
    let _ = scene.drain_events();

    // 2. Focused NumberBox + pointer over edit (inside wrapper subtree): captures wheel,
    // emits SceneEvent::Wheel on capture owner, and does NOT scroll parent `prim-scroll`.
    assert!(scene.set_focus(Some(number_edit)));
    let _ = scene.drain_events();
    let mods = Modifiers {
        shift: true,
        ..Modifiers::default()
    };
    scene.wheel(50.0, 18.0, 0.0, -48.0, mods);
    let events = scene.drain_events();
    assert_eq!(
        events,
        vec![SceneEvent::Wheel {
            node: number_box_wrap,
            dx: 0.0,
            dy: -48.0,
            mods,
        }]
    );
    assert_eq!(
        scene.node(scroll).unwrap().scroll_y,
        0.0,
        "captured wheel must NOT scroll ancestor prim-scroll"
    );

    // 3. Focused NumberBox + pointer over sibling spin button (still inside wrapper subtree):
    // also captures wheel without scrolling parent.
    scene.wheel(180.0, 18.0, 0.0, 48.0, Modifiers::default());
    let events = scene.drain_events();
    assert!(events.contains(&SceneEvent::Wheel {
        node: number_box_wrap,
        dx: 0.0,
        dy: 48.0,
        mods: Modifiers::default(),
    }));
    assert_eq!(scene.node(scroll).unwrap().scroll_y, 0.0);

    // 4. Focused NumberBox + pointer OUTSIDE its subtree (over `other_row`):
    // falls through to scroll parent `prim-scroll` without emitting Wheel!
    scene.wheel(50.0, 80.0, 0.0, 48.0, Modifiers::default());
    let events = scene.drain_events();
    assert!(
        !events.iter().any(|e| matches!(e, SceneEvent::Wheel { .. })),
        "wheel outside focused capture subtree must fall through to scroll"
    );
    assert!(scene.node(scroll).unwrap().scroll_y > 0.0);
}
