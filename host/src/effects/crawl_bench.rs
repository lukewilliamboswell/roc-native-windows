//! The `crawl` benchmark: thousands of worker jobs that wait (plan §6, W1).
//!
//! Local only, never in CI (D26): it is an ignored test, run by
//! `blueprint run bench -- --io` (`scripts/bench.roc`), which passes its
//! parameters in the environment:
//!
//! - `CRAWL_N`: waiting jobs (default 1,000).
//! - `CRAWL_HOLD_MS`: how long they wait before the herd (default 10,000).
//! - `CRAWL_WAIT`: `block` waits by blocking the worker thread, which is
//!   all a job could do before workers could wait; `sleep` uses the wait
//!   primitive (`System.sleep!`'s path); `socket` opens a real loopback
//!   connection (`Win.Tcp`'s path, on N's port 47210) and waits for a line
//!   the server sends to every connection at the herd.
//!
//! It drives the worker coordinator the way the page does, from this
//! thread, which plays the UI thread with a 16 ms heartbeat, against Rust
//! job bodies that do what a crawler's job does before its first read:
//! allocate a few hundred KiB, free it, and wait. Beside them run
//! `cores - 1` spinning CPU jobs. Phases: baseline, single wakes on an
//! idle pool, ramp, hold (with single wakes beside the spinners), herd
//! (all wake at once), and cancel-all of a second batch. It prints one
//! `crawl-result` line of `key=value` pairs that the script turns into the
//! table in `docs/contributing.adoc#crawl-benchmark`.

use super::preempt::{self, JobBody};
use super::worker_coordinator::{BodyMaker, WorkerCoordinator};
use super::workers::{JobCallResult, JobRequest};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const HEARTBEAT: Duration = Duration::from_millis(16);
const SCRATCH_BYTES: usize = 300 << 10;
/// Single wakes measured per phase: one job sleeps this many times, one
/// sleep at a time.
const SINGLE_WAKES: u32 = 200;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum WaitHow {
    Block,
    Sleep,
    Socket,
}

/// The loopback port of the `socket` wait (N's range).
const SOCKET_PORT: u16 = 47210;

/// The `socket` wait's server: it accepts every connection and, at the
/// herd, sends a line to each one accepted so far. Later connections (the
/// cancel-all batch) hear nothing.
fn line_server(herd_at: Instant) -> Arc<Mutex<Vec<std::net::TcpStream>>> {
    use std::io::Write;
    let listener =
        std::net::TcpListener::bind(("127.0.0.1", SOCKET_PORT)).expect("the crawl port is free");
    let held = Arc::new(Mutex::new(Vec::new()));
    let accepted = Arc::clone(&held);
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            accepted.lock().unwrap().push(stream);
        }
    });
    let herd = Arc::clone(&held);
    std::thread::spawn(move || {
        std::thread::sleep(herd_at.saturating_duration_since(Instant::now()));
        for mut stream in herd.lock().unwrap().iter() {
            let _ = stream.write_all(b"go\n");
        }
    });
    held
}

struct Shared {
    how: WaitHow,
    /// Wake latencies in microseconds: resume time minus the deadline.
    latencies: Mutex<Vec<u64>>,
    /// The single-wake job's latencies, in microseconds.
    single: Mutex<Vec<u64>>,
    resumed: AtomicUsize,
    spin_iterations: AtomicU64,
    spinning: AtomicBool,
}

struct Body<F: FnMut() + Send>(F);
impl<F: FnMut() + Send> JobBody for Body<F> {
    fn execute(&mut self) {
        (self.0)();
    }
}

fn env_u64(name: &str, default: u64) -> u64 {
    std::env::var(name)
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(default)
}

fn request(task: &str) -> JobRequest {
    JobRequest {
        task: task.to_owned(),
        input: vec![1],
        files: Vec::new(),
        prep: None,
        timeout: 0,
        finish_on_cancel: false,
        memory_expect_mib: 0,
        memory_limit_mib: 0,
        arrival_seq: 1,
        stream: None,
    }
}

/// Wait until `deadline` the way `how` says.
fn wait_until(how: WaitHow, deadline: Instant) {
    match how {
        WaitHow::Block => {
            // A blocking effect in chunks that notices a stop (Rule R5), as
            // today's synchronous effects do: it holds its thread and slot.
            preempt::host_call(|| {
                while !preempt::should_stop() {
                    let now = Instant::now();
                    if now >= deadline {
                        break;
                    }
                    std::thread::sleep((deadline - now).min(Duration::from_millis(10)));
                }
            });
        }
        WaitHow::Sleep => {
            // `System.sleep!`'s host side: park the fiber on the reactor.
            preempt::host_call(|| super::waits::sleep_until(deadline))
                .expect("the crawl waits on a worker job");
        }
        WaitHow::Socket => {
            // `Win.Tcp`'s host side: connect, and park on a zero-byte read
            // until the server's line arrives at the herd.
            assert!(
                preempt::host_call(|| super::tcp::crawl_read(SOCKET_PORT)),
                "the crawl's connection failed"
            );
        }
    }
}

fn waiter(shared: &Arc<Shared>, deadline: Instant) -> BodyMaker {
    let shared = Arc::clone(shared);
    BodyMaker::Closure(Arc::new(
        move |_req, slot: Arc<Mutex<Option<JobCallResult>>>| {
            let shared = Arc::clone(&shared);
            Box::new(Body(move || {
                // What a crawler's job does before its first read.
                // SAFETY: On a worker fiber with an active arena.
                unsafe {
                    let scratch = crate::roc_platform_abi::roc_alloc(SCRATCH_BYTES, 16);
                    scratch
                        .as_ptr()
                        .cast::<u8>()
                        .write_bytes(0x5A, SCRATCH_BYTES);
                    crate::roc_platform_abi::roc_dealloc(scratch.as_ptr(), 16);
                }
                preempt::enter_roc();
                wait_until(shared.how, deadline);
                let late = Instant::now().saturating_duration_since(deadline);
                shared
                    .latencies
                    .lock()
                    .unwrap()
                    .push(late.as_micros() as u64);
                shared.resumed.fetch_add(1, Ordering::AcqRel);
                *slot.lock().unwrap() = Some(Ok((vec![7], Vec::new())));
            }))
        },
    ))
}

/// One job that sleeps [`SINGLE_WAKES`] times, 1 to 5 ms each, so every
/// wake is the only one due: the plan's "one wake" latency.
fn single_waker(shared: &Arc<Shared>) -> BodyMaker {
    let shared = Arc::clone(shared);
    BodyMaker::Closure(Arc::new(
        move |_req, slot: Arc<Mutex<Option<JobCallResult>>>| {
            let shared = Arc::clone(&shared);
            Box::new(Body(move || {
                preempt::enter_roc();
                for i in 0..SINGLE_WAKES {
                    let deadline = Instant::now() + Duration::from_millis(u64::from(i % 5 + 1));
                    wait_until(shared.how, deadline);
                    let late = Instant::now().saturating_duration_since(deadline);
                    shared.single.lock().unwrap().push(late.as_micros() as u64);
                }
                *slot.lock().unwrap() = Some(Ok((vec![1], Vec::new())));
            }))
        },
    ))
}

fn spinner(shared: &Arc<Shared>) -> BodyMaker {
    let shared = Arc::clone(shared);
    BodyMaker::Closure(Arc::new(
        move |_req, slot: Arc<Mutex<Option<JobCallResult>>>| {
            let shared = Arc::clone(&shared);
            Box::new(Body(move || {
                preempt::enter_roc();
                let mut local = 0u64;
                while shared.spinning.load(Ordering::Relaxed) {
                    for _ in 0..10_000 {
                        local = std::hint::black_box(local.wrapping_add(1));
                    }
                    shared.spin_iterations.fetch_add(1, Ordering::Relaxed);
                }
                *slot.lock().unwrap() = Some(Ok((vec![local as u8], Vec::new())));
            }))
        },
    ))
}

fn private_bytes() -> u64 {
    use windows_sys::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS, PROCESS_MEMORY_COUNTERS_EX,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    let mut counters = PROCESS_MEMORY_COUNTERS_EX {
        cb: size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32,
        ..Default::default()
    };
    // SAFETY: The record is writable and its size is passed with it.
    let ok = unsafe {
        K32GetProcessMemoryInfo(
            GetCurrentProcess(),
            (&raw mut counters).cast::<PROCESS_MEMORY_COUNTERS>(),
            counters.cb,
        )
    };
    if ok != 0 {
        counters.PrivateUsage as u64
    } else {
        0
    }
}

fn handle_count() -> u32 {
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, GetProcessHandleCount};
    let mut count = 0;
    // SAFETY: `count` is writable; the pseudo-handle names this process.
    unsafe { GetProcessHandleCount(GetCurrentProcess(), &mut count) };
    count
}

/// Process CPU time (user + kernel) in nanoseconds.
fn cpu_ns() -> u64 {
    use windows_sys::Win32::Foundation::FILETIME;
    use windows_sys::Win32::System::Threading::{GetCurrentProcess, GetProcessTimes};
    let mut times = [FILETIME::default(); 4];
    // SAFETY: Four writable FILETIMEs; the pseudo-handle names this process.
    unsafe {
        let [create, exit, kernel, user] = &mut times;
        GetProcessTimes(GetCurrentProcess(), create, exit, kernel, user);
    }
    let ticks = |t: FILETIME| (u64::from(t.dwHighDateTime) << 32) | u64::from(t.dwLowDateTime);
    (ticks(times[2]) + ticks(times[3])) * 100
}

/// The page's side: a coordinator polled on a 16 ms heartbeat, recording
/// how late each beat was.
struct Ui {
    coord: WorkerCoordinator,
    next_beat: Instant,
    lateness_us: Vec<u64>,
    finished: usize,
}

impl Ui {
    fn beat(&mut self) {
        let now = Instant::now();
        if now < self.next_beat {
            std::thread::sleep(self.next_beat - now);
        }
        let late = Instant::now().saturating_duration_since(self.next_beat);
        self.lateness_us.push(late.as_micros() as u64);
        self.finished += self.coord.poll().len();
        self.next_beat += HEARTBEAT;
        if self.next_beat < Instant::now() {
            self.next_beat = Instant::now() + HEARTBEAT;
        }
    }

    fn beat_for(&mut self, span: Duration) {
        let end = Instant::now() + span;
        while Instant::now() < end {
            self.beat();
        }
    }
}

/// Run the single-wake job to its end, beating meanwhile, and record its
/// latencies under `key`.
fn single_wakes(
    ui: &mut Ui,
    shared: &Arc<Shared>,
    id: u32,
    key: &str,
    put: &mut impl FnMut(&str, String),
) {
    // Single wakes measure the sleep primitive's latency; a `socket` wait
    // has no deadline to be late for, and no server yet to dial.
    if shared.how == WaitHow::Socket {
        return;
    }
    shared.single.lock().unwrap().clear();
    let before = ui.finished;
    if !ui.coord.submit(id, request("single"), single_waker(shared)) {
        put(&format!("{key}_refused"), "true".into());
        return;
    }
    let until = Instant::now() + Duration::from_secs(60);
    while ui.finished == before && Instant::now() < until {
        ui.beat();
    }
    let mut lat = shared.single.lock().unwrap().clone();
    for (name, p) in [("p50", 0.5), ("p99", 0.99), ("max", 1.0)] {
        put(
            &format!("{key}_{name}_ms"),
            format!("{:.2}", percentile(&mut lat, p) as f64 / 1e3),
        );
    }
}

fn percentile(values: &mut [u64], p: f64) -> u64 {
    if values.is_empty() {
        return 0;
    }
    values.sort_unstable();
    let index = ((values.len() as f64 - 1.0) * p).round() as usize;
    values[index]
}

#[test]
#[ignore = "local benchmark (D26): blueprint run bench -- --io"]
fn crawl_benchmark() {
    let n = env_u64("CRAWL_N", 1_000) as u32;
    let hold = Duration::from_millis(env_u64("CRAWL_HOLD_MS", 10_000));
    let how = match std::env::var("CRAWL_WAIT").as_deref() {
        Ok("block") => WaitHow::Block,
        Ok("socket") => WaitHow::Socket,
        _ => WaitHow::Sleep,
    };
    let cores = std::thread::available_parallelism().map_or(4, usize::from);
    let threads = cores
        .saturating_sub(1)
        .clamp(1, preempt::MAX_WORKER_THREADS);
    let spinners = threads as u32;
    let shared = Arc::new(Shared {
        how,
        latencies: Mutex::new(Vec::new()),
        single: Mutex::new(Vec::new()),
        resumed: AtomicUsize::new(0),
        spin_iterations: AtomicU64::new(0),
        spinning: AtomicBool::new(true),
    });
    let coord = WorkerCoordinator::new(0, threads, false);
    let mut ui = Ui {
        coord,
        next_beat: Instant::now(),
        lateness_us: Vec::new(),
        finished: 0,
    };
    let mut next_id = 1u32;
    let mut out = Vec::<(String, String)>::new();
    let mut put = |k: &str, v: String| out.push((k.to_owned(), v));
    put("n", n.to_string());
    put("wait", format!("{how:?}").to_lowercase());
    put("threads", threads.to_string());

    // Baseline: spinners alone.
    for _ in 0..spinners {
        assert!(ui.coord.submit(next_id, request("spin"), spinner(&shared)));
        next_id += 1;
    }
    ui.beat_for(Duration::from_millis(500));
    let s0 = shared.spin_iterations.load(Ordering::Relaxed);
    ui.beat_for(Duration::from_secs(2));
    let baseline_rate = (shared.spin_iterations.load(Ordering::Relaxed) - s0) as f64 / 2.0;
    shared.spinning.store(false, Ordering::Release);
    while ui.finished < spinners as usize {
        ui.beat();
    }
    // One wake at a time, on an idle pool.
    single_wakes(&mut ui, &shared, next_id, "single_idle", &mut put);
    next_id += 1;
    let memory_before = private_bytes();
    let handles_before = handle_count();

    // Ramp: N waiters in one turn, all due at one instant (the herd).
    let ramp_start = Instant::now();
    let herd_at = ramp_start + hold;
    let server = (how == WaitHow::Socket).then(|| line_server(herd_at));
    let mut refused = 0u32;
    for _ in 0..n {
        if !ui
            .coord
            .submit(next_id, request("crawl"), waiter(&shared, herd_at))
        {
            refused += 1;
        }
        next_id += 1;
    }
    let ramp_ms = ramp_start.elapsed().as_secs_f64() * 1e3;
    put("refused", refused.to_string());
    put("ramp_ui_ms", format!("{ramp_ms:.1}"));

    // Hold, first part: waiters only. Memory, handles and CPU.
    let settle = (hold / 3).min(Duration::from_secs(3));
    ui.beat_for(settle);
    let cap = ui.coord.capacity();
    // Blocking waiters run; parked ones wait on the outside world.
    let waiting = cap.running + cap.waiting_io;
    let c0 = cpu_ns();
    let t0 = Instant::now();
    ui.beat_for(Duration::from_secs(1));
    let idle_cpu = (cpu_ns() - c0) as f64 / t0.elapsed().as_nanos() as f64;
    let memory_hold = private_bytes();
    put("waiting", waiting.to_string());
    put(
        "kib_per_waiter",
        format!(
            "{:.1}",
            memory_hold.saturating_sub(memory_before) as f64 / 1024.0 / f64::from(waiting.max(1))
        ),
    );
    put(
        "handles_delta",
        (i64::from(handle_count()) - i64::from(handles_before)).to_string(),
    );
    put("idle_cpu_pct_of_core", format!("{:.2}", idle_cpu * 100.0));

    // Hold, second part: spinners beside the waiters.
    shared.spinning.store(true, Ordering::Release);
    let spin_base = ui.finished;
    let mut spinners_accepted = 0u32;
    for _ in 0..spinners {
        if ui.coord.submit(next_id, request("spin"), spinner(&shared)) {
            spinners_accepted += 1;
        }
        next_id += 1;
    }
    put(
        "spinners_refused",
        (spinners - spinners_accepted).to_string(),
    );
    // One wake at a time with every worker busy.
    single_wakes(&mut ui, &shared, next_id, "single_busy", &mut put);
    next_id += 1;
    let until_herd = herd_at.saturating_duration_since(Instant::now());
    let window = until_herd.saturating_sub(Duration::from_millis(200));
    ui.beat_for(window.min(Duration::from_millis(500)));
    let s1 = shared.spin_iterations.load(Ordering::Relaxed);
    let t1 = Instant::now();
    let measure = herd_at.saturating_duration_since(Instant::now());
    ui.beat_for(measure);
    let hold_rate =
        (shared.spin_iterations.load(Ordering::Relaxed) - s1) as f64 / t1.elapsed().as_secs_f64();
    put(
        "cpu_throughput_hold_pct",
        format!("{:.1}", hold_rate / baseline_rate * 100.0),
    );

    // Herd: everything wakes at once.
    let s2 = shared.spin_iterations.load(Ordering::Relaxed);
    let t2 = Instant::now();
    let herd_deadline = Instant::now() + Duration::from_secs(120);
    let accepted = (n - refused) as usize;
    while shared.resumed.load(Ordering::Acquire) < accepted && Instant::now() < herd_deadline {
        ui.beat();
    }
    let herd_s = t2.elapsed().as_secs_f64();
    let herd_rate = (shared.spin_iterations.load(Ordering::Relaxed) - s2) as f64 / herd_s.max(1e-3);
    put(
        "herd_resumed",
        shared.resumed.load(Ordering::Acquire).to_string(),
    );
    put("herd_ms", format!("{:.1}", herd_s * 1e3));
    put(
        "cpu_throughput_herd_pct",
        format!("{:.1}", herd_rate / baseline_rate * 100.0),
    );
    let mut lat = shared.latencies.lock().unwrap().clone();
    put(
        "wake_p50_ms",
        format!("{:.2}", percentile(&mut lat, 0.5) as f64 / 1e3),
    );
    put(
        "wake_p99_ms",
        format!("{:.2}", percentile(&mut lat, 0.99) as f64 / 1e3),
    );
    put(
        "wake_max_ms",
        format!("{:.2}", percentile(&mut lat, 1.0) as f64 / 1e3),
    );
    shared.spinning.store(false, Ordering::Release);
    let drain = Instant::now() + Duration::from_secs(120);
    while ui.finished < spin_base + spinners_accepted as usize + accepted && Instant::now() < drain
    {
        ui.beat();
    }

    // Cancel all: a second batch, waiting far into the future.
    let memory_before_cancel = private_bytes();
    let far = Instant::now() + Duration::from_secs(3600);
    let batch: Vec<u32> = (0..n)
        .filter_map(|_| {
            let id = next_id;
            next_id += 1;
            ui.coord
                .submit(id, request("crawl"), waiter(&shared, far))
                .then_some(id)
        })
        .collect();
    ui.beat_for(settle);
    let cancel_start = Instant::now();
    for &id in &batch {
        ui.coord.cancel(id);
    }
    let cancel_ui_ms = cancel_start.elapsed().as_secs_f64() * 1e3;
    let cancel_deadline = Instant::now() + Duration::from_secs(60);
    while !ui.coord.work_done() && Instant::now() < cancel_deadline {
        ui.beat();
    }
    let cancel_all_ms = cancel_start.elapsed().as_secs_f64() * 1e3;
    ui.beat_for(Duration::from_millis(200));
    put("cancel_ui_ms", format!("{cancel_ui_ms:.1}"));
    put("cancel_all_ms", format!("{cancel_all_ms:.1}"));
    put("cancel_done", ui.coord.work_done().to_string());
    if how == WaitHow::Socket {
        // Count the heap, not the process's handles (plan section 8).
        let until = Instant::now() + Duration::from_secs(10);
        while super::tcp::live_connections() != 0 && Instant::now() < until {
            ui.beat();
        }
        put(
            "connections_live",
            super::tcp::live_connections().to_string(),
        );
    }
    drop(server);
    put(
        "memory_after_cancel_pct",
        format!(
            "{:.1}",
            (private_bytes() as f64 - memory_before_cancel as f64) / memory_before_cancel as f64
                * 100.0
        ),
    );

    let mut beats = std::mem::take(&mut ui.lateness_us);
    put(
        "heartbeat_p99_ms",
        format!("{:.2}", percentile(&mut beats, 0.99) as f64 / 1e3),
    );
    put(
        "heartbeat_max_ms",
        format!("{:.2}", percentile(&mut beats, 1.0) as f64 / 1e3),
    );

    let line: Vec<String> = out.iter().map(|(k, v)| format!("{k}={v}")).collect();
    println!("crawl-result {}", line.join(" "));
}
