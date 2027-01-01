//! Operating-system effects requested by the engine. Only the UI thread delivers turns.

pub(crate) mod arena;
mod audio;
mod bookmarks;
mod cmd;
#[cfg(test)]
mod crawl_bench;
pub(crate) mod devices;
mod file_watch;
mod files;
mod folder_write;
mod folders;
pub(crate) mod handles;
#[cfg(test)]
pub(crate) mod heap;
mod http;
mod images;
mod job_input;
mod label_widths;
mod media_stream;
mod pickers;
mod pool;
mod potato;
pub(crate) mod preempt;
mod reactor;
pub(crate) mod scheduler;
mod sqlite;
mod storage;
mod streams;
mod system;
mod tcp;
mod telemetry;
mod waits;
mod worker_coordinator;
mod workers;

use host_policy::grants::Feature;
use std::cell::Cell;
use std::collections::{BTreeSet, HashMap, VecDeque};
use std::io;
use std::path::{Path, PathBuf};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, OnceLock, mpsc};
use std::time::{Duration, Instant, SystemTime};
use windows_sys::Win32::Foundation::{HWND, POINT};
use windows_sys::Win32::System::Threading::{
    GetCurrentThread, SetThreadPriority, THREAD_PRIORITY_BELOW_NORMAL,
};
use windows_sys::Win32::UI::Shell::{DragAcceptFiles, HDROP};
use windows_sys::Win32::UI::WindowsAndMessaging::IsWindow;

use crate::clipboard;
use crate::media_query::{MediaSnapshot, ParsedMediaQuery};
use crate::observe::{self, Detail, EffectEvent};
use crate::regional::{self, Snapshot, Unsampled};
use crate::spec::effects::{self as spec_effects, Simulated};
use crate::spec::plan::valid_file_name;
use crate::wire::{Declarations, MAX_ENV_VALUE_BYTES, Reader, service_answer};
use crate::work::{self, Span};
use crate::{Event, Result};

pub(crate) use files::{PICK_SAVE_TARGET_KIND, SAVE_FILE_KIND};
pub(crate) use pickers::parse_filters;
pub(crate) use waits::simulation_time;

#[cfg(test)]
const EFFECT_NODE: u32 = u32::MAX;
const MAX_TIMEOUT: u32 = 600_000;
/// An environment snapshot answer: declared facts encoded by `Declarations`.
const ENVIRONMENT_SNAPSHOT: u16 = 31;
/// An environment refresh that could not sample a fact; the one-byte body
/// is the `Unsampled` code naming which fact.
const ENVIRONMENT_UNSAMPLED: u16 = 81;
/// An environment refresh whose sampler outlived its deadline.
const ENVIRONMENT_TIMED_OUT: u16 = 82;
/// An environment refresh the host could not run: its work queue was full
/// or the sampler ended without an answer.
const ENVIRONMENT_REFUSED: u16 = 83;
/// Service kind for subscribing to a declared media query (`Environment.media_kind`).
const MEDIA_SERVICE_KIND: u16 = 16;
/// Answer tag for a media query match update (`Environment.media_answer`).
const MEDIA_ANSWER_TAG: u16 = 22;
/// How long a live environment sampler may run before it times out.
const ENVIRONMENT_TIMEOUT_MS: u32 = 15_000;
/// The upper bound on jobs admitted at once. Live apps reserve one core for
/// the Win32 UI thread; specs can set an explicit `worker_limit` up to this cap.
const WORKER_LIMIT: usize = 32;
/// The effect kind of a Roc worker job.
const WORKER_KIND: u16 = 8;
/// Minimum interval between `Worker.capacity` subscription pushes (at most 4/sec, §3.3).
const CAPACITY_RATE_LIMIT: Duration = Duration::from_millis(250);

fn default_worker_limit() -> usize {
    static LIMIT: OnceLock<usize> = OnceLock::new();
    *LIMIT.get_or_init(|| {
        let cores = std::thread::available_parallelism()
            .map(std::num::NonZeroUsize::get)
            .unwrap_or(4);
        cores.saturating_sub(1).clamp(1, WORKER_LIMIT)
    })
}

fn lower_worker_thread_priority() {
    // SAFETY: `GetCurrentThread` returns a valid pseudo-handle for this
    // background worker thread, and lowering priority cannot fail unsafely.
    unsafe {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);
    }
}
/// The most non-worker effect jobs running at once. A cancelled job gives back
/// its admission slot at once, but a native call that ignores its stop flag
/// keeps its thread until it returns; this bounds those threads.
const MAX_THREADS: usize = 128;
const MAX_QUEUED: usize = 1024;
type Completion = (u64, Arc<Stop>, Outcome);
/// A Save As copy that failed: its owner window and the error to show.
type SaveFailure = (usize, String);
type Job = Box<dyn FnOnce(&Stop, &dyn Fn(Vec<u8>)) -> Outcome + Send>;

/// A job's cancellation: the flag it polls, the blocking native request a
/// cancel closes to wake it, and whether it still holds an admission slot.
#[derive(Default)]
pub(crate) struct Stop {
    flag: AtomicBool,
    abort: std::sync::Mutex<Option<Abort>>,
    slot: AtomicBool,
}

/// A native handle that unblocks its owner's call when closed.
type Abort = (usize, fn(usize));

impl std::ops::Deref for Stop {
    type Target = AtomicBool;

    fn deref(&self) -> &AtomicBool {
        &self.flag
    }
}

impl Stop {
    /// Stop the job: set its flag and close the native request it is
    /// blocked in, so its thread returns instead of waiting out a timeout.
    pub(crate) fn cancel(&self) {
        self.flag.store(true, Ordering::Release);
        let mut abort = self.abort.lock().unwrap();
        if let Some((handle, close)) = abort.take() {
            close(handle);
        }
    }

    /// Let `cancel` close `handle`. Returns false when the job is already
    /// cancelled, and then the caller still owns and closes the handle.
    pub(crate) fn guard(&self, handle: usize, close: fn(usize)) -> bool {
        let mut abort = self.abort.lock().unwrap();
        if self.flag.load(Ordering::Acquire) {
            return false;
        }
        debug_assert!(abort.is_none(), "Stop already guards an active handle");
        *abort = Some((handle, close));
        true
    }

    /// Take the guarded handle back. Returns false when `cancel` already
    /// closed it, and then the caller must not touch it again.
    pub(crate) fn unguard(&self) -> bool {
        self.abort.lock().unwrap().take().is_some()
    }

    fn release(&self, admitted: &AtomicUsize) {
        if self.slot.swap(false, Ordering::AcqRel) {
            admitted.fetch_sub(1, Ordering::AcqRel);
        }
    }
}

type NativeSave = fn(HWND, u64, u64, u64, &str) -> Result<Option<files::SaveJob>>;
type NativeSaveAsk =
    fn(HWND, &str, &[pickers::FileFilter], Option<&str>) -> Result<Option<pickers::Destination>>;
type FolderList = fn(folders::ListRequest, &AtomicBool) -> Outcome;
type FolderOpen = fn(folders::OpenRequest, &AtomicBool) -> Outcome;
type FolderWrite = fn(folder_write::Request, &AtomicBool) -> Outcome;
type CopyText = fn(HWND, &str) -> bool;
type CopyHtml = fn(HWND, &str, &str) -> std::result::Result<(), u8>;
type CopyImage = fn(HWND, u32, u32, &[u8], &[u8]) -> bool;
type DroppedPaths = (Option<POINT>, Vec<PathBuf>);

/// Service kind and answer tags for `Canvas.export_png` (`docs/allocations.adoc`).
pub(crate) const CANVAS_EXPORT_PNG_KIND: u16 = 123;
pub(crate) const CANVAS_EXPORT_PNG_OK_TAG: u16 = 260;
pub(crate) const CANVAS_EXPORT_PNG_ERR_TAG: u16 = 261;

/// Service kind and answer tags for `Clipboard.copy_canvas` / `copy_png_bytes`
/// (`docs/allocations.adoc`).
pub(crate) const CANVAS_COPY_IMAGE_KIND: u16 = 64;
pub(crate) const CANVAS_COPY_IMAGE_OK_TAG: u16 = 262;
pub(crate) const CANVAS_COPY_IMAGE_ERR_TAG: u16 = 263;

#[derive(Clone, Copy)]
struct FileOperations {
    open: fn(HWND, bool, &[pickers::FileFilter]) -> Result<Option<files::Selection>>,
    folder: fn(HWND) -> pickers::FolderChoice,
    save: NativeSave,
    save_ask: NativeSaveAsk,
    run: fn(files::FileTask, &AtomicBool) -> Vec<u8>,
    list: FolderList,
    entries: FolderList,
    subdirectories: FolderList,
    subdirectory: FolderOpen,
    open_file: FolderOpen,
    write: FolderWrite,
    take_drop: fn(HDROP) -> DroppedPaths,
    accept_drops: unsafe extern "system" fn(HWND, i32),
}

thread_local! {
    static FILES: Cell<Option<FileOperations>> = const { Cell::new(None) };
    static WORKER_RUN: Cell<Option<worker_coordinator::WorkerBodyFn>> = const { Cell::new(None) };
    static COPY_TEXT: Cell<Option<CopyText>> = const { Cell::new(None) };
    static COPY_HTML: Cell<Option<CopyHtml>> = const { Cell::new(None) };
    static COPY_IMAGE: Cell<Option<CopyImage>> = const { Cell::new(None) };
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_files() -> u8 {
    crate::grants::register(Feature::Files, install_files)
}

fn install_files() {
    FILES.set(Some(FileOperations {
        open: pickers::open,
        folder: pickers::folder,
        save: |owner, token, start, len, name| {
            files::save(owner, token, start, len, name).or_else(|error| {
                pickers::save_error(owner, &error);
                Ok(None)
            })
        },
        save_ask: pickers::save,
        run: files::FileTask::run,
        list: |request, stop| match request.folder.list(request.limit, &request.after, stop) {
            Ok((files, flags)) => Outcome::Folder { files, flags },
            Err(_) => Outcome::Bytes(folders::list_error(
                folders::FILES_ERROR,
                folders::ListError::Unavailable,
            )),
        },
        entries: |request, stop| match request.folder.list_entries(
            request.limit,
            &request.after,
            stop,
        ) {
            Ok((entries, kinds, flags)) => Outcome::FolderEntries {
                flags,
                kinds,
                entries,
            },
            Err(_) => Outcome::Bytes(folders::list_error(
                folders::CHILDREN_ERROR,
                folders::ListError::Unavailable,
            )),
        },
        subdirectories: |request, stop| match request.folder.list_subdirectories(
            request.limit,
            &request.after,
            stop,
        ) {
            Ok((files, flags)) => Outcome::FolderSubdirectories { files, flags },
            Err(_) => Outcome::Bytes(folders::list_error(
                folders::SUBDIRS_ERROR,
                folders::ListError::Unavailable,
            )),
        },
        subdirectory: |request, stop| match request
            .folder
            .open_subdirectory(&request.rel_path, stop)
        {
            Ok(entry) => Outcome::FolderOpen {
                tag: 47,
                error_tag: 48,
                entry,
            },
            Err(error) => Outcome::Bytes(error.answer(48)),
        },
        open_file: |request, stop| match request.folder.open_file(&request.rel_path, stop) {
            Ok(entry) => Outcome::FolderOpen {
                tag: 49,
                error_tag: 50,
                entry,
            },
            Err(error) => Outcome::Bytes(error.answer(50)),
        },
        write: folder_write::Request::run,
        take_drop: crate::win32::paths_from_drop,
        accept_drops: DragAcceptFiles,
    }));
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_workers() -> u8 {
    crate::grants::register(Feature::Workers, || {
        WORKER_RUN.set(Some(workers::make_request_body));
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_clipboard() -> u8 {
    crate::grants::register(Feature::Clipboard, install_clipboard)
}

fn install_clipboard() {
    COPY_TEXT.set(Some(|owner, text| clipboard::write(owner, text).is_some()));
    COPY_HTML.set(Some(clipboard::write_html));
    COPY_IMAGE.set(Some(|owner, w, h, bgra, png| {
        clipboard::write_image(owner, w, h, bgra, png).is_some()
    }));
}

#[cfg(test)]
fn register_files_for_test() {
    install_files();
}

#[cfg(test)]
fn clear_files_for_test() {
    FILES.set(None);
}

fn file_operations() -> Result<FileOperations> {
    FILES
        .get()
        .ok_or("file operations require Grants.files".into())
}

pub(crate) fn require_file_operations() -> Result<()> {
    file_operations().map(|_| ())
}

#[cfg(test)]
pub(crate) fn register_files_for_tests() {
    install_files();
}

pub(crate) fn is_clipboard_installed() -> bool {
    COPY_TEXT.get().is_some()
}

#[cfg(test)]
pub(crate) fn register_clipboard_for_tests() {
    install_clipboard();
}

pub(crate) struct SaveFileAskRequest {
    owner: HWND,
    id: u64,
    suggested_name: String,
    filters: Vec<pickers::FileFilter>,
    default_extension: Option<String>,
    payload: files::SavePayload,
}

pub(crate) enum ModalDialog {
    Open {
        owner: HWND,
        node: u32,
        handler: u32,
        multiple: bool,
        filters: Vec<pickers::FileFilter>,
    },
    Folder {
        owner: HWND,
        node: u32,
        handler: u32,
    },
    OpenAsk {
        owner: HWND,
        id: u64,
        multiple: bool,
        filters: Vec<pickers::FileFilter>,
    },
    FolderAsk {
        owner: HWND,
        id: u64,
    },
    Save {
        owner: HWND,
        token: u64,
        start: u64,
        len: u64,
        name: String,
    },
    SaveFileAsk(Box<SaveFileAskRequest>),
    PickSaveTargetAsk {
        owner: HWND,
        id: u64,
        suggested_name: String,
        filters: Vec<pickers::FileFilter>,
        default_extension: Option<String>,
    },
    SaveFileButton {
        owner: HWND,
        node: u32,
        handler: u32,
        suggested_name: String,
        filters: Vec<pickers::FileFilter>,
        default_extension: Option<String>,
    },
    SaveError {
        owner: HWND,
        message: String,
    },
    Print {
        owner: HWND,
        id: u64,
        job: crate::print::PreparedPrintJob,
    },
}

pub(crate) struct FileHandles(Vec<u64>);

impl FileHandles {
    pub(crate) fn new(handles: Vec<u64>) -> Self {
        Self(handles)
    }

    pub(crate) fn take(mut self) -> Vec<u64> {
        std::mem::take(&mut self.0)
    }
}

impl std::ops::Deref for FileHandles {
    type Target = [u64];

    fn deref(&self) -> &[u64] {
        &self.0
    }
}

impl Drop for FileHandles {
    fn drop(&mut self) {
        if !self.0.is_empty() {
            files::discard_entries(std::mem::take(&mut self.0));
        }
    }
}

enum SaveFileDialogOutcome {
    Confirmed(Box<(pickers::Destination, files::SavePayload)>),
    Cancelled,
    Unavailable,
}

pub(crate) struct SaveFileModalOutcome {
    id: u64,
    outcome: SaveFileDialogOutcome,
}

pub(crate) enum ModalOutcome {
    Files {
        node: u32,
        handler: u32,
        record: Vec<u8>,
        handles: FileHandles,
    },
    AskFiles {
        id: u64,
        record: Vec<u8>,
        handles: FileHandles,
    },
    Save {
        owner: HWND,
        job: files::SaveJob,
    },
    SaveFileAsk(SaveFileModalOutcome),
    Print {
        id: u64,
        job: crate::print::PreparedPrintJob,
        outcome: crate::print::DialogOutcome,
    },
    Canceled,
}

impl ModalDialog {
    pub(crate) fn ask_id(&self) -> Option<u64> {
        match self {
            Self::OpenAsk { id, .. }
            | Self::FolderAsk { id, .. }
            | Self::PickSaveTargetAsk { id, .. }
            | Self::Print { id, .. } => Some(*id),
            Self::SaveFileAsk(req) => Some(req.id),
            Self::Open { .. }
            | Self::Folder { .. }
            | Self::Save { .. }
            | Self::SaveFileButton { .. }
            | Self::SaveError { .. } => None,
        }
    }

    /// What the user would see, for errors that refuse to show it.
    pub(crate) fn describe(&self) -> &'static str {
        match self {
            Self::Open { .. } | Self::OpenAsk { .. } => "file picker",
            Self::Folder { .. } | Self::FolderAsk { .. } => "folder picker",
            Self::Save { .. }
            | Self::SaveFileAsk(_)
            | Self::PickSaveTargetAsk { .. }
            | Self::SaveFileButton { .. } => "Save As dialog",
            Self::SaveError { .. } => "save error message box",
            Self::Print { .. } => "print dialog",
        }
    }

    /// Run a modal shell dialog on the UI thread with no `App` borrow held,
    /// so paint, resize, timer, and sibling-window messages stay responsive.
    pub(crate) fn run(self) -> Result<ModalOutcome> {
        modal_ui_allowed(self.describe())?;
        if let Self::SaveError { owner, message } = self {
            show_save_error(owner, &message);
            return Ok(ModalOutcome::Canceled);
        }
        if let Self::Print { owner, id, job } = self {
            let outcome = crate::print::open_dialog_via_vtable(owner, &job)
                .unwrap_or(crate::print::DialogOutcome::PrinterUnavailable);
            return Ok(ModalOutcome::Print { id, job, outcome });
        }
        let operations = file_operations()?;
        match self {
            Self::Open {
                owner,
                node,
                handler,
                multiple,
                filters,
            } => {
                let selection = (operations.open)(owner, multiple, &filters)?;
                Ok(match selection.and_then(files::selection_record) {
                    Some((record, handles)) => ModalOutcome::Files {
                        node,
                        handler,
                        record,
                        handles: FileHandles(handles),
                    },
                    None => ModalOutcome::Canceled,
                })
            }
            Self::Folder {
                owner,
                node,
                handler,
            } => {
                let entry = match (operations.folder)(owner) {
                    pickers::FolderChoice::Chosen(entry) => Some(entry),
                    pickers::FolderChoice::Refused => None,
                    pickers::FolderChoice::Canceled => return Ok(ModalOutcome::Canceled),
                };
                let (record, handles) = files::folder_record(entry);
                Ok(ModalOutcome::Files {
                    node,
                    handler,
                    record,
                    handles: FileHandles(handles),
                })
            }
            Self::OpenAsk {
                owner,
                id,
                multiple,
                filters,
            } => Ok(match (operations.open)(owner, multiple, &filters) {
                Ok(Some(selection)) if selection.requested == 0 => ModalOutcome::AskFiles {
                    id,
                    record: service_answer(true, 76, 0, &[]),
                    handles: FileHandles(Vec::new()),
                },
                Ok(Some(selection)) => match files::selection_record(selection) {
                    Some((body, handles)) => ModalOutcome::AskFiles {
                        id,
                        record: service_answer(true, 75, handles.len(), &body),
                        handles: FileHandles(handles),
                    },
                    None => ModalOutcome::AskFiles {
                        id,
                        record: service_answer(true, 77, 0, &[]),
                        handles: FileHandles(Vec::new()),
                    },
                },
                Ok(None) => ModalOutcome::AskFiles {
                    id,
                    record: service_answer(true, 76, 0, &[]),
                    handles: FileHandles(Vec::new()),
                },
                Err(_) => ModalOutcome::AskFiles {
                    id,
                    record: service_answer(true, 77, 0, &[]),
                    handles: FileHandles(Vec::new()),
                },
            }),
            Self::FolderAsk { owner, id } => Ok(match (operations.folder)(owner) {
                pickers::FolderChoice::Chosen(entry) => {
                    let mut body = Vec::new();
                    match files::mint_entries(vec![entry], &mut body) {
                        Some(handles) => ModalOutcome::AskFiles {
                            id,
                            record: service_answer(true, 78, handles.len(), &body),
                            handles: FileHandles(handles),
                        },
                        None => ModalOutcome::AskFiles {
                            id,
                            record: service_answer(true, 80, 0, &[]),
                            handles: FileHandles(Vec::new()),
                        },
                    }
                }
                pickers::FolderChoice::Canceled => ModalOutcome::AskFiles {
                    id,
                    record: service_answer(true, 79, 0, &[]),
                    handles: FileHandles(Vec::new()),
                },
                pickers::FolderChoice::Refused => ModalOutcome::AskFiles {
                    id,
                    record: service_answer(true, 80, 0, &[]),
                    handles: FileHandles(Vec::new()),
                },
            }),
            Self::Save {
                owner,
                token,
                start,
                len,
                name,
            } => Ok(match (operations.save)(owner, token, start, len, &name)? {
                Some(job) => ModalOutcome::Save { owner, job },
                None => ModalOutcome::Canceled,
            }),
            Self::SaveFileAsk(req) => {
                let SaveFileAskRequest {
                    owner,
                    id,
                    suggested_name,
                    filters,
                    default_extension,
                    payload,
                } = *req;
                let outcome = match (operations.save_ask)(
                    owner,
                    &suggested_name,
                    &filters,
                    default_extension.as_deref(),
                ) {
                    Ok(Some(destination)) => {
                        SaveFileDialogOutcome::Confirmed(Box::new((destination, payload)))
                    }
                    Ok(None) => SaveFileDialogOutcome::Cancelled,
                    Err(_) => SaveFileDialogOutcome::Unavailable,
                };
                Ok(ModalOutcome::SaveFileAsk(SaveFileModalOutcome {
                    id,
                    outcome,
                }))
            }
            Self::PickSaveTargetAsk {
                owner,
                id,
                suggested_name,
                filters,
                default_extension,
            } => {
                let outcome = (operations.save_ask)(
                    owner,
                    &suggested_name,
                    &filters,
                    default_extension.as_deref(),
                );
                let (record, handles) = match outcome {
                    Ok(Some(destination)) => {
                        let entry = files::Entry::from_save_target(
                            files::SaveTargetState::Destination(destination),
                            false,
                        );
                        match files::pick_save_target_chosen_answer(entry) {
                            Some((rec, h)) => (rec, h),
                            None => (
                                files::pick_save_target_err_answer(
                                    files::PickSaveFileError::Unavailable,
                                ),
                                Vec::new(),
                            ),
                        }
                    }
                    Ok(None) => (files::pick_save_target_cancelled_answer(), Vec::new()),
                    Err(_) => (
                        files::pick_save_target_err_answer(files::PickSaveFileError::Unavailable),
                        Vec::new(),
                    ),
                };
                Ok(ModalOutcome::AskFiles {
                    id,
                    record,
                    handles: FileHandles(handles),
                })
            }
            Self::SaveFileButton {
                owner,
                node,
                handler,
                suggested_name,
                filters,
                default_extension,
            } => {
                let (record, handles) = match (operations.save_ask)(
                    owner,
                    &suggested_name,
                    &filters,
                    default_extension.as_deref(),
                ) {
                    Ok(Some(destination)) => {
                        let entry = files::Entry::from_save_target(
                            files::SaveTargetState::Destination(destination),
                            true,
                        );
                        files::save_target_button_record(
                            Some(entry),
                            files::PickSaveFileError::Unavailable as u32,
                        )
                    }
                    Ok(None) => files::save_target_button_record(None, 0),
                    Err(_) => files::save_target_button_record(
                        None,
                        files::PickSaveFileError::Unavailable as u32,
                    ),
                };
                Ok(ModalOutcome::Files {
                    node,
                    handler,
                    record,
                    handles: FileHandles(handles),
                })
            }
            Self::SaveError { .. } | Self::Print { .. } => unreachable!(),
        }
    }
}

#[cfg(test)]
thread_local! {
    static MODAL_UI_OPT_IN: Cell<bool> = const { Cell::new(false) };
}

/// The one gate in front of every real modal shell UI: the file, folder, and
/// Save As pickers and the save-error message box. A spec run never shows
/// one, since nobody is there to answer it. A unit test panics unless it
/// opted in with [`allow_modal_ui_for_test`], so a stray dialog fails loudly
/// instead of blocking the test binary forever.
pub(crate) fn modal_ui_allowed(what: &str) -> Result<()> {
    #[cfg(test)]
    if !MODAL_UI_OPT_IN.get() {
        if std::thread::panicking() {
            return Err(format!("real modal UI in unit test: {what}"));
        }
        panic!("real modal UI in unit test: {what}");
    }
    if crate::spec_active() {
        return Err(format!(
            "a spec run reached a native {what};              answer pickers with (files …) or (folder …) instead"
        ));
    }
    Ok(())
}

/// Lets real modal UI show on this thread until the guard drops. Only a
/// test that drives the shell dialog itself (and is `#[ignore]`d) uses it.
#[cfg(test)]
#[must_use]
pub(crate) fn allow_modal_ui_for_test() -> ModalUiOptIn {
    MODAL_UI_OPT_IN.set(true);
    ModalUiOptIn(())
}

#[cfg(test)]
pub(crate) struct ModalUiOptIn(());

#[cfg(test)]
impl Drop for ModalUiOptIn {
    fn drop(&mut self) {
        MODAL_UI_OPT_IN.set(false);
    }
}

fn show_save_error(owner: HWND, message: &str) {
    if let Err(refused) = modal_ui_allowed("save error message box") {
        eprintln!("{refused}: {message}");
        return;
    }
    // The owner may have closed while the copy ran; an unowned
    // message box still tells the user the file was not saved.
    // SAFETY: IsWindow accepts any handle value, including stale ones.
    let live = unsafe { IsWindow(owner) } != 0;
    pickers::save_error(if live { owner } else { null_mut() }, message);
}

pub(crate) fn take_drop(drop: HDROP) -> Option<DroppedPaths> {
    FILES.get().map(|files| (files.take_drop)(drop))
}

pub(crate) fn accept_drops(window: HWND, accept: bool) {
    if let Some(files) = FILES.get() {
        // SAFETY: The caller supplies its own live app window on the UI thread.
        unsafe { (files.accept_drops)(window, i32::from(accept)) };
    }
}

struct WorkOptions {
    timeout: u32,
    /// The answer delivered when `timeout` expires; unused without one.
    timed_out: Vec<u8>,
    finish_on_cancel: bool,
    unavailable: Vec<u8>,
}

fn system_options(timeout: u32, failure: fn(u8) -> Vec<u8>) -> WorkOptions {
    WorkOptions {
        timeout,
        timed_out: failure(system::TIMED_OUT),
        finish_on_cancel: false,
        unavailable: failure(system::REFUSED),
    }
}

fn save_file_options() -> WorkOptions {
    WorkOptions {
        timeout: 0,
        timed_out: Vec::new(),
        finish_on_cancel: false,
        unavailable: files::save_file_err_answer(files::SaveFileError::Refused),
    }
}

fn resolve_spec_save_path(
    output_root: &Path,
    raw_path: &str,
) -> std::result::Result<PathBuf, files::SaveFileError> {
    use std::path::Component;

    if raw_path.is_empty() {
        return Err(files::SaveFileError::InvalidName);
    }
    let candidate = Path::new(raw_path);
    if candidate.is_absolute() {
        return Ok(candidate.to_path_buf());
    }
    if candidate
        .components()
        .any(|part| !matches!(part, Component::Normal(_) | Component::CurDir))
    {
        return Err(files::SaveFileError::InvalidName);
    }
    let saved_root = output_root.join("saved");
    let dest = saved_root.join(candidate);
    if let Some(parent) = dest.parent() {
        std::fs::create_dir_all(parent).map_err(|err| files::classify_save_io_error(&err))?;
    }
    Ok(dest)
}

fn resolve_spec_pick_save_path(output_root: &Path, raw_path: &str) -> Option<(PathBuf, bool)> {
    use std::path::Component;

    if raw_path.is_empty() {
        return None;
    }
    let candidate = Path::new(raw_path);
    let (dest, create_parent) = if candidate.is_absolute() {
        (candidate.to_path_buf(), false)
    } else if candidate
        .components()
        .any(|part| !matches!(part, Component::Normal(_) | Component::CurDir))
    {
        return None;
    } else {
        (output_root.join("saved").join(candidate), true)
    };
    let leaf = dest.file_name()?.to_str()?;
    valid_file_name(leaf).then_some((dest, create_parent))
}

/// A folder listing (`error_tag` 41 or 52) answers its own timeout and
/// refusal codes.
fn folder_list_options(error_tag: u16) -> WorkOptions {
    WorkOptions {
        timeout: folders::TIMEOUT_MS,
        timed_out: folders::list_error(error_tag, folders::ListError::TimedOut),
        finish_on_cancel: false,
        unavailable: folders::list_error(error_tag, folders::ListError::Refused),
    }
}

/// A relative open (`error_tag` 48 or 50) answers its own timeout and
/// refusal codes.
fn folder_open_options(error_tag: u16) -> WorkOptions {
    WorkOptions {
        timeout: folders::TIMEOUT_MS,
        timed_out: folders::OpenError::TimedOut.answer(error_tag),
        finish_on_cancel: false,
        unavailable: folders::OpenError::Refused.answer(error_tag),
    }
}

/// Reopening a bookmark answers its own timeout and refusal codes.
fn bookmark_open_options() -> WorkOptions {
    WorkOptions {
        timeout: bookmarks::OPEN_TIMEOUT_MS,
        timed_out: bookmarks::open_bookmark_err(bookmarks::BOOKMARK_TIMED_OUT),
        finish_on_cancel: false,
        unavailable: bookmarks::open_bookmark_err(bookmarks::BOOKMARK_REFUSED),
    }
}

/// Opening a path answers its own timeout and refusal codes through `error`,
/// the folder or file path error answer.
fn path_open_options(error: fn(u8) -> Vec<u8>) -> WorkOptions {
    WorkOptions {
        timeout: bookmarks::OPEN_TIMEOUT_MS,
        timed_out: error(bookmarks::PATH_TIMED_OUT),
        finish_on_cancel: false,
        unavailable: error(bookmarks::PATH_REFUSED),
    }
}

struct Queued {
    id: u64,
    kind: u16,
    cancelled: Arc<Stop>,
    options: WorkOptions,
    run: Job,
}

struct CapacitySub {
    last_sent: scheduler::Capacity,
    last_sent_at: Instant,
}

enum Outcome {
    Bytes(Vec<u8>),
    Progress(Vec<u8>),
    Audio(audio::Lease),
    Raster(Arc<crate::raster::Pixels>),
    Work {
        output: Vec<u8>,
        files: Vec<workers::Answered>,
    },
    Folder {
        flags: u8,
        files: Vec<files::Entry>,
    },
    FolderEntries {
        flags: u8,
        kinds: Vec<u8>,
        entries: Vec<files::Entry>,
    },
    FolderSubdirectories {
        flags: u8,
        files: Vec<files::Entry>,
    },
    FolderOpen {
        tag: u16,
        error_tag: u16,
        entry: files::Entry,
    },
    Entry {
        tag: u16,
        entry: files::Entry,
        unavailable: Vec<u8>,
    },
    FolderWrite {
        tag: u16,
        entry: files::Entry,
        reservation: files::HandleReservation,
    },
}

struct Timer {
    next: Instant,
    interval: Duration,
    recurring: bool,
}

struct Flight {
    cancelled: Arc<Stop>,
    deadline: Option<(Instant, Vec<u8>)>,
    finish_on_cancel: bool,
    delivers: bool,
}

pub(crate) struct SpecOptions {
    pub(crate) storage: PathBuf,
    pub(crate) output: PathBuf,
    pub(crate) local: Vec<(String, String)>,
    pub(crate) session: Vec<(String, String)>,
    pub(crate) env: Vec<(String, String)>,
    pub(crate) initial_time: i64,
    pub(crate) live_time: bool,
    pub(crate) live_http: bool,
    pub(crate) live_entropy: bool,
    pub(crate) regional: crate::spec::regional::Regional,
    pub(crate) machine_id: Option<String>,
    pub(crate) worker_limit: usize,
    pub(crate) launch_url: Option<String>,
    pub(crate) launch_files: Vec<PathBuf>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum StubSaveFileOutcome {
    SaveAt(String),
    Cancel,
}

pub(crate) struct SpecState {
    pub(crate) options: SpecOptions,
    pub(crate) simulated: Simulated,
    pub(crate) clipboard_writes: usize,
    pub(crate) clipboard_text: String,
    pub(crate) clipboard_html_writes: usize,
    pub(crate) clipboard_html: String,
    pub(crate) clipboard_busy: bool,
    pub(crate) clipboard_image_writes: usize,
    pub(crate) clipboard_image_png: Vec<u8>,
    pub(crate) clipboard_seq: u32,
    pub(crate) clipboard_has_text: bool,
    pub(crate) clipboard_owner_app: Option<String>,
    pub(crate) clipboard_image_pixels: Option<Arc<crate::raster::Pixels>>,
    pub(crate) notifications: crate::notifications::VirtualNotificationSink,
    pub(crate) printer: crate::print::SpecPrinter,
    pub(crate) save_file_queue: VecDeque<StubSaveFileOutcome>,
}

impl SpecState {
    fn new(options: SpecOptions) -> Self {
        let mut simulated = Simulated::default();
        simulated.now = options.initial_time;
        crate::spec::io::simulate_job_inputs(
            !options.live_time,
            !options.live_entropy,
            simulated.now,
            simulated.mono,
        );
        Self {
            options,
            simulated,
            clipboard_writes: 0,
            clipboard_text: String::new(),
            clipboard_html_writes: 0,
            clipboard_html: String::new(),
            clipboard_busy: false,
            clipboard_image_writes: 0,
            clipboard_image_png: Vec::new(),
            clipboard_seq: 0,
            clipboard_has_text: false,
            clipboard_owner_app: None,
            clipboard_image_pixels: None,
            notifications: crate::notifications::VirtualNotificationSink::default(),
            printer: crate::print::SpecPrinter::default(),
            save_file_queue: VecDeque::new(),
        }
    }
}

/// One active `Engine.media_changes` subscription (service kind 16).
struct MediaSub {
    parsed: ParsedMediaQuery,
    last_sent: bool,
}

pub(crate) struct Effects {
    /// The epoch of `System.monotonic`'s marks: the process's, which a
    /// job's `System.monotonic_ms!` shares (N5).
    started: Instant,
    declarations: Declarations,
    /// The HTTP origins sealed by the startup pass.
    http_policy: host_policy::http::Policy,
    send: mpsc::Sender<Event>,
    complete: mpsc::Sender<Completion>,
    completed: mpsc::Receiver<Completion>,
    flights: HashMap<u64, Flight>,
    /// Jobs running on effect threads, cancelled or not.
    running: Arc<AtomicUsize>,
    /// Non-worker effect jobs holding an admission slot: started and neither
    /// finished nor cancelled.
    admitted: Arc<AtomicUsize>,
    /// Dedicated Roc worker coordinator (lazy; spawns zero worker threads until
    /// a worker job actually runs).
    workers: Option<worker_coordinator::WorkerCoordinator>,
    /// Active `Worker.capacity` subscriptions (kind 23, rate-limited <= 4/sec).
    capacity_subs: HashMap<u64, CapacitySub>,
    /// Current live window & OS media snapshot for Boot Section 6 and kind-16 subscriptions.
    media_snapshot: MediaSnapshot,
    /// Active `Engine.media_changes` subscriptions (kind 16, edge-triggered only).
    media_subs: HashMap<u64, MediaSub>,
    /// Active `Notifications.events` subscriptions (kind 211).
    notification_subs: BTreeSet<u64>,
    /// Active `SingleInstance.activations` subscriptions (kind 224).
    single_instance_subs: BTreeSet<u64>,
    /// Active `Clipboard.watch_changes` subscriptions (kind 262).
    clipboard_watch_subs: BTreeSet<u64>,
    /// Message-only pump HWND used for `AddClipboardFormatListener` / `OpenClipboard`.
    clipboard_hwnd: HWND,
    /// Whether `AddClipboardFormatListener` is currently registered on `clipboard_hwnd`.
    clipboard_listener_active: bool,
    /// Application display name used for unpackaged AUMID registration.
    display_name: String,
    /// The delivery queues of open streaming requests (kind 184).
    streams: streams::Streams,
    audio: audio::Pump,
    device_watches: devices::Watches,
    file_watches: file_watch::Watches,
    telemetry: telemetry::Pump,
    timers: HashMap<u64, Timer>,
    session: HashMap<String, String>,
    env: HashMap<String, String>,
    local: Option<storage::Store>,
    bookmarks: Option<bookmarks::Store>,
    /// Save As copies running off the UI thread, and their failures.
    saving: Arc<AtomicUsize>,
    saved: (mpsc::Sender<SaveFailure>, mpsc::Receiver<SaveFailure>),
    /// Join handles for the copies, so exit waits for each destination to
    /// be written in full instead of leaving it truncated.
    save_threads: Vec<std::thread::JoinHandle<()>>,
    queued: VecDeque<Queued>,
    /// Currently open modal picker ask `(id, cancelled)`, so opcode 14 can
    /// suppress its delivery and discard any minted handles when it returns.
    active_modal_ask: Option<(u64, bool)>,
    spec: Option<SpecState>,
    /// The request `start` is serving, `(id, kind)`, so `spawn` knows the
    /// kind and `answer` can tell a synchronous answer for the observatory.
    request: Option<(u64, u16)>,
    /// Effect kinds by id, kept only while the observatory records, for
    /// the lifecycle rows written after `start` returns.
    kinds: HashMap<u64, u16>,
    /// The threads jobs run on, reused from one job to the next.
    pool: pool::Pool,
}

impl Effects {
    pub(crate) fn new(send: mpsc::Sender<Event>, declarations: Declarations) -> Result<Self> {
        let (complete, completed) = mpsc::channel();
        let local_root = storage::Local::discover();
        let bookmarks = local_root.clone().map(bookmarks::Store::new);
        let local = local_root.map(storage::Store::start);
        let env = read_declared_env(&declarations.env_vars);
        Ok(Self {
            started: job_input::epoch(),
            declarations,
            http_policy: crate::grants::http_policy(),
            send,
            complete,
            completed,
            flights: HashMap::new(),
            running: Arc::default(),
            admitted: Arc::default(),
            workers: None,
            capacity_subs: HashMap::new(),
            media_snapshot: MediaSnapshot::default(),
            media_subs: HashMap::new(),
            notification_subs: BTreeSet::new(),
            single_instance_subs: BTreeSet::new(),
            clipboard_watch_subs: BTreeSet::new(),
            clipboard_hwnd: null_mut(),
            clipboard_listener_active: false,
            display_name: String::new(),
            streams: streams::Streams::default(),
            audio: audio::Pump::default(),
            device_watches: devices::Watches::default(),
            file_watches: file_watch::Watches::default(),
            telemetry: telemetry::Pump::default(),
            timers: HashMap::new(),
            session: HashMap::new(),
            env,
            local,
            bookmarks,
            saving: Arc::default(),
            saved: mpsc::channel(),
            save_threads: Vec::new(),
            queued: VecDeque::new(),
            active_modal_ask: None,
            spec: None,
            request: None,
            kinds: HashMap::new(),
            pool: pool::Pool::new(lower_worker_thread_priority),
        })
    }

    pub(crate) fn declarations(&self) -> &Declarations {
        &self.declarations
    }

    pub(crate) fn set_clipboard_hwnd(&mut self, hwnd: HWND) {
        self.clipboard_hwnd = hwnd;
    }

    pub(crate) fn media_snapshot(&self) -> MediaSnapshot {
        self.media_snapshot
    }

    pub(crate) fn set_media_snapshot(&mut self, snapshot: MediaSnapshot) {
        self.media_snapshot = snapshot;
    }

    /// Update the live media snapshot and emit `service_answer(false, 22, 0, &[matched])`
    /// only for active subscriptions whose boolean match actually flipped.
    /// Returns `true` if at least one subscription update was sent.
    pub(crate) fn update_media_snapshot(&mut self, next: MediaSnapshot) -> bool {
        if self.media_snapshot == next {
            return false;
        }
        self.media_snapshot = next;
        let mut changed = Vec::new();
        for (&id, sub) in &mut self.media_subs {
            let matched = sub.parsed.matches(&next);
            if matched != sub.last_sent {
                sub.last_sent = matched;
                changed.push((id, matched));
            }
        }
        if changed.is_empty() {
            return false;
        }
        for (id, matched) in changed {
            self.answer(
                id,
                service_answer(false, MEDIA_ANSWER_TAG, 0, &[u8::from(matched)]),
            );
        }
        true
    }

    pub(crate) fn spec(&self) -> Result<&SpecState> {
        self.spec
            .as_ref()
            .ok_or_else(|| "spec simulation is not configured".into())
    }

    pub(crate) fn spec_mut(&mut self) -> Result<&mut SpecState> {
        self.spec
            .as_mut()
            .ok_or_else(|| "spec simulation is not configured".into())
    }

    pub(crate) fn configure_spec(&mut self, mut options: SpecOptions) -> Result<()> {
        let local_root = storage::Local::fixture(&options.storage);
        storage::set_spec_root(local_root.clone());
        self.bookmarks = local_root.clone().map(bookmarks::Store::new);
        self.local = local_root.map(storage::Store::start);
        for (key, value) in std::mem::take(&mut options.local) {
            self.storage(1, &key, Some(value))?;
        }
        for (key, value) in std::mem::take(&mut options.session) {
            self.storage(3, &key, Some(value))?;
        }
        let mut spec_env = HashMap::new();
        for (raw_key, value) in std::mem::take(&mut options.env) {
            if value.len() <= MAX_ENV_VALUE_BYTES
                && let Some(declared) = self
                    .declarations
                    .env_vars
                    .iter()
                    .find(|k| k.eq_ignore_ascii_case(&raw_key))
            {
                spec_env.insert(declared.clone(), value);
            }
        }
        self.env = spec_env;
        self.spec = Some(SpecState::new(options));
        self.workers = None;
        Ok(())
    }

    fn workers_mut(&mut self) -> &mut worker_coordinator::WorkerCoordinator {
        let declared = self.declarations.worker_budget_mib;
        let (worker_limit, spec_mode) = match &self.spec {
            Some(spec) => (spec.options.worker_limit, true),
            None => (default_worker_limit(), false),
        };
        self.workers.get_or_insert_with(|| {
            worker_coordinator::WorkerCoordinator::new(declared, worker_limit, spec_mode)
        })
    }

    fn has_unsent_capacity_update(&self) -> bool {
        if self.capacity_subs.is_empty() {
            return false;
        }
        let Some(workers) = &self.workers else {
            return false;
        };
        let cap = workers.capacity();
        self.capacity_subs.values().any(|sub| sub.last_sent != cap)
    }

    /// Nothing for the pump to poll: no live thread, queued job, flight,
    /// wall-clock timer, or pending capacity push.
    pub(crate) fn idle(&self) -> bool {
        self.work_done()
            && self.flights.is_empty()
            && self.timers.is_empty()
            && !self.device_watches.busy()
            && (self.spec.is_some() || (self.telemetry.is_empty() && self.audio.is_empty()))
            && !self.has_unsent_capacity_update()
    }

    pub(crate) fn work_done(&self) -> bool {
        self.host_work_done()
            && self
                .workers
                .as_ref()
                .is_none_or(worker_coordinator::WorkerCoordinator::work_done)
    }

    fn host_work_done(&self) -> bool {
        self.queued.is_empty()
            && self.running.load(Ordering::Acquire) == 0
            && self.saving.load(Ordering::Acquire) == 0
            && self.local.as_ref().is_none_or(storage::Store::idle)
            && self.streams.quiet()
    }

    /// A spec's `await-work`: the work is done, or every job still live is
    /// parked on the spec's simulation (a simulated process waiting for
    /// virtual time, or for a stop), which only a later step can move.
    pub(crate) fn work_settled(&self) -> bool {
        if self.work_done() {
            return true;
        }
        let parked = waits::parked_on_simulation();
        parked > 0
            && self.host_work_done()
            && self
                .workers
                .as_ref()
                .is_some_and(|workers| workers.only_parked(parked))
    }

    pub(crate) fn pending(&self) -> usize {
        self.spec
            .as_ref()
            .map_or(0, |spec| spec.simulated.pending())
            + self
                .timers
                .values()
                .filter(|timer| !timer.recurring)
                .count()
            + self
                .flights
                .values()
                .filter(|flight| flight.delivers)
                .count()
            + self
                .workers
                .as_ref()
                .map_or(0, worker_coordinator::WorkerCoordinator::pending_delivering)
    }

    pub(crate) fn interval_count(&self, ms: u32) -> usize {
        self.spec
            .as_ref()
            .map_or(0, |spec| spec.simulated.timers(ms, true).len())
            + self
                .timers
                .values()
                .filter(|timer| timer.recurring && timer.interval == millis(ms))
                .count()
    }

    pub(crate) fn cancelled(&self, number: usize) -> Result<bool> {
        self.spec()?.simulated.cancelled(number)
    }

    pub(crate) fn send_simulated(&self, (id, payload): (u64, Vec<u8>)) {
        if observe::admits(Detail::Standard) {
            let kind = self.kinds.get(&id).copied().unwrap_or(0);
            note(id, kind, EffectEvent::Completed, payload.len() as u64, "ok");
        }
        self.answer(id, payload);
    }

    pub(crate) fn expire_simulated_http(&mut self) -> bool {
        if let Some(id) = self
            .spec
            .as_mut()
            .and_then(|spec| spec.simulated.next_timeout())
        {
            if observe::admits(Detail::Standard) {
                let kind = self.kinds.get(&id).copied().unwrap_or(0);
                note(id, kind, EffectEvent::TimedOut, 0, "timed-out");
            }
            self.answer(id, service_answer(true, 7, 0, &[]));
            true
        } else {
            false
        }
    }

    pub(crate) fn http_stub(
        &mut self,
        url: &str,
        status: u16,
        fields: &[&str],
        body: &str,
    ) -> Result<()> {
        let headers = fields
            .as_chunks::<2>()
            .0
            .iter()
            .map(|pair| (pair[0], pair[1]));
        self.spec_mut()?
            .simulated
            .stage(url, http::encode_response(status, headers, body.as_bytes()))
    }

    pub(crate) fn http_failure(&mut self, timeout: bool, detail: &str) -> Result<()> {
        self.spec_mut()?.simulated.stage(
            "",
            if timeout {
                service_answer(true, 7, 0, &[])
            } else {
                http::failure(detail)
            },
        )
    }

    pub(crate) fn poll(&mut self) -> Vec<ModalDialog> {
        let now = Instant::now();
        let mut answers = Vec::new();
        if self.device_watches.busy() {
            self.device_watches.poll(&mut answers);
        }
        self.file_watches.poll(&mut answers);
        if !self.telemetry.is_empty() || !self.audio.is_empty() {
            let simulated = self.spec.as_ref().map(|spec| spec.simulated.mono);
            let clock = simulated.unwrap_or_else(|| self.started.elapsed().as_millis() as u64);
            self.audio.poll(clock, simulated.is_some(), &mut answers);
            self.telemetry
                .poll(clock, simulated.is_some(), &mut answers);
        }
        self.timers.retain(|&id, timer| {
            if now < timer.next {
                return true;
            }
            let (payload, outcome) = match regional::unix_ms(SystemTime::now()) {
                Ok(timestamp) => (crate::wire::timer_tick(timestamp, timer.recurring), "ok"),
                Err(_) => (crate::wire::clock_unavailable(timer.recurring), "error"),
            };
            // A timer runs on no worker: each firing completes it.
            let kind = if timer.recurring { 4 } else { 3 };
            note(
                id,
                kind,
                EffectEvent::Completed,
                payload.len() as u64,
                outcome,
            );
            answers.push((id, payload));
            timer.next = now + timer.interval;
            timer.recurring
        });
        let mut timed_out = false;
        self.flights.retain(|&id, flight| {
            if let Some((deadline, answer)) = &mut flight.deadline
                && now >= *deadline
            {
                flight.cancelled.cancel();
                flight.cancelled.release(&self.admitted);
                if observe::admits(Detail::Standard) {
                    let kind = self.kinds.get(&id).copied().unwrap_or(0);
                    note(id, kind, EffectEvent::TimedOut, 0, "timed-out");
                }
                if flight.delivers {
                    answers.push((id, std::mem::take(answer)));
                }
                timed_out = true;
                return false;
            }
            true
        });
        if timed_out {
            self.queued
                .retain(|queued| !queued.cancelled.load(Ordering::Acquire));
            self.note_queue();
        }
        handles::publish_page();
        let save_errors = self.drain_save_errors();
        for (id, token, outcome) in self.completed.try_iter() {
            let Some(flight) = self
                .flights
                .get(&id)
                .filter(|flight| Arc::ptr_eq(&flight.cancelled, &token))
            else {
                continue;
            };
            let delivers = flight.delivers;
            if !matches!(outcome, Outcome::Progress(_)) {
                self.flights.remove(&id);
            }
            if delivers {
                match outcome {
                    Outcome::Bytes(payload) | Outcome::Progress(payload) => {
                        answers.push((id, payload))
                    }
                    Outcome::Work { output, files } => {
                        self.work_answer(id, files, &output);
                    }
                    Outcome::Audio(lease) => self.audio_answer(id, lease),
                    Outcome::Raster(pixels) => {
                        self.file_answer(
                            id,
                            42,
                            Vec::new(),
                            vec![files::Entry::image(pixels)],
                            &[],
                            images::error(images::UNAVAILABLE),
                        );
                    }
                    Outcome::Folder { flags, files } => {
                        self.file_answer(
                            id,
                            40,
                            folders::answer_body(files.len(), flags),
                            files,
                            &[],
                            folders::list_error(
                                folders::FILES_ERROR,
                                folders::ListError::Unavailable,
                            ),
                        );
                    }
                    Outcome::FolderEntries {
                        flags,
                        kinds,
                        entries,
                    } => {
                        self.file_answer(
                            id,
                            51,
                            folders::entries_answer_body(&kinds, flags),
                            entries,
                            &[],
                            folders::list_error(
                                folders::CHILDREN_ERROR,
                                folders::ListError::Unavailable,
                            ),
                        );
                    }
                    Outcome::FolderSubdirectories { flags, files } => {
                        self.file_answer(
                            id,
                            278,
                            folders::answer_body(files.len(), flags),
                            files,
                            &[],
                            folders::list_error(
                                folders::SUBDIRS_ERROR,
                                folders::ListError::Unavailable,
                            ),
                        );
                    }
                    Outcome::FolderOpen {
                        tag,
                        error_tag,
                        entry,
                    } => {
                        self.file_answer(
                            id,
                            tag,
                            Vec::new(),
                            vec![entry],
                            &[],
                            folders::OpenError::Unavailable.answer(error_tag),
                        );
                    }
                    Outcome::Entry {
                        tag,
                        entry,
                        unavailable,
                    } => {
                        self.file_answer(id, tag, Vec::new(), vec![entry], &[], unavailable);
                    }
                    Outcome::FolderWrite {
                        tag,
                        entry,
                        reservation,
                    } => {
                        let mut body = Vec::new();
                        if let Some(token) = reservation.mint(entry, &mut body) {
                            let record = service_answer(true, tag, 1, &body);
                            let _ = self.send_answer(id, record, vec![token]);
                        } else {
                            self.answer(
                                id,
                                folder_write::error(tag + 1, folder_write::WriteError::Unavailable),
                            );
                        }
                    }
                }
            }
        }
        let worker_completions = self
            .workers
            .as_mut()
            .map_or_else(Vec::new, worker_coordinator::WorkerCoordinator::poll);
        // Every update is its own turn, and a stream's end follows its last.
        for (id, frame) in self.streams.take() {
            self.answer(id, frame);
        }
        for done in worker_completions {
            for frame in self.streams.end(done.effect_id) {
                self.answer(done.effect_id, frame);
            }
            match done.outcome {
                Outcome::Bytes(payload) | Outcome::Progress(payload) => {
                    answers.push((done.effect_id, payload));
                }
                Outcome::Work { output, files } => {
                    self.work_answer(done.effect_id, files, &output);
                }
                _ => {}
            }
        }
        if !self.capacity_subs.is_empty() {
            let cap = self.workers_mut().capacity();
            let encoded = cap.encode();
            for (&sub_id, sub) in &mut self.capacity_subs {
                if cap != sub.last_sent
                    && now.saturating_duration_since(sub.last_sent_at) >= CAPACITY_RATE_LIMIT
                {
                    answers.push((
                        sub_id,
                        service_answer(false, scheduler::CAPACITY_ANSWER_TAG, 0, &encoded),
                    ));
                    sub.last_sent = cap;
                    sub.last_sent_at = now;
                }
            }
        }
        for (id, payload) in answers {
            self.answer(id, payload);
        }
        self.start_queued();
        save_errors
    }

    /// A job's answer: its files get page handles of their own, each with
    /// its snapshot; a handle of another kind has already moved to the page
    /// and has no record. Refused as a resource limit when the page is out of
    /// file handles, and the moved handles are retired.
    fn work_answer(&self, id: u64, answered: Vec<workers::Answered>, output: &[u8]) {
        let mut body = (answered.len() as u32).to_le_bytes().to_vec();
        // Retires every handle so far if the answer cannot be delivered.
        let mut tokens = FileHandles(Vec::with_capacity(answered.len()));
        for item in answered {
            match item {
                workers::Answered::Handle(handle) => tokens.0.push(handle.into_token()),
                workers::Answered::File(entry) => {
                    let Some(minted) = files::mint_entries(vec![entry], &mut body) else {
                        drop(tokens);
                        // Any remaining `Answered::Handle` items in `answered` are
                        // retired automatically when the iterator drops here.
                        self.answer(id, service_answer(true, 11, 0, &[2]));
                        return;
                    };
                    tokens.0.extend(minted);
                }
            }
        }
        body.extend_from_slice(output);
        let tokens = tokens.take();
        let record = service_answer(true, 10, tokens.len(), &body);
        if tokens.is_empty() {
            self.answer(id, record);
        } else {
            let _ = self.send_answer(id, record, tokens);
        }
    }

    fn file_answer(
        &self,
        id: u64,
        tag: u16,
        mut body: Vec<u8>,
        entries: Vec<files::Entry>,
        suffix: &[u8],
        unavailable: Vec<u8>,
    ) {
        let Some(handles) = files::mint_entries(entries, &mut body) else {
            self.answer(id, unavailable);
            return;
        };
        body.extend_from_slice(suffix);
        let record = service_answer(true, tag, handles.len(), &body);
        if handles.is_empty() {
            self.answer(id, record);
        } else {
            let _ = self.send_answer(id, record, handles);
        }
    }

    fn answer(&self, id: u64, payload: Vec<u8>) {
        // `start` answered without a job: the request is complete.
        if observe::admits(Detail::Standard) {
            if let Some((request, kind)) = self.request
                && request == id
            {
                note(id, kind, EffectEvent::Completed, payload.len() as u64, "ok");
            }
            record_answer_transitions(id, &payload);
        }
        let _ = self.send.send(Event::Answer {
            id,
            record: payload,
            handles: FileHandles::new(Vec::new()),
        });
    }

    pub(super) fn send_answer(&self, id: u64, record: Vec<u8>, handles: Vec<u64>) -> Result<()> {
        if observe::admits(Detail::Standard) {
            if let Some((request, kind)) = self.request
                && request == id
            {
                note(id, kind, EffectEvent::Completed, record.len() as u64, "ok");
            }
            record_answer_transitions(id, &record);
        }
        if self
            .send
            .send(Event::Answer {
                id,
                record,
                handles: FileHandles::new(handles),
            })
            .is_err()
        {
            return Err("window closed while delivering service answer".into());
        }
        Ok(())
    }

    fn spawn(
        &mut self,
        id: u64,
        options: WorkOptions,
        run: impl FnOnce(&Stop, &dyn Fn(Vec<u8>)) -> Outcome + Send + 'static,
    ) {
        self.enqueue(id, options, Box::new(run));
    }

    fn enqueue(&mut self, id: u64, mut options: WorkOptions, run: Job) {
        // From here the job, not `answer`, reports how the request ends.
        let kind = match self.request.take() {
            Some((request, kind)) if request == id => kind,
            other => {
                self.request = other;
                0
            }
        };
        // Production and specs admit the same way: jobs past the pool size
        // wait in a bounded queue, and only a full queue refuses.
        if self.queued.len() >= MAX_QUEUED {
            note(
                id,
                kind,
                EffectEvent::Completed,
                options.unavailable.len() as u64,
                "refused",
            );
            self.answer(id, options.unavailable);
            return;
        }
        let cancelled = Arc::new(Stop::default());
        let deadline = (options.timeout != 0).then(|| {
            (
                Instant::now() + millis(options.timeout.min(MAX_TIMEOUT)),
                std::mem::take(&mut options.timed_out),
            )
        });
        self.flights.insert(
            id,
            Flight {
                cancelled: cancelled.clone(),
                deadline,
                finish_on_cancel: options.finish_on_cancel,
                delivers: true,
            },
        );
        self.queued.push_back(Queued {
            id,
            kind,
            cancelled,
            options,
            run,
        });
        note(id, kind, EffectEvent::Queued, 0, "");
        self.start_queued();
    }

    /// Publish the queue depth for the observatory's samples.
    #[inline]
    fn note_queue(&self) {
        let worker_queued = self
            .workers
            .as_ref()
            .map_or(0, worker_coordinator::WorkerCoordinator::queued_count);
        observe::GAUGES.effects_queued.store(
            (self.queued.len() + worker_queued) as u64,
            Ordering::Relaxed,
        );
    }

    /// The kind of effect `id`, while the observatory records and `id`
    /// was requested during the session. The UI thread uses it for the
    /// `delivered` row of an answer turn.
    pub(crate) fn kind_of(&self, id: u64) -> Option<u16> {
        self.kinds.get(&id).copied()
    }

    fn start_queued(&mut self) {
        struct EffectGuard {
            id: u64,
            kind: u16,
            token: Arc<Stop>,
            admitted: Arc<AtomicUsize>,
            running: Arc<AtomicUsize>,
            sender: mpsc::Sender<Completion>,
            unavailable: Option<Vec<u8>>,
        }

        impl Drop for EffectGuard {
            fn drop(&mut self) {
                if let Some(unavailable) = self.unavailable.take()
                    && !self.token.load(Ordering::Acquire)
                {
                    note(
                        self.id,
                        self.kind,
                        EffectEvent::Completed,
                        unavailable.len() as u64,
                        "unavailable",
                    );
                    let _ = self.sender.send((
                        self.id,
                        Arc::clone(&self.token),
                        Outcome::Bytes(unavailable),
                    ));
                }
                // Before the job counts as finished, so `work_done` means
                // its records have reached the writer.
                observe::flush_thread();
                self.token.release(&self.admitted);
                self.running.fetch_sub(1, Ordering::Release);
                // The pump may have stopped its timer while idle.
                crate::win32::wake_pump();
            }
        }

        let limit = self
            .spec
            .as_ref()
            .map_or_else(default_worker_limit, |spec| spec.options.worker_limit);
        while self.admitted.load(Ordering::Acquire) < limit
            && self.running.load(Ordering::Acquire) < MAX_THREADS
        {
            let Some(Queued {
                id,
                kind,
                cancelled,
                options,
                run,
            }) = self.queued.pop_front()
            else {
                break;
            };
            if cancelled.load(Ordering::Acquire) {
                continue;
            }
            self.running.fetch_add(1, Ordering::Relaxed);
            self.admitted.fetch_add(1, Ordering::AcqRel);
            cancelled.slot.store(true, Ordering::Release);
            let running = Arc::clone(&self.running);
            let admitted = Arc::clone(&self.admitted);
            let token = Arc::clone(&cancelled);
            let sender = self.complete.clone();
            let fallback = options.unavailable.clone();
            if self
                .pool
                .run(move || {
                    let mut guard = EffectGuard {
                        id,
                        kind,
                        token,
                        admitted,
                        running,
                        sender,
                        unavailable: Some(fallback),
                    };
                    if !guard.token.load(Ordering::Acquire) {
                        // Allocations on this thread belong to this job.
                        let job = if observe::on() { observe::next_id() } else { 0 };
                        let outer = observe::set_current_turn(job);
                        note(id, kind, EffectEvent::Started, 0, "");
                        // Hand the started row to the writer before it begins.
                        observe::flush_thread();
                        let timed = work::span_with(Span::EffectJob, id);
                        let outcome = run(&guard.token, &|payload| {
                            if !guard.token.load(Ordering::Acquire) {
                                note(
                                    guard.id,
                                    guard.kind,
                                    EffectEvent::Progress,
                                    payload.len() as u64,
                                    "",
                                );
                                let _ = guard.sender.send((
                                    guard.id,
                                    Arc::clone(&guard.token),
                                    Outcome::Progress(payload),
                                ));
                                crate::win32::wake_pump();
                            }
                        });
                        drop(timed);
                        guard.unavailable = None;
                        note(
                            id,
                            kind,
                            EffectEvent::Completed,
                            outcome.bytes(),
                            if guard.token.load(Ordering::Acquire) {
                                "cancelled"
                            } else {
                                "ok"
                            },
                        );
                        let _ = guard
                            .sender
                            .send((guard.id, Arc::clone(&guard.token), outcome));
                        observe::set_current_turn(outer);
                    } else {
                        guard.unavailable = None;
                    }
                })
                .is_err()
            {
                self.running.fetch_sub(1, Ordering::Relaxed);
                note(
                    id,
                    kind,
                    EffectEvent::Completed,
                    options.unavailable.len() as u64,
                    "unavailable",
                );
                cancelled.release(&self.admitted);
                if self
                    .flights
                    .remove(&id)
                    .is_some_and(|flight| flight.delivers)
                {
                    self.answer(id, options.unavailable);
                }
            }
        }
        self.note_queue();
    }

    pub(crate) fn cancel(&mut self, id: u64) {
        if let Some((active_id, cancelled)) = &mut self.active_modal_ask
            && *active_id == id
        {
            *cancelled = true;
        }
        let simulated = if let Some(spec) = &mut self.spec {
            spec.simulated.cancel(id);
            true
        } else {
            false
        };
        let device_watch = self.device_watches.cancel(id);
        let file_watch = self.file_watches.cancel(id);
        let sampled = self.audio.cancel(id) | self.telemetry.cancel(id);
        let timer = self.timers.remove(&id);
        let cap_sub = self.capacity_subs.remove(&id).is_some();
        let media_sub = self.media_subs.remove(&id).is_some();
        let notif_sub = self.notification_subs.remove(&id);
        let si_sub = self.single_instance_subs.remove(&id);
        let clip_sub = self.clipboard_watch_subs.remove(&id);
        if clip_sub && self.clipboard_watch_subs.is_empty() && self.clipboard_listener_active {
            clipboard::remove_listener(self.clipboard_hwnd);
            self.clipboard_listener_active = false;
        }
        self.streams.close(id);
        let worker_cancelled = self
            .workers
            .as_mut()
            .is_some_and(|workers| workers.cancel(id));
        if observe::admits(Detail::Standard)
            && (simulated
                || device_watch
                || file_watch
                || sampled
                || timer.is_some()
                || cap_sub
                || media_sub
                || notif_sub
                || si_sub
                || clip_sub
                || worker_cancelled
                || self.flights.contains_key(&id))
        {
            let kind = self.kinds.remove(&id).unwrap_or(0);
            note(id, kind, EffectEvent::Cancelled, 0, "");
        }
        if worker_cancelled {
            self.note_queue();
        }
        if let Some(flight) = self.flights.get_mut(&id) {
            if flight.finish_on_cancel {
                flight.delivers = false;
                flight
                    .deadline
                    .get_or_insert_with(|| (Instant::now() + millis(MAX_TIMEOUT), Vec::new()));
            } else {
                // The slot frees now, even if the job's native call has not
                // returned yet, so a queued job can start in its place.
                let flight = self.flights.remove(&id).unwrap();
                flight.cancelled.cancel();
                flight.cancelled.release(&self.admitted);
                self.queued
                    .retain(|queued| !Arc::ptr_eq(&queued.cancelled, &flight.cancelled));
                self.start_queued();
            }
        }
    }

    /// Start effect `id` of `kind` (opcode 32 in `apply`).
    pub(crate) fn start(
        &mut self,
        id: u64,
        kind: u16,
        progress_ms: u32,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<()> {
        if observe::admits(Detail::Standard) {
            note(
                id,
                kind,
                EffectEvent::Requested,
                reader.rest().len() as u64,
                "",
            );
            let instance = id.to_string();
            observe::emit_transition_snapshot(
                "effect_records",
                &instance,
                format!("1 {id} {kind}"),
            );
            observe::emit_transition_step(
                "effect_records",
                &instance,
                "effect",
                format!("{id} {kind} 0"),
            );
            observe::emit_transition_snapshot(
                "service_requests",
                &instance,
                format!("1 1 {id} {kind} 0 0 0 0"),
            );
            observe::emit_transition_step(
                "service_requests",
                &instance,
                "effect",
                instance.clone(),
            );
            self.remember_kind(id, kind);
        }
        self.request = Some((id, kind));
        let started = self.start_kind(id, kind, progress_ms, handles, reader);
        self.request = None;
        started
    }

    /// Keep `kind` for the lifecycle rows written after `start`, dropping
    /// finished effects' kinds once the table grows.
    #[cold]
    fn remember_kind(&mut self, id: u64, kind: u16) {
        /// Effects in flight stay; the newest finished ones stay too, for
        /// the delivery of their answers.
        const KEEP: usize = 1024;
        if self.kinds.len() >= 4 * KEEP {
            let (flights, timers, cap_subs, media_subs, workers) = (
                &self.flights,
                &self.timers,
                &self.capacity_subs,
                &self.media_subs,
                &self.workers,
            );
            self.kinds.retain(|&known, _| {
                id.wrapping_sub(known) < KEEP as u64
                    || flights.contains_key(&known)
                    || timers.contains_key(&known)
                    || self.audio.has(known)
                    || self.telemetry.has(known)
                    || cap_subs.contains_key(&known)
                    || media_subs.contains_key(&known)
                    || workers.as_ref().is_some_and(|w| w.has_live(known))
            });
        }
        self.kinds.insert(id, kind);
    }

    /// Start a worker request (kind 8), or a streaming one (kind 184) whose
    /// updates go to a delivery queue that keeps `stream`.
    fn start_worker(
        &mut self,
        id: u64,
        handles: &[u64],
        reader: &mut Reader<'_>,
        stream: Option<streams::Keep>,
    ) -> Result<()> {
        let mut request = match workers::JobRequest::read(handles, reader)? {
            Ok(request) => request,
            // A handle it carries cannot go (N-H2): a typed fault,
            // and nothing moved.
            Err(fault) => {
                self.answer(id, service_answer(true, 11, 0, &[fault]));
                return Ok(());
            }
        };
        if let Some(keep) = stream {
            request.stream = Some(self.streams.open(id, keep));
        }
        let Some(body_fn) = WORKER_RUN.get() else {
            self.streams.close(id);
            self.answer(id, service_answer(true, 11, 0, &[253]));
            return Ok(());
        };
        if self.request.is_some_and(|(request, _)| request == id) {
            self.request = None;
        }
        if !self
            .workers_mut()
            .submit(id, request, worker_coordinator::BodyMaker::Fn(body_fn))
        {
            self.streams.close(id);
            let refused = service_answer(true, scheduler::REFUSED_ANSWER_TAG, 0, &[]);
            note(
                id,
                WORKER_KIND,
                EffectEvent::Completed,
                refused.len() as u64,
                "refused",
            );
            self.answer(id, refused);
        }
        self.note_queue();
        Ok(())
    }

    fn start_kind(
        &mut self,
        id: u64,
        kind: u16,
        progress_ms: u32,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<()> {
        match kind {
            1 => {
                if !handles.is_empty() {
                    return Err("HTTP request takes no handles".into());
                }
                let request = http::Request::read(progress_ms, reader)?;
                let target = match request.target() {
                    Ok(target) => target,
                    Err(error) => {
                        self.answer(id, http::failure(&error.to_string()));
                        return Ok(());
                    }
                };
                if !self.http_policy.admits(&target) {
                    self.answer(id, http::policy_denied());
                    return Ok(());
                }
                let Some(transport) = http::transport() else {
                    self.answer(id, http::failure("HTTP requires Grants.http"));
                    return Ok(());
                };
                if let Some(spec) = self.spec.as_mut().filter(|spec| !spec.options.live_http) {
                    spec.simulated
                        .hold(id, spec_effects::Kind::Http(request.spec_request()));
                } else {
                    let policy = self.http_policy.clone();
                    self.spawn(
                        id,
                        WorkOptions {
                            timeout: request.timeout,
                            timed_out: service_answer(true, 7, 0, &[]),
                            finish_on_cancel: false,
                            unavailable: http::failure("HTTP worker unavailable"),
                        },
                        move |stop, report| {
                            Outcome::Bytes(transport(request, target, &policy, stop, report))
                        },
                    );
                }
            }
            2 | 17 => {
                let key = reader.string()?;
                let payload = self.boot_value(kind == 17, key).map_or_else(
                    || service_answer(true, 4, 0, &[]),
                    |value| service_answer(true, 3, 0, value.as_bytes()),
                );
                self.answer(id, payload);
            }
            3 | 4 => {
                let delay = reader.u32()?;
                if let Some(spec) = self.spec.as_mut().filter(|spec| !spec.options.live_time) {
                    let effect = if kind == 4 {
                        spec_effects::Kind::Interval(delay.max(1))
                    } else {
                        spec_effects::Kind::Timer(delay)
                    };
                    spec.simulated.hold(id, effect);
                } else {
                    let interval = millis(delay.max(1));
                    self.timers.insert(
                        id,
                        Timer {
                            next: Instant::now() + interval,
                            interval,
                            recurring: kind == 4,
                        },
                    );
                }
            }
            20 => {}
            21 => {
                let payload = match system::crypto_count(handles, reader)? {
                    Some(count) if count > regional::MAX_RANDOM => {
                        service_answer(true, 30, 0, &[2])
                    }
                    Some(0) => service_answer(true, 28, 0, &[]),
                    Some(count)
                        if self
                            .spec
                            .as_ref()
                            .is_some_and(|spec| !spec.options.live_entropy) =>
                    {
                        self.spec.as_mut().unwrap().simulated.hold_random(id, count);
                        return Ok(());
                    }
                    Some(count) => system::secure_random(count),
                    None => service_answer(true, 30, 0, &[1]),
                };
                self.answer(id, payload);
            }
            22 => self.environment(id),
            scheduler::CAPACITY_SERVICE_KIND => {
                if !handles.is_empty() {
                    return Err("worker capacity subscription takes no handles".into());
                }
                if !reader.done() {
                    return Err("worker capacity subscription takes no payload".into());
                }
                let cap = self.workers_mut().capacity();
                let now = Instant::now();
                self.capacity_subs.insert(
                    id,
                    CapacitySub {
                        last_sent: cap,
                        last_sent_at: now,
                    },
                );
                // Subscription stays live until cancelled; do not log it as a
                // completed synchronous request.
                if self.request == Some((id, scheduler::CAPACITY_SERVICE_KIND)) {
                    self.request = None;
                }
                self.answer(
                    id,
                    service_answer(false, scheduler::CAPACITY_ANSWER_TAG, 0, &cap.encode()),
                );
            }
            19 => {
                // Consume the whole frame, then report NotGranted (253) when
                // `Grants.clipboard` is missing or NotAllowed (1) because a
                // raw request carries no native Copy gesture.
                clipboard::request(reader)?;
                let code = if COPY_TEXT.get().is_none() { 253 } else { 1 };
                self.answer(id, service_answer(true, 24, 0, &[code]));
            }
            WORKER_KIND => self.start_worker(id, handles, reader, None)?,
            streams::STREAM_KIND => {
                let keep = streams::keep_of(reader.u8()?)?;
                self.start_worker(id, handles, reader, Some(keep))?;
            }
            40 | 47 | 70 => {
                let error_tag = match kind {
                    40 => folders::FILES_ERROR,
                    47 => folders::CHILDREN_ERROR,
                    _ => folders::SUBDIRS_ERROR,
                };
                let request = folders::list_request(handles, reader)?;
                let Some(operations) = FILES.get() else {
                    self.answer(
                        id,
                        folders::list_error(error_tag, folders::ListError::NotGranted),
                    );
                    return Ok(());
                };
                if let Some(request) = request {
                    let list = match kind {
                        40 => operations.list,
                        47 => operations.entries,
                        _ => operations.subdirectories,
                    };
                    self.spawn(id, folder_list_options(error_tag), move |stop, _| {
                        list(request, stop)
                    });
                } else {
                    self.answer(
                        id,
                        folders::list_error(error_tag, folders::ListError::Unavailable),
                    );
                }
            }
            71 => {
                let request = folders::walk_request(handles, reader)?;
                if FILES.get().is_none() {
                    self.answer(
                        id,
                        folders::list_error(folders::WALK_ERROR, folders::ListError::NotGranted),
                    );
                    return Ok(());
                }
                if let Some(request) = request {
                    self.spawn(
                        id,
                        folder_list_options(folders::WALK_ERROR),
                        move |stop, _| match request.folder.walk(
                            request.max_entries,
                            request.max_depth,
                            stop,
                        ) {
                            Ok((entries, flags)) => {
                                Outcome::Bytes(folders::walk_answer(&entries, flags))
                            }
                            Err(_) => Outcome::Bytes(folders::list_error(
                                folders::WALK_ERROR,
                                folders::ListError::Unavailable,
                            )),
                        },
                    );
                } else {
                    self.answer(
                        id,
                        folders::list_error(folders::WALK_ERROR, folders::ListError::Unavailable),
                    );
                }
            }
            45 | 46 => {
                let error_tag = if kind == 45 { 48 } else { 50 };
                let request = folders::open_request(handles, reader)?;
                let Some(operations) = FILES.get() else {
                    self.answer(id, folders::OpenError::NotGranted.answer(error_tag));
                    return Ok(());
                };
                if let Some(request) = request {
                    let open = if kind == 45 {
                        operations.subdirectory
                    } else {
                        operations.open_file
                    };
                    self.spawn(id, folder_open_options(error_tag), move |stop, _| {
                        open(request, stop)
                    });
                } else {
                    self.answer(id, folders::OpenError::Unavailable.answer(error_tag));
                }
            }
            53..=58 => {
                let err_tag = folder_write::error_tag(kind);
                let parsed = folder_write::Request::read(kind, handles, reader)?;
                let Some(operations) = FILES.get() else {
                    self.answer(
                        id,
                        folder_write::error(err_tag, folder_write::WriteError::NotGranted),
                    );
                    return Ok(());
                };
                let request = match parsed {
                    Ok(request) => request,
                    Err(code) => {
                        self.answer(id, folder_write::error(err_tag, code));
                        return Ok(());
                    }
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: 0,
                        timed_out: Vec::new(),
                        finish_on_cancel: false,
                        unavailable: folder_write::error(
                            err_tag,
                            folder_write::WriteError::Refused,
                        ),
                    },
                    move |stop, _| (operations.write)(request, stop),
                );
            }
            41 => {
                let request = images::Request::read(handles, reader)?;
                let Some((_, decoder)) = crate::raster::decoders() else {
                    self.answer(id, images::error(images::UNAVAILABLE));
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: images::TIMEOUT_MS,
                        timed_out: images::error(images::TIMED_OUT),
                        finish_on_cancel: false,
                        unavailable: images::error(images::REFUSED),
                    },
                    move |_, _| match request.decode(decoder) {
                        Ok(pixels) => Outcome::Raster(pixels),
                        Err(code) => Outcome::Bytes(images::error(code)),
                    },
                );
            }
            42 => {
                if !handles.is_empty() {
                    return Err("monotonic clock request takes no handles".into());
                }
                let mark =
                    if let Some(spec) = self.spec.as_ref().filter(|spec| !spec.options.live_time) {
                        Some(spec.simulated.mono)
                    } else {
                        u64::try_from(self.started.elapsed().as_millis()).ok()
                    };
                let answer = system::monotonic(u8::from(mark.is_none()), mark.unwrap_or_default());
                self.answer(id, answer);
            }
            43 => {
                if !handles.is_empty() {
                    return Err("regional settings request takes no handles".into());
                }
                if let Some(spec) = self.spec.as_ref().filter(|spec| !spec.options.live_time) {
                    self.answer(
                        id,
                        system::regional_answer(
                            0,
                            &spec.options.regional.locale,
                            spec.options.regional.name.as_deref(),
                        ),
                    );
                } else {
                    self.system_request(id, system::regional_failure, system::regional_settings);
                }
            }
            44 => {
                if !handles.is_empty() {
                    return Err("timestamp format request takes no handles".into());
                }
                match system::FormatRequest::read(reader)? {
                    Some(request) => {
                        if let Some(spec) =
                            self.spec.as_ref().filter(|spec| !spec.options.live_time)
                        {
                            let result = spec.options.regional.format(
                                &request.instants,
                                request.local,
                                request.long,
                            );
                            let answer = match result {
                                Ok(parts) => system::formatted_answer(0, &parts),
                                Err(code) => system::formatted_answer(code, &[]),
                            };
                            self.answer(id, answer);
                        } else {
                            self.system_request(id, system::formatted_failure, move || {
                                request.format()
                            });
                        }
                    }
                    None => self.answer(id, system::formatted_failure(system::TOO_LARGE)),
                }
            }
            system::MACHINE_ID_KIND => {
                if !handles.is_empty() {
                    return Err("machine id request takes no handles".into());
                }
                let answer = if let Some(spec) = self.spec.as_ref() {
                    let fingerprint = spec
                        .options
                        .machine_id
                        .clone()
                        .unwrap_or_else(system::spec_default_machine_id);
                    system::machine_id_answer(0, &fingerprint)
                } else {
                    system::machine_id()
                };
                self.answer(id, answer);
            }
            system::LOCALE_INFO_KIND => {
                if !handles.is_empty() {
                    return Err("locale info request takes no handles".into());
                }
                if let Some(spec) = self.spec.as_ref().filter(|spec| !spec.options.live_time) {
                    let info =
                        crate::regional::LocaleInfo::simulated(&spec.options.regional.locale);
                    self.answer(id, system::locale_info_answer(0, Some(&info)));
                } else {
                    self.system_request(id, system::locale_info_failure, system::locale_info);
                }
            }
            48 => {
                if handles.len() != 1 {
                    return Err("file path request requires one file handle".into());
                }
                let payload = if FILES.get().is_none() {
                    bookmarks::path_not_granted()
                } else if let Ok(entry) = files::resolve(handles[0])
                    && let Some(path) = entry.path().and_then(std::path::Path::to_str)
                    && !path.is_empty()
                {
                    bookmarks::path_ok(path)
                } else {
                    bookmarks::path_err()
                };
                self.answer(id, payload);
            }
            49 => {
                if handles.len() != 1 {
                    return Err("folder bookmark request requires one folder handle".into());
                }
                let payload = if FILES.get().is_none() {
                    bookmarks::bookmark_not_granted()
                } else if let Ok(entry) = files::resolve(handles[0])
                    && entry.folder.is_some()
                    && let Some(path) = entry.path()
                    && let Some(store) = self.bookmarks.as_mut()
                    && let Ok(token) = store.bookmark(path)
                {
                    bookmarks::bookmark_ok(&token)
                } else {
                    bookmarks::bookmark_err()
                };
                self.answer(id, payload);
            }
            50 => {
                if !handles.is_empty() {
                    return Err("open bookmark request takes no handles".into());
                }
                let token = reader.string()?.to_owned();
                if FILES.get().is_none() {
                    self.answer(
                        id,
                        bookmarks::open_bookmark_err(bookmarks::BOOKMARK_NOT_GRANTED),
                    );
                    return Ok(());
                }
                let Some(store) = self.bookmarks.as_ref() else {
                    self.answer(
                        id,
                        bookmarks::open_bookmark_err(bookmarks::BOOKMARK_UNAVAILABLE),
                    );
                    return Ok(());
                };
                let Some(path) = store.lookup(&token).map(std::path::Path::to_path_buf) else {
                    self.answer(
                        id,
                        bookmarks::open_bookmark_err(bookmarks::BOOKMARK_NOT_FOUND),
                    );
                    return Ok(());
                };
                self.spawn(
                    id,
                    bookmark_open_options(),
                    move |_, _| match files::Entry::for_folder(path) {
                        Ok(entry) => Outcome::Entry {
                            tag: 57,
                            entry,
                            unavailable: bookmarks::open_bookmark_err(
                                bookmarks::BOOKMARK_UNAVAILABLE,
                            ),
                        },
                        Err(error) if bookmarks::is_not_found(&error) => Outcome::Bytes(
                            bookmarks::open_bookmark_err(bookmarks::BOOKMARK_NOT_FOUND),
                        ),
                        Err(_) => Outcome::Bytes(bookmarks::open_bookmark_err(
                            bookmarks::BOOKMARK_UNAVAILABLE,
                        )),
                    },
                );
            }
            51 => {
                if !handles.is_empty() {
                    return Err("open folder request takes no handles".into());
                }
                let raw = reader.string()?.to_owned();
                if FILES.get().is_none() {
                    self.answer(id, bookmarks::open_folder_err(bookmarks::PATH_NOT_GRANTED));
                    return Ok(());
                }
                let path = match bookmarks::validate_path(&raw, self.spec.is_some()) {
                    Ok(path) => path,
                    Err(code) => {
                        self.answer(id, bookmarks::open_folder_err(code));
                        return Ok(());
                    }
                };
                self.spawn(
                    id,
                    path_open_options(bookmarks::open_folder_err),
                    move |_, _| match files::Entry::open_folder_at(path) {
                        Ok(entry) => Outcome::Entry {
                            tag: 59,
                            entry,
                            unavailable: bookmarks::open_folder_err(bookmarks::PATH_UNAVAILABLE),
                        },
                        Err(error) => Outcome::Bytes(bookmarks::open_folder_err(
                            bookmarks::classify_folder_error(&error),
                        )),
                    },
                );
            }
            52 => {
                if !handles.is_empty() {
                    return Err("open file request takes no handles".into());
                }
                let raw = reader.string()?.to_owned();
                if FILES.get().is_none() {
                    self.answer(id, bookmarks::open_file_err(bookmarks::PATH_NOT_GRANTED));
                    return Ok(());
                }
                let allow_relative = self.spec.is_some();
                self.spawn(
                    id,
                    path_open_options(bookmarks::open_file_err),
                    move |_, _| {
                        let result = if raw.starts_with("asset-ref:") {
                            files::Entry::open_asset(&raw)
                        } else {
                            match bookmarks::validate_path(&raw, allow_relative) {
                                Ok(path) => files::Entry::open_file_at(&path),
                                Err(code) => return Outcome::Bytes(bookmarks::open_file_err(code)),
                            }
                        };
                        match result {
                            Ok(entry) => Outcome::Entry {
                                tag: 61,
                                entry,
                                unavailable: bookmarks::open_file_err(bookmarks::PATH_UNAVAILABLE),
                            },
                            Err(error) => Outcome::Bytes(bookmarks::open_file_err(
                                bookmarks::classify_file_error(&error),
                            )),
                        }
                    },
                );
            }
            11 | 13 | 14 => {
                let task = files::FileTask::read(kind, handles, reader)?;
                let Some(operations) = FILES.get() else {
                    self.answer(id, files::task_error(files::FILE_UNAVAILABLE));
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: 0,
                        timed_out: Vec::new(),
                        finish_on_cancel: false,
                        unavailable: files::task_error(files::FILE_REFUSED),
                    },
                    move |stop, _| Outcome::Bytes((operations.run)(task, stop)),
                );
            }
            MEDIA_SERVICE_KIND => {
                if !handles.is_empty() {
                    return Err("media subscription takes no handles".into());
                }
                let query = reader.string()?;
                if !reader.done() {
                    return Err("media subscription has trailing bytes".into());
                }
                if !self.declarations.media_queries.iter().any(|q| q == query) {
                    return Err(format!("undeclared media query {query:?}"));
                }
                let parsed = ParsedMediaQuery::parse(query);
                let matched = parsed.matches(&self.media_snapshot);
                self.media_subs.insert(
                    id,
                    MediaSub {
                        parsed,
                        last_sent: matched,
                    },
                );
                // Subscription stays live until cancelled; do not log it as a
                // completed synchronous request.
                if self.request == Some((id, MEDIA_SERVICE_KIND)) {
                    self.request = None;
                }
                self.answer(
                    id,
                    service_answer(false, MEDIA_ANSWER_TAG, 0, &[u8::from(matched)]),
                );
            }
            18 => {
                reader.string()?;
            }
            crate::notifications::KIND_SEND => {
                if !handles.is_empty() {
                    return Err("notification send takes no handles".into());
                }
                let raw = reader.raw(reader.rest().len())?;
                let req = crate::notifications::decode_send_request(raw)?;
                let Some(app_id) = crate::grants::notifications_app_id()
                    .filter(|_| crate::notifications::is_installed())
                else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                if let Some(spec) = &mut self.spec {
                    let ans = spec.notifications.send(req);
                    self.answer(id, ans);
                    return Ok(());
                }
                let Some(job) = crate::notifications::make_live_send_job(
                    app_id,
                    self.display_name.clone(),
                    req,
                ) else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: 15_000,
                        timed_out: crate::notifications::err_answer(8),
                        finish_on_cancel: false,
                        unavailable: crate::notifications::refused_answer(),
                    },
                    move |_, _| Outcome::Bytes(job()),
                );
            }
            crate::notifications::KIND_DISMISS => {
                if !handles.is_empty() {
                    return Err("notification dismiss takes no handles".into());
                }
                let raw = reader.raw(reader.rest().len())?;
                let req = crate::notifications::decode_dismiss_request(raw)?;
                let Some(app_id) = crate::grants::notifications_app_id()
                    .filter(|_| crate::notifications::is_installed())
                else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                if let Some(spec) = &mut self.spec {
                    let ans = spec.notifications.dismiss(req);
                    self.answer(id, ans);
                    return Ok(());
                }
                let Some(job) = crate::notifications::make_live_dismiss_job(
                    app_id,
                    self.display_name.clone(),
                    req,
                ) else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: 15_000,
                        timed_out: crate::notifications::err_answer(8),
                        finish_on_cancel: false,
                        unavailable: crate::notifications::refused_answer(),
                    },
                    move |_, _| Outcome::Bytes(job()),
                );
            }
            crate::notifications::KIND_CLEAR_ALL => {
                if !handles.is_empty() || !reader.done() {
                    return Err("notification clear_all takes no payload or handles".into());
                }
                let Some(app_id) = crate::grants::notifications_app_id()
                    .filter(|_| crate::notifications::is_installed())
                else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                if let Some(spec) = &mut self.spec {
                    let ans = spec.notifications.clear_all();
                    self.answer(id, ans);
                    return Ok(());
                }
                let Some(job) = crate::notifications::make_live_clear_all_job(
                    app_id,
                    self.display_name.clone(),
                ) else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: 15_000,
                        timed_out: crate::notifications::err_answer(8),
                        finish_on_cancel: false,
                        unavailable: crate::notifications::refused_answer(),
                    },
                    move |_, _| Outcome::Bytes(job()),
                );
            }
            crate::notifications::KIND_EVENTS => {
                if !handles.is_empty() || !reader.done() {
                    return Err(
                        "notification events subscription takes no payload or handles".into(),
                    );
                }
                if !crate::notifications::is_installed()
                    || crate::grants::notifications_app_id().is_none()
                {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                }
                self.notification_subs.insert(id);
                if self.request == Some((id, crate::notifications::KIND_EVENTS)) {
                    self.request = None;
                }
            }
            crate::notifications::KIND_STATUS => {
                if !handles.is_empty() || !reader.done() {
                    return Err("notification status takes no payload or handles".into());
                }
                let Some(app_id) = crate::grants::notifications_app_id()
                    .filter(|_| crate::notifications::is_installed())
                else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                if let Some(spec) = &self.spec {
                    let status = spec.notifications.status();
                    self.answer(id, crate::notifications::status_answer(status));
                    return Ok(());
                }
                let Some(job) =
                    crate::notifications::make_live_status_job(app_id, self.display_name.clone())
                else {
                    self.answer(id, crate::notifications::not_granted_answer());
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: 15_000,
                        timed_out: crate::notifications::status_answer(
                            crate::notifications::NotificationStatus::Unavailable,
                        ),
                        finish_on_cancel: false,
                        unavailable: crate::notifications::refused_answer(),
                    },
                    move |_, _| Outcome::Bytes(job()),
                );
            }
            crate::single_instance::KIND_ACTIVATIONS => {
                if !handles.is_empty() || !reader.done() {
                    return Err(
                        "single-instance activations subscription takes no payload or handles"
                            .into(),
                    );
                }
                if !crate::single_instance::is_installed()
                    || crate::grants::single_instance_app_id().is_none()
                {
                    self.answer(id, crate::single_instance::not_granted_answer());
                    return Ok(());
                }
                self.single_instance_subs.insert(id);
                if self.request == Some((id, crate::single_instance::KIND_ACTIVATIONS)) {
                    self.request = None;
                }
            }
            devices::SERIAL_WATCH | devices::HID_WATCH => {
                if !reader.done() || !handles.is_empty() {
                    return Err("unexpected device watch operands".into());
                }
                if let Err(code) = self.device_watches.subscribe(
                    id,
                    kind,
                    self.clipboard_hwnd,
                    self.spec.is_some(),
                ) {
                    self.answer(id, devices::failed(code));
                }
            }
            audio::OPEN | audio::WATCH | audio::DEVICES => {
                self.audio_request(id, kind, handles, reader)?;
            }
            telemetry::SYSTEM | telemetry::WATCH | telemetry::PROCESSES => {
                let interval = if kind == telemetry::WATCH {
                    Some(reader.u32()?.max(250))
                } else {
                    None
                };
                if !handles.is_empty() || !reader.done() {
                    return Err("unexpected telemetry operands".into());
                }
                if let Err(answer) = self
                    .telemetry
                    .request(id, kind, interval, self.spec.is_some())
                {
                    self.answer(id, answer);
                }
            }
            clipboard::KIND_WATCH_CHANGES => {
                if !handles.is_empty() || !reader.done() {
                    return Err(
                        "clipboard watch_changes subscription takes no payload or handles".into(),
                    );
                }
                if !clipboard::is_read_installed() {
                    self.answer(id, clipboard::encode_error(clipboard::ERR_NOT_GRANTED));
                    return Ok(());
                }
                if self.spec.is_none() && self.clipboard_watch_subs.is_empty() {
                    if self.clipboard_hwnd.is_null()
                        || !clipboard::add_listener(self.clipboard_hwnd)
                    {
                        self.answer(id, clipboard::encode_error(clipboard::ERR_UNAVAILABLE));
                        return Ok(());
                    }
                    self.clipboard_listener_active = true;
                }
                self.clipboard_watch_subs.insert(id);
                if self.request == Some((id, clipboard::KIND_WATCH_CHANGES)) {
                    self.request = None;
                }
            }
            clipboard::KIND_READ_TEXT => {
                if !handles.is_empty() || !reader.done() {
                    return Err("clipboard read_text takes no payload or handles".into());
                }
                if !clipboard::is_read_installed() {
                    self.answer(id, clipboard::encode_error(clipboard::ERR_NOT_GRANTED));
                    return Ok(());
                }
                if let Some(spec) = &mut self.spec {
                    let reply = if std::mem::take(&mut spec.clipboard_busy) {
                        clipboard::encode_error(clipboard::ERR_UNAVAILABLE)
                    } else if !spec.clipboard_has_text {
                        clipboard::encode_error(clipboard::ERR_EMPTY)
                    } else if spec.clipboard_text.len() > clipboard::MAX_READ_TEXT_BYTES {
                        clipboard::encode_error(clipboard::ERR_TOO_LARGE)
                    } else {
                        clipboard::encode_text_answer(&spec.clipboard_text)
                    };
                    self.answer(id, reply);
                    return Ok(());
                }
                let reply = match clipboard::read_text_bounded(self.clipboard_hwnd) {
                    Ok(text) => clipboard::encode_text_answer(&text),
                    Err(code) => clipboard::encode_error(code),
                };
                self.answer(id, reply);
            }
            clipboard::KIND_READ_IMAGE => {
                if !handles.is_empty() || !reader.done() {
                    return Err("clipboard read_image takes no payload or handles".into());
                }
                if !clipboard::is_read_installed() {
                    self.answer(id, clipboard::encode_error(clipboard::ERR_NOT_GRANTED));
                    return Ok(());
                }
                if let Some(spec) = &mut self.spec {
                    if std::mem::take(&mut spec.clipboard_busy) {
                        self.answer(id, clipboard::encode_error(clipboard::ERR_UNAVAILABLE));
                        return Ok(());
                    }
                    let Some(pixels) = spec.clipboard_image_pixels.clone() else {
                        self.answer(id, clipboard::encode_error(clipboard::ERR_EMPTY));
                        return Ok(());
                    };
                    self.file_answer(
                        id,
                        clipboard::TAG_READ_IMAGE_ANSWER,
                        Vec::new(),
                        vec![files::Entry::image(pixels)],
                        &[],
                        clipboard::encode_error(clipboard::ERR_UNAVAILABLE),
                    );
                    return Ok(());
                }
                match clipboard::read_image_bounded(self.clipboard_hwnd) {
                    Ok(pixels) => {
                        self.file_answer(
                            id,
                            clipboard::TAG_READ_IMAGE_ANSWER,
                            Vec::new(),
                            vec![files::Entry::image(pixels)],
                            &[],
                            clipboard::encode_error(clipboard::ERR_UNAVAILABLE),
                        );
                    }
                    Err(code) => {
                        self.answer(id, clipboard::encode_error(code));
                    }
                }
            }
            file_watch::KIND_WATCH_PATHS => {
                let request = file_watch::parse_request(handles, reader)?;
                if FILES.get().is_none() {
                    self.answer(id, file_watch::encode_error(file_watch::ERR_NOT_GRANTED));
                    return Ok(());
                }
                if let Err(code) = self
                    .file_watches
                    .subscribe(id, request, self.spec.is_some())
                {
                    self.answer(id, file_watch::encode_error(code));
                    return Ok(());
                }
                if self.request == Some((id, file_watch::KIND_WATCH_PATHS)) {
                    self.request = None;
                }
            }
            files::WRITE_SAVE_TARGET_KIND => {
                self.start_write_save_target(id, handles, reader)?;
            }
            _ => return Err(format!("unsupported effect kind {kind}")),
        }
        Ok(())
    }

    pub(crate) fn snapshot(&self, boot: bool) -> std::result::Result<Snapshot, Unsampled> {
        let span = self.declarations.zone_days;
        let live_entropy = self
            .spec
            .as_ref()
            .is_none_or(|spec| spec.options.live_entropy);
        if let Some(spec) = self.spec.as_ref().filter(|spec| !spec.options.live_time) {
            let mut snapshot = spec
                .options
                .regional
                .snapshot(spec.simulated.now, span)
                .or_else(|| boot.then(|| Snapshot::simulated(spec.simulated.now, span)))
                .ok_or(Unsampled::TimeZone)?;
            if live_entropy && !crate::win32::crypto::random(&mut snapshot.seed) {
                return Err(Unsampled::Seed);
            }
            Ok(snapshot)
        } else {
            regional::snapshot(span, boot, live_entropy)
        }
    }

    fn environment(&mut self, id: u64) {
        let declarations = self.declarations.clone();
        let sampled = |session, keys: &[String]| {
            keys.iter()
                .filter_map(|key| Some((key.clone(), self.boot_value(session, key)?)))
                .collect::<HashMap<_, _>>()
        };
        let local = sampled(false, &declarations.local_keys);
        let session = sampled(true, &declarations.session_keys);
        let env = self.env.clone();
        let media = self.media_snapshot;
        let encode = move |facts: std::result::Result<Snapshot, Unsampled>| match facts {
            Ok(facts) => {
                let body = declarations.environment(
                    &facts,
                    &media,
                    |is_session, key| {
                        if is_session {
                            session.get(key)
                        } else {
                            local.get(key)
                        }
                        .cloned()
                    },
                    |key| env.get(key).cloned(),
                );
                service_answer(true, ENVIRONMENT_SNAPSHOT, 0, &body)
            }
            Err(fact) => service_answer(true, ENVIRONMENT_UNSAMPLED, 0, &[fact as u8]),
        };
        if self
            .spec
            .as_ref()
            .is_some_and(|spec| !spec.options.live_time)
        {
            self.answer(id, encode(self.snapshot(false)));
        } else {
            let live_entropy = self
                .spec
                .as_ref()
                .is_none_or(|spec| spec.options.live_entropy);
            let span = self.declarations.zone_days;
            self.spawn(
                id,
                WorkOptions {
                    timeout: ENVIRONMENT_TIMEOUT_MS,
                    timed_out: service_answer(true, ENVIRONMENT_TIMED_OUT, 0, &[]),
                    finish_on_cancel: false,
                    unavailable: service_answer(true, ENVIRONMENT_REFUSED, 0, &[]),
                },
                move |_, _| Outcome::Bytes(encode(regional::snapshot(span, false, live_entropy))),
            );
        }
    }

    /// Run a system service on the pool. `failure` frames the service's own
    /// answer for a result code, so a timeout or a request the host could not
    /// run reaches the app as that service's `TimedOut` or `Refused`.
    fn system_request(
        &mut self,
        id: u64,
        failure: fn(u8) -> Vec<u8>,
        work: impl FnOnce() -> Vec<u8> + Send + 'static,
    ) {
        self.spawn(
            id,
            system_options(system::TIMEOUT_MS, failure),
            move |_, _| Outcome::Bytes(work()),
        );
    }

    pub(crate) fn copy_from_button(&mut self, owner: HWND, text: &str) -> &'static str {
        if COPY_TEXT.get().is_none() {
            return "not-granted";
        }
        match clipboard::validate_copy(text) {
            Ok(()) if self.copy_text(owner, text) => "copied",
            Ok(()) => "unavailable",
            Err(clipboard::CopyRefusal::InvalidText) => "invalid",
            Err(clipboard::CopyRefusal::TooLarge) => "too-large",
        }
    }

    pub(crate) fn copy_html_from_button(
        &mut self,
        owner: HWND,
        html: &str,
        text: &str,
    ) -> &'static str {
        match self.perform_write_html(owner, html, text) {
            Ok(()) => "copied",
            Err(clipboard::HTML_ERR_NOT_GRANTED) => "not-granted",
            Err(clipboard::HTML_ERR_NOT_ALLOWED) => "not-allowed",
            Err(clipboard::HTML_ERR_TOO_LARGE) => "too-large",
            Err(clipboard::HTML_ERR_REFUSED) => "invalid",
            Err(_) => "unavailable",
        }
    }

    pub(crate) fn write_clipboard_html(
        &mut self,
        id: u64,
        owner: HWND,
        has_user_gesture: bool,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<()> {
        if !handles.is_empty() {
            return Err("clipboard write_html takes no handles".into());
        }
        let raw = reader.raw(reader.rest().len())?;
        let (html, text) = clipboard::decode_write_html_request(raw)?;
        let html = html.to_owned();
        let text = text.to_owned();
        if COPY_HTML.get().is_none() {
            self.answer(
                id,
                clipboard::encode_write_html_err(clipboard::HTML_ERR_NOT_GRANTED),
            );
            return Ok(());
        }
        if !has_user_gesture {
            self.answer(
                id,
                clipboard::encode_write_html_err(clipboard::HTML_ERR_NOT_ALLOWED),
            );
            return Ok(());
        }
        match self.perform_write_html(owner, &html, &text) {
            Ok(()) => self.answer(id, clipboard::encode_write_html_ok()),
            Err(code) => self.answer(id, clipboard::encode_write_html_err(code)),
        }
        Ok(())
    }

    fn perform_write_html(
        &mut self,
        owner: HWND,
        html: &str,
        text: &str,
    ) -> std::result::Result<(), u8> {
        let Some(copy_html) = COPY_HTML.get() else {
            return Err(clipboard::HTML_ERR_NOT_GRANTED);
        };
        clipboard::validate_write_html(html, text)?;
        if let Some(spec) = &mut self.spec {
            if std::mem::take(&mut spec.clipboard_busy) {
                return Err(clipboard::HTML_ERR_UNAVAILABLE);
            }
            spec.clipboard_writes += 1;
            spec.clipboard_text.clear();
            spec.clipboard_text.push_str(text);
            spec.clipboard_html_writes += 1;
            spec.clipboard_html.clear();
            spec.clipboard_html.push_str(html);
            spec.clipboard_has_text = true;
            spec.clipboard_image_pixels = None;
            spec.clipboard_seq = spec.clipboard_seq.wrapping_add(1).max(1);
            spec.clipboard_owner_app = Some("self.exe".into());
            let summary = clipboard::ClipboardSummary {
                sequence: spec.clipboard_seq,
                formats: vec![
                    clipboard::ClipboardFormat::Html,
                    clipboard::ClipboardFormat::PlainText,
                ],
                owner_app: spec.clipboard_owner_app.clone(),
            };
            self.deliver_clipboard_summary(&summary);
            return Ok(());
        }
        copy_html(owner, html, text)
    }

    pub(crate) fn simulate_file_watch(&mut self, raw_path: &str, kind: u8) -> Result<()> {
        let mut answers = Vec::new();
        self.file_watches
            .simulate_event(raw_path, kind, &mut answers)?;
        for (id, payload) in answers {
            self.answer(id, payload);
        }
        Ok(())
    }

    pub(crate) fn canvas_export_png_err(&mut self, id: u64, code: u8) {
        self.answer(
            id,
            service_answer(true, CANVAS_EXPORT_PNG_ERR_TAG, 0, &[code]),
        );
    }

    pub(crate) fn spawn_canvas_export_png(&mut self, id: u64, frame: host_scene::RenderedFrame) {
        self.spawn(
            id,
            WorkOptions {
                timeout: 15_000,
                timed_out: service_answer(true, CANVAS_EXPORT_PNG_ERR_TAG, 0, &[4]),
                finish_on_cancel: false,
                unavailable: service_answer(true, CANVAS_EXPORT_PNG_ERR_TAG, 0, &[6]),
            },
            move |_, _| {
                let bgra = crate::raster::unpremultiply_rgba_to_straight_bgra(&frame.pixels);
                match crate::raster::encode_png_from_straight_bgra(frame.width, frame.height, &bgra)
                {
                    Ok(png) if png.len() <= crate::raster::MAX_ENCODED_BYTES => {
                        let mut payload = Vec::with_capacity(1 + png.len());
                        payload.push(0);
                        payload.extend_from_slice(&png);
                        Outcome::Bytes(service_answer(false, CANVAS_EXPORT_PNG_OK_TAG, 0, &payload))
                    }
                    Ok(_) => {
                        Outcome::Bytes(service_answer(true, CANVAS_EXPORT_PNG_ERR_TAG, 0, &[3]))
                    }
                    Err(_) => {
                        Outcome::Bytes(service_answer(true, CANVAS_EXPORT_PNG_ERR_TAG, 0, &[4]))
                    }
                }
            },
        );
    }

    pub(crate) fn canvas_copy_image_ok(&mut self, id: u64) {
        self.answer(id, service_answer(false, CANVAS_COPY_IMAGE_OK_TAG, 0, &[]));
    }

    pub(crate) fn canvas_copy_image_err(&mut self, id: u64, code: u8) {
        self.answer(
            id,
            service_answer(true, CANVAS_COPY_IMAGE_ERR_TAG, 0, &[code]),
        );
    }

    /// Copy a rendered canvas frame to the clipboard (`CF_DIBV5` + `"PNG"`),
    /// or simulate deterministically in spec mode. Returns `Ok(())` or an
    /// error code (`253=NotGranted, 1=NotAllowed, 2=Unavailable, 3=TooLarge, 4=InvalidImage`).
    pub(crate) fn copy_image_frame(
        &mut self,
        owner: HWND,
        frame: &host_scene::RenderedFrame,
    ) -> std::result::Result<(), u8> {
        let Some(copy) = COPY_IMAGE.get() else {
            return Err(253);
        };
        let straight_bgra = crate::raster::unpremultiply_rgba_to_straight_bgra(&frame.pixels);
        let png =
            crate::raster::encode_png_from_straight_bgra(frame.width, frame.height, &straight_bgra)
                .map_err(|_| 4u8)?;
        if png.len() > crate::raster::MAX_ENCODED_BYTES {
            return Err(3);
        }
        if let Some(spec) = &mut self.spec {
            if std::mem::take(&mut spec.clipboard_busy) {
                return Err(2);
            }
            spec.clipboard_image_writes += 1;
            spec.clipboard_image_png = png;
            return Ok(());
        }
        if copy(owner, frame.width, frame.height, &straight_bgra, &png) {
            Ok(())
        } else {
            Err(2)
        }
    }

    /// Copy caller-supplied PNG bytes to the clipboard (`CF_DIBV5` + `"PNG"`),
    /// validating the PNG via WIC decode first.
    pub(crate) fn copy_image_png_bytes(
        &mut self,
        owner: HWND,
        png_bytes: &[u8],
    ) -> std::result::Result<(), u8> {
        let Some(copy) = COPY_IMAGE.get() else {
            return Err(253);
        };
        if png_bytes.len() > crate::raster::MAX_ENCODED_BYTES {
            return Err(3);
        }
        if !png_bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
            return Err(4);
        }
        let decoded = crate::raster::decode_bytes(png_bytes).map_err(|_| 4u8)?;
        // `decoded.bgra` is premultiplied BGRA8; unpremultiply to straight BGRA8 for CF_DIBV5.
        let mut straight_bgra = vec![0u8; decoded.bgra.len()];
        let (src_chunks, _) = decoded.bgra.as_chunks::<4>();
        let (dst_chunks, _) = straight_bgra.as_chunks_mut::<4>();
        for (s, d) in src_chunks.iter().zip(dst_chunks.iter_mut()) {
            let [b, g, r, a] = *s;
            if a == 0 {
                *d = [0, 0, 0, 0];
            } else if a == 255 {
                *d = [b, g, r, 255];
            } else {
                let a32 = u32::from(a);
                let half = a32 / 2;
                let unp = |c: u8| ((u32::from(c) * 255 + half) / a32).min(255) as u8;
                *d = [unp(b), unp(g), unp(r), a];
            }
        }
        if let Some(spec) = &mut self.spec {
            if std::mem::take(&mut spec.clipboard_busy) {
                return Err(2);
            }
            spec.clipboard_image_writes += 1;
            spec.clipboard_image_png = png_bytes.to_vec();
            return Ok(());
        }
        if copy(
            owner,
            decoded.width,
            decoded.height,
            &straight_bgra,
            png_bytes,
        ) {
            Ok(())
        } else {
            Err(2)
        }
    }

    fn copy_text(&mut self, owner: HWND, text: &str) -> bool {
        if text.contains('\0') {
            return false;
        }
        let Some(copy) = COPY_TEXT.get() else {
            return false;
        };
        let Some(spec) = &mut self.spec else {
            return copy(owner, text);
        };
        if std::mem::take(&mut spec.clipboard_busy) {
            return false;
        }
        spec.clipboard_writes += 1;
        spec.clipboard_text.clear();
        spec.clipboard_text.push_str(text);
        spec.clipboard_has_text = true;
        spec.clipboard_image_pixels = None;
        spec.clipboard_seq = spec.clipboard_seq.wrapping_add(1).max(1);
        spec.clipboard_owner_app = Some("self.exe".into());
        let summary = clipboard::ClipboardSummary {
            sequence: spec.clipboard_seq,
            formats: vec![clipboard::ClipboardFormat::PlainText],
            owner_app: spec.clipboard_owner_app.clone(),
        };
        self.deliver_clipboard_summary(&summary);
        true
    }

    /// Handle a live `WM_CLIPBOARDUPDATE` on the pump window: snapshot the
    /// clipboard (respecting Windows privacy exclusion formats) and deliver
    /// `Clipboard.Summary` to all active `Clipboard.watch_changes` subscriptions.
    pub(crate) fn on_clipboard_update(&mut self) {
        if self.clipboard_watch_subs.is_empty() || self.spec.is_some() {
            return;
        }
        if let Some(summary) = clipboard::snapshot_summary(self.clipboard_hwnd) {
            self.deliver_clipboard_summary(&summary);
        }
    }

    pub(crate) fn deliver_clipboard_summary(&mut self, summary: &clipboard::ClipboardSummary) {
        if self.clipboard_watch_subs.is_empty() {
            return;
        }
        let packet = clipboard::encode_summary(summary);
        let subs: Vec<u64> = self.clipboard_watch_subs.iter().copied().collect();
        for sub_id in subs {
            self.answer(sub_id, packet.clone());
        }
    }

    pub(crate) fn spec_set_clipboard_text(&mut self, text: &str) -> Result<()> {
        let spec = self.spec_mut()?;
        spec.clipboard_seq = spec.clipboard_seq.wrapping_add(1).max(1);
        spec.clipboard_text.clear();
        spec.clipboard_text.push_str(text);
        spec.clipboard_has_text = true;
        spec.clipboard_image_pixels = None;
        spec.clipboard_owner_app = Some("spec.exe".into());
        let summary = clipboard::ClipboardSummary {
            sequence: spec.clipboard_seq,
            formats: vec![clipboard::ClipboardFormat::PlainText],
            owner_app: spec.clipboard_owner_app.clone(),
        };
        self.deliver_clipboard_summary(&summary);
        Ok(())
    }

    pub(crate) fn spec_set_clipboard_image(
        &mut self,
        pixels: Arc<crate::raster::Pixels>,
    ) -> Result<()> {
        let spec = self.spec_mut()?;
        spec.clipboard_seq = spec.clipboard_seq.wrapping_add(1).max(1);
        spec.clipboard_text.clear();
        spec.clipboard_has_text = false;
        spec.clipboard_image_pixels = Some(pixels);
        spec.clipboard_owner_app = Some("spec.exe".into());
        let summary = clipboard::ClipboardSummary {
            sequence: spec.clipboard_seq,
            formats: vec![clipboard::ClipboardFormat::ImagePng],
            owner_app: spec.clipboard_owner_app.clone(),
        };
        self.deliver_clipboard_summary(&summary);
        Ok(())
    }

    pub(crate) fn boot_value(&self, session: bool, key: &str) -> Option<String> {
        if session {
            return self.session.get(key).cloned();
        }
        self.local.as_ref()?.read(key).ok()
    }

    pub(crate) fn boot_env(&self, key: &str) -> Option<String> {
        self.env.get(key).cloned()
    }

    pub(crate) fn storage(&mut self, op: u8, key: &str, value: Option<String>) -> Result<()> {
        match op {
            1 | 2 => {
                let local = self
                    .local
                    .as_ref()
                    .ok_or("local app data directory is unavailable")?;
                if op == 1 {
                    local.set(key, Some(value.ok_or("missing local storage value")?));
                } else {
                    local.set(key, None);
                }
            }
            3 => {
                self.session.insert(
                    key.to_owned(),
                    value.ok_or("missing session storage value")?,
                );
            }
            4 => {
                self.session.remove(key);
            }
            _ => return Err(format!("unsupported storage operation {op}")),
        }
        Ok(())
    }

    pub(crate) fn begin_modal(&mut self, dialog: &ModalDialog) {
        self.active_modal_ask = dialog.ask_id().map(|id| (id, false));
    }

    pub(crate) fn clear_active_modal(&mut self) {
        self.active_modal_ask = None;
    }

    pub(crate) fn finish_modal(&mut self, outcome: ModalOutcome) -> Result<()> {
        let active = self.active_modal_ask.take();
        match outcome {
            ModalOutcome::Files {
                node,
                handler,
                record,
                handles,
            } => self.send_files(node, handler, record, handles.take()),
            ModalOutcome::AskFiles {
                id,
                record,
                handles,
            } => {
                if active == Some((id, true)) {
                    // Dropping `handles` releases any minted entries cleanly.
                    return Ok(());
                }
                let handles = handles.take();
                if handles.is_empty() {
                    self.answer(id, record);
                    Ok(())
                } else {
                    self.send_answer(id, record, handles)
                }
            }
            ModalOutcome::Save { owner, job } => self.spawn_save_job(owner, job),
            ModalOutcome::SaveFileAsk(SaveFileModalOutcome { id, outcome }) => {
                if active == Some((id, true)) {
                    return Ok(());
                }
                match outcome {
                    SaveFileDialogOutcome::Cancelled => {
                        self.answer(id, files::save_file_cancelled_answer());
                    }
                    SaveFileDialogOutcome::Unavailable => {
                        self.answer(
                            id,
                            files::save_file_err_answer(files::SaveFileError::Unavailable),
                        );
                    }
                    SaveFileDialogOutcome::Confirmed(confirmed) => {
                        let (destination, payload) = *confirmed;
                        self.spawn(id, save_file_options(), move |stop, _| {
                            Outcome::Bytes(files::run_save_file_to_destination(
                                payload,
                                destination,
                                stop,
                            ))
                        });
                    }
                }
                Ok(())
            }
            ModalOutcome::Print { id, job, outcome } => {
                if active == Some((id, true)) {
                    return Ok(());
                }
                match outcome {
                    crate::print::DialogOutcome::Completed(answer) => {
                        self.answer(id, answer);
                    }
                    crate::print::DialogOutcome::Cancelled => {
                        self.answer(id, crate::print::cancelled_answer());
                    }
                    crate::print::DialogOutcome::PrinterUnavailable => {
                        self.answer(id, crate::print::unavailable_answer());
                    }
                    crate::print::DialogOutcome::PageRangeInvalid => {
                        self.answer(id, crate::print::page_range_invalid_answer());
                    }
                    crate::print::DialogOutcome::Print(choice) => {
                        let Some(spool) = crate::print::make_spool_job_via_vtable(job, choice)
                        else {
                            self.answer(id, crate::print::not_granted_answer());
                            return Ok(());
                        };
                        self.spawn(
                            id,
                            WorkOptions {
                                timeout: 0,
                                timed_out: Vec::new(),
                                finish_on_cancel: false,
                                unavailable: crate::print::refused_answer(),
                            },
                            move |stop, _| Outcome::Bytes(spool(stop)),
                        );
                    }
                }
                Ok(())
            }
            ModalOutcome::Canceled => Ok(()),
        }
    }

    /// Record the application display name used for unpackaged AUMID registration.
    pub(crate) fn set_display_name(&mut self, name: String) {
        self.display_name = name;
    }

    /// Prepare a `Print.scene` (216 / 218) or `Print.pages` (217 / 219) service
    /// request on the UI thread. In `--test` mode, executes immediately against
    /// `SpecPrinter`; in live mode returns `Ok(Some(ModalDialog::Print { .. }))`.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn prepare_print(
        &mut self,
        id: u64,
        kind: u16,
        owner: HWND,
        handles: &[u64],
        reader: &mut Reader<'_>,
        tree: &crate::wire::Tree,
        screen_tokens: &crate::scene::tokens::SceneTokens,
        default_viewport_dip: (f32, f32),
    ) -> Result<Option<ModalDialog>> {
        if !handles.is_empty() {
            return Err("print request takes no handles".into());
        }
        let raw = reader.raw(reader.rest().len())?;
        let decoded = crate::print::decode_print_request(kind, raw);
        let req = match decoded {
            Ok(req) => req,
            Err(err) if err.starts_with("too_many_pages:") => {
                self.answer(
                    id,
                    crate::print::too_many_pages_answer(
                        host_desktop::print_layout::MAX_PRINT_PAGES,
                    ),
                );
                return Ok(None);
            }
            Err(err) if err == "invalid_target" => {
                self.answer(id, crate::print::invalid_target_answer());
                return Ok(None);
            }
            Err(err) => return Err(err),
        };
        let Some(print) = crate::print::installed() else {
            self.answer(id, crate::print::not_granted_answer());
            return Ok(None);
        };
        let job = match (print.prepare)(req, tree, screen_tokens, default_viewport_dip, owner) {
            Ok(job) => job,
            Err(err_ans) => {
                self.answer(id, err_ans);
                return Ok(None);
            }
        };
        if let Some(spec) = &mut self.spec {
            let ans = (print.run_spec)(&mut spec.printer, job);
            self.answer(id, ans);
            return Ok(None);
        }
        Ok(Some(ModalDialog::Print { owner, id, job }))
    }

    /// Mint read-only `Engine.File` handles for cold-start Boot Section 16 or
    /// warm-start `SingleInstance.activations`. Only mints when
    /// `declarations.accept_launch_files` and `Grants.files` are both active.
    pub(crate) fn mint_launch_files(
        &self,
        paths: &[String],
        extra_refused: u64,
    ) -> (Vec<u8>, FileHandles) {
        if !self.declarations.accept_launch_files || FILES.get().is_none() {
            let total_refused = extra_refused
                .saturating_add(paths.len() as u64)
                .min(u64::from(u32::MAX)) as u32;
            let mut record = Vec::with_capacity(8);
            record.extend_from_slice(&0u32.to_le_bytes());
            record.extend_from_slice(&total_refused.to_le_bytes());
            return (record, FileHandles::new(Vec::new()));
        }
        let mut entries = Vec::new();
        let mut refused = extra_refused;
        let cap = files::remaining_handles();
        for p in paths {
            if entries.len() >= cap {
                refused = refused.saturating_add(1);
                continue;
            }
            match files::Entry::open_picked(Path::new(p)) {
                Ok(entry) => entries.push(entry),
                Err(_) => refused = refused.saturating_add(1),
            }
        }
        let accepted = entries.len() as u32;
        let refused_u32 = refused.min(u64::from(u32::MAX)) as u32;
        let mut record = Vec::new();
        record.extend_from_slice(&accepted.to_le_bytes());
        record.extend_from_slice(&refused_u32.to_le_bytes());
        match files::mint_entries(entries, &mut record) {
            Some(handles) => (record, FileHandles::new(handles)),
            None => {
                let all_refused = refused
                    .saturating_add(u64::from(accepted))
                    .min(u64::from(u32::MAX)) as u32;
                let mut fallback = Vec::with_capacity(8);
                fallback.extend_from_slice(&0u32.to_le_bytes());
                fallback.extend_from_slice(&all_refused.to_le_bytes());
                (fallback, FileHandles::new(Vec::new()))
            }
        }
    }

    /// Poll live WinRT and virtual-sink notification events and deliver them to
    /// all active `Notifications.events` subscriptions. Returns `true` if any
    /// foreground toast activation arrived.
    pub(crate) fn poll_desktop_events(&mut self) -> bool {
        let mut events = crate::notifications::poll_live_events();
        if let Some(spec) = &mut self.spec {
            events.extend(spec.notifications.drain_events());
        }
        let mut foreground = false;
        let subs: Vec<u64> = self.notification_subs.iter().copied().collect();
        for ev in events {
            if matches!(
                ev,
                crate::notifications::NotificationEvent::Activated {
                    foreground: true,
                    ..
                }
            ) {
                foreground = true;
            }
            let encoded = ev.encode_answer();
            for &sub_id in &subs {
                self.answer(sub_id, encoded.clone());
            }
        }
        foreground
    }

    /// Deliver a forwarded single-instance activation (from live `WM_COPYDATA`
    /// or spec `(second-instance ...)`) to every active `SingleInstance.activations`
    /// subscription.
    pub(crate) fn deliver_single_instance_activation(
        &mut self,
        url: Option<&str>,
        file_paths: &[String],
        extra_refused: u64,
    ) -> Result<()> {
        let subs: Vec<u64> = self.single_instance_subs.iter().copied().collect();
        if subs.is_empty() {
            return Ok(());
        }
        for sub_id in subs {
            let (files_body, handles) = self.mint_launch_files(file_paths, extra_refused);
            let record =
                crate::single_instance::encode_activation_answer(url, &files_body, handles.len());
            let raw_handles = handles.take();
            if raw_handles.is_empty() {
                self.answer(sub_id, record);
            } else {
                self.send_answer(sub_id, record, raw_handles)?;
            }
        }
        Ok(())
    }

    /// Decode a programmatic file or folder picker service ask (kinds 59 and 60).
    /// Returns `Ok(None)` and answers Unavailable cleanly in spec mode or when
    /// `Grants.files` is not registered.
    pub(crate) fn prepare_picker(
        &mut self,
        id: u64,
        kind: u16,
        owner: HWND,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<Option<ModalDialog>> {
        match kind {
            59 => {
                if !handles.is_empty() {
                    return Err("pick files request takes no handles".into());
                }
                let multiple = match reader.u8()? {
                    0 => false,
                    1 => true,
                    other => return Err(format!("invalid pick files selection mode {other}")),
                };
                let filter_count = reader.u32()? as usize;
                let mut filters = Vec::new();
                for _ in 0..filter_count {
                    let label = pickers::sanitize_label(reader.string()?);
                    let ext_count = reader.u32()? as usize;
                    let mut extensions = Vec::new();
                    for _ in 0..ext_count {
                        if let Some(ext) = pickers::sanitize_extension(reader.string()?) {
                            extensions.push(ext);
                        }
                    }
                    if !label.is_empty() && !extensions.is_empty() {
                        filters.push(pickers::FileFilter { label, extensions });
                    }
                }
                if FILES.get().is_none() {
                    self.answer(id, service_answer(true, 77, 0, &[253]));
                    return Ok(None);
                }
                if self.spec.is_some() {
                    self.answer(id, service_answer(true, 77, 0, &[]));
                    return Ok(None);
                }
                Ok(Some(ModalDialog::OpenAsk {
                    owner,
                    id,
                    multiple,
                    filters,
                }))
            }
            60 => {
                if !handles.is_empty() {
                    return Err("pick folder request takes no handles".into());
                }
                if FILES.get().is_none() {
                    self.answer(id, service_answer(true, 80, 0, &[253]));
                    return Ok(None);
                }
                if self.spec.is_some() {
                    self.answer(id, service_answer(true, 80, 0, &[]));
                    return Ok(None);
                }
                Ok(Some(ModalDialog::FolderAsk { owner, id }))
            }
            _ => Err(format!("unsupported picker effect kind {kind}")),
        }
    }

    /// Decode a `Files.save_file` Ask (service kind 65). Enforces `Grants.files`,
    /// active user-gesture authority, the 64 MiB inline cap, and filename rules.
    /// In `--test` spec mode, pops the scripted `(save-file-at "path")` or
    /// `(cancel-save-file)` response without opening a native COM dialog.
    pub(crate) fn prepare_save_file(
        &mut self,
        id: u64,
        owner: HWND,
        has_user_gesture: bool,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<Option<ModalDialog>> {
        let suggested_name = reader.string()?.to_owned();
        let filter_count = reader.u32()? as usize;
        let mut filters = Vec::new();
        for _ in 0..filter_count {
            let label = pickers::sanitize_label(reader.string()?);
            let ext_count = reader.u32()? as usize;
            let mut extensions = Vec::new();
            for _ in 0..ext_count {
                if let Some(ext) = pickers::sanitize_extension(reader.string()?) {
                    extensions.push(ext);
                }
            }
            if !label.is_empty() && !extensions.is_empty() {
                filters.push(pickers::FileFilter { label, extensions });
            }
        }
        let default_extension = match reader.u8()? {
            0 => None,
            1 => pickers::sanitize_extension(reader.string()?),
            other => return Err(format!("invalid save_file default_extension tag {other}")),
        };
        enum RawPayload<'a> {
            Bytes(&'a [u8]),
            File { token: u64, start: u64, len: u64 },
        }
        let raw_payload = match reader.u8()? {
            0 => {
                if !handles.is_empty() {
                    return Err("save_file Bytes payload takes no handles".into());
                }
                let len = reader.u32()? as usize;
                RawPayload::Bytes(reader.raw(len)?)
            }
            1 => {
                if !handles.is_empty() {
                    return Err("save_file Text payload takes no handles".into());
                }
                RawPayload::Bytes(reader.string()?.as_bytes())
            }
            2 => {
                if handles.len() != 1 {
                    return Err("save_file File payload requires one file handle".into());
                }
                let start = reader.u64()?;
                let len = reader.u64()?;
                RawPayload::File {
                    token: handles[0],
                    start,
                    len,
                }
            }
            other => return Err(format!("invalid save_file payload tag {other}")),
        };

        if FILES.get().is_none() {
            self.answer(
                id,
                files::save_file_err_answer(files::SaveFileError::NotGranted),
            );
            return Ok(None);
        }
        if !has_user_gesture {
            self.answer(
                id,
                files::save_file_err_answer(files::SaveFileError::NotAllowed),
            );
            return Ok(None);
        }
        let payload = match raw_payload {
            RawPayload::Bytes(bytes) => {
                if bytes.len() > files::MAX_SAVE_INLINE_BYTES {
                    self.answer(
                        id,
                        files::save_file_err_answer(files::SaveFileError::TooLarge),
                    );
                    return Ok(None);
                }
                files::SavePayload::Bytes(bytes.to_vec())
            }
            RawPayload::File { token, start, len } => {
                let Ok(entry) = files::resolve(token) else {
                    self.answer(
                        id,
                        files::save_file_err_answer(files::SaveFileError::Unavailable),
                    );
                    return Ok(None);
                };
                if !start.checked_add(len).is_some_and(|end| end <= entry.size) {
                    self.answer(
                        id,
                        files::save_file_err_answer(files::SaveFileError::Unavailable),
                    );
                    return Ok(None);
                }
                files::SavePayload::File { entry, start, len }
            }
        };
        if !suggested_name.is_empty() && !valid_file_name(&suggested_name) {
            self.answer(
                id,
                files::save_file_err_answer(files::SaveFileError::InvalidName),
            );
            return Ok(None);
        }

        if let Some(spec) = self.spec.as_mut() {
            let outcome = spec.save_file_queue.pop_front();
            let Some(outcome) = outcome else {
                self.answer(
                    id,
                    files::save_file_err_answer(files::SaveFileError::Unavailable),
                );
                return Ok(None);
            };
            match outcome {
                StubSaveFileOutcome::Cancel => {
                    self.answer(id, files::save_file_cancelled_answer());
                    return Ok(None);
                }
                StubSaveFileOutcome::SaveAt(raw_path) => {
                    let output_root = spec.options.output.clone();
                    let dest = match resolve_spec_save_path(&output_root, &raw_path) {
                        Ok(path) => path,
                        Err(code) => {
                            self.answer(id, files::save_file_err_answer(code));
                            return Ok(None);
                        }
                    };
                    let Some(leaf) = dest.file_name().and_then(|n| n.to_str()) else {
                        self.answer(
                            id,
                            files::save_file_err_answer(files::SaveFileError::InvalidName),
                        );
                        return Ok(None);
                    };
                    if !valid_file_name(leaf) {
                        self.answer(
                            id,
                            files::save_file_err_answer(files::SaveFileError::InvalidName),
                        );
                        return Ok(None);
                    }
                    let name = leaf.to_owned();
                    self.spawn(id, save_file_options(), move |stop, _| {
                        Outcome::Bytes(files::run_save_file_to_path(payload, dest, name, stop))
                    });
                    return Ok(None);
                }
            }
        }

        Ok(Some(ModalDialog::SaveFileAsk(Box::new(
            SaveFileAskRequest {
                owner,
                id,
                suggested_name,
                filters,
                default_extension,
                payload,
            },
        ))))
    }

    pub(crate) fn prepare_pick_save_target(
        &mut self,
        id: u64,
        owner: HWND,
        has_user_gesture: bool,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<Option<ModalDialog>> {
        if !handles.is_empty() {
            return Err("pick_save_file request takes no handles".into());
        }
        let suggested_name = reader.string()?.to_owned();
        let filter_count = reader.u32()? as usize;
        let mut filters = Vec::new();
        for _ in 0..filter_count {
            let label = pickers::sanitize_label(reader.string()?);
            let ext_count = reader.u32()? as usize;
            let mut extensions = Vec::new();
            for _ in 0..ext_count {
                if let Some(ext) = pickers::sanitize_extension(reader.string()?) {
                    extensions.push(ext);
                }
            }
            if !label.is_empty() && !extensions.is_empty() {
                filters.push(pickers::FileFilter { label, extensions });
            }
        }
        let default_extension = match reader.u8()? {
            0 => None,
            1 => pickers::sanitize_extension(reader.string()?),
            other => {
                return Err(format!(
                    "invalid pick_save_file default_extension tag {other}"
                ));
            }
        };
        if FILES.get().is_none() {
            self.answer(
                id,
                files::pick_save_target_err_answer(files::PickSaveFileError::NotGranted),
            );
            return Ok(None);
        }
        if !has_user_gesture {
            self.answer(
                id,
                files::pick_save_target_err_answer(files::PickSaveFileError::NotAllowed),
            );
            return Ok(None);
        }
        if !suggested_name.is_empty() && !valid_file_name(&suggested_name) {
            self.answer(
                id,
                files::pick_save_target_err_answer(files::PickSaveFileError::InvalidName),
            );
            return Ok(None);
        }
        if let Some(spec) = self.spec.as_mut() {
            let Some(outcome) = spec.save_file_queue.pop_front() else {
                self.answer(
                    id,
                    files::pick_save_target_err_answer(files::PickSaveFileError::Unavailable),
                );
                return Ok(None);
            };
            match outcome {
                StubSaveFileOutcome::Cancel => {
                    self.answer(id, files::pick_save_target_cancelled_answer());
                }
                StubSaveFileOutcome::SaveAt(raw_path) => {
                    let Some((dest, create_parent)) =
                        resolve_spec_pick_save_path(&spec.options.output, &raw_path)
                    else {
                        self.answer(
                            id,
                            files::pick_save_target_err_answer(
                                files::PickSaveFileError::InvalidName,
                            ),
                        );
                        return Ok(None);
                    };
                    let entry = files::Entry::from_save_target(
                        files::SaveTargetState::Path {
                            path: dest,
                            create_parent,
                        },
                        false,
                    );
                    match files::pick_save_target_chosen_answer(entry) {
                        Some((record, handles)) => {
                            let _ = self.send_answer(id, record, handles);
                        }
                        None => {
                            self.answer(
                                id,
                                files::pick_save_target_err_answer(
                                    files::PickSaveFileError::Unavailable,
                                ),
                            );
                        }
                    }
                }
            }
            return Ok(None);
        }
        Ok(Some(ModalDialog::PickSaveTargetAsk {
            owner,
            id,
            suggested_name,
            filters,
            default_extension,
        }))
    }

    pub(crate) fn prepare_save_file_button(
        &mut self,
        owner: HWND,
        node: u32,
        handler: u32,
        suggested_name: String,
        filters: Vec<pickers::FileFilter>,
        default_extension: Option<String>,
    ) -> Result<Option<ModalDialog>> {
        if FILES.get().is_none() {
            let (record, handles) =
                files::save_target_button_record(None, files::PickSaveFileError::NotGranted as u32);
            self.send_files(node, handler, record, handles)?;
            return Ok(None);
        }
        if !suggested_name.is_empty() && !valid_file_name(&suggested_name) {
            let (record, handles) = files::save_target_button_record(
                None,
                files::PickSaveFileError::InvalidName as u32,
            );
            self.send_files(node, handler, record, handles)?;
            return Ok(None);
        }
        if let Some(spec) = self.spec.as_mut() {
            let Some(outcome) = spec.save_file_queue.pop_front() else {
                let (record, handles) = files::save_target_button_record(
                    None,
                    files::PickSaveFileError::Unavailable as u32,
                );
                self.send_files(node, handler, record, handles)?;
                return Ok(None);
            };
            let (record, handles) = match outcome {
                StubSaveFileOutcome::Cancel => files::save_target_button_record(None, 0),
                StubSaveFileOutcome::SaveAt(raw_path) => {
                    if let Some((dest, create_parent)) =
                        resolve_spec_pick_save_path(&spec.options.output, &raw_path)
                    {
                        let entry = files::Entry::from_save_target(
                            files::SaveTargetState::Path {
                                path: dest,
                                create_parent,
                            },
                            true,
                        );
                        files::save_target_button_record(
                            Some(entry),
                            files::PickSaveFileError::Unavailable as u32,
                        )
                    } else {
                        files::save_target_button_record(
                            None,
                            files::PickSaveFileError::InvalidName as u32,
                        )
                    }
                }
            };
            self.send_files(node, handler, record, handles)?;
            return Ok(None);
        }
        Ok(Some(ModalDialog::SaveFileButton {
            owner,
            node,
            handler,
            suggested_name,
            filters,
            default_extension,
        }))
    }

    fn start_write_save_target(
        &mut self,
        id: u64,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<()> {
        enum RawPayload<'a> {
            Bytes(&'a [u8]),
            File { token: u64, start: u64, len: u64 },
        }
        let target_token = match reader.u8()? {
            0 => {
                if handles.len() != 1 {
                    return Err(
                        "write_save_target Bytes payload requires one SaveTarget handle".into(),
                    );
                }
                RawPayload::Bytes({
                    let len = reader.u32()? as usize;
                    reader.raw(len)?
                })
            }
            1 => {
                if handles.len() != 1 {
                    return Err(
                        "write_save_target Text payload requires one SaveTarget handle".into(),
                    );
                }
                RawPayload::Bytes(reader.string()?.as_bytes())
            }
            2 => {
                if handles.len() != 2 {
                    return Err(
                        "write_save_target FileSlice requires SaveTarget and File handles".into(),
                    );
                }
                let start = reader.u64()?;
                let len = reader.u64()?;
                RawPayload::File {
                    token: handles[1],
                    start,
                    len,
                }
            }
            other => return Err(format!("invalid write_save_target payload tag {other}")),
        };
        if FILES.get().is_none() {
            self.answer(
                id,
                files::write_save_target_err_answer(files::SaveFileError::NotGranted),
            );
            return Ok(());
        }
        let Ok(target_entry) = files::resolve(handles[0]) else {
            self.answer(
                id,
                files::write_save_target_err_answer(files::SaveFileError::Unavailable),
            );
            return Ok(());
        };
        let payload = match target_token {
            RawPayload::Bytes(bytes) => {
                if bytes.len() > files::MAX_SAVE_INLINE_BYTES {
                    self.answer(
                        id,
                        files::write_save_target_err_answer(files::SaveFileError::TooLarge),
                    );
                    return Ok(());
                }
                files::SavePayload::Bytes(bytes.to_vec())
            }
            RawPayload::File { token, start, len } => {
                let Ok(entry) = files::resolve(token) else {
                    self.answer(
                        id,
                        files::write_save_target_err_answer(files::SaveFileError::Unavailable),
                    );
                    return Ok(());
                };
                if !start.checked_add(len).is_some_and(|end| end <= entry.size) {
                    self.answer(
                        id,
                        files::write_save_target_err_answer(files::SaveFileError::Unavailable),
                    );
                    return Ok(());
                }
                files::SavePayload::File { entry, start, len }
            }
        };
        let Some(state) = target_entry.take_save_target() else {
            self.answer(
                id,
                files::write_save_target_err_answer(files::SaveFileError::Unavailable),
            );
            return Ok(());
        };
        let work_options = WorkOptions {
            timeout: 0,
            timed_out: Vec::new(),
            finish_on_cancel: false,
            unavailable: files::write_save_target_err_answer(files::SaveFileError::Refused),
        };
        self.spawn(id, work_options, move |stop, _| {
            Outcome::Bytes(files::run_save_target_write(payload, state, stop))
        });
        Ok(())
    }

    pub(crate) fn deliver_folder(
        &mut self,
        node: u32,
        handler: u32,
        path: Option<PathBuf>,
    ) -> Result<()> {
        file_operations()?;
        let (record, handles) = files::folder_selection(path);
        self.send_files(node, handler, record, handles)
    }

    pub(crate) fn deliver_paths(
        &mut self,
        node: u32,
        handler: u32,
        paths: Vec<PathBuf>,
    ) -> Result<()> {
        file_operations()?;
        if let Some((record, handles)) = files::selection(paths) {
            self.send_files(node, handler, record, handles)?;
        }
        Ok(())
    }

    fn send_files(
        &self,
        node: u32,
        handler: u32,
        record: Vec<u8>,
        handles: Vec<u64>,
    ) -> Result<()> {
        if self
            .send
            .send(Event::Files {
                node,
                handler,
                record,
                handles: FileHandles::new(handles),
            })
            .is_err()
        {
            return Err("window closed while delivering file capabilities".into());
        }
        Ok(())
    }

    /// Run a Save As in spec mode immediately, or return a deferred modal
    /// dialog for interactive mode so `App` is not borrowed during the dialog.
    pub(crate) fn prepare_save(
        &mut self,
        owner: HWND,
        token: u64,
        start: u64,
        len: u64,
        name: String,
    ) -> Result<Option<ModalDialog>> {
        file_operations()?;
        if let Some(spec) = &self.spec {
            if !valid_file_name(&name) {
                return Err("spec save needs an ordinary file name without a path".into());
            }
            let saved = spec.options.output.join("saved");
            std::fs::create_dir_all(&saved).map_err(storage_error)?;
            let job = files::save_to(token, start, len, saved.join(&name))?;
            self.spawn_save_job(owner, job)?;
            return Ok(None);
        }
        Ok(Some(ModalDialog::Save {
            owner,
            token,
            start,
            len,
            name,
        }))
    }

    fn spawn_save_job(&mut self, owner: HWND, job: files::SaveJob) -> Result<()> {
        self.saving.fetch_add(1, Ordering::AcqRel);
        let saving = Arc::clone(&self.saving);
        let failed = self.saved.0.clone();
        let owner = owner as usize;
        let spawned = std::thread::Builder::new()
            .name("roc-save".into())
            .spawn(move || {
                let saved = {
                    let _span = work::span(Span::SaveJob);
                    job()
                };
                observe::flush_thread();
                if let Err(error) = saved {
                    let _ = failed.send((owner, error));
                }
                saving.fetch_sub(1, Ordering::AcqRel);
                crate::win32::wake_pump();
            });
        match spawned {
            Ok(thread) => {
                self.save_threads.retain(|running| !running.is_finished());
                self.save_threads.push(thread);
                Ok(())
            }
            Err(_) => {
                self.saving.fetch_sub(1, Ordering::AcqRel);
                Err("could not start the Save As copy".into())
            }
        }
    }

    fn drain_save_errors(&self) -> Vec<ModalDialog> {
        let mut dialogs = Vec::new();
        for (owner, message) in self.saved.1.try_iter() {
            if self.spec.is_some() {
                eprintln!("spec save failed: {message}");
                continue;
            }
            dialogs.push(ModalDialog::SaveError {
                owner: owner as HWND,
                message,
            });
        }
        dialogs
    }

    #[cfg(test)]
    pub(crate) fn queue_save_failure_for_test(&self, owner: HWND, message: String) {
        let _ = self.saved.0.send((owner as usize, message));
    }

    #[cfg(test)]
    fn worker_pool_initialized_for_test(&self) -> bool {
        self.workers
            .as_ref()
            .is_some_and(worker_coordinator::WorkerCoordinator::pool_initialized)
    }

    #[cfg(test)]
    fn worker_capacity(&mut self) -> scheduler::Capacity {
        self.workers_mut().capacity()
    }

    #[cfg(test)]
    fn submit_test_worker(
        &mut self,
        id: u64,
        request: workers::JobRequest,
        maker: worker_coordinator::BodyMaker,
    ) -> bool {
        if observe::admits(Detail::Standard) {
            note(id, WORKER_KIND, EffectEvent::Requested, 0, "");
            self.remember_kind(id, WORKER_KIND);
        }
        let ok = self.workers_mut().submit(id, request, maker);
        self.note_queue();
        ok
    }

    #[cfg(test)]
    fn spawn_blocking_effect_for_test(
        &mut self,
        id: u64,
        work: impl FnOnce() -> Outcome + Send + 'static,
    ) {
        self.spawn(
            id,
            WorkOptions {
                timeout: 0,
                timed_out: Vec::new(),
                finish_on_cancel: false,
                unavailable: vec![11, 6],
            },
            move |_, _| work(),
        );
    }
}

#[cfg(test)]
pub(crate) fn test_ask_files_outcome(id: u64, path: PathBuf) -> (ModalOutcome, Vec<u64>) {
    let (body, handles) = files::selection(vec![path]).expect("mint test file handle");
    let tokens = handles.clone();
    let record = service_answer(true, 75, handles.len(), &body);
    (
        ModalOutcome::AskFiles {
            id,
            record,
            handles: FileHandles(handles),
        },
        tokens,
    )
}

#[cfg(test)]
pub(crate) fn file_handle_live(token: u64) -> bool {
    files::resolve(token).is_ok()
}

#[cfg(test)]
pub(crate) fn discard_test_file_handles(tokens: Vec<u64>) {
    files::discard_entries(tokens);
}

impl Drop for Effects {
    fn drop(&mut self) {
        if self.clipboard_listener_active {
            clipboard::remove_listener(self.clipboard_hwnd);
            self.clipboard_listener_active = false;
        }
        self.workers.take();
        for flight in self.flights.values() {
            flight.cancelled.cancel();
        }
        // A copy writes straight into the chosen file, so let it finish
        // before the process exits rather than leave the file truncated.
        for thread in self.save_threads.drain(..) {
            let _ = thread.join();
        }
        for dialog in self.drain_save_errors() {
            if let ModalDialog::SaveError { owner, message } = dialog {
                show_save_error(owner, &message);
            }
        }
        handles::publish_page();
    }
}

pub(crate) fn resolve_raster(
    token: u64,
    start: u64,
    len: u64,
) -> Result<Arc<crate::raster::Pixels>> {
    if start != 0 || len != 0 {
        return Err("a raster capability cannot be sliced".into());
    }
    files::resolve(token)?
        .image
        .ok_or_else(|| "expected a raster capability".into())
}

/// A byte range of a file capability, checked on the window thread and
/// read later on a worker (`buffer_bridge`). It holds the file open, so
/// Roc may drop its handle once the command is sent.
#[derive(Clone)]
pub(crate) struct FileSlice {
    entry: files::Entry,
    start: u64,
    len: u64,
}

impl FileSlice {
    /// The number of bytes the slice reads.
    pub(crate) fn len(&self) -> u64 {
        self.len
    }

    /// Read the range. A file that shrank since the check fails.
    pub(crate) fn read(&self) -> std::io::Result<Vec<u8>> {
        self.entry.read_range(self.start, self.len)
    }
}

/// Media decoders request bounded blocks, so the file itself can exceed
/// the limit for a single in-memory read. Keep the original open file.
impl FileSlice {
    #[cfg(test)]
    pub(crate) fn demo() -> Self {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../examples/media-player/assets/clips/signal.mp4");
        let entry = files::Entry::open_picked(&path).unwrap();
        Self {
            start: 0,
            len: entry.size,
            entry,
        }
    }

    pub(crate) fn media(token: u64, start: u64, len: u64) -> Option<Self> {
        let entry = files::resolve(token).ok()?;
        if entry.folder.is_some() || entry.image.is_some() || start.checked_add(len)? > entry.size {
            return None;
        }
        Some(Self { entry, start, len })
    }

    pub(crate) fn asset(name: &str) -> Option<Self> {
        let entry = files::Entry::open_asset(name).ok()?;
        Some(Self {
            start: 0,
            len: entry.size,
            entry,
        })
    }

    pub(crate) fn extension(&self) -> &str {
        self.entry
            .path()
            .and_then(|p| p.extension())
            .and_then(|s| s.to_str())
            .filter(|ext| ext.len() <= 12 && ext.bytes().all(|b| b.is_ascii_alphanumeric()))
            .unwrap_or("mp4")
    }
}

/// The range `start..start + len` of file handle `token`. A folder, a
/// decoded raster or a range outside the file is refused.
pub(crate) fn resolve_file_slice(token: u64, start: u64, len: u64) -> Result<FileSlice> {
    let entry = files::resolve(token)?;
    if entry.folder.is_some() || entry.image.is_some() {
        return Err("expected a file capability".into());
    }
    entry
        .check_range(start, len)
        .map_err(|error| format!("file range: {error}"))?;
    Ok(FileSlice { entry, start, len })
}

/// Record one lifecycle event of effect `id`, if the observatory records
/// effects. On a worker thread the turn is the job's id.
#[inline]
fn note(id: u64, kind: u16, event: EffectEvent, bytes: u64, outcome: &'static str) {
    if observe::admits(Detail::Standard) {
        observe::emit(observe::Record::Effect(observe::Effect {
            effect_id: id,
            kind,
            event,
            at: work::ticks(),
            bytes,
            outcome,
            turn: observe::current_turn(),
        }));
        let action = match event {
            EffectEvent::Requested => return,
            EffectEvent::Waiting | EffectEvent::Queued => "wait",
            EffectEvent::Started => "startWork",
            EffectEvent::Progress => "progress",
            EffectEvent::Completed => "complete",
            EffectEvent::TimedOut => "timedOut",
            EffectEvent::Cancelled => "cancelEffect",
            EffectEvent::Delivered => "resultDelivered",
        };
        let code = match outcome {
            "" | "ok" => 0,
            "error" => 1,
            "failed" => 2,
            "cancelled" => 3,
            "timed-out" => 4,
            _ => 5,
        };
        let instance = id.to_string();
        observe::emit_transition_step(
            "effect_records",
            &instance,
            action,
            format!("{id} {kind} {code}"),
        );
        if event == EffectEvent::Cancelled {
            observe::emit_transition_step(
                "service_requests",
                &instance,
                "cancelEffect",
                instance.clone(),
            );
        }
    }
}

fn record_answer_transitions(id: u64, record: &[u8]) {
    if record.len() >= 8 && record[0] == 32 {
        let ends = record[1];
        let tag = u16::from_le_bytes([record[2], record[3]]);
        let handles = u32::from_le_bytes([record[4], record[5], record[6], record[7]]);
        let instance = id.to_string();
        observe::emit_transition_step(
            "service_requests",
            &instance,
            "answer",
            format!("{id} {tag} {ends} {handles} {id}"),
        );
    }
}

impl Outcome {
    /// The size of the answer, for the observatory: the payload or the
    /// worker's output, and pixel bytes for a decoded image.
    fn bytes(&self) -> u64 {
        match self {
            Outcome::Bytes(payload) | Outcome::Progress(payload) => payload.len() as u64,
            Outcome::Work { output, .. } => output.len() as u64,
            Outcome::Raster(pixels) => pixels.bgra.len() as u64,
            Outcome::Audio(_)
            | Outcome::Folder { .. }
            | Outcome::FolderEntries { .. }
            | Outcome::FolderSubdirectories { .. }
            | Outcome::FolderOpen { .. }
            | Outcome::Entry { .. }
            | Outcome::FolderWrite { .. } => 0,
        }
    }
}

fn storage_error(error: io::Error) -> String {
    format!("could not update local storage: {error}")
}
fn millis(ms: u32) -> Duration {
    Duration::from_millis(u64::from(ms))
}
fn put_string(output: &mut Vec<u8>, string: &str) {
    output.extend((string.len() as u32).to_le_bytes());
    output.extend(string.as_bytes());
}

fn read_declared_env(declared: &[String]) -> HashMap<String, String> {
    read_declared_env_with(declared, |key| std::env::var_os(key))
}

fn read_declared_env_with(
    declared: &[String],
    mut lookup: impl FnMut(&str) -> Option<std::ffi::OsString>,
) -> HashMap<String, String> {
    let mut out = HashMap::new();
    for key in declared {
        if let Some(raw) = lookup(key)
            && let Some(text) = raw.to_str()
            && text.len() <= MAX_ENV_VALUE_BYTES
        {
            out.insert(key.clone(), text.to_owned());
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spec_options(worker_limit: usize) -> SpecOptions {
        SpecOptions {
            storage: PathBuf::new(),
            output: PathBuf::new(),
            local: Vec::new(),
            session: Vec::new(),
            env: Vec::new(),
            initial_time: 0,
            live_time: false,
            live_http: false,
            live_entropy: false,
            regional: Default::default(),
            machine_id: None,
            worker_limit,
            launch_url: None,
            launch_files: Vec::new(),
        }
    }

    fn work_options() -> WorkOptions {
        WorkOptions {
            timeout: 0,
            timed_out: service_answer(true, 7, 0, &[]),
            finish_on_cancel: false,
            unavailable: vec![11, 6],
        }
    }

    type Gate = Arc<(std::sync::Mutex<bool>, std::sync::Condvar)>;

    /// A job stuck in a native call that ignores its stop flag until the
    /// gate opens, as a blocking WinHTTP or decode call does.
    fn stalled(
        gate: &Gate,
        answer: u8,
    ) -> impl FnOnce(&Stop, &dyn Fn(Vec<u8>)) -> Outcome + Send + 'static {
        let gate = Arc::clone(gate);
        move |_, _| {
            wait_open(&gate);
            Outcome::Bytes(vec![answer])
        }
    }

    /// Block until the test opens the gate. The deadline is far beyond any
    /// healthy run; it turns a failed assertion that never opens the gate
    /// into a panic instead of a worker thread stuck forever.
    fn wait_open(gate: &Gate) {
        const DEADLINE: Duration = Duration::from_secs(60);
        let (open, opened) = &**gate;
        let guard = open
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let (_open, waited) = opened
            .wait_timeout_while(guard, DEADLINE, |open| !*open)
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        assert!(
            !waited.timed_out(),
            "test gate stayed closed for {DEADLINE:?}; the test failed before opening it"
        );
    }

    fn open(gate: &Gate) {
        *gate.0.lock().unwrap() = true;
        gate.1.notify_all();
    }

    /// Poll until `wanted` answers arrive or five seconds pass.
    fn answers(
        effects: &mut Effects,
        receive: &mpsc::Receiver<Event>,
        wanted: usize,
    ) -> std::collections::BTreeMap<u64, Vec<u8>> {
        let mut answers = std::collections::BTreeMap::new();
        let deadline = Instant::now() + Duration::from_secs(5);
        while answers.len() < wanted && Instant::now() < deadline {
            effects.poll();
            for event in receive.try_iter() {
                if let Event::Answer { id, record, .. } = event {
                    answers.insert(id, record);
                }
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        answers
    }

    #[test]
    fn the_observatory_records_effect_lifecycles_and_job_spans() {
        use crate::observe::sqlite::{self, Db};
        let _session = crate::observe::tests::session_lock();
        if let Err(error) = sqlite::available() {
            eprintln!("skipping: {error}");
            return;
        }
        let dir = std::env::temp_dir().join(format!("roc-effects-observe-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("capture.db");
        observe::start(observe::Config::new(path.clone(), Detail::Standard)).unwrap();

        // Ids no other test uses, since every thread records while the
        // session runs.
        const CLOCK: u64 = 7_000_001;
        const REGIONAL: u64 = 7_000_002;
        const TIMER: u64 = 7_000_003;
        const INTERVAL: u64 = 7_000_004;
        const WORKER: u64 = 7_000_005;
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        let none = &mut Reader::new(&[]);
        effects.start(CLOCK, 42, 0, &[], none).unwrap();
        effects.start(REGIONAL, 43, 0, &[], none).unwrap();
        let delay = 5u32.to_le_bytes();
        effects
            .start(TIMER, 3, 0, &[], &mut Reader::new(&delay))
            .unwrap();
        let delay = 60_000u32.to_le_bytes();
        effects
            .start(INTERVAL, 4, 0, &[], &mut Reader::new(&delay))
            .unwrap();
        assert_eq!(effects.kind_of(REGIONAL), Some(43));
        effects.cancel(INTERVAL);
        // A worker job whose scratch arena allocation is freed before it
        // returns and whose remaining arena allocation is released wholesale
        // when the job finishes.
        struct TestBody<F: FnMut() + Send>(F);
        impl<F: FnMut() + Send> preempt::JobBody for TestBody<F> {
            fn execute(&mut self) {
                (self.0)();
            }
        }
        effects.submit_test_worker(
            WORKER,
            workers::JobRequest {
                task: "example.org/heap/test".into(),
                input: Vec::new(),
                files: Vec::new(),
                prep: None,
                timeout: 0,
                finish_on_cancel: false,
                memory_expect_mib: 0,
                memory_limit_mib: 0,
                arrival_seq: 1,
                stream: None,
            },
            worker_coordinator::BodyMaker::Closure(Arc::new(|_req, slot| {
                Box::new(TestBody(move || {
                    let scratch = crate::abi::RocList::owned_bytes(&vec![7u8; 1 << 20]);
                    // SAFETY: The job holds the only reference to its list.
                    unsafe { scratch.release_bytes() };
                    // Leave one 4096-byte block live in the arena so wholesale
                    // release records `retained_bytes` and `arena_released`.
                    let _kept = crate::abi::RocList::owned_bytes(&[1; 4096]);
                    *slot.lock().unwrap() = Some(Ok((vec![1], Vec::new())));
                }))
            })),
        );
        let answered = answers(&mut effects, &receive, 4);
        assert_eq!(
            answered.keys().copied().collect::<Vec<_>>(),
            vec![CLOCK, REGIONAL, TIMER, WORKER]
        );
        let deadline = Instant::now() + Duration::from_secs(5);
        while !effects.work_done() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(effects.work_done());
        drop(effects);
        observe::flush_thread();
        observe::stop(observe::Ending::Normal);

        let db = Db::open(&path, sqlite::OPEN_READWRITE).unwrap();
        let rows = |sql: &str, columns| db.query_rows(sql, columns).unwrap();
        let events = |id: u64| {
            rows(
                &format!(
                    "SELECT e.event, e.kind, t.name, e.outcome, e.turn_id, e.bytes                      FROM effects AS e JOIN threads AS t ON t.id = e.thread_id                      WHERE e.effect_id = {id} ORDER BY e.ts_ns, e.id"
                ),
                6,
            )
        };
        let field = |row: &Vec<Option<String>>, at: usize| row[at].clone().unwrap_or_default();
        let names = |id: u64| {
            events(id)
                .iter()
                .map(|row| field(row, 0))
                .collect::<Vec<_>>()
        };

        assert_eq!(names(CLOCK), ["requested", "completed"]);
        assert_eq!(
            names(REGIONAL),
            ["requested", "queued", "started", "completed"]
        );
        assert_eq!(names(TIMER), ["requested", "completed"]);
        assert_eq!(names(INTERVAL), ["requested", "cancelled"]);
        let regional = events(REGIONAL);
        assert!(regional.iter().all(|row| field(row, 1) == "43"));
        let ui = field(&regional[0], 2);
        assert_eq!(
            field(&regional[1], 2),
            ui,
            "queued on the requesting thread"
        );
        assert_eq!(field(&regional[2], 2), "roc-effect", "started on a worker");
        assert_eq!(
            field(&regional[3], 2),
            "roc-effect",
            "completed on a worker"
        );
        assert_ne!(ui, "roc-effect");
        assert_eq!(field(&regional[3], 3), "ok");
        assert!(field(&regional[3], 5).parse::<u64>().unwrap() > 0);
        let job = field(&regional[2], 4);
        assert_ne!(job, "0", "the job has its own id");
        assert_eq!(field(&regional[3], 4), job);
        assert_eq!(field(&events(CLOCK)[1], 3), "ok");
        assert_eq!(field(&events(INTERVAL)[1], 1), "4");

        let job = rows(
            &format!(
                "SELECT task, wait, peak_bytes, retained_bytes, outcome, \
                 started_ns >= queued_ns AND ended_ns >= started_ns \
                 FROM worker_jobs WHERE effect_id = {WORKER}"
            ),
            6,
        );
        assert_eq!(job.len(), 1, "{job:?}");
        let number = |at: usize| field(&job[0], at).parse::<u64>().unwrap();
        assert_eq!(field(&job[0], 0), "example.org/heap/test");
        assert_eq!(field(&job[0], 1), "none");
        assert!(
            number(2) > 1 << 20,
            "the peak counts the freed scratch list"
        );
        assert!(
            (4096..8192).contains(&number(3)),
            "the kept list is retained until wholesale arena release: {}",
            number(3)
        );
        assert_eq!(field(&job[0], 4), "ok");
        assert_eq!(number(5), 1);

        let spans = rows(
            &format!(
                "SELECT t.name, s.depth, s.end_ns >= s.start_ns FROM spans AS s                  JOIN threads AS t ON t.id = s.thread_id                  WHERE s.span = 'effect-job' AND s.arg = {REGIONAL}"
            ),
            3,
        );
        assert_eq!(spans.len(), 1, "{spans:?}");
        assert_eq!(
            spans[0],
            [
                Some("roc-effect".into()),
                Some("0".into()),
                Some("1".into())
            ]
        );
        drop(db);
        let _ = std::fs::remove_dir_all(&dir);
    }

    // effects-1: before the fix a cancelled job kept its slot until its
    // thread returned, so after 100 cancelled stalled requests the next
    // effect answered "unavailable" (production) or never started (specs).
    #[test]
    fn cancelled_jobs_release_their_slots_in_production_and_specs() {
        for spec in [false, true] {
            let (send, receive) = mpsc::channel();
            let mut effects = Effects::new(send, Declarations::default()).unwrap();
            if spec {
                effects.spec = Some(SpecState::new(spec_options(32)));
            }
            let gate: Gate = Arc::default();
            for id in 1..=100 {
                effects.spawn(id, work_options(), stalled(&gate, 1));
            }
            for id in 1..=100 {
                effects.cancel(id);
            }
            effects.spawn(101, work_options(), |_, _| Outcome::Bytes(vec![42]));
            let answers = answers(&mut effects, &receive, 1);
            open(&gate);
            assert_eq!(
                answers.into_iter().collect::<Vec<_>>(),
                vec![(101, vec![42])],
                "spec mode {spec}"
            );
        }
    }

    // effects-2: before the fix production refused effects past 32 in
    // flight while specs queued them, so the same script answered 8 of 40
    // jobs "unavailable" only in production.
    #[test]
    fn production_and_specs_admit_the_same_burst() {
        let run = |spec: bool| {
            let (send, receive) = mpsc::channel();
            let mut effects = Effects::new(send, Declarations::default()).unwrap();
            if spec {
                effects.spec = Some(SpecState::new(spec_options(32)));
            }
            let gate: Gate = Arc::default();
            for id in 1..=40 {
                effects.spawn(id, work_options(), stalled(&gate, id as u8));
            }
            open(&gate);
            answers(&mut effects, &receive, 40)
        };
        let production = run(false);
        assert_eq!(production.len(), 40);
        assert!(
            production
                .iter()
                .all(|(&id, answer)| *answer == vec![id as u8])
        );
        assert_eq!(production, run(true));
    }

    #[test]
    fn stop_cancel_synchronizes_close_before_unguard_returns() {
        use std::sync::atomic::AtomicUsize;

        static CLOSE_ENTERED: AtomicBool = AtomicBool::new(false);
        static CLOSE_FINISHED: AtomicBool = AtomicBool::new(false);
        static CLOSE_COUNT: AtomicUsize = AtomicUsize::new(0);

        fn slow_close(_handle: usize) {
            CLOSE_COUNT.fetch_add(1, Ordering::AcqRel);
            CLOSE_ENTERED.store(true, Ordering::Release);
            std::thread::sleep(Duration::from_millis(50));
            CLOSE_FINISHED.store(true, Ordering::Release);
        }

        CLOSE_ENTERED.store(false, Ordering::Release);
        CLOSE_FINISHED.store(false, Ordering::Release);
        CLOSE_COUNT.store(0, Ordering::Release);

        let stop = Arc::new(Stop::default());
        assert!(stop.guard(0x1234, slow_close));

        let canceller = {
            let stop = Arc::clone(&stop);
            std::thread::spawn(move || stop.cancel())
        };
        while !CLOSE_ENTERED.load(Ordering::Acquire) {
            std::thread::yield_now();
        }
        // `unguard()` must wait for `cancel()`'s `slow_close` to finish.
        assert!(!stop.unguard());
        assert!(
            CLOSE_FINISHED.load(Ordering::Acquire),
            "unguard returned before cancel finished closing the handle"
        );
        canceller.join().unwrap();
        assert_eq!(CLOSE_COUNT.load(Ordering::Acquire), 1);
    }

    #[test]
    fn raw_clipboard_denial_leaves_a_native_copy_and_its_fixture_available() {
        COPY_TEXT.set(None);
        COPY_IMAGE.set(None);
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        // Without Grants.clipboard, raw clipboard text returns NotGranted (253),
        // copy_from_button reports "not-granted", and image copy returns Err(253).
        let mut ungranted_req = Reader::new(b"\x01\0\0\0a\x00");
        effects.start(41, 19, 0, &[], &mut ungranted_req).unwrap();
        let Event::Answer {
            id,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected NotGranted clipboard answer");
        };
        assert_eq!((id, payload), (41, service_answer(true, 24, 0, &[253])));
        assert_eq!(
            effects.copy_from_button(std::ptr::null_mut(), "a"),
            "not-granted"
        );
        assert_eq!(
            effects.copy_image_png_bytes(std::ptr::null_mut(), b""),
            Err(253)
        );

        install_clipboard();
        effects.spec = Some(SpecState::new(SpecOptions {
            storage: PathBuf::new(),
            output: PathBuf::new(),
            local: Vec::new(),
            session: Vec::new(),
            env: Vec::new(),
            initial_time: 0,
            live_time: false,
            live_http: false,
            live_entropy: false,
            regional: Default::default(),
            machine_id: None,
            worker_limit: 1,
            launch_url: None,
            launch_files: Vec::new(),
        }));
        effects.spec_mut().unwrap().clipboard_busy = true;
        let mut request = Reader::new(b"\x01\0\0\0a\x00\x55");
        effects.start(42, 19, 0, &[], &mut request).unwrap();
        assert_eq!(request.u8().unwrap(), 0x55);
        let Event::Answer {
            id,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected a clipboard denial");
        };
        assert_eq!((id, payload), (42, service_answer(true, 24, 0, &[1])));
        assert_eq!(effects.pending(), 0);
        assert_eq!(effects.spec().unwrap().clipboard_writes, 0);
        assert_eq!(
            effects.copy_from_button(std::ptr::null_mut(), "a"),
            "unavailable"
        );
        assert_eq!(
            effects.copy_from_button(std::ptr::null_mut(), "a"),
            "copied"
        );
        assert_eq!(effects.spec().unwrap().clipboard_text, "a");
    }

    #[test]
    fn folder_service_kinds_deliver_expected_wire_tags_and_handles() {
        struct Scratch(PathBuf);
        impl Drop for Scratch {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        fn wait_event(
            effects: &mut Effects,
            receive: &mpsc::Receiver<Event>,
        ) -> (u64, Vec<u8>, Vec<u64>) {
            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                effects.poll();
                if let Ok(event) = receive.try_recv() {
                    return match event {
                        Event::Turn {
                            handler, payload, ..
                        } => (u64::from(handler), payload, Vec::new()),
                        Event::Files {
                            handler,
                            record,
                            handles,
                            ..
                        } => (u64::from(handler), record, handles.take()),
                        Event::Answer {
                            id,
                            record,
                            handles,
                        } => (id, record, handles.take()),
                    };
                }
                std::thread::sleep(Duration::from_millis(2));
            }
            panic!("timed out waiting for folder service event");
        }

        fn decode_answer(bytes: &[u8]) -> (u16, u32, &[u8]) {
            let mut r = Reader::new(bytes);
            assert_eq!(r.u8().unwrap(), 32);
            assert_eq!(r.u8().unwrap(), 1);
            let tag = r.u16().unwrap();
            let handles = r.u32().unwrap();
            let len = r.u32().unwrap() as usize;
            let body = r.raw(len).unwrap();
            assert!(r.done());
            (tag, handles, body)
        }

        install_files();
        let root = Scratch(std::env::temp_dir().join(format!(
            "roc-effects-folders-{}-{}",
            std::process::id(),
            files::next_token()
        )));
        std::fs::create_dir_all(root.0.join("sub")).unwrap();
        std::fs::write(root.0.join("alpha.txt"), "hello").unwrap();
        std::fs::write(root.0.join("sub").join("inner.csv"), "1,2").unwrap();

        let (_, folder_tokens) = files::folder_selection(Some(root.0.clone()));
        let folder_token = folder_tokens[0];
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();

        // Kind 40: Folder.files
        let mut list_req = Vec::new();
        list_req.extend_from_slice(&0u64.to_le_bytes());
        list_req.extend_from_slice(&0u64.to_le_bytes());
        list_req.extend_from_slice(&16u16.to_le_bytes());
        put_string(&mut list_req, "");
        effects
            .start(1, 40, 0, &[folder_token], &mut Reader::new(&list_req))
            .unwrap();
        let (id, record, handles) = wait_event(&mut effects, &receive);
        assert_eq!(id, 1);
        let (tag, handle_count, body) = decode_answer(&record);
        assert_eq!((tag, handle_count, handles.len()), (40, 1, 1));
        assert_eq!(body[0], 0);
        assert_eq!(u32::from_le_bytes(body[1..5].try_into().unwrap()), 1);
        files::discard_entries(handles);

        // Kind 47: Folder.children / entries
        effects
            .start(2, 47, 0, &[folder_token], &mut Reader::new(&list_req))
            .unwrap();
        let (id, record, handles) = wait_event(&mut effects, &receive);
        assert_eq!(id, 2);
        let (tag, handle_count, body) = decode_answer(&record);
        assert_eq!((tag, handle_count, handles.len()), (51, 2, 2));
        assert_eq!(body[0], 0);
        assert_eq!(u32::from_le_bytes(body[1..5].try_into().unwrap()), 2);
        assert_eq!(&body[5..7], &[0, 1]);
        files::discard_entries(handles);

        // Kind 45: Folder.subdirectory (Ok -> tag 47, InvalidName -> tag 48 code 2)
        let mut sub_req = Vec::new();
        sub_req.extend_from_slice(&0u64.to_le_bytes());
        sub_req.extend_from_slice(&0u64.to_le_bytes());
        put_string(&mut sub_req, "sub");
        effects
            .start(3, 45, 0, &[folder_token], &mut Reader::new(&sub_req))
            .unwrap();
        let (id, record, handles) = wait_event(&mut effects, &receive);
        assert_eq!(id, 3);
        let (tag, handle_count, _) = decode_answer(&record);
        assert_eq!((tag, handle_count, handles.len()), (47, 1, 1));
        assert!(files::resolve(handles[0]).unwrap().folder.is_some());
        files::discard_entries(handles);

        let mut bad_req = Vec::new();
        bad_req.extend_from_slice(&0u64.to_le_bytes());
        bad_req.extend_from_slice(&0u64.to_le_bytes());
        put_string(&mut bad_req, "../escape");
        effects
            .start(4, 45, 0, &[folder_token], &mut Reader::new(&bad_req))
            .unwrap();
        let (id, record, handles) = wait_event(&mut effects, &receive);
        assert_eq!(id, 4);
        assert!(handles.is_empty());
        assert_eq!(decode_answer(&record), (48, 0, &[2u8][..]));

        // Kind 46: Folder.file (Ok -> tag 49, NotFound -> tag 50 code 1)
        let mut file_req = Vec::new();
        file_req.extend_from_slice(&0u64.to_le_bytes());
        file_req.extend_from_slice(&0u64.to_le_bytes());
        put_string(&mut file_req, "sub/inner.csv");
        effects
            .start(5, 46, 0, &[folder_token], &mut Reader::new(&file_req))
            .unwrap();
        let (id, record, handles) = wait_event(&mut effects, &receive);
        assert_eq!(id, 5);
        let (tag, handle_count, _) = decode_answer(&record);
        assert_eq!((tag, handle_count, handles.len()), (49, 1, 1));
        assert_eq!(
            files::resolve(handles[0])
                .unwrap()
                .read_range(0, 3)
                .unwrap(),
            b"1,2"
        );
        files::discard_entries(handles);

        let mut missing_req = Vec::new();
        missing_req.extend_from_slice(&0u64.to_le_bytes());
        missing_req.extend_from_slice(&0u64.to_le_bytes());
        put_string(&mut missing_req, "sub/missing.csv");
        effects
            .start(6, 46, 0, &[folder_token], &mut Reader::new(&missing_req))
            .unwrap();
        let (id, record, handles) = wait_event(&mut effects, &receive);
        assert_eq!(id, 6);
        assert!(handles.is_empty());
        assert_eq!(decode_answer(&record), (50, 0, &[1u8][..]));

        files::discard_entries(folder_tokens);
    }

    // Folder services once timed out with an empty answer under their error
    // tag and refused with Unavailable; the Roc readers' catch-all turned
    // both, and anything malformed, into Unavailable.
    #[test]
    fn folder_services_answer_timeouts_and_refusals_with_their_own_codes() {
        let pair = |options: WorkOptions| (options.timed_out, options.unavailable);
        assert_eq!(
            pair(folder_list_options(41)),
            (
                service_answer(true, 41, 0, &[2]),
                service_answer(true, 41, 0, &[3])
            )
        );
        assert_eq!(
            pair(folder_list_options(52)),
            (
                service_answer(true, 52, 0, &[2]),
                service_answer(true, 52, 0, &[3])
            )
        );
        for tag in [48, 50] {
            assert_eq!(
                pair(folder_open_options(tag)),
                (
                    service_answer(true, tag, 0, &[4]),
                    service_answer(true, tag, 0, &[5])
                )
            );
        }
        assert_eq!(
            pair(bookmark_open_options()),
            (
                service_answer(true, 58, 0, &[3]),
                service_answer(true, 58, 0, &[4])
            )
        );
        assert_eq!(
            pair(path_open_options(bookmarks::open_folder_err)),
            (
                service_answer(true, 60, 0, &[6]),
                service_answer(true, 60, 0, &[7])
            )
        );
        assert_eq!(
            pair(path_open_options(bookmarks::open_file_err)),
            (
                service_answer(true, 62, 0, &[6]),
                service_answer(true, 62, 0, &[7])
            )
        );
        assert_eq!(
            folder_write::error(64, folder_write::WriteError::Refused),
            service_answer(true, 64, 0, &[8])
        );

        // A listing whose handle is not a held folder is Unavailable, not an
        // empty answer.
        install_files();
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        let mut request = Vec::new();
        request.extend_from_slice(&0u64.to_le_bytes());
        request.extend_from_slice(&0u64.to_le_bytes());
        request.extend_from_slice(&16u16.to_le_bytes());
        put_string(&mut request, "");
        effects
            .start(1, 40, 0, &[0], &mut Reader::new(&request))
            .unwrap();
        effects
            .start(2, 47, 0, &[0], &mut Reader::new(&request))
            .unwrap();
        let answered = answers(&mut effects, &receive, 2);
        assert_eq!(answered.get(&1), Some(&service_answer(true, 41, 0, &[1])));
        assert_eq!(answered.get(&2), Some(&service_answer(true, 52, 0, &[1])));
    }

    #[test]
    fn programmatic_pickers_return_unavailable_without_files_or_in_spec_mode() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();

        let mut payload = vec![1];
        payload.extend_from_slice(&1u32.to_le_bytes());
        put_string(&mut payload, "CSV Files");
        payload.extend_from_slice(&2u32.to_le_bytes());
        put_string(&mut payload, ".csv");
        put_string(&mut payload, "*.bad");

        // Unregistered FILES feature answers NotGranted (253) cleanly for both kinds.
        FILES.set(None);
        let mut reader = Reader::new(&payload);
        assert!(
            effects
                .prepare_picker(10, 59, null_mut(), &[], &mut reader)
                .unwrap()
                .is_none()
        );
        assert!(reader.done());
        let mut empty = Reader::new(&[]);
        assert!(
            effects
                .prepare_picker(11, 60, null_mut(), &[], &mut empty)
                .unwrap()
                .is_none()
        );
        let Event::Answer {
            id: 10,
            record: files_answer,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected pick_files NotGranted answer");
        };
        assert_eq!(files_answer, service_answer(true, 77, 0, &[253]));
        let Event::Answer {
            id: 11,
            record: folder_answer,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected pick_folder NotGranted answer");
        };
        assert_eq!(folder_answer, service_answer(true, 80, 0, &[253]));

        // Registered FILES feature queues modal dialogs in live mode.
        install_files();
        let mut reader = Reader::new(&payload);
        let Some(ModalDialog::OpenAsk {
            id: 12,
            multiple: true,
            filters,
            ..
        }) = effects
            .prepare_picker(12, 59, null_mut(), &[], &mut reader)
            .unwrap()
        else {
            panic!("expected queued OpenAsk modal dialog");
        };
        assert!(reader.done());
        assert_eq!(
            filters,
            vec![pickers::FileFilter {
                label: "CSV Files".into(),
                extensions: vec!["csv".into()],
            }]
        );
        let mut empty = Reader::new(&[]);
        let Some(ModalDialog::FolderAsk { id: 13, .. }) = effects
            .prepare_picker(13, 60, null_mut(), &[], &mut empty)
            .unwrap()
        else {
            panic!("expected queued FolderAsk modal dialog");
        };

        // Spec mode answers Unavailable without blocking even when FILES is registered.
        effects.spec = Some(SpecState::new(spec_options(1)));
        let mut reader = Reader::new(&payload);
        assert!(
            effects
                .prepare_picker(14, 59, null_mut(), &[], &mut reader)
                .unwrap()
                .is_none()
        );
        let mut empty = Reader::new(&[]);
        assert!(
            effects
                .prepare_picker(15, 60, null_mut(), &[], &mut empty)
                .unwrap()
                .is_none()
        );
        let Event::Answer {
            id: 14,
            record: spec_files,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected spec pick_files unavailable answer");
        };
        assert_eq!(spec_files, service_answer(true, 77, 0, &[]));
        let Event::Answer {
            id: 15,
            record: spec_folder,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected spec pick_folder unavailable answer");
        };
        assert_eq!(spec_folder, service_answer(true, 80, 0, &[]));
    }

    fn encode_save_file_request(
        suggested_name: &str,
        filters: &[(&str, &[&str])],
        default_ext: Option<&str>,
        mode: u8,
        bytes: &[u8],
        file_range: Option<(u64, u64)>,
    ) -> Vec<u8> {
        let mut out = Vec::new();
        put_string(&mut out, suggested_name);
        out.extend((filters.len() as u32).to_le_bytes());
        for (label, exts) in filters {
            put_string(&mut out, label);
            out.extend((exts.len() as u32).to_le_bytes());
            for ext in *exts {
                put_string(&mut out, ext);
            }
        }
        match default_ext {
            None => out.push(0),
            Some(ext) => {
                out.push(1);
                put_string(&mut out, ext);
            }
        }
        out.push(mode);
        match mode {
            0 | 1 => {
                out.extend((bytes.len() as u32).to_le_bytes());
                out.extend(bytes);
            }
            2 => {
                let (start, len) = file_range.unwrap();
                out.extend(start.to_le_bytes());
                out.extend(len.to_le_bytes());
            }
            _ => unreachable!(),
        }
        out
    }

    #[test]
    fn save_file_enforces_grant_gesture_limits_and_spec_scripts() {
        clear_files_for_test();
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();

        let text_req = encode_save_file_request(
            "series-chart.svg",
            &[("SVG Vector Image", &["svg"])],
            Some("svg"),
            1,
            b"<svg/>",
            None,
        );

        // 1. Missing Grants.files -> NotGranted (code 1).
        let mut reader = Reader::new(&text_req);
        assert!(
            effects
                .prepare_save_file(20, null_mut(), true, &[], &mut reader)
                .unwrap()
                .is_none()
        );
        assert!(reader.done());
        let Event::Answer {
            id: 20,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected NotGranted answer");
        };
        assert_eq!(
            payload,
            files::save_file_err_answer(files::SaveFileError::NotGranted)
        );

        // 2. Missing active user gesture -> NotAllowed (code 2).
        install_files();
        let mut reader = Reader::new(&text_req);
        assert!(
            effects
                .prepare_save_file(21, null_mut(), false, &[], &mut reader)
                .unwrap()
                .is_none()
        );
        let Event::Answer {
            id: 21,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected NotAllowed answer");
        };
        assert_eq!(
            payload,
            files::save_file_err_answer(files::SaveFileError::NotAllowed)
        );

        // 3. Invalid suggested filename -> InvalidName (code 6).
        let bad_name_req = encode_save_file_request("../evil.txt", &[], None, 1, b"x", None);
        let mut reader = Reader::new(&bad_name_req);
        assert!(
            effects
                .prepare_save_file(22, null_mut(), true, &[], &mut reader)
                .unwrap()
                .is_none()
        );
        let Event::Answer {
            id: 22,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected InvalidName answer");
        };
        assert_eq!(
            payload,
            files::save_file_err_answer(files::SaveFileError::InvalidName)
        );

        // 4. Live mode queues ModalDialog::SaveFileAsk with decoded metadata.
        let mut reader = Reader::new(&text_req);
        let Some(ModalDialog::SaveFileAsk(req)) = effects
            .prepare_save_file(23, null_mut(), true, &[], &mut reader)
            .unwrap()
        else {
            panic!("expected queued SaveFileAsk modal dialog");
        };
        assert_eq!(req.id, 23);
        let SaveFileAskRequest {
            suggested_name,
            filters,
            default_extension,
            ..
        } = *req;
        assert!(reader.done());
        assert_eq!(suggested_name, "series-chart.svg");
        assert_eq!(
            filters,
            vec![pickers::FileFilter {
                label: "SVG Vector Image".into(),
                extensions: vec!["svg".into()],
            }]
        );
        assert_eq!(default_extension.as_deref(), Some("svg"));

        // 5. Spec mode without scripted outcome answers Unavailable (code 7).
        let mut spec_opts = spec_options(1);
        let scratch = std::env::temp_dir().join(format!(
            "roc-save-file-spec-{}-{}",
            std::process::id(),
            files::next_token()
        ));
        std::fs::create_dir_all(&scratch).unwrap();
        spec_opts.output = scratch.clone();
        effects.spec = Some(SpecState::new(spec_opts));

        let mut reader = Reader::new(&text_req);
        assert!(
            effects
                .prepare_save_file(24, null_mut(), true, &[], &mut reader)
                .unwrap()
                .is_none()
        );
        let Event::Answer {
            id: 24,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected spec Unavailable answer");
        };
        assert_eq!(
            payload,
            files::save_file_err_answer(files::SaveFileError::Unavailable)
        );

        // 6. Spec mode with (cancel-save-file) answers Cancelled (tag 264, [0]).
        effects
            .spec_mut()
            .unwrap()
            .save_file_queue
            .push_back(StubSaveFileOutcome::Cancel);
        let mut reader = Reader::new(&text_req);
        assert!(
            effects
                .prepare_save_file(25, null_mut(), true, &[], &mut reader)
                .unwrap()
                .is_none()
        );
        let Event::Answer {
            id: 25,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected spec Cancelled answer");
        };
        assert_eq!(payload, files::save_file_cancelled_answer());

        // 7. Spec mode with (save-file-at "exports/chart.svg") writes file on background thread.
        effects
            .spec_mut()
            .unwrap()
            .save_file_queue
            .push_back(StubSaveFileOutcome::SaveAt("exports/chart.svg".into()));
        let mut reader = Reader::new(&text_req);
        assert!(
            effects
                .prepare_save_file(26, null_mut(), true, &[], &mut reader)
                .unwrap()
                .is_none()
        );
        let deadline = Instant::now() + Duration::from_secs(5);
        while !effects.work_settled() && Instant::now() < deadline {
            effects.poll();
            std::thread::sleep(Duration::from_millis(5));
        }
        effects.poll();
        let Event::Answer {
            id: 26,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected spec Saved answer");
        };
        assert_eq!(payload, files::save_file_saved_answer("chart.svg", 6));
        assert_eq!(
            std::fs::read(scratch.join("saved").join("exports").join("chart.svg")).unwrap(),
            b"<svg/>"
        );

        // 8. Spec mode rejects traversal path with InvalidName.
        effects
            .spec_mut()
            .unwrap()
            .save_file_queue
            .push_back(StubSaveFileOutcome::SaveAt("../escape.svg".into()));
        let mut reader = Reader::new(&text_req);
        assert!(
            effects
                .prepare_save_file(27, null_mut(), true, &[], &mut reader)
                .unwrap()
                .is_none()
        );
        let Event::Answer {
            id: 27,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected spec traversal InvalidName answer");
        };
        assert_eq!(
            payload,
            files::save_file_err_answer(files::SaveFileError::InvalidName)
        );

        // 9. Spec mode with File payload streams held file handle to disk.
        let src_file = scratch.join("input.dat");
        std::fs::write(&src_file, b"hello-stream-world").unwrap();
        let entry = files::Entry::open_picked(&src_file).unwrap();
        let mut record = Vec::new();
        let tokens = files::mint_entries(vec![entry], &mut record).unwrap();
        let file_req = encode_save_file_request("streamed.dat", &[], None, 2, &[], Some((6, 6)));
        effects
            .spec_mut()
            .unwrap()
            .save_file_queue
            .push_back(StubSaveFileOutcome::SaveAt("streamed.dat".into()));
        let mut reader = Reader::new(&file_req);
        assert!(
            effects
                .prepare_save_file(28, null_mut(), true, &tokens, &mut reader)
                .unwrap()
                .is_none()
        );
        let deadline = Instant::now() + Duration::from_secs(5);
        while !effects.work_settled() && Instant::now() < deadline {
            effects.poll();
            std::thread::sleep(Duration::from_millis(5));
        }
        effects.poll();
        let Event::Answer {
            id: 28,
            record: payload,
            ..
        } = receive.try_recv().unwrap()
        else {
            panic!("expected spec File Saved answer");
        };
        assert_eq!(payload, files::save_file_saved_answer("streamed.dat", 6));
        assert_eq!(
            std::fs::read(scratch.join("saved").join("streamed.dat")).unwrap(),
            b"stream"
        );
        files::discard_entries(tokens);

        let _ = std::fs::remove_dir_all(&scratch);
    }

    #[test]
    fn cancelling_queued_jobs_frees_queue_capacity_while_pool_is_saturated() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects.spec = Some(SpecState::new(spec_options(1)));
        let gate: Gate = Arc::default();

        // Saturate the 1-slot worker pool so subsequent jobs queue.
        effects.spawn(1, work_options(), stalled(&gate, 1));
        for id in 2..=(MAX_QUEUED as u64 + 1) {
            effects.spawn(id, work_options(), |_, _| Outcome::Bytes(vec![2]));
        }
        assert_eq!(effects.queued.len(), MAX_QUEUED);

        // Cancelling queued jobs must immediately free their queue slots.
        for id in 2..=(MAX_QUEUED as u64 + 1) {
            effects.cancel(id);
        }
        assert!(effects.queued.is_empty());

        let next_id = MAX_QUEUED as u64 + 2;
        effects.spawn(next_id, work_options(), |_, _| Outcome::Bytes(vec![99]));
        assert_eq!(effects.queued.len(), 1);
        assert!(receive.try_recv().is_err());

        open(&gate);
        let got = answers(&mut effects, &receive, 2);
        assert_eq!(got.get(&1), Some(&vec![1]));
        assert_eq!(got.get(&next_id), Some(&vec![99]));
        assert!(effects.idle());
    }

    // With preemptive cancellation on the dedicated fiber pool, superseding a
    // running Roc worker job stops it promptly without leaving orphaned threads
    // or blocking non-worker effects on `pool.rs`.
    #[test]
    fn superseded_roc_jobs_preempt_promptly_and_do_not_block_effects() {
        struct SpinBody<F: FnMut() + Send>(F);
        impl<F: FnMut() + Send> preempt::JobBody for SpinBody<F> {
            fn execute(&mut self) {
                (self.0)();
            }
        }

        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        let entered = Arc::new(AtomicUsize::new(0));

        const LAST: u64 = 12;
        for id in 1..=LAST {
            if id > 1 {
                effects.cancel(id - 1);
            }
            let entered_t = Arc::clone(&entered);
            let is_last = id == LAST;
            effects.submit_test_worker(
                id,
                workers::JobRequest {
                    task: "supersede/spin".into(),
                    input: vec![id as u8],
                    files: Vec::new(),
                    prep: None,
                    timeout: 0,
                    finish_on_cancel: false,
                    memory_expect_mib: 1,
                    memory_limit_mib: 0,
                    arrival_seq: id,
                    stream: None,
                },
                worker_coordinator::BodyMaker::Closure(Arc::new(move |req, slot| {
                    let entered_i = Arc::clone(&entered_t);
                    Box::new(SpinBody(move || {
                        entered_i.fetch_add(1, Ordering::AcqRel);
                        if !is_last {
                            preempt::enter_roc();
                            let mut spin = 0u64;
                            loop {
                                spin = std::hint::black_box(spin.wrapping_add(1));
                            }
                        }
                        *slot.lock().unwrap() = Some(Ok((req.input.clone(), Vec::new())));
                    }))
                })),
            );
            if !is_last {
                let deadline = Instant::now() + Duration::from_secs(2);
                while entered.load(Ordering::Acquire) < id as usize && Instant::now() < deadline {
                    std::thread::sleep(Duration::from_millis(1));
                }
            }
        }

        // Non-worker effects stay completely independent on `pool.rs`.
        effects.spawn(100, work_options(), |_, _| Outcome::Bytes(vec![100]));

        let got = answers(&mut effects, &receive, 2);
        assert_eq!(got.get(&100), Some(&vec![100]));
        assert!(
            got.contains_key(&LAST),
            "expected final worker job {LAST} to answer"
        );
        assert_eq!(got.len(), 2, "superseded jobs must not deliver answers");

        let deadline = Instant::now() + Duration::from_secs(5);
        while !effects.idle() && Instant::now() < deadline {
            effects.poll();
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(effects.idle());
    }

    // workers-2: an observatory capture of a large app showed 90
    // `roc-effect` threads for 90 jobs, never more than 20 at once: every
    // job spawned a thread and its 8 MiB stack reservation, and left a
    // `threads` row and a sampling handle behind it.
    #[test]
    fn many_worker_jobs_reuse_a_bounded_set_of_threads() {
        const LIMIT: usize = 4;
        const JOBS: u64 = 200;
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects.spec = Some(SpecState::new(spec_options(LIMIT)));
        let seen = Arc::new(std::sync::Mutex::new(std::collections::HashSet::new()));
        for id in 1..=JOBS {
            let seen = Arc::clone(&seen);
            effects.request = Some((id, 43));
            effects.spawn(id, work_options(), move |_, _| {
                seen.lock().unwrap().insert(std::thread::current().id());
                std::thread::sleep(Duration::from_micros(200));
                Outcome::Bytes(vec![id as u8])
            });
        }
        assert_eq!(
            answers(&mut effects, &receive, JOBS as usize).len(),
            JOBS as usize
        );
        let threads = seen.lock().unwrap().len();
        // A thread finishing a job is briefly neither busy nor idle, so a
        // job started in that moment may get a new thread; a few spares
        // absorb it from then on.
        assert!(
            threads <= 2 * LIMIT,
            "{JOBS} jobs ran on {threads} threads with {LIMIT} admitted at once"
        );
        assert!(effects.pool.threads() <= 2 * LIMIT);
    }

    // A refresh that could not sample a fact once answered with the empty
    // Timeout tag, so the app saw Refused instead of what went wrong.
    #[test]
    fn environment_refresh_names_the_fact_it_could_not_sample() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        let mut options = spec_options(1);
        // The fixture's zone covers 100..=200, not the wall sample at 0.
        options.regional = crate::spec::regional::Regional::read(
            "span 100 200
offset 100 60",
        )
        .unwrap();
        effects.spec = Some(SpecState::new(options));

        effects.start(1, 22, 0, &[], &mut Reader::new(&[])).unwrap();
        let first = answers(&mut effects, &receive, 1);
        assert_eq!(
            first.get(&1),
            Some(&service_answer(
                true,
                ENVIRONMENT_UNSAMPLED,
                0,
                &[Unsampled::TimeZone as u8]
            ))
        );
        assert_eq!(Unsampled::TimeZone as u8, 3);

        effects.spec.as_mut().unwrap().simulated.now = 150;
        effects.start(2, 22, 0, &[], &mut Reader::new(&[])).unwrap();
        let second = answers(&mut effects, &receive, 1);
        let snapshot = second.get(&2).unwrap();
        assert_eq!(snapshot[..4], [32, 1, ENVIRONMENT_SNAPSHOT as u8, 0]);
    }

    // System services once timed out or were refused with the empty generic
    // tag 7, which their readers' catch-all reported as Unavailable.
    #[test]
    fn system_services_answer_timeouts_and_refusals_in_their_own_tags() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        let gate: Gate = Arc::default();
        effects.spawn(
            1,
            system_options(1, system::regional_failure),
            stalled(&gate, 1),
        );
        effects.spawn(
            2,
            system_options(1, system::formatted_failure),
            stalled(&gate, 2),
        );
        let timed_out = answers(&mut effects, &receive, 2);
        open(&gate);
        assert_eq!(timed_out.get(&1), Some(&service_answer(true, 45, 0, &[5])));
        assert_eq!(timed_out.get(&2), Some(&service_answer(true, 46, 0, &[5])));

        effects.spawn(3, system_options(0, system::formatted_failure), |_, _| {
            panic!("simulated system service panic")
        });
        let refused = answers(&mut effects, &receive, 1);
        assert_eq!(refused.get(&3), Some(&service_answer(true, 46, 0, &[2])));
    }

    // A file task the host could not run once answered 13 [3], which the
    // app read as Unavailable, the same as a failed native read.
    #[test]
    fn file_task_the_host_could_not_run_answers_refused() {
        install_files();
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects.spec = Some(SpecState::new(spec_options(1)));
        let gate: Gate = Arc::default();
        effects.spawn(1, work_options(), stalled(&gate, 1));
        for id in 2..=(1 + MAX_QUEUED as u64) {
            effects.spawn(id, work_options(), stalled(&gate, 1));
        }
        assert_eq!(effects.queued.len(), MAX_QUEUED);

        // The queue is full: a file read is refused with its own code.
        let path = std::env::temp_dir().join(format!(
            "roc-effects-refused-read-{}-{}",
            std::process::id(),
            files::next_token()
        ));
        std::fs::write(&path, b"hello").unwrap();
        let (_, handles) = files::selection(vec![path.clone()]).unwrap();
        let mut request = vec![1];
        request.extend_from_slice(&0u64.to_le_bytes());
        request.extend_from_slice(&5u64.to_le_bytes());
        request.extend_from_slice(&16u64.to_le_bytes());
        let read = 1_000_000;
        effects
            .start(read, 11, 0, &handles, &mut Reader::new(&request))
            .unwrap();
        let mut refused = None;
        for event in receive.try_iter() {
            if let Event::Answer { id, record, .. } = event
                && id == read
            {
                refused = Some(record);
            }
        }
        for id in 1..=(1 + MAX_QUEUED as u64) {
            effects.cancel(id);
        }
        open(&gate);
        files::discard_entries(handles);
        let _ = std::fs::remove_file(path);
        assert_eq!(refused, Some(files::task_error(files::FILE_REFUSED)));
        assert_eq!(
            files::task_error(files::FILE_REFUSED),
            service_answer(true, 13, 0, &[4])
        );
    }

    #[test]
    fn panicking_worker_releases_slots_and_delivers_unavailable() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects.spec = Some(SpecState::new(spec_options(1)));

        effects.spawn(1, work_options(), |_, _| panic!("simulated worker panic"));
        let first = answers(&mut effects, &receive, 1);
        assert_eq!(first.get(&1), Some(&vec![11, 6]));
        assert_eq!(effects.running.load(Ordering::Acquire), 0);
        assert_eq!(effects.admitted.load(Ordering::Acquire), 0);
        assert!(effects.idle());

        // Pool slot must be usable for subsequent work.
        effects.spawn(2, work_options(), |_, _| Outcome::Bytes(vec![77]));
        let second = answers(&mut effects, &receive, 1);
        assert_eq!(second.get(&2), Some(&vec![77]));
        assert!(effects.idle());
    }

    #[test]
    fn dropping_undelivered_files_event_reclaims_handle_table_entries() {
        install_files();
        let root = std::env::temp_dir().join(format!(
            "roc-effects-drop-event-{}-{}",
            std::process::id(),
            files::next_token()
        ));
        std::fs::create_dir(&root).unwrap();

        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects
            .deliver_folder(EFFECT_NODE, 1, Some(root.clone()))
            .unwrap();
        let event = receive.try_recv().unwrap();
        let token = match &event {
            Event::Files { handles, .. } => {
                assert_eq!(handles.len(), 1);
                handles[0]
            }
            Event::Turn { .. } | Event::Answer { .. } => panic!("expected Event::Files"),
        };
        assert!(files::resolve(token).is_ok());

        // Dropping the undelivered event (e.g., on app exit) must discard its handles.
        drop(event);
        assert!(files::resolve(token).is_err());

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    #[should_panic(expected = "real modal UI in unit test: save error message box")]
    fn unit_tests_panic_before_showing_real_modal_ui() {
        let dialog = ModalDialog::SaveError {
            owner: null_mut(),
            message: "disk full".into(),
        };
        let _ = dialog.run();
    }

    #[test]
    fn spec_runs_refuse_real_modal_ui_even_when_a_test_opts_in() {
        register_files_for_tests();
        let _allowed = allow_modal_ui_for_test();
        crate::set_spec_active(true);
        let refused = ModalDialog::Folder {
            owner: null_mut(),
            node: 1,
            handler: 2,
        }
        .run();
        crate::set_spec_active(false);
        let Err(error) = refused else {
            panic!("a spec run must never show a folder picker");
        };
        assert!(error.contains("folder picker"), "{error}");
        assert!(error.contains("(files …) or (folder …)"), "{error}");
    }

    #[test]
    fn machine_id_serves_live_and_deterministic_or_overridden_spec_values() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();

        // Reject handles.
        assert!(
            effects
                .start(1, system::MACHINE_ID_KIND, 0, &[42], &mut Reader::new(&[]))
                .is_err()
        );

        // Live mode returns tag 86 with a 64-char lowercase hex SHA-256 fingerprint.
        effects
            .start(2, system::MACHINE_ID_KIND, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let live = answers(&mut effects, &receive, 1);
        let live_payload = live.get(&2).unwrap();
        assert!(live_payload.starts_with(&[32, 1, 86, 0]));
        assert_eq!(live_payload[12], 0);
        let mut reader = Reader::new(&live_payload[13..]);
        let live_id = reader.string().unwrap();
        assert!(reader.done());
        assert_eq!(live_id.len(), 64);

        // Spec mode without override returns deterministic default machine ID.
        effects.spec = Some(SpecState::new(spec_options(1)));
        effects
            .start(3, system::MACHINE_ID_KIND, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let spec_default = answers(&mut effects, &receive, 1);
        assert_eq!(
            spec_default.get(&3),
            Some(&system::machine_id_answer(
                0,
                &system::spec_default_machine_id()
            ))
        );

        // Spec mode with override returns the configured machine ID.
        let mut custom = spec_options(1);
        custom.machine_id = Some("other-machine-fingerprint".into());
        effects.spec = Some(SpecState::new(custom));
        effects
            .start(4, system::MACHINE_ID_KIND, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let spec_override = answers(&mut effects, &receive, 1);
        assert_eq!(
            spec_override.get(&4),
            Some(&system::machine_id_answer(0, "other-machine-fingerprint"))
        );
    }

    #[test]
    fn locale_info_serves_live_and_spec_values() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();

        // Reject handles.
        assert!(
            effects
                .start(1, system::LOCALE_INFO_KIND, 0, &[42], &mut Reader::new(&[]))
                .is_err()
        );

        // Live mode returns tag 87 with all 12 locale fields.
        effects
            .start(2, system::LOCALE_INFO_KIND, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let live = answers(&mut effects, &receive, 1);
        let live_payload = live.get(&2).unwrap();
        assert!(live_payload.starts_with(&[32, 1, 87, 0]));
        assert_eq!(live_payload[12], 0);
        let mut reader = Reader::new(&live_payload[13..]);
        assert!(!reader.string().unwrap().is_empty()); // locale_tag
        assert!(!reader.string().unwrap().is_empty()); // decimal_separator
        let _ = reader.string().unwrap(); // grouping_separator
        assert!(!reader.string().unwrap().is_empty()); // grouping
        assert!(!reader.string().unwrap().is_empty()); // currency_symbol
        let _ = reader.u8().unwrap(); // currency_decimals
        let _ = reader.u8().unwrap(); // currency_positive_format
        let _ = reader.u8().unwrap(); // currency_negative_format
        assert!(!reader.string().unwrap().is_empty()); // negative_sign
        assert!(!reader.string().unwrap().is_empty()); // list_separator
        assert!(!reader.string().unwrap().is_empty()); // short_date_pattern
        assert!(!reader.string().unwrap().is_empty()); // short_time_pattern
        assert!(!reader.string().unwrap().is_empty()); // percent_symbol
        assert!(reader.u8().unwrap() <= 6); // first_day_of_week
        assert!(reader.done());

        // Spec mode returns deterministic US-English conventions with the spec locale tag.
        let spec = spec_options(1);
        let expected = crate::regional::LocaleInfo::simulated(&spec.regional.locale);
        effects.spec = Some(SpecState::new(spec));
        effects
            .start(3, system::LOCALE_INFO_KIND, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let simulated = answers(&mut effects, &receive, 1);
        assert_eq!(
            simulated.get(&3),
            Some(&system::locale_info_answer(0, Some(&expected)))
        );
    }

    #[test]
    fn declared_env_reads_allowlist_only_and_handles_edge_cases() {
        use std::ffi::OsString;
        use std::os::windows::ffi::OsStringExt;

        let declared = vec![
            "APP_FLAG".to_owned(),
            "APP_EMPTY".to_owned(),
            "APP_UNSET".to_owned(),
            "APP_MAX".to_owned(),
            "APP_TOO_LARGE".to_owned(),
            "APP_BAD_UTF16".to_owned(),
        ];
        let mut queried = Vec::new();
        let exact_max = "x".repeat(MAX_ENV_VALUE_BYTES);
        let over_max = "x".repeat(MAX_ENV_VALUE_BYTES + 1);
        let env = read_declared_env_with(&declared, |key| {
            queried.push(key.to_owned());
            match key {
                "APP_FLAG" => Some(OsString::from("1")),
                "APP_EMPTY" => Some(OsString::new()),
                "APP_UNSET" => None,
                "APP_MAX" => Some(OsString::from(exact_max.as_str())),
                "APP_TOO_LARGE" => Some(OsString::from(over_max.as_str())),
                "APP_BAD_UTF16" => Some(OsString::from_wide(&[0xD800])),
                _ => panic!("queried undeclared key: {key}"),
            }
        });
        assert_eq!(queried, declared);
        assert_eq!(env.get("APP_FLAG").map(String::as_str), Some("1"));
        assert_eq!(env.get("APP_EMPTY").map(String::as_str), Some(""));
        assert_eq!(env.get("APP_UNSET"), None);
        assert_eq!(
            env.get("APP_MAX").map(String::len),
            Some(MAX_ENV_VALUE_BYTES)
        );
        assert_eq!(env.get("APP_TOO_LARGE"), None);
        assert_eq!(env.get("APP_BAD_UTF16"), None);
    }

    #[test]
    fn declared_env_live_reads_and_spec_isolation() {
        let live_windir = std::env::var("WINDIR").expect("WINDIR is always set on Windows");
        let declarations = Declarations {
            env_vars: vec![
                "WinDir".into(),
                "APP_EXPERIMENTAL_FEATURES".into(),
                "APP_EMPTY".into(),
            ],
            ..Declarations::default()
        };
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, declarations).unwrap();

        // Live startup reads only declared keys case-insensitively and preserves declared spelling.
        assert_eq!(effects.boot_env("WinDir"), Some(live_windir));
        assert_eq!(effects.boot_env("WINDIR"), None);
        assert_eq!(effects.boot_env("PATH"), None);

        // Configuring spec mode completely clears host process env and maps only declared spec env.
        let mut options = spec_options(1);
        options.env = vec![
            ("app_experimental_features".into(), "1".into()),
            ("APP_EMPTY".into(), String::new()),
            ("UNDECLARED_SECRET".into(), "must-not-leak".into()),
        ];
        effects.configure_spec(options).unwrap();

        assert_eq!(effects.boot_env("WinDir"), None);
        assert_eq!(
            effects.boot_env("APP_EXPERIMENTAL_FEATURES"),
            Some("1".into())
        );
        assert_eq!(effects.boot_env("APP_EMPTY"), Some(String::new()));
        assert_eq!(effects.boot_env("UNDECLARED_SECRET"), None);

        // Environment refresh (service kind 22) carries the exact same declared env snapshot in section 12.
        effects.start(7, 22, 0, &[], &mut Reader::new(&[])).unwrap();
        let reply = answers(&mut effects, &receive, 1);
        let bytes = reply.get(&7).unwrap();
        assert!(bytes.starts_with(&[32, 1, 31, 0]));
        let mut frame = Reader::new(&bytes[12..]);
        let mut section_12 = None;
        while !frame.done() {
            let tag = frame.u8().unwrap();
            let len = frame.u32().unwrap() as usize;
            let body = frame.raw(len).unwrap();
            if tag == 12 {
                section_12 = Some(body);
            }
        }
        let mut pairs = Reader::new(section_12.expect("missing section 12 in snapshot"));
        assert_eq!(pairs.u32().unwrap(), 2);
        assert_eq!(pairs.str().unwrap(), "APP_EXPERIMENTAL_FEATURES");
        assert_eq!(pairs.str().unwrap(), "1");
        assert_eq!(pairs.str().unwrap(), "APP_EMPTY");
        assert_eq!(pairs.str().unwrap(), "");
        assert!(pairs.done());
    }

    #[test]
    fn media_subscription_emits_initial_and_only_on_boolean_edge_flips() {
        let declarations = Declarations {
            media_queries: vec![
                "(min-width: 1008px)".into(),
                "(min-width: 640px)".into(),
                "(prefers-color-scheme: dark)".into(),
            ],
            ..Declarations::default()
        };
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, declarations).unwrap();
        effects.set_media_snapshot(MediaSnapshot {
            width_dip: 1280.0,
            height_dip: 800.0,
            dark: false,
            reduced_motion: false,
            forced_colors: false,
        });

        let encode_query = |q: &str| {
            let mut bytes = Vec::new();
            crate::wire::put_str(&mut bytes, q);
            bytes
        };

        // Undeclared query, handle-bearing, and trailing-byte requests are rejected.
        let undeclared = encode_query("(min-width: 500px)");
        assert!(
            effects
                .start(
                    99,
                    MEDIA_SERVICE_KIND,
                    0,
                    &[],
                    &mut Reader::new(&undeclared)
                )
                .is_err()
        );
        let declared_q1 = encode_query("(min-width: 1008px)");
        assert!(
            effects
                .start(
                    98,
                    MEDIA_SERVICE_KIND,
                    0,
                    &[1],
                    &mut Reader::new(&declared_q1)
                )
                .is_err()
        );
        let mut trailing = declared_q1.clone();
        trailing.push(0);
        assert!(
            effects
                .start(97, MEDIA_SERVICE_KIND, 0, &[], &mut Reader::new(&trailing))
                .is_err()
        );

        // Subscribe to two breakpoints; each immediately emits its initial match.
        effects
            .start(
                1,
                MEDIA_SERVICE_KIND,
                0,
                &[],
                &mut Reader::new(&declared_q1),
            )
            .unwrap();
        let declared_q2 = encode_query("(min-width: 640px)");
        effects
            .start(
                2,
                MEDIA_SERVICE_KIND,
                0,
                &[],
                &mut Reader::new(&declared_q2),
            )
            .unwrap();
        let initial = answers(&mut effects, &receive, 2);
        assert_eq!(
            initial.get(&1),
            Some(&service_answer(false, MEDIA_ANSWER_TAG, 0, &[1]))
        );
        assert_eq!(
            initial.get(&2),
            Some(&service_answer(false, MEDIA_ANSWER_TAG, 0, &[1]))
        );

        // Dragging within the same breakpoint band emits zero messages (0 Roc turns).
        for width in [1200.0_f32, 1120.0, 1040.0, 1008.0] {
            let changed = effects.update_media_snapshot(MediaSnapshot {
                width_dip: width,
                height_dip: 800.0,
                dark: false,
                reduced_motion: false,
                forced_colors: false,
            });
            assert!(!changed, "no boolean flipped at {width} DIP");
            assert!(receive.try_recv().is_err());
        }

        // Crossing 1008 -> 996 flips only subscription 1.
        assert!(effects.update_media_snapshot(MediaSnapshot {
            width_dip: 996.0,
            height_dip: 800.0,
            dark: false,
            reduced_motion: false,
            forced_colors: false,
        }));
        let crossed_1008 = answers(&mut effects, &receive, 1);
        assert_eq!(
            crossed_1008.get(&1),
            Some(&service_answer(false, MEDIA_ANSWER_TAG, 0, &[0]))
        );
        assert!(receive.try_recv().is_err());

        // Crossing 640 -> 520 flips only subscription 2.
        assert!(effects.update_media_snapshot(MediaSnapshot {
            width_dip: 520.0,
            height_dip: 800.0,
            dark: true,
            reduced_motion: false,
            forced_colors: false,
        }));
        let crossed_640 = answers(&mut effects, &receive, 1);
        assert_eq!(
            crossed_640.get(&2),
            Some(&service_answer(false, MEDIA_ANSWER_TAG, 0, &[0]))
        );
        assert!(receive.try_recv().is_err());

        // Cancelling subscription 1 silences future flips for it while keeping 2 alive.
        effects.cancel(1);
        assert!(effects.update_media_snapshot(MediaSnapshot {
            width_dip: 1280.0,
            height_dip: 800.0,
            dark: true,
            reduced_motion: false,
            forced_colors: false,
        }));
        let resumed = answers(&mut effects, &receive, 1);
        assert_eq!(
            resumed.get(&2),
            Some(&service_answer(false, MEDIA_ANSWER_TAG, 0, &[1]))
        );
        assert!(!resumed.contains_key(&1));
        assert!(receive.try_recv().is_err());

        // Live environment refresh (kind 22) reflects updated Section 6 flags.
        let mut options = spec_options(1);
        options.live_time = false;
        effects.configure_spec(options).unwrap();
        effects.start(3, 22, 0, &[], &mut Reader::new(&[])).unwrap();
        let snap_reply = answers(&mut effects, &receive, 1);
        let bytes = snap_reply.get(&3).unwrap();
        let mut frame = Reader::new(&bytes[12..]);
        let mut section_6 = None;
        while !frame.done() {
            let tag = frame.u8().unwrap();
            let len = frame.u32().unwrap() as usize;
            let body = frame.raw(len).unwrap();
            if tag == 6 {
                section_6 = Some(body);
            }
        }
        assert_eq!(section_6, Some(&[1u8, 1, 1][..]));
    }

    #[test]
    fn telemetry_grant_pacing_and_cancellation_apply_to_the_virtual_clock() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects.configure_spec(spec_options(91)).unwrap();
        let start = |effects: &mut Effects| {
            effects
                .start(1, telemetry::SYSTEM, 0, &[], &mut Reader::new(&[]))
                .unwrap();
            effects
                .start(
                    2,
                    telemetry::WATCH,
                    0,
                    &[],
                    &mut Reader::new(&10_u32.to_le_bytes()),
                )
                .unwrap();
            effects
                .start(3, telemetry::PROCESSES, 0, &[], &mut Reader::new(&[]))
                .unwrap();
        };
        start(&mut effects);
        let denied = answers(&mut effects, &receive, 3);
        for id in 1..=3 {
            assert_eq!(denied[&id], service_answer(true, 301, 0, &[253]));
        }
        let grants =
            crate::grants::run_pass(|| vec![telemetry::roc_windows_register_telemetry()]).unwrap();
        assert!(grants.has(Feature::Telemetry));
        start(&mut effects);
        let initial = answers(&mut effects, &receive, 3);
        assert_eq!(&initial[&1][..4], &[32, 1, 44, 1]);
        assert_eq!(&initial[&2][..4], &[32, 0, 44, 1]);
        assert_eq!(&initial[&1][12..], &initial[&2][12..]);
        assert_eq!(&initial[&1][12..16], &25_f32.to_le_bytes());
        assert_eq!(&initial[&3][12..16], &3_u32.to_le_bytes());
        effects.spec_mut().unwrap().simulated.advance(249).unwrap();
        effects.poll();
        assert!(receive.try_recv().is_err());
        effects.spec_mut().unwrap().simulated.advance(1).unwrap();
        let next = answers(&mut effects, &receive, 1);
        assert_eq!(&next[&2][12..16], &26_f32.to_le_bytes());
        effects.cancel(2);
        effects.spec_mut().unwrap().simulated.advance(1000).unwrap();
        effects.poll();
        assert!(receive.try_recv().is_err());
        assert!(effects.telemetry.is_empty());
        assert!(
            effects
                .start(4, telemetry::WATCH, 0, &[], &mut Reader::new(&[]))
                .is_err()
        );
        assert!(
            effects
                .start(5, telemetry::SYSTEM, 0, &[5], &mut Reader::new(&[]))
                .is_err()
        );
    }

    #[test]
    fn telemetry_delivers_background_samples_and_stops_after_cancellation() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        crate::grants::run_pass(|| vec![telemetry::roc_windows_register_telemetry()]).unwrap();
        effects
            .start(
                1,
                telemetry::WATCH,
                0,
                &[],
                &mut Reader::new(&1000_u32.to_le_bytes()),
            )
            .unwrap();
        effects.poll();
        effects.cancel(1);
        effects
            .start(2, telemetry::SYSTEM, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        effects
            .start(3, telemetry::PROCESSES, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        assert!(!effects.idle());
        let live = answers(&mut effects, &receive, 2);
        assert_eq!(&live[&2][..4], &[32, 1, 44, 1]);
        assert_eq!(&live[&3][..4], &[32, 1, 46, 1]);
        assert!(effects.telemetry.is_empty());
    }

    #[test]
    fn clipboard_watch_and_read_services_require_grant_and_work_in_spec_mode() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects.configure_spec(spec_options(91)).unwrap();

        // Without Grants.clipboard_read, watch_changes, read_text, and read_image all return NotGranted.
        clipboard::clear_read_for_tests();
        for (id, kind) in [
            (1, clipboard::KIND_WATCH_CHANGES),
            (2, clipboard::KIND_READ_TEXT),
            (3, clipboard::KIND_READ_IMAGE),
        ] {
            effects
                .start(id, kind, 0, &[], &mut Reader::new(&[]))
                .unwrap();
        }
        let denied = answers(&mut effects, &receive, 3);
        let expected_denied = clipboard::encode_error(clipboard::ERR_NOT_GRANTED);
        assert_eq!(denied.get(&1), Some(&expected_denied));
        assert_eq!(denied.get(&2), Some(&expected_denied));
        assert_eq!(denied.get(&3), Some(&expected_denied));

        // Grant clipboard_read and subscribe to watch_changes.
        clipboard::register_read_for_tests();
        effects
            .start(
                10,
                clipboard::KIND_WATCH_CHANGES,
                0,
                &[],
                &mut Reader::new(&[]),
            )
            .unwrap();
        assert!(receive.try_recv().is_err());

        // Reading empty clipboard returns ERR_EMPTY for both text and image.
        effects
            .start(11, clipboard::KIND_READ_TEXT, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        effects
            .start(
                12,
                clipboard::KIND_READ_IMAGE,
                0,
                &[],
                &mut Reader::new(&[]),
            )
            .unwrap();
        let empty = answers(&mut effects, &receive, 2);
        let expected_empty = clipboard::encode_error(clipboard::ERR_EMPTY);
        assert_eq!(empty.get(&11), Some(&expected_empty));
        assert_eq!(empty.get(&12), Some(&expected_empty));

        // Simulating a text copy emits a ClipboardSummary and makes read_text succeed.
        effects.spec_set_clipboard_text("hello clipboard").unwrap();
        let summary_ev = answers(&mut effects, &receive, 1);
        let expected_summary = clipboard::encode_summary(&clipboard::ClipboardSummary {
            sequence: 1,
            formats: vec![clipboard::ClipboardFormat::PlainText],
            owner_app: Some("spec.exe".into()),
        });
        assert_eq!(summary_ev.get(&10), Some(&expected_summary));

        effects
            .start(13, clipboard::KIND_READ_TEXT, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let text_ans = answers(&mut effects, &receive, 1);
        assert_eq!(
            text_ans.get(&13),
            Some(&clipboard::encode_text_answer("hello clipboard"))
        );

        // Simulating an image copy emits a ClipboardSummary and makes read_image return a raster handle.
        let pixels =
            Arc::new(crate::raster::Pixels::from_rgba(1, 1, vec![255, 0, 0, 255]).unwrap());
        effects.spec_set_clipboard_image(pixels).unwrap();
        let img_summary = answers(&mut effects, &receive, 1);
        let expected_img_summary = clipboard::encode_summary(&clipboard::ClipboardSummary {
            sequence: 2,
            formats: vec![clipboard::ClipboardFormat::ImagePng],
            owner_app: Some("spec.exe".into()),
        });
        assert_eq!(img_summary.get(&10), Some(&expected_img_summary));

        effects
            .start(
                14,
                clipboard::KIND_READ_IMAGE,
                0,
                &[],
                &mut Reader::new(&[]),
            )
            .unwrap();
        let Event::Answer {
            id,
            record,
            handles,
        } = receive.try_recv().unwrap()
        else {
            panic!("expected Event::Answer for clipboard read_image");
        };
        assert_eq!(id, 14);
        assert_eq!(handles.len(), 1);
        let mut rec = Reader::new(&record);
        assert_eq!(rec.u8().unwrap(), 32); // service_answer opcode
        assert_eq!(rec.u8().unwrap(), 1); // ends = true
        assert_eq!(rec.u16().unwrap(), clipboard::TAG_READ_IMAGE_ANSWER);
        assert_eq!(rec.u32().unwrap(), 1); // 1 handle
        let resolved = resolve_raster(handles[0], 0, 0).unwrap();
        assert_eq!((resolved.width, resolved.height), (1, 1));

        // Cancelling the watch subscription silences further summaries.
        effects.cancel(10);
        effects.spec_set_clipboard_text("after cancel").unwrap();
        assert!(receive.try_recv().is_err());

        // Busy clipboard returns ERR_UNAVAILABLE; >1 MiB text returns ERR_TOO_LARGE.
        effects.spec_mut().unwrap().clipboard_busy = true;
        effects
            .start(15, clipboard::KIND_READ_TEXT, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let busy = answers(&mut effects, &receive, 1);
        assert_eq!(
            busy.get(&15),
            Some(&clipboard::encode_error(clipboard::ERR_UNAVAILABLE))
        );

        let huge = "x".repeat(clipboard::MAX_READ_TEXT_BYTES + 1);
        effects.spec_set_clipboard_text(&huge).unwrap();
        effects
            .start(16, clipboard::KIND_READ_TEXT, 0, &[], &mut Reader::new(&[]))
            .unwrap();
        let oversized = answers(&mut effects, &receive, 1);
        assert_eq!(
            oversized.get(&16),
            Some(&clipboard::encode_error(clipboard::ERR_TOO_LARGE))
        );
    }
}
