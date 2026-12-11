//! Scene-backed `combo-box` and `list-box` projection (`"ui-choice"` children)
//! inside `SceneHost`, including Fluent 2 token theming, key validation,
//! keyboard navigation, UIA `ListBox`/`ListBoxOption`/`ComboBox` projection,
//! and reusable `ScenePopup` dropdown management.

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;

use host_scene::{Key as SceneKey, Modifiers, NodeId, NodeKind, Scene};
use windows_sys::Win32::Foundation::{HWND, POINT, RECT};
use windows_sys::Win32::Graphics::Gdi::ClientToScreen;

use crate::Result;
use crate::wire::{Key as WireKey, Kind as WireKind, Node as WireNode, Tree as WireTree};

use super::popup::{PopupConfig, ScenePopup};
use super::tokens::SceneTokens;
use super::{SceneHost, SceneWireEvent};

/// High-bit tag (bit 62, distinct from `host-a11y`'s bit 63 `TEXT_RUN_TAG`)
/// reserving deterministic `NodeId`s for projected `combo-box` / `list-box`
/// internal scene nodes.
const SYNTH_CHOICE_TAG: u64 = 1 << 62;

/// Fluent 2 standard option row height in DIPs.
pub(crate) const CHOICE_ROW_HEIGHT_DIP: f32 = 32.0;
/// Row gap inside `list-box` and `combo-box` popup lists in DIPs.
const CHOICE_ROW_GAP_DIP: f32 = 2.0;
/// Top/bottom padding inside the scrollable option container in DIPs.
const CHOICE_SCROLL_PAD_DIP: f32 = 4.0;
/// Closed `combo-box` header height in DIPs.
const COMBO_HEADER_HEIGHT_DIP: f32 = 32.0;
/// Maximum visible rows in a `combo-box` dropdown popup before scrolling.
const COMBO_POPUP_MAX_ROWS: usize = 10;

/// Synthetic slot constants under an owning choice `WireKey`.
const SLOT_LABEL: u32 = 1;
const SLOT_CONTROL: u32 = 2; // combo header box OR list-box prim-scroll
const SLOT_COMBO_TEXT: u32 = 3;
const SLOT_COMBO_CHEVRON: u32 = 4;
const SLOT_COMBO_BOTTOM_LINE: u32 = 5;
const SLOT_ROW_BASE: u32 = 16;

/// Popup-local `NodeId` constants (separate `Scene` inside `ScenePopup`).
const POPUP_ROOT_ID: NodeId = NodeId(1);
const POPUP_SCROLL_ID: NodeId = NodeId(2);
const POPUP_ROW_BASE: u64 = 100;

/// Construct a deterministic synthetic `NodeId` for a projected choice subnode.
#[must_use]
pub(crate) const fn choice_synth_id(owner_wire_key: WireKey, slot: u32) -> NodeId {
    NodeId(
        SYNTH_CHOICE_TAG
            | (((owner_wire_key as u64) & 0x0FFF_FFFF) << 24)
            | ((slot as u64) & 0x00FF_FFFF),
    )
}

/// Returns `true` if `id` is a synthetic projected choice node.
#[must_use]
pub(crate) const fn is_synth_choice_node(id: NodeId) -> bool {
    (id.0 & SYNTH_CHOICE_TAG) != 0
}

/// Choice control variant projected inside `SceneHost`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ChoiceKind {
    ComboBox,
    ListBox,
}

impl ChoiceKind {
    #[must_use]
    pub(crate) fn from_spec_kind(spec_kind: Option<&str>) -> Option<Self> {
        match spec_kind {
            Some("combo-box") => Some(Self::ComboBox),
            Some("list-box") => Some(Self::ListBox),
            _ => None,
        }
    }
}

/// Height sizing mode for a projected `list-box`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ChoiceHeightMode {
    AutoRows,
    Fill,
    Fixed(u32),
}

impl ChoiceHeightMode {
    #[must_use]
    pub(crate) fn parse(attr: Option<&str>) -> Self {
        match attr {
            Some("fill") => Self::Fill,
            Some(raw) if raw.starts_with("fixed:") => raw
                .strip_prefix("fixed:")
                .and_then(|n| n.trim().parse::<u32>().ok())
                .map_or(Self::AutoRows, Self::Fixed),
            _ => Self::AutoRows,
        }
    }
}

/// One validated `"ui-choice"` option.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ChoiceOption {
    pub(crate) key: String,
    pub(crate) label: String,
}

/// Reverse lookup target for synthetic choice nodes in `SceneHost`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ChoiceTarget {
    ComboHeader { owner: NodeId },
    ListScroll { owner: NodeId },
    ListRow { owner: NodeId, index: usize },
}

/// Resolved Fluent 2 color & typography tokens for `combo-box` and `list-box`,
/// read from a `spec-kind="choice-theme"` child when present with fallback to
/// the outer `prim-box` and Fluent 2 light defaults.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ChoicePalette {
    pub(crate) fill: String,
    pub(crate) hover_fill: String,
    pub(crate) pressed_fill: String,
    pub(crate) disabled_fill: String,
    pub(crate) border: String,
    pub(crate) bottom_border: String,
    pub(crate) focus_border: String,
    pub(crate) text: String,
    pub(crate) chevron: String,
    pub(crate) disabled_text: String,
    pub(crate) label_text: String,
    pub(crate) selected_fill: String,
    pub(crate) selected_text: String,
    pub(crate) item_hover_fill: String,
    pub(crate) accent_pill: String,
    pub(crate) popup_fill: String,
    pub(crate) popup_border: String,
    pub(crate) font_family: String,
    pub(crate) font_size: String,
    pub(crate) high_contrast: bool,
}

impl ChoicePalette {
    /// Resolve palette attributes from `theme_node` (if present), falling back to
    /// `owner_node` and Fluent 2 light defaults.
    #[cfg_attr(not(test), allow(dead_code))]
    #[must_use]
    pub(crate) fn from_wire(owner_node: &WireNode, theme_node: Option<&WireNode>) -> Self {
        Self::from_wire_with_tokens(
            owner_node,
            theme_node,
            ChoiceKind::ComboBox,
            &SceneTokens::default_light(),
        )
        .0
    }

    /// Resolve palette attributes from `theme_node` (if present) and `owner_node`,
    /// falling back to `tokens.choice_palette(kind)`. Returns `(palette, has_explicit_theme)`.
    #[must_use]
    pub(crate) fn from_wire_with_tokens(
        owner_node: &WireNode,
        theme_node: Option<&WireNode>,
        kind: ChoiceKind,
        tokens: &SceneTokens,
    ) -> (Self, bool) {
        let defaults = tokens.choice_palette(kind);
        let explicit = std::cell::Cell::new(theme_node.is_some());
        let resolve_val = |raw: &str| -> String {
            if raw.starts_with('@')
                && let Some(hex) = tokens.resolve_color(raw)
            {
                return hex;
            }
            raw.to_owned()
        };
        let pick = |names: &[&str], default: &str| -> String {
            for &name in names {
                if let Some(v) = theme_node
                    .and_then(|t| t.attr(name))
                    .filter(|s| !s.is_empty())
                {
                    explicit.set(true);
                    return resolve_val(v);
                }
            }
            for &name in names {
                if let Some(v) = owner_node.attr(name).filter(|s| !s.is_empty()) {
                    explicit.set(true);
                    return resolve_val(v);
                }
            }
            default.to_owned()
        };

        let fill = pick(&["choice-bg", "choice-fill", "fill"], &defaults.fill);
        let border = pick(&["choice-border", "choice-border-color"], &defaults.border);
        let focus_border = pick(
            &["choice-focus-border", "choice-accent", "choice-pill"],
            &defaults.focus_border,
        );
        let text = pick(
            &["choice-text", "choice-fg", "choice-text-color"],
            &defaults.text,
        );
        let hover_fill = pick(
            &["choice-hover-fill", "choice-hover-bg"],
            &defaults.hover_fill,
        );
        let hc_default = if defaults.high_contrast {
            "true"
        } else {
            "false"
        };
        let high_contrast = pick(&["choice-hc"], hc_default) == "true";

        let palette = Self {
            hover_fill: hover_fill.clone(),
            pressed_fill: pick(
                &["choice-pressed-fill", "choice-pressed-bg"],
                &defaults.pressed_fill,
            ),
            disabled_fill: pick(
                &["choice-disabled-fill", "choice-disabled-bg"],
                &defaults.disabled_fill,
            ),
            bottom_border: pick(
                &[
                    "choice-bottom-border",
                    "choice-elevation-border",
                    "choice-border",
                ],
                &defaults.bottom_border,
            ),
            chevron: pick(
                &[
                    "choice-chevron",
                    "choice-chevron-color",
                    "choice-secondary-text",
                    "choice-muted-text",
                ],
                &defaults.chevron,
            ),
            disabled_text: pick(
                &["choice-disabled-text", "choice-disabled-fg"],
                &defaults.disabled_text,
            ),
            label_text: pick(
                &["choice-label-color", "choice-label-text", "choice-text"],
                if explicit.get() {
                    &text
                } else {
                    &defaults.label_text
                },
            ),
            selected_fill: pick(
                &["choice-selected-fill", "choice-selected-bg"],
                &defaults.selected_fill,
            ),
            selected_text: pick(
                &["choice-selected-text", "choice-selected-fg", "choice-text"],
                if explicit.get() {
                    &text
                } else {
                    &defaults.selected_text
                },
            ),
            item_hover_fill: pick(
                &["choice-item-hover-fill", "choice-hover-fill"],
                &defaults.item_hover_fill,
            ),
            accent_pill: pick(
                &[
                    "choice-pill",
                    "choice-accent",
                    "choice-indicator",
                    "choice-focus-border",
                ],
                &defaults.accent_pill,
            ),
            popup_fill: pick(
                &[
                    "choice-popup-fill",
                    "choice-popup-bg",
                    "choice-bg",
                    "choice-fill",
                ],
                &defaults.popup_fill,
            ),
            popup_border: pick(
                &["choice-popup-border", "choice-border"],
                &defaults.popup_border,
            ),
            font_family: pick(&["choice-font-family"], &defaults.font_family),
            font_size: pick(&["choice-font-size"], &defaults.font_size),
            fill,
            border,
            focus_border,
            text,
            high_contrast,
        };
        (palette, explicit.get())
    }

    /// Estimate whether this palette is dark (used for popup `DWMWA_USE_IMMERSIVE_DARK_MODE`).
    #[must_use]
    pub(crate) fn is_dark(&self) -> bool {
        let Some(c) = host_scene::parse_color(&self.popup_fill)
            .or_else(|| host_scene::parse_color(&self.fill))
        else {
            return false;
        };
        let rgba = c.to_rgba8();
        let luma =
            0.2126 * f32::from(rgba.r) + 0.7152 * f32::from(rgba.g) + 0.0722 * f32::from(rgba.b);
        luma < 128.0
    }
}

/// Collect and validate all `"ui-choice"` children under `owner` in wire order,
/// ignoring any `spec-kind="choice-theme"` child (and returning its key so live
/// reactive `choice-*` tokens can be read from it).
///
/// Rejects empty keys, duplicate keys, and unexpected element tags, matching the
/// legacy `choice.rs` contract.
pub(crate) fn collect_wire_choices(
    tree: &WireTree,
    owner: WireKey,
) -> Result<(Option<WireKey>, Vec<ChoiceOption>)> {
    let mut theme_key = None;
    let mut options = Vec::new();
    let mut seen: HashSet<&str> = HashSet::new();
    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();

    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(tag) if child.attr("spec-kind") == Some("choice-theme") => {
                theme_key = Some(child_key);
            }
            WireKind::Element(tag) if tag == "ui-choice" => {
                crate::work::count(crate::work::Op::ChoiceRead);
                let opt_key = child
                    .attr("key")
                    .filter(|k| !k.is_empty())
                    .ok_or("choice key must not be empty")?;
                if !seen.insert(opt_key) {
                    return Err(format!("duplicate choice key {opt_key:?}"));
                }
                let label = child.attr("label").unwrap_or("").to_owned();
                options.push(ChoiceOption {
                    key: opt_key.to_owned(),
                    label,
                });
            }
            WireKind::Element(tag) if tag.is_empty() => {
                stack.extend(child.children.iter().rev().copied());
            }
            WireKind::Element(tag) => {
                return Err(format!("unexpected {tag:?} under a choice control"));
            }
            _ => {
                stack.extend(child.children.iter().rev().copied());
            }
        }
    }

    Ok((theme_key, options))
}

/// Check whether `wanted` is a valid selectable key among `owner`'s `"ui-choice"` children.
pub(crate) fn wire_choice_has_key(tree: &WireTree, owner: WireKey, wanted: &str) -> bool {
    let mut stack: Vec<WireKey> = tree.node(owner).children.iter().rev().copied().collect();
    while let Some(child_key) = stack.pop() {
        if !tree.contains(child_key) {
            continue;
        }
        let child = tree.node(child_key);
        match &child.kind {
            WireKind::Element(_) if child.attr("spec-kind") == Some("choice-theme") => {}
            WireKind::Element(tag) if tag == "ui-choice" => {
                if child.attr("key") == Some(wanted) {
                    return true;
                }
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
    false
}

/// Retained state for one projected `combo-box` or `list-box` inside `SceneHost`.
pub(crate) struct ChoiceWidget {
    pub(crate) owner: NodeId,
    pub(crate) owner_wire_key: WireKey,
    pub(crate) kind: ChoiceKind,
    pub(crate) a11y_name: String,
    pub(crate) visible_label: String,
    pub(crate) placeholder: String,
    pub(crate) disabled: bool,
    pub(crate) selected_key: String,
    pub(crate) visible_rows: u32,
    pub(crate) height_mode: ChoiceHeightMode,
    pub(crate) palette: ChoicePalette,
    pub(crate) uses_host_tokens: bool,
    pub(crate) options: Vec<ChoiceOption>,
    pub(crate) hovered_header: bool,
    pub(crate) hovered_row: Option<usize>,
    pub(crate) focused: bool,
    pub(crate) popup_open: bool,
    synth_nodes: Vec<NodeId>,
    built_row_count: usize,
    initialized: bool,
}

impl ChoiceWidget {
    pub(crate) fn new(owner_wire_key: WireKey, kind: ChoiceKind, palette: ChoicePalette) -> Self {
        Self {
            owner: NodeId(owner_wire_key as u64),
            owner_wire_key,
            kind,
            a11y_name: String::new(),
            visible_label: String::new(),
            placeholder: String::new(),
            disabled: false,
            selected_key: String::new(),
            visible_rows: 6,
            height_mode: ChoiceHeightMode::AutoRows,
            palette,
            uses_host_tokens: true,
            options: Vec::new(),
            hovered_header: false,
            hovered_row: None,
            focused: false,
            popup_open: false,
            synth_nodes: Vec::new(),
            built_row_count: 0,
            initialized: false,
        }
    }

    /// Return the synthetic control node id (combo header or list-box scroll container).
    #[must_use]
    pub(crate) fn control_node_id(&self) -> NodeId {
        choice_synth_id(self.owner_wire_key, SLOT_CONTROL)
    }

    /// Return the index of the currently selected option, if any.
    #[must_use]
    pub(crate) fn selected_index(&self) -> Option<usize> {
        if self.selected_key.is_empty() {
            return None;
        }
        self.options.iter().position(|o| o.key == self.selected_key)
    }

    /// Return the display label of the currently selected option (or `""`).
    #[must_use]
    pub(crate) fn selected_label(&self) -> &str {
        self.selected_index()
            .and_then(|i| self.options.get(i))
            .map_or("", |o| o.label.as_str())
    }

    /// Sync wire attributes and options into this widget, updating only the
    /// minimal set of synthetic nodes inside `scene`.
    #[allow(dead_code)]
    pub(crate) fn sync_from_wire(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        synth_targets: &mut HashMap<NodeId, ChoiceTarget>,
    ) -> Result<()> {
        self.sync_from_wire_with_tokens(tree, scene, synth_targets, &SceneTokens::default_light())
    }

    /// Sync wire attributes and options using `tokens` whenever no explicit
    /// `choice-theme` carrier or `choice-*` overrides are present.
    pub(crate) fn sync_from_wire_with_tokens(
        &mut self,
        tree: &WireTree,
        scene: &mut Scene,
        synth_targets: &mut HashMap<NodeId, ChoiceTarget>,
        tokens: &SceneTokens,
    ) -> Result<()> {
        let node = tree.node(self.owner_wire_key);
        let (theme_key, options) = collect_wire_choices(tree, self.owner_wire_key)?;
        let theme_node = theme_key.map(|k| tree.node(k));
        let (palette, explicit_theme) =
            ChoicePalette::from_wire_with_tokens(node, theme_node, self.kind, tokens);
        self.uses_host_tokens = !explicit_theme;

        let a11y_name = node
            .attr("a11y-name")
            .or_else(|| node.attr("label"))
            .unwrap_or("")
            .to_owned();
        let hide_label = node.attr("label-visibility") == Some("accessible-only")
            || node.attr("choice-show-label") == Some("false");
        let raw_label = node
            .attr("choice-label")
            .or_else(|| theme_node.and_then(|t| t.attr("choice-label")))
            .or_else(|| node.attr("label"))
            .or_else(|| node.attr("a11y-name"))
            .unwrap_or("");
        let visible_label = if hide_label {
            String::new()
        } else {
            raw_label.to_owned()
        };
        let placeholder = node.attr("placeholder").unwrap_or("").to_owned();
        let disabled =
            node.attr("a11y-disabled") == Some("true") || node.attr("enabled") == Some("false");
        let selected_key = node
            .attr("spec-selected")
            .or_else(|| node.attr("selected"))
            .unwrap_or("")
            .to_owned();
        let visible_rows = node
            .attr("visible-rows")
            .and_then(|s| s.trim().parse::<u32>().ok())
            .unwrap_or(6)
            .clamp(1, 20);
        let height_mode = ChoiceHeightMode::parse(node.attr("height"));

        let prev_selected_idx = self.selected_index();
        let options_changed = self.options != options;
        let palette_changed = self.palette != palette;
        let chrome_changed = self.a11y_name != a11y_name
            || self.visible_label != visible_label
            || self.placeholder != placeholder
            || self.disabled != disabled
            || self.visible_rows != visible_rows
            || self.height_mode != height_mode;
        let selected_changed = self.selected_key != selected_key;

        self.a11y_name = a11y_name;
        self.visible_label = visible_label;
        self.placeholder = placeholder;
        self.disabled = disabled;
        self.selected_key = selected_key;
        self.visible_rows = visible_rows;
        self.height_mode = height_mode;
        self.palette = palette;
        self.options = options;
        if let Some(h) = self.hovered_row
            && h >= self.options.len()
        {
            self.hovered_row = None;
        }

        match self.kind {
            ChoiceKind::ComboBox => {
                if !self.initialized
                    || chrome_changed
                    || palette_changed
                    || selected_changed
                    || options_changed
                {
                    self.rebuild_combo_scene(scene, synth_targets);
                }
            }
            ChoiceKind::ListBox => {
                if !self.initialized || options_changed || palette_changed || chrome_changed {
                    self.rebuild_listbox_scene(scene, synth_targets);
                } else if selected_changed {
                    let next_selected_idx = self.selected_index();
                    if let Some(old_i) = prev_selected_idx {
                        self.update_listbox_row_visual(scene, old_i);
                    }
                    if let Some(new_i) = next_selected_idx {
                        self.update_listbox_row_visual(scene, new_i);
                    }
                }
            }
        }
        self.initialized = true;
        Ok(())
    }

    /// Re-apply host `SceneTokens` onto this widget when no explicit wire theme
    /// overrides are active (zero Roc turns on appearance change).
    pub(crate) fn apply_host_tokens(
        &mut self,
        tokens: &SceneTokens,
        scene: &mut Scene,
        synth_targets: &mut HashMap<NodeId, ChoiceTarget>,
    ) -> bool {
        if !self.uses_host_tokens {
            return false;
        }
        let next = tokens.choice_palette(self.kind);
        if self.palette == next {
            return false;
        }
        self.palette = next;
        match self.kind {
            ChoiceKind::ComboBox => self.rebuild_combo_scene(scene, synth_targets),
            ChoiceKind::ListBox => self.rebuild_listbox_scene(scene, synth_targets),
        }
        true
    }

    /// Remove all synthetic nodes owned by this widget from `scene` and `synth_targets`.
    pub(crate) fn remove_from_scene(
        &mut self,
        scene: &mut Scene,
        synth_targets: &mut HashMap<NodeId, ChoiceTarget>,
    ) {
        for id in self.synth_nodes.drain(..) {
            synth_targets.remove(&id);
            scene.remove_node(id);
        }
        self.built_row_count = 0;
        self.initialized = false;
    }

    /// Re-apply visual state on the `combo-box` header (hover/focus/open/disabled).
    pub(crate) fn refresh_combo_header_visual(&self, scene: &mut Scene) {
        if self.kind != ChoiceKind::ComboBox {
            return;
        }
        let header_id = choice_synth_id(self.owner_wire_key, SLOT_CONTROL);
        let bottom_id = choice_synth_id(self.owner_wire_key, SLOT_COMBO_BOTTOM_LINE);
        let fill = if self.disabled {
            &self.palette.disabled_fill
        } else if self.popup_open {
            &self.palette.pressed_fill
        } else if self.hovered_header {
            &self.palette.hover_fill
        } else {
            &self.palette.fill
        };
        scene.set_attr(header_id, "fill", fill);
        let border = if self.focused || self.popup_open {
            &self.palette.focus_border
        } else {
            &self.palette.border
        };
        scene.set_attr(header_id, "border-color", border);
        scene.set_attr(
            header_id,
            "a11y-expanded",
            if self.popup_open { "true" } else { "false" },
        );
        let bottom_color = if self.focused || self.popup_open {
            &self.palette.focus_border
        } else {
            &self.palette.bottom_border
        };
        let bottom_h = if self.focused || self.popup_open {
            "2"
        } else {
            "1"
        };
        scene.set_attr(bottom_id, "fill", bottom_color);
        scene.set_attr(bottom_id, "layout-h", bottom_h);
    }

    /// Update hover/focus styling on a `list-box` container or specific option row.
    pub(crate) fn refresh_listbox_focus_visual(&self, scene: &mut Scene) {
        if self.kind != ChoiceKind::ListBox {
            return;
        }
        let scroll_id = choice_synth_id(self.owner_wire_key, SLOT_CONTROL);
        let border = if self.focused {
            &self.palette.focus_border
        } else {
            &self.palette.border
        };
        scene.set_attr(scroll_id, "border-color", border);
    }

    /// Update a single `list-box` row's fill, pill, and `a11y-selected` state.
    pub(crate) fn update_listbox_row_visual(&self, scene: &mut Scene, index: usize) {
        if self.kind != ChoiceKind::ListBox || index >= self.built_row_count {
            return;
        }
        let selected = self
            .options
            .get(index)
            .is_some_and(|o| !self.selected_key.is_empty() && o.key == self.selected_key);
        let hovered = self.hovered_row == Some(index) && !self.disabled;
        let row_slot = SLOT_ROW_BASE + (index as u32) * 3;
        let row_id = choice_synth_id(self.owner_wire_key, row_slot);
        let pill_id = choice_synth_id(self.owner_wire_key, row_slot + 1);
        let text_id = choice_synth_id(self.owner_wire_key, row_slot + 2);

        let row_fill = if selected {
            self.palette.selected_fill.as_str()
        } else if hovered {
            self.palette.item_hover_fill.as_str()
        } else {
            ""
        };
        scene.set_attr(row_id, "fill", row_fill);
        scene.set_attr(
            row_id,
            "a11y-selected",
            if selected { "true" } else { "false" },
        );
        scene.set_attr(
            pill_id,
            "fill",
            if selected {
                self.palette.accent_pill.as_str()
            } else {
                ""
            },
        );
        let text_color = if self.disabled {
            self.palette.disabled_text.as_str()
        } else if selected {
            self.palette.selected_text.as_str()
        } else {
            self.palette.text.as_str()
        };
        scene.set_attr(text_id, "color", text_color);
    }

    /// Compute the next option key for arrow / Home / End / PageUp / PageDown keys.
    #[must_use]
    pub(crate) fn step_selection(
        &self,
        key: &SceneKey,
        mods: Modifiers,
    ) -> Option<(usize, String)> {
        if self.disabled || self.options.is_empty() || mods.ctrl || mods.alt || mods.meta {
            return None;
        }
        let len = self.options.len();
        let cur = self.selected_index();
        let page = (self.visible_rows as usize).max(1);
        let next_idx = match key {
            SceneKey::ArrowDown => cur.map_or(0, |i| (i + 1).min(len - 1)),
            SceneKey::ArrowUp => cur.map_or(len - 1, |i| i.saturating_sub(1)),
            SceneKey::Home => 0,
            SceneKey::End => len - 1,
            SceneKey::PageDown => cur.map_or(0, |i| (i + page).min(len - 1)),
            SceneKey::PageUp => cur.map_or(len - 1, |i| i.saturating_sub(page)),
            _ => return None,
        };
        let next_key = self.options[next_idx].key.clone();
        if next_key == self.selected_key {
            return None;
        }
        Some((next_idx, next_key))
    }

    /// Scroll the `list-box` `prim-scroll` node so row `index` is inside the viewport.
    pub(crate) fn ensure_listbox_row_visible(&self, scene: &mut Scene, index: usize) {
        if self.kind != ChoiceKind::ListBox {
            return;
        }
        let scroll_id = choice_synth_id(self.owner_wire_key, SLOT_CONTROL);
        scroll_row_into_view(scene, scroll_id, index);
    }

    /// Compute the screen-pixel anchor rect of this `combo-box`'s header box.
    pub(crate) fn combo_header_screen_rect(&self, hwnd: HWND, scene: &Scene, scale: f32) -> RECT {
        let header_id = choice_synth_id(self.owner_wire_key, SLOT_CONTROL);
        let rect = scene
            .node(header_id)
            .or_else(|| scene.node(self.owner))
            .map(|n| n.abs_rect)
            .unwrap_or_default();
        let mut tl = POINT {
            x: (rect.x0 as f32 * scale).round() as i32,
            y: (rect.y0 as f32 * scale).round() as i32,
        };
        let mut br = POINT {
            x: (rect.x1 as f32 * scale).round() as i32,
            y: (rect.y1 as f32 * scale).round() as i32,
        };
        if !hwnd.is_null() {
            // SAFETY: `hwnd` is a live window on this UI thread.
            unsafe {
                ClientToScreen(hwnd, &mut tl);
                ClientToScreen(hwnd, &mut br);
            }
        }
        RECT {
            left: tl.x,
            top: tl.y,
            right: br.x.max(tl.x + 1),
            bottom: br.y.max(tl.y + 1),
        }
    }

    /// Desired popup size in physical pixels for an open `combo-box` dropdown.
    #[must_use]
    pub(crate) fn combo_popup_size_px(&self, anchor: RECT, scale: f32) -> (i32, i32) {
        let anchor_w = anchor.right - anchor.left;
        let min_w = (120.0 * scale).round() as i32;
        let width = anchor_w.max(min_w);
        let visible = self.options.len().clamp(1, COMBO_POPUP_MAX_ROWS);
        let content_dip = CHOICE_SCROLL_PAD_DIP * 2.0
            + (visible as f32) * CHOICE_ROW_HEIGHT_DIP
            + ((visible.saturating_sub(1)) as f32) * CHOICE_ROW_GAP_DIP
            + 2.0; // 1px border top + bottom
        let height = (content_dip * scale).ceil() as i32;
        (width, height.max((40.0 * scale).round() as i32))
    }

    fn rebuild_combo_scene(
        &mut self,
        scene: &mut Scene,
        synth_targets: &mut HashMap<NodeId, ChoiceTarget>,
    ) {
        // Closed combo box renders ONLY the optional label + 32 DIP header box
        // (zero layout/render nodes for the N options!).
        let owner = self.owner;
        scene.set_attr(owner, "layout-dir", "column");
        scene.set_attr(owner, "layout-gap", "4");
        scene.set_attr(owner, "layout-w", "100%");
        scene.set_attr(owner, "layout-h", "auto");
        scene.set_attr(owner, "a11y-role", "generic");
        scene.set_attr(owner, "a11y-name", "");

        let label_id = choice_synth_id(self.owner_wire_key, SLOT_LABEL);
        let header_id = choice_synth_id(self.owner_wire_key, SLOT_CONTROL);
        let text_id = choice_synth_id(self.owner_wire_key, SLOT_COMBO_TEXT);
        let chevron_id = choice_synth_id(self.owner_wire_key, SLOT_COMBO_CHEVRON);
        let bottom_id = choice_synth_id(self.owner_wire_key, SLOT_COMBO_BOTTOM_LINE);

        let mut root_children = Vec::with_capacity(2);
        let mut next_synth = Vec::with_capacity(5);

        if !self.visible_label.is_empty() {
            ensure_node(scene, label_id, NodeKind::Text);
            scene.set_attr(label_id, "font-family", &self.palette.font_family);
            scene.set_attr(label_id, "font-size", &self.palette.font_size);
            scene.set_attr(
                label_id,
                "color",
                if self.disabled {
                    &self.palette.disabled_text
                } else {
                    &self.palette.label_text
                },
            );
            scene.set_attr(label_id, "text-wrap", "nowrap");
            scene.set_text(label_id, &self.visible_label);
            root_children.push(label_id);
            next_synth.push(label_id);
        }

        ensure_node(scene, header_id, NodeKind::Box);
        scene.set_attr(header_id, "layout-dir", "row");
        scene.set_attr(header_id, "layout-align", "center");
        scene.set_attr(header_id, "layout-justify", "between");
        scene.set_attr(header_id, "layout-w", "100%");
        scene.set_attr(header_id, "layout-h", &format!("{COMBO_HEADER_HEIGHT_DIP}"));
        scene.set_attr(header_id, "layout-pad", "0,10,0,11");
        scene.set_attr(header_id, "layout-gap", "8");
        scene.set_attr(header_id, "border-width", "1");
        scene.set_attr(header_id, "radius", "4");
        scene.set_attr(header_id, "clip", "true");
        scene.set_attr(
            header_id,
            "cursor",
            if self.disabled { "default" } else { "pointer" },
        );
        scene.set_attr(
            header_id,
            "focusable",
            if self.disabled { "false" } else { "true" },
        );
        scene.set_attr(header_id, "a11y-role", "combo-box");
        scene.set_attr(header_id, "a11y-name", &self.a11y_name);
        scene.set_attr(
            header_id,
            "a11y-disabled",
            if self.disabled { "true" } else { "false" },
        );
        scene.set_attr(header_id, "a11y-value-text", self.selected_label());
        scene.set_attr(header_id, "a11y-actions", "click,focus");

        let selected_label = self.selected_label();
        let showing_placeholder = selected_label.is_empty() && !self.placeholder.is_empty();
        let display_text = if showing_placeholder {
            self.placeholder.as_str()
        } else {
            selected_label
        };

        ensure_node(scene, text_id, NodeKind::Text);
        scene.set_attr(text_id, "layout-grow", "1");
        scene.set_attr(text_id, "layout-min-w", "0");
        scene.set_attr(text_id, "font-family", &self.palette.font_family);
        scene.set_attr(text_id, "font-size", &self.palette.font_size);
        scene.set_attr(
            text_id,
            "color",
            if self.disabled || showing_placeholder {
                &self.palette.disabled_text
            } else {
                &self.palette.text
            },
        );
        scene.set_attr(text_id, "text-wrap", "ellipsis");
        scene.set_text(text_id, display_text);

        ensure_node(scene, chevron_id, NodeKind::Text);
        scene.set_attr(chevron_id, "layout-shrink", "0");
        scene.set_attr(chevron_id, "font-family", "Segoe Fluent Icons");
        scene.set_attr(chevron_id, "font-size", "12");
        scene.set_attr(
            chevron_id,
            "color",
            if self.disabled {
                &self.palette.disabled_text
            } else {
                &self.palette.chevron
            },
        );
        scene.set_attr(chevron_id, "text-wrap", "nowrap");
        scene.set_text(chevron_id, "\u{E70D}");

        ensure_node(scene, bottom_id, NodeKind::Box);
        scene.set_attr(bottom_id, "layout-pos", "absolute");
        scene.set_attr(bottom_id, "layout-inset", ",0,0,0");

        scene.set_children(header_id, &[text_id, chevron_id, bottom_id]);
        root_children.push(header_id);
        scene.set_children(owner, &root_children);

        next_synth.extend([header_id, text_id, chevron_id, bottom_id]);
        self.refresh_combo_header_visual(scene);

        // Clean up any previously created synthetic nodes no longer used (e.g. hidden label).
        let keep: HashSet<NodeId> = next_synth.iter().copied().collect();
        for old_id in &self.synth_nodes {
            if !keep.contains(old_id) {
                synth_targets.remove(old_id);
                scene.remove_node(*old_id);
            }
        }
        synth_targets.insert(header_id, ChoiceTarget::ComboHeader { owner });
        self.synth_nodes = next_synth;
        self.built_row_count = 0;
    }

    fn rebuild_listbox_scene(
        &mut self,
        scene: &mut Scene,
        synth_targets: &mut HashMap<NodeId, ChoiceTarget>,
    ) {
        let owner = self.owner;
        scene.set_attr(owner, "layout-dir", "column");
        scene.set_attr(owner, "layout-gap", "4");
        scene.set_attr(owner, "layout-w", "100%");
        let root_h = match self.height_mode {
            ChoiceHeightMode::Fill | ChoiceHeightMode::Fixed(_) => "100%",
            ChoiceHeightMode::AutoRows => "auto",
        };
        scene.set_attr(owner, "layout-h", root_h);
        scene.set_attr(owner, "a11y-role", "generic");
        scene.set_attr(owner, "a11y-name", "");

        let label_id = choice_synth_id(self.owner_wire_key, SLOT_LABEL);
        let scroll_id = choice_synth_id(self.owner_wire_key, SLOT_CONTROL);

        let mut root_children = Vec::with_capacity(2);
        let mut next_synth = Vec::with_capacity(2 + self.options.len() * 3);

        if !self.visible_label.is_empty() {
            ensure_node(scene, label_id, NodeKind::Text);
            scene.set_attr(label_id, "font-family", &self.palette.font_family);
            scene.set_attr(label_id, "font-size", &self.palette.font_size);
            scene.set_attr(
                label_id,
                "color",
                if self.disabled {
                    &self.palette.disabled_text
                } else {
                    &self.palette.label_text
                },
            );
            scene.set_attr(label_id, "text-wrap", "nowrap");
            scene.set_text(label_id, &self.visible_label);
            root_children.push(label_id);
            next_synth.push(label_id);
        }

        ensure_node(scene, scroll_id, NodeKind::Scroll);
        scene.set_attr(scroll_id, "scroll-axis", "y");
        scene.set_attr(scroll_id, "layout-dir", "column");
        scene.set_attr(scroll_id, "layout-w", "100%");
        scene.set_attr(
            scroll_id,
            "layout-pad",
            &format!("{0},{0},{0},{0}", CHOICE_SCROLL_PAD_DIP),
        );
        scene.set_attr(scroll_id, "layout-gap", &format!("{CHOICE_ROW_GAP_DIP}"));
        match self.height_mode {
            ChoiceHeightMode::Fill | ChoiceHeightMode::Fixed(_) => {
                scene.set_attr(scroll_id, "layout-grow", "1");
                scene.set_attr(scroll_id, "layout-h", "auto");
            }
            ChoiceHeightMode::AutoRows => {
                let rows = self.visible_rows.clamp(1, 20) as f32;
                let auto_h = CHOICE_SCROLL_PAD_DIP * 2.0
                    + rows * CHOICE_ROW_HEIGHT_DIP
                    + (rows - 1.0).max(0.0) * CHOICE_ROW_GAP_DIP
                    + 2.0;
                scene.set_attr(scroll_id, "layout-grow", "0");
                scene.set_attr(scroll_id, "layout-h", &format!("{auto_h}"));
            }
        }
        scene.set_attr(
            scroll_id,
            "fill",
            if self.disabled {
                &self.palette.disabled_fill
            } else {
                &self.palette.fill
            },
        );
        scene.set_attr(scroll_id, "border-width", "1");
        scene.set_attr(scroll_id, "radius", "4");
        scene.set_attr(scroll_id, "clip", "true");
        scene.set_attr(
            scroll_id,
            "focusable",
            if self.disabled { "false" } else { "true" },
        );
        scene.set_attr(scroll_id, "a11y-role", "list-box");
        scene.set_attr(scroll_id, "a11y-name", &self.a11y_name);
        scene.set_attr(
            scroll_id,
            "a11y-disabled",
            if self.disabled { "true" } else { "false" },
        );
        scene.set_attr(scroll_id, "a11y-actions", "focus");
        next_synth.push(scroll_id);

        let mut row_ids = Vec::with_capacity(self.options.len());
        for (idx, opt) in self.options.iter().enumerate() {
            let row_slot = SLOT_ROW_BASE + (idx as u32) * 3;
            let row_id = choice_synth_id(self.owner_wire_key, row_slot);
            let pill_id = choice_synth_id(self.owner_wire_key, row_slot + 1);
            let text_id = choice_synth_id(self.owner_wire_key, row_slot + 2);

            configure_option_row(
                scene,
                row_id,
                pill_id,
                text_id,
                opt,
                !self.selected_key.is_empty() && opt.key == self.selected_key,
                self.hovered_row == Some(idx) && !self.disabled,
                self.disabled,
                &self.palette,
            );

            row_ids.push(row_id);
            next_synth.extend([row_id, pill_id, text_id]);
            synth_targets.insert(row_id, ChoiceTarget::ListRow { owner, index: idx });
        }

        scene.set_children(scroll_id, &row_ids);
        root_children.push(scroll_id);
        scene.set_children(owner, &root_children);
        self.refresh_listbox_focus_visual(scene);

        let keep: HashSet<NodeId> = next_synth.iter().copied().collect();
        for old_id in &self.synth_nodes {
            if !keep.contains(old_id) {
                synth_targets.remove(old_id);
                scene.remove_node(*old_id);
            }
        }
        synth_targets.insert(scroll_id, ChoiceTarget::ListScroll { owner });
        self.synth_nodes = next_synth;
        self.built_row_count = self.options.len();
    }
}

/// Shared state between an open `combo-box` `ScenePopup` callback and its owning `SceneHost`.
struct PopupComboState {
    owner_hwnd: HWND,
    owner_wire_key: WireKey,
    a11y_name: String,
    options: Vec<ChoiceOption>,
    selected_key: String,
    hovered_idx: Option<usize>,
    palette: ChoicePalette,
}

impl PopupComboState {
    fn selected_index(&self) -> Option<usize> {
        if self.selected_key.is_empty() {
            return None;
        }
        self.options.iter().position(|o| o.key == self.selected_key)
    }

    fn build_scene(&self, scene: &mut Scene) {
        ensure_node(scene, POPUP_ROOT_ID, NodeKind::Box);
        scene.set_attr(POPUP_ROOT_ID, "layout-dir", "column");
        scene.set_attr(POPUP_ROOT_ID, "layout-w", "100%");
        scene.set_attr(POPUP_ROOT_ID, "layout-h", "100%");
        scene.set_attr(POPUP_ROOT_ID, "fill", &self.palette.popup_fill);
        scene.set_attr(POPUP_ROOT_ID, "border-color", &self.palette.popup_border);
        scene.set_attr(POPUP_ROOT_ID, "border-width", "1");
        scene.set_attr(POPUP_ROOT_ID, "radius", "8");
        scene.set_attr(POPUP_ROOT_ID, "clip", "true");

        ensure_node(scene, POPUP_SCROLL_ID, NodeKind::Scroll);
        scene.set_attr(POPUP_SCROLL_ID, "scroll-axis", "y");
        scene.set_attr(POPUP_SCROLL_ID, "layout-dir", "column");
        scene.set_attr(POPUP_SCROLL_ID, "layout-w", "100%");
        scene.set_attr(POPUP_SCROLL_ID, "layout-grow", "1");
        scene.set_attr(
            POPUP_SCROLL_ID,
            "layout-pad",
            &format!("{0},{0},{0},{0}", CHOICE_SCROLL_PAD_DIP),
        );
        scene.set_attr(
            POPUP_SCROLL_ID,
            "layout-gap",
            &format!("{CHOICE_ROW_GAP_DIP}"),
        );
        scene.set_attr(POPUP_SCROLL_ID, "focusable", "true");
        scene.set_attr(POPUP_SCROLL_ID, "a11y-role", "list-box");
        scene.set_attr(POPUP_SCROLL_ID, "a11y-name", &self.a11y_name);

        let mut row_ids = Vec::with_capacity(self.options.len());
        for (idx, opt) in self.options.iter().enumerate() {
            let base = POPUP_ROW_BASE + (idx as u64) * 3;
            let row_id = NodeId(base);
            let pill_id = NodeId(base + 1);
            let text_id = NodeId(base + 2);
            configure_option_row(
                scene,
                row_id,
                pill_id,
                text_id,
                opt,
                !self.selected_key.is_empty() && opt.key == self.selected_key,
                self.hovered_idx == Some(idx),
                false,
                &self.palette,
            );
            row_ids.push(row_id);
        }

        scene.set_children(POPUP_SCROLL_ID, &row_ids);
        scene.set_children(POPUP_ROOT_ID, &[POPUP_SCROLL_ID]);
        scene.set_root(Some(POPUP_ROOT_ID));
        let _ = scene.set_focus(Some(POPUP_SCROLL_ID));
    }

    fn update_row_visual(&self, scene: &mut Scene, idx: usize) {
        if idx >= self.options.len() {
            return;
        }
        let selected = !self.selected_key.is_empty() && self.options[idx].key == self.selected_key;
        let hovered = self.hovered_idx == Some(idx);
        let base = POPUP_ROW_BASE + (idx as u64) * 3;
        let row_id = NodeId(base);
        let pill_id = NodeId(base + 1);
        let text_id = NodeId(base + 2);
        let fill = if selected {
            self.palette.selected_fill.as_str()
        } else if hovered {
            self.palette.item_hover_fill.as_str()
        } else {
            ""
        };
        scene.set_attr(row_id, "fill", fill);
        scene.set_attr(
            row_id,
            "a11y-selected",
            if selected { "true" } else { "false" },
        );
        scene.set_attr(
            pill_id,
            "fill",
            if selected {
                self.palette.accent_pill.as_str()
            } else {
                ""
            },
        );
        scene.set_attr(
            text_id,
            "color",
            if selected {
                self.palette.selected_text.as_str()
            } else {
                self.palette.text.as_str()
            },
        );
    }

    fn row_index_for_node(&self, raw_key: WireKey) -> Option<usize> {
        let raw = raw_key as u64;
        if raw < POPUP_ROW_BASE {
            return None;
        }
        let idx = ((raw - POPUP_ROW_BASE) / 3) as usize;
        (idx < self.options.len()).then_some(idx)
    }
}

/// Active dropdown popup owned by a `SceneHost` for one open `combo-box`.
pub(crate) struct OpenComboPopup {
    pub(crate) owner_node: NodeId,
    popup: ScenePopup,
    state: Rc<RefCell<PopupComboState>>,
}

impl OpenComboPopup {
    /// Open a `ScenePopup` anchored to `widget`'s header box on `owner_hwnd`.
    pub(crate) fn open(
        owner_hwnd: HWND,
        owner_scene: &Scene,
        scale: f32,
        widget: &ChoiceWidget,
        allow_dcomp: bool,
    ) -> Result<Self> {
        let anchor = widget.combo_header_screen_rect(owner_hwnd, owner_scene, scale);
        let (width_px, height_px) = widget.combo_popup_size_px(anchor, scale);
        let gap_px = (2.0 * scale).round() as i32;

        let shared = Rc::new(RefCell::new(PopupComboState {
            owner_hwnd,
            owner_wire_key: widget.owner_wire_key,
            a11y_name: widget.a11y_name.clone(),
            options: widget.options.clone(),
            selected_key: widget.selected_key.clone(),
            hovered_idx: None,
            palette: widget.palette.clone(),
        }));

        let events_state = Rc::clone(&shared);
        let on_events = Box::new(
            move |_popup_hwnd: HWND, popup_host: &mut SceneHost, events: Vec<SceneWireEvent>| {
                let mut should_dismiss = false;
                let mut selected_to_emit: Option<String> = None;

                {
                    let mut st = events_state.borrow_mut();
                    for ev in events {
                        match ev.event {
                            "click" => {
                                if let Some(idx) = st.row_index_for_node(ev.node) {
                                    let chosen = st.options[idx].key.clone();
                                    let prev = st.selected_index();
                                    st.selected_key = chosen.clone();
                                    if let Some(p) = prev {
                                        st.update_row_visual(&mut popup_host.scene, p);
                                    }
                                    st.update_row_visual(&mut popup_host.scene, idx);
                                    selected_to_emit = Some(chosen);
                                    should_dismiss = true;
                                }
                            }
                            "hover-change" => {
                                if let Some(idx) = st.row_index_for_node(ev.node) {
                                    let prev = st.hovered_idx;
                                    if ev.payload == "true" {
                                        st.hovered_idx = Some(idx);
                                    } else if st.hovered_idx == Some(idx) {
                                        st.hovered_idx = None;
                                    }
                                    if prev != st.hovered_idx {
                                        if let Some(p) = prev {
                                            st.update_row_visual(&mut popup_host.scene, p);
                                        }
                                        if let Some(n) = st.hovered_idx {
                                            st.update_row_visual(&mut popup_host.scene, n);
                                        }
                                        let _ = popup_host.present_if_dirty();
                                    }
                                }
                            }
                            "key-down" => {
                                let (key_name, mods_str) =
                                    ev.payload.split_once('|').unwrap_or((&ev.payload, ""));
                                if mods_str.is_empty() {
                                    match key_name {
                                        "Enter" | "Space" => {
                                            if let Some(idx) = st.selected_index() {
                                                selected_to_emit =
                                                    Some(st.options[idx].key.clone());
                                            }
                                            should_dismiss = true;
                                        }
                                        "ArrowDown" | "ArrowUp" | "Home" | "End" | "PageDown"
                                        | "PageUp" => {
                                            let len = st.options.len();
                                            if len > 0 {
                                                let cur = st.selected_index();
                                                let next = match key_name {
                                                    "ArrowDown" => {
                                                        cur.map_or(0, |i| (i + 1).min(len - 1))
                                                    }
                                                    "ArrowUp" => {
                                                        cur.map_or(len - 1, |i| i.saturating_sub(1))
                                                    }
                                                    "Home" => 0,
                                                    "End" => len - 1,
                                                    "PageDown" => cur.map_or(0, |i| {
                                                        (i + COMBO_POPUP_MAX_ROWS).min(len - 1)
                                                    }),
                                                    "PageUp" => cur.map_or(len - 1, |i| {
                                                        i.saturating_sub(COMBO_POPUP_MAX_ROWS)
                                                    }),
                                                    _ => continue,
                                                };
                                                let chosen = st.options[next].key.clone();
                                                if chosen != st.selected_key {
                                                    st.selected_key = chosen.clone();
                                                    if let Some(p) = cur {
                                                        st.update_row_visual(
                                                            &mut popup_host.scene,
                                                            p,
                                                        );
                                                    }
                                                    st.update_row_visual(
                                                        &mut popup_host.scene,
                                                        next,
                                                    );
                                                    scroll_row_into_view(
                                                        &mut popup_host.scene,
                                                        POPUP_SCROLL_ID,
                                                        next,
                                                    );
                                                    let _ = popup_host.present_if_dirty();
                                                    selected_to_emit = Some(chosen);
                                                }
                                            }
                                        }
                                        _ => {}
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                }

                if let Some(chosen_key) = selected_to_emit {
                    let (target_hwnd, wire_key) = {
                        let st = events_state.borrow();
                        (st.owner_hwnd, st.owner_wire_key)
                    };
                    super::enqueue_external_wire_event(
                        target_hwnd,
                        SceneWireEvent {
                            node: wire_key,
                            event: "select",
                            payload: chosen_key,
                        },
                    );
                }

                should_dismiss
            },
        );

        let dismiss_owner_hwnd = owner_hwnd;
        let dismiss_owner_node = widget.owner;
        let on_dismiss = Box::new(move |_reason| {
            super::on_combo_popup_dismissed(dismiss_owner_hwnd, dismiss_owner_node);
        });

        let popup = ScenePopup::new(
            PopupConfig {
                owner: owner_hwnd,
                anchor_screen_rect: anchor,
                desired_width_px: width_px,
                desired_height_px: height_px,
                gap_px,
                title: widget.a11y_name.clone(),
                focusable: true,
                dark_mode: widget.palette.is_dark(),
                transient_backdrop: !widget.palette.high_contrast,
                allow_dcomp,
            },
            Some(on_events),
            Some(on_dismiss),
        )?;

        {
            let mut popup_host = popup.scene_handle().borrow_mut();
            for opt in &widget.options {
                popup_host.ensure_fonts_for_text(&opt.label);
            }
            let st = shared.borrow();
            st.build_scene(&mut popup_host.scene);
            popup_host.layout_to_client();
            if let Some(sel_idx) = st.selected_index() {
                scroll_row_into_view(&mut popup_host.scene, POPUP_SCROLL_ID, sel_idx);
            }
        }
        popup.show()?;

        Ok(Self {
            owner_node: widget.owner,
            popup,
            state: shared,
        })
    }

    /// Refresh popup contents & position when the owning `combo-box` syncs while open.
    pub(crate) fn refresh(
        &mut self,
        owner_hwnd: HWND,
        owner_scene: &Scene,
        scale: f32,
        widget: &ChoiceWidget,
    ) {
        let anchor = widget.combo_header_screen_rect(owner_hwnd, owner_scene, scale);
        let (width_px, height_px) = widget.combo_popup_size_px(anchor, scale);
        let gap_px = (2.0 * scale).round() as i32;

        {
            let mut st = self.state.borrow_mut();
            st.a11y_name = widget.a11y_name.clone();
            st.options = widget.options.clone();
            st.selected_key = widget.selected_key.clone();
            st.palette = widget.palette.clone();
            if let Some(h) = st.hovered_idx
                && h >= st.options.len()
            {
                st.hovered_idx = None;
            }
        }

        if let Ok(mut popup_host) = self.popup.scene_handle().inner().try_borrow_mut() {
            for opt in &widget.options {
                popup_host.ensure_fonts_for_text(&opt.label);
            }
            let st = self.state.borrow();
            st.build_scene(&mut popup_host.scene);
        }
        self.popup.reposition(anchor, width_px, height_px, gap_px);
    }

    /// Close the popup cleanly.
    pub(crate) fn close(&mut self, restore_owner_focus: bool) {
        self.popup.close(restore_owner_focus);
    }

    /// Popup HWND (for tests / diagnostics).
    #[cfg(test)]
    pub(crate) fn hwnd(&self) -> HWND {
        self.popup.hwnd()
    }
}

fn ensure_node(scene: &mut Scene, id: NodeId, kind: NodeKind) {
    if scene.node(id).is_none_or(|n| n.kind != kind) {
        scene.create_node(id, kind);
    }
}

#[allow(clippy::too_many_arguments)]
fn configure_option_row(
    scene: &mut Scene,
    row_id: NodeId,
    pill_id: NodeId,
    text_id: NodeId,
    opt: &ChoiceOption,
    selected: bool,
    hovered: bool,
    disabled: bool,
    palette: &ChoicePalette,
) {
    ensure_node(scene, row_id, NodeKind::Box);
    scene.set_attr(row_id, "layout-dir", "row");
    scene.set_attr(row_id, "layout-align", "center");
    scene.set_attr(row_id, "layout-w", "100%");
    scene.set_attr(row_id, "layout-h", &format!("{CHOICE_ROW_HEIGHT_DIP}"));
    scene.set_attr(row_id, "layout-shrink", "0");
    scene.set_attr(row_id, "layout-pad", "0,10,0,6");
    scene.set_attr(row_id, "layout-gap", "8");
    scene.set_attr(row_id, "radius", "4");
    scene.set_attr(
        row_id,
        "cursor",
        if disabled { "default" } else { "pointer" },
    );
    let fill = if selected {
        palette.selected_fill.as_str()
    } else if hovered {
        palette.item_hover_fill.as_str()
    } else {
        ""
    };
    scene.set_attr(row_id, "fill", fill);
    scene.set_attr(row_id, "a11y-role", "list-box-option");
    scene.set_attr(
        row_id,
        "a11y-name",
        if opt.label.is_empty() {
            &opt.key
        } else {
            &opt.label
        },
    );
    scene.set_attr(
        row_id,
        "a11y-selected",
        if selected { "true" } else { "false" },
    );
    scene.set_attr(
        row_id,
        "a11y-disabled",
        if disabled { "true" } else { "false" },
    );
    scene.set_attr(row_id, "a11y-actions", "click");

    ensure_node(scene, pill_id, NodeKind::Box);
    scene.set_attr(pill_id, "layout-w", "3");
    scene.set_attr(pill_id, "layout-h", "16");
    scene.set_attr(pill_id, "layout-shrink", "0");
    scene.set_attr(pill_id, "radius", "1.5");
    scene.set_attr(
        pill_id,
        "fill",
        if selected {
            palette.accent_pill.as_str()
        } else {
            ""
        },
    );

    ensure_node(scene, text_id, NodeKind::Text);
    scene.set_attr(text_id, "layout-grow", "1");
    scene.set_attr(text_id, "font-family", &palette.font_family);
    scene.set_attr(text_id, "font-size", &palette.font_size);
    scene.set_attr(
        text_id,
        "color",
        if disabled {
            palette.disabled_text.as_str()
        } else if selected {
            palette.selected_text.as_str()
        } else {
            palette.text.as_str()
        },
    );
    scene.set_attr(text_id, "text-wrap", "ellipsis");
    scene.set_text(text_id, &opt.label);

    scene.set_children(row_id, &[pill_id, text_id]);
}

fn scroll_row_into_view(scene: &mut Scene, scroll_id: NodeId, row_index: usize) {
    let Some((cur_y, view_h)) = scene
        .node(scroll_id)
        .map(|n| (n.scroll_y as f32, n.abs_rect.height() as f32))
    else {
        return;
    };
    if view_h <= 0.0 {
        return;
    }
    let stride = CHOICE_ROW_HEIGHT_DIP + CHOICE_ROW_GAP_DIP;
    let row_top = CHOICE_SCROLL_PAD_DIP + (row_index as f32) * stride;
    let row_bottom = row_top + CHOICE_ROW_HEIGHT_DIP + CHOICE_SCROLL_PAD_DIP;
    let target_y = if row_top < cur_y {
        (row_top - CHOICE_SCROLL_PAD_DIP).max(0.0)
    } else if row_bottom > cur_y + view_h {
        (row_bottom - view_h).max(0.0)
    } else {
        return;
    };
    scene.set_scroll_offset(scroll_id, 0.0, f64::from(target_y));
}
