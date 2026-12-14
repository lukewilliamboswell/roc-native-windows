//! Interactive `prim-canvas` viewports: drag pan, wheel and keyboard zoom,
//! inertia, commits and reconciliation, driven through `Scene`.

use host_scene::{
    GestureSource, Key, MarkEventKind, Modifiers, NodeId, NodeKind, PointerButton, Scene,
    SceneEvent, ViewportChange, ViewportPhase,
};

const CANVAS: NodeId = NodeId(2);
const BARS: NodeId = NodeId(3);

/// A 100x100 DIP canvas at the origin showing world 0..100 x 0..100 1:1,
/// with one pickable bar (mark 7) at world x 40..60.
fn scene(interaction: &str) -> Scene {
    let mut scene = Scene::new();
    scene.create_node(CANVAS, NodeKind::Canvas);
    for (k, v) in [
        ("layout-w", "100"),
        ("layout-h", "100"),
        ("canvas-world", "0,0,100,100"),
        ("canvas-interaction", interaction),
        ("focusable", "true"),
    ] {
        scene.set_attr(CANVAS, k, v);
    }
    scene.create_node(BARS, NodeKind::Layer);
    for (k, v) in [
        ("layer-key", "bars"),
        ("layer-kind", "rects"),
        ("layer-x", "40"),
        ("layer-y", "0"),
        ("layer-w", "20"),
        ("layer-h", "100"),
        ("layer-ids", "7"),
        ("layer-fill", "#FF0000FF"),
        ("layer-pick", "fill"),
    ] {
        scene.set_attr(BARS, k, v);
    }
    scene.set_children(CANVAS, &[BARS]);
    scene.set_root(Some(CANVAS));
    scene.layout(100.0, 100.0, 1.0);
    scene.drain_events();
    scene
}

fn changes(scene: &mut Scene) -> Vec<ViewportChange> {
    scene
        .drain_events()
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::ViewportChange { node, change } => {
                assert_eq!(node, CANVAS);
                Some(change)
            }
            _ => None,
        })
        .collect()
}

fn phases(changes: &[ViewportChange]) -> Vec<ViewportPhase> {
    changes.iter().map(|c| c.phase).collect()
}

fn preview(scene: &Scene) -> (f64, f64, f64) {
    let v = scene.node(CANVAS).unwrap().live_viewport();
    (v.tx, v.ty, v.scale_x)
}

#[test]
fn dragging_the_background_pans_and_reports_begin_update_end() {
    let mut s = scene("pan");
    s.set_now_ms(0);
    s.pointer_down(10.0, 50.0, PointerButton::Primary);
    assert_eq!(s.captured(), Some(CANVAS), "the drag captures the canvas");
    s.set_now_ms(10);
    s.pointer_move(30.0, 50.0, PointerButton::Primary);
    assert_eq!(preview(&s), (20.0, 0.0, 1.0), "the preview moves at once");
    // `update` waits for the animation frame.
    assert_eq!(phases(&changes(&mut s)), [ViewportPhase::Begin]);
    assert!(s.has_active_transitions());
    s.step_transitions(16);
    let update = changes(&mut s);
    assert_eq!(phases(&update), [ViewportPhase::Update]);
    assert_eq!(update[0].source, GestureSource::Pointer);
    s.set_now_ms(400);
    s.pointer_up(30.0, 50.0, PointerButton::Primary);
    let end = changes(&mut s);
    assert_eq!(phases(&end), [ViewportPhase::End]);
    assert_eq!(end[0].viewport.tx, 20.0);
    // The bar (world 40..60) is now drawn at DIP 60..80 and picked there.
    s.pointer_move(70.0, 50.0, PointerButton::None);
    let events = s.drain_events();
    assert!(events.iter().any(|e| matches!(
        e,
        SceneEvent::Mark {
            kind: MarkEventKind::Enter,
            mark_id: 7,
            ..
        }
    )));
}

#[test]
fn pressing_a_mark_does_not_pan() {
    let mut s = scene("pan");
    s.pointer_down(50.0, 50.0, PointerButton::Primary);
    s.pointer_move(70.0, 50.0, PointerButton::Primary);
    assert_eq!(preview(&s), (0.0, 0.0, 1.0));
    assert!(changes(&mut s).is_empty());
}

#[test]
fn capture_loss_cancels_the_drag() {
    let mut s = scene("pan");
    s.pointer_down(10.0, 50.0, PointerButton::Primary);
    s.pointer_move(20.0, 50.0, PointerButton::Primary);
    s.cancel_capture();
    assert_eq!(
        phases(&changes(&mut s)),
        [ViewportPhase::Begin, ViewportPhase::Cancel]
    );
    // Without a commit the preview returns to the committed view after two
    // wire syncs.
    s.sync_completed();
    assert_eq!(preview(&s).0, 10.0);
    s.sync_completed();
    assert_eq!(preview(&s), (0.0, 0.0, 1.0));
}

#[test]
fn an_echoed_commit_settles_without_a_jump() {
    let mut s = scene("pan");
    s.pointer_down(10.0, 50.0, PointerButton::Primary);
    s.pointer_move(35.0, 50.0, PointerButton::Primary);
    s.pointer_up(35.0, 50.0, PointerButton::Primary);
    let end = *changes(&mut s).last().unwrap();
    let v = end.viewport;
    s.set_attr(
        CANVAS,
        "canvas-viewport",
        &format!("{},{},{},{}", v.tx, v.ty, v.scale_x, v.scale_y),
    );
    s.sync_completed();
    s.sync_completed();
    s.sync_completed();
    assert_eq!(preview(&s), (25.0, 0.0, 1.0));
    // An app jump moves the view.
    s.set_attr(CANVAS, "canvas-viewport", "5,0,1,1");
    assert_eq!(preview(&s), (5.0, 0.0, 1.0));
}

#[test]
fn ctrl_wheel_zooms_about_the_pointer_within_the_zoom_range() {
    let mut s = scene("pan;zoom:1..2;wheel:ctrl-zoom");
    let ctrl = Modifiers {
        ctrl: true,
        ..Modifiers::default()
    };
    // Plain wheel does not zoom.
    s.set_now_ms(0);
    s.wheel(20.0, 20.0, 0.0, -48.0, Modifiers::default());
    assert_eq!(preview(&s), (0.0, 0.0, 1.0));

    // Ctrl+wheel starts a smooth zoom animation toward exp(0.2) anchored at (20, 20).
    s.wheel(20.0, 20.0, 0.0, -48.0, ctrl);
    assert!(s.has_active_transitions(), "wheel zoom animates smoothly");
    let (tx0, ty0, scale0) = preview(&s);
    assert!(scale0 > 1.0 && scale0 < 0.2f64.exp());
    assert!((20.0 * scale0 + tx0 - 20.0).abs() < 1e-9);
    assert!((20.0 * scale0 + ty0 - 20.0).abs() < 1e-9);

    let mut now = 0u64;
    while s.step_transitions(now) {
        let (tx, ty, scale) = preview(&s);
        // The point under the pointer stays locked on every animation frame.
        assert!((20.0 * scale + tx - 20.0).abs() < 1e-6);
        assert!((20.0 * scale + ty - 20.0).abs() < 1e-6);
        now += 16;
        assert!(now < 5_000, "wheel zoom settled within 5s");
    }
    let (tx, ty, scale) = preview(&s);
    assert!((scale - 0.2f64.exp()).abs() < 1e-9);
    assert!((20.0 * scale + tx - 20.0).abs() < 1e-9);
    assert!((20.0 * scale + ty - 20.0).abs() < 1e-9);
    let reported = changes(&mut s);
    assert_eq!(reported.first().unwrap().phase, ViewportPhase::Begin);
    assert_eq!(reported.last().unwrap().phase, ViewportPhase::End);
    assert!(reported.iter().all(|c| c.source == GestureSource::Wheel));

    // Rapid wheel ticks coalesce into one gesture and clamp to zoom:1..2.
    for _ in 0..10 {
        now += 16;
        s.set_now_ms(now);
        s.wheel(20.0, 20.0, 0.0, -48.0, ctrl);
    }
    while s.step_transitions(now) {
        now += 16;
        assert!(now < 10_000);
    }
    assert_eq!(preview(&s).2, 2.0, "clamped to zoom:1..2");
    let burst = changes(&mut s);
    assert_eq!(
        burst
            .iter()
            .filter(|c| c.phase == ViewportPhase::Begin)
            .count(),
        1,
        "rapid wheel burst emits one Begin"
    );
    assert_eq!(
        burst
            .iter()
            .filter(|c| c.phase == ViewportPhase::End)
            .count(),
        1,
        "rapid wheel burst emits one End after settling"
    );
}

#[test]
fn tightening_zoom_limits_mid_wheel_settles_once_at_the_new_limit() {
    for reduced in [false, true] {
        let mut s = scene("pan;zoom:1..8;wheel:zoom");
        s.set_now_ms(0);
        s.wheel(30.0, 50.0, 0.0, -48.0, Modifiers::default());
        assert!(s.has_active_transitions());
        s.set_attr(CANVAS, "canvas-interaction", "pan;zoom:1..1.1;wheel:zoom");
        if reduced {
            s.set_reduced_motion(true);
            assert!(!s.has_active_transitions());
        }
        for frame in 1..=60 {
            s.step_transitions(frame * 16);
        }
        assert!(!s.has_active_transitions());
        assert_eq!(preview(&s).2, 1.1);
        let reported = changes(&mut s);
        assert_eq!(reported.first().unwrap().phase, ViewportPhase::Begin);
        let ends: Vec<_> = reported
            .iter()
            .filter(|c| c.phase == ViewportPhase::End)
            .collect();
        assert_eq!(ends.len(), 1);
        assert_eq!(ends[0].viewport.scale_x, 1.1);
        assert_eq!(ends[0].source, GestureSource::Wheel);
    }
}

#[test]
fn resizing_during_wheel_zoom_keeps_the_target_inside_the_new_bounds() {
    let mut s = scene("pan;zoom:1..8;wheel:zoom;bounds:clamp");
    s.set_attr(CANVAS, "canvas-fit", "contain");
    s.set_now_ms(0);
    s.wheel(80.0, 50.0, 0.0, -48.0, Modifiers::default());
    assert!(s.has_active_transitions());
    // Widen the content box. The original target would now expose a gap on the right.
    s.set_attr(CANVAS, "layout-w", "120");
    s.layout(120.0, 100.0, 1.0);
    s.set_reduced_motion(true);
    let (tx, _, scale) = preview(&s);
    assert!((scale - 0.2f64.exp()).abs() < 1e-9);
    assert!((tx + 100.0 * scale - 110.0).abs() < 1e-9);
    assert_eq!(changes(&mut s).last().unwrap().phase, ViewportPhase::End);
    assert!(!s.has_active_transitions());
}

#[test]
fn wheel_zoom_reverses_cleanly_and_honors_reduced_motion() {
    // Short +1 / -1 reversal returns cleanly to exact 1.0x.
    let mut s = scene("pan;zoom:1..8;wheel:zoom");
    s.set_now_ms(0);
    s.wheel(40.0, 40.0, 0.0, -48.0, Modifiers::default());
    s.set_now_ms(16);
    s.wheel(40.0, 40.0, 0.0, 48.0, Modifiers::default());
    let mut now = 16u64;
    while s.step_transitions(now) {
        now += 16;
        assert!(now < 5_000);
    }
    assert!((preview(&s).2 - 1.0).abs() < 1e-9);

    // Reversing against a large zoom-in backlog pivots immediately downward.
    s.set_now_ms(now);
    for _ in 0..8 {
        s.wheel(40.0, 40.0, 0.0, -48.0, Modifiers::default());
    }
    let scale_before_reverse = preview(&s).2;
    now += 16;
    s.set_now_ms(now);
    s.wheel(40.0, 40.0, 0.0, 48.0, Modifiers::default());
    assert!(
        preview(&s).2 < scale_before_reverse,
        "reversing wheel pivots immediately"
    );

    // Reduced motion jumps in one discrete step without animating.
    let mut r = scene("pan;zoom:1..8;wheel:zoom");
    r.set_reduced_motion(true);
    r.set_now_ms(0);
    r.wheel(20.0, 20.0, 0.0, -48.0, Modifiers::default());
    assert!(!r.has_active_transitions());
    assert!((preview(&r).2 - 0.2f64.exp()).abs() < 1e-9);
    let reported = changes(&mut r);
    assert_eq!(
        phases(&reported),
        [ViewportPhase::Begin, ViewportPhase::End]
    );
}

#[test]
fn wheel_zoom_converges_promptly_with_large_projected_world_coordinates() {
    // Projected geographic worlds sit millions of units away from (0, 0);
    // convergence must measure screen-space drift at the visible center,
    // not the world origin.
    let mut s = Scene::new();
    s.create_node(CANVAS, NodeKind::Canvas);
    for (k, v) in [
        ("layout-w", "1000"),
        ("layout-h", "600"),
        ("canvas-world", "12000000,-5500000,5500000,4500000"),
        ("canvas-fit", "contain"),
        ("canvas-y", "up"),
        (
            "canvas-interaction",
            "pan;zoom:1..64;bounds:clamp;wheel:zoom",
        ),
    ] {
        s.set_attr(CANVAS, k, v);
    }
    s.set_root(Some(CANVAS));
    s.layout(1000.0, 600.0, 1.0);
    assert_eq!(
        preview(&s),
        (0.0, 0.0, 1.0),
        "setting canvas-world + bounds:clamp before first layout must preserve Viewport::REST"
    );

    s.set_now_ms(0);
    for i in 0..6u64 {
        s.set_now_ms(i * 16);
        s.wheel(600.0, 350.0, 0.0, -48.0, Modifiers::default());
    }
    let mut now = 80u64;
    while s.step_transitions(now) {
        now += 16;
        assert!(
            now < 450,
            "large-origin wheel zoom must settle promptly (still running at {now}ms)"
        );
    }
    assert!((preview(&s).2 - (6.0 * 0.2f64).exp()).abs() < 1e-6);
}

#[test]
fn keys_zoom_reset_and_pan_a_focused_canvas() {
    let mut s = scene("pan;zoom:0.5..4");
    s.set_focus(Some(CANVAS));
    s.key_down(Key::Character("+".into()), Modifiers::default());
    assert_eq!(preview(&s).2, 1.25);
    s.key_down(Key::Character("0".into()), Modifiers::default());
    assert_eq!(preview(&s), (0.0, 0.0, 1.0));
    let ctrl = Modifiers {
        ctrl: true,
        ..Modifiers::default()
    };
    s.key_down(Key::ArrowRight, ctrl);
    assert_eq!(preview(&s), (-64.0, 0.0, 1.0));
    let reported = changes(&mut s);
    assert!(reported.iter().all(|c| c.source == GestureSource::Keyboard));
}

#[test]
fn a_fling_coasts_until_it_settles_unless_motion_is_reduced() {
    let fling = |s: &mut Scene| {
        s.set_now_ms(0);
        s.pointer_down(10.0, 50.0, PointerButton::Primary);
        for i in 1..=4u8 {
            s.set_now_ms(u64::from(i) * 10);
            s.pointer_move(10.0 + f32::from(i) * 3.0, 50.0, PointerButton::Primary);
        }
        s.set_now_ms(45);
        s.pointer_up(22.0, 50.0, PointerButton::Primary);
    };
    let mut s = scene("pan;inertia");
    fling(&mut s);
    assert!(s.has_active_transitions(), "the coast runs");
    let mut now = 45;
    while s.step_transitions(now) {
        now += 16;
        assert!(now < 10_000);
    }
    assert!(preview(&s).0 > 30.0, "the coast carried on");
    let reported = changes(&mut s);
    let end = reported.last().unwrap();
    assert_eq!(end.phase, ViewportPhase::End);
    assert!(end.momentum);

    let mut s = scene("pan;inertia");
    s.set_reduced_motion(true);
    fling(&mut s);
    assert!(!s.has_active_transitions(), "no coast under reduced motion");
    assert_eq!(preview(&s).0, 12.0);
}

#[test]
fn bounds_clamp_keeps_the_world_in_view() {
    let mut s = scene("pan;bounds:clamp");
    s.pointer_down(10.0, 50.0, PointerButton::Primary);
    s.pointer_move(90.0, 50.0, PointerButton::Primary);
    assert_eq!(
        preview(&s),
        (0.0, 0.0, 1.0),
        "the world already fills the box"
    );
}

#[test]
fn bounds_clamp_before_first_layout_preserves_rest_for_negative_y_up_world() {
    let mut s = Scene::new();
    s.create_node(CANVAS, NodeKind::Canvas);
    for (k, v) in [
        ("layout-w", "1080"),
        ("layout-h", "821"),
        ("canvas-world", "-2064157.6,-5306986.4,4771620.4,4488377.4"),
        ("canvas-fit", "contain"),
        ("canvas-y", "up"),
        (
            "canvas-interaction",
            "pan;bounds:clamp;zoom:1..256;wheel:zoom;inertia",
        ),
    ] {
        s.set_attr(CANVAS, k, v);
    }
    s.set_root(Some(CANVAS));
    // Before layout runs, content_rect is empty — rest viewport must not drift.
    assert_eq!(preview(&s), (0.0, 0.0, 1.0));
    s.layout(1080.0, 821.0, 1.0);
    assert_eq!(preview(&s), (0.0, 0.0, 1.0));

    let xf = s.node(CANVAS).unwrap().canvas_transform();
    let top_world = xf.world_to_dip * kurbo::Point::new(0.0, -818_609.0);
    let bottom_world = xf.world_to_dip * kurbo::Point::new(0.0, -5_306_986.4);
    let north_pt = xf.world_to_dip * kurbo::Point::new(1_176_309.0, -1_171_999.0);
    let south_pt = xf.world_to_dip * kurbo::Point::new(1_287_504.0, -4_763_684.0);
    assert!(
        top_world.y.abs() < 1e-3,
        "top edge at y=0, got {}",
        top_world.y
    );
    assert!(
        (bottom_world.y - 821.0).abs() < 1e-3,
        "bottom edge at y=821, got {}",
        bottom_world.y
    );
    // North point (~7.9% down) and south point (~87.9% down) both sit well inside 0..821.
    assert!(
        (north_pt.y / 821.0 - 0.0787).abs() < 0.005,
        "north point ratio {}",
        north_pt.y / 821.0
    );
    assert!(
        (south_pt.y / 821.0 - 0.879).abs() < 0.005,
        "south point ratio {}",
        south_pt.y / 821.0
    );
}
