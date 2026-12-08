//! `prim-canvas` / `prim-layer`: world mapping, painting, mark events and
//! buffer slots.

use std::sync::Arc;

use host_scene::buffer::slot;
use host_scene::{
    BufferErrorCode, MarkEventKind, NodeId, NodeKind, PointerButton, PreparedBuffer, Scene,
    SceneEvent, prepare_layer_buffer,
};

const CANVAS: NodeId = NodeId(2);
const BARS: NodeId = NodeId(3);

/// A 100x100 canvas at (50, 50) showing world 0..10 x 0..10 with two
/// pickable red bars: mark 70 at x 0..4 and mark 71 at x 5..9, both 0..10
/// high.
fn bar_scene(y_axis: &str) -> Scene {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "200");
    scene.set_attr(root, "layout-h", "200");
    scene.set_attr(root, "layout-pad", "50");
    scene.create_node(CANVAS, NodeKind::Canvas);
    scene.set_attr(CANVAS, "layout-w", "100");
    scene.set_attr(CANVAS, "layout-h", "100");
    scene.set_attr(CANVAS, "canvas-world", "0,0,10,10");
    scene.set_attr(CANVAS, "canvas-y", y_axis);
    scene.create_node(BARS, NodeKind::Layer);
    for (k, v) in [
        ("layer-key", "bars"),
        ("layer-kind", "rects"),
        ("layer-x", "0,5"),
        ("layer-y", "0,0"),
        ("layer-w", "4"),
        ("layer-h", "10,5"),
        ("layer-ids", "70,71"),
        ("layer-fill", "#FF0000FF"),
        ("layer-pick", "fill"),
    ] {
        scene.set_attr(BARS, k, v);
    }
    scene.set_children(CANVAS, &[BARS]);
    scene.set_children(root, &[CANVAS]);
    scene.set_root(Some(root));
    scene.layout(200.0, 200.0, 1.0);
    scene.drain_events();
    scene
}

fn rgba_at(pixels: &[u8], width: usize, x: usize, y: usize) -> [u8; 4] {
    let i = (y * width + x) * 4;
    [pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]]
}

fn marks(events: &[SceneEvent]) -> Vec<(MarkEventKind, u32)> {
    events
        .iter()
        .filter_map(|e| match e {
            SceneEvent::Mark { kind, mark_id, .. } => Some((*kind, *mark_id)),
            _ => None,
        })
        .collect()
}

#[test]
fn layers_share_the_canvas_box_and_paint_in_world_space() {
    let mut scene = bar_scene("up");
    assert_eq!(
        scene.hit_test(60.0, 60.0),
        Some(CANVAS),
        "layers are not hit"
    );
    let layer = scene.node(BARS).unwrap();
    assert_eq!(layer.abs_rect, scene.node(CANVAS).unwrap().abs_rect);

    let frame = scene.render_rgba(200, 200);
    let px = |x, y| rgba_at(&frame.pixels, 200, x, y);
    // Bar 70 spans world x 0..4 = DIP 50..90, full height.
    assert_eq!(px(70, 55), [255, 0, 0, 255]);
    assert_eq!(px(70, 145), [255, 0, 0, 255]);
    // Bar 71 is half height; with y up it sits on the bottom half.
    assert_eq!(px(120, 140), [255, 0, 0, 255]);
    assert_eq!(px(120, 60)[3], 0, "the top half above bar 71 is empty");
    // The gap between the bars (world x 4..5 = DIP 90..100) stays empty.
    assert_eq!(px(95, 100)[3], 0);

    let mut down = bar_scene("down");
    let frame = down.render_rgba(200, 200);
    assert_eq!(rgba_at(&frame.pixels, 200, 120, 60), [255, 0, 0, 255]);
    assert_eq!(rgba_at(&frame.pixels, 200, 120, 140)[3], 0);
}

#[test]
fn hover_pairs_enter_and_leave_and_follows_the_front_mark() {
    let mut scene = bar_scene("up");
    scene.pointer_move(60.0, 100.0, PointerButton::None);
    scene.pointer_move(70.0, 100.0, PointerButton::None);
    assert_eq!(marks(&scene.drain_events()), [(MarkEventKind::Enter, 70)]);
    scene.pointer_move(120.0, 140.0, PointerButton::None);
    assert_eq!(
        marks(&scene.drain_events()),
        [(MarkEventKind::Leave, 70), (MarkEventKind::Enter, 71)]
    );
    // Over the empty top of bar 71: nothing hovered.
    scene.pointer_move(120.0, 60.0, PointerButton::None);
    assert_eq!(marks(&scene.drain_events()), [(MarkEventKind::Leave, 71)]);
    scene.pointer_move(70.0, 100.0, PointerButton::None);
    scene.pointer_leave();
    assert_eq!(
        marks(&scene.drain_events()),
        [(MarkEventKind::Enter, 70), (MarkEventKind::Leave, 70)]
    );
}

#[test]
fn removing_or_hiding_the_hovered_mark_leaves_it() {
    let mut scene = bar_scene("up");
    scene.pointer_move(70.0, 100.0, PointerButton::None);
    scene.drain_events();
    scene.set_attr(BARS, "layer-visible", "71");
    assert_eq!(marks(&scene.drain_events()), [(MarkEventKind::Leave, 70)]);

    scene.pointer_move(120.0, 140.0, PointerButton::None);
    assert_eq!(marks(&scene.drain_events()), [(MarkEventKind::Enter, 71)]);
    scene.remove_node(BARS);
    assert_eq!(marks(&scene.drain_events()), [(MarkEventKind::Leave, 71)]);
}

#[test]
fn press_and_release_are_picked_again_and_must_match() {
    let mut scene = bar_scene("up");
    scene.pointer_down(70.0, 100.0, PointerButton::Primary);
    scene.pointer_up(72.0, 100.0, PointerButton::Primary);
    let events = scene.drain_events();
    assert_eq!(
        marks(&events)
            .into_iter()
            .filter(|(k, _)| *k != MarkEventKind::Enter)
            .collect::<Vec<_>>(),
        [(MarkEventKind::Press, 70), (MarkEventKind::Click, 70)]
    );
    let press = events
        .iter()
        .find(|e| {
            matches!(
                e,
                SceneEvent::Mark {
                    kind: MarkEventKind::Press,
                    ..
                }
            )
        })
        .unwrap();
    let SceneEvent::Mark {
        node,
        layer_key,
        world_x,
        world_y,
        ..
    } = press
    else {
        unreachable!()
    };
    assert_eq!((*node, layer_key.as_str()), (CANVAS, "bars"));
    assert!((world_x - 2.0).abs() < 1e-9 && (world_y - 5.0).abs() < 1e-9);

    // Released over another mark: no click.
    scene.pointer_down(70.0, 100.0, PointerButton::Primary);
    scene.pointer_up(120.0, 140.0, PointerButton::Primary);
    assert!(
        !marks(&scene.drain_events()).contains(&(MarkEventKind::Click, 70)),
        "a drag to another mark is not a click"
    );

    // A secondary click on a mark is a context request.
    scene.pointer_down(120.0, 140.0, PointerButton::Secondary);
    scene.pointer_up(120.0, 140.0, PointerButton::Secondary);
    assert!(marks(&scene.drain_events()).contains(&(MarkEventKind::Context, 71)));
}

#[test]
fn buffer_slots_feed_columns_and_mismatches_are_reported_once() {
    let mut scene = bar_scene("up");
    let xs: Vec<u8> = [0.0f32, 3.0, 6.0]
        .iter()
        .flat_map(|f| f.to_le_bytes())
        .collect();
    let buffer = Arc::new(prepare_layer_buffer(slot::X, &xs).unwrap());
    assert_eq!(scene.attach_buffer(BARS, slot::X, Some(buffer)), Ok(()));
    // Three x values but two y, h and ids values: the layer is refused and
    // each mismatched column is reported, once.
    let resolved = scene.resolved_layer(BARS).unwrap();
    assert_eq!(resolved.count, 0);
    let errors: Vec<_> = scene
        .drain_events()
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::BufferError { node, slot, code } => Some((node, slot, code)),
            _ => None,
        })
        .collect();
    let invalid = BufferErrorCode::InvalidBytes;
    assert_eq!(
        errors,
        [
            (BARS, slot::Y, invalid),
            (BARS, slot::H, invalid),
            (BARS, slot::IDS, invalid)
        ]
    );
    scene.render_rgba(200, 200);
    assert!(scene.drain_events().is_empty(), "reported once");

    scene.set_attr(BARS, "layer-y", "0,0,0");
    scene.set_attr(BARS, "layer-h", "10");
    scene.set_attr(BARS, "layer-ids", "");
    assert_eq!(scene.resolved_layer(BARS).unwrap().count, 3);

    assert_eq!(
        scene.attach_buffer(CANVAS, slot::X, None),
        Err(BufferErrorCode::Unsupported)
    );
    let colors = Arc::new(PreparedBuffer::Colors(Arc::from([0xFF00_00FFu32])));
    assert_eq!(
        scene.attach_buffer(BARS, slot::X, Some(colors)),
        Err(BufferErrorCode::InvalidBytes)
    );
}

#[test]
fn layer_changes_damage_only_the_canvas() {
    let mut scene = bar_scene("up");
    scene.render_rgba(200, 200);
    scene.clear_damage();
    let before = scene.node(CANVAS).unwrap().content_rev;
    scene.set_attr(BARS, "layer-fill", "#00FF00FF");
    assert!(scene.node(CANVAS).unwrap().content_rev > before);
    let canvas = scene.node(CANVAS).unwrap().abs_rect;
    assert!(scene.damage().is_dirty());
    assert!(!scene.damage().is_full());
    for r in scene.damage().rects() {
        // Damage pads the box by its stroke allowance.
        assert!(canvas.inflate(2.0, 2.0).contains_rect(*r), "{r:?}");
    }
    let frame = scene.render_rgba(200, 200);
    assert_eq!(rgba_at(&frame.pixels, 200, 70, 100), [0, 255, 0, 255]);
}

#[test]
fn rect_corner_radius_is_in_dips_however_the_world_stretches() {
    let mut scene = bar_scene("up");
    scene.set_attr(BARS, "layer-rect-radius", "4");
    let frame = scene.render_rgba(200, 200);
    let px = |x, y| rgba_at(&frame.pixels, 200, x, y);
    // Bar 70 covers DIP 50..90 x 50..150; a 4-DIP corner leaves the corner
    // pixel empty but fills one DIP in from the edge 10 DIPs down (a
    // 4-world-unit radius would be 40 DIPs and leave it empty too).
    assert_eq!(px(50, 50)[3], 0, "corner is rounded");
    assert_eq!(px(51, 60), [255, 0, 0, 255]);
    assert_eq!(px(70, 100), [255, 0, 0, 255]);
}
