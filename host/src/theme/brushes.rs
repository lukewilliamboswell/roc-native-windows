//! Per-surface solid GDI brush cache.

use super::*;

/// Solid brushes shared by one surface, keyed by color.
#[derive(Default)]
pub(crate) struct Brushes {
    brushes: BTreeMap<COLORREF, HBRUSH>,
    /// The colours asked for since `begin`.
    used: BTreeSet<COLORREF>,
}

impl Brushes {
    /// Start a full restyle, after which `sweep` keeps only the brushes it
    /// asked for. Restyling one control between sweeps keeps every brush.
    pub(crate) fn begin(&mut self) {
        self.used.clear();
    }

    pub(crate) fn get(&mut self, color: COLORREF) -> HBRUSH {
        self.used.insert(color);
        // SAFETY: GDI owns the brush until Brushes deletes it.
        *self
            .brushes
            .entry(color)
            .or_insert_with(|| crate::native::create_solid_brush(color))
    }

    /// Delete brushes no control asked for since the last sweep.
    pub(crate) fn sweep(&mut self) {
        let used = std::mem::take(&mut self.used);
        self.brushes.retain(|color, brush| {
            let keep = used.contains(color);
            if !keep {
                // SAFETY: No control property references an unused brush.
                crate::native::delete_object(*brush);
            }
            keep
        });
    }
}

impl Drop for Brushes {
    fn drop(&mut self) {
        for brush in self.brushes.values() {
            // SAFETY: The surface is being torn down with its controls.
            crate::native::delete_object(*brush);
        }
    }
}
