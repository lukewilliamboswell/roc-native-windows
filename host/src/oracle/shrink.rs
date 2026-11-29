//! Delta debugging (ddmin): reduce a failing list of steps to a smaller
//! list that still fails.

/// Return a sublist of `items`, in order, for which `fails` still holds and
/// from which no single chunk at the final granularity can be removed.
/// `fails(items)` must hold on entry.
pub(crate) fn ddmin<T: Clone>(items: Vec<T>, mut fails: impl FnMut(&[T]) -> bool) -> Vec<T> {
    let mut items = items;
    let mut parts = 2;
    while items.len() >= 2 {
        let chunk = items.len().div_ceil(parts);
        let mut reduced = false;
        // A single chunk that fails on its own.
        for start in (0..items.len()).step_by(chunk) {
            let subset = items[start..(start + chunk).min(items.len())].to_vec();
            if subset.len() < items.len() && fails(&subset) {
                items = subset;
                parts = 2;
                reduced = true;
                break;
            }
        }
        if reduced {
            continue;
        }
        // Everything but one chunk.
        for start in (0..items.len()).step_by(chunk) {
            let end = (start + chunk).min(items.len());
            let complement: Vec<T> = items[..start]
                .iter()
                .chain(&items[end..])
                .cloned()
                .collect();
            if fails(&complement) {
                items = complement;
                parts = (parts - 1).max(2);
                reduced = true;
                break;
            }
        }
        if !reduced {
            if parts >= items.len() {
                break;
            }
            parts = (parts * 2).min(items.len());
        }
    }
    if items.len() == 1 && fails(&[]) {
        items.clear();
    }
    items
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_failing_pair() {
        let items: Vec<u32> = (0..50).collect();
        let fails = |list: &[u32]| list.contains(&13) && list.contains(&37);
        assert_eq!(ddmin(items, fails), vec![13, 37]);
    }

    #[test]
    fn keeps_order_and_reaches_one_item() {
        let items: Vec<u32> = (0..9).collect();
        assert_eq!(ddmin(items, |list| list.contains(&4)), vec![4]);
    }
}
