//! Property-based and precision tests for `host-scene` `f64` virtual scroll
//! (`prim-scroll` Virtual Viewport Mode, hysteresis windowing, `scroll_to_index`,
//! smooth scroll transitions, and built-in Fluent 2 scrollbar interaction),
//! mirroring `invVirtualScrollBounds` in `models/scene_collections.qnt`.

use host_scene::{NodeId, NodeKind, PointerButton, Scene, SceneEvent, ScrollAlign, ScrollBehavior};
use proptest::prelude::*;

fn build_virtual_scene(
    total_rows: u64,
    row_h: f64,
    overscan: u32,
    with_chrome: bool,
) -> (Scene, NodeId, Option<NodeId>, Option<NodeId>) {
    let mut scene = Scene::new();
    let scroll = NodeId(1);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "layout-w", "100%");
    scene.set_attr(scroll, "layout-h", "100%");
    scene.set_attr(scroll, "scroll-axis", "both");
    scene.set_attr(scroll, "scrollbar-mode", "gutter");
    scene.set_attr(scroll, "virtual-count", &total_rows.to_string());
    scene.set_attr(scroll, "virtual-row-height", &row_h.to_string());
    scene.set_attr(scroll, "virtual-window-start", "0");
    scene.set_attr(scroll, "virtual-overscan", &overscan.to_string());
    scene.set_attr(scroll, "scroll-target", "main-grid");

    let mut children = Vec::new();
    let header = if with_chrome {
        let h = NodeId(2);
        scene.create_node(h, NodeKind::Box);
        scene.set_attr(h, "layout-w", "600");
        scene.set_attr(h, "layout-h", "36");
        scene.set_attr(h, "layout-sticky", "top");
        children.push(h);
        Some(h)
    } else {
        None
    };

    // Mount an initial slice of rows (matching Engine.table_view_counted).
    let initial_rows = total_rows.min(24) as usize;
    for i in 0..initial_rows {
        let r = NodeId(100 + i as u64);
        scene.create_node(r, NodeKind::Box);
        scene.set_attr(r, "layout-w", "600");
        scene.set_attr(r, "layout-h", &row_h.to_string());
        children.push(r);
    }

    let footer = if with_chrome {
        let f = NodeId(3);
        scene.create_node(f, NodeKind::Box);
        scene.set_attr(f, "layout-w", "600");
        scene.set_attr(f, "layout-h", "32");
        scene.set_attr(f, "layout-sticky", "bottom");
        children.push(f);
        Some(f)
    } else {
        None
    };

    scene.set_children(scroll, &children);
    scene.set_root(Some(scroll));
    (scene, scroll, header, footer)
}

#[test]
fn scrolling_rows_cannot_paint_or_hit_the_frame_around_sticky_headers() {
    for scale in [1.0, 1.25, 2.0] {
        let (mut scene, scroll, header, footer) = build_virtual_scene(24, 30.0, 6, true);
        scene.set_attr(scroll, "border-width", "1");
        scene.set_attr(scroll, "border-color", "#00000020");
        scene.set_attr(scroll, "radius", "6");
        scene.set_attr(header.unwrap(), "fill", "#F9F9F9FF");
        scene.set_attr(footer.unwrap(), "fill", "#F9F9F9FF");
        for id in 100..124 {
            scene.set_attr(NodeId(id), "fill", "#FF0000FF");
        }
        scene.layout(300.0, 200.0, scale);
        let w = (300.0 * scale) as u32;
        let h = (200.0 * scale) as u32;
        let before = scene.render_rgba(w as u16, h as u16);
        scene.scroll_to(scroll, 40.0, 85.5);
        let after = scene.render_rgba(w as u16, h as u16);
        let pixel = |x: u32, y: u32| ((y * w + x) * 4) as usize;
        let row = pixel(w / 2, h / 2);
        assert_eq!(&after.pixels[row..row + 4], &[255, 0, 0, 255]);
        for y in 0..(36.0 * scale) as u32 {
            let p = pixel(w / 2, y);
            assert_eq!(
                &before.pixels[p..p + 4],
                &after.pixels[p..p + 4],
                "header y={y} at {scale}x"
            );
        }
        for (x, y) in [(150.0, 0.5), (0.5, 80.0), (290.0, 80.0), (150.0, 190.0)] {
            assert_eq!(scene.hit_test(x, y), Some(scroll), "frame at ({x},{y})");
        }
        assert_eq!(scene.hit_test(150.0, 3.0), header);
        assert_eq!(scene.hit_test(150.0, 184.0), footer);
    }
}

/// Sync mounted row nodes to match the latest emitted `ViewportWindow` event.
fn apply_window_to_scene(
    scene: &mut Scene,
    scroll: NodeId,
    header: Option<NodeId>,
    footer: Option<NodeId>,
    row_h: f64,
    start: u64,
    count: u64,
) {
    // Remove previous mounted row nodes (>= 100).
    let old_children = scene.node(scroll).unwrap().children.clone();
    for cid in old_children {
        if cid.0 >= 100 {
            scene.remove_node(cid);
        }
    }
    scene.set_attr(scroll, "virtual-window-start", &start.to_string());
    let mut children = Vec::new();
    if let Some(h) = header {
        children.push(h);
    }
    let mounted = count.min(128) as usize;
    for i in 0..mounted {
        let r = NodeId(100 + i as u64);
        scene.create_node(r, NodeKind::Box);
        scene.set_attr(r, "layout-w", "600");
        scene.set_attr(r, "layout-h", &row_h.to_string());
        children.push(r);
    }
    if let Some(f) = footer {
        children.push(f);
    }
    scene.set_children(scroll, &children);
}

#[test]
fn ten_million_rows_exact_f64_sub_row_alignment() {
    let total_rows = 10_000_000_u64;
    let row_h = 32.0_f64;
    let (mut scene, scroll, header, footer) = build_virtual_scene(total_rows, row_h, 6, true);
    scene.layout(800.0, 400.0, 1.0);
    let _ = scene.drain_events();

    // Jump deep into the 10M-row table at a fractional sub-DIP scroll offset.
    // Row 5_000_000 starts at 160_000_000.0; scroll_y = 160_000_005.5 places row 5_000_000 at H_top - 5.5.
    let target_scroll_y = 160_000_005.5_f64;
    scene.scroll_to(scroll, 0.0, target_scroll_y);
    let evs = scene.drain_events();
    let win = evs.iter().find_map(|e| match *e {
        SceneEvent::ViewportWindow {
            start,
            count,
            total,
            scroll_y,
            ..
        } => Some((start, count, total, scroll_y)),
        _ => None,
    });
    let (start, count, total, sy) = win.expect("jump should emit ViewportWindow");
    assert_eq!(total, total_rows);
    assert!((sy - target_scroll_y).abs() < 1e-9);
    assert!(start <= 5_000_000 && 5_000_000 < start + count);

    apply_window_to_scene(&mut scene, scroll, header, footer, row_h, start, count);
    scene.layout(800.0, 400.0, 1.0);

    // Local index of logical row 5_000_000 inside the mounted window:
    let local_idx = 5_000_000 - start;
    let row_node = NodeId(100 + local_idx);
    let row_rect = scene.node(row_node).unwrap().abs_rect;
    let h_top = 36.0_f64;
    let expected_y0 = h_top - 5.5;
    assert!(
        (row_rect.y0 - expected_y0).abs() < 1e-6,
        "expected exact f64 y0 = {expected_y0}, got {}",
        row_rect.y0
    );
    // Sticky header remains pinned at y0 = 0.0 and sticky footer at bottom of viewport (400 - 12 gutter - 32 = 356).
    let header_rect = scene.node(header.unwrap()).unwrap().abs_rect;
    let footer_rect = scene.node(footer.unwrap()).unwrap().abs_rect;
    assert!((header_rect.y0 - 0.0).abs() < 1e-6);
    assert!((footer_rect.y1 - (400.0 - 12.0)).abs() < 1e-6);
}

#[test]
fn sub_row_scroll_inside_hysteresis_emits_zero_viewport_window_events() {
    let total_rows = 100_000_u64;
    let row_h = 32.0_f64;
    let (mut scene, scroll, header, footer) = build_virtual_scene(total_rows, row_h, 6, true);
    scene.layout(800.0, 400.0, 1.0);
    let initial = scene.drain_events();
    let (start, count) = initial
        .iter()
        .find_map(|e| match *e {
            SceneEvent::ViewportWindow { start, count, .. } => Some((start, count)),
            _ => None,
        })
        .expect("initial hydration emits ViewportWindow");
    apply_window_to_scene(&mut scene, scroll, header, footer, row_h, start, count);
    scene.layout(800.0, 400.0, 1.0);
    let _ = scene.drain_events();

    // Scroll in small increments strictly inside the 3-row (96 DIP) hysteresis cushion.
    for step in 1..=8 {
        scene.scroll_to(scroll, 0.0, f64::from(step) * 8.0); // up to 64 DIP (< 96 DIP)
        let evs = scene.drain_events();
        let window_events: Vec<_> = evs
            .into_iter()
            .filter(|e| matches!(e, SceneEvent::ViewportWindow { .. }))
            .collect();
        assert!(
            window_events.is_empty(),
            "step {step} ({} DIP) must emit 0 ViewportWindow events inside hysteresis, got {window_events:?}",
            step * 8
        );
    }

    // Crossing past trigger_margin (3 rows = 96 DIP) emits exactly one ViewportWindow shift.
    scene.scroll_to(scroll, 0.0, 112.0);
    let shifted: Vec<_> = scene
        .drain_events()
        .into_iter()
        .filter(|e| matches!(e, SceneEvent::ViewportWindow { .. }))
        .collect();
    assert_eq!(shifted.len(), 1);
}

#[test]
fn scroll_to_index_align_modes_smooth_animation_and_scrollbar_scrub() {
    let total_rows = 1_000_000_u64;
    let row_h = 32.0_f64;
    let (mut scene, scroll, _, _) = build_virtual_scene(total_rows, row_h, 6, false);
    scene.layout(400.0, 332.0, 1.0); // 332 - 12 gutter = 320 DIP body -> 10 visible rows
    let _ = scene.drain_events();

    // Start alignment on row 500 -> scroll_y = 500 * 32 = 16_000.
    scene.scroll_to_index(scroll, 500, ScrollAlign::Start, ScrollBehavior::Instant);
    assert!((scene.node(scroll).unwrap().scroll_y - 16_000.0).abs() < 1e-6);

    // Center alignment on row 1000 -> 1000*32 - (320 - 32)/2 = 32_000 - 144 = 31_856.
    scene.scroll_to_index(scroll, 1000, ScrollAlign::Center, ScrollBehavior::Instant);
    assert!((scene.node(scroll).unwrap().scroll_y - 31_856.0).abs() < 1e-6);

    // End alignment on row 2000 -> 2001*32 - 320 = 63_712.
    scene.scroll_to_index(scroll, 2000, ScrollAlign::End, ScrollBehavior::Instant);
    assert!((scene.node(scroll).unwrap().scroll_y - 63_712.0).abs() < 1e-6);

    // Smooth scroll animates over 180 ms in step_transitions.
    scene.set_now_ms(1000);
    scene.scroll_to_index(scroll, 2010, ScrollAlign::Start, ScrollBehavior::Smooth);
    assert!(scene.has_active_transitions());
    assert!(scene.step_transitions(1090)); // halfway -> still active
    let mid_y = scene.node(scroll).unwrap().scroll_y;
    assert!(mid_y > 63_712.0 && mid_y < 64_320.0);
    assert!(!scene.step_transitions(1200)); // finished at 180ms
    assert!((scene.node(scroll).unwrap().scroll_y - 64_320.0).abs() < 1e-6);

    // Built-in vertical scrollbar thumb drag scrubs in exact f64 across 1,000,000 rows!
    scene.scroll_to(scroll, 0.0, 0.0);
    // Right edge vertical scrollbar lane is x in [388, 400], thumb at top y in [0, 24].
    scene.pointer_down(394.0, 10.0, PointerButton::Primary);
    scene.pointer_move(394.0, 160.0, PointerButton::Primary);
    scene.pointer_up(394.0, 160.0, PointerButton::Primary);
    let scrubbed_y = scene.node(scroll).unwrap().scroll_y;
    assert!(
        scrubbed_y > 10_000_000.0,
        "thumb drag to middle of 1M-row track must scrub deep in f64, got {scrubbed_y}"
    );
}

#[derive(Clone, Debug)]
enum VsOp {
    ScrollTo(f64),
    ScrollToIndex(u64, u8),
    ResizeHeight(f32),
    SetCount(u64),
}

fn vs_op_strategy() -> impl Strategy<Value = VsOp> {
    prop_oneof![
        (0.0_f64..=400_000_000.0).prop_map(VsOp::ScrollTo),
        (0_u64..=10_000_500, 0_u8..4).prop_map(|(i, a)| VsOp::ScrollToIndex(i, a)),
        prop_oneof![Just(200.0_f32), Just(400.0_f32), Just(720.0_f32)].prop_map(VsOp::ResizeHeight),
        prop_oneof![
            Just(0_u64),
            Just(1_u64),
            Just(4_u64),
            Just(50_u64),
            Just(10_000_000_u64),
        ]
        .prop_map(VsOp::SetCount),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn virtual_scroll_model_preserves_inv_virtual_scroll_bounds(
        initial_count in prop_oneof![Just(0_u64), Just(1_u64), Just(4_u64), Just(10_000_000_u64)],
        ops in prop::collection::vec(vs_op_strategy(), 1..40),
    ) {
        let row_h = 32.0_f64;
        let (mut scene, scroll, header, footer) = build_virtual_scene(initial_count, row_h, 6, true);
        let mut view_h = 400.0_f32;
        let mut total_rows = initial_count;
        scene.layout(800.0, view_h, 1.0);
        let _ = scene.drain_events();

        for op in ops {
            match op {
                VsOp::ScrollTo(y) => {
                    scene.scroll_to(scroll, 0.0, y);
                }
                VsOp::ScrollToIndex(idx, align_code) => {
                    let align = match align_code {
                        0 => ScrollAlign::Nearest,
                        1 => ScrollAlign::Start,
                        2 => ScrollAlign::Center,
                        _ => ScrollAlign::End,
                    };
                    scene.scroll_to_index(scroll, idx, align, ScrollBehavior::Instant);
                }
                VsOp::ResizeHeight(h) => {
                    view_h = h;
                    scene.layout(800.0, view_h, 1.0);
                }
                VsOp::SetCount(n) => {
                    total_rows = n;
                    scene.set_attr(scroll, "virtual-count", &n.to_string());
                    scene.layout(800.0, view_h, 1.0);
                }
            }

            // If a ViewportWindow event fired, settle mounted window just like Roc does.
            let evs = scene.drain_events();
            if let Some((start, count)) = evs.iter().rev().find_map(|e| match *e {
                SceneEvent::ViewportWindow { start, count, .. } => Some((start, count)),
                _ => None,
            }) {
                apply_window_to_scene(&mut scene, scroll, header, footer, row_h, start, count);
                scene.layout(800.0, view_h, 1.0);
                let _ = scene.drain_events();
            }

            // Assert invVirtualScrollBounds!
            let node = scene.node(scroll).unwrap();
            let vs = node.virtual_scroll.as_deref().unwrap();
            let total_h = (total_rows as f64) * row_h;
            let max_scroll = (total_h - vs.body_view_h).max(0.0);
            prop_assert!(node.scroll_y >= -1e-9);
            prop_assert!(node.scroll_y <= max_scroll + 1e-6);
            prop_assert!(vs.emitted_start + vs.emitted_count <= total_rows);

            if total_rows > 0 && vs.body_view_h > 0.0 {
                let first_in_view = ((node.scroll_y / row_h).floor().max(0.0) as u64).min(total_rows - 1);
                let end_in_view = (((node.scroll_y + vs.body_view_h) / row_h).ceil().max(0.0) as u64).min(total_rows);
                prop_assert!(
                    vs.emitted_start <= first_in_view,
                    "emitted_start {} > first_in_view {} (total={})",
                    vs.emitted_start,
                    first_in_view,
                    total_rows
                );
                prop_assert!(
                    end_in_view <= vs.emitted_start + vs.emitted_count,
                    "end_in_view {} > emitted_end {} (total={})",
                    end_in_view,
                    vs.emitted_start + vs.emitted_count,
                    total_rows
                );
            }
        }
    }
}
