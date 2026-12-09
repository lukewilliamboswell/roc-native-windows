//! The scheduler's shell in the host crate.
//!
//! The scheduler itself is the pure `host_scheduler::scheduler` core
//! (`host/crates/host-scheduler`). What stays here touches Windows or the
//! host's own modules: the low-memory notification ([`BudgetSource`]), the
//! environment override, and the adapters onto the observatory's types.

pub(crate) use host_scheduler::scheduler::*;

use crate::observe::{self, WorkerBudget};

/// The observatory's `worker_budget` row for a capacity snapshot.
pub(crate) fn observe_record(cap: Capacity, at: u64) -> WorkerBudget {
    WorkerBudget {
        at,
        budget: cap.budget,
        reserved: cap.reserved,
        committed: cap.committed,
        running: cap.running,
        waiting_cpu: cap.waiting_cpu,
        waiting_memory: cap.waiting_memory,
        low_memory: cap.low_memory,
    }
}

impl From<WaitReason> for observe::WaitReason {
    fn from(reason: WaitReason) -> Self {
        match reason {
            WaitReason::None => Self::None,
            WaitReason::Cpu => Self::Cpu,
            WaitReason::Memory => Self::Memory,
        }
    }
}

/// Parse `ROC_HOST_WORKER_BUDGET_MIB` if set to a valid MiB count (`1..=1_048_576`).
pub(crate) fn env_budget_override_mib() -> Option<u32> {
    parse_budget_override_mib(std::env::var("ROC_HOST_WORKER_BUDGET_MIB").ok().as_deref())
}

/// System physical memory and Windows low-memory notification handle.
#[cfg(windows)]
pub(crate) struct BudgetSource {
    low: windows_sys::Win32::Foundation::HANDLE,
}

// SAFETY: `CreateMemoryResourceNotification` returns an OS kernel handle safe
// to query from any thread and closed once on `Drop`.
#[cfg(windows)]
unsafe impl Send for BudgetSource {}
#[cfg(windows)]
unsafe impl Sync for BudgetSource {}

#[cfg(windows)]
impl BudgetSource {
    pub(crate) fn new() -> Self {
        use windows_sys::Win32::System::Memory::{
            CreateMemoryResourceNotification, LowMemoryResourceNotification,
        };
        // SAFETY: Creating a low-memory notification object has no preconditions;
        // a null handle is checked before every query and close.
        let low = unsafe { CreateMemoryResourceNotification(LowMemoryResourceNotification) };
        Self { low }
    }

    pub(crate) fn available(&self) -> Option<u64> {
        use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
        let mut status = MEMORYSTATUSEX {
            dwLength: size_of::<MEMORYSTATUSEX>() as u32,
            ..Default::default()
        };
        // SAFETY: `status` is writable and `dwLength` is set to its exact size.
        (unsafe { GlobalMemoryStatusEx(&mut status) } != 0).then_some(status.ullAvailPhys)
    }

    pub(crate) fn low_memory(&self) -> bool {
        use windows_sys::Win32::System::Memory::QueryMemoryResourceNotification;
        if self.low.is_null() {
            return false;
        }
        let mut state = 0;
        // SAFETY: `self.low` is a live kernel notification handle owned by `self`.
        unsafe { QueryMemoryResourceNotification(self.low, &mut state) != 0 && state != 0 }
    }
}

#[cfg(windows)]
impl Drop for BudgetSource {
    fn drop(&mut self) {
        if !self.low.is_null() {
            // SAFETY: `self.low` is closed exactly once on drop.
            unsafe { windows_sys::Win32::Foundation::CloseHandle(self.low) };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn observe_record_copies_capacity() {
        let cap = Capacity {
            budget: 64 * MIB,
            reserved: 32 * MIB,
            committed: 8 * MIB,
            running: 2,
            waiting_cpu: 3,
            waiting_memory: 1,
            low_memory: true,
            waiting_io: 0,
        };
        let row = observe_record(cap, 7);
        assert_eq!(row.at, 7);
        assert_eq!(row.budget, cap.budget);
        assert_eq!(row.reserved, cap.reserved);
        assert_eq!(row.committed, cap.committed);
        assert_eq!(row.running, 2);
        assert_eq!(row.waiting_cpu, 3);
        assert_eq!(row.waiting_memory, 1);
        assert!(row.low_memory);
    }
}
