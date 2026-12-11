//! Unit and property-based tests for `host-scene` composable in-scene
//! drag-and-drop (`Idle -> Pending -> Dragging -> Idle`), channel & cycle safety,
//! discrete `drag-over` deduplication, edge auto-scroll, ghost rendering, and
//! `invDragDropSafety` (`models/scene_dnd.qnt`).

use std::collections::BTreeSet;

use host_scene::{
    DragState, DropPlacement, Key, Modifiers, NodeId, NodeKind, PointerButton, Scene, SceneEvent,
};
use proptest::prelude::*;

fn build_dnd_list_scene() -> (Scene, NodeId, Vec<NodeId>) {
    let mut scene = Scene::new();
    let scroll = NodeId(1);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "layout-w", "240");
    scene.set_attr(scroll, "layout-h", "200");
    scene.set_attr(scroll, "scroll-axis", "y");
    scene.set_attr(scroll, "scrollbar-mode", "hidden");

    let mut rows = Vec::new();
    for i in 0..8u64 {
        let id = NodeId(10 + i);
        let key = format!("row-{i}");
        scene.create_node(id, NodeKind::Box);
        scene.set_attr(id, "layout-w", "240");
        scene.set_attr(id, "layout-h", "40");
        scene.set_attr(id, "drag-source", &key);
        scene.set_attr(id, "drag-channel", "rows");
        scene.set_attr(id, "drag-threshold", "4");
        scene.set_attr(id, "drag-ghost", "clone");
        scene.set_attr(id, "drop-zone", &key);
        scene.set_attr(id, "drop-accepts", "rows");
        scene.set_attr(id, "drop-modes", "before,after,inside");
        scene.set_attr(id, "drop-axis", "y");
        rows.push(id);
    }
    scene.set_children(scroll, &rows);
    scene.set_root(Some(scroll));
    scene.layout(240.0, 200.0, 1.0);
    (scene, scroll, rows)
}

#[test]
fn sub_threshold_press_preserves_normal_click_without_drag() {
    let (mut scene, _, rows) = build_dnd_list_scene();
    scene.pointer_down(120.0, 20.0, PointerButton::Primary);
    scene.pointer_move(122.0, 21.0, PointerButton::Primary); // hypot = 2.23 < 4.0
    scene.pointer_up(122.0, 21.0, PointerButton::Primary);
    let evs = scene.drain_events();
    assert!(
        evs.iter()
            .any(|e| matches!(e, SceneEvent::Click { node } if *node == rows[0]))
    );
    assert!(!evs.iter().any(|e| matches!(
        e,
        SceneEvent::DragStart { .. }
            | SceneEvent::DragOver { .. }
            | SceneEvent::Drop { .. }
            | SceneEvent::DragEnd { .. }
    )));
    assert_eq!(*scene.drag_state(), DragState::Idle);
}

#[test]
fn discrete_drag_over_dedup_cycle_safety_channel_filter_and_escape_cancel() {
    let (mut scene, _, rows) = build_dnd_list_scene();
    // Add a nested drop-zone child inside row 0 to test cycle safety.
    let child_drop = NodeId(99);
    scene.create_node(child_drop, NodeKind::Box);
    scene.set_attr(child_drop, "layout-w", "200");
    scene.set_attr(child_drop, "layout-h", "20");
    scene.set_attr(child_drop, "drop-zone", "child-of-0");
    scene.set_attr(child_drop, "drop-accepts", "rows");
    scene.set_children(rows[0], &[child_drop]);
    // Set row 3 to accept only a different channel.
    scene.set_attr(rows[3], "drop-accepts", "other-channel");
    scene.layout(240.0, 200.0, 1.0);
    let _ = scene.drain_events();

    // Press row 0 and cross threshold while still over row 0 / child_drop -> self/subtree ignored!
    scene.pointer_down(120.0, 10.0, PointerButton::Primary);
    scene.pointer_move(130.0, 10.0, PointerButton::Primary);
    let evs = scene.drain_events();
    assert!(evs.iter().any(|e| matches!(
        e,
        SceneEvent::DragStart { node, source_key, channel }
            if *node == rows[0] && source_key == "row-0" && channel == "rows"
    )));
    assert!(
        !evs.iter().any(|e| matches!(e, SceneEvent::DragOver { .. })),
        "dragging over source or source's child must NOT emit DragOver"
    );

    // Move into row 1's Before band (y in [40, 50]) multiple times -> exactly ONE DragOver!
    scene.pointer_move(120.0, 42.0, PointerButton::Primary);
    scene.pointer_move(121.0, 44.0, PointerButton::Primary);
    scene.pointer_move(122.0, 46.0, PointerButton::Primary);
    let over_evs: Vec<_> = scene
        .drain_events()
        .into_iter()
        .filter(|e| matches!(e, SceneEvent::DragOver { .. }))
        .collect();
    assert_eq!(over_evs.len(), 1);
    assert!(matches!(
        &over_evs[0],
        SceneEvent::DragOver {
            target_key,
            placement: DropPlacement::Before,
            ..
        } if target_key == "row-1"
    ));

    // Move into row 3 (mismatched channel) -> no DragOver emitted!
    scene.pointer_move(120.0, 140.0, PointerButton::Primary);
    let bad_channel_evs: Vec<_> = scene
        .drain_events()
        .into_iter()
        .filter(|e| matches!(e, SceneEvent::DragOver { .. }))
        .collect();
    assert!(bad_channel_evs.is_empty());

    // Render active drag overlay (indicator + clone ghost) cleanly.
    scene.pointer_move(120.0, 60.0, PointerButton::Primary); // Inside row-1
    let frame = scene.render_rgba(240, 200);
    assert_eq!(frame.pixels.len(), 240 * 200 * 4);

    // Escape cancels cleanly with DragEnd(accepted=false) and releases capture.
    scene.key_down(Key::Escape, Modifiers::default());
    let cancel_evs = scene.drain_events();
    assert!(cancel_evs.iter().any(|e| matches!(
        e,
        SceneEvent::DragEnd {
            source_key,
            accepted: false,
            ..
        } if source_key == "row-0"
    )));
    assert_eq!(*scene.drag_state(), DragState::Idle);
    assert_eq!(scene.captured(), None);
}

#[test]
fn edge_auto_scroll_during_drag_advances_scroll_offset() {
    let (mut scene, scroll, _) = build_dnd_list_scene();
    scene.set_now_ms(0);
    scene.pointer_down(120.0, 20.0, PointerButton::Primary);
    // Drag near the bottom edge (y = 190, within 36 DIP of 200).
    scene.pointer_move(120.0, 190.0, PointerButton::Primary);
    assert!(matches!(scene.drag_state(), DragState::Dragging { .. }));

    // Step transitions forward; auto-scroll should advance scroll_y smoothly.
    assert!(scene.step_transitions(50));
    assert!(scene.step_transitions(100));
    let scrolled = scene.node(scroll).unwrap().scroll_y;
    assert!(
        scrolled > 10.0,
        "edge auto-scroll within 36 DIP of bottom edge must scroll down, got {scrolled}"
    );
    scene.cancel_drag();
}

#[derive(Clone, Debug)]
enum DndOp {
    Down(f32, f32),
    Move(f32, f32),
    Up(f32, f32),
    Escape,
    CancelCapture,
    Step(u64),
}

fn dnd_op_strategy() -> impl Strategy<Value = DndOp> {
    prop_oneof![
        (10.0_f32..230.0, 5.0_f32..195.0).prop_map(|(x, y)| DndOp::Down(x, y)),
        (10.0_f32..230.0, 5.0_f32..195.0).prop_map(|(x, y)| DndOp::Move(x, y)),
        (10.0_f32..230.0, 5.0_f32..195.0).prop_map(|(x, y)| DndOp::Up(x, y)),
        Just(DndOp::Escape),
        Just(DndOp::CancelCapture),
        (16_u64..=80).prop_map(DndOp::Step),
    ]
}

fn apply_reorder(keys: &mut Vec<String>, src: &str, dst: &str, placement: DropPlacement) {
    let Some(src_idx) = keys.iter().position(|k| k == src) else {
        return;
    };
    let item = keys.remove(src_idx);
    let Some(dst_idx) = keys.iter().position(|k| k == dst) else {
        keys.insert(src_idx.min(keys.len()), item);
        return;
    };
    let insert_at = match placement {
        DropPlacement::Before => dst_idx,
        DropPlacement::After | DropPlacement::Inside => dst_idx + 1,
    };
    keys.insert(insert_at, item);
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn drag_drop_model_preserves_inv_drag_drop_safety(
        ops in prop::collection::vec(dnd_op_strategy(), 1..50),
    ) {
        let (mut scene, _, rows) = build_dnd_list_scene();
        let initial_keys: Vec<String> = (0..rows.len()).map(|i| format!("row-{i}")).collect();
        let expected_set: BTreeSet<String> = initial_keys.iter().cloned().collect();
        let mut ordered_keys = initial_keys;

        let mut now_ms = 0_u64;
        let mut active_drag = false;
        let mut starts = 0_u64;
        let mut ends = 0_u64;

        for op in ops {
            match op {
                DndOp::Down(x, y) => scene.pointer_down(x, y, PointerButton::Primary),
                DndOp::Move(x, y) => scene.pointer_move(x, y, PointerButton::Primary),
                DndOp::Up(x, y) => scene.pointer_up(x, y, PointerButton::Primary),
                DndOp::Escape => scene.key_down(Key::Escape, Modifiers::default()),
                DndOp::CancelCapture => scene.cancel_capture(),
                DndOp::Step(dt) => {
                    now_ms += dt;
                    let _ = scene.step_transitions(now_ms);
                }
            }

            for ev in scene.drain_events() {
                match ev {
                    SceneEvent::DragStart { .. } => {
                        prop_assert!(!active_drag, "nested DragStart without DragEnd");
                        active_drag = true;
                        starts += 1;
                    }
                    SceneEvent::DragOver {
                        source_key,
                        target_key,
                        channel,
                        ..
                    } => {
                        prop_assert!(active_drag, "DragOver without active DragStart");
                        prop_assert_ne!(source_key, target_key, "DragOver on self");
                        prop_assert_eq!(channel, "rows");
                    }
                    SceneEvent::Drop {
                        source_key,
                        target_key,
                        channel,
                        placement,
                        ..
                    } => {
                        prop_assert!(active_drag, "Drop without preceding DragStart");
                        prop_assert_ne!(source_key.as_str(), target_key.as_str(), "Drop on self");
                        prop_assert_eq!(channel, "rows");
                        apply_reorder(&mut ordered_keys, &source_key, &target_key, placement);
                    }
                    SceneEvent::DragEnd { .. } => {
                        prop_assert!(active_drag, "DragEnd without preceding DragStart");
                        active_drag = false;
                        ends += 1;
                    }
                    _ => {}
                }
            }

            // Capture invariant: Dragging implies pointer captured; Idle implies no drag capture.
            match scene.drag_state() {
                DragState::Dragging { source_node, .. } => {
                    prop_assert_eq!(scene.captured(), Some(*source_node));
                    prop_assert!(active_drag);
                }
                DragState::Idle => {
                    prop_assert!(!active_drag);
                    prop_assert_eq!(starts, ends);
                }
                DragState::Pending { .. } => {
                    prop_assert!(!active_drag);
                }
            }

            // Permutation invariant on orderedKeys after every step!
            let current_set: BTreeSet<String> = ordered_keys.iter().cloned().collect();
            prop_assert_eq!(ordered_keys.len(), expected_set.len());
            prop_assert_eq!(current_set, expected_set.clone());
        }
    }
}
