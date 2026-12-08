//! A connection: kind 24 in H's heap.
//!
//! The slot owns a [`Conn`]: the socket, the two overlapped operations
//! (receive; send, which also carries `ConnectEx`), the name lookup, the
//! TLS session and the `host-net` connection state, all on the host heap.
//! The job holds only the handle's token. Each step resolves the token,
//! does its work under the connection's lock without waiting, and lets
//! every owned value go before it parks (Rule R2): a stopped job's fiber is
//! deleted with no destructor run, so nothing it owns may be on its stack.
//! What a wait needs afterwards it finds again through the token.
//!
//! Every wait parks through W's primitive ([`await_on`]): the operation's
//! [`OpCell`] fires the job's registration when its packet is dequeued;
//! a deadline on the reactor's heap fires it at the timeout, and the job
//! then cancels the operation and parks again until the cancelled
//! completion arrives, so its memory is never reused or freed early.
//!
//! Destroying a connection (the reaper, once the handle's last reference
//! is gone or its owner ended) cancels what is in flight and closes: an
//! established TLS session sends `close_notify` without waiting, then the
//! socket closes gracefully so that record goes out; otherwise it closes
//! abortively. The operations' memory lives on until their packets come.
//!
//! In a spec that simulates TCP, the slot holds a
//! `host_spec_io::net::SimConnection` instead of a socket
//! ([`super::simulated`]): the same kind, so it moves and is destroyed like
//! a real one. Under `record-fixtures` a real connection carries a
//! [`ConnLog`], which each step fills with the plaintext and the ends it
//! saw.

use super::super::handles;
use super::super::preempt;
use super::super::reactor::{self, OpCell, Waiter};
use super::super::workers;
use super::lookup::Lookup;
use super::socket::{Code, Op, Socket};
use crate::net::tls::{self, SendError, StartTlsError, TlsClient, TlsEvent, TrustAnchors};
use crate::spec::io::ConnLog;
use host_handles::slot::{Destroy, KindSpec, Sharing};
use host_handles::table::{KindTable, Refused};
use host_handles::token::{Kind, Token};
use host_net::budget::{ConnectBudget, IoTimeout, Phase};
use host_net::conn::{CloseStep, Connection, PeerSignal, StartTlsRefusal, Transport};
use host_net::io::{
    EndKind, Inbound, IoFailure, LineStep, Outbound, READ_LIMIT, ReadStep, WriteStep,
};
use host_net::tls::TlsFailure;
use host_reactor::wait::{AttemptKey, WaitToken, WakeCause};
use host_spec_io::net::SimConnection;
use std::collections::VecDeque;
use std::net::SocketAddr;
use std::sync::{Arc, Condvar, LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};
use windows_sys::Win32::Networking::WinSock::{
    WSAECONNABORTED, WSAECONNREFUSED, WSAECONNRESET, WSAEHOSTUNREACH, WSAENETUNREACH, WSAETIMEDOUT,
    WSAHOST_NOT_FOUND, WSANO_DATA,
};

/// The connection kind (N's range, 24–39).
pub(crate) const KIND: Kind = Kind(24);
/// Live plus retired connections, process-wide.
pub(crate) const GLOBAL_CAP: u32 = 16_384;
/// Live plus retired connections of one attempt or request.
pub(crate) const PER_OWNER_CAP: u32 = 256;
/// The most ciphertext or bytes taken from the socket at once.
const TAKE: usize = 64 * 1024;
/// `SEC_E_INCOMPLETE_MESSAGE`: the peer ended the stream mid-handshake.
const ENDED_MID_HANDSHAKE: u32 = 0x8009_0318;
/// `E_INVALIDARG`.
pub(super) const E_INVALIDARG: u32 = 0x8007_0057;

/// Why an effect on a connection failed, before it is encoded for Roc.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Failure {
    /// The handle is dead: sent away, retired, or not the job's.
    Dead,
    NotPermitted,
    WrongContext,
    NameNotFound,
    Refused,
    Unreachable,
    ConnectTimedOut,
    TooManyConnections(u64),
    ConnectUnavailable(u32),
    Io(IoFailure),
    Tls(TlsFailure),
    UnreadPlaintext(u64),
    AlreadyTls,
    /// A spec's simulation answered this code (160–175).
    Sim(u8),
}

static EPOCH: LazyLock<Instant> = LazyLock::new(Instant::now);

/// Monotonic milliseconds, for `host-net`'s budgets.
pub(crate) fn now_ms() -> u64 {
    EPOCH.elapsed().as_millis() as u64
}

fn instant(ms: u64) -> Instant {
    *EPOCH + Duration::from_millis(ms)
}

/// A pending certificate verdict, from the validation pool.
#[derive(Default)]
pub(crate) struct Verdict {
    cell: OpCell,
    result: Mutex<Option<Result<(), TlsFailure>>>,
}

impl Verdict {
    fn set(&self, verdict: Result<(), TlsFailure>) {
        *self.result.lock().unwrap_or_else(PoisonError::into_inner) = Some(verdict);
        self.cell.complete(Ok(0));
    }

    fn take(&self) -> Option<Result<(), TlsFailure>> {
        self.result
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take()
    }
}

/// Maximum concurrent threads dedicated to certificate chain validation so
/// repeated short-timeout connects cannot exhaust threads or virtual memory.
const VALIDATION_MAX_THREADS: usize = 16;
/// Stack size for validation threads (native CryptoAPI only, no Roc recursion).
const VALIDATION_STACK_BYTES: usize = 1 << 20;
/// How long an idle validation thread waits before exiting.
const VALIDATION_IDLE: Duration = Duration::from_secs(5);
/// Maximum queued validation tasks waiting for a busy validation thread.
const VALIDATION_MAX_QUEUED: usize = 256;

type ValidationTask = Box<dyn FnOnce() + Send>;

#[derive(Default)]
struct ValidationPoolState {
    tasks: VecDeque<ValidationTask>,
    idle: usize,
    threads: usize,
    closed: bool,
}

struct ValidationPoolShared {
    state: Mutex<ValidationPoolState>,
    ready: Condvar,
}

impl ValidationPoolShared {
    fn lock(&self) -> MutexGuard<'_, ValidationPoolState> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

struct ValidationPool {
    shared: Arc<ValidationPoolShared>,
    max_threads: usize,
    max_queued: usize,
}

impl ValidationPool {
    fn new(max_threads: usize, max_queued: usize) -> Self {
        ValidationPool {
            shared: Arc::new(ValidationPoolShared {
                state: Mutex::new(ValidationPoolState::default()),
                ready: Condvar::new(),
            }),
            max_threads,
            max_queued,
        }
    }

    fn run(&self, task: impl FnOnce() + Send + 'static) -> Result<(), ()> {
        let mut state = self.shared.lock();
        if state.closed {
            return Err(());
        }
        if state.idle > state.tasks.len() {
            state.tasks.push_back(Box::new(task));
            drop(state);
            self.shared.ready.notify_one();
            return Ok(());
        }
        if state.threads < self.max_threads {
            state.threads += 1;
            drop(state);
            let shared = Arc::clone(&self.shared);
            let spawned = std::thread::Builder::new()
                .name("roc-tls-validate".into())
                .stack_size(VALIDATION_STACK_BYTES)
                .spawn(move || {
                    struct Alive<'a>(&'a ValidationPoolShared);
                    impl Drop for Alive<'_> {
                        fn drop(&mut self) {
                            self.0.lock().threads -= 1;
                        }
                    }
                    let _alive = Alive(&shared);
                    task();
                    let mut state = shared.lock();
                    loop {
                        if let Some(next) = state.tasks.pop_front() {
                            drop(state);
                            next();
                            state = shared.lock();
                            continue;
                        }
                        if state.closed {
                            return;
                        }
                        state.idle += 1;
                        let (next, waited) = shared
                            .ready
                            .wait_timeout(state, VALIDATION_IDLE)
                            .unwrap_or_else(PoisonError::into_inner);
                        state = next;
                        state.idle -= 1;
                        if waited.timed_out() && state.tasks.is_empty() {
                            return;
                        }
                    }
                });
            if spawned.is_err() {
                self.shared.lock().threads -= 1;
                return Err(());
            }
            return Ok(());
        }
        if state.tasks.len() >= self.max_queued {
            return Err(());
        }
        state.tasks.push_back(Box::new(task));
        drop(state);
        self.shared.ready.notify_one();
        Ok(())
    }

    #[cfg(test)]
    fn threads(&self) -> usize {
        self.shared.lock().threads
    }
}

impl Drop for ValidationPool {
    fn drop(&mut self) {
        self.shared.lock().closed = true;
        self.shared.ready.notify_all();
    }
}

/// The bounded pool of threads certificate validation runs on: building a chain
/// may fetch from the network for seconds, so it never runs on a worker thread,
/// and concurrency is bounded so repeated short-timeout connects cannot spawn
/// unbounded threads.
fn validation_pool() -> &'static ValidationPool {
    static POOL: LazyLock<ValidationPool> =
        LazyLock::new(|| ValidationPool::new(VALIDATION_MAX_THREADS, VALIDATION_MAX_QUEUED));
    &POOL
}

/// A test may hold validation until it says so, to stand for a chain build
/// stalled on the network.
#[cfg(test)]
pub(crate) mod stall {
    use std::sync::{Condvar, Mutex};

    static STALLED: Mutex<bool> = Mutex::new(false);
    static RELEASED: Condvar = Condvar::new();
    pub(crate) static ENTERED: std::sync::atomic::AtomicUsize =
        std::sync::atomic::AtomicUsize::new(0);

    pub(crate) fn hold() {
        *STALLED.lock().unwrap() = true;
    }

    pub(crate) fn release() {
        *STALLED.lock().unwrap() = false;
        RELEASED.notify_all();
    }

    pub(super) fn wait() {
        ENTERED.fetch_add(1, std::sync::atomic::Ordering::AcqRel);
        let mut stalled = STALLED.lock().unwrap();
        while *stalled {
            stalled = RELEASED.wait(stalled).unwrap();
        }
    }
}

/// What a connection's slot owns.
pub(crate) struct Conn {
    recv: Arc<Op>,
    send: Arc<Op>,
    state: Mutex<State>,
}

pub(super) struct State {
    socket: Option<Socket>,
    conn: Connection,
    tls: Option<TlsClient>,
    /// The name the app connected to, in the policy's canonical form:
    /// what TLS checks the certificate against.
    host: String,
    roots: Option<Arc<TrustAnchors>>,
    io_timeout: IoTimeout,
    lookup: Option<Arc<Lookup>>,
    verdict: Option<Arc<Verdict>>,
    /// The addresses a connect tries, in order.
    addresses: Vec<SocketAddr>,
    /// Plaintext a handshake decrypted before any read asked for it.
    early: Vec<u8>,
    /// Peer `close_notify` arrived alongside `early` plaintext and must be
    /// delivered to `conn` once `early` is drained into `Inbound`.
    early_close_notify: bool,
    /// Whether Roc holds the handle's box.
    boxed: bool,
    /// A read's bytes while the job reserves memory for its answer.
    answer: Vec<u8>,
    /// In a spec that simulates TCP: the scripted connection that stands
    /// in for the socket.
    pub(super) sim: Option<Box<SimConnection>>,
    /// Under `record-fixtures`: where what crosses this real connection is
    /// written.
    record: Option<Arc<Mutex<ConnLog>>>,
}

impl State {
    /// Note what the connection saw, when the recorder records it.
    fn log(&self, f: impl FnOnce(&mut ConnLog)) {
        if let Some(record) = &self.record {
            f(&mut record.lock().unwrap_or_else(PoisonError::into_inner));
        }
    }
}

impl Conn {
    pub(super) fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Cancel what is in flight and close (see the module notes). Never
    /// blocks; safe to call twice.
    fn close(&self) {
        let mut state = self.lock();
        if let Some(sim) = state.sim.as_mut() {
            sim.close(super::simulated::now());
            return;
        }
        if let Some(lookup) = state.lookup.take() {
            lookup.cancel();
        }
        state.verdict = None;
        let Some(socket) = state.socket.take() else {
            return;
        };
        socket.cancel_all();
        if let CloseStep::SendCloseNotify { .. } = state.conn.begin_close(now_ms()) {
            let mut sent = false;
            if let Some(tls) = state.tls.as_mut()
                && tls.close_notify().is_ok()
            {
                let record = tls.take_outgoing();
                sent = !record.is_empty() && socket.send_now(&record) == record.len();
            }
            state.conn.on_close_notify_sent();
            if sent {
                socket.close_gracefully();
                return;
            }
        }
        drop(socket);
    }
}

/// A connection's slot.
pub(crate) struct ConnRes(Arc<Conn>);

impl Destroy for ConnRes {
    /// On the reaper: close. The operations' memory outlives this until
    /// their cancelled packets arrive.
    fn destroy(self: Box<Self>) {
        self.0.close();
    }
}

/// The connection kind's slots in the handle heap.
pub(crate) static TABLE: LazyLock<Arc<KindTable<ConnRes>>> = LazyLock::new(|| {
    let table = Arc::new(KindTable::new(
        KindSpec {
            kind: KIND,
            global_cap: GLOBAL_CAP,
            per_owner_cap: PER_OWNER_CAP,
            sharing: Sharing::Exclusive,
            resource_byte_cap: 0,
        },
        handles::memory(),
    ));
    handles::heap().register(table.clone());
    table
});

/// The connection behind `token`, if the active job may use it.
pub(super) fn get(token: u64) -> Result<Arc<Conn>, Failure> {
    TABLE
        .with(
            Token(token),
            &|owner| workers::job_may_use(token, owner),
            |res| Arc::clone(&res.0),
        )
        .map_err(|_| Failure::Dead)
}

/// What a connect is asked to do, decoded and admitted.
pub(crate) struct Opening {
    pub(crate) tls: bool,
    /// The name as the policy admitted it, in its canonical form.
    pub(crate) host: host_policy::tcp::Host,
    pub(crate) port: u16,
    pub(crate) connect_timeout_ms: u32,
    pub(crate) io_timeout: IoTimeout,
    pub(crate) roots: Option<Arc<TrustAnchors>>,
    /// Under `record-fixtures`, the log this real connection fills.
    pub(crate) record: Option<Arc<Mutex<ConnLog>>>,
}

/// Why minting a connection slot did not succeed immediately.
pub(crate) enum MintError {
    /// Genuinely at the cap; `limit` is the cap that refused.
    Full(u32),
    /// Retired slots on their way to the reaper will make room (H7); drop any
    /// owned host state and wait for a slot before retrying.
    Pending(host_handles::slot::Owner),
}

/// Take a slot for a new connection, owned by the job's attempt: a real
/// one, or in a spec, `sim`. Publishes pending drops first (H7).
pub(crate) fn mint(opening: &Opening, sim: Option<Box<SimConnection>>) -> Result<Token, MintError> {
    let transport = if opening.tls {
        Transport::Tls
    } else {
        Transport::Plain
    };
    let conn = Arc::new(Conn {
        recv: Op::new(),
        send: Op::new(),
        state: Mutex::new(State {
            socket: None,
            conn: Connection::new(transport, Inbound::new(READ_LIMIT)),
            tls: None,
            host: opening.host.text(),
            roots: opening.roots.clone(),
            io_timeout: opening.io_timeout,
            lookup: None,
            verdict: None,
            addresses: Vec::new(),
            early: Vec::new(),
            early_close_notify: false,
            boxed: false,
            answer: Vec::new(),
            sim,
            record: opening.record.clone(),
        }),
    });
    workers::with_job_run(|run| {
        run.publish();
        let owner = run.owner();
        match TABLE.mint(owner, ConnRes(conn)) {
            Ok(token) => {
                #[cfg(test)]
                super::tests::touched(super::tests::Touch::Slot);
                run.minted(token);
                Ok(token)
            }
            Err(Refused::AtCap { pending: true, .. }) => Err(MintError::Pending(owner)),
            Err(Refused::AtCap {
                pending: false,
                limit,
                ..
            }) => Err(MintError::Full(limit)),
        }
    })
}

/// Publish pending drops and check whether a slot is immediately available.
/// If full, returns `Err(MintError::Pending(owner))` when retired slots will
/// free room (H7), or `Err(MintError::Full(limit))` when genuinely full.
pub(crate) fn check_slot_room() -> Result<(), MintError> {
    let dummy = Arc::new(Conn {
        recv: Op::new(),
        send: Op::new(),
        state: Mutex::new(State {
            socket: None,
            conn: Connection::new(Transport::Plain, Inbound::new(READ_LIMIT)),
            tls: None,
            host: String::new(),
            roots: None,
            io_timeout: IoTimeout::Unlimited,
            lookup: None,
            verdict: None,
            addresses: Vec::new(),
            early: Vec::new(),
            early_close_notify: false,
            boxed: false,
            answer: Vec::new(),
            sim: None,
            record: None,
        }),
    });
    workers::with_job_run(|run| {
        run.publish();
        let owner = run.owner();
        if TABLE.has_room(owner, 1) {
            return Ok(());
        }
        // Probe `TABLE.mint` only when already at cap so we get the exact
        // `pending` flag and `limit` without taking a slot if full.
        match TABLE.mint(owner, ConnRes(dummy)) {
            Ok(token) => {
                // Room freed concurrently between `has_room` and `mint`: retire
                // the probe slot immediately so no slot is wasted.
                handles::heap().retire_owned(token.slot_ref(), owner);
                Ok(())
            }
            Err(Refused::AtCap { pending: true, .. }) => Err(MintError::Pending(owner)),
            Err(Refused::AtCap {
                pending: false,
                limit,
                ..
            }) => Err(MintError::Full(limit)),
        }
    })
}

/// The connection's `io_timeout`.
pub(super) fn io_timeout(token: u64) -> Result<IoTimeout, Failure> {
    Ok(get(token)?.lock().io_timeout)
}

/// Whether `token` names a simulated connection the job may use.
fn simulated(token: u64) -> Result<bool, Failure> {
    Ok(get(token)?.lock().sim.is_some())
}

/// Note a failed connect in the recorder's log.
pub(crate) fn log_failure(token: u64, failure: Failure) {
    use host_spec_io::fixture::ConnectOutcome;
    let Ok(conn) = get(token) else {
        return;
    };
    let state = conn.lock();
    state.log(|log| match failure {
        Failure::Refused => log.connect_failed(ConnectOutcome::Refused),
        Failure::Unreachable => log.connect_failed(ConnectOutcome::Unreachable),
        Failure::NameNotFound => log.connect_failed(ConnectOutcome::NameNotFound),
        Failure::ConnectTimedOut => log.connect_failed(ConnectOutcome::TimedOut),
        Failure::ConnectUnavailable(code) => log.connect_failed(ConnectOutcome::Unavailable(code)),
        Failure::Tls(tls) => log.handshake_failed(super::simulated::outcome_of(tls)),
        _ => {}
    });
}

/// Give up a slot a failed connect took, closing what it opened.
pub(crate) fn abandon(token: Token) {
    if let Ok(conn) = get(token.0) {
        conn.close();
    }
    workers::retire_for_job(token);
}

/// Roc takes the box of a connection the attempt just opened. False if it
/// already holds it, or the token is not such a connection.
pub(crate) fn take_box(token: u64) -> bool {
    let Ok(conn) = TABLE.with(Token(token), &workers::job_owns, |res| Arc::clone(&res.0)) else {
        return false;
    };
    let mut state = conn.lock();
    !std::mem::replace(&mut state.boxed, true)
}

/// Keep a read's bytes in the connection while the job reserves memory
/// for its answer, so nothing owned is on the job's stack meanwhile.
pub(crate) fn stash(token: u64, bytes: Vec<u8>) {
    if let Ok(conn) = get(token) {
        conn.lock().answer = bytes;
    }
}

/// Take back what [`stash`] kept.
pub(crate) fn unstash(token: u64) -> Vec<u8> {
    get(token).map_or_else(
        |_| Vec::new(),
        |conn| std::mem::take(&mut conn.lock().answer),
    )
}

/// Which wait a job parks on.
#[derive(Clone, Copy)]
enum Which {
    Recv,
    Send,
    Lookup,
    Verdict,
}

enum Waited {
    Done,
    TimedOut,
}

/// Hand `waiter` to the cell `which` names, or give it back if there is
/// nothing to wait on.
fn attach(token: u64, which: Which, waiter: Waiter) -> Result<(), Waiter> {
    let Ok(conn) = get(token) else {
        return Err(waiter);
    };
    let state = conn.lock();
    match which {
        Which::Recv => conn.recv.cell.wait_with(waiter),
        Which::Send => conn.send.cell.wait_with(waiter),
        Which::Lookup => match &state.lookup {
            Some(lookup) => lookup.cell.wait_with(waiter),
            None => return Err(waiter),
        },
        Which::Verdict => match &state.verdict {
            Some(verdict) => verdict.cell.wait_with(waiter),
            None => return Err(waiter),
        },
    }
    Ok(())
}

/// Whether the wait `which` names is over.
fn is_done(token: u64, which: Which) -> bool {
    let Ok(conn) = get(token) else {
        return true;
    };
    let state = conn.lock();
    match which {
        Which::Recv => conn.recv.cell.done().is_some(),
        Which::Send => conn.send.cell.done().is_some(),
        Which::Lookup => state
            .lookup
            .as_ref()
            .is_none_or(|l| l.cell.done().is_some()),
        Which::Verdict => state
            .verdict
            .as_ref()
            .is_none_or(|v| v.cell.done().is_some()),
    }
}

/// Ask the operation `which` names to end now.
fn cancel(token: u64, which: Which) {
    let Ok(conn) = get(token) else {
        return;
    };
    let state = conn.lock();
    match which {
        Which::Recv => {
            if let Some(socket) = &state.socket {
                socket.cancel(&conn.recv);
            }
        }
        Which::Send => {
            if let Some(socket) = &state.socket {
                socket.cancel(&conn.send);
            }
        }
        Which::Lookup => {
            if let Some(lookup) = &state.lookup {
                lookup.cancel();
            }
        }
        Which::Verdict => {}
    }
}

/// Park once on `which`, until it is done or `deadline` (monotonic ms).
fn park(token: u64, which: Which, deadline: Option<u64>) -> Result<WakeCause, Failure> {
    let registration = preempt::wait_register().map_err(|_| Failure::WrongContext)?;
    let seq = registration.seq;
    let wait = WaitToken {
        attempt: AttemptKey(registration.attempt_key),
        seq,
    };
    if let Some(ms) = deadline {
        reactor::reactor().add_deadline(
            wait,
            reactor::deadline_at(instant(ms)),
            registration.job_id,
            Arc::clone(&registration.latch),
            Arc::clone(&registration.sink),
        );
    }
    if let Err(waiter) = attach(token, which, Waiter::of(registration)) {
        // Nothing to wait on: the park returns at once.
        waiter.fire(WakeCause::Ready);
    }
    // Every owned value has moved into the cell or the reactor (Rule R2).
    let cause = preempt::wait_park(seq);
    if deadline.is_some() {
        reactor::cancel(wait);
    }
    Ok(cause)
}

/// Wait for `which`, up to `deadline`. At the deadline the operation is
/// cancelled and the job waits on for its completion (a verdict, which
/// owns nothing of the connection's, is simply left), so the operation's
/// memory is never handed back while the kernel may still write it.
fn await_on(token: u64, which: Which, deadline: Option<u64>) -> Result<Waited, Failure> {
    let cause = park(token, which, deadline)?;
    if cause == WakeCause::Ready || is_done(token, which) {
        return Ok(Waited::Done);
    }
    if matches!(which, Which::Verdict) {
        return Ok(Waited::TimedOut);
    }
    cancel(token, which);
    while !is_done(token, which) {
        park(token, which, None)?;
    }
    Ok(Waited::TimedOut)
}

/// How long the waits of a step may take.
#[derive(Clone, Copy)]
enum Limit {
    /// A connect's whole budget, for this phase.
    Connect(ConnectBudget, Phase),
    /// The connection's `io_timeout`, for each wait.
    Io(IoTimeout),
    /// A fixed monotonic-ms deadline computed once at the start of an I/O op.
    Deadline(Option<u64>),
}

impl Limit {
    fn deadline(self) -> Result<Option<u64>, Failure> {
        let now = now_ms();
        match self {
            Limit::Connect(budget, phase) => budget
                .phase_deadline(now, phase)
                .map(Some)
                .map_err(|_| Failure::ConnectTimedOut),
            Limit::Io(timeout) => Ok(timeout.deadline(now)),
            Limit::Deadline(deadline) => Ok(deadline),
        }
    }

    fn timed_out(self) -> Failure {
        match self {
            Limit::Connect(..) => Failure::ConnectTimedOut,
            Limit::Io(_) | Limit::Deadline(_) => Failure::Io(IoFailure::TimedOut),
        }
    }
}

/// Poison an active TLS session and abortively close its connection after a
/// cancelled or failed `WSASend`, so later writes cannot emit out-of-sequence
/// or truncated TLS records.
fn abort_tls_locked(state: &mut State, code: u32) {
    if let Some(tls) = state.tls.as_mut() {
        tls.abort_transport(code);
    }
    let _ = state.conn.begin_close(now_ms());
    state.conn.on_close_notify_sent();
    if let Some(socket) = state.socket.take() {
        socket.cancel_all();
        drop(socket);
    }
}

fn abort_tls_if_active(token: u64, code: u32) {
    if let Ok(conn) = get(token) {
        let mut state = conn.lock();
        if state.tls.is_some() {
            abort_tls_locked(&mut state, code);
        }
    }
}

fn is_reset(code: Code) -> bool {
    code == WSAECONNRESET as Code || code == WSAECONNABORTED as Code
}

fn connect_failure(code: Code) -> Failure {
    match code as i32 {
        WSAECONNREFUSED => Failure::Refused,
        WSAENETUNREACH | WSAEHOSTUNREACH => Failure::Unreachable,
        WSAETIMEDOUT => Failure::ConnectTimedOut,
        _ => Failure::ConnectUnavailable(code),
    }
}

fn io_failure(code: Code) -> Failure {
    if is_reset(code) {
        Failure::Io(IoFailure::Reset)
    } else if code == WSAETIMEDOUT as Code {
        Failure::Io(IoFailure::TimedOut)
    } else {
        Failure::Io(IoFailure::Unavailable(code))
    }
}

/// Open the connection `token` holds: resolve, try each address in turn
/// within the connect budget, then (`connect_tls!`) run the handshake.
/// Takes only `Copy` values: it waits, and nothing owned may be on the
/// job's stack while it does (Rule R2).
pub(crate) fn connect(
    token: u64,
    tls: bool,
    port: u16,
    connect_timeout_ms: u32,
) -> Result<(), Failure> {
    let budget = ConnectBudget::start(now_ms(), connect_timeout_ms);
    resolve(token, port, budget)?;
    let count = get(token)?.lock().addresses.len();
    let mut last = Failure::Unreachable;
    let mut open = false;
    for index in 0..count {
        let phase = Phase::Attempt {
            addresses_left: count - index,
        };
        match attempt(token, index, Limit::Connect(budget, phase))? {
            Ok(()) => {
                open = true;
                break;
            }
            Err(failure) => last = failure,
        }
        if budget.remaining(now_ms()).is_err() {
            last = Failure::ConnectTimedOut;
            break;
        }
    }
    if !open {
        return Err(last);
    }
    get(token)?.lock().addresses = Vec::new();
    if tls {
        {
            let conn = get(token)?;
            let mut state = conn.lock();
            let client =
                TlsClient::connect(&state.host, state.roots.clone()).map_err(Failure::Tls)?;
            state.tls = Some(client);
        }
        handshake(token, Limit::Connect(budget, Phase::Handshake))?;
    }
    Ok(())
}

/// Fill the connection's addresses: an address as written, `localhost`
/// as loopback with no lookup, or a name through `GetAddrInfoExW`.
fn resolve(token: u64, port: u16, budget: ConnectBudget) -> Result<(), Failure> {
    use host_policy::tcp::Host;
    let looking_up = {
        let conn = get(token)?;
        let mut state = conn.lock();
        let host = Host::parse(&state.host).ok_or(Failure::NameNotFound)?;
        match host {
            Host::V4(ip) => state.addresses = vec![SocketAddr::from((ip, port))],
            Host::V6(ip) => state.addresses = vec![SocketAddr::from((ip, port))],
            Host::Name(_) if host.is_localhost() => {
                state.addresses = vec![
                    SocketAddr::from((std::net::Ipv6Addr::LOCALHOST, port)),
                    SocketAddr::from((std::net::Ipv4Addr::LOCALHOST, port)),
                ];
            }
            Host::Name(name) => state.lookup = Some(Lookup::start(&name)),
        }
        state.lookup.is_some()
    };
    if !looking_up {
        return Ok(());
    }
    let limit = Limit::Connect(budget, Phase::Resolve);
    match await_on(token, Which::Lookup, limit.deadline()?)? {
        Waited::TimedOut => {
            get(token)?.lock().lookup = None;
            Err(Failure::ConnectTimedOut)
        }
        Waited::Done => {
            let conn = get(token)?;
            let mut state = conn.lock();
            let lookup = state.lookup.take().ok_or(Failure::Dead)?;
            match lookup.addresses(port) {
                Ok(found) if !found.is_empty() => {
                    state.addresses = found;
                    Ok(())
                }
                Ok(_) | Err(WSAHOST_NOT_FOUND | WSANO_DATA) => Err(Failure::NameNotFound),
                Err(code) => Err(Failure::ConnectUnavailable(code as u32)),
            }
        }
    }
}

/// Try the `index`th address. The outer error ends the connect; the inner
/// one moves on to the next address.
fn attempt(token: u64, index: usize, limit: Limit) -> Result<Result<(), Failure>, Failure> {
    let deadline = limit.deadline()?;
    let started = {
        let conn = get(token)?;
        let mut state = conn.lock();
        let addr = state.addresses[index];
        match Socket::for_addr(&addr) {
            Err(code) => Err(code),
            Ok(socket) => {
                let started = socket.connect(&conn.send, &addr);
                state.socket = Some(socket);
                started
            }
        }
    };
    if let Err(code) = started {
        get(token)?.lock().socket = None;
        return Ok(Err(connect_failure(code)));
    }
    if let Waited::TimedOut = await_on(token, Which::Send, deadline)? {
        get(token)?.lock().socket = None;
        return Ok(Err(Failure::ConnectTimedOut));
    }
    let conn = get(token)?;
    let mut state = conn.lock();
    let socket = state.socket.as_ref().ok_or(Failure::Dead)?;
    match socket.result(&conn.send).and_then(|_| socket.connected()) {
        Ok(()) => Ok(Ok(())),
        Err(code) => {
            state.socket = None;
            Ok(Err(connect_failure(code)))
        }
    }
}

/// What a handshake does next.
enum Step {
    Sent,
    Validate,
    Receive,
    Done,
}

/// Drive the TLS session until it is established (including completing any
/// TLS 1.3 post-handshake messages received in the same flight) or fails.
/// A verdict is awaited before anything more is received.
fn handshake(token: u64, limit: Limit) -> Result<(), Failure> {
    let mut established = false;
    let mut peer_closed = false;
    loop {
        let step = {
            let conn = get(token)?;
            let mut state = conn.lock();
            let state = &mut *state;
            let socket = state
                .socket
                .as_ref()
                .ok_or(Failure::Io(IoFailure::Closed))?;
            let tls = state.tls.as_mut().ok_or(Failure::Dead)?;
            let outgoing = tls.take_outgoing();
            if !outgoing.is_empty() {
                if let Err(code) = socket.send(&conn.send, &outgoing) {
                    abort_tls_locked(state, code);
                    return Err(io_failure(code));
                }
                Step::Sent
            } else {
                let mut step = None;
                while let Some(event) = tls.next_event() {
                    match event {
                        TlsEvent::NeedValidation(request) => {
                            let verdict = Arc::new(Verdict::default());
                            state.verdict = Some(Arc::clone(&verdict));
                            let pending = Arc::downgrade(&verdict);
                            let started = validation_pool().run(move || {
                                let Some(pending) = pending.upgrade() else {
                                    // The connection already timed out or closed
                                    // while waiting in the queue.
                                    return;
                                };
                                #[cfg(test)]
                                stall::wait();
                                pending.set(tls::validate(&request));
                            });
                            if started.is_err() {
                                verdict.set(Err(TlsFailure::HandshakeFailed(E_INVALIDARG)));
                            }
                            step = Some(Step::Validate);
                            break;
                        }
                        TlsEvent::Established(_) => established = true,
                        TlsEvent::Plaintext(bytes) => state.early.extend_from_slice(&bytes),
                        TlsEvent::CloseNotify => {
                            if established || tls.is_established() {
                                peer_closed = true;
                            } else {
                                return Err(Failure::Tls(TlsFailure::HandshakeFailed(
                                    ENDED_MID_HANDSHAKE,
                                )));
                            }
                        }
                    }
                }
                if let Some(failure) = tls.failure() {
                    return Err(Failure::Tls(failure));
                }
                match step {
                    Some(step) => step,
                    None if (established || tls.is_established()) && !tls.is_post_handshake() => {
                        Step::Done
                    }
                    None => {
                        socket.wait_readable(&conn.recv).map_err(io_failure)?;
                        Step::Receive
                    }
                }
            }
        };
        match step {
            Step::Done => {
                let conn = get(token)?;
                let mut state = conn.lock();
                if state.conn.transport() == Transport::Upgrading {
                    let _ = state.conn.on_tls_established();
                }
                if peer_closed {
                    if state.early.is_empty() {
                        state.log(|log| log.end(EndKind::Clean));
                        let _ = state.conn.on_peer(PeerSignal::CloseNotify);
                    } else {
                        state.early_close_notify = true;
                    }
                }
                return Ok(());
            }
            Step::Sent => finish_send(token, limit)?,
            Step::Validate => {
                if let Waited::TimedOut = await_on(token, Which::Verdict, limit.deadline()?)? {
                    get(token)?.lock().verdict = None;
                    return Err(limit.timed_out());
                }
                let conn = get(token)?;
                let mut state = conn.lock();
                let verdict = state
                    .verdict
                    .take()
                    .and_then(|v| v.take())
                    .unwrap_or(Err(TlsFailure::HandshakeFailed(E_INVALIDARG)));
                let tls = state.tls.as_mut().ok_or(Failure::Dead)?;
                tls.on_verdict(verdict).map_err(Failure::Tls)?;
            }
            Step::Receive => {
                if let Waited::TimedOut = await_on(token, Which::Recv, limit.deadline()?)? {
                    return Err(limit.timed_out());
                }
                let conn = get(token)?;
                let mut state = conn.lock();
                let state = &mut *state;
                let socket = state
                    .socket
                    .as_ref()
                    .ok_or(Failure::Io(IoFailure::Closed))?;
                socket.result(&conn.recv).map_err(io_failure)?;
                match socket.take(TAKE).map_err(io_failure)? {
                    None => {}
                    Some(bytes) if bytes.is_empty() => {
                        return Err(Failure::Tls(TlsFailure::HandshakeFailed(
                            ENDED_MID_HANDSHAKE,
                        )));
                    }
                    Some(bytes) => {
                        let tls = state.tls.as_mut().ok_or(Failure::Dead)?;
                        tls.receive(&bytes).map_err(Failure::Tls)?;
                    }
                }
            }
        }
    }
}

/// Wait for the send in flight, sending the rest after a short send.
/// On an active TLS session, a timeout or error after a partial/cancelled
/// `WSASend` poisons the session and closes the connection so subsequent writes
/// cannot corrupt the TLS record stream.
fn finish_send(token: u64, limit: Limit) -> Result<(), Failure> {
    let deadline = limit.deadline()?;
    loop {
        if let Waited::TimedOut = await_on(token, Which::Send, deadline)? {
            abort_tls_if_active(token, WSAETIMEDOUT as u32);
            return Err(limit.timed_out());
        }
        let conn = get(token)?;
        let mut state = conn.lock();
        let state = &mut *state;
        let socket = state
            .socket
            .as_ref()
            .ok_or(Failure::Io(IoFailure::Closed))?;
        let sent = match socket.result(&conn.send) {
            Ok(sent) => sent as usize,
            Err(code) => {
                if state.tls.is_some() {
                    abort_tls_locked(state, code);
                }
                return Err(io_failure(code));
            }
        };
        // SAFETY: the send's packet was dequeued.
        let buffer = unsafe { conn.send.buffer() };
        buffer.drain(..sent.min(buffer.len()));
        if buffer.is_empty() {
            return Ok(());
        }
        if let Err(code) = socket.send_buffer(&conn.send) {
            if state.tls.is_some() {
                abort_tls_locked(state, code);
            }
            return Err(io_failure(code));
        }
    }
}

/// Drive any pending TLS 1.3 `Phase::PostHandshake` messages (e.g. a `KeyUpdate`
/// or `NewSessionTicket` that arrived in fragments) to completion before
/// encrypting outbound plaintext.
fn drive_post_handshake(token: u64, deadline: Option<u64>) -> Result<(), Failure> {
    loop {
        enum Action {
            Done,
            Send,
            Recv,
        }
        let action = {
            let conn = get(token)?;
            let mut state = conn.lock();
            let state = &mut *state;
            let Some(tls) = state.tls.as_mut() else {
                return Ok(());
            };
            let mut close_notify = false;
            while let Some(event) = tls.next_event() {
                match event {
                    TlsEvent::Plaintext(bytes) => state.early.extend_from_slice(&bytes),
                    TlsEvent::CloseNotify => close_notify = true,
                    TlsEvent::NeedValidation(_) | TlsEvent::Established(_) => {}
                }
            }
            if let Some(failure) = tls.failure() {
                return Err(Failure::Io(IoFailure::Unavailable(failure_code(failure))));
            }
            let outgoing = tls.take_outgoing();
            let post_handshake = tls.is_post_handshake();
            if close_notify {
                if state.early.is_empty() {
                    state.log(|log| log.end(EndKind::Clean));
                    let _ = state.conn.on_peer(PeerSignal::CloseNotify);
                } else {
                    state.early_close_notify = true;
                }
            }
            if !outgoing.is_empty() {
                let socket = state
                    .socket
                    .as_ref()
                    .ok_or(Failure::Io(IoFailure::Closed))?;
                if let Err(code) = socket.send(&conn.send, &outgoing) {
                    abort_tls_locked(state, code);
                    return Err(io_failure(code));
                }
                Action::Send
            } else if !post_handshake {
                Action::Done
            } else {
                if deadline.is_some_and(|at| now_ms() >= at) {
                    return Err(Failure::Io(IoFailure::TimedOut));
                }
                let socket = state
                    .socket
                    .as_ref()
                    .ok_or(Failure::Io(IoFailure::Closed))?;
                socket.wait_readable(&conn.recv).map_err(io_failure)?;
                Action::Recv
            }
        };
        match action {
            Action::Done => return Ok(()),
            Action::Send => finish_send(token, Limit::Deadline(deadline))?,
            Action::Recv => {
                if let Waited::TimedOut = await_on(token, Which::Recv, deadline)? {
                    return Err(Failure::Io(IoFailure::TimedOut));
                }
                let conn = get(token)?;
                let mut state = conn.lock();
                let state = &mut *state;
                let socket = state
                    .socket
                    .as_ref()
                    .ok_or(Failure::Io(IoFailure::Closed))?;
                socket.result(&conn.recv).map_err(io_failure)?;
                match socket.take(TAKE).map_err(io_failure)? {
                    None => {}
                    Some(bytes) if bytes.is_empty() => {
                        state.log(|log| log.end(EndKind::Truncated));
                        if let Some(tls) = state.tls.as_mut() {
                            tls.on_fin();
                        }
                        let _ = state.conn.on_peer(PeerSignal::Fin);
                        abort_tls_locked(state, ENDED_MID_HANDSHAKE);
                        return Err(Failure::Io(IoFailure::Truncated));
                    }
                    Some(bytes) => {
                        let tls = state.tls.as_mut().ok_or(Failure::Dead)?;
                        if let Err(failure) = tls.receive(&bytes) {
                            let code = failure_code(failure);
                            abort_tls_locked(state, code);
                            return Err(Failure::Io(IoFailure::Unavailable(code)));
                        }
                    }
                }
            }
        }
    }
}

/// `read!` or one line of `lines`.
#[derive(Clone, Copy)]
pub(crate) enum ReadKind {
    Bytes(u64),
    Line,
}

/// Read: what is buffered, or receive until there is something.
/// Computes one `io_timeout` deadline at the start so partial TLS records or
/// zero-plaintext flights cannot reset the timeout indefinitely.
pub(crate) fn read(token: u64, kind: ReadKind) -> Result<Vec<u8>, Failure> {
    preempt::mark_active_run();
    if simulated(token)? {
        return super::simulated::read(token, kind);
    }
    let deadline = {
        let conn = get(token)?;
        let state = conn.lock();
        state.io_timeout.deadline(now_ms())
    };
    loop {
        let need_receive = {
            let conn = get(token)?;
            let mut state = conn.lock();
            let step = match kind {
                ReadKind::Bytes(n) => state.conn.read(n).map(|step| match step {
                    ReadStep::Bytes(bytes) => Ok(bytes),
                    ReadStep::Failed(failure) => Err(Some(failure)),
                    ReadStep::Receive { .. } => Err(None),
                }),
                ReadKind::Line => state.conn.read_line().map(|step| match step {
                    LineStep::Line(bytes) => Ok(bytes),
                    LineStep::Failed(failure) => Err(Some(failure)),
                    LineStep::Receive { .. } => Err(None),
                }),
            }
            .map_err(|_| Failure::Io(IoFailure::Unavailable(E_INVALIDARG)))?;
            match step {
                Ok(bytes) => return Ok(bytes),
                Err(Some(failure)) => return Err(Failure::Io(failure)),
                Err(None) if !state.early.is_empty() || state.early_close_notify => {
                    let early = std::mem::take(&mut state.early);
                    let close_notify = std::mem::take(&mut state.early_close_notify);
                    state.log(|log| {
                        log.server(&early);
                        if close_notify {
                            log.end(EndKind::Clean);
                        }
                    });
                    let _ = state.conn.on_received(&early);
                    if close_notify {
                        let _ = state.conn.on_peer(PeerSignal::CloseNotify);
                    }
                    false
                }
                Err(None) => true,
            }
        };
        if need_receive {
            receive(token, deadline)?;
        }
    }
}

/// Complete the receive the connection asked for: wait for data, take it
/// (decrypting it on TLS, driving `PostHandshake` and flushing any `KeyUpdate`
/// reply), and report it to the connection state under a single `deadline`.
fn receive(token: u64, deadline: Option<u64>) -> Result<(), Failure> {
    loop {
        if deadline.is_some_and(|at| now_ms() >= at) {
            let _ = get(token)?.lock().conn.on_receive_timed_out();
            return Err(Failure::Io(IoFailure::TimedOut));
        }
        {
            let conn = get(token)?;
            let mut state = conn.lock();
            let posted = match state.socket.as_ref() {
                Some(socket) => socket.wait_readable(&conn.recv),
                None => Err(0),
            };
            if let Err(code) = posted {
                let _ = state.conn.on_receive_failed(code);
                return Ok(());
            }
        }
        if let Waited::TimedOut = await_on(token, Which::Recv, deadline)? {
            let _ = get(token)?.lock().conn.on_receive_timed_out();
            return Err(Failure::Io(IoFailure::TimedOut));
        }
        enum AfterRecv {
            Done,
            Continue,
            FlushReply,
        }
        let after = 'recv: {
            let conn = get(token)?;
            let mut state = conn.lock();
            let state = &mut *state;
            let Some(socket) = state.socket.as_ref() else {
                let _ = state.conn.on_peer(PeerSignal::Reset);
                return Ok(());
            };
            let taken = socket.result(&conn.recv).and_then(|_| socket.take(TAKE));
            let bytes = match taken {
                Ok(None) => break 'recv AfterRecv::Continue,
                Ok(Some(bytes)) => bytes,
                Err(code) if is_reset(code) => {
                    state.log(|log| log.end(EndKind::Reset));
                    let _ = state.conn.on_peer(PeerSignal::Reset);
                    return Ok(());
                }
                Err(code) => {
                    let _ = state.conn.on_receive_failed(code);
                    return Ok(());
                }
            };
            if state.tls.is_none() {
                let _ = if bytes.is_empty() {
                    state.log(|log| log.end(EndKind::Clean));
                    state.conn.on_peer(PeerSignal::Fin)
                } else {
                    state.log(|log| log.server(&bytes));
                    state.conn.on_received(&bytes)
                };
                return Ok(());
            }
            if bytes.is_empty() {
                // A TLS peer that ends without `close_notify` truncated the
                // stream; one that sent it first was logged as a clean end.
                state.log(|log| log.end(EndKind::Truncated));
                if let Some(tls) = state.tls.as_mut() {
                    tls.on_fin();
                }
                let _ = state.conn.on_peer(PeerSignal::Fin);
                return Ok(());
            }
            let Some(tls) = state.tls.as_mut() else {
                return Ok(());
            };
            if let Err(failure) = tls.receive(&bytes) {
                let code = failure_code(failure);
                abort_tls_locked(state, code);
                let _ = state.conn.on_receive_failed(code);
                return Ok(());
            }
            while let Some(event) = tls.next_event() {
                match event {
                    TlsEvent::Plaintext(bytes) => state.early.extend_from_slice(&bytes),
                    TlsEvent::CloseNotify => state.early_close_notify = true,
                    TlsEvent::NeedValidation(_) | TlsEvent::Established(_) => {}
                }
            }
            // Post-handshake replies (e.g. a TLS 1.3 KeyUpdate response) are
            // flushed through the overlapped send path with error handling so
            // short sends or `WSAEWOULDBLOCK` cannot silently drop them.
            let reply = tls.take_outgoing();
            if !reply.is_empty() {
                if let Err(code) = socket.send(&conn.send, &reply) {
                    abort_tls_locked(state, code);
                    let _ = state.conn.on_receive_failed(code);
                    return Ok(());
                }
                AfterRecv::FlushReply
            } else if tls.is_post_handshake() {
                AfterRecv::Continue
            } else if !state.early.is_empty() || state.early_close_notify {
                deliver_early(state);
                AfterRecv::Done
            } else {
                // Partial TLS record or session ticket with 0 plaintext: keep
                // receiving under the same deadline.
                AfterRecv::Continue
            }
        };
        match after {
            AfterRecv::Done => return Ok(()),
            AfterRecv::Continue => continue,
            AfterRecv::FlushReply => {
                if let Err(err) = finish_send(token, Limit::Deadline(deadline)) {
                    let _ = get(token)?.lock().conn.on_receive_timed_out();
                    return Err(err);
                }
                let conn = get(token)?;
                let mut state = conn.lock();
                let still_post = state.tls.as_ref().is_some_and(TlsClient::is_post_handshake);
                if !still_post && (!state.early.is_empty() || state.early_close_notify) {
                    deliver_early(&mut state);
                    return Ok(());
                }
            }
        }
    }
}

fn deliver_early(state: &mut State) {
    let early = std::mem::take(&mut state.early);
    let close_notify = std::mem::take(&mut state.early_close_notify);
    state.log(|log| {
        log.server(&early);
        if close_notify {
            log.end(EndKind::Clean);
        }
    });
    let _ = state.conn.on_received(&early);
    if close_notify {
        let _ = state.conn.on_peer(PeerSignal::CloseNotify);
    }
}

/// A TLS failure as a Windows status, for an I/O error.
fn failure_code(failure: TlsFailure) -> u32 {
    use host_net::tls::status;
    match failure {
        TlsFailure::UnknownIssuer => status::SEC_E_UNTRUSTED_ROOT,
        TlsFailure::Expired => status::SEC_E_CERT_EXPIRED,
        TlsFailure::NameMismatch => status::SEC_E_WRONG_PRINCIPAL,
        TlsFailure::HandshakeFailed(code) => code,
    }
}

/// `write!`: send `bytes` in chunks, checking for a stop before each.
pub(crate) fn write(token: u64, bytes: &[u8]) -> Result<(), Failure> {
    preempt::mark_active_run();
    if simulated(token)? {
        return super::simulated::write(token, bytes);
    }
    let timeout = {
        let conn = get(token)?;
        let state = conn.lock();
        state.conn.write_check().map_err(Failure::Io)?;
        state.io_timeout
    };
    let limit = Limit::Io(timeout);
    let mut outbound = Outbound::new(bytes.len());
    loop {
        match outbound.next(preempt::should_stop()) {
            WriteStep::Done => {
                get(token)?.lock().log(|log| log.client(bytes));
                return Ok(());
            }
            WriteStep::Stopped { .. } | WriteStep::Wait => {
                return Err(Failure::Io(IoFailure::Closed));
            }
            WriteStep::Send { start, end } => {
                let chunk_deadline = limit.deadline()?;
                if get(token)?
                    .lock()
                    .tls
                    .as_ref()
                    .is_some_and(TlsClient::is_post_handshake)
                {
                    drive_post_handshake(token, chunk_deadline)?;
                }
                {
                    let conn = get(token)?;
                    let mut state = conn.lock();
                    let state = &mut *state;
                    state.conn.write_check().map_err(Failure::Io)?;
                    let socket = state
                        .socket
                        .as_ref()
                        .ok_or(Failure::Io(IoFailure::Closed))?;
                    let chunk = &bytes[start..end];
                    let posted = match state.tls.as_mut() {
                        Some(tls) => {
                            tls.send(chunk).map_err(|error| match error {
                                SendError::Closed => Failure::Io(IoFailure::Closed),
                                SendError::Failed(failure) => {
                                    Failure::Io(IoFailure::Unavailable(failure_code(failure)))
                                }
                            })?;
                            let outgoing = tls.take_outgoing();
                            if !chunk.is_empty() && (outgoing.is_empty() || tls.has_queued()) {
                                abort_tls_locked(state, E_INVALIDARG);
                                return Err(Failure::Io(IoFailure::Unavailable(E_INVALIDARG)));
                            }
                            let res = socket.send(&conn.send, &outgoing);
                            if let Err(code) = res {
                                abort_tls_locked(state, code);
                            }
                            res
                        }
                        None => socket.send(&conn.send, chunk),
                    };
                    posted.map_err(io_failure)?;
                }
                finish_send(token, Limit::Deadline(chunk_deadline))?;
                outbound
                    .on_sent(end - start)
                    .map_err(|_| Failure::Io(IoFailure::Unavailable(E_INVALIDARG)))?;
            }
        }
    }
}

/// `start_tls!`: the guard, then the handshake over the same socket. A
/// failed handshake closes the connection.
pub(crate) fn start_tls(token: u64) -> Result<(), Failure> {
    preempt::mark_active_run();
    if simulated(token)? {
        return super::simulated::start_tls(token);
    }
    let timeout = {
        let conn = get(token)?;
        let mut state = conn.lock();
        let state = &mut *state;
        let roots = state.roots.clone();
        let client = TlsClient::start_tls(&mut state.conn, &state.host, roots).map_err(
            |error| match error {
                StartTlsError::Refused(refusal) => refused(refusal),
                StartTlsError::Failed(failure) => Failure::Tls(failure),
            },
        )?;
        state.tls = Some(client);
        state.io_timeout
    };
    let result = handshake(token, Limit::Io(timeout));
    if let Ok(conn) = get(token) {
        let outcome = match result {
            Ok(()) => Some(host_spec_io::fixture::TlsOutcome::Ok),
            Err(Failure::Tls(failure)) => Some(super::simulated::outcome_of(failure)),
            Err(_) => None,
        };
        if let Some(outcome) = outcome {
            conn.lock().log(|log| log.start_tls(outcome));
        }
        if result.is_err() {
            conn.close();
        }
    }
    result
}

/// What the StartTLS guard's refusal answers, real or simulated.
pub(super) fn refused(refusal: StartTlsRefusal) -> Failure {
    match refusal {
        StartTlsRefusal::UnreadPlaintext { bytes } => Failure::UnreadPlaintext(bytes as u64),
        StartTlsRefusal::AlreadyTls => Failure::AlreadyTls,
        StartTlsRefusal::ReceiveInFlight
        | StartTlsRefusal::InputEnded
        | StartTlsRefusal::Closed => Failure::Io(IoFailure::Closed),
    }
}

/// `close!`: close now. The handle stays until Roc drops it; every later
/// call on it answers `Closed`.
pub(crate) fn close(token: u64) -> Result<(), Failure> {
    preempt::mark_active_run();
    get(token)?.close();
    Ok(())
}

/// The receive operation of a connection, to watch its memory in tests.
#[cfg(test)]
pub(crate) fn recv_op(res: &ConnRes) -> std::sync::Weak<Op> {
    Arc::downgrade(&res.0.recv)
}

/// Live connections, for tests.
#[cfg(test)]
pub(crate) fn live() -> u32 {
    handles::heap()
        .report()
        .into_iter()
        .find(|(kind, _)| *kind == KIND)
        .map_or(0, |(_, counts)| counts.resources)
}

#[cfg(test)]
mod unit_tests {
    use super::*;
    use crate::effects::arena::{self, Region};
    use crate::effects::preempt::{
        GateDecision, GateHook, JobBody, JobOutcome, WorkerPool, WorkerPoolConfig,
    };
    use crate::effects::workers::JobRun;
    use host_net::tls::Protocol;
    use std::io::Write;
    use std::net::TcpListener;
    use std::sync::OnceLock;
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct FnBody<F: FnMut() + Send>(F);
    impl<F: FnMut() + Send> JobBody for FnBody<F> {
        fn execute(&mut self) {
            (self.0)();
        }
    }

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

    fn run_in_job(body: impl FnMut() + Send + 'static) {
        let region = Region::with_size(64 << 20, false).expect("test region");
        let pool = Arc::new(WorkerPool::new(WorkerPoolConfig {
            worker_count: 1,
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
        let mut body = body;
        let handle = pool.submit(
            JobRun::new(),
            FnBody(move || {
                preempt::enter_roc();
                preempt::host_call(&mut body);
            }),
            None,
            gate,
        );
        let stats = handle
            .wait_timeout(Duration::from_secs(15))
            .expect("job finished");
        assert_eq!(
            stats.outcome,
            Some(JobOutcome::Ok),
            "{:?}",
            stats.crash_message
        );
    }

    fn open_loopback_tls_slot(port: u16, io_timeout: IoTimeout, tls: TlsClient) -> u64 {
        let opening = Opening {
            tls: true,
            host: host_policy::tcp::Host::parse("127.0.0.1").unwrap(),
            port,
            connect_timeout_ms: 5_000,
            io_timeout,
            roots: None,
            record: None,
        };
        let token = match mint(&opening, None) {
            Ok(token) => token.0,
            Err(_) => panic!("mint conn slot"),
        };
        let addr: SocketAddr = ([127, 0, 0, 1], port).into();
        let budget = ConnectBudget::start(now_ms(), 5_000);
        {
            let conn = get(token).unwrap();
            let mut state = conn.lock();
            state.addresses = vec![addr];
        }
        let phase = Phase::Attempt { addresses_left: 1 };
        attempt(token, 0, Limit::Connect(budget, phase))
            .expect("attempt")
            .expect("connected");
        {
            let conn = get(token).unwrap();
            let mut state = conn.lock();
            state.tls = Some(tls);
        }
        token
    }

    #[test]
    fn validation_pool_bounds_threads_and_queues_work() {
        let pool = ValidationPool::new(2, 8);
        let gate = Arc::new((Mutex::new(false), Condvar::new()));
        let done = Arc::new(AtomicUsize::new(0));
        for _ in 0..6 {
            let gate = Arc::clone(&gate);
            let done = Arc::clone(&done);
            pool.run(move || {
                let (open, cv) = &*gate;
                let guard = open.lock().unwrap();
                drop(cv.wait_while(guard, |open| !*open).unwrap());
                done.fetch_add(1, Ordering::AcqRel);
            })
            .expect("queued");
        }
        assert!(pool.threads() <= 2, "threads = {}", pool.threads());
        // Fill the remaining queue slots and verify overflow is refused.
        let mut refused = false;
        for _ in 0..16 {
            let gate = Arc::clone(&gate);
            if pool
                .run(move || {
                    let (open, cv) = &*gate;
                    let guard = open.lock().unwrap();
                    drop(cv.wait_while(guard, |open| !*open).unwrap());
                })
                .is_err()
            {
                refused = true;
                break;
            }
        }
        assert!(refused, "queue bound should refuse unbounded submissions");
        assert!(pool.threads() <= 2);

        *gate.0.lock().unwrap() = true;
        gate.1.notify_all();
        let deadline = Instant::now() + Duration::from_secs(5);
        while done.load(Ordering::Acquire) < 6 && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(done.load(Ordering::Acquire), 6);
    }

    #[test]
    fn handshake_accepts_finished_plaintext_and_close_notify_in_one_flight() {
        let _serial = super::super::tests::serial();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (_stream, _) = listener.accept().unwrap();
            std::thread::sleep(Duration::from_millis(200));
        });

        run_in_job(move || {
            let mut tls = TlsClient::for_test_established_tls13();
            tls.for_test_push_event(TlsEvent::Established(Protocol::Tls13));
            tls.for_test_push_event(TlsEvent::Plaintext(b"hello\r\nworld".to_vec()));
            tls.for_test_push_event(TlsEvent::CloseNotify);

            let token = open_loopback_tls_slot(port, IoTimeout::Ms(1_000), tls);
            let budget = ConnectBudget::start(now_ms(), 5_000);
            handshake(token, Limit::Connect(budget, Phase::Handshake))
                .expect("Finished + Plaintext + CloseNotify should succeed");

            assert_eq!(read(token, ReadKind::Line), Ok(b"hello".to_vec()));
            assert_eq!(read(token, ReadKind::Line), Ok(b"world".to_vec()));
            assert_eq!(
                read(token, ReadKind::Bytes(16)),
                Err(Failure::Io(IoFailure::Closed))
            );
            abandon(Token(token));
        });

        server.join().unwrap();
    }

    #[test]
    fn write_never_returns_ok_while_stuck_in_post_handshake() {
        let _serial = super::super::tests::serial();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            // Hold the socket open silently so `drive_post_handshake` times out.
            std::thread::sleep(Duration::from_millis(300));
            drop(stream);
        });

        run_in_job(move || {
            let mut tls = TlsClient::for_test_established_tls13();
            assert!(tls.for_test_enter_post_handshake());
            // Also seed a KeyUpdate reply that `drive_post_handshake` must flush.
            tls.for_test_push_outgoing(b"keyupdate-reply".to_vec());

            let token = open_loopback_tls_slot(port, IoTimeout::Ms(60), tls);
            let res = write(token, b"secret payload");
            assert_eq!(res, Err(Failure::Io(IoFailure::TimedOut)));
            abandon(Token(token));
        });

        server.join().unwrap();
    }

    #[test]
    fn write_timeout_mid_tls_record_poisons_connection() {
        let _serial = super::super::tests::serial();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let (done_tx, done_rx) = std::sync::mpsc::channel::<()>();
        let server = std::thread::spawn(move || {
            // Accept and NEVER read so the loopback TCP send buffer fills and
            // `WSASend` stays pending until `io_timeout` fires.
            let _stream = listener.accept().unwrap();
            let _ = done_rx.recv_timeout(Duration::from_secs(5));
        });

        run_in_job(move || {
            let tls = TlsClient::for_test_established_tls13();
            let token = open_loopback_tls_slot(port, IoTimeout::Ms(25), tls);

            // Push 1 MiB chunks directly through the TLS connection's send op
            // until the loopback TCP window fills and `finish_send` cancels
            // mid-record at the 25 ms timeout.
            let chunk = vec![0xA5u8; 1024 * 1024];
            let mut timed_out = false;
            for _ in 0..64 {
                {
                    let conn = get(token).unwrap();
                    let state = conn.lock();
                    let socket = state.socket.as_ref().unwrap();
                    socket.send(&conn.send, &chunk).expect("start WSASend");
                }
                match finish_send(token, Limit::Io(IoTimeout::Ms(25))) {
                    Ok(()) => continue,
                    Err(Failure::Io(IoFailure::TimedOut)) => {
                        timed_out = true;
                        break;
                    }
                    Err(other) => panic!("unexpected finish_send error: {other:?}"),
                }
            }
            assert!(timed_out, "send buffer should fill and time out");

            {
                let conn = get(token).unwrap();
                let state = conn.lock();
                assert!(state.conn.is_closed(), "connection must be closed");
                assert!(state.socket.is_none(), "socket must be closed abortively");
                assert!(
                    state.tls.as_ref().unwrap().failure().is_some(),
                    "TLS session must be marked failed"
                );
            }
            // A subsequent write must fail with Closed instead of emitting
            // out-of-sequence TLS records.
            assert_eq!(write(token, b"next"), Err(Failure::Io(IoFailure::Closed)));
            abandon(Token(token));
        });

        let _ = done_tx.send(());
        server.join().unwrap();
    }

    #[test]
    fn read_timeout_does_not_reset_on_partial_tls_records() {
        let _serial = super::super::tests::serial();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            // Trickle 1 byte of a valid TLS 1.3 application-data record header
            // every 30 ms (total 4 bytes < 5-byte header, so 0 plaintext ever
            // arrives). With a 100 ms `io_timeout`, `read()` must time out
            // once the single deadline expires rather than resetting on each byte.
            for &b in &[23u8, 3, 3, 0, 16, 0, 0, 0] {
                std::thread::sleep(Duration::from_millis(30));
                if stream.write_all(&[b]).is_err() {
                    break;
                }
            }
        });

        run_in_job(move || {
            let tls = TlsClient::for_test_established_tls13();
            let token = open_loopback_tls_slot(port, IoTimeout::Ms(100), tls);
            let start = Instant::now();
            let res = read(token, ReadKind::Bytes(16));
            let elapsed = start.elapsed();
            assert_eq!(res, Err(Failure::Io(IoFailure::TimedOut)));
            assert!(
                elapsed < Duration::from_millis(220),
                "read timeout reset on partial TLS records: took {elapsed:?}"
            );
            abandon(Token(token));
        });

        server.join().unwrap();
    }
}
