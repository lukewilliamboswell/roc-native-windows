//! Binary column buffers for `prim-layer` (service kind `121`).
//!
//! Roc ships large per-mark columns and geometry as raw little-endian bytes
//! addressed by `(layer, slot)`. [`prepare_layer_buffer`] validates and
//! decodes one slot's bytes off the UI thread; the scene then attaches the
//! shared result with [`crate::Scene::attach_buffer`]. Invalid bytes yield a
//! typed [`BufferErrorCode`] and never panic.

use std::sync::Arc;

use crate::geometry::{GeometryError, MAX_BUFFER_BYTES, PreparedGeometry};

/// Highest valid `prim-layer` slot.
pub const MAX_LAYER_SLOT: u16 = 17;

/// `prim-layer` slot ids (see the slot table in the canvas docs).
pub mod slot {
    /// `RGEO` v1 geometry (`shapes`) or symbol (`symbols`).
    pub const GEOMETRY: u16 = 0;
    /// Packed `0xRRGGBBAA` fill per mark.
    pub const FILL: u16 = 1;
    /// Packed `0xRRGGBBAA` stroke per mark.
    pub const STROKE: u16 = 2;
    /// `f32` x per vertex or mark.
    pub const X: u16 = 3;
    /// `f32` y per vertex or mark.
    pub const Y: u16 = 4;
    /// `f32` width per mark.
    pub const W: u16 = 5;
    /// `f32` height per mark.
    pub const H: u16 = 6;
    /// `u32` cumulative end vertex per polyline.
    pub const RUNS: u16 = 7;
    /// `f32` symbol size per mark.
    pub const SIZE: u16 = 8;
    /// `f32` symbol rotation (radians) per mark.
    pub const ROTATION: u16 = 9;
    /// `f32` opacity per mark.
    pub const OPACITY: u16 = 10;
    /// Visibility bitset, LSB first.
    pub const VISIBLE: u16 = 11;
    /// `u32` draw order permutation.
    pub const ORDER: u16 = 12;
    /// `u32` mark ids.
    pub const IDS: u16 = 13;
    /// UTF-8 string arena (labels or text).
    pub const LABELS: u16 = 14;
    /// `f32` stroke width (finite, `>= 0.0`) per mark.
    pub const STROKE_WIDTH: u16 = 15;
    /// `u32` dash palette index per mark.
    pub const STROKE_DASH: u16 = 16;
    /// `u32` symbol atlas feature index per mark.
    pub const SYMBOL_INDEX: u16 = 17;
}

/// Why a buffer update was refused (`buffer-error` payload word).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum BufferErrorCode {
    /// Larger than [`MAX_BUFFER_BYTES`] or a geometry limit.
    TooLarge,
    /// Malformed bytes or a column whose length disagrees with the layer.
    InvalidBytes,
    /// No such slot.
    UnknownSlot,
    /// Encoding or format version the host does not support.
    Unsupported,
    /// A NaN or infinite coordinate.
    NonFinite,
    /// The bytes could not be read (missing asset or file).
    Unreadable,
}

impl BufferErrorCode {
    /// Wire word used in `buffer-error` payloads (`<slot>:<word>`).
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::TooLarge => "too-large",
            Self::InvalidBytes => "invalid-bytes",
            Self::UnknownSlot => "unknown-slot",
            Self::Unsupported => "unsupported",
            Self::NonFinite => "non-finite",
            Self::Unreadable => "unreadable",
        }
    }
}

impl From<GeometryError> for BufferErrorCode {
    fn from(error: GeometryError) -> Self {
        match error {
            GeometryError::TooLarge => Self::TooLarge,
            GeometryError::NonFinite(_) => Self::NonFinite,
            GeometryError::UnsupportedVersion(_) => Self::Unsupported,
            _ => Self::InvalidBytes,
        }
    }
}

/// One decoded slot, shared between scenes and deduplicated by content.
#[derive(Clone, Debug)]
pub enum PreparedBuffer {
    /// Slot 0.
    Geometry(Arc<PreparedGeometry>),
    /// Slots 1 and 2: packed `0xRRGGBBAA`.
    Colors(Arc<[u32]>),
    /// Slots 3–6, 8–10, and 15.
    Floats(Arc<[f32]>),
    /// Slots 7, 12, 13, 16, and 17.
    Indices(Arc<[u32]>),
    /// Slot 11: LSB-first bitset.
    Bits(Arc<[u8]>),
    /// Slot 14.
    Strings(Arc<[String]>),
}

impl PreparedBuffer {
    /// Bytes of decoded payload, for pressure accounting.
    #[must_use]
    pub fn approx_bytes(&self) -> usize {
        match self {
            Self::Geometry(g) => g.vertex_count() * 16 + g.feature_count() * 64,
            Self::Colors(v) | Self::Indices(v) => v.len() * 4,
            Self::Floats(v) => v.len() * 4,
            Self::Bits(v) => v.len(),
            Self::Strings(v) => v.iter().map(String::len).sum(),
        }
    }
}

/// Validate and decode the raw bytes for `slot`.
///
/// # Errors
///
/// [`BufferErrorCode::UnknownSlot`] past slot 17, `TooLarge` past 32 MiB,
/// `InvalidBytes` for a length that is not a whole number of elements,
/// negative stroke widths, or a malformed arena, `NonFinite` for NaN or
/// infinite floats, and the mapped geometry error for slot 0.
pub fn prepare_layer_buffer(slot: u16, bytes: &[u8]) -> Result<PreparedBuffer, BufferErrorCode> {
    if slot > MAX_LAYER_SLOT {
        return Err(BufferErrorCode::UnknownSlot);
    }
    if bytes.len() > MAX_BUFFER_BYTES {
        return Err(BufferErrorCode::TooLarge);
    }
    match slot {
        slot::GEOMETRY => Ok(PreparedBuffer::Geometry(Arc::new(
            PreparedGeometry::decode(bytes)?,
        ))),
        slot::FILL | slot::STROKE => Ok(PreparedBuffer::Colors(words(bytes)?.into())),
        slot::RUNS | slot::ORDER | slot::IDS | slot::STROKE_DASH | slot::SYMBOL_INDEX => {
            Ok(PreparedBuffer::Indices(words(bytes)?.into()))
        }
        slot::VISIBLE => Ok(PreparedBuffer::Bits(bytes.into())),
        slot::LABELS => Ok(PreparedBuffer::Strings(string_arena(bytes)?.into())),
        slot::STROKE_WIDTH => {
            let floats: Vec<f32> = words(bytes)?.into_iter().map(f32::from_bits).collect();
            if floats.iter().any(|f| !f.is_finite()) {
                return Err(BufferErrorCode::NonFinite);
            }
            if floats.iter().any(|&f| f < 0.0) {
                return Err(BufferErrorCode::InvalidBytes);
            }
            Ok(PreparedBuffer::Floats(floats.into()))
        }
        _ => {
            let floats: Vec<f32> = words(bytes)?.into_iter().map(f32::from_bits).collect();
            if floats.iter().any(|f| !f.is_finite()) {
                return Err(BufferErrorCode::NonFinite);
            }
            Ok(PreparedBuffer::Floats(floats.into()))
        }
    }
}

fn words(bytes: &[u8]) -> Result<Vec<u32>, BufferErrorCode> {
    if !bytes.len().is_multiple_of(4) {
        return Err(BufferErrorCode::InvalidBytes);
    }
    Ok(bytes
        .as_chunks::<4>()
        .0
        .iter()
        .map(|c| u32::from_le_bytes(*c))
        .collect())
}

/// `u32 count`, `[u32 offset; count + 1]` (non-decreasing, last == arena
/// length), then the UTF-8 arena.
fn string_arena(bytes: &[u8]) -> Result<Vec<String>, BufferErrorCode> {
    let read = |at: usize| -> Result<usize, BufferErrorCode> {
        let end = at.checked_add(4).ok_or(BufferErrorCode::InvalidBytes)?;
        let b = bytes.get(at..end).ok_or(BufferErrorCode::InvalidBytes)?;
        usize::try_from(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
            .map_err(|_| BufferErrorCode::InvalidBytes)
    };
    let count = read(0)?;
    let table_len = count
        .checked_add(1)
        .and_then(|n| n.checked_mul(4))
        .ok_or(BufferErrorCode::InvalidBytes)?;
    let arena_start = table_len
        .checked_add(4)
        .ok_or(BufferErrorCode::InvalidBytes)?;
    let arena = bytes
        .get(arena_start..)
        .ok_or(BufferErrorCode::InvalidBytes)?;
    let mut out = Vec::with_capacity(count.min(arena.len() + 1));
    let mut prev = read(4)?;
    if prev != 0 {
        return Err(BufferErrorCode::InvalidBytes);
    }
    for i in 0..count {
        let next = read(8 + i * 4)?;
        let text = arena.get(prev..next).ok_or(BufferErrorCode::InvalidBytes)?;
        out.push(
            std::str::from_utf8(text)
                .map_err(|_| BufferErrorCode::InvalidBytes)?
                .to_owned(),
        );
        prev = next;
    }
    if prev != arena.len() {
        return Err(BufferErrorCode::InvalidBytes);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn arena(strings: &[&str]) -> Vec<u8> {
        let mut out = (strings.len() as u32).to_le_bytes().to_vec();
        let mut offset = 0u32;
        out.extend(offset.to_le_bytes());
        for s in strings {
            offset += s.len() as u32;
            out.extend(offset.to_le_bytes());
        }
        for s in strings {
            out.extend(s.as_bytes());
        }
        out
    }

    #[test]
    fn columns_decode_little_endian() {
        let bytes: Vec<u8> = [1.5f32, -2.0]
            .iter()
            .flat_map(|f| f.to_le_bytes())
            .collect();
        let Ok(PreparedBuffer::Floats(xs)) = prepare_layer_buffer(slot::X, &bytes) else {
            panic!("floats");
        };
        assert_eq!(&*xs, &[1.5, -2.0]);
        let Ok(PreparedBuffer::Colors(c)) =
            prepare_layer_buffer(slot::FILL, &0xFF00_80FFu32.to_le_bytes())
        else {
            panic!("colors");
        };
        assert_eq!(&*c, &[0xFF00_80FF]);
        let Ok(PreparedBuffer::Strings(s)) =
            prepare_layer_buffer(slot::LABELS, &arena(&["a", "", "東京"]))
        else {
            panic!("strings");
        };
        assert_eq!(&*s, &["a".to_owned(), String::new(), "東京".to_owned()]);
        let sw_bytes: Vec<u8> = [0.0f32, 1.5, 4.0]
            .iter()
            .flat_map(|f| f.to_le_bytes())
            .collect();
        let Ok(PreparedBuffer::Floats(sw)) = prepare_layer_buffer(slot::STROKE_WIDTH, &sw_bytes)
        else {
            panic!("stroke width floats");
        };
        assert_eq!(&*sw, &[0.0, 1.5, 4.0]);
        let idx_bytes: Vec<u8> = [0u32, 2, 1].iter().flat_map(|v| v.to_le_bytes()).collect();
        let Ok(PreparedBuffer::Indices(di)) = prepare_layer_buffer(slot::STROKE_DASH, &idx_bytes)
        else {
            panic!("stroke dash indices");
        };
        assert_eq!(&*di, &[0, 2, 1]);
        let Ok(PreparedBuffer::Indices(si)) = prepare_layer_buffer(slot::SYMBOL_INDEX, &idx_bytes)
        else {
            panic!("symbol indices");
        };
        assert_eq!(&*si, &[0, 2, 1]);
    }

    #[test]
    fn bad_buffers_are_typed_errors() {
        assert_eq!(
            prepare_layer_buffer(18, &[]).unwrap_err(),
            BufferErrorCode::UnknownSlot
        );
        assert_eq!(
            prepare_layer_buffer(slot::STROKE_WIDTH, &(-0.5f32).to_le_bytes()).unwrap_err(),
            BufferErrorCode::InvalidBytes
        );
        assert_eq!(
            prepare_layer_buffer(slot::STROKE_WIDTH, &f32::INFINITY.to_le_bytes()).unwrap_err(),
            BufferErrorCode::NonFinite
        );
        assert_eq!(
            prepare_layer_buffer(slot::X, &[0; 3]).unwrap_err(),
            BufferErrorCode::InvalidBytes
        );
        assert_eq!(
            prepare_layer_buffer(slot::Y, &f32::NAN.to_le_bytes()).unwrap_err(),
            BufferErrorCode::NonFinite
        );
        assert_eq!(
            prepare_layer_buffer(slot::GEOMETRY, b"nope").unwrap_err(),
            BufferErrorCode::InvalidBytes
        );
        let mut bad = arena(&["ab"]);
        bad[8] = 9;
        assert_eq!(
            prepare_layer_buffer(slot::LABELS, &bad).unwrap_err(),
            BufferErrorCode::InvalidBytes
        );
    }

    proptest! {
        #[test]
        fn arbitrary_bytes_never_panic(slot in 0u16..24, bytes in proptest::collection::vec(any::<u8>(), 0..256)) {
            let _ = prepare_layer_buffer(slot, &bytes);
        }
    }
}
