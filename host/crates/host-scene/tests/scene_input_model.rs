//! Property-based state-machine tests mirroring `models/scene_input.qnt`.
//!
//! Drives `host_scene::Scene` with randomized sequences of the Quint model's
//! actions and asserts every safety invariant (`invCaptureNeverStuck`,
//! `invCaptureTerminalProtocol`, `invFocusValid`, `invImeCompositionSafe`,
//! `invTransitionAndDamageValid`) after every step.

use host_scene::{Key, Modifiers, NodeId, NodeKind, PointerButton, Scene, SceneEvent};
use proptest::prelude::*;

const ROOT: NodeId = NodeId(0);
const BTN1: NodeId = NodeId(1);
const BTN2: NodeId = NodeId(2);
const EDIT3: NodeId = NodeId(3);

#[derive(Clone, Debug)]
enum ModelAction {
    PointerDown(u64),
    PointerMove(u64),
    PointerUp,
    CancelCapture,
    SetInputGate { active: bool, blocked: bool },
    FocusNext,
    ToggleLive(u64),
    ToggleEnabled(u64),
    SetMaxLength(Option<u32>),
    UserInsertText(u8),
    ImeStartOrPreedit(bool),
    SyncControlledValue(u8),
    SyncControlledSelection(usize, usize),
    ImeCommit(u8),
    ImeEndComposition,
    StartTransition { node: u64, color_idx: u8 },
    StepTransitions(u64),
    ClearDamage,
}

fn action_strategy() -> impl Strategy<Value = ModelAction> {
    prop_oneof![
        (1u64..=3).prop_map(ModelAction::PointerDown),
        (1u64..=3).prop_map(ModelAction::PointerMove),
        Just(ModelAction::PointerUp),
        Just(ModelAction::CancelCapture),
        (any::<bool>(), any::<bool>())
            .prop_map(|(active, blocked)| ModelAction::SetInputGate { active, blocked }),
        Just(ModelAction::FocusNext),
        (1u64..=3).prop_map(ModelAction::ToggleLive),
        (1u64..=3).prop_map(ModelAction::ToggleEnabled),
        prop_oneof![Just(None), Just(Some(2)), Just(Some(4))].prop_map(ModelAction::SetMaxLength),
        (0u8..3).prop_map(ModelAction::UserInsertText),
        any::<bool>().prop_map(ModelAction::ImeStartOrPreedit),
        (0u8..3).prop_map(ModelAction::SyncControlledValue),
        (
            prop_oneof![Just(0), Just(2), Just(5)],
            prop_oneof![Just(0), Just(2), Just(5)]
        )
            .prop_map(|(a, f)| ModelAction::SyncControlledSelection(a, f)),
        (0u8..3).prop_map(ModelAction::ImeCommit),
        Just(ModelAction::ImeEndComposition),
        (1u64..=2, 0u8..3)
            .prop_map(|(node, color_idx)| ModelAction::StartTransition { node, color_idx }),
        (1u64..=3).prop_map(ModelAction::StepTransitions),
        Just(ModelAction::ClearDamage),
    ]
}

fn node_center(id: u64) -> (f32, f32) {
    match id {
        1 => (50.0, 20.0),
        2 => (50.0, 60.0),
        _ => (50.0, 100.0),
    }
}

fn text_val(idx: u8) -> &'static str {
    match idx {
        0 => "zero",
        1 => "one",
        _ => "two",
    }
}

fn color_val(idx: u8) -> &'static str {
    match idx {
        0 => "#112233FF",
        1 => "#445566FF",
        _ => "#778899FF",
    }
}

fn setup_scene() -> Scene {
    let mut scene = Scene::new();
    scene.create_node(ROOT, NodeKind::Box);
    scene.set_attr(ROOT, "layout-w", "200");
    scene.set_attr(ROOT, "layout-h", "140");
    scene.set_attr(ROOT, "layout-dir", "column");

    for id in [BTN1, BTN2] {
        scene.create_node(id, NodeKind::Box);
        scene.set_attr(id, "layout-w", "100");
        scene.set_attr(id, "layout-h", "40");
        scene.set_attr(id, "focusable", "true");
        scene.set_attr(id, "capture-pointer", "on-press");
        scene.set_attr(id, "fill", color_val(0));
        scene.set_attr(id, "transition", "fill:3:linear");
    }

    scene.create_node(EDIT3, NodeKind::TextEdit);
    scene.set_attr(EDIT3, "layout-w", "100");
    scene.set_attr(EDIT3, "layout-h", "40");
    scene.set_attr(EDIT3, "value", text_val(0));

    scene.set_children(ROOT, &[BTN1, BTN2, EDIT3]);
    scene.set_root(Some(ROOT));
    scene.layout(200.0, 140.0, 1.0);
    let _ = scene.drain_events();
    scene
}

fn assert_invariants(scene: &Scene, live_flags: &[bool; 4], enabled_flags: &[bool; 4]) {
    // invCaptureNeverStuck: captured node must be live, enabled, and input open.
    if let Some(cap) = scene.captured() {
        assert!(scene.input_open(), "capture held while input closed");
        assert!(scene.is_live_in_tree(cap), "capture held on dead node");
        assert!(
            scene.node(cap).is_some_and(|n| n.is_enabled()),
            "capture held on disabled node"
        );
    }

    // invFocusValid: focused node must be live and focus-eligible.
    if let Some(f) = scene.focused() {
        assert!(scene.is_live_in_tree(f), "focus held on dead node");
        assert!(
            scene.node(f).is_some_and(|n| n.is_focus_eligible()),
            "focus held on ineligible node"
        );
    }

    // invImeCompositionSafe & invTextEditBoundsSafe: when not composing, no deferred
    // value or selection sync remains, and selection endpoints always stay clamped.
    if live_flags[3]
        && let Some(edit) = scene.node(EDIT3).and_then(|n| n.text_edit.as_ref())
    {
        if !edit.is_composing() {
            assert!(
                !edit.has_pending_controlled_sync(),
                "stale pending sync after composition ended"
            );
            assert!(
                !edit.has_pending_controlled_selection(),
                "stale pending selection after composition ended"
            );
        }
        let max_chars = edit.displayed_text().chars().count();
        let (a, f) = edit.selection_char_range();
        assert!(
            a <= max_chars && f <= max_chars,
            "selection ({a}, {f}) out of bounds for displayed char len {max_chars}"
        );
    }

    // Sanity check mirror state agrees with scene live/enabled.
    for id in 1usize..=3 {
        assert_eq!(scene.is_live_in_tree(NodeId(id as u64)), live_flags[id]);
        if live_flags[id] {
            assert_eq!(
                scene.node(NodeId(id as u64)).unwrap().is_enabled(),
                enabled_flags[id]
            );
        }
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    #[test]
    fn scene_input_state_machine_preserves_all_quint_invariants(
        actions in prop::collection::vec(action_strategy(), 1..60)
    ) {
        let mut scene = setup_scene();
        let mut live = [true; 4];
        let mut enabled = [true; 4];
        let mut active_capture_open = false;

        for action in actions {
            let had_active_transition = scene.has_active_transitions();
            let was_composing = scene
                .node(EDIT3)
                .and_then(|n| n.text_edit.as_ref())
                .is_some_and(|e| e.is_composing());
            let prev_committed = scene
                .node(EDIT3)
                .and_then(|n| n.text_edit.as_ref())
                .map(|e| e.committed_text());
            let prev_selection = scene
                .node(EDIT3)
                .and_then(|n| n.text_edit.as_ref())
                .map(|e| e.selection_char_range());
            let prev_max_len = scene
                .node(EDIT3)
                .and_then(|n| n.text_edit.as_ref())
                .and_then(|e| e.max_length());

            match action {
                ModelAction::PointerDown(id) => {
                    let (x, y) = node_center(id);
                    scene.pointer_down(x, y, PointerButton::Primary);
                }
                ModelAction::PointerMove(id) => {
                    let (x, y) = node_center(id);
                    scene.pointer_move(x, y, PointerButton::Primary);
                }
                ModelAction::PointerUp => {
                    let (x, y) = node_center(1);
                    scene.pointer_up(x, y, PointerButton::Primary);
                }
                ModelAction::CancelCapture => {
                    scene.cancel_capture();
                }
                ModelAction::SetInputGate { active, blocked } => {
                    scene.set_window_active(active);
                    scene.set_modal_blocked(blocked);
                }
                ModelAction::FocusNext => {
                    scene.key_down(Key::Tab, Modifiers::default());
                }
                ModelAction::ToggleLive(id) => {
                    let nid = NodeId(id);
                    let idx = id as usize;
                    if live[idx] {
                        scene.remove_node(nid);
                        live[idx] = false;
                    } else {
                        if id == 3 {
                            scene.create_node(nid, NodeKind::TextEdit);
                            scene.set_attr(nid, "value", text_val(0));
                        } else {
                            scene.create_node(nid, NodeKind::Box);
                            scene.set_attr(nid, "focusable", "true");
                            scene.set_attr(nid, "capture-pointer", "on-press");
                            scene.set_attr(nid, "fill", color_val(0));
                            scene.set_attr(nid, "transition", "fill:3:linear");
                        }
                        scene.set_attr(nid, "layout-w", "100");
                        scene.set_attr(nid, "layout-h", "40");
                        enabled[idx] = true;
                        live[idx] = true;
                        let children: Vec<NodeId> = (1u64..=3)
                            .filter(|&c| live[c as usize])
                            .map(NodeId)
                            .collect();
                        scene.set_children(ROOT, &children);
                        scene.layout(200.0, 140.0, 1.0);
                    }
                }
                ModelAction::ToggleEnabled(id) => {
                    let idx = id as usize;
                    if live[idx] {
                        enabled[idx] = !enabled[idx];
                        let nid = NodeId(id);
                        scene.set_attr(
                            nid,
                            "a11y-disabled",
                            if enabled[idx] { "false" } else { "true" },
                        );
                    }
                }
                ModelAction::SetMaxLength(cap) => {
                    if live[3] {
                        let val = cap.map_or_else(String::new, |n| n.to_string());
                        scene.set_attr(EDIT3, "max-length", &val);
                    }
                }
                ModelAction::UserInsertText(idx) => {
                    if !was_composing && live[3] && enabled[3] {
                        let snippet = match idx {
                            0 => "a",
                            1 => "é日",
                            _ => "😀bc",
                        };
                        let prev_chars = prev_committed
                            .as_deref()
                            .map_or(0, |s| s.chars().count());
                        scene.text_input(snippet);
                        if let Some(cap) = prev_max_len
                            && prev_chars <= cap as usize
                            && let Some(edit) = scene.node(EDIT3).and_then(|n| n.text_edit.as_ref())
                        {
                            prop_assert!(
                                edit.committed_text().chars().count() <= cap as usize,
                                "user text_input exceeded max_length {cap}: {:?}",
                                edit.committed_text()
                            );
                        }
                    }
                }
                ModelAction::ImeStartOrPreedit(non_empty) => {
                    if scene.focused() == Some(EDIT3) {
                        scene.ime_start_composition();
                        if non_empty {
                            scene.ime_preedit("かなにほんご", Some((15, 15)));
                            // invTextEditBoundsSafe: active IME preedit is NEVER truncated by max-length.
                            if live[3]
                                && enabled[3]
                                && let Some(edit) =
                                    scene.node(EDIT3).and_then(|n| n.text_edit.as_ref())
                            {
                                prop_assert!(
                                    edit.displayed_text().contains("かなにほんご"),
                                    "active IME preedit was truncated: {:?}",
                                    edit.displayed_text()
                                );
                            }
                        } else {
                            scene.ime_preedit("", None);
                        }
                    }
                }
                ModelAction::SyncControlledValue(v) => {
                    scene.set_text(EDIT3, text_val(v));
                    // invImeCompositionSafe: controlled sync MUST NOT clobber committed text while composing.
                    if was_composing
                        && live[3]
                        && let Some(edit) = scene.node(EDIT3).and_then(|n| n.text_edit.as_ref())
                    {
                        prop_assert_eq!(Some(edit.committed_text()), prev_committed);
                        prop_assert!(edit.is_composing());
                    }
                }
                ModelAction::SyncControlledSelection(a, f) => {
                    if live[3] {
                        scene.set_attr(EDIT3, "selection-range", &format!("{a},{f}"));
                        // invImeCompositionSafe: controlled selection MUST NOT clobber active IME.
                        if was_composing
                            && let Some(edit) = scene.node(EDIT3).and_then(|n| n.text_edit.as_ref())
                        {
                            prop_assert!(edit.is_composing());
                            prop_assert!(edit.has_pending_controlled_selection());
                            prop_assert_eq!(Some(edit.selection_char_range()), prev_selection);
                        }
                    }
                }
                ModelAction::ImeCommit(v) => {
                    if was_composing && live[3] && enabled[3] {
                        let prev_chars = prev_committed
                            .as_deref()
                            .map_or(0, |s| s.chars().count());
                        scene.ime_commit(text_val(v));
                        if let Some(cap) = prev_max_len
                            && prev_chars <= cap as usize
                            && let Some(edit) = scene.node(EDIT3).and_then(|n| n.text_edit.as_ref())
                        {
                            prop_assert!(
                                edit.committed_text().chars().count() <= cap as usize,
                                "ime_commit exceeded max_length {cap}: {:?}",
                                edit.committed_text()
                            );
                        }
                    }
                }
                ModelAction::ImeEndComposition => {
                    if was_composing && live[3] {
                        scene.ime_end_composition();
                    }
                }
                ModelAction::StartTransition { node, color_idx } => {
                    if live[node as usize] {
                        scene.set_attr(NodeId(node), "fill", color_val(color_idx));
                    }
                }
                ModelAction::StepTransitions(dt) => {
                    let next_now = scene.now_ms().saturating_add(dt);
                    let _ = scene.step_transitions(next_now);
                    // invTransitionAndDamageValid: stepping an active transition marks damage.
                    if had_active_transition {
                        prop_assert!(scene.damage().is_dirty());
                    }
                }
                ModelAction::ClearDamage => {
                    scene.clear_damage();
                }
            }

            // invCaptureTerminalProtocol & invImeCompositionSafe: track per-press
            // terminal Up / Cancel count and ensure SelectionChange is never emitted while composing.
            let is_composing_now = live[3]
                && scene
                    .node(EDIT3)
                    .and_then(|n| n.text_edit.as_ref())
                    .is_some_and(|e| e.is_composing());
            let events = scene.drain_events();
            for ev in &events {
                match ev {
                    SceneEvent::SelectionChange { node, .. } if *node == EDIT3 => {
                        prop_assert!(
                            !is_composing_now,
                            "SelectionChange emitted while IME composition is active"
                        );
                    }
                    SceneEvent::PointerDown { node, .. }
                        if matches!(*node, BTN1 | BTN2) =>
                    {
                        active_capture_open = scene.captured() == Some(*node);
                    }
                    SceneEvent::PointerCancel { .. } => {
                        prop_assert!(
                            active_capture_open,
                            "duplicate or spurious PointerCancel without open capture"
                        );
                        active_capture_open = false;
                    }
                    SceneEvent::PointerUp { node, .. }
                        if active_capture_open && matches!(*node, BTN1 | BTN2) =>
                    {
                        active_capture_open = false;
                    }
                    _ => {}
                }
            }
            if scene.captured().is_none() {
                active_capture_open = false;
            }

            assert_invariants(&scene, &live, &enabled);
        }
    }
}
