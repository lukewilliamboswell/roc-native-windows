//! Simulated connections and processes for the spec runner.
//!
//! This crate will hold the transcript matcher and pacer, the process
//! simulator and the recorder's format. It is a pure core: it has no Win32,
//! starts no thread, reads no clock and owns no global. Its shell (wiring
//! into the spec runner) is in the host crate. It is empty until workstream
//! T fills it.
