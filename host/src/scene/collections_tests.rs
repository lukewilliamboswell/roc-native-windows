//! Unit and live COM `IUIAutomation` tests for `scene::collections`:
//! - `ViewportWindow` virtualization bounds & scroll-into-view math (10,000 rows)
//! - `ListViewWidget`: theme carrier, column sort, selection/activation, keyboard nav,
//!   group headers, duplicate-key rejection, 10,000-row virtualization
//! - `TreeViewWidget`: flattening, cycle/missing-parent/duplicate rejection,
//!   ArrowRight/ArrowLeft expand/descend/collapse/ascend, collapsing ancestor moves
//!   focus/selection safely, removing selected/focused item clears/re-anchors without
//!   dangling keys, UIA `Expand`/`Collapse` actions
//! - `DataGridWidget`: all 7 `models/data_grid.qnt` scenarios + Ctrl+C TSV copy +
//!   10,000-row virtualization
//! - Live Windows COM `IUIAutomation` test verifying `Tree`/`TreeItem`
//!   (`ExpandCollapsePattern` + `SelectionItemPattern`) and `Grid`/`Row`/`Cell`
//!   (`GridPattern` + `ValuePattern` `IsReadOnly`) on a real `SceneHost` `HWND`.

use std::collections::HashMap;
use std::ptr::{null, null_mut};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};

use host_scene::{Key as SceneKey, Modifiers, NodeId, NodeKind, Scene};
use windows::Win32::Foundation::HWND as WinRsHwnd;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Accessibility::{
    CUIAutomation, ExpandCollapseState_Collapsed, ExpandCollapseState_Expanded, IUIAutomation,
    IUIAutomationElement, IUIAutomationExpandCollapsePattern, IUIAutomationGridPattern,
    IUIAutomationSelectionItemPattern, IUIAutomationValuePattern, TreeScope_Descendants,
    UIA_ControlTypePropertyId, UIA_DataGridControlTypeId, UIA_ExpandCollapsePatternId,
    UIA_GridPatternId, UIA_NamePropertyId, UIA_SelectionItemPatternId, UIA_TreeControlTypeId,
    UIA_TreeItemControlTypeId, UIA_ValuePatternId,
};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, MSG,
    PostMessageW, PostQuitMessage, RegisterClassExW, SW_SHOWNOACTIVATE, ShowWindow,
    TranslateMessage, WM_CLOSE, WM_DESTROY, WM_GETOBJECT, WM_PAINT, WNDCLASSEXW,
    WS_OVERLAPPEDWINDOW,
};
use windows_sys::core::w;

use crate::win32::SCENE_A11Y_ACTION;
use crate::wire::Tree as WireTree;
use crate::wire_builder::Commands;

use super::collections::{
    COLLECTION_ROW_HEIGHT_DIP, CollectionHeightMode, CollectionKind, ColumnAlign, ColumnSort,
    ColumnWidth, DEFAULT_OVERSCAN_ROWS, DataGridPalette, DataGridWidget, GRID_HEADER_HEIGHT_DIP,
    GridCommitError, GridCoord, GridEditError, GridEditorState, GridPasteError, GridSelection,
    LIST_HEADER_HEIGHT_DIP, ListItem, ListViewPalette, ListViewWidget, RowDensity,
    TREE_CHEVRON_SIZE_DIP, TREE_INDENT_DIP, TreeNodeEntry, TreeViewPalette, TreeViewWidget,
    ViewportWindow, collection_synth_id, flatten_visible_tree, is_synth_collection_node,
    parse_dg_columns, parse_lv_columns, parse_tsv_matrix,
};
use super::{SceneHandle, SceneWireEvent, handle_wm_getobject, lookup_host};

fn ctrl_mods() -> Modifiers {
    Modifiers {
        ctrl: true,
        ..Modifiers::default()
    }
}

fn shift_mods() -> Modifiers {
    Modifiers {
        shift: true,
        ..Modifiers::default()
    }
}

fn make_scene_with_owner(owner_wire_key: usize) -> Scene {
    let mut scene = Scene::new();
    let id = NodeId(owner_wire_key as u64);
    scene.create_node(id, NodeKind::Box);
    scene.set_root(Some(id));
    scene
}

// =============================================================================
// 1. Virtualized Viewport Math (`ViewportWindow`)
// =============================================================================

#[test]
fn viewport_window_virtualizes_10000_rows_with_exact_spacers_and_reveal_math() {
    assert_eq!(COLLECTION_ROW_HEIGHT_DIP, 32.0);
    assert_eq!(LIST_HEADER_HEIGHT_DIP, 32.0);
    assert_eq!(GRID_HEADER_HEIGHT_DIP, 36.0);
    assert_eq!(TREE_INDENT_DIP, 16.0);
    assert_eq!(TREE_CHEVRON_SIZE_DIP, 12.0);

    // 10,000 rows, 32 DIP each = 320,000 DIP total, 320 DIP viewport (10 rows), overscan 2.
    let w_top = ViewportWindow::compute(10_000, 32.0, 0.0, 320.0, DEFAULT_OVERSCAN_ROWS);
    assert_eq!(w_top.first_visible, 0);
    assert_eq!(w_top.last_visible, 12);
    assert_eq!(w_top.materialized_count(), 12);
    assert_eq!(w_top.top_spacer_dip, 0.0);
    assert_eq!(w_top.bottom_spacer_dip, 9_988.0 * 32.0);
    assert_eq!(w_top.total_height_dip, 320_000.0);
    assert_eq!(
        w_top.top_spacer_dip + (w_top.materialized_count() as f32) * 32.0 + w_top.bottom_spacer_dip,
        w_top.total_height_dip
    );

    // Mid-list scroll at row 5,000: only 14 rows materialized.
    let w_mid = ViewportWindow::compute(10_000, 32.0, 5_000.0 * 32.0, 320.0, 2);
    assert_eq!(w_mid.visible_range(), 4_998..5_012);
    assert_eq!(w_mid.materialized_count(), 14);
    assert_eq!(w_mid.top_spacer_dip, 4_998.0 * 32.0);
    assert_eq!(w_mid.bottom_spacer_dip, 4_988.0 * 32.0);
    assert_eq!(
        w_mid.top_spacer_dip + (w_mid.materialized_count() as f32) * 32.0 + w_mid.bottom_spacer_dip,
        w_mid.total_height_dip
    );

    // Overscrolling past the end clamps cleanly to `max_scroll_y` (`invViewportBounds`).
    let w_end = ViewportWindow::compute(10_000, 32.0, 999_999.0, 320.0, 2);
    assert_eq!(w_end.clamped_scroll_y, 320_000.0 - 320.0);
    assert_eq!(w_end.visible_range(), 9_988..10_000);
    assert_eq!(w_end.bottom_spacer_dip, 0.0);

    // Empty collection produces zero range and zero spacers.
    let w_empty = ViewportWindow::compute(0, 32.0, 100.0, 320.0, 2);
    assert_eq!(w_empty.visible_range(), 0..0);
    assert_eq!(w_empty.total_height_dip, 0.0);
    assert_eq!(w_empty.clamped_scroll_y, 0.0);

    // `scroll_offset_to_reveal`: already visible -> unchanged; below -> scrolls down; above -> scrolls up.
    assert_eq!(
        ViewportWindow::scroll_offset_to_reveal(5, 10_000, 32.0, 0.0, 320.0),
        0.0
    );
    assert_eq!(
        ViewportWindow::scroll_offset_to_reveal(15, 10_000, 32.0, 0.0, 320.0),
        16.0 * 32.0 - 320.0
    );
    assert_eq!(
        ViewportWindow::scroll_offset_to_reveal(2, 10_000, 32.0, 500.0, 320.0),
        2.0 * 32.0
    );
    assert_eq!(
        ViewportWindow::scroll_offset_to_reveal(0, 0, 32.0, 10.0, 320.0),
        0.0
    );

    // Helper parsers & synthetic id discrimination.
    assert_eq!(
        CollectionKind::from_spec_kind(Some("list-view")),
        Some(CollectionKind::ListView)
    );
    assert_eq!(
        CollectionKind::from_spec_kind(Some("tree-view")),
        Some(CollectionKind::TreeView)
    );
    assert_eq!(
        CollectionKind::from_spec_kind(Some("data-grid")),
        Some(CollectionKind::DataGrid)
    );
    assert_eq!(CollectionKind::from_spec_kind(Some("other")), None);
    assert_eq!(
        CollectionHeightMode::parse(Some("fill")),
        CollectionHeightMode::Fill
    );
    assert_eq!(
        CollectionHeightMode::parse(Some("fixed:240")),
        CollectionHeightMode::Fixed(240)
    );
    assert_eq!(
        CollectionHeightMode::parse(None),
        CollectionHeightMode::AutoRows
    );
    assert_eq!(RowDensity::parse(Some("compact")).row_height_dip(), 24.0);
    assert_eq!(
        RowDensity::parse(Some("comfortable")).row_height_dip(),
        40.0
    );
    assert_eq!(ColumnWidth::parse("auto"), ColumnWidth::Auto);
    assert_eq!(ColumnWidth::parse("fill"), ColumnWidth::Fill);
    assert_eq!(ColumnWidth::parse("fill:3"), ColumnWidth::Weighted(3));
    assert_eq!(ColumnWidth::parse("96"), ColumnWidth::Fixed(96));
    assert_eq!(ColumnAlign::parse("center").as_text_align(), "center");
    assert_eq!(ColumnAlign::parse("end").as_text_align(), "end");
    let synth = collection_synth_id(42, 7);
    assert!(is_synth_collection_node(synth));
    assert!(!is_synth_collection_node(NodeId(42)));
}

// =============================================================================
// 2. ListViewWidget
// =============================================================================

#[test]
fn list_view_sorts_selects_activates_navigates_and_rejects_duplicate_keys() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(1, "a11y-name", Some("Invoices"))
        .attr(
            1,
            "lv-columns",
            Some("name,fill,80,start,proportional,Name%2C Inc.;amount,96,60,end,tabular,Amount"),
        )
        .attr(1, "lv-sort", Some("+amount"))
        .attr(1, "spec-selected", Some("r1"))
        .attr(1, "visible-rows", Some("4"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("collection-theme"))
        .attr(2, "lv-bg", Some("#1E1E1EFF"))
        .attr(2, "lv-pill-color", Some("#60CDFFFF"))
        .attr(2, "lv-text", Some("#FFFFFFFF"))
        .element(3, 1, 0, "ui-list-group")
        .attr(3, "list-key", Some("g1"))
        .attr(3, "label", Some("Q1"))
        .element(10, 1, 0, "ui-list-row")
        .attr(10, "list-key", Some("r1"))
        .element(11, 10, 0, "ui-list-cell")
        .attr(11, "list-key", Some("name"))
        .text(12, 11, 0, "Alpha")
        .element(13, 10, 0, "ui-list-cell")
        .attr(13, "list-key", Some("amount"))
        .text(14, 13, 0, "$100")
        .element(20, 1, 0, "ui-list-row")
        .attr(20, "list-key", Some("r2"))
        .element(21, 20, 0, "ui-list-cell")
        .attr(21, "list-key", Some("name"))
        .text(22, 21, 0, "Beta")
        .element(23, 20, 0, "ui-list-cell")
        .attr(23, "list-key", Some("amount"))
        .text(24, 23, 0, "$250")
        .element(30, 1, 0, "ui-list-row")
        .attr(30, "list-key", Some("r3"))
        .element(31, 30, 0, "ui-list-cell")
        .attr(31, "list-key", Some("name"))
        .text(32, 31, 0, "Gamma")
        .element(33, 30, 0, "ui-list-cell")
        .attr(33, "list-key", Some("amount"))
        .text(34, 33, 0, "$400");
    c.apply(&mut tree).unwrap();

    let owner_key = tree.key(1).unwrap();
    let mut scene = make_scene_with_owner(owner_key);
    let mut targets = HashMap::new();
    let mut lv = ListViewWidget::new(
        owner_key,
        ListViewPalette::from_wire(tree.node(owner_key), None),
    );
    lv.sync_from_wire(&tree, &mut scene, &mut targets)
        .expect("sync list-view");

    // Live `collection-theme` overrides root fallback.
    assert_eq!(lv.palette.bg, "#1E1E1EFF");
    assert_eq!(lv.palette.pill, "#60CDFFFF");
    // Escaped heading unescaped cleanly.
    assert_eq!(lv.columns[0].heading, "Name, Inc.");
    assert_eq!(lv.columns[1].heading, "Amount");
    assert_eq!(lv.sort, ColumnSort::Ascending("amount".to_owned()));
    assert_eq!(lv.sort.chevron_glyph_for("amount"), "\u{E70E}");
    assert_eq!(lv.data_row_count(), 3);
    assert!(matches!(lv.items[0], ListItem::Group { .. }));

    // Column header click emits `"sort"` with column key.
    assert_eq!(
        lv.handle_header_click(1),
        Some(SceneWireEvent {
            node: owner_key,
            event: "sort",
            payload: "amount".to_owned(),
        })
    );

    // Row click emits `"select"`, double-click emits `"activate"`.
    let sel_ev = lv.handle_row_click(2, &mut scene, &mut targets);
    assert_eq!(
        sel_ev,
        Some(SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "r2".to_owned(),
        })
    );
    assert_eq!(
        lv.handle_row_double_click(2),
        Some(SceneWireEvent {
            node: owner_key,
            event: "activate",
            payload: "r2".to_owned(),
        })
    );

    // Keyboard navigation skips group header and emits `"select"` / `"activate"`.
    let down = lv.handle_key_down(
        &SceneKey::ArrowDown,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(down[0].event, "select");
    assert_eq!(down[0].payload, "r3");

    let home = lv.handle_key_down(
        &SceneKey::Home,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(home[0].payload, "r1");

    let end = lv.handle_key_down(
        &SceneKey::End,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(end[0].payload, "r3");

    let enter = lv.handle_key_down(
        &SceneKey::Enter,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(enter[0].event, "activate");
    assert_eq!(enter[0].payload, "r3");

    // Duplicate row key rejection.
    let mut dup_tree = WireTree::new();
    let mut dc = Commands::new();
    dc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .element(2, 1, 0, "ui-list-row")
        .attr(2, "list-key", Some("same"))
        .element(3, 1, 0, "ui-list-row")
        .attr(3, "list-key", Some("same"));
    dc.apply(&mut dup_tree).unwrap();
    let dup_key = dup_tree.key(1).unwrap();
    let mut dup_scene = make_scene_with_owner(dup_key);
    let mut dup_targets = HashMap::new();
    let mut dup_lv = ListViewWidget::new(
        dup_key,
        ListViewPalette::from_wire(dup_tree.node(dup_key), None),
    );
    let err = dup_lv
        .sync_from_wire(&dup_tree, &mut dup_scene, &mut dup_targets)
        .unwrap_err();
    assert!(err.contains("duplicate"), "unexpected error: {err}");

    // Column parser validation.
    assert!(
        parse_lv_columns("a,fill,20,start,proportional,A;a,fill,20,start,proportional,B").is_err()
    );

    lv.remove_from_scene(&mut scene, &mut targets);
    assert!(targets.is_empty());
}

#[test]
fn list_view_virtualizes_10000_rows_to_bounded_scene_nodes() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(1, "a11y-name", Some("Big List"))
        .attr(1, "lv-columns", Some("k,fill,60,start,proportional,Item"))
        .attr(1, "visible-rows", Some("10"));
    for i in 0..10_000u32 {
        let row_id = 10 + i * 2;
        c.element(row_id, 1, 0, "ui-list-row")
            .attr(row_id, "list-key", Some(&format!("r{i}")))
            .attr(row_id, "label", Some(&format!("Row {i}")));
    }
    c.apply(&mut tree).unwrap();

    let owner_key = tree.key(1).unwrap();
    let mut scene = make_scene_with_owner(owner_key);
    let mut targets = HashMap::new();
    let mut lv = ListViewWidget::new(
        owner_key,
        ListViewPalette::from_wire(tree.node(owner_key), None),
    );
    lv.sync_from_wire(&tree, &mut scene, &mut targets)
        .expect("sync 10k list-view");

    assert_eq!(lv.data_row_count(), 10_000);
    assert!(
        lv.viewport_window().materialized_count() <= 16,
        "expected <= 16 materialized rows, got {}",
        lv.viewport_window().materialized_count()
    );
    assert!(
        scene.node_count() < 120,
        "10,000-row virtualized list must stay O(viewport) in Scene nodes, got {}",
        scene.node_count()
    );

    // Scroll to row 5,000 and verify previous row nodes were reclaimed cleanly.
    lv.set_viewport(5_000.0 * 32.0, 320.0, &mut scene, &mut targets);
    assert_eq!(lv.viewport_window().visible_range(), 4_998..5_012);
    assert!(
        scene.node_count() < 120,
        "scrolled 10,000-row list leaked scene nodes: {}",
        scene.node_count()
    );
}

// =============================================================================
// 3. TreeViewWidget (`models/scene_collections.qnt` invariants)
// =============================================================================

fn build_tree_wire(
    docs_expanded: bool,
    include_child_a: bool,
    selected: &str,
) -> (WireTree, usize) {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("tree-view"))
        .attr(1, "a11y-name", Some("Files"))
        .attr(1, "spec-selected", Some(selected))
        .attr(1, "visible-rows", Some("6"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("collection-theme"))
        .attr(2, "tv-pill-color", Some("#0078D4FF"))
        .element(10, 1, 0, "ui-tree-node")
        .attr(10, "key", Some("docs"))
        .attr(10, "label", Some("Documents"))
        .attr(10, "parent", Some(""))
        .attr(
            10,
            "expanded",
            Some(if docs_expanded { "true" } else { "false" }),
        );
    if include_child_a {
        c.element(11, 1, 0, "ui-tree-node")
            .attr(11, "key", Some("a"))
            .attr(11, "label", Some("Report.docx"))
            .attr(11, "parent", Some("1docs"))
            .attr(11, "expanded", Some("false"));
    }
    c.element(12, 1, 0, "ui-tree-node")
        .attr(12, "key", Some("disabled_child"))
        .attr(12, "label", Some("Locked"))
        .attr(12, "parent", Some("1docs"))
        .attr(12, "enabled", Some("false"))
        .element(13, 1, 0, "ui-tree-node")
        .attr(13, "key", Some("music"))
        .attr(13, "label", Some("Music"))
        .attr(13, "parent", Some(""))
        .attr(13, "expanded", Some("false"));
    c.apply(&mut tree).unwrap();
    let owner = tree.key(1).unwrap();
    (tree, owner)
}

#[test]
fn tree_view_flattening_rejects_cycles_orphans_duplicates_and_empty_keys() {
    // Empty key
    assert!(
        flatten_visible_tree(&[TreeNodeEntry {
            key: String::new(),
            label: "Bad".into(),
            parent: None,
            expanded: false,
            icon: String::new(),
            enabled: true,
        }])
        .is_err()
    );
    // Duplicate key
    assert!(
        flatten_visible_tree(&[
            TreeNodeEntry {
                key: "a".into(),
                label: "A".into(),
                parent: None,
                expanded: false,
                icon: String::new(),
                enabled: true,
            },
            TreeNodeEntry {
                key: "a".into(),
                label: "A2".into(),
                parent: None,
                expanded: false,
                icon: String::new(),
                enabled: true,
            },
        ])
        .is_err()
    );
    // Missing parent
    assert!(
        flatten_visible_tree(&[TreeNodeEntry {
            key: "child".into(),
            label: "Orphan".into(),
            parent: Some("ghost".into()),
            expanded: false,
            icon: String::new(),
            enabled: true,
        }])
        .is_err()
    );
    // Cycle (a -> b -> a)
    let cycle_err = flatten_visible_tree(&[
        TreeNodeEntry {
            key: "a".into(),
            label: "A".into(),
            parent: Some("b".into()),
            expanded: true,
            icon: String::new(),
            enabled: true,
        },
        TreeNodeEntry {
            key: "b".into(),
            label: "B".into(),
            parent: Some("a".into()),
            expanded: true,
            icon: String::new(),
            enabled: true,
        },
    ])
    .unwrap_err();
    assert!(cycle_err.contains("cycle"), "unexpected error: {cycle_err}");
}

#[test]
fn tree_view_enforces_scene_collections_qnt_navigation_collapse_remove_and_uia() {
    let (tree_collapsed, owner_key) = build_tree_wire(false, true, "docs");
    let mut scene = make_scene_with_owner(owner_key);
    let mut targets = HashMap::new();
    let mut tv = TreeViewWidget::new(
        owner_key,
        TreeViewPalette::from_wire(tree_collapsed.node(owner_key), None),
    );
    tv.sync_from_wire(&tree_collapsed, &mut scene, &mut targets)
        .expect("sync collapsed tree");

    assert_eq!(tv.palette.pill, "#0078D4FF");
    let visible_keys: Vec<&str> = tv.visible_rows.iter().map(|r| r.key.as_str()).collect();
    assert_eq!(visible_keys, vec!["docs", "music"]);
    assert_eq!(tv.visible_rows[0].chevron_glyph(), "\u{E76C}");
    assert_eq!(tv.visible_rows[1].chevron_glyph(), "");

    // ArrowRight on collapsed branch emits `"toggle"` with `"1docs"`, focus stays on `"docs"`.
    let right1 = tv.handle_key_down(
        &SceneKey::ArrowRight,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(
        right1,
        vec![SceneWireEvent {
            node: owner_key,
            event: "toggle",
            payload: "1docs".to_owned(),
        }]
    );
    assert_eq!(tv.focused_key.as_deref(), Some("docs"));

    // ArrowRight on now-expanded branch descends to first enabled child `"a"`.
    let right2 = tv.handle_key_down(
        &SceneKey::ArrowRight,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(
        right2,
        vec![SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "a".to_owned(),
        }]
    );
    assert_eq!(tv.focused_key.as_deref(), Some("a"));
    assert_eq!(tv.selected_key, "a");

    // ArrowDown skips disabled child `"disabled_child"` and lands on `"music"` (`isFocusable`).
    let down = tv.handle_key_down(
        &SceneKey::ArrowDown,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(down[0].payload, "music");

    // Navigate back to `"a"`, then collapse ancestor `"docs"` via chevron click ->
    // `invCollapseHidesFocusSafely`: focus & selection move cleanly to `"docs"`!
    let _ = tv.handle_row_click(1, &mut scene, &mut targets);
    assert_eq!(tv.focused_key.as_deref(), Some("a"));
    assert_eq!(tv.selected_key, "a");
    let collapse_evs = tv.handle_chevron_click(0, &mut scene, &mut targets);
    assert_eq!(
        collapse_evs,
        vec![
            SceneWireEvent {
                node: owner_key,
                event: "toggle",
                payload: "0docs".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "select",
                payload: "docs".to_owned(),
            },
        ]
    );
    assert_eq!(tv.focused_key.as_deref(), Some("docs"));
    assert_eq!(tv.selected_key, "docs");

    // UIA `Expand` emits `"1docs"`, UIA `Collapse` emits `"0docs"`.
    let uia_expand = tv.handle_a11y_expand_collapse(0, true, &mut scene, &mut targets);
    assert_eq!(
        uia_expand,
        vec![SceneWireEvent {
            node: owner_key,
            event: "toggle",
            payload: "1docs".to_owned(),
        }]
    );
    // Focus child `"a"`, then ArrowLeft ascends to parent `"docs"`, then ArrowLeft collapses `"docs"`.
    let _ = tv.handle_row_click(1, &mut scene, &mut targets);
    let left_ascend = tv.handle_key_down(
        &SceneKey::ArrowLeft,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(left_ascend[0].event, "select");
    assert_eq!(left_ascend[0].payload, "docs");

    let left_collapse = tv.handle_key_down(
        &SceneKey::ArrowLeft,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(left_collapse[0].event, "toggle");
    assert_eq!(left_collapse[0].payload, "0docs");

    // Removing the selected & focused child `"a"` clears selection and re-anchors focus cleanly.
    let (tree_expanded_a, _) = build_tree_wire(true, true, "a");
    tv.sync_from_wire(&tree_expanded_a, &mut scene, &mut targets)
        .unwrap();
    let _ = tv.handle_row_click(1, &mut scene, &mut targets);
    assert_eq!(tv.selected_key, "a");
    assert_eq!(tv.focused_key.as_deref(), Some("a"));

    let (tree_removed_a, _) = build_tree_wire(true, false, "");
    tv.sync_from_wire(&tree_removed_a, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(
        tv.selected_key, "",
        "removing selected item must clear selection (no dangling key)"
    );
    assert_eq!(
        tv.focused_key.as_deref(),
        Some("music"),
        "removing focused item must re-anchor focus to next enabled visible item"
    );

    // Viewport setter & cleanup.
    tv.set_viewport(0.0, 192.0, &mut scene, &mut targets);
    assert_eq!(tv.viewport_window().first_visible, 0);
    tv.remove_from_scene(&mut scene, &mut targets);
    assert!(targets.is_empty());
}

// =============================================================================
// 4. DataGridWidget (all 7 `models/data_grid.qnt` scenarios + TSV copy + 10k rows)
// =============================================================================

struct GridRowSpec<'a> {
    key: &'a str,
    cells: [(&'a str, bool, &'a str); 3],
}

fn build_grid_wire(enabled: bool, rows: &[GridRowSpec<'_>]) -> (WireTree, usize) {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "a11y-name", Some("Inventory"))
        .attr(1, "enabled", Some(if enabled { "true" } else { "false" }))
        .attr(
            1,
            "dg-columns",
            Some("id\u{001F}80\u{001F}start\u{001F}fixed\u{001E}qty\u{001F}100\u{001F}end\u{001F}sortable\u{001E}note\u{001F}fill\u{001F}start\u{001F}fixed"),
        )
        .attr(1, "dg-sort", Some("-qty"))
        .attr(1, "visible-rows", Some("4"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("grid-theme"))
        .attr(2, "dg-invalid-border", Some("#C42B1CFF"))
        .attr(2, "dg-invalid-bg", Some("#FDE7E9FF"))
        .attr(2, "dg-editor-accent", Some("#005FB8FF"));

    let mut next_id = 100u32;
    for row in rows {
        let rid = next_id;
        next_id += 1;
        c.element(rid, 1, 0, "ui-grid-row")
            .attr(rid, "list-key", Some(row.key));
        for (col_key, &(val, editable, fb)) in ["id", "qty", "note"].iter().zip(row.cells.iter()) {
            let cid = next_id;
            next_id += 1;
            c.element(cid, rid, 0, "ui-grid-cell")
                .attr(cid, "list-key", Some(col_key))
                .attr(cid, "value", Some(val))
                .attr(
                    cid,
                    "editable",
                    Some(if editable { "true" } else { "false" }),
                )
                .attr(cid, "feedback", Some(fb));
        }
    }
    c.apply(&mut tree).unwrap();
    let owner = tree.key(1).unwrap();
    (tree, owner)
}

fn default_two_rows<'a>() -> Vec<GridRowSpec<'a>> {
    vec![
        GridRowSpec {
            key: "r1",
            cells: [("a", false, ""), ("a", true, ""), ("a", true, "")],
        },
        GridRowSpec {
            key: "r2",
            cells: [("a", false, ""), ("a", true, ""), ("a", true, "")],
        },
    ]
}

#[test]
fn data_grid_qnt_scenario_1_2_commit_accept_validation_reject_and_cancel() {
    let (tree0, owner) = build_grid_wire(true, &default_two_rows());
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree0.node(owner), None));
    grid.sync_from_wire(&tree0, &mut scene, &mut targets)
        .expect("sync grid");

    assert_eq!(grid.palette.invalid_border, "#C42B1CFF");
    assert_eq!(grid.sort, ColumnSort::Descending("qty".to_owned()));
    assert_eq!(grid.sort.chevron_glyph_for("qty"), "\u{E70D}");
    assert_eq!(
        grid.handle_header_click(1),
        Some(SceneWireEvent {
            node: owner,
            event: "sort",
            payload: "qty".to_owned(),
        })
    );
    assert_eq!(grid.handle_header_click(0), None); // non-sortable column

    // Initial selection starts on `(r1, 0)` (read-only); F2 is refused.
    assert_eq!(
        grid.begin_edit(None, &mut scene, &mut targets),
        Err(GridEditError::ReadOnlyTarget)
    );

    // Scenario 1 (`editCommitAcceptTest`): ArrowRight to `(r1, 1)`, F2 open, type "b", Enter commit.
    let nav_ev = grid.handle_key_down(
        &SceneKey::ArrowRight,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(nav_ev[0].event, "select");
    assert_eq!(nav_ev[0].payload, "r1\x001\x00r1\x001");

    grid.handle_key_down(
        &SceneKey::Named("F2".to_owned()),
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(
        grid.editor,
        GridEditorState::Open {
            coord: GridCoord::new("r1", 1),
            editor_row: 0,
            draft: "a".to_owned(),
            original: "a".to_owned(),
        }
    );
    // Inline `prim-text-edit` is materialized in the scene and focused!
    assert_eq!(
        scene.node(grid.inline_editor_node_id()).map(|n| n.kind),
        Some(NodeKind::TextEdit)
    );
    assert!(grid.update_editor_draft("b", &mut scene));
    // Committed value unchanged until commit & sync.
    assert_eq!(grid.cell_at(&GridCoord::new("r1", 1)).unwrap().value, "a");

    let commit_evs = grid.handle_key_down(
        &SceneKey::Enter,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(
        commit_evs,
        vec![SceneWireEvent {
            node: owner,
            event: "edit",
            payload: "r1\x001\x00b".to_owned(),
        }]
    );
    assert_eq!(grid.editor, GridEditorState::Closed);

    // Scenario 2 (`editValidationRejectAndCancelTest`): invalid feedback renders red border/bg,
    // and Escape cancels a later draft cleanly.
    let (tree_invalid, _) = build_grid_wire(
        true,
        &[
            GridRowSpec {
                key: "r1",
                cells: [
                    ("a", false, ""),
                    ("a", true, "Must be numeric"),
                    ("a", true, ""),
                ],
            },
            GridRowSpec {
                key: "r2",
                cells: [("a", false, ""), ("a", true, ""), ("a", true, "")],
            },
        ],
    );
    grid.sync_from_wire(&tree_invalid, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(
        grid.cell_at(&GridCoord::new("r1", 1)).unwrap().feedback,
        "Must be numeric"
    );

    // Double-click opens editor on `(r1, 1)`, draft "c", Escape cancels without emitting `"edit"`.
    let _ = grid
        .handle_cell_double_click(0, 1, &mut scene, &mut targets)
        .expect("double-click editable cell");
    assert!(grid.update_editor_draft("c", &mut scene));
    let cancel_evs = grid.handle_key_down(
        &SceneKey::Escape,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert!(cancel_evs.is_empty());
    assert_eq!(grid.editor, GridEditorState::Closed);
    assert_eq!(grid.cell_at(&GridCoord::new("r1", 1)).unwrap().value, "a");
    assert_eq!(
        grid.commit_edit(&mut scene, &mut targets),
        Err(GridCommitError::NoEditor)
    );
}

#[test]
fn data_grid_qnt_scenario_3_4_5_reorder_sync_mutations_and_disable_clear() {
    let three_rows = [
        GridRowSpec {
            key: "r1",
            cells: [("1", false, ""), ("a", true, ""), ("a", true, "")],
        },
        GridRowSpec {
            key: "r2",
            cells: [("2", false, ""), ("a", true, ""), ("a", true, "")],
        },
        GridRowSpec {
            key: "r3",
            cells: [("3", false, ""), ("a", true, ""), ("a", true, "")],
        },
    ];
    let (tree3, owner) = build_grid_wire(true, &three_rows);
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree3.node(owner), None));
    grid.sync_from_wire(&tree3, &mut scene, &mut targets)
        .unwrap();

    // Scenario 3 (`rowReorderPreservesEditorIdentityTest`):
    // Open editor on `(r1, 1)` at row 0, type "c", then reorder to `[r3, r2, r1]`.
    let _ = grid.handle_cell_click(0, 1, &mut scene, &mut targets);
    grid.begin_edit(None, &mut scene, &mut targets).unwrap();
    grid.update_editor_draft("c", &mut scene);

    let reversed_rows = [
        GridRowSpec {
            key: "r3",
            cells: [("3", false, ""), ("a", true, ""), ("a", true, "")],
        },
        GridRowSpec {
            key: "r2",
            cells: [("2", false, ""), ("a", true, ""), ("a", true, "")],
        },
        GridRowSpec {
            key: "r1",
            cells: [("1", false, ""), ("a", true, ""), ("a", true, "")],
        },
    ];
    let (tree_rev, _) = build_grid_wire(true, &reversed_rows);
    grid.sync_from_wire(&tree_rev, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(
        grid.editor,
        GridEditorState::Open {
            coord: GridCoord::new("r1", 1),
            editor_row: 2,
            draft: "c".to_owned(),
            original: "a".to_owned(),
        }
    );
    let commit = grid.commit_edit(&mut scene, &mut targets).unwrap();
    assert_eq!(commit.payload, "r1\x001\x00c");

    // Scenario 4 (`syncMutationsCloseOpenEditorTest`):
    // 4a. Removing the edited row closes the editor.
    let _ = grid.handle_cell_click(1, 1, &mut scene, &mut targets); // r2
    grid.begin_edit(None, &mut scene, &mut targets).unwrap();
    let (tree_no_r2, _) = build_grid_wire(
        true,
        &[reversed_rows[0].clone_spec(), reversed_rows[2].clone_spec()],
    );
    grid.sync_from_wire(&tree_no_r2, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(grid.editor, GridEditorState::Closed);

    // 4b. External committed value change closes editor on that cell.
    let _ = grid.handle_cell_click(1, 1, &mut scene, &mut targets); // r1
    grid.begin_edit(None, &mut scene, &mut targets).unwrap();
    let (tree_val_changed, _) = build_grid_wire(
        true,
        &[
            reversed_rows[0].clone_spec(),
            GridRowSpec {
                key: "r1",
                cells: [("1", false, ""), ("b", true, ""), ("a", true, "")],
            },
        ],
    );
    grid.sync_from_wire(&tree_val_changed, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(grid.editor, GridEditorState::Closed);

    // 4c. Turning edited cell read-only closes editor.
    grid.begin_edit(None, &mut scene, &mut targets).unwrap();
    let (tree_ro, _) = build_grid_wire(
        true,
        &[
            reversed_rows[0].clone_spec(),
            GridRowSpec {
                key: "r1",
                cells: [("1", false, ""), ("b", false, ""), ("a", true, "")],
            },
        ],
    );
    grid.sync_from_wire(&tree_ro, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(grid.editor, GridEditorState::Closed);

    // Scenario 5 (`disableGridAndClearRowsTest`):
    // Disabling grid closes editor & refuses edits; clearing all rows clears selection.
    let _ = grid.handle_cell_click(0, 1, &mut scene, &mut targets);
    grid.begin_edit(None, &mut scene, &mut targets).unwrap();
    let (tree_disabled, _) = build_grid_wire(false, &default_two_rows());
    grid.sync_from_wire(&tree_disabled, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(grid.editor, GridEditorState::Closed);
    assert_eq!(
        grid.begin_edit(None, &mut scene, &mut targets),
        Err(GridEditError::GridDisabled)
    );
    let (tree_empty, _) = build_grid_wire(false, &[]);
    grid.sync_from_wire(&tree_empty, &mut scene, &mut targets)
        .unwrap();
    assert_eq!(grid.selection, GridSelection::NoCell);
    assert_eq!(grid.editor, GridEditorState::Closed);
}

impl GridRowSpec<'_> {
    fn clone_spec(&self) -> Self {
        Self {
            key: self.key,
            cells: self.cells,
        }
    }
}

#[test]
fn data_grid_qnt_scenario_6_7_rectangular_paste_copy_and_keyboard_wrapping() {
    let (tree, owner) = build_grid_wire(true, &default_two_rows());
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree.node(owner), None));
    grid.sync_from_wire(&tree, &mut scene, &mut targets)
        .unwrap();

    // Scenario 6 (`rectangularPasteValidAndRejectTest`):
    // Single-cell selection at `(r1, 1)` + 2x2 clipboard -> atomic accept (4 writes).
    let _ = grid.handle_cell_click(0, 1, &mut scene, &mut targets);
    let (plan, paste_ev) = grid
        .handle_paste("b\tb\r\nb\tb\r\n")
        .expect("2x2 paste on editable cols 1..2");
    assert_eq!((plan.top, plan.left, plan.height, plan.width), (0, 1, 2, 2));
    assert_eq!(plan.writes.len(), 4);
    assert_eq!(paste_ev.event, "paste");
    assert_eq!(paste_ev.payload, "r1\x001\x00r1\x001\x00b\tb\r\nb\tb\r\n");

    // Multi-cell 2x2 selection via Shift+ArrowDown + Shift+ArrowRight -> copy TSV & mismatch reject.
    let _ = grid.handle_key_down(&SceneKey::ArrowDown, shift_mods(), &mut scene, &mut targets);
    let _ = grid.handle_key_down(
        &SceneKey::ArrowRight,
        shift_mods(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(grid.copy_selection_tsv().as_deref(), Some("a\ta\r\na\ta"));
    assert_eq!(
        grid.handle_paste("c\tc"),
        Err(GridPasteError::SelectionMismatch)
    );
    assert!(grid.handle_paste("c\tc\nc\tc").is_ok());

    // Single-cell selection on read-only col 0 -> atomic `ReadOnlyTarget` reject (zero mutation).
    let _ = grid.handle_cell_click(0, 0, &mut scene, &mut targets);
    assert_eq!(
        grid.handle_paste("c\tc"),
        Err(GridPasteError::ReadOnlyTarget)
    );

    // Single-cell selection at bottom-right `(r2, 2)` + 2x2 -> `OutOfBounds`.
    let _ = grid.handle_cell_click(1, 2, &mut scene, &mut targets);
    assert_eq!(
        grid.handle_paste("c\tc\nc\tc"),
        Err(GridPasteError::OutOfBounds)
    );
    assert_eq!(parse_tsv_matrix(""), Err(GridPasteError::EmptyClipboard));
    assert_eq!(
        parse_tsv_matrix("a\tb\nc"),
        Err(GridPasteError::NotRectangular)
    );
    assert!(
        parse_dg_columns(
            "k\u{001F}auto\u{001F}start\u{001F}fixed\u{001E}k\u{001F}auto\u{001F}start\u{001F}fixed"
        )
        .is_err()
    );

    // Scenario 7 (`queuedPasteBlockedByOpenEditorTest`): open editor blocks paste atomically.
    let _ = grid.handle_cell_click(0, 1, &mut scene, &mut targets);
    grid.begin_edit(None, &mut scene, &mut targets).unwrap();
    grid.update_editor_draft("b", &mut scene);
    assert_eq!(grid.handle_paste("c\tc"), Err(GridPasteError::EditorOpen));
    assert_eq!(
        grid.editor,
        GridEditorState::Open {
            coord: GridCoord::new("r1", 1),
            editor_row: 0,
            draft: "b".to_owned(),
            original: "a".to_owned(),
        }
    );

    // Tab while editing commits & moves to next editable cell `(r1, 2)`.
    let tab_evs = grid.handle_key_down(
        &SceneKey::Tab,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(tab_evs.len(), 2);
    assert_eq!(tab_evs[0].event, "edit");
    assert_eq!(tab_evs[0].payload, "r1\x001\x00b");
    assert_eq!(tab_evs[1].event, "select");
    assert_eq!(tab_evs[1].payload, "r1\x002\x00r1\x002");

    // Tab wraps across rows (`(r1, 2)` -> `(r2, 0)`), Shift+Tab wraps back, Ctrl+Home / Ctrl+End.
    let wrap_fwd = grid.handle_key_down(
        &SceneKey::Tab,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(wrap_fwd[0].payload, "r2\x000\x00r2\x000");
    let wrap_back = grid.handle_key_down(&SceneKey::Tab, shift_mods(), &mut scene, &mut targets);
    assert_eq!(wrap_back[0].payload, "r1\x002\x00r1\x002");
    let home = grid.handle_key_down(
        &SceneKey::Home,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(home[0].payload, "r1\x000\x00r1\x000");
    let ctrl_end = grid.handle_key_down(&SceneKey::End, ctrl_mods(), &mut scene, &mut targets);
    assert_eq!(ctrl_end[0].payload, "r2\x002\x00r2\x002");
    let ctrl_home = grid.handle_key_down(&SceneKey::Home, ctrl_mods(), &mut scene, &mut targets);
    assert_eq!(ctrl_home[0].payload, "r1\x000\x00r1\x000");

    grid.set_viewport(0.0, 128.0, &mut scene, &mut targets);
    grid.remove_from_scene(&mut scene, &mut targets);
    assert!(targets.is_empty());
}

#[test]
fn data_grid_virtualizes_10000_rows_to_bounded_scene_nodes() {
    let mut wt = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "a11y-name", Some("Big Grid"))
        .attr(
            1,
            "dg-columns",
            Some("id\u{001F}80\u{001F}start\u{001F}fixed\u{001E}val\u{001F}fill\u{001F}end\u{001F}sortable"),
        )
        .attr(1, "visible-rows", Some("10"));
    for i in 0..10_000u32 {
        let rid = 10 + i * 3;
        c.element(rid, 1, 0, "ui-grid-row")
            .attr(rid, "list-key", Some(&format!("g{i}")))
            .element(rid + 1, rid, 0, "ui-grid-cell")
            .attr(rid + 1, "list-key", Some("id"))
            .attr(rid + 1, "value", Some(&format!("{i}")))
            .attr(rid + 1, "editable", Some("false"))
            .element(rid + 2, rid, 0, "ui-grid-cell")
            .attr(rid + 2, "list-key", Some("val"))
            .attr(rid + 2, "value", Some("0"))
            .attr(rid + 2, "editable", Some("true"));
    }
    c.apply(&mut wt).unwrap();
    let owner = wt.key(1).unwrap();
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(wt.node(owner), None));
    grid.sync_from_wire(&wt, &mut scene, &mut targets)
        .expect("sync 10k data-grid");

    assert_eq!(grid.rows.len(), 10_000);
    assert!(grid.viewport_window().materialized_count() <= 16);
    assert!(
        scene.node_count() < 150,
        "10,000-row virtualized DataGrid must stay O(viewport) in Scene nodes, got {}",
        scene.node_count()
    );
    grid.set_viewport(7_500.0 * 32.0, 320.0, &mut scene, &mut targets);
    assert_eq!(grid.viewport_window().visible_range(), 7_498..7_512);
    assert!(scene.node_count() < 150);
}

// =============================================================================
// 5. Live Windows COM `IUIAutomation` Verification (Tree/TreeItem + Grid/Row/Cell)
// =============================================================================

const COLLECTIONS_UIA_CLASS: windows_sys::core::PCWSTR = w!("RocCollectionsUiaTestWindow");

struct CollectionsUiaState {
    events: Arc<Mutex<Vec<SceneWireEvent>>>,
}

thread_local! {
    static COLLECTIONS_UIA_STATE: std::cell::RefCell<Option<CollectionsUiaState>> =
        const { std::cell::RefCell::new(None) };
}

unsafe extern "system" fn collections_uia_wndproc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if message == WM_GETOBJECT
        && let Some(deferred) = handle_wm_getobject(hwnd, wparam, lparam)
    {
        return deferred.into_lresult();
    }
    if message == WM_PAINT
        && let Some(host) = lookup_host(hwnd)
        && let Ok(mut h) = host.try_borrow_mut()
    {
        let _ = h.handle_wm_paint();
        return 0;
    }
    if message == SCENE_A11Y_ACTION {
        let (a11y_events, wire_events) = match lookup_host(hwnd) {
            Some(host) => match host.try_borrow_mut() {
                Ok(mut h) => {
                    let (_, a11y) = h.handle_message(message, wparam, lparam);
                    let wire = h.drain_wire_events();
                    (a11y, wire)
                }
                Err(_) => (None, Vec::new()),
            },
            None => (None, Vec::new()),
        };
        if let Some(ev) = a11y_events {
            ev.raise();
        }
        if !wire_events.is_empty() {
            COLLECTIONS_UIA_STATE.with(|s| {
                if let Some(st) = s.borrow().as_ref()
                    && let Ok(mut log) = st.events.lock()
                {
                    log.extend(wire_events);
                }
            });
        }
        return 0;
    }
    if message == WM_CLOSE {
        // SAFETY: `hwnd` is owned by this UI thread.
        unsafe {
            DestroyWindow(hwnd);
        }
        return 0;
    }
    if message == WM_DESTROY {
        // SAFETY: Exits this UI thread's message loop.
        unsafe {
            PostQuitMessage(0);
        }
        return 0;
    }
    // SAFETY: Standard Win32 default window procedure.
    unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
}

fn find_uia_by_name(
    uia: &IUIAutomation,
    root: &IUIAutomationElement,
    name: &str,
) -> IUIAutomationElement {
    let val = VARIANT::from(name);
    // SAFETY: Standard COM UIA property condition lookup on a live element.
    unsafe {
        let cond = uia
            .CreatePropertyCondition(UIA_NamePropertyId, &val)
            .expect("CreatePropertyCondition");
        root.FindFirst(TreeScope_Descendants, &cond)
            .unwrap_or_else(|e| panic!("FindFirst({name:?}) failed: {e}"))
    }
}

#[test]
fn live_uia_tree_expand_collapse_selection_and_grid_value_patterns() {
    let events_log: Arc<Mutex<Vec<SceneWireEvent>>> = Arc::new(Mutex::new(Vec::new()));
    let (ready_tx, ready_rx) = mpsc::channel::<usize>();

    let ui_events = Arc::clone(&events_log);
    let ui_thread = std::thread::spawn(move || {
        // SAFETY: Registers a test window class and runs a message loop on its own UI thread.
        unsafe {
            let instance = GetModuleHandleW(null());
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(collections_uia_wndproc),
                hInstance: instance,
                lpszClassName: COLLECTIONS_UIA_CLASS,
                ..WNDCLASSEXW::default()
            };
            let _ = RegisterClassExW(&wc);

            let hwnd = CreateWindowExW(
                0,
                COLLECTIONS_UIA_CLASS,
                w!("Collections UIA Live Test"),
                WS_OVERLAPPEDWINDOW,
                60,
                60,
                640,
                520,
                null_mut(),
                null_mut(),
                instance,
                null(),
            );
            assert!(!hwnd.is_null(), "CreateWindowExW failed");

            COLLECTIONS_UIA_STATE.with(|s| {
                *s.borrow_mut() = Some(CollectionsUiaState { events: ui_events });
            });

            let handle = SceneHandle::new(hwnd, false, "Collections UIA Live Test");
            {
                let mut host = handle.borrow_mut();

                // Build a wire TreeView (expanded branch + collapsed branch + selected leaf)
                // and a wire DataGrid (read-only col 0 + editable col 1) and project BOTH
                // onto the live `SceneHost::scene_mut()`.
                let mut wt = WireTree::new();
                let mut c = Commands::new();
                c.element(1, 0, 0, "prim-box")
                    .element(10, 1, 0, "prim-box")
                    .attr(10, "spec-kind", Some("tree-view"))
                    .attr(10, "a11y-name", Some("Project Tree"))
                    .attr(10, "spec-selected", Some("readme"))
                    .attr(10, "visible-rows", Some("4"))
                    .element(11, 10, 0, "ui-tree-node")
                    .attr(11, "key", Some("src"))
                    .attr(11, "label", Some("src"))
                    .attr(11, "parent", Some(""))
                    .attr(11, "expanded", Some("true"))
                    .element(12, 10, 0, "ui-tree-node")
                    .attr(12, "key", Some("readme"))
                    .attr(12, "label", Some("README.md"))
                    .attr(12, "parent", Some("1src"))
                    .attr(12, "expanded", Some("false"))
                    .element(13, 10, 0, "ui-tree-node")
                    .attr(13, "key", Some("assets"))
                    .attr(13, "label", Some("assets"))
                    .attr(13, "parent", Some(""))
                    .attr(13, "expanded", Some("false"))
                    .element(14, 10, 0, "ui-tree-node")
                    .attr(14, "key", Some("logo"))
                    .attr(14, "label", Some("logo.png"))
                    .attr(14, "parent", Some("1assets"))
                    .attr(14, "expanded", Some("false"))
                    .element(20, 1, 0, "prim-box")
                    .attr(20, "spec-kind", Some("data-grid"))
                    .attr(20, "a11y-name", Some("Metrics Grid"))
                    .attr(
                        20,
                        "dg-columns",
                        Some("key\u{001F}100\u{001F}start\u{001F}fixed\u{001F}Key\u{001E}val\u{001F}fill\u{001F}end\u{001F}sortable\u{001F}Value"),
                    )
                    .attr(20, "visible-rows", Some("3"))
                    .element(21, 20, 0, "ui-grid-row")
                    .attr(21, "list-key", Some("m1"))
                    .element(22, 21, 0, "ui-grid-cell")
                    .attr(22, "list-key", Some("key"))
                    .attr(22, "value", Some("FPS"))
                    .attr(22, "editable", Some("false"))
                    .element(23, 21, 0, "ui-grid-cell")
                    .attr(23, "list-key", Some("val"))
                    .attr(23, "value", Some("60"))
                    .attr(23, "editable", Some("true"))
                    .element(24, 20, 0, "ui-grid-row")
                    .attr(24, "list-key", Some("m2"))
                    .element(25, 24, 0, "ui-grid-cell")
                    .attr(25, "list-key", Some("key"))
                    .attr(25, "value", Some("DPI"))
                    .attr(25, "editable", Some("false"))
                    .element(26, 24, 0, "ui-grid-cell")
                    .attr(26, "list-key", Some("val"))
                    .attr(26, "value", Some("144"))
                    .attr(26, "editable", Some("true"));
                c.apply(&mut wt).unwrap();
                let root_key = wt.key(1).unwrap();
                let tree_owner_key = wt.key(10).unwrap();
                let grid_owner_key = wt.key(20).unwrap();

                let root = NodeId(root_key as u64);
                let tree_node = NodeId(tree_owner_key as u64);
                let grid_node = NodeId(grid_owner_key as u64);
                {
                    let s = host.scene_mut();
                    s.create_node(root, NodeKind::Box);
                    s.set_attr(root, "layout-dir", "column");
                    s.set_attr(root, "layout-gap", "8");
                    s.set_attr(root, "layout-w", "600");
                    s.set_attr(root, "layout-h", "460");
                    s.create_node(tree_node, NodeKind::Box);
                    s.create_node(grid_node, NodeKind::Box);
                    s.set_children(root, &[tree_node, grid_node]);
                    s.set_root(Some(root));

                    let mut targets = HashMap::new();
                    let mut tv = TreeViewWidget::new(
                        tree_owner_key,
                        TreeViewPalette::from_wire(wt.node(tree_owner_key), None),
                    );
                    tv.sync_from_wire(&wt, s, &mut targets)
                        .expect("project tree onto SceneHost");

                    let mut dg = DataGridWidget::new(
                        grid_owner_key,
                        DataGridPalette::from_wire(wt.node(grid_owner_key), None),
                    );
                    dg.sync_from_wire(&wt, s, &mut targets)
                        .expect("project grid onto SceneHost");

                    // Verify AccessKit Grid metadata (`Role::Grid`, row_count, column_count,
                    // read-only vs editable cell flags).
                    let mut ak = host_a11y::A11yTree::new();
                    let _ = ak.build_initial_update(s, "Collections UIA Live Test");
                    let ak_grid = ak
                        .emitted_node(host_a11y::scene_to_a11y_id(grid_node))
                        .expect("emitted grid node");
                    assert_eq!(ak_grid.role(), accesskit::Role::Grid);
                    assert_eq!(ak_grid.row_count(), Some(2));
                    assert_eq!(ak_grid.column_count(), Some(2));

                    // Open inline `prim-text-edit` editor on row 2 col 1 (`"144"`) so live COM UIA
                    // verifies `ValuePattern.IsReadOnly == false` on the active cell editor too.
                    let _ = dg.handle_cell_double_click(1, 1, s, &mut targets);
                }
                host.layout_to_client();
            }

            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            let _ = ready_tx.send(hwnd as usize);

            let mut msg = MSG::default();
            while GetMessageW(&mut msg, null_mut(), 0, 0) > 0 {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            drop(handle);
        }
    });

    let hwnd_raw = ready_rx
        .recv_timeout(Duration::from_secs(5))
        .expect("UI thread failed to create HWND");

    // Client thread: query live COM `IUIAutomation` against the projected SceneHost HWND.
    let client_res = std::panic::catch_unwind(|| {
        // SAFETY: Initializes COM MTA and queries live UIA providers on the test HWND.
        unsafe {
            let _ = windows::Win32::System::Com::CoInitializeEx(
                None,
                windows::Win32::System::Com::COINIT_MULTITHREADED,
            );
            let uia: IUIAutomation = CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
                .expect("CoCreateInstance(CUIAutomation)");
            let root = uia
                .ElementFromHandle(WinRsHwnd(hwnd_raw as *mut _))
                .expect("ElementFromHandle");

            // 1. Tree & TreeItem: ControlType, ExpandCollapsePattern, SelectionItemPattern.
            let tree_el = find_uia_by_name(&uia, &root, "Project Tree");
            assert_eq!(
                tree_el
                    .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
                    .expect("Tree ControlType"),
                VARIANT::from(UIA_TreeControlTypeId.0)
            );

            let src_el = find_uia_by_name(&uia, &root, "src");
            assert_eq!(
                src_el
                    .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
                    .expect("TreeItem ControlType"),
                VARIANT::from(UIA_TreeItemControlTypeId.0)
            );
            let src_ec: IUIAutomationExpandCollapsePattern = src_el
                .GetCurrentPatternAs(UIA_ExpandCollapsePatternId)
                .expect("src must expose ExpandCollapsePattern");
            assert_eq!(
                src_ec.CurrentExpandCollapseState().expect("src state"),
                ExpandCollapseState_Expanded
            );

            let assets_el = find_uia_by_name(&uia, &root, "assets");
            let assets_ec: IUIAutomationExpandCollapsePattern = assets_el
                .GetCurrentPatternAs(UIA_ExpandCollapsePatternId)
                .expect("assets must expose ExpandCollapsePattern");
            assert_eq!(
                assets_ec
                    .CurrentExpandCollapseState()
                    .expect("assets state"),
                ExpandCollapseState_Collapsed
            );
            // Invoking Expand via COM UIA delivers `a11y-action` `"expand"` through SceneHost!
            assets_ec.Expand().expect("assets Expand()");

            let readme_el = find_uia_by_name(&uia, &root, "README.md");
            let readme_sel: IUIAutomationSelectionItemPattern = readme_el
                .GetCurrentPatternAs(UIA_SelectionItemPatternId)
                .expect("README.md must expose SelectionItemPattern");
            assert!(
                readme_sel
                    .CurrentIsSelected()
                    .expect("IsSelected")
                    .as_bool(),
                "selected TreeItem README.md must report IsSelected == true"
            );

            // 2. DataGrid & Cells: ControlType.DataGrid, GridPattern (when exposed by
            //    accesskit_windows), and ValuePattern (`Value` + `IsReadOnly`).
            let grid_el = find_uia_by_name(&uia, &root, "Metrics Grid");
            assert_eq!(
                grid_el
                    .GetCurrentPropertyValue(UIA_ControlTypePropertyId)
                    .expect("Grid ControlType"),
                VARIANT::from(UIA_DataGridControlTypeId.0)
            );
            if let Ok(grid_pat) =
                grid_el.GetCurrentPatternAs::<IUIAutomationGridPattern>(UIA_GridPatternId)
            {
                assert_eq!(grid_pat.CurrentRowCount().expect("RowCount"), 2);
                assert_eq!(grid_pat.CurrentColumnCount().expect("ColumnCount"), 2);
            }

            let ro_cell = find_uia_by_name(&uia, &root, "Key, Row 1");
            let ro_val: IUIAutomationValuePattern = ro_cell
                .GetCurrentPatternAs(UIA_ValuePatternId)
                .expect("read-only grid cell must expose ValuePattern");
            assert_eq!(ro_val.CurrentValue().expect("ro value").to_string(), "FPS");
            assert!(
                ro_val.CurrentIsReadOnly().expect("ro IsReadOnly").as_bool(),
                "non-editable cell must report ValuePattern.IsReadOnly == true"
            );

            let ed_cell = find_uia_by_name(&uia, &root, "Value, Row 1");
            let ed_val: IUIAutomationValuePattern = ed_cell
                .GetCurrentPatternAs(UIA_ValuePatternId)
                .expect("editable grid cell must expose ValuePattern");
            assert_eq!(ed_val.CurrentValue().expect("ed value").to_string(), "60");

            let inline_ed = find_uia_by_name(&uia, &root, "Edit Value, Row 2");
            let inline_val: IUIAutomationValuePattern = inline_ed
                .GetCurrentPatternAs(UIA_ValuePatternId)
                .expect("inline grid cell editor must expose ValuePattern");
            assert_eq!(
                inline_val.CurrentValue().expect("inline value").to_string(),
                "144"
            );
            assert!(
                !inline_val
                    .CurrentIsReadOnly()
                    .expect("inline IsReadOnly")
                    .as_bool(),
                "open inline grid cell editor must report ValuePattern.IsReadOnly == false"
            );

            // Confirm the UIA Expand action arrived on the SceneHost wire event log.
            let deadline = Instant::now() + Duration::from_secs(3);
            let mut saw_expand = false;
            while Instant::now() < deadline {
                if let Ok(guard) = events_log.lock()
                    && guard
                        .iter()
                        .any(|e| e.event == "a11y-action" && e.payload == "expand")
                {
                    saw_expand = true;
                    break;
                }
                std::thread::sleep(Duration::from_millis(15));
            }
            assert!(
                saw_expand,
                "expected UIA Expand() on collapsed TreeItem to deliver a11y-action expand"
            );
        }
    });

    // Always shut down the UI thread cleanly even if an assertion failed.
    // SAFETY: Posts WM_CLOSE to the test HWND.
    unsafe {
        PostMessageW(hwnd_raw as HWND, WM_CLOSE, 0, 0);
    }
    let _ = ui_thread.join();

    if let Err(payload) = client_res {
        std::panic::resume_unwind(payload);
    }
}
