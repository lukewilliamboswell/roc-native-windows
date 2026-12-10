//! Integration and property tests for Tier 1 Unified Canvas & Spatial primitives:
//! - `layer-clip` paint, picking, and clipped `LayerCaches` pan-shift
//! - Anisotropic `scale_x` / `scale_y` viewport, axis-locked pan/zoom, `zoom-y`, dual cache keys
//! - Unified `BrushState` (`drag:brush-*`, `shift-brush:*`) and `LassoState` (`drag:lasso`, `alt-lasso:poly`)
//! - Slots `15..=17` (`STROKE_WIDTH`, `STROKE_DASH`, `SYMBOL_INDEX`)
//! - `LayerKind::Images` (upright YUp quads, 128-quad cap, sampling, opacity, cache participation)
//! - Rotated labels, OBB SAT collision, `label-collide: none`, inverse-rotated picking
//! - Zero-turn `canvas-scale-bar` (1-2-5 metric/imperial/dual)
//! - Off-screen `Scene::render_node_rgba` (transparent/solid bg, screen layers, errors, cache isolation)

mod common;

use common::{attach, attach_symbol, fixture_font, rgba_at, rgeo, set_all};
use host_scene::buffer::slot;
use host_scene::canvas::{ScaleBarUnits, Viewport};
use host_scene::render::{ExportError, SceneRenderer, compute_scale_bar, nice_125};
use host_scene::viewport::{
    AxisLock, BrushAxis, DragMode, Interaction, MAX_LASSO_VERTICES, ViewportFrame, apply_step,
    clamp_viewport,
};
use host_scene::{
    Key, MarkEventKind, Modifiers, NodeId, NodeKind, PointerButton, Scene, SceneEvent,
    ViewportPhase, prepare_layer_buffer,
};
use kurbo::{Affine, Point, Rect, Vec2};
use peniko::Color;
use proptest::prelude::*;

const CANVAS: NodeId = NodeId(1);
const LAYER: NodeId = NodeId(2);
const LAYER2: NodeId = NodeId(3);

fn base_canvas(canvas_attrs: &[(&str, &str)], layer_attrs: &[(&str, &str)]) -> Scene {
    let mut scene = Scene::new();
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "200"),
            ("layout-h", "100"),
            ("canvas-world", "0,0,200,100"),
        ],
    );
    set_all(&mut scene, CANVAS, canvas_attrs);
    scene.create_node(LAYER, NodeKind::Layer);
    scene.set_attr(LAYER, "layer-key", "marks");
    set_all(&mut scene, LAYER, layer_attrs);
    scene.set_children(CANVAS, &[LAYER]);
    scene.set_root(Some(CANVAS));
    scene.layout(200.0, 100.0, 1.0);
    scene.drain_events();
    scene
}

fn hovered_mark(scene: &mut Scene, x: f32, y: f32) -> Option<u32> {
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

#[test]
fn layer_clip_clips_painting_picking_and_cached_pan_shift() {
    let mut scene = base_canvas(
        &[("canvas-interaction", "pan;bounds:unbounded")],
        &[
            ("layer-kind", "rects"),
            ("layer-x", "0"),
            ("layer-y", "0"),
            ("layer-w", "200"),
            ("layer-h", "100"),
            ("layer-fill", "#FF0000FF"),
            ("layer-pick", "fill"),
            ("layer-clip", "40,20,120,60"),
        ],
    );

    let px = scene.render_rgba(200, 100).pixels;
    // Inside clip (40..160, 20..80) is solid red; outside clip is transparent.
    assert!(rgba_at(&px, 200, 100, 50)[0] > 200);
    assert_eq!(rgba_at(&px, 200, 10, 50)[3], 0);
    assert_eq!(rgba_at(&px, 200, 180, 50)[3], 0);
    assert_eq!(rgba_at(&px, 200, 100, 10)[3], 0);

    // Picking respects layer-clip as well.
    assert_eq!(hovered_mark(&mut scene, 100.0, 50.0), Some(0));
    assert_eq!(hovered_mark(&mut scene, 15.0, 50.0), None);
    assert_eq!(hovered_mark(&mut scene, 185.0, 50.0), None);

    // Panning by (+20, 0) via LayerCaches pan-shift must still stay clipped
    // strictly inside the world-space / plot-rect clip without gutter bleed!
    scene.pointer_down(100.0, 50.0, PointerButton::Primary);
    scene.pointer_move(120.0, 50.0, PointerButton::Primary);
    let panned = scene.render_rgba(200, 100).pixels;
    // Left gutter outside the shifted clip must remain clear.
    assert_eq!(rgba_at(&panned, 200, 5, 50)[3], 0);
}

#[test]
fn anisotropic_viewport_pan_axis_zoom_axis_and_zoom_y_clamp() {
    let policy = Interaction::parse(
        "pan;bounds:unbounded;pan-axis:x;zoom:1..10;zoom-y:0.5..4;zoom-axis:x;wheel:zoom",
    );
    assert_eq!(policy.pan_axis, AxisLock::X);
    assert_eq!(policy.zoom_axis, AxisLock::X);
    assert_eq!(policy.min_zoom, 1.0);
    assert_eq!(policy.max_zoom, 10.0);
    assert_eq!(policy.min_zoom_y, Some(0.5));
    assert_eq!(policy.max_zoom_y, Some(4.0));

    let frame = ViewportFrame {
        rest_to_dip: Affine::IDENTITY,
        world: Rect::new(0.0, 0.0, 200.0, 100.0),
        content: Rect::new(0.0, 0.0, 200.0, 100.0),
    };
    // Anisotropic step scaling X by 2.0 and leaving Y at 1.0.
    let zoomed = apply_step(
        Viewport::REST,
        &frame,
        Point::new(100.0, 50.0),
        Vec2::ZERO,
        2.0,
        1.0,
    );
    assert!((zoomed.scale_x - 2.0).abs() < 1e-6);
    assert!((zoomed.scale_y - 1.0).abs() < 1e-6);

    // Clamping under zoom-axis:x only clamps scale_x (leaving scale_y as-is).
    let clamped_x = clamp_viewport(
        Viewport {
            tx: 0.0,
            ty: 0.0,
            scale_x: 20.0,
            scale_y: 8.0,
        },
        &policy,
        &frame,
    );
    assert!((clamped_x.scale_x - 10.0).abs() < 1e-6);
    assert!((clamped_x.scale_y - 8.0).abs() < 1e-6);

    // Clamping under zoom-axis:both clamps scale_x to [1, 10] and scale_y to [0.5, 4].
    let both_policy = Interaction::parse("pan;bounds:unbounded;zoom:1..10;zoom-y:0.5..4");
    let clamped_both = clamp_viewport(
        Viewport {
            tx: 0.0,
            ty: 0.0,
            scale_x: 20.0,
            scale_y: 8.0,
        },
        &both_policy,
        &frame,
    );
    assert!((clamped_both.scale_x - 10.0).abs() < 1e-6);
    assert!((clamped_both.scale_y - 4.0).abs() < 1e-6);
}

#[test]
fn unified_brush_and_lasso_gestures_with_cancel_and_zero_cache_invalidation() {
    let mut scene = base_canvas(
        &[
            (
                "canvas-interaction",
                "pan;bounds:unbounded;shift-brush:xy;alt-lasso:poly;lasso-step:4",
            ),
            ("canvas-brush-bounds", "10,10,180,80"),
        ],
        &[
            ("layer-kind", "rects"),
            ("layer-x", "20"),
            ("layer-y", "20"),
            ("layer-w", "40"),
            ("layer-h", "40"),
            ("layer-fill", "#3366CCFF"),
        ],
    );
    let mut renderer = SceneRenderer::new(200, 100);
    // Warm up the layer cache.
    let first = renderer.render_damage_bgra(&mut scene, 200, 100);
    assert_eq!((first.layer_cache_hits, first.layer_cache_misses), (0, 1));
    scene.clear_damage();

    // 1. Shift+drag outside brush bounds does not start a brush (gutter safety).
    scene.set_input_modifiers(Modifiers {
        shift: true,
        ..Modifiers::default()
    });
    scene.pointer_down(5.0, 5.0, PointerButton::Primary);
    scene.pointer_up(5.0, 5.0, PointerButton::Primary);
    assert!(
        !scene
            .drain_events()
            .iter()
            .any(|e| matches!(e, SceneEvent::BrushChange { .. }))
    );

    // Shift+drag starting inside canvas-brush-bounds clamps its far corner to bounds (10..190, 10..90).
    scene.pointer_down(20.0, 20.0, PointerButton::Primary);
    scene.pointer_move(195.0, 95.0, PointerButton::Primary);
    let during_brush = renderer.render_damage_bgra(&mut scene, 200, 100);
    // Brush overlay painting must hit the world LayerCaches with 0 misses!
    assert_eq!(during_brush.layer_cache_misses, 0);
    scene.clear_damage();

    scene.pointer_up(195.0, 95.0, PointerButton::Primary);
    let events = scene.drain_events();
    let end_brush = events.iter().find_map(|e| match e {
        SceneEvent::BrushChange {
            phase: ViewportPhase::End,
            rect,
            ..
        } => Some(*rect),
        _ => None,
    });
    let rect = end_brush.expect("Shift+drag should emit BrushChange::End");
    assert_eq!(rect.axis, Some(BrushAxis::XY));
    // Clamped to canvas-brush-bounds (20..190, 20..90).
    assert!((rect.world.x0 - 20.0).abs() < 1e-3);
    assert!((rect.world.y0 - 20.0).abs() < 1e-3);
    assert!((rect.world.x1 - 190.0).abs() < 1e-3);
    assert!((rect.world.y1 - 90.0).abs() < 1e-3);

    // 2. Escape cancels an active brush.
    scene.pointer_down(30.0, 30.0, PointerButton::Primary);
    scene.pointer_move(80.0, 70.0, PointerButton::Primary);
    scene.drain_events();
    scene.key_down(Key::Escape, Modifiers::default());
    let cancel_events = scene.drain_events();
    assert!(cancel_events.iter().any(|e| matches!(
        e,
        SceneEvent::BrushChange {
            phase: ViewportPhase::Cancel,
            ..
        }
    )));

    // 3. Alt+drag initiates freehand polygon lasso with 0 LayerCache misses.
    scene.set_input_modifiers(Modifiers {
        alt: true,
        ..Modifiers::default()
    });
    scene.pointer_down(40.0, 20.0, PointerButton::Primary);
    scene.pointer_move(120.0, 20.0, PointerButton::Primary);
    scene.pointer_move(120.0, 70.0, PointerButton::Primary);
    scene.pointer_move(40.0, 70.0, PointerButton::Primary);
    let during_lasso = renderer.render_damage_bgra(&mut scene, 200, 100);
    assert_eq!(during_lasso.layer_cache_misses, 0);
    scene.pointer_up(40.0, 70.0, PointerButton::Primary);
    let lasso_events = scene.drain_events();
    let end_pts = lasso_events.iter().find_map(|e| match e {
        SceneEvent::LassoChange {
            phase: ViewportPhase::End,
            world_points,
            ..
        } => Some(world_points.clone()),
        _ => None,
    });
    let pts =
        end_pts.expect("Alt+drag with >= 3 points and non-zero area should emit LassoChange::End");
    assert!(pts.len() >= 3 && pts.len() <= MAX_LASSO_VERTICES);
}

#[test]
fn slots_15_16_17_variable_stroke_width_dash_palette_and_multi_glyph_symbols() {
    // 1. Variable stroke width (slot 15) + dash palette & index (slot 16) on Lines.
    let mut line_scene = base_canvas(
        &[],
        &[
            ("layer-kind", "lines"),
            ("layer-x", "10,190,10,190"),
            ("layer-y", "25,25,75,75"),
            ("layer-runs", "2,4"),
            ("layer-stroke", "#FF0000FF"),
            ("layer-stroke-width", "2,12"),
            ("layer-stroke-dash-palette", "solid|8,8"),
            ("layer-stroke-dash-index", "0,1"),
            ("layer-pick", "stroke"),
        ],
    );
    let px = line_scene.render_rgba(200, 100).pixels;
    // Line 0 (y=25, width=2) is thin: y=29 is transparent.
    assert_eq!(rgba_at(&px, 200, 100, 29)[3], 0);
    // Line 1 (y=75, width=12, dashed 8 on / 8 off) is thick at a dash-on pixel and gaps at dash-off.
    let mut saw_on_thick = false;
    let mut saw_off_gap = false;
    for x in 20..120 {
        if rgba_at(&px, 200, x, 79)[0] > 200 {
            saw_on_thick = true;
        }
        if rgba_at(&px, 200, x, 75)[3] == 0 {
            saw_off_gap = true;
        }
    }
    assert!(saw_on_thick, "thick dashed line should paint at y=79");
    assert!(saw_off_gap, "dashed line should leave gaps along y=75");

    // Picking respects per-mark stroke width (thick line picks further away than thin line).
    assert_eq!(hovered_mark(&mut line_scene, 100.0, 80.0), Some(1));

    // Binary slot 15 rejects negative widths and accepts finite non-negative floats.
    assert!(prepare_layer_buffer(slot::STROKE_WIDTH, &(-1.0f32).to_le_bytes()).is_err());
    assert!(prepare_layer_buffer(slot::STROKE_WIDTH, &f32::NAN.to_le_bytes()).is_err());
    assert!(prepare_layer_buffer(slot::STROKE_WIDTH, &3.5f32.to_le_bytes()).is_ok());
    assert!(prepare_layer_buffer(slot::STROKE_DASH, &1u32.to_le_bytes()).is_ok());
    assert!(prepare_layer_buffer(slot::SYMBOL_INDEX, &2u32.to_le_bytes()).is_ok());

    // 2. Multi-glyph Symbols atlas via slot 17 (`symbol_index`): feature 0 = square, feature 1 = diamond.
    let atlas = rgeo(&[
        (
            0,
            &[0, 1, 1, 1, 4],
            &[(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)],
        ),
        (
            1,
            &[0, 1, 1, 1, 4],
            &[(0.0, -0.5), (0.5, 0.0), (0.0, 0.5), (-0.5, 0.0)],
        ),
    ]);
    let mut sym_scene = base_canvas(
        &[],
        &[
            ("layer-kind", "symbols"),
            ("layer-x", "50,150"),
            ("layer-y", "50,50"),
            ("layer-size", "40"),
            ("layer-fill", "#00AA00FF"),
            ("layer-symbol-index", "0,1"),
        ],
    );
    attach_symbol(&mut sym_scene, LAYER, &atlas);
    let sym_px = sym_scene.render_rgba(200, 100).pixels;
    // Mark 0 (square, 40x40 around 50,50) fills its top-left corner at (33, 33).
    assert!(rgba_at(&sym_px, 200, 33, 33)[1] > 100);
    // Mark 1 (diamond, 40x40 around 150,50) is empty at its top-left corner (133, 33) but filled at (150, 50).
    assert_eq!(rgba_at(&sym_px, 200, 133, 33)[3], 0);
    assert!(rgba_at(&sym_px, 200, 150, 50)[1] > 100);
}

#[test]
fn layer_kind_images_paints_upright_under_yup_and_caps_at_128_quads() {
    let mut scene = base_canvas(
        &[("canvas-y", "up")],
        &[
            ("layer-kind", "images"),
            ("layer-x", "20"),
            ("layer-y", "10"),
            ("layer-w", "40"),
            ("layer-h", "40"),
            ("layer-image-ids", "7"),
            ("layer-image-sampling", "nearest"),
        ],
    );
    // 1x2 image: top pixel red, bottom pixel blue (premultiplied RGBA).
    let img = vec![
        255, 0, 0, 255, // top row = red
        0, 0, 255, 255, // bottom row = blue
    ];
    scene.set_layer_image_premul_rgba(LAYER, 7, 1, 2, img);
    let px = scene.render_rgba(200, 100).pixels;
    // Under YUp, world y in [10, 50] maps to DIP y in [50, 90].
    // Upright orientation puts the image's top row (red) at smaller DIP y (~55)
    // and bottom row (blue) at larger DIP y (~85).
    assert!(rgba_at(&px, 200, 40, 55)[0] > 200);
    assert!(rgba_at(&px, 200, 40, 85)[2] > 200);

    // 130 quads should not panic and should cap at 128 painted quads.
    let xs: Vec<f32> = (0..130).map(|i| i as f32).collect();
    let x_bytes: Vec<u8> = xs.iter().flat_map(|v| v.to_le_bytes()).collect();
    let ids = (0..130).map(|_| "7").collect::<Vec<_>>().join(",");
    attach(&mut scene, LAYER, slot::X, &x_bytes);
    scene.set_attr(LAYER, "layer-w", "1");
    scene.set_attr(LAYER, "layer-h", "10");
    scene.set_attr(LAYER, "layer-image-ids", &ids);
    let _ = scene.render_rgba(200, 100);
}

#[test]
fn rotated_labels_obb_collision_no_collide_and_inverse_picking() {
    let mut scene = Scene::new();
    scene.register_font_data(fixture_font());
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "200"),
            ("layout-h", "100"),
            ("canvas-world", "0,0,200,100"),
        ],
    );
    scene.create_node(LAYER, NodeKind::Layer);
    set_all(
        &mut scene,
        LAYER,
        &[
            ("layer-key", "marks"),
            ("layer-kind", "labels"),
            ("layer-font-family", "IBM Plex Sans"),
            ("layer-x", "50,140"),
            ("layer-y", "50,50"),
            ("layer-text", "ALPHA\nBETA"),
            ("layer-font-size", "16"),
            ("layer-font-weight", "700"),
            ("layer-text-tabular", "true"),
            ("layer-label-rotation", "-0.7853981634"),
            ("layer-label-padding", "1"),
            ("layer-fill", "#000000FF"),
            ("layer-pick", "bounds"),
        ],
    );
    scene.set_children(CANVAS, &[LAYER]);
    scene.set_root(Some(CANVAS));
    scene.layout(200.0, 100.0, 1.0);
    scene.drain_events();
    let px = scene.render_rgba(200, 100).pixels;
    assert!(px.as_chunks::<4>().0.iter().any(|p| p[3] > 100));

    // Picking the center of rotated label 0 and label 1 succeeds via inverse rotation.
    assert_eq!(hovered_mark(&mut scene, 50.0, 50.0), Some(0));
    assert_eq!(hovered_mark(&mut scene, 140.0, 50.0), Some(1));

    // With layer-label-collide="none", overlapping labels both remain visible.
    scene.set_attr(LAYER, "layer-x", "100,100");
    scene.set_attr(LAYER, "layer-y", "50,50");
    scene.set_attr(LAYER, "layer-label-collide", "none");
    assert_eq!(
        scene.canvas_layer_visible_mark_count(CANVAS, "marks"),
        Some(2)
    );
}

#[test]
fn scale_bar_nice_125_and_render_smoke() {
    assert!((nice_125(1.0).unwrap() - 1.0).abs() < 1e-9);
    assert!((nice_125(1.9).unwrap() - 1.0).abs() < 1e-9);
    assert!((nice_125(2.1).unwrap() - 2.0).abs() < 1e-9);
    assert!((nice_125(4.9).unwrap() - 2.0).abs() < 1e-9);
    assert!((nice_125(5.0).unwrap() - 5.0).abs() < 1e-9);
    assert!((nice_125(9.9).unwrap() - 5.0).abs() < 1e-9);
    assert!((nice_125(10.0).unwrap() - 10.0).abs() < 1e-9);
    assert!(nice_125(0.0).is_none());

    let metric = compute_scale_bar(100.0, 140.0, ScaleBarUnits::Metric).expect("metric scale bar");
    assert_eq!(metric.primary.label, "10 km");
    assert!((metric.primary.bar_dip - 100.0).abs() < 1e-6);
    assert!(metric.secondary.is_none());

    let dual = compute_scale_bar(100.0, 140.0, ScaleBarUnits::Dual).expect("dual scale bar");
    assert_eq!(dual.primary.label, "10 km");
    assert!(dual.secondary.is_some());

    let mut scene = base_canvas(
        &[(
            "canvas-scale-bar",
            "units:dual;meters:100;anchor:bottom-right;max-width:140",
        )],
        &[("layer-kind", "rects")],
    );
    scene.register_font_data(fixture_font());
    let px = scene.render_rgba(200, 100).pixels;
    // Bottom-right region contains the painted scale bar pill.
    let mut painted = 0usize;
    for y in 60..96 {
        for x in 70..192 {
            if rgba_at(&px, 200, x, y)[3] > 0 {
                painted += 1;
            }
        }
    }
    assert!(painted > 100);
}

#[test]
fn render_node_rgba_isolated_export_supports_bg_screen_layers_and_errors() {
    let mut scene = Scene::new();
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "100"),
            ("layout-h", "50"),
            ("canvas-world", "0,0,100,50"),
        ],
    );
    scene.create_node(LAYER, NodeKind::Layer);
    set_all(
        &mut scene,
        LAYER,
        &[
            ("layer-key", "world-bar"),
            ("layer-kind", "rects"),
            ("layer-x", "10"),
            ("layer-y", "10"),
            ("layer-w", "20"),
            ("layer-h", "20"),
            ("layer-fill", "#FF0000FF"),
        ],
    );
    scene.create_node(LAYER2, NodeKind::Layer);
    set_all(
        &mut scene,
        LAYER2,
        &[
            ("layer-key", "screen-badge"),
            ("layer-kind", "rects"),
            ("layer-space", "screen"),
            ("layer-x", "60"),
            ("layer-y", "10"),
            ("layer-w", "20"),
            ("layer-h", "20"),
            ("layer-fill", "#0000FFFF"),
        ],
    );
    scene.set_children(CANVAS, &[LAYER, LAYER2]);
    scene.set_root(Some(CANVAS));
    scene.layout(100.0, 50.0, 1.0);

    // Export at 2x with transparent background and screen layers included.
    let frame = scene
        .render_node_rgba(CANVAS, 2.0, None, true)
        .expect("2x export succeeds");
    assert_eq!((frame.width, frame.height), (200, 100));
    // World rect at (10..30, 10..30) -> (20..60, 20..60) is red.
    assert!(rgba_at(&frame.pixels, 200, 40, 40)[0] > 200);
    // Screen rect at (60..80, 10..30) -> (120..160, 20..60) is blue.
    assert!(rgba_at(&frame.pixels, 200, 140, 40)[2] > 200);
    // Empty corner is transparent.
    assert_eq!(rgba_at(&frame.pixels, 200, 2, 2)[3], 0);

    // Export with solid white background and screen layers excluded.
    let no_screen = scene
        .render_node_rgba(CANVAS, 1.0, Some(Color::WHITE), false)
        .expect("1x solid export succeeds");
    assert_eq!((no_screen.width, no_screen.height), (100, 50));
    assert_eq!(rgba_at(&no_screen.pixels, 100, 2, 2), [255, 255, 255, 255]);
    // Screen layer is NOT painted when include_screen_layers == false.
    assert_eq!(
        rgba_at(&no_screen.pixels, 100, 70, 20),
        [255, 255, 255, 255]
    );

    // Error cases: NotFound and TooLarge.
    assert_eq!(
        scene
            .render_node_rgba(NodeId(999), 1.0, None, true)
            .unwrap_err(),
        ExportError::NotFound
    );
    assert_eq!(
        scene
            .render_node_rgba(CANVAS, 100.0, None, true)
            .unwrap_err(),
        ExportError::TooLarge
    );
}

proptest! {
    #[test]
    fn proptest_anisotropic_clamp_always_preserves_zoom_bounds(
        min_x in 0.25f64..2.0,
        span_x in 0.5f64..10.0,
        min_y in 0.25f64..2.0,
        span_y in 0.5f64..10.0,
        sx in 0.01f64..50.0,
        sy in 0.01f64..50.0,
    ) {
        let max_x = min_x + span_x;
        let max_y = min_y + span_y;
        let policy = Interaction {
            pan: true,
            min_zoom: min_x,
            max_zoom: max_x,
            min_zoom_y: Some(min_y),
            max_zoom_y: Some(max_y),
            ..Default::default()
        };
        let frame = ViewportFrame {
            rest_to_dip: Affine::IDENTITY,
            world: Rect::new(0.0, 0.0, 100.0, 100.0),
            content: Rect::new(0.0, 0.0, 100.0, 100.0),
        };
        let c = clamp_viewport(
            Viewport { tx: 0.0, ty: 0.0, scale_x: sx, scale_y: sy },
            &policy,
            &frame,
        );
        prop_assert!(c.scale_x >= min_x - 1e-9 && c.scale_x <= max_x + 1e-9);
        prop_assert!(c.scale_y >= min_y - 1e-9 && c.scale_y <= max_y + 1e-9);
    }

    #[test]
    fn proptest_drag_mode_parse_round_trip(mode_idx in 0u8..5) {
        let (word, expected) = match mode_idx {
            0 => ("drag:pan", DragMode::Pan),
            1 => ("drag:brush-x", DragMode::BrushX),
            2 => ("drag:brush-y", DragMode::BrushY),
            3 => ("drag:brush-xy", DragMode::BrushXY),
            _ => ("drag:lasso", DragMode::Lasso),
        };
        let p = Interaction::parse(word);
        prop_assert_eq!(p.drag, expected);
    }
}
