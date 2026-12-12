//! Local playback. The bridge owns each player for the lifetime of its node.
mod bridge;
pub(crate) use bridge::{Bridge, View};
mod native;

use crate::effects::FileSlice;
use windows_core::{IUnknown, Result};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Fit {
    Contain,
    Cover,
    Fill,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Seek {
    None,
    Position(u64, u64),
    Step(u64, bool),
}

#[derive(Clone, Copy, Debug, PartialEq)]
struct Controls {
    playing: bool,
    muted: bool,
    rate: f64,
    volume: f64,
    fit: Fit,
    seek: Seek,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Status {
    state: &'static str,
    position: u64,
    duration: u64,
    width: u32,
    height: u32,
}

impl Status {
    fn new(state: &'static str) -> Self {
        Self {
            state,
            position: 0,
            duration: 0,
            width: 0,
            height: 0,
        }
    }
}

pub(crate) struct Layer {
    pub(crate) surface: IUnknown,
    pub(crate) offset: (i32, i32),
}

trait Driver {
    fn pending(&self) -> bool;
    fn poll(&mut self, controls: Controls) -> Result<Status>;
    fn layer(&mut self, bounds: (u32, u32), status: Status, fit: Fit) -> Result<Layer>;
}

type VideoVtable = fn(FileSlice) -> Result<Box<dyn Driver>>;
static OPEN: std::sync::OnceLock<VideoVtable> = std::sync::OnceLock::new();

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_video() -> u8 {
    crate::grants::register(host_policy::grants::Feature::Video, || {
        OPEN.get_or_init(|| native::open);
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};
    use windows::Win32::System::Com::{COINIT_APARTMENTTHREADED, CoInitializeEx, CoUninitialize};

    #[test]
    fn muted_windowless_playback_on_a_composition_visual() {
        // SAFETY: This test thread balances its COM apartment below.
        unsafe {
            CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok().unwrap();
        }
        {
            let mut player = native::open(FileSlice::demo()).expect("Media Engine");
            let mut controls = Controls {
                playing: true,
                muted: true,
                volume: 0.0,
                rate: 1.5,
                fit: Fit::Contain,
                seek: Seek::None,
            };
            let deadline = Instant::now() + Duration::from_secs(10);
            let mut seeked = false;
            let mut stepped = false;
            loop {
                let status = player.poll(controls).unwrap();
                assert!(Instant::now() < deadline, "timed out at {status:?}");
                if status.state != "loading" {
                    assert_eq!((status.width, status.height), (1280, 720), "{status:?}");
                    assert!((9950..=10100).contains(&status.duration));
                    let layer = player
                        .layer((480, 320), status, controls.fit)
                        .expect("swapchain");
                    assert_eq!(
                        layer.offset,
                        if controls.fit == Fit::Contain {
                            (0, 25)
                        } else {
                            (0, 0)
                        }
                    );
                    let (_, device) = crate::scene::compositor::video_devices().unwrap();
                    // SAFETY: Both interfaces belong to this thread.
                    unsafe {
                        device
                            .CreateVisual()
                            .unwrap()
                            .SetContent(&layer.surface)
                            .unwrap();
                    }
                    if !seeked && status.position > 100 {
                        controls.playing = false;
                        controls.seek = Seek::Position(1, 5000);
                        controls.fit = Fit::Cover;
                        seeked = true;
                    } else if seeked
                        && !stepped
                        && !player.pending()
                        && status.state == "paused"
                        && status.position.abs_diff(5000) < 150
                    {
                        controls.seek = Seek::Step(2, true);
                        controls.fit = Fit::Fill;
                        stepped = true;
                    } else if stepped && !player.pending() && status.position > 5000 {
                        break;
                    }
                }
                std::thread::sleep(Duration::from_millis(20));
            }
        }
        crate::scene::compositor::reset_shared_dcomp();
        // SAFETY: Paired with this thread's successful CoInitializeEx.
        unsafe {
            CoUninitialize();
        }
    }
}
