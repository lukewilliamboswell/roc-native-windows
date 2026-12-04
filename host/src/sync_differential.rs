//! The differential oracle for incremental sync: random edit batches on a
//! mounted window, synced with `Surface::sync_changed` in one `TestHost`
//! and with the full reference walk in another, must leave both windows in
//! the same native state and layout after every batch.
//!
//! The generator works at UI level. It builds columns, rows, panels and
//! tab pages of texts, buttons, checkboxes, toggle switches, sliders, text
//! fields, progress bars, option lists, radio groups, list views and
//! images, then edits them: attributes that change content, layout,
//! enabled state (of a control or one radio), labels, sort arrows and
//! colour, text,
//! inserted subtrees, removals, moves, a text that replaces an element's
//! children, new or cleared image rasters, and appearance changes. Some
//! cases mount progress bars thousands of pixels tall, so the content runs
//! past the 32,767 pixels a child window's top can be set to and up to
//! about 120,000, and scroll both windows to the same positions between
//! edits. After each batch it compares the two windows' `NativeSnapshot`s
//! (class, text, rect, visibility, enabled and check state, slider
//! position, colours, z-order) and the placements of their last arrange.
//! A failure shrinks with ddmin over the edits and prints the run seed.
//!
//! `ROC_HOST_ITERS` sets the number of batches (default 300), in cases of
//! up to 12 batches each. `ROC_HOST_SEED` replays a run.

use crate::native_snapshot::NativeSnapshot;
use crate::oracle::rng::{self, Rng};
use crate::oracle::shrink::ddmin;
use crate::test_host::{CONTENT, TestHost, WINDOW};
use crate::wire::{Kind, Tree};
use crate::wire_builder::Commands;
use std::collections::BTreeMap;

const LIGHT: &str = "light;0,120,215;system;system";
const APPEARANCES: &[&str] = &[
    "light;0,120,215;system;system",
    "light;0,200,56;system;system",
    "dark;0,120,215;system;system",
    "dark;200,40,40;system;accent",
];
const CONTAINERS: &[&str] = &["ui-vstack", "ui-hstack", "ui-panel"];
const LEAVES: &[&str] = &[
    "ui-text",
    "ui-status-text",
    "ui-button",
    "ui-checkbox",
    "ui-toggle-switch",
    "ui-slider",
    "ui-text-field",
    "textarea",
    "ui-progress-bar",
    "ui-combo-box",
    "ui-list-box",
    "ui-radio-group",
    "ui-list-view",
    "ui-tree-view",
    "ui-image",
    "ui-spacer",
];
const WORDS: &[&str] = &[
    "",
    "Save",
    "Save & Close",
    "Row",
    "Notifications",
    "A much longer caption that wraps",
    "x",
];

/// One generated edit. Ids are wire ids; an edit that no longer applies
/// after shrinking is skipped.
#[derive(Clone, Debug)]
enum Edit {
    Insert {
        id: u32,
        parent: u32,
        before: u32,
        node: Shape,
    },
    Remove(u32),
    Move {
        id: u32,
        before: u32,
    },
    Attr {
        id: u32,
        name: &'static str,
        value: Option<String>,
    },
    /// Opcode 12: a text node's text, or an element's children replaced.
    Text {
        id: u32,
        text: String,
    },
    Appearance(&'static str),
    /// New pixels for an image's raster child, or none (shade 0), as an
    /// attachment or a finished image hands them to the window.
    Raster {
        id: u32,
        shade: u8,
    },
    /// Scroll both windows to this position, after the batch's commands.
    Scroll(i32),
}

/// A subtree to insert, with its own wire ids.
#[derive(Clone, Debug)]
struct Shape {
    tag: &'static str,
    attrs: Vec<(&'static str, String)>,
    children: Vec<(u32, Child)>,
}

#[derive(Clone, Debug)]
enum Child {
    Text(String),
    Element(Shape),
}

struct Gen {
    rng: Rng,
    next: u32,
}

impl Gen {
    fn id(&mut self) -> u32 {
        self.next += 1;
        self.next
    }

    fn word(&mut self) -> String {
        (*self.rng.pick(WORDS)).to_owned()
    }

    /// A progress bar thousands of pixels tall.
    fn tall(&mut self) -> Shape {
        Shape {
            tag: "ui-progress-bar",
            attrs: vec![
                ("height", self.rng.range(1000, 4096).to_string()),
                ("progress", "3/10".into()),
            ],
            children: Vec::new(),
        }
    }

    fn shape(&mut self, depth: u32) -> Shape {
        if self.rng.chance(3) {
            return self.tall();
        }
        let container = depth < 3 && self.rng.chance(30);
        let tag = if container {
            *self.rng.pick(CONTAINERS)
        } else if depth < 2 && self.rng.chance(5) {
            "ui-tabs"
        } else {
            *self.rng.pick(LEAVES)
        };
        let mut shape = Shape {
            tag,
            attrs: Vec::new(),
            children: Vec::new(),
        };
        for _ in 0..self.rng.below(3) {
            if let Some((name, value)) = self.attr(tag) {
                shape.attrs.push((name, value.unwrap_or_default()));
            }
        }
        match tag {
            "ui-vstack" | "ui-hstack" | "ui-panel" => {
                for _ in 0..self.rng.below(4) {
                    let id = self.id();
                    shape
                        .children
                        .push((id, Child::Element(self.shape(depth + 1))));
                }
            }
            "ui-list-view" => {
                let column = self.id();
                let heading = self.id();
                shape.children.push((
                    column,
                    Child::Element(Shape {
                        tag: "ui-list-column",
                        attrs: vec![("list-key", "c0".into())],
                        children: vec![(heading, Child::Text("Name".into()))],
                    }),
                ));
                for _ in 0..self.rng.below(4) {
                    let (row, cell, text) = (self.id(), self.id(), self.id());
                    let word = self.word();
                    shape.children.push((
                        row,
                        Child::Element(Shape {
                            tag: "ui-list-row",
                            attrs: vec![("list-key", format!("r{row}"))],
                            children: vec![(
                                cell,
                                Child::Element(Shape {
                                    tag: "ui-list-cell",
                                    attrs: vec![("list-key", "c0".into())],
                                    children: vec![(text, Child::Text(word))],
                                }),
                            )],
                        }),
                    ));
                }
            }
            "ui-text" | "ui-status-text" | "ui-button" => {
                let id = self.id();
                let word = self.word();
                shape.children.push((id, Child::Text(word)));
            }
            "ui-tree-view" => {
                shape.attrs.push(("label", "Folders".into()));
                let branch = self.id();
                let leaf = self.id();
                let expanded = if self.rng.chance(50) { "true" } else { "false" };
                shape.children.push((
                    branch,
                    Child::Element(Shape {
                        tag: "ui-tree-node",
                        attrs: vec![
                            ("key", "b0".into()),
                            ("label", self.word()),
                            ("parent", String::new()),
                            ("expanded", expanded.into()),
                        ],
                        children: Vec::new(),
                    }),
                ));
                shape.children.push((
                    leaf,
                    Child::Element(Shape {
                        tag: "ui-tree-node",
                        attrs: vec![
                            ("key", "l0".into()),
                            ("label", self.word()),
                            ("parent", "1b0".into()),
                        ],
                        children: Vec::new(),
                    }),
                ));
            }
            "ui-image" => {
                let size = |rng: &mut Rng| rng.range(0, 48).to_string();
                shape.attrs.push(("width", size(&mut self.rng)));
                shape.attrs.push(("height", size(&mut self.rng)));
                if self.rng.chance(50) {
                    shape.attrs.push(("fit", "contain".into()));
                }
                let id = self.id();
                shape.children.push((
                    id,
                    Child::Element(Shape {
                        tag: "ui-image-raster",
                        attrs: Vec::new(),
                        children: Vec::new(),
                    }),
                ));
            }
            "ui-combo-box" | "ui-list-box" | "ui-radio-group" | "ui-tabs" => {
                for index in 0..1 + self.rng.below(3) {
                    let id = self.id();
                    shape
                        .children
                        .push((id, Child::Element(self.choice(index))));
                }
                shape.attrs.push(("selected", "k0".into()));
                if tag == "ui-tabs" {
                    let page = Shape {
                        tag: "ui-tab-panel",
                        attrs: Vec::new(),
                        children: (0..self.rng.below(3))
                            .map(|_| {
                                let id = self.id();
                                (id, Child::Element(self.shape(depth + 1)))
                            })
                            .collect(),
                    };
                    let id = self.id();
                    shape.children.push((id, Child::Element(page)));
                }
            }
            _ => {}
        }
        shape
    }

    fn choice(&mut self, index: u64) -> Shape {
        Shape {
            tag: "ui-choice",
            attrs: vec![("key", format!("k{index}")), ("label", self.word())],
            children: Vec::new(),
        }
    }

    /// An attribute this tag reads, with a valid value or none.
    fn attr(&mut self, tag: &str) -> Option<(&'static str, Option<String>)> {
        let pick = |rng: &mut Rng, values: &[&str]| -> Option<String> {
            let value = *rng.pick(values);
            (!value.is_empty()).then(|| value.to_owned())
        };
        let flag = |rng: &mut Rng| pick(rng, &["", "true", "false"]);
        let number = |rng: &mut Rng, low: i32, high: i32| Some(rng.range(low, high).to_string());
        let rng = &mut self.rng;
        Some(match (tag, rng.below(5)) {
            ("ui-vstack" | "ui-hstack", 0) => ("padding", number(rng, 0, 16)),
            ("ui-vstack" | "ui-hstack", 1) => ("spacing", number(rng, 0, 12)),
            ("ui-hstack", 2) => ("stack-below", number(rng, 0, 900)),
            ("ui-vstack" | "ui-hstack", 4) => (
                "align",
                pick(rng, &["", "start", "center", "end", "stretch"]),
            ),
            ("ui-panel", 0) => (
                "surface",
                pick(
                    rng,
                    &["", "inset", "elevated", "accent-tint", "transparent"],
                ),
            ),
            ("ui-panel", 1) => ("border", pick(rng, &["", "none", "subtle", "outline"])),
            ("ui-panel", 2) => ("padding", number(rng, 0, 16)),
            ("ui-panel", 4) => ("radius", number(rng, 0, 16)),
            ("ui-text" | "ui-status-text", 0) => {
                ("text-tone", pick(rng, &["", "secondary", "accent"]))
            }
            ("ui-text" | "ui-status-text", 1) => {
                ("text-align", pick(rng, &["", "start", "center", "end"]))
            }
            ("ui-text" | "ui-status-text", 2) => ("ellipsize-end", flag(rng)),
            ("ui-text" | "ui-status-text", _) => {
                ("text-style", pick(rng, &["", "title", "caption"]))
            }
            ("ui-button", 0) => ("emphasis", pick(rng, &["", "accent", "subtle"])),
            ("ui-checkbox" | "ui-toggle-switch", 0) => ("title", Some(self.word())),
            ("ui-checkbox" | "ui-toggle-switch", 1) => ("checked", flag(&mut self.rng)),
            ("ui-slider", 0) => ("value", number(rng, -10, 110)),
            (
                "ui-slider" | "ui-text-field" | "textarea" | "ui-progress-bar" | "ui-combo-box"
                | "ui-list-box",
                1,
            ) => ("label", Some(self.word())),
            ("ui-text-field" | "textarea", 0) => ("value", Some(self.word())),
            ("ui-text-field" | "textarea", 2) => ("placeholder", Some(self.word())),
            ("ui-progress-bar", 2) => ("height", number(rng, 0, 4096)),
            ("ui-progress-bar", 0) => (
                "progress",
                pick(rng, &["", "idle", "indeterminate", "3/10", "10/10"]),
            ),
            ("ui-combo-box" | "ui-list-box" | "ui-radio-group" | "ui-tabs", 0) => {
                ("selected", pick(rng, &["k0", "k1", "k2"]))
            }
            ("ui-choice", 0 | 1) => ("label", Some(self.word())),
            ("ui-tree-node", 0) => ("expanded", flag(rng)),
            ("ui-tree-node", 1) => ("label", Some(self.word())),
            ("ui-tree-view", 0) => ("selected", pick(rng, &["", "b0", "l0"])),
            ("ui-list-view", 0) => ("sort", pick(rng, &["", "+c0", "-c0"])),
            ("ui-image", 0) => ("width", number(rng, 0, 48)),
            ("ui-image", 1) => ("fit", pick(rng, &["", "contain", "stretch"])),
            (_, 3) => ("enabled", flag(rng)),
            (_, 2) => ("fill", flag(rng)),
            _ => return None,
        })
    }
}

/// Live nodes by wire id: (tag or `None` for a text node, parent id).
type Live = BTreeMap<u32, (Option<&'static str>, u32)>;

fn track(live: &mut Live, parent: u32, id: u32, child: &Child) {
    match child {
        Child::Text(_) => {
            live.insert(id, (None, parent));
        }
        Child::Element(shape) => {
            live.insert(id, (Some(shape.tag), parent));
            for (child_id, child) in &shape.children {
                track(live, id, *child_id, child);
            }
        }
    }
}

fn forget(live: &mut Live, id: u32) {
    let children: Vec<u32> = live
        .iter()
        .filter(|(_, (_, parent))| *parent == id)
        .map(|(&child, _)| child)
        .collect();
    for child in children {
        forget(live, child);
    }
    live.remove(&id);
}

fn holds_children(tag: Option<&str>) -> bool {
    matches!(
        tag,
        Some("ui-vstack" | "ui-hstack" | "ui-panel" | "ui-tab-panel" | "ui-window-content")
    )
}

/// Generate one edit against the live nodes, updating them.
fn generate(maker: &mut Gen, live: &mut Live) -> Edit {
    let ids: Vec<u32> = live.keys().copied().collect();
    loop {
        let id = *maker.rng.pick(&ids);
        let (tag, parent) = live[&id];
        match maker.rng.below(20) {
            0..=4 if holds_children(tag) => {
                let new = maker.id();
                let node = maker.shape(1);
                let siblings: Vec<u32> = live
                    .iter()
                    .filter(|(_, (_, p))| *p == id)
                    .map(|(&k, _)| k)
                    .collect();
                let before = if siblings.is_empty() || maker.rng.chance(50) {
                    0
                } else {
                    *maker.rng.pick(&siblings)
                };
                track(live, id, new, &Child::Element(node.clone()));
                return Edit::Insert {
                    id: new,
                    parent: id,
                    before,
                    node,
                };
            }
            5 | 6 if id != CONTENT && tag != Some("ui-tab-panel") => {
                forget(live, id);
                return Edit::Remove(id);
            }
            7 | 8 if id != CONTENT => {
                let siblings: Vec<u32> = live
                    .iter()
                    .filter(|&(&k, &(_, p))| p == parent && k != id)
                    .map(|(&k, _)| k)
                    .collect();
                let before = if siblings.is_empty() || maker.rng.chance(30) {
                    0
                } else {
                    *maker.rng.pick(&siblings)
                };
                return Edit::Move { id, before };
            }
            9..=11 if tag.is_none() => {
                return Edit::Text {
                    id,
                    text: maker.word(),
                };
            }
            12 if matches!(tag, Some("ui-text" | "ui-status-text" | "ui-button")) => {
                // Replaces the element's text children with one new text.
                let children: Vec<u32> = live
                    .iter()
                    .filter(|(_, (_, p))| *p == id)
                    .map(|(&k, _)| k)
                    .collect();
                for child in children {
                    forget(live, child);
                }
                return Edit::Text {
                    id,
                    text: maker.word(),
                };
            }
            14 | 15 if tag == Some("ui-image-raster") => {
                return Edit::Raster {
                    id,
                    shade: maker.rng.below(4) as u8,
                };
            }
            13 if maker.rng.chance(25) => {
                return Edit::Appearance(maker.rng.pick(APPEARANCES));
            }
            14 | 15 => {
                let position = match maker.rng.below(6) {
                    0 => 0,
                    1 => 18,
                    2 => i32::MAX,
                    3 => 33_000,
                    _ => maker.rng.range(0, 120_000),
                };
                return Edit::Scroll(position);
            }
            _ => {
                if let Some(tag) = tag
                    && tag != "ui-window-content"
                    && let Some((name, value)) = maker.attr(tag)
                {
                    return Edit::Attr { id, name, value };
                }
            }
        }
    }
}

fn insert(c: &mut Commands, id: u32, parent: u32, before: u32, child: &Child) {
    match child {
        Child::Text(text) => {
            c.text(id, parent, before, text);
        }
        Child::Element(shape) => {
            c.element(id, parent, before, shape.tag);
            for (name, value) in &shape.attrs {
                c.attr(id, name, Some(value));
            }
            for (child_id, child) in &shape.children {
                insert(c, *child_id, id, 0, child);
            }
        }
    }
}

fn ids(child: &Child, id: u32, out: &mut Vec<u32>) {
    out.push(id);
    if let Child::Element(shape) = child {
        for (child_id, child) in &shape.children {
            ids(child, *child_id, out);
        }
    }
}

/// Add `edit` to `c` if it still applies to `tree`, as it may not once
/// shrinking drops the edits it depended on.
fn encode(tree: &Tree, edit: &Edit, c: &mut Commands) -> bool {
    let key = |id| tree.key(id);
    let tag = |id| {
        key(id).and_then(|key| match &tree.node(key).kind {
            Kind::Element(tag) => Some(tag.clone()),
            _ => None,
        })
    };
    let sibling = |id: u32, before: u32| {
        before == 0
            || (before != id
                && key(before)
                    .is_some_and(|b| tree.parent(b) == key(id).and_then(|k| tree.parent(k))))
    };
    match edit {
        Edit::Insert {
            id,
            parent,
            before,
            node,
        } => {
            let child = Child::Element(node.clone());
            let mut new = Vec::new();
            ids(&child, *id, &mut new);
            let anchored =
                *before == 0 || key(*before).is_some_and(|b| tree.parent(b) == key(*parent));
            if !holds_children(tag(*parent).as_deref())
                || !anchored
                || new.iter().any(|&id| key(id).is_some())
            {
                return false;
            }
            insert(c, *id, *parent, *before, &child);
        }
        Edit::Remove(id) => {
            if key(*id).is_none() || *id == CONTENT || tag(*id).as_deref() == Some("ui-tab-panel") {
                return false;
            }
            c.remove(*id);
        }
        Edit::Move { id, before } => {
            if key(*id).is_none() || *id == CONTENT || !sibling(*id, *before) {
                return false;
            }
            c.move_before(*id, *before);
        }
        Edit::Attr { id, name, value } => {
            if tag(*id).is_none() {
                return false;
            }
            c.attr(*id, name, value.as_deref());
        }
        Edit::Text { id, text } => {
            let Some(key) = key(*id) else { return false };
            let ok = match &tree.node(key).kind {
                Kind::Text => true,
                Kind::Element(tag) => {
                    tag == "ui-text" || tag == "ui-status-text" || tag == "ui-button"
                }
                Kind::Comment => false,
            };
            if !ok {
                return false;
            }
            c.set_text(*id, text);
        }
        Edit::Appearance(appearance) => {
            c.attr(WINDOW, "appearance", Some(appearance));
        }
        Edit::Raster { .. } | Edit::Scroll(_) => return false,
    }
    true
}

/// A small solid raster of `shade`, or no raster for shade 0.
fn raster(shade: u8) -> Option<std::sync::Arc<crate::raster::Pixels>> {
    (shade != 0).then(|| {
        let rgba = [shade * 60, 90, 255 - shade * 60, 255].repeat(4 * usize::from(shade));
        std::sync::Arc::new(
            crate::raster::Pixels::from_rgba(2, 2 * u32::from(shade), rgba).unwrap(),
        )
    })
}

thread_local! {
    /// Batches compared, cases that ended in an app error, and edits
    /// dropped because they no longer applied, for the coverage report.
    static STATS: std::cell::Cell<(u64, u64, u64)> = const { std::cell::Cell::new((0, 0, 0)) };
}

fn count(compared: u64, errors: u64, dropped: u64) {
    STATS.with(|stats| {
        let (a, b, c) = stats.get();
        stats.set((a + compared, b + errors, c + dropped));
    });
}

/// Apply each batch to an incrementally synced host and a fully synced
/// one, and describe the first difference.
fn replay(batches: &[(usize, Edit)]) -> Option<String> {
    let mut incremental = TestHost::mount(LIGHT, |_| {});
    let mut reference = TestHost::reference(LIGHT, |_| {});
    let mut grouped: BTreeMap<usize, Vec<&Edit>> = BTreeMap::new();
    for (batch, edit) in batches {
        grouped.entry(*batch).or_default().push(edit);
    }
    // A third tree, ahead of the hosts' by the batch being built, so each
    // edit is checked against the ones before it.
    let mut scratch = Tree::new();
    Commands::new()
        .element(WINDOW, 0, 0, "ui-window")
        .element(CONTENT, WINDOW, 0, "ui-window-content")
        .attr(WINDOW, "appearance", Some(LIGHT))
        .apply(&mut scratch)
        .unwrap();
    for (batch, edits) in grouped {
        let mut commands = Commands::new();
        // Raster inputs land after the batch's commands and before its
        // sync, as App::flush hands them over.
        let mut rasters = Vec::new();
        let mut scrolls = Vec::new();
        for edit in edits {
            if let Edit::Scroll(position) = edit {
                scrolls.push(*position);
                continue;
            }
            if let Edit::Raster { id, shade } = edit {
                if scratch.key(*id).is_some() {
                    rasters.push((*id, raster(*shade)));
                } else {
                    count(0, 0, 1);
                }
                continue;
            }
            let mut one = Commands::new();
            if encode(&scratch, edit, &mut one) && one.apply(&mut scratch).is_ok() {
                commands.extend(&one);
            } else {
                count(0, 0, 1);
            }
        }
        let ours = incremental.try_apply_rasters(&commands, &rasters);
        let theirs = reference.try_apply_rasters(&commands, &rasters);
        match (ours, theirs) {
            (Ok(_), Ok(_)) => {}
            // An error ends the app, so both must fail on the same batch. Which
            // invalid control each reports first can differ.
            (Err(_), Err(_)) => {
                count(0, 1, 0);
                return None;
            }
            (a, b) => {
                return Some(format!(
                    "batch {batch}: incremental {:?}, reference {:?}",
                    a.err(),
                    b.err()
                ));
            }
        }
        count(1, 0, 0);
        for position in scrolls {
            incremental.scroll_to(position);
            reference.scroll_to(position);
        }
        let a = NativeSnapshot::take(
            incremental.window(),
            incremental.surface(),
            &incremental.tree,
        );
        let b = NativeSnapshot::take(reference.window(), reference.surface(), &reference.tree);
        let lines = a.differences(&b, &incremental.tree);
        if !lines.is_empty() {
            return Some(format!("batch {batch}:\n  {}", lines.join("\n  ")));
        }
        let (a, b) = (
            incremental.surface().placements(),
            reference.surface().placements(),
        );
        if a != b {
            let first = a.iter().zip(b).position(|(a, b)| a != b);
            return Some(format!(
                "batch {batch}: placements differ at {first:?}: incremental {:?}, reference {:?}",
                first.and_then(|i| a.get(i)),
                first.and_then(|i| b.get(i)),
            ));
        }
    }
    None
}

#[test]
fn incremental_sync_matches_the_full_reference_sync() {
    let seed = rng::seed();
    let batches = rng::iterations(300);
    let mut done = 0;
    let mut case = 0u64;
    let (mut edits_total, mut applied) = (0usize, 0usize);
    while done < batches {
        let mut maker = Gen {
            rng: Rng::case(seed, case),
            next: 1000,
        };
        let mut live = Live::new();
        live.insert(CONTENT, (Some("ui-window-content"), WINDOW));
        let mut steps = Vec::new();
        // The first batch mounts a column, the rest edit it.
        let root = maker.id();
        let mut children: Vec<(u32, Child)> = (0..2 + maker.rng.below(5))
            .map(|_| {
                let id = maker.id();
                (id, Child::Element(maker.shape(1)))
            })
            .collect();
        // Content taller than a child window's top can be set to.
        if maker.rng.chance(30) {
            for _ in 0..10 + maker.rng.below(30) {
                let at = maker.rng.index(children.len() + 1);
                let id = maker.id();
                let tall = maker.tall();
                children.insert(at, (id, Child::Element(tall)));
            }
        }
        let column = Shape {
            tag: "ui-vstack",
            attrs: Vec::new(),
            children,
        };
        track(&mut live, CONTENT, root, &Child::Element(column.clone()));
        steps.push((
            0,
            Edit::Insert {
                id: root,
                parent: CONTENT,
                before: 0,
                node: column,
            },
        ));
        let count = (1 + maker.rng.below(12) as usize).min(batches - done);
        for batch in 1..=count {
            for _ in 0..1 + maker.rng.below(3) {
                steps.push((batch, generate(&mut maker, &mut live)));
            }
        }
        edits_total += steps.len();
        applied += count;
        if let Some(problem) = replay(&steps) {
            let shrunk = ddmin(steps.clone(), |list| replay(list).is_some());
            let problem = replay(&shrunk).unwrap_or(problem);
            panic!(
                "incremental sync differs from the full sync (ROC_HOST_SEED={seed:#x}, case {case})\n{problem}\nshrunk to {} of {} edits:\n{shrunk:#?}",
                shrunk.len(),
                steps.len()
            );
        }
        done += count;
        case += 1;
    }
    let (compared, errors, dropped) = STATS.with(std::cell::Cell::get);
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!(
            "sync differential: seed {seed:#x}, {case} cases, {applied} batches generated, {compared} compared, {edits_total} edits ({dropped} dropped), {errors} cases ended in an app error"
        );
    }
    assert!(
        compared * 2 >= applied as u64,
        "too few batches compared: {compared} of {applied}"
    );
}
