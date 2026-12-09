//! Linear and radial gradient fills on nodes (`fill`) and layer marks
//! (`layer-fill`).

mod common;

use common::{rgba_at, set_all};
use host_scene::{GradientKind, NodeId, NodeKind, PointerButton, Scene, parse_gradient};
use peniko::Color;

#[test]
fn gradients_parse_with_clamped_non_decreasing_stops() {
    let g = parse_gradient("linear(90,#FF0000FF@0,#0000FFFF@1)").expect("linear");
    assert_eq!(g.kind, GradientKind::Linear { angle_deg: 90.0 });
    assert_eq!(
        g.stops,
        [
            (0.0, Color::from_rgba8(255, 0, 0, 255)),
            (1.0, Color::from_rgba8(0, 0, 255, 255))
        ]
    );
    let g = parse_gradient(
        " radial(0.5, 0.25, 0.75, #FFFFFF@-1, #000000FF@0.6, #00FF00FF@0.4, #FF00FF80@2) ",
    )
    .expect("radial");
    assert_eq!(
        g.kind,
        GradientKind::Radial {
            cx: 0.5,
            cy: 0.25,
            r: 0.75
        }
    );
    let offsets: Vec<f32> = g.stops.iter().map(|s| s.0).collect();
    assert_eq!(offsets, [0.0, 0.6, 0.6, 1.0]);
    for bad in [
        "linear(90)",
        "linear(x,#FF0000FF@0)",
        "linear(0,#FF0000FF)",
        "linear(0,red@0)",
        "radial(0,0,-1,#FF0000FF@0)",
        "conic(0,#FF0000FF@0)",
        "linear(0,#FF0000FF@0",
        "#FF0000FF",
    ] {
        assert_eq!(parse_gradient(bad), None, "{bad}");
    }
}

fn boxed(w: u32, h: u32, fill: &str) -> Scene {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    set_all(
        &mut scene,
        root,
        &[
            ("layout-w", &w.to_string()),
            ("layout-h", &h.to_string()),
            ("fill", fill),
        ],
    );
    scene.set_root(Some(root));
    scene.layout(w as f32, h as f32, 1.0);
    scene
}

fn red_blue(px: [u8; 4]) -> (u8, u8) {
    (px[0], px[2])
}

#[test]
fn linear_gradients_run_at_their_angle_across_the_border_box() {
    let mut scene = boxed(100, 10, "linear(0,#FF0000FF@0,#0000FFFF@1)");
    let px = scene.render_rgba(100, 10).pixels;
    let (r0, b0) = red_blue(rgba_at(&px, 100, 0, 5));
    let (r1, b1) = red_blue(rgba_at(&px, 100, 99, 5));
    assert!(r0 > 245 && b0 < 10, "left is red");
    assert!(r1 < 10 && b1 > 245, "right is blue");
    let (rm, bm) = red_blue(rgba_at(&px, 100, 50, 5));
    assert!(rm.abs_diff(bm) < 12, "the middle blends");

    // 90 degrees runs top to bottom.
    let mut scene = boxed(10, 100, "linear(90,#FF0000FF@0,#0000FFFF@1)");
    let px = scene.render_rgba(10, 100).pixels;
    assert!(red_blue(rgba_at(&px, 10, 5, 0)).0 > 245);
    assert!(red_blue(rgba_at(&px, 10, 5, 99)).1 > 245);

    // 45 degrees on a square: the corners reach the end stops.
    let mut scene = boxed(100, 100, "linear(45,#FF0000FF@0,#0000FFFF@1)");
    let px = scene.render_rgba(100, 100).pixels;
    assert!(red_blue(rgba_at(&px, 100, 0, 0)).0 > 245);
    assert!(red_blue(rgba_at(&px, 100, 99, 99)).1 > 245);
    let (r, b) = red_blue(rgba_at(&px, 100, 99, 0));
    assert!(r.abs_diff(b) < 12, "the other diagonal is the midpoint");
}

#[test]
fn radial_gradients_centre_on_fractions_of_the_box() {
    let mut scene = boxed(100, 50, "radial(0.25,0.5,0.5,#FF0000FF@0,#0000FFFF@1)");
    let px = scene.render_rgba(100, 50).pixels;
    // Centre (25, 25), radius half the larger side: 50 DIPs.
    assert!(red_blue(rgba_at(&px, 100, 25, 25)).0 > 245);
    assert!(
        red_blue(rgba_at(&px, 100, 99, 25)).1 > 245,
        "past the radius pads"
    );
    let (r, b) = red_blue(rgba_at(&px, 100, 50, 25));
    assert!(r.abs_diff(b) < 12, "half way out blends evenly: {r} {b}");
    let (r, b) = red_blue(rgba_at(&px, 100, 37, 25));
    assert!(r > 150 && b > 40, "a quarter of the way out: {r} {b}");
}

#[test]
fn gradient_fills_never_animate_and_colours_still_do() {
    let mut scene = boxed(20, 20, "#FF0000FF");
    let root = NodeId(1);
    scene.set_attr(root, "transition", "fill:200:linear");
    scene.set_attr(root, "fill", "linear(0,#00FF00FF@0,#0000FFFF@1)");
    assert!(!scene.has_active_transitions());
    let node = scene.node(root).expect("root");
    assert_eq!(node.effective_fill(), None);
    assert!(node.paint_props.fill_gradient.is_some());
    // Leaving a gradient jumps to the colour.
    scene.set_attr(root, "fill", "#00FF00FF");
    assert!(!scene.has_active_transitions());
    let node = scene.node(root).expect("root");
    assert!(node.paint_props.fill_gradient.is_none());
    assert_eq!(
        node.effective_fill(),
        Some(Color::from_rgba8(0, 255, 0, 255))
    );
    // Colour to colour still transitions.
    scene.set_attr(root, "fill", "#0000FFFF");
    assert!(scene.has_active_transitions());
}

#[test]
fn layer_gradients_span_each_mark_and_still_count_as_fill() {
    let canvas = NodeId(1);
    let bars = NodeId(2);
    let mut scene = Scene::new();
    scene.create_node(canvas, NodeKind::Canvas);
    set_all(
        &mut scene,
        canvas,
        &[
            ("layout-w", "100"),
            ("layout-h", "20"),
            ("canvas-world", "0,0,100,20"),
        ],
    );
    scene.create_node(bars, NodeKind::Layer);
    set_all(
        &mut scene,
        bars,
        &[
            ("layer-key", "bars"),
            ("layer-kind", "rects"),
            ("layer-x", "0,60"),
            ("layer-y", "0"),
            ("layer-w", "40"),
            ("layer-h", "20"),
            ("layer-fill", "linear(0,#FF0000FF@0,#0000FFFF@1)"),
            ("layer-pick", "visible-painted"),
            ("layer-ids", "4,5"),
        ],
    );
    scene.set_children(canvas, &[bars]);
    scene.set_root(Some(canvas));
    scene.layout(100.0, 20.0, 1.0);
    let px = scene.render_rgba(100, 20).pixels;
    for x0 in [0, 60] {
        assert!(
            red_blue(rgba_at(&px, 100, x0, 10)).0 > 240,
            "bar at {x0} starts red"
        );
        assert!(
            red_blue(rgba_at(&px, 100, x0 + 39, 10)).1 > 240,
            "and ends blue"
        );
    }
    assert_eq!(rgba_at(&px, 100, 50, 10)[3], 0, "the gap stays empty");
    scene.drain_events();
    scene.pointer_move(70.0, 10.0, PointerButton::None);
    assert!(
        scene
            .drain_events()
            .iter()
            .any(|e| matches!(e, host_scene::SceneEvent::Mark { mark_id: 5, .. })),
        "a gradient-filled mark is painted for picking"
    );
    // A plain colour replaces the gradient.
    scene.set_attr(bars, "layer-fill", "#00FF00FF");
    let px = scene.render_rgba(100, 20).pixels;
    assert_eq!(rgba_at(&px, 100, 0, 10), [0, 255, 0, 255]);
}
