use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use windows::Win32::Graphics::Dxgi::IDXGISwapChain1;

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Clock {
    pub(crate) running: bool,
    pub(crate) cap: Option<u32>,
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
    pub fn advance(&mut self, delta: Duration, motion: &Motion) {
        self.delta = delta;
        self.elapsed += delta;
        self.frame += 1;
        self.sampled += delta;
        self.samples += 1;
        if self.sampled >= Duration::from_millis(500) {
            if motion.clock.stats {
                let fps = self.samples as f32 / self.sampled.as_secs_f32();
                *motion.live.stats.lock().unwrap() = Some((fps, 1000.0 / fps));
                crate::win32::wake_pump();
            }
            self.samples = 0;
            self.sampled = Duration::ZERO;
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
    fn stepped_uniforms_clamp_coordinates_and_count_only_explicit_steps() {
        let mut motion = Motion {
            clock: Clock {
                running: true,
                cap: None,
                pointer: true,
                stats: true,
            },
            live: Arc::default(),
            stepped: None,
        };
        motion.live.point(-2.0, 1.5, true);
        let mut timeline = Timeline::default();
        timeline.advance(Duration::from_millis(250), &motion);
        assert_eq!(
            timeline.uniforms(&motion).map(|(_, v)| v),
            [0.25, 0.25, 1.0, 0.0, 1.0, 1.0]
        );
        assert!(motion.live.stats.lock().unwrap().is_none());
        motion.clock.pointer = false;
        timeline.advance(Duration::from_millis(250), &motion);
        assert_eq!(
            timeline.uniforms(&motion).map(|(_, v)| v),
            [0.5, 0.25, 2.0, 0.0, 0.0, 0.0]
        );
        assert_eq!(*motion.live.stats.lock().unwrap(), Some((4.0, 250.0)));
    }
}
