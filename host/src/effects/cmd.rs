//! `Win.Cmd`: running other programs from worker tasks (plan §10).
//!
//! The hosted functions are `roc_cmd_*` (`platform/CmdHost.roc`), reached
//! only from `platform/Cmd.roc`, so an app that does not use `Cmd` links
//! none of this (D11). Every call checks, in order:
//!
//! 1. the caller context: a worker task only (`Effect::Wait`, since each
//!    call is a waiting effect). A preparation and the page get 254
//!    `WrongContext`;
//! 2. the grant: `Win.Features.cmd` in the sealed table, or 253
//!    `NotPermitted`, and no process is created;
//! 3. in a spec, whether `Cmd` is live (`(live-effects cmd)`). Otherwise the
//!    spec's process simulator plays the program ([`simulated`]), given the
//!    proof the grant check passed; a program with no fixture answers 160.
//!
//! A process is an exclusive handle of kind 40 in the heap
//! ([`process::TABLE`]), real or simulated. `spawn!` mints an empty slot
//! first (`roc_cmd_mint`), so Roc holds the box, then fills it; `output!`
//! mints and retires a slot of its own, so a stop ends its child too (D6).
//! Both mark the run (D7): a job that started a process is never re-run.

mod launch;
mod process;
mod simulated;

use super::handles;
use super::preempt::{self, StopCause};
use super::waits;
use super::workers::{job_effect, reserve_bytes_for_handles, reserve_bytes_for_list, with_job_run};
use crate::abi::{RocBox, RocList, try_box_worker_handle};
use host_cmd::request::{self, Request};
use host_cmd::{Consumer, Stream};
use host_handles::table::Refused;
use host_handles::token::Token;
use host_policy::context::{Effect, WrongContext};
use host_policy::grants::Feature;
use host_spec_io::fixture::StartOutcome;
use process::{Child, ChildKind};
use std::ptr::null_mut;

/// The answer codes of `Cmd`'s hosted functions: P's range of job effect
/// answers (112-143), H's `Closed`, and the platform's shared codes.
/// `platform/Cmd.roc` decodes them.
/// The program, or a packaged file `arg_asset` names, does not exist.
pub(crate) const NOT_FOUND: u8 = 112;
/// The program is a batch file, which the platform refuses to run directly.
pub(crate) const BATCH_FILE: u8 = 113;
/// The program's name cannot name a file Windows runs: empty, a NUL, a
/// `"`, or an alternate data stream.
pub(crate) const INVALID_PROGRAM: u8 = 114;
/// The argument at the `u32` index that follows holds a NUL.
pub(crate) const INVALID_ARGUMENT: u8 = 115;
/// The app holds as many processes as it may; the `u64` limit follows.
pub(crate) const TOO_MANY: u8 = 116;
/// `output!` collected more than its limit, the `u64` that follows.
pub(crate) const TOO_LARGE: u8 = 117;
/// Windows refused; its error, a `u32`, follows.
pub(crate) const UNAVAILABLE: u8 = 118;
/// The file argument at the `u32` index that follows has no path of its
/// own (a job built it) or is a slice of a file.
pub(crate) const FILE_ARGUMENT: u8 = 119;
/// `cwd` or an `env` variable cannot be given to Windows: an empty or
/// NUL-holding folder, or a bad variable name or value.
pub(crate) const INVALID_SETTING: u8 = 120;
/// The platform sent a request the host cannot read: a contract
/// violation, which crashes the job.
pub(crate) const CONTRACT: u8 = 121;
/// The handle names no live process of this job: sent away, dropped, or
/// a `spawn!` that failed (H's `Closed`).
pub(crate) const CLOSED: u8 = 48;
/// The app did not register `Win.Features.cmd` (D16).
pub(crate) const NOT_PERMITTED: u8 = 253;
pub(crate) const WRONG_CONTEXT: u8 = WrongContext::CODE;

/// The most `output!` collects from each stream.
pub(crate) const OUTPUT_LIMIT: usize = 16 * 1024 * 1024;
/// The most one read of a spawned process's output answers.
pub(crate) const READ_CHUNK: usize = host_cmd::pipes::READ_CHUNK;

#[cfg(test)]
thread_local! {
    /// Whether host tests on this thread stand in for an app with the
    /// grant. Tests run no startup pass.
    static TEST_GRANT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Stand in for an app that registered `Win.Features.cmd` on this thread.
#[cfg(test)]
pub(crate) fn grant_for_test(on: bool) {
    TEST_GRANT.set(on);
}

#[cfg(test)]
thread_local! {
    /// A spec's simulation that host tests on this thread stand in for.
    /// Tests install no process-wide spec.
    static TEST_SPEC: std::cell::RefCell<Option<std::sync::Arc<std::sync::Mutex<crate::spec::io::SpecIo>>>> =
        const { std::cell::RefCell::new(None) };
}

/// Stand in for a spec without `(live-effects cmd)` on this thread.
#[cfg(test)]
pub(crate) fn simulate_for_test(
    io: Option<std::sync::Arc<std::sync::Mutex<crate::spec::io::SpecIo>>>,
) {
    TEST_SPEC.with(|spec| *spec.borrow_mut() = io);
}

/// The time a simulated child runs on, in milliseconds. Tests' simulations
/// run on real time: the spec's clocks are process-wide, and another test
/// that runs a spec may leave them virtual.
fn simulation_now() -> u64 {
    #[cfg(test)]
    if TEST_SPEC.with(|spec| spec.borrow().is_some()) {
        return crate::spec::io::live_now();
    }
    crate::spec::io::simulation_now()
}

/// With real clocks, the instant a simulated child's millisecond `at`
/// falls on; `None` on the spec's virtual clock.
fn simulation_instant(at: u64) -> Option<std::time::Instant> {
    #[cfg(test)]
    if TEST_SPEC.with(|spec| spec.borrow().is_some()) {
        return Some(crate::spec::io::live_instant(at));
    }
    crate::spec::io::real_instant(at)
}

/// Runs `f` on the spec's simulation, if this process runs a spec.
fn with_spec_io<R>(f: impl FnOnce(&mut crate::spec::io::SpecIo) -> R) -> Option<R> {
    #[cfg(test)]
    if let Some(io) = TEST_SPEC.with(|spec| spec.borrow().clone()) {
        return Some(f(&mut io.lock().unwrap_or_else(|p| p.into_inner())));
    }
    crate::spec::io::with(f)
}

/// Whether the app registered `Win.Features.cmd`.
fn granted() -> bool {
    #[cfg(test)]
    if TEST_GRANT.get() {
        return true;
    }
    crate::grants::sealed().is_some_and(|grants| grants.has(Feature::Cmd))
}

/// The proof the grant check passed, which the spec's process simulator
/// asks for (`host_spec_io::process::CmdAdmitted`). Only [`admit`] makes
/// one.
pub(crate) struct Admitted(());

impl host_spec_io::process::CmdAdmitted for Admitted {}

/// A failure answer: its code and what follows it. Plain data, so it may
/// live on the fiber across a park.
#[derive(Clone, Copy)]
struct Failure {
    code: u8,
    detail: Detail,
}

#[derive(Clone, Copy)]
enum Detail {
    None,
    U32(u32),
    U64(u64),
}

impl From<u8> for Failure {
    fn from(code: u8) -> Self {
        Failure {
            code,
            detail: Detail::None,
        }
    }
}

impl From<launch::Refused> for Failure {
    fn from(refused: launch::Refused) -> Self {
        Failure {
            code: refused.code,
            detail: refused.detail.map_or(Detail::None, Detail::U32),
        }
    }
}

impl Failure {
    fn small(self) -> Small {
        let mut out = Small::of(&[self.code]);
        match self.detail {
            Detail::None => {}
            Detail::U32(n) => out.extend(&n.to_le_bytes()),
            Detail::U64(n) => out.extend(&n.to_le_bytes()),
        }
        out
    }
}

/// A short answer, held without allocating: plain data, so it may live on
/// the fiber across a park, and its list is reserved only once the call
/// has nothing left to wait for (Rule R3).
#[derive(Clone, Copy)]
struct Small {
    bytes: [u8; SMALL_ANSWER],
    len: usize,
}

impl Small {
    const EMPTY: Small = Small {
        bytes: [0; SMALL_ANSWER],
        len: 0,
    };

    fn of(bytes: &[u8]) -> Small {
        let mut out = Small::EMPTY;
        out.extend(bytes);
        out
    }

    fn extend(&mut self, bytes: &[u8]) {
        self.bytes[self.len..self.len + bytes.len()].copy_from_slice(bytes);
        self.len += bytes.len();
    }
}

/// A call's answer: a short one, or one built from output whose list the
/// call reserved before it took the output.
enum Answer {
    Small(Small),
    Reserved(Vec<u8>),
}

fn too_many(limit: u32) -> Failure {
    Failure {
        code: TOO_MANY,
        detail: Detail::U64(u64::from(limit)),
    }
}

/// Sentinel token carrying a refused cap `limit` from `roc_cmd_mint` to
/// `roc_cmd_spawn`. Bits 16–23 (the handle kind) are zero, so no valid handle
/// kind can ever match it and every other operation treats it as `Closed`.
fn cap_sentinel(limit: u32) -> u64 {
    u64::from(limit) << 32
}

fn cap_limit_from_sentinel(token: u64) -> u32 {
    let limit = (token >> 32) as u32;
    if limit == 0 { process::APP_CAP } else { limit }
}

/// The checks before anything happens: context, then grant. The proof
/// they passed is what a simulated launch needs.
fn admit() -> Result<Admitted, u8> {
    crate::context::check(Effect::Wait).map_err(|_| WRONG_CONTEXT)?;
    if !granted() {
        return Err(NOT_PERMITTED);
    }
    Ok(Admitted(()))
}

/// Whether this process runs a spec that simulates `Cmd`.
fn simulated() -> bool {
    with_spec_io(|io| !io.live_cmd).unwrap_or(false)
}

/// Start `request` for real, or in a spec that simulates `Cmd`, as the
/// process simulator plays it. Admission has passed.
fn start(admitted: &Admitted, request: Request, consumer: Consumer) -> Result<Child, Failure> {
    if simulated() {
        // `record-fixtures`: a program the spec names runs for real, and
        // what it does is written as its fixture.
        if let Some(log) = simulated::recorder_for(&request)? {
            return launch::launch(request, consumer, Some(log.clone()))
                .map(Child::Real)
                .map_err(|refused| {
                    let start = match (refused.code, refused.detail) {
                        (NOT_FOUND, _) => Some(StartOutcome::NotFound),
                        (UNAVAILABLE, detail) => {
                            Some(StartOutcome::Unavailable(detail.unwrap_or(0)))
                        }
                        _ => None,
                    };
                    if let Some(start) = start {
                        log.lock().unwrap_or_else(|p| p.into_inner()).failed(start);
                    }
                    Failure::from(refused)
                });
        }
        return simulated::launch(admitted, &request, consumer);
    }
    Ok(Child::Real(launch::launch(request, consumer, None)?))
}

/// The checks for a call on a process the job already holds: only the
/// context. A process exists only if the grant admitted its launch.
fn in_task() -> Result<(), u8> {
    crate::context::check(Effect::Wait).map_err(|_| WRONG_CONTEXT)
}

/// The longest short answer: a code and a `u64`.
const SMALL_ANSWER: usize = 16;

fn reserve_small() {
    preempt::gate_reserve(reserve_bytes_for_list(SMALL_ANSWER));
}

/// The answer list, from what the call reserved.
fn answer(bytes: &[u8]) -> RocList {
    RocList::try_owned_bytes(bytes).unwrap_or_else(|| {
        preempt::set_pending_fate(StopCause::OutOfMemory);
        RocList::EMPTY
    })
}

/// The list for a call's answer, once it waits for nothing more.
fn respond(result: Result<Answer, Failure>) -> RocList {
    let small = match result {
        Ok(Answer::Reserved(bytes)) => return answer(&bytes),
        Ok(Answer::Small(small)) => small,
        Err(failure) => failure.small(),
    };
    reserve_small();
    answer(&small.bytes[..small.len])
}

fn done() -> Answer {
    Answer::Small(Small::EMPTY)
}

/// Mint an empty process slot owned by the running attempt, publishing pending
/// drops first and waiting for the reaper when retired slots on their way will
/// make room (H7). Returns the cap that refused when genuinely full. Call with
/// no owned host values on the fiber stack (Rule R2).
fn mint_or_wait() -> Result<Token, u32> {
    loop {
        let attempt = with_job_run(|run| {
            run.publish();
            match process::TABLE.mint(run.owner(), process::Process::empty()) {
                Ok(token) => {
                    run.minted(token);
                    Ok(token)
                }
                Err(Refused::AtCap { pending, limit, .. }) => Err((pending, limit, run.owner())),
            }
        });
        match attempt {
            Ok(token) => return Ok(token),
            Err((false, limit, _)) => return Err(limit),
            Err((true, limit, owner)) => {
                if waits::wait_for_slot(process::KIND, || !process::TABLE.has_room(owner, 1))
                    .is_err()
                {
                    return Err(limit);
                }
            }
        }
    }
}

/// The registration: `Win.Features.cmd`, with no grant. It makes the
/// process kind's table, so the reaper knows the kind before any process
/// crosses the wire.
#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_cmd() -> u8 {
    crate::grants::register(Feature::Cmd, || {
        std::sync::LazyLock::force(&process::TABLE);
    })
}

/// `roc_cmd_mint`: an empty process slot for `spawn!` to fill, or, when
/// the call is not admitted or the app/job is at its cap, a box carrying a
/// kind-0 sentinel (encoding the refusing cap limit). `roc_cmd_spawn` then
/// answers why.
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_mint() -> RocBox {
    job_effect(|| {
        let minted = if admit().is_ok() {
            Some(mint_or_wait())
        } else {
            None
        };
        preempt::gate_reserve(reserve_bytes_for_handles(1));
        match minted {
            Some(Ok(token)) => return handles::slot_box(token),
            Some(Err(limit)) => try_box_worker_handle(cap_sentinel(limit)),
            None => try_box_worker_handle(0),
        }
        .unwrap_or_else(|| {
            preempt::set_pending_fate(StopCause::OutOfMemory);
            null_mut()
        })
    })
}

/// `roc_cmd_spawn`: start the request in the slot `roc_cmd_mint` gave.
/// Answers an empty list, or a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_spawn(token: u64, request: RocList) -> RocList {
    job_effect(|| {
        let decoded = request::decode(request.bytes());
        // SAFETY: The caller transferred one reference to `request`.
        unsafe { request.release_bytes() };
        respond(spawn(token, decoded))
    })
}

fn spawn(token: u64, decoded: Result<Request, request::Malformed>) -> Result<Answer, Failure> {
    let admitted = admit()?;
    let request = decoded.map_err(|_| Failure::from(CONTRACT))?;
    if Token(token).kind() != process::KIND {
        return Err(too_many(cap_limit_from_sentinel(token)));
    }
    let child = start(
        &admitted,
        request,
        Consumer::Stream {
            capacity: host_cmd::pipes::STREAM_CAPACITY,
        },
    )?;
    process::fill(token, child).map_err(|child| {
        child.kill();
        Failure::from(CLOSED)
    })?;
    Ok(done())
}

/// `roc_cmd_output`: run the request to its end and collect its output.
/// Answers `[0]`, the exit code (`u32`), the stdout length (`u32`), stdout
/// and stderr; or a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_output(request: RocList) -> RocList {
    job_effect(|| {
        let result = output(request);
        // SAFETY: The caller transferred one reference to `request`.
        unsafe { request.release_bytes() };
        respond(result)
    })
}

fn output(request_list: RocList) -> Result<Answer, Failure> {
    let admitted = admit()?;
    // Check framing before minting, then drop the decoded `Request` so no
    // owned host value lives on the fiber stack across `mint_or_wait` (Rule R2).
    if request::decode(request_list.bytes()).is_err() {
        return Err(Failure::from(CONTRACT));
    }
    let token = mint_or_wait().map_err(too_many)?;
    let request = request::decode(request_list.bytes()).map_err(|_| Failure::from(CONTRACT))?;
    let result = collect(&admitted, token.0, request);
    // The child has ended, or is ended now: the slot goes to the reaper.
    with_job_run(|run| handles::heap().retire_owned(token.slot_ref(), run.owner()));
    result
}

fn collect(admitted: &Admitted, token: u64, request: Request) -> Result<Answer, Failure> {
    let child = start(
        admitted,
        request,
        Consumer::Collect {
            limit: OUTPUT_LIMIT,
        },
    )?;
    let real = matches!(child, Child::Real(_));
    process::fill(token, child).map_err(|child| {
        child.kill();
        Failure::from(CLOSED)
    })?;
    let reserve = |size| preempt::gate_reserve(reserve_bytes_for_list(9 + size));
    let (exit, stdout, stderr) = if real {
        match process::collect(token, reserve)? {
            process::Collected::Done {
                exit,
                stdout,
                stderr,
            } => (exit, stdout, stderr),
            process::Collected::TooLarge { limit } => {
                return Err(Failure {
                    code: TOO_LARGE,
                    detail: Detail::U64(limit as u64),
                });
            }
            process::Collected::Failed(code) => {
                return Err(Failure {
                    code: UNAVAILABLE,
                    detail: Detail::U32(code),
                });
            }
        }
    } else {
        let collected = simulated::collect(token, reserve)?;
        (collected.exit, collected.stdout, collected.stderr)
    };
    let mut out = Vec::with_capacity(9 + stdout.len() + stderr.len());
    out.push(0);
    out.extend(exit.to_le_bytes());
    out.extend((stdout.len() as u32).to_le_bytes());
    out.extend(stdout);
    out.extend(stderr);
    Ok(Answer::Reserved(out))
}

/// `roc_cmd_read`: up to `max` bytes of the child's stdout (`stream` 0)
/// or stderr (1). Answers `[0]` and the bytes, `[1]` at the end of the
/// stream, or a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_read(token: u64, stream: u64, max: u64) -> RocList {
    job_effect(|| respond(read(token, stream, max)))
}

fn read(token: u64, stream: u64, max: u64) -> Result<Answer, Failure> {
    in_task()?;
    let stream = match stream {
        0 => Stream::Stdout,
        1 => Stream::Stderr,
        _ => return Err(CONTRACT.into()),
    };
    preempt::mark_active_run();
    let max = usize::try_from(max).unwrap_or(usize::MAX).min(READ_CHUNK);
    let reserve = |n| preempt::gate_reserve(reserve_bytes_for_list(1 + n));
    match process::child_kind(token)? {
        ChildKind::Simulated => Ok(match simulated::read(token, stream, max, reserve)? {
            simulated::Read::Bytes(bytes) => {
                let mut out = Vec::with_capacity(1 + bytes.len());
                out.push(0);
                out.extend(bytes);
                Answer::Reserved(out)
            }
            simulated::Read::End => Answer::Small(Small::of(&[1])),
        }),
        ChildKind::Real => Ok(match process::read(token, stream, max, reserve)? {
            process::Read::Bytes(bytes) => {
                let mut out = Vec::with_capacity(1 + bytes.len());
                out.push(0);
                out.extend(bytes);
                Answer::Reserved(out)
            }
            process::Read::End => Answer::Small(Small::of(&[1])),
            process::Read::Failed(error) => {
                return Err(Failure {
                    code: UNAVAILABLE,
                    detail: Detail::U32(error),
                });
            }
        }),
    }
}

/// `roc_cmd_write`: write all of `bytes` to the child's input. Answers an
/// empty list, or a failure (`Closed` once the input is closed).
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_write(token: u64, bytes: RocList) -> RocList {
    job_effect(|| {
        let copy = bytes.bytes().to_vec();
        // SAFETY: The caller transferred one reference to `bytes`.
        unsafe { bytes.release_bytes() };
        respond(write(token, copy))
    })
}

fn write(token: u64, copy: Vec<u8>) -> Result<Answer, Failure> {
    in_task()?;
    preempt::mark_active_run();
    match process::child_kind(token)? {
        ChildKind::Simulated => simulated::write(token, copy)?,
        ChildKind::Real => process::write(token, copy)?,
    }
    Ok(done())
}

/// `roc_cmd_close_input`: close the child's input. Answers an empty list,
/// or `WrongContext`.
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_close_input(token: u64) -> RocList {
    job_effect(|| respond(close_input(token)))
}

fn close_input(token: u64) -> Result<Answer, Failure> {
    in_task()?;
    preempt::mark_active_run();
    match process::child_kind(token) {
        Ok(ChildKind::Real) => {
            if let Ok(shared) = process::lookup(token) {
                shared.close_input();
            }
        }
        Ok(ChildKind::Simulated) => simulated::close_input(token)?,
        Err(_) => {}
    }
    Ok(done())
}

/// `roc_cmd_wait`: wait for the direct child to exit. Answers `[0]` and
/// its exit code (`u32`), or a failure.
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_wait(token: u64) -> RocList {
    job_effect(|| {
        respond(wait(token).map(|code| {
            let mut out = Small::of(&[0]);
            out.extend(&code.to_le_bytes());
            Answer::Small(out)
        }))
    })
}

fn wait(token: u64) -> Result<u32, Failure> {
    in_task()?;
    preempt::mark_active_run();
    match process::child_kind(token)? {
        ChildKind::Simulated => simulated::wait(token),
        ChildKind::Real => process::wait(token).map_err(Failure::from),
    }
}

/// `roc_cmd_kill`: end the child and everything it started. Does not wait.
/// Answers an empty list, or `WrongContext`.
#[unsafe(no_mangle)]
extern "C" fn roc_cmd_kill(token: u64) -> RocList {
    job_effect(|| {
        respond(in_task().map_err(Failure::from).map(|()| {
            preempt::mark_active_run();
            if let Ok(child) = process::lookup_child(token) {
                child.kill();
            }
            done()
        }))
    })
}

#[cfg(test)]
mod tests;
