use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use windows::Win32::Graphics::Dxgi::IDXGISwapChain1;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum Pacing {
    DisplaySync,
    Cap(u32),
    Uncapped,
}

impl Pacing {
    pub(super) fn parse(value: Option<&str>) -> Self {
        match value {
            Some("uncapped") => Self::Uncapped,
            value => value
                .and_then(|s| s.parse::<u32>().ok())
                .map_or(Self::DisplaySync, |fps| Self::Cap(fps.clamp(1, 240))),
        }
    }

    pub(super) fn interval(self) -> Duration {
        match self {
            Self::Cap(fps) => Duration::from_secs_f64(1.0 / f64::from(fps)),
            Self::DisplaySync | Self::Uncapped => Duration::ZERO,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Clock {
    pub(crate) running: bool,
    pub(super) pacing: Pacing,
    pub(crate) pointer: bool,
    pub(crate) stats: bool,
}

#[derive(Default)]
pub(crate) struct Live {
    // One atomic sample keeps a button transition paired with its coordinates.
    pointer: AtomicU64,
    visible: AtomicBool,
    pub(crate) playing: AtomicBool,
    pub(crate) chain: Mutex<Option<IDXGISwapChain1>>,
    pub(crate) stats: Mutex<Option<(f32, f32)>>,
}

impl Live {
    pub(crate) fn point(&self, x: f32, y: f32, down: bool) {
        let pack = |n: f32| (n.clamp(0.0, 1.0) * 65535.0).round() as u64;
        self.pointer.store(
            pack(x) | pack(y) << 16 | u64::from(down) << 32,
            Ordering::Relaxed,
        );
    }

    pub(crate) fn release(&self) {
        self.pointer.fetch_and(u32::MAX.into(), Ordering::Relaxed);
    }

    pub(crate) fn visible(&self) -> bool {
        self.visible.load(Ordering::Acquire)
    }

    pub(crate) fn show(&self, visible: bool) {
        if self.visible.swap(visible, Ordering::AcqRel) != visible {
            super::native::visibility_changed();
        }
    }
}

#[derive(Clone)]
pub(super) struct Motion {
    pub clock: Clock,
    pub live: Arc<Live>,
    pub stepped: Option<Timeline>,
}

#[derive(Default, Clone, Copy, Debug)]
pub(super) struct Timeline {
    elapsed: Duration,
    delta: Duration,
    frame: u64,
    sampled: Duration,
    samples: u32,
}

impl Timeline {
    pub fn advance(&mut self, delta: Duration) {
        self.delta = delta;
        self.elapsed += delta;
        self.frame += 1;
    }

    pub fn reset_sample(&mut self) {
        self.sampled = Duration::ZERO;
        self.samples = 0;
    }

    pub fn sample(&mut self, delta: Duration, motion: &Motion) {
        self.sampled += delta;
        self.samples += 1;
        if self.sampled >= Duration::from_millis(500) {
            if motion.clock.stats {
                let fps = self.samples as f32 / self.sampled.as_secs_f32();
                *motion.live.stats.lock().unwrap() = Some((fps, 1000.0 / fps));
                crate::win32::wake_pump();
            }
            self.reset_sample();
        }
    }

    pub fn uniforms(self, motion: &Motion) -> [(&'static str, f32); 6] {
        let pointer = if motion.clock.pointer {
            motion.live.pointer.load(Ordering::Relaxed)
        } else {
            0
        };
        [
            ("time", self.elapsed.as_secs_f32()),
            ("dt", self.delta.as_secs_f32()),
            ("frame", self.frame as f32),
            ("mouse_x", (pointer & 65535) as f32 / 65535.0),
            ("mouse_y", ((pointer >> 16) & 65535) as f32 / 65535.0),
            ("mouse_down", (pointer >> 32) as f32),
        ]
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn pacing_requires_an_explicit_uncapped_request() {
        assert_eq!(Pacing::parse(None), Pacing::DisplaySync);
        assert_eq!(Pacing::parse(Some("display")), Pacing::DisplaySync);
        assert_eq!(Pacing::parse(Some("other")), Pacing::DisplaySync);
        assert_eq!(Pacing::parse(Some("uncapped")), Pacing::Uncapped);
        assert_eq!(Pacing::parse(Some("0")), Pacing::Cap(1));
        assert_eq!(Pacing::parse(Some("60")), Pacing::Cap(60));
        assert_eq!(Pacing::parse(Some("999")), Pacing::Cap(240));
    }

    #[test]
    fn stepped_uniforms_clamp_coordinates_and_count_only_explicit_steps() {
        let mut motion = Motion {
            clock: Clock {
                running: true,
                pacing: Pacing::DisplaySync,
                pointer: true,
                stats: true,
            },
            live: Arc::default(),
            stepped: None,
        };
        motion.live.point(-2.0, 1.5, true);
        let mut timeline = Timeline::default();
        timeline.advance(Duration::from_millis(250));
        timeline.sample(Duration::from_millis(250), &motion);
        assert_eq!(
            timeline.uniforms(&motion).map(|(_, v)| v),
            [0.25, 0.25, 1.0, 0.0, 1.0, 1.0]
        );
        assert!(motion.live.stats.lock().unwrap().is_none());
        motion.clock.pointer = false;
        timeline.advance(Duration::from_millis(250));
        timeline.sample(Duration::from_millis(250), &motion);
        assert_eq!(
            timeline.uniforms(&motion).map(|(_, v)| v),
            [0.5, 0.25, 2.0, 0.0, 0.0, 0.0]
        );
        assert_eq!(*motion.live.stats.lock().unwrap(), Some((4.0, 250.0)));
    }
}
