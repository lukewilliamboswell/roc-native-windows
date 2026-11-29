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
