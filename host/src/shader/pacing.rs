//! Shader deadlines and worker wakeups. A Windows condition-variable timeout
//! can round a 16.67 ms request up to two scheduler ticks (~31.25 ms).
//! A one-shot timer avoids changing the timer resolution for the process.
use super::motion::Pacing;
use crate::Result;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::time::{Duration, Instant};
use windows_sys::Win32::System::Threading::{
    CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, CreateEventW, CreateWaitableTimerExW, INFINITE,
    SetEvent, SetWaitableTimer, WaitForMultipleObjects, WaitForSingleObject,
};

#[derive(Default)]
pub(super) struct Schedule {
    pub next: Option<Instant>,
    started: Option<Instant>,
    finished: Option<Instant>,
}

impl Schedule {
    pub fn start(&mut self, now: Instant, pacing: Pacing) -> Option<Duration> {
        let period = pacing.interval();
        // Preserve phase across small late wakes. Never play back a backlog
        // after a slow draw, device stall or suspended process.
        let base = self
            .next
            .filter(|at| now.saturating_duration_since(*at) < period);
        self.next = Some(base.unwrap_or(now) + period);
        self.started
            .replace(now)
            .map(|last| now.duration_since(last))
    }

    pub fn finish(&mut self, now: Instant) -> Option<Duration> {
        self.finished
            .replace(now)
            .map(|last| now.duration_since(last))
    }
}

/// Only the render thread waits on these objects. The auto-reset event
/// remembers submissions, visibility changes and shutdown between the
/// mailbox check and the wait. The mailbox holds the actual work.
pub(super) struct RenderWake {
    event: OwnedHandle,
    timer: Option<OwnedHandle>,
}

impl RenderWake {
    pub fn new() -> Result<Self> {
        // SAFETY: unnamed, non-inheritable objects, each uniquely owned
        // by the shared worker state until both threads have joined.
        unsafe {
            let event = CreateEventW(std::ptr::null(), 0, 0, std::ptr::null());
            if event.is_null() {
                return Err(format!(
                    "create shader wake event: {}",
                    std::io::Error::last_os_error()
                ));
            }
            const TIMER_ALL_ACCESS: u32 = 0x001f_0003;
            let timer = CreateWaitableTimerExW(
                std::ptr::null(),
                std::ptr::null(),
                CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
                TIMER_ALL_ACCESS,
            );
            Ok(Self {
                event: OwnedHandle::from_raw_handle(event),
                timer: (!timer.is_null()).then(|| OwnedHandle::from_raw_handle(timer)),
            })
        }
    }

    pub fn notify_one(&self) {
        // SAFETY: the event remains open for this borrow.
        unsafe {
            SetEvent(self.event.as_raw_handle());
        }
    }

    pub fn wait(&self, deadline: Option<Instant>) {
        let event = self.event.as_raw_handle();
        let Some(deadline) = deadline else {
            // SAFETY: no frame is due. The event wakes us even on shutdown.
            unsafe {
                WaitForSingleObject(event, INFINITE);
            }
            return;
        };
        let Some(delay) = deadline.checked_duration_since(Instant::now()) else {
            return;
        };
        if let Some(timer) = &self.timer {
            // Negative values are relative delays in 100ns units.
            let due = -i64::try_from(delay.as_nanos().div_ceil(100))
                .unwrap_or(i64::MAX)
                .max(1);
            let handles = [event, timer.as_raw_handle()];
            // SAFETY: both handles stay live for the wait. Re-arming a one-shot
            // replaces an earlier deadline interrupted by a mailbox event.
            unsafe {
                if SetWaitableTimer(handles[1], &due, 0, None, std::ptr::null(), 0) != 0 {
                    WaitForMultipleObjects(2, handles.as_ptr(), 0, INFINITE);
                    return;
                }
            }
        }
        // Older Windows versions can lack high-resolution timers. The
        // scheduler still retains phase, and all waits are interruptible.
        let ms = delay
            .as_nanos()
            .div_ceil(1_000_000)
            .min(u128::from(INFINITE - 1));
        // SAFETY: the event remains open for this borrow.
        unsafe {
            WaitForSingleObject(event, ms as u32);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn late_wakes_do_not_turn_sixty_into_thirty() {
        let now = Instant::now();
        for rate in [30, 60, 120, 240] {
            let pacing = Pacing::Cap(rate);
            let period = pacing.interval();
            let mut schedule = Schedule::default();
            assert!(schedule.start(now, pacing).is_none());
            for i in 1..=rate {
                let late = now + period * i + Duration::from_millis(2);
                schedule.start(late, pacing);
                assert_eq!(schedule.next, Some(now + period * (i + 1)));
            }
            let stalled = now + Duration::from_secs(4);
            schedule.start(stalled, pacing);
            assert_eq!(schedule.next, Some(stalled + period));
        }
    }

    #[test]
    fn display_and_raw_have_no_extra_timer_and_stats_follow_successful_draws() {
        for pacing in [Pacing::DisplaySync, Pacing::Uncapped] {
            let mut s = Schedule::default();
            let now = Instant::now();
            s.start(now, pacing);
            assert_eq!(s.next, Some(now));
            assert_eq!(s.finish(now), None);
            s.start(now, pacing);
            let delay = Duration::from_millis(12);
            assert_eq!(s.finish(now + delay), Some(delay));
        }
    }
}
