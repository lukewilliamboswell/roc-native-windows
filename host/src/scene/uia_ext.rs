//! Host-side Windows UI Automation (UIA) extensions wired into
//! `accesskit_windows::ProviderHook` and `A11yShell`.
//!
//! Provides:
//! - [`UiaSidecarSnapshot`] + [`HostProviderHook`] bridging pure-Rust
//!   `host_a11y::A11ySidecar` metadata (`stable_ids`, `scroll_metrics`,
//!   `virtual_collections`, `controller_for`) to COM queries without borrowing
//!   UI-thread `RefCell` state.
//! - [`ItemContainerProvider`] (`IItemContainerProvider`) and
//!   [`VirtualizedItemProvider`] (`IRawElementProviderSimple` +
//!   `IRawElementProviderFragment` + `IVirtualizedItemProvider`) backed by
//!   [`RealizeBroker`] (`Condvar` with UI-thread re-entrancy guard).
//! - [`ScrollProvider`] (`IScrollProvider`) backed by live `ScrollA11yMetrics`.
//! - Dynamic `UiaRaiseNotificationEvent` resolution via `GetModuleHandleW` +
//!   `GetProcAddress` (zero new static DLL imports) with graceful fallback to
//!   `UIA_LiveRegionChangedEventId`.
//! - Overlay UIA lifecycle event helpers (`MenuModeStart`/`End`, `MenuOpened`/
//!   `Closed`, `WindowOpened`/`Closed`, `ToolTipOpened`/`Closed`).

#![allow(non_upper_case_globals)]

use std::collections::HashMap;
use std::ffi::c_void;
use std::mem::ManuallyDrop;
use std::sync::{Arc, Condvar, Mutex, OnceLock, RwLock};
use std::time::{Duration, Instant};

use accesskit::{ActionRequest, NodeId as AkNodeId};
use accesskit_windows::ProviderHook;
use host_a11y::{
    ScrollA11yMetrics, ScrollAmount as HostScrollAmount, VirtualCollectionSnapshot,
    VirtualRowEntry, a11y_to_scene_id, encode_find_item_request, encode_realize_row_request,
    encode_scroll_by_amount_request, encode_scroll_to_percent_request, stable_key_hash,
};
use host_scene::{A11yAnnouncement, AnnouncementKind, AnnouncementPoliteness, NodeId};
use windows::Win32::Foundation::{E_INVALIDARG, HWND as WinRsHwnd};
use windows::Win32::System::Com::SAFEARRAY;
use windows::Win32::System::Ole::{
    SafeArrayAccessData, SafeArrayCreateVector, SafeArrayDestroy, SafeArrayGetLBound,
    SafeArrayGetUBound, SafeArrayPutElement, SafeArrayUnaccessData,
};
use windows::Win32::System::Variant::{
    VARENUM, VARIANT, VARIANT_0, VARIANT_0_0, VARIANT_0_0_0, VT_ARRAY, VT_BOOL, VT_BSTR, VT_I4,
    VT_UNKNOWN,
};
use windows::Win32::UI::Accessibility::{
    IItemContainerProvider, IItemContainerProvider_Impl, IRawElementProviderFragment,
    IRawElementProviderFragment_Impl, IRawElementProviderFragmentRoot, IRawElementProviderSimple,
    IRawElementProviderSimple_Impl, IScrollProvider, IScrollProvider_Impl,
    IVirtualizedItemProvider, IVirtualizedItemProvider_Impl, NavigateDirection,
    NavigateDirection_Parent, NotificationKind, NotificationKind_ActionAborted,
    NotificationKind_ActionCompleted, NotificationKind_ItemAdded, NotificationKind_ItemRemoved,
    NotificationKind_Other, NotificationProcessing, NotificationProcessing_ImportantMostRecent,
    NotificationProcessing_MostRecent, ProviderOptions, ProviderOptions_ServerSideProvider,
    ScrollAmount as UiaScrollAmount, ScrollAmount_LargeDecrement, ScrollAmount_LargeIncrement,
    ScrollAmount_NoAmount, ScrollAmount_SmallDecrement, ScrollAmount_SmallIncrement,
    UIA_AutomationIdPropertyId, UIA_CONTROLTYPE_ID, UIA_ControlTypePropertyId,
    UIA_ControllerForPropertyId, UIA_DataItemControlTypeId, UIA_E_ELEMENTNOTAVAILABLE,
    UIA_E_INVALIDOPERATION, UIA_E_NOTSUPPORTED, UIA_EVENT_ID, UIA_FrameworkIdPropertyId,
    UIA_IsContentElementPropertyId, UIA_IsControlElementPropertyId, UIA_IsEnabledPropertyId,
    UIA_IsOffscreenPropertyId, UIA_ItemContainerPatternId, UIA_LiveRegionChangedEventId,
    UIA_MenuClosedEventId, UIA_MenuModeEndEventId, UIA_MenuModeStartEventId, UIA_MenuOpenedEventId,
    UIA_NamePropertyId, UIA_PATTERN_ID, UIA_PROPERTY_ID, UIA_ScrollPatternId,
    UIA_ScrollPatternNoScroll, UIA_SelectionItemIsSelectedPropertyId, UIA_ToolTipClosedEventId,
    UIA_ToolTipOpenedEventId, UIA_ValueValuePropertyId, UIA_VirtualizedItemPatternId,
    UIA_Window_WindowClosedEventId, UIA_Window_WindowOpenedEventId, UiaAppendRuntimeId,
    UiaHostProviderFromHwnd, UiaRaiseAutomationEvent, UiaRect,
};
use windows::core::{
    BOOL, BSTR, Error, HRESULT, IUnknown, IUnknownImpl, Interface, Ref, Result, implement,
};
use windows_sys::Win32::Foundation::HWND;
use windows_sys::Win32::System::LibraryLoader::{GetModuleHandleW, GetProcAddress};
use windows_sys::Win32::System::Threading::GetCurrentThreadId;
use windows_sys::Win32::UI::WindowsAndMessaging::IsWindow;
use windows_sys::core::w;

/// Maximum time `IVirtualizedItemProvider::Realize()` blocks waiting for the
/// UI thread to scroll and materialize an off-screen row.
const REALIZE_TIMEOUT: Duration = Duration::from_millis(1000);

/// Maximum completion entries retained in [`RealizeBroker`] to keep memory bounded.
const MAX_RETAINED_REALIZATIONS: usize = 256;

/// Thread-safe callback enqueuing an `ActionRequest` onto the owning HWND's
/// `SCENE_A11Y_ACTION` message queue.
pub(crate) type ActionDispatch = Arc<dyn Fn(ActionRequest) + Send + Sync + 'static>;

/// `Send + Sync` wrapper around an in-process `accesskit_windows::PlatformNode`
/// COM interface pointer.
#[derive(Clone, Debug)]
pub(crate) struct SendProvider(pub(crate) IRawElementProviderSimple);

// SAFETY: `SendProvider` exclusively wraps free-threaded in-process Rust COM
// providers created by `accesskit_windows::Adapter::provider_for_node`
// (`PlatformNode` stores `Arc<Context>` with `RwLock<Tree>` + `Mutex` caches
// and uses atomic COM reference counting).
unsafe impl Send for SendProvider {}
// SAFETY: `IRawElementProviderSimple` methods on `PlatformNode` only take
// `&self` and synchronize all internal access via `RwLock`/`Mutex`.
unsafe impl Sync for SendProvider {}

/// Fold a Win32 `HWND` into a deterministic 32-bit UIA `RuntimeId` token.
#[must_use]
pub(crate) fn hwnd_runtime_token(hwnd: HWND) -> i32 {
    let raw = hwnd as usize;
    ((raw ^ (raw >> 32)) as u32) as i32
}

/// Fold a 64-bit `a11y-stable-key` FNV-1a hash into a deterministic 32-bit
/// `RuntimeId` slot component.
#[must_use]
pub(crate) fn stable_hash_to_i32(hash: u64) -> i32 {
    ((hash ^ (hash >> 32)) as u32) as i32
}

/// Canonical `a11y-stable-key` string for a virtualized collection row so
/// off-screen [`VirtualizedItemProvider`] and materialized `PlatformNode`
/// share identical `RuntimeId`s across realization and sorting.
#[allow(dead_code)] // Shared contract with Phase 4 `collections.rs` and tests.
#[must_use]
pub(crate) fn virtual_row_stable_key(container: NodeId, stable_slot: u32) -> String {
    format!("vrow:{}:{stable_slot}", container.raw())
}

/// Canonical `a11y-stable-key` string for a virtualized grid cell so off-screen
/// `IGridProvider::GetItem` and materialized `PlatformNode` share identical
/// `RuntimeId`s across realization and sorting.
#[allow(dead_code)] // Shared contract with Phase 4 `collections.rs` and tests.
#[must_use]
pub(crate) fn virtual_cell_stable_key(
    container: NodeId,
    stable_slot: u32,
    column: usize,
) -> String {
    format!("vcell:{}:{stable_slot}:{column}", container.raw())
}

fn virtual_row_stable_hash(container_ak_id: AkNodeId, entry: &VirtualRowEntry) -> u64 {
    if let Some(sk) = entry.stable_key.as_deref()
        && !sk.is_empty()
    {
        return stable_key_hash(sk);
    }
    if let Some(scene_id) = a11y_to_scene_id(container_ak_id) {
        stable_key_hash(&virtual_row_stable_key(scene_id, entry.stable_slot))
    } else {
        stable_key_hash(&format!(
            "vrow-ak:{}:{}",
            container_ak_id.0, entry.stable_slot
        ))
    }
}

fn virtual_cell_stable_hash(
    container_ak_id: AkNodeId,
    entry: &VirtualRowEntry,
    column: usize,
) -> u64 {
    if let Some(sk) = entry.stable_key.as_deref()
        && !sk.is_empty()
    {
        if let Some(rest) = sk.strip_prefix("vrow:") {
            return stable_key_hash(&format!("vcell:{rest}:{column}"));
        }
        return stable_key_hash(&format!("{sk}:col:{column}"));
    }
    if let Some(scene_id) = a11y_to_scene_id(container_ak_id) {
        stable_key_hash(&virtual_cell_stable_key(
            scene_id,
            entry.stable_slot,
            column,
        ))
    } else {
        stable_key_hash(&format!(
            "vcell-ak:{}:{}:{column}",
            container_ak_id.0, entry.stable_slot
        ))
    }
}

/// Thread-safe snapshot of host-side UIA extension metadata published by
/// `A11yShell` for lock-free/RwLock reads from COM provider callbacks.
#[derive(Clone, Debug, Default)]
pub(crate) struct UiaSidecarSnapshot {
    /// Stable 64-bit hashes from `a11y-stable-key` keyed by AccessKit `NodeId`.
    pub(crate) stable_ids: HashMap<AkNodeId, u64>,
    /// Overlay HWNDs (stored as `usize` for `Send + Sync`) controlled by an
    /// opener/anchor node (`UIA_ControllerForPropertyId`).
    pub(crate) controller_for: HashMap<AkNodeId, Vec<usize>>,
    /// Same-HWND `a11y-controls` providers for nodes that also have cross-HWND
    /// overlay targets, so `UIA_ControllerForPropertyId` merges both without
    /// clobbering AccessKit's same-HWND `controls` relation.
    pub(crate) same_hwnd_controls: HashMap<AkNodeId, Vec<SendProvider>>,
    /// Live viewport/content metrics for scroll containers (`IScrollProvider`).
    pub(crate) scroll_metrics: HashMap<AkNodeId, ScrollA11yMetrics>,
    /// Backing row indices for virtualized collections (`IItemContainerProvider`).
    pub(crate) virtual_collections: HashMap<AkNodeId, Arc<VirtualCollectionSnapshot>>,
    /// Window root `PlatformNode` used as `FragmentRoot` for virtualized items.
    pub(crate) root_provider: Option<SendProvider>,
    /// Live `PlatformNode` providers for virtualized collection containers.
    pub(crate) container_providers: HashMap<AkNodeId, SendProvider>,
    /// Default UIA `ControlType` for off-screen rows of each virtual collection.
    pub(crate) container_item_control_types: HashMap<AkNodeId, UIA_CONTROLTYPE_ID>,
    /// Live `PlatformNode` providers for currently materialized collection rows.
    pub(crate) materialized_rows: HashMap<(AkNodeId, usize), SendProvider>,
    /// Live `PlatformNode` providers keyed by `a11y-stable-key` 64-bit hash.
    pub(crate) materialized_by_stable_hash: HashMap<u64, SendProvider>,
    /// Reverse index from 32-bit stable `RuntimeId` slot to materialized row index.
    pub(crate) materialized_row_indices_by_runtime_id: HashMap<i32, usize>,
}

#[derive(Default)]
struct RealizeState {
    generation: u64,
    closed: bool,
    completed: HashMap<(AkNodeId, usize), u64>,
}

/// Coordinates cross-thread `IVirtualizedItemProvider::Realize()` waits with
/// UI-thread viewport realization without ever deadlocking the UI thread.
pub(crate) struct RealizeBroker {
    ui_thread_id: u32,
    state: Mutex<RealizeState>,
    cvar: Condvar,
}

impl RealizeBroker {
    /// Construct a broker bound to the owning window's Win32 UI thread ID.
    #[must_use]
    pub(crate) fn new(ui_thread_id: u32) -> Self {
        Self {
            ui_thread_id,
            state: Mutex::new(RealizeState::default()),
            cvar: Condvar::new(),
        }
    }

    /// True if the caller is currently executing on the owning window's UI thread.
    #[must_use]
    pub(crate) fn is_ui_thread(&self) -> bool {
        // SAFETY: `GetCurrentThreadId` has no preconditions.
        unsafe { GetCurrentThreadId() == self.ui_thread_id }
    }

    /// Capture the current monotonic generation before enqueueing a realize
    /// request so completions arriving before `wait_for_realize` are never lost.
    #[must_use]
    pub(crate) fn current_generation(&self) -> u64 {
        self.state.lock().map_or(0, |st| st.generation)
    }

    /// Signal that `(container, row_index)` has been scrolled into view and
    /// synced into `accesskit_windows::Adapter`.
    pub(crate) fn notify_complete(&self, container: AkNodeId, row_index: usize) {
        if let Ok(mut st) = self.state.lock() {
            st.generation = st.generation.wrapping_add(1).max(1);
            let cur_gen = st.generation;
            st.completed.insert((container, row_index), cur_gen);
            if st.completed.len() > MAX_RETAINED_REALIZATIONS {
                let cutoff = cur_gen.saturating_sub((MAX_RETAINED_REALIZATIONS / 2) as u64);
                st.completed.retain(|_, &mut g| g >= cutoff);
            }
            self.cvar.notify_all();
        }
    }

    /// Wake all waiting COM threads on window shutdown so teardown never stalls.
    pub(crate) fn cancel_all(&self) {
        if let Ok(mut st) = self.state.lock() {
            st.closed = true;
            self.cvar.notify_all();
        }
    }

    /// Wait up to 1000 ms for `(container, row_index)` to complete realization.
    ///
    /// Returns immediately without blocking when called re-entrantly on the UI
    /// thread so UIA calls originating on the UI thread can never deadlock.
    pub(crate) fn wait_for_realize(
        &self,
        container: AkNodeId,
        row_index: usize,
        start_gen: u64,
    ) -> bool {
        if self.is_ui_thread() {
            return false;
        }
        let Ok(mut guard) = self.state.lock() else {
            return false;
        };
        let deadline = Instant::now() + REALIZE_TIMEOUT;
        loop {
            if guard
                .completed
                .get(&(container, row_index))
                .is_some_and(|&g| g > start_gen)
            {
                return true;
            }
            if guard.closed {
                return false;
            }
            let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
                return false;
            };
            if remaining.is_zero() {
                return false;
            }
            match self.cvar.wait_timeout(guard, remaining) {
                Ok((next_guard, timeout_res)) => {
                    guard = next_guard;
                    if timeout_res.timed_out() {
                        return guard
                            .completed
                            .get(&(container, row_index))
                            .is_some_and(|&g| g > start_gen);
                    }
                }
                Err(_) => return false,
            }
        }
    }
}

#[derive(Default)]
struct FindItemState {
    next_seq: u64,
    closed: bool,
    results: HashMap<u64, Option<VirtualRowEntry>>,
}

/// Coordinates cross-thread off-screen `IItemContainerProvider::FindItemByProperty`
/// lookups against pure-Roc virtualized collections without ever deadlocking the UI thread.
pub(crate) struct FindItemBroker {
    ui_thread_id: u32,
    state: Mutex<FindItemState>,
    cvar: Condvar,
}

impl FindItemBroker {
    /// Construct a broker bound to the owning window's Win32 UI thread ID.
    #[must_use]
    pub(crate) fn new(ui_thread_id: u32) -> Self {
        Self {
            ui_thread_id,
            state: Mutex::new(FindItemState::default()),
            cvar: Condvar::new(),
        }
    }

    /// True if the caller is currently executing on the owning window's UI thread.
    #[must_use]
    pub(crate) fn is_ui_thread(&self) -> bool {
        // SAFETY: `GetCurrentThreadId` has no preconditions.
        unsafe { GetCurrentThreadId() == self.ui_thread_id }
    }

    /// Allocate a unique non-zero sequence number for a pending find request.
    #[must_use]
    pub(crate) fn next_seq(&self) -> u64 {
        if let Ok(mut st) = self.state.lock() {
            st.next_seq = st.next_seq.wrapping_add(1).max(1);
            st.next_seq
        } else {
            1
        }
    }

    /// Deliver the lookup outcome for `seq` and wake any waiting COM thread.
    pub(crate) fn notify_complete(&self, seq: u64, result: Option<VirtualRowEntry>) {
        if let Ok(mut st) = self.state.lock() {
            st.results.insert(seq, result);
            if st.results.len() > MAX_RETAINED_REALIZATIONS {
                let cutoff = seq.saturating_sub((MAX_RETAINED_REALIZATIONS / 2) as u64);
                st.results.retain(|&k, _| k >= cutoff);
            }
            self.cvar.notify_all();
        }
    }

    /// Wake all waiting COM threads on window shutdown so teardown never stalls.
    pub(crate) fn cancel_all(&self) {
        if let Ok(mut st) = self.state.lock() {
            st.closed = true;
            self.cvar.notify_all();
        }
    }

    /// Wait up to 400 ms for `seq` to be answered by the UI thread.
    ///
    /// Returns `None` on timeout, shutdown, or re-entrant UI-thread invocation.
    pub(crate) fn wait_for_find(&self, seq: u64) -> Option<Option<VirtualRowEntry>> {
        if self.is_ui_thread() {
            return None;
        }
        let Ok(mut guard) = self.state.lock() else {
            return None;
        };
        let deadline = Instant::now() + Duration::from_millis(400);
        loop {
            if let Some(found) = guard.results.remove(&seq) {
                return Some(found);
            }
            if guard.closed {
                return None;
            }
            let remaining = deadline.checked_duration_since(Instant::now())?;
            if remaining.is_zero() {
                return None;
            }
            match self.cvar.wait_timeout(guard, remaining) {
                Ok((mut next_guard, timeout_res)) => {
                    if let Some(found) = next_guard.results.remove(&seq) {
                        return Some(found);
                    }
                    if timeout_res.timed_out() {
                        return None;
                    }
                    guard = next_guard;
                }
                Err(_) => return None,
            }
        }
    }
}

/// Host implementation of `accesskit_windows::ProviderHook` backed by
/// [`UiaSidecarSnapshot`], [`RealizeBroker`], and [`FindItemBroker`].
pub(crate) struct HostProviderHook {
    hwnd: usize,
    snapshot: Arc<RwLock<UiaSidecarSnapshot>>,
    realize_broker: Arc<RealizeBroker>,
    find_broker: Arc<FindItemBroker>,
    dispatch_action: ActionDispatch,
}

impl HostProviderHook {
    /// Construct a new hook bound to `hwnd` and shared sidecar state.
    pub(crate) fn new(
        hwnd: HWND,
        snapshot: Arc<RwLock<UiaSidecarSnapshot>>,
        realize_broker: Arc<RealizeBroker>,
        find_broker: Arc<FindItemBroker>,
        dispatch_action: ActionDispatch,
    ) -> Self {
        Self {
            hwnd: hwnd as usize,
            snapshot,
            realize_broker,
            find_broker,
            dispatch_action,
        }
    }

    fn hwnd(&self) -> HWND {
        self.hwnd as HWND
    }
}

impl ProviderHook for HostProviderHook {
    fn get_property_value(
        &self,
        node_id: AkNodeId,
        property_id: UIA_PROPERTY_ID,
    ) -> Option<VARIANT> {
        if property_id != UIA_ControllerForPropertyId {
            return None;
        }
        let (overlay_hwnds, same_hwnd): (Vec<usize>, Vec<SendProvider>) = {
            let guard = self.snapshot.read().ok()?;
            let hwnds = guard.controller_for.get(&node_id)?.clone();
            let local = guard
                .same_hwnd_controls
                .get(&node_id)
                .cloned()
                .unwrap_or_default();
            (hwnds, local)
        };
        if overlay_hwnds.is_empty() {
            return None;
        }
        let mut providers: Vec<IUnknown> =
            Vec::with_capacity(same_hwnd.len() + overlay_hwnds.len());
        for local in same_hwnd {
            if let Ok(unk) = local.0.cast::<IUnknown>() {
                providers.push(unk);
            }
        }
        for raw_hwnd in overlay_hwnds {
            let overlay_hwnd = raw_hwnd as HWND;
            if overlay_hwnd.is_null() {
                continue;
            }
            // SAFETY: `IsWindow` safely validates any HWND value from any thread.
            if unsafe { IsWindow(overlay_hwnd) == 0 } {
                continue;
            }
            let provider = crate::scene::a11y::root_provider_for_hwnd(overlay_hwnd).or_else(|| {
                // SAFETY: `overlay_hwnd` was just validated with `IsWindow`.
                unsafe { UiaHostProviderFromHwnd(WinRsHwnd(overlay_hwnd)).ok() }
            });
            if let Some(p) = provider
                && let Ok(unk) = p.cast::<IUnknown>()
            {
                providers.push(unk);
            }
        }
        if providers.is_empty() {
            return None;
        }
        Some(variant_from_unknown_slice(&providers))
    }

    fn get_pattern_provider(
        &self,
        node_id: AkNodeId,
        pattern_id: UIA_PATTERN_ID,
    ) -> Option<IUnknown> {
        let guard = self.snapshot.read().ok()?;
        match pattern_id {
            UIA_ItemContainerPatternId => {
                if !guard.virtual_collections.contains_key(&node_id) {
                    return None;
                }
                let provider: IItemContainerProvider = ItemContainerProvider {
                    hwnd: self.hwnd,
                    container_ak_id: node_id,
                    snapshot: Arc::clone(&self.snapshot),
                    realize_broker: Arc::clone(&self.realize_broker),
                    find_broker: Arc::clone(&self.find_broker),
                    dispatch_action: Arc::clone(&self.dispatch_action),
                }
                .into();
                provider.cast::<IUnknown>().ok()
            }
            UIA_ScrollPatternId => {
                if !guard.scroll_metrics.contains_key(&node_id) {
                    return None;
                }
                let provider: IScrollProvider = ScrollProvider {
                    node_id,
                    snapshot: Arc::clone(&self.snapshot),
                    dispatch_action: Arc::clone(&self.dispatch_action),
                }
                .into();
                provider.cast::<IUnknown>().ok()
            }
            _ => None,
        }
    }

    fn resolve_virtual_grid_cell(
        &self,
        grid_node_id: AkNodeId,
        row: i32,
        column: i32,
    ) -> Option<IRawElementProviderSimple> {
        if row < 0 || column < 0 {
            return None;
        }
        let row_idx = row as usize;
        let col_idx = column as usize;
        let (vc, existing_live) = {
            let guard = self.snapshot.read().ok()?;
            let vc = Arc::clone(guard.virtual_collections.get(&grid_node_id)?);
            if row_idx >= vc.total_rows || col_idx >= vc.column_count {
                return None;
            }
            let live = find_row_entry(&vc, row_idx).and_then(|entry| {
                let stable_hash = virtual_cell_stable_hash(grid_node_id, entry, col_idx);
                guard.materialized_by_stable_hash.get(&stable_hash).cloned()
            });
            (vc, live)
        };
        if let Some(live) = existing_live {
            return Some(live.0);
        }
        let owned_entry = if let Some(entry) = find_row_entry(&vc, row_idx) {
            entry.clone()
        } else {
            let mut resolved = None;
            if !self.find_broker.is_ui_thread() {
                let seq = self.find_broker.next_seq();
                let req = encode_find_item_request(
                    grid_node_id,
                    seq,
                    "row-index",
                    None,
                    &row_idx.to_string(),
                );
                (self.dispatch_action)(req);
                if let Some(Some(entry)) = self.find_broker.wait_for_find(seq) {
                    resolved = Some(entry);
                }
            }
            resolved.unwrap_or_else(|| VirtualRowEntry {
                row_index: row_idx,
                stable_slot: row_idx as u32,
                stable_key: None,
                key: format!("{row_idx}"),
                name: format!("Row {}", row_idx + 1),
                cell_values: Vec::new(),
                selected: false,
            })
        };
        let entry = &owned_entry;
        let stable_hash = virtual_cell_stable_hash(grid_node_id, entry, col_idx);
        if let Ok(guard) = self.snapshot.read()
            && let Some(live) = guard.materialized_by_stable_hash.get(&stable_hash)
        {
            return Some(live.0.clone());
        }
        let name = entry
            .cell_values
            .get(col_idx)
            .cloned()
            .unwrap_or_else(|| entry.name.clone());
        let value = entry.cell_values.get(col_idx).cloned();
        let runtime_id = [
            UiaAppendRuntimeId as i32,
            hwnd_runtime_token(self.hwnd()),
            stable_hash_to_i32(stable_hash),
        ];
        let provider: IRawElementProviderSimple = VirtualizedItemProvider {
            container_ak_id: grid_node_id,
            row_index: entry.row_index,
            name,
            automation_id: format!("{}:col:{col_idx}", entry.key),
            value,
            selected: entry.selected,
            control_type: UIA_DataItemControlTypeId,
            runtime_id,
            snapshot: Arc::clone(&self.snapshot),
            realize_broker: Arc::clone(&self.realize_broker),
            dispatch_action: Arc::clone(&self.dispatch_action),
        }
        .into();
        Some(provider)
    }

    fn stable_runtime_id(&self, node_id: AkNodeId) -> Option<[i32; 3]> {
        let guard = self.snapshot.read().ok()?;
        let &hash = guard.stable_ids.get(&node_id)?;
        Some([
            UiaAppendRuntimeId as i32,
            hwnd_runtime_token(self.hwnd()),
            stable_hash_to_i32(hash),
        ])
    }
}

fn find_row_entry(vc: &VirtualCollectionSnapshot, row_index: usize) -> Option<&VirtualRowEntry> {
    if let Some(entry) = vc.rows.get(row_index)
        && entry.row_index == row_index
    {
        return Some(entry);
    }
    vc.rows.iter().find(|e| e.row_index == row_index)
}

/// COM `IItemContainerProvider` scanning a [`VirtualCollectionSnapshot`] in
/// pure Rust (`< 2 ms` for 100k rows) and returning either a live materialized
/// `PlatformNode` or a lightweight [`VirtualizedItemProvider`].
#[implement(IItemContainerProvider)]
struct ItemContainerProvider {
    hwnd: usize,
    container_ak_id: AkNodeId,
    snapshot: Arc<RwLock<UiaSidecarSnapshot>>,
    realize_broker: Arc<RealizeBroker>,
    find_broker: Arc<FindItemBroker>,
    dispatch_action: ActionDispatch,
}

#[allow(non_snake_case)]
impl IItemContainerProvider_Impl for ItemContainerProvider_Impl {
    fn FindItemByProperty(
        &self,
        pstartafter: Ref<IRawElementProviderSimple>,
        propertyid: UIA_PROPERTY_ID,
        value: &VARIANT,
    ) -> Result<IRawElementProviderSimple> {
        let (vc, control_type) = {
            let guard = self
                .snapshot
                .read()
                .map_err(|_| Error::from(HRESULT(UIA_E_ELEMENTNOTAVAILABLE as _)))?;
            let Some(vc) = guard.virtual_collections.get(&self.container_ak_id) else {
                return Err(Error::from(HRESULT(UIA_E_ELEMENTNOTAVAILABLE as _)));
            };
            let control_type = guard
                .container_item_control_types
                .get(&self.container_ak_id)
                .copied()
                .unwrap_or(UIA_DataItemControlTypeId);
            (Arc::clone(vc), control_type)
        };

        let (start_pos, start_after_row) = if let Ok(after) = pstartafter.ok() {
            let guard = self
                .snapshot
                .read()
                .map_err(|_| Error::from(HRESULT(UIA_E_ELEMENTNOTAVAILABLE as _)))?;
            let pos =
                start_position_after(after, self.hwnd as HWND, self.container_ak_id, &vc, &guard);
            let after_row = pos
                .checked_sub(1)
                .and_then(|p| vc.rows.get(p))
                .map(|e| e.row_index);
            (pos, after_row)
        } else {
            (0, None)
        };

        let mut matched: Option<VirtualRowEntry> = if start_pos < vc.rows.len() {
            match propertyid {
                UIA_PROPERTY_ID(0) => vc.rows.get(start_pos).cloned(),
                UIA_NamePropertyId => {
                    let target =
                        variant_as_string(value).ok_or_else(|| Error::from(E_INVALIDARG))?;
                    vc.rows[start_pos..]
                        .iter()
                        .find(|entry| {
                            entry.name == target || entry.name.eq_ignore_ascii_case(&target)
                        })
                        .cloned()
                }
                UIA_AutomationIdPropertyId => {
                    let target =
                        variant_as_string(value).ok_or_else(|| Error::from(E_INVALIDARG))?;
                    vc.rows[start_pos..]
                        .iter()
                        .find(|entry| entry.key == target)
                        .cloned()
                }
                UIA_ValueValuePropertyId => {
                    let target =
                        variant_as_string(value).ok_or_else(|| Error::from(E_INVALIDARG))?;
                    vc.rows[start_pos..]
                        .iter()
                        .find(|entry| {
                            entry.cell_values.iter().any(|cell| cell == &target)
                                || entry.name == target
                        })
                        .cloned()
                }
                UIA_SelectionItemIsSelectedPropertyId => {
                    let target = variant_as_bool(value).ok_or_else(|| Error::from(E_INVALIDARG))?;
                    vc.rows[start_pos..]
                        .iter()
                        .find(|entry| entry.selected == target)
                        .cloned()
                }
                _ => return Err(Error::from(HRESULT(UIA_E_NOTSUPPORTED as _))),
            }
        } else {
            None
        };

        if matched.is_none() && vc.total_rows > vc.rows.len() && !self.find_broker.is_ui_thread() {
            let query = match propertyid {
                UIA_PROPERTY_ID(0) => Some(("any", String::new())),
                UIA_NamePropertyId => Some((
                    "name",
                    variant_as_string(value).ok_or_else(|| Error::from(E_INVALIDARG))?,
                )),
                UIA_AutomationIdPropertyId => Some((
                    "key",
                    variant_as_string(value).ok_or_else(|| Error::from(E_INVALIDARG))?,
                )),
                UIA_ValueValuePropertyId => Some((
                    "value",
                    variant_as_string(value).ok_or_else(|| Error::from(E_INVALIDARG))?,
                )),
                UIA_SelectionItemIsSelectedPropertyId => {
                    let b = variant_as_bool(value).ok_or_else(|| Error::from(E_INVALIDARG))?;
                    Some(("selected", if b { "true" } else { "false" }.to_owned()))
                }
                _ => return Err(Error::from(HRESULT(UIA_E_NOTSUPPORTED as _))),
            };
            if let Some((prop, val)) = query {
                let seq = self.find_broker.next_seq();
                let req = encode_find_item_request(
                    self.container_ak_id,
                    seq,
                    prop,
                    start_after_row,
                    &val,
                );
                (self.dispatch_action)(req);
                if let Some(found) = self.find_broker.wait_for_find(seq) {
                    matched = found;
                }
            }
        }

        let Some(entry) = matched.as_ref() else {
            return Err(Error::empty());
        };

        let stable_hash = virtual_row_stable_hash(self.container_ak_id, entry);
        {
            let guard = self
                .snapshot
                .read()
                .map_err(|_| Error::from(HRESULT(UIA_E_ELEMENTNOTAVAILABLE as _)))?;
            if let Some(live) = guard
                .materialized_rows
                .get(&(self.container_ak_id, entry.row_index))
            {
                return Ok(live.0.clone());
            }
            if let Some(live) = guard.materialized_by_stable_hash.get(&stable_hash) {
                return Ok(live.0.clone());
            }
        }

        let runtime_id = [
            UiaAppendRuntimeId as i32,
            hwnd_runtime_token(self.hwnd as HWND),
            stable_hash_to_i32(stable_hash),
        ];
        let value_str = entry.cell_values.first().cloned();
        let provider: IRawElementProviderSimple = VirtualizedItemProvider {
            container_ak_id: self.container_ak_id,
            row_index: entry.row_index,
            name: entry.name.clone(),
            automation_id: entry.key.clone(),
            value: value_str,
            selected: entry.selected,
            control_type,
            runtime_id,
            snapshot: Arc::clone(&self.snapshot),
            realize_broker: Arc::clone(&self.realize_broker),
            dispatch_action: Arc::clone(&self.dispatch_action),
        }
        .into();
        Ok(provider)
    }
}

/// Resolve the starting slice index in `vc.rows` strictly after `after`.
fn start_position_after(
    after: &IRawElementProviderSimple,
    hwnd: HWND,
    container_ak_id: AkNodeId,
    vc: &VirtualCollectionSnapshot,
    snapshot: &UiaSidecarSnapshot,
) -> usize {
    let expected_token = hwnd_runtime_token(hwnd);
    if let Ok(fragment) = after.cast::<IRawElementProviderFragment>()
        && let Ok(sa) = unsafe { fragment.GetRuntimeId() }
        && !sa.is_null()
    {
        let ids = read_and_destroy_i32_safearray(sa);
        if ids.len() == 3 && ids[0] == UiaAppendRuntimeId as i32 && ids[1] == expected_token {
            let slot_i32 = ids[2];
            if let Some(&row_idx) = snapshot
                .materialized_row_indices_by_runtime_id
                .get(&slot_i32)
                && let Some(pos) = vc.rows.iter().position(|e| e.row_index == row_idx)
            {
                return pos.saturating_add(1);
            }
            if let Some(pos) = vc.rows.iter().position(|e| {
                stable_hash_to_i32(virtual_row_stable_hash(container_ak_id, e)) == slot_i32
            }) {
                return pos.saturating_add(1);
            }
        }
    }

    if let Ok(auto_var) = unsafe { after.GetPropertyValue(UIA_AutomationIdPropertyId) }
        && let Some(auto_id) = variant_as_string(&auto_var)
        && !auto_id.is_empty()
        && let Some(pos) = vc.rows.iter().position(|e| e.key == auto_id)
    {
        return pos.saturating_add(1);
    }

    if let Ok(name_var) = unsafe { after.GetPropertyValue(UIA_NamePropertyId) }
        && let Some(name) = variant_as_string(&name_var)
        && !name.is_empty()
        && let Some(pos) = vc.rows.iter().position(|e| e.name == name)
    {
        return pos.saturating_add(1);
    }

    vc.rows.len()
}

/// Lightweight COM provider representing an off-screen row or cell inside a
/// virtualized collection until [`IVirtualizedItemProvider::Realize`] scrolls
/// it into the materialized viewport window.
#[implement(
    IRawElementProviderSimple,
    IRawElementProviderFragment,
    IVirtualizedItemProvider
)]
struct VirtualizedItemProvider {
    container_ak_id: AkNodeId,
    row_index: usize,
    name: String,
    automation_id: String,
    value: Option<String>,
    selected: bool,
    control_type: UIA_CONTROLTYPE_ID,
    runtime_id: [i32; 3],
    snapshot: Arc<RwLock<UiaSidecarSnapshot>>,
    realize_broker: Arc<RealizeBroker>,
    dispatch_action: ActionDispatch,
}

#[allow(non_snake_case)]
impl IRawElementProviderSimple_Impl for VirtualizedItemProvider_Impl {
    fn ProviderOptions(&self) -> Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider)
    }

    fn GetPatternProvider(&self, patternid: UIA_PATTERN_ID) -> Result<IUnknown> {
        if patternid == UIA_VirtualizedItemPatternId {
            let iface: IVirtualizedItemProvider = self.to_interface();
            return iface.cast::<IUnknown>();
        }
        Err(Error::empty())
    }

    fn GetPropertyValue(&self, propertyid: UIA_PROPERTY_ID) -> Result<VARIANT> {
        let variant = match propertyid {
            UIA_NamePropertyId => VARIANT::from(BSTR::from(&self.name)),
            UIA_AutomationIdPropertyId => VARIANT::from(BSTR::from(&self.automation_id)),
            UIA_ControlTypePropertyId => VARIANT::from(self.control_type.0),
            UIA_IsOffscreenPropertyId => VARIANT::from(true),
            UIA_IsControlElementPropertyId => VARIANT::from(true),
            UIA_IsContentElementPropertyId => VARIANT::from(true),
            UIA_IsEnabledPropertyId => VARIANT::from(true),
            UIA_FrameworkIdPropertyId => VARIANT::from(BSTR::from("AccessKit")),
            UIA_ValueValuePropertyId => match self.value.as_deref() {
                Some(v) => VARIANT::from(BSTR::from(v)),
                None => VARIANT::default(),
            },
            UIA_SelectionItemIsSelectedPropertyId => VARIANT::from(self.selected),
            _ => VARIANT::default(),
        };
        Ok(variant)
    }

    fn HostRawElementProvider(&self) -> Result<IRawElementProviderSimple> {
        Err(Error::empty())
    }
}

#[allow(non_snake_case)]
impl IRawElementProviderFragment_Impl for VirtualizedItemProvider_Impl {
    fn Navigate(&self, direction: NavigateDirection) -> Result<IRawElementProviderFragment> {
        if direction == NavigateDirection_Parent {
            let parent = self
                .snapshot
                .read()
                .ok()
                .and_then(|g| g.container_providers.get(&self.container_ak_id).cloned());
            if let Some(p) = parent {
                return p.0.cast::<IRawElementProviderFragment>();
            }
        }
        Err(Error::empty())
    }

    fn GetRuntimeId(&self) -> Result<*mut SAFEARRAY> {
        Ok(safe_array_from_i32_slice(&self.runtime_id))
    }

    fn BoundingRectangle(&self) -> Result<UiaRect> {
        Ok(UiaRect::default())
    }

    fn GetEmbeddedFragmentRoots(&self) -> Result<*mut SAFEARRAY> {
        Ok(std::ptr::null_mut())
    }

    fn SetFocus(&self) -> Result<()> {
        self.Realize()
    }

    fn FragmentRoot(&self) -> Result<IRawElementProviderFragmentRoot> {
        let root = self
            .snapshot
            .read()
            .ok()
            .and_then(|g| g.root_provider.clone());
        match root {
            Some(r) => r.0.cast::<IRawElementProviderFragmentRoot>(),
            None => Err(Error::empty()),
        }
    }
}

#[allow(non_snake_case)]
impl IVirtualizedItemProvider_Impl for VirtualizedItemProvider_Impl {
    fn Realize(&self) -> Result<()> {
        let start_gen = self.realize_broker.current_generation();
        let req = encode_realize_row_request(self.container_ak_id, self.row_index);
        (self.dispatch_action)(req);
        let _ =
            self.realize_broker
                .wait_for_realize(self.container_ak_id, self.row_index, start_gen);
        Ok(())
    }
}

/// COM `IScrollProvider` backed by live [`ScrollA11yMetrics`] in
/// [`UiaSidecarSnapshot`].
#[implement(IScrollProvider)]
struct ScrollProvider {
    node_id: AkNodeId,
    snapshot: Arc<RwLock<UiaSidecarSnapshot>>,
    dispatch_action: ActionDispatch,
}

impl ScrollProvider {
    fn metrics(&self) -> Result<ScrollA11yMetrics> {
        let guard = self
            .snapshot
            .read()
            .map_err(|_| Error::from(HRESULT(UIA_E_ELEMENTNOTAVAILABLE as _)))?;
        guard
            .scroll_metrics
            .get(&self.node_id)
            .copied()
            .ok_or_else(|| Error::from(HRESULT(UIA_E_ELEMENTNOTAVAILABLE as _)))
    }
}

#[allow(non_snake_case)]
impl IScrollProvider_Impl for ScrollProvider_Impl {
    fn Scroll(
        &self,
        horizontalamount: UiaScrollAmount,
        verticalamount: UiaScrollAmount,
    ) -> Result<()> {
        let metrics = self.metrics()?;
        let h = map_uia_scroll_amount(horizontalamount)?;
        let v = map_uia_scroll_amount(verticalamount)?;
        if (h != HostScrollAmount::NoAmount && !metrics.horizontally_scrollable())
            || (v != HostScrollAmount::NoAmount && !metrics.vertically_scrollable())
        {
            return Err(Error::from(HRESULT(UIA_E_INVALIDOPERATION as _)));
        }
        let req = encode_scroll_by_amount_request(self.node_id, h, v);
        (self.dispatch_action)(req);
        Ok(())
    }

    fn SetScrollPercent(&self, horizontalpercent: f64, verticalpercent: f64) -> Result<()> {
        let metrics = self.metrics()?;
        let h = parse_uia_scroll_percent(horizontalpercent)?;
        let v = parse_uia_scroll_percent(verticalpercent)?;
        if (h.is_some() && !metrics.horizontally_scrollable())
            || (v.is_some() && !metrics.vertically_scrollable())
        {
            return Err(Error::from(HRESULT(UIA_E_INVALIDOPERATION as _)));
        }
        let req = encode_scroll_to_percent_request(self.node_id, h, v);
        (self.dispatch_action)(req);
        Ok(())
    }

    fn HorizontalScrollPercent(&self) -> Result<f64> {
        let metrics = self.metrics()?;
        Ok(metrics
            .horizontal_scroll_percent()
            .unwrap_or(UIA_ScrollPatternNoScroll))
    }

    fn VerticalScrollPercent(&self) -> Result<f64> {
        let metrics = self.metrics()?;
        Ok(metrics
            .vertical_scroll_percent()
            .unwrap_or(UIA_ScrollPatternNoScroll))
    }

    fn HorizontalViewSize(&self) -> Result<f64> {
        Ok(self.metrics()?.horizontal_view_size())
    }

    fn VerticalViewSize(&self) -> Result<f64> {
        Ok(self.metrics()?.vertical_view_size())
    }

    fn HorizontallyScrollable(&self) -> Result<BOOL> {
        Ok(BOOL::from(self.metrics()?.horizontally_scrollable()))
    }

    fn VerticallyScrollable(&self) -> Result<BOOL> {
        Ok(BOOL::from(self.metrics()?.vertically_scrollable()))
    }
}

fn map_uia_scroll_amount(amount: UiaScrollAmount) -> Result<HostScrollAmount> {
    match amount {
        ScrollAmount_LargeDecrement => Ok(HostScrollAmount::LargeDecrement),
        ScrollAmount_SmallDecrement => Ok(HostScrollAmount::SmallDecrement),
        ScrollAmount_NoAmount => Ok(HostScrollAmount::NoAmount),
        ScrollAmount_LargeIncrement => Ok(HostScrollAmount::LargeIncrement),
        ScrollAmount_SmallIncrement => Ok(HostScrollAmount::SmallIncrement),
        _ => Err(Error::from(E_INVALIDARG)),
    }
}

fn parse_uia_scroll_percent(pct: f64) -> Result<Option<f64>> {
    if !pct.is_finite() {
        return Err(Error::from(E_INVALIDARG));
    }
    if (pct - UIA_ScrollPatternNoScroll).abs() <= f64::EPSILON {
        return Ok(None);
    }
    if (0.0..=100.0).contains(&pct) {
        Ok(Some(pct))
    } else {
        Err(Error::from(E_INVALIDARG))
    }
}

type UiaRaiseNotificationEventFn = unsafe extern "system" fn(
    provider: *mut c_void,
    notification_kind: NotificationKind,
    notification_processing: NotificationProcessing,
    display_string: *mut c_void,
    activity_id: *mut c_void,
) -> HRESULT;

static UIA_RAISE_NOTIFICATION_EVENT: OnceLock<Option<UiaRaiseNotificationEventFn>> =
    OnceLock::new();

fn resolve_uia_raise_notification_event() -> Option<UiaRaiseNotificationEventFn> {
    *UIA_RAISE_NOTIFICATION_EVENT.get_or_init(|| {
        // SAFETY: `UIAutomationCore.dll` is already loaded in-process by
        // `accesskit_windows::Adapter` (`UiaLookupId`); we look up the
        // Windows 10 1709+ export dynamically so no static DLL import is added.
        unsafe {
            let module = GetModuleHandleW(w!("UIAutomationCore.dll"));
            if module.is_null() {
                return None;
            }
            let proc = GetProcAddress(module, c"UiaRaiseNotificationEvent".as_ptr().cast())?;
            Some(std::mem::transmute::<
                unsafe extern "system" fn() -> isize,
                UiaRaiseNotificationEventFn,
            >(proc))
        }
    })
}

/// Raise a UIA notification event (`UiaRaiseNotificationEvent`) for `ann`,
/// falling back cleanly to `UIA_LiveRegionChangedEventId` on hosts lacking the
/// Windows 10 1709+ export.
///
/// Must be called outside any `RefCell` borrow on `App` or `SceneHost`.
pub(crate) fn raise_notification_event(
    provider: &IRawElementProviderSimple,
    ann: &A11yAnnouncement,
) {
    if let Some(func) = resolve_uia_raise_notification_event() {
        let kind = match ann.kind {
            AnnouncementKind::ActionCompleted => NotificationKind_ActionCompleted,
            AnnouncementKind::ActionAborted => NotificationKind_ActionAborted,
            AnnouncementKind::ItemAdded => NotificationKind_ItemAdded,
            AnnouncementKind::ItemRemoved => NotificationKind_ItemRemoved,
            AnnouncementKind::Other => NotificationKind_Other,
        };
        let processing = match ann.politeness {
            AnnouncementPoliteness::Polite => NotificationProcessing_MostRecent,
            AnnouncementPoliteness::Assertive => NotificationProcessing_ImportantMostRecent,
        };
        let display = BSTR::from(&ann.text);
        let activity = BSTR::from(&ann.activity_id);
        // SAFETY: `provider` is a live `IRawElementProviderSimple`, and both
        // `BSTR` values remain alive for the duration of the FFI call with
        // their raw ABI matching `windows-0.62.2`'s `UiaRaiseNotificationEvent`.
        let hr = unsafe {
            func(
                provider.as_raw(),
                kind,
                processing,
                std::mem::transmute_copy(&display),
                std::mem::transmute_copy(&activity),
            )
        };
        if hr.is_ok() {
            return;
        }
    }
    raise_simple_event(provider, UIA_LiveRegionChangedEventId);
}

fn raise_simple_event(provider: &IRawElementProviderSimple, event_id: UIA_EVENT_ID) {
    // SAFETY: Caller guarantees `provider` is valid and no `RefCell` is borrowed.
    let _ = unsafe { UiaRaiseAutomationEvent(provider, event_id) };
}

/// Raise `UIA_MenuModeStartEventId` when a top-level menu loop opens.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_menu_mode_start(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_MenuModeStartEventId);
}

/// Raise `UIA_MenuModeEndEventId` when the last menu closes.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_menu_mode_end(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_MenuModeEndEventId);
}

/// Raise `UIA_MenuOpenedEventId` on an opening menu or submenu surface.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_menu_opened(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_MenuOpenedEventId);
}

/// Raise `UIA_MenuClosedEventId` on a closing menu or submenu surface.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_menu_closed(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_MenuClosedEventId);
}

/// Raise `UIA_Window_WindowOpenedEventId` on an opening dialog/flyout surface.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_window_opened(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_Window_WindowOpenedEventId);
}

/// Raise `UIA_Window_WindowClosedEventId` on a closing dialog/flyout surface.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_window_closed(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_Window_WindowClosedEventId);
}

/// Raise `UIA_ToolTipOpenedEventId` when a non-focusable tooltip shows.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_tooltip_opened(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_ToolTipOpenedEventId);
}

/// Raise `UIA_ToolTipClosedEventId` when a tooltip hides.
#[allow(dead_code)] // Wired by Phase 4 overlay lifecycle integration.
pub(crate) fn raise_tooltip_closed(provider: &IRawElementProviderSimple) {
    raise_simple_event(provider, UIA_ToolTipClosedEventId);
}

fn safe_array_from_i32_slice(slice: &[i32]) -> *mut SAFEARRAY {
    // SAFETY: Creating a 1D `VT_I4` SAFEARRAY of `slice.len()` elements and
    // populating every index `0..slice.len()`.
    unsafe {
        let sa = SafeArrayCreateVector(VT_I4, 0, slice.len().try_into().unwrap_or(0));
        assert!(!sa.is_null(), "SAFEARRAY(VT_I4) allocation failed");
        for (idx, item) in slice.iter().enumerate() {
            let i = idx as i32;
            let _ = SafeArrayPutElement(sa, &i, (item as *const i32).cast());
        }
        sa
    }
}

fn variant_from_unknown_slice(slice: &[IUnknown]) -> VARIANT {
    // SAFETY: Creating a 1D `VT_UNKNOWN` SAFEARRAY; `SafeArrayPutElement`
    // calls `AddRef` on each `IUnknown` raw pointer it receives, and the
    // returned `VARIANT` takes ownership of `parray`.
    unsafe {
        let sa = SafeArrayCreateVector(VT_UNKNOWN, 0, slice.len().try_into().unwrap_or(0));
        assert!(!sa.is_null(), "SAFEARRAY(VT_UNKNOWN) allocation failed");
        for (idx, item) in slice.iter().enumerate() {
            let i = idx as i32;
            let _ = SafeArrayPutElement(sa, &i, item.as_raw());
        }
        VARIANT {
            Anonymous: VARIANT_0 {
                Anonymous: ManuallyDrop::new(VARIANT_0_0 {
                    vt: VARENUM(VT_ARRAY.0 | VT_UNKNOWN.0),
                    wReserved1: 0,
                    wReserved2: 0,
                    wReserved3: 0,
                    Anonymous: VARIANT_0_0_0 { parray: sa },
                }),
            },
        }
    }
}

fn read_and_destroy_i32_safearray(sa: *mut SAFEARRAY) -> Vec<i32> {
    if sa.is_null() {
        return Vec::new();
    }
    let mut out = Vec::new();
    // SAFETY: `sa` is an owned 1D `VT_I4` SAFEARRAY returned by `GetRuntimeId`.
    // We access its contiguous buffer, copy the elements, unaccess, and destroy.
    unsafe {
        if let (Ok(lb), Ok(ub)) = (SafeArrayGetLBound(sa, 1), SafeArrayGetUBound(sa, 1))
            && ub >= lb
        {
            let count = (ub - lb + 1) as usize;
            let mut data: *mut c_void = std::ptr::null_mut();
            if SafeArrayAccessData(sa, &mut data).is_ok() {
                if !data.is_null() {
                    let slice = std::slice::from_raw_parts(data.cast::<i32>(), count);
                    out.extend_from_slice(slice);
                }
                let _ = SafeArrayUnaccessData(sa);
            }
        }
        let _ = SafeArrayDestroy(sa);
    }
    out
}

fn variant_as_string(v: &VARIANT) -> Option<String> {
    // SAFETY: Reading the tagged union field matching `vt == VT_BSTR`.
    unsafe {
        let inner = &v.Anonymous.Anonymous;
        if inner.vt == VT_BSTR {
            Some(inner.Anonymous.bstrVal.to_string())
        } else {
            None
        }
    }
}

fn variant_as_bool(v: &VARIANT) -> Option<bool> {
    // SAFETY: Reading the tagged union field matching `vt == VT_BOOL`.
    unsafe {
        let inner = &v.Anonymous.Anonymous;
        if inner.vt == VT_BOOL {
            Some(inner.Anonymous.boolVal.as_bool())
        } else {
            None
        }
    }
}
