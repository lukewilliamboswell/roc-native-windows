//! The reactor's deadline heap.
//!
//! A min-heap of `(deadline, token)`. The reactor thread takes its wait
//! timeout from [`DeadlineHeap::next`] and, each time it wakes, fires every
//! due token with [`crate::wait::WakeCause::Deadline`]. Entries are not
//! removed when a registration fires early: a popped entry whose latch has
//! already fired, or that names an earlier registration, is stale and its
//! fire changes nothing (one fire per registration makes that safe;
//! `models/host_reactor.qnt`, `deadlineFire`).
//!
//! Besides wait deadlines the heap carries timers of the host's own (job
//! deadlines and the budget refresh), so neither depends on the UI pump.

use crate::time::Deadline;
use crate::wait::WaitToken;
use std::cmp::Reverse;
use std::collections::BinaryHeap;

/// What a deadline entry is for.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Due {
    /// A wait's own deadline: fire the token's latch.
    Wait(WaitToken),
    /// A timer of the host's (`id` is the host's own number).
    Timer(u64),
}

impl PartialOrd for WaitToken {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for WaitToken {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        (self.attempt.0, self.seq).cmp(&(other.attempt.0, other.seq))
    }
}

/// The deadline heap.
#[derive(Debug, Default)]
pub struct DeadlineHeap {
    heap: BinaryHeap<Reverse<(Deadline, Due)>>,
}

impl DeadlineHeap {
    /// An empty heap.
    pub fn new() -> Self {
        Self::default()
    }

    /// Add an entry. Returns whether it is now the earliest, so the shell
    /// knows to shorten the reactor's current wait.
    pub fn push(&mut self, at: Deadline, due: Due) -> bool {
        let earliest = self.next().is_none_or(|next| at < next);
        self.heap.push(Reverse((at, due)));
        earliest
    }

    /// The earliest deadline, for the reactor's wait timeout.
    pub fn next(&self) -> Option<Deadline> {
        self.heap.peek().map(|Reverse((at, _))| *at)
    }

    /// Pop every entry due at `now`, earliest first.
    pub fn pop_due(&mut self, now: Deadline) -> Vec<Due> {
        let mut due = Vec::new();
        while let Some(Reverse((at, _))) = self.heap.peek() {
            if *at > now {
                break;
            }
            let Some(Reverse((_, entry))) = self.heap.pop() else {
                break;
            };
            due.push(entry);
        }
        due
    }

    /// Entries held, stale ones included.
    pub fn len(&self) -> usize {
        self.heap.len()
    }

    /// Whether the heap is empty.
    pub fn is_empty(&self) -> bool {
        self.heap.is_empty()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::time::Nanos;
    use crate::wait::AttemptKey;

    fn at(ns: u64) -> Deadline {
        Deadline(Nanos(ns))
    }

    fn token(a: u64, seq: u32) -> Due {
        Due::Wait(WaitToken {
            attempt: AttemptKey(a),
            seq,
        })
    }

    #[test]
    fn pops_due_entries_in_order_and_reports_the_earliest() {
        let mut heap = DeadlineHeap::new();
        assert!(heap.push(at(30), token(1, 1)));
        assert!(heap.push(at(10), token(2, 1)));
        assert!(!heap.push(at(20), Due::Timer(7)));
        assert_eq!(heap.next(), Some(at(10)));
        assert_eq!(heap.pop_due(at(5)), vec![]);
        assert_eq!(heap.pop_due(at(20)), vec![token(2, 1), Due::Timer(7)]);
        assert_eq!(heap.next(), Some(at(30)));
        assert_eq!(heap.pop_due(at(100)), vec![token(1, 1)]);
        assert!(heap.is_empty());
    }
}
