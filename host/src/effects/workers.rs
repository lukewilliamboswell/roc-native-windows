use super::arena::{self, ArenaBuilder, PAGE_SIZE};
use super::files::{self, Entry, MAX_JOB_FILES};
use super::handles;
use super::preempt::{self, JobBody, StopCause};
#[cfg(test)]
use super::preempt::{BudgetGate, JobOutcome, WorkerPool};
use super::waits;
use super::{MAX_TIMEOUT, Result};
use crate::abi::{
    RocBox, RocList, roc_engine_ask, roc_engine_forget, roc_engine_prepare, roc_engine_work,
    try_box_worker_handle,
};
use crate::observe;
use crate::wire::Reader;
use host_handles::ledger::{Ledger, OwnerLedger};
use host_handles::slot::{AttemptKey, Owner, RequestKey, Sharing, SlotState};
use host_handles::table::SendRefused;
use host_handles::token::Token;
use host_policy::context::{Context, Effect, WrongContext};
use std::cell::RefCell;
use std::collections::HashMap;
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::ptr::null_mut;
#[cfg(test)]
use std::sync::atomic::AtomicBool;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
#[cfg(test)]
use std::time::Duration;
use windows_sys::Win32::Foundation::{
    ERROR_ACCESS_DENIED, ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL,
};

/// Handles one worker message may carry, a request or an answer alike (H6).
const MAX_MESSAGE_HANDLES: usize = 64;
const CONTRACT: u8 = 1;
const RESOURCE_LIMIT: u8 = 2;
const OUT_OF_MEMORY: u8 = 3;
const UNAVAILABLE: u8 = 6;
/// A request carried a handle of an exclusive kind that was already moved,
/// closed, or carried twice (N-H2).
pub(super) const HANDLE_UNAVAILABLE: u8 = 24;
/// A request carried a handle of an exclusive kind to a preparation, whose
/// state outlives the request that made it.
pub(super) const EXCLUSIVE_IN_PREPARATION: u8 = 25;

/// Maximum declared `memory_expect` or `memory_limit` in MiB (1 TiB, §3.1).
pub(crate) const MAX_MEMORY_MIB: u32 = 1_048_576;
/// Maximum builder file name length in bytes (§4.4).
pub(crate) const MAX_BUILDER_NAME_BYTES: usize = 1024;
/// Maximum builder media type length in bytes (§4.4).
pub(crate) const MAX_BUILDER_MIME_BYTES: usize = 255;
/// Chunk size for long host I/O operations with stop checks (1 MiB, Rule R5).
pub(crate) const CHUNK_BYTES: usize = 1 << 20;

const MAX_BUILDER_BYTES: usize = arena::BUILDER_MAX_BYTES;
const WORD: usize = std::mem::size_of::<usize>();

static NEXT_ARRIVAL_SEQ: AtomicU64 = AtomicU64::new(1);
/// Tells attempts apart process-wide, so an attempt's owner key is never
/// reused while a slot it owned may still be live.
static NEXT_ATTEMPT: AtomicU64 = AtomicU64::new(1);
/// Numbers requests that carry handles, for the owner of their slots.
static NEXT_REQUEST: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(1);

fn page_only(owner: Owner) -> bool {
    owner == Owner::Page
}

/// A handle a worker request carries, in the order the request lists them.
pub(crate) enum Carried {
    /// A file: each attempt is handed its own handle on the same file.
    File(Entry),
    /// A handle of an exclusive kind: it moves from the page to the request
    /// when the request is admitted, and the request destroys it when it
    /// ends unless a job answered with it.
    Moved(MovedHandle),
}

/// An exclusive handle a request carries: the page's token, and the
/// request's own slot once the request has been admitted.
pub(crate) struct MovedHandle {
    key: RequestKey,
    page: Token,
    request: OnceLock<Token>,
}

impl Drop for MovedHandle {
    fn drop(&mut self) {
        if let Some(token) = self.request.get() {
            handles::heap().retire_owned(token.slot_ref(), Owner::Request(self.key));
        }
    }
}

/// A page-owned handle carried in a job's answer. Dropping it without taking
/// ownership via [`Self::into_token`] retires its `Owner::Page` slot so partial
/// decode failures, cancelled `on_cancel: Finish` jobs, or dropped completion
/// queues never leak live OS handles.
pub(crate) struct AnsweredHandle(Option<u64>);

impl AnsweredHandle {
    pub(crate) fn new(token: u64) -> Self {
        Self(Some(token))
    }

    /// Take ownership of the page token for delivery to the page without
    /// retiring it on drop.
    pub(crate) fn into_token(mut self) -> u64 {
        self.0.take().expect("answered handle already taken")
    }
}

impl Drop for AnsweredHandle {
    fn drop(&mut self) {
        if let Some(token) = self.0.take() {
            handles::heap().retire_owned(Token(token).slot_ref(), Owner::Page);
        }
    }
}

/// What a job's answer hands the page, in the order the answer lists them.
pub(crate) enum Answered {
    /// A file, for the page to mint its own handle on.
    File(Entry),
    /// A handle already moved to the page, retired on drop unless delivered.
    Handle(AnsweredHandle),
}

#[inline]
fn align_up_page(bytes: usize) -> usize {
    bytes.saturating_add(PAGE_SIZE - 1) & !(PAGE_SIZE - 1)
}

/// Conservative arena commit reservation for a byte list of `len` bytes.
#[inline]
pub(super) fn reserve_bytes_for_list(len: usize) -> usize {
    let total = WORD.saturating_add(len);
    if total <= arena::SMALL_MAX {
        // Worst case: a fresh segment header page + span pages touched by this block.
        PAGE_SIZE.saturating_add(align_up_page(total).max(PAGE_SIZE))
    } else if total < arena::LARGE_MIN {
        PAGE_SIZE.saturating_add(align_up_page(total))
    } else {
        // Large block: 1 header page + page-aligned payload.
        PAGE_SIZE.saturating_add(align_up_page(total))
    }
}

/// Conservative arena commit reservation for `count` worker handle boxes and
/// their enclosing `List(Box(U64))`.
#[inline]
pub(super) fn reserve_bytes_for_handles(count: usize) -> usize {
    if count == 0 {
        return 0;
    }
    let list_bytes = (count + 2).saturating_mul(WORD);
    let box_bytes = count.saturating_mul(24);
    // Account for header pages of up to two small size-class spans.
    (4 * PAGE_SIZE)
        .saturating_add(align_up_page(list_bytes))
        .saturating_add(align_up_page(box_bytes))
}

/// Immutable request half of a worker job record (§4.1). Kept intact across
/// evictions so the scheduler can re-queue and re-run the job from the start.
pub(crate) struct JobRequest {
    pub(crate) task: String,
    pub(crate) input: Vec<u8>,
    /// The handles the request carries.
    pub(super) files: Vec<Carried>,
    pub(crate) prep: Option<(String, usize, usize)>,
    pub(crate) timeout: u32,
    pub(crate) finish_on_cancel: bool,
    /// `0` means `Auto` (§3.1).
    pub(crate) memory_expect_mib: u32,
    /// `0` means `Unlimited` (§3.1).
    pub(crate) memory_limit_mib: u32,
    /// Monotonic arrival sequence number; preserved across evictions (§5.3).
    /// A spec's job-side draws (N5) key on it: the requests' issue order.
    pub(crate) arrival_seq: u64,
    /// A streaming task's delivery queue (`streams.rs`), which its jobs'
    /// `roc_stream_emit` fills; `None` for a task that answers once.
    pub(crate) stream: Option<Arc<super::streams::Channel>>,
}

impl JobRequest {
    /// Read a request. A malformed one is an error; one whose handles
    /// cannot be carried answers the fault it gets instead (`Ok(Err)`).
    /// Nothing moves until [`JobRequest::admit`].
    pub(super) fn read(
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> Result<std::result::Result<Self, u8>> {
        let task = reader.string()?.to_owned();
        let len = reader.u32()? as usize;
        let input = reader.raw(len)?.to_vec();
        let count = reader.u32()? as usize;
        if count > MAX_MESSAGE_HANDLES {
            return Err("too many worker file handles".into());
        }
        if count != handles.len() {
            return Err("worker file handle count mismatch".into());
        }
        let mut files = Vec::with_capacity(count);
        let mut fault = None;
        let mut key = None;
        for (at, &token) in handles.iter().enumerate() {
            let kind = Token(token).kind();
            if kind == files::KIND {
                // A file's record: the range the job may read.
                let entry = files::resolve(token)?;
                let start = reader.u64()?;
                let len = reader.u64()?;
                if entry.folder.is_some() {
                    return Err("worker file input is a folder capability".into());
                }
                if !start.checked_add(len).is_some_and(|end| end <= entry.size) {
                    return Err("worker input range is outside its file".into());
                }
                files.push(Carried::File(entry));
                continue;
            }
            // Any other kind has no record of its own.
            let Some(table) = handles::heap().kind(kind) else {
                return Err(format!("worker input handle of unknown kind {}", kind.0));
            };
            if table.spec().sharing != Sharing::Exclusive {
                return Err(format!("worker input handle of shared kind {}", kind.0));
            }
            let carried_twice = handles[..at].contains(&token);
            if carried_twice || table.check_usable(Token(token), &page_only).is_err() {
                fault.get_or_insert(HANDLE_UNAVAILABLE);
            }
            let key = *key
                .get_or_insert_with(|| RequestKey(NEXT_REQUEST.fetch_add(1, Ordering::Relaxed)));
            files.push(Carried::Moved(MovedHandle {
                key,
                page: Token(token),
                request: OnceLock::new(),
            }));
        }
        if fault.is_none()
            && let Some(key) = key
        {
            let full = |kind| {
                let wanted = files
                    .iter()
                    .filter(|c| matches!(c, Carried::Moved(m) if m.page.kind() == kind))
                    .count();
                handles::heap().kind(kind).is_some_and(|table| {
                    let wanted_u32 = u32::try_from(wanted).unwrap_or(u32::MAX);
                    if table.spec().sharing == Sharing::Exclusive {
                        // Moving an exclusive handle transfers an existing
                        // resource without increasing the global count, and
                        // `Owner::Request(key)` is fresh (holds 0 slots).
                        wanted_u32 > table.spec().per_owner_cap
                    } else {
                        !table.room_for(Owner::Request(key), wanted_u32)
                    }
                })
            };
            if files
                .iter()
                .any(|c| matches!(c, Carried::Moved(m) if full(m.page.kind())))
            {
                fault = Some(RESOURCE_LIMIT);
            }
        }
        let timeout = reader.u32()?.min(MAX_TIMEOUT);
        let policy = reader.u8()?;
        if !matches!(policy, 1 | 2) {
            return Err("invalid worker cancellation policy".into());
        }
        let prep = match reader.u8()? {
            0 => None,
            1 => {
                let name = reader.string()?.to_owned();
                let init_len = reader.u32()? as usize;
                let init_files = reader.u32()? as usize;
                if init_len > input.len() || init_files > files.len() {
                    return Err("invalid worker preparation arguments".into());
                }
                if files[..init_files]
                    .iter()
                    .any(|c| matches!(c, Carried::Moved(_)))
                {
                    fault.get_or_insert(EXCLUSIVE_IN_PREPARATION);
                }
                Some((name, init_len, init_files))
            }
            _ => return Err("invalid worker preparation flag".into()),
        };

        // Trailing `memory_expect_mib: u32` and `memory_limit_mib: u32` (§3.1).
        // Tolerate absent trailing bytes until `platform/WorkerRuntime.roc` emits them.
        let (memory_expect_mib, memory_limit_mib) = if reader.rest().is_empty() {
            (0, 0)
        } else if reader.rest().len() >= 8 {
            let expect = reader.u32()?;
            let limit = reader.u32()?;
            if expect > MAX_MEMORY_MIB {
                return Err("worker memory_expect exceeds 1 TiB".into());
            }
            if limit > MAX_MEMORY_MIB {
                return Err("worker memory_limit exceeds 1 TiB".into());
            }
            if expect != 0 && limit != 0 && limit < expect {
                return Err("worker memory_limit is below memory_expect".into());
            }
            (expect, limit)
        } else {
            return Err("truncated worker memory declaration".into());
        };

        if let Some(fault) = fault {
            return Ok(Err(fault));
        }
        Ok(Ok(Self {
            task,
            input,
            files,
            prep,
            timeout,
            finish_on_cancel: policy == 2,
            memory_expect_mib,
            memory_limit_mib,
            arrival_seq: NEXT_ARRIVAL_SEQ.fetch_add(1, Ordering::Relaxed),
            stream: None,
        }))
    }

    /// The request was admitted: move each exclusive handle it carries from
    /// the page to the request, under the coordinator's lock and before any
    /// attempt can start. [`JobRequest::read`] checked each could move; one
    /// that cannot now stays unmoved, and an attempt that needs it ends with
    /// [`HANDLE_UNAVAILABLE`]. A request refused at admission moves nothing.
    pub(crate) fn admit(&self) {
        for carried in &self.files {
            let Carried::Moved(handle) = carried else {
                continue;
            };
            let Some(table) = handles::heap().kind(handle.page.kind()) else {
                continue;
            };
            if let Ok(token) = table.move_to(handle.page, &page_only, Owner::Request(handle.key)) {
                let _ = handle.request.set(token);
            }
        }
    }

    /// Declared memory expectation in bytes (`None` for `Auto`).
    #[cfg(test)]
    pub(crate) fn memory_expect_bytes(&self) -> Option<usize> {
        (self.memory_expect_mib != 0).then_some((self.memory_expect_mib as usize) << 20)
    }

    /// Declared hard memory limit in bytes (`None` for `Unlimited`).
    pub(crate) fn memory_limit_bytes(&self) -> Option<usize> {
        (self.memory_limit_mib != 0).then_some((self.memory_limit_mib as usize) << 20)
    }

    /// Host bytes owned by the immutable request part (§4.6).
    pub(crate) fn request_host_bytes(&self) -> usize {
        self.input.len().saturating_add(self.task.len())
    }
}

/// Decoded result of a completed worker job run.
pub(crate) type JobCallResult = std::result::Result<(Vec<u8>, Vec<Answered>), u8>;

/// Mutable per-attempt half of a worker job record (§4.1). Stored inside the
/// scheduler's `RunPart` on the heap and discarded wholesale on abandon or evict.
pub(crate) struct JobRun {
    /// The attempt's file handles, by token: each a slot of the handle
    /// heap the attempt owns, with its builder or file here.
    handles: HashMap<u64, Resource>,
    /// Who owns the attempt's slots.
    owner: Owner,
    /// The attempt's slots. Dropping it (the attempt ended, however) retires
    /// every one still live.
    ledger: Ledger,
    pub(crate) output: Vec<u8>,
    /// An effect response can outlive its stack frame while the memory gate parks the job.
    pub(super) pending_answer: Vec<u8>,
    pub(super) output_files: Vec<Answered>,
    /// Half-written temporary file during chunked `roc_task_finish` (§4.4, R5).
    /// Dropped automatically if the job is abandoned or evicted mid-write.
    pending_temp: Option<Entry>,
    /// The attempt's request in issue order (its `arrival_seq`), which keys
    /// a spec's job-side draws (N5); 0 outside a request.
    pub(super) ordinal: u64,
    /// The attempt's spec-mode random and clock draws (N5), from its first
    /// simulated read. A re-run is a new attempt and draws them again.
    pub(super) draws: Option<host_spec_io::inputs::Draws>,
    /// The attempt's request's delivery queue, when it is a stream's.
    stream: Option<Arc<super::streams::Channel>>,
}

impl JobRun {
    /// The state of an attempt outside any request: unit tests that call
    /// the job effects directly.
    pub(crate) fn new() -> Self {
        Self::for_request(u32::MAX)
    }

    /// The effect id of the attempt's request; `None` outside a request.
    pub(super) fn effect_id(&self) -> Option<u32> {
        match self.owner {
            Owner::Attempt(key) if key.request.0 != u32::MAX => Some(key.request.0),
            _ => None,
        }
    }

    /// The state of one attempt of the request with effect id `effect_id`.
    pub(crate) fn for_request(effect_id: u32) -> Self {
        let owner = Owner::Attempt(AttemptKey {
            request: RequestKey(effect_id),
            generation: NEXT_ATTEMPT.fetch_add(1, Ordering::Relaxed),
        });
        Self {
            handles: HashMap::new(),
            owner,
            ledger: Ledger::new(
                owner,
                Arc::clone(handles::heap()),
                2 * MAX_JOB_FILES as usize,
            ),
            output: Vec::new(),
            pending_answer: Vec::new(),
            output_files: Vec::new(),
            pending_temp: None,
            ordinal: 0,
            draws: None,
            stream: None,
        }
    }

    /// This attempt's updates go to `stream`, its request's delivery queue.
    pub(crate) fn streaming(mut self, stream: Option<Arc<super::streams::Channel>>) -> Self {
        self.stream = stream;
        self
    }

    #[cfg(test)]
    pub(crate) fn clear(&mut self) {
        self.pending_temp = None;
        self.draws = None;
        self.ledger.retire_all();
        self.handles.clear();
        self.output.clear();
        self.output_files.clear();
    }

    /// Mint a handle of this attempt holding `resource`. `None` at a cap.
    fn mint(&mut self, resource: Resource) -> Option<u64> {
        self.open(resource).ok()
    }

    /// Mint a handle of this attempt holding `resource`. At a cap,
    /// `Err(pending)`: whether the reaper will free room for it.
    fn open(&mut self, resource: Resource) -> std::result::Result<u64, bool> {
        let token = files::mint_job(self.owner)?;
        self.ledger.minted(token.slot_ref());
        self.handles.insert(token.0, resource);
        Ok(token.0)
    }

    /// Mint a handle for each of `files`, or none of them: at a cap the
    /// job is refused with a resource limit.
    fn mint_files(&mut self, files: &[Entry]) -> std::result::Result<Vec<u64>, u8> {
        if !files::has_room(self.owner, files.len()) {
            return Err(RESOURCE_LIMIT);
        }
        files
            .iter()
            .map(|file| {
                self.mint(Resource::File(file.clone()))
                    .ok_or(RESOURCE_LIMIT)
            })
            .collect()
    }

    /// The handles for an attempt of what a request carries: a fresh one
    /// on each file, and the request's own slot of each moved handle.
    fn take_carried(&mut self, carried: &[Carried]) -> std::result::Result<Vec<u64>, u8> {
        let files: Vec<Entry> = carried
            .iter()
            .filter_map(|c| match c {
                Carried::File(entry) => Some(entry.clone()),
                Carried::Moved(_) => None,
            })
            .collect();
        let mut minted = self.mint_files(&files)?.into_iter();
        let mut tokens = Vec::with_capacity(carried.len());
        for c in carried {
            match c {
                Carried::File(_) => tokens.push(minted.next().expect("one per file")),
                Carried::Moved(handle) => {
                    let token = *handle.request.get().ok_or(HANDLE_UNAVAILABLE)?;
                    self.handles.insert(token.0, Resource::Held(handle.key));
                    tokens.push(token.0);
                }
            }
        }
        Ok(tokens)
    }

    /// Who owns the slots this attempt mints: a kind of another feature
    /// (a process) mints with it and records the slot with [`Self::minted`].
    pub(super) fn owner(&self) -> Owner {
        self.owner
    }

    /// Record a slot of another kind this attempt minted, so a stop retires
    /// it with the attempt's own.
    pub(super) fn minted(&mut self, token: Token) {
        self.ledger.minted(token.slot_ref());
    }

    /// The path and authoritative byte size of a file this attempt holds, for
    /// `Cmd.arg_file`'s whole-file check. `None` for a builder, a file a job
    /// built (it lives in temporary storage and has no path of its own), or a
    /// token that names no file here.
    pub(super) fn file_path_and_size(&self, token: u64) -> Option<(std::path::PathBuf, u64)> {
        match self.handles.get(&token) {
            Some(Resource::File(entry)) => entry.path.clone().map(|path| (path, entry.size)),
            _ => None,
        }
    }

    /// Whether `owner` may use a handle of this attempt: its own, or its
    /// request's.
    pub(super) fn may_use(&self, token: u64, owner: Owner) -> bool {
        owner == self.owner
            || matches!(self.handles.get(&token), Some(Resource::Held(key)) if owner == Owner::Request(*key))
    }

    /// Publish the drops of this attempt's boxes, and forget the builders
    /// and files of the handles that retired. Called as each hosted effect
    /// returns: Roc may free a box just before the effect that makes the
    /// handle's last use, so not before it.
    pub(super) fn publish(&mut self) {
        if self.ledger.publish() == 0 {
            return;
        }
        let heap = handles::heap();
        for slot in self.ledger.entries() {
            if heap.state(*slot) != Some(SlotState::Live) {
                self.handles.remove(&slot.token().0);
            }
        }
    }
}

/// The active attempt's delivery queue, when its request is a stream's.
pub(super) fn active_stream() -> Option<Arc<super::streams::Channel>> {
    with_job_run(|run| run.stream.clone())
}

/// A hosted job effect: `f` inside the host-call guard, then publish the
/// attempt's dropped boxes. The trace records the call as a `begin` and an
/// `end` named `hosted.` and the hosted function, without its arguments.
pub(super) fn job_effect<R, F: FnOnce() -> R>(f: F) -> R {
    preempt::host_call(|| {
        let traced = if observe::trace::on() {
            let name = hosted_name(std::any::type_name::<F>());
            let run = job_effect_id();
            let begin = observe::trace::call_begin(run, super::WORKER_KIND, name);
            Some((name, run, begin))
        } else {
            None
        };
        let answer = f();
        if handles::heap().job_drops_pending() {
            with_job_run(JobRun::publish);
        }
        if let Some((name, run, begin)) = traced {
            observe::trace::call_end(run, super::WORKER_KIND, name, begin);
        }
        answer
    })
}

/// A hosted job effect the trace does not bracket: the call that records
/// an app's event is itself the record.
pub(super) fn job_effect_untraced<R>(f: impl FnOnce() -> R) -> R {
    preempt::host_call(|| {
        let answer = f();
        if handles::heap().job_drops_pending() {
            with_job_run(JobRun::publish);
        }
        answer
    })
}

/// `event` as the active job's: about the job's effect and, unless it is
/// an `end`, inside the job's run. A job's fiber can move between threads
/// and share one with other jobs, so the thread's own span says nothing.
/// Outside a job the event is left as it is.
pub(crate) fn job_trace(event: observe::trace::Event) -> observe::trace::Event {
    match job_effect_id() {
        Some(id) => event.in_run(id, super::WORKER_KIND),
        None => event,
    }
}

/// The effect whose job is running on this thread, if one is.
fn job_effect_id() -> Option<u32> {
    if preempt::has_active_job() {
        with_job_run(|run| run.effect_id())
    } else {
        None
    }
}

/// The trace name of a hosted call, from the type name of its closure:
/// `…::roc_tcp_connect::{{closure}}` is `hosted.tcp_connect`.
fn hosted_name(closure: &'static str) -> &'static str {
    static NAMES: Mutex<Vec<(&'static str, &'static str)>> = Mutex::new(Vec::new());
    let mut names = NAMES.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some(&(_, name)) = names
        .iter()
        .find(|(known, _)| std::ptr::eq(*known, closure))
    {
        return name;
    }
    let function = closure
        .rsplit("::")
        .find(|part| !part.starts_with('{'))
        .unwrap_or("call");
    let function = function.strip_prefix("roc_").unwrap_or(function);
    // One short string per hosted function, kept for the process.
    let name: &'static str = Box::leak(format!("hosted.{function}").into_boxed_str());
    names.push((closure, name));
    name
}

/// Build the heap-stored [`JobBody`] for one attempt of `request`, wired
/// through `roc_windows_register_workers` so apps without `Grants.workers`
/// do not link worker Roc FFI entry points.
pub(crate) fn make_request_body(
    request: Arc<JobRequest>,
    result_slot: Arc<Mutex<Option<JobCallResult>>>,
) -> Box<dyn JobBody> {
    Box::new(RequestBody {
        request,
        result_slot,
    })
}

struct RequestBody {
    request: Arc<JobRequest>,
    result_slot: Arc<Mutex<Option<JobCallResult>>>,
}

impl JobBody for RequestBody {
    fn execute(&mut self) {
        // Borrow `&self.request` from `RunPart` on the heap (Rule R1: zero owned
        // request data on the fiber stack!).
        let call_result = call_request_on_fiber(&self.request);
        if let Ok(mut slot) = self.result_slot.lock() {
            *slot = Some(call_result);
        }
    }
}

/// Run `request` on the current worker job fiber, obeying Rules R1–R5.
fn call_request_on_fiber(request: &JobRequest) -> JobCallResult {
    with_job_run(|run| run.ordinal = request.arrival_seq);
    let (input, inputs, prepared) = if let Some((name, len, count)) = &request.prep {
        let prep_input = &request.input[..*len];
        let prep_files = &request.files[..*count];
        let need = reserve_bytes_for_list(4 + name.len() + prep_input.len())
            .saturating_add(reserve_bytes_for_handles(prep_files.len()));
        preempt::gate_reserve(need);

        let boxes = mint_inputs_fallible(prep_files)?;
        let Some(pay) = RocList::try_owned_worker_payload(name, prep_input) else {
            preempt::abandon_active_job(StopCause::OutOfMemory);
        };
        preempt::set_active_job_context(Context::Preparation);
        preempt::enter_roc();
        // SAFETY: The instance, its lists and any resulting state belong to this job fiber.
        let held = unsafe { roc_engine_prepare(pay, boxes) };
        preempt::leave_roc();
        preempt::set_active_job_context(Context::Task);
        (&request.input[*len..], &request.files[*count..], Some(held))
    } else {
        (&request.input[..], &request.files[..], None)
    };

    let need = reserve_bytes_for_list(4 + request.task.len() + input.len())
        .saturating_add(reserve_bytes_for_handles(inputs.len()));
    preempt::gate_reserve(need);

    let answer = match (mint_inputs_fallible(inputs), prepared) {
        (Ok(boxes), Some(held)) => {
            let Some(pay) = RocList::try_owned_worker_payload(&request.task, input) else {
                // SAFETY: `held` lives in this job's arena; abandoning frees it wholesale.
                preempt::abandon_active_job(StopCause::OutOfMemory);
            };
            preempt::enter_roc();
            // SAFETY: All input values belong to this worker job.
            let answer = unsafe {
                let answer = roc_engine_ask(held, pay, boxes);
                roc_engine_forget(answer.held);
                answer.out
            };
            preempt::leave_roc();
            answer
        }
        (Ok(boxes), None) => {
            let Some(pay) = RocList::try_owned_worker_payload(&request.task, input) else {
                preempt::abandon_active_job(StopCause::OutOfMemory);
            };
            preempt::enter_roc();
            // SAFETY: The worker owns these arena lists and gives them to this turn.
            let answer = unsafe { roc_engine_work(pay, boxes) };
            preempt::leave_roc();
            answer
        }
        (Err(reason), held) => {
            if let Some(held) = held {
                preempt::enter_roc();
                // SAFETY: Releasing prepared state inside this job's arena.
                unsafe {
                    roc_engine_forget(held);
                }
                preempt::leave_roc();
            }
            return Err(reason);
        }
    };

    if preempt::should_stop() {
        // SAFETY: We hold the sole reference to `answer` in this job's arena.
        unsafe { answer.release_bytes() };
        return Err(UNAVAILABLE);
    }

    // Reserve decoded output bytes BEFORE copying out of the arena (§4.6, Rule R3).
    let output_len = expected_output_len(answer.bytes());
    if let Ok(len) = output_len {
        preempt::gate_reserve(len);
    }

    let decoded = decode_answer_into_run(answer.bytes());
    // SAFETY: We hold the sole reference to `answer`.
    unsafe { answer.release_bytes() };

    match decoded {
        Ok(()) => {
            let mut out = Vec::new();
            let mut out_files = Vec::new();
            with_job_run(|run| {
                out = std::mem::take(&mut run.output);
                out_files = std::mem::take(&mut run.output_files);
            });
            Ok((out, out_files))
        }
        Err(reason) => Err(reason),
    }
}

fn expected_output_len(bytes: &[u8]) -> std::result::Result<usize, u8> {
    let mut reader = Reader::new(bytes);
    let count = reader.u32().map_err(|_| CONTRACT)? as usize;
    if count > MAX_MESSAGE_HANDLES {
        return Err(RESOURCE_LIMIT);
    }
    let header_bytes = 4usize
        .checked_add(count.checked_mul(8).ok_or(CONTRACT)?)
        .ok_or(CONTRACT)?;
    bytes.len().checked_sub(header_bytes).ok_or(CONTRACT)
}

fn decode_answer_into_run(bytes: &[u8]) -> std::result::Result<(), u8> {
    let mut reader = Reader::new(bytes);
    let count = reader.u32().map_err(|_| CONTRACT)? as usize;
    if count > MAX_MESSAGE_HANDLES {
        return Err(RESOURCE_LIMIT);
    }
    let mut tokens = Vec::with_capacity(count);
    for _ in 0..count {
        tokens.push(reader.u64().map_err(|_| CONTRACT)?);
    }
    let tail_len = bytes.len().checked_sub(4 + 8 * count).ok_or(CONTRACT)?;
    let tail = reader.raw(tail_len).map_err(|_| CONTRACT)?;
    with_job_run(|run| {
        let mut decoded = Vec::with_capacity(tokens.len());
        for token in tokens {
            if Token(token).kind() == files::KIND {
                let Some(Resource::File(file)) = run.handles.get(&token) else {
                    return Err(CONTRACT);
                };
                decoded.push(Answered::File(file.clone()));
                continue;
            }
            // Any other kind moves to the page, which receives a new handle.
            // If a later token fails, `decoded` drops and retires every
            // already-moved `Owner::Page` slot automatically.
            let table = handles::heap().kind(Token(token).kind()).ok_or(CONTRACT)?;
            let allowed = |owner| run.may_use(token, owner);
            match table.move_to(Token(token), &allowed, Owner::Page) {
                Ok(page) => decoded.push(Answered::Handle(AnsweredHandle::new(page.0))),
                Err(SendRefused::Unusable(_)) => return Err(CONTRACT),
                Err(SendRefused::AtCap) => return Err(RESOURCE_LIMIT),
            }
        }
        run.output_files.extend(decoded);
        run.output.extend_from_slice(tail);
        preempt::note_host_bytes(tail.len() as isize);
        Ok(())
    })
}

enum BuilderStorage {
    Arena(ArenaBuilder),
    /// Fallback for standalone unit tests calling `roc_task_*` outside a fiber/arena.
    Heap(Vec<u8>),
}

impl BuilderStorage {
    fn len(&self) -> usize {
        match self {
            Self::Arena(b) => b.len(),
            Self::Heap(v) => v.len(),
        }
    }

    fn capacity(&self) -> usize {
        match self {
            Self::Arena(b) => b.capacity(),
            Self::Heap(v) => v.capacity(),
        }
    }

    fn as_slice(&self) -> &[u8] {
        match self {
            Self::Arena(b) => b.as_slice(),
            Self::Heap(v) => v.as_slice(),
        }
    }
}

enum Resource {
    Empty,
    File(Entry),
    /// A handle of another kind the attempt's request carries.
    Held(RequestKey),
    Builder {
        name: String,
        mime: String,
        data: BuilderStorage,
    },
}

// Standalone fallback for unit tests that invoke `roc_task_*` directly outside a job fiber.
thread_local! {
    static WORKER: RefCell<JobRun> = RefCell::new(JobRun::new());
}

pub(super) fn with_job_run<R>(f: impl FnOnce(&mut JobRun) -> R) -> R {
    if preempt::has_active_job() {
        preempt::with_active_job_state::<JobRun, R>(|run, _arena| f(run))
            .expect("active job state must be JobRun")
    } else {
        WORKER.with(|worker| f(&mut worker.borrow_mut()))
    }
}

/// Mint a slot of `table` for the active job's attempt, in its ledger, so
/// the slot retires when the attempt ends however it ends. A kind outside
/// this module (a TCP connection) mints through here.
pub(super) fn mint_for_job<T: host_handles::slot::Destroy + Send + 'static>(
    table: &host_handles::table::KindTable<T>,
    resource: T,
) -> std::result::Result<Token, host_handles::table::Refused<T>> {
    with_job_run(|run| {
        let token = table.mint(run.owner, resource)?;
        run.ledger.minted(token.slot_ref());
        Ok(token)
    })
}

/// Whether the active job may use handle `token` held by `owner`: its
/// attempt's own, or one its request carried.
pub(super) fn job_may_use(token: u64, owner: Owner) -> bool {
    with_job_run(|run| run.may_use(token, owner))
}

/// Whether `token` is a slot the active job's attempt minted itself.
pub(super) fn job_owns(owner: Owner) -> bool {
    with_job_run(|run| owner == run.owner)
}

/// Retire a slot the active job's attempt minted and never handed to Roc
/// (a connect that failed after its slot was taken).
pub(super) fn retire_for_job(token: Token) {
    with_job_run(|run| handles::heap().retire_owned(token.slot_ref(), run.owner));
}

fn mint_inputs_fallible(carried: &[Carried]) -> std::result::Result<RocList, u8> {
    let tokens = with_job_run(|run| run.take_carried(carried))?;
    match RocList::try_owned_worker_handles(&tokens) {
        Some(list) => Ok(list),
        None => {
            preempt::set_pending_fate(StopCause::OutOfMemory);
            Err(OUT_OF_MEMORY)
        }
    }
}

#[cfg(test)]
fn mint_inputs(files: &[Entry]) -> std::result::Result<RocList, u8> {
    let carried: Vec<Carried> = files.iter().cloned().map(Carried::File).collect();
    mint_inputs_fallible(&carried)
}

pub(super) fn entry(token: u64) -> Option<Entry> {
    with_job_run(|run| match run.handles.get(&token) {
        Some(Resource::File(file)) => Some(file.clone()),
        _ => None,
    })
}

/// Read `out.len()` bytes from the file handle `token` starting at `start` in
/// `CHUNK_BYTES` (1 MiB) chunks, checking `preempt::should_stop()` between
/// chunks (Rule R5).
fn read_file_chunked(token: u64, start: u64, out: &mut [u8]) -> bool {
    let mut offset = 0usize;
    while offset < out.len() {
        if preempt::should_stop() {
            return false;
        }
        let end = (offset + CHUNK_BYTES).min(out.len());
        let chunk_start = start + offset as u64;
        let ok = with_job_run(|run| {
            let Some(Resource::File(file)) = run.handles.get(&token) else {
                return false;
            };
            let Ok(mut locked) = file.lock_file() else {
                return false;
            };
            if locked.seek(SeekFrom::Start(chunk_start)).is_err() {
                return false;
            }
            locked.read_exact(&mut out[offset..end]).is_ok()
        });
        if !ok {
            return false;
        }
        offset = end;
    }
    true
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_size(token: u64) -> u64 {
    job_effect(|| {
        if job_file_context().is_err() {
            return 0;
        }
        with_job_run(|run| match run.handles.get(&token) {
            Some(Resource::File(file)) => file.size,
            _ => 0,
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_read(token: u64, start: u64, len: u64) -> RocList {
    job_effect(|| {
        if job_file_context().is_err() {
            return RocList::EMPTY;
        }
        // 1. Validate handle & range without holding any Entry across the gate (Rule R3).
        let valid = with_job_run(|run| match run.handles.get(&token) {
            Some(Resource::File(file)) => file.check_range(start, len).is_ok(),
            _ => false,
        });
        if !valid || len == 0 {
            return RocList::EMPTY;
        }
        let Ok(len_usize) = usize::try_from(len) else {
            preempt::set_pending_fate(StopCause::OutOfMemory);
            return RocList::EMPTY;
        };
        // 2. Reserve bytes first with ZERO owned host values on the stack (Rule R2/R3).
        preempt::gate_reserve(reserve_bytes_for_list(len_usize));

        // 3. Allocate via Rule R4 `try_take` and read in 1 MiB chunks with stop checks (R5).
        match RocList::try_owned_filled(len_usize, |out| read_file_chunked(token, start, out)) {
            Some(list) => list,
            None => {
                preempt::set_pending_fate(StopCause::OutOfMemory);
                RocList::EMPTY
            }
        }
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_mint() -> RocBox {
    job_effect(|| {
        // Reserve the box allocation before touching state (Rule R3).
        preempt::gate_reserve(reserve_bytes_for_handles(1));
        // Outside a job, or at the job's cap, mint a handle that names
        // nothing: every effect on it is refused, `open!` because the job
        // holds too many.
        let minted = if job_file_context().is_ok() {
            open_or_wait()
        } else {
            None
        };
        if let Some(token) = minted {
            return handles::slot_box(Token(token));
        }
        match try_box_worker_handle(0) {
            Some(boxed) => boxed,
            None => {
                preempt::set_pending_fate(StopCause::OutOfMemory);
                null_mut()
            }
        }
    })
}

/// `mint!`'s handle for the active attempt. At the attempt's cap, or the
/// kind's, with retired slots on their way to the reaper that make room,
/// the job waits for the reaper to free one and opens again (H7); with
/// none on their way, off a worker fiber, or in a preparation (which
/// cannot wait), `None`.
fn open_or_wait() -> Option<u64> {
    loop {
        let opened = with_job_run(|run| {
            // `mint!` names no handle, so nothing can still need the
            // attempt's dropped boxes: publish them first, so they count
            // as retirements and the reaper can free them.
            run.publish();
            run.open(Resource::Empty)
        });
        match opened {
            Ok(token) => return Some(token),
            Err(false) => return None,
            Err(true) => {
                let owner = with_job_run(|run| run.owner);
                waits::wait_for_slot(files::KIND, || !files::has_room(owner, 1)).ok()?;
                // The wait gave back unspent credit: reserve the box again.
                preempt::gate_reserve(reserve_bytes_for_handles(1));
            }
        }
    }
}

/// Why a builder effect did nothing. `open!`, `append!`, `append_file!`
/// and `finish!` answer an empty list when they did what was asked, and
/// otherwise the refusal's code byte followed by its payload, every number
/// little-endian (`Hosted.roc` documents the layout). Codes below 16 are
/// conditions a job handles; 16 and above are contract violations, which
/// the platform turns into a crash naming the call.
#[derive(Debug, PartialEq)]
enum Refusal {
    /// The builder would pass [`MAX_BUILDER_BYTES`] (or name/mime length bound):
    /// it holds `size` bytes and the call would add `adding` more. Nothing was added.
    TooLarge { size: u64, adding: u64 },
    /// The source file could not be read: it changed or went away.
    Unreadable,
    /// The job already holds [`MAX_JOB_FILES`] handles.
    TooManyHandles,
    /// The finished file could not be written to temporary storage.
    Unwritable { problem: u8, code: u32 },
    /// `open!` on a handle that is already a builder or a file.
    NotFresh,
    /// The builder was finished.
    Finished,
    /// No builder of this job has the token: one from an earlier job.
    StaleBuilder,
    /// No file of this job has the token: one from an earlier job.
    StaleSource,
    /// The range does not lie within the source file.
    OutsideSource,
}

const TOO_LARGE: u8 = 1;
const UNREADABLE: u8 = 2;
const TOO_MANY_HANDLES: u8 = 3;
const UNWRITABLE: u8 = 4;
const NOT_FRESH: u8 = 16;
const FINISHED: u8 = 17;
const STALE_BUILDER: u8 = 18;
const STALE_SOURCE: u8 = 19;
const OUTSIDE_SOURCE: u8 = 20;

const DISK_FULL: u8 = 1;
const ACCESS_DENIED: u8 = 2;
const OTHER_PROBLEM: u8 = 3;

impl Refusal {
    fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        match *self {
            Self::TooLarge { size, adding } => {
                out.push(TOO_LARGE);
                out.extend((MAX_BUILDER_BYTES as u64).to_le_bytes());
                out.extend(size.to_le_bytes());
                out.extend(adding.to_le_bytes());
            }
            Self::Unreadable => out.push(UNREADABLE),
            Self::TooManyHandles => {
                out.push(TOO_MANY_HANDLES);
                out.extend(u64::from(MAX_JOB_FILES).to_le_bytes());
            }
            Self::Unwritable { problem, code } => {
                out.push(UNWRITABLE);
                out.push(problem);
                out.extend(code.to_le_bytes());
            }
            Self::NotFresh => out.push(NOT_FRESH),
            Self::Finished => out.push(FINISHED),
            Self::StaleBuilder => out.push(STALE_BUILDER),
            Self::StaleSource => out.push(STALE_SOURCE),
            Self::OutsideSource => out.push(OUTSIDE_SOURCE),
        }
        out
    }

    /// Classify a failure to write a finished builder out.
    fn unwritable(error: &io::Error) -> Self {
        let code = error.raw_os_error().map_or(0, |code| code as u32);
        let problem = if error.kind() == io::ErrorKind::StorageFull
            || code == ERROR_DISK_FULL
            || code == ERROR_HANDLE_DISK_FULL
        {
            DISK_FULL
        } else if error.kind() == io::ErrorKind::PermissionDenied || code == ERROR_ACCESS_DENIED {
            ACCESS_DENIED
        } else {
            OTHER_PROBLEM
        };
        Self::Unwritable { problem, code }
    }
}

/// Rule R4 fallible answer list for a builder effect: empty when it succeeded.
/// Whether app code running here may call the job file effects: only a
/// worker preparation or task may (D8).
fn job_file_context() -> std::result::Result<(), WrongContext> {
    crate::context::check(Effect::JobFile)
}

/// The answer a builder effect gives when it is called in the wrong
/// context: the shared `WrongContext` code alone. It did nothing.
fn wrong_context(_: WrongContext) -> RocList {
    RocList::try_owned_bytes(&[WrongContext::CODE]).unwrap_or(RocList::EMPTY)
}

fn try_answer(result: std::result::Result<(), Refusal>) -> RocList {
    match result {
        Ok(()) => RocList::EMPTY,
        Err(refusal) => match RocList::try_owned_bytes(&refusal.encode()) {
            Some(list) => list,
            None => {
                preempt::set_pending_fate(StopCause::OutOfMemory);
                RocList::EMPTY
            }
        },
    }
}

#[cfg(test)]
fn answer(result: std::result::Result<(), Refusal>) -> RocList {
    try_answer(result)
}

/// The refusal for a token that is not an open builder of this job.
fn not_a_builder(resource: Option<&Resource>) -> Refusal {
    match resource {
        // `finish!` turns the builder's own handle into its file.
        Some(Resource::File(_)) => Refusal::Finished,
        _ => Refusal::StaleBuilder,
    }
}

/// Validate that `token` is a file of this job covering `start..start + len`.
fn validate_source(token: u64, start: u64, len: u64) -> std::result::Result<(), Refusal> {
    with_job_run(|run| {
        let Some(Resource::File(file)) = run.handles.get(&token) else {
            return Err(Refusal::StaleSource);
        };
        file.check_range(start, len)
            .map_err(|_| Refusal::OutsideSource)
    })
}

fn validate_open_preconditions(
    token: u64,
    name_len: usize,
    mime_len: usize,
    from: u64,
    start: u64,
    len: u64,
) -> std::result::Result<(), Refusal> {
    // Check bounded name and media type FIRST (§4.4).
    if name_len > MAX_BUILDER_NAME_BYTES {
        return Err(Refusal::TooLarge {
            size: 0,
            adding: name_len as u64,
        });
    }
    if mime_len > MAX_BUILDER_MIME_BYTES {
        return Err(Refusal::TooLarge {
            size: 0,
            adding: mime_len as u64,
        });
    }
    // `mint!` answers a handle that names nothing when the job holds as
    // many as it may, and `open!` follows it directly.
    with_job_run(|run| match run.handles.get(&token) {
        Some(Resource::Empty) => Ok(()),
        Some(_) => Err(Refusal::NotFresh),
        None => Err(Refusal::TooManyHandles),
    })?;
    if from != 0 {
        if len > MAX_BUILDER_BYTES as u64 {
            return Err(Refusal::TooLarge {
                size: 0,
                adding: len,
            });
        }
        validate_source(from, start, len)?;
    }
    Ok(())
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_open(
    token: u64,
    name: RocList,
    mime: RocList,
    from: u64,
    start: u64,
    len: u64,
) -> RocList {
    job_effect(|| {
        if let Err(refusal) = job_file_context() {
            // SAFETY: Caller transferred one reference to `name` and `mime`.
            unsafe {
                name.release_bytes();
                mime.release_bytes();
            }
            return wrong_context(refusal);
        }
        let name_len = name.bytes().len();
        let mime_len = mime.bytes().len();

        // 1. Check all bounds and preconditions BEFORE reserving or allocating Strings!
        if let Err(refusal) =
            validate_open_preconditions(token, name_len, mime_len, from, start, len)
        {
            // SAFETY: Caller transferred one reference to `name` and `mime`.
            unsafe {
                name.release_bytes();
                mime.release_bytes();
            }
            preempt::gate_reserve(reserve_bytes_for_list(32));
            return try_answer(Err(refusal));
        }

        // 2. Reserve bytes for builder header, starting range, metadata, and potential refusal
        //    with ZERO owned Rust locals on the stack (Rule R2/R3; `name`/`mime` are arena RocLists).
        let starting_bytes = if from == 0 {
            0
        } else {
            align_up_page(len as usize)
        };
        let need = (3 * PAGE_SIZE)
            .saturating_add(starting_bytes)
            .saturating_add(name_len)
            .saturating_add(mime_len);
        preempt::gate_reserve(need);

        // 3. Copy bounded strings and release arena inputs.
        let _owned_strings = preempt::OwnedGuard::new();
        let chosen_name = String::from_utf8_lossy(name.bytes()).into_owned();
        let chosen_mime = String::from_utf8_lossy(mime.bytes()).into_owned();
        // SAFETY: Caller transferred one reference to `name` and `mime`.
        unsafe {
            name.release_bytes();
            mime.release_bytes();
        }

        try_answer(open_reserved(
            token,
            chosen_name,
            chosen_mime,
            from,
            start,
            len,
        ))
    })
}

/// Create the builder using already-reserved credit (`TryCredit` in arena, `Vec` in fallback).
fn open_reserved(
    token: u64,
    name: String,
    mime: String,
    from: u64,
    start: u64,
    len: u64,
) -> std::result::Result<(), Refusal> {
    let mut data = if let Some(res) =
        preempt::with_active_job_state_try_credit::<JobRun, _>(|_run, arena, credit| {
            ArenaBuilder::new_in(arena, credit)
        }) {
        match res {
            Ok(builder) => BuilderStorage::Arena(builder),
            Err(_) => {
                preempt::set_pending_fate(StopCause::OutOfMemory);
                return Ok(());
            }
        }
    } else {
        BuilderStorage::Heap(Vec::new())
    };

    if from != 0 && len > 0 {
        let len_usize = len as usize;
        match &mut data {
            BuilderStorage::Arena(builder) => {
                // Grow in arena using pre-reserved credit, then fill via chunked reads (R5).
                let res = preempt::with_active_job_state_try_credit::<JobRun, _>(
                    |_run, arena, credit| {
                        builder.reserve_and_fill(
                            arena,
                            len_usize,
                            |out| read_file_chunked(from, start, out),
                            credit,
                        )
                    },
                )
                .expect("active job arena present");
                match res {
                    Ok(true) => {}
                    Ok(false) => {
                        let _ = preempt::with_active_job_state::<JobRun, _>(|_run, arena| {
                            if let BuilderStorage::Arena(ab) = data {
                                ab.free(arena);
                            }
                        });
                        return if preempt::should_stop() {
                            Ok(())
                        } else {
                            Err(Refusal::Unreadable)
                        };
                    }
                    Err(_) => {
                        let _ = preempt::with_active_job_state::<JobRun, _>(|_run, arena| {
                            if let BuilderStorage::Arena(ab) = data {
                                ab.free(arena);
                            }
                        });
                        preempt::set_pending_fate(StopCause::OutOfMemory);
                        return Ok(());
                    }
                }
            }
            BuilderStorage::Heap(vec) => {
                vec.resize(len_usize, 0);
                if !read_file_chunked(from, start, vec) {
                    return if preempt::should_stop() {
                        Ok(())
                    } else {
                        Err(Refusal::Unreadable)
                    };
                }
            }
        }
    }

    let meta_bytes = name.len().saturating_add(mime.len());
    with_job_run(|run| {
        run.handles
            .insert(token, Resource::Builder { name, mime, data });
    });
    preempt::note_host_bytes(meta_bytes as isize);
    Ok(())
}

#[cfg(test)]
fn open(
    token: u64,
    name: String,
    mime: String,
    from: u64,
    start: u64,
    len: u64,
) -> std::result::Result<(), Refusal> {
    validate_open_preconditions(token, name.len(), mime.len(), from, start, len)?;
    open_reserved(token, name, mime, from, start, len)
}

/// Make room for `extra` more bytes in a standalone `Vec<u8>` builder, or refuse
/// when that would pass [`MAX_BUILDER_BYTES`].
fn grow_vec(data: &mut Vec<u8>, extra: u64) -> std::result::Result<(), Refusal> {
    let needed = usize::try_from(extra)
        .ok()
        .and_then(|extra| data.len().checked_add(extra))
        .filter(|&needed| needed <= MAX_BUILDER_BYTES)
        .ok_or(Refusal::TooLarge {
            size: data.len() as u64,
            adding: extra,
        })?;
    if needed > data.capacity() {
        let target = needed.max(data.capacity().saturating_mul(2).min(MAX_BUILDER_BYTES));
        data.reserve_exact(target - data.len());
    }
    Ok(())
}

fn check_builder_growth(token: u64, extra: u64) -> std::result::Result<(usize, usize), Refusal> {
    with_job_run(|run| {
        let Some(Resource::Builder { data, .. }) = run.handles.get(&token) else {
            return Err(not_a_builder(run.handles.get(&token)));
        };
        let cur_len = data.len();
        let cur_cap = data.capacity();
        let needed = usize::try_from(extra)
            .ok()
            .and_then(|e| cur_len.checked_add(e))
            .filter(|&n| n <= MAX_BUILDER_BYTES)
            .ok_or(Refusal::TooLarge {
                size: cur_len as u64,
                adding: extra,
            })?;
        let new_pages = align_up_page(needed).saturating_sub(cur_cap);
        Ok((cur_len, new_pages))
    })
}

fn append_reserved(token: u64, bytes: &[u8]) -> std::result::Result<(), Refusal> {
    if let Some(res) =
        preempt::with_active_job_state_try_credit::<JobRun, _>(|run, arena, credit| {
            let Some(Resource::Builder { data, .. }) = run.handles.get_mut(&token) else {
                return Err(not_a_builder(run.handles.get(&token)));
            };
            match data {
                BuilderStorage::Arena(builder) => {
                    let cur_len = builder.len();
                    let extra = bytes.len() as u64;
                    if cur_len
                        .checked_add(bytes.len())
                        .is_none_or(|n| n > MAX_BUILDER_BYTES)
                    {
                        return Err(Refusal::TooLarge {
                            size: cur_len as u64,
                            adding: extra,
                        });
                    }
                    if builder.extend_from_slice(arena, bytes, credit).is_err() {
                        preempt::set_pending_fate(StopCause::OutOfMemory);
                    }
                    Ok(())
                }
                BuilderStorage::Heap(vec) => {
                    grow_vec(vec, bytes.len() as u64)?;
                    vec.extend_from_slice(bytes);
                    Ok(())
                }
            }
        })
    {
        res
    } else {
        WORKER.with(|worker| {
            let mut run = worker.borrow_mut();
            let Some(Resource::Builder {
                data: BuilderStorage::Heap(vec),
                ..
            }) = run.handles.get_mut(&token)
            else {
                return Err(not_a_builder(run.handles.get(&token)));
            };
            grow_vec(vec, bytes.len() as u64)?;
            vec.extend_from_slice(bytes);
            Ok(())
        })
    }
}

#[cfg(test)]
fn append(token: u64, bytes: &[u8]) -> std::result::Result<(), Refusal> {
    append_reserved(token, bytes)
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_append(token: u64, bytes: RocList) -> RocList {
    job_effect(|| {
        if let Err(refusal) = job_file_context() {
            // SAFETY: Caller transferred one reference to `bytes`.
            unsafe { bytes.release_bytes() };
            return wrong_context(refusal);
        }
        let extra = bytes.bytes().len() as u64;
        // 1. Check builder bound FIRST (Rule R3).
        let growth_bytes = match check_builder_growth(token, extra) {
            Ok((_, delta)) => delta,
            Err(refusal) => {
                // SAFETY: Caller transferred one reference to `bytes`.
                unsafe { bytes.release_bytes() };
                preempt::gate_reserve(reserve_bytes_for_list(32));
                return try_answer(Err(refusal));
            }
        };
        // 2. Reserve growth + refusal margin with ZERO owned Rust locals (Rule R2/R3).
        preempt::gate_reserve(growth_bytes.saturating_add(2 * PAGE_SIZE));

        // 3. Perform append using pre-reserved credit and release `bytes`.
        let result = append_reserved(token, bytes.bytes());
        // SAFETY: Caller transferred one reference to `bytes`.
        unsafe { bytes.release_bytes() };
        try_answer(result)
    })
}

fn append_file_reserved(
    token: u64,
    file: u64,
    start: u64,
    len: u64,
) -> std::result::Result<(), Refusal> {
    // Validate builder bound FIRST, then source range (matches builder-errors spec).
    let _ = check_builder_growth(token, len)?;
    validate_source(file, start, len)?;
    if len == 0 {
        return Ok(());
    }
    let len_usize = len as usize;

    if let Some(res) =
        preempt::with_active_job_state_try_credit::<JobRun, _>(|run, arena, credit| {
            // Take the ArenaBuilder temporarily out or borrow via raw pointer?
            // We borrow `&run.handles` for the source file inside chunked reads, so we
            // clone the source `Entry` (refcount bump only, dropped before tail!).
            let source_entry = match run.handles.get(&file) {
                Some(Resource::File(entry)) => entry.clone(),
                _ => return Err(Refusal::StaleSource),
            };
            let Some(Resource::Builder { data, .. }) = run.handles.get_mut(&token) else {
                return Err(not_a_builder(run.handles.get(&token)));
            };
            match data {
                BuilderStorage::Arena(builder) => {
                    let fill_res = builder.reserve_and_fill(
                        arena,
                        len_usize,
                        |out| read_entry_chunked(&source_entry, start, out),
                        credit,
                    );
                    match fill_res {
                        Ok(true) => Ok(()),
                        Ok(false) => {
                            if preempt::should_stop() {
                                Ok(())
                            } else {
                                Err(Refusal::Unreadable)
                            }
                        }
                        Err(_) => {
                            preempt::set_pending_fate(StopCause::OutOfMemory);
                            Ok(())
                        }
                    }
                }
                BuilderStorage::Heap(vec) => {
                    grow_vec(vec, len)?;
                    let at = vec.len();
                    vec.resize(at + len_usize, 0);
                    if !read_entry_chunked(&source_entry, start, &mut vec[at..]) {
                        vec.truncate(at);
                        return if preempt::should_stop() {
                            Ok(())
                        } else {
                            Err(Refusal::Unreadable)
                        };
                    }
                    Ok(())
                }
            }
        })
    {
        res
    } else {
        let source_entry = entry(file).ok_or(Refusal::StaleSource)?;
        WORKER.with(|worker| {
            let mut run = worker.borrow_mut();
            let Some(Resource::Builder {
                data: BuilderStorage::Heap(vec),
                ..
            }) = run.handles.get_mut(&token)
            else {
                return Err(not_a_builder(run.handles.get(&token)));
            };
            grow_vec(vec, len)?;
            let at = vec.len();
            vec.resize(at + len_usize, 0);
            if !read_entry_chunked(&source_entry, start, &mut vec[at..]) {
                vec.truncate(at);
                return if preempt::should_stop() {
                    Ok(())
                } else {
                    Err(Refusal::Unreadable)
                };
            }
            Ok(())
        })
    }
}

fn read_entry_chunked(file: &Entry, start: u64, out: &mut [u8]) -> bool {
    let mut offset = 0usize;
    while offset < out.len() {
        if preempt::should_stop() {
            return false;
        }
        let end = (offset + CHUNK_BYTES).min(out.len());
        let chunk_start = start + offset as u64;
        let Ok(mut locked) = file.lock_file() else {
            return false;
        };
        if locked.seek(SeekFrom::Start(chunk_start)).is_err() {
            return false;
        }
        if locked.read_exact(&mut out[offset..end]).is_err() {
            return false;
        }
        offset = end;
    }
    true
}

#[cfg(test)]
fn append_file(token: u64, file: u64, start: u64, len: u64) -> std::result::Result<(), Refusal> {
    append_file_reserved(token, file, start, len)
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_append_file(token: u64, file: u64, start: u64, len: u64) -> RocList {
    job_effect(|| {
        if let Err(refusal) = job_file_context() {
            return wrong_context(refusal);
        }
        // 1. Check builder bound FIRST, then source range (Rule R3).
        let growth_bytes = match check_builder_growth(token, len) {
            Ok((_, delta)) => delta,
            Err(refusal) => {
                preempt::gate_reserve(reserve_bytes_for_list(32));
                return try_answer(Err(refusal));
            }
        };
        if let Err(refusal) = validate_source(file, start, len) {
            preempt::gate_reserve(reserve_bytes_for_list(32));
            return try_answer(Err(refusal));
        }
        // 2. Reserve growth + refusal margin with ZERO owned locals (Rule R2/R3).
        preempt::gate_reserve(growth_bytes.saturating_add(2 * PAGE_SIZE));

        try_answer(append_file_reserved(token, file, start, len))
    })
}

/// Write the builder out in 1 MiB chunks checking `should_stop()` (Rule R5),
/// storing the half-written temporary file in `JobRun.pending_temp` (Rule R1),
/// and never holding a handle-table borrow across disk writes (§4.4).
///
/// On success, the builder's own handle becomes the finished file and its arena
/// large block is freed immediately. On failure, the temp file is deleted and
/// the builder stays open.
fn finish(token: u64) -> std::result::Result<(), Refusal> {
    let _owned_finish = preempt::OwnedGuard::new();
    // 1. Inspect builder metadata and drop handle-table borrow BEFORE any disk I/O!
    let (name, mime, total_len) = with_job_run(|run| {
        let Some(Resource::Builder { name, mime, data }) = run.handles.get(&token) else {
            return Err(not_a_builder(run.handles.get(&token)));
        };
        Ok((name.clone(), mime.clone(), data.len()))
    })?;

    // 2. Create empty `FILE_FLAG_DELETE_ON_CLOSE` temporary file and place it in
    //    `JobRun.pending_temp` so it is always reachable from the job record (Rule R1).
    let temp = Entry::temporary(&name, &mime, &[]).map_err(|error| Refusal::unwritable(&error))?;
    drop(name);
    drop(mime);
    with_job_run(|run| {
        run.pending_temp = Some(temp);
    });

    // 3. Write in `CHUNK_BYTES` (1 MiB) chunks with a stop check between chunks (Rule R5).
    //    We never hold a `RefCell` borrow across writes on the fallback path, and on
    //    an active fiber we take disjoint borrows of `run.handles` and `run.pending_temp`.
    let mut offset = 0usize;
    while offset < total_len {
        if preempt::should_stop() {
            with_job_run(|run| {
                run.pending_temp = None;
            });
            return Ok(());
        }
        let end = (offset + CHUNK_BYTES).min(total_len);
        let write_result = if let Some(res) =
            preempt::with_active_job_state::<JobRun, _>(|run, _arena| {
                let Some(Resource::Builder { data, .. }) = run.handles.get(&token) else {
                    return Ok(());
                };
                let slice = &data.as_slice()[offset..end];
                let temp_entry = run
                    .pending_temp
                    .as_ref()
                    .expect("pending_temp alive during finish");
                let mut file = temp_entry.lock_file()?;
                file.write_all(slice)
            }) {
            res
        } else {
            // Standalone fallback: copy chunk & clone Entry handle before dropping RefCell borrow.
            let (chunk, temp_entry) = WORKER.with(|worker| {
                let run = worker.borrow();
                let chunk = match run.handles.get(&token) {
                    Some(Resource::Builder { data, .. }) => data.as_slice()[offset..end].to_vec(),
                    _ => Vec::new(),
                };
                let temp = run.pending_temp.clone().expect("pending_temp alive");
                (chunk, temp)
            });
            let mut file = temp_entry
                .lock_file()
                .map_err(|error| Refusal::unwritable(&error))?;
            file.write_all(&chunk)
        };

        if let Err(error) = write_result {
            with_job_run(|run| {
                run.pending_temp = None;
            });
            return Err(Refusal::unwritable(&error));
        }
        offset = end;
    }

    if preempt::should_stop() {
        with_job_run(|run| {
            run.pending_temp = None;
        });
        return Ok(());
    }

    // 4. Commit: move finished temp file into `handles[token]` and release builder memory!
    if preempt::with_active_job_state::<JobRun, _>(|run, arena| {
        let mut entry = run
            .pending_temp
            .take()
            .expect("pending_temp present on finish commit");
        entry.size = total_len as u64;
        if let Some(Resource::Builder { name, mime, data }) =
            run.handles.insert(token, Resource::File(entry))
        {
            preempt::note_host_bytes(-(name.len().saturating_add(mime.len()) as isize));
            if let BuilderStorage::Arena(ab) = data {
                ab.free(arena);
            }
        }
    })
    .is_none()
    {
        WORKER.with(|worker| {
            let mut run = worker.borrow_mut();
            let mut entry = run
                .pending_temp
                .take()
                .expect("pending_temp present on finish commit");
            entry.size = total_len as u64;
            run.handles.insert(token, Resource::File(entry));
        });
    }
    Ok(())
}

#[unsafe(no_mangle)]
extern "C" fn roc_task_finish(token: u64) -> RocList {
    job_effect(|| {
        if let Err(refusal) = job_file_context() {
            return wrong_context(refusal);
        }
        // Reserve space for potential refusal answer before touching state (Rule R3).
        preempt::gate_reserve(reserve_bytes_for_list(32));
        try_answer(finish(token))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::effects::arena::Region;
    use crate::effects::preempt::{PreemptTier, WorkerPoolConfig};
    use std::time::Instant;

    fn hold(resource: Resource) -> u64 {
        let token = files::next_token();
        WORKER.with(|worker| worker.borrow_mut().handles.insert(token, resource));
        token
    }

    #[test]
    fn worker_reads_fill_lists_and_builders_in_place() {
        let _task = crate::context::stand_in(Context::Task);
        let source = Entry::temporary("in.bin", "application/octet-stream", b"0123456789")
            .expect("temporary file");
        let file = hold(Resource::File(source));

        let read = roc_task_read(file, 2, 5);
        assert_eq!(read.bytes(), b"23456");
        // SAFETY: The host owns the only reference to the list it made.
        unsafe { read.release_bytes() };
        for (start, len) in [(8, 5), (u64::MAX, 2)] {
            assert!(roc_task_read(file, start, len).bytes().is_empty());
        }

        let builder = hold(Resource::Builder {
            name: "out.bin".into(),
            mime: "application/octet-stream".into(),
            data: BuilderStorage::Heap(b"ab".to_vec()),
        });
        assert!(roc_task_append_file(builder, file, 7, 3).bytes().is_empty());
        assert_eq!(
            append_file(builder, file, 9, 2),
            Err(Refusal::OutsideSource)
        );
        WORKER.with(|worker| match worker.borrow().handles.get(&builder) {
            Some(Resource::Builder { data, .. }) => assert_eq!(data.as_slice(), b"ab789"),
            _ => panic!("the builder is gone"),
        });
        WORKER.with(|worker| worker.borrow_mut().clear());
    }

    /// Free a Box(U64) given its payload pointer.
    ///
    /// # Safety
    /// `payload` is a host-made handle box with one reference.
    unsafe fn free_box(payload: RocBox) {
        // SAFETY: The box's allocation starts one word before its payload.
        unsafe {
            crate::roc_platform_abi::roc_dealloc(payload.cast::<usize>().sub(1).cast(), 8);
        }
    }

    #[test]
    fn worker_handle_boxes_belong_to_the_worker_table() {
        use std::sync::mpsc;

        // A worker mints, uses and frees its handle boxes in its own table.
        let (done, finished) = mpsc::channel();
        std::thread::spawn(move || {
            let _task = crate::context::stand_in(Context::Task);
            let source = Entry::temporary("in.bin", "application/octet-stream", b"abc")
                .expect("temporary file");
            let source_file = source.file_watch().expect("an OS file");
            let list = mint_inputs(std::slice::from_ref(&source)).expect("a free slot");
            drop(source);
            // SAFETY: The list holds one owned box, and Box(U64) lists
            // store their count and refcount in the two words before it.
            unsafe {
                let boxes = list.elements.cast::<RocBox>();
                free_box(boxes.read());
                crate::roc_platform_abi::roc_dealloc(boxes.cast::<usize>().sub(2).cast(), 8);
            }

            let builder = roc_task_mint();
            // SAFETY: A live handle box holding its token.
            let token = unsafe { builder.cast::<u64>().read() };
            let opened = roc_task_open(token, RocList::EMPTY, RocList::EMPTY, 0, 0, 0);
            assert!(opened.bytes().is_empty());
            assert!(
                roc_task_append(token, RocList::owned_bytes(b"xyz"))
                    .bytes()
                    .is_empty()
            );
            assert!(roc_task_finish(token).bytes().is_empty());
            // The builder's own handle is now the finished file.
            let output = entry(token).expect("the finished file");
            assert_eq!(output.read_range(0, 3).expect("its bytes"), b"xyz");
            let output_file = output.file_watch().expect("an OS file");
            drop(output);
            // SAFETY: Roc would free it at refcount zero; we hold the only one.
            unsafe { free_box(builder) };
            // The worker table, not the box, owns the handle until the job ends.
            assert!(entry(token).is_some());
            WORKER.with(|worker| worker.borrow_mut().clear());
            done.send((source_file, output_file)).unwrap();
        });
        let (source_file, output_file) = finished
            .recv_timeout(Duration::from_secs(10))
            .expect("the worker finished");
        // Ending the job closed both OS files, deleting the temporary ones.
        assert!(source_file.upgrade().is_none());
        assert!(output_file.upgrade().is_none());
    }

    fn slot_state(token: u64) -> Option<SlotState> {
        handles::heap().state(Token(token).slot_ref())
    }

    #[test]
    fn a_dropped_job_box_is_published_when_the_next_effect_returns() {
        let _task = crate::context::stand_in(Context::Task);
        let boxed = roc_task_mint();
        // SAFETY: A fresh handle box holding its token.
        let token = unsafe { boxed.cast::<u64>().read() };
        // SAFETY: Roc frees the box at refcount zero; we hold the only one.
        unsafe { free_box(boxed) };
        // Roc may free a box just before the effect that uses the handle
        // last, so the handle stays usable until an effect returns.
        assert_eq!(slot_state(token), Some(SlotState::Live));
        assert!(WORKER.with(|worker| worker.borrow().handles.contains_key(&token)));
        roc_task_size(token);
        assert_ne!(slot_state(token), Some(SlotState::Live));
        assert!(WORKER.with(|worker| !worker.borrow().handles.contains_key(&token)));
    }

    #[test]
    fn an_answer_reads_a_returned_handle_whose_box_roc_freed() {
        let _task = crate::context::stand_in(Context::Task);
        let file = Entry::temporary("out.txt", "text/plain", b"abc").expect("temporary file");
        let list = mint_inputs(std::slice::from_ref(&file)).expect("room");
        // SAFETY: The list holds one owned box; Roc frees the box and the
        // list before the host reads the answer that names it.
        let token = unsafe {
            let boxes = list.elements.cast::<RocBox>();
            let boxed = boxes.read();
            let token = boxed.cast::<u64>().read();
            free_box(boxed);
            crate::roc_platform_abi::roc_dealloc(boxes.cast::<usize>().sub(2).cast(), 8);
            token
        };
        let mut answer = 1u32.to_le_bytes().to_vec();
        answer.extend(token.to_le_bytes());
        answer.extend(b"tail");
        assert_eq!(decode_answer_into_run(&answer), Ok(()));
        WORKER.with(|worker| {
            let mut run = worker.borrow_mut();
            assert_eq!(run.output_files.len(), 1);
            assert_eq!(run.output, b"tail");
            run.clear();
        });
        assert_ne!(slot_state(token), Some(SlotState::Live));
    }

    /// A request carrying `count` handles of a kind without a record, the
    /// first `init` of them given to a preparation when `init` is set.
    fn carrying(count: u32, init: Option<u32>) -> Vec<u8> {
        let mut out = Vec::new();
        let task = b"demo/task";
        out.extend((task.len() as u32).to_le_bytes());
        out.extend(task);
        out.extend(0u32.to_le_bytes());
        out.extend(count.to_le_bytes());
        out.extend(1000u32.to_le_bytes());
        out.push(1);
        match init {
            None => out.push(0),
            Some(files) => {
                out.push(1);
                out.extend(4u32.to_le_bytes());
                out.extend(b"prep");
                out.extend(0u32.to_le_bytes());
                out.extend(files.to_le_bytes());
            }
        }
        out
    }

    fn probe(destroyed: &Arc<std::sync::atomic::AtomicUsize>) -> u64 {
        handles::probe::TABLE
            .mint(
                Owner::Page,
                handles::probe::Probe {
                    destroyed: destroyed.clone(),
                    linger: Duration::ZERO,
                    hold: None,
                },
            )
            .ok()
            .expect("room for a probe")
            .0
    }

    fn read(tokens: &[u64], wire: &[u8]) -> std::result::Result<JobRequest, u8> {
        JobRequest::read(tokens, &mut Reader::new(wire)).expect("a well-formed request")
    }

    fn page_may_use(token: u64) -> bool {
        handles::probe::TABLE
            .usable(Token(token), &page_only)
            .is_ok()
    }

    fn wait_destroyed(destroyed: &std::sync::atomic::AtomicUsize, count: usize) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while destroyed.load(Ordering::Acquire) != count {
            assert!(Instant::now() < deadline, "the reaper did not destroy it");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    #[test]
    fn an_exclusive_handle_moves_to_its_request_only_when_admitted() {
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let token = probe(&destroyed);
        let request = read(&[token], &carrying(1, None)).expect("no fault");
        // A request that is read and never admitted moves nothing.
        assert!(page_may_use(token));
        request.admit();
        assert!(!page_may_use(token));
        // A request cancelled while queued ends, and destroys what it carried.
        drop(request);
        wait_destroyed(&destroyed, 1);
    }

    #[test]
    fn a_moved_or_duplicated_exclusive_handle_is_unavailable() {
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let token = probe(&destroyed);
        assert_eq!(
            read(&[token, token], &carrying(2, None)).err(),
            Some(HANDLE_UNAVAILABLE)
        );
        assert!(page_may_use(token));
        let first = read(&[token], &carrying(1, None)).expect("no fault");
        first.admit();
        assert_eq!(
            read(&[token], &carrying(1, None)).err(),
            Some(HANDLE_UNAVAILABLE)
        );
        drop(first);
        wait_destroyed(&destroyed, 1);
    }

    #[test]
    fn an_exclusive_handle_cannot_go_to_a_preparation() {
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let token = probe(&destroyed);
        assert_eq!(
            read(&[token], &carrying(1, Some(1))).err(),
            Some(EXCLUSIVE_IN_PREPARATION)
        );
        // To the task that reads the preparation's state, it may.
        let request = read(&[token], &carrying(1, Some(0))).expect("no fault");
        drop(request);
        assert!(page_may_use(token));
        handles::heap().retire_owned(Token(token).slot_ref(), Owner::Page);
        wait_destroyed(&destroyed, 1);
    }

    #[test]
    fn every_attempt_gets_the_request_slot_and_an_answer_moves_it_to_the_page() {
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let token = probe(&destroyed);
        let request = read(&[token], &carrying(1, None)).expect("no fault");
        request.admit();

        // An evicted attempt freed its box; the request's slot is kept, and
        // the next attempt is handed the same slot.
        let mut evicted = JobRun::for_request(1);
        let held = evicted.take_carried(&request.files).expect("carried")[0];
        let payload = handles::slot_box(Token(held));
        // SAFETY: Roc frees a box at refcount zero through `roc_dealloc`.
        unsafe { free_box(payload) };
        drop(evicted);
        assert_eq!(slot_state(held), Some(SlotState::Live));

        let mut run = JobRun::for_request(1);
        assert_eq!(run.take_carried(&request.files), Ok(vec![held]));
        let mut answer = 1u32.to_le_bytes().to_vec();
        answer.extend(held.to_le_bytes());
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));
        assert_eq!(decode_answer_into_run(&answer), Ok(()));
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));
        let page = match run.output_files.pop() {
            Some(Answered::Handle(page)) => page.into_token(),
            _ => panic!("the answer holds the moved handle"),
        };
        assert!(page_may_use(page));
        assert_ne!(slot_state(held), Some(SlotState::Live));
        // The request ends; the handle is the page's now, and lives on.
        drop(request);
        std::thread::sleep(Duration::from_millis(20));
        assert_eq!(destroyed.load(Ordering::Acquire), 0);
        handles::heap().retire_owned(Token(page).slot_ref(), Owner::Page);
        wait_destroyed(&destroyed, 1);
    }

    #[test]
    fn an_attempt_that_ends_retires_its_handles() {
        let file = Entry::temporary("in.txt", "text/plain", b"abc").expect("temporary file");
        let mut run = JobRun::for_request(7);
        let tokens = run.mint_files(&[file.clone(), file]).expect("room");
        let builder = run.mint(Resource::Empty).expect("room");
        for &token in tokens.iter().chain([&builder]) {
            assert_eq!(slot_state(token), Some(SlotState::Live));
        }
        drop(run);
        for &token in tokens.iter().chain([&builder]) {
            assert_ne!(slot_state(token), Some(SlotState::Live));
        }
    }

    #[test]
    fn an_attempt_is_refused_inputs_past_its_cap_and_mints_none() {
        let file = Entry::temporary("in.txt", "text/plain", b"abc").expect("temporary file");
        let mut run = JobRun::for_request(8);
        let files = vec![file; MAX_JOB_FILES as usize + 1];
        assert_eq!(run.mint_files(&files), Err(RESOURCE_LIMIT));
        assert!(run.ledger.entries().is_empty());
        assert!(run.handles.is_empty());
    }

    #[test]
    fn builders_never_hold_more_than_their_bound() {
        let _task = crate::context::stand_in(Context::Task);
        // A starting range past the bound is refused before any read, and
        // the handle stays unopened; one at the bound opens.
        let past = vec![1u8; MAX_BUILDER_BYTES + 1];
        let source = hold(Resource::File(
            Entry::temporary("big.bin", "application/octet-stream", &past).expect("temporary file"),
        ));
        drop(past);
        let refused = minted();
        let past_bound = MAX_BUILDER_BYTES as u64 + 1;
        let answer = roc_task_open(
            refused,
            RocList::EMPTY,
            RocList::EMPTY,
            source,
            0,
            past_bound,
        );
        assert_eq!(
            answer.bytes(),
            Refusal::TooLarge {
                size: 0,
                adding: past_bound
            }
            .encode()
        );
        // SAFETY: The host owns the only reference to the list it made.
        unsafe { answer.release_bytes() };
        WORKER.with(|worker| {
            assert!(matches!(
                worker.borrow().handles.get(&refused),
                Some(Resource::Empty)
            ));
        });
        let opened = minted();
        let at_bound = MAX_BUILDER_BYTES as u64;
        let answer = roc_task_open(opened, RocList::EMPTY, RocList::EMPTY, source, 1, at_bound);
        assert!(answer.bytes().is_empty());
        assert_eq!(
            append(opened, &[0]),
            Err(Refusal::TooLarge {
                size: at_bound,
                adding: 1
            })
        );
        // A whole file past the bound is too large to append, before any read.
        let fresh = builder(b"ab");
        assert_eq!(
            append_file(fresh, source, 0, past_bound),
            Err(Refusal::TooLarge {
                size: 2,
                adding: past_bound
            })
        );

        // Appends grow capacity geometrically but never past the bound.
        let growing = builder(b"");
        let chunk = vec![7u8; 5 << 20];
        while append(growing, &chunk).is_ok() {}
        assert_eq!(append(growing, &[0; 4 << 20]), Ok(()));
        assert_eq!(
            append(growing, &[0]),
            Err(Refusal::TooLarge {
                size: MAX_BUILDER_BYTES as u64,
                adding: 1
            })
        );
        WORKER.with(|worker| match worker.borrow().handles.get(&growing) {
            Some(Resource::Builder { data, .. }) => {
                assert_eq!(data.len(), MAX_BUILDER_BYTES);
                assert!(data.capacity() <= MAX_BUILDER_BYTES);
            }
            _ => panic!("the builder is gone"),
        });
        WORKER.with(|worker| worker.borrow_mut().clear());
    }

    /// The token of a handle from `mint!`. The test holds its box, as Roc
    /// does while it can still name the handle; the thread's job state
    /// retires it.
    fn minted() -> u64 {
        let _task = crate::context::stand_in(Context::Task);
        let token = roc_task_mint();
        // SAFETY: A fresh handle box holding its token.
        unsafe { token.cast::<u64>().read() }
    }

    fn builder(data: &[u8]) -> u64 {
        hold(Resource::Builder {
            name: "out.txt".into(),
            mime: "text/plain".into(),
            data: BuilderStorage::Heap(data.to_vec()),
        })
    }

    #[test]
    fn refusals_carry_their_payloads() {
        let mut too_large = vec![TOO_LARGE];
        too_large.extend((MAX_BUILDER_BYTES as u64).to_le_bytes());
        too_large.extend(5u64.to_le_bytes());
        too_large.extend(9u64.to_le_bytes());
        assert_eq!(Refusal::TooLarge { size: 5, adding: 9 }.encode(), too_large);
        let mut handles = vec![TOO_MANY_HANDLES];
        handles.extend(u64::from(MAX_JOB_FILES).to_le_bytes());
        assert_eq!(Refusal::TooManyHandles.encode(), handles);
        assert_eq!(Refusal::Unreadable.encode(), [UNREADABLE]);
        assert_eq!(Refusal::Finished.encode(), [FINISHED]);
        assert!(answer(Ok(())).bytes().is_empty());

        let classified = |error: io::Error| match Refusal::unwritable(&error) {
            Refusal::Unwritable { problem, code } => (problem, code),
            other => panic!("not an unwritable refusal: {other:?}"),
        };
        let os = |code: u32| io::Error::from_raw_os_error(code as i32);
        assert_eq!(
            classified(os(ERROR_DISK_FULL)),
            (DISK_FULL, ERROR_DISK_FULL)
        );
        assert_eq!(
            classified(os(ERROR_HANDLE_DISK_FULL)),
            (DISK_FULL, ERROR_HANDLE_DISK_FULL)
        );
        assert_eq!(
            classified(io::ErrorKind::StorageFull.into()),
            (DISK_FULL, 0)
        );
        assert_eq!(
            classified(os(ERROR_ACCESS_DENIED)),
            (ACCESS_DENIED, ERROR_ACCESS_DENIED)
        );
        assert_eq!(classified(os(21)), (OTHER_PROBLEM, 21));
        assert_eq!(
            Refusal::Unwritable {
                problem: DISK_FULL,
                code: 112
            }
            .encode(),
            [UNWRITABLE, DISK_FULL, 112, 0, 0, 0]
        );
    }

    #[test]
    fn builder_effects_say_why_they_did_nothing() {
        let name = || String::from("out.txt");
        let source = hold(Resource::File(
            Entry::temporary("in.txt", "text/plain", b"abc").expect("temporary file"),
        ));

        // At the job's cap `mint!` answers a handle that names nothing, so
        // `open!` of it says the job holds too many.
        let crowded: Vec<u64> = (0..MAX_JOB_FILES).map(|_| minted()).collect();
        assert!(crowded.iter().all(|&token| token != 0));
        let unminted = minted();
        assert_eq!(unminted, 0);
        assert!(WORKER.with(|worker| !worker.borrow().handles.contains_key(&unminted)));
        assert_eq!(
            open(unminted, name(), String::new(), 0, 0, 0),
            Err(Refusal::TooManyHandles)
        );
        WORKER.with(|worker| {
            let mut run = worker.borrow_mut();
            for token in crowded {
                run.handles.remove(&token);
            }
            run.ledger.retire_all();
        });

        let fresh = hold(Resource::Empty);
        assert_eq!(
            open(fresh, name(), String::new(), files::next_token(), 0, 1),
            Err(Refusal::StaleSource)
        );
        assert_eq!(
            open(fresh, name(), String::new(), source, 2, 2),
            Err(Refusal::OutsideSource)
        );
        assert_eq!(open(fresh, name(), String::new(), source, 1, 2), Ok(()));
        assert_eq!(
            open(fresh, name(), String::new(), 0, 0, 0),
            Err(Refusal::NotFresh)
        );
        assert_eq!(
            open(source, name(), String::new(), 0, 0, 0),
            Err(Refusal::NotFresh)
        );

        // Finishing turns the builder's own handle into its file, after
        // which the builder takes nothing more.
        assert_eq!(append(fresh, b"!"), Ok(()));
        assert_eq!(finish(fresh), Ok(()));
        let finished = entry(fresh).expect("the finished file");
        assert_eq!(finished.read_range(0, 3).expect("its bytes"), b"bc!");
        assert_eq!(append(fresh, b"?"), Err(Refusal::Finished));
        assert_eq!(append_file(fresh, source, 0, 1), Err(Refusal::Finished));
        assert_eq!(finish(fresh), Err(Refusal::Finished));

        // A token from an earlier job names nothing in this one.
        let stale = files::next_token();
        assert_eq!(append(stale, b"?"), Err(Refusal::StaleBuilder));
        assert_eq!(finish(stale), Err(Refusal::StaleBuilder));
        assert_eq!(
            append_file(builder(b""), stale, 0, 0),
            Err(Refusal::StaleSource)
        );
        WORKER.with(|worker| worker.borrow_mut().clear());
    }

    #[test]
    fn a_source_that_shrank_is_unreadable() {
        let path = std::env::temp_dir().join(format!(
            "roc-builder-source-{}-{}.txt",
            std::process::id(),
            files::next_token()
        ));
        std::fs::write(&path, b"0123456789").unwrap();
        let shrunk = Entry::open_picked(&path).expect("the source");
        std::fs::write(&path, b"01").unwrap();
        let source = hold(Resource::File(shrunk));

        let fresh = hold(Resource::Empty);
        assert_eq!(
            open(fresh, "out.txt".into(), String::new(), source, 0, 8),
            Err(Refusal::Unreadable)
        );
        let open_builder = builder(b"ab");
        assert_eq!(
            append_file(open_builder, source, 4, 4),
            Err(Refusal::Unreadable)
        );
        // Nothing of the failed read stays in the builder.
        assert_eq!(finish(open_builder), Ok(()));
        let finished = entry(open_builder).expect("the finished file");
        assert_eq!(finished.read_range(0, 2).expect("its bytes"), b"ab");
        assert_eq!(finished.read_range(0, 3).ok(), None);
        WORKER.with(|worker| worker.borrow_mut().clear());
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn builder_open_bounds_name_and_mime_lengths() {
        let fresh = hold(Resource::Empty);
        let long_name = "a".repeat(MAX_BUILDER_NAME_BYTES + 1);
        assert_eq!(
            open(fresh, long_name, String::new(), 0, 0, 0),
            Err(Refusal::TooLarge {
                size: 0,
                adding: (MAX_BUILDER_NAME_BYTES + 1) as u64,
            })
        );
        let long_mime = "x".repeat(MAX_BUILDER_MIME_BYTES + 1);
        assert_eq!(
            open(fresh, "ok.txt".into(), long_mime, 0, 0, 0),
            Err(Refusal::TooLarge {
                size: 0,
                adding: (MAX_BUILDER_MIME_BYTES + 1) as u64,
            })
        );
        // Exact bounds are accepted.
        let max_name = "a".repeat(MAX_BUILDER_NAME_BYTES);
        let max_mime = "b".repeat(MAX_BUILDER_MIME_BYTES);
        assert_eq!(open(fresh, max_name, max_mime, 0, 0, 0), Ok(()));
        WORKER.with(|worker| worker.borrow_mut().clear());
    }

    #[test]
    fn order_read_parses_and_validates_memory_declarations() {
        fn build_wire(expect: Option<u32>, limit: Option<u32>) -> Vec<u8> {
            let mut out = Vec::new();
            let task = b"demo/task";
            out.extend((task.len() as u32).to_le_bytes());
            out.extend(task);
            out.extend(2u32.to_le_bytes());
            out.extend(b"hi");
            out.extend(0u32.to_le_bytes()); // 0 files
            out.extend(1000u32.to_le_bytes()); // timeout
            out.push(1); // cancel Stop
            out.push(0); // no prep
            if let (Some(e), Some(l)) = (expect, limit) {
                out.extend(e.to_le_bytes());
                out.extend(l.to_le_bytes());
            }
            out
        }

        // Omitted trailing fields default to (0, 0).
        let legacy = build_wire(None, None);
        let req = JobRequest::read(&[], &mut Reader::new(&legacy))
            .expect("legacy wire")
            .expect("no fault");
        assert_eq!(req.memory_expect_mib, 0);
        assert_eq!(req.memory_limit_mib, 0);
        assert_eq!(req.memory_expect_bytes(), None);
        assert_eq!(req.memory_limit_bytes(), None);

        // Valid expect + limit.
        let valid = build_wire(Some(16), Some(64));
        let req = JobRequest::read(&[], &mut Reader::new(&valid))
            .expect("valid wire")
            .expect("no fault");
        assert_eq!(req.memory_expect_mib, 16);
        assert_eq!(req.memory_limit_mib, 64);
        assert_eq!(req.memory_expect_bytes(), Some(16 << 20));
        assert_eq!(req.memory_limit_bytes(), Some(64 << 20));

        // Auto expect + explicit limit, or explicit expect + Unlimited limit.
        assert!(JobRequest::read(&[], &mut Reader::new(&build_wire(Some(0), Some(32)))).is_ok());
        assert!(JobRequest::read(&[], &mut Reader::new(&build_wire(Some(32), Some(0)))).is_ok());

        // Invalid: limit < expect when both nonzero.
        assert!(JobRequest::read(&[], &mut Reader::new(&build_wire(Some(64), Some(32)))).is_err());
        // Invalid: above 1 TiB.
        assert!(
            JobRequest::read(
                &[],
                &mut Reader::new(&build_wire(Some(MAX_MEMORY_MIB + 1), Some(0)))
            )
            .is_err()
        );
        assert!(
            JobRequest::read(
                &[],
                &mut Reader::new(&build_wire(Some(0), Some(MAX_MEMORY_MIB + 1)))
            )
            .is_err()
        );
    }

    struct FnBody<F: FnMut() + Send>(F);
    impl<F: FnMut() + Send> JobBody for FnBody<F> {
        fn execute(&mut self) {
            (self.0)();
        }
    }

    fn worker_test_pool() -> (Arc<Region>, WorkerPool) {
        let region = Region::with_size(128 << 20, false).expect("worker test region");
        let pool = WorkerPool::new(WorkerPoolConfig {
            worker_count: 1,
            region: Some(Arc::clone(&region)),
            spec_mode: false,
            spec_yield_every_tail: false,
            forced_tier: Some(PreemptTier::Tier1ApcContext),
            slice_ms: 10,
        });
        (region, pool)
    }

    #[test]
    fn worker_crash_returns_lost_app_crash_and_keeps_thread_healthy() {
        let (region, pool) = worker_test_pool();
        let baseline_free = region.stats().free_segments;

        // Trigger real `roc_crashed` inside a worker job fiber!
        let crashing = pool.submit(
            JobRun::new(),
            FnBody(|| {
                preempt::enter_roc();
                // Allocate some arena memory before crashing to verify wholesale release.
                // SAFETY: Calling exported `roc_alloc` and `roc_crashed` from a Worker fiber;
                // `roc_crashed` must abandon this fiber cleanly instead of exiting the process!
                unsafe {
                    let _ptr = crate::roc_platform_abi::roc_alloc(8192, 8);
                    let msg = b"boom inside worker";
                    crate::roc_platform_abi::roc_crashed(msg.as_ptr(), msg.len());
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let stats = crashing
            .wait_timeout(Duration::from_secs(2))
            .expect("crashing job hung");
        assert_eq!(stats.outcome, Some(JobOutcome::LostCrash));
        assert!(
            stats
                .crash_message
                .as_deref()
                .is_some_and(|m| m.contains("boom inside worker")),
            "expected crash message in stats, got {:?}",
            stats.crash_message
        );
        assert!(stats.released_usable >= 8192);

        // Next job on the exact same worker thread completes cleanly!
        let ok_flag = Arc::new(AtomicBool::new(false));
        let ok_t = Arc::clone(&ok_flag);
        let healthy = pool.submit(
            JobRun::new(),
            FnBody(move || {
                preempt::gate_reserve(reserve_bytes_for_list(64));
                let payload = RocList::try_owned_worker_payload("task", b"hello")
                    .expect("allocate payload in arena");
                assert_eq!(payload.bytes(), b"\x04\x00\x00\x00taskhello");
                // SAFETY: We hold the sole reference to this arena list.
                unsafe { payload.release_bytes() };
                ok_t.store(true, Ordering::Release);
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let h_stats = healthy
            .wait_timeout(Duration::from_secs(2))
            .expect("healthy job hung");
        assert_eq!(h_stats.outcome, Some(JobOutcome::Ok));
        assert!(ok_flag.load(Ordering::Acquire));

        drop(pool);
        let _ = region.drain_segment_cache();
        assert_eq!(region.stats().free_segments, baseline_free);
    }

    #[test]
    fn exceeding_memory_limit_returns_lost_oom_and_returns_arena_committed_to_zero() {
        let (region, pool) = worker_test_pool();
        let baseline_free = region.stats().free_segments;
        let limit = 256 << 10; // 256 KiB hard limit

        let oom_job = pool.submit(
            JobRun::new(),
            FnBody(|| {
                preempt::enter_roc();
                // Keep allocating 32 KiB chunks until `roc_alloc` hits the 256 KiB limit!
                for _ in 0..32 {
                    // SAFETY: Calling `roc_alloc` from a worker fiber; OOM abandons cleanly.
                    unsafe {
                        let p = crate::roc_platform_abi::roc_alloc(32 << 10, 8);
                        p.as_ptr().cast::<u8>().write_bytes(0xCC, 32 << 10);
                    }
                }
            }),
            Some(limit),
            Arc::new(BudgetGate::with_quantum(Some(limit), 64 << 10)),
        );
        let stats = oom_job
            .wait_timeout(Duration::from_secs(2))
            .expect("OOM job hung");
        assert_eq!(stats.outcome, Some(JobOutcome::LostMemory));
        assert!(stats.arena_peak_committed <= limit);
        assert!(stats.released_usable > 0);

        drop(pool);
        let _ = region.drain_segment_cache();
        assert_eq!(
            region.stats().free_segments,
            baseline_free,
            "committed segments did not return to 0 after OOM"
        );
    }

    #[test]
    fn chunked_roc_task_finish_cancelled_mid_write_returns_fast_and_deletes_temp_file() {
        let (region, pool) = worker_test_pool();
        let baseline_free = region.stats().free_segments;

        let finishing = Arc::new(AtomicBool::new(false));
        let finishing_t = Arc::clone(&finishing);
        let temp_watch: Arc<Mutex<Option<std::sync::Weak<Mutex<std::fs::File>>>>> =
            Arc::new(Mutex::new(None));
        let watch_t = Arc::clone(&temp_watch);

        // Build a 64 MiB ArenaBuilder inside a real worker job, then call `roc_task_finish`!
        let handle = pool.submit(
            JobRun::new(),
            FnBody(move || {
                // Prepare the 64 MiB ArenaBuilder while depth == 1 (host setup), then enter Roc.
                let boxed = roc_task_mint();
                // SAFETY: Valid minted handle box.
                let token = unsafe { boxed.cast::<u64>().read() };
                let open_ans = roc_task_open(token, RocList::EMPTY, RocList::EMPTY, 0, 0, 0);
                assert!(open_ans.bytes().is_empty());

                // Append 64 MiB in 4 MiB chunks into the ArenaBuilder.
                {
                    let chunk = vec![0x5Au8; 4 << 20];
                    for _ in 0..16 {
                        preempt::gate_reserve(reserve_bytes_for_list(chunk.len()));
                        let list = RocList::try_owned_bytes(&chunk).expect("arena chunk");
                        let ans = roc_task_append(token, list);
                        assert!(ans.bytes().is_empty());
                    }
                }

                // Signal test driver right before starting the 64 MiB chunked finish!
                preempt::enter_roc();
                finishing_t.store(true, Ordering::Release);
                let _ = roc_task_finish(token);
                // If it somehow finished before cancel, capture the finished file watch.
                if let Some(e) = entry(token) {
                    *watch_t.lock().unwrap() = e.file_watch();
                }
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );

        let wait_deadline = Instant::now() + Duration::from_secs(10);
        while !finishing.load(Ordering::Acquire) && Instant::now() < wait_deadline {
            std::thread::yield_now();
        }
        assert!(finishing.load(Ordering::Acquire));

        let t0 = Instant::now();
        assert!(handle.cancel());
        let stats = handle
            .wait_timeout(Duration::from_secs(5))
            .expect("cancelled finish hung");
        let elapsed = t0.elapsed();

        assert!(
            matches!(stats.outcome, Some(JobOutcome::Cancelled | JobOutcome::Ok)),
            "unexpected outcome {:?}",
            stats.outcome
        );
        // Chunked finish must respond to cancellation promptly (< 50 ms even under load).
        assert!(
            elapsed < Duration::from_millis(50),
            "cancelled finish took {elapsed:?}"
        );
        // Any temp file created by the job is closed (and deleted by DELETE_ON_CLOSE) on exit!
        if let Some(weak) = temp_watch.lock().unwrap().take() {
            assert!(
                weak.upgrade().is_none(),
                "temporary file leaked after job ended"
            );
        }

        drop(pool);
        let _ = region.drain_segment_cache();
        assert_eq!(region.stats().free_segments, baseline_free);
    }

    #[test]
    fn arena_builder_full_lifecycle_inside_worker_fiber() {
        let (region, pool) = worker_test_pool();
        let baseline_free = region.stats().free_segments;
        let source_entry = Entry::temporary("src.bin", "application/octet-stream", b"hello-world")
            .expect("temp source");

        let verified = Arc::new(AtomicBool::new(false));
        let verified_t = Arc::clone(&verified);
        let src_clone = source_entry.clone();

        let handle = pool.submit(
            JobRun::new(),
            FnBody(move || {
                // Seed a source file handle inside the job's JobRun.
                let src_tok = files::next_token();
                with_job_run(|run| {
                    run.handles
                        .insert(src_tok, Resource::File(src_clone.clone()));
                });

                preempt::enter_roc();
                assert_eq!(roc_task_size(src_tok), 11);

                let slice = roc_task_read(src_tok, 6, 5);
                assert_eq!(slice.bytes(), b"world");
                // SAFETY: Sole reference in worker arena.
                unsafe { slice.release_bytes() };

                let boxed = roc_task_mint();
                // SAFETY: Minted box in worker arena.
                let b_tok = unsafe { boxed.cast::<u64>().read() };

                let name = RocList::owned_bytes(b"out.txt");
                let mime = RocList::owned_bytes(b"text/plain");
                assert!(
                    roc_task_open(b_tok, name, mime, src_tok, 0, 5)
                        .bytes()
                        .is_empty()
                );
                assert!(
                    roc_task_append(b_tok, RocList::owned_bytes(b":"))
                        .bytes()
                        .is_empty()
                );
                assert!(
                    roc_task_append_file(b_tok, src_tok, 6, 5)
                        .bytes()
                        .is_empty()
                );
                assert!(roc_task_finish(b_tok).bytes().is_empty());

                // Finished builder became a readable file handle of size 11!
                assert_eq!(roc_task_size(b_tok), 11);
                let out = roc_task_read(b_tok, 0, 11);
                assert_eq!(out.bytes(), b"hello:world");
                // SAFETY: Sole reference in worker arena.
                unsafe { out.release_bytes() };
                verified_t.store(true, Ordering::Release);
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );

        let stats = handle.wait_timeout(Duration::from_secs(5)).expect("job");
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        assert!(verified.load(Ordering::Acquire));

        drop(source_entry);
        drop(pool);
        let _ = region.drain_segment_cache();
        assert_eq!(region.stats().free_segments, baseline_free);
    }

    /// What each effect class answers from `context`: the job file effects
    /// (a builder answers its code; `size` answers 0) and a registration.
    fn answers_in(context: Context) {
        use crate::grants::{WRONG_CONTEXT, register};
        use host_policy::grants::Feature;
        assert_eq!(crate::context::current(), context);
        let job_file = Effect::JobFile.permits(context);
        let refused = [WrongContext::CODE];
        for answer in [
            roc_task_finish(u64::MAX),
            roc_task_append(u64::MAX, RocList::EMPTY),
            roc_task_append_file(u64::MAX, u64::MAX, 0, 0),
            roc_task_open(u64::MAX, RocList::EMPTY, RocList::EMPTY, 0, 0, 0),
        ] {
            assert_eq!(answer.bytes() == refused, !job_file, "{context:?}");
            // SAFETY: Each answer is a fresh list only this test holds.
            unsafe { answer.release_bytes() };
        }
        // A job's clocks and random bytes: a task only (N5).
        super::super::job_input::tests::answers_in(context);
        // Sleeping: a task only. A task's sleep is the waiting tests'.
        if !Effect::Wait.permits(context) {
            super::super::waits::tests::refused_in(context);
        }
        let mut installed = false;
        let code = register(Feature::Taskbar, || installed = true);
        if Effect::Registration.permits(context) {
            assert_ne!(code, WRONG_CONTEXT);
        } else {
            assert_eq!(code, WRONG_CONTEXT);
            assert!(!installed);
        }
    }

    #[test]
    fn the_startup_pass_may_register_but_not_call_job_file_effects() {
        crate::grants::run_pass(|| {
            answers_in(Context::Startup);
            Vec::from([0])
        })
        .unwrap();
    }

    #[test]
    fn a_page_turn_may_call_neither_registrations_nor_job_file_effects() {
        std::thread::spawn(|| {
            crate::abi::register_thread_role(crate::abi::ThreadRole::Engine);
            answers_in(Context::PageTurn);
        })
        .join()
        .unwrap();
    }

    #[test]
    fn a_host_thread_that_runs_no_app_code_may_call_neither() {
        std::thread::spawn(|| answers_in(Context::Elsewhere))
            .join()
            .unwrap();
    }

    /// Run `check` in a real worker job, after the job says it runs
    /// `context`.
    fn in_job(context: Context, check: fn(Context)) {
        let (_region, pool) = worker_test_pool();
        let done = Arc::new(AtomicBool::new(false));
        let done_in_job = Arc::clone(&done);
        let handle = pool.submit(
            JobRun::new(),
            FnBody(move || {
                assert_eq!(preempt::active_job_context(), Some(Context::Task));
                preempt::set_active_job_context(context);
                check(context);
                done_in_job.store(true, Ordering::Release);
            }),
            None,
            Arc::new(BudgetGate::new(None)),
        );
        let stats = handle.wait_timeout(Duration::from_secs(5)).expect("job");
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        assert!(done.load(Ordering::Acquire));
    }

    #[test]
    fn a_worker_preparation_may_call_job_file_effects_but_not_register() {
        in_job(Context::Preparation, answers_in);
    }

    #[test]
    fn a_worker_task_may_call_job_file_effects_but_not_register() {
        in_job(Context::Task, answers_in);
    }

    /// A gate that grants every request and resumes a woken job at once,
    /// as the coordinator does for a job that waited in its slot.
    struct ResumeGate {
        pool: OnceLock<std::sync::Weak<WorkerPool>>,
    }

    impl preempt::GateHook for ResumeGate {
        fn request(&self, _job_id: u64, bytes: usize) -> preempt::GateDecision {
            preempt::GateDecision::Granted(bytes.max(arena::CREDIT_QUANTUM))
        }

        fn woken(&self, job_id: u64) {
            if let Some(pool) = self.pool.get().and_then(std::sync::Weak::upgrade) {
                let _ = pool.resume_waiting(job_id);
            }
        }
    }

    fn resuming_pool() -> (Arc<Region>, Arc<WorkerPool>, Arc<ResumeGate>) {
        let (region, pool) = worker_test_pool();
        let pool = Arc::new(pool);
        let gate = Arc::new(ResumeGate {
            pool: OnceLock::new(),
        });
        let _ = gate.pool.set(Arc::downgrade(&pool));
        (region, pool, gate)
    }

    /// The token in a handle box.
    fn token_of(boxed: RocBox) -> u64 {
        // SAFETY: A live handle box holding its token.
        unsafe { boxed.cast::<u64>().read() }
    }

    fn wait_until(what: &str, done: impl Fn() -> bool) {
        let deadline = Instant::now() + Duration::from_secs(10);
        while !done() {
            assert!(Instant::now() < deadline, "timed out waiting: {what}");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    /// H7: a job at its cap with a retirement on its way to the reaper
    /// waits for the reaper to free the slot, and its open then succeeds.
    #[test]
    fn at_a_cap_with_retirements_pending_an_open_waits_and_then_succeeds() {
        let (_region, pool, gate) = resuming_pool();
        // Hold the reaper in a probe's destructor, so the slot the job
        // retires stays on the retire stack until the test lets it go.
        let hold = Arc::new(handles::probe::Hold::default());
        let held = hold.gate.lock().unwrap();
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let blocker = handles::probe::TABLE
            .mint(
                Owner::Page,
                handles::probe::Probe {
                    destroyed: destroyed.clone(),
                    linger: Duration::ZERO,
                    hold: Some(Arc::clone(&hold)),
                },
            )
            .ok()
            .expect("room for a probe");
        handles::heap().retire_owned(blocker.slot_ref(), Owner::Page);
        wait_until("the reaper holds", || hold.started.load(Ordering::Acquire));

        let at_cap = Arc::new(AtomicBool::new(false));
        let opened = Arc::new(Mutex::new(None::<u64>));
        let (at_cap_job, opened_job) = (Arc::clone(&at_cap), Arc::clone(&opened));
        let job = pool.submit(
            JobRun::for_request(70),
            FnBody(move || {
                preempt::enter_roc();
                let boxes: Vec<RocBox> = (0..MAX_JOB_FILES).map(|_| roc_task_mint()).collect();
                assert!(boxes.iter().all(|&b| token_of(b) != 0), "under the cap");
                // Roc drops one handle: the next open publishes it, and the
                // job is at its cap with its own retirement pending.
                // SAFETY: The box holds one reference, which Roc drops.
                unsafe { free_box(boxes[0]) };
                at_cap_job.store(true, Ordering::Release);
                let again = token_of(roc_task_mint());
                *opened_job.lock().unwrap() = Some(again);
            }),
            None,
            gate,
        );
        wait_until("the job waits at its cap", || {
            at_cap.load(Ordering::Acquire)
                && pool.job_phase(job.id()) == Some(preempt::JobPhase::Waiting)
        });
        assert!(waits::cap_waiting(files::KIND) >= 1);
        assert_eq!(*opened.lock().unwrap(), None, "the open waited");
        drop(held);
        let stats = job
            .wait_timeout(Duration::from_secs(10))
            .expect("the job ends");
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        let token = opened.lock().unwrap().expect("the job opened again");
        assert_ne!(token, 0, "the open after the wait succeeds");
        wait_until("the blocker is destroyed", || {
            destroyed.load(Ordering::Acquire) == 1
        });
    }

    /// H checklist 578: 10,000 open-and-drop cycles in one job, through the
    /// real reaper, never find the job at its cap with nothing to wait for:
    /// every open succeeds (waiting for the reaper when it lags, H7), and
    /// the attempt's ledger stays short.
    #[test]
    fn ten_thousand_open_and_drop_cycles_in_one_job_stay_under_the_cap() {
        let (_region, pool, gate) = resuming_pool();
        let longest = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let longest_job = Arc::clone(&longest);
        let job = pool.submit(
            JobRun::for_request(71),
            FnBody(move || {
                preempt::enter_roc();
                for cycle in 0..10_000 {
                    let boxed = roc_task_mint();
                    assert_ne!(token_of(boxed), 0, "open {cycle} found the job at its cap");
                    // SAFETY: Roc drops the box's one reference.
                    unsafe { free_box(boxed) };
                    let entries = with_job_run(|run| run.ledger.entries().len());
                    longest_job.fetch_max(entries, Ordering::Relaxed);
                }
            }),
            None,
            gate,
        );
        let stats = job
            .wait_timeout(Duration::from_secs(60))
            .expect("the job ends");
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        assert!(
            longest.load(Ordering::Relaxed) <= 2 * MAX_JOB_FILES as usize,
            "the ledger grew to {}",
            longest.load(Ordering::Relaxed)
        );
    }

    /// How a job is holding its handles when it is stopped.
    #[derive(Clone, Copy, Debug)]
    enum Holding {
        /// Computing: the stop lands at its next host-call tail.
        Running,
        /// Parked on the wait primitive.
        Waiting,
    }

    /// H checklist 579: abandon (a cancel), evict and timeout of a job that
    /// holds handles, while it runs and while it waits, through the pool's
    /// own stop and reaper: every handle it held is destroyed or freed.
    #[test]
    fn abandon_evict_and_timeout_while_holding_leave_nothing_live() {
        let (_region, pool, gate) = resuming_pool();
        let causes = [
            (StopCause::Cancelled, JobOutcome::Cancelled),
            (StopCause::Evicted, JobOutcome::Evicted),
            (StopCause::TimedOut, JobOutcome::Timeout),
        ];
        for (cause, outcome) in causes {
            for holding in [Holding::Running, Holding::Waiting] {
                let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
                let held = Arc::new(Mutex::new(Vec::<u64>::new()));
                let (destroyed_job, held_job) = (Arc::clone(&destroyed), Arc::clone(&held));
                let job = pool.submit(
                    JobRun::for_request(72),
                    FnBody(move || {
                        preempt::enter_roc();
                        let probes = preempt::host_call(|| {
                            with_job_run(|run| {
                                (0..3)
                                    .map(|_| {
                                        let token = handles::probe::TABLE
                                            .mint(
                                                run.owner,
                                                handles::probe::Probe {
                                                    destroyed: Arc::clone(&destroyed_job),
                                                    linger: Duration::ZERO,
                                                    hold: None,
                                                },
                                            )
                                            .ok()
                                            .expect("room for a probe");
                                        run.ledger.minted(token.slot_ref());
                                        token.0
                                    })
                                    .collect::<Vec<u64>>()
                            })
                        });
                        let files = [roc_task_mint(), roc_task_mint()].map(token_of);
                        held_job
                            .lock()
                            .unwrap()
                            .extend(probes.into_iter().chain(files));
                        match holding {
                            Holding::Running => loop {
                                preempt::host_call(std::hint::spin_loop);
                            },
                            Holding::Waiting => {
                                let far = Instant::now() + Duration::from_secs(60);
                                let _ = preempt::host_call(|| waits::sleep_until(far));
                                unreachable!("a stopped job resumed");
                            }
                        }
                    }),
                    None,
                    gate.clone(),
                );
                let phase = match holding {
                    Holding::Running => preempt::JobPhase::Running,
                    Holding::Waiting => preempt::JobPhase::Waiting,
                };
                wait_until("the job holds its handles", || {
                    held.lock().unwrap().len() == 5 && pool.job_phase(job.id()) == Some(phase)
                });
                assert!(pool.stop_job(job.id(), cause), "{cause:?} {holding:?}");
                let stats = job
                    .wait_timeout(Duration::from_secs(10))
                    .expect("the stopped job ends");
                assert_eq!(stats.outcome, Some(outcome), "{holding:?}");
                wait_until("every handle it held is gone", || {
                    destroyed.load(Ordering::Acquire) == 3
                        && held
                            .lock()
                            .unwrap()
                            .iter()
                            .all(|&token| slot_state(token).is_none())
                });
            }
        }
    }

    /// H checklist 581, on a job fiber: a destructor that blocks never
    /// delays `roc_dealloc` of its box, nor the effect that publishes the
    /// drop. (`handles::tests` times the engine thread's side.)
    #[test]
    fn a_blocking_destructor_never_delays_roc_dealloc_on_a_job_fiber() {
        let (_region, pool, gate) = resuming_pool();
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let took = Arc::new(Mutex::new(None::<(Duration, Duration)>));
        let (destroyed_job, took_job) = (Arc::clone(&destroyed), Arc::clone(&took));
        let job = pool.submit(
            JobRun::for_request(73),
            FnBody(move || {
                preempt::enter_roc();
                let token = preempt::host_call(|| {
                    with_job_run(|run| {
                        let token = handles::probe::TABLE
                            .mint(
                                run.owner,
                                handles::probe::Probe {
                                    destroyed: Arc::clone(&destroyed_job),
                                    linger: Duration::from_millis(300),
                                    hold: None,
                                },
                            )
                            .ok()
                            .expect("room for a probe");
                        run.ledger.minted(token.slot_ref());
                        token
                    })
                });
                let boxed = handles::slot_box(token);
                let started = Instant::now();
                // SAFETY: Roc frees the box at refcount zero on the job's fiber.
                unsafe { free_box(boxed) };
                let dealloc = started.elapsed();
                // The next effect publishes the drop to the reaper.
                let started = Instant::now();
                roc_task_size(0);
                let publish = started.elapsed();
                *took_job.lock().unwrap() = Some((dealloc, publish));
            }),
            None,
            gate,
        );
        let stats = job.wait_timeout(Duration::from_secs(10)).expect("job");
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        let (dealloc, publish) = took.lock().unwrap().expect("timed");
        assert!(
            dealloc < Duration::from_millis(50),
            "roc_dealloc took {dealloc:?}"
        );
        assert!(
            publish < Duration::from_millis(50),
            "the publish took {publish:?}"
        );
        wait_until("the reaper destroys it", || {
            destroyed.load(Ordering::Acquire) == 1
        });
    }

    /// H checklist 582: a handle sent to a job comes back in the answer as a
    /// new page handle; the page then replaces the old value in its state,
    /// which frees the old box, and the returned handle is undisturbed.
    #[test]
    fn dropping_the_old_box_after_the_answer_does_not_disturb_the_returned_handle() {
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let sent = probe(&destroyed);
        let old_box = handles::slot_box(Token(sent));
        let request = read(&[sent], &carrying(1, None)).expect("no fault");
        request.admit();
        assert!(!page_may_use(sent), "sent: dead on the page for good");

        let mut run = JobRun::for_request(74);
        let held = run.take_carried(&request.files).expect("carried")[0];
        let mut answer = 1u32.to_le_bytes().to_vec();
        answer.extend(held.to_le_bytes());
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));
        assert_eq!(decode_answer_into_run(&answer), Ok(()));
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));
        let returned = match run.output_files.pop() {
            Some(Answered::Handle(page)) => page.into_token(),
            _ => panic!("the answer holds the moved handle"),
        };
        drop(run);
        drop(request);
        assert_ne!(returned, sent, "the returned handle is a new handle");

        // The page swaps the returned value in and frees the old box, then
        // its batch ends: only the old slot is released.
        // SAFETY: The old box holds one reference, which the page drops.
        unsafe { free_box(old_box) };
        handles::publish_page();
        wait_until("the old slot is freed", || slot_state(sent).is_none());
        std::thread::sleep(Duration::from_millis(20));
        assert!(page_may_use(returned), "the returned handle still works");
        assert_eq!(destroyed.load(Ordering::Acquire), 0, "nothing destroyed");

        handles::heap().retire_owned(Token(returned).slot_ref(), Owner::Page);
        wait_destroyed(&destroyed, 1);
    }

    #[test]
    fn partial_answer_decode_failure_retires_already_moved_page_handles() {
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let sent = probe(&destroyed);
        let request = read(&[sent], &carrying(1, None)).expect("no fault");
        request.admit();

        let mut run = JobRun::for_request(75);
        let held = run.take_carried(&request.files).expect("carried")[0];
        // First handle is valid and moves to Owner::Page; second is a bogus token
        // so decoding fails with CONTRACT. The first handle must be retired on drop.
        let mut answer = 2u32.to_le_bytes().to_vec();
        answer.extend(held.to_le_bytes());
        answer.extend(0u64.to_le_bytes());
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));
        assert_eq!(decode_answer_into_run(&answer), Err(CONTRACT));
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));

        assert!(run.output_files.is_empty());
        drop(run);
        drop(request);
        wait_destroyed(&destroyed, 1);
    }

    #[test]
    fn dropping_undelivered_answered_handle_retires_its_page_slot() {
        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let page_token = probe(&destroyed);
        let answered = Answered::Handle(AnsweredHandle::new(page_token));
        assert_eq!(destroyed.load(Ordering::Acquire), 0);
        drop(answered);
        wait_destroyed(&destroyed, 1);
    }

    #[test]
    fn exclusive_move_succeeds_at_global_cap_and_enforces_per_owner_cap() {
        use host_handles::slot::KindSpec;
        use host_handles::table::{KindOps, KindTable};
        use host_handles::token::Kind;
        use std::sync::LazyLock;

        static CAPPED_TABLE: LazyLock<Arc<KindTable<handles::probe::Probe>>> =
            LazyLock::new(|| {
                let table = Arc::new(KindTable::new(
                    KindSpec {
                        kind: Kind(250),
                        global_cap: 3,
                        per_owner_cap: 2,
                        sharing: Sharing::Exclusive,
                        resource_byte_cap: 0,
                    },
                    handles::memory(),
                ));
                handles::heap().register(table.clone());
                table
            });

        let destroyed = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let mint = || {
            CAPPED_TABLE
                .mint(
                    Owner::Page,
                    handles::probe::Probe {
                        destroyed: Arc::clone(&destroyed),
                        linger: Duration::ZERO,
                        hold: None,
                    },
                )
                .ok()
                .expect("room in capped table")
                .0
        };
        // Fill the kind's global_cap (3 / 3).
        let (h1, h2, h3) = (mint(), mint(), mint());
        assert_eq!(CAPPED_TABLE.counts().resources, 3);

        // Carrying 3 handles exceeds per_owner_cap (2) -> RESOURCE_LIMIT.
        assert_eq!(
            read(&[h1, h2, h3], &carrying(3, None)).err(),
            Some(RESOURCE_LIMIT)
        );

        // Carrying 2 handles at global_cap must succeed because exclusive moves
        // do not increase the global resource count.
        let request = read(&[h1, h2], &carrying(2, None))
            .expect("exclusive move at global_cap should not hit RESOURCE_LIMIT");
        request.admit();
        assert_eq!(CAPPED_TABLE.counts().resources, 3);

        let mut run = JobRun::for_request(76);
        let carried = run.take_carried(&request.files).expect("carried");
        assert_eq!(carried.len(), 2);

        // Moving them back to Owner::Page also succeeds at global_cap.
        let mut answer = 2u32.to_le_bytes().to_vec();
        answer.extend(carried[0].to_le_bytes());
        answer.extend(carried[1].to_le_bytes());
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));
        assert_eq!(decode_answer_into_run(&answer), Ok(()));
        WORKER.with(|worker| std::mem::swap(&mut *worker.borrow_mut(), &mut run));
        assert_eq!(run.output_files.len(), 2);

        // Dropping the returned Answered handles and h3 cleans up all 3 slots.
        drop(run);
        drop(request);
        handles::heap().retire_owned(Token(h3).slot_ref(), Owner::Page);
        wait_destroyed(&destroyed, 3);
    }

    #[test]
    fn wrong_context_releases_input_lists_in_open_and_append() {
        let leaked = std::thread::spawn(|| {
            let _guard = crate::context::stand_in(Context::PageTurn);
            let account = super::super::heap::Account::open().expect("a free ledger");
            let _charging = account.enter();

            let open_ans = roc_task_open(
                0,
                RocList::owned_bytes(b"report.txt"),
                RocList::owned_bytes(b"text/plain"),
                0,
                0,
                0,
            );
            assert_eq!(open_ans.bytes(), [WrongContext::CODE]);
            // SAFETY: Sole reference to the returned list.
            unsafe { open_ans.release_bytes() };

            let append_ans = roc_task_append(0, RocList::owned_bytes(b"payload bytes"));
            assert_eq!(append_ans.bytes(), [WrongContext::CODE]);
            // SAFETY: Sole reference to the returned list.
            unsafe { append_ans.release_bytes() };

            account.live()
        })
        .join()
        .unwrap();
        assert_eq!(leaked, 0, "RocList inputs leaked on WrongContext");
    }
}

/// The page's side of a job answering with an exclusive handle and a
/// later request carrying it, for tests of kinds outside this module (a
/// TCP connection moving from one job to another).
#[cfg(test)]
pub(super) mod handoff {
    use super::*;

    /// In the active job: answer with `token`, as `Worker.roc`'s encoder
    /// does. Answers the page's token for it.
    pub(in crate::effects) fn answer(token: u64) -> u64 {
        let mut answer = 1u32.to_le_bytes().to_vec();
        answer.extend(token.to_le_bytes());
        assert_eq!(decode_answer_into_run(&answer), Ok(()));
        with_job_run(|run| match run.output_files.pop() {
            Some(Answered::Handle(page)) => page.into_token(),
            _ => panic!("the answer moved the handle to the page"),
        })
    }

    /// A request carrying the page's `page` handle, admitted, and the
    /// attempt that runs it with the token it sees. Keep the request until
    /// the attempt ends.
    pub(in crate::effects) fn carry(page: u64) -> (JobRequest, JobRun, u64) {
        let mut wire = Vec::new();
        let task = b"tcp/task";
        wire.extend((task.len() as u32).to_le_bytes());
        wire.extend(task);
        wire.extend(0u32.to_le_bytes());
        wire.extend(1u32.to_le_bytes());
        wire.extend(1000u32.to_le_bytes());
        wire.push(1);
        wire.push(0);
        let request = JobRequest::read(&[page], &mut Reader::new(&wire))
            .expect("a well-formed request")
            .expect("the handle can be carried");
        request.admit();
        let mut run = JobRun::for_request(u32::MAX);
        let token = run.take_carried(&request.files).expect("carried")[0];
        (request, run, token)
    }
}
