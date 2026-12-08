//! Tests for the retained vector-graphics enablers in `host-scene`: content
//! revisions, damage precision, transforms, stroke styles and exact picking.

use host_scene::{
    NodeId, NodeKind, PointerButton, Scene, SceneEvent, Transform2D, parse_transform,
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
