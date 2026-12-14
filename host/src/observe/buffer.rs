//! The two lanes between producers and the writer.
//!
//! Summary records (ticks, turns, syncs and the rest of the `summary`
//! level, plus effect lifecycle rows; see `Family::lossless`) go to the
//! summary lane: one byte buffer of `SUMMARY_BYTES`,
//! shared by every thread, which a producer appends to under a short
//! lock. Summary records are few, a few thousand a second at most, so the
//! lock is cheap, and nothing else can use the lane's room: no flood of
//! detail records, and no half-empty chunk handed in at the end of a tick,
//! can take it. The writer drains the lane before any detail.
//!
//! Detail records (spans, effects, allocations and the rest) go to the
//! detail lane: a bounded pool of 64 KiB chunks, allocated as producers
//! first need them and reused after the writer drains them, so a large
//! cap costs memory only while a burst fills it. Each producer thread
//! keeps its own current chunk in a thread-local, so recording a detail
//! record is an encode into memory the thread owns, with no lock. Only
//! swapping a full chunk for a free one takes the pool lock.
//!
//! Nothing here waits for I/O, and by default nothing waits for the
//! writer: when a lane is full, the record is counted as lost, per thread
//! and family, and the writer later turns the count into a `gaps` row.
//!
//! Trace records (`Family::Trace`) are numbered as they enter the summary
//! lane, under its lock: `seq` runs upward by one from 1, in the order the
//! records entered. A producer that holds its domain's lock while it emits
//! therefore gets numbers in the order the domain changed. A trace record
//! the lane cannot hold still takes its number, so the loss shows as a
//! hole in `seq`. A session started with `wait_when_full` (spec runs)
//! makes the producer wait for the writer instead, and loses nothing.

use super::Ending;
use super::packet::{self, Family, Record};
use std::cell::{Cell, RefCell};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

pub(crate) const CHUNK_BYTES: usize = 64 * 1024;
/// The summary lane's room. A 60 Hz UI thread writes about 100 KiB of
/// summary records a second, so this holds over a minute of them while
/// the writer is stalled.
pub(crate) const SUMMARY_BYTES: usize = 8 << 20;
pub(crate) const FAMILIES: usize = Family::ALL.len();
/// Each summary record is framed by the `threads.id` that emitted it.
const FRAME: usize = 4;

/// A run of encoded records from one thread.
pub(crate) struct Chunk {
    pub(crate) data: Box<[u8]>,
    pub(crate) len: usize,
    /// The `threads.id` of the thread that filled it.
    pub(crate) thread: u32,
}

impl Chunk {
    fn new() -> Chunk {
        Chunk {
            data: vec![0; CHUNK_BYTES].into_boxed_slice(),
            len: 0,
            thread: 0,
        }
    }

    pub(crate) fn bytes(&self) -> &[u8] {
        &self.data[..self.len]
    }
}

/// Summary records taken from the lane, each framed by its thread id.
/// The default holds nothing and has no room.
#[derive(Default)]
pub(crate) struct Summaries {
    data: Box<[u8]>,
    len: usize,
}

impl Summaries {
    /// An empty buffer the size of the lane. Its pages are committed only
    /// as records fill them.
    pub(crate) fn new() -> Summaries {
        Summaries {
            data: vec![0; SUMMARY_BYTES].into_boxed_slice(),
            len: 0,
        }
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.len == 0
    }

    pub(crate) fn clear(&mut self) {
        self.len = 0;
    }

    /// Each record's thread and encoded bytes, in the order they arrived.
    pub(crate) fn records(&self) -> impl Iterator<Item = (u32, &[u8])> {
        let mut bytes = &self.data[..self.len];
        std::iter::from_fn(move || {
            let (thread, rest) = bytes.split_first_chunk::<FRAME>()?;
            let len = packet::encoded_len(rest)?;
            let record = rest.get(..len)?;
            bytes = &rest[len..];
            Some((u32::from_le_bytes(*thread), record))
        })
    }
}

/// Records of one family a thread could not place.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Loss {
    pub(crate) lost: u64,
    /// `work::ticks()` of the first and last loss.
    pub(crate) first: u64,
    pub(crate) last: u64,
    /// The first and last `seq` lost, for trace records; else 0.
    pub(crate) first_seq: u64,
    pub(crate) last_seq: u64,
}

impl Loss {
    fn add(&mut self, count: u64, at: u64, seq: u64) {
        if self.lost == 0 {
            self.first = at;
            self.first_seq = seq;
        }
        self.lost += count;
        self.last = at;
        self.last_seq = seq;
    }
}

/// A thread that has recorded in this session: the `threads` row, plus
/// what the writer reads from other threads.
pub(crate) struct ThreadEntry {
    pub(crate) id: u32,
    pub(crate) os_tid: u32,
    pub(crate) first: u64,
    name: Mutex<String>,
    /// Set when the row needs (re)writing.
    dirty: AtomicBool,
    /// For `thread_samples`; `None` when Windows would not open it, and
    /// after the thread exits, so exited threads hold no handle.
    handle: Mutex<Option<os::ThreadHandle>>,
    /// `work::ticks()` of the sample that found the thread exited; 0
    /// while it runs.
    exited: AtomicU64,
    /// Losses not yet written as gaps. Locked only on the loss path.
    losses: Mutex<[Loss; FAMILIES]>,
    /// Records in the thread's current, unsubmitted detail chunk, by
    /// family, so a stop that cannot reach that chunk can still count it
    /// as lost.
    pending: [AtomicU32; FAMILIES],
    pending_since: AtomicU64,
}

impl ThreadEntry {
    fn new(id: u32, name: String) -> ThreadEntry {
        ThreadEntry {
            id,
            os_tid: os::current_tid(),
            first: crate::work::ticks(),
            name: Mutex::new(name),
            dirty: AtomicBool::new(true),
            handle: Mutex::new(os::ThreadHandle::open_current()),
            exited: AtomicU64::new(0),
            losses: Mutex::new([Loss::default(); FAMILIES]),
            pending: [const { AtomicU32::new(0) }; FAMILIES],
            pending_since: AtomicU64::new(0),
        }
    }

    pub(crate) fn name(&self) -> String {
        lock(&self.name).clone()
    }

    fn rename(&self, name: &str) {
        *lock(&self.name) = name.to_owned();
        self.mark_dirty();
    }

    /// Ask for the `threads` row to be written again.
    pub(crate) fn mark_dirty(&self) {
        self.dirty.store(true, Ordering::Release);
    }

    /// Whether the `threads` row needs writing.
    pub(crate) fn is_dirty(&self) -> bool {
        self.dirty.load(Ordering::Acquire)
    }

    /// Whether the `threads` row needs writing; clears the flag.
    pub(crate) fn take_dirty(&self) -> bool {
        self.dirty.swap(false, Ordering::AcqRel)
    }

    fn lose(&self, family: Family, count: u64, at: u64, seq: u64) {
        lock(&self.losses)[family as usize].add(count, at, seq);
    }

    /// User and kernel CPU nanoseconds, and whether the thread is still
    /// running; `None` once its handle is closed or never opened.
    pub(crate) fn cpu_ns(&self) -> Option<(u64, u64, bool)> {
        let handle = lock(&self.handle);
        let handle = handle.as_ref()?;
        let (user, kernel) = handle.cpu_ns()?;
        Some((user, kernel, handle.running()))
    }

    /// The thread has exited: close its handle, which also stops its
    /// `thread_samples`, and rewrite its `threads` row with the time.
    pub(crate) fn exited(&self, at: u64) {
        lock(&self.handle).take();
        self.exited.store(at.max(1), Ordering::Release);
        self.mark_dirty();
    }

    /// When a sample found the thread exited.
    pub(crate) fn exited_at(&self) -> Option<u64> {
        Some(self.exited.load(Ordering::Acquire)).filter(|&at| at != 0)
    }

    /// Losses since the last call, by family.
    pub(crate) fn take_losses(&self) -> [Loss; FAMILIES] {
        std::mem::take(&mut *lock(&self.losses))
    }

    /// Records still in the thread's own chunk, by family, and when the
    /// chunk got its first one. Clears the counts.
    pub(crate) fn take_pending(&self) -> ([u32; FAMILIES], u64) {
        let counts = std::array::from_fn(|i| self.pending[i].swap(0, Ordering::AcqRel));
        (counts, self.pending_since.load(Ordering::Acquire))
    }
}

/// A stop request, for the writer.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Stop {
    pub(crate) ending: Ending,
    pub(crate) at: Instant,
}

/// One `samples` row and its `thread_samples` rows, taken by the
/// sampler and queued for the writer.
#[derive(Clone, Debug, Default)]
pub(crate) struct Sample {
    /// `work::ticks()` when it was taken.
    pub(crate) at: u64,
    pub(crate) gdi_handles: u32,
    pub(crate) user_handles: u32,
    pub(crate) working_set: u64,
    pub(crate) private_bytes: u64,
    pub(crate) effects_queued: u64,
    pub(crate) workers_running: u64,
    pub(crate) raster_backlog: u64,
    pub(crate) storage_queued: u64,
    pub(crate) roc_live_bytes: u64,
    pub(crate) roc_peak_bytes: u64,
    /// Threads that recorded and have not exited.
    pub(crate) threads_live: u64,
    /// Memory the recorder's buffers hold.
    pub(crate) recorder_bytes: u64,
    /// Of that, records waiting for the writer.
    pub(crate) backlog_bytes: u64,
    /// `threads.id`, user and kernel CPU nanoseconds.
    pub(crate) threads: Vec<(u32, u64, u64)>,
}

/// Samples waiting for the writer: ten minutes' worth, so only a writer
/// stalled that long drops one.
const SAMPLE_QUEUE: usize = 6_000;

/// What the writer finds when it wakes.
pub(crate) struct Wake {
    /// Up to the most it asked for, oldest first.
    pub(crate) chunks: Vec<Chunk>,
    /// Chunks still waiting after these.
    pub(crate) backlog: usize,
    pub(crate) stop: Option<Stop>,
}

struct Pool {
    free: Vec<Chunk>,
    /// Chunks created so far, at most `Shared::chunks`.
    allocated: usize,
    ready: VecDeque<Chunk>,
    /// Set by the writer's final drain; later submissions are refused.
    closed: bool,
    stop: Option<Stop>,
}

struct Lane {
    buffer: Summaries,
    closed: bool,
    /// The next trace record's `seq`.
    next_seq: u64,
    /// `run.end` took its number: the trace takes no more records.
    ended: bool,
}

/// How long a producer waits for room in a session that waits, before it
/// gives the record up as lost. The writer drains the lane every 50 ms, so
/// only a stalled writer is waited for this long.
const ROOM_WAIT: Duration = Duration::from_secs(30);

/// One session's lanes and thread registry.
pub(crate) struct Shared {
    pub(crate) generation: u64,
    /// The detail lane's most chunks.
    pub(crate) chunks: usize,
    pool: Mutex<Pool>,
    wake: Condvar,
    summary: Mutex<Lane>,
    /// Signalled when the writer takes the summary lane's records.
    room: Condvar,
    /// A trace record that finds the lane full waits for the writer.
    wait_when_full: bool,
    /// Trace records that took a number.
    numbered: AtomicU64,
    samples: Mutex<VecDeque<Sample>>,
    samples_lost: AtomicU64,
    threads: Mutex<Vec<Arc<ThreadEntry>>>,
    next_thread: AtomicU32,
    omitted: [AtomicU64; FAMILIES],
    high_water: AtomicUsize,
    summary_high_water: AtomicUsize,
}

impl Shared {
    /// A detail lane of at most `chunks` chunks, and a summary lane that
    /// drops what it cannot hold.
    pub(crate) fn new(chunks: usize) -> Shared {
        Shared::with_wait(chunks, false)
    }

    /// As `new`; with `wait_when_full`, a trace record waits for room in
    /// the summary lane instead of being lost.
    pub(crate) fn with_wait(chunks: usize, wait_when_full: bool) -> Shared {
        static GENERATIONS: AtomicU64 = AtomicU64::new(1);
        Shared {
            generation: GENERATIONS.fetch_add(1, Ordering::Relaxed),
            chunks: chunks.max(1),
            pool: Mutex::new(Pool {
                free: Vec::new(),
                allocated: 0,
                ready: VecDeque::new(),
                closed: false,
                stop: None,
            }),
            wake: Condvar::new(),
            summary: Mutex::new(Lane {
                buffer: Summaries::new(),
                closed: false,
                next_seq: 1,
                ended: false,
            }),
            room: Condvar::new(),
            wait_when_full,
            numbered: AtomicU64::new(0),
            samples: Mutex::new(VecDeque::new()),
            samples_lost: AtomicU64::new(0),
            threads: Mutex::new(Vec::new()),
            next_thread: AtomicU32::new(1),
            omitted: [const { AtomicU64::new(0) }; FAMILIES],
            high_water: AtomicUsize::new(0),
            summary_high_water: AtomicUsize::new(0),
        }
    }

    /// Add the calling thread to the registry.
    pub(crate) fn register(&self, name: String) -> Arc<ThreadEntry> {
        let id = self.next_thread.fetch_add(1, Ordering::Relaxed);
        let entry = Arc::new(ThreadEntry::new(id, name));
        lock(&self.threads).push(entry.clone());
        entry
    }

    pub(crate) fn threads(&self) -> Vec<Arc<ThreadEntry>> {
        lock(&self.threads).clone()
    }

    /// Records each family lost at the producer.
    pub(crate) fn omitted(&self, family: Family) -> u64 {
        self.omitted[family as usize].load(Ordering::Relaxed)
    }

    /// The most detail chunks ever out of the free list at once.
    pub(crate) fn high_water(&self) -> usize {
        self.high_water.load(Ordering::Relaxed)
    }

    /// The most bytes ever waiting in the summary lane.
    pub(crate) fn summary_high_water(&self) -> usize {
        self.summary_high_water.load(Ordering::Relaxed)
    }

    fn lose(&self, entry: Option<&ThreadEntry>, family: Family, seq: u64) {
        self.omitted[family as usize].fetch_add(1, Ordering::Relaxed);
        if let Some(entry) = entry {
            entry.lose(family, 1, crate::work::ticks(), seq);
        }
    }

    /// The trace records numbered so far: the last `seq` taken.
    pub(crate) fn numbered(&self) -> u64 {
        self.numbered.load(Ordering::Relaxed)
    }

    /// Whether a full summary lane makes a trace record wait.
    pub(crate) fn waits(&self) -> bool {
        self.wait_when_full
    }

    /// Append a summary record to the lane, or count it as lost. A trace
    /// record is numbered here, under the lane's lock, and its `seq` is
    /// returned (0 for other families, and for a trace record after
    /// `run.end`). `ends` marks `run.end`: no trace record follows it.
    pub(crate) fn push_summary(
        &self,
        entry: &ThreadEntry,
        record: &Record,
        family: Family,
        ends: bool,
    ) -> u64 {
        let trace = family == Family::Trace;
        let mut guard = lock(&self.summary);
        let mut waited = Duration::ZERO;
        loop {
            let lane = &mut *guard;
            if trace && lane.ended {
                return 0;
            }
            let start = lane.buffer.len;
            let encoded = match lane.buffer.data.get_mut(start + FRAME..) {
                Some(room) if !lane.closed => packet::encode_into(record, room),
                _ => None,
            };
            if let Some(len) = encoded {
                let seq = if trace { lane.take_seq(ends) } else { 0 };
                let at = start + FRAME;
                lane.buffer.data[start..at].copy_from_slice(&entry.id.to_le_bytes());
                if trace {
                    let slot = packet::TRACE_SEQ_AT;
                    lane.buffer.data[at + slot.start..at + slot.end]
                        .copy_from_slice(&seq.to_le_bytes());
                }
                lane.buffer.len = at + len;
                let len = lane.buffer.len;
                drop(guard);
                if trace {
                    self.numbered.store(seq, Ordering::Relaxed);
                }
                self.summary_high_water.fetch_max(len, Ordering::Relaxed);
                return seq;
            }
            // The lane has no room. A session that waits lets the writer
            // take what is there, unless the record could never fit.
            if trace && self.wait_when_full && !lane.closed && start > 0 && waited < ROOM_WAIT {
                let began = Instant::now();
                guard = self
                    .room
                    .wait_timeout(guard, Duration::from_millis(100))
                    .unwrap_or_else(PoisonError::into_inner)
                    .0;
                waited += began.elapsed();
                continue;
            }
            // Lost: the number it takes is the hole a reader sees.
            let seq = if trace { lane.take_seq(ends) } else { 0 };
            drop(guard);
            if trace {
                self.numbered.store(seq, Ordering::Relaxed);
            }
            self.lose(Some(entry), family, seq);
            return seq;
        }
    }

    /// A trace record that could not reach the lane at all (its thread is
    /// exiting, or it was made inside another record): it takes a number,
    /// so the loss shows.
    fn lose_trace(&self) -> u64 {
        let seq = {
            let mut lane = lock(&self.summary);
            if lane.ended {
                return 0;
            }
            lane.take_seq(false)
        };
        self.numbered.store(seq, Ordering::Relaxed);
        self.lose(None, Family::Trace, seq);
        seq
    }

    /// Sampler: queue a sample for the writer, dropping the oldest when
    /// the writer has fallen ten minutes behind.
    pub(crate) fn queue_sample(&self, sample: Sample) {
        let mut samples = lock(&self.samples);
        if samples.len() >= SAMPLE_QUEUE {
            samples.pop_front();
            self.samples_lost.fetch_add(1, Ordering::Relaxed);
        }
        samples.push_back(sample);
    }

    /// Writer: the samples taken since the last call, oldest first.
    pub(crate) fn take_samples(&self) -> Vec<Sample> {
        lock(&self.samples).drain(..).collect()
    }

    /// Samples dropped because the writer fell too far behind.
    pub(crate) fn samples_lost(&self) -> u64 {
        self.samples_lost.load(Ordering::Relaxed)
    }

    /// The memory the recorder's buffers hold, and of that the records
    /// waiting for the writer, in bytes. The summary lane counts the
    /// pages it has touched, in both of its buffers.
    pub(crate) fn memory(&self) -> (usize, usize) {
        let (chunks, ready) = {
            let pool = lock(&self.pool);
            (pool.allocated, pool.ready.len())
        };
        let waiting = lock(&self.summary).buffer.len;
        let held = chunks * CHUNK_BYTES + 2 * self.summary_high_water();
        (held, ready * CHUNK_BYTES + waiting)
    }

    /// Writer: swap the lane's records into `spare`, which must be empty.
    pub(crate) fn take_summaries(&self, spare: &mut Summaries) {
        debug_assert!(spare.is_empty() && spare.data.len() == SUMMARY_BYTES);
        std::mem::swap(&mut lock(&self.summary).buffer, spare);
        self.room.notify_all();
    }

    /// Hand in a full chunk (if any) and, when `want`, take a free one.
    /// Returns whether the full chunk was accepted.
    fn swap(&self, full: Option<Chunk>, want: bool) -> (bool, Option<Chunk>) {
        let mut pool = lock(&self.pool);
        let accepted = match full {
            Some(chunk) if !pool.closed => {
                pool.ready.push_back(chunk);
                self.wake.notify_one();
                true
            }
            Some(_) => false,
            None => true,
        };
        if !want || pool.closed || self.available(&pool) == 0 {
            return (accepted, None);
        }
        let fresh = pool.free.pop();
        if fresh.is_none() {
            pool.allocated += 1;
        }
        self.high_water
            .fetch_max(pool.allocated - pool.free.len(), Ordering::Relaxed);
        drop(pool);
        // A new chunk is allocated outside the lock, so other threads
        // swapping meanwhile do not wait on the allocator.
        (accepted, Some(fresh.unwrap_or_else(Chunk::new)))
    }

    fn available(&self, pool: &Pool) -> usize {
        pool.free.len() + (self.chunks - pool.allocated)
    }

    /// Detail chunks holding records not yet written: queued for the
    /// writer, being written, or held by producer threads.
    pub(crate) fn in_use(&self) -> usize {
        let pool = lock(&self.pool);
        pool.allocated - pool.free.len()
    }

    /// Hand in a chunk without taking another.
    fn submit(&self, chunk: Chunk) -> bool {
        self.swap(Some(chunk), false).0
    }

    /// Writer: wait up to `timeout` for ready chunks or a stop request,
    /// then take at most `most` chunks, oldest first.
    pub(crate) fn wait(&self, timeout: Duration, most: usize) -> Wake {
        let mut pool = lock(&self.pool);
        if pool.ready.is_empty() && pool.stop.is_none() {
            pool = self
                .wake
                .wait_timeout(pool, timeout)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        let take = pool.ready.len().min(most);
        let chunks: Vec<Chunk> = pool.ready.drain(..take).collect();
        Wake {
            chunks,
            backlog: pool.ready.len(),
            stop: pool.stop,
        }
    }

    /// Writer: refuse further records and take the last ready chunks.
    /// The summary lane's last records are then taken as usual.
    pub(crate) fn close(&self) -> Vec<Chunk> {
        lock(&self.summary).closed = true;
        self.room.notify_all();
        let mut pool = lock(&self.pool);
        pool.closed = true;
        pool.ready.drain(..).collect()
    }

    /// Writer: return written chunks to the free list.
    pub(crate) fn recycle(&self, chunks: Vec<Chunk>) {
        let mut pool = lock(&self.pool);
        for mut chunk in chunks {
            chunk.len = 0;
            chunk.thread = 0;
            pool.free.push(chunk);
        }
    }

    /// Ask the writer to finish.
    pub(crate) fn request_stop(&self, ending: Ending) {
        let mut pool = lock(&self.pool);
        pool.stop.get_or_insert(Stop {
            ending,
            at: Instant::now(),
        });
        self.wake.notify_all();
    }
}

impl Lane {
    /// The next trace record's number. After `ends`, there are no more.
    fn take_seq(&mut self, ends: bool) -> u64 {
        let seq = self.next_seq;
        self.next_seq += 1;
        self.ended |= ends;
        seq
    }
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

/// The recording session producers attach to.
static CURRENT: Mutex<Option<Arc<Shared>>> = Mutex::new(None);
/// The current session's generation; a thread whose state belongs to
/// another generation re-attaches, so nothing outlives its session.
static GENERATION: AtomicU64 = AtomicU64::new(0);

/// Make `shared` the session producers record into.
pub(crate) fn install(shared: Arc<Shared>) {
    let generation = shared.generation;
    *lock(&CURRENT) = Some(shared);
    GENERATION.store(generation, Ordering::Release);
}

/// Detach producers from `generation`'s session, if it is current.
pub(crate) fn uninstall(generation: u64) {
    let mut current = lock(&CURRENT);
    if current
        .as_ref()
        .is_some_and(|shared| shared.generation == generation)
    {
        *current = None;
        GENERATION.store(0, Ordering::Release);
    }
}

/// A producer thread's state.
struct Local {
    generation: u64,
    shared: Option<Arc<Shared>>,
    entry: Option<Arc<ThreadEntry>>,
    /// The thread's detail chunk.
    chunk: Option<Chunk>,
    /// Mirrors `entry.pending`, so recording a record is one store.
    counts: [u32; FAMILIES],
}

thread_local! {
    static LOCAL: RefCell<Local> = const {
        RefCell::new(Local {
            generation: 0,
            shared: None,
            entry: None,
            chunk: None,
            counts: [0; FAMILIES],
        })
    };
    static NAME: Cell<Option<&'static str>> = const { Cell::new(None) };
}

impl Local {
    fn attach(&mut self, generation: u64) {
        self.chunk = None;
        self.entry = None;
        self.counts = [0; FAMILIES];
        self.generation = generation;
        let current = lock(&CURRENT).clone();
        self.shared = current.filter(|shared| shared.generation == generation);
        if let Some(shared) = &self.shared {
            self.entry = Some(shared.register(thread_name()));
        }
    }

    fn emit(&mut self, record: &Record, family: Family, ends: bool) -> u64 {
        let generation = GENERATION.load(Ordering::Acquire);
        if generation != self.generation {
            self.attach(generation);
        }
        let (Some(shared), Some(entry)) = (&self.shared, &self.entry) else {
            return 0;
        };
        if family.lossless() {
            return shared.push_summary(entry, record, family, ends);
        }
        self.emit_detail(record, family);
        0
    }

    fn emit_detail(&mut self, record: &Record, family: Family) {
        let (Some(shared), Some(entry)) = (&self.shared, &self.entry) else {
            return;
        };
        if let Some(chunk) = &mut self.chunk
            && let Some(len) = packet::encode_into(record, &mut chunk.data[chunk.len..])
        {
            chunk.len += len;
            let count = &mut self.counts[family as usize];
            *count += 1;
            entry.pending[family as usize].store(*count, Ordering::Relaxed);
            return;
        }
        let full = self.chunk.take();
        let (accepted, fresh) = shared.swap(full, true);
        if accepted {
            clear_pending(entry, &mut self.counts);
        }
        let Some(mut fresh) = fresh else {
            shared.lose(Some(entry), family, 0);
            return;
        };
        fresh.thread = entry.id;
        match packet::encode_into(record, &mut fresh.data) {
            Some(len) => {
                fresh.len = len;
                entry
                    .pending_since
                    .store(crate::work::ticks(), Ordering::Relaxed);
                self.counts[family as usize] = 1;
                entry.pending[family as usize].store(1, Ordering::Relaxed);
            }
            // Larger than a chunk: it can never be placed.
            None => shared.lose(Some(entry), family, 0),
        }
        self.chunk = Some(fresh);
    }

    /// Hand the current chunk to the writer, if it holds anything.
    fn flush(&mut self) {
        if GENERATION.load(Ordering::Acquire) != self.generation {
            return;
        }
        let (Some(shared), Some(entry)) = (&self.shared, &self.entry) else {
            return;
        };
        match self.chunk.take() {
            Some(chunk) if chunk.len > 0 => {
                if shared.submit(chunk) {
                    clear_pending(entry, &mut self.counts);
                }
            }
            other => self.chunk = other,
        }
    }
}

impl Drop for Local {
    /// A thread that exits hands in what it recorded.
    fn drop(&mut self) {
        self.flush();
    }
}

fn clear_pending(entry: &ThreadEntry, counts: &mut [u32; FAMILIES]) {
    for (count, pending) in counts.iter_mut().zip(&entry.pending) {
        if *count != 0 {
            *count = 0;
            pending.store(0, Ordering::Relaxed);
        }
    }
}

/// Place `record` in its lane, or count it as lost. Returns a trace
/// record's `seq`, and 0 for any other record.
pub(crate) fn emit(record: &Record) -> u64 {
    place(record, false)
}

/// Place `run.end`, the trace's last record.
pub(crate) fn emit_end(record: &Record) -> u64 {
    place(record, true)
}

fn place(record: &Record, ends: bool) -> u64 {
    let family = record.family();
    let placed = LOCAL.try_with(|local| match local.try_borrow_mut() {
        Ok(mut local) => Some(local.emit(record, family, ends)),
        Err(_) => None,
    });
    match placed {
        Ok(Some(seq)) => seq,
        _ => {
            // Re-entered from inside an emit, or during thread exit.
            let Some(shared) = lock(&CURRENT).clone() else {
                return 0;
            };
            if family == Family::Trace {
                shared.lose_trace()
            } else {
                shared.lose(None, family, 0);
                0
            }
        }
    }
}

/// Hand this thread's partly filled detail chunk to the writer.
pub(crate) fn flush_current() {
    let _ = LOCAL.try_with(|local| {
        if let Ok(mut local) = local.try_borrow_mut() {
            local.flush();
        }
    });
}

/// Name the calling thread's `threads` row, e.g. "ui" for the thread
/// that runs the message loop.
pub(crate) fn name_current(name: &'static str) {
    let _ = NAME.try_with(|cell| cell.set(Some(name)));
    let _ = LOCAL.try_with(|local| {
        if let Ok(local) = local.try_borrow()
            && let Some(entry) = &local.entry
        {
            entry.rename(name);
        }
    });
}

/// The name a thread registers under: one set by `name_current`, else
/// its std name ("main" becomes "ui"), else its OS id.
pub(crate) fn thread_name() -> String {
    if let Ok(Some(name)) = NAME.try_with(Cell::get) {
        return name.into();
    }
    match std::thread::current().name() {
        Some("main") => "ui".into(),
        Some(name) => name.into(),
        None => format!("thread-{}", os::current_tid()),
    }
}

/// The OS facts about threads the registry keeps.
pub(crate) mod os {
    #[cfg(windows)]
    use windows_sys::Win32::Foundation::{CloseHandle, FILETIME, HANDLE};
    #[cfg(windows)]
    use windows_sys::Win32::System::Threading::{
        GetCurrentThreadId, GetThreadTimes, OpenThread, THREAD_QUERY_LIMITED_INFORMATION,
    };

    pub(crate) fn current_tid() -> u32 {
        #[cfg(windows)]
        // SAFETY: No arguments; always succeeds.
        return unsafe { GetCurrentThreadId() };
        #[cfg(not(windows))]
        0
    }

    /// A handle to a thread, open for querying its CPU times.
    pub(crate) struct ThreadHandle {
        #[cfg(windows)]
        raw: HANDLE,
    }

    // SAFETY: A thread handle is a kernel object reference, usable from
    // any thread; this one is only queried and closed once.
    unsafe impl Send for ThreadHandle {}
    // SAFETY: As above; queries do not mutate the handle.
    unsafe impl Sync for ThreadHandle {}

    impl ThreadHandle {
        /// Open the calling thread. The handle stays valid after the
        /// thread exits, and then reports its final times.
        pub(crate) fn open_current() -> Option<ThreadHandle> {
            #[cfg(windows)]
            {
                // SAFETY: Opening this thread's own id with query rights.
                let raw = unsafe {
                    OpenThread(THREAD_QUERY_LIMITED_INFORMATION, 0, GetCurrentThreadId())
                };
                (!raw.is_null()).then_some(ThreadHandle { raw })
            }
            #[cfg(not(windows))]
            None
        }

        /// Whether the thread has not exited.
        pub(crate) fn running(&self) -> bool {
            #[cfg(windows)]
            {
                use windows_sys::Win32::System::Threading::GetExitCodeThread;
                /// `STILL_ACTIVE`.
                const STILL_ACTIVE: u32 = 259;
                let mut code = 0u32;
                // SAFETY: The handle is open and `code` is writable.
                let ok = unsafe { GetExitCodeThread(self.raw, &mut code) };
                ok == 0 || code == STILL_ACTIVE
            }
            #[cfg(not(windows))]
            true
        }

        /// User and kernel CPU time in nanoseconds.
        pub(crate) fn cpu_ns(&self) -> Option<(u64, u64)> {
            #[cfg(windows)]
            {
                let mut times = [FILETIME::default(); 4];
                let [created, exited, kernel, user] = &mut times;
                // SAFETY: The handle is open and every out pointer is live.
                let ok = unsafe { GetThreadTimes(self.raw, created, exited, kernel, user) };
                let ns = |time: &FILETIME| {
                    ((u64::from(time.dwHighDateTime) << 32) | u64::from(time.dwLowDateTime)) * 100
                };
                (ok != 0).then(|| (ns(&times[3]), ns(&times[2])))
            }
            #[cfg(not(windows))]
            None
        }
    }

    #[cfg(windows)]
    impl Drop for ThreadHandle {
        fn drop(&mut self) {
            // SAFETY: The handle is open and closed once.
            unsafe {
                CloseHandle(self.raw);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::observe::packet::{SpanRecord, SpecStep, Tick, Turn};

    fn span(n: u64) -> Record {
        Record::Span(SpanRecord {
            span: crate::work::Span::Apply,
            start: n,
            end: n + 1,
            depth: 0,
            arg: n,
        })
    }

    fn tick(id: u64) -> Record {
        Record::Tick(Tick {
            id,
            ..Tick::default()
        })
    }

    fn decode_all(chunks: &[Chunk]) -> Vec<Record> {
        let mut records = Vec::new();
        for chunk in chunks {
            let mut bytes = chunk.bytes();
            while !bytes.is_empty() {
                let (record, len) = packet::decode(bytes).expect("chunk decodes");
                records.push(record);
                bytes = &bytes[len..];
            }
        }
        records
    }

    /// The summary lane's records, with the thread that emitted each.
    fn summaries(shared: &Shared) -> Vec<(u32, Record)> {
        let mut taken = Summaries::new();
        shared.take_summaries(&mut taken);
        taken
            .records()
            .map(|(thread, bytes)| (thread, packet::decode(bytes).expect("decodes").0))
            .collect()
    }

    /// A trace record with `bytes` of payload.
    fn traced(bytes: usize) -> Record {
        Record::Trace(Box::new(packet::TraceEvent {
            seq: 0,
            at: 1,
            scope: packet::Scope::Host,
            phase: packet::Phase::Point,
            level: packet::TraceLevel::Boundary,
            name: "turn".into(),
            span: 0,
            turn: 0,
            effect_id: 0,
            kind: 0,
            bytes: 0,
            outcome: "".into(),
            payload: "x".repeat(bytes),
        }))
    }

    fn seqs(records: &[(u32, Record)]) -> Vec<u64> {
        records
            .iter()
            .filter_map(|(_, record)| match record {
                Record::Trace(event) => Some(event.seq),
                _ => None,
            })
            .collect()
    }

    /// Trace records are numbered from 1 in the order they enter the
    /// lane, across threads, and a record the full lane refuses takes its
    /// number with it: the hole is where the loss is.
    #[test]
    fn a_lost_trace_record_leaves_a_hole_in_the_sequence() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::new(4));
        assert!(!shared.waits());
        install(shared.clone());
        let emitted = std::thread::Builder::new()
            .name("observe-trace-test".into())
            .spawn(|| {
                // Half a mebibyte each: the 8 MiB lane holds fifteen.
                let numbers: Vec<u64> = (0..20).map(|_| emit(&traced(512 * 1024))).collect();
                // Other summary records are not numbered.
                assert_eq!(emit(&tick(1)), 0);
                numbers
            })
            .unwrap()
            .join()
            .unwrap();
        assert_eq!(emitted, (1..=20).collect::<Vec<u64>>());
        assert_eq!(shared.numbered(), 20);
        let kept = seqs(&summaries(&shared));
        assert_eq!(kept, (1..=15).collect::<Vec<u64>>());
        // The lane has room again: numbering goes on past the hole.
        let after = std::thread::spawn(|| emit(&traced(16))).join().unwrap();
        assert_eq!(after, 21);
        assert_eq!(seqs(&summaries(&shared)), [21]);
        let entry = shared
            .threads()
            .into_iter()
            .find(|entry| entry.name() == "observe-trace-test")
            .unwrap();
        let loss = entry.take_losses()[Family::Trace as usize];
        assert_eq!((loss.lost, loss.first_seq, loss.last_seq), (5, 16, 20));
        assert_eq!(shared.omitted(Family::Trace), 5);
        // A record that could never fit is lost at once, with its number.
        let huge = std::thread::spawn(|| emit(&traced(2 * packet::TRACE_RECORD_LIMIT)))
            .join()
            .unwrap();
        assert_eq!(huge, 22);
        assert!(seqs(&summaries(&shared)).is_empty());
        // `run.end` is the last number: nothing is numbered after it.
        let (end, late) = std::thread::spawn(|| (emit_end(&traced(8)), emit(&traced(8))))
            .join()
            .unwrap();
        assert_eq!((end, late), (23, 0));
        assert_eq!(seqs(&summaries(&shared)), [23]);
        uninstall(shared.generation);
    }

    /// A session that waits loses nothing: producers hold their place
    /// until the writer has taken what the lane holds.
    #[test]
    fn a_waiting_session_keeps_every_trace_record() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::with_wait(4, true));
        assert!(shared.waits());
        install(shared.clone());
        const THREADS: u64 = 3;
        const EACH: u64 = 20;
        let producers: Vec<_> = (0..THREADS)
            .map(|_| {
                std::thread::spawn(|| {
                    (0..EACH)
                        .map(|_| emit(&traced(512 * 1024)))
                        .collect::<Vec<u64>>()
                })
            })
            .collect();
        // The writer's part: take the lane's records until all arrived.
        let mut kept = Vec::new();
        let deadline = Instant::now() + Duration::from_secs(60);
        while (kept.len() as u64) < THREADS * EACH && Instant::now() < deadline {
            kept.extend(seqs(&summaries(&shared)));
            std::thread::sleep(Duration::from_millis(5));
        }
        let mut numbers = Vec::new();
        for producer in producers {
            let own = producer.join().unwrap();
            // One thread's numbers rise in the order it emitted.
            assert!(own.windows(2).all(|pair| pair[0] < pair[1]), "{own:?}");
            numbers.extend(own);
        }
        numbers.sort_unstable();
        assert_eq!(numbers, (1..=THREADS * EACH).collect::<Vec<u64>>());
        // The lane hands them over in sequence order, with no hole.
        assert_eq!(kept, (1..=THREADS * EACH).collect::<Vec<u64>>());
        assert_eq!(shared.omitted(Family::Trace), 0);
        uninstall(shared.generation);
    }

    /// A full detail lane sheds detail and counts every record it
    /// refuses, while summaries go to their own lane.
    #[test]
    fn a_full_detail_lane_sheds_detail_and_counts_losses() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::new(10));
        install(shared.clone());
        let summary = std::thread::Builder::new()
            .name("observe-buffer-test".into())
            .spawn(move || {
                const SPANS: u64 = 50_000;
                for n in 0..SPANS {
                    emit(&span(n));
                }
                const TICKS: u64 = 50;
                for n in 0..TICKS {
                    emit(&tick(n + 1));
                }
                // Too large for any record.
                emit(&Record::SpecStep(Box::new(SpecStep {
                    spec: "x".repeat(CHUNK_BYTES),
                    test: String::new(),
                    step: String::new(),
                    args: Vec::new(),
                    line: 0,
                    column: 0,
                    start: 0,
                    end: 0,
                    work: Vec::new(),
                    spans: Vec::new(),
                    gdi_before: 0,
                    gdi_after: 0,
                    user_before: 0,
                    user_after: 0,
                    peak_working_set: 0,
                    expectation: String::new(),
                    passed: false,
                })));
                flush_current();
                (SPANS, TICKS)
            })
            .unwrap();
        let (spans, ticks) = summary.join().unwrap();
        uninstall(shared.generation);

        let chunks = shared.close();
        let placed_spans = decode_all(&chunks).len() as u64;
        assert!(placed_spans > 0 && placed_spans < spans);
        let threads = shared.threads();
        assert_eq!(threads.len(), 1);
        let summaries = summaries(&shared);
        assert_eq!(summaries.len() as u64, ticks, "every summary is kept");
        assert!(summaries.iter().all(|(thread, _)| *thread == threads[0].id));
        assert_eq!(shared.omitted(Family::Span), spans - placed_spans);
        assert_eq!(shared.omitted(Family::Tick), 0);
        assert_eq!(shared.omitted(Family::SpecStep), 1);

        assert_eq!(threads[0].name(), "observe-buffer-test");
        let losses = threads[0].take_losses();
        assert_eq!(losses[Family::Span as usize].lost, spans - placed_spans);
        assert!(losses[Family::Span as usize].first <= losses[Family::Span as usize].last);
        assert_eq!(losses[Family::SpecStep as usize].lost, 1);
        assert_eq!(losses[Family::Tick as usize], Loss::default());
        assert_eq!(threads[0].take_losses()[Family::Span as usize].lost, 0);
        // Everything was flushed, so nothing is pending.
        assert_eq!(threads[0].take_pending().0, [0; FAMILIES]);
        assert!(shared.high_water() >= chunks.len());
        assert!(chunks.iter().all(|chunk| chunk.thread == threads[0].id));
    }

    fn allocation(n: u64) -> Record {
        Record::Allocation {
            at: n,
            kind: packet::AllocKind::Alloc,
            address: n * 64,
            prior_address: 0,
            bytes: 64,
            prior_bytes: 0,
            turn: n / 100,
            weight: 1,
            prior_weight: 0,
        }
    }

    /// The shape of a real capture that lost summaries: 64 worker threads
    /// flooding detail records while a UI thread emits a tick, a turn and
    /// a sync at 60 Hz and hands in its chunk at the end of each tick, as
    /// the pump does. Neither a stalled writer nor a slow one may lose a
    /// summary record.
    #[test]
    fn a_detail_flood_from_many_threads_loses_no_summary() {
        for slow_writer in [false, true] {
            flood(slow_writer);
        }
    }

    fn flood(slow_writer: bool) {
        use std::sync::atomic::AtomicBool;
        let _session = crate::observe::tests::session_lock();
        const WORKERS: usize = 64;
        const TICKS: u64 = 60;
        let shared = Arc::new(Shared::new(32));
        install(shared.clone());
        let done = Arc::new(AtomicBool::new(false));
        let workers: Vec<_> = (0..WORKERS)
            .map(|n| {
                let done = done.clone();
                std::thread::Builder::new()
                    .name(format!("observe-flood-{n}"))
                    .spawn(move || {
                        let mut sent = 0u64;
                        while !done.load(Ordering::Relaxed) {
                            for _ in 0..1_000 {
                                emit(&allocation(sent));
                                sent += 1;
                            }
                            // Worker jobs hand in their chunk as they end.
                            flush_current();
                        }
                        sent
                    })
                    .unwrap()
            })
            .collect();
        // The writer: stalled, or one that drains a chunk every few
        // milliseconds and the summary lane now and then.
        let drained = Arc::new(Mutex::new(Vec::new()));
        let writer = {
            let shared = shared.clone();
            let done = done.clone();
            let drained = drained.clone();
            std::thread::spawn(move || {
                let mut written = 0u64;
                while slow_writer && !done.load(Ordering::Relaxed) {
                    let wake = shared.wait(Duration::from_millis(5), 1);
                    written += decode_all(&wake.chunks).len() as u64;
                    shared.recycle(wake.chunks);
                    lock(&drained).extend(summaries(&shared));
                    std::thread::sleep(Duration::from_millis(5));
                }
                written
            })
        };
        let ui = std::thread::Builder::new()
            .name("observe-flood-ui".into())
            .spawn(|| {
                for n in 0..TICKS {
                    let id = 3 * n + 1;
                    emit(&tick(id));
                    emit(&Record::Turn(Turn {
                        id: id + 1,
                        seq: 0,
                        tick: id,
                        kind: packet::TurnKind::Event,
                        start: 0,
                        end: 0,
                        node: 0,
                        handler: 0,
                        effect_id: 0,
                        payload_bytes: 0,
                        command_bytes: 0,
                        alloc_bytes: 0,
                        alloc_calls: 0,
                        coalesced: false,
                    }));
                    emit(&Record::Sync(packet::Sync {
                        id: id + 2,
                        tick: id,
                        ..packet::Sync::default()
                    }));
                    flush_current();
                    std::thread::sleep(Duration::from_millis(16));
                }
            })
            .unwrap();
        ui.join().unwrap();
        done.store(true, Ordering::Relaxed);
        let sent: u64 = workers.into_iter().map(|w| w.join().unwrap()).sum();
        let written = writer.join().unwrap();
        uninstall(shared.generation);

        let mut kept = std::mem::take(&mut *lock(&drained));
        let remaining = shared.close();
        kept.extend(summaries(&shared));
        let count = |family| kept.iter().filter(|(_, r)| r.family() == family).count() as u64;
        for family in [Family::Tick, Family::Turn, Family::Sync] {
            assert_eq!(
                count(family),
                TICKS,
                "{family:?}, slow writer {slow_writer}"
            );
            assert_eq!(shared.omitted(family), 0, "{family:?}");
        }
        let lost = shared.omitted(Family::Allocation);
        assert!(lost > 0, "the detail lane never filled");
        let placed = written + decode_all(&remaining).len() as u64;
        // Records still in threads' chunks were handed in at exit.
        assert_eq!(placed + lost, sent, "slow writer {slow_writer}");
    }

    /// The cost of recording one detail record with a session on.
    ///
    /// `cargo test --release emit_cost -- --ignored --nocapture`
    #[test]
    #[ignore = "a local benchmark"]
    fn emit_cost() {
        let _session = crate::observe::tests::session_lock();
        const N: u64 = 2_000_000;
        // Room for every record, so this times the placement only.
        let shared = Arc::new(Shared::new(2_000));
        install(shared.clone());
        let ns = std::thread::spawn(|| {
            let begin = crate::work::ticks();
            for n in 0..N {
                emit(&allocation(std::hint::black_box(n)));
            }
            crate::work::micros(crate::work::ticks() - begin) as f64 * 1000.0 / N as f64
        })
        .join()
        .unwrap();
        uninstall(shared.generation);
        assert_eq!(shared.omitted(Family::Allocation), 0);
        eprintln!("one allocation record costs {ns:.1} ns with recording on");
    }

    /// The cost of recording one trace record: a lifecycle point, which
    /// carries no payload, and a record with four facts as JSON, beside a
    /// tick record in the same buffer. Building the record is timed and
    /// the writer's part is not.
    ///
    /// `cargo test --release trace_cost -- --ignored --nocapture`
    #[test]
    #[ignore = "a local benchmark"]
    fn trace_cost() {
        use crate::observe::json::Object;
        use crate::observe::packet::{Phase, Scope, TraceEvent, TraceLevel};
        use std::borrow::Cow;
        let _session = crate::observe::tests::session_lock();
        const ROUNDS: u64 = 50;
        const N: u64 = 20_000;
        let shared = Arc::new(Shared::new(2_000));
        install(shared.clone());
        let event = |n: u64, name: &'static str, payload: String| {
            Record::Trace(Box::new(TraceEvent {
                seq: 0,
                at: n,
                scope: Scope::Host,
                phase: Phase::Point,
                level: TraceLevel::Boundary,
                name: Cow::Borrowed(name),
                span: n,
                turn: n / 100,
                effect_id: n as u32,
                kind: 8,
                bytes: 64,
                outcome: Cow::Borrowed("ok"),
                payload,
            }))
        };
        let time = |make: &dyn Fn(u64) -> Record| {
            let mut ticks = 0;
            for round in 0..ROUNDS {
                let begin = crate::work::ticks();
                for n in 0..N {
                    emit(&make(std::hint::black_box(round * N + n)));
                }
                ticks += crate::work::ticks() - begin;
                shared.take_summaries(&mut Summaries::new());
            }
            crate::work::micros(ticks) as f64 * 1000.0 / (ROUNDS * N) as f64
        };
        let point = time(&|n| event(n, "effect.queued", String::new()));
        let facts = time(&|n| {
            let payload = Object::new()
                .text("kind", "event")
                .num("node", n)
                .num("handler", 3)
                .bool("coalesced", false)
                .finish();
            event(n, "turn", payload)
        });
        let ticked = time(&|n| tick(n));
        uninstall(shared.generation);
        assert_eq!(shared.omitted(Family::Trace), 0);
        assert_eq!(shared.numbered(), 2 * ROUNDS * N);
        eprintln!(
            "one trace point costs {point:.1} ns, one with four facts {facts:.1} ns, \
             one tick record {ticked:.1} ns"
        );
    }

    /// A thread that exits without flushing still hands in its chunk.
    #[test]
    fn an_exiting_thread_hands_in_its_chunk() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::new(4));
        install(shared.clone());
        std::thread::spawn(|| {
            name_current("worker-under-test");
            for n in 0..10 {
                emit(&span(n));
            }
        })
        .join()
        .unwrap();
        uninstall(shared.generation);
        let records = decode_all(&shared.close());
        assert_eq!(records.len(), 10);
        assert_eq!(shared.threads()[0].name(), "worker-under-test");
    }

    /// Records emitted after a session ends go nowhere.
    #[test]
    fn records_after_uninstall_are_dropped() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::new(4));
        install(shared.clone());
        emit(&span(1));
        emit(&tick(1));
        flush_current();
        uninstall(shared.generation);
        emit(&span(2));
        emit(&tick(2));
        flush_current();
        assert_eq!(decode_all(&shared.close()).len(), 1);
        assert_eq!(summaries(&shared).len(), 1);
    }
}
