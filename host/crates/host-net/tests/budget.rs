//! The connect budget, driven through arbitrary phase timings.

use host_net::budget::{ConnectBudget, MIN_ATTEMPT_MS, Phase, TimedOut};
use proptest::prelude::*;

fn phase() -> impl Strategy<Value = Phase> {
    prop_oneof![
        Just(Phase::Resolve),
        Just(Phase::Handshake),
        (0usize..20).prop_map(|addresses_left| Phase::Attempt { addresses_left }),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 2048,
        failure_persistence: None,
        ..ProptestConfig::default()
    })]

    /// No phase ever waits past the budget, and a phase with time left
    /// always gets some of it.
    #[test]
    fn no_deadline_outlives_the_budget(
        start in 0u64..u64::MAX / 2,
        timeout in any::<u32>(),
        steps in prop::collection::vec((0u64..20_000, phase()), 1..20),
    ) {
        let budget = ConnectBudget::start(start, timeout);
        prop_assert_eq!(budget.deadline(), start + u64::from(timeout));
        let mut now = start;
        for (elapsed, phase) in steps {
            now += elapsed;
            match budget.phase_deadline(now, phase) {
                Ok(deadline) => {
                    prop_assert!(deadline > now);
                    prop_assert!(deadline <= budget.deadline());
                }
                Err(TimedOut) => prop_assert!(now >= budget.deadline()),
            }
        }
    }

    /// Each address that runs to its deadline still leaves every later
    /// address an attempt, when the budget allows each the minimum.
    #[test]
    fn every_address_is_tried(
        addresses in 1usize..12,
        extra in 0u32..60_000,
        resolve in 0u64..2_000,
    ) {
        let timeout = (addresses as u32) * MIN_ATTEMPT_MS as u32 + extra;
        let budget = ConnectBudget::start(0, timeout + resolve as u32);
        let mut now = resolve;
        for left in (1..=addresses).rev() {
            let deadline = budget
                .phase_deadline(now, Phase::Attempt { addresses_left: left })
                .expect("time for this address");
            prop_assert!(deadline - now >= MIN_ATTEMPT_MS);
            now = deadline;
        }
        prop_assert_eq!(now, budget.deadline(), "the last address gets the rest");
    }
}
