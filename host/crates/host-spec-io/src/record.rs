//! The recorder's rules and the fixtures it builds.
//!
//! The recorder (T2) runs a spec live and writes what crossed the wire as
//! fixtures in the format of [`crate::fixture`]. This module holds the
//! parts that need no I/O: the rule on which endpoints may be recorded,
//! and builders that turn observed events into fixtures.
//!
//! **Endpoints.** The recorder refuses any endpoint that is not loopback
//! unless it was explicitly told otherwise ([`may_record`]). A recording
//! holds whatever crossed the wire, credentials included, so it is made
//! against the test containers on `127.0.0.1`, never a real server by
//! accident.
//!
//! **Accounts.** A recorded fixture may hold only the test containers'
//! seeded accounts. No code can tell a seeded password from a real one, so
//! this is a rule for the person recording, stated where the recorder is
//! documented; [`may_record`] is the part code can enforce.
//!
//! **What is written.** Each client write becomes a `send` (consecutive
//! writes are merged, since the matcher reads the client's bytes as one
//! stream), and each receive a `recv`, keeping the segmentation the
//! server used. Real time is not written as `wait`: a replay that needs a
//! pause has one added by hand, so replays do not depend on the timing of
//! the run that recorded them.

use crate::fixture::{
    ArgsRule, ConnectOutcome, ConnectionScript, JobInputs, Line, NetEvent, ProcEvent, RunScript,
    SimArg, StartOutcome, TlsOutcome,
};
use host_net::io::EndKind;

/// Why an endpoint may not be recorded.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RecordRefusal {
    /// The endpoint is not loopback, and recording it was not allowed.
    NotLoopback { host: String },
}

impl std::fmt::Display for RecordRefusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            RecordRefusal::NotLoopback { host } => write!(
                f,
                "the recorder records only loopback endpoints; {host:?} is not one. \
                 Record against the test containers on 127.0.0.1, or allow this host explicitly"
            ),
        }
    }
}

/// Whether `host`, as the app connected to it, names the loopback
/// interface: `localhost` (any case, with or without a trailing dot), an
/// IPv4 address in `127.0.0.0/8`, or `::1` with or without brackets.
pub fn is_loopback(host: &str) -> bool {
    let host = host.strip_suffix('.').unwrap_or(host);
    if host.eq_ignore_ascii_case("localhost") {
        return true;
    }
    if matches!(host, "::1" | "[::1]") {
        return true;
    }
    let octets: Vec<&str> = host.split('.').collect();
    octets.len() == 4
        && octets[0] == "127"
        && octets.iter().all(|o| {
            !o.is_empty()
                && o.len() <= 3
                && o.bytes().all(|b| b.is_ascii_digit())
                && o.parse::<u8>().is_ok()
        })
}

/// Whether the recorder may record a connection to `host`.
/// `allow` lists the non-loopback hosts the person recording named
/// explicitly.
pub fn may_record(host: &str, allow: &[&str]) -> Result<(), RecordRefusal> {
    if is_loopback(host) || allow.iter().any(|a| a.eq_ignore_ascii_case(host)) {
        Ok(())
    } else {
        Err(RecordRefusal::NotLoopback {
            host: host.to_owned(),
        })
    }
}

/// Builds one connection's script from what was observed.
#[derive(Debug)]
pub struct ConnectionRecorder {
    script: ConnectionScript,
}

impl ConnectionRecorder {
    /// A connection opened with `connect!`, or with `connect_tls!` and
    /// this handshake outcome.
    pub fn new(tls: Option<TlsOutcome>) -> Self {
        let mut script = ConnectionScript::new(0);
        script.tls = tls;
        ConnectionRecorder { script }
    }

    /// A connect that failed.
    pub fn failed(outcome: ConnectOutcome) -> ConnectionScript {
        let mut script = ConnectionScript::new(0);
        script.connect = outcome;
        script
    }

    fn push(&mut self, event: NetEvent) {
        self.script.events.push(Line { line: 0, event });
    }

    /// The client wrote these bytes.
    pub fn client(&mut self, bytes: &[u8]) {
        if bytes.is_empty() {
            return;
        }
        if let Some(Line {
            event: NetEvent::Send(previous),
            ..
        }) = self.script.events.last_mut()
        {
            previous.extend_from_slice(bytes);
        } else {
            self.push(NetEvent::Send(bytes.to_vec()));
        }
    }

    /// A receive completed with these bytes.
    pub fn server(&mut self, bytes: &[u8]) {
        if !bytes.is_empty() {
            self.push(NetEvent::Recv(bytes.to_vec()));
        }
    }

    pub fn start_tls(&mut self, outcome: TlsOutcome) {
        self.push(NetEvent::StartTls(outcome));
    }

    pub fn end(&mut self, end: EndKind) {
        self.push(NetEvent::End(end));
    }

    pub fn finish(self) -> ConnectionScript {
        self.script
    }
}

/// Builds one process run's script from what was observed.
#[derive(Debug)]
pub struct RunRecorder {
    script: RunScript,
}

impl RunRecorder {
    /// A run started with these arguments.
    pub fn new(args: &[SimArg]) -> Self {
        let mut script = RunScript::new(0);
        script.args = ArgsRule::Exactly(args.to_vec());
        RunRecorder { script }
    }

    /// A launch with these arguments that failed to start.
    pub fn failed(args: &[SimArg], start: StartOutcome) -> RunScript {
        let mut script = RunScript::new(0);
        script.args = ArgsRule::Exactly(args.to_vec());
        script.start = start;
        script
    }

    fn push(&mut self, event: ProcEvent) {
        self.script.events.push(Line { line: 0, event });
    }

    pub fn stdout(&mut self, bytes: &[u8]) {
        if !bytes.is_empty() {
            self.push(ProcEvent::Stdout(bytes.to_vec()));
        }
    }

    pub fn stderr(&mut self, bytes: &[u8]) {
        if !bytes.is_empty() {
            self.push(ProcEvent::Stderr(bytes.to_vec()));
        }
    }

    /// The job wrote input; consecutive writes are merged.
    pub fn stdin(&mut self, bytes: &[u8]) {
        if bytes.is_empty() {
            return;
        }
        if let Some(Line {
            event: ProcEvent::Stdin(previous),
            ..
        }) = self.script.events.last_mut()
        {
            previous.extend_from_slice(bytes);
        } else {
            self.push(ProcEvent::Stdin(bytes.to_vec()));
        }
    }

    pub fn stdin_closed(&mut self) {
        self.push(ProcEvent::StdinClosed);
    }

    pub fn exit(mut self, code: i32) -> RunScript {
        self.push(ProcEvent::Exit(code));
        self.script
    }

    /// The run was killed or the recording stopped first: the script ends
    /// with no `exit`, so a replay runs until killed.
    pub fn unfinished(self) -> RunScript {
        self.script
    }
}

/// Records job-side draws as a `job-inputs` fixture.
impl JobInputs {
    pub fn record_random(&mut self, job: u64, bytes: &[u8]) {
        self.jobs
            .entry(job)
            .or_default()
            .random
            .push(bytes.to_vec());
    }

    pub fn record_now(&mut self, job: u64, now: i64) {
        self.jobs.entry(job).or_default().now.push(now);
    }

    pub fn record_monotonic(&mut self, job: u64, mono: u64) {
        self.jobs.entry(job).or_default().monotonic.push(mono);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fixture::{ProcessFixture, TcpFixture};

    #[test]
    fn loopback_names() {
        for host in [
            "localhost",
            "LOCALHOST.",
            "127.0.0.1",
            "127.1.2.3",
            "::1",
            "[::1]",
        ] {
            assert!(is_loopback(host), "{host}");
        }
        for host in [
            "example.com",
            "128.0.0.1",
            "127.0.0",
            "127.0.0.256",
            "127.0.0.1.example.com",
            "localhost.example.com",
            "::2",
            "",
        ] {
            assert!(!is_loopback(host), "{host}");
        }
    }

    #[test]
    fn the_recorder_refuses_remote_endpoints_unless_named() {
        assert_eq!(may_record("127.0.0.1", &[]), Ok(()));
        let refused = may_record("dc.corp.example", &[]).unwrap_err();
        assert!(refused.to_string().contains("only loopback"));
        assert_eq!(may_record("dc.corp.example", &["DC.corp.example"]), Ok(()));
    }

    #[test]
    fn a_recording_replays_as_a_fixture() {
        let mut rec = ConnectionRecorder::new(None);
        rec.client(b"BIND ");
        rec.client(b"cn=admin\r\n");
        rec.server(b"OK ");
        rec.server(&[0x30, 0x0c]);
        rec.end(EndKind::Clean);
        let fixture = TcpFixture {
            connections: vec![
                rec.finish(),
                ConnectionRecorder::failed(ConnectOutcome::Refused),
            ],
        };
        let text = fixture.to_text();
        assert!(
            text.contains("send text \"BIND cn=admin\\r\\n\"\n"),
            "{text}"
        );
        assert!(
            text.contains("recv text \"OK \"\nrecv hex 300c\n"),
            "{text}"
        );
        let mut again = TcpFixture::parse(&text).unwrap();
        again.forget_lines();
        assert_eq!(again, fixture);

        let mut run = RunRecorder::new(&["-n".into()]);
        run.stdout(b"out");
        run.stdin(b"a");
        run.stdin(b"b");
        run.stdin_closed();
        let fixture = ProcessFixture {
            runs: vec![
                run.exit(2),
                RunRecorder::failed(&[SimArg::Asset("x".into())], StartOutcome::NotFound),
            ],
        };
        let mut again = ProcessFixture::parse(&fixture.to_text()).unwrap();
        again.forget_lines();
        assert_eq!(again, fixture);

        let mut inputs = JobInputs::default();
        inputs.record_random(1, &[1, 2]);
        inputs.record_now(1, 5);
        assert_eq!(JobInputs::parse(&inputs.to_text()).unwrap(), inputs);
    }
}
