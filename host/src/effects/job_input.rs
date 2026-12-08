//! A worker task's clocks and random bytes (N5): `System.random_bytes!`,
//! `System.now_ms!` and `System.monotonic_ms!`, hosted as
//! `roc_job_random_bytes`, `roc_job_clock_now` and
//! `roc_job_clock_monotonic` (`platform/JobInputHost.roc`).
//!
//! Only a worker task may call them (`Effect::JobInput`): a preparation's
//! state must be a function of its input, and the page asks through
//! `System.secure_random` and `System.monotonic`. Anywhere else they answer
//! `WrongContext` and read nothing. They never wait, so they do not mark the
//! run (D7): a job that only reads a clock may still be re-run, and a re-run
//! reads afresh.
//!
//! They reuse the host's sources: CNG for random bytes, under the same
//! 65,536-byte cap as the page's; the Windows wall clock as signed Unix
//! milliseconds; and milliseconds since the process's [`epoch`], which is
//! the epoch of the page's monotonic marks too, so a mark from either side
//! compares with the other.
//!
//! In a spec that does not make time or entropy live, each attempt reads
//! its request's `host_spec_io::inputs::Draws`, keyed by the request's
//! issue order, with the spec's virtual clocks
//! (`docs/internal/t1-spec-io.md`). A `job-inputs` fixture that runs out
//! answers `INPUTS_EXHAUSTED` and fails the spec. Under `record-fixtures`
//! with a `job-inputs` form, every value a job reads is noted, live or
//! simulated, and written as that fixture, so a replay of a recorded
//! connection (an NTLM bind, say) draws the same bytes again.
//!
//! Each answers `[0]` and the value, or one code byte: [`TOO_LARGE`],
//! [`UNAVAILABLE`], a simulation code (160-175), or 254 `WrongContext`.

use super::preempt::{self, StopCause};
use super::workers::{job_effect, reserve_bytes_for_list, with_job_run};
use crate::abi::RocList;
use crate::regional;
use crate::spec::io::{Draw, JobSimulation};
use host_policy::context::{Effect, WrongContext};
use host_spec_io::inputs::{Draws, Inputs};
use std::sync::OnceLock;
use std::time::{Instant, SystemTime};

/// More than 65,536 random bytes were asked for; nothing was drawn. From
/// N's range of job effect answers (`docs/internal/allocations.adoc`).
pub(super) const TOO_LARGE: u8 = 108;
/// Windows could not supply the value.
pub(super) const UNAVAILABLE: u8 = 109;
/// The first byte of an answer that carries a value.
const VALUE: u8 = 0;

/// The process's monotonic epoch: the zero of every `System.Mark`, on the
/// page and in a job. The effect pump fixes it when it starts.
pub(crate) fn epoch() -> Instant {
    static EPOCH: OnceLock<Instant> = OnceLock::new();
    *EPOCH.get_or_init(Instant::now)
}

/// Whether the running app code may read a job's clocks and random bytes.
fn admitted() -> Result<(), u8> {
    crate::context::check(Effect::JobInput).map_err(|_: WrongContext| WrongContext::CODE)
}

/// Run `f` on this attempt's spec draws, from its first simulated read.
fn draws<R>(f: impl FnOnce(&mut Draws) -> R) -> R {
    with_job_run(|run| {
        let ordinal = run.ordinal;
        let draws = run.draws.get_or_insert_with(|| {
            crate::spec::io::with(|io| io.inputs.for_job(ordinal))
                .unwrap_or_else(|| Inputs::default().for_job(ordinal))
        });
        f(draws)
    })
}

/// `record-fixtures` with a `job-inputs` form: note what this attempt drew,
/// so a replay draws exactly the same.
fn record(draw: Draw<'_>) {
    let (ordinal, attempt) = with_job_run(|run| (run.ordinal, run.owner()));
    crate::spec::io::with(|io| io.record_draw(ordinal, attempt, draw));
}

fn value(bytes: &[u8]) -> Vec<u8> {
    let mut answer = Vec::with_capacity(1 + bytes.len());
    answer.push(VALUE);
    answer.extend_from_slice(bytes);
    answer
}

/// `random_bytes!(count)`, with what the spec simulates.
fn random(count: u64, simulation: JobSimulation) -> Result<Vec<u8>, u8> {
    if let Err(code) = admitted() {
        preempt::gate_reserve(reserve_bytes_for_list(1));
        return Err(code);
    }
    if count > regional::MAX_RANDOM {
        preempt::gate_reserve(reserve_bytes_for_list(1));
        return Err(TOO_LARGE);
    }
    let count = count as usize;
    // Reserve the answer before any host value is owned (Rule R3).
    preempt::gate_reserve(reserve_bytes_for_list(1 + count));
    if simulation.entropy {
        return draws(|draws| draws.random(count))
            .map(|bytes| {
                record(Draw::Random(&bytes));
                value(&bytes)
            })
            .map_err(|failure| {
                if failure.fails_spec() {
                    crate::spec::io::fail(failure.to_string());
                }
                failure.code()
            });
    }
    let mut answer = vec![0; 1 + count];
    if crate::win32::crypto::random(&mut answer[1..]) {
        record(Draw::Random(&answer[1..]));
        Ok(answer)
    } else {
        Err(UNAVAILABLE)
    }
}

/// `now_ms!`, with what the spec simulates.
fn now(simulation: JobSimulation) -> Result<Vec<u8>, u8> {
    if let Err(code) = admitted() {
        preempt::gate_reserve(reserve_bytes_for_list(1));
        return Err(code);
    }
    preempt::gate_reserve(reserve_bytes_for_list(9));
    let millis = match simulation.clocks {
        Some((now, _)) => draws(|draws| draws.now(now)),
        None => regional::unix_ms(SystemTime::now()).map_err(|_| UNAVAILABLE)?,
    };
    record(Draw::Now(millis));
    Ok(value(&millis.to_le_bytes()))
}

/// `monotonic_ms!`, with what the spec simulates.
fn monotonic(simulation: JobSimulation) -> Result<Vec<u8>, u8> {
    if let Err(code) = admitted() {
        preempt::gate_reserve(reserve_bytes_for_list(1));
        return Err(code);
    }
    preempt::gate_reserve(reserve_bytes_for_list(9));
    let millis = match simulation.clocks {
        Some((_, mono)) => draws(|draws| draws.monotonic(mono)),
        None => u64::try_from(epoch().elapsed().as_millis()).map_err(|_| UNAVAILABLE)?,
    };
    record(Draw::Monotonic(millis));
    Ok(value(&millis.to_le_bytes()))
}

/// The answer as a fresh Roc list. Every caller path has already reserved
/// arena credit for `result` (Rule R3).
fn owned(result: Result<Vec<u8>, u8>) -> RocList {
    let bytes = match &result {
        Ok(bytes) => bytes.as_slice(),
        Err(code) => std::slice::from_ref(code),
    };
    match RocList::try_owned_bytes(bytes) {
        Some(list) => list,
        None => {
            preempt::set_pending_fate(StopCause::OutOfMemory);
            RocList::EMPTY
        }
    }
}

#[unsafe(no_mangle)]
pub(super) extern "C" fn roc_job_random_bytes(count: u64) -> RocList {
    job_effect(|| owned(random(count, crate::spec::io::job_simulation())))
}

#[unsafe(no_mangle)]
extern "C" fn roc_job_clock_now() -> RocList {
    job_effect(|| owned(now(crate::spec::io::job_simulation())))
}

#[unsafe(no_mangle)]
extern "C" fn roc_job_clock_monotonic() -> RocList {
    job_effect(|| owned(monotonic(crate::spec::io::job_simulation())))
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;
    use host_policy::context::Context;

    /// What the three effects answer from `context`: a value in a task,
    /// and `WrongContext` alone anywhere else. Shared with the worker
    /// tests that run it in a real job.
    pub(in crate::effects) fn answers_in(context: Context) {
        let refused = [WrongContext::CODE];
        let permitted = Effect::JobInput.permits(context);
        for (name, list) in [
            ("random", roc_job_random_bytes(4)),
            ("now", roc_job_clock_now()),
            ("monotonic", roc_job_clock_monotonic()),
        ] {
            let bytes = list.bytes().to_vec();
            // SAFETY: Each answer is a fresh list only this test holds.
            unsafe { list.release_bytes() };
            if permitted {
                assert_eq!(bytes.first(), Some(&VALUE), "{name} in {context:?}");
            } else {
                assert_eq!(bytes, refused, "{name} in {context:?}");
            }
        }
        let past_cap = roc_job_random_bytes(regional::MAX_RANDOM + 1);
        let expected = if permitted {
            TOO_LARGE
        } else {
            WrongContext::CODE
        };
        assert_eq!(past_cap.bytes(), [expected]);
        // SAFETY: A fresh list only this test holds.
        unsafe { past_cap.release_bytes() };
    }

    #[test]
    fn only_a_worker_task_reads_a_jobs_clocks_and_random_bytes() {
        for context in Context::ALL {
            std::thread::spawn(move || {
                let _guard = crate::context::stand_in(context);
                answers_in(context);
            })
            .join()
            .unwrap();
        }
    }

    #[test]
    fn a_task_draws_what_it_asks_for_under_the_cap() {
        let live = JobSimulation::default();
        let _guard = crate::context::stand_in(Context::Task);
        assert_eq!(random(0, live), Ok(vec![VALUE]));
        assert_eq!(
            random(regional::MAX_RANDOM, live).map(|a| a.len()),
            Ok(65_537)
        );
        assert_eq!(random(regional::MAX_RANDOM + 1, live), Err(TOO_LARGE));
        let ms = i64::from_le_bytes(word(now(live)));
        assert!(
            ms > 1_700_000_000_000,
            "the wall clock reads Unix milliseconds"
        );
    }

    #[test]
    fn a_jobs_marks_share_the_pages_epoch_and_never_go_back() {
        let live = JobSimulation::default();
        let _guard = crate::context::stand_in(Context::Task);
        let first = u64::from_le_bytes(word(monotonic(live)));
        let second = u64::from_le_bytes(word(monotonic(live)));
        assert!(second >= first);
        assert!(first <= u64::try_from(epoch().elapsed().as_millis()).unwrap());
    }

    fn word(answer: Result<Vec<u8>, u8>) -> [u8; 8] {
        answer.unwrap()[1..].try_into().unwrap()
    }

    #[test]
    fn in_a_spec_a_job_reads_its_own_draws_and_the_virtual_clocks() {
        let spec = JobSimulation {
            clocks: Some((1_000, 25)),
            entropy: true,
        };
        // Each attempt starts its request's stream again; another request
        // has a stream of its own. A fresh thread is a fresh attempt here.
        let attempt = |ordinal: u64| {
            std::thread::spawn(move || {
                let _guard = crate::context::stand_in(Context::Task);
                with_job_run(|run| run.ordinal = ordinal);
                let first = random(5, spec).unwrap();
                let rest = random(3, spec).unwrap();
                let now = i64::from_le_bytes(word(now(spec)));
                let mono = u64::from_le_bytes(word(monotonic(spec)));
                ([&first[1..], &rest[1..]].concat(), now, mono)
            })
            .join()
            .unwrap()
        };
        let (bytes, now, mono) = attempt(3);
        assert_eq!(bytes, Inputs::default().for_job(3).random(8).unwrap());
        assert_eq!((now, mono), (1_000, 25));
        assert_eq!(attempt(3).0, bytes, "a re-run draws the same bytes");
        assert_ne!(attempt(4).0, bytes, "each job has its own stream");
    }

    #[test]
    fn a_job_drawing_past_its_job_inputs_fails_the_spec() {
        use host_spec_io::fixture::JobInputs;
        let entropy = JobSimulation {
            clocks: None,
            entropy: true,
        };
        let time = JobSimulation {
            clocks: Some((5, 0)),
            entropy: true,
        };
        let _failures = crate::spec::io::FAILURE_TESTS
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        std::thread::spawn(move || {
            let _guard = crate::context::stand_in(Context::Task);
            let fixture =
                JobInputs::parse("roc-spec-io 1 job-inputs\njob 9\nrandom hex 0102\nnow 77\n")
                    .unwrap();
            with_job_run(|run| run.draws = Some(Inputs::new(fixture).for_job(9)));
            assert_eq!(random(2, entropy), Ok(vec![VALUE, 1, 2]));
            assert_eq!(i64::from_le_bytes(word(now(time))), 77);
            assert_eq!(i64::from_le_bytes(word(now(time))), 5);
            assert_eq!(
                random(1, entropy),
                Err(host_spec_io::codes::INPUTS_EXHAUSTED)
            );
            assert_eq!(
                crate::spec::io::check_failure(),
                Err("job 9 drew more random bytes than its job-inputs fixture holds".into())
            );
            assert_eq!(crate::spec::io::check_failure(), Ok(()));
        })
        .join()
        .unwrap();
    }
}
