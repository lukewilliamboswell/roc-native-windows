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
    s.wheel(20.0, 20.0, 0.0, -48.0, Modifiers::default());
    assert_eq!(preview(&s), (0.0, 0.0, 1.0));
    s.wheel(20.0, 20.0, 0.0, -48.0, ctrl);
    let (tx, ty, scale) = preview(&s);
    assert!((scale - 0.2f64.exp()).abs() < 1e-9);
    // The point under the pointer stays put.
    assert!((20.0 * scale + tx - 20.0).abs() < 1e-9);
    assert!((20.0 * scale + ty - 20.0).abs() < 1e-9);
    let reported = changes(&mut s);
    assert_eq!(
        phases(&reported),
        [ViewportPhase::Begin, ViewportPhase::End]
    );
    assert_eq!(reported[1].source, GestureSource::Wheel);
    for _ in 0..10 {
        s.wheel(20.0, 20.0, 0.0, -48.0, ctrl);
    }
    assert_eq!(preview(&s).2, 2.0, "clamped to zoom:1..2");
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
