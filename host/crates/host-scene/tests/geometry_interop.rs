//! The canonical `RGEO` v1 vector that `platform/Geometry.roc` pins in its
//! expects decodes to the same triangle on the host.

use host_scene::PreparedGeometry;
use kurbo::{PathEl, Point, Rect};

/// Byte-for-byte the `canonical` list in `platform/Geometry.roc`.
const CANONICAL: [u8; 132] = {
    let mut b = [0u8; 132];
    let head = [82, 71, 69, 79, 1, 0, 1, 0];
    let mut i = 0;
    while i < 8 {
        b[i] = head[i];
        i += 1;
    }
    // scale_x = scale_y = 1.0 (offsets stay 0.0).
    b[14] = 0xF0;
    b[15] = 0x3F;
    b[22] = 0xF0;
    b[23] = 0x3F;
    // feature_count 1, verb_count 4, coord_count 3.
    b[40] = 1;
    b[44] = 4;
    b[48] = 3;
    // LOD 0: threshold 0.0, start 0, len 1.
    b[68] = 1;
    // Feature: id 7, verbs 0..4, coords from 0, box (0, 0)-(10, 10).
    b[72] = 7;
    b[80] = 4;
    b[98] = 0x20;
    b[99] = 0x41;
    b[102] = 0x20;
    b[103] = 0x41;
    // Verbs: MoveTo, LineTo, LineTo, Close.
    b[105] = 1;
    b[106] = 1;
    b[107] = 4;
    // Coords (0, 0), (10, 0), (0, 10).
    b[118] = 0x20;
    b[119] = 0x41;
    b[130] = 0x20;
    b[131] = 0x41;
    b
};

#[test]
fn the_roc_canonical_triangle_decodes() {
    let geometry = PreparedGeometry::decode(&CANONICAL).expect("canonical RGEO decodes");
    assert_eq!(geometry.feature_count(), 1);
    assert_eq!(geometry.vertex_count(), 3);
    assert_eq!(geometry.bounds(), Rect::new(0.0, 0.0, 10.0, 10.0));
    let feature = &geometry.features()[0];
    assert_eq!(feature.id, 7);
    assert_eq!(
        feature.path.elements(),
        [
            PathEl::MoveTo(Point::new(0.0, 0.0)),
            PathEl::LineTo(Point::new(10.0, 0.0)),
            PathEl::LineTo(Point::new(0.0, 10.0)),
            PathEl::ClosePath,
        ]
    );
}
