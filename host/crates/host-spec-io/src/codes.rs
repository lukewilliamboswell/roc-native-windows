//! Simulation-only failures, their result codes, and transcript mismatches.
//!
//! The codes are the spec-simulation range of job effect answers (160–175,
//! `docs/allocations.adoc`). They exist only in spec mode. The
//! Roc decoders for `Tcp` and `Cmd` read a code in this range as
//! `Unavailable(code)`, so app code sees an ordinary failure and the spec
//! stays deterministic; the spec runner reports the cause.

use std::fmt;

/// The endpoint or program is granted, but the spec scripted no fixture
/// for it. The job gets a deterministic failure; nothing real is opened.
pub const NO_FIXTURE: u8 = 160;
/// The fixture served every connection or run it scripts.
pub const FIXTURE_EXHAUSTED: u8 = 161;
/// The job did something the fixture does not script. The spec fails.
pub const MISMATCH: u8 = 162;
/// A job listed in a `job-inputs` fixture drew more random bytes than the
/// fixture holds. The spec fails.
pub const INPUTS_EXHAUSTED: u8 = 163;

/// A failure only a simulation can have.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SimFailure {
    NoFixture,
    Exhausted { served: usize },
    Mismatch(Mismatch),
    InputsExhausted { job: u64 },
}

impl SimFailure {
    /// The job effect answer byte.
    pub fn code(&self) -> u8 {
        match self {
            SimFailure::NoFixture => NO_FIXTURE,
            SimFailure::Exhausted { .. } => FIXTURE_EXHAUSTED,
            SimFailure::Mismatch(_) => MISMATCH,
            SimFailure::InputsExhausted { .. } => INPUTS_EXHAUSTED,
        }
    }

    /// Whether the spec fails, whatever the app does with the answer. A
    /// target with no fixture, or one asked for more than it scripts, is a
    /// deterministic answer an app may be written to handle. A mismatch,
    /// or a scripted job drawing past its inputs, means the fixture no
    /// longer describes the app.
    pub fn fails_spec(&self) -> bool {
        matches!(
            self,
            SimFailure::Mismatch(_) | SimFailure::InputsExhausted { .. }
        )
    }
}

impl fmt::Display for SimFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            SimFailure::NoFixture => f.write_str("no fixture scripts this target"),
            SimFailure::Exhausted { served } => {
                write!(f, "the fixture scripts only {served} and all were used")
            }
            SimFailure::Mismatch(m) => m.fmt(f),
            SimFailure::InputsExhausted { job } => write!(
                f,
                "job {job} drew more random bytes than its job-inputs fixture holds"
            ),
        }
    }
}

/// What was being simulated when a mismatch happened.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Unit {
    /// A connection, one-based in its fixture.
    Connection(usize),
    /// A process run, one-based in its fixture.
    Run(usize),
}

/// The job departed from its fixture. The message names the fixture, the
/// connection or run, the byte offset where there is one, and the fixture
/// line it was checked against.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Mismatch {
    /// The fixture as the spec names it.
    pub fixture: String,
    pub unit: Unit,
    /// The offset in the job's byte stream (a connection's client bytes, or
    /// a run's input) where the mismatch is.
    pub offset: Option<usize>,
    /// The fixture line the job was checked against.
    pub line: Option<usize>,
    pub detail: String,
}

impl fmt::Display for Mismatch {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: ", self.fixture)?;
        match self.unit {
            Unit::Connection(n) => write!(f, "connection {n}")?,
            Unit::Run(n) => write!(f, "process run {n}")?,
        }
        if let Some(offset) = self.offset {
            write!(f, ", byte {offset}")?;
        }
        if let Some(line) = self.line {
            write!(f, " (line {line})")?;
        }
        write!(f, ": {}", self.detail)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn codes_are_in_the_t_range() {
        for failure in [
            SimFailure::NoFixture,
            SimFailure::Exhausted { served: 1 },
            SimFailure::InputsExhausted { job: 1 },
        ] {
            assert!((160..=175).contains(&failure.code()));
        }
        assert!(!SimFailure::NoFixture.fails_spec());
        assert!(SimFailure::InputsExhausted { job: 1 }.fails_spec());
    }

    #[test]
    fn a_mismatch_names_fixture_unit_offset_and_line() {
        let m = Mismatch {
            fixture: "tests/fixtures/bind.tcp".into(),
            unit: Unit::Connection(2),
            offset: Some(37),
            line: Some(12),
            detail: "expected 02, got 03".into(),
        };
        assert_eq!(
            m.to_string(),
            "tests/fixtures/bind.tcp: connection 2, byte 37 (line 12): expected 02, got 03"
        );
        assert_eq!(SimFailure::Mismatch(m).code(), MISMATCH);
    }
}
