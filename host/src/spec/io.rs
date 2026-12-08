//! Simulated connections, processes and job-side inputs for a spec run.
//!
//! The spec's setup forms reach the host as plan steps:
//! `setup-tcp-fixture HOST PORT PATH`, `setup-process-fixture named|asset
//! NAME PATH`, `setup-job-inputs PATH`, and `setup-live-effects tcp|cmd`.
//! [`SpecIo::setup`] reads each fixture with the `host-spec-io` parser
//! before the app mounts, so a bad fixture fails the spec at its setup
//! form, and [`install`] puts the result in one process-wide place.
//!
//! The TCP and `Cmd` hosted functions read it from there (T2), on worker
//! threads, which is why it is process-wide and not a window-thread local.
//! Each of them runs its grant check first and only then, if its effect is
//! not live, asks the simulation, passing the check's proof
//! (`host_spec_io::net::Admitted`, `host_spec_io::process::CmdAdmitted`).
//! Nothing here touches grants, so a fixture cannot grant anything.
//!
//! By default a spec opens no real socket and starts no real process: a
//! granted target with no fixture answers `host_spec_io::codes::NO_FIXTURE`.
//! Unlike HTTP, time and entropy, TCP and `Cmd` stay simulated in a `demo`
//! and under a bare `(live-effects)`; only `(live-effects tcp)` and
//! `(live-effects cmd)` make them real.
//!
//! **Recording** (`record-fixtures`, `ROC_WINDOWS_SPEC_RECORD_FIXTURES=1`).
//! Each `process-fixture` names a program to run live instead: the `Cmd`
//! shell starts the real program and fills a [`RunLog`] as it runs, and
//! [`SpecIo::write_recordings`] writes the runs as fixtures at the end of a
//! passing run. Only the programs the spec names run; any other stays
//! simulated and, having no fixture, answers 160. Real time is not
//! recorded as `wait` (`host_spec_io::record`).
//!
//! Endpoint names pass through the TCP policy's canonical form
//! (`host_policy::tcp::Host`: case, a trailing dot, IPv6 brackets) when a
//! fixture is bound, as the admitted endpoint does at a connect, so the two
//! agree.

use crate::Result;
use host_spec_io::fixture::{
    JobInputs, ProcessFixture, RunScript, SimArg, StartOutcome, TcpFixture,
};
use host_spec_io::inputs::Inputs;
use host_spec_io::net::Network;
use host_spec_io::process::{Program, Programs};
use host_spec_io::record::RunRecorder;
use std::collections::BTreeMap;
use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock};

/// What a spec scripted for its connections, processes and job inputs.
#[derive(Debug, Default)]
pub(crate) struct SpecIo {
    pub(crate) live_tcp: bool,
    pub(crate) live_cmd: bool,
    pub(crate) network: Network,
    pub(crate) programs: Programs,
    pub(crate) inputs: Inputs,
    scripted_tcp: bool,
    scripted_cmd: bool,
    /// `record-fixtures`: each `process-fixture` names a program to run
    /// live and record, by the path its fixture is written to.
    recording: Option<BTreeMap<Program, Recorded>>,
}

/// A program the recorder runs live, and the runs it saw.
#[derive(Debug)]
struct Recorded {
    path: String,
    runs: Vec<Arc<Mutex<RunLog>>>,
}

/// What one recorded run did, as the shell saw it: its output as each read
/// completed, the input the job wrote, and how it ended.
#[derive(Debug)]
pub(crate) struct RunLog {
    args: Vec<SimArg>,
    recorder: Option<RunRecorder>,
    failed: Option<StartOutcome>,
    exit: Option<i32>,
    killed: bool,
}

impl RunLog {
    pub(crate) fn stdout(&mut self, bytes: &[u8]) {
        if let Some(recorder) = &mut self.recorder {
            recorder.stdout(bytes);
        }
    }

    pub(crate) fn stderr(&mut self, bytes: &[u8]) {
        if let Some(recorder) = &mut self.recorder {
            recorder.stderr(bytes);
        }
    }

    pub(crate) fn stdin(&mut self, bytes: &[u8]) {
        if let Some(recorder) = &mut self.recorder {
            recorder.stdin(bytes);
        }
    }

    pub(crate) fn stdin_closed(&mut self) {
        if let Some(recorder) = &mut self.recorder {
            recorder.stdin_closed();
        }
    }

    /// The child exited by itself with this code.
    pub(crate) fn exited(&mut self, code: u32) {
        self.exit.get_or_insert(code as i32);
    }

    /// The app ended the child (`kill!`, a stop, the last reference): a
    /// replay runs until it is killed.
    pub(crate) fn killed(&mut self) {
        if self.exit.is_none() {
            self.killed = true;
        }
    }

    /// The launch failed to start, as a fixture can say.
    pub(crate) fn failed(&mut self, start: StartOutcome) {
        self.failed = Some(start);
    }

    fn script(&mut self) -> RunScript {
        if let Some(start) = self.failed {
            return RunRecorder::failed(&self.args, start);
        }
        let recorder = self
            .recorder
            .take()
            .unwrap_or_else(|| RunRecorder::new(&self.args));
        match (self.exit, self.killed) {
            (Some(code), false) => recorder.exit(code),
            _ => recorder.unfinished(),
        }
    }
}

/// What `ROC_WINDOWS_SPEC_RECORD_FIXTURES=1` asks of a spec run: record
/// the programs its `process-fixture` forms name instead of replaying them.
pub(crate) fn recording_requested() -> bool {
    std::env::var("ROC_WINDOWS_SPEC_RECORD_FIXTURES").is_ok_and(|value| value == "1")
}

/// A host as a fixture or an admitted endpoint names it: the TCP policy's
/// canonical form, or the text as written when it is not a host (no grant
/// admits such a name, so its fixture is never asked).
pub(crate) fn canonical_host(host: &str) -> String {
    host_policy::tcp::Host::parse(host).map_or_else(|| host.to_owned(), |h| h.text())
}

impl SpecIo {
    /// A spec's simulation, recording its process fixtures if `record`.
    pub(crate) fn new(record: bool) -> Self {
        SpecIo {
            recording: record.then(BTreeMap::new),
            ..SpecIo::default()
        }
    }

    /// If the recorder runs `program`, the log of its next run, which the
    /// shell fills as the live child runs.
    pub(crate) fn record(
        &mut self,
        program: &Program,
        args: &[SimArg],
    ) -> Option<Arc<Mutex<RunLog>>> {
        let recorded = self.recording.as_mut()?.get_mut(program)?;
        let log = Arc::new(Mutex::new(RunLog {
            args: args.to_vec(),
            recorder: Some(RunRecorder::new(args)),
            failed: None,
            exit: None,
            killed: false,
        }));
        recorded.runs.push(log.clone());
        Some(log)
    }

    /// Writes each recorded program's runs as a process fixture under
    /// `out`, at the path the spec named. Answers the paths written and
    /// those of programs that never ran.
    pub(crate) fn write_recordings(&self, out: &Path) -> Result<(Vec<String>, Vec<String>)> {
        let (mut written, mut unused) = (Vec::new(), Vec::new());
        for recorded in self.recording.iter().flat_map(BTreeMap::values) {
            if recorded.runs.is_empty() {
                unused.push(recorded.path.clone());
                continue;
            }
            let fixture = ProcessFixture {
                runs: recorded
                    .runs
                    .iter()
                    .map(|log| log.lock().unwrap_or_else(|p| p.into_inner()).script())
                    .collect(),
            };
            let target = out.join(&recorded.path);
            if let Some(parent) = target.parent() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| format!("cannot create {}: {e}", parent.display()))?;
            }
            std::fs::write(&target, fixture.to_text())
                .map_err(|e| format!("cannot write {}: {e}", target.display()))?;
            written.push(recorded.path.clone());
        }
        Ok((written, unused))
    }
    /// Applies one setup step if it is one of these. `read` reads a fixture
    /// by its path relative to the app. Returns whether the step was one.
    pub(crate) fn setup(
        &mut self,
        command: &str,
        args: &[&str],
        read: impl Fn(&str) -> Result<String>,
    ) -> Result<bool> {
        match (command, args) {
            ("setup-live-effects", ["tcp"]) => self.live_tcp = true,
            ("setup-live-effects", ["cmd"]) => self.live_cmd = true,
            ("setup-tcp-fixture", [host, port, path]) => {
                let port = port
                    .parse::<u16>()
                    .ok()
                    .filter(|&port| port != 0)
                    .ok_or("tcp-fixture needs a port from 1 through 65535")?;
                let fixture =
                    TcpFixture::parse(&read(path)?).map_err(|e| format!("{path}: {e}"))?;
                self.network
                    .script(&canonical_host(host), port, path, fixture)
                    .map_err(|_| format!("{host}:{port} already has a fixture"))?;
                self.scripted_tcp = true;
            }
            ("setup-process-fixture", [kind, name, path]) => {
                let program = match *kind {
                    "named" => Program::Named((*name).into()),
                    "asset" => Program::Asset((*name).into()),
                    _ => return Err("process-fixture names a program or an asset".into()),
                };
                if let Some(recording) = &mut self.recording {
                    // The fixture is what this run writes, so it is not read.
                    if recording.contains_key(&program) {
                        return Err(format!("{program} already has a fixture"));
                    }
                    let recorded = Recorded {
                        path: (*path).into(),
                        runs: Vec::new(),
                    };
                    recording.insert(program, recorded);
                    return Ok(true);
                }
                let fixture =
                    ProcessFixture::parse(&read(path)?).map_err(|e| format!("{path}: {e}"))?;
                self.programs
                    .script(program.clone(), path, fixture)
                    .map_err(|_| format!("{program} already has a fixture"))?;
                self.scripted_cmd = true;
            }
            ("setup-job-inputs", [path]) => {
                let fixture = JobInputs::parse(&read(path)?).map_err(|e| format!("{path}: {e}"))?;
                self.inputs = Inputs::new(fixture);
            }
            _ => return Ok(false),
        }
        if (self.live_tcp && self.scripted_tcp) || (self.live_cmd && self.scripted_cmd) {
            return Err("a live effect cannot also be scripted with a fixture".into());
        }
        Ok(true)
    }
}

static SPEC_IO: OnceLock<Mutex<SpecIo>> = OnceLock::new();

/// What a spec simulates for a worker job's clocks and random bytes (N5),
/// with the spec's virtual clocks, mirrored from the effect pump so the
/// worker threads that run jobs can read them. Outside a spec nothing is
/// simulated and jobs read Windows.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct JobSimulation {
    /// The virtual wall and monotonic clocks, when a spec simulates time.
    pub(crate) clocks: Option<(i64, u64)>,
    /// Whether a spec simulates entropy.
    pub(crate) entropy: bool,
}

static JOB_SIMULATION: Mutex<JobSimulation> = Mutex::new(JobSimulation {
    clocks: None,
    entropy: false,
});

fn job_simulation_lock() -> std::sync::MutexGuard<'static, JobSimulation> {
    JOB_SIMULATION
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// A spec run says which job-side inputs it simulates (not `live-effects`)
/// and where its virtual clocks start.
pub(crate) fn simulate_job_inputs(time: bool, entropy: bool, now: i64, mono: u64) {
    *job_simulation_lock() = JobSimulation {
        clocks: time.then_some((now, mono)),
        entropy,
    };
    if time {
        crate::effects::simulation_time(mono);
    }
}

/// The spec's virtual clocks moved, at a step. A run that does not
/// simulate time keeps reading Windows. Jobs parked on a simulated process
/// or connection until the new time wake.
pub(crate) fn publish_clocks(now: i64, mono: u64) {
    let mut simulation = job_simulation_lock();
    if simulation.clocks.is_some() {
        simulation.clocks = Some((now, mono));
        drop(simulation);
        crate::effects::simulation_time(mono);
    }
}

/// When a spec runs with real clocks (`(live-effects time)`), simulated
/// processes and connections count time from here.
static REAL_ORIGIN: std::sync::LazyLock<std::time::Instant> =
    std::sync::LazyLock::new(std::time::Instant::now);

/// The time a simulated process or connection runs on, in milliseconds:
/// the spec's virtual monotonic clock, or with real clocks, the time since
/// the first reading.
pub(crate) fn simulation_now() -> u64 {
    match job_simulation().clocks {
        Some((_, mono)) => mono,
        None => live_now(),
    }
}

/// With real clocks, the instant a simulation's millisecond `at` falls on;
/// `None` when the spec's clock is virtual, and only `advance-time` moves it.
pub(crate) fn real_instant(at: u64) -> Option<std::time::Instant> {
    job_simulation().clocks.is_none().then(|| live_instant(at))
}

/// A simulation's time under real clocks: milliseconds since the first
/// reading.
pub(crate) fn live_now() -> u64 {
    REAL_ORIGIN.elapsed().as_millis() as u64
}

/// The instant a simulation's millisecond `at` falls on under real clocks.
pub(crate) fn live_instant(at: u64) -> std::time::Instant {
    *REAL_ORIGIN + std::time::Duration::from_millis(at)
}

/// What a job's clock or random effect reads now.
pub(crate) fn job_simulation() -> JobSimulation {
    *job_simulation_lock()
}

#[cfg(test)]
thread_local! {
    /// A spec's simulation that host tests on this thread stand in for.
    /// Tests install no process-wide spec.
    static TEST_SPEC: std::cell::RefCell<Option<Arc<Mutex<SpecIo>>>> =
        const { std::cell::RefCell::new(None) };
}

/// Stand in for a spec's simulation on this thread: [`with`] runs on `io`.
#[cfg(test)]
pub(crate) fn stand_in_for_test(io: Option<Arc<Mutex<SpecIo>>>) {
    TEST_SPEC.with(|spec| *spec.borrow_mut() = io);
}

/// Whether a test stands in for a spec on this thread.
#[cfg(test)]
pub(crate) fn standing_in_for_test() -> bool {
    TEST_SPEC.with(|spec| spec.borrow().is_some())
}

static FAILURE: Mutex<Option<String>> = Mutex::new(None);

/// Held by host tests that fail the spec and read the failure back, so
/// one does not take another's: the failure is process-wide.
#[cfg(test)]
pub(crate) static FAILURE_TESTS: Mutex<()> = Mutex::new(());

/// A simulation found that the spec no longer describes the app
/// (`host_spec_io::codes::SimFailure::fails_spec`), on whatever thread. The
/// job still gets its deterministic answer; the runner fails the spec at
/// the end of the current step with the first such message.
pub(crate) fn fail(message: String) {
    FAILURE
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .get_or_insert(message);
}

/// The first simulation failure since the last call, as a step's error.
pub(crate) fn check_failure() -> Result<()> {
    match FAILURE
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
        .take()
    {
        Some(message) => Err(message),
        None => Ok(()),
    }
}

/// Makes the spec's simulation the process's, once, before the app mounts.
pub(crate) fn install(io: SpecIo) -> Result<()> {
    SPEC_IO
        .set(Mutex::new(io))
        .map_err(|_| "the spec's simulated effects were already installed".into())
}

/// Runs `f` on the spec's simulation, if this process runs a spec. The
/// job-side clocks and random (N5), `Cmd` and TCP call it.
pub(crate) fn with<R>(f: impl FnOnce(&mut SpecIo) -> R) -> Option<R> {
    #[cfg(test)]
    if let Some(io) = TEST_SPEC.with(|spec| spec.borrow().clone()) {
        return Some(f(&mut io.lock().unwrap_or_else(|p| p.into_inner())));
    }
    let io = SPEC_IO.get()?;
    let mut io = io.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    Some(f(&mut io))
}

#[cfg(test)]
mod tests {
    use super::*;
    use host_spec_io::net::{Admitted, Connected, Mode, Opening};

    struct Granted;

    impl Admitted for Granted {
        fn endpoint(&self) -> (&str, u16) {
            ("ldap.test", 389)
        }
    }

    fn files(path: &str) -> Result<String> {
        match path {
            "bind.tcp" => Ok("roc-spec-io 1 tcp\nconnection\nrecv text \"hi\"\n".into()),
            "tool.run" => Ok("roc-spec-io 1 process\nprocess\nexit 0\n".into()),
            "job.inputs" => Ok("roc-spec-io 1 job-inputs\njob 1\nrandom hex 01\n".into()),
            "broken.tcp" => Ok("roc-spec-io 1 tcp\nsend text \"x\"\n".into()),
            _ => Err(format!("cannot read fixture {path}")),
        }
    }

    #[test]
    fn setup_steps_bind_fixtures() {
        let mut io = SpecIo::default();
        assert!(
            io.setup(
                "setup-tcp-fixture",
                &["ldap.test", "389", "bind.tcp"],
                files
            )
            .unwrap()
        );
        assert!(
            io.setup(
                "setup-process-fixture",
                &["asset", "tool", "tool.run"],
                files
            )
            .unwrap()
        );
        assert!(
            io.setup("setup-job-inputs", &["job.inputs"], files)
                .unwrap()
        );
        assert!(
            !io.setup("setup-window-size", &["640", "480"], files)
                .unwrap()
        );
        assert!(!io.setup("setup-live-effects", &[], files).unwrap());
        assert!(
            !io.live_tcp && !io.live_cmd,
            "a bare live-effects leaves TCP and Cmd simulated"
        );
        assert!(matches!(
            io.network.connect(&Granted, Mode::Plain, 0),
            Opening::At {
                outcome: Connected::Ok(_),
                ..
            }
        ));
        assert_eq!(io.inputs.for_job(1).random(1).unwrap(), [1]);
    }

    #[test]
    fn setup_errors_name_the_fixture() {
        let mut io = SpecIo::default();
        assert_eq!(
            io.setup("setup-tcp-fixture", &["h", "1", "broken.tcp"], files)
                .unwrap_err(),
            "broken.tcp: line 2: start the transcript with connection"
        );
        assert!(
            io.setup("setup-tcp-fixture", &["h", "0", "bind.tcp"], files)
                .is_err()
        );
        assert!(
            io.setup("setup-job-inputs", &["missing.inputs"], files)
                .is_err()
        );
        io.setup("setup-tcp-fixture", &["h", "1", "bind.tcp"], files)
            .unwrap();
        assert_eq!(
            io.setup("setup-tcp-fixture", &["h", "1", "bind.tcp"], files)
                .unwrap_err(),
            "h:1 already has a fixture"
        );
        assert!(io.setup("setup-live-effects", &["tcp"], files).is_err());
        assert!(
            io.setup("setup-process-fixture", &["path", "t", "tool.run"], files)
                .is_err()
        );
    }
}
