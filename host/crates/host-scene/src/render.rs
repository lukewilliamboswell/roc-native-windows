//! Deterministic CPU rasterizer powered by `vello_cpu 0.4.0`.
//!
//! Produces premultiplied RGBA8 (`render_rgba`) and premultiplied BGRA8
//! (`render_bgra_premul`, matching DirectComposition `DXGI_FORMAT_B8G8R8A8_UNORM`
//! with `DXGI_ALPHA_MODE_PREMULTIPLIED`).

use std::sync::Arc;

use kurbo::{Affine, BezPath, Circle, Point, Rect, RoundedRect, RoundedRectRadii, Shape, Stroke};
use parley::{Layout, PositionedLayoutItem};
use peniko::{Fill, Gradient, ImageSampler};
use vello_cpu::{
    Glyph, Image, ImageSource, PaintType, Pixmap, RasterizerSettings, RenderContext, Resources,
};

use crate::attrs::TextProps;
use crate::canvas::{CanvasTransform, LayerPaint, LayerSpace, LayerTarget, paint_layer};
use crate::layer_cache::{CachePlan, LayerCacheDecision, LayerCacheStats, LayerCaches};
use crate::scene::{
    DragState, SCROLLBAR_GUTTER_DIP, SCROLLBAR_THUMB_HOVER_DIP, SCROLLBAR_THUMB_REST_DIP, Scene,
    SceneNode, ScrollbarAxis, build_parley_text_layout,
};
use crate::transition::TransitionProp;
use crate::types::{
    ColorBrush, DragAxis, DragGhost, DropPlacement, EdgeWidths, ElevationAnchor, ElevationBorder,
    ElevationMapping, FillRule, ImageFit, NodeId, NodeKind, ScrollbarMode, ShadowLayer, ShapeKind,
    StrokeScaling, TextAlign, TextWrap,
};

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
        let clip_path = rounded_rect_path(rect, radius);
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
            for rank in 0u8..=3u8 {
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

/// Paint `layers` of a canvas, each inside its own opacity.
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
        if opacity < 1.0 {
            ctx.push_opacity_layer(opacity);
        }
        let paint = LayerPaint {
            props,
            resolved: &resolved,
            hovered,
            only,
            forced: scene.forced_colors().filter(|_| !props.hc_preserve_color),
        };
        paint_layer(ctx, resources, &paint, target);
        if opacity < 1.0 {
            ctx.pop_layer();
        }
    }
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
    let use_cache = canvas.canvas_props.cache;
    let live = canvas
        .viewport_state()
        .is_some_and(|v| v.gesture.is_moving());
    let scale = canvas.live_viewport().scale;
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
        let plan = CachePlan {
            content_rev: world_content_rev(scene, &world),
            scale,
            dpi: scene.scale(),
            live,
            canvas_to_device: transform,
            transform: canvas_transform,
            content,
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
            ctx.set_transform(composite.transform);
            ctx.set_paint(composite.image);
            ctx.fill_rect(&composite.rect);
            paint_layer_list(ctx, resources, scene, &world, &target, LayerPass::HoverOnly);
        }
        None => paint_layer_list(ctx, resources, scene, &world, &target, LayerPass::Full),
    }
    paint_layer_list(ctx, resources, scene, &screen, &target, LayerPass::Full);
    // The focused mark's 2-DIP outline: outer colour outside, inner inside.
    let ring = scene
        .focused_mark()
        .filter(|&(layer, _)| {
            scene
                .nodes
                .get(&layer)
                .is_some_and(|l| l.parent == Some(canvas_id))
        })
        .and_then(|(layer, id)| scene.mark_dip_bounds(layer, id));
    if let (Some(bounds), Some(canvas)) = (ring, scene.nodes.get(&canvas_id)) {
        let (outer, inner) = canvas.canvas_props.focus_ring;
        let local = to_layout.map_or(bounds, |inv| inv.transform_rect_bbox(bounds));
        ctx.set_transform(transform);
        ctx.set_stroke(Stroke::new(2.0));
        ctx.set_paint(outer);
        ctx.stroke_rect(&local.inflate(3.0, 3.0));
        ctx.set_stroke(Stroke::new(1.0));
        ctx.set_paint(inner);
        ctx.stroke_rect(&local.inflate(1.5, 1.5));
    }
    ctx.pop_layer();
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
            if let Some(node) = scene.nodes.get(&node_id) {
                paint_box_chrome(ctx, node, transform);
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
                let origin = Point::new(
                    rect.x0 + f64::from(node.layout_props.pad.left),
                    rect.y0 + f64::from(node.layout_props.pad.top),
                );
                if let Some(layout) = node.cached_text_layout.as_ref() {
                    let clip_rect = match node.text_props.wrap {
                        TextWrap::Ellipsis => Some(rect),
                        TextWrap::Wrap => {
                            let inner_w = (rect.width()
                                - f64::from(
                                    node.layout_props.pad.left + node.layout_props.pad.right,
                                ))
                            .max(0.0);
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
    let is_focused = scene.focused() == Some(node_id);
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

    let origin = Point::new(rect.x0 + f64::from(pad.left), rect.y0 + f64::from(pad.top));
    let inner_w = (rect.width() - f64::from(pad.left + pad.right)).max(1.0);

    let is_empty = scene
        .nodes
        .get(&node_id)
        .and_then(|n| n.text_edit.as_ref())
        .is_none_or(|e| e.displayed_text().is_empty());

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
        let align_offset = match props.align {
            TextAlign::Start => 0.0,
            TextAlign::Center => ((inner_w - f64::from(layout.width())) * 0.5).max(0.0),
            TextAlign::End => (inner_w - f64::from(layout.width())).max(0.0),
        };
        let placeholder_origin = Point::new(origin.x + align_offset, origin.y);
        draw_text_layout(ctx, resources, &layout, transform, placeholder_origin, true);
    }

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
            let layout = edit.layout(&mut scene.font_cx, &mut scene.layout_cx);
            draw_text_layout(ctx, resources, layout, transform, origin, true);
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
