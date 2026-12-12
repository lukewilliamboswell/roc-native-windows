//! Audio authority, page subscriptions and the shared decoder/PCM queue.
//! Only the registration function references the native backend.
mod decode;
mod native;
mod pcm;

use super::{Effects, FileSlice, Outcome, WorkOptions, handles};
use crate::wire::{EFFECT_NODE, Reader, put_str, service_answer};
use host_handles::slot::{Destroy, KindSpec, Owner, Sharing};
use host_handles::table::KindTable;
use host_handles::token::{Kind, Token};
use host_policy::grants::Feature;
use std::collections::{BTreeMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, LazyLock, Mutex, OnceLock};

pub(super) const OPEN: u16 = 340;
pub(super) const WATCH: u16 = 341;
pub(super) const DEVICES: u16 = 342;
const ERROR: u16 = 343;
const UNAVAILABLE: u8 = 1;
const REFUSED: u8 = 2;
const UNSUPPORTED: u8 = 3;
const UNREADABLE: u8 = 4;
const NOT_GRANTED: u8 = 253;
const MAX_OUTPUTS: u32 = 32;

struct AudioVtable {
    devices: fn() -> Result<Vec<u8>, u8>,
    track: fn(FileSlice) -> Result<Lease, u8>,
    pcm: fn(Format, String) -> Result<Lease, u8>,
}
static API: OnceLock<AudioVtable> = OnceLock::new();

#[unsafe(no_mangle)]
extern "C" fn roc_windows_register_audio() -> u8 {
    crate::grants::register(Feature::Audio, || {
        LazyLock::force(&TABLE);
        let _ = API.set(AudioVtable {
            devices: native::devices,
            track: native::track,
            pcm: native::pcm,
        });
    })
}

fn api() -> Result<&'static AudioVtable, u8> {
    API.get()
        .filter(|_| crate::grants::sealed().is_some_and(|g| g.has(Feature::Audio)))
        .ok_or(NOT_GRANTED)
}

static TABLE: LazyLock<Arc<KindTable<Slot>>> = LazyLock::new(|| {
    let table = Arc::new(KindTable::new(
        KindSpec {
            kind: Kind(80),
            global_cap: MAX_OUTPUTS,
            per_owner_cap: 16,
            sharing: Sharing::Exclusive,
            resource_byte_cap: 0,
        },
        handles::memory(),
    ));
    handles::heap().register(table.clone());
    table
});

struct Slot {
    output: Arc<Lease>,
    boxed: AtomicBool,
}

impl Slot {
    fn new(lease: Lease) -> Self {
        Self {
            output: Arc::new(lease),
            boxed: AtomicBool::new(false),
        }
    }
}
impl Destroy for Slot {
    fn destroy(self: Box<Self>) {}
}

// A renderer can outlive a handle briefly, particularly during device
// activation. Count it until the last native thread exits.
static ACTIVE: AtomicUsize = AtomicUsize::new(0);

#[derive(Clone, Copy)]
struct Format {
    rate: u32,
    channels: usize,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
#[repr(u8)]
enum Status {
    Stopped,
    Playing,
    Paused,
    Ended,
    DeviceLost,
    DecodeFailed,
}

struct State {
    status: Status,
    position_ms: u64,
    duration_ms: u64,
    virtual_clock: u64,
    volume: f32,
    muted: bool,
    device: String,
    generation: u64,
    samples: VecDeque<f32>,
    eof: bool,
    disconnected: bool,
}

struct Shared {
    format: Format,
    state: Mutex<State>,
    ready: Condvar,
    closed: AtomicBool,
}

impl Drop for Shared {
    fn drop(&mut self) {
        ACTIVE.fetch_sub(1, Ordering::Relaxed);
    }
}

pub(super) struct Lease(Arc<Shared>);

impl Drop for Lease {
    fn drop(&mut self) {
        self.0.closed.store(true, Ordering::Release);
        self.0.ready.notify_all();
    }
}

impl Lease {
    fn new(format: Format, duration: Option<u64>, device: String) -> Result<Self, u8> {
        ACTIVE
            .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| {
                (n < MAX_OUTPUTS as usize).then_some(n + 1)
            })
            .map_err(|_| REFUSED)?;
        let state = State {
            status: if duration.is_some() {
                Status::Stopped
            } else {
                Status::Playing
            },
            position_ms: 0,
            duration_ms: duration.unwrap_or(0),
            virtual_clock: 0,
            volume: 1.,
            muted: false,
            device,
            generation: 0,
            samples: VecDeque::with_capacity(format.channels * (format.rate as usize / 8)),
            eof: false,
            disconnected: false,
        };
        Ok(Self(Arc::new(Shared {
            state: Mutex::new(state),
            ready: Condvar::new(),
            format,
            closed: AtomicBool::new(false),
        })))
    }
}

impl State {
    fn reset(&mut self, ms: u64) {
        self.generation = self.generation.wrapping_add(1);
        self.samples.clear();
        self.eof = false;
        self.position_ms = ms.min(self.duration_ms);
    }

    fn tick(&mut self, now: u64) {
        if self.status == Status::Playing && !self.disconnected {
            let elapsed = now.saturating_sub(self.virtual_clock);
            self.position_ms = self
                .position_ms
                .saturating_add(elapsed)
                .min(self.duration_ms);
            if self.position_ms == self.duration_ms {
                self.status = Status::Ended;
            }
        }
        self.virtual_clock = now;
    }

    fn status(&self) -> Status {
        if self.disconnected {
            Status::DeviceLost
        } else {
            self.status
        }
    }

    fn command(&mut self, cmd: Control, simulated: Option<u64>) {
        if let Some(now) = simulated {
            self.tick(now);
        }
        match cmd {
            Control::Play => {
                if matches!(self.status, Status::Ended | Status::DecodeFailed) {
                    self.reset(0);
                }
                self.status = Status::Playing;
            }
            Control::Pause => {
                if self.status == Status::Playing {
                    self.status = Status::Paused;
                }
            }
            Control::Stop => {
                self.reset(0);
                self.status = Status::Stopped;
            }
            Control::Seek(ms) => {
                self.reset(ms);
                if matches!(self.status, Status::Ended | Status::DecodeFailed) {
                    self.status = Status::Paused;
                }
            }
            Control::Volume(value) => {
                self.volume = if value.is_finite() {
                    value.clamp(0., 1.)
                } else {
                    0.
                }
            }
            Control::Mute(muted) => self.muted = muted,
            Control::Device(id) => {
                if simulated.is_some() {
                    self.disconnected = !id.is_empty() && id != "spec-speakers";
                }
                self.device = id;
            }
        }
    }
}

enum Control {
    Play,
    Pause,
    Stop,
    Seek(u64),
    Volume(f32),
    Mute(bool),
    Device(String),
}

// Only decoded tracks (mono or stereo) can have a playback watch.
fn preview_samples(queue: &VecDeque<f32>, channels: usize) -> ([f32; 2048], usize) {
    let mut copy = [0.; 2048];
    let n = queue.len().min(1024 * channels);
    let (a, b) = queue.as_slices();
    let first = n.min(a.len());
    copy[..first].copy_from_slice(&a[..first]);
    copy[first..n].copy_from_slice(&b[..n - first]);
    (copy, n)
}

struct Watch {
    waveform: bool,
    output: Arc<Lease>,
    last: Option<(Status, u64)>,
    next: u64,
}

#[derive(Default)]
pub(super) struct Pump(BTreeMap<u32, Watch>);

impl Pump {
    pub(super) fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
    pub(super) fn has(&self, id: u32) -> bool {
        self.0.contains_key(&id)
    }
    pub(super) fn cancel(&mut self, id: u32) -> bool {
        self.0.remove(&id).is_some()
    }
    pub(super) fn poll(&mut self, now: u64, simulated: bool, answers: &mut Vec<(u32, Vec<u8>)>) {
        for (&id, watch) in &mut self.0 {
            let mut state = watch.output.0.state.lock().unwrap();
            if simulated {
                state.tick(now);
            }
            let status = state.status();
            let key = (status, state.generation);
            if watch.last == Some(key) && (now < watch.next || status != Status::Playing) {
                continue;
            }
            let (position, duration) = (state.position_ms, state.duration_ms);
            // Copy a bounded prefix, including frames queued on the endpoint.
            // Release the audio lock before mixing or formatting the preview.
            let format = watch.output.0.format;
            let copy = if watch.waveform && status == Status::Playing {
                Some(preview_samples(&state.samples, format.channels))
            } else {
                None
            };
            drop(state);
            let mut body = Vec::with_capacity(if watch.waveform { 21 + 1024 } else { 17 });
            body.push(status as u8);
            body.extend(position.to_le_bytes());
            body.extend(duration.to_le_bytes());
            if watch.waveform {
                body.extend(format.rate.to_le_bytes());
                if let Some((samples, len)) = copy {
                    body.extend(samples[..len].chunks_exact(format.channels).map(|frame| {
                        let x = frame.iter().sum::<f32>() / format.channels as f32;
                        if x.is_finite() {
                            (128.0 + x.clamp(-1.0, 1.0) * 127.0).round() as u8
                        } else {
                            128
                        }
                    }));
                }
            }
            watch.last = Some(key);
            watch.next = now.saturating_add(if watch.waveform { 50 } else { 100 });
            answers.push((id, service_answer(false, WATCH, 0, &body)));
        }
    }
}

fn track_handle(handles: &[u64]) -> Option<Arc<Lease>> {
    let [token] = handles else { return None };
    TABLE
        .with(Token(*token), &|owner| owner == Owner::Page, |slot| {
            slot.output.clone()
        })
        .ok()
}

enum Source {
    Asset(String),
    File(FileSlice),
}

impl Source {
    fn open(self) -> Result<FileSlice, u8> {
        let input = match self {
            Self::Asset(alias) => {
                FileSlice::asset(&format!("asset-ref:{alias}")).ok_or(UNREADABLE)?
            }
            Self::File(input) => input,
        };
        if input.len() == 0 {
            return Err(UNREADABLE);
        }
        Ok(input)
    }
}

fn error(code: u8) -> Vec<u8> {
    service_answer(true, ERROR, 0, &[code])
}

impl Effects {
    pub(crate) fn audio_command(
        &mut self,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> crate::Result<()> {
        let cmd = match reader.u8()? {
            0 => Control::Play,
            1 => Control::Pause,
            2 => Control::Stop,
            3 => Control::Seek(reader.u64()?),
            4 => Control::Volume(f32::from_bits(reader.u32()?)),
            5 => Control::Mute(reader.u8()? != 0),
            6 => Control::Device(reader.str()?),
            _ => return Err("unknown audio control".into()),
        };
        if let Some(lease) = track_handle(handles) {
            let now = self.spec.as_ref().map(|spec| spec.simulated.mono);
            lease.0.state.lock().unwrap().command(cmd, now);
            lease.0.ready.notify_all();
        }
        Ok(())
    }

    pub(super) fn audio_request(
        &mut self,
        id: u32,
        kind: u16,
        handles: &[u64],
        reader: &mut Reader<'_>,
    ) -> crate::Result<()> {
        let source = match (kind, handles) {
            (OPEN, []) => Some(Source::Asset(reader.str()?)),
            (OPEN, [token]) => {
                let start = reader.u64()?;
                let len = reader.u64()?;
                let Some(input) = FileSlice::media(*token, start, len) else {
                    self.answer(id, error(UNREADABLE));
                    return Ok(());
                };
                Some(Source::File(input))
            }
            (WATCH, [_]) | (DEVICES, []) => None,
            _ => return Err("unexpected audio handles".into()),
        };
        let Ok(api) = api() else {
            self.answer(id, error(NOT_GRANTED));
            return Ok(());
        };
        if kind == WATCH {
            let waveform = if reader.done() {
                false
            } else if reader.u8()? == 1 && reader.done() {
                true
            } else {
                return Err("invalid audio watch mode".into());
            };
            if let Some(output) = track_handle(handles).filter(|_| self.audio.0.len() < 128) {
                self.audio.0.insert(
                    id,
                    Watch {
                        waveform,
                        output,
                        last: None,
                        next: 0,
                    },
                );
            } else {
                self.answer(id, error(REFUSED));
            }
            return Ok(());
        }
        let simulated = self.spec.is_some();
        self.spawn(
            id,
            WorkOptions {
                timeout: 15000,
                timed_out: error(UNAVAILABLE),
                finish_on_cancel: false,
                unavailable: error(REFUSED),
            },
            move |_, _| {
                if let Some(source) = source {
                    let output = source.open().and_then(|input| {
                        if simulated {
                            Lease::new(
                                Format {
                                    rate: 48000,
                                    channels: 2,
                                },
                                Some(10000),
                                String::new(),
                            )
                        } else {
                            (api.track)(input)
                        }
                    });
                    match output {
                        Ok(lease) => Outcome::Audio(lease),
                        Err(code) => Outcome::Bytes(error(code)),
                    }
                } else {
                    let devices = if simulated {
                        let mut body = 1u32.to_le_bytes().to_vec();
                        put_str(&mut body, "spec-speakers");
                        put_str(&mut body, "Test speakers");
                        Ok(body)
                    } else {
                        (api.devices)()
                    };
                    Outcome::Bytes(match devices {
                        Ok(body) => service_answer(true, DEVICES, 0, &body),
                        Err(code) => error(code),
                    })
                }
            },
        );
        Ok(())
    }

    pub(super) fn audio_answer(&self, id: u32, lease: Lease) {
        if let Ok(token) = TABLE.mint(Owner::Page, Slot::new(lease)) {
            let _ = self.send_files(
                EFFECT_NODE,
                id,
                service_answer(true, OPEN, 1, &[]),
                vec![token.0],
            );
        } else {
            self.answer(id, error(REFUSED));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn waveform_watch_mixes_without_consuming_or_mutating_the_stereo_queue() {
        let output = Arc::new(
            Lease::new(
                Format {
                    rate: 44100,
                    channels: 2,
                },
                Some(12000),
                String::new(),
            )
            .unwrap(),
        );
        let mut pump = Pump::default();
        pump.0.insert(
            7,
            Watch {
                waveform: true,
                output: output.clone(),
                last: None,
                next: 0,
            },
        );
        let mut state = output.0.state.lock().unwrap();
        state.status = Status::Playing;
        state.muted = true;
        state
            .samples
            .extend([1., -1., 1., 1., -1., -1., f32::NAN, 0.]);
        state.samples.extend([0.; 2050]);
        drop(state);
        let mut answers = Vec::new();
        pump.poll(0, false, &mut answers);
        let record = &answers[0].1;
        let samples = &record[record.len() - 1024..];
        assert_eq!(&samples[..4], &[128, 255, 1, 128]);
        assert_eq!(output.0.state.lock().unwrap().samples.len(), 2058);
        pump.poll(49, false, &mut answers);
        assert_eq!(answers.len(), 1);
        output.0.state.lock().unwrap().status = Status::Paused;
        pump.poll(49, false, &mut answers);
        assert_eq!(answers[0].1.len(), answers[1].1.len() + 1024);
    }

    #[test]
    fn playback_tracks_virtual_time_and_recovers_from_missing_devices() {
        let output = Arc::new(
            Lease::new(
                Format {
                    rate: 48000,
                    channels: 2,
                },
                Some(10000),
                String::new(),
            )
            .unwrap(),
        );
        let mut pump = Pump::default();
        pump.0.insert(
            8,
            Watch {
                waveform: false,
                output: output.clone(),
                last: None,
                next: 0,
            },
        );
        let control = |command, now| output.0.state.lock().unwrap().command(command, Some(now));
        fn sample(pump: &mut Pump, now: u64) -> Option<(u8, u64)> {
            let mut answers = Vec::new();
            pump.poll(now, true, &mut answers);
            answers.pop().map(|(id, record)| {
                assert_eq!(id, 8);
                let mut body = Reader::new(&record[record.len() - 17..]);
                let status = body.u8().unwrap();
                let ms = body.u64().unwrap();
                assert_eq!(body.u64(), Ok(10000));
                (status, ms)
            })
        }
        assert_eq!(sample(&mut pump, 30), Some((0, 0)));
        control(Control::Play, 30);
        assert_eq!(sample(&mut pump, 30), Some((1, 0)));
        assert_eq!(sample(&mut pump, 129), None);
        assert_eq!(sample(&mut pump, 130), Some((1, 100)));
        control(Control::Pause, 150);
        assert_eq!(sample(&mut pump, 150), Some((2, 120)));
        control(Control::Seek(8000), 500);
        assert_eq!(sample(&mut pump, 500), Some((2, 8000)));
        control(Control::Play, 500);
        control(Control::Device("lost".to_string()), 550);
        assert_eq!(sample(&mut pump, 650), Some((4, 8050)));
        control(Control::Device(String::new()), 700);
        assert_eq!(sample(&mut pump, 700), Some((1, 8050)));
        assert_eq!(sample(&mut pump, 2650), Some((3, 10000)));
        control(Control::Play, 2700);
        assert_eq!(sample(&mut pump, 2720), Some((1, 20)));
        control(Control::Volume(2.), 2720);
        control(Control::Mute(true), 2720);
        control(Control::Stop, 2720);
        assert_eq!(sample(&mut pump, 2720), Some((0, 0)));
        assert_eq!(output.0.state.lock().unwrap().volume, 1.);
        assert!(output.0.state.lock().unwrap().muted);
        assert!(pump.cancel(8));
        assert_eq!(sample(&mut pump, 2820), None);
        let shared = output.0.clone();
        drop(output);
        assert!(shared.closed.load(Ordering::Acquire));
    }

    #[test]
    fn a_late_registration_cannot_grant_audio() {
        assert_eq!(roc_windows_register_audio(), crate::grants::WRONG_CONTEXT);
        assert!(matches!(api(), Err(NOT_GRANTED)));
    }
}
