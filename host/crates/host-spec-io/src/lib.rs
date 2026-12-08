//! Simulated connections and processes for the spec runner.
//!
//! This crate holds the fixture format, the transcript matcher and pacer,
//! the simulated network and processes, and the deterministic job-side
//! inputs. It is a pure core: it has no Win32, starts no thread, reads no
//! clock and owns no global. Time arrives as virtual milliseconds from the
//! spec runner. Its shell (wiring into the spec runner and into the TCP
//! and `Cmd` hosted functions) is in the host crate.
//!
//! The simulator does not re-implement what a connection or a pipe does.
//! A simulated connection is a [`host_net::conn::Connection`] fed by a
//! transcript, and a simulated process is a [`host_cmd::Pipes`] fed by a
//! script, so the read bound, the StartTLS guard, the TLS truncation rule
//! and the pipe stall are decided by the code that decides them for real.
//!
//! Policy is not here. Every entry point that opens something takes an
//! [`net::Admitted`] or [`process::CmdAdmitted`] proof, which only the
//! policy check in the host crate makes, and nothing in a fixture can
//! become one. So a fixture cannot grant anything.

pub mod bytes;
pub mod codes;
pub mod fixture;
pub mod inputs;
pub mod net;
pub mod process;
pub mod record;
pub mod transcript;
