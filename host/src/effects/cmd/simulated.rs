//! Simulated processes (T2): in a spec without `(live-effects cmd)`, a
//! granted launch is served by `host_spec_io`'s process simulator.
//!
//! The order is the real launch's: the caller context and the grant
//! ([`super::admit`], whose [`Admitted`] proof the simulator asks for, so a
//! fixture cannot grant anything), then the checks the shell makes without
//! the machine (the program's name, the batch-file rule, each argument,
//! `cwd` and `env`), then the fixture. The fixture decides whether the
//! program exists. A program with no fixture answers 160, deterministically,
//! and nothing real starts.
//!
//! A simulated child lives in the same process slot (kind 40) as a real
//! one, so it is exclusive, moves when a request or an answer carries it,
//! and is killed when the slot retires. Its output goes through the same
//! `host_cmd::Pipes` buffers. Where the simulator answers `Pending`, the job
//! parks: on the spec's virtual clock for a scripted `wait`, which
//! `advance-time` moves; with `(live-effects time)` on Windows' clock; and
//! until a stop for a child that waits for something the job will not do.
//! Nothing owned lives on the fiber across a park: output is kept in the
//! slot's state until the answer's list is reserved (Rule R3).

use super::launch;
use super::process::{self, Child, KILLED_EXIT_CODE};
use super::{
    Admitted, BATCH_FILE, CLOSED, Detail, FILE_ARGUMENT, Failure, INVALID_ARGUMENT,
    INVALID_PROGRAM, INVALID_SETTING, NOT_FOUND, TOO_LARGE, UNAVAILABLE, WRONG_CONTEXT, too_many,
};
use crate::effects::{preempt, waits};
use host_cmd::request::{Arg, Program, Request};
use host_cmd::{Consumer, ProgramRefusal, Stream};
use host_net::io::IoFailure;
use host_spec_io::codes::SimFailure;
use host_spec_io::fixture::SimArg;
use host_spec_io::process::{
    Exit, Launch, LaunchFailure, ProcAnswer, Program as SimProgram, SimProcess, Until,
};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

/// A simulated child, in its process slot.
pub(crate) struct Sim {
    state: Mutex<SimState>,
}

struct SimState {
    process: SimProcess,
    /// Output taken from the simulator, kept here (not on the fiber) until
    /// the answer's list is reserved.
    stash: Vec<u8>,
    /// `output!`'s exit code and stdout length, with both streams in
    /// `stash`.
    collected: Option<(u32, usize)>,
}

impl Sim {
    fn lock(&self) -> MutexGuard<'_, SimState> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// `kill!`, a stop, or the slot retiring: the child ends.
    pub(crate) fn kill(&self) {
        self.lock().process.kill();
    }
}

/// A simulator failure as the job's answer. One that means the spec no
/// longer describes the app (a mismatch) also fails the spec.
fn sim_failure(failure: SimFailure) -> Failure {
    if failure.fails_spec() {
        crate::spec::io::fail(failure.to_string());
    }
    Failure::from(failure.code())
}

/// The checks the shell makes without the machine, in the real launch's
/// order, and the arguments as a fixture names them.
fn check(request: &Request) -> Result<(SimProgram, Vec<SimArg>), Failure> {
    let program = match &request.program {
        Program::Named(name) => {
            launch::check_named_program(name)?;
            SimProgram::Named(name.clone())
        }
        Program::Asset(alias) => {
            if super::launch::asset_relative(alias).is_none() {
                return Err(NOT_FOUND.into());
            }
            SimProgram::Asset(alias.clone())
        }
    };
    let mut args = Vec::with_capacity(request.args.len());
    for (index, arg) in request.args.iter().enumerate() {
        args.push(match arg {
            Arg::Text(text) => SimArg::Text(text.clone()),
            Arg::Asset(alias) => {
                if super::launch::asset_relative(alias).is_none() {
                    return Err(NOT_FOUND.into());
                }
                SimArg::Asset(alias.clone())
            }
            Arg::File {
                token,
                start,
                len,
                size,
            } => {
                let path = launch::resolve_whole_file(*token, *start, *len, *size, index)?;
                let name = path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .map(str::to_owned)
                    .ok_or(Failure {
                        code: FILE_ARGUMENT,
                        detail: Detail::U32(index as u32),
                    })?;
                SimArg::File(name)
            }
        });
    }
    let name = match &request.program {
        Program::Named(name) => host_cmd::search_name(name),
        Program::Asset(alias) => super::launch::asset_relative(alias).unwrap_or_default(),
    };
    match host_cmd::check_program(&name) {
        Ok(()) => {}
        Err(ProgramRefusal::BatchFile) => return Err(BATCH_FILE.into()),
        Err(_) => return Err(INVALID_PROGRAM.into()),
    }
    if let Some(index) = args
        .iter()
        .position(|arg| matches!(arg, SimArg::Text(text) if text.contains('\0')))
    {
        return Err(Failure {
            code: INVALID_ARGUMENT,
            detail: Detail::U32(index as u32),
        });
    }
    launch::validate_cwd(request.cwd.as_deref())?;
    if host_cmd::env::block(&[], &request.env).is_err() {
        return Err(INVALID_SETTING.into());
    }
    Ok((program, args))
}

/// With `record-fixtures`, the log of the run to record if the spec names
/// the request's program: the shell then starts it for real.
pub(super) fn recorder_for(
    request: &Request,
) -> Result<Option<Arc<Mutex<crate::spec::io::RunLog>>>, Failure> {
    let (program, args) = check(request)?;
    Ok(super::with_spec_io(|io| io.record(&program, &args)).flatten())
}

/// Start the next scripted run of the request's program.
pub(super) fn launch(
    admitted: &Admitted,
    request: &Request,
    consumer: Consumer,
) -> Result<Child, Failure> {
    let (program, args) = check(request)?;
    // Request validation passed; mark this attempt non-re-runnable before
    // launching the simulated child (D7).
    preempt::mark_active_run();
    let now = super::simulation_now();
    let launched = super::with_spec_io(|io| {
        io.programs.launch(
            admitted,
            Launch {
                program: &program,
                args: &args,
                stderr: request.stderr,
                consumer,
            },
            now,
        )
    })
    .unwrap_or(Err(LaunchFailure::Sim(SimFailure::NoFixture)));
    match launched {
        Ok(process) => Ok(Child::Simulated(Arc::new(Sim {
            state: Mutex::new(SimState {
                process,
                stash: Vec::new(),
                collected: None,
            }),
        }))),
        Err(LaunchFailure::NotFound) => Err(NOT_FOUND.into()),
        Err(LaunchFailure::TooMany) => Err(too_many(process::APP_CAP)),
        Err(LaunchFailure::Unavailable(code)) => Err(Failure {
            code: UNAVAILABLE,
            detail: Detail::U32(code),
        }),
        Err(LaunchFailure::Sim(failure)) => Err(sim_failure(failure)),
    }
}

/// The simulated child `token` names, if the running job holds one.
fn lookup(token: u64) -> Result<Arc<Sim>, Failure> {
    match process::lookup_child(token).map_err(Failure::from)? {
        Child::Simulated(sim) => Ok(sim),
        Child::Real(_) => Err(CLOSED.into()),
    }
}

/// Park the job until what the simulated child waits for may have
/// happened.
fn park(until: Until) -> Result<(), Failure> {
    let deadline = match until {
        Until::Time(at) => Some(at),
        Until::Input { .. } | Until::InputClosed | Until::Stalled(_) | Until::Running => None,
    };
    let parked = match deadline.and_then(super::simulation_instant) {
        Some(at) => waits::sleep_until(at),
        None => waits::park_on_simulation(deadline),
    };
    parked.map_err(|_| Failure::from(WRONG_CONTEXT))
}

/// What a finished operation answered, without the bytes it may have
/// stashed.
enum Settled<T> {
    Ready(T),
    End,
    Failed(Failure),
}

/// Run `op` on the child at the simulation's time until it settles,
/// parking while it answers `Pending`. `op` stashes any output and
/// answers its size.
fn settle<T>(
    token: u64,
    mut op: impl FnMut(&mut SimState, u64) -> ProcAnswer<T>,
) -> Result<Settled<T>, Failure> {
    loop {
        let now = super::simulation_now();
        let answer = {
            let sim = lookup(token)?;
            let mut state = sim.lock();
            op(&mut state, now)
        };
        match answer {
            ProcAnswer::Pending(until) => park(until)?,
            ProcAnswer::Ready(value) => return Ok(Settled::Ready(value)),
            ProcAnswer::End => return Ok(Settled::End),
            ProcAnswer::TooLarge { limit } => {
                return Ok(Settled::Failed(Failure {
                    code: TOO_LARGE,
                    detail: Detail::U64(limit as u64),
                }));
            }
            ProcAnswer::Failed(failure) => return Ok(Settled::Failed(io_failure(failure))),
            ProcAnswer::Mismatch(mismatch) => {
                return Ok(Settled::Failed(sim_failure(SimFailure::Mismatch(mismatch))));
            }
        }
    }
}

fn io_failure(failure: IoFailure) -> Failure {
    match failure {
        IoFailure::Closed => CLOSED.into(),
        IoFailure::Unavailable(code) => Failure {
            code: UNAVAILABLE,
            detail: Detail::U32(code),
        },
        _ => Failure {
            code: UNAVAILABLE,
            detail: Detail::U32(0),
        },
    }
}

fn take_stash(token: u64) -> Result<Vec<u8>, Failure> {
    Ok(std::mem::take(&mut lookup(token)?.lock().stash))
}

/// What a read of a simulated child's output answered.
pub(super) enum Read {
    Bytes(Vec<u8>),
    End,
}

/// `Process.stdout` and `Process.stderr`: up to `max` bytes, waiting while
/// the child has written nothing more. `reserve` is called with the
/// answer's size before the bytes leave the slot.
pub(super) fn read(
    token: u64,
    stream: Stream,
    max: usize,
    reserve: impl Fn(usize),
) -> Result<Read, Failure> {
    let settled = settle(token, |state, now| {
        match state.process.read(stream, max.max(1), now) {
            ProcAnswer::Ready(bytes) => {
                let n = bytes.len();
                state.stash = bytes;
                ProcAnswer::Ready(n)
            }
            other => other.without_value(),
        }
    })?;
    match settled {
        Settled::Ready(n) => {
            reserve(n);
            Ok(Read::Bytes(take_stash(token)?))
        }
        Settled::End => Ok(Read::End),
        Settled::Failed(failure) => Err(failure),
    }
}

/// `Process.write!`. Drops `bytes` before any park so nothing owned lives on
/// the fiber stack across `wait_park` (Rule R2).
pub(super) fn write(token: u64, bytes: Vec<u8>) -> Result<(), Failure> {
    let answer = {
        let now = super::simulation_now();
        let sim = lookup(token)?;
        let mut state = sim.lock();
        state.process.write(&bytes, now)
    };
    drop(bytes);
    match answer {
        ProcAnswer::Ready(()) | ProcAnswer::End => Ok(()),
        ProcAnswer::Pending(until) => park(until),
        ProcAnswer::TooLarge { limit } => Err(Failure {
            code: TOO_LARGE,
            detail: Detail::U64(limit as u64),
        }),
        ProcAnswer::Failed(failure) => Err(io_failure(failure)),
        ProcAnswer::Mismatch(mismatch) => Err(sim_failure(SimFailure::Mismatch(mismatch))),
    }
}

/// `Process.close_input!`. A mismatch still fails the spec.
pub(super) fn close_input(token: u64) -> Result<(), Failure> {
    match settle(token, |state, now| state.process.close_input(now))? {
        Settled::Failed(failure) if failure.code != CLOSED => Err(failure),
        _ => Ok(()),
    }
}

/// `Process.wait!`: the child's exit code; a killed child's is 1, as for
/// a real one.
pub(super) fn wait(token: u64) -> Result<u32, Failure> {
    match settle(token, |state, now| state.process.wait(now))? {
        Settled::Ready(exit) => Ok(exit_code(exit)),
        Settled::End => Ok(KILLED_EXIT_CODE),
        Settled::Failed(failure) => Err(failure),
    }
}

fn exit_code(exit: Exit) -> u32 {
    match exit {
        Exit::Code(code) => code as u32,
        Exit::Killed => KILLED_EXIT_CODE,
    }
}

/// What `output!` collected from a simulated child.
pub(super) struct Collected {
    pub(super) exit: u32,
    pub(super) stdout: Vec<u8>,
    pub(super) stderr: Vec<u8>,
}

/// `output!`: wait for the child to exit and both streams to end, then
/// take everything. `reserve` is called with the size first.
pub(super) fn collect(token: u64, reserve: impl Fn(usize)) -> Result<Collected, Failure> {
    let settled = settle(token, |state, now| match state.process.output(now) {
        ProcAnswer::Ready(output) => {
            let size = output.stdout.len() + output.stderr.len();
            state.collected = Some((exit_code(output.exit), output.stdout.len()));
            state.stash = output.stdout;
            state.stash.extend(output.stderr);
            ProcAnswer::Ready(size)
        }
        other => other.without_value(),
    })?;
    match settled {
        Settled::Ready(size) => {
            reserve(size);
            let sim = lookup(token)?;
            let mut state = sim.lock();
            let (exit, out_len) = state.collected.take().unwrap_or((KILLED_EXIT_CODE, 0));
            let mut stdout = std::mem::take(&mut state.stash);
            let stderr = stdout.split_off(out_len.min(stdout.len()));
            Ok(Collected {
                exit,
                stdout,
                stderr,
            })
        }
        Settled::End => Ok(Collected {
            exit: KILLED_EXIT_CODE,
            stdout: Vec::new(),
            stderr: Vec::new(),
        }),
        Settled::Failed(failure) => Err(failure),
    }
}

/// `ProcAnswer` without a value, for the answers that carry none.
trait WithoutValue {
    fn without_value<U>(self) -> ProcAnswer<U>;
}

impl<T> WithoutValue for ProcAnswer<T> {
    fn without_value<U>(self) -> ProcAnswer<U> {
        match self {
            ProcAnswer::Ready(_) => unreachable!("a ready answer carries its value"),
            ProcAnswer::End => ProcAnswer::End,
            ProcAnswer::TooLarge { limit } => ProcAnswer::TooLarge { limit },
            ProcAnswer::Failed(failure) => ProcAnswer::Failed(failure),
            ProcAnswer::Pending(until) => ProcAnswer::Pending(until),
            ProcAnswer::Mismatch(mismatch) => ProcAnswer::Mismatch(mismatch),
        }
    }
}
