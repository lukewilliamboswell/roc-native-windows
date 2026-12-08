//! Tests for the retained vector-graphics enablers in `host-scene`: content
//! revisions, damage precision, transforms, stroke styles and exact picking.

use host_scene::{
    FillRule, NodeId, NodeKind, PickMode, PointerButton, Scene, SceneEvent, StrokeCap, StrokeJoin,
    StrokeScaling, Transform2D, parse_fill_rule, parse_pick, parse_stroke_cap, parse_stroke_dash,
    parse_stroke_join, parse_stroke_scaling, parse_transform,
};
use kurbo::Rect;

fn make_box(scene: &mut Scene, id: u64, w: &str, h: &str) -> NodeId {
    let nid = NodeId(id);
    scene.create_node(nid, NodeKind::Box);
    scene.set_attr(nid, "layout-w", w);
    scene.set_attr(nid, "layout-h", h);
    nid
}

fn row_scene() -> (Scene, NodeId, NodeId, NodeId) {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "400", "200");
    scene.set_attr(root, "layout-dir", "row");
    let a = make_box(&mut scene, 2, "50", "50");
    let b = make_box(&mut scene, 3, "50", "50");
    scene.set_children(root, &[a, b]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);
    scene.clear_damage();
    (scene, root, a, b)
}

#[test]
fn unchanged_children_and_root_do_not_damage_the_frame() {
    let (mut scene, root, a, b) = row_scene();
    scene.set_children(root, &[a, b]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);
    assert!(!scene.damage().is_dirty(), "a no-op sync must not repaint");

    scene.set_children(root, &[b, a]);
    assert!(scene.damage().is_full(), "a reorder relays out the subtree");
}

#[test]
fn paint_changes_damage_only_the_node() {
    let (mut scene, _root, a, b) = row_scene();
    let before = scene.node(a).unwrap().content_rev;
    scene.set_attr(a, "fill", "#FF0000FF");
    assert!(!scene.damage().is_full());
    let viewport = Rect::new(0.0, 0.0, 400.0, 200.0);
    let bounds = scene.damage().bounds(viewport).expect("fill damages");
    assert!(bounds.x1 <= 60.0, "{bounds:?}");
    assert_eq!(scene.node(a).unwrap().content_rev, before + 1);
    assert_eq!(scene.node(b).unwrap().content_rev, 0);
}

#[test]
fn layout_moves_damage_old_and_new_positions_and_bump_transform_rev() {
    let (mut scene, _root, a, b) = row_scene();
    let b_rev = scene.node(b).unwrap().transform_rev;
    // Growing `a` pushes `b` right; the relayout damages b's old and new rects.
    scene.set_attr(a, "layout-w", "120");
    scene.layout(400.0, 200.0, 1.0);
    let b_node = scene.node(b).unwrap();
    assert_eq!(b_node.abs_rect.x0, 120.0);
    assert!(b_node.transform_rev > b_rev);
    assert_eq!(b_node.content_rev, 0, "moving is not a content change");
}

#[test]
fn shape_path_is_parsed_once_on_attribute_change() {
    let mut scene = Scene::new();
    let shape = NodeId(1);
    scene.create_node(shape, NodeKind::Shape);
    scene.set_attr(shape, "shape-path", "M0 0 L10 0 L10 10 Z");
    let path = scene
        .node(shape)
        .unwrap()
        .shape_path
        .clone()
        .expect("parsed");
    assert_eq!(path.elements().len(), 4);
    scene.set_attr(shape, "shape-path", "not a path");
    assert!(scene.node(shape).unwrap().shape_path.is_none());
    scene.set_attr(shape, "shape-path", "");
    assert!(scene.node(shape).unwrap().shape_path.is_none());
}

#[test]
fn transform_attribute_parses_every_function_and_rejects_garbage() {
    let t =
        parse_transform("translate(4,-2) rotate(90) scale(2,3) origin(0%,100%)").expect("valid");
    assert_eq!((t.tx, t.ty, t.sx, t.sy), (4.0, -2.0, 2.0, 3.0));
    assert!((t.rotate_rad - std::f32::consts::FRAC_PI_2).abs() < 1e-6);
    assert_eq!((t.origin_x_frac, t.origin_y_frac), (0.0, 1.0));
    assert_eq!(
        parse_transform("scale(2)").map(|t| (t.sx, t.sy)),
        Some((2.0, 2.0))
    );
    assert_eq!(parse_transform(""), Some(Transform2D::IDENTITY));
    for bad in [
        "skew(3)",
        "translate(1)",
        "rotate(nan)",
        "scale(1,2",
        "rotate(x)",
    ] {
        assert_eq!(parse_transform(bad), None, "{bad}");
    }
}

fn transformed_scene(transform: &str) -> (Scene, NodeId, NodeId) {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "200", "200");
    scene.set_attr(root, "layout-dir", "stack");
    let card = make_box(&mut scene, 2, "100", "20");
    scene.set_attr(card, "layout-pos", "absolute");
    scene.set_attr(card, "layout-inset", "90,,,50");
    scene.set_attr(card, "fill", "#FF0000FF");
    scene.set_attr(card, "transform", transform);
    scene.set_children(root, &[card]);
    scene.set_root(Some(root));
    scene.layout(200.0, 200.0, 1.0);
    scene.clear_damage();
    (scene, root, card)
}

#[test]
fn rotated_nodes_hit_test_through_the_inverse_transform() {
    // A 100x20 bar centred at (100,100), rotated to stand vertically.
    let (scene, root, card) = transformed_scene("rotate(90)");
    assert_eq!(scene.hit_test(100.0, 60.0), Some(card));
    assert_eq!(scene.hit_test(60.0, 100.0), Some(root));
    let (scene, root, card) = transformed_scene("translate(40,0)");
    assert_eq!(scene.hit_test(185.0, 100.0), Some(card));
    assert_eq!(scene.hit_test(55.0, 100.0), Some(root));
    // A zero scale collapses the node: nothing can hit it.
    let (scene, root, _card) = transformed_scene("scale(0,1)");
    assert_eq!(scene.hit_test(100.0, 100.0), Some(root));
}

#[test]
fn pointer_fractions_are_measured_in_the_untransformed_box() {
    let (mut scene, _root, card) = transformed_scene("rotate(90)");
    scene.set_attr(card, "capture-pointer", "on-press");
    // The bar's local left edge is at the top after a 90 degree rotation.
    scene.pointer_down(100.0, 55.0, PointerButton::Primary);
    let events = scene.drain_events();
    let down = events
        .iter()
        .find_map(|e| match e {
            SceneEvent::PointerDown {
                node,
                x_frac,
                y_frac,
                ..
            } if *node == card => Some((*x_frac, *y_frac)),
            _ => None,
        })
        .expect("pointer down on the bar");
    assert!(down.0 < 0.1, "{down:?}");
    assert!((down.1 - 0.5).abs() < 0.1, "{down:?}");
}

#[test]
fn transform_changes_damage_old_and_new_subtree_bounds() {
    let (mut scene, _root, card) = transformed_scene("");
    let rev = scene.node(card).unwrap().transform_rev;
    let content = scene.node(card).unwrap().content_rev;
    scene.set_attr(card, "transform", "translate(0,60)");
    assert!(!scene.damage().is_full());
    let viewport = Rect::new(0.0, 0.0, 200.0, 200.0);
    let bounds = scene.damage().bounds(viewport).expect("damaged");
    assert!(bounds.y0 <= 90.0 && bounds.y1 >= 170.0, "{bounds:?}");
    assert!(bounds.x0 >= 40.0, "{bounds:?}");
    let node = scene.node(card).unwrap();
    assert!(node.transform_rev > rev);
    assert_eq!(node.content_rev, content, "a move is not a content change");
}

#[test]
fn transform_transitions_interpolate_each_component() {
    let (mut scene, _root, card) = transformed_scene("");
    scene.set_attr(card, "transition", "transform:100:linear");
    scene.set_now_ms(1000);
    scene.set_attr(card, "transform", "translate(40,0) rotate(180)");
    assert!(scene.has_active_transitions());
    scene.step_transitions(1050);
    let mid = scene.node(card).unwrap().effective_transform();
    assert!((mid.tx - 20.0).abs() < 1e-3, "{mid:?}");
    assert!((mid.rotate_rad - std::f32::consts::FRAC_PI_2).abs() < 1e-3);
    assert!(!scene.step_transitions(1100));
    assert_eq!(scene.node(card).unwrap().effective_transform().tx, 40.0);
}

#[test]
fn transformed_nodes_render_where_they_hit_test() {
    let (mut scene, _root, _card) = transformed_scene("rotate(90)");
    let pixels = scene.render_rgba(200, 200).pixels;
    let px = |x: usize, y: usize| pixels[(y * 200 + x) * 4];
    assert_eq!(px(100, 60), 255, "rotated bar covers the vertical");
    assert_eq!(px(60, 100), 0, "and no longer the horizontal");
}

#[test]
fn stroke_style_attributes_parse() {
    assert_eq!(parse_stroke_join("bevel"), Some(StrokeJoin::Bevel));
    assert_eq!(parse_stroke_cap("butt"), Some(StrokeCap::Butt));
    assert_eq!(parse_fill_rule("evenodd"), Some(FillRule::EvenOdd));
    assert_eq!(parse_stroke_scaling("screen"), Some(StrokeScaling::Screen));
    assert_eq!(parse_pick("none"), Some(PickMode::None));
    assert_eq!(parse_pick(""), Some(PickMode::Auto));
    assert_eq!(
        parse_pick("visible-painted"),
        Some(PickMode::VisiblePainted)
    );
    assert_eq!(parse_stroke_dash("4,2@1"), Some((vec![4.0, 2.0], 1.0)));
    assert_eq!(parse_stroke_dash(""), Some((Vec::new(), 0.0)));
    for bad in ["0,0", "4,-1", "a", "4@x", "inf,2"] {
        assert_eq!(parse_stroke_dash(bad), None, "{bad}");
    }
}

/// A 100x100 canvas holding one 100x100 shape at the origin.
fn shape_scene(attrs: &[(&str, &str)]) -> (Scene, NodeId, NodeId) {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "100", "100");
    let shape = NodeId(2);
    scene.create_node(shape, NodeKind::Shape);
    scene.set_attr(shape, "layout-w", "100");
    scene.set_attr(shape, "layout-h", "100");
    for (key, value) in attrs {
        scene.set_attr(shape, key, value);
    }
    scene.set_children(root, &[shape]);
    scene.set_root(Some(root));
    scene.layout(100.0, 100.0, 1.0);
    (scene, root, shape)
}

const RING: &str = "M10 10 L90 10 L90 90 L10 90 Z M30 30 L70 30 L70 70 L30 70 Z";

#[test]
fn shape_paths_hit_their_painted_geometry_under_the_fill_rule() {
    let (scene, root, shape) = shape_scene(&[("shape-path", RING), ("fill", "#000000FF")]);
    assert_eq!(scene.hit_test(20.0, 20.0), Some(shape));
    assert_eq!(
        scene.hit_test(50.0, 50.0),
        Some(shape),
        "nonzero fills the hole"
    );
    assert_eq!(scene.hit_test(5.0, 5.0), Some(root), "outside the path");

    let (scene, root, shape) = shape_scene(&[
        ("shape-path", RING),
        ("fill", "#000000FF"),
        ("fill-rule", "evenodd"),
    ]);
    assert_eq!(scene.hit_test(20.0, 20.0), Some(shape));
    assert_eq!(
        scene.hit_test(50.0, 50.0),
        Some(root),
        "evenodd leaves a hole"
    );
}

#[test]
fn stroked_paths_hit_within_half_the_stroke_width() {
    let (scene, root, shape) = shape_scene(&[
        ("shape-path", "M10 50 L90 50"),
        ("stroke-color", "#000000FF"),
        ("stroke-width", "8"),
    ]);
    assert_eq!(scene.hit_test(50.0, 53.0), Some(shape));
    assert_eq!(scene.hit_test(50.0, 56.0), Some(root));
    // An unpainted path is not a hit target unless asked for its bounds.
    let (scene, root, _) = shape_scene(&[("shape-path", "M10 50 L90 50")]);
    assert_eq!(scene.hit_test(50.0, 50.0), Some(root));
    let (scene, _, shape) = shape_scene(&[("shape-path", "M10 50 L90 50"), ("pick", "bounds")]);
    assert_eq!(scene.hit_test(5.0, 5.0), Some(shape));
}

#[test]
fn pick_none_passes_the_pointer_through_but_not_to_children() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "100", "100");
    let overlay = make_box(&mut scene, 2, "100", "100");
    let child = make_box(&mut scene, 3, "20", "20");
    scene.set_attr(overlay, "pick", "none");
    scene.set_children(overlay, &[child]);
    scene.set_children(root, &[overlay]);
    scene.set_root(Some(root));
    scene.layout(100.0, 100.0, 1.0);
    assert_eq!(scene.hit_test(50.0, 50.0), Some(root));
    assert_eq!(scene.hit_test(10.0, 10.0), Some(child));
    scene.set_attr(overlay, "pick", "");
    assert_eq!(scene.hit_test(50.0, 50.0), Some(overlay));
}

fn alpha(pixels: &[u8], x: usize, y: usize) -> u8 {
    pixels[(y * 100 + x) * 4 + 3]
}

#[test]
fn fill_rule_dashes_caps_and_screen_strokes_render() {
    let (mut scene, _, _) = shape_scene(&[
        ("shape-path", RING),
        ("fill", "#000000FF"),
        ("fill-rule", "evenodd"),
    ]);
    let pixels = scene.render_rgba(100, 100).pixels;
    assert_eq!(alpha(&pixels, 20, 20), 255);
    assert_eq!(alpha(&pixels, 50, 50), 0);

    let line = [
        ("shape-path", "M10 50 L90 50"),
        ("stroke-color", "#000000FF"),
        ("stroke-width", "6"),
    ];
    let (mut scene, _, shape) = shape_scene(&line);
    scene.set_attr(shape, "stroke-dash", "10,10");
    scene.set_attr(shape, "stroke-cap", "butt");
    let pixels = scene.render_rgba(100, 100).pixels;
    assert_eq!(alpha(&pixels, 15, 50), 255, "first dash");
    assert_eq!(alpha(&pixels, 25, 50), 0, "first gap");
    assert_eq!(alpha(&pixels, 8, 50), 0, "butt caps end at the path");

    // A 4x scaled shape keeps a 6 DIP stroke under `stroke-scaling: screen`.
    let (mut world, _, shape) = shape_scene(&line);
    world.set_attr(shape, "transform", "scale(1,4)");
    let (mut screen, _, shape) = shape_scene(&line);
    screen.set_attr(shape, "transform", "scale(1,4)");
    screen.set_attr(shape, "stroke-scaling", "screen");
    let world = world.render_rgba(100, 100).pixels;
    let screen = screen.render_rgba(100, 100).pixels;
    assert_eq!(alpha(&world, 50, 58), 255, "world stroke is 24 DIPs tall");
    assert_eq!(alpha(&screen, 50, 58), 0, "screen stroke stays 6 DIPs");
    assert_eq!(alpha(&screen, 50, 51), 255);
}

#[test]
fn looping_transform_transitions_spin_forever_in_either_attribute_order() {
    for transition_first in [true, false] {
        let mut scene = Scene::new();
        let ring = make_box(&mut scene, 1, "32", "32");
        scene.set_root(Some(ring));
        scene.layout(32.0, 32.0, 1.0);
        scene.set_now_ms(1000);
        let attrs = [
            ("transition", "transform:800:linear:loop"),
            ("transform", "rotate(360)"),
        ];
        let order: Vec<_> = if transition_first {
            attrs.to_vec()
        } else {
            attrs.iter().rev().copied().collect()
        };
        for (key, value) in order {
            scene.set_attr(ring, key, value);
        }
        assert!(scene.has_active_transitions());
        for (now, degrees) in [
            (1200, 90.0),
            (1800, 0.0),
            (2200, 180.0),
            (1000 + 800 * 11, 0.0),
        ] {
            assert!(scene.step_transitions(now), "a loop never settles");
            let t = scene.node(ring).unwrap().effective_transform();
            let got = t.rotate_rad.to_degrees();
            assert!(
                (got - degrees).abs() < 0.5,
                "{transition_first} {now}: {got}"
            );
        }
        // Dropping `:loop` stops the spinner at its transform.
        scene.set_attr(ring, "transition", "transform:800:linear");
        assert!(!scene.has_active_transitions());
        let t = scene.node(ring).unwrap().effective_transform();
        assert!((t.rotate_rad.to_degrees() - 360.0).abs() < 1e-3);
    }
}

#[test]
fn loop_is_only_accepted_on_transform() {
    use host_scene::{TransitionProp, attrs::parse_transitions};
    let specs = parse_transitions("transform:800:linear:loop,fill:100:linear:loop,opacity:50");
    assert_eq!(specs.len(), 2);
    assert!(specs[0].prop == TransitionProp::Transform && specs[0].looping);
    assert!(specs[1].prop == TransitionProp::Opacity && !specs[1].looping);
}
