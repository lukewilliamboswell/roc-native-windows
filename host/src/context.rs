//! The caller context of the running app code: the shell of
//! `host_policy::context`.
//!
//! The startup pass is open on this thread while `roc_engine_register`
//! runs; a worker job says whether it runs a preparation or a task; the
//! window and engine threads otherwise run page turns. Any other thread
//! runs no app code.

use crate::abi::{ThreadRole, thread_role};
use crate::effects::preempt;
use host_policy::context::{Context, Effect, WrongContext};

#[cfg(test)]
thread_local! {
    /// A context host tests stand in for, on a thread that runs no job.
    static STAND_IN: std::cell::Cell<Option<Context>> = const { std::cell::Cell::new(None) };
}

/// Where the app code calling the host on this thread runs.
pub(crate) fn current() -> Context {
    if crate::grants::in_startup() {
        return Context::Startup;
    }
    if let Some(context) = preempt::active_job_context() {
        return context;
    }
    #[cfg(test)]
    if let Some(context) = STAND_IN.get() {
        return context;
    }
    match thread_role() {
        Some(ThreadRole::Window | ThreadRole::Engine) => Context::PageTurn,
        Some(ThreadRole::Worker) | None => Context::Elsewhere,
    }
}

/// Admit a call to `effect` from the running app code, or refuse it.
pub(crate) fn check(effect: Effect) -> Result<(), WrongContext> {
    effect.check(current())
}

/// Stand in for `context` on this thread, which runs no job, until the
/// guard drops: for host tests that call effects directly.
#[cfg(test)]
pub(crate) fn stand_in(context: Context) -> StandIn {
    StandIn(STAND_IN.replace(Some(context)))
}

#[cfg(test)]
pub(crate) struct StandIn(Option<Context>);

#[cfg(test)]
impl Drop for StandIn {
    fn drop(&mut self) {
        STAND_IN.set(self.0);
    }
}
