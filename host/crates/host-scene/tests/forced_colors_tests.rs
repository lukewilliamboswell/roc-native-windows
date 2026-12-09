//! High Contrast system colours on canvas layers, and
//! `layer-hc-preserve-color` for colour that encodes data.

mod common;

use common::{rgba_at, set_all};
use host_scene::{ForcedColors, NodeId, NodeKind, PointerButton, Scene};

const WINDOW: [u8; 4] = [0, 0, 0, 255];
const TEXT: [u8; 4] = [255, 255, 0, 255];
const HIGHLIGHT: [u8; 4] = [26, 235, 255, 255];

fn forced() -> ForcedColors {
    let rgb = |[r, g, b, _]: [u8; 4]| [r, g, b];
    ForcedColors::from_rgb(rgb(WINDOW), rgb(TEXT), rgb(HIGHLIGHT))
}

/// Two 40x20 bars (ids 4 and 5) at x 0 and 60, red with a thick blue
/// outline and a magenta hover, and a green line along the bottom.
fn chart(extra: &[(&str, &str)]) -> Scene {
    let (canvas, bars, line) = (NodeId(1), NodeId(2), NodeId(3));
    let mut scene = Scene::new();
    scene.create_node(canvas, NodeKind::Canvas);
    set_all(
        &mut scene,
        canvas,
        &[
            ("layout-w", "100"),
            ("layout-h", "30"),
            ("canvas-world", "0,0,100,30"),
        ],
    );
    scene.create_node(bars, NodeKind::Layer);
    let mut attrs = vec![
        ("layer-key", "bars"),
        ("layer-kind", "rects"),
        ("layer-x", "0,60"),
        ("layer-y", "0"),
        ("layer-w", "40"),
        ("layer-h", "20"),
        ("layer-fill", "#FF0000FF"),
        ("layer-stroke", "#0000FFFF"),
        ("layer-stroke-width", "4"),
        ("layer-pick", "fill"),
        ("layer-hover-fill", "#FF00FFFF"),
        ("layer-ids", "4,5"),
    ];
    attrs.extend_from_slice(extra);
    set_all(&mut scene, bars, &attrs);
    scene.create_node(line, NodeKind::Layer);
    set_all(
        &mut scene,
        line,
        &[
            ("layer-key", "trend"),
            ("layer-kind", "lines"),
            ("layer-x", "0,100"),
            ("layer-y", "27,27"),
            ("layer-runs", "2"),
            ("layer-stroke", "#00FF00FF"),
            ("layer-stroke-width", "2"),
        ],
    );
    scene.set_children(canvas, &[bars, line]);
    scene.set_root(Some(canvas));
    scene.layout(100.0, 30.0, 1.0);
    scene
}

#[test]
fn high_contrast_paints_layers_in_system_colours_and_highlights_hover() {
    let mut scene = chart(&[]);
    let px = scene.render_rgba(100, 30).pixels;
    assert_eq!(rgba_at(&px, 100, 20, 10), [255, 0, 0, 255], "own fill");

    scene.set_forced_colors(Some(forced()));
    let px = scene.render_rgba(100, 30).pixels;
    assert_eq!(
        rgba_at(&px, 100, 20, 10),
        TEXT,
        "fills take the text colour"
    );
    assert_eq!(
        rgba_at(&px, 100, 0, 10),
        WINDOW,
        "a filled mark's outline takes the window colour"
    );
    assert_eq!(
        rgba_at(&px, 100, 50, 27),
        TEXT,
        "lines take the text colour"
    );
    assert_eq!(rgba_at(&px, 100, 50, 10)[3], 0, "the gap stays empty");

    scene.pointer_move(80.0, 10.0, PointerButton::None);
    let px = scene.render_rgba(100, 30).pixels;
    assert_eq!(rgba_at(&px, 100, 80, 10), HIGHLIGHT, "the hovered mark");
    assert_eq!(rgba_at(&px, 100, 20, 10), TEXT, "the other mark");

    scene.set_forced_colors(None);
    let px = scene.render_rgba(100, 30).pixels;
    assert_eq!(
        rgba_at(&px, 100, 20, 10),
        [255, 0, 0, 255],
        "own fill again"
    );
}

#[test]
fn preserved_layers_keep_their_colours_under_high_contrast() {
    let mut scene = chart(&[("layer-hc-preserve-color", "true")]);
    scene.set_forced_colors(Some(forced()));
    let px = scene.render_rgba(100, 30).pixels;
    assert_eq!(rgba_at(&px, 100, 20, 10), [255, 0, 0, 255]);
    assert_eq!(rgba_at(&px, 100, 0, 10), [0, 0, 255, 255]);
    assert_eq!(
        rgba_at(&px, 100, 50, 27),
        TEXT,
        "an unpreserved layer beside it is still forced"
    );
}
