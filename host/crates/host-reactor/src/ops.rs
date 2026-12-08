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
