//! Opt-in single-instance session coordination (`CreateMutexExW` +
//! `HWND_MESSAGE` `WM_COPYDATA` forwarding with `AllowSetForegroundWindow` and
//! same-user `EqualSid` verification).
//!
//! All Win32 mutex/IPC/SID calls live strictly behind `SingleInstanceVtable`,
//! installed exclusively by `roc_windows_register_single_instance`, so apps
//! without `Grants.single_instance` dead-strip `CreateMutexExW` and
//! `AllowSetForegroundWindow` completely under LTO (D11), and never import
//! `CreateNamedPipeW`.

use std::cell::Cell;
use std::ptr::{null, null_mut};
use std::sync::mpsc;
use std::time::Duration;

use host_desktop::launch::{
    COPYDATA_MAGIC, CopyDataPayload, LaunchPolicy, MAX_COPYDATA_BYTES, classify_launch_args,
    decode_copydata_payload, encode_copydata_payload, single_instance_ipc_class,
    single_instance_mutex_name,
};
use host_policy::grants::{Feature, Grant};
use windows_sys::Win32::Foundation::{
    CloseHandle, ERROR_ALREADY_EXISTS, GetLastError, HANDLE, HWND, LPARAM, LRESULT, WPARAM,
};
use windows_sys::Win32::Security::{
    EqualSid, GetTokenInformation, TOKEN_QUERY, TOKEN_USER, TokenUser,
};
use windows_sys::Win32::Storage::FileSystem::SYNCHRONIZE;
use windows_sys::Win32::System::DataExchange::COPYDATASTRUCT;
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::Threading::{
    CREATE_MUTEX_INITIAL_OWNER, CreateMutexExW, GetCurrentProcess, OpenProcess, OpenProcessToken,
    PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    AllowSetForegroundWindow, CreateWindowExW, DefWindowProcW, DestroyWindow, FindWindowW,
    GWLP_USERDATA, GetWindowLongPtrW, GetWindowThreadProcessId, HWND_MESSAGE, IsWindow,
    RegisterClassExW, SMTO_ABORTIFHUNG, SendMessageTimeoutW, SetWindowLongPtrW, WM_APP,
    WM_COPYDATA, WNDCLASSEXW,
};
use windows_sys::core::w;

use crate::Result;
use crate::roc_platform_abi::RocListWith;
use crate::win32::{last_error, wake_pump, wide};
use crate::wire::service_answer;

/// Service request kind matching `platform/SingleInstance.roc`.
pub(crate) const KIND_ACTIVATIONS: u16 = 224;
/// Service answer tag matching `platform/SingleInstance.roc`.
pub(crate) const TAG_ACTIVATION: u16 = 256;
/// Reserved `WM_APP` message ID for single-instance wakeups.
#[cfg_attr(not(test), allow(dead_code))]
pub(crate) const SINGLE_INSTANCE_WAKE: u32 = WM_APP + 17;

/// Startup decision returned by `acquire_or_forward`.
pub(crate) enum StartupRole {
    /// This process is the primary instance (or `Grants.single_instance` is not active).
    Primary(Option<SingleInstanceGuard>),
    /// A primary instance was already running and received our forwarded launch
    /// activation; this secondary process must exit cleanly with status `0`
    /// without creating any window or mounting Roc.
    SecondaryForwarded,
}

#[derive(Clone, Copy)]
struct SingleInstanceVtable {
    acquire_or_forward: fn(&str, &[String], &LaunchPolicy) -> Result<AcquireRaw>,
    poll: fn(*mut ()) -> Vec<CopyDataPayload>,
    destroy: fn(*mut ()),
}

enum AcquireRaw {
    Primary(*mut ()),
    SecondaryForwarded,
}

thread_local! {
    static SI_VTABLE: Cell<Option<SingleInstanceVtable>> = const { Cell::new(None) };
}

/// Hosted registration entrypoint called by `Grants.single_instance` during startup.
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_single_instance(arg0: RocListWith<u8, false>) -> u8 {
    let bytes = arg0.as_slice().to_vec();
    // SAFETY: Roc transferred ownership of `arg0` for this registration call.
    unsafe { arg0.release_bytes() };
    crate::grants::register_with(
        Feature::SingleInstance,
        Grant::SingleInstance(bytes),
        install_single_instance,
    )
}

fn install_single_instance() {
    SI_VTABLE.set(Some(SingleInstanceVtable {
        acquire_or_forward: live_acquire_or_forward,
        poll: live_poll,
        destroy: live_destroy,
    }));
}

pub(crate) fn is_installed() -> bool {
    SI_VTABLE.get().is_some()
}

pub(crate) fn not_permitted_answer() -> Vec<u8> {
    service_answer(true, TAG_ACTIVATION, 0, &[1])
}

#[cfg_attr(not(test), allow(dead_code))]
pub(crate) fn refused_answer() -> Vec<u8> {
    service_answer(true, TAG_ACTIVATION, 0, &[2])
}

/// Encode a `SingleInstance.activations` subscription payload (`ends = false`).
///
/// Format: `[0, has_url, (url:str)?, files_body...]` where `files_body` is the
/// exact `FileInternal.decode_received` wire layout (`count:u32, refused:u32, entries...`).
pub(crate) fn encode_activation_answer(
    url: Option<&str>,
    files_body: &[u8],
    handle_count: usize,
) -> Vec<u8> {
    let mut body = Vec::with_capacity(2 + url.map_or(0, |u| 4 + u.len()) + files_body.len());
    body.push(0); // status = ok
    match url {
        None => body.push(0),
        Some(u) => {
            body.push(1);
            body.extend_from_slice(&(u.len() as u32).to_le_bytes());
            body.extend_from_slice(u.as_bytes());
        }
    }
    body.extend_from_slice(files_body);
    service_answer(false, TAG_ACTIVATION, handle_count, &body)
}

/// UI-thread RAII owner of the primary instance mutex and `HWND_MESSAGE` IPC window.
pub(crate) struct SingleInstanceGuard {
    ptr: *mut (),
    vtable: SingleInstanceVtable,
}

impl SingleInstanceGuard {
    pub(crate) fn poll(&mut self) -> Vec<CopyDataPayload> {
        (self.vtable.poll)(self.ptr)
    }
}

impl Drop for SingleInstanceGuard {
    fn drop(&mut self) {
        (self.vtable.destroy)(self.ptr);
    }
}

/// Attempt to acquire the session-local single-instance mutex before creating
/// any window or mounting Roc.
///
/// - If `Grants.single_instance` is not active (or running in `--test` mode),
///   returns `StartupRole::Primary(None)`.
/// - If another instance owns the mutex, classifies `raw_args` under `policy`,
///   grants foreground focus permission via `AllowSetForegroundWindow`, sends
///   the framed `WM_COPYDATA` activation payload, and returns
///   `StartupRole::SecondaryForwarded`.
pub(crate) fn acquire_or_forward(
    driven: bool,
    raw_args: &[String],
    policy: &LaunchPolicy,
) -> Result<StartupRole> {
    if driven {
        return Ok(StartupRole::Primary(None));
    }
    let Some(vtable) = SI_VTABLE.get() else {
        return Ok(StartupRole::Primary(None));
    };
    let Some(app_id) = crate::grants::single_instance_app_id() else {
        return Ok(StartupRole::Primary(None));
    };
    match (vtable.acquire_or_forward)(&app_id, raw_args, policy)? {
        AcquireRaw::Primary(ptr) => Ok(StartupRole::Primary(Some(SingleInstanceGuard {
            ptr,
            vtable,
        }))),
        AcquireRaw::SecondaryForwarded => Ok(StartupRole::SecondaryForwarded),
    }
}

// -----------------------------------------------------------------------------
// Concrete Win32 mutex + HWND_MESSAGE WM_COPYDATA implementation (D11-gated)
// -----------------------------------------------------------------------------

struct IpcContext {
    tx: mpsc::Sender<CopyDataPayload>,
}

struct PrimaryState {
    mutex: HANDLE,
    ipc_hwnd: HWND,
    _ctx: Box<IpcContext>,
    rx: mpsc::Receiver<CopyDataPayload>,
}

fn live_acquire_or_forward(
    app_id: &str,
    raw_args: &[String],
    policy: &LaunchPolicy,
) -> Result<AcquireRaw> {
    let mutex_name = wide(&single_instance_mutex_name(app_id));
    let class_name = wide(&single_instance_ipc_class(app_id));

    // SAFETY: Creates or opens the per-session named mutex (`Local\roc-nw-si-...`).
    let mutex = unsafe {
        CreateMutexExW(
            null(),
            mutex_name.as_ptr(),
            CREATE_MUTEX_INITIAL_OWNER,
            SYNCHRONIZE,
        )
    };
    if mutex.is_null() {
        return Err(last_error("CreateMutexExW failed"));
    }
    // SAFETY: Checks whether the mutex already existed immediately after creation.
    let already_exists = unsafe { GetLastError() } == ERROR_ALREADY_EXISTS;
    if already_exists {
        // SAFETY: We do not own the primary instance; close our handle and forward.
        unsafe {
            CloseHandle(mutex);
        }
        forward_to_primary(&class_name, raw_args, policy);
        return Ok(AcquireRaw::SecondaryForwarded);
    }

    let (tx, rx) = mpsc::channel();
    let mut ctx = Box::new(IpcContext { tx });
    let ipc_hwnd = match create_ipc_window(&class_name, std::ptr::from_mut(ctx.as_mut())) {
        Ok(hwnd) => hwnd,
        Err(err) => {
            unsafe {
                CloseHandle(mutex);
            }
            return Err(err);
        }
    };

    let state = Box::new(PrimaryState {
        mutex,
        ipc_hwnd,
        _ctx: ctx,
        rx,
    });
    Ok(AcquireRaw::Primary(Box::into_raw(state).cast()))
}

fn live_poll(raw: *mut ()) -> Vec<CopyDataPayload> {
    if raw.is_null() {
        return Vec::new();
    }
    // SAFETY: `raw` is a live `Box<PrimaryState>` on the UI thread.
    let state = unsafe { &mut *raw.cast::<PrimaryState>() };
    let mut out = Vec::new();
    while let Ok(payload) = state.rx.try_recv() {
        out.push(payload);
    }
    out
}

fn live_destroy(raw: *mut ()) {
    if raw.is_null() {
        return;
    }
    // SAFETY: Reclaims `Box<PrimaryState>` created by `live_acquire_or_forward`.
    let state = unsafe { Box::from_raw(raw.cast::<PrimaryState>()) };
    if !state.ipc_hwnd.is_null() {
        unsafe {
            SetWindowLongPtrW(state.ipc_hwnd, GWLP_USERDATA, 0);
            if IsWindow(state.ipc_hwnd) != 0 {
                DestroyWindow(state.ipc_hwnd);
            }
        }
    }
    if !state.mutex.is_null() {
        unsafe {
            CloseHandle(state.mutex);
        }
    }
}

fn create_ipc_window(class_name: &[u16], ctx_ptr: *mut IpcContext) -> Result<HWND> {
    // SAFETY: Registers a unique `HWND_MESSAGE` class for this app's single-instance IPC.
    unsafe {
        let instance = GetModuleHandleW(null());
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(ipc_wnd_proc),
            hInstance: instance,
            lpszClassName: class_name.as_ptr(),
            ..Default::default()
        };
        let _ = RegisterClassExW(&wc);
        let hwnd = CreateWindowExW(
            0,
            class_name.as_ptr(),
            w!(""),
            0,
            0,
            0,
            0,
            0,
            HWND_MESSAGE,
            null_mut(),
            instance,
            null(),
        );
        if hwnd.is_null() {
            return Err(last_error("cannot create single-instance IPC window"));
        }
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, ctx_ptr as isize);
        Ok(hwnd)
    }
}

fn forward_to_primary(class_name: &[u16], raw_args: &[String], policy: &LaunchPolicy) {
    let classified = classify_launch_args(raw_args.iter().map(String::as_str), policy);
    let payload = CopyDataPayload {
        url: classified.url,
        files: classified.launch_files,
    };
    let encoded = match encode_copydata_payload(&payload) {
        Ok(bytes) => bytes,
        Err(_) => return,
    };

    // Bounded 10 x 20ms retry while primary is starting up and registering its IPC window.
    let mut target: HWND = null_mut();
    for _ in 0..10 {
        // SAFETY: Finds an existing `HWND_MESSAGE` window matching `class_name`.
        target = unsafe { FindWindowW(class_name.as_ptr(), null()) };
        if !target.is_null() {
            break;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    if target.is_null() {
        return;
    }

    // Create a temporary sender HWND so the primary can verify our PID and user SID.
    let sender_hwnd = create_temp_sender_window();
    let mut primary_pid: u32 = 0;
    // SAFETY: Queries primary window PID and grants foreground permission.
    unsafe {
        GetWindowThreadProcessId(target, &mut primary_pid);
        if primary_pid != 0 {
            AllowSetForegroundWindow(primary_pid);
        }
        let cds = COPYDATASTRUCT {
            dwData: COPYDATA_MAGIC,
            cbData: encoded.len() as u32,
            lpData: encoded.as_ptr().cast_mut().cast(),
        };
        let mut _result: usize = 0;
        let _ = SendMessageTimeoutW(
            target,
            WM_COPYDATA,
            sender_hwnd as WPARAM,
            std::ptr::from_ref(&cds) as LPARAM,
            SMTO_ABORTIFHUNG,
            3_000,
            &mut _result,
        );
        if !sender_hwnd.is_null() {
            DestroyWindow(sender_hwnd);
        }
    }
}

fn create_temp_sender_window() -> HWND {
    // SAFETY: Creates a minimal `HWND_MESSAGE` sender window for `WM_COPYDATA` WPARAM.
    unsafe {
        let instance = GetModuleHandleW(null());
        let cls = w!("RocSingleInstanceSender");
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(DefWindowProcW),
            hInstance: instance,
            lpszClassName: cls,
            ..Default::default()
        };
        let _ = RegisterClassExW(&wc);
        CreateWindowExW(
            0,
            cls,
            w!(""),
            0,
            0,
            0,
            0,
            0,
            HWND_MESSAGE,
            null_mut(),
            instance,
            null(),
        )
    }
}

unsafe extern "system" fn ipc_wnd_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if msg == WM_COPYDATA {
        let sender_hwnd = wparam as HWND;
        let cds_ptr = lparam as *const COPYDATASTRUCT;
        let ctx_raw = unsafe { GetWindowLongPtrW(hwnd, GWLP_USERDATA) };
        if ctx_raw == 0 || sender_hwnd.is_null() || cds_ptr.is_null() {
            return 0;
        }
        // SAFETY: `WM_COPYDATA` passes a valid `COPYDATASTRUCT` for the duration of the call.
        let cds = unsafe { &*cds_ptr };
        if cds.dwData != COPYDATA_MAGIC
            || (cds.cbData as usize) > MAX_COPYDATA_BYTES
            || (cds.cbData > 0 && cds.lpData.is_null())
        {
            return 0;
        }
        if !sender_matches_current_user(sender_hwnd) {
            return 0;
        }
        let bytes = if cds.cbData == 0 {
            &[][..]
        } else {
            // SAFETY: `cds.lpData` points to `cds.cbData` readable bytes during `WM_COPYDATA`.
            unsafe { std::slice::from_raw_parts(cds.lpData.cast::<u8>(), cds.cbData as usize) }
        };
        if let Ok(payload) = decode_copydata_payload(cds.dwData, bytes) {
            let ctx = unsafe { &*(ctx_raw as *const IpcContext) };
            let _ = ctx.tx.send(payload);
            wake_pump();
            return 1;
        }
        return 0;
    }
    // SAFETY: Standard fallback window procedure for unhandled messages.
    unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
}

fn sender_matches_current_user(sender_hwnd: HWND) -> bool {
    let mut sender_pid: u32 = 0;
    // SAFETY: Queries sender HWND's owning PID.
    unsafe {
        GetWindowThreadProcessId(sender_hwnd, &mut sender_pid);
    }
    if sender_pid == 0 {
        return false;
    }
    if sender_pid == std::process::id() {
        return true;
    }
    let Some(my_sid) = current_process_user_sid() else {
        return false;
    };
    let Some(sender_sid) = process_user_sid(sender_pid) else {
        return false;
    };
    // SAFETY: Both buffers hold valid `TOKEN_USER` structures whose `User.Sid` pointers
    // point inside the respective Vec allocations.
    unsafe {
        let my_user = &*(my_sid.as_ptr().cast::<TOKEN_USER>());
        let sender_user = &*(sender_sid.as_ptr().cast::<TOKEN_USER>());
        EqualSid(my_user.User.Sid, sender_user.User.Sid) != 0
    }
}

fn current_process_user_sid() -> Option<Vec<u8>> {
    // SAFETY: Opens current process token for `TOKEN_QUERY` and closes immediately.
    unsafe {
        let mut token: HANDLE = null_mut();
        if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
            return None;
        }
        let sid = query_token_user(token);
        CloseHandle(token);
        sid
    }
}

fn process_user_sid(pid: u32) -> Option<Vec<u8>> {
    // SAFETY: Opens remote process with least privilege (`PROCESS_QUERY_LIMITED_INFORMATION`)
    // to inspect its user SID and closes both handles before returning.
    unsafe {
        let proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
        if proc.is_null() {
            return None;
        }
        let mut token: HANDLE = null_mut();
        let ok = OpenProcessToken(proc, TOKEN_QUERY, &mut token) != 0;
        CloseHandle(proc);
        if !ok {
            return None;
        }
        let sid = query_token_user(token);
        CloseHandle(token);
        sid
    }
}

unsafe fn query_token_user(token: HANDLE) -> Option<Vec<u8>> {
    let mut needed: u32 = 0;
    // SAFETY: First call queries required buffer size in bytes.
    unsafe {
        GetTokenInformation(token, TokenUser, null_mut(), 0, &mut needed);
    }
    if needed == 0 || needed > 4096 {
        return None;
    }
    let mut buf = vec![0u8; needed as usize];
    // SAFETY: Second call fills `buf` with `TOKEN_USER` + SID bytes.
    let ok = unsafe {
        GetTokenInformation(
            token,
            TokenUser,
            buf.as_mut_ptr().cast(),
            needed,
            &mut needed,
        )
    };
    (ok != 0).then_some(buf)
}

#[cfg(test)]
mod tests {
    use super::*;
    use host_desktop::launch::SchemeAllowlist;

    #[test]
    fn mutex_contention_and_loopback_copydata_forward_round_trip() {
        let unique_id = format!("Acme.TestSi.P{}", std::process::id());
        let policy = LaunchPolicy {
            url_schemes: SchemeAllowlist::from_declared(["myapp"]).unwrap(),
            accept_launch_files: true,
            max_launch_files: 64,
        };

        // Primary acquires mutex and creates HWND_MESSAGE IPC window.
        let primary_raw = match live_acquire_or_forward(&unique_id, &[], &policy).unwrap() {
            AcquireRaw::Primary(ptr) => ptr,
            AcquireRaw::SecondaryForwarded => panic!("expected primary acquisition"),
        };

        // Second attempt sees ERROR_ALREADY_EXISTS, forwards payload via WM_COPYDATA,
        // and reports SecondaryForwarded.
        let args = vec![
            "myapp://doc/42".to_owned(),
            r"C:\work\notes.md".to_owned(),
            "https://ignored.example/x".to_owned(),
        ];
        match live_acquire_or_forward(&unique_id, &args, &policy).unwrap() {
            AcquireRaw::SecondaryForwarded => {}
            AcquireRaw::Primary(ptr) => {
                live_destroy(ptr);
                panic!("expected secondary forwarding");
            }
        }

        // Primary received the exact decoded payload with same-user SID verified.
        let received = live_poll(primary_raw);
        assert_eq!(received.len(), 1);
        assert_eq!(received[0].url.as_deref(), Some("myapp://doc/42"));
        assert_eq!(received[0].files, vec![r"C:\work\notes.md".to_owned()]);

        live_destroy(primary_raw);
    }
}
