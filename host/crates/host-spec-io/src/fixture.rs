//! The fixture format: what a spec scripts, and what the recorder writes.
//!
//! A fixture is UTF-8 text, one fact per line. Blank lines and lines that
//! start with `#` are ignored. The first fact is the header, which names
//! the format version and the kind of fixture:
//!
//! ```text
//! roc-spec-io 1 tcp           # connections to one endpoint
//! roc-spec-io 1 process       # runs of one program
//! roc-spec-io 1 job-inputs    # job-side random bytes and clock readings
//! ```
//!
//! Bytes are written `text "..."` or `hex ...` ([`crate::bytes`]).
//!
//! # `tcp`
//!
//! Each `connection` block is served to the next connect to the endpoint
//! the spec bound the fixture to, in order. The endpoint is named in the
//! spec, not here, so one transcript can serve any name.
//!
//! ```text
//! connection
//! connect ok after 20        # optional: ok (default), refused, unreachable,
//!                            #   name-not-found, timed-out, unavailable <code>;
//!                            #   `after <ms>` delays the answer in virtual time
//! tls ok                     # optional: TLS from the first byte (connect_tls!),
//!                            #   and its outcome: ok, unknown-issuer, expired,
//!                            #   name-mismatch, handshake-failed <status>
//! send text "EHLO a\r\n"     # bytes the client must write next
//! wait 250                   # the server pauses 250 virtual ms
//! recv text "250 ok\r\n"     # bytes the server delivers
//! starttls ok                # the client upgrades here (start_tls!)
//! end clean                  # the server ends: clean, truncated (TLS), reset
//! ```
//!
//! The transcript is plaintext: on a TLS connection it holds what was sent
//! and received inside TLS. The handshake itself is only its declared
//! outcome.
//!
//! # `process`
//!
//! Each `process` block is served to the next launch of the program the
//! spec bound the fixture to, in order.
//!
//! ```text
//! process
//! start ok                   # optional: ok (default), not-found, too-many,
//!                            #   unavailable <code>
//! arg text "--verbose"       # optional: the arguments must be exactly these
//! arg asset "script"         #   (`arg_asset`, by catalog alias)
//! arg file "notes.txt"       #   (`arg_file`, by the file's name)
//! no-args                    #   or exactly none; with neither, any arguments
//! stdout text "line 1\n"     # the child writes to stdout
//! stderr text "warn\n"       # ... or to stderr
//! stdin text "input\n"       # the child reads these bytes from the job
//! stdin-closed               # the child waits for close_input!
//! wait 100                   # the child pauses 100 virtual ms
//! exit 0                     # the child exits with this code
//! ```
//!
//! # `job-inputs`
//!
//! Random bytes and clock readings for the worker jobs of a spec, by job
//! ordinal: the first worker job the spec starts is job 1. A job listed
//! here draws exactly these values; see [`crate::inputs`].
//!
//! ```text
//! job 1
//! random hex 0011223344556677
//! now 1733650000000
//! monotonic 5000
//! ```

use crate::bytes::{self, BytesError};
use host_net::io::EndKind;
use std::collections::BTreeMap;
use std::fmt;

/// The format's name and version, the start of every header.
pub const FORMAT: &str = "roc-spec-io 1";

/// The largest fixture the host reads.
pub const MAX_FIXTURE_BYTES: usize = 4 * 1024 * 1024;

/// The longest pause one `wait` or `after` may script: a day.
pub const MAX_WAIT_MS: u64 = 86_400_000;

/// A fixture could not be read. `line` is one-based; 0 means the file as a
/// whole.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FixtureError {
    pub line: usize,
    pub message: String,
}

impl fmt::Display for FixtureError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.line {
            0 => f.write_str(&self.message),
            line => write!(f, "line {line}: {}", self.message),
        }
    }
}

impl std::error::Error for FixtureError {}

fn problem<T>(line: usize, message: impl Into<String>) -> Result<T, FixtureError> {
    Err(FixtureError {
        line,
        message: message.into(),
    })
}

/// A parsed fixture of any kind.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Fixture {
    Tcp(TcpFixture),
    Process(ProcessFixture),
    JobInputs(JobInputs),
}

/// The kind a header names.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Tcp,
    Process,
    JobInputs,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Tcp => "tcp",
            Kind::Process => "process",
            Kind::JobInputs => "job-inputs",
        }
    }
}

impl Fixture {
    pub fn kind(&self) -> Kind {
        match self {
            Fixture::Tcp(_) => Kind::Tcp,
            Fixture::Process(_) => Kind::Process,
            Fixture::JobInputs(_) => Kind::JobInputs,
        }
    }

    /// Reads a fixture of any kind.
    pub fn parse(text: &str) -> Result<Fixture, FixtureError> {
        if text.len() > MAX_FIXTURE_BYTES {
            return problem(0, "the fixture is larger than 4 MiB");
        }
        let mut lines = facts(text);
        let Some((line, header)) = lines.next() else {
            return problem(
                0,
                format!("the fixture is empty; start it with {FORMAT} and a kind"),
            );
        };
        let kind = match header.strip_prefix(FORMAT).map(str::trim) {
            Some("tcp") => Kind::Tcp,
            Some("process") => Kind::Process,
            Some("job-inputs") => Kind::JobInputs,
            Some(_) => return problem(line, "the kind is tcp, process or job-inputs"),
            None => return problem(line, format!("expected the header {FORMAT} and a kind")),
        };
        Ok(match kind {
            Kind::Tcp => Fixture::Tcp(TcpFixture::parse_facts(lines)?),
            Kind::Process => Fixture::Process(ProcessFixture::parse_facts(lines)?),
            Kind::JobInputs => Fixture::JobInputs(JobInputs::parse_facts(lines)?),
        })
    }

    /// Reads a fixture that must be of this kind.
    pub fn parse_kind(text: &str, kind: Kind) -> Result<Fixture, FixtureError> {
        let fixture = Fixture::parse(text)?;
        if fixture.kind() != kind {
            return problem(
                1,
                format!(
                    "this is a {} fixture; expected {}",
                    fixture.kind().name(),
                    kind.name()
                ),
            );
        }
        Ok(fixture)
    }

    pub fn to_text(&self) -> String {
        match self {
            Fixture::Tcp(f) => f.to_text(),
            Fixture::Process(f) => f.to_text(),
            Fixture::JobInputs(f) => f.to_text(),
        }
    }
}

/// The facts of a fixture: trimmed, numbered, without blanks and comments.
fn facts(text: &str) -> impl Iterator<Item = (usize, &str)> {
    text.lines()
        .enumerate()
        .map(|(i, line)| (i + 1, line.trim()))
        .filter(|(_, line)| !line.is_empty() && !line.starts_with('#'))
}

fn split(fact: &str) -> (&str, &str) {
    match fact.split_once([' ', '\t']) {
        Some((word, rest)) => (word, rest.trim()),
        None => (fact, ""),
    }
}

fn byte_field(line: usize, field: &str) -> Result<Vec<u8>, FixtureError> {
    bytes::decode(field).map_err(|e: BytesError| FixtureError {
        line,
        message: e.to_string(),
    })
}

fn wait_ms(line: usize, field: &str) -> Result<u64, FixtureError> {
    match field.parse::<u64>() {
        Ok(ms) if ms <= MAX_WAIT_MS => Ok(ms),
        _ => problem(line, "expected milliseconds from 0 through 86400000"),
    }
}

fn code(line: usize, field: &str) -> Result<u32, FixtureError> {
    let parsed = match field.strip_prefix("0x") {
        Some(hex) => u32::from_str_radix(hex, 16).ok(),
        None => field.parse().ok(),
    };
    parsed.map_or_else(
        || problem(line, "expected a code as a decimal or 0x number"),
        Ok,
    )
}

// ---------------------------------------------------------------- tcp ----

/// How a connect is answered.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ConnectOutcome {
    Ok,
    Refused,
    Unreachable,
    NameNotFound,
    /// The connect is never answered; the caller's `connect_timeout`
    /// decides, in virtual time.
    TimedOut,
    Unavailable(u32),
}

/// How a TLS handshake ends: `connect_tls!`'s, or a `start_tls!`'s. The
/// failures are N4's `TlsError`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TlsOutcome {
    Ok,
    UnknownIssuer,
    Expired,
    NameMismatch,
    HandshakeFailed(u32),
}

/// One step of a connection's transcript.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NetEvent {
    /// The client writes these bytes next.
    Send(Vec<u8>),
    /// The server delivers these bytes.
    Recv(Vec<u8>),
    /// The server pauses, in virtual milliseconds.
    Wait(u64),
    /// The client upgrades with `start_tls!`, with this outcome.
    StartTls(TlsOutcome),
    /// The server ends the connection.
    End(EndKind),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Line<T> {
    /// The fixture line, one-based, for diagnostics.
    pub line: usize,
    pub event: T,
}

/// One connection's script.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConnectionScript {
    /// The `connection` line.
    pub line: usize,
    pub connect: ConnectOutcome,
    /// Virtual milliseconds before the connect is answered.
    pub connect_after: u64,
    /// `Some` for a connection that is TLS from the first byte.
    pub tls: Option<TlsOutcome>,
    pub events: Vec<Line<NetEvent>>,
}

impl ConnectionScript {
    pub fn new(line: usize) -> Self {
        ConnectionScript {
            line,
            connect: ConnectOutcome::Ok,
            connect_after: 0,
            tls: None,
            events: Vec::new(),
        }
    }
}

/// Every connection one endpoint serves, in order.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TcpFixture {
    pub connections: Vec<ConnectionScript>,
}

fn connect_outcome(line: usize, field: &str) -> Result<(ConnectOutcome, u64), FixtureError> {
    let (outcome, after) = match field.rsplit_once(" after ") {
        Some((outcome, ms)) => (outcome.trim(), wait_ms(line, ms.trim())?),
        None => (field, 0),
    };
    let (word, rest) = split(outcome);
    let parsed = match (word, rest) {
        ("ok", "") => ConnectOutcome::Ok,
        ("refused", "") => ConnectOutcome::Refused,
        ("unreachable", "") => ConnectOutcome::Unreachable,
        ("name-not-found", "") => ConnectOutcome::NameNotFound,
        ("timed-out", "") => ConnectOutcome::TimedOut,
        ("unavailable", value) => ConnectOutcome::Unavailable(code(line, value)?),
        _ => {
            return problem(
                line,
                "connect is ok, refused, unreachable, name-not-found, timed-out or unavailable <code>",
            );
        }
    };
    Ok((parsed, after))
}

fn tls_outcome(line: usize, field: &str) -> Result<TlsOutcome, FixtureError> {
    Ok(match split(field) {
        ("ok", "") => TlsOutcome::Ok,
        ("unknown-issuer", "") => TlsOutcome::UnknownIssuer,
        ("expired", "") => TlsOutcome::Expired,
        ("name-mismatch", "") => TlsOutcome::NameMismatch,
        ("handshake-failed", value) => TlsOutcome::HandshakeFailed(code(line, value)?),
        _ => {
            return problem(
                line,
                "a TLS outcome is ok, unknown-issuer, expired, name-mismatch or handshake-failed <status>",
            );
        }
    })
}

fn connect_text(outcome: ConnectOutcome) -> String {
    match outcome {
        ConnectOutcome::Ok => "ok".into(),
        ConnectOutcome::Refused => "refused".into(),
        ConnectOutcome::Unreachable => "unreachable".into(),
        ConnectOutcome::NameNotFound => "name-not-found".into(),
        ConnectOutcome::TimedOut => "timed-out".into(),
        ConnectOutcome::Unavailable(code) => format!("unavailable {code}"),
    }
}

fn tls_text(outcome: TlsOutcome) -> String {
    match outcome {
        TlsOutcome::Ok => "ok".into(),
        TlsOutcome::UnknownIssuer => "unknown-issuer".into(),
        TlsOutcome::Expired => "expired".into(),
        TlsOutcome::NameMismatch => "name-mismatch".into(),
        TlsOutcome::HandshakeFailed(status) => format!("handshake-failed 0x{status:08x}"),
    }
}

fn end_text(end: EndKind) -> &'static str {
    match end {
        EndKind::Clean => "clean",
        EndKind::Truncated => "truncated",
        EndKind::Reset => "reset",
    }
}

/// What a connection's script has said so far, for the order rules.
struct ConnectionRules {
    connect: bool,
    tls: bool,
    ended: bool,
    /// A failed connect or handshake: nothing may follow.
    dead: bool,
}

impl TcpFixture {
    pub fn parse(text: &str) -> Result<TcpFixture, FixtureError> {
        match Fixture::parse_kind(text, Kind::Tcp)? {
            Fixture::Tcp(f) => Ok(f),
            _ => unreachable!("parse_kind checked the kind"),
        }
    }

    fn parse_facts<'a>(
        lines: impl Iterator<Item = (usize, &'a str)>,
    ) -> Result<TcpFixture, FixtureError> {
        let mut fixture = TcpFixture::default();
        let fresh_rules = || ConnectionRules {
            connect: false,
            tls: false,
            ended: false,
            dead: false,
        };
        let mut rules = fresh_rules();
        for (line, fact) in lines {
            let (word, rest) = split(fact);
            if word == "connection" {
                if !rest.is_empty() {
                    return problem(line, "connection takes nothing after it");
                }
                fixture.connections.push(ConnectionScript::new(line));
                rules = fresh_rules();
                continue;
            }
            let Some(conn) = fixture.connections.last_mut() else {
                return problem(line, "start the transcript with connection");
            };
            if rules.dead {
                return problem(
                    line,
                    "nothing follows a failed connect or TLS handshake in a connection",
                );
            }
            let fresh = conn.events.is_empty();
            let event = match word {
                "connect" => {
                    if !fresh || conn.tls.is_some() || rules.connect {
                        return problem(line, "connect comes once, first in its connection");
                    }
                    let (outcome, after) = connect_outcome(line, rest)?;
                    conn.connect = outcome;
                    conn.connect_after = after;
                    rules.connect = true;
                    rules.dead = outcome != ConnectOutcome::Ok;
                    continue;
                }
                "tls" => {
                    if !fresh || conn.tls.is_some() {
                        return problem(line, "tls comes once, before the transcript");
                    }
                    let outcome = tls_outcome(line, rest)?;
                    conn.tls = Some(outcome);
                    rules.tls = true;
                    rules.dead = outcome != TlsOutcome::Ok;
                    continue;
                }
                "recv" if rules.ended => {
                    return problem(line, "the server sends nothing after it ends");
                }
                "send" => NetEvent::Send(byte_field(line, rest)?),
                "recv" => NetEvent::Recv(byte_field(line, rest)?),
                "wait" => NetEvent::Wait(wait_ms(line, rest)?),
                "starttls" => {
                    if rules.tls {
                        return problem(line, "starttls needs a plain connection");
                    }
                    if rules.ended {
                        return problem(line, "starttls comes before the server ends");
                    }
                    let outcome = tls_outcome(line, rest)?;
                    rules.tls = true;
                    rules.dead = outcome != TlsOutcome::Ok;
                    NetEvent::StartTls(outcome)
                }
                "end" => {
                    if rules.ended {
                        return problem(line, "a connection ends once");
                    }
                    let end = match rest {
                        "clean" => EndKind::Clean,
                        "reset" => EndKind::Reset,
                        "truncated" if rules.tls => EndKind::Truncated,
                        "truncated" => {
                            return problem(
                                line,
                                "only a TLS connection can be truncated; a plain one ends clean",
                            );
                        }
                        _ => return problem(line, "end is clean, truncated or reset"),
                    };
                    rules.ended = true;
                    NetEvent::End(end)
                }
                _ => {
                    return problem(
                        line,
                        format!(
                            "unknown fact {word:?}; expected connection, connect, tls, send, recv, wait, starttls or end"
                        ),
                    );
                }
            };
            conn.events.push(Line { line, event });
        }
        Ok(fixture)
    }

    /// Sets every line number to 0, so two fixtures compare by content.
    pub fn forget_lines(&mut self) {
        for conn in &mut self.connections {
            conn.line = 0;
            conn.events.iter_mut().for_each(|e| e.line = 0);
        }
    }

    pub fn to_text(&self) -> String {
        let mut out = format!("{FORMAT} tcp\n");
        for conn in &self.connections {
            out.push_str("\nconnection\n");
            if conn.connect != ConnectOutcome::Ok || conn.connect_after != 0 {
                out.push_str(&format!("connect {}", connect_text(conn.connect)));
                if conn.connect_after != 0 {
                    out.push_str(&format!(" after {}", conn.connect_after));
                }
                out.push('\n');
            }
            if let Some(tls) = conn.tls {
                out.push_str(&format!("tls {}\n", tls_text(tls)));
            }
            for Line { event, .. } in &conn.events {
                out.push_str(&match event {
                    NetEvent::Send(b) => format!("send {}", bytes::encode(b)),
                    NetEvent::Recv(b) => format!("recv {}", bytes::encode(b)),
                    NetEvent::Wait(ms) => format!("wait {ms}"),
                    NetEvent::StartTls(outcome) => format!("starttls {}", tls_text(*outcome)),
                    NetEvent::End(end) => format!("end {}", end_text(*end)),
                });
                out.push('\n');
            }
        }
        out
    }
}

// ------------------------------------------------------------ process ----

/// How a launch is answered. The failures are P's `RunError`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StartOutcome {
    Ok,
    NotFound,
    TooMany,
    Unavailable(u32),
}

/// One argument as the app gave it, in the form a fixture can name on any
/// machine: a packaged file by its catalog alias and a held file by its
/// name, not by the real paths the child would get.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum SimArg {
    /// `args`: exactly this text. `arg text "..."`.
    Text(String),
    /// `arg_asset`: a packaged file, by catalog alias. `arg asset "..."`.
    Asset(String),
    /// `arg_file`: a file the job holds, by its name (the last part of its
    /// path). `arg file "..."`.
    File(String),
}

impl SimArg {
    fn to_fact(&self) -> String {
        let (kind, value) = match self {
            SimArg::Text(text) => return format!("arg {}", bytes::encode_text(text.as_bytes())),
            SimArg::Asset(alias) => ("asset", alias),
            SimArg::File(name) => ("file", name),
        };
        let quoted = bytes::encode_text(value.as_bytes());
        format!("arg {kind} {}", &quoted["text ".len()..])
    }
}

impl From<&str> for SimArg {
    fn from(text: &str) -> Self {
        SimArg::Text(text.to_owned())
    }
}

impl fmt::Display for SimArg {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SimArg::Text(text) => write!(f, "{text:?}"),
            SimArg::Asset(alias) => write!(f, "(asset {alias:?})"),
            SimArg::File(name) => write!(f, "(file {name:?})"),
        }
    }
}

/// Which arguments a run accepts.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ArgsRule {
    Any,
    Exactly(Vec<SimArg>),
}

/// One step of a run's script.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProcEvent {
    Stdout(Vec<u8>),
    Stderr(Vec<u8>),
    /// The child reads these bytes of input next.
    Stdin(Vec<u8>),
    /// The child reads until its input is closed.
    StdinClosed,
    Wait(u64),
    Exit(i32),
}

/// One run's script.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RunScript {
    /// The `process` line.
    pub line: usize,
    pub start: StartOutcome,
    pub args: ArgsRule,
    pub events: Vec<Line<ProcEvent>>,
}

impl RunScript {
    pub fn new(line: usize) -> Self {
        RunScript {
            line,
            start: StartOutcome::Ok,
            args: ArgsRule::Any,
            events: Vec::new(),
        }
    }

    /// Whether the run checks its input. A run with no `stdin` or
    /// `stdin-closed` accepts and discards whatever the job writes.
    pub fn reads_input(&self) -> bool {
        self.events
            .iter()
            .any(|e| matches!(e.event, ProcEvent::Stdin(_) | ProcEvent::StdinClosed))
    }
}

/// Every run one program serves, in order.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ProcessFixture {
    pub runs: Vec<RunScript>,
}

impl ProcessFixture {
    pub fn parse(text: &str) -> Result<ProcessFixture, FixtureError> {
        match Fixture::parse_kind(text, Kind::Process)? {
            Fixture::Process(f) => Ok(f),
            _ => unreachable!("parse_kind checked the kind"),
        }
    }

    fn parse_facts<'a>(
        lines: impl Iterator<Item = (usize, &'a str)>,
    ) -> Result<ProcessFixture, FixtureError> {
        let mut fixture = ProcessFixture::default();
        let mut started = false;
        let mut args_seen = false;
        let mut exited = false;
        let mut stdin_closed = false;
        for (line, fact) in lines {
            let (word, rest) = split(fact);
            if word == "process" {
                if !rest.is_empty() {
                    return problem(line, "process takes nothing after it");
                }
                fixture.runs.push(RunScript::new(line));
                (started, args_seen, exited, stdin_closed) = (false, false, false, false);
                continue;
            }
            let Some(run) = fixture.runs.last_mut() else {
                return problem(line, "start the script with process");
            };
            if exited {
                return problem(line, "nothing follows exit in a run");
            }
            let fresh = run.events.is_empty();
            let event = match word {
                "start" => {
                    if started || !fresh || args_seen {
                        return problem(line, "start comes once, first in its run");
                    }
                    started = true;
                    run.start = match split(rest) {
                        ("ok", "") => StartOutcome::Ok,
                        ("not-found", "") => StartOutcome::NotFound,
                        ("too-many", "") => StartOutcome::TooMany,
                        ("unavailable", value) => StartOutcome::Unavailable(code(line, value)?),
                        _ => {
                            return problem(
                                line,
                                "start is ok, not-found, too-many or unavailable <code>",
                            );
                        }
                    };
                    continue;
                }
                "arg" | "no-args" => {
                    if !fresh {
                        return problem(line, "arguments come before the run's output");
                    }
                    match (word, &mut run.args) {
                        ("no-args", ArgsRule::Any) if rest.is_empty() && !args_seen => {
                            run.args = ArgsRule::Exactly(Vec::new());
                        }
                        ("arg", ArgsRule::Any) if !args_seen => {
                            run.args = ArgsRule::Exactly(vec![arg_text(line, rest)?]);
                        }
                        ("arg", ArgsRule::Exactly(list)) if !list.is_empty() => {
                            list.push(arg_text(line, rest)?);
                        }
                        _ => return problem(line, "use arg lines or one no-args, not both"),
                    }
                    args_seen = true;
                    continue;
                }
                _ if run.start != StartOutcome::Ok => {
                    return problem(line, "a run that fails to start has no output");
                }
                "stdout" => ProcEvent::Stdout(byte_field(line, rest)?),
                "stderr" => ProcEvent::Stderr(byte_field(line, rest)?),
                "stdin" if stdin_closed => {
                    return problem(line, "no input follows stdin-closed");
                }
                "stdin" => ProcEvent::Stdin(byte_field(line, rest)?),
                "stdin-closed" if rest.is_empty() && !stdin_closed => {
                    stdin_closed = true;
                    ProcEvent::StdinClosed
                }
                "wait" => ProcEvent::Wait(wait_ms(line, rest)?),
                "exit" => {
                    exited = true;
                    match rest.parse::<i32>() {
                        Ok(code) => ProcEvent::Exit(code),
                        Err(_) => return problem(line, "exit takes a 32-bit exit code"),
                    }
                }
                _ => {
                    return problem(
                        line,
                        format!(
                            "unknown fact {word:?}; expected process, start, arg, no-args, stdout, stderr, stdin, stdin-closed, wait or exit"
                        ),
                    );
                }
            };
            run.events.push(Line { line, event });
        }
        Ok(fixture)
    }

    /// Sets every line number to 0, so two fixtures compare by content.
    pub fn forget_lines(&mut self) {
        for run in &mut self.runs {
            run.line = 0;
            run.events.iter_mut().for_each(|e| e.line = 0);
        }
    }

    pub fn to_text(&self) -> String {
        let mut out = format!("{FORMAT} process\n");
        for run in &self.runs {
            out.push_str("\nprocess\n");
            match run.start {
                StartOutcome::Ok => {}
                StartOutcome::NotFound => out.push_str("start not-found\n"),
                StartOutcome::TooMany => out.push_str("start too-many\n"),
                StartOutcome::Unavailable(code) => {
                    out.push_str(&format!("start unavailable {code}\n"))
                }
            }
            match &run.args {
                ArgsRule::Any => {}
                ArgsRule::Exactly(list) if list.is_empty() => out.push_str("no-args\n"),
                ArgsRule::Exactly(list) => {
                    for arg in list {
                        out.push_str(&arg.to_fact());
                        out.push('\n');
                    }
                }
            }
            for Line { event, .. } in &run.events {
                out.push_str(&match event {
                    ProcEvent::Stdout(b) => format!("stdout {}", bytes::encode(b)),
                    ProcEvent::Stderr(b) => format!("stderr {}", bytes::encode(b)),
                    ProcEvent::Stdin(b) => format!("stdin {}", bytes::encode(b)),
                    ProcEvent::StdinClosed => "stdin-closed".into(),
                    ProcEvent::Wait(ms) => format!("wait {ms}"),
                    ProcEvent::Exit(code) => format!("exit {code}"),
                });
                out.push('\n');
            }
        }
        out
    }
}

fn arg_text(line: usize, field: &str) -> Result<SimArg, FixtureError> {
    let (kind, rest) = split(field);
    let quoted = match kind {
        "text" => field.to_owned(),
        "asset" | "file" if rest.starts_with('"') => format!("text {rest}"),
        _ => {
            return problem(
                line,
                "write an argument as text \"...\", asset \"alias\" or file \"name\"",
            );
        }
    };
    let text = String::from_utf8(byte_field(line, &quoted)?)
        .or_else(|_| problem(line, "an argument is UTF-8 text"))?;
    Ok(match kind {
        "text" => SimArg::Text(text),
        "asset" => SimArg::Asset(text),
        _ => SimArg::File(text),
    })
}

// --------------------------------------------------------- job-inputs ----

/// The scripted draws of one job.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct JobScript {
    /// Each `random` line, in order. A job's draws take bytes from their
    /// concatenation, so the split between lines is only how they were
    /// recorded.
    pub random: Vec<Vec<u8>>,
    /// Each `now` line: wall-clock milliseconds since the Unix epoch.
    pub now: Vec<i64>,
    /// Each `monotonic` line, in milliseconds.
    pub monotonic: Vec<u64>,
}

/// Scripted job-side inputs, by job ordinal (the first job is 1).
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct JobInputs {
    pub jobs: BTreeMap<u64, JobScript>,
}

impl JobInputs {
    pub fn parse(text: &str) -> Result<JobInputs, FixtureError> {
        match Fixture::parse_kind(text, Kind::JobInputs)? {
            Fixture::JobInputs(f) => Ok(f),
            _ => unreachable!("parse_kind checked the kind"),
        }
    }

    fn parse_facts<'a>(
        lines: impl Iterator<Item = (usize, &'a str)>,
    ) -> Result<JobInputs, FixtureError> {
        let mut inputs = JobInputs::default();
        let mut current = None;
        for (line, fact) in lines {
            let (word, rest) = split(fact);
            if word == "job" {
                let ordinal = match rest.parse::<u64>() {
                    Ok(n) if n >= 1 => n,
                    _ => return problem(line, "job takes an ordinal from 1"),
                };
                if inputs.jobs.insert(ordinal, JobScript::default()).is_some() {
                    return problem(line, format!("job {ordinal} is listed twice"));
                }
                current = Some(ordinal);
                continue;
            }
            let Some(script) = current.and_then(|n| inputs.jobs.get_mut(&n)) else {
                return problem(line, "start a job's inputs with job <ordinal>");
            };
            match word {
                "random" => script.random.push(byte_field(line, rest)?),
                "now" => script.now.push(
                    rest.parse()
                        .or_else(|_| problem(line, "now takes signed milliseconds"))?,
                ),
                "monotonic" => script.monotonic.push(
                    rest.parse()
                        .or_else(|_| problem(line, "monotonic takes milliseconds"))?,
                ),
                _ => {
                    return problem(
                        line,
                        format!("unknown fact {word:?}; expected job, random, now or monotonic"),
                    );
                }
            }
        }
        Ok(inputs)
    }

    pub fn to_text(&self) -> String {
        let mut out = format!("{FORMAT} job-inputs\n");
        for (ordinal, script) in &self.jobs {
            out.push_str(&format!("\njob {ordinal}\n"));
            for draw in &script.random {
                out.push_str(&format!("random {}\n", bytes::encode_hex(draw)));
            }
            for now in &script.now {
                out.push_str(&format!("now {now}\n"));
            }
            for mono in &script.monotonic {
                out.push_str(&format!("monotonic {mono}\n"));
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LDAP: &str = r#"
# A simple bind, then a clean close.
roc-spec-io 1 tcp

connection
send hex 300c0201016007020103040080 00
recv hex 300c02010161070a010004000400
end clean

connection
connect refused after 30
"#;

    #[test]
    fn reads_a_transcript() {
        let f = TcpFixture::parse(LDAP).unwrap();
        assert_eq!(f.connections.len(), 2);
        let first = &f.connections[0];
        assert_eq!(first.line, 5);
        assert_eq!(first.events.len(), 3);
        assert_eq!(first.events[0].line, 6);
        assert_eq!(first.events[2].event, NetEvent::End(EndKind::Clean));
        let second = &f.connections[1];
        assert_eq!(second.connect, ConnectOutcome::Refused);
        assert_eq!(second.connect_after, 30);
        let mut again = TcpFixture::parse(&f.to_text()).unwrap();
        let mut original = f.clone();
        again.forget_lines();
        original.forget_lines();
        assert_eq!(again, original);
    }

    #[test]
    fn order_rules() {
        let bad = |body: &str| {
            TcpFixture::parse(&format!("roc-spec-io 1 tcp\n{body}"))
                .unwrap_err()
                .to_string()
        };
        assert!(bad("send text \"a\"").contains("start the transcript"));
        assert!(bad("connection\nsend text \"a\"\nconnect ok").contains("connect comes once"));
        assert!(bad("connection\nconnect refused\nsend text \"a\"").contains("nothing follows"));
        assert!(bad("connection\nend truncated").contains("only a TLS connection"));
        assert!(bad("connection\nend clean\nrecv text \"a\"").contains("sends nothing after"));
        assert!(bad("connection\nend clean\nend reset").contains("ends once"));
        assert!(bad("connection\ntls ok\nstarttls ok").contains("plain connection"));
        assert!(bad("connection\nstarttls expired\nsend text \"a\"").contains("nothing follows"));
        assert!(bad("connection\nwait 86400001").contains("milliseconds"));
        assert!(bad("connection\nfrobnicate").contains("unknown fact"));
        assert_eq!(
            bad("connection\nsend text \"a").as_str(),
            "line 3: expected one quoted string after text"
        );
        // Allowed: StartTLS makes a later truncation meaningful, and a
        // client may still write after the server ends.
        TcpFixture::parse(
            "roc-spec-io 1 tcp\nconnection\nstarttls ok\nend truncated\nsend text \"bye\"",
        )
        .unwrap();
    }

    #[test]
    fn headers() {
        assert!(
            Fixture::parse("")
                .unwrap_err()
                .to_string()
                .contains("empty")
        );
        assert!(Fixture::parse("roc-spec-io 2 tcp").is_err());
        assert!(Fixture::parse("roc-spec-io 1 udp").is_err());
        let wrong = TcpFixture::parse("roc-spec-io 1 process").unwrap_err();
        assert_eq!(
            wrong.to_string(),
            "line 1: this is a process fixture; expected tcp"
        );
    }

    #[test]
    fn reads_a_process_script() {
        let text = r#"roc-spec-io 1 process
process
arg text "--name"
arg text "a b"
arg asset "script"
arg file "notes.txt"
stdout text "one\n"
wait 100
stderr hex ff
stdin text "x"
stdin-closed
exit 3

process
start not-found
"#;
        let f = ProcessFixture::parse(text).unwrap();
        assert_eq!(
            f.runs[0].args,
            ArgsRule::Exactly(vec![
                "--name".into(),
                "a b".into(),
                SimArg::Asset("script".into()),
                SimArg::File("notes.txt".into()),
            ])
        );
        assert!(f.runs[0].reads_input());
        assert_eq!(f.runs[0].events.last().unwrap().event, ProcEvent::Exit(3));
        assert_eq!(f.runs[1].start, StartOutcome::NotFound);
        let mut again = ProcessFixture::parse(&f.to_text()).unwrap();
        let mut original = f.clone();
        again.forget_lines();
        original.forget_lines();
        assert_eq!(again, original);
        let bad = |body: &str| {
            ProcessFixture::parse(&format!("roc-spec-io 1 process\nprocess\n{body}"))
                .unwrap_err()
                .to_string()
        };
        assert!(bad("exit 0\nstdout text \"a\"").contains("nothing follows exit"));
        assert!(bad("start not-found\nstdout text \"a\"").contains("fails to start"));
        assert!(bad("no-args\narg text \"a\"").contains("not both"));
        assert!(bad("stdout text \"a\"\narg text \"a\"").contains("before the run's output"));
        assert!(bad("arg hex 00").contains("as text"));
        assert!(bad("arg asset script").contains("asset \"alias\""));
        assert!(bad("arg path \"a\"").contains("file \"name\""));
        assert!(bad("stdin-closed\nstdin text \"a\"").contains("no input follows"));
        assert!(bad("exit nine").contains("exit code"));
    }

    #[test]
    fn reads_job_inputs() {
        let text = "roc-spec-io 1 job-inputs\njob 2\nrandom hex 0102\nrandom hex 03\nnow -5\nmonotonic 7\n";
        let f = JobInputs::parse(text).unwrap();
        let job = &f.jobs[&2];
        assert_eq!(job.random, vec![vec![1, 2], vec![3]]);
        assert_eq!(job.now, vec![-5]);
        assert_eq!(job.monotonic, vec![7]);
        assert_eq!(JobInputs::parse(&f.to_text()).unwrap(), f);
        assert!(JobInputs::parse("roc-spec-io 1 job-inputs\nrandom hex 00").is_err());
        assert!(JobInputs::parse("roc-spec-io 1 job-inputs\njob 0").is_err());
        assert!(JobInputs::parse("roc-spec-io 1 job-inputs\njob 1\njob 1").is_err());
    }
}
