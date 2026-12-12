//! WASAPI shared-mode output. Each client, endpoint watcher and render
//! callback stays in its originating COM apartment.
use super::{
    FileSlice, Format, Lease, REFUSED, Shared, Status, UNAVAILABLE, UNSUPPORTED, decode::Decoder,
};
use std::sync::{
    Arc, OnceLock,
    atomic::{AtomicBool, Ordering},
    mpsc,
};
use std::time::Duration;
use windows::Win32::Foundation::{E_FAIL, HANDLE, PROPERTYKEY};
use windows::Win32::Media::Audio::*;
use windows::Win32::System::Com::StructuredStorage::PropVariantClear;
use windows::Win32::System::Com::*;
use windows::Win32::System::Variant::VT_LPWSTR;
use windows::core::{GUID, PCWSTR, Result as WinResult, implement};
use windows_sys::Win32::Foundation::{CloseHandle, HMODULE};
use windows_sys::Win32::System::LibraryLoader::{
    GetProcAddress, LOAD_LIBRARY_SEARCH_SYSTEM32, LoadLibraryExW,
};
use windows_sys::Win32::System::Threading::{CreateEventW, WaitForSingleObject};

pub(super) fn library(name: &str) -> Option<HMODULE> {
    let name: Vec<_> = name.encode_utf16().chain([0]).collect();
    let handle = unsafe {
        LoadLibraryExW(
            name.as_ptr(),
            std::ptr::null_mut(),
            LOAD_LIBRARY_SEARCH_SYSTEM32,
        )
    };
    (!handle.is_null()).then_some(handle)
}

pub(super) struct Apartment;
impl Apartment {
    pub(super) fn new() -> WinResult<Self> {
        unsafe {
            CoInitializeEx(None, COINIT_MULTITHREADED).ok()?;
        }
        Ok(Self)
    }
}
impl Drop for Apartment {
    fn drop(&mut self) {
        unsafe {
            CoUninitialize();
        }
    }
}

fn enumerator() -> WinResult<IMMDeviceEnumerator> {
    unsafe { CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL) }
}

fn enumerate() -> WinResult<Vec<u8>> {
    use crate::wire::put_str;
    let _apt = Apartment::new()?;
    let enumerator = enumerator()?;
    let mut body = vec![0; 4];
    let mut n = 0u32;
    // SAFETY: GetId allocates with CoTaskMemAlloc. Clear the property
    // variant after copying its friendly name.
    unsafe {
        let devices = enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE)?;
        for i in 0..devices.GetCount()?.min(256) {
            let device = devices.Item(i)?;
            let ptr = device.GetId()?;
            let id = ptr.to_string();
            CoTaskMemFree(Some(ptr.as_ptr().cast()));
            let Ok(id) = id else { continue };
            let key = PROPERTYKEY {
                fmtid: GUID::from_u128(0xa45c254e_df1c_4efd_8020_67d146a850e0),
                pid: 14,
            };
            let mut label = None;
            if let Ok(mut value) = device
                .OpenPropertyStore(STGM_READ)
                .and_then(|props| props.GetValue(&key))
            {
                let data = &value.Anonymous.Anonymous;
                if data.vt == VT_LPWSTR && !data.Anonymous.pwszVal.is_null() {
                    label = data.Anonymous.pwszVal.to_string().ok();
                }
                PropVariantClear(&mut value)?;
            }
            put_str(&mut body, &id);
            put_str(&mut body, label.as_deref().unwrap_or(&id));
            n += 1;
        }
    }
    body[..4].copy_from_slice(&n.to_le_bytes());
    Ok(body)
}

pub(super) fn devices() -> Result<Vec<u8>, u8> {
    enumerate().map_err(|_| UNAVAILABLE)
}

pub(super) fn track(input: FileSlice) -> Result<Lease, u8> {
    let (send, ready) = mpsc::sync_channel(1);
    std::thread::Builder::new()
        .name("audio decoder".into())
        .spawn(move || {
            let Ok(_apt) = Apartment::new() else { return };
            let Ok(reader) = Decoder::open(input) else {
                let _ = send.send(Err(UNSUPPORTED));
                return;
            };
            let output =
                Lease::new(reader.format, Some(reader.duration_ms), String::new()).and_then(launch);
            let shared = output.as_ref().ok().map(|lease| lease.0.clone());
            if send.send(output).is_ok()
                && let Some(shared) = shared
            {
                reader.fill(shared);
            }
        })
        .map_err(|_| REFUSED)?;
    ready
        .recv_timeout(Duration::from_secs(12))
        .map_err(|_| UNAVAILABLE)?
}

pub(super) fn pcm(format: Format, device: String) -> Result<Lease, u8> {
    launch(Lease::new(format, None, device)?)
}

fn launch(output: Lease) -> Result<Lease, u8> {
    let shared = output.0.clone();
    let (send, ready) = mpsc::sync_channel(1);
    std::thread::Builder::new()
        .name("audio render".into())
        .spawn(move || {
            if render(&shared, send).is_err() {
                shared.state.lock().unwrap().disconnected = true;
            }
        })
        .map_err(|_| REFUSED)?;
    ready
        .recv_timeout(Duration::from_secs(3))
        .map_err(|_| UNAVAILABLE)?;
    Ok(output)
}

#[implement(IMMNotificationClient)]
struct Changes(Arc<AtomicBool>);

impl IMMNotificationClient_Impl for Changes_Impl {
    fn OnDefaultDeviceChanged(&self, flow: EDataFlow, role: ERole, _: &PCWSTR) -> WinResult<()> {
        if flow == eRender && role == eMultimedia {
            self.0.store(true, Ordering::Release);
        }
        Ok(())
    }
    fn OnDeviceAdded(&self, _: &PCWSTR) -> WinResult<()> {
        Ok(())
    }
    fn OnDeviceRemoved(&self, _: &PCWSTR) -> WinResult<()> {
        Ok(())
    }
    fn OnDeviceStateChanged(&self, _: &PCWSTR, _: DEVICE_STATE) -> WinResult<()> {
        Ok(())
    }
    fn OnPropertyValueChanged(&self, _: &PCWSTR, _: &PROPERTYKEY) -> WinResult<()> {
        Ok(())
    }
}

struct Registration(IMMDeviceEnumerator, IMMNotificationClient);
impl Drop for Registration {
    fn drop(&mut self) {
        unsafe {
            let _ = self.0.UnregisterEndpointNotificationCallback(&self.1);
        }
    }
}

type Join = unsafe extern "system" fn(*const u16, *mut u32) -> HANDLE;
type Leave = unsafe extern "system" fn(HANDLE) -> i32;
struct Priority(HANDLE, Leave);
impl Priority {
    fn join() -> Option<Self> {
        static AVRT: OnceLock<Option<(Join, Leave)>> = OnceLock::new();
        // SAFETY: the signatures are those of AvSetMmThreadCharacteristicsW
        // and AvRevertMmThreadCharacteristics. Revert on this same thread.
        unsafe {
            let &(join, leave) = AVRT
                .get_or_init(|| {
                    let lib = library("avrt.dll")?;
                    Some((
                        std::mem::transmute::<unsafe extern "system" fn() -> isize, Join>(
                            GetProcAddress(lib, c"AvSetMmThreadCharacteristicsW".as_ptr().cast())?,
                        ),
                        std::mem::transmute::<unsafe extern "system" fn() -> isize, Leave>(
                            GetProcAddress(
                                lib,
                                c"AvRevertMmThreadCharacteristics".as_ptr().cast(),
                            )?,
                        ),
                    ))
                })
                .as_ref()?;
            let handle = join(windows::core::w!("Pro Audio").as_ptr(), &mut 0);
            (!handle.is_invalid()).then_some(Self(handle, leave))
        }
    }
}
impl Drop for Priority {
    fn drop(&mut self) {
        unsafe {
            (self.1)(self.0);
        }
    }
}

struct Event(HANDLE);
impl Drop for Event {
    fn drop(&mut self) {
        unsafe {
            CloseHandle(self.0.0);
        }
    }
}

struct Client {
    render: IAudioRenderClient,
    audio: IAudioClient,
    event: Event,
    frames: usize,
    queued: usize,
    started: bool,
    gain: f32,
    scratch: Vec<f32>,
}

impl Drop for Client {
    fn drop(&mut self) {
        unsafe {
            let _ = self.audio.Stop();
        }
    }
}

impl Client {
    fn open(devices: &IMMDeviceEnumerator, id: &str, format: Format) -> WinResult<Self> {
        if id.contains('\0') {
            return Err(E_FAIL.into());
        }
        let stride = (4 * format.channels) as u16;
        let wave = WAVEFORMATEX {
            wFormatTag: 3, // WAVE_FORMAT_IEEE_FLOAT
            nChannels: format.channels as u16,
            nSamplesPerSec: format.rate,
            nAvgBytesPerSec: format.rate * stride as u32,
            nBlockAlign: stride,
            wBitsPerSample: 32,
            cbSize: 0,
        };
        // SAFETY: activation and all client methods run on this thread.
        // The auto-reset event outlives both WASAPI interfaces.
        unsafe {
            let endpoint = if id.is_empty() {
                devices.GetDefaultAudioEndpoint(eRender, eMultimedia)?
            } else {
                let wide: Vec<_> = id.encode_utf16().chain([0]).collect();
                devices.GetDevice(PCWSTR(wide.as_ptr()))?
            };
            let event = Event(HANDLE(CreateEventW(
                std::ptr::null(),
                0,
                0,
                std::ptr::null(),
            )));
            if event.0.is_invalid() {
                return Err(E_FAIL.into());
            }
            let audio: IAudioClient = endpoint.Activate(CLSCTX_ALL, None)?;
            audio.Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_EVENTCALLBACK
                    | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
                    | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                300000,
                0,
                &wave,
                None,
            )?;
            audio.SetEventHandle(event.0)?;
            let frames = audio.GetBufferSize()? as usize;
            if frames == 0 || frames > format.rate as usize {
                return Err(E_FAIL.into());
            }
            let render = audio.GetService()?;
            Ok(Self {
                render,
                audio,
                event,
                frames,
                queued: 0,
                started: false,
                gain: 0.,
                scratch: Vec::with_capacity(frames * format.channels),
            })
        }
    }

    fn reset(&mut self) -> WinResult<()> {
        unsafe {
            if self.started {
                self.audio.Stop()?;
            }
            self.audio.Reset()?;
        }
        self.queued = 0;
        self.gain = 0.;
        self.started = false;
        Ok(())
    }

    // A few more frames may have played since the last event. Freeze the
    // endpoint before measuring its final padding so we never replay them
    // on resume or transfer them to a different device. If Windows has
    // already invalidated it we can only use the last confirmed position.
    fn retire(mut self, shared: &Shared, generation: u64, sub_ms: &mut u64) {
        if !self.started {
            return;
        }
        // SAFETY: This render thread still owns the initialized client.
        unsafe {
            if self.audio.Stop().is_ok() {
                self.started = false;
                if let Ok(padding) = self.audio.GetCurrentPadding() {
                    drop(shared.account_frames(
                        generation,
                        &mut self.queued,
                        padding as usize,
                        sub_ms,
                    ));
                }
            }
        }
    }

    fn pump(&mut self, shared: &Shared, generation: u64, sub_ms: &mut u64) -> WinResult<()> {
        let Format { rate, channels } = shared.format;
        let padding = unsafe { self.audio.GetCurrentPadding()? } as usize;
        let Some(mut state) = shared.account_frames(generation, &mut self.queued, padding, sub_ms)
        else {
            return Ok(());
        };
        if state.status != Status::Playing {
            return Ok(());
        }
        if state.eof && state.samples.is_empty() {
            state.status = Status::Ended;
            state.position_ms = state.duration_ms;
            return Ok(());
        }
        let room = self.frames.saturating_sub(padding);
        self.scratch.clear();
        self.scratch.extend(
            state
                .samples
                .iter()
                .skip(self.queued * channels)
                .take(room * channels),
        );
        let gain = if state.muted { 0. } else { state.volume };
        drop(state);
        let count = self.scratch.len() / channels;
        if count != 0 {
            // Ramp gain over 4 ms on seek/start or large volume changes.
            let step = 250. / rate as f32;
            for frame in self.scratch.chunks_mut(channels) {
                self.gain += (gain - self.gain).clamp(-step, step);
                for x in frame {
                    *x = if x.is_finite() {
                        x.clamp(-1., 1.) * self.gain
                    } else {
                        0.
                    };
                }
            }
            // SAFETY: GetBuffer grants exactly count writable interleaved
            // frames. ReleaseBuffer pairs on the same thread before Start.
            unsafe {
                let ptr = self.render.GetBuffer(count as u32)?;
                std::ptr::copy_nonoverlapping(
                    self.scratch.as_ptr().cast::<u8>(),
                    ptr,
                    self.scratch.len() * 4,
                );
                self.render.ReleaseBuffer(count as u32, 0)?;
                self.queued += count;
                if !self.started {
                    self.audio.Start()?;
                    self.started = true;
                }
            }
        }
        // The timeout bounds stop latency even after unplug or starvation.
        unsafe {
            WaitForSingleObject(self.event.0.0, if self.started { 20 } else { 4 });
        }
        Ok(())
    }
}

impl Shared {
    // Frames queued for WASAPI remain in the ring until the endpoint has
    // consumed them. A seek owns a new ring even if it races a device switch.
    fn account_frames(
        &self,
        generation: u64,
        queued: &mut usize,
        padding: usize,
        sub_ms: &mut u64,
    ) -> Option<std::sync::MutexGuard<'_, super::State>> {
        let mut state = self.state.lock().unwrap();
        if generation != state.generation {
            return None;
        }
        let consumed = queued.saturating_sub(padding);
        *queued -= consumed;
        if consumed != 0 {
            let rate = self.format.rate as u64;
            state.samples.drain(..consumed * self.format.channels);
            *sub_ms += consumed as u64 * 1000;
            state.position_ms = (state.position_ms + *sub_ms / rate).min(state.duration_ms);
            *sub_ms %= rate;
            self.ready.notify_one();
        }
        Some(state)
    }
}

fn render(shared: &Shared, ready: mpsc::SyncSender<()>) -> WinResult<()> {
    let _apt = Apartment::new()?;
    let changed = Arc::new(AtomicBool::new(false));
    let callback: IMMNotificationClient = Changes(changed.clone()).into();
    let devices = enumerator()?;
    unsafe {
        devices.RegisterEndpointNotificationCallback(&callback)?;
    }
    let registration = Registration(devices, callback);
    let _priority = Priority::join();
    let mut generation = 0;
    let mut sub_ms = 0;
    let mut id = shared.state.lock().unwrap().device.clone();
    let mut client = if shared.state.lock().unwrap().duration_ms == 0 {
        Some(Client::open(&registration.0, &id, shared.format)?)
    } else {
        None
    };
    if ready.send(()).is_err() {
        return Ok(());
    }
    while !shared.closed.load(Ordering::Acquire) {
        let mut state = shared.state.lock().unwrap();
        if state.device != id || (id.is_empty() && changed.swap(false, Ordering::AcqRel)) {
            id.clone_from(&state.device);
            drop(state);
            if let Some(active) = client.take() {
                active.retire(shared, generation, &mut sub_ms);
            }
            continue;
        }
        if state.generation != generation {
            generation = state.generation;
            sub_ms = 0;
            drop(state);
            if let Some(active) = &mut client
                && active.reset().is_err()
            {
                client = None;
            }
            continue;
        }
        if state.status != Status::Playing {
            if let Some(active) = client.take() {
                drop(state);
                active.retire(shared, generation, &mut sub_ms);
                continue;
            }
            if state.disconnected {
                drop(state);
                if Client::open(&registration.0, &id, shared.format).is_ok() {
                    shared.state.lock().unwrap().disconnected = false;
                }
                state = shared.state.lock().unwrap();
            }
            let _ = shared
                .ready
                .wait_timeout(state, Duration::from_millis(250))
                .unwrap();
            continue;
        }
        drop(state);
        if client.is_none() {
            client = Client::open(&registration.0, &id, shared.format).ok();
            let mut state = shared.state.lock().unwrap();
            state.disconnected = client.is_none();
            if state.disconnected {
                let _ = shared
                    .ready
                    .wait_timeout(state, Duration::from_millis(250))
                    .unwrap();
                continue;
            }
        }
        if client
            .as_mut()
            .unwrap()
            .pump(shared, generation, &mut sub_ms)
            .is_err()
        {
            client = None;
            shared.state.lock().unwrap().disconnected = true;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn final_padding_preserves_only_unplayed_stereo_frames_and_ignores_a_stale_client() {
        let lease = super::Lease::new(
            super::Format {
                rate: 44100,
                channels: 2,
            },
            Some(1000),
            String::new(),
        )
        .unwrap();
        let shared = &lease.0;
        shared
            .state
            .lock()
            .unwrap()
            .samples
            .extend((0..1000).map(|n| n as f32));
        let mut queued = 480;
        let mut fraction = 0;
        drop(
            shared
                .account_frames(0, &mut queued, 200, &mut fraction)
                .unwrap(),
        );
        let mut state = shared
            .account_frames(0, &mut queued, 39, &mut fraction)
            .unwrap();
        assert_eq!((state.position_ms, fraction, queued), (10, 0, 39));
        assert_eq!(state.samples.front(), Some(&882.0));
        assert_eq!(state.samples.len(), 118);
        state.reset(500);
        state.samples.extend([0.25, -0.25]);
        drop(state);
        assert!(
            shared
                .account_frames(0, &mut queued, 0, &mut fraction)
                .is_none()
        );
        let state = shared.state.lock().unwrap();
        assert_eq!(state.position_ms, 500);
        assert_eq!(state.samples.len(), 2);
    }

    #[test]
    fn enumerate_without_starting_a_client() {
        if let Ok(bytes) = super::enumerate() {
            let mut r = crate::wire::Reader::new(&bytes);
            for _ in 0..r.u32().unwrap() {
                assert!(!r.string().unwrap().is_empty());
                let _ = r.string().unwrap();
            }
            assert!(r.done());
        }
    }
}
