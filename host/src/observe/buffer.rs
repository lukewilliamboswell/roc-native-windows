//! The chunk pool between producers and the writer.
//!
//! The pool is a bounded set of 64 KiB chunks, allocated as producers
//! first need them and reused after the writer drains them, so a large
//! cap costs memory only while a burst actually fills it. Each producer thread keeps its own current chunk in a
//! thread-local, so recording is an encode into memory the thread owns,
//! with no lock. Only swapping a full chunk for a free one takes the pool
//! lock, for a push and a pop. Nothing here waits for the writer or for
//! I/O: when no chunk is free, the record is counted as lost, per thread
//! and family, and the writer later turns the count into a `gaps` row.
//!
//! Summary families may take any free chunk. Detail families are
//! admitted only while more than `reserve` chunks are free, checked for
//! every detail record, not only when a thread takes a chunk: a thread's
//! chunk holds every family it records, so a thread that took a reserve
//! chunk for a tick would otherwise fill it with allocations. A
//! backed-up writer therefore sheds spans and allocations, and the
//! reserve stays for ticks and turns.

use super::packet::{self, Family, Record};
use super::{Detail, Ending};
use std::cell::{Cell, RefCell};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

pub(crate) const CHUNK_BYTES: usize = 64 * 1024;
/// Chunks only summary families may take.
pub(crate) const RESERVE: usize = 8;
pub(crate) const FAMILIES: usize = Family::ALL.len();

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

/// Records of one family a thread could not place.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Loss {
    pub(crate) lost: u64,
    /// `work::ticks()` of the first and last loss.
    pub(crate) first: u64,
    pub(crate) last: u64,
}

impl Loss {
    fn add(&mut self, count: u64, at: u64) {
        if self.lost == 0 {
            self.first = at;
        }
        self.lost += count;
        self.last = at;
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
    /// For `thread_samples`; `None` when Windows would not open it.
    pub(crate) handle: Option<os::ThreadHandle>,
    /// Losses not yet written as gaps. Locked only on the loss path.
    losses: Mutex<[Loss; FAMILIES]>,
    /// Records in the thread's current, unsubmitted chunk, by family, so
    /// a stop that cannot reach that chunk can still count it as lost.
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
            handle: os::ThreadHandle::open_current(),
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

    /// Whether the `threads` row needs writing; clears the flag.
    pub(crate) fn take_dirty(&self) -> bool {
        self.dirty.swap(false, Ordering::AcqRel)
    }

    fn lose(&self, family: Family, count: u64, at: u64) {
        lock(&self.losses)[family as usize].add(count, at);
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

struct Pool {
    free: Vec<Chunk>,
    /// Chunks created so far, at most `Shared::chunks`.
    allocated: usize,
    ready: Vec<Chunk>,
    /// Set by the writer's final drain; later submissions are refused.
    closed: bool,
    stop: Option<Stop>,
}

/// One session's pool and thread registry.
pub(crate) struct Shared {
    pub(crate) generation: u64,
    pub(crate) chunks: usize,
    pub(crate) reserve: usize,
    pool: Mutex<Pool>,
    wake: Condvar,
    threads: Mutex<Vec<Arc<ThreadEntry>>>,
    next_thread: AtomicU32,
    omitted: [AtomicU64; FAMILIES],
    high_water: AtomicUsize,
    /// Chunks a thread could take (free, or not yet allocated), read
    /// without the lock by every detail record. Written only under the pool lock, so its own cache line
    /// keeps those writes from slowing the counters around it.
    free: Padded,
}

#[repr(align(64))]
struct Padded(AtomicUsize);

impl Shared {
    /// A pool of `chunks` chunks, `reserve` of them for summary families.
    pub(crate) fn new(chunks: usize, reserve: usize) -> Shared {
        static GENERATIONS: AtomicU64 = AtomicU64::new(1);
        let chunks = chunks.max(1);
        Shared {
            generation: GENERATIONS.fetch_add(1, Ordering::Relaxed),
            chunks,
            reserve: reserve.min(chunks / 2),
            pool: Mutex::new(Pool {
                free: Vec::new(),
                allocated: 0,
                ready: Vec::new(),
                closed: false,
                stop: None,
            }),
            wake: Condvar::new(),
            threads: Mutex::new(Vec::new()),
            next_thread: AtomicU32::new(1),
            omitted: [const { AtomicU64::new(0) }; FAMILIES],
            high_water: AtomicUsize::new(0),
            free: Padded(AtomicUsize::new(chunks)),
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

    /// The most chunks ever out of the free list at once.
    pub(crate) fn high_water(&self) -> usize {
        self.high_water.load(Ordering::Relaxed)
    }

    fn lose(&self, entry: Option<&ThreadEntry>, family: Family) {
        self.omitted[family as usize].fetch_add(1, Ordering::Relaxed);
        if let Some(entry) = entry {
            entry.lose(family, 1, crate::work::ticks());
        }
    }

    /// Hand in a full chunk (if any) and, when `want` is given, take a
    /// free one for a record of that detail. Returns whether the full
    /// chunk was accepted.
    fn swap(&self, full: Option<Chunk>, want: Option<Detail>) -> (bool, Option<Chunk>) {
        let mut pool = lock(&self.pool);
        let accepted = match full {
            Some(chunk) if !pool.closed => {
                pool.ready.push(chunk);
                self.wake.notify_one();
                true
            }
            Some(_) => false,
            None => true,
        };
        let Some(detail) = want.filter(|_| !pool.closed) else {
            return (accepted, None);
        };
        let floor = if detail == Detail::Summary {
            0
        } else {
            self.reserve
        };
        if self.available(&pool) <= floor {
            return (accepted, None);
        }
        let fresh = pool.free.pop();
        if fresh.is_none() {
            pool.allocated += 1;
        }
        self.free.0.store(self.available(&pool), Ordering::Relaxed);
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

    /// Chunks holding records not yet written: queued for the writer,
    /// being written, or held by producer threads.
    pub(crate) fn in_use(&self) -> usize {
        let pool = lock(&self.pool);
        pool.allocated - pool.free.len()
    }

    /// Hand in a chunk without taking another.
    fn submit(&self, chunk: Chunk) -> bool {
        self.swap(Some(chunk), None).0
    }

    /// Writer: wait up to `timeout` for ready chunks or a stop request.
    pub(crate) fn wait(&self, timeout: Duration) -> (Vec<Chunk>, Option<Stop>) {
        let mut pool = lock(&self.pool);
        if pool.ready.is_empty() && pool.stop.is_none() {
            pool = self
                .wake
                .wait_timeout(pool, timeout)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        (std::mem::take(&mut pool.ready), pool.stop)
    }

    /// Writer: refuse further chunks and take the last ready ones.
    pub(crate) fn close(&self) -> Vec<Chunk> {
        let mut pool = lock(&self.pool);
        pool.closed = true;
        std::mem::take(&mut pool.ready)
    }

    /// Writer: return written chunks to the free list.
    pub(crate) fn recycle(&self, chunks: Vec<Chunk>) {
        let mut pool = lock(&self.pool);
        for mut chunk in chunks {
            chunk.len = 0;
            chunk.thread = 0;
            pool.free.push(chunk);
        }
        self.free.0.store(self.available(&pool), Ordering::Relaxed);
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

    fn emit(&mut self, record: &Record, family: Family) {
        let generation = GENERATION.load(Ordering::Acquire);
        if generation != self.generation {
            self.attach(generation);
        }
        let (Some(shared), Some(entry)) = (&self.shared, &self.entry) else {
            return;
        };
        // The reserve is for summaries, even in this thread's own chunk.
        if family.detail() != Detail::Summary
            && shared.free.0.load(Ordering::Relaxed) <= shared.reserve
        {
            shared.lose(Some(entry), family);
            return;
        }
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
        let (accepted, fresh) = shared.swap(full, Some(family.detail()));
        if accepted {
            clear_pending(entry, &mut self.counts);
        }
        let Some(mut fresh) = fresh else {
            shared.lose(Some(entry), family);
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
            None => shared.lose(Some(entry), family),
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

/// Encode `record` into this thread's chunk, or count it as lost.
pub(crate) fn emit(record: &Record) {
    let family = record.family();
    let placed = LOCAL.try_with(|local| match local.try_borrow_mut() {
        Ok(mut local) => {
            local.emit(record, family);
            true
        }
        Err(_) => false,
    });
    if placed != Ok(true) {
        // Re-entered from inside an emit, or during thread exit.
        if let Some(shared) = lock(&CURRENT).as_ref() {
            shared.lose(None, family);
        }
    }
}

/// Hand this thread's partly filled chunk to the writer.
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

    impl Drop for ThreadHandle {
        fn drop(&mut self) {
            #[cfg(windows)]
            // SAFETY: The handle is open and closed once.
            unsafe {
                CloseHandle(self.raw)
            };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::observe::packet::{SpanRecord, SpecStep, Tick};

    fn span(n: u64) -> Record {
        Record::Span(SpanRecord {
            span: crate::work::Span::Apply,
            start: n,
            end: n + 1,
            depth: 0,
            arg: n,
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

    /// A full pool sheds detail, keeps summaries in the reserve, and
    /// counts every record it refuses.
    #[test]
    fn a_full_pool_sheds_detail_first_and_counts_losses() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::new(10, RESERVE));
        install(shared.clone());
        let summary = std::thread::Builder::new()
            .name("observe-buffer-test".into())
            .spawn(move || {
                const SPANS: u64 = 20_000;
                for n in 0..SPANS {
                    emit(&span(n));
                }
                const TICKS: u64 = 50;
                for n in 0..TICKS {
                    emit(&Record::Tick(Tick {
                        id: n + 1,
                        ..Tick::default()
                    }));
                }
                // Too large for any chunk.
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
        let records = decode_all(&chunks);
        let placed_spans = records
            .iter()
            .filter(|record| record.family() == Family::Span)
            .count() as u64;
        let placed_ticks = records
            .iter()
            .filter(|record| record.family() == Family::Tick)
            .count() as u64;
        // Detail may use only the chunks above the reserve.
        assert!(placed_spans > 0 && placed_spans < spans);
        assert_eq!(placed_ticks, ticks, "summaries use the reserve");
        assert_eq!(shared.omitted(Family::Span), spans - placed_spans);
        assert_eq!(shared.omitted(Family::Tick), 0);
        assert_eq!(shared.omitted(Family::SpecStep), 1);

        let threads = shared.threads();
        assert_eq!(threads.len(), 1);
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
        }
    }

    /// One thread interleaving a flood of detail records with occasional
    /// summaries, under a writer that never drains: once the pool is down
    /// to its reserve, detail is refused even in the thread's own chunk,
    /// so every summary still lands.
    #[test]
    fn the_reserve_holds_summaries_even_in_a_mixed_chunk() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::new(12, RESERVE));
        install(shared.clone());
        const ROUNDS: u64 = 2_000;
        const DETAIL_PER_ROUND: u64 = 50;
        std::thread::spawn(|| {
            for round in 0..ROUNDS {
                for n in 0..DETAIL_PER_ROUND {
                    emit(&allocation(round * DETAIL_PER_ROUND + n));
                }
                emit(&Record::Tick(Tick {
                    id: round + 1,
                    ..Tick::default()
                }));
            }
            flush_current();
        })
        .join()
        .unwrap();
        uninstall(shared.generation);

        let records = decode_all(&shared.close());
        let placed = |family| records.iter().filter(|r| r.family() == family).count() as u64;
        assert_eq!(placed(Family::Tick), ROUNDS, "a summary was lost");
        assert_eq!(shared.omitted(Family::Tick), 0);
        let detail = ROUNDS * DETAIL_PER_ROUND;
        assert!(placed(Family::Allocation) > 0);
        assert!(
            shared.omitted(Family::Allocation) > 0,
            "the pool never filled"
        );
        assert_eq!(
            placed(Family::Allocation) + shared.omitted(Family::Allocation),
            detail
        );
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
        let shared = Arc::new(Shared::new(2_000, RESERVE));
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

    /// A thread that exits without flushing still hands in its chunk.
    #[test]
    fn an_exiting_thread_hands_in_its_chunk() {
        let _session = crate::observe::tests::session_lock();
        let shared = Arc::new(Shared::new(4, 0));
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
        let shared = Arc::new(Shared::new(4, 0));
        install(shared.clone());
        emit(&span(1));
        flush_current();
        uninstall(shared.generation);
        emit(&span(2));
        flush_current();
        assert_eq!(decode_all(&shared.close()).len(), 1);
    }
}
