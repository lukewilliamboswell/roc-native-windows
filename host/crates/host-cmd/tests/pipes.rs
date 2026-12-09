//! The two pipe buffers, driven through every order of fill and drain.
//!
//! A small simulation stands in for the child and the OS: the child writes
//! a script of bytes to each stream through an OS pipe of fixed size, and
//! blocks while that pipe is full; the shell completes posted reads from
//! the OS pipe; the job takes. The steps run in an order proptest chooses.
//! No process is started.

use host_cmd::pipes::{Consumer, Pipes, Stderr, Stream, Taken};
use proptest::prelude::*;
use std::collections::VecDeque;

const OS_PIPE: usize = 7;

#[derive(Debug)]
struct Child {
    /// What the child will write to each stream, in order. With
    /// `MergeStdout` both scripts go to the one stdout pipe.
    script: [VecDeque<u8>; 2],
    /// Bytes written to each OS pipe and not yet read by the shell.
    os: [VecDeque<u8>; 2],
    /// Everything the child wrote to each OS pipe, in order.
    written: [Vec<u8>; 2],
    closed: [bool; 2],
}

fn index(stream: Stream) -> usize {
    match stream {
        Stream::Stdout => 0,
        Stream::Stderr => 1,
    }
}

const STREAMS: [Stream; 2] = [Stream::Stdout, Stream::Stderr];

struct Sim {
    child: Child,
    pipes: Pipes,
    mode: Stderr,
    posted: [Option<usize>; 2],
    taken: [Vec<u8>; 2],
    done: [bool; 2],
    too_large: [bool; 2],
}

#[derive(Clone, Copy, Debug)]
enum Step {
    /// The child writes one byte of a stream's script, if its pipe has room.
    ChildWrite(usize),
    /// The shell completes a posted read with what the OS pipe holds.
    Complete(usize),
    /// The job takes up to n bytes from a stream.
    Take(usize, usize),
}

fn step() -> impl Strategy<Value = Step> {
    prop_oneof![
        (0usize..2).prop_map(Step::ChildWrite),
        (0usize..2).prop_map(Step::Complete),
        (0usize..2, 1usize..9).prop_map(|(s, n)| Step::Take(s, n)),
    ]
}

impl Sim {
    fn new(consumer: Consumer, mode: Stderr, out: Vec<u8>, err: Vec<u8>) -> Self {
        let mut sim = Sim {
            child: Child {
                script: [out.into(), err.into()],
                os: [VecDeque::new(), VecDeque::new()],
                written: [Vec::new(), Vec::new()],
                closed: [false, false],
            },
            pipes: Pipes::new(consumer, mode),
            mode,
            posted: [None, None],
            taken: [Vec::new(), Vec::new()],
            done: [false, false],
            too_large: [false, false],
        };
        sim.post_reads();
        sim
    }

    /// The OS pipe a stream's script goes to, or None for the NUL device.
    fn os_target(&self, script: usize) -> Option<usize> {
        match (script, self.mode) {
            (0, _) => Some(0),
            (_, Stderr::Pipe) => Some(1),
            (_, Stderr::MergeStdout) => Some(0),
            (_, Stderr::Discard) => None,
        }
    }

    /// The shell's rule: after every transition, post what `next_read`
    /// returns.
    fn post_reads(&mut self) {
        for s in STREAMS {
            if let Some(n) = self.pipes.next_read(s) {
                assert!(self.posted[index(s)].is_none());
                self.posted[index(s)] = Some(n);
            }
        }
    }

    fn child_write(&mut self, script: usize) -> bool {
        let Some(&byte) = self.child.script[script].front() else {
            return false;
        };
        match self.os_target(script) {
            None => {
                self.child.script[script].pop_front();
                true
            }
            Some(pipe) if self.child.os[pipe].len() < OS_PIPE => {
                self.child.script[script].pop_front();
                self.child.os[pipe].push_back(byte);
                self.child.written[pipe].push(byte);
                true
            }
            Some(_) => false,
        }
    }

    /// Closes a pipe once every script writing to it is spent.
    fn child_close(&mut self) {
        for pipe in 0..2 {
            let writers_spent = (0..2)
                .filter(|&s| self.os_target(s) == Some(pipe))
                .all(|s| self.child.script[s].is_empty());
            if writers_spent {
                self.child.closed[pipe] = true;
            }
        }
    }

    fn complete(&mut self, pipe: usize) -> bool {
        let stream = STREAMS[pipe];
        let Some(asked) = self.posted[pipe] else {
            return false;
        };
        if !self.child.os[pipe].is_empty() {
            let n = asked.min(self.child.os[pipe].len());
            let bytes: Vec<u8> = self.child.os[pipe].drain(..n).collect();
            self.pipes.on_read(stream, &bytes).unwrap();
        } else if self.child.closed[pipe] {
            self.pipes.on_end(stream).unwrap();
        } else {
            return false;
        }
        self.posted[pipe] = None;
        self.post_reads();
        true
    }

    fn take(&mut self, pipe: usize, max: usize) -> bool {
        let stream = STREAMS[pipe];
        let readable = self.pipes.readable(stream);
        let taken = self.pipes.take(stream, max);
        // `readable` is what the shell checks before it parks a reader: it
        // must agree with `take` exactly, or a job parks with data waiting
        // (when max > 0) or spins.
        if max > 0 {
            assert_eq!(readable, taken != Taken::Wait, "{taken:?}");
        }
        let progressed = match taken {
            Taken::Bytes(b) => {
                assert!(!b.is_empty() && b.len() <= max);
                self.taken[pipe].extend(b);
                true
            }
            Taken::End => {
                let first = !self.done[pipe];
                self.done[pipe] = true;
                first
            }
            Taken::TooLarge { .. } => {
                let first = !self.too_large[pipe];
                self.too_large[pipe] = true;
                first
            }
            Taken::Wait => false,
            Taken::Failed(_) => unreachable!("no failures injected"),
        };
        self.post_reads();
        progressed
    }

    fn apply(&mut self, step: Step) -> bool {
        let progressed = match step {
            Step::ChildWrite(s) => self.child_write(s),
            Step::Complete(p) => self.complete(p),
            Step::Take(p, n) => self.take(p, n),
        };
        self.child_close();
        progressed
    }

    fn check(&self, consumer: Consumer) {
        for s in STREAMS {
            let i = index(s);
            // Bytes reach the job in the order the child wrote them.
            assert!(self.child.written[i].starts_with(&self.taken[i]));
            if let Consumer::Stream { capacity } = consumer {
                assert!(self.pipes.buffered(s) <= capacity, "bound held");
            }
            // The shell's record of posted reads matches the core's.
            assert_eq!(self.pipes.read_posted(s), self.posted[i].is_some());
        }
    }

    /// Runs every step that can make progress, fairly, until none can.
    fn settle(&mut self, consumer: Consumer, read_stderr: bool) {
        loop {
            let mut progressed = false;
            for p in 0..2 {
                progressed |= self.apply(Step::ChildWrite(p));
                progressed |= self.apply(Step::Complete(p));
                if p == 0 || read_stderr {
                    progressed |= self.apply(Step::Take(p, 5));
                }
                self.check(consumer);
            }
            if !progressed {
                return;
            }
        }
    }
}

fn consumer() -> impl Strategy<Value = Consumer> {
    prop_oneof![
        (1usize..12).prop_map(|capacity| Consumer::Stream { capacity }),
        (0usize..40).prop_map(|limit| Consumer::Collect { limit }),
    ]
}

fn mode() -> impl Strategy<Value = Stderr> {
    prop::sample::select(vec![Stderr::Pipe, Stderr::Discard, Stderr::MergeStdout])
}

fn script() -> impl Strategy<Value = Vec<u8>> {
    prop::collection::vec(any::<u8>(), 0..40)
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 1024,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    /// Any interleaving keeps the bound, the order and the wake-up rule; a
    /// job that then reads both streams fairly gets every byte, or a
    /// `TooLarge` exactly when a collected stream passed its limit.
    #[test]
    fn any_order_of_fill_and_drain(
        consumer in consumer(),
        mode in mode(),
        out in script(),
        err in script(),
        steps in prop::collection::vec(step(), 0..200),
    ) {
        let mut sim = Sim::new(consumer, mode, out.clone(), err.clone());
        for s in steps {
            sim.apply(s);
            sim.check(consumer);
        }
        sim.settle(consumer, true);

        let (want_out, want_err) = match mode {
            Stderr::Pipe => (out.clone(), err.clone()),
            // Merged bytes interleave in the order the child wrote them,
            // which the simulation recorded.
            Stderr::MergeStdout => (sim.child.written[0].clone(), Vec::new()),
            Stderr::Discard => (out.clone(), Vec::new()),
        };
        for (i, want) in [want_out, want_err].into_iter().enumerate() {
            match consumer {
                Consumer::Collect { limit } if want.len() > limit => {
                    prop_assert!(sim.too_large[i], "stream {} passed its limit", i);
                }
                _ => {
                    prop_assert!(!sim.too_large[i]);
                    prop_assert_eq!(&sim.taken[i], &want);
                    prop_assert!(sim.done[i], "stream {} reached its end", i);
                    if i == 0 && mode == Stderr::MergeStdout {
                        prop_assert_eq!(want.len(), out.len() + err.len());
                    }
                }
            }
        }
        prop_assert!(sim.pipes.all_settled());
    }

    /// A job reading only stdout: with `Discard` or `MergeStdout` the child
    /// never stalls, at any volume. With `Pipe` it stalls exactly when its
    /// error output outgrows the host buffer and the OS pipe together.
    #[test]
    fn a_job_reading_only_stdout(
        capacity in 1usize..12,
        mode in mode(),
        out in script(),
        err in script(),
    ) {
        let consumer = Consumer::Stream { capacity };
        let mut sim = Sim::new(consumer, mode, out.clone(), err.clone());
        sim.settle(consumer, false);
        let finished = sim.child.script.iter().all(VecDeque::is_empty) && sim.done[0];
        match mode {
            Stderr::Discard | Stderr::MergeStdout => prop_assert!(finished),
            Stderr::Pipe => {
                let stalls = err.len() > capacity + OS_PIPE;
                prop_assert_eq!(!finished, stalls);
                if stalls {
                    prop_assert_eq!(sim.pipes.paused(), Some(Stream::Stderr));
                }
            }
        }
    }
}
