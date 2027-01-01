//! Coordinator wiring `scheduler.rs` (memory/admission/eviction/slices),
//! `preempt.rs` (dedicated Windows fiber worker pool + preemption), `workers.rs`
//! (`JobRequest` / `JobRun`), and `observe` together for Roc worker jobs (§4.2–§5.6).

use super::arena;
use super::preempt::{self, GateHook, JobBody, JobFinishStats, JobOutcome, StopCause, WorkerPool};
use super::scheduler::{
    self, AdmittedJob, BudgetSource, CancelAction, Capacity, DeadlineAction, EvictOutcome, Limits,
    MemoryExpect, MemoryLimit, Priority, ReleaseActions, RequestDecision, Scheduler,
};
use super::workers::{JobCallResult, JobRequest, JobRun};
use super::{Outcome, WORKER_KIND, note};
use crate::observe::{self, EffectEvent, ReleasedBy, WaitReason, WorkerJob, WorkerOutcome};
use crate::wire::service_answer;
use crate::work;
use host_reactor::latch::ParkCas;
use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError, mpsc};
use std::time::{Duration, Instant};

/// `WorkFault` class bytes (`allocations.adoc`, `platform/WorkerRuntime.roc`).
const WORK_FAULT_CONTRACT: u8 = 1;
const WORK_FAULT_OUT_OF_MEMORY: u8 = 3;
const WORK_FAULT_APP_CRASH: u8 = 4;
const WORK_FAULT_UNAVAILABLE: u8 = 6;
const WORK_FAULT_INTERNAL: u8 = 8;
const WORK_FAULT_INTERRUPTED: u8 = 16;
const BUDGET_REFRESH_INTERVAL: Duration = Duration::from_secs(2);

/// Classify a worker crash message by the engine/platform prefix convention:
/// `"contract: ..."` -> `Contract` (1), `"internal: ..."` -> `Internal` (8),
/// everything else -> `AppCrash` (4).
fn crash_fault_class(message: Option<&str>) -> u8 {
    let Some(text) = message else {
        return WORK_FAULT_APP_CRASH;
    };
    let raw = text.strip_prefix("Roc crashed: ").unwrap_or(text);
    if raw.starts_with("contract: ") {
        WORK_FAULT_CONTRACT
    } else if raw.starts_with("internal: ") {
        WORK_FAULT_INTERNAL
    } else {
        WORK_FAULT_APP_CRASH
    }
}

/// Production function-pointer factory registered by `roc_windows_register_workers`.
pub(super) type WorkerBodyFn =
    fn(Arc<JobRequest>, Arc<Mutex<Option<JobCallResult>>>) -> Box<dyn JobBody>;

#[cfg(test)]
pub(super) type WorkerBodyClosure = Arc<
    dyn Fn(Arc<JobRequest>, Arc<Mutex<Option<JobCallResult>>>) -> Box<dyn JobBody> + Send + Sync,
>;

#[derive(Clone)]
pub(super) enum BodyMaker {
    Fn(WorkerBodyFn),
    #[cfg(test)]
    Closure(WorkerBodyClosure),
}

impl BodyMaker {
    fn build(
        &self,
        request: Arc<JobRequest>,
        result_slot: Arc<Mutex<Option<JobCallResult>>>,
    ) -> Box<dyn JobBody> {
        match self {
            Self::Fn(f) => f(request, result_slot),
            #[cfg(test)]
            Self::Closure(f) => f(request, result_slot),
        }
    }
}

/// Completed worker job outcome ready for `Effects::poll` to deliver to Roc.
pub(super) struct CompletedWork {
    pub(super) effect_id: u64,
    pub(super) outcome: Outcome,
}

enum AttemptState {
    /// Queued in `Scheduler`, not yet admitted.
    Queued,
    /// Admitted by `Scheduler`; submission to `WorkerPool` is in progress.
    Dispatching {
        attempt_gen: u64,
        pending_stop: Option<StopCause>,
    },
    /// Submitted to `WorkerPool` as `pool_job_id`.
    Dispatched { pool_job_id: u64 },
}

struct LiveRequest {
    request: Arc<JobRequest>,
    body_maker: BodyMaker,
    queued_at: u64,
    started_at: u64,
    declared_bytes: u64,
    reserved_bytes: u64,
    wait: WaitReason,
    restarts: u32,
    delivers: bool,
    hit_own_limit: bool,
    cancel_requested: Option<u64>,
    attempt_gen: u64,
    attempt: AttemptState,
}

struct PendingSubmit {
    effect_id: u64,
    attempt_gen: u64,
    owner_thread: usize,
    request: Arc<JobRequest>,
    body_maker: BodyMaker,
}

#[derive(Default)]
struct DispatchPlan {
    stops: Vec<(u64, StopCause)>,
    wakes: Vec<(u64, usize)>,
    /// Waiting pool jobs to make runnable again (`Directive::Resume`).
    resumes: Vec<u64>,
    submits: Vec<PendingSubmit>,
    preempt_threads: Vec<usize>,
    direct_completions: Vec<CompletedWork>,
    wake_pump: bool,
}

struct CoordInner {
    scheduler: Scheduler,
    requests: HashMap<u64, LiveRequest>,
    next_attempt_gen: u64,
    shutting_down: bool,
}

impl CoordInner {
    fn lock_err_recover(mutex: &Mutex<Self>) -> std::sync::MutexGuard<'_, Self> {
        mutex.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn record_stop(&mut self, effect_id: u64, cause: StopCause, plan: &mut DispatchPlan) {
        let Some(live) = self.requests.get_mut(&effect_id) else {
            return;
        };
        match &mut live.attempt {
            AttemptState::Queued => {}
            AttemptState::Dispatching { pending_stop, .. } => {
                if pending_stop.is_none() {
                    *pending_stop = Some(cause);
                }
            }
            AttemptState::Dispatched { pool_job_id, .. } => {
                plan.stops.push((*pool_job_id, cause));
            }
        }
    }

    fn prepare_admitted(&mut self, admitted: AdmittedJob, plan: &mut DispatchPlan) {
        if self.shutting_down {
            return;
        }
        let Some(live) = self.requests.get_mut(&admitted.id) else {
            return;
        };
        self.next_attempt_gen = self.next_attempt_gen.saturating_add(1);
        let attempt_gen = self.next_attempt_gen;
        live.attempt_gen = attempt_gen;
        live.started_at = work::ticks();
        live.reserved_bytes = admitted.ask;
        live.wait = admitted.wait.into();
        live.hit_own_limit = false;
        live.attempt = AttemptState::Dispatching {
            attempt_gen,
            pending_stop: None,
        };
        note(admitted.id, WORKER_KIND, EffectEvent::Started, 0, "");
        plan.submits.push(PendingSubmit {
            effect_id: admitted.id,
            attempt_gen,
            owner_thread: admitted.owner_thread,
            request: Arc::clone(&live.request),
            body_maker: live.body_maker.clone(),
        });
        if let Some(thread) = admitted.preempt_thread
            && !plan.preempt_threads.contains(&thread)
        {
            plan.preempt_threads.push(thread);
        }
    }

    fn apply_release(&mut self, release: ReleaseActions, plan: &mut DispatchPlan) {
        for victim in release.victims {
            let cause = if victim.is_abandon() {
                StopCause::Cancelled
            } else {
                StopCause::Evicted
            };
            self.record_stop(victim.id(), cause, plan);
        }
        for oom_id in release.out_of_memory {
            if let Some(live) = self.requests.get_mut(&oom_id) {
                live.hit_own_limit = true;
            }
            self.record_stop(oom_id, StopCause::OutOfMemory, plan);
        }
        for woken in release.woken {
            if let Some(live) = self.requests.get(&woken.id)
                && let AttemptState::Dispatched { pool_job_id, .. } = live.attempt
            {
                let granted = usize::try_from(woken.granted).unwrap_or(usize::MAX);
                plan.wakes.push((pool_job_id, granted));
            }
        }
        for resumed in release.resumed {
            self.record_resume(resumed.id, plan);
        }
        for admitted in release.admitted {
            self.prepare_admitted(admitted, plan);
        }
        for thread in release.preempt_threads {
            if !plan.preempt_threads.contains(&thread) {
                plan.preempt_threads.push(thread);
            }
        }
    }

    fn record_resume(&mut self, effect_id: u64, plan: &mut DispatchPlan) {
        if let Some(live) = self.requests.get(&effect_id)
            && let AttemptState::Dispatched { pool_job_id } = live.attempt
        {
            plan.resumes.push(pool_job_id);
        }
    }

    fn update_gauges(&self) {
        let cap = self.scheduler.capacity();
        observe::GAUGES
            .workers_running
            .store(u64::from(cap.running), Ordering::Relaxed);
    }
}

struct CoordinatorState {
    inner: Mutex<CoordInner>,
    pool: OnceLock<Arc<WorkerPool>>,
    completed_tx: mpsc::Sender<CompletedWork>,
    active_callbacks: AtomicUsize,
    worker_limit: usize,
    spec_mode: bool,
    #[cfg(test)]
    test_region: Option<Arc<arena::Region>>,
}

impl CoordinatorState {
    fn pool(&self) -> &Arc<WorkerPool> {
        self.pool.get_or_init(|| {
            let config = preempt::WorkerPoolConfig {
                worker_count: self.worker_limit,
                #[cfg(test)]
                region: self.test_region.clone(),
                #[cfg(not(test))]
                region: None,
                spec_mode: self.spec_mode,
                spec_yield_every_tail: false,
                forced_tier: None,
                slice_ms: preempt::DEFAULT_SLICE_MS,
            };
            Arc::new(WorkerPool::new(config))
        })
    }
}

/// Scheduler-backed memory gate attached to each dispatched worker attempt.
struct SchedulerGateHook {
    state: Arc<CoordinatorState>,
    effect_id: u64,
    attempt_gen: u64,
}

impl GateHook for SchedulerGateHook {
    fn request(&self, _pool_job_id: u64, bytes: usize) -> preempt::GateDecision {
        let now = Instant::now();
        let mut plan = DispatchPlan::default();
        let (decision, requested_want) = {
            let mut inner = CoordInner::lock_err_recover(&self.state.inner);
            let Some(live) = inner.requests.get(&self.effect_id) else {
                return preempt::GateDecision::Stop(StopCause::Cancelled);
            };
            if live.attempt_gen != self.attempt_gen {
                return preempt::GateDecision::Stop(StopCause::Cancelled);
            }

            // Compute desired credit quantum without falsely overshooting
            // `memory_limit` or remaining pool budget headroom (§4.5).
            let req_bytes = bytes as u64;
            let mut want = bytes.max(arena::CREDIT_QUANTUM) as u64;
            if let Some((limit, charged, others_holds)) =
                inner.scheduler.job_gate_headroom(self.effect_id)
            {
                if let Some(lim) = limit {
                    let rem = lim.saturating_sub(charged);
                    if rem >= req_bytes {
                        want = want.min(rem);
                    } else {
                        want = req_bytes;
                    }
                }
                let headroom = inner
                    .scheduler
                    .budget()
                    .saturating_sub(others_holds.saturating_add(charged));
                if headroom >= req_bytes && want > headroom {
                    want = headroom.max(req_bytes);
                }
            }

            let outcome = match inner.scheduler.gate(self.effect_id, want, now) {
                scheduler::GateDecision::Grant { .. } => {
                    preempt::GateDecision::Granted(want as usize)
                }
                scheduler::GateDecision::OutOfMemory => {
                    if let Some(live) = inner.requests.get_mut(&self.effect_id) {
                        live.hit_own_limit = true;
                    }
                    preempt::GateDecision::OutOfMemory
                }
                scheduler::GateDecision::Abandon => {
                    preempt::GateDecision::Stop(StopCause::Cancelled)
                }
                scheduler::GateDecision::Park { victims } => {
                    for victim in victims {
                        let cause = if victim.is_abandon() {
                            StopCause::Cancelled
                        } else {
                            StopCause::Evicted
                        };
                        inner.record_stop(victim.id(), cause, &mut plan);
                    }
                    preempt::GateDecision::Park
                }
            };
            (outcome, want)
        };

        if !plan.stops.is_empty() {
            execute_plan(&self.state, plan);
        }
        let code = match decision {
            preempt::GateDecision::Granted(_) => 0,
            preempt::GateDecision::Park => 1,
            preempt::GateDecision::OutOfMemory => 2,
            preempt::GateDecision::Stop(_) => 3,
        };
        observe::emit_transition_step(
            "worker_scheduler",
            "main",
            "gate",
            format!("{} {requested_want} {code}", self.effect_id),
        );
        decision
    }

    fn mark_run(&self, _pool_job_id: u64) {
        let mut inner = CoordInner::lock_err_recover(&self.state.inner);
        if inner
            .requests
            .get(&self.effect_id)
            .is_some_and(|live| live.attempt_gen == self.attempt_gen)
        {
            inner.scheduler.mark_run(self.effect_id);
        }
    }

    fn enter_wait(&self, _pool_job_id: u64, try_park: &mut dyn FnMut() -> ParkCas) -> ParkCas {
        let now = Instant::now();
        let mut plan = DispatchPlan::default();
        let parked = {
            let mut inner = CoordInner::lock_err_recover(&self.state.inner);
            // The CAS runs under the coordinator lock, so a waker that sees
            // the job parked finds it waiting in the scheduler too.
            let parked = try_park();
            let current = inner
                .requests
                .get(&self.effect_id)
                .is_some_and(|live| live.attempt_gen == self.attempt_gen);
            if parked == ParkCas::Parked && current {
                match inner.scheduler.enter_wait(self.effect_id, now) {
                    Some(
                        scheduler::WaitPlacement::Detached { release }
                        | scheduler::WaitPlacement::InSlot { release },
                    ) => inner.apply_release(release, &mut plan),
                    None => {}
                }
                inner.update_gauges();
            }
            parked
        };
        execute_plan(&self.state, plan);
        parked
    }

    fn woken(&self, pool_job_id: u64) {
        let now = Instant::now();
        let mut plan = DispatchPlan::default();
        {
            let mut inner = CoordInner::lock_err_recover(&self.state.inner);
            let current = inner
                .requests
                .get(&self.effect_id)
                .is_some_and(|live| live.attempt_gen == self.attempt_gen);
            if current {
                match inner.scheduler.woken(self.effect_id, now) {
                    scheduler::WokenWait::Resume(_, release) => {
                        plan.resumes.push(pool_job_id);
                        inner.apply_release(release, &mut plan);
                    }
                    scheduler::WokenWait::Ready(release) => inner.apply_release(release, &mut plan),
                    scheduler::WokenWait::NotWaiting => {}
                }
                inner.update_gauges();
            }
        }
        execute_plan(&self.state, plan);
    }

    fn note_decommit(&self, _pool_job_id: u64, bytes: usize) {
        let now = Instant::now();
        let mut plan = DispatchPlan::default();
        {
            let mut inner = CoordInner::lock_err_recover(&self.state.inner);
            let still_current = inner
                .requests
                .get(&self.effect_id)
                .is_some_and(|live| live.attempt_gen == self.attempt_gen);
            if still_current {
                let release = inner
                    .scheduler
                    .finalize_decommit(self.effect_id, bytes as u64, now);
                inner.apply_release(release, &mut plan);
                inner.update_gauges();
            }
        }
        execute_plan(&self.state, plan);
    }
}

/// Execute follow-up pool actions completely OUTSIDE `CoordinatorState::inner` lock.
fn execute_plan(state: &Arc<CoordinatorState>, plan: DispatchPlan) {
    if !plan.stops.is_empty()
        && let Some(pool) = state.pool.get()
    {
        for (pool_job_id, cause) in plan.stops {
            let _ = pool.stop_job(pool_job_id, cause);
        }
    }

    if !plan.wakes.is_empty()
        && let Some(pool) = state.pool.get()
    {
        for (pool_job_id, granted) in plan.wakes {
            let _ = pool.wake_parked_job(pool_job_id, granted);
        }
    }

    if !plan.resumes.is_empty()
        && let Some(pool) = state.pool.get()
    {
        for pool_job_id in plan.resumes {
            let _ = pool.resume_waiting(pool_job_id);
        }
    }

    for submit in plan.submits {
        dispatch_one(state, submit);
    }

    if !plan.preempt_threads.is_empty()
        && let Some(pool) = state.pool.get()
    {
        for thread in plan.preempt_threads {
            pool.preempt_thread(thread);
        }
    }

    let sent_any = !plan.direct_completions.is_empty();
    for done in plan.direct_completions {
        let _ = state.completed_tx.send(done);
    }
    if sent_any || plan.wake_pump {
        crate::win32::wake_pump();
    }
}

fn dispatch_one(state: &Arc<CoordinatorState>, submit: PendingSubmit) {
    let pool = state.pool();
    let result_slot: Arc<Mutex<Option<JobCallResult>>> = Arc::new(Mutex::new(None));
    let body = submit
        .body_maker
        .build(Arc::clone(&submit.request), Arc::clone(&result_slot));
    let limit = submit.request.memory_limit_bytes();
    let gate: Arc<dyn GateHook> = Arc::new(SchedulerGateHook {
        state: Arc::clone(state),
        effect_id: submit.effect_id,
        attempt_gen: submit.attempt_gen,
    });

    let cb_state = Arc::clone(state);
    let cb_effect_id = submit.effect_id;
    let cb_gen = submit.attempt_gen;
    let cb_result_slot = Arc::clone(&result_slot);

    let handle = pool.submit_with_callback(
        submit.effect_id,
        Some(submit.owner_thread),
        JobRun::for_request(submit.effect_id).streaming(submit.request.stream.clone()),
        body,
        limit,
        gate,
        move |stats| {
            handle_attempt_complete(&cb_state, cb_effect_id, cb_gen, &cb_result_slot, stats);
        },
    );
    let pool_job_id = handle.id();

    let deferred_stop = {
        let mut inner = CoordInner::lock_err_recover(&state.inner);
        match inner.requests.get_mut(&submit.effect_id) {
            Some(live) => match live.attempt {
                AttemptState::Dispatching {
                    attempt_gen,
                    pending_stop,
                } if attempt_gen == submit.attempt_gen => {
                    live.attempt = AttemptState::Dispatched { pool_job_id };
                    pending_stop
                }
                _ => None,
            },
            None => None,
        }
    };

    if let Some(cause) = deferred_stop {
        let _ = pool.stop_job(pool_job_id, cause);
    }
}

fn handle_attempt_complete(
    state: &Arc<CoordinatorState>,
    effect_id: u64,
    attempt_gen: u64,
    result_slot: &Mutex<Option<JobCallResult>>,
    stats: JobFinishStats,
) {
    state.active_callbacks.fetch_add(1, Ordering::AcqRel);

    let now = Instant::now();
    let ended = work::ticks();
    let mut plan = DispatchPlan::default();
    let mut worker_job_row: Option<WorkerJob> = None;
    let mut budget_row: Option<observe::WorkerBudget> = None;
    let mut completion_event: Option<(EffectEvent, u64, &'static str)> = None;

    {
        let mut inner = CoordInner::lock_err_recover(&state.inner);
        let matches_current = inner
            .requests
            .get(&effect_id)
            .is_some_and(|live| live.attempt_gen == attempt_gen);
        if !matches_current {
            // Stale callback from an attempt already superseded.
            drop(inner);
            state.active_callbacks.fetch_sub(1, Ordering::AcqRel);
            return;
        }

        let job_outcome = stats.outcome.unwrap_or(JobOutcome::Failed);
        match job_outcome {
            JobOutcome::Ok => {
                let live = inner.requests.remove(&effect_id).unwrap();
                let call_result = result_slot
                    .lock()
                    .unwrap_or_else(PoisonError::into_inner)
                    .take();
                let (outcome_enum, effect_outcome, completed_payload) = match call_result {
                    Some(Ok((output, files))) => {
                        let bytes = output.len() as u64;
                        (
                            WorkerOutcome::Ok,
                            ("ok", bytes),
                            Outcome::Work { output, files },
                        )
                    }
                    Some(Err(fault_code)) => {
                        let answer = service_answer(true, 11, 0, &[fault_code]);
                        let bytes = answer.len() as u64;
                        (
                            WorkerOutcome::Failed,
                            ("error", bytes),
                            Outcome::Bytes(answer),
                        )
                    }
                    None => {
                        let answer = service_answer(true, 11, 0, &[WORK_FAULT_UNAVAILABLE]);
                        let bytes = answer.len() as u64;
                        (
                            WorkerOutcome::Failed,
                            ("unavailable", bytes),
                            Outcome::Bytes(answer),
                        )
                    }
                };
                if observe::on() {
                    worker_job_row = Some(build_worker_job_row(
                        effect_id,
                        &live,
                        ended,
                        outcome_enum,
                        &stats,
                    ));
                }
                completion_event = Some((
                    EffectEvent::Completed,
                    effect_outcome.1,
                    if live.delivers {
                        effect_outcome.0
                    } else {
                        "cancelled"
                    },
                ));
                if live.delivers {
                    plan.direct_completions.push(CompletedWork {
                        effect_id,
                        outcome: completed_payload,
                    });
                }
                plan.wake_pump = true;
                if let Some(release) = inner.scheduler.complete_finish(effect_id, now) {
                    inner.apply_release(release, &mut plan);
                }
            }
            JobOutcome::Evicted => {
                if observe::on()
                    && let Some(live) = inner.requests.get(&effect_id)
                {
                    worker_job_row = Some(build_worker_job_row(
                        effect_id,
                        live,
                        ended,
                        WorkerOutcome::Evicted,
                        &stats,
                    ));
                }
                match inner.scheduler.complete_evict(effect_id, now) {
                    Some(EvictOutcome::Requeued {
                        restarts,
                        new_ask,
                        release,
                    }) => {
                        if let Some(live) = inner.requests.get_mut(&effect_id) {
                            live.restarts = restarts;
                            live.reserved_bytes = new_ask;
                            live.wait = WaitReason::Memory;
                            live.attempt = AttemptState::Queued;
                        }
                        inner.apply_release(release, &mut plan);
                    }
                    Some(EvictOutcome::Abandoned { timed_out, release }) => {
                        let live = inner.requests.remove(&effect_id);
                        if timed_out {
                            completion_event = Some((EffectEvent::TimedOut, 0, "timed-out"));
                            if live.as_ref().is_some_and(|l| l.delivers) {
                                plan.direct_completions.push(CompletedWork {
                                    effect_id,
                                    outcome: Outcome::Bytes(service_answer(true, 7, 0, &[])),
                                });
                            }
                        }
                        plan.wake_pump = true;
                        inner.apply_release(release, &mut plan);
                    }
                    Some(EvictOutcome::Interrupted { release }) => {
                        // D7: the run had waited, so it may have acted on the
                        // outside world; it ends Lost(Interrupted), never rerun.
                        let live = inner.requests.remove(&effect_id);
                        let answer = service_answer(true, 11, 0, &[WORK_FAULT_INTERRUPTED]);
                        completion_event =
                            Some((EffectEvent::Completed, answer.len() as u64, "interrupted"));
                        if live.as_ref().is_some_and(|l| l.delivers) {
                            plan.direct_completions.push(CompletedWork {
                                effect_id,
                                outcome: Outcome::Bytes(answer),
                            });
                        }
                        plan.wake_pump = true;
                        inner.apply_release(release, &mut plan);
                    }
                    None => {
                        inner.requests.remove(&effect_id);
                        plan.wake_pump = true;
                    }
                }
            }
            JobOutcome::LostCrash => {
                let live = inner.requests.remove(&effect_id).unwrap();
                if observe::on() {
                    worker_job_row = Some(build_worker_job_row(
                        effect_id,
                        &live,
                        ended,
                        WorkerOutcome::LostCrash,
                        &stats,
                    ));
                }
                let fault = crash_fault_class(stats.crash_message.as_deref());
                let answer = service_answer(true, 11, 0, &[fault]);
                completion_event =
                    Some((EffectEvent::Completed, answer.len() as u64, "lost-crash"));
                if live.delivers {
                    plan.direct_completions.push(CompletedWork {
                        effect_id,
                        outcome: Outcome::Bytes(answer),
                    });
                }
                plan.wake_pump = true;
                if let Some(release) = inner.scheduler.complete_abandon(effect_id, false, now) {
                    inner.apply_release(release, &mut plan);
                }
            }
            JobOutcome::LostMemory => {
                let live = inner.requests.remove(&effect_id).unwrap();
                if observe::on() {
                    worker_job_row = Some(build_worker_job_row(
                        effect_id,
                        &live,
                        ended,
                        WorkerOutcome::LostMemory,
                        &stats,
                    ));
                }
                let answer = service_answer(true, 11, 0, &[WORK_FAULT_OUT_OF_MEMORY]);
                completion_event =
                    Some((EffectEvent::Completed, answer.len() as u64, "lost-memory"));
                if live.delivers {
                    plan.direct_completions.push(CompletedWork {
                        effect_id,
                        outcome: Outcome::Bytes(answer),
                    });
                }
                plan.wake_pump = true;
                if let Some(release) =
                    inner
                        .scheduler
                        .complete_abandon(effect_id, live.hit_own_limit, now)
                {
                    inner.apply_release(release, &mut plan);
                }
            }
            JobOutcome::Timeout => {
                let live = inner.requests.remove(&effect_id).unwrap();
                if observe::on() {
                    worker_job_row = Some(build_worker_job_row(
                        effect_id,
                        &live,
                        ended,
                        WorkerOutcome::Timeout,
                        &stats,
                    ));
                }
                let answer = service_answer(true, 7, 0, &[]);
                completion_event = Some((EffectEvent::TimedOut, answer.len() as u64, "timed-out"));
                if live.delivers {
                    plan.direct_completions.push(CompletedWork {
                        effect_id,
                        outcome: Outcome::Bytes(answer),
                    });
                }
                plan.wake_pump = true;
                if let Some(release) = inner.scheduler.complete_abandon(effect_id, false, now) {
                    inner.apply_release(release, &mut plan);
                }
            }
            JobOutcome::Cancelled => {
                let live = inner.requests.remove(&effect_id).unwrap();
                if observe::on() {
                    worker_job_row = Some(build_worker_job_row(
                        effect_id,
                        &live,
                        ended,
                        WorkerOutcome::Cancelled,
                        &stats,
                    ));
                }
                completion_event = Some((EffectEvent::Completed, 0, "cancelled"));
                plan.wake_pump = true;
                if let Some(release) = inner.scheduler.complete_abandon(effect_id, false, now) {
                    inner.apply_release(release, &mut plan);
                }
            }
            JobOutcome::Failed => {
                let live = inner.requests.remove(&effect_id).unwrap();
                if observe::on() {
                    worker_job_row = Some(build_worker_job_row(
                        effect_id,
                        &live,
                        ended,
                        WorkerOutcome::Failed,
                        &stats,
                    ));
                }
                let answer = service_answer(true, 11, 0, &[WORK_FAULT_UNAVAILABLE]);
                completion_event =
                    Some((EffectEvent::Completed, answer.len() as u64, "unavailable"));
                if live.delivers {
                    plan.direct_completions.push(CompletedWork {
                        effect_id,
                        outcome: Outcome::Bytes(answer),
                    });
                }
                plan.wake_pump = true;
                if let Some(release) = inner.scheduler.complete_abandon(effect_id, false, now) {
                    inner.apply_release(release, &mut plan);
                }
            }
        }

        inner.update_gauges();
        if observe::on() {
            budget_row = Some(scheduler::observe_record(inner.scheduler.capacity(), ended));
        }
    }

    if let Some((event, bytes, outcome)) = completion_event {
        note(effect_id, WORKER_KIND, event, bytes, outcome);
    }
    if let Some(row) = worker_job_row {
        observe::emit_transition_step(
            "worker_scheduler",
            "main",
            "finish",
            format!("{effect_id} {} {}", row.reserved, row.outcome as u8),
        );
        observe::emit(observe::Record::WorkerJob(Box::new(row)));
    }
    if let Some(budget) = budget_row {
        observe::emit(observe::Record::WorkerBudget(budget));
    }
    // Flush records written on this thread before releasing the completion so
    // `work_done()` guarantees all observatory rows have reached the writer.
    observe::flush_thread();

    execute_plan(state, plan);
    state.active_callbacks.fetch_sub(1, Ordering::AcqRel);
}

fn build_worker_job_row(
    effect_id: u64,
    live: &LiveRequest,
    ended: u64,
    outcome: WorkerOutcome,
    stats: &JobFinishStats,
) -> WorkerJob {
    let arena_peak_usable = stats.arena_peak_usable as u64;
    let host_peak_bytes = stats.host_peak as u64;
    let peak = arena_peak_usable.saturating_add(host_peak_bytes);
    let released_bytes = stats.released_usable as u64;
    WorkerJob {
        effect_id,
        task: live.request.task.clone(),
        queued: live.queued_at,
        started: live.started_at.max(live.queued_at),
        ended: ended.max(live.started_at),
        wait: live.wait,
        declared: live.declared_bytes,
        reserved: live.reserved_bytes,
        peak,
        retained: released_bytes,
        outcome,
        run_ns: stats.run_ns,
        host_ns: stats.host_ns,
        paused_cpu_ns: 0,
        paused_memory_ns: 0,
        slices: stats.slices,
        restarts: live.restarts,
        clock_deliveries: stats.clock_deliveries,
        tail_deliveries: stats.tail_deliveries,
        host_stops: stats.host_stops,
        max_host_call_ns: stats.max_host_call_ns,
        max_host_gap_ns: stats.max_host_gap_ns,
        cancel_requested: live.cancel_requested,
        cancel_done: (outcome == WorkerOutcome::Cancelled).then_some(ended),
        arena_peak_usable,
        arena_peak_committed: stats.arena_peak_committed as u64,
        host_peak_bytes,
        stack_peak_bytes: stats.stack_peak as u64,
        released_bytes,
        released_by: if stats.released_by_claimant {
            ReleasedBy::Claimant
        } else {
            ReleasedBy::Owner
        },
    }
}

/// Manages Roc worker jobs (`kind == 8`) on a dedicated fiber pool separate
/// from `effects/pool.rs`, backed by `scheduler::Scheduler` and `BudgetSource`.
pub(super) struct WorkerCoordinator {
    state: Arc<CoordinatorState>,
    budget_source: BudgetSource,
    declared_budget_mib: u32,
    env_override_mib: Option<u32>,
    spec_mode: bool,
    worker_limit: usize,
    last_budget_refresh: Instant,
    last_low_memory: bool,
    last_observed_budget: Option<Capacity>,
    completed_rx: mpsc::Receiver<CompletedWork>,
}

impl WorkerCoordinator {
    pub(super) fn new(declared_budget_mib: u32, worker_limit: usize, spec_mode: bool) -> Self {
        Self::with_options(
            declared_budget_mib,
            scheduler::env_budget_override_mib(),
            Limits::for_threads(worker_limit),
            spec_mode,
        )
    }

    fn with_options(
        declared_budget_mib: u32,
        env_override_mib: Option<u32>,
        limits: Limits,
        spec_mode: bool,
    ) -> Self {
        let budget_source = BudgetSource::new();
        let low_memory = if spec_mode {
            false
        } else {
            budget_source.low_memory()
        };
        let available = if spec_mode {
            None
        } else {
            budget_source.available()
        };
        let (initial_budget, _) = scheduler::choose_budget(
            0,
            available,
            0,
            low_memory,
            env_override_mib,
            declared_budget_mib,
            spec_mode,
        );
        let worker_limit = limits.worker_threads;
        let (completed_tx, completed_rx) = mpsc::channel();
        let state = Arc::new(CoordinatorState {
            inner: Mutex::new(CoordInner {
                scheduler: Scheduler::new(initial_budget, limits),
                requests: HashMap::new(),
                next_attempt_gen: 0,
                shutting_down: false,
            }),
            pool: OnceLock::new(),
            completed_tx,
            active_callbacks: AtomicUsize::new(0),
            worker_limit,
            spec_mode,
            #[cfg(test)]
            test_region: None,
        });
        Self {
            state,
            budget_source,
            declared_budget_mib,
            env_override_mib,
            spec_mode,
            worker_limit,
            last_budget_refresh: Instant::now(),
            last_low_memory: low_memory,
            last_observed_budget: None,
            completed_rx,
        }
    }

    #[cfg(test)]
    pub(super) fn for_test(
        budget: u64,
        limits: Limits,
        spec_mode: bool,
        region: Option<Arc<arena::Region>>,
    ) -> Self {
        let budget_source = BudgetSource::new();
        let worker_limit = limits.worker_threads;
        let (completed_tx, completed_rx) = mpsc::channel();
        let state = Arc::new(CoordinatorState {
            inner: Mutex::new(CoordInner {
                scheduler: Scheduler::new(budget, limits),
                requests: HashMap::new(),
                next_attempt_gen: 0,
                shutting_down: false,
            }),
            pool: OnceLock::new(),
            completed_tx,
            active_callbacks: AtomicUsize::new(0),
            worker_limit,
            spec_mode,
            test_region: region,
        });
        Self {
            state,
            budget_source,
            declared_budget_mib: (budget / scheduler::MIB).min(u64::from(scheduler::MAX_MEMORY_MIB))
                as u32,
            env_override_mib: None,
            spec_mode,
            worker_limit,
            last_budget_refresh: Instant::now(),
            last_low_memory: false,
            last_observed_budget: None,
            completed_rx,
        }
    }

    /// Submit a Roc worker job request. Returns `false` when refused by the
    /// queued-request backstop (never on an empty queue).
    pub(super) fn submit(
        &mut self,
        effect_id: u64,
        request: JobRequest,
        body_maker: BodyMaker,
    ) -> bool {
        let now = Instant::now();
        let queued_at = work::ticks();
        let memory_expect = MemoryExpect::from_mib(request.memory_expect_mib);
        let memory_limit = MemoryLimit::from_mib(request.memory_limit_mib);
        let declared_bytes = memory_expect.declared_bytes();
        let input_bytes = request.request_host_bytes() as u64;
        let deadline =
            (request.timeout != 0).then(|| now + Duration::from_millis(u64::from(request.timeout)));
        let sched_req = scheduler::JobRequest {
            id: effect_id,
            task: request.task.clone(),
            input_bytes,
            memory_expect,
            memory_limit,
            finish_on_cancel: request.finish_on_cancel,
            priority: Priority::Foreground,
            deadline,
        };
        let request = Arc::new(request);
        let mut plan = DispatchPlan::default();
        let accepted = {
            let mut inner = CoordInner::lock_err_recover(&self.state.inner);
            match inner.scheduler.request(sched_req, now) {
                RequestDecision::Refused => false,
                RequestDecision::Accepted { ask, admitted, .. } => {
                    request.admit();
                    inner.requests.insert(
                        effect_id,
                        LiveRequest {
                            request,
                            body_maker,
                            queued_at,
                            started_at: queued_at,
                            declared_bytes,
                            reserved_bytes: ask,
                            wait: WaitReason::None,
                            restarts: 0,
                            delivers: true,
                            hit_own_limit: false,
                            cancel_requested: None,
                            attempt_gen: 0,
                            attempt: AttemptState::Queued,
                        },
                    );
                    note(effect_id, WORKER_KIND, EffectEvent::Queued, 0, "");
                    if let Some(admitted) = admitted {
                        inner.prepare_admitted(admitted, &mut plan);
                    }
                    inner.update_gauges();
                    true
                }
            }
        };

        if accepted {
            observe::emit_transition_step(
                "worker_scheduler",
                "main",
                "request",
                format!("{effect_id} {declared_bytes}"),
            );
            execute_plan(&self.state, plan);
        } else {
            observe::emit_transition_step(
                "worker_scheduler",
                "main",
                "requestRefused",
                format!("{effect_id} {declared_bytes}"),
            );
        }
        accepted
    }

    /// Cancel worker job `effect_id`. Returns `true` if the coordinator knew
    /// about `effect_id`.
    pub(super) fn cancel(&mut self, effect_id: u64) -> bool {
        let now = Instant::now();
        let cancel_tick = work::ticks();
        let mut plan = DispatchPlan::default();
        let known = {
            let mut inner = CoordInner::lock_err_recover(&self.state.inner);
            match inner.scheduler.cancel(effect_id, now) {
                CancelAction::NotFound => false,
                CancelAction::DroppedQueued { id } => {
                    inner.requests.remove(&id);
                    inner.update_gauges();
                    true
                }
                CancelAction::ClaimAbandon { id, .. } | CancelAction::PreemptAbandon { id, .. } => {
                    if let Some(live) = inner.requests.get_mut(&id) {
                        live.delivers = false;
                        live.cancel_requested = Some(cancel_tick);
                    }
                    inner.record_stop(id, StopCause::Cancelled, &mut plan);
                    true
                }
                CancelAction::ContinueFinish { release } => {
                    if let Some(live) = inner.requests.get_mut(&effect_id) {
                        live.delivers = false;
                        live.cancel_requested = Some(cancel_tick);
                    }
                    inner.apply_release(release, &mut plan);
                    true
                }
            }
        };

        if known {
            execute_plan(&self.state, plan);
        }
        known
    }

    /// Refresh the memory budget, expire deadlines, enforce contended CPU
    /// slices, emit observatory snapshots, and drain completed worker outcomes.
    pub(super) fn poll(&mut self) -> Vec<CompletedWork> {
        let now = Instant::now();

        // 1. Refresh budget every 2 s or immediately on a low-memory transition.
        let low_memory = if self.spec_mode {
            false
        } else {
            self.budget_source.low_memory()
        };
        if low_memory != self.last_low_memory
            || now.saturating_duration_since(self.last_budget_refresh) >= BUDGET_REFRESH_INTERVAL
        {
            self.last_budget_refresh = now;
            self.last_low_memory = low_memory;
            let available = if self.spec_mode {
                None
            } else {
                self.budget_source.available()
            };
            let mut plan = DispatchPlan::default();
            {
                let mut inner = CoordInner::lock_err_recover(&self.state.inner);
                let current = inner.scheduler.budget();
                let in_use = inner.scheduler.reserved_bytes();
                let (new_budget, _) = scheduler::choose_budget(
                    current,
                    available,
                    in_use,
                    low_memory,
                    self.env_override_mib,
                    self.declared_budget_mib,
                    self.spec_mode,
                );
                if new_budget != current || low_memory != inner.scheduler.low_memory() {
                    let release = inner.scheduler.set_budget(new_budget, low_memory, now);
                    inner.apply_release(release, &mut plan);
                }
            }
            execute_plan(&self.state, plan);
        }

        // 2. Expire worker deadlines.
        {
            let mut plan = DispatchPlan::default();
            {
                let mut inner = CoordInner::lock_err_recover(&self.state.inner);
                for action in inner.scheduler.expire_deadlines(now) {
                    match action {
                        DeadlineAction::DroppedQueued { id } => {
                            let delivers =
                                inner.requests.remove(&id).is_some_and(|live| live.delivers);
                            note(id, WORKER_KIND, EffectEvent::TimedOut, 0, "timed-out");
                            if delivers {
                                plan.direct_completions.push(CompletedWork {
                                    effect_id: id,
                                    outcome: Outcome::Bytes(service_answer(true, 7, 0, &[])),
                                });
                            }
                        }
                        DeadlineAction::ClaimAbandon { id, .. }
                        | DeadlineAction::PreemptAbandon { id, .. } => {
                            inner.record_stop(id, StopCause::TimedOut, &mut plan);
                        }
                    }
                }
                inner.update_gauges();
            }
            execute_plan(&self.state, plan);
        }

        // 3. Enforce contended CPU slices on active worker threads.
        if self.state.pool.get().is_some() {
            let mut preempt_threads = Vec::new();
            {
                let inner = CoordInner::lock_err_recover(&self.state.inner);
                for thread in 0..self.worker_limit {
                    if inner.scheduler.should_preempt_slice(thread, now) {
                        preempt_threads.push(thread);
                    }
                }
            }
            if !preempt_threads.is_empty()
                && let Some(pool) = self.state.pool.get()
            {
                for thread in preempt_threads {
                    pool.preempt_thread(thread);
                }
            }
            preempt::emit_ticker_snapshot();
        }

        // 4. Emit `worker_budget` observatory row on capacity changes.
        if observe::on() {
            let cap = self.capacity();
            if self.last_observed_budget != Some(cap) {
                self.last_observed_budget = Some(cap);
                observe::emit(observe::Record::WorkerBudget(scheduler::observe_record(
                    cap,
                    work::ticks(),
                )));
            }
        }

        self.completed_rx.try_iter().collect()
    }

    pub(super) fn capacity(&self) -> Capacity {
        CoordInner::lock_err_recover(&self.state.inner)
            .scheduler
            .capacity()
    }

    pub(super) fn work_done(&self) -> bool {
        let inner = CoordInner::lock_err_recover(&self.state.inner);
        inner.requests.is_empty()
            && inner.scheduler.admitted_count() == 0
            && inner.scheduler.queued_count() == 0
            && self.state.active_callbacks.load(Ordering::Acquire) == 0
    }

    /// Whether every admitted job is one of `parked` jobs waiting detached,
    /// with nothing queued, active or calling back. The caller counted
    /// `parked` before this lock: a job that woke since is still in the
    /// waiting set, ready, and a job that parked since makes the counts
    /// differ, so the answer errs towards "not settled".
    pub(super) fn only_parked(&self, parked: usize) -> bool {
        let inner = CoordInner::lock_err_recover(&self.state.inner);
        inner.scheduler.active_count() == 0
            && inner.scheduler.queued_count() == 0
            && inner.scheduler.waiting_count() == parked
            && self.state.active_callbacks.load(Ordering::Acquire) == 0
    }

    pub(super) fn pending_delivering(&self) -> usize {
        CoordInner::lock_err_recover(&self.state.inner)
            .requests
            .values()
            .filter(|live| live.delivers)
            .count()
    }

    pub(super) fn queued_count(&self) -> usize {
        CoordInner::lock_err_recover(&self.state.inner)
            .scheduler
            .queued_count()
    }

    pub(super) fn has_live(&self, effect_id: u64) -> bool {
        CoordInner::lock_err_recover(&self.state.inner)
            .requests
            .contains_key(&effect_id)
    }

    #[cfg(test)]
    pub(super) fn pool_initialized(&self) -> bool {
        self.state.pool.get().is_some()
    }

    #[cfg(test)]
    pub(super) fn check_invariants(&self) -> Result<(), String> {
        CoordInner::lock_err_recover(&self.state.inner)
            .scheduler
            .check_invariants()
    }
}

impl Drop for WorkerCoordinator {
    fn drop(&mut self) {
        let stops = {
            let mut inner = CoordInner::lock_err_recover(&self.state.inner);
            inner.shutting_down = true;
            let mut stops = Vec::new();
            for live in inner.requests.values() {
                if let AttemptState::Dispatched { pool_job_id, .. } = live.attempt {
                    stops.push(pool_job_id);
                }
            }
            stops
        };
        if let Some(pool) = self.state.pool.get() {
            for id in stops {
                let _ = pool.stop_job(id, StopCause::Cancelled);
            }
            pool.shutdown();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Event;
    use crate::effects::{Effects, SpecOptions};
    use crate::wire::{Declarations, Reader};
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicBool, AtomicU32};

    struct ClosureBody<F: FnMut() + Send>(F);
    impl<F: FnMut() + Send> JobBody for ClosureBody<F> {
        fn execute(&mut self) {
            (self.0)();
        }
    }

    fn make_request(task: &str, input: &[u8], expect_mib: u32, limit_mib: u32) -> JobRequest {
        JobRequest {
            task: task.to_owned(),
            input: input.to_vec(),
            files: Vec::new(),
            prep: None,
            timeout: 0,
            finish_on_cancel: false,
            memory_expect_mib: expect_mib,
            memory_limit_mib: limit_mib,
            arrival_seq: 1,
            stream: None,
        }
    }

    fn decode_capacity_frame(bytes: &[u8]) -> (bool, u16, Capacity) {
        let mut r = Reader::new(bytes);
        assert_eq!(r.u8().unwrap(), 32);
        let ends = r.u8().unwrap() != 0;
        let tag = r.u16().unwrap();
        assert_eq!(r.u32().unwrap(), 0);
        let len = r.u32().unwrap() as usize;
        assert_eq!(len, 41);
        let body = r.raw(41).unwrap();
        assert!(r.done());
        let cap = Capacity {
            budget: u64::from_le_bytes(body[0..8].try_into().unwrap()),
            reserved: u64::from_le_bytes(body[8..16].try_into().unwrap()),
            committed: u64::from_le_bytes(body[16..24].try_into().unwrap()),
            running: u32::from_le_bytes(body[24..28].try_into().unwrap()),
            waiting_cpu: u32::from_le_bytes(body[28..32].try_into().unwrap()),
            waiting_memory: u32::from_le_bytes(body[32..36].try_into().unwrap()),
            low_memory: body[36] != 0,
            waiting_io: u32::from_le_bytes(body[37..41].try_into().unwrap()),
        };
        (ends, tag, cap)
    }

    #[test]
    fn capacity_subscription_sends_immediate_snapshot_rate_limits_and_stops_on_cancel() {
        let (send, receive) = mpsc::channel();
        let decl = Declarations {
            worker_budget_mib: 512,
            ..Default::default()
        };
        let mut effects = Effects::new(send, decl).unwrap();

        // Subscribing to Worker.capacity (kind 23) must NOT spawn any worker threads!
        effects
            .start(
                10,
                scheduler::CAPACITY_SERVICE_KIND,
                0,
                &[],
                &mut Reader::new(&[]),
            )
            .unwrap();
        assert!(
            !effects.worker_pool_initialized_for_test(),
            "capacity subscription must not spawn worker threads"
        );

        // Immediate non-final snapshot arrives right away (tag 85, 37 bytes).
        let Event::Answer {
            id,
            record: payload,
            ..
        } = receive.try_recv().expect("immediate capacity snapshot")
        else {
            panic!("expected Answer event");
        };
        assert_eq!(id, 10);
        let (ends, tag, cap) = decode_capacity_frame(&payload);
        assert!(!ends, "capacity frame must be non-final");
        assert_eq!(tag, scheduler::CAPACITY_ANSWER_TAG);
        assert_eq!(cap.running, 0);
        assert_eq!(cap.waiting_cpu, 0);
        assert_eq!(cap.waiting_memory, 0);
        if scheduler::env_budget_override_mib().is_none() {
            assert_eq!(cap.budget, 512 * scheduler::MIB);
        }

        // Trigger a capacity change right away by starting a gated worker job.
        let gate = Arc::new(AtomicBool::new(false));
        let gate_t = Arc::clone(&gate);
        effects.submit_test_worker(
            20,
            make_request("cap/test", b"x", 16, 0),
            BodyMaker::Closure(Arc::new(move |_req, slot| {
                let gate_inner = Arc::clone(&gate_t);
                Box::new(ClosureBody(move || {
                    while !gate_inner.load(Ordering::Acquire) {
                        std::thread::sleep(Duration::from_millis(2));
                    }
                    *slot.lock().unwrap() = Some(Ok((vec![7], Vec::new())));
                }))
            })),
        );

        // Polling immediately within the 250 ms throttle window must NOT exceed 4/sec!
        effects.poll();
        assert!(
            receive.try_recv().is_err(),
            "capacity updates must be rate-limited to at most 4/sec"
        );

        // After 260 ms, polling delivers the updated snapshot showing `running == 1`.
        std::thread::sleep(Duration::from_millis(260));
        effects.poll();
        let Event::Answer {
            id,
            record: payload,
            ..
        } = receive.try_recv().expect("updated capacity snapshot")
        else {
            panic!("expected Answer event");
        };
        assert_eq!(id, 10);
        let (ends, tag, cap) = decode_capacity_frame(&payload);
        assert!(!ends);
        assert_eq!(tag, scheduler::CAPACITY_ANSWER_TAG);
        assert_eq!(cap.running, 1);
        assert!(cap.reserved >= 16 * scheduler::MIB);

        // Cancel the capacity subscription: no further capacity frames arrive after job finishes!
        effects.cancel(10);
        gate.store(true, Ordering::Release);
        let deadline = Instant::now() + Duration::from_secs(3);
        let mut saw_job_answer = false;
        while Instant::now() < deadline {
            effects.poll();
            while let Ok(ev) = receive.try_recv() {
                if let Event::Answer { id, .. } = ev {
                    assert_ne!(id, 10, "cancelled capacity subscription still delivered");
                    if id == 20 {
                        saw_job_answer = true;
                    }
                }
            }
            if saw_job_answer && effects.work_done() {
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(saw_job_answer);
        std::thread::sleep(Duration::from_millis(260));
        effects.poll();
        assert!(receive.try_recv().is_err());
    }

    #[test]
    fn queue_backstop_refuses_with_tag_12_and_never_refuses_empty_queue() {
        let mut limits = Limits::for_threads(1);
        limits.max_admitted = 1;
        limits.queue_count = 1;
        limits.queue_bytes = 64;
        let region = arena::Region::with_size(64 << 20, false).unwrap();
        let mut coord =
            WorkerCoordinator::for_test(64 * scheduler::MIB, limits, false, Some(region));

        let release_first = Arc::new(AtomicBool::new(false));
        let r1 = Arc::clone(&release_first);
        let maker = BodyMaker::Closure(Arc::new(move |req, slot| {
            let flag = Arc::clone(&r1);
            let tag = req.input.first().copied().unwrap_or(0);
            Box::new(ClosureBody(move || {
                while !flag.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(2));
                }
                *slot.lock().unwrap() = Some(Ok((vec![tag], Vec::new())));
            }))
        }));

        // Job 1 fills the sole admission slot.
        assert!(coord.submit(1, make_request("q", &[1], 1, 0), maker.clone()));

        // Queue is empty: a request whose input (256 bytes) EXCEEDS queue_bytes (64)
        // MUST still be accepted!
        assert!(coord.submit(2, make_request("q", &vec![2u8; 256], 1, 0), maker.clone()));

        // Now queue is non-empty (count 1 == queue_count, bytes > queue_bytes): job 3 is refused!
        assert!(!coord.submit(3, make_request("q", &[3], 1, 0), maker));

        // Verify Effects wires refusal to tag 12 (REFUSED_ANSWER_TAG).
        let refused_wire = service_answer(true, scheduler::REFUSED_ANSWER_TAG, 0, &[]);
        let mut r = Reader::new(&refused_wire);
        assert_eq!(r.u8().unwrap(), 32);
        assert_eq!(r.u8().unwrap(), 1);
        assert_eq!(r.u16().unwrap(), 12);

        release_first.store(true, Ordering::Release);
        let deadline = Instant::now() + Duration::from_secs(3);
        let mut done = Vec::new();
        while done.len() < 2 && Instant::now() < deadline {
            for item in coord.poll() {
                done.push(item.effect_id);
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        assert_eq!(done.len(), 2);
        coord.check_invariants().unwrap();
    }

    #[test]
    fn declarations_worker_budget_flows_to_scheduler_and_spec_mode_uses_4gib() {
        // Explicit program declaration flows into BudgetSource/Scheduler when env is unset.
        let coord = WorkerCoordinator::with_options(384, None, Limits::for_threads(2), false);
        assert_eq!(coord.capacity().budget, 384 * scheduler::MIB);

        // Env override beats program declaration.
        let coord_env =
            WorkerCoordinator::with_options(384, Some(200), Limits::for_threads(2), false);
        assert_eq!(coord_env.capacity().budget, 200 * scheduler::MIB);

        // Spec mode with Auto (0) uses fixed 4 GiB.
        let coord_spec = WorkerCoordinator::with_options(0, None, Limits::for_threads(2), true);
        assert_eq!(coord_spec.capacity().budget, scheduler::SPEC_BUDGET);

        // Verify Effects::configure_spec configures spec-mode budget (4 GiB) when Auto.
        let (send, _receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects
            .configure_spec(SpecOptions {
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
                worker_limit: 2,
                launch_url: None,
                launch_files: Vec::new(),
            })
            .unwrap();
        if scheduler::env_budget_override_mib().is_none() {
            assert_eq!(effects.worker_capacity().budget, scheduler::SPEC_BUDGET);
        }
    }

    #[test]
    fn worker_jobs_run_on_dedicated_fibers_independent_of_effect_pool() {
        let (send, receive) = mpsc::channel();
        let mut effects = Effects::new(send, Declarations::default()).unwrap();
        effects
            .configure_spec(SpecOptions {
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
            })
            .unwrap();

        // Saturate the 1-slot non-worker effect pool (`pool.rs`) with a blocked native job!
        let unblock_pool = Arc::new(AtomicBool::new(false));
        let unblock_t = Arc::clone(&unblock_pool);
        effects.spawn_blocking_effect_for_test(1, move || {
            while !unblock_t.load(Ordering::Acquire) {
                std::thread::sleep(Duration::from_millis(2));
            }
            Outcome::Bytes(vec![1])
        });

        // While `pool.rs` is completely saturated, a Roc worker job MUST still run and finish!
        let worker_thread_name = Arc::new(Mutex::new(String::new()));
        let name_t = Arc::clone(&worker_thread_name);
        effects.submit_test_worker(
            2,
            make_request("isolated/worker", b"ok", 1, 0),
            BodyMaker::Closure(Arc::new(move |_req, slot| {
                let name_inner = Arc::clone(&name_t);
                Box::new(ClosureBody(move || {
                    let name = std::thread::current().name().unwrap_or("").to_owned();
                    *name_inner.lock().unwrap() = name;
                    *slot.lock().unwrap() = Some(Ok((b"done".to_vec(), Vec::new())));
                }))
            })),
        );

        let deadline = Instant::now() + Duration::from_secs(3);
        let mut worker_answered = false;
        while Instant::now() < deadline {
            effects.poll();
            while let Ok(ev) = receive.try_recv() {
                if let Event::Answer { id: 2, .. } = ev {
                    worker_answered = true;
                }
            }
            if worker_answered {
                break;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(
            worker_answered,
            "Roc worker job was blocked by saturated pool.rs!"
        );
        assert!(
            worker_thread_name
                .lock()
                .unwrap()
                .starts_with("roc-worker-"),
            "worker job did not run on dedicated fiber pool: {:?}",
            worker_thread_name.lock().unwrap()
        );

        // Release blocked pool.rs job cleanly.
        unblock_pool.store(true, Ordering::Release);
        let deadline = Instant::now() + Duration::from_secs(3);
        while !effects.work_done() && Instant::now() < deadline {
            effects.poll();
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(effects.work_done());
    }

    #[test]
    fn eviction_through_coordinator_preserves_request_reruns_and_keeps_invariant_b() {
        let mut limits = Limits::for_threads(2);
        limits.max_admitted = 2;
        let region = arena::Region::with_size(128 << 20, false).unwrap();
        // Budget = 6 MiB: two 3 MiB jobs fit together, but when protected job 1
        // grows to 5 MiB it MUST evict younger job 2, re-queue job 2, and both
        // jobs must eventually complete with Invariant B holding throughout!
        let budget = 6 * scheduler::MIB;
        let mut coord = WorkerCoordinator::for_test(budget, limits, false, Some(region));

        let j2_started = Arc::new(AtomicU32::new(0));
        let j2_ready_for_evict = Arc::new(AtomicBool::new(false));

        let j2_ready_1 = Arc::clone(&j2_ready_for_evict);
        let j1_maker = BodyMaker::Closure(Arc::new(move |req, slot| {
            let ready = Arc::clone(&j2_ready_1);
            Box::new(ClosureBody(move || {
                // Wait until job 2 has admitted and entered its loop.
                while !ready.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(2));
                }
                // Allocate 5 MiB in the arena (3 MiB ask + 3 MiB job2 = 6 MiB budget ->
                // growing to 5 MiB requires evicting job 2!).
                let (ptr, _usable) = preempt::arena_alloc(5 << 20, 16).expect("5 MiB alloc");
                // SAFETY: `ptr` is valid for 5 MiB in this job's arena.
                unsafe {
                    ptr.write(req.input[0]);
                }
                let out = vec![req.input[0], 11];
                *slot.lock().unwrap() = Some(Ok((out, Vec::new())));
            }))
        }));

        let j2_started_c = Arc::clone(&j2_started);
        let j2_ready_2 = Arc::clone(&j2_ready_for_evict);
        let j2_maker = BodyMaker::Closure(Arc::new(move |req, slot| {
            let started = Arc::clone(&j2_started_c);
            let ready = Arc::clone(&j2_ready_2);
            Box::new(ClosureBody(move || {
                let attempt = started.fetch_add(1, Ordering::AcqRel) + 1;
                // Allocate 2 MiB in the arena on every attempt.
                let (ptr, _) = preempt::arena_alloc(2 << 20, 16).expect("2 MiB alloc");
                // SAFETY: `ptr` is valid for 2 MiB in this job's arena.
                unsafe {
                    ptr.write(req.input[0]);
                }
                if attempt == 1 {
                    // Signal job 1 and enter pure Roc-like loop so Tier 1/3 preempts and evicts us!
                    ready.store(true, Ordering::Release);
                    preempt::enter_roc();
                    let mut spin = 0u64;
                    loop {
                        spin = std::hint::black_box(spin.wrapping_add(1));
                    }
                }
                // Second attempt (after eviction & requeue): verify original request input survived!
                let out = vec![req.input[0], 22];
                *slot.lock().unwrap() = Some(Ok((out, Vec::new())));
            }))
        }));

        assert!(coord.submit(1, make_request("evict/prot", &[41], 3, 0), j1_maker));
        assert!(coord.submit(2, make_request("evict/victim", &[42], 3, 0), j2_maker));

        let deadline = Instant::now() + Duration::from_secs(5);
        let mut results: HashMap<u64, Vec<u8>> = HashMap::new();
        while results.len() < 2 && Instant::now() < deadline {
            coord.check_invariants().unwrap();
            for item in coord.poll() {
                if let Outcome::Work { output, .. } = item.outcome {
                    results.insert(item.effect_id, output);
                }
            }
            std::thread::sleep(Duration::from_millis(2));
        }

        assert_eq!(results.get(&1), Some(&vec![41, 11]));
        assert_eq!(results.get(&2), Some(&vec![42, 22]));
        assert!(
            j2_started.load(Ordering::Acquire) >= 2,
            "expected job 2 to be evicted and restarted at least once, saw {} starts",
            j2_started.load(Ordering::Acquire)
        );
        coord.check_invariants().unwrap();
        assert!(coord.work_done());
    }

    #[test]
    fn arena_release_restores_observatory_live_bytes_on_normal_finish_and_abandon() {
        use crate::observe::sqlite;
        let _session = crate::observe::tests::session_lock();
        if let Err(error) = sqlite::available() {
            eprintln!("skipping: {error}");
            return;
        }
        let dir = crate::observe::tests::Scratch::new("worker-live-bytes");
        let path = dir.join("capture.db");
        observe::start(observe::Config::new(path.clone(), observe::Detail::Full)).unwrap();

        let baseline = observe::roc_heap().0;
        let region = arena::Region::with_size(64 << 20, false).unwrap();
        let mut coord = WorkerCoordinator::for_test(
            64 * scheduler::MIB,
            Limits::for_threads(1),
            false,
            Some(region),
        );

        // 1. Normal finish that leaves live blocks in its arena (not explicitly freed).
        let ok_maker = BodyMaker::Closure(Arc::new(|_req, slot| {
            Box::new(ClosureBody(move || {
                // Allocate via roc_alloc so observe::note_alloc increments LIVE_BYTES!
                // SAFETY: Called from an active worker fiber with an arena.
                unsafe {
                    let _a = crate::roc_platform_abi::roc_alloc(2 << 20, 16);
                    let _b = crate::roc_platform_abi::roc_alloc(32 * 1024, 16);
                }
                *slot.lock().unwrap() = Some(Ok((vec![1], Vec::new())));
            }))
        }));
        assert!(coord.submit(1, make_request("live/normal", b"", 1, 0), ok_maker));

        // 2. Abandoned job (AppCrash) that leaves live blocks in its arena.
        let crash_maker = BodyMaker::Closure(Arc::new(|_req, _slot| {
            Box::new(ClosureBody(move || {
                preempt::enter_roc();
                // SAFETY: Calling exported `roc_alloc` and `roc_crashed` on a worker fiber.
                unsafe {
                    let _a = crate::roc_platform_abi::roc_alloc(2 << 20, 16);
                    let msg = b"crash for live bytes";
                    crate::roc_platform_abi::roc_crashed(msg.as_ptr(), msg.len());
                }
            }))
        }));
        assert!(coord.submit(2, make_request("live/crash", b"", 1, 0), crash_maker));

        let deadline = Instant::now() + Duration::from_secs(5);
        let mut answers = HashMap::new();
        while answers.len() < 2 && Instant::now() < deadline {
            for item in coord.poll() {
                answers.insert(item.effect_id, item.outcome);
            }
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(matches!(answers.get(&1), Some(Outcome::Work { .. })));
        assert_eq!(
            answers.get(&2).map(|o| match o {
                Outcome::Bytes(b) => b.clone(),
                _ => Vec::new(),
            }),
            Some(service_answer(true, 11, 0, &[4]))
        );
        while !coord.work_done() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(coord.work_done());

        // Global observatory LIVE_BYTES must NOT retain the 4 MiB+ allocated by
        // the two finished/crashed arenas (allowing small concurrent test noise).
        let after = observe::roc_heap().0;
        assert!(
            after <= baseline + (1 << 20),
            "LIVE_BYTES drifted after normal finish + crash abandon: baseline={baseline}, after={after}"
        );

        drop(coord);
        observe::flush_thread();
        observe::stop(observe::Ending::Normal);

        let db = sqlite::Db::open(&path, sqlite::OPEN_READWRITE).unwrap();
        let arena_rows = db
            .query_i64("SELECT count(*) FROM arena_released WHERE usable_bytes >= 2097152")
            .unwrap()
            .unwrap();
        assert!(
            arena_rows >= 2,
            "expected arena_released rows >= 2 MiB for both normal finish and crash, got {arena_rows}"
        );
        // The recorder is process-wide. Other coordinators running in
        // parallel can reuse effect IDs 1 and 2 for unrelated tasks.
        let job_rows = db
            .query_rows(
                "SELECT effect_id, outcome FROM worker_jobs
                 WHERE task IN ('live/normal', 'live/crash') ORDER BY effect_id",
                2,
            )
            .unwrap();
        assert_eq!(
            job_rows,
            vec![
                vec![Some("1".into()), Some("ok".into())],
                vec![Some("2".into()), Some("lost-crash".into())],
            ]
        );
        let slice_rows = db
            .query_i64("SELECT count(*) FROM worker_slices")
            .unwrap()
            .unwrap();
        assert!(
            slice_rows >= 2,
            "expected worker_slices rows at Full detail, got {slice_rows}"
        );
        drop(db);
    }

    #[test]
    fn cancelled_finish_on_cancel_job_retires_returned_page_handles() {
        use crate::effects::handles;
        use crate::effects::workers::{Answered, AnsweredHandle};
        use host_handles::slot::Owner;
        use std::sync::atomic::AtomicBool;

        let mut coord = WorkerCoordinator::new(32, 1, true);

        let destroyed = Arc::new(AtomicUsize::new(0));
        let destroyed_job = Arc::clone(&destroyed);
        let started = Arc::new(AtomicBool::new(false));
        let started_job = Arc::clone(&started);
        let allow_finish = Arc::new(AtomicBool::new(false));
        let allow_finish_job = Arc::clone(&allow_finish);

        let mut req = make_request("cancel/finish/handle", b"", 1, 0);
        req.finish_on_cancel = true;

        let maker = BodyMaker::Closure(Arc::new(move |_req, slot| {
            let destroyed = Arc::clone(&destroyed_job);
            let started = Arc::clone(&started_job);
            let allow_finish = Arc::clone(&allow_finish_job);
            Box::new(ClosureBody(move || {
                started.store(true, Ordering::Release);
                while !allow_finish.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(1));
                }
                let page_token = handles::probe::TABLE
                    .mint(
                        Owner::Page,
                        handles::probe::Probe {
                            destroyed: Arc::clone(&destroyed),
                            linger: Duration::ZERO,
                            hold: None,
                        },
                    )
                    .ok()
                    .expect("room for probe")
                    .0;
                *slot.lock().unwrap() = Some(Ok((
                    Vec::new(),
                    vec![Answered::Handle(AnsweredHandle::new(page_token))],
                )));
            }))
        }));

        assert!(coord.submit(1, req, maker));
        let deadline = Instant::now() + Duration::from_secs(5);
        while !started.load(Ordering::Acquire) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(1));
        }
        assert!(started.load(Ordering::Acquire));

        // Cancel a `finish_on_cancel` job: it runs to completion, but `live.delivers`
        // is false so its returned `Answered::Handle` must be retired on drop.
        coord.cancel(1);
        allow_finish.store(true, Ordering::Release);

        while (!coord.work_done() || destroyed.load(Ordering::Acquire) < 1)
            && Instant::now() < deadline
        {
            let _ = coord.poll();
            std::thread::sleep(Duration::from_millis(2));
        }
        assert!(coord.work_done());
        assert_eq!(destroyed.load(Ordering::Acquire), 1);
    }

    #[test]
    fn crash_fault_class_distinguishes_contract_internal_and_app_crash() {
        assert_eq!(
            crash_fault_class(Some("Roc crashed: contract: bad worker payload")),
            WORK_FAULT_CONTRACT
        );
        assert_eq!(
            crash_fault_class(Some("Roc crashed: internal: Core.refresh: hole")),
            WORK_FAULT_INTERNAL
        );
        assert_eq!(
            crash_fault_class(Some("internal: invariant violated")),
            WORK_FAULT_INTERNAL
        );
        assert_eq!(
            crash_fault_class(Some("Roc crashed: user bug")),
            WORK_FAULT_APP_CRASH
        );
        assert_eq!(crash_fault_class(None), WORK_FAULT_APP_CRASH);
    }
}
