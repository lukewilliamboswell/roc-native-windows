//! In-tree correctness oracles with no external crates: a seeded
//! generator and a shrinker shared by every property test, a complexity
//! check, a reference model of the wire tree and a stable fuzz smoke test.
//! Test-only, so nothing here links into the shipped host.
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
