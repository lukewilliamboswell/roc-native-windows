//! Shared collection reconciliation primitives used across list views,
//! data grids, option lists, tabs, and tree views.

use crate::wire::Key;
#[cfg(windows)]
use crate::wire::Tree;
use crate::work::Op;

/// The nodes in one collection's subtree that changed since it last
/// synced, as `Tree::changes` names them. `Surface::sync_changed`
/// groups each batch's changes by the collection that reads them, so a
/// collection reads again only the rows those nodes belong to.
#[derive(Debug, Default)]
pub(crate) struct Delta {
    /// Nodes created, or whose text, attributes or listeners changed.
    pub(crate) changed: Vec<Key>,
    /// Nodes whose children changed.
    pub(crate) structure: Vec<Key>,
    /// Nodes moved among their siblings.
    pub(crate) moved: Vec<Key>,
    /// Nodes removed anywhere in the tree: given only with a structural
    /// change, and only ever looked up among the collection's items.
    pub(crate) removed: std::rc::Rc<[Key]>,
}

/// The child of `root` whose subtree holds `key`: `None` for `root`
/// itself or a node outside it. O(depth).
#[cfg(windows)]
pub(crate) fn child_of(tree: &Tree, root: Key, mut key: Key) -> Option<Key> {
    loop {
        let parent = tree.parent(key)?;
        if parent == root {
            return Some(key);
        }
        key = parent;
    }
}

/// What a node below a collection's owner is to its items.
#[cfg(windows)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Class {
    /// An item: never entered.
    Item,
    /// A container whose children may hold items.
    Container,
    /// Neither an item nor a container of items.
    Skip,
}

/// A collection's items in wire order as of its last sync, and how to
/// find them in the tree.
#[cfg(windows)]
pub(crate) struct Items<Old, At, Classify> {
    pub(crate) owner: Key,
    /// The item keys, in order.
    pub(crate) old: Old,
    pub(crate) len: usize,
    /// Each item's index in `old`.
    pub(crate) at: At,
    /// A node that stays ahead of every item, such as a report's last
    /// column: walks start after it, and an item found before it asks
    /// for a full read.
    pub(crate) head: Option<Key>,
    pub(crate) classify: Classify,
}

/// The item keys that replace `old[start..start + removed]`.
#[cfg(windows)]
#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Splice {
    pub(crate) start: usize,
    pub(crate) removed: usize,
    pub(crate) keys: Vec<Key>,
}

/// The one range of items that a structural `delta` replaced, found from
/// the nodes it names rather than by flattening the whole collection:
/// O(change) tree steps, each counted as a `collection-scan`, plus a copy
/// of the unchanged keys between separate edits.
///
/// Unchanged items keep their order, so every item that came or moved
/// is placed by its nearest unchanged item before it, and the walk reads
/// only the stretches between unchanged items that something entered or
/// left. None when the walk finds the tree other than `items` and
/// `delta` describe it, so the caller reads the collection in full.
#[cfg(windows)]
pub(crate) fn splice<Old, At, Classify>(
    tree: &Tree,
    items: &Items<Old, At, Classify>,
    delta: &Delta,
) -> crate::Result<Option<Splice>>
where
    Old: Fn(usize) -> Key,
    At: Fn(Key) -> Option<usize>,
    Classify: Fn(Key) -> crate::Result<Class>,
{
    use std::collections::{BTreeSet, HashMap};
    let Items {
        owner,
        ref old,
        len,
        ref at,
        head,
        ref classify,
    } = *items;
    // Old items that moved or went.
    let mut disturbed = BTreeSet::new();
    for &key in delta.removed.iter() {
        if let Some(index) = at(key) {
            disturbed.insert(index);
        }
    }
    // Nodes that now stand somewhere new, created or moved, inside the
    // owner by way of containers only.
    let mut placed = Vec::new();
    for &key in &delta.moved {
        if !within(tree, owner, key, classify) {
            continue;
        }
        placed.push(key);
        match classify(key)? {
            Class::Item => {
                if let Some(index) = at(key) {
                    disturbed.insert(index);
                }
            }
            Class::Container => {
                // Every item inside a moved container moved with it.
                let mut pending: Vec<Key> = tree.node(key).children.iter().copied().collect();
                while let Some(node) = pending.pop() {
                    crate::work::count(Op::CollectionScan);
                    match classify(node)? {
                        Class::Item => {
                            if let Some(index) = at(node) {
                                disturbed.insert(index);
                            }
                        }
                        Class::Container => pending.extend(tree.node(node).children.iter()),
                        Class::Skip => {}
                    }
                }
            }
            Class::Skip => {}
        }
    }
    for &key in &delta.changed {
        if at(key).is_none() && within(tree, owner, key, classify) {
            placed.push(key);
        }
    }
    // Each disturbance as a range of old indices: an old item's own
    // place, or the empty range just after a placed node's nearest
    // unchanged item.
    let stable = |key: Key| at(key).filter(|index| !disturbed.contains(index));
    let mut ranges: Vec<(usize, usize)> = disturbed.iter().map(|&at| (at, at + 1)).collect();
    // Every node a walk passes shares the walk's answer, so a run of new
    // items costs one step each rather than one per item before it.
    let mut known: HashMap<Key, usize> = HashMap::new();
    let mut path = Vec::new();
    for &key in &placed {
        if known.contains_key(&key) {
            continue;
        }
        let mut node = key;
        path.clear();
        let after = loop {
            path.push(node);
            let Some(prev) = before(tree, owner, node, classify)? else {
                if head.is_some() {
                    return Ok(None);
                }
                break 0;
            };
            if Some(prev) == head {
                break 0;
            }
            if let Some(index) = stable(prev) {
                break index + 1;
            }
            if let Some(&after) = known.get(&prev) {
                break after;
            }
            node = prev;
        };
        for &node in &path {
            known.insert(node, after);
        }
        ranges.push((after, after));
    }
    ranges.sort_unstable();
    // Merge ranges that overlap or touch, so each stretch starts after
    // and ends before an unchanged item.
    let mut stretches: Vec<(usize, usize)> = Vec::new();
    for (lo, hi) in ranges {
        match stretches.last_mut() {
            Some(last) if lo <= last.1 => last.1 = last.1.max(hi),
            _ => stretches.push((lo, hi)),
        }
    }
    let (Some(&(start, _)), Some(&(_, end))) = (stretches.first(), stretches.last()) else {
        return Ok(Some(Splice {
            start: len,
            removed: 0,
            keys: Vec::new(),
        }));
    };
    let mut keys = Vec::new();
    let mut copied = start;
    for (lo, hi) in stretches {
        keys.extend((copied..lo).map(old));
        copied = hi;
        let mut node = match lo.checked_sub(1).map(old).or(head) {
            Some(prior) => after(tree, owner, prior, false),
            None => tree.node(owner).children.first().copied(),
        };
        let stop = (hi < len).then(|| old(hi));
        loop {
            let Some(key) = node else {
                if stop.is_some() {
                    return Ok(None);
                }
                break;
            };
            if Some(key) == stop {
                break;
            }
            crate::work::count(Op::CollectionScan);
            let class = classify(key)?;
            if class == Class::Item {
                keys.push(key);
            }
            node = after(tree, owner, key, class == Class::Container);
        }
    }
    Ok(Some(Splice {
        start,
        removed: end - start,
        keys,
    }))
}

/// Whether `key` sits below `owner` with only containers between: not
/// the owner, nor anything inside an item. O(depth).
#[cfg(windows)]
fn within(
    tree: &Tree,
    owner: Key,
    key: Key,
    classify: &impl Fn(Key) -> crate::Result<Class>,
) -> bool {
    let mut at = key;
    loop {
        let Some(parent) = tree.parent(at) else {
            return false;
        };
        if parent == owner {
            return true;
        }
        if !matches!(classify(parent), Ok(Class::Container)) {
            return false;
        }
        at = parent;
    }
}

/// The node after `key` below `owner` in wire order, entering `key` when
/// `enter`.
#[cfg(windows)]
fn after(tree: &Tree, owner: Key, mut key: Key, enter: bool) -> Option<Key> {
    if enter && let Some(&first) = tree.node(key).children.first() {
        return Some(first);
    }
    loop {
        if key == owner {
            return None;
        }
        if let Some(next) = tree.next_sibling(key) {
            return Some(next);
        }
        key = tree.parent(key)?;
    }
}

/// The node before `key` below `owner` in wire order, counted as a
/// `collection-scan`: the last node inside the containers before it, or
/// its parent. None at the owner.
#[cfg(windows)]
fn before(
    tree: &Tree,
    owner: Key,
    key: Key,
    classify: &impl Fn(Key) -> crate::Result<Class>,
) -> crate::Result<Option<Key>> {
    crate::work::count(Op::CollectionScan);
    let Some(mut node) = tree.prev_sibling(key) else {
        return Ok(tree.parent(key).filter(|&parent| parent != owner));
    };
    while classify(node)? == Class::Container {
        match tree.node(node).children.last() {
            Some(&last) => node = last,
            None => break,
        }
    }
    Ok(Some(node))
}

/// How many leading and trailing items `old` and `new` share by key,
/// without overlapping. A structural change replaced the items between.
/// Each comparison counts as a `collection-scan`.
pub(crate) fn common_ends(
    old_len: usize,
    old: impl Fn(usize) -> Key,
    new: &[Key],
) -> (usize, usize) {
    let limit = old_len.min(new.len());
    let mut prefix = 0;
    while prefix < limit && old(prefix) == new[prefix] {
        prefix += 1;
    }
    let mut suffix = 0;
    while suffix < limit - prefix && old(old_len - 1 - suffix) == new[new.len() - 1 - suffix] {
        suffix += 1;
    }
    crate::work::add(Op::CollectionScan, (prefix + suffix + 1) as u64);
    (prefix, suffix)
}

/// A longest subsequence of `(old, new)` index pairs, given in increasing
/// old order, whose new indices also increase: the items that can stay put
/// while everything else moves around them.
pub(crate) fn increasing(pairs: impl Iterator<Item = (usize, usize)>) -> Vec<(usize, usize)> {
    let pairs: Vec<_> = pairs.collect();
    let mut tails: Vec<usize> = Vec::new();
    let mut predecessors = vec![None; pairs.len()];
    for (at, &(_, new)) in pairs.iter().enumerate() {
        let length = tails.partition_point(|&tail| pairs[tail].1 < new);
        predecessors[at] = length.checked_sub(1).map(|prior| tails[prior]);
        if let Some(tail) = tails.get_mut(length) {
            *tail = at;
        } else {
            tails.push(at);
        }
    }
    let mut kept = Vec::with_capacity(tails.len());
    let mut current = tails.last().copied();
    while let Some(at) = current {
        kept.push(pairs[at]);
        current = predecessors[at];
    }
    kept.reverse();
    kept
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;
    use crate::oracle::rng::Rng;
    use crate::wire::Kind;
    use crate::wire_builder::Commands;
    use std::collections::HashMap;

    const OWNER: u32 = 1;

    fn classify(tree: &Tree, key: Key) -> crate::Result<Class> {
        Ok(match &tree.node(key).kind {
            Kind::Element(tag) if tag == "item" => Class::Item,
            Kind::Element(tag) if tag == "skip" => Class::Skip,
            Kind::Element(tag) if tag.is_empty() => Class::Container,
            Kind::Element(tag) => return Err(format!("unexpected {tag}")),
            _ => Class::Container,
        })
    }

    /// Every item under `owner` in wire order: the oracle.
    fn flatten(tree: &Tree, owner: Key) -> Vec<Key> {
        let mut keys = Vec::new();
        let mut pending: Vec<Key> = tree.node(owner).children.iter().rev().copied().collect();
        while let Some(key) = pending.pop() {
            match classify(tree, key).unwrap() {
                Class::Item => keys.push(key),
                Class::Container => pending.extend(tree.node(key).children.iter().rev()),
                Class::Skip => {}
            }
        }
        keys
    }

    fn inside(tree: &Tree, owner: Key, mut key: Key) -> bool {
        loop {
            if key == owner {
                return true;
            }
            match tree.parent(key) {
                Some(parent) => key = parent,
                None => return false,
            }
        }
    }

    fn apply(tree: &mut Tree, edit: impl FnOnce(&mut Commands)) {
        let mut commands = Commands::new();
        edit(&mut commands);
        commands.apply(tree).unwrap();
    }

    /// Random batches of inserts, removals and moves of items, nested
    /// containers, skipped elements, text, and nodes inside items: the
    /// splice applied to the old items gives the items a full walk finds,
    /// and the walk visits no more nodes than a full one.
    #[test]
    fn random_splices_match_a_full_walk() {
        let mut rng = Rng::seeded(0x5EED_C011_EC71_0700);
        let mut tree = Tree::new();
        apply(&mut tree, |c| {
            c.element(OWNER, 0, 0, "ui-owner");
        });
        tree.take_changes();
        let owner = tree.key(OWNER).unwrap();
        let mut next = 10;
        let mut ids: HashMap<Key, u32> = HashMap::from([(owner, OWNER)]);
        for step in 0..4000 {
            let old = flatten(&tree, owner);
            let at: HashMap<Key, usize> = old.iter().enumerate().map(|(i, &k)| (k, i)).collect();
            for _ in 0..1 + rng.index(4) {
                ids.retain(|&key, _| tree.contains(key));
                let mut live: Vec<Key> = ids.keys().copied().collect();
                live.sort_unstable();
                let key = live[rng.index(live.len())];
                let id = ids[&key];
                let element = matches!(tree.node(key).kind, Kind::Element(_));
                let in_item = matches!(&tree.node(key).kind, Kind::Element(tag) if tag == "item");
                match rng.index(12) {
                    // Insert into the owner, a container or an item.
                    // Mostly into the owner or a container.
                    0..=5
                        if element
                            && ids.len() < 300
                            && (key == owner
                                || matches!(classify(&tree, key), Ok(Class::Container))
                                || rng.chance(10)) =>
                    {
                        let children = tree.node(key).children.to_vec();
                        let before = if children.is_empty() || rng.chance(30) {
                            0
                        } else {
                            ids[&children[rng.index(children.len())]]
                        };
                        next += 1;
                        let tag = if in_item {
                            "inner"
                        } else {
                            ["item", "item", "", "skip"][rng.index(4)]
                        };
                        let text = rng.chance(15);
                        apply(&mut tree, |c| {
                            if text {
                                c.text(next, id, before, "text");
                            } else {
                                c.element(next, id, before, tag);
                            }
                        });
                        ids.insert(tree.key(next).unwrap(), next);
                    }
                    6 if key != owner && (tree.node(key).children.is_empty() || rng.chance(5)) => {
                        apply(&mut tree, |c| {
                            c.remove(id);
                        })
                    }
                    7..=9 if key != owner => {
                        let parent = tree.parent(key).unwrap();
                        let siblings = tree.node(parent).children.to_vec();
                        let before = if rng.chance(20) {
                            0
                        } else {
                            ids[&siblings[rng.index(siblings.len())]]
                        };
                        apply(&mut tree, |c| {
                            c.move_before(id, before);
                        });
                    }
                    _ if element => apply(&mut tree, |c| {
                        c.attr(id, "label", Some(&format!("{step}")));
                    }),
                    _ => {}
                }
            }
            let changes = tree.take_changes();
            let within_owner = |keys: &std::collections::BTreeSet<Key>| -> Vec<Key> {
                keys.iter()
                    .copied()
                    .filter(|&key| inside(&tree, owner, key))
                    .collect()
            };
            let delta = Delta {
                changed: within_owner(&changes.changed),
                structure: within_owner(&changes.structure),
                moved: within_owner(&changes.moved),
                removed: changes.removed.as_slice().into(),
            };
            let new = flatten(&tree, owner);
            let items = Items {
                owner,
                old: |index| old[index],
                len: old.len(),
                at: |key| at.get(&key).copied(),
                head: None,
                classify: |key| classify(&tree, key),
            };
            let splice = splice(&tree, &items, &delta)
                .unwrap()
                .unwrap_or_else(|| panic!("step {step}: no splice"));
            let mut got = old.clone();
            got.splice(splice.start..splice.start + splice.removed, splice.keys);
            assert_eq!(got, new, "step {step}");
        }
    }
}
