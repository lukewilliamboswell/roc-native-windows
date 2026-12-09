//! Scene-backed uncontrolled split pane projection (`spec-kind="split-pane"`)
//! for `FluentLayout.hosted_uncontrolled_split_pane` / `Ui.split_pane`.
//!
//! Projects two real wire child pane `NodeId`s separated by a synthetic 16 DIP
//! Fluent 2 splitter bar with a centred 4×24 DIP (or 24×4 DIP vertical) grip
//! pill, live `spec-kind="split-theme"` token colors, pointer drag with
//! capture/cancel, 8 DIP keyboard stepping + Home/End + Escape cancel, and
//! UIA `Splitter` (`RangeValue`) metadata and actions.
//!
//! Zero new Win32 imports: operates purely over `host_scene::Scene` and
//! `crate::wire::Tree`.

use std::collections::HashMap;

use host_scene::{Key as SceneKey, Modifiers, NodeId, NodeKind, PointerButton, Scene};

use crate::wire::{Key as WireKey, Kind as WireKind, Node as WireNode, Tree as WireTree};

use super::tokens::SceneTokens;

/// High-bit tag (bit 60, distinct from `host-a11y`'s bit 63 `TEXT_RUN_TAG`,
/// `choice.rs`'s bit 62 `SYNTH_CHOICE_TAG`, and `collections.rs`'s bit 61
/// `SYNTH_COLLECTION_TAG`) reserving deterministic `NodeId`s for projected
/// `split-pane` synthetic subnodes.
const SYNTH_SPLIT_TAG: u64 = 1 << 60;

/// Splitter bar thickness in DIPs (`FluentLayout.splitter_strip_dip`, `split-pane.md` §1).
pub(crate) const SPLITTER_BAR_DIP: f32 = 16.0;
/// Keyboard and UIA `RangeValue` increment in DIPs (`FluentLayout.splitter_step_dip`, `split-pane.md` §3).
pub(crate) const SPLITTER_STEP_DIP: f32 = 8.0;
/// Centred grip pill thickness in DIPs (`split-pane.md` §1).
const GRIP_THICK_DIP: f32 = 4.0;
/// Centred grip pill length in DIPs (`split-pane.md` §1).
const GRIP_LEN_DIP: f32 = 24.0;
/// Centred grip pill corner radius in DIPs (`split-pane.md` §1).
const GRIP_RADIUS_DIP: f32 = 2.0;
/// Disabled grip pill opacity (`FluentLayout.splitter_disabled_grip_opacity`, `split-pane.md` §2).
const DISABLED_GRIP_OPACITY: f32 = 0.45;
/// Fluent 2 brush transition duration in milliseconds (`FluentTokens.brush_transition_ms`).
const FILL_TRANSITION_MS: u32 = 83;

/// Default initial primary pane size in DIPs.
const DEFAULT_INITIAL_PRIMARY_DIP: f32 = 260.0;
/// Default minimum primary pane size in DIPs.
const DEFAULT_MIN_PRIMARY_DIP: f32 = 140.0;
/// Default minimum secondary pane size in DIPs.
const DEFAULT_MIN_SECONDARY_DIP: f32 = 180.0;
/// Default accessible name for the splitter thumb (`split-pane.md` §4).
const DEFAULT_A11Y_NAME: &str = "Splitter";

/// Synthetic slot constants under an owning split-pane `WireKey`.
const SLOT_BAR: u32 = 1;
const SLOT_INNER_RING: u32 = 2;
const SLOT_GRIP: u32 = 3;

/// Construct a deterministic synthetic `NodeId` for a projected `split-pane` subnode.
#[must_use]
pub(crate) const fn split_synth_id(owner_wire_key: WireKey, slot: u32) -> NodeId {
    NodeId(
        SYNTH_SPLIT_TAG
            | (((owner_wire_key as u64) & 0x0FFF_FFFF) << 24)
            | ((slot as u64) & 0x00FF_FFFF),
    )
}

/// Returns `true` if `id` is a synthetic projected `split-pane` node.
#[must_use]
pub(crate) const fn is_synth_split_node(id: NodeId) -> bool {
    (id.0 & SYNTH_SPLIT_TAG) != 0
}

/// Reverse lookup target for synthetic `split-pane` nodes in `SceneHost`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SplitTarget {
    Bar { owner: NodeId },
}

/// Split pane orientation (`split-orientation`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum SplitOrientation {
    /// Left / right panes separated by a vertical 16 DIP bar (`ew-resize`).
    #[default]
    Horizontal,
    /// Top / bottom panes separated by a horizontal 16 DIP bar (`ns-resize`).
    Vertical,
}

impl SplitOrientation {
    #[must_use]
    pub(crate) fn parse(attr: Option<&str>) -> Self {
        match attr.map(str::trim) {
            Some("vertical") => Self::Vertical,
            _ => Self::Horizontal,
        }
    }
}

/// Split pane height sizing mode (`split-height`).
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub(crate) enum SplitHeight {
    #[default]
    Fill,
    Natural,
    Fixed(f32),
}

impl SplitHeight {
    /// Parse `split-height` (`"fill"`, `"natural"`, `"fixed:<N>"`, or plain `"<N>"`
    /// emitted by `FluentLayout.roc`). Defaults to `Fill`.
    #[must_use]
    pub(crate) fn parse(attr: Option<&str>) -> Self {
        let Some(raw) = attr.map(str::trim) else {
            return Self::Fill;
        };
        match raw {
            "fill" => Self::Fill,
            "natural" => Self::Natural,
            _ => {
                let numeric = raw.strip_prefix("fixed:").unwrap_or(raw).trim();
                numeric
                    .parse::<f32>()
                    .ok()
                    .filter(|v| v.is_finite() && *v >= 0.0)
                    .map_or(Self::Fill, Self::Fixed)
            }
        }
    }
}

/// Visual state of the splitter bar (`split-pane.md` §2).
/// Precedence: `Disabled > Dragging > Pressed > Hover > Rest`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SplitterVisualState {
    Rest,
    Hover,
    Pressed,
    Dragging,
    Disabled,
}

/// Active pointer drag state for the splitter bar.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
enum DragState {
    #[default]
    Idle,
    Pressed {
        origin_dip: f32,
        start_primary_dip: f32,
        start_user_adjusted: bool,
    },
    Dragging {
        origin_dip: f32,
        start_primary_dip: f32,
        start_user_adjusted: bool,
    },
}

/// Resolved Fluent 2 splitter colors and motion preference read from a
/// `spec-kind="split-theme"` child when present, falling back to the outer
/// `prim-box` and Fluent 2 light defaults matching `FluentLayout.roc` /
/// `FluentTokens.default_light`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SplitPanePalette {
    pub(crate) rest: String,
    pub(crate) hover: String,
    pub(crate) pressed: String,
    pub(crate) dragging: String,
    pub(crate) disabled: String,
    pub(crate) grip: String,
    pub(crate) focus_outer: String,
    pub(crate) focus_inner: String,
    pub(crate) reduced_motion: bool,
}

impl Default for SplitPanePalette {
    fn default() -> Self {
        Self {
            rest: "#FFFFFF00".to_owned(),
            hover: "#0000000F".to_owned(),
            pressed: "#0000000F".to_owned(),
            dragging: "#00000018".to_owned(),
            disabled: "#FFFFFF00".to_owned(),
            grip: "#00000072".to_owned(),
            focus_outer: "#000000E4".to_owned(),
            focus_inner: "#FFFFFFB3".to_owned(),
            reduced_motion: false,
        }
    }
}

impl SplitPanePalette {
    /// Resolve palette attributes from `theme_node` (if present), falling back to
    /// `owner_node` and Fluent 2 light defaults.
    #[cfg_attr(not(test), allow(dead_code))]
    #[must_use]
    pub(crate) fn from_wire(owner_node: &WireNode, theme_node: Option<&WireNode>) -> Self {
        Self::from_wire_with_tokens(owner_node, theme_node, &SceneTokens::default_light()).0
    }

    /// Resolve palette attributes from `theme_node` and `owner_node`, falling
    /// back to `tokens.split_pane_palette()`. Returns `(palette, has_explicit_theme)`.
    #[must_use]
    pub(crate) fn from_wire_with_tokens(
        owner_node: &WireNode,
        theme_node: Option<&WireNode>,
        tokens: &SceneTokens,
    ) -> (Self, bool) {
        let defaults = tokens.split_pane_palette();
        let mut explicit = theme_node.is_some();
        let resolve = |raw: &str| -> String {
            if raw.starts_with('@')
                && let Some(hex) = tokens.resolve_color(raw)
            {
                return hex;
            }
            raw.to_owned()
        };
        let mut pick = |name: &str, fallback: &str| -> String {
            if let Some(v) = theme_node
                .and_then(|t| t.attr(name))
                .filter(|s| !s.is_empty())
            {
                explicit = true;
                return resolve(v);
            }
            if let Some(v) = owner_node.attr(name).filter(|s| !s.is_empty()) {
                explicit = true;
                return resolve(v);
            }
            fallback.to_owned()
        };

        let rm_default = if defaults.reduced_motion {
            "true"
        } else {
            "false"
        };
        let reduced_motion = pick("split-reduced-motion", rm_default) == "true";

        let palette = Self {
            rest: pick("split-rest", &defaults.rest),
            hover: pick("split-hover", &defaults.hover),
            pressed: pick("split-pressed", &defaults.pressed),
            dragging: pick("split-dragging", &defaults.dragging),
            disabled: pick("split-disabled", &defaults.disabled),
            grip: pick("split-grip", &defaults.grip),
            focus_outer: pick("split-focus-outer", &defaults.focus_outer),
            focus_inner: pick("split-focus-inner", &defaults.focus_inner),
            reduced_motion,
        };
        (palette, explicit)
    }
}

/// Retained state for one projected `spec-kind="split-pane"` widget inside `SceneHost`.
pub(crate) struct SplitPaneWidget {
    pub(crate) owner: NodeId,
    pub(crate) owner_wire_key: WireKey,
    pub(crate) orientation: SplitOrientation,
    pub(crate) height: SplitHeight,
    pub(crate) initial_primary_dip: f32,
    pub(crate) min_primary_dip: f32,
    pub(crate) min_secondary_dip: f32,
    pub(crate) primary_dip: f32,
    pub(crate) container_extent_dip: Option<f32>,
    pub(crate) user_adjusted: bool,
    pub(crate) disabled: bool,
    pub(crate) a11y_name: String,
    pub(crate) palette: SplitPanePalette,
    pub(crate) uses_host_tokens: bool,
    pub(crate) hovered: bool,
    pub(crate) focused: bool,
    drag: DragState,
    primary_node: Option<NodeId>,
    secondary_node: Option<NodeId>,
    synth_nodes: Vec<NodeId>,
    initialized: bool,
}

impl SplitPaneWidget {
    /// Create a new `SplitPaneWidget` owned by `owner_wire_key`.
    #[must_use]
    pub(crate) fn new(owner_wire_key: WireKey, palette: SplitPanePalette) -> Self {
        Self {
            owner: NodeId(owner_wire_key as u64),
            owner_wire_key,
            orientation: SplitOrientation::Horizontal,
            height: SplitHeight::Fill,
            initial_primary_dip: DEFAULT_INITIAL_PRIMARY_DIP,
            min_primary_dip: DEFAULT_MIN_PRIMARY_DIP,
            min_secondary_dip: DEFAULT_MIN_SECONDARY_DIP,
            primary_dip: DEFAULT_INITIAL_PRIMARY_DIP,
            container_extent_dip: None,
            user_adjusted: false,
            disabled: false,
            a11y_name: DEFAULT_A11Y_NAME.to_owned(),
            palette,
            uses_host_tokens: true,
            hovered: false,
            focused: false,
            drag: DragState::Idle,
            primary_node: None,
            secondary_node: None,
            synth_nodes: Vec::new(),
            initialized: false,
        }
    }

    /// Return the synthetic interactive splitter bar `NodeId` (focus / pointer / UIA target).
    #[must_use]
    pub(crate) const fn bar_node_id(&self) -> NodeId {
        split_synth_id(self.owner_wire_key, SLOT_BAR)
    }

    /// Return the synthetic inner focus ring `NodeId`.
    #[must_use]
    const fn inner_ring_node_id(&self) -> NodeId {
        split_synth_id(self.owner_wire_key, SLOT_INNER_RING)
    }

    /// Return the synthetic centred grip pill `NodeId`.
    #[must_use]
    pub(crate) const fn grip_node_id(&self) -> NodeId {
        split_synth_id(self.owner_wire_key, SLOT_GRIP)
    }

    /// Current visual state with precedence `Disabled > Dragging > Pressed > Hover > Rest`.
    #[must_use]
    pub(crate) const fn visual_state(&self) -> SplitterVisualState {
        if self.disabled {
            SplitterVisualState::Disabled
        } else {
            match self.drag {
                DragState::Dragging { .. } => SplitterVisualState::Dragging,
                DragState::Pressed { .. } => SplitterVisualState::Pressed,
                DragState::Idle => {
                    if self.hovered {
                        SplitterVisualState::Hover
                    } else {
                        SplitterVisualState::Rest
                    }
                }
            }
        }
    }

    /// Maximum primary pane size in DIPs when container extent has been measured:
    /// `(extent - 16.0 - min_secondary).max(min_primary)`.
    #[must_use]
    pub(crate) fn max_primary_dip(&self) -> Option<f32> {
        self.container_extent_dip.map(|extent| {
            (extent - SPLITTER_BAR_DIP - self.min_secondary_dip).max(self.min_primary_dip)
        })
    }

    /// Clamp `desired_dip` into `[min_primary, max_primary]` (or `[min_primary, +inf)`
    /// while container extent is unmeasured).
    #[must_use]
    pub(crate) fn clamp_primary(&self, desired_dip: f32) -> f32 {
        let low = self.min_primary_dip.max(0.0);
        let desired = if desired_dip.is_finite() {
            desired_dip
        } else {
            low
        };
        match self.max_primary_dip() {
            Some(high) => desired.clamp(low, high),
            None => desired.max(low),
        }
    }

    /// Current primary pane size in DIPs.
    #[must_use]
    pub(crate) fn primary_size(&self) -> f32 {
        self.primary_dip
    }

    /// Directly set the primary pane size in DIPs (clamped to current bounds),
    /// mark the split as user-adjusted, update the scene layout and UIA value,
    /// and return the resulting clamped size (used by the spec runner).
    pub(crate) fn set_primary_size(&mut self, dip: f32, scene: &mut Scene) -> f32 {
        let clamped = self.clamp_primary(dip);
        self.primary_dip = clamped;
        self.user_adjusted = true;
        self.apply_pane_sizes(scene);
        self.sync_bar_a11y_values(scene);
        clamped
    }

    /// Reconcile wire attributes, optional `spec-kind="split-theme"` child, and
    /// the two real wire child pane `NodeId`s into `scene` and `targets`.
    #[allow(dead_code)]
    pub(crate) fn sync_from_wire(
        &mut self,
        tree: &WireTree,
        primary: Option<NodeId>,
        secondary: Option<NodeId>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, SplitTarget>,
    ) {
        self.sync_from_wire_with_tokens(
            tree,
            primary,
            secondary,
            scene,
            targets,
            &SceneTokens::default_light(),
        );
    }

    /// Reconcile wire attributes using `tokens` whenever no explicit
    /// `split-theme` carrier or `split-*` overrides are present.
    pub(crate) fn sync_from_wire_with_tokens(
        &mut self,
        tree: &WireTree,
        primary: Option<NodeId>,
        secondary: Option<NodeId>,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, SplitTarget>,
        tokens: &SceneTokens,
    ) {
        let owner_node = tree.node(self.owner_wire_key);
        let theme_node = find_split_theme_node(tree, self.owner_wire_key, primary, secondary);
        let (palette, explicit_theme) =
            SplitPanePalette::from_wire_with_tokens(owner_node, theme_node, tokens);
        self.uses_host_tokens = !explicit_theme;

        let orientation = SplitOrientation::parse(owner_node.attr("split-orientation"));
        let height = SplitHeight::parse(owner_node.attr("split-height"));
        let initial_primary_dip = parse_non_negative_f32(owner_node.attr("split-initial-primary"))
            .unwrap_or(DEFAULT_INITIAL_PRIMARY_DIP);
        let min_primary_dip = parse_non_negative_f32(owner_node.attr("split-min-primary"))
            .unwrap_or(DEFAULT_MIN_PRIMARY_DIP);
        let min_secondary_dip = parse_non_negative_f32(owner_node.attr("split-min-secondary"))
            .unwrap_or(DEFAULT_MIN_SECONDARY_DIP);
        let disabled = owner_node.attr("a11y-disabled") == Some("true")
            || owner_node.attr("enabled") == Some("false");
        let a11y_name = owner_node
            .attr("a11y-name")
            .or_else(|| owner_node.attr("label"))
            .filter(|s| !s.is_empty())
            .unwrap_or(DEFAULT_A11Y_NAME)
            .to_owned();

        let orientation_changed = self.initialized && self.orientation != orientation;
        self.orientation = orientation;
        self.height = height;
        self.min_primary_dip = min_primary_dip;
        self.min_secondary_dip = min_secondary_dip;
        self.disabled = disabled;
        self.a11y_name = a11y_name;
        self.palette = palette;
        self.primary_node = primary;
        self.secondary_node = secondary;

        if disabled {
            self.drag = DragState::Idle;
        }

        if !self.initialized || orientation_changed {
            self.initial_primary_dip = initial_primary_dip;
            self.primary_dip = self.clamp_primary(initial_primary_dip);
            if orientation_changed {
                self.user_adjusted = false;
                self.drag = DragState::Idle;
            }
        } else if !self.user_adjusted {
            self.initial_primary_dip = initial_primary_dip;
            self.primary_dip = self.clamp_primary(initial_primary_dip);
        } else {
            self.initial_primary_dip = initial_primary_dip;
            self.primary_dip = self.clamp_primary(self.primary_dip);
        }

        self.project_scene(scene, targets);
        self.initialized = true;
    }

    /// Re-apply host `SceneTokens` onto this `SplitPaneWidget` when no explicit
    /// wire theme overrides are active.
    pub(crate) fn apply_host_tokens(&mut self, tokens: &SceneTokens, scene: &mut Scene) -> bool {
        if !self.uses_host_tokens {
            return false;
        }
        let next = tokens.split_pane_palette();
        if self.palette == next {
            return false;
        }
        self.palette = next;
        self.refresh_bar_visual(scene);
        true
    }

    /// Record the container's measured main-axis extent in DIPs and clamp
    /// `primary_dip` into `[min_primary, (extent - 16.0 - min_secondary).max(min_primary)]`.
    pub(crate) fn update_container_extent(&mut self, extent_dip: f32, scene: &mut Scene) {
        if !extent_dip.is_finite() || extent_dip <= 0.0 {
            return;
        }
        self.container_extent_dip = Some(extent_dip);
        self.primary_dip = self.clamp_primary(self.primary_dip);
        self.apply_pane_sizes(scene);
        self.sync_bar_a11y_values(scene);
    }

    /// Begin a primary-button pointer press on the splitter bar.
    pub(crate) fn handle_pointer_down(
        &mut self,
        x_dip: f32,
        y_dip: f32,
        button: PointerButton,
        scene: &mut Scene,
    ) -> bool {
        if self.disabled || button != PointerButton::Primary {
            return false;
        }
        let origin_dip = self.axis_coord(x_dip, y_dip);
        if !origin_dip.is_finite() {
            return false;
        }
        self.drag = DragState::Pressed {
            origin_dip,
            start_primary_dip: self.primary_dip,
            start_user_adjusted: self.user_adjusted,
        };
        self.refresh_bar_visual(scene);
        true
    }

    /// Update the primary pane size while dragging the splitter bar.
    /// Movement snaps to whole DIPs truncated toward zero (`split-pane.md` §3).
    pub(crate) fn handle_pointer_move(
        &mut self,
        x_dip: f32,
        y_dip: f32,
        scene: &mut Scene,
    ) -> bool {
        if self.disabled {
            return false;
        }
        let (origin_dip, start_primary_dip, start_user_adjusted, was_pressed) = match self.drag {
            DragState::Idle => return false,
            DragState::Pressed {
                origin_dip,
                start_primary_dip,
                start_user_adjusted,
            } => (origin_dip, start_primary_dip, start_user_adjusted, true),
            DragState::Dragging {
                origin_dip,
                start_primary_dip,
                start_user_adjusted,
            } => (origin_dip, start_primary_dip, start_user_adjusted, false),
        };

        let current = self.axis_coord(x_dip, y_dip);
        if !current.is_finite() {
            return false;
        }
        let raw_delta = current - origin_dip;
        let mut changed = false;

        if was_pressed && raw_delta.abs() > 0.0 {
            self.drag = DragState::Dragging {
                origin_dip,
                start_primary_dip,
                start_user_adjusted,
            };
            self.refresh_bar_visual(scene);
            changed = true;
        }

        let snapped_delta = raw_delta.trunc();
        let next = self.clamp_primary(start_primary_dip + snapped_delta);
        if (next - self.primary_dip).abs() > f32::EPSILON {
            self.primary_dip = next;
            self.user_adjusted = true;
            self.apply_pane_sizes(scene);
            self.sync_bar_a11y_values(scene);
            changed = true;
        }
        changed
    }

    /// Commit an active pointer drag when the primary button is released.
    pub(crate) fn handle_pointer_up(&mut self, button: PointerButton, scene: &mut Scene) -> bool {
        if button != PointerButton::Primary || matches!(self.drag, DragState::Idle) {
            return false;
        }
        self.drag = DragState::Idle;
        self.refresh_bar_visual(scene);
        true
    }

    /// Cancel an active pointer drag and restore the primary size from before the drag.
    pub(crate) fn handle_pointer_cancel(&mut self, scene: &mut Scene) -> bool {
        let (start_primary_dip, start_user_adjusted) = match self.drag {
            DragState::Idle => return false,
            DragState::Pressed {
                start_primary_dip,
                start_user_adjusted,
                ..
            }
            | DragState::Dragging {
                start_primary_dip,
                start_user_adjusted,
                ..
            } => (start_primary_dip, start_user_adjusted),
        };
        self.drag = DragState::Idle;
        self.primary_dip = self.clamp_primary(start_primary_dip);
        self.user_adjusted = start_user_adjusted;
        self.apply_pane_sizes(scene);
        self.sync_bar_a11y_values(scene);
        self.refresh_bar_visual(scene);
        true
    }

    /// Update splitter hover visual state.
    pub(crate) fn handle_hover_change(&mut self, hovered: bool, scene: &mut Scene) -> bool {
        if self.hovered == hovered {
            return false;
        }
        self.hovered = hovered;
        self.refresh_bar_visual(scene);
        true
    }

    /// Update splitter keyboard focus visual state (2px outer + 1px inner focus ring).
    pub(crate) fn handle_focus_change(&mut self, focused: bool, scene: &mut Scene) -> bool {
        if self.focused == focused {
            return false;
        }
        self.focused = focused;
        self.refresh_bar_visual(scene);
        true
    }

    /// Handle keyboard input on the focused splitter bar:
    /// - `Escape` while dragging cancels the drag and restores the pre-drag size.
    /// - `ArrowLeft` / `ArrowRight` (Horizontal) or `ArrowUp` / `ArrowDown` (Vertical)
    ///   step by ±8 DIP (Shift/Ctrl add no larger step; Alt/Meta chords are ignored).
    /// - `Home` jumps to `min_primary`, `End` jumps to `max_primary` (when extent is known).
    pub(crate) fn handle_key_down(
        &mut self,
        key: &SceneKey,
        mods: Modifiers,
        scene: &mut Scene,
    ) -> bool {
        if !matches!(self.drag, DragState::Idle) {
            if matches!(key, SceneKey::Escape) {
                return self.handle_pointer_cancel(scene);
            }
            return false;
        }
        if self.disabled || mods.alt || mods.meta {
            return false;
        }

        let target = match (self.orientation, key) {
            (SplitOrientation::Horizontal, SceneKey::ArrowLeft)
            | (SplitOrientation::Vertical, SceneKey::ArrowUp) => {
                self.primary_dip - SPLITTER_STEP_DIP
            }
            (SplitOrientation::Horizontal, SceneKey::ArrowRight)
            | (SplitOrientation::Vertical, SceneKey::ArrowDown) => {
                self.primary_dip + SPLITTER_STEP_DIP
            }
            (_, SceneKey::Home) => self.min_primary_dip,
            (_, SceneKey::End) => match self.max_primary_dip() {
                Some(max) => max,
                None => return false,
            },
            _ => return false,
        };

        let next = self.clamp_primary(target);
        if (next - self.primary_dip).abs() > f32::EPSILON {
            self.primary_dip = next;
            self.user_adjusted = true;
            self.apply_pane_sizes(scene);
            self.sync_bar_a11y_values(scene);
        }
        true
    }

    /// Handle UIA `RangeValue` actions (`increment`, `decrement`, `set-value:<f64>`).
    pub(crate) fn handle_a11y_action(&mut self, payload: &str, scene: &mut Scene) -> bool {
        if self.disabled {
            return false;
        }
        let trimmed = payload.trim();
        let target = if trimmed == "increment" {
            self.primary_dip + SPLITTER_STEP_DIP
        } else if trimmed == "decrement" {
            self.primary_dip - SPLITTER_STEP_DIP
        } else if let Some(raw) = trimmed.strip_prefix("set-value:") {
            let Ok(v) = raw.trim().parse::<f64>() else {
                return false;
            };
            if !v.is_finite() {
                return false;
            }
            v as f32
        } else {
            return false;
        };

        let next = self.clamp_primary(target);
        if (next - self.primary_dip).abs() > f32::EPSILON {
            self.primary_dip = next;
            self.user_adjusted = true;
            self.apply_pane_sizes(scene);
            self.sync_bar_a11y_values(scene);
        }
        true
    }

    /// Remove all synthetic splitter nodes from `scene` and `targets`.
    /// Real wire nodes (`owner`, `primary`, `secondary`) remain owned by `SceneHost`.
    pub(crate) fn remove_from_scene(
        &mut self,
        scene: &mut Scene,
        targets: &mut HashMap<NodeId, SplitTarget>,
    ) {
        for id in self.synth_nodes.drain(..) {
            targets.remove(&id);
            scene.remove_node(id);
        }
        self.primary_node = None;
        self.secondary_node = None;
        self.drag = DragState::Idle;
        self.initialized = false;
    }

    #[inline]
    const fn axis_coord(&self, x_dip: f32, y_dip: f32) -> f32 {
        match self.orientation {
            SplitOrientation::Horizontal => x_dip,
            SplitOrientation::Vertical => y_dip,
        }
    }

    fn project_scene(&mut self, scene: &mut Scene, targets: &mut HashMap<NodeId, SplitTarget>) {
        let owner = self.owner;
        let bar_id = self.bar_node_id();
        let inner_ring_id = self.inner_ring_node_id();
        let grip_id = self.grip_node_id();

        // Configure owner split container layout (`FluentLayout.split_container_layout`).
        scene.set_attr(
            owner,
            "layout-dir",
            match self.orientation {
                SplitOrientation::Horizontal => "row",
                SplitOrientation::Vertical => "column",
            },
        );
        scene.set_attr(owner, "layout-align", "stretch");
        scene.set_attr(owner, "layout-fill-w", "true");
        scene.set_attr(owner, "layout-min-w", "0");
        scene.set_attr(owner, "layout-min-h", "0");
        scene.set_attr(owner, "clip", "true");
        match self.height {
            SplitHeight::Fill => {
                scene.set_attr(owner, "layout-grow", "1");
                scene.set_attr(owner, "layout-h", "auto");
            }
            SplitHeight::Natural => {
                scene.set_attr(owner, "layout-grow", "0");
                scene.set_attr(owner, "layout-h", "auto");
            }
            SplitHeight::Fixed(h) => {
                scene.set_attr(owner, "layout-grow", "0");
                scene.set_attr(owner, "layout-h", &format_dip(h));
            }
        }

        // Create / ensure synthetic nodes: Bar -> InnerRing -> Grip.
        ensure_node(scene, bar_id, NodeKind::Box);
        ensure_node(scene, inner_ring_id, NodeKind::Box);
        ensure_node(scene, grip_id, NodeKind::Box);

        // Bar geometry (16 DIP thick along the split axis, full cross-axis stretch).
        let bar_thickness = format_dip(SPLITTER_BAR_DIP);
        scene.set_attr(bar_id, "layout-dir", "column");
        scene.set_attr(bar_id, "layout-align", "stretch");
        scene.set_attr(bar_id, "layout-grow", "0");
        scene.set_attr(bar_id, "layout-shrink", "0");
        match self.orientation {
            SplitOrientation::Horizontal => {
                scene.set_attr(bar_id, "layout-w", &bar_thickness);
                scene.set_attr(bar_id, "layout-min-w", &bar_thickness);
                scene.set_attr(bar_id, "layout-h", "auto");
                scene.set_attr(bar_id, "layout-min-h", "0");
            }
            SplitOrientation::Vertical => {
                scene.set_attr(bar_id, "layout-h", &bar_thickness);
                scene.set_attr(bar_id, "layout-min-h", &bar_thickness);
                scene.set_attr(bar_id, "layout-w", "auto");
                scene.set_attr(bar_id, "layout-min-w", "0");
            }
        }

        // Inner focus ring container: stretches inside bar and centres the grip pill.
        scene.set_attr(inner_ring_id, "layout-dir", "column");
        scene.set_attr(inner_ring_id, "layout-align", "center");
        scene.set_attr(inner_ring_id, "layout-justify", "center");
        scene.set_attr(inner_ring_id, "layout-grow", "1");
        scene.set_attr(inner_ring_id, "pick", "none");
        scene.set_attr(inner_ring_id, "a11y-hidden", "true");

        // Centred grip pill: 4×24 DIP (Horizontal) or 24×4 DIP (Vertical), radius 2.
        let thick = format_dip(GRIP_THICK_DIP);
        let len = format_dip(GRIP_LEN_DIP);
        match self.orientation {
            SplitOrientation::Horizontal => {
                scene.set_attr(grip_id, "layout-w", &thick);
                scene.set_attr(grip_id, "layout-h", &len);
            }
            SplitOrientation::Vertical => {
                scene.set_attr(grip_id, "layout-w", &len);
                scene.set_attr(grip_id, "layout-h", &thick);
            }
        }
        scene.set_attr(grip_id, "layout-shrink", "0");
        scene.set_attr(grip_id, "radius", &format_dip(GRIP_RADIUS_DIP));
        scene.set_attr(grip_id, "pick", "none");
        scene.set_attr(grip_id, "a11y-hidden", "true");

        scene.set_children(inner_ring_id, &[grip_id]);
        scene.set_children(bar_id, &[inner_ring_id]);

        // Mount [primary, bar, secondary] under owner.
        let mut children = Vec::with_capacity(3);
        if let Some(p) = self.primary_node {
            children.push(p);
        }
        children.push(bar_id);
        if let Some(s) = self.secondary_node {
            children.push(s);
        }
        scene.set_children(owner, &children);

        // Register reverse lookup target and track synthetic nodes for cleanup.
        targets.insert(bar_id, SplitTarget::Bar { owner });
        self.synth_nodes.clear();
        self.synth_nodes
            .extend_from_slice(&[bar_id, inner_ring_id, grip_id]);

        // Apply pane sizing, bar visuals, and UIA properties.
        self.apply_pane_sizes(scene);
        self.refresh_bar_visual(scene);
        self.sync_bar_a11y_values(scene);
    }

    fn apply_pane_sizes(&self, scene: &mut Scene) {
        let primary_str = format_dip(self.primary_dip);
        let min_primary_str = format_dip(self.min_primary_dip);
        let min_secondary_str = format_dip(self.min_secondary_dip);

        if let Some(p) = self.primary_node {
            scene.set_attr(p, "layout-grow", "0");
            scene.set_attr(p, "layout-shrink", "0");
            scene.set_attr(p, "clip", "true");
            match self.orientation {
                SplitOrientation::Horizontal => {
                    scene.set_attr(p, "layout-w", &primary_str);
                    scene.set_attr(p, "layout-min-w", &min_primary_str);
                    scene.set_attr(p, "layout-h", "auto");
                    scene.set_attr(p, "layout-min-h", "0");
                }
                SplitOrientation::Vertical => {
                    scene.set_attr(p, "layout-h", &primary_str);
                    scene.set_attr(p, "layout-min-h", &min_primary_str);
                    scene.set_attr(p, "layout-w", "auto");
                    scene.set_attr(p, "layout-min-w", "0");
                }
            }
        }

        if let Some(s) = self.secondary_node {
            scene.set_attr(s, "layout-grow", "1");
            scene.set_attr(s, "layout-shrink", "1");
            scene.set_attr(s, "clip", "true");
            match self.orientation {
                SplitOrientation::Horizontal => {
                    scene.set_attr(s, "layout-w", "0");
                    scene.set_attr(s, "layout-min-w", &min_secondary_str);
                    scene.set_attr(s, "layout-h", "auto");
                    scene.set_attr(s, "layout-min-h", "0");
                }
                SplitOrientation::Vertical => {
                    scene.set_attr(s, "layout-h", "0");
                    scene.set_attr(s, "layout-min-h", &min_secondary_str);
                    scene.set_attr(s, "layout-w", "auto");
                    scene.set_attr(s, "layout-min-w", "0");
                }
            }
        }
    }

    fn refresh_bar_visual(&self, scene: &mut Scene) {
        let bar_id = self.bar_node_id();
        let inner_ring_id = self.inner_ring_node_id();
        let grip_id = self.grip_node_id();

        let bar_fill = match self.visual_state() {
            SplitterVisualState::Rest => self.palette.rest.as_str(),
            SplitterVisualState::Hover => self.palette.hover.as_str(),
            SplitterVisualState::Pressed => self.palette.pressed.as_str(),
            SplitterVisualState::Dragging => self.palette.dragging.as_str(),
            SplitterVisualState::Disabled => self.palette.disabled.as_str(),
        };
        let transition = if self.palette.reduced_motion {
            String::new()
        } else {
            format!("fill:{FILL_TRANSITION_MS}:ease-out")
        };
        scene.set_attr(bar_id, "transition", &transition);
        scene.set_attr(bar_id, "fill", bar_fill);

        let cursor = if self.disabled {
            "default"
        } else {
            match self.orientation {
                SplitOrientation::Horizontal => "ew-resize",
                SplitOrientation::Vertical => "ns-resize",
            }
        };
        scene.set_attr(bar_id, "cursor", cursor);
        scene.set_attr(
            bar_id,
            "focusable",
            if self.disabled { "false" } else { "true" },
        );
        scene.set_attr(
            bar_id,
            "capture-pointer",
            if self.disabled { "none" } else { "on-press" },
        );

        let show_focus = self.focused && !self.disabled;
        if show_focus {
            scene.set_attr(bar_id, "border-width", "2");
            scene.set_attr(bar_id, "border-color", &self.palette.focus_outer);
            scene.set_attr(inner_ring_id, "border-width", "1");
            scene.set_attr(inner_ring_id, "border-color", &self.palette.focus_inner);
        } else {
            scene.set_attr(bar_id, "border-width", "0");
            scene.set_attr(bar_id, "border-color", "");
            scene.set_attr(inner_ring_id, "border-width", "0");
            scene.set_attr(inner_ring_id, "border-color", "");
        }

        scene.set_attr(grip_id, "fill", &self.palette.grip);
        let grip_opacity = if self.disabled {
            format!("{DISABLED_GRIP_OPACITY}")
        } else {
            "1".to_owned()
        };
        scene.set_attr(grip_id, "opacity", &grip_opacity);
    }

    fn sync_bar_a11y_values(&self, scene: &mut Scene) {
        let bar_id = self.bar_node_id();
        scene.set_attr(bar_id, "a11y-role", "splitter");
        scene.set_attr(bar_id, "a11y-name", &self.a11y_name);
        scene.set_attr(
            bar_id,
            "a11y-disabled",
            if self.disabled { "true" } else { "false" },
        );
        scene.set_attr(
            bar_id,
            "a11y-actions",
            if self.disabled {
                ""
            } else {
                "focus,increment,decrement,set-value"
            },
        );
        scene.set_attr(bar_id, "a11y-value-min", &format_dip(self.min_primary_dip));
        let max_str = self.max_primary_dip().map(format_dip).unwrap_or_default();
        scene.set_attr(bar_id, "a11y-value-max", &max_str);
        scene.set_attr(bar_id, "a11y-value-now", &format_dip(self.primary_dip));
        scene.set_attr(bar_id, "a11y-value-step", &format_dip(SPLITTER_STEP_DIP));
    }
}

/// Search `owner`'s children (skipping the two real pane subtrees, descending
/// through empty-tag fragments) for a `spec-kind="split-theme"` node.
fn find_split_theme_node(
    tree: &WireTree,
    owner: WireKey,
    primary: Option<NodeId>,
    secondary: Option<NodeId>,
) -> Option<&WireNode> {
    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child_id = NodeId(child_key as u64);
        if primary == Some(child_id) || secondary == Some(child_id) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some("split-theme") => {
                return Some(child);
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            WireKind::Element(_) => {}
            _ => {
                stack.extend(child.children.iter().rev().copied());
            }
        }
    }
    None
}

fn ensure_node(scene: &mut Scene, id: NodeId, kind: NodeKind) {
    if scene.node(id).is_none_or(|n| n.kind != kind) {
        scene.create_node(id, kind);
    }
}

fn parse_non_negative_f32(raw: Option<&str>) -> Option<f32> {
    raw?.trim()
        .parse::<f32>()
        .ok()
        .filter(|v| v.is_finite() && *v >= 0.0)
}

fn format_dip(value: f32) -> String {
    let rounded = value.round();
    if (value - rounded).abs() < 1e-4 {
        format!("{}", rounded as i64)
    } else {
        format!("{value}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::wire_builder::Commands;
    use host_scene::{A11yRole, CapturePolicy, CursorKind, parse_color};

    const OWNER_WIRE_ID: u32 = 1;
    const THEME_WIRE_ID: u32 = 2;
    const PRIMARY_WIRE_ID: u32 = 3;
    const SECONDARY_WIRE_ID: u32 = 4;

    struct SplitHarness {
        tree: WireTree,
        scene: Scene,
        widget: SplitPaneWidget,
        targets: HashMap<NodeId, SplitTarget>,
        owner_id: NodeId,
        primary_id: NodeId,
        secondary_id: NodeId,
    }

    impl SplitHarness {
        fn new(
            orientation: &str,
            initial: &str,
            min_primary: &str,
            min_secondary: &str,
            height: &str,
            theme_attrs: &[(&str, &str)],
        ) -> Self {
            let mut tree = WireTree::new();
            let mut c = Commands::new();
            c.element(OWNER_WIRE_ID, 0, 0, "prim-box")
                .attr(OWNER_WIRE_ID, "spec-kind", Some("split-pane"))
                .attr(OWNER_WIRE_ID, "split-orientation", Some(orientation))
                .attr(OWNER_WIRE_ID, "split-initial-primary", Some(initial))
                .attr(OWNER_WIRE_ID, "split-min-primary", Some(min_primary))
                .attr(OWNER_WIRE_ID, "split-min-secondary", Some(min_secondary))
                .attr(OWNER_WIRE_ID, "split-height", Some(height));
            if !theme_attrs.is_empty() {
                c.element(THEME_WIRE_ID, OWNER_WIRE_ID, 0, "prim-box").attr(
                    THEME_WIRE_ID,
                    "spec-kind",
                    Some("split-theme"),
                );
                for &(k, v) in theme_attrs {
                    c.attr(THEME_WIRE_ID, k, Some(v));
                }
            }
            c.element(PRIMARY_WIRE_ID, OWNER_WIRE_ID, 0, "prim-box")
                .element(SECONDARY_WIRE_ID, OWNER_WIRE_ID, 0, "prim-box");
            c.apply(&mut tree).unwrap();

            let owner_key = tree.key(OWNER_WIRE_ID).unwrap();
            let primary_key = tree.key(PRIMARY_WIRE_ID).unwrap();
            let secondary_key = tree.key(SECONDARY_WIRE_ID).unwrap();

            let owner_id = NodeId(owner_key as u64);
            let primary_id = NodeId(primary_key as u64);
            let secondary_id = NodeId(secondary_key as u64);

            let mut scene = Scene::new();
            scene.create_node(owner_id, NodeKind::Box);
            scene.create_node(primary_id, NodeKind::Box);
            scene.create_node(secondary_id, NodeKind::Box);
            scene.set_root(Some(owner_id));

            let mut widget = SplitPaneWidget::new(owner_key, SplitPanePalette::default());
            let mut targets = HashMap::new();
            widget.sync_from_wire(
                &tree,
                Some(primary_id),
                Some(secondary_id),
                &mut scene,
                &mut targets,
            );
            Self {
                tree,
                scene,
                widget,
                targets,
                owner_id,
                primary_id,
                secondary_id,
            }
        }

        fn layout(&mut self, w: f32, h: f32) {
            self.scene
                .set_attr(self.owner_id, "layout-w", &format_dip(w));
            self.scene
                .set_attr(self.owner_id, "layout-h", &format_dip(h));
            let extent = match self.widget.orientation {
                SplitOrientation::Horizontal => w,
                SplitOrientation::Vertical => h,
            };
            self.widget.update_container_extent(extent, &mut self.scene);
            self.scene.layout(w, h, 1.0);
        }

        fn bar_node(&self) -> &host_scene::SceneNode {
            self.scene.node(self.widget.bar_node_id()).unwrap()
        }

        fn grip_node(&self) -> &host_scene::SceneNode {
            self.scene.node(self.widget.grip_node_id()).unwrap()
        }
    }

    #[test]
    fn synth_tag_is_distinct_from_choice_collection_and_text_run_tags() {
        let bar = split_synth_id(42, SLOT_BAR);
        assert!(is_synth_split_node(bar));
        assert!(!is_synth_split_node(NodeId(42)));
        assert!(!crate::scene::choice::is_synth_choice_node(bar));
        assert!(!crate::scene::collections::is_synth_collection_node(bar));
        assert_eq!(bar.0 & (1 << 63), 0);
        assert_eq!(bar.0 & (1 << 62), 0);
        assert_eq!(bar.0 & (1 << 61), 0);
        assert_ne!(bar.0 & (1 << 60), 0);
    }

    #[test]
    fn height_mode_parses_fill_natural_fixed_and_plain_numeric() {
        assert_eq!(SplitHeight::parse(None), SplitHeight::Fill);
        assert_eq!(SplitHeight::parse(Some("fill")), SplitHeight::Fill);
        assert_eq!(SplitHeight::parse(Some("natural")), SplitHeight::Natural);
        assert_eq!(
            SplitHeight::parse(Some("fixed:320")),
            SplitHeight::Fixed(320.0)
        );
        assert_eq!(SplitHeight::parse(Some("400")), SplitHeight::Fixed(400.0));
        assert_eq!(SplitHeight::parse(Some("bogus")), SplitHeight::Fill);
    }

    #[test]
    fn horizontal_and_vertical_layout_bar_grip_and_min_clamping() {
        // Horizontal: 600×400 container, initial 260, min_primary 140, min_secondary 180.
        let mut h = SplitHarness::new("horizontal", "260", "140", "180", "fill", &[]);
        h.layout(600.0, 400.0);

        let primary_rect = h.scene.node(h.primary_id).unwrap().abs_rect;
        let bar_rect = h.bar_node().abs_rect;
        let grip_rect = h.grip_node().abs_rect;
        let secondary_rect = h.scene.node(h.secondary_id).unwrap().abs_rect;

        assert_eq!(primary_rect.width(), 260.0);
        assert_eq!(primary_rect.height(), 400.0);
        assert_eq!(bar_rect.x0, 260.0);
        assert_eq!(bar_rect.width(), 16.0);
        assert_eq!(bar_rect.height(), 400.0);
        assert_eq!(grip_rect.width(), 4.0);
        assert_eq!(grip_rect.height(), 24.0);
        assert_eq!(grip_rect.x0, 266.0);
        assert_eq!(grip_rect.y0, 188.0);
        assert_eq!(h.grip_node().paint_props.radius, 2.0);
        assert_eq!(secondary_rect.x0, 276.0);
        assert_eq!(secondary_rect.width(), 324.0);

        // Verify interactive & UIA attributes on bar.
        let bar = h.bar_node();
        assert_eq!(bar.paint_props.cursor, CursorKind::EwResize);
        assert!(bar.input_props.focusable);
        assert_eq!(bar.input_props.capture_pointer, CapturePolicy::OnPress);
        assert_eq!(bar.a11y.role, Some(A11yRole::Splitter));
        assert_eq!(bar.a11y.value_min, Some(140.0));
        assert_eq!(bar.a11y.value_max, Some(404.0)); // 600 - 16 - 180
        assert_eq!(bar.a11y.value_now, Some(260.0));
        assert_eq!(bar.a11y.value_step, Some(8.0));
        assert!(bar.a11y.actions.focus);
        assert!(bar.a11y.actions.increment);
        assert!(bar.a11y.actions.decrement);
        assert!(bar.a11y.actions.set_value);
        assert_eq!(
            h.targets.get(&h.widget.bar_node_id()),
            Some(&SplitTarget::Bar { owner: h.owner_id })
        );

        // Shrinking container clamps primary into [140, (extent - 16 - 180).max(140)].
        h.widget.update_container_extent(380.0, &mut h.scene);
        assert_eq!(h.widget.primary_size(), 184.0); // 380 - 16 - 180
        assert_eq!(h.bar_node().a11y.value_max, Some(184.0));
        assert_eq!(h.bar_node().a11y.value_now, Some(184.0));

        // Container smaller than min_primary + 16 + min_secondary keeps min_primary.
        h.widget.update_container_extent(240.0, &mut h.scene);
        assert_eq!(h.widget.primary_size(), 140.0);
        assert_eq!(h.bar_node().a11y.value_max, Some(140.0));
        assert_eq!(h.bar_node().a11y.value_now, Some(140.0));

        // Vertical: 500×400 container, initial 150, min_primary 100, min_secondary 120.
        let mut v = SplitHarness::new("vertical", "150", "100", "120", "fixed:400", &[]);
        v.layout(500.0, 400.0);

        let v_primary = v.scene.node(v.primary_id).unwrap().abs_rect;
        let v_bar = v.bar_node().abs_rect;
        let v_grip = v.grip_node().abs_rect;
        let v_secondary = v.scene.node(v.secondary_id).unwrap().abs_rect;

        assert_eq!(v_primary.height(), 150.0);
        assert_eq!(v_primary.width(), 500.0);
        assert_eq!(v_bar.y0, 150.0);
        assert_eq!(v_bar.height(), 16.0);
        assert_eq!(v_bar.width(), 500.0);
        assert_eq!(v_grip.width(), 24.0);
        assert_eq!(v_grip.height(), 4.0);
        assert_eq!(v_grip.x0, 238.0);
        assert_eq!(v_grip.y0, 156.0);
        assert_eq!(v_secondary.y0, 166.0);
        assert_eq!(v_secondary.height(), 234.0);
        assert_eq!(v.bar_node().paint_props.cursor, CursorKind::NsResize);
        assert_eq!(v.bar_node().a11y.value_max, Some(264.0)); // 400 - 16 - 120
    }

    #[test]
    fn pointer_drag_updates_primary_clamps_and_cancel_restores_start_size() {
        let mut h = SplitHarness::new("horizontal", "260", "140", "180", "fill", &[]);
        h.layout(600.0, 400.0); // max = 404

        // Non-primary button is ignored.
        assert!(!h.widget.handle_pointer_down(
            268.0,
            200.0,
            PointerButton::Secondary,
            &mut h.scene
        ));
        assert_eq!(h.widget.visual_state(), SplitterVisualState::Rest);

        // Press enters Pressed state.
        assert!(
            h.widget
                .handle_pointer_down(268.0, 200.0, PointerButton::Primary, &mut h.scene)
        );
        assert_eq!(h.widget.visual_state(), SplitterVisualState::Pressed);

        // Move by +42.8 DIP -> truncated toward zero to +42 -> 302 DIP, Dragging state.
        assert!(h.widget.handle_pointer_move(310.8, 215.0, &mut h.scene));
        assert_eq!(h.widget.visual_state(), SplitterVisualState::Dragging);
        assert_eq!(h.widget.primary_size(), 302.0);
        assert_eq!(h.bar_node().a11y.value_now, Some(302.0));
        h.scene.layout(600.0, 400.0, 1.0);
        assert_eq!(h.scene.node(h.primary_id).unwrap().abs_rect.width(), 302.0);

        // Over-dragging right clamps at max_primary (404).
        assert!(h.widget.handle_pointer_move(900.0, 200.0, &mut h.scene));
        assert_eq!(h.widget.primary_size(), 404.0);
        assert_eq!(h.bar_node().a11y.value_now, Some(404.0));

        // Over-dragging left clamps at min_primary (140).
        assert!(h.widget.handle_pointer_move(10.0, 200.0, &mut h.scene));
        assert_eq!(h.widget.primary_size(), 140.0);
        assert_eq!(h.bar_node().a11y.value_now, Some(140.0));

        // Move to 310 and commit with pointer up.
        assert!(h.widget.handle_pointer_move(318.0, 200.0, &mut h.scene));
        assert_eq!(h.widget.primary_size(), 310.0);
        assert!(
            h.widget
                .handle_pointer_up(PointerButton::Primary, &mut h.scene)
        );
        assert_eq!(h.widget.visual_state(), SplitterVisualState::Rest);
        assert_eq!(h.widget.primary_size(), 310.0);

        // Start a second drag from 310, move to 350, then cancel -> restores 310!
        assert!(
            h.widget
                .handle_pointer_down(318.0, 200.0, PointerButton::Primary, &mut h.scene)
        );
        assert!(h.widget.handle_pointer_move(358.0, 200.0, &mut h.scene));
        assert_eq!(h.widget.primary_size(), 350.0);
        assert!(h.widget.handle_pointer_cancel(&mut h.scene));
        assert_eq!(h.widget.visual_state(), SplitterVisualState::Rest);
        assert_eq!(h.widget.primary_size(), 310.0);
        assert_eq!(h.bar_node().a11y.value_now, Some(310.0));

        // Vertical drag moves along Y axis only.
        let mut v = SplitHarness::new("vertical", "150", "100", "120", "fill", &[]);
        v.layout(500.0, 400.0); // max = 264
        assert!(
            v.widget
                .handle_pointer_down(200.0, 158.0, PointerButton::Primary, &mut v.scene)
        );
        assert!(v.widget.handle_pointer_move(400.0, 183.9, &mut v.scene)); // dy = +25.9 -> +25
        assert_eq!(v.widget.primary_size(), 175.0);
        v.scene.layout(500.0, 400.0, 1.0);
        assert_eq!(v.scene.node(v.primary_id).unwrap().abs_rect.height(), 175.0);
    }

    #[test]
    fn keyboard_stepping_home_end_escape_and_uia_actions() {
        let mut h = SplitHarness::new("horizontal", "260", "140", "180", "fill", &[]);
        h.layout(600.0, 400.0); // bounds [140, 404]
        let no_mods = Modifiers::default();

        // Horizontal: Left/Right step ±8 DIP; Up/Down ignored; Alt+Arrow ignored.
        assert!(
            h.widget
                .handle_key_down(&SceneKey::ArrowRight, no_mods, &mut h.scene)
        );
        assert_eq!(h.widget.primary_size(), 268.0);
        assert_eq!(h.bar_node().a11y.value_now, Some(268.0));

        assert!(
            h.widget
                .handle_key_down(&SceneKey::ArrowLeft, no_mods, &mut h.scene)
        );
        assert_eq!(h.widget.primary_size(), 260.0);

        assert!(
            !h.widget
                .handle_key_down(&SceneKey::ArrowUp, no_mods, &mut h.scene)
        );
        assert!(
            !h.widget
                .handle_key_down(&SceneKey::ArrowDown, no_mods, &mut h.scene)
        );
        assert!(!h.widget.handle_key_down(
            &SceneKey::ArrowRight,
            Modifiers {
                alt: true,
                ..no_mods
            },
            &mut h.scene
        ));

        // Home -> min_primary (140); End -> max_primary (404).
        assert!(
            h.widget
                .handle_key_down(&SceneKey::Home, no_mods, &mut h.scene)
        );
        assert_eq!(h.widget.primary_size(), 140.0);
        assert!(
            h.widget
                .handle_key_down(&SceneKey::End, no_mods, &mut h.scene)
        );
        assert_eq!(h.widget.primary_size(), 404.0);

        // Escape during an active drag cancels and restores pre-drag size (404).
        assert!(
            h.widget
                .handle_pointer_down(410.0, 100.0, PointerButton::Primary, &mut h.scene)
        );
        assert!(h.widget.handle_pointer_move(360.0, 100.0, &mut h.scene));
        assert_eq!(h.widget.primary_size(), 354.0);
        // Arrow keys ignored while dragging.
        assert!(
            !h.widget
                .handle_key_down(&SceneKey::ArrowLeft, no_mods, &mut h.scene)
        );
        assert!(
            h.widget
                .handle_key_down(&SceneKey::Escape, no_mods, &mut h.scene)
        );
        assert_eq!(h.widget.primary_size(), 404.0);

        // UIA RangeValue actions: decrement (-8), increment (+8), set-value (clamped).
        assert!(h.widget.handle_a11y_action("decrement", &mut h.scene));
        assert_eq!(h.widget.primary_size(), 396.0);
        assert!(h.widget.handle_a11y_action("increment", &mut h.scene));
        assert_eq!(h.widget.primary_size(), 404.0);
        assert!(h.widget.handle_a11y_action("set-value:225", &mut h.scene));
        assert_eq!(h.widget.primary_size(), 225.0);
        assert_eq!(h.bar_node().a11y.value_now, Some(225.0));
        assert!(h.widget.handle_a11y_action("set-value:50", &mut h.scene));
        assert_eq!(h.widget.primary_size(), 140.0);
        assert!(!h.widget.handle_a11y_action("click", &mut h.scene));

        // Direct spec runner helper `set_primary_size`.
        assert_eq!(h.widget.set_primary_size(300.0, &mut h.scene), 300.0);
        assert_eq!(h.widget.primary_size(), 300.0);
        assert_eq!(h.widget.set_primary_size(999.0, &mut h.scene), 404.0);

        // Vertical: Up/Down step ±8 DIP; Left/Right ignored.
        let mut v = SplitHarness::new("vertical", "150", "100", "120", "fill", &[]);
        v.layout(500.0, 400.0);
        assert!(
            v.widget
                .handle_key_down(&SceneKey::ArrowDown, no_mods, &mut v.scene)
        );
        assert_eq!(v.widget.primary_size(), 158.0);
        assert!(
            v.widget
                .handle_key_down(&SceneKey::ArrowUp, no_mods, &mut v.scene)
        );
        assert_eq!(v.widget.primary_size(), 150.0);
        assert!(
            !v.widget
                .handle_key_down(&SceneKey::ArrowLeft, no_mods, &mut v.scene)
        );
        assert!(
            !v.widget
                .handle_key_down(&SceneKey::ArrowRight, no_mods, &mut v.scene)
        );
    }

    #[test]
    fn theme_child_colors_visual_states_focus_rings_and_clean_removal() {
        let dark_theme = [
            ("split-rest", "#FFFFFF00"),
            ("split-hover", "#FFFFFF0B"),
            ("split-pressed", "#FFFFFF0E"),
            ("split-dragging", "#FFFFFF12"),
            ("split-disabled", "#202020FF"),
            ("split-grip", "#FFFFFF8B"),
            ("split-focus-outer", "#FFFFFFFF"),
            ("split-focus-inner", "#000000B3"),
            ("split-reduced-motion", "true"),
        ];
        let mut h = SplitHarness::new("horizontal", "260", "140", "180", "fill", &dark_theme);
        h.layout(600.0, 400.0);

        // Rest state reads live dark theme colors and respects reduced motion.
        assert_eq!(h.bar_node().paint_props.fill, parse_color("#FFFFFF00"));
        assert_eq!(h.grip_node().paint_props.fill, parse_color("#FFFFFF8B"));
        assert!(h.bar_node().transitions.specs.is_empty());

        // Hover -> Pressed -> Dragging -> Up (still hovered -> Hover) -> Leave (Rest).
        assert!(h.widget.handle_hover_change(true, &mut h.scene));
        assert_eq!(h.bar_node().paint_props.fill, parse_color("#FFFFFF0B"));

        assert!(
            h.widget
                .handle_pointer_down(268.0, 200.0, PointerButton::Primary, &mut h.scene)
        );
        assert_eq!(h.bar_node().paint_props.fill, parse_color("#FFFFFF0E"));

        assert!(h.widget.handle_pointer_move(280.0, 200.0, &mut h.scene));
        assert_eq!(h.bar_node().paint_props.fill, parse_color("#FFFFFF12"));

        assert!(
            h.widget
                .handle_pointer_up(PointerButton::Primary, &mut h.scene)
        );
        assert_eq!(h.bar_node().paint_props.fill, parse_color("#FFFFFF0B"));

        assert!(h.widget.handle_hover_change(false, &mut h.scene));
        assert_eq!(h.bar_node().paint_props.fill, parse_color("#FFFFFF00"));

        // Focus adds 2px outer ring on bar and 1px inner ring on inner ring node.
        assert!(h.widget.handle_focus_change(true, &mut h.scene));
        assert_eq!(
            h.bar_node().paint_props.border_color,
            parse_color("#FFFFFFFF")
        );
        assert_eq!(h.bar_node().paint_props.border_width.top, 2.0);
        let inner = h.scene.node(h.widget.inner_ring_node_id()).unwrap();
        assert_eq!(inner.paint_props.border_color, parse_color("#000000B3"));
        assert_eq!(inner.paint_props.border_width.top, 1.0);

        assert!(h.widget.handle_focus_change(false, &mut h.scene));
        assert_eq!(h.bar_node().paint_props.border_width.top, 0.0);

        // Live theme update via `spec-kind="split-theme"` child resyncs colors while
        // preserving the user-adjusted size (272 DIP from drag above).
        let mut c = Commands::new();
        c.attr(THEME_WIRE_ID, "split-grip", Some("#112233FF")).attr(
            THEME_WIRE_ID,
            "split-reduced-motion",
            Some("false"),
        );
        c.apply(&mut h.tree).unwrap();
        h.widget.sync_from_wire(
            &h.tree,
            Some(h.primary_id),
            Some(h.secondary_id),
            &mut h.scene,
            &mut h.targets,
        );
        assert_eq!(h.widget.primary_size(), 272.0);
        assert_eq!(h.grip_node().paint_props.fill, parse_color("#112233FF"));
        assert!(!h.bar_node().transitions.specs.is_empty());

        // `remove_from_scene` deletes all synthetic nodes and targets while preserving wire panes.
        let bar_id = h.widget.bar_node_id();
        let inner_id = h.widget.inner_ring_node_id();
        let grip_id = h.widget.grip_node_id();
        h.widget.remove_from_scene(&mut h.scene, &mut h.targets);
        assert!(h.targets.is_empty());
        assert!(h.scene.node(bar_id).is_none());
        assert!(h.scene.node(inner_id).is_none());
        assert!(h.scene.node(grip_id).is_none());
        assert!(h.scene.node(h.primary_id).is_some());
        assert!(h.scene.node(h.secondary_id).is_some());
    }

    #[test]
    fn scene_hit_testing_on_grip_captures_bar_and_disabled_blocks_interaction() {
        let mut h = SplitHarness::new("horizontal", "260", "140", "180", "fill", &[]);
        h.layout(600.0, 400.0);

        // Clicking directly on the centre of the 4×24 grip pill (x=268, y=200) hits the bar,
        // captures pointer on press, focuses the bar, and reports the ew-resize cursor.
        h.scene.pointer_move(268.0, 200.0, PointerButton::None);
        assert_eq!(h.scene.cursor(), CursorKind::EwResize);
        h.scene.pointer_down(268.0, 200.0, PointerButton::Primary);
        assert_eq!(h.scene.captured(), Some(h.widget.bar_node_id()));
        assert_eq!(h.scene.focused(), Some(h.widget.bar_node_id()));

        // Disabling via wire suppresses pointer/key/UIA changes and dims the grip to 0.45.
        let mut c = Commands::new();
        c.attr(OWNER_WIRE_ID, "a11y-disabled", Some("true"));
        c.apply(&mut h.tree).unwrap();
        h.widget.sync_from_wire(
            &h.tree,
            Some(h.primary_id),
            Some(h.secondary_id),
            &mut h.scene,
            &mut h.targets,
        );
        assert_eq!(h.widget.visual_state(), SplitterVisualState::Disabled);
        assert_eq!(h.bar_node().paint_props.cursor, CursorKind::Default);
        assert!(!h.bar_node().input_props.focusable);
        assert_eq!(
            h.bar_node().input_props.capture_pointer,
            CapturePolicy::None
        );
        assert!(h.bar_node().a11y.disabled);
        assert!(h.bar_node().a11y.actions.is_empty());
        assert!((h.grip_node().paint_props.opacity - DISABLED_GRIP_OPACITY).abs() < 1e-4);

        assert!(
            !h.widget
                .handle_pointer_down(268.0, 200.0, PointerButton::Primary, &mut h.scene)
        );
        assert!(!h.widget.handle_key_down(
            &SceneKey::ArrowRight,
            Modifiers::default(),
            &mut h.scene
        ));
        assert!(!h.widget.handle_a11y_action("increment", &mut h.scene));
        assert_eq!(h.widget.primary_size(), 260.0);
    }
}
