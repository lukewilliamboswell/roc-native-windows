//! Media Foundation, confined to the decoder thread. Only the four
//! factory functions and startup/shutdown need entrypoints, the rest is COM.
use super::{FileSlice, Format, Shared, Status, native::library};
use std::ffi::c_void;
use std::ptr::null_mut;
use std::sync::{Arc, OnceLock, atomic::Ordering};
use std::time::Duration;
use windows::Win32::Foundation::E_FAIL;
use windows::Win32::Media::MediaFoundation::*;
use windows::Win32::System::Com::StructuredStorage::{PROPVARIANT, PropVariantClear};
use windows::Win32::System::Variant::{VT_I8, VT_UI8};
use windows::core::{GUID, HRESULT, Interface, Result};
use windows_sys::Win32::System::LibraryLoader::GetProcAddress;

type Raw = *mut c_void;
struct Api {
    startup: unsafe extern "system" fn(u32, u32) -> HRESULT,
    shutdown: unsafe extern "system" fn() -> HRESULT,
    stream: unsafe extern "system" fn(Raw, *mut Raw) -> HRESULT,
    reader: unsafe extern "system" fn(Raw, Raw, *mut Raw) -> HRESULT,
    media_type: unsafe extern "system" fn(*mut Raw) -> HRESULT,
}

fn load() -> Option<Api> {
    let plat = library("mfplat.dll")?;
    let read = library("mfreadwrite.dll")?;
    // SAFETY: signatures match mfapi.h, mfidl.h and mfreadwrite.h.
    // The System32 modules stay loaded for the process lifetime.
    unsafe {
        Some(Api {
            startup: std::mem::transmute::<
                unsafe extern "system" fn() -> isize,
                unsafe extern "system" fn(u32, u32) -> HRESULT,
            >(GetProcAddress(plat, c"MFStartup".as_ptr().cast())?),
            shutdown: std::mem::transmute::<
                unsafe extern "system" fn() -> isize,
                unsafe extern "system" fn() -> HRESULT,
            >(GetProcAddress(plat, c"MFShutdown".as_ptr().cast())?),
            stream: std::mem::transmute::<
                unsafe extern "system" fn() -> isize,
                unsafe extern "system" fn(Raw, *mut Raw) -> HRESULT,
            >(GetProcAddress(
                plat,
                c"MFCreateMFByteStreamOnStream".as_ptr().cast(),
            )?),
            reader: std::mem::transmute::<
                unsafe extern "system" fn() -> isize,
                unsafe extern "system" fn(Raw, Raw, *mut Raw) -> HRESULT,
            >(GetProcAddress(
                read,
                c"MFCreateSourceReaderFromByteStream".as_ptr().cast(),
            )?),
            media_type: std::mem::transmute::<
                unsafe extern "system" fn() -> isize,
                unsafe extern "system" fn(*mut Raw) -> HRESULT,
            >(GetProcAddress(plat, c"MFCreateMediaType".as_ptr().cast())?),
        })
    }
}

struct Runtime(&'static Api);
impl Runtime {
    fn start() -> Result<Self> {
        static API: OnceLock<Option<Api>> = OnceLock::new();
        let api = API.get_or_init(load).as_ref().ok_or(E_FAIL)?;
        unsafe {
            (api.startup)(MF_VERSION, MFSTARTUP_NOSOCKET).ok()?;
        }
        Ok(Self(api))
    }
}
impl Drop for Runtime {
    fn drop(&mut self) {
        unsafe {
            let _ = (self.0.shutdown)();
        }
    }
}

const AUDIO: u32 = MF_SOURCE_READER_FIRST_AUDIO_STREAM.0 as u32;

pub(super) struct Decoder {
    reader: IMFSourceReader,
    pub(super) format: Format,
    pub(super) duration_ms: u64,
    target: i64,
    _runtime: Runtime,
}

impl Decoder {
    pub(super) fn open(input: FileSlice) -> Result<Self> {
        let runtime = Runtime::start()?;
        let api = runtime.0;
        let stream = input.into_media_stream();
        // SAFETY: each factory initializes an owned COM reference on success.
        // All objects are dropped before the matching MFShutdown.
        unsafe {
            let mut raw = null_mut();
            (api.stream)(stream.as_raw(), &mut raw).ok()?;
            let bytes = IMFByteStream::from_raw(raw);
            (api.reader)(bytes.as_raw(), null_mut(), &mut raw).ok()?;
            let reader = IMFSourceReader::from_raw(raw);
            reader.SetStreamSelection(MF_SOURCE_READER_ALL_STREAMS.0 as u32, false)?;
            reader.SetStreamSelection(AUDIO, true)?;
            (api.media_type)(&mut raw).ok()?;
            let requested = IMFMediaType::from_raw(raw);
            requested.SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Audio)?;
            requested.SetGUID(&MF_MT_SUBTYPE, &MFAudioFormat_Float)?;
            reader.SetCurrentMediaType(AUDIO, None, &requested)?;
            let current = reader.GetCurrentMediaType(AUDIO)?;
            let rate = current.GetUINT32(&MF_MT_AUDIO_SAMPLES_PER_SECOND)?;
            let channels = current.GetUINT32(&MF_MT_AUDIO_NUM_CHANNELS)? as usize;
            if !(8000..=192000).contains(&rate)
                || !(1..=2).contains(&channels)
                || current.GetGUID(&MF_MT_SUBTYPE)? != MFAudioFormat_Float
            {
                return Err(E_FAIL.into());
            }
            let mut duration = reader
                .GetPresentationAttribute(MF_SOURCE_READER_MEDIASOURCE.0 as u32, &MF_PD_DURATION)?;
            let value = &duration.Anonymous.Anonymous;
            let ticks = if value.vt == VT_UI8 {
                value.Anonymous.uhVal
            } else {
                0
            };
            PropVariantClear(&mut duration)?;
            if ticks == 0 || ticks > i64::MAX as u64 {
                return Err(E_FAIL.into());
            }
            Ok(Self {
                reader,
                format: Format { rate, channels },
                duration_ms: ticks.div_ceil(10000),
                target: 0,
                _runtime: runtime,
            })
        }
    }

    fn seek(&mut self, ms: u64) -> Result<()> {
        self.target = ms.saturating_mul(10000).min(i64::MAX as u64) as i64;
        let mut position = PROPVARIANT::default();
        // SAFETY: VT_I8 stores the seek target in 100 ns units.
        unsafe {
            let v = &mut *position.Anonymous.Anonymous;
            v.vt = VT_I8;
            v.Anonymous.hVal = self.target;
            self.reader.SetCurrentPosition(&GUID::zeroed(), &position)
        }
    }

    fn decode_block(&mut self, out: &mut Vec<f32>) -> Result<bool> {
        out.clear();
        let mut flags = 0;
        let mut time = 0;
        let mut sample = None;
        // SAFETY: ReadSample owns the returned sample, and the byte buffer
        // is borrowed only between Lock and Unlock. Read unaligned floats.
        unsafe {
            self.reader.ReadSample(
                AUDIO,
                0,
                None,
                Some(&mut flags),
                Some(&mut time),
                Some(&mut sample),
            )?;
            if flags
                & (MF_SOURCE_READERF_ERROR.0 | MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED.0) as u32
                != 0
            {
                return Err(E_FAIL.into());
            }
            if let Some(sample) = sample {
                let data = sample.ConvertToContiguousBuffer()?;
                let mut ptr = null_mut();
                let mut size = 0;
                data.Lock(&mut ptr, None, Some(&mut size))?;
                let frame_bytes = 4 * self.format.channels;
                let len = size as usize;
                if !len.is_multiple_of(frame_bytes) || len > 16 << 20 || ptr.is_null() {
                    data.Unlock()?;
                    return Err(E_FAIL.into());
                }
                // Some codecs seek to a preceding sync point.
                let skip = (self.target.saturating_sub(time).max(0) as u64)
                    .saturating_mul(self.format.rate as u64)
                    / 10_000_000;
                let first = skip.min((len / frame_bytes) as u64) as usize * frame_bytes;
                let bytes = std::slice::from_raw_parts(ptr, len);
                out.extend(
                    bytes[first..]
                        .as_chunks::<4>()
                        .0
                        .iter()
                        .map(|b| f32::from_le_bytes(*b)),
                );
                data.Unlock()?;
            }
        }
        Ok(flags & MF_SOURCE_READERF_ENDOFSTREAM.0 as u32 != 0)
    }

    pub(super) fn fill(mut self, shared: Arc<Shared>) {
        let mut generation = 0;
        let mut block = Vec::new();
        let mut offset = 0;
        let mut eof = false;
        let capacity = self.format.channels * (self.format.rate as usize / 8);
        let mut state = shared.state.lock().unwrap();
        while !shared.closed.load(Ordering::Acquire) {
            if state.generation != generation {
                generation = state.generation;
                let pos = state.position_ms;
                drop(state);
                block.clear();
                offset = 0;
                eof = pos == self.duration_ms;
                let failed = !eof && self.seek(pos).is_err();
                state = shared.state.lock().unwrap();
                if failed && state.generation == generation {
                    state.status = Status::DecodeFailed;
                }
            } else if state.samples.len() == capacity
                || state.eof
                || state.status == Status::DecodeFailed
            {
                state = shared
                    .ready
                    .wait_timeout(state, Duration::from_millis(100))
                    .unwrap()
                    .0;
            } else if offset < block.len() {
                let end = block.len().min(offset + (capacity - state.samples.len()));
                state.samples.extend(&block[offset..end]);
                offset = end;
            } else if eof {
                state.eof = true;
            } else {
                drop(state);
                let result = self.decode_block(&mut block);
                offset = 0;
                state = shared.state.lock().unwrap();
                match result {
                    Ok(done) => eof = done,
                    Err(_) if generation == state.generation => state.status = Status::DecodeFailed,
                    _ => {}
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::effects::files::Entry;
    #[test]
    fn decode_tracks_and_seek_without_opening_an_output() {
        let _apt = super::super::native::Apartment::new().unwrap();
        if load().is_none() {
            return;
        }
        for (name, expected, tail, seek_tolerance) in [
            ("tidal.wav", 12000, 1000, 250),
            ("glass.mp3", 8000, 1000, 250),
            ("afterglow.mp3", 16000, 1000, 250),
            // The VBR song fades to silence in its last two seconds. Media
            // Foundation seeks about 370 ms late at its midpoint.
            ("polymorphic-defunctionalization.mp3", 179170, 10000, 500),
        ] {
            let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../examples/media-player/assets/tracks")
                .join(name);
            let entry = Entry::open_picked(&path).unwrap();
            let mut reader = Decoder::open(FileSlice {
                start: 0,
                len: entry.size,
                entry,
            })
            .unwrap_or_else(|e| panic!("opening {name}: {e}"));
            assert!(reader.duration_ms.abs_diff(expected) < 200);
            let mut samples = Vec::new();
            for pos in [0, expected / 2, expected - tail] {
                reader.seek(pos).unwrap();
                let mut peak = 0f32;
                let mut count = 0;
                loop {
                    let eof = reader.decode_block(&mut samples).unwrap();
                    count += samples.len();
                    for v in &samples {
                        peak = peak.max(v.abs());
                    }
                    if eof {
                        break;
                    }
                }
                assert!(peak > 0.001 && peak.is_finite());
                let ms =
                    count as u64 * 1000 / reader.format.rate as u64 / reader.format.channels as u64;
                assert!(
                    ms.abs_diff(expected - pos) < if pos == 0 { 250 } else { seek_tolerance },
                    "{name} at {pos}ms played {ms}ms"
                );
            }
        }
    }
}
