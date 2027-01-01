//! Deterministic CPU rasterizer powered by `vello_cpu 0.4.0`.
//!
//! Produces premultiplied RGBA8 (`render_rgba`) and premultiplied BGRA8
//! (`render_bgra_premul`, matching DirectComposition `DXGI_FORMAT_B8G8R8A8_UNORM`
//! with `DXGI_ALPHA_MODE_PREMULTIPLIED`).

use std::sync::Arc;

use kurbo::{
    Affine, BezPath, Cap, Circle, Join, PathEl, Point, Rect, RoundedRect, RoundedRectRadii, Shape,
    Stroke,
};
use parley::{Layout, PositionedLayoutItem};
use peniko::{Fill, Gradient, ImageSampler};
use vello_cpu::{
    Glyph, Image, ImageSource, PaintType, Pixmap, RasterizerSettings, RenderContext, Resources,
};

use crate::attrs::TextProps;
use crate::canvas::{
    CanvasTransform, Column, LayerKind, LayerPaint, LayerPick, LayerSpace, LayerTarget, MarkSpace,
    ScaleBarAnchor, ScaleBarProps, ScaleBarUnits, paint_layer, unpack_color,
};
use crate::layer_cache::{CachePlan, LayerCacheDecision, LayerCacheStats, LayerCaches};
use crate::scene::{
    DragState, SCROLLBAR_GUTTER_DIP, SCROLLBAR_THUMB_HOVER_DIP, SCROLLBAR_THUMB_REST_DIP, Scene,
    SceneImage, SceneNode, ScrollbarAxis, build_parley_text_layout,
};
use crate::text_edit::{text_edit_gutter_rows, text_edit_gutter_width};
use crate::transition::{Easing, TransitionProp};
use crate::types::{
    ColorBrush, DragAxis, DragGhost, DropPlacement, EdgeWidths, ElevationAnchor, ElevationBorder,
    ElevationMapping, FillRule, ImageFit, NodeId, NodeKind, ScrollAxis, ScrollbarMode, ShadowLayer,
    ShapeKind, StrokeScaling, TextAlign, TextWrap,
};
use crate::viewport::SelectionGesture;

/// Maximum width or height in physical pixels for off-screen canvas export.
pub const MAX_EXPORT_DIM: u32 = 8192;

/// Maximum pixel count (32 megapixels = 128 MiB RGBA8) for off-screen canvas export.
pub const MAX_EXPORT_PIXELS: u64 = 33_554_432;

/// Failure returned by [`Scene::render_node_rgba`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ExportError {
    /// No node exists with the requested id.
    NotFound,
    /// The target node has empty layout bounds or non-positive scale.
    EmptyBounds,
    /// The scaled output exceeds [`MAX_EXPORT_DIM`] or [`MAX_EXPORT_PIXELS`].
    TooLarge,
}

/// One computed row of the zero-turn cartographic scale bar.
#[derive(Clone, Debug, PartialEq)]
pub struct ScaleBarEntry {
    pub label: String,
    pub bar_dip: f64,
}

/// Computed 1–2–5 nice-length layout for `canvas-scale-bar`.
#[derive(Clone, Debug, PartialEq)]
pub struct ScaleBarLayout {
    pub primary: ScaleBarEntry,
    pub secondary: Option<ScaleBarEntry>,
}

/// Find the largest 1–2–5 nice number `<= max_val` (finite and `> 0.0`).
#[must_use]
pub fn nice_125(max_val: f64) -> Option<f64> {
    if !max_val.is_finite() || max_val <= 0.0 {
        return None;
    }
    let exp = max_val.log10().floor();
    let base = 10.0_f64.powf(exp);
    if !base.is_finite() || base <= 0.0 {
        return None;
    }
    let ratio = max_val / base;
    let mult = if ratio >= 5.0 {
        5.0
    } else if ratio >= 2.0 {
        2.0
    } else {
        1.0
    };
    Some(mult * base)
}

fn format_nice_number(v: f64) -> String {
    let rounded = v.round();
    if (v - rounded).abs() < 1e-6 * v.abs().max(1.0) && rounded.abs() < 1e15 {
        format!("{}", rounded as i64)
    } else {
        let s = format!("{v:.2}");
        s.trim_end_matches('0').trim_end_matches('.').to_owned()
    }
}

fn metric_entry(meters_per_dip: f64, max_width_dip: f64) -> Option<ScaleBarEntry> {
    let max_m = meters_per_dip * max_width_dip;
    let nice_m = nice_125(max_m)?;
    let bar_dip = nice_m / meters_per_dip;
    let label = if nice_m >= 1000.0 {
        format!("{} km", format_nice_number(nice_m / 1000.0))
    } else if nice_m >= 1.0 {
        format!("{} m", format_nice_number(nice_m))
    } else if nice_m >= 0.01 {
        format!("{} cm", format_nice_number(nice_m * 100.0))
    } else {
        format!("{} mm", format_nice_number(nice_m * 1000.0))
    };
    Some(ScaleBarEntry { label, bar_dip })
}

fn imperial_entry(meters_per_dip: f64, max_width_dip: f64) -> Option<ScaleBarEntry> {
    const METERS_PER_MILE: f64 = 1609.344;
    const METERS_PER_FOOT: f64 = 0.3048;
    let max_m = meters_per_dip * max_width_dip;
    if max_m >= METERS_PER_MILE {
        let nice_mi = nice_125(max_m / METERS_PER_MILE)?;
        let bar_dip = (nice_mi * METERS_PER_MILE) / meters_per_dip;
        Some(ScaleBarEntry {
            label: format!("{} mi", format_nice_number(nice_mi)),
            bar_dip,
        })
    } else {
        let nice_ft = nice_125(max_m / METERS_PER_FOOT)?;
        let bar_dip = (nice_ft * METERS_PER_FOOT) / meters_per_dip;
        Some(ScaleBarEntry {
            label: format!("{} ft", format_nice_number(nice_ft)),
            bar_dip,
        })
    }
}

/// Compute the 1–2–5 scale bar entry/entries for `meters_per_dip`, `max_width_dip`,
/// and `units`.
#[must_use]
pub fn compute_scale_bar(
    meters_per_dip: f64,
    max_width_dip: f64,
    units: ScaleBarUnits,
) -> Option<ScaleBarLayout> {
    if !meters_per_dip.is_finite()
        || meters_per_dip <= 0.0
        || !max_width_dip.is_finite()
        || max_width_dip <= 0.0
    {
        return None;
    }
    match units {
        ScaleBarUnits::Metric => Some(ScaleBarLayout {
            primary: metric_entry(meters_per_dip, max_width_dip)?,
            secondary: None,
        }),
        ScaleBarUnits::Imperial => Some(ScaleBarLayout {
            primary: imperial_entry(meters_per_dip, max_width_dip)?,
            secondary: None,
        }),
        ScaleBarUnits::Dual => Some(ScaleBarLayout {
            primary: metric_entry(meters_per_dip, max_width_dip)?,
            secondary: imperial_entry(meters_per_dip, max_width_dip),
        }),
    }
}

/// Rendered premultiplied pixel buffer.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RenderedFrame {
    pub width: u32,
    pub height: u32,
    /// Premultiplied RGBA8 or BGRA8 bytes (`width * height * 4`).
    pub pixels: Vec<u8>,
}

/// Damage covering more than this fraction of the frame repaints it all:
/// a single full raster is cheaper than many large tiles.
pub const FULL_FRAME_DAMAGE_RATIO: f64 = 0.65;

/// An integer rectangle of physical pixels in a frame.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PixelRect {
    pub x: u32,
    pub y: u32,
    pub w: u32,
    pub h: u32,
}

impl PixelRect {
    /// Number of pixels covered.
    #[must_use]
    pub const fn area(&self) -> u64 {
        self.w as u64 * self.h as u64
    }

    fn touches(&self, other: &Self) -> bool {
        self.x <= other.x + other.w
            && other.x <= self.x + self.w
            && self.y <= other.y + other.h
            && other.y <= self.y + self.h
    }

    fn union(&self, other: &Self) -> Self {
        let x = self.x.min(other.x);
        let y = self.y.min(other.y);
        Self {
            x,
            y,
            w: (self.x + self.w).max(other.x + other.w) - x,
            h: (self.y + self.h).max(other.y + other.h) - y,
        }
    }
}

/// What `SceneRenderer::render_damage_bgra` changed in its retained frame.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DamageRender {
    /// The whole frame was rasterized (first frame, resize, full damage or
    /// damage above `FULL_FRAME_DAMAGE_RATIO`).
    pub full: bool,
    /// Disjoint pixel rectangles whose contents changed (the whole frame
    /// when `full`; empty when nothing was damaged).
    pub dirty: Vec<PixelRect>,
    /// Pixels rasterized to produce this frame.
    pub rasterized_px: u64,
    /// Canvases whose cached world-layer raster was composited this frame
    /// (`Op::LayerCacheHit`).
    pub layer_cache_hits: u64,
    /// Canvases whose world layers were (re-)rasterized into their cache
    /// this frame (`Op::LayerCacheMiss`).
    pub layer_cache_misses: u64,
    /// Newly exposed edge-strip pixels rasterized into canvas layer caches
    /// during cached pans this frame (`Op::ExposedStripPx`).
    pub exposed_strip_px: u64,
}

/// Reusable `vello_cpu` rasterizer holding cached glyph/paint resources and
/// the last rendered frame, so later frames rasterize only their damage.
pub struct SceneRenderer {
    ctx: RenderContext,
    resources: Resources,
    pixmap: Pixmap,
    width: u16,
    height: u16,
    /// BGRA mirror of `pixmap` for the presenter.
    bgra: Vec<u8>,
    /// `pixmap` and `bgra` hold the complete current frame.
    retained: bool,
    /// Reused scratch target for damage tiles.
    tile: Pixmap,
    /// World-layer raster caches of `prim-canvas` nodes.
    caches: LayerCaches,
}

impl SceneRenderer {
    /// Create a renderer for the given physical pixel dimensions.
    #[must_use]
    pub fn new(width: u16, height: u16) -> Self {
        let w = width.max(1);
        let h = height.max(1);
        Self {
            ctx: RenderContext::new(w, h),
            resources: Resources::new(),
            pixmap: Pixmap::new(w, h),
            width: w,
            height: h,
            bgra: Vec::new(),
            retained: false,
            tile: Pixmap::new(1, 1),
            caches: LayerCaches::new(),
        }
    }

    /// World-layer cache hits and misses since this renderer was created.
    #[must_use]
    pub const fn layer_cache_stats(&self) -> LayerCacheStats {
        self.caches.total()
    }

    /// The last world-layer cache decision for `canvas`, if it is cached.
    #[must_use]
    pub fn layer_cache_decision(&self, canvas: NodeId) -> Option<LayerCacheDecision> {
        self.caches.decision(canvas)
    }

    /// Start a frame: drop caches of canvases that are gone or uncached.
    fn begin_frame(&mut self, scene: &Scene) {
        self.caches.begin_frame(self.width, self.height, |id| {
            scene
                .nodes
                .get(&id)
                .is_some_and(|n| n.kind == NodeKind::Canvas && n.canvas_props.cache)
        });
    }

    fn ensure_size(&mut self, width: u16, height: u16) {
        let w = width.max(1);
        let h = height.max(1);
        if self.width != w || self.height != h {
            self.ctx = RenderContext::new(w, h);
            self.pixmap = Pixmap::new(w, h);
            self.width = w;
            self.height = h;
            self.retained = false;
        }
    }

    /// Rasterize `scene` into premultiplied RGBA8 pixels at `(width_px, height_px)`.
    pub fn render_rgba(
        &mut self,
        scene: &mut Scene,
        width_px: u16,
        height_px: u16,
    ) -> RenderedFrame {
        self.rasterize(scene, width_px, height_px);
        RenderedFrame {
            width: u32::from(self.width),
            height: u32::from(self.height),
            pixels: self.pixmap.data_as_u8_slice().to_vec(),
        }
    }

    /// Rasterize `scene` into premultiplied BGRA8 pixels ready for DirectComposition
    /// (`DXGI_FORMAT_B8G8R8A8_UNORM` + `DXGI_ALPHA_MODE_PREMULTIPLIED`).
    pub fn render_bgra_premul(
        &mut self,
        scene: &mut Scene,
        width_px: u16,
        height_px: u16,
    ) -> RenderedFrame {
        self.rasterize(scene, width_px, height_px);
        let rgba = self.pixmap.data_as_u8_slice();
        let mut bgra = vec![0u8; rgba.len()];
        swizzle_rgba_to_bgra(rgba, &mut bgra);
        RenderedFrame {
            width: u32::from(self.width),
            height: u32::from(self.height),
            pixels: bgra,
        }
    }

    fn rasterize(&mut self, scene: &mut Scene, width_px: u16, height_px: u16) {
        self.ensure_size(width_px, height_px);
        // One-shot renders replace the pixels without updating the mirror.
        self.retained = false;
        self.begin_frame(scene);
        self.encode(scene, None);
        self.ctx.render(&mut self.pixmap, &mut self.resources);
    }

    /// Record the scene's draw commands, skipping subtrees that cannot paint
    /// inside `cull` (viewport DIPs) when given.
    fn encode(&mut self, scene: &mut Scene, cull: Option<Rect>) {
        self.ctx.reset();
        let scale = f64::from(scene.scale());
        if let Some(root_id) = scene.root() {
            let root_transform = Affine::scale(scale);
            paint_subtree(
                &mut self.ctx,
                &mut self.resources,
                scene,
                root_id,
                root_transform,
                cull,
                &mut self.caches,
            );
            paint_dnd_overlay(
                &mut self.ctx,
                &mut self.resources,
                scene,
                root_transform,
                &mut self.caches,
            );
        }
        self.ctx.flush();
    }

    /// Bring the retained premultiplied BGRA8 frame up to date with `scene`
    /// at `(width_px, height_px)`, rasterizing only its damage when possible.
    ///
    /// Damage-clipped tiles are bit-identical to a full-frame raster: the
    /// tile renders the full-size scene with a negative rasterizer offset, so
    /// every pixel sees the same strips and coverage. Read the result with
    /// `bgra_frame`.
    pub fn render_damage_bgra(
        &mut self,
        scene: &mut Scene,
        width_px: u16,
        height_px: u16,
    ) -> DamageRender {
        self.ensure_size(width_px, height_px);
        self.begin_frame(scene);
        let (w, h) = (u32::from(self.width), u32::from(self.height));
        let tiles = if self.retained && !scene.damage().is_full() {
            damage_tiles(scene, w, h)
        } else {
            None
        };
        let Some(tiles) = tiles else {
            self.encode(scene, None);
            self.ctx.render(&mut self.pixmap, &mut self.resources);
            self.bgra.resize(self.pixmap.data_as_u8_slice().len(), 0);
            swizzle_rgba_to_bgra(self.pixmap.data_as_u8_slice(), &mut self.bgra);
            self.retained = true;
            let all = PixelRect { x: 0, y: 0, w, h };
            let cache = self.caches.this_frame();
            return DamageRender {
                full: true,
                dirty: vec![all],
                rasterized_px: all.area(),
                layer_cache_hits: cache.hits,
                layer_cache_misses: cache.misses,
                exposed_strip_px: cache.exposed_strip_px,
            };
        };
        let mut rasterized_px = 0;
        for tile in &tiles {
            self.render_tile(scene, *tile);
            rasterized_px += tile.area();
        }
        let cache = self.caches.this_frame();
        DamageRender {
            full: false,
            dirty: tiles,
            rasterized_px,
            layer_cache_hits: cache.hits,
            layer_cache_misses: cache.misses,
            exposed_strip_px: cache.exposed_strip_px,
        }
    }

    /// The retained premultiplied BGRA8 frame `(width, height, pixels)`, if
    /// `render_damage_bgra` produced one.
    #[must_use]
    pub fn bgra_frame(&self) -> Option<(u32, u32, &[u8])> {
        self.retained.then_some((
            u32::from(self.width),
            u32::from(self.height),
            self.bgra.as_slice(),
        ))
    }

    fn render_tile(&mut self, scene: &mut Scene, tile: PixelRect) {
        let scale = f64::from(scene.scale());
        let cull = Rect::new(
            f64::from(tile.x) / scale,
            f64::from(tile.y) / scale,
            f64::from(tile.x + tile.w) / scale,
            f64::from(tile.y + tile.h) / scale,
        );
        self.encode(scene, Some(cull));
        // Tile sizes are clamped to the frame, which fits in u16.
        let (tw, th) = (tile.w as u16, tile.h as u16);
        if self.tile.width() != tw || self.tile.height() != th {
            self.tile = Pixmap::new(tw, th);
        }
        self.ctx.render_with(
            &mut self.tile,
            &mut self.resources,
            RasterizerSettings {
                offset: (-(tile.x as i32), -(tile.y as i32)),
                ..RasterizerSettings::default()
            },
        );
        let stride = usize::from(self.width) * 4;
        let row_len = usize::from(tw) * 4;
        let src = self.tile.data_as_u8_slice();
        let dst = self.pixmap.data_as_u8_slice_mut();
        for row in 0..usize::from(th) {
            let from = row * row_len;
            let to = (tile.y as usize + row) * stride + tile.x as usize * 4;
            dst[to..to + row_len].copy_from_slice(&src[from..from + row_len]);
            swizzle_rgba_to_bgra(&src[from..from + row_len], &mut self.bgra[to..to + row_len]);
        }
    }
}

/// Convert each damaged DIP rect to clamped, merged physical-pixel tiles.
/// `None` asks for a full-frame raster (damage too large); an empty list
/// means nothing changed.
fn damage_tiles(scene: &Scene, width: u32, height: u32) -> Option<Vec<PixelRect>> {
    let scale = f64::from(scene.scale());
    let mut tiles: Vec<PixelRect> = Vec::new();
    for rect in scene.damage().rects() {
        let x0 = (rect.x0 * scale).floor().clamp(0.0, f64::from(width)) as u32;
        let y0 = (rect.y0 * scale).floor().clamp(0.0, f64::from(height)) as u32;
        let x1 = (rect.x1 * scale).ceil().clamp(0.0, f64::from(width)) as u32;
        let y1 = (rect.y1 * scale).ceil().clamp(0.0, f64::from(height)) as u32;
        if x1 <= x0 || y1 <= y0 {
            continue;
        }
        let mut tile = PixelRect {
            x: x0,
            y: y0,
            w: x1 - x0,
            h: y1 - y0,
        };
        // Merge until disjoint, so no pixel is rasterized or uploaded twice.
        while let Some(i) = tiles.iter().position(|t| t.touches(&tile)) {
            tile = tile.union(&tiles.swap_remove(i));
        }
        tiles.push(tile);
    }
    let area: u64 = tiles.iter().map(PixelRect::area).sum();
    let frame = u64::from(width) * u64::from(height);
    (area as f64 <= frame as f64 * FULL_FRAME_DAMAGE_RATIO).then_some(tiles)
}

/// Rectangles to upload into a flip-model back buffer before presenting.
///
/// A two-buffer `FLIP_SEQUENTIAL` swap chain hands back the buffer presented
/// two frames ago, so it must receive both this frame's and the previous
/// frame's changes. `None` asks for a full upload: after creation or a
/// resize (`needs_full`), on a full-frame render, or when the union would
/// cover more than `FULL_FRAME_DAMAGE_RATIO` of the frame.
#[must_use]
pub fn flip_upload_rects(
    current: &DamageRender,
    previous: &[PixelRect],
    needs_full: bool,
    width: u32,
    height: u32,
) -> Option<Vec<PixelRect>> {
    if needs_full || current.full {
        return None;
    }
    let mut rects: Vec<PixelRect> = Vec::new();
    for rect in current.dirty.iter().chain(previous) {
        let mut rect = *rect;
        while let Some(i) = rects.iter().position(|r| r.touches(&rect)) {
            rect = rect.union(&rects.swap_remove(i));
        }
        rects.push(rect);
    }
    let area: u64 = rects.iter().map(PixelRect::area).sum();
    let frame = u64::from(width) * u64::from(height);
    (area as f64 <= frame as f64 * FULL_FRAME_DAMAGE_RATIO).then_some(rects)
}

fn swizzle_rgba_to_bgra(src: &[u8], dst: &mut [u8]) {
    let (dst_chunks, _) = dst.as_chunks_mut::<4>();
    let (src_chunks, _) = src.as_chunks::<4>();
    for (d, s) in dst_chunks.iter_mut().zip(src_chunks) {
        *d = [s[2], s[1], s[0], s[3]];
    }
}

impl Scene {
    /// One-shot deterministic premultiplied RGBA8 rasterization at `(width_px, height_px)`.
    pub fn render_rgba(&mut self, width_px: u16, height_px: u16) -> RenderedFrame {
        let mut renderer = SceneRenderer::new(width_px, height_px);
        renderer.render_rgba(self, width_px, height_px)
    }

    /// One-shot deterministic premultiplied BGRA8 rasterization at `(width_px, height_px)`.
    pub fn render_bgra_premul(&mut self, width_px: u16, height_px: u16) -> RenderedFrame {
        let mut renderer = SceneRenderer::new(width_px, height_px);
        renderer.render_bgra_premul(self, width_px, height_px)
    }

    /// Render a single retained node (typically a `prim-canvas`) into an
    /// isolated off-screen premultiplied RGBA8 buffer at `scale`× resolution,
    /// without mutating any retained on-screen frame or [`LayerCaches`].
    ///
    /// For `NodeKind::Canvas`, `use_cache` is forced off so vectors rasterize
    /// crisply at the requested export scale, and transient hover/focus rings
    /// are omitted.
    pub fn render_node_rgba(
        &mut self,
        node: NodeId,
        scale: f32,
        bg: Option<peniko::Color>,
        include_screen_layers: bool,
    ) -> Result<RenderedFrame, ExportError> {
        if !scale.is_finite() || scale <= 0.0 {
            return Err(ExportError::EmptyBounds);
        }
        let Some((kind, rect)) = self.nodes.get(&node).map(|n| {
            let r = if n.kind == NodeKind::Canvas {
                n.content_rect()
            } else {
                n.abs_rect
            };
            (n.kind, r)
        }) else {
            return Err(ExportError::NotFound);
        };
        let s = f64::from(scale);
        let w_f = (rect.width() * s).round();
        let h_f = (rect.height() * s).round();
        if !w_f.is_finite() || !h_f.is_finite() || w_f < 1.0 || h_f < 1.0 {
            return Err(ExportError::EmptyBounds);
        }
        let w_px = w_f as u64;
        let h_px = h_f as u64;
        if w_px > u64::from(MAX_EXPORT_DIM)
            || h_px > u64::from(MAX_EXPORT_DIM)
            || w_px.saturating_mul(h_px) > MAX_EXPORT_PIXELS
        {
            return Err(ExportError::TooLarge);
        }
        let w16 = w_px as u16;
        let h16 = h_px as u16;
        let mut ctx = RenderContext::new(w16, h16);
        let mut resources = Resources::new();
        let mut pixmap = Pixmap::new(w16, h16);

        if let Some(bg_color) = bg {
            ctx.set_transform(Affine::IDENTITY);
            ctx.set_paint(bg_color);
            ctx.fill_rect(&Rect::new(0.0, 0.0, f64::from(w16), f64::from(h16)));
        }

        let origin_transform = Affine::scale(s) * Affine::translate((-rect.x0, -rect.y0));
        if kind == NodeKind::Canvas {
            paint_canvas_export(
                &mut ctx,
                &mut resources,
                self,
                node,
                origin_transform,
                s,
                include_screen_layers,
            );
        } else {
            let mut caches = LayerCaches::new();
            caches.begin_frame(w16, h16, |_| false);
            paint_subtree(
                &mut ctx,
                &mut resources,
                self,
                node,
                origin_transform,
                None,
                &mut caches,
            );
        }
        ctx.flush();
        ctx.render(&mut pixmap, &mut resources);
        Ok(RenderedFrame {
            width: u32::from(w16),
            height: u32::from(h16),
            pixels: pixmap.data_as_u8_slice().to_vec(),
        })
    }
}

fn paint_subtree(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    node_id: NodeId,
    parent_transform: Affine,
    cull: Option<Rect>,
    caches: &mut LayerCaches,
) {
    let Some((
        opacity,
        local_affine,
        rect,
        radius,
        clip,
        kind,
        children,
        has_sticky_children,
        stuck_flags,
        bounds,
    )) = scene.nodes.get(&node_id).map(|n| {
        (
            n.effective_opacity(),
            n.local_affine(),
            n.abs_rect,
            n.effective_radius(),
            n.paint_props.clip || n.kind == NodeKind::Scroll || n.kind == NodeKind::TextEdit,
            n.kind,
            n.children.clone(),
            n.has_sticky_children,
            (
                n.is_stuck_top,
                n.is_stuck_bottom,
                n.is_stuck_left,
                n.is_stuck_right,
            ),
            n.damage_bounds(),
        )
    })
    else {
        return;
    };
    // `damage_bounds` covers everything the node itself paints; a clipping
    // node also bounds its children.
    let paints_into_cull = cull.is_none_or(|c| c.overlaps(bounds));
    if !paints_into_cull && (clip || children.is_empty()) {
        return;
    }

    if opacity <= 0.0 || rect.width() <= 0.0 || rect.height() <= 0.0 {
        return;
    }

    // `transform` then centre `scale`, both applied after layout.
    let node_transform = parent_transform * local_affine;

    let pushed_opacity = opacity < 1.0;
    if pushed_opacity {
        ctx.push_opacity_layer(opacity);
    }

    // Paint node's own background / shape / text / text-edit content.
    if paints_into_cull {
        paint_node_self(ctx, resources, scene, node_id, node_transform);
    }

    // Clip children if requested or scroll container.
    let pushed_clip = clip && (!children.is_empty() || kind == NodeKind::Scroll);
    if pushed_clip {
        ctx.set_transform(node_transform);
        let clip_path = if kind == NodeKind::Scroll {
            scene.nodes[&node_id].scrollport_clip().to_path(0.1)
        } else {
            rounded_rect_path(rect, radius)
        };
        ctx.push_clip_layer(&clip_path);
    }

    if kind == NodeKind::Canvas {
        paint_canvas_layers(ctx, resources, scene, node_id, node_transform, cull, caches);
    } else if kind != NodeKind::Text && kind != NodeKind::TextEdit {
        if !has_sticky_children {
            for cid in children {
                paint_subtree(ctx, resources, scene, cid, node_transform, cull, caches);
            }
        } else {
            // Ranks 0 and 1 are scrolling rows and pinned columns. Their
            // pixels must never blend into the fixed header at fractional DPI.
            let body = scene.nodes[&node_id].virtual_body_rect();
            if let Some(rect) = body {
                ctx.set_transform(node_transform);
                ctx.push_clip_layer(&rect.to_path(0.1));
            }
            for rank in 0u8..=3u8 {
                if rank == 2 && body.is_some() {
                    ctx.pop_layer();
                }
                for &cid in &children {
                    let child_rank = scene
                        .nodes
                        .get(&cid)
                        .map_or(0, |c| c.layout_props.sticky.paint_rank());
                    if child_rank == rank {
                        paint_subtree(ctx, resources, scene, cid, node_transform, cull, caches);
                    }
                }
            }
        }
    }

    // Pass 4: Built-in Fluent 2 scrollbars above sticky headers/footers, clipped to scrollport.
    if kind == NodeKind::Scroll {
        if scene.nodes[&node_id].scroll_props.scrollbar_mode == ScrollbarMode::Gutter {
            // Reserved tracks live outside the children's clip.
            ctx.pop_layer();
            ctx.set_transform(node_transform);
            ctx.push_clip_layer(&rounded_rect_path(rect, radius));
            paint_gutter_chrome_extension(ctx, scene, node_id, node_transform);
        }
        paint_scrollbars(ctx, scene, node_id, node_transform);
    }

    if pushed_clip {
        ctx.pop_layer();
    }

    // 4 DIP soft edge shadow (or 1 DIP HC hairline) along stuck edges of sticky nodes.
    if paints_into_cull && (stuck_flags.0 || stuck_flags.1 || stuck_flags.2 || stuck_flags.3) {
        paint_sticky_edge_cues(ctx, scene, rect, stuck_flags, node_transform);
    }

    if pushed_opacity {
        ctx.pop_layer();
    }
}

fn paint_sticky_edge_cues(
    ctx: &mut RenderContext,
    scene: &Scene,
    rect: Rect,
    (stuck_top, stuck_bottom, stuck_left, stuck_right): (bool, bool, bool, bool),
    transform: Affine,
) {
    let chrome = scene.chrome_colors();
    let shadow_color = chrome.sticky_shadow;
    let transparent = shadow_color.with_alpha(0.0);
    let band = if chrome.sticky_hairline { 1.0 } else { 4.0 };
    ctx.set_transform(transform);

    if stuck_top {
        let r = Rect::new(rect.x0, rect.y1, rect.x1, rect.y1 + band);
        if chrome.sticky_hairline {
            ctx.set_paint(shadow_color);
        } else {
            ctx.set_paint(
                Gradient::new_linear((r.x0, r.y0), (r.x0, r.y1))
                    .with_stops([(0.0, shadow_color), (1.0, transparent)]),
            );
        }
        ctx.fill_rect(&r);
    }
    if stuck_bottom {
        let r = Rect::new(rect.x0, rect.y0 - band, rect.x1, rect.y0);
        if chrome.sticky_hairline {
            ctx.set_paint(shadow_color);
        } else {
            ctx.set_paint(
                Gradient::new_linear((r.x0, r.y1), (r.x0, r.y0))
                    .with_stops([(0.0, shadow_color), (1.0, transparent)]),
            );
        }
        ctx.fill_rect(&r);
    }
    if stuck_left {
        let r = Rect::new(rect.x1, rect.y0, rect.x1 + band, rect.y1);
        if chrome.sticky_hairline {
            ctx.set_paint(shadow_color);
        } else {
            ctx.set_paint(
                Gradient::new_linear((r.x0, r.y0), (r.x1, r.y0))
                    .with_stops([(0.0, shadow_color), (1.0, transparent)]),
            );
        }
        ctx.fill_rect(&r);
    }
    if stuck_right {
        let r = Rect::new(rect.x0 - band, rect.y0, rect.x0, rect.y1);
        if chrome.sticky_hairline {
            ctx.set_paint(shadow_color);
        } else {
            ctx.set_paint(
                Gradient::new_linear((r.x1, r.y0), (r.x0, r.y0))
                    .with_stops([(0.0, shadow_color), (1.0, transparent)]),
            );
        }
        ctx.fill_rect(&r);
    }
}

fn extend_node_into_gutter(
    ctx: &mut RenderContext,
    node: &SceneNode,
    gutter_x0: f64,
    gutter_x1: f64,
    clip_y0: f64,
    clip_y1: f64,
) {
    let ny0 = node.abs_rect.y0.max(clip_y0);
    let ny1 = node.abs_rect.y1.min(clip_y1);
    if ny1 <= ny0 || node.abs_rect.x1 < gutter_x0 - 1.0 {
        return;
    }
    let strip = Rect::new(gutter_x0, ny0, gutter_x1, ny1);
    if let Some(fill) = fill_paint(node, strip) {
        ctx.set_paint(fill);
        ctx.fill_rect(&strip);
    }
    if let Some(border_color) = node.effective_border_color() {
        let bw = node.paint_props.border_width;
        if bw.top > 0.0 && node.abs_rect.y0 >= clip_y0 - 0.5 && node.abs_rect.y0 < clip_y1 {
            ctx.set_paint(border_color);
            ctx.fill_rect(&Rect::new(
                gutter_x0,
                node.abs_rect.y0,
                gutter_x1,
                (node.abs_rect.y0 + f64::from(bw.top)).min(clip_y1),
            ));
        }
        if bw.bottom > 0.0 && node.abs_rect.y1 <= clip_y1 + 0.5 && node.abs_rect.y1 > clip_y0 {
            ctx.set_paint(border_color);
            ctx.fill_rect(&Rect::new(
                gutter_x0,
                (node.abs_rect.y1 - f64::from(bw.bottom)).max(clip_y0),
                gutter_x1,
                node.abs_rect.y1,
            ));
        }
    }
}

/// Extend sticky header/footer backgrounds and horizontal borders across the
/// reserved right scrollbar gutter so headers never show a bare 12px notch.
/// When the scrollport does not overflow vertically, also extend visible body
/// rows across the unused vertical gutter.
fn paint_gutter_chrome_extension(
    ctx: &mut RenderContext,
    scene: &Scene,
    scroll_id: NodeId,
    transform: Affine,
) {
    let Some(scroll) = scene.nodes.get(&scroll_id) else {
        return;
    };
    if !matches!(scroll.scroll_props.axis, ScrollAxis::Y | ScrollAxis::Both) {
        return;
    }
    let r = scroll.content_rect();
    let gutter_x0 = (r.x1 - SCROLLBAR_GUTTER_DIP).max(r.x0);
    if r.x1 <= gutter_x0 || r.height() <= 0.0 {
        return;
    }
    let has_v = Scene::scrollbar_geom(scroll, ScrollbarAxis::Vertical).is_some();
    let has_h = Scene::scrollbar_geom(scroll, ScrollbarAxis::Horizontal).is_some();
    let (top_chrome_h, bottom_chrome_h) = scroll.virtual_scroll.as_deref().map_or(
        (scroll.sticky_top_chrome_h, scroll.sticky_bottom_chrome_h),
        |vs| (vs.top_chrome_h, vs.bottom_chrome_h),
    );
    let corner = if has_h { SCROLLBAR_GUTTER_DIP } else { 0.0 };
    let body_y0 = r.y0 + top_chrome_h;
    let body_y1 = (r.y1 - corner - bottom_chrome_h).max(body_y0);

    ctx.set_transform(transform);
    for &cid in &scroll.children {
        let Some(child) = scene.nodes.get(&cid) else {
            continue;
        };
        if child.layout_props.sticky.top || child.layout_props.sticky.bottom {
            extend_node_into_gutter(ctx, child, gutter_x0, r.x1, r.y0, r.y1 - corner);
        } else if !has_v {
            extend_node_into_gutter(ctx, child, gutter_x0, r.x1, body_y0, body_y1);
            // Also extend rows nested inside a single list body wrapper box.
            if child.kind == NodeKind::Box && child.effective_fill().is_none() {
                for &gcid in &child.children {
                    if let Some(grandchild) = scene.nodes.get(&gcid) {
                        extend_node_into_gutter(ctx, grandchild, gutter_x0, r.x1, body_y0, body_y1);
                    }
                }
            }
        }
    }
    if has_v && has_h {
        let chrome = scene.chrome_colors();
        ctx.set_paint(chrome.scroll_track);
        ctx.fill_rect(&Rect::new(
            gutter_x0,
            (r.y1 - SCROLLBAR_GUTTER_DIP).max(r.y0),
            r.x1,
            r.y1,
        ));
    }
}

fn paint_scrollbars(ctx: &mut RenderContext, scene: &Scene, scroll_id: NodeId, transform: Affine) {
    let Some(node) = scene.nodes.get(&scroll_id) else {
        return;
    };
    if node.scroll_props.scrollbar_mode == ScrollbarMode::Hidden {
        return;
    }
    let chrome = scene.chrome_colors();
    let mode = node.scroll_props.scrollbar_mode;
    let hovered = scene.scrollbar_hover();
    let pressed = scene.scrollbar_pressed();

    ctx.set_transform(transform);
    for axis in [ScrollbarAxis::Vertical, ScrollbarAxis::Horizontal] {
        let Some(geom) = Scene::scrollbar_geom(node, axis) else {
            continue;
        };
        let is_pressed = pressed == Some((scroll_id, axis));
        let is_hovered = hovered == Some((scroll_id, axis));
        let expanded = is_pressed || is_hovered;

        if mode == ScrollbarMode::Gutter || expanded {
            ctx.set_paint(chrome.scroll_track);
            ctx.fill_rect(&geom.track_rect);
        }

        let thickness = if expanded {
            SCROLLBAR_THUMB_HOVER_DIP
        } else {
            SCROLLBAR_THUMB_REST_DIP
        };
        let inset = ((SCROLLBAR_GUTTER_DIP - thickness) * 0.5).max(1.0);
        let visual_thumb = match axis {
            ScrollbarAxis::Vertical => Rect::new(
                (geom.thumb_rect.x1 - inset - thickness).max(geom.thumb_rect.x0),
                geom.thumb_rect.y0 + 1.0,
                geom.thumb_rect.x1 - inset,
                (geom.thumb_rect.y1 - 1.0).max(geom.thumb_rect.y0 + 2.0),
            ),
            ScrollbarAxis::Horizontal => Rect::new(
                geom.thumb_rect.x0 + 1.0,
                (geom.thumb_rect.y1 - inset - thickness).max(geom.thumb_rect.y0),
                (geom.thumb_rect.x1 - 1.0).max(geom.thumb_rect.x0 + 2.0),
                geom.thumb_rect.y1 - inset,
            ),
        };
        let thumb_color = if is_pressed {
            chrome.scroll_thumb_pressed
        } else if is_hovered {
            chrome.scroll_thumb_hover
        } else {
            chrome.scroll_thumb
        };
        let radius = (thickness * 0.5) as f32;
        ctx.set_paint(thumb_color);
        let pill = rounded_rect_path(visual_thumb, radius);
        ctx.fill_path(&pill);
    }
}

fn paint_dnd_overlay(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    root_transform: Affine,
    caches: &mut LayerCaches,
) {
    let DragState::Dragging {
        source_node,
        axis,
        ghost,
        start_pt,
        pointer_pt,
        grab_offset,
        last_over,
        ..
    } = scene.drag_state().clone()
    else {
        return;
    };

    let chrome = scene.chrome_colors();

    // 1. Paint drop insertion bar or inside-target highlight over target box.
    if let Some(target) = last_over
        && let Some(rect) = scene.nodes.get(&target.node).map(|n| n.abs_rect)
        && rect.width() > 0.0
        && rect.height() > 0.0
    {
        ctx.set_transform(root_transform);
        match target.placement {
            DropPlacement::Inside => {
                let path = rounded_rect_path(rect, 4.0);
                ctx.set_paint(chrome.dnd_target_fill);
                ctx.fill_path(&path);
                ctx.set_paint(chrome.dnd_indicator);
                ctx.set_stroke(Stroke::new(2.0));
                ctx.stroke_path(&path);
            }
            DropPlacement::Before | DropPlacement::After => {
                ctx.set_paint(chrome.dnd_indicator);
                let (p0, p1, bar) = if target.horizontal {
                    let x = if target.placement == DropPlacement::Before {
                        rect.x0
                    } else {
                        rect.x1
                    };
                    (
                        Point::new(x, rect.y0),
                        Point::new(x, rect.y1),
                        Rect::new(x - 1.0, rect.y0, x + 1.0, rect.y1),
                    )
                } else {
                    let y = if target.placement == DropPlacement::Before {
                        rect.y0
                    } else {
                        rect.y1
                    };
                    (
                        Point::new(rect.x0, y),
                        Point::new(rect.x1, y),
                        Rect::new(rect.x0, y - 1.0, rect.x1, y + 1.0),
                    )
                };
                ctx.fill_rect(&bar);
                let cap0 = Circle::new(p0, 2.0).to_path(0.1);
                let cap1 = Circle::new(p1, 2.0).to_path(0.1);
                ctx.fill_path(&cap0);
                ctx.fill_path(&cap1);
            }
        }
    }

    // 2. Paint floating drag ghost outside all clip rects.
    let Some((src_rect, fallback_label)) = scene
        .nodes
        .get(&source_node)
        .map(|n| (n.abs_rect, n.a11y.name.clone().unwrap_or_default()))
    else {
        return;
    };
    let mut gx = pointer_pt.x - grab_offset.x;
    let mut gy = pointer_pt.y - grab_offset.y;
    match axis {
        DragAxis::Both => {}
        DragAxis::Horizontal => gy = start_pt.y - grab_offset.y,
        DragAxis::Vertical => gx = start_pt.x - grab_offset.x,
    }

    match ghost {
        DragGhost::None => {}
        DragGhost::Clone => {
            let dx = gx - src_rect.x0;
            let dy = gy - src_rect.y0;
            let ghost_transform = root_transform * Affine::translate((dx, dy));
            ctx.push_opacity_layer(0.85);
            paint_subtree(
                ctx,
                resources,
                scene,
                source_node,
                ghost_transform,
                None,
                caches,
            );
            ctx.set_transform(ghost_transform);
            ctx.set_paint(chrome.dnd_ghost_border);
            ctx.set_stroke(Stroke::new(1.0));
            let outline = rounded_rect_path(src_rect, 4.0);
            ctx.stroke_path(&outline);
            ctx.pop_layer();
        }
        DragGhost::Pill(label) => {
            let text = if label.is_empty() {
                fallback_label
            } else {
                label
            };
            let pill_w = ((text.chars().count() as f64) * 7.5 + 24.0).clamp(48.0, 240.0);
            let pill_h = 28.0;
            let pill_rect = Rect::new(gx, gy, gx + pill_w, gy + pill_h);
            ctx.set_transform(root_transform);
            let pill_path = rounded_rect_path(pill_rect, 14.0);
            ctx.set_paint(chrome.dnd_ghost_bg);
            ctx.fill_path(&pill_path);
            ctx.set_paint(chrome.dnd_ghost_border);
            ctx.set_stroke(Stroke::new(1.0));
            ctx.stroke_path(&pill_path);
            if !text.is_empty() {
                let props = TextProps {
                    font_size: 12.0,
                    color: chrome.dnd_ghost_text,
                    ..TextProps::default()
                };
                let (font_cx, layout_cx) = scene.text_contexts_mut();
                let layout = build_parley_text_layout(
                    font_cx,
                    layout_cx,
                    &text,
                    &props,
                    chrome.dnd_ghost_text,
                    Some((pill_w - 16.0) as f32),
                    1.0,
                );
                draw_text_layout(
                    ctx,
                    resources,
                    &layout,
                    root_transform,
                    Point::new(pill_rect.x0 + 12.0, pill_rect.y0 + 6.0),
                    true,
                );
            }
        }
    }
}

/// Which marks a pass over a canvas's layers paints.
#[derive(Clone, Copy, PartialEq, Eq)]
enum LayerPass {
    /// Every mark, the hovered one in its hover style.
    Full,
    /// Every mark in its own style (the cached raster).
    Plain,
    /// Only hovered marks with a hover style (over the cached raster).
    HoverOnly,
}

/// Paint `layers` of a canvas, each inside its own opacity and optional
/// screen-space `layer-clip`.
fn paint_layer_list(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    layers: &[NodeId],
    target: &LayerTarget<'_>,
    pass: LayerPass,
) {
    for &layer in layers {
        let Some(resolved) = scene.resolved_layer(layer) else {
            continue;
        };
        let hovered = scene
            .hovered_mark(layer)
            .and_then(|id| resolved.index_of(id));
        let quad_images: Vec<Option<SceneImage>> = if resolved.kind == Some(LayerKind::Images) {
            scene
                .nodes
                .get(&layer)
                .map(|n| {
                    n.children
                        .iter()
                        .filter_map(|cid| {
                            let child = scene.nodes.get(cid)?;
                            (child.kind == NodeKind::Image).then(|| child.image.clone())
                        })
                        .collect()
                })
                .unwrap_or_default()
        } else {
            Vec::new()
        };
        let Some(node) = scene.nodes.get(&layer) else {
            continue;
        };
        let Some(props) = node.layer_props.as_deref() else {
            continue;
        };
        let (hovered, only) = match pass {
            LayerPass::Full => (hovered, None),
            LayerPass::Plain => (None, None),
            LayerPass::HoverOnly => {
                let styled = props.hover_fill.is_some() || props.hover_stroke.is_some();
                match hovered.filter(|_| styled) {
                    Some(i) => (Some(i), Some(i)),
                    None => continue,
                }
            }
        };
        let opacity = node.effective_opacity();
        if opacity <= 0.0 {
            continue;
        }
        let clip_rect = props.clip_in_layout(target.content);
        let mut layer_target = *target;
        if let Some(clip) = clip_rect {
            if clip.width() <= 0.0 || clip.height() <= 0.0 {
                continue;
            }
            layer_target.cull_dip = target.cull_dip.intersect(clip);
            if layer_target.cull_dip.width() <= 0.0 || layer_target.cull_dip.height() <= 0.0 {
                continue;
            }
        }
        if opacity < 1.0 {
            ctx.push_opacity_layer(opacity);
        }
        if let Some(clip) = clip_rect {
            ctx.set_transform(target.canvas_to_device);
            ctx.push_clip_layer(&clip.to_path(0.1));
        }
        let paint = LayerPaint {
            props,
            resolved: &resolved,
            hovered,
            only,
            hover_only: pass == LayerPass::HoverOnly,
            forced: scene.forced_colors().filter(|_| !props.hc_preserve_color),
            quad_images: &quad_images,
        };
        paint_layer(ctx, resources, &paint, &layer_target);
        if clip_rect.is_some() {
            ctx.pop_layer();
        }
        if opacity < 1.0 {
            ctx.pop_layer();
        }
    }
}

/// Paint the hovered mark of a cached `World` layer, then repaint any overlying
/// `World` layers `world[k + 1..]` clipped to that mark's expanded bounding box
/// so dots, labels, and cell annotations in higher layers stay visible on top
/// of the hovered mark in exact layer z-order.
fn paint_world_hover_overlay(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    world: &[NodeId],
    target: &LayerTarget<'_>,
) {
    for (k, &layer) in world.iter().enumerate() {
        let Some(resolved) = scene.resolved_layer(layer) else {
            continue;
        };
        let Some(hovered_idx) = scene
            .hovered_mark(layer)
            .and_then(|id| resolved.index_of(id))
        else {
            continue;
        };
        if !resolved.is_visible(hovered_idx) {
            continue;
        }
        let Some((styled, space_kind, stroke_scaling, clip_rect, opacity)) =
            scene.nodes.get(&layer).and_then(|n| {
                let p = n.layer_props.as_deref()?;
                Some((
                    p.hover_fill.is_some() || p.hover_stroke.is_some(),
                    p.space,
                    p.stroke_scaling,
                    p.clip_in_layout(target.content),
                    n.effective_opacity(),
                ))
            })
        else {
            continue;
        };
        if !styled || opacity <= 0.0 {
            continue;
        }

        let mut dirty_dip = {
            let space = MarkSpace::new(space_kind, target.transform, target.content);
            let stroke_w = resolved
                .mark_stroke_width(hovered_idx)
                .max(resolved.max_stroke_width);
            let stroke_pad = match stroke_scaling {
                StrokeScaling::Screen => stroke_w,
                StrokeScaling::World => {
                    if space.units_per_dip > 1e-6 {
                        stroke_w / space.units_per_dip
                    } else {
                        stroke_w
                    }
                }
            } + 4.0;
            resolved
                .mark_layout_bounds(hovered_idx, &space)
                .map_or(target.cull_dip, |b| b.inflate(stroke_pad, stroke_pad))
        };
        dirty_dip = dirty_dip.intersect(target.cull_dip);
        if let Some(clip) = clip_rect {
            dirty_dip = dirty_dip.intersect(clip);
        }
        if dirty_dip.width() <= 0.0 || dirty_dip.height() <= 0.0 {
            continue;
        }

        paint_layer_list(
            ctx,
            resources,
            scene,
            &world[k..=k],
            target,
            LayerPass::HoverOnly,
        );

        if k + 1 < world.len() {
            let overlay_target = LayerTarget {
                cull_dip: dirty_dip,
                ..*target
            };
            ctx.set_transform(target.canvas_to_device);
            ctx.push_clip_layer(&dirty_dip.to_path(0.1));
            paint_layer_list(
                ctx,
                resources,
                scene,
                &world[k + 1..],
                &overlay_target,
                LayerPass::Plain,
            );
            ctx.pop_layer();
        }
        break;
    }
}

/// Mixed clips are baked into the raster. Shifting or scaling that raster
/// would move the clips along with the marks.
fn world_cache_clip(scene: &Scene, world: &[NodeId], content: Rect) -> (Option<Rect>, bool) {
    let mut first_set = false;
    let mut shared: Option<Rect> = None;
    for id in world {
        let clip = scene
            .nodes
            .get(id)
            .and_then(|n| n.layer_props.as_deref())
            .and_then(|p| p.clip_in_layout(content));
        if !first_set {
            shared = clip;
            first_set = true;
        } else if shared != clip {
            return (None, false);
        }
    }
    (shared, true)
}

/// Paint an isolated export of a canvas node (uncached, crisp at `dpi`, no
/// transient hover/selection/focus overlays).
fn paint_canvas_export(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    canvas_id: NodeId,
    transform: Affine,
    dpi: f64,
    include_screen_layers: bool,
) {
    let Some((content, radius, canvas_transform, scale_bar, scale_bar_style, children)) =
        scene.nodes.get(&canvas_id).map(|canvas| {
            (
                canvas.content_rect(),
                canvas.effective_radius(),
                canvas.canvas_transform(),
                canvas.canvas_props.scale_bar,
                canvas.canvas_props.scale_bar_style,
                canvas.children.clone(),
            )
        })
    else {
        return;
    };
    let (world, screen): (Vec<NodeId>, Vec<NodeId>) = children.into_iter().partition(|id| {
        scene
            .nodes
            .get(id)
            .and_then(|n| n.layer_props.as_deref())
            .is_none_or(|p| p.space == LayerSpace::World)
    });
    ctx.set_transform(transform);
    ctx.push_clip_layer(&rounded_rect_path(content, radius));
    let target = LayerTarget {
        transform: &canvas_transform,
        content,
        canvas_to_device: transform,
        cull_dip: content,
        dpi,
    };
    paint_layer_list(ctx, resources, scene, &world, &target, LayerPass::Plain);
    if include_screen_layers {
        paint_layer_list(ctx, resources, scene, &screen, &target, LayerPass::Plain);
        if let Some(sb) = scale_bar {
            paint_scale_bar(
                ctx,
                resources,
                scene,
                content,
                &canvas_transform,
                transform,
                sb,
                scale_bar_style,
            );
        }
    }
    ctx.pop_layer();
}

/// Combined content revision of a canvas's world layers: which layers, in
/// which order, at which content revision and opacity, under which forced
/// colours.
fn world_content_rev(scene: &Scene, layers: &[NodeId]) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::hash::DefaultHasher::new();
    if let Some(f) = scene.forced_colors() {
        for c in [f.window, f.text, f.highlight] {
            c.to_rgba8().to_u32().hash(&mut h);
        }
    }
    for id in layers {
        id.hash(&mut h);
        if let Some(n) = scene.nodes.get(id) {
            n.content_rev.hash(&mut h);
            n.effective_opacity().to_bits().hash(&mut h);
        }
    }
    h.finish()
}

/// Paint the layers of canvas `canvas_id` clipped to its content box:
/// world layers (through the canvas's raster cache when `canvas-cache` is
/// `auto`), then screen layers above them, then the focused-mark ring.
/// `transform` maps the canvas's layout space (DIPs) to device pixels.
fn paint_canvas_layers(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    canvas_id: NodeId,
    transform: Affine,
    cull: Option<Rect>,
    caches: &mut LayerCaches,
) {
    let dpi = f64::from(scene.scale());
    let Some(canvas) = scene.nodes.get(&canvas_id) else {
        return;
    };
    let content = canvas.content_rect();
    let radius = canvas.effective_radius();
    let canvas_transform = canvas.canvas_transform();
    let rest_transform = canvas.rest_canvas_transform();
    let use_cache = canvas.canvas_props.cache;
    let live = canvas
        .viewport_state()
        .is_some_and(|v| v.gesture.is_moving());
    let live_vp = canvas.live_viewport();
    let scale_x = live_vp.scale_x;
    let scale_y = live_vp.scale_y;
    let brush_bounds = canvas.canvas_props.brush_bounds_in_layout(content);
    let brush_style = canvas.canvas_props.brush_style;
    let scale_bar = canvas.canvas_props.scale_bar;
    let scale_bar_style = canvas.canvas_props.scale_bar_style;
    let selection_gesture = canvas.selection_gesture.clone();
    // The part of the content box this pass can touch, in layout space.
    let world_affine = canvas.world_affine();
    let to_layout = (world_affine.determinant().abs() > 1e-12).then(|| world_affine.inverse());
    let cull_dip = match (cull, to_layout) {
        (Some(c), Some(inv)) => inv.transform_rect_bbox(c).intersect(content),
        _ => content,
    };
    if cull_dip.width() <= 0.0 || cull_dip.height() <= 0.0 {
        return;
    }
    let (world, screen): (Vec<NodeId>, Vec<NodeId>) =
        canvas.children.iter().copied().partition(|id| {
            scene
                .nodes
                .get(id)
                .and_then(|n| n.layer_props.as_deref())
                .is_none_or(|p| p.space == LayerSpace::World)
        });
    ctx.set_transform(transform);
    ctx.push_clip_layer(&rounded_rect_path(content, radius));
    let target = LayerTarget {
        transform: &canvas_transform,
        content,
        canvas_to_device: transform,
        cull_dip,
        dpi,
    };
    let composite = if use_cache && !world.is_empty() {
        let (clip_rect, allow_transform_reuse) = world_cache_clip(scene, &world, content);
        let plan = CachePlan {
            content_rev: world_content_rev(scene, &world),
            scale_x,
            scale_y,
            dpi: scene.scale(),
            live,
            canvas_to_device: transform,
            transform: canvas_transform,
            rest_transform,
            content,
            clip_rect,
            allow_transform_reuse,
        };
        // The raster covers the whole visible content, not just this tile.
        let mut raster =
            |c: &mut RenderContext, r: &mut Resources, ct: &CanvasTransform, c2d: Affine| {
                let full = LayerTarget {
                    transform: ct,
                    content,
                    canvas_to_device: c2d,
                    cull_dip: content,
                    dpi,
                };
                paint_layer_list(c, r, scene, &world, &full, LayerPass::Plain);
            };
        caches.prepare(canvas_id, &plan, &mut raster)
    } else {
        caches.forget(canvas_id);
        None
    };
    match composite {
        Some(composite) => {
            let clipped = composite.clip_rect.is_some();
            if let Some(cr) = composite.clip_rect {
                ctx.set_transform(transform);
                ctx.push_clip_layer(&rounded_rect_path(cr, 0.0));
            }
            if let Some(base) = composite.base {
                ctx.set_transform(base.transform);
                ctx.set_paint(base.image);
                for rect in &base.rects {
                    ctx.fill_rect(rect);
                }
            }
            ctx.set_transform(composite.primary.transform);
            ctx.set_paint(composite.primary.image);
            ctx.fill_rect(&composite.primary.rect);
            if clipped {
                ctx.pop_layer();
            }
            paint_world_hover_overlay(ctx, resources, scene, &world, &target);
        }
        None => paint_layer_list(ctx, resources, scene, &world, &target, LayerPass::Full),
    }
    paint_layer_list(ctx, resources, scene, &screen, &target, LayerPass::Full);
    // Active brush rectangle or freehand closed lasso preview (0 Roc turns,
    // 0 LayerCaches invalidation).
    if let Some(gesture) = selection_gesture.as_ref() {
        paint_selection_overlay(
            ctx,
            gesture,
            brush_bounds,
            brush_style,
            scene.forced_colors(),
            transform,
        );
    }
    // Zero-turn metric/imperial/dual cartographic scale bar (after screen
    // layers, before keyboard focus ring).
    if let Some(sb) = scale_bar {
        paint_scale_bar(
            ctx,
            resources,
            scene,
            content,
            &canvas_transform,
            transform,
            sb,
            scale_bar_style,
        );
    }
    // The focused mark's 2-DIP outline: outer colour outside, inner inside.
    // Stroke / open polyline marks draw a widened dual-color halo along their
    // actual path rather than a hollow AABB around diagonal/curved geometry.
    let focused_mark = scene
        .has_window_focus()
        .then(|| scene.focused_mark())
        .flatten()
        .filter(|&(layer, _)| {
            scene
                .nodes
                .get(&layer)
                .is_some_and(|l| l.parent == Some(canvas_id))
        });
    if let (Some((layer_id, mark_id)), Some(canvas)) = (focused_mark, scene.nodes.get(&canvas_id)) {
        let (outer, inner) = canvas.canvas_props.focus_ring;
        let path_focus = scene.nodes.get(&layer_id).and_then(|layer_node| {
            let props = layer_node.layer_props.as_deref()?;
            let resolved = layer_node.layer_resolved.as_ref()?;
            let i = resolved.index_of(mark_id)?;
            let raw_path = resolved.mark_path(i)?;
            let is_open_shape = resolved.kind == Some(LayerKind::Shapes)
                && !raw_path
                    .elements()
                    .iter()
                    .any(|el| matches!(el, PathEl::ClosePath));
            let is_stroke_mark = resolved.kind == Some(LayerKind::Lines)
                || props.pick == LayerPick::Stroke
                || is_open_shape;
            if !is_stroke_mark {
                return None;
            }
            let space = MarkSpace::new(props.space, &canvas_transform, content);
            let layout_path = space.to_layout * raw_path;
            let raw_w = resolved.mark_stroke_width(i);
            let base_w = if props.stroke_scaling == StrokeScaling::World {
                raw_w / space.units_per_dip.max(1e-6)
            } else {
                raw_w
            }
            .clamp(1.0, 24.0);
            let mark_stroke = match &resolved.stroke {
                Column::Unset => None,
                Column::Same(c) => (*c != 0).then(|| unpack_color(*c)),
                Column::PerMark(cs) => cs.get(i).copied().filter(|&c| c != 0).map(unpack_color),
            }
            .or_else(|| props.hover_stroke.map(unpack_color));
            Some((layout_path, base_w, mark_stroke))
        });

        ctx.set_transform(transform);
        if let Some((layout_path, base_w, mark_stroke)) = path_focus {
            ctx.set_stroke(
                Stroke::new(base_w + 6.0)
                    .with_caps(Cap::Round)
                    .with_join(Join::Round),
            );
            ctx.set_paint(outer);
            ctx.stroke_path(&layout_path);
            ctx.set_stroke(
                Stroke::new(base_w + 3.0)
                    .with_caps(Cap::Round)
                    .with_join(Join::Round),
            );
            ctx.set_paint(inner);
            ctx.stroke_path(&layout_path);
            if let Some(stroke_color) = mark_stroke {
                ctx.set_stroke(
                    Stroke::new(base_w)
                        .with_caps(Cap::Round)
                        .with_join(Join::Round),
                );
                ctx.set_paint(stroke_color);
                ctx.stroke_path(&layout_path);
            }
        } else if let Some(bounds) = scene.mark_dip_bounds(layer_id, mark_id) {
            let local = to_layout.map_or(bounds, |inv| inv.transform_rect_bbox(bounds));
            ctx.set_stroke(Stroke::new(2.0));
            ctx.set_paint(outer);
            ctx.stroke_rect(&local.inflate(3.0, 3.0));
            ctx.set_stroke(Stroke::new(1.0));
            ctx.set_paint(inner);
            ctx.stroke_rect(&local.inflate(1.5, 1.5));
        }
    }
    ctx.pop_layer();
}

/// Paint the active brush rectangle or freehand closed-polygon lasso preview.
fn paint_selection_overlay(
    ctx: &mut RenderContext,
    gesture: &SelectionGesture,
    bounds_dip: Rect,
    brush_style: (peniko::Color, peniko::Color),
    forced: Option<crate::canvas::ForcedColors>,
    transform: Affine,
) {
    let (fill_color, stroke_color, stroke_w) = match forced {
        Some(f) => (f.highlight.multiply_alpha(0.25), f.highlight, 2.0),
        None => (brush_style.0, brush_style.1, 1.0),
    };
    ctx.set_transform(transform);
    match gesture {
        SelectionGesture::Brush(brush) => {
            let Some(rect) = brush.layout_rect(bounds_dip) else {
                return;
            };
            if rect.width() <= 0.0 && rect.height() <= 0.0 {
                return;
            }
            ctx.set_paint(fill_color);
            ctx.fill_rect(&rect);
            ctx.set_paint(stroke_color);
            ctx.set_stroke(Stroke::new(stroke_w));
            ctx.stroke_rect(&rect);
        }
        SelectionGesture::Lasso(lasso) => {
            let Some(&first) = lasso.points_dip.first() else {
                return;
            };
            if lasso.points_dip.len() < 2 {
                return;
            }
            let mut path = BezPath::new();
            path.move_to(first);
            for &pt in &lasso.points_dip[1..] {
                path.line_to(pt);
            }
            if lasso.points_dip.len() >= 3 {
                path.close_path();
                ctx.set_paint(fill_color);
                ctx.set_fill_rule(Fill::EvenOdd);
                ctx.fill_path(&path);
                ctx.set_fill_rule(Fill::NonZero);
            }
            let lasso_stroke_w = if forced.is_some() { 2.0 } else { 1.5 };
            ctx.set_paint(stroke_color);
            ctx.set_stroke(Stroke::new(lasso_stroke_w).with_dashes(0.0, [4.0, 3.0]));
            ctx.stroke_path(&path);
        }
    }
}

/// Paint the zero-turn Fluent 2 translucent scale bar pill (`canvas-scale-bar`).
#[allow(clippy::too_many_arguments)]
fn paint_scale_bar(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    content: Rect,
    canvas_transform: &CanvasTransform,
    transform: Affine,
    sb: ScaleBarProps,
    style: (peniko::Color, peniko::Color, peniko::Color),
) {
    let meters_per_dip = canvas_transform.world_units_per_dip * sb.meters_per_world_unit;
    let Some(layout) = compute_scale_bar(meters_per_dip, sb.max_width_dip, sb.units) else {
        return;
    };
    let (bg, ink, border) = match scene.forced_colors() {
        Some(f) => (f.window, f.text, f.text),
        None => style,
    };

    let pad_x = 8.0;
    let pad_y = 5.0;
    let bar_h = 4.0;
    let tick_h = 5.0;
    let text_props = TextProps {
        font_family: crate::attrs::DEFAULT_FONT_FAMILY.to_owned(),
        font_size: 11.0,
        font_weight: 400,
        color: ink,
        tabular: true,
        wrap: TextWrap::Nowrap,
        ..TextProps::default()
    };
    let primary_text = build_parley_text_layout(
        &mut scene.font_cx,
        &mut scene.layout_cx,
        &layout.primary.label,
        &text_props,
        ink,
        None,
        1.0,
    );
    let secondary_text = layout.secondary.as_ref().map(|sec| {
        build_parley_text_layout(
            &mut scene.font_cx,
            &mut scene.layout_cx,
            &sec.label,
            &text_props,
            ink,
            None,
            1.0,
        )
    });

    let p_bar = layout.primary.bar_dip.round().max(16.0);
    let p_text_w = f64::from(primary_text.full_width().max(primary_text.width()));
    let p_text_h = f64::from(primary_text.height()).max(13.0);
    let mut inner_w = p_bar.max(p_text_w);
    let mut inner_h = p_text_h + 2.0 + tick_h;

    let s_bar = layout
        .secondary
        .as_ref()
        .map(|s| s.bar_dip.round().max(16.0));
    if let (Some(sb_w), Some(st)) = (s_bar, secondary_text.as_ref()) {
        let s_text_w = f64::from(st.full_width().max(st.width()));
        let s_text_h = f64::from(st.height()).max(13.0);
        inner_w = inner_w.max(sb_w).max(s_text_w);
        inner_h += 4.0 + s_text_h + 2.0 + bar_h;
    }

    let pill_w = inner_w + pad_x * 2.0;
    let pill_h = inner_h + pad_y * 2.0;
    if pill_w > content.width() || pill_h > content.height() {
        return;
    }
    let pill_x = match sb.anchor {
        ScaleBarAnchor::BottomRight => content.x1 - sb.margin.x - pill_w,
        ScaleBarAnchor::BottomLeft => content.x0 + sb.margin.x,
    };
    let pill_y = content.y1 - sb.margin.y - pill_h;
    let pill_rect = Rect::new(pill_x, pill_y, pill_x + pill_w, pill_y + pill_h);

    ctx.set_transform(transform);
    let pill_path = rounded_rect_path(pill_rect, 4.0);
    ctx.set_paint(bg);
    ctx.fill_path(&pill_path);
    ctx.set_paint(border);
    ctx.set_stroke(Stroke::new(1.0));
    ctx.stroke_path(&pill_path);

    let x_start = pill_rect.x0 + pad_x;
    let mut y_cur = pill_rect.y0 + pad_y;
    let ink_paint = PaintType::from(ink);
    draw_layout_with_paint(
        ctx,
        resources,
        &primary_text,
        transform * Affine::translate((x_start, y_cur)),
        &ink_paint,
    );
    y_cur += p_text_h + 2.0;

    // Alternating 2-segment crisp metric/imperial bar + end ticks.
    ctx.set_transform(transform);
    let half = (p_bar * 0.5).round();
    ctx.set_paint(ink);
    ctx.fill_rect(&Rect::new(
        x_start,
        y_cur + 1.0,
        x_start + half,
        y_cur + 3.0,
    ));
    ctx.set_stroke(Stroke::new(1.5));
    let mut bar_path = BezPath::new();
    bar_path.move_to(Point::new(x_start, y_cur));
    bar_path.line_to(Point::new(x_start, y_cur + tick_h));
    bar_path.line_to(Point::new(x_start + p_bar, y_cur + tick_h));
    bar_path.line_to(Point::new(x_start + p_bar, y_cur));
    ctx.stroke_path(&bar_path);

    if let (Some(sb_w), Some(st)) = (s_bar, secondary_text.as_ref()) {
        y_cur += tick_h + 4.0;
        draw_layout_with_paint(
            ctx,
            resources,
            st,
            transform * Affine::translate((x_start, y_cur)),
            &ink_paint,
        );
        let s_text_h = f64::from(st.height()).max(13.0);
        y_cur += s_text_h + 2.0;
        ctx.set_transform(transform);
        ctx.set_paint(ink);
        ctx.set_stroke(Stroke::new(1.5));
        let mut sec_path = BezPath::new();
        sec_path.move_to(Point::new(x_start, y_cur));
        sec_path.line_to(Point::new(x_start, y_cur + bar_h));
        sec_path.line_to(Point::new(x_start + sb_w, y_cur + bar_h));
        sec_path.line_to(Point::new(x_start + sb_w, y_cur));
        ctx.stroke_path(&sec_path);
    }
}

fn paint_node_self(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    node_id: NodeId,
    transform: Affine,
) {
    let Some(kind) = scene.nodes.get(&node_id).map(|n| n.kind) else {
        return;
    };
    let dpi = f64::from(scene.scale());

    match kind {
        // Layers are painted by their canvas, inside its clip.
        NodeKind::Layer => {}
        NodeKind::Box | NodeKind::Scroll | NodeKind::Canvas => {
            let now_ms = scene.now_ms();
            let reduced_motion = scene.reduced_motion();
            if let Some(node) = scene.nodes.get(&node_id) {
                if node.paint_props.progress_sweep {
                    paint_progress_sweep(ctx, node, transform, now_ms, reduced_motion);
                } else {
                    paint_box_chrome(ctx, node, transform);
                }
            }
        }
        NodeKind::Shape => {
            if let Some(node) = scene.nodes.get(&node_id) {
                paint_shape(ctx, node, transform, dpi);
            }
        }
        NodeKind::Text => {
            if let Some(node) = scene.nodes.get(&node_id) {
                paint_box_chrome(ctx, node, transform);
                let rect = node.abs_rect;
                if let Some(layout) = node.cached_text_layout.as_ref() {
                    let inner_w = (rect.width()
                        - f64::from(node.layout_props.pad.left + node.layout_props.pad.right))
                    .max(0.0);
                    let align_dx = if matches!(
                        node.text_props.wrap,
                        TextWrap::Ellipsis | TextWrap::Nowrap
                    ) {
                        let layout_w = f64::from(layout.full_width().max(layout.width()));
                        match node.text_props.align {
                            TextAlign::Start => 0.0,
                            TextAlign::Center => ((inner_w - layout_w) * 0.5).max(0.0),
                            TextAlign::End => (inner_w - layout_w).max(0.0),
                        }
                    } else {
                        0.0
                    };
                    let origin = Point::new(
                        rect.x0 + f64::from(node.layout_props.pad.left) + align_dx,
                        rect.y0 + f64::from(node.layout_props.pad.top),
                    );
                    let clip_rect = match node.text_props.wrap {
                        TextWrap::Ellipsis => Some(rect),
                        TextWrap::Wrap => {
                            let inner_h = (rect.height()
                                - f64::from(
                                    node.layout_props.pad.top + node.layout_props.pad.bottom,
                                ))
                            .max(0.0);
                            let layout_w = f64::from(layout.full_width().max(layout.width()));
                            let layout_h = f64::from(layout.height());
                            let overflows_x = layout_w > inner_w + 0.5;
                            let overflows_y = layout_h > inner_h + 0.5;
                            if overflows_x || overflows_y {
                                // Keep overhang headroom on any non-overflowing axis so
                                // ascenders, descenders, and italic side bearings stay
                                // crisp while strictly confining overflow to `rect`.
                                let overhang = f64::from(node.text_props.font_size).max(4.0);
                                let x0 = if overflows_x {
                                    rect.x0
                                } else {
                                    rect.x0 - overhang
                                };
                                let x1 = if overflows_x {
                                    rect.x1
                                } else {
                                    rect.x1 + overhang
                                };
                                let y0 = if overflows_y {
                                    rect.y0
                                } else {
                                    rect.y0 - overhang
                                };
                                let y1 = if overflows_y {
                                    rect.y1
                                } else {
                                    rect.y1 + overhang
                                };
                                Some(Rect::new(x0, y0, x1, y1))
                            } else {
                                None
                            }
                        }
                        TextWrap::Nowrap => None,
                    };
                    if let Some(clip) = clip_rect {
                        ctx.set_transform(transform);
                        let clip_path = clip.to_path(0.1);
                        ctx.push_clip_layer(&clip_path);
                    }
                    let paint = PaintType::from(node.effective_text_color());
                    let text_transform = transform * Affine::translate((origin.x, origin.y));
                    draw_glyph_runs(ctx, resources, layout, text_transform, true, Some(&paint));
                    if clip_rect.is_some() {
                        ctx.pop_layer();
                    }
                }
            }
        }
        NodeKind::TextEdit => {
            paint_text_edit(ctx, resources, scene, node_id, transform);
        }
        NodeKind::Image => {
            if let Some(node) = scene.nodes.get(&node_id) {
                paint_image(ctx, node, transform);
            }
        }
    }
}

fn paint_box_chrome(ctx: &mut RenderContext, node: &SceneNode, transform: Affine) {
    paint_box_background(ctx, node, transform);
    paint_box_border(ctx, node, transform);
}

const PROGRESS_SWEEP_PERIOD_MS: u64 = 2000;

/// Compute the clipped horizontal pill rectangles for an indeterminate Fluent 2
/// progress sweep inside `rect` at `elapsed_ms` after sweep start.
///
/// Under `reduced_motion`, returns a single calm centered pill spanning
/// `0.25..0.75` of the track width.
#[must_use]
fn progress_sweep_pills(rect: Rect, elapsed_ms: u64, reduced_motion: bool) -> [Option<Rect>; 2] {
    let w = rect.width();
    let h = rect.height();
    if w <= 0.0 || h <= 0.0 {
        return [None, None];
    }
    let clip_pill = |x0: f64, pw: f64| -> Option<Rect> {
        let cx0 = (rect.x0 + x0).max(rect.x0);
        let cx1 = (rect.x0 + x0 + pw).min(rect.x1);
        (cx1 > cx0).then_some(Rect::new(cx0, rect.y0, cx1, rect.y1))
    };
    if reduced_motion {
        return [clip_pill(0.25 * w, 0.50 * w), None];
    }
    let period = PROGRESS_SWEEP_PERIOD_MS as f64;
    let p = ((elapsed_ms % PROGRESS_SWEEP_PERIOD_MS) as f64) / period;

    // Phase-shift by +0.12 so a pill is already visibly emerging at mount
    // (`elapsed_ms == 0`), and overlap the wrapped short pulse across the
    // cycle boundary so at least one pill is always visible in `[0, w]`.
    let t = (p + 0.12).rem_euclid(1.0);

    // Long pulse: t in [0.0, 0.80), width tapering smoothly in 0.28..=0.44 * w.
    let long = (t < 0.80)
        .then(|| {
            let u = (t / 0.80).clamp(0.0, 1.0);
            let eased = f64::from(Easing::EaseInOut.sample(u as f32));
            let pw = w * (0.28 + 0.16 * (std::f64::consts::PI * u).sin());
            let x0 = (-0.28 + 1.28 * eased) * w;
            clip_pill(x0, pw)
        })
        .flatten();

    // Short pulse: starts at t = 0.46, lasts 0.66 (wrapping through 0.12 of
    // the next cycle), constant width 0.22 * w.
    let t_short = (t - 0.46).rem_euclid(1.0);
    let short = (t_short < 0.66)
        .then(|| {
            let u = (t_short / 0.66).clamp(0.0, 1.0);
            let eased = f64::from(Easing::EaseInOut.sample(u as f32));
            let pw = 0.22 * w;
            let x0 = (-0.22 + 1.22 * eased) * w;
            clip_pill(x0, pw)
        })
        .flatten();

    [long, short]
}

fn paint_progress_sweep(
    ctx: &mut RenderContext,
    node: &SceneNode,
    transform: Affine,
    now_ms: u64,
    reduced_motion: bool,
) {
    let rect = node.abs_rect;
    for layer in &node.paint_props.shadows {
        paint_shadow(ctx, rect, node.effective_radius(), *layer, transform);
    }
    let Some(fill) = fill_paint(node, rect) else {
        return;
    };
    let elapsed_ms = now_ms.saturating_sub(node.progress_sweep_start_ms.unwrap_or(0));
    let base_r = (rect.height() * 0.5) as f32;
    ctx.set_transform(transform);
    ctx.set_paint(fill);
    for pill in progress_sweep_pills(rect, elapsed_ms, reduced_motion)
        .into_iter()
        .flatten()
    {
        let pill_r = base_r.min((pill.width() * 0.5) as f32);
        if pill_r <= 0.0 {
            ctx.fill_rect(&pill);
        } else {
            let path = rounded_rect_path(pill, pill_r);
            ctx.fill_path(&path);
        }
    }
    paint_box_border(ctx, node, transform);
}

fn paint_box_background(ctx: &mut RenderContext, node: &SceneNode, transform: Affine) {
    let rect = node.abs_rect;
    let radius = node.effective_radius();

    for layer in &node.paint_props.shadows {
        paint_shadow(ctx, rect, radius, *layer, transform);
    }

    if let Some(fill) = fill_paint(node, rect) {
        ctx.set_transform(transform);
        ctx.set_paint(fill);
        if radius <= 0.0 {
            ctx.fill_rect(&rect);
        } else {
            let path = rounded_rect_path(rect, radius);
            ctx.fill_path(&path);
        }
    }

    // `prim-box` shader/backdrop image fills the full border-box (never shifted
    // by padding) and clips cleanly to the box's corner radius before border and
    // child content paint.
    if node.kind == NodeKind::Box
        && let Some(img) = node.bg_image.as_ref()
        && rect.width() > 0.0
        && rect.height() > 0.0
    {
        let img_w = f64::from(img.width);
        let img_h = f64::from(img.height);
        let sx = rect.width() / img_w;
        let sy = rect.height() / img_h;
        if radius > 0.0 {
            ctx.set_transform(transform);
            let clip_path = rounded_rect_path(rect, radius);
            ctx.push_clip_layer(&clip_path);
        }
        let img_transform =
            transform * Affine::translate((rect.x0, rect.y0)) * Affine::scale_non_uniform(sx, sy);
        ctx.set_transform(img_transform);
        ctx.set_paint(PaintType::Image(Image {
            image: ImageSource::Pixmap(Arc::clone(&img.pixmap)),
            sampler: ImageSampler::default(),
        }));
        ctx.fill_rect(&Rect::new(0.0, 0.0, img_w, img_h));
        if radius > 0.0 {
            ctx.pop_layer();
        }
    }
}

fn paint_box_border(ctx: &mut RenderContext, node: &SceneNode, transform: Affine) {
    let rect = node.abs_rect;
    let radius = node.effective_radius();
    let bw = node.effective_border_width();
    if let Some(elevation) = node.paint_props.elevation_border
        && !bw.is_zero()
    {
        paint_elevation_border(ctx, rect, radius, bw, elevation, transform);
    } else if let Some(border_color) = node.effective_border_color()
        && !bw.is_zero()
    {
        ctx.set_transform(transform);
        ctx.set_paint(border_color);
        let uniform = (bw.top - bw.right).abs() <= f32::EPSILON
            && (bw.top - bw.bottom).abs() <= f32::EPSILON
            && (bw.top - bw.left).abs() <= f32::EPSILON;
        if uniform {
            let inset = f64::from(bw.top) * 0.5;
            let stroke_rect = rect.inset(-inset);
            if stroke_rect.width() > 0.0 && stroke_rect.height() > 0.0 {
                ctx.set_stroke(Stroke::new(f64::from(bw.top)));
                let path = rounded_rect_path(stroke_rect, (radius - bw.top * 0.5).max(0.0));
                ctx.stroke_path(&path);
            }
        } else {
            // Draw each non-zero edge individually.
            if bw.top > 0.0 {
                ctx.fill_rect(&Rect::new(
                    rect.x0,
                    rect.y0,
                    rect.x1,
                    (rect.y0 + f64::from(bw.top)).min(rect.y1),
                ));
            }
            if bw.bottom > 0.0 {
                ctx.fill_rect(&Rect::new(
                    rect.x0,
                    (rect.y1 - f64::from(bw.bottom)).max(rect.y0),
                    rect.x1,
                    rect.y1,
                ));
            }
            if bw.left > 0.0 {
                ctx.fill_rect(&Rect::new(
                    rect.x0,
                    rect.y0,
                    (rect.x0 + f64::from(bw.left)).min(rect.x1),
                    rect.y1,
                ));
            }
            if bw.right > 0.0 {
                ctx.fill_rect(&Rect::new(
                    (rect.x1 - f64::from(bw.right)).max(rect.x0),
                    rect.y0,
                    rect.x1,
                    rect.y1,
                ));
            }
        }
    }
}

/// The node's fill over `bounds`: active state override / transition, else its
/// gradient, else its base fill colour.
fn fill_paint(node: &SceneNode, bounds: Rect) -> Option<PaintType> {
    if node
        .transitions
        .current_value(TransitionProp::Fill)
        .is_some()
        || node.state_fill_override().is_some()
    {
        return node.effective_fill().map(PaintType::from);
    }
    if let Some(gradient) = node.paint_props.fill_gradient.as_ref() {
        return Some(gradient.to_gradient(bounds, 1.0).into());
    }
    node.effective_fill().map(PaintType::from)
}

fn paint_image(ctx: &mut RenderContext, node: &SceneNode, transform: Affine) {
    paint_box_background(ctx, node, transform);

    let rect = node.abs_rect;
    let box_w = rect.width();
    let box_h = rect.height();
    if let Some(img) = node.image.as_ref()
        && box_w > 0.0
        && box_h > 0.0
    {
        let img_w = f64::from(img.width);
        let img_h = f64::from(img.height);
        let (dst_x, dst_y, sx, sy) = match node.image_fit {
            ImageFit::Fill => (rect.x0, rect.y0, box_w / img_w, box_h / img_h),
            ImageFit::Contain => {
                let scale = (box_w / img_w).min(box_h / img_h);
                let draw_w = img_w * scale;
                let draw_h = img_h * scale;
                (
                    rect.x0 + (box_w - draw_w) * 0.5,
                    rect.y0 + (box_h - draw_h) * 0.5,
                    scale,
                    scale,
                )
            }
            ImageFit::Cover => {
                let scale = (box_w / img_w).max(box_h / img_h);
                let draw_w = img_w * scale;
                let draw_h = img_h * scale;
                (
                    rect.x0 + (box_w - draw_w) * 0.5,
                    rect.y0 + (box_h - draw_h) * 0.5,
                    scale,
                    scale,
                )
            }
        };

        let radius = node.effective_radius();
        let needs_clip = radius > 0.0 || node.image_fit == ImageFit::Cover;
        if needs_clip {
            ctx.set_transform(transform);
            let clip_path = rounded_rect_path(rect, radius);
            ctx.push_clip_layer(&clip_path);
        }

        let img_transform =
            transform * Affine::translate((dst_x, dst_y)) * Affine::scale_non_uniform(sx, sy);
        ctx.set_transform(img_transform);
        ctx.set_paint(PaintType::Image(Image {
            image: ImageSource::Pixmap(Arc::clone(&img.pixmap)),
            sampler: ImageSampler::default(),
        }));
        ctx.fill_rect(&Rect::new(0.0, 0.0, img_w, img_h));

        if needs_clip {
            ctx.pop_layer();
        }
    }

    paint_box_border(ctx, node, transform);
}

fn paint_shape(ctx: &mut RenderContext, node: &SceneNode, transform: Affine, dpi: f64) {
    let rect = node.abs_rect;
    let fill = fill_paint(node, rect);
    let stroke_color = node.shape_props.stroke_color;
    let stroke_width = node.shape_props.stroke_width;

    match node.shape_props.kind {
        ShapeKind::Circle => {
            let cx = (rect.x0 + rect.x1) * 0.5;
            let cy = (rect.y0 + rect.y1) * 0.5;
            let r = rect.width().min(rect.height()) * 0.5;
            if r <= 0.0 {
                return;
            }
            let path = Circle::new((cx, cy), r).to_path(0.1);
            ctx.set_transform(transform);
            if let Some(c) = fill {
                ctx.set_paint(c);
                ctx.fill_path(&path);
            }
            if let Some(elevation) = node.paint_props.elevation_border
                && stroke_width > 0.0
            {
                let bounds = Rect::new(cx - r, cy - r, cx + r, cy + r);
                ctx.set_paint(elevation_gradient(bounds, elevation));
                ctx.set_stroke(Stroke::new(f64::from(stroke_width)));
                ctx.stroke_path(&path);
            } else if let Some(sc) = stroke_color
                && stroke_width > 0.0
            {
                ctx.set_paint(sc);
                ctx.set_stroke(Stroke::new(f64::from(stroke_width)));
                ctx.stroke_path(&path);
            }
        }
        ShapeKind::Bars => {
            ctx.set_transform(transform);
            let w = rect.width();
            let h = rect.height();
            for bar in &node.shape_props.bars {
                let bx0 = rect.x0 + f64::from(bar.x) * w;
                let by0 = rect.y0 + f64::from(bar.y) * h;
                let bx1 = bx0 + f64::from(bar.w) * w;
                let by1 = by0 + f64::from(bar.h) * h;
                let bar_rect = Rect::new(bx0, by0, bx1, by1);
                if bar_rect.width() <= 0.0 || bar_rect.height() <= 0.0 {
                    continue;
                }
                ctx.set_paint(bar.color);
                if bar.r <= 0.0 {
                    ctx.fill_rect(&bar_rect);
                } else {
                    let path = rounded_rect_path(bar_rect, bar.r);
                    ctx.fill_path(&path);
                }
            }
        }
        ShapeKind::Path => {
            if let Some(path) = node.shape_path.as_ref() {
                let props = &node.shape_props;
                let path_transform = transform * Affine::translate((rect.x0, rect.y0));
                ctx.set_transform(path_transform);
                // The path is drawn relative to the node origin, so its
                // gradient spans the border box moved to the origin.
                let fill = fill_paint(node, Rect::from_origin_size(Point::ZERO, rect.size()));
                if let Some(c) = fill {
                    ctx.set_paint(c);
                    if props.fill_rule == FillRule::EvenOdd {
                        ctx.set_fill_rule(Fill::EvenOdd);
                    }
                    ctx.fill_path(path);
                    ctx.set_fill_rule(Fill::NonZero);
                }
                if let Some(sc) = stroke_color
                    && stroke_width > 0.0
                {
                    ctx.set_paint(sc);
                    match props.stroke_scaling {
                        StrokeScaling::World => {
                            ctx.set_stroke(props.stroke_style(f64::from(stroke_width)));
                            ctx.stroke_path(path);
                        }
                        StrokeScaling::Screen => {
                            // Stroke the device-space outline so the width
                            // stays `stroke_width` DIPs under any transform.
                            let device_path = path_transform * path.clone();
                            ctx.set_transform(Affine::IDENTITY);
                            ctx.set_stroke(props.stroke_style(f64::from(stroke_width) * dpi));
                            ctx.stroke_path(&device_path);
                        }
                    }
                }
            }
        }
    }
}

fn paint_text_edit(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    scene: &mut Scene,
    node_id: NodeId,
    transform: Affine,
) {
    let is_focused = scene.has_window_focus() && scene.focused() == Some(node_id);
    let Some((rect, radius, pad, props)) = scene.nodes.get(&node_id).map(|n| {
        paint_box_chrome(ctx, n, transform);
        (
            n.abs_rect,
            n.effective_radius(),
            n.layout_props.pad,
            n.text_edit_props.clone(),
        )
    }) else {
        return;
    };

    ctx.set_transform(transform);
    let clip_path = rounded_rect_path(rect, radius);
    ctx.push_clip_layer(&clip_path);

    let (is_empty, gutter_w) = scene
        .nodes
        .get(&node_id)
        .and_then(|n| n.text_edit.as_ref())
        .map_or_else(
            || (true, text_edit_gutter_width(&props, props.value.as_str())),
            |e| {
                let text = e.displayed_text();
                (text.is_empty(), text_edit_gutter_width(&props, text))
            },
        );

    let origin = Point::new(
        rect.x0 + f64::from(gutter_w) + f64::from(pad.left),
        rect.y0 + f64::from(pad.top),
    );
    let inner_w = (rect.width() - f64::from(pad.left + gutter_w + pad.right)).max(1.0);
    let mut placeholder_baseline: Option<f32> = None;

    if is_empty && !props.placeholder.is_empty() {
        let placeholder_props = TextProps {
            font_family: props.font_family.clone(),
            font_size: props.font_size,
            font_weight: 400,
            color: props.placeholder_color,
            align: props.align,
            wrap: TextWrap::Nowrap,
            tabular: props.tabular,
            ..TextProps::default()
        };
        let layout = build_parley_text_layout(
            &mut scene.font_cx,
            &mut scene.layout_cx,
            &props.placeholder,
            &placeholder_props,
            props.placeholder_color,
            None,
            1.0,
        );
        placeholder_baseline = layout.lines().next().map(|l| l.metrics().baseline);
        let align_offset = match props.align {
            TextAlign::Start => 0.0,
            TextAlign::Center => ((inner_w - f64::from(layout.width())) * 0.5).max(0.0),
            TextAlign::End => (inner_w - f64::from(layout.width())).max(0.0),
        };
        let placeholder_origin = Point::new(origin.x + align_offset, origin.y);
        draw_text_layout(ctx, resources, &layout, transform, placeholder_origin, true);
    }

    let mut gutter_rows: Vec<(usize, f32)> = Vec::new();
    if let Some(node) = scene.nodes.get_mut(&node_id)
        && let Some(edit) = node.text_edit.as_mut()
    {
        // Selection highlights
        if is_focused {
            let sel_rects = edit.selection_rects(&mut scene.font_cx, &mut scene.layout_cx);
            if !sel_rects.is_empty() {
                ctx.set_transform(transform * Affine::translate((origin.x, origin.y)));
                ctx.set_paint(props.selection_color);
                for sr in sel_rects {
                    ctx.fill_rect(&sr);
                }
            }
        }

        // Text glyphs
        if !edit.displayed_text().is_empty() {
            if props.spans.is_empty()
                || edit.is_composing()
                || edit.input_mode() == crate::types::InputMode::Password
            {
                let text = edit.displayed_text().to_owned();
                let layout = edit.layout(&mut scene.font_cx, &mut scene.layout_cx);
                if gutter_w > 0.0 {
                    gutter_rows = text_edit_gutter_rows(layout, &text, props.font_size);
                }
                draw_text_layout(ctx, resources, layout, transform, origin, true);
            } else {
                let text = edit.displayed_text().to_owned();
                let layout = edit.build_highlighted_layout(
                    &props.spans,
                    &mut scene.font_cx,
                    &mut scene.layout_cx,
                );
                if gutter_w > 0.0 {
                    gutter_rows = text_edit_gutter_rows(&layout, &text, props.font_size);
                }
                draw_text_layout(ctx, resources, &layout, transform, origin, true);
            }
        }

        // IME preedit underline
        if edit.is_composing() {
            let comp_rects = edit.compose_rects(&mut scene.font_cx, &mut scene.layout_cx);
            ctx.set_transform(transform * Affine::translate((origin.x, origin.y)));
            ctx.set_paint(props.color);
            for cr in comp_rects {
                let underline = Rect::new(cr.x0, cr.y1 - 1.5, cr.x1, cr.y1);
                ctx.fill_rect(&underline);
            }
        }

        // Caret bar when focused & enabled
        if is_focused && props.enabled {
            if let Some(bb) = edit.cursor_geometry(1.5, &mut scene.font_cx, &mut scene.layout_cx) {
                let caret_rect = Rect::new(bb.x0, bb.y0, bb.x1, bb.y1);
                ctx.set_transform(transform * Affine::translate((origin.x, origin.y)));
                ctx.set_paint(props.caret_color);
                ctx.fill_rect(&caret_rect);
            } else {
                let caret_x = match props.align {
                    TextAlign::Start => 0.0,
                    TextAlign::Center => (inner_w * 0.5 - 0.75).max(0.0),
                    TextAlign::End => (inner_w - 1.5).max(0.0),
                };
                let fallback = Rect::new(
                    caret_x,
                    0.0,
                    caret_x + 1.5,
                    f64::from(props.font_size * 1.25),
                );
                ctx.set_transform(transform * Affine::translate((origin.x, origin.y)));
                ctx.set_paint(props.caret_color);
                ctx.fill_rect(&fallback);
            }
        }
    }

    if gutter_w > 0.0 {
        let divider_x = rect.x0 + f64::from(gutter_w);
        ctx.set_transform(transform);
        ctx.set_paint(props.line_number_color.multiply_alpha(0.28));
        ctx.fill_rect(&Rect::new(divider_x - 1.0, rect.y0, divider_x, rect.y1));

        let num_font_size = (props.font_size * 0.9).max(10.0);
        let num_props = TextProps {
            font_family: props.font_family.clone(),
            font_size: num_font_size,
            font_weight: 400,
            color: props.line_number_color,
            align: TextAlign::End,
            wrap: TextWrap::Nowrap,
            tabular: true,
            ..TextProps::default()
        };
        let gutter_text_w = (f64::from(gutter_w) - 8.0).max(1.0);
        let rows_to_draw: Vec<(usize, Option<f32>)> = if is_empty {
            vec![(1, placeholder_baseline)]
        } else {
            gutter_rows
                .into_iter()
                .map(|(num, baseline)| (num, Some(baseline)))
                .collect()
        };

        for (line_num, target_baseline) in rows_to_draw {
            let label = line_num.to_string();
            let num_layout = build_parley_text_layout(
                &mut scene.font_cx,
                &mut scene.layout_cx,
                &label,
                &num_props,
                props.line_number_color,
                None,
                1.0,
            );
            let num_x = rect.x0 + (gutter_text_w - f64::from(num_layout.width())).max(0.0);
            let num_y = match target_baseline {
                Some(code_baseline) => {
                    let num_baseline = num_layout
                        .lines()
                        .next()
                        .map_or(code_baseline, |l| l.metrics().baseline);
                    origin.y + f64::from(code_baseline - num_baseline)
                }
                None => origin.y,
            };
            draw_text_layout(
                ctx,
                resources,
                &num_layout,
                transform,
                Point::new(num_x, num_y),
                true,
            );
        }
    }

    ctx.pop_layer();
}

/// Below this Gaussian sigma (DIPs) a shadow is painted as a sharp,
/// anti-aliased rounded rect instead of a blurred one.
const MIN_SHADOW_STD_DEV: f32 = 0.05;

/// Paint one drop-shadow layer behind the border box `rect`.
///
/// Like CSS `box-shadow` and Figma drop shadows, the shadow is painted only
/// outside the node's own rounded border box, so translucent fills do not
/// darken; the node's `clip` does not apply (it clips children only).
fn paint_shadow(
    ctx: &mut RenderContext,
    rect: Rect,
    radius: f32,
    layer: ShadowLayer,
    transform: Affine,
) {
    if layer.color.components[3] <= 0.0 {
        return;
    }
    let shadow_rect = rect + kurbo::Vec2::new(f64::from(layer.offset_x), f64::from(layer.offset_y));
    let std_dev = layer.std_dev();
    let reach = f64::from(layer.extent()) + 1.0;

    // Even-odd fill of (shadow reach + node) minus the node's own shape.
    let mut region = shadow_rect.inflate(reach, reach).union(rect).to_path(0.1);
    region.extend(rounded_rect_path(rect, radius));

    ctx.set_transform(transform);
    ctx.set_paint(layer.color);
    ctx.set_fill_rule(Fill::EvenOdd);
    if std_dev < MIN_SHADOW_STD_DEV {
        // An unblurred shadow is the offset rounded rect itself; a near-zero
        // sigma blurred rect would be aliased, so clip a plain anti-aliased fill.
        ctx.push_clip_layer(&region);
        ctx.set_fill_rule(Fill::NonZero);
        ctx.fill_path(&rounded_rect_path(shadow_rect, radius));
        ctx.pop_layer();
    } else {
        ctx.fill_blurred_rounded_rect_in(&region, &shadow_rect, radius, std_dev, false);
    }
    ctx.set_fill_rule(Fill::NonZero);
}

/// Paint a Fluent 2 elevation border: the border ring of `rect` (`bw` wide)
/// filled with the vertical `elevation` gradient.
fn paint_elevation_border(
    ctx: &mut RenderContext,
    rect: Rect,
    radius: f32,
    bw: EdgeWidths,
    elevation: ElevationBorder,
    transform: Affine,
) {
    ctx.set_transform(transform);
    ctx.set_paint(elevation_gradient(rect, elevation));
    let uniform = (bw.top - bw.right).abs() <= f32::EPSILON
        && (bw.top - bw.bottom).abs() <= f32::EPSILON
        && (bw.top - bw.left).abs() <= f32::EPSILON;
    if uniform {
        // Same geometry as the solid uniform border: a stroke centred half a
        // border width inside the border box.
        let inset = f64::from(bw.top) * 0.5;
        let stroke_rect = rect.inset(-inset);
        if stroke_rect.width() > 0.0 && stroke_rect.height() > 0.0 {
            ctx.set_stroke(Stroke::new(f64::from(bw.top)));
            let path = rounded_rect_path(stroke_rect, (radius - bw.top * 0.5).max(0.0));
            ctx.stroke_path(&path);
        }
        return;
    }
    // Non-uniform widths (e.g. a focused text field's 2 DIP bottom): fill the ring
    // between the outer rounded rect and the inner padding-box rounded rect.
    let outer_r = f64::from(radius)
        .min(rect.width().min(rect.height()) * 0.5)
        .max(0.0);
    let mut ring = rounded_rect_path(rect, radius);
    let inner = Rect::new(
        rect.x0 + f64::from(bw.left),
        rect.y0 + f64::from(bw.top),
        rect.x1 - f64::from(bw.right),
        rect.y1 - f64::from(bw.bottom),
    );
    if inner.width() > 0.0 && inner.height() > 0.0 {
        let corner = |a: f32, b: f32| (outer_r - f64::from(a.max(b))).max(0.0);
        let radii = RoundedRectRadii::new(
            corner(bw.top, bw.left),
            corner(bw.top, bw.right),
            corner(bw.bottom, bw.right),
            corner(bw.bottom, bw.left),
        );
        ring.extend(RoundedRect::from_rect(inner, radii).to_path(0.1));
    }
    ctx.set_fill_rule(Fill::EvenOdd);
    ctx.fill_path(&ring);
    ctx.set_fill_rule(Fill::NonZero);
}

/// Vertical linear gradient for `elevation` over the border box `rect`.
fn elevation_gradient(rect: Rect, elevation: ElevationBorder) -> Gradient {
    let [first, last] = elevation.stops;
    let (start, end, length) = match elevation.mapping {
        ElevationMapping::Relative => ((rect.x0, rect.y0), (rect.x0, rect.y1), 1.0_f32),
        ElevationMapping::Absolute(anchor) => {
            // Extend the line 1 DIP past the last stop so a hard edge at the
            // last stop stays inside the ramp and the pad region beyond it
            // takes the last colour.
            let length = first.position.max(last.position).max(0.0) + 1.0;
            let (y0, dir) = match anchor {
                ElevationAnchor::Top => (rect.y0, 1.0),
                ElevationAnchor::Bottom => (rect.y1, -1.0),
            };
            (
                (rect.x0, y0),
                (rect.x0, y0 + dir * f64::from(length)),
                length,
            )
        }
    };
    let offset = |position: f32| (position / length).clamp(0.0, 1.0);
    let first_offset = offset(first.position);
    let last_offset = offset(last.position).max(first_offset);
    Gradient::new_linear(start, end)
        .with_stops([(first_offset, first.color), (last_offset, last.color)])
}

fn rounded_rect_path(rect: Rect, radius: f32) -> BezPath {
    if radius <= 0.0 {
        rect.to_path(0.1)
    } else {
        let max_r = (rect.width().min(rect.height()) * 0.5).max(0.0);
        RoundedRect::from_rect(rect, f64::from(radius).min(max_r)).to_path(0.1)
    }
}

fn draw_text_layout(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    layout: &Layout<ColorBrush>,
    parent_transform: Affine,
    origin: Point,
    hint: bool,
) {
    let transform = parent_transform * Affine::translate((origin.x, origin.y));
    draw_glyph_runs(ctx, resources, layout, transform, hint, None);
}

/// Draw `layout` with its top-left at `transform`'s origin in `paint`
/// instead of its brush colours (canvas labels).
pub(crate) fn draw_layout_with_paint(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    layout: &Layout<ColorBrush>,
    transform: Affine,
    paint: &PaintType,
) {
    draw_glyph_runs(ctx, resources, layout, transform, true, Some(paint));
}

fn draw_glyph_runs(
    ctx: &mut RenderContext,
    resources: &mut Resources,
    layout: &Layout<ColorBrush>,
    base_transform: Affine,
    hint: bool,
    paint: Option<&PaintType>,
) {
    for line in layout.lines() {
        for item in line.items() {
            let PositionedLayoutItem::GlyphRun(glyph_run) = item else {
                continue;
            };
            let run = glyph_run.run();
            let coords: Vec<i16> = run
                .normalized_coords()
                .iter()
                .map(|c| c.to_bits())
                .collect();

            ctx.set_transform(base_transform);
            match paint {
                Some(p) => ctx.set_paint(p.clone()),
                None => ctx.set_paint(glyph_run.style().brush.0),
            }

            let mut builder = ctx
                .glyph_run(resources, run.font())
                .font_size(run.font_size())
                .hint(hint)
                .normalized_coords(&coords);

            if let Some(skew) = run.synthesis().skew() {
                builder =
                    builder.glyph_transform(Affine::skew(f64::from(skew).to_radians().tan(), 0.0));
            }

            let glyphs = glyph_run.positioned_glyphs().map(|g| Glyph {
                id: g.id,
                x: g.x,
                y: g.y,
            });
            let _ = builder.fill_glyphs(glyphs);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pixel_at(rgba: &[u8], width: u32, x: u32, y: u32) -> [u8; 4] {
        let idx = ((y * width + x) * 4) as usize;
        [rgba[idx], rgba[idx + 1], rgba[idx + 2], rgba[idx + 3]]
    }

    #[test]
    fn auto_cache_hover_preserves_overlying_world_layers_and_skips_unchanged_fill() {
        let mut scene = Scene::new();
        let canvas = NodeId(1);
        let base_layer = NodeId(2);
        let top_layer = NodeId(3);

        scene.create_node(canvas, NodeKind::Canvas);
        scene.set_attr(canvas, "layout-w", "100");
        scene.set_attr(canvas, "layout-h", "100");
        scene.set_attr(canvas, "fill", "#000000FF");
        scene.set_attr(canvas, "canvas-world", "0,0,100,100");
        scene.set_attr(canvas, "canvas-y", "down");
        scene.set_attr(canvas, "canvas-fit", "fill");
        scene.set_attr(canvas, "canvas-cache", "auto");

        // Layer 0: green rect with red hover fill.
        scene.create_node(base_layer, NodeKind::Layer);
        scene.set_attr(base_layer, "layer-key", "regions");
        scene.set_attr(base_layer, "layer-kind", "rects");
        scene.set_attr(base_layer, "layer-x", "10");
        scene.set_attr(base_layer, "layer-y", "10");
        scene.set_attr(base_layer, "layer-w", "80");
        scene.set_attr(base_layer, "layer-h", "80");
        scene.set_attr(base_layer, "layer-fill", "#00FF00FF");
        scene.set_attr(base_layer, "layer-hover-fill", "#FF0000FF");
        scene.set_attr(base_layer, "layer-pick", "fill");

        // Layer 1 (overlying World layer): blue dot/rect centered at (40..60, 40..60).
        scene.create_node(top_layer, NodeKind::Layer);
        scene.set_attr(top_layer, "layer-key", "markers");
        scene.set_attr(top_layer, "layer-kind", "rects");
        scene.set_attr(top_layer, "layer-x", "40");
        scene.set_attr(top_layer, "layer-y", "40");
        scene.set_attr(top_layer, "layer-w", "20");
        scene.set_attr(top_layer, "layer-h", "20");
        scene.set_attr(top_layer, "layer-fill", "#0000FFFF");

        scene.set_children(canvas, &[base_layer, top_layer]);
        scene.set_root(Some(canvas));
        scene.layout(100.0, 100.0, 1.0);

        let mut renderer = SceneRenderer::new(100, 100);
        // First render populates the AutoCache plain raster.
        let unhovered = renderer.render_rgba(&mut scene, 100, 100);
        assert_eq!(pixel_at(&unhovered.pixels, 100, 20, 20), [0, 255, 0, 255]);
        assert_eq!(pixel_at(&unhovered.pixels, 100, 50, 50), [0, 0, 255, 255]);

        // Hover base_layer at (20, 20) so AutoCache composites HoverOnly + overlying World layers.
        scene.pointer_move(20.0, 20.0, crate::types::PointerButton::None);
        assert_eq!(scene.hovered_mark(base_layer), Some(0));

        let hovered = renderer.render_rgba(&mut scene, 100, 100);
        assert_eq!(
            pixel_at(&hovered.pixels, 100, 20, 20),
            [255, 0, 0, 255],
            "hovered mark in layer 0 must display hover-fill"
        );
        assert_eq!(
            pixel_at(&hovered.pixels, 100, 50, 50),
            [0, 0, 255, 255],
            "overlying world layer k+1 must stay visible on top of hovered layer k"
        );

        // Now test hover-stroke ONLY (no hover-fill): unchanged green fill stays untouched
        // and overlying blue layer stays crisp on top while hover stroke paints at border.
        scene.set_attr(base_layer, "layer-hover-fill", "");
        scene.set_attr(base_layer, "layer-hover-stroke", "#FF0000FF");
        scene.set_attr(base_layer, "layer-stroke-width", "4");

        let stroke_only = renderer.render_rgba(&mut scene, 100, 100);
        assert_eq!(
            pixel_at(&stroke_only.pixels, 100, 20, 20),
            [0, 255, 0, 255],
            "interior of hover-stroke-only mark keeps base fill"
        );
        assert_eq!(
            pixel_at(&stroke_only.pixels, 100, 10, 50),
            [255, 0, 0, 255],
            "border of hover-stroke-only mark paints hover stroke"
        );
        assert_eq!(
            pixel_at(&stroke_only.pixels, 100, 50, 50),
            [0, 0, 255, 255],
            "overlying world layer k+1 stays visible under hover-stroke-only"
        );
    }

    #[test]
    fn text_edit_spans_render_distinct_colors_and_clamp_utf8_safely() {
        let mut scene = Scene::new();
        let font_path = r"C:\Windows\Fonts\consola.ttf";
        if let Ok(bytes) = std::fs::read(font_path) {
            scene.register_font_arc(Arc::new(bytes));
        } else {
            // Skip pixel check cleanly on hosts without Windows Consolas font.
            return;
        }
        let edit = NodeId(1);
        scene.create_node(edit, NodeKind::TextEdit);
        scene.set_attr(edit, "layout-w", "220");
        scene.set_attr(edit, "layout-h", "48");
        scene.set_attr(edit, "layout-pad", "4,4");
        scene.set_attr(edit, "fill", "#000000FF");
        scene.set_attr(edit, "font-family", "Consolas, monospace");
        scene.set_attr(edit, "font-size", "20");
        scene.set_attr(edit, "color", "#FFFFFFFF");
        scene.set_attr(edit, "edit-multiline", "true");
        scene.set_attr(edit, "edit-value", "███ ███ é");
        // Include valid red/green spans plus a mid-UTF-8-codepoint and out-of-bounds span.
        let text = "███ ███ é";
        let red_len = "███".len();
        let green_start = red_len + 1;
        let green_len = "███".len();
        let bad_mid_utf8 = 1; // inside first 3-byte '█'
        let spans_attr = format!(
            "0,{red_len},#FF0000;{green_start},{green_len},#00FF00;{bad_mid_utf8},2,#0000FF;999,10,#FFFF00"
        );
        scene.set_attr(edit, "edit-spans", &spans_attr);
        // Overwrite with clean non-overlapping spans for exact color check after verifying no panic.
        scene.set_root(Some(edit));
        scene.layout(220.0, 48.0, 1.0);
        let mut renderer = SceneRenderer::new(220, 48);
        let _ = renderer.render_rgba(&mut scene, 220, 48);

        let clean_spans = format!("0,{red_len},#FF0000;{green_start},{green_len},#00FF00");
        scene.set_attr(edit, "edit-spans", &clean_spans);
        let frame = renderer.render_rgba(&mut scene, 220, 48);

        let mut saw_red = false;
        let mut saw_green = false;
        for px in frame.pixels.as_chunks::<4>().0 {
            if px[0] > 180 && px[1] < 60 && px[2] < 60 {
                saw_red = true;
            }
            if px[1] > 180 && px[0] < 60 && px[2] < 60 {
                saw_green = true;
            }
        }
        assert!(
            saw_red && saw_green,
            "expected both red and green highlighted glyph pixels for `{text}` (saw_red={saw_red}, saw_green={saw_green})"
        );
    }

    #[test]
    fn line_numbers_soft_wrap_and_trailing_newline_rows() {
        let mut scene = Scene::new();
        let font_path = r"C:\Windows\Fonts\consola.ttf";
        if let Ok(bytes) = std::fs::read(font_path) {
            scene.register_font_arc(Arc::new(bytes));
        } else {
            return;
        }
        let edit = NodeId(1);
        scene.create_node(edit, NodeKind::TextEdit);
        scene.set_attr(edit, "layout-w", "140");
        scene.set_attr(edit, "layout-h", "120");
        scene.set_attr(edit, "layout-pad", "4,4,4,4");
        scene.set_attr(edit, "font-family", "Consolas, monospace");
        scene.set_attr(edit, "font-size", "14");
        scene.set_attr(edit, "edit-multiline", "true");
        scene.set_attr(edit, "line-numbers", "true");
        let text = "alpha beta gamma delta\nsecond\n";
        scene.set_attr(edit, "edit-value", text);
        scene.set_root(Some(edit));
        scene.layout(140.0, 120.0, 1.0);

        let node = scene.nodes.get_mut(&edit).unwrap();
        let layout = node
            .text_edit
            .as_mut()
            .unwrap()
            .layout(&mut scene.font_cx, &mut scene.layout_cx);
        let visual_lines = layout.lines().count();
        assert!(
            visual_lines >= 3,
            "expected first line to soft-wrap so visual_lines >= 3, got {visual_lines}"
        );
        let rows = text_edit_gutter_rows(layout, text, 14.0);
        let numbers: Vec<usize> = rows.iter().map(|&(n, _)| n).collect();
        assert_eq!(numbers, vec![1, 2, 3]);
    }

    #[test]
    fn line_numbers_render_muted_gutter_and_divider_pixels() {
        let mut scene = Scene::new();
        let font_path = r"C:\Windows\Fonts\consola.ttf";
        if let Ok(bytes) = std::fs::read(font_path) {
            scene.register_font_arc(Arc::new(bytes));
        } else {
            return;
        }
        let edit = NodeId(1);
        scene.create_node(edit, NodeKind::TextEdit);
        scene.set_attr(edit, "layout-w", "220");
        scene.set_attr(edit, "layout-h", "64");
        scene.set_attr(edit, "layout-pad", "4,4,4,4");
        scene.set_attr(edit, "fill", "#000000FF");
        scene.set_attr(edit, "font-family", "Consolas, monospace");
        scene.set_attr(edit, "font-size", "16");
        scene.set_attr(edit, "color", "#FFFFFFFF");
        scene.set_attr(edit, "edit-multiline", "true");
        scene.set_attr(edit, "edit-value", "code\nline2");
        scene.set_attr(edit, "line-numbers", "true");
        scene.set_attr(edit, "line-number-color", "#00C8FFFF");
        scene.set_root(Some(edit));
        scene.layout(220.0, 64.0, 1.0);

        let gutter_w =
            text_edit_gutter_width(&scene.node(edit).unwrap().text_edit_props, "code\nline2")
                as u32;
        assert!(gutter_w > 0);

        let mut renderer = SceneRenderer::new(220, 64);
        let frame = renderer.render_rgba(&mut scene, 220, 64);

        let mut saw_gutter_glyph = false;
        let mut saw_divider = false;
        let divider_x = gutter_w - 1;
        for y in 0..frame.height {
            let d_idx = ((y * frame.width + divider_x) * 4) as usize;
            let [dr, dg, db, _] = [
                frame.pixels[d_idx],
                frame.pixels[d_idx + 1],
                frame.pixels[d_idx + 2],
                frame.pixels[d_idx + 3],
            ];
            if db > 30 && dg > 20 && dr < 20 {
                saw_divider = true;
            }
            for x in 0..divider_x {
                let idx = ((y * frame.width + x) * 4) as usize;
                let [r, g, b] = [
                    frame.pixels[idx],
                    frame.pixels[idx + 1],
                    frame.pixels[idx + 2],
                ];
                if b > 100 && g > 80 && r < 40 {
                    saw_gutter_glyph = true;
                }
            }
        }
        assert!(
            saw_gutter_glyph && saw_divider,
            "expected muted gutter glyph and divider pixels (saw_gutter_glyph={saw_gutter_glyph}, saw_divider={saw_divider}, gutter_w={gutter_w})"
        );
    }

    fn sweep_lit_span(frame: &RenderedFrame, row_y: u32) -> Option<(u32, u32)> {
        let mut first = None;
        let mut last = None;
        for x in 0..frame.width {
            let idx = ((row_y * frame.width + x) * 4) as usize;
            let [r, _, b, a] = [
                frame.pixels[idx],
                frame.pixels[idx + 1],
                frame.pixels[idx + 2],
                frame.pixels[idx + 3],
            ];
            if a > 20 && b > r.saturating_add(40) {
                first.get_or_insert(x);
                last = Some(x);
            }
        }
        first.zip(last)
    }

    fn lit_columns(frame: &RenderedFrame, row_y: u32) -> Vec<u32> {
        (0..frame.width)
            .filter(|&x| {
                let idx = ((row_y * frame.width + x) * 4) as usize;
                let [r, _, b, a] = [
                    frame.pixels[idx],
                    frame.pixels[idx + 1],
                    frame.pixels[idx + 2],
                    frame.pixels[idx + 3],
                ];
                a > 20 && b > r.saturating_add(40)
            })
            .collect()
    }

    #[test]
    fn progress_sweep_attr_drives_animation_lifecycle_and_reduced_motion() {
        let mut scene = Scene::new();
        let root = NodeId(1);
        let bar = NodeId(2);
        scene.create_node(root, NodeKind::Box);
        scene.set_root(Some(root));
        scene.set_attr(root, "layout-w", "240");
        scene.set_attr(root, "layout-h", "16");

        scene.create_node(bar, NodeKind::Box);
        scene.set_children(root, &[bar]);
        scene.set_attr(bar, "layout-w", "200");
        scene.set_attr(bar, "layout-h", "4");
        scene.set_attr(bar, "fill", "#0078D4FF");
        scene.set_attr(bar, "progress-sweep", "indeterminate");
        scene.layout(240.0, 16.0, 1.0);

        assert!(scene.node(bar).unwrap().paint_props.progress_sweep);
        assert!(scene.has_active_transitions());

        // Reduced motion disables the active animation loop and marks damage.
        scene.clear_damage();
        scene.set_reduced_motion(true);
        assert!(!scene.has_active_transitions());
        assert!(scene.damage().is_dirty());
        assert!(!scene.step_transitions(500));

        // Re-enabling motion resumes the loop; clearing the attribute stops it.
        scene.set_reduced_motion(false);
        assert!(scene.has_active_transitions());
        scene.set_attr(bar, "progress-sweep", "false");
        assert!(!scene.node(bar).unwrap().paint_props.progress_sweep);
        assert!(scene.node(bar).unwrap().progress_sweep_start_ms.is_none());
        assert!(!scene.has_active_transitions());

        // Setting `"true"` activates it again; removing the node stops it cleanly.
        scene.set_attr(bar, "progress-sweep", "true");
        assert!(scene.has_active_transitions());
        scene.remove_node(bar);
        assert!(!scene.has_active_transitions());
    }

    #[test]
    fn progress_sweep_advances_pixels_and_marks_damage() {
        let mut scene = Scene::new();
        scene.set_now_ms(100);
        let root = NodeId(1);
        let bar = NodeId(2);
        scene.create_node(root, NodeKind::Box);
        scene.set_root(Some(root));
        scene.set_attr(root, "layout-w", "240");
        scene.set_attr(root, "layout-h", "20");

        scene.create_node(bar, NodeKind::Box);
        scene.set_children(root, &[bar]);
        scene.set_attr(bar, "layout-w", "200");
        scene.set_attr(bar, "layout-h", "4");
        scene.set_attr(bar, "radius", "2");
        scene.set_attr(bar, "fill", "#0078D4FF");
        scene.set_attr(bar, "progress-sweep", "indeterminate");
        scene.layout(240.0, 20.0, 1.0);

        let mut renderer = SceneRenderer::new(240, 20);
        let f0 = renderer.render_rgba(&mut scene, 240, 20);

        scene.clear_damage();
        assert!(scene.step_transitions(600)); // elapsed = 500ms
        assert!(scene.damage().is_dirty());
        let f500 = renderer.render_rgba(&mut scene, 240, 20);

        scene.clear_damage();
        assert!(scene.step_transitions(1200)); // elapsed = 1100ms
        assert!(scene.damage().is_dirty());
        let f1100 = renderer.render_rgba(&mut scene, 240, 20);

        let c0 = lit_columns(&f0, 2);
        let c500 = lit_columns(&f500, 2);
        let c1100 = lit_columns(&f1100, 2);

        assert!(
            !c0.is_empty(),
            "indeterminate progress sweep must be visibly painted at mount (elapsed_ms = 0)"
        );
        assert_ne!(c0, c500, "0ms and 500ms must render different sweep frames");
        assert_ne!(
            c500, c1100,
            "500ms and 1100ms must render different sweep frames"
        );
        assert!(
            !c500.is_empty() && !c1100.is_empty(),
            "expected visible accent pixels at 500ms and 1100ms"
        );
        assert!(
            c1100.iter().copied().max().unwrap() > c500.iter().copied().max().unwrap(),
            "sweep should advance rightward across the track"
        );

        // Reduced motion renders a calm single centered pill (0.25..0.75 of 200px).
        scene.set_reduced_motion(true);
        let f_rm = renderer.render_rgba(&mut scene, 240, 20);
        let (x0, x1) =
            sweep_lit_span(&f_rm, 2).expect("centered pill visible under reduced motion");
        assert!((48..=52).contains(&x0), "expected left edge ~50, got {x0}");
        assert!(
            (147..=151).contains(&x1),
            "expected right edge ~150, got {x1}"
        );
    }

    #[test]
    fn progress_sweep_scales_cleanly_at_narrow_and_wide_widths() {
        for track_w in [200u16, 1200u16] {
            let pad = 20u16;
            let total_w = track_w + pad * 2;
            let mut scene = Scene::new();
            let root = NodeId(1);
            let track = NodeId(2);
            let bar = NodeId(3);
            scene.create_node(root, NodeKind::Box);
            scene.set_root(Some(root));
            scene.set_attr(root, "layout-dir", "row");
            scene.set_attr(root, "layout-pad", &format!("4,{pad},4,{pad}"));
            scene.set_attr(root, "layout-w", &total_w.to_string());
            scene.set_attr(root, "layout-h", "12");

            scene.create_node(track, NodeKind::Box);
            scene.set_children(root, &[track]);
            scene.set_attr(track, "layout-w", &track_w.to_string());
            scene.set_attr(track, "layout-h", "4");
            scene.set_attr(track, "radius", "2");
            scene.set_attr(track, "clip", "true");

            scene.create_node(bar, NodeKind::Box);
            scene.set_children(track, &[bar]);
            scene.set_attr(bar, "layout-w", "100%");
            scene.set_attr(bar, "layout-h", "100%");
            scene.set_attr(bar, "fill", "#0078D4FF");
            scene.set_attr(bar, "progress-sweep", "indeterminate");
            scene.layout(f32::from(total_w), 12.0, 1.0);

            let mut renderer = SceneRenderer::new(total_w, 12);
            for t in [350u64, 500, 900, 1100, 1600] {
                assert!(scene.step_transitions(t));
                let frame = renderer.render_rgba(&mut scene, total_w, 12);
                let cols = lit_columns(&frame, 6);
                assert!(
                    !cols.is_empty(),
                    "expected visible sweep at width={track_w} t={t}ms"
                );
                let min_x = u32::from(pad);
                let max_x = u32::from(pad + track_w);
                assert!(
                    cols.iter().all(|&x| x >= min_x && x < max_x),
                    "sweep painted outside track [{min_x}, {max_x}) at width={track_w} t={t}ms"
                );
            }
        }
    }

    #[test]
    fn progress_sweep_pills_never_blank_across_full_cycle() {
        let track = Rect::new(0.0, 0.0, 200.0, 4.0);
        for t in (0..PROGRESS_SWEEP_PERIOD_MS).step_by(10) {
            let pills = progress_sweep_pills(track, t, false);
            let max_pill_w = pills
                .into_iter()
                .flatten()
                .map(|r| r.width())
                .fold(0.0_f64, f64::max);
            assert!(
                max_pill_w >= 2.0,
                "expected visible sweep pill at elapsed_ms={t}, got {pills:?}"
            );
        }
    }

    #[test]
    fn ellipsis_and_nowrap_text_respect_center_and_end_alignment() {
        let font_path = r"C:\Windows\Fonts\segoeui.ttf";
        let Ok(font_bytes) = std::fs::read(font_path) else {
            return;
        };
        let font_arc = Arc::new(font_bytes);

        let glyph_x_bounds = |wrap: &str, align: &str| -> (u32, u32) {
            let mut scene = Scene::new();
            scene.register_font_arc(Arc::clone(&font_arc));
            let root = NodeId(1);
            let t = NodeId(2);
            scene.create_node(root, NodeKind::Box);
            scene.set_attr(root, "layout-dir", "column");
            scene.set_attr(root, "layout-w", "200");
            scene.set_attr(root, "layout-h", "30");
            scene.create_node(t, NodeKind::Text);
            scene.set_attr(t, "layout-w", "100%");
            scene.set_attr(t, "layout-h", "30");
            scene.set_attr(t, "layout-pad", "4,8,4,8");
            scene.set_attr(t, "font-size", "14");
            scene.set_attr(t, "color", "#000000FF");
            scene.set_attr(t, "text-wrap", wrap);
            scene.set_attr(t, "text-align", align);
            scene.set_text(t, "Zero");
            scene.set_children(root, &[t]);
            scene.set_root(Some(root));
            scene.layout(200.0, 30.0, 1.0);
            let mut renderer = SceneRenderer::new(200, 30);
            let frame = renderer.render_rgba(&mut scene, 200, 30);
            let mut min_x = u32::MAX;
            let mut max_x = 0u32;
            for y in 0..frame.height {
                for x in 0..frame.width {
                    let a = frame.pixels[((y * frame.width + x) * 4 + 3) as usize];
                    if a > 30 {
                        min_x = min_x.min(x);
                        max_x = max_x.max(x);
                    }
                }
            }
            assert!(min_x < max_x, "expected rendered glyphs for {wrap}/{align}");
            (min_x, max_x)
        };

        for wrap in ["ellipsis", "nowrap"] {
            let (start_l, start_r) = glyph_x_bounds(wrap, "start");
            let (center_l, center_r) = glyph_x_bounds(wrap, "center");
            let (end_l, end_r) = glyph_x_bounds(wrap, "end");
            assert!(
                center_l > start_l + 40 && center_r < end_r - 40,
                "{wrap}: center ({center_l}..{center_r}) should sit between start ({start_l}..{start_r}) and end ({end_l}..{end_r})"
            );
            assert!(
                (180..=194).contains(&end_r),
                "{wrap}: end alignment should flush near right padding (192), got {end_l}..{end_r}"
            );
        }
    }

    #[test]
    fn canvas_focus_ring_strokes_polyline_path_instead_of_aabb() {
        let mut scene = Scene::new();
        let canvas = NodeId(1);
        let layer = NodeId(2);
        scene.create_node(canvas, NodeKind::Canvas);
        for (k, v) in [
            ("layout-w", "200"),
            ("layout-h", "200"),
            ("canvas-world", "0,0,200,200"),
            ("canvas-fit", "fill"),
            ("focusable", "true"),
            ("canvas-focus-ring", "#0000FFFF;#00FF00FF"),
        ] {
            scene.set_attr(canvas, k, v);
        }
        scene.create_node(layer, NodeKind::Layer);
        for (k, v) in [
            ("layer-key", "series"),
            ("layer-kind", "lines"),
            ("layer-x", "20,180"),
            ("layer-y", "20,180"),
            ("layer-runs", "2"),
            ("layer-ids", "1"),
            ("layer-stroke", "#FF0000FF"),
            ("layer-stroke-width", "2"),
            ("layer-pick", "stroke"),
        ] {
            scene.set_attr(layer, k, v);
        }
        scene.set_children(canvas, &[layer]);
        scene.set_root(Some(canvas));
        scene.layout(200.0, 200.0, 1.0);
        scene.set_focus(Some(canvas));
        assert!(scene.focus_mark(layer, 1));

        let frame = scene.render_rgba(200, 200);
        let px = |x: usize, y: usize| {
            let i = (y * 200 + x) * 4;
            [
                frame.pixels[i],
                frame.pixels[i + 1],
                frame.pixels[i + 2],
                frame.pixels[i + 3],
            ]
        };
        // Along the diagonal (100, 100), the red stroke is visible, flanked by
        // the green inner halo at distance ~1.4 DIP (101, 99) and blue outer
        // halo at distance ~2.8 DIP (102, 98).
        assert!(px(100, 100)[0] > 200, "stroke center should stay visible");
        assert!(
            px(101, 99)[1] > 150,
            "inner focus halo should hug the diagonal polyline: {:?}",
            px(101, 99)
        );
        assert!(
            px(102, 98)[2] > 150,
            "outer focus halo should surround the inner halo: {:?}",
            px(102, 98)
        );
        // Empty AABB corner (180, 20) and top edge (100, 17) must remain unpainted (no hollow AABB box).
        assert_eq!(
            px(100, 17)[3],
            0,
            "AABB top edge must not be stroked for an open polyline"
        );
        assert_eq!(
            px(180, 20)[3],
            0,
            "empty AABB corner must remain transparent"
        );
    }
}
