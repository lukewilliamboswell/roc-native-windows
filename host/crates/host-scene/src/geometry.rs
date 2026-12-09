//! `RGEO` v1 geometry resource decoding and preparation.
//!
//! An `RGEO` buffer holds planar vector features (paths) at one or more levels
//! of detail, plus an optional packed R-tree over the LOD-0 boxes. Decoding
//! validates every byte with checked arithmetic before trusting any count, so
//! hostile input yields a typed [`GeometryError`] and never panics or
//! allocates more than the buffer itself justifies.
//!
//! Layout (little-endian): 60-byte header | LOD table (`lod_count * 12`) |
//! feature table (`total_features * 32`) | verbs (`verb_count` bytes) |
//! coordinates (everything up to the index) | index (`index_len` bytes).

use std::collections::HashMap;
use std::collections::HashSet;
use std::fmt;

use kurbo::{BezPath, PathEl, Point, Rect, Shape};

use crate::spatial::SpatialIndex;

/// Largest accepted `RGEO` buffer (32 MiB).
pub const MAX_BUFFER_BYTES: usize = 32 * 1024 * 1024;
/// Largest LOD-0 `feature_count`.
pub const MAX_FEATURES: u32 = 1_000_000;
/// Largest `coord_count`, and the most coordinate pairs decoded across all LODs.
pub const MAX_VERTICES: u32 = 4_000_000;
/// Largest `verb_count`, and the most verbs decoded across all LODs.
pub const MAX_VERBS: u32 = 4_000_000;
/// Largest `lod_count`.
pub const MAX_LODS: u8 = 8;
/// Largest feature-table entry count summed over all LODs.
pub const MAX_TOTAL_FEATURES: u32 = 8_000_000;
/// Byte length of the fixed header.
pub const HEADER_LEN: usize = 60;
/// Byte length of one LOD-table entry.
pub const LOD_ENTRY_LEN: usize = 12;
/// Byte length of one feature-table entry.
pub const FEATURE_ENTRY_LEN: usize = 32;
/// Header magic.
pub const MAGIC: [u8; 4] = *b"RGEO";
/// The only supported format version.
pub const VERSION: u8 = 1;
/// `coord_kind`: raw little-endian `(f32 x, f32 y)` pairs.
pub const COORD_KIND_F32: u8 = 0;
/// `coord_kind`: LEB128 varints of zigzag `i32` deltas, reset at each `MoveTo`.
pub const COORD_KIND_VARINT: u8 = 1;
/// `flags` bit: a packed flatbush R-tree trails the buffer.
pub const FLAG_PACKED_RTREE: u8 = 1;
/// Relative tolerance by which tight curve bounds may exceed the declared bbox.
pub const BBOX_TOLERANCE: f64 = 1e-4;

/// Verb byte: start a subpath (1 pair).
pub const VERB_MOVE_TO: u8 = 0;
/// Verb byte: straight line (1 pair).
pub const VERB_LINE_TO: u8 = 1;
/// Verb byte: quadratic Bézier (2 pairs).
pub const VERB_QUAD_TO: u8 = 2;
/// Verb byte: cubic Bézier (3 pairs).
pub const VERB_CUBIC_TO: u8 = 3;
/// Verb byte: close the subpath (0 pairs).
pub const VERB_CLOSE: u8 = 4;

/// Typed `RGEO` decode failure.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GeometryError {
    /// A size limit was exceeded.
    TooLarge,
    /// A coordinate or bbox of the feature with this id is NaN or infinite.
    NonFinite(u32),
    /// The feature with this id has no verbs.
    EmptyFeature(u32),
    /// The feature with this id (or a subpath after `Close`) does not start with `MoveTo`.
    MissingMoveTo(u32),
    /// This feature id occurs twice within one LOD.
    DuplicateId(u32),
    /// Structurally malformed bytes.
    InvalidBytes,
    /// The header names this unsupported version.
    UnsupportedVersion(u8),
}

impl GeometryError {
    /// Short wire code word reported back to Roc.
    #[must_use]
    pub const fn code_word(self) -> &'static str {
        match self {
            Self::TooLarge => "too-large",
            Self::NonFinite(_) => "non-finite",
            Self::EmptyFeature(_)
            | Self::MissingMoveTo(_)
            | Self::DuplicateId(_)
            | Self::InvalidBytes => "invalid-bytes",
            Self::UnsupportedVersion(_) => "unsupported",
        }
    }
}

impl fmt::Display for GeometryError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::TooLarge => f.write_str("geometry exceeds a size limit"),
            Self::NonFinite(id) => write!(f, "feature {id} has a non-finite coordinate"),
            Self::EmptyFeature(id) => write!(f, "feature {id} has no verbs"),
            Self::MissingMoveTo(id) => write!(f, "feature {id} has a subpath without MoveTo"),
            Self::DuplicateId(id) => write!(f, "feature id {id} is duplicated"),
            Self::InvalidBytes => f.write_str("malformed RGEO bytes"),
            Self::UnsupportedVersion(v) => write!(f, "unsupported RGEO version {v}"),
        }
    }
}

impl std::error::Error for GeometryError {}

/// One decoded feature: its id, world-space path, and tight curve bounds.
#[derive(Clone, Debug, PartialEq)]
pub struct PreparedFeature {
    /// Stable feature id (unique within its LOD).
    pub id: u32,
    /// World-space path.
    pub path: BezPath,
    /// Tight curve bounds of `path` (point bounds when it has no segments).
    pub bbox: Rect,
}

/// One level of detail.
#[derive(Clone, Debug, PartialEq)]
pub struct PreparedLod {
    /// This LOD is drawn when `world_units_per_px >= max_world_per_px`
    /// (and no coarser LOD qualifies).
    pub max_world_per_px: f64,
    /// Features in table order.
    pub features: Vec<PreparedFeature>,
}

/// Validated, decoded geometry ready for drawing and picking.
#[derive(Clone, Debug)]
pub struct PreparedGeometry {
    lods: Vec<PreparedLod>,
    lod0_ids: HashMap<u32, usize>,
    vertex_count: usize,
    bounds: Rect,
    index: SpatialIndex,
}

impl PreparedGeometry {
    /// Decodes and validates an `RGEO` v1 buffer.
    ///
    /// # Errors
    ///
    /// Returns the first [`GeometryError`] found; see the module docs for the
    /// format and limits.
    pub fn decode(bytes: &[u8]) -> Result<Self, GeometryError> {
        if bytes.len() > MAX_BUFFER_BYTES {
            return Err(GeometryError::TooLarge);
        }
        let header = Header::parse(bytes)?;
        let raw_lods = parse_lod_table(bytes, &header)?;
        let total_features = raw_lods
            .last()
            .map_or(Some(0), |l| l.start.checked_add(l.len))
            .ok_or(GeometryError::InvalidBytes)?;
        let layout = Layout::compute(bytes.len(), &header, total_features)?;
        let feature_table = slice(bytes, layout.features_start, layout.verbs_start)?;
        let verbs = slice(bytes, layout.verbs_start, layout.coords_start)?;
        let coords = slice(bytes, layout.coords_start, layout.index_start)?;
        let index_bytes = slice(bytes, layout.index_start, bytes.len())?;

        let mut decoder = FeatureDecoder {
            header: &header,
            verbs,
            coords,
            decoded_verbs: 0,
            decoded_pairs: 0,
        };
        let mut lods = Vec::with_capacity(raw_lods.len());
        let mut lod0_ids: HashMap<u32, usize> = HashMap::new();
        for (lod_index, raw) in raw_lods.iter().enumerate() {
            // `Layout::compute` proved `total_features * 32` bytes exist.
            let mut features = Vec::with_capacity(raw.len);
            let mut seen: HashSet<u32> = HashSet::new();
            if lod_index == 0 {
                lod0_ids.reserve(raw.len);
            } else {
                seen.reserve(raw.len);
            }
            for k in 0..raw.len {
                let entry_index = raw
                    .start
                    .checked_add(k)
                    .ok_or(GeometryError::InvalidBytes)?;
                let entry = FeatureEntry::parse(feature_table, entry_index)?;
                if lod_index == 0 {
                    if lod0_ids.insert(entry.id, k).is_some() {
                        return Err(GeometryError::DuplicateId(entry.id));
                    }
                } else {
                    if !lod0_ids.contains_key(&entry.id) {
                        return Err(GeometryError::InvalidBytes);
                    }
                    if !seen.insert(entry.id) {
                        return Err(GeometryError::DuplicateId(entry.id));
                    }
                }
                features.push(decoder.decode_feature(&entry)?);
            }
            lods.push(PreparedLod {
                max_world_per_px: raw.threshold,
                features,
            });
        }

        let lod0_bboxes: Vec<Rect> = lods
            .first()
            .map(|l| l.features.iter().map(|f| f.bbox).collect())
            .unwrap_or_default();
        let bounds = lod0_bboxes
            .iter()
            .copied()
            .reduce(|a, b| a.union(b))
            .unwrap_or(Rect::ZERO);
        let index = if header.index_len > 0 {
            SpatialIndex::from_flatbush(index_bytes, &lod0_bboxes)
                .ok_or(GeometryError::InvalidBytes)?
        } else {
            SpatialIndex::build(&lod0_bboxes)
        };

        Ok(Self {
            lods,
            lod0_ids,
            vertex_count: decoder.decoded_pairs,
            bounds,
            index,
        })
    }

    /// Geometry with no features and a single empty LOD.
    #[must_use]
    pub fn empty() -> Self {
        Self {
            lods: vec![PreparedLod {
                max_world_per_px: 0.0,
                features: Vec::new(),
            }],
            lod0_ids: HashMap::new(),
            vertex_count: 0,
            bounds: Rect::ZERO,
            index: SpatialIndex::build(&[]),
        }
    }

    /// Number of LOD-0 features.
    #[must_use]
    pub fn feature_count(&self) -> usize {
        self.features().len()
    }

    /// Coordinate pairs decoded across all LODs.
    #[must_use]
    pub const fn vertex_count(&self) -> usize {
        self.vertex_count
    }

    /// Number of LODs (at least 1).
    #[must_use]
    pub fn lod_count(&self) -> usize {
        self.lods.len()
    }

    /// LOD-0 features in table order.
    #[must_use]
    pub fn features(&self) -> &[PreparedFeature] {
        self.lods.first().map_or(&[], |l| l.features.as_slice())
    }

    /// The LOD at `index`, if any.
    #[must_use]
    pub fn lod(&self, index: usize) -> Option<&PreparedLod> {
        self.lods.get(index)
    }

    /// Index of the coarsest LOD whose threshold is `<= world_units_per_px`.
    ///
    /// NaN and negative inputs select LOD 0.
    #[must_use]
    pub fn select_lod(&self, world_units_per_px: f64) -> usize {
        if world_units_per_px.is_nan() || world_units_per_px < 0.0 {
            return 0;
        }
        self.lods
            .iter()
            .rposition(|l| world_units_per_px >= l.max_world_per_px)
            .unwrap_or(0)
    }

    /// LOD-0 position of the feature with `id`.
    #[must_use]
    pub fn lod0_index_of(&self, id: u32) -> Option<usize> {
        self.lod0_ids.get(&id).copied()
    }

    /// Union of the LOD-0 bboxes (`Rect::ZERO` when there are none).
    #[must_use]
    pub const fn bounds(&self) -> Rect {
        self.bounds
    }

    /// Spatial index over the LOD-0 bboxes (item `i` is LOD-0 feature `i`).
    #[must_use]
    pub const fn index(&self) -> &SpatialIndex {
        &self.index
    }

    /// Appends the LOD-0 positions whose bbox intersects `rect` (closed
    /// intervals), each once, in ascending order.
    pub fn query(&self, rect: Rect, out: &mut Vec<u32>) {
        self.index.query(rect, out);
    }
}

fn slice(bytes: &[u8], start: usize, end: usize) -> Result<&[u8], GeometryError> {
    bytes.get(start..end).ok_or(GeometryError::InvalidBytes)
}

fn read_array<const N: usize>(bytes: &[u8], at: usize) -> Result<[u8; N], GeometryError> {
    let end = at.checked_add(N).ok_or(GeometryError::InvalidBytes)?;
    let s = bytes.get(at..end).ok_or(GeometryError::InvalidBytes)?;
    <[u8; N]>::try_from(s).map_err(|_| GeometryError::InvalidBytes)
}

fn read_u8(bytes: &[u8], at: usize) -> Result<u8, GeometryError> {
    bytes.get(at).copied().ok_or(GeometryError::InvalidBytes)
}

fn read_u32(bytes: &[u8], at: usize) -> Result<u32, GeometryError> {
    read_array::<4>(bytes, at).map(u32::from_le_bytes)
}

fn read_f32(bytes: &[u8], at: usize) -> Result<f32, GeometryError> {
    read_array::<4>(bytes, at).map(f32::from_le_bytes)
}

fn read_f64(bytes: &[u8], at: usize) -> Result<f64, GeometryError> {
    read_array::<8>(bytes, at).map(f64::from_le_bytes)
}

fn to_usize(v: u32) -> Result<usize, GeometryError> {
    usize::try_from(v).map_err(|_| GeometryError::TooLarge)
}

/// Validated header fields.
#[derive(Clone, Copy, Debug)]
struct Header {
    coord_kind: u8,
    lod_count: u8,
    scale_x: f64,
    scale_y: f64,
    offset_x: f64,
    offset_y: f64,
    feature_count: usize,
    verb_count: usize,
    coord_count: usize,
    index_len: usize,
}

impl Header {
    fn parse(bytes: &[u8]) -> Result<Self, GeometryError> {
        if bytes.len() < HEADER_LEN {
            return Err(GeometryError::InvalidBytes);
        }
        if read_array::<4>(bytes, 0)? != MAGIC {
            return Err(GeometryError::InvalidBytes);
        }
        let version = read_u8(bytes, 4)?;
        if version != VERSION {
            return Err(GeometryError::UnsupportedVersion(version));
        }
        let coord_kind = read_u8(bytes, 5)?;
        let lod_count = read_u8(bytes, 6)?;
        let flags = read_u8(bytes, 7)?;
        let scale_x = read_f64(bytes, 8)?;
        let scale_y = read_f64(bytes, 16)?;
        let offset_x = read_f64(bytes, 24)?;
        let offset_y = read_f64(bytes, 32)?;
        let feature_count = read_u32(bytes, 40)?;
        let verb_count = read_u32(bytes, 44)?;
        let coord_count = read_u32(bytes, 48)?;
        let index_len = read_u32(bytes, 52)?;
        let reserved = read_u32(bytes, 56)?;

        if coord_kind != COORD_KIND_F32 && coord_kind != COORD_KIND_VARINT {
            return Err(GeometryError::InvalidBytes);
        }
        if flags & !FLAG_PACKED_RTREE != 0 || reserved != 0 {
            return Err(GeometryError::InvalidBytes);
        }
        if (flags & FLAG_PACKED_RTREE != 0) != (index_len > 0) {
            return Err(GeometryError::InvalidBytes);
        }
        if lod_count == 0 {
            return Err(GeometryError::InvalidBytes);
        }
        if lod_count > MAX_LODS {
            return Err(GeometryError::TooLarge);
        }
        let scale_ok = |s: f64| s.is_finite() && s > 0.0;
        if !scale_ok(scale_x)
            || !scale_ok(scale_y)
            || !offset_x.is_finite()
            || !offset_y.is_finite()
        {
            return Err(GeometryError::InvalidBytes);
        }
        if feature_count > MAX_FEATURES || verb_count > MAX_VERBS || coord_count > MAX_VERTICES {
            return Err(GeometryError::TooLarge);
        }

        Ok(Self {
            coord_kind,
            lod_count,
            scale_x,
            scale_y,
            offset_x,
            offset_y,
            feature_count: to_usize(feature_count)?,
            verb_count: to_usize(verb_count)?,
            coord_count: to_usize(coord_count)?,
            index_len: to_usize(index_len)?,
        })
    }

    fn world(&self, x: f64, y: f64) -> Point {
        Point::new(
            x * self.scale_x + self.offset_x,
            y * self.scale_y + self.offset_y,
        )
    }
}

/// One validated LOD-table entry.
#[derive(Clone, Copy, Debug)]
struct RawLod {
    threshold: f64,
    start: usize,
    len: usize,
}

fn parse_lod_table(bytes: &[u8], header: &Header) -> Result<Vec<RawLod>, GeometryError> {
    let mut lods: Vec<RawLod> = Vec::with_capacity(usize::from(header.lod_count));
    let mut total: u64 = 0;
    for i in 0..usize::from(header.lod_count) {
        let at = HEADER_LEN + i * LOD_ENTRY_LEN;
        let threshold = f64::from(read_f32(bytes, at)?);
        let start = to_usize(read_u32(bytes, at + 4)?)?;
        let len_u32 = read_u32(bytes, at + 8)?;
        let len = to_usize(len_u32)?;
        if !threshold.is_finite() || threshold < 0.0 {
            return Err(GeometryError::InvalidBytes);
        }
        match lods.last() {
            None => {
                if threshold != 0.0 || start != 0 || len != header.feature_count {
                    return Err(GeometryError::InvalidBytes);
                }
            }
            Some(prev) => {
                let expected = prev
                    .start
                    .checked_add(prev.len)
                    .ok_or(GeometryError::InvalidBytes)?;
                if threshold <= prev.threshold || start != expected {
                    return Err(GeometryError::InvalidBytes);
                }
            }
        }
        total += u64::from(len_u32);
        if total > u64::from(MAX_TOTAL_FEATURES) {
            return Err(GeometryError::TooLarge);
        }
        lods.push(RawLod {
            // Normalize LOD 0's `-0.0` to `0.0`.
            threshold: if i == 0 { 0.0 } else { threshold },
            start,
            len,
        });
    }
    Ok(lods)
}

/// Byte offsets of each section, proven to lie within the buffer.
#[derive(Clone, Copy, Debug)]
struct Layout {
    features_start: usize,
    verbs_start: usize,
    coords_start: usize,
    index_start: usize,
}

impl Layout {
    fn compute(len: usize, header: &Header, total_features: usize) -> Result<Self, GeometryError> {
        let bad = GeometryError::InvalidBytes;
        let features_start = usize::from(header.lod_count)
            .checked_mul(LOD_ENTRY_LEN)
            .and_then(|v| v.checked_add(HEADER_LEN))
            .ok_or(bad)?;
        let verbs_start = total_features
            .checked_mul(FEATURE_ENTRY_LEN)
            .and_then(|v| v.checked_add(features_start))
            .ok_or(bad)?;
        let coords_start = verbs_start.checked_add(header.verb_count).ok_or(bad)?;
        let fixed_and_index = coords_start.checked_add(header.index_len).ok_or(bad)?;
        if fixed_and_index > len {
            return Err(bad);
        }
        let index_start = len - header.index_len;
        let coords_len = index_start - coords_start;
        if header.coord_kind == COORD_KIND_F32
            && Some(coords_len) != header.coord_count.checked_mul(8)
        {
            return Err(bad);
        }
        Ok(Self {
            features_start,
            verbs_start,
            coords_start,
            index_start,
        })
    }
}

/// One raw feature-table entry.
#[derive(Clone, Copy, Debug)]
struct FeatureEntry {
    id: u32,
    verb_start: usize,
    verb_len: usize,
    coord_start: usize,
    declared: [f32; 4],
}

impl FeatureEntry {
    fn parse(table: &[u8], entry_index: usize) -> Result<Self, GeometryError> {
        let at = entry_index
            .checked_mul(FEATURE_ENTRY_LEN)
            .ok_or(GeometryError::InvalidBytes)?;
        let entry = read_array::<FEATURE_ENTRY_LEN>(table, at)?;
        Ok(Self {
            id: read_u32(&entry, 0)?,
            verb_start: to_usize(read_u32(&entry, 4)?)?,
            verb_len: to_usize(read_u32(&entry, 8)?)?,
            coord_start: to_usize(read_u32(&entry, 12)?)?,
            declared: [
                read_f32(&entry, 16)?,
                read_f32(&entry, 20)?,
                read_f32(&entry, 24)?,
                read_f32(&entry, 28)?,
            ],
        })
    }
}

const fn pairs_for(verb: u8) -> usize {
    match verb {
        VERB_MOVE_TO | VERB_LINE_TO => 1,
        VERB_QUAD_TO => 2,
        VERB_CUBIC_TO => 3,
        _ => 0,
    }
}

/// Decodes features while enforcing global decode budgets.
struct FeatureDecoder<'a> {
    header: &'a Header,
    verbs: &'a [u8],
    coords: &'a [u8],
    decoded_verbs: usize,
    decoded_pairs: usize,
}

impl FeatureDecoder<'_> {
    fn decode_feature(&mut self, entry: &FeatureEntry) -> Result<PreparedFeature, GeometryError> {
        let id = entry.id;
        let verb_end = entry
            .verb_start
            .checked_add(entry.verb_len)
            .ok_or(GeometryError::InvalidBytes)?;
        if verb_end > self.header.verb_count {
            return Err(GeometryError::InvalidBytes);
        }
        let verbs = slice(self.verbs, entry.verb_start, verb_end)?;
        if verbs.is_empty() {
            return Err(GeometryError::EmptyFeature(id));
        }

        // Structural pass: verb bytes, MoveTo placement, and pair count.
        let mut pairs = 0_usize;
        let mut needs_move = true;
        for &verb in verbs {
            if verb > VERB_CLOSE {
                return Err(GeometryError::InvalidBytes);
            }
            if needs_move && verb != VERB_MOVE_TO {
                return Err(GeometryError::MissingMoveTo(id));
            }
            needs_move = verb == VERB_CLOSE;
            pairs += pairs_for(verb);
        }

        // Budgets: overlapping verb/coord ranges must not multiply decode work.
        self.decoded_verbs = self
            .decoded_verbs
            .checked_add(verbs.len())
            .ok_or(GeometryError::TooLarge)?;
        if self.decoded_verbs > to_usize(MAX_VERBS)? {
            return Err(GeometryError::TooLarge);
        }
        let total_pairs = self
            .decoded_pairs
            .checked_add(pairs)
            .ok_or(GeometryError::TooLarge)?;
        if self.header.coord_kind == COORD_KIND_F32 {
            let pair_end = entry
                .coord_start
                .checked_add(pairs)
                .ok_or(GeometryError::InvalidBytes)?;
            if pair_end > self.header.coord_count {
                return Err(GeometryError::InvalidBytes);
            }
        } else if total_pairs > self.header.coord_count {
            return Err(GeometryError::InvalidBytes);
        }
        if total_pairs > to_usize(MAX_VERTICES)? {
            return Err(GeometryError::TooLarge);
        }
        self.decoded_pairs = total_pairs;

        // Declared bbox.
        let [min_x, min_y, max_x, max_y] = entry.declared;
        if !entry.declared.iter().all(|v| v.is_finite()) {
            return Err(GeometryError::NonFinite(id));
        }
        if min_x > max_x || min_y > max_y {
            return Err(GeometryError::InvalidBytes);
        }

        // Decode pass.
        let mut source = CoordSource::new(self.header.coord_kind, self.coords, entry.coord_start)?;
        let mut path = BezPath::with_capacity(verbs.len());
        for &verb in verbs {
            let is_move = verb == VERB_MOVE_TO;
            let mut pts = [Point::ZERO; 3];
            let n = pairs_for(verb);
            for (i, slot) in pts.iter_mut().take(n).enumerate() {
                let (x, y) = source.next_pair(is_move && i == 0, id)?;
                let p = self.header.world(x, y);
                if !p.is_finite() {
                    return Err(GeometryError::NonFinite(id));
                }
                *slot = p;
            }
            let [p0, p1, p2] = pts;
            match verb {
                VERB_MOVE_TO => path.move_to(p0),
                VERB_LINE_TO => path.line_to(p0),
                VERB_QUAD_TO => path.quad_to(p0, p1),
                VERB_CUBIC_TO => path.curve_to(p0, p1, p2),
                _ => path.close_path(),
            }
        }

        let bbox = tight_bounds(&path);
        if !(bbox.x0.is_finite()
            && bbox.y0.is_finite()
            && bbox.x1.is_finite()
            && bbox.y1.is_finite())
        {
            return Err(GeometryError::NonFinite(id));
        }
        let tol = |v: f64| BBOX_TOLERANCE * v.abs().max(1.0);
        let contains = f64::from(min_x) <= bbox.x0 + tol(bbox.x0)
            && f64::from(min_y) <= bbox.y0 + tol(bbox.y0)
            && f64::from(max_x) >= bbox.x1 - tol(bbox.x1)
            && f64::from(max_y) >= bbox.y1 - tol(bbox.y1);
        if !contains {
            return Err(GeometryError::InvalidBytes);
        }

        Ok(PreparedFeature { id, path, bbox })
    }
}

/// Tight curve bounds; point bounds when the path has no segments
/// (kurbo reports `Rect::ZERO` for a lone `MoveTo`).
fn tight_bounds(path: &BezPath) -> Rect {
    if path.segments().next().is_some() {
        return path.bounding_box();
    }
    let mut points = path.elements().iter().filter_map(|el| match *el {
        PathEl::MoveTo(p) | PathEl::LineTo(p) => Some(p),
        _ => None,
    });
    let Some(first) = points.next() else {
        return Rect::ZERO;
    };
    points.fold(Rect::from_points(first, first), |r, p| r.union_pt(p))
}

/// Sequential reader over the coordinate section for one feature.
enum CoordSource<'a> {
    F32 {
        data: &'a [u8],
        pair: usize,
    },
    Varint {
        data: &'a [u8],
        cursor: usize,
        x: i64,
        y: i64,
    },
}

impl<'a> CoordSource<'a> {
    fn new(kind: u8, data: &'a [u8], start: usize) -> Result<Self, GeometryError> {
        match kind {
            COORD_KIND_F32 => Ok(Self::F32 { data, pair: start }),
            COORD_KIND_VARINT => {
                if start > data.len() {
                    return Err(GeometryError::InvalidBytes);
                }
                Ok(Self::Varint {
                    data,
                    cursor: start,
                    x: 0,
                    y: 0,
                })
            }
            _ => Err(GeometryError::InvalidBytes),
        }
    }

    /// Next raw (pre-transform) pair; `reset` restarts the delta accumulator.
    fn next_pair(&mut self, reset: bool, id: u32) -> Result<(f64, f64), GeometryError> {
        match self {
            Self::F32 { data, pair } => {
                let at = pair.checked_mul(8).ok_or(GeometryError::InvalidBytes)?;
                let x = read_f32(data, at)?;
                let y = read_f32(data, at.checked_add(4).ok_or(GeometryError::InvalidBytes)?)?;
                *pair = pair.checked_add(1).ok_or(GeometryError::InvalidBytes)?;
                if !x.is_finite() || !y.is_finite() {
                    return Err(GeometryError::NonFinite(id));
                }
                Ok((f64::from(x), f64::from(y)))
            }
            Self::Varint { data, cursor, x, y } => {
                if reset {
                    *x = 0;
                    *y = 0;
                }
                let dx = zigzag(read_varint(data, cursor)?);
                let dy = zigzag(read_varint(data, cursor)?);
                *x = x
                    .checked_add(i64::from(dx))
                    .ok_or(GeometryError::InvalidBytes)?;
                *y = y
                    .checked_add(i64::from(dy))
                    .ok_or(GeometryError::InvalidBytes)?;
                // |accumulator| <= 2^31 * MAX_VERTICES < 2^53: exact in f64.
                Ok((*x as f64, *y as f64))
            }
        }
    }
}

/// Reads an unsigned LEB128 varint of at most 5 bytes that fits a `u32`.
fn read_varint(data: &[u8], cursor: &mut usize) -> Result<u32, GeometryError> {
    let mut value = 0_u32;
    for i in 0..5_u32 {
        let byte = read_u8(data, *cursor)?;
        *cursor += 1;
        let low = u32::from(byte & 0x7F);
        if i == 4 && (byte & 0x80 != 0 || low > 0x0F) {
            return Err(GeometryError::InvalidBytes);
        }
        value |= low << (7 * i);
        if byte & 0x80 == 0 {
            return Ok(value);
        }
    }
    Err(GeometryError::InvalidBytes)
}

/// Zigzag-decodes a `u32` into an `i32`.
const fn zigzag(n: u32) -> i32 {
    ((n >> 1) as i32) ^ -((n & 1) as i32)
}

/// Encodes an `i32` as zigzag (exposed for encoders and tests).
#[must_use]
pub const fn zigzag_encode(v: i32) -> u32 {
    ((v << 1) ^ (v >> 31)) as u32
}

/// Appends `v` as an unsigned LEB128 varint (exposed for encoders and tests).
pub fn write_varint(out: &mut Vec<u8>, mut v: u32) {
    loop {
        let low = (v & 0x7F) as u8;
        v >>= 7;
        if v == 0 {
            out.push(low);
            return;
        }
        out.push(low | 0x80);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::spatial::{build_flatbush, rects_intersect};
    use proptest::prelude::*;

    /// One feature for the test encoder: verbs plus absolute raw points
    /// (`f32` values for kind 0, integral `i32` values for kind 1).
    #[derive(Clone, Debug)]
    struct TestFeature {
        id: u32,
        verbs: Vec<u8>,
        pts: Vec<(f64, f64)>,
        bbox: Option<[f32; 4]>,
    }

    impl TestFeature {
        fn new(id: u32, verbs: &[u8], pts: &[(f64, f64)]) -> Self {
            Self {
                id,
                verbs: verbs.to_vec(),
                pts: pts.to_vec(),
                bbox: None,
            }
        }
    }

    /// Minimal test-only RGEO encoder.
    #[derive(Clone, Debug)]
    struct TestGeom {
        coord_kind: u8,
        scale: (f64, f64),
        offset: (f64, f64),
        lods: Vec<(f32, Vec<TestFeature>)>,
        with_index: bool,
    }

    impl TestGeom {
        fn new(coord_kind: u8, lods: Vec<(f32, Vec<TestFeature>)>) -> Self {
            Self {
                coord_kind,
                scale: (1.0, 1.0),
                offset: (0.0, 0.0),
                lods,
                with_index: false,
            }
        }

        fn world(&self, p: (f64, f64)) -> (f64, f64) {
            (
                p.0 * self.scale.0 + self.offset.0,
                p.1 * self.scale.1 + self.offset.1,
            )
        }

        /// Control-point hull, rounded outward to `f32`.
        fn auto_bbox(&self, f: &TestFeature) -> [f32; 4] {
            if f.pts.is_empty() {
                return [0.0; 4];
            }
            let mut b = [
                f64::INFINITY,
                f64::INFINITY,
                f64::NEG_INFINITY,
                f64::NEG_INFINITY,
            ];
            for &p in &f.pts {
                let (x, y) = self.world(p);
                b = [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)];
            }
            let down = |v: f64| {
                let f = v as f32;
                if f64::from(f) > v { f.next_down() } else { f }
            };
            let up = |v: f64| {
                let f = v as f32;
                if f64::from(f) < v { f.next_up() } else { f }
            };
            [down(b[0]), down(b[1]), up(b[2]), up(b[3])]
        }

        fn encode(&self) -> Vec<u8> {
            let mut lod_table = Vec::new();
            let mut feature_table = Vec::new();
            let mut verbs = Vec::new();
            let mut coords = Vec::new();
            let mut start = 0_u32;
            let mut coord_pairs = 0_u32;
            let mut lod0_boxes = Vec::new();
            for (li, (threshold, features)) in self.lods.iter().enumerate() {
                lod_table.extend_from_slice(&threshold.to_le_bytes());
                lod_table.extend_from_slice(&start.to_le_bytes());
                lod_table.extend_from_slice(&(features.len() as u32).to_le_bytes());
                start += features.len() as u32;
                for f in features {
                    let bbox = f.bbox.unwrap_or_else(|| self.auto_bbox(f));
                    if li == 0 {
                        lod0_boxes.push(Rect::new(
                            f64::from(bbox[0]),
                            f64::from(bbox[1]),
                            f64::from(bbox[2]),
                            f64::from(bbox[3]),
                        ));
                    }
                    let coord_start = if self.coord_kind == COORD_KIND_F32 {
                        coord_pairs
                    } else {
                        coords.len() as u32
                    };
                    feature_table.extend_from_slice(&f.id.to_le_bytes());
                    feature_table.extend_from_slice(&(verbs.len() as u32).to_le_bytes());
                    feature_table.extend_from_slice(&(f.verbs.len() as u32).to_le_bytes());
                    feature_table.extend_from_slice(&coord_start.to_le_bytes());
                    for v in bbox {
                        feature_table.extend_from_slice(&v.to_le_bytes());
                    }
                    verbs.extend_from_slice(&f.verbs);
                    let mut pts = f.pts.iter();
                    let mut acc = (0_i64, 0_i64);
                    for &verb in &f.verbs {
                        for i in 0..pairs_for(verb) {
                            let &(x, y) = pts.next().expect("test feature has enough points");
                            coord_pairs += 1;
                            if self.coord_kind == COORD_KIND_F32 {
                                coords.extend_from_slice(&(x as f32).to_le_bytes());
                                coords.extend_from_slice(&(y as f32).to_le_bytes());
                            } else {
                                if verb == VERB_MOVE_TO && i == 0 {
                                    acc = (0, 0);
                                }
                                let (ix, iy) = (x as i64, y as i64);
                                let dx = i32::try_from(ix - acc.0).expect("delta fits i32");
                                let dy = i32::try_from(iy - acc.1).expect("delta fits i32");
                                write_varint(&mut coords, zigzag_encode(dx));
                                write_varint(&mut coords, zigzag_encode(dy));
                                acc = (ix, iy);
                            }
                        }
                    }
                }
            }
            let index = if self.with_index {
                build_flatbush(&lod0_boxes, 16)
            } else {
                Vec::new()
            };
            let feature_count = self.lods.first().map_or(0, |l| l.1.len() as u32);
            let mut out = Vec::new();
            out.extend_from_slice(b"RGEO");
            out.push(VERSION);
            out.push(self.coord_kind);
            out.push(self.lods.len() as u8);
            out.push(u8::from(!index.is_empty()));
            for v in [self.scale.0, self.scale.1, self.offset.0, self.offset.1] {
                out.extend_from_slice(&v.to_le_bytes());
            }
            for v in [
                feature_count,
                verbs.len() as u32,
                coord_pairs,
                index.len() as u32,
                0,
            ] {
                out.extend_from_slice(&v.to_le_bytes());
            }
            out.extend_from_slice(&lod_table);
            out.extend_from_slice(&feature_table);
            out.extend_from_slice(&verbs);
            out.extend_from_slice(&coords);
            out.extend_from_slice(&index);
            out
        }
    }

    fn triangle(id: u32) -> TestFeature {
        TestFeature::new(id, &[0, 1, 1, 4], &[(0.0, 0.0), (10.0, 0.0), (0.0, 10.0)])
    }

    /// The canonical interop vector, built field by field.
    fn canonical() -> Vec<u8> {
        let mut b = Vec::new();
        b.extend_from_slice(b"RGEO"); // magic
        b.extend_from_slice(&[1, 0, 1, 0]); // version, coord_kind, lod_count, flags
        b.extend_from_slice(&1.0_f64.to_le_bytes()); // scale_x
        b.extend_from_slice(&1.0_f64.to_le_bytes()); // scale_y
        b.extend_from_slice(&0.0_f64.to_le_bytes()); // offset_x
        b.extend_from_slice(&0.0_f64.to_le_bytes()); // offset_y
        b.extend_from_slice(&1_u32.to_le_bytes()); // feature_count
        b.extend_from_slice(&4_u32.to_le_bytes()); // verb_count
        b.extend_from_slice(&3_u32.to_le_bytes()); // coord_count
        b.extend_from_slice(&0_u32.to_le_bytes()); // index_len
        b.extend_from_slice(&0_u32.to_le_bytes()); // reserved
        assert_eq!(b.len(), HEADER_LEN);
        b.extend_from_slice(&0.0_f32.to_le_bytes()); // LOD 0 max_world_per_px
        b.extend_from_slice(&0_u32.to_le_bytes()); // feature_table_start
        b.extend_from_slice(&1_u32.to_le_bytes()); // feature_table_len
        b.extend_from_slice(&7_u32.to_le_bytes()); // id
        b.extend_from_slice(&0_u32.to_le_bytes()); // verb_start
        b.extend_from_slice(&4_u32.to_le_bytes()); // verb_len
        b.extend_from_slice(&0_u32.to_le_bytes()); // coord_start
        for v in [0.0_f32, 0.0, 10.0, 10.0] {
            b.extend_from_slice(&v.to_le_bytes()); // bbox
        }
        b.extend_from_slice(&[0, 1, 1, 4]); // verbs
        for v in [0.0_f32, 0.0, 10.0, 0.0, 0.0, 10.0] {
            b.extend_from_slice(&v.to_le_bytes()); // coords
        }
        b
    }

    // Canonical-vector byte offsets.
    const LOD0_AT: usize = 60;
    const FEATURE_AT: usize = 72;
    const VERBS_AT: usize = 104;
    const COORDS_AT: usize = 108;

    fn put_u32(b: &mut [u8], at: usize, v: u32) {
        b[at..at + 4].copy_from_slice(&v.to_le_bytes());
    }

    fn put_f32(b: &mut [u8], at: usize, v: f32) {
        b[at..at + 4].copy_from_slice(&v.to_le_bytes());
    }

    fn put_f64(b: &mut [u8], at: usize, v: f64) {
        b[at..at + 8].copy_from_slice(&v.to_le_bytes());
    }

    fn decode_err(b: &[u8]) -> GeometryError {
        PreparedGeometry::decode(b).expect_err("decode should fail")
    }

    #[test]
    fn canonical_vector_decodes() {
        let bytes = canonical();
        assert_eq!(bytes.len(), 132);
        let geo = PreparedGeometry::decode(&bytes).expect("canonical vector decodes");
        assert_eq!(geo.feature_count(), 1);
        assert_eq!(geo.lod_count(), 1);
        assert_eq!(geo.vertex_count(), 3);
        let f = &geo.features()[0];
        assert_eq!(f.id, 7);
        assert_eq!(f.bbox, Rect::new(0.0, 0.0, 10.0, 10.0));
        assert_eq!(
            f.path.elements(),
            &[
                PathEl::MoveTo(Point::new(0.0, 0.0)),
                PathEl::LineTo(Point::new(10.0, 0.0)),
                PathEl::LineTo(Point::new(0.0, 10.0)),
                PathEl::ClosePath,
            ]
        );
        assert_eq!(geo.bounds(), Rect::new(0.0, 0.0, 10.0, 10.0));
        assert_eq!(geo.lod0_index_of(7), Some(0));
        assert_eq!(geo.lod0_index_of(8), None);
        assert!(matches!(geo.index(), SpatialIndex::Grid(_)));
        let mut out = Vec::new();
        geo.query(Rect::new(10.0, 10.0, 20.0, 20.0), &mut out);
        assert_eq!(out, vec![0]);
        out.clear();
        geo.query(Rect::new(10.5, 0.0, 20.0, 20.0), &mut out);
        assert!(out.is_empty());
        // The test encoder produces the identical bytes.
        let mut f = triangle(7);
        f.bbox = Some([0.0, 0.0, 10.0, 10.0]);
        assert_eq!(TestGeom::new(0, vec![(0.0, vec![f])]).encode(), bytes);
    }

    #[test]
    fn empty_geometry_is_valid() {
        let bytes = TestGeom::new(0, vec![(0.0, vec![])]).encode();
        assert_eq!(bytes.len(), HEADER_LEN + LOD_ENTRY_LEN);
        let geo = PreparedGeometry::decode(&bytes).expect("empty decodes");
        assert_eq!(geo.feature_count(), 0);
        assert_eq!(geo.vertex_count(), 0);
        assert_eq!(geo.bounds(), Rect::ZERO);
        assert!(geo.index().is_empty());
        let empty = PreparedGeometry::empty();
        assert_eq!(empty.lod_count(), 1);
        assert_eq!(empty.select_lod(100.0), 0);
        let mut out = Vec::new();
        empty.query(Rect::new(-1e9, -1e9, 1e9, 1e9), &mut out);
        assert!(out.is_empty());
    }

    #[test]
    fn code_words() {
        assert_eq!(GeometryError::TooLarge.code_word(), "too-large");
        assert_eq!(GeometryError::NonFinite(1).code_word(), "non-finite");
        assert_eq!(GeometryError::EmptyFeature(1).code_word(), "invalid-bytes");
        assert_eq!(GeometryError::MissingMoveTo(1).code_word(), "invalid-bytes");
        assert_eq!(GeometryError::DuplicateId(1).code_word(), "invalid-bytes");
        assert_eq!(GeometryError::InvalidBytes.code_word(), "invalid-bytes");
        assert_eq!(
            GeometryError::UnsupportedVersion(2).code_word(),
            "unsupported"
        );
    }

    #[test]
    fn too_large_errors() {
        assert_eq!(
            decode_err(&vec![0; MAX_BUFFER_BYTES + 1]),
            GeometryError::TooLarge
        );
        let mut b = canonical();
        b[6] = MAX_LODS + 1;
        assert_eq!(decode_err(&b), GeometryError::TooLarge);
        for (at, limit) in [(40, MAX_FEATURES), (44, MAX_VERBS), (48, MAX_VERTICES)] {
            let mut b = canonical();
            put_u32(&mut b, at, limit + 1);
            assert_eq!(decode_err(&b), GeometryError::TooLarge, "field at {at}");
        }
        // LOD lens summing past MAX_TOTAL_FEATURES.
        let mut b = TestGeom::new(
            0,
            vec![(0.0, vec![]), (1.0, vec![]), (2.0, vec![]), (3.0, vec![])],
        )
        .encode();
        for i in 1..4 {
            put_u32(&mut b, LOD0_AT + i * 12 + 4, (i as u32 - 1) * 3_000_000);
            put_u32(&mut b, LOD0_AT + i * 12 + 8, 3_000_000);
        }
        assert_eq!(decode_err(&b), GeometryError::TooLarge);
    }

    #[test]
    fn unsupported_version() {
        let mut b = canonical();
        b[4] = 2;
        assert_eq!(decode_err(&b), GeometryError::UnsupportedVersion(2));
        b[4] = 0;
        assert_eq!(decode_err(&b), GeometryError::UnsupportedVersion(0));
    }

    type Mutation = Box<dyn Fn(&mut Vec<u8>)>;

    fn assert_all_invalid(cases: Vec<(&str, Mutation)>) {
        for (name, mutate) in cases {
            let mut b = canonical();
            mutate(&mut b);
            assert_eq!(decode_err(&b), GeometryError::InvalidBytes, "{name}");
        }
    }

    #[test]
    fn header_invalid_bytes() {
        assert_all_invalid(vec![
            ("magic", Box::new(|b| b[0] = b'X')),
            ("short", Box::new(|b| b.truncate(HEADER_LEN - 1))),
            ("coord_kind", Box::new(|b| b[5] = 2)),
            ("lod_count 0", Box::new(|b| b[6] = 0)),
            ("flags bit 1", Box::new(|b| b[7] = 2)),
            ("flags bit 7", Box::new(|b| b[7] = 0x80)),
            ("flags bit 0 without index", Box::new(|b| b[7] = 1)),
            ("reserved", Box::new(|b| put_u32(b, 56, 1))),
            ("scale 0", Box::new(|b| put_f64(b, 8, 0.0))),
            ("scale negative", Box::new(|b| put_f64(b, 16, -1.0))),
            ("scale NaN", Box::new(|b| put_f64(b, 8, f64::NAN))),
            ("scale inf", Box::new(|b| put_f64(b, 16, f64::INFINITY))),
            ("offset inf", Box::new(|b| put_f64(b, 32, f64::INFINITY))),
            ("offset NaN", Box::new(|b| put_f64(b, 24, f64::NAN))),
            ("index_len without flag", Box::new(|b| put_u32(b, 52, 4))),
            ("lod0 threshold", Box::new(|b| put_f32(b, LOD0_AT, 1.0))),
            ("lod0 start", Box::new(|b| put_u32(b, LOD0_AT + 4, 1))),
            ("lod0 len", Box::new(|b| put_u32(b, LOD0_AT + 8, 2))),
            (
                "lod table truncated",
                Box::new(|b| b.truncate(HEADER_LEN + 4)),
            ),
            ("coords short", Box::new(|b| b.truncate(b.len() - 1))),
            ("coords long", Box::new(|b| b.push(0))),
            ("sections past end", Box::new(|b| put_u32(b, 44, 1000))),
        ]);
    }

    #[test]
    fn feature_invalid_bytes() {
        assert_all_invalid(vec![
            ("verb > 4", Box::new(|b| b[VERBS_AT + 1] = 5)),
            ("first verb > 4", Box::new(|b| b[VERBS_AT] = 0xFF)),
            ("verb range", Box::new(|b| put_u32(b, FEATURE_AT + 4, 1))),
            (
                "verb range overflow",
                Box::new(|b| put_u32(b, FEATURE_AT + 4, u32::MAX)),
            ),
            ("coord range", Box::new(|b| put_u32(b, FEATURE_AT + 12, 1))),
            (
                "coord range overflow",
                Box::new(|b| put_u32(b, FEATURE_AT + 12, u32::MAX)),
            ),
            (
                "bbox min > max",
                Box::new(|b| put_f32(b, FEATURE_AT + 16, 11.0)),
            ),
            (
                "bbox too small",
                Box::new(|b| put_f32(b, FEATURE_AT + 24, 9.0)),
            ),
            (
                "bbox min too big",
                Box::new(|b| put_f32(b, FEATURE_AT + 20, 0.01)),
            ),
        ]);
        // Within tolerance is fine.
        let mut b = canonical();
        put_f32(&mut b, FEATURE_AT + 24, 9.9995);
        assert!(PreparedGeometry::decode(&b).is_ok());
    }

    #[test]
    fn empty_feature() {
        let mut b = canonical();
        put_u32(&mut b, FEATURE_AT + 8, 0);
        assert_eq!(decode_err(&b), GeometryError::EmptyFeature(7));
    }

    #[test]
    fn missing_move_to() {
        let mut b = canonical();
        b[VERBS_AT] = VERB_LINE_TO;
        assert_eq!(decode_err(&b), GeometryError::MissingMoveTo(7));

        let f = TestFeature::new(3, &[0, 1, 4, 1], &[(0.0, 0.0), (1.0, 1.0), (2.0, 2.0)]);
        let b = TestGeom::new(0, vec![(0.0, vec![f])]).encode();
        assert_eq!(decode_err(&b), GeometryError::MissingMoveTo(3));

        let f = TestFeature::new(3, &[0, 4, 4], &[(0.0, 0.0)]);
        let b = TestGeom::new(0, vec![(0.0, vec![f])]).encode();
        assert_eq!(decode_err(&b), GeometryError::MissingMoveTo(3));

        // MoveTo after Close is fine, and so is a trailing Close.
        let f = TestFeature::new(
            3,
            &[0, 1, 4, 0, 1, 4],
            &[(0.0, 0.0), (1.0, 1.0), (5.0, 5.0), (6.0, 5.0)],
        );
        let b = TestGeom::new(0, vec![(0.0, vec![f])]).encode();
        assert!(PreparedGeometry::decode(&b).is_ok());
    }

    #[test]
    fn non_finite() {
        let mut b = canonical();
        put_f32(&mut b, COORDS_AT + 8, f32::NAN);
        assert_eq!(decode_err(&b), GeometryError::NonFinite(7));
        let mut b = canonical();
        put_f32(&mut b, COORDS_AT + 4, f32::INFINITY);
        assert_eq!(decode_err(&b), GeometryError::NonFinite(7));
        let mut b = canonical();
        put_f32(&mut b, FEATURE_AT + 28, f32::NAN);
        assert_eq!(decode_err(&b), GeometryError::NonFinite(7));
        let mut b = canonical();
        put_f32(&mut b, FEATURE_AT + 16, f32::NEG_INFINITY);
        assert_eq!(decode_err(&b), GeometryError::NonFinite(7));
        // Finite raw coordinates whose world transform overflows.
        let mut b = canonical();
        put_f64(&mut b, 8, f64::MAX);
        assert_eq!(decode_err(&b), GeometryError::NonFinite(7));
    }

    #[test]
    fn duplicate_ids() {
        let b = TestGeom::new(0, vec![(0.0, vec![triangle(7), triangle(7)])]).encode();
        assert_eq!(decode_err(&b), GeometryError::DuplicateId(7));
        let b = TestGeom::new(
            0,
            vec![
                (0.0, vec![triangle(7), triangle(8)]),
                (2.0, vec![triangle(8), triangle(8)]),
            ],
        )
        .encode();
        assert_eq!(decode_err(&b), GeometryError::DuplicateId(8));
    }

    #[test]
    fn higher_lod_unknown_id_rejected() {
        let b = TestGeom::new(0, vec![(0.0, vec![triangle(7)]), (2.0, vec![triangle(9)])]).encode();
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
    }

    #[test]
    fn lod_table_rules() {
        let base = TestGeom::new(0, vec![(0.0, vec![triangle(1)]), (2.0, vec![triangle(1)])]);
        assert!(PreparedGeometry::decode(&base.encode()).is_ok());
        for bad in [0.0_f32, -1.0, f32::NAN, f32::INFINITY] {
            let mut g = base.clone();
            g.lods[1].0 = bad;
            assert_eq!(
                decode_err(&g.encode()),
                GeometryError::InvalidBytes,
                "{bad}"
            );
        }
        // Non-contiguous range.
        let mut b = base.encode();
        put_u32(&mut b, LOD0_AT + 12 + 4, 0);
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
    }

    #[test]
    fn multi_lod_select() {
        let g = TestGeom::new(
            0,
            vec![
                (0.0, vec![triangle(1), triangle(2)]),
                (2.0, vec![triangle(2)]),
                (8.0, vec![]),
            ],
        );
        let geo = PreparedGeometry::decode(&g.encode()).expect("decodes");
        assert_eq!(geo.lod_count(), 3);
        assert_eq!(geo.vertex_count(), 9);
        assert_eq!(geo.lod(1).map(|l| l.features.len()), Some(1));
        assert_eq!(geo.lod(1).map(|l| l.max_world_per_px), Some(2.0));
        assert!(geo.lod(3).is_none());
        for (wupp, lod) in [
            (0.0, 0),
            (1.999, 0),
            (2.0, 1),
            (5.0, 1),
            (8.0, 2),
            (1e300, 2),
            (f64::INFINITY, 2),
            (f64::NAN, 0),
            (-1.0, 0),
            (f64::NEG_INFINITY, 0),
        ] {
            assert_eq!(geo.select_lod(wupp), lod, "{wupp}");
        }
    }

    #[test]
    fn quantized_decode_with_scale_and_offset() {
        let f = TestFeature::new(
            42,
            &[0, 1, 2, 3, 4, 0, 1],
            &[
                (10.0, 20.0),
                (14.0, 20.0),
                (16.0, 30.0),
                (12.0, 34.0),
                (8.0, 30.0),
                (-1000.0, 70_000.0),
                (2_000_000.0, -5.0),
                (-3.0, 5.0),
                (-1_000_000_000.0, 1_000_000_000.0),
            ],
        );
        let mut g = TestGeom::new(COORD_KIND_VARINT, vec![(0.0, vec![f.clone()])]);
        g.scale = (0.5, 0.25);
        g.offset = (100.0, -50.0);
        let geo = PreparedGeometry::decode(&g.encode()).expect("quantized decodes");
        let w = |p: (f64, f64)| Point::new(p.0 * 0.5 + 100.0, p.1 * 0.25 - 50.0);
        let p = &f.pts;
        assert_eq!(
            geo.features()[0].path.elements(),
            &[
                PathEl::MoveTo(w(p[0])),
                PathEl::LineTo(w(p[1])),
                PathEl::QuadTo(w(p[2]), w(p[3])),
                PathEl::CurveTo(w(p[4]), w(p[5]), w(p[6])),
                PathEl::ClosePath,
                PathEl::MoveTo(w(p[7])),
                PathEl::LineTo(w(p[8])),
            ]
        );
        assert_eq!(geo.vertex_count(), 9);
    }

    #[test]
    fn varint_and_zigzag() {
        for v in [0, 1, -1, 63, -64, 64, i32::MAX, i32::MIN, 123_456, -987_654] {
            let mut buf = Vec::new();
            write_varint(&mut buf, zigzag_encode(v));
            assert!(buf.len() <= 5);
            let mut cursor = 0;
            assert_eq!(read_varint(&buf, &mut cursor).map(zigzag), Ok(v));
            assert_eq!(cursor, buf.len());
        }
        let mut cursor = 0;
        assert_eq!(
            read_varint(&[0xFF, 0xFF, 0xFF, 0xFF, 0x0F], &mut cursor),
            Ok(u32::MAX)
        );
        for bad in [
            &[0xFF, 0xFF, 0xFF, 0xFF, 0x1F][..],
            &[0x80, 0x80, 0x80, 0x80, 0x80, 0x00],
            &[0x80],
            &[],
        ] {
            let mut cursor = 0;
            assert_eq!(
                read_varint(bad, &mut cursor),
                Err(GeometryError::InvalidBytes)
            );
        }
    }

    /// A one-feature `MoveTo(0, 0)` quantized geometry with custom coord bytes.
    fn quantized_point(coords: &[u8]) -> Vec<u8> {
        let mut f = TestFeature::new(5, &[0], &[(0.0, 0.0)]);
        f.bbox = Some([0.0; 4]);
        let mut b = TestGeom::new(COORD_KIND_VARINT, vec![(0.0, vec![f])]).encode();
        b.truncate(b.len() - 2);
        b.extend_from_slice(coords);
        b
    }

    #[test]
    fn quantized_rejections() {
        assert!(PreparedGeometry::decode(&quantized_point(&[0, 0])).is_ok());
        // Non-canonical but in-range encodings are accepted.
        assert!(PreparedGeometry::decode(&quantized_point(&[0x80, 0x00, 0])).is_ok());
        assert_all_quantized_invalid(&[
            &[0, 0x80],
            &[0],
            &[0x80, 0x80, 0x80, 0x80, 0x80, 0x00, 0],
            &[0xFF, 0xFF, 0xFF, 0xFF, 0x1F, 0],
        ]);
        // Pairs consumed beyond coord_count.
        let mut b = quantized_point(&[0, 0]);
        put_u32(&mut b, 48, 0);
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
        // coord_start past the section.
        let mut b = quantized_point(&[0, 0]);
        put_u32(&mut b, FEATURE_AT + 12, 3);
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
        // Two features whose ranges overlap still count pairs twice.
        let mut f1 = TestFeature::new(1, &[0], &[(0.0, 0.0)]);
        f1.bbox = Some([0.0; 4]);
        let mut f2 = f1.clone();
        f2.id = 2;
        let mut b = TestGeom::new(COORD_KIND_VARINT, vec![(0.0, vec![f1, f2])]).encode();
        put_u32(&mut b, 48, 1);
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
    }

    fn assert_all_quantized_invalid(cases: &[&[u8]]) {
        for coords in cases {
            assert_eq!(
                decode_err(&quantized_point(coords)),
                GeometryError::InvalidBytes,
                "{coords:?}"
            );
        }
    }

    #[test]
    fn lone_move_to_uses_point_bounds() {
        let mut f = TestFeature::new(1, &[0], &[(5.0, 6.0)]);
        f.bbox = Some([5.0, 6.0, 5.0, 6.0]);
        let geo = PreparedGeometry::decode(&TestGeom::new(0, vec![(0.0, vec![f])]).encode())
            .expect("decodes");
        assert_eq!(geo.features()[0].bbox, Rect::new(5.0, 6.0, 5.0, 6.0));
    }

    #[test]
    fn curve_bbox_is_tight() {
        // The quad control point pokes out; tight bounds stay inside the hull.
        let f = TestFeature::new(1, &[0, 2], &[(0.0, 0.0), (5.0, 10.0), (10.0, 0.0)]);
        let geo = PreparedGeometry::decode(&TestGeom::new(0, vec![(0.0, vec![f])]).encode())
            .expect("decodes");
        let bbox = geo.features()[0].bbox;
        assert!((bbox.y1 - 5.0).abs() < 1e-9, "{bbox:?}");
    }

    #[test]
    fn overlapping_verb_ranges_are_budgeted() {
        // Features sharing one 20-verb range must not multiply decode work past
        // MAX_VERBS, even though every range is individually in bounds.
        let n = MAX_VERBS / 20 + 1;
        let mut b = canonical();
        b.truncate(FEATURE_AT);
        put_u32(&mut b, 40, n);
        put_u32(&mut b, 44, 20);
        put_u32(&mut b, 48, 20);
        put_u32(&mut b, LOD0_AT + 8, n);
        for id in 0..n {
            for v in [id, 0, 20, 0] {
                b.extend_from_slice(&v.to_le_bytes());
            }
            for v in [0.0_f32, 0.0, 1.0, 1.0] {
                b.extend_from_slice(&v.to_le_bytes());
            }
        }
        b.push(VERB_MOVE_TO);
        b.extend(std::iter::repeat_n(VERB_LINE_TO, 19));
        b.extend(std::iter::repeat_n(0_u8, 20 * 8));
        assert_eq!(decode_err(&b), GeometryError::TooLarge);
    }

    #[test]
    fn huge_claims_fail_before_allocating() {
        // A bare header + LOD table claiming the maximum counts.
        let mut b = canonical();
        b.truncate(HEADER_LEN + LOD_ENTRY_LEN);
        put_u32(&mut b, 40, MAX_FEATURES);
        put_u32(&mut b, 44, MAX_VERBS);
        put_u32(&mut b, 48, MAX_VERTICES);
        put_u32(&mut b, LOD0_AT + 8, MAX_FEATURES);
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
    }

    fn grid_of_squares(n: u32) -> Vec<TestFeature> {
        (0..n)
            .map(|i| {
                let x = f64::from(i % 10) * 3.0;
                let y = f64::from(i / 10) * 3.0;
                TestFeature::new(
                    100 + i,
                    &[0, 1, 1, 1, 4],
                    &[(x, y), (x + 2.0, y), (x + 2.0, y + 2.0), (x, y + 2.0)],
                )
            })
            .collect()
    }

    #[test]
    fn flatbush_index_round_trip() {
        let mut g = TestGeom::new(0, vec![(0.0, grid_of_squares(57))]);
        g.with_index = true;
        let bytes = g.encode();
        assert_eq!(bytes[7], FLAG_PACKED_RTREE);
        let geo = PreparedGeometry::decode(&bytes).expect("indexed decodes");
        assert!(matches!(geo.index(), SpatialIndex::Packed(_)));
        assert_eq!(geo.index().len(), 57);
        let grid = SpatialIndex::build(&geo.features().iter().map(|f| f.bbox).collect::<Vec<_>>());
        for q in [
            Rect::new(0.0, 0.0, 1.0, 1.0),
            Rect::new(2.0, 2.0, 3.0, 3.0),
            Rect::new(-5.0, -5.0, 100.0, 100.0),
            Rect::new(7.5, 7.5, 7.5, 7.5),
            Rect::new(50.0, 50.0, 60.0, 60.0),
            Rect::new(8.0, 8.0, 3.0, 3.0),
        ] {
            let mut packed = Vec::new();
            geo.query(q, &mut packed);
            let mut gridded = Vec::new();
            grid.query(q, &mut gridded);
            let brute: Vec<u32> = (0_u32..)
                .zip(geo.features())
                .filter(|(_, f)| rects_intersect(f.bbox, q))
                .map(|(i, _)| i)
                .collect();
            assert_eq!(packed, brute, "{q:?}");
            assert_eq!(gridded, brute, "{q:?}");
        }

        let index_len = u32::from_le_bytes(bytes[52..56].try_into().expect("4 bytes")) as usize;
        let index_at = bytes.len() - index_len;
        // A corrupted index is InvalidBytes.
        let mut b = bytes.clone();
        b[index_at] = 0xFA;
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
        // An index whose item count disagrees with feature_count.
        let other = build_flatbush(&[Rect::new(0.0, 0.0, 1.0, 1.0)], 16);
        let mut b = bytes.clone();
        b.truncate(index_at);
        b.extend_from_slice(&other);
        put_u32(&mut b, 52, other.len() as u32);
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
        // An index on empty geometry.
        let mut b = TestGeom::new(0, vec![(0.0, vec![])]).encode();
        b[7] = FLAG_PACKED_RTREE;
        b.extend_from_slice(&other);
        put_u32(&mut b, 52, other.len() as u32);
        assert_eq!(decode_err(&b), GeometryError::InvalidBytes);
    }

    // --- Adversarial fuzzing -------------------------------------------------

    fn sample_valid() -> Vec<Vec<u8>> {
        let mut quantized = TestGeom::new(
            COORD_KIND_VARINT,
            vec![(0.0, grid_of_squares(12)), (4.0, grid_of_squares(3))],
        );
        quantized.scale = (0.25, 0.5);
        quantized.offset = (-3.0, 7.0);
        let mut indexed = TestGeom::new(0, vec![(0.0, grid_of_squares(20))]);
        indexed.with_index = true;
        vec![
            canonical(),
            TestGeom::new(0, vec![(0.0, vec![])]).encode(),
            quantized.encode(),
            indexed.encode(),
        ]
    }

    const SAMPLES: usize = 4;

    fn check_no_panic(bytes: &[u8]) {
        if let Ok(geo) = PreparedGeometry::decode(bytes) {
            let mut out = Vec::new();
            geo.query(Rect::new(-1e6, -1e6, 1e6, 1e6), &mut out);
            assert!(out.len() <= geo.feature_count());
            assert!(out.windows(2).all(|w| w[0] < w[1]));
            let _ = geo.select_lod(3.0);
        }
    }

    #[test]
    fn samples_are_valid() {
        let samples = sample_valid();
        assert_eq!(samples.len(), SAMPLES);
        for s in samples {
            PreparedGeometry::decode(&s).expect("sample decodes");
        }
    }

    proptest! {
        #![proptest_config(ProptestConfig {
            cases: 256,
            failure_persistence: None,
            ..ProptestConfig::default()
        })]

        #[test]
        fn random_bytes_never_panic(bytes in proptest::collection::vec(any::<u8>(), 0..400)) {
            check_no_panic(&bytes);
        }

        #[test]
        fn random_bytes_with_plausible_header_never_panic(
            mut bytes in proptest::collection::vec(any::<u8>(), 60..400),
            kind in 0_u8..2,
            lods in 1_u8..4,
        ) {
            bytes[..4].copy_from_slice(b"RGEO");
            bytes[4] = 1;
            bytes[5] = kind;
            bytes[6] = lods;
            bytes[7] &= 1;
            bytes[56..60].fill(0);
            check_no_panic(&bytes);
        }

        #[test]
        fn truncations_never_panic(sample in 0..SAMPLES, cut in any::<prop::sample::Index>()) {
            let s = &sample_valid()[sample];
            let len = cut.index(s.len());
            prop_assert!(PreparedGeometry::decode(&s[..len]).is_err());
        }

        #[test]
        fn bit_flips_never_panic(
            sample in 0..SAMPLES,
            at in any::<prop::sample::Index>(),
            bit in 0_u8..8,
        ) {
            let mut s = sample_valid()[sample].clone();
            let i = at.index(s.len());
            s[i] ^= 1 << bit;
            check_no_panic(&s);
        }

        #[test]
        fn huge_length_fields_never_panic(
            sample in 0..SAMPLES,
            field in 0_usize..8,
            value in prop_oneof![
                Just(u32::MAX),
                Just(u32::MAX / 2),
                Just(MAX_FEATURES),
                Just(MAX_VERBS),
                Just(MAX_TOTAL_FEATURES),
                any::<u32>(),
            ],
        ) {
            let mut s = sample_valid()[sample].clone();
            // Header counts, LOD-0 start/len, then the first feature's ranges.
            let at = [40, 44, 48, 52, LOD0_AT + 4, LOD0_AT + 8, FEATURE_AT + 8, FEATURE_AT + 12]
                [field];
            if at + 4 <= s.len() {
                put_u32(&mut s, at, value);
            }
            check_no_panic(&s);
        }

        #[test]
        fn nan_inf_injection_never_panics(
            sample in 0..SAMPLES,
            at in any::<prop::sample::Index>(),
            value in prop_oneof![
                Just(f32::NAN),
                Just(f32::INFINITY),
                Just(f32::NEG_INFINITY),
                Just(f32::MAX),
                Just(-0.0_f32),
            ],
            wide in any::<bool>(),
        ) {
            let mut s = sample_valid()[sample].clone();
            if wide {
                let i = at.index(s.len() - 7);
                put_f64(&mut s, i, f64::from(value));
            } else {
                let i = at.index(s.len() - 3);
                put_f32(&mut s, i, value);
            }
            check_no_panic(&s);
        }

        #[test]
        fn random_valid_geometry_round_trips(
            squares in 0_u32..60,
            indexed in any::<bool>(),
            kind in 0_u8..2,
        ) {
            let mut g = TestGeom::new(kind, vec![(0.0, grid_of_squares(squares))]);
            g.with_index = indexed && squares > 0;
            let geo = PreparedGeometry::decode(&g.encode()).expect("valid geometry decodes");
            prop_assert_eq!(geo.feature_count(), squares as usize);
            prop_assert_eq!(geo.vertex_count(), squares as usize * 4);
            for (i, f) in geo.features().iter().enumerate() {
                prop_assert_eq!(geo.lod0_index_of(f.id), Some(i));
            }
        }
    }
}
