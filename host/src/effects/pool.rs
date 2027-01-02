//! The threads effect jobs run on. A thread that finishes a job waits a
//! short while for the next one before it exits, so a stream of jobs runs
//! on about as many threads as were busy at once instead of one new thread
//! (and one new 8 MiB stack reservation, `threads` row and sampling handle
//! in the observatory) per job.

use std::collections::VecDeque;
use std::io;
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

/// How long an idle thread waits for another job. Long enough to carry a
/// burst of superseded Roc requests from one keystroke to the next; short
/// enough that the stack pages a deep job touched are soon given back.
const IDLE: Duration = Duration::from_secs(5);
/// Roc worker calls recurse deeply; the main thread gets the same.
const STACK: usize = 8 << 20;

type Task = Box<dyn FnOnce() + Send>;

#[derive(Default)]
struct State {
    tasks: VecDeque<Task>,
    /// Threads waiting for a task.
    idle: usize,
    /// Threads alive, busy or idle.
    threads: usize,
    closed: bool,
}

#[derive(Default)]
struct Shared {
    state: Mutex<State>,
    ready: Condvar,
}

impl Shared {
    fn lock(&self) -> MutexGuard<'_, State> {
        // A task runs outside the lock, so a panic cannot leave it torn.
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

pub(super) struct Pool {
    shared: Arc<Shared>,
    start: fn(),
}

impl Pool {
    /// `start` runs once on each new thread, before its first task.
    pub(super) fn new(start: fn()) -> Self {
        Self {
            shared: Arc::default(),
            start,
        }
    }

    /// Run `task` on an idle thread, or on a new one when every thread is
    /// busy or already promised a task.
    pub(super) fn run(&self, task: impl FnOnce() + Send + 'static) -> io::Result<()> {
        let mut state = self.shared.lock();
        if state.idle > state.tasks.len() {
            state.tasks.push_back(Box::new(task));
            drop(state);
            self.shared.ready.notify_one();
            return Ok(());
        }
        state.threads += 1;
        drop(state);
        let shared = Arc::clone(&self.shared);
        let start = self.start;
        let spawned = std::thread::Builder::new()
            .name("roc-effect".into())
            .stack_size(STACK)
            .spawn(move || {
                // Counted out however the thread ends, a panicking task too.
                let _alive = Alive(&shared);
                start();
                task();
                crate::observe::flush_thread();
                serve(&shared);
            });
        if let Err(error) = spawned {
            self.shared.lock().threads -= 1;
            return Err(error);
        }
        Ok(())
    }

    #[cfg(test)]
    pub(super) fn threads(&self) -> usize {
        self.shared.lock().threads
    }
}

impl Drop for Pool {
    /// Idle threads exit now; busy ones exit when their task returns.
    fn drop(&mut self) {
        self.shared.lock().closed = true;
        self.shared.ready.notify_all();
    }
}

struct Alive<'a>(&'a Shared);

impl Drop for Alive<'_> {
    fn drop(&mut self) {
        self.0.lock().threads -= 1;
    }
}

fn serve(shared: &Shared) {
    let mut state = shared.lock();
    loop {
        if let Some(task) = state.tasks.pop_front() {
            drop(state);
            task();
            crate::observe::flush_thread();
            state = shared.lock();
            continue;
        }
        if state.closed {
            return;
        }
        state.idle += 1;
        let (next, waited) = shared
            .ready
            .wait_timeout(state, IDLE)
            .unwrap_or_else(PoisonError::into_inner);
        state = next;
        state.idle -= 1;
        if waited.timed_out() && state.tasks.is_empty() {
            return;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;
    use std::sync::mpsc;
    use std::time::Instant;

    fn wait_for(pool: &Pool, threads: usize) {
        let deadline = Instant::now() + Duration::from_secs(5);
        while pool.threads() != threads && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(1));
        }
        assert_eq!(pool.threads(), threads);
    }

    #[test]
    fn sequential_tasks_reuse_one_thread() {
        let pool = Pool::new(|| {});
        let (send, receive) = mpsc::channel();
        let mut seen = HashSet::new();
        for _ in 0..50 {
            let send = send.clone();
            pool.run(move || send.send(std::thread::current().id()).unwrap())
                .unwrap();
            seen.insert(receive.recv().unwrap());
            // The thread is idle once it waits; hand it the next task.
            let deadline = Instant::now() + Duration::from_secs(5);
            while pool.shared.lock().idle == 0 && Instant::now() < deadline {
                std::thread::yield_now();
            }
        }
        assert_eq!(seen.len(), 1);
        drop(pool);
    }

    #[test]
    fn busy_threads_grow_the_pool_and_dropping_it_ends_idle_ones() {
        let pool = Pool::new(|| {});
        let gate = Arc::new((Mutex::new(false), Condvar::new()));
        for _ in 0..4 {
            let gate = Arc::clone(&gate);
            pool.run(move || {
                let (open, opened) = &*gate;
                let open = open.lock().unwrap();
                drop(opened.wait_while(open, |open| !*open).unwrap());
            })
            .unwrap();
        }
        assert_eq!(pool.threads(), 4);
        *gate.0.lock().unwrap() = true;
        gate.1.notify_all();
        let shared = Arc::clone(&pool.shared);
        drop(pool);
        let deadline = Instant::now() + Duration::from_secs(5);
        while shared.lock().threads != 0 && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(1));
        }
        assert_eq!(shared.lock().threads, 0);
    }

    #[test]
    fn a_panicking_task_gives_back_its_thread() {
        let pool = Pool::new(|| {});
        pool.run(|| panic!("simulated task panic")).unwrap();
        wait_for(&pool, 0);
        let (send, receive) = mpsc::channel();
        pool.run(move || send.send(7).unwrap()).unwrap();
        assert_eq!(receive.recv_timeout(Duration::from_secs(5)), Ok(7));
    }
}
