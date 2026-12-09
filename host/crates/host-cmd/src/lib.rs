//! Running other programs from the Windows host.
//!
//! This crate holds command-line quoting, the batch-file rule, the two
//! bounded pipe buffers and the `stderr` setting, the decoder for a launch
//! as the platform sends it, and the merged environment block. It is a pure core: it has
//! no Win32, starts no thread, reads no clock and owns no global. Its shell
//! (`CreateProcessW`, the handle list, pipes and job objects) is in the host
//! crate. Nothing here starts a process.

pub mod env;
pub mod pipes;
pub mod program;
pub mod quote;
pub mod request;

pub use pipes::{Consumer, Pipes, Stderr, StderrTarget, Stream, Taken};
pub use program::{ProgramRefusal, check_program, search_name};
pub use quote::{QuoteError, command_line};

/// Why a launch was refused before anything was started.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LaunchError {
    Program(ProgramRefusal),
    Quote(QuoteError),
}

/// Checks the resolved program and builds its command line: everything the
/// platform decides about a launch before `CreateProcessW`.
///
/// `program` is the path the shell will pass as `lpApplicationName`, after
/// the `PATH` search ([`search_name`]) and `GetFullPathNameW`.
pub fn prepare(program: &str, args: &[&str]) -> Result<Vec<u16>, LaunchError> {
    check_program(program).map_err(LaunchError::Program)?;
    command_line(program, args).map_err(LaunchError::Quote)
}
