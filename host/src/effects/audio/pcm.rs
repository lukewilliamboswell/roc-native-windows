//! Task-only PCM. Never retain a slot guard or any owned Rust value
//! across a worker park. A cancelled task can abandon that fiber.
use super::{Format, Lease, REFUSED, Slot, TABLE, api};
use crate::abi::{RocBox, RocList, try_box_worker_handle};
use crate::effects::{handles, preempt, waits, workers};
use crate::roc_platform_abi::RocListWith;
use crate::spec::io;
use crate::wire::Reader;
use host_handles::token::Token;
use host_policy::context::Effect;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

const INVALID: u8 = 192;
const CLOSED: u8 = 48;
const LOST: u8 = 193;
const WRONG_CONTEXT: u8 = 254;

// The window thread's spec flag is thread-local. Worker fibers must
// consult the process-wide simulation installed before the app mounts.
fn simulated() -> bool {
    io::with(|_| ()).is_some()
}

fn open(bytes: &[u8]) -> Result<Token, u8> {
    crate::context::check(Effect::Audio).map_err(|_| WRONG_CONTEXT)?;
    let api = api()?;
    let mut r = Reader::new(bytes);
    let rate = r.u32().map_err(|_| INVALID)?;
    let channels = r.u8().map_err(|_| INVALID)? as usize;
    let device = r.str().map_err(|_| INVALID)?;
    if !(8000..=192000).contains(&rate)
        || !(1..=2).contains(&channels)
        || !r.done()
        || device.contains('\0')
    {
        return Err(INVALID);
    }
    preempt::mark_active_run();
    let format = Format { rate, channels };
    let output = if simulated() {
        if !device.is_empty() && device != "spec-speakers" {
            return Err(LOST);
        }
        let result = Lease::new(format, None, device)?;
        result.0.state.lock().unwrap().virtual_clock = crate::spec::io::simulation_now();
        result
    } else {
        (api.pcm)(format, device)?
    };
    workers::mint_for_job(&TABLE, Slot::new(output)).map_err(|_| REFUSED)
}

#[unsafe(no_mangle)]
extern "C" fn roc_audio_open(request: RocList) -> RocList {
    workers::job_effect(|| {
        let mut bytes = [0u8; 9];
        let len = match open(request.bytes()) {
            Ok(token) => {
                bytes[1..].copy_from_slice(&token.0.to_le_bytes());
                9
            }
            Err(code) => {
                bytes[0] = match code {
                    super::UNAVAILABLE => 194,
                    REFUSED => 195,
                    other => other,
                };
                1
            }
        };
        // SAFETY: the hosted call transferred one list reference.
        unsafe {
            request.release_bytes();
        }
        preempt::gate_reserve(workers::reserve_bytes_for_list(len));
        RocList::try_owned_bytes(&bytes[..len]).unwrap_or_else(|| {
            preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
            RocList::EMPTY
        })
    })
}

#[unsafe(no_mangle)]
extern "C" fn roc_audio_box(token: u64) -> RocBox {
    workers::job_effect(|| {
        if crate::context::check(Effect::Audio).is_ok()
            && TABLE
                .with(Token(token), &workers::job_owns, |slot| {
                    !slot.boxed.swap(true, Ordering::Relaxed)
                })
                .unwrap_or(false)
        {
            return handles::slot_box(Token(token));
        }
        preempt::gate_reserve(workers::reserve_bytes_for_handles(1));
        try_box_worker_handle(0).unwrap_or_else(|| {
            preempt::set_pending_fate(preempt::StopCause::OutOfMemory);
            std::ptr::null_mut()
        })
    })
}

fn enqueue(output: &Lease, samples: &[f32], now: Option<u64>) -> Result<usize, u8> {
    let shared = &output.0;
    let Format { channels, rate } = shared.format;
    if !samples.len().is_multiple_of(channels) {
        return Err(INVALID);
    }
    let mut state = shared.state.lock().unwrap();
    if state.disconnected {
        return Err(LOST);
    }
    if let Some(now) = now {
        let elapsed = now.saturating_sub(state.virtual_clock).min(1000);
        let count = elapsed as usize * rate as usize / 1000 * channels;
        let consumed = count.min(state.samples.len());
        state.samples.drain(..consumed);
        state.virtual_clock = now;
    }
    // Bound the time under the render lock even for very large writes.
    let room = channels * (rate as usize / 8) - state.samples.len();
    let n = room.min(samples.len()).min(2048);
    state.samples.extend(
        samples[..n]
            .iter()
            .map(|x| if x.is_finite() { x.clamp(-1., 1.) } else { 0. }),
    );
    Ok(n)
}

fn write(token: u64, mut samples: &[f32]) -> Result<(), u8> {
    crate::context::check(Effect::Audio).map_err(|_| WRONG_CONTEXT)?;
    preempt::mark_active_run();
    loop {
        let now = simulated().then(io::simulation_now);
        let n = TABLE
            .with(Token(token), &workers::job_owns, |slot| {
                enqueue(&slot.output, samples, now)
            })
            .map_err(|_| CLOSED)??;
        samples = &samples[n..];
        if samples.is_empty() {
            return Ok(());
        }
        if n == 0 {
            if let Some(now) = now {
                io::park_simulation(
                    Some(now.saturating_add(4)),
                    waits::sleep_until,
                    waits::park_on_simulation,
                )
            } else {
                waits::sleep_until(Instant::now() + Duration::from_millis(4))
            }
            .map_err(|_| WRONG_CONTEXT)?;
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn roc_audio_write(token: u64, samples: RocListWith<f32, false>) -> u8 {
    workers::job_effect(|| {
        let answer = write(token, samples.as_slice()).err().unwrap_or(0);
        // SAFETY: F32 has no owned elements and four-byte alignment.
        unsafe {
            samples.release_plain();
        }
        answer
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_complete_frames_fit_and_virtual_time_makes_room() {
        let output = Lease::new(
            Format {
                rate: 8000,
                channels: 2,
            },
            None,
            String::new(),
        )
        .unwrap();
        assert_eq!(enqueue(&output, &[1.], Some(0)), Err(INVALID));
        assert_eq!(enqueue(&output, &[4.; 2100], Some(0)), Ok(2000));
        assert_eq!(enqueue(&output, &[0.; 32], Some(0)), Ok(0));
        assert_eq!(enqueue(&output, &[0.; 32], Some(1)), Ok(16));
        assert_eq!(output.0.state.lock().unwrap().samples.front(), Some(&1.));
    }
}
