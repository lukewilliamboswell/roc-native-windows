//! The `prim-canvas` world-layer raster cache: bit-identical at rest, hit
//! while panning and zooming within a 2x bucket, missed on restyle, data,
//! bucket or size change, and never covering screen layers or hover.

mod common;

use common::{attach_symbol, diamond, rgba_at, set_all};
use host_scene::{
    CacheComposite, GestureSource, NodeId, NodeKind, PointerButton, Scene, SceneRenderer,
    ViewportGesture, ViewportPhase,
};
use kurbo::{Point, Vec2};
use proptest::prelude::*;

const ROOT: NodeId = NodeId(1);
const CANVAS: NodeId = NodeId(2);
const BARS: NodeId = NodeId(3);
const LINE: NodeId = NodeId(4);
const DOTS: NodeId = NodeId(5);
const CROSS: NodeId = NodeId(6);

/// Knobs of the test chart.
#[derive(Clone, Debug)]
struct Chart {
    cache: bool,
    dpi: f32,
    transform: &'static str,
    y_up: bool,
    bar_alpha: u8,
    layer_opacity: f32,
    radius: f32,
    heights: Vec<f32>,
}

impl Default for Chart {
    fn default() -> Self {
        Self {
            cache: true,
            dpi: 1.0,
            transform: "",
            y_up: true,
            bar_alpha: 0xC0,
            layer_opacity: 0.8,
            radius: 3.0,
            heights: vec![3.0, 7.5, 5.25, 9.0],
        }
    }
}

/// A 160x120 DIP window with a 140x100 rounded canvas of semi-transparent
/// rounded bars, a dashed line, diamond symbols and a screen-space overlay.
fn chart(c: &Chart) -> Scene {
    let mut scene = Scene::new();
    scene.create_node(ROOT, NodeKind::Box);
    set_all(
        &mut scene,
        ROOT,
        &[
            ("layout-w", "160"),
            ("layout-h", "120"),
            ("layout-pad", "10"),
            ("fill", "#203040FF"),
        ],
    );
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "140"),
            ("layout-h", "100"),
            ("radius", "9"),
            ("fill", "#FFFFFF30"),
            ("canvas-world", "0,0,14,10"),
            ("canvas-y", if c.y_up { "up" } else { "down" }),
            ("canvas-fit", "fill"),
            ("canvas-interaction", "pan;zoom:0.25..16"),
            ("canvas-cache", if c.cache { "auto" } else { "off" }),
        ],
    );
    if !c.transform.is_empty() {
        scene.set_attr(CANVAS, "transform", c.transform);
    }
    scene.create_node(BARS, NodeKind::Layer);
    let xs: Vec<String> = (0..c.heights.len())
        .map(|i| (i * 3 + 1).to_string())
        .collect();
    let hs: Vec<String> = c.heights.iter().map(f32::to_string).collect();
    let fill = format!(
        "#E0402000;#20A0E0{0:02X};#F0C000{0:02X};#40C040{0:02X}",
        c.bar_alpha
    );
    let fills: Vec<&str> = fill.split(';').cycle().take(c.heights.len()).collect();
    set_all(
        &mut scene,
        BARS,
        &[
            ("layer-key", "bars"),
            ("layer-kind", "rects"),
            ("layer-x", &xs.join(",")),
            ("layer-y", "0"),
            ("layer-w", "2.25"),
            ("layer-h", &hs.join(",")),
            ("layer-fill", &fills.join(";")),
            ("layer-stroke", "#000000A0"),
            ("layer-rect-radius", &c.radius.to_string()),
            ("layer-pick", "fill"),
            ("layer-hover-fill", "#FF00FFFF"),
            ("opacity", &c.layer_opacity.to_string()),
        ],
    );
    scene.create_node(LINE, NodeKind::Layer);
    set_all(
        &mut scene,
        LINE,
        &[
            ("layer-key", "line"),
            ("layer-kind", "lines"),
            ("layer-x", "0.5,3.3,6.1,9.7,13.2"),
            ("layer-y", "1.1,8.4,2.2,6.6,4.4"),
            ("layer-runs", "5"),
            ("layer-stroke", "#1020F0D0"),
            ("layer-stroke-width", "2.5"),
            ("layer-stroke-dash", "6,3"),
        ],
    );
    scene.create_node(DOTS, NodeKind::Layer);
    set_all(
        &mut scene,
        DOTS,
        &[
            ("layer-key", "dots"),
            ("layer-kind", "symbols"),
            ("layer-x", "2,5.5,9,12.5"),
            ("layer-y", "8,1.5,7.25,3"),
            ("layer-size", "9,13,7,11"),
            ("layer-rotation", "0.3"),
            ("layer-fill", "#F04080C0"),
            ("layer-stroke", "#FFFFFFFF"),
        ],
    );
    attach_symbol(&mut scene, DOTS, &diamond());
    scene.create_node(CROSS, NodeKind::Layer);
    set_all(
        &mut scene,
        CROSS,
        &[
            ("layer-key", "cross"),
            ("layer-kind", "rects"),
            ("layer-space", "screen"),
            ("layer-x", "60"),
            ("layer-y", "0"),
            ("layer-w", "1.5"),
            ("layer-h", "100"),
            ("layer-fill", "#00000080"),
        ],
    );
    scene.set_children(CANVAS, &[BARS, LINE, DOTS, CROSS]);
    scene.set_children(ROOT, &[CANVAS]);
    scene.set_root(Some(ROOT));
    scene.layout(160.0, 120.0, c.dpi);
    scene.drain_events();
    scene
}

fn frame_size(dpi: f32) -> (u16, u16) {
    ((160.0 * dpi).ceil() as u16, (120.0 * dpi).ceil() as u16)
}

fn render(scene: &mut Scene, dpi: f32) -> Vec<u8> {
    let (w, h) = frame_size(dpi);
    scene.render_rgba(w, h).pixels
}

fn pan(scene: &mut Scene, phase: ViewportPhase, dx: f64, dy: f64) {
    scene.viewport_gesture(
        CANVAS,
        ViewportGesture::Continuous {
            phase,
            anchor: Point::new(80.0, 60.0),
            delta: Vec2::new(dx, dy),
            scale_factor: 1.0,
            source: GestureSource::Touch,
            momentum: false,
        },
    );
}

fn zoom(scene: &mut Scene, phase: ViewportPhase, factor: f64) {
    scene.viewport_gesture(
        CANVAS,
        ViewportGesture::Continuous {
            phase,
            anchor: Point::new(80.0, 60.0),
            delta: Vec2::ZERO,
            scale_factor: factor,
            source: GestureSource::Touch,
            momentum: false,
        },
    );
}

#[test]
fn cached_world_layers_are_bit_identical_to_uncached() {
    for c in [
        Chart::default(),
        Chart {
            dpi: 1.25,
            ..Chart::default()
        },
        Chart {
            dpi: 1.5,
            y_up: false,
            ..Chart::default()
        },
        Chart {
            transform: "rotate(17) scale(0.9,0.9)",
            ..Chart::default()
        },
        Chart {
            layer_opacity: 1.0,
            bar_alpha: 0xFF,
            radius: 0.0,
            ..Chart::default()
        },
    ] {
        let cached = render(&mut chart(&c), c.dpi);
        let plain = render(
            &mut chart(&Chart {
                cache: false,
                ..c.clone()
            }),
            c.dpi,
        );
        assert!(cached == plain, "cached raster differs for {c:?}");
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    /// At rest, compositing the cache equals painting the layers, for any
    /// data, opacity, DPI and committed viewport.
    #[test]
    fn cache_equivalence_holds_for_any_chart(
        heights in proptest::collection::vec(0.0f32..10.0, 1..9),
        alpha in any::<u8>(),
        opacity in 0.05f32..1.0,
        dpi in prop_oneof![Just(1.0f32), Just(1.25), Just(1.5), Just(1.75), Just(2.0)],
        radius in 0.0f32..6.0,
        viewport in (-40.0f64..40.0, -30.0f64..30.0, 0.3f64..6.0),
    ) {
        let c = Chart {
            heights,
            bar_alpha: alpha,
            layer_opacity: opacity,
            dpi,
            radius,
            ..Chart::default()
        };
        let vp = format!("{},{},{},{}", viewport.0, viewport.1, viewport.2, viewport.2);
        let mut cached = chart(&c);
        cached.set_attr(CANVAS, "canvas-viewport", &vp);
        let mut plain = chart(&Chart { cache: false, ..c.clone() });
        plain.set_attr(CANVAS, "canvas-viewport", &vp);
        prop_assert!(render(&mut cached, dpi) == render(&mut plain, dpi));
    }
}

#[test]
fn an_unchanged_canvas_hits_and_a_restyle_or_data_change_misses() {
    let mut scene = chart(&Chart::default());
    let mut r = SceneRenderer::new(160, 120);
    let first = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((first.layer_cache_hits, first.layer_cache_misses), (0, 1));
    scene.clear_damage();

    // Damage over the canvas (a screen-layer change) repaints from the cache.
    scene.set_attr(CROSS, "layer-x", "80");
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    let decision = r.layer_cache_decision(CANVAS).expect("cached");
    assert_eq!(decision.composite, Some(CacheComposite::Exact));
    scene.clear_damage();

    // Restyle: a new fill invalidates.
    scene.set_attr(LINE, "layer-stroke", "#FF0000FF");
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 1));
    let decision = r.layer_cache_decision(CANVAS).expect("cached");
    assert_ne!(
        decision.cached.map(|k| k.content_rev),
        Some(decision.current.content_rev)
    );
    scene.clear_damage();

    // Data: new bar heights invalidate.
    scene.set_attr(BARS, "layer-h", "1,2,3,4");
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 1));
    scene.clear_damage();

    // Layer opacity is part of the content.
    scene.set_attr(DOTS, "opacity", "0.5");
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 1));
    assert_eq!(r.layer_cache_stats().hits, 1);
    assert_eq!(r.layer_cache_stats().misses, 4);

    // The retained frame still matches an uncached render.
    let (_, _, bgra) = r.bgra_frame().expect("retained");
    let mut plain = chart(&Chart {
        cache: false,
        ..Chart::default()
    });
    plain.set_attr(CROSS, "layer-x", "80");
    plain.set_attr(LINE, "layer-stroke", "#FF0000FF");
    plain.set_attr(BARS, "layer-h", "1,2,3,4");
    plain.set_attr(DOTS, "opacity", "0.5");
    assert!(bgra == plain.render_bgra_premul(160, 120).pixels.as_slice());
}

#[test]
fn pan_hits_the_cache_and_rest_rerasterizes_crisp() {
    let mut scene = chart(&Chart::default());
    let mut r = SceneRenderer::new(160, 120);
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();

    pan(&mut scene, ViewportPhase::Begin, 0.0, 0.0);
    pan(&mut scene, ViewportPhase::Update, 7.0, -3.0);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    // Canvas is 140x100 px; shifting (+7, -3) exposes 140*3 + 7*97 = 1099 px.
    assert_eq!(d.exposed_strip_px, 140 * 3 + 7 * 97);
    let decision = r.layer_cache_decision(CANVAS).expect("cached");
    assert!(decision.live);
    assert_eq!(decision.composite, Some(CacheComposite::Panned));
    scene.clear_damage();

    // A whole-DIP pan at DPI 1 shifts by whole pixels: the shifted cache
    // plus its exposed strips match a direct paint of the same view.
    let (_, _, bgra) = r.bgra_frame().expect("retained");
    let panned = bgra.to_vec();
    let viewport = scene.node(CANVAS).expect("canvas").live_viewport();
    let mut plain = chart(&Chart {
        cache: false,
        ..Chart::default()
    });
    plain.set_attr(
        CANVAS,
        "canvas-viewport",
        &format!(
            "{},{},{},{}",
            viewport.tx, viewport.ty, viewport.scale_x, viewport.scale_y
        ),
    );
    let direct = plain.render_bgra_premul(160, 120).pixels;
    let off = panned
        .iter()
        .zip(&direct)
        .filter(|(a, b)| a.abs_diff(**b) > 2)
        .count();
    assert!(off < direct.len() / 200, "{off} channels differ");

    pan(&mut scene, ViewportPhase::Update, -2.0, 5.0);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    scene.clear_damage();

    // The gesture ends: at rest the layers re-rasterize crisp once.
    pan(&mut scene, ViewportPhase::End, 0.0, 0.0);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!(d.layer_cache_misses, 1);
    assert!(!r.layer_cache_decision(CANVAS).expect("cached").live);
    scene.clear_damage();
    scene.set_attr(CROSS, "layer-x", "20");
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
}

#[test]
fn zoom_scales_the_cache_across_live_motion_and_refreshes_past_bound() {
    let mut scene = chart(&Chart::default());
    let mut r = SceneRenderer::new(160, 120);
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();

    // Live zoom-in within the 4x live ratio envelope reuses Scaled even across
    // a 2x bucket boundary (1.0 -> 1.3 -> 2.21).
    zoom(&mut scene, ViewportPhase::Begin, 1.0);
    zoom(&mut scene, ViewportPhase::Update, 1.3);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    assert_eq!(
        r.layer_cache_decision(CANVAS).expect("cached").composite,
        Some(CacheComposite::Scaled)
    );
    scene.clear_damage();

    // 1.3 * 1.7 = 2.21: crosses the 2x bucket, still within 4x of cached 1.0x.
    zoom(&mut scene, ViewportPhase::Update, 1.7);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    let decision = r.layer_cache_decision(CANVAS).expect("cached");
    assert_eq!(decision.composite, Some(CacheComposite::Scaled));
    assert_eq!(
        (
            decision.current.scale_x_bucket,
            decision.current.scale_y_bucket
        ),
        (1, 1)
    );
    assert_eq!(
        decision
            .cached
            .map(|k| (k.scale_x_bucket, k.scale_y_bucket)),
        Some((0, 0))
    );
    scene.clear_damage();

    // Exceeding the 4x live ratio bound (2.21 * 2.0 = 4.42 > 4.0) refreshes once.
    zoom(&mut scene, ViewportPhase::Update, 2.0);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 1));
    scene.clear_damage();

    // Zooming OUT while live hits Scaled (no per-frame re-raster stall) and
    // fills exposed margins from the retained 1.0x base snapshot.
    zoom(&mut scene, ViewportPhase::Update, 0.5);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    assert_eq!(
        r.layer_cache_decision(CANVAS).expect("cached").composite,
        Some(CacheComposite::Scaled)
    );
    scene.clear_damage();

    // Settling at rest re-rasterizes crisp and matches uncached rendering.
    zoom(&mut scene, ViewportPhase::End, 1.0);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 1));
    let (w, _, bgra) = r.bgra_frame().expect("retained");
    let mut plain = chart(&Chart {
        cache: false,
        ..Chart::default()
    });
    let v = scene.node(CANVAS).expect("canvas").live_viewport();
    plain.set_attr(
        CANVAS,
        "canvas-viewport",
        &format!("{},{},{},{}", v.tx, v.ty, v.scale_x, v.scale_y),
    );
    assert_eq!(
        bgra,
        plain.render_bgra_premul(w as u16, 120).pixels.as_slice()
    );
}

#[test]
fn mixed_clips_stay_fixed_during_live_zoom_out() {
    let mut scene = Scene::new();
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "160"),
            ("layout-h", "120"),
            ("canvas-world", "0,0,160,120"),
            ("canvas-interaction", "pan;zoom:1..8"),
            ("canvas-cache", "auto"),
        ],
    );
    for (layer, clip, fill) in [
        (BARS, "30,20,100,80", "#FF0000FF"),
        (LINE, "10,10,12,12", "#00FF00FF"),
    ] {
        scene.create_node(layer, NodeKind::Layer);
        set_all(
            &mut scene,
            layer,
            &[
                ("layer-kind", "rects"),
                ("layer-x", "0"),
                ("layer-y", "0"),
                ("layer-w", "160"),
                ("layer-h", "120"),
                ("layer-fill", fill),
                ("layer-clip", clip),
            ],
        );
    }
    scene.set_children(CANVAS, &[BARS, LINE]);
    scene.set_root(Some(CANVAS));
    scene.layout(160.0, 120.0, 1.0);
    let mut r = SceneRenderer::new(160, 120);
    scene.set_attr(CANVAS, "canvas-viewport", "-80,-60,2,2");
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();

    zoom(&mut scene, ViewportPhase::Begin, 1.0);
    zoom(&mut scene, ViewportPhase::Update, 0.5);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 1));
    let (_, _, pixels) = r.bgra_frame().unwrap();
    // A scaled composite leaves holes between the scaled red clip and the backdrop.
    for x in [45, 115] {
        assert_eq!(rgba_at(pixels, 160, x, 60), [0, 0, 255, 255]);
    }
    assert_eq!(rgba_at(pixels, 160, 15, 15), [0, 255, 0, 255]);
    assert_eq!(rgba_at(pixels, 160, 15, 60)[3], 0);
    scene.clear_damage();
    zoom(&mut scene, ViewportPhase::End, 1.0);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!(d.layer_cache_hits, 1, "an exact hit at rest is safe");
}

#[test]
fn zoom_out_backdrop_fills_exposed_margins_with_coarser_world_content() {
    // Opaque green world background so exposed margins during live zoom-out
    // from a settled 4x raster show the retained 1x green backdrop instead of
    // transparent/canvas-white margins.
    let mut scene = Scene::new();
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "160"),
            ("layout-h", "120"),
            ("fill", "#FFFFFFFF"),
            ("canvas-world", "0,0,10,10"),
            ("canvas-fit", "fill"),
            ("canvas-interaction", "pan;zoom:1..8"),
            ("canvas-cache", "auto"),
        ],
    );
    scene.create_node(BARS, NodeKind::Layer);
    set_all(
        &mut scene,
        BARS,
        &[
            ("layer-kind", "rects"),
            ("layer-x", "0"),
            ("layer-y", "0"),
            ("layer-w", "10"),
            ("layer-h", "10"),
            ("layer-fill", "#00AA44FF"),
        ],
    );
    scene.set_children(CANVAS, &[BARS]);
    scene.set_root(Some(CANVAS));
    scene.layout(160.0, 120.0, 1.0);

    let mut r = SceneRenderer::new(160, 120);
    // Initial settled paint at 1x populates the base snapshot.
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();

    // Settle at 4x centered (rest-view world is 0..10, so center (5, 5) maps to
    // 5*4 - 15 = 5, showing world 3.75..6.25).
    scene.set_attr(CANVAS, "canvas-viewport", "-15,-15,4,4");
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();

    // Live zoom-out from 4x to 2x shrinks the 4x raster to the central 80x60
    // rect (40..120, 30..90); outer corner pixel (8, 8) must still be green
    // from the retained 1x base snapshot, not white canvas background.
    zoom(&mut scene, ViewportPhase::Begin, 1.0);
    zoom(&mut scene, ViewportPhase::Update, 0.5);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    let (w, _, bgra) = r.bgra_frame().expect("retained");
    // BGRA for #00AA44FF is [0x44, 0xAA, 0x00, 0xFF].
    assert_eq!(rgba_at(bgra, w as usize, 8, 8), [0x44, 0xAA, 0x00, 0xFF]);

    // If content changes while zoomed in (e.g. LOD layers appear at 4x),
    // settling at 4x discards the stale 1x base; the next live zoom-out must
    // lazily populate a fresh 1x rest backdrop with the NEW color (#2266DDFF)
    // so exposed margins never flash blank or stale pixels.
    zoom(&mut scene, ViewportPhase::End, 1.0);
    scene.set_attr(CANVAS, "canvas-viewport", "-15,-15,4,4");
    scene.set_attr(BARS, "layer-fill", "#2266DDFF");
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();

    zoom(&mut scene, ViewportPhase::Begin, 1.0);
    zoom(&mut scene, ViewportPhase::Update, 0.5);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    let (w, _, bgra) = r.bgra_frame().expect("retained");
    // BGRA for #2266DDFF is [0xDD, 0x66, 0x22, 0xFF].
    assert_eq!(rgba_at(bgra, w as usize, 8, 8), [0xDD, 0x66, 0x22, 0xFF]);
}

#[test]
fn resize_and_dpi_changes_miss() {
    let mut scene = chart(&Chart::default());
    let mut r = SceneRenderer::new(160, 120);
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();
    scene.layout(160.0, 120.0, 1.5);
    let d = r.render_damage_bgra(&mut scene, 240, 180);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 1));
    let decision = r.layer_cache_decision(CANVAS).expect("cached");
    assert_ne!(
        decision.cached.map(|k| k.dpi_bits),
        Some(decision.current.dpi_bits)
    );
    assert_eq!(
        (decision.current.width_px, decision.current.height_px),
        (210, 150)
    );
}

#[test]
fn hover_paints_over_the_cache_without_invalidating_it() {
    let mut scene = chart(&Chart {
        layer_opacity: 1.0,
        bar_alpha: 0xFF,
        ..Chart::default()
    });
    let mut r = SceneRenderer::new(160, 120);
    r.render_damage_bgra(&mut scene, 160, 120);
    scene.clear_damage();
    // Bar 1 spans world x 4..6.25 = DIP 50..72.5, height 7.5 of 10 up (DIP y 35..110).
    scene.pointer_move(60.0, 100.0, PointerButton::None);
    let d = r.render_damage_bgra(&mut scene, 160, 120);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (1, 0));
    let (w, _, bgra) = r.bgra_frame().expect("retained");
    // Unobstructed pixel on bar 1 shows the opaque magenta hover fill (BGRA).
    assert_eq!(rgba_at(bgra, w as usize, 55, 60), [0xFF, 0x00, 0xFF, 0xFF]);

    // Pixel (62, 100) lies under DOTS diamond #1 (center (65, 95), size 13 DIP):
    // hovering BARS must preserve the overlying DOTS layer identically to uncached rendering.
    let mut uncached = chart(&Chart {
        cache: false,
        layer_opacity: 1.0,
        bar_alpha: 0xFF,
        ..Chart::default()
    });
    let mut ref_r = SceneRenderer::new(160, 120);
    uncached.pointer_move(60.0, 100.0, PointerButton::None);
    ref_r.render_damage_bgra(&mut uncached, 160, 120);
    let (rw, _, ref_bgra) = ref_r.bgra_frame().expect("retained");
    let cached_overlap = rgba_at(bgra, w as usize, 62, 100);
    let uncached_overlap = rgba_at(ref_bgra, rw as usize, 62, 100);
    assert_eq!(cached_overlap, uncached_overlap);
    assert_ne!(cached_overlap, [0xFF, 0x00, 0xFF, 0xFF]);
}

#[test]
fn canvases_past_the_size_cap_stay_uncached() {
    let mut scene = Scene::new();
    scene.create_node(CANVAS, NodeKind::Canvas);
    set_all(
        &mut scene,
        CANVAS,
        &[
            ("layout-w", "4200"),
            ("layout-h", "4"),
            ("canvas-world", "0,0,4200,4"),
            ("canvas-fit", "fill"),
        ],
    );
    scene.create_node(BARS, NodeKind::Layer);
    set_all(
        &mut scene,
        BARS,
        &[
            ("layer-kind", "rects"),
            ("layer-x", "4100"),
            ("layer-y", "0"),
            ("layer-w", "50"),
            ("layer-h", "4"),
            ("layer-fill", "#FF0000FF"),
        ],
    );
    scene.set_children(CANVAS, &[BARS]);
    scene.set_root(Some(CANVAS));
    scene.layout(4200.0, 4.0, 1.0);
    let mut r = SceneRenderer::new(4200, 4);
    let d = r.render_damage_bgra(&mut scene, 4200, 4);
    assert_eq!((d.layer_cache_hits, d.layer_cache_misses), (0, 0));
    assert!(r.layer_cache_decision(CANVAS).is_none());
    let (w, _, bgra) = r.bgra_frame().expect("retained");
    assert_eq!(rgba_at(bgra, w as usize, 4120, 2), [0, 0, 0xFF, 0xFF]);
}
