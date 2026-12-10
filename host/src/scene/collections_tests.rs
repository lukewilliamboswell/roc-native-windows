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

use host_scene::{
    A11yRole, Key as SceneKey, Modifiers, NodeId, NodeKind, PickMode, Scene, SceneEvent, TextAlign,
    TextWrap, parse_color,
};
use windows::Win32::Foundation::HWND as WinRsHwnd;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::Variant::VARIANT;
use windows::Win32::UI::Accessibility::{
    CUIAutomation, ExpandCollapseState_Collapsed, ExpandCollapseState_Expanded, IUIAutomation,
    IUIAutomationElement, IUIAutomationExpandCollapsePattern, IUIAutomationGridPattern,
    IUIAutomationSelectionItemPattern, IUIAutomationValuePattern, TreeScope_Descendants,
    UIA_ControlTypePropertyId, UIA_DataGridControlTypeId, UIA_EditControlTypeId,
    UIA_ExpandCollapsePatternId, UIA_GridPatternId, UIA_NamePropertyId, UIA_SelectionItemPatternId,
    UIA_TreeControlTypeId, UIA_TreeItemControlTypeId, UIA_ValuePatternId,
};
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    VK_DOWN, VK_ESCAPE, VK_LEFT, VK_RETURN, VK_RIGHT, VK_TAB,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW, MSG,
    PostMessageW, PostQuitMessage, RegisterClassExW, SW_SHOWNOACTIVATE, ShowWindow,
    TranslateMessage, WM_CHAR, WM_CLOSE, WM_DESTROY, WM_GETOBJECT, WM_KEYDOWN, WM_LBUTTONDBLCLK,
    WM_LBUTTONDOWN, WM_LBUTTONUP, WM_PAINT, WNDCLASSEXW, WS_OVERLAPPEDWINDOW,
};
use windows_sys::core::w;

use crate::win32::SCENE_A11Y_ACTION;
use crate::wire::Tree as WireTree;
use crate::wire_builder::Commands;

use super::collections::{
    COLLECTION_ROW_HEIGHT_DIP, CollectionHeightMode, CollectionKind, CollectionTarget, ColumnAlign,
    ColumnSort, ColumnWidth, DEFAULT_OVERSCAN_ROWS, DataGridPalette, DataGridWidget,
    GRID_HEADER_HEIGHT_DIP, GridCommitError, GridCoord, GridEditError, GridEditorState,
    GridPasteError, GridSelectMode, GridSelection, LIST_HEADER_HEIGHT_DIP, ListItem,
    ListViewPalette, ListViewWidget, RowDensity, TREE_CHEVRON_SIZE_DIP, TREE_INDENT_DIP,
    TreeNodeEntry, TreeViewPalette, TreeViewWidget, ViewportWindow, collection_synth_id,
    flatten_visible_tree, is_synth_collection_node, parse_dg_columns, parse_lv_columns,
    parse_tsv_matrix,
};
use super::{SceneHandle, SceneHost, SceneWireEvent, handle_wm_getobject, lookup_host};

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
    let _uia_guard = super::a11y::lock_live_uia_test();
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
                // through `SceneHost::sync_wire_tree`.
                let mut wt = WireTree::new();
                let mut c = Commands::new();
                c.element(1, 0, 0, "prim-box")
                    .attr(1, "layout-dir", Some("column"))
                    .attr(1, "layout-gap", Some("8"))
                    .attr(1, "layout-w", Some("600"))
                    .attr(1, "layout-h", Some("460"))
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
                let grid_owner_key = wt.key(20).unwrap();
                let grid_node = NodeId(grid_owner_key as u64);

                let _ = host
                    .sync_wire_tree(&wt, root_key)
                    .expect("sync tree and grid onto SceneHost");
                host.layout_to_client();

                // Verify AccessKit Grid metadata (`Role::Grid`, row_count, column_count,
                // read-only vs editable cell flags).
                {
                    let mut ak = host_a11y::A11yTree::new();
                    let _ = ak.build_initial_update(host.scene_mut(), "Collections UIA Live Test");
                    let ak_grid = ak
                        .emitted_node(host_a11y::scene_to_a11y_id(grid_node))
                        .expect("emitted grid node");
                    assert_eq!(ak_grid.role(), accesskit::Role::Grid);
                    assert_eq!(ak_grid.row_count(), Some(2));
                    assert_eq!(ak_grid.column_count(), Some(2));
                }

                // Open inline `prim-text-edit` editor on row 2 col 1 (`"144"`) via real
                // `WM_LBUTTONDBLCLK` so live COM UIA verifies `ValuePattern.IsReadOnly == false`.
                let row1_col1_cell = collection_synth_id(grid_owner_key, 4096 + 128 + 3);
                let cell_rect = host
                    .scene()
                    .node(row1_col1_cell)
                    .expect("row 2 col 1 cell node")
                    .abs_rect;
                let scale = host.scale();
                let cx = ((cell_rect.x0 + cell_rect.x1) * 0.5 * f64::from(scale)) as i32;
                let cy = ((cell_rect.y0 + cell_rect.y1) * 0.5 * f64::from(scale)) as i32;
                let lp = ((cy as u32) << 16 | (cx as u32 & 0xFFFF)) as LPARAM;
                let _ = host.handle_message(WM_LBUTTONDBLCLK, 0, lp);
                let _ = host.drain_wire_events();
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

            let inline_ed = {
                let name_cond = uia
                    .CreatePropertyCondition(UIA_NamePropertyId, &VARIANT::from("Value"))
                    .expect("CreatePropertyCondition(Name)");
                let type_cond = uia
                    .CreatePropertyCondition(
                        UIA_ControlTypePropertyId,
                        &VARIANT::from(UIA_EditControlTypeId.0),
                    )
                    .expect("CreatePropertyCondition(Edit)");
                let both = uia
                    .CreateAndCondition(&name_cond, &type_cond)
                    .expect("CreateAndCondition");
                root.FindFirst(TreeScope_Descendants, &both)
                    .expect("FindFirst(Value Edit)")
            };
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

            // Confirm the UIA Expand action routed through `SceneHost` -> `TreeViewWidget`
            // and delivered the real `"toggle"` `"1assets"` wire event (never leaking synth IDs).
            let deadline = Instant::now() + Duration::from_secs(3);
            let mut saw_expand = false;
            while Instant::now() < deadline {
                if let Ok(guard) = events_log.lock()
                    && guard
                        .iter()
                        .any(|e| e.event == "toggle" && e.payload == "1assets")
                {
                    saw_expand = true;
                    break;
                }
                std::thread::sleep(Duration::from_millis(15));
            }
            assert!(
                saw_expand,
                "expected UIA Expand() on collapsed TreeItem to deliver routed toggle 1assets"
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

// =============================================================================
// 6. SceneHost Integration Tests (ListView, TreeView, DataGrid)
// =============================================================================

fn pack_lparam(x_dip: f64, y_dip: f64) -> LPARAM {
    let x = (x_dip.round() as i32) as u32 & 0xFFFF;
    let y = (y_dip.round() as i32) as u32 & 0xFFFF;
    ((y << 16) | x) as LPARAM
}

fn node_center_lparam(host: &SceneHost, id: NodeId) -> LPARAM {
    let rect = host
        .scene()
        .node(id)
        .unwrap_or_else(|| panic!("expected node {id:?} in scene"))
        .abs_rect;
    pack_lparam((rect.x0 + rect.x1) * 0.5, (rect.y0 + rect.y1) * 0.5)
}

fn click_node(host: &mut SceneHost, id: NodeId) {
    let lp = node_center_lparam(host, id);
    let _ = host.handle_message(WM_LBUTTONDOWN, 0, lp);
    let _ = host.handle_message(WM_LBUTTONUP, 0, lp);
}

fn dblclick_node(host: &mut SceneHost, id: NodeId) {
    let lp = node_center_lparam(host, id);
    let _ = host.handle_message(WM_LBUTTONDBLCLK, 0, lp);
    let _ = host.handle_message(WM_LBUTTONUP, 0, lp);
}

#[test]
fn scene_host_list_view_pointer_dblclk_keyboard_scroll_helpers_and_removal() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-w", Some("480"))
        .attr(1, "layout-h", Some("320"))
        .element(10, 1, 0, "prim-box")
        .attr(10, "spec-kind", Some("list-view"))
        .attr(10, "a11y-name", Some("Orders"))
        .attr(
            10,
            "lv-columns",
            Some("id,100,60,start,tabular,ID;name,fill,80,start,proportional,Name"),
        )
        .attr(10, "spec-selected", Some("r0"))
        .attr(10, "visible-rows", Some("4"));
    for i in 0..80usize {
        let rid = (100 + i * 10) as u32;
        c.element(rid, 10, 0, "ui-list-row")
            .attr(rid, "list-key", Some(&format!("r{i}")))
            .element(rid + 1, rid, 0, "ui-list-cell")
            .attr(rid + 1, "list-key", Some("id"))
            .text(rid + 2, rid + 1, 0, &format!("#{i}"))
            .element(rid + 3, rid, 0, "ui-list-cell")
            .attr(rid + 3, "list-key", Some("name"))
            .text(rid + 4, rid + 3, 0, &format!("Item {i}"));
    }
    c.apply(&mut tree).unwrap();
    let root_key = tree.key(1).unwrap();
    let owner_key = tree.key(10).unwrap();
    let owner_id = NodeId(owner_key as u64);

    let mut host = SceneHost::new(null_mut(), false, "ListView Integration");
    let _ = host.sync_wire_tree(&tree, root_key).expect("sync list");
    host.scene_mut().layout(480.0, 320.0, 1.0);

    // 1. Click column header 1 ("name") -> emits "sort".
    let header_col1 = collection_synth_id(owner_key, 64 + 4);
    click_node(&mut host, header_col1);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "sort",
            payload: "name".to_owned(),
        }]
    );

    // 2. Click row 2 -> emits "select", focuses viewport, and `focused_consumes_enter` is true.
    let row2_id = collection_synth_id(owner_key, 4096 + 2 * 128);
    click_node(&mut host, row2_id);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "r2".to_owned(),
        }]
    );
    assert!(host.focused_consumes_enter(&tree));

    // 3. Double-click row 2 -> emits "activate" only (no spurious follow-up "select").
    dblclick_node(&mut host, row2_id);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "activate",
            payload: "r2".to_owned(),
        }]
    );

    // 4. Keyboard Down + Enter via `WM_KEYDOWN` -> selects r3, activates r3.
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_DOWN), 0);
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_RETURN), 0);
    assert_eq!(
        host.drain_wire_events(),
        vec![
            SceneWireEvent {
                node: owner_key,
                event: "select",
                payload: "r3".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "activate",
                payload: "r3".to_owned(),
            },
        ]
    );

    // 5. Virtualized scroll updates materialized rows dynamically!
    let scroll_id = collection_synth_id(owner_key, 2);
    let row0_id = collection_synth_id(owner_key, 4096);
    let row40_id = collection_synth_id(owner_key, 4096 + 40 * 128);
    assert!(host.scene().node(row0_id).is_some());
    assert!(host.scene().node(row40_id).is_none());
    host.scene_mut()
        .set_scroll_offset(scroll_id, 0.0, f64::from(40.0 * COLLECTION_ROW_HEIGHT_DIP));
    assert!(host.drain_wire_events().is_empty());
    assert!(host.scene().node(row40_id).is_some());
    assert!(host.scene().node(row0_id).is_none());

    // 6. Wave 3B spec helpers.
    assert_eq!(
        host.collection_list_select(owner_id, "r5").unwrap(),
        Some(SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "r5".to_owned(),
        })
    );
    assert_eq!(
        host.collection_list_activate(owner_id, "r5").unwrap(),
        Some(SceneWireEvent {
            node: owner_key,
            event: "activate",
            payload: "r5".to_owned(),
        })
    );
    assert_eq!(
        host.collection_list_column_press(owner_id, "id").unwrap(),
        Some(SceneWireEvent {
            node: owner_key,
            event: "sort",
            payload: "id".to_owned(),
        })
    );
    let rows = host.collection_list_rows(owner_id).expect("list rows");
    assert_eq!(rows.len(), 80);
    assert_eq!(
        rows[0],
        ("r0".to_owned(), vec!["#0".to_owned(), "Item 0".to_owned()])
    );

    // 7. Clean removal from wire tree removes all synthetic collection nodes.
    let mut rm = Commands::new();
    rm.remove(10);
    rm.apply(&mut tree).unwrap();
    let _ = host
        .sync_wire_tree(&tree, root_key)
        .expect("sync after remove");
    assert!(host.scene().node(scroll_id).is_none());
    assert!(host.scene().node(row40_id).is_none());
    assert!(host.collection_list_rows(owner_id).is_none());
    assert!(!host.focused_consumes_enter(&tree));
}

#[test]
fn scene_host_tree_view_pointer_chevron_keyboard_uia_scroll_helpers_and_removal() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-w", Some("360"))
        .attr(1, "layout-h", Some("240"))
        .element(10, 1, 0, "prim-box")
        .attr(10, "spec-kind", Some("tree-view"))
        .attr(10, "a11y-name", Some("Files"))
        .attr(10, "spec-selected", Some("n0"))
        .attr(10, "visible-rows", Some("4"))
        .element(11, 10, 0, "ui-tree-node")
        .attr(11, "key", Some("n0"))
        .attr(11, "label", Some("Folder"))
        .attr(11, "parent", Some(""))
        .attr(11, "expanded", Some("false"))
        .element(12, 10, 0, "ui-tree-node")
        .attr(12, "key", Some("child"))
        .attr(12, "label", Some("Child.txt"))
        .attr(12, "parent", Some("1n0"))
        .attr(12, "expanded", Some("false"));
    for i in 1..40usize {
        let id = (20 + i) as u32;
        c.element(id, 10, 0, "ui-tree-node")
            .attr(id, "key", Some(&format!("n{i}")))
            .attr(id, "label", Some(&format!("Node {i}")))
            .attr(id, "parent", Some(""))
            .attr(id, "expanded", Some("false"));
    }
    c.apply(&mut tree).unwrap();
    let root_key = tree.key(1).unwrap();
    let owner_key = tree.key(10).unwrap();
    let owner_id = NodeId(owner_key as u64);

    let mut host = SceneHost::new(null_mut(), false, "TreeView Integration");
    let _ = host.sync_wire_tree(&tree, root_key).expect("sync tree");
    host.scene_mut().layout(360.0, 240.0, 1.0);

    // 1. Click row 1 ("n1") -> emits "select", focuses viewport, consumes Enter.
    let row1_label = collection_synth_id(owner_key, 4096 + 128 + 4);
    click_node(&mut host, row1_label);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "n1".to_owned(),
        }]
    );
    assert!(host.focused_consumes_enter(&tree));

    // 2. Click chevron on row 0 ("n0") -> emits "toggle" "1n0".
    let row0_chevron = collection_synth_id(owner_key, 4096 + 2);
    click_node(&mut host, row0_chevron);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "toggle",
            payload: "1n0".to_owned(),
        }]
    );
    assert!(host.collection_tree_is_expanded(owner_id, "n0").unwrap());

    // 3. UIA A11yAction "collapse" on row 0 -> emits "toggle" "0n0".
    let row0_id = collection_synth_id(owner_key, 4096);
    host.scene_mut()
        .push_a11y_action(row0_id, "collapse".to_owned());
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "toggle",
            payload: "0n0".to_owned(),
        }]
    );
    assert!(!host.collection_tree_is_expanded(owner_id, "n0").unwrap());

    // 4. Deduplicated UIA Click + A11yAction("click") in one batch emits exactly one "select".
    host.scene_mut()
        .push_event(SceneEvent::Click { node: row0_id });
    host.scene_mut()
        .push_a11y_action(row0_id, "click".to_owned());
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "n0".to_owned(),
        }]
    );

    // 5. Keyboard ArrowRight (expand), ArrowRight (descend to child), ArrowLeft (ascend), ArrowLeft (collapse).
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_RIGHT), 0);
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_RIGHT), 0);
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_LEFT), 0);
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_LEFT), 0);
    assert_eq!(
        host.drain_wire_events(),
        vec![
            SceneWireEvent {
                node: owner_key,
                event: "toggle",
                payload: "1n0".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "select",
                payload: "child".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "select",
                payload: "n0".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "toggle",
                payload: "0n0".to_owned(),
            },
        ]
    );

    // 6. Virtualized scroll materializes deep node and evicts row 0.
    let scroll_id = collection_synth_id(owner_key, 2);
    let row30_id = collection_synth_id(owner_key, 4096 + 30 * 128);
    assert!(host.scene().node(row30_id).is_none());
    host.scene_mut()
        .set_scroll_offset(scroll_id, 0.0, f64::from(30.0 * COLLECTION_ROW_HEIGHT_DIP));
    host.scene_mut().layout(360.0, 240.0, 1.0);
    assert!(host.drain_wire_events().is_empty());
    assert!(host.scene().node(row30_id).is_some());
    assert!(host.scene().node(row0_id).is_none());

    // 7. Wave 3B spec helpers.
    assert_eq!(
        host.collection_tree_expand(owner_id, "n0", true).unwrap(),
        Some(SceneWireEvent {
            node: owner_key,
            event: "toggle",
            payload: "1n0".to_owned(),
        })
    );
    assert!(host.collection_tree_is_expanded(owner_id, "n0").unwrap());
    assert_eq!(
        host.collection_tree_select(owner_id, "child").unwrap(),
        Some(SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "child".to_owned(),
        })
    );

    // 8. Clean removal removes all synthetic nodes.
    let mut rm = Commands::new();
    rm.remove(10);
    rm.apply(&mut tree).unwrap();
    let _ = host
        .sync_wire_tree(&tree, root_key)
        .expect("sync after remove");
    assert!(host.scene().node(scroll_id).is_none());
    assert!(host.collection_tree_is_expanded(owner_id, "n0").is_err());
}

#[test]
fn scene_host_data_grid_edit_commit_cancel_blur_tab_char_scroll_helpers_and_removal() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "layout-dir", Some("column"))
        .attr(1, "layout-w", Some("480"))
        .attr(1, "layout-h", Some("360"))
        .element(5, 1, 0, "prim-box")
        .attr(5, "layout-w", Some("100"))
        .attr(5, "layout-h", Some("32"))
        .attr(5, "focusable", Some("true"))
        .attr(5, "a11y-role", Some("button"))
        .element(10, 1, 0, "prim-box")
        .attr(10, "spec-kind", Some("data-grid"))
        .attr(10, "a11y-name", Some("Budget"))
        .attr(
            10,
            "dg-columns",
            Some(
                "id\u{001F}80\u{001F}start\u{001F}fixed\u{001F}ID\u{001E}qty\u{001F}100\u{001F}end\u{001F}sortable\u{001F}Qty\u{001E}note\u{001F}fill\u{001F}start\u{001F}fixed\u{001F}Note",
            ),
        )
        .attr(10, "visible-rows", Some("4"));
    for i in 0..50usize {
        let rid = (100 + i * 10) as u32;
        c.element(rid, 10, 0, "ui-grid-row")
            .attr(rid, "list-key", Some(&format!("r{i}")))
            .element(rid + 1, rid, 0, "ui-grid-cell")
            .attr(rid + 1, "list-key", Some("id"))
            .attr(rid + 1, "value", Some(&format!("ID-{i}")))
            .attr(rid + 1, "editable", Some("false"))
            .element(rid + 2, rid, 0, "ui-grid-cell")
            .attr(rid + 2, "list-key", Some("qty"))
            .attr(rid + 2, "value", Some(&format!("{}", i + 10)))
            .attr(rid + 2, "editable", Some("true"))
            .attr(
                rid + 2,
                "feedback",
                Some(if i == 0 { "Must be even" } else { "" }),
            )
            .element(rid + 3, rid, 0, "ui-grid-cell")
            .attr(rid + 3, "list-key", Some("note"))
            .attr(rid + 3, "value", Some("ok"))
            .attr(rid + 3, "editable", Some("true"));
    }
    c.apply(&mut tree).unwrap();
    let root_key = tree.key(1).unwrap();
    let sibling_btn_id = NodeId(tree.key(5).unwrap() as u64);
    let owner_key = tree.key(10).unwrap();
    let owner_id = NodeId(owner_key as u64);

    let mut host = SceneHost::new(null_mut(), false, "DataGrid Integration");
    let _ = host.sync_wire_tree(&tree, root_key).expect("sync grid");
    host.scene_mut().layout(480.0, 360.0, 1.0);

    // 1. Sortable header emits "sort"; non-sortable header emits nothing.
    let hdr_id_col = collection_synth_id(owner_key, 64);
    let hdr_qty_col = collection_synth_id(owner_key, 64 + 4);
    click_node(&mut host, hdr_id_col);
    assert!(host.drain_wire_events().is_empty());
    click_node(&mut host, hdr_qty_col);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "sort",
            payload: "qty".to_owned(),
        }]
    );

    // 2. Click editable cell (0, 1) -> selects, focuses viewport, `focused_consumes_enter` is true.
    let cell_0_1 = collection_synth_id(owner_key, 4096 + 3);
    click_node(&mut host, cell_0_1);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "r0\x001\x00r0\x001".to_owned(),
        }]
    );
    assert!(host.focused_consumes_enter(&tree));

    // 3. Double-click cell (0, 1) -> opens inline `prim-text-edit` editor; type via WM_CHAR; Enter commits.
    let editor_id = collection_synth_id(owner_key, 5);
    dblclick_node(&mut host, cell_0_1);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "r0\x001\x00r0\x001".to_owned(),
        }]
    );
    assert_eq!(host.scene().focused(), Some(editor_id));
    assert!(host.focused_consumes_enter(&tree));
    let _ = host.handle_message(WM_CHAR, '9' as usize, 0);
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_RETURN), 0);
    assert_eq!(
        host.drain_wire_events(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "edit",
            payload: "r0\x001\x00109".to_owned(),
        }]
    );
    assert!(host.scene().node(editor_id).is_none());

    // 4. `WM_KEYDOWN('A')` + `WM_CHAR('A')` opens editor with single "A" (no double char),
    //    subsequent characters append in order ("Abc"), and Escape cancels cleanly!
    let _ = host.handle_message(WM_KEYDOWN, 'A' as usize, 0);
    let _ = host.handle_message(WM_CHAR, 'A' as usize, 0);
    let _ = host.handle_message(WM_CHAR, 'b' as usize, 0);
    let _ = host.handle_message(WM_CHAR, 'c' as usize, 0);
    assert_eq!(host.text_edit_value(editor_id).as_deref(), Some("Abc"));
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_ESCAPE), 0);
    assert!(host.drain_wire_events().is_empty());
    assert!(host.scene().node(editor_id).is_none());

    // 5. Punctuation `WM_CHAR('$')` on closed grid opens editor; `VK_TAB` commits & advances to col 2 ("note").
    let _ = host.handle_message(WM_CHAR, '$' as usize, 0);
    assert_eq!(host.text_edit_value(editor_id).as_deref(), Some("$"));
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_TAB), 0);
    assert_eq!(
        host.drain_wire_events(),
        vec![
            SceneWireEvent {
                node: owner_key,
                event: "edit",
                payload: "r0\x001\x00$".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "select",
                payload: "r0\x002\x00r0\x002".to_owned(),
            },
        ]
    );

    // 6. Clicking an outside button while inline editor is open dismisses editor without stealing focus!
    let _ = host.handle_message(WM_KEYDOWN, usize::from(VK_RETURN), 0);
    assert_eq!(host.scene().focused(), Some(editor_id));
    host.scene_mut().layout(480.0, 360.0, 1.0);
    click_node(&mut host, sibling_btn_id);
    assert_eq!(host.scene().focused(), Some(sibling_btn_id));
    assert!(host.scene().node(editor_id).is_none());
    let _ = host.drain_wire_events();

    // 7. UIA `A11yAction` "set-value:42" on editable cell (0, 1) emits "select" + "edit".
    host.scene_mut()
        .push_a11y_action(cell_0_1, "set-value:42".to_owned());
    assert_eq!(
        host.drain_wire_events(),
        vec![
            SceneWireEvent {
                node: owner_key,
                event: "select",
                payload: "r0\x001\x00r0\x001".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "edit",
                payload: "r0\x001\x0042".to_owned(),
            },
        ]
    );

    // 8. Virtualized scroll materializes row 30 and evicts row 0.
    // Flush any focus-change queued on `sibling_btn_id` when step 7 focused the grid editor.
    let _ = host.drain_wire_events();
    let scroll_id = collection_synth_id(owner_key, 2);
    let row0_id = collection_synth_id(owner_key, 4096);
    let row30_id = collection_synth_id(owner_key, 4096 + 30 * 128);
    assert!(host.scene().node(row0_id).is_some());
    assert!(host.scene().node(row30_id).is_none());
    host.scene_mut()
        .set_scroll_offset(scroll_id, 0.0, f64::from(30.0 * COLLECTION_ROW_HEIGHT_DIP));
    host.scene_mut().layout(480.0, 360.0, 1.0);
    assert!(host.drain_wire_events().is_empty());
    assert!(host.scene().node(row30_id).is_some());
    assert!(host.scene().node(row0_id).is_none());

    // 9. Wave 3B spec helpers.
    assert_eq!(
        host.collection_grid_cell_text(owner_id, 0, "qty")
            .as_deref(),
        Some("10")
    );
    assert_eq!(
        host.collection_grid_cell_feedback(owner_id, 0, "qty")
            .as_deref(),
        Some("Must be even")
    );
    assert_eq!(
        host.collection_grid_select_cell(owner_id, 1, "qty")
            .unwrap(),
        vec![SceneWireEvent {
            node: owner_key,
            event: "select",
            payload: "r1\x001\x00r1\x001".to_owned(),
        }]
    );
    assert_eq!(
        host.collection_grid_edit_cell(owner_id, 1, "qty", "77")
            .unwrap(),
        vec![
            SceneWireEvent {
                node: owner_key,
                event: "select",
                payload: "r1\x001\x00r1\x001".to_owned(),
            },
            SceneWireEvent {
                node: owner_key,
                event: "edit",
                payload: "r1\x001\x0077".to_owned(),
            },
        ]
    );
    assert!(
        host.collection_grid_edit_cell(owner_id, 1, "id", "nope")
            .is_err()
    );
    let paste_evs = host
        .collection_grid_paste(owner_id, "88\tupdated")
        .expect("rectangular paste into editable cols 1..2");
    assert_eq!(paste_evs.len(), 1);
    assert_eq!(paste_evs[0].event, "paste");
    assert_eq!(paste_evs[0].payload, "r1\x001\x00r1\x001\x0088\tupdated");
    // Read-only column rejects paste atomically.
    let _ = host.collection_grid_select_cell(owner_id, 1, "id").unwrap();
    assert!(host.collection_grid_paste(owner_id, "bad").is_err());

    // 10. Clean removal removes all synthetic nodes.
    let mut rm = Commands::new();
    rm.remove(10);
    rm.apply(&mut tree).unwrap();
    let _ = host
        .sync_wire_tree(&tree, root_key)
        .expect("sync after remove");
    assert!(host.scene().node(scroll_id).is_none());
    assert!(host.scene().node(row30_id).is_none());
    assert!(host.collection_grid_cell_text(owner_id, 0, "qty").is_none());
}

// =============================================================================
// 7. Visual Fidelity Regression Tests (Clipping, Alignment, Tones/Pills/Heat,
//    TreeView Icons, Dividers, Surface Defaults, and Scrollbar Overlays)
// =============================================================================

#[test]
fn list_view_and_data_grid_clip_ellipsize_and_align_columns_pixel_for_pixel() {
    // --- ListView ---
    let mut lv_tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(1, "a11y-name", Some("Shipments"))
        .attr(
            1,
            "lv-columns",
            Some(
                "carrier,140,60,start,proportional,Incumbent Carrier;dg,60,40,center,proportional,DG;charge,100,60,end,tabular,Charge",
            ),
        )
        .attr(1, "spec-selected", Some("r1"))
        .attr(1, "visible-rows", Some("4"))
        .element(10, 1, 0, "ui-list-row")
        .attr(10, "list-key", Some("r1"))
        .element(11, 10, 0, "ui-list-cell")
        .attr(11, "list-key", Some("carrier"))
        .text(
            12,
            11,
            0,
            "INCUMBENT CARRIER VERY LONG NAME THAT MUST NEVER BLEED ACROSS COLUMNS",
        )
        .element(13, 10, 0, "ui-list-cell")
        .attr(13, "list-key", Some("dg"))
        .text(14, 13, 0, "Y")
        .element(15, 10, 0, "ui-list-cell")
        .attr(15, "list-key", Some("charge"))
        .text(16, 15, 0, "$154.50");
    c.apply(&mut lv_tree).unwrap();

    let lv_owner = lv_tree.key(1).unwrap();
    let mut lv_scene = make_scene_with_owner(lv_owner);
    let mut lv_targets = HashMap::new();
    let mut lv = ListViewWidget::new(
        lv_owner,
        ListViewPalette::from_wire(lv_tree.node(lv_owner), None),
    );
    lv.sync_from_wire(&lv_tree, &mut lv_scene, &mut lv_targets)
        .expect("sync list-view");
    lv_scene.layout(360.0, 240.0, 1.0);

    let expected_aligns = [TextAlign::Start, TextAlign::Center, TextAlign::End];
    for (col_idx, expected_align) in expected_aligns.iter().enumerate() {
        let hdr_cell_id = collection_synth_id(lv_owner, 64 + (col_idx as u64) * 4);
        let hdr_text_id = collection_synth_id(lv_owner, 64 + (col_idx as u64) * 4 + 1);
        let body_cell_id = collection_synth_id(lv_owner, 4096 + 2 + (col_idx as u64) * 2);
        let body_text_id = collection_synth_id(lv_owner, 4096 + 3 + (col_idx as u64) * 2);

        let hdr_cell = lv_scene.node(hdr_cell_id).expect("header cell");
        let hdr_text = lv_scene.node(hdr_text_id).expect("header text");
        let body_cell = lv_scene.node(body_cell_id).expect("body cell");
        let body_text = lv_scene.node(body_text_id).expect("body text");

        assert!(hdr_cell.paint_props.clip, "header col {col_idx} must clip");
        assert!(body_cell.paint_props.clip, "body col {col_idx} must clip");
        assert_eq!(hdr_cell.layout_props.pad.left, 6.0);
        assert_eq!(hdr_cell.layout_props.pad.right, 6.0);
        assert_eq!(body_cell.layout_props.pad.left, 6.0);
        assert_eq!(body_cell.layout_props.pad.right, 6.0);
        assert_eq!(hdr_text.text_props.wrap, TextWrap::Ellipsis);
        assert_eq!(body_text.text_props.wrap, TextWrap::Ellipsis);
        assert_eq!(hdr_text.text_props.align, *expected_align);
        assert_eq!(body_text.text_props.align, *expected_align);

        // Header and body column edges must line up pixel-for-pixel.
        assert!(
            (hdr_cell.abs_rect.x0 - body_cell.abs_rect.x0).abs() < 0.5,
            "col {col_idx} x0 mismatch: hdr={} body={}",
            hdr_cell.abs_rect.x0,
            body_cell.abs_rect.x0
        );
        assert!(
            (hdr_cell.abs_rect.x1 - body_cell.abs_rect.x1).abs() < 0.5,
            "col {col_idx} x1 mismatch: hdr={} body={}",
            hdr_cell.abs_rect.x1,
            body_cell.abs_rect.x1
        );
        // Text must never bleed past its cell's right boundary.
        assert!(
            body_text.abs_rect.x1 <= body_cell.abs_rect.x1 + 0.5,
            "col {col_idx} text overflowed cell: text.x1={} cell.x1={}",
            body_text.abs_rect.x1,
            body_cell.abs_rect.x1
        );
    }

    // Center column ("Y") is actually centered horizontally; End column ("$154.50") is right-aligned.
    let dg_cell = lv_scene
        .node(collection_synth_id(lv_owner, 4096 + 4))
        .unwrap();
    let dg_text = lv_scene
        .node(collection_synth_id(lv_owner, 4096 + 5))
        .unwrap();
    let left_gap = dg_text.abs_rect.x0 - dg_cell.abs_rect.x0;
    let right_gap = dg_cell.abs_rect.x1 - dg_text.abs_rect.x1;
    assert!(
        (left_gap - right_gap).abs() < 2.0,
        "center col should be horizontally centered: left_gap={left_gap}, right_gap={right_gap}"
    );

    let charge_cell = lv_scene
        .node(collection_synth_id(lv_owner, 4096 + 6))
        .unwrap();
    let charge_text = lv_scene
        .node(collection_synth_id(lv_owner, 4096 + 7))
        .unwrap();
    assert!(
        charge_text.abs_rect.x0 > charge_cell.abs_rect.x0 + 12.0,
        "end col text should sit near right edge, got x0={} vs cell.x0={}",
        charge_text.abs_rect.x0,
        charge_cell.abs_rect.x0
    );
    assert!(
        (charge_cell.abs_rect.x1 - charge_text.abs_rect.x1) <= 8.5,
        "end col text should flush to 6 DIP right padding, got gap={}",
        charge_cell.abs_rect.x1 - charge_text.abs_rect.x1
    );

    // Selected row has bottom 1px divider AND non-transparent selection tint.
    let row0 = lv_scene.node(collection_synth_id(lv_owner, 4096)).unwrap();
    assert_eq!(row0.paint_props.border_width.bottom, 1.0);
    assert!(
        row0.paint_props.fill.is_some_and(|c| c.to_rgba8().a > 0),
        "selected row must paint a non-transparent selection tint"
    );

    // --- DataGrid ---
    let mut dg_tree = WireTree::new();
    let mut gc = Commands::new();
    gc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "a11y-name", Some("Rates"))
        .attr(
            1,
            "dg-columns",
            Some(
                "lane\u{001F}140\u{001F}start\u{001F}fixed\u{001F}Lane\u{001E}dg\u{001F}60\u{001F}center\u{001F}fixed\u{001F}DG\u{001E}rate\u{001F}100\u{001F}end\u{001F}sortable\u{001F}Rate",
            ),
        )
        .attr(1, "visible-rows", Some("3"))
        .element(10, 1, 0, "ui-grid-row")
        .attr(10, "list-key", Some("r1"))
        .element(11, 10, 0, "ui-grid-cell")
        .attr(11, "list-key", Some("lane"))
        .attr(
            11,
            "value",
            Some("MELBOURNE METROPOLITAN EXPRESS OVERFLOWING DESCRIPTION"),
        )
        .element(12, 10, 0, "ui-grid-cell")
        .attr(12, "list-key", Some("dg"))
        .attr(12, "value", Some("N"))
        .element(13, 10, 0, "ui-grid-cell")
        .attr(13, "list-key", Some("rate"))
        .attr(13, "value", Some("42.00"));
    gc.apply(&mut dg_tree).unwrap();

    let dg_owner = dg_tree.key(1).unwrap();
    let mut dg_scene = make_scene_with_owner(dg_owner);
    let mut dg_targets = HashMap::new();
    let mut dg = DataGridWidget::new(
        dg_owner,
        DataGridPalette::from_wire(dg_tree.node(dg_owner), None),
    );
    dg.sync_from_wire(&dg_tree, &mut dg_scene, &mut dg_targets)
        .expect("sync data-grid");
    dg_scene.layout(360.0, 240.0, 1.0);

    for (col_idx, expected_align) in expected_aligns.iter().enumerate() {
        let hdr_cell = dg_scene
            .node(collection_synth_id(dg_owner, 64 + (col_idx as u64) * 4))
            .unwrap();
        let hdr_text = dg_scene
            .node(collection_synth_id(dg_owner, 64 + (col_idx as u64) * 4 + 1))
            .unwrap();
        let body_cell = dg_scene
            .node(collection_synth_id(
                dg_owner,
                4096 + 1 + (col_idx as u64) * 2,
            ))
            .unwrap();
        let body_text = dg_scene
            .node(collection_synth_id(
                dg_owner,
                4096 + 2 + (col_idx as u64) * 2,
            ))
            .unwrap();

        assert!(hdr_cell.paint_props.clip);
        assert!(body_cell.paint_props.clip);
        assert_eq!(hdr_cell.layout_props.pad.left, 6.0);
        assert_eq!(hdr_cell.layout_props.pad.right, 6.0);
        assert_eq!(body_cell.layout_props.pad.left, 6.0);
        assert_eq!(body_cell.layout_props.pad.right, 6.0);
        assert_eq!(hdr_text.text_props.wrap, TextWrap::Ellipsis);
        assert_eq!(body_text.text_props.wrap, TextWrap::Ellipsis);
        assert_eq!(hdr_text.text_props.align, *expected_align);
        assert_eq!(body_text.text_props.align, *expected_align);
        assert!((hdr_cell.abs_rect.x0 - body_cell.abs_rect.x0).abs() < 0.5);
        assert!((hdr_cell.abs_rect.x1 - body_cell.abs_rect.x1).abs() < 0.5);
        assert!(body_text.abs_rect.x1 <= body_cell.abs_rect.x1 + 0.5);
    }

    // DataGrid default fallback surface must be crisp opaque card surface (never transparent/black).
    let dg_container = dg_scene.node(NodeId(dg_owner as u64)).unwrap();
    assert_eq!(dg_container.paint_props.fill, parse_color("#FFFFFFFF"));
}

#[test]
fn list_view_cell_tone_and_presentation_plain_pill_heat_light_and_dark() {
    for dark in [false, true] {
        let mut tree = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "spec-kind", Some("list-view"))
            .attr(1, "a11y-name", Some("Audit"))
            .attr(
                1,
                "lv-columns",
                Some(
                    "c0,80,40,start,proportional,C0;c1,80,40,start,proportional,C1;c2,80,40,start,proportional,C2;c3,80,40,start,proportional,C3;c4,80,40,start,proportional,C4;c5,80,40,start,proportional,C5",
                ),
            )
            .attr(1, "visible-rows", Some("4"))
            .element(2, 1, 0, "prim-box")
            .attr(2, "spec-kind", Some("collection-theme"))
            .attr(2, "lv-bg", Some(if dark { "#FFFFFF0D" } else { "#FFFFFFB3" }))
            .attr(
                2,
                "lv-text",
                Some(if dark { "#FFFFFFFF" } else { "#000000E4" }),
            )
            .attr(
                2,
                "lv-secondary-text",
                Some(if dark { "#FFFFFFC5" } else { "#0000009E" }),
            )
            .attr(2, "lv-pill-color", Some("#6E56CFFF"));

        // Row 0: Plain presentation across all 6 tones.
        c.element(10, 1, 0, "ui-list-row")
            .attr(10, "list-key", Some("plain"));
        let tones = [
            "primary",
            "secondary",
            "accent",
            "positive",
            "warning",
            "critical",
        ];
        for (i, tone) in tones.iter().enumerate() {
            let cid = 100 + (i as u32) * 2;
            c.element(cid, 10, 0, "ui-list-cell")
                .attr(cid, "list-key", Some(&format!("c{i}")))
                .attr(cid, "cell-tone", Some(tone))
                .attr(cid, "cell-presentation", Some("plain"))
                .text(cid + 1, cid, 0, tone);
        }

        // Row 1: Pill presentation across tones.
        c.element(20, 1, 0, "ui-list-row")
            .attr(20, "list-key", Some("pills"));
        for (i, tone) in tones.iter().enumerate() {
            let cid = 200 + (i as u32) * 2;
            c.element(cid, 20, 0, "ui-list-cell")
                .attr(cid, "list-key", Some(&format!("c{i}")))
                .attr(cid, "cell-tone", Some(tone))
                .attr(cid, "cell-presentation", Some("pill"))
                .text(cid + 1, cid, 0, tone);
        }

        // Row 2: Heat 1..=6 presentation.
        c.element(30, 1, 0, "ui-list-row")
            .attr(30, "list-key", Some("heat"));
        for i in 0..6u32 {
            let cid = 300 + i * 2;
            c.element(cid, 30, 0, "ui-list-cell")
                .attr(cid, "list-key", Some(&format!("c{i}")))
                .attr(cid, "cell-tone", Some("primary"))
                .attr(cid, "cell-presentation", Some(&format!("heat-{}", i + 1)))
                .text(cid + 1, cid, 0, &format!("{}", (i + 1) * 10));
        }

        c.apply(&mut tree).unwrap();
        let owner = tree.key(1).unwrap();
        let mut scene = make_scene_with_owner(owner);
        let mut targets = HashMap::new();
        let mut lv = ListViewWidget::new(owner, ListViewPalette::from_wire(tree.node(owner), None));
        lv.sync_from_wire(&tree, &mut scene, &mut targets)
            .expect("sync styled list-view");

        // Dark mode with translucent #FFFFFF0D upgrades to crisp #20222AFF card surface.
        let container = scene.node(NodeId(owner as u64)).unwrap();
        if dark {
            assert_eq!(container.paint_props.fill, parse_color("#20222AFF"));
        }

        // Row 0: Plain semantic colors are distinct across primary, accent, positive, warning, critical.
        let plain_colors: Vec<_> = (0..6u64)
            .map(|col| {
                scene
                    .node(collection_synth_id(owner, 4096 + 3 + col * 2))
                    .unwrap()
                    .text_props
                    .color
            })
            .collect();
        assert_ne!(plain_colors[0], plain_colors[2], "accent != primary");
        assert_ne!(plain_colors[0], plain_colors[3], "positive != primary");
        assert_ne!(plain_colors[0], plain_colors[4], "warning != primary");
        assert_ne!(plain_colors[0], plain_colors[5], "critical != primary");
        assert_ne!(plain_colors[3], plain_colors[4], "positive != warning");
        assert_ne!(plain_colors[4], plain_colors[5], "warning != critical");

        // Row 1: Pill cells wrap text inside a rounded, clipped pill box with distinct tone fills.
        let mut pill_fills = Vec::new();
        for col in 0..6u64 {
            let cell_box = scene
                .node(collection_synth_id(owner, 4096 + 128 + 2 + col * 2))
                .unwrap();
            assert_eq!(cell_box.children.len(), 1);
            let pill_node = scene.node(cell_box.children[0]).unwrap();
            assert_eq!(pill_node.kind, NodeKind::Box);
            assert_eq!(pill_node.paint_props.radius, 4.0);
            assert!(pill_node.paint_props.clip);
            let fill = pill_node.paint_props.fill.expect("pill fill");
            assert_eq!(fill.to_rgba8().a, 255);
            pill_fills.push(fill);
        }
        // Accent, Positive, Warning, Critical, Secondary all have distinct pill fills.
        assert_ne!(pill_fills[2], pill_fills[3]);
        assert_ne!(pill_fills[3], pill_fills[4]);
        assert_ne!(pill_fills[4], pill_fills[5]);
        assert_ne!(pill_fills[1], pill_fills[2]);

        // Row 2: Heat 1..=6 produces 6 strictly distinct progressive fills + high-contrast ink.
        let mut heat_fills = Vec::new();
        let mut heat_inks = Vec::new();
        for col in 0..6u64 {
            let cell_box = scene
                .node(collection_synth_id(owner, 4096 + 2 * 128 + 2 + col * 2))
                .unwrap();
            let heat_node = scene.node(cell_box.children[0]).unwrap();
            assert_eq!(heat_node.kind, NodeKind::Box);
            assert_eq!(heat_node.paint_props.radius, 3.0);
            heat_fills.push(heat_node.paint_props.fill.expect("heat fill"));
            let text_node = scene.node(heat_node.children[0]).unwrap();
            heat_inks.push(text_node.text_props.color);
        }
        for i in 0..5 {
            assert_ne!(
                heat_fills[i],
                heat_fills[i + 1],
                "heat-{} and heat-{} must have distinct fills (dark={dark})",
                i + 1,
                i + 2
            );
        }
        if !dark {
            // Light mode heat-1 is light pastel (dark ink) and heat-6 is deep iris (white ink).
            assert_eq!(heat_inks[0], parse_color("#18181BFF").unwrap());
            assert_eq!(heat_inks[5], parse_color("#FFFFFFFF").unwrap());
        } else {
            // Dark mode iris heat cells switch to white ink for contrast.
            assert_eq!(heat_inks[5], parse_color("#FFFFFFFF").unwrap());
        }
    }
}

#[test]
fn data_grid_cell_tone_and_presentation_pill_and_heat_styling() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "a11y-name", Some("Heatmap"))
        .attr(
            1,
            "dg-columns",
            Some(
                "zone\u{001F}120\u{001F}start\u{001F}fixed\u{001F}Zone\u{001E}w1\u{001F}60\u{001F}end\u{001F}fixed\u{001F}1\u{001E}w6\u{001F}60\u{001F}end\u{001F}fixed\u{001F}800",
            ),
        )
        .attr(1, "visible-rows", Some("3"))
        .element(2, 1, 0, "prim-box")
        .attr(2, "spec-kind", Some("grid-theme"))
        .attr(2, "dg-cell-focus-border", Some("#6E56CFFF"))
        .element(10, 1, 0, "ui-grid-row")
        .attr(10, "list-key", Some("z1"))
        .element(11, 10, 0, "ui-grid-cell")
        .attr(11, "list-key", Some("zone"))
        .attr(11, "value", Some("TOTAL"))
        .attr(11, "cell-tone", Some("accent"))
        .attr(11, "cell-presentation", Some("pill"))
        .element(12, 10, 0, "ui-grid-cell")
        .attr(12, "list-key", Some("w1"))
        .attr(12, "value", Some("12.40"))
        .attr(12, "cell-presentation", Some("heat-1"))
        .element(13, 10, 0, "ui-grid-cell")
        .attr(13, "list-key", Some("w6"))
        .attr(13, "value", Some("89.00"))
        .attr(13, "cell-presentation", Some("heat-6"));
    c.apply(&mut tree).unwrap();

    let owner = tree.key(1).unwrap();
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree.node(owner), None));
    grid.sync_from_wire(&tree, &mut scene, &mut targets)
        .expect("sync styled data-grid");

    let zone_cell = scene.node(collection_synth_id(owner, 4096 + 1)).unwrap();
    let zone_pill = scene.node(zone_cell.children[0]).unwrap();
    assert_eq!(zone_pill.kind, NodeKind::Box);
    assert_eq!(zone_pill.paint_props.radius, 4.0);
    assert!(zone_pill.paint_props.fill.is_some());

    let w1_cell = scene.node(collection_synth_id(owner, 4096 + 3)).unwrap();
    let w6_cell = scene.node(collection_synth_id(owner, 4096 + 5)).unwrap();
    let w1_heat = scene.node(w1_cell.children[0]).unwrap();
    let w6_heat = scene.node(w6_cell.children[0]).unwrap();
    assert_ne!(w1_heat.paint_props.fill, w6_heat.paint_props.fill);
    let w6_text = scene.node(w6_heat.children[0]).unwrap();
    assert_eq!(w6_text.text_props.color, parse_color("#FFFFFFFF").unwrap());
}

#[test]
fn tree_view_parses_command_icon_glyphs_ellipsizes_labels_and_paints_card_surface() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("tree-view"))
        .attr(1, "a11y-name", Some("Workspace"))
        .attr(1, "spec-selected", Some("home"))
        .attr(1, "visible-rows", Some("6"))
        .element(10, 1, 0, "ui-tree-node")
        .attr(10, "key", Some("home"))
        .attr(10, "label", Some("Home"))
        .attr(10, "parent", Some(""))
        .attr(10, "expanded", Some("true"))
        .attr(10, "command-icon", Some("glyph:e80f"))
        .element(11, 1, 0, "ui-tree-node")
        .attr(11, "key", Some("warn"))
        .attr(
            11,
            "label",
            Some("wattle_road_consignments_super_long_workbook_2026.xlsx"),
        )
        .attr(11, "parent", Some("1home"))
        .attr(11, "expanded", Some("false"))
        .attr(11, "command-icon", Some("glyph:E7BA"))
        .element(12, 1, 0, "ui-tree-node")
        .attr(12, "key", Some("plain"))
        .attr(12, "label", Some("Plain Leaf"))
        .attr(12, "parent", Some("1home"))
        .attr(12, "expanded", Some("false"))
        .attr(12, "command-icon", Some(""));
    c.apply(&mut tree).unwrap();

    let owner = tree.key(1).unwrap();
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut tv = TreeViewWidget::new(owner, TreeViewPalette::from_wire(tree.node(owner), None));
    tv.sync_from_wire(&tree, &mut scene, &mut targets)
        .expect("sync tree with icons");
    scene.layout(200.0, 240.0, 1.0);

    // Parsed icon glyphs.
    assert_eq!(tv.visible_rows[0].icon_glyph, Some('\u{E80F}'));
    assert_eq!(tv.visible_rows[1].icon_glyph, Some('\u{E7BA}'));
    assert_eq!(tv.visible_rows[2].icon_glyph, None);

    // Row 0 icon node at base + 5 uses Segoe Fluent Icons with U+E80F.
    let home_icon = scene
        .node(collection_synth_id(owner, 4096 + 5))
        .expect("home icon node");
    assert_eq!(home_icon.kind, NodeKind::Text);
    assert_eq!(home_icon.text_props.font_family, "Segoe Fluent Icons");
    assert_eq!(home_icon.text_props.font_size, 14.0);
    assert_eq!(home_icon.text_content, "\u{E80F}");
    assert!(home_icon.a11y.hidden);

    // Row 1 warning icon U+E7BA gets warning ink (distinct from standard icon color).
    let warn_icon = scene
        .node(collection_synth_id(owner, 4096 + 128 + 5))
        .expect("warn icon node");
    assert_eq!(warn_icon.text_content, "\u{E7BA}");
    assert_ne!(warn_icon.text_props.color, home_icon.text_props.color);

    // Row 2 has no icon -> icon node not materialized.
    assert!(
        scene
            .node(collection_synth_id(owner, 4096 + 2 * 128 + 5))
            .is_none()
    );

    // Long filename label clips and ellipsizes cleanly inside the 200 DIP row.
    let home_row = scene.node(collection_synth_id(owner, 4096)).unwrap();
    let home_pill = scene.node(collection_synth_id(owner, 4096 + 1)).unwrap();
    assert!(
        (home_pill.abs_rect.x0 - home_row.abs_rect.x0 - 4.0).abs() < 0.5,
        "selection pill must be inset 4 DIP from row left edge, got {}",
        home_pill.abs_rect.x0 - home_row.abs_rect.x0
    );
    assert_eq!(home_row.layout_props.gap, 4.0);
    assert_eq!(home_row.layout_props.pad.right, 6.0);

    let warn_row = scene.node(collection_synth_id(owner, 4096 + 128)).unwrap();
    let warn_label = scene
        .node(collection_synth_id(owner, 4096 + 128 + 4))
        .unwrap();
    assert_eq!(warn_label.text_props.wrap, TextWrap::Ellipsis);
    assert!(warn_label.paint_props.clip);
    assert!(warn_label.abs_rect.x1 <= warn_row.abs_rect.x1 + 0.5);

    // TreeView container upgrades transparent default bg/border to subtle Fluent 2 card + 1px border.
    let container = scene.node(NodeId(owner as u64)).unwrap();
    assert!(
        container
            .paint_props
            .fill
            .is_some_and(|c| c.to_rgba8().a > 0)
    );
    assert!(
        container
            .paint_props
            .border_color
            .is_some_and(|c| c.to_rgba8().a > 0)
    );
    assert_eq!(container.paint_props.border_width.top, 1.0);
}

#[test]
fn collections_project_vertical_and_horizontal_scrollbar_thumbs_only_on_overflow() {
    // 1. ListView: fits vertically & horizontally -> no scrollbars.
    let mut fit_tree = WireTree::new();
    let mut fc = Commands::new();
    fc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(1, "lv-columns", Some("a,100,40,start,proportional,A"))
        .attr(1, "visible-rows", Some("5"))
        .element(10, 1, 0, "ui-list-row")
        .attr(10, "list-key", Some("r0"))
        .attr(10, "label", Some("Only Row"));
    fc.apply(&mut fit_tree).unwrap();
    let fit_owner = fit_tree.key(1).unwrap();
    let mut fit_scene = make_scene_with_owner(fit_owner);
    fit_scene.layout(400.0, 300.0, 1.0);
    let mut fit_targets = HashMap::new();
    let mut fit_lv = ListViewWidget::new(
        fit_owner,
        ListViewPalette::from_wire(fit_tree.node(fit_owner), None),
    );
    fit_lv
        .sync_from_wire(&fit_tree, &mut fit_scene, &mut fit_targets)
        .unwrap();
    let vthumb_slot = 8;
    let hthumb_slot = 9;
    assert!(
        fit_scene
            .node(collection_synth_id(fit_owner, vthumb_slot))
            .is_none(),
        "no vertical scrollbar when rows fit"
    );
    assert!(
        fit_scene
            .node(collection_synth_id(fit_owner, hthumb_slot))
            .is_none(),
        "no horizontal scrollbar when columns fit"
    );

    // 2. ListView: overflows BOTH vertically (20 rows in 4-row viewport) and horizontally
    //    (8 x 120 = 960 DIPs in 360 DIP viewport) -> both thumbs appear with pick=none & a11y-hidden!
    let mut ov_tree = WireTree::new();
    let mut oc = Commands::new();
    let cols_spec = (0..8)
        .map(|i| format!("c{i},120,60,end,tabular,Col{i}"))
        .collect::<Vec<_>>()
        .join(";");
    oc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(1, "lv-columns", Some(&cols_spec))
        .attr(1, "visible-rows", Some("4"));
    for i in 0..20u32 {
        oc.element(10 + i, 1, 0, "ui-list-row")
            .attr(10 + i, "list-key", Some(&format!("r{i}")))
            .attr(10 + i, "label", Some(&format!("Row {i}")));
    }
    oc.apply(&mut ov_tree).unwrap();
    let ov_owner = ov_tree.key(1).unwrap();
    let mut ov_scene = make_scene_with_owner(ov_owner);
    ov_scene.layout(360.0, 260.0, 1.0);
    let mut ov_targets = HashMap::new();
    let mut ov_lv = ListViewWidget::new(
        ov_owner,
        ListViewPalette::from_wire(ov_tree.node(ov_owner), None),
    );
    ov_lv
        .sync_from_wire(&ov_tree, &mut ov_scene, &mut ov_targets)
        .unwrap();
    ov_scene.layout(360.0, 260.0, 1.0);

    let vthumb = ov_scene
        .node(collection_synth_id(ov_owner, vthumb_slot))
        .expect("vertical scrollbar thumb on overflow");
    assert_eq!(vthumb.input_props.pick, PickMode::None);
    assert!(vthumb.a11y.hidden);
    assert_eq!(vthumb.paint_props.radius, 2.0);
    let initial_top = vthumb.abs_rect.y0;

    let hthumb = ov_scene
        .node(collection_synth_id(ov_owner, hthumb_slot))
        .expect("horizontal scrollbar thumb on wide columns");
    assert_eq!(hthumb.input_props.pick, PickMode::None);
    assert!(hthumb.a11y.hidden);
    assert_eq!(hthumb.paint_props.radius, 2.0);

    // Scrolling down moves the vertical thumb downward proportionally.
    ov_lv.set_viewport(320.0, 128.0, &mut ov_scene, &mut ov_targets);
    ov_scene.layout(360.0, 260.0, 1.0);
    let moved_top = ov_scene
        .node(collection_synth_id(ov_owner, vthumb_slot))
        .unwrap()
        .abs_rect
        .y0;
    assert!(
        moved_top > initial_top + 10.0,
        "vertical thumb should track scroll offset: initial={initial_top} moved={moved_top}"
    );

    // 3. TreeView vertical scrollbar appears on overflow and vanishes when rows fit.
    let mut tv_tree = WireTree::new();
    let mut tc = Commands::new();
    tc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("tree-view"))
        .attr(1, "visible-rows", Some("3"));
    for i in 0..10u32 {
        tc.element(10 + i, 1, 0, "ui-tree-node")
            .attr(10 + i, "key", Some(&format!("k{i}")))
            .attr(10 + i, "label", Some(&format!("Node {i}")))
            .attr(10 + i, "parent", Some(""));
    }
    tc.apply(&mut tv_tree).unwrap();
    let tv_owner = tv_tree.key(1).unwrap();
    let mut tv_scene = make_scene_with_owner(tv_owner);
    let mut tv_targets = HashMap::new();
    let mut tv = TreeViewWidget::new(
        tv_owner,
        TreeViewPalette::from_wire(tv_tree.node(tv_owner), None),
    );
    tv.sync_from_wire(&tv_tree, &mut tv_scene, &mut tv_targets)
        .unwrap();
    assert!(
        tv_scene
            .node(collection_synth_id(tv_owner, vthumb_slot))
            .is_some(),
        "tree-view must show vertical scrollbar thumb on overflow"
    );
    tv.set_viewport(0.0, 400.0, &mut tv_scene, &mut tv_targets);
    assert!(
        tv_scene
            .node(collection_synth_id(tv_owner, vthumb_slot))
            .is_none(),
        "tree-view vertical scrollbar must vanish when all rows fit"
    );

    // 4. Vertical scrollbar reserves an 8 DIP right gutter on header & rows so right-edge
    //    cells/pills never collide with the scrollbar thumb while keeping header/body aligned.
    let mut gutter_tree = WireTree::new();
    let mut gtc = Commands::new();
    gtc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(
            1,
            "lv-columns",
            Some("name,fill,80,start,proportional,Name;issues,90,60,end,proportional,Issues"),
        )
        .attr(1, "visible-rows", Some("3"));
    for i in 0..10u32 {
        let rid = 20 + i * 5;
        gtc.element(rid, 1, 0, "ui-list-row")
            .attr(rid, "list-key", Some(&format!("r{i}")))
            .element(rid + 1, rid, 0, "ui-list-cell")
            .attr(rid + 1, "list-key", Some("name"))
            .text(rid + 2, rid + 1, 0, &format!("Row {i}"))
            .element(rid + 3, rid, 0, "ui-list-cell")
            .attr(rid + 3, "list-key", Some("issues"))
            .attr(rid + 3, "cell-tone", Some("warning"))
            .attr(rid + 3, "cell-presentation", Some("pill"))
            .text(rid + 4, rid + 3, 0, "2 issues");
    }
    gtc.apply(&mut gutter_tree).unwrap();
    let g_owner = gutter_tree.key(1).unwrap();
    let mut g_scene = make_scene_with_owner(g_owner);
    g_scene.layout(360.0, 200.0, 1.0);
    let mut g_targets = HashMap::new();
    let mut g_lv = ListViewWidget::new(
        g_owner,
        ListViewPalette::from_wire(gutter_tree.node(g_owner), None),
    );
    g_lv.sync_from_wire(&gutter_tree, &mut g_scene, &mut g_targets)
        .unwrap();
    g_scene.layout(360.0, 200.0, 1.0);

    let g_header = g_scene.node(collection_synth_id(g_owner, 1)).unwrap();
    let g_row0 = g_scene.node(collection_synth_id(g_owner, 4096)).unwrap();
    assert_eq!(g_header.layout_props.pad.right, 8.0);
    assert_eq!(g_row0.layout_props.pad.right, 8.0);
    let g_hdr_last = g_scene.node(collection_synth_id(g_owner, 64 + 4)).unwrap();
    let g_body_last = g_scene
        .node(collection_synth_id(g_owner, 4096 + 2 + 2))
        .unwrap();
    let g_vthumb = g_scene
        .node(collection_synth_id(g_owner, vthumb_slot))
        .expect("vthumb present");
    assert!((g_hdr_last.abs_rect.x1 - g_body_last.abs_rect.x1).abs() < 0.5);
    assert!(
        g_body_last.abs_rect.x1 <= g_vthumb.abs_rect.x0 + 0.5,
        "rightmost cell must clear vertical scrollbar thumb: cell.x1={} thumb.x0={}",
        g_body_last.abs_rect.x1,
        g_vthumb.abs_rect.x0
    );
}

#[test]
fn datagrid_horizontal_scrollbar_reserves_track_below_rows_on_compact_viewport() {
    // Reproduce 06-profile-unified heatmap DataGrid: compact height (72 DIP = 36 header + 36 body)
    // and horizontal overflow (8 x 100 = 800 DIP across a 420 DIP container).
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    let cols_spec = (0..8)
        .map(|i| format!("c{i}\u{001F}100\u{001F}start\u{001F}fixed\u{001F}Col{i}"))
        .collect::<Vec<_>>()
        .join("\u{001E}");
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "height", Some("fixed:72"))
        .attr(1, "dg-columns", Some(&cols_spec));
    for r in 0..6u32 {
        let rid = 20 + r * 20;
        c.element(rid, 1, 0, "ui-grid-row")
            .attr(rid, "grid-key", Some(&format!("r{r}")));
        for col in 0..8u32 {
            let cid = rid + 1 + col * 2;
            c.element(cid, rid, 0, "ui-grid-cell")
                .attr(cid, "grid-col", Some(&format!("c{col}")))
                .text(cid + 1, cid, 0, &format!("MEL -> DRW {r}:{col}"));
        }
    }
    c.apply(&mut tree).unwrap();

    let owner = tree.key(1).unwrap();
    let mut scene = make_scene_with_owner(owner);
    scene.layout(420.0, 200.0, 1.0);
    let mut targets = HashMap::new();
    let mut dg = DataGridWidget::new(owner, DataGridPalette::from_wire(tree.node(owner), None));
    dg.sync_from_wire(&tree, &mut scene, &mut targets).unwrap();
    scene.layout(420.0, 200.0, 1.0);
    if dg.sync_laid_out_viewport(&mut scene, &mut targets) {
        scene.layout(420.0, 200.0, 1.0);
    }

    let scroll_node = scene
        .node(dg.scroll_node_id())
        .expect("grid scroll viewport");
    let htrack_node = scene
        .node(collection_synth_id(owner, 10))
        .expect("horizontal scrollbar track");
    let hthumb_node = scene
        .node(collection_synth_id(owner, 9))
        .expect("horizontal scrollbar thumb");
    let vthumb_node = scene
        .node(collection_synth_id(owner, 8))
        .expect("vertical scrollbar thumb");

    // Horizontal scrollbar track reserves 10 DIP strictly BELOW the clipped rows viewport,
    // so the thumb never paints over row 1 (`MEL -> DRW`).
    assert_eq!(htrack_node.abs_rect.height(), 10.0);
    assert!(
        scroll_node.abs_rect.y1 <= htrack_node.abs_rect.y0 + 0.5,
        "rows clip rect must end at or above hscroll track: scroll.y1={} track.y0={}",
        scroll_node.abs_rect.y1,
        htrack_node.abs_rect.y0
    );
    assert!(
        scroll_node.abs_rect.y1 <= hthumb_node.abs_rect.y0 + 0.5,
        "hscroll thumb must sit strictly below rows clip rect: scroll.y1={} thumb.y0={}",
        scroll_node.abs_rect.y1,
        hthumb_node.abs_rect.y0
    );
    assert!(
        vthumb_node.abs_rect.y1 <= htrack_node.abs_rect.y0 + 0.5,
        "vscroll thumb must stop above hscroll track: vthumb.y1={} track.y0={}",
        vthumb_node.abs_rect.y1,
        htrack_node.abs_rect.y0
    );
}

// =============================================================================
// 8. Phase 4a: Stable RuntimeIds, Header/Cell/Editor UIA, Multi-Cell Select,
//    TreeGrid, RealizeRow, and Lock-Free VirtualCollectionSnapshot
// =============================================================================

#[test]
fn data_grid_and_list_view_preserve_stable_node_ids_and_keys_across_sort_and_retire_without_reuse()
{
    // --- DataGrid ---
    let initial_rows = [
        GridRowSpec {
            key: "paper",
            cells: [("Paper", false, ""), ("5", false, ""), ("4", true, "")],
        },
        GridRowSpec {
            key: "labels",
            cells: [("Labels", false, ""), ("3", false, ""), ("2", true, "")],
        },
        GridRowSpec {
            key: "tape",
            cells: [("Tape", false, ""), ("8", false, ""), ("8", true, "")],
        },
    ];
    let (tree0, owner) = build_grid_wire(true, &initial_rows);
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree0.node(owner), None));
    grid.sync_from_wire(&tree0, &mut scene, &mut targets)
        .expect("initial grid sync");

    let paper_slot = grid.row_slot("paper").expect("paper slot");
    let labels_slot = grid.row_slot("labels").expect("labels slot");
    let tape_slot = grid.row_slot("tape").expect("tape slot");
    assert_eq!((paper_slot, labels_slot, tape_slot), (0, 1, 2));

    let labels_row_id = grid.row_node_id("labels").unwrap();
    let labels_cell_id = grid.cell_node_id("labels", 2).unwrap();
    let paper_row_id = grid.row_node_id("paper").unwrap();
    let paper_cell_id = grid.cell_node_id("paper", 2).unwrap();
    let grid_container = grid.a11y_container_node_id();
    let expected_labels_row_key =
        crate::scene::uia_ext::virtual_row_stable_key(grid_container, labels_slot);
    let expected_labels_cell_key =
        crate::scene::uia_ext::virtual_cell_stable_key(grid_container, labels_slot, 2);
    assert_eq!(
        scene
            .node(labels_row_id)
            .unwrap()
            .a11y
            .stable_key
            .as_deref(),
        Some(expected_labels_row_key.as_str())
    );
    assert_eq!(
        scene
            .node(labels_cell_id)
            .unwrap()
            .a11y
            .stable_key
            .as_deref(),
        Some(expected_labels_cell_key.as_str())
    );
    assert_eq!(scene.node(labels_row_id).unwrap().a11y.row_index, Some(1));

    // Reorder / reverse rows -> surviving rows keep exact NodeId & a11y-stable-key while row_index updates!
    let reversed = [
        initial_rows[2].clone_spec(),
        initial_rows[0].clone_spec(),
        initial_rows[1].clone_spec(),
    ];
    let (tree_rev, _) = build_grid_wire(true, &reversed);
    grid.sync_from_wire(&tree_rev, &mut scene, &mut targets)
        .expect("reversed grid sync");
    assert_eq!(grid.row_slot("labels"), Some(labels_slot));
    assert_eq!(grid.row_node_id("labels"), Some(labels_row_id));
    assert_eq!(grid.cell_node_id("labels", 2), Some(labels_cell_id));
    assert_eq!(
        scene
            .node(labels_row_id)
            .unwrap()
            .a11y
            .stable_key
            .as_deref(),
        Some(expected_labels_row_key.as_str())
    );
    assert_eq!(scene.node(labels_row_id).unwrap().a11y.row_index, Some(2));
    assert_eq!(scene.node(labels_cell_id).unwrap().a11y.row_index, Some(2));

    // Retire `"paper"` -> its old NodeIds are removed from Scene, and re-adding or adding a new row
    // NEVER reuses slot 0!
    let without_paper = [initial_rows[2].clone_spec(), initial_rows[1].clone_spec()];
    let (tree_no_paper, _) = build_grid_wire(true, &without_paper);
    grid.sync_from_wire(&tree_no_paper, &mut scene, &mut targets)
        .expect("retired paper sync");
    assert_eq!(grid.row_slot("paper"), None);
    assert!(scene.node(paper_row_id).is_none());
    assert!(scene.node(paper_cell_id).is_none());

    let readded_paper = [
        initial_rows[2].clone_spec(),
        initial_rows[1].clone_spec(),
        initial_rows[0].clone_spec(),
    ];
    let (tree_readded, _) = build_grid_wire(true, &readded_paper);
    grid.sync_from_wire(&tree_readded, &mut scene, &mut targets)
        .expect("readded paper sync");
    let new_paper_slot = grid.row_slot("paper").expect("new paper slot");
    assert_ne!(
        new_paper_slot, paper_slot,
        "retired slot must never be reused"
    );
    assert!(new_paper_slot > tape_slot);
    assert!(scene.node(paper_row_id).is_none());
    assert!(scene.node(grid.row_node_id("paper").unwrap()).is_some());

    // --- ListView ---
    let build_lv = |keys: &[(&str, &str)]| -> (WireTree, usize) {
        let mut wt = WireTree::new();
        let mut c = Commands::new();
        c.element(1, 0, 0, "prim-box")
            .attr(1, "spec-kind", Some("list-view"))
            .attr(1, "a11y-name", Some("Report"))
            .attr(
                1,
                "lv-columns",
                Some(
                    "title,fill,80,start,proportional,Title;status,80,40,start,proportional,Status",
                ),
            )
            .attr(1, "visible-rows", Some("5"));
        for (i, &(k, title)) in keys.iter().enumerate() {
            let rid = 10 + (i as u32) * 5;
            c.element(rid, 1, 0, "ui-list-row")
                .attr(rid, "list-key", Some(k))
                .element(rid + 1, rid, 0, "ui-list-cell")
                .attr(rid + 1, "list-key", Some("title"))
                .text(rid + 2, rid + 1, 0, title)
                .element(rid + 3, rid, 0, "ui-list-cell")
                .attr(rid + 3, "list-key", Some("status"))
                .text(rid + 4, rid + 3, 0, "Open");
        }
        c.apply(&mut wt).unwrap();
        let o = wt.key(1).unwrap();
        (wt, o)
    };
    let (lv_tree0, lv_owner) = build_lv(&[("a", "Alpha"), ("b", "Beta")]);
    let mut lv_scene = make_scene_with_owner(lv_owner);
    let mut lv_targets = HashMap::new();
    let mut lv = ListViewWidget::new(
        lv_owner,
        ListViewPalette::from_wire(lv_tree0.node(lv_owner), None),
    );
    lv.sync_from_wire(&lv_tree0, &mut lv_scene, &mut lv_targets)
        .unwrap();
    let slot_a = lv.row_slot("a").unwrap();
    let slot_b = lv.row_slot("b").unwrap();
    let row_b_id = collection_synth_id(lv_owner, 4096 + u64::from(slot_b) * 128);
    let cell_b0_id = collection_synth_id(lv_owner, 4096 + u64::from(slot_b) * 128 + 2);
    let lv_container = lv.a11y_container_node_id();
    let expected_lv_row_b_key = crate::scene::uia_ext::virtual_row_stable_key(lv_container, slot_b);
    let expected_lv_cell_b0_key =
        crate::scene::uia_ext::virtual_cell_stable_key(lv_container, slot_b, 0);
    assert_eq!(
        lv_scene.node(row_b_id).unwrap().a11y.stable_key.as_deref(),
        Some(expected_lv_row_b_key.as_str())
    );
    assert_eq!(
        lv_scene
            .node(cell_b0_id)
            .unwrap()
            .a11y
            .stable_key
            .as_deref(),
        Some(expected_lv_cell_b0_key.as_str())
    );

    // Reverse ListView -> `"b"` keeps exact slot & NodeId, `"a"` retires cleanly without reuse.
    let (lv_tree1, _) = build_lv(&[("b", "Beta"), ("a", "Alpha")]);
    lv.sync_from_wire(&lv_tree1, &mut lv_scene, &mut lv_targets)
        .unwrap();
    assert_eq!(lv.row_slot("b"), Some(slot_b));
    assert_eq!(lv.row_slot("a"), Some(slot_a));
    assert_eq!(lv_scene.node(row_b_id).unwrap().a11y.row_index, Some(0));

    let (lv_tree2, _) = build_lv(&[("b", "Beta")]);
    lv.sync_from_wire(&lv_tree2, &mut lv_scene, &mut lv_targets)
        .unwrap();
    assert_eq!(lv.row_slot("a"), None);
    let old_a_id = collection_synth_id(lv_owner, 4096 + u64::from(slot_a) * 128);
    assert!(lv_scene.node(old_a_id).is_none());

    let (lv_tree3, _) = build_lv(&[("b", "Beta"), ("a", "Alpha")]);
    lv.sync_from_wire(&lv_tree3, &mut lv_scene, &mut lv_targets)
        .unwrap();
    assert_ne!(lv.row_slot("a"), Some(slot_a));
}

#[test]
fn header_role_row_names_multiselectable_cell_focus_and_inline_editor_uia_fidelity() {
    // 1. ListView header bar exposes `a11y-role="header"`.
    let mut lv_tree = WireTree::new();
    let mut lc = Commands::new();
    lc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(1, "a11y-name", Some("Titles"))
        .attr(
            1,
            "lv-columns",
            Some("title,fill,80,start,proportional,Title;status,80,40,start,proportional,Status"),
        )
        .element(10, 1, 0, "ui-list-row")
        .attr(10, "list-key", Some("t1"))
        .attr(10, "label", Some("Dune"));
    lc.apply(&mut lv_tree).unwrap();
    let lv_owner = lv_tree.key(1).unwrap();
    let mut lv_scene = make_scene_with_owner(lv_owner);
    let mut lv_targets = HashMap::new();
    let mut lv = ListViewWidget::new(
        lv_owner,
        ListViewPalette::from_wire(lv_tree.node(lv_owner), None),
    );
    lv.sync_from_wire(&lv_tree, &mut lv_scene, &mut lv_targets)
        .unwrap();
    let lv_header = lv_scene.node(collection_synth_id(lv_owner, 1)).unwrap();
    assert_eq!(lv_header.a11y.role, Some(A11yRole::Header));

    // 2. DataGrid header bar, multiselectable container, row a11y-name (+ fallback),
    //    focusable cells, F2 editor a11y-name/description/invalid, and Escape focus restore!
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "a11y-name", Some("Stock counts"))
        .attr(
            1,
            "dg-columns",
            Some(
                "item\u{001F}100\u{001F}start\u{001F}fixed\u{001F}Item\u{001E}expected\u{001F}80\u{001F}end\u{001F}fixed\u{001F}Expected\u{001E}counted\u{001F}80\u{001F}end\u{001F}sortable\u{001F}Counted",
            ),
        )
        .attr(1, "visible-rows", Some("4"))
        .element(10, 1, 0, "ui-grid-row")
        .attr(10, "list-key", Some("paper"))
        .element(11, 10, 0, "ui-grid-cell")
        .attr(11, "list-key", Some("item"))
        .attr(11, "value", Some("Paper"))
        .attr(11, "editable", Some("false"))
        .element(12, 10, 0, "ui-grid-cell")
        .attr(12, "list-key", Some("expected"))
        .attr(12, "value", Some("5"))
        .attr(12, "editable", Some("false"))
        .element(13, 10, 0, "ui-grid-cell")
        .attr(13, "list-key", Some("counted"))
        .attr(13, "value", Some("7"))
        .attr(13, "editable", Some("true"))
        .attr(13, "feedback", Some("Enter a whole number."))
        .element(20, 1, 0, "ui-grid-row")
        .attr(20, "list-key", Some("blank"))
        .element(21, 20, 0, "ui-grid-cell")
        .attr(21, "list-key", Some("item"))
        .attr(21, "value", Some(""))
        .element(22, 20, 0, "ui-grid-cell")
        .attr(22, "list-key", Some("expected"))
        .attr(22, "value", Some(""))
        .element(23, 20, 0, "ui-grid-cell")
        .attr(23, "list-key", Some("counted"))
        .attr(23, "value", Some(""));
    c.apply(&mut tree).unwrap();

    let owner = tree.key(1).unwrap();
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree.node(owner), None));
    grid.sync_from_wire(&tree, &mut scene, &mut targets)
        .unwrap();

    let grid_node = scene.node(NodeId(owner as u64)).unwrap();
    assert!(grid_node.a11y.multiselectable);
    let dg_header = scene.node(collection_synth_id(owner, 1)).unwrap();
    assert_eq!(dg_header.a11y.role, Some(A11yRole::Header));

    let paper_row = scene.node(grid.row_node_id("paper").unwrap()).unwrap();
    assert_eq!(paper_row.a11y.name.as_deref(), Some("Paper"));
    let blank_row = scene.node(grid.row_node_id("blank").unwrap()).unwrap();
    assert_eq!(blank_row.a11y.name.as_deref(), Some("Row 2"));

    let counted_cell_id = grid.cell_node_id("paper", 2).unwrap();
    let counted_cell = scene.node(counted_cell_id).unwrap();
    assert!(counted_cell.input_props.focusable);
    assert!(counted_cell.a11y.actions.select);
    assert!(counted_cell.a11y.actions.add_to_selection);
    assert!(counted_cell.a11y.actions.remove_from_selection);
    assert!(counted_cell.a11y.actions.focus);
    assert!(counted_cell.a11y.actions.click);
    assert!(counted_cell.a11y.actions.set_value);

    // Focus `counted_cell_id` directly, press F2 -> editor opens as child of `counted_cell_id`.
    assert!(scene.set_focus(Some(counted_cell_id)));
    assert_eq!(scene.focused(), Some(counted_cell_id));
    let _ = grid.handle_key_down(
        &SceneKey::Named("F2".to_owned()),
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    let editor_id = grid.inline_editor_node_id();
    assert_eq!(scene.focused(), Some(editor_id));
    let editor = scene.node(editor_id).unwrap();
    assert_eq!(editor.parent, Some(counted_cell_id));
    assert_eq!(editor.a11y.name.as_deref(), Some("Counted"));
    assert_eq!(
        editor.a11y.description.as_deref(),
        Some("Enter a whole number.")
    );
    assert!(editor.a11y.invalid);

    // Updating editor draft keeps cell's committed `a11y-value-text` untouched (`"7"`).
    assert!(grid.update_editor_draft("9", &mut scene));
    assert_eq!(scene.node(editor_id).unwrap().text_edit_props.value, "9");
    assert_eq!(
        scene
            .node(counted_cell_id)
            .unwrap()
            .a11y
            .value_text
            .as_deref(),
        Some("7")
    );

    // Escape cancels draft and restores focus directly to `counted_cell_id`.
    let _ = grid.handle_key_down(
        &SceneKey::Escape,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert!(scene.node(editor_id).is_none());
    assert_eq!(scene.focused(), Some(counted_cell_id));
}

#[test]
fn data_grid_and_list_view_handle_a11y_select_single_multi_and_remove() {
    let rows = [
        GridRowSpec {
            key: "paper",
            cells: [("Paper", false, ""), ("5", false, ""), ("4", true, "")],
        },
        GridRowSpec {
            key: "labels",
            cells: [("Labels", false, ""), ("3", false, ""), ("2", true, "")],
        },
        GridRowSpec {
            key: "tape",
            cells: [("Tape", false, ""), ("8", false, ""), ("8", true, "")],
        },
    ];
    let (tree, owner) = build_grid_wire(true, &rows);
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree.node(owner), None));
    grid.sync_from_wire(&tree, &mut scene, &mut targets)
        .unwrap();

    let paper_c2 = grid.cell_node_id("paper", 2).unwrap();
    let labels_c2 = grid.cell_node_id("labels", 2).unwrap();
    let tape_c0 = grid.cell_node_id("tape", 0).unwrap();

    // 1. Select `(0, 2)` (`paper`).
    let ev1 = grid.handle_a11y_select(0, 2, GridSelectMode::Select, &mut scene, &mut targets);
    assert_eq!(ev1.len(), 1);
    assert_eq!(ev1[0].event, "select");
    assert_eq!(scene.node(paper_c2).unwrap().a11y.selected, Some(true));
    assert_eq!(scene.node(labels_c2).unwrap().a11y.selected, Some(false));

    // 2. AddToSelection `(1, 2)` (`labels`) -> contiguous 2-cell range.
    let ev2 = grid.handle_a11y_select(
        1,
        2,
        GridSelectMode::AddToSelection,
        &mut scene,
        &mut targets,
    );
    assert_eq!(ev2.len(), 1);
    assert_eq!(scene.node(paper_c2).unwrap().a11y.selected, Some(true));
    assert_eq!(scene.node(labels_c2).unwrap().a11y.selected, Some(true));
    assert_eq!(scene.node(tape_c0).unwrap().a11y.selected, Some(false));

    // 3. AddToSelection non-contiguous `(2, 0)` (`tape`) -> only the 3 chosen cells selected!
    let _ = grid.handle_a11y_select(
        2,
        0,
        GridSelectMode::AddToSelection,
        &mut scene,
        &mut targets,
    );
    assert_eq!(scene.node(paper_c2).unwrap().a11y.selected, Some(true));
    assert_eq!(scene.node(labels_c2).unwrap().a11y.selected, Some(true));
    assert_eq!(scene.node(tape_c0).unwrap().a11y.selected, Some(true));
    let labels_c0 = grid.cell_node_id("labels", 0).unwrap();
    assert_eq!(scene.node(labels_c0).unwrap().a11y.selected, Some(false));

    // 4. RemoveFromSelection `(0, 2)` -> `paper` deselected, `labels` & `tape` remain selected.
    let ev4 = grid.handle_a11y_select(
        0,
        2,
        GridSelectMode::RemoveFromSelection,
        &mut scene,
        &mut targets,
    );
    assert_eq!(ev4.len(), 1);
    assert_eq!(scene.node(paper_c2).unwrap().a11y.selected, Some(false));
    assert_eq!(scene.node(labels_c2).unwrap().a11y.selected, Some(true));
    assert_eq!(scene.node(tape_c0).unwrap().a11y.selected, Some(true));

    // Removing an already-unselected cell is a no-op.
    assert!(
        grid.handle_a11y_select(
            0,
            2,
            GridSelectMode::RemoveFromSelection,
            &mut scene,
            &mut targets,
        )
        .is_empty()
    );

    // 5. ListView `handle_a11y_select`.
    let mut lv_tree = WireTree::new();
    let mut lc = Commands::new();
    lc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(
            1,
            "lv-columns",
            Some("name,fill,80,start,proportional,Name"),
        )
        .element(10, 1, 0, "ui-list-row")
        .attr(10, "list-key", Some("first"))
        .attr(10, "label", Some("First"))
        .element(11, 1, 0, "ui-list-row")
        .attr(11, "list-key", Some("second"))
        .attr(11, "label", Some("Second"));
    lc.apply(&mut lv_tree).unwrap();
    let lv_owner = lv_tree.key(1).unwrap();
    let mut lv_scene = make_scene_with_owner(lv_owner);
    let mut lv_targets = HashMap::new();
    let mut lv = ListViewWidget::new(
        lv_owner,
        ListViewPalette::from_wire(lv_tree.node(lv_owner), None),
    );
    lv.sync_from_wire(&lv_tree, &mut lv_scene, &mut lv_targets)
        .unwrap();
    let lv_evs = lv.handle_a11y_select(1, &mut lv_scene, &mut lv_targets);
    assert_eq!(
        lv_evs,
        vec![SceneWireEvent {
            node: lv_owner,
            event: "select",
            payload: "second".to_owned(),
        }]
    );
    assert_eq!(lv.selected_key, "second");
}

#[test]
fn data_grid_tree_grid_hierarchy_chevrons_apg_keys_and_a11y_expand_collapse() {
    let mut tree = WireTree::new();
    let mut c = Commands::new();
    c.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "a11y-name", Some("Cost Breakdown"))
        .attr(
            1,
            "dg-columns",
            Some(
                "name\u{001F}160\u{001F}start\u{001F}fixed\u{001F}Category\u{001E}total\u{001F}80\u{001F}end\u{001F}fixed\u{001F}Total",
            ),
        )
        .attr(1, "visible-rows", Some("6"))
        // Row 0: depth=0, expanded branch
        .element(10, 1, 0, "ui-grid-row")
        .attr(10, "list-key", Some("ops"))
        .attr(10, "row-depth", Some("0"))
        .attr(10, "row-has-children", Some("true"))
        .attr(10, "row-expanded", Some("true"))
        .element(11, 10, 0, "ui-grid-cell")
        .attr(11, "list-key", Some("name"))
        .attr(11, "value", Some("Operations"))
        .element(12, 10, 0, "ui-grid-cell")
        .attr(12, "list-key", Some("total"))
        .attr(12, "value", Some("$500"))
        // Row 1: depth=1, leaf child under ops
        .element(20, 1, 0, "ui-grid-row")
        .attr(20, "list-key", Some("cloud"))
        .attr(20, "row-depth", Some("1"))
        .attr(20, "row-has-children", Some("false"))
        .attr(20, "row-expanded", Some("false"))
        .element(21, 20, 0, "ui-grid-cell")
        .attr(21, "list-key", Some("name"))
        .attr(21, "value", Some("Cloud"))
        .element(22, 20, 0, "ui-grid-cell")
        .attr(22, "list-key", Some("total"))
        .attr(22, "value", Some("$300"))
        // Row 2: depth=0, collapsed branch
        .element(30, 1, 0, "ui-grid-row")
        .attr(30, "list-key", Some("sales"))
        .attr(30, "row-depth", Some("0"))
        .attr(30, "row-has-children", Some("true"))
        .attr(30, "row-expanded", Some("false"))
        .element(31, 30, 0, "ui-grid-cell")
        .attr(31, "list-key", Some("name"))
        .attr(31, "value", Some("Sales"))
        .element(32, 30, 0, "ui-grid-cell")
        .attr(32, "list-key", Some("total"))
        .attr(32, "value", Some("$200"));
    c.apply(&mut tree).unwrap();

    let owner = tree.key(1).unwrap();
    let owner_id = NodeId(owner as u64);
    let mut scene = make_scene_with_owner(owner);
    let mut targets = HashMap::new();
    let mut grid = DataGridWidget::new(owner, DataGridPalette::from_wire(tree.node(owner), None));
    grid.sync_from_wire(&tree, &mut scene, &mut targets)
        .expect("sync tree-grid");

    assert!(grid.is_tree_grid());
    assert_eq!(
        scene.node(owner_id).unwrap().a11y.role,
        Some(A11yRole::TreeGrid)
    );

    // Row 0 (`ops`): level 1, expanded = true, expand+collapse+focus actions, chevron U+E70D + target.
    let ops_row = scene.node(grid.row_node_id("ops").unwrap()).unwrap();
    assert_eq!(ops_row.a11y.level, Some(1));
    assert_eq!(ops_row.a11y.expanded, Some(true));
    assert!(ops_row.a11y.actions.expand);
    assert!(ops_row.a11y.actions.collapse);
    assert!(ops_row.a11y.actions.focus);

    let ops_c0_id = grid.cell_node_id("ops", 0).unwrap();
    let ops_c0 = scene.node(ops_c0_id).unwrap();
    assert_eq!(ops_c0.layout_props.pad.left, 6.0);
    let ops_chev_id = ops_c0.children[0];
    assert_eq!(
        targets.get(&ops_chev_id),
        Some(&CollectionTarget::GridRowChevron {
            owner: owner_id,
            row_index: 0,
        })
    );
    let ops_chev_text_id = scene.node(ops_chev_id).unwrap().children[0];
    assert_eq!(
        scene.node(ops_chev_text_id).unwrap().text_content,
        "\u{E70D}"
    );

    // Row 1 (`cloud`): level 2, leaf (no expanded state), indented by 16 DIPs!
    let cloud_row = scene.node(grid.row_node_id("cloud").unwrap()).unwrap();
    assert_eq!(cloud_row.a11y.level, Some(2));
    assert_eq!(cloud_row.a11y.expanded, None);
    let cloud_c0 = scene.node(grid.cell_node_id("cloud", 0).unwrap()).unwrap();
    assert_eq!(cloud_c0.layout_props.pad.left, 6.0 + TREE_INDENT_DIP);
    assert!(!targets.contains_key(&cloud_c0.children[0]));

    // Row 2 (`sales`): level 1, collapsed = false, chevron U+E76C + target.
    let sales_row = scene.node(grid.row_node_id("sales").unwrap()).unwrap();
    assert_eq!(sales_row.a11y.level, Some(1));
    assert_eq!(sales_row.a11y.expanded, Some(false));
    let sales_c0 = scene.node(grid.cell_node_id("sales", 0).unwrap()).unwrap();
    let sales_chev_id = sales_c0.children[0];
    assert_eq!(
        targets.get(&sales_chev_id),
        Some(&CollectionTarget::GridRowChevron {
            owner: owner_id,
            row_index: 2,
        })
    );
    let sales_chev_text_id = scene.node(sales_chev_id).unwrap().children[0];
    assert_eq!(
        scene.node(sales_chev_text_id).unwrap().text_content,
        "\u{E76C}"
    );

    // WAI-ARIA APG keyboard navigation:
    // 1. On expanded row 0 col 0: Right moves to column 1.
    let _ = grid.handle_cell_click(0, 0, &mut scene, &mut targets);
    let r_exp = grid.handle_key_down(
        &SceneKey::ArrowRight,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(r_exp[0].event, "select");
    assert!(grid.is_active_cell(0, 1));

    // 2. Left from col 1 returns to col 0; Left again on expanded branch emits `"toggle"` (`"ops"`).
    let _ = grid.handle_key_down(
        &SceneKey::ArrowLeft,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert!(grid.is_active_cell(0, 0));
    let l_collapse = grid.handle_key_down(
        &SceneKey::ArrowLeft,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(
        l_collapse,
        vec![SceneWireEvent {
            node: owner,
            event: "toggle",
            payload: "ops".to_owned(),
        }]
    );

    // 3. On leaf child row 1 (`cloud`, depth 1) col 0: Left moves focus to nearest preceding parent row 0 (`ops`).
    let _ = grid.handle_cell_click(1, 0, &mut scene, &mut targets);
    let l_parent = grid.handle_key_down(
        &SceneKey::ArrowLeft,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(l_parent[0].event, "select");
    assert!(grid.is_active_cell(0, 0));

    // 4. On collapsed branch row 2 (`sales`) col 0: Right emits `"toggle"` (`"sales"`).
    let _ = grid.handle_cell_click(2, 0, &mut scene, &mut targets);
    let r_expand = grid.handle_key_down(
        &SceneKey::ArrowRight,
        Modifiers::default(),
        &mut scene,
        &mut targets,
    );
    assert_eq!(
        r_expand,
        vec![SceneWireEvent {
            node: owner,
            event: "toggle",
            payload: "sales".to_owned(),
        }]
    );

    // 5. `handle_a11y_expand_collapse`: emits `"toggle"` only when state differs; no-op on leaf or matching state.
    assert!(grid.handle_a11y_expand_collapse(0, true).is_empty());
    assert_eq!(
        grid.handle_a11y_expand_collapse(0, false),
        vec![SceneWireEvent {
            node: owner,
            event: "toggle",
            payload: "ops".to_owned(),
        }]
    );
    assert!(grid.handle_a11y_expand_collapse(1, true).is_empty());
    assert_eq!(
        grid.handle_a11y_expand_collapse(2, true),
        vec![SceneWireEvent {
            node: owner,
            event: "toggle",
            payload: "sales".to_owned(),
        }]
    );
    assert!(grid.handle_a11y_expand_collapse(2, false).is_empty());
}

#[test]
fn collections_realize_row_and_lock_free_virtual_snapshot_over_10000_rows() {
    // --- 1. DataGrid (10,000 rows) ---
    let mut dg_tree = WireTree::new();
    let mut dc = Commands::new();
    dc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("data-grid"))
        .attr(1, "a11y-name", Some("Big Grid"))
        .attr(
            1,
            "dg-columns",
            Some("name\u{001F}100\u{001F}start\u{001F}fixed\u{001F}Name\u{001E}val\u{001F}80\u{001F}end\u{001F}fixed\u{001F}Val"),
        )
        .attr(1, "visible-rows", Some("10"));
    for i in 0..10_000u32 {
        let rid = 10 + i * 3;
        dc.element(rid, 1, 0, "ui-grid-row")
            .attr(rid, "list-key", Some(&format!("g{i}")))
            .element(rid + 1, rid, 0, "ui-grid-cell")
            .attr(rid + 1, "list-key", Some("name"))
            .attr(rid + 1, "value", Some(&format!("Row {i}")))
            .element(rid + 2, rid, 0, "ui-grid-cell")
            .attr(rid + 2, "list-key", Some("val"))
            .attr(rid + 2, "value", Some(&format!("{}", i * 2)));
    }
    dc.apply(&mut dg_tree).unwrap();
    let dg_owner = dg_tree.key(1).unwrap();
    let mut dg_scene = make_scene_with_owner(dg_owner);
    let mut dg_targets = HashMap::new();
    let mut dg = DataGridWidget::new(
        dg_owner,
        DataGridPalette::from_wire(dg_tree.node(dg_owner), None),
    );
    dg.sync_from_wire(&dg_tree, &mut dg_scene, &mut dg_targets)
        .unwrap();

    let snap0 = dg.virtual_snapshot();
    assert_eq!(snap0.total_rows, 10_000);
    assert_eq!(snap0.column_count, 2);
    assert_eq!(snap0.rows.len(), 10_000);
    assert_eq!(snap0.rows[7_500].key, "g7500");
    assert_eq!(snap0.rows[7_500].name, "Row 7500");
    assert_eq!(snap0.rows[7_500].cell_values, vec!["Row 7500", "15000"]);
    assert_eq!(snap0.rows[7_500].stable_slot, 7_500);

    // Row 7,500 is initially unmounted; `realize_row(7_500)` brings it into Scene without cloning snapshot!
    let row_7500_id = dg.row_node_id("g7500").unwrap();
    assert!(dg_scene.node(row_7500_id).is_none());
    assert!(dg.realize_row(7_500, &mut dg_scene, &mut dg_targets));
    assert!(dg_scene.node(row_7500_id).is_some());
    assert!(dg_scene.node_count() < 150);
    assert!(!dg.realize_row(10_000, &mut dg_scene, &mut dg_targets));

    let snap_after_scroll = dg.virtual_snapshot();
    assert!(
        Arc::ptr_eq(&snap0, &snap_after_scroll),
        "DataGrid virtual_snapshot must NEVER rebuild/clone on scroll or realize_row"
    );

    // Selection change updates snapshot generation and `selected` flag.
    let _ = dg.handle_a11y_select(
        7_500,
        1,
        GridSelectMode::Select,
        &mut dg_scene,
        &mut dg_targets,
    );
    let snap_after_sel = dg.virtual_snapshot();
    assert!(!Arc::ptr_eq(&snap0, &snap_after_sel));
    assert!(snap_after_sel.generation > snap0.generation);
    assert!(snap_after_sel.rows[7_500].selected);

    // --- 2. ListView (10,000 rows) ---
    let mut lv_tree = WireTree::new();
    let mut lc = Commands::new();
    lc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("list-view"))
        .attr(1, "lv-columns", Some("k,fill,80,start,proportional,Item"))
        .attr(1, "visible-rows", Some("10"));
    for i in 0..10_000u32 {
        lc.element(10 + i, 1, 0, "ui-list-row")
            .attr(10 + i, "list-key", Some(&format!("l{i}")))
            .attr(10 + i, "label", Some(&format!("Item {i}")));
    }
    lc.apply(&mut lv_tree).unwrap();
    let lv_owner = lv_tree.key(1).unwrap();
    let mut lv_scene = make_scene_with_owner(lv_owner);
    let mut lv_targets = HashMap::new();
    let mut lv = ListViewWidget::new(
        lv_owner,
        ListViewPalette::from_wire(lv_tree.node(lv_owner), None),
    );
    lv.sync_from_wire(&lv_tree, &mut lv_scene, &mut lv_targets)
        .unwrap();

    let lv_snap0 = lv.virtual_snapshot();
    assert_eq!(lv_snap0.total_rows, 10_000);
    assert_eq!(lv_snap0.rows[8_000].name, "Item 8000");
    assert!(lv.realize_row(8_000, &mut lv_scene, &mut lv_targets));
    assert!(lv.viewport_window().visible_range().contains(&8_000));
    assert!(Arc::ptr_eq(&lv_snap0, &lv.virtual_snapshot()));
    assert!(!lv.realize_row(10_000, &mut lv_scene, &mut lv_targets));

    // --- 3. TreeView (10,000 rows) ---
    let mut tv_tree = WireTree::new();
    let mut tc = Commands::new();
    tc.element(1, 0, 0, "prim-box")
        .attr(1, "spec-kind", Some("tree-view"))
        .attr(1, "visible-rows", Some("10"));
    for i in 0..10_000u32 {
        tc.element(10 + i, 1, 0, "ui-tree-node")
            .attr(10 + i, "key", Some(&format!("t{i}")))
            .attr(10 + i, "label", Some(&format!("Node {i}")))
            .attr(10 + i, "parent", Some(""));
    }
    tc.apply(&mut tv_tree).unwrap();
    let tv_owner = tv_tree.key(1).unwrap();
    let mut tv_scene = make_scene_with_owner(tv_owner);
    let mut tv_targets = HashMap::new();
    let mut tv = TreeViewWidget::new(
        tv_owner,
        TreeViewPalette::from_wire(tv_tree.node(tv_owner), None),
    );
    tv.sync_from_wire(&tv_tree, &mut tv_scene, &mut tv_targets)
        .unwrap();

    let tv_snap0 = tv.virtual_snapshot();
    assert_eq!(tv_snap0.total_rows, 10_000);
    assert_eq!(tv_snap0.column_count, 1);
    assert_eq!(tv_snap0.rows[9_000].name, "Node 9000");
    assert!(tv.realize_row(9_000, &mut tv_scene, &mut tv_targets));
    assert!(tv.viewport_window().visible_range().contains(&9_000));
    assert!(Arc::ptr_eq(&tv_snap0, &tv.virtual_snapshot()));
    assert!(!tv.realize_row(10_000, &mut tv_scene, &mut tv_targets));
}
