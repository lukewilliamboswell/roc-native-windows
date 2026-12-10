//! Bind binary attribute buffers (service kind 121) to mounted `prim-layer`
//! nodes.
//!
//! # The handshake
//!
//! A buffer-consuming primitive listens for `roc-buffer-bind`. Once it is
//! mounted, `sync` sends that listener the node's wire key as a decimal
//! string, and Roc answers with service kind 121 commands that name the
//! key as their `binding`. The tree indexes the listeners, so a sync never
//! scans the tree (`Op::BridgeVisit`).
//!
//! # The command
//!
//! The body is little-endian: `u64 binding, u16 slot, u32 revision,
//! u8 encoding`, then by encoding: 0 clears the slot; 1 carries
//! `u32 byte_len` and the bytes; 2 reads `u64 start, u64 len` of the one
//! file handle the command carries; 3 names a packaged asset with
//! `u32 name_len` and a UTF-8 name under `<exe_dir>/assets/`.
//!
//! Roc's `revision` is carried but not trusted: Roc may send 0, so the
//! order in which commands arrive decides which input is newest.
//!
//! # Refusals
//!
//! Unlike the raster bridge, this bridge refuses input. A buffer over
//! `MAX_BUFFER_BYTES`, a slot past `MAX_LAYER_SLOT`, an unknown encoding,
//! an unreadable source or bytes that fail to decode publish a refusal
//! with its [`BufferErrorCode`]; the app turns it into a `buffer-error`
//! event `<slot>:<word>` on the layer. A refusal leaves the slot's last
//! valid buffer attached. The caps are checked as the command is read on
//! the window thread, and again on the worker before decoding. Only a
//! command too short to name its binding and slot fails the app.
//!
//! # The queue
//!
//! Buffers are read and decoded on one worker thread,
//! `roc-buffer-prepare`, which takes jobs oldest first:
//!
//! * Each `(binding, slot)` has at most one queued job. A newer input
//!   replaces the queued one and drops a finished result that was not yet
//!   published, so the queue is bounded by the mounted slots.
//! * The jobs one sync queues form a batch, published once the worker
//!   finished all of it, or after `PUBLISH_AFTER` with what is ready, as
//!   the raster bridge does.
//! * Decoded buffers are shared by content: identical bytes for the same
//!   kind of slot, or the same packaged asset, yield the same
//!   `Arc<PreparedBuffer>` while any layer holds it.

use crate::effects::FileSlice;
use crate::wire::{BUFFER_BIND_EVENT, Key, Reader, Tree};
use crate::work::Op;
use crate::{Event, Result};
use host_scene::geometry::MAX_BUFFER_BYTES;
use host_scene::{BufferErrorCode, MAX_LAYER_SLOT, PreparedBuffer, prepare_layer_buffer};
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::io::Read;
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex, Weak};
use std::time::{Duration, Instant};

const BIND: &str = BUFFER_BIND_EVENT;
/// The longest packaged asset name, in bytes.
const MAX_ASSET_NAME: usize = 1024;
/// How long a finished buffer waits for the rest of its batch. Tests wait
/// longer, so a loaded machine cannot split a batch they count.
#[cfg(not(test))]
const PUBLISH_AFTER: Duration = Duration::from_millis(100);
#[cfg(test)]
const PUBLISH_AFTER: Duration = Duration::from_secs(30);

/// One layer slot: the binding's wire key and the slot id.
pub(crate) type Job = (Key, u16);

/// What a published update does to its slot.
#[derive(Clone, Debug)]
pub(crate) enum Outcome {
    /// Attach this buffer.
    Attach(Arc<PreparedBuffer>),
    /// Detach the slot's buffer.
    Clear,
    /// Keep the slot's buffer and report `buffer-error`.
    Refused(BufferErrorCode),
}

/// An outcome for one layer slot.
pub(crate) type Update = (Job, Outcome);

/// Where a buffer's bytes come from.
enum Source {
    Inline(Vec<u8>),
    File(FileSlice),
    Asset { root: PathBuf, name: String },
}

enum Action {
    Clear,
    Refuse(BufferErrorCode),
    Prepare(Source),
}

/// One service kind 121 command, read and checked on the window thread.
pub(crate) struct Command {
    key: Key,
    slot: u16,
    action: Action,
}

impl Command {
    /// Read a command. A body too short to name its binding and slot is a
    /// protocol error; anything after that is refused with a code and
    /// consumes the rest of the body, so a hostile command never fails
    /// the app.
    pub(crate) fn read(handles: &[u64], reader: &mut Reader<'_>) -> Result<Self> {
        let key = usize::try_from(reader.u64()?).map_err(|_| "buffer binding id overflow")?;
        let slot = reader.u16()?;
        // Carried for Roc's bookkeeping; arrival order decides which input
        // is newest, since Roc may send 0.
        let _revision = reader.u32()?;
        let encoding = reader.u8()?;
        let action = if slot > MAX_LAYER_SLOT {
            Err(BufferErrorCode::UnknownSlot)
        } else {
            read_source(encoding, handles, reader)
        };
        let action = action.unwrap_or_else(|code| {
            // The rest of a refused body is unread input, not trailing bytes.
            let _ = reader.raw(reader.rest().len());
            Action::Refuse(code)
        });
        Ok(Self { key, slot, action })
    }
}

fn read_source(
    encoding: u8,
    handles: &[u64],
    reader: &mut Reader<'_>,
) -> std::result::Result<Action, BufferErrorCode> {
    let invalid = |_| BufferErrorCode::InvalidBytes;
    if encoding > 3 {
        return Err(BufferErrorCode::Unsupported);
    }
    if handles.len() != usize::from(encoding == 2) {
        return Err(BufferErrorCode::InvalidBytes);
    }
    match encoding {
        0 => Ok(Action::Clear),
        1 => {
            let len = reader.u32().map_err(invalid)? as usize;
            if len > MAX_BUFFER_BYTES {
                return Err(BufferErrorCode::TooLarge);
            }
            let bytes = reader.raw(len).map_err(invalid)?;
            Ok(Action::Prepare(Source::Inline(bytes.to_vec())))
        }
        2 => {
            let start = reader.u64().map_err(invalid)?;
            let len = reader.u64().map_err(invalid)?;
            if len > MAX_BUFFER_BYTES as u64 {
                return Err(BufferErrorCode::TooLarge);
            }
            let slice = crate::effects::resolve_file_slice(handles[0], start, len)
                .map_err(|_| BufferErrorCode::Unreadable)?;
            Ok(Action::Prepare(Source::File(slice)))
        }
        _ => {
            let len = reader.u32().map_err(invalid)? as usize;
            if len > MAX_ASSET_NAME {
                return Err(BufferErrorCode::InvalidBytes);
            }
            let name = std::str::from_utf8(reader.raw(len).map_err(invalid)?)
                .map_err(|_| BufferErrorCode::InvalidBytes)?;
            let root = std::env::current_exe()
                .map_err(|_| BufferErrorCode::Unreadable)?
                .with_file_name("assets");
            if asset_path(&root, name).is_none() {
                return Err(BufferErrorCode::Unreadable);
            }
            Ok(Action::Prepare(Source::Asset {
                root,
                name: name.into(),
            }))
        }
    }
}

/// The path of packaged asset `name` under `root`, or `None` when the name
/// could leave that folder: empty, absolute, drive- or stream-qualified,
/// or with a `.` or `..` component.
fn asset_path(root: &Path, name: &str) -> Option<PathBuf> {
    if name.is_empty() || name.contains([':', '\0']) {
        return None;
    }
    let relative = Path::new(name);
    relative
        .components()
        .all(|part| matches!(part, Component::Normal(_)))
        .then(|| root.join(relative))
}

/// Binds buffer-consuming nodes and prepares their buffers off the window
/// thread. See the module docs.
#[derive(Default)]
pub(crate) struct Bridge {
    bindings: BTreeSet<Key>,
    /// Each job queued and not yet published, with its revision.
    pending: BTreeMap<Job, u64>,
    /// Commands from turns since the last sync, in arrival order.
    deferred: Vec<Command>,
    /// The bridge's own arrival counter.
    revision: u64,
    /// The newest revision queued since the last poll: the end of the
    /// batch being built.
    open: Option<u64>,
    /// The end revision of each batch not yet published, oldest first.
    batches: VecDeque<u64>,
    worker: Option<Worker>,
    /// The tree's structure revision and revision at the last sync.
    synced: Option<(u64, u64)>,
    /// The buffer each slot shows, so a scene that mounts the layer later
    /// gets it too.
    attached: BTreeMap<Job, Arc<PreparedBuffer>>,
}

impl Bridge {
    /// Bind newly mounted buffer listeners and take the commands of the
    /// turns since the last sync. Only the nodes the tree changed since
    /// then are checked, so a sync with no new listener visits nothing.
    /// Clears and refusals publish at once; buffers to prepare are queued.
    pub(crate) fn sync(&mut self, tree: &Tree) -> Result<(Vec<Event>, Vec<Update>)> {
        let first = self.synced.is_none();
        let (removed, seen) = self.synced.unwrap_or((u64::MAX, 0));
        if removed != tree.removed_revision() {
            self.retain(tree);
        }
        self.synced = Some((tree.removed_revision(), tree.revision()));

        let mut events = Vec::new();
        if first || tree.revision() != seen {
            for key in self.candidates(tree, first) {
                if tree.node(key).listens(BIND)
                    && !self.bindings.contains(&key)
                    && let Some((route, listener)) = tree.mounted_event(key, BIND)
                {
                    self.bindings.insert(key);
                    events.push(Event::Turn {
                        node: route,
                        handler: listener.handler,
                        payload: key.to_string().into_bytes(),
                    });
                }
            }
        }
        let mut updates = Vec::new();
        for command in std::mem::take(&mut self.deferred) {
            if let Some(update) = self.take(tree, command)? {
                updates.push(update);
            }
        }
        Ok((events, updates))
    }

    /// Drop every binding, job and attached buffer of a removed node.
    fn retain(&mut self, tree: &Tree) {
        if let Some(worker) = &self.worker {
            worker.retain(tree);
        }
        crate::work::add(
            Op::BridgeVisit,
            (self.bindings.len() + self.pending.len() + self.attached.len()) as u64,
        );
        self.bindings.retain(|key| tree.contains(*key));
        self.pending.retain(|(key, _), _| tree.contains(*key));
        self.attached.retain(|(key, _), _| tree.contains(*key));
    }

    /// The live nodes changed since the last sync that may have gained a
    /// binding, in key order: the change set or the listener index,
    /// whichever is smaller.
    fn candidates(&self, tree: &Tree, first: bool) -> Vec<Key> {
        let changed = &tree.changes().changed;
        if !first && changed.len() <= self.bindings.len() {
            crate::work::add(Op::BridgeVisit, changed.len() as u64);
            return changed
                .iter()
                .copied()
                .filter(|&key| tree.contains(key))
                .collect();
        }
        let mut walked = 0;
        let keys = tree
            .listening(BIND)
            .inspect(|_| walked += 1)
            .filter(|key| first || changed.contains(key))
            .collect();
        crate::work::add(Op::BridgeVisit, walked);
        keys
    }

    /// Keep a turn's command for the next sync, which follows the turn at
    /// once or, for turns that share a sync, at the end of the tick.
    pub(crate) fn defer(&mut self, command: Command) {
        self.deferred.push(command);
    }

    fn take(&mut self, tree: &Tree, command: Command) -> Result<Option<Update>> {
        let Command { key, slot, action } = command;
        if !tree.contains(key) || !self.bindings.contains(&key) {
            return Ok(None);
        }
        let job = (key, slot);
        match action {
            Action::Clear => {
                self.cancel(job);
                Ok(Some((job, Outcome::Clear)))
            }
            Action::Refuse(code) => {
                // A newer input, even a refused one, replaces a queued one.
                self.cancel(job);
                Ok(Some((job, Outcome::Refused(code))))
            }
            Action::Prepare(source) => {
                self.queue(job, source)?;
                Ok(None)
            }
        }
    }

    fn cancel(&mut self, job: Job) {
        self.pending.remove(&job);
        if let Some(worker) = &self.worker {
            worker.cancel(job);
        }
    }

    fn queue(&mut self, job: Job, source: Source) -> Result<()> {
        if self.worker.is_none() {
            self.worker = Some(Worker::start()?);
        }
        self.revision = self
            .revision
            .checked_add(1)
            .ok_or("buffer revision counter exhausted")?;
        self.pending.insert(job, self.revision);
        self.worker
            .as_ref()
            .unwrap()
            .queue(job, self.revision, source);
        self.open = Some(self.revision);
        Ok(())
    }

    /// Take the outcomes of every batch the worker has finished. The jobs
    /// queued since the last poll close a batch. Each decode the worker ran
    /// counts `buffer-prepare`, and `geometry-prepare` for slot 0, here on
    /// the window thread, so the counts do not depend on its timing.
    pub(crate) fn poll(&mut self) -> Vec<Update> {
        let Some(worker) = &self.worker else {
            return Vec::new();
        };
        if let Some(end) = self.open.take() {
            self.batches.push_back(end);
        }
        let ready = worker.take(&mut self.batches);
        let mut updates = Vec::new();
        for (job, (revision, prepared)) in ready {
            if self.pending.get(&job) == Some(&revision) {
                self.pending.remove(&job);
                if prepared.decoded {
                    crate::work::count(Op::BufferPrepare);
                    if job.1 == host_scene::buffer::slot::GEOMETRY {
                        crate::work::count(Op::GeometryPrepare);
                    }
                }
                let outcome = match prepared.result {
                    Ok(buffer) => Outcome::Attach(buffer),
                    Err(code) => Outcome::Refused(code),
                };
                updates.push((job, outcome));
            }
        }
        updates
    }

    /// Note what `updates` leave attached, for layers mounted later.
    pub(crate) fn record(&mut self, updates: &[Update]) {
        for (job, outcome) in updates {
            match outcome {
                Outcome::Attach(buffer) => {
                    self.attached.insert(*job, Arc::clone(buffer));
                }
                Outcome::Clear => {
                    self.attached.remove(job);
                }
                Outcome::Refused(_) => {}
            }
        }
    }

    /// Forget a slot's buffer that its layer refused.
    pub(crate) fn forget(&mut self, job: Job) {
        self.attached.remove(&job);
    }

    /// The buffer each slot shows.
    pub(crate) fn attached(&self) -> &BTreeMap<Job, Arc<PreparedBuffer>> {
        &self.attached
    }

    /// No buffer is waiting for the worker or for publication.
    pub(crate) fn ready(&self) -> bool {
        self.pending.is_empty() && self.deferred.is_empty()
    }
}

/// A finished job: whether the worker decoded (rather than shared a cached
/// buffer), and the buffer or why it was refused.
struct Prepared {
    decoded: bool,
    result: std::result::Result<Arc<PreparedBuffer>, BufferErrorCode>,
}

#[derive(Default)]
struct Mailbox {
    closing: bool,
    /// Waiting jobs by revision, so the worker takes the oldest first.
    queued: BTreeMap<u64, (Job, Source)>,
    /// The revision of each waiting job. A job waits at most once.
    index: BTreeMap<Job, u64>,
    /// The revision the worker is preparing.
    running: Option<u64>,
    completed: BTreeMap<Job, (u64, Prepared)>,
    /// When the oldest unpublished result arrived.
    since: Option<Instant>,
}

impl Mailbox {
    /// Remove `job` from the queue and from the unpublished results.
    fn forget(&mut self, job: Job) {
        if let Some(revision) = self.index.remove(&job) {
            self.queued.remove(&revision);
        }
        self.completed.remove(&job);
        if self.completed.is_empty() {
            self.since = None;
        }
    }

    /// The oldest revision still waiting or being prepared.
    fn outstanding(&self) -> u64 {
        let queued = self.queued.keys().next().copied().unwrap_or(u64::MAX);
        queued.min(self.running.unwrap_or(u64::MAX))
    }
}

struct Worker {
    shared: Arc<(Mutex<Mailbox>, Condvar)>,
    thread: Option<std::thread::JoinHandle<()>>,
}

impl Worker {
    fn start() -> Result<Self> {
        let shared = Arc::new((Mutex::new(Mailbox::default()), Condvar::new()));
        let mailbox = Arc::clone(&shared);
        let thread = std::thread::Builder::new()
            .name("roc-buffer-prepare".into())
            .spawn(move || work(&mailbox))
            .map_err(|error| format!("cannot start the buffer worker: {error}"))?;
        Ok(Self {
            shared,
            thread: Some(thread),
        })
    }

    fn retain(&self, tree: &Tree) {
        let mut state = self.shared.0.lock().unwrap();
        let state = &mut *state;
        state.queued.retain(|_, ((key, _), _)| tree.contains(*key));
        state.index.retain(|(key, _), _| tree.contains(*key));
        state.completed.retain(|(key, _), _| tree.contains(*key));
        if state.completed.is_empty() {
            state.since = None;
        }
    }

    fn cancel(&self, job: Job) {
        self.shared.0.lock().unwrap().forget(job);
    }

    /// Queue `job`, replacing its waiting or unpublished older input.
    fn queue(&self, job: Job, revision: u64, source: Source) {
        let (state, ready) = &*self.shared;
        let mut state = state.lock().unwrap();
        // The worker drops a result whose job is queued again.
        state.forget(job);
        state.index.insert(job, revision);
        state.queued.insert(revision, (job, source));
        ready.notify_one();
    }

    /// The results of every finished batch in `batches`, or everything
    /// finished once a result has waited `PUBLISH_AFTER`.
    fn take(&self, batches: &mut VecDeque<u64>) -> Vec<(Job, (u64, Prepared))> {
        let mut state = self.shared.0.lock().unwrap();
        let outstanding = state.outstanding();
        let mut through = None;
        while let Some(&end) = batches.front()
            && end < outstanding
        {
            through = Some(end);
            batches.pop_front();
        }
        if state
            .since
            .is_some_and(|since| since.elapsed() >= PUBLISH_AFTER)
        {
            through = Some(u64::MAX);
        }
        let Some(through) = through else {
            return Vec::new();
        };
        let (ready, later): (BTreeMap<_, _>, BTreeMap<_, _>) = std::mem::take(&mut state.completed)
            .into_iter()
            .partition(|(_, (revision, _))| *revision <= through);
        state.since = (!later.is_empty()).then(Instant::now);
        state.completed = later;
        ready.into_iter().collect()
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        {
            let (state, ready) = &*self.shared;
            let mut state = state.lock().unwrap();
            state.closing = true;
            state.queued.clear();
            state.index.clear();
            state.completed.clear();
            ready.notify_one();
        }
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

/// How a slot's bytes decode: slots of one kind share buffers.
fn slot_kind(id: u16) -> u8 {
    use host_scene::buffer::slot;
    match id {
        slot::GEOMETRY => 0,
        slot::FILL | slot::STROKE => 1,
        slot::RUNS | slot::ORDER | slot::IDS => 2,
        slot::VISIBLE => 3,
        slot::LABELS => 4,
        _ => 5,
    }
}

/// The worker's content-addressed buffers. An entry lives while any layer
/// holds its buffer.
#[derive(Default)]
struct Cache {
    contents: BTreeMap<(u8, [u8; 32]), Weak<PreparedBuffer>>,
    assets: BTreeMap<(u8, PathBuf, String), Weak<PreparedBuffer>>,
    since_prune: usize,
}

impl Cache {
    /// Read and decode `source` for `slot`, or share an identical buffer.
    fn prepare(&mut self, slot: u16, source: Source) -> Prepared {
        // Drop dead entries once per cache-sized run of jobs. A dead entry
        // only misses, and is replaced.
        self.since_prune += 1;
        if self.since_prune >= (self.contents.len() + self.assets.len()).max(64) {
            self.since_prune = 0;
            self.contents.retain(|_, buffer| buffer.strong_count() > 0);
            self.assets.retain(|_, buffer| buffer.strong_count() > 0);
        }
        let kind = slot_kind(slot);
        let refused = |code| Prepared {
            decoded: false,
            result: Err(code),
        };
        if slot > MAX_LAYER_SLOT {
            return refused(BufferErrorCode::UnknownSlot);
        }
        let asset = match &source {
            Source::Asset { root, name } => Some((kind, root.clone(), name.clone())),
            _ => None,
        };
        if let Some(buffer) = asset
            .as_ref()
            .and_then(|key| self.assets.get(key))
            .and_then(Weak::upgrade)
        {
            return Prepared {
                decoded: false,
                result: Ok(buffer),
            };
        }
        let bytes = match read(source) {
            Ok(bytes) => bytes,
            Err(code) => return refused(code),
        };
        // Checked again here: a file or asset may have grown.
        if bytes.len() > MAX_BUFFER_BYTES {
            return refused(BufferErrorCode::TooLarge);
        }
        let digest = crate::win32::crypto::sha256(&bytes).map(|hash| (kind, hash));
        if let Some(buffer) = digest
            .as_ref()
            .and_then(|id| self.contents.get(id))
            .and_then(Weak::upgrade)
        {
            if let Some(key) = asset {
                self.assets.insert(key, Arc::downgrade(&buffer));
            }
            return Prepared {
                decoded: false,
                result: Ok(buffer),
            };
        }
        let result = prepare_layer_buffer(slot, &bytes).map(Arc::new);
        if let Ok(buffer) = &result {
            if let Some(digest) = digest {
                self.contents.insert(digest, Arc::downgrade(buffer));
            }
            if let Some(key) = asset {
                self.assets.insert(key, Arc::downgrade(buffer));
            }
        }
        Prepared {
            decoded: true,
            result,
        }
    }
}

/// The bytes of `source`, read on the worker.
fn read(source: Source) -> std::result::Result<Vec<u8>, BufferErrorCode> {
    match source {
        Source::Inline(bytes) => Ok(bytes),
        Source::File(slice) => {
            if slice.len() > MAX_BUFFER_BYTES as u64 {
                return Err(BufferErrorCode::TooLarge);
            }
            slice.read().map_err(|_| BufferErrorCode::Unreadable)
        }
        Source::Asset { root, name } => read_asset(&root, &name),
    }
}

/// Read packaged asset `name`, refusing any path that resolves outside
/// `root`, such as through a link.
fn read_asset(root: &Path, name: &str) -> std::result::Result<Vec<u8>, BufferErrorCode> {
    let unreadable = |_| BufferErrorCode::Unreadable;
    let path = asset_path(root, name).ok_or(BufferErrorCode::Unreadable)?;
    let real_root = std::fs::canonicalize(root).map_err(unreadable)?;
    let real = std::fs::canonicalize(path).map_err(unreadable)?;
    if !real.starts_with(&real_root) {
        return Err(BufferErrorCode::Unreadable);
    }
    let file = std::fs::File::open(&real).map_err(unreadable)?;
    let metadata = file.metadata().map_err(unreadable)?;
    if !metadata.is_file() {
        return Err(BufferErrorCode::Unreadable);
    }
    if metadata.len() > MAX_BUFFER_BYTES as u64 {
        return Err(BufferErrorCode::TooLarge);
    }
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.take(MAX_BUFFER_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(unreadable)?;
    Ok(bytes)
}

fn work((mailbox, ready): &(Mutex<Mailbox>, Condvar)) {
    let mut cache = Cache::default();
    // Whether this thread has prepared a job since it last flushed its
    // observatory records.
    let mut prepared = false;
    loop {
        let (revision, job, source) = {
            let mut state = mailbox.lock().unwrap();
            if prepared && state.queued.is_empty() {
                // The batch is done: hand its records over before waiting.
                drop(state);
                crate::observe::flush_thread();
                state = mailbox.lock().unwrap();
            }
            while state.queued.is_empty() && !state.closing {
                state = ready.wait(state).unwrap();
            }
            if state.closing {
                return;
            }
            let (revision, (job, source)) = state.queued.pop_first().unwrap();
            state.index.remove(&job);
            state.running = Some(revision);
            (revision, job, source)
        };
        prepared = true;
        let span = crate::work::span_with(crate::work::Span::BufferPrepare, revision);
        let result = cache.prepare(job.1, source);
        drop(span);
        let mut state = mailbox.lock().unwrap();
        state.running = None;
        // A newer input queued meanwhile replaces this result.
        if !state.closing && !state.index.contains_key(&job) {
            state.completed.insert(job, (revision, result));
            state.since.get_or_insert_with(Instant::now);
        }
    }
}

/// The empty `RGEO` v1 geometry: a header and one empty LOD.
#[cfg(test)]
pub(crate) fn empty_geometry() -> Vec<u8> {
    let mut out = b"RGEO".to_vec();
    out.extend([1, 0, 1, 0]);
    for value in [1.0f64, 1.0, 0.0, 0.0] {
        out.extend(value.to_le_bytes());
    }
    out.extend([0u8; 20]);
    out.extend(0f32.to_le_bytes());
    out.extend([0u8; 8]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::oracle::scale::{CONSTANT, assert_scales};
    use crate::wire_builder::Commands;
    use crate::work::measure;

    /// A little-endian service kind 121 body.
    fn body(key: u64, slot: u16, encoding: u8, rest: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend(key.to_le_bytes());
        out.extend(slot.to_le_bytes());
        out.extend(0u32.to_le_bytes());
        out.push(encoding);
        out.extend_from_slice(rest);
        out
    }

    fn inline(key: u64, slot: u16, bytes: &[u8]) -> Vec<u8> {
        let mut rest = (bytes.len() as u32).to_le_bytes().to_vec();
        rest.extend_from_slice(bytes);
        body(key, slot, 1, &rest)
    }

    /// Read `bytes` as a command, insisting it consumes the whole body.
    fn read_all(handles: &[u64], bytes: &[u8]) -> Result<Command> {
        let mut reader = Reader::new(bytes);
        let command = Command::read(handles, &mut reader)?;
        assert!(reader.done(), "the command left bytes unread");
        Ok(command)
    }

    fn refusal(command: &Command) -> Option<BufferErrorCode> {
        match command.action {
            Action::Refuse(code) => Some(code),
            _ => None,
        }
    }

    #[test]
    fn commands_read_clear_inline_and_asset_bodies() {
        let clear = read_all(&[], &body(18, 3, 0, &[])).unwrap();
        assert_eq!((clear.key, clear.slot), (18, 3));
        assert!(matches!(clear.action, Action::Clear));

        let floats = inline(29, 3, &1.5f32.to_le_bytes());
        let parsed = read_all(&[], &floats).unwrap();
        assert!(matches!(
            &parsed.action,
            Action::Prepare(Source::Inline(bytes)) if bytes.len() == 4
        ));

        let name = b"maps/world.rgeo";
        let mut rest = (name.len() as u32).to_le_bytes().to_vec();
        rest.extend_from_slice(name);
        let parsed = read_all(&[], &body(7, 0, 3, &rest)).unwrap();
        assert!(matches!(
            &parsed.action,
            Action::Prepare(Source::Asset { name, root }) if name == "maps/world.rgeo" && root.ends_with("assets")
        ));
    }

    // Only a body too short to name its slot fails the app; every later
    // fault is a refusal with a code, and nothing panics or is left
    // unread.
    #[test]
    fn hostile_commands_are_refused_with_codes() {
        let header = body(5, 1, 1, &[]);
        for len in 0..header.len() {
            assert!(Command::read(&[], &mut Reader::new(&header[..len])).is_err());
        }
        let cases: Vec<(Vec<u64>, Vec<u8>, BufferErrorCode)> = vec![
            (vec![], inline(5, 18, &[0; 4]), BufferErrorCode::UnknownSlot),
            (
                vec![],
                body(5, 1, 9, &[1, 2, 3]),
                BufferErrorCode::Unsupported,
            ),
            (
                vec![],
                body(5, 1, 1, &(MAX_BUFFER_BYTES as u32 + 1).to_le_bytes()),
                BufferErrorCode::TooLarge,
            ),
            (vec![], header.clone(), BufferErrorCode::InvalidBytes),
            (
                vec![],
                body(5, 1, 1, &[8, 0, 0, 0, 1, 2]),
                BufferErrorCode::InvalidBytes,
            ),
            (vec![9], body(5, 1, 0, &[]), BufferErrorCode::InvalidBytes),
            (
                vec![],
                body(5, 1, 2, &[0; 16]),
                BufferErrorCode::InvalidBytes,
            ),
            (
                vec![u64::MAX],
                body(5, 1, 2, &[0; 16]),
                BufferErrorCode::Unreadable,
            ),
            (
                vec![1],
                body(5, 1, 2, &[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0]),
                BufferErrorCode::TooLarge,
            ),
            (
                vec![],
                body(5, 0, 3, &[2, 0, 0, 0, 0xff, 0xfe]),
                BufferErrorCode::InvalidBytes,
            ),
            (
                vec![],
                body(5, 0, 3, &[0, 0, 1, 0]),
                BufferErrorCode::InvalidBytes,
            ),
        ];
        for (handles, bytes, code) in cases {
            let command = read_all(&handles, &bytes).unwrap();
            assert_eq!(refusal(&command), Some(code), "{bytes:?}");
        }
        // Arbitrary bodies after a whole header never panic.
        let mut seed = 0x2545_f491_4f6c_dd1du64;
        for _ in 0..2000 {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            let len = (seed % 40) as usize;
            let mut bytes = body(5, (seed >> 8) as u16 % 16, (seed >> 24) as u8 % 5, &[]);
            bytes.extend((0..len).map(|i| (seed >> (i % 56)) as u8));
            let _ = Command::read(&[], &mut Reader::new(&bytes));
        }
    }

    #[test]
    fn asset_names_cannot_leave_the_assets_folder() {
        let root = Path::new("assets");
        assert_eq!(
            asset_path(root, "maps/world.rgeo"),
            Some(root.join("maps/world.rgeo"))
        );
        for name in [
            "",
            "..",
            "../secret",
            "maps/../../secret",
            "./world.rgeo",
            "/etc/passwd",
            "\\windows\\win.ini",
            "C:\\windows\\win.ini",
            "C:world",
            "\\\\server\\share\\file",
            "world.rgeo:stream",
            "nul\0",
        ] {
            assert_eq!(asset_path(root, name), None, "{name:?}");
            let mut rest = (name.len() as u32).to_le_bytes().to_vec();
            rest.extend_from_slice(name.as_bytes());
            let command = read_all(&[], &body(5, 0, 3, &rest)).unwrap();
            assert_eq!(refusal(&command), Some(BufferErrorCode::Unreadable));
            assert!(matches!(
                read_asset(root, name),
                Err(BufferErrorCode::Unreadable)
            ));
        }
    }

    #[test]
    fn assets_are_read_and_shared_under_their_root() {
        let base = std::env::temp_dir().join(format!(
            "roc-buffer-assets-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let root = base.join("assets");
        std::fs::create_dir_all(root.join("maps")).unwrap();
        std::fs::write(root.join("maps/world.rgeo"), empty_geometry()).unwrap();
        std::fs::write(base.join("outside.rgeo"), empty_geometry()).unwrap();
        let asset = |name: &str| Source::Asset {
            root: root.clone(),
            name: name.into(),
        };
        let mut cache = Cache::default();
        let first = cache.prepare(0, asset("maps/world.rgeo"));
        assert!(first.decoded);
        let first = first.result.unwrap();
        let again = cache.prepare(0, asset("maps/world.rgeo"));
        assert!(!again.decoded && Arc::ptr_eq(&first, &again.result.unwrap()));
        assert!(matches!(
            cache.prepare(0, asset("missing.rgeo")).result,
            Err(BufferErrorCode::Unreadable)
        ));
        assert!(matches!(
            cache.prepare(0, asset("../outside.rgeo")).result,
            Err(BufferErrorCode::Unreadable)
        ));
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn identical_bytes_share_one_prepared_buffer() {
        let mut cache = Cache::default();
        let colors = 0xff00_80ffu32.to_le_bytes().to_vec();
        let fill = cache.prepare(1, Source::Inline(colors.clone()));
        assert!(fill.decoded);
        let fill = fill.result.unwrap();
        // The stroke slot decodes the same way, so it shares the buffer.
        let stroke = cache.prepare(2, Source::Inline(colors.clone()));
        assert!(!stroke.decoded);
        assert!(Arc::ptr_eq(&fill, &stroke.result.unwrap()));
        // The same bytes as floats are a different buffer.
        let floats = cache.prepare(3, Source::Inline(colors.clone()));
        assert!(floats.decoded);
        assert!(!Arc::ptr_eq(&fill, &floats.result.unwrap()));
        // Once no layer holds it, the buffer is decoded again.
        drop(fill);
        assert!(cache.prepare(1, Source::Inline(colors)).decoded);
        // Bytes that fail to decode are refused with their code.
        let bad = cache.prepare(3, Source::Inline(f32::NAN.to_le_bytes().to_vec()));
        assert!(matches!(bad.result, Err(BufferErrorCode::NonFinite)));
    }

    /// `n` plain texts and one bound layer.
    fn chart(n: usize) -> Tree {
        let mut tree = Tree::new();
        let mut batch = Commands::new();
        batch.element(1, 0, 0, "ui-vstack");
        for i in 0..n as u32 {
            batch.element(10 + i, 1, 0, "ui-text");
        }
        batch
            .element(2, 1, 0, "prim-canvas")
            .element(3, 2, 0, "prim-layer")
            .listen(3, 5, BIND);
        batch.apply(&mut tree).unwrap();
        tree
    }

    /// Sync as `App::flush` does: the tree's changes go after the sync.
    fn flush(bridge: &mut Bridge, tree: &mut Tree) -> (Vec<Event>, Vec<Update>) {
        let synced = bridge.sync(tree).unwrap();
        tree.take_changes();
        synced
    }

    /// A worker with no thread, so a test decides when each job finishes.
    fn idle_worker() -> Worker {
        Worker {
            shared: Arc::new((Mutex::new(Mailbox::default()), Condvar::new())),
            thread: None,
        }
    }

    fn command(key: Key, slot: u16, bytes: &[u8]) -> Command {
        Command {
            key,
            slot,
            action: Action::Prepare(Source::Inline(bytes.to_vec())),
        }
    }

    /// Poll until nothing is pending, and return every update.
    fn settle(bridge: &mut Bridge) -> Vec<Update> {
        let begin = Instant::now();
        let mut published = Vec::new();
        while !bridge.ready() {
            published.extend(bridge.poll());
            assert!(begin.elapsed() < Duration::from_secs(20));
            std::thread::sleep(Duration::from_millis(1));
        }
        published
    }

    // wire-5: the bind listener is indexed, so an unrelated change visits
    // nothing however large the tree.
    #[test]
    fn a_layer_binds_once_and_unrelated_changes_visit_nothing() {
        assert_scales(
            "buffer bridge visits per unrelated batch",
            200,
            CONSTANT,
            |n| {
                let mut tree = chart(n);
                let mut bridge = Bridge::default();
                let (events, _) = flush(&mut bridge, &mut tree);
                let layer = tree.key(3).unwrap();
                assert!(matches!(
                    &events[..],
                    [Event::Turn { handler: 5, payload, .. }] if *payload == layer.to_string().into_bytes()
                ));
                let mut total = 0;
                for round in 0..4 {
                    Commands::new()
                        .attr(10, "text", Some(&round.to_string()))
                        .apply(&mut tree)
                        .unwrap();
                    let ((events, updates), work) = measure(|| flush(&mut bridge, &mut tree));
                    assert!(events.is_empty() && updates.is_empty());
                    total += work.get(Op::BridgeVisit);
                }
                total
            },
        );
    }

    // One job per (binding, slot): a newer input replaces the queued one,
    // and other slots of the same layer keep theirs.
    #[test]
    fn a_newer_input_replaces_the_queued_job_for_its_slot() {
        let mut tree = chart(0);
        let mut bridge = Bridge {
            worker: Some(idle_worker()),
            ..Bridge::default()
        };
        flush(&mut bridge, &mut tree);
        let layer = tree.key(3).unwrap();
        bridge.defer(command(layer, 3, &1f32.to_le_bytes()));
        bridge.defer(command(layer, 3, &2f32.to_le_bytes()));
        bridge.defer(command(layer, 4, &3f32.to_le_bytes()));
        bridge.defer(command(layer, 3, &4f32.to_le_bytes()));
        flush(&mut bridge, &mut tree);
        assert_eq!(bridge.pending.len(), 2);
        {
            let state = bridge.worker.as_ref().unwrap().shared.0.lock().unwrap();
            assert_eq!(state.queued.len(), 2);
            let jobs: Vec<_> = state.queued.values().map(|(job, _)| *job).collect();
            // Oldest first: slot 4 arrived before slot 3's last input.
            assert_eq!(jobs, [(layer, 4), (layer, 3)]);
            let Some((_, Source::Inline(bytes))) = state.queued.values().last() else {
                panic!("slot 3 is queued inline");
            };
            assert_eq!(bytes, &4f32.to_le_bytes());
        }
        // A clear replaces the queued job and publishes at once.
        bridge.defer(Command {
            key: layer,
            slot: 3,
            action: Action::Clear,
        });
        let (_, updates) = flush(&mut bridge, &mut tree);
        assert!(matches!(&updates[..], [((_, 3), Outcome::Clear)]));
        assert_eq!(bridge.pending.len(), 1);
        // Removing the layer drops its jobs.
        Commands::new().remove(2).apply(&mut tree).unwrap();
        flush(&mut bridge, &mut tree);
        assert!(bridge.ready());
        assert!(
            bridge
                .worker
                .as_ref()
                .unwrap()
                .shared
                .0
                .lock()
                .unwrap()
                .queued
                .is_empty()
        );
    }

    // The worker prepares each slot's latest input once, shares identical
    // bytes, and refuses bad bytes with their code.
    #[test]
    fn the_worker_publishes_latest_inputs_and_refusals() {
        let mut tree = chart(0);
        let mut bridge = Bridge::default();
        flush(&mut bridge, &mut tree);
        let layer = tree.key(3).unwrap();
        let red = 0xff00_00ffu32.to_le_bytes();
        bridge.defer(command(layer, 1, &0u32.to_le_bytes()));
        bridge.defer(command(layer, 1, &red));
        bridge.defer(command(layer, 2, &red));
        bridge.defer(command(layer, 0, &empty_geometry()));
        bridge.defer(command(layer, 3, &f32::INFINITY.to_le_bytes()));
        // An unbound node is ignored.
        bridge.defer(command(tree.key(2).unwrap(), 1, &red));
        let ((), work) = measure(|| {
            flush(&mut bridge, &mut tree);
            let mut updates = settle(&mut bridge);
            updates.sort_by_key(|(job, _)| *job);
            let [
                ((_, 0), Outcome::Attach(geometry)),
                ((_, 1), Outcome::Attach(fill)),
                ((_, 2), Outcome::Attach(stroke)),
                ((_, 3), Outcome::Refused(BufferErrorCode::NonFinite)),
            ] = &updates[..]
            else {
                panic!("unexpected updates {updates:?}");
            };
            assert!(matches!(&**geometry, PreparedBuffer::Geometry(_)));
            assert!(Arc::ptr_eq(fill, stroke));
            bridge.record(&updates);
        });
        assert_eq!(work.get(Op::BufferPrepare), 3);
        assert_eq!(work.get(Op::GeometryPrepare), 1);
        assert_eq!(bridge.attached().len(), 3);
        Commands::new().remove(3).apply(&mut tree).unwrap();
        flush(&mut bridge, &mut tree);
        assert!(bridge.attached().is_empty() && bridge.bindings.is_empty());
    }
}
