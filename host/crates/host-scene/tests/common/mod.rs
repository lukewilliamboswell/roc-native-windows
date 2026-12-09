//! Shared helpers for canvas tests.

use host_scene::{NodeId, Scene};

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
