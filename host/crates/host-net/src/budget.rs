//! Timeouts as arithmetic on monotonic milliseconds.
//!
//! The core reads no clock: the shell passes `now`, from the monotonic
//! clock or, in spec mode, from virtual time. Every answer is a deadline in
//! the same units, which the shell hands to the reactor.
//!
//! `connect_timeout` is one budget for the whole of opening a connection:
//! resolving the name, every address tried, and the TLS handshake. Each
//! address gets a share of what is left, so one address that never answers
//! cannot use up the time the others needed. `io_timeout` bounds each socket
//! read or send; a large write is many sends, and the timeout bounds the
//! wait for each, so a slow but moving peer is not cut off.

/// The shortest attempt at one address, when the budget allows it. Below
/// this a TCP handshake to a distant host can fail for want of time.
pub const MIN_ATTEMPT_MS: u64 = 500;

/// How long a close waits to send a TLS `close_notify` before it closes
/// abortively.
pub const CLOSE_NOTIFY_MS: u64 = 250;

/// The connect budget is spent.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TimedOut;

/// Whether a deadline has passed.
pub fn expired(now: u64, deadline: u64) -> bool {
    now >= deadline
}

/// The phase of opening a connection.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Resolve,
    /// Connecting to one address, with this many still to try, this one
    /// included.
    Attempt {
        addresses_left: usize,
    },
    Handshake,
}

/// One `connect_timeout`, from the start of `connect!` to a usable
/// connection.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ConnectBudget {
    deadline: u64,
}

impl ConnectBudget {
    pub fn start(now: u64, timeout_ms: u32) -> Self {
        ConnectBudget {
            deadline: now.saturating_add(u64::from(timeout_ms)),
        }
    }

    /// The end of the whole budget.
    pub fn deadline(self) -> u64 {
        self.deadline
    }

    pub fn remaining(self, now: u64) -> Result<u64, TimedOut> {
        match self.deadline.checked_sub(now) {
            Some(left) if left > 0 => Ok(left),
            _ => Err(TimedOut),
        }
    }

    /// The deadline for the next wait in this phase, or `TimedOut` if the
    /// budget is spent.
    ///
    /// Resolution and the handshake may use everything that is left. An
    /// attempt at one address gets an equal share of what is left among the
    /// addresses still to try, but never less than [`MIN_ATTEMPT_MS`] (or
    /// what is left, if that is less); the last address gets the rest.
    pub fn phase_deadline(self, now: u64, phase: Phase) -> Result<u64, TimedOut> {
        let left = self.remaining(now)?;
        let share = match phase {
            Phase::Resolve | Phase::Handshake => left,
            Phase::Attempt { addresses_left } => {
                let even = left / addresses_left.max(1) as u64;
                even.max(MIN_ATTEMPT_MS.min(left))
            }
        };
        Ok(now + share)
    }
}

/// `io_timeout`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum IoTimeout {
    Ms(u32),
    Unlimited,
}

impl IoTimeout {
    /// The deadline for one socket read or send started at `now`, or none.
    pub fn deadline(self, now: u64) -> Option<u64> {
        match self {
            IoTimeout::Ms(ms) => Some(now.saturating_add(u64::from(ms))),
            IoTimeout::Unlimited => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_budget_covers_every_phase() {
        let b = ConnectBudget::start(1_000, 5_000);
        assert_eq!(b.phase_deadline(1_000, Phase::Resolve), Ok(6_000));
        // Resolution took 1 s; three addresses share the remaining 4 s.
        assert_eq!(
            b.phase_deadline(2_000, Phase::Attempt { addresses_left: 3 }),
            Ok(3_333)
        );
        assert_eq!(
            b.phase_deadline(3_333, Phase::Attempt { addresses_left: 2 }),
            Ok(4_666)
        );
        assert_eq!(
            b.phase_deadline(4_666, Phase::Attempt { addresses_left: 1 }),
            Ok(6_000)
        );
        assert_eq!(b.phase_deadline(5_900, Phase::Handshake), Ok(6_000));
        assert_eq!(b.phase_deadline(6_000, Phase::Handshake), Err(TimedOut));
        assert_eq!(b.phase_deadline(9_000, Phase::Resolve), Err(TimedOut));
    }

    #[test]
    fn a_short_share_is_raised_to_the_minimum() {
        let b = ConnectBudget::start(0, 1_000);
        assert_eq!(
            b.phase_deadline(0, Phase::Attempt { addresses_left: 10 }),
            Ok(500)
        );
        assert_eq!(
            b.phase_deadline(800, Phase::Attempt { addresses_left: 10 }),
            Ok(1_000)
        );
    }

    #[test]
    fn io_deadlines() {
        assert_eq!(IoTimeout::Ms(30_000).deadline(5), Some(30_005));
        assert_eq!(IoTimeout::Unlimited.deadline(5), None);
        assert_eq!(IoTimeout::Ms(1).deadline(u64::MAX), Some(u64::MAX));
        assert!(expired(10, 10));
        assert!(!expired(9, 10));
    }
}
