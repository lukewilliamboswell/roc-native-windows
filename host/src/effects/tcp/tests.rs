//! TCP's host tests: the policy before anything, loopback round trips on
//! N's ports (47200–47399), a connection moving between jobs, waits that
//! hold no thread, and memory that outlives a cancelled operation.
//!
//! Tests that need the ldap3-roc OpenLDAP container (LDAPS on 47851, plain
//! LDAP on 47850, its CA named by `ROC_WINDOWS_TLS_TEST_CA`) or that are
//! long are `#[ignore]`d: local runs only, never CI.

use super::super::arena::Region;
use super::super::preempt::{
    GateDecision, GateHook, JobBody, JobHandle, JobOutcome, JobPhase, PreemptTier, WorkerPool,
    WorkerPoolConfig, enter_roc,
};
use super::super::reactor;
use super::super::workers::{JobRun, handoff};
use super::conn;
use super::*;
use host_policy::tcp::{Policy, Written};
use std::cell::Cell;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::atomic::AtomicUsize;
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, Weak};
use std::time::{Duration, Instant};

/// The endpoints a test grants, in place of the sealed process table.
static POLICY: Mutex<Option<Policy>> = Mutex::new(None);

pub(super) fn policy() -> Option<Policy> {
    POLICY.lock().unwrap().clone()
}

/// Grant `127.0.0.1` on `port` alone, for the crawl benchmark.
pub(super) fn grant_loopback(port: u16) {
    let mut policy = POLICY.lock().unwrap();
    let granted = Target::parse("127.0.0.1", port).expect("a target");
    if policy.as_ref().is_some_and(|p| p.admits(&granted)) {
        return;
    }
    *policy = Some(
        Policy::from_entries(&[Written::Exact("127.0.0.1".into(), u32::from(port))])
            .expect("a valid grant"),
    );
}

/// What a connect touched, counted per thread: a job's calls run on its
/// worker thread, and each test has its own pool.
#[derive(Clone, Copy)]
pub(super) enum Touch {
    Lookup,
    Socket,
    Slot,
}

thread_local! {
    static TOUCHED: Cell<[usize; 3]> = const { Cell::new([0; 3]) };
}

pub(super) fn touched(what: Touch) {
    TOUCHED.with(|cell| {
        let mut counts = cell.get();
        counts[what as usize] += 1;
        cell.set(counts);
    });
}

fn touches() -> [usize; 3] {
    TOUCHED.with(Cell::get)
}

const ROUND_TRIP: u16 = 47200;
const LOCALHOST: u16 = 47201;
const MOVED: u16 = 47202;
const DELAYED: u16 = 47203;
const TIMEOUT: u16 = 47204;
const MANY: u16 = 47205;
const NOBODY: u16 = 47206;
const DENIED: u16 = 47207;
const LOOKUP: u16 = 47208;
/// The recorder's loopback server (47210 is the crawl benchmark's).
const RECORDED: u16 = 47211;
/// A simulated endpoint: nothing listens there.
const SIMULATED: u16 = 47212;
const LDAP: u16 = 47850;
const LDAPS: u16 = 47851;

/// Tests share the reactor's port; a test that holds its packets must run
/// alone, so every test here takes this lock.
static SERIAL: Mutex<()> = Mutex::new(());

/// It also holds the observatory's session lock: these jobs run for
/// seconds and would otherwise be recorded in another test's capture.
pub(super) fn serial() -> (
    MutexGuard<'static, ()>,
    crate::observe::tests::SessionLockGuard,
) {
    let session = crate::observe::tests::session_lock();
    let guard = SERIAL
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let exact = |host: &str, port: u16| Written::Exact(host.into(), u32::from(port));
    let policy = Policy::from_entries(&[
        exact("127.0.0.1", ROUND_TRIP),
        exact("localhost", LOCALHOST),
        exact("127.0.0.1", MOVED),
        exact("127.0.0.1", DELAYED),
        exact("127.0.0.1", TIMEOUT),
        exact("127.0.0.1", MANY),
        exact("127.0.0.1", NOBODY),
        exact("name.invalid", LOOKUP),
        exact("127.0.0.1", RECORDED),
        exact("sim.test", SIMULATED),
        exact("localhost", LDAP),
        exact("localhost", LDAPS),
        exact("127.0.0.1", LDAPS),
    ])
    .expect("a valid grant");
    *POLICY.lock().unwrap() = Some(policy);
    (guard, session)
}

struct FnBody<F: FnMut() + Send>(F);

impl<F: FnMut() + Send> JobBody for FnBody<F> {
    fn execute(&mut self) {
        (self.0)();
    }
}

/// Grants every request and resumes a woken job at once, as the
/// coordinator does.
struct ResumeGate {
    pool: OnceLock<Weak<WorkerPool>>,
}

impl GateHook for ResumeGate {
    fn request(&self, _job_id: u64, bytes: usize) -> GateDecision {
        GateDecision::Granted(bytes.max(super::super::arena::CREDIT_QUANTUM))
    }

    fn woken(&self, job_id: u64) {
        if let Some(pool) = self.pool.get().and_then(Weak::upgrade) {
            let _ = pool.resume_waiting(job_id);
        }
    }
}

struct Jobs {
    pool: Arc<WorkerPool>,
    gate: Arc<ResumeGate>,
}

impl Jobs {
    fn new(workers: usize) -> Jobs {
        let region = Region::with_size(workers.max(2) << 29, false).expect("test region");
        let pool = Arc::new(WorkerPool::new(WorkerPoolConfig {
            worker_count: workers,
            region: Some(region),
            spec_mode: false,
            spec_yield_every_tail: false,
            forced_tier: Some(PreemptTier::Tier1ApcContext),
            slice_ms: 10,
        }));
        let gate = Arc::new(ResumeGate {
            pool: OnceLock::new(),
        });
        let _ = gate.pool.set(Arc::downgrade(&pool));
        Jobs { pool, gate }
    }

    fn run(&self, run: JobRun, mut body: impl FnMut() + Send + 'static) -> JobHandle {
        self.pool.submit(
            run,
            FnBody(move || {
                enter_roc();
                body();
            }),
            None,
            self.gate.clone(),
        )
    }

    fn wait_for_phase(&self, handle: &JobHandle, phase: JobPhase) {
        let until = Instant::now() + Duration::from_secs(10);
        while self.pool.job_phase(handle.id()) != Some(phase) {
            assert!(Instant::now() < until, "the job never reached {phase:?}");
            std::thread::sleep(Duration::from_millis(1));
        }
    }
}

fn finished(handle: &JobHandle) -> JobOutcome {
    handle
        .wait_timeout(Duration::from_secs(30))
        .expect("the job ended")
        .outcome
        .expect("an outcome")
}

/// An answer's bytes, the list released.
fn bytes_of(answer: RocList) -> Vec<u8> {
    let bytes = answer.bytes().to_vec();
    // SAFETY: a fresh answer only this test holds.
    unsafe { answer.release_bytes() };
    bytes
}

/// `TcpHost.connect!`, encoded as `Tcp.roc` does. Answers the token, or
/// the failure's bytes.
fn connect(tls: bool, host: &str, port: u16, io_ms: Option<u32>) -> Result<u64, Vec<u8>> {
    connect_with(tls, host, port, io_ms, None)
}

/// The connect budget the helpers ask for: 5 s, or more for a test that
/// reaches the internet.
static CONNECT_MS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(5_000);

fn connect_with(
    tls: bool,
    host: &str,
    port: u16,
    io_ms: Option<u32>,
    roots: Option<&[u8]>,
) -> Result<u64, Vec<u8>> {
    let mut request = vec![u8::from(tls)];
    request.extend(port.to_le_bytes());
    request.extend(
        CONNECT_MS
            .load(std::sync::atomic::Ordering::Relaxed)
            .to_le_bytes(),
    );
    match io_ms {
        Some(ms) => {
            request.push(0);
            request.extend(ms.to_le_bytes());
        }
        None => {
            request.push(1);
            request.extend(0u32.to_le_bytes());
        }
    }
    request.extend((host.len() as u32).to_le_bytes());
    request.extend(host.as_bytes());
    match roots {
        None => request.push(0),
        Some(pem) => {
            request.push(1);
            request.extend((pem.len() as u32).to_le_bytes());
            request.extend(pem);
        }
    }
    let answer = bytes_of(roc_tcp_connect(RocList::owned_bytes(&request)));
    match answer.split_first() {
        Some((0, token)) => Ok(u64::from_le_bytes(token.try_into().expect("a token"))),
        _ => Err(answer),
    }
}

fn write(token: u64, bytes: &[u8]) -> Vec<u8> {
    bytes_of(roc_tcp_write(token, RocList::owned_bytes(bytes)))
}

fn read(token: u64, max: u64) -> Vec<u8> {
    bytes_of(roc_tcp_read(token, max))
}

fn read_line(token: u64) -> Vec<u8> {
    bytes_of(roc_tcp_read_line(token))
}

fn ok(payload: &[u8]) -> Vec<u8> {
    let mut answer = vec![0];
    answer.extend(payload);
    answer
}

/// A loopback server on `port` that answers each line with the line.
fn echo(port: u16, connections: usize) -> std::thread::JoinHandle<()> {
    let listener = TcpListener::bind(("127.0.0.1", port)).expect("the test port is free");
    std::thread::spawn(move || {
        for _ in 0..connections {
            let (stream, _) = listener.accept().expect("a connection");
            std::thread::spawn(move || {
                let mut out = stream.try_clone().unwrap();
                for line in BufReader::new(stream).lines() {
                    let Ok(line) = line else { break };
                    if out.write_all(format!("{line}\n").as_bytes()).is_err() {
                        break;
                    }
                }
            });
        }
    })
}

#[test]
fn without_a_grant_nothing_is_resolved_opened_or_taken() {
    let _serial = serial();
    let jobs = Jobs::new(1);
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&answers);
    let handle = jobs.run(JobRun::new(), move || {
        let before = touches();
        let mut found = Vec::new();
        for (host, port) in [
            ("127.0.0.1", DENIED),
            ("denied.example", DENIED),
            ("localhost", ROUND_TRIP),
            // The name as written: an address the granted name resolves
            // to is not that name.
            ("::1", LOCALHOST),
            ("127.0.0.1", 0),
            ("not a host", ROUND_TRIP),
        ] {
            found.push(connect(false, host, port, None));
        }
        found.push(Err(vec![
            touches()
                .iter()
                .zip(before)
                .map(|(after, before)| (after - before) as u8)
                .sum(),
        ]));
        *seen.lock().unwrap() = found;
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    let answers = answers.lock().unwrap();
    for answer in &answers[..answers.len() - 1] {
        assert_eq!(answer, &Err(vec![code::NOT_PERMITTED]));
    }
    assert_eq!(
        answers.last(),
        Some(&Err(vec![0])),
        "no lookup, socket or slot"
    );
}

#[test]
fn without_the_registration_a_connect_is_not_permitted() {
    let _serial = serial();
    *POLICY.lock().unwrap() = None;
    let jobs = Jobs::new(1);
    let answer = Arc::new(Mutex::new(None));
    let seen = Arc::clone(&answer);
    let handle = jobs.run(JobRun::new(), move || {
        *seen.lock().unwrap() = Some(connect(false, "127.0.0.1", ROUND_TRIP, None));
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(
        *answer.lock().unwrap(),
        Some(Err(vec![code::NOT_PERMITTED]))
    );
}

#[test]
fn outside_a_task_every_call_is_the_wrong_context() {
    let _serial = serial();
    let _preparation = crate::context::stand_in(host_policy::context::Context::Preparation);
    assert_eq!(
        connect(false, "127.0.0.1", ROUND_TRIP, None),
        Err(vec![code::WRONG_CONTEXT])
    );
    assert_eq!(read(1, 1), [code::WRONG_CONTEXT]);
    assert_eq!(read_line(1), [code::WRONG_CONTEXT]);
    assert_eq!(write(1, b"x"), [code::WRONG_CONTEXT]);
    assert_eq!(bytes_of(roc_tcp_start_tls(1)), [code::WRONG_CONTEXT]);
    assert_eq!(bytes_of(roc_tcp_close(1)), [code::WRONG_CONTEXT]);
}

#[test]
fn a_loopback_round_trip() {
    let _serial = serial();
    let server = echo(ROUND_TRIP, 1);
    let jobs = Jobs::new(1);
    let log = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&log);
    let handle = jobs.run(JobRun::new(), move || {
        let mut log = Vec::new();
        let token = connect(false, "127.0.0.1", ROUND_TRIP, Some(5_000)).expect("connected");
        // Roc takes the box once; a second ask names nothing.
        let boxed = roc_tcp_box(token);
        // SAFETY: a box's payload is the token.
        log.push(unsafe { boxed.cast::<u64>().read() } == token);
        // SAFETY: as above.
        log.push(unsafe { roc_tcp_box(token).cast::<u64>().read() } == 0);
        log.push(write(token, b"hello\nworld\n") == ok(&[]));
        log.push(read_line(token) == ok(b"hello"));
        log.push(read(token, 3) == ok(b"wor"));
        log.push(read(token, 64) == ok(b"ld\n"));
        // A big write goes in chunks and comes back whole.
        let big: Vec<u8> = (0..300_000u32).map(|i| b'a' + (i % 26) as u8).collect();
        let mut line = big.clone();
        line.push(b'\n');
        log.push(write(token, &line) == ok(&[]));
        log.push(read_line(token) == ok(&big));
        log.push(bytes_of(roc_tcp_close(token)) == ok(&[]));
        log.push(read(token, 1) == [code::CLOSED]);
        log.push(write(token, b"x") == [code::CLOSED]);
        *seen.lock().unwrap() = log;
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    let log = log.lock().unwrap();
    assert_eq!(*log, vec![true; 11], "{log:?}");
    server.join().unwrap();
}

#[test]
fn localhost_needs_no_lookup_and_tries_each_loopback() {
    let _serial = serial();
    // Only IPv4 listens: the IPv6 attempt is refused, the next one taken.
    let server = echo(LOCALHOST, 1);
    let jobs = Jobs::new(1);
    let log = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&log);
    let handle = jobs.run(JobRun::new(), move || {
        let before = touches();
        let token = connect(false, "LocalHost.", LOCALHOST, Some(5_000)).expect("connected");
        let after = touches();
        let mut log = vec![
            after[Touch::Lookup as usize] == before[Touch::Lookup as usize],
            after[Touch::Socket as usize] - before[Touch::Socket as usize] == 2,
        ];
        log.push(write(token, b"ping\n") == ok(&[]));
        log.push(read_line(token) == ok(b"ping"));
        *seen.lock().unwrap() = log;
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(*log.lock().unwrap(), vec![true; 4]);
    server.join().unwrap();
}

#[test]
fn a_refused_connect_and_an_unknown_name_are_typed_and_free_their_slot() {
    let _serial = serial();
    let jobs = Jobs::new(1);
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&answers);
    let handle = jobs.run(JobRun::new(), move || {
        let refused = connect(false, "127.0.0.1", NOBODY, None);
        let unknown = connect(false, "name.invalid", LOOKUP, None);
        *seen.lock().unwrap() = vec![refused, unknown];
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    let answers = answers.lock().unwrap();
    assert_eq!(answers[0], Err(vec![code::REFUSED]));
    assert_eq!(answers[1], Err(vec![code::NAME_NOT_FOUND]));
    wait_for_no_connections();
}

fn wait_for_no_connections() {
    let until = Instant::now() + Duration::from_secs(10);
    while conn::live() != 0 {
        assert!(Instant::now() < until, "{} connections live", conn::live());
        std::thread::sleep(Duration::from_millis(2));
    }
}

#[test]
fn a_read_times_out_and_the_connection_carries_on() {
    let _serial = serial();
    let listener = TcpListener::bind(("127.0.0.1", TIMEOUT)).unwrap();
    let server = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let mut line = [0u8; 5];
        stream.read_exact(&mut line).unwrap();
        stream.write_all(b"late\n").unwrap();
        std::thread::sleep(Duration::from_millis(200));
    });
    let jobs = Jobs::new(1);
    let log = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&log);
    let handle = jobs.run(JobRun::new(), move || {
        let token = connect(false, "127.0.0.1", TIMEOUT, Some(100)).expect("connected");
        let t0 = Instant::now();
        let mut log = vec![read(token, 4) == [code::TIMED_OUT]];
        log.push(t0.elapsed() < Duration::from_secs(2));
        log.push(write(token, b"next\n") == ok(&[]));
        log.push(read_line(token) == ok(b"late"));
        *seen.lock().unwrap() = log;
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(*log.lock().unwrap(), vec![true; 4]);
    server.join().unwrap();
}

#[test]
fn a_connection_answered_by_one_job_carries_on_in_another() {
    let _serial = serial();
    let server = echo(MOVED, 1);
    let jobs = Jobs::new(1);
    let page = Arc::new(Mutex::new(None));
    let answered = Arc::clone(&page);
    let first = jobs.run(JobRun::new(), move || {
        let token = connect(false, "127.0.0.1", MOVED, Some(5_000)).expect("connected");
        assert_eq!(write(token, b"one\ntwo\n"), ok(&[]));
        assert_eq!(read_line(token), ok(b"one"));
        *answered.lock().unwrap() = Some(handoff::answer(token));
        // Moved away: the first job holds nothing now.
        assert_eq!(read(token, 1), [code::DEAD]);
    });
    assert_eq!(finished(&first), JobOutcome::Ok);
    let page = page.lock().unwrap().expect("the page's handle");
    let (request, run, token) = handoff::carry(page);
    let log = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&log);
    let second = jobs.run(run, move || {
        // Mid-conversation: the second line was already buffered.
        let log = vec![
            read_line(token) == ok(b"two"),
            write(token, b"three\n") == ok(&[]),
            read_line(token) == ok(b"three"),
        ];
        *seen.lock().unwrap() = log;
    });
    assert_eq!(finished(&second), JobOutcome::Ok);
    assert_eq!(*log.lock().unwrap(), vec![true; 3]);
    drop(request);
    wait_for_no_connections();
    server.join().unwrap();
}

#[test]
fn a_connection_stopped_mid_read_is_freed_only_after_its_completion() {
    let _serial = serial();
    let listener = TcpListener::bind(("127.0.0.1", DELAYED)).unwrap();
    let server = std::thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        // Hold the connection open, sending nothing.
        let mut sink = [0u8; 1];
        let _ = (&stream).read(&mut sink);
    });
    let jobs = Jobs::new(1);
    let opened = Arc::new(Mutex::new(None));
    let seen = Arc::clone(&opened);
    let handle = jobs.run(JobRun::new(), move || {
        let token = connect(false, "127.0.0.1", DELAYED, None).expect("connected");
        *seen.lock().unwrap() = Some(token);
        let _ = read(token, 16);
        unreachable!("a stopped reader resumed");
    });
    jobs.wait_for_phase(&handle, JobPhase::Waiting);
    let token = opened.lock().unwrap().expect("connected");
    let op = conn::TABLE
        .with(host_handles::token::Token(token), &|_| true, |res| {
            conn::recv_op(res)
        })
        .expect("live");
    reactor::hold_packets();
    assert!(handle.cancel());
    assert_eq!(finished(&handle), JobOutcome::Cancelled);
    // The reaper destroyed the connection and cancelled the receive; its
    // packet is held, so the operation's memory must still be there.
    let until = Instant::now() + Duration::from_secs(5);
    while reactor::held_count() == 0 {
        assert!(Instant::now() < until, "no cancelled completion came");
        std::thread::sleep(Duration::from_millis(1));
    }
    wait_for_no_connections();
    assert_eq!(op.strong_count(), 1, "the kernel's reference keeps it");
    reactor::release_packets();
    assert_eq!(op.strong_count(), 0, "freed once its completion arrived");
    server.join().unwrap();
}

/// The CA of the ldap3-roc test containers.
fn test_ca() -> Vec<u8> {
    let path = std::env::var("ROC_WINDOWS_TLS_TEST_CA")
        .expect("ROC_WINDOWS_TLS_TEST_CA names the test containers' CA PEM");
    std::fs::read(path).unwrap()
}

/// An anonymous simple bind, message id `id`.
fn bind(id: u8) -> Vec<u8> {
    vec![
        0x30, 0x0C, 0x02, 0x01, id, 0x60, 0x07, 0x02, 0x01, 0x03, 0x04, 0x00, 0x80, 0x00,
    ]
}

/// Read one whole short BER message.
fn ldap_message(token: u64) -> Vec<u8> {
    let mut message = Vec::new();
    loop {
        let answer = read(token, 4096);
        assert_eq!(answer.first(), Some(&0), "{answer:?}");
        message.extend(&answer[1..]);
        if message.len() >= 2 && message.len() >= 2 + message[1] as usize {
            return message;
        }
    }
}

/// The result code of a bind response: `30 len 02 01 id 61 len 0a 01 code`.
fn result_code(message: &[u8]) -> Option<u8> {
    let at = message.iter().position(|&b| b == 0x0A)?;
    (message.get(at + 1) == Some(&1)).then(|| message[at + 2])
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn a_tls_connection_answered_by_one_job_carries_on_in_another() {
    let _serial = serial();
    let ca = test_ca();
    let jobs = Jobs::new(1);
    let page = Arc::new(Mutex::new(None));
    let answered = Arc::clone(&page);
    let first = jobs.run(JobRun::new(), move || {
        let token = connect_with(true, "localhost", LDAPS, Some(5_000), Some(&ca))
            .expect("an LDAPS session");
        assert_eq!(write(token, &bind(1)), ok(&[]));
        assert_eq!(result_code(&ldap_message(token)), Some(0));
        *answered.lock().unwrap() = Some(handoff::answer(token));
    });
    assert_eq!(finished(&first), JobOutcome::Ok);
    let page = page.lock().unwrap().expect("the page's handle");
    let (request, run, token) = handoff::carry(page);
    let code = Arc::new(Mutex::new(None));
    let seen = Arc::clone(&code);
    let second = jobs.run(run, move || {
        assert_eq!(write(token, &bind(2)), ok(&[]));
        *seen.lock().unwrap() = result_code(&ldap_message(token));
    });
    assert_eq!(finished(&second), JobOutcome::Ok);
    assert_eq!(*code.lock().unwrap(), Some(0), "the same TLS session");
    drop(request);
    wait_for_no_connections();
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn ldaps_without_the_extra_root_is_an_unknown_issuer() {
    let _serial = serial();
    let jobs = Jobs::new(1);
    let answer = Arc::new(Mutex::new(None));
    let seen = Arc::clone(&answer);
    let handle = jobs.run(JobRun::new(), move || {
        *seen.lock().unwrap() = Some(connect(true, "localhost", LDAPS, Some(5_000)));
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(
        *answer.lock().unwrap(),
        Some(Err(vec![code::UNKNOWN_ISSUER]))
    );
    wait_for_no_connections();
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn start_tls_upgrades_an_open_ldap_connection() {
    let _serial = serial();
    let ca = test_ca();
    let jobs = Jobs::new(1);
    let log = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&log);
    let handle = jobs.run(JobRun::new(), move || {
        let token =
            connect_with(false, "localhost", LDAP, Some(5_000), Some(&ca)).expect("connected");
        let oid = b"1.3.6.1.4.1.1466.20037";
        let mut op = vec![0x77, (oid.len() + 2) as u8, 0x80, oid.len() as u8];
        op.extend_from_slice(oid);
        let mut message = vec![0x30, (op.len() + 3) as u8, 0x02, 0x01, 0x01];
        message.extend(op);
        let mut log = vec![write(token, &message) == ok(&[])];
        log.push(result_code(&ldap_message(token)) == Some(0));
        log.push(bytes_of(roc_tcp_start_tls(token)) == ok(&[]));
        log.push(bytes_of(roc_tcp_start_tls(token)) == [code::ALREADY_TLS]);
        log.push(write(token, &bind(2)) == ok(&[]));
        log.push(result_code(&ldap_message(token)) == Some(0));
        *seen.lock().unwrap() = log;
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(*log.lock().unwrap(), vec![true; 6]);
}

#[test]
#[ignore = "needs the OpenLDAP test container: local only"]
fn validation_does_not_hold_the_worker_thread() {
    let _serial = serial();
    let ca = test_ca();
    // One worker thread: the second job runs only if the first, stalled in
    // validation, gave it back.
    let jobs = Jobs::new(1);
    conn::stall::hold();
    let entered = conn::stall::ENTERED.load(std::sync::atomic::Ordering::Acquire);
    let tls = Arc::new(Mutex::new(None));
    let seen = Arc::clone(&tls);
    let validating = jobs.run(JobRun::new(), move || {
        let answer = connect_with(true, "localhost", LDAPS, Some(30_000), Some(&ca)).is_ok();
        *seen.lock().unwrap() = Some(answer);
    });
    let until = Instant::now() + Duration::from_secs(10);
    while conn::stall::ENTERED.load(std::sync::atomic::Ordering::Acquire) == entered {
        assert!(Instant::now() < until, "validation never started");
        std::thread::sleep(Duration::from_millis(1));
    }
    jobs.wait_for_phase(&validating, JobPhase::Waiting);
    let ran = Arc::new(AtomicUsize::new(0));
    let ran_in_job = Arc::clone(&ran);
    let other = jobs.run(JobRun::new(), move || {
        ran_in_job.fetch_add(1, std::sync::atomic::Ordering::AcqRel);
    });
    assert_eq!(finished(&other), JobOutcome::Ok);
    assert_eq!(ran.load(std::sync::atomic::Ordering::Acquire), 1);
    assert_eq!(*tls.lock().unwrap(), None, "still validating");
    conn::stall::release();
    assert_eq!(finished(&validating), JobOutcome::Ok);
    assert_eq!(*tls.lock().unwrap(), Some(true));
}

/// Local only (plan §8): 1,000 jobs stopped mid-read, half on connections
/// they opened and half on connections they were sent, leave no
/// connection in the heap.
#[test]
#[ignore = "long: local only"]
fn a_thousand_jobs_stopped_mid_read_leave_no_connection() {
    let _serial = serial();
    const JOBS: usize = 1_000;
    let listener = TcpListener::bind(("127.0.0.1", MANY)).unwrap();
    let server = std::thread::spawn(move || {
        let mut held = Vec::new();
        for _ in 0..JOBS {
            held.push(listener.accept().unwrap().0);
        }
        held
    });
    let jobs = Jobs::new(8);
    // Half the connections are opened by a job that answers them.
    let pages = Arc::new(Mutex::new(Vec::new()));
    let mut openers = Vec::new();
    for _ in 0..JOBS / 2 {
        let pages = Arc::clone(&pages);
        openers.push(jobs.run(JobRun::new(), move || {
            let token = connect(false, "127.0.0.1", MANY, None).expect("connected");
            pages.lock().unwrap().push(handoff::answer(token));
        }));
    }
    for opener in &openers {
        assert_eq!(finished(opener), JobOutcome::Ok);
    }
    let mut readers = Vec::new();
    let mut requests = Vec::new();
    for page in pages.lock().unwrap().drain(..) {
        let (request, run, token) = handoff::carry(page);
        requests.push(request);
        readers.push(jobs.run(run, move || {
            let _ = read(token, 16);
        }));
    }
    for _ in 0..JOBS / 2 {
        readers.push(jobs.run(JobRun::new(), move || {
            let token = connect(false, "127.0.0.1", MANY, None).expect("connected");
            let _ = read(token, 16);
        }));
    }
    for reader in &readers {
        jobs.wait_for_phase(reader, JobPhase::Waiting);
    }
    let t0 = Instant::now();
    for reader in &readers {
        assert!(reader.cancel());
    }
    for reader in &readers {
        assert_eq!(finished(reader), JobOutcome::Cancelled);
    }
    drop(requests);
    wait_for_no_connections();
    eprintln!(
        "{JOBS} jobs stopped mid-read and freed in {:?}",
        t0.elapsed()
    );
    drop(server.join().unwrap());
}

/// badssl.com's test hosts, through the hosted functions with the bytes
/// `Tcp.roc` sends: a good chain connects and speaks HTTPS, and each bad
/// one is refused with its typed failure. Contacts the public internet,
/// so local only (the owner allows badssl.com there).
#[test]
#[ignore = "contacts badssl.com: local only"]
fn badssl_chains_are_checked() {
    let _serial = serial();
    *POLICY.lock().unwrap() = Some(
        Policy::from_entries(
            &[
                "badssl.com",
                "expired.badssl.com",
                "wrong.host.badssl.com",
                "self-signed.badssl.com",
                "untrusted-root.badssl.com",
            ]
            .map(|host| Written::Exact(host.into(), 443)),
        )
        .expect("a valid grant"),
    );
    CONNECT_MS.store(30_000, std::sync::atomic::Ordering::Relaxed);
    let jobs = Jobs::new(1);
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&answers);
    let handle = jobs.run(JobRun::new(), move || {
        let mut answers = seen.lock().unwrap();
        let token = connect(true, "badssl.com", 443, Some(30_000)).expect("badssl.com connects");
        let head = write(token, b"HEAD / HTTP/1.0\r\nHost: badssl.com\r\n\r\n");
        let reply = read(token, 64);
        answers.push((head, reply.get(..8).map(<[u8]>::to_vec)));
        let _ = roc_tcp_close(token);
        for host in [
            "expired.badssl.com",
            "wrong.host.badssl.com",
            "self-signed.badssl.com",
            "untrusted-root.badssl.com",
        ] {
            // The hosts are reached over the internet: a connect that times
            // out or is reset is the network, not the chain, so try again.
            let network = [code::CONNECT_TIMED_OUT, code::RESET, code::TIMED_OUT];
            let mut answer = Vec::new();
            for _ in 0..3 {
                let t0 = Instant::now();
                answer = connect(true, host, 443, Some(30_000))
                    .err()
                    .unwrap_or_default();
                eprintln!("{host}: {answer:?} in {:?}", t0.elapsed());
                if !matches!(answer.as_slice(), [code] if network.contains(code)) {
                    break;
                }
            }
            answers.push((answer, None));
        }
    });
    let outcome = handle
        .wait_timeout(Duration::from_secs(300))
        .expect("the job ended")
        .outcome
        .expect("an outcome");
    CONNECT_MS.store(5_000, std::sync::atomic::Ordering::Relaxed);
    assert_eq!(outcome, JobOutcome::Ok);
    let answers = answers.lock().unwrap();
    assert_eq!(answers[0], (ok(&[]), Some(b"\0HTTP/1.".to_vec())));
    let failures: Vec<&[u8]> = answers[1..].iter().map(|(a, _)| a.as_slice()).collect();
    assert_eq!(
        failures,
        [
            &[code::EXPIRED][..],
            &[code::NAME_MISMATCH][..],
            &[code::UNKNOWN_ISSUER][..],
            &[code::UNKNOWN_ISSUER][..],
        ]
    );
    wait_for_no_connections();
}

// ---------------------------------------------------------- simulated ----
//
// T2: in a spec without `(live-effects tcp)`, the spec's network plays the
// endpoint from its fixture. These jobs stand in for such a spec
// (`spec::io::stand_in_for_test`); its clocks are Windows' here, as under
// `(live-effects time)`, since a host test runs no spec steps. The specs in
// `tests/native-input` and `examples/tcp` cover virtual time.

/// A spec's simulation with `fixture` bound to `sim.test` on
/// [`SIMULATED`], written as the spec may write it, and a fixture for an
/// endpoint the app was not granted.
fn simulation(fixture: &str) -> Arc<Mutex<crate::spec::io::SpecIo>> {
    let mut io = crate::spec::io::SpecIo::default();
    let text = format!("roc-spec-io 1 tcp\n{fixture}");
    io.setup(
        "setup-tcp-fixture",
        &["Sim.Test.", &SIMULATED.to_string(), "sim.tcp"],
        |_| Ok(text.clone()),
    )
    .unwrap();
    io.setup(
        "setup-tcp-fixture",
        &["127.0.0.1", &DENIED.to_string(), "denied.tcp"],
        |_| Ok("roc-spec-io 1 tcp\nconnection\nrecv text \"hi\"\n".into()),
    )
    .unwrap();
    Arc::new(Mutex::new(io))
}

impl Jobs {
    /// Run `body` as a job in a spec that simulates TCP with `io`.
    fn run_simulated(
        &self,
        run: JobRun,
        io: &Arc<Mutex<crate::spec::io::SpecIo>>,
        mut body: impl FnMut() + Send + 'static,
    ) -> JobHandle {
        let io = io.clone();
        self.run(run, move || {
            crate::spec::io::stand_in_for_test(Some(io.clone()));
            body();
            crate::spec::io::stand_in_for_test(None);
        })
    }
}

/// A fixture cannot grant: one scripted for an endpoint the app was not
/// granted still answers `NotPermitted`, and is never used. A granted
/// endpoint with no fixture answers 160, and nothing real is touched.
#[test]
fn a_fixture_cannot_grant_and_no_fixture_opens_nothing() {
    let _serial = serial();
    let io = simulation("connection");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&answers);
    let jobs = Jobs::new(1);
    let handle = jobs.run_simulated(JobRun::new(), &io, move || {
        let before = touches();
        let denied = connect(false, "127.0.0.1", DENIED, None);
        let unscripted = connect(true, "127.0.0.1", NOBODY, None);
        let after = touches();
        *seen.lock().unwrap() = vec![
            denied,
            unscripted,
            Err(vec![
                (after[0] - before[0]) as u8,
                (after[1] - before[1]) as u8,
            ]),
        ];
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(
        *answers.lock().unwrap(),
        [
            Err(vec![code::NOT_PERMITTED]),
            Err(vec![host_spec_io::codes::NO_FIXTURE]),
            Err(vec![0, 0]),
        ],
        "no lookup and no socket"
    );
    let unused = io.lock().unwrap().network.unused();
    assert!(
        unused
            .iter()
            .any(|(host, port, served, _)| host == "127.0.0.1" && *port == DENIED && *served == 0)
    );
}

/// A connection opened in one job and answered to the page is sent to the
/// next job, which carries on mid-conversation from the same fixture: the
/// second line was already delivered, a paced reply waits its time, and
/// the server's end is a clean close.
#[test]
fn a_simulated_connection_moves_between_jobs() {
    let _serial = serial();
    let io = simulation(
        "connection\nsend text \"HELLO\\r\\n\"\nrecv text \"one\\r\\ntwo\\r\\n\"\n\
         send text \"MORE\\r\\n\"\nwait 150\nrecv text \"three\\r\\n\"\nend clean",
    );
    let jobs = Jobs::new(1);
    let page = Arc::new(Mutex::new(None));
    let answered = Arc::clone(&page);
    let first = jobs.run_simulated(JobRun::new(), &io, move || {
        // The name as the spec wrote it and as the app writes it meet in
        // the policy's canonical form.
        let token = connect(false, "sim.test", SIMULATED, Some(5_000)).expect("connected");
        let boxed = roc_tcp_box(token);
        // SAFETY: a box's payload is the token.
        assert_eq!(unsafe { boxed.cast::<u64>().read() }, token);
        assert_eq!(write(token, b"HELLO\r\n"), ok(&[]));
        assert_eq!(read_line(token), ok(b"one"));
        *answered.lock().unwrap() = Some(handoff::answer(token));
        assert_eq!(read(token, 1), [code::DEAD]);
    });
    assert_eq!(finished(&first), JobOutcome::Ok);
    let page = page.lock().unwrap().expect("the page's handle");
    let (request, run, token) = handoff::carry(page);
    let log = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&log);
    let second = jobs.run_simulated(run, &io, move || {
        let mut log = vec![
            read_line(token) == ok(b"two"),
            write(token, b"MORE\r\n") == ok(&[]),
        ];
        let began = Instant::now();
        log.push(read_line(token) == ok(b"three"));
        log.push(began.elapsed() >= Duration::from_millis(100));
        log.push(read(token, 8) == [code::CLOSED]);
        *seen.lock().unwrap() = log;
    });
    assert_eq!(finished(&second), JobOutcome::Ok);
    assert_eq!(*log.lock().unwrap(), vec![true; 5]);
    drop(request);
    wait_for_no_connections();
    let unused = io.lock().unwrap().network.unused();
    assert!(
        unused.iter().all(|(host, _, _, _)| host != "sim.test"),
        "{unused:?}"
    );
}

/// A client frame that differs from the transcript answers 162 and fails
/// the spec, naming the fixture, the connection and the byte offset.
#[test]
fn a_differing_client_frame_fails_the_spec() {
    let _serial = serial();
    let _failures = crate::spec::io::FAILURE_TESTS
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    let io = simulation("connection\nsend text \"HELLO\"\nrecv text \"ok\"");
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&answers);
    let jobs = Jobs::new(1);
    let handle = jobs.run_simulated(JobRun::new(), &io, move || {
        let token = connect(false, "sim.test", SIMULATED, Some(5_000)).expect("connected");
        let mut found = vec![write(token, b"HEL"), write(token, b"P")];
        // The connection is dead after a mismatch, as after a reset.
        found.push(read(token, 8));
        *seen.lock().unwrap() = found;
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(
        *answers.lock().unwrap(),
        [
            ok(&[]),
            vec![host_spec_io::codes::MISMATCH],
            vec![code::RESET]
        ]
    );
    let failure = crate::spec::io::check_failure().unwrap_err();
    assert!(
        failure.starts_with("sim.tcp: connection 1, byte 3 (line 3): expected"),
        "{failure}"
    );
    wait_for_no_connections();
}

/// A fixture declares each handshake's outcome: `connect_tls!` answers
/// it, and `start_tls!` upgrades at a `starttls` line, or fails there and
/// closes. A silent connect times out on the connect budget, and a reply
/// that never comes on the read timeout.
#[test]
fn simulated_handshakes_and_timeouts_follow_the_fixture() {
    let _serial = serial();
    let io = simulation(
        "connection\ntls expired\n\
         connection\nsend text \"STARTTLS\\r\\n\"\nrecv text \"220 go\\r\\n\"\nstarttls ok\n\
         send text \"secret\"\nrecv text \"ok\"\nend clean\n\
         connection\nstarttls name-mismatch\n\
         connection\nconnect timed-out\n\
         connection\ntls ok\nsend text \"Q\"",
    );
    let answers = Arc::new(Mutex::new(Vec::new()));
    let seen = Arc::clone(&answers);
    let jobs = Jobs::new(1);
    let handle = jobs.run_simulated(JobRun::new(), &io, move || {
        let mut found = vec![connect(true, "sim.test", SIMULATED, None).err()];
        let token = connect(false, "sim.test", SIMULATED, None).expect("connected");
        found.extend([
            Some(write(token, b"STARTTLS\r\n")),
            Some(read_line(token)),
            Some(bytes_of(roc_tcp_start_tls(token))),
            // Upgraded: a second upgrade is refused by the real guard.
            Some(bytes_of(roc_tcp_start_tls(token))),
            Some(write(token, b"secret")),
            Some(read(token, 8)),
            // A TLS peer that sent close_notify ended cleanly.
            Some(read(token, 8)),
        ]);
        let failing = connect(false, "sim.test", SIMULATED, None).expect("connected");
        found.push(Some(bytes_of(roc_tcp_start_tls(failing))));
        found.push(Some(write(failing, b"x")));
        CONNECT_MS.store(200, std::sync::atomic::Ordering::Relaxed);
        let began = Instant::now();
        found.push(connect(false, "sim.test", SIMULATED, None).err());
        CONNECT_MS.store(5_000, std::sync::atomic::Ordering::Relaxed);
        found.push(Some(vec![u8::from(
            began.elapsed() >= Duration::from_millis(150),
        )]));
        let quiet = connect(true, "sim.test", SIMULATED, Some(100)).expect("connected");
        found.push(Some(write(quiet, b"Q")));
        found.push(Some(read(quiet, 8)));
        *seen.lock().unwrap() = found;
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(
        *answers.lock().unwrap(),
        [
            Some(vec![code::EXPIRED]),
            Some(ok(&[])),
            Some(ok(b"220 go")),
            Some(ok(&[])),
            Some(vec![code::ALREADY_TLS]),
            Some(ok(&[])),
            Some(ok(b"ok")),
            Some(vec![code::CLOSED]),
            Some(vec![code::NAME_MISMATCH]),
            Some(vec![code::CLOSED]),
            Some(vec![code::CONNECT_TIMED_OUT]),
            Some(vec![1]),
            Some(ok(&[])),
            Some(vec![code::TIMED_OUT]),
        ]
    );
    wait_for_no_connections();
}

/// The conversation the recorder test records and then replays.
fn echo_conversation(drawn: &[u8]) -> Vec<Vec<u8>> {
    let token = connect(false, "127.0.0.1", RECORDED, Some(5_000)).expect("connected");
    vec![
        write(token, b"hello\n"),
        read_line(token),
        write(token, drawn),
        write(token, b"\n"),
        read_line(token),
        bytes_of(roc_tcp_close(token)),
    ]
}

/// `record-fixtures`: an endpoint the spec names is connected to for real,
/// and what crossed it is written as a TCP fixture that replays the same
/// conversation; the job's draws are written as `job-inputs` that replay
/// byte for byte. The recorder refuses a host that is not loopback unless
/// the person recording named it.
#[test]
fn the_recorder_writes_a_real_connection_that_replays() {
    let _serial = serial();
    let refuse = |path: &str| Err(format!("a recording reads no fixture, not {path}"));
    let mut io = crate::spec::io::SpecIo::new(true);
    let refused = io
        .setup(
            "setup-tcp-fixture",
            &["example.com", "443", "remote.tcp"],
            refuse,
        )
        .unwrap_err();
    assert!(
        refused.starts_with("remote.tcp: the recorder records only loopback"),
        "{refused}"
    );
    io.allow_recording(vec!["example.com".into()]);
    assert!(
        io.setup(
            "setup-tcp-fixture",
            &["example.com", "443", "remote.tcp"],
            refuse,
        )
        .unwrap()
    );
    let port = RECORDED.to_string();
    assert!(
        io.setup(
            "setup-tcp-fixture",
            &["127.0.0.1", &port, "fixtures/echo.tcp"],
            refuse,
        )
        .unwrap()
    );
    assert!(
        io.setup("setup-job-inputs", &["fixtures/echo.inputs"], refuse)
            .unwrap()
    );
    let io = Arc::new(Mutex::new(io));
    let server = echo(RECORDED, 1);
    // The job's draws are keyed by its request's ordinal.
    let job = || {
        let mut run = JobRun::new();
        run.ordinal = 1;
        run
    };
    let recorded = Arc::new(Mutex::new(None));
    let seen = Arc::clone(&recorded);
    let jobs = Jobs::new(1);
    let handle = jobs.run_simulated(job(), &io, move || {
        let drawn = bytes_of(super::super::job_input::roc_job_random_bytes(8));
        // Text, so the echo server's lines carry it.
        let drawn: Vec<u8> = drawn[1..].iter().map(|b| b'a' + b % 26).collect();
        let found = echo_conversation(&drawn);
        *seen.lock().unwrap() = Some((drawn, found));
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    server.join().unwrap();
    let (drawn, live) = recorded.lock().unwrap().take().expect("answers");
    assert_eq!(live[1], ok(b"hello"));

    let out = std::env::temp_dir().join(format!("roc-tcp-recorded-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&out);
    let (mut written, unused) = io.lock().unwrap().write_recordings(&out).unwrap();
    written.sort();
    assert_eq!(written, ["fixtures/echo.inputs", "fixtures/echo.tcp"]);
    assert_eq!(unused, ["remote.tcp"]);
    let transcript = std::fs::read_to_string(out.join("fixtures/echo.tcp")).unwrap();
    assert!(
        transcript.contains("connection\nsend text \"hello\\n\"\nrecv text \"hello\\n"),
        "{transcript}"
    );
    let inputs = std::fs::read_to_string(out.join("fixtures/echo.inputs")).unwrap();
    let _ = std::fs::remove_dir_all(&out);

    // The replay: the recorded fixtures, simulated, and the same answers.
    let mut replay = crate::spec::io::SpecIo::default();
    let files = |path: &str| match path {
        "fixtures/echo.tcp" => Ok(transcript.clone()),
        "fixtures/echo.inputs" => Ok(inputs.clone()),
        _ => Err(format!("no {path}")),
    };
    replay
        .setup(
            "setup-tcp-fixture",
            &["127.0.0.1", &port, "fixtures/echo.tcp"],
            files,
        )
        .unwrap();
    replay
        .setup("setup-job-inputs", &["fixtures/echo.inputs"], files)
        .unwrap();
    let recorded_draw: Vec<u8> = replay
        .inputs
        .for_job(1)
        .random(8)
        .unwrap()
        .iter()
        .map(|b| b'a' + b % 26)
        .collect();
    assert_eq!(recorded_draw, drawn, "{inputs}");
    let replay = Arc::new(Mutex::new(replay));
    let replayed = Arc::new(Mutex::new(None));
    let seen = Arc::clone(&replayed);
    let handle = jobs.run_simulated(job(), &replay, move || {
        *seen.lock().unwrap() = Some(echo_conversation(&recorded_draw));
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert_eq!(replayed.lock().unwrap().as_ref(), Some(&live));
    assert!(replay.lock().unwrap().network.unused().is_empty());
    wait_for_no_connections();
}

/// At `PER_OWNER_CAP` with a dropped connection box waiting to be published,
/// `connect!` publishes drops and waits via `waits::wait_for_slot` (H7).
#[test]
fn connect_publishes_drops_and_waits_for_reaper_at_per_owner_cap() {
    let _serial = serial();
    grant_loopback(SIMULATED);
    let mut fixture = String::from("roc-spec-io 1 tcp\n");
    for _ in 0..=conn::PER_OWNER_CAP {
        fixture.push_str("connection\n");
    }
    let mut io = crate::spec::io::SpecIo::default();
    io.setup(
        "setup-tcp-fixture",
        &["127.0.0.1", &SIMULATED.to_string(), "cap.tcp"],
        |_| Ok(fixture.clone()),
    )
    .unwrap();
    let io = Arc::new(Mutex::new(io));
    let ok = Arc::new(AtomicBool::new(false));
    let flag = Arc::clone(&ok);
    let jobs = Jobs::new(1);
    let handle = jobs.run_simulated(JobRun::new(), &io, move || {
        let mut boxes = Vec::with_capacity(conn::PER_OWNER_CAP as usize);
        for _ in 0..conn::PER_OWNER_CAP {
            let token = connect(false, "127.0.0.1", SIMULATED, None).expect("connected");
            boxes.push(roc_tcp_box(token));
        }
        // Mark one box dropped (as `roc_dealloc` does): unpublished until the next connect.
        let dropped = boxes.pop().unwrap();
        // SAFETY: `dropped` is a live `Box(U64)` slot from `roc_tcp_box`.
        let dropped_token = host_handles::token::Token(unsafe { *dropped.cast::<u64>() });
        super::super::handles::heap()
            .drop_box(dropped_token.kind(), dropped_token.index())
            .expect("mark box dropped");
        // Opening one more must publish the drop and wait for the reaper (H7).
        let replacement = connect(false, "127.0.0.1", SIMULATED, None);
        flag.store(replacement.is_ok(), Ordering::Release);
    });
    assert_eq!(finished(&handle), JobOutcome::Ok);
    assert!(ok.load(Ordering::Acquire));
    wait_for_no_connections();
}
