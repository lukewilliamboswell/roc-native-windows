//! `prim-text` paints antialiased glyphs, and keeps them through
//! paint-only changes that no layout pass follows.

mod common;

use common::fixture_font;
use host_scene::{NodeId, NodeKind, Scene, SceneRenderer};

const W: u16 = 160;
const H: u16 = 40;
const LABEL: NodeId = NodeId(2);

/// A white 160x40 box holding one black `prim-text` label.
fn label() -> Scene {
    let root = NodeId(1);
    let mut scene = Scene::new();
    scene.register_font_data(fixture_font());
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", &W.to_string());
    scene.set_attr(root, "layout-h", &H.to_string());
    scene.set_attr(root, "layout-pad", "8");
    scene.set_attr(root, "fill", "#FFFFFFFF");
    scene.create_node(LABEL, NodeKind::Text);
    scene.set_attr(LABEL, "font-family", "IBM Plex Sans");
    scene.set_attr(LABEL, "font-size", "14");
    scene.set_attr(LABEL, "color", "#000000FF");
    scene.set_attr(LABEL, "text-wrap", "nowrap");
    scene.set_text(LABEL, "Wellington");
    scene.set_children(root, &[LABEL]);
    scene.set_root(Some(root));
    scene.layout(f32::from(W), f32::from(H), 1.0);
    scene
}

/// `(solid, partial)`: pixels darker than mid-grey, and antialiased edge
/// pixels between the ink and the white ground.
fn ink(pixels: &[u8]) -> (usize, usize) {
    let mut solid = 0;
    let mut partial = 0;
    for px in pixels.as_chunks::<4>().0 {
        match px[1] {
            0..128 => solid += 1,
            128..255 => partial += 1,
            255 => {}
        }
    }
    (solid, partial)
}

#[test]
fn text_paints_antialiased_glyphs_not_boxes() {
    let mut scene = label();
    let (solid, partial) = ink(&scene.render_rgba(W, H).pixels);
    assert!(solid > 100, "the label paints ink: {solid}");
    assert!(partial > 50, "glyph edges are antialiased: {partial}");
    // The line box is about 75x19 px: a box over it would fill all of it.
    assert!(
        solid + partial < 900,
        "glyphs, not a box: {solid} + {partial}"
    );
}

#[test]
fn a_colour_change_keeps_the_text_without_a_layout() {
    let mut scene = label();
    let before = ink(&scene.render_rgba(W, H).pixels).0;
    scene.set_attr(LABEL, "color", "#000001FF");
    assert_eq!(ink(&scene.render_rgba(W, H).pixels).0, before);
    // The frame's layout pass has nothing to do: geometry is unchanged.
    scene.layout(f32::from(W), f32::from(H), 1.0);
    assert_eq!(ink(&scene.render_rgba(W, H).pixels).0, before);

    scene.set_attr(LABEL, "text-align", "end");
    let (solid, _) = ink(&scene.render_rgba(W, H).pixels);
    assert!(solid > 100, "realigned text still paints: {solid}");
}

#[test]
fn a_damage_tile_repaints_recoloured_text_like_a_full_frame() {
    let mut scene = label();
    let mut renderer = SceneRenderer::new(W, H);
    assert!(renderer.render_damage_bgra(&mut scene, W, H).full);
    scene.clear_damage();

    scene.set_attr(LABEL, "color", "#C42B1CFF");
    scene.layout(f32::from(W), f32::from(H), 1.0);
    let damage = renderer.render_damage_bgra(&mut scene, W, H);
    assert!(!damage.full, "only the label repaints");
    let expected = scene.render_bgra_premul(W, H).pixels;
    let (_, _, actual) = renderer.bgra_frame().expect("retained frame");
    assert_eq!(actual, expected.as_slice());
    let red = expected
        .as_chunks::<4>()
        .0
        .iter()
        .filter(|px| px[2] > 150 && px[1] < 100)
        .count();
    assert!(red > 100, "the tile holds the recoloured glyphs: {red}");
}

#[test]
fn line_height_italic_and_tabular_apply_to_parley_layout() {
    let mut scene = label();
    let natural_h = scene.node(LABEL).unwrap().abs_rect.height();
    assert!(natural_h < 32.0, "natural line height: {natural_h}");

    // Explicit line-height expands the measured text box height in Parley.
    scene.set_attr(LABEL, "text-line-height", "32");
    scene.layout(f32::from(W), f32::from(H), 1.0);
    let expanded_h = scene.node(LABEL).unwrap().abs_rect.height();
    assert!(
        (expanded_h - 32.0).abs() < 0.5,
        "expected 32 DIP height, got {expanded_h}"
    );

    // Clearing line-height returns to the font's natural height.
    scene.set_attr(LABEL, "text-line-height", "0");
    scene.layout(f32::from(W), f32::from(H), 1.0);
    assert!((scene.node(LABEL).unwrap().abs_rect.height() - natural_h).abs() < 0.5);

    // Italic and tabular numerals build and rasterize cleanly.
    scene.set_text(LABEL, "0123456789");
    scene.set_attr(LABEL, "text-italic", "true");
    scene.set_attr(LABEL, "text-tabular", "true");
    scene.layout(f32::from(W), f32::from(H), 1.0);
    let (solid, _) = ink(&scene.render_rgba(W, H).pixels);
    assert!(solid > 50, "italic tabular text renders glyphs: {solid}");
}
