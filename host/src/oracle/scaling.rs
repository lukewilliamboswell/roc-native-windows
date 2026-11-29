//! Complexity oracles for the wire tree. Each test counts the tree's own
//! bookkeeping (`tree-scan`: child lookups and ref sweeps, `tree-shift`:
//! siblings moved by an insert or remove) at n, 2n and 4n.
//! `ROC_HOST_WORK_REPORT=1` prints the measured points.

use super::scale::{CONSTANT, LINEAR, assert_scales};
use crate::wire::Tree;
use crate::wire_builder::{Commands, HoleSpec, HoleValue, TemplateNode, TemplateSpec};
use crate::work::{self, Op};

const LIST: u32 = 1;
const HEADER: u32 = 2;
const ANCHOR: u32 = 3;
const ROW: u32 = 1000;
const TEMPLATE: u32 = 9;

fn report(what: &str, points: &[(usize, u64)]) {
    if std::env::var_os("ROC_HOST_WORK_REPORT").is_some() {
        eprintln!("{what}: {points:?}");
    }
}

/// A list that shares its parent with a header and a trailing anchor, as
/// an `each` that is not its parent's sole child mounts.
fn list() -> Tree {
    let mut tree = Tree::new();
    Commands::new()
        .element(LIST, 0, 0, "ui-vstack")
        .text(HEADER, LIST, 0, "Header")
        .comment(ANCHOR, LIST, 0, "each")
        .apply(&mut tree)
        .unwrap();
    tree
}

fn mount_rows(tree: &mut Tree, n: usize) {
    let mut batch = Commands::new();
    for i in 0..n as u32 {
        batch.element(ROW + i, LIST, ANCHOR, "ui-text");
    }
    batch.apply(tree).unwrap();
}

fn counted(op: Op, f: impl FnOnce()) -> u64 {
    work::measure(f).1.get(op)
}

// wire-3: each row mounts before the trailing anchor.
#[test]
fn mounting_rows_before_an_anchor_is_linear() {
    for op in [Op::TreeScan, Op::TreeShift] {
        let points = assert_scales(
            &format!("mount n rows before an anchor ({})", op.name()),
            1000,
            LINEAR,
            |n| {
                let mut tree = list();
                counted(op, || mount_rows(&mut tree, n))
            },
        );
        report(op.name(), &points);
    }
}

// wire-3: a filter that empties a list that is not its parent's sole
// child removes each row with its own opcode 5, first row first.
#[test]
fn removing_rows_one_by_one_is_linear() {
    for op in [Op::TreeScan, Op::TreeShift] {
        let points = assert_scales(
            &format!("remove n rows in order ({})", op.name()),
            1000,
            LINEAR,
            |n| {
                let mut tree = list();
                mount_rows(&mut tree, n);
                let mut batch = Commands::new();
                for i in 0..n as u32 {
                    batch.remove(ROW + i);
                }
                counted(op, || batch.apply(&mut tree).unwrap())
            },
        );
        report(&format!("remove rows, {}", op.name()), &points);
    }
}

// wire-3 / reconcile-12: a keyed reorder moves each row with opcode 4.
// Reversing the rows moves each one from the middle of the list.
#[test]
fn reversing_rows_is_linear() {
    for op in [Op::TreeScan, Op::TreeShift] {
        let points = assert_scales(
            &format!("reverse n rows ({})", op.name()),
            1000,
            LINEAR,
            |n| {
                let mut tree = list();
                mount_rows(&mut tree, n);
                let mut batch = Commands::new();
                for i in 1..n as u32 {
                    batch.move_before(ROW + i, ROW + i - 1);
                }
                let work = counted(op, || batch.apply(&mut tree).unwrap());
                let order: Vec<_> = tree
                    .node(tree.key(LIST).unwrap())
                    .children
                    .iter()
                    .map(|&child| tree.node(child).text.clone())
                    .collect();
                assert_eq!(order.first().map(String::as_str), Some("Header"));
                tree.check_invariants().unwrap();
                work
            },
        );
        report(&format!("reverse rows, {}", op.name()), &points);
    }
}

/// A row template whose root carries a ref, as a text field row with
/// `Engine.ref` does.
fn ref_row() -> Vec<u8> {
    TemplateSpec {
        root: TemplateNode::Element {
            tag: "ui-text-field".into(),
            attrs: Vec::new(),
            children: vec![TemplateNode::Text(String::new())],
        },
        holes: vec![(HoleSpec::Ref, Vec::new()), (HoleSpec::Text, vec![0])],
    }
    .encode()
}

fn mount_ref_rows(tree: &mut Tree, parent: u32, first: u32, n: usize) {
    let mut batch = Commands::new();
    for i in 0..n as u32 {
        batch.instantiate(
            first + i,
            parent,
            0,
            TEMPLATE,
            &[HoleValue::Ref(first + i), HoleValue::Text("row".into())],
        );
    }
    batch.apply(tree).unwrap();
}

// wire-4 / reconcile-12: clearing n rows that each hold a ref.
#[test]
fn clearing_rows_with_refs_is_linear() {
    let points = assert_scales("clear n rows with refs (tree-scan)", 500, LINEAR, |n| {
        let mut tree = Tree::new();
        Commands::new()
            .template(TEMPLATE, &ref_row())
            .element(LIST, 0, 0, "ui-vstack")
            .apply(&mut tree)
            .unwrap();
        mount_ref_rows(&mut tree, LIST, ROW, n);
        counted(Op::TreeScan, || {
            Commands::new().clear(LIST).apply(&mut tree).unwrap()
        })
    });
    report("clear ref rows, tree-scan", &points);
}

// wire-4: removing one node costs the same however many refs live
// elsewhere.
#[test]
fn removing_one_node_ignores_unrelated_refs() {
    let points = assert_scales(
        "remove one node beside n refs (tree-scan)",
        500,
        CONSTANT,
        |n| {
            let mut tree = Tree::new();
            Commands::new()
                .template(TEMPLATE, &ref_row())
                .element(LIST, 0, 0, "ui-vstack")
                .element(HEADER, 0, 0, "ui-text")
                .apply(&mut tree)
                .unwrap();
            mount_ref_rows(&mut tree, LIST, ROW, n);
            counted(Op::TreeScan, || {
                Commands::new().remove(HEADER).apply(&mut tree).unwrap()
            })
        },
    );
    report("remove one node, tree-scan", &points);
}
