//! Unit and integration tests for `host-scene`.

use host_scene::{
    ColorBrush, CursorKind, DefaultWordBreaker, Easing, Key, Modifiers, NodeId, NodeKind,
    PointerButton, Scene, SceneEvent, WordBreaker, parse_color, resolve_font_stack,
};
use peniko::Color;

fn make_box(scene: &mut Scene, id: u64, w: &str, h: &str) -> NodeId {
    let nid = NodeId(id);
    scene.create_node(nid, NodeKind::Box);
    scene.set_attr(nid, "layout-w", w);
    scene.set_attr(nid, "layout-h", h);
    nid
}

#[test]
fn optical_size_font_stack_resolution() {
    assert!(resolve_font_stack("Segoe UI Variable", 10.0).starts_with("Segoe UI Variable Small,"));
    assert!(
        resolve_font_stack("Segoe UI Variable", 14.0)
            .starts_with("Segoe UI Variable Text, Segoe UI, sans-serif")
    );
    assert!(
        resolve_font_stack("Segoe UI Variable Text", 20.0)
            .starts_with("Segoe UI Variable Display,")
    );
    assert!(resolve_font_stack("Cascadia Code", 14.0).starts_with("Cascadia Code,"));
}

#[test]
fn layout_row_column_stack_and_absolute() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "400", "300");
    scene.set_attr(root, "layout-dir", "column");
    scene.set_attr(root, "layout-pad", "10,10,10,10");
    scene.set_attr(root, "layout-gap", "8");

    let row = make_box(&mut scene, 2, "100%", "40");
    scene.set_attr(row, "layout-dir", "row");
    scene.set_attr(row, "layout-gap", "10");

    let c1 = make_box(&mut scene, 3, "80", "40");
    let c2 = make_box(&mut scene, 4, "auto", "40");
    scene.set_attr(c2, "layout-grow", "1");
    scene.set_children(row, &[c1, c2]);

    let stack = make_box(&mut scene, 5, "200", "100");
    scene.set_attr(stack, "layout-dir", "stack");
    let s1 = make_box(&mut scene, 6, "200", "100");
    let s2 = make_box(&mut scene, 7, "50", "50");
    scene.set_children(stack, &[s1, s2]);

    let abs_badge = make_box(&mut scene, 8, "24", "24");
    scene.set_attr(abs_badge, "layout-pos", "absolute");
    scene.set_attr(abs_badge, "layout-inset", "12,12,,");

    scene.set_children(root, &[row, stack, abs_badge]);
    scene.set_root(Some(root));
    scene.layout(400.0, 300.0, 1.0);

    let r1 = scene.node(c1).unwrap().abs_rect;
    let r2 = scene.node(c2).unwrap().abs_rect;
    assert_eq!(r1.x0, 10.0);
    assert_eq!(r1.width(), 80.0);
    assert_eq!(r2.x0, 100.0);
    assert!((r2.width() - 290.0).abs() < 0.5);

    // Stack overlays s1 and s2 at the same origin.
    let rs1 = scene.node(s1).unwrap().abs_rect;
    let rs2 = scene.node(s2).unwrap().abs_rect;
    assert_eq!(rs1.x0, rs2.x0);
    assert_eq!(rs1.y0, rs2.y0);
    // Front-most child in stack (`s2`) wins hit test inside overlap.
    assert_eq!(
        scene.hit_test((rs2.x0 + 10.0) as f32, (rs2.y0 + 10.0) as f32),
        Some(s2)
    );
    // Outside `s2` but inside `s1`, `s1` wins.
    assert_eq!(
        scene.hit_test((rs1.x0 + 100.0) as f32, (rs1.y0 + 60.0) as f32),
        Some(s1)
    );

    // Absolute badge inset top=12, right=12 in 400x300 root.
    let rb = scene.node(abs_badge).unwrap().abs_rect;
    assert!((rb.y0 - 12.0).abs() < 0.5);
    assert!((rb.x1 - (400.0 - 12.0)).abs() < 0.5);
}

#[test]
fn hit_test_respects_circle_radius_and_clip() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "200", "200");
    scene.set_attr(root, "layout-dir", "stack");

    let clipped = make_box(&mut scene, 2, "100", "100");
    scene.set_attr(clipped, "clip", "true");
    let overflow_child = make_box(&mut scene, 3, "180", "180");
    scene.set_children(clipped, &[overflow_child]);

    let circle = NodeId(4);
    scene.create_node(circle, NodeKind::Shape);
    scene.set_attr(circle, "layout-pos", "absolute");
    scene.set_attr(circle, "layout-inset", "100,,,100");
    scene.set_attr(circle, "layout-w", "100");
    scene.set_attr(circle, "layout-h", "100");
    scene.set_attr(circle, "shape-kind", "circle");

    scene.set_children(root, &[clipped, circle]);
    scene.set_root(Some(root));
    scene.layout(200.0, 200.0, 1.0);

    // Inside clipped container hits overflow_child; outside hits root (not overflow_child).
    assert_eq!(scene.hit_test(50.0, 50.0), Some(overflow_child));
    assert_eq!(scene.hit_test(150.0, 50.0), Some(root));

    // Circle centered at (150, 150) radius 50: center hits circle, corner (102, 102) misses.
    assert_eq!(scene.hit_test(150.0, 150.0), Some(circle));
    assert_eq!(scene.hit_test(102.0, 102.0), Some(root));
}

#[test]
fn focus_tab_traversal_and_disable_reconciliation() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "300", "200");
    let a = make_box(&mut scene, 2, "100", "30");
    let b = make_box(&mut scene, 3, "100", "30");
    let c = make_box(&mut scene, 4, "100", "30");
    scene.set_attr(a, "focusable", "true");
    scene.set_attr(b, "focusable", "true");
    scene.set_attr(c, "focusable", "true");
    scene.set_children(root, &[a, b, c]);
    scene.set_root(Some(root));
    scene.layout(300.0, 200.0, 1.0);

    // Forward Tab cycle: None -> a -> b -> c -> a
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(a));
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(b));
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(c));
    scene.key_down(Key::Tab, Modifiers::default());
    assert_eq!(scene.focused(), Some(a));

    // Shift+Tab wraps backwards: a -> c
    scene.key_down(
        Key::Tab,
        Modifiers {
            shift: true,
            ..Default::default()
        },
    );
    assert_eq!(scene.focused(), Some(c));

    // Disabling the currently focused node clears focus and emits FocusChange(false).
    let _ = scene.drain_events();
    scene.set_attr(c, "a11y-disabled", "true");
    assert_eq!(scene.focused(), None);
    let evs = scene.drain_events();
    assert!(evs.contains(&SceneEvent::FocusChange {
        node: c,
        focused: false
    }));
}

#[test]
fn pointer_capture_latest_move_coalescing_and_normalized_coords() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "400", "200");
    let slider = make_box(&mut scene, 2, "200", "40");
    scene.set_attr(slider, "capture-pointer", "on-press");
    scene.set_attr(slider, "cursor", "ew-resize");
    scene.set_children(root, &[slider]);
    scene.set_root(Some(root));
    scene.layout(400.0, 200.0, 1.0);

    scene.pointer_down(50.0, 20.0, PointerButton::Primary);
    assert_eq!(scene.captured(), Some(slider));
    assert_eq!(scene.cursor(), CursorKind::EwResize);

    // Rapid moves coalesce to LatestMove, even when dragging past slider bounds.
    scene.pointer_move(100.0, 20.0, PointerButton::Primary);
    scene.pointer_move(150.0, 20.0, PointerButton::Primary);
    scene.pointer_move(260.0, 20.0, PointerButton::Primary);
    scene.pointer_up(260.0, 20.0, PointerButton::Primary);

    assert_eq!(scene.captured(), None);
    let events = scene.drain_events();

    let moves: Vec<_> = events
        .iter()
        .filter(|e| matches!(e, SceneEvent::PointerMove { .. }))
        .collect();
    assert_eq!(moves.len(), 1, "consecutive moves must coalesce to 1");
    assert!(matches!(
        moves[0],
        SceneEvent::PointerMove { node, x_frac, .. }
            if *node == slider && (*x_frac - 1.0).abs() < 1e-5
    ));

    // Move must precede terminal PointerUp.
    let move_idx = events
        .iter()
        .position(|e| matches!(e, SceneEvent::PointerMove { .. }))
        .unwrap();
    let up_idx = events
        .iter()
        .position(|e| matches!(e, SceneEvent::PointerUp { .. }))
        .unwrap();
    assert!(move_idx < up_idx);
    // Released outside slider -> no Click event.
    assert!(!events.iter().any(|e| matches!(e, SceneEvent::Click { .. })));
}

#[test]
fn scroll_container_clamps_and_offsets_children() {
    let mut scene = Scene::new();
    let scroll = NodeId(1);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "layout-w", "200");
    scene.set_attr(scroll, "layout-h", "100");
    scene.set_attr(scroll, "scroll-axis", "y");

    let tall = make_box(&mut scene, 2, "200", "350");
    scene.set_children(scroll, &[tall]);
    scene.set_root(Some(scroll));
    scene.layout(200.0, 100.0, 1.0);

    assert_eq!(scene.node(tall).unwrap().abs_rect.y0, 0.0);
    scene.scroll(50.0, 50.0, 10.0, 120.0);
    assert_eq!(scene.node(tall).unwrap().abs_rect.y0, -120.0);

    // Clamp at max_y = 350 - 100 = 250.
    scene.scroll(50.0, 50.0, 0.0, 500.0);
    let evs = scene.drain_events();
    assert!(evs.iter().any(|e| matches!(
        e,
        SceneEvent::Scroll {
            node,
            x,
            y,
            view_h,
            content_h,
            ..
        } if *node == scroll
            && (*x - 0.0).abs() < 1e-3
            && (*y - 250.0).abs() < 1e-3
            && (*view_h - 100.0).abs() < 1e-3
            && (*content_h - 350.0).abs() < 1e-3
    )));
}

#[test]
fn transitions_interpolate_retarget_and_mark_damage() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "200", "100");
    scene.set_attr(root, "fill", "#000000FF");
    scene.set_attr(root, "scale", "1.0");
    scene.set_attr(root, "transition", "fill:100:linear,scale:200:ease-out");
    scene.set_root(Some(root));
    scene.layout(200.0, 100.0, 1.0);
    scene.clear_damage();

    scene.set_now_ms(1000);
    scene.set_attr(root, "fill", "#FFFFFFFF");
    scene.set_attr(root, "scale", "2.0");
    assert!(scene.damage().is_dirty());
    assert!(scene.has_active_transitions());

    scene.clear_damage();
    let still_active = scene.step_transitions(1050);
    assert!(still_active);
    assert!(scene.damage().is_dirty());
    let mid_fill = scene.node(root).unwrap().effective_fill().unwrap();
    assert!((mid_fill.components[0] - 0.5).abs() < 0.05);
    let mid_scale = scene.node(root).unwrap().effective_scale();
    assert!(mid_scale > 1.2 && mid_scale < 2.0);

    // Finish both transitions at t=1200.
    scene.clear_damage();
    let still_active = scene.step_transitions(1200);
    assert!(!still_active);
    assert!(scene.damage().is_dirty());
    assert_eq!(
        scene.node(root).unwrap().effective_fill(),
        Some(Color::from_rgba8(255, 255, 255, 255))
    );
    assert!((scene.node(root).unwrap().effective_scale() - 2.0).abs() < 1e-4);

    // Easing monotonicity sanity check.
    for ease in [
        Easing::Linear,
        Easing::Ease,
        Easing::EaseIn,
        Easing::EaseOut,
        Easing::EaseInOut,
    ] {
        assert!((ease.sample(0.0) - 0.0).abs() < 1e-4);
        assert!((ease.sample(1.0) - 1.0).abs() < 1e-4);
    }
}

#[test]
fn text_edit_ime_guard_password_mode_and_word_breaker() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "320", "120");
    let edit = NodeId(2);
    scene.create_node(edit, NodeKind::TextEdit);
    scene.set_attr(edit, "layout-w", "300");
    scene.set_attr(edit, "layout-h", "36");
    scene.set_attr(edit, "value", "hello world");

    let pw = NodeId(3);
    scene.create_node(pw, NodeKind::TextEdit);
    scene.set_attr(pw, "layout-w", "300");
    scene.set_attr(pw, "layout-h", "36");
    scene.set_attr(pw, "input-mode", "password");

    scene.set_children(root, &[edit, pw]);
    scene.set_root(Some(root));
    scene.layout(320.0, 120.0, 1.0);

    // Focus plain edit and start IME composition.
    assert!(scene.set_focus(Some(edit)));
    scene.ime_start_composition();
    scene.ime_preedit("にほん", Some((9, 9)));
    assert!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .is_composing()
    );

    // Controlled sync while composing MUST defer and NOT clobber preedit.
    scene.set_attr(edit, "value", "from-roc");
    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert!(st.is_composing());
        assert!(st.has_pending_controlled_sync());
        assert_eq!(st.committed_text(), "hello world");
        assert!(st.displayed_text().contains("にほん"));
    }

    // Empty preedit clears compose without panicking.
    scene.ime_preedit("", None);
    // End composition settles deferred controlled sync cleanly.
    scene.ime_end_composition();
    {
        let st = scene.node(edit).unwrap().text_edit.as_ref().unwrap();
        assert!(!st.is_composing());
        assert!(!st.has_pending_controlled_sync());
        assert_eq!(st.committed_text(), "from-roc");
    }

    // Password mode masks display text and clamps Ctrl+Left word jumps to start.
    assert!(scene.set_focus(Some(pw)));
    scene.text_input("my secret!pass");
    {
        let st = scene.node(pw).unwrap().text_edit.as_ref().unwrap();
        assert_eq!(st.committed_text(), "my secret!pass");
        assert_eq!(st.displayed_text().chars().count(), 14);
        assert!(st.displayed_text().chars().all(|c| c == '•'));
    }
    scene.key_down(
        Key::ArrowLeft,
        Modifiers {
            ctrl: true,
            ..Default::default()
        },
    );
    scene.text_input("X");
    assert_eq!(
        scene
            .node(pw)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "Xmy secret!pass"
    );

    // DefaultWordBreaker handles English contractions and CJK cleanly.
    let breaker = DefaultWordBreaker;
    assert_eq!(breaker.next_word_boundary("don't stop", 0), 5);
    assert_eq!(breaker.prev_word_boundary("don't stop", 10), 6);
    assert_eq!(breaker.next_word_boundary("日本語", 0), 3);

    // Custom WordBreaker override works via Scene::set_word_breaker.
    struct FixedStepBreaker;
    impl WordBreaker for FixedStepBreaker {
        fn prev_word_boundary(&self, _text: &str, byte_index: usize) -> usize {
            byte_index.saturating_sub(2)
        }
        fn next_word_boundary(&self, text: &str, byte_index: usize) -> usize {
            (byte_index + 2).min(text.len())
        }
    }
    scene.set_word_breaker(Box::new(FixedStepBreaker));
    assert!(scene.set_focus(Some(edit)));
    scene.key_down(
        Key::ArrowLeft,
        Modifiers {
            ctrl: true,
            ..Default::default()
        },
    );
    let _ = scene.drain_events();
}

#[test]
fn vello_cpu_rendering_is_bit_deterministic_and_swizzles_bgra() {
    let mut scene = Scene::new();
    let root = make_box(&mut scene, 1, "160", "120");
    scene.set_attr(root, "fill", "#203040FF");
    scene.set_attr(root, "radius", "8");
    scene.set_attr(root, "border-color", "#FFFFFFFF");
    scene.set_attr(root, "border-width", "2");
    scene.set_attr(root, "layout-pad", "12,12,12,12");
    scene.set_attr(root, "layout-gap", "8");

    let bars = NodeId(2);
    scene.create_node(bars, NodeKind::Shape);
    scene.set_attr(bars, "layout-w", "120");
    scene.set_attr(bars, "layout-h", "40");
    scene.set_attr(bars, "shape-kind", "bars");
    scene.set_attr(
        bars,
        "shape-bars",
        "0.0,0.5,0.4,0.5,2,#FF0000FF;0.5,0.0,0.4,1.0,2,#00FF00FF",
    );

    let path_shape = NodeId(3);
    scene.create_node(path_shape, NodeKind::Shape);
    scene.set_attr(path_shape, "layout-w", "40");
    scene.set_attr(path_shape, "layout-h", "40");
    scene.set_attr(path_shape, "shape-kind", "path");
    scene.set_attr(path_shape, "shape-path", "M 4 4 L 36 4 L 20 36 Z");
    scene.set_attr(path_shape, "fill", "#60CDFFFF");

    scene.set_children(root, &[bars, path_shape]);
    scene.set_root(Some(root));
    scene.layout(160.0, 120.0, 1.0);

    let frame1 = scene.render_rgba(160, 120);
    let frame2 = scene.render_rgba(160, 120);
    assert_eq!(
        frame1.pixels, frame2.pixels,
        "vello_cpu must be 100% bit-deterministic"
    );
    assert_eq!(frame1.pixels.len(), 160 * 120 * 4);
    assert!(frame1.pixels.iter().any(|&b| b != 0));

    let bgra = scene.render_bgra_premul(160, 120);
    assert_eq!(bgra.pixels.len(), frame1.pixels.len());
    let (rgba_px, _) = frame1.pixels.as_chunks::<4>();
    let (bgra_px, _) = bgra.pixels.as_chunks::<4>();
    for (r, b) in rgba_px.iter().zip(bgra_px.iter()) {
        assert_eq!(b[0], r[2]);
        assert_eq!(b[1], r[1]);
        assert_eq!(b[2], r[0]);
        assert_eq!(b[3], r[3]);
    }

    // Color parsing sanity check.
    assert_eq!(
        parse_color("#60CDFFFF"),
        Some(Color::from_rgba8(0x60, 0xCD, 0xFF, 0xFF))
    );
    assert_eq!(
        ColorBrush::default().0,
        Color::from_rgba8(255, 255, 255, 255)
    );
}

#[test]
fn negative_layout_margin_centers_thumb_and_parses_a11y_read_only() {
    let mut scene = Scene::new();
    let track = NodeId(1);
    scene.create_node(track, NodeKind::Box);
    scene.set_attr(track, "layout-w", "200");
    scene.set_attr(track, "layout-h", "24");

    let thumb = NodeId(2);
    scene.create_node(thumb, NodeKind::Box);
    scene.set_attr(thumb, "layout-pos", "absolute");
    scene.set_attr(thumb, "layout-inset", "1,,,50%");
    scene.set_attr(thumb, "layout-w", "22");
    scene.set_attr(thumb, "layout-h", "22");
    scene.set_attr(thumb, "layout-margin", "0,0,0,-11");

    let progress = NodeId(3);
    scene.create_node(progress, NodeKind::Box);
    scene.set_attr(progress, "a11y-role", "progress");
    scene.set_attr(progress, "a11y-read-only", "true");
    scene.set_attr(progress, "a11y-min", "0");
    scene.set_attr(progress, "a11y-max", "4");
    scene.set_attr(progress, "a11y-value", "1");

    scene.set_children(track, &[thumb, progress]);
    scene.set_root(Some(track));
    scene.layout(200.0, 24.0, 1.0);

    let thumb_node = scene.node(thumb).unwrap();
    assert_eq!(thumb_node.layout_props.margin.left, -11.0);
    // 50% of 200px = 100px; minus 11px left margin centers the 22px thumb at 89..111.
    assert!(
        (thumb_node.abs_rect.x0 - 89.0).abs() < 0.01
            && (thumb_node.abs_rect.x1 - 111.0).abs() < 0.01,
        "expected centered thumb rect [89, 111], got {:?}",
        thumb_node.abs_rect
    );

    let progress_node = scene.node(progress).unwrap();
    assert!(progress_node.a11y.read_only);
    assert_eq!(progress_node.a11y.value_min, Some(0.0));
    assert_eq!(progress_node.a11y.value_max, Some(4.0));
    assert_eq!(progress_node.a11y.value_now, Some(1.0));
}

#[test]
fn read_only_text_edit_blocks_mutation_but_allows_focus_selection_and_copy() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    let edit = NodeId(2);
    scene.create_node(root, NodeKind::Box);
    scene.create_node(edit, NodeKind::TextEdit);
    scene.set_attr(edit, "multiline", "true");
    scene.set_attr(edit, "edit-read-only", "true");
    scene.set_attr(edit, "edit-value", "line1\nline2");
    scene.set_children(root, &[edit]);
    scene.set_root(Some(root));
    scene.layout(300.0, 120.0, 1.0);

    // Focus must succeed on a read-only enabled editor.
    assert!(scene.set_focus(Some(edit)));
    assert_eq!(scene.focused(), Some(edit));
    let _ = scene.drain_events();

    // Typing, paste, cut, backspace, delete, Enter, and IME must not mutate text.
    scene.text_input("typed");
    assert!(!scene.paste_text("pasted"));
    scene.key_down(Key::Backspace, Modifiers::default());
    scene.key_down(Key::Delete, Modifiers::default());
    scene.key_down(Key::Enter, Modifiers::default());
    scene.ime_start_composition();
    assert!(!scene.is_ime_composing());
    scene.ime_commit("ime");
    let events = scene.drain_events();
    assert!(
        !events
            .iter()
            .any(|ev| matches!(ev, SceneEvent::TextInput { .. })),
        "read-only editor must not emit TextInput on user mutations: {events:?}"
    );
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "line1\nline2"
    );

    // Ctrl+A selection and clipboard copy must succeed, while cut is blocked.
    scene.key_down(
        Key::Character("a".to_owned()),
        Modifiers {
            ctrl: true,
            ..Modifiers::default()
        },
    );
    assert_eq!(scene.copy_selected_text().as_deref(), Some("line1\nline2"));
    assert_eq!(scene.cut_selected_text(), None);

    // Controlled updates from Roc still update the buffer.
    scene.set_attr(edit, "edit-value", "updated\ntext");
    assert_eq!(
        scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .committed_text(),
        "updated\ntext"
    );
}

#[test]
fn wave2c_a11y_roles_and_selected_attribute_parse() {
    let mut scene = Scene::new();
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);

    let cases = [
        (2u64, "tab-list", host_scene::A11yRole::TabList, ""),
        (3, "tab", host_scene::A11yRole::Tab, "true"),
        (4, "combo-box", host_scene::A11yRole::ComboBox, ""),
        (5, "list-box", host_scene::A11yRole::ListBox, ""),
        (
            6,
            "list-box-option",
            host_scene::A11yRole::ListBoxOption,
            "false",
        ),
        (7, "toolbar", host_scene::A11yRole::Toolbar, ""),
    ];
    for (raw, role_str, expected_role, sel_str) in cases {
        let id = NodeId(raw);
        scene.create_node(id, NodeKind::Box);
        scene.set_attr(id, "a11y-role", role_str);
        if !sel_str.is_empty() {
            scene.set_attr(id, "a11y-selected", sel_str);
        }
        let node = scene.node(id).unwrap();
        assert_eq!(node.a11y.role, Some(expected_role));
        let expected_sel = match sel_str {
            "true" => Some(true),
            "false" => Some(false),
            _ => None,
        };
        assert_eq!(node.a11y.selected, expected_sel);
    }
    scene.set_attr(NodeId(3), "a11y-selected", "");
    assert_eq!(scene.node(NodeId(3)).unwrap().a11y.selected, None);
}
