//! One connection's transcript: the matcher for what the client writes and
//! the pacer for what the server delivers.
//!
//! **Matching.** TCP has no message boundaries, so the client's bytes are
//! matched as one stream against the concatenation of the transcript's
//! `send` frames, however the job splits its writes. The first byte that
//! differs fails the spec, naming the fixture, the connection, the offset
//! in the client's stream and the `send` line it was checked against. The
//! client may write ahead of the server's replies (pipelining), but never
//! past a `starttls` point before it has upgraded, and never past the end
//! of the transcript.
//!
//! **Pacing.** A server event (`recv`, `wait`, `end`) becomes due once the
//! client has written every byte the transcript puts before it, and the
//! event before it has finished. A `wait` finishes its length of virtual
//! time after it became due; a `recv` and an `end` finish the moment they
//! are due. So the server's timeline depends on what the client wrote and
//! when, and never on when the client reads: a `wait 250` after a request
//! means "the reply is ready 250 ms after the request arrived".
//!
//! Server frames are delivered one at a time, each in as few pieces as the
//! reader's bound allows. Frames are never merged, so a recorded transcript
//! replays with the segmentation it was recorded with.

use crate::bytes::preview;
use crate::codes::{Mismatch, Unit};
use crate::fixture::{ConnectionScript, NetEvent, TlsOutcome};
use host_net::io::EndKind;

/// What the server is waiting for, when it has nothing to deliver now.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Until {
    /// Virtual time reaching this millisecond.
    Time(u64),
    /// The client writing this many more bytes. A job that reads here
    /// waits for a reply to a request it has not finished sending.
    Client { bytes: usize },
    /// The client calling `start_tls!`.
    ClientTls,
    /// Nothing: the transcript has no more server events, and the
    /// connection stays open until the client closes it.
    Silent,
}

/// What the server delivers next.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ServerStep {
    Bytes(Vec<u8>),
    End(EndKind),
    Pending(Until),
}

/// How a `start_tls!` goes, as far as the transcript says.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum UpgradeStep {
    /// The transcript upgrades here, with this outcome.
    Upgrade(TlsOutcome),
    /// The upgrade point is due after a server pause.
    Pending(Until),
    Mismatch(Mismatch),
}

#[derive(Clone, Debug)]
enum Server {
    Recv(Vec<u8>),
    Wait(u64),
    StartTls(TlsOutcome),
    End(EndKind),
}

#[derive(Clone, Debug)]
struct Item {
    line: usize,
    /// Client bytes that must have arrived before this event is due.
    gate: usize,
    event: Server,
}

/// A `send` frame's place in the client stream.
#[derive(Clone, Copy, Debug)]
struct Frame {
    start: usize,
    len: usize,
    line: usize,
}

#[derive(Clone, Debug)]
pub struct Transcript {
    fixture: String,
    connection: usize,
    expected: Vec<u8>,
    frames: Vec<Frame>,
    /// Client-stream offsets of the `starttls` points, in order.
    upgrade_points: Vec<(usize, usize)>,
    upgrades: usize,
    received: usize,
    /// `(cumulative client bytes, virtual time)` after each write.
    arrivals: Vec<(usize, u64)>,
    items: Vec<Item>,
    cursor: usize,
    /// Bytes of the current `recv` already delivered.
    partial: usize,
    /// When the previous server event finished.
    finished_at: u64,
    ended: bool,
    failed: bool,
}

impl Transcript {
    /// The transcript of connection `connection` (one-based) of `fixture`,
    /// starting at virtual time `start`: when the connect was answered.
    pub fn new(fixture: &str, connection: usize, script: &ConnectionScript, start: u64) -> Self {
        let mut expected = Vec::new();
        let mut frames = Vec::new();
        let mut upgrade_points = Vec::new();
        let mut items = Vec::new();
        for entry in &script.events {
            let gate = expected.len();
            let event = match &entry.event {
                NetEvent::Send(bytes) => {
                    frames.push(Frame {
                        start: gate,
                        len: bytes.len(),
                        line: entry.line,
                    });
                    expected.extend_from_slice(bytes);
                    continue;
                }
                NetEvent::Recv(bytes) => Server::Recv(bytes.clone()),
                NetEvent::Wait(ms) => Server::Wait(*ms),
                NetEvent::StartTls(outcome) => {
                    upgrade_points.push((gate, entry.line));
                    Server::StartTls(*outcome)
                }
                NetEvent::End(end) => Server::End(*end),
            };
            items.push(Item {
                line: entry.line,
                gate,
                event,
            });
        }
        Transcript {
            fixture: fixture.to_owned(),
            connection,
            expected,
            frames,
            upgrade_points,
            upgrades: 0,
            received: 0,
            arrivals: Vec::new(),
            items,
            cursor: 0,
            partial: 0,
            finished_at: start,
            ended: false,
            failed: false,
        }
    }

    fn mismatch(&mut self, offset: Option<usize>, line: Option<usize>, detail: String) -> Mismatch {
        self.failed = true;
        Mismatch {
            fixture: self.fixture.clone(),
            unit: Unit::Connection(self.connection),
            offset,
            line,
            detail,
        }
    }

    /// The `send` line that holds client byte `offset`.
    fn frame_line(&self, offset: usize) -> Option<usize> {
        self.frames
            .iter()
            .find(|f| offset >= f.start && offset < f.start + f.len)
            .map(|f| f.line)
    }

    /// Client bytes matched so far.
    pub fn received(&self) -> usize {
        self.received
    }

    /// Whether a mismatch has ended the transcript.
    pub fn failed(&self) -> bool {
        self.failed
    }

    /// Whether every scripted client byte arrived and every server event
    /// was delivered.
    pub fn finished(&self) -> bool {
        self.received == self.expected.len() && self.cursor == self.items.len()
    }

    /// The client wrote these bytes at virtual time `now`. The bytes before
    /// the first that does not match are taken; the rest are not.
    pub fn on_client(&mut self, bytes: &[u8], now: u64) -> Result<(), Mismatch> {
        if self.failed {
            return Err(self.mismatch(None, None, "the transcript already failed".into()));
        }
        let (limit, point_line) = match self.upgrade_points.get(self.upgrades) {
            Some(&(point, line)) => (point, Some(line)),
            None => (self.expected.len(), None),
        };
        for (i, &got) in bytes.iter().enumerate() {
            let offset = self.received;
            if offset >= limit {
                let rest = &bytes[i..];
                let detail = match point_line {
                    Some(_) => format!(
                        "the client wrote {} before start_tls!: {}",
                        plural(rest.len()),
                        preview(rest, 16)
                    ),
                    None => format!(
                        "the client wrote {} past the end of the transcript: {}",
                        plural(rest.len()),
                        preview(rest, 16)
                    ),
                };
                return Err(self.mismatch(Some(offset), point_line, detail));
            }
            let want = self.expected[offset];
            if got != want {
                let line = self.frame_line(offset);
                let end = (offset + 16).min(limit);
                let detail = format!(
                    "expected {}, got {}",
                    preview(&self.expected[offset..end], 16),
                    preview(&bytes[i..], 16)
                );
                self.arrivals.push((self.received, now));
                return Err(self.mismatch(Some(offset), line, detail));
            }
            self.received += 1;
        }
        self.arrivals.push((self.received, now));
        Ok(())
    }

    /// When the client's stream reached `gate` bytes, if it has.
    fn gate_time(&self, gate: usize, start: u64) -> Option<u64> {
        if gate == 0 {
            return Some(start);
        }
        self.arrivals
            .iter()
            .find(|(count, _)| *count >= gate)
            .map(|&(_, at)| at)
    }

    /// When the current server event became due, or what it waits for.
    fn due(&self) -> Result<u64, Until> {
        let Some(item) = self.items.get(self.cursor) else {
            return Err(Until::Silent);
        };
        if self.received < item.gate {
            return Err(Until::Client {
                bytes: item.gate - self.received,
            });
        }
        let gate_time = self
            .gate_time(item.gate, self.finished_at)
            .unwrap_or(self.finished_at);
        Ok(self.finished_at.max(gate_time))
    }

    /// Finishes every `wait` that has elapsed by `now`.
    fn settle(&mut self, now: u64) -> Result<(), Until> {
        loop {
            let due = self.due()?;
            match self.items[self.cursor].event {
                Server::Wait(ms) => {
                    let done = due.saturating_add(ms);
                    if now < done {
                        return Err(Until::Time(done));
                    }
                    self.finished_at = done;
                    self.cursor += 1;
                }
                _ if now < due => return Err(Until::Time(due)),
                _ => return Ok(()),
            }
        }
    }

    /// What the server delivers to a receive of at most `max` bytes at
    /// virtual time `now`.
    pub fn next_server(&mut self, now: u64, max: usize) -> ServerStep {
        if self.failed || self.ended {
            return ServerStep::Pending(Until::Silent);
        }
        if let Err(until) = self.settle(now) {
            return ServerStep::Pending(until);
        }
        let due = self.due().expect("settle found a due event");
        let item = &self.items[self.cursor];
        match &item.event {
            Server::Recv(bytes) => {
                let rest = &bytes[self.partial..];
                let take = rest.len().min(max.max(1));
                let chunk = rest[..take].to_vec();
                self.partial += take;
                if self.partial == bytes.len() {
                    self.partial = 0;
                    self.finished_at = due;
                    self.cursor += 1;
                }
                ServerStep::Bytes(chunk)
            }
            Server::End(end) => {
                let end = *end;
                self.finished_at = due;
                self.cursor += 1;
                self.ended = true;
                ServerStep::End(end)
            }
            Server::StartTls(_) => ServerStep::Pending(Until::ClientTls),
            Server::Wait(_) => unreachable!("settle finishes waits"),
        }
    }

    /// The client calls `start_tls!` at virtual time `now`, with nothing
    /// unread (the caller checked the StartTLS guard first).
    pub fn on_start_tls(&mut self, now: u64) -> UpgradeStep {
        if self.failed {
            let m = self.mismatch(None, None, "the transcript already failed".into());
            return UpgradeStep::Mismatch(m);
        }
        let next_point = self.upgrade_points.get(self.upgrades).copied();
        match self.settle(now) {
            Ok(()) => {}
            Err(Until::Time(at)) if next_point.is_some_and(|(p, _)| p == self.received) => {
                return UpgradeStep::Pending(Until::Time(at));
            }
            Err(_) => {}
        }
        let current = self.items.get(self.cursor);
        match (current, next_point) {
            (Some(item), _)
                if matches!(item.event, Server::StartTls(_)) && self.received == item.gate =>
            {
                let Server::StartTls(outcome) = item.event else {
                    unreachable!()
                };
                self.cursor += 1;
                self.upgrades += 1;
                self.finished_at = self.finished_at.max(now);
                UpgradeStep::Upgrade(outcome)
            }
            (_, Some((point, line))) if self.received < point => {
                let detail = format!(
                    "start_tls! was called before the client wrote {} the transcript puts first",
                    plural(point - self.received)
                );
                UpgradeStep::Mismatch(self.mismatch(Some(self.received), Some(line), detail))
            }
            (Some(item), Some((_, line))) => {
                let detail = format!(
                    "start_tls! was called before the server event at line {} was delivered and read",
                    item.line
                );
                UpgradeStep::Mismatch(self.mismatch(Some(self.received), Some(line), detail))
            }
            _ => {
                let detail =
                    "start_tls! was called, but the transcript has no starttls here".into();
                UpgradeStep::Mismatch(self.mismatch(Some(self.received), None, detail))
            }
        }
    }
}

fn plural(n: usize) -> String {
    if n == 1 {
        "1 byte".into()
    } else {
        format!("{n} bytes")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fixture::TcpFixture;

    fn transcript(body: &str) -> Transcript {
        let f = TcpFixture::parse(&format!("roc-spec-io 1 tcp\nconnection\n{body}")).unwrap();
        Transcript::new("t.tcp", 1, &f.connections[0], 0)
    }

    #[test]
    fn client_bytes_match_as_a_stream() {
        let mut t = transcript("send text \"HELLO\"\nsend text \"WORLD\"\nrecv text \"OK\"");
        assert_eq!(
            t.next_server(0, 64),
            ServerStep::Pending(Until::Client { bytes: 10 })
        );
        t.on_client(b"HEL", 0).unwrap();
        t.on_client(b"LOWOR", 0).unwrap();
        assert_eq!(
            t.next_server(0, 64),
            ServerStep::Pending(Until::Client { bytes: 2 })
        );
        t.on_client(b"LD", 0).unwrap();
        assert_eq!(t.next_server(0, 64), ServerStep::Bytes(b"OK".to_vec()));
        assert_eq!(t.next_server(0, 64), ServerStep::Pending(Until::Silent));
        assert!(t.finished());
    }

    #[test]
    fn a_differing_byte_names_its_offset_and_line() {
        let mut t = transcript("send text \"HELLO\"\nsend text \"WORLD\"");
        t.on_client(b"HELLOWO", 0).unwrap();
        let m = t.on_client(b"rLD", 0).unwrap_err();
        assert_eq!(m.offset, Some(7));
        assert_eq!(m.line, Some(4));
        assert_eq!(
            m.to_string(),
            "t.tcp: connection 1, byte 7 (line 4): expected 52 4c 44, got 72 4c 44"
        );
        assert!(t.failed());
    }

    #[test]
    fn writing_past_the_end_fails() {
        let mut t = transcript("send text \"A\"");
        let m = t.on_client(b"AB", 0).unwrap_err();
        assert_eq!(m.offset, Some(1));
        assert!(m.detail.contains("past the end"));
        assert_eq!(t.received(), 1);
    }

    #[test]
    fn waits_run_from_the_request_not_from_the_read() {
        let mut t = transcript("send text \"Q\"\nwait 250\nrecv text \"R\"\nwait 100\nend clean");
        assert_eq!(
            t.next_server(500, 8),
            ServerStep::Pending(Until::Client { bytes: 1 })
        );
        t.on_client(b"Q", 1_000).unwrap();
        assert_eq!(
            t.next_server(1_000, 8),
            ServerStep::Pending(Until::Time(1_250))
        );
        assert_eq!(
            t.next_server(1_249, 8),
            ServerStep::Pending(Until::Time(1_250))
        );
        // Read late: the reply was ready at 1250, so the end is at 1350.
        assert_eq!(t.next_server(2_000, 8), ServerStep::Bytes(b"R".to_vec()));
        assert_eq!(t.next_server(2_000, 8), ServerStep::End(EndKind::Clean));
        assert_eq!(t.next_server(2_000, 8), ServerStep::Pending(Until::Silent));
    }

    #[test]
    fn a_frame_is_split_only_by_the_read_bound() {
        let mut t = transcript("recv text \"abcdef\"\nrecv text \"gh\"");
        assert_eq!(t.next_server(0, 4), ServerStep::Bytes(b"abcd".to_vec()));
        assert_eq!(t.next_server(0, 64), ServerStep::Bytes(b"ef".to_vec()));
        assert_eq!(t.next_server(0, 64), ServerStep::Bytes(b"gh".to_vec()));
    }

    #[test]
    fn starttls_is_a_fence_for_the_client() {
        let mut t = transcript(
            "send text \"STARTTLS\\r\\n\"\nrecv text \"220 go\\r\\n\"\nstarttls ok\nsend text \"secret\"",
        );
        t.on_client(b"STARTTLS\r\n", 0).unwrap();
        let mut early = t.clone();
        let m = early.on_client(b"s", 0).unwrap_err();
        assert!(m.detail.contains("before start_tls!"), "{m}");
        assert_eq!(m.line, Some(5));
        // Upgrading before the server's reply was read is a mismatch.
        let mut hasty = t.clone();
        assert!(matches!(hasty.on_start_tls(0), UpgradeStep::Mismatch(_)));
        assert_eq!(
            t.next_server(0, 64),
            ServerStep::Bytes(b"220 go\r\n".to_vec())
        );
        assert_eq!(t.next_server(0, 64), ServerStep::Pending(Until::ClientTls));
        assert_eq!(t.on_start_tls(0), UpgradeStep::Upgrade(TlsOutcome::Ok));
        t.on_client(b"secret", 0).unwrap();
        assert!(t.finished());
    }

    #[test]
    fn starttls_where_the_transcript_has_none_fails() {
        let mut t = transcript("send text \"A\"");
        t.on_client(b"A", 0).unwrap();
        let UpgradeStep::Mismatch(m) = t.on_start_tls(0) else {
            panic!("expected a mismatch")
        };
        assert!(m.detail.contains("no starttls"));
    }

    #[test]
    fn a_pause_before_the_upgrade_point_delays_it() {
        let mut t = transcript("wait 40\nstarttls ok");
        assert_eq!(t.on_start_tls(10), UpgradeStep::Pending(Until::Time(40)));
        assert_eq!(t.on_start_tls(40), UpgradeStep::Upgrade(TlsOutcome::Ok));
    }
}
