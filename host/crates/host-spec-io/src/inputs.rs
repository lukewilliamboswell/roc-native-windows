//! Deterministic job-side random bytes and clock readings for specs.
//!
//! A worker job's `System.random_bytes!`, `System.now_ms!` and
//! `System.monotonic_ms!` (N5) are synchronous calls, so a spec cannot
//! answer them with a step the way it answers the UI side's held entropy
//! requests. Instead each job gets its own deterministic source, keyed by
//! the job's ordinal: the first worker job a spec starts is job 1, in the
//! order the UI issued them, which a spec fixes. A re-run of the same job
//! (after eviction) draws the same values again.
//!
//! - **Random bytes**, by default, come from a fixed generator keyed by the
//!   ordinal: the bytes at each offset of a job's stream are fixed, however
//!   its draws are split. They are not secret and exist only in specs.
//! - **Clocks**, by default, read the spec's virtual clocks: wall time
//!   from `initial-time` and `set-wall-time`, monotonic time from
//!   `advance-time`. They change only at a step.
//! - A **`job-inputs` fixture** pins both for the jobs it lists. A listed
//!   job draws exactly its `random` bytes, and drawing past them fails the
//!   spec: the fixture no longer describes the app. Its `now` and
//!   `monotonic` lines answer its clock readings in order; past them, the
//!   virtual clocks answer.
//!
//! This is what makes an NTLM authenticate message replay byte for byte:
//! its client challenge (and any exported session key) come from
//! `random_bytes!` and its timestamp from `now_ms!` (or the server's
//! `MsvAvTimestamp`, which is in the transcript), so the recorder writes the
//! recorded job's draws as a `job-inputs` fixture beside the transcript.

use crate::codes::SimFailure;
use crate::fixture::{JobInputs, JobScript};

/// The generator's seed. Changing it changes every spec's default random
/// bytes, so it is fixed.
pub const SEED: u64 = 0x726f_632d_7370_6563; // "roc-spec"

/// The `job-inputs` a spec supplied, or none.
#[derive(Clone, Debug, Default)]
pub struct Inputs {
    scripted: JobInputs,
}

impl Inputs {
    pub fn new(scripted: JobInputs) -> Self {
        Inputs { scripted }
    }

    /// The draws of job `ordinal` (one-based), from its first draw. A
    /// re-run of a job starts its draws again.
    pub fn for_job(&self, ordinal: u64) -> Draws {
        Draws {
            ordinal,
            script: self.scripted.jobs.get(&ordinal).cloned(),
            random_offset: 0,
            now_read: 0,
            monotonic_read: 0,
        }
    }
}

/// One job's draws.
#[derive(Clone, Debug)]
pub struct Draws {
    ordinal: u64,
    script: Option<JobScript>,
    random_offset: usize,
    now_read: usize,
    monotonic_read: usize,
}

impl Draws {
    pub fn ordinal(&self) -> u64 {
        self.ordinal
    }

    /// Whether a `job-inputs` fixture lists this job.
    pub fn scripted(&self) -> bool {
        self.script.is_some()
    }

    /// `random_bytes!(n)`. The caller has already applied the 65,536-byte
    /// cap.
    pub fn random(&mut self, n: usize) -> Result<Vec<u8>, SimFailure> {
        let start = self.random_offset;
        let bytes = match &self.script {
            Some(script) => {
                let stream = script.random.iter().flatten().copied();
                let bytes: Vec<u8> = stream.skip(start).take(n).collect();
                if bytes.len() < n {
                    return Err(SimFailure::InputsExhausted { job: self.ordinal });
                }
                bytes
            }
            None => (start..start + n)
                .map(|offset| generated(self.ordinal, offset))
                .collect(),
        };
        self.random_offset += n;
        Ok(bytes)
    }

    /// `now_ms!`, given the spec's virtual wall clock.
    pub fn now(&mut self, virtual_now: i64) -> i64 {
        let scripted = self
            .script
            .as_ref()
            .and_then(|s| s.now.get(self.now_read).copied());
        self.now_read += 1;
        scripted.unwrap_or(virtual_now)
    }

    /// `monotonic_ms!`, given the spec's virtual monotonic clock.
    pub fn monotonic(&mut self, virtual_monotonic: u64) -> u64 {
        let scripted = self
            .script
            .as_ref()
            .and_then(|s| s.monotonic.get(self.monotonic_read).copied());
        self.monotonic_read += 1;
        scripted.unwrap_or(virtual_monotonic)
    }
}

/// SplitMix64's output function.
fn mix(mut z: u64) -> u64 {
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^ (z >> 31)
}

/// The default byte at `offset` of job `ordinal`'s stream.
fn generated(ordinal: u64, offset: usize) -> u8 {
    const GOLDEN: u64 = 0x9e37_79b9_7f4a_7c15;
    let job = mix(SEED ^ ordinal.wrapping_mul(GOLDEN));
    let word = mix(job.wrapping_add((offset as u64 / 8).wrapping_mul(GOLDEN)));
    word.to_le_bytes()[offset % 8]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_default_stream_is_fixed_and_differs_by_job() {
        let inputs = Inputs::default();
        let mut a = inputs.for_job(1);
        let mut b = inputs.for_job(1);
        let first = a.random(16).unwrap();
        assert_eq!(first, b.random(16).unwrap());
        assert_ne!(first, inputs.for_job(2).random(16).unwrap());
        // Pinned, so a change to the generator is a deliberate one.
        assert_eq!(
            inputs.for_job(1).random(8).unwrap(),
            [221, 47, 213, 205, 217, 72, 118, 17]
        );
    }

    #[test]
    fn draws_split_any_way_read_the_same_stream() {
        let inputs = Inputs::default();
        let whole = inputs.for_job(7).random(40).unwrap();
        let mut parts = inputs.for_job(7);
        let mut joined = Vec::new();
        for n in [3, 0, 13, 1, 23] {
            joined.extend(parts.random(n).unwrap());
        }
        assert_eq!(joined, whole);
    }

    #[test]
    fn scripted_draws_are_exact_and_run_out() {
        let fixture = JobInputs::parse(
            "roc-spec-io 1 job-inputs\njob 3\nrandom hex 0102\nrandom hex 0304\nnow 99\n",
        )
        .unwrap();
        let inputs = Inputs::new(fixture);
        let mut job = inputs.for_job(3);
        assert!(job.scripted());
        assert_eq!(job.random(3).unwrap(), [1, 2, 3]);
        assert_eq!(job.random(2), Err(SimFailure::InputsExhausted { job: 3 }));
        assert_eq!(job.random(1).unwrap(), [4]);
        assert_eq!(job.now(5), 99);
        assert_eq!(job.now(5), 5);
        assert_eq!(job.monotonic(7), 7);
        assert!(!inputs.for_job(4).scripted());
    }
}
