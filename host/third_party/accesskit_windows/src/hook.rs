// Copyright 2026 The AccessKit Authors. All rights reserved.
// Licensed under the Apache License, Version 2.0 (found in
// the LICENSE-APACHE file) or the MIT license (found in
// the LICENSE-MIT file), at your option.

use accesskit::NodeId;
use windows::{
    Win32::{
        System::Variant::VARIANT,
        UI::Accessibility::{IRawElementProviderSimple, UIA_PATTERN_ID, UIA_PROPERTY_ID},
    },
    core::IUnknown,
};

/// Well-known `ActionData::CustomAction` IDs dispatched by
/// `ISelectionItemProvider` for explicit selection operations without breaking
/// `accesskit::Action`.
pub const CUSTOM_ACTION_SELECT: i32 = 1;
pub const CUSTOM_ACTION_ADD_TO_SELECTION: i32 = 2;
pub const CUSTOM_ACTION_REMOVE_FROM_SELECTION: i32 = 3;

/// Host-supplied Windows UIA extension hook invoked on `PlatformNode` queries
/// that depend on host-only state (virtualized off-screen rows, cross-HWND
/// overlay controllers, scroll metrics).
///
/// Implementations MUST be `Send + Sync + 'static` and MUST NOT borrow
/// UI-thread `RefCell` state directly; read only lock-free or mutex-guarded
/// snapshots and post mutations asynchronously.
pub trait ProviderHook: Send + Sync + 'static {
    /// Override or supply additional UIA properties (e.g.
    /// `UIA_ControllerForPropertyId`, `UIA_ItemStatusPropertyId`,
    /// `UIA_IsDataValidForFormPropertyId`).
    fn get_property_value(&self, node_id: NodeId, property_id: UIA_PROPERTY_ID) -> Option<VARIANT> {
        let _ = (node_id, property_id);
        None
    }

    /// Supply host-owned pattern providers (e.g. `UIA_ItemContainerPatternId`,
    /// `UIA_ScrollPatternId`) when `node_id` is a virtualized collection or
    /// scroll view.
    fn get_pattern_provider(
        &self,
        node_id: NodeId,
        pattern_id: UIA_PATTERN_ID,
    ) -> Option<IUnknown> {
        let _ = (node_id, pattern_id);
        None
    }

    /// Resolve an off-screen `(row, column)` cell for `IGridProvider::GetItem`
    /// when the cell is not currently materialized in `accesskit_consumer::Tree`.
    fn resolve_virtual_grid_cell(
        &self,
        grid_node_id: NodeId,
        row: i32,
        column: i32,
    ) -> Option<IRawElementProviderSimple> {
        let _ = (grid_node_id, row, column);
        None
    }

    /// Resolve a stable `RuntimeId` override for collection rows/cells so
    /// sorting preserves identity across index changes and retired rows fail
    /// cleanly.
    fn stable_runtime_id(&self, node_id: NodeId) -> Option<[i32; 3]> {
        let _ = node_id;
        None
    }
}
