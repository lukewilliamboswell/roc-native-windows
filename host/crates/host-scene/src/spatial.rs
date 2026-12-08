//! Broad-phase spatial indexes over world-space bounding boxes.
//!
//! Two interchangeable index kinds answer the same question: "which items
//! have a bounding box that intersects this query rectangle?"
//!
//! - [`UniformGridIndex`] is built in-crate from `f64` boxes.
//! - [`PackedRTree`] adopts a validated packed Hilbert R-tree serialized in the
//!   [flatbush](https://github.com/mourner/flatbush) v4 byte layout, so an
//!   offline encoder can ship a ready-made index and the host never rebuilds it.
//!
//! Both indexes keep a copy of the exact `f64` item boxes and filter every
//! candidate against them, so query results always equal a brute-force scan:
//! each intersecting item exactly once, in ascending item order. Intersection
//! uses closed intervals, so touching edges and zero-area boxes count.

use kurbo::Rect;

/// Minimum grid cells per axis for [`UniformGridIndex`].
pub const GRID_MIN_DIM: usize = 8;
/// Maximum grid cells per axis for [`UniformGridIndex`].
pub const GRID_MAX_DIM: usize = 128;
/// Items covering more grid cells than this go to the overflow list.
pub const GRID_MAX_ITEM_CELLS: usize = 16;

/// First byte of a flatbush index.
pub const FLATBUSH_MAGIC: u8 = 0xFB;
/// Serialized format version written by flatbush v4.
pub const FLATBUSH_VERSION: u8 = 3;
/// flatbush `ARRAY_TYPES` position of `Float32Array`.
pub const FLATBUSH_FLOAT32: u8 = 7;
/// Byte length of the flatbush header.
pub const FLATBUSH_HEADER_LEN: usize = 8;
/// flatbush's default (and RGEO's recommended) node size.
pub const FLATBUSH_DEFAULT_NODE_SIZE: u16 = 16;
/// Node counts at or above this use `u32` indices instead of `u16`.
pub const FLATBUSH_U32_INDEX_THRESHOLD: usize = 16_384;
/// Relative tolerance by which an item box may poke out of its packed leaf box.
///
/// Matches the RGEO declared-bbox tolerance: an edge value `v` may exceed the
/// leaf box by `PACKED_LEAF_TOLERANCE * max(1.0, |v|)`. Queries are widened by
/// the largest such excess so results stay exact.
pub const PACKED_LEAF_TOLERANCE: f64 = 1e-4;

const HILBERT_MAX: f64 = 65_535.0;

/// Returns `rect` with ordered edges; a NaN edge stays NaN so it never matches.
#[must_use]
pub fn normalized(rect: Rect) -> Rect {
    let (x0, x1) = if rect.x0 <= rect.x1 {
        (rect.x0, rect.x1)
    } else {
        (rect.x1, rect.x0)
    };
    let (y0, y1) = if rect.y0 <= rect.y1 {
        (rect.y0, rect.y1)
    } else {
        (rect.y1, rect.y0)
    };
    Rect { x0, y0, x1, y1 }
}

/// Closed-interval intersection test on two rects (edges normalized first).
///
/// Touching edges intersect; any NaN edge never intersects.
#[must_use]
pub fn rects_intersect(a: Rect, b: Rect) -> bool {
    intersects_normalized(normalized(a), normalized(b))
}

fn intersects_normalized(a: Rect, b: Rect) -> bool {
    a.x0 <= b.x1 && b.x0 <= a.x1 && a.y0 <= b.y1 && b.y0 <= a.y1
}

fn has_nan(rect: Rect) -> bool {
    rect.x0.is_nan() || rect.y0.is_nan() || rect.x1.is_nan() || rect.y1.is_nan()
}

fn is_finite_rect(rect: Rect) -> bool {
    rect.x0.is_finite() && rect.y0.is_finite() && rect.x1.is_finite() && rect.y1.is_finite()
}

/// Maps a coordinate on one axis to a grid cell, monotonically non-decreasing.
#[derive(Clone, Copy, Debug, PartialEq)]
struct GridAxis {
    lo_half: f64,
    span_half: f64,
    dim: usize,
}

impl GridAxis {
    fn new(lo: f64, hi: f64, dim: usize) -> Self {
        // Work on halves so `hi - lo` cannot overflow for finite extremes.
        let lo_half = lo * 0.5;
        let span_half = hi * 0.5 - lo_half;
        Self {
            lo_half,
            span_half,
            dim,
        }
    }

    fn cell(self, v: f64) -> usize {
        let last = self.dim.saturating_sub(1);
        if self.span_half.is_nan() || self.span_half <= 0.0 || self.span_half.is_infinite() {
            return 0;
        }
        let t = (v * 0.5 - self.lo_half) / self.span_half * self.dim as f64;
        if t.is_nan() || t <= 0.0 {
            0
        } else if t >= last as f64 {
            last
        } else {
            // `t` is in (0, last): truncation is `floor`.
            t as usize
        }
    }
}

/// Uniform grid over the union of the item boxes.
///
/// The grid has `clamp(ceil(sqrt(n)), 8, 128)` cells per axis. Items covering
/// more than [`GRID_MAX_ITEM_CELLS`] cells are kept in an overflow list that
/// every query scans, so one huge background polygon never bloats the cells.
/// Degenerate (zero-width or zero-height) bounds collapse that axis to one
/// column or row. Items with a NaN edge are never stored and never match.
#[derive(Clone, Debug, PartialEq)]
pub struct UniformGridIndex {
    bboxes: Vec<Rect>,
    bounds: Rect,
    dim: usize,
    axis_x: GridAxis,
    axis_y: GridAxis,
    cell_start: Vec<usize>,
    cell_items: Vec<u32>,
    overflow: Vec<u32>,
}

impl UniformGridIndex {
    /// Builds a grid over `bboxes`; item `i` is `bboxes[i]`.
    ///
    /// At most `u32::MAX` items are indexed; later boxes are ignored.
    #[must_use]
    pub fn build(bboxes: &[Rect]) -> Self {
        let max_items = usize::try_from(u32::MAX).unwrap_or(usize::MAX);
        let bboxes: Vec<Rect> = bboxes
            .iter()
            .take(max_items)
            .map(|r| normalized(*r))
            .collect();
        let n = bboxes.len();
        let dim = grid_dim(n);

        let mut lo_x = f64::INFINITY;
        let mut lo_y = f64::INFINITY;
        let mut hi_x = f64::NEG_INFINITY;
        let mut hi_y = f64::NEG_INFINITY;
        for b in &bboxes {
            for x in [b.x0, b.x1] {
                if x.is_finite() {
                    lo_x = lo_x.min(x);
                    hi_x = hi_x.max(x);
                }
            }
            for y in [b.y0, b.y1] {
                if y.is_finite() {
                    lo_y = lo_y.min(y);
                    hi_y = hi_y.max(y);
                }
            }
        }
        let bounds = if lo_x <= hi_x && lo_y <= hi_y {
            Rect::new(lo_x, lo_y, hi_x, hi_y)
        } else {
            Rect::ZERO
        };
        let axis_x = GridAxis::new(bounds.x0, bounds.x1, dim);
        let axis_y = GridAxis::new(bounds.y0, bounds.y1, dim);

        let cells = dim * dim;
        let mut counts = vec![0_usize; cells + 1];
        let mut overflow = Vec::new();
        let mut placed: Vec<(u32, CellRange)> = Vec::with_capacity(n);
        for (i, b) in bboxes.iter().enumerate() {
            let Ok(item) = u32::try_from(i) else { break };
            if has_nan(*b) {
                continue;
            }
            let range = CellRange::of(axis_x, axis_y, *b);
            if range.cell_count() > GRID_MAX_ITEM_CELLS {
                overflow.push(item);
                continue;
            }
            for cy in range.y0..=range.y1 {
                for cx in range.x0..=range.x1 {
                    if let Some(c) = counts.get_mut(cy * dim + cx) {
                        *c += 1;
                    }
                }
            }
            placed.push((item, range));
        }

        // Exclusive prefix sum: cell_start[c]..cell_start[c + 1] holds cell c.
        let mut cell_start = Vec::with_capacity(cells + 1);
        let mut running = 0_usize;
        for c in &counts {
            cell_start.push(running);
            running += c;
        }
        let mut cursor = cell_start.clone();
        let mut cell_items = vec![0_u32; running];
        for (item, range) in placed {
            for cy in range.y0..=range.y1 {
                for cx in range.x0..=range.x1 {
                    if let Some(slot) = cursor.get_mut(cy * dim + cx) {
                        if let Some(dst) = cell_items.get_mut(*slot) {
                            *dst = item;
                        }
                        *slot += 1;
                    }
                }
            }
        }

        Self {
            bboxes,
            bounds,
            dim,
            axis_x,
            axis_y,
            cell_start,
            cell_items,
            overflow,
        }
    }

    /// Number of indexed items.
    #[must_use]
    pub fn len(&self) -> usize {
        self.bboxes.len()
    }

    /// Whether the index holds no items.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.bboxes.is_empty()
    }

    /// Cells per axis.
    #[must_use]
    pub const fn cell_dim(&self) -> usize {
        self.dim
    }

    /// Union of the finite item box edges (`Rect::ZERO` when there are none).
    #[must_use]
    pub const fn bounds(&self) -> Rect {
        self.bounds
    }

    /// Items stored outside the cells because they span too many cells.
    #[must_use]
    pub fn overflow(&self) -> &[u32] {
        &self.overflow
    }

    /// Appends every item whose box intersects `rect`, once each, ascending.
    pub fn query(&self, rect: Rect, out: &mut Vec<u32>) {
        let q = normalized(rect);
        if has_nan(q) || self.bboxes.is_empty() {
            return;
        }
        let start = out.len();
        let qr = CellRange::of(self.axis_x, self.axis_y, q);
        for cy in qr.y0..=qr.y1 {
            for cx in qr.x0..=qr.x1 {
                let cell = cy * self.dim + cx;
                let (Some(&lo), Some(&hi)) =
                    (self.cell_start.get(cell), self.cell_start.get(cell + 1))
                else {
                    continue;
                };
                let Some(items) = self.cell_items.get(lo..hi) else {
                    continue;
                };
                for &item in items {
                    let Some(b) = usize::try_from(item).ok().and_then(|i| self.bboxes.get(i))
                    else {
                        continue;
                    };
                    if !intersects_normalized(*b, q) {
                        continue;
                    }
                    // Report each item only from the first cell both ranges share.
                    let ref_x = self.axis_x.cell(b.x0).max(qr.x0);
                    let ref_y = self.axis_y.cell(b.y0).max(qr.y0);
                    if cx == ref_x && cy == ref_y {
                        out.push(item);
                    }
                }
            }
        }
        for &item in &self.overflow {
            let hit = usize::try_from(item)
                .ok()
                .and_then(|i| self.bboxes.get(i))
                .is_some_and(|b| intersects_normalized(*b, q));
            if hit {
                out.push(item);
            }
        }
        if let Some(tail) = out.get_mut(start..) {
            tail.sort_unstable();
        }
    }
}

/// Inclusive cell rectangle covered by a box.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct CellRange {
    x0: usize,
    y0: usize,
    x1: usize,
    y1: usize,
}

impl CellRange {
    fn of(axis_x: GridAxis, axis_y: GridAxis, r: Rect) -> Self {
        Self {
            x0: axis_x.cell(r.x0),
            y0: axis_y.cell(r.y0),
            x1: axis_x.cell(r.x1),
            y1: axis_y.cell(r.y1),
        }
    }

    fn cell_count(self) -> usize {
        (self.x1.saturating_sub(self.x0) + 1).saturating_mul(self.y1.saturating_sub(self.y0) + 1)
    }
}

fn grid_dim(n: usize) -> usize {
    // ceil(sqrt(n)) without float rounding surprises.
    let mut s = (n as f64).sqrt() as usize;
    while s.saturating_mul(s) < n {
        s += 1;
    }
    while s > 0 && (s - 1).saturating_mul(s - 1) >= n {
        s -= 1;
    }
    s.clamp(GRID_MIN_DIM, GRID_MAX_DIM)
}

/// Validated packed Hilbert R-tree in the flatbush v4 layout (`Float32Array` boxes).
///
/// Nodes are numbered like flatbush: the `num_items` leaves first, then each
/// parent level bottom-up, root last. Internal nodes point at the first node of
/// their child block; the structure is checked to be exactly what flatbush's
/// `finish()` produces, so traversal always terminates and stays in bounds.
#[derive(Clone, Debug, PartialEq)]
pub struct PackedRTree {
    num_items: usize,
    node_size: usize,
    /// Cumulative node count at the end of each level (flatbush `_levelBounds / 4`).
    level_bounds: Vec<usize>,
    boxes: Vec<[f32; 4]>,
    /// Leaf nodes: item index. Internal nodes: first child node (node units).
    indices: Vec<u32>,
    bboxes: Vec<Rect>,
    slack: f64,
}

impl PackedRTree {
    /// Validates flatbush bytes against the exact item boxes they index.
    ///
    /// Returns `None` unless the header, exact byte length, every node box
    /// (finite, `min <= max`, contained in its parent), every index (leaves
    /// form a permutation of the items, internal nodes point at their flatbush
    /// child block) and every item box (finite, within
    /// [`PACKED_LEAF_TOLERANCE`] of its leaf box) check out.
    #[must_use]
    pub fn from_flatbush(bytes: &[u8], bboxes: &[Rect]) -> Option<Self> {
        let num_items = bboxes.len();
        let header = bytes.get(..FLATBUSH_HEADER_LEN)?;
        let [magic, version_and_type, ns0, ns1, n0, n1, n2, n3] =
            <[u8; 8]>::try_from(header).ok()?;
        if magic != FLATBUSH_MAGIC || version_and_type != (FLATBUSH_VERSION << 4) | FLATBUSH_FLOAT32
        {
            return None;
        }
        let node_size = usize::from(u16::from_le_bytes([ns0, ns1]));
        if node_size < 2 {
            return None;
        }
        let header_items = usize::try_from(u32::from_le_bytes([n0, n1, n2, n3])).ok()?;
        if header_items != num_items {
            return None;
        }
        let level_bounds = level_bounds(num_items, node_size)?;
        let num_nodes = *level_bounds.last()?;
        let index_width = if num_nodes < FLATBUSH_U32_INDEX_THRESHOLD {
            2
        } else {
            4
        };
        let boxes_len = num_nodes.checked_mul(16)?;
        let boxes_end = FLATBUSH_HEADER_LEN.checked_add(boxes_len)?;
        let total = boxes_end.checked_add(num_nodes.checked_mul(index_width)?)?;
        if bytes.len() != total {
            return None;
        }

        let mut boxes = Vec::with_capacity(num_nodes);
        for chunk in bytes
            .get(FLATBUSH_HEADER_LEN..boxes_end)?
            .as_chunks::<16>()
            .0
        {
            let mut b = [0.0_f32; 4];
            for (dst, src) in b.iter_mut().zip(chunk.as_chunks::<4>().0) {
                *dst = f32::from_le_bytes(*src);
            }
            if !b.iter().all(|v| v.is_finite()) || b[0] > b[2] || b[1] > b[3] {
                return None;
            }
            boxes.push(b);
        }
        let mut raw_indices = Vec::with_capacity(num_nodes);
        for chunk in bytes.get(boxes_end..)?.chunks_exact(index_width) {
            let v = match *chunk {
                [a, b] => u32::from(u16::from_le_bytes([a, b])),
                [a, b, c, d] => u32::from_le_bytes([a, b, c, d]),
                _ => return None,
            };
            raw_indices.push(v);
        }
        if boxes.len() != num_nodes || raw_indices.len() != num_nodes {
            return None;
        }

        // Leaves: a permutation of the items.
        let mut seen = vec![false; num_items];
        for &raw in raw_indices.get(..num_items)? {
            let flag = seen.get_mut(usize::try_from(raw).ok()?)?;
            if *flag {
                return None;
            }
            *flag = true;
        }

        // Internal nodes: node k of level L points at child block k of level L - 1,
        // stored as a float position (node * 4) exactly like flatbush.
        let mut indices = raw_indices.clone();
        let mut child_level_start = 0_usize;
        for pair in level_bounds.windows(2) {
            let [child_level_end, level_end] = <[usize; 2]>::try_from(pair).ok()?;
            for (k, node) in (child_level_end..level_end).enumerate() {
                let child_start = child_level_start.checked_add(k.checked_mul(node_size)?)?;
                let expected = u32::try_from(child_start.checked_mul(4)?).ok()?;
                if *raw_indices.get(node)? != expected {
                    return None;
                }
                *indices.get_mut(node)? = u32::try_from(child_start).ok()?;
                let child_end = child_start.checked_add(node_size)?.min(child_level_end);
                if child_start >= child_end {
                    return None;
                }
                let parent = *boxes.get(node)?;
                for child in boxes.get(child_start..child_end)? {
                    if child[0] < parent[0]
                        || child[1] < parent[1]
                        || child[2] > parent[2]
                        || child[3] > parent[3]
                    {
                        return None;
                    }
                }
            }
            child_level_start = child_level_end;
        }

        // Item boxes must (nearly) sit inside their leaf boxes.
        let bboxes: Vec<Rect> = bboxes.iter().map(|r| normalized(*r)).collect();
        let mut slack = 0.0_f64;
        for (leaf, &item) in boxes.iter().zip(indices.iter()).take(num_items) {
            let b = *bboxes.get(usize::try_from(item).ok()?)?;
            if !is_finite_rect(b) {
                return None;
            }
            let excesses = [
                (f64::from(leaf[0]) - b.x0, b.x0),
                (f64::from(leaf[1]) - b.y0, b.y0),
                (b.x1 - f64::from(leaf[2]), b.x1),
                (b.y1 - f64::from(leaf[3]), b.y1),
            ];
            for (excess, edge) in excesses {
                if excess.is_nan() || excess > PACKED_LEAF_TOLERANCE * edge.abs().max(1.0) {
                    return None;
                }
                slack = slack.max(excess);
            }
        }

        Some(Self {
            num_items,
            node_size,
            level_bounds,
            boxes,
            indices,
            bboxes,
            slack,
        })
    }

    /// Number of indexed items.
    #[must_use]
    pub const fn len(&self) -> usize {
        self.num_items
    }

    /// Whether the tree holds no items (never true for a validated tree).
    #[must_use]
    pub const fn is_empty(&self) -> bool {
        self.num_items == 0
    }

    /// Children per node.
    #[must_use]
    pub const fn node_size(&self) -> usize {
        self.node_size
    }

    /// Total nodes (leaves plus internal nodes).
    #[must_use]
    pub fn num_nodes(&self) -> usize {
        self.boxes.len()
    }

    /// Appends every item whose box intersects `rect`, once each, ascending.
    pub fn query(&self, rect: Rect, out: &mut Vec<u32>) {
        let q = normalized(rect);
        if has_nan(q) || self.num_items == 0 {
            return;
        }
        let wide = Rect {
            x0: q.x0 - self.slack,
            y0: q.y0 - self.slack,
            x1: q.x1 + self.slack,
            y1: q.y1 + self.slack,
        };
        let start = out.len();
        let mut stack = vec![self.boxes.len().saturating_sub(1)];
        while let Some(block) = stack.pop() {
            let level_end = self
                .level_bounds
                .iter()
                .copied()
                .find(|&end| end > block)
                .unwrap_or(block);
            let end = block.saturating_add(self.node_size).min(level_end);
            let is_leaf_block = block < self.num_items;
            for pos in block..end {
                let (Some(b), Some(&index)) = (self.boxes.get(pos), self.indices.get(pos)) else {
                    continue;
                };
                if wide.x1 < f64::from(b[0])
                    || wide.y1 < f64::from(b[1])
                    || wide.x0 > f64::from(b[2])
                    || wide.y0 > f64::from(b[3])
                {
                    continue;
                }
                let Ok(index_usize) = usize::try_from(index) else {
                    continue;
                };
                if !is_leaf_block {
                    // Validated: child blocks always sit on a lower level.
                    if index_usize < block {
                        stack.push(index_usize);
                    }
                } else if self
                    .bboxes
                    .get(index_usize)
                    .is_some_and(|item| intersects_normalized(*item, q))
                {
                    out.push(index);
                }
            }
        }
        if let Some(tail) = out.get_mut(start..) {
            tail.sort_unstable();
        }
    }
}

/// Cumulative node counts per level, exactly like flatbush's `_levelBounds / 4`.
fn level_bounds(num_items: usize, node_size: usize) -> Option<Vec<usize>> {
    if num_items == 0 || node_size < 2 {
        return None;
    }
    let mut n = num_items;
    let mut num_nodes = n;
    let mut bounds = vec![n];
    loop {
        n = n.div_ceil(node_size);
        num_nodes = num_nodes.checked_add(n)?;
        bounds.push(num_nodes);
        if n == 1 {
            return Some(bounds);
        }
    }
}

/// Spatial index over LOD-0 feature boxes.
#[derive(Clone, Debug, PartialEq)]
pub enum SpatialIndex {
    /// In-crate uniform grid built from the `f64` boxes.
    Grid(UniformGridIndex),
    /// Validated packed Hilbert R-tree shipped alongside the geometry.
    Packed(PackedRTree),
}

impl SpatialIndex {
    /// Builds a [`UniformGridIndex`] over `bboxes`.
    #[must_use]
    pub fn build(bboxes: &[Rect]) -> Self {
        Self::Grid(UniformGridIndex::build(bboxes))
    }

    /// Adopts a flatbush v4 index over `bboxes`; `None` when it is invalid.
    ///
    /// The item count is `bboxes.len()`; the boxes are kept for exact filtering.
    #[must_use]
    pub fn from_flatbush(bytes: &[u8], bboxes: &[Rect]) -> Option<Self> {
        PackedRTree::from_flatbush(bytes, bboxes).map(Self::Packed)
    }

    /// Number of indexed items.
    #[must_use]
    pub fn len(&self) -> usize {
        match self {
            Self::Grid(grid) => grid.len(),
            Self::Packed(tree) => tree.len(),
        }
    }

    /// Whether the index holds no items.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Appends each item whose box intersects `rect` (closed intervals) exactly
    /// once, in ascending order, after whatever `out` already holds.
    pub fn query(&self, rect: Rect, out: &mut Vec<u32>) {
        match self {
            Self::Grid(grid) => grid.query(rect, out),
            Self::Packed(tree) => tree.query(rect, out),
        }
    }
}

/// Rounds toward negative infinity into a finite `f32` (NaN becomes `0.0`).
fn f32_down(v: f64) -> f32 {
    if v.is_nan() {
        return 0.0;
    }
    let f = v as f32;
    let f = if f64::from(f) > v { f.next_down() } else { f };
    f.clamp(-f32::MAX, f32::MAX)
}

/// Rounds toward positive infinity into a finite `f32` (NaN becomes `0.0`).
fn f32_up(v: f64) -> f32 {
    if v.is_nan() {
        return 0.0;
    }
    let f = v as f32;
    let f = if f64::from(f) < v { f.next_up() } else { f };
    f.clamp(-f32::MAX, f32::MAX)
}

/// Builds flatbush-v4-compatible bytes (`Float32Array` boxes) over `bboxes`.
///
/// Mirrors flatbush `add()` + `finish()`: boxes are rounded outward to `f32`,
/// items are Hilbert-sorted with flatbush's partial quicksort, and parent
/// levels are packed bottom-up. `node_size` below 2 is raised to 2 (and the
/// raised value is written to the header). Returns an empty vector when
/// `bboxes` is empty (flatbush cannot index zero items) or holds more than
/// `u32::MAX` items. Coordinates beyond the `f32` range are clamped to it and
/// NaN becomes `0.0`, so such items will not validate in
/// [`SpatialIndex::from_flatbush`].
#[must_use]
pub fn build_flatbush(bboxes: &[Rect], node_size: u16) -> Vec<u8> {
    let node_size_u16 = node_size.max(2);
    let ns = usize::from(node_size_u16);
    let n = bboxes.len();
    let Ok(n_u32) = u32::try_from(n) else {
        return Vec::new();
    };
    let Some(bounds) = level_bounds(n, ns) else {
        return Vec::new();
    };
    let Some(&num_nodes) = bounds.last() else {
        return Vec::new();
    };

    let mut boxes: Vec<[f32; 4]> = Vec::with_capacity(num_nodes);
    let mut indices: Vec<u32> = Vec::with_capacity(num_nodes);
    let mut min_x = f64::INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut max_y = f64::NEG_INFINITY;
    for (i, r) in (0..n_u32).zip(bboxes) {
        let r = normalized(*r);
        let b = [f32_down(r.x0), f32_down(r.y0), f32_up(r.x1), f32_up(r.y1)];
        min_x = min_x.min(f64::from(b[0]));
        min_y = min_y.min(f64::from(b[1]));
        max_x = max_x.max(f64::from(b[2]));
        max_y = max_y.max(f64::from(b[3]));
        boxes.push(b);
        indices.push(i);
    }

    if n > ns {
        let width = nonzero_or_one(max_x - min_x);
        let height = nonzero_or_one(max_y - min_y);
        let mut values: Vec<u32> = boxes
            .iter()
            .map(|b| {
                let cx = (f64::from(b[0]) + f64::from(b[2])) / 2.0;
                let cy = (f64::from(b[1]) + f64::from(b[3])) / 2.0;
                let x = (HILBERT_MAX * (cx - min_x) / width).floor();
                let y = (HILBERT_MAX * (cy - min_y) / height).floor();
                hilbert(hilbert_coord(x), hilbert_coord(y))
            })
            .collect();
        hilbert_sort(&mut values, &mut boxes, &mut indices, ns);
    }

    // Generate parent nodes for each block of `ns` consecutive nodes, bottom-up.
    let mut pos = 0_usize;
    for &end in bounds.iter().take(bounds.len().saturating_sub(1)) {
        while pos < end {
            let node_index = pos;
            let Some(&first) = boxes.get(pos) else {
                return Vec::new();
            };
            let mut node = first;
            pos += 1;
            let mut j = 1;
            while j < ns && pos < end {
                if let Some(b) = boxes.get(pos) {
                    node[0] = node[0].min(b[0]);
                    node[1] = node[1].min(b[1]);
                    node[2] = node[2].max(b[2]);
                    node[3] = node[3].max(b[3]);
                }
                pos += 1;
                j += 1;
            }
            let Some(raw) = node_index
                .checked_mul(4)
                .and_then(|v| u32::try_from(v).ok())
            else {
                return Vec::new();
            };
            indices.push(raw);
            boxes.push(node);
        }
    }

    let index_width = if num_nodes < FLATBUSH_U32_INDEX_THRESHOLD {
        2
    } else {
        4
    };
    let mut out = Vec::with_capacity(FLATBUSH_HEADER_LEN + num_nodes * (16 + index_width));
    out.push(FLATBUSH_MAGIC);
    out.push((FLATBUSH_VERSION << 4) | FLATBUSH_FLOAT32);
    out.extend_from_slice(&node_size_u16.to_le_bytes());
    out.extend_from_slice(&n_u32.to_le_bytes());
    for b in &boxes {
        for v in b {
            out.extend_from_slice(&v.to_le_bytes());
        }
    }
    for &i in &indices {
        if index_width == 2 {
            let Ok(narrow) = u16::try_from(i) else {
                return Vec::new();
            };
            out.extend_from_slice(&narrow.to_le_bytes());
        } else {
            out.extend_from_slice(&i.to_le_bytes());
        }
    }
    out
}

fn nonzero_or_one(v: f64) -> f64 {
    if v == 0.0 || v.is_nan() { 1.0 } else { v }
}

fn hilbert_coord(v: f64) -> u32 {
    if v > 0.0 { (v as u32).min(0xFFFF) } else { 0 }
}

/// flatbush's partial quicksort: sorts by Hilbert value only down to node-size
/// buckets, moving boxes and indices alongside. Uses an explicit stack.
fn hilbert_sort(values: &mut [u32], boxes: &mut [[f32; 4]], indices: &mut [u32], node_size: usize) {
    if values.is_empty() {
        return;
    }
    let mut stack = vec![(0_usize, values.len() - 1)];
    while let Some((left, right)) = stack.pop() {
        if left / node_size >= right / node_size {
            continue;
        }
        // Median of three, exactly as flatbush picks it.
        let (Some(&start), Some(&mid), Some(&end)) = (
            values.get(left),
            values.get((left + right) >> 1),
            values.get(right),
        ) else {
            continue;
        };
        let x = start.max(mid);
        let pivot = if end > x {
            x
        } else if x == start {
            mid.max(end)
        } else {
            start.max(end)
        };
        // Hoare partition with the middle pivot; `i`/`j` stay within [left, right].
        let mut i = left;
        let mut j = right;
        let mut first = true;
        loop {
            if !first {
                i += 1;
            }
            while values.get(i).is_some_and(|&v| v < pivot) {
                i += 1;
            }
            if !first {
                j = j.saturating_sub(1);
            }
            while values.get(j).is_some_and(|&v| v > pivot) {
                j = j.saturating_sub(1);
            }
            first = false;
            if i >= j {
                break;
            }
            values.swap(i, j);
            boxes.swap(i, j);
            indices.swap(i, j);
        }
        stack.push((left, j));
        stack.push((j + 1, right));
    }
}

/// Fast Hilbert curve index of a 16-bit point (flatbush's `hilbert(x, y)`).
fn hilbert(x: u32, y: u32) -> u32 {
    let mut a = x ^ y;
    let mut b = 0xFFFF ^ a;
    let mut c = 0xFFFF ^ (x | y);
    let mut d = x & (y ^ 0xFFFF);

    let mut aa = a | (b >> 1);
    let mut bb = (a >> 1) ^ a;
    let mut cc = ((c >> 1) ^ (b & (d >> 1))) ^ c;
    let mut dd = ((a & (c >> 1)) ^ (d >> 1)) ^ d;

    a = aa;
    b = bb;
    c = cc;
    d = dd;
    aa = (a & (a >> 2)) ^ (b & (b >> 2));
    bb = (a & (b >> 2)) ^ (b & ((a ^ b) >> 2));
    cc ^= (a & (c >> 2)) ^ (b & (d >> 2));
    dd ^= (b & (c >> 2)) ^ ((a ^ b) & (d >> 2));

    a = aa;
    b = bb;
    c = cc;
    d = dd;
    aa = (a & (a >> 4)) ^ (b & (b >> 4));
    bb = (a & (b >> 4)) ^ (b & ((a ^ b) >> 4));
    cc ^= (a & (c >> 4)) ^ (b & (d >> 4));
    dd ^= (b & (c >> 4)) ^ ((a ^ b) & (d >> 4));

    a = aa;
    b = bb;
    c = cc;
    d = dd;
    cc ^= (a & (c >> 8)) ^ (b & (d >> 8));
    dd ^= (b & (c >> 8)) ^ ((a ^ b) & (d >> 8));

    a = cc ^ (cc >> 1);
    b = dd ^ (dd >> 1);

    let mut i0 = x ^ y;
    let mut i1 = b | (0xFFFF ^ (i0 | a));

    i0 = (i0 | (i0 << 8)) & 0x00FF_00FF;
    i0 = (i0 | (i0 << 4)) & 0x0F0F_0F0F;
    i0 = (i0 | (i0 << 2)) & 0x3333_3333;
    i0 = (i0 | (i0 << 1)) & 0x5555_5555;

    i1 = (i1 | (i1 << 8)) & 0x00FF_00FF;
    i1 = (i1 | (i1 << 4)) & 0x0F0F_0F0F;
    i1 = (i1 | (i1 << 2)) & 0x3333_3333;
    i1 = (i1 | (i1 << 1)) & 0x5555_5555;

    (i1 << 1) | i0
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    /// Independent brute-force oracle: closed-interval overlap after ordering edges.
    fn brute(bboxes: &[Rect], q: Rect) -> Vec<u32> {
        let ordered = |a: f64, b: f64| if a <= b { (a, b) } else { (b, a) };
        let (qx0, qx1) = ordered(q.x0, q.x1);
        let (qy0, qy1) = ordered(q.y0, q.y1);
        (0_u32..)
            .zip(bboxes)
            .filter(|(_, b)| {
                let (x0, x1) = ordered(b.x0, b.x1);
                let (y0, y1) = ordered(b.y0, b.y1);
                x0 <= qx1 && qx0 <= x1 && y0 <= qy1 && qy0 <= y1
            })
            .map(|(i, _)| i)
            .collect()
    }

    fn run(index: &SpatialIndex, q: Rect) -> Vec<u32> {
        let mut out = vec![u32::MAX];
        index.query(q, &mut out);
        assert_eq!(out.first(), Some(&u32::MAX), "existing contents kept");
        out.remove(0);
        out
    }

    fn squares(n: u32, size: f64) -> Vec<Rect> {
        (0..n)
            .map(|i| {
                let x = f64::from(i % 17) * 10.0;
                let y = f64::from(i / 17) * 10.0;
                Rect::new(x, y, x + size, y + size)
            })
            .collect()
    }

    #[test]
    fn grid_dims() {
        assert_eq!(grid_dim(0), GRID_MIN_DIM);
        assert_eq!(grid_dim(64), 8);
        assert_eq!(grid_dim(65), 9);
        assert_eq!(grid_dim(100), 10);
        assert_eq!(grid_dim(1_000_000), GRID_MAX_DIM);
        let grid = UniformGridIndex::build(&squares(400, 5.0));
        assert_eq!(grid.cell_dim(), 20);
        assert_eq!(grid.len(), 400);
        assert_eq!(grid.bounds(), Rect::new(0.0, 0.0, 165.0, 235.0));
    }

    #[test]
    fn grid_overflow_holds_huge_items() {
        let mut boxes = squares(100, 2.0);
        boxes.push(Rect::new(-1000.0, -1000.0, 1000.0, 1000.0));
        let grid = UniformGridIndex::build(&boxes);
        assert_eq!(grid.overflow(), &[100]);
        let index = SpatialIndex::Grid(grid);
        let q = Rect::new(3.0, 3.0, 4.0, 4.0);
        assert_eq!(run(&index, q), brute(&boxes, q));
        assert_eq!(run(&index, q), vec![100]);
    }

    #[test]
    fn grid_degenerate_bounds() {
        let points = vec![Rect::new(5.0, 5.0, 5.0, 5.0); 30];
        let index = SpatialIndex::build(&points);
        assert_eq!(run(&index, Rect::new(5.0, 5.0, 5.0, 5.0)).len(), 30);
        assert!(run(&index, Rect::new(5.1, 5.0, 6.0, 6.0)).is_empty());
        let hline: Vec<Rect> = (0..30)
            .map(|i| Rect::new(f64::from(i), 1.0, f64::from(i) + 0.5, 1.0))
            .collect();
        let index = SpatialIndex::build(&hline);
        let q = Rect::new(3.2, 0.0, 7.0, 1.0);
        assert_eq!(run(&index, q), brute(&hline, q));
    }

    #[test]
    fn grid_handles_non_finite_items_and_queries() {
        let boxes = vec![
            Rect::new(f64::NAN, 0.0, 1.0, 1.0),
            Rect::new(f64::NEG_INFINITY, 0.0, 1.0, 1.0),
            Rect::new(0.0, 0.0, 1.0, 1.0),
            Rect::new(-f64::MAX, -f64::MAX, f64::MAX, f64::MAX),
        ];
        let index = SpatialIndex::build(&boxes);
        assert_eq!(index.len(), 4);
        for q in [
            Rect::new(0.5, 0.5, 0.5, 0.5),
            Rect::new(-1e300, -1e300, -1e300, -1e300),
            Rect::new(
                f64::NEG_INFINITY,
                f64::NEG_INFINITY,
                f64::INFINITY,
                f64::INFINITY,
            ),
        ] {
            assert_eq!(run(&index, q), brute(&boxes, q), "{q:?}");
        }
        assert!(run(&index, Rect::new(f64::NAN, 0.0, 1.0, 1.0)).is_empty());
        assert!(SpatialIndex::build(&[]).is_empty());
        assert!(run(&SpatialIndex::build(&[]), Rect::new(0.0, 0.0, 1.0, 1.0)).is_empty());
    }

    #[test]
    fn flatbush_level_bounds_match_flatbush() {
        assert_eq!(level_bounds(1, 16), Some(vec![1, 2]));
        assert_eq!(level_bounds(16, 16), Some(vec![16, 17]));
        assert_eq!(level_bounds(17, 16), Some(vec![17, 19, 20]));
        assert_eq!(level_bounds(300, 16), Some(vec![300, 319, 321, 322]));
        assert_eq!(level_bounds(0, 16), None);
    }

    #[test]
    fn flatbush_layout_small() {
        // Three items, node size 16: leaves then a root pointing at node 0.
        let boxes = [
            Rect::new(0.0, 0.0, 1.0, 1.0),
            Rect::new(2.0, 2.0, 3.0, 3.0),
            Rect::new(-1.0, 4.0, 0.5, 5.0),
        ];
        let bytes = build_flatbush(&boxes, 16);
        assert_eq!(&bytes[..2], &[0xFB, 0x37]);
        assert_eq!(u16::from_le_bytes([bytes[2], bytes[3]]), 16);
        assert_eq!(u32::from_le_bytes(bytes[4..8].try_into().expect("4")), 3);
        assert_eq!(bytes.len(), 8 + 4 * 16 + 4 * 2);
        let f = |i: usize| f32::from_le_bytes(bytes[8 + i * 4..12 + i * 4].try_into().expect("4"));
        assert_eq!([f(12), f(13), f(14), f(15)], [-1.0, 0.0, 3.0, 5.0]);
        let idx = &bytes[8 + 64..];
        assert_eq!(idx, &[0, 0, 1, 0, 2, 0, 0, 0]);
        let tree = PackedRTree::from_flatbush(&bytes, &boxes).expect("valid");
        assert_eq!(tree.num_nodes(), 4);
        assert_eq!(tree.node_size(), 16);
    }

    #[test]
    fn flatbush_u32_indices_above_threshold() {
        let boxes = squares(16_000, 1.0);
        let bytes = build_flatbush(&boxes, 16);
        let nodes = *level_bounds(16_000, 16)
            .expect("bounds")
            .last()
            .expect("root");
        assert!(nodes >= FLATBUSH_U32_INDEX_THRESHOLD);
        assert_eq!(bytes.len(), 8 + nodes * 16 + nodes * 4);
        let index = SpatialIndex::from_flatbush(&bytes, &boxes).expect("valid");
        let q = Rect::new(15.0, 15.0, 45.0, 1000.0);
        assert_eq!(run(&index, q), brute(&boxes, q));
    }

    #[test]
    fn flatbush_rejects_corruption() {
        let boxes = squares(40, 4.0);
        let good = build_flatbush(&boxes, 4);
        assert!(SpatialIndex::from_flatbush(&good, &boxes).is_some());
        let nodes = *level_bounds(40, 4).expect("bounds").last().expect("root");
        let idx_at = 8 + nodes * 16;
        let mutate = |f: &dyn Fn(&mut Vec<u8>)| {
            let mut b = good.clone();
            f(&mut b);
            SpatialIndex::from_flatbush(&b, &boxes)
        };
        assert!(mutate(&|b| b[0] = 0xFA).is_none(), "magic");
        assert!(mutate(&|b| b[1] = 0x38).is_none(), "array type");
        assert!(mutate(&|b| b[1] = 0x27).is_none(), "version");
        assert!(
            mutate(&|b| b[2..4].copy_from_slice(&1_u16.to_le_bytes())).is_none(),
            "node size"
        );
        assert!(
            mutate(&|b| b[2..4].copy_from_slice(&5_u16.to_le_bytes())).is_none(),
            "node size mismatch"
        );
        assert!(
            mutate(&|b| b[4..8].copy_from_slice(&41_u32.to_le_bytes())).is_none(),
            "num items"
        );
        assert!(mutate(&|b| b.truncate(b.len() - 1)).is_none(), "short");
        assert!(mutate(&|b| b.push(0)).is_none(), "long");
        assert!(
            mutate(&|b| b[8..12].copy_from_slice(&f32::NAN.to_le_bytes())).is_none(),
            "NaN box"
        );
        assert!(
            mutate(&|b| b[8..12].copy_from_slice(&1e9_f32.to_le_bytes())).is_none(),
            "min > max"
        );
        // Leaf index out of range / duplicated.
        assert!(
            mutate(&|b| b[idx_at..idx_at + 2].copy_from_slice(&40_u16.to_le_bytes())).is_none()
        );
        let dup = mutate(&|b| {
            let second = [b[idx_at + 2], b[idx_at + 3]];
            b[idx_at..idx_at + 2].copy_from_slice(&second);
        });
        assert!(dup.is_none(), "duplicate leaf");
        // Internal node pointing somewhere else (node 40 is the first parent).
        assert!(
            mutate(&|b| {
                let at = idx_at + 40 * 2;
                b[at..at + 2].copy_from_slice(&4_u16.to_le_bytes());
            })
            .is_none()
        );
        // Root box shrunk so it no longer contains its children.
        assert!(
            mutate(&|b| {
                let at = 8 + (nodes - 1) * 16 + 8;
                b[at..at + 4].copy_from_slice(&1.0_f32.to_le_bytes());
            })
            .is_none()
        );
        // Leaf box that does not cover its item.
        let mut shifted = boxes.clone();
        shifted[0] = shifted[0] + kurbo::Vec2::new(0.5, 0.0);
        assert!(SpatialIndex::from_flatbush(&good, &shifted).is_none());
        assert!(SpatialIndex::from_flatbush(&good, &boxes[..39]).is_none());
        assert!(SpatialIndex::from_flatbush(&[], &[]).is_none());
        assert!(build_flatbush(&[], 16).is_empty());
    }

    #[test]
    fn flatbush_slack_keeps_results_exact() {
        // Leaf boxes slightly smaller than the items (within tolerance).
        let boxes = squares(50, 3.0);
        let shrunk: Vec<Rect> = boxes.iter().map(|r| r.inset(-0.0001)).collect();
        let bytes = build_flatbush(&shrunk, 16);
        let index = SpatialIndex::from_flatbush(&bytes, &boxes).expect("within tolerance");
        let q = Rect::new(13.0, 0.0, 13.0, 100.0);
        assert_eq!(run(&index, q), brute(&boxes, q));
        assert!(!run(&index, q).is_empty());
    }

    #[test]
    fn hilbert_is_a_continuous_curve_from_the_origin() {
        // The first 4^k curve positions fill the 2^k x 2^k block at the origin,
        // each step moving to a 4-neighbour.
        let mut cells: Vec<(u32, u32, u32)> = Vec::new();
        for x in 0..32 {
            for y in 0..32 {
                cells.push((hilbert(x, y), x, y));
            }
        }
        cells.sort_unstable();
        for (expected, &(value, _, _)) in (0_u32..).zip(&cells) {
            assert_eq!(value, expected);
        }
        for pair in cells.windows(2) {
            let (_, x0, y0) = pair[0];
            let (_, x1, y1) = pair[1];
            assert_eq!(x0.abs_diff(x1) + y0.abs_diff(y1), 1, "{pair:?}");
        }
        assert_eq!(hilbert(0, 0), 0);
    }

    #[test]
    fn f32_rounding_is_conservative() {
        for v in [0.1_f64, -0.1, 1e-40, 1.0 / 3.0, 16_777_217.0, -1e30, 3.4e38] {
            assert!(f64::from(f32_down(v)) <= v, "{v}");
            assert!(f64::from(f32_up(v)) >= v, "{v}");
        }
        assert_eq!(f32_up(1e300), f32::MAX);
        assert_eq!(f32_down(f64::NAN), 0.0);
    }

    fn coord() -> impl Strategy<Value = f64> {
        prop_oneof![
            8 => -100.0_f64..100.0,
            2 => (-20_i32..20).prop_map(f64::from),
            1 => -1e30_f64..1e30,
            1 => Just(0.0),
        ]
    }

    fn rect() -> impl Strategy<Value = Rect> {
        prop_oneof![
            6 => (coord(), coord(), 0.0_f64..30.0, 0.0_f64..30.0)
                .prop_map(|(x, y, w, h)| Rect::new(x, y, x + w, y + h)),
            1 => (coord(), coord()).prop_map(|(x, y)| Rect::new(x, y, x, y)),
            1 => (coord(), coord(), coord(), coord()).prop_map(|(a, b, c, d)| Rect::new(a, b, c, d)),
            1 => (coord(), coord(), 0.0_f64..1e29)
                .prop_map(|(x, y, s)| Rect::new(x - s, y - s, x + s, y + s)),
        ]
    }

    proptest! {
        #![proptest_config(ProptestConfig {
            cases: 256,
            failure_persistence: None,
            ..ProptestConfig::default()
        })]

        #[test]
        fn grid_query_equals_brute_force(
            boxes in proptest::collection::vec(rect(), 0..300),
            queries in proptest::collection::vec(rect(), 1..8),
        ) {
            let index = SpatialIndex::build(&boxes);
            prop_assert_eq!(index.len(), boxes.len());
            for q in queries {
                prop_assert_eq!(run(&index, q), brute(&boxes, q));
            }
        }

        #[test]
        fn packed_query_equals_brute_force(
            boxes in proptest::collection::vec(rect(), 1..300),
            queries in proptest::collection::vec(rect(), 1..8),
            node_size in 0_u16..20,
        ) {
            let bytes = build_flatbush(&boxes, node_size);
            let index = SpatialIndex::from_flatbush(&bytes, &boxes);
            prop_assert!(index.is_some());
            let index = index.unwrap_or_else(|| SpatialIndex::build(&[]));
            prop_assert!(matches!(index, SpatialIndex::Packed(_)));
            prop_assert_eq!(index.len(), boxes.len());
            for q in queries {
                prop_assert_eq!(run(&index, q), brute(&boxes, q));
            }
        }

        #[test]
        fn flatbush_bit_flips_never_panic(
            boxes in proptest::collection::vec(rect(), 1..60),
            at in any::<prop::sample::Index>(),
            bit in 0_u8..8,
            q in rect(),
        ) {
            let mut bytes = build_flatbush(&boxes, 4);
            let i = at.index(bytes.len());
            bytes[i] ^= 1 << bit;
            if let Some(index) = SpatialIndex::from_flatbush(&bytes, &boxes) {
                // Whatever survives validation still answers exactly.
                prop_assert_eq!(run(&index, q), brute(&boxes, q));
            }
        }

        #[test]
        fn flatbush_random_bytes_never_panic(
            bytes in proptest::collection::vec(any::<u8>(), 0..200),
            n in 0_usize..8,
        ) {
            let boxes = vec![Rect::new(0.0, 0.0, 1.0, 1.0); n];
            let _ = SpatialIndex::from_flatbush(&bytes, &boxes);
        }
    }
}
