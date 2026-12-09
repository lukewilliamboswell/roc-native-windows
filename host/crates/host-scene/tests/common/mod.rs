//! Shared helpers for canvas tests.

#![allow(dead_code, reason = "each test binary uses its own subset")]

use std::sync::Arc;

use host_scene::buffer::slot;
use host_scene::{NodeId, Scene, prepare_layer_buffer};

/// One feature: `(id, verbs, points)`.
pub type Feature<'a> = (u32, &'a [u8], &'a [(f32, f32)]);

/// Minimal `RGEO` v1 encoder (raw `f32`, one LOD, no index): one feature
/// per entry, bounds from its points.
pub fn rgeo(features: &[Feature<'_>]) -> Vec<u8> {
    let n = features.len() as u32;
    let verb_count: usize = features.iter().map(|f| f.1.len()).sum();
    let coord_count: usize = features.iter().map(|f| f.2.len()).sum();
    let mut out = Vec::new();
    out.extend(b"RGEO");
    out.extend([1, 0, 1, 0]);
    for v in [1.0f64, 1.0, 0.0, 0.0] {
        out.extend(v.to_le_bytes());
    }
    for v in [n, verb_count as u32, coord_count as u32, 0, 0] {
        out.extend(v.to_le_bytes());
    }
    out.extend(0.0f32.to_le_bytes());
    out.extend(0u32.to_le_bytes());
    out.extend(n.to_le_bytes());
    let (mut verb_start, mut coord_start) = (0u32, 0u32);
    for (id, verbs, pts) in features {
        for v in [*id, verb_start, verbs.len() as u32, coord_start] {
            out.extend(v.to_le_bytes());
        }
        let (mut x0, mut y0, mut x1, mut y1) = (f32::MAX, f32::MAX, f32::MIN, f32::MIN);
        for &(x, y) in *pts {
            (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x), y1.max(y));
        }
        for v in [x0, y0, x1, y1] {
            out.extend(v.to_le_bytes());
        }
        verb_start += verbs.len() as u32;
        coord_start += pts.len() as u32;
    }
    for (_, verbs, _) in features {
        out.extend(*verbs);
    }
    for (_, _, pts) in features {
        for &(x, y) in *pts {
            out.extend(x.to_le_bytes());
            out.extend(y.to_le_bytes());
        }
    }
    out
}

/// A unit diamond (corners at distance 0.5 from the centre).
pub fn diamond() -> Vec<u8> {
    rgeo(&[(
        0,
        &[0, 1, 1, 1, 4],
        &[(0.0, -0.5), (0.5, 0.0), (0.0, 0.5), (-0.5, 0.0)],
    )])
}

/// A unit square centred on the origin.
pub fn unit_square() -> Vec<u8> {
    rgeo(&[(
        0,
        &[0, 1, 1, 1, 4],
        &[(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)],
    )])
}

/// Attach `bytes` as slot `slot_id` of `layer`.
pub fn attach(scene: &mut Scene, layer: NodeId, slot_id: u16, bytes: &[u8]) {
    let prepared = prepare_layer_buffer(slot_id, bytes).expect("valid buffer");
    scene
        .attach_buffer(layer, slot_id, Some(Arc::new(prepared)))
        .expect("slot fits");
}

/// Attach a symbol geometry.
pub fn attach_symbol(scene: &mut Scene, layer: NodeId, bytes: &[u8]) {
    attach(scene, layer, slot::GEOMETRY, bytes);
}

/// Set every `(key, value)` on `node`.
pub fn set_all(scene: &mut Scene, node: NodeId, attrs: &[(&str, &str)]) {
    for (k, v) in attrs {
        scene.set_attr(node, k, v);
    }
}

/// Premultiplied RGBA of pixel `(x, y)`.
pub fn rgba_at(pixels: &[u8], width: usize, x: usize, y: usize) -> [u8; 4] {
    let i = (y * width + x) * 4;
    [pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]]
}

/// The IBM Plex Sans Bold fixture, for deterministic text.
pub fn fixture_font() -> Vec<u8> {
    std::fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../tests/fixtures/fonts/IBMPlexSans-Bold.ttf"
    ))
    .expect("fixture font")
}
