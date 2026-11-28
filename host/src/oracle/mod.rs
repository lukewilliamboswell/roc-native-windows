//! In-tree property-test support: a seeded generator and a shrinker, with
//! no external crates. See docs/contributing.adoc, "Property tests".

pub(crate) mod rng;
pub(crate) mod shrink;
