//! Reading and writing a connection in bounded pieces.
//!
//! The read side holds plaintext the connection has received and the job
//! has not taken: bytes from the socket on a plain connection, or decrypted
//! bytes on a TLS one. One read is bounded ([`READ_LIMIT`]); asking for more
//! is answered as [`IoFailure::TooLarge`] before any I/O. The write side
//! splits a large write into chunks and checks for a stop between them.
//!
//! Both are byte-in, decisions-out: the shell does the socket calls the
//! core asks for and reports what happened.

use std::collections::VecDeque;

/// The most one `read!` may ask for, and the longest line `lines` returns.
pub const READ_LIMIT: usize = 1024 * 1024;

/// The most one socket send carries. A larger write is sent in chunks, with
/// a stop check between them.
pub const WRITE_CHUNK: usize = 64 * 1024;

/// How a connection's input ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EndKind {
    /// The peer ended cleanly: a TCP FIN on a plain connection, or a TLS
    /// `close_notify`.
    Clean,
    /// A TLS peer's TCP stream ended with no `close_notify`. What arrived
    /// may be cut short, and an attacker can cause this, so it is not a
    /// clean end.
    Truncated,
    /// The connection was reset.
    Reset,
}

/// A failed read or write, as the job sees it (`Tcp.IoError`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IoFailure {
    /// The peer ended cleanly; nothing more will arrive.
    Closed,
    Truncated,
    Reset,
    TimedOut,
    TooLarge {
        limit: usize,
    },
    /// The operating system's error code.
    Unavailable(u32),
}

impl From<EndKind> for IoFailure {
    fn from(end: EndKind) -> Self {
        match end {
            EndKind::Clean => IoFailure::Closed,
            EndKind::Truncated => IoFailure::Truncated,
            EndKind::Reset => IoFailure::Reset,
        }
    }
}

/// What a read gets.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ReadStep {
    /// Bytes for the job, never empty and never more than it asked for.
    Bytes(Vec<u8>),
    /// Nothing is buffered: the shell receives up to `max` bytes, reports
    /// them with [`Inbound::on_received`], and asks again.
    Receive {
        max: usize,
    },
    Failed(IoFailure),
}

/// What a line read gets.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum LineStep {
    /// One line, without its `\n` or `\r\n`. The last line of a stream
    /// that ends cleanly without a newline is returned too.
    Line(Vec<u8>),
    Receive {
        max: usize,
    },
    Failed(IoFailure),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum InputState {
    Open,
    Ended(EndKind),
    Failed(u32),
}

/// Plaintext received and not yet taken.
#[derive(Debug)]
pub struct Inbound {
    bytes: VecDeque<u8>,
    state: InputState,
    limit: usize,
}

impl Default for Inbound {
    fn default() -> Self {
        Inbound::new(READ_LIMIT)
    }
}

impl Inbound {
    pub fn new(limit: usize) -> Self {
        Inbound {
            bytes: VecDeque::new(),
            state: InputState::Open,
            limit,
        }
    }

    pub fn limit(&self) -> usize {
        self.limit
    }

    /// Bytes received and not yet taken. StartTLS refuses while this is
    /// not zero.
    pub fn buffered(&self) -> usize {
        self.bytes.len()
    }

    /// Whether the input has ended or failed.
    pub fn is_finished(&self) -> bool {
        self.state != InputState::Open
    }

    /// The end, if the input ended.
    pub fn end(&self) -> Option<EndKind> {
        match self.state {
            InputState::Ended(end) => Some(end),
            _ => None,
        }
    }

    /// Bytes arrived. A TLS connection's decrypted bytes may be more than
    /// was asked for (a whole record); they stay buffered for the next read.
    pub fn on_received(&mut self, bytes: &[u8]) {
        if self.state == InputState::Open {
            self.bytes.extend(bytes);
        }
    }

    /// The input ended. The first end is kept.
    pub fn on_end(&mut self, end: EndKind) {
        if self.state == InputState::Open {
            self.state = InputState::Ended(end);
        }
    }

    /// The receive failed with this Windows error.
    pub fn on_failed(&mut self, code: u32) {
        if self.state == InputState::Open {
            self.state = InputState::Failed(code);
        }
    }

    fn failure(&self) -> Option<IoFailure> {
        match self.state {
            InputState::Open => None,
            InputState::Ended(end) => Some(end.into()),
            InputState::Failed(code) => Some(IoFailure::Unavailable(code)),
        }
    }

    /// `read!(n)`: up to `n` bytes, at least one. Asking for more than the
    /// limit is `TooLarge` and does nothing; asking for zero returns
    /// nothing at once.
    pub fn read(&mut self, n: u64) -> ReadStep {
        let limit = self.limit;
        let n = match usize::try_from(n) {
            Ok(n) if n <= limit => n,
            _ => return ReadStep::Failed(IoFailure::TooLarge { limit }),
        };
        if n == 0 {
            return ReadStep::Bytes(Vec::new());
        }
        if !self.bytes.is_empty() {
            let take = n.min(self.bytes.len());
            return ReadStep::Bytes(self.bytes.drain(..take).collect());
        }
        match self.failure() {
            Some(failure) => ReadStep::Failed(failure),
            None => ReadStep::Receive { max: n },
        }
    }

    /// The next line. A line longer than the limit is `TooLarge`: the
    /// connection cannot be read by lines past it, since the line's end
    /// was never found.
    pub fn read_line(&mut self) -> LineStep {
        let limit = self.limit;
        let scan = self.bytes.len().min(limit + 1);
        if let Some(at) = self.bytes.range(..scan).position(|&b| b == b'\n') {
            let mut line: Vec<u8> = self.bytes.drain(..=at).collect();
            line.pop();
            if line.last() == Some(&b'\r') {
                line.pop();
            }
            return LineStep::Line(line);
        }
        if self.bytes.len() > limit {
            return LineStep::Failed(IoFailure::TooLarge { limit });
        }
        match self.failure() {
            Some(IoFailure::Closed) if !self.bytes.is_empty() => {
                LineStep::Line(self.bytes.drain(..).collect())
            }
            Some(failure) => LineStep::Failed(failure),
            None => LineStep::Receive {
                max: limit + 1 - self.bytes.len(),
            },
        }
    }
}

/// What to do next with a write.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WriteStep {
    /// Send `bytes[start..end]` and report it with [`Outbound::on_sent`].
    Send { start: usize, end: usize },
    /// A send is in flight; wait for its completion.
    Wait,
    /// Every byte was sent.
    Done,
    /// The job was stopped between chunks. `sent` bytes went out; the
    /// connection's state is unknown and it is closed.
    Stopped { sent: usize },
}

/// A contract violation by the shell.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WriteError {
    NoSendInFlight,
    Overrun { asked: usize, sent: usize },
}

/// One `write!`, sent in chunks.
#[derive(Debug)]
pub struct Outbound {
    len: usize,
    sent: usize,
    in_flight: Option<usize>,
    chunk: usize,
}

impl Outbound {
    pub fn new(len: usize) -> Self {
        Outbound::with_chunk(len, WRITE_CHUNK)
    }

    pub fn with_chunk(len: usize, chunk: usize) -> Self {
        assert!(chunk > 0, "a chunk holds at least one byte");
        Outbound {
            len,
            sent: 0,
            in_flight: None,
            chunk,
        }
    }

    pub fn sent(&self) -> usize {
        self.sent
    }

    /// The next step. `stop` is whether the job has been asked to stop; it
    /// is checked before each chunk, never in the middle of one.
    pub fn next(&mut self, stop: bool) -> WriteStep {
        if self.in_flight.is_some() {
            return WriteStep::Wait;
        }
        if self.sent == self.len {
            return WriteStep::Done;
        }
        if stop {
            return WriteStep::Stopped { sent: self.sent };
        }
        let end = self.len.min(self.sent + self.chunk);
        self.in_flight = Some(end - self.sent);
        WriteStep::Send {
            start: self.sent,
            end,
        }
    }

    /// The send in flight completed with `n` bytes, which may be fewer
    /// than asked; the rest goes in the next step.
    pub fn on_sent(&mut self, n: usize) -> Result<(), WriteError> {
        let asked = self.in_flight.ok_or(WriteError::NoSendInFlight)?;
        if n > asked {
            return Err(WriteError::Overrun { asked, sent: n });
        }
        self.in_flight = None;
        self.sent += n;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_read_past_the_limit_is_too_large() {
        let mut inbound = Inbound::default();
        assert_eq!(
            inbound.read(READ_LIMIT as u64 + 1),
            ReadStep::Failed(IoFailure::TooLarge { limit: READ_LIMIT })
        );
        assert_eq!(
            inbound.read(u64::MAX),
            ReadStep::Failed(IoFailure::TooLarge { limit: READ_LIMIT })
        );
        assert_eq!(
            inbound.read(READ_LIMIT as u64),
            ReadStep::Receive { max: READ_LIMIT }
        );
    }

    #[test]
    fn a_record_larger_than_the_read_stays_buffered() {
        let mut inbound = Inbound::new(16);
        assert_eq!(inbound.read(4), ReadStep::Receive { max: 4 });
        inbound.on_received(b"0123456789");
        assert_eq!(inbound.read(4), ReadStep::Bytes(b"0123".to_vec()));
        assert_eq!(inbound.buffered(), 6);
        inbound.on_end(EndKind::Truncated);
        assert_eq!(inbound.read(16), ReadStep::Bytes(b"456789".to_vec()));
        assert_eq!(inbound.read(16), ReadStep::Failed(IoFailure::Truncated));
    }

    #[test]
    fn lines() {
        let mut inbound = Inbound::new(8);
        inbound.on_received(b"ab\r\ncd\n\nlast");
        assert_eq!(inbound.read_line(), LineStep::Line(b"ab".to_vec()));
        assert_eq!(inbound.read_line(), LineStep::Line(b"cd".to_vec()));
        assert_eq!(inbound.read_line(), LineStep::Line(Vec::new()));
        assert_eq!(inbound.read_line(), LineStep::Receive { max: 5 });
        inbound.on_end(EndKind::Clean);
        assert_eq!(inbound.read_line(), LineStep::Line(b"last".to_vec()));
        assert_eq!(inbound.read_line(), LineStep::Failed(IoFailure::Closed));
    }

    #[test]
    fn a_truncated_last_line_is_not_returned_as_whole() {
        let mut inbound = Inbound::new(8);
        inbound.on_received(b"part");
        inbound.on_end(EndKind::Truncated);
        assert_eq!(inbound.read_line(), LineStep::Failed(IoFailure::Truncated));
    }

    #[test]
    fn a_line_longer_than_the_limit_is_too_large() {
        let mut inbound = Inbound::new(4);
        inbound.on_received(b"1234");
        assert_eq!(inbound.read_line(), LineStep::Receive { max: 1 });
        inbound.on_received(b"\n");
        assert_eq!(inbound.read_line(), LineStep::Line(b"1234".to_vec()));
        inbound.on_received(b"12345");
        assert_eq!(
            inbound.read_line(),
            LineStep::Failed(IoFailure::TooLarge { limit: 4 })
        );
    }

    #[test]
    fn writes_are_chunked_and_stop_between_chunks() {
        let mut out = Outbound::with_chunk(10, 4);
        assert_eq!(out.next(false), WriteStep::Send { start: 0, end: 4 });
        assert_eq!(out.next(true), WriteStep::Wait, "no stop mid-chunk");
        out.on_sent(3).unwrap();
        assert_eq!(out.next(false), WriteStep::Send { start: 3, end: 7 });
        out.on_sent(4).unwrap();
        assert_eq!(out.next(true), WriteStep::Stopped { sent: 7 });
        assert_eq!(out.next(false), WriteStep::Send { start: 7, end: 10 });
        out.on_sent(3).unwrap();
        assert_eq!(out.next(true), WriteStep::Done);
        assert_eq!(out.on_sent(1), Err(WriteError::NoSendInFlight));
    }

    #[test]
    fn an_empty_write_is_done_at_once() {
        assert_eq!(Outbound::new(0).next(false), WriteStep::Done);
    }
}
