//! `symbols` and `labels` mark layers: placement, size spaces, rotation,
//! nearest-symbol picking, label collision, anchoring and accessibility
//! bounds.

mod common;

use common::{attach_symbol, diamond, fixture_font, rgba_at, set_all, unit_square};
use host_scene::buffer::slot;
use host_scene::{MarkEventKind, NodeId, NodeKind, PointerButton, Scene, SceneEvent, place_labels};
use kurbo::Rect;

const CANVAS: NodeId = NodeId(1);
const LAYER: NodeId = NodeId(2);

/// A 100x100 DIP canvas showing world `0..100` one-to-one, with one layer.
fn canvas(attrs: &[(&str, &str)]) -> Scene {
    let mut scene = Scene::new();
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "100"),
            ("layout-h", "100"),
            ("canvas-world", "0,0,100,100"),
        ],
    );
    scene.create_node(LAYER, NodeKind::Layer);
    scene.set_attr(LAYER, "layer-key", "marks");
    set_all(&mut scene, LAYER, attrs);
    scene.set_children(CANVAS, &[LAYER]);
    scene.set_root(Some(CANVAS));
    scene.layout(100.0, 100.0, 1.0);
    scene.drain_events();
    scene
}

fn entered(scene: &mut Scene, x: f32, y: f32) -> Option<u32> {
    scene.pointer_leave();
    scene.drain_events();
    scene.pointer_move(x, y, PointerButton::None);
    scene.drain_events().into_iter().find_map(|e| match e {
        SceneEvent::Mark {
            kind: MarkEventKind::Enter,
            mark_id,
            ..
        } => Some(mark_id),
        _ => None,
    })
}

fn opaque(pixels: &[u8], x: usize, y: usize) -> bool {
    rgba_at(pixels, 100, x, y)[3] > 200
}

fn symbols(extra: &[(&str, &str)], symbol: &[u8]) -> Scene {
    let mut attrs = vec![
        ("layer-kind", "symbols"),
        ("layer-fill", "#FF0000FF"),
        ("layer-pick", "fill"),
    ];
    attrs.extend_from_slice(extra);
    let mut scene = canvas(&attrs);
    attach_symbol(&mut scene, LAYER, symbol);
    scene
}

#[test]
fn symbols_are_scaled_rotated_and_placed_on_their_points() {
    let mut scene = symbols(
        &[
            ("layer-x", "25,75"),
            ("layer-y", "50"),
            ("layer-size", "20"),
            ("layer-rotation", "0,0.7853981634"),
        ],
        &unit_square(),
    );
    let px = scene.render_rgba(100, 100).pixels;
    // An axis-aligned 20 DIP square around (25, 50).
    assert!(opaque(&px, 25, 50));
    assert!(opaque(&px, 33, 57));
    assert!(!opaque(&px, 37, 50));
    // The same square turned 45 degrees around (75, 50): its corner
    // reaches 14 DIPs right, and its old corner is cut away.
    assert!(opaque(&px, 87, 50));
    assert!(!opaque(&px, 83, 58));
}

#[test]
fn screen_sized_symbols_keep_their_size_under_zoom_and_world_ones_grow() {
    let attrs = [
        ("layer-x", "50"),
        ("layer-y", "50"),
        ("layer-size", "10"),
        ("layer-a11y-labels", "dot"),
    ];
    let mut screen = symbols(&attrs, &unit_square());
    screen.set_attr(CANVAS, "canvas-viewport", "-50,-50,2,2");
    let (marks, _) = screen.layer_a11y_marks(LAYER);
    assert_eq!(marks[0].bounds, Some(Rect::new(45.0, 45.0, 55.0, 55.0)));

    let mut world = symbols(&attrs, &unit_square());
    world.set_attr(LAYER, "layer-size-space", "world");
    world.set_attr(CANVAS, "canvas-viewport", "-50,-50,2,2");
    let (marks, _) = world.layer_a11y_marks(LAYER);
    assert_eq!(marks[0].bounds, Some(Rect::new(40.0, 40.0, 60.0, 60.0)));
    let px = world.render_rgba(100, 100).pixels;
    assert!(opaque(&px, 58, 50));
    let px = screen.render_rgba(100, 100).pixels;
    assert!(!opaque(&px, 58, 50));
}

#[test]
fn the_nearest_symbol_within_the_pick_radius_wins() {
    // Two 4 DIP diamonds 8 DIPs apart: their tips are at 12 and 16.
    let mut scene = symbols(
        &[
            ("layer-x", "10,18"),
            ("layer-y", "50"),
            ("layer-size", "4"),
            ("layer-ids", "1,2"),
        ],
        &diamond(),
    );
    assert_eq!(entered(&mut scene, 13.4, 50.0), Some(1));
    assert_eq!(entered(&mut scene, 14.6, 50.0), Some(2));
    // Beyond the 3 DIP mouse radius of both.
    assert_eq!(entered(&mut scene, 14.0, 54.5), None);
    // A symbol under the pointer beats a nearer front one's edge.
    scene.set_attr(LAYER, "layer-x", "10,15");
    assert_eq!(entered(&mut scene, 11.5, 50.0), Some(1));
}

#[test]
fn picking_follows_the_rotated_symbol_outline() {
    let mut scene = symbols(
        &[
            ("layer-x", "50"),
            ("layer-y", "50"),
            ("layer-size", "40"),
            ("layer-rotation", "0.7853981634"),
            ("layer-ids", "9"),
        ],
        &unit_square(),
    );
    // Inside the turned square's right corner, outside the unturned one.
    assert_eq!(entered(&mut scene, 77.0, 50.0), Some(9));
    // The unturned corner is cut away (and beyond the pick radius).
    assert_eq!(entered(&mut scene, 68.0, 68.0), None);
    // `bounds` picks the symbol's own box, turned with it.
    scene.set_attr(LAYER, "layer-pick", "bounds");
    assert_eq!(entered(&mut scene, 77.0, 50.0), Some(9));
}

#[test]
fn symbol_columns_that_do_not_fit_are_refused() {
    let mut scene = symbols(
        &[
            ("layer-x", "20,40,60"),
            ("layer-y", "50"),
            ("layer-size", "10,12"),
        ],
        &unit_square(),
    );
    scene.render_rgba(100, 100);
    let refused: Vec<u16> = scene
        .drain_events()
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::BufferError { slot, .. } => Some(slot),
            _ => None,
        })
        .collect();
    assert_eq!(refused, [slot::SIZE]);
    // The marks still draw, at the default 8 DIPs.
    let px = scene.render_rgba(100, 100).pixels;
    assert!(opaque(&px, 60, 50));
    assert!(!opaque(&px, 65, 50));
    // Without a symbol nothing draws.
    let mut bare = canvas(&[
        ("layer-kind", "symbols"),
        ("layer-x", "50"),
        ("layer-y", "50"),
        ("layer-fill", "#FF0000FF"),
    ]);
    assert!(!opaque(&bare.render_rgba(100, 100).pixels, 50, 50));
}

#[test]
fn label_collision_keeps_higher_priority_then_draw_order() {
    let r = |x0, x1| Some(Rect::new(x0, 0.0, x1, 10.0));
    let boxes = [
        r(0.0, 20.0),
        r(10.0, 30.0),
        r(20.0, 40.0),
        None,
        r(25.0, 25.0),
    ];
    let order = [0, 1, 2, 3, 4];
    // Equal priority: the earlier mark wins; touching boxes do not overlap.
    assert_eq!(
        place_labels(&boxes, &order, |_| 0.0),
        [true, false, true, false, false]
    );
    // Mark 1 outranks both neighbours.
    assert_eq!(
        place_labels(&boxes, &order, |i| if i == 1 { 5.0 } else { 0.0 }),
        [false, true, false, false, false]
    );
    // Draw order breaks ties: mark 2 drawn first now wins over mark 1.
    assert_eq!(
        place_labels(&boxes, &[2, 1, 0], |_| 0.0),
        [true, false, true, false, false]
    );
}

fn labels(extra: &[(&str, &str)]) -> Scene {
    let mut scene = Scene::new();
    scene.register_font_data(fixture_font());
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "100"),
            ("layout-h", "100"),
            ("canvas-world", "0,0,100,100"),
        ],
    );
    scene.create_node(LAYER, NodeKind::Layer);
    set_all(
        &mut scene,
        LAYER,
        &[
            ("layer-key", "names"),
            ("layer-kind", "labels"),
            ("layer-font-family", "IBM Plex Sans"),
            ("layer-pick", "bounds"),
        ],
    );
    set_all(&mut scene, LAYER, extra);
    scene.set_children(CANVAS, &[LAYER]);
    scene.set_root(Some(CANVAS));
    scene.layout(100.0, 100.0, 1.0);
    scene.drain_events();
    scene
}

fn label_bounds(scene: &mut Scene) -> Vec<(String, Option<Rect>)> {
    let (marks, _) = scene.layer_a11y_marks(LAYER);
    marks.into_iter().map(|m| (m.label, m.bounds)).collect()
}

#[test]
fn labels_centre_on_their_points_in_dips_whatever_the_zoom() {
    let mut scene = labels(&[
        ("layer-x", "30,70"),
        ("layer-y", "20,80"),
        ("layer-text", "Oslo\nRome"),
        ("layer-font-size", "12,18"),
    ]);
    let marks = label_bounds(&mut scene);
    assert_eq!(marks.len(), 2, "the text doubles as the accessible labels");
    assert_eq!(marks[0].0, "Oslo");
    let oslo = marks[0].1.expect("bounds");
    let rome = marks[1].1.expect("bounds");
    assert!((oslo.center().x - 30.0).abs() < 1e-6 && (oslo.center().y - 20.0).abs() < 1e-6);
    assert!(oslo.width() > 10.0 && oslo.height() > 10.0, "{oslo:?}");
    assert!(rome.height() > oslo.height(), "18 DIP text is taller");

    // Zoom in 2x about the origin: points move, boxes keep their size.
    scene.set_attr(CANVAS, "canvas-viewport", "0,0,2,2");
    let zoomed = label_bounds(&mut scene)[0].1.expect("bounds");
    assert!((zoomed.center().x - 60.0).abs() < 1e-6);
    assert!((zoomed.width() - oslo.width()).abs() < 1e-9);

    // Anchors: `start` puts the box's left edge on the point.
    scene.set_attr(CANVAS, "canvas-viewport", "0,0,1,1");
    scene.set_attr(LAYER, "layer-label-anchor", "start");
    let start = label_bounds(&mut scene)[0].1.expect("bounds");
    assert!((start.x0 - 30.0).abs() < 1e-6);
    scene.set_attr(LAYER, "layer-label-anchor", "end");
    let end = label_bounds(&mut scene)[0].1.expect("bounds");
    assert!((end.x1 - 30.0).abs() < 1e-6);
    // And the offset moves it in DIPs.
    scene.set_attr(LAYER, "layer-label-offset", "0,-10");
    let lifted = label_bounds(&mut scene)[0].1.expect("bounds");
    assert!((lifted.center().y - 10.0).abs() < 1e-6);
}

#[test]
fn overlapping_labels_of_lower_priority_are_not_drawn_or_picked() {
    // Two long labels on the same row overlap; the second outranks the first.
    let mut scene = labels(&[
        ("layer-x", "35,60"),
        ("layer-y", "50"),
        ("layer-text", "WWWWWW\nMMMMMM"),
        ("layer-priority", "0,1"),
        ("layer-ids", "1,2"),
        ("layer-fill", "#000000FF"),
    ]);
    let marks = label_bounds(&mut scene);
    let (a, b) = (marks[0].1.expect("a"), marks[1].1.expect("b"));
    assert!(a.x1 > b.x0, "the boxes overlap: {a:?} {b:?}");
    let px = scene.render_rgba(100, 100).pixels;
    let inked = |x0: f64, x1: f64| {
        (x0.ceil() as usize..x1.floor() as usize)
            .flat_map(|x| (a.y0.ceil() as usize..a.y1.floor() as usize).map(move |y| (x, y)))
            .any(|(x, y)| rgba_at(&px, 100, x, y)[3] > 128)
    };
    assert!(inked(b.x0, b.x1), "the higher priority label is drawn");
    assert!(!inked(a.x0, b.x0), "the suppressed label is not");
    // Picking hits only the placed label.
    assert_eq!(
        entered(&mut scene, ((a.x0 + b.x0) / 2.0) as f32, 50.0),
        None
    );
    assert_eq!(entered(&mut scene, b.center().x as f32, 50.0), Some(2));

    // Equal priority: the first in draw order wins instead.
    scene.set_attr(LAYER, "layer-priority", "");
    assert_eq!(
        entered(&mut scene, ((a.x0 + b.x0) / 2.0) as f32, 50.0),
        Some(1)
    );
    assert_eq!(entered(&mut scene, (b.x1 - 1.0) as f32, 50.0), None);
}

#[test]
fn labels_draw_in_the_fill_colour_and_need_their_text() {
    let mut scene = labels(&[
        ("layer-x", "50"),
        ("layer-y", "50"),
        ("layer-text", "HHHH"),
        ("layer-font-size", "24"),
        ("layer-fill", "#0000FFFF"),
    ]);
    let px = scene.render_rgba(100, 100).pixels;
    let blue = (0..100)
        .flat_map(|x| (0..100).map(move |y| (x, y)))
        .filter(|&(x, y)| rgba_at(&px, 100, x, y) == [0, 0, 255, 255])
        .count();
    assert!(blue > 20, "{blue} solid blue pixels");
    // A text column that does not fit hides the layer.
    scene.set_attr(LAYER, "layer-text", "A\nB");
    let px = scene.render_rgba(100, 100).pixels;
    assert!(px.chunks(4).all(|p| p[3] == 0));
}
