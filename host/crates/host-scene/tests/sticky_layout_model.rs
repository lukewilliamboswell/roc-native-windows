//! Unit and property-based tests for full CSS Grid track templates, sticky
//! positioning clamping, sticky edge cues, and paint-order vs hit-test-order
//! parity (`invStickyHitTestParity`).

use host_scene::{NodeId, NodeKind, Scene, StickyEdges, parse_grid_tracks};
use kurbo::Point;
use proptest::prelude::*;

fn make_box(scene: &mut Scene, id: u64, w: &str, h: &str) -> NodeId {
    let nid = NodeId(id);
    scene.create_node(nid, NodeKind::Box);
    scene.set_attr(nid, "layout-w", w);
    scene.set_attr(nid, "layout-h", h);
    nid
}

#[test]
fn css_grid_track_grammar_and_child_spans_lay_out_accurately() {
    // Verify grammar coverage: px, %, fr, auto, min-content, max-content, minmax, repeat, malformed resilience.
    let tracks = parse_grid_tracks(
        "36px 20% 1fr auto min-content max-content minmax(80px,2fr) repeat(2,100px) repeat(auto-fill,minmax(60px,1fr)) bogus_token",
    );
    assert_eq!(tracks.len(), 9);

    // 128-track cap enforced cleanly.
    let many = vec!["10px"; 200].join(" ");
    assert_eq!(parse_grid_tracks(&many).len(), 128);

    // Concrete layout with explicit column tracks, row tracks, col-span, and col-start.
    let mut scene = Scene::new();
    let grid = make_box(&mut scene, 1, "400", "200");
    scene.set_attr(grid, "layout-grid-tracks", "100px 1fr 100px");
    scene.set_attr(grid, "layout-grid-row-tracks", "40px 60px");

    let banner = make_box(&mut scene, 2, "auto", "auto");
    scene.set_attr(banner, "layout-grid-col-start", "1");
    scene.set_attr(banner, "layout-grid-col-span", "3");

    let left = make_box(&mut scene, 3, "auto", "auto");
    let mid = make_box(&mut scene, 4, "auto", "auto");
    let right = make_box(&mut scene, 5, "auto", "auto");

    scene.set_children(grid, &[banner, left, mid, right]);
    scene.set_root(Some(grid));
    scene.layout(400.0, 200.0, 1.0);

    let rb = scene.node(banner).unwrap().abs_rect;
    let rl = scene.node(left).unwrap().abs_rect;
    let rm = scene.node(mid).unwrap().abs_rect;
    let rr = scene.node(right).unwrap().abs_rect;

    assert!((rb.width() - 400.0).abs() < 0.1 && (rb.height() - 40.0).abs() < 0.1);
    assert!((rl.x0 - 0.0).abs() < 0.1 && (rl.width() - 100.0).abs() < 0.1);
    assert!((rm.x0 - 100.0).abs() < 0.1 && (rm.width() - 200.0).abs() < 0.1);
    assert!((rr.x0 - 300.0).abs() < 0.1 && (rr.width() - 100.0).abs() < 0.1);
    assert!((rl.y0 - 40.0).abs() < 0.1 && (rl.height() - 60.0).abs() < 0.1);
}

#[test]
fn sticky_edges_paint_rank_matches_four_tier_order() {
    assert_eq!(StickyEdges::default().paint_rank(), 0);
    assert_eq!(
        StickyEdges {
            left: true,
            ..Default::default()
        }
        .paint_rank(),
        1
    );
    assert_eq!(
        StickyEdges {
            right: true,
            ..Default::default()
        }
        .paint_rank(),
        1
    );
    assert_eq!(
        StickyEdges {
            top: true,
            ..Default::default()
        }
        .paint_rank(),
        2
    );
    assert_eq!(
        StickyEdges {
            bottom: true,
            ..Default::default()
        }
        .paint_rank(),
        2
    );
    assert_eq!(
        StickyEdges {
            top: true,
            left: true,
            ..Default::default()
        }
        .paint_rank(),
        3
    );
}

/// Build a 2D scrollable grid with a sticky-top header (containing a sticky-top-left
/// corner cell and scrollable header cells), 20 body rows (each with a sticky-left
/// pinned cell and scrollable data cells), and a sticky-bottom footer.
fn build_sticky_grid_scene() -> (Scene, NodeId, NodeId, NodeId, NodeId) {
    let mut scene = Scene::new();
    let scroll = NodeId(1);
    scene.create_node(scroll, NodeKind::Scroll);
    scene.set_attr(scroll, "layout-w", "300");
    scene.set_attr(scroll, "layout-h", "200");
    scene.set_attr(scroll, "scroll-axis", "both");
    scene.set_attr(scroll, "scrollbar-mode", "hidden");

    let header = make_box(&mut scene, 2, "600", "32");
    scene.set_attr(header, "layout-sticky", "top");
    scene.set_attr(header, "layout-grid-tracks", "100px 250px 250px");
    scene.set_attr(header, "fill", "#E0E0E0FF");

    let corner = make_box(&mut scene, 3, "auto", "32");
    scene.set_attr(corner, "layout-sticky", "top-left");
    scene.set_attr(corner, "fill", "#C0C0C0FF");
    let h_col1 = make_box(&mut scene, 4, "auto", "32");
    let h_col2 = make_box(&mut scene, 5, "auto", "32");
    scene.set_children(header, &[corner, h_col1, h_col2]);

    let mut scroll_children = vec![header];
    for r in 0..20u64 {
        let row = make_box(&mut scene, 100 + r * 10, "600", "30");
        scene.set_attr(row, "layout-grid-tracks", "100px 250px 250px");
        let pinned = make_box(&mut scene, 100 + r * 10 + 1, "auto", "30");
        scene.set_attr(pinned, "layout-sticky", "left");
        scene.set_attr(pinned, "fill", "#F4F4F4FF");
        let c1 = make_box(&mut scene, 100 + r * 10 + 2, "auto", "30");
        let c2 = make_box(&mut scene, 100 + r * 10 + 3, "auto", "30");
        scene.set_children(row, &[pinned, c1, c2]);
        scroll_children.push(row);
    }

    let footer = make_box(&mut scene, 900, "600", "28");
    scene.set_attr(footer, "layout-sticky", "bottom");
    scene.set_attr(footer, "fill", "#D0D0D0FF");
    scroll_children.push(footer);

    scene.set_children(scroll, &scroll_children);
    scene.set_root(Some(scroll));
    scene.layout(300.0, 200.0, 1.0);
    (scene, scroll, header, corner, footer)
}

/// Independent reference simulation of the exact 4-tier paint order (`0 -> 1 -> 2 -> 3`,
/// DOM order within each rank): returns the LAST (topmost) painted node containing `pt`.
fn topmost_painted_at(scene: &Scene, node_id: NodeId, pt: Point) -> Option<NodeId> {
    let node = scene.node(node_id)?;
    let inside = node.abs_rect.contains(pt);
    let clips = node.paint_props.clip || node.kind == NodeKind::Scroll;
    if clips && !inside {
        return None;
    }
    let mut top = inside.then_some(node_id);
    for rank in 0u8..=3u8 {
        for &cid in &node.children {
            let r = scene
                .node(cid)
                .map_or(0, |c| c.layout_props.sticky.paint_rank());
            if r == rank
                && let Some(hit) = topmost_painted_at(scene, cid, pt)
            {
                top = Some(hit);
            }
        }
    }
    top
}

#[test]
fn sticky_header_corner_footer_and_stuck_flags_update_on_scroll() {
    let (mut scene, scroll, header, corner, footer) = build_sticky_grid_scene();
    scene.scroll_to(scroll, 140.0, 180.0);

    let h = scene.node(header).unwrap();
    let c = scene.node(corner).unwrap();
    let f = scene.node(footer).unwrap();

    assert!((h.abs_rect.y0 - 0.0).abs() < 1e-6);
    assert!(h.is_stuck_top);
    assert!((c.abs_rect.x0 - 0.0).abs() < 1e-6 && (c.abs_rect.y0 - 0.0).abs() < 1e-6);
    assert!(c.is_stuck_left);
    assert!((f.abs_rect.y1 - 200.0).abs() < 1e-6);
    assert!(f.is_stuck_bottom);

    // Clicking inside the pinned corner hits `corner`, never a scrolled body cell underneath!
    assert_eq!(scene.hit_test(50.0, 16.0), Some(corner));
    // Clicking inside a pinned left cell in the body hits that pinned cell, not the scrolled col1 cell underneath!
    let pinned_hit = scene.hit_test(50.0, 80.0).unwrap();
    assert!(
        scene.node(pinned_hit).unwrap().layout_props.sticky.left,
        "expected pinned left cell at (50, 80), got {pinned_hit:?}"
    );
    // Rendering with stuck edge shadows succeeds deterministically.
    let frame = scene.render_rgba(300, 200);
    assert_eq!(frame.pixels.len(), 300 * 200 * 4);
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    #[test]
    fn sticky_layout_preserves_inv_sticky_hit_test_parity(
        scroll_steps in prop::collection::vec((0.0_f64..=350.0, 0.0_f64..=500.0), 1..12),
    ) {
        let (mut scene, scroll, header, corner, footer) = build_sticky_grid_scene();
        let scroll_rect = scene.node(scroll).unwrap().abs_rect;

        for (sx, sy) in scroll_steps {
            scene.scroll_to(scroll, sx, sy);

            // Sticky header/corner/footer stay clamped within scrollport bounds.
            let hr = scene.node(header).unwrap().abs_rect;
            let cr = scene.node(corner).unwrap().abs_rect;
            let fr = scene.node(footer).unwrap().abs_rect;
            prop_assert!(hr.y0 >= scroll_rect.y0 - 1e-6 && hr.y1 <= scroll_rect.y1 + 1e-6);
            prop_assert!(cr.x0 >= scroll_rect.x0 - 1e-6 && cr.y0 >= scroll_rect.y0 - 1e-6);
            prop_assert!(fr.y0 >= scroll_rect.y0 - 1e-6 && fr.y1 <= scroll_rect.y1 + 1e-6);

            // Sample grid across the viewport: hit_test(px, py) == topmost_painted_at(px, py).
            for px in [10.0, 50.0, 99.0, 101.0, 150.0, 250.0, 295.0] {
                for py in [5.0, 16.0, 31.0, 33.0, 60.0, 110.0, 170.0, 185.0, 198.0] {
                    let actual = scene.hit_test(px as f32, py as f32);
                    let expected = topmost_painted_at(&scene, scroll, Point::new(px, py));
                    prop_assert_eq!(
                        actual,
                        expected,
                        "hit_test mismatch at ({}, {}) with scroll=({}, {})",
                        px,
                        py,
                        sx,
                        sy
                    );
                }
            }
        }
    }
}
