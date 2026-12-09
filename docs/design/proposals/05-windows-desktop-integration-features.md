# Proposal 05: Opt-In Windows Desktop Integration Features

- **Target Release:** `roc-native-windows` 0.4.0
- **Status:** Design Proposal (Implementation-Ready)
- **Scope:** `Win.Features.tray`, `Win.Features.notifications`, `Win.Features.print`, `Win.Features.single_instance` + `Boot.url` / `Boot.launch_files`, and Full Window Placement Persistence (`window-placement`)
- **Non-Goals:** PDF generation (handled by pure-Roc `roc-pdf`; `Win.Features.print` complements `roc-pdf` for live Windows printing and Print Dialog workflows without duplicating PDF generation in Rust), background Windows Services, MSIX-only APIs, or unattended silent printing.

---

## Table of Contents

1. [Motivation, Security Model & Zero-Overhead Linking Architecture](#1-motivation-security-model--zero-overhead-linking-architecture)
2. [`Win.Features.tray` (System Tray / Notification Area Icon)](#2-winfeaturestray-system-tray--notification-area-icon)
3. [`Win.Features.notifications` (Native Windows 11 Toast Notifications)](#3-winfeaturesnotifications-native-windows-11-toast-notifications)
4. [`Win.Features.print` (Native Windows Printing, Complementing `roc-pdf`)](#4-winfeaturesprint-native-windows-printing-complementing-roc-pdf)
5. [`Win.Features.single_instance` + `Boot.url` & `Boot.launch_files`](#5-winfeaturessingle_instance--booturl--bootlaunch_files)
6. [Full Window Placement Persistence Event (`window-placement`)](#6-full-window-placement-persistence-event-window-placement)
7. [Complete Roc Signatures, `roc glue` ABI, Security, Testing & Phased Plan](#7-complete-roc-signatures-roc-glue-abi-security-testing--phased-plan)

---

## 1. Motivation, Security Model & Zero-Overhead Linking Architecture

### 1.1 Motivation

`roc-native-windows` 0.3.0 provides a complete Fluent 2 single-surface DirectComposition UI stack (`host-scene` + `host-a11y`), retained vector graphics (`Ui.canvas`), background Roc workers, scoped file/folder capabilities, WinHTTP, TCP/TLS, and `Win.Cmd`. Real-world Windows desktop applications additionally require five native shell integrations:

1. **System Tray (`Win.Features.tray`)**: Notification area icon, tooltip, click/context-menu routing, Fluent `OverlayBridge` cursor menu, minimize/hide-to-tray lifecycle, and Explorer restart recovery (`TaskbarCreated`).
2. **Native Toast Notifications (`Win.Features.notifications`)**: Windows 11 WinRT `ToastNotificationManager` notifications with buttons, grouping/tags, expiration, suppression, activation routing, and unpackaged Win32 `.exe` AUMID registration.
3. **Native Printing (`Win.Features.print`)**: User-gesture-gated `PrintDlgExW` + GDI spooling with DIP-to-printer-DPI scaling, banding, and `SceneHost` / paginated document rendering—complementing pure-Roc `roc-pdf` without duplicating PDF synthesis in Rust.
4. **Single-Instance Activation & Launch Provenance (`Win.Features.single_instance`, `Boot.url`, `Boot.launch_files`)**: Named per-app session mutex + `WM_COPYDATA` activation forwarding, allowlisted custom protocol URI routing (`myapp://...`), and Explorer "Open With" launches backed by host-minted read-only `Engine.File` capability handles.
5. **Full Window Placement Persistence (`window-placement`)**: Debounced `on_placement_change` event on `Ui.window` built on `GetWindowPlacement`, closing the round-trip loop with 0.3.0's `WindowStartup` + `MONITOR_DEFAULTTONEAREST` startup clamping.

### 1.2 Architectural Principles & Roc Style Compliance

Every feature in this proposal strictly adheres to `docs/architecture.adoc` and the Roc **Platforms and the host boundary** contract:

- **Host gives facts; Roc gives verdicts.** Native callbacks deliver typed facts (tray click, toast activation payload, `WindowPlacement` normal rect + mode + DPI, `LaunchActivation { url, files }`). Roc application code decides what state changes occur (hiding/restoring windows, dismissing dialogs, persisting placement, navigating routes).
- **No blocking hosted calls on the UI thread.** Per `docs/architecture.adoc#effects-that-wait`, page-side operations use `EngineHost.service_ask` / `EngineHost.service_command` or declarative `Ui` wire elements/attributes. Long-running work (WinRT toast dispatch, GDI print rasterization/spooling) runs off the UI thread after UI-thread confirmation/snapshotting.
- **No `Bool` or `Str` errors across the boundary.** Every hosted symbol returns an explicit status byte or length-prefixed binary payload decoded at the platform boundary into closed Roc tag unions or `Try(a, ErrorTag)`. `Try(_, Str)` is forbidden.
- **Capability provenance is enforced in the host.** Launch arguments never grant ambient filesystem access: `Boot.launch_files` and `LaunchActivation.files` deliver host-minted read-only `Engine.File` handles opened with `FILE_FLAG_OPEN_REPARSE_POINT` and verified as regular disk files (`FILE_TYPE_DISK`). Printing always requires user confirmation via `PrintDlgExW`. Custom URI schemes require an explicit startup allowlist.
- **`roc glue` verification.** Every new symbol in `platform/main.roc`'s `hosted` or `provides` blocks is verified by `scripts/check_glue.roc` against `host/src/roc_platform_abi.rs`.
- **Pure Rust state machines in `host/crates/`.** All non-Win32 state machines, codecs, validators, and geometry calculations live in `host/crates/host-policy/` and a new pure crate `host/crates/host-desktop/` with zero `windows` / `windows-sys` dependencies (enforced by `check_pure_crates!` in `scripts/build.roc`).

### 1.3 Zero-Overhead Opt-In Linking Architecture (D11)

`roc-native-windows` does not use a monolithic `features.rs` dispatch table. Instead, each feature owns its own registration symbol and installs function pointers into thread-local or `OnceLock` vtable slots during the startup pass (`roc_engine_register`), sealed once in `host/src/grants.rs` via `host_policy::grants`:

```mermaid
flowchart LR
    subgraph Roc["Roc App & Platform"]
        App["src/main.roc: native = Win.Features.use(...)"]
        Feat["platform/Features.roc (opaque Registrations)"]
        FHost["platform/FeatureHost.roc (one hosted fn per feature)"]
        Main["platform/main.roc (roc_engine_register)"]
    end

    subgraph Host["Rust Host (LTO + /OPT:REF)"]
        Grants["host/src/grants.rs + host-policy::grants (write-once sealed table)"]
        TrayMod["host/src/tray.rs (roc_windows_register_tray)"]
        NotifMod["host/src/notifications.rs (roc_windows_register_notifications)"]
        PrintMod["host/src/print.rs (roc_windows_register_print)"]
        SIMod["host/src/single_instance.rs (roc_windows_register_single_instance)"]
        Slots["Core Function-Pointer Slots (App / Effects / Surfaces, Default = None)"]
    end

    App --> Feat --> FHost --> Main
    Main -- "only listed features linked" --> TrayMod & NotifMod & PrintMod & SIMod
    TrayMod & NotifMod & PrintMod & SIMod --> Grants
    TrayMod & NotifMod & PrintMod & SIMod -- "install fn ptrs" --> Slots
```

**Why unused features add 0 bytes and 0 DLL imports:**

1. `platform/Features.roc` wraps each feature's individual `FeatureHost.<name>!` call in its own `FeatureHost.registration(...)` closure (never a tag union or shared switch).
2. `host/src/window/mod.rs`, `host/src/effects.rs`, and `host/src/surfaces.rs` contain **no direct references** to `tray::native`, `notifications::native`, `print::native`, or `single_instance::native`. They call only through `Option<Vtable>` slots initialized to `None`.
3. Under `--profile size` (`opt-level = "z"`, fat LTO, `codegen-units = 1`, `lld-link /OPT:REF`), if an app omits a feature from `native`, its `roc_windows_register_<feature>` symbol is unreachable from `main`, so the linker strips the entire module and every Win32/WinRT import it references.
4. `Win.Features.tray`, `Win.Features.notifications`, `Win.Features.print`, and `Win.Features.single_instance` each follow the exact same pattern already proven by `host/src/taskbar.rs` (`PLAYER`), `host/src/raster.rs` (`DECODERS`), `host/src/effects.rs` (`FILES`, `COPY_TEXT`), `host/src/effects/tcp/mod.rs`, and `host/src/effects/cmd.rs`.

### 1.4 Win32 / WinRT APIs, DLL Imports & D11 PE Gate

`scripts/build.roc`'s `check_linked_features!` inspects shipping `--profile size` PE binaries to guarantee dead-stripping never regresses.

| Feature | Feature ID | Grant / Config | Primary Win32 / WinRT APIs | DLL Import Delta vs `starter.exe` | D11 `check_linked_features!` Gate |
| :--- | :---: | :--- | :--- | :--- | :--- |
| `Win.Features.tray` | `44` | `Grant::None` | `Shell_NotifyIconW`, `Shell_NotifyIconGetRect`, `RegisterWindowMessageW("TaskbarCreated")`, `CreateIconIndirect`, `LookupIconIdFromDirectoryEx`, `CreateIconFromResourceEx`, `SetForegroundWindow`, `PostMessageW(WM_NULL)` | **0 new DLLs** (`shell32.dll`, `user32.dll`, `gdi32.dll` already linked) | PE binary contains `"Shell_NotifyIconW"` iff feature registered |
| `Win.Features.notifications` | `45` | `Grant::Notifications` (`app_id`) | WinRT `ToastNotificationManager`, `XmlDocument`, `ToastNotification`; `SetCurrentProcessExplicitAppUserModelID`, `RegCreateKeyExW` / `RegSetValueExW` (`HKCU\Software\Classes\AppUserModelId\...`) | **0 new DLLs** (`api-ms-win-core-winrt-l1-1-0`, `advapi32.dll`, `shell32.dll` already linked) | PE binary contains `"SetCurrentProcessExplicitAppUserModelID"` and `"ToastNotificationManager"` iff feature registered |
| `Win.Features.print` | `46` | `Grant::None` (user-gesture modal) | `PrintDlgExW`, `StartDocW`, `StartPage`, `EndPage`, `EndDoc`, `AbortDoc`, `GetDeviceCaps`, `StretchDIBits`, `DeleteDC` | **`+comdlg32.dll`** only when registered (`starter.exe` has **0** `comdlg32.dll` import because file pickers use COM `IFileDialog`) | `dlls.contains("comdlg32.dll") == has_print` AND `"PrintDlgExW"` / `"StartDocW"` iff feature registered |
| `Win.Features.single_instance` | `47` | `Grant::SingleInstance` (`app_id`) | `CreateMutexExW`, `FindWindowExW`, `GetWindowThreadProcessId`, `AllowSetForegroundWindow`, `SendMessageTimeoutW(WM_COPYDATA)`, `OpenProcess`, `OpenProcessToken`, `GetTokenInformation`, `EqualSid` | **0 new DLLs** (`kernel32.dll`, `user32.dll`, `advapi32.dll` already linked); **does NOT import `CreateNamedPipeW`**, preserving `Win.Features.cmd`'s exclusive D11 pipe gate | PE binary contains `"AllowSetForegroundWindow"` and `"CreateMutexExW"` iff feature registered; `"CreateNamedPipeW"` stays exclusive to `Win.Features.cmd` |
| Window Placement (`window-placement`) | Core | None | `GetWindowPlacement`, `GetDpiForWindow`, `GetDpiForMonitor` (`shcore.dll` dynamically or `GetDpiForWindow`), `MonitorFromPoint`, `GetMonitorInfoW` | **0 new DLLs** (`user32.dll`, `gdi32.dll` already linked) | No extra DLLs on `starter.exe` |

> **Why `single_instance` uses `CreateMutexExW` + `WM_COPYDATA` instead of `CreateNamedPipeW`:**
> `scripts/build.roc` line 496 enforces that `CreateNamedPipeW` appears exclusively in apps registering `Win.Features.cmd`. Using `CreateMutexExW` (`Local\...`) + a session-local message-only IPC window receiving `WM_COPYDATA` (with explicit same-user SID verification and `AllowSetForegroundWindow`) requires zero background listener threads, inherits Windows UIPI integrity protection automatically, and keeps `CreateNamedPipeW` strictly exclusive to `Win.Features.cmd`.

### 1.5 `Cargo.toml` Additions

In `host/Cargo.toml` (under `[target.'cfg(windows)'.dependencies]`):

- `windows` features: add `"Data_Xml_Dom"` and `"UI_Notifications"` (for `Win.Features.notifications` only; LTO strips all WinRT projections when unregistered).
- `windows-sys` features: add `"Win32_Graphics_Printing"` and `"Win32_UI_Controls_Dialogs"` (for `PrintDlgExW`, `PRINTDLGEXW`, `DEVMODEW`, `DOCINFOW`—already backed by `comdlg32` and `gdi32` in `scripts/build.roc`'s link probe library list).
- Workspace member: `host/crates/host-desktop` added to `host/Cargo.toml` `[dependencies]` and `scripts/build.roc`'s `pure_crates` list (verified zero `windows`/`windows-sys` deps by `check_pure_crates!`).

---

## 2. `Win.Features.tray` (System Tray / Notification Area Icon)

### 2.1 Lifecycle & Window Visibility Model

A system tray icon is declared as part of `Ui.window` (on the primary window, or a designated window in `Ui.windows`) alongside a reactive `visibility` signal and optional minimize interception:

- **`Ui.WindowVisibility`**: `[Visible, Hidden, Minimized]` (default `Visible`).
- **`Ui.WindowProps(ctx)` additions**:
  - `visibility : Signal(ctx, WindowVisibility) ?? Engine.const(Visible)`
  - `on_minimize : [UseDefaultMinimize, Handle(HandlerOf(ctx, {}))] ?? UseDefaultMinimize`
  - `tray : [NoTray, Tray(Tray.Props(ctx))] ?? NoTray`
- **Hide-to-tray / Minimize-to-tray without breaking `SurfaceRegistry` or `Engine.guard_leave`**:
  1. When `on_minimize: Handle(handler)` is set, `window_proc` intercepts `WM_SYSCOMMAND` with `(wparam & 0xFFF0) == SC_MINIMIZE`, returns `0` without minimizing, and delivers `"minimize-request"` to Roc. Roc decides whether to set `visibility` to `Hidden` or `Minimized`.
  2. When `visibility` transitions to `Hidden`, `SurfaceRegistry` calls `ShowWindow(hwnd, SW_HIDE)` and records `hidden_to_tray = true`—it does **not** destroy the HWND and does **not** remove the window from `self.order`. Consequently:
     - `SurfaceRegistry::exited()` stays `false` (the app remains alive in the tray).
     - `Engine.guard_leave` (wire opcode `25`) remains mounted and active.
  3. When `visibility` transitions back to `Visible`, `SurfaceRegistry` calls `ShowWindow(hwnd, SW_SHOW)`, `ShowWindow(hwnd, SW_RESTORE)` (if minimized), and `SetForegroundWindow(hwnd)`.
  4. **Clean exit & `Engine.guard_leave` coordination**:
     - `App` tracks `leave_guarded : bool` from wire opcode `25` (`host/src/window/mod.rs` line 605, currently ignored).
     - Single-window `Ui.window` apps with `close: Handle(...)` can terminate cleanly from a tray "Quit" menu item via `Win.Tray.quit({})` (service command kind `232`), while `Ui.windows` apps unmount their last `Ui.window`.
     - If `Win.Tray.quit({})` is issued while `leave_guarded == true` and the primary window has a `close-request` handler, the host restores the hidden window and delivers `close-request` so the app can show its Fluent `Ui.dialog` confirmation; `Win.Tray.force_quit({})` (kind `233`) bypasses the guard after user confirmation.
     - On `WM_ENDSESSION` (`wparam != 0`) or normal `SurfaceRegistry::shutdown()`, `Drop for TrayHost` unconditionally invokes `Shell_NotifyIconW(NIM_DELETE, &nid)` and destroys owned `HICON` handles before `PostQuitMessage(0)`, preventing ghost icons in Explorer.

### 2.2 Win32 `Shell_NotifyIconW` & Explorer Restart Recovery

```mermaid
stateDiagram-v2
    [*] --> Detached
    Detached --> Active: Sync with TrayProps (NIM_ADD + NIM_SETVERSION 4)
    Active --> Active: Icon or tooltip changed (NIM_MODIFY + atomic HICON swap)
    Active --> NeedsReplay: TaskbarCreated broadcast (Explorer restarted)
    NeedsReplay --> Active: App poll replays NIM_ADD + NIM_SETVERSION 4
    Active --> Detached: Tray removed from tree (NIM_DELETE + DestroyIcon)
    Active --> [*]: App exit or Drop (NIM_DELETE + DestroyIcon)
```

1. **Dedicated Non-`HWND_MESSAGE` Owner Window**:
   - Windows broadcasts `TaskbarCreated` only to top-level windows—**`HWND_MESSAGE` windows never receive `HWND_BROADCAST` messages**.
   - `TrayHost` creates a dedicated hidden 0×0 top-level owner window (`WS_POPUP`, `WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE`, never shown, zero taskbar button) on the UI thread.
   - Using a dedicated top-level owner window guarantees: (a) `TaskbarCreated` is always received even when the main `Ui.window` is hidden or recreated in `Ui.windows`, and (b) `SetForegroundWindow(tray_owner_hwnd)` for tray context menus never flashes or reveals a hidden main window.
2. **`NOTIFYICONDATAW` Setup**:
   - `cbSize = size_of::<NOTIFYICONDATAW>() as u32`
   - `hWnd = tray_owner_hwnd`
   - `uFlags = NIF_ICON | NIF_TIP | NIF_MESSAGE | NIF_GUID | NIF_SHOWTIP`
   - `uCallbackMessage = TRAY_CALLBACK` (`WM_APP + 15`, distinct in `host_messages_are_distinct`)
   - `guidItem`: deterministic UUIDv5 (`NAMESPACE_TRAY` + `exe_canonical_identity_or_app_id` + `tray_key`) so Windows preserves user pin/overflow placement across app launches. If `NIM_ADD` fails with `E_FAIL` due to an orphaned GUID from a hard crash, `TrayHost` executes one `NIM_DELETE` + `NIM_ADD` retry.
   - Immediately after `NIM_ADD`, sets `nid.Anonymous.uVersion = NOTIFYICON_VERSION_4` and calls `Shell_NotifyIconW(NIM_SETVERSION, &nid)`.
   - `szTip`: UTF-16 encoded tooltip truncated cleanly at UTF-16 scalar boundaries (never splitting a surrogate pair) to `<= 127` code units + NUL (`[u16; 128]`).
3. **Explorer Restart Recovery (`TaskbarCreated`)**:
   - Mirrors `host/src/taskbar.rs`: `TASKBAR_CREATED: OnceLock<u32>` stores `RegisterWindowMessageW(w!("TaskbarCreated"))`.
   - When `window_proc` receives `message == TASKBAR_CREATED`, it marks a thread-local `TRAY_REPLAY_PENDING` flag and returns `0` without borrowing `APP`.
   - `App::poll()` drains `TRAY_REPLAY_PENDING` and drives pure `host_desktop::tray_replay::TrayReplay` to replay `NIM_ADD` + `NIM_SETVERSION(4)` with the latest icon and tooltip.

### 2.3 DPI-Crisp Icon Decoding Pipeline

`Tray.IconSource` supports `[AppIcon, Asset(Str)]`:

- **Target Physical Size**: Query taskbar monitor DPI via `Shell_NotifyIconGetRect(&id, &mut rect)` -> `MonitorFromRect(&rect, MONITOR_DEFAULTTONEAREST)` -> `GetDpiForMonitor` (falling back to `GetDpiForSystem`), then `cx = GetSystemMetricsForDpi(SM_CXSMICON, dpi)`, `cy = GetSystemMetricsForDpi(SM_CYSMICON, dpi)` (16px @ 100%, 24px @ 150%, 32px @ 200%). Re-decoded automatically on `WM_DPICHANGED` / `WM_DISPLAYCHANGE`.
- **`AppIcon`**: Reuses `window_icons.rs`'s `LoadImageW(GetModuleHandleW(null()), APP_ICON, IMAGE_ICON, cx, cy, 0)`.
- **`Asset(ref)`**: Resolved strictly through `crate::asset_catalog::resolve` + `crate::rooted::read_asset` (max 32 MiB, zero path traversal):
  - `.ico`: Selects the sharpest embedded frame via `LookupIconIdFromDirectoryEx` + `CreateIconFromResourceEx` at `(cx, cy)`.
  - `.png` / `.bmp` / `.jpg`: Decodes via WIC (`IWICImagingFactory` -> `IWICBitmapDecoder` -> `IWICBitmapScaler` with `WICBitmapInterpolationModeFant` to `(cx, cy)` -> `GUID_WICPixelFormat32bppBGRA`) -> `CreateDIBSection` color bitmap + 1bpp monochrome mask `CreateBitmap` -> `CreateIconIndirect` -> immediately `DeleteObject` both temporary bitmaps.
- **Atomic Swap**: The previous `HICON` is destroyed with `DestroyIcon` **only after** `Shell_NotifyIconW(NIM_MODIFY, &nid)` succeeds.

### 2.4 Events & Reusing `OverlayBridge` Menu with Foreground/Dismiss Trick

Under `NOTIFYICON_VERSION_4`, `TRAY_CALLBACK` delivers:
- `LOWORD(lparam)` = Win32 event; `GET_X_LPARAM(wparam)` / `GET_Y_LPARAM(wparam)` = screen anchor pixel point.
- Mapped to `Tray.Event : [Click, DoubleClick, MiddleClick, ContextMenu]` (routing `NIN_SELECT | NIN_KEYSELECT | WM_LBUTTONUP` -> `Click`, `WM_LBUTTONDBLCLK` -> `DoubleClick`, `WM_MBUTTONUP` -> `MiddleClick`, `WM_CONTEXTMENU | WM_RBUTTONUP` -> `ContextMenu`).

**Fluent Tray Context Menu via `OverlayBridge`**:
- `Tray.Props(ctx)` accepts `menu : [NoMenu, Menu({ open : Signal(ctx, Bool), on_dismiss : HandlerOf(ctx, {}), items : List(Ui.MenuItem(ctx)) })]`.
- Rendered in Roc via `FluentOverlays.hosted_menu_surface` with `placement: Cursor` inside a dedicated `<ui-tray-menu>` slot reconciled by `OverlayBridge` onto `tray_owner_hwnd`.
- **Mandatory Win32 Foreground + Dismiss Sequence (KB135788)**:
  1. When `menu.open` transitions `False -> True` (typically in response to `Tray.Event.ContextMenu`):
     - Anchor point = last tray callback screen coordinate (or `GetCursorPos` if opened programmatically).
     - `SetForegroundWindow(tray_owner_hwnd)` **before** showing the `RocSceneOverlay` popup window.
     - `place_overlay_rect` computes `OverlayPlacement::Cursor` clamped to the taskbar monitor's `rcWork`, flipping upward cleanly above the Windows 11 taskbar with Fluent acrylic backdrop, rounded corners, and UIA `Menu` tree.
  2. Clicking anywhere outside the menu (desktop, taskbar, another application) deactivates `tray_owner_hwnd` (`WM_ACTIVATEAPP(FALSE)` / `WM_ACTIVATE(WA_INACTIVE)`), firing `OverlayStack`'s existing light-dismiss path (`OVERLAY_DEACTIVATE` -> `"overlay-dismiss"` wire event -> Roc sets `menu_open = False`).
  3. Immediately upon menu close (or `ShowWindow(SW_SHOW)` completion), host posts `PostMessageW(tray_owner_hwnd, WM_NULL, 0, 0)` so Windows completes its task-switch state transition and the next right-click opens cleanly on the first click.

---

## 3. `Win.Features.notifications` (Native Windows 11 Toast Notifications)

### 3.1 Registration & Unpackaged Win32 `.exe` AUMID Architecture

Windows 10/11 WinRT `ToastNotificationManager::CreateToastNotifierWithId(aumid)` requires a valid AppUserModelID (AUMID) bound to the running process and registered with the OS shell.

1. **Startup Grant (`Win.Features.notifications({ app_id })`)**:
   - `host/crates/host-policy/src/notifications.rs` validates `app_id` during `roc_engine_register`:
     - Length: 3..=128 ASCII bytes.
     - Structure: 2 to 4 dot-separated non-empty segments (e.g. `"Acme.Ledger"` or `"org.example.notes"`), each segment starting with an ASCII letter and containing only `[A-Za-z0-9_-]`.
     - Rejects whitespace, `/`, `\`, `:`, `..`, control characters, or empty strings—stopping startup with a clear error naming the `native` entry.
2. **Process & Shell Registration Lifecycle**:
   - During `roc_windows_register_notifications` (UI thread, startup pass), the host records the validated `app_id` and installs the `NotificationsVtable`.
   - On first window creation (or first notification send), `NotificationsHost::ensure_aumid()` runs once:
     1. Calls `SetCurrentProcessExplicitAppUserModelID(&wide_aumid)` (`shell32.dll`).
     2. Ensures per-user shell metadata exists at `HKCU\Software\Classes\AppUserModelId\<app_id>`:
        - Sets `DisplayName` (`REG_SZ`) = `app_name()`.
        - If the app has an embedded icon (`APP_ICON`) or configured notification icon, extracts a 64×64 PNG once to `%LOCALAPPDATA%\roc-native-windows\aumid\<sha256_prefix>\icon.png` (rooted, atomic temp-write + rename) and writes `IconUri` (`REG_SZ`) to that path.
        - **Zero elevation required**, zero Start Menu clutter for portable/dev builds, and works natively on Windows 10 2004+ and all Windows 11 builds.
     3. **MSI Installer Integration (`packaging/src/main.rs`)**: When `windows.json` includes `"aumid"` (matching `Win.Features.notifications({ app_id })`), the MSI writes the `MsiShortcutProperty` row setting `System.AppUserModel.ID` on `AppShortcut` and creates/removes `HKCU\Software\Classes\AppUserModelId\<app_id>` cleanly on install/uninstall.
     4. **Explicit Diagnostic on Failure**: If `CreateToastNotifierWithId` still fails (for example on a locked-down policy or legacy Windows 10 build without a Start Menu shortcut), the host returns `Err(AumidNotRegistered)` or `Err(DisabledByPolicy)` / `Err(DisabledByUser)` (inspecting `ToastNotifier::Setting()` -> `NotificationSetting`: `Enabled`, `DisabledForApplication`, `DisabledForUser`, `DisabledByGroupPolicy`, `DisabledByManifest`).

### 3.2 Safe XML Construction in Rust (Zero XML Injection)

Toast XML is built exclusively in pure Rust (`host/crates/host-desktop/src/toast_xml.rs`)—never by string-concatenating raw Roc strings into XML templates:

- **Strict Validation & Bounds** (checked before XML emission; violations return typed `Err(InvalidContent(field))`):
  - `title`: non-empty, <= 256 UTF-8 bytes
  - `body`: <= 1024 UTF-8 bytes (supports up to 2 lines/paragraphs)
  - `attribution`: <= 128 UTF-8 bytes
  - `tag`: 0..=64 ASCII chars `[A-Za-z0-9._-]` (WinRT enforces max 64 chars)
  - `group`: 0..=64 ASCII chars `[A-Za-z0-9._-]` (WinRT enforces max 64 chars)
  - `payload`: <= 1024 UTF-8 bytes
  - `actions`: 0..=5 buttons (WinRT hard limit); each `id` 1..=64 ASCII chars `[A-Za-z0-9._-]`, `label` 1..=64 UTF-8 bytes, distinct `id`s within one toast
  - `expiration_sec`: `1..=2_592_000` (1 second to 30 days)
  - Control character rejection: NUL (`\0`) and XML 1.0 illegal controls (`0x00..=0x08`, `0x0B`, `0x0C`, `0x0E..=0x1F`) are stripped or rejected with `InvalidContent`.
- **Complete XML Escaping**: Every text node and attribute value passes through `xml_escape` (`&` -> `&amp;`, `<` -> `&lt;`, `>` -> `&gt;`, `"` -> `&quot;`, `'` -> `&apos;`).
- **Unambiguous Launch Arguments**: `<toast launch="...">` and `<action arguments="...">` encode structured key-value tokens using RFC 3986 percent-encoding (`v=1&tag=<pct>&group=<pct>&action=<pct>&payload=<pct>`) and then XML-escape the resulting attribute string. Decoding parses the exact `v=1` grammar and rejects malformed arguments.
- **Asset Images Only**: `app_logo` and `hero_image` accept only `Win.asset(...)` references resolved via `asset_catalog` + `rooted::read_asset`, copied/resolved to a validated `file:///` URI with percent-encoded path segments—never arbitrary filesystem or remote HTTP URLs.

### 3.3 WinRT Dispatch & Event Routing into Roc

```mermaid
sequenceDiagram
    participant Roc as Roc Page Turn
    participant Effects as Effects Pool (MTA Worker)
    participant WinRT as WinRT ToastNotificationManager
    participant Pump as UI Thread Event Pump

    Roc->>Effects: ServiceAsk(208, ToastRequest)
    Effects->>Effects: Validate + build escaped XML (host-desktop)
    Effects->>WinRT: XmlDocument::LoadXml + CreateToastNotification
    Effects->>WinRT: Attach Activated / Dismissed / Failed handlers
    Effects->>WinRT: ToastNotifier::Show(toast)
    Effects-->>Pump: ServiceAnswer(240, Sent) + wake_pump()
    Pump-->>Roc: Reaction receives Ok({})
    Note over WinRT: User clicks button "Reply"
    WinRT->>Pump: Handler pushes ToastEvent::Activated onto mpsc + wake_pump()
    Pump->>Pump: If Foreground activation: restore & SetForegroundWindow(main_hwnd)
    Pump-->>Roc: Subscription (211) delivers Activated({ tag, group, action, payload })
```

- **Thread Safety**: `ToastNotificationManager` calls run on the background effect pool with `Apartment::ensure_any()` (process-wide MTA kept loaded via `display_preferences::keep_com_loaded()`). `TypedEventHandler` callbacks run on WinRT threadpool threads and **only** push a small `ToastEvent` enum onto the `mpsc::Sender` and call `crate::win32::wake_pump()`. They never touch `APP` or `HWND` directly.
- **History Management**:
  - `Notifications.dismiss({ tag, group })` (kind `209`): calls `ToastNotificationManager::History()?.RemoveGroupedTagWithId(&tag, &group, &aumid)`.
  - `Notifications.dismiss_group(group)` (kind `209`, empty tag): calls `RemoveGroupWithId(&group, &aumid)`.
  - `Notifications.clear_all({})` (kind `210`): calls `ClearWithId(&aumid)`.
  - `Notifications.events({})` (kind `211`, `delivery: Subscription`): delivers `Activated({ tag, group, action : [Body, Button(Str)], payload })` and `Dismissed({ tag, group, reason : [UserCanceled, ApplicationHidden, TimedOut] })`.
  - `Notifications.status({})` (kind `212`): returns `[Enabled, DisabledForApp, DisabledForUser, DisabledByPolicy, Unavailable]`.
- **Cold-Start Clarification**: In 0.4.0, toast activation routes to the running app instance (including when hidden to tray!). If the app was already terminated, clicking an archived toast in Action Center does not launch a COM local server; full COM `INotificationActivationCallback` cold-start activation is deferred cleanly to MSI packaging follow-up so unpackaged portable apps need zero `HKCU\Software\Classes\CLSID` COM server registration.

### 3.4 Hermetic Spec Runner (Virtual Notification Sink)

In `--test` / `ExecutionMode::Scenario`, `NotificationsHost` installs `VirtualNotificationSink` instead of touching WinRT or `HKCU`:

- Every `Notifications.send` runs the **exact same** `host_desktop::toast_xml` validator and XML builder (catching escaping/length/action bugs in CI!), then stores the toast in an in-memory map keyed by `(group, tag)` (with auto-generated synthetic tag when omitted).
- Supports virtual-clock expiration: `(advance-time MS)` expires toasts whose `sent_at_ms + expiration_ms <= now_ms` and emits `Dismissed({ reason: TimedOut })` to active subscriptions.
- Spec directives:
  - `(expect-toast :title "..." :body "..." :tag "..." :group "..." :suppressed false :actions ("Open" "Snooze"))`
  - `(expect-toast-count N)`
  - `(activate-toast "tag")` / `(activate-toast "tag" :group "g" :action "open")`
  - `(dismiss-toast "tag" user-canceled)`
  - `(set-notification-status disabled-by-user)` (tests error handling deterministically)

---

## 4. `Win.Features.print` (Native Windows Printing, Complementing `roc-pdf`)

### 4.1 Role Relative to Pure-Roc `roc-pdf`

`roc-native-windows` intentionally does **not** embed a PDF writer in Rust. Pure-Roc **`roc-pdf`** is the canonical solution for deterministic, cross-platform PDF document generation (exportable via `Files.build!` + `File.download` Save As or `Folder.write_file`).

`Win.Features.print` complements `roc-pdf` by bridging Roc apps to the live Windows Print Spooler and native system Print Dialog (`PrintDlgExW`, which also exposes *Microsoft Print to PDF*, *XPS Document Writer*, and physical/network printers):

| Workflow | Recommended Tooling |
| :--- | :--- |
| Generate archival / downloadable `.pdf` files deterministically | Pure-Roc `roc-pdf` in a `Worker` -> `Files.build!` -> `File.download` (Save As) |
| Print a live `Ui.canvas` chart, map, diagram, or scene subtree to a Windows printer | `Win.Print.scene({ target_ref, doc_name, ... })` |
| Print a multi-page report/invoice directly to a Windows printer | `Win.Print.pages({ doc_name, pages, ... })` (pure-Roc `Ui.Elem` / `Print.Page` list rendered at printer DPI) |
| Hand off a `roc-pdf` file to Save As or print workflow | `File.download` for Save As; or share one pure-Roc document layout module that emits both `roc-pdf` pages and `Win.Print.Page` layouts |

### 4.2 User-Gesture Gating & Print Dialog Pipeline

1. **Always Modal, Never Silent**:
   - Every `Win.Print` request (service kinds `216` and `217`) is routed through `App::queue_dialog(ModalDialog::Print { ... })`, executed on the UI thread outside `APP.borrow_mut()` (identical to `Files.pick_files` and `Save As` in `host/src/window/mod.rs`).
   - `Win.Print` always opens the native Windows `PrintDlgExW` dialog (`comdlg32.dll`) owned by the active window. No API exists to print silently without user confirmation.
   - If `Win.Features.print` is not in `native`, the host returns `Err(NotPermitted)` immediately and `comdlg32.dll` is dead-stripped from the executable.
2. **`PrintDlgExW` Configuration**:
   - `PRINTDLGEXW`:
     - `lStructSize = size_of::<PRINTDLGEXW>() as u32`
     - `hwndOwner = owner_hwnd`
     - `Flags = PD_RETURNDC | PD_USEDEVMODECOPIESANDCOLLATE | PD_NOSELECTION` (plus `PD_NOPAGENUMS` for single-page `Win.Print.scene` prints; for multi-page `Win.Print.pages`, supplies `nMinPage = 1`, `nMaxPage = page_count`, `lpPageRanges` buffer of up to 16 `PRINTPAGERANGE` entries)
     - `nStartPage = START_PAGE_GENERAL`
   - Outcome handling:
     - `dwResultAction == PD_RESULT_CANCEL | PD_RESULT_APPLY` -> free `hDevMode`/`hDevNames` (`GlobalFree`) -> answer `Err(Cancelled)`.
     - `dwResultAction == PD_RESULT_PRINT` and `hDC` non-null -> read effective page ranges & copies, wrap `hDC` in RAII `PrinterDc(HDC)` (calls `DeleteDC` on drop), free `hDevMode`/`hDevNames`.

### 4.3 DPI Scaling, White Paper Compositing & Anti-OOM Banding

Printing a scene at 600–1200 DPI naively in a single bitmap can allocate >500 MiB per page. Proposal 05 solves this deterministically in `host/crates/host-desktop/src/print_layout.rs`:

```mermaid
flowchart LR
    Target["Scene Subtree Snapshot or Paginated Pages (cloned on UI thread)"]
    Metrics["Query Printer HDC via GetDeviceCaps (LOGPIXELSX/Y, HORZRES, VERTRES, PHYSICALOFFSET)"]
    Layout["host-desktop::print_layout (printable DIP rect, margins, ScaleMode, 512px bands)"]
    Worker["Background Print Worker (StartDocW -> StartPage -> vello_cpu + StretchDIBits -> EndPage -> EndDoc)"]
    Cleanup["RAII PrinterDc Drop (AbortDoc on error + DeleteDC)"]

    Target --> Layout
    Metrics --> Layout
    Layout --> Worker --> Cleanup
```

1. **Printer Metrics & Coordinate Mapping**:
   - `dpi_x = GetDeviceCaps(hdc, LOGPIXELSX).max(72)`, `dpi_y = GetDeviceCaps(hdc, LOGPIXELSY).max(72)`.
   - `printable_w_px = GetDeviceCaps(hdc, HORZRES)`, `printable_h_px = GetDeviceCaps(hdc, VERTRES)`.
   - Printable area in DIPs: `avail_w_dip = printable_w_px * 96.0 / dpi_x`, `avail_h_dip = printable_h_px * 96.0 / dpi_y`.
   - User margins (`margins_dip : { top, right, bottom, left }`, default `36` DIP = 0.375 in) are subtracted from `PHYSICALWIDTH`/`PHYSICALHEIGHT` and clamped against hardware unprintable offsets (`PHYSICALOFFSETX`/`Y`).
2. **Quality Tier & Banded `vello_cpu` Rasterization**:
   - `PrintQuality : [Draft, Standard, High]` caps raster DPI to `150`, `300` (default), or `600` DPI (`render_dpi = min(printer_dpi, tier_cap)`).
   - `ScaleMode : [FitToPage, FillPage, ActualSize]` maps the scene's DIP box to the printable rect (preserving aspect ratio for `FitToPage`/`FillPage`).
   - **Horizontal Banding & `SceneHost::paint_to_dc` Reuse**: Building directly on `host/src/scene/compositor.rs::Compositor::paint_to_dc`, `SceneHost::paint_to_dc` is generalized into a banded printer-DC helper (`paint_scene_to_printer_dc`) that renders each page in horizontal strips of `BAND_HEIGHT_PX = 512` at `render_dpi` (peak scratch memory <= 16 MiB even at 600 DPI on A3 paper!).
   - Each band is rendered via `vello_cpu` with a vertical translation offset (`Affine::translate((0.0, -band_y_dip))`), composited via Porter-Duff `src_over` onto opaque white (`#FFFFFF`) paper background (preventing black halos from premultiplied transparency on GDI printer drivers!), converted to top-down 32bpp BGRA (`BI_RGB`, negative `biHeight`), and transferred to the printer `HDC` via `StretchDIBits` into the corresponding physical device band rect.
3. **Off-UI-Thread Spooling & Cancellation**:
   - On the UI thread right after `PrintDlgExW` returns `PD_RESULT_PRINT`:
     - For `Win.Print.scene`: clone the target `host_scene::Scene` subtree (forcing `LightPaper` print-safe tokens unless `theme: PreserveScreenTheme` is selected!) and its font data references (`Arc`).
     - For `Win.Print.pages`: build offscreen `host_scene::Scene` instances (max `MAX_PRINT_PAGES = 256`) from the page payloads.
   - Transfer `PrinterDc` + scene snapshots to the effect pool worker thread. `StartDocW` / `StartPage` / `EndPage` / `EndDoc` execute off the UI thread so the window stays responsive and paints normally during spooling.
   - If the ask is cancelled (`Stop::cancel`), the worker checks `stop.load(Acquire)` between bands/pages, calls `AbortDoc(hdc)`, and returns `Aborted`.
4. **Structured Error Tags (Zero `Str` Errors)**:
   - `PrintError : [NotPermitted, Cancelled, PrinterUnavailable, InvalidTarget, PageRangeInvalid, SpoolFailed(U32), Aborted, TooManyPages({ limit : U32 }), Refused]`
   - `SpoolFailed(u32)` carries `GetLastError()` as a numeric `U32` diagnostic code only.

### 4.4 Hermetic Testing & Memory-DC Verification

- **Pure Crate Tests (`host-desktop::print_layout`)**: Property tests verifying margin clamping, aspect ratio under `FitToPage`/`FillPage`/`ActualSize`, non-overlapping band coverage spanning exact `[0, page_h_px)`, and page range parsing (`"1-3, 5"`).
- **Native Windows Unit Tests (`host/src/print.rs`)**: Create a real GDI memory DC (`CreateCompatibleDC(null_mut())` + `CreateDIBSection` simulating 300 DPI printable dimensions) and drive `render_scene_to_dc` end-to-end, asserting exact pixel colors on white paper background and zero GDI handle leaks (`GetGuiResources(GR_GDIOBJECTS)` delta == 0).
- **Spec Runner (`--test` mode)**: Never opens `PrintDlgExW`. Spec directives:
  - `(stub-print :action print :dpi 300 :width-dip 816 :height-dip 1056 :pages "1-2")` / `(stub-print :action cancel)` / `(stub-print :action fail :error printer-unavailable)`
  - `(expect-printed :doc-name "Quarterly Report" :page-count 2)`
  - `(expect-print-pixel 1 120 80 "#2266CC" 8)` (checks deterministic offscreen `vello_cpu` raster of printed page 1!)

---

## 5. `Win.Features.single_instance` + `Boot.url` & `Boot.launch_files`

### 5.1 Launch Declarations & Provenance Security (`Boot.url` & `Boot.launch_files`)

Opening an app via a custom protocol URI (`myapp://invoice/42`) or Explorer "Open With" (`myapp.exe "C:\Users\alice\report.csv"`) happens **both** on cold start (`Boot`) and on warm start (forwarded to the running primary instance via `Win.Features.single_instance`). Both paths share one single source of truth in `Boot.ProgramProps`:

```roc
ProgramProps := {
	storage_keys : List(Str) ?? [],
	max_inflight : U64 ?? 32,
	media : List(Str) ?? [],
	zone_days : U16 ?? 366,
	session_keys : List(Str) ?? [],
	env_vars : List(Str) ?? [],
	url_schemes : List(Str) ?? [],
	launch_files : [IgnoreLaunchFiles, AcceptLaunchFiles] ?? IgnoreLaunchFiles,
}
```

1. **Custom Protocol URI Allowlist (`url_schemes` -> `Boot.url`)**:
   - Validated in `Boot.url_scheme_catalogue` (Roc) and `wire::Declarations::decode` (Rust, Declaration Section `16`):
     - Max 16 distinct lowercase ASCII schemes, 2..=32 bytes, matching `^[a-z][a-z0-9+.-]*$`.
     - Forbidden built-in / dangerous schemes: `http`, `https`, `file`, `ftp`, `ws`, `wss`, `data`, `javascript`, `vbscript`, `mailto`, `tel`, `ms-settings`, `ms-windows-store`, `shell`, `cmd`, `powershell`.
   - At launch, `host_desktop::launch::classify_args` inspects `std::env::args_os().skip(1)`:
     - An argument matching `<scheme>://...` (or `<scheme>:...` for opaque URIs) whose ASCII-lowercased scheme is in `declarations.url_schemes`, is valid UTF-8, has length `<= 4096` bytes, and contains no NUL or ASCII control characters (`< 0x20`) becomes `Boot.Facts.url` (Boot Section `1`, replacing the hardcoded `"/"`).
     - If no allowlisted URI is present, `Boot.Facts.url` defaults to `"/"`.
2. **Explorer "Open With" / File-Association Launch (`launch_files` -> `Boot.launch_files`)**:
   - Requires **both** `ProgramProps.launch_files: AcceptLaunchFiles` **and** `Win.Features.files` in `native`. If either is absent, positional file arguments are ignored and `Boot.launch_files` is `[]`.
   - For each non-flag (`!arg.starts_with('-')`), non-URI positional argument (up to `MAX_LAUNCH_FILES = 64`; extras increment `launch_files_refused`):
     1. Host opens the path with `Entry::open_picked(&path)` (`host/src/effects/files.rs`: read-only `OpenOptions::new().read(true).custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)`).
     2. Rejects symlinks, junctions, reparse points (`FILE_ATTRIBUTE_REPARSE_POINT`), directories, UNC/device names that fail `is_disk_file` (`FILE_TYPE_DISK`), and inaccessible paths (incrementing `launch_files_refused` rather than crashing startup).
     3. Mints an immutable, read-only `Engine.File` handle in `host-handles` (`Kind(1)`).
   - **Provenance Guarantee**: Roc code **never** sees raw `argv` strings and never gains ambient filesystem read access. It receives only the host-minted `Engine.File` handles for the exact regular files Windows Explorer passed at launch.

### 5.2 Passing Minted Handles Across `roc_engine_init` Without Modifying `roc-signals` 0.9.0

In 0.3.0, `roc_engine_init` takes only `List(U8)` because `ProgramCore.roc` calls `EngineHost.program_raw` eagerly with a closure `|bytes| view(boot_facts(props, bytes))`. To deliver `Boot.launch_files : List(Engine.File)` cleanly while keeping `roc-signals` 0.9.0 unmodified:

1. `platform/main.roc` updates `init_for_host!` to accept staged host handles alongside boot bytes:
   ```roc
   init_for_host! : List(U8), List(Box(U64)) => Step
   init_for_host! = |boot, launch_handles| {
       (state, cmds, work) = ProgramCore.init_with_handles(main, boot, launch_handles)
       { cmds, state: Box.box(state), work }
   }
   ```
2. `platform/ProgramCore.roc` stores a `make_shared : List(EngineHost.HostHandle) -> Shared.Program(st)` builder on `Program(st)`:
   - `keys_for_host`, `version_for_host`, `event_for_host`, and `files_for_host` invoke `make_shared([])` (they never execute the `init` callback).
   - `init_with_handles(main, boot, raw_handles)` converts `handles = raw_handles.map(EngineHost.handle_from_box)`, calls `EngineHost.driver(make_shared(handles)).init(boot)`, and inside `boot_facts(props, bytes, handles)` decodes **Boot Section `16` (`launch-files`)** (`count:u32 refused:u32 (size:u64 name:str mime:str)*count`) via `FileInternal.decode_received(body, handles)` into:
     - `Boot.Facts.launch_files : List(Engine.File) ?? []`
     - `Boot.Facts.launch_files_refused : U64 ?? 0`
3. In runtime `Engine.environment({})` snapshots, Boot Section `16` always encodes `count = 0, refused = 0` with `handles = []`.
4. Dropping the last reference to any `Engine.File` from `Boot.launch_files` naturally triggers `roc_dealloc -> handles::drop_box -> reaper`, verified by `exit_report` in every spec run (zero handle leaks).

### 5.3 Single-Instance Mutex & `WM_COPYDATA` Activation Forwarder

```mermaid
sequenceDiagram
    participant OS as Windows Shell / Explorer
    participant P2 as Secondary Process
    participant Mutex as Local\roc-nw-si-<hash>
    participant IPC as Primary IPC HWND (HWND_MESSAGE)
    participant P1 as Primary Process (Roc UI)

    OS->>P2: Launch myapp.exe "myapp://doc/9" "C:\Users\alice\a.txt"
    P2->>P2: roc_engine_register + Declarations::decode
    P2->>Mutex: CreateMutexExW(Local\...)
    Mutex-->>P2: ERROR_ALREADY_EXISTS
    P2->>IPC: FindWindowExW(HWND_MESSAGE, "RocSingleInstance_<hash>")
    P2->>P1: AllowSetForegroundWindow(primary_pid)
    P2->>IPC: SendMessageTimeoutW(WM_COPYDATA, sender_hwnd, framed_payload, 3000ms)
    IPC->>IPC: Verify EqualSid(sender_token, self_token)
    IPC->>IPC: Validate URL scheme + mint read-only Engine.File handles
    IPC-->>P2: LRESULT(1) (accepted)
    P2->>OS: Exit(0) (no window created, no Roc mount)
    IPC->>P1: Restore/focus main window + deliver LaunchActivation event
```

1. **Startup Ordering (`host/src/window/mod.rs`)**:
   - In non-scenario runs (`ExecutionMode::Shipping | ExecutionMode::Development`), `run()` executes `crate::grants::startup(Engine::register)?` and `Declarations::decode(&Engine::declarations()?)?` **before** `create_window(&title)` and **before** `App::start()`.
   - If `Win.Features.single_instance({ app_id })` was registered, `single_instance::try_acquire_or_forward(app_id, &declarations)` runs immediately:
     - **Mutex Name**: `Local\roc-nw-si-<sha256_hex_32("roc-native-windows:si:v1:" + app_id)>`. `Local\` restricts coordination to the current interactive Windows session (preventing cross-user DoS/squatting in Terminal Services).
     - **Primary (`GetLastError() != ERROR_ALREADY_EXISTS`)**: Creates the message-only IPC window (`HWND_MESSAGE`, class `RocSingleInstance_<sha256_hex_32>`) and hands `(OwnedMutex, OwnedWindow)` into `App`.
     - **Secondary (`GetLastError() == ERROR_ALREADY_EXISTS`)**:
       1. Classifies `std::env::args_os().skip(1)` into `{ url, paths }` (capped at 64 paths, encoded wire frame `<= 65_536` bytes).
       2. Resolves primary IPC window via `FindWindowExW(HWND_MESSAGE, null_mut(), ipc_class, null_mut())` with bounded retry (10 × 20 ms = 200 ms) to bridge the race between primary's mutex creation and IPC window creation.
       3. Queries `primary_pid` via `GetWindowThreadProcessId` and calls `AllowSetForegroundWindow(primary_pid)` so the primary can legitimately claim foreground focus.
       4. Creates a temporary `HWND_MESSAGE` sender window (`wparam`) so the primary can verify sender identity.
       5. Sends `COPYDATASTRUCT { dwData: 0x524F_4331, cbData, lpData }` via `SendMessageTimeoutW(..., SMTO_ABORTIFHUNG | SMTO_BLOCK, 3000, ...)`.
       6. Exits cleanly with status `0`. (If primary hung past 3000 ms or vanished, logs to stderr and exits with status `0` unless `CreateMutexExW` now succeeds on one re-check.)
2. **Primary `WM_COPYDATA` Verification & Delivery**:
   - Rejects any message where `dwData != 0x524F_4331` or `cbData > 65_536` or `wparam == 0`.
   - **Same-User SID Verification**: Calls `GetWindowThreadProcessId(wparam as HWND, &mut pid)` -> `OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid)` -> `OpenProcessToken(proc, TOKEN_QUERY)` -> `GetTokenInformation(TokenUser)` -> `EqualSid(sender_sid, current_user_sid)`. Rejects non-matching SIDs with `LRESULT(0)`.
   - Validates `url` against `declarations.url_schemes` (unlisted schemes are dropped to `NoUrl`).
   - If `declarations.accept_launch_files && grants.has(Feature::Files)`, opens each path via `Entry::open_picked` and mints read-only `Engine.File` handles in the primary process.
   - Restores and focuses the primary window (`if IsIconic(hwnd) != 0 { ShowWindow(hwnd, SW_RESTORE) }`; `SetForegroundWindow(hwnd)`). If hidden-to-tray, leaves visibility under Roc's control (Roc receives `LaunchActivation` and sets `visibility = Visible`).
   - Delivers `LaunchActivation { url : [NoUrl, Url(Str)], files : List(Engine.File), refused : U64 }` through `Win.SingleInstance.activations({})` (service kind `224`, `delivery: Subscription`, answer tag `256` with staged `FileHandles`).

### 5.4 Hermetic Spec Runner Directives

Specs never create OS mutexes or spawn second processes:

- **Setup directives** (applied before `init_for_host!`):
  - `(launch-url "myapp://notes/42")` — seeds `Boot.Facts.url` (subject to `ProgramProps.url_schemes`; disallowed schemes remain `"/"` and log a spec diagnostic if unexpected).
  - `(launch-file "tests/fixtures/sample.txt")` — repeatable in `setup`; opens the fixture via `Entry::open_picked` and populates `Boot.Facts.launch_files` (subject to `ProgramProps.launch_files: AcceptLaunchFiles` and `Win.Features.files`).
- **Runtime step directive**:
  - `(second-instance :url "myapp://notes/99" :files ("tests/fixtures/a.txt" "tests/fixtures/b.txt"))` — executes the primary's exact validation, handle-minting, and `LaunchActivation` subscription delivery path hermetically.

---

## 6. Full Window Placement Persistence Event (`window-placement`)

### 6.1 Closing the Persistence Loop with 0.3.0's `WindowStartup`

`roc-native-windows` 0.3.0 already implements `WindowStartup` (`position`, `size`, `state`) and clamps startup bounds against `MonitorFromPoint(..., MONITOR_DEFAULTTONEAREST)`'s work area (`host/src/surfaces.rs` lines 581–653). Proposal 05 adds the complementary readback event on `Ui.window` so apps can persist and restore window geometry cleanly in `Engine.storage_set(Local, ...)` or `Files`.

```roc
WindowMode : [Normal, Maximized, Minimized, Fullscreen]

WindowPlacement : {
	x : I32,       # Normal outer left in virtual-screen physical pixels (matches WindowStartup.At)
	y : I32,       # Normal outer top in virtual-screen physical pixels (matches WindowStartup.At)
	width : U32,   # Normal client width in DIPs, 1..=16384 (matches WindowStartup.Size)
	height : U32,  # Normal client height in DIPs, 1..=16384 (matches WindowStartup.Size)
	mode : WindowMode,
	dpi : U32,     # Effective monitor DPI (96, 120, 144, 192, ...)
}
```

Added to `Ui.WindowProps(ctx)`:
```roc
on_placement_change : [IgnorePlacement, Handle(HandlerOf(ctx, WindowPlacement))] ?? IgnorePlacement
```

### 6.2 `GetWindowPlacement` Geometry Extraction & Mixed-DPI Accuracy

1. **Why `GetWindowPlacement` instead of `GetWindowRect`**:
   - When a window is maximized or minimized, `GetWindowRect` reports monitor-full bounds or `(-32000, -32000)`. `GetWindowPlacement(hwnd, &mut wp)` always preserves `wp.rcNormalPosition` (the restored normal rectangle) alongside `wp.showCmd`.
2. **Workspace-to-Virtual-Screen Coordinate Normalization**:
   - Win32's `WINDOWPLACEMENT.rcNormalPosition` is expressed in **workspace coordinates** (relative to the monitor's `rcWork` origin, shifted when a taskbar is docked on the top or left edge), whereas `WindowStartup.At({ x, y })` and `SetWindowPos` use **virtual-screen coordinates**.
   - Host normalizes `rcNormalPosition` to virtual-screen coordinates:
     - When `mode == Normal`: read `(x, y)` directly from `GetWindowRect` and `(client_w_px, client_h_px)` from `GetClientRect`, converting to DIPs via `round(px * 96 / dpi)` clamped to `1..=16384`. Cache this exact normal placement on `Mounted`.
     - When `mode` transitions to `Maximized`, `Minimized`, or `Fullscreen`: reuse the cached normal `(x, y, width, height)` if available; otherwise convert `wp.rcNormalPosition` by adding `(info.rcWork.left - info.rcMonitor.left, info.rcWork.top - info.rcMonitor.top)` and subtracting the non-client frame delta from `AdjustWindowRectExForDpi` at the monitor's DPI.
3. **Mixed-DPI `place_startup` Refinement**:
   - In `host/src/surfaces.rs::place_startup`, when `StartupPosition::At(x, y)` is provided alongside `StartupSize`, resolve `monitor = MonitorFromPoint(POINT { x, y }, MONITOR_DEFAULTTONEAREST)` first and query that target monitor's effective DPI (`GetDpiForMonitor` via dynamic `shcore.dll` lookup, falling back to `GetDpiForWindow`) before computing `size_client`. This ensures restoring a window onto a 150% secondary monitor from a 100% primary monitor produces the exact saved DIP client size on the first frame.

### 6.3 Debouncing & `PlacementTracker` State Machine

Live window drags fire dozens of `WM_MOVE` / `WM_SIZE` messages per second. Pure Rust `host_desktop::placement::PlacementTracker` ensures zero Roc churn during interactive resizing:

- **Constants**: `DEBOUNCE_MS = 250`, Win32 timer ID `PLACEMENT_DEBOUNCE_TIMER = 0x504C_4143`.
- **Transitions**:
  - `startup_settled`: suppressed during `place_startup` and initial `ShowWindow`; seeded with the initial settled `WindowPlacement` so opening a window does not emit a redundant change event.
  - `WM_ENTERSIZEMOVE`: sets `dragging = true` (cancels any active debounce timer; zero emissions while dragging).
  - `WM_MOVE` / `WM_SIZE` / `WM_DPICHANGED`: updates `latest`; if `!dragging`, schedules/resets the 250 ms timer.
  - `WM_EXITSIZEMOVE`: sets `dragging = false`, samples final placement, and schedules a short 100 ms coalesce timer (or emits immediately if changed).
  - `WM_CLOSE` (before delivering `close-request` or shutting down): if `latest != last_emitted`, flushes one synchronous `"window-placement"` turn before close so a resize immediately followed by clicking `×` is never lost.
  - Equality guard: if `latest == last_emitted`, emits nothing.
- **Wire Codec**:
  - Listener name: `"window-placement"`, listener kind `1` (UTF-8 text), formatted as `"<x>,<y>,<width>,<height>,<mode>,<dpi>"` (e.g. `"-1200,80,1024,720,maximized,144"`).
  - Decoded in `platform/Ui.roc` via `decode_window_placement : Str -> Try(Ui.WindowPlacement, [InvalidPlacementPayload])` (with `expect` unit tests covering negative multi-monitor coordinates, all four modes, and malformed payloads).
- **Spec Runner Directives**:
  - `(move-window X Y)`, `(resize-window WIDTH HEIGHT)`, `(set-window-mode normal|maximized|minimized|fullscreen)` drive `PlacementTracker` on the spec's virtual clock (`(advance-time 300)` fires the debounce timer deterministically).

---

## 7. Complete Roc Signatures, `roc glue` ABI, Security, Testing & Phased Plan

### 7.1 `docs/allocations.adoc` Number Allocations

All numbers are taken strictly from unassigned ranges in `docs/allocations.adoc`:

| Table | Allocation | Notes |
| :--- | :--- | :--- |
| **Feature numbers** (`host_policy::Feature`, unassigned 44–255) | `tray = 44`, `notifications = 45`, `print = 46`, `single_instance = 47` | One `roc_windows_register_<name>` symbol each |
| **Service kinds** (unassigned 208+) | `208` toast send, `209` toast dismiss, `210` toast clear all, `211` toast events subscription, `212` toast status<br/>`216` print scene ref, `217` print paginated pages<br/>`224` single-instance activations subscription<br/>`232` tray quit (guard-aware), `233` tray force quit | `234–239` reserved for future tray/window commands |
| **Service answer tags** (unassigned 240+) | `240` toast ok, `241` toast error, `242` toast activated, `243` toast dismissed, `244` toast status<br/>`248` print completed, `249` print error<br/>`256` single-instance activation (carries optional URL + staged `FileHandles`) | Non-overlapping across all subsystems |
| **Boot / Declaration sections** (unassigned 16–255) | Section `16`: Declaration (`url_schemes` list + `accept_launch_files` flag byte) & Boot (`launch-files`: `count:u32 refused:u32 (size:u64 name:str mime:str)*count`) | Boot Section `1` (`location`) reused for allowlisted `Boot.url` |
| **Win32 `WM_APP` IDs** (existing: +1, +6, +7, +8, +11, +13, +14, +50, +120, +121) | `TRAY_CALLBACK = WM_APP + 15`, `TRAY_MENU_DISMISS_SYNC = WM_APP + 16`, `SINGLE_INSTANCE_WAKE = WM_APP + 17` | Verified distinct by `host_messages_are_distinct` |
| **Win32 Timer IDs** | `PLACEMENT_DEBOUNCE_TIMER = 0x504C_4143` (`"PLAC"`) | Distinct from `PUMP = 1`, `SCENE_ANIM_TIMER = 0x5343_4E45`, `OVERLAY_TOOLTIP_TIMER_ID = 0x4F56_4C54` |

### 7.2 Complete Roc Public API Signatures

#### `platform/FeatureHost.roc` (platform-private additions)

```roc
	tray! : () => U8

	## Encoded AUMID: `ServiceWire.put_str([], app_id)`.
	notifications! : List(U8) => U8

	print! : () => U8

	## Encoded app identity: `ServiceWire.put_str([], app_id)`.
	single_instance! : List(U8) => U8
```

#### `platform/Features.roc` (public additions)

```roc
	## Enable the Windows notification area (system tray) icon and tray menu.
	tray : Registration
	tray = FeatureHost.registration(FeatureHost.tray!)

	## Enable native Windows 11 toast notifications under the declared
	## AppUserModelID (`app_id`, 2 to 4 dot-separated ASCII segments such as
	## `"Acme.Notebook"`). The host checks `app_id` at startup.
	notifications : { app_id : Str } -> Registration
	notifications = |{ app_id }| {
		grant = ServiceWire.put_str([], app_id)
		FeatureHost.registration(|| FeatureHost.notifications!(grant))
	}

	## Enable user-confirmed native Windows printing via `PrintDlgExW`.
	print : Registration
	print = FeatureHost.registration(FeatureHost.print!)

	## Enforce a single running instance per user session for `app_id` and
	## forward subsequent launches (custom protocol URIs and Explorer-opened
	## files) to the primary instance.
	single_instance : { app_id : Str } -> Registration
	single_instance = |{ app_id }| {
		grant = ServiceWire.put_str([], app_id)
		FeatureHost.registration(|| FeatureHost.single_instance!(grant))
	}
```

#### `platform/Tray.roc` (exposed & re-exported as `Win.Tray`)

```roc
Tray := [].{
	IconSource : [AppIcon, Asset(Str)]

	Event : [Click, DoubleClick, MiddleClick, ContextMenu]

	MenuProps(ctx) := {
		open : Engine.Signal(ctx, Bool),
		on_dismiss : Engine.HandlerOf(ctx, {}),
		label : Engine.Signal(ctx, Str) ?? Engine.const("Tray menu"),
		items : List(FluentOverlays.MenuItem(ctx)),
	}

	Props(ctx) := {
		key : Str ?? "main",
		icon : Engine.Signal(ctx, IconSource) ?? Engine.const(AppIcon),
		tooltip : Engine.Signal(ctx, Str),
		on_event : Engine.HandlerOf(ctx, Event),
		menu : [NoMenu, Menu(MenuProps(ctx))] ?? NoMenu,
	}

	## Request clean application exit (honoring active `Engine.guard_leave`
	## guards by restoring the window and sending `close-request`).
	quit : {} -> Engine.Command

	## Exit immediately after the app has confirmed any unsaved changes.
	force_quit : {} -> Engine.Command
}
```

#### `platform/Notifications.roc` (exposed & re-exported as `Win.Notifications`)

```roc
Notifications := [].{
	Scenario : [DefaultScenario, Reminder, Alarm, IncomingCall]
	Sound : [DefaultSound, Silent]
	ActivationKind : [Foreground, Background]
	Expiration : [DefaultExpiration, AfterSeconds(U32)]

	Action := {
		id : Str,
		label : Str,
		activation : ActivationKind ?? Foreground,
	}

	ToastProps := {
		title : Str,
		body : Str ?? "",
		attribution : Str ?? "",
		tag : Str ?? "",
		group : Str ?? "",
		payload : Str ?? "",
		scenario : Scenario ?? DefaultScenario,
		sound : Sound ?? DefaultSound,
		suppress_popup : Bool ?? Bool.False,
		expiration : Expiration ?? DefaultExpiration,
		app_logo : [NoImage, Asset(Str)] ?? NoImage,
		hero_image : [NoImage, Asset(Str)] ?? NoImage,
		actions : List(Action) ?? [],
	}

	InvalidField : [Title, Body, Attribution, Tag, Group, Payload, ActionId, ActionLabel, TooManyActions, DuplicateActionId, ExpirationOutOfRange, AssetRef]

	SendError : [
		NotPermitted,
		AumidNotRegistered,
		DisabledForApp,
		DisabledForUser,
		DisabledByPolicy,
		InvalidContent(InvalidField),
		TooManyPending,
		Unavailable,
		Refused,
	]

	DismissError : [NotPermitted, InvalidTag, InvalidGroup, Unavailable, Refused]

	Status : [Enabled, DisabledForApp, DisabledForUser, DisabledByPolicy, Unavailable]

	DismissReason : [UserCanceled, ApplicationHidden, TimedOut]

	Event : [
		Activated({ tag : Str, group : Str, action : [Body, Button(Str)], payload : Str }),
		Dismissed({ tag : Str, group : Str, reason : DismissReason }),
	]

	send : ToastProps -> Engine.Ask({}, SendError)
	dismiss : { tag : Str, group : Str } -> Engine.Ask({}, DismissError)
	dismiss_group : Str -> Engine.Ask({}, DismissError)
	clear_all : {} -> Engine.Ask({}, [NotPermitted, Unavailable, Refused])
	status : {} -> Engine.Ask(Status, [NotPermitted, Refused])
	events : {} -> Engine.Ask(Event, [NotPermitted, Refused])
}
```

#### `platform/Print.roc` (exposed & re-exported as `Win.Print`)

```roc
Print := [].{
	Orientation : [Portrait, Landscape]
	Quality : [Draft, Standard, High]
	ScaleMode : [FitToPage, FillPage, ActualSize]
	ThemeMode : [LightPaper, PreserveScreenTheme]

	Margins := { top : U32 ?? 36, right : U32 ?? 36, bottom : U32 ?? 36, left : U32 ?? 36 }

	ScenePrintProps := {
		target_ref : Str,
		doc_name : Str,
		orientation : Orientation ?? Portrait,
		scale : ScaleMode ?? FitToPage,
		quality : Quality ?? Standard,
		margins : Margins ?? {},
		theme : ThemeMode ?? LightPaper,
	}

	PageContent : [
		RasterRgba({ width : U32, height : U32, rgba : List(U8) }),
		SceneRef(Str),
	]

	PagesPrintProps := {
		doc_name : Str,
		pages : List(PageContent),
		orientation : Orientation ?? Portrait,
		scale : ScaleMode ?? FitToPage,
		quality : Quality ?? Standard,
		margins : Margins ?? {},
		theme : ThemeMode ?? LightPaper,
	}

	PrintSummary : { pages_printed : U32, copies : U32 }

	PrintError : [
		NotPermitted,
		Cancelled,
		PrinterUnavailable,
		InvalidTarget,
		PageRangeInvalid,
		SpoolFailed(U32),
		Aborted,
		TooManyPages({ limit : U32 }),
		Refused,
	]

	## Open the native Windows Print dialog and print the mounted element
	## named by `target_ref` (e.g. a `Ui.canvas` or report container).
	scene : ScenePrintProps -> Engine.Ask(PrintSummary, PrintError)

	## Open the native Windows Print dialog and print a paginated sequence of
	## pages (up to 256 pages).
	pages : PagesPrintProps -> Engine.Ask(PrintSummary, PrintError)
}
```

#### `platform/SingleInstance.roc` (exposed & re-exported as `Win.SingleInstance`)

```roc
SingleInstance := [].{
	LaunchActivation : {
		url : [NoUrl, Url(Str)],
		files : List(Engine.File),
		refused : U64,
	}

	## Subscribe to activations forwarded from subsequent launches of this app.
	activations : {} -> Engine.Ask(LaunchActivation, [NotPermitted, Refused])
}
```

#### `platform/Boot.roc` & `platform/Ui.roc` Additions

```roc
# platform/Boot.roc (additions to Facts & ProgramProps)
Facts := {
	url : Str ?? "/",
	launch_files : List(FileInternal.File) ?? [],
	launch_files_refused : U64 ?? 0,
	# ... all existing 0.3.0 fields unchanged ...
}

ProgramProps := {
	storage_keys : List(Str) ?? [],
	max_inflight : U64 ?? 32,
	media : List(Str) ?? [],
	zone_days : U16 ?? 366,
	session_keys : List(Str) ?? [],
	env_vars : List(Str) ?? [],
	url_schemes : List(Str) ?? [],
	launch_files : [IgnoreLaunchFiles, AcceptLaunchFiles] ?? IgnoreLaunchFiles,
}

# platform/Ui.roc (additions to WindowProps)
WindowVisibility : [Visible, Hidden, Minimized]
WindowMode : [Normal, Maximized, Minimized, Fullscreen]
WindowPlacement : { x : I32, y : I32, width : U32, height : U32, mode : WindowMode, dpi : U32 }

WindowProps(ctx) := {
	# ... existing appearance, status_bar, taskbar_progress, title, close, startup ...
	visibility : Signal(ctx, WindowVisibility) ?? Engine.const(Visible),
	on_minimize : [UseDefaultMinimize, Handle(HandlerOf(ctx, {}))] ?? UseDefaultMinimize,
	on_placement_change : [IgnorePlacement, Handle(HandlerOf(ctx, WindowPlacement))] ?? IgnorePlacement,
	tray : [NoTray, Tray(Tray.Props(ctx))] ?? NoTray,
}
```

#### `platform/Win.roc` & `platform/main.roc` Exports

- `platform/main.roc` `exposes` adds: `Notifications`, `Print`, `SingleInstance`, `Tray`.
- `platform/Win.roc` re-exports: `Notifications : Notifications`, `Print : Print`, `SingleInstance : SingleInstance`, `Tray : Tray`.

### 7.3 `roc glue` ABI Definitions (`host/src/roc_platform_abi.rs`)

Updating `platform/main.roc` and regenerating `host/src/roc_platform_abi.rs` via `scripts/check_glue.roc --update` produces the exact natural C ABI symbols:

```rust
// Hosted symbols (implemented by Rust host modules):
unsafe extern "C" {
    /// Hosted symbol for FeatureHost.tray!
    /// Roc signature: {} => U8
    pub fn roc_windows_register_tray() -> u8;

    /// Hosted symbol for FeatureHost.notifications!
    /// Roc signature: List(U8) => U8
    /// Owned argument: release once via `arg0.release_bytes()` before returning.
    pub fn roc_windows_register_notifications(arg0: RocListWith<u8, false>) -> u8;

    /// Hosted symbol for FeatureHost.print!
    /// Roc signature: {} => U8
    pub fn roc_windows_register_print() -> u8;

    /// Hosted symbol for FeatureHost.single_instance!
    /// Roc signature: List(U8) => U8
    /// Owned argument: release once via `arg0.release_bytes()` before returning.
    pub fn roc_windows_register_single_instance(arg0: RocListWith<u8, false>) -> u8;
}

// Provided symbol change (exported by Roc app):
unsafe extern "C" {
    /// Entrypoint: init_for_host!
    /// Roc signature: List(U8), List(Box(U64)) => Step
    pub fn roc_engine_init(
        arg0: RocListWith<u8, false>,
        arg1: RocList<*mut u64>,
    ) -> AnonStructF29a1b847614096c;
}
```

**Refcount ownership invariant:** Every `roc_windows_register_*` function accepting `RocListWith<u8, false>` copies its grant bytes into `host_policy::grants::Grant` and releases `arg0` via `unsafe { arg0.release_bytes() }` on every return path (including `WrongContext` and `BadGrant`), matching `roc_windows_register_http` and `roc_windows_register_tcp`.

### 7.4 Security Threat Model & Mitigations

| Threat | Vector | Mitigation |
| :--- | :--- | :--- |
| **Toast XML injection** | Untrusted data containing `</text><actions>...` or NUL/control chars in toast fields | Pure-Rust `host-desktop::toast_xml` escapes all 5 XML entities, strips/rejects illegal XML 1.0 controls, enforces WinRT length caps, and percent-encodes `launch`/`arguments` payloads |
| **Arbitrary file read from `argv`** | Malicious shortcut / symlink / junction / `\\.\` device path passed on command line | `ProgramProps.launch_files` defaults to `IgnoreLaunchFiles`; when enabled + `Win.Features.files` registered, host opens each arg with `FILE_FLAG_OPEN_REPARSE_POINT`, verifies `FILE_TYPE_DISK` + non-directory, and mints read-only `Engine.File` handles; Roc never sees raw `argv` |
| **URI scheme spoofing / injection** | Arbitrary flags or `file://` / `javascript:` passed on command line | `ProgramProps.url_schemes` explicit allowlist forbids built-in OS/web schemes; length capped at 4096 bytes; control chars rejected |
| **Cross-user `WM_COPYDATA` spoofing** | Another user/session or lower-IL process sends fake activation to primary IPC window | `Local\` mutex isolates sessions; Windows UIPI blocks lower-IL messages by default; primary verifies sender PID `TokenUser` SID via `EqualSid` before accepting |
| **Silent print / paper spam** | Malicious dependency invoking `Win.Print` in a loop | `Win.Print` requires `Win.Features.print` AND always opens modal `PrintDlgExW` requiring explicit user click on Print |
| **High-DPI print OOM** | 1200 DPI full-page raster allocation (>500 MiB) | `PrintQuality` caps raster DPI (150/300/600) and horizontal 512 px banding bounds scratch RAM to <= 16 MiB |
| **Stuck tray menu / ghost tray icon** | Clicking outside tray menu fails to dismiss; process exit leaves orphan icon | `SetForegroundWindow(tray_owner_hwnd)` before show + `PostMessageW(WM_NULL)` (KB135788); `Drop for TrayHost` always calls `Shell_NotifyIconW(NIM_DELETE)` |
| **Binary bloat / hidden DLL imports** | Unused desktop features leaking into `starter.exe` | Function-pointer vtable registration + D11 `check_linked_features!` PE import & symbol gate in `scripts/build.roc` |

### 7.5 Testing & CI Verification Plan

1. **Pure Workspace Crate Tests (`cargo test --workspace`, all OSes)**:
   - `host-policy`: unit + `proptest` tests for AUMID validation, `single_instance` app ID validation, duplicate registration refusal, and sealed table enforcement.
   - `host-desktop`:
     - `tray_replay`: Explorer restart replay, tooltip UTF-16 surrogate-boundary truncation, deterministic GUIDv5 stability.
     - `toast_xml`: `proptest` fuzzing arbitrary Unicode/XML metacharacters asserting well-formed XML output, exact round-trip argument decoding, and every `InvalidField` bound.
     - `print_layout`: `proptest` verifying margin clamping, aspect-preserving `FitToPage`/`FillPage`/`ActualSize`, non-overlapping band coverage, and page range parsing.
     - `launch`: argv classification, scheme allowlist filtering, forbidden scheme rejection, `WM_COPYDATA` framing round-trip and oversized frame rejection.
     - `placement`: `PlacementTracker` debounce timing, drag suppression (`WM_ENTERSIZEMOVE`/`WM_EXITSIZEMOVE`), close flush, and workspace-to-screen conversion.
2. **Native Windows Host Unit Tests (`cargo test`, Windows x64 + ARM64)**:
   - `tray.rs`: `.ico` and `.png` WIC-to-`HICON` creation/destruction with zero GDI/USER handle delta (`GetGuiResources`).
   - `print.rs`: end-to-end `render_scene_to_dc` onto a 300 DPI `CreateCompatibleDC` + `CreateDIBSection`, checking rendered pixel colors, white paper compositing, and zero GDI handle leaks.
   - `single_instance.rs`: `CreateMutexExW` primary/secondary contention + `WM_COPYDATA` same-SID verification test on loopback IPC windows.
   - `surfaces.rs`: `GetWindowPlacement` round-trip and mixed-DPI `place_startup` work-area clamping.
3. **Roc Expects & Forged-Registration Gate (`blueprint run check`)**:
   - `expect` tests in `Tray.roc`, `Notifications.roc`, `Print.roc`, `SingleInstance.roc`, `Boot.roc`, `Ui.roc`, and `Features.roc` covering every wire encoding, error code byte, and contract boundary.
   - `scripts/check_glue.roc` verifies `host/src/roc_platform_abi.rs` matches `platform/main.roc`.
   - `check_pure_crates!` verifies `host-desktop` and `host-policy` have zero `windows`/`windows-sys` deps.
4. **Hermetic Spec Runner Scenarios (`blueprint run test-native` + `test-native-verify`)**:
   - New test app `tests/desktop-features/` (added to `test_apps` in `scripts/build.roc`) exercising all five features with deterministic specs (tray click/menu/hide-to-tray/Explorer restart, virtual toast send/replace/expire/activate/dismiss, stubbed print dialog + pixel verification, `(launch-url ...)` + `(launch-file ...)` + `(second-instance ...)`, and debounced `window-placement` save/restore).
   - `check_linked_features!` in `scripts/build.roc` verifies `starter.exe` contains **none** of `Shell_NotifyIconW`, `ToastNotificationManager`, `SetCurrentProcessExplicitAppUserModelID`, `comdlg32.dll`, `PrintDlgExW`, `StartDocW`, `CreateMutexExW`, or `AllowSetForegroundWindow`, while `desktop-features.exe` contains them and keeps `CreateNamedPipeW` exclusive to `Win.Features.cmd`.
5. **Interactive Windows Desktop Handoff Checklist**:
   - Tray icon crispness at 100%, 150%, and 200% DPI; right-click Fluent menu dismisses on desktop/taskbar click and works with Narrator/keyboard; icon reappears after restarting `explorer.exe`.
   - Windows 11 Action Center toast displays app name, icon, and buttons; clicking a button restores the hidden window and delivers `Activated`.
   - `PrintDlgExW` prints a multi-page report and a `Ui.canvas` chart cleanly via *Microsoft Print to PDF* with crisp 300 DPI output and zero UI freeze.
   - Double-clicking an associated file in Explorer opens it as read-only `Boot.launch_files`, and a second double-click focuses the primary window and delivers `LaunchActivation`.
   - Dragging/maximizing across mixed-DPI dual monitors persists placement and restores accurately after unplugging the secondary monitor.

### 7.6 Examples Suite Upgrades & D11 Grant Stewardship

In keeping with the **Examples Suite Stewardship Policy**, this proposal adds **zero new directories under `examples/`** (`tests/desktop-features/` stays strictly under `tests/` in `scripts/build.roc`'s `test_apps` as an internal combined-feature fixture, never shipped in `examples/`). Every Windows desktop integration feature is demonstrated inside existing realistic showcase apps while preserving `scripts/build.roc`'s D11 PE dead-stripping invariants (`check_linked_features!` on `["starter", "http", "files", "programs", "tcp"]`):

| Existing Example | Desktop Grants & D11 Invariant | Concrete Upgrades Grounded in Current App Code | Behavior Specs (`examples/*/tests/specs/`) |
|---|---|---|---|
| **`examples/todos`** (`src/main.roc`, `src/TaskList.roc`) | Adds `Win.Features.tray`, `Win.Features.notifications({ aumid: ... })`, `Win.Features.single_instance({ app_id: ... })` (not in `starter`/`http`/`files` D11 minimal set). | Showcase opt-in **System Tray** (minimize-to-tray via `on_minimize` + `visibility: Hidden` + Fluent tray quick-menu: `"Show To-do list"`, `"Quick Add"`, `"Quit"`), **Windows 11 Notifications** (due-task toast when `clock_interval` sees a task enter `DueToday`/`Overdue`, with `"Mark Done"` and `"Snooze 15m"` action buttons handled via `Notifications.events`), **`SingleInstance` + `Boot.url`** (`url_schemes: ["roc-todos"]` focusing the running window on `roc-todos://task/<id>` or `roc-todos://filter?q=...`), and **`on_placement_change`** window placement persistence via `Engine.storage`. | Keep `demo.scm`, `due-date.scm`, `due-today.scm`, `complete-all.scm`, `notes.scm`, `calendar-bounds.scm`, `civil-entry.scm` green; add `tray-minimize.scm`, `due-toast-action.scm`, `deep-link-single-instance.scm`, `placement-restore.scm`. |
| **`examples/files`** (`src/main.roc`, `logic/Inspector.roc`) | Adds `Win.Features.single_instance({ app_id: ... })` alongside existing `Win.Features.files`. **D11 update in `scripts/build.roc`:** `files.exe` expects `CreateMutexExW` while still proving **zero** `winhttp.dll`, `ws2_32.dll`, `CreateProcessW`, `Shell_NotifyIconW`, `PrintDlgExW`, or WinRT toast imports. | Enable `launch_files: AcceptLaunchFiles` in `Engine.program_store`: cold "Open With" launches seed `cells.queue` from capability-minted read-only `Boot.launch_files` handles (and report `launch_files_refused` in `cells.pick_status`), and subsequent Explorer launches forward newly opened `Engine.File` handles via `Win.SingleInstance.activations` straight into the running queue and focus `"main"`. | Keep `demo.scm`, `file-queue.scm`, `folder-queue.scm`, `grouped-queue.scm`, `drop-files.scm`, `inspect.scm`, `compare-windows.scm`, `close-main-window.scm` green; add `launch-files.scm` and `single-instance-forward.scm`. |
| **`examples/workers`** (`src/main.roc`, `src/Stock.roc`) | Adds `Win.Features.print` alongside `Win.Features.workers`. | Add a **"Print Report"** button next to `"Export CSV"` in `design.results_panel` invoking `Win.Print.pages` (`PrintDlgExW`) to print the reconciled Stock Counts table & variance summary (noting external pure-Roc `roc-pdf` for headless PDF export without a printer dialog). | Keep `demo.scm`, `edits.scm`, `export.scm`, `paste.scm`, `result.scm`, `row-identity.scm` green; add `print-report.scm` (stubbed print dialog + rendered-pixel check). |
| **`examples/http`** (`src/main.roc`) | **Zero new `Win.Features.*` grants** (retains existing `http`, `image_codecs`, `taskbar`, `clipboard` so `http.exe` keeps its strict D11 check: `winhttp.dll` only, with zero tray/toast/print/single-instance/D3D/TCP/Cmd imports). | Enable `url_schemes: ["roc-http"]` in `Engine.program_store` to demonstrate zero-grant `Boot.url` deep-link handling (opening with a pre-filled allowlisted URL from `roc-http://inspect?url=https://example.com`) and `on_placement_change` window placement persistence. | Keep `demo.scm`, `simulated.scm`, `response-preview.scm`, `cancel.scm`, `origin-denied.scm` green; add `launch-url-placement.scm`. |
| **`examples/starter`** & **`examples/counter`** (`src/main.roc`) | **Zero extra grants — locked D11 minimal-import baselines** (`native = Win.Features.use([Win.Features.image_codecs])`). | Keep both apps free of every optional desktop grant so `scripts/build.roc`'s `check_linked_features!` on `starter.exe` continues to verify that `Shell_NotifyIconW`, `ToastNotificationManager`, `SetCurrentProcessExplicitAppUserModelID`, `comdlg32.dll`, `PrintDlgExW`, `StartDocW`, `CreateMutexExW`, and `AllowSetForegroundWindow` are completely dead-stripped from minimal apps. (`examples/starter` may optionally wire zero-grant `on_placement_change`, which uses only `user32.dll`'s `GetWindowPlacement` already linked by every window, without altering `native` or any PE import.) | Keep `examples/starter/tests/specs/{demo,reading-list,status-narrow}.scm` and `examples/counter/tests/specs/{demo,counter}.scm` + `starter.exe` D11 PE import gate green. |

### 7.7 Phased Implementation Breakdown

| Phase | Deliverable | Primary Files | Exit Gate |
| :---: | :--- | :--- | :--- |
| **Phase 1** | Pure cores, policy grants, allocations & `roc glue` scaffolding | `docs/allocations.adoc`, `host/crates/host-desktop/`, `host/crates/host-policy/src/{grants,notifications,single_instance}.rs`, `platform/{Features,FeatureHost,main,Win}.roc`, `host/src/roc_platform_abi.rs` | `blueprint run check` green; `check_pure_crates!` and `check_glue` pass |
| **Phase 2** | Window placement persistence (`window-placement`) + mixed-DPI `place_startup` | `host/crates/host-desktop/src/placement.rs`, `host/src/surfaces.rs`, `host/src/window/{mod,spec_run}.rs`, `platform/Ui.roc`, `examples/todos/`, `examples/http/` | Native placement unit tests + debounced `placement-restore.scm` spec green; `starter.exe` PE imports unchanged |
| **Phase 3** | `Boot.url` & `Boot.launch_files` + `Win.Features.single_instance` | `host/crates/host-desktop/src/launch.rs`, `host/src/single_instance.rs`, `host/src/{wire,abi,effects}.rs`, `platform/{Boot,ProgramCore,SingleInstance,main}.roc`, `cli/windows.roc`, `examples/files/`, `examples/http/`, `examples/todos/` | `(launch-url)`, `(launch-file)`, `(second-instance)` specs in `examples/files` (`launch-files.scm`, `single-instance-forward.scm`), `examples/http` (`launch-url-placement.scm`), and `examples/todos` (`deep-link-single-instance.scm`) + zero handle leak `exit_report` + D11 gate green |
| **Phase 4** | `Win.Features.tray` + `Ui.window` visibility/minimize-to-tray + `guard_leave` opcode 25 | `host/crates/host-desktop/src/tray_replay.rs`, `host/src/tray.rs`, `host/src/scene/overlay_bridge.rs`, `host/src/surfaces.rs`, `host/src/window/mod.rs`, `platform/{Tray,Ui}.roc`, `examples/todos/` | Tray HICON handle-leak test, Explorer restart replay test, tray menu dismiss + `examples/todos/tests/specs/tray-minimize.scm` + D11 gate green |
| **Phase 5** | `Win.Features.notifications` (WinRT toasts + unpackaged AUMID + virtual sink) | `host/crates/host-desktop/src/toast_xml.rs`, `host/src/notifications.rs`, `host/Cargo.toml`, `packaging/src/main.rs`, `platform/Notifications.roc`, `examples/todos/` | XML escaping `proptest`, virtual sink spec tests + `examples/todos/tests/specs/due-toast-action.scm`, D11 gate green |
| **Phase 6** | `Win.Features.print` (`PrintDlgExW` + banded `vello_cpu` printer DC + `roc-pdf` handoff docs) & full D11/CI verification | `host/crates/host-desktop/src/print_layout.rs`, `host/src/print.rs`, `host/src/scene/compositor.rs`, `platform/Print.roc`, `examples/workers/`, `tests/desktop-features/`, `scripts/build.roc` | Memory-DC 300 DPI test, `examples/workers/tests/specs/print-report.scm` + `tests/desktop-features/` specs, `starter.exe` 0-byte / 0-DLL D11 check, zero new directories in `examples/`, desktop handoff checklist complete |
