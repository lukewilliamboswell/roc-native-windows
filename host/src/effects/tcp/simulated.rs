//! Simulated connections (T2): in a spec without `(live-effects tcp)`, a
//! granted connect is served by `host_spec_io`'s network from the spec's
//! `tcp-fixture` forms.
//!
//! The order is the real connect's: the caller context, then the policy on
//! the name as written ([`super::admit`]), whose [`super::Admitted`] proof
//! the network asks for, so a fixture cannot grant anything. A granted
//! endpoint with no fixture answers 160, deterministically, and nothing
//! real is opened.
//!
//! A simulated connection is the real `host_net::conn::Connection`, fed by
//! the transcript instead of a socket, in a connection slot (kind 24) like
//! a real one: exclusive, moved when a request or an answer carries it,
//! closed when the slot retires. Every read bound, the StartTLS guard and
//! the close states are the real ones. Where the transcript answers
//! `Pending`, the job parks: on the spec's virtual clock for a scripted
//! `wait` (which `advance-time` moves) or the connection's `io_timeout`,
//! with `(live-effects time)` on Windows' clock, and until a stop for a
//! read the transcript will never answer with no timeout. Nothing owned
//! lives on the fiber across a park (Rule R2): the bytes a read answers
//! leave the slot only once the job has nothing more to wait for.
//!
//! A client frame that differs from the transcript answers 162 and fails
//! the spec, naming the fixture, the connection, the byte offset and the
//! fixture line.

use super::conn::{self, E_INVALIDARG, Failure, MintError, Opening, ReadKind};
use crate::effects::preempt;
use crate::effects::waits;
use host_net::budget::IoTimeout;
use host_net::io::IoFailure;
use host_net::tls::TlsFailure;
use host_spec_io::codes::SimFailure;
use host_spec_io::fixture::TlsOutcome;
use host_spec_io::net::{Answer, ConnectFailure, Connected, Mode, Opening as SimOpening, Upgrade};
use host_spec_io::transcript::Until;

/// Whether this process runs a spec that simulates TCP.
pub(super) fn simulates() -> bool {
    crate::spec::io::with(|io| !io.live_tcp).unwrap_or(false)
}

/// The time a simulated connection runs on, in milliseconds. Tests'
/// simulations run on real time: the spec's clocks are process-wide, and
/// another test that runs a spec may leave them virtual.
pub(super) fn now() -> u64 {
    #[cfg(test)]
    if crate::spec::io::standing_in_for_test() {
        return crate::spec::io::live_now();
    }
    crate::spec::io::simulation_now()
}

/// With real clocks, the instant a simulation's millisecond `at` falls on;
/// `None` on the spec's virtual clock.
fn instant(at: u64) -> Option<std::time::Instant> {
    #[cfg(test)]
    if crate::spec::io::standing_in_for_test() {
        return Some(crate::spec::io::live_instant(at));
    }
    crate::spec::io::real_instant(at)
}

/// Park the job until the simulation's millisecond `deadline`, or with
/// `None` until a stop.
fn park(deadline: Option<u64>) -> Result<(), Failure> {
    let parked = match deadline.and_then(instant) {
        Some(at) => waits::sleep_until(at),
        None => waits::park_on_simulation(deadline),
    };
    parked.map_err(|_| Failure::WrongContext)
}

/// A simulator failure as the job's answer. One that means the spec no
/// longer describes the app (a mismatch) also fails the spec.
fn sim_failure(failure: SimFailure) -> Failure {
    if failure.fails_spec() {
        crate::spec::io::fail(failure.to_string());
    }
    Failure::Sim(failure.code())
}

/// A fixture's TLS failure as the shell's.
fn failure_of(outcome: TlsOutcome) -> TlsFailure {
    match outcome {
        TlsOutcome::Ok => TlsFailure::HandshakeFailed(E_INVALIDARG),
        TlsOutcome::UnknownIssuer => TlsFailure::UnknownIssuer,
        TlsOutcome::Expired => TlsFailure::Expired,
        TlsOutcome::NameMismatch => TlsFailure::NameMismatch,
        TlsOutcome::HandshakeFailed(status) => TlsFailure::HandshakeFailed(status),
    }
}

/// The shell's TLS failure as a fixture writes it, for the recorder.
pub(super) fn outcome_of(failure: TlsFailure) -> TlsOutcome {
    match failure {
        TlsFailure::UnknownIssuer => TlsOutcome::UnknownIssuer,
        TlsFailure::Expired => TlsOutcome::Expired,
        TlsFailure::NameMismatch => TlsOutcome::NameMismatch,
        TlsFailure::HandshakeFailed(status) => TlsOutcome::HandshakeFailed(status),
    }
}

/// A simulated connect, decided at once: the slot's token or why it
/// failed, and the simulation's millisecond it is answered at (`None`: the
/// connect is never answered, so `connect_timeout` decides). Plain data,
/// so it may live on the fiber while the job waits for that time.
#[derive(Clone, Copy)]
pub(super) struct Decided {
    pub(super) result: Result<u64, Failure>,
    pub(super) at: Option<u64>,
}

/// Open the next scripted connection to the admitted endpoint. A
/// connection that opens takes its slot now, so nothing owned waits on the
/// fiber; [`connect`] then waits for the time it is answered at.
pub(super) fn open(admitted: &super::Admitted, opening: &Opening) -> Decided {
    // A simulated connect touches the outside world as a real one does: the
    // job is never re-run (D7).
    preempt::mark_active_run();
    let mode = if opening.tls { Mode::Tls } else { Mode::Plain };
    let now = now();
    let opened = crate::spec::io::with(|io| io.network.connect(admitted, mode, now)).unwrap_or(
        SimOpening::At {
            at: now,
            outcome: Connected::Failed(ConnectFailure::Sim(SimFailure::NoFixture)),
        },
    );
    match opened {
        SimOpening::Silent => Decided {
            result: Err(Failure::ConnectTimedOut),
            at: None,
        },
        SimOpening::At { at, outcome } => {
            let result =
                match outcome {
                    Connected::Ok(sim) => conn::mint(opening, Some(sim))
                        .map(|token| token.0)
                        .map_err(|err| match err {
                            MintError::Full(limit) => Failure::TooManyConnections(u64::from(limit)),
                            MintError::Pending(_) => {
                                Failure::TooManyConnections(u64::from(conn::PER_OWNER_CAP))
                            }
                        }),
                    Connected::Failed(failure) => Err(match failure {
                        ConnectFailure::Refused => Failure::Refused,
                        ConnectFailure::Unreachable => Failure::Unreachable,
                        ConnectFailure::NameNotFound => Failure::NameNotFound,
                        ConnectFailure::Unavailable(code) => Failure::ConnectUnavailable(code),
                        ConnectFailure::Tls(outcome) => Failure::Tls(failure_of(outcome)),
                        ConnectFailure::Sim(failure) => sim_failure(failure),
                    }),
                };
            Decided {
                result,
                at: Some(at),
            }
        }
    }
}

/// Wait for the time a simulated connect is answered at, within
/// `connect_timeout_ms` of the simulation's time now. A connect answered
/// later, or never, times out at that budget.
pub(super) fn connect(decided: Decided, connect_timeout_ms: u32) -> Result<u64, Failure> {
    let limit = now().saturating_add(u64::from(connect_timeout_ms));
    match decided.at {
        Some(at) if at <= limit => {
            while now() < at {
                park(Some(at))?;
            }
            decided.result
        }
        _ => {
            while now() < limit {
                park(Some(limit))?;
            }
            if let Ok(token) = decided.result {
                conn::abandon(host_handles::token::Token(token));
            }
            Err(Failure::ConnectTimedOut)
        }
    }
}

/// The connection's `io_timeout`, from the simulation's time now.
fn io_deadline(token: u64) -> Result<Option<u64>, Failure> {
    let timeout: IoTimeout = conn::io_timeout(token)?;
    Ok(timeout.deadline(now()))
}

/// What a step on a simulated connection answered, without its bytes.
enum Step<T> {
    Done(T),
    Wait(Until),
}

/// Run `op` on the simulated connection at the simulation's time until it
/// is done, parking while it waits: until the transcript's time, or the
/// `io_timeout` (then `TimedOut`), whichever is first.
fn settle<T>(
    token: u64,
    mut op: impl FnMut(&mut host_spec_io::net::SimConnection, u64) -> Result<Step<T>, Failure>,
) -> Result<T, Failure> {
    let deadline = io_deadline(token)?;
    loop {
        let now = now();
        let step = {
            let conn = conn::get(token)?;
            let mut state = conn.lock();
            let sim = state.sim.as_mut().ok_or(Failure::Dead)?;
            op(sim, now)?
        };
        let until = match step {
            Step::Done(value) => return Ok(value),
            Step::Wait(until) => until,
        };
        if deadline.is_some_and(|at| now >= at) {
            return Err(Failure::Io(IoFailure::TimedOut));
        }
        let wake = match until {
            Until::Time(at) => Some(at),
            Until::Client { .. } | Until::ClientTls | Until::Silent => None,
        };
        let next = match (wake, deadline) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        };
        park(next)?;
    }
}

/// `read!` or one line of `lines`.
pub(super) fn read(token: u64, kind: ReadKind) -> Result<Vec<u8>, Failure> {
    settle(token, |sim, now| {
        let answer = match kind {
            ReadKind::Bytes(n) => sim.read(n, now),
            ReadKind::Line => sim.read_line(now),
        }
        .map_err(|_| Failure::Io(IoFailure::Unavailable(E_INVALIDARG)))?;
        match answer {
            Answer::Ready(bytes) => Ok(Step::Done(bytes)),
            Answer::Failed(failure) => Err(Failure::Io(failure)),
            Answer::Pending(until) => Ok(Step::Wait(until)),
            Answer::Mismatch(mismatch) => Err(sim_failure(SimFailure::Mismatch(mismatch))),
        }
    })
}

/// `write!`: the transcript takes the bytes at once, or names where they
/// differ.
pub(super) fn write(token: u64, bytes: &[u8]) -> Result<(), Failure> {
    settle(token, |sim, now| match sim.write(bytes, now) {
        Answer::Ready(()) | Answer::Pending(_) => Ok(Step::Done(())),
        Answer::Failed(failure) => Err(Failure::Io(failure)),
        Answer::Mismatch(mismatch) => Err(sim_failure(SimFailure::Mismatch(mismatch))),
    })
}

/// `start_tls!`: the StartTLS guard, then the transcript's `starttls` line
/// and its outcome. A failed handshake closes the connection.
pub(super) fn start_tls(token: u64) -> Result<(), Failure> {
    settle(token, |sim, now| {
        match sim
            .start_tls(now)
            .map_err(|_| Failure::Io(IoFailure::Unavailable(E_INVALIDARG)))?
        {
            Upgrade::Upgraded => Ok(Step::Done(())),
            Upgrade::Refused(refusal) => Err(conn::refused(refusal)),
            Upgrade::Failed(outcome) => Err(Failure::Tls(failure_of(outcome))),
            Upgrade::Pending(until) => Ok(Step::Wait(until)),
            Upgrade::Mismatch(mismatch) => Err(sim_failure(SimFailure::Mismatch(mismatch))),
        }
    })
}
