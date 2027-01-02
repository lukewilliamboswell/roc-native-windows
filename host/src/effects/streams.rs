//! Streaming tasks: the shell around `host_scheduler::stream`, the pure
//! delivery queue.
//!
//! A streaming request is a worker request of service kind
//! [`STREAM_KIND`]. Its jobs run like any other; the Roc worker runtime
//! pulls the app's `Stream` one item at a time inside the job and hands each
//! update to the hosted call `roc_stream_emit`, which queues it in the
//! request's [`Channel`]. When the buffer is full the job waits through the
//! wait primitive (`host_reactor::wait`), holding no worker thread and no
//! admission slot. The page's pump takes the queue in `Effects::poll`: each
//! update is a non-final service frame, [`UPDATE_TAG`], and so its own Roc
//! turn; the job's final answer follows them.
//!
//! What the queue holds lives on the host heap, never in the job's arena or
//! on its fiber: a stop can delete both while the job waits.

use super::preempt;
use super::reactor::Waiter;
use super::workers::{self, job_effect};
use crate::abi::RocList;
use crate::wire::service_answer;
use host_policy::context::{Effect, WrongContext};
use host_reactor::wait::WakeCause;
pub(crate) use host_scheduler::stream::Keep;
use host_scheduler::stream::{Arm, Delivery, Emit, Limits};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

/// The service kind of a streaming worker request (service kinds 184-191).
/// Its payload is a keep byte (0 every update, 1 the latest) and then a
/// worker request's.
pub(crate) const STREAM_KIND: u16 = 184;

/// The answer tag of one update, a non-final frame whose body is the
/// update's bytes (R's answer tags 192-207).
pub(crate) const UPDATE_TAG: u16 = 192;

/// `roc_stream_emit` from a job that is not a stream's (R's job effect
/// answers 144-159): a contract violation.
const NOT_A_STREAM: u8 = 144;

/// `roc_stream_emit` of an update past the byte bound, followed by the
/// bound (u32): a contract violation.
const TOO_LARGE: u8 = 145;

struct Inner {
    id: u64,
    delivery: Delivery,
    waiter: Option<Waiter>,
}

/// One streaming request's delivery queue, shared by its jobs' emits and
/// the page's pump.
pub(crate) struct Channel(Mutex<Inner>);

impl Channel {
    pub(crate) fn open(id: u64, keep: Keep, limits: Limits) -> Arc<Self> {
        crate::observe::emit_transition_snapshot(
            "stream_delivery",
            &format!("stream-{id}"),
            format!("{} {} 0 0 -1 0", limits.updates, limits.bytes),
        );
        Arc::new(Self(Mutex::new(Inner {
            id,
            delivery: Delivery::new(keep, limits),
            waiter: None,
        })))
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The pump's take: the updates to deliver, in order, after waking a
    /// producer the take made room for.
    fn take(&self) -> Vec<Vec<u8>> {
        let (id, taken, waiter) = {
            let mut inner = self.lock();
            let id = inner.id;
            let taken = inner.delivery.take();
            let waiter = if taken.wake {
                inner.waiter.take()
            } else {
                None
            };
            (id, taken, waiter)
        };
        if !taken.updates.is_empty() {
            let bytes: usize = taken.updates.iter().map(Vec::len).sum();
            crate::observe::emit_transition_step(
                "stream_delivery",
                &format!("stream-{id}"),
                "take",
                format!("{} {bytes}", taken.updates.len()),
            );
        }
        if let Some(waiter) = waiter {
            waiter.fire(WakeCause::Ready);
        }
        taken.updates
    }

    fn quiet(&self) -> bool {
        self.lock().delivery.quiet()
    }
}

/// Refusal from [`emit`]: `Copy` so no owned heap value lives on the fiber
/// stack across [`preempt::gate_reserve`] (Rule R2).
#[derive(Clone, Copy)]
enum EmitError {
    WrongContext,
    NotAStream,
    TooLarge,
}

fn too_large_code() -> [u8; 5] {
    let limit = u32::try_from(Limits::DEFAULT.bytes)
        .unwrap_or(u32::MAX)
        .to_le_bytes();
    [TOO_LARGE, limit[0], limit[1], limit[2], limit[3]]
}

/// `roc_stream_emit` on the job's fiber: queue `update`, waiting while the
/// buffer is full.
fn emit(update: Vec<u8>) -> Result<(), EmitError> {
    crate::context::check(Effect::Wait).map_err(|_| EmitError::WrongContext)?;
    let Some(channel) = workers::active_stream() else {
        return Err(EmitError::NotAStream);
    };
    // The page may see this update: the job must never run again (D7).
    preempt::mark_active_run();
    let update_len = update.len();
    let (channel_id, emitted) = {
        let mut inner = channel.lock();
        (inner.id, inner.delivery.emit(update))
    };
    match emitted {
        Emit::Queued => {
            drop(channel);
            crate::win32::wake_pump();
            Ok(())
        }
        Emit::Replaced | Emit::Closed => Ok(()),
        Emit::TooLarge => {
            drop(channel);
            Err(EmitError::TooLarge)
        }
        Emit::Held => {
            crate::observe::emit_transition_step(
                "stream_delivery",
                &format!("stream-{channel_id}"),
                "full",
                format!("{update_len} 0 0"),
            );
            // Nothing owned may live on this frame across the park, and a
            // stop that already fired ends the job inside `wait_register`.
            drop(channel);
            let registration = preempt::wait_register().map_err(|_| EmitError::WrongContext)?;
            let seq = registration.seq;
            let waiter = Waiter::of(registration);
            let early = {
                let channel = workers::active_stream().expect("the stream outlives its job");
                let mut inner = channel.lock();
                match inner.delivery.arm() {
                    Arm::Sleep => {
                        inner.waiter = Some(waiter);
                        None
                    }
                    Arm::Wake => Some(waiter),
                }
            };
            if let Some(waiter) = early {
                // The pump let the update in before the latch was armed.
                waiter.fire(WakeCause::Ready);
            }
            let _ = preempt::wait_park(seq);
            Ok(())
        }
    }
}

/// Hosted as `roc_stream_emit` (`platform/StreamHost.roc`): an empty
/// answer once the update is queued, or a code byte and its payload.
#[unsafe(no_mangle)]
extern "C" fn roc_stream_emit(update: RocList) -> RocList {
    job_effect(|| {
        if crate::context::check(Effect::Wait).is_err() {
            // SAFETY: The caller transferred one reference to `update`.
            unsafe { update.release_bytes() };
            return error_answer(EmitError::WrongContext);
        }
        if update.bytes().len() > Limits::DEFAULT.bytes {
            // SAFETY: The caller transferred one reference to `update`.
            unsafe { update.release_bytes() };
            return error_answer(EmitError::TooLarge);
        }
        if workers::active_stream().is_none() {
            // SAFETY: The caller transferred one reference to `update`.
            unsafe { update.release_bytes() };
            return error_answer(EmitError::NotAStream);
        }
        // The copy lives on the host heap, where the queue keeps it.
        let bytes = update.bytes().to_vec();
        // SAFETY: The caller transferred one reference to `update`.
        unsafe { update.release_bytes() };
        match emit(bytes) {
            Ok(()) => RocList::EMPTY,
            Err(err) => error_answer(err),
        }
    })
}

fn error_answer(err: EmitError) -> RocList {
    let too_large = too_large_code();
    let code: &[u8] = match err {
        EmitError::WrongContext => &[WrongContext::CODE],
        EmitError::NotAStream => &[NOT_A_STREAM],
        EmitError::TooLarge => &too_large,
    };
    preempt::gate_reserve(workers::reserve_bytes_for_list(code.len()));
    RocList::try_owned_bytes(code).unwrap_or_else(|| {
        preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
        RocList::EMPTY
    })
}

/// The page side: the open streams, by effect id.
#[derive(Default)]
pub(crate) struct Streams(HashMap<u64, Arc<Channel>>);

impl Streams {
    /// Open the delivery queue of streaming request `id`.
    pub(crate) fn open(&mut self, id: u64, keep: Keep) -> Arc<Channel> {
        let channel = Channel::open(id, keep, Limits::DEFAULT);
        self.0.insert(id, Arc::clone(&channel));
        channel
    }

    /// Every open stream's updates, as `(id, frame)` in order.
    pub(crate) fn take(&self) -> Vec<(u64, Vec<u8>)> {
        let mut frames = Vec::new();
        for (&id, channel) in &self.0 {
            for update in channel.take() {
                frames.push((id, update_frame(&update)));
            }
        }
        frames
    }

    /// Request `id` ended: its last updates, which go before its end. A
    /// request that is not a stream has none.
    pub(crate) fn end(&mut self, id: u64) -> Vec<Vec<u8>> {
        self.0.remove(&id).map_or_else(Vec::new, |channel| {
            channel
                .take()
                .iter()
                .map(|update| update_frame(update))
                .collect()
        })
    }

    /// The page disposed request `id`'s site: drop what it buffered. Its
    /// job is stopped by the cancel.
    pub(crate) fn close(&mut self, id: u64) {
        if let Some(channel) = self.0.remove(&id) {
            let waiter = {
                let mut inner = channel.lock();
                inner.delivery.close();
                inner.waiter.take()
            };
            crate::observe::emit_transition_step(
                "stream_delivery",
                &format!("stream-{id}"),
                "close",
                String::new(),
            );
            // The stop fires the latch; the waiter's references just go.
            drop(waiter);
        }
    }

    /// No stream has an update queued, unread or held.
    pub(crate) fn quiet(&self) -> bool {
        self.0.values().all(|channel| channel.quiet())
    }
}

/// One update as a non-final service frame.
fn update_frame(update: &[u8]) -> Vec<u8> {
    service_answer(false, UPDATE_TAG, 0, update)
}

/// A streaming request's keep byte.
pub(crate) fn keep_of(byte: u8) -> crate::Result<Keep> {
    match byte {
        0 => Ok(Keep::All),
        1 => Ok(Keep::Latest),
        _ => Err("invalid stream keep byte".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::super::*;
    use super::{STREAM_KIND, UPDATE_TAG, update_frame};
    use crate::abi::RocList;
    use crate::effects::handles;
    use host_handles::slot::Owner;
    use host_scheduler::stream::{Keep, Limits};
    use std::sync::Mutex;

    struct Body<F: FnMut() + Send>(F);
    impl<F: FnMut() + Send> preempt::JobBody for Body<F> {
        fn execute(&mut self) {
            (self.0)();
        }
    }

    /// Effects that admit `worker_limit` jobs at once, and their turns.
    fn effects_with(worker_limit: usize) -> (Effects, mpsc::Receiver<Event>) {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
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
            worker_limit,
            launch_url: None,
            launch_files: Vec::new(),
        }));
        (effects, receive)
    }

    fn request(task: &str) -> workers::JobRequest {
        workers::JobRequest {
            task: task.into(),
            input: Vec::new(),
            files: Vec::new(),
            prep: None,
            timeout: 0,
            finish_on_cancel: false,
            memory_expect_mib: 1,
            memory_limit_mib: 0,
            arrival_seq: 1,
            stream: None,
        }
    }

    /// Emit one update from a job, as the pull loop does.
    fn emit(update: &[u8]) {
        let answer = super::roc_stream_emit(RocList::owned_bytes(update));
        assert!(answer.bytes().is_empty(), "the update was queued");
        // SAFETY: A fresh list only this job holds.
        unsafe { answer.release_bytes() };
    }

    fn payload(at: u32, size: usize) -> Vec<u8> {
        let mut bytes = at.to_le_bytes().to_vec();
        bytes.resize(size.max(4), 0);
        bytes
    }

    /// Start streaming request `id`, whose job emits `count` updates (the
    /// index's bytes, padded to `size`) and counts each emit that returned.
    fn open_stream(
        effects: &mut Effects,
        id: u64,
        keep: Keep,
        mut job: workers::JobRequest,
        count: u32,
        size: usize,
        emitted: &Arc<AtomicUsize>,
    ) {
        job.stream = Some(effects.streams.open(id, keep));
        let emitted = Arc::clone(emitted);
        assert!(effects.submit_test_worker(
            id,
            job,
            worker_coordinator::BodyMaker::Closure(Arc::new(move |_req, slot| {
                let emitted = Arc::clone(&emitted);
                Box::new(Body(move || {
                    preempt::enter_roc();
                    for at in 0..count {
                        emit(&payload(at, size));
                        emitted.fetch_add(1, Ordering::AcqRel);
                    }
                    *slot.lock().unwrap() = Some(Ok((vec![9], Vec::new())));
                }))
            })),
        ));
    }

    /// The turns so far, as `(id, payload)` in delivery order.
    fn turns(receive: &mpsc::Receiver<Event>) -> Vec<(u64, Vec<u8>)> {
        receive
            .try_iter()
            .filter_map(|event| match event {
                Event::Answer { id, record, .. } => Some((id, record)),
                _ => None,
            })
            .collect()
    }

    fn is_update(frame: &[u8]) -> bool {
        frame.len() >= 4 && frame[1] == 0 && frame[2..4] == UPDATE_TAG.to_le_bytes()
    }

    fn wait_until(what: &str, mut done: impl FnMut() -> bool) {
        let deadline = Instant::now() + Duration::from_secs(10);
        while !done() {
            assert!(Instant::now() < deadline, "timed out waiting: {what}");
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    fn settle(effects: &mut Effects) {
        wait_until("the effects settle", || {
            effects.poll();
            effects.idle() && effects.work_done()
        });
    }

    /// The page reads slowly: the producer waits at a full buffer, nothing
    /// more is held, and once the page reads, everything arrives in order,
    /// each update its own turn, the end last.
    #[test]
    fn a_slow_page_makes_the_producer_wait() {
        const ID: u64 = 1;
        const COUNT: u32 = 40;
        const SIZE: usize = 1024;
        let (mut effects, receive) = effects_with(2);
        let emitted = Arc::new(AtomicUsize::new(0));
        let job = request("stream/slow");
        open_stream(&mut effects, ID, Keep::All, job, COUNT, SIZE, &emitted);
        let buffer = Limits::DEFAULT.updates;
        wait_until("the buffer fills", || {
            emitted.load(Ordering::Acquire) == buffer
        });
        std::thread::sleep(Duration::from_millis(200));
        assert_eq!(
            emitted.load(Ordering::Acquire),
            buffer,
            "the producer waits at a full buffer"
        );
        let channel = Arc::clone(&effects.streams.0[&ID]);
        let bound = buffer;
        assert!(channel.lock().delivery.in_flight().0 <= bound);
        assert!(!effects.work_done(), "a held update is outstanding work");

        let mut seen = Vec::new();
        wait_until("every turn arrives", || {
            effects.poll();
            seen.extend(turns(&receive));
            let (in_flight, _) = channel.lock().delivery.in_flight();
            assert!(in_flight <= bound, "{in_flight} in flight");
            seen.len() == COUNT as usize + 1
        });
        assert!(seen.iter().all(|(id, _)| *id == ID));
        let (end, updates) = seen.split_last().unwrap();
        for (at, (_, frame)) in updates.iter().enumerate() {
            assert_eq!(*frame, update_frame(&payload(at as u32, SIZE)));
        }
        assert!(!is_update(&end.1), "the end comes after every update");
        settle(&mut effects);
    }

    /// `Latest` never makes the producer wait: a page that falls behind
    /// sees the newest update, then the end.
    #[test]
    fn keeping_the_latest_never_waits() {
        const ID: u64 = 2;
        const COUNT: u32 = 200;
        let (mut effects, receive) = effects_with(2);
        let emitted = Arc::new(AtomicUsize::new(0));
        let job = request("stream/latest");
        open_stream(&mut effects, ID, Keep::Latest, job, COUNT, 4, &emitted);
        wait_until("every emit returns", || {
            emitted.load(Ordering::Acquire) == COUNT as usize
        });
        let mut seen = Vec::new();
        wait_until("the end arrives", || {
            effects.poll();
            seen.extend(turns(&receive));
            seen.last().is_some_and(|(_, frame)| !is_update(frame))
        });
        let updates = &seen[..seen.len() - 1];
        assert_eq!(updates.len(), 1, "only the newest update was kept");
        assert_eq!(updates[0].1, update_frame(&payload(COUNT - 1, 4)));
        settle(&mut effects);
    }

    /// Open streams wait without their admission slots: with more of them
    /// than slots, a CPU job still starts promptly.
    #[test]
    fn more_streams_than_slots_leave_room_for_a_cpu_job() {
        const SLOTS: usize = 2;
        const STREAMS: u64 = 6;
        const CPU: u64 = 100;
        let (mut effects, receive) = effects_with(SLOTS);
        let emitted = Arc::new(AtomicUsize::new(0));
        for id in 1..=STREAMS {
            // Far more than the buffer: each stream waits for the page.
            let job = request("stream/endless");
            open_stream(&mut effects, id, Keep::All, job, u32::MAX, 8, &emitted);
        }
        let full = STREAMS as usize * Limits::DEFAULT.updates;
        wait_until("every stream waits", || {
            emitted.load(Ordering::Acquire) == full
        });
        let started = Instant::now();
        let ran = Arc::new(Mutex::new(None::<Duration>));
        let ran_job = Arc::clone(&ran);
        assert!(effects.submit_test_worker(
            CPU,
            request("cpu/now"),
            worker_coordinator::BodyMaker::Closure(Arc::new(move |_req, slot| {
                let ran = Arc::clone(&ran_job);
                Box::new(Body(move || {
                    *ran.lock().unwrap() = Some(started.elapsed());
                    *slot.lock().unwrap() = Some(Ok((vec![1], Vec::new())));
                }))
            })),
        ));
        let mut answered = false;
        wait_until("the CPU job answers", || {
            effects.poll();
            answered |= turns(&receive).iter().any(|(id, _)| *id == CPU);
            answered
        });
        let waited = ran.lock().unwrap().expect("the CPU job ran");
        assert!(
            waited < Duration::from_millis(500),
            "the CPU job started after {waited:?}"
        );
        for id in 1..=STREAMS {
            effects.cancel(id);
        }
        assert!(effects.streams.0.is_empty());
        settle(&mut effects);
    }

    /// Disposing a stream's site stops its job while it waits, and the
    /// handle its request carried is destroyed.
    #[test]
    fn disposing_the_site_stops_the_job_and_destroys_what_it_held() {
        const ID: u64 = 3;
        let destroyed = Arc::new(AtomicUsize::new(0));
        let token = handles::probe::TABLE
            .mint(
                Owner::Page,
                handles::probe::Probe {
                    destroyed: Arc::clone(&destroyed),
                    linger: Duration::ZERO,
                    hold: None,
                },
            )
            .ok()
            .expect("room for a probe")
            .0;
        let mut wire = Vec::new();
        let task = b"stream/holding";
        wire.extend((task.len() as u32).to_le_bytes());
        wire.extend(task);
        wire.extend(0u32.to_le_bytes());
        wire.extend(1u32.to_le_bytes());
        wire.extend(1000u32.to_le_bytes());
        wire.push(1);
        wire.push(0);
        let job = workers::JobRequest::read(&[token], &mut Reader::new(&wire))
            .expect("a well-formed request")
            .expect("the probe may go");

        let (mut effects, receive) = effects_with(2);
        let emitted = Arc::new(AtomicUsize::new(0));
        open_stream(&mut effects, ID, Keep::All, job, u32::MAX, 8, &emitted);
        let buffer = Limits::DEFAULT.updates;
        wait_until("the job waits", || {
            emitted.load(Ordering::Acquire) == buffer
        });
        assert_eq!(destroyed.load(Ordering::Acquire), 0);

        effects.cancel(ID);
        assert!(effects.streams.0.is_empty(), "the queue went with the site");
        wait_until("the probe is destroyed", || {
            destroyed.load(Ordering::Acquire) == 1
        });
        settle(&mut effects);
        assert_eq!(emitted.load(Ordering::Acquire), buffer, "it never ran on");
        assert!(
            turns(&receive).iter().all(|(id, _)| *id != ID),
            "a disposed stream delivers nothing"
        );
    }

    /// A streaming request reads its keep byte, then a worker request's
    /// payload; one that cannot start leaves no queue behind.
    #[test]
    fn a_stream_that_cannot_start_leaves_no_queue() {
        let (mut effects, receive) = effects_with(2);
        let mut wire = vec![1];
        let task = b"stream/none";
        wire.extend((task.len() as u32).to_le_bytes());
        wire.extend(task);
        wire.extend(0u32.to_le_bytes());
        wire.extend(0u32.to_le_bytes());
        wire.extend(1000u32.to_le_bytes());
        wire.push(1);
        wire.push(0);
        effects
            .start(4, STREAM_KIND, 0, &[], &mut Reader::new(&wire))
            .unwrap();
        // `Grants.workers` was not registered in this test, so it answers NotGranted (253).
        assert_eq!(turns(&receive), [(4, service_answer(true, 11, 0, &[253]))]);
        assert!(effects.streams.0.is_empty());
        wire[0] = 2;
        let bad = effects.start(5, STREAM_KIND, 0, &[], &mut Reader::new(&wire));
        assert!(bad.is_err(), "an unknown keep byte is a broken request");
    }

    #[test]
    fn roc_stream_emit_refuses_wrong_context_non_stream_and_oversized_updates() {
        use host_policy::context::{Context, WrongContext};

        // Wrong context (page turn) refuses and releases the input list.
        let wrong = std::thread::spawn(|| {
            let _guard = crate::context::stand_in(Context::PageTurn);
            let answer = super::roc_stream_emit(RocList::owned_bytes(b"hello"));
            let bytes = answer.bytes().to_vec();
            // SAFETY: A fresh list only this test holds.
            unsafe { answer.release_bytes() };
            bytes
        })
        .join()
        .unwrap();
        assert_eq!(wrong, vec![WrongContext::CODE]);

        // Task without a stream channel refuses with NOT_A_STREAM.
        let no_stream = std::thread::spawn(|| {
            let _guard = crate::context::stand_in(Context::Task);
            let answer = super::roc_stream_emit(RocList::owned_bytes(b"hello"));
            let bytes = answer.bytes().to_vec();
            // SAFETY: A fresh list only this test holds.
            unsafe { answer.release_bytes() };
            bytes
        })
        .join()
        .unwrap();
        assert_eq!(no_stream, vec![super::NOT_A_STREAM]);

        // Oversized update is rejected before copying to the host heap.
        let oversized = std::thread::spawn(|| {
            let _guard = crate::context::stand_in(Context::Task);
            let big = vec![0u8; Limits::DEFAULT.bytes + 1];
            let answer = super::roc_stream_emit(RocList::owned_bytes(&big));
            let bytes = answer.bytes().to_vec();
            // SAFETY: A fresh list only this test holds.
            unsafe { answer.release_bytes() };
            bytes
        })
        .join()
        .unwrap();
        assert_eq!(oversized, super::too_large_code().to_vec());
    }
}
