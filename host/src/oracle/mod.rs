//! In-tree correctness oracles: a seeded generator and a shrinker shared
//! by the property tests, a complexity check, a reference model of the
//! wire tree, a stable fuzz smoke test, and a proptest property for nested
//! row templates (proptest is a dev-dependency). Test-only, so nothing
//! here links into the shipped host.
//!
//! `ROC_HOST_SEED` replays one seed and `ROC_HOST_ITERS` scales the number
//! of random cases. See "Check layout against its reference model" and
//! "Check the host against oracles" in docs/contributing.adoc.

pub(crate) mod rng;
pub(crate) mod scale;
pub(crate) mod shrink;

mod model;
mod scaling;
mod smoke;
mod template_prop;
