//! Simulated processes: programs scripted from fixtures, and the runs they
//! serve.
//!
//! **Policy first.** [`Programs::launch`] takes a [`CmdAdmitted`]: the
//! proof that the app registered `Win.Features.cmd`. Only the host crate's
//! grant check implements it, and no fixture carries one, so a spec that
//! scripts a program for an app without the grant still gets
//! `NotPermitted` before the simulation is asked.
//!
//! **Programs** are matched as the app names them: `Cmd.new("git")` is
//! [`Program::Named`] `"git"`, and `Cmd.asset("tool")` is
//! [`Program::Asset`] `"tool"`. No `PATH` search is simulated.
//!
//! **Output** goes through [`host_cmd::Pipes`], the same bounded buffers a
//! real child's pipes fill, with the same `stderr` setting. A streamed
//! buffer that is full pauses the simulated child exactly where a real one
//! would block in its write, so the stall `Stderr::Pipe` documents happens
//! in a spec too, deterministically. `output!` collects both streams up to
//! its limit and fails past it, as for real.
//!
//! **Time.** The child's script runs on virtual time. A `wait` runs from
//! when the event before it finished. Writing output finishes at once,
//! unless the buffer was full, in which case it finishes when the job's
//! read made room. Reading input finishes when the job wrote it.
//!
//! **Input.** A run that scripts `stdin` or `stdin-closed` checks every byte
//! the job writes, as a transcript checks a client. A run that scripts
//! neither accepts and discards input. `output!` gives the child no input:
//! it is closed at launch.

use crate::bytes::preview;
use crate::codes::{Mismatch, SimFailure, Unit};
use crate::fixture::{ArgsRule, Line, ProcEvent, ProcessFixture, RunScript, SimArg, StartOutcome};
use host_cmd::{Consumer, Pipes, Stderr, Stream, Taken};
use host_net::io::IoFailure;
use std::collections::BTreeMap;

/// The proof that the app was granted `Win.Features.cmd`. Only the host
/// crate's grant check implements it.
pub trait CmdAdmitted {}

/// A program as the app names it.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Program {
    /// `Cmd.new(name)`: a name or a path, exactly as written.
    Named(String),
    /// `Cmd.asset(alias)`: a packaged program, by catalog alias.
    Asset(String),
}

impl std::fmt::Display for Program {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Program::Named(name) => write!(f, "{name:?}"),
            Program::Asset(alias) => write!(f, "(asset {alias:?})"),
        }
    }
}

/// A launch, as the app asked for it.
#[derive(Clone, Copy, Debug)]
pub struct Launch<'a> {
    pub program: &'a Program,
    /// Packaged and held files by alias and name, which every machine
    /// agrees on, not by their real paths.
    pub args: &'a [SimArg],
    pub stderr: Stderr,
    /// `spawn!` streams; `output!` collects.
    pub consumer: Consumer,
}

/// Why a simulated launch failed: P's `RunError`, less what the shell
/// decides itself (`NotPermitted`, the live-process cap), plus the
/// simulation's own failures.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LaunchFailure {
    NotFound,
    /// The fixture scripts `start too-many`; the shell answers
    /// `TooManyProcesses` with its own limit.
    TooMany,
    Unavailable(u32),
    Sim(SimFailure),
}

#[derive(Debug)]
struct Entry {
    fixture: String,
    script: ProcessFixture,
    served: usize,
}

/// Every program a spec scripted.
#[derive(Debug, Default)]
pub struct Programs {
    programs: BTreeMap<Program, Entry>,
}

/// A fixture is already bound to this program.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AlreadyScripted(pub Program);

impl Programs {
    pub fn new() -> Self {
        Programs::default()
    }

    /// Binds `fixture` (named as the spec names it) to a program.
    pub fn script(
        &mut self,
        program: Program,
        fixture: &str,
        script: ProcessFixture,
    ) -> Result<(), AlreadyScripted> {
        if self.programs.contains_key(&program) {
            return Err(AlreadyScripted(program));
        }
        self.programs.insert(
            program,
            Entry {
                fixture: fixture.to_owned(),
                script,
                served: 0,
            },
        );
        Ok(())
    }

    /// Starts the next scripted run of the program, at virtual time `now`.
    pub fn launch(
        &mut self,
        _admitted: &impl CmdAdmitted,
        launch: Launch<'_>,
        now: u64,
    ) -> Result<SimProcess, LaunchFailure> {
        let Some(entry) = self.programs.get_mut(launch.program) else {
            return Err(LaunchFailure::Sim(SimFailure::NoFixture));
        };
        let Some(run) = entry.script.runs.get(entry.served) else {
            return Err(LaunchFailure::Sim(SimFailure::Exhausted {
                served: entry.served,
            }));
        };
        entry.served += 1;
        let index = entry.served;
        if let ArgsRule::Exactly(expected) = &run.args
            && let Some(detail) = args_differ(expected, launch.args)
        {
            return Err(LaunchFailure::Sim(SimFailure::Mismatch(Mismatch {
                fixture: entry.fixture.clone(),
                unit: Unit::Run(index),
                offset: None,
                line: Some(run.line),
                detail,
            })));
        }
        match run.start {
            StartOutcome::Ok => {}
            StartOutcome::NotFound => return Err(LaunchFailure::NotFound),
            StartOutcome::TooMany => return Err(LaunchFailure::TooMany),
            StartOutcome::Unavailable(code) => return Err(LaunchFailure::Unavailable(code)),
        }
        Ok(SimProcess::new(&entry.fixture, index, run, launch, now))
    }

    /// Programs whose runs were not all used: `(program, used, scripted)`.
    pub fn unused(&self) -> Vec<(Program, usize, usize)> {
        self.programs
            .iter()
            .filter(|(_, e)| e.served < e.script.runs.len())
            .map(|(p, e)| (p.clone(), e.served, e.script.runs.len()))
            .collect()
    }
}

fn args_differ(expected: &[SimArg], got: &[SimArg]) -> Option<String> {
    for (i, (want, have)) in expected.iter().zip(got).enumerate() {
        if want != have {
            return Some(format!(
                "argument {} is {have}; the fixture expects {want}",
                i + 1
            ));
        }
    }
    (expected.len() != got.len()).then(|| {
        format!(
            "the app passed {} arguments; the fixture expects {}",
            got.len(),
            expected.len()
        )
    })
}

/// How a run ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Exit {
    Code(i32),
    /// `kill!`, a stop, or output past `output!`'s limit.
    Killed,
}

/// What a job waits for on a simulated process.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Until {
    /// Virtual time reaching this millisecond.
    Time(u64),
    /// The job writing this many more bytes of input.
    Input { bytes: usize },
    /// The job calling `close_input!`.
    InputClosed,
    /// The child is blocked writing to this stream, whose buffer is full
    /// and which the job is not reading: the documented `Stderr::Pipe`
    /// stall. Only a stop ends it.
    Stalled(Stream),
    /// The script has no more events and no `exit`: the child runs until
    /// it is killed.
    Running,
}

/// The answer to an operation on a simulated process.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProcAnswer<T> {
    Ready(T),
    /// The stream ended and every byte was read.
    End,
    /// `output!`: a stream passed the limit.
    TooLarge {
        limit: usize,
    },
    Failed(IoFailure),
    Pending(Until),
    /// The job departed from the script. The job's answer is
    /// [`crate::codes::MISMATCH`] and the spec fails; the child is killed.
    Mismatch(Mismatch),
}

/// What `output!` returns.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Output {
    pub exit: Exit,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

/// Where the child's script is stopped.
enum Block {
    At(Until),
    Exited,
}

/// One simulated run: [`host_cmd`]'s pipe buffers, fed by a script.
#[derive(Debug)]
pub struct SimProcess {
    fixture: String,
    run: usize,
    events: Vec<Line<ProcEvent>>,
    cursor: usize,
    /// Bytes of the current output event already written.
    written: usize,
    /// Whether the current output event has found its buffer full.
    blocked: bool,
    pipes: Pipes,
    stderr: Stderr,
    consumer: Consumer,
    /// Bytes written to each stream, for `output!`'s limit.
    produced: [usize; 2],
    overflowed: bool,
    ended: [bool; 2],
    finished_at: u64,
    strict_input: bool,
    expected_input: Vec<u8>,
    /// The input offset each `stdin` event ends at, by event index.
    input_ends: Vec<usize>,
    input_received: usize,
    input_arrivals: Vec<(usize, u64)>,
    input_closed_at: Option<u64>,
    exit: Option<Exit>,
    problem: Option<Mismatch>,
}

fn slot(stream: Stream) -> usize {
    match stream {
        Stream::Stdout => 0,
        Stream::Stderr => 1,
    }
}

impl SimProcess {
    fn new(fixture: &str, run: usize, script: &RunScript, launch: Launch<'_>, now: u64) -> Self {
        let mut expected_input = Vec::new();
        let mut input_ends = Vec::with_capacity(script.events.len());
        for entry in &script.events {
            if let ProcEvent::Stdin(bytes) = &entry.event {
                expected_input.extend_from_slice(bytes);
            }
            input_ends.push(expected_input.len());
        }
        let collect = matches!(launch.consumer, Consumer::Collect { .. });
        SimProcess {
            fixture: fixture.to_owned(),
            run,
            events: script.events.clone(),
            cursor: 0,
            written: 0,
            blocked: false,
            pipes: Pipes::new(launch.consumer, launch.stderr),
            stderr: launch.stderr,
            consumer: launch.consumer,
            produced: [0, 0],
            overflowed: false,
            ended: [false, launch.stderr != Stderr::Pipe],
            finished_at: now,
            strict_input: script.reads_input(),
            expected_input,
            input_ends,
            input_received: 0,
            input_arrivals: Vec::new(),
            input_closed_at: collect.then_some(now),
            exit: None,
            problem: None,
        }
    }

    fn mismatch(&mut self, offset: Option<usize>, line: Option<usize>, detail: String) -> Mismatch {
        let m = Mismatch {
            fixture: self.fixture.clone(),
            unit: Unit::Run(self.run),
            offset,
            line,
            detail,
        };
        self.end_child(Exit::Killed);
        m
    }

    fn end_child(&mut self, exit: Exit) {
        if self.exit.is_none() {
            self.exit = Some(exit);
        }
        self.deliver_ends();
    }

    /// A finished child's pipes break; each end reaches its buffer once
    /// there is room to post the read that sees it.
    fn deliver_ends(&mut self) {
        for stream in [Stream::Stdout, Stream::Stderr] {
            let i = slot(stream);
            if self.ended[i] {
                continue;
            }
            if self.overflowed {
                self.ended[i] = true;
            } else if self.pipes.next_read(stream).is_some() {
                self.pipes
                    .on_end(stream)
                    .expect("a read was posted a moment ago");
                self.ended[i] = true;
            }
        }
    }

    fn input_time(&self, end: usize) -> u64 {
        self.input_arrivals
            .iter()
            .find(|(count, _)| *count >= end)
            .map_or(self.finished_at, |&(_, at)| at)
    }

    /// Runs the child's script as far as it can go at virtual time `now`.
    fn pump(&mut self, now: u64) -> Block {
        loop {
            if self.exit.is_some() {
                self.deliver_ends();
                return Block::Exited;
            }
            let Some(entry) = self.events.get(self.cursor) else {
                return Block::At(Until::Running);
            };
            let line = entry.line;
            match &entry.event {
                ProcEvent::Wait(ms) => {
                    let done = self.finished_at.saturating_add(*ms);
                    if now < done {
                        return Block::At(Until::Time(done));
                    }
                    self.finished_at = done;
                }
                ProcEvent::Stdout(bytes) | ProcEvent::Stderr(bytes) => {
                    let target = match (&entry.event, self.stderr) {
                        (ProcEvent::Stdout(_), _) | (_, Stderr::MergeStdout) => {
                            Some(Stream::Stdout)
                        }
                        (_, Stderr::Pipe) => Some(Stream::Stderr),
                        (_, Stderr::Discard) => None,
                    };
                    if let Some(stream) = target {
                        let bytes = bytes.clone();
                        if let Some(until) = self.write_out(stream, &bytes) {
                            return Block::At(until);
                        }
                        if self.overflowed {
                            continue;
                        }
                        if self.blocked {
                            self.finished_at = self.finished_at.max(now);
                        }
                    }
                    self.written = 0;
                    self.blocked = false;
                }
                ProcEvent::Stdin(_) => {
                    let end = self.input_ends[self.cursor];
                    if self.input_received < end {
                        if self.input_closed_at.is_some() {
                            let detail = format!(
                                "the child reads {} more of input, but its input is closed",
                                end - self.input_received
                            );
                            let offset = Some(self.input_received);
                            self.problem = Some(self.mismatch(offset, Some(line), detail));
                            continue;
                        }
                        return Block::At(Until::Input {
                            bytes: end - self.input_received,
                        });
                    }
                    self.finished_at = self.finished_at.max(self.input_time(end));
                }
                ProcEvent::StdinClosed => match self.input_closed_at {
                    Some(at) => self.finished_at = self.finished_at.max(at),
                    None => return Block::At(Until::InputClosed),
                },
                ProcEvent::Exit(code) => {
                    let code = *code;
                    self.cursor += 1;
                    self.end_child(Exit::Code(code));
                    continue;
                }
            }
            self.cursor += 1;
        }
    }

    /// Writes the rest of the current output event to `stream`. Returns
    /// what the child waits for if the buffer filled.
    fn write_out(&mut self, stream: Stream, bytes: &[u8]) -> Option<Until> {
        while self.written < bytes.len() {
            let Some(ask) = self.pipes.next_read(stream) else {
                self.blocked = true;
                return Some(Until::Stalled(stream));
            };
            let n = ask.min(bytes.len() - self.written);
            self.pipes
                .on_read(stream, &bytes[self.written..self.written + n])
                .expect("the read asked for at least this much");
            self.written += n;
            self.produced[slot(stream)] += n;
            if let Consumer::Collect { limit } = self.consumer
                && self.produced[slot(stream)] > limit
            {
                // The shell ends a child that passes output!'s limit.
                self.overflowed = true;
                self.end_child(Exit::Killed);
                return None;
            }
        }
        None
    }

    fn until(&mut self, now: u64) -> Option<Until> {
        match self.pump(now) {
            Block::At(until) => Some(until),
            Block::Exited => None,
        }
    }

    fn take_problem<T>(&mut self) -> Option<ProcAnswer<T>> {
        self.problem.take().map(ProcAnswer::Mismatch)
    }

    /// The job reads up to `max` bytes of `stream` (`Process.stdout`,
    /// `Process.stderr`) at virtual time `now`.
    pub fn read(&mut self, stream: Stream, max: usize, now: u64) -> ProcAnswer<Vec<u8>> {
        let until = self.until(now);
        if let Some(problem) = self.take_problem() {
            return problem;
        }
        let answer = match self.pipes.take(stream, max) {
            Taken::Bytes(bytes) => ProcAnswer::Ready(bytes),
            Taken::End => ProcAnswer::End,
            Taken::TooLarge { limit } => ProcAnswer::TooLarge { limit },
            Taken::Failed(code) => ProcAnswer::Failed(IoFailure::Unavailable(code)),
            Taken::Wait => {
                let until = match until {
                    // The child is paused on the stream being read only
                    // until this read; it is paused on the other one.
                    Some(Until::Stalled(paused)) if paused == stream => Until::Running,
                    Some(until) => until,
                    None => Until::Running,
                };
                ProcAnswer::Pending(until)
            }
        };
        // Taking made room: let the child carry on.
        self.pump(now);
        answer
    }

    /// `write!` at virtual time `now`.
    pub fn write(&mut self, bytes: &[u8], now: u64) -> ProcAnswer<()> {
        if self.exit.is_some() || self.input_closed_at.is_some() {
            return ProcAnswer::Failed(IoFailure::Closed);
        }
        if self.strict_input {
            let start = self.input_received;
            let end = start + bytes.len();
            if end > self.expected_input.len() {
                let detail = format!(
                    "the job wrote {} bytes of input; the script reads {} more",
                    bytes.len(),
                    self.expected_input.len() - start
                );
                return ProcAnswer::Mismatch(self.mismatch(Some(start), None, detail));
            }
            if let Some(i) = (0..bytes.len()).find(|&i| bytes[i] != self.expected_input[start + i])
            {
                let offset = start + i;
                let line = self.input_line(offset);
                let detail = format!(
                    "expected {}, got {}",
                    preview(&self.expected_input[offset..], 16),
                    preview(&bytes[i..], 16)
                );
                return ProcAnswer::Mismatch(self.mismatch(Some(offset), line, detail));
            }
        }
        self.input_received += bytes.len();
        self.input_arrivals.push((self.input_received, now));
        self.pump(now);
        self.take_problem().unwrap_or(ProcAnswer::Ready(()))
    }

    /// The `stdin` line that holds input byte `offset`.
    fn input_line(&self, offset: usize) -> Option<usize> {
        let mut start = 0;
        for (i, entry) in self.events.iter().enumerate() {
            if let ProcEvent::Stdin(_) = entry.event {
                let end = self.input_ends[i];
                if offset >= start && offset < end {
                    return Some(entry.line);
                }
                start = end;
            }
        }
        None
    }

    /// `close_input!` at virtual time `now`.
    pub fn close_input(&mut self, now: u64) -> ProcAnswer<()> {
        if self.input_closed_at.is_some() {
            return ProcAnswer::Ready(());
        }
        self.input_closed_at = Some(now);
        self.pump(now);
        self.take_problem().unwrap_or(ProcAnswer::Ready(()))
    }

    /// `wait!` at virtual time `now`: the child's exit, once it has exited.
    pub fn wait(&mut self, now: u64) -> ProcAnswer<Exit> {
        let until = self.until(now);
        if let Some(problem) = self.take_problem() {
            return problem;
        }
        match (self.exit, until) {
            (Some(exit), _) => ProcAnswer::Ready(exit),
            (None, Some(until)) => ProcAnswer::Pending(until),
            (None, None) => unreachable!("a child that is not running has an exit"),
        }
    }

    /// `kill!`, a stop, or the last reference dropped.
    pub fn kill(&mut self) {
        self.end_child(Exit::Killed);
    }

    /// `output!` at virtual time `now`, for a run launched to collect.
    pub fn output(&mut self, now: u64) -> ProcAnswer<Output> {
        let until = self.until(now);
        if let Some(problem) = self.take_problem() {
            return problem;
        }
        if let Consumer::Collect { limit } = self.consumer
            && self.overflowed
        {
            return ProcAnswer::TooLarge { limit };
        }
        let (Some(exit), true) = (self.exit, self.pipes.all_settled()) else {
            return ProcAnswer::Pending(until.unwrap_or(Until::Running));
        };
        let mut drain = |stream| {
            let mut out = Vec::new();
            while let Taken::Bytes(bytes) = self.pipes.take(stream, usize::MAX) {
                out.extend(bytes);
            }
            out
        };
        let stdout = drain(Stream::Stdout);
        let stderr = drain(Stream::Stderr);
        ProcAnswer::Ready(Output {
            exit,
            stdout,
            stderr,
        })
    }

    /// Whether the child exited and the script was used to its end.
    pub fn finished(&self) -> bool {
        self.cursor == self.events.len() && matches!(self.exit, Some(Exit::Code(_)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Granted;
    impl CmdAdmitted for Granted {}

    fn programs(body: &str) -> Programs {
        let mut p = Programs::new();
        let f = ProcessFixture::parse(&format!("roc-spec-io 1 process\n{body}")).unwrap();
        p.script(Program::Named("tool".into()), "tool.run", f)
            .unwrap();
        p
    }

    fn spawn(
        p: &mut Programs,
        args: &[&str],
        stderr: Stderr,
        capacity: usize,
    ) -> Result<SimProcess, LaunchFailure> {
        let args: Vec<SimArg> = args.iter().map(|&s| s.into()).collect();
        p.launch(
            &Granted,
            Launch {
                program: &Program::Named("tool".into()),
                args: &args,
                stderr,
                consumer: Consumer::Stream { capacity },
            },
            0,
        )
    }

    fn collect(p: &mut Programs, limit: usize) -> SimProcess {
        p.launch(
            &Granted,
            Launch {
                program: &Program::Named("tool".into()),
                args: &[],
                stderr: Stderr::Pipe,
                consumer: Consumer::Collect { limit },
            },
            0,
        )
        .unwrap()
    }

    #[test]
    fn no_fixture_and_exhaustion() {
        let mut p = programs("process\nstart not-found");
        let other = Program::Named("git".into());
        let failure = p
            .launch(
                &Granted,
                Launch {
                    program: &other,
                    args: &[],
                    stderr: Stderr::Pipe,
                    consumer: Consumer::Stream { capacity: 8 },
                },
                0,
            )
            .unwrap_err();
        assert_eq!(failure, LaunchFailure::Sim(SimFailure::NoFixture));
        assert_eq!(
            spawn(&mut p, &[], Stderr::Pipe, 8).unwrap_err(),
            LaunchFailure::NotFound
        );
        assert_eq!(
            spawn(&mut p, &[], Stderr::Pipe, 8).unwrap_err(),
            LaunchFailure::Sim(SimFailure::Exhausted { served: 1 })
        );
    }

    #[test]
    fn arguments_are_checked_exactly() {
        let mut p = programs("process\narg text \"a b\"\nprocess\nno-args\nprocess");
        let LaunchFailure::Sim(SimFailure::Mismatch(m)) =
            spawn(&mut p, &["a", "b"], Stderr::Pipe, 8).unwrap_err()
        else {
            panic!()
        };
        assert_eq!(
            m.to_string(),
            "tool.run: process run 1 (line 2): argument 1 is \"a\"; the fixture expects \"a b\""
        );
        assert!(spawn(&mut p, &["x"], Stderr::Pipe, 8).is_err());
        assert!(spawn(&mut p, &["anything"], Stderr::Pipe, 8).is_ok());
    }

    #[test]
    fn packaged_and_held_files_are_matched_by_alias_and_name() {
        let mut p = programs("process\narg text \"-File\"\narg asset \"script\"\nexit 0");
        let launch = |p: &mut Programs, args: &[SimArg]| {
            p.launch(
                &Granted,
                Launch {
                    program: &Program::Named("tool".into()),
                    args,
                    stderr: Stderr::Pipe,
                    consumer: Consumer::Stream { capacity: 8 },
                },
                0,
            )
        };
        let LaunchFailure::Sim(SimFailure::Mismatch(m)) =
            launch(&mut p, &["-File".into(), SimArg::File("script".into())]).unwrap_err()
        else {
            panic!()
        };
        assert_eq!(
            m.detail,
            "argument 2 is (file \"script\"); the fixture expects (asset \"script\")"
        );
        let mut p = programs("process\narg text \"-File\"\narg asset \"script\"\nexit 0");
        assert!(launch(&mut p, &["-File".into(), SimArg::Asset("script".into())]).is_ok());
    }

    #[test]
    fn paced_output_then_exit() {
        let mut p =
            programs("process\nstdout text \"one\\n\"\nwait 100\nstdout text \"two\\n\"\nexit 3");
        let mut c = spawn(&mut p, &[], Stderr::Pipe, 64).unwrap();
        assert_eq!(
            c.read(Stream::Stdout, 64, 0),
            ProcAnswer::Ready(b"one\n".to_vec())
        );
        assert_eq!(
            c.read(Stream::Stdout, 64, 50),
            ProcAnswer::Pending(Until::Time(100))
        );
        assert_eq!(c.wait(50), ProcAnswer::Pending(Until::Time(100)));
        assert_eq!(
            c.read(Stream::Stdout, 64, 100),
            ProcAnswer::Ready(b"two\n".to_vec())
        );
        assert_eq!(c.read(Stream::Stdout, 64, 100), ProcAnswer::End);
        assert_eq!(c.wait(100), ProcAnswer::Ready(Exit::Code(3)));
        assert!(c.finished());
    }

    #[test]
    fn a_full_stderr_buffer_stalls_a_job_reading_stdout() {
        let body = "process\nstderr text \"0123456789\"\nstdout text \"late\"\nexit 0";
        let mut p = programs(&format!("{body}\n{body}\n{body}"));
        let mut piped = spawn(&mut p, &[], Stderr::Pipe, 4).unwrap();
        assert_eq!(
            piped.read(Stream::Stdout, 64, 0),
            ProcAnswer::Pending(Until::Stalled(Stream::Stderr))
        );
        // Reading stderr unblocks the child.
        assert_eq!(
            piped.read(Stream::Stderr, 64, 0),
            ProcAnswer::Ready(b"0123".to_vec())
        );
        assert_eq!(
            piped.read(Stream::Stderr, 64, 0),
            ProcAnswer::Ready(b"4567".to_vec())
        );
        assert_eq!(
            piped.read(Stream::Stderr, 64, 0),
            ProcAnswer::Ready(b"89".to_vec())
        );
        assert_eq!(
            piped.read(Stream::Stdout, 64, 0),
            ProcAnswer::Ready(b"late".to_vec())
        );
        // Discard and merge cannot stall.
        let mut discard = spawn(&mut p, &[], Stderr::Discard, 4).unwrap();
        assert_eq!(
            discard.read(Stream::Stdout, 64, 0),
            ProcAnswer::Ready(b"late".to_vec())
        );
        assert_eq!(discard.read(Stream::Stderr, 64, 0), ProcAnswer::End);
        let mut merged = spawn(&mut p, &[], Stderr::MergeStdout, 4).unwrap();
        let mut all = Vec::new();
        while let ProcAnswer::Ready(bytes) = merged.read(Stream::Stdout, 64, 0) {
            all.extend(bytes);
        }
        assert_eq!(all, b"0123456789late");
    }

    #[test]
    fn output_collects_and_fails_past_the_limit() {
        let mut p = programs(
            "process\nstdout text \"abc\"\nstderr text \"e\"\nexit 1\nprocess\nstdout text \"abcd\"\nexit 0",
        );
        let mut ok = collect(&mut p, 3);
        assert_eq!(
            ok.output(0),
            ProcAnswer::Ready(Output {
                exit: Exit::Code(1),
                stdout: b"abc".to_vec(),
                stderr: b"e".to_vec(),
            })
        );
        let mut big = collect(&mut p, 3);
        assert_eq!(big.output(0), ProcAnswer::TooLarge { limit: 3 });
    }

    #[test]
    fn input_is_checked_when_the_run_reads_it() {
        let mut p = programs(
            "process\nstdin text \"hello\"\nstdout text \"HELLO\"\nstdin-closed\nexit 0\nprocess\nstdin text \"x\"",
        );
        let mut c = spawn(&mut p, &[], Stderr::Pipe, 64).unwrap();
        assert_eq!(
            c.read(Stream::Stdout, 64, 0),
            ProcAnswer::Pending(Until::Input { bytes: 5 })
        );
        assert_eq!(c.write(b"hel", 0), ProcAnswer::Ready(()));
        assert_eq!(c.write(b"lo", 0), ProcAnswer::Ready(()));
        assert_eq!(
            c.read(Stream::Stdout, 64, 0),
            ProcAnswer::Ready(b"HELLO".to_vec())
        );
        assert_eq!(c.wait(0), ProcAnswer::Pending(Until::InputClosed));
        assert_eq!(c.close_input(0), ProcAnswer::Ready(()));
        assert_eq!(c.wait(0), ProcAnswer::Ready(Exit::Code(0)));
        assert_eq!(c.write(b"late", 0), ProcAnswer::Failed(IoFailure::Closed));

        let mut wrong = spawn(&mut p, &[], Stderr::Pipe, 64).unwrap();
        let ProcAnswer::Mismatch(m) = wrong.write(b"y", 0) else {
            panic!()
        };
        assert_eq!(m.offset, Some(0));
        assert_eq!(m.line, Some(8));
        assert_eq!(wrong.wait(0), ProcAnswer::Ready(Exit::Killed));
    }

    #[test]
    fn output_gives_the_child_no_input() {
        let mut p = programs("process\nstdin text \"x\"\nexit 0");
        let mut c = collect(&mut p, 8);
        let ProcAnswer::Mismatch(m) = c.output(0) else {
            panic!()
        };
        assert!(m.detail.contains("input is closed"), "{m}");
    }

    #[test]
    fn a_run_without_exit_runs_until_killed() {
        let mut p = programs("process\nstdout text \"x\"");
        let mut c = spawn(&mut p, &[], Stderr::Pipe, 64).unwrap();
        assert_eq!(c.wait(0), ProcAnswer::Pending(Until::Running));
        assert_eq!(c.write(b"ignored", 0), ProcAnswer::Ready(()));
        c.kill();
        assert_eq!(c.wait(0), ProcAnswer::Ready(Exit::Killed));
        assert_eq!(
            c.read(Stream::Stdout, 64, 0),
            ProcAnswer::Ready(b"x".to_vec())
        );
        assert_eq!(c.read(Stream::Stdout, 64, 0), ProcAnswer::End);
        assert!(!c.finished());
        assert_eq!(p.unused(), vec![]);
    }
}
