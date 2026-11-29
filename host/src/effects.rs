//! Operating-system effects requested by the engine. Only the UI thread delivers turns.

mod files;
mod folders;
mod http;
mod http_policy;
mod images;
mod pickers;
mod storage;
mod system;
mod workers;

use std::cell::Cell;
use std::collections::{HashMap, VecDeque};
use std::io;
use std::path::PathBuf;
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant, SystemTime};
use windows_sys::Win32::Foundation::{HWND, POINT};
use windows_sys::Win32::UI::Shell::{DragAcceptFiles, HDROP};
use windows_sys::Win32::UI::WindowsAndMessaging::IsWindow;

use crate::clipboard;
use crate::regional::{self, Snapshot};
use crate::spec::effects::{self as spec_effects, Simulated};
use crate::spec::plan::valid_file_name;
use crate::wire::{self, Declarations, Reader};
use crate::{Event, Result};

pub(crate) use files::{register_handle_box, released_box};

const EFFECT_NODE: u32 = u32::MAX;
const MAX_TIMEOUT: u32 = 600_000;
// The pinned environment adapter maps any non-environment result to Refused.
// Timeout is the supported empty wire result for an unsuccessful refresh.
const REFRESH_FAILED: u8 = 7;
/// The most jobs admitted at once, unless a spec sets its own pool size.
const WORKER_LIMIT: usize = 32;
/// The most effect threads alive at once. A cancelled job gives back its
/// admission slot at once, but a native call that ignores its stop flag
/// keeps its thread until it returns; this bounds those threads.
const MAX_THREADS: usize = 128;
const MAX_QUEUED: usize = 1024;
type Completion = (u32, Arc<Stop>, Outcome);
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
        if let Some((handle, close)) = self.abort.lock().unwrap().take() {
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

type WorkerRun = fn(workers::Order, &AtomicBool) -> Outcome;
type NativeSave = fn(HWND, u64, u64, u64, &str) -> Result<Option<files::SaveJob>>;
type FolderList = fn(folders::Request, &AtomicBool) -> Outcome;
type CopyText = fn(HWND, &str) -> bool;
type DroppedPaths = (Option<POINT>, Vec<PathBuf>);

#[derive(Clone, Copy)]
struct FileOperations {
    open: fn(HWND, bool) -> Result<Option<files::Selection>>,
    folder: fn(HWND) -> pickers::FolderChoice,
    save: NativeSave,
    run: fn(files::FileTask, &AtomicBool) -> Vec<u8>,
    list: FolderList,
    take_drop: fn(HDROP) -> DroppedPaths,
    accept_drops: unsafe extern "system" fn(HWND, i32),
}

thread_local! {
    static FILES: Cell<Option<FileOperations>> = const { Cell::new(None) };
    static WORKER_RUN: Cell<Option<WorkerRun>> = const { Cell::new(None) };
    static COPY_TEXT: Cell<Option<CopyText>> = const { Cell::new(None) };
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_files() -> u8 {
    FILES.set(Some(FileOperations {
        open: pickers::open,
        folder: pickers::folder,
        save: |owner, token, start, len, name| {
            files::save(owner, token, start, len, name).or_else(|error| {
                pickers::save_error(owner, &error);
                Ok(None)
            })
        },
        run: files::FileTask::run,
        list: |request, stop| match request.folder.list(request.limit, stop) {
            Ok((files, flags)) => Outcome::Folder { files, flags },
            Err(_) => Outcome::Bytes(vec![15, 3]),
        },
        take_drop: crate::win32::paths_from_drop,
        accept_drops: DragAcceptFiles,
    }));
    0
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_workers() -> u8 {
    WORKER_RUN.set(Some(workers::Order::run));
    0
}

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_clipboard() -> u8 {
    COPY_TEXT.set(Some(|owner, text| clipboard::write(owner, text).is_some()));
    0
}

fn file_operations() -> Result<FileOperations> {
    FILES
        .get()
        .ok_or("file operations require Win.Features.files!".into())
}

pub(crate) fn require_file_operations() -> Result<()> {
    file_operations().map(|_| ())
}

pub(crate) enum ModalDialog {
    Open {
        owner: HWND,
        node: u32,
        handler: u32,
        multiple: bool,
    },
    Folder {
        owner: HWND,
        node: u32,
        handler: u32,
    },
    Save {
        owner: HWND,
        token: u64,
        start: u64,
        len: u64,
        name: String,
    },
}

pub(crate) struct FileHandles(Vec<u64>);

impl FileHandles {
    fn take(mut self) -> Vec<u64> {
        std::mem::take(&mut self.0)
    }
}

impl Drop for FileHandles {
    fn drop(&mut self) {
        if !self.0.is_empty() {
            files::discard_entries(std::mem::take(&mut self.0));
        }
    }
}

pub(crate) enum ModalOutcome {
    Files {
        node: u32,
        handler: u32,
        record: Vec<u8>,
        handles: FileHandles,
    },
    Save {
        owner: HWND,
        job: files::SaveJob,
    },
    Canceled,
}

impl ModalDialog {
    /// Run a modal shell dialog on the UI thread with no `App` borrow held,
    /// so paint, resize, timer, and sibling-window messages stay responsive.
    pub(crate) fn run(self) -> Result<ModalOutcome> {
        let operations = file_operations()?;
        match self {
            Self::Open {
                owner,
                node,
                handler,
                multiple,
            } => {
                let selection = (operations.open)(owner, multiple)?;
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
        }
    }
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
    timeout_tag: u8,
    finish_on_cancel: bool,
    unavailable: Vec<u8>,
}

struct Queued {
    id: u32,
    cancelled: Arc<Stop>,
    options: WorkOptions,
    run: Job,
}

enum Outcome {
    Bytes(Vec<u8>),
    Progress(Vec<u8>),
    Raster(Arc<crate::raster::Pixels>),
    Work {
        output: Vec<u8>,
        files: Vec<files::Entry>,
    },
    Folder {
        flags: u8,
        files: Vec<files::Entry>,
    },
}

struct Timer {
    next: Instant,
    interval: Duration,
    recurring: bool,
}

struct Flight {
    cancelled: Arc<Stop>,
    deadline: Option<(Instant, u8)>,
    finish_on_cancel: bool,
    delivers: bool,
}

pub(crate) struct SpecOptions {
    pub(crate) storage: PathBuf,
    pub(crate) output: PathBuf,
    pub(crate) local: Vec<(String, String)>,
    pub(crate) session: Vec<(String, String)>,
    pub(crate) initial_time: i64,
    pub(crate) live_time: bool,
    pub(crate) live_http: bool,
    pub(crate) live_entropy: bool,
    pub(crate) regional: crate::spec::regional::Regional,
    pub(crate) worker_limit: usize,
}

pub(crate) struct SpecState {
    pub(crate) options: SpecOptions,
    pub(crate) simulated: Simulated,
    pub(crate) clipboard_writes: usize,
    pub(crate) clipboard_text: String,
    pub(crate) clipboard_busy: bool,
}

impl SpecState {
    fn new(options: SpecOptions) -> Self {
        let mut simulated = Simulated::default();
        simulated.now = options.initial_time;
        Self {
            options,
            simulated,
            clipboard_writes: 0,
            clipboard_text: String::new(),
            clipboard_busy: false,
        }
    }
}

pub(crate) struct Effects {
    started: Instant,
    declarations: Declarations,
    http_policy: http_policy::Policy,
    send: mpsc::Sender<Event>,
    complete: mpsc::Sender<Completion>,
    completed: mpsc::Receiver<Completion>,
    flights: HashMap<u32, Flight>,
    /// Live effect threads, cancelled or not.
    running: Arc<AtomicUsize>,
    /// Jobs holding an admission slot: started and neither finished nor
    /// cancelled.
    admitted: Arc<AtomicUsize>,
    timers: HashMap<u32, Timer>,
    session: HashMap<String, String>,
    local: Option<storage::Store>,
    /// Save As copies running off the UI thread, and their failures.
    saving: Arc<AtomicUsize>,
    saved: (mpsc::Sender<SaveFailure>, mpsc::Receiver<SaveFailure>),
    /// Join handles for the copies, so exit waits for each destination to
    /// be written in full instead of leaving it truncated.
    save_threads: Vec<std::thread::JoinHandle<()>>,
    queued: VecDeque<Queued>,
    spec: Option<SpecState>,
}

impl Effects {
    pub(crate) fn new(send: mpsc::Sender<Event>, declarations: Declarations) -> Result<Self> {
        let (complete, completed) = mpsc::channel();
        Ok(Self {
            started: Instant::now(),
            declarations,
            http_policy: http_policy::Policy::load()?,
            send,
            complete,
            completed,
            flights: HashMap::new(),
            running: Arc::default(),
            admitted: Arc::default(),
            timers: HashMap::new(),
            session: HashMap::new(),
            local: storage::Local::discover().map(storage::Store::start),
            saving: Arc::default(),
            saved: mpsc::channel(),
            save_threads: Vec::new(),
            queued: VecDeque::new(),
            spec: None,
        })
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
        self.local = storage::Local::fixture(&options.storage).map(storage::Store::start);
        for (key, value) in std::mem::take(&mut options.local) {
            self.storage(1, &key, Some(value))?;
        }
        for (key, value) in std::mem::take(&mut options.session) {
            self.storage(3, &key, Some(value))?;
        }
        self.spec = Some(SpecState::new(options));
        Ok(())
    }

    /// Nothing for the pump to poll: no live thread, queued job, flight or
    /// wall-clock timer.
    pub(crate) fn idle(&self) -> bool {
        self.work_done() && self.flights.is_empty() && self.timers.is_empty()
    }

    pub(crate) fn work_done(&self) -> bool {
        self.queued.is_empty()
            && self.running.load(Ordering::Acquire) == 0
            && self.saving.load(Ordering::Acquire) == 0
            && self.local.as_ref().is_none_or(storage::Store::idle)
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

    pub(crate) fn send_simulated(&self, (id, payload): (u32, Vec<u8>)) {
        self.answer(id, payload);
    }

    pub(crate) fn expire_simulated_http(&mut self) -> bool {
        if let Some(id) = self
            .spec
            .as_mut()
            .and_then(|spec| spec.simulated.next_timeout())
        {
            self.answer(id, vec![7]);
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
                vec![7]
            } else {
                http::failure(detail)
            },
        )
    }

    pub(crate) fn poll(&mut self) {
        let now = Instant::now();
        let mut answers = Vec::new();
        self.timers.retain(|&id, timer| {
            if now < timer.next {
                return true;
            }
            let payload = match regional::unix_ms(SystemTime::now()) {
                Ok(timestamp) => crate::wire::timer_tick(timestamp),
                Err(_) => vec![REFRESH_FAILED],
            };
            answers.push((id, payload));
            timer.next = now + timer.interval;
            timer.recurring
        });
        self.flights.retain(|&id, flight| {
            if let Some((deadline, tag)) = flight.deadline
                && now >= deadline
            {
                flight.cancelled.cancel();
                flight.cancelled.release(&self.admitted);
                if flight.delivers {
                    answers.push((id, vec![tag]));
                }
                return false;
            }
            true
        });
        files::collect_released();
        self.report_save_failures();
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
                        let mut record = vec![10];
                        record.extend((files.len() as u32).to_le_bytes());
                        self.file_answer(id, record, files, &output, vec![11, 2]);
                    }
                    Outcome::Raster(pixels) => {
                        self.file_answer(
                            id,
                            images::answer(0, true),
                            vec![files::Entry::image(pixels)],
                            &[],
                            images::answer(5, false),
                        );
                    }
                    Outcome::Folder { flags, files } => {
                        self.file_answer(
                            id,
                            folders::answer_prefix(files.len(), flags),
                            files,
                            &[],
                            vec![15, 2],
                        );
                    }
                }
            }
        }
        for (id, payload) in answers {
            self.answer(id, payload);
        }
        self.start_queued();
    }

    fn file_answer(
        &self,
        id: u32,
        mut record: Vec<u8>,
        entries: Vec<files::Entry>,
        suffix: &[u8],
        unavailable: Vec<u8>,
    ) {
        let Some(handles) = files::mint_entries(entries, &mut record) else {
            self.answer(id, unavailable);
            return;
        };
        record.extend_from_slice(suffix);
        if handles.is_empty() {
            self.answer(id, record);
        } else {
            let _ = self.send_files(EFFECT_NODE, id, record, handles);
        }
    }

    fn answer(&self, id: u32, payload: Vec<u8>) {
        let _ = self.send.send(Event::Turn {
            node: EFFECT_NODE,
            handler: id,
            payload,
        });
    }

    fn spawn(
        &mut self,
        id: u32,
        options: WorkOptions,
        run: impl FnOnce(&Stop, &dyn Fn(Vec<u8>)) -> Outcome + Send + 'static,
    ) {
        // Production and specs admit the same way: jobs past the pool size
        // wait in a bounded queue, and only a full queue refuses.
        if self.queued.len() >= MAX_QUEUED {
            self.answer(id, options.unavailable);
            return;
        }
        let cancelled = Arc::new(Stop::default());
        let deadline = (options.timeout != 0).then(|| {
            (
                Instant::now() + millis(options.timeout.min(MAX_TIMEOUT)),
                options.timeout_tag,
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
            cancelled,
            options,
            run: Box::new(run),
        });
        self.start_queued();
    }

    fn start_queued(&mut self) {
        let limit = self
            .spec
            .as_ref()
            .map_or(WORKER_LIMIT, |spec| spec.options.worker_limit);
        while self.admitted.load(Ordering::Acquire) < limit
            && self.running.load(Ordering::Acquire) < MAX_THREADS
        {
            let Some(Queued {
                id,
                cancelled,
                options,
                run,
            }) = self.queued.pop_front()
            else {
                break;
            };
            if cancelled.load(Ordering::Relaxed) {
                continue;
            }
            self.running.fetch_add(1, Ordering::Relaxed);
            self.admitted.fetch_add(1, Ordering::AcqRel);
            cancelled.slot.store(true, Ordering::Release);
            let running = Arc::clone(&self.running);
            let admitted = Arc::clone(&self.admitted);
            let token = Arc::clone(&cancelled);
            let sender = self.complete.clone();
            if std::thread::Builder::new()
                .name("roc-effect".into())
                .stack_size(8 << 20)
                .spawn(move || {
                    if !token.load(Ordering::Relaxed) {
                        let outcome = run(&token, &|payload| {
                            if !token.load(Ordering::Relaxed) {
                                let _ = sender.send((
                                    id,
                                    Arc::clone(&token),
                                    Outcome::Progress(payload),
                                ));
                                crate::win32::wake_pump();
                            }
                        });
                        let _ = sender.send((id, Arc::clone(&token), outcome));
                    }
                    token.release(&admitted);
                    running.fetch_sub(1, Ordering::Release);
                    // The pump may have stopped its timer while idle.
                    crate::win32::wake_pump();
                })
                .is_err()
            {
                self.running.fetch_sub(1, Ordering::Relaxed);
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
    }

    pub(crate) fn cancel(&mut self, id: u32) {
        if let Some(spec) = &mut self.spec {
            spec.simulated.cancel(id);
        }
        self.timers.remove(&id);
        if let Some(flight) = self.flights.get_mut(&id) {
            if flight.finish_on_cancel {
                flight.delivers = false;
                flight
                    .deadline
                    .get_or_insert_with(|| (Instant::now() + millis(MAX_TIMEOUT), 7));
            } else {
                // The slot frees now, even if the job's native call has not
                // returned yet, so a queued job can start in its place.
                let flight = self.flights.remove(&id).unwrap();
                flight.cancelled.cancel();
                flight.cancelled.release(&self.admitted);
                self.start_queued();
            }
        }
    }

    pub(crate) fn start(&mut self, id: u32, kind: u8, reader: &mut Reader<'_>) -> Result<()> {
        match kind {
            1 => {
                let request = http::Request::read(reader)?;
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
                    self.answer(id, http::failure("HTTP requires Win.Features.http!"));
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
                            timeout_tag: 7,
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
                let payload = self
                    .boot_value(kind == 17, key)
                    .map_or_else(|| vec![4], |value| tagged(3, value.as_bytes()));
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
            5..=7 | 20 => {}
            21 => {
                let payload = match system::crypto_count(reader)? {
                    Some(count) if count > regional::MAX_RANDOM => vec![30, 2],
                    Some(0) => vec![28],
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
                    None => vec![30, 1],
                };
                self.answer(id, payload);
            }
            22 => self.environment(id),
            19 => {
                // A raw request carries no native Copy gesture. Consume the
                // whole frame and deny it before the simulator or clipboard.
                clipboard::request(reader)?;
                self.answer(id, vec![24, 1]);
            }
            8 => {
                let order = workers::Order::read(reader)?;
                let Some(run) = WORKER_RUN.get() else {
                    self.answer(id, vec![11, 1]);
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: order.timeout,
                        timeout_tag: 7,
                        finish_on_cancel: order.finish_on_cancel,
                        unavailable: vec![11, 6],
                    },
                    move |stop, _| run(order, stop),
                );
            }
            9 => match reader.string()? {
                crate::wire::FOLDER_PORT => {
                    if let (Some(request), Some(operations)) =
                        (folders::request(reader)?, FILES.get())
                    {
                        self.spawn(
                            id,
                            WorkOptions {
                                timeout: request.timeout,
                                timeout_tag: 7,
                                finish_on_cancel: false,
                                unavailable: vec![15, 2],
                            },
                            move |stop, _| (operations.list)(request, stop),
                        );
                    } else {
                        self.answer(id, vec![15, 3]);
                    }
                }
                crate::wire::DECODE_IMAGE_PORT => {
                    let request = images::Request::read(reader)?;
                    let Some((_, decoder)) = crate::raster::decoders() else {
                        self.answer(id, images::answer(5, false));
                        return Ok(());
                    };
                    self.spawn(
                        id,
                        WorkOptions {
                            timeout: request.timeout,
                            timeout_tag: 7,
                            finish_on_cancel: false,
                            unavailable: images::answer(5, false),
                        },
                        move |_, _| match request.decode(decoder) {
                            Ok(pixels) => Outcome::Raster(pixels),
                            Err(code) => Outcome::Bytes(images::answer(code, false)),
                        },
                    );
                }
                wire::MONOTONIC_PORT => {
                    let (body, _) = system::port_body(reader)?;
                    let answer = if !matches!(body, Some("{}" | "null")) {
                        system::monotonic(2, 0)
                    } else {
                        let mark = if let Some(spec) =
                            self.spec.as_ref().filter(|spec| !spec.options.live_time)
                        {
                            Some(spec.simulated.mono)
                        } else {
                            u64::try_from(self.started.elapsed().as_millis()).ok()
                        };
                        system::monotonic(u8::from(mark.is_none()), mark.unwrap_or_default())
                    };
                    self.answer(id, answer);
                }
                wire::REGIONAL_PORT => {
                    let (body, timeout) = system::port_body(reader)?;
                    if !matches!(body, Some("{}" | "null")) {
                        self.answer(id, system::regional_answer(2, "", None));
                    } else if let Some(spec) =
                        self.spec.as_ref().filter(|spec| !spec.options.live_time)
                    {
                        self.answer(
                            id,
                            system::regional_answer(
                                0,
                                &spec.options.regional.locale,
                                spec.options.regional.name.as_deref(),
                            ),
                        );
                    } else {
                        self.system_request(id, timeout, system::regional_settings);
                    }
                }
                wire::FORMAT_TIME_PORT => {
                    let (body, timeout) = system::port_body(reader)?;
                    match body.map(system::FormatRequest::read) {
                        Some(Ok(Some(request))) => {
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
                                self.system_request(id, timeout, move || request.format());
                            }
                        }
                        Some(Ok(None)) => self.answer(id, system::formatted_answer(3, &[])),
                        _ => self.answer(id, system::formatted_answer(2, &[])),
                    }
                }
                port => return Err(format!("unsupported native port {port:?}")),
            },
            11 | 13 | 14 => {
                let task = files::FileTask::read(kind, reader)?;
                let Some(operations) = FILES.get() else {
                    self.answer(id, vec![13, 3]);
                    return Ok(());
                };
                self.spawn(
                    id,
                    WorkOptions {
                        timeout: 0,
                        timeout_tag: 0,
                        finish_on_cancel: false,
                        unavailable: vec![13, 3],
                    },
                    move |stop, _| Outcome::Bytes((operations.run)(task, stop)),
                );
            }
            16 | 18 => {
                reader.string()?;
            }
            _ => return Err(format!("unsupported effect kind {kind}")),
        }
        Ok(())
    }

    pub(crate) fn snapshot(&self, boot: bool) -> Result<Snapshot> {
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
                .ok_or("the regional fixture does not cover the wall sample")?;
            if live_entropy && !crate::win32::crypto::random(&mut snapshot.seed) {
                return Err("could not obtain random seed from Windows".into());
            }
            Ok(snapshot)
        } else {
            regional::snapshot(span, boot, live_entropy)
        }
    }

    fn environment(&mut self, id: u32) {
        let declarations = self.declarations.clone();
        let sampled = |session, keys: &[String]| {
            keys.iter()
                .filter_map(|key| Some((key.clone(), self.boot_value(session, key)?)))
                .collect::<HashMap<_, _>>()
        };
        let local = sampled(false, &declarations.local_keys);
        let session = sampled(true, &declarations.session_keys);
        let encode = move |facts: Result<Snapshot>| match facts {
            Ok(facts) => {
                let mut payload = vec![31];
                payload.extend(declarations.environment(&facts, |is_session, key| {
                    if is_session {
                        session.get(key)
                    } else {
                        local.get(key)
                    }
                    .cloned()
                }));
                payload
            }
            Err(_) => vec![REFRESH_FAILED],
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
            self.system_request(id, 15_000, move || {
                encode(regional::snapshot(span, false, live_entropy))
            });
        }
    }

    fn system_request(
        &mut self,
        id: u32,
        timeout: u32,
        work: impl FnOnce() -> Vec<u8> + Send + 'static,
    ) {
        self.spawn(
            id,
            WorkOptions {
                timeout,
                timeout_tag: REFRESH_FAILED,
                finish_on_cancel: false,
                unavailable: vec![REFRESH_FAILED],
            },
            move |_, _| Outcome::Bytes(work()),
        );
    }

    pub(crate) fn copy_from_button(&mut self, owner: HWND, text: &str) -> &'static str {
        match clipboard::validate_copy(text) {
            Ok(()) if self.copy_text(owner, text) => "copied",
            Ok(()) => "unavailable",
            Err(clipboard::CopyRefusal::InvalidText) => "invalid",
            Err(clipboard::CopyRefusal::TooLarge) => "too-large",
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
        true
    }

    pub(crate) fn boot_value(&self, session: bool, key: &str) -> Option<String> {
        if session {
            return self.session.get(key).cloned();
        }
        self.local.as_ref()?.read(key).ok()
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

    pub(crate) fn finish_modal(&mut self, outcome: ModalOutcome) -> Result<()> {
        match outcome {
            ModalOutcome::Files {
                node,
                handler,
                record,
                handles,
            } => self.send_files(node, handler, record, handles.take()),
            ModalOutcome::Save { owner, job } => self.spawn_save_job(owner, job),
            ModalOutcome::Canceled => Ok(()),
        }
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
        if let Err(mpsc::SendError(Event::Files { handles, .. })) = self.send.send(Event::Files {
            node,
            handler,
            record,
            handles,
        }) {
            files::discard_entries(handles);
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
                if let Err(error) = job() {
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

    fn report_save_failures(&self) {
        for (owner, error) in self.saved.1.try_iter() {
            if self.spec.is_some() {
                eprintln!("spec save failed: {error}");
                continue;
            }
            // The owner may have closed while the copy ran; an unowned
            // message box still tells the user the file was not saved.
            let owner = owner as HWND;
            // SAFETY: IsWindow accepts any handle value, including stale ones.
            let live = unsafe { IsWindow(owner) } != 0;
            pickers::save_error(if live { owner } else { null_mut() }, &error);
        }
    }
}

impl Drop for Effects {
    fn drop(&mut self) {
        for flight in self.flights.values() {
            flight.cancelled.cancel();
        }
        // A copy writes straight into the chosen file, so let it finish
        // before the process exits rather than leave the file truncated.
        for thread in self.save_threads.drain(..) {
            let _ = thread.join();
        }
        self.report_save_failures();
        files::collect_released();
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

fn storage_error(error: io::Error) -> String {
    format!("could not update local storage: {error}")
}
fn millis(ms: u32) -> Duration {
    Duration::from_millis(u64::from(ms))
}
fn tagged(tag: u8, bytes: &[u8]) -> Vec<u8> {
    let mut output = Vec::with_capacity(1 + bytes.len());
    output.push(tag);
    output.extend(bytes);
    output
}
fn put_string(output: &mut Vec<u8>, string: &str) {
    output.extend((string.len() as u32).to_le_bytes());
    output.extend(string.as_bytes());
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
            initial_time: 0,
            live_time: false,
            live_http: false,
            live_entropy: false,
            regional: Default::default(),
            worker_limit,
        }
    }

    fn work_options() -> WorkOptions {
        WorkOptions {
            timeout: 0,
            timeout_tag: 7,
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
            let (open, opened) = &*gate;
            let mut open = open.lock().unwrap();
            while !*open {
                open = opened.wait(open).unwrap();
            }
            Outcome::Bytes(vec![answer])
        }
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
    ) -> std::collections::BTreeMap<u32, Vec<u8>> {
        let mut answers = std::collections::BTreeMap::new();
        let deadline = Instant::now() + Duration::from_secs(5);
        while answers.len() < wanted && Instant::now() < deadline {
            effects.poll();
            for event in receive.try_iter() {
                if let Event::Turn {
                    handler, payload, ..
                } = event
                {
                    answers.insert(handler, payload);
                }
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        answers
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
    fn raw_clipboard_denial_leaves_a_native_copy_and_its_fixture_available() {
        roc_windows_register_clipboard();
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects.spec = Some(SpecState::new(SpecOptions {
            storage: PathBuf::new(),
            output: PathBuf::new(),
            local: Vec::new(),
            session: Vec::new(),
            initial_time: 0,
            live_time: false,
            live_http: false,
            live_entropy: false,
            regional: Default::default(),
            worker_limit: 1,
        }));
        effects.spec_mut().unwrap().clipboard_busy = true;
        let mut request = Reader::new(b"\x01\0\0\0a\x00\x55");
        effects.start(42, 19, &mut request).unwrap();
        assert_eq!(request.u8().unwrap(), 0x55);
        let Event::Turn {
            node,
            handler,
            payload,
        } = receive.try_recv().unwrap()
        else {
            panic!("expected a clipboard denial");
        };
        assert_eq!((node, handler, payload), (EFFECT_NODE, 42, vec![24, 1]));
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
}
