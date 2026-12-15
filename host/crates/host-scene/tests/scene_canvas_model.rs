//! Property-test mirror of `models/scene_canvas.qnt` for the parts of the
//! model `host-scene` implements: prepared buffers per `(layer, slot,
//! revision)`, mark visibility and removal, restyling, mark hover, press and
//! click, and mark focus and keyboard navigation. Each action drives the
//! real `Scene` under the model's action name; after each step the emitted
//! `mark-*` events must equal the model's, and `invBufferRevisionsMonotonic`,
//! `invHoverPairing`, `invPickConsistency` and `invMarkFocusValid` must hold.
//! The viewport actions drive `ViewportState` (module `viewport` below),
//! and the world-layer raster cache actions `paint` and `resize` drive a
//! `SceneRenderer` (module `cache` below) against `invCacheValidity`.
//!
//! Concrete layout: a 400x100 DIP canvas shows world `0..4 x 0..1`, so model
//! position `p` is DIP `(100 p + 50, 50)`. Marks 1 and 2 belong to layer 1
//! and cover world `1..2` and `2..4`; mark 3 belongs to layer 2 (drawn on
//! top) and covers `2..3`, matching the model's `cover`.

use std::collections::BTreeMap;
use std::sync::Arc;

use host_scene::buffer::slot;
use host_scene::{
    Key, MarkEventKind, Modifiers, NodeId, NodeKind, PointerButton, PreparedBuffer, Scene,
    SceneEvent, prepare_layer_buffer,
};
use proptest::prelude::*;

const CANVAS: NodeId = NodeId(1);
const LAYERS: [u64; 2] = [1, 2];
const MARKS: [u32; 3] = [1, 2, 3];

fn layer_node(layer: u64) -> NodeId {
    NodeId(10 + layer)
}

fn mark_layer(mark: u32) -> u64 {
    if mark == 3 { 2 } else { 1 }
}

/// World x-extent of a mark.
fn mark_span(mark: u32) -> (f32, f32) {
    match mark {
        1 => (1.0, 2.0),
        2 => (2.0, 4.0),
        _ => (2.0, 3.0),
    }
}

/// Topmost mark first at world position `w` (the model's `cover`).
fn cover(w: u8) -> &'static [u32] {
    match w {
        1 => &[1],
        2 => &[3, 2],
        3 => &[2],
        _ => &[],
    }
}

/// Minimal `RGEO` v1 encoder: one closed rectangle per mark, raw `f32`.
fn rgeo(marks: &[u32]) -> Vec<u8> {
    let n = marks.len() as u32;
    let mut out = Vec::new();
    out.extend(b"RGEO");
    out.extend([1, 0, 1, 0]);
    out.extend(1.0f64.to_le_bytes());
    out.extend(1.0f64.to_le_bytes());
    out.extend(0.0f64.to_le_bytes());
    out.extend(0.0f64.to_le_bytes());
    for v in [n, n * 5, n * 4, 0, 0] {
        out.extend(v.to_le_bytes());
    }
    out.extend(0.0f32.to_le_bytes());
    out.extend(0u32.to_le_bytes());
    out.extend(n.to_le_bytes());
    for (i, &m) in marks.iter().enumerate() {
        let i = i as u32;
        let (x0, x1) = mark_span(m);
        for v in [m, i * 5, 5, i * 4] {
            out.extend(v.to_le_bytes());
        }
        for v in [x0, 0.0, x1, 1.0] {
            out.extend(v.to_le_bytes());
        }
    }
    for _ in marks {
        out.extend([0, 1, 1, 1, 4]);
    }
    for &m in marks {
        let (x0, x1) = mark_span(m);
        for (x, y) in [(x0, 0.0), (x1, 0.0), (x1, 1.0), (x0, 1.0)] {
            out.extend(f32::to_le_bytes(x));
            out.extend(f32::to_le_bytes(y));
        }
    }
    out
}

#[derive(Clone, Debug)]
enum Action {
    AttachBuffer { layer: u64, slot: u16, rev: u32 },
    RemoveLayer(u64),
    SetVisible(u32, bool),
    RemoveMark(u32),
    Restyle,
    PointerMove(u8),
    PointerLeave,
    PointerDown(u8),
    PointerUp(u8),
    FocusMark(u32),
    KeyNav(bool),
}

fn action() -> impl Strategy<Value = Action> {
    prop_oneof![
        (
            1u64..=2,
            prop_oneof![Just(slot::GEOMETRY), Just(slot::FILL)],
            1u32..=4
        )
            .prop_map(|(layer, slot, rev)| Action::AttachBuffer { layer, slot, rev }),
        (1u64..=2).prop_map(Action::RemoveLayer),
        (1u32..=3, any::<bool>()).prop_map(|(m, v)| Action::SetVisible(m, v)),
        (1u32..=3).prop_map(Action::RemoveMark),
        Just(Action::Restyle),
        (0u8..4).prop_map(Action::PointerMove),
        Just(Action::PointerLeave),
        (0u8..4).prop_map(Action::PointerDown),
        (0u8..4).prop_map(Action::PointerUp),
        (1u32..=3).prop_map(Action::FocusMark),
        any::<bool>().prop_map(Action::KeyNav),
    ]
}

/// The model's state, restricted to the mirrored variables.
#[derive(Default)]
struct Model {
    layer_dead: BTreeMap<u64, bool>,
    last_rev: BTreeMap<(u64, u16), u32>,
    mark_dead: BTreeMap<u32, bool>,
    mark_hidden: BTreeMap<u32, bool>,
    hovered: Option<u32>,
    pressed: Option<Option<u32>>,
    focused: Option<u32>,
}

impl Model {
    fn layer_live(&self, l: u64) -> bool {
        !self.layer_dead.get(&l).copied().unwrap_or(false)
    }

    fn mark_live(&self, m: u32) -> bool {
        !self.mark_dead.get(&m).copied().unwrap_or(false)
    }

    fn shown(&self, m: u32) -> bool {
        let l = mark_layer(m);
        self.layer_live(l)
            && self
                .last_rev
                .get(&(l, slot::GEOMETRY))
                .copied()
                .unwrap_or(0)
                > 0
            && self.mark_live(m)
            && !self.mark_hidden.get(&m).copied().unwrap_or(false)
    }

    fn pick_at(&self, pos: u8) -> Option<u32> {
        cover(pos).iter().copied().find(|&m| self.shown(m))
    }

    /// `reconcileInputAfterTreeChange`: leave a hovered mark no longer
    /// shown, and move focus off one (`refocus`).
    fn reconcile(&mut self, events: &mut Vec<(MarkEventKind, u32)>) {
        if let Some(h) = self.hovered
            && !self.shown(h)
        {
            events.push((MarkEventKind::Leave, h));
            self.hovered = None;
        }
        if let Some(f) = self.focused
            && !self.shown(f)
        {
            let next = MARKS
                .iter()
                .copied()
                .find(|&m| m > f && self.shown(m))
                .or_else(|| {
                    MARKS
                        .iter()
                        .rev()
                        .copied()
                        .find(|&m| m < f && self.shown(m))
                });
            self.focus(next, events);
        }
    }

    /// `focusEvents`: `mark-focus` when focus lands on a different mark.
    fn focus(&mut self, next: Option<u32>, events: &mut Vec<(MarkEventKind, u32)>) {
        if self.focused != next
            && let Some(m) = next
        {
            events.push((MarkEventKind::Focus, m));
        }
        self.focused = next;
    }

    /// `navTarget`.
    fn nav(&self, forward: bool) -> Option<u32> {
        let order: Vec<u32> = MARKS.iter().copied().filter(|&m| self.shown(m)).collect();
        let (first, last) = (order.first().copied()?, order.last().copied()?);
        Some(match self.focused {
            None => {
                if forward {
                    first
                } else {
                    last
                }
            }
            Some(f) if forward => order.iter().copied().find(|&m| m > f).unwrap_or(f),
            Some(f) => order.iter().rev().copied().find(|&m| m < f).unwrap_or(f),
        })
    }

    fn hover(&mut self, next: Option<u32>, events: &mut Vec<(MarkEventKind, u32)>) {
        if self.hovered != next {
            if let Some(old) = self.hovered {
                events.push((MarkEventKind::Leave, old));
            }
            if let Some(new) = next {
                events.push((MarkEventKind::Enter, new));
            }
            self.hovered = next;
        }
    }
}

struct Harness {
    scene: Scene,
    model: Model,
    /// Open hover per the emitted events (`invHoverPairing` ghost).
    open: Option<u32>,
    /// Restyles so far (each picks a fresh stroke colour).
    restyles: u32,
}

impl Harness {
    fn new() -> Self {
        let mut scene = Scene::new();
        scene.create_node(CANVAS, NodeKind::Canvas);
        scene.set_attr(CANVAS, "layout-w", "400");
        scene.set_attr(CANVAS, "layout-h", "100");
        scene.set_attr(CANVAS, "canvas-world", "0,0,4,1");
        scene.set_attr(CANVAS, "canvas-fit", "fill");
        scene.set_attr(CANVAS, "focusable", "true");
        let layers: Vec<NodeId> = LAYERS.iter().map(|&l| layer_node(l)).collect();
        for &id in &layers {
            scene.create_node(id, NodeKind::Layer);
            scene.set_attr(id, "layer-kind", "shapes");
            scene.set_attr(id, "layer-key", &format!("L{}", id.0));
            scene.set_attr(id, "layer-fill", "#336699FF");
            scene.set_attr(id, "layer-pick", "fill");
        }
        scene.set_children(CANVAS, &layers);
        scene.set_root(Some(CANVAS));
        scene.layout(400.0, 100.0, 1.0);
        scene.set_focus(Some(CANVAS));
        scene.drain_events();
        Self {
            scene,
            model: Model::default(),
            open: None,
            restyles: 0,
        }
    }

    fn live_marks_of(&self, layer: u64) -> Vec<u32> {
        MARKS
            .iter()
            .copied()
            .filter(|&m| mark_layer(m) == layer && self.model.mark_live(m))
            .collect()
    }

    fn attach_geometry(&mut self, layer: u64) {
        let bytes = rgeo(&self.live_marks_of(layer));
        let buffer = Arc::new(prepare_layer_buffer(slot::GEOMETRY, &bytes).expect("valid RGEO"));
        assert_eq!(
            self.scene
                .attach_buffer(layer_node(layer), slot::GEOMETRY, Some(buffer)),
            Ok(())
        );
    }

    fn sync_visibility(&mut self, layer: u64) {
        // Removed marks stay listed, so removal is seen through the geometry.
        let visible: Vec<String> = MARKS
            .into_iter()
            .filter(|&m| mark_layer(m) == layer)
            .filter(|m| !self.model.mark_hidden.get(m).copied().unwrap_or(false))
            .map(|m| m.to_string())
            .collect();
        // An empty list would mean "all": name an id no mark has instead.
        let value = if visible.is_empty() {
            u32::MAX.to_string()
        } else {
            visible.join(",")
        };
        self.scene
            .set_attr(layer_node(layer), "layer-visible", &value);
    }

    fn dip(pos: u8) -> (f32, f32) {
        (f32::from(pos) * 100.0 + 50.0, 50.0)
    }

    /// Run one action; returns the model's expected mark events, or `None`
    /// when the action's precondition fails (skipped).
    fn step(&mut self, action: &Action) -> Option<Vec<(MarkEventKind, u32)>> {
        let mut expected = Vec::new();
        match *action {
            Action::AttachBuffer {
                layer,
                slot: s,
                rev,
            } => {
                let prev = self.model.last_rev.get(&(layer, s)).copied().unwrap_or(0);
                let apply = self.model.layer_live(layer) && rev > prev;
                // Stale revisions are dropped before they reach the scene
                // (`BufferBridge` orders by arrival).
                if apply {
                    let before = self.scene.node(CANVAS).unwrap().content_rev;
                    self.model.last_rev.insert((layer, s), rev);
                    if s == slot::GEOMETRY {
                        self.attach_geometry(layer);
                    } else {
                        let n = self.live_marks_of(layer).len();
                        let colors: Arc<[u32]> =
                            (0..n as u32).map(|i| 0x1020_30FF + rev + i).collect();
                        let buffer = Arc::new(PreparedBuffer::Colors(colors));
                        assert_eq!(
                            self.scene.attach_buffer(layer_node(layer), s, Some(buffer)),
                            Ok(())
                        );
                    }
                    let after = self.scene.node(CANVAS).unwrap().content_rev;
                    assert!(after > before, "an applied buffer bumps content_rev");
                }
                self.model.reconcile(&mut expected);
            }
            Action::RemoveLayer(layer) => {
                if !self.model.layer_live(layer) {
                    return None;
                }
                self.model.layer_dead.insert(layer, true);
                self.model.last_rev.retain(|(l, _), _| *l != layer);
                self.scene.remove_node(layer_node(layer));
                self.model.reconcile(&mut expected);
            }
            Action::SetVisible(mark, visible) => {
                let hidden = self.model.mark_hidden.get(&mark).copied().unwrap_or(false);
                if !self.model.mark_live(mark)
                    || !self.model.layer_live(mark_layer(mark))
                    || hidden != visible
                {
                    return None;
                }
                self.model.mark_hidden.insert(mark, !visible);
                self.sync_visibility(mark_layer(mark));
                self.model.reconcile(&mut expected);
            }
            Action::RemoveMark(mark) => {
                let layer = mark_layer(mark);
                if !self.model.mark_live(mark) || !self.model.layer_live(layer) {
                    return None;
                }
                self.model.mark_dead.insert(mark, true);
                if self
                    .model
                    .last_rev
                    .get(&(layer, slot::GEOMETRY))
                    .is_some_and(|&r| r > 0)
                {
                    self.attach_geometry(layer);
                }
                self.model.reconcile(&mut expected);
            }
            Action::Restyle => {
                let before = self.scene.node(CANVAS).unwrap().content_rev;
                self.restyles += 1;
                let stroke = format!("#{:06X}FF", self.restyles);
                for l in LAYERS {
                    if self.model.layer_live(l) {
                        self.scene.set_attr(layer_node(l), "layer-stroke", &stroke);
                    }
                }
                let live = LAYERS.iter().any(|&l| self.model.layer_live(l));
                let after = self.scene.node(CANVAS).unwrap().content_rev;
                assert!(!live || after > before, "restyle bumps content_rev");
            }
            Action::PointerMove(pos) => {
                let (x, y) = Self::dip(pos);
                self.scene.pointer_move(x, y, PointerButton::None);
                let picked = self.model.pick_at(pos);
                self.model.hover(picked, &mut expected);
            }
            Action::PointerLeave => {
                self.scene.pointer_leave();
                self.model.hover(None, &mut expected);
            }
            Action::PointerDown(pos) => {
                if self.model.pressed.is_some() {
                    return None;
                }
                let (x, y) = Self::dip(pos);
                self.scene.pointer_down(x, y, PointerButton::Primary);
                let picked = self.model.pick_at(pos);
                if let Some(m) = picked {
                    expected.push((MarkEventKind::Press, m));
                }
                self.model.pressed = Some(picked);
            }
            Action::FocusMark(mark) => {
                if !self.model.shown(mark) {
                    return None;
                }
                assert!(self.scene.focus_mark(layer_node(mark_layer(mark)), mark));
                self.model.focus(Some(mark), &mut expected);
            }
            Action::KeyNav(forward) => {
                let key = if forward {
                    Key::ArrowRight
                } else {
                    Key::ArrowLeft
                };
                self.scene.key_down(key, Modifiers::default());
                let next = self.model.nav(forward);
                if next.is_some() {
                    self.model.focus(next, &mut expected);
                }
            }
            Action::PointerUp(pos) => {
                let pressed = self.model.pressed.take()?;
                let (x, y) = Self::dip(pos);
                self.scene.pointer_up(x, y, PointerButton::Primary);
                let picked = self.model.pick_at(pos);
                if let Some(m) = picked
                    && pressed == Some(m)
                {
                    expected.push((MarkEventKind::Click, m));
                }
            }
        }
        Some(expected)
    }
}

fn emitted(events: Vec<SceneEvent>) -> Vec<(MarkEventKind, u32)> {
    events
        .into_iter()
        .filter_map(|e| match e {
            SceneEvent::Mark {
                node,
                kind,
                mark_id,
                ..
            } => {
                assert_eq!(node, CANVAS, "mark events target the canvas");
                Some((kind, mark_id))
            }
            _ => None,
        })
        .collect()
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(256))]

    #[test]
    fn scene_canvas_matches_the_model(actions in proptest::collection::vec(action(), 1..40)) {
        let mut h = Harness::new();
        for action in &actions {
            let Some(expected) = h.step(action) else {
                continue;
            };
            let got = emitted(h.scene.drain_events());
            // Mark events (hover, press, click) equal the model's: picks are
            // made at the event itself (`invPickConsistency`).
            prop_assert_eq!(&got, &expected, "after {:?}", action);
            // `invHoverPairing`: enter and leave strictly alternate.
            for (kind, mark) in &got {
                match kind {
                    MarkEventKind::Enter => {
                        prop_assert_eq!(h.open, None);
                        h.open = Some(*mark);
                    }
                    MarkEventKind::Leave => {
                        prop_assert_eq!(h.open, Some(*mark));
                        h.open = None;
                    }
                    _ => {}
                }
            }
            prop_assert_eq!(h.open, h.model.hovered);
            if let Some(m) = h.model.hovered {
                prop_assert!(h.model.shown(m));
            }
            // `invMarkFocusValid`: focus is on a shown mark, as in the model.
            let focused = h.scene.focused_mark().map(|(_, id)| id);
            prop_assert_eq!(focused, h.model.focused);
            if let Some(m) = focused {
                prop_assert!(h.model.shown(m));
            }
            // `invBufferRevisionsMonotonic`: a removed layer holds no revisions.
            for l in LAYERS {
                if !h.model.layer_live(l) {
                    prop_assert!(h.model.last_rev.keys().all(|(layer, _)| *layer != l));
                }
            }
        }
    }
}

#[test]
fn remove_layer_while_hovered_leaves_test() {
    // The model's `removeLayerWhileHoveredLeaveTest`.
    let mut h = Harness::new();
    h.step(&Action::AttachBuffer {
        layer: 2,
        slot: slot::GEOMETRY,
        rev: 1,
    });
    h.step(&Action::PointerMove(2));
    assert_eq!(emitted(h.scene.drain_events()), [(MarkEventKind::Enter, 3)]);
    h.step(&Action::RemoveLayer(2));
    assert_eq!(emitted(h.scene.drain_events()), [(MarkEventKind::Leave, 3)]);
}

#[test]
fn stale_hover_press_repicks_test() {
    // The model's `staleHoverPressRepicksTest`: hover mark 2, then mark 3
    // appears on top without a move; the press picks mark 3.
    let mut h = Harness::new();
    h.step(&Action::AttachBuffer {
        layer: 1,
        slot: slot::GEOMETRY,
        rev: 1,
    });
    h.step(&Action::PointerMove(2));
    assert_eq!(emitted(h.scene.drain_events()), [(MarkEventKind::Enter, 2)]);
    h.step(&Action::AttachBuffer {
        layer: 2,
        slot: slot::GEOMETRY,
        rev: 1,
    });
    h.step(&Action::PointerDown(2));
    assert_eq!(emitted(h.scene.drain_events()), [(MarkEventKind::Press, 3)]);
}

// ---------------------------------------------------------------------------
// Viewport (model section 4c): vary the zoom limit and reduced-motion setting
// between wheel ticks, touch gestures and commits. A quiet wheel burst must
// always reach its current target and emit exactly one End.
// ---------------------------------------------------------------------------

mod viewport {
    use host_scene::viewport::{
        GestureState, Interaction, Motion, ViewportFrame, ViewportGesture, ViewportPhase,
        ViewportState, clamp_viewport, same_viewport,
    };
    use host_scene::{GestureSource, Viewport};
    use kurbo::{Affine, Point, Rect, Vec2};
    use proptest::prelude::*;

    #[derive(Clone, Debug)]
    enum Action {
        Gesture(ViewportPhase, i8, i8),
        WheelTick(bool),
        SetZoomLimit(i8),
        Step(u16),
        SetReducedMotion(bool),
        Commit(i8, i8),
        CommitEcho(usize),
        Sync,
    }

    fn phase() -> impl Strategy<Value = ViewportPhase> {
        prop_oneof![
            Just(ViewportPhase::Begin),
            Just(ViewportPhase::Update),
            Just(ViewportPhase::End),
            Just(ViewportPhase::Cancel),
        ]
    }

    fn action() -> impl Strategy<Value = Action> {
        prop_oneof![
            4 => (phase(), -2i8..=2, -1i8..=1).prop_map(|(p, t, l)| Action::Gesture(p, t, l)),
            3 => any::<bool>().prop_map(Action::WheelTick),
            2 => (2i8..=4).prop_map(Action::SetZoomLimit),
            2 => (1u16..400).prop_map(Action::Step),
            1 => any::<bool>().prop_map(Action::SetReducedMotion),
            1 => (-3i8..=3, -1i8..=5).prop_map(|(t, l)| Action::Commit(t, l)),
            1 => (0usize..8).prop_map(Action::CommitEcho),
            2 => Just(Action::Sync),
        ]
    }

    /// The model's `level`: `scale = 2^((level - 2) / 2)`.
    fn scale(level: i8) -> f64 {
        2f64.powf((f64::from(level) - 2.0) / 2.0)
    }

    fn frame() -> ViewportFrame {
        ViewportFrame {
            rest_to_dip: Affine::scale(2.0),
            world: Rect::new(0.0, 0.0, 50.0, 50.0),
            content: Rect::new(0.0, 0.0, 100.0, 100.0),
        }
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(256))]

        #[test]
        fn viewport_matches_the_model(
            clamp in any::<bool>(),
            inertia in any::<bool>(),
            reduced0 in any::<bool>(),
            actions in proptest::collection::vec(action(), 1..60),
        ) {
            let mut tokens = vec!["pan", "zoom:0.5..2"];
            if clamp {
                tokens.push("bounds:clamp");
            }
            if inertia {
                tokens.push("inertia");
            }
            let mut policy = Interaction::parse(&tokens.join(";"));
            let f = frame();
            let mut reduced = reduced0;
            let mut s = ViewportState::default();
            let mut now = 0u64;
            let mut out = Vec::new();
            for action in &actions {
                let motion = Motion { transition: None, reduced };
                now += 10;
                match *action {
                    Action::Gesture(phase, dtx, dlevel) => {
                        let (dtx, dlevel) = if phase == ViewportPhase::Update {
                            (dtx, dlevel)
                        } else {
                            (0, 0)
                        };
                        s.gesture(
                            ViewportGesture::Continuous {
                                phase,
                                anchor: Point::new(50.0, 50.0),
                                delta: Vec2::new(f64::from(dtx) * 4.0, 0.0),
                                scale_factor: 2f64.powf(f64::from(dlevel) / 2.0),
                                source: GestureSource::Touch,
                                momentum: false,
                            },
                            &policy,
                            motion,
                            &f,
                            now,
                            &mut out,
                        );
                    }
                    Action::WheelTick(zoom_in) => {
                        s.gesture(
                            ViewportGesture::DiscreteZoom {
                                anchor: Point::new(50.0, 50.0),
                                factor: if zoom_in { 2.0 } else { 0.5 },
                                source: GestureSource::Wheel,
                            },
                            &policy, motion, &f, now, &mut out,
                        );
                    }
                    Action::SetZoomLimit(level) => {
                        policy.max_zoom = scale(level);
                        s.reclamp(&policy, &f);
                    }
                    Action::Step(dt) => {
                        now += u64::from(dt);
                        s.step(&policy, motion, &f, now, &mut out);
                    }
                    Action::SetReducedMotion(on) => {
                        reduced = on;
                        s.set_reduced_motion(on, &mut out);
                    }
                    Action::Commit(tx, level) => {
                        let live = s.gesture.is_live();
                        let before = s.preview;
                        let v = Viewport::uniform(f64::from(tx), 0.0, scale(level));
                        let echo = s.emitted().iter().any(|e| same_viewport(*e, v));
                        s.commit(v, &policy, motion, &f, now, &mut out);
                        // An echoed commit never moves a live preview.
                        if echo && live {
                            prop_assert_eq!(s.preview, before);
                        }
                    }
                    Action::CommitEcho(i) => {
                        let emitted = s.emitted().to_vec();
                        if let Some(&v) = emitted.get(i % emitted.len().max(1)) {
                            let live = s.gesture.is_live();
                            let before = s.preview;
                            s.commit(v, &policy, motion, &f, now, &mut out);
                            if live {
                                prop_assert_eq!(s.preview, before);
                            }
                        }
                    }
                    Action::Sync => {
                        s.sync(&policy, motion, &f, now);
                    }
                }
                // invViewportPreviewReconciles
                match s.gesture {
                    GestureState::Settling { syncs } => prop_assert!(syncs < 2),
                    GestureState::Idle => {
                        prop_assert!(same_viewport(
                            s.preview,
                            clamp_viewport(s.committed, &policy, &f)
                        ));
                        prop_assert!(s.emitted().is_empty());
                    }
                    GestureState::Coasting { .. } => {
                        prop_assert!(policy.inertia && !reduced);
                    }
                    GestureState::WheelZooming { target, .. } => {
                        prop_assert!(!reduced);
                        prop_assert_eq!(target, clamp_viewport(target, &policy, &f));
                        let mut quiet = s.clone();
                        let mut events = Vec::new();
                        for frame in 1..=60 {
                            quiet.step(&policy, motion, &f, now + 16 * frame, &mut events);
                        }
                        prop_assert!(!quiet.needs_step());
                        prop_assert!(same_viewport(quiet.preview, target));
                        prop_assert_eq!(events.iter().filter(|e| e.phase == ViewportPhase::End).count(), 1);
                    }
                    GestureState::Active { .. } | GestureState::Animating { .. } => {}
                }
                // invViewportClamped
                prop_assert!(s.preview.scale_x >= 0.5 - 1e-9 && s.preview.scale_x <= policy.max_zoom + 1e-9);
                prop_assert!(s.preview.scale_y >= 0.5 - 1e-9 && s.preview.scale_y <= policy.max_zoom + 1e-9);
                if clamp {
                    prop_assert!(same_viewport(s.preview, clamp_viewport(s.preview, &policy, &f)));
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// World-layer raster cache (model section 4d): `paint` and `resize` drive a
// `SceneRenderer`, with restyles and pan / zoom gestures changing the
// content and the live viewport. After each paint `invCacheValidity` must
// hold. At rest or with mixed clips the frame must match an uncached paint,
// even when the previous paint occurred at a different scale.
// ---------------------------------------------------------------------------

mod cache {
    use std::collections::HashMap;

    use host_scene::viewport::GestureState;
    use host_scene::{
        CacheComposite, GestureSource, NodeId, NodeKind, Scene, SceneEvent, SceneRenderer,
        ViewportGesture, ViewportPhase,
    };
    use kurbo::{Point, Vec2};
    use proptest::prelude::*;

    const CANVAS: NodeId = NodeId(1);
    const BARS: NodeId = NodeId(2);
    const OVERLAY: NodeId = NodeId(3);
    const BACKGROUND: NodeId = NodeId(4);

    #[derive(Clone, Debug)]
    enum Action {
        Paint,
        Resize(u8, u8),
        Restyle(u8),
        ToggleClips,
        Pan(i8, i8),
        Zoom(i8),
        End,
    }

    fn action() -> impl Strategy<Value = Action> {
        prop_oneof![
            4 => Just(Action::Paint),
            1 => (0u8..3, 0u8..3).prop_map(|(s, d)| Action::Resize(s, d)),
            2 => (0u8..4).prop_map(Action::Restyle),
            1 => Just(Action::ToggleClips),
            3 => (-6i8..=6, -6i8..=6).prop_map(|(x, y)| Action::Pan(x, y)),
            2 => (-3i8..=3).prop_map(Action::Zoom),
            2 => Just(Action::End),
        ]
    }

    const SIZES: [f32; 3] = [100.0, 130.0, 160.0];
    const DPIS: [f32; 3] = [1.0, 1.25, 2.0];
    const FILLS: [&str; 4] = ["#FF000080", "#00FF00C0", "#0000FFFF", "#F0F0F040"];

    fn scene(cache: bool, size: f32, dpi: f32, fill: &str) -> Scene {
        let mut scene = Scene::new();
        scene.create_node(CANVAS, NodeKind::Canvas);
        let side = size.to_string();
        for (k, v) in [
            ("layout-w", side.as_str()),
            ("layout-h", "80"),
            ("fill", "#FFFFFFFF"),
            ("canvas-world", "0,0,10,10"),
            ("canvas-fit", "fill"),
            ("canvas-interaction", "pan;zoom:0.25..16"),
            ("canvas-cache", if cache { "auto" } else { "off" }),
        ] {
            scene.set_attr(CANVAS, k, v);
        }
        scene.create_node(BARS, NodeKind::Layer);
        for (k, v) in [
            ("layer-kind", "rects"),
            ("layer-x", "1,4,7"),
            ("layer-y", "1,3,2"),
            ("layer-w", "2"),
            ("layer-h", "6,4,7"),
            ("layer-fill", fill),
            ("layer-stroke", "#000000FF"),
        ] {
            scene.set_attr(BARS, k, v);
        }
        scene.create_node(OVERLAY, NodeKind::Layer);
        for (k, v) in [
            ("layer-kind", "rects"),
            ("layer-space", "screen"),
            ("layer-x", "5"),
            ("layer-y", "0"),
            ("layer-w", "1"),
            ("layer-h", "80"),
            ("layer-fill", "#00000080"),
        ] {
            scene.set_attr(OVERLAY, k, v);
        }
        scene.create_node(BACKGROUND, NodeKind::Layer);
        for (k, v) in [
            ("layer-kind", "rects"),
            ("layer-x", "0"),
            ("layer-y", "0"),
            ("layer-w", "10"),
            ("layer-h", "10"),
            ("layer-fill", "#DDDDDDFF"),
        ] {
            scene.set_attr(BACKGROUND, k, v);
        }
        scene.set_children(CANVAS, &[BACKGROUND, BARS, OVERLAY]);
        scene.set_root(Some(CANVAS));
        scene.layout(size, 80.0, dpi);
        scene
    }

    fn gesture(scene: &mut Scene, phase: ViewportPhase, delta: Vec2, scale_factor: f64) {
        scene.viewport_gesture(
            CANVAS,
            ViewportGesture::Continuous {
                phase,
                anchor: Point::new(40.0, 40.0),
                delta,
                scale_factor,
                source: GestureSource::Touch,
                momentum: false,
            },
        );
    }

    enum WitnessStep {
        Init,
        Paint,
        ToggleClips,
        Wheel(f64),
        Limit,
        Quiet,
        ReduceMotion,
        Sync,
    }

    /// Compare the host's phase and paint history with the corresponding
    /// deterministic Quint run. The abstract model skips fractional zoom frames.
    fn wheel_witness(name: &str, steps: &[WitnessStep], expected: &[&str]) {
        use WitnessStep::*;
        let mut s = scene(true, 100.0, 1.0, FILLS[0]);
        s.set_attr(CANVAS, "canvas-interaction", "pan;zoom:0.5..2;bounds:clamp");
        let mut renderer = SceneRenderer::new(100, 80);
        let mut events = Vec::new();
        let mut states = Vec::new();
        for (index, step) in std::iter::once(&Init).chain(steps).enumerate() {
            match step {
                Init => {}
                Paint => {
                    // Damage only the overlay, leaving the world cache intact.
                    s.set_attr(OVERLAY, "layer-x", &index.to_string());
                    renderer.render_damage_bgra(&mut s, 100, 80);
                    s.clear_damage();
                }
                ToggleClips => s.set_attr(BARS, "layer-clip", "15,10,60,50"),
                Wheel(factor) => {
                    s.viewport_gesture(
                        CANVAS,
                        ViewportGesture::DiscreteZoom {
                            anchor: Point::new(50.0, 40.0),
                            factor: *factor,
                            source: GestureSource::Wheel,
                        },
                    );
                }
                Limit => s.set_attr(
                    CANVAS,
                    "canvas-interaction",
                    "pan;zoom:0.5..1.4142135623730951;bounds:clamp",
                ),
                Quiet => assert!(!s.step_transitions(1000)),
                ReduceMotion => s.set_reduced_motion(true),
                Sync => s.sync_completed(),
            }
            for event in s.drain_events() {
                if let SceneEvent::ViewportChange { change, .. } = event {
                    assert_eq!(change.source, GestureSource::Wheel);
                    events.push(change.phase);
                }
            }
            let gesture = match s.node(CANVAS).unwrap().viewport_state().unwrap().gesture {
                GestureState::Idle => "Idle",
                GestureState::WheelZooming { .. } => "WheelZooming",
                GestureState::Settling { .. } => "Settling",
                unexpected => panic!("unexpected gesture {unexpected:?}"),
            };
            let phase = events
                .last()
                .map_or_else(|| "-".to_owned(), |p| format!("Phase{p:?}"));
            let stats = renderer.layer_cache_stats();
            states.push(format!("{gesture} {phase} {} {}", stats.hits, stats.misses));
        }
        assert_eq!(events, [ViewportPhase::Begin, ViewportPhase::End]);
        assert_eq!(states, expected, "{name}");

        // The normal Rust suite needs no external tools. With fresh ITF files,
        // check every state against Quint as well as the checked-in sequence.
        if let Some(dir) = std::env::var_os("ROC_WINDOWS_QUINT_TRACES") {
            let file = std::path::PathBuf::from(dir).join(format!("scene_canvas-{name}.itf.json"));
            let output = std::process::Command::new("node")
                .arg("-e")
                .arg(r#"
                    const trace = JSON.parse(require('node:fs').readFileSync(process.argv[1], 'utf8'));
                    for (const s of trace.states) {
                        console.log(s.gesture.tag, s.lastViewportEvent.value.phase?.tag ?? '-',
                            s.cacheHits['#bigint'], s.cacheMisses['#bigint']);
                    }
                "#)
                .arg(&file)
                .output()
                .expect("Node.js is required to read Quint ITF traces");
            assert!(
                output.status.success(),
                "{}",
                String::from_utf8_lossy(&output.stderr)
            );
            assert_eq!(
                states.join("\n"),
                String::from_utf8(output.stdout).unwrap().trim_end(),
                "{file:?}"
            );
        }
    }

    #[test]
    fn wheel_limit_settlement_witness() {
        use WitnessStep::*;
        wheel_witness(
            "wheelLimitSettlementTest",
            &[Paint, Wheel(2.0), Limit, Paint, Quiet, Paint, Sync, Sync],
            &[
                "Idle - 0 0",
                "Idle - 0 1",
                "WheelZooming PhaseBegin 0 1",
                "WheelZooming PhaseBegin 0 1",
                "WheelZooming PhaseBegin 1 1",
                "Settling PhaseEnd 1 1",
                "Settling PhaseEnd 1 2",
                "Settling PhaseEnd 1 2",
                "Idle PhaseEnd 1 2",
            ],
        );
    }

    #[test]
    fn mixed_clips_wheel_witness() {
        use WitnessStep::*;
        wheel_witness(
            "mixedClipsWheelTest",
            &[
                ToggleClips,
                Paint,
                Wheel(0.5),
                Paint,
                ReduceMotion,
                Paint,
                Paint,
            ],
            &[
                "Idle - 0 0",
                "Idle - 0 0",
                "Idle - 0 1",
                "WheelZooming PhaseBegin 0 1",
                "WheelZooming PhaseBegin 0 2",
                "Settling PhaseEnd 0 2",
                "Settling PhaseEnd 0 3",
                "Settling PhaseEnd 1 3",
            ],
        );
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(96))]

        #[test]
        fn layer_cache_matches_the_model(actions in proptest::collection::vec(action(), 1..30)) {
            let (mut size, mut dpi, mut fill) = (SIZES[0], DPIS[0], FILLS[0]);
            let mut s = scene(true, size, dpi, fill);
            let mut r = SceneRenderer::new(1, 1);
            // The model's `contentRev`, and the revision each content hash
            // was first seen at.
            let mut content_rev = 0u32;
            let mut rev_of: HashMap<u64, u32> = HashMap::new();
            let mut live = false;
            let mut mixed = false;
            let mut overlay_x = 0u32;
            for action in &actions {
                match *action {
                    Action::Paint => {
                        // Damage the canvas through its screen layer only.
                        overlay_x = (overlay_x + 7) % 60;
                        s.set_attr(OVERLAY, "layer-x", &overlay_x.to_string());
                        let (w, h) = ((size * dpi).ceil() as u16, (80.0 * dpi).ceil() as u16);
                        let before = r.layer_cache_stats();
                        r.render_damage_bgra(&mut s, w, h);
                        s.clear_damage();
                        let after = r.layer_cache_stats();
                        let d = r.layer_cache_decision(CANVAS).expect("canvas cached");
                        prop_assert_eq!(after.hits + after.misses, before.hits + before.misses + 1);
                        prop_assert_eq!(d.hit, after.hits == before.hits + 1);
                        prop_assert_eq!(d.live, live);
                        rev_of.entry(d.current.content_rev).or_insert(content_rev);
                        // invCacheValidity
                        if d.hit {
                            let k = d.cached.expect("a hit had a cache");
                            prop_assert_eq!(k.content_rev, d.current.content_rev);
                            prop_assert_eq!((k.width_px, k.height_px), (d.current.width_px, d.current.height_px));
                            prop_assert_eq!(k.dpi_bits, d.current.dpi_bits);
                            if live && !mixed {
                                prop_assert!(k.scale_x_bucket.abs_diff(d.current.scale_x_bucket) <= 2);
                                prop_assert!(k.scale_y_bucket.abs_diff(d.current.scale_y_bucket) <= 2);
                            } else {
                                prop_assert_eq!(k.scale_x_bucket, d.current.scale_x_bucket);
                                prop_assert_eq!(k.scale_y_bucket, d.current.scale_y_bucket);
                                prop_assert_eq!(d.composite, Some(CacheComposite::Exact));
                            }
                        }
                        if let Some(k) = d.cached {
                            let cached_rev = rev_of.get(&k.content_rev).copied();
                            prop_assert!(cached_rev.is_some_and(|c| c <= content_rev));
                        }
                        if !live || mixed {
                            let (_, _, bgra) = r.bgra_frame().expect("retained");
                            let mut plain = scene(false, size, dpi, fill);
                            if mixed {
                                plain.set_attr(BARS, "layer-clip", "15,10,60,50");
                            }
                            plain.set_attr(OVERLAY, "layer-x", &overlay_x.to_string());
                            let v = s.node(CANVAS).expect("canvas").live_viewport();
                            plain.set_attr(CANVAS, "canvas-viewport", &format!("{},{},{},{}", v.tx, v.ty, v.scale_x, v.scale_y));
                            prop_assert!(bgra == plain.render_bgra_premul(w, h).pixels.as_slice());
                        }
                    }
                    Action::Resize(si, di) => {
                        size = SIZES[usize::from(si)];
                        dpi = DPIS[usize::from(di)];
                        s.set_attr(CANVAS, "layout-w", &size.to_string());
                        s.layout(size, 80.0, dpi);
                    }
                    Action::ToggleClips => {
                        mixed = !mixed;
                        content_rev += 1;
                        s.set_attr(BARS, "layer-clip", if mixed { "15,10,60,50" } else { "" });
                    }
                    Action::Restyle(f) => {
                        let next = FILLS[usize::from(f)];
                        if next != fill {
                            fill = next;
                            content_rev += 1;
                            s.set_attr(BARS, "layer-fill", fill);
                        }
                    }
                    Action::Pan(x, y) => {
                        let phase = if live { ViewportPhase::Update } else { ViewportPhase::Begin };
                        gesture(&mut s, phase, Vec2::new(f64::from(x) * 1.5, f64::from(y)), 1.0);
                        if !live {
                            gesture(&mut s, ViewportPhase::Update, Vec2::new(f64::from(x), 0.0), 1.0);
                        }
                        live = true;
                    }
                    Action::Zoom(z) => {
                        if !live {
                            gesture(&mut s, ViewportPhase::Begin, Vec2::ZERO, 1.0);
                        }
                        gesture(&mut s, ViewportPhase::Update, Vec2::ZERO, 2f64.powf(f64::from(z) / 3.0));
                        live = true;
                    }
                    Action::End => {
                        if live {
                            gesture(&mut s, ViewportPhase::End, Vec2::ZERO, 1.0);
                            // A wire sync without a commit, twice, reconciles.
                            s.sync_completed();
                            s.sync_completed();
                        }
                        live = false;
                    }
                }
            }
        }
    }
}
