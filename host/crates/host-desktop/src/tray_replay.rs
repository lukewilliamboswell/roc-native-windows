//! System tray icon & menu state machine, deterministic UUIDv5 GUID
//! derivation, `TaskbarCreated` replay planning, and UTF-16 tooltip clamping.
//!
//! This module drives the pure decisions behind `Shell_NotifyIconW`:
//! - Deterministic RFC 4122 UUIDv5 GUIDs (`NOTIFYICONDATAW.guidItem`) derived
//!   from `(app_identity, tray_key)` so Windows preserves user taskbar pin
//!   and overflow placement across launches.
//! - Clean UTF-16 tooltip encoding clamped to 127 UTF-16 code units plus a
//!   trailing NUL (`[u16; 128]`) without ever splitting a UTF-16 surrogate pair.
//! - `Detached -> Active -> NeedsReplay -> Active` lifecycle transitions,
//!   including Explorer restart recovery (`TaskbarCreated`) and one-shot
//!   crash-orphan `NIM_DELETE + NIM_ADD` retry handling.
//! - KB135788 tray menu open/dismiss state transitions (`ShowMenu` and
//!   `PostDismissSync` / `WM_NULL`).

use crate::hash::sha1;
use std::fmt;

/// Maximum UTF-16 code units allowed in `NOTIFYICONDATAW.szTip` excluding the
/// trailing NUL terminator (`[u16; 128]` holds at most 127 code units + NUL).
pub const MAX_TOOLTIP_UTF16: usize = 127;

/// Total buffer length in UTF-16 code units for `NOTIFYICONDATAW.szTip`.
pub const TOOLTIP_BUFFER_LEN: usize = MAX_TOOLTIP_UTF16 + 1;

/// Maximum length in bytes of a tray key.
pub const MAX_TRAY_KEY_LEN: usize = 64;

/// Fixed UUIDv5 namespace dedicated to `roc-native-windows` tray GUIDs:
/// `6b41a2d9-8f3e-4c1b-9a72-5e3d1f0c84b6`.
pub const NAMESPACE_TRAY: [u8; 16] = [
    0x6b, 0x41, 0xa2, 0xd9, 0x8f, 0x3e, 0x4c, 0x1b, 0x9a, 0x72, 0x5e, 0x3d, 0x1f, 0x0c, 0x84, 0xb6,
];

/// Deterministic 128-bit RFC 4122 UUIDv5 identifier for `NOTIFYICONDATAW.guidItem`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct TrayGuid([u8; 16]);

impl TrayGuid {
    /// Construct a `TrayGuid` from raw RFC 4122 network-byte-order bytes.
    #[must_use]
    pub const fn from_bytes(bytes: [u8; 16]) -> Self {
        Self(bytes)
    }

    /// Return the raw RFC 4122 network-byte-order bytes.
    #[must_use]
    pub const fn as_bytes(&self) -> &[u8; 16] {
        &self.0
    }

    /// Return the RFC 4122 version nibble (always `5` for UUIDv5).
    #[must_use]
    pub const fn version(&self) -> u8 {
        self.0[6] >> 4
    }

    /// Return the RFC 4122 variant top two bits (always `0b10` for RFC 4122).
    #[must_use]
    pub const fn variant_bits(&self) -> u8 {
        self.0[8] >> 6
    }

    /// Convert to the `(data1, data2, data3, data4)` tuple matching Win32's
    /// `GUID` struct fields (`windows_sys::core::GUID`).
    #[must_use]
    pub const fn to_guid_parts(&self) -> (u32, u16, u16, [u8; 8]) {
        let b = &self.0;
        let data1 = u32::from_be_bytes([b[0], b[1], b[2], b[3]]);
        let data2 = u16::from_be_bytes([b[4], b[5]]);
        let data3 = u16::from_be_bytes([b[6], b[7]]);
        let data4 = [b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]];
        (data1, data2, data3, data4)
    }
}

impl fmt::Display for TrayGuid {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let (d1, d2, d3, d4) = self.to_guid_parts();
        write!(
            f,
            "{d1:08x}-{d2:04x}-{d3:04x}-{:02x}{:02x}-{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}",
            d4[0], d4[1], d4[2], d4[3], d4[4], d4[5], d4[6], d4[7]
        )
    }
}

/// Compute an RFC 4122 UUIDv5 from a 16-byte namespace UUID and arbitrary name
/// bytes.
#[must_use]
pub fn uuid_v5(namespace: &[u8; 16], name: &[u8]) -> TrayGuid {
    let mut input = Vec::with_capacity(namespace.len() + name.len());
    input.extend_from_slice(namespace);
    input.extend_from_slice(name);
    let digest = sha1(&input);
    let mut bytes = [0u8; 16];
    bytes.copy_from_slice(&digest[..16]);
    bytes[6] = (bytes[6] & 0x0F) | 0x50; // Version 5
    bytes[8] = (bytes[8] & 0x3F) | 0x80; // RFC 4122 variant
    TrayGuid(bytes)
}

/// Deterministically derive a `NOTIFYICONDATAW.guidItem` UUIDv5 from the
/// application identity (canonical exe path or app ID) and the tray key.
///
/// Uses length-prefixed framing so `(app_identity, tray_key)` pairs are
/// injective (e.g. `("ab", "c")` and `("a", "bc")` never collide).
#[must_use]
pub fn derive_tray_guid(app_identity: &str, tray_key: &str) -> TrayGuid {
    let app_bytes = app_identity.as_bytes();
    let key_bytes = tray_key.as_bytes();
    let mut name = Vec::with_capacity(8 + app_bytes.len() + key_bytes.len());
    name.extend_from_slice(&(app_bytes.len() as u32).to_le_bytes());
    name.extend_from_slice(app_bytes);
    name.extend_from_slice(&(key_bytes.len() as u32).to_le_bytes());
    name.extend_from_slice(key_bytes);
    uuid_v5(&NAMESPACE_TRAY, &name)
}

/// Encode `tooltip` into a NUL-terminated `[u16; 128]` buffer suitable for
/// `NOTIFYICONDATAW.szTip`.
///
/// - Embedded NUL (`\0`) characters are omitted so they cannot truncate the
///   tooltip prematurely in Win32.
/// - Clamping happens strictly on Unicode scalar boundaries, never splitting a
///   UTF-16 surrogate pair.
/// - Returns `(buffer, utf16_len)` where `utf16_len <= MAX_TOOLTIP_UTF16` and
///   `buffer[utf16_len] == 0`.
#[must_use]
pub fn encode_tooltip_utf16(tooltip: &str) -> ([u16; TOOLTIP_BUFFER_LEN], usize) {
    let mut buf = [0u16; TOOLTIP_BUFFER_LEN];
    let mut len = 0usize;
    let mut pair = [0u16; 2];

    for ch in tooltip.chars() {
        if ch == '\0' {
            continue;
        }
        let encoded = ch.encode_utf16(&mut pair);
        if len + encoded.len() > MAX_TOOLTIP_UTF16 {
            break;
        }
        for &unit in encoded.iter() {
            buf[len] = unit;
            len += 1;
        }
    }
    // Trailing NUL is already zeroed in `buf[len..]`.
    (buf, len)
}

/// Icon source declared for a tray icon.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TrayIconSource {
    /// Use the application's embedded executable icon (`APP_ICON`).
    AppIcon,
    /// Use a validated asset catalog reference.
    Asset(String),
}

/// Declarative specification of a mounted system tray icon.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TraySpec {
    /// Stable per-window tray key (defaults to `"main"` in Roc).
    pub key: String,
    /// Icon source (`AppIcon` or asset path).
    pub icon: TrayIconSource,
    /// Tooltip text (will be clamped cleanly to 127 UTF-16 code units + NUL).
    pub tooltip: String,
}

impl TraySpec {
    /// Validate the tray key and icon source invariants.
    pub fn validate(&self) -> Result<(), TrayError> {
        validate_tray_key(&self.key)?;
        if let TrayIconSource::Asset(path) = &self.icon
            && (path.is_empty() || path.contains('\0'))
        {
            return Err(TrayError::InvalidAssetRef);
        }
        Ok(())
    }
}

/// Validate a tray key: 1..=64 ASCII chars from `[A-Za-z0-9._-]`.
pub fn validate_tray_key(key: &str) -> Result<(), TrayError> {
    if key.is_empty() {
        return Err(TrayError::EmptyKey);
    }
    if key.len() > MAX_TRAY_KEY_LEN {
        return Err(TrayError::KeyTooLong {
            len: key.len(),
            max: MAX_TRAY_KEY_LEN,
        });
    }
    for ch in key.chars() {
        if !(ch.is_ascii_alphanumeric() || matches!(ch, '.' | '_' | '-')) {
            return Err(TrayError::InvalidKeyChar(ch));
        }
    }
    Ok(())
}

/// Errors returned by [`TrayState`] validation and recovery transitions.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TrayError {
    /// Application identity passed to [`TrayState::new`] was empty.
    EmptyAppIdentity,
    /// Tray key was empty.
    EmptyKey,
    /// Tray key exceeded [`MAX_TRAY_KEY_LEN`] bytes.
    KeyTooLong { len: usize, max: usize },
    /// Tray key contained a disallowed character.
    InvalidKeyChar(char),
    /// Asset icon reference was empty or contained NUL.
    InvalidAssetRef,
    /// Operation requires an active tray icon (e.g. menu open or add retry).
    NotActive,
    /// Orphan-GUID `NIM_DELETE + NIM_ADD` retry was already attempted for this
    /// add cycle.
    AlreadyRetriedAdd,
}

impl fmt::Display for TrayError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::EmptyAppIdentity => f.write_str("tray app identity must not be empty"),
            Self::EmptyKey => f.write_str("tray key must not be empty"),
            Self::KeyTooLong { len, max } => {
                write!(f, "tray key length {len} exceeds maximum {max}")
            }
            Self::InvalidKeyChar(ch) => write!(f, "tray key contains invalid character {ch:?}"),
            Self::InvalidAssetRef => f.write_str("tray asset reference is invalid"),
            Self::NotActive => f.write_str("tray icon is not active"),
            Self::AlreadyRetriedAdd => {
                f.write_str("tray NIM_DELETE + NIM_ADD orphan retry was already attempted")
            }
        }
    }
}

impl std::error::Error for TrayError {}

/// Lifecycle phase of the notification area icon.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TrayLifecycleState {
    /// No icon is registered with the Windows shell.
    Detached,
    /// An icon is registered and synchronized with the shell.
    Active,
    /// Explorer broadcast `TaskbarCreated`; the next poll must replay
    /// `NIM_ADD + NIM_SETVERSION(4)`.
    NeedsReplay,
}

/// Lifecycle phase of the Fluent tray context menu (KB135788 foreground +
/// `WM_NULL` dismiss dance).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TrayMenuState {
    /// Tray context menu is closed and idle.
    Closed,
    /// Tray context menu is currently shown at the given screen pixel anchor.
    Open { anchor: (i32, i32) },
    /// Menu dismissal has requested `PostMessageW(tray_owner_hwnd, WM_NULL, 0, 0)`
    /// and is awaiting completion of the shell task-switch transition.
    PendingDismissSync,
}

/// Side-effect plan emitted by [`TrayState`] for the Win32 shell to execute.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum TrayAction {
    /// Execute `Shell_NotifyIconW(NIM_ADD)` followed by `NIM_SETVERSION(4)`.
    Add {
        guid: TrayGuid,
        spec: TraySpec,
        tooltip_utf16: [u16; TOOLTIP_BUFFER_LEN],
        tooltip_len: usize,
    },
    /// Execute `Shell_NotifyIconW(NIM_MODIFY)` (atomically swapping `HICON`
    /// only when `icon_changed` is `true`).
    Modify {
        guid: TrayGuid,
        icon_changed: bool,
        tooltip_changed: bool,
        spec: TraySpec,
        tooltip_utf16: [u16; TOOLTIP_BUFFER_LEN],
        tooltip_len: usize,
    },
    /// Execute `Shell_NotifyIconW(NIM_DELETE)` and destroy any owned `HICON`.
    Delete { guid: TrayGuid },
    /// One-shot crash-orphan recovery: execute `NIM_DELETE` for `guid`, then
    /// retry `NIM_ADD` + `NIM_SETVERSION(4)`.
    DeleteThenAdd {
        guid: TrayGuid,
        spec: TraySpec,
        tooltip_utf16: [u16; TOOLTIP_BUFFER_LEN],
        tooltip_len: usize,
    },
    /// Call `SetForegroundWindow(tray_owner_hwnd)` and display the Fluent
    /// cursor overlay menu anchored at `anchor`.
    ShowMenu { anchor: (i32, i32) },
    /// Post `PostMessageW(tray_owner_hwnd, WM_NULL, 0, 0)` per KB135788 so
    /// subsequent right-clicks open cleanly on the first click.
    PostDismissSync,
}

/// Pure state machine managing tray icon registration, Explorer restart replay,
/// orphan-GUID add recovery, and KB135788 context-menu dismiss transitions.
#[derive(Clone, Debug)]
pub struct TrayState {
    app_identity: String,
    lifecycle: TrayLifecycleState,
    current_guid: Option<TrayGuid>,
    current_spec: Option<TraySpec>,
    current_tooltip: Option<([u16; TOOLTIP_BUFFER_LEN], usize)>,
    add_retry_used: bool,
    menu_state: TrayMenuState,
}

/// Alias matching Proposal 05 §2.2 naming (`host_desktop::tray_replay::TrayReplay`).
pub type TrayReplay = TrayState;

impl TrayState {
    /// Create a detached tray state machine bound to `app_identity`.
    pub fn new(app_identity: impl Into<String>) -> Result<Self, TrayError> {
        let app_identity = app_identity.into();
        if app_identity.is_empty() {
            return Err(TrayError::EmptyAppIdentity);
        }
        Ok(Self {
            app_identity,
            lifecycle: TrayLifecycleState::Detached,
            current_guid: None,
            current_spec: None,
            current_tooltip: None,
            add_retry_used: false,
            menu_state: TrayMenuState::Closed,
        })
    }

    /// Current icon lifecycle state.
    #[must_use]
    pub const fn lifecycle_state(&self) -> TrayLifecycleState {
        self.lifecycle
    }

    /// Current menu state.
    #[must_use]
    pub const fn menu_state(&self) -> TrayMenuState {
        self.menu_state
    }

    /// Whether the tray menu is currently open.
    #[must_use]
    pub const fn is_menu_open(&self) -> bool {
        matches!(self.menu_state, TrayMenuState::Open { .. })
    }

    /// Whether an Explorer restart replay is pending.
    #[must_use]
    pub const fn needs_replay(&self) -> bool {
        matches!(self.lifecycle, TrayLifecycleState::NeedsReplay)
    }

    /// Currently registered tray GUID, if mounted.
    #[must_use]
    pub const fn current_guid(&self) -> Option<TrayGuid> {
        self.current_guid
    }

    /// Currently active tray specification, if mounted.
    #[must_use]
    pub fn current_spec(&self) -> Option<&TraySpec> {
        self.current_spec.as_ref()
    }

    /// Reconcile the state machine with the latest declarative `desired` tray
    /// props from Roc, returning the ordered list of shell actions to execute.
    pub fn sync(&mut self, desired: Option<TraySpec>) -> Result<Vec<TrayAction>, TrayError> {
        let Some(spec) = desired else {
            return Ok(self.detach());
        };
        spec.validate()?;

        let guid = derive_tray_guid(&self.app_identity, &spec.key);
        let (tooltip_utf16, tooltip_len) = encode_tooltip_utf16(&spec.tooltip);

        match self.lifecycle {
            TrayLifecycleState::Detached => {
                self.lifecycle = TrayLifecycleState::Active;
                self.current_guid = Some(guid);
                self.current_spec = Some(spec.clone());
                self.current_tooltip = Some((tooltip_utf16, tooltip_len));
                self.add_retry_used = false;
                Ok(vec![TrayAction::Add {
                    guid,
                    spec,
                    tooltip_utf16,
                    tooltip_len,
                }])
            }
            TrayLifecycleState::NeedsReplay => {
                let mut actions = Vec::new();
                if let Some(old_guid) = self.current_guid
                    && old_guid != guid
                {
                    if self.is_menu_open() {
                        self.menu_state = TrayMenuState::PendingDismissSync;
                        actions.push(TrayAction::PostDismissSync);
                    }
                    actions.push(TrayAction::Delete { guid: old_guid });
                }
                self.lifecycle = TrayLifecycleState::Active;
                self.current_guid = Some(guid);
                self.current_spec = Some(spec.clone());
                self.current_tooltip = Some((tooltip_utf16, tooltip_len));
                self.add_retry_used = false;
                actions.push(TrayAction::Add {
                    guid,
                    spec,
                    tooltip_utf16,
                    tooltip_len,
                });
                Ok(actions)
            }
            TrayLifecycleState::Active => {
                let old_guid = self.current_guid;
                if old_guid != Some(guid) {
                    let mut actions = Vec::new();
                    if self.is_menu_open() {
                        self.menu_state = TrayMenuState::PendingDismissSync;
                        actions.push(TrayAction::PostDismissSync);
                    }
                    if let Some(prev) = old_guid {
                        actions.push(TrayAction::Delete { guid: prev });
                    }
                    self.current_guid = Some(guid);
                    self.current_spec = Some(spec.clone());
                    self.current_tooltip = Some((tooltip_utf16, tooltip_len));
                    self.add_retry_used = false;
                    actions.push(TrayAction::Add {
                        guid,
                        spec,
                        tooltip_utf16,
                        tooltip_len,
                    });
                    return Ok(actions);
                }

                let icon_changed = self
                    .current_spec
                    .as_ref()
                    .is_none_or(|prev| prev.icon != spec.icon);
                let tooltip_changed = self.current_tooltip.is_none_or(|(prev_buf, prev_len)| {
                    prev_len != tooltip_len || prev_buf[..prev_len] != tooltip_utf16[..tooltip_len]
                });

                self.current_spec = Some(spec.clone());
                self.current_tooltip = Some((tooltip_utf16, tooltip_len));

                if !icon_changed && !tooltip_changed {
                    return Ok(Vec::new());
                }

                Ok(vec![TrayAction::Modify {
                    guid,
                    icon_changed,
                    tooltip_changed,
                    spec,
                    tooltip_utf16,
                    tooltip_len,
                }])
            }
        }
    }

    /// Record a `TaskbarCreated` broadcast from Explorer.
    ///
    /// If the tray icon is currently active, marks it as [`TrayLifecycleState::NeedsReplay`]
    /// so [`Self::plan_replay`] (or the next [`Self::sync`]) re-adds it. If detached,
    /// this is a no-op.
    pub fn on_taskbar_created(&mut self) {
        if self.lifecycle == TrayLifecycleState::Active {
            self.lifecycle = TrayLifecycleState::NeedsReplay;
        }
    }

    /// Consume a pending `TaskbarCreated` replay and return the `Add` action
    /// needed to re-register the icon with Explorer.
    pub fn plan_replay(&mut self) -> Option<TrayAction> {
        if self.lifecycle != TrayLifecycleState::NeedsReplay {
            return None;
        }
        let guid = self.current_guid?;
        let spec = self.current_spec.clone()?;
        let (tooltip_utf16, tooltip_len) = self
            .current_tooltip
            .unwrap_or_else(|| encode_tooltip_utf16(&spec.tooltip));
        self.lifecycle = TrayLifecycleState::Active;
        self.add_retry_used = false;
        Some(TrayAction::Add {
            guid,
            spec,
            tooltip_utf16,
            tooltip_len,
        })
    }

    /// Notify the state machine that `Shell_NotifyIconW(NIM_ADD)` failed (for
    /// example with `E_FAIL` caused by an orphaned GUID after a hard crash).
    ///
    /// Permits at most one `DeleteThenAdd` retry per add attempt.
    pub fn on_add_failed(&mut self) -> Result<TrayAction, TrayError> {
        if self.lifecycle == TrayLifecycleState::Detached {
            return Err(TrayError::NotActive);
        }
        if self.add_retry_used {
            return Err(TrayError::AlreadyRetriedAdd);
        }
        let guid = self.current_guid.ok_or(TrayError::NotActive)?;
        let spec = self.current_spec.clone().ok_or(TrayError::NotActive)?;
        let (tooltip_utf16, tooltip_len) = self
            .current_tooltip
            .unwrap_or_else(|| encode_tooltip_utf16(&spec.tooltip));
        self.add_retry_used = true;
        Ok(TrayAction::DeleteThenAdd {
            guid,
            spec,
            tooltip_utf16,
            tooltip_len,
        })
    }

    /// Notify the state machine that `NIM_ADD` + `NIM_SETVERSION(4)` succeeded,
    /// resetting the one-shot orphan retry guard.
    pub fn on_add_succeeded(&mut self) {
        self.add_retry_used = false;
    }

    /// Request opening the tray context menu at screen pixel `anchor`.
    pub fn request_menu_open(&mut self, anchor: (i32, i32)) -> Result<Vec<TrayAction>, TrayError> {
        if self.lifecycle == TrayLifecycleState::Detached {
            return Err(TrayError::NotActive);
        }
        self.menu_state = TrayMenuState::Open { anchor };
        Ok(vec![TrayAction::ShowMenu { anchor }])
    }

    /// Request dismissing the tray context menu, emitting [`TrayAction::PostDismissSync`]
    /// if the menu was open.
    pub fn request_menu_dismiss(&mut self) -> Vec<TrayAction> {
        match self.menu_state {
            TrayMenuState::Open { .. } => {
                self.menu_state = TrayMenuState::PendingDismissSync;
                vec![TrayAction::PostDismissSync]
            }
            TrayMenuState::Closed | TrayMenuState::PendingDismissSync => Vec::new(),
        }
    }

    /// Acknowledge that the posted `WM_NULL` dismiss synchronization completed.
    pub fn on_dismiss_sync_complete(&mut self) {
        if self.menu_state == TrayMenuState::PendingDismissSync {
            self.menu_state = TrayMenuState::Closed;
        }
    }

    /// Tear down the tray icon unconditionally on app exit / `WM_ENDSESSION`.
    pub fn shutdown(&mut self) -> Vec<TrayAction> {
        self.detach()
    }

    fn detach(&mut self) -> Vec<TrayAction> {
        let mut actions = Vec::new();
        if self.is_menu_open() {
            actions.push(TrayAction::PostDismissSync);
        }
        self.menu_state = TrayMenuState::Closed;
        if let Some(guid) = self.current_guid.take() {
            actions.push(TrayAction::Delete { guid });
        }
        self.current_spec = None;
        self.current_tooltip = None;
        self.lifecycle = TrayLifecycleState::Detached;
        self.add_retry_used = false;
        actions
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn sample_spec(tooltip: &str) -> TraySpec {
        TraySpec {
            key: "main".to_owned(),
            icon: TrayIconSource::AppIcon,
            tooltip: tooltip.to_owned(),
        }
    }

    #[test]
    fn uuid_v5_matches_rfc_4122_dns_vector() {
        // RFC 4122 Appendix C / Python uuid.uuid5(uuid.NAMESPACE_DNS, "python.org")
        const NAMESPACE_DNS: [u8; 16] = [
            0x6b, 0xa7, 0xb8, 0x10, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4,
            0x30, 0xc8,
        ];
        let guid = uuid_v5(&NAMESPACE_DNS, b"python.org");
        assert_eq!(guid.to_string(), "886313e1-3b8a-5372-9b90-0c9aee199e5d");
        assert_eq!(guid.version(), 5);
        assert_eq!(guid.variant_bits(), 0b10);
    }

    #[test]
    fn derive_tray_guid_is_deterministic_and_injective() {
        let a = derive_tray_guid("Acme.Todos", "main");
        let b = derive_tray_guid("Acme.Todos", "main");
        let c = derive_tray_guid("Acme.Todos", "secondary");
        let d = derive_tray_guid("Acme.Todo", "smain");
        assert_eq!(a, b);
        assert_ne!(a, c);
        assert_ne!(a, d);
        assert_eq!(a.version(), 5);
        assert_eq!(a.variant_bits(), 0b10);
    }

    #[test]
    fn tooltip_clamps_without_splitting_surrogate_pair() {
        // 126 ASCII 'a's + 1 emoji (2 UTF-16 code units) => must stop at 126, not 127!
        let mut s = "a".repeat(126);
        s.push('😀');
        let (buf, len) = encode_tooltip_utf16(&s);
        assert_eq!(len, 126);
        assert_eq!(buf[len], 0);
        assert!(String::from_utf16(&buf[..len]).is_ok());

        // 125 ASCII 'a's + 1 emoji (2 UTF-16 code units) => fits exactly at 127.
        let mut exact = "a".repeat(125);
        exact.push('😀');
        let (buf2, len2) = encode_tooltip_utf16(&exact);
        assert_eq!(len2, 127);
        assert_eq!(buf2[127], 0);
        assert_eq!(String::from_utf16(&buf2[..len2]).unwrap(), exact);
    }

    #[test]
    fn tooltip_strips_embedded_nuls() {
        let (buf, len) = encode_tooltip_utf16("hello\0world");
        assert_eq!(String::from_utf16(&buf[..len]).unwrap(), "helloworld");
        assert_eq!(buf[len], 0);
    }

    #[test]
    fn lifecycle_add_modify_noop_replay_delete() {
        let mut state = TrayState::new("Acme.Todos").unwrap();
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Detached);

        // Detached + None -> no-op
        assert!(state.sync(None).unwrap().is_empty());

        // Detached + Some -> Add
        let actions = state.sync(Some(sample_spec("Ready"))).unwrap();
        assert_eq!(actions.len(), 1);
        assert!(matches!(actions[0], TrayAction::Add { .. }));
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Active);

        // Identical spec -> no-op
        assert!(state.sync(Some(sample_spec("Ready"))).unwrap().is_empty());

        // Tooltip changed -> Modify(icon_changed=false, tooltip_changed=true)
        let actions = state.sync(Some(sample_spec("3 tasks due"))).unwrap();
        assert_eq!(actions.len(), 1);
        assert!(matches!(
            actions[0],
            TrayAction::Modify {
                icon_changed: false,
                tooltip_changed: true,
                ..
            }
        ));

        // Icon changed -> Modify(icon_changed=true, tooltip_changed=false)
        let mut asset_spec = sample_spec("3 tasks due");
        asset_spec.icon = TrayIconSource::Asset("icons/tray.ico".to_owned());
        let actions = state.sync(Some(asset_spec)).unwrap();
        assert!(matches!(
            actions.as_slice(),
            [TrayAction::Modify {
                icon_changed: true,
                tooltip_changed: false,
                ..
            }]
        ));

        // Explorer restart -> NeedsReplay -> plan_replay -> Add
        state.on_taskbar_created();
        assert!(state.needs_replay());
        let replay = state.plan_replay();
        assert!(matches!(replay, Some(TrayAction::Add { .. })));
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Active);
        assert!(state.plan_replay().is_none());

        // Detach -> Delete
        let actions = state.sync(None).unwrap();
        assert!(matches!(actions.as_slice(), [TrayAction::Delete { .. }]));
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Detached);

        // TaskbarCreated while Detached does nothing
        state.on_taskbar_created();
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Detached);
        assert!(state.plan_replay().is_none());
    }

    #[test]
    fn key_change_deletes_old_guid_and_adds_new_guid() {
        let mut state = TrayState::new("Acme.Todos").unwrap();
        let _ = state.sync(Some(sample_spec("A"))).unwrap();
        let old_guid = state.current_guid().unwrap();

        let next = TraySpec {
            key: "alt".to_owned(),
            icon: TrayIconSource::AppIcon,
            tooltip: "B".to_owned(),
        };
        let actions = state.sync(Some(next)).unwrap();
        assert_eq!(actions.len(), 2);
        assert!(matches!(actions[0], TrayAction::Delete { guid } if guid == old_guid));
        assert!(matches!(actions[1], TrayAction::Add { guid, .. } if guid != old_guid));
    }

    #[test]
    fn orphan_add_retry_is_bounded_to_one_attempt() {
        let mut state = TrayState::new("Acme.Todos").unwrap();
        assert_eq!(state.on_add_failed(), Err(TrayError::NotActive));

        let _ = state.sync(Some(sample_spec("A"))).unwrap();
        assert!(matches!(
            state.on_add_failed(),
            Ok(TrayAction::DeleteThenAdd { .. })
        ));
        assert_eq!(state.on_add_failed(), Err(TrayError::AlreadyRetriedAdd));

        // Once succeeded, future cycles can retry again.
        state.on_add_succeeded();
        assert!(matches!(
            state.on_add_failed(),
            Ok(TrayAction::DeleteThenAdd { .. })
        ));
    }

    #[test]
    fn menu_open_dismiss_and_shutdown_transitions() {
        let mut state = TrayState::new("Acme.Todos").unwrap();
        assert_eq!(
            state.request_menu_open((100, 200)),
            Err(TrayError::NotActive)
        );

        let _ = state.sync(Some(sample_spec("A"))).unwrap();
        assert_eq!(
            state.request_menu_open((100, 200)).unwrap(),
            vec![TrayAction::ShowMenu { anchor: (100, 200) }]
        );
        assert!(state.is_menu_open());

        assert_eq!(
            state.request_menu_dismiss(),
            vec![TrayAction::PostDismissSync]
        );
        assert_eq!(state.menu_state(), TrayMenuState::PendingDismissSync);
        // Second dismiss while pending is a no-op
        assert!(state.request_menu_dismiss().is_empty());

        state.on_dismiss_sync_complete();
        assert_eq!(state.menu_state(), TrayMenuState::Closed);

        // Open menu then shutdown emits both PostDismissSync and Delete
        let _ = state.request_menu_open((50, 60)).unwrap();
        let shutdown = state.shutdown();
        assert_eq!(shutdown.len(), 2);
        assert_eq!(shutdown[0], TrayAction::PostDismissSync);
        assert!(matches!(shutdown[1], TrayAction::Delete { .. }));
        assert_eq!(state.menu_state(), TrayMenuState::Closed);
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Detached);
    }

    #[test]
    fn validation_rejects_bad_identity_key_and_asset() {
        assert_eq!(TrayState::new("").unwrap_err(), TrayError::EmptyAppIdentity);
        assert_eq!(validate_tray_key(""), Err(TrayError::EmptyKey));
        assert!(matches!(
            validate_tray_key(&"x".repeat(65)),
            Err(TrayError::KeyTooLong { len: 65, max: 64 })
        ));
        assert_eq!(
            validate_tray_key("bad key"),
            Err(TrayError::InvalidKeyChar(' '))
        );
        let bad_asset = TraySpec {
            key: "main".to_owned(),
            icon: TrayIconSource::Asset(String::new()),
            tooltip: "ok".to_owned(),
        };
        assert_eq!(bad_asset.validate(), Err(TrayError::InvalidAssetRef));
    }

    #[test]
    fn needs_replay_sync_updates_and_clamped_tooltip_dedups() {
        let mut state = TrayState::new("Acme.Todos").unwrap();
        let long_a = format!("{}A", "x".repeat(130));
        let long_b = format!("{}B", "x".repeat(130));
        let _ = state.sync(Some(sample_spec(&long_a))).unwrap();
        // Both clamp to the exact same 127 UTF-16 code units -> no redundant Modify!
        assert!(state.sync(Some(sample_spec(&long_b))).unwrap().is_empty());

        // TaskbarCreated followed by sync(Some(updated)) replays with the latest spec
        state.on_taskbar_created();
        let updated = sample_spec("Updated after Explorer restart");
        let actions = state.sync(Some(updated.clone())).unwrap();
        assert_eq!(actions.len(), 1);
        assert!(matches!(
            &actions[0],
            TrayAction::Add { spec, .. } if spec == &updated
        ));
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Active);

        // TaskbarCreated followed by sync(None) detaches cleanly
        state.on_taskbar_created();
        let detach = state.sync(None).unwrap();
        assert!(matches!(detach.as_slice(), [TrayAction::Delete { .. }]));
        assert_eq!(state.lifecycle_state(), TrayLifecycleState::Detached);
    }

    proptest! {
        #[test]
        fn prop_tooltip_utf16_always_valid_and_nul_terminated(s in ".*") {
            let (buf, len) = encode_tooltip_utf16(&s);
            prop_assert!(len <= MAX_TOOLTIP_UTF16);
            prop_assert_eq!(buf[len], 0);
            prop_assert!(!buf[..len].contains(&0));
            // Must decode back to valid Rust UTF-8 (proves no lone surrogates!)
            let decoded = String::from_utf16(&buf[..len]);
            prop_assert!(decoded.is_ok());
            // Decoded text must be a prefix of NUL-stripped input
            let stripped: String = s.chars().filter(|&c| c != '\0').collect();
            prop_assert!(stripped.starts_with(&decoded.unwrap()));
        }

        #[test]
        fn prop_tray_guid_always_rfc4122_v5(app in ".{1,64}", key in "[a-zA-Z0-9._-]{1,32}") {
            let g1 = derive_tray_guid(&app, &key);
            let g2 = derive_tray_guid(&app, &key);
            prop_assert_eq!(g1, g2);
            prop_assert_eq!(g1.version(), 5);
            prop_assert_eq!(g1.variant_bits(), 0b10);
            prop_assert_eq!(g1.to_string().len(), 36);
        }

        #[test]
        fn prop_tray_replay_recovers_after_arbitrary_taskbar_restarts(
            restarts in 1usize..10,
            tooltip in ".*"
        ) {
            let mut state = TrayState::new("Acme.Prop").unwrap();
            let spec = sample_spec(&tooltip);
            let add = state.sync(Some(spec.clone())).unwrap();
            prop_assert_eq!(add.len(), 1);
            let expected_guid = state.current_guid().unwrap();

            for _ in 0..restarts {
                state.on_taskbar_created();
                prop_assert!(state.needs_replay());
            }
            let replay = state.plan_replay();
            match replay {
                Some(TrayAction::Add { guid, spec: replayed, .. }) => {
                    prop_assert_eq!(guid, expected_guid);
                    prop_assert_eq!(replayed, spec);
                }
                other => prop_assert!(false, "expected Add replay, got {other:?}"),
            }
            prop_assert_eq!(state.lifecycle_state(), TrayLifecycleState::Active);
        }
    }
}
