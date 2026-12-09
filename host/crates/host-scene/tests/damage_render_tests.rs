//! Damage-clipped rendering must be indistinguishable from a full-frame
//! raster: every retained pixel equals what a fresh full render produces.

mod common;

use common::fixture_font;
use host_scene::{NodeId, NodeKind, Scene, SceneRenderer};
use proptest::prelude::*;

const DIP_W: f32 = 160.0;
const DIP_H: f32 = 120.0;

#[derive(Clone, Debug)]
enum Kind {
    Box,
    Path,
    Text,
    Canvas,
}

#[derive(Clone, Debug)]
struct Child {
    kind: Kind,
    x: u8,
    y: u8,
    w: u8,
    h: u8,
    color: u32,
    radius: u8,
    rotate: i16,
}

#[derive(Clone, Debug)]
enum Mutation {
    Fill(usize, u32),
    Move(usize, u8, u8),
    Rotate(usize, i16),
    Opacity(usize, u8),
    Text(usize, String),
    Shadow(usize, bool),
    Stroke(usize, u8),
}

fn child_strategy() -> impl Strategy<Value = Child> {
    (
        prop_oneof![
            Just(Kind::Box),
            Just(Kind::Path),
            Just(Kind::Text),
            Just(Kind::Canvas)
        ],
        (0u8..150, 0u8..110, 4u8..60, 4u8..50),
        any::<u32>(),
        0u8..12,
        prop_oneof![Just(0i16), -180i16..180],
    )
        .prop_map(|(kind, (x, y, w, h), color, radius, rotate)| Child {
            kind,
            x,
            y,
            w,
            h,
            color,
            radius,
            rotate,
        })
}

fn mutation_strategy(children: usize) -> impl Strategy<Value = Mutation> {
    let i = 0..children;
    prop_oneof![
        (i.clone(), any::<u32>()).prop_map(|(i, c)| Mutation::Fill(i, c)),
        (i.clone(), 0u8..150, 0u8..110).prop_map(|(i, x, y)| Mutation::Move(i, x, y)),
        (i.clone(), -180i16..180).prop_map(|(i, r)| Mutation::Rotate(i, r)),
        (i.clone(), 0u8..=100).prop_map(|(i, o)| Mutation::Opacity(i, o)),
        (i.clone(), "[a-zA-Z ]{0,24}").prop_map(|(i, t)| Mutation::Text(i, t)),
        (i.clone(), any::<bool>()).prop_map(|(i, on)| Mutation::Shadow(i, on)),
        (i, 0u8..6).prop_map(|(i, w)| Mutation::Stroke(i, w)),
    ]
}

fn color(c: u32) -> String {
    format!("#{c:08X}")
}

fn build(children: &[Child]) -> (Scene, Vec<NodeId>) {
    let mut scene = Scene::new();
    // Without a font, text lays out no glyphs and paints nothing.
    scene.register_font_data(fixture_font());
    let root = NodeId(1);
    scene.create_node(root, NodeKind::Box);
    scene.set_attr(root, "layout-w", "100%");
    scene.set_attr(root, "layout-h", "100%");
    scene.set_attr(root, "layout-dir", "stack");
    scene.set_attr(root, "fill", "#20304080");
    let mut ids = Vec::new();
    for (i, child) in children.iter().enumerate() {
        let id = NodeId(i as u64 + 2);
        let kind = match child.kind {
            Kind::Box => NodeKind::Box,
            Kind::Path => NodeKind::Shape,
            Kind::Text => NodeKind::Text,
            Kind::Canvas => NodeKind::Canvas,
        };
        scene.create_node(id, kind);
        scene.set_attr(id, "layout-pos", "absolute");
        scene.set_attr(id, "layout-inset", &format!("{},,,{}", child.y, child.x));
        scene.set_attr(id, "layout-w", &child.w.to_string());
        scene.set_attr(id, "layout-h", &child.h.to_string());
        scene.set_attr(id, "radius", &child.radius.to_string());
        if child.rotate != 0 {
            scene.set_attr(id, "transform", &format!("rotate({})", child.rotate));
        }
        match child.kind {
            Kind::Box => scene.set_attr(id, "fill", &color(child.color)),
            Kind::Path => {
                // The path deliberately overflows its layout box.
                scene.set_attr(id, "shape-path", "M-6 -4 L40 10 Q20 60 0 30 Z");
                scene.set_attr(id, "fill", &color(child.color));
                scene.set_attr(id, "stroke-color", "#000000C0");
                scene.set_attr(id, "stroke-width", "2");
            }
            Kind::Text => {
                scene.set_attr(id, "font-family", "IBM Plex Sans");
                scene.set_attr(id, "color", &color(child.color | 0xFF));
                scene.set_attr(id, "text-wrap", "nowrap");
                scene.set_text(id, "Overflowing label text");
            }
            Kind::Canvas => {
                // Marks overflow the world rect; the canvas clips them.
                scene.set_attr(id, "canvas-world", "0,0,10,10");
                scene.set_attr(id, "canvas-y", "up");
                let layer = layer_of(id);
                scene.create_node(layer, NodeKind::Layer);
                for (k, v) in [
                    ("layer-kind", "rects"),
                    ("layer-x", "-2,4,8"),
                    ("layer-y", "0,3,-1"),
                    ("layer-w", "5"),
                    ("layer-h", "6,12,4"),
                    ("layer-stroke", "#000000C0"),
                    ("layer-stroke-width", "1.5"),
                    ("layer-rect-radius", "0.5"),
                ] {
                    scene.set_attr(layer, k, v);
                }
                scene.set_attr(layer, "layer-fill", &color(child.color));
                scene.set_children(id, &[layer]);
            }
        }
        ids.push(id);
    }
    scene.set_children(root, &ids);
    scene.set_root(Some(root));
    (scene, ids)
}

/// The layer of a canvas child.
fn layer_of(canvas: NodeId) -> NodeId {
    NodeId(canvas.0 + 1000)
}

fn apply(scene: &mut Scene, ids: &[NodeId], mutation: &Mutation) {
    match mutation {
        Mutation::Fill(i, c) => {
            scene.set_attr(ids[*i], "fill", &color(*c));
            scene.set_attr(ids[*i], "color", &color(*c | 0xFF));
            let layer = layer_of(ids[*i]);
            if scene.node(layer).is_some() {
                scene.set_attr(layer, "layer-fill", &color(c.rotate_left(8)));
            }
        }
        Mutation::Move(i, x, y) => scene.set_attr(ids[*i], "layout-inset", &format!("{y},,,{x}")),
        Mutation::Rotate(i, r) => scene.set_attr(ids[*i], "transform", &format!("rotate({r})")),
        Mutation::Opacity(i, o) => {
            scene.set_attr(ids[*i], "opacity", &format!("{}", f32::from(*o) / 100.0));
        }
        Mutation::Text(i, t) => scene.set_text(ids[*i], t),
        Mutation::Shadow(i, on) => {
            scene.set_attr(
                ids[*i],
                "paint-shadow",
                if *on { "flyout-light" } else { "" },
            );
        }
        Mutation::Stroke(i, w) => scene.set_attr(ids[*i], "stroke-width", &w.to_string()),
    }
}

fn scene_and_mutations() -> impl Strategy<Value = (Vec<Child>, Vec<Mutation>, u8)> {
    prop::collection::vec(child_strategy(), 1..6).prop_flat_map(|children| {
        let n = children.len();
        (
            Just(children),
            prop::collection::vec(mutation_strategy(n), 1..6),
            0u8..4,
        )
    })
}

fn frame_size(scale: f32) -> (u16, u16) {
    ((DIP_W * scale).ceil() as u16, (DIP_H * scale).ceil() as u16)
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 48,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    #[test]
    fn damage_clipped_frames_equal_full_renders((children, mutations, dpi) in scene_and_mutations()) {
        let scale = [1.0_f32, 1.25, 1.5, 2.0][usize::from(dpi)];
        let (w, h) = frame_size(scale);
        let (mut scene, ids) = build(&children);
        let mut renderer = SceneRenderer::new(w, h);
        scene.layout(DIP_W, DIP_H, scale);
        let first = renderer.render_damage_bgra(&mut scene, w, h);
        prop_assert!(first.full);
        scene.clear_damage();
        for mutation in &mutations {
            apply(&mut scene, &ids, mutation);
            scene.layout(DIP_W, DIP_H, scale);
            renderer.render_damage_bgra(&mut scene, w, h);
            scene.clear_damage();
            let expected = scene.render_bgra_premul(w, h).pixels;
            let (_, _, actual) = renderer.bgra_frame().expect("retained frame");
            prop_assert!(actual == expected.as_slice(), "after {mutation:?}");
        }
    }
}

#[test]
fn text_overflowing_its_box_repaints_its_old_and_new_glyphs() {
    let label = Child {
        kind: Kind::Text,
        x: 66,
        y: 29,
        w: 23,
        h: 10,
        color: 0xC000_0000,
        radius: 0,
        rotate: 0,
    };
    for text in ["Hi", "Overflowing label text, now longer"] {
        let (mut scene, ids) = build(std::slice::from_ref(&label));
        let mut renderer = SceneRenderer::new(160, 120);
        scene.layout(DIP_W, DIP_H, 1.0);
        renderer.render_damage_bgra(&mut scene, 160, 120);
        scene.clear_damage();
        apply(&mut scene, &ids, &Mutation::Text(0, text.to_owned()));
        scene.layout(DIP_W, DIP_H, 1.0);
        assert!(!renderer.render_damage_bgra(&mut scene, 160, 120).full);
        let expected = scene.render_bgra_premul(160, 120).pixels;
        let (_, _, actual) = renderer.bgra_frame().expect("retained frame");
        assert!(actual == expected.as_slice(), "after setting {text:?}");
    }
}

#[test]
fn small_changes_rasterize_only_their_damage() {
    let children = [
        Child {
            kind: Kind::Box,
            x: 10,
            y: 10,
            w: 20,
            h: 20,
            color: 0xFF00_00FF,
            radius: 4,
            rotate: 0,
        },
        Child {
            kind: Kind::Box,
            x: 100,
            y: 60,
            w: 30,
            h: 30,
            color: 0x00FF_00FF,
            radius: 0,
            rotate: 30,
        },
    ];
    let (mut scene, ids) = build(&children);
    let (w, h) = frame_size(1.5);
    let mut renderer = SceneRenderer::new(w, h);
    scene.layout(DIP_W, DIP_H, 1.5);
    assert!(renderer.render_damage_bgra(&mut scene, w, h).full);
    scene.clear_damage();

    // No damage: nothing to rasterize or upload.
    let idle = renderer.render_damage_bgra(&mut scene, w, h);
    assert!(!idle.full && idle.dirty.is_empty() && idle.rasterized_px == 0);

    scene.set_attr(ids[0], "fill", "#0000FFFF");
    let partial = renderer.render_damage_bgra(&mut scene, w, h);
    scene.clear_damage();
    assert!(!partial.full);
    assert_eq!(partial.dirty.len(), 1);
    let frame = u64::from(w) * u64::from(h);
    assert!(partial.rasterized_px * 20 < frame, "{partial:?}");

    // Changing both corners damages two disjoint tiles.
    scene.set_attr(ids[0], "fill", "#00FFFFFF");
    scene.set_attr(ids[1], "fill", "#FFFF00FF");
    let two = renderer.render_damage_bgra(&mut scene, w, h);
    scene.clear_damage();
    assert_eq!(two.dirty.len(), 2);

    // A resize renders the whole frame again.
    let (w2, h2) = frame_size(2.0);
    scene.layout(DIP_W, DIP_H, 2.0);
    assert!(renderer.render_damage_bgra(&mut scene, w2, h2).full);
}

#[test]
fn flip_uploads_cover_this_and_the_previous_frames_changes() {
    use host_scene::{DamageRender, PixelRect, flip_upload_rects};
    let rect = |x, y, w, h| PixelRect { x, y, w, h };
    let current = DamageRender {
        full: false,
        dirty: vec![rect(0, 0, 10, 10)],
        rasterized_px: 100,
        ..DamageRender::default()
    };
    // The back buffer also misses the previous frame's change.
    let rects =
        flip_upload_rects(&current, &[rect(50, 50, 10, 10)], false, 100, 100).expect("partial");
    assert_eq!(rects.len(), 2);
    // Overlapping changes merge into one upload.
    let rects =
        flip_upload_rects(&current, &[rect(5, 5, 10, 10)], false, 100, 100).expect("partial");
    assert_eq!(rects, vec![rect(0, 0, 15, 15)]);
    // New or resized swap chains and full renders upload everything.
    assert_eq!(flip_upload_rects(&current, &[], true, 100, 100), None);
    let full = DamageRender {
        full: true,
        ..current.clone()
    };
    assert_eq!(flip_upload_rects(&full, &[], false, 100, 100), None);
    // So does damage covering most of the frame.
    assert_eq!(
        flip_upload_rects(&current, &[rect(0, 20, 100, 70)], false, 100, 100),
        None
    );
}

#[test]
fn rounded_marks_on_a_rotated_canvas_repaint_exactly() {
    // A rotated canvas of rounded bars next to text whose opacity changes.
    let children = [
        Child {
            kind: Kind::Canvas,
            x: 29,
            y: 15,
            w: 25,
            h: 27,
            color: 7_979_683,
            radius: 4,
            rotate: -36,
        },
        Child {
            kind: Kind::Text,
            x: 16,
            y: 28,
            w: 8,
            h: 15,
            color: 1_237_961_425,
            radius: 4,
            rotate: 0,
        },
    ];
    let (mut scene, ids) = build(&children);
    let (w, h) = frame_size(1.0);
    let mut renderer = SceneRenderer::new(w, h);
    scene.layout(DIP_W, DIP_H, 1.0);
    renderer.render_damage_bgra(&mut scene, w, h);
    scene.clear_damage();
    apply(&mut scene, &ids, &Mutation::Opacity(1, 0));
    scene.layout(DIP_W, DIP_H, 1.0);
    renderer.render_damage_bgra(&mut scene, w, h);
    let expected = scene.render_bgra_premul(w, h).pixels;
    let (_, _, actual) = renderer.bgra_frame().expect("retained frame");
    assert!(actual == expected.as_slice());
}
