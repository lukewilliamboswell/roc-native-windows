// Copyright 2026 The AccessKit Authors. All rights reserved.
// Licensed under the Apache License, Version 2.0 (found in
// the LICENSE-APACHE file) or the MIT license (found in
// the LICENSE-MIT file), at your option.

#![allow(non_upper_case_globals)]

use accesskit::{
    Action, ActionData, ActionHandler, ActionRequest, ActivationHandler, Live, Node, NodeId, Role,
    SortDirection, Toggled, TreeId, TreeInfo, TreeUpdate,
};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;
use windows as Windows;
use windows::{
    Win32::{
        Foundation::*,
        System::{Com::*, Ole::*, Variant::*},
        UI::Accessibility::*,
    },
    core::*,
};

use super::{DEFAULT_TIMEOUT, Scope, lock_test_mutex, scope, scope_with_hook};
use crate::{
    Adapter, CUSTOM_ACTION_ADD_TO_SELECTION, CUSTOM_ACTION_REMOVE_FROM_SELECTION,
    CUSTOM_ACTION_SELECT, ProviderHook,
};

struct OneShotActivation(Option<TreeUpdate>);

impl ActivationHandler for OneShotActivation {
    fn request_initial_tree(&mut self) -> Option<TreeUpdate> {
        self.0.take()
    }
}

struct RecordingActionHandler {
    actions: Arc<Mutex<Vec<ActionRequest>>>,
}

impl ActionHandler for RecordingActionHandler {
    fn do_action(&mut self, request: ActionRequest) {
        self.actions.lock().unwrap().push(request);
    }
}

fn find_by_name(
    uia: &IUIAutomation,
    root: &IUIAutomationElement,
    name: &str,
) -> Result<IUIAutomationElement> {
    let cond = unsafe {
        uia.CreatePropertyCondition(UIA_NamePropertyId, &VARIANT::from(BSTR::from(name)))
    }?;
    unsafe { root.FindFirst(TreeScope_Descendants, &cond) }
}

fn read_i32_safearray(sa: *mut SAFEARRAY) -> Vec<i32> {
    assert!(!sa.is_null());
    let lbound = unsafe { SafeArrayGetLBound(sa, 1) }.unwrap();
    let ubound = unsafe { SafeArrayGetUBound(sa, 1) }.unwrap();
    let mut out = Vec::with_capacity((ubound - lbound + 1) as usize);
    for idx in lbound..=ubound {
        let mut val: i32 = 0;
        unsafe { SafeArrayGetElement(sa, &idx, (&mut val as *mut i32).cast()) }.unwrap();
        out.push(val);
    }
    unsafe { SafeArrayDestroy(sa) }.unwrap();
    out
}

#[test]
fn labeled_by_property() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const VISIBLE_LABEL: NodeId = NodeId(1);
    const INPUT_WITH_LABEL: NodeId = NodeId(2);
    const HIDDEN_LABEL: NodeId = NodeId(3);
    const INPUT_WITH_HIDDEN_LABEL: NodeId = NodeId(4);
    const INPUT_UNLABELED: NodeId = NodeId(5);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![
        VISIBLE_LABEL,
        INPUT_WITH_LABEL,
        HIDDEN_LABEL,
        INPUT_WITH_HIDDEN_LABEL,
        INPUT_UNLABELED,
    ]);

    let mut visible_label = Node::new(Role::Label);
    visible_label.set_value("Email address");

    let mut input_with_label = Node::new(Role::TextInput);
    input_with_label.set_label("Email input");
    input_with_label.set_labelled_by(vec![VISIBLE_LABEL]);

    let mut hidden_label = Node::new(Role::Label);
    hidden_label.set_value("Hidden label");
    hidden_label.set_hidden();

    let mut input_hidden = Node::new(Role::TextInput);
    input_hidden.set_label("Hidden-labeled input");
    input_hidden.set_labelled_by(vec![HIDDEN_LABEL]);

    let mut input_unlabeled = Node::new(Role::TextInput);
    input_unlabeled.set_label("Plain input");

    let initial = TreeUpdate {
        nodes: vec![
            (ROOT, root),
            (VISIBLE_LABEL, visible_label),
            (INPUT_WITH_LABEL, input_with_label),
            (HIDDEN_LABEL, hidden_label),
            (INPUT_WITH_HIDDEN_LABEL, input_hidden),
            (INPUT_UNLABELED, input_unlabeled),
        ],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: ROOT,
    };

    let actions = Arc::new(Mutex::new(Vec::new()));
    scope(
        "LabeledBy test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;
            let label_el = find_by_name(&s.uia, &root_el, "Email address")?;
            let input_el = find_by_name(&s.uia, &root_el, "Email input")?;
            let labeled_by = unsafe { input_el.CurrentLabeledBy() }?;
            let same: bool = unsafe { s.uia.CompareElements(&labeled_by, &label_el) }?.into();
            assert!(same, "CurrentLabeledBy must point to the visible label");

            let hidden_input_el = find_by_name(&s.uia, &root_el, "Hidden-labeled input")?;
            assert!(
                unsafe { hidden_input_el.CurrentLabeledBy() }.is_err(),
                "hidden labelled_by target must yield VT_EMPTY"
            );

            let plain_input_el = find_by_name(&s.uia, &root_el, "Plain input")?;
            assert!(
                unsafe { plain_input_el.CurrentLabeledBy() }.is_err(),
                "empty labelled_by must yield VT_EMPTY"
            );
            Ok(())
        },
    )
}

#[test]
fn header_and_header_item_and_sort_status() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const GRID: NodeId = NodeId(1);
    const HEADER: NodeId = NodeId(2);
    const COL_NAME: NodeId = NodeId(3);
    const COL_STATUS: NodeId = NodeId(4);
    const ROW_HDR: NodeId = NodeId(5);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![GRID]);

    let mut grid = Node::new(Role::Grid);
    grid.set_label("Items");
    grid.set_row_count(1);
    grid.set_column_count(2);
    grid.set_children(vec![HEADER, ROW_HDR]);

    let mut header = Node::new(Role::Header);
    header.set_label("Columns");
    header.set_children(vec![COL_NAME, COL_STATUS]);

    let mut col_name = Node::new(Role::ColumnHeader);
    col_name.set_label("Name");
    col_name.set_column_index(0);
    col_name.set_sort_direction(SortDirection::Ascending);

    let mut col_status = Node::new(Role::ColumnHeader);
    col_status.set_label("Status");
    col_status.set_column_index(1);
    col_status.set_sort_direction(SortDirection::Descending);

    let mut row_hdr = Node::new(Role::RowHeader);
    row_hdr.set_label("Row A");
    row_hdr.set_row_index(0);

    let initial = TreeUpdate {
        nodes: vec![
            (ROOT, root),
            (GRID, grid),
            (HEADER, header),
            (COL_NAME, col_name),
            (COL_STATUS, col_status),
            (ROW_HDR, row_hdr),
        ],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: ROOT,
    };

    let actions = Arc::new(Mutex::new(Vec::new()));
    scope(
        "Header test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;
            let header_el = find_by_name(&s.uia, &root_el, "Columns")?;
            assert_eq!(
                unsafe { header_el.CurrentControlType() }?,
                UIA_HeaderControlTypeId
            );

            let col_name_el = find_by_name(&s.uia, &root_el, "Name")?;
            assert_eq!(
                unsafe { col_name_el.CurrentControlType() }?,
                UIA_HeaderItemControlTypeId
            );
            assert_eq!(
                unsafe { col_name_el.CurrentItemStatus() }?.to_string(),
                "ascending"
            );

            let col_status_el = find_by_name(&s.uia, &root_el, "Status")?;
            assert_eq!(
                unsafe { col_status_el.CurrentControlType() }?,
                UIA_HeaderItemControlTypeId
            );
            assert_eq!(
                unsafe { col_status_el.CurrentItemStatus() }?.to_string(),
                "descending"
            );

            let row_hdr_el = find_by_name(&s.uia, &root_el, "Row A")?;
            assert_eq!(
                unsafe { row_hdr_el.CurrentControlType() }?,
                UIA_HeaderItemControlTypeId
            );
            Ok(())
        },
    )
}

#[test]
fn grid_table_and_items_patterns() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const GRID: NodeId = NodeId(1);
    const HEADER: NodeId = NodeId(2);
    const COL_1: NodeId = NodeId(3);
    const COL_0: NodeId = NodeId(4);
    const ROW_0: NodeId = NodeId(5);
    const ROW_0_HDR: NodeId = NodeId(6);
    const CELL_0_0: NodeId = NodeId(7);
    const CELL_0_1: NodeId = NodeId(8);
    const ROW_1: NodeId = NodeId(9);
    const CELL_1_0: NodeId = NodeId(10);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![GRID]);

    let mut grid = Node::new(Role::Grid);
    grid.set_label("Stock counts");
    grid.set_row_count(2);
    grid.set_column_count(2);
    grid.set_children(vec![HEADER, ROW_0, ROW_1]);

    // Intentionally insert COL_1 before COL_0 to verify GetColumnHeaders sorts by column_index.
    let mut header = Node::new(Role::Header);
    header.set_children(vec![COL_1, COL_0]);

    let mut col_1 = Node::new(Role::ColumnHeader);
    col_1.set_label("Counted");
    col_1.set_column_index(1);

    let mut col_0 = Node::new(Role::ColumnHeader);
    col_0.set_label("Item");
    col_0.set_column_index(0);

    let mut row_0 = Node::new(Role::Row);
    row_0.set_label("Paper");
    row_0.set_row_index(0);
    row_0.set_children(vec![ROW_0_HDR, CELL_0_0, CELL_0_1]);

    let mut row_0_hdr = Node::new(Role::RowHeader);
    row_0_hdr.set_label("Row 0 Header");
    row_0_hdr.set_row_index(0);

    let mut cell_0_0 = Node::new(Role::Cell);
    cell_0_0.set_label("Paper cell");
    cell_0_0.set_row_index(0);
    cell_0_0.set_column_index(0);

    let mut cell_0_1 = Node::new(Role::GridCell);
    cell_0_1.set_label("Count 4");
    cell_0_1.set_value("4");
    cell_0_1.set_row_index(0);
    cell_0_1.set_column_index(1);

    let mut row_1 = Node::new(Role::Row);
    row_1.set_label("Summary");
    row_1.set_row_index(1);
    row_1.set_children(vec![CELL_1_0]);

    // Spanned cell covering (1, 0) and (1, 1), inheriting row_index from parent Row.
    let mut cell_1_0 = Node::new(Role::Cell);
    cell_1_0.set_label("Total row");
    cell_1_0.set_column_index(0);
    cell_1_0.set_column_span(2);

    let initial = TreeUpdate {
        nodes: vec![
            (ROOT, root),
            (GRID, grid),
            (HEADER, header),
            (COL_1, col_1),
            (COL_0, col_0),
            (ROW_0, row_0),
            (ROW_0_HDR, row_0_hdr),
            (CELL_0_0, cell_0_0),
            (CELL_0_1, cell_0_1),
            (ROW_1, row_1),
            (CELL_1_0, cell_1_0),
        ],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: ROOT,
    };

    let actions = Arc::new(Mutex::new(Vec::new()));
    scope(
        "Grid/Table test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;
            let grid_el = find_by_name(&s.uia, &root_el, "Stock counts")?;

            let grid_pat: IUIAutomationGridPattern =
                unsafe { grid_el.GetCurrentPatternAs(UIA_GridPatternId) }?;
            assert_eq!(unsafe { grid_pat.CurrentRowCount() }?, 2);
            assert_eq!(unsafe { grid_pat.CurrentColumnCount() }?, 2);

            let cell_el = unsafe { grid_pat.GetItem(0, 1) }?;
            assert_eq!(unsafe { cell_el.CurrentName() }?.to_string(), "Count 4");

            // Spanned cell should be returned for (1, 1) as well as (1, 0).
            let spanned_el = unsafe { grid_pat.GetItem(1, 1) }?;
            assert_eq!(
                unsafe { spanned_el.CurrentName() }?.to_string(),
                "Total row"
            );

            // Out-of-bounds coordinates return E_INVALIDARG.
            let oob = unsafe { grid_pat.GetItem(5, 0) };
            assert!(oob.is_err());

            let table_pat: IUIAutomationTablePattern =
                unsafe { grid_el.GetCurrentPatternAs(UIA_TablePatternId) }?;
            assert_eq!(
                unsafe { table_pat.CurrentRowOrColumnMajor() }?,
                RowOrColumnMajor_RowMajor
            );

            let col_headers = unsafe { table_pat.GetCurrentColumnHeaders() }?;
            assert_eq!(unsafe { col_headers.Length() }?, 2);
            assert_eq!(
                unsafe { col_headers.GetElement(0)?.CurrentName() }?.to_string(),
                "Item"
            );
            assert_eq!(
                unsafe { col_headers.GetElement(1)?.CurrentName() }?.to_string(),
                "Counted"
            );

            let row_headers = unsafe { table_pat.GetCurrentRowHeaders() }?;
            assert_eq!(unsafe { row_headers.Length() }?, 1);
            assert_eq!(
                unsafe { row_headers.GetElement(0)?.CurrentName() }?.to_string(),
                "Row 0 Header"
            );

            let grid_item: IUIAutomationGridItemPattern =
                unsafe { cell_el.GetCurrentPatternAs(UIA_GridItemPatternId) }?;
            assert_eq!(unsafe { grid_item.CurrentRow() }?, 0);
            assert_eq!(unsafe { grid_item.CurrentColumn() }?, 1);
            assert_eq!(unsafe { grid_item.CurrentRowSpan() }?, 1);
            assert_eq!(unsafe { grid_item.CurrentColumnSpan() }?, 1);
            let containing = unsafe { grid_item.CurrentContainingGrid() }?;
            let same_grid: bool = unsafe { s.uia.CompareElements(&containing, &grid_el) }?.into();
            assert!(same_grid);

            let spanned_item: IUIAutomationGridItemPattern =
                unsafe { spanned_el.GetCurrentPatternAs(UIA_GridItemPatternId) }?;
            assert_eq!(unsafe { spanned_item.CurrentRow() }?, 1);
            assert_eq!(unsafe { spanned_item.CurrentColumn() }?, 0);
            assert_eq!(unsafe { spanned_item.CurrentColumnSpan() }?, 2);

            let table_item: IUIAutomationTableItemPattern =
                unsafe { cell_el.GetCurrentPatternAs(UIA_TableItemPatternId) }?;
            let item_col_headers = unsafe { table_item.GetCurrentColumnHeaderItems() }?;
            assert_eq!(unsafe { item_col_headers.Length() }?, 1);
            assert_eq!(
                unsafe { item_col_headers.GetElement(0)?.CurrentName() }?.to_string(),
                "Counted"
            );
            let item_row_headers = unsafe { table_item.GetCurrentRowHeaderItems() }?;
            assert_eq!(unsafe { item_row_headers.Length() }?, 1);
            assert_eq!(
                unsafe { item_row_headers.GetElement(0)?.CurrentName() }?.to_string(),
                "Row 0 Header"
            );
            Ok(())
        },
    )
}

#[test]
fn selection_and_selection_item_patterns() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const GRID: NodeId = NodeId(1);
    const GRID_ROW: NodeId = NodeId(2);
    const CELL_A: NodeId = NodeId(3);
    const CELL_B: NodeId = NodeId(4);
    const TABLE: NodeId = NodeId(5);
    const TABLE_ROW_0: NodeId = NodeId(6);
    const TABLE_ROW_1: NodeId = NodeId(7);
    const TAB_LIST: NodeId = NodeId(8);
    const TAB_0: NodeId = NodeId(9);
    const RADIO_GROUP: NodeId = NodeId(10);
    const RADIO_0: NodeId = NodeId(11);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![GRID, TABLE, TAB_LIST, RADIO_GROUP]);

    let mut grid = Node::new(Role::Grid);
    grid.set_label("Multi grid");
    grid.set_multiselectable();
    grid.set_row_count(1);
    grid.set_column_count(2);
    grid.set_children(vec![GRID_ROW]);

    let mut grid_row = Node::new(Role::Row);
    grid_row.set_row_index(0);
    grid_row.set_children(vec![CELL_A, CELL_B]);

    let mut cell_a = Node::new(Role::Cell);
    cell_a.set_label("Cell A");
    cell_a.set_row_index(0);
    cell_a.set_column_index(0);
    cell_a.set_selected(true);
    cell_a.add_action(Action::CustomAction);

    let mut cell_b = Node::new(Role::Cell);
    cell_b.set_label("Cell B");
    cell_b.set_row_index(0);
    cell_b.set_column_index(1);
    cell_b.set_selected(false);
    cell_b.add_action(Action::CustomAction);

    let mut table = Node::new(Role::Table);
    table.set_label("Report table");
    table.set_row_count(2);
    table.set_column_count(1);
    table.set_children(vec![TABLE_ROW_0, TABLE_ROW_1]);

    let mut table_row_0 = Node::new(Role::Row);
    table_row_0.set_label("Row Alpha");
    table_row_0.set_row_index(0);
    table_row_0.set_selected(true);

    let mut table_row_1 = Node::new(Role::Row);
    table_row_1.set_label("Row Beta");
    table_row_1.set_row_index(1);
    table_row_1.set_selected(false);

    let mut tab_list = Node::new(Role::TabList);
    tab_list.set_label("Sections");
    tab_list.set_children(vec![TAB_0]);

    let mut tab_0 = Node::new(Role::Tab);
    tab_0.set_label("General");
    tab_0.set_selected(true);

    let mut radio_group = Node::new(Role::RadioGroup);
    radio_group.set_label("Theme choice");
    radio_group.set_children(vec![RADIO_0]);

    let mut radio_0 = Node::new(Role::RadioButton);
    radio_0.set_label("Dark");
    radio_0.set_toggled(Toggled::True);

    let initial = TreeUpdate {
        nodes: vec![
            (ROOT, root),
            (GRID, grid),
            (GRID_ROW, grid_row),
            (CELL_A, cell_a),
            (CELL_B, cell_b),
            (TABLE, table),
            (TABLE_ROW_0, table_row_0),
            (TABLE_ROW_1, table_row_1),
            (TAB_LIST, tab_list),
            (TAB_0, tab_0),
            (RADIO_GROUP, radio_group),
            (RADIO_0, radio_0),
        ],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: ROOT,
    };

    let actions = Arc::new(Mutex::new(Vec::new()));
    let recorded = Arc::clone(&actions);
    scope(
        "Selection test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;

            // Multi-select Grid with Cell selection.
            let grid_el = find_by_name(&s.uia, &root_el, "Multi grid")?;
            let grid_sel: IUIAutomationSelectionPattern =
                unsafe { grid_el.GetCurrentPatternAs(UIA_SelectionPatternId) }?;
            assert!(unsafe { grid_sel.CurrentCanSelectMultiple() }?.as_bool());
            assert!(!unsafe { grid_sel.CurrentIsSelectionRequired() }?.as_bool());
            let selected = unsafe { grid_sel.GetCurrentSelection() }?;
            assert_eq!(unsafe { selected.Length() }?, 1);
            assert_eq!(
                unsafe { selected.GetElement(0)?.CurrentName() }?.to_string(),
                "Cell A"
            );

            // Cell A/B SelectionItemProvider actions + SelectionContainer.
            let cell_a_el = find_by_name(&s.uia, &root_el, "Cell A")?;
            let cell_a_sel: IUIAutomationSelectionItemPattern =
                unsafe { cell_a_el.GetCurrentPatternAs(UIA_SelectionItemPatternId) }?;
            assert!(unsafe { cell_a_sel.CurrentIsSelected() }?.as_bool());
            let container = unsafe { cell_a_sel.CurrentSelectionContainer() }?;
            assert!(unsafe { s.uia.CompareElements(&container, &grid_el) }?.as_bool());

            let cell_b_el = find_by_name(&s.uia, &root_el, "Cell B")?;
            let cell_b_sel: IUIAutomationSelectionItemPattern =
                unsafe { cell_b_el.GetCurrentPatternAs(UIA_SelectionItemPatternId) }?;
            assert!(!unsafe { cell_b_sel.CurrentIsSelected() }?.as_bool());

            unsafe { cell_b_sel.Select() }?;
            unsafe { cell_b_sel.AddToSelection() }?;
            unsafe { cell_a_sel.RemoveFromSelection() }?;

            // Row-selectable Table.
            let table_el = find_by_name(&s.uia, &root_el, "Report table")?;
            let table_sel: IUIAutomationSelectionPattern =
                unsafe { table_el.GetCurrentPatternAs(UIA_SelectionPatternId) }?;
            assert!(!unsafe { table_sel.CurrentCanSelectMultiple() }?.as_bool());
            let table_selected = unsafe { table_sel.GetCurrentSelection() }?;
            assert_eq!(unsafe { table_selected.Length() }?, 1);
            assert_eq!(
                unsafe { table_selected.GetElement(0)?.CurrentName() }?.to_string(),
                "Row Alpha"
            );

            let row_beta_el = find_by_name(&s.uia, &root_el, "Row Beta")?;
            let row_beta_sel: IUIAutomationSelectionItemPattern =
                unsafe { row_beta_el.GetCurrentPatternAs(UIA_SelectionItemPatternId) }?;
            let row_container = unsafe { row_beta_sel.CurrentSelectionContainer() }?;
            assert!(unsafe { s.uia.CompareElements(&row_container, &table_el) }?.as_bool());
            // Row Beta does not advertise Action::CustomAction, so Select() uses Action::Click.
            unsafe { row_beta_sel.Select() }?;

            // TabList and RadioGroup report IsSelectionRequired == true and RadioButton selection.
            let tab_list_el = find_by_name(&s.uia, &root_el, "Sections")?;
            let tab_sel: IUIAutomationSelectionPattern =
                unsafe { tab_list_el.GetCurrentPatternAs(UIA_SelectionPatternId) }?;
            assert!(unsafe { tab_sel.CurrentIsSelectionRequired() }?.as_bool());

            let radio_group_el = find_by_name(&s.uia, &root_el, "Theme choice")?;
            let radio_sel: IUIAutomationSelectionPattern =
                unsafe { radio_group_el.GetCurrentPatternAs(UIA_SelectionPatternId) }?;
            assert!(unsafe { radio_sel.CurrentIsSelectionRequired() }?.as_bool());
            let radio_selected = unsafe { radio_sel.GetCurrentSelection() }?;
            assert_eq!(unsafe { radio_selected.Length() }?, 1);
            assert_eq!(
                unsafe { radio_selected.GetElement(0)?.CurrentName() }?.to_string(),
                "Dark"
            );

            let log = recorded.lock().unwrap();
            let non_focus: Vec<_> = log
                .iter()
                .filter(|r| r.action != Action::Focus)
                .cloned()
                .collect();
            assert_eq!(non_focus.len(), 4, "all recorded actions: {log:?}");
            assert_eq!(non_focus[0].target_node, CELL_B);
            assert_eq!(non_focus[0].action, Action::CustomAction);
            assert_eq!(
                non_focus[0].data,
                Some(ActionData::CustomAction(CUSTOM_ACTION_SELECT))
            );

            assert_eq!(non_focus[1].target_node, CELL_B);
            assert_eq!(non_focus[1].action, Action::CustomAction);
            assert_eq!(
                non_focus[1].data,
                Some(ActionData::CustomAction(CUSTOM_ACTION_ADD_TO_SELECTION))
            );

            assert_eq!(non_focus[2].target_node, CELL_A);
            assert_eq!(non_focus[2].action, Action::CustomAction);
            assert_eq!(
                non_focus[2].data,
                Some(ActionData::CustomAction(
                    CUSTOM_ACTION_REMOVE_FROM_SELECTION
                ))
            );

            assert_eq!(non_focus[3].target_node, TABLE_ROW_1);
            assert_eq!(non_focus[3].action, Action::Click);
            Ok(())
        },
    )
}

#[implement(Windows::Win32::UI::Accessibility::IUIAutomationPropertyChangedEventHandler)]
struct ExpandStatePropHandler {
    received: Arc<(Mutex<Vec<i32>>, Condvar)>,
}

#[allow(non_snake_case)]
impl IUIAutomationPropertyChangedEventHandler_Impl for ExpandStatePropHandler_Impl {
    fn HandlePropertyChangedEvent(
        &self,
        _sender: Ref<IUIAutomationElement>,
        property_id: UIA_PROPERTY_ID,
        new_value: &VARIANT,
    ) -> Result<()> {
        if property_id == UIA_ExpandCollapseExpandCollapseStatePropertyId
            && let Ok(val) = i32::try_from(new_value)
        {
            let mut guard = self.received.0.lock().unwrap();
            guard.push(val);
            self.received.1.notify_all();
        }
        Ok(())
    }
}

#[test]
fn expand_collapse_leaf_node_and_transition_event() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const TREE: NodeId = NodeId(1);
    const BRANCH: NodeId = NodeId(2);
    const LEAF: NodeId = NodeId(3);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![TREE]);

    let mut tree = Node::new(Role::Tree);
    tree.set_label("Files");
    tree.set_children(vec![BRANCH, LEAF]);

    let mut branch = Node::new(Role::TreeItem);
    branch.set_label("Folder");
    branch.set_expanded(false);

    let mut leaf = Node::new(Role::TreeItem);
    leaf.set_label("Leaf file");

    let initial = TreeUpdate {
        nodes: vec![(ROOT, root), (TREE, tree), (BRANCH, branch), (LEAF, leaf)],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: ROOT,
    };

    let actions = Arc::new(Mutex::new(Vec::new()));
    let recorded = Arc::clone(&actions);
    scope(
        "ExpandCollapse test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;
            let leaf_el = find_by_name(&s.uia, &root_el, "Leaf file")?;
            let leaf_pat: IUIAutomationExpandCollapsePattern =
                unsafe { leaf_el.GetCurrentPatternAs(UIA_ExpandCollapsePatternId) }?;
            assert_eq!(
                unsafe { leaf_pat.CurrentExpandCollapseState() }?,
                ExpandCollapseState_LeafNode
            );
            assert!(unsafe { leaf_pat.Expand() }.is_err());

            let branch_el = find_by_name(&s.uia, &root_el, "Folder")?;
            let branch_pat: IUIAutomationExpandCollapsePattern =
                unsafe { branch_el.GetCurrentPatternAs(UIA_ExpandCollapsePatternId) }?;
            assert_eq!(
                unsafe { branch_pat.CurrentExpandCollapseState() }?,
                ExpandCollapseState_Collapsed
            );

            let received = Arc::new((Mutex::new(Vec::<i32>::new()), Condvar::new()));
            let handler: IUIAutomationPropertyChangedEventHandler = ExpandStatePropHandler {
                received: Arc::clone(&received),
            }
            .into();
            unsafe {
                s.uia.AddPropertyChangedEventHandlerNativeArray(
                    &branch_el,
                    TreeScope_Element,
                    None,
                    &handler,
                    &[UIA_ExpandCollapseExpandCollapseStatePropertyId],
                )
            }?;

            unsafe { branch_pat.Expand() }?;
            {
                let log = recorded.lock().unwrap();
                let expand_actions: Vec<_> = log
                    .iter()
                    .filter(|r| r.action == Action::Expand)
                    .cloned()
                    .collect();
                assert_eq!(expand_actions.len(), 1, "all recorded actions: {log:?}");
                assert_eq!(expand_actions[0].target_node, BRANCH);
            }

            let mut expanded_branch = Node::new(Role::TreeItem);
            expanded_branch.set_label("Folder");
            expanded_branch.set_expanded(true);
            s.update_tree(TreeUpdate {
                nodes: vec![(BRANCH, expanded_branch)],
                tree: None,
                tree_id: TreeId::ROOT,
                focus: ROOT,
            });

            assert_eq!(
                unsafe { branch_pat.CurrentExpandCollapseState() }?,
                ExpandCollapseState_Expanded
            );

            let mut guard = received.0.lock().unwrap();
            while !guard.contains(&ExpandCollapseState_Expanded.0) {
                let (next, res) = received.1.wait_timeout(guard, DEFAULT_TIMEOUT).unwrap();
                assert!(
                    !res.timed_out(),
                    "timed out waiting for ExpandCollapseState property change event"
                );
                guard = next;
            }

            let _ = unsafe {
                s.uia
                    .RemovePropertyChangedEventHandler(&branch_el, &handler)
            };
            Ok(())
        },
    )
}

#[test]
fn text_read_only_attribute_and_password_guard() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const READONLY_EDIT: NodeId = NodeId(1);
    const READONLY_RUN: NodeId = NodeId(2);
    const WRITABLE_EDIT: NodeId = NodeId(3);
    const WRITABLE_RUN: NodeId = NodeId(4);
    const PASSWORD_EDIT: NodeId = NodeId(5);
    const PASSWORD_RUN: NodeId = NodeId(6);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![READONLY_EDIT, WRITABLE_EDIT, PASSWORD_EDIT]);

    let mut ro_run = Node::new(Role::TextRun);
    ro_run.set_value("hello from fixture");
    ro_run.set_character_lengths(vec![1u8; "hello from fixture".len()]);
    let mut ro_edit = Node::new(Role::MultilineTextInput);
    ro_edit.set_label("Contents");
    ro_edit.set_read_only();
    ro_edit.set_children(vec![READONLY_RUN]);

    let mut rw_run = Node::new(Role::TextRun);
    rw_run.set_value("editable");
    rw_run.set_character_lengths(vec![1u8; "editable".len()]);
    let mut rw_edit = Node::new(Role::TextInput);
    rw_edit.set_label("Title");
    rw_edit.set_children(vec![WRITABLE_RUN]);

    // Deliberately use repeated characters ("1111") so the password guard is exercised
    // even when all characters in the secret are identical.
    let mut pw_run = Node::new(Role::TextRun);
    pw_run.set_value("1111");
    pw_run.set_character_lengths(vec![1u8; 4]);
    let mut pw_edit = Node::new(Role::PasswordInput);
    pw_edit.set_label("PIN");
    pw_edit.set_value("1111");
    pw_edit.set_children(vec![PASSWORD_RUN]);

    let initial = TreeUpdate {
        nodes: vec![
            (ROOT, root),
            (READONLY_EDIT, ro_edit),
            (READONLY_RUN, ro_run),
            (WRITABLE_EDIT, rw_edit),
            (WRITABLE_RUN, rw_run),
            (PASSWORD_EDIT, pw_edit),
            (PASSWORD_RUN, pw_run),
        ],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: ROOT,
    };

    let actions = Arc::new(Mutex::new(Vec::new()));
    scope(
        "Text/Password test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;

            let ro_el = find_by_name(&s.uia, &root_el, "Contents")?;
            let ro_text: IUIAutomationTextPattern =
                unsafe { ro_el.GetCurrentPatternAs(UIA_TextPatternId) }?;
            let ro_range = unsafe { ro_text.DocumentRange() }?;
            let ro_attr = unsafe { ro_range.GetAttributeValue(UIA_IsReadOnlyAttributeId) }?;
            assert!(bool::try_from(&ro_attr).unwrap());
            assert_eq!(
                unsafe { ro_range.GetText(-1) }?.to_string(),
                "hello from fixture"
            );

            let rw_el = find_by_name(&s.uia, &root_el, "Title")?;
            let rw_text: IUIAutomationTextPattern =
                unsafe { rw_el.GetCurrentPatternAs(UIA_TextPatternId) }?;
            let rw_range = unsafe { rw_text.DocumentRange() }?;
            let rw_attr = unsafe { rw_range.GetAttributeValue(UIA_IsReadOnlyAttributeId) }?;
            assert!(!bool::try_from(&rw_attr).unwrap());

            let pw_el = find_by_name(&s.uia, &root_el, "PIN")?;
            assert!(unsafe { pw_el.CurrentIsPassword() }?.as_bool());

            let pw_val: IUIAutomationValuePattern =
                unsafe { pw_el.GetCurrentPatternAs(UIA_ValuePatternId) }?;
            assert_eq!(
                unsafe { pw_val.CurrentValue() }?.to_string(),
                "\u{2022}\u{2022}\u{2022}\u{2022}"
            );

            let pw_text: IUIAutomationTextPattern =
                unsafe { pw_el.GetCurrentPatternAs(UIA_TextPatternId) }?;
            let pw_range = unsafe { pw_text.DocumentRange() }?;
            assert_eq!(
                unsafe { pw_range.GetText(-1) }?.to_string(),
                "\u{2022}\u{2022}\u{2022}\u{2022}"
            );
            Ok(())
        },
    )
}

#[implement(IScrollProvider)]
struct StubScrollProvider;

#[allow(non_snake_case)]
impl IScrollProvider_Impl for StubScrollProvider_Impl {
    fn Scroll(&self, _: ScrollAmount, _: ScrollAmount) -> Result<()> {
        Ok(())
    }

    fn SetScrollPercent(&self, _: f64, _: f64) -> Result<()> {
        Ok(())
    }

    fn HorizontalScrollPercent(&self) -> Result<f64> {
        Ok(UIA_ScrollPatternNoScroll)
    }

    fn VerticalScrollPercent(&self) -> Result<f64> {
        Ok(25.0)
    }

    fn HorizontalViewSize(&self) -> Result<f64> {
        Ok(100.0)
    }

    fn VerticalViewSize(&self) -> Result<f64> {
        Ok(20.0)
    }

    fn HorizontallyScrollable(&self) -> Result<BOOL> {
        Ok(false.into())
    }

    fn VerticallyScrollable(&self) -> Result<BOOL> {
        Ok(true.into())
    }
}

#[implement(IRawElementProviderSimple)]
struct VirtualCellProvider {
    name: String,
}

#[allow(non_snake_case)]
impl IRawElementProviderSimple_Impl for VirtualCellProvider_Impl {
    fn ProviderOptions(&self) -> Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider)
    }

    fn GetPatternProvider(&self, _: UIA_PATTERN_ID) -> Result<IUnknown> {
        Err(Error::empty())
    }

    fn GetPropertyValue(&self, property_id: UIA_PROPERTY_ID) -> Result<VARIANT> {
        match property_id {
            UIA_NamePropertyId => Ok(VARIANT::from(BSTR::from(self.name.as_str()))),
            UIA_ControlTypePropertyId => Ok(VARIANT::from(UIA_DataItemControlTypeId.0)),
            _ => Ok(VARIANT::default()),
        }
    }

    fn HostRawElementProvider(&self) -> Result<IRawElementProviderSimple> {
        Err(Error::empty())
    }
}

struct TestHook {
    grid_id: NodeId,
    header_id: NodeId,
    scroll_id: NodeId,
    cell_id: NodeId,
}

impl ProviderHook for TestHook {
    fn get_property_value(&self, node_id: NodeId, property_id: UIA_PROPERTY_ID) -> Option<VARIANT> {
        if node_id == self.header_id && property_id == UIA_ItemStatusPropertyId {
            return Some(VARIANT::from(BSTR::from("hook-sort-override")));
        }
        if node_id == self.cell_id && property_id == UIA_IsDataValidForFormPropertyId {
            return Some(VARIANT::from(false));
        }
        None
    }

    fn get_pattern_provider(
        &self,
        node_id: NodeId,
        pattern_id: UIA_PATTERN_ID,
    ) -> Option<IUnknown> {
        if node_id == self.scroll_id && pattern_id == UIA_ScrollPatternId {
            let provider: IScrollProvider = StubScrollProvider.into();
            return provider.cast().ok();
        }
        None
    }

    fn resolve_virtual_grid_cell(
        &self,
        grid_node_id: NodeId,
        row: i32,
        column: i32,
    ) -> Option<IRawElementProviderSimple> {
        if grid_node_id == self.grid_id {
            let provider: IRawElementProviderSimple = VirtualCellProvider {
                name: format!("Virtual ({row}, {column})"),
            }
            .into();
            return Some(provider);
        }
        None
    }

    fn stable_runtime_id(&self, node_id: NodeId) -> Option<[i32; 3]> {
        if node_id == self.cell_id {
            return Some([UiaAppendRuntimeId as i32, 0x1234, 42]);
        }
        None
    }
}

#[test]
fn provider_hook_delegation() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const GRID: NodeId = NodeId(1);
    const COL_HDR: NodeId = NodeId(2);
    const ROW: NodeId = NodeId(3);
    const CELL: NodeId = NodeId(4);
    const SCROLL: NodeId = NodeId(5);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![GRID, SCROLL]);

    let mut grid = Node::new(Role::Grid);
    grid.set_label("Virtual grid");
    grid.set_row_count(100);
    grid.set_column_count(2);
    grid.set_children(vec![COL_HDR, ROW]);

    let mut col_hdr = Node::new(Role::ColumnHeader);
    col_hdr.set_label("Hooked column");
    col_hdr.set_column_index(0);
    col_hdr.set_sort_direction(SortDirection::Ascending);

    let mut row = Node::new(Role::Row);
    row.set_row_index(0);
    row.set_children(vec![CELL]);

    let mut cell = Node::new(Role::Cell);
    cell.set_label("Materialized cell");
    cell.set_row_index(0);
    cell.set_column_index(0);

    let mut scroll = Node::new(Role::ScrollView);
    scroll.set_label("Scroller");

    let initial = TreeUpdate {
        nodes: vec![
            (ROOT, root),
            (GRID, grid),
            (COL_HDR, col_hdr),
            (ROW, row),
            (CELL, cell),
            (SCROLL, scroll),
        ],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: ROOT,
    };

    let hook: Arc<dyn ProviderHook> = Arc::new(TestHook {
        grid_id: GRID,
        header_id: COL_HDR,
        scroll_id: SCROLL,
        cell_id: CELL,
    });
    let actions = Arc::new(Mutex::new(Vec::new()));

    scope_with_hook(
        "ProviderHook test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        Some(hook),
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;

            // Hook property override beats SortDirection default.
            let col_el = find_by_name(&s.uia, &root_el, "Hooked column")?;
            assert_eq!(
                unsafe { col_el.CurrentItemStatus() }?.to_string(),
                "hook-sort-override"
            );

            // Hook custom property + stable RuntimeId.
            let cell_el = find_by_name(&s.uia, &root_el, "Materialized cell")?;
            let valid =
                unsafe { cell_el.GetCurrentPropertyValue(UIA_IsDataValidForFormPropertyId) }?;
            assert!(!bool::try_from(&valid).unwrap());

            let runtime_id = read_i32_safearray(unsafe { cell_el.GetRuntimeId() }?);
            assert!(
                runtime_id.ends_with(&[0x1234, 42]),
                "expected stable runtime id suffix [0x1234, 42], got {runtime_id:?}"
            );

            // Hook pattern provider (IScrollProvider).
            let scroll_el = find_by_name(&s.uia, &root_el, "Scroller")?;
            let scroll_pat: IUIAutomationScrollPattern =
                unsafe { scroll_el.GetCurrentPatternAs(UIA_ScrollPatternId) }?;
            assert!(unsafe { scroll_pat.CurrentVerticallyScrollable() }?.as_bool());
            assert_eq!(unsafe { scroll_pat.CurrentVerticalScrollPercent() }?, 25.0);

            // Hook virtual grid cell fallback for off-screen row 50.
            let grid_el = find_by_name(&s.uia, &root_el, "Virtual grid")?;
            let grid_pat: IUIAutomationGridPattern =
                unsafe { grid_el.GetCurrentPatternAs(UIA_GridPatternId) }?;
            let virtual_cell = unsafe { grid_pat.GetItem(50, 1) }?;
            assert_eq!(
                unsafe { virtual_cell.CurrentName() }?.to_string(),
                "Virtual (50, 1)"
            );
            Ok(())
        },
    )
}

#[test]
fn adapter_new_with_hook_and_provider_for_node() {
    let _lock = lock_test_mutex();
    const ROOT: NodeId = NodeId(0);
    const BTN: NodeId = NodeId(10);
    const MISSING: NodeId = NodeId(99);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![BTN]);
    let mut btn = Node::new(Role::Button);
    btn.set_label("Direct provider button");

    let initial = TreeUpdate {
        nodes: vec![(ROOT, root), (BTN, btn)],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: BTN,
    };

    struct NoopHook;
    impl ProviderHook for NoopHook {}

    let actions = Arc::new(Mutex::new(Vec::new()));
    let mut adapter = Adapter::new_with_hook(
        HWND::default(),
        false,
        RecordingActionHandler { actions },
        Arc::new(NoopHook),
    );

    // Before activation, provider_for_node returns None.
    assert!(adapter.provider_for_node(BTN).is_none());

    let mut activation = OneShotActivation(Some(initial));
    let _response = adapter
        .handle_wm_getobject(WPARAM(0), LPARAM(UiaRootObjectId as isize), &mut activation)
        .expect("WM_GETOBJECT should activate adapter");

    let provider = adapter
        .provider_for_node(BTN)
        .expect("live node must return IRawElementProviderSimple");
    let name_var = unsafe { provider.GetPropertyValue(UIA_NamePropertyId) }.unwrap();
    assert_eq!(
        BSTR::try_from(&name_var).unwrap().to_string(),
        "Direct provider button"
    );

    assert!(adapter.provider_for_node(MISSING).is_none());
    let _ = Duration::from_millis(0);
}

#[test]
fn described_by_cell_writable_size_of_set_and_single_live_region_event() -> Result<()> {
    const ROOT: NodeId = NodeId(0);
    const INPUT: NodeId = NodeId(10);
    const ERR: NodeId = NodeId(11);
    const GRID: NodeId = NodeId(20);
    const ROW: NodeId = NodeId(21);
    const CELL_EDIT: NodeId = NodeId(22);
    const CELL_RO: NodeId = NodeId(23);
    const LAYER: NodeId = NodeId(30);
    const MARK: NodeId = NodeId(31);
    const STATUS: NodeId = NodeId(40);

    let mut root = Node::new(Role::Window);
    root.set_children(vec![INPUT, ERR, GRID, LAYER, STATUS]);

    let mut input = Node::new(Role::TextInput);
    input.set_label("Date");
    input.set_described_by(vec![ERR]);

    let mut err = Node::new(Role::Status);
    err.set_label("Invalid date");

    let mut grid = Node::new(Role::Grid);
    grid.set_label("Stock");
    grid.set_row_count(1);
    grid.set_column_count(2);
    grid.set_children(vec![ROW]);

    let mut row = Node::new(Role::Row);
    row.set_row_index(0);
    row.set_children(vec![CELL_EDIT, CELL_RO]);

    let mut cell_edit = Node::new(Role::Cell);
    cell_edit.set_label("Counted, Row 1");
    cell_edit.set_value("4");
    cell_edit.set_row_index(0);
    cell_edit.set_column_index(0);
    cell_edit.add_action(Action::SetValue);

    let mut cell_ro = Node::new(Role::Cell);
    cell_ro.set_label("Expected, Row 1");
    cell_ro.set_value("4");
    cell_ro.set_read_only();
    cell_ro.set_row_index(0);
    cell_ro.set_column_index(1);

    let mut layer = Node::new(Role::GraphicsObject);
    layer.set_label("Stages");
    layer.set_children(vec![MARK]);

    let mut mark = Node::new(Role::GraphicsSymbol);
    mark.set_label("Source");
    mark.set_position_in_set(1);
    mark.set_size_of_set(12);

    let mut status = Node::new(Role::Status);
    status.set_live(Live::Polite);
    status.set_label("Fetching...");
    status.set_value("Fetching...");

    let initial = TreeUpdate {
        nodes: vec![
            (ROOT, root),
            (INPUT, input),
            (ERR, err),
            (GRID, grid),
            (ROW, row),
            (CELL_EDIT, cell_edit),
            (CELL_RO, cell_ro),
            (LAYER, layer),
            (MARK, mark),
            (STATUS, status),
        ],
        tree: Some(TreeInfo::new(ROOT)),
        tree_id: TreeId::ROOT,
        focus: INPUT,
    };

    let actions = Arc::new(Mutex::new(Vec::new()));
    scope(
        "DescribedBy/Cell/SizeOfSet/LiveRegion test",
        OneShotActivation(Some(initial)),
        RecordingActionHandler { actions },
        |s: &Scope| {
            let root_el = unsafe { s.uia.ElementFromHandle(s.window.0) }?;

            // 1. UIA_DescribedByPropertyId resolves to ERR.
            let input_el = find_by_name(&s.uia, &root_el, "Date")?;
            let described = unsafe { input_el.CurrentDescribedBy() }?;
            assert_eq!(unsafe { described.Length() }?, 1);
            let desc0 = unsafe { described.GetElement(0) }?;
            assert_eq!(unsafe { desc0.CurrentName() }?.to_string(), "Invalid date");

            // 2. Role::Cell writable vs read-only ValuePattern.IsReadOnly.
            let edit_el = find_by_name(&s.uia, &root_el, "Counted, Row 1")?;
            let edit_val: IUIAutomationValuePattern =
                unsafe { edit_el.GetCurrentPatternAs(UIA_ValuePatternId) }?;
            assert!(!unsafe { edit_val.CurrentIsReadOnly() }?.as_bool());

            let ro_el = find_by_name(&s.uia, &root_el, "Expected, Row 1")?;
            let ro_val: IUIAutomationValuePattern =
                unsafe { ro_el.GetCurrentPatternAs(UIA_ValuePatternId) }?;
            assert!(unsafe { ro_val.CurrentIsReadOnly() }?.as_bool());

            // 3. Role::GraphicsSymbol SizeOfSet == 12.
            let mark_el = find_by_name(&s.uia, &root_el, "Source")?;
            let size_var = unsafe { mark_el.GetCurrentPropertyValue(UIA_SizeOfSetPropertyId) }?;
            assert_eq!(i32::try_from(&size_var).unwrap(), 12);

            // 4. LiveRegionChanged event count on single status update (desktop scope, matching ATs).
            let count = Arc::new(AtomicUsize::new(0));
            #[implement(IUIAutomationEventHandler)]
            struct LiveCounter(Arc<AtomicUsize>, i32);
            impl IUIAutomationEventHandler_Impl for LiveCounter_Impl {
                fn HandleAutomationEvent(
                    &self,
                    sender: windows_core::Ref<'_, IUIAutomationElement>,
                    _eventid: UIA_EVENT_ID,
                ) -> Result<()> {
                    let pid = sender
                        .as_ref()
                        .and_then(|el| unsafe { el.CurrentProcessId() }.ok())
                        .unwrap_or(0);
                    if pid == self.1 {
                        self.0.fetch_add(1, Ordering::SeqCst);
                    }
                    Ok(())
                }
            }
            let pid = std::process::id() as i32;
            let handler: IUIAutomationEventHandler = LiveCounter(Arc::clone(&count), pid).into();
            let desktop = unsafe { s.uia.GetRootElement() }?;
            unsafe {
                s.uia.AddAutomationEventHandler(
                    UIA_LiveRegionChangedEventId,
                    &desktop,
                    TreeScope_Subtree,
                    None,
                    &handler,
                )?;
            }

            let mut next_status = Node::new(Role::Status);
            next_status.set_live(Live::Polite);
            next_status.set_label("HTTP 200");
            next_status.set_value("HTTP 200");
            s.update_tree(TreeUpdate {
                nodes: vec![(STATUS, next_status)],
                tree: None,
                tree_id: TreeId::ROOT,
                focus: INPUT,
            });

            std::thread::sleep(Duration::from_millis(200));
            unsafe {
                s.uia.RemoveAutomationEventHandler(
                    UIA_LiveRegionChangedEventId,
                    &desktop,
                    &handler,
                )?;
            }
            assert_eq!(
                count.load(Ordering::SeqCst),
                1,
                "single Role::Status live-region update must raise exactly 1 LiveRegionChanged event"
            );
            Ok(())
        },
    )
}
