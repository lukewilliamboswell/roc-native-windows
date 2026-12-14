//! Opt-in Windows 11 native toast notifications (`ToastNotificationManager`),
//! unpackaged AUMID registration, Action Center history management, and
//! deterministic `VirtualNotificationSink` for `--test` mode.
//!
//! All WinRT and AUMID Win32 symbols live behind `NotificationsVtable`,
//! installed exclusively by `roc_windows_register_notifications`, so apps
//! without `Grants.notifications` dead-strip them completely under LTO (D11).

use std::cell::Cell;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::ptr::{null, null_mut};
use std::sync::{Mutex, OnceLock, mpsc};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use host_desktop::toast_xml::{
    ToastActionTarget, ToastActivationKind, ToastAudio, ToastButton, ToastDuration, ToastScenario,
    ToastSpec, ToastXmlError, build_toast_xml, decode_activation_args, validate_group,
    validate_tag,
};
use host_policy::grants::{Feature, Grant};
use windows::Data::Xml::Dom::XmlDocument;
use windows::Foundation::{DateTime, IReference, PropertyValue, TypedEventHandler};
use windows::UI::Notifications::{
    NotificationSetting, ToastActivatedEventArgs, ToastDismissalReason, ToastDismissedEventArgs,
    ToastNotification, ToastNotificationManager,
};
use windows::core::{HSTRING, IInspectable, Interface};
use windows_sys::Win32::System::Registry::{
    HKEY, HKEY_CURRENT_USER, KEY_WRITE, REG_OPTION_NON_VOLATILE, REG_SZ, RegCloseKey,
    RegCreateKeyExW, RegSetValueExW,
};
use windows_sys::Win32::UI::Shell::SetCurrentProcessExplicitAppUserModelID;

use crate::Result;
use crate::roc_platform_abi::RocListWith;
use crate::win32::com::Apartment;
use crate::win32::{wake_pump, wide};
use crate::wire::{Reader, service_answer};

/// Service request kinds matching `platform/Notifications.roc`.
pub(crate) const KIND_SEND: u16 = 208;
pub(crate) const KIND_DISMISS: u16 = 209;
pub(crate) const KIND_CLEAR_ALL: u16 = 210;
pub(crate) const KIND_EVENTS: u16 = 211;
pub(crate) const KIND_STATUS: u16 = 212;

/// Service answer tags matching `platform/Notifications.roc`.
pub(crate) const TAG_OK: u16 = 240;
pub(crate) const TAG_ERR: u16 = 241;
pub(crate) const TAG_ACTIVATED: u16 = 242;
pub(crate) const TAG_DISMISSED: u16 = 243;
pub(crate) const TAG_STATUS: u16 = 244;

/// Maximum pending toasts tracked in the virtual sink (matches `TooManyPending`).
const MAX_PENDING_TOASTS: usize = 64;

/// Effective Windows notification setting for this app's AUMID.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum NotificationStatus {
    #[default]
    Enabled,
    DisabledForApp,
    DisabledForUser,
    DisabledByPolicy,
    Unavailable,
}

impl NotificationStatus {
    pub(crate) const fn code(self) -> u8 {
        match self {
            Self::Enabled => 0,
            Self::DisabledForApp => 1,
            Self::DisabledForUser => 2,
            Self::DisabledByPolicy => 3,
            Self::Unavailable => 4,
        }
    }

    pub(crate) fn parse_spec(word: &str) -> Option<Self> {
        match word.trim() {
            "enabled" => Some(Self::Enabled),
            "disabled-for-app" => Some(Self::DisabledForApp),
            "disabled-for-user" => Some(Self::DisabledForUser),
            "disabled-by-policy" => Some(Self::DisabledByPolicy),
            "unavailable" => Some(Self::Unavailable),
            _ => None,
        }
    }
}

/// Toast dismissal reason delivered to `Notifications.events`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum DismissReason {
    UserCanceled,
    ApplicationHidden,
    TimedOut,
}

impl DismissReason {
    pub(crate) const fn code(self) -> u8 {
        match self {
            Self::UserCanceled => 0,
            Self::ApplicationHidden => 1,
            Self::TimedOut => 2,
        }
    }

    pub(crate) fn parse_spec(word: &str) -> Option<Self> {
        match word.trim() {
            "user-canceled" | "user" => Some(Self::UserCanceled),
            "application-hidden" | "app-hidden" => Some(Self::ApplicationHidden),
            "timed-out" | "timeout" => Some(Self::TimedOut),
            _ => None,
        }
    }
}

/// Live or virtual toast activation/dismissal event delivered to Roc.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum NotificationEvent {
    Activated {
        tag: String,
        group: String,
        action: ToastActionTarget,
        payload: String,
        foreground: bool,
    },
    Dismissed {
        tag: String,
        group: String,
        reason: DismissReason,
    },
}

impl NotificationEvent {
    /// Encode this event as a subscription service answer (`ends = false`).
    pub(crate) fn encode_answer(&self) -> Vec<u8> {
        match self {
            Self::Activated {
                tag,
                group,
                action,
                payload,
                ..
            } => {
                let mut body = Vec::new();
                put_str(&mut body, tag);
                put_str(&mut body, group);
                match action {
                    ToastActionTarget::Body => body.push(0),
                    ToastActionTarget::Button(id) => {
                        body.push(1);
                        put_str(&mut body, id);
                    }
                }
                put_str(&mut body, payload);
                service_answer(false, TAG_ACTIVATED, 0, &body)
            }
            Self::Dismissed { tag, group, reason } => {
                let mut body = Vec::new();
                put_str(&mut body, tag);
                put_str(&mut body, group);
                body.push(reason.code());
                service_answer(false, TAG_DISMISSED, 0, &body)
            }
        }
    }
}

/// Decoded send request ready for either the live WinRT backend or virtual sink.
#[derive(Clone, Debug)]
pub(crate) struct SendRequest {
    pub(crate) spec: ToastSpec,
    pub(crate) app_logo_asset: Option<String>,
    pub(crate) hero_image_asset: Option<String>,
}

/// Decoded dismiss request (`tag.is_empty()` selects `dismiss_group`).
#[derive(Clone, Debug)]
pub(crate) struct DismissRequest {
    pub(crate) tag: String,
    pub(crate) group: String,
}

#[derive(Clone, Copy)]
struct NotificationsVtable {
    send: fn(&str, &str, SendRequest) -> Vec<u8>,
    dismiss: fn(&str, &str, DismissRequest) -> Vec<u8>,
    clear_all: fn(&str, &str) -> Vec<u8>,
    status: fn(&str, &str) -> Vec<u8>,
    drain_events: fn() -> Vec<NotificationEvent>,
}

thread_local! {
    static NOTIFICATIONS_VTABLE: Cell<Option<NotificationsVtable>> = const { Cell::new(None) };
}

/// Hosted registration entrypoint called by `Grants.notifications` during startup.
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_notifications(arg0: RocListWith<u8, false>) -> u8 {
    let bytes = arg0.as_slice().to_vec();
    // SAFETY: Roc transferred ownership of `arg0` for this registration call.
    unsafe { arg0.release_bytes() };
    crate::grants::register_with(
        Feature::Notifications,
        Grant::Notifications(bytes),
        install_notifications,
    )
}

fn install_notifications() {
    NOTIFICATIONS_VTABLE.set(Some(NotificationsVtable {
        send: live_send,
        dismiss: live_dismiss,
        clear_all: live_clear_all,
        status: live_status,
        drain_events: drain_live_events,
    }));
}

/// Return the live vtable if `Grants.notifications` was registered.
pub(crate) fn is_installed() -> bool {
    NOTIFICATIONS_VTABLE.get().is_some()
}

pub(crate) fn not_granted_answer() -> Vec<u8> {
    service_answer(true, TAG_ERR, 0, &[1])
}

pub(crate) fn refused_answer() -> Vec<u8> {
    service_answer(true, TAG_ERR, 0, &[9])
}

pub(crate) fn ok_answer() -> Vec<u8> {
    service_answer(true, TAG_OK, 0, &[])
}

pub(crate) fn err_answer(code: u8) -> Vec<u8> {
    service_answer(true, TAG_ERR, 0, &[code])
}

pub(crate) fn invalid_field_answer(field: u8) -> Vec<u8> {
    service_answer(true, TAG_ERR, 0, &[6, field])
}

pub(crate) fn status_answer(status: NotificationStatus) -> Vec<u8> {
    service_answer(true, TAG_STATUS, 0, &[status.code()])
}

/// Dispatch a live `Notifications.send` job function (for background pool execution).
pub(crate) fn make_live_send_job(
    app_id: String,
    display_name: String,
    request: SendRequest,
) -> Option<Box<dyn FnOnce() -> Vec<u8> + Send>> {
    let vtable = NOTIFICATIONS_VTABLE.get()?;
    let send_fn = vtable.send;
    Some(Box::new(move || send_fn(&app_id, &display_name, request)))
}

/// Dispatch a live `Notifications.dismiss` / `dismiss_group` job function.
pub(crate) fn make_live_dismiss_job(
    app_id: String,
    display_name: String,
    request: DismissRequest,
) -> Option<Box<dyn FnOnce() -> Vec<u8> + Send>> {
    let vtable = NOTIFICATIONS_VTABLE.get()?;
    let dismiss_fn = vtable.dismiss;
    Some(Box::new(move || {
        dismiss_fn(&app_id, &display_name, request)
    }))
}

/// Dispatch a live `Notifications.clear_all` job function.
pub(crate) fn make_live_clear_all_job(
    app_id: String,
    display_name: String,
) -> Option<Box<dyn FnOnce() -> Vec<u8> + Send>> {
    let vtable = NOTIFICATIONS_VTABLE.get()?;
    let clear_fn = vtable.clear_all;
    Some(Box::new(move || clear_fn(&app_id, &display_name)))
}

/// Dispatch a live `Notifications.status` job function.
pub(crate) fn make_live_status_job(
    app_id: String,
    display_name: String,
) -> Option<Box<dyn FnOnce() -> Vec<u8> + Send>> {
    let vtable = NOTIFICATIONS_VTABLE.get()?;
    let status_fn = vtable.status;
    Some(Box::new(move || status_fn(&app_id, &display_name)))
}

/// Drain live WinRT toast events queued by COM callbacks (no-op when not granted).
pub(crate) fn poll_live_events() -> Vec<NotificationEvent> {
    match NOTIFICATIONS_VTABLE.get() {
        Some(vtable) => (vtable.drain_events)(),
        None => Vec::new(),
    }
}

// -----------------------------------------------------------------------------
// Wire decoding (shared by live WinRT backend and VirtualNotificationSink)
// -----------------------------------------------------------------------------

pub(crate) fn decode_send_request(bytes: &[u8]) -> Result<SendRequest> {
    let mut r = Reader::new(bytes);
    let title = r.str()?;
    let body = r.str()?;
    let attribution = r.str()?;
    let tag = r.str()?;
    let group = r.str()?;
    let payload = r.str()?;
    let scenario = match r.u8()? {
        0 => ToastScenario::Default,
        1 => ToastScenario::Reminder,
        2 => ToastScenario::Alarm,
        3 => ToastScenario::IncomingCall,
        other => return Err(format!("unknown toast scenario {other}")),
    };
    let audio = match r.u8()? {
        0 => ToastAudio::Default,
        1 => ToastAudio::Silent,
        other => return Err(format!("unknown toast sound {other}")),
    };
    let suppress_popup = r.u8()? != 0;
    let expiration_sec = match r.u8()? {
        0 => None,
        1 => Some(r.u32()?),
        other => return Err(format!("unknown toast expiration tag {other}")),
    };
    let app_logo_asset = match r.u8()? {
        0 => None,
        1 => Some(r.str()?),
        other => return Err(format!("unknown toast app_logo tag {other}")),
    };
    let hero_image_asset = match r.u8()? {
        0 => None,
        1 => Some(r.str()?),
        other => return Err(format!("unknown toast hero_image tag {other}")),
    };
    let action_count = r.u32()? as usize;
    let mut buttons = Vec::with_capacity(action_count.min(16));
    for _ in 0..action_count {
        let id = r.str()?;
        let label = r.str()?;
        let activation = match r.u8()? {
            0 => ToastActivationKind::Foreground,
            1 => ToastActivationKind::Background,
            other => return Err(format!("unknown toast activation kind {other}")),
        };
        buttons.push(ToastButton {
            id,
            label,
            activation,
        });
    }
    if !r.done() {
        return Err("trailing bytes in notification send request".to_owned());
    }
    Ok(SendRequest {
        spec: ToastSpec {
            title,
            body,
            attribution,
            tag,
            group,
            payload,
            scenario,
            duration: ToastDuration::Default,
            audio,
            suppress_popup,
            expiration_sec,
            app_logo_uri: None,
            hero_image_uri: None,
            buttons,
        },
        app_logo_asset,
        hero_image_asset,
    })
}

pub(crate) fn decode_dismiss_request(bytes: &[u8]) -> Result<DismissRequest> {
    let mut r = Reader::new(bytes);
    let tag = r.str()?;
    let group = r.str()?;
    if !r.done() {
        return Err("trailing bytes in notification dismiss request".to_owned());
    }
    Ok(DismissRequest { tag, group })
}

fn map_xml_error_to_field(err: &ToastXmlError) -> u8 {
    match err {
        ToastXmlError::EmptyTitle | ToastXmlError::TitleTooLong { .. } => 1,
        ToastXmlError::BodyTooLong { .. } => 2,
        ToastXmlError::AttributionTooLong { .. } => 3,
        ToastXmlError::TagTooLong { .. } | ToastXmlError::InvalidTagChar(_) => 4,
        ToastXmlError::GroupTooLong { .. } | ToastXmlError::InvalidGroupChar(_) => 5,
        ToastXmlError::PayloadTooLong { .. } => 6,
        ToastXmlError::EmptyButtonId
        | ToastXmlError::ButtonIdTooLong { .. }
        | ToastXmlError::InvalidButtonIdChar(_) => 7,
        ToastXmlError::EmptyButtonLabel | ToastXmlError::ButtonLabelTooLong { .. } => 8,
        ToastXmlError::TooManyButtons { .. } => 9,
        ToastXmlError::DuplicateButtonId(_) => 10,
        ToastXmlError::ExpirationOutOfRange { .. } => 11,
        ToastXmlError::InvalidImageUri(_) => 12,
        ToastXmlError::ControlCharInField(field) => match *field {
            "title" => 1,
            "body" => 2,
            "attribution" => 3,
            "tag" => 4,
            "group" => 5,
            "payload" => 6,
            "button.id" => 7,
            "button.label" => 8,
            _ => 1,
        },
        ToastXmlError::MalformedLaunchArgs => 6,
    }
}

fn put_str(buf: &mut Vec<u8>, s: &str) {
    buf.extend_from_slice(&(s.len() as u32).to_le_bytes());
    buf.extend_from_slice(s.as_bytes());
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

fn resolve_asset_to_file_uri(asset_ref: &str) -> std::result::Result<String, u8> {
    let resolved = crate::asset_catalog::resolve(asset_ref).map_err(|_| 12u8)?;
    let root = asset_root_dir().ok_or(12u8)?;
    // Validate traversal and reparse points using `crate::rooted::read_asset`.
    let _file = crate::rooted::read_asset(&root, resolved).map_err(|_| 12u8)?;
    let full = root.join(resolved);
    path_to_file_uri(&full).ok_or(12u8)
}

fn path_to_file_uri(path: &Path) -> Option<String> {
    let raw = path.to_str()?;
    let clean = raw.strip_prefix(r"\\?\").unwrap_or(raw);
    let mut uri = String::from("file:///");
    for ch in clean.chars() {
        match ch {
            '\\' => uri.push('/'),
            ' ' => uri.push_str("%20"),
            '%' => uri.push_str("%25"),
            '#' => uri.push_str("%23"),
            '?' => uri.push_str("%3F"),
            c if c.is_control() => return None,
            c => uri.push(c),
        }
    }
    Some(uri)
}

// -----------------------------------------------------------------------------
// Deterministic VirtualNotificationSink for `--test` / spec runs
// -----------------------------------------------------------------------------

/// Stored toast record in `VirtualNotificationSink`.
#[derive(Clone, Debug)]
pub(crate) struct VirtualToast {
    pub(crate) spec: ToastSpec,
    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) xml: String,
    pub(crate) expires_at_ms: Option<u64>,
}

/// Deterministic in-memory notification sink used during `--test` spec runs.
/// Never touches WinRT, AUMID registry keys, or Action Center, while still
/// running the real `host_desktop::toast_xml::build_toast_xml` validator.
#[derive(Default)]
pub(crate) struct VirtualNotificationSink {
    status: NotificationStatus,
    toasts: BTreeMap<(String, String), VirtualToast>,
    events: Vec<NotificationEvent>,
    auto_seq: u64,
    now_ms: u64,
}

impl VirtualNotificationSink {
    pub(crate) fn status(&self) -> NotificationStatus {
        self.status
    }

    pub(crate) fn set_status(&mut self, status: NotificationStatus) {
        self.status = status;
    }

    pub(crate) fn send(&mut self, mut req: SendRequest) -> Vec<u8> {
        match self.status {
            NotificationStatus::Enabled => {}
            NotificationStatus::DisabledForApp => return err_answer(3),
            NotificationStatus::DisabledForUser => return err_answer(4),
            NotificationStatus::DisabledByPolicy => return err_answer(5),
            NotificationStatus::Unavailable => return err_answer(8),
        }
        if let Some(ref asset) = req.app_logo_asset {
            if asset.is_empty() || asset.contains('\0') {
                return invalid_field_answer(12);
            }
            req.spec.app_logo_uri = Some(format!("file:///spec-assets/{asset}"));
        }
        if let Some(ref asset) = req.hero_image_asset {
            if asset.is_empty() || asset.contains('\0') {
                return invalid_field_answer(12);
            }
            req.spec.hero_image_uri = Some(format!("file:///spec-assets/{asset}"));
        }

        let xml = match build_toast_xml(&req.spec) {
            Ok(xml) => xml,
            Err(err) => return invalid_field_answer(map_xml_error_to_field(&err)),
        };

        let key_tag = if req.spec.tag.is_empty() {
            self.auto_seq += 1;
            format!("__auto_{}", self.auto_seq)
        } else {
            req.spec.tag.clone()
        };
        let key = (req.spec.group.clone(), key_tag);
        if !self.toasts.contains_key(&key) && self.toasts.len() >= MAX_PENDING_TOASTS {
            return err_answer(7);
        }
        let expires_at_ms = req.spec.expiration_sec.map(|secs| {
            self.now_ms
                .saturating_add(u64::from(secs).saturating_mul(1000))
        });
        self.toasts.insert(
            key,
            VirtualToast {
                spec: req.spec,
                xml,
                expires_at_ms,
            },
        );
        ok_answer()
    }

    pub(crate) fn dismiss(&mut self, req: DismissRequest) -> Vec<u8> {
        if !req.group.is_empty() && validate_group(&req.group).is_err() {
            return err_answer(3);
        }
        if req.tag.is_empty() {
            if req.group.is_empty() {
                return err_answer(3);
            }
            self.toasts.retain(|(g, _), _| g != &req.group);
            return ok_answer();
        }
        if validate_tag(&req.tag).is_err() {
            return err_answer(2);
        }
        self.toasts.remove(&(req.group, req.tag));
        ok_answer()
    }

    pub(crate) fn clear_all(&mut self) -> Vec<u8> {
        self.toasts.clear();
        ok_answer()
    }

    /// Move the virtual clock on. Returns whether a toast timed out, which
    /// leaves a `Dismissed` event for the pump to collect.
    pub(crate) fn advance_time_ms(&mut self, delta_ms: u64) -> bool {
        self.now_ms = self.now_ms.saturating_add(delta_ms);
        let now = self.now_ms;
        let mut expired_keys = Vec::new();
        for (key, toast) in &self.toasts {
            if toast.expires_at_ms.is_some_and(|exp| now >= exp) {
                expired_keys.push(key.clone());
            }
        }
        let timed_out = !expired_keys.is_empty();
        for key in expired_keys {
            if let Some(toast) = self.toasts.remove(&key) {
                self.events.push(NotificationEvent::Dismissed {
                    tag: toast.spec.tag,
                    group: toast.spec.group,
                    reason: DismissReason::TimedOut,
                });
            }
        }
        timed_out
    }

    pub(crate) fn count(&self) -> usize {
        self.toasts.len()
    }

    pub(crate) fn find(
        &self,
        tag: Option<&str>,
        title_contains: Option<&str>,
    ) -> Option<&VirtualToast> {
        self.toasts.values().find(|t| {
            let tag_ok = tag.is_none_or(|want| t.spec.tag == want);
            let title_ok = title_contains.is_none_or(|want| t.spec.title.contains(want));
            tag_ok && title_ok
        })
    }

    pub(crate) fn activate(&mut self, tag: &str, action_id: Option<&str>) -> Result<()> {
        let key = self
            .toasts
            .iter()
            .find(|(_, t)| t.spec.tag == tag)
            .map(|(k, _)| k.clone())
            .ok_or_else(|| format!("no pending toast with tag {tag:?}"))?;
        let toast = self.toasts.remove(&key).unwrap();
        let (action, foreground) = match action_id {
            None | Some("") => (ToastActionTarget::Body, true),
            Some(id) => {
                let button = toast
                    .spec
                    .buttons
                    .iter()
                    .find(|b| b.id == id)
                    .ok_or_else(|| format!("toast {tag:?} has no action button {id:?}"))?;
                (
                    ToastActionTarget::Button(button.id.clone()),
                    button.activation == ToastActivationKind::Foreground,
                )
            }
        };
        self.events.push(NotificationEvent::Activated {
            tag: toast.spec.tag,
            group: toast.spec.group,
            action,
            payload: toast.spec.payload,
            foreground,
        });
        Ok(())
    }

    pub(crate) fn dismiss_from_spec(&mut self, tag: &str, reason: DismissReason) -> Result<()> {
        let key = self
            .toasts
            .iter()
            .find(|(_, t)| t.spec.tag == tag)
            .map(|(k, _)| k.clone())
            .ok_or_else(|| format!("no pending toast with tag {tag:?}"))?;
        let toast = self.toasts.remove(&key).unwrap();
        self.events.push(NotificationEvent::Dismissed {
            tag: toast.spec.tag,
            group: toast.spec.group,
            reason,
        });
        Ok(())
    }

    pub(crate) fn drain_events(&mut self) -> Vec<NotificationEvent> {
        std::mem::take(&mut self.events)
    }
}

// -----------------------------------------------------------------------------
// Concrete WinRT + Unpackaged AUMID backend (dead-stripped unless granted)
// -----------------------------------------------------------------------------

struct LiveEventBus {
    tx: mpsc::Sender<NotificationEvent>,
    rx: Mutex<mpsc::Receiver<NotificationEvent>>,
}

static LIVE_EVENTS: OnceLock<LiveEventBus> = OnceLock::new();
static AUMID_INITIALIZED: OnceLock<std::result::Result<(), String>> = OnceLock::new();

fn live_event_bus() -> &'static LiveEventBus {
    LIVE_EVENTS.get_or_init(|| {
        let (tx, rx) = mpsc::channel();
        LiveEventBus {
            tx,
            rx: Mutex::new(rx),
        }
    })
}

fn drain_live_events() -> Vec<NotificationEvent> {
    let Some(bus) = LIVE_EVENTS.get() else {
        return Vec::new();
    };
    let Ok(rx) = bus.rx.lock() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    while let Ok(ev) = rx.try_recv() {
        out.push(ev);
    }
    out
}

fn ensure_unpackaged_aumid(app_id: &str, display_name: &str) -> std::result::Result<(), String> {
    AUMID_INITIALIZED
        .get_or_init(|| {
            let app_id_w = wide(app_id);
            // SAFETY: Registers the explicit AUMID for this running process.
            let hr = unsafe { SetCurrentProcessExplicitAppUserModelID(app_id_w.as_ptr()) };
            if hr < 0 {
                return Err(format!(
                    "SetCurrentProcessExplicitAppUserModelID failed: 0x{:08x}",
                    hr as u32
                ));
            }
            // Write `HKCU\Software\Classes\AppUserModelId\<app_id>` (`DisplayName`)
            // so unpackaged executables display cleanly in Windows 11 Action Center.
            let subkey = wide(&format!("Software\\Classes\\AppUserModelId\\{app_id}"));
            let mut hkey: HKEY = null_mut();
            // SAFETY: Writes current-user registry metadata under HKCU; closes handle immediately.
            let status = unsafe {
                RegCreateKeyExW(
                    HKEY_CURRENT_USER,
                    subkey.as_ptr(),
                    0,
                    null(),
                    REG_OPTION_NON_VOLATILE,
                    KEY_WRITE,
                    null(),
                    &mut hkey,
                    null_mut(),
                )
            };
            if status == 0 && !hkey.is_null() {
                let name_val = wide("DisplayName");
                let label = if display_name.trim().is_empty() {
                    app_id
                } else {
                    display_name
                };
                let data = wide(label);
                // SAFETY: `data` is NUL-terminated UTF-16 matching `REG_SZ`.
                unsafe {
                    RegSetValueExW(
                        hkey,
                        name_val.as_ptr(),
                        0,
                        REG_SZ,
                        data.as_ptr().cast(),
                        (data.len() * 2) as u32,
                    );
                    RegCloseKey(hkey);
                }
            }
            Ok(())
        })
        .clone()
}

fn map_notification_setting(setting: NotificationSetting) -> NotificationStatus {
    match setting {
        NotificationSetting::Enabled => NotificationStatus::Enabled,
        NotificationSetting::DisabledForApplication => NotificationStatus::DisabledForApp,
        NotificationSetting::DisabledForUser => NotificationStatus::DisabledForUser,
        NotificationSetting::DisabledByGroupPolicy | NotificationSetting::DisabledByManifest => {
            NotificationStatus::DisabledByPolicy
        }
        _ => NotificationStatus::Unavailable,
    }
}

fn live_status(app_id: &str, display_name: &str) -> Vec<u8> {
    if ensure_unpackaged_aumid(app_id, display_name).is_err() {
        return status_answer(NotificationStatus::Unavailable);
    }
    let Ok(_com) = Apartment::ensure_any() else {
        return status_answer(NotificationStatus::Unavailable);
    };
    let notifier = match ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(app_id))
    {
        Ok(n) => n,
        Err(_) => return status_answer(NotificationStatus::Unavailable),
    };
    match notifier.Setting() {
        Ok(setting) => status_answer(map_notification_setting(setting)),
        Err(_) => status_answer(NotificationStatus::Unavailable),
    }
}

fn live_send(app_id: &str, display_name: &str, mut req: SendRequest) -> Vec<u8> {
    if let Some(ref asset) = req.app_logo_asset {
        match resolve_asset_to_file_uri(asset) {
            Ok(uri) => req.spec.app_logo_uri = Some(uri),
            Err(field) => return invalid_field_answer(field),
        }
    }
    if let Some(ref asset) = req.hero_image_asset {
        match resolve_asset_to_file_uri(asset) {
            Ok(uri) => req.spec.hero_image_uri = Some(uri),
            Err(field) => return invalid_field_answer(field),
        }
    }
    let xml = match build_toast_xml(&req.spec) {
        Ok(xml) => xml,
        Err(err) => return invalid_field_answer(map_xml_error_to_field(&err)),
    };
    if ensure_unpackaged_aumid(app_id, display_name).is_err() {
        return err_answer(2);
    }
    let Ok(_com) = Apartment::ensure_any() else {
        return err_answer(8);
    };
    let notifier = match ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(app_id))
    {
        Ok(n) => n,
        Err(_) => return err_answer(2),
    };
    if let Ok(setting) = notifier.Setting() {
        match map_notification_setting(setting) {
            NotificationStatus::Enabled => {}
            NotificationStatus::DisabledForApp => return err_answer(3),
            NotificationStatus::DisabledForUser => return err_answer(4),
            NotificationStatus::DisabledByPolicy => return err_answer(5),
            NotificationStatus::Unavailable => return err_answer(8),
        }
    }
    let doc = match XmlDocument::new() {
        Ok(d) => d,
        Err(_) => return err_answer(8),
    };
    if doc.LoadXml(&HSTRING::from(&xml)).is_err() {
        return err_answer(8);
    }
    let toast = match ToastNotification::CreateToastNotification(&doc) {
        Ok(t) => t,
        Err(_) => return err_answer(8),
    };
    if !req.spec.tag.is_empty() {
        let _ = toast.SetTag(&HSTRING::from(&req.spec.tag));
    }
    if !req.spec.group.is_empty() {
        let _ = toast.SetGroup(&HSTRING::from(&req.spec.group));
    }
    if req.spec.suppress_popup {
        let _ = toast.SetSuppressPopup(true);
    }
    if let Some(secs) = req.spec.expiration_sec
        && let Some(dt) = winrt_datetime_after(secs)
        && let Ok(prop) = PropertyValue::CreateDateTime(dt)
        && let Ok(iref) = prop.cast::<IReference<DateTime>>()
    {
        let _ = toast.SetExpirationTime(&iref);
    }

    let bus = live_event_bus();
    let tx_act = bus.tx.clone();
    let fallback_tag = req.spec.tag.clone();
    let fallback_group = req.spec.group.clone();
    let fallback_payload = req.spec.payload.clone();
    let bg_ids: Vec<String> = req
        .spec
        .buttons
        .iter()
        .filter(|b| b.activation == ToastActivationKind::Background)
        .map(|b| b.id.clone())
        .collect();
    let _ = toast.Activated(&TypedEventHandler::<ToastNotification, IInspectable>::new(
        move |_sender, args| {
            let parsed = args
                .as_ref()
                .and_then(|a| a.cast::<ToastActivatedEventArgs>().ok())
                .and_then(|e| e.Arguments().ok())
                .and_then(|s| decode_activation_args(&s.to_string_lossy()).ok());
            let (tag, group, action, payload) = match parsed {
                Some(p) => (p.tag, p.group, p.action, p.payload),
                None => (
                    fallback_tag.clone(),
                    fallback_group.clone(),
                    ToastActionTarget::Body,
                    fallback_payload.clone(),
                ),
            };
            let foreground = match &action {
                ToastActionTarget::Body => true,
                ToastActionTarget::Button(id) => !bg_ids.iter().any(|bg| bg == id),
            };
            let _ = tx_act.send(NotificationEvent::Activated {
                tag,
                group,
                action,
                payload,
                foreground,
            });
            wake_pump();
            Ok(())
        },
    ));

    let tx_dis = bus.tx.clone();
    let dis_tag = req.spec.tag.clone();
    let dis_group = req.spec.group.clone();
    let _ = toast.Dismissed(&TypedEventHandler::<
        ToastNotification,
        ToastDismissedEventArgs,
    >::new(move |_sender, args| {
        let reason = args
            .as_ref()
            .and_then(|a| a.Reason().ok())
            .map(|r| match r {
                ToastDismissalReason::UserCanceled => DismissReason::UserCanceled,
                ToastDismissalReason::ApplicationHidden => DismissReason::ApplicationHidden,
                ToastDismissalReason::TimedOut => DismissReason::TimedOut,
                _ => DismissReason::UserCanceled,
            })
            .unwrap_or(DismissReason::UserCanceled);
        let _ = tx_dis.send(NotificationEvent::Dismissed {
            tag: dis_tag.clone(),
            group: dis_group.clone(),
            reason,
        });
        wake_pump();
        Ok(())
    }));

    match notifier.Show(&toast) {
        Ok(()) => ok_answer(),
        Err(_) => err_answer(8),
    }
}

fn live_dismiss(app_id: &str, display_name: &str, req: DismissRequest) -> Vec<u8> {
    if !req.group.is_empty() && validate_group(&req.group).is_err() {
        return err_answer(3);
    }
    if req.tag.is_empty() && req.group.is_empty() {
        return err_answer(3);
    }
    if !req.tag.is_empty() && validate_tag(&req.tag).is_err() {
        return err_answer(2);
    }
    if ensure_unpackaged_aumid(app_id, display_name).is_err() {
        return err_answer(8);
    }
    let Ok(_com) = Apartment::ensure_any() else {
        return err_answer(8);
    };
    let history = match ToastNotificationManager::History() {
        Ok(h) => h,
        Err(_) => return err_answer(8),
    };
    let app_h = HSTRING::from(app_id);
    let res = if req.tag.is_empty() {
        history.RemoveGroupWithId(&HSTRING::from(&req.group), &app_h)
    } else if req.group.is_empty() {
        history.RemoveGroupedTagWithId(&HSTRING::from(&req.tag), &HSTRING::new(), &app_h)
    } else {
        history.RemoveGroupedTagWithId(&HSTRING::from(&req.tag), &HSTRING::from(&req.group), &app_h)
    };
    match res {
        Ok(()) => ok_answer(),
        Err(_) => err_answer(8),
    }
}

fn live_clear_all(app_id: &str, display_name: &str) -> Vec<u8> {
    if ensure_unpackaged_aumid(app_id, display_name).is_err() {
        return err_answer(8);
    }
    let Ok(_com) = Apartment::ensure_any() else {
        return err_answer(8);
    };
    let history = match ToastNotificationManager::History() {
        Ok(h) => h,
        Err(_) => return err_answer(8),
    };
    match history.ClearWithId(&HSTRING::from(app_id)) {
        Ok(()) => ok_answer(),
        Err(_) => err_answer(8),
    }
}

/// Convert `SystemTime::now() + secs` to WinRT `DateTime` (100-ns intervals since 1601-01-01).
fn winrt_datetime_after(secs: u32) -> Option<DateTime> {
    const WINDOWS_TO_UNIX_EPOCH_100NS: i64 = 116_444_736_000_000_000;
    let target = SystemTime::now().checked_add(Duration::from_secs(u64::from(secs)))?;
    let unix = target.duration_since(UNIX_EPOCH).ok()?;
    let ticks = i64::try_from(unix.as_nanos() / 100).ok()?;
    let universal = WINDOWS_TO_UNIX_EPOCH_100NS.checked_add(ticks)?;
    Some(DateTime {
        UniversalTime: universal,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_send(title: &str, tag: &str) -> SendRequest {
        SendRequest {
            spec: ToastSpec {
                title: title.to_owned(),
                body: "Body".to_owned(),
                tag: tag.to_owned(),
                group: "grp".to_owned(),
                payload: "item=7".to_owned(),
                buttons: vec![ToastButton {
                    id: "open".to_owned(),
                    label: "Open".to_owned(),
                    activation: ToastActivationKind::Foreground,
                }],
                ..ToastSpec::default()
            },
            app_logo_asset: None,
            hero_image_asset: None,
        }
    }

    #[test]
    fn virtual_sink_validates_xml_enforces_status_and_expires_on_virtual_clock() {
        let mut sink = VirtualNotificationSink::default();

        // Empty title rejected with InvalidContent(Title = 1).
        assert_eq!(sink.send(sample_send("", "t0")), invalid_field_answer(1));
        assert_eq!(sink.count(), 0);

        // DisabledForApp returns error code 3.
        sink.set_status(NotificationStatus::DisabledForApp);
        assert_eq!(sink.send(sample_send("Hi", "t1")), err_answer(3));
        assert_eq!(sink.count(), 0);

        // Re-enabled: send with 5-second expiration.
        sink.set_status(NotificationStatus::Enabled);
        let mut req = sample_send("Hello <World>", "t1");
        req.spec.expiration_sec = Some(5);
        assert_eq!(sink.send(req), ok_answer());
        assert_eq!(sink.count(), 1);
        let stored = sink.find(Some("t1"), Some("Hello")).expect("stored toast");
        assert!(stored.xml.contains("Hello &lt;World&gt;"));

        // Advancing 4s keeps it; advancing 1 more second expires it with TimedOut.
        sink.advance_time_ms(4_000);
        assert_eq!(sink.count(), 1);
        sink.advance_time_ms(1_000);
        assert_eq!(sink.count(), 0);
        assert_eq!(
            sink.drain_events(),
            vec![NotificationEvent::Dismissed {
                tag: "t1".to_owned(),
                group: "grp".to_owned(),
                reason: DismissReason::TimedOut,
            }]
        );
    }

    #[test]
    fn virtual_sink_activation_and_dismiss_encode_expected_answers() {
        let mut sink = VirtualNotificationSink::default();
        assert_eq!(sink.send(sample_send("Due", "t2")), ok_answer());
        sink.activate("t2", Some("open")).unwrap();
        let events = sink.drain_events();
        assert_eq!(events.len(), 1);
        let bytes = events[0].encode_answer();
        assert!(!bytes.is_empty());
        // Service answer envelope: kind_byte=32 (or ServiceAnswer), ends=0, tag=242 (activated).
        assert_eq!(
            bytes,
            service_answer(false, TAG_ACTIVATED, 0, &{
                let mut b = Vec::new();
                put_str(&mut b, "t2");
                put_str(&mut b, "grp");
                b.push(1);
                put_str(&mut b, "open");
                put_str(&mut b, "item=7");
                b
            })
        );
    }
}
