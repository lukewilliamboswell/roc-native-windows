//! The `roc-observe-sampler` thread: samples the process every 100 ms.
//!
//! Sampling is its own thread so that a writer busy with a backlog cannot
//! leave a hole in `samples`: the sampler only reads counters and queues
//! the sample, and the writer inserts every queued sample at the start of
//! its next transaction, with the time it was taken. A sample says where
//! the process's private bytes are: the live Roc heap, the recorder's own
//! buffers and what is still waiting in them, and how many threads that
//! recorded are still running. The sampler also notices threads that have
//! exited, takes their final CPU times and closes their handles.

use super::buffer::{Sample, Shared};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread::JoinHandle;
use std::time::Duration;

pub(crate) const EVERY: Duration = Duration::from_millis(100);

/// Take one sample now. Threads found to have exited get their final
/// times in this sample, then lose their handles.
pub(crate) fn take(shared: &Shared) -> Sample {
    use std::sync::atomic::Ordering::Relaxed;
    let at = crate::work::ticks();
    let (gdi_handles, user_handles) = crate::native::gui_handles();
    let (working_set, private_bytes) = memory();
    let gauges = &super::GAUGES;
    let (roc_live_bytes, roc_peak_bytes) = super::roc_heap();
    let (recorder_bytes, backlog_bytes) = shared.memory();
    let mut threads = Vec::new();
    let mut threads_live = 0;
    for entry in shared.threads() {
        if let Some((user, kernel, running)) = entry.cpu_ns() {
            threads.push((entry.id, user, kernel));
            if running {
                threads_live += 1;
            } else {
                entry.exited(at);
            }
        }
    }
    Sample {
        at,
        gdi_handles,
        user_handles,
        working_set,
        private_bytes,
        effects_queued: gauges.effects_queued.load(Relaxed),
        workers_running: gauges.workers_running.load(Relaxed),
        raster_backlog: gauges.raster_backlog.load(Relaxed),
        storage_queued: gauges.storage_queued.load(Relaxed),
        roc_live_bytes,
        roc_peak_bytes,
        threads_live,
        recorder_bytes: recorder_bytes as u64,
        backlog_bytes: backlog_bytes as u64,
        threads,
    }
}

/// A running sampler, stopped when dropped.
pub(crate) struct Sampler {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl Sampler {
    pub(crate) fn spawn(shared: Arc<Shared>) -> Result<Sampler, String> {
        let stop = Arc::new(AtomicBool::new(false));
        let stopping = stop.clone();
        let thread = std::thread::Builder::new()
            .name("roc-observe-sampler".into())
            .spawn(move || {
                // Above the app's threads, so a busy app cannot starve it;
                // a sample costs microseconds.
                set_priority_above_normal();
                let mut next = std::time::Instant::now();
                while !stopping.load(Ordering::Acquire) {
                    shared.queue_sample(take(&shared));
                    next += EVERY;
                    let now = std::time::Instant::now();
                    if next < now {
                        // Fell behind (a suspended process): skip ahead.
                        next = now + EVERY;
                    }
                    std::thread::park_timeout(next - now);
                }
            })
            .map_err(|error| format!("start the sampler thread: {error}"))?;
        Ok(Sampler {
            stop,
            thread: Some(thread),
        })
    }
}

impl Drop for Sampler {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(thread) = self.thread.take() {
            thread.thread().unpark();
            let _ = thread.join();
        }
    }
}

fn set_priority_above_normal() {
    use windows_sys::Win32::System::Threading::{
        GetCurrentThread, SetThreadPriority, THREAD_PRIORITY_ABOVE_NORMAL,
    };
    // SAFETY: The pseudo-handle names this thread.
    unsafe { SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_ABOVE_NORMAL) };
}

/// Working set and private bytes, or zeros when Windows will not say.
fn memory() -> (u64, u64) {
    use windows_sys::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS, PROCESS_MEMORY_COUNTERS_EX,
    };
    use windows_sys::Win32::System::Threading::GetCurrentProcess;
    let mut counters = PROCESS_MEMORY_COUNTERS_EX {
        cb: size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32,
        ..Default::default()
    };
    // SAFETY: The record is writable, its size is passed with it, and the
    // _EX layout begins with PROCESS_MEMORY_COUNTERS.
    let ok = unsafe {
        K32GetProcessMemoryInfo(
            GetCurrentProcess(),
            (&raw mut counters).cast::<PROCESS_MEMORY_COUNTERS>(),
            counters.cb,
        )
    };
    if ok != 0 {
        (counters.WorkingSetSize as u64, counters.PrivateUsage as u64)
    } else {
        (0, 0)
    }
}
