//! Spec introspection tests for `Control::Scene` (`prim-box`) cut-over controls:
//! `range-slider`, `progress-bar`, `info-bar`, `link`, `expander`, and `badge`.

use super::{CONTENT, TestHost};
use crate::display_preferences::DisplayPreferences;

#[test]
fn scene_range_slider_spec_helpers_locate_thumbs_and_report_disabled() {
    let mut host = TestHost::mount("", |c| {
        c.element(3, CONTENT, 0, "prim-box")
            .attr(3, "layout-dir", Some("col"))
            .element(10, 3, 0, "prim-box")
            .attr(10, "spec-kind", Some("range-slider"))
            .attr(10, "a11y-role", Some("group"))
            .attr(10, "a11y-name", Some("Price Range"))
            .attr(10, "layout-w", Some("240"))
            .attr(10, "layout-h", Some("32"))
            .element(11, 10, 0, "prim-box")
            .attr(11, "a11y-role", Some("slider"))
            .attr(11, "a11y-name", Some("Minimum"))
            .attr(11, "a11y-value-now", Some("25"))
            .attr(11, "a11y-value-min", Some("0"))
            .attr(11, "a11y-value-max", Some("200"))
            .element(12, 10, 0, "prim-box")
            .attr(12, "a11y-role", Some("slider"))
            .attr(12, "a11y-name", Some("Maximum"))
            .attr(12, "a11y-value-now", Some("150"))
            .attr(12, "a11y-value-min", Some("0"))
            .attr(12, "a11y-value-max", Some("200"));
    });
    let key = host.tree.key(10).unwrap();
    let low_key = host.tree.key(11).unwrap();
    let high_key = host.tree.key(12).unwrap();

    assert!(
        host.surface()
            .spec_label_matches(&host.tree, key, "range-slider", "Price Range")
    );
    assert_eq!(
        host.surface()
            .spec_label(&host.tree, key, "range-slider")
            .as_deref(),
        Some("Price Range")
    );
    assert_eq!(
        host.surface().spec_range_slider(&host.tree, key).unwrap(),
        ((low_key, high_key), (25, 150))
    );
    assert!(!host.surface().spec_disabled(&host.tree, key).unwrap());

    // Updating thumb values and disabling the control reflects immediately.
    host.apply(|c| {
        c.attr(11, "a11y-value-now", Some("40"))
            .attr(12, "a11y-value-now", Some("120"))
            .attr(10, "a11y-disabled", Some("true"));
    });
    assert_eq!(
        host.surface().spec_range_slider(&host.tree, key).unwrap(),
        ((low_key, high_key), (40, 120))
    );
    assert!(host.surface().spec_disabled(&host.tree, key).unwrap());
}

#[test]
fn scene_progress_bar_info_bar_link_expander_and_badge_spec_introspection() {
    let mut host = TestHost::mount("", |c| {
        c.element(3, CONTENT, 0, "prim-box")
            .attr(3, "layout-dir", Some("col"))
            // ProgressBar (20)
            .element(20, 3, 0, "prim-box")
            .attr(20, "spec-kind", Some("progress-bar"))
            .attr(20, "spec-progress", Some("3/10"))
            .attr(20, "a11y-role", Some("progress"))
            .attr(20, "a11y-name", Some("Upload"))
            .attr(20, "a11y-read-only", Some("true"))
            // InfoBar (30)
            .element(30, 3, 0, "prim-box")
            .attr(30, "spec-kind", Some("info-bar"))
            .attr(30, "a11y-role", Some("status"))
            .attr(30, "a11y-name", Some("Heads up: Sync complete."))
            .element(31, 30, 0, "prim-text")
            .text(32, 31, 0, "Heads up")
            .element(33, 30, 0, "prim-text")
            .text(34, 33, 0, "Sync complete.")
            // Link (40)
            .element(40, 3, 0, "prim-box")
            .attr(40, "spec-kind", Some("link"))
            .attr(40, "a11y-role", Some("link"))
            .attr(40, "a11y-name", Some("Read docs"))
            .listen_with(40, 101, "click", 10, 0)
            // Expander (50) with clickable header child (51)
            .element(50, 3, 0, "prim-box")
            .attr(50, "spec-kind", Some("expander"))
            .attr(50, "a11y-name", Some("Advanced"))
            .element(51, 50, 0, "prim-box")
            .attr(51, "a11y-role", Some("disclosure"))
            .listen_with(51, 102, "click", 10, 0)
            // Badge (60)
            .element(60, 3, 0, "prim-box")
            .attr(60, "spec-kind", Some("badge"))
            .element(61, 60, 0, "prim-text")
            .text(62, 61, 0, "Beta");
    });

    // ProgressBar
    let prog = host.tree.key(20).unwrap();
    assert!(
        host.surface()
            .spec_label_matches(&host.tree, prog, "progress-bar", "Upload")
    );
    assert!(
        host.surface()
            .spec_progress(&host.tree, prog, "3/10")
            .is_ok()
    );
    assert!(
        host.surface()
            .spec_progress(&host.tree, prog, "idle")
            .is_err()
    );

    // Reduced-motion indeterminate progress requires label role + non-empty name.
    host.apply(|c| {
        c.attr(20, "spec-progress", Some("indeterminate"))
            .attr(20, "a11y-role", Some("label"))
            .attr(20, "a11y-name", Some("Upload (busy)"));
    });
    host.set_display_preferences(DisplayPreferences {
        text_scale: 1.0,
        animations: false,
    });
    assert!(
        host.surface()
            .spec_label_matches(&host.tree, prog, "progress-bar", "Upload")
    );
    assert!(
        host.surface()
            .spec_progress(&host.tree, prog, "indeterminate")
            .is_ok()
    );

    // InfoBar matches title, message, or full announcement, and spec_text returns a11y-name.
    let bar = host.tree.key(30).unwrap();
    assert!(
        host.surface()
            .spec_label_matches(&host.tree, bar, "text", "Heads up")
    );
    assert!(
        host.surface()
            .spec_label_matches(&host.tree, bar, "text", "Sync complete.")
    );
    assert_eq!(
        host.surface().spec_text(&host.tree, bar).unwrap(),
        "Heads up: Sync complete."
    );

    // Link & Expander click target resolution.
    let link = host.tree.key(40).unwrap();
    let exp = host.tree.key(50).unwrap();
    let exp_hdr = host.tree.key(51).unwrap();
    assert_eq!(
        crate::view::spec_scene_click_target(&host.tree, link),
        Some(link)
    );
    assert_eq!(
        crate::view::spec_scene_click_target(&host.tree, exp),
        Some(exp_hdr)
    );

    // Badge falls back to descendant prim-text when a11y-name is absent.
    let badge = host.tree.key(60).unwrap();
    assert!(
        host.surface()
            .spec_label_matches(&host.tree, badge, "badge", "Beta")
    );
    assert_eq!(host.surface().spec_text(&host.tree, badge).unwrap(), "Beta");
}
