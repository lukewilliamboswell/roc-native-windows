//! World-layer raster cache of `prim-canvas` (`canvas-cache: auto`).
//!
//! A canvas's world layers (`layer-space: world`) are rasterized into a
//! `Pixmap` covering the visible part of its content box in device pixels
//! (at most `LAYER_CACHE_MAX_PX` on a side; larger canvases stay uncached)
//! and composited as an image. Screen-space layers, hover overlays and the
//! focus ring always paint uncached on top, so none of them invalidates it.
//!
//! The cache is keyed by [`LayerCacheKey`]: the world layers' combined
//! content revision, the 2x scale bucket `floor(log2(scale))`, the raster
//! size and the DPI. With the key unchanged:
//!
//! - **At rest** (no live gesture) the cache is used only when it was
//!   rasterized at exactly the current mapping, and is then bit-identical
//!   to painting the layers directly; any other mapping re-rasterizes crisp.
//! - **During a pan** (a live gesture moving by a pure translation) the
//!   pixels are shifted by the whole-pixel offset and only the newly
//!   exposed edge strips are rasterized.
//! - **During a zoom** (a live scale change within the bucket) the cached
//!   pixels are composited scaled, as long as they still cover the canvas.
//!
//! Anything else is a miss: the layers are re-rasterized at the current
//! mapping. [`LayerCacheStats`] counts hits and misses for the shell's
//! `Op::LayerCacheHit` / `Op::LayerCacheMiss`.

use std::collections::HashMap;
use std::sync::Arc;

use kurbo::{Affine, Rect};
use peniko::{ImageQuality, ImageSampler};
use vello_cpu::{Image, ImageSource, Pixmap, RasterizerSettings, RenderContext, Resources};

use crate::canvas::CanvasTransform;
use crate::types::NodeId;

/// Largest cached raster side in device pixels.
pub const LAYER_CACHE_MAX_PX: u16 = 4096;

/// What a cached raster was made from.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct LayerCacheKey {
    /// Combined content revision of the canvas's world layers.
    pub content_rev: u64,
    /// `floor(log2(viewport scale_x))`: the 2x horizontal zoom bucket.
    pub scale_x_bucket: i32,
    /// `floor(log2(viewport scale_y))`: the 2x vertical zoom bucket.
    pub scale_y_bucket: i32,
    pub width_px: u16,
    pub height_px: u16,
    /// Bits of the DPI scale.
    pub dpi_bits: u32,
}

/// The 2x bucket of a viewport `scale`.
#[must_use]
pub fn scale_bucket(scale: f64) -> i32 {
    let b = scale.log2().floor();
    if b.is_finite() {
        b.clamp(f64::from(i32::MIN), f64::from(i32::MAX)) as i32
    } else {
        0
    }
}

/// Layer cache hits, misses and exposed pan strip pixels painted.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct LayerCacheStats {
    pub hits: u64,
    pub misses: u64,
    /// Newly exposed edge-strip device pixels rasterized during cached pans
    /// (`Op::ExposedStripPx`).
    pub exposed_strip_px: u64,
}

/// How a cache hit was composited.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CacheComposite {
    /// Rasterized at exactly the current mapping (bit-identical).
    Exact,
    /// Shifted by whole pixels during a pan.
    Panned,
    /// Scaled during a zoom gesture.
    Scaled,
}

/// The cache decision of one canvas in one frame.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LayerCacheDecision {
    /// The cached pixels were composited (`Op::LayerCacheHit`).
    pub hit: bool,
    /// How a hit was composited.
    pub composite: Option<CacheComposite>,
    /// The cache's key before this frame.
    pub cached: Option<LayerCacheKey>,
    /// The key of the current state.
    pub current: LayerCacheKey,
    /// A gesture owned the viewport.
    pub live: bool,
}

/// What `prepare` needs to know about a canvas this frame.
pub(crate) struct CachePlan {
    pub content_rev: u64,
    pub scale_x: f64,
    pub scale_y: f64,
    pub dpi: f32,
    pub live: bool,
    /// The canvas's layout space (DIPs) to device pixels.
    pub canvas_to_device: Affine,
    /// The live canvas mapping.
    pub transform: CanvasTransform,
    /// The canvas content box in layout space.
    pub content: Rect,
    /// Shared clip rect across all world layers in layout space, if every
    /// world layer clips to the same inner plot area (e.g. a chart `plot_rect`).
    pub clip_rect: Option<Rect>,
    /// Whether `Panned` pixel-shift reuse is safe (disabled when a canvas
    /// mixes clipped and unclipped world layers).
    pub allow_pan_shift: bool,
}

/// The cached pixels placed for this frame.
#[derive(Clone)]
pub(crate) struct Composite {
    pub image: Image,
    /// Pixmap pixels to device pixels.
    pub transform: Affine,
    /// The pixmap's extent in its own pixels.
    pub rect: Rect,
}

struct CacheEntry {
    key: LayerCacheKey,
    pixmap: Arc<Pixmap>,
    /// Top-left device pixel of the raster.
    origin: (i32, i32),
    /// Mapping the pixels were rasterized at.
    canvas_to_device: Affine,
    transform: CanvasTransform,
    decision: LayerCacheDecision,
    composite: Composite,
    /// Frame of the last decision.
    frame: u64,
}

/// Paint a canvas's world layers into `ctx` at `transform` with layout
/// space mapped to device pixels by the given affine.
pub(crate) type RasterFn<'a> =
    dyn FnMut(&mut RenderContext, &mut Resources, &CanvasTransform, Affine) + 'a;

/// The world-layer caches of a renderer, by canvas.
pub(crate) struct LayerCaches {
    /// Frame-sized context, so cached strips match the frame's exactly.
    ctx: Option<RenderContext>,
    /// Separate glyph resources: rasterizing here never evicts glyphs the
    /// frame being encoded still refers to.
    resources: Resources,
    entries: HashMap<NodeId, CacheEntry>,
    frame: u64,
    width: u16,
    height: u16,
    total: LayerCacheStats,
    this_frame: LayerCacheStats,
}

impl LayerCaches {
    pub(crate) fn new() -> Self {
        Self {
            ctx: None,
            resources: Resources::new(),
            entries: HashMap::new(),
            frame: 0,
            width: 1,
            height: 1,
            total: LayerCacheStats::default(),
            this_frame: LayerCacheStats::default(),
        }
    }

    /// Start a frame of `width x height` device pixels, dropping caches of
    /// canvases `keep` rejects.
    pub(crate) fn begin_frame(&mut self, width: u16, height: u16, keep: impl Fn(NodeId) -> bool) {
        self.frame += 1;
        self.this_frame = LayerCacheStats::default();
        if (self.width, self.height) != (width, height) {
            self.width = width;
            self.height = height;
            self.ctx = None;
        }
        self.entries.retain(|id, _| keep(*id));
    }

    /// Forget the cache of `canvas` (`canvas-cache: off`).
    pub(crate) fn forget(&mut self, canvas: NodeId) {
        self.entries.remove(&canvas);
    }

    pub(crate) const fn total(&self) -> LayerCacheStats {
        self.total
    }

    pub(crate) const fn this_frame(&self) -> LayerCacheStats {
        self.this_frame
    }

    pub(crate) fn decision(&self, canvas: NodeId) -> Option<LayerCacheDecision> {
        self.entries.get(&canvas).map(|e| e.decision)
    }

    /// The device pixels the canvas's raster covers: its shared world clip
    /// rect (or full content box), clipped to the frame. `None` when empty or
    /// over the size cap.
    fn region(&self, plan: &CachePlan) -> Option<(i32, i32, u16, u16)> {
        let area = plan.clip_rect.unwrap_or(plan.content);
        let dev = plan.canvas_to_device.transform_rect_bbox(area);
        if !dev.is_finite() {
            return None;
        }
        let x0 = dev.x0.floor().max(0.0);
        let y0 = dev.y0.floor().max(0.0);
        let x1 = dev.x1.ceil().min(f64::from(self.width));
        let y1 = dev.y1.ceil().min(f64::from(self.height));
        let (w, h) = (x1 - x0, y1 - y0);
        let cap = f64::from(LAYER_CACHE_MAX_PX);
        if w < 1.0 || h < 1.0 || w > cap || h > cap {
            return None;
        }
        Some((x0 as i32, y0 as i32, w as u16, h as u16))
    }

    /// Decide how canvas `canvas` paints its world layers this frame and
    /// bring its cache up to date, rasterizing with `raster` as needed.
    /// `None` leaves the layers to paint uncached.
    pub(crate) fn prepare(
        &mut self,
        canvas: NodeId,
        plan: &CachePlan,
        raster: &mut RasterFn<'_>,
    ) -> Option<Composite> {
        let Some((ox, oy, w, h)) = self.region(plan) else {
            self.entries.remove(&canvas);
            return None;
        };
        // Damage tiles of one frame reuse the frame's decision.
        if let Some(e) = self.entries.get(&canvas)
            && e.frame == self.frame
        {
            return Some(e.composite.clone());
        }
        let key = LayerCacheKey {
            content_rev: plan.content_rev,
            scale_x_bucket: scale_bucket(plan.scale_x),
            scale_y_bucket: scale_bucket(plan.scale_y),
            width_px: w,
            height_px: h,
            dpi_bits: plan.dpi.to_bits(),
        };
        let cached = self.entries.get(&canvas).map(|e| e.key);
        let mut entry = self.entries.remove(&canvas);
        let usable = entry
            .as_ref()
            .is_some_and(|e| e.key == key && e.origin == (ox, oy));
        let mut composite_kind = None;
        if usable && let Some(e) = entry.as_mut() {
            composite_kind = self.reuse(e, plan, raster);
        }
        let hit = composite_kind.is_some();
        let mut e = match entry {
            Some(e) if hit => e,
            old => self.rasterize(old, key, (ox, oy, w, h), plan, raster),
        };
        let composite_transform = match composite_kind {
            Some(CacheComposite::Scaled) => {
                let live = plan.canvas_to_device * plan.transform.world_to_dip;
                let cached = e.canvas_to_device * e.transform.world_to_dip;
                live * cached.inverse() * Affine::translate((f64::from(ox), f64::from(oy)))
            }
            _ => Affine::translate((f64::from(ox), f64::from(oy))),
        };
        let quality = if composite_kind == Some(CacheComposite::Scaled) {
            ImageQuality::Medium
        } else {
            ImageQuality::Low
        };
        e.composite = Composite {
            image: Image {
                image: ImageSource::Pixmap(Arc::clone(&e.pixmap)),
                sampler: ImageSampler {
                    quality,
                    ..ImageSampler::default()
                },
            },
            transform: composite_transform,
            rect: Rect::new(0.0, 0.0, f64::from(w), f64::from(h)),
        };
        e.decision = LayerCacheDecision {
            hit,
            composite: composite_kind,
            cached,
            current: key,
            live: plan.live,
        };
        e.frame = self.frame;
        if hit {
            self.total.hits += 1;
            self.this_frame.hits += 1;
        } else {
            self.total.misses += 1;
            self.this_frame.misses += 1;
        }
        let composite = e.composite.clone();
        self.entries.insert(canvas, e);
        Some(composite)
    }

    /// Try to reuse a cache whose key matches: exactly at rest, shifted
    /// during a pan, scaled during a zoom. `None` asks for a re-raster.
    fn reuse(
        &mut self,
        e: &mut CacheEntry,
        plan: &CachePlan,
        raster: &mut RasterFn<'_>,
    ) -> Option<CacheComposite> {
        if e.canvas_to_device == plan.canvas_to_device
            && e.transform.world_to_dip == plan.transform.world_to_dip
        {
            return Some(CacheComposite::Exact);
        }
        if !plan.live {
            return None;
        }
        let live = plan.canvas_to_device * plan.transform.world_to_dip;
        let cached = e.canvas_to_device * e.transform.world_to_dip;
        let delta = live * cached.inverse();
        let [a, b, c, d, tx, ty] = delta.as_coeffs();
        let near = |v: f64, to: f64| (v - to).abs() <= 1e-9;
        if near(a, 1.0) && near(b, 0.0) && near(c, 0.0) && near(d, 1.0) {
            if !plan.allow_pan_shift {
                return None;
            }
            let (dx, dy) = (tx.round(), ty.round());
            let (w, h) = (f64::from(e.key.width_px), f64::from(e.key.height_px));
            if dx.abs() >= w || dy.abs() >= h {
                return None;
            }
            if dx != 0.0 || dy != 0.0 {
                self.shift(e, dx as i32, dy as i32, raster);
            }
            return Some(CacheComposite::Panned);
        }
        // A zoom: scale the pixels while they still cover the raster area.
        let area = Rect::new(
            0.0,
            0.0,
            f64::from(e.key.width_px),
            f64::from(e.key.height_px),
        );
        let origin = Affine::translate((f64::from(e.origin.0), f64::from(e.origin.1)));
        let placed = (origin.inverse() * delta * origin).transform_rect_bbox(area);
        let covers = placed.x0 <= 1e-6
            && placed.y0 <= 1e-6
            && placed.x1 >= area.x1 - 1e-6
            && placed.y1 >= area.y1 - 1e-6;
        covers.then_some(CacheComposite::Scaled)
    }

    /// Rasterize the whole region at the current mapping.
    fn rasterize(
        &mut self,
        old: Option<CacheEntry>,
        key: LayerCacheKey,
        (ox, oy, w, h): (i32, i32, u16, u16),
        plan: &CachePlan,
        raster: &mut RasterFn<'_>,
    ) -> CacheEntry {
        // Reuse the old pixels' allocation once nothing else shares them
        // (its stored composite is dropped with the rest of the entry).
        let mut pixmap = old
            .map(|CacheEntry { pixmap, .. }| pixmap)
            .and_then(|p| Arc::try_unwrap(p).ok())
            .filter(|p| p.width() == w && p.height() == h)
            .unwrap_or_else(|| Pixmap::new(w, h));
        self.encode(&plan.transform, plan.canvas_to_device, raster);
        self.render_into(&mut pixmap, ox, oy);
        let pixmap = Arc::new(pixmap);
        CacheEntry {
            key,
            composite: Composite {
                image: Image {
                    image: ImageSource::Pixmap(Arc::clone(&pixmap)),
                    sampler: ImageSampler::default(),
                },
                transform: Affine::IDENTITY,
                rect: Rect::ZERO,
            },
            pixmap,
            origin: (ox, oy),
            canvas_to_device: plan.canvas_to_device,
            transform: plan.transform,
            decision: LayerCacheDecision {
                hit: false,
                composite: None,
                cached: None,
                current: key,
                live: plan.live,
            },
            frame: 0,
        }
    }

    /// Move the cached pixels by `(dx, dy)` whole pixels and rasterize the
    /// exposed edge strips at the shifted mapping.
    fn shift(&mut self, e: &mut CacheEntry, dx: i32, dy: i32, raster: &mut RasterFn<'_>) {
        let (w, h) = (i32::from(e.key.width_px), i32::from(e.key.height_px));
        let mut next = Pixmap::new(e.key.width_px, e.key.height_px);
        {
            let src = e.pixmap.data_as_u8_slice();
            let dst = next.data_as_u8_slice_mut();
            let stride = w as usize * 4;
            let (x0, x1) = (dx.max(0), (w + dx).min(w));
            let span = (x1 - x0).max(0) as usize * 4;
            for y in dy.max(0)..(h + dy).min(h) {
                let from = (y - dy) as usize * stride + (x0 - dx) as usize * 4;
                let to = y as usize * stride + x0 as usize * 4;
                dst[to..to + span].copy_from_slice(&src[from..from + span]);
            }
        }
        e.canvas_to_device = Affine::translate((f64::from(dx), f64::from(dy))) * e.canvas_to_device;
        // Exposed strips: full-width bands above / below the kept rows, then
        // the side band beside them.
        let (ky0, ky1) = (dy.max(0), (h + dy).min(h));
        let mut strips = Vec::new();
        if ky0 > 0 {
            strips.push((0, 0, w, ky0));
        }
        if ky1 < h {
            strips.push((0, ky1, w, h - ky1));
        }
        if dx > 0 {
            strips.push((0, ky0, dx, ky1 - ky0));
        } else if dx < 0 {
            strips.push((w + dx, ky0, -dx, ky1 - ky0));
        }
        self.encode(&e.transform, e.canvas_to_device, raster);
        let mut strip = Pixmap::new(1, 1);
        for (sx, sy, sw, sh) in strips {
            if sw <= 0 || sh <= 0 {
                continue;
            }
            let (sw16, sh16) = (sw as u16, sh as u16);
            if strip.width() != sw16 || strip.height() != sh16 {
                strip = Pixmap::new(sw16, sh16);
            }
            self.render_into(&mut strip, e.origin.0 + sx, e.origin.1 + sy);
            let strip_px = u64::from(sw16) * u64::from(sh16);
            self.total.exposed_strip_px += strip_px;
            self.this_frame.exposed_strip_px += strip_px;
            let src = strip.data_as_u8_slice();
            let dst = next.data_as_u8_slice_mut();
            let row = sw as usize * 4;
            for r in 0..sh as usize {
                let to = (sy as usize + r) * w as usize * 4 + sx as usize * 4;
                dst[to..to + row].copy_from_slice(&src[r * row..(r + 1) * row]);
            }
        }
        next.set_may_have_transparency(true);
        e.pixmap = Arc::new(next);
    }

    fn encode(
        &mut self,
        transform: &CanvasTransform,
        canvas_to_device: Affine,
        raster: &mut RasterFn<'_>,
    ) {
        let (w, h) = (self.width, self.height);
        let ctx = self.ctx.get_or_insert_with(|| RenderContext::new(w, h));
        ctx.reset();
        raster(ctx, &mut self.resources, transform, canvas_to_device);
        ctx.flush();
    }

    /// Render the encoded layers into `target` whose top-left is device
    /// pixel `(x, y)`.
    fn render_into(&mut self, target: &mut Pixmap, x: i32, y: i32) {
        if let Some(ctx) = self.ctx.as_ref() {
            ctx.render_with(
                &mut *target,
                &mut self.resources,
                RasterizerSettings {
                    offset: (-x, -y),
                    ..RasterizerSettings::default()
                },
            );
        }
        target.set_may_have_transparency(true);
    }
}
