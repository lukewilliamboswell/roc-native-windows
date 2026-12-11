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

/// A white flex-row box holding one black `prim-text` node with
/// `text-wrap="ellipsis"` configured to shrink to the box's inner width.
fn ellipsis_scene(box_w: u16, text: &str) -> Scene {
    let root = NodeId(1);
    let mut scene = Scene::new();
    scene.register_font_data(fixture_font());
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-dir", "row");
    scene.set_attr(root, "layout-w", &box_w.to_string());
    scene.set_attr(root, "layout-h", &H.to_string());
    scene.set_attr(root, "layout-pad", "8");
    scene.set_attr(root, "fill", "#FFFFFFFF");
    scene.create_node(LABEL, NodeKind::Text);
    scene.set_attr(LABEL, "font-family", "IBM Plex Sans");
    scene.set_attr(LABEL, "font-size", "14");
    scene.set_attr(LABEL, "color", "#000000FF");
    scene.set_attr(LABEL, "text-wrap", "ellipsis");
    scene.set_attr(LABEL, "layout-min-w", "0");
    scene.set_attr(LABEL, "layout-max-w", "100%");
    scene.set_attr(LABEL, "layout-shrink", "1");
    scene.set_text(LABEL, text);
    scene.set_children(root, &[LABEL]);
    scene.set_root(Some(root));
    scene.layout(f32::from(box_w.max(240)), f32::from(H), 1.0);
    scene
}

#[test]
fn ellipsis_does_not_truncate_text_that_fits() {
    let mut scene = ellipsis_scene(200, "Wellington");
    let node = scene.node(LABEL).unwrap();
    let avail_w = node.abs_rect.width() as f32;
    let layout_w = node.cached_text_layout_width().expect("cached text layout");

    assert_eq!(node.text_content, "Wellington");
    assert_eq!(node.display_text(), "Wellington");
    assert!(
        layout_w <= avail_w + 0.5,
        "layout width {layout_w} should fit within {avail_w} + 0.5"
    );

    let (solid, partial) = ink(&scene.render_rgba(200, H).pixels);
    assert!(solid > 100, "untruncated label paints ink: {solid}");
    assert!(partial > 50, "untruncated label is antialiased: {partial}");
}

#[test]
fn ellipsis_truncates_overflowing_text_and_restores_when_widened() {
    let full = "Wellington Harbour Ferries";
    let mut scene = ellipsis_scene(96, full);

    let (avail_w, layout_w, display, narrow_h) = {
        let node = scene.node(LABEL).unwrap();
        assert_eq!(
            node.text_content, full,
            "text_content must never be mutated so accessibility retains the full caption"
        );
        (
            node.abs_rect.width() as f32,
            node.cached_text_layout_width().expect("cached text layout"),
            node.display_text().to_owned(),
            node.abs_rect.height(),
        )
    };

    // Container is 96 DIPs with 8 DIP padding on each side => 80 DIPs available.
    assert!(
        (avail_w - 80.0).abs() < 0.5,
        "expected shrunk width ~80, got {avail_w}"
    );
    assert!(
        layout_w <= avail_w + 0.5,
        "truncated layout width {layout_w} exceeded {avail_w} + 0.5"
    );
    assert!(
        display.ends_with('\u{2026}'),
        "expected trailing ellipsis, got {display:?}"
    );
    assert!(
        display.len() < full.len(),
        "expected shorter truncated string, got {display:?}"
    );
    let prefix = display.strip_suffix('\u{2026}').unwrap();
    assert!(
        !prefix.ends_with(char::is_whitespace),
        "trailing whitespace before ellipsis must be trimmed: {display:?}"
    );
    assert!(
        full.starts_with(prefix),
        "truncated prefix {prefix:?} must come from {full:?}"
    );

    // Rendered pixels match rendering the exact truncated string cleanly
    // without slicing any glyph mid-character.
    let truncated_pixels = scene.render_rgba(96, H).pixels;
    let (solid, partial) = ink(&truncated_pixels);
    assert!(solid > 30, "truncated label paints glyphs: {solid}");
    assert!(partial > 20, "truncated label is antialiased: {partial}");

    let mut reference = ellipsis_scene(96, &display);
    reference.set_attr(LABEL, "text-wrap", "nowrap");
    reference.layout(240.0, f32::from(H), 1.0);
    assert_eq!(
        truncated_pixels,
        reference.render_rgba(96, H).pixels,
        "ellipsized rendering should match clean glyph rendering of {display:?}"
    );

    // Widening the container restores the full untruncated string and keeps
    // the same single-line height.
    scene.set_attr(NodeId(1), "layout-w", "240");
    scene.layout(240.0, f32::from(H), 1.0);
    let widened = scene.node(LABEL).unwrap();
    assert_eq!(widened.text_content, full);
    assert_eq!(widened.display_text(), full);
    assert!(
        widened.cached_text_layout_width().unwrap() > avail_w,
        "restored full layout should be wider than the narrow box"
    );
    assert!(
        (widened.abs_rect.height() - narrow_h).abs() < 0.5,
        "single-line height must stay stable across truncation ({narrow_h} vs {})",
        widened.abs_rect.height()
    );
}

#[test]
fn ellipsis_handles_multibyte_utf8_trailing_space_and_tiny_widths() {
    let full = "2000 SYDNY \u{2192} 2000|SYDNEY";
    let mut scene = ellipsis_scene(240, full);

    let mut saw_prefix_ellipsis = false;
    let mut saw_bare_ellipsis = false;
    let mut saw_empty = false;

    // Sweep from wider than the full text down to 2 DIPs inner width so cuts
    // cross the 3-byte UTF-8 arrow (`→`), spaces around it, single-char
    // prefixes, bare `"…"`, and empty fallback `""`.
    for box_w in [
        240_u16, 180, 150, 130, 118, 108, 96, 80, 60, 40, 36, 34, 32, 30, 28, 26, 24, 20, 18,
    ] {
        scene.set_attr(NodeId(1), "layout-w", &box_w.to_string());
        scene.layout(240.0, f32::from(H), 1.0);
        let node = scene.node(LABEL).unwrap();
        let avail_w = node.abs_rect.width() as f32;
        let layout_w = node.cached_text_layout_width().expect("cached text layout");
        let display = node.display_text();

        assert_eq!(node.text_content, full, "text_content must stay untouched");
        assert!(
            layout_w <= avail_w + 0.5,
            "at box_w={box_w} (avail_w={avail_w}), layout_w={layout_w} exceeded limit for {display:?}"
        );

        if display == full {
            // Untruncated
        } else if display.is_empty() {
            saw_empty = true;
        } else if display == "\u{2026}" {
            saw_bare_ellipsis = true;
        } else {
            let prefix = display
                .strip_suffix('\u{2026}')
                .expect("truncated string must end with ellipsis");
            assert!(
                !prefix.ends_with(char::is_whitespace),
                "no dangling whitespace before ellipsis at box_w={box_w}: {display:?}"
            );
            assert!(
                full.starts_with(prefix),
                "prefix {prefix:?} must lie on a valid UTF-8 boundary of {full:?}"
            );
            saw_prefix_ellipsis = true;
        }
    }

    assert!(
        saw_prefix_ellipsis,
        "expected at least one width to produce prefix + ellipsis"
    );
    assert!(
        saw_bare_ellipsis,
        "expected a narrow width to fall back to bare ellipsis"
    );
    assert!(
        saw_empty,
        "expected a tiny width where even ellipsis does not fit to fall back to empty"
    );

    // Explicit whitespace-trimming check: `"Alpha     Beta"` truncated between
    // `"Alpha"` and `"Beta"` must trim the run of spaces before `"…"`.
    scene.set_text(LABEL, "Alpha     Beta");
    scene.set_attr(NodeId(1), "layout-w", "80");
    scene.layout(240.0, f32::from(H), 1.0);
    let display = scene.node(LABEL).unwrap().display_text();
    assert_eq!(display, "Alpha\u{2026}");
}

#[test]
fn fixed_grid_tracks_bound_wide_ellipsis_children_without_overflow() {
    let grid = NodeId(10);
    let left_card = NodeId(11);
    let left_text = NodeId(12);
    let right_card = NodeId(13);
    let right_text = NodeId(14);
    let long_caption = "A".repeat(120);

    let mut scene = Scene::new();
    scene.register_font_data(fixture_font());
    scene.create_node(grid, NodeKind::Box);
    scene.set_attr(grid, "layout-grid-tracks", "repeat(2,minmax(0px,1fr))");
    scene.set_attr(grid, "layout-w", "400");
    scene.set_attr(grid, "layout-h", "120");

    scene.create_node(left_card, NodeKind::Box);
    scene.set_attr(left_card, "layout-dir", "column");
    scene.set_attr(left_card, "layout-pad", "8");

    scene.create_node(left_text, NodeKind::Text);
    scene.set_attr(left_text, "font-family", "IBM Plex Sans");
    scene.set_attr(left_text, "font-size", "14");
    scene.set_attr(left_text, "color", "#000000FF");
    scene.set_attr(left_text, "text-wrap", "ellipsis");
    scene.set_text(left_text, &long_caption);
    scene.set_children(left_card, &[left_text]);

    scene.create_node(right_card, NodeKind::Box);
    scene.set_attr(right_card, "layout-dir", "column");
    scene.set_attr(right_card, "layout-pad", "8");

    scene.create_node(right_text, NodeKind::Text);
    scene.set_attr(right_text, "font-family", "IBM Plex Sans");
    scene.set_attr(right_text, "font-size", "14");
    scene.set_attr(right_text, "color", "#000000FF");
    scene.set_attr(right_text, "text-wrap", "ellipsis");
    scene.set_text(right_text, "Neighbor card");
    scene.set_children(right_card, &[right_text]);

    scene.set_children(grid, &[left_card, right_card]);
    scene.set_root(Some(grid));
    scene.layout(400.0, 120.0, 1.0);

    let grid_rect = scene.node(grid).unwrap().abs_rect;
    let left_rect = scene.node(left_card).unwrap().abs_rect;
    let right_rect = scene.node(right_card).unwrap().abs_rect;
    let left_text_node = scene.node(left_text).unwrap();

    assert!(
        grid_rect.width() <= 400.0 + 0.5,
        "grid width overflowed 400 DIP: {grid_rect:?}"
    );
    assert!(
        left_rect.width() <= 200.0 + 0.5,
        "left column track blew out past 200 DIP: {left_rect:?}"
    );
    assert!(
        right_rect.width() <= 200.0 + 0.5,
        "right column track blew out past 200 DIP: {right_rect:?}"
    );
    assert!(
        right_rect.x0 >= left_rect.x1 - 0.5 && right_rect.x1 <= 400.0 + 0.5,
        "columns must sit side-by-side inside 400 DIP: left={left_rect:?} right={right_rect:?}"
    );
    assert!(
        left_text_node.abs_rect.width() <= 184.0 + 0.5,
        "ellipsis text must fit inside padded 200 DIP card: {:?}",
        left_text_node.abs_rect
    );
    assert!(
        left_text_node.display_text().ends_with('\u{2026}'),
        "120-char caption must ellipsize inside narrow track, got {:?}",
        left_text_node.display_text()
    );
}

#[test]
fn wrapped_text_clips_overlong_unspaced_token_to_layout_box() {
    let root = NodeId(20);
    let text = NodeId(21);
    let mut scene = Scene::new();
    scene.register_font_data(fixture_font());

    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-dir", "row");
    scene.set_attr(root, "layout-w", "200");
    scene.set_attr(root, "layout-h", "48");
    scene.set_attr(root, "fill", "#FFFFFFFF");

    scene.create_node(text, NodeKind::Text);
    scene.set_attr(text, "layout-w", "80");
    scene.set_attr(text, "font-family", "IBM Plex Sans");
    scene.set_attr(text, "font-size", "14");
    scene.set_attr(text, "color", "#000000FF");
    scene.set_attr(text, "text-wrap", "wrap");
    scene.set_text(
        text,
        "very_long_underscore_filename_that_exceeds_80_dip.csv",
    );

    scene.set_children(root, &[text]);
    scene.set_root(Some(root));
    scene.layout(200.0, 48.0, 1.0);

    let text_rect = scene.node(text).unwrap().abs_rect;
    assert!(
        (text_rect.width() - 80.0).abs() < 0.5,
        "expected fixed 80 DIP text box, got {text_rect:?}"
    );

    let frame = scene.render_rgba(200, 48);
    let mut ink_inside = 0usize;
    let mut ink_outside = 0usize;
    for y in 0..48usize {
        for x in 0..200usize {
            let i = (y * 200 + x) * 4;
            let is_ink =
                frame.pixels[i] < 255 || frame.pixels[i + 1] < 255 || frame.pixels[i + 2] < 255;
            if is_ink {
                if x < 80 {
                    ink_inside += 1;
                } else {
                    ink_outside += 1;
                }
            }
        }
    }
    assert!(
        ink_inside > 40,
        "expected visible glyphs inside the 80 DIP box, got {ink_inside}"
    );
    assert_eq!(
        ink_outside, 0,
        "wrapped overlong unspaced token bled {ink_outside} pixels past x=80"
    );
}

fn ink_x_range(pixels: &[u8], width: usize, height: usize) -> Option<(usize, usize)> {
    let mut min_x = usize::MAX;
    let mut max_x = 0usize;
    for y in 0..height {
        for x in 0..width {
            let i = (y * width + x) * 4;
            if pixels[i] < 245 || pixels[i + 1] < 245 || pixels[i + 2] < 245 {
                min_x = min_x.min(x);
                max_x = max_x.max(x);
            }
        }
    }
    (min_x <= max_x).then_some((min_x, max_x))
}

#[test]
fn text_edit_align_and_tabular_apply_to_parley_layout_and_rendering() {
    let root = NodeId(30);
    let edit = NodeId(31);
    let mut scene = Scene::new();
    scene.register_font_data(fixture_font());

    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "200");
    scene.set_attr(root, "layout-h", "40");
    scene.set_attr(root, "fill", "#FFFFFFFF");

    scene.create_node(edit, NodeKind::TextEdit);
    scene.set_attr(edit, "layout-w", "200");
    scene.set_attr(edit, "layout-h", "40");
    scene.set_attr(edit, "layout-pad", "4,8,4,8");
    scene.set_attr(edit, "font-family", "IBM Plex Sans");
    scene.set_attr(edit, "font-size", "14");
    scene.set_attr(edit, "color", "#000000FF");
    scene.set_attr(edit, "value", "123");

    scene.set_children(root, &[edit]);
    scene.set_root(Some(root));
    scene.layout(200.0, 40.0, 1.0);

    // Start alignment renders near the left padding edge.
    let start_frame = scene.render_rgba(200, 40);
    let (start_min, start_max) = ink_x_range(&start_frame.pixels, 200, 40).expect("start ink");
    assert!(
        start_min < 25,
        "start-aligned text should start near left: {start_min}"
    );
    assert!(
        start_max < 80,
        "start-aligned short text should stay on left: {start_max}"
    );

    // Center alignment shifts glyphs near the middle of the 200 DIP box.
    scene.set_attr(edit, "text-align", "center");
    let center_frame = scene.render_rgba(200, 40);
    let (center_min, center_max) = ink_x_range(&center_frame.pixels, 200, 40).expect("center ink");
    assert!(
        center_min > start_min + 40 && center_max < 150,
        "center-aligned text should sit in the middle: ({center_min}, {center_max})"
    );

    // End alignment pushes glyphs flush to the right padding edge.
    scene.set_attr(edit, "text-align", "end");
    let end_frame = scene.render_rgba(200, 40);
    let (end_min, end_max) = ink_x_range(&end_frame.pixels, 200, 40).expect("end ink");
    assert!(
        end_min > 140 && end_max > 180,
        "end-aligned text should sit flush right: ({end_min}, {end_max})"
    );

    // Placeholder respects `text-align="end"` when value is empty.
    scene.set_attr(edit, "value", "");
    scene.set_attr(edit, "placeholder", "0.00");
    scene.set_attr(edit, "placeholder-color", "#000000FF");
    let ph_frame = scene.render_rgba(200, 40);
    let (ph_min, ph_max) = ink_x_range(&ph_frame.pixels, 200, 40).expect("placeholder ink");
    assert!(
        ph_min > 130 && ph_max > 175,
        "end-aligned placeholder should sit flush right: ({ph_min}, {ph_max})"
    );

    // Tabular numerals (`text-tabular="true"`) toggle cleanly and shape with `tnum=1`.
    scene.set_attr(edit, "text-tabular", "true");
    scene.set_attr(edit, "value", "1111");
    let w_ones = {
        let mut st = scene.node_mut(edit).unwrap().text_edit.take().unwrap();
        assert!(st.is_tabular());
        let (fcx, lcx) = scene.text_contexts_mut();
        let w = st.layout(fcx, lcx).width();
        scene.node_mut(edit).unwrap().text_edit = Some(st);
        w
    };
    scene.set_attr(edit, "value", "8888");
    let w_eights = {
        let mut st = scene.node_mut(edit).unwrap().text_edit.take().unwrap();
        let (fcx, lcx) = scene.text_contexts_mut();
        let w = st.layout(fcx, lcx).width();
        scene.node_mut(edit).unwrap().text_edit = Some(st);
        w
    };
    assert!(
        (w_ones - w_eights).abs() < 0.5,
        "tabular numerals must give equal advance width for 1111 ({w_ones}) vs 8888 ({w_eights})"
    );
    scene.set_attr(edit, "text-tabular", "false");
    assert!(
        !scene
            .node(edit)
            .unwrap()
            .text_edit
            .as_ref()
            .unwrap()
            .is_tabular()
    );
}
