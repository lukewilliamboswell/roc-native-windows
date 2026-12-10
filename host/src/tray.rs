//! Opt-in Windows system tray icon (`Shell_NotifyIconW` v4) and Fluent cursor
//! tray menu host, gated behind `Grants.tray` (`Feature::Tray`) via a
//! dead-strippable vtable so apps without `Grants.tray` never import
//! `Shell_NotifyIconW`.

use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::io::Read;
use std::path::PathBuf;
use std::ptr::{null, null_mut};

use host_desktop::tray_replay::{
    TOOLTIP_BUFFER_LEN, TrayAction, TrayGuid, TrayIconSource, TraySpec, TrayState,
};
use host_policy::grants::Feature;
use windows::Win32::Graphics::Imaging::{
    CLSID_WICImagingFactory, GUID_WICPixelFormat32bppBGRA, IWICBitmapScaler, IWICImagingFactory,
    WICBitmapInterpolationModeFant, WICDecodeMetadataCacheOnDemand,
};
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance, IStream};
use windows::Win32::UI::Shell::SHCreateMemStream;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, RECT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CreateBitmap, CreateDIBSection, DIB_RGB_COLORS, HBITMAP,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::UI::HiDpi::{GetDpiForWindow, GetSystemMetricsForDpi};
use windows_sys::Win32::UI::Shell::{
    NIF_GUID, NIF_ICON, NIF_MESSAGE, NIF_SHOWTIP, NIF_TIP, NIM_ADD, NIM_DELETE, NIM_MODIFY,
    NIM_SETVERSION, NIN_SELECT, NOTIFYICON_VERSION_4, NOTIFYICONDATAW, Shell_NotifyIconW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CreateIconFromResourceEx, CreateIconIndirect, CreateWindowExW, DefWindowProcW, DestroyIcon,
    DestroyWindow, GetCursorPos, GetWindowLongPtrW, HICON, ICONINFO, IDI_APPLICATION, IMAGE_ICON,
    IsWindow, LR_DEFAULTCOLOR, LoadIconW, LoadImageW, LookupIconIdFromDirectoryEx, PostMessageW,
    RegisterClassExW, RegisterWindowMessageW, SM_CXSMICON, SM_CYSMICON, SetForegroundWindow,
    SetWindowLongPtrW, WM_ACTIVATE, WM_ACTIVATEAPP, WM_APP, WM_CANCELMODE, WM_CONTEXTMENU,
    WM_DISPLAYCHANGE, WM_DPICHANGED, WM_LBUTTONDBLCLK, WM_LBUTTONUP, WM_MBUTTONUP, WM_NULL,
    WM_RBUTTONUP, WNDCLASSEXW, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_POPUP,
};
use windows_sys::core::{GUID, PCWSTR, w};

use crate::Result;
use crate::scene::SceneWireEvent;
use crate::scene::overlay::OVERLAY_EVENTS;
use crate::scene::overlay::bridge::OverlayBridge;
use crate::scene::tokens::SceneTokens;
use crate::win32::com::Apartment;
use crate::win32::{last_error, wake_pump};
use crate::wire::{Key as WireKey, Kind as WireKind, Tree as WireTree};

/// Notification icon callback message (`NOTIFYICONDATAW.uCallbackMessage`).
pub(crate) const TRAY_CALLBACK: u32 = WM_APP + 15;
/// Posted after KB135788 `WM_NULL` dismiss sync completes on the tray owner window.
pub(crate) const TRAY_MENU_DISMISS_SYNC: u32 = WM_APP + 16;

const TRAY_OWNER_CLASS: PCWSTR = w!("RocSignalsTrayOwner");
const MAX_ICON_ASSET_BYTES: u64 = 4 * 1024 * 1024;

/// High-level tray interaction event delivered to Roc on `"tray-event"`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum TrayEventKind {
    Click,
    DoubleClick,
    MiddleClick,
    ContextMenu,
}

impl TrayEventKind {
    pub(crate) const fn wire_payload(self) -> &'static str {
        match self {
            Self::Click => "click",
            Self::DoubleClick => "double-click",
            Self::MiddleClick => "middle-click",
            Self::ContextMenu => "context-menu",
        }
    }
}

/// Drained UI events produced by the tray host during a poll tick.
pub(crate) struct TrayPollOutput {
    pub(crate) tray_events: Vec<(WireKey, TrayEventKind)>,
    pub(crate) menu_events: Vec<SceneWireEvent>,
}

/// Dead-strippable vtable installed ONLY by `roc_windows_register_tray`.
#[derive(Clone, Copy)]
struct TrayVtable {
    create: fn(bool, String) -> Result<*mut ()>,
    sync: fn(*mut (), &WireTree, Option<WireKey>, &SceneTokens, f32) -> Result<()>,
    poll: fn(*mut ()) -> Result<TrayPollOutput>,
    inject_event: fn(*mut (), TrayEventKind, Option<(i32, i32)>),
    inject_taskbar_created: fn(*mut ()),
    is_active: fn(*mut ()) -> bool,
    current_tooltip: fn(*mut ()) -> Option<String>,
    shutdown: fn(*mut ()),
    destroy: fn(*mut ()),
}

thread_local! {
    static TRAY_VTABLE: Cell<Option<TrayVtable>> = const { Cell::new(None) };
}

/// Hosted registration entrypoint called by `Grants.tray` during startup.
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_tray() -> u8 {
    crate::grants::register(Feature::Tray, install_tray)
}

fn install_tray() {
    TRAY_VTABLE.set(Some(TrayVtable {
        create: tray_create,
        sync: tray_sync,
        poll: tray_poll,
        inject_event: tray_inject_event,
        inject_taskbar_created: tray_inject_taskbar_created,
        is_active: tray_is_active,
        current_tooltip: tray_current_tooltip,
        shutdown: tray_shutdown,
        destroy: tray_destroy,
    }));
}

#[cfg(test)]
pub(crate) fn register_tray_for_tests() {
    install_tray();
}

/// Opaque UI-thread handle to an active tray host. When `Grants.tray` was not
/// registered, `TrayHandle::new` returns `Ok(None)` without referencing any
/// Win32 shell APIs.
pub(crate) struct TrayHandle {
    ptr: *mut (),
    vtable: TrayVtable,
}

impl TrayHandle {
    pub(crate) fn new(driven: bool, app_identity: String) -> Result<Option<Self>> {
        let Some(vtable) = TRAY_VTABLE.get() else {
            return Ok(None);
        };
        let ptr = (vtable.create)(driven, app_identity)?;
        Ok(Some(Self { ptr, vtable }))
    }

    pub(crate) fn sync(
        &mut self,
        tree: &WireTree,
        tray_key: Option<WireKey>,
        tokens: &SceneTokens,
        scale: f32,
    ) -> Result<()> {
        (self.vtable.sync)(self.ptr, tree, tray_key, tokens, scale)
    }

    pub(crate) fn poll(&mut self) -> Result<TrayPollOutput> {
        (self.vtable.poll)(self.ptr)
    }

    pub(crate) fn inject_event(&mut self, kind: TrayEventKind, anchor: Option<(i32, i32)>) {
        (self.vtable.inject_event)(self.ptr, kind, anchor);
    }

    pub(crate) fn inject_taskbar_created(&mut self) {
        (self.vtable.inject_taskbar_created)(self.ptr);
    }

    #[allow(dead_code)]
    pub(crate) fn is_active(&self) -> bool {
        (self.vtable.is_active)(self.ptr)
    }

    #[allow(dead_code)]
    pub(crate) fn current_tooltip(&self) -> Option<String> {
        (self.vtable.current_tooltip)(self.ptr)
    }

    pub(crate) fn shutdown(&mut self) {
        (self.vtable.shutdown)(self.ptr);
    }
}

impl Drop for TrayHandle {
    fn drop(&mut self) {
        (self.vtable.destroy)(self.ptr);
    }
}

// -----------------------------------------------------------------------------
// Concrete Win32 + spec implementation (dead-stripped unless `Grants.tray`)
// -----------------------------------------------------------------------------

/// Per-owner-HWND shared mailbox written by `tray_wnd_proc` without re-entering
/// `APP.borrow_mut()`.
struct TrayWndMailbox {
    taskbar_created_msg: u32,
    taskbar_created_pending: bool,
    dpi_changed_pending: bool,
    dismiss_sync_pending: bool,
    queued_events: VecDeque<(TrayEventKind, (i32, i32))>,
    owner_messages: VecDeque<(u32, WPARAM, LPARAM)>,
}

struct OwnedIcon(HICON);

impl Drop for OwnedIcon {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: `OwnedIcon` exclusively owns this non-shared `HICON`.
            unsafe { DestroyIcon(self.0) };
        }
    }
}

struct TrayHost {
    driven: bool,
    owner_hwnd: HWND,
    mailbox: Box<RefCell<TrayWndMailbox>>,
    state: TrayState,
    current_key: Option<WireKey>,
    icon: Option<OwnedIcon>,
    dpi: u32,
    last_anchor: (i32, i32),
    menu_open_last: bool,
    overlay_bridge: Option<OverlayBridge>,
}

fn tray_create(driven: bool, app_identity: String) -> Result<*mut ()> {
    let identity = if app_identity.trim().is_empty() {
        "roc-native-windows".to_owned()
    } else {
        app_identity
    };
    let state = TrayState::new(identity).map_err(|e| e.to_string())?;
    let taskbar_created_msg = if driven {
        0
    } else {
        // SAFETY: Registers the standard Windows Explorer taskbar restart broadcast message.
        unsafe { RegisterWindowMessageW(w!("TaskbarCreated")) }
    };
    let mut mailbox = Box::new(RefCell::new(TrayWndMailbox {
        taskbar_created_msg,
        taskbar_created_pending: false,
        dpi_changed_pending: false,
        dismiss_sync_pending: false,
        queued_events: VecDeque::new(),
        owner_messages: VecDeque::new(),
    }));
    let owner_hwnd = if driven {
        null_mut()
    } else {
        create_tray_owner_window(std::ptr::from_mut(mailbox.as_mut()))?
    };
    let dpi = query_hwnd_dpi(owner_hwnd);
    let overlay_bridge = (!owner_hwnd.is_null()).then(|| OverlayBridge::new(owner_hwnd));
    let host = Box::new(TrayHost {
        driven,
        owner_hwnd,
        mailbox,
        state,
        current_key: None,
        icon: None,
        dpi,
        last_anchor: (100, 100),
        menu_open_last: false,
        overlay_bridge,
    });
    Ok(Box::into_raw(host).cast())
}

fn tray_sync(
    raw: *mut (),
    tree: &WireTree,
    tray_key: Option<WireKey>,
    tokens: &SceneTokens,
    scale: f32,
) -> Result<()> {
    // SAFETY: `raw` is a live `Box<TrayHost>` owned by `TrayHandle` on the UI thread.
    let host = unsafe { &mut *raw.cast::<TrayHost>() };
    host.sync(tree, tray_key, tokens, scale)
}

fn tray_poll(raw: *mut ()) -> Result<TrayPollOutput> {
    // SAFETY: `raw` is a live `Box<TrayHost>` owned by `TrayHandle` on the UI thread.
    let host = unsafe { &mut *raw.cast::<TrayHost>() };
    host.poll()
}

fn tray_inject_event(raw: *mut (), kind: TrayEventKind, anchor: Option<(i32, i32)>) {
    // SAFETY: `raw` is a live `Box<TrayHost>` owned by `TrayHandle` on the UI thread.
    let host = unsafe { &mut *raw.cast::<TrayHost>() };
    let pt = anchor.unwrap_or(host.last_anchor);
    host.last_anchor = pt;
    host.mailbox
        .borrow_mut()
        .queued_events
        .push_back((kind, pt));
}

fn tray_inject_taskbar_created(raw: *mut ()) {
    // SAFETY: `raw` is a live `Box<TrayHost>` owned by `TrayHandle` on the UI thread.
    let host = unsafe { &mut *raw.cast::<TrayHost>() };
    host.mailbox.borrow_mut().taskbar_created_pending = true;
}

fn tray_is_active(raw: *mut ()) -> bool {
    // SAFETY: `raw` is a live `Box<TrayHost>` owned by `TrayHandle` on the UI thread.
    let host = unsafe { &*raw.cast::<TrayHost>() };
    host.state.current_guid().is_some()
}

fn tray_current_tooltip(raw: *mut ()) -> Option<String> {
    // SAFETY: `raw` is a live `Box<TrayHost>` owned by `TrayHandle` on the UI thread.
    let host = unsafe { &*raw.cast::<TrayHost>() };
    host.state.current_spec().map(|s| s.tooltip.clone())
}

fn tray_shutdown(raw: *mut ()) {
    // SAFETY: `raw` is a live `Box<TrayHost>` owned by `TrayHandle` on the UI thread.
    let host = unsafe { &mut *raw.cast::<TrayHost>() };
    host.shutdown();
}

fn tray_destroy(raw: *mut ()) {
    if raw.is_null() {
        return;
    }
    // SAFETY: Reclaims the `Box<TrayHost>` created by `tray_create`.
    let mut host = unsafe { Box::from_raw(raw.cast::<TrayHost>()) };
    host.shutdown();
    host.overlay_bridge = None;
    if !host.owner_hwnd.is_null() {
        // SAFETY: Clear user data pointer before destroying the window so
        // `WM_NCDESTROY` cannot touch freed mailbox memory.
        unsafe {
            SetWindowLongPtrW(
                host.owner_hwnd,
                windows_sys::Win32::UI::WindowsAndMessaging::GWLP_USERDATA,
                0,
            );
            if IsWindow(host.owner_hwnd) != 0 {
                DestroyWindow(host.owner_hwnd);
            }
        }
        host.owner_hwnd = null_mut();
    }
}

impl TrayHost {
    fn sync(
        &mut self,
        tree: &WireTree,
        tray_key: Option<WireKey>,
        tokens: &SceneTokens,
        scale: f32,
    ) -> Result<()> {
        self.current_key = tray_key;
        let desired = tray_key.and_then(|key| parse_tray_spec(tree, key));
        let actions = self.state.sync(desired).map_err(|e| e.to_string())?;
        self.execute_actions(actions)?;

        // Sync `<ui-tray-menu>` overlay subtree (if any) onto our dedicated
        // tray owner window's `OverlayBridge`.
        let menu_overlay_key = tray_key.and_then(|key| find_tray_menu_overlay_key(tree, key));
        let menu_wants_open = menu_overlay_key
            .and_then(|k| tree.contains(k).then(|| tree.node(k).attr("overlay-open")))
            .flatten()
            .is_some_and(|v| matches!(v.trim(), "true" | "1"));

        if menu_wants_open && !self.menu_open_last {
            if let Ok(actions) = self.state.request_menu_open(self.last_anchor) {
                self.execute_actions(actions)?;
            }
        } else if !menu_wants_open && self.menu_open_last {
            let actions = self.state.request_menu_dismiss();
            self.execute_actions(actions)?;
        }
        self.menu_open_last = menu_wants_open;

        if let Some(bridge) = self.overlay_bridge.as_mut() {
            bridge.set_tokens(tokens.clone());
            let anchor = self.last_anchor;
            let keys: Vec<WireKey> = menu_overlay_key.into_iter().collect();
            bridge.sync_from_wire(
                tree,
                &keys,
                |_| {
                    Some(RECT {
                        left: anchor.0,
                        top: anchor.1,
                        right: anchor.0 + 1,
                        bottom: anchor.1 + 1,
                    })
                },
                scale,
            )?;
        }
        Ok(())
    }

    fn poll(&mut self) -> Result<TrayPollOutput> {
        let (taskbar_created, dpi_changed, dismiss_sync, events, owner_msgs) = {
            let mut mb = self.mailbox.borrow_mut();
            let tc = std::mem::take(&mut mb.taskbar_created_pending);
            let dc = std::mem::take(&mut mb.dpi_changed_pending);
            let ds = std::mem::take(&mut mb.dismiss_sync_pending);
            let ev: Vec<_> = mb.queued_events.drain(..).collect();
            let om: Vec<_> = mb.owner_messages.drain(..).collect();
            (tc, dc, ds, ev, om)
        };

        if dismiss_sync {
            self.state.on_dismiss_sync_complete();
        }
        if taskbar_created {
            self.state.on_taskbar_created();
            if let Some(action) = self.state.plan_replay() {
                self.execute_actions(vec![action])?;
            }
        }
        if dpi_changed && !self.driven {
            let next_dpi = query_hwnd_dpi(self.owner_hwnd);
            if next_dpi != self.dpi {
                self.dpi = next_dpi;
                if let (Some(guid), Some(spec)) = (
                    self.state.current_guid(),
                    self.state.current_spec().cloned(),
                ) {
                    let (tooltip_utf16, tooltip_len) =
                        host_desktop::tray_replay::encode_tooltip_utf16(&spec.tooltip);
                    self.execute_actions(vec![TrayAction::Modify {
                        guid,
                        icon_changed: true,
                        tooltip_changed: false,
                        spec,
                        tooltip_utf16,
                        tooltip_len,
                    }])?;
                }
            }
        }

        let mut menu_events = Vec::new();
        if let Some(bridge) = self.overlay_bridge.as_mut() {
            for (msg, wparam, lparam) in owner_msgs {
                let _ = bridge.handle_owner_message(msg, wparam, lparam);
            }
            menu_events = bridge.drain_events();
            if menu_events.iter().any(|e| e.event == "overlay-dismiss") {
                self.menu_open_last = false;
                let actions = self.state.request_menu_dismiss();
                self.execute_actions(actions)?;
            }
        }

        let mut tray_events = Vec::new();
        for (kind, pt) in events {
            self.last_anchor = pt;
            if let Some(key) = self.current_key {
                tray_events.push((key, kind));
            }
        }

        Ok(TrayPollOutput {
            tray_events,
            menu_events,
        })
    }

    fn shutdown(&mut self) {
        let actions = self.state.shutdown();
        let _ = self.execute_actions(actions);
        self.icon = None;
        self.menu_open_last = false;
    }

    fn execute_actions(&mut self, actions: Vec<TrayAction>) -> Result<()> {
        for action in actions {
            match action {
                TrayAction::Add {
                    guid,
                    spec,
                    tooltip_utf16,
                    ..
                } => {
                    if self.driven {
                        self.state.on_add_succeeded();
                        continue;
                    }
                    let icon = load_tray_icon(&spec.icon, self.dpi);
                    let hicon = icon.as_ref().map_or(null_mut(), |i| i.0);
                    if self.shell_add(guid, hicon, &tooltip_utf16) {
                        self.icon = icon;
                        self.state.on_add_succeeded();
                    } else if let Ok(TrayAction::DeleteThenAdd {
                        guid: retry_guid,
                        tooltip_utf16: retry_tip,
                        ..
                    }) = self.state.on_add_failed()
                    {
                        self.shell_delete(retry_guid);
                        if self.shell_add(retry_guid, hicon, &retry_tip) {
                            self.icon = icon;
                            self.state.on_add_succeeded();
                        }
                    }
                }
                TrayAction::Modify {
                    guid,
                    icon_changed,
                    tooltip_changed,
                    spec,
                    tooltip_utf16,
                    ..
                } => {
                    if self.driven {
                        continue;
                    }
                    let new_icon = if icon_changed {
                        load_tray_icon(&spec.icon, self.dpi)
                    } else {
                        None
                    };
                    let mut flags = NIF_GUID | NIF_SHOWTIP;
                    let mut hicon = null_mut();
                    if icon_changed {
                        hicon = new_icon
                            .as_ref()
                            .or(self.icon.as_ref())
                            .map_or(null_mut(), |i| i.0);
                        flags |= NIF_ICON;
                    }
                    if tooltip_changed {
                        flags |= NIF_TIP;
                    }
                    let mut nid = base_nid(self.owner_hwnd, guid, flags);
                    nid.hIcon = hicon;
                    nid.szTip = tooltip_utf16;
                    // SAFETY: `nid` has valid `cbSize`, live `owner_hwnd`, and valid handles.
                    let ok = unsafe { Shell_NotifyIconW(NIM_MODIFY, &nid) != 0 };
                    if ok && icon_changed {
                        // Atomic swap: replace and drop old HICON strictly after NIM_MODIFY.
                        self.icon = new_icon;
                    }
                }
                TrayAction::Delete { guid } => {
                    if !self.driven {
                        self.shell_delete(guid);
                    }
                    self.icon = None;
                }
                TrayAction::DeleteThenAdd {
                    guid,
                    spec,
                    tooltip_utf16,
                    ..
                } => {
                    if !self.driven {
                        self.shell_delete(guid);
                        let icon = load_tray_icon(&spec.icon, self.dpi);
                        let hicon = icon.as_ref().map_or(null_mut(), |i| i.0);
                        if self.shell_add(guid, hicon, &tooltip_utf16) {
                            self.icon = icon;
                            self.state.on_add_succeeded();
                        }
                    }
                }
                TrayAction::ShowMenu { anchor } => {
                    self.last_anchor = anchor;
                    if !self.driven && !self.owner_hwnd.is_null() {
                        // KB135788: Bring the hidden tray owner window to foreground
                        // before displaying a popup menu so clicking outside dismisses it.
                        // SAFETY: `owner_hwnd` is a live window on this UI thread.
                        unsafe {
                            SetForegroundWindow(self.owner_hwnd);
                        }
                    }
                }
                TrayAction::PostDismissSync => {
                    if self.driven || self.owner_hwnd.is_null() {
                        self.state.on_dismiss_sync_complete();
                    } else {
                        // KB135788: Post `WM_NULL` to force a task switch so the next
                        // tray right-click opens cleanly on the first click.
                        // SAFETY: `owner_hwnd` is a live window on this UI thread.
                        unsafe {
                            PostMessageW(self.owner_hwnd, WM_NULL, 0, 0);
                            PostMessageW(self.owner_hwnd, TRAY_MENU_DISMISS_SYNC, 0, 0);
                        }
                    }
                }
            }
        }
        Ok(())
    }

    fn shell_add(&self, guid: TrayGuid, hicon: HICON, tooltip: &[u16; TOOLTIP_BUFFER_LEN]) -> bool {
        if self.owner_hwnd.is_null() {
            return false;
        }
        let mut nid = base_nid(
            self.owner_hwnd,
            guid,
            NIF_ICON | NIF_TIP | NIF_MESSAGE | NIF_GUID | NIF_SHOWTIP,
        );
        nid.uCallbackMessage = TRAY_CALLBACK;
        nid.hIcon = hicon;
        nid.szTip = *tooltip;
        // SAFETY: `nid` is initialized with `cbSize = size_of::<NOTIFYICONDATAW>()`.
        let added = unsafe { Shell_NotifyIconW(NIM_ADD, &nid) != 0 };
        if !added {
            return false;
        }
        let mut ver = base_nid(self.owner_hwnd, guid, NIF_GUID);
        ver.Anonymous.uVersion = NOTIFYICON_VERSION_4;
        // SAFETY: `ver` configures version 4 callback semantics for the just-added icon.
        unsafe {
            Shell_NotifyIconW(NIM_SETVERSION, &ver);
        }
        true
    }

    fn shell_delete(&self, guid: TrayGuid) {
        if self.owner_hwnd.is_null() {
            return;
        }
        let nid = base_nid(self.owner_hwnd, guid, NIF_GUID);
        // SAFETY: `NIM_DELETE` removes the notification icon matching `(hWnd, guidItem)`.
        unsafe {
            Shell_NotifyIconW(NIM_DELETE, &nid);
        }
    }
}

fn base_nid(hwnd: HWND, guid: TrayGuid, flags: u32) -> NOTIFYICONDATAW {
    let (data1, data2, data3, data4) = guid.to_guid_parts();
    NOTIFYICONDATAW {
        cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: hwnd,
        uFlags: flags,
        guidItem: GUID {
            data1,
            data2,
            data3,
            data4,
        },
        ..Default::default()
    }
}

fn parse_tray_spec(tree: &WireTree, key: WireKey) -> Option<TraySpec> {
    if !tree.contains(key) {
        return None;
    }
    let node = tree.node(key);
    let tray_key = node
        .attr("tray-key")
        .filter(|s| !s.is_empty())
        .unwrap_or("main")
        .to_owned();
    let icon = match node.attr("tray-icon").unwrap_or("app") {
        "app" | "" => TrayIconSource::AppIcon,
        other => {
            let asset = other.strip_prefix("asset:").unwrap_or(other);
            TrayIconSource::Asset(asset.to_owned())
        }
    };
    let tooltip = node.attr("tray-tooltip").unwrap_or("").to_owned();
    Some(TraySpec {
        key: tray_key,
        icon,
        tooltip,
    })
}

fn find_tray_menu_overlay_key(tree: &WireTree, tray_key: WireKey) -> Option<WireKey> {
    if !tree.contains(tray_key) {
        return None;
    }
    for &child in &tree.node(tray_key).children {
        if !tree.contains(child) {
            continue;
        }
        let cnode = tree.node(child);
        if matches!(&cnode.kind, WireKind::Element(tag) if tag == "ui-tray-menu") {
            for &menu_child in &cnode.children {
                if tree.contains(menu_child)
                    && tree.node(menu_child).attr("overlay-kind") == Some("menu")
                {
                    return Some(menu_child);
                }
            }
        } else if cnode.attr("overlay-kind") == Some("menu") {
            return Some(child);
        }
    }
    None
}

fn query_hwnd_dpi(hwnd: HWND) -> u32 {
    if !hwnd.is_null() {
        // SAFETY: `GetDpiForWindow` safely queries the DPI of a live HWND.
        let dpi = unsafe { GetDpiForWindow(hwnd) };
        if dpi > 0 {
            return dpi;
        }
    }
    96
}

fn create_tray_owner_window(mailbox_ptr: *mut RefCell<TrayWndMailbox>) -> Result<HWND> {
    // SAFETY: Registers a dedicated non-`HWND_MESSAGE` hidden top-level owner
    // window class so Explorer's `TaskbarCreated` broadcast is delivered.
    unsafe {
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(tray_wnd_proc),
            hInstance: instance,
            lpszClassName: TRAY_OWNER_CLASS,
            ..Default::default()
        };
        let _ = RegisterClassExW(&wc);
        let hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
            TRAY_OWNER_CLASS,
            w!(""),
            WS_POPUP,
            0,
            0,
            0,
            0,
            null_mut(),
            null_mut(),
            instance,
            null(),
        );
        if hwnd.is_null() {
            return Err(last_error("cannot create tray owner window"));
        }
        SetWindowLongPtrW(
            hwnd,
            windows_sys::Win32::UI::WindowsAndMessaging::GWLP_USERDATA,
            mailbox_ptr as isize,
        );
        Ok(hwnd)
    }
}

unsafe extern "system" fn tray_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    // SAFETY: `GWLP_USERDATA` points to `TrayHost::mailbox` while `TrayHost` is alive
    // and is cleared to 0 prior to `DestroyWindow`.
    let raw = unsafe {
        GetWindowLongPtrW(
            hwnd,
            windows_sys::Win32::UI::WindowsAndMessaging::GWLP_USERDATA,
        )
    };
    if raw != 0 {
        let mailbox = unsafe { &*(raw as *const RefCell<TrayWndMailbox>) };
        if let Ok(mut mb) = mailbox.try_borrow_mut() {
            if mb.taskbar_created_msg != 0 && msg == mb.taskbar_created_msg {
                mb.taskbar_created_pending = true;
                wake_pump();
                return 0;
            }
            match msg {
                TRAY_CALLBACK => {
                    const NIN_KEYSELECT: u32 = NIN_SELECT | 1;
                    let event_code = (lparam as u32) & 0xFFFF;
                    let kind = match event_code {
                        NIN_SELECT | NIN_KEYSELECT | WM_LBUTTONUP => Some(TrayEventKind::Click),
                        WM_LBUTTONDBLCLK => Some(TrayEventKind::DoubleClick),
                        WM_MBUTTONUP => Some(TrayEventKind::MiddleClick),
                        WM_CONTEXTMENU | WM_RBUTTONUP => Some(TrayEventKind::ContextMenu),
                        _ => None,
                    };
                    if let Some(kind) = kind {
                        // In NOTIFYICON_VERSION_4, WPARAM packs the anchor screen X/Y,
                        // falling back to GetCursorPos if zero.
                        let wx = i32::from((wparam as u32 & 0xFFFF) as i16);
                        let wy = i32::from(((wparam as u32 >> 16) & 0xFFFF) as i16);
                        let pt = if wx != 0 || wy != 0 {
                            (wx, wy)
                        } else {
                            let mut cur = POINT::default();
                            // SAFETY: Queries current cursor screen coordinates.
                            if unsafe { GetCursorPos(&mut cur) } != 0 {
                                (cur.x, cur.y)
                            } else {
                                (100, 100)
                            }
                        };
                        mb.queued_events.push_back((kind, pt));
                        wake_pump();
                    }
                    return 0;
                }
                TRAY_MENU_DISMISS_SYNC => {
                    mb.dismiss_sync_pending = true;
                    wake_pump();
                    return 0;
                }
                WM_DPICHANGED | WM_DISPLAYCHANGE => {
                    mb.dpi_changed_pending = true;
                    mb.owner_messages.push_back((msg, wparam, lparam));
                    wake_pump();
                }
                OVERLAY_EVENTS | WM_ACTIVATE | WM_ACTIVATEAPP | WM_CANCELMODE => {
                    mb.owner_messages.push_back((msg, wparam, lparam));
                    wake_pump();
                }
                _ => {}
            }
        }
    }
    // SAFETY: Standard fallback window procedure for unhandled messages.
    unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
}

// -----------------------------------------------------------------------------
// DPI-crisp HICON loader (AppIcon, .ico, and WIC PNG/BMP/JPG -> CreateIconIndirect)
// -----------------------------------------------------------------------------

fn load_tray_icon(source: &TrayIconSource, dpi: u32) -> Option<OwnedIcon> {
    // SAFETY: Queries standard small tray icon pixel dimensions for `dpi`.
    let cx = unsafe { GetSystemMetricsForDpi(SM_CXSMICON, dpi) }.max(16);
    let cy = unsafe { GetSystemMetricsForDpi(SM_CYSMICON, dpi) }.max(16);

    match source {
        TrayIconSource::AppIcon => load_app_icon(cx, cy),
        TrayIconSource::Asset(name) => {
            load_asset_icon(name, cx, cy).or_else(|| load_app_icon(cx, cy))
        }
    }
}

fn load_app_icon(cx: i32, cy: i32) -> Option<OwnedIcon> {
    // SAFETY: Loads the embedded app icon resource at exact DPI metrics; no LR_SHARED
    // means we own the returned HICON and must call DestroyIcon.
    let handle = unsafe {
        LoadImageW(
            GetModuleHandleW(null()),
            std::ptr::without_provenance(usize::from(crate::win32::resources::APP_ICON)),
            IMAGE_ICON,
            cx,
            cy,
            0,
        )
    };
    if !handle.is_null() {
        return Some(OwnedIcon(handle));
    }
    // Fallback to a copied system default application icon when running unbundled.
    // SAFETY: `LoadIconW` returns a shared stock icon; `CopyIcon` creates an owned copy.
    let stock = unsafe { LoadIconW(null_mut(), IDI_APPLICATION) };
    if stock.is_null() {
        return None;
    }
    let owned = unsafe { windows_sys::Win32::UI::WindowsAndMessaging::CopyIcon(stock) };
    (!owned.is_null()).then_some(OwnedIcon(owned))
}

fn asset_root_dir() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let dir = exe.parent()?;
    let assets = dir.join("assets");
    if assets.is_dir() {
        Some(assets)
    } else {
        Some(dir.to_path_buf())
    }
}

fn load_asset_icon(name: &str, cx: i32, cy: i32) -> Option<OwnedIcon> {
    let resolved = crate::asset_catalog::resolve(name).ok()?;
    let root = asset_root_dir()?;
    let mut file = crate::rooted::read_asset(&root, resolved).ok()?;
    let meta = file.metadata().ok()?;
    if meta.len() == 0 || meta.len() > MAX_ICON_ASSET_BYTES {
        return None;
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.read_to_end(&mut bytes).ok()?;
    icon_from_bytes(&bytes, cx, cy)
}

fn icon_from_bytes(bytes: &[u8], cx: i32, cy: i32) -> Option<OwnedIcon> {
    // Check for .ico header: reserved=0, type=1, count>=1.
    if bytes.len() >= 22
        && bytes[0] == 0
        && bytes[1] == 0
        && bytes[2] == 1
        && bytes[3] == 0
        && u16::from_le_bytes([bytes[4], bytes[5]]) >= 1
        && let Some(icon) = icon_from_ico_bytes(bytes, cx, cy)
    {
        return Some(icon);
    }
    icon_from_wic_bytes(bytes, cx, cy)
}

fn icon_from_ico_bytes(bytes: &[u8], cx: i32, cy: i32) -> Option<OwnedIcon> {
    // Parse ICONDIR + ICONDIRENTRY manually to avoid unsafe directory offset casts,
    // pick the best entry closest to (cx, cy) with highest bpp, and call
    // `CreateIconFromResourceEx` on the slice.
    let count = usize::from(u16::from_le_bytes([bytes[4], bytes[5]]));
    let table_end = 6usize.checked_add(count.checked_mul(16)?)?;
    if bytes.len() < table_end {
        return None;
    }
    let mut best: Option<(i32, u16, usize, usize)> = None;
    for i in 0..count {
        let off = 6 + i * 16;
        let w = if bytes[off] == 0 {
            256i32
        } else {
            i32::from(bytes[off])
        };
        let h = if bytes[off + 1] == 0 {
            256i32
        } else {
            i32::from(bytes[off + 1])
        };
        let bpp = u16::from_le_bytes([bytes[off + 6], bytes[off + 7]]);
        let size = u32::from_le_bytes(bytes[off + 8..off + 12].try_into().ok()?) as usize;
        let img_off = u32::from_le_bytes(bytes[off + 12..off + 16].try_into().ok()?) as usize;
        let end = img_off.checked_add(size)?;
        if size == 0 || end > bytes.len() {
            continue;
        }
        let dist = (w - cx).abs() + (h - cy).abs();
        let better = match best {
            None => true,
            Some((best_dist, best_bpp, _, _)) => {
                dist < best_dist || (dist == best_dist && bpp > best_bpp)
            }
        };
        if better {
            best = Some((dist, bpp, img_off, size));
        }
    }
    let (_, _, img_off, size) = best?;
    let slice = &bytes[img_off..img_off + size];
    // SAFETY: `slice` is a valid in-bounds ICO resource image (DIB or PNG).
    let handle = unsafe {
        CreateIconFromResourceEx(
            slice.as_ptr(),
            size as u32,
            1,
            0x0003_0000,
            cx,
            cy,
            LR_DEFAULTCOLOR,
        )
    };
    if !handle.is_null() {
        return Some(OwnedIcon(handle));
    }
    // Reference `LookupIconIdFromDirectoryEx` only on raw resource directories if needed.
    let _ = LookupIconIdFromDirectoryEx;
    None
}

fn icon_from_wic_bytes(bytes: &[u8], cx: i32, cy: i32) -> Option<OwnedIcon> {
    let w = u32::try_from(cx).ok()?.max(1);
    let h = u32::try_from(cy).ok()?.max(1);
    let _com = Apartment::ensure_any().ok()?;

    // SAFETY: WIC COM decoding from an in-memory IStream into a 32bpp BGRA buffer,
    // followed by CreateDIBSection + CreateBitmap + CreateIconIndirect with strict
    // immediate DeleteObject cleanup of both bitmaps.
    unsafe {
        let factory: IWICImagingFactory =
            CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).ok()?;
        let stream: IStream = SHCreateMemStream(Some(bytes))?;
        let decoder = factory
            .CreateDecoderFromStream(&stream, null(), WICDecodeMetadataCacheOnDemand)
            .ok()?;
        let frame = decoder.GetFrame(0).ok()?;

        let scaler: IWICBitmapScaler = factory.CreateBitmapScaler().ok()?;
        scaler
            .Initialize(&frame, w, h, WICBitmapInterpolationModeFant)
            .ok()?;

        let converter = factory.CreateFormatConverter().ok()?;
        converter
            .Initialize(
                &scaler,
                &GUID_WICPixelFormat32bppBGRA,
                windows::Win32::Graphics::Imaging::WICBitmapDitherTypeNone,
                None,
                0.0,
                windows::Win32::Graphics::Imaging::WICBitmapPaletteTypeCustom,
            )
            .ok()?;

        let stride = w.checked_mul(4)?;
        let buf_len = (stride as usize).checked_mul(h as usize)?;
        let mut bgra = vec![0u8; buf_len];
        converter.CopyPixels(null(), stride, &mut bgra).ok()?;

        icon_from_bgra_pixels(w, h, &bgra)
    }
}

fn icon_from_bgra_pixels(width: u32, height: u32, bgra: &[u8]) -> Option<OwnedIcon> {
    let expected = (width as usize)
        .checked_mul(height as usize)?
        .checked_mul(4)?;
    if bgra.len() != expected || width == 0 || height == 0 {
        return None;
    }
    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: i32::try_from(width).ok()?,
            // Negative height creates a top-down 32bpp DIB matching WIC output.
            biHeight: -i32::try_from(height).ok()?,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB,
            ..BITMAPINFOHEADER::default()
        },
        bmiColors: Default::default(),
    };
    let mut bits: *mut std::ffi::c_void = null_mut();
    // SAFETY: `CreateDIBSection` allocates a top-down 32bpp color bitmap; we copy
    // exact byte count into `bits`, create a monochrome mask, call
    // `CreateIconIndirect`, and unconditionally delete both HBITMAPs.
    unsafe {
        let hbm_color: HBITMAP =
            CreateDIBSection(null_mut(), &bmi, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
        if hbm_color.is_null() || bits.is_null() {
            if !hbm_color.is_null() {
                crate::native::delete_object(hbm_color);
            }
            return None;
        }
        std::ptr::copy_nonoverlapping(bgra.as_ptr(), bits.cast::<u8>(), expected);

        let hbm_mask: HBITMAP = CreateBitmap(width as i32, height as i32, 1, 1, null());
        if hbm_mask.is_null() {
            crate::native::delete_object(hbm_color);
            return None;
        }

        let info = ICONINFO {
            fIcon: 1,
            xHotspot: 0,
            yHotspot: 0,
            hbmMask: hbm_mask,
            hbmColor: hbm_color,
        };
        let hicon = CreateIconIndirect(&info);
        crate::native::delete_object(hbm_mask);
        crate::native::delete_object(hbm_color);
        (!hicon.is_null()).then_some(OwnedIcon(hicon))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::System::Threading::{
        GR_GDIOBJECTS, GR_USEROBJECTS, GetCurrentProcess, GetGuiResources,
    };

    fn minimal_png_1x1() -> Vec<u8> {
        // Minimal valid 1x1 RGBA PNG (blue opaque pixel).
        vec![
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
            0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00,
            0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78,
            0x9C, 0x63, 0x60, 0x60, 0xF8, 0xCF, 0x00, 0x00, 0x02, 0x02, 0x01, 0x00, 0x35, 0x5F,
            0x9F, 0xB8, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ]
    }

    fn minimal_ico_1x1() -> Vec<u8> {
        // ICONDIR wrapping the 1x1 PNG entry (Vista+ PNG-in-ICO format).
        let png = minimal_png_1x1();
        let mut ico = Vec::with_capacity(22 + png.len());
        ico.extend_from_slice(&[0, 0, 1, 0, 1, 0]); // ICONDIR
        ico.extend_from_slice(&[1, 1, 0, 0, 1, 0, 32, 0]); // w, h, colors, res, planes, bpp
        ico.extend_from_slice(&(png.len() as u32).to_le_bytes()); // bytes in res
        ico.extend_from_slice(&22u32.to_le_bytes()); // image offset
        ico.extend_from_slice(&png);
        ico
    }

    #[test]
    fn tray_icon_creation_and_destruction_leaks_zero_gdi_or_user_handles() {
        // Warm up WIC once so lazy COM/GDI caches don't skew delta.
        let png = minimal_png_1x1();
        let ico = minimal_ico_1x1();
        drop(icon_from_bytes(&png, 16, 16));
        drop(icon_from_bytes(&ico, 16, 16));

        // SAFETY: Queries current process GDI/USER object counts.
        let (gdi_before, user_before) = unsafe {
            let proc = GetCurrentProcess();
            (
                GetGuiResources(proc, GR_GDIOBJECTS),
                GetGuiResources(proc, GR_USEROBJECTS),
            )
        };

        // Run 40 cycles (120 icons = 360 GDI/USER objects if leaked) and verify
        // process handle count stays bounded even alongside parallel test threads.
        for _ in 0..40 {
            let png_icon = icon_from_bytes(&png, 24, 24).expect("PNG icon");
            assert!(!png_icon.0.is_null());
            drop(png_icon);

            let ico_icon = icon_from_bytes(&ico, 16, 16).expect("ICO icon");
            assert!(!ico_icon.0.is_null());
            drop(ico_icon);

            let raw_bgra = [0xFFu8, 0x80, 0x20, 0xFF].repeat(16 * 16);
            let raw_icon = icon_from_bgra_pixels(16, 16, &raw_bgra).expect("raw BGRA icon");
            assert!(!raw_icon.0.is_null());
            drop(raw_icon);
        }

        // SAFETY: Queries current process GDI/USER object counts after dropping all icons.
        let (gdi_after, user_after) = unsafe {
            let proc = GetCurrentProcess();
            (
                GetGuiResources(proc, GR_GDIOBJECTS),
                GetGuiResources(proc, GR_USEROBJECTS),
            )
        };
        assert!(
            gdi_after.saturating_sub(gdi_before) < 32,
            "GDI object leak detected: before={gdi_before} after={gdi_after}"
        );
        assert!(
            user_after.saturating_sub(user_before) < 32,
            "USER object leak detected: before={user_before} after={user_after}"
        );
    }

    #[test]
    fn driven_tray_host_handles_sync_and_taskbar_replay_without_shell_calls() {
        register_tray_for_tests();
        let mut handle = TrayHandle::new(true, "Acme.Test".to_owned())
            .unwrap()
            .expect("vtable installed");
        let mut cmds = crate::wire_builder::Commands::new();
        cmds.element(1, 0, 0, "ui-tray");
        cmds.attr(1, "tray-key", Some("main"));
        cmds.attr(1, "tray-icon", Some("app"));
        cmds.attr(1, "tray-tooltip", Some("3 items"));
        let mut tree = WireTree::new();
        let mut reader = crate::wire::Reader::new(cmds.bytes());
        while !reader.done() {
            let op = reader.u8().unwrap();
            assert!(tree.command(op, &mut reader).unwrap());
        }
        let tokens = SceneTokens::default_light();
        handle.sync(&tree, Some(1), &tokens, 1.0).unwrap();
        assert!(handle.is_active());
        assert_eq!(handle.current_tooltip().as_deref(), Some("3 items"));

        handle.inject_taskbar_created();
        handle.inject_event(TrayEventKind::Click, Some((320, 1040)));
        let polled = handle.poll().unwrap();
        assert_eq!(polled.tray_events, vec![(1, TrayEventKind::Click)]);
        assert!(handle.is_active());

        handle.sync(&tree, None, &tokens, 1.0).unwrap();
        assert!(!handle.is_active());
    }
}
