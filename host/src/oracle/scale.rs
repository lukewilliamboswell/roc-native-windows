//! Complexity oracles: count operations at n, 2n and 4n, never time.

/// Work grows at most linearly, with slack for constant overheads.
pub(crate) const LINEAR: f64 = 1.15;
/// Work does not grow with n.
pub(crate) const CONSTANT: f64 = 0.1;

/// Measure `work` at `n`, `2n` and `4n` and fail when the log-log slope
/// between consecutive sizes exceeds `max_exponent`: quadratic work has
/// slope 2, linear 1 and constant 0. Returns the measured points so a
/// test can print or record them.
#[track_caller]
pub(crate) fn assert_scales(
    what: &str,
    n: usize,
    max_exponent: f64,
    work: impl FnMut(usize) -> u64,
) -> Vec<(usize, u64)> {
    let points = measure(n, work);
    if let Err(message) = check(what, &points, max_exponent) {
        panic!("{message}");
    }
    points
}

/// The work at `n`, `2n` and `4n`.
pub(crate) fn measure(n: usize, mut work: impl FnMut(usize) -> u64) -> Vec<(usize, u64)> {
    [n, 2 * n, 4 * n]
        .into_iter()
        .map(|size| (size, work(size)))
        .collect()
}

/// The steepest log-log slope between consecutive points. Zero work
/// counts as one operation so constant-zero work has slope 0.
pub(crate) fn exponent(points: &[(usize, u64)]) -> f64 {
    points
        .windows(2)
        .map(|pair| {
            let (n0, w0) = (pair[0].0 as f64, pair[0].1.max(1) as f64);
            let (n1, w1) = (pair[1].0 as f64, pair[1].1.max(1) as f64);
            (w1 / w0).ln() / (n1 / n0).ln()
        })
        .fold(f64::NEG_INFINITY, f64::max)
}

pub(crate) fn check(what: &str, points: &[(usize, u64)], max_exponent: f64) -> Result<(), String> {
    let slope = exponent(points);
    if slope > max_exponent {
        Err(format!(
            "{what}: work grows as n^{slope:.2} (limit n^{max_exponent}); (n, work) = {points:?}"
        ))
    } else {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tells_linear_from_quadratic() {
        assert_scales("linear", 100, LINEAR, |n| 3 * n as u64 + 7);
        assert_scales("constant", 100, CONSTANT, |_| 4);
        assert_scales("zero", 100, CONSTANT, |_| 0);
        let quadratic = measure(100, |n| (n * n) as u64);
        assert!((exponent(&quadratic) - 2.0).abs() < 1e-9);
        assert!(check("quadratic", &quadratic, LINEAR).is_err());
        let n_log_n = measure(1000, |n| (n as f64 * (n as f64).log2()) as u64);
        assert!(check("n log n", &n_log_n, LINEAR).is_ok());
    }
}
