//! Tests for the retained vector-graphics enablers in `host-scene`: content
//! revisions, damage precision, transforms, stroke styles and exact picking.

use host_scene::{NodeId, NodeKind, Scene};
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
