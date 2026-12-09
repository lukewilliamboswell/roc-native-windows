//! A naive reference model of `wire::Tree`, and a property test that
//! drives both with the same random edits.
//!
//! The model is a `Vec` of nodes with linear id lookup, whole-value clones
//! for atomicity and a before/after diff for change recording: slow, short
//! and obviously right. After every edit the real tree must agree with it
//! on success or failure, pass `check_invariants`, have the same
//! canonical form, and record the same changes.

use super::rng::{self, Rng};
use super::shrink::ddmin;
use crate::wire::{Canonical, CanonicalNode, Listener, Reader, Tree};
use crate::wire_builder::{Commands, HoleSpec, HoleValue, TemplateNode, TemplateSpec};
use std::collections::{BTreeMap, BTreeSet};
use std::panic::{AssertUnwindSafe, catch_unwind};

/// The deepest parent the tree admits a child under, counted from 0.
const MAX_DEPTH: usize = 256;

/// One view command, by meaning rather than by byte.
#[derive(Clone, Debug)]
pub(crate) enum Edit {
    Template(u32, TemplateSpec),
    Instantiate {
        id: u32,
        parent: u32,
        before: u32,
        template: u32,
        holes: Vec<HoleValue>,
    },
    Element(u32, u32, u32, String),
    Text(u32, u32, u32, String),
    Comment(u32, u32, u32, String),
    Attr(u32, String, Option<String>),
    Prop(u32, u8, String),
    Listen(u32, u32, String),
    SetText(u32, String),
    HoleText(u32, u8, String),
    HoleAttr(u32, u8, Option<String>),
    HoleProp(u32, u8, String),
    Move(u32, u32),
    Remove(u32),
    Clear(u32),
}

impl Edit {
    pub(crate) fn encode(&self) -> Commands {
        let mut c = Commands::new();
        match self {
            Edit::Template(id, spec) => c.template(*id, &spec.encode()),
            Edit::Instantiate {
                id,
                parent,
                before,
                template,
                holes,
            } => c.instantiate(*id, *parent, *before, *template, holes),
            Edit::Element(id, parent, before, tag) => c.element(*id, *parent, *before, tag),
            Edit::Text(id, parent, before, text) => c.text(*id, *parent, *before, text),
            Edit::Comment(id, parent, before, text) => c.comment(*id, *parent, *before, text),
            Edit::Attr(id, name, value) => c.attr(*id, name, value.as_deref()),
            Edit::Prop(id, prop, value) => c.prop(*id, *prop, value),
            Edit::Listen(id, handler, event) => c.listen(*id, *handler, event),
            Edit::SetText(id, text) => c.set_text(*id, text),
            Edit::HoleText(row, hole, text) => c.hole_text(*row, *hole, text),
            Edit::HoleAttr(row, hole, value) => c.hole_attr(*row, *hole, value.as_deref()),
            Edit::HoleProp(row, hole, value) => c.hole_prop(*row, *hole, value),
            Edit::Move(id, before) => c.move_before(*id, *before),
            Edit::Remove(id) => c.remove(*id),
            Edit::Clear(id) => c.clear(*id),
        };
        c
    }
}

/// Apply exactly one encoded command, ignoring any bytes after it.
fn apply_one(tree: &mut Tree, bytes: &[u8]) -> crate::Result<()> {
    let mut reader = Reader::new(bytes);
    let opcode = reader.u8()?;
    match tree.command(opcode, &mut reader)? {
        true => Ok(()),
        false => Err(format!("opcode {opcode} is not a view command")),
    }
}

fn property(id: u8) -> Result<&'static str, Outcome> {
    match id {
        1 => Ok("value"),
        2 => Ok("checked"),
        3 => Ok("pointer-zone"),
        4 => Ok("keymap-down"),
        5 => Ok("keymap-up"),
        _ => Err(Outcome::Rejected),
    }
}

/// Why the model did not apply an edit.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Outcome {
    /// The tree must reject it and stay as it was.
    Rejected,
    /// Its bytes do not match what the tree will read (hole values for a
    /// template that has since changed), so the model cannot say. Only a
    /// shrunk replay produces these.
    Unmodelled,
}

#[derive(Clone, Debug, PartialEq)]
struct MNode {
    id: Option<u32>,
    kind: String,
    text: String,
    attrs: BTreeMap<String, String>,
    listeners: BTreeMap<String, Listener>,
    children: Vec<usize>,
    parent: Option<usize>,
    holes: Vec<(usize, HoleSpec)>,
}

impl MNode {
    fn new(kind: String, text: String) -> Self {
        Self {
            id: None,
            kind,
            text,
            attrs: BTreeMap::new(),
            listeners: BTreeMap::new(),
            children: Vec::new(),
            parent: None,
            holes: Vec::new(),
        }
    }

    fn value(
        &self,
    ) -> (
        &String,
        &BTreeMap<String, String>,
        &BTreeMap<String, Listener>,
    ) {
        (&self.text, &self.attrs, &self.listeners)
    }
}

/// The reference tree. Node 0 is the root; removed nodes become `None`.
#[derive(Clone, Debug)]
pub(crate) struct ModelTree {
    nodes: Vec<Option<MNode>>,
    templates: Vec<(u32, TemplateSpec)>,
    refs: Vec<(u32, usize)>,
    changed: BTreeSet<usize>,
    structure: BTreeSet<usize>,
}

type Step<T> = Result<T, Outcome>;

impl ModelTree {
    pub(crate) fn new() -> Self {
        let mut root = MNode::new("element:".into(), String::new());
        root.id = Some(0);
        Self {
            nodes: vec![Some(root)],
            templates: Vec::new(),
            refs: Vec::new(),
            changed: BTreeSet::new(),
            structure: BTreeSet::new(),
        }
    }

    fn live(&self) -> impl Iterator<Item = (usize, &MNode)> {
        self.nodes
            .iter()
            .enumerate()
            .filter_map(|(at, node)| node.as_ref().map(|node| (at, node)))
    }

    fn at(&self, at: usize) -> &MNode {
        self.nodes[at].as_ref().unwrap()
    }

    fn at_mut(&mut self, at: usize) -> &mut MNode {
        self.nodes[at].as_mut().unwrap()
    }

    fn lookup(&self, id: u32) -> Step<usize> {
        self.live()
            .find(|(_, node)| node.id == Some(id))
            .map(|(at, _)| at)
            .ok_or(Outcome::Rejected)
    }

    fn has_id(&self, id: u32) -> bool {
        self.lookup(id).is_ok()
    }

    fn template(&self, id: u32) -> Option<&TemplateSpec> {
        self.templates
            .iter()
            .find(|(own, _)| *own == id)
            .map(|(_, spec)| spec)
    }

    /// Fail unless `parent` may take a child: not `moving` or inside it,
    /// and at most `MAX_DEPTH` below the root.
    fn admit(&self, parent: usize, moving: Option<usize>) -> Step<()> {
        let mut chain = Vec::new();
        let mut at = Some(parent);
        while let Some(node) = at {
            chain.push(node);
            at = self.at(node).parent;
        }
        if chain.len() > MAX_DEPTH + 1 || moving.is_some_and(|key| chain.contains(&key)) {
            return Err(Outcome::Rejected);
        }
        Ok(())
    }

    /// The parent and index a new node at (`parent_id`, `before_id`) takes.
    fn placement(&self, parent_id: u32, before_id: u32) -> Step<(usize, usize)> {
        let parent = self.lookup(parent_id)?;
        let before = (before_id != 0)
            .then(|| self.lookup(before_id))
            .transpose()?;
        let parent = before
            .and_then(|before| self.at(before).parent)
            .unwrap_or(parent);
        let index = match before {
            Some(before) => self
                .at(parent)
                .children
                .iter()
                .position(|&child| child == before)
                .ok_or(Outcome::Rejected)?,
            None => self.at(parent).children.len(),
        };
        self.admit(parent, None)?;
        Ok((parent, index))
    }

    fn push(&mut self, node: MNode, parent: usize, index: usize) -> usize {
        let at = self.nodes.len();
        self.nodes.push(Some(MNode {
            parent: Some(parent),
            ..node
        }));
        self.at_mut(parent).children.insert(index, at);
        at
    }

    /// Drop a node's subtree and the refs that point into it.
    fn free(&mut self, at: usize) {
        let node = self.nodes[at].take().unwrap();
        self.refs.retain(|&(_, target)| target != at);
        for child in node.children {
            self.free(child);
        }
    }

    fn clear(&mut self, at: usize) {
        for child in std::mem::take(&mut self.at_mut(at).children) {
            self.free(child);
        }
    }

    fn set_ref(&mut self, id: u32, at: usize) {
        self.refs.retain(|&(own, _)| own != id);
        self.refs.push((id, at));
    }

    fn set_attr(&mut self, at: usize, name: &str, value: Option<String>) {
        let attrs = &mut self.at_mut(at).attrs;
        match value {
            Some(value) => attrs.insert(name.into(), value),
            None => attrs.remove(name),
        };
    }

    fn clone_template(&mut self, node: &TemplateNode, parent: Option<usize>) -> usize {
        let (kind, text, attrs, children) = match node {
            TemplateNode::Element {
                tag,
                attrs,
                children,
            } => (
                format!("element:{tag}"),
                String::new(),
                attrs.clone(),
                &children[..],
            ),
            TemplateNode::Text(text) => ("text".into(), text.clone(), Vec::new(), &[][..]),
            TemplateNode::Comment(text) => ("comment".into(), text.clone(), Vec::new(), &[][..]),
        };
        let mut model = MNode::new(kind, text);
        model.attrs = attrs.into_iter().collect();
        model.parent = parent;
        let at = self.nodes.len();
        self.nodes.push(Some(model));
        for child in children {
            let child = self.clone_template(child, Some(at));
            self.at_mut(at).children.push(child);
        }
        at
    }

    fn hole(&self, row: u32, hole: u8) -> Step<(usize, HoleSpec)> {
        let row = self.lookup(row)?;
        let (at, spec) = self
            .at(row)
            .holes
            .get(hole as usize)
            .cloned()
            .ok_or(Outcome::Rejected)?;
        if self.nodes[at].is_none() {
            return Err(Outcome::Rejected);
        }
        Ok((at, spec))
    }

    fn step(&mut self, edit: &Edit) -> Step<()> {
        match edit {
            Edit::Template(id, spec) => {
                if spec.holes.iter().any(
                    |(hole, _)| matches!(hole, HoleSpec::Prop(prop) if property(*prop).is_err()),
                ) {
                    return Err(Outcome::Rejected);
                }
                self.templates.retain(|(own, _)| own != id);
                self.templates.push((*id, spec.clone()));
            }
            Edit::Instantiate {
                id,
                parent,
                before,
                template,
                holes,
            } => {
                let (parent, index) = self.placement(*parent, *before)?;
                let spec = self.template(*template).ok_or(Outcome::Rejected)?.clone();
                let fits = spec.holes.len() == holes.len()
                    && spec.holes.iter().zip(holes).all(|((hole, _), value)| {
                        matches!(
                            (hole, value),
                            (HoleSpec::Text, HoleValue::Text(_))
                                | (HoleSpec::Attr(_), HoleValue::Attr(_))
                                | (HoleSpec::Event { .. }, HoleValue::Event)
                                | (HoleSpec::Id, HoleValue::Id(_))
                                | (HoleSpec::Ref, HoleValue::Ref(_))
                                | (HoleSpec::Prop(_), HoleValue::Prop(_))
                        )
                    });
                if !fits {
                    return Err(Outcome::Unmodelled);
                }
                if self.has_id(*id) {
                    return Err(Outcome::Rejected);
                }
                let row = self.clone_template(&spec.root, None);
                self.at_mut(row).id = Some(*id);
                for ((hole, path), value) in spec.holes.iter().zip(holes) {
                    let mut at = row;
                    for &index in path {
                        at = *self
                            .at(at)
                            .children
                            .get(index as usize)
                            .ok_or(Outcome::Rejected)?;
                    }
                    match (hole, value) {
                        (HoleSpec::Text, HoleValue::Text(text)) => {
                            self.at_mut(at).text = text.clone()
                        }
                        (HoleSpec::Attr(name), HoleValue::Attr(value)) => {
                            self.set_attr(at, name, value.clone())
                        }
                        (
                            HoleSpec::Event {
                                handler,
                                name,
                                kind,
                                policies,
                            },
                            HoleValue::Event,
                        ) => {
                            let listener = Listener {
                                handler: u32::from(*handler),
                                kind: *kind,
                                policies: *policies,
                            };
                            self.at_mut(at).listeners.insert(name.clone(), listener);
                        }
                        (HoleSpec::Id, HoleValue::Id(id)) => {
                            // A node keeps the one id it was given.
                            if self.at(at).id.is_some() || self.has_id(*id) {
                                return Err(Outcome::Rejected);
                            }
                            self.at_mut(at).id = Some(*id);
                        }
                        (HoleSpec::Ref, HoleValue::Ref(id)) => self.set_ref(*id, at),
                        (HoleSpec::Prop(prop), HoleValue::Prop(value)) => {
                            self.set_attr(at, property(*prop)?, Some(value.clone()))
                        }
                        _ => unreachable!("checked above"),
                    }
                    self.at_mut(row).holes.push((at, hole.clone()));
                }
                self.at_mut(row).parent = Some(parent);
                self.at_mut(parent).children.insert(index, row);
            }
            Edit::Element(id, parent, before, tag) => self.create(
                *id,
                *parent,
                *before,
                format!("element:{tag}"),
                String::new(),
            )?,
            Edit::Text(id, parent, before, text) => {
                self.create(*id, *parent, *before, "text".into(), text.clone())?
            }
            Edit::Comment(id, parent, before, text) => {
                self.create(*id, *parent, *before, "comment".into(), text.clone())?
            }
            Edit::Attr(id, name, value) => {
                let at = self.lookup(*id)?;
                self.set_attr(at, name, value.clone());
            }
            Edit::Prop(id, prop, value) => {
                let at = self.lookup(*id)?;
                self.set_attr(at, property(*prop)?, Some(value.clone()));
            }
            Edit::Listen(id, handler, event) => {
                let at = self.lookup(*id)?;
                let listener = Listener {
                    handler: *handler,
                    kind: 1,
                    policies: 0,
                };
                self.at_mut(at).listeners.insert(event.clone(), listener);
            }
            Edit::SetText(id, text) => {
                let at = self.lookup(*id)?;
                if self.at(at).kind.starts_with("element:") {
                    self.clear(at);
                }
                self.at_mut(at).text = text.clone();
            }
            Edit::HoleText(row, hole, text) => match self.hole(*row, *hole)? {
                (at, HoleSpec::Text) => self.at_mut(at).text = text.clone(),
                _ => return Err(Outcome::Rejected),
            },
            Edit::HoleAttr(row, hole, value) => match self.hole(*row, *hole)? {
                (at, HoleSpec::Attr(name)) => self.set_attr(at, &name, value.clone()),
                _ => return Err(Outcome::Rejected),
            },
            Edit::HoleProp(row, hole, value) => match self.hole(*row, *hole)? {
                (at, HoleSpec::Prop(prop)) => {
                    self.set_attr(at, property(prop)?, Some(value.clone()))
                }
                _ => return Err(Outcome::Rejected),
            },
            Edit::Move(id, before) => {
                let at = self.lookup(*id)?;
                let before = (*before != 0).then(|| self.lookup(*before)).transpose()?;
                if before == Some(at) {
                    return Ok(());
                }
                let parent = self.at(at).parent.ok_or(Outcome::Rejected)?;
                if before.is_some_and(|before| self.at(before).parent != Some(parent)) {
                    return Err(Outcome::Rejected);
                }
                self.admit(parent, Some(at))?;
                let children = &mut self.at_mut(parent).children;
                children.retain(|&child| child != at);
                let index = match before {
                    Some(before) => children.iter().position(|&child| child == before).unwrap(),
                    None => children.len(),
                };
                children.insert(index, at);
            }
            Edit::Remove(id) => {
                let at = self.lookup(*id)?;
                let parent = self.at(at).parent.ok_or(Outcome::Rejected)?;
                self.at_mut(parent).children.retain(|&child| child != at);
                self.free(at);
            }
            Edit::Clear(id) => {
                let at = self.lookup(*id)?;
                self.clear(at);
            }
        }
        Ok(())
    }

    fn create(
        &mut self,
        id: u32,
        parent: u32,
        before: u32,
        kind: String,
        text: String,
    ) -> Step<()> {
        if self.has_id(id) {
            return Err(Outcome::Rejected);
        }
        let (parent, index) = self.placement(parent, before)?;
        let at = self.push(MNode::new(kind, text), parent, index);
        self.at_mut(at).id = Some(id);
        Ok(())
    }

    /// Apply `edit` atomically, recording what it changed by comparing the
    /// model before and after.
    fn apply(&mut self, edit: &Edit) -> Step<()> {
        let mut next = self.clone();
        next.step(edit)?;
        let (mut changed, mut structure) = (Vec::new(), Vec::new());
        for (at, node) in next.live() {
            match self.nodes.get(at).and_then(Option::as_ref) {
                None => changed.push(at),
                Some(old) => {
                    if old.value() != node.value() {
                        changed.push(at);
                    }
                    if old.children != node.children {
                        structure.push(at);
                    }
                }
            }
        }
        next.changed.extend(changed);
        next.structure.extend(structure);
        let live = |at: &usize| next.nodes[*at].is_some();
        next.changed = next.changed.iter().copied().filter(live).collect();
        next.structure = next.structure.iter().copied().filter(live).collect();
        *self = next;
        Ok(())
    }

    fn path(&self, mut at: usize) -> Vec<usize> {
        let mut path = Vec::new();
        while let Some(parent) = self.at(at).parent {
            path.push(
                self.at(parent)
                    .children
                    .iter()
                    .position(|&c| c == at)
                    .unwrap(),
            );
            at = parent;
        }
        path.reverse();
        path
    }

    pub(crate) fn canonical(&self) -> Canonical {
        fn walk(model: &ModelTree, at: usize) -> CanonicalNode {
            let node = model.at(at);
            CanonicalNode {
                id: node.id,
                kind: node.kind.clone(),
                text: node.text.clone(),
                attrs: node.attrs.clone(),
                listeners: node.listeners.clone(),
                children: node
                    .children
                    .iter()
                    .map(|&child| walk(model, child))
                    .collect(),
            }
        }
        Canonical {
            root: walk(self, 0),
            refs: self
                .refs
                .iter()
                .map(|&(id, at)| (id, self.path(at)))
                .collect(),
        }
    }

    /// The changed and restructured nodes, as paths.
    fn changes(&self) -> (BTreeSet<Vec<usize>>, BTreeSet<Vec<usize>>) {
        let paths = |set: &BTreeSet<usize>| set.iter().map(|&at| self.path(at)).collect();
        (paths(&self.changed), paths(&self.structure))
    }

    fn take_changes(&mut self) {
        self.changed.clear();
        self.structure.clear();
    }
}

fn tree_changes(tree: &Tree) -> (BTreeSet<Vec<usize>>, BTreeSet<Vec<usize>>) {
    let changes = tree.changes();
    let paths = |set: &BTreeSet<usize>| set.iter().map(|&key| tree.path(key)).collect();
    (paths(&changes.changed), paths(&changes.structure))
}

/// Apply one edit to both and say how they disagree, if they do. `None`
/// from the model means it cannot predict this edit, so nothing is
/// compared from here on.
/// `Ok(None)` when the model cannot predict the edit, else whether the
/// edit applied.
pub(super) fn check_step(
    tree: &mut Tree,
    model: &mut ModelTree,
    edit: &Edit,
) -> Result<Option<bool>, String> {
    let expected = model.apply(edit);
    if expected == Err(Outcome::Unmodelled) {
        return Ok(None);
    }
    let actual = catch_unwind(AssertUnwindSafe(|| apply_one(tree, edit.encode().bytes())))
        .map_err(|panic| {
            let message = panic
                .downcast_ref::<String>()
                .cloned()
                .or_else(|| panic.downcast_ref::<&str>().map(|s| s.to_string()))
                .unwrap_or_default();
            format!("the tree panicked: {message}")
        })?;
    if actual.is_ok() != expected.is_ok() {
        return Err(format!(
            "the tree returned {actual:?} but the model {}",
            if expected.is_ok() {
                "applied it"
            } else {
                "rejected it"
            }
        ));
    }
    tree.check_invariants()
        .map_err(|broken| format!("invariant broken: {broken}"))?;
    let (canonical, reference) = (tree.canonical(), model.canonical());
    if canonical != reference {
        return Err(format!(
            "canonical forms differ\n tree:  {canonical:?}\n model: {reference:?}"
        ));
    }
    let (changes, reference) = (tree_changes(tree), model.changes());
    if changes != reference {
        return Err(format!(
            "recorded changes differ (changed, structure as paths)\n tree:  {changes:?}\n model: {reference:?}"
        ));
    }
    Ok(Some(expected.is_ok()))
}

/// Replay `edits` on a fresh tree and model; the first disagreement.
fn replay(edits: &[Edit], take_every: usize) -> Result<(), String> {
    let mut tree = Tree::new();
    let mut model = ModelTree::new();
    for (step, edit) in edits.iter().enumerate() {
        if check_step(&mut tree, &mut model, edit)?.is_none() {
            return Ok(());
        }
        if take_every != 0 && step % take_every == take_every - 1 {
            tree.take_changes();
            model.take_changes();
        }
    }
    Ok(())
}

/// Generates mostly valid edits from the model's state, plus some that
/// the tree must reject.
struct Generator<'a> {
    rng: &'a mut Rng,
    next_id: u32,
}

const TAGS: &[&str] = &["ui-vstack", "ui-text", "ui-button", "ui-asset-image", ""];
const ATTRS: &[&str] = &["text", "enabled", "asset", "checked"];
const VALUES: &[&str] = &["", "a", "b", "true"];
const EVENTS: &[&str] = &["click", "roc-raster-bind", "close-request"];
const TEMPLATES: &[u32] = &[1, 2, 3];

impl Generator<'_> {
    fn value(&mut self) -> String {
        self.rng.pick(VALUES).to_string()
    }

    fn maybe_value(&mut self) -> Option<String> {
        (!self.rng.chance(25)).then(|| self.value())
    }

    /// A live id, now and then one that names nothing.
    fn id(&mut self, model: &ModelTree, invalid: bool) -> u32 {
        if invalid && self.rng.chance(40) {
            return self.next_id + 1000;
        }
        let ids: Vec<u32> = model.live().filter_map(|(_, node)| node.id).collect();
        *self.rng.pick(&ids)
    }

    fn fresh(&mut self, model: &ModelTree, invalid: bool) -> u32 {
        if invalid && self.rng.chance(40) {
            return self.id(model, false);
        }
        self.next_id += 1;
        self.next_id
    }

    /// An anchor among `parent`'s children, or 0 to append.
    fn before(&mut self, model: &ModelTree, parent: u32, invalid: bool) -> u32 {
        if invalid && self.rng.chance(30) {
            return self.id(model, false);
        }
        let Ok(at) = model.lookup(parent) else {
            return 0;
        };
        let ids: Vec<u32> = model
            .at(at)
            .children
            .iter()
            .filter_map(|&child| model.at(child).id)
            .collect();
        if ids.is_empty() || self.rng.chance(30) {
            0
        } else {
            *self.rng.pick(&ids)
        }
    }

    fn template_node(&mut self, depth: usize) -> TemplateNode {
        match self.rng.index(if depth >= 2 { 2 } else { 4 }) {
            0 => TemplateNode::Text(self.value()),
            1 => TemplateNode::Element {
                tag: self.rng.pick(TAGS).to_string(),
                attrs: Vec::new(),
                children: Vec::new(),
            },
            _ => {
                let children = (0..self.rng.index(3) + 1)
                    .map(|_| self.template_node(depth + 1))
                    .collect();
                let attrs = (0..self.rng.index(2))
                    .map(|_| (self.rng.pick(ATTRS).to_string(), self.value()))
                    .collect();
                TemplateNode::Element {
                    tag: self.rng.pick(TAGS).to_string(),
                    attrs,
                    children,
                }
            }
        }
    }

    fn template(&mut self, invalid: bool) -> TemplateSpec {
        let root = TemplateNode::Element {
            tag: "ui-hstack".into(),
            attrs: Vec::new(),
            children: (0..self.rng.index(3))
                .map(|_| self.template_node(1))
                .collect(),
        };
        let mut paths = Vec::new();
        fn collect(node: &TemplateNode, path: &mut Vec<u8>, out: &mut Vec<Vec<u8>>) {
            out.push(path.clone());
            if let TemplateNode::Element { children, .. } = node {
                for (index, child) in children.iter().enumerate() {
                    path.push(index as u8);
                    collect(child, path, out);
                    path.pop();
                }
            }
        }
        collect(&root, &mut Vec::new(), &mut paths);
        let holes = (0..self.rng.index(4))
            .map(|_| {
                let mut path = self.rng.pick(&paths).clone();
                if invalid && self.rng.chance(20) {
                    path.push(7);
                }
                let hole = match self.rng.index(6) {
                    0 => HoleSpec::Text,
                    1 => HoleSpec::Attr(self.rng.pick(ATTRS).to_string()),
                    2 => HoleSpec::Event {
                        handler: self.rng.byte() % 4,
                        name: self.rng.pick(EVENTS).to_string(),
                        kind: 1,
                        policies: 0,
                    },
                    3 => HoleSpec::Id,
                    4 => HoleSpec::Ref,
                    _ => HoleSpec::Prop(if invalid && self.rng.chance(20) {
                        9
                    } else {
                        self.rng.index(5) as u8 + 1
                    }),
                };
                (hole, path)
            })
            .collect();
        TemplateSpec { root, holes }
    }

    fn hole_values(
        &mut self,
        model: &ModelTree,
        spec: &TemplateSpec,
        invalid: bool,
    ) -> Vec<HoleValue> {
        spec.holes
            .iter()
            .map(|(hole, _)| match hole {
                HoleSpec::Text => HoleValue::Text(self.value()),
                HoleSpec::Attr(_) => HoleValue::Attr(self.maybe_value()),
                HoleSpec::Event { .. } => HoleValue::Event,
                HoleSpec::Id => HoleValue::Id(self.fresh(model, invalid)),
                HoleSpec::Ref => HoleValue::Ref(self.rng.index(6) as u32),
                HoleSpec::Prop(_) => HoleValue::Prop(self.value()),
            })
            .collect()
    }

    fn row_with_holes(&mut self, model: &ModelTree) -> Option<(u32, Vec<HoleSpec>)> {
        let rows: Vec<_> = model
            .live()
            .filter(|(_, node)| !node.holes.is_empty())
            .filter_map(|(_, node)| {
                Some((node.id?, node.holes.iter().map(|h| h.1.clone()).collect()))
            })
            .collect();
        (!rows.is_empty()).then(|| self.rng.pick(&rows).clone())
    }

    fn edit(&mut self, model: &ModelTree) -> Edit {
        let invalid = self.rng.chance(10);
        loop {
            let edit = match self.rng.index(17) {
                0 => Edit::Template(*self.rng.pick(TEMPLATES), self.template(invalid)),
                1..=3 => {
                    let template = *self.rng.pick(TEMPLATES);
                    let Some(spec) = model.template(template).cloned() else {
                        continue;
                    };
                    let parent = self.id(model, invalid);
                    Edit::Instantiate {
                        id: self.fresh(model, invalid),
                        parent,
                        before: self.before(model, parent, invalid),
                        template,
                        holes: self.hole_values(model, &spec, invalid),
                    }
                }
                4 | 5 => {
                    let parent = self.id(model, invalid);
                    let before = self.before(model, parent, invalid);
                    let id = self.fresh(model, invalid);
                    Edit::Element(id, parent, before, self.rng.pick(TAGS).to_string())
                }
                6 => {
                    let parent = self.id(model, invalid);
                    let before = self.before(model, parent, invalid);
                    let id = self.fresh(model, invalid);
                    if self.rng.chance(70) {
                        Edit::Text(id, parent, before, self.value())
                    } else {
                        Edit::Comment(id, parent, before, self.value())
                    }
                }
                7 | 8 => Edit::Attr(
                    self.id(model, invalid),
                    self.rng.pick(ATTRS).to_string(),
                    self.maybe_value(),
                ),
                9 => {
                    let prop = if invalid {
                        0
                    } else {
                        self.rng.index(5) as u8 + 1
                    };
                    Edit::Prop(self.id(model, invalid), prop, self.value())
                }
                10 => Edit::Listen(
                    self.id(model, invalid),
                    self.rng.index(3) as u32,
                    self.rng.pick(EVENTS).to_string(),
                ),
                11 => Edit::SetText(self.id(model, invalid), self.value()),
                12 => {
                    let Some((row, holes)) = self.row_with_holes(model) else {
                        continue;
                    };
                    let hole = if invalid {
                        holes.len() as u8
                    } else {
                        self.rng.index(holes.len()) as u8
                    };
                    match (self.rng.index(3), holes.get(hole as usize)) {
                        (_, Some(HoleSpec::Text)) | (0, _) => {
                            Edit::HoleText(row, hole, self.value())
                        }
                        (_, Some(HoleSpec::Attr(_))) | (1, _) => {
                            Edit::HoleAttr(row, hole, self.maybe_value())
                        }
                        _ => Edit::HoleProp(row, hole, self.value()),
                    }
                }
                13 | 14 => {
                    let id = self.id(model, invalid);
                    let parent = model
                        .lookup(id)
                        .ok()
                        .and_then(|at| model.at(at).parent)
                        .and_then(|parent| model.at(parent).id)
                        .unwrap_or(0);
                    Edit::Move(id, self.before(model, parent, invalid))
                }
                15 => {
                    let id = self.id(model, invalid);
                    if id == 0 && !invalid {
                        continue;
                    }
                    Edit::Remove(id)
                }
                _ => {
                    let id = self.id(model, invalid);
                    if id == 0 && self.rng.chance(80) {
                        continue;
                    }
                    Edit::Clear(id)
                }
            };
            return edit;
        }
    }
}

/// A command stream of `edits` generated edits, mostly valid, for the
/// fuzz smoke test to mutate.
pub(super) fn random_stream(rng: &mut Rng, edits: usize) -> Vec<u8> {
    let mut generator = Generator { rng, next_id: 10 };
    let mut model = ModelTree::new();
    let mut stream = Vec::new();
    for _ in 0..edits {
        let edit = generator.edit(&model);
        if model.apply(&edit).is_ok() {
            stream.extend_from_slice(edit.encode().bytes());
        }
    }
    stream
}

const STEPS: usize = 60;
/// How often the property test drains recorded changes, as sync will.
const TAKE_EVERY: usize = 7;

/// `ROC_HOST_ITERS` random edit sequences of `STEPS` edits each.
#[test]
fn tree_matches_the_reference_model() {
    let seed = rng::seed();
    let cases = rng::iterations(300);
    let (mut applied, mut rejected, mut largest) = (0usize, 0usize, 0usize);
    for case in 0..cases as u64 {
        let mut rng = Rng::case(seed, case);
        let mut generator = Generator {
            rng: &mut rng,
            next_id: 10,
        };
        let mut tree = Tree::new();
        let mut model = ModelTree::new();
        let mut edits = Vec::new();
        for step in 0..STEPS {
            let edit = generator.edit(&model);
            edits.push(edit.clone());
            let checked = check_step(&mut tree, &mut model, &edit);
            match checked {
                Ok(Some(true)) => applied += 1,
                Ok(_) => rejected += 1,
                Err(_) => {}
            }
            largest = largest.max(model.live().count());
            if let Err(first) = checked {
                let shrunk = ddmin(edits, |edits| {
                    replay(edits, 0).is_err() || replay(edits, TAKE_EVERY).is_err()
                });
                let failure = replay(&shrunk, 0).and(replay(&shrunk, TAKE_EVERY));
                panic!(
                    "the tree disagrees with its model (ROC_HOST_SEED={seed:#x}, case {case}, step {step}): {first}\n\
                     shrunk to {} edits: {shrunk:#?}\nshrunk failure: {failure:?}",
                    shrunk.len()
                );
            }
            if step % TAKE_EVERY == TAKE_EVERY - 1 {
                tree.take_changes();
                model.take_changes();
            }
        }
    }
    if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
        eprintln!(
            "model: {cases} cases, {} edits: {applied} applied, {rejected} rejected; largest tree {largest} nodes",
            applied + rejected
        );
    }
    // Guard the generator: most edits must apply, and some must not.
    assert!(
        applied > 2 * rejected && rejected > 0,
        "{applied} applied, {rejected} rejected"
    );
}

// wire-2: an equal value is not a change; a different one is exactly one.
#[test]
fn setting_a_value_to_itself_records_nothing() {
    let mut tree = Tree::new();
    Commands::new()
        .element(1, 0, 0, "ui-text")
        .attr(1, "text", Some("a"))
        .text(2, 1, 0, "caption")
        .apply(&mut tree)
        .unwrap();
    tree.take_changes();
    let revision = tree.revision();
    Commands::new()
        .attr(1, "text", Some("a"))
        .attr(1, "enabled", None)
        .set_text(2, "caption")
        .listen(1, 3, "click")
        .apply(&mut tree)
        .unwrap();
    tree.take_changes();
    Commands::new()
        .listen(1, 3, "click")
        .apply(&mut tree)
        .unwrap();
    assert!(tree.take_changes() == Default::default());
    assert_eq!(
        tree.revision(),
        revision + 1,
        "only the new listener counts"
    );
    Commands::new()
        .attr(1, "text", Some("b"))
        .apply(&mut tree)
        .unwrap();
    let changes = tree.take_changes();
    assert_eq!(changes.changed, BTreeSet::from([tree.key(1).unwrap()]));
    assert!(changes.structure.is_empty());
}

// data-1: a collection can tell from one number whether anything under it
// changed. An unrelated change leaves its subtree revision alone.
#[test]
fn subtree_revisions_follow_changes_below_a_node() {
    let mut tree = Tree::new();
    let mut build = Commands::new();
    build
        .element(1, 0, 0, "ui-list-view")
        .element(2, 0, 0, "ui-text-field");
    for row in 0..10 {
        build
            .element(10 + row, 1, 0, "ui-list-row")
            .text(100 + row, 10 + row, 0, "cell");
    }
    build.apply(&mut tree).unwrap();
    let list = tree.key(1).unwrap();
    let seen = tree.node(list).subtree_revision();
    Commands::new()
        .attr(2, "value", Some("11"))
        .attr(10, "list-key", None)
        .apply(&mut tree)
        .unwrap();
    assert_eq!(
        tree.node(list).subtree_revision(),
        seen,
        "nothing below changed"
    );
    for change in [
        Commands::new().set_text(105, "new").clone(),
        Commands::new().attr(13, "list-key", Some("k")).clone(),
        Commands::new().remove(17).clone(),
        Commands::new().element(30, 1, 0, "ui-list-row").clone(),
    ] {
        let before = tree.node(list).subtree_revision();
        change.apply(&mut tree).unwrap();
        assert!(tree.node(list).subtree_revision() > before);
        assert_eq!(
            tree.node(crate::wire::ROOT).subtree_revision(),
            tree.node(list).subtree_revision()
        );
    }
    tree.check_invariants().unwrap();
}

// N11: a row hole whose node was removed is an error, not a panic, and a
// failed move leaves the node where it was.
#[test]
fn stale_holes_and_bad_moves_are_errors() {
    let spec = TemplateSpec {
        root: TemplateNode::Element {
            tag: "ui-hstack".into(),
            attrs: Vec::new(),
            children: vec![TemplateNode::Text(String::new())],
        },
        holes: vec![(HoleSpec::Id, vec![0]), (HoleSpec::Text, vec![0])],
    };
    let mut tree = Tree::new();
    Commands::new()
        .template(1, &spec.encode())
        .element(2, 0, 0, "ui-vstack")
        .element(3, 0, 0, "ui-vstack")
        .instantiate(
            10,
            2,
            0,
            1,
            &[HoleValue::Id(11), HoleValue::Text("a".into())],
        )
        .apply(&mut tree)
        .unwrap();
    let before = tree.canonical();
    assert!(Commands::new().move_before(10, 3).apply(&mut tree).is_err());
    assert_eq!(tree.canonical(), before);
    Commands::new().remove(11).apply(&mut tree).unwrap();
    let error = Commands::new()
        .hole_text(10, 1, "b")
        .apply(&mut tree)
        .unwrap_err();
    assert!(error.contains("removed"), "{error}");
    tree.check_invariants().unwrap();
}

// A row that fails half way leaves no nodes, ids or refs behind, and
// gives a displaced ref back to its old target.
#[test]
fn a_failed_instantiate_changes_nothing() {
    let spec = TemplateSpec {
        root: TemplateNode::Element {
            tag: "ui-hstack".into(),
            attrs: Vec::new(),
            children: vec![TemplateNode::Text(String::new())],
        },
        holes: vec![(HoleSpec::Ref, Vec::new()), (HoleSpec::Id, vec![0])],
    };
    let mut tree = Tree::new();
    Commands::new()
        .template(1, &spec.encode())
        .element(2, 0, 0, "ui-vstack")
        .instantiate(10, 2, 0, 1, &[HoleValue::Ref(7), HoleValue::Id(11)])
        .apply(&mut tree)
        .unwrap();
    let before = tree.canonical();
    // The row registers ref 7, then fails on duplicate id 11.
    let failed = Commands::new()
        .instantiate(12, 2, 0, 1, &[HoleValue::Ref(7), HoleValue::Id(11)])
        .apply(&mut tree);
    assert!(failed.is_err());
    assert_eq!(tree.canonical(), before);
    assert_eq!(tree.reference(7), tree.key(10));
    tree.check_invariants().unwrap();
}
