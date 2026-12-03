//! A row template (a nested node tree plus holes addressed by child-index
//! paths) is defined, instantiated and then has some holes updated; after
//! every command the tree must agree with `ModelTree`.
//!
//! `ddmin` in `tree_matches_the_reference_model` can drop whole edits but
//! cannot simplify the nested `TemplateSpec` inside one edit, so a failing
//! template keeps every random child, attribute and hole. proptest shrinks
//! the tree shape, the hole list and each field.
//!
//! Seeding shares the in-tree knobs: `ROC_HOST_SEED` fixes proptest's RNG
//! and `ROC_HOST_ITERS` sets the case count, so `cargo test` is
//! deterministic and CI stays short. Failure persistence is off; the
//! printed seed replays a failure.

use super::model::{Edit, check_step};
use super::rng;
use crate::wire::Tree;
use crate::wire_builder::{HoleSpec, HoleValue, TemplateNode, TemplateSpec};
use proptest::prelude::*;
use proptest::sample::select;
use proptest::test_runner::{Config, RngSeed, TestCaseError, TestError, TestRunner};

const TAGS: &[&str] = &["ui-vstack", "ui-text", "ui-button", "ui-asset-image", ""];
const ATTRS: &[&str] = &["text", "enabled", "asset", "checked"];
const VALUES: &[&str] = &["", "a", "b", "true"];
const EVENTS: &[&str] = &["click", "roc-raster-bind", "close-request"];
/// Mixed into `ROC_HOST_SEED` so this property draws its own cases.
const SALT: u64 = 0x7e37_1a7e_0000_0001;

fn value() -> impl Strategy<Value = String> {
    select(VALUES).prop_map(str::to_string)
}

fn node() -> impl Strategy<Value = TemplateNode> {
    let leaf = prop_oneof![
        value().prop_map(TemplateNode::Text),
        (
            select(TAGS),
            prop::collection::vec((select(ATTRS), value()), 0..2)
        )
            .prop_map(|(tag, attrs)| TemplateNode::Element {
                tag: tag.into(),
                attrs: attrs.into_iter().map(|(n, v)| (n.into(), v)).collect(),
                children: Vec::new(),
            }),
    ];
    leaf.prop_recursive(3, 16, 3, |inner| {
        (
            select(TAGS),
            prop::collection::vec((select(ATTRS), value()), 0..2),
            prop::collection::vec(inner, 1..4),
        )
            .prop_map(|(tag, attrs, children)| TemplateNode::Element {
                tag: tag.into(),
                attrs: attrs.into_iter().map(|(n, v)| (n.into(), v)).collect(),
                children,
            })
    })
}

fn hole() -> impl Strategy<Value = HoleSpec> {
    prop_oneof![
        Just(HoleSpec::Text),
        select(ATTRS).prop_map(|name| HoleSpec::Attr(name.into())),
        (0u8..4, select(EVENTS)).prop_map(|(handler, name)| HoleSpec::Event {
            handler,
            name: name.into(),
            kind: 1,
            policies: 0,
        }),
        Just(HoleSpec::Id),
        Just(HoleSpec::Ref),
        (1u8..=5).prop_map(HoleSpec::Prop),
    ]
}

/// Fit a drawn path to `root`: each index wraps modulo the child count and
/// the path stops at a node with no children, so every hole names a node.
/// Invalid paths stay covered by `tree_matches_the_reference_model`.
fn resolve(root: &TemplateNode, path: &[u8]) -> Vec<u8> {
    let mut node = root;
    let mut fitted = Vec::new();
    for &index in path {
        let TemplateNode::Element { children, .. } = node else {
            break;
        };
        if children.is_empty() {
            break;
        }
        let index = index as usize % children.len();
        fitted.push(index as u8);
        node = &children[index];
    }
    fitted
}

/// A hole, a raw child-index path and its value at instantiation. The path
/// is drawn independently of the tree and fitted to it in `prop_map`, not
/// with `prop_flat_map`, so the tree and the holes shrink independently.
fn hole_with_value() -> impl Strategy<Value = (HoleSpec, Vec<u8>, HoleValue)> {
    (
        hole(),
        prop::collection::vec(0u8..3, 0..3),
        value(),
        prop::option::of(value()),
        0u32..6,
    )
        .prop_map(|(hole, path, text, maybe, ref_id)| {
            let value = match hole {
                HoleSpec::Text => HoleValue::Text(text),
                HoleSpec::Attr(_) => HoleValue::Attr(maybe),
                HoleSpec::Event { .. } => HoleValue::Event,
                // Renumbered per hole below, so a clash is never the failure.
                HoleSpec::Id => HoleValue::Id(0),
                HoleSpec::Ref => HoleValue::Ref(ref_id),
                HoleSpec::Prop(_) => HoleValue::Prop(text),
            };
            (hole, path, value)
        })
}

/// The template, its hole values, and later hole updates as
/// (hole index, value) pairs.
type Case = (TemplateSpec, Vec<HoleValue>, Vec<(u8, Option<String>)>);

fn case() -> impl Strategy<Value = Case> {
    (
        prop::collection::vec(node(), 0..3),
        prop::collection::vec(hole_with_value(), 0..4),
        prop::collection::vec((0u8..4, prop::option::of(value())), 0..4),
    )
        .prop_map(|(children, holes, updates)| {
            let root = TemplateNode::Element {
                tag: "ui-hstack".into(),
                attrs: Vec::new(),
                children,
            };
            let (holes, values) = holes
                .into_iter()
                .enumerate()
                .map(|(index, (hole, path, value))| {
                    let value = match value {
                        HoleValue::Id(_) => HoleValue::Id(100 + index as u32),
                        other => other,
                    };
                    ((hole, resolve(&root, &path)), value)
                })
                .unzip();
            (TemplateSpec { root, holes }, values, updates)
        })
}

fn edits((spec, values, updates): &Case) -> Vec<Edit> {
    let mut edits = vec![
        Edit::Template(1, spec.clone()),
        Edit::Instantiate {
            id: 10,
            parent: 0,
            before: 0,
            template: 1,
            holes: values.clone(),
        },
    ];
    for (hole, value) in updates {
        let edit = match spec.holes.get(*hole as usize).map(|h| &h.0) {
            Some(HoleSpec::Attr(_)) => Edit::HoleAttr(10, *hole, value.clone()),
            Some(HoleSpec::Prop(_)) => Edit::HoleProp(10, *hole, value.clone().unwrap_or_default()),
            _ => Edit::HoleText(10, *hole, value.clone().unwrap_or_default()),
        };
        edits.push(edit);
    }
    edits
}

/// Check every step; whether the row instantiated with at least one hole.
fn check(case: &Case) -> Result<bool, String> {
    let mut tree = Tree::new();
    let mut model = super::model::ModelTree::new();
    let mut filled = false;
    for (step, edit) in edits(case).iter().enumerate() {
        match check_step(&mut tree, &mut model, edit) {
            Ok(None) => break,
            Ok(Some(applied)) => filled |= step == 1 && applied && !case.1.is_empty(),
            Err(message) => return Err(format!("step {step}: {message}")),
        }
    }
    Ok(filled)
}

#[test]
fn instantiated_templates_match_the_reference_model() {
    let seed = rng::seed() ^ SALT;
    let mut runner = TestRunner::new(Config {
        cases: rng::iterations(256) as u32,
        rng_seed: RngSeed::Fixed(seed),
        failure_persistence: None,
        ..Config::default()
    });
    let started = std::time::Instant::now();
    let (cases, filled) = (std::cell::Cell::new(0u32), std::cell::Cell::new(0u32));
    let result = runner.run(&case(), |case| {
        let ok = check(&case).map_err(TestCaseError::fail)?;
        cases.set(cases.get() + 1);
        filled.set(filled.get() + u32::from(ok));
        Ok(())
    });
    match result {
        Ok(()) => {
            if std::env::var_os("ROC_HOST_TEST_REPORT").is_some() {
                eprintln!(
                    "templates: {} cases, {} filled holes",
                    cases.get(),
                    filled.get()
                );
            }
            // Guard the generator: most rows must fill holes.
            assert!(
                2 * filled.get() > cases.get(),
                "{} of {} rows filled holes",
                filled.get(),
                cases.get()
            );
        }
        Err(TestError::Fail(reason, minimal)) => panic!(
            "a template disagrees with its model (ROC_HOST_SEED={:#x}) after {:?}: {reason}\n\
             minimal case: {minimal:#?}",
            rng::seed(),
            started.elapsed()
        ),
        Err(error) => panic!("{error}"),
    }
}
