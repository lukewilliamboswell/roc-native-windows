//! Operations in flight, and what they own.
//!
//! After `CancelIoEx` or a close, the kernel still writes to the
//! `OVERLAPPED` and the buffer until the cancelled completion is delivered.
//! So each operation in flight holds a reference on its resource's I/O
//! state, released only when its completion packet (cancelled or not) has
//! been dequeued. The reaper drops the resource's own reference and frees
//! nothing an operation still points at. What a wait points at lives on
//! the host heap in the resource, never in the job's arena or on its fiber
//! stack, because a stop frees both from another thread.

use crate::sync::Arc;
use crate::wait::WaitToken;

/// One operation in flight, unique for the life of the process.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct OpId(pub u64);

/// Where an operation's completion comes from. The shell bridges the last
/// two onto the completion port, so the reactor thread sees one stream.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OpSource {
    /// An overlapped socket or named-pipe call; it completes on the port.
    Overlapped,
    /// `GetAddrInfoExW`; its event is waited on by a thread-pool wait whose
    /// callback posts to the port. `GetAddrInfoExCancel` cancels it.
    NameLookup,
    /// A process handle; a thread-pool wait on it posts to the port.
    ProcessExit,
}

/// The ownership state of one operation.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OpPhase {
    /// Started; the kernel may write to its memory.
    InFlight,
    /// Cancel was requested; the kernel may still write until the
    /// cancelled completion arrives.
    CancelRequested,
    /// Its completion was dequeued. Its memory may be freed once the
    /// resource's own reference is gone too.
    Completed,
}

/// What an operation's completion does when the reactor dequeues it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OnComplete {
    /// Wake the job that parked on this token.
    Wake(WaitToken),
    /// Nobody waits any more (the job was stopped): only release the
    /// operation's reference.
    Release,
}

/// Asking the operating system to cut an operation short. Implemented by
/// the reactor's shell in the host crate; never blocks.
pub trait OpCancel {
    /// Request a prompt completion of `op`: `CancelIoEx` for
    /// [`OpSource::Overlapped`], `GetAddrInfoExCancel` for
    /// [`OpSource::NameLookup`], and for [`OpSource::ProcessExit`] a post
    /// of a synthetic completion after the thread-pool wait is cleared.
    /// The completion still arrives later and still releases the
    /// operation's reference.
    fn request_cancel(&self, op: OpId, source: OpSource);
}

/// One operation in flight, holding its reference on the resource's I/O
/// state `T` (the `OVERLAPPED`, the buffer, the TLS context) until its
/// completion is dequeued. The resource holds its own reference; the
/// memory is freed when the last one goes, never while the kernel may
/// still write to it (`models/host_reactor.qnt`, `invNoFreeBeforeCompletion`).
#[derive(Debug)]
pub struct InFlight<T> {
    id: OpId,
    source: OpSource,
    phase: OpPhase,
    token: WaitToken,
    io: Arc<T>,
}

impl<T> InFlight<T> {
    /// `startOp`: the job started operation `id` between `register` and
    /// `park`, keyed by `token`. Takes a reference on `io`.
    pub fn start(id: OpId, source: OpSource, token: WaitToken, io: &Arc<T>) -> Self {
        Self {
            id,
            source,
            phase: OpPhase::InFlight,
            token,
            io: Arc::clone(io),
        }
    }

    /// The operation's id.
    pub fn id(&self) -> OpId {
        self.id
    }

    /// Its phase.
    pub fn phase(&self) -> OpPhase {
        self.phase
    }

    /// The I/O state the kernel may still be writing to.
    pub fn io(&self) -> &T {
        &self.io
    }

    /// `requestCancel`: ask the shell to cut the operation short. The
    /// operation keeps its reference: the cancelled completion still comes.
    pub fn request_cancel(&mut self, shell: &impl OpCancel) {
        if self.phase == OpPhase::InFlight {
            self.phase = OpPhase::CancelRequested;
            shell.request_cancel(self.id, self.source);
        }
    }

    /// `completionArrives`: the reactor dequeued the completion. The
    /// operation's reference is released here; a cancelled operation only
    /// releases, any other wakes its token (whose latch decides whether
    /// the wake is still current).
    pub fn complete(self) -> OnComplete {
        let on_complete = if self.phase == OpPhase::CancelRequested {
            OnComplete::Release
        } else {
            OnComplete::Wake(self.token)
        };
        drop(self.io);
        on_complete
    }
}

#[cfg(all(test, not(loom)))]
mod tests {
    use super::*;
    use crate::wait::AttemptKey;
    use std::cell::RefCell;

    #[derive(Default)]
    struct Shell(RefCell<Vec<OpId>>);
    impl OpCancel for Shell {
        fn request_cancel(&self, op: OpId, _source: OpSource) {
            self.0.borrow_mut().push(op);
        }
    }

    const TOKEN: WaitToken = WaitToken {
        attempt: AttemptKey(1),
        seq: 1,
    };

    #[test]
    fn memory_outlives_a_cancelled_operation_until_its_completion() {
        // models/host_reactor.qnt cancelThenCompletionThenFreeTest
        let io = Arc::new([0u8; 64]);
        let shell = Shell::default();
        let mut op = InFlight::start(OpId(1), OpSource::Overlapped, TOKEN, &io);
        op.request_cancel(&shell);
        op.request_cancel(&shell);
        assert_eq!(shell.0.borrow().as_slice(), &[OpId(1)]);
        // The reaper drops the resource's own reference: the kernel may
        // still write, so the memory lives on in the operation.
        let weak = Arc::downgrade(&io);
        drop(io);
        assert!(weak.upgrade().is_some());
        assert_eq!(op.complete(), OnComplete::Release);
        assert!(weak.upgrade().is_none());
    }

    #[test]
    fn a_completed_operation_wakes_its_token() {
        let io = Arc::new(());
        let op = InFlight::start(OpId(2), OpSource::NameLookup, TOKEN, &io);
        assert_eq!(op.phase(), OpPhase::InFlight);
        assert_eq!(op.complete(), OnComplete::Wake(TOKEN));
        assert_eq!(Arc::strong_count(&io), 1);
    }
}

#[cfg(all(test, loom))]
mod loom_tests {
    use super::*;
    use crate::wait::AttemptKey;
    use loom::sync::atomic::{AtomicBool, Ordering};
    use loom::thread;

    struct NoShell;
    impl OpCancel for NoShell {
        fn request_cancel(&self, _op: OpId, _source: OpSource) {}
    }

    /// The I/O state checks, when it is freed, that the kernel is done
    /// with it: the completion has been dequeued.
    struct Io {
        completed: Arc<AtomicBool>,
    }
    impl Drop for Io {
        fn drop(&mut self) {
            assert!(
                self.completed.load(Ordering::Acquire),
                "I/O state freed before its cancelled completion arrived"
            );
        }
    }

    /// Cancel against completion: the reaper drops the resource and cancels
    /// on one thread while the reactor dequeues the cancelled completion on
    /// another. The memory is freed only after the completion, whatever the
    /// order.
    #[test]
    fn cancel_against_completion_frees_after_the_completion() {
        loom::model(|| {
            let completed = Arc::new(AtomicBool::new(false));
            let io = Arc::new(Io {
                completed: Arc::clone(&completed),
            });
            let token = WaitToken {
                attempt: AttemptKey(1),
                seq: 1,
            };
            let mut op = InFlight::start(OpId(1), OpSource::Overlapped, token, &io);
            op.request_cancel(&NoShell);
            let reactor = {
                let completed = Arc::clone(&completed);
                thread::spawn(move || {
                    // The kernel is done with the memory; then the packet
                    // is dequeued and the operation's reference released.
                    completed.store(true, Ordering::Release);
                    op.complete()
                })
            };
            drop(io);
            assert_eq!(reactor.join().unwrap(), OnComplete::Release);
        });
    }
}
