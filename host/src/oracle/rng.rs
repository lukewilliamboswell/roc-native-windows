//! SplitMix64, seeded from `ROC_HOST_SEED`, with the iteration count from
//! `ROC_HOST_ITERS`. A failing property prints its seed, and setting
//! `ROC_HOST_SEED` to it replays the same cases.

/// The seed when `ROC_HOST_SEED` is unset, so `cargo test` is repeatable.
pub(crate) const DEFAULT_SEED: u64 = 0x5eed_1a40_7c0d_e5ed;

pub(crate) struct Rng(u64);

impl Rng {
    pub(crate) fn new(seed: u64) -> Self {
        Self(seed)
    }

    /// A generator seeded from `ROC_HOST_SEED` mixed with a per-test salt.
    pub(crate) fn seeded(salt: u64) -> Self {
        Self::new(seed() ^ salt)
    }

    pub(crate) fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    }

    /// A value in `0..n`. `n` must be positive.
    pub(crate) fn below(&mut self, n: u64) -> u64 {
        assert!(n > 0);
        // Multiply-shift keeps the bias below 2^-32 for the small ranges
        // tests use.
        ((u128::from(self.next_u64()) * u128::from(n)) >> 64) as u64
    }

    /// A value in `low..=high`.
    pub(crate) fn range(&mut self, low: i32, high: i32) -> i32 {
        assert!(low <= high);
        let span = (i64::from(high) - i64::from(low) + 1) as u64;
        (i64::from(low) + self.below(span) as i64) as i32
    }

    /// True with probability `percent` / 100.
    pub(crate) fn chance(&mut self, percent: u64) -> bool {
        self.below(100) < percent
    }

    pub(crate) fn pick<'a, T>(&mut self, items: &'a [T]) -> &'a T {
        &items[self.below(items.len() as u64) as usize]
    }

    /// An independent generator for one case, so a case replays from its
    /// own seed.
    pub(crate) fn split(&mut self) -> u64 {
        self.next_u64()
    }
    /// The generator for case `case` of a run seeded with `seed`, so one
    /// failing case replays without running the cases before it.
    pub(crate) fn case(seed: u64, case: u64) -> Self {
        Self(Self(seed ^ case.wrapping_mul(0xa076_1d64_78bd_642f)).next_u64())
    }

    /// A value in `0..n`, as an index. `n` must be positive.
    pub(crate) fn index(&mut self, n: usize) -> usize {
        self.below(n as u64) as usize
    }

    /// Fisher-Yates shuffle in place.
    pub(crate) fn shuffle<T>(&mut self, items: &mut [T]) {
        for index in (1..items.len()).rev() {
            items.swap(index, self.index(index + 1));
        }
    }

    pub(crate) fn byte(&mut self) -> u8 {
        self.next_u64() as u8
    }
}

/// `ROC_HOST_SEED` as decimal or `0x` hex, or the fixed default.
pub(crate) fn seed() -> u64 {
    std::env::var("ROC_HOST_SEED")
        .ok()
        .and_then(|text| parse(text.trim()))
        .unwrap_or(DEFAULT_SEED)
}

/// `ROC_HOST_ITERS`, or `default`.
pub(crate) fn iterations(default: usize) -> usize {
    std::env::var("ROC_HOST_ITERS")
        .ok()
        .and_then(|text| text.trim().parse().ok())
        .unwrap_or(default)
}

fn parse(text: &str) -> Option<u64> {
    match text.strip_prefix("0x").or_else(|| text.strip_prefix("0X")) {
        Some(hex) => u64::from_str_radix(hex, 16).ok(),
        None => text.parse().ok(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn splitmix_matches_the_reference_sequence() {
        // The first outputs of SplitMix64 seeded with 0, from the
        // reference C implementation.
        let mut rng = Rng::new(0);
        assert_eq!(rng.next_u64(), 0xe220_a839_7b1d_cdaf);
        assert_eq!(rng.next_u64(), 0x6e78_9e6a_a1b9_65f4);
    }

    #[test]
    fn ranges_stay_in_bounds() {
        let mut rng = Rng::new(7);
        for _ in 0..10_000 {
            let value = rng.range(-3, 5);
            assert!((-3..=5).contains(&value));
            assert!(rng.below(3) < 3);
        }
        assert_eq!(rng.range(4, 4), 4);
        assert!((0..1000).all(|_| rng.index(5) < 5));
    }

    #[test]
    fn cases_are_independent_and_reproducible() {
        let first = Rng::case(7, 3).next_u64();
        assert_eq!(first, Rng::case(7, 3).next_u64());
        assert_ne!(first, Rng::case(7, 4).next_u64());
    }

    #[test]
    fn seeds_parse_as_decimal_or_hex() {
        assert_eq!(parse("42"), Some(42));
        assert_eq!(parse("0x2a"), Some(42));
        assert_eq!(parse("seed"), None);
    }

    #[test]
    fn seeded_and_shuffle_are_deterministic_permutations() {
        let mut a = Rng::seeded(0x1234);
        let mut b = Rng::seeded(0x1234);
        let mut xs = [0, 1, 2, 3, 4, 5, 6, 7];
        let mut ys = xs;
        a.shuffle(&mut xs);
        b.shuffle(&mut ys);
        assert_eq!(xs, ys);
        xs.sort();
        assert_eq!(xs, [0, 1, 2, 3, 4, 5, 6, 7]);
    }
}
