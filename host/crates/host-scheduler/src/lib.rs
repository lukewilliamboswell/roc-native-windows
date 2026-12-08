//! Worker job scheduling for the Windows host.
//!
//! This crate will hold admission, the active, waiting and ready jobs,
//! re-admission, eviction and fairness. It is a pure core: it has no Win32,
//! starts no thread, reads no clock and owns no global. Its shell (the
//! low-memory notification and the observatory adapter) is in the host crate.
//! It is empty until workstream W moves `scheduler.rs` here.
