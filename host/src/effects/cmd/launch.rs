//! Starting a child: the Win32 shell around `host_cmd`'s pure decisions.
//!
//! Per launch, in order: resolve the program (a path, a name on the app's
//! startup `PATH` with `.exe` only, or a packaged asset) and each argument;
//! let `host_cmd::prepare` refuse a batch file and quote the command line;
//! build the environment block if the app set variables; make the pipes;
//! then, under one process-wide lock, make the child's pipe ends
//! inheritable and call `CreateProcessW` with:
//!
//! - the resolved program as `lpApplicationName`, so the command line never
//!   decides which file runs, and no shell;
//! - `CREATE_NO_WINDOW`, so a console program shows no window;
//! - `PROC_THREAD_ATTRIBUTE_HANDLE_LIST`, so the child inherits its own pipe
//!   ends and nothing else. The ends must be inheritable for that, and any
//!   other launch running at the same moment would inherit them too, so
//!   launches are serialised and the ends are closed before the lock is
//!   released;
//! - `PROC_THREAD_ATTRIBUTE_JOB_LIST`, the app's job object then the child's
//!   own, so the child is in both from its first instruction: the child's
//!   job is nested in the app's. Both kill on close: the app's ends every
//!   child when the app exits, however it exits; the child's own ends the
//!   child and its descendants alone, for `kill!` and the destructor.
//!
//! Our ends of the pipes are named pipes opened for overlapped I/O, since
//! anonymous pipes cannot do it, and are associated with the reactor.

use super::process::Shared;
use super::{
    BATCH_FILE, FILE_ARGUMENT, INVALID_ARGUMENT, INVALID_PROGRAM, INVALID_SETTING, NOT_FOUND,
    UNAVAILABLE,
};
use crate::effects::preempt;
use crate::effects::reactor::reactor;
use crate::effects::workers::with_job_run;
use host_cmd::request::{Arg, Program, Request};
use host_cmd::{Consumer, LaunchError, Pipes, ProgramRefusal, QuoteError, StderrTarget};
use std::ffi::{OsStr, c_void};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::path::PathBuf;
use std::ptr::{null, null_mut};
use std::sync::{Arc, LazyLock, Mutex};
use windows_sys::Win32::Foundation::{
    ERROR_ACCESS_DENIED, ERROR_ALREADY_EXISTS, ERROR_FILE_NOT_FOUND, ERROR_GEN_FAILURE,
    ERROR_PATH_NOT_FOUND, ERROR_PIPE_BUSY, GENERIC_READ, GENERIC_WRITE, GetLastError, HANDLE,
    HANDLE_FLAG_INHERIT, INVALID_HANDLE_VALUE, SetHandleInformation,
};
use windows_sys::Win32::Security::{
    ACCESS_ALLOWED_ACE, ACL, ACL_REVISION, AddAccessAllowedAce, GetLengthSid, GetTokenInformation,
    InitializeAcl, InitializeSecurityDescriptor, PSID, SECURITY_ATTRIBUTES, SECURITY_DESCRIPTOR,
    SetSecurityDescriptorDacl, TOKEN_APPCONTAINER_INFORMATION, TOKEN_GROUPS, TOKEN_QUERY,
    TOKEN_USER, TokenAppContainerSid, TokenRestrictedSids, TokenUser,
};
use windows_sys::Win32::Storage::FileSystem::{
    CreateFileW, FILE_ALL_ACCESS, FILE_ATTRIBUTE_NORMAL, FILE_FLAG_FIRST_PIPE_INSTANCE,
    FILE_FLAG_OVERLAPPED, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING, PIPE_ACCESS_INBOUND,
    PIPE_ACCESS_OUTBOUND,
};
use windows_sys::Win32::System::JobObjects::{
    CreateJobObjectW, JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
    JobObjectExtendedLimitInformation, SetInformationJobObject,
};
use windows_sys::Win32::System::Pipes::{
    CreateNamedPipeW, PIPE_READMODE_BYTE, PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE, PIPE_WAIT,
};
use windows_sys::Win32::System::SystemServices::SECURITY_DESCRIPTOR_REVISION;
use windows_sys::Win32::System::Threading::{
    CREATE_NO_WINDOW, CREATE_UNICODE_ENVIRONMENT, CreateProcessW, DeleteProcThreadAttributeList,
    EXTENDED_STARTUPINFO_PRESENT, GetCurrentProcess, InitializeProcThreadAttributeList,
    OpenProcessToken, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, PROC_THREAD_ATTRIBUTE_JOB_LIST,
    PROCESS_INFORMATION, STARTF_USESTDHANDLES, STARTUPINFOEXW, UpdateProcThreadAttribute,
};

/// A pipe's buffer in the kernel, each way.
const PIPE_BUFFER: u32 = 64 * 1024;

/// What a launch started, for [`Shared::start`].
pub(crate) struct Launched {
    pub(crate) process: OwnedHandle,
    pub(crate) job: OwnedHandle,
    pub(crate) stdin: Option<OwnedHandle>,
    pub(crate) stdout: Option<OwnedHandle>,
    pub(crate) stderr: Option<OwnedHandle>,
    pub(crate) pipes: Pipes,
}

/// Serialises launches: while one holds it, the child's inheritable pipe
/// ends exist.
static LAUNCH: Mutex<()> = Mutex::new(());

/// The app's job object: every child is in it, and closing it (when the
/// app's process ends, however it ends) ends them all. Never closed
/// before then.
pub(super) static APP_JOB: LazyLock<Result<OwnedHandle, u32>> = LazyLock::new(kill_on_close_job);

/// The app's `PATH` as it started, for `Cmd.new` with a bare name.
static STARTUP_PATH: LazyLock<Vec<PathBuf>> = LazyLock::new(|| {
    std::env::var_os("PATH")
        .map(|path| std::env::split_paths(&path).collect())
        .unwrap_or_default()
});

/// The app's environment as it started, which `Cmd.env` adds to.
static STARTUP_ENV: LazyLock<Vec<(Vec<u16>, Vec<u16>)>> = LazyLock::new(|| {
    std::env::vars_os()
        .map(|(name, value)| (name.encode_wide().collect(), value.encode_wide().collect()))
        .collect()
});

pub(super) fn last_error() -> u32 {
    // SAFETY: Reads this thread's last error.
    unsafe { GetLastError() }
}

fn wide(text: &OsStr) -> Vec<u16> {
    text.encode_wide().chain(std::iter::once(0)).collect()
}

/// A job object that ends its processes when its last handle closes.
pub(super) fn kill_on_close_job() -> Result<OwnedHandle, u32> {
    // SAFETY: An unnamed job object with default security.
    let job = unsafe { CreateJobObjectW(null(), null()) };
    if job.is_null() {
        return Err(last_error());
    }
    // SAFETY: `job` is a fresh handle we own.
    let job = unsafe { OwnedHandle::from_raw_handle(job) };
    let mut limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    // SAFETY: `limits` is the structure the class names, by size.
    let ok = unsafe {
        SetInformationJobObject(
            job.as_raw_handle(),
            JobObjectExtendedLimitInformation,
            (&raw const limits).cast(),
            size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
        )
    };
    if ok == 0 {
        return Err(last_error());
    }
    Ok(job)
}

/// A packaged file's path: `assets/<path>` beside the executable, by its
/// catalog alias.
fn asset_path(alias: &str) -> Option<PathBuf> {
    let relative = asset_relative(alias)?;
    let mut path = std::env::current_exe().ok()?.with_file_name("assets");
    for part in relative.split('/') {
        path.push(part);
    }
    Some(path)
}

/// A packaged file's path under `assets/`, by its catalog alias, if the
/// catalog declares it.
pub(super) fn asset_relative(alias: &str) -> Option<String> {
    let reference = format!("asset-ref:{alias}");
    crate::asset_catalog::resolve(&reference)
        .ok()
        .map(str::to_owned)
}

/// Validate a `Program::Named` string before filesystem lookup or fixture
/// lookup: empty names, NUL bytes, and `"` cannot name a file Windows runs.
pub(super) fn check_named_program(name: &str) -> Result<(), u8> {
    if name.is_empty() || name.contains(['\0', '"']) {
        return Err(INVALID_PROGRAM);
    }
    Ok(())
}

pub(super) fn check_whole_file_bounds(
    actual_size: u64,
    start: u64,
    len: u64,
    wire_size: u64,
) -> bool {
    start == 0 && len == actual_size && wire_size == actual_size
}

/// Resolve an `Arg::File` to its host path, checking that the argument names
/// the whole file against the host's authoritative `entry.size` in `JobRun`
/// rather than trusting the wire-encoded size alone.
pub(super) fn resolve_whole_file(
    token: u64,
    start: u64,
    len: u64,
    size: u64,
    index: usize,
) -> Result<PathBuf, Refused> {
    with_job_run(|run| run.file_path_and_size(token))
        .filter(|(_, actual_size)| check_whole_file_bounds(*actual_size, start, len, size))
        .map(|(path, _)| path)
        .ok_or(Refused {
            code: FILE_ARGUMENT,
            detail: Some(index as u32),
        })
}

/// Validate `cwd` and `env` settings shared by real and simulated launches.
pub(super) fn validate_cwd(cwd: Option<&str>) -> Result<(), Refused> {
    if cwd.is_some_and(|dir| dir.is_empty() || dir.contains('\0')) {
        return Err(INVALID_SETTING.into());
    }
    Ok(())
}

/// Map a `ProgramRefusal` from `host_cmd::check_program` to its effect refusal.
pub(super) fn check_program_rules(name: &str) -> Result<(), Refused> {
    host_cmd::check_program(name).map_err(|refusal| match refusal {
        ProgramRefusal::BatchFile => Refused::from(BATCH_FILE),
        _ => Refused::from(INVALID_PROGRAM),
    })
}

/// Validate `env` variables shared by real and simulated launches.
pub(super) fn check_env(
    inherited: &[(Vec<u16>, Vec<u16>)],
    env: &[(String, String)],
) -> Result<Option<Vec<u16>>, Refused> {
    if env.is_empty() {
        return Ok(None);
    }
    host_cmd::env::block(inherited, env)
        .map(Some)
        .map_err(|_| Refused::from(INVALID_SETTING))
}

/// The file `CreateProcessW` will run, as a full path.
fn resolve_program(program: &Program) -> Result<PathBuf, u8> {
    let found = match program {
        Program::Asset(alias) => asset_path(alias).filter(|p| p.is_file()),
        Program::Named(name) => {
            check_named_program(name)?;
            let name = host_cmd::search_name(name);
            if name.contains(['\\', '/', ':']) {
                Some(PathBuf::from(name)).filter(|p| p.is_file())
            } else {
                STARTUP_PATH
                    .iter()
                    .map(|dir| dir.join(&name))
                    .find(|p| p.is_file())
            }
        }
    };
    let found = found.ok_or(NOT_FOUND)?;
    // `GetFullPathNameW`: removes `.`, `..` and the trailing dots and spaces
    // Windows ignores, so the batch-file check sees the name Windows acts on.
    std::path::absolute(&found).map_err(|_| NOT_FOUND)
}

/// The text of each argument: paths for packaged and held files. A file
/// that has no path of its own (one a job built), or a slice of a file,
/// is refused naming the argument: a path would give the child the whole
/// file, by name.
fn resolve_args(args: &[Arg]) -> Result<Vec<String>, Refused> {
    let mut out = Vec::with_capacity(args.len());
    for (index, arg) in args.iter().enumerate() {
        out.push(match arg {
            Arg::Text(text) => text.clone(),
            Arg::Asset(alias) => asset_path(alias)
                .filter(|p| p.exists())
                .and_then(|p| p.to_str().map(str::to_owned))
                .ok_or(Refused::from(NOT_FOUND))?,
            Arg::File {
                token,
                start,
                len,
                size,
            } => resolve_whole_file(*token, *start, *len, *size, index)?
                .to_str()
                .map(str::to_owned)
                .ok_or(Refused {
                    code: FILE_ARGUMENT,
                    detail: Some(index as u32),
                })?,
        });
    }
    Ok(out)
}

/// A launch refusal's code and the index it names, if any.
#[derive(Debug)]
pub(crate) struct Refused {
    pub(crate) code: u8,
    pub(crate) detail: Option<u32>,
}

impl From<u8> for Refused {
    fn from(code: u8) -> Self {
        Refused { code, detail: None }
    }
}

/// Start `request`, with output collected (`output!`) or streamed
/// (`spawn!`). Consumes the request: nothing of it outlives the call.
/// With `record`, what the child does is written to that log as it runs
/// (`record-fixtures`).
pub(crate) fn launch(
    request: Request,
    consumer: Consumer,
    record: Option<Arc<Mutex<crate::spec::io::RunLog>>>,
) -> Result<Arc<Shared>, Refused> {
    let launched = start(request, consumer)?;
    Shared::start(launched, record).map_err(|error| Refused {
        code: UNAVAILABLE,
        detail: Some(error),
    })
}

pub(super) struct Prepared {
    pub(super) application: Vec<u16>,
    pub(super) command_line: Vec<u16>,
    pub(super) environment: Option<Vec<u16>>,
    pub(super) cwd: Option<Vec<u16>>,
}

/// Both pipe and console launches resolve the executable and quote the command line here.
pub(super) fn prepare(request: &Request) -> Result<Prepared, Refused> {
    let program = resolve_program(&request.program)?;
    let program = program.to_str().ok_or(NOT_FOUND)?.to_owned();
    let args = resolve_args(&request.args)?;
    let arg_refs: Vec<&str> = args.iter().map(String::as_str).collect();
    let mut command_line = host_cmd::prepare(&program, &arg_refs).map_err(|error| match error {
        LaunchError::Program(ProgramRefusal::BatchFile) => Refused::from(BATCH_FILE),
        LaunchError::Program(_) => Refused::from(INVALID_PROGRAM),
        LaunchError::Quote(QuoteError::Nul {
            argument: Some(index),
        }) => Refused {
            code: INVALID_ARGUMENT,
            detail: Some(index as u32),
        },
        LaunchError::Quote(_) => Refused::from(INVALID_PROGRAM),
    })?;
    command_line.push(0);
    let environment = check_env(&STARTUP_ENV, &request.env)?;
    validate_cwd(request.cwd.as_deref())?;
    let cwd = request.cwd.as_deref().map(|dir| wide(OsStr::new(dir)));
    let application = wide(OsStr::new(&program));
    Ok(Prepared {
        application,
        command_line,
        environment,
        cwd,
    })
}

fn start(request: Request, consumer: Consumer) -> Result<Launched, Refused> {
    let Prepared {
        application,
        mut command_line,
        environment,
        cwd,
    } = prepare(&request)?;
    let stderr = request.stderr;
    drop(request);

    // Request validation passed; we are about to allocate OS objects and start
    // an external process, so mark this attempt non-re-runnable (D7).
    preempt::mark_active_run();

    let app_job = APP_JOB.as_ref().map_err(|&error| Refused {
        code: UNAVAILABLE,
        detail: Some(error),
    })?;
    let job = kill_on_close_job().map_err(unavailable)?;

    // Our ends, overlapped, and the child's, made inheritable only under
    // the launch lock.
    let stdout = Pipe::inbound().map_err(unavailable)?;
    let stderr_pipe = match stderr.target() {
        StderrTarget::OwnPipe => Some(Pipe::inbound().map_err(unavailable)?),
        StderrTarget::NulDevice | StderrTarget::StdoutPipe => None,
    };
    let stdin = match consumer {
        // `output!` gives the child no input: it reads the NUL device,
        // which is at its end from the start.
        Consumer::Collect { .. } => None,
        Consumer::Stream { .. } => Some(Pipe::outbound().map_err(unavailable)?),
    };
    let nul_in = match &stdin {
        None => Some(nul_device(GENERIC_READ).map_err(unavailable)?),
        Some(_) => None,
    };
    let nul_out = match stderr.target() {
        StderrTarget::NulDevice => Some(nul_device(GENERIC_WRITE).map_err(unavailable)?),
        _ => None,
    };

    let child_in = stdin
        .as_ref()
        .map(|p| p.child.as_raw_handle())
        .or_else(|| nul_in.as_ref().map(OwnedHandle::as_raw_handle))
        .expect("an input for the child");
    let child_out = stdout.child.as_raw_handle();
    let child_err = match stderr.target() {
        StderrTarget::OwnPipe => stderr_pipe
            .as_ref()
            .map(|p| p.child.as_raw_handle())
            .expect("a stderr pipe"),
        StderrTarget::StdoutPipe => child_out,
        StderrTarget::NulDevice => nul_out
            .as_ref()
            .map(OwnedHandle::as_raw_handle)
            .expect("the NUL device"),
    };
    let mut inherit: Vec<HANDLE> = vec![child_in, child_out];
    if !inherit.contains(&child_err) {
        inherit.push(child_err);
    }
    let jobs: [HANDLE; 2] = [app_job.as_raw_handle(), job.as_raw_handle()];

    let mut attributes = Attributes::new(2).map_err(unavailable)?;
    attributes
        .set(PROC_THREAD_ATTRIBUTE_HANDLE_LIST, &inherit)
        .map_err(unavailable)?;
    attributes
        .set(PROC_THREAD_ATTRIBUTE_JOB_LIST, &jobs)
        .map_err(unavailable)?;

    let mut startup = STARTUPINFOEXW::default();
    startup.StartupInfo.cb = size_of::<STARTUPINFOEXW>() as u32;
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.StartupInfo.hStdInput = child_in;
    startup.StartupInfo.hStdOutput = child_out;
    startup.StartupInfo.hStdError = child_err;
    startup.lpAttributeList = attributes.as_ptr();
    let mut info = PROCESS_INFORMATION::default();
    let created = {
        let _serial = LAUNCH
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let marked = inherit.iter().all(|&h| set_inheritable(h, true));
        // SAFETY: Every pointer is valid for the call: the program and
        // command line are NUL-terminated and the command line is mutable,
        // the environment block is double-NUL-terminated UTF-16, and the
        // attribute list holds the handle and job arrays, which outlive it.
        let ok = marked
            && unsafe {
                CreateProcessW(
                    application.as_ptr(),
                    command_line.as_mut_ptr(),
                    null(),
                    null(),
                    1,
                    CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW,
                    environment
                        .as_ref()
                        .map_or(null(), |block| block.as_ptr().cast()),
                    cwd.as_ref().map_or(null(), |dir| dir.as_ptr()),
                    &startup.StartupInfo,
                    &mut info,
                )
            } != 0;
        let error = last_error();
        // No later launch may inherit them. They close when this function
        // returns: the pipes report the child's end only once no handle
        // of ours holds the child's side open.
        for &handle in &inherit {
            set_inheritable(handle, false);
        }
        if ok { Ok(()) } else { Err(error) }
    };
    drop(attributes);
    created.map_err(|error| match error {
        ERROR_FILE_NOT_FOUND | ERROR_PATH_NOT_FOUND => Refused::from(NOT_FOUND),
        error => unavailable(error),
    })?;
    // SAFETY: Fresh handles `CreateProcessW` gave us.
    let process = unsafe { OwnedHandle::from_raw_handle(info.hProcess) };
    drop(unsafe { OwnedHandle::from_raw_handle(info.hThread) });

    let stdout_ours = stdout.ours;
    let stderr_ours = stderr_pipe.map(|p| p.ours);
    let stdin_ours = stdin.map(|p| p.ours);
    // Our ends complete on the reactor. Should that fail, returning drops
    // the child's job, which ends it. The child's ends close as this
    // function returns, with the NUL device handles.
    for handle in [
        Some(&stdout_ours),
        stderr_ours.as_ref(),
        stdin_ours.as_ref(),
    ]
    .into_iter()
    .flatten()
    {
        reactor()
            .associate(handle.as_raw_handle())
            .map_err(unavailable)?;
    }
    Ok(Launched {
        process,
        job,
        stdin: stdin_ours,
        stdout: Some(stdout_ours),
        stderr: stderr_ours,
        pipes: Pipes::new(consumer, stderr),
    })
}

pub(super) fn unavailable(error: u32) -> Refused {
    Refused {
        code: UNAVAILABLE,
        detail: Some(error),
    }
}

fn set_inheritable(handle: HANDLE, on: bool) -> bool {
    // SAFETY: Changes a flag of a handle we own.
    unsafe { SetHandleInformation(handle, HANDLE_FLAG_INHERIT, u32::from(on)) != 0 }
}

/// The NUL device, opened for the child, not inheritable until the launch.
fn nul_device(access: u32) -> Result<OwnedHandle, u32> {
    open_client(OsStr::new("NUL"), access)
}

fn open_client(name: &OsStr, access: u32) -> Result<OwnedHandle, u32> {
    let name = wide(name);
    let attributes = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: null_mut(),
        bInheritHandle: 0,
    };
    // SAFETY: A NUL-terminated name; the handle is ours.
    let handle = unsafe {
        CreateFileW(
            name.as_ptr(),
            access,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            &attributes,
            OPEN_EXISTING,
            FILE_ATTRIBUTE_NORMAL,
            null_mut(),
        )
    };
    if handle == INVALID_HANDLE_VALUE {
        return Err(last_error());
    }
    // SAFETY: A fresh handle we own.
    Ok(unsafe { OwnedHandle::from_raw_handle(handle) })
}

/// A self-contained Win32 `SECURITY_DESCRIPTOR` whose DACL grants access only
/// to the current process's user SID.
struct UserOnlySd {
    sd: Box<SECURITY_DESCRIPTOR>,
    /// Backing storage referenced by `sd`'s DACL pointer; never moved or mutated.
    _acl: Box<[u32]>,
}

// SAFETY: Immutable after construction; Win32 reads the security descriptor
// concurrently across threads.
unsafe impl Send for UserOnlySd {}
// SAFETY: as above.
unsafe impl Sync for UserOnlySd {}

fn query_token_info(
    token: HANDLE,
    class: windows_sys::Win32::Security::TOKEN_INFORMATION_CLASS,
) -> Result<Vec<usize>, u32> {
    let mut needed = 0u32;
    // SAFETY: Querying required buffer size for `class`.
    unsafe { GetTokenInformation(token, class, null_mut(), 0, &mut needed) };
    if needed == 0 {
        return Err(last_error());
    }
    let mut buf = vec![0usize; (needed as usize).div_ceil(size_of::<usize>())];
    // SAFETY: `buf` is pointer-aligned and at least `needed` bytes.
    let ok =
        unsafe { GetTokenInformation(token, class, buf.as_mut_ptr().cast(), needed, &mut needed) };
    if ok == 0 { Err(last_error()) } else { Ok(buf) }
}

impl UserOnlySd {
    fn current_user() -> Result<Self, u32> {
        let mut raw_token: HANDLE = null_mut();
        // SAFETY: Queries the current process token for `TokenUser` (and any
        // restricted / AppContainer SIDs on a sandboxed process token).
        if unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut raw_token) } == 0 {
            return Err(last_error());
        }
        // SAFETY: Fresh handle owned by us; closed on drop.
        let token = unsafe { OwnedHandle::from_raw_handle(raw_token) };

        let user_buf = query_token_info(token.as_raw_handle(), TokenUser)?;
        // SAFETY: `GetTokenInformation(TokenUser)` populated a valid `TOKEN_USER`.
        let user_sid = unsafe { (*(user_buf.as_ptr().cast::<TOKEN_USER>())).User.Sid };
        if user_sid.is_null() {
            return Err(ERROR_GEN_FAILURE);
        }

        let mut sids: Vec<PSID> = vec![user_sid];
        // Under a restricted token or AppContainer, `SeAccessCheck` requires an
        // ACE matching the token's own restricted / AppContainer SIDs in
        // addition to `TokenUser`. On a normal user process neither is present,
        // leaving only the single `TokenUser` ACE.
        let restricted_buf = query_token_info(token.as_raw_handle(), TokenRestrictedSids).ok();
        if let Some(buf) = &restricted_buf {
            // SAFETY: `GetTokenInformation(TokenRestrictedSids)` populated `TOKEN_GROUPS`.
            let groups = unsafe { &*(buf.as_ptr().cast::<TOKEN_GROUPS>()) };
            let count = groups.GroupCount as usize;
            // SAFETY: `Groups` holds `count` contiguous `SID_AND_ATTRIBUTES` entries.
            let entries = unsafe { std::slice::from_raw_parts(groups.Groups.as_ptr(), count) };
            for entry in entries {
                if !entry.Sid.is_null() {
                    sids.push(entry.Sid);
                }
            }
        }
        let appcontainer_buf = query_token_info(token.as_raw_handle(), TokenAppContainerSid).ok();
        if let Some(buf) = &appcontainer_buf {
            // SAFETY: `GetTokenInformation(TokenAppContainerSid)` populated `TOKEN_APPCONTAINER_INFORMATION`.
            let info = unsafe { &*(buf.as_ptr().cast::<TOKEN_APPCONTAINER_INFORMATION>()) };
            if !info.TokenAppContainer.is_null() {
                sids.push(info.TokenAppContainer);
            }
        }

        let ace_overhead = size_of::<ACCESS_ALLOWED_ACE>() - size_of::<u32>();
        let mut acl_bytes = size_of::<ACL>();
        for &sid in &sids {
            // SAFETY: Each `sid` came from `GetTokenInformation` and stays alive
            // in `user_buf` / `restricted_buf` / `appcontainer_buf`.
            acl_bytes += ace_overhead + unsafe { GetLengthSid(sid) } as usize;
        }
        acl_bytes = (acl_bytes + 3) & !3;
        let mut acl = vec![0u32; acl_bytes / size_of::<u32>()].into_boxed_slice();
        let acl_ptr: *mut ACL = acl.as_mut_ptr().cast();
        // SAFETY: `acl` is DWORD-aligned and `acl_bytes` bytes long.
        if unsafe { InitializeAcl(acl_ptr, acl_bytes as u32, ACL_REVISION) } == 0 {
            return Err(last_error());
        }
        for &sid in &sids {
            // SAFETY: `acl_ptr` is initialized and sized for all ACEs in `sids`.
            // Use concrete `FILE_ALL_ACCESS` (not `GENERIC_ALL`): explicit ACEs on
            // a named pipe's security descriptor are checked directly against
            // file-specific access masks (`FILE_READ_DATA`, `FILE_WRITE_DATA`, etc.).
            if unsafe { AddAccessAllowedAce(acl_ptr, ACL_REVISION, FILE_ALL_ACCESS, sid) } == 0 {
                return Err(last_error());
            }
        }
        let mut sd = Box::new(SECURITY_DESCRIPTOR::default());
        let sd_ptr: *mut c_void = (&raw mut *sd).cast();
        // SAFETY: Initializing our owned `SECURITY_DESCRIPTOR`.
        if unsafe { InitializeSecurityDescriptor(sd_ptr, SECURITY_DESCRIPTOR_REVISION) } == 0 {
            return Err(last_error());
        }
        // SAFETY: `acl` lives inside `UserOnlySd` on the heap for as long as `sd`.
        if unsafe { SetSecurityDescriptorDacl(sd_ptr, 1, acl_ptr, 0) } == 0 {
            return Err(last_error());
        }
        Ok(UserOnlySd { sd, _acl: acl })
    }

    fn as_ptr(&self) -> *mut c_void {
        (&raw const *self.sd).cast_mut().cast()
    }
}

static PIPE_SD: LazyLock<Result<UserOnlySd, u32>> = LazyLock::new(UserOnlySd::current_user);

/// Maximum attempts to generate a non-colliding CSPRNG pipe name.
const PIPE_NAME_ATTEMPTS: usize = 8;

/// One pipe between the host and a child: our end overlapped, the
/// child's synchronous.
pub(super) struct Pipe {
    pub(super) ours: OwnedHandle,
    pub(super) child: OwnedHandle,
}

fn random_pipe_name() -> Result<String, u32> {
    let mut entropy = [0u8; 16];
    if !crate::win32::crypto::random(&mut entropy) {
        return Err(ERROR_GEN_FAILURE);
    }
    Ok(format!(
        r"\\.\pipe\roc-cmd-{}-{:032x}",
        std::process::id(),
        u128::from_ne_bytes(entropy)
    ))
}

impl Pipe {
    /// The child writes, we read.
    pub(super) fn inbound() -> Result<Self, u32> {
        Self::new(PIPE_ACCESS_INBOUND, GENERIC_WRITE)
    }

    /// We write, the child reads.
    pub(super) fn outbound() -> Result<Self, u32> {
        Self::new(PIPE_ACCESS_OUTBOUND, GENERIC_READ)
    }

    fn new(direction: u32, child_access: u32) -> Result<Self, u32> {
        Self::new_with_names(direction, child_access, random_pipe_name)
    }

    fn new_with_names(
        direction: u32,
        child_access: u32,
        mut next_name: impl FnMut() -> Result<String, u32>,
    ) -> Result<Self, u32> {
        let sd = PIPE_SD.as_ref().map_err(|&error| error)?;
        let sa = SECURITY_ATTRIBUTES {
            nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: sd.as_ptr(),
            bInheritHandle: 0,
        };
        for attempt in 0..PIPE_NAME_ATTEMPTS {
            let name = next_name()?;
            let wide_name = wide(OsStr::new(&name));
            // SAFETY: A NUL-terminated name and valid `SECURITY_ATTRIBUTES`
            // restricting access to the current user SID. One instance, created
            // first by us (`FILE_FLAG_FIRST_PIPE_INSTANCE`), local clients only.
            let ours = unsafe {
                CreateNamedPipeW(
                    wide_name.as_ptr(),
                    direction | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
                    PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                    1,
                    PIPE_BUFFER,
                    PIPE_BUFFER,
                    0,
                    &sa,
                )
            };
            if ours == INVALID_HANDLE_VALUE {
                let error = last_error();
                if matches!(
                    error,
                    ERROR_ACCESS_DENIED | ERROR_PIPE_BUSY | ERROR_ALREADY_EXISTS
                ) && attempt + 1 < PIPE_NAME_ATTEMPTS
                {
                    continue;
                }
                return Err(error);
            }
            // SAFETY: A fresh handle we own.
            let ours = unsafe { OwnedHandle::from_raw_handle(ours) };
            let child = open_client(OsStr::new(&name), child_access)?;
            return Ok(Pipe { ours, child });
        }
        Err(ERROR_ACCESS_DENIED)
    }
}

/// A `PROC_THREAD_ATTRIBUTE_LIST`, in memory we own.
pub(super) struct Attributes {
    memory: Vec<usize>,
}

impl Attributes {
    pub(super) fn new(count: u32) -> Result<Self, u32> {
        let mut size = 0usize;
        // SAFETY: Asking for the size only.
        unsafe { InitializeProcThreadAttributeList(null_mut(), count, 0, &mut size) };
        let mut memory = vec![0usize; size.div_ceil(size_of::<usize>())];
        // SAFETY: `memory` holds at least `size` bytes, pointer-aligned.
        let ok = unsafe {
            InitializeProcThreadAttributeList(memory.as_mut_ptr().cast(), count, 0, &mut size)
        };
        if ok == 0 {
            return Err(last_error());
        }
        Ok(Attributes { memory })
    }

    pub(super) fn as_ptr(&mut self) -> *mut core::ffi::c_void {
        self.memory.as_mut_ptr().cast()
    }

    /// Set `attribute` to the handles in `values`, which must outlive the
    /// list's use by `CreateProcessW`.
    pub(super) fn set(&mut self, attribute: u32, values: &[HANDLE]) -> Result<(), u32> {
        // SAFETY: `values` outlives the list's use; the size is in bytes.
        let ok = unsafe {
            UpdateProcThreadAttribute(
                self.as_ptr(),
                0,
                attribute as usize,
                values.as_ptr().cast(),
                std::mem::size_of_val(values),
                null_mut(),
                null(),
            )
        };
        if ok == 0 { Err(last_error()) } else { Ok(()) }
    }
}

impl Drop for Attributes {
    fn drop(&mut self) {
        // SAFETY: The list was initialised by `new`.
        unsafe { DeleteProcThreadAttributeList(self.as_ptr()) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows_sys::Win32::Security::{GetSecurityDescriptorDacl, IsValidSecurityDescriptor};

    #[test]
    fn pipe_security_descriptor_is_valid_with_explicit_dacl() {
        let sd = UserOnlySd::current_user().expect("build current-user SD");
        // SAFETY: `sd.as_ptr()` is a valid initialized `SECURITY_DESCRIPTOR`.
        assert_ne!(unsafe { IsValidSecurityDescriptor(sd.as_ptr()) }, 0);
        let mut present = 0i32;
        let mut dacl: *mut ACL = null_mut();
        let mut defaulted = 1i32;
        // SAFETY: Inspecting our own security descriptor's DACL.
        let ok = unsafe {
            GetSecurityDescriptorDacl(sd.as_ptr(), &mut present, &mut dacl, &mut defaulted)
        };
        assert_ne!(ok, 0);
        assert_ne!(present, 0, "DACL must be present");
        assert!(
            !dacl.is_null(),
            "DACL must be non-null (not Everyone full access)"
        );
        assert_eq!(defaulted, 0, "DACL must be explicitly set");
        // SAFETY: `dacl` points to our valid ACL.
        let ace_count = unsafe { (*dacl).AceCount };
        assert!(
            ace_count >= 1,
            "DACL must grant access to at least current user SID"
        );
    }

    #[test]
    fn random_pipe_names_have_128_bit_hex_suffix_and_retry_on_collision() {
        let a = random_pipe_name().unwrap();
        let b = random_pipe_name().unwrap();
        assert_ne!(a, b);
        let suffix = a.rsplit('-').next().unwrap();
        assert_eq!(suffix.len(), 32);
        assert!(suffix.bytes().all(|c| c.is_ascii_hexdigit()));

        // Squat on one pipe name, then verify `Pipe::new_with_names` retries
        // on `ERROR_ACCESS_DENIED` and succeeds with the next random name.
        let squatted = random_pipe_name().unwrap();
        let squatted_wide = wide(OsStr::new(&squatted));
        // SAFETY: Opening a temporary named pipe instance to force collision.
        let holder = unsafe {
            CreateNamedPipeW(
                squatted_wide.as_ptr(),
                PIPE_ACCESS_INBOUND | FILE_FLAG_FIRST_PIPE_INSTANCE,
                PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                1,
                PIPE_BUFFER,
                PIPE_BUFFER,
                0,
                null(),
            )
        };
        assert_ne!(holder, INVALID_HANDLE_VALUE);
        // SAFETY: Owned handle closed on drop.
        let _holder = unsafe { OwnedHandle::from_raw_handle(holder) };

        let mut calls = 0usize;
        let pipe = Pipe::new_with_names(PIPE_ACCESS_INBOUND, GENERIC_WRITE, || {
            calls += 1;
            if calls == 1 {
                Ok(squatted.clone())
            } else {
                random_pipe_name()
            }
        });
        assert!(
            pipe.is_ok(),
            "pipe creation should retry past collision: {:?}",
            pipe.err()
        );
        assert_eq!(calls, 2);
    }

    #[test]
    fn whole_file_bounds_require_authoritative_size_match() {
        // Spoofed wire size (5 == 5) on a 10-byte file must be rejected.
        assert!(!check_whole_file_bounds(10, 0, 5, 5));
        // Slice of a 10-byte file must be rejected.
        assert!(!check_whole_file_bounds(10, 1, 9, 10));
        // Wire size mismatch must be rejected.
        assert!(!check_whole_file_bounds(10, 0, 10, 5));
        // Exact whole file matching authoritative entry.size succeeds.
        assert!(check_whole_file_bounds(10, 0, 10, 10));
    }
}
