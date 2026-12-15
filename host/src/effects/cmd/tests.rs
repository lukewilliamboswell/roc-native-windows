//! Host tests of `Cmd`: real children, started from worker jobs, of the
//! fixture programs in `tests/cmd-fixtures` (built on first use).
//!
//! Each job stands in for an app with the grant (`grant_for_test`) unless
//! the test is about the grant. The tests marked `#[ignore]` are local
//! only: one is a helper process another test starts, and one starts two
//! thousand processes.

mod pty;

use super::*;
use crate::effects::arena::{self, Region};
use crate::effects::preempt::{
    GateDecision, GateHook, JobBody, JobFinishStats, JobOutcome, JobPhase, WorkerPool,
    WorkerPoolConfig,
};
use crate::effects::workers::JobRun;
use host_cmd::Stderr;
use host_cmd::request::{Arg, Program, Request};
use host_policy::context::Context;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use windows_sys::Win32::Foundation::{CloseHandle, WAIT_OBJECT_0};
use windows_sys::Win32::System::Threading::{
    OpenProcess, PROCESS_SYNCHRONIZE, WaitForSingleObject,
};

/// The fixture programs' folder, built once per test run.
fn fixtures() -> &'static Path {
    static BUILT: OnceLock<PathBuf> = OnceLock::new();
    BUILT.get_or_init(|| {
        let host = Path::new(env!("CARGO_MANIFEST_DIR"));
        let target = host.join("target").join("cmd-fixtures");
        let cargo = std::env::var_os("CARGO").unwrap_or_else(|| "cargo".into());
        let status = std::process::Command::new(cargo)
            .args(["build", "--locked", "--quiet", "--manifest-path"])
            .arg(host.join("../tests/cmd-fixtures/Cargo.toml"))
            .arg("--target-dir")
            .arg(&target)
            .status()
            .expect("run cargo for the fixtures");
        assert!(status.success(), "the fixtures did not build");
        target.join("debug")
    })
}

fn fixture(name: &str) -> String {
    let path = fixtures().join(format!("{name}.exe"));
    path.to_str().expect("a UTF-8 path").to_owned()
}

fn command(program: &str, args: &[&str]) -> Request {
    Request {
        program: Program::Named(program.to_owned()),
        args: args.iter().map(|a| Arg::Text((*a).to_owned())).collect(),
        cwd: None,
        env: Vec::new(),
        stderr: Stderr::Pipe,
    }
}

struct FnBody<F: FnMut() + Send>(F);

impl<F: FnMut() + Send> JobBody for FnBody<F> {
    fn execute(&mut self) {
        (self.0)();
    }
}

/// Grants every request and resumes a woken job at once, as the
/// coordinator does for a job that waited in its slot.
struct ResumeGate {
    pool: OnceLock<std::sync::Weak<WorkerPool>>,
}

impl GateHook for ResumeGate {
    fn request(&self, _job_id: u64, bytes: usize) -> GateDecision {
        GateDecision::Granted(bytes.max(arena::CREDIT_QUANTUM))
    }

    fn woken(&self, job_id: u64) {
        if let Some(pool) = self.pool.get().and_then(std::sync::Weak::upgrade) {
            let _ = pool.resume_waiting(job_id);
        }
    }
}

struct Jobs {
    pool: Arc<WorkerPool>,
    gate: Arc<ResumeGate>,
}

impl Jobs {
    fn new(workers: usize) -> Self {
        let region = Region::with_size(256 << 20, false).expect("test region");
        let pool = Arc::new(WorkerPool::new(WorkerPoolConfig {
            worker_count: workers,
            region: Some(region),
            spec_mode: false,
            spec_yield_every_tail: false,
            forced_tier: None,
            slice_ms: 5,
        }));
        let gate = Arc::new(ResumeGate {
            pool: OnceLock::new(),
        });
        let _ = gate.pool.set(Arc::downgrade(&pool));
        Jobs { pool, gate }
    }

    /// Start `body` as a job of its own attempt, standing in for an app
    /// with the grant when `granted`.
    fn submit(
        &self,
        granted: bool,
        body: impl FnMut() + Send + 'static,
    ) -> crate::effects::preempt::JobHandle {
        let mut body = body;
        self.pool.submit(
            JobRun::new(),
            FnBody(move || {
                preempt::enter_roc();
                grant_for_test(granted);
                body();
            }),
            None,
            self.gate.clone(),
        )
    }

    /// Run `body` as a job to its end.
    fn run(&self, granted: bool, body: impl FnMut() + Send + 'static) -> JobFinishStats {
        let stats = self
            .submit(granted, body)
            .wait_timeout(Duration::from_secs(60))
            .expect("the job finished");
        assert_eq!(
            stats.outcome,
            Some(JobOutcome::Ok),
            "{:?}",
            stats.crash_message
        );
        stats
    }
}

/// A list the job owns, as Roc would pass it.
fn list(bytes: &[u8]) -> RocList {
    preempt::gate_reserve(reserve_bytes_for_list(bytes.len()));
    RocList::try_owned_bytes(bytes).expect("a list")
}

/// The bytes of an answer, which the call gave us.
fn take(answer: RocList) -> Vec<u8> {
    let bytes = answer.bytes().to_vec();
    // SAFETY: The hosted function transferred one reference to us.
    unsafe { answer.release_bytes() };
    bytes
}

fn output(request: &Request) -> Vec<u8> {
    take(roc_cmd_output(list(&request::encode(request))))
}

/// `output!`'s answer: exit code, stdout, stderr.
fn collected(answer: &[u8]) -> (u32, Vec<u8>, Vec<u8>) {
    assert_eq!(answer.first(), Some(&0), "a failure: {answer:?}");
    let exit = u32::from_le_bytes(answer[1..5].try_into().unwrap());
    let out_len = u32::from_le_bytes(answer[5..9].try_into().unwrap()) as usize;
    (
        exit,
        answer[9..9 + out_len].to_vec(),
        answer[9 + out_len..].to_vec(),
    )
}

/// Start `request` with `spawn!`: the process token, or the failure.
fn spawn(request: &Request) -> Result<u64, Vec<u8>> {
    let slot = roc_cmd_mint();
    // SAFETY: `roc_cmd_mint` answers a live `Box(U64)`.
    let token = unsafe { *slot.cast::<u64>() };
    let answer = take(roc_cmd_spawn(token, list(&request::encode(request))));
    if answer.is_empty() {
        Ok(token)
    } else {
        Err(answer)
    }
}

/// Read a stream to its end.
fn read_all(token: u64, stream: u64) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let answer = take(roc_cmd_read(token, stream, 65_536));
        match answer.first() {
            Some(0) => out.extend(&answer[1..]),
            Some(1) => return out,
            _ => panic!("a read failed: {answer:?}"),
        }
    }
}

/// Read until a line, without its ending, is complete.
fn read_line(token: u64) -> String {
    let mut out = Vec::new();
    while !out.ends_with(b"\n") {
        let answer = take(roc_cmd_read(token, 0, 1));
        assert_eq!(answer.first(), Some(&0), "a line: {answer:?}");
        out.extend(&answer[1..]);
    }
    String::from_utf8(out).unwrap().trim_end().to_owned()
}

fn wait(token: u64) -> u32 {
    let answer = take(roc_cmd_wait(token));
    assert_eq!(answer.first(), Some(&0), "a wait failed: {answer:?}");
    u32::from_le_bytes(answer[1..5].try_into().unwrap())
}

fn pid_of(token: u64) -> u32 {
    match process::lookup(token) {
        Ok(shared) => shared.pid(),
        Err(code) => panic!("no live process: {code}"),
    }
}

/// `child PID`, as `spawn-child` writes it.
fn grandchild(line: &str) -> u32 {
    line.strip_prefix("child ")
        .and_then(|pid| pid.parse().ok())
        .unwrap_or_else(|| panic!("a child line: {line:?}"))
}

/// Whether process `pid` has ended within `patience`.
fn ends_within(pid: u32, patience: Duration) -> bool {
    // SAFETY: Opens a process by id to wait on it.
    let handle = unsafe { OpenProcess(PROCESS_SYNCHRONIZE, 0, pid) };
    if handle.is_null() {
        return true;
    }
    // SAFETY: Waits on and then closes the handle just opened.
    unsafe {
        let ended = WaitForSingleObject(handle, patience.as_millis() as u32) == WAIT_OBJECT_0;
        CloseHandle(handle);
        ended
    }
}

fn alive(pid: u32) -> bool {
    !ends_within(pid, Duration::ZERO)
}

fn scratch_file(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("roc-cmd-tests-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join(name);
    let _ = std::fs::remove_file(&path);
    path
}

/// Without the grant, `output!` and `spawn!` answer `NotGranted` and no
/// process starts: the fixture's trace file is never written.
#[test]
fn without_the_grant_nothing_starts() {
    let trace = scratch_file("no-grant.trace");
    let mut request = command(&fixture("echo-args"), &["x"]);
    request.env = vec![("ECHO_TOUCH".into(), trace.to_str().unwrap().into())];
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    let stats = Jobs::new(1).run(false, move || {
        let out = output(&request);
        let spawned = spawn(&request).err();
        seen.lock().unwrap().push((out, spawned));
    });
    assert_eq!(stats.outcome, Some(JobOutcome::Ok));
    assert_eq!(
        answers.lock().unwrap().as_slice(),
        [(vec![NOT_GRANTED], Some(vec![NOT_GRANTED]))]
    );
    // The same request with the grant does run, so the trace proves it.
    let mut granted = command(&fixture("echo-args"), &["x"]);
    granted.env = vec![("ECHO_TOUCH".into(), trace.to_str().unwrap().into())];
    std::thread::sleep(Duration::from_millis(200));
    assert!(!trace.exists(), "a process ran without the grant");
    Jobs::new(1).run(true, move || {
        let _ = collected(&output(&granted));
    });
    assert!(trace.exists(), "the fixture did not run with the grant");
}

/// A preparation, the page and any thread without a job get
/// `WrongContext`.
#[test]
fn outside_a_task_the_answer_is_wrong_context() {
    grant_for_test(true);
    for context in [Context::Preparation, Context::PageTurn] {
        let _stand_in = crate::context::stand_in(context);
        let request = request::encode(&command(&fixture("echo-args"), &[]));
        let answer = take(roc_cmd_output(RocList::try_owned_bytes(&request).unwrap()));
        assert_eq!(answer, [WRONG_CONTEXT], "{context:?}");
        assert_eq!(take(roc_cmd_wait(0)), [WRONG_CONTEXT], "{context:?}");
    }
    grant_for_test(false);
}

/// Every argument reaches the child exactly: spaces, quotes, backslashes
/// before quotes and at the end, empty arguments and non-ASCII text.
#[test]
fn arguments_arrive_exactly() {
    let args: Vec<&str> = vec![
        "plain",
        "",
        "two words",
        "a\"quote",
        "\"",
        "back\\slash",
        "trailing\\",
        "trailing space\\ ",
        "\\\\server\\share\\",
        "quote\\\"after slash",
        "%PATH%",
        "^&|<>()",
        "tab\there",
        "naïve café 日本語 🎉",
        "-NoProfile",
    ];
    let request = command(&fixture("echo-args"), &args);
    let got = Arc::new(Mutex::new(None));
    let out = got.clone();
    Jobs::new(1).run(true, move || {
        *out.lock().unwrap() = Some(collected(&output(&request)));
    });
    let (exit, stdout, _) = got.lock().unwrap().take().expect("an answer");
    assert_eq!(exit, 0);
    let mut expected = Vec::new();
    for arg in &args {
        expected.extend(arg.as_bytes());
        expected.push(0);
    }
    assert_eq!(
        String::from_utf8_lossy(&stdout),
        String::from_utf8_lossy(&expected)
    );
}

/// A batch file is refused, under every spelling Windows would still run
/// as one, and the argument research's hostile text never reaches
/// `cmd.exe`: the batch file's trace is never written.
#[test]
fn a_batch_file_is_refused() {
    let trace = scratch_file("batch.trace");
    let batch = scratch_file("tool.bat");
    std::fs::write(&batch, format!("@echo ran > \"{}\"\r\n", trace.display())).unwrap();
    let base = batch.to_str().unwrap().to_owned();
    let spellings = [
        base.clone(),
        format!("{base}."),
        format!("{base} "),
        format!("{base}. ."),
        base.to_uppercase(),
    ];
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run(true, move || {
        for program in &spellings {
            let request = command(program, &["\"&calc.exe", "%PATH%", "a\" & echo pwned"]);
            seen.lock().unwrap().push(output(&request));
        }
    });
    for answer in answers.lock().unwrap().iter() {
        assert_eq!(answer, &[BATCH_FILE]);
    }
    assert!(!trace.exists(), "the batch file ran");
}

/// Refusals before a launch: a missing program, a missing asset, an
/// argument with a NUL, a held file the job does not have, a NUL in the
/// folder or a bad variable name.
#[test]
fn refusals_name_what_is_wrong() {
    let echo = fixture("echo-args");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run(true, move || {
        let mut out = Vec::new();
        out.push(output(&command(r"C:\no\such\program.exe", &[])));
        out.push(output(&command("roc-cmd-no-such-program", &[])));
        let mut asset = command(&echo, &[]);
        asset.program = Program::Asset("missing".into());
        out.push(output(&asset));
        out.push(output(&command(&echo, &["fine", "a\0b"])));
        let mut file = command(&echo, &["fine"]);
        file.args.push(Arg::File {
            token: 0x0101_0009,
            start: 0,
            len: 4,
            size: 4,
        });
        out.push(output(&file));
        let mut folder = command(&echo, &[]);
        folder.cwd = Some("C:\\\0".into());
        out.push(output(&folder));
        let mut env = command(&echo, &[]);
        env.env = vec![("A=B".into(), "c".into())];
        out.push(output(&env));
        seen.lock().unwrap().extend(out);
    });
    let mut file_argument = vec![FILE_ARGUMENT];
    file_argument.extend(1u32.to_le_bytes());
    let mut nul_argument = vec![INVALID_ARGUMENT];
    nul_argument.extend(1u32.to_le_bytes());
    assert_eq!(
        answers.lock().unwrap().as_slice(),
        [
            vec![NOT_FOUND],
            vec![NOT_FOUND],
            vec![NOT_FOUND],
            nul_argument,
            file_argument,
            vec![INVALID_SETTING],
            vec![INVALID_SETTING],
        ]
    );
}

/// `env` adds to the environment the app started with: the child still
/// sees `SystemRoot` and `PATH`, and a name differing only in case
/// replaces the inherited variable.
#[test]
fn env_keeps_the_inherited_environment() {
    let mut request = command(&fixture("echo-args"), &[]);
    request.env = vec![
        ("ECHO_ENV".into(), "SystemRoot;PATH;CMD_TEST;Path".into()),
        ("CMD_TEST".into(), "yes".into()),
    ];
    let got = Arc::new(Mutex::new(None));
    let out = got.clone();
    Jobs::new(1).run(true, move || {
        *out.lock().unwrap() = Some(collected(&output(&request)));
    });
    let (_, _, stderr) = got.lock().unwrap().take().expect("an answer");
    let stderr = String::from_utf8(stderr).unwrap();
    let system_root = std::env::var("SystemRoot").unwrap();
    assert!(
        stderr.contains(&format!("SystemRoot={system_root}")),
        "{stderr}"
    );
    assert!(stderr.contains("CMD_TEST=yes"), "{stderr}");
    assert!(!stderr.contains("PATH unset"), "{stderr}");
}

/// Writing to a child's input, closing it, reading what it wrote back and
/// waiting for its exit code.
#[test]
fn a_spawned_child_reads_its_input() {
    let request = command(&fixture("read-stdin"), &["3"]);
    let got = Arc::new(Mutex::new(None));
    let out = got.clone();
    Jobs::new(1).run(true, move || {
        let token = spawn(&request).expect("spawned");
        assert_eq!(take(roc_cmd_write(token, list(b"hello "))), []);
        assert_eq!(take(roc_cmd_write(token, list(&[b'x'; 200_000]))), []);
        assert_eq!(take(roc_cmd_close_input(token)), []);
        assert_eq!(take(roc_cmd_write(token, list(b"late"))), [CLOSED]);
        let stdout = read_all(token, 0);
        let stderr = read_all(token, 1);
        *out.lock().unwrap() = Some((stdout.len(), stdout[..6].to_vec(), stderr, wait(token)));
    });
    let (len, head, stderr, exit) = got.lock().unwrap().take().expect("an answer");
    assert_eq!(
        (len, head.as_slice(), exit),
        (200_006, b"hello ".as_slice(), 3)
    );
    assert_eq!(
        String::from_utf8(stderr).unwrap().trim(),
        "read 200006 bytes"
    );
}

/// More error output than an OS pipe holds, but less than the host's
/// buffer, does not stall a job reading only stdout. With `Discard` or
/// `MergeStdout` no volume stalls it.
#[test]
fn error_output_does_not_stall_a_stdout_reader() {
    let paced = fixture("paced");
    let cases = [
        (Stderr::Pipe, 300_000u64),
        (Stderr::Discard, 8 << 20),
        (Stderr::MergeStdout, 8 << 20),
    ];
    let got = Arc::new(Mutex::new(Vec::new()));
    let out = got.clone();
    Jobs::new(1).run(true, move || {
        for (stderr, flood) in cases {
            let mut request = command(&paced, &["3", "0", "out", &flood.to_string()]);
            request.stderr = stderr;
            let token = spawn(&request).expect("spawned");
            let stdout = read_all(token, 0);
            out.lock()
                .unwrap()
                .push((stderr, stdout.len(), wait(token)));
        }
    });
    let got = got.lock().unwrap();
    let out_lines = "out 0\nout 1\nout 2\n".len();
    assert_eq!(
        got.as_slice(),
        [
            (Stderr::Pipe, out_lines, 0),
            (Stderr::Discard, out_lines, 0),
            (Stderr::MergeStdout, out_lines + (8 << 20), 0),
        ]
    );
}

/// With `Pipe` and more error output than the host buffers, a job reading
/// only stdout stalls, as documented; stopping the job ends it promptly,
/// and the child with it.
#[test]
fn the_documented_stall_can_be_stopped() {
    let jobs = Jobs::new(1);
    let request = command(
        &fixture("paced"),
        &["3", "0", "out", &(8u64 << 20).to_string()],
    );
    let pid = Arc::new(AtomicU32::new(0));
    let seen = pid.clone();
    let handle = jobs.submit(true, move || {
        let token = spawn(&request).expect("spawned");
        seen.store(pid_of(token), Ordering::Release);
        let _ = read_all(token, 0);
        unreachable!("the stalled read returned");
    });
    let until = Instant::now() + Duration::from_secs(10);
    while (pid.load(Ordering::Acquire) == 0
        || jobs.pool.job_phase(handle.id()) != Some(JobPhase::Waiting))
        && Instant::now() < until
    {
        std::thread::sleep(Duration::from_millis(10));
    }
    // Still stalled a moment later: the child waits on its full stderr.
    std::thread::sleep(Duration::from_millis(300));
    assert_eq!(jobs.pool.job_phase(handle.id()), Some(JobPhase::Waiting));
    let child = pid.load(Ordering::Acquire);
    assert!(alive(child), "the child should be stalled, not ended");
    let t0 = Instant::now();
    assert!(handle.cancel());
    let stats = handle
        .wait_timeout(Duration::from_secs(5))
        .expect("stopped");
    assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
    assert!(
        t0.elapsed() < Duration::from_millis(500),
        "{:?}",
        t0.elapsed()
    );
    handles::reap_retired();
    assert!(
        ends_within(child, Duration::from_secs(5)),
        "the child outlived the stop"
    );
}

/// `kill!` ends one child and everything it started; a second child and
/// its own child keep running.
#[test]
fn kill_ends_one_tree_only() {
    let spawn_child = fixture("spawn-child");
    let pids = Arc::new(Mutex::new(Vec::new()));
    let seen = pids.clone();
    Jobs::new(1).run(true, move || {
        let first = spawn(&command(&spawn_child, &["stay", "60000"])).expect("first");
        let second = spawn(&command(&spawn_child, &["stay", "60000"])).expect("second");
        let first_child = grandchild(&read_line(first));
        let second_child = grandchild(&read_line(second));
        assert_eq!(take(roc_cmd_kill(first)), []);
        assert_eq!(wait(first), process::KILLED_EXIT_CODE);
        let first_ended = ends_within(first_child, Duration::from_secs(5));
        let second_alive = alive(pid_of(second)) && alive(second_child);
        seen.lock().unwrap().extend([
            u32::from(first_ended),
            u32::from(second_alive),
            second_child,
        ]);
        assert_eq!(take(roc_cmd_kill(second)), []);
        assert_eq!(wait(second), process::KILLED_EXIT_CODE);
    });
    let pids = pids.lock().unwrap();
    assert_eq!(pids[..2], [1, 1], "first tree ended, second kept running");
    assert!(ends_within(pids[2], Duration::from_secs(5)));
}

/// `wait!` answers when the direct child exits, while its own child is
/// still running.
#[test]
fn wait_returns_with_a_grandchild_alive() {
    let request = command(&fixture("spawn-child"), &["exit", "60000"]);
    let got = Arc::new(Mutex::new(None));
    let out = got.clone();
    Jobs::new(1).run(true, move || {
        let token = spawn(&request).expect("spawned");
        let child = grandchild(&read_line(token));
        let t0 = Instant::now();
        let exit = wait(token);
        let waited = t0.elapsed();
        let still = alive(child);
        assert_eq!(take(roc_cmd_kill(token)), []);
        *out.lock().unwrap() = Some((exit, waited, still, child));
    });
    let (exit, waited, still, child) = got.lock().unwrap().take().expect("an answer");
    assert_eq!(exit, 0);
    assert!(waited < Duration::from_secs(10), "{waited:?}");
    assert!(still, "the grandchild had ended");
    assert!(
        ends_within(child, Duration::from_secs(5)),
        "kill! left the grandchild"
    );
}

/// `output!` past its bound ends the child and answers `TooLarge`.
#[test]
fn output_past_its_bound_is_too_large() {
    let flood = (OUTPUT_LIMIT + 4096).to_string();
    let request = command(&fixture("paced"), &["1", "0", "out", &flood]);
    let got = Arc::new(Mutex::new(None));
    let out = got.clone();
    Jobs::new(1).run(true, move || {
        *out.lock().unwrap() = Some(output(&request));
    });
    let mut expected = vec![TOO_LARGE];
    expected.extend((OUTPUT_LIMIT as u64).to_le_bytes());
    assert_eq!(got.lock().unwrap().take(), Some(expected));
}

/// A job waiting on a child holds no worker thread: on a pool of one, a
/// second job runs to its end while the first waits.
#[test]
fn a_waiting_job_leaves_its_thread() {
    let jobs = Jobs::new(1);
    let request = command(&fixture("paced"), &["2", "800", "out"]);
    let first_done = Arc::new(AtomicBool::new(false));
    let done = first_done.clone();
    let first = jobs.submit(true, move || {
        let _ = collected(&output(&request));
        done.store(true, Ordering::Release);
    });
    let ran_while_waiting = Arc::new(AtomicBool::new(false));
    let ran = ran_while_waiting.clone();
    let observed = first_done.clone();
    std::thread::sleep(Duration::from_millis(200));
    let second = jobs.submit(true, move || {
        ran.store(!observed.load(Ordering::Acquire), Ordering::Release);
    });
    assert_eq!(
        second.wait_timeout(Duration::from_secs(5)).unwrap().outcome,
        Some(JobOutcome::Ok)
    );
    assert_eq!(
        first.wait_timeout(Duration::from_secs(10)).unwrap().outcome,
        Some(JobOutcome::Ok)
    );
    assert!(
        ran_while_waiting.load(Ordering::Acquire),
        "the second job waited for the first"
    );
}

/// The end of a job ends the children it still holds: its slots retire
/// and the destructor ends each tree.
#[test]
fn the_end_of_a_job_ends_its_children() {
    let request = command(&fixture("spawn-child"), &["stay", "60000"]);
    let pids = Arc::new(Mutex::new(Vec::new()));
    let seen = pids.clone();
    Jobs::new(1).run(true, move || {
        let token = spawn(&request).expect("spawned");
        let child = grandchild(&read_line(token));
        seen.lock().unwrap().extend([pid_of(token), child]);
    });
    handles::reap_retired();
    for pid in pids.lock().unwrap().iter() {
        assert!(
            ends_within(*pid, Duration::from_secs(5)),
            "{pid} outlived its job"
        );
    }
}

/// Closing the app ends every child: a helper process (this test binary,
/// running `app_close_helper`) starts a child with a child of its own and
/// exits without any cleanup; the app's job object ends both.
#[test]
fn closing_the_app_leaves_no_children() {
    let _ = fixtures();
    let me = std::env::current_exe().unwrap();
    let out = std::process::Command::new(me)
        .args([
            "--ignored",
            "--exact",
            "--nocapture",
            "effects::cmd::tests::app_close_helper",
        ])
        .env("ROC_CMD_APP_CLOSE_HELPER", "1")
        .output()
        .expect("run the helper");
    let text = String::from_utf8_lossy(&out.stdout);
    let line = text
        .lines()
        .find_map(|line| line.strip_prefix("CMD-PIDS "))
        .unwrap_or_else(|| panic!("no pids from the helper: {text}"));
    let pids: Vec<u32> = line.split(' ').map(|p| p.parse().unwrap()).collect();
    assert_eq!(pids.len(), 2);
    for pid in pids {
        assert!(
            ends_within(pid, Duration::from_secs(5)),
            "{pid} outlived the app"
        );
    }
}

/// The helper `closing_the_app_leaves_no_children` starts.
#[test]
#[ignore = "a helper process for closing_the_app_leaves_no_children"]
fn app_close_helper() {
    if std::env::var_os("ROC_CMD_APP_CLOSE_HELPER").is_none() {
        return;
    }
    let request = command(&fixture("spawn-child"), &["stay", "60000"]);
    let jobs = Jobs::new(1);
    let printed = Arc::new(AtomicBool::new(false));
    let done = printed.clone();
    let _held = jobs.submit(true, move || {
        let token = spawn(&request).expect("spawned");
        let child = grandchild(&read_line(token));
        println!("CMD-PIDS {} {child}", pid_of(token));
        done.store(true, Ordering::Release);
        // Hold the child until the process ends.
        let _ = wait(token);
    });
    let until = Instant::now() + Duration::from_secs(30);
    while !printed.load(Ordering::Acquire) && Instant::now() < until {
        std::thread::sleep(Duration::from_millis(10));
    }
    // Exit with the child running and no cleanup: only the app's job
    // object can end it.
    std::process::exit(0);
}

/// Local only: 1,000 jobs, each waiting on a child that has a child of its
/// own, all cancelled. No child or descendant is left, and the heap holds
/// no process.
#[test]
#[ignore = "local only: starts 2,000 processes"]
fn a_thousand_cancelled_jobs_leave_nothing() {
    let jobs = Jobs::new(8);
    let spawn_child = fixture("spawn-child");
    let pids = Arc::new(Mutex::new(Vec::new()));
    let started = Arc::new(AtomicU64::new(0));
    let mut handles_ = Vec::new();
    for _ in 0..1000 {
        let request = command(&spawn_child, &["stay", "600000"]);
        let seen = pids.clone();
        let count = started.clone();
        handles_.push(jobs.submit(true, move || {
            let token = spawn(&request).expect("spawned");
            let child = grandchild(&read_line(token));
            seen.lock().unwrap().extend([pid_of(token), child]);
            count.fetch_add(1, Ordering::AcqRel);
            let _ = wait(token);
        }));
    }
    let until = Instant::now() + Duration::from_secs(300);
    while started.load(Ordering::Acquire) < 1000 && Instant::now() < until {
        std::thread::sleep(Duration::from_millis(50));
    }
    assert_eq!(started.load(Ordering::Acquire), 1000);
    for handle in &handles_ {
        assert!(handle.cancel());
    }
    for handle in handles_ {
        let stats = handle
            .wait_timeout(Duration::from_secs(30))
            .expect("stopped");
        assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
    }
    handles::reap_retired();
    for pid in pids.lock().unwrap().iter() {
        assert!(ends_within(*pid, Duration::from_secs(10)), "{pid} was left");
    }
    let live = handles::live_resources()
        .into_iter()
        .find(|(kind, _)| *kind == process::KIND);
    assert_eq!(live.map(|(_, counts)| counts.resources), None);
}

// ---------------------------------------------------------- simulated ----
//
// T2: in a spec without `(live-effects cmd)`, the process simulator plays
// the program. These jobs stand in for such a spec (`simulate_for_test`);
// its clocks are Windows' here, as under `(live-effects time)`, since a
// host test runs no spec steps. The specs in `tests/native-input` cover
// virtual time.

/// A spec's simulation with `fixture` bound to the program `tool`.
fn simulation(fixture: &str) -> Arc<Mutex<crate::spec::io::SpecIo>> {
    let mut io = crate::spec::io::SpecIo::default();
    let text = format!("roc-spec-io 1 process\n{fixture}");
    io.setup(
        "setup-process-fixture",
        &["named", "tool", "tool.run"],
        |_| Ok(text.clone()),
    )
    .unwrap();
    Arc::new(Mutex::new(io))
}

impl Jobs {
    /// Run `body` as a job in a spec that simulates `Cmd` with `io`.
    fn run_simulated(
        &self,
        granted: bool,
        io: &Arc<Mutex<crate::spec::io::SpecIo>>,
        mut body: impl FnMut() + Send + 'static,
    ) -> JobFinishStats {
        let io = io.clone();
        self.run(granted, move || {
            simulate_for_test(Some(io.clone()));
            body();
            simulate_for_test(None);
        })
    }
}

/// A fixture cannot grant: without `Grants.cmd`, a program the spec
/// scripts still answers `NotGranted`, and its run is not used.
#[test]
fn a_fixture_cannot_grant() {
    let io = simulation("process\nstdout text \"hi\"\nexit 0");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run_simulated(false, &io, move || {
        let request = command("tool", &[]);
        seen.lock()
            .unwrap()
            .push((output(&request), spawn(&request).err()));
    });
    assert_eq!(
        answers.lock().unwrap().as_slice(),
        [(vec![NOT_GRANTED], Some(vec![NOT_GRANTED]))]
    );
    assert_eq!(io.lock().unwrap().programs.unused().len(), 1);
}

/// A granted program the spec scripts nothing for answers 160, the same
/// every time; no real program starts, even one on `PATH`.
#[test]
fn a_program_without_a_fixture_is_unavailable() {
    let io = simulation("process\nexit 0");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run_simulated(true, &io, move || {
        let request = command("cmd.exe", &["/c", "exit 0"]);
        seen.lock()
            .unwrap()
            .push((output(&request), spawn(&request).err()));
    });
    let none = vec![host_spec_io::codes::NO_FIXTURE];
    assert_eq!(
        answers.lock().unwrap().as_slice(),
        [(none.clone(), Some(none))]
    );
}

/// `output!` and `spawn!` play the fixture's runs in order: exact
/// arguments, output on each stream, a non-zero exit, a failure to start,
/// and the fixture running out.
#[test]
fn simulated_runs_play_their_fixture() {
    let io = simulation(
        "process\narg text \"a b\"\nstdout text \"out\"\nstderr text \"err\"\nexit 3\n\
         process\nno-args\nstdout text \"one\\ntwo\\n\"\nexit 0\n\
         process\nstart not-found",
    );
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run_simulated(true, &io, move || {
        let collected_ = collected(&output(&command("tool", &["a b"])));
        let token = spawn(&command("tool", &[])).expect("spawned");
        let lines = (read_line(token), read_line(token));
        let end = take(roc_cmd_read(token, 0, 64));
        let exit = wait(token);
        let missing = spawn(&command("tool", &[])).err();
        let exhausted = output(&command("tool", &[]));
        seen.lock()
            .unwrap()
            .push((collected_, lines, end, exit, missing, exhausted));
    });
    let answers = answers.lock().unwrap();
    let (collected_, lines, end, exit, missing, exhausted) = &answers[0];
    assert_eq!(collected_, &(3, b"out".to_vec(), b"err".to_vec()));
    assert_eq!(lines, &("one".to_owned(), "two".to_owned()));
    assert_eq!(end, &[1]);
    assert_eq!(*exit, 0);
    assert_eq!(missing, &Some(vec![NOT_FOUND]));
    assert_eq!(exhausted, &[host_spec_io::codes::FIXTURE_EXHAUSTED]);
}

/// Arguments that differ from the fixture answer 162 and fail the spec,
/// naming the fixture and the argument.
#[test]
fn a_different_argument_fails_the_spec() {
    let io = simulation("process\narg text \"--short\"\nexit 0");
    let _failures = crate::spec::io::FAILURE_TESTS
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run_simulated(true, &io, move || {
        seen.lock()
            .unwrap()
            .push(output(&command("tool", &["--long"])));
    });
    assert_eq!(
        answers.lock().unwrap().as_slice(),
        [vec![host_spec_io::codes::MISMATCH]]
    );
    let failure = crate::spec::io::check_failure().unwrap_err();
    assert!(failure.contains("tool.run"), "{failure}");
    assert!(failure.contains("\"--long\""), "{failure}");
}

/// The checks the shell makes without the machine still apply: a batch
/// file, a NUL in an argument, a bad setting and a missing packaged file
/// are refused before the fixture is asked.
#[test]
fn simulated_launches_keep_the_shells_refusals() {
    let io = simulation("process\nexit 0");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run_simulated(true, &io, move || {
        let mut bad_cwd = command("tool", &[]);
        bad_cwd.cwd = Some(String::new());
        let mut packaged = command("tool", &[]);
        packaged.args.push(Arg::Asset("missing".into()));
        seen.lock().unwrap().extend([
            output(&command("run.bat", &[])),
            output(&command("tool", &["ok", "a\0b"])),
            output(&bad_cwd),
            output(&packaged),
        ]);
    });
    assert_eq!(
        answers.lock().unwrap().as_slice(),
        [
            vec![BATCH_FILE],
            [vec![INVALID_ARGUMENT], 1u32.to_le_bytes().to_vec()].concat(),
            vec![INVALID_SETTING],
            vec![NOT_FOUND],
        ]
    );
    assert_eq!(io.lock().unwrap().programs.unused().len(), 1);
}

/// Paced output: a scripted `wait` parks the job until its time, and
/// `kill!` ends a child that would run until killed, whose exit code is
/// then 1.
#[test]
fn simulated_output_is_paced_and_a_child_can_be_killed() {
    let io = simulation(
        "process\nstdout text \"first\\n\"\nwait 150\nstdout text \"second\\n\"\nexit 0\n\
         process\nstdout text \"tick\\n\"\nwait 60000\nstdout text \"never\\n\"",
    );
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run_simulated(true, &io, move || {
        let token = spawn(&command("tool", &[])).expect("spawned");
        let first = read_line(token);
        let began = Instant::now();
        let second = read_line(token);
        let paced = began.elapsed();
        let exit = wait(token);
        let looping = spawn(&command("tool", &[])).expect("spawned");
        let tick = read_line(looping);
        take(roc_cmd_kill(looping));
        let killed = wait(looping);
        let rest = take(roc_cmd_read(looping, 0, 64));
        seen.lock()
            .unwrap()
            .push((first, second, paced, exit, tick, killed, rest));
    });
    let answers = answers.lock().unwrap();
    let (first, second, paced, exit, tick, killed, rest) = &answers[0];
    assert_eq!((first.as_str(), second.as_str()), ("first", "second"));
    assert!(*paced >= Duration::from_millis(100), "{paced:?}");
    assert_eq!(*exit, 0);
    assert_eq!(tick, "tick");
    assert_eq!(*killed, process::KILLED_EXIT_CODE);
    assert_eq!(rest, &[1]);
}

/// A simulated child is an exclusive process handle like a real one: sent
/// away, the sender's token is dead, and the receiver carries on where the
/// child was.
#[test]
fn a_simulated_child_moves_between_jobs() {
    use host_handles::slot::Owner;
    let io = simulation("process\nstdout text \"one\\ntwo\\n\"\nexit 5");
    let moved = Arc::new(Mutex::new(None));
    let jobs = Jobs::new(1);
    let out = moved.clone();
    jobs.run_simulated(true, &io, move || {
        let token = spawn(&command("tool", &[])).expect("spawned");
        assert_eq!(read_line(token), "one");
        let sent = process::TABLE
            .send(Token(token), &|_| true, Owner::Page, |_| {
                unreachable!("exclusive")
            })
            .expect("sent");
        assert_eq!(take(roc_cmd_read(token, 0, 64)), [CLOSED]);
        *out.lock().unwrap() = Some(sent);
    });
    let sent = moved.lock().unwrap().take().expect("a sent token");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    jobs.run_simulated(true, &io, move || {
        let owner = with_job_run(|run| run.owner());
        let received = process::TABLE
            .send(sent, &|o| o == Owner::Page, owner, |_| unreachable!())
            .expect("received");
        let line = read_line(received.0);
        let exit = wait(received.0);
        seen.lock().unwrap().push((line, exit));
    });
    assert_eq!(answers.lock().unwrap().as_slice(), [("two".to_owned(), 5)]);
}

/// `record-fixtures`: a program the spec names runs for real, and what it
/// did (its arguments, the input the job wrote, its output and exit code)
/// is written as a process fixture that replays it. A named program that
/// is missing records a failure to start, and a program the spec does not
/// name stays simulated and is never run.
#[test]
fn the_recorder_writes_what_a_real_program_did() {
    let program = fixture("read-stdin");
    let mut io = crate::spec::io::SpecIo::new(true);
    io.setup(
        "setup-process-fixture",
        &["named", &program, "fixtures/read.run"],
        |path| Err(format!("a recording reads no fixture, not {path}")),
    )
    .unwrap();
    io.setup(
        "setup-process-fixture",
        &["named", "no-such-program-here.exe", "fixtures/missing.run"],
        |path| Err(format!("a recording reads no fixture, not {path}")),
    )
    .unwrap();
    let io = Arc::new(Mutex::new(io));
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    let request = command(&program, &["4"]);
    Jobs::new(1).run_simulated(true, &io, move || {
        let token = spawn(&request).expect("spawned");
        assert!(take(roc_cmd_write(token, list(b"hello"))).is_empty());
        take(roc_cmd_close_input(token));
        let out = read_all(token, 0);
        let err = read_all(token, 1);
        let exit = wait(token);
        let missing = spawn(&command("no-such-program-here.exe", &[])).err();
        let unnamed = spawn(&command("cmd.exe", &[])).err();
        seen.lock()
            .unwrap()
            .push((out, err, exit, missing, unnamed));
    });
    let answers = answers.lock().unwrap();
    let (out, err, exit, missing, unnamed) = &answers[0];
    assert_eq!(
        (out.as_slice(), err.as_slice(), *exit),
        (&b"hello"[..], &b"read 5 bytes\n"[..], 4)
    );
    assert_eq!(missing, &Some(vec![NOT_FOUND]));
    assert_eq!(unnamed, &Some(vec![host_spec_io::codes::NO_FIXTURE]));

    let out_dir = scratch_file("recorded");
    let (mut written, unused) = io.lock().unwrap().write_recordings(&out_dir).unwrap();
    written.sort();
    assert_eq!(written, ["fixtures/missing.run", "fixtures/read.run"]);
    assert!(unused.is_empty());
    let text = std::fs::read_to_string(out_dir.join("fixtures/read.run")).unwrap();
    // A real child's two streams arrive in whatever order their reads
    // complete, so each stream is compared on its own.
    use host_spec_io::fixture::{ArgsRule, ProcEvent as Event};
    let recorded = host_spec_io::fixture::ProcessFixture::parse(&text).unwrap();
    let [run] = recorded.runs.as_slice() else {
        panic!("one run: {text}")
    };
    assert_eq!(run.args, ArgsRule::Exactly(vec!["4".into()]), "{text}");
    let (mut stdin, mut stdout, mut stderr, mut closed, mut exit) =
        (Vec::new(), Vec::new(), Vec::new(), false, None);
    for line in &run.events {
        match &line.event {
            Event::Stdin(bytes) => stdin.extend_from_slice(bytes),
            Event::Stdout(bytes) => stdout.extend_from_slice(bytes),
            Event::Stderr(bytes) => stderr.extend_from_slice(bytes),
            Event::StdinClosed => closed = true,
            Event::Exit(code) => exit = Some(*code),
            other => panic!("unexpected {other:?} in {text}"),
        }
    }
    assert_eq!(
        (
            stdin.as_slice(),
            stdout.as_slice(),
            stderr.as_slice(),
            closed,
            exit
        ),
        (
            &b"hello"[..],
            &b"hello"[..],
            &b"read 5 bytes\n"[..],
            true,
            Some(4)
        ),
        "{text}"
    );
    let missing = std::fs::read_to_string(out_dir.join("fixtures/missing.run")).unwrap();
    assert!(
        missing.contains("process\nstart not-found\nno-args\n"),
        "{missing}"
    );
}

/// Stopping a job while parked in `wait!` (real) or `read!` (simulated) must
/// not leak `Arc<Shared>` or `Arc<Sim>` on the unwound fiber stack (Rule R2).
#[test]
fn stopped_job_parked_in_wait_or_simulated_read_leaks_no_child_arc() {
    // 1. Real child parked in `roc_cmd_wait`.
    let jobs = Jobs::new(1);
    let request = command(&fixture("spawn-child"), &["stay", "60000"]);
    let weak_real: Arc<Mutex<Option<std::sync::Weak<process::Shared>>>> =
        Arc::new(Mutex::new(None));
    let slot_real = weak_real.clone();
    let handle = jobs.submit(true, move || {
        let token = spawn(&request).expect("spawned");
        let shared = process::lookup(token).expect("real child");
        *slot_real.lock().unwrap() = Some(Arc::downgrade(&shared));
        drop(shared);
        let _ = roc_cmd_wait(token);
        unreachable!("wait returned while cancelled");
    });
    let until = Instant::now() + Duration::from_secs(10);
    while (weak_real.lock().unwrap().is_none()
        || jobs.pool.job_phase(handle.id()) != Some(JobPhase::Waiting))
        && Instant::now() < until
    {
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(jobs.pool.job_phase(handle.id()), Some(JobPhase::Waiting));
    assert!(handle.cancel());
    let stats = handle
        .wait_timeout(Duration::from_secs(5))
        .expect("stopped");
    assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
    handles::reap_retired();
    let weak = weak_real.lock().unwrap().clone().expect("recorded weak");
    let until = Instant::now() + Duration::from_secs(5);
    while weak.strong_count() > 0 && Instant::now() < until {
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(
        weak.strong_count(),
        0,
        "Arc<Shared> leaked on unwound fiber stack across wait_park"
    );

    // 2. Simulated child parked in `roc_cmd_read`.
    let mut io = crate::spec::io::SpecIo::default();
    io.setup(
        "setup-process-fixture",
        &["named", "slow.exe", "slow.run"],
        |_| Ok("roc-spec-io 1 process\nprocess\nwait 60000\nexit 0\n".into()),
    )
    .unwrap();
    let io = Arc::new(Mutex::new(io));
    let weak_sim: Arc<Mutex<Option<std::sync::Weak<simulated::Sim>>>> = Arc::new(Mutex::new(None));
    let slot_sim = weak_sim.clone();
    let jobs = Jobs::new(1);
    let io_job = io.clone();
    let handle = jobs.submit(true, move || {
        simulate_for_test(Some(io_job.clone()));
        let token = spawn(&command("slow.exe", &[])).expect("spawned");
        if let Ok(Child::Simulated(sim)) = process::lookup_child(token) {
            *slot_sim.lock().unwrap() = Some(Arc::downgrade(&sim));
        }
        let _ = roc_cmd_read(token, 0, 64);
        unreachable!("simulated read returned while cancelled");
    });
    let until = Instant::now() + Duration::from_secs(10);
    while (weak_sim.lock().unwrap().is_none()
        || jobs.pool.job_phase(handle.id()) != Some(JobPhase::Waiting))
        && Instant::now() < until
    {
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(jobs.pool.job_phase(handle.id()), Some(JobPhase::Waiting));
    assert!(handle.cancel());
    let stats = handle
        .wait_timeout(Duration::from_secs(5))
        .expect("stopped");
    assert_eq!(stats.outcome, Some(JobOutcome::Cancelled));
    handles::reap_retired();
    let weak = weak_sim.lock().unwrap().clone().expect("recorded weak");
    assert_eq!(
        weak.strong_count(),
        0,
        "Arc<Sim> leaked on unwound fiber stack across wait_park"
    );
}

/// A `"` in a program name is rejected as `INVALID_PROGRAM` before `is_file()`
/// (real) or fixture lookup (simulated).
#[test]
fn quote_in_program_name_is_invalid_program_real_and_simulated() {
    let real = Arc::new(Mutex::new(Vec::new()));
    let seen = real.clone();
    Jobs::new(1).run(true, move || {
        seen.lock()
            .unwrap()
            .push(output(&command("bad\"tool.exe", &[])));
        seen.lock()
            .unwrap()
            .push(spawn(&command("C:\\dir\\bad\"tool.exe", &[])).unwrap_err());
    });
    assert_eq!(
        *real.lock().unwrap(),
        vec![vec![INVALID_PROGRAM], vec![INVALID_PROGRAM]]
    );

    let io = Arc::new(Mutex::new(crate::spec::io::SpecIo::default()));
    let sim = Arc::new(Mutex::new(Vec::new()));
    let seen = sim.clone();
    Jobs::new(1).run_simulated(true, &io, move || {
        seen.lock()
            .unwrap()
            .push(output(&command("bad\"tool.exe", &[])));
    });
    assert_eq!(*sim.lock().unwrap(), vec![vec![INVALID_PROGRAM]]);
}

/// Hitting the per-job cap (`JOB_CAP` = 64) reports 64 in `TooManyProcesses`,
/// not the global `APP_CAP` (1024).
#[test]
fn job_cap_reports_64_not_app_cap() {
    let echo = fixture("echo-args");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = answers.clone();
    Jobs::new(1).run(true, move || {
        let mut boxes = Vec::with_capacity(process::JOB_CAP as usize);
        for _ in 0..process::JOB_CAP {
            let slot = roc_cmd_mint();
            // SAFETY: `roc_cmd_mint` returns a live `Box(U64)`.
            let token = unsafe { *slot.cast::<u64>() };
            assert_eq!(Token(token).kind(), process::KIND);
            boxes.push(slot);
        }
        // 65th via `spawn!`:
        let spawn_err = spawn(&command(&echo, &[])).unwrap_err();
        // 65th via `output!`:
        let output_err = output(&command(&echo, &[]));
        seen.lock().unwrap().extend([spawn_err, output_err]);
        drop(boxes);
    });
    let mut expected = vec![TOO_MANY];
    expected.extend(u64::from(process::JOB_CAP).to_le_bytes());
    let answers = answers.lock().unwrap();
    assert_eq!(answers.as_slice(), [expected.clone(), expected]);
}

/// `process::collect` propagates pipe failures (`Taken::Failed`) as
/// `Collected::Failed(code)` instead of silently truncating output.
#[test]
fn collect_propagates_pipe_failure_as_unavailable() {
    let echo = fixture("echo-args");
    let got = Arc::new(Mutex::new(None));
    let out = got.clone();
    Jobs::new(1).run(true, move || {
        let failed = preempt::host_call(|| {
            // Launch a real child into a slot, inject a pipe failure on stdout,
            // and verify `process::collect` returns `Collected::Failed(995)`.
            let req = command(&echo, &["hi"]);
            let child = launch::launch(
                req,
                Consumer::Collect {
                    limit: OUTPUT_LIMIT,
                },
                None,
            )
            .expect("launched");
            let token = mint_or_wait().expect("minted");
            assert!(process::fill(token.0, Child::Real(child)).is_ok());
            // Wait for exit, then inject a failed pipe state before collecting.
            process::wait(process::lookup, token.0).expect("exited");
            {
                let shared = process::lookup(token.0).unwrap();
                let mut state = shared.lock();
                state.pipes = host_cmd::Pipes::new(
                    Consumer::Collect {
                        limit: OUTPUT_LIMIT,
                    },
                    Stderr::Pipe,
                );
                let _ = state.pipes.next_read(Stream::Stdout);
                let _ = state.pipes.on_failed(Stream::Stdout, 995);
                let _ = state.pipes.next_read(Stream::Stderr);
                let _ = state.pipes.on_end(Stream::Stderr);
            }
            let collected = process::collect(token.0, |_| {});
            matches!(collected, Ok(process::Collected::Failed(995)))
        });
        *out.lock().unwrap() = Some(failed);
    });
    assert_eq!(*got.lock().unwrap(), Some(true));
}

/// Request validation refusals in `spawn!` / `output!` do NOT mark the active
/// run (D7), while carried `Process` handle operations (`read`, `write`,
/// `close_input`, `wait`, `kill`) DO mark it.
#[test]
fn mark_active_run_skips_failed_validation_and_fires_on_carried_ops() {
    struct MarkGate {
        pool: OnceLock<std::sync::Weak<WorkerPool>>,
        marks: AtomicU32,
    }

    impl GateHook for MarkGate {
        fn request(&self, _job_id: u64, bytes: usize) -> GateDecision {
            GateDecision::Granted(bytes.max(arena::CREDIT_QUANTUM))
        }

        fn woken(&self, job_id: u64) {
            if let Some(pool) = self.pool.get().and_then(std::sync::Weak::upgrade) {
                let _ = pool.resume_waiting(job_id);
            }
        }

        fn mark_run(&self, _job_id: u64) {
            self.marks.fetch_add(1, Ordering::AcqRel);
        }
    }

    let run_checked = |body: Box<dyn FnMut() + Send>| -> u32 {
        let region = Region::with_size(64 << 20, false).expect("test region");
        let pool = Arc::new(WorkerPool::new(WorkerPoolConfig {
            worker_count: 1,
            region: Some(region),
            spec_mode: false,
            spec_yield_every_tail: false,
            forced_tier: None,
            slice_ms: 5,
        }));
        let gate = Arc::new(MarkGate {
            pool: OnceLock::new(),
            marks: AtomicU32::new(0),
        });
        let _ = gate.pool.set(Arc::downgrade(&pool));
        let mut body = body;
        let handle = pool.submit(
            JobRun::new(),
            FnBody(move || {
                preempt::enter_roc();
                grant_for_test(true);
                body();
            }),
            None,
            gate.clone(),
        );
        let stats = handle.wait_timeout(Duration::from_secs(10)).unwrap();
        assert_eq!(stats.outcome, Some(JobOutcome::Ok));
        gate.marks.load(Ordering::Acquire)
    };

    // Failed request validation in `output!` and `spawn!` must NOT mark the run.
    let marks = run_checked(Box::new(|| {
        assert_eq!(output(&command("bad\"name.exe", &[])), [INVALID_PROGRAM]);
        let mut bad_env = command("nonexistent.exe", &[]);
        bad_env.env = vec![("=".into(), "v".into())];
        assert_eq!(spawn(&bad_env).unwrap_err(), [NOT_FOUND]);
    }));
    assert_eq!(marks, 0, "validation refusals must not mark active run");

    // Each carried `Process` handle op must mark the run.
    for op in 0..5 {
        let marks = run_checked(Box::new(move || match op {
            0 => {
                let _ = take(roc_cmd_read(0, 0, 16));
            }
            1 => {
                let _ = take(roc_cmd_write(0, list(b"x")));
            }
            2 => {
                let _ = take(roc_cmd_close_input(0));
            }
            3 => {
                let _ = take(roc_cmd_wait(0));
            }
            _ => {
                let _ = take(roc_cmd_kill(0));
            }
        }));
        assert_eq!(marks, 1, "carried process op {op} must mark active run");
    }
}

/// At `JOB_CAP` with a dropped box waiting to be published, `roc_cmd_mint`
/// publishes pending drops and waits for the reaper to free the slot (H7).
#[test]
fn mint_publishes_drops_and_waits_for_reaper_at_job_cap() {
    let ok = Arc::new(AtomicBool::new(false));
    let flag = ok.clone();
    Jobs::new(1).run(true, move || {
        let mut boxes = Vec::with_capacity(process::JOB_CAP as usize);
        for _ in 0..process::JOB_CAP {
            let slot = roc_cmd_mint();
            let token = unsafe { *slot.cast::<u64>() };
            assert_eq!(Token(token).kind(), process::KIND);
            boxes.push(slot);
        }
        // Mark one box dropped (as `roc_dealloc` does): unpublished until the next mint.
        let dropped = boxes.pop().unwrap();
        // SAFETY: `dropped` is a live `Box(U64)` slot from `roc_cmd_mint`.
        let dropped_token = Token(unsafe { *dropped.cast::<u64>() });
        handles::heap()
            .drop_box(dropped_token.kind(), dropped_token.index())
            .expect("mark box dropped");
        // Minting the replacement must publish the drop and wait for the reaper.
        let replacement = roc_cmd_mint();
        // SAFETY: `replacement` is a live `Box(U64)`.
        let token = unsafe { *replacement.cast::<u64>() };
        flag.store(Token(token).kind() == process::KIND, Ordering::Release);
    });
    assert!(ok.load(Ordering::Acquire));
}
