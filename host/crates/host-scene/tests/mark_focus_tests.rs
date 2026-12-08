//! Keyboard and UIA focus of canvas marks: arrow navigation, activation,
//! refocus when a focused mark disappears, and the focus outline
//! (`models/scene_canvas.qnt` `focusMark`, `keyNav`, `invMarkFocusValid`).

use host_scene::{Key, MarkEventKind, Modifiers, NodeId, NodeKind, Scene, SceneEvent};

const CANVAS: NodeId = NodeId(1);
const A: NodeId = NodeId(2);
const B: NodeId = NodeId(3);

/// A focusable 300x100 canvas (world 0..3 x 0..1, filled): layer A holds
/// marks 1 and 2 at x 0..1 and 1..2, layer B mark 3 at x 2..3.
fn scene() -> Scene {
    let mut s = Scene::new();
    s.create_node(CANVAS, NodeKind::Canvas);
    for (k, v) in [
        ("layout-w", "300"),
        ("layout-h", "100"),
        ("canvas-world", "0,0,3,1"),
        ("canvas-fit", "fill"),
        ("focusable", "true"),
        ("canvas-focus-ring", "#0000FFFF;#00FF00FF"),
    ] {
        s.set_attr(CANVAS, k, v);
    }
    for (id, key, x, ids) in [(A, "a", "0.2,1.2", "1,2"), (B, "b", "2.2", "3")] {
        s.create_node(id, NodeKind::Layer);
        for (k, v) in [
            ("layer-key", key),
            ("layer-kind", "rects"),
            ("layer-x", x),
            ("layer-y", "0.2"),
            ("layer-w", "0.6"),
            ("layer-h", "0.6"),
            ("layer-ids", ids),
            ("layer-fill", "#FF0000FF"),
            ("layer-pick", "fill"),
        ] {
            s.set_attr(id, k, v);
        }
    }
    s.set_children(CANVAS, &[A, B]);
    s.set_root(Some(CANVAS));
    s.layout(300.0, 100.0, 1.0);
    s.set_focus(Some(CANVAS));
    s.drain_events();
    s
}

fn marks(s: &mut Scene) -> Vec<(MarkEventKind, String, u32)> {
    s.drain_events()
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::Mark {
                kind,
                layer_key,
                mark_id,
                ..
            } => Some((kind, layer_key, mark_id)),
            _ => None,
        })
        .collect()
}

fn key(s: &mut Scene, k: Key) {
    s.key_down(k, Modifiers::default());
}

#[test]
fn arrows_walk_marks_and_focus_moves_to_a_neighbour() {
    // The model's `markFocusNeighbourTest`.
    let mut s = scene();
    key(&mut s, Key::ArrowRight);
    key(&mut s, Key::ArrowRight);
    assert_eq!(s.focused_mark(), Some((A, 2)));
    assert_eq!(
        marks(&mut s),
        [
            (MarkEventKind::Focus, "a".into(), 1),
            (MarkEventKind::Focus, "a".into(), 2)
        ]
    );
    s.set_attr(A, "layer-visible", "1");
    assert_eq!(s.focused_mark(), Some((B, 3)), "the next shown mark");
    assert_eq!(marks(&mut s), [(MarkEventKind::Focus, "b".into(), 3)]);
    s.set_children(CANVAS, &[A]);
    s.remove_node(B);
    assert_eq!(s.focused_mark(), Some((A, 1)), "else the one before");
    s.drain_events();
    s.set_attr(A, "layer-visible", "none");
    assert_eq!(s.focused_mark(), None, "else the canvas");
    assert!(marks(&mut s).is_empty());
}

#[test]
fn navigation_stops_at_the_ends_and_switches_layers() {
    let mut s = scene();
    key(&mut s, Key::ArrowLeft);
    assert_eq!(s.focused_mark(), Some((B, 3)), "from the canvas, the last");
    key(&mut s, Key::ArrowRight);
    assert_eq!(s.focused_mark(), Some((B, 3)), "no wrap");
    let ctrl = Modifiers {
        ctrl: true,
        ..Modifiers::default()
    };
    s.key_down(Key::ArrowUp, ctrl);
    assert_eq!(
        s.focused_mark(),
        Some((A, 1)),
        "first mark of the layer before"
    );
    s.key_down(Key::ArrowDown, ctrl);
    assert_eq!(s.focused_mark(), Some((B, 3)));
    key(&mut s, Key::Home);
    assert_eq!(s.focused_mark(), Some((A, 1)));
    key(&mut s, Key::End);
    assert_eq!(s.focused_mark(), Some((B, 3)));
}

#[test]
fn enter_clicks_context_key_opens_and_escape_returns_to_the_canvas() {
    let mut s = scene();
    key(&mut s, Key::ArrowRight);
    s.drain_events();
    key(&mut s, Key::Enter);
    key(&mut s, Key::Named("ContextMenu".into()));
    assert_eq!(
        marks(&mut s),
        [
            (MarkEventKind::Click, "a".into(), 1),
            (MarkEventKind::Context, "a".into(), 1)
        ]
    );
    key(&mut s, Key::Escape);
    assert_eq!(s.focused_mark(), None);
    assert_eq!(s.focused(), Some(CANVAS));
}

#[test]
fn uia_focus_and_click_reach_marks_and_leaving_the_canvas_clears() {
    let mut s = scene();
    assert!(s.focus_mark(B, 3));
    assert!(!s.focus_mark(B, 99), "unknown marks do not take focus");
    assert!(s.click_mark(A, 2));
    assert_eq!(
        marks(&mut s),
        [
            (MarkEventKind::Focus, "b".into(), 3),
            (MarkEventKind::Focus, "a".into(), 2),
            (MarkEventKind::Click, "a".into(), 2)
        ]
    );
    s.set_focus(None);
    assert_eq!(s.focused_mark(), None);
}

#[test]
fn the_focused_mark_gets_a_two_tone_outline() {
    let mut s = scene();
    key(&mut s, Key::ArrowRight);
    let frame = s.render_rgba(300, 100);
    let px = |x: usize, y: usize| {
        let i = (y * 300 + x) * 4;
        [
            frame.pixels[i],
            frame.pixels[i + 1],
            frame.pixels[i + 2],
            frame.pixels[i + 3],
        ]
    };
    // Mark 1 covers DIP 20..80 x 20..80 (y down); the outer ring is centred
    // 3 DIPs out, the inner one 1.5 DIPs out.
    assert_eq!(px(16, 50), [0, 0, 255, 255]);
    assert_eq!(px(18, 50)[1], 255);
    assert_eq!(px(50, 50), [255, 0, 0, 255]);
}
