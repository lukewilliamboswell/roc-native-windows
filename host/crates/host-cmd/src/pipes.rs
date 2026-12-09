//! The two bounded buffers between a child's output pipes and a job.
//!
//! The host drains a child's stdout and stderr independently, each into a
//! bounded buffer, whether or not the job is reading. While a buffer has room
//! the shell keeps one read posted on that pipe; when it is full the shell
//! posts none, the OS pipe fills, and the child waits in its write. That is
//! the backpressure, and the only place a child can be made to wait.
//!
//! A job reads one stream at a time. With [`Stderr::Pipe`], a child that
//! writes more error output than the stderr buffer holds, to a job reading
//! only stdout, stalls: the stderr buffer is full, the child is blocked
//! writing stderr, and no stdout arrives. [`Stderr::Discard`] and
//! [`Stderr::MergeStdout`] exist for that caller: they give the child no
//! separate stderr pipe at all, so it cannot stall on one.
//!
//! [`Consumer::Collect`] is `output!`: both buffers grow to the output limit
//! and the child is never paused; output past the limit is a typed failure.
//!
//! Each transition is named as the property tests name it: `next_read`
//! (the shell posts a read), `on_read`, `on_end`, `on_failed` (a read
//! completes), `take` (the job reads).

use std::collections::VecDeque;

/// What happens to the child's error output. The default keeps it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Stderr {
    /// Its own pipe and buffer, read as `Process.stderr`.
    #[default]
    Pipe,
    /// The NUL device. Nothing is read and nothing can stall.
    Discard,
    /// The same pipe as stdout, so the two interleave as the child wrote
    /// them.
    MergeStdout,
}

/// What the shell gives the child as its standard error handle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StderrTarget {
    /// The write end of a pipe of its own.
    OwnPipe,
    /// The NUL device, opened for writing.
    NulDevice,
    /// The write end of the stdout pipe.
    StdoutPipe,
}

impl Stderr {
    pub fn target(self) -> StderrTarget {
        match self {
            Stderr::Pipe => StderrTarget::OwnPipe,
            Stderr::Discard => StderrTarget::NulDevice,
            Stderr::MergeStdout => StderrTarget::StdoutPipe,
        }
    }
}

/// One of the child's two output streams.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stream {
    Stdout,
    Stderr,
}

/// How the job consumes the output.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Consumer {
    /// `spawn!`: the job reads as output arrives. Each buffer holds at most
    /// `capacity` bytes; a full buffer pauses the child.
    Stream { capacity: usize },
    /// `output!`: everything is kept until the child ends, up to `limit`
    /// bytes per stream. More than that is [`Taken::TooLarge`].
    Collect { limit: usize },
}

/// The most the shell reads from a pipe in one call.
pub const READ_CHUNK: usize = 64 * 1024;

/// The default buffer for a streamed pipe.
pub const STREAM_CAPACITY: usize = 1024 * 1024;

/// What a job's read gets.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Taken {
    /// Bytes, in the order the child wrote them; never empty.
    Bytes(Vec<u8>),
    /// Nothing yet. The job waits for the next `on_read` or `on_end`.
    Wait,
    /// The child closed the stream and every byte has been taken.
    End,
    /// The child wrote more than the `Collect` limit. The shell ends the
    /// child; the job answers `TooLarge { limit }`.
    TooLarge { limit: usize },
    /// Reading the pipe failed with this Windows error.
    Failed(u32),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Status {
    Open,
    Ended,
    Overflowed,
    Failed(u32),
}

#[derive(Debug)]
struct Buffer {
    bytes: VecDeque<u8>,
    status: Status,
    /// The size of the read the shell has posted, if one is outstanding.
    posted: Option<usize>,
}

impl Buffer {
    fn new() -> Self {
        Buffer {
            bytes: VecDeque::new(),
            status: Status::Open,
            posted: None,
        }
    }
}

/// A contract violation by the shell. The core's state is unchanged.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PipeError {
    /// The stream has no pipe of its own (`Discard` or `MergeStdout`).
    NotPiped,
    /// A completion arrived for a stream with no posted read.
    NoReadPosted,
    /// A read completed with more bytes than were asked for.
    Overrun { asked: usize, got: usize },
}

/// The two output buffers of one child.
#[derive(Debug)]
pub struct Pipes {
    consumer: Consumer,
    stderr: Stderr,
    out: Buffer,
    err: Option<Buffer>,
}

impl Pipes {
    pub fn new(consumer: Consumer, stderr: Stderr) -> Self {
        Pipes {
            consumer,
            stderr,
            out: Buffer::new(),
            err: (stderr == Stderr::Pipe).then(Buffer::new),
        }
    }

    pub fn stderr(&self) -> Stderr {
        self.stderr
    }

    fn buffer(&self, stream: Stream) -> Option<&Buffer> {
        match stream {
            Stream::Stdout => Some(&self.out),
            Stream::Stderr => self.err.as_ref(),
        }
    }

    fn buffer_mut(&mut self, stream: Stream) -> Result<&mut Buffer, PipeError> {
        match stream {
            Stream::Stdout => Ok(&mut self.out),
            Stream::Stderr => self.err.as_mut().ok_or(PipeError::NotPiped),
        }
    }

    /// Bytes buffered and not yet taken.
    pub fn buffered(&self, stream: Stream) -> usize {
        self.buffer(stream).map_or(0, |b| b.bytes.len())
    }

    /// The read the shell should post on this stream's pipe now, if any, and
    /// how many bytes to ask for. Calling it records the read as posted, so
    /// the shell calls it after every transition and posts what it returns.
    ///
    /// None means: a read is already posted, the stream has ended or failed,
    /// it has no pipe, or (streaming) its buffer is full, which leaves the
    /// child to wait.
    pub fn next_read(&mut self, stream: Stream) -> Option<usize> {
        let consumer = self.consumer;
        let buffer = self.buffer_mut(stream).ok()?;
        if buffer.posted.is_some() || buffer.status != Status::Open {
            return None;
        }
        let room = match consumer {
            Consumer::Stream { capacity } => capacity.saturating_sub(buffer.bytes.len()),
            // One byte past the limit is enough to know it was passed, and
            // a collecting child is never paused.
            Consumer::Collect { limit } => (limit + 1).saturating_sub(buffer.bytes.len()),
        };
        let ask = room.min(READ_CHUNK);
        if ask == 0 {
            return None;
        }
        buffer.posted = Some(ask);
        Some(ask)
    }

    /// A posted read completed with these bytes (at least one).
    pub fn on_read(&mut self, stream: Stream, bytes: &[u8]) -> Result<(), PipeError> {
        let consumer = self.consumer;
        let buffer = self.buffer_mut(stream)?;
        let asked = buffer.posted.ok_or(PipeError::NoReadPosted)?;
        if bytes.len() > asked {
            return Err(PipeError::Overrun {
                asked,
                got: bytes.len(),
            });
        }
        buffer.posted = None;
        if bytes.is_empty() {
            return Ok(());
        }
        buffer.bytes.extend(bytes);
        if let Consumer::Collect { limit } = consumer
            && buffer.bytes.len() > limit
        {
            buffer.status = Status::Overflowed;
            buffer.bytes.clear();
        }
        Ok(())
    }

    /// The posted read ended because the child closed its end of the pipe
    /// (`ERROR_BROKEN_PIPE`).
    pub fn on_end(&mut self, stream: Stream) -> Result<(), PipeError> {
        let buffer = self.buffer_mut(stream)?;
        buffer.posted.ok_or(PipeError::NoReadPosted)?;
        buffer.posted = None;
        if buffer.status == Status::Open {
            buffer.status = Status::Ended;
        }
        Ok(())
    }

    /// The posted read failed with this Windows error.
    pub fn on_failed(&mut self, stream: Stream, code: u32) -> Result<(), PipeError> {
        let buffer = self.buffer_mut(stream)?;
        buffer.posted.ok_or(PipeError::NoReadPosted)?;
        buffer.posted = None;
        if buffer.status == Status::Open {
            buffer.status = Status::Failed(code);
        }
        Ok(())
    }

    /// The job reads up to `max` bytes (at least one) from a stream.
    ///
    /// A streamed job may take at any time. A collecting job takes after
    /// both streams have ended; before that it gets [`Taken::Wait`].
    pub fn take(&mut self, stream: Stream, max: usize) -> Taken {
        let consumer = self.consumer;
        let collect_waiting = matches!(consumer, Consumer::Collect { .. }) && !self.all_settled();
        let Ok(buffer) = self.buffer_mut(stream) else {
            return Taken::End;
        };
        if let Status::Overflowed = buffer.status {
            let Consumer::Collect { limit } = consumer else {
                unreachable!("only a collecting pipe overflows")
            };
            return Taken::TooLarge { limit };
        }
        if collect_waiting {
            return Taken::Wait;
        }
        if !buffer.bytes.is_empty() && max > 0 {
            let n = max.min(buffer.bytes.len());
            return Taken::Bytes(buffer.bytes.drain(..n).collect());
        }
        match buffer.status {
            Status::Open => Taken::Wait,
            Status::Ended => Taken::End,
            Status::Failed(code) => Taken::Failed(code),
            Status::Overflowed => unreachable!("handled above"),
        }
    }

    /// Whether [`Pipes::take`] on `stream` would answer something other than
    /// [`Taken::Wait`]: what the shell checks, without taking, before it
    /// parks a job that reads.
    pub fn readable(&self, stream: Stream) -> bool {
        let Some(buffer) = self.buffer(stream) else {
            return true;
        };
        if buffer.status == Status::Overflowed {
            return true;
        }
        if matches!(self.consumer, Consumer::Collect { .. }) {
            return self.all_settled();
        }
        !buffer.bytes.is_empty() || buffer.status != Status::Open
    }

    /// Whether a collected stream passed its limit. The shell then ends the
    /// child at once: `output!` fails whatever the other stream does.
    pub fn overflowed(&self) -> bool {
        [Some(&self.out), self.err.as_ref()]
            .into_iter()
            .flatten()
            .any(|b| b.status == Status::Overflowed)
    }

    /// Every piped stream has stopped producing: ended, failed or overflowed.
    pub fn all_settled(&self) -> bool {
        [Some(&self.out), self.err.as_ref()]
            .into_iter()
            .flatten()
            .all(|b| b.status != Status::Open)
    }

    /// A streamed pipe whose buffer is full while the child may still write:
    /// the child can be waiting on it. The observatory shows this, and it is
    /// the stall `Stderr::Pipe` documents for a job reading only stdout.
    pub fn paused(&self) -> Option<Stream> {
        let Consumer::Stream { capacity } = self.consumer else {
            return None;
        };
        [
            (Stream::Stdout, Some(&self.out)),
            (Stream::Stderr, self.err.as_ref()),
        ]
        .into_iter()
        .find_map(|(stream, b)| {
            let b = b?;
            (b.status == Status::Open && b.posted.is_none() && b.bytes.len() >= capacity)
                .then_some(stream)
        })
    }

    /// Whether a read is posted on this stream. The shell must not release
    /// the pipe's buffers while one is, until its completion arrives.
    pub fn read_posted(&self, stream: Stream) -> bool {
        self.buffer(stream).is_some_and(|b| b.posted.is_some())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn drain_all(p: &mut Pipes, s: Stream) -> Vec<u8> {
        let mut got = Vec::new();
        while let Taken::Bytes(b) = p.take(s, usize::MAX) {
            got.extend(b);
        }
        got
    }

    #[test]
    fn stderr_targets() {
        assert_eq!(Stderr::default().target(), StderrTarget::OwnPipe);
        assert_eq!(Stderr::Discard.target(), StderrTarget::NulDevice);
        assert_eq!(Stderr::MergeStdout.target(), StderrTarget::StdoutPipe);
    }

    #[test]
    fn a_full_stream_buffer_stops_reading_until_the_job_takes() {
        let mut p = Pipes::new(Consumer::Stream { capacity: 4 }, Stderr::Pipe);
        assert_eq!(p.next_read(Stream::Stderr), Some(4));
        assert_eq!(p.next_read(Stream::Stderr), None, "one read at a time");
        p.on_read(Stream::Stderr, b"abcd").unwrap();
        assert_eq!(p.next_read(Stream::Stderr), None);
        assert_eq!(p.paused(), Some(Stream::Stderr));
        assert_eq!(p.take(Stream::Stderr, 3), Taken::Bytes(b"abc".to_vec()));
        assert_eq!(p.paused(), None);
        assert_eq!(p.next_read(Stream::Stderr), Some(3));
    }

    #[test]
    fn end_is_reported_after_the_last_byte() {
        let mut p = Pipes::new(Consumer::Stream { capacity: 8 }, Stderr::Pipe);
        p.next_read(Stream::Stdout).unwrap();
        p.on_read(Stream::Stdout, b"hi").unwrap();
        p.next_read(Stream::Stdout).unwrap();
        p.on_end(Stream::Stdout).unwrap();
        assert_eq!(p.next_read(Stream::Stdout), None);
        assert_eq!(p.take(Stream::Stdout, 8), Taken::Bytes(b"hi".to_vec()));
        assert_eq!(p.take(Stream::Stdout, 8), Taken::End);
        assert_eq!(p.take(Stream::Stderr, 8), Taken::Wait);
    }

    #[test]
    fn discard_and_merge_have_no_stderr_pipe() {
        for mode in [Stderr::Discard, Stderr::MergeStdout] {
            let mut p = Pipes::new(Consumer::Stream { capacity: 8 }, mode);
            assert_eq!(p.next_read(Stream::Stderr), None);
            assert_eq!(p.on_read(Stream::Stderr, b"x"), Err(PipeError::NotPiped));
            assert_eq!(p.take(Stream::Stderr, 8), Taken::End);
        }
    }

    #[test]
    fn collect_waits_for_both_and_fails_past_the_limit() {
        let mut p = Pipes::new(Consumer::Collect { limit: 3 }, Stderr::Pipe);
        assert_eq!(p.next_read(Stream::Stdout), Some(4));
        p.on_read(Stream::Stdout, b"abc").unwrap();
        assert_eq!(p.next_read(Stream::Stdout), Some(1), "still reading");
        p.on_end(Stream::Stdout).unwrap();
        assert_eq!(p.take(Stream::Stdout, 8), Taken::Wait, "stderr is open");
        p.next_read(Stream::Stderr).unwrap();
        assert!(!p.overflowed());
        p.on_read(Stream::Stderr, b"wxyz").unwrap();
        assert!(p.overflowed() && p.readable(Stream::Stderr));
        assert_eq!(p.take(Stream::Stderr, 8), Taken::TooLarge { limit: 3 });
        assert_eq!(p.next_read(Stream::Stderr), None);
        assert!(p.all_settled());
        assert_eq!(drain_all(&mut p, Stream::Stdout), b"abc");
    }

    #[test]
    fn contract_violations_change_nothing() {
        let mut p = Pipes::new(Consumer::Stream { capacity: 8 }, Stderr::Pipe);
        assert_eq!(
            p.on_read(Stream::Stdout, b"x"),
            Err(PipeError::NoReadPosted)
        );
        assert_eq!(p.on_end(Stream::Stdout), Err(PipeError::NoReadPosted));
        p.next_read(Stream::Stdout).unwrap();
        assert_eq!(
            p.on_read(Stream::Stdout, &[0; 9]),
            Err(PipeError::Overrun { asked: 8, got: 9 })
        );
        assert!(p.read_posted(Stream::Stdout));
        assert_eq!(p.buffered(Stream::Stdout), 0);
    }

    #[test]
    fn a_failure_is_reported_after_buffered_bytes() {
        let mut p = Pipes::new(Consumer::Stream { capacity: 8 }, Stderr::Pipe);
        p.next_read(Stream::Stdout).unwrap();
        p.on_read(Stream::Stdout, b"a").unwrap();
        p.next_read(Stream::Stdout).unwrap();
        p.on_failed(Stream::Stdout, 6).unwrap();
        assert_eq!(p.take(Stream::Stdout, 8), Taken::Bytes(b"a".to_vec()));
        assert_eq!(p.take(Stream::Stdout, 8), Taken::Failed(6));
    }
}
